import Foundation
import Network
import WebKit

/// 把每个环境的代理配置写入独立的 WKWebsiteDataStore。
/// iOS 17 起 WebKit 提供 `proxyConfigurations`，因此**不需要** Network Extension，
/// 免费 Apple ID 签名也能用（这是本项目能在 Sideloadly 自签下工作的关键）。
enum ProxyApplier {
    struct Result {
        let ok: Bool
        let message: String
    }

    /// 建立 SSH 隧道并让 WebKit 走本地 SOCKS5；其它协议直接走原生代理
    static func apply(
        _ settings: ProxySettings,
        to store: WKWebsiteDataStore,
        tunnelKey: String
    ) async -> Result {
        guard settings.isUsable else {
            store.proxyConfigurations = []
            return Result(ok: true, message: "直连")
        }

        guard settings.proto == .ssh else {
            return apply(settings, to: store)
        }

        let host = settings.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, (1...65535).contains(settings.port) else {
            return Result(ok: false, message: "SSH 主机或端口无效")
        }

        do {
            let localPort = try await SSHTunnelManager.shared.start(
                key: tunnelKey,
                host: host,
                port: settings.port,
                username: settings.username,
                password: settings.password
            )
            guard let port = NWEndpoint.Port(rawValue: UInt16(localPort)) else {
                return Result(ok: false, message: "本地 SOCKS5 端口异常")
            }
            let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host("127.0.0.1"), port: port)
            store.proxyConfigurations = [ProxyConfiguration(socksv5Proxy: endpoint)]
            let status = await SSHTunnelManager.shared.status(key: tunnelKey)
            return Result(ok: true, message: status ?? "SSH 隧道已建立（127.0.0.1:\(localPort)）")
        } catch {
            return Result(ok: false, message: error.localizedDescription)
        }
    }

    static func apply(_ settings: ProxySettings, to store: WKWebsiteDataStore) -> Result {
        guard settings.isUsable else {
            // 清空代理 = 直连（该属性在 Swift 里为非可选数组）
            store.proxyConfigurations = []
            return Result(ok: true, message: "直连")
        }

        guard settings.proto != .ssh else {
            return Result(ok: false, message: "SSH 代理需要异步建立隧道")
        }

        guard (1...65535).contains(settings.port), let port = NWEndpoint.Port(rawValue: UInt16(settings.port)) else {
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
            // TLS 到代理本身（HTTP CONNECT over TLS）
            let tlsOptions = NWProtocolTLS.Options()
            configuration = ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: tlsOptions)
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
}
