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

    static func apply(_ settings: ProxySettings, to store: WKWebsiteDataStore) -> Result {
        guard settings.isUsable else {
            // 清空代理 = 直连（该属性在 Swift 里为非可选数组）
            store.proxyConfigurations = []
            return Result(ok: true, message: "直连")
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
        }

        if !settings.username.isEmpty || !settings.password.isEmpty {
            configuration.applyCredential(username: settings.username, password: settings.password)
        }

        store.proxyConfigurations = [configuration]
        return Result(ok: true, message: settings.summary)
    }
}
