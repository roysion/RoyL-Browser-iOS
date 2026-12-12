import Foundation
import WebKit

/// 一个环境对应一个 WebSession：独立的 WKWebsiteDataStore（Cookie/缓存/存储完全隔离）
/// + 独立的代理 + 独立的注入脚本。
@MainActor
final class WebSession {
    let profile: Profile
    let store: WKWebsiteDataStore
    private(set) var proxyMessage: String = "直连"
    private(set) var proxyOK: Bool = true
    /// 上一次应用到 store 的本地 SOCKS 端口（0 表示没走本地代理）
    private(set) var appliedProxyPort: Int = 0

    init(profile: Profile) {
        self.profile = profile

        let identifier = UUID(uuidString: profile.storageKey) ?? UUID()
        // 注意：默认共享 store 会忽略代理配置，必须使用独立 store。
        // 持久化 store 让环境数据在 App 重启后仍然保留。
        let store = WKWebsiteDataStore(forIdentifier: identifier)
        self.store = store

        // 代理在 activateProxy() 里异步应用（SSH 需要先建隧道）

    }

    /// 每个标签页需要独立的 configuration（WKWebView 会复制它），
    /// 但共享同一个 WKWebsiteDataStore，保证同环境内的 Cookie 互通。
    func makeTabConfiguration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        // 很多站点（含 SPA 菜单）用 window.open 做跳转；默认 false 会被 WebKit 静默丢弃，
        // 表现就是"点击没有任何反应"。
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        #endif
        #if os(iOS)
        if #available(iOS 15.4, *) {
            configuration.preferences.isElementFullscreenEnabled = true
        }
        #endif
        configuration.suppressesIncrementalRendering = false

        let controller = WKUserContentController()
        for script in InjectionBuilder.userScripts(for: profile) {
            controller.addUserScript(script)
        }
        configuration.userContentController = controller
        return configuration
    }

    /// 应用该环境的代理（SSH 会先建立隧道），必须在创建 WKWebView 之前调用
    func activateProxy() async -> (ok: Bool, message: String) {
        let result = await ProxyApplier.apply(
            profile.proxy,
            to: store,
            tunnelKey: profile.storageKey,
            preference: profile.ipPreferenceValue
        )
        proxyMessage = result.message
        proxyOK = result.ok
        appliedProxyPort = result.port ?? 0
        return (result.ok, result.message)
    }

    /// 导入用户提供的 Cookie JSON（数组：[{name,value,domain,path,secure,httpOnly,expires}]）
    func importCookiesIfNeeded(completion: (() -> Void)? = nil) {
        let raw = profile.cookiesJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            completion?()
            return
        }
        guard let data = raw.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !list.isEmpty else {
            completion?()
            return
        }

        var cookies: [HTTPCookie] = []
        for item in list {
            let name = item["name"] as? String ?? ""
            let value = item["value"] as? String ?? ""
            let domain = item["domain"] as? String ?? ""
            let path = item["path"] as? String ?? "/"
            guard !name.isEmpty, !domain.isEmpty else { continue }
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: name,
                .value: value,
                .domain: domain,
                .path: path
            ]
            if let secure = item["secure"] as? Bool, secure {
                properties[.secure] = "TRUE"
            }
            if let httpOnly = item["httpOnly"] as? Bool, httpOnly {
                properties[HTTPCookiePropertyKey(rawValue: "HttpOnly")] = "TRUE"
            }
            if let expires = item["expires"] as? Double {
                properties[.expires] = Date(timeIntervalSince1970: expires)
            } else if let expires = item["expires"] as? Int {
                properties[.expires] = Date(timeIntervalSince1970: TimeInterval(expires))
            }
            if let cookie = HTTPCookie(properties: properties) {
                cookies.append(cookie)
            }
        }

        guard !cookies.isEmpty else {
            completion?()
            return
        }
        let group = DispatchGroup()
        for cookie in cookies {
            group.enter()
            store.httpCookieStore.setCookie(cookie) {
                group.leave()
            }
        }
        group.notify(queue: .main) {
            completion?()
        }
    }

    /// 清空该环境全部数据（Cookie、缓存、IndexedDB、localStorage…）
    func clearAllData(completion: @escaping () -> Void) {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let since = Date(timeIntervalSince1970: 0)
        store.removeData(ofTypes: types, modifiedSince: since) {
            DispatchQueue.main.async { completion() }
        }
    }

    nonisolated static func wipeStore(identifier: String, completion: @escaping () -> Void) {
        guard let uuid = UUID(uuidString: identifier) else {
            completion()
            return
        }
        WKWebsiteDataStore.remove(forIdentifier: uuid) { _ in
            DispatchQueue.main.async { completion() }
        }
    }
}
