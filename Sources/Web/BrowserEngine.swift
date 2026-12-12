import Combine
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

/// 一个环境 = 一个 BrowserEngine，内部可以开多个标签页。
/// 必须是 MainActor：WKWebView / WKWebViewConfiguration 只能在主线程创建与访问，
/// 否则 WebKit 会在后台线程断言崩溃（EXC_BREAKPOINT @ defaultWebpagePreferences）。
@MainActor
final class BrowserEngine: NSObject, ObservableObject {
    let profile: Profile
    let session: WebSession

    @Published private(set) var tabs: [BrowserTab] = []
    @Published var activeTabID: UUID?
    @Published var preparing = true
    @Published var proxyMessage: String = ""
    @Published var lastError: String?
    @Published var probeRows: [ProbeRow] = []
    @Published var probeError: String?
    @Published var showProbeSheet = false
    @Published var showBookmarks = false
    @Published var showHistory = false
    @Published var showDownloads = false
    @Published var diagnostic: String?
    @Published var showDiagnostic = false
    @Published var slowLoading = false
    /// 页面（含各 iframe）上报的失败请求
    @Published private(set) var netLog: [String] = []
    @Published var showFindBar = false
    @Published var findText = ""
    @Published var findStatus: String?
    @Published var showShareSheet = false
    @Published var toast: String?

    private var observations: [UUID: [NSKeyValueObservation]] = [:]
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var cancellables = Set<AnyCancellable>()
    private var downloadItems: [ObjectIdentifier: UUID] = [:]
    private var downloadProgressObservations: [UUID: NSKeyValueObservation] = [:]
    private var toastTimer: Timer?

    var activeTab: BrowserTab? {
        guard let activeTabID else { return tabs.first }
        return tabs.first { $0.id == activeTabID } ?? tabs.first
    }

    var canGoBack: Bool { activeTab?.canGoBack ?? false }
    var canGoForward: Bool { activeTab?.canGoForward ?? false }
    var isLoading: Bool { activeTab?.isLoading ?? false }
    var progress: Double { activeTab?.progress ?? 0 }
    var addressText: String {
        guard let tab = activeTab else { return "" }
        return tab.isStartPage ? "" : tab.urlString
    }

    init(profile: Profile) {
        self.profile = profile
        self.session = WebSession(profile: profile)
        super.init()
        proxyMessage = "准备中…"
    }

    // MARK: - 生命周期

    func prepare() async {
        lastError = nil
        // 环境常驻时也要重新确认代理：SSH 隧道可能在后台被杀掉，
        // store 里还指着已经不存在的本地端口，表现就是所有网站「无法连接」。
        let previousPort = session.appliedProxyPort
        preparing = tabs.isEmpty
        let proxy = await session.activateProxy()
        proxyMessage = proxy.message

        guard proxy.ok else {
            preparing = false
            lastError = proxy.message
            return
        }

        if !tabs.isEmpty {
            preparing = false
            // 端口变了说明隧道重建过，旧页面的连接已经失效，重载一次
            if session.appliedProxyPort != previousPort, let tab = activeTab, !tab.isStartPage {
                tab.webView.reload()
            }
            return
        }

        session.importCookiesIfNeeded()
        _ = openTab(startPage: true)
        preparing = false
        observeLifecycle()
    }

