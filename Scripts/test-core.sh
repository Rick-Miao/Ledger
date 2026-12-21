#!/usr/bin/env bash
# 运行 LedgerCore 的 Swift Package 测试（macOS 宿主，不启动模拟器）。
#
# 用法：Scripts/test-core.sh [额外的 swift test 参数...]
#
# 说明：DSH / 受限沙箱里 SwiftPM 默认会把缓存写到 ~/Library 并嵌套调用 sandbox-exec，
# 两者都会被外层沙箱拒绝。本脚本把缓存重定向到 workspace 内并加 --disable-sandbox；
# 在本机普通终端（非受限沙箱）里也可以直接执行 `swift test`。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

export SWIFTPM_MODULECACHE_OVERRIDE="$ROOT/.build/ModuleCache"
export CLANG_MODULE_CACHE_PATH="$ROOT/.build/ModuleCache"

mkdir -p \
  "$ROOT/.build/ModuleCache" \
  "$ROOT/.build/swiftpm-cache" \
  "$ROOT/.build/swiftpm-config" \
  "$ROOT/.build/swiftpm-security" \
  "$ROOT/.build/logs"

LOG="$ROOT/.build/logs/swift-test.log"
set +e
swift test \
  --disable-sandbox \
  --cache-path "$ROOT/.build/swiftpm-cache" \
  --config-path "$ROOT/.build/swiftpm-config" \
  --security-path "$ROOT/.build/swiftpm-security" \
  "$@" 2>&1 | tee "$LOG"
rc=${PIPESTATUS[0]}
set -e

echo "swift test exit=$rc; log=$LOG"
exit "$rc"
