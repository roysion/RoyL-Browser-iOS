#!/usr/bin/env bash
# 用你自己的 p12 + mobileprovision 给未签名 IPA 签名（Linux / macOS / Windows-WSL 均可）
#
# 用法：
#   ./scripts/sign_ipa.sh <unsigned.ipa> <cert.p12> <p12密码> <profile.mobileprovision> [out.ipa]
#
# 依赖：zsign（https://github.com/zhlynn/zsign/releases）、openssl、python3
set -euo pipefail

if [ $# -lt 4 ]; then
  echo "用法: $0 <unsigned.ipa> <cert.p12> <p12密码> <profile.mobileprovision> [out.ipa]" >&2
  exit 2
fi

IPA="$1"
P12="$2"
P12_PASS="$3"
PROFILE="$4"
OUT="${5:-${IPA%.ipa}-signed.ipa}"
ZSIGN="${ZSIGN:-zsign}"

for f in "$IPA" "$P12" "$PROFILE"; do
  [ -f "$f" ] || { echo "找不到文件: $f" >&2; exit 2; }
done

# 描述文件里的 App ID 就是必须使用的 bundle id（非通配符描述文件必须精确匹配）
APP_ID=$(openssl smime -inform der -verify -noverify -in "$PROFILE" 2>/dev/null \
  | python3 -c 'import sys, plistlib; p = plistlib.loads(sys.stdin.buffer.read()); print(p["Entitlements"]["application-identifier"].split(".", 1)[1])')

echo "描述文件 App ID : $APP_ID"
echo "输入 IPA        : $IPA"
echo "输出 IPA        : $OUT"

"$ZSIGN" -k "$P12" -p "$P12_PASS" -m "$PROFILE" -b "$APP_ID" -z 9 -o "$OUT" "$IPA"

echo
echo "完成。装到手机上之前确认："
echo "  1) 你的设备 UDID 在这个描述文件的 ProvisionedDevices 里"
echo "  2) 安装后在 设置 → 通用 → VPN与设备管理 里信任签名证书"
