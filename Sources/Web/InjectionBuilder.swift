import Foundation
import WebKit

/// 构建注入到每个页面的指纹脚本。
enum InjectionBuilder {
    private static var cachedEngine: String?

    /// 指纹配置 JSON，先于引擎脚本注入
    static func configScript(for profile: Profile) -> String {
        let payload = profile.injectionPayload()
        guard
            let data = try? JSONSerialization.data(withJSONObject: payload, options: [.fragmentsAllowed]),
            let json = String(data: data, encoding: .utf8)
        else {
            return "window.__ROYL_FP__ = {};"
        }
        return "window.__ROYL_FP__ = \(json);"
    }

    /// 引擎本体（Resources/injection.js）
    static func engineScript() -> String {
        if let cached = cachedEngine { return cached }
        if let url = Bundle.main.url(forResource: "injection", withExtension: "js"),
           let text = try? String(contentsOf: url, encoding: .utf8),
           !text.isEmpty {
            cachedEngine = text
            return text
        }
        return "(function(){ /* injection.js missing */ })();"
    }

    static func userScripts(for profile: Profile) -> [WKUserScript] {
        let config = WKUserScript(
            source: configScript(for: profile),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        let engine = WKUserScript(
            source: engineScript(),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        return [config, engine]
    }
}
