#!/usr/bin/env bash
# 个人自用安装（免费 Apple 个人开发团队 / 7 天有效签名）。
#
# 这个脚本构建“仅本机存储”的个人版：不启用 iCloud/CloudKit（个人团队不支持），
# 保留 App Group（Widget 可读快照）、本地通知、Widget、本地备份与全部记账功能。
# 使用你 Mac 上已登录 Xcode 的 Apple ID 自动签名，并通过数据线/本地网络安装到已配对的 iPhone。
#
# 用法：
#   Scripts/install-personal-device.sh
#   DEVICE_ID=<你的 iPhone UDID> Scripts/install-personal-device.sh
#
# 注意：
# - 免费个人开发团队的签名通常 7 天后失效；到时重新运行本脚本即可（重新签名安装，不卸载可保留 App 数据）。
# - 若提示没有可用设备：确认 iPhone 已用数据线连接/配对、已解锁、已开启开发者模式，并信任此电脑。
# - 首次安装若手机提示“未受信任的开发者”，到 设置 → 通用 → VPN 与设备管理 中信任你的开发者证书。
# - 本脚本不改动工程的团队/正式 CloudKit 配置：通过命令行覆盖个人版 entitlements 与 LEDGER_LOCAL_ONLY 编译条件。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

BUNDLE_ID="com.rickmiao.Ledger"
DEVICE_ID="${DEVICE_ID:-}"

if [ -z "$DEVICE_ID" ]; then
  LINE="$(xcrun devicectl list devices 2>/dev/null | grep -E 'iPhone.*physical' | grep -E 'paired|available' | head -1 || true)"
  DEVICE_ID="$(printf '%s\n' "$LINE" | grep -oE '[0-9A-F]{8}-[0-9A-F]{16}' | head -1 || true)"
fi

if [ -z "$DEVICE_ID" ]; then
  echo "找不到已配对的物理 iPhone。请确认手机已连接并解锁，或设置 DEVICE_ID=<UDID> 后重试。" >&2
  exit 1
fi

echo "目标 iPhone UDID：$DEVICE_ID"
echo "Bundle ID：${BUNDLE_ID}（个人版：仅本机存储，不含 iCloud）"

DERIVED="$ROOT/.build/ios-device/DerivedData"
LOG_DIR="$ROOT/.build/ios/logs"
mkdir -p "$LOG_DIR"
LOG="$LOG_DIR/personal-device-build.log"

set +e
xcodebuild \
  -project Ledger.xcodeproj \
  -scheme Ledger \
  -destination "platform=iOS,id=$DEVICE_ID" \
  -derivedDataPath "$DERIVED" \
  -IDEPackageSupportDisableManifestSandbox=YES \
  -IDEPackageSupportDisablePluginExecutionSandbox=YES \
  OTHER_SWIFT_FLAGS='-disable-sandbox -DLEDGER_LOCAL_ONLY' \
  CODE_SIGN_ENTITLEMENTS='Ledger/Resources/LedgerPersonal.entitlements' \
  -allowProvisioningUpdates \
  -allowProvisioningDeviceRegistration \
  build > "$LOG" 2>&1
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  echo "构建失败（exit=${rc}）。完整日志：$LOG"
  grep -E 'error:|BUILD FAILED' "$LOG" | tail -20 || true
  echo "常见原因：Xcode 未登录 Apple ID（Settings → Accounts）、设备未解锁/未开启开发者模式、Bundle ID 冲突。" >&2
  exit "$rc"
fi

APP="$DERIVED/Build/Products/Debug-iphoneos/Ledger.app"
echo "构建成功：$APP"

if ! xcrun devicectl device install app --device "$DEVICE_ID" "$APP"; then
  echo "安装失败。请确认 iPhone 已解锁并信任此电脑；若提示签名/设备问题，在 Xcode 的 Window → Devices and Simulators 中确认设备已配对。" >&2
  exit 1
fi

xcrun devicectl device process launch --device "$DEVICE_ID" "$BUNDLE_ID" || {
  echo "已安装但启动命令未成功。请解锁手机后手动打开 Ledger；若提示未受信任，到 设置 → 通用 → VPN 与设备管理 信任开发者证书。" >&2
  exit 1
}

echo "已安装并启动。首次使用请在手机上完成欢迎/首次设置。"
echo "个人版数据只保存在这台 iPhone；可在“设置 → 备份与恢复”创建完整 JSON 备份。"
