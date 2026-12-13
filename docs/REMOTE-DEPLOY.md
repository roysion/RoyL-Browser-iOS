# 远程模式部署（Debian / Ubuntu 一键）

用一台常开的服务器（或你家里的电脑）跑真 Chromium，iPhone 只做画面与输入。
指纹、代理、Cookie 全部在服务器上的 Chromium 里，**与桌面浏览器完全一致**——
适合"只认桌面 Chromium"的政务/办公后台。

```
iPhone ──WebSocket 串流──▶ 服务器 agent ──CDP──▶ Chromium
```

## 一键部署

在 Debian / Ubuntu 上执行（需要 root）：

```bash
curl -fsSL https://raw.githubusercontent.com/roysion/RoyL-Browser-iOS/main/scripts/install-agent-debian.sh | sudo bash
```

脚本会做这些事：

1. 安装 `chromium`、中文字体（`fonts-noto-cjk`，否则中文页面是方块）、`git` 等依赖
2. 若 Node < 22，通过 NodeSource 安装 Node 22
3. 下载 `agent/` 到 `/opt/royl-agent` 并安装依赖（仅 `ws`）
4. 生成令牌并存到 `/etc/royl-agent/token`（`600` 权限）
5. 创建系统用户 `royl`，写入并启动 systemd 服务 `royl-agent`（开机自启、崩溃自动拉起）
6. 如启用了 ufw，自动放行端口

完成后终端会打印：

```
✓ 部署完成
  状态 : active
  地址 : http://<公网 IP>:8765
  令牌 : xxxxxxxxxxxxxxxxxxxxxxxx
```

## 可选参数

```bash
# 换端口
ROYL_PORT=9000 curl ... | sudo ROYL_PORT=9000 bash

# 指定令牌（默认随机）
sudo ROYL_TOKEN=my-secret-token bash install-agent-debian.sh

# 有桌面的机器想看到真实窗口
sudo ROYL_HEADLESS=0 bash install-agent-debian.sh

# 容器内（Chromium 沙箱无法启用）
sudo ROYL_NO_SANDBOX=1 bash install-agent-debian.sh
```

## iPhone 端

设置 → 远端 Chromium → 主机填上面打印的地址、端口 8765、令牌粘贴 → 选择环境 → 连接。

连上后：点击 = 远端点击，横向拖拽 = 鼠标拖选，纵向拖拽 = 滚轮，`⋯` 里有远端键盘与诊断。

## 常用运维

```bash
systemctl status royl-agent      # 状态
journalctl -u royl-agent -f      # 实时日志
systemctl restart royl-agent     # 重启
cat /etc/royl-agent/token        # 查看令牌

# 自检
curl -s http://127.0.0.1:8765/api/health
```

## 安全建议

- agent 只用共享令牌鉴权，**不要**把 8765 直接暴露在公网裸奔；至少：
  - 用 `ufw allow from <你的固定 IP> to any port 8765`
  - 或者走 WireGuard / Tailscale 内网
  - 或者用 Caddy/Nginx 加 TLS 反代到 8765
- 每个环境一个 Chromium 进程 + 独立 `user-data-dir`（`/var/lib/royl-agent/profiles/<id>`）
- 服务器需要中文字体，否则中文站点显示方块；脚本已装 `fonts-noto-cjk`

## TLS 反代（Caddy）

8765 是明文 HTTP。要加密就套一层 Caddy，让它终止 TLS 并转发到 agent：

```caddyfile
{
	admin off
}

# sslip.io 会把 68-164-22-137.sslip.io 解析到 68.164.22.137，无需自己买域名
68-164-22-137.sslip.io {
	encode gzip

	reverse_proxy 127.0.0.1:8765 {
		flush_interval -1      # 串流要有数据立刻下发
	}
}
```

