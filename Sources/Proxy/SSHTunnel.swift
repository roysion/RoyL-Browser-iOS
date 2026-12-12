import Foundation
import NIOCore
import NIOPosix
import NIOSSH

/// SSH 隧道错误
struct SSHTunnelError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// MARK: - 认证

/// SSH 密码认证
final class SSHPasswordAuthDelegate: NIOSSHClientUserAuthenticationDelegate {
    private let username: String
    private let password: String

    init(username: String, password: String) {
        self.username = username
        self.password = password
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        guard availableMethods.contains(.password) else {
            nextChallengePromise.fail(
                SSHTunnelError(
                    message: "SSH 服务器不接受密码认证（服务端允许：\(Self.methodNames(availableMethods))）"
                )
            )
            return
        }
        nextChallengePromise.succeed(
            NIOSSHUserAuthenticationOffer(
                username: username,
                serviceName: "",
                offer: .password(.init(password: password))
            )
        )
    }

    static func methodNames(_ methods: NIOSSHAvailableUserAuthenticationMethods) -> String {
        var names: [String] = []
        if methods.contains(.publicKey) { names.append("publickey") }
        if methods.contains(.password) { names.append("password") }
        if methods.contains(.hostBased) { names.append("hostbased") }
        return names.isEmpty ? "无" : names.joined(separator: ",")
    }
}

/// 接受任意主机密钥，并记录指纹（首次连接 TOFU）
final class SSHRecordHostKeyDelegate: NIOSSHClientServerAuthenticationDelegate {
    private let onHostKey: (String) -> Void

    init(onHostKey: @escaping (String) -> Void) {
        self.onHostKey = onHostKey
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        onHostKey(Self.fingerprint(hostKey))
        validationCompletePromise.succeed(())
    }

    static func fingerprint(_ key: NIOSSHPublicKey) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in String(describing: key).utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }
}

/// 监听 SSH 传输层错误（认证失败 / 断线）
final class SSHErrorObserver: ChannelInboundHandler {
    typealias InboundIn = Any

    private let onError: (Error) -> Void

    init(onError: @escaping (Error) -> Void) {
        self.onError = onError
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        onError(error)
        context.close(promise: nil)
    }
}

/// SSH 子通道 → 本地 TCP
final class SSHChildRelayHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private let peer: Channel

    init(peer: Channel) {
        self.peer = peer
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let payload = unwrapInboundIn(data)
        guard case .channel = payload.type, case .byteBuffer(let buffer) = payload.data else {
            return
        }
        peer.writeAndFlush(buffer, promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        peer.close(promise: nil)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        peer.close(promise: nil)
    }
}

// MARK: - 出口：SSH direct-tcpip

/// 把本地 SOCKS5 请求转成 SSH `direct-tcpip` 通道。
/// 指定 IP 协议族时，域名在**手机侧**按该族解析后传 IP 字面量给 sshd，
/// 这样 sshd 只能连该族的地址（否则出口协议族由服务器决定）。
final class SSHUpstream: SOCKSUpstream {
    private let handler: NIOSSHHandler
    private let transport: Channel
    private let family: Int32?

    init(handler: NIOSSHHandler, transport: Channel, family: Int32? = nil) {
        self.handler = handler
        self.transport = transport
        self.family = family
    }

    var label: String {
        family == nil ? "SSH 隧道" : "SSH 隧道（手机侧 \(DNSResolver.familyName(family)) 解析）"
    }

