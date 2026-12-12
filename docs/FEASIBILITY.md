# 可行性分析：在 iOS 上做多环境指纹隔离

> 结论先行：iOS 上第三方 App 只能用 WebKit，拿不到 Chromium 的 C++ 层，因此本项目的做法是
> **两条腿走路**——本地模式在 WebKit + JS 注入层重建指纹隔离；远端模式把真正的桌面 Chromium
> 放在服务器上跑，手机只做画面与输入。本文记录这套取舍的依据。

## 1. 先说清楚 iOS 能给什么

| 能力 | iOS 现状 |
|---|---|
| 浏览器内核 | 第三方 App 只能使用 WebKit。欧盟 DMA 允许替代引擎，但需要 Apple 特批的 `web-browser-engine` entitlement 且仅限欧盟分发，个人签名拿不到 |
| 内核源码 | 不开放。WebKit 的 JS 绑定只暴露标准 `navigator` / `screen` / Canvas / WebGL / Audio 等接口 |
| 网络栈 | 可配置代理（iOS 17 起按 `WKWebsiteDataStore` 独立配置），但不能替换 DNS / TLS 栈 |
| 扩展 | 不支持浏览器扩展（无 CRX 机制） |

也就是说：**WebKit 层能改的是 JS 可见的一切，改不了的是 TLS 指纹、HTTP/2 帧序、字体表、WebRTC 完整栈。**

## 2. 三条硬约束与对应解法

| 约束 | 影响 | 本项目的解法 |
|---|---|---|
| 只能用 WebKit | 无法复用 Chromium 的 C++ 指纹补丁 | 本地模式：`WKUserScript` 在 `documentStart` 注入，改写原型链 getter，做确定性噪声 |
| 代理早期不可按环境配置 | 曾需 Network Extension（付费 entitlement） | iOS 17 起 `WKWebsiteDataStore.proxyConfigurations` 公开可用，免费账号也能做每环境独立出口 |
| 必须 macOS + Xcode 签名 | 本机是 Linux | 构建交给 GitHub Actions 的 macOS runner，产出未签名 IPA |

## 3. 关键技术结论（都已核对官方 API）

### 3.1 每环境独立代理 —— 无需 Network Extension

iOS 17 起 `WKWebsiteDataStore` 提供公开属性 `proxyConfigurations`：

```objc
@property (nonatomic, copy, nullable) NSArray<NSObject<OS_nw_proxy_config> *> * proxyConfigurations;
```

配合 `Network.ProxyConfiguration`：

```swift
init(httpCONNECTProxy: NWEndpoint, tlsOptions: NWProtocolTLS.Options? = nil)
init(socksv5Proxy: NWEndpoint)
func applyCredential(username: String, password: String)
```

三个必须注意的点：

1. **默认共享 store 会忽略代理配置**，必须使用独立 `WKWebsiteDataStore(forIdentifier: UUID)`；
2. 代理只对新建立的连接生效，切换代理要换 store；
3. `httpCONNECTProxy` 只处理 TCP，不支持 UDP —— 所以 WebRTC 的 UDP 流量不受代理控制（这也是本应用默认过滤内网候选的原因）。

在此基础上，SSH 隧道与"强制 IPv4/IPv6"都是同一个套路：**App 内起一个本地 SOCKS5，把流量接过去，由 App 决定怎么出去。**

> 这条结论意味着：**免费 Apple ID 自签也能做每环境独立代理**，不需要 99 美元账号，也不需要越狱。

