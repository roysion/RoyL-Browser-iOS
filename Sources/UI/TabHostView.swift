import SwiftUI
import UIKit
import WebKit

/// 托管所有标签页的 WKWebView：
/// - 所有标签的 WebView 都是本视图的子视图，切换标签只切 `isHidden`，
///   避免 SwiftUI 反复销毁/重建 UIViewRepresentable 导致的 WebView 归属异常。
/// - 支持两种排版：跟随屏幕 / 固定 1920×1080 桌面视口（整体缩放显示，可双指放大）。
final class TabHostView: UIView {
    weak var engine: BrowserEngine?
    private(set) var appliedMode: String = "adaptive"
    private var zoom: CGFloat = 1        // 相对"适配宽度"的用户缩放
    private var pinchStart: CGFloat = 1
    private var lastActiveID: UUID?
    private var lastMode: String = ""
    private var lastSize: CGSize = .zero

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

    func sync(engine: BrowserEngine?) {
        self.engine = engine
        guard let engine else { return }

        var needsLayout = false
        for tab in engine.tabs where tab.webView.superview !== self {
            tab.webView.frame = CGRect(origin: .zero, size: CGSize(width: 1024, height: 768))
            addSubview(tab.webView)
            needsLayout = true
        }

        let activeTab = engine.activeTab
        let active = activeTab?.webView
        if activeTab?.id != lastActiveID {
            lastActiveID = activeTab?.id
            needsLayout = true
            (active as? WKWebView)?.scrollView.pinchGestureRecognizer?.isEnabled =
                engine.profile.viewportMode != "desktop"
        }
        if engine.profile.viewportMode != lastMode {
            lastMode = engine.profile.viewportMode
            needsLayout = true
        }

        for sub in subviews {
            let hidden = (sub !== active)
            if sub.isHidden != hidden { sub.isHidden = hidden }
        }

        if needsLayout { setNeedsLayout() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let engine, let webView = engine.activeTab?.webView, bounds.width > 0, bounds.height > 0 else { return }

        let desktop = engine.profile.viewportMode == "desktop"
        lastSize = bounds.size

        if desktop {
            let logical = CGSize(width: 1920, height: 1080)
            let fit = min(bounds.width / logical.width, bounds.height / logical.height)
            let scale = fit * zoom
            let targetBounds = CGRect(origin: .zero, size: logical)
            let targetTransform = CGAffineTransform(scaleX: scale, y: scale)
            let scaled = CGSize(width: logical.width * scale, height: logical.height * scale)
            let targetCenter = CGPoint(x: max(scaled.width, 1) / 2, y: max(scaled.height, 1) / 2)

            // 只在真的变化时才写，避免 WebKit 重排 → 进度回调 → 再布局的死循环
            if webView.bounds != targetBounds {
                webView.transform = .identity
                webView.bounds = targetBounds
            }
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
            let next = pinchStart * recognizer.scale
            zoom = min(4.0, max(0.5, next))
            setNeedsLayout()
        default:
            break
        }
    }
}

struct TabHost: UIViewRepresentable {
    let engine: BrowserEngine
    let mode: String

    func makeUIView(context: Context) -> TabHostView {
        let view = TabHostView()
        view.sync(engine: engine)
        return view
    }

    func updateUIView(_ uiView: TabHostView, context: Context) {
        uiView.sync(engine: engine)
    }
}
