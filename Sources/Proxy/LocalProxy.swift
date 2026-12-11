import Foundation
import NIOCore
import NIOPosix

/// 本地 SOCKS5 服务：把 WebKit 的流量交给某个上游（直连 / SSH 通道）。
/// WebKit 只认 HTTP CONNECT 与 SOCKS5，所以这是给 iOS 补网络策略的统一入口。
final class LocalProxy {
    private let group: EventLoopGroup
    private let upstream: SOCKSUpstream
    private var listener: Channel?
    private(set) var localPort: Int = 0
    private(set) var isRunning = false

    init(group: EventLoopGroup, upstream: SOCKSUpstream) {
        self.group = group
        self.upstream = upstream
    }

    var label: String { upstream.label }

    func start(host: String = "127.0.0.1") async throws -> Int {
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { [upstream] childChannel in
                childChannel.pipeline.addHandler(
                    LocalSOCKS5Handler(upstream: upstream, allocator: childChannel.allocator)
                )
            }
        let server = try await bootstrap.bind(host: host, port: 0).get()
        listener = server
        localPort = server.localAddress?.port ?? 0
        isRunning = true
        return localPort
    }

    func stop() {
        isRunning = false
        listener?.close(promise: nil)
        listener = nil
        localPort = 0
    }
}

/// SOCKS5（仅 CONNECT）→ 上游
final class LocalSOCKS5Handler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    private enum State {
        case greeting
        case request
        case connecting
        case forwarding
        case closed
    }

    private let upstream: SOCKSUpstream
    private var state: State = .greeting
    private var buffer: ByteBuffer
    private var handle: UpstreamHandle?
    private var connectTimeout: Scheduled<Void>?
    private(set) var lastError: Error?

    init(upstream: SOCKSUpstream, allocator: ByteBufferAllocator) {
        self.upstream = upstream
        self.buffer = allocator.buffer(capacity: 0)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var incoming = unwrapInboundIn(data)
        buffer.writeBuffer(&incoming)

        switch state {
        case .greeting, .request:
            processHandshake(context: context)
        case .forwarding:
            flushToUpstream()
        default:
            break
        }
    }

    private func flushToUpstream() {
        guard let handle, buffer.readableBytes > 0 else { return }
        let payload = buffer.readBytes(length: buffer.readableBytes) ?? []
        var out = ByteBufferAllocator().buffer(capacity: payload.count)
        out.writeBytes(payload)
        handle.write(out)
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
                        groups.append(String(format: "%x", (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])))
                        offset += 2
                    }
                    target = groups.joined(separator: ":")
                    consumed += 16
                default:
                    fail(context: context, reason: "不支持的地址类型 \(addressType)")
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
                open(context: context, host: host, port: port)
                return

            default:
                return
            }
        }
    }

    private func open(context: ChannelHandlerContext, host: String, port: Int) {
        connectTimeout = context.eventLoop.scheduleTask(in: .seconds(30)) { [weak self] in
            guard let self, self.state == .connecting else { return }
            self.fail(context: context, reason: "上游连接超时（\(host):\(port)）")
        }

        upstream.open(host: host, port: port, local: context.channel).whenComplete { [weak self] result in
            guard let self else { return }
            self.connectTimeout?.cancel()
            self.connectTimeout = nil

            switch result {
            case let .success(handle):
                self.handle = handle
                self.state = .forwarding
                var reply = context.channel.allocator.buffer(capacity: 10)
                reply.writeBytes([0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
                context.writeAndFlush(NIOAny(reply), promise: nil)
                self.flushToUpstream()
            case let .failure(error):
                self.lastError = error
                self.fail(context: context, reason: error.localizedDescription)
            }
        }
    }

    private func fail(context: ChannelHandlerContext, reason: String) {
        if lastError == nil { lastError = LocalProxyError(message: reason) }
        state = .closed
        buffer.clear()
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
        handle?.close()
        handle = nil
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        lastError = error
        handle?.close()
        context.close(promise: nil)
    }
}

struct LocalProxyError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// MARK: - 管理器（每个环境一个本地代理）

final class LocalProxyManager {
    struct Running {
        let proxy: LocalProxy
        let group: EventLoopGroup
    }

    static let shared = LocalProxyManager()

    private let lock = NSLock()
    private var running: [String: Running] = [:]
    private var statuses: [String: String] = [:]

    func startDirect(key: String, preference: IPPreference) async throws -> Int {
        let label = "直连（\(DNSResolver.familyName(preference.family))）"
        lock.lock()
        if let existing = running[key], existing.proxy.isRunning, existing.proxy.localPort > 0 {
            let port = existing.proxy.localPort
            lock.unlock()
            return port
        }
        let stale = running.removeValue(forKey: key)
        lock.unlock()
        stale?.proxy.stop()
        (stale?.group as? MultiThreadedEventLoopGroup)?.shutdownGracefully { _ in }

        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let proxy = LocalProxy(group: group, upstream: DirectUpstream(family: preference.family))
        do {
            let port = try await proxy.start()
            lock.lock()
            running[key] = Running(proxy: proxy, group: group)
            statuses[key] = "本地代理 127.0.0.1:\(port) → \(label)"
            lock.unlock()
            return port
        } catch {
            group.shutdownGracefully { _ in }
            throw error
        }
    }

    func status(key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return statuses[key]
    }

    func stop(key: String) {
        lock.lock()
        let item = running.removeValue(forKey: key)
        statuses.removeValue(forKey: key)
        lock.unlock()
        item?.proxy.stop()
        (item?.group as? MultiThreadedEventLoopGroup)?.shutdownGracefully { _ in }
    }

    func stopAll() {
        lock.lock()
        let all = running.values
        running.removeAll()
        statuses.removeAll()
        lock.unlock()
        for item in all {
            item.proxy.stop()
            (item.group as? MultiThreadedEventLoopGroup)?.shutdownGracefully { _ in }
        }
    }
}
