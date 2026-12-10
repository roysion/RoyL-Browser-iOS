import Foundation

/// 内置起始页（不联网、纯本地 HTML）
enum StartPage {
    static func html(profile: Profile) -> String {
        let links: [(String, String)] = [
            ("指纹检测", "https://browserleaks.com/canvas"),
            ("WebGL 信息", "https://browserleaks.com/webgl"),
            ("IP / 时区", "https://browserleaks.com/ip"),
            ("CreepJS", "https://abrahamjuliot.github.io/creepjs/"),
            ("Google", "https://www.google.com"),
            ("Bing", "https://www.bing.com")
        ]

        let linkHTML = links.map { item in
            "<a class=\"chip\" href=\"\(item.1)\">\(item.0)</a>"
        }.joined(separator: "\n")

        let proxyText = profile.proxy.summary
        let uaText = profile.effectiveUA

        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <style>
        :root { color-scheme: dark; }
        * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
        body {
          margin: 0; padding: 28px 20px 40px;
          background: radial-gradient(120% 80% at 50% 0%, #1d2433 0%, #0d1017 55%, #08090c 100%);
          color: #e8ecf4;
          font: 15px/1.55 -apple-system, "SF Pro Text", "PingFang SC", sans-serif;
          min-height: 100vh;
        }
        .logo {
          width: 56px; height: 56px; border-radius: 16px;
          background: linear-gradient(135deg, #ff7a45, #ff3b30 60%, #c2185b);
          box-shadow: 0 10px 30px rgba(255, 92, 60, .35);
          display: flex; align-items: center; justify-content: center;
          font-weight: 800; font-size: 26px; letter-spacing: -1px; color: #fff;
        }
        h1 { font-size: 22px; margin: 18px 0 4px; letter-spacing: -0.3px; }
        .sub { color: #8592a8; font-size: 13px; margin-bottom: 22px; }
        .card {
          background: rgba(255,255,255,.045);
          border: 1px solid rgba(255,255,255,.07);
          border-radius: 16px; padding: 14px 16px; margin-bottom: 14px;
          backdrop-filter: blur(12px);
        }
        .row { display: flex; justify-content: space-between; gap: 12px; padding: 7px 0; font-size: 13px; }
        .k { color: #8592a8; flex: 0 0 auto; }
        .v { color: #dfe6f2; text-align: right; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; max-width: 62%; }
        .mono { font-family: ui-monospace, "SF Mono", Menlo, monospace; font-size: 11.5px; }
        .actions { display: flex; gap: 10px; margin: 18px 0 8px; }
        button {
          flex: 1; appearance: none; border: 0; border-radius: 13px; padding: 13px 10px;
          font-size: 15px; font-weight: 600; color: #fff;
          background: linear-gradient(180deg, #ff8a5c, #f4511e);
          box-shadow: 0 8px 20px rgba(244, 81, 30, .28);
        }
        button.ghost { background: rgba(255,255,255,.08); box-shadow: none; color: #cfd8e6; }
        button:active { transform: scale(.985); }
        .chips { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 6px; }
        .chip {
          display: inline-block; padding: 9px 13px; border-radius: 11px;
          background: rgba(255,255,255,.06); border: 1px solid rgba(255,255,255,.07);
          color: #cfd8e6; text-decoration: none; font-size: 13px;
        }
        .chip:active { background: rgba(255,255,255,.12); }
        .hint { color: #5c6779; font-size: 11.5px; margin-top: 18px; line-height: 1.6; }
        </style>
        </head>
        <body>
          <div class="logo">R</div>
          <h1>\(escape(profile.name))</h1>
          <div class="sub">RoyL 指纹环境 · 独立存储与代理</div>

          <div class="card">
            <div class="row"><span class="k">系统</span><span class="v">\(escape(profile.os)) · Chrome \(escape(profile.chromeVersion))</span></div>
            <div class="row"><span class="k">语言 / 时区</span><span class="v">\(escape(profile.language)) · \(escape(profile.timezone))</span></div>
            <div class="row"><span class="k">代理</span><span class="v">\(escape(proxyText))</span></div>
            <div class="row"><span class="k">屏幕</span><span class="v">\(profile.screenWidth)×\(profile.screenHeight)</span></div>
            <div class="row"><span class="k">UA</span><span class="v mono">\(escape(uaText))</span></div>
          </div>

          <div class="actions">
            <button onclick="probe()">运行指纹自检</button>
            <button class="ghost" onclick="location.href='https://browserleaks.com/'">BrowserLeaks</button>
          </div>

          <div class="card">
            <div class="k" style="margin-bottom:10px">常用站点</div>
            <div class="chips">
              \(linkHTML)
            </div>
          </div>

          <div class="hint">
            iOS 上所有浏览器都基于 WebKit，本应用通过注入脚本改写 JS 层可见的指纹，
            无法伪装成真正的 Chromium。<br>
            代理由 WebKit 的 ProxyConfiguration 提供（HTTP / HTTPS / SOCKS5）。
          </div>

        <script>
          function probe() {
            try { window.webkit.messageHandlers.royl.postMessage('__probe__'); } catch (e) {}
          }
        </script>
        </body>
        </html>
        """
    }

    private static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
