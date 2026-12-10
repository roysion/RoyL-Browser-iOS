# 安装说明（未签名 IPA → 你自己的证书签名）

RoyL 浏览器以**未签名 IPA** 形式发布。iOS 只接受 Apple 签名的 App，所以最后一步必须由你用自己的 Apple ID / 开发者证书完成。

## 一、拿到 IPA

1. 打开 <https://github.com/roysion/RoyL-Browser-iOS/actions>
2. 点最新的 `build-ipa` 运行
3. 页面底部 **Artifacts** → 下载 `RoyLBrowser-unsigned-ipa.zip`
4. 解压得到 `RoyLBrowser-unsigned.ipa`

## 二、签名安装

### 方案 A：Sideloadly（Windows / macOS，最省事）

1. 电脑安装 [Sideloadly](https://sideloadly.io/) 与 iTunes（Windows 需装 iTunes 以提供驱动）
2. 数据线连 iPhone，信任电脑
3. Sideloadly 中：
   - `IPA`：选择 `RoyLBrowser-unsigned.ipa`
   - `Apple ID`：填你的 Apple ID（免费账号即可）
   - 点 `Start`，输入 Apple ID 密码（部分账号需要在 [appleid.apple.com](https://appleid.apple.com) 生成 App 专用密码）
4. 手机上：设置 → 通用 → VPN与设备管理 → 信任你的开发者证书
5. 打开 RoyL 浏览器

> 免费 Apple ID：**7 天**后 App 会闪退，重新点一次 Start 即可续签；同时最多 3 个自签 App。
> 付费开发者账号：签名有效期 1 年。

### 方案 B：AltStore / SideStore

1. 电脑安装 AltServer，手机装 AltStore
2. AltStore → `My Apps` → `+` → 选择 IPA
3. 输入 Apple ID 签名

> 需要在手机上保持 AltStore 刷新（同一 Wi-Fi 下 AltServer 常开，或使用 SideStore + JIT 方案）。

### 方案 C：付费开发者账号 + UDID 描述文件（1 年有效）

有付费账号时推荐这种方式，App 不会 7 天过期：

1. 在 [developer.apple.com](https://developer.apple.com/account/resources/devices/list) 注册设备 UDID（手机连电脑后用 Sideloadly / iMazing 读取 UDID）
2. `Certificates` 创建证书并导出 `.p12`
3. `Profiles` 创建 **Ad Hoc** 描述文件，勾选刚注册的 UDID 和设备
4. 把 `.p12`（base64）和 `.mobileprovision`（base64）作为仓库 Secret 提供给我
   （或本地用 `xcodebuild -exportArchive` / `zsign` / `ldid` 自签）

这条路径也是后续要做「设备码授权 + 自动出已签名 IPA」流水线的基础。

## 三、第一次使用

1. 打开 App → 右上角 `+` 创建环境
2. 编辑环境：选操作系统 / Chrome 版本、填代理、选时区语言、按需开噪声
3. 点环境 → 进入浏览器
4. 起始页点「运行指纹自检」，可看到当前环境实际生效的 UA / 时区 / 屏幕 / Canvas / WebGL 哈希

## 四、常见问题

| 现象 | 原因 / 处理 |
|---|---|
| 打开就闪退 | 证书被吊销或 7 天到期，重新签名 |
| 提示「无法验证 App」 | 设置 → 通用 → VPN与设备管理 → 信任证书 |
| 代理连不上 | 检查协议与端口；HTTP 代理需要支持 CONNECT；SOCKS5 需支持用户名密码认证 |
| 某些站点样式异常 | ClientRects 噪声默认关闭；若开启，个别站点可能出现亚像素级布局偏差 |
| WebRTC 检测不到 | 默认模式会过滤 host 候选；如需完全禁用，编辑环境里选「直接禁用」 |
| 打不开 HTTP 站点 | 已开启 ATS 例外；若仍失败，检查代理是否拦截明文流量 |