    private func observeLifecycle() {
        guard lifecycleObservers.isEmpty else { return }
        let center = NotificationCenter.default
        lifecycleObservers.append(
            center.addObserver(forName: .roylProxyShouldReconnect, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.reconnectAfterBackground() }
            }
        )
    }

    /// 从后台回来：隧道/本地代理已重建，把新的代理配置写回 store 并重载当前页
    func reconnectAfterBackground() async {
        guard !tabs.isEmpty else { return }
        let result = await session.activateProxy()
        proxyMessage = result.message
        if result.ok {
            lastError = nil
            slowLoading = false
            if let tab = activeTab, !tab.isStartPage, !tab.urlString.isEmpty {
                tab.webView.reload()
            }
        } else {
            lastError = result.message
        }
    }

    // MARK: - 标签页

    @discardableResult
    func openTab(startPage: Bool = true, url: URL? = nil) -> BrowserTab {
        let configuration = session.makeTabConfiguration()
        configuration.userContentController.add(WeakScriptMessageHandler(self), name: "royl")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = profile.effectiveUA
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = self
        webView.uiDelegate = self

        let tab = BrowserTab(webView: webView)
        tabs.append(tab)
        activeTabID = tab.id
        bind(tab)

        if let url {
            webView.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 45))
        } else if startPage {
            tab.isStartPage = true
            tab.urlString = ""
            webView.loadHTMLString(StartPage.html(profile: profile), baseURL: URL(string: "https://start.royl.local/"))
        }
        return tab
    }

    /// 网络诊断：在当前页面里 fetch 一个探针地址，把结果和代理信息一起返回
    func diagnose() async {
        var lines: [String] = []
        lines.append("代理：\(proxyMessage)")
        lines.append("当前地址：\(activeTab?.urlString.isEmpty == false ? activeTab!.urlString : "（起始页）")")
        if let tab = activeTab {
            let script = """
            (async () => {
              const started = Date.now();
              try {
                const res = await fetch('https://www.bing.com/generate_204?t=' + started, { cache: 'no-store' });
                return 'HTTP ' + res.status + ' · ' + (Date.now() - started) + 'ms';
              } catch (e) {
                return 'FAIL ' + (e && e.message ? e.message : String(e)) + ' · ' + (Date.now() - started) + 'ms';
              }
            })()
            """
            let result = await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
                tab.webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { outcome in
                    switch outcome {
                    case let .success(value): continuation.resume(returning: value as? String ?? "无返回")
                    case let .failure(error): continuation.resume(returning: "JS 失败：\(error.localizedDescription)")
                    }
                }
            }
            lines.append("探针 fetch：\(result)")
            if tab.isStartPage, let empty = Optional(""), empty.isEmpty {
                lines.append("提示：起始页为本地 HTML，页面内 fetch 仍然走同一网络栈。")
            }
            lines.append("加载状态：\(tab.isLoading ? "进行中" : "已结束")")
            if let error = lastError { lines.append("最近错误：\(error)") }
        } else {
            lines.append("没有打开任何标签页")
        }
        // 汇总各 frame 上报的失败请求
        lines.append("")
        lines.append("失败请求（最近 \(netLog.count) 条）：")
        if netLog.isEmpty {
            lines.append("  （暂无。若页面报错，可先点一次刷新再复现）")
        } else {
            for entry in netLog.suffix(20) {
                lines.append("  " + entry)
            }
        }

        if let tab = activeTab {
            let framesScript = """
            (function () {
              try {
                var frames = Array.prototype.map.call(document.querySelectorAll('iframe'), function (f) {
                  return (f.src || '(about:blank)') + ' | 尺寸 ' + f.clientWidth + 'x' + f.clientHeight;
                });
                return JSON.stringify({ href: location.href, frames: frames, online: navigator.onLine });
              } catch (e) { return ''; }
            })()
            """
            let frames = await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
                tab.webView.evaluateJavaScript(framesScript) { result, _ in
                    continuation.resume(returning: (result as? String) ?? "{}")
                }
            }
            lines.append("")
            lines.append("页面信息：\(frames)")
        }

        diagnostic = lines.joined(separator: "\n")
        showDiagnostic = true
    }

    func startSlowTimer() {
        slowLoading = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.activeTab?.isLoading == true else { return }
            self.slowLoading = true
        }
    }

    /// 退出环境：暂停所有媒体、结束全屏播放、停止加载，避免后台继续出声
    func shutdownMedia() {
        for tab in tabs {
            tab.pauseMedia()
            if #available(iOS 15.0, *) {
                tab.webView.closeAllMediaPresentations { }
            }
            tab.webView.stopLoading()
        }
    }

    func closeTab(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        observations[tab.id]?.forEach { $0.invalidate() }
        observations.removeValue(forKey: tab.id)
        tab.pauseMedia()
        tab.webView.stopLoading()
        tab.webView.navigationDelegate = nil
        tab.webView.uiDelegate = nil
        tabs.remove(at: index)

        if tabs.isEmpty {
            activeTabID = nil
            return
        }
        if activeTabID == tab.id {
            let next = min(index, tabs.count - 1)
            activeTabID = tabs[next].id
        }
    }

    func selectTab(_ tab: BrowserTab) {
        activeTabID = tab.id
    }

    func closeAllTabs() {
        for tab in tabs { closeTab(tab) }
    }

    private func bind(_ tab: BrowserTab) {
        tab.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        let webView = tab.webView
        var list: [NSKeyValueObservation] = []

        list.append(webView.observe(\.estimatedProgress, options: [.new]) { [weak tab] _, change in
            let value = change.newValue ?? 0
            DispatchQueue.main.async { tab?.progress = value }
        })
        list.append(webView.observe(\.title, options: [.new]) { [weak tab] _, change in
            let value = change.newValue ?? ""
            DispatchQueue.main.async { tab?.title = value ?? "" }
        })
        list.append(webView.observe(\.url, options: [.new]) { [weak tab] _, change in
            let value: URL? = change.newValue ?? nil
            DispatchQueue.main.async {
                guard let tab, let url = value, url.absoluteString != "about:blank" else { return }
                if url.absoluteString.hasPrefix("https://start.royl.local") {
                    tab.isStartPage = true
                    tab.urlString = ""
                } else {
                    tab.isStartPage = false
                    tab.urlString = url.absoluteString
                }
            }
        })
        list.append(webView.observe(\.isLoading, options: [.new]) { [weak tab] _, change in
            let value = change.newValue ?? false
            DispatchQueue.main.async { tab?.isLoading = value }
        })
        list.append(webView.observe(\.canGoBack, options: [.new]) { [weak tab] _, change in
            let value = change.newValue ?? false
            DispatchQueue.main.async { tab?.canGoBack = value }
        })
        list.append(webView.observe(\.canGoForward, options: [.new]) { [weak tab] _, change in
            let value = change.newValue ?? false
            DispatchQueue.main.async { tab?.canGoForward = value }
        })
        observations[tab.id] = list
    }

    // MARK: - 导航（作用于当前标签页）

    func goBack() { activeTab?.webView.goBack() }
    func goForward() { activeTab?.webView.goForward() }
    func reload() { activeTab?.webView.reload() }
    func stop() { activeTab?.webView.stopLoading() }

    // MARK: - 页面内查找 / 分享

    func find(_ text: String, forward: Bool = true) {
        guard let webView = activeTab?.webView else { return }
        let keyword = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            findStatus = nil
            return
        }
        let configuration = WKFindConfiguration()
        configuration.backwards = !forward
        configuration.wraps = true
        webView.find(keyword, configuration: configuration) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.findStatus = result.matchFound ? "已定位匹配内容" : "未找到"
            }
        }
    }

    func copyCurrentLink() {
        guard let url = activeTab?.urlString, !url.isEmpty, !(activeTab?.isStartPage ?? true) else {
            showToast("当前页面没有可复制的链接")
            return
        }
        UIPasteboard.general.string = url
        showToast("链接已复制")
    }

    /// 在地址栏输入 `javascript:...` 时执行（结果用底部提示回显）
    func runJavaScript(_ code: String) {
        let script = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !script.isEmpty, let tab = activeTab else {
            showToast("没有可执行的脚本")
            return
        }
        tab.webView.evaluateJavaScript(script) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.showToast("JS 错误：\(error.localizedDescription)")
                } else if let result, !(result is NSNull) {
                    let text = String(describing: result)
                    self.showToast("JS → " + (text.count > 120 ? String(text.prefix(120)) + "…" : text))
                } else {
                    self.showToast("JS 已执行")
                }
            }
        }
    }

    func openStartPage() {
        guard let tab = activeTab else { return }
        tab.isStartPage = true
        tab.urlString = ""
        tab.webView.loadHTMLString(StartPage.html(profile: profile), baseURL: URL(string: "https://start.royl.local/"))
    }

    func load(url: URL) {
        guard let tab = activeTab else {
            _ = openTab(startPage: false, url: url)
            return
        }
        tab.isStartPage = false
        tab.urlString = url.absoluteString
        tab.webView.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 45))
        objectWillChange.send()
    }

    func submit(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        // javascript: 伪协议：WKWebView 不支持用 load(URLRequest) 执行，必须走 evaluateJavaScript
        let lowered = text.lowercased()
        if lowered.hasPrefix("javascript:") {
            let code = String(text.dropFirst("javascript:".count))
            runJavaScript(code)
            return
        }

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

    // MARK: - 书签

    var isCurrentBookmarked: Bool {
        guard let url = activeTab?.urlString, url.hasPrefix("http") else { return false }
        return BookmarkStore.shared.contains(url)
    }

    func toggleBookmark() {
        guard let tab = activeTab, tab.urlString.hasPrefix("http") else {
            showToast("当前页面不能加书签")
            return
        }
        let store = BookmarkStore.shared
        if store.contains(tab.urlString) {
            store.remove(url: tab.urlString)
            showToast("已取消书签")
        } else if store.add(url: tab.urlString, title: tab.title) != nil {
            showToast("已加入书签")
        }
    }

    // MARK: - 提示

    func showToast(_ text: String) {
        toast = text
        objectWillChange.send()
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: 1.8, repeats: false) { [weak self] _ in
            DispatchQueue.main.async {
                self?.toast = nil
            }
        }
    }

    // MARK: - 指纹检测

    func runProbe() {
        guard let webView = activeTab?.webView else {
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

    func clearEnvironmentData(completion: @escaping () -> Void) {
        session.clearAllData(completion: completion)
    }

    // MARK: - 下载

    private func prepareDownload(_ download: WKDownload) -> UUID {
        let id = UUID()
        downloadItems[ObjectIdentifier(download)] = id
        let observation = download.progress.observe(\.fractionCompleted, options: [.new]) { progress, _ in
            let value = progress.fractionCompleted
            DispatchQueue.main.async {
                DownloadStore.shared.update(id: id, progress: value)
            }
        }
        downloadProgressObservations[id] = observation
        return id
    }
}

// MARK: - WKNavigationDelegate

extension BrowserEngine: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        lastError = nil
        startSlowTimer()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let tab = tabs.first(where: { $0.webView === webView }) else { return }
        if let url = webView.url, url.absoluteString != "about:blank" {
            if url.absoluteString.hasPrefix("https://start.royl.local") {
                tab.isStartPage = true
                tab.urlString = ""
            } else {
                tab.isStartPage = false
                tab.urlString = url.absoluteString
            }
        }
        guard !tab.isStartPage else { return }
        HistoryStore.shared.record(
            profileID: profile.storageKey,
            url: tab.urlString,
            title: tab.title
        )
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        lastError = error.localizedDescription
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let code = (error as NSError).code
        // -999 是主动取消（例如快速连续导航），不当作错误展示
        if code == -999 { return }
        lastError = "\(error.localizedDescription)（\(code)）"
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

    // MARK: 下载

    func webView(_ webView: WKWebView,
                 navigationAction: WKNavigationAction,
                 didBecome download: WKDownload) {
        download.delegate = self
        _ = prepareDownload(download)
    }

    func webView(_ webView: WKWebView,
                 navigationResponse: WKNavigationResponse,
                 didBecome download: WKDownload) {
        download.delegate = self
        _ = prepareDownload(download)
    }
}

