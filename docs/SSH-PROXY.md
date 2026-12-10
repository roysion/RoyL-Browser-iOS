# SSH 代理（App 内建隧道）

iOS 上的 WKWebView 只认两种代理：HTTP CONNECT 和 SOCKS5。所以"SSH 代理"没法直接塞给 WebKit，
RoyL 的做法是在 App 内部补上中间这一层：

```
WKWebView ──SOCKS5──▶ 127.0.0.1:<随机端口>  ──SSH direct-tcpip──▶ sshd ──▶ 目标网站
             (App 内建 SOCKS5 服务)          (NIOSSH 加密隧道)
```

全链路都在 App 内完成：不越狱、不需要 Network Extension、不需要付费开发者权限。

## 配置

编辑环境 → 代理 → 模式「自定义」→ 协议选 **SSH**：

| 字段 | 含义 |
|---|---|
| 主机 | SSH 服务器地址（不是目标网站） |
| 端口 | SSH 端口，通常是 22 |
| 账号 | SSH 用户名 |
| 密码 | SSH 密码 |

填完点「测试 SSH 隧道」，成功会显示 `本地 SOCKS5 127.0.0.1:xxxxx`，然后保存环境并打开即可。

## 实现细节

1. `SSHTunnel` 用 [swift-nio-ssh](https://github.com/apple/swift-nio-ssh) 建立 SSH 连接（密码认证，
   主机密钥首次连接 TOFU 信任并记录指纹）。
2. 连接建立后在 `127.0.0.1:0` 上起一个 SOCKS5 服务（随机端口，仅本机可访问）。
3. WebKit 的 `WKWebsiteDataStore.proxyConfigurations` 指向这个本地 SOCKS5。
4. 浏览器每建立一个 TCP 连接，App 就通过 SSH 打开一条 `direct-tcpip` 通道，
   域名解析在 SSH 服务器侧完成（符合代理语义，不会在手机侧泄露 DNS）。
5. 环境和环境之间是独立隧道、独立端口、独立 `WKWebsiteDataStore`。

**关键顺序**：代理隧道必须在创建 `WKWebView` 之前就位，否则页面会先直连出去。
所以本地模式打开环境的流程是「建隧道 → 写 proxyConfigurations → 创建 WKWebView → 加载起始页」，
期间界面显示"正在建立代理隧道…"，失败则停在错误页并给出重试按钮。

## 支持的 / 不支持的

| 能力 | 状态 |
|---|---|
| 密码认证 | ✅ |
| 任意 SSH 端口 | ✅ |
| SOCKS5 本地转发（域名在服务端解析） | ✅ |
| 多环境独立隧道 | ✅ |
| 公钥认证（id_ed25519 等） | 🚧 规划中（需要解析 OpenSSH 私钥格式） |
| 跳板机 / ProxyJump | 🚧 规划中 |
| 全局分流规则（按域名直连/走代理） | ❌ 目前全量走隧道 |
| 连接复用（ControlMaster 风格） | ❌ 单连接多通道已支持，但没有跨环境复用 |

## 常见问题

| 现象 | 原因 |
|---|---|
| 「SSH 服务器不接受密码认证」 | 服务端禁用了密码登录（`PasswordAuthentication no`），需要开启或用密钥 |
| 「连接 SSH 服务器失败：... timeout」 | 端口/防火墙问题；先确认手机所在网络能访问该端口 |
| 隧道建好但网页打不开 | 服务端 `AllowTcpForwarding no` 会拒绝 direct-tcpip；在 sshd_config 打开 |
| 打开环境一直显示"正在建立代理隧道" | 服务器握手慢或网络不通；25 秒后会报错 |
| 隧道时断时续 | iOS 会在后台挂起 App，回到前台可能需要重新打开环境（隧道会重建） |

## 与远端模式的关系

- 本地模式 + SSH：指纹由 WebKit + 注入脚本提供，流量走 SSH。
- 远端模式（`agent/`）：指纹由电脑上的真 Chromium 提供，SSH 由 agent 侧的本地 SOCKS 承担
  （`ssh -D` 或系统代理），手机只负责显示。
