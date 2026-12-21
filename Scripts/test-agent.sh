#!/usr/bin/env bash
# 并行开发时给每个 teammate 独立 SwiftPM scratch/cache，避免抢 .build 写锁。
# 用法：Scripts/test-agent.sh <agent-name> [额外的 swift test 参数...]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AGENT="${1:?usage: Scripts/test-agent.sh <agent-name> [swift test args...]}"
shift
cd "$ROOT"

BASE="$ROOT/.build/agents/$AGENT"
mkdir -p "$BASE/ModuleCache" "$BASE/swiftpm-cache" "$BASE/swiftpm-config" "$BASE/swiftpm-security" "$BASE/logs"
export SWIFTPM_MODULECACHE_OVERRIDE="$BASE/ModuleCache"
export CLANG_MODULE_CACHE_PATH="$BASE/ModuleCache"

LOG="$BASE/logs/swift-test.log"
set +e
swift test \
  --disable-sandbox \
  --scratch-path "$BASE/scratch" \
  --cache-path "$BASE/swiftpm-cache" \
  --config-path "$BASE/swiftpm-config" \
  --security-path "$BASE/swiftpm-security" \
  "$@" 2>&1 | tee "$LOG"
rc=${PIPESTATUS[0]}
set -e
echo "swift test exit=$rc; log=$LOG"
exit "$rc"
