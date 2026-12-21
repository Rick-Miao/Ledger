#!/usr/bin/env bash
# 构建 Ledger 的 iOS Simulator 通用目标（不启动模拟器、不签名）。
#
# 用法：Scripts/build-simulator.sh [build|build-for-testing|clean|analyze] [额外 xcodebuild 参数...]
# 默认 action 为 build。日志写入 .build/logs/xcodebuild-simulator-<action>.log。
#
# 说明：当前 DSH 沙箱会拒绝 SwiftPM 的 manifest 沙箱嵌套和 ~/Library 缓存写入，
# 因此本脚本把 HOME 缓存与 SwiftPM 模块缓存重定向到 workspace，并传入 Xcode 的非公开
# 开关关闭 manifest/plugin 的嵌套沙箱。项目本身已为 Swift 编译加上
# OTHER_SWIFT_FLAGS = -disable-sandbox（否则 #Preview 等宏的插件服务无法启动）。
# 在普通 Mac 终端 / Xcode GUI 里不需要这些 workaround，可直接用 xcodebuild / Xcode 构建。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

ACTION="${1:-build}"
case "$ACTION" in
  build|build-for-testing|clean|analyze) ;;
  *)
    echo "不支持的 action: $ACTION（可用 build | build-for-testing | clean | analyze）" >&2
    exit 2
    ;;
esac
shift || true

export CFFIXED_USER_HOME="$ROOT/.build/xcode-home"
export SWIFTPM_MODULECACHE_OVERRIDE="$ROOT/.build/ModuleCache"
export CLANG_MODULE_CACHE_PATH="$ROOT/.build/ModuleCache"

mkdir -p \
  "$CFFIXED_USER_HOME/Library/Caches" \
  "$ROOT/.build/ModuleCache" \
  "$ROOT/.build/logs"

LOG="$ROOT/.build/logs/xcodebuild-simulator-${ACTION}.log"

set +e
xcodebuild \
  -project Ledger.xcodeproj \
  -scheme Ledger \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$ROOT/.build/DerivedData" \
  -IDEPackageSupportDisableManifestSandbox=YES \
  -IDEPackageSupportDisablePluginExecutionSandbox=YES \
  CODE_SIGNING_ALLOWED=NO \
  OTHER_SWIFT_FLAGS=-disable-sandbox \
  "$@" \
  "$ACTION" > "$LOG" 2>&1
rc=$?
set -e

echo "xcodebuild exit=$rc; log=$LOG"
grep -E 'error:|warning:|\*\* (BUILD|TEST|ANALYZE|CLEAN) (SUCCEEDED|FAILED)' "$LOG" \
  | grep -v 'Metadata extraction skipped' | tail -20 || true
exit "$rc"
