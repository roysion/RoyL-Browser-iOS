#!/usr/bin/env bash
# RoyL 远端 Chromium agent —— Debian / Ubuntu 一键部署
#
#   curl -fsSL https://raw.githubusercontent.com/roysion/RoyL-Browser-iOS/main/scripts/install-agent-debian.sh | sudo bash
#
# 可选环境变量：
#   ROYL_PORT      监听端口，默认 8765
#   ROYL_TOKEN     指定令牌（默认随机生成并保存到 /etc/royl-agent/token）
#   ROYL_BRANCH    分支，默认 main
#   ROYL_HEADLESS  1=无头（默认，服务器推荐），0=有头（需要桌面环境）
set -euo pipefail

PORT="${ROYL_PORT:-8765}"
BRANCH="${ROYL_BRANCH:-main}"
HEADLESS="${ROYL_HEADLESS:-1}"
REPO="https://github.com/roysion/RoyL-Browser-iOS"
INSTALL_DIR="/opt/royl-agent"
CONF_DIR="/etc/royl-agent"
SERVICE="royl-agent"
RUN_USER="royl"

log() { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }

if [ "$(id -u)" -ne 0 ]; then
  warn "请用 root 运行：sudo bash $0"
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive

log "安装系统依赖（Chromium、中文字体、Node 依赖）"
apt-get update -qq
apt-get install -y -qq --no-install-recommends \
  curl ca-certificates git chromium fonts-noto-cjk fonts-noto-color-emoji \
  unzip xz-utils jq >/dev/null

CHROMIUM=""
for candidate in /usr/bin/chromium /usr/bin/chromium-browser /usr/lib/chromium/chromium; do
  if [ -x "$candidate" ]; then CHROMIUM="$candidate"; break; fi
done
if [ -z "$CHROMIUM" ]; then
  warn "没找到 chromium，可改用 Google Chrome 后重新运行"
  exit 1
fi
log "Chromium: $CHROMIUM"

if ! command -v node >/dev/null 2>&1 || [ "$(node -p 'process.versions.node.split(".")[0]')" -lt 22 ]; then
  log "安装 Node.js 22"
  curl -fsSL https://deb.nodesource.com/setup_22.x | bash - >/dev/null
  apt-get install -y -qq nodejs >/dev/null
fi
log "Node: $(node -v)"

log "获取 agent 代码"
rm -rf "$INSTALL_DIR"
mkdir -p "$INSTALL_DIR"
TARBALL="$REPO/archive/refs/heads/$BRANCH.tar.gz"
if ! curl -fsSL --max-time 30 "$TARBALL" -o /tmp/royl-agent.tar.gz; then
  warn "GitHub 直连失败，改用镜像重试"
  curl -fsSL --max-time 60 "https://ghproxy.net/$TARBALL" -o /tmp/royl-agent.tar.gz
fi
tar xzf /tmp/royl-agent.tar.gz -C /tmp
rm -f /tmp/royl-agent.tar.gz
SRC=$(ls -d /tmp/RoyL-Browser-iOS-* | head -n 1)
cp -R "$SRC/agent/." "$INSTALL_DIR/"
rm -rf "$SRC"
(cd "$INSTALL_DIR" && npm install --omit=dev --no-audit --no-fund >/dev/null)
log "agent 依赖已安装"

mkdir -p "$CONF_DIR"
if [ -n "${ROYL_TOKEN:-}" ]; then
  echo "$ROYL_TOKEN" > "$CONF_DIR/token"
elif [ ! -f "$CONF_DIR/token" ]; then
  head -c 24 /dev/urandom | base64 | tr -d '/+=' | head -c 24 > "$CONF_DIR/token"
fi
TOKEN=$(cat "$CONF_DIR/token")
chmod 600 "$CONF_DIR/token"

if ! id -u "$RUN_USER" >/dev/null 2>&1; then
  useradd --system --create-home --shell /usr/sbin/nologin "$RUN_USER"
fi
mkdir -p /var/lib/royl-agent
chown -R "$RUN_USER:$RUN_USER" "$INSTALL_DIR" /var/lib/royl-agent
chmod +x "$INSTALL_DIR/src/index.js"

EXTRA="--disable-dev-shm-usage --disable-gpu --no-first-run --font-render-hinting=none"
if [ "$HEADLESS" = "1" ]; then
  EXTRA="--headless=new $EXTRA"
fi
# 以普通用户运行可保留 Chromium 沙箱；容器里若报错，可把 --no-sandbox 加进 EXTRA
if [ "${ROYL_NO_SANDBOX:-0}" = "1" ]; then
  EXTRA="$EXTRA --no-sandbox"
fi

log "写入 systemd 服务"
cat > "/etc/systemd/system/$SERVICE.service" <<UNIT
[Unit]
Description=RoyL remote Chromium agent
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=$RUN_USER
WorkingDirectory=$INSTALL_DIR
Environment=ROYL_TOKEN=$TOKEN
Environment=ROYL_PORT=$PORT
Environment=ROYL_DATA=/var/lib/royl-agent
Environment=ROYL_BROWSER=$CHROMIUM
Environment=ROYL_EXTRA_ARGS=$EXTRA
ExecStart=/usr/bin/node $INSTALL_DIR/src/index.js --port $PORT --token $TOKEN --data-dir /var/lib/royl-agent --browser $CHROMIUM
Restart=always
RestartSec=3
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable --now "$SERVICE" >/dev/null
sleep 2

if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
  ufw allow "$PORT"/tcp >/dev/null || true
  log "已在 ufw 放行 $PORT/tcp"
fi

PUBLIC_IP=$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || true)
LAN_IP=$(hostname -I 2>/dev/null | awk '{print $1}')

printf '\n\033[1;32m✓ 部署完成\033[0m\n\n'
printf '  状态 : '; systemctl is-active "$SERVICE"
printf '  地址 : http://%s:%s\n' "${PUBLIC_IP:-$LAN_IP}" "$PORT"
printf '  令牌 : %s\n\n' "$TOKEN"
printf '  iPhone 端：设置 → 远端 Chromium → 填上面的地址与令牌\n'
printf '  自检   : curl -s http://127.0.0.1:%s/api/health\n' "$PORT"
printf '  日志   : journalctl -u %s -f\n' "$SERVICE"
printf '  重启   : systemctl restart %s\n\n' "$SERVICE"
printf '  提醒：%s 端口是明文 HTTP，公网暴露请加 TLS 反代或走内网/VPN。\n\n' "$PORT"