    func open(host: String, port: Int, local: Channel) -> EventLoopFuture<UpstreamHandle> {
        let eventLoop = transport.eventLoop
        let promise = eventLoop.makePromise(of: UpstreamHandle.self)

        // 自动 / 已经是 IP 字面量：直接交给 sshd
        guard let family, (try? SocketAddress(ipAddress: host, port: port)) == nil else {
            openResolved(host: host, port: port, local: local, promise: promise)
            return promise.futureResult
        }

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let address = try DNSResolver.resolveFirst(host: host, port: port, family: family)
                let target = address.ipAddress ?? host
                eventLoop.execute {
                    self.openResolved(host: target, port: port, local: local, promise: promise)
                }
            } catch {
                // 强制协议族解析失败时回退成域名交给 sshd，避免整站打不开
                eventLoop.execute {
                    self.openResolved(host: host, port: port, local: local, promise: promise)
                }
            }
        }
        return promise.futureResult
    }

    private func openResolved(
        host: String,
        port: Int,
        local: Channel,
        promise: EventLoopPromise<UpstreamHandle>
    ) {
        guard let origin = local.remoteAddress ?? local.localAddress ?? transport.remoteAddress else {
            promise.fail(SSHTunnelError(message: "无法获取本地连接地址"))
            return
        }

        let channelPromise = transport.eventLoop.makePromise(of: Channel.self)
        handler.createChannel(
            channelPromise,
            channelType: .directTCPIP(
                .init(targetHost: host, targetPort: port, originatorAddress: origin)
            ),
            nil
        )

        channelPromise.futureResult.whenComplete { result in
            switch result {
            case let .success(channel):
                do {
                    try channel.pipeline.syncOperations.addHandler(SSHChildRelayHandler(peer: local))
                    promise.succeed(
                        UpstreamHandle(channel: channel) { buffer in
                            channel.writeAndFlush(
                                SSHChannelData(type: .channel, data: .byteBuffer(buffer)),
                                promise: nil
                            )
                        }
                    )
                } catch {
                    channel.close(promise: nil)
                    promise.fail(error)
                }
            case let .failure(error):
                promise.fail(error)
            }
        }
    }
}

// MARK: - 出口探测

/// 通过本地 SOCKS5 端口发一个最小请求，确认隧道真的能把流量送出去。
/// 只用来做诊断：隧道建立成功 ≠ 能带流量（转发被禁、出口不可达都会在数据面才暴露）。
enum SOCKSProbe {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func check(
        port: Int,
        target: String = "http://www.gstatic.com/generate_204",
        timeout: TimeInterval = 8
    ) async -> Result<Int, Error> {
        guard let url = URL(string: target) else {
            return .failure(Failure(message: "探测地址无效"))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.connectionProxyDictionary = [
            "SOCKSEnable": 1,
            "SOCKSProxy": "127.0.0.1",
            "SOCKSPort": port,
            "ExcludeSimpleHostnames": 0
        ]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        do {
            let (_, response) = try await session.data(from: url)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            return .success(code)
        } catch {
            return .failure(Failure(message: error.localizedDescription))
        }
    }
}

// MARK: - 隧道

/// 一条 SSH 隧道：SSH 连接 + 本地 SOCKS5（本地代理复用 LocalProxy）
final class SSHTunnel {
    let host: String
    let port: Int
    let username: String
    private let password: String
    private let family: Int32?
    private let group: MultiThreadedEventLoopGroup

    private var sshChannel: Channel?
    private var proxy: LocalProxy?
    private(set) var localPort: Int = 0
    private(set) var isRunning = false
    private(set) var hostKeyFingerprint: String?
    private(set) var lastError: String?

    var onError: ((String) -> Void)?

    init(host: String, port: Int, username: String, password: String, family: Int32? = nil) {
        self.family = family
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    }

    func start() async throws -> Int {
        let username = self.username
        let password = self.password

        let bootstrap = ClientBootstrap(group: group)
            .channelInitializer { [weak self] channel in
                channel.eventLoop.makeCompletedFuture {
                    let auth = SSHPasswordAuthDelegate(username: username, password: password)
                    let hostKeys = SSHRecordHostKeyDelegate { [weak self] fingerprint in
                        self?.hostKeyFingerprint = fingerprint
                    }
                    let ssh = NIOSSHHandler(
                        role: .client(.init(userAuthDelegate: auth, serverAuthDelegate: hostKeys)),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: nil
                    )
                    try channel.pipeline.syncOperations.addHandler(ssh)
                    try channel.pipeline.syncOperations.addHandler(
                        SSHErrorObserver { [weak self] error in
                            self?.handle(error: error)
                        }
                    )
                }
            }
            .channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY), value: 1)
            .connectTimeout(.seconds(20))

