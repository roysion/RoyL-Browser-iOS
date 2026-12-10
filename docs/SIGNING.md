# 签名与分发（Ad Hoc / 开发证书）

仓库只发布**未签名 IPA**；签名在你自己的机器上用你的证书完成，私钥永远不进仓库。

## 一、怎么判断拿到的证书是什么类型

```bash
# 1. 解开描述文件
openssl smime -inform der -verify -noverify -in profile.mobileprovision -out profile.plist
# 2. 看关键字段
python3 - <<'PY'
import plistlib
p = plistlib.load(open('profile.plist','rb'))
print('TeamName          :', p.get('TeamName'))
print('AppIDName         :', p.get('AppIDName'))
print('app-identifier    :', (p.get('Entitlements') or {}).get('application-identifier'))
print('ProvisionedDevices:', (p.get('ProvisionedDevices') or [])[:5])
print('ProvisionsAllDevices:', p.get('ProvisionsAllDevices'))
print('ExpirationDate    :', p.get('ExpirationDate'))
PY
```

| 现象 | 类型 | 能不能装到你手机 |
|---|---|---|
| 有 `ProvisionedDevices`，数量有限 | **Ad Hoc**（`iPhone Distribution`） | 只有列表里的 UDID 能装 |
| 有 `ProvisionsAllDevices: true` | 企业（In-House） | 任何设备都能装，但最容易被吊销 |
| `get-task-allow: true` | 开发签名 | UDID 必须在列表里 |
| App ID 带 `*` | 通配符 | 任意 bundle id 都行 |
| App ID 无 `*` | 固定 App ID | **bundle id 必须精确等于它** |

固定 App ID 这一条最容易踩坑：`app.meerkat3848.sunstone3531` 这类描述文件要求
`CFBundleIdentifier` 与它完全一致，否则安装时报 `Unable to Install` / `ApplicationVerificationFailed`。

## 二、用 zsign 直接签名（不需要 Mac）

```bash
# 1. 取 zsign（Linux x86_64 / macOS / Windows 都有预编译包）
#    https://github.com/zhlynn/zsign/releases

# 2. 一行签名（脚本会自动从描述文件读 App ID 并改写 bundle id）
./scripts/sign_ipa.sh RoyLBrowser-unsigned.ipa cert.p12 '<p12密码>' profile.mobileprovision out.ipa

# 3. 校验签名结构
python3 scripts/verify_signed_ipa.py out.ipa profile.mobileprovision
```

等价的手工命令：

```bash
zsign -k cert.p12 -p '<p12密码>' -m profile.mobileprovision \
      -b app.meerkat3848.sunstone3531 -z 9 \
      -o RoyLBrowser-signed.ipa RoyLBrowser-unsigned.ipa
```

`zsign` 会做四件事：改写 bundle id、把描述文件塞进 `embedded.mobileprovision`、
重新生成 `_CodeSignature/CodeResources`、在 Mach-O 里写入 CodeDirectory + CMS 签名
（首次签名需要 `Realloc CodeSignature space`，属正常现象）。

## 三、安装已签名 IPA

预签名 IPA **不需要再签一次**，直接装即可：

| 工具 | 操作 |
|---|---|
| 爱思助手（Windows） | 我的设备 → 应用 → 导入安装 / 选择 IPA 安装 |
| Apple Configurator 2（macOS） | 拖入 IPA |
| iMazing | 应用 → 安装 IPA |
| Sideloadly | 关掉「用 Apple ID 重签」，仅推送安装 |

装完第一次打开会提示「不受信任的开发者」：设置 → 通用 → VPN与设备管理 → 信任对应证书。

> 如果工具偷偷用你的免费 Apple ID 重签了一次，有效期会变成 7 天，等于白折腾——
> 安装前确认它走的是"直接安装"而不是"重签"。

## 四、本次使用的证书（记录）

| 项 | 值 |
|---|---|
| 类型 | Ad Hoc（`iPhone Distribution`），非企业证书 |
| 团队 | `U6QGHFQ6PK` / Ly Van Nguyen（第三方账号，非本项目） |
| 证书有效期 | 2026-12-03 → **2027-12-03** |
| 描述文件过期 | **2027-12-03** |
| 已注册设备 | `00008150-001202DE223B401C`（**只有一个**） |
| App ID | `app.meerkat3848.sunstone3531`（固定，非通配符） |
| 描述文件附带能力 | 含 NetworkExtension、Keychain、APS 等（zsign 会原样写入 entitlements） |

**风险与须知**

1. 这是第三方共享签名证书，Apple 随时可能吊销；吊销后 App 直接闪退，只能换证书重签。
2. 团队名不是你的名字，App 里所有系统级标识（钥匙串、容器）都挂在该团队下。
3. p12 口令若能猜到（例如 `1`），说明发证方可能对多个买家用了同一个私钥。**不要把 p12 交给任何人**，也不要提交进 Git。
4. 想再加设备，只能让发证方把 UDID 注册进新的描述文件；用你自己的付费账号则可以在
   developer.apple.com 自助添加设备并生成 Ad Hoc 描述文件。

## 五、换成自己的账号（推荐）

1. 付费开发者账号 → developer.apple.com → Devices 注册 UDID
2. Certificates 生成证书并导出 `.p12`
3. Profiles 生成 **Ad Hoc** 描述文件（勾选设备）
4. 用上面的 `scripts/sign_ipa.sh` 重新签名

后续可以把这套流程放进 GitHub Actions（证书与描述文件存为仓库 Secret，
私钥用 `base64` 传入并在运行后清除），这样每次构建都能自动出已签名 IPA。
注意：公开仓库不能放私钥；Secret 也需要用仓库公钥加密后上传。