参考：
- [WKWebsiteDataStore.proxyConfigurations](https://developer.apple.com/documentation/webkit/wkwebsitedatastore/proxyconfigurations-6g21z)
- [Network.ProxyConfiguration](https://developer.apple.com/documentation/network/proxyconfiguration)

### 3.2 每环境独立存储

```swift
let store = WKWebsiteDataStore(forIdentifier: profileUUID)   // iOS 17+
WKWebsiteDataStore.remove(forIdentifier:completionHandler:)   // 删除环境时清理
```

持久化 store 让 Cookie / localStorage / IndexedDB / Service Worker 在 App 重启后保留，
且环境之间互不可见 —— 这是"一台设备上多套互不干扰的指纹环境"的基础。

### 3.3 指纹注入

`WKUserScript(injectionTime: .atDocumentStart, forMainFrameOnly: false)` 在页面脚本执行前注入，
改写原型链上的 getter。所有改写都用「环境种子 + 元素坐标」做确定性哈希，
保证同一环境刷新多次得到同一个 Canvas / WebGL / Audio 哈希（随机噪声每次不同反而会被识别为异常）。

### 3.4 远端模式：绕开 WebKit 的天花板

WebKit 改不了的那几项（TLS 指纹、HTTP/2、字体表、WebRTC 完整栈），靠 JS 注入永远补不齐。
所以远端模式把一台服务器上的**真桌面 Chromium** 按环境启动，用 CDP 把画面串给手机：

```
iPhone ──WSS 串流──▶ Caddy(TLS) ──▶ agent(Node 22) ──CDP──▶ Chromium
```

指纹、代理、Cookie 全部在服务器上的 Chromium 里，与桌面浏览器完全一致。
手机端只负责显示与输入，`Emulation.setUserAgentOverride` 保证 UA 与 `navigator.platform` 自洽。

## 4. 两种模式的能力边界（如实说明）

| 指纹项 | 本地模式（WebKit + JS） | 远端模式（桌面 Chromium） |
|---|---|---|
| UA / Sec-CH-UA | UA 头一致；Sec-CH-UA 仅 JS 层 | 全链路一致 |
| TLS / HTTP2 指纹 | ❌ WebKit 不开放 | ✅ 与桌面 Chromium 相同 |
| 字体表 | 仅测量值微扰 | ✅ 真实系统字体 |
| WebRTC | 只能禁用或过滤 host 候选 | ✅ 完整栈 |
| 代理覆盖 | 仅 TCP；UDP 不受控 | ✅ 由服务器出口决定 |
| 环境隔离 | `WKWebsiteDataStore` 隔离 | 每环境独立 `user-data-dir` + 独立进程 |
| 浏览器扩展 | ❌ iOS 不支持 | ✅ `--load-extension` |

## 5. 交付路径

```
GitHub Actions (macos-latest, 免费额度内的公开仓库)
  ├── xcodegen generate
  ├── xcodebuild -sdk iphoneos CODE_SIGNING_ALLOWED=NO
  └── Payload/*.app → RoyLBrowser-unsigned.ipa  (artifact)
```

拿到 IPA 后的两种签名方式：

| 方式 | 账号 | 有效期 | 备注 |
|---|---|---|---|
| Sideloadly / AltStore 自签 | 免费 Apple ID | 7 天/次，最多 3 个 App | 需要 anisette 服务，Windows 可用 |
| 用自己的付费证书 + UDID 描述文件 | 付费开发者账号 | 1 年 | 可在 Actions 中接入 `.p12` + `.mobileprovision` 自动签名 |

## 6. 风险与预期管理

1. **识别风险**：WebKit 与 Chromium 在 `navigator` 之外的特征差异无法消除（`innerWidth` 与 `screen` 不一致、
   `Accept-Language` 头、WebRTC 栈、字体表）。对 CreepJS / Pixelscan 这类检测，本地模式的预期是
   「显著降低关联度」而不是「完全隐身」；需要完全一致时请用远端模式。
2. **合规风险**：指纹浏览器属于双用途工具。本项目定位为「隐私隔离 / 多账号合规运营」，
   不提供任何绕过平台风控的定制服务。
3. **签名风险**：未签名 IPA 依赖用户自己的证书，证书被吊销会直接闪退，属于正常现象。
