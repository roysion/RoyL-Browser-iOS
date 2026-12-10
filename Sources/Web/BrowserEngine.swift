import Foundation
import SwiftUI
import UIKit
import WebKit

struct ProbeRow: Identifiable {
    let id = UUID()
    let name: String
    let value: String
}

/// 弱引用转发，避免 WKUserContentController 强引用造成循环
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

/// 一个浏览器窗口 = 一个环境实例。
/// 代理（尤其是 SSH 隧道）需要异步建立，所以 WKWebView 在 prepare() 之后才创建，
/// 避免"隧道还没起来，页面已经直连出去"的泄漏。
final class BrowserEngine: NSObject, ObservableObject {
    let profile: Profile
    let session: WebSession

    @Published private(set) var webView: WKWebView?
    @Published var preparing = true
    @Published var addressText: String = ""
    @Published var pageTitle: String = ""
    @Published var isLoading: Bool = false
    @Published var progress: Double = 0
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var proxyMessage: String = ""
    @Published var probeRows: [ProbeRow] = []
    @Published var probeError: String?
    @Published var showProbeSheet = false
    @Published var lastError: String?
    @Published var consoleLines: [String] = []

    private var observations: [NSKeyValueObservation] = []

    init(profile: Profile) {
        self.profile = profile
        self.session = WebSession(profile: profile)
        super.init()
        addressText = profile.homepage
        proxyMessage = "准备中…"
    }

    deinit {
        observations.forEach { $0.invalidate() }
    }

    /// 建立代理隧道 → 创建 WKWebView → 打开起始页
    func prepare() async {
        guard webView == nil else { return }
        preparing = true
        lastError = nil

        let proxy = await session.activateProxy()
        proxyMessage = proxy.message
        guard proxy.ok else {
            preparing = false
            lastError = proxy.message
            return
        }

        let webView = WKWebView(frame: .zero, configuration: session.configuration)
        webView.customUserAgent = profile.effectiveUA
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = self
        webView.uiDelegate = self
        session.configuration.userContentController.add(WeakScriptMessageHandler(self), name: "royl")

        self.webView = webView
        bindObservers(webView)
        preparing = false

        session.importCookiesIfNeeded()
        openStartPage()
    }

    private func bindObservers(_ webView: WKWebView) {
        observations.append(webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, change in
            guard let self else { return }
            let value = change.newValue ?? 0
            DispatchQueue.main.async { self.progress = value }
        })
        observations.append(webView.observe(\.title, options: [.new]) { [weak self] _, change in
            guard let self else { return }
            let value = change.newValue ?? ""
            DispatchQueue.main.async { self.pageTitle = value ?? "" }
        })
        observations.append(webView.observe(\.url, options: [.new]) { [weak self] _, change in
            guard let self else { return }
            let value: URL? = change.newValue ?? nil
            DispatchQueue.main.async {
                if let url = value, url.absoluteString != "about:blank" {
                    self.addressText = url.absoluteString
                }
            }
        })
        observations.append(webView.observe(\.canGoBack, options: [.new]) { [weak self] _, change in
            guard let self else { return }
            let value = change.newValue ?? false
            DispatchQueue.main.async { self.canGoBack = value }
        })
        observations.append(webView.observe(\.canGoForward, options: [.new]) { [weak self] _, change in
            guard let self else { return }
            let value = change.newValue ?? false
            DispatchQueue.main.async { self.canGoForward = value }
        })
    }

    // MARK: - 导航

    func openStartPage() {
        guard let webView else { return }
        webView.loadHTMLString(StartPage.html(profile: profile), baseURL: URL(string: "https://start.royl.local/"))
    }

    func load(url: URL) {
        guard let webView else { return }
        webView.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 45))
    }

    func submit(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        if let url = URL(string: text), let scheme = url.scheme, scheme.hasPrefix("http") {
            load(url: url)
            return
        }
        if !text.contains(" "), text.contains("."), let url = URL(string: "https://\(text)") {
            load(url: url)
            return
        }
        let encoded = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text
        if let url = URL(string: "https://www.bing.com/search?q=\(encoded)") {
            load(url: url)
        }
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() { webView?.reload() }
    func stop() { webView?.stopLoading() }

    func clearEnvironmentData(completion: @escaping () -> Void) {
        session.clearAllData(completion: completion)
    }

    // MARK: - 指纹检测

    func runProbe() {
        guard let webView else {
            probeError = "页面尚未就绪"
            return
        }
        probeError = nil
        webView.evaluateJavaScript(FingerprintProbe.script()) { [weak self] result, error in
            guard let self else { return }
            if let error {
                self.probeError = "检测失败：\(error.localizedDescription)"
                self.probeRows = []
                return
            }
            guard let json = result as? String,
                  let data = json.data(using: .utf8),
                  let pairs = try? JSONSerialization.jsonObject(with: data) as? [[String]] else {
                self.probeError = "检测结果解析失败"
                self.probeRows = []
                return
            }
            self.probeRows = pairs.compactMap { pair in
                guard pair.count >= 2 else { return nil }
                return ProbeRow(name: pair[0], value: pair[1])
            }
        }
    }
}

// MARK: - WKNavigationDelegate

extension BrowserEngine: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        lastError = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        if let url = webView.url, url.absoluteString != "about:blank",
           !url.absoluteString.hasPrefix("https://start.royl.local") {
            addressText = url.absoluteString
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        lastError = error.localizedDescription
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        lastError = error.localizedDescription
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        if let scheme = url.scheme?.lowercased(),
           scheme != "http", scheme != "https", scheme != "about", scheme != "file", scheme != "data" {
            if navigationAction.navigationType == .linkActivated {
                UIApplication.shared.open(url)
            }
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }
}

// MARK: - WKUIDelegate

extension BrowserEngine: WKUIDelegate {
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: webView.url?.host, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
        if let host = topViewController() {
            host.present(alert, animated: true)
        } else {
            completionHandler()
        }
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: webView.url?.host, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
        if let host = topViewController() {
            host.present(alert, animated: true)
        } else {
            completionHandler(true)
        }
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: webView.url?.host, message: prompt, preferredStyle: .alert)
        alert.addTextField { field in field.text = defaultText }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in
            completionHandler(alert.textFields?.first?.text)
        })
        if let host = topViewController() {
            host.present(alert, animated: true)
        } else {
            completionHandler(nil)
        }
    }
}

// MARK: - WKScriptMessageHandler

extension BrowserEngine: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let text = message.body as? String else { return }
        if text == "__probe__" {
            runProbe()
            showProbeSheet = true
            return
        }
        consoleLines.append(text)
        if consoleLines.count > 200 {
            consoleLines.removeFirst(consoleLines.count - 200)
        }
    }
}

// MARK: - 顶层控制器

func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
        ?? scenes.first?.windows.first
    guard var controller = window?.rootViewController else { return nil }
    while let presented = controller.presentedViewController {
        controller = presented
    }
    return controller
}
