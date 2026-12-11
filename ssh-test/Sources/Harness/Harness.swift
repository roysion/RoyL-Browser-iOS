import Foundation
import NIOCore
import NIOPosix
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// 用真实 sshd 验证 SSHTunnel：启动隧道 → 通过本地 SOCKS5 取 HTTP 源站内容。
///
/// 环境变量：
///   SSH_HOST / SSH_PORT / SSH_USER / SSH_PASS   SSH 服务器
///   TARGET                                     通过隧道访问的目标 host:port
@main
struct Harness {
    static func main() async {
        let env = ProcessInfo.processInfo.environment
        let host = env["SSH_HOST"] ?? "127.0.0.1"
        let port = Int(env["SSH_PORT"] ?? "2222") ?? 2222
        let user = env["SSH_USER"] ?? "testuser"
        let pass = env["SSH_PASS"] ?? "testpass"
        let target = env["TARGET"] ?? "127.0.0.1:8081"

        print("SSH   : \(user)@\(host):\(port)")
        print("目标  : \(target)")

        let tunnel = SSHTunnel(host: host, port: port, username: user, password: pass)
        tunnel.onError = { message in
            print("tunnel error: \(message)")
        }

        var failures: [String] = []
        do {
            let localPort = try await tunnel.start()
            print("本地 SOCKS5: 127.0.0.1:\(localPort)（主机密钥指纹 \(tunnel.hostKeyFingerprint ?? "-")）")

            let response = try fetchThroughSOCKS(port: localPort, target: target)
            print("--- 响应 ---")
            print(response.trimmingCharacters(in: .whitespacesAndNewlines))
            print("-----------")

            guard response.contains("ROYL_OK") else {
                print("FAIL: 响应里没有 ROYL_OK")
                tunnel.stop()
                exit(1)
            }

            print("PASS: SSH 隧道 → 本地 SOCKS5 → 目标站点 全链路可用")
            tunnel.stop()
        } catch {
            print("FAIL(ssh): \(error.localizedDescription)")
            failures.append("ssh")
        }

        // 直连代理 + 协议族强制
        let ipv4OK = await testDirect(family: AF_INET, name: "强制 IPv4", target: target)
        let ipv6OK = await testDirect(family: AF_INET6, name: "强制 IPv6", target: env["TARGET6"] ?? "[::1]:8082")
        if ipv4OK == false { failures.append("ipv4") }
        if ipv6OK == false { failures.append("ipv6") }

        if failures.isEmpty {
            print("ALL PASS: SSH 隧道 / 直连 IPv4 / 直连 IPv6")
            exit(0)
        }
        print("FAILED cases: \(failures.joined(separator: ", "))")
        exit(1)
    }

    static func testDirect(family: Int32, name: String, target: String) async -> Bool {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let proxy = LocalProxy(group: group, upstream: DirectUpstream(family: family))
        var ok = false
        do {
            let port = try await proxy.start()
            print("[\(name)] 本地 SOCKS5: 127.0.0.1:\(port) → \(proxy.label)")
            let response = try fetchThroughSOCKS(port: port, target: target)
            ok = response.contains("ROYL_OK")
            print(ok ? "PASS(\(name)): 通过 \(DNSResolver.familyName(family)) 取到内容"
                     : "FAIL(\(name)): 响应异常 \(response.prefix(120))")
        } catch {
            print("FAIL(\(name)): \(error.localizedDescription)")
        }
        proxy.stop()
        group.shutdownGracefully { _ in }
        return ok
    }

