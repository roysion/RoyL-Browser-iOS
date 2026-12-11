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

## 常见问题

| 现象 | 处理 |
|---|---|
| 连接后一直黑屏 | `journalctl -u royl-agent -f` 看 Chromium 是否启动失败；容器里加 `ROYL_NO_SANDBOX=1` |
| 中文显示方块 | `apt install fonts-noto-cjk` 后 `systemctl restart royl-agent` |
| 视频不播放 | 服务器无 GPU 时用 `--disable-gpu`（脚本默认已加）；H.264 需要 `chromium-codecs-ffmpeg-extra` |
| 打开很慢 | 降低画质：手机端连上后 `⋯` → 或改 `agent` 的默认 `quality` |
| 端口不通 | 云厂商安全组也要放行 8765（ufw 只管本机） |
