import Foundation
import NIOCore
import NIOPosix

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// MARK: - IP 协议偏好

enum IPPreference: String, CaseIterable, Identifiable {
    case auto
    case ipv4
    case ipv6

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "自动"
        case .ipv4: return "强制 IPv4"
        case .ipv6: return "强制 IPv6"
        }
    }

    /// getaddrinfo 的 ai_family；nil = AF_UNSPEC
    var family: Int32? {
        switch self {
        case .auto: return nil
        case .ipv4: return AF_INET
        case .ipv6: return AF_INET6
        }
    }
}

// MARK: - DNS

enum DNSResolverError: LocalizedError {
    case failure(String)
    case noAddress(String, Int, String)

    var errorDescription: String? {
        switch self {
        case let .failure(message): return message
        case let .noAddress(host, port, family):
            return "解析 \(host):\(port) 没有拿到 \(family) 地址"
        }
    }
}

enum DNSResolver {
    /// 阻塞式解析（必须在后台线程调用），按首选协议族返回地址列表
    static func resolve(host: String, port: Int, family: Int32?) throws -> [SocketAddress] {
        var hints = addrinfo()
        hints.ai_family = family ?? AF_UNSPEC
        #if canImport(Glibc)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = SOCK_STREAM
        #endif
        // 不用 AI_ADDRCONFIG：否则在没有全局 IPv6 的网络上，"强制 IPv6" 会直接解析失败；
        // 强制模式应该真的去尝试 v6，失败时给出明确错误。
        hints.ai_flags = 0

        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &result)
        guard status == 0, let head = result else {
            let message = String(cString: gai_strerror(status))
            throw DNSResolverError.failure("DNS 解析失败（\(host)）：\(message)")
        }
        defer { freeaddrinfo(head) }

        var addresses: [SocketAddress] = []
        var pointer: UnsafeMutablePointer<addrinfo>? = head
        while let info = pointer?.pointee {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if let sockaddrPointer = info.ai_addr,
               getnameinfo(sockaddrPointer, info.ai_addrlen,
                           &buffer, socklen_t(buffer.count),
                           nil, 0, NI_NUMERICHOST) == 0 {
                let numeric = String(cString: buffer)
                if let address = try? SocketAddress(ipAddress: numeric, port: port) {
                    addresses.append(address)
                }
            }
            pointer = info.ai_next
        }

        guard !addresses.isEmpty else {
            throw DNSResolverError.noAddress(host, port, familyName(family))
        }
        return addresses
    }

    static func resolveFirst(host: String, port: Int, family: Int32?) throws -> SocketAddress {
        let list = try resolve(host: host, port: port, family: family)
        return list[0]
    }

    static func familyName(_ family: Int32?) -> String {
        switch family {
        case AF_INET: return "IPv4"
        case AF_INET6: return "IPv6"
        default: return "任意"
        }
    }
}

// MARK: - 上游连接抽象

/// 一条可读写字节的上游连接（直连 / SSH 通道）
final class UpstreamHandle {
    let channel: Channel
    private let writer: (ByteBuffer) -> Void

    init(channel: Channel, writer: @escaping (ByteBuffer) -> Void) {
        self.channel = channel
        self.writer = writer
    }

    func write(_ buffer: ByteBuffer) {
        writer(buffer)
    }

    func close() {
        channel.close(promise: nil)
    }
}

protocol SOCKSUpstream: AnyObject {
    var label: String { get }
    func open(host: String, port: Int, local: Channel) -> EventLoopFuture<UpstreamHandle>
}

/// 直连上游：自己解析 DNS（可强制 IPv4/IPv6），按顺序尝试地址
final class DirectUpstream: SOCKSUpstream {
    let family: Int32?
    private var fallbackTried = false

    init(family: Int32?) {
        self.family = family
    }

    var label: String {
        "直连（\(DNSResolver.familyName(family))）"
    }

    func open(host: String, port: Int, local: Channel) -> EventLoopFuture<UpstreamHandle> {
        let eventLoop = local.eventLoop
        let promise = eventLoop.makePromise(of: UpstreamHandle.self)
        fallbackTried = false

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let addresses = try DNSResolver.resolve(host: host, port: port, family: self.family)
                eventLoop.execute {
                    self.connect(addresses: addresses, index: 0, port: port, local: local, promise: promise, host: host)
                }
            } catch {
                eventLoop.execute { promise.fail(error) }
            }
        }
        return promise.futureResult
    }

    private func connect(
        addresses: [SocketAddress],
        index: Int,
        port: Int,
        local: Channel,
        promise: EventLoopPromise<UpstreamHandle>,
        host: String
    ) {
        guard index < addresses.count else {
            // 指定协议族的地址全部连不上：回退到任意协议族，避免整站 -1004
            if family != nil, !fallbackTried {
                fallbackTried = true
                let eventLoop = local.eventLoop
                DispatchQueue.global(qos: .userInitiated).async {
                    if let list = try? DNSResolver.resolve(host: host, port: port, family: nil) {
                        eventLoop.execute {
                            self.connect(addresses: list, index: 0, port: port, local: local, promise: promise, host: host)
                        }
                    } else {
                        eventLoop.execute {
                            promise.fail(DNSResolverError.noAddress(host, port, DNSResolver.familyName(self.family)))
                        }
                    }
                }
                return
            }
            promise.fail(DNSResolverError.noAddress(host, port, DNSResolver.familyName(family)))
            return
        }
        let eventLoop = local.eventLoop
        let address = addresses[index]

        ClientBootstrap(group: eventLoop)
            .channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY), value: 1)
            .connect(to: address)
            .whenComplete { result in
                switch result {
                case let .success(channel):
                    channel.pipeline.addHandler(ByteRelayHandler(peer: local)).whenComplete { addResult in
                        switch addResult {
                        case .success:
                            let handle = UpstreamHandle(channel: channel) { buffer in
                                channel.writeAndFlush(buffer, promise: nil)
                            }
                            promise.succeed(handle)
                        case .failure(let error):
                            channel.close(promise: nil)
                            promise.fail(error)
                        }
                    }
                case .failure:
                    self.connect(addresses: addresses, index: index + 1, port: port, local: local, promise: promise, host: host)
                }
            }
    }
}

/// 上游 → 本地（纯字节）
final class ByteRelayHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    private let peer: Channel

    init(peer: Channel) {
        self.peer = peer
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buffer = unwrapInboundIn(data)
        peer.writeAndFlush(buffer, promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        peer.close(promise: nil)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        peer.close(promise: nil)
    }
}