// MARK: - WKDownloadDelegate

extension BrowserEngine: WKDownloadDelegate {
    func download(_ download: WKDownload,
                  decideDestinationUsing response: URLResponse,
                  suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let directory = DownloadStore.downloadsDirectory()
        var name = suggestedFilename.isEmpty ? "download" : suggestedFilename
        name = name.replacingOccurrences(of: "/", with: "_")
        var candidate = directory.appendingPathComponent(name)
        var counter = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            let next = ext.isEmpty ? "\(base)-\(counter)" : "\(base)-\(counter).\(ext)"
            candidate = directory.appendingPathComponent(next)
            counter += 1
        }

        let id = downloadItems[ObjectIdentifier(download)] ?? UUID()
        downloadItems[ObjectIdentifier(download)] = id
        DownloadStore.shared.add(
            DownloadItem(id: id, filename: candidate.lastPathComponent, localURL: candidate)
        )
        completionHandler(candidate)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let id = downloadItems[ObjectIdentifier(download)] else { return }
        DownloadStore.shared.update(id: id, state: .finished, progress: 1)
        downloadProgressObservations[id]?.invalidate()
        downloadProgressObservations.removeValue(forKey: id)
        showToast("下载完成")
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let id = downloadItems[ObjectIdentifier(download)] else { return }
        DownloadStore.shared.update(id: id, state: .failed)
        downloadProgressObservations[id]?.invalidate()
        downloadProgressObservations.removeValue(forKey: id)
        showToast("下载失败：\(error.localizedDescription)")
    }
}

// MARK: - WKUIDelegate

extension BrowserEngine: WKUIDelegate {
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        let target = navigationAction.request.url?.absoluteString ?? ""

        // 有明确地址：按当前环境配置开新标签页，由我们接管
        if !target.isEmpty, target != "about:blank" {
            _ = openTab(startPage: false, url: navigationAction.request.url)
            return nil
        }

        // about:blank / 空地址：站点通常会往新窗口里写内容或再改 location，
        // 必须返回一个真实的 WKWebView 给它，否则 window.open 得到 null，脚本后续全部失效。
        let popup = WKWebView(frame: .zero, configuration: configuration)
        popup.customUserAgent = profile.effectiveUA
        popup.navigationDelegate = self
        popup.uiDelegate = self
        configuration.userContentController.add(WeakScriptMessageHandler(self), name: "royl")

        let tab = BrowserTab(webView: popup)
        tabs.append(tab)
        activeTabID = tab.id
        bind(tab)
        selectTab(tab)
        return popup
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
