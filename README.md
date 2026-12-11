<p align="center">
  <img src="docs/icon.png" alt="RoyL 浏览器" width="120">
</p>

<h1 align="center">RoyL 浏览器 · RoyL-Browser-iOS</h1>

<p align="center">把 <a href="https://github.com/Virtual-Browser/VirtualBrowser">VirtualBrowser</a> 的「多环境指纹隔离」带到 iPhone。</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-17.0%2B-black" alt="iOS 17+">
  <img src="https://img.shields.io/badge/engine-WebKit-orange" alt="WebKit">
  <img src="https://img.shields.io/badge/license-BSD--3--Clause-blue" alt="License">
  <img src="https://img.shields.io/badge/dist-unsigned%20IPA-lightgrey" alt="Unsigned IPA">
</p>

> **一句话**：这是一个用 SwiftUI + WKWebView 重写的 iOS 指纹浏览器。每个环境拥有独立的 Cookie / 缓存 / 存储、独立的 UA / 时区 / 语言 / Canvas / WebGL / Audio 指纹、独立的代理出口。
>
> ⚠️ **重要前提**：iOS 上所有 App 都只能用 WebKit 内核，**无法运行 Chromium**。所以这不是 "VirtualBrowser 的 iOS 移植版"（上游引擎是闭源 Chromium fork，没有源码可移植），而是在 WebKit 上重新实现同类的指纹隔离能力。详见 [docs/FEASIBILITY.md](docs/FEASIBILITY.md)。

---

## 下载 / 安装

