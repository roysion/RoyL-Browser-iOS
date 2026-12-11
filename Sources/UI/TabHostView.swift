import SwiftUI
import UIKit
import WebKit

/// 托管所有标签页的 WKWebView：
/// - 所有标签的 WebView 都是本视图的子视图，切换标签只切 `isHidden` + 置顶，
///   避免 SwiftUI 反复销毁/重建 UIViewRepresentable 导致的 WebView 归属异常。
/// - 支持两种排版：跟随屏幕 / 固定 1920×1080 桌面视口（整体缩放显示，可双指放大）。
final class TabHostView: UIView {
    weak var engine: BrowserEngine?
    private(set) var appliedMode: String = "adaptive"
    private var activeWebView: WKWebView?
    private var zoom: CGFloat = 1        // 相对"适配宽度"的用户缩放
    private var pinchStart: CGFloat = 1
    private var lastActiveID: UUID?
    private var lastMode: String = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        addGestureRecognizer(pinch)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 同步

    func sync(engine: BrowserEngine?, activeID: UUID?, tabCount: Int) {
        self.engine = engine
        guard let engine else { return }

        var needsLayout = false

        for tab in engine.tabs where tab.webView.superview !== self {
            tab.webView.frame = bounds
            addSubview(tab.webView)
            needsLayout = true
        }

        let resolved = activeID.flatMap { id in engine.tabs.first { $0.id == id } } ?? engine.activeTab
        let resolvedWebView = resolved?.webView
        if resolvedWebView !== activeWebView {
            activeWebView = resolvedWebView
            needsLayout = true

            // 切换到新标签时暂停被隐藏标签的媒体，避免后台继续出声
            for tab in engine.tabs where tab.webView !== resolvedWebView {
                tab.pauseMedia()
            }
            (resolvedWebView)?.scrollView.pinchGestureRecognizer?.isEnabled =
                engine.profile.viewportMode != "desktop"
        }
        lastActiveID = resolved?.id

        if engine.profile.viewportMode != lastMode {
            lastMode = engine.profile.viewportMode
            needsLayout = true
        }

        for sub in subviews {
            let hidden = (sub !== resolvedWebView)
            if sub.isHidden != hidden {
                sub.isHidden = hidden
                needsLayout = true
            }
        }

        if let resolvedWebView, resolvedWebView !== subviews.last {
            bringSubviewToFront(resolvedWebView)
            needsLayout = true
        }

        if needsLayout {
            setNeedsLayout()
            layoutIfNeeded()
        }
    }

    // MARK: - 布局

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }

        // 所有标签都摆满容器，只有当前标签可见；这样新标签不会以 0 尺寸出现
        for sub in subviews {
            guard let webView = sub as? WKWebView else { continue }
            if webView === activeWebView {
                applyLayout(to: webView)
            } else if webView.frame.size != bounds.size || webView.transform != .identity {
                webView.transform = .identity
                webView.frame = bounds
            }
        }
    }

    private func applyLayout(to webView: WKWebView) {
        let desktop = engine?.profile.viewportMode == "desktop"
        if desktop {
            let logical = CGSize(width: 1920, height: 1080)
            let fit = min(bounds.width / logical.width, bounds.height / logical.height)
            let scale = fit * zoom
            let targetBounds = CGRect(origin: .zero, size: logical)
            let targetTransform = CGAffineTransform(scaleX: scale, y: scale)
            let scaled = CGSize(width: logical.width * scale, height: logical.height * scale)
            let targetCenter = CGPoint(x: max(scaled.width, 1) / 2, y: max(scaled.height, 1) / 2)

            if webView.transform != .identity { webView.transform = .identity }
            if webView.bounds != targetBounds { webView.bounds = targetBounds }
            if webView.transform != targetTransform { webView.transform = targetTransform }
            if webView.center != targetCenter { webView.center = targetCenter }
            appliedMode = "desktop"
        } else {
            if webView.transform != .identity { webView.transform = .identity }
            if webView.frame != bounds { webView.frame = bounds }
            appliedMode = "adaptive"
        }
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        guard appliedMode == "desktop" else { return }
        switch recognizer.state {
        case .began:
            pinchStart = zoom
        case .changed:
            zoom = min(4.0, max(0.5, pinchStart * recognizer.scale))
            setNeedsLayout()
        default:
            break
        }
    }
}

struct TabHost: UIViewRepresentable {
    let engine: BrowserEngine
    /// 显式传入当前标签：SwiftUI 只在视图结构变化时调用 updateUIView，
    /// 只靠 engine 这个引用变化不够，会出现"标签有了但画面不切"。
    let activeID: UUID?
    let tabCount: Int
    let mode: String

    func makeUIView(context: Context) -> TabHostView {
        let view = TabHostView()
        view.sync(engine: engine, activeID: activeID, tabCount: tabCount)
        return view
    }

    func updateUIView(_ uiView: TabHostView, context: Context) {
        uiView.sync(engine: engine, activeID: activeID, tabCount: tabCount)
    }
}
