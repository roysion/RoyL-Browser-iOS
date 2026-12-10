# RoyL 远端 Chromium agent

把**电脑上的真 Chromium**（或上游 VirtualBrowser 引擎）变成 iPhone 可远程操作的环境：
iPhone 只负责显示画面和转发输入，指纹、代理、Cookie 全部由电脑上的 Chromium 决定。

```
iPhone (RoyL 浏览器)  ──HTTP/WebSocket──▶  agent (Node 22)  ──CDP──▶  Chromium / VirtualBrowser.exe
        画布 + 触摸                           串流 + 输入                 真正的指纹引擎
```

## 和本地模式的分工

| | 本地模式（App 内置 WKWebView） | 远端模式（本 agent） |
|---|---|---|
| 引擎 | WebKit | **真 Chromium** |
| 指纹保真度 | JS 层可改，底层仍是 WebKit | 与桌面指纹浏览器 100% 一致 |
| 代理 | 每环境独立，HTTP/HTTPS/SOCKS5 | 每环境独立，外加 UDP 也走代理 |
| 依赖 | 无 | 一台常开的电脑 |

两种模式共用同一份环境 JSON，远端模式只是把 `os/chromeVersion/timezone/proxy` 翻译成引擎启动参数。

## 快速开始

```bash
cd agent
npm install          # 只依赖 ws
npm start            # 默认 0.0.0.0:8765，随机生成令牌并打印

# 指定浏览器（不填则自动探测 Chrome / Chromium / Edge / VirtualBrowser）
npm start -- --browser "C:\Program Files\Google\Chrome\Application\chrome.exe"
# 或
ROYL_BROWSER="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" npm start
```

启动后终端会打印：

```
RoyL 远端 Chromium agent 已启动
监听     : http://0.0.0.0:8765
局域网   : http://192.168.1.23:8765
令牌     : 3f2a9c1d8b7e4a60
浏览器   : C:\Program Files\Google\Chrome\Application\chrome.exe
```

iPhone 端填「局域网地址 + 令牌」即可。令牌只用于局域网内的简单鉴权，**不要把 8765 端口暴露到公网**；需要外网访问请走 Tailscale / WireGuard / frp + TLS 之类的隧道。

### 用上游 VirtualBrowser 引擎

在环境 JSON 里加 `workerId`（会转成上游的 `--worker-id=N` 启动参数），`browserPath` 指向
`VirtualBrowser.exe`，即复用了上游项目现成的指纹引擎：

```json
{
  "id": "env-1",
  "browserPath": "D:\\VirtualBrowser\\Chrome-bin\\VirtualBrowser.exe",
  "workerId": 1,
  "width": 1440,
  "height": 900,
  "timezone": "America/New_York",
  "locale": "en-US",
  "proxy": { "protocol": "SOCKS5", "host": "1.2.3.4", "port": 1080, "username": "u", "password": "p" }
}
```

## REST API

所有 `/api/sessions*` 接口需要 `Authorization: Bearer <token>`（WebSocket 用 `?token=`）。

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/health` | 健康检查，**不需要令牌** |
| GET | `/api/sessions` | 列出运行中的环境 |
| POST | `/api/sessions` | 创建环境，body `{ profile }`，返回 `{ session, wsPath }` |
| GET | `/api/sessions/:id` | 单个环境状态 |
| POST | `/api/sessions/:id/navigate` | body `{ url }` |
| DELETE | `/api/sessions/:id` | 关闭环境（同时杀掉浏览器进程） |

### profile 字段

| 字段 | 说明 |
|---|---|
| `id` | 环境标识，同时决定 `user-data-dir`（`<dataDir>/profiles/<id>`），**一个环境一个目录** |
| `browserPath` | Chromium 可执行文件，缺省自动探测 |
| `workerId` | 传给上游 VirtualBrowser 引擎的 `--worker-id` |
| `width` / `height` | 视口（会同时设置 `Emulation.setDeviceMetricsOverride`） |
| `timezone` / `locale` | `Emulation.setTimezoneOverride` / `setLocaleOverride` |
| `userAgent` | `--user-agent` |
| `language` | `--lang` |
| `startUrl` | 启动页 |
| `proxy` | `{protocol:'HTTP'|'HTTPS'|'SOCKS5', host, port, username, password, bypass}` |
| `extraArgs` | 追加的 Chromium 启动参数 |

## WebSocket 协议

`ws://<host>:<port>/ws/<sessionId>?token=<token>`，JSON 文本帧。