**最新版本：[v0.6.3](https://github.com/roysion/RoyL-Browser-iOS/releases/tag/v0.6.3)**（iPhone / iOS 17.0+，远端模式支持 TLS 加密 `https`/`wss`，并修正远端指纹 `navigator.platform` 与 UA 不一致的问题）

用 [Sideloadly](https://sideloadly.io/) 或 AltStore 以你自己的 Apple ID 签名安装即可，详细步骤见 [docs/INSTALL.md](docs/INSTALL.md)。

有 Ad Hoc / 企业证书时，可以完全不用 Mac 直接签名（zsign + 一行脚本），
见 [docs/SIGNING.md](docs/SIGNING.md)：`scripts/sign_ipa.sh` 会自动读取描述文件里的 App ID 并改写 bundle id。
每次代码更新后，Actions 会自动重新构建（Artifacts：`RoyLBrowser-unsigned-ipa`）。

---

## 状态

| 模块 | 状态 |
|---|---|
| 多环境管理（增删改、克隆、分组、导入导出） | ✅ 已实现 |
| 多标签页（同环境共享 Cookie / 存储，独立导航） | ✅ 已实现 |
| 书签 / 历史记录 / 下载管理 | ✅ 已实现 |
| IP 协议强制（自动 / IPv4 / IPv6） | ✅ 已实现（直连走内置 SOCKS5，自选协议族解析） |
| 页面排版（自适应 / PC 1920×1080） | ✅ 已实现 |
| 软件更新检查 + 悬浮卡片下载 + 自动安装菜单 | ✅ 已实现 |
| 站内查找 / 复制链接 / 分享当前页 | ✅ 已实现 |
| 完整功能清单与验证状态 | ✅ 见 [docs/FEATURES.md](docs/FEATURES.md) |
| 每环境独立存储（`WKWebsiteDataStore(forIdentifier:)`） | ✅ 已实现 |
| 每环境独立代理（HTTP / HTTPS / SOCKS5，含账号密码） | ✅ 已实现 |
| **SSH 代理**（App 内建 SSH 动态转发 → 本地 SOCKS5） | ✅ 已实现 |
| 指纹注入引擎（UA / UA-CH / 时区 / 语言 / 屏幕 / Canvas / WebGL / Audio / ClientRects / DNT / WebRTC / 地理定位） | ✅ 已实现 |
| 内置指纹自检页（Canvas / WebGL 哈希、UA-CH、时区偏移） | ✅ 已实现 |
| Cookie 导入 | ✅ 已实现 |
| GitHub Actions 出未签名 IPA | ✅ 已实现 |
| 远端 Chromium agent（真 Chromium 指纹，Node 22 + CDP 串流） | ✅ 已实现（见 [agent/](agent/)） |
| iOS 端远端连接界面（画面 / 触摸 / 键盘 / 地址栏） | ✅ 已实现 |

## 为什么需要"重写"而不是"移植"

上游 [Virtual-Browser/VirtualBrowser](https://github.com/Virtual-Browser/VirtualBrowser) 仓库里只有**前端**：

| 仓库内容 | 说明 |
|---|---|
| `server/` | Vue 2 + Element UI 的浏览器内置管理界面，通过 `chrome.send` 调原生层 |
| `worker/` | Vue 3 单页，指纹自测 / 环境配置页 |
| `automation/` | Playwright 调用示例，`executablePath` 指向 `VirtualBrowser.exe` |
| **指纹引擎** | **不在仓库里**。发布物是 `.exe` / `.dmg` / `.deb`，改写逻辑全部在闭源 Chromium fork 的 C++ 层 |

也就是说：真正值钱的那部分没有开源，iOS 版只能重新实现。本仓库就是这份重新实现。

## 能力边界（如实说明）

| 指纹项 | iOS 版 | 说明 |
|---|---|---|
| User-Agent / appVersion | ✅ | `customUserAgent` + `navigator` 改写，请求头与 JS 一致 |
| Sec-CH-UA / userAgentData | ✅ | 注入 `NavigatorUAData`，`getHighEntropyValues` 可返回全套 |
| 语言 `navigator.languages` | ✅ | |
| 时区（Date / Intl / toLocaleString） | ✅ | 含 DST 正确计算，`getTimezoneOffset`、`toString` 一并改写 |
| 屏幕 / DPR / CPU / 内存 | ✅ | `screen`、`hardwareConcurrency`、`deviceMemory` |
| Canvas 2D 噪声 | ✅ | 按环境种子 + 坐标确定性生成，刷新结果稳定 |
| WebGL 厂商 / 渲染器 / readPixels 噪声 | ✅ | |
| AudioContext 噪声 | ✅ | `getChannelData` / `getFloatFrequencyData` |
| ClientRects 噪声 | ✅ | 默认关闭，开启后 ±0.02px |
| WebRTC | ⚠️ | 可禁用；或过滤 host 内网候选。**无法**伪造 srflx 公网 IP |
| 地理位置 | ✅ | 拒绝 / 固定坐标 |
| 字体列表 | ❌ | WebKit 不提供枚举 API，只能改测量值，做不到真实字体表替换 |
| TLS / HTTP2 / GPU 驱动指纹 | ❌ | 属于内核与系统层，WebKit 完全不开放 |
| `window.innerWidth/innerHeight` | ❌ | 等于真实视口，与伪装的 `screen` 尺寸存在差异（已知风险） |
| `Accept-Language` 请求头 | ❌ | WKWebView 不允许按 WebView 改；只能改 JS 侧 `navigator.language` |
| 代理 | ✅ | HTTP CONNECT / HTTPS / SOCKS5，支持账号密码，**无需越狱、无需付费开发者权限** |
| SSH 代理 | ✅ | App 内建 SSH 隧道（NIOSSH），本地 SOCKS5 → SSH `direct-tcpip`，WebKit 全程走隧道；密码认证 |
| SSH 密钥认证 / 多跳 | 🚧 | 目前只支持密码认证；密钥认证与跳板机在规划中 |

> 结论：JS 层指纹可以做到「看着像 Windows Chrome」，但专业反检测系统（CreepJS、Pixelscan、Cloudflare 等）仍可能识别出 WebKit 特征。期望值是"降低关联度"，不是"绝对隐身"。

## 安装（未签名 IPA）

本仓库通过 GitHub Actions 产出**未签名 IPA**，需要你自己签名：

1. 打开 Actions → `build-ipa` → 最新一次运行 → 下载 `RoyLBrowser-unsigned-ipa`
2. 用 [Sideloadly](https://sideloadly.io/)（Windows / macOS）或 AltStore 签名安装：
   - 免费 Apple ID：每 7 天需要重新签名，最多 3 个 App
   - 付费开发者账号：签名有效期 1 年
3. 首次打开需要在「设置 → 通用 → VPN与设备管理」里信任证书

> 为什么不做「设备码（UDID）授权」：那需要付费开发者账号生成包含你 UDID 的 ad-hoc 描述文件。如果你有付费账号，也可以把 `.p12` + 描述文件接进 Actions 直接出已签名 IPA（见下方路线图）。

## 自己构建

```bash
# macOS + Xcode 16+，需要 xcodegen
brew install xcodegen
xcodegen generate
open RoyLBrowser.xcodeproj      # 真机运行需要你自己的签名证书
```

或在 GitHub Actions 上自动构建（公开仓库免费）：

```
Actions → build-ipa → Run workflow
```

构建产物：

- `RoyLBrowser-unsigned.ipa`（Sideloadly / AltStore 用）
- `RoyLBrowser-unsigned.app.zip`（其他重签工具用）

## 远端模式（真 Chromium 指纹）

本地模式受限于 WebKit；如果要和桌面指纹浏览器完全一致，用仓库里的 `agent/`：

```bash
cd agent && npm install && npm start
# 终端会打印 http://192.168.x.x:8765 和令牌，填到 iPhone 端即可
```

它把一台电脑上的 Chromium（或上游 `VirtualBrowser.exe`）按环境启动，用 CDP 把画面串流给手机、
把触摸/键盘转发回浏览器，指纹与代理完全由那个 Chromium 负责。协议与字段见 [agent/README.md](agent/README.md)。

**Debian / Ubuntu 一键部署**（服务器常开，手机远程用真 Chromium）：

```bash
curl -fsSL https://raw.githubusercontent.com/roysion/RoyL-Browser-iOS/main/scripts/install-agent-debian.sh | sudo bash
```

详见 [docs/REMOTE-DEPLOY.md](docs/REMOTE-DEPLOY.md)。

## 项目结构

```
Sources/
  App/        入口、全局状态
  Models/     环境配置模型（Profile / 代理 / 指纹目录）
  Storage/    profiles.json 持久化
  Proxy/      ProxyConfiguration 应用（每环境独立出口）
  Web/        配置装配、注入脚本、WKWebView 引擎、起始页、自检探针
  UI/         环境列表、编辑页、浏览器页、指纹自检、设置
Resources/
  injection.js          指纹注入引擎（约 700 行）
  Assets.xcassets/      图标与强调色
agent/                  远端 Chromium agent（Node 22，零构建，仅依赖 ws）
  src/                  CDP 客户端 / 驱动 / 会话 / HTTP+WS 服务
  test/                 11 个用例（协议 + 坐标换算 + 认证注入 + 串流回执）
docs/
  FEASIBILITY.md        上游源码分析 + iOS 可行性论证
scripts/
  make_icon.py          图标生成（纯标准库）
```

## 环境配置 JSON

导出格式就是 `profiles.json`，可以直接编辑后再导入：

```json
[
  {
    "name": "环境 1",
    "group": "默认分组",
    "os": "Windows",
    "chromeVersion": "142",
    "uaMode": "auto",
    "proxy": { "mode": "custom", "proto": "SOCKS5", "host": "1.2.3.4", "port": 1080,
               "username": "u", "password": "p", "remoteAPI": "" },
    "language": "en-US",
    "languages": ["en-US", "en"],
    "timezone": "America/New_York",
    "screenWidth": 1920, "screenHeight": 1080, "colorDepth": 24, "devicePixelRatio": 1,
    "cpuCores": 8, "memoryGB": 8,
    "canvasNoise": true, "webglNoise": true, "audioNoise": true, "clientRectsNoise": false,
    "webglVendor": "Google Inc. (NVIDIA)",
    "webglRenderer": "ANGLE (NVIDIA, NVIDIA GeForce RTX 3060 Direct3D11 vs_5_0 ps_5_0, D3D11)",
    "webrtcMode": "replace", "dnt": false,
    "geoMode": "block", "geoLat": 40.7128, "geoLon": -74.006,
    "cookiesJSON": ""
  }
]
```

探测不到的字段会自动回退默认值，兼容旧版本配置文件。

## 路线图

- [x] v0.1 多环境 + 指纹注入 + 独立代理 + 未签名 IPA
- [x] v0.2 SSH 代理：App 内建 SSH 隧道（NIOSSH 直连转发），本地 SOCKS5 交给 WebKit
- [ ] v0.2 按 IP 自动匹配时区 / 语言（IP 地理库）
- [x] v0.3 远端 Chromium agent：Windows/macOS 上跑 `agent/`，通过 CDP 串流操作真正的 Chromium，可直接驱动上游 `VirtualBrowser.exe`（`workerId` → `--worker-id`），获得 100% 一致的 Chromium 指纹
- [x] v0.3 iOS 端接入远端 agent：设置里填地址与令牌，画面按归一化坐标转发触摸，横向拖拽=鼠标拖选，纵向拖拽=滚轮
- [ ] v0.5 IP 协议强制（自动 / IPv4 / IPv6）：把 WebView 流量改道到内置 SOCKS5，由 App 控制 DNS 解析与连接
- [ ] v0.5 SSH 公钥认证 / 跳板机；远端模式音频转发、多客户端、TLS 隧道
- [ ] v0.4 已签名 IPA 流水线（付费账号 + UDID 描述文件 + App Store Connect API Key）

## 已知问题

- 起始页以 `loadHTMLString` 加载，`location.href` 为伪域名 `start.royl.local`，不影响指纹项
- iOS 上首次加载可能弹出 WebKit 的本地网络权限提示（使用内网代理时）
- `NSAllowsArbitraryLoads` 已开启，便于直连 HTTP 站点；上架 App Store 需要收紧

## 免责声明

本项目仅供技术研究、隐私保护与多账号合规隔离使用，不得用于任何违法用途。使用本工具造成的任何后果（账号风险、数据丢失、法律责任等）由使用者自行承担。

## 致谢

- [Virtual-Browser/VirtualBrowser](https://github.com/Virtual-Browser/VirtualBrowser)：问题域与功能参考（BSD-3-Clause）
- [FingerprintJS](https://fingerprintjs.github.io/fingerprintjs/) / [BrowserLeaks](https://browserleaks.com/) / [CreepJS](https://github.com/abrahamjuliot/creepjs)：指纹验证工具