```bash
useradd --system --home /var/lib/caddy --shell /usr/sbin/nologin caddy
mkdir -p /var/log/caddy && chown -R caddy:caddy /var/log/caddy /var/lib/caddy
curl -fsSL "https://caddyserver.com/api/download?os=linux&arch=amd64" -o /usr/local/bin/caddy
chmod +x /usr/local/bin/caddy
caddy validate --config /etc/caddy/Caddyfile
systemctl enable --now caddy
```

要点：

- **Let's Encrypt 的 HTTP-01 校验需要 80 端口对公网可达**；443 留给 TLS。两个端口要被云厂商安全组和本机防火墙同时放行。
- 非 root 运行 Caddy 要给它绑定特权端口的权限：
  `AmbientCapabilities=CAP_NET_BIND_SERVICE` + `CapabilityBoundingSet=CAP_NET_BIND_SERVICE`。
- 日志目录必须先 `chown caddy:caddy`，否则启动时报 `permission denied`。
- 配置了 `admin off` 后 `caddy reload` 连不上管理接口，改配置要用 `systemctl restart caddy`。
- 走 TLS 后，iPhone 端「远端 Chromium」打开 **TLS 加密**开关，主机填域名、端口填 443。
- 建议 TLS 跑通后把 agent 收回 `127.0.0.1`，公网只留 Caddy 一个入口。
- 证书位置：`/var/lib/caddy/.local/share/caddy/certificates/`；Caddy 会自动续期。

## 下载与扩展

agent 侧已经接管这两件事，手机端只需要调用接口：

- **下载**：启动时下发 `Browser.setDownloadBehavior`（`allowAndName`），Chromium 用 guid 落盘到
  `/var/lib/royl-agent/downloads/`，原始文件名记在内存里，`GET /api/downloads/<guid>/file` 下载时通过
  `Content-Disposition` 还原。记录超过 7 天会在下次启动时自动清理（`DownloadStore.sweep`），注意别让下载把盘吃满。
- **扩展**：`POST /api/extensions` 传 `{"zipBase64": "..."}`，服务端解压到
  `/var/lib/royl-agent/extensions/<id>/`，创建新环境时自动加 `--load-extension` + `--disable-extensions-except`。
  只支持**解包后含 manifest.json 的 zip**，`.crx` 请先拆开。扩展在**下次创建环境**时生效，装完要断开重连。
- 扩展依赖完整图形栈，必须用发行版 chromium（`--headless=new`）；`chrome-headless-shell` 会静默忽略扩展。

```bash
# 手工验证扩展是否真的注入
curl -s -H "Authorization: Bearer $TOKEN" http://127.0.0.1:8765/api/extensions
```

## 磁盘回收

服务器往往只有几十 G，远端浏览器每个环境一个 `user-data-dir`，时间长了会吃满。agent 自带两级回收：

| 变量 | 默认 | 作用 |
|---|---|---|
| `ROYL_PROFILE_MAX_AGE_DAYS` | 14 | 超过 N 天没动过的环境目录直接删 |
| `ROYL_PROFILES_MAX_MB` | 600 | 环境目录总量上限，超了按最久未用删 |
| `ROYL_HOUSEKEEPING_MS` | 6h | 巡检间隔（启动 90 秒后先跑一次） |

运行中的会话不会被回收。手工清理时也可以直接删 `/var/lib/royl-agent/profiles/` 下不要的环境目录。

## 常见问题

| 现象 | 处理 |
|---|---|
| 连接后一直黑屏 | `journalctl -u royl-agent -f` 看 Chromium 是否启动失败；容器里加 `ROYL_NO_SANDBOX=1` |
| 中文显示方块 | `apt install fonts-noto-cjk` 后 `systemctl restart royl-agent` |
| 视频不播放 | 服务器无 GPU 时用 `--disable-gpu`（脚本默认已加）；H.264 需要 `chromium-codecs-ffmpeg-extra` |
| 打开很慢 | 降低画质：手机端连上后 `⋯` → 或改 `agent` 的默认 `quality` |
| 端口不通 | 云厂商安全组也要放行 8765（ufw 只管本机） |
