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

// MARK: - 本地 SOCKS5 → SSH direct-tcpip

final class SOCKS5ServerHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    private enum State {
        case greeting
        case request
        case connecting
        case forwarding
        case closed
    }

    private let sshHandler: NIOSSHHandler
    private let sshChannel: Channel
    private var state: State = .greeting
    private var buffer: ByteBuffer
    private var child: Channel?
    private var connectTimeout: Scheduled<Void>?
    private(set) var lastError: Error?

    init(sshHandler: NIOSSHHandler, sshChannel: Channel, allocator: ByteBufferAllocator) {
        self.sshHandler = sshHandler
        self.sshChannel = sshChannel
        self.buffer = allocator.buffer(capacity: 0)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var incoming = unwrapInboundIn(data)
        buffer.writeBuffer(&incoming)

        switch state {
        case .greeting, .request:
            processHandshake(context: context)
        case .connecting:
            break
        case .forwarding:
            flushBufferToChild(context: context)
        case .closed:
            break
        }
    }

    private func flushBufferToChild(context: ChannelHandlerContext) {
        guard let child, buffer.readableBytes > 0 else { return }
        let payload = buffer.readBytes(length: buffer.readableBytes) ?? []
        var out = context.channel.allocator.buffer(capacity: payload.count)
        out.writeBytes(payload)
        child.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(out)), promise: nil)
    }

    private func processHandshake(context: ChannelHandlerContext) {
        while true {
            switch state {
            case .greeting:
                guard buffer.readableBytes >= 2 else { return }
                let index = buffer.readerIndex
                let version: UInt8 = buffer.getInteger(at: index, as: UInt8.self) ?? 0
                let count: UInt8 = buffer.getInteger(at: index + 1, as: UInt8.self) ?? 0
                guard buffer.readableBytes >= 2 + Int(count) else { return }
                buffer.moveReaderIndex(forwardBy: 2 + Int(count))
                guard version == 5 else {
                    fail(context: context, reason: "只支持 SOCKS5（收到版本 \(version)）")
                    return
                }
                var reply = context.channel.allocator.buffer(capacity: 2)
                reply.writeBytes([0x05, 0x00])
                context.writeAndFlush(NIOAny(reply), promise: nil)
                state = .request

            case .request:
                guard buffer.readableBytes >= 4 else { return }
                let index = buffer.readerIndex
                let version: UInt8 = buffer.getInteger(at: index, as: UInt8.self) ?? 0
                let command: UInt8 = buffer.getInteger(at: index + 1, as: UInt8.self) ?? 0
                let addressType: UInt8 = buffer.getInteger(at: index + 3, as: UInt8.self) ?? 0

                var target: String?
                var consumed = 4

                switch addressType {
                case 0x01:
                    guard buffer.readableBytes >= 4 + 4 + 2 else { return }
                    let bytes = buffer.getBytes(at: index + 4, length: 4) ?? []
                    target = bytes.map(String.init).joined(separator: ".")
                    consumed += 4
                case 0x03:
                    guard buffer.readableBytes >= 5 else { return }
                    let length = Int(buffer.getInteger(at: index + 4, as: UInt8.self) ?? 0)
                    guard buffer.readableBytes >= 5 + length + 2 else { return }
                    target = buffer.getString(at: index + 5, length: length)
                    consumed += 1 + length
                case 0x04:
                    guard buffer.readableBytes >= 4 + 16 + 2 else { return }
                    let bytes = buffer.getBytes(at: index + 4, length: 16) ?? []
                    var groups: [String] = []
                    var offset = 0
                    while offset + 1 < bytes.count {
                        let value = (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
                        groups.append(String(format: "%x", value))
                        offset += 2
                    }
                    target = groups.joined(separator: ":")
                    consumed += 16
                default:
                    fail(context: context, reason: "不支持的 SOCKS 地址类型 \(addressType)")
                    return
                }

                guard buffer.readableBytes >= consumed + 2 else { return }
                let port = Int(buffer.getInteger(at: index + consumed, as: UInt16.self) ?? 0)
                buffer.moveReaderIndex(forwardBy: consumed + 2)

                guard version == 5, command == 0x01 else {
                    fail(context: context, reason: "只支持 CONNECT 命令")
                    return
                }
                guard let host = target, !host.isEmpty, port > 0 else {
                    fail(context: context, reason: "目标地址无效")
                    return
                }

                state = .connecting
                openChannel(context: context, host: host, port: port)
                return

            default:
                return
            }
        }
    }

    private func openChannel(context: ChannelHandlerContext, host: String, port: Int) {
        guard let origin = context.channel.remoteAddress ?? context.channel.localAddress else {
            fail(context: context, reason: "无法获取本地连接地址")
            return
        }

        let promise = sshChannel.eventLoop.makePromise(of: Channel.self)
        sshHandler.createChannel(
            promise,
            channelType: .directTCPIP(
                .init(targetHost: host, targetPort: port, originatorAddress: origin)
            ),
            nil
        )

        connectTimeout = context.eventLoop.scheduleTask(in: .seconds(25)) { [weak self] in
            guard let self, self.state == .connecting else { return }
            self.fail(context: context, reason: "SSH 服务器打开通道超时（\(host):\(port)）")
        }

        promise.futureResult.whenSuccess { [weak self] channel in
            guard let self else { return }
            self.connectTimeout?.cancel()
            self.connectTimeout = nil
            self.child = channel
            do {
                try channel.pipeline.syncOperations.addHandler(
                    SSHChildRelayHandler(peer: context.channel)
                )
            } catch {
                self.fail(context: context, reason: "SSH 子通道初始化失败")
                return
            }
            self.state = .forwarding
            var reply = context.channel.allocator.buffer(capacity: 10)
            reply.writeBytes([0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
            context.writeAndFlush(NIOAny(reply), promise: nil)
            self.flushBufferToChild(context: context)
        }
        promise.futureResult.whenFailure { [weak self] error in
            guard let self else { return }
            self.connectTimeout?.cancel()
            self.connectTimeout = nil
            self.lastError = error
            self.state = .closed
            self.buffer.clear()
            var reply = context.channel.allocator.buffer(capacity: 10)
            reply.writeBytes([0x05, 0x05, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
            context.writeAndFlush(NIOAny(reply)).whenComplete { _ in
                context.close(promise: nil)
            }
        }
    }

    private func fail(context: ChannelHandlerContext, reason: String) {
        lastError = SSHTunnelError(message: reason)
        state = .closed
        var reply = context.channel.allocator.buffer(capacity: 10)
        reply.writeBytes([0x05, 0x01, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
        context.writeAndFlush(NIOAny(reply)).whenComplete { _ in
            context.close(promise: nil)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        state = .closed
        connectTimeout?.cancel()
        connectTimeout = nil
        child?.close(promise: nil)
        child = nil
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        lastError = error
        child?.close(promise: nil)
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

// MARK: - 隧道

/// 一条 SSH 隧道：SSH 连接 + 本地 SOCKS5 监听
final class SSHTunnel {
    let host: String
    let port: Int
    let username: String
    private let password: String
    private let group: MultiThreadedEventLoopGroup

    private var sshChannel: Channel?
    private var listener: Channel?
    private var sshHandlerRef: NIOSSHHandler?
    private(set) var localPort: Int = 0
    private(set) var isRunning = false
    private(set) var hostKeyFingerprint: String?
    private(set) var lastError: String?

    var onError: ((String) -> Void)?

    init(host: String, port: Int, username: String, password: String) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    }

    /// 建立 SSH 连接并启动本地 SOCKS5，返回本地端口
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
        sshHandlerRef = sshHandler

        let serverBootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { [weak self] childChannel in
                guard let self, let handler = self.sshHandlerRef, let transport = self.sshChannel else {
                    return childChannel.eventLoop.makeFailedFuture(
                        SSHTunnelError(message: "SSH 连接未就绪")
                    )
                }
                return childChannel.pipeline.addHandler(
                    SOCKS5ServerHandler(
                        sshHandler: handler,
                        sshChannel: transport,
                        allocator: childChannel.allocator
                    )
                )
            }

        do {
            let server = try await serverBootstrap.bind(host: "127.0.0.1", port: 0).get()
            listener = server
            localPort = server.localAddress?.port ?? 0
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

    func stop() {
        isRunning = false
        listener?.close(promise: nil)
        listener = nil
        sshChannel?.close(promise: nil)
        sshChannel = nil
        sshHandlerRef = nil
        let group = self.group
        Task {
            try? await group.shutdownGracefully()
        }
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
        password: String
    ) async throws -> Int {
        lock.lock()
        if let existing = tunnels[key], existing.isRunning, existing.localPort > 0 {
            lock.unlock()
            return existing.localPort
        }
        let stale = tunnels.removeValue(forKey: key)
        statuses.removeValue(forKey: key)
        failures.removeValue(forKey: key)
        lock.unlock()

        stale?.stop()

        let tunnel = SSHTunnel(host: host, port: port, username: username, password: password)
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