        let channel: Channel
        do {
            channel = try await bootstrap.connect(host: host, port: port).get()
        } catch {
            throw SSHTunnelError(message: "连接 SSH 服务器失败：\(error.localizedDescription)")
        }
        sshChannel = channel

        let sshHandler: NIOSSHHandler
        do {
            sshHandler = try await channel.pipeline.handler(type: NIOSSHHandler.self).get()
        } catch {
            channel.close(promise: nil)
            throw SSHTunnelError(message: "SSH 握手初始化失败：\(error.localizedDescription)")
        }

        let upstream = SSHUpstream(handler: sshHandler, transport: channel, family: family)
        let proxy = LocalProxy(group: group, upstream: upstream)
        do {
            localPort = try await proxy.start()
            self.proxy = proxy
            isRunning = true
            return localPort
        } catch {
            channel.close(promise: nil)
            throw SSHTunnelError(message: "本地 SOCKS5 监听失败：\(error.localizedDescription)")
        }
    }

    private func handle(error: Error) {
        lastError = error.localizedDescription
        onError?(error.localizedDescription)
    }

    /// 后台被挂起后 socket 往往会失效，用错误标记判断是否需要重建
    var healthy: Bool {
        isRunning && lastError == nil
    }

    func stop() {
        isRunning = false
        proxy?.stop()
        proxy = nil
        sshChannel?.close(promise: nil)
        sshChannel = nil
        let group = self.group
        group.shutdownGracefully { _ in }
    }
}

// MARK: - 管理

/// 每个环境一条 SSH 隧道，按环境标识复用
final class SSHTunnelManager {
    static let shared = SSHTunnelManager()

    private let lock = NSLock()
    private var tunnels: [String: SSHTunnel] = [:]
    private var statuses: [String: String] = [:]
    private var failures: [String: String] = [:]

    func start(
        key: String,
        host: String,
        port: Int,
        username: String,
        password: String,
        family: Int32? = nil
    ) async throws -> Int {
        let key = family.map { "\(key)|\($0)" } ?? key
        lock.lock()
        if let existing = tunnels[key], existing.healthy, existing.localPort > 0 {
            let port = existing.localPort
            lock.unlock()
            return port
        }
        let stale = tunnels.removeValue(forKey: key)
        statuses.removeValue(forKey: key)
        failures.removeValue(forKey: key)
        lock.unlock()
        stale?.stop()

        let tunnel = SSHTunnel(host: host, port: port, username: username, password: password, family: family)
        tunnel.onError = { [weak self] message in
            self?.setFailure(key: key, message: message)
        }
        let localPort = try await tunnel.start()

        lock.lock()
        tunnels[key] = tunnel
        statuses[key] = "SSH 隧道 127.0.0.1:\(localPort) → \(username)@\(host):\(port)"
        lock.unlock()
        return localPort
    }

    private func setFailure(key: String, message: String) {
        lock.lock()
        failures[key] = message
        lock.unlock()
    }

    func status(key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return statuses[key]
    }

    func failure(key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return failures[key]
    }

    func fingerprint(key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return tunnels[key]?.hostKeyFingerprint
    }

    func stop(key: String) {
        lock.lock()
        let tunnel = tunnels.removeValue(forKey: key)
        statuses.removeValue(forKey: key)
        failures.removeValue(forKey: key)
        lock.unlock()
        tunnel?.stop()
    }

    func stopAll() {
        lock.lock()
        let all = Array(tunnels.values)
        tunnels.removeAll()
        statuses.removeAll()
        failures.removeAll()
        lock.unlock()
        for tunnel in all {
            tunnel.stop()
        }
    }
}