**server → client**

```jsonc
{ "t": "ready",  "session": { "id": "env-1", "viewport": {"width":1440,"height":900}, "profile": {} } }
{ "t": "frame",  "data": "<base64 jpeg>", "width": 1440, "height": 900, "seq": 12 }
{ "t": "url",    "url": "https://example.com/" }
{ "t": "log",    "level": "error", "text": "..." }
{ "t": "dialog", "type": "alert", "message": "..." }   // 已自动确认，仅通知
{ "t": "eval",   "id": "x1", "value": 2 }
{ "t": "viewport", "viewport": {"width":390,"height":844} }
{ "t": "error",  "msg": "未知消息类型：xxx", "id": "x1" }
```

**client → server**

```jsonc
{ "t": "tap",      "x": 0.5, "y": 0.25 }            // 归一化坐标，服务端按视口换算像素
{ "t": "mouse",    "type": "move|down|up|wheel", "x": 0.5, "y": 0.5, "button": "left", "deltaY": 240 }
{ "t": "key",      "type": "down|up|char", "key": "Enter", "code": "Enter", "keyCode": 13, "text": "\r" }
{ "t": "text",     "text": "要输入的文本" }
{ "t": "navigate", "url": "https://..." }
{ "t": "back" } { "t": "forward" } { "t": "reload" } { "t": "stop" }
{ "t": "resize",   "width": 390, "height": 844 }
{ "t": "screencast", "enabled": true, "quality": 55, "maxWidth": 900 }
{ "t": "eval",     "id": "x1", "expr": "document.title" }
{ "t": "ping",     "ts": 123 }
```

设计要点：

- **坐标归一化**：手机屏幕比例和桌面视口不一样，客户端只发 0..1，服务端换算，天然适配缩放。
- **丢帧优先**：客户端消费不过来时直接丢帧（`stats.framesDropped`），不堆积内存。
- **单客户端**：同一个环境只服务一个客户端，新连接会踢掉旧连接（`4000 replaced`）。

## 代理说明

- **HTTP / HTTPS / SOCKS5**：直接交给 Chromium `--proxy-server`，账号密码通过 CDP `Fetch.authRequired` 注入，不依赖系统代理设置。
- **SSH**：Chromium 不认 SSH，正确做法是先在本机建一条 SOCKS 隧道，再让 agent 指向它：

  ```bash
  ssh -N -D 127.0.0.1:1081 user@host      # 或者用更完整的 sshuttle / gost
  # profile.proxy = { protocol: "SOCKS5", host: "127.0.0.1", port: 1081 }
  ```

## 验证

```bash
npm test                                   # 11 个用例，不需要真的浏览器
ROYL_BROWSER=/path/to/chrome node scripts/smoke-real.mjs   # 真浏览器端到端
```

`smoke-real.mjs` 会启动环境、等首帧、导航到内联页面、读取 `document.title` 与 `navigator.userAgent`、
确认截图帧，然后关闭，输出 `PASS`。

## 已知限制

- 串流是 JPEG 逐帧（`Page.startScreencast`），1080p@60 帧在局域网约 10–25 Mbps；手机端建议 `quality 50–60, maxWidth 800–1000`。
- 没有音频转发；视频站需要的声音暂不支持（后续可用 `--autoplay-policy` + 本地音频通道）。
- 视频/Canvas 动画站点在低帧率下会有拖影感，交互页面（表单、普通站点）体验正常。
- 一个环境一个浏览器进程，内存占用 ≈ 一个 Chrome 标签页 + 隔离 profile。
- 令牌是共享密钥，没有按用户/设备区分；外网暴露必须自己加隧道与 TLS。
