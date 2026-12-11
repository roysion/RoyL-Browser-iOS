import Foundation
import SwiftUI
import WebKit

/// macOS 版：一个环境一个 WebSession（独立存储 + 独立代理），同一时间只渲染当前环境
@MainActor
final class MacModel: ObservableObject {
    @Published var profiles: [Profile] = []
    @Published var selectedID: UUID?
    @Published var proxyMessage: String = "直连"
    @Published var errorText: String?
    @Published var addressText: String = ""
    @Published var isLoading = false

    private var session: WebSession?
    private var webView: WKWebView?
    private var observations: [NSKeyValueObservation] = []

    init() {
        profiles = ProfileRepository.shared.load()
        if profiles.isEmpty {
            profiles = [Self.makeDefault()]
            ProfileRepository.shared.save(profiles)
        }
        selectedID = profiles.first?.id
    }

    static func makeDefault() -> Profile {
        var profile = Profile()
        profile.name = "环境 1"
        return profile
    }

    var selectedProfile: Profile? {
        profiles.first { $0.id == selectedID }
    }

    func createProfile() {
        var profile = Profile()
        profile.name = "环境 \(profiles.count + 1)"
        profile.storageKey = UUID().uuidString
        profiles.append(profile)
        ProfileRepository.shared.save(profiles)
        selectedID = profile.id
    }

    func delete(_ profile: Profile) {
        profiles.removeAll { $0.id == profile.id }
        ProfileRepository.shared.save(profiles)
        if selectedID == profile.id {
            selectedID = profiles.first?.id
            webView?.removeFromSuperview()
            webView = nil
        }
    }

    func save(_ profile: Profile) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
            ProfileRepository.shared.save(profiles)
        }
    }

    /// 打开（或切换）环境：建立代理 → 创建 WKWebView
    func open(_ profile: Profile) async {
        observations.forEach { $0.invalidate() }
        observations = []
        session = nil
        webView = nil
        errorText = nil
        proxyMessage = "准备中…"

        let session = WebSession(profile: profile)
        let result = await session.activateProxy()
        proxyMessage = result.message
        guard result.ok else {
            errorText = result.message
            return
        }
        self.session = session

        let webView = WKWebView(frame: .zero, configuration: session.makeTabConfiguration())
        webView.customUserAgent = profile.effectiveUA
        webView.allowsBackForwardNavigationGestures = true
        webView.setValue(false, forKey: "drawsBackground")
        self.webView = webView

        observations.append(webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
            DispatchQueue.main.async { self?.isLoading = view.isLoading }
        })
        observations.append(webView.observe(\.url, options: [.new]) { [weak self] view, _ in
            DispatchQueue.main.async {
                let text = view.url?.absoluteString ?? ""
                if !text.isEmpty, text != "about:blank" { self?.addressText = text }
            }
        })

        if let homepage = URL(string: profile.homepage), !profile.homepage.isEmpty {
            webView.load(URLRequest(url: homepage))
        } else {
            webView.loadHTMLString(StartPage.html(profile: profile), baseURL: URL(string: "https://start.royl.local/"))
        }
    }

    func submit(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let webView else { return }
        if text.lowercased().hasPrefix("javascript:") {
            webView.evaluateJavaScript(String(text.dropFirst("javascript:".count)))
            return
        }
        let normalized = text.contains("://") ? text : (text.contains(".") && !text.contains(" ") ? "https://\(text)" : nil)
        guard let normalized, let url = URL(string: normalized) else { return }
        webView.load(URLRequest(url: url))
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() { webView?.reload() }

    var webViewForDisplay: WKWebView? { webView }
}
