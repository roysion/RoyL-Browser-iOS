import Foundation
import SwiftUI
import WebKit

/// 一个标签页：独立 WKWebView，共享所属环境的 WKWebsiteDataStore（Cookie 互通）
final class BrowserTab: ObservableObject, Identifiable {
    let id = UUID()
    let webView: WKWebView

    @Published var title: String = "新标签页"
    @Published var urlString: String = ""
    @Published var isLoading: Bool = false
    @Published var progress: Double = 0
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    /// 当前展示的是内置起始页（此时地址栏应留空，而不是显示假域名）
    @Published var isStartPage: Bool = false

    init(webView: WKWebView) {
        self.webView = webView
    }

    /// 暂停该标签里的音视频（标签被切走或页面关闭时调用）
    func pauseMedia() {
        if #available(iOS 15.0, *) {
            webView.pauseAllMediaPlayback { }
        }
        webView.evaluateJavaScript(
            "document.querySelectorAll('video,audio').forEach(function(m){try{m.pause()}catch(e){}})"
        ) { _, _ in }
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let url = URL(string: urlString), let host = url.host { return host }
        return "新标签页"
    }
}
