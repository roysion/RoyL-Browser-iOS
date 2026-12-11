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
        for tab in engine.tabs where tab.webView.superview !== self {
            tab.webView.frame = CGRect(origin: .zero, size: CGSize(width: 1024, height: 768))
            addSubview(tab.webView)
        }
        let active = engine.activeTab?.webView
        for sub in subviews {
            sub.isHidden = (sub !== active)
        }
        if let active, engine.profile.viewportMode == "desktop" {
            (active as? WKWebView)?.scrollView.pinchGestureRecognizer?.isEnabled = false
        } else if let active {
            (active as? WKWebView)?.scrollView.pinchGestureRecognizer?.isEnabled = true
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let engine, let webView = engine.activeTab?.webView, bounds.width > 0, bounds.height > 0 else { return }

        if engine.profile.viewportMode == "desktop" {
            // 固定桌面视口
            let logical = CGSize(width: 1920, height: 1080)
            let fit = min(bounds.width / logical.width, bounds.height / logical.height)
            let scale = fit * zoom
            webView.transform = .identity
            webView.bounds = CGRect(origin: .zero, size: logical)
            webView.transform = CGAffineTransform(scaleX: scale, y: scale)
            let scaled = CGSize(width: logical.width * scale, height: logical.height * scale)
            webView.center = CGPoint(x: max(scaled.width, 1) / 2, y: max(scaled.height, 1) / 2)
            appliedMode = "desktop"
        } else {
            webView.transform = .identity
            webView.frame = bounds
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
