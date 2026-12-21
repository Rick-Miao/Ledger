#!/usr/bin/env bash
# 并行开发时给每个 teammate 独立 DerivedData，避免抢 Xcode 构建目录。
# 用法：Scripts/build-agent.sh <agent-name> [xcodebuild args/actions...]
# 默认 action: build；始终使用 generic iOS Simulator + 不签名。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AGENT="${1:?usage: Scripts/build-agent.sh <agent-name> [xcodebuild args...]}"
shift
cd "$ROOT"

if [ "$#" -eq 0 ]; then
  set -- build
fi

BASE="$ROOT/.build/agents/$AGENT/xcode"
export CFFIXED_USER_HOME="$ROOT/.build/agents/$AGENT/xcode-home"
export SWIFTPM_MODULECACHE_OVERRIDE="$ROOT/.build/ModuleCache"
export CLANG_MODULE_CACHE_PATH="$ROOT/.build/ModuleCache"
mkdir -p "$CFFIXED_USER_HOME/Library/Caches" "$BASE/logs"

LOG="$BASE/logs/xcodebuild.log"
set +e
xcodebuild \
  -project Ledger.xcodeproj \
  -scheme Ledger \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$BASE/DerivedData" \
  -IDEPackageSupportDisableManifestSandbox=YES \
  -IDEPackageSupportDisablePluginExecutionSandbox=YES \
  CODE_SIGNING_ALLOWED=NO \
  OTHER_SWIFT_FLAGS=-disable-sandbox \
  "$@" > "$LOG" 2>&1
rc=$?
set -e

echo "xcodebuild exit=$rc; log=$LOG"
grep -E 'error:|warning:|\*\* (BUILD|TEST|ANALYZE|CLEAN) (SUCCEEDED|FAILED)' "$LOG" \
  | grep -v 'Metadata extraction skipped' | tail -30 || true
exit "$rc"
