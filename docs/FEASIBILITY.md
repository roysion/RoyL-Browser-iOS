# 可行性分析：把 VirtualBrowser 做到 iOS

> 对应上游仓库：[Virtual-Browser/VirtualBrowser](https://github.com/Virtual-Browser/VirtualBrowser)（BSD-3-Clause，3.3k stars）

## 1. 上游仓库到底开源了什么

```
server/   3.1MB  Vue 2 + Element UI 的浏览器内置管理界面
worker/   964KB  Vue 3 单页（指纹自测 / 环境配置）
automation/ 32KB Playwright / Python 调用示例
assets/   552KB  文档截图
```

原生桥只有 9 个方法（`server/src/api/native.js`、`worker/src/utils/native.js`）：

```
getBrowserList  setBrowserList  deleteBrowser  launchBrowser  getRuningBrowser
getGlobalData   setGlobalData   getBrowserVersion  setIpGeo
```

调用方式是最老的 Chromium WebUI 绑定：

```js
chrome.send('launchBrowser', [callbackName, id])
cr.webUIResponse(callbackName, status, data)   // 原生回调
```

**指纹改写逻辑没有一行在仓库里。** Releases 只发布预编译二进制：

```
VirtualBrowser.Setup.2.4.0.exe  /  VirtualBrowser-2.4.0-arm64.dmg  /  VirtualBrowser-2.4.0-linux-amd64.deb
```

`automation/README.md` 也写明要用 `executablePath: 'D:\\VirtualBrowser\\Chrome-bin\\VirtualBrowser.exe'`，
即引擎是产线外的 Chromium fork。结论：**不存在"移植"路径，只能按功能重新实现。**

## 2. iOS 的三条硬约束

| 约束 | 现状 | 影响 |
|---|---|---|
| 浏览器引擎 | iOS 上第三方 App 只能使用 WebKit。欧盟 DMA 允许替代引擎，但需要 Apple 特批的 `web-browser-engine` entitlement 且仅限欧盟分发，个人签名拿不到 | 无法复用 Chromium 的 C++ 指纹补丁，只能在 JS 层重写 |
| 代理 | `WKWebView` 早期不支持按 View 配置代理，只能靠 Network Extension（需付费账号 entitlement） | 原本是最大的拦路虎，但 iOS 17 起已解决（见 §3） |
| 构建/签名 | IPA 必须经 Apple 签名，且必须 macOS + Xcode 编译 | 本机是 Linux，构建交给 GitHub Actions 的 macOS runner |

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
且环境之间互不可见 —— 等价于上游 "一台机器多套独立指纹环境" 的隔离目标。

### 3.3 指纹注入

`WKUserScript(injectionTime: .atDocumentStart, forMainFrameOnly: false)` 在页面脚本执行前注入，
改写原型链上的 getter。所有改写都用「环境种子 + 元素坐标」做确定性哈希，
保证同一环境刷新多次得到同一个 Canvas / WebGL / Audio 哈希（随机噪声每次不同反而会被识别为异常）。

## 4. 与上游能力的差异

| 上游（Chromium C++） | 本仓库（WebKit JS） |
|---|---|
| 请求头 UA / Sec-CH-UA 全链路一致 | UA 头一致；Sec-CH-UA 仅有 JS 层 |
| TLS 指纹、HTTP2 指纹、端口扫描防护 | 无（WebKit 不开放） |
| 字体表整体替换 | 仅测量值微扰 |
| WebRTC 完整栈（srflx / relay 伪造） | 只能禁用或过滤 host 候选 |
| 代理覆盖全部流量（含 UDP） | 仅 TCP；WebRTC UDP 不受控 |
| 环境数据目录隔离 | `WKWebsiteDataStore` 隔离，等效 |
| 插件（crx）系统 | 无（iOS 不支持浏览器扩展） |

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

后续若要「设备码授权」（把 UDID 注册进 ad-hoc 描述文件），需要付费账号 + App Store Connect API Key，
可作为 v0.4 的流水线增强。

## 6. 风险与预期管理

1. **识别风险**：WebKit 与 Chromium 在 `navigator` 之外的特征差异无法消除（`innerWidth` 与 `screen` 不一致、
   `Accept-Language` 头、WebRTC 栈、字体表）。对 CreepJS / Pixelscan 这类检测，预期是「显著降低关联度」，
   而不是「完全隐身」。
2. **合规风险**：指纹浏览器属于双用途工具。本仓库定位为「隐私隔离 / 多账号合规运营」，
   不提供任何绕过平台风控的定制服务。
3. **签名风险**：未签名 IPA 依赖用户自己的证书，证书被吊销会直接闪退，属于正常现象。