    static func fetchThroughSOCKS(port: Int, target: String) throws -> String {
        guard let (targetHost, targetPortValue) = splitTarget(target) else {
            throw HarnessError(message: "TARGET 必须是 host:port")
        }
        let targetPort = UInt16(targetPortValue)

        #if canImport(Glibc)
        let socketType = Int32(SOCK_STREAM.rawValue)
        #else
        let socketType = SOCK_STREAM
        #endif
        let fd = socket(AF_INET, socketType, 0)
        guard fd >= 0 else { throw HarnessError(message: "socket() 失败") }
        defer { close(fd) }

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")

        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                connect(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { throw HarnessError(message: "连接本地 SOCKS5 失败") }

        // 1) 握手：VER=5, NMETHODS=1, METHODS=[0x00]
        try writeAll(fd: fd, bytes: [0x05, 0x01, 0x00])
        let greeting = try readExactly(fd: fd, count: 2)
        guard greeting[0] == 0x05, greeting[1] == 0x00 else {
            throw HarnessError(message: "SOCKS5 握手被拒绝")
        }

        // 2) CONNECT：IPv4 或域名
        var request: [UInt8] = [0x05, 0x01, 0x00]
        let hostBytes = Array(targetHost.utf8)
        if let ipv4 = parseIPv4(targetHost) {
            request.append(0x01)
            request.append(contentsOf: ipv4)
        } else {
            request.append(0x03)
            request.append(UInt8(hostBytes.count))
            request.append(contentsOf: hostBytes)
        }
        request.append(UInt8(targetPort >> 8))
        request.append(UInt8(targetPort & 0xff))
        try writeAll(fd: fd, bytes: request)

        let replyHead = try readExactly(fd: fd, count: 4)
        guard replyHead[0] == 0x05, replyHead[1] == 0x00 else {
            throw HarnessError(message: "SOCKS5 CONNECT 失败，REP=\(replyHead[1])")
        }
        switch replyHead[3] {
        case 0x01: _ = try readExactly(fd: fd, count: 4 + 2)
        case 0x03:
            let length = try readExactly(fd: fd, count: 1)[0]
            _ = try readExactly(fd: fd, count: Int(length) + 2)
        case 0x04: _ = try readExactly(fd: fd, count: 16 + 2)
        default: throw HarnessError(message: "未知 ATYP")
        }

        // 3) HTTP GET
        let http = "GET /index.html HTTP/1.1\r\nHost: \(targetHost)\r\nConnection: close\r\n\r\n"
        try writeAll(fd: fd, bytes: Array(http.utf8))

        var buffer = [UInt8](repeating: 0, count: 4096)
        var output = ""
        while true {
            let read = recv(fd, &buffer, buffer.count, 0)
            if read <= 0 { break }
            if let chunk = String(bytes: buffer[0..<read], encoding: .utf8) {
                output += chunk
                if output.contains("ROYL_OK") { break }
            }
        }
        return output
    }

    static func splitTarget(_ text: String) -> (String, Int)? {
        if text.hasPrefix("["), let close = text.firstIndex(of: "]") {
            let host = String(text[text.index(after: text.startIndex)..<close])
            let rest = String(text[text.index(after: close)...])
            let portText = rest.hasPrefix(":") ? String(rest.dropFirst()) : rest
            guard let port = Int(portText) else { return nil }
            return (host, port)
        }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let port = Int(parts[1]) else { return nil }
        return (String(parts[0]), port)
    }

    static func parseIPv4(_ text: String) -> [UInt8]? {
        let parts = text.split(separator: ".")
        guard parts.count == 4 else { return nil }
        var bytes: [UInt8] = []
        for part in parts {
            guard let value = UInt8(part) else { return nil }
            bytes.append(value)
        }
        return bytes
    }

    static func writeAll(fd: Int32, bytes: [UInt8]) throws {
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { pointer -> Int in
                let base = pointer.baseAddress!.advanced(by: offset)
                return send(fd, base, bytes.count - offset, 0)
            }
            guard written > 0 else { throw HarnessError(message: "写入失败") }
            offset += written
        }
    }

    static func readExactly(fd: Int32, count: Int) throws -> [UInt8] {
        var result = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: 256)
        while result.count < count {
            let wanted = min(buffer.count, count - result.count)
            let read = recv(fd, &buffer, wanted, 0)
            guard read > 0 else { throw HarnessError(message: "读取失败（连接提前关闭）") }
            result.append(contentsOf: buffer[0..<read])
        }
        return result
    }
}

struct HarnessError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
