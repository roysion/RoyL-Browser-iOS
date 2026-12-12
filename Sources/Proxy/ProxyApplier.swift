import Foundation
import Network
import NIOCore
import WebKit

/// 把每个环境的代理 / IP 策略写入独立的 WKWebsiteDataStore。
/// iOS 17 起 WebKit 提供 `proxyConfigurations`，因此**不需要** Network Extension，
/// 免费 Apple ID 签名也能用（这是本项目能在 Sideloadly 自签下工作的关键）。
enum ProxyApplier {
    struct Result {
        let ok: Bool
        let message: String
        /// 走本地 SOCKS 时记录实际端口，便于判断代理是否换过
        let port: Int?

        init(ok: Bool, message: String, port: Int? = nil) {
            self.ok = ok
            self.message = message
            self.port = port
        }
    }

    /// 统一入口：按代理协议 + IP 协议偏好决定是直连、原生代理，还是走 App 内置本地代理。
    static func apply(
        _ settings: ProxySettings,
        to store: WKWebsiteDataStore,
        tunnelKey: String,
        preference: IPPreference = .auto
    ) async -> Result {
        // 1) SSH：始终通过内置隧道
        if settings.proto == .ssh {
            guard settings.isUsable else {
                return Result(ok: false, message: "SSH 主机或端口未填写")
            }
            do {
                let localPort = try await SSHTunnelManager.shared.start(
                    key: tunnelKey,
                    host: settings.host.trimmingCharacters(in: .whitespacesAndNewlines),
                    port: settings.port,
                    username: settings.username,
                    password: settings.password,
                    family: preference.family
                )
                try setLocalSocks(store: store, port: localPort)
                return Result(
                    ok: true,
                    message: SSHTunnelManager.shared.status(key: tunnelKey)
                        ?? "SSH 隧道已建立（127.0.0.1:\(localPort)）",
                    port: localPort
                )
            } catch {
                return Result(ok: false, message: error.localizedDescription)
            }
        }

        // 2) 不需要强制协议族：保持原生行为
        guard preference != .auto else {
            return apply(settings, to: store)
        }

        // 3) 直连 + 强制协议族：本地 SOCKS5 自己解析 DNS
        if !settings.isUsable {
            do {
                let localPort = try await LocalProxyManager.shared.startDirect(
                    key: tunnelKey,
                    preference: preference
                )
                try setLocalSocks(store: store, port: localPort)
                return Result(
                    ok: true,
                    message: LocalProxyManager.shared.status(key: tunnelKey)
                        ?? "本地代理 127.0.0.1:\(localPort)",
                    port: localPort
                )
            } catch {
                return Result(ok: false, message: error.localizedDescription)
            }
        }

        // 4) 外部代理 + 强制协议族：先把代理主机解析成目标协议族的 IP
        do {
            let resolved = try resolveProxyHost(settings, preference: preference)
            return apply(resolved, to: store)
        } catch {
            return Result(ok: false, message: error.localizedDescription)
        }
    }

    /// 同步路径：HTTP / HTTPS / SOCKS5 原生代理，或直连
    static func apply(_ settings: ProxySettings, to store: WKWebsiteDataStore) -> Result {
        guard settings.isUsable else {
            store.proxyConfigurations = []
            return Result(ok: true, message: "直连")
        }
        guard settings.proto != .ssh else {
            return Result(ok: false, message: "SSH 代理需要异步建立隧道")
        }
        guard (1...65535).contains(settings.port),
              let port = NWEndpoint.Port(rawValue: UInt16(settings.port)) else {
            return Result(ok: false, message: "端口无效：\(settings.port)")
        }

        let host = settings.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            return Result(ok: false, message: "代理主机为空")
        }

        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: port)
        let configuration: ProxyConfiguration

        switch settings.proto {
        case .socks5:
            configuration = ProxyConfiguration(socksv5Proxy: endpoint)
        case .https:
            configuration = ProxyConfiguration(
                httpCONNECTProxy: endpoint,
                tlsOptions: NWProtocolTLS.Options()
            )
        case .http:
            configuration = ProxyConfiguration(httpCONNECTProxy: endpoint)
        case .ssh:
            return Result(ok: false, message: "SSH 代理需要异步建立隧道")
        }

        if !settings.username.isEmpty || !settings.password.isEmpty {
            configuration.applyCredential(username: settings.username, password: settings.password)
        }

        store.proxyConfigurations = [configuration]
        return Result(ok: true, message: settings.summary)
    }

    // MARK: - 辅助

    private static func setLocalSocks(store: WKWebsiteDataStore, port: Int) throws {
        guard (1...65535).contains(port), let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            throw ProxyApplyError(message: "本地代理端口异常：\(port)")
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host("127.0.0.1"), port: nwPort)
        store.proxyConfigurations = [ProxyConfiguration(socksv5Proxy: endpoint)]
    }

    /// WebKit 自己解析代理域名时无法控制 v4/v6，这里先按偏好解析成 IP 字面量
    private static func resolveProxyHost(
        _ settings: ProxySettings,
        preference: IPPreference
    ) throws -> ProxySettings {
        let host = settings.host.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = settings
        if (try? SocketAddress(ipAddress: host, port: settings.port)) != nil {
            return result
        }
        let address = try DNSResolver.resolveFirst(
            host: host,
            port: settings.port,
            family: preference.family
        )
        guard let ip = address.ipAddress else {
            throw DNSResolverError.failure(
                "代理主机 \(host) 无法解析为 \(DNSResolver.familyName(preference.family)) 地址"
            )
        }
        result.host = ip
        return result
    }
}

struct ProxyApplyError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
