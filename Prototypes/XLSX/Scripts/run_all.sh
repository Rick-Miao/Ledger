#!/usr/bin/env bash
# Repro: compile the pure-Swift prototype, run self-tests, generate the three
# fixture workbooks, then verify them with unzip, xmllint, openpyxl and pandas.
#
#   bash Scripts/run_all.sh
#
# No dependency is installed. The bundled DSH Python (openpyxl 3.1.5, pandas 3.0.1)
# is used by default; override with PYTHON_BIN=... if needed.

set -euo pipefail
cd "$(dirname "$0")/.."

OUT=out
VER="$OUT/verification"
BIN="$OUT/bin/xlsx-tool"
mkdir -p "$VER" "$OUT/bin" "$OUT/.swift-module-cache"

PYTHON_BIN="${PYTHON_BIN:-/Users/xiaobei/.dsh/dsh-runtimes/dsh-primary-runtime/dependencies/python/bin/python3}"
if ! "$PYTHON_BIN" -c 'import openpyxl' >/dev/null 2>&1; then
  PYTHON_BIN="$(command -v python3)"
fi

echo "== 1. environment"
{
  date "+%Y-%m-%dT%H:%M:%S%z"
  sw_vers
  uname -m
  xcodebuild -version 2>&1 || true
  swift --version 2>&1
  unzip -v | head -n 1
  xmllint --version 2>&1 | head -n 1
  "$PYTHON_BIN" -c 'import sys, openpyxl, pandas; print("python", sys.version.split()[0], "| openpyxl", openpyxl.__version__, "| pandas", pandas.__version__)'
  echo "--- GUI app detection ---"
  for app in "/Applications/Numbers.app" "/Applications/Microsoft Excel.app" "/Applications/LibreOffice.app"; do
    if [ -d "$app" ]; then
      echo "FOUND $app"
      [ -f "$app/Contents/Info.plist" ] && /usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist" 2>/dev/null || true
    else
      echo "NOT FOUND $app"
    fi
  done
  mdfind "kMDItemCFBundleIdentifier == 'com.apple.iWork.Numbers' || kMDItemCFBundleIdentifier == 'com.microsoft.Excel'" 2>/dev/null | sort | sed 's/^/mdfind: /' || true
} > "$VER/environment.txt"
cat "$VER/environment.txt"

echo "== 2. compile (Swift 6 language mode, warnings-as-errors, workspace module cache)"
swiftc -O -swift-version 6 -warnings-as-errors -module-cache-path "$OUT/.swift-module-cache" \
  -o "$BIN" \
  Sources/XLSXWriter.swift Sources/LedgerXLSXExporter.swift Sources/SampleFixture.swift Sources/SelfTests.swift Sources/main.swift \
  > "$VER/compile.log" 2>&1
echo "compiled: $BIN (Swift 6 mode, 0 warnings)" | tee -a "$VER/compile.log"

# Also confirm the sources compile in Swift 5 language mode (some Xcode targets stay on it).
swiftc -O -swift-version 5 -warnings-as-errors -module-cache-path "$OUT/.swift-module-cache" \
  -o "$OUT/bin/xlsx-tool-swift5" \
  Sources/XLSXWriter.swift Sources/LedgerXLSXExporter.swift Sources/SampleFixture.swift Sources/SelfTests.swift Sources/main.swift \
  > "$VER/compile-swift5.log" 2>&1
echo "compiled: $OUT/bin/xlsx-tool-swift5 (Swift 5 mode, 0 warnings)" | tee -a "$VER/compile-swift5.log"

echo "== 3. self-test + generate"
"$BIN" --self-test | tee "$VER/selftest.log"
"$BIN" --out "$OUT" | tee "$VER/generate.log"

echo "== 4. unzip -t + zipinfo"
: > "$VER/unzip-test.log"
: > "$VER/zipinfo.txt"
for f in "$OUT/ledger-export-sample.xlsx" "$OUT/edge-cases.xlsx" "$OUT/empty-export.xlsx"; do
  echo "=== $f" >> "$VER/unzip-test.log"
  unzip -t "$f" >> "$VER/unzip-test.log"
  echo "=== $f" >> "$VER/zipinfo.txt"
  zipinfo "$f" >> "$VER/zipinfo.txt"
done
zipinfo -v "$OUT/ledger-export-sample.xlsx" > "$VER/zipinfo-verbose-sample.txt"
echo "unzip -t: $(grep -c 'No errors detected' "$VER/unzip-test.log")/3 archives OK"

echo "== 5. xmllint every XML / rels part"
: > "$VER/xmllint.log"
xm_ok=0
xm_total=0
for f in "$OUT/ledger-export-sample.xlsx" "$OUT/edge-cases.xlsx" "$OUT/empty-export.xlsx"; do
  echo "=== $f" >> "$VER/xmllint.log"
  while IFS= read -r part; do
    case "$part" in
      *.xml|*.rels)
        xm_total=$((xm_total + 1))
        # unzip treats [ ] as wildcard characters in patterns; escape them.
        pattern="$(printf '%s' "$part" | sed 's/\[/\\[/g; s/\]/\\]/g')"
        if unzip -p "$f" "$pattern" | xmllint --noout - 2>> "$VER/xmllint.log"; then
          xm_ok=$((xm_ok + 1))
          echo "OK  $part" >> "$VER/xmllint.log"
        else
          echo "FAIL $part" >> "$VER/xmllint.log"
          exit 1
        fi
        ;;
    esac
  done < <(unzip -Z1 "$f")
done
echo "xmllint: $xm_ok/$xm_total XML parts well-formed"

echo "== 5b. Apple Spotlight Office importer (independent reader; metadata only, not a renderer)"
: > "$VER/spotlight.txt"
for f in "$OUT/ledger-export-sample.xlsx" "$OUT/edge-cases.xlsx" "$OUT/empty-export.xlsx"; do
  echo "=== $f" >> "$VER/spotlight.txt"
  mdimport -t -d1 "$f" >> "$VER/spotlight.txt" 2>&1 || true
done
mdls -name kMDItemContentType -name kMDItemTitle -name kMDItemAuthors -name kMDItemSubject -name kMDItemDescription   "$OUT/ledger-export-sample.xlsx" >> "$VER/spotlight.txt" 2>&1 || true
echo "Spotlight importer: $(grep -c 'with plugIn /System/Library/Spotlight/Office.mdimporter' "$VER/spotlight.txt")/3 files imported by Apple Office.mdimporter"

echo "== 6. openpyxl + pandas verification"
"$PYTHON_BIN" Scripts/verify_xlsx.py | tee "$VER/openpyxl.log"

echo "== 7. hashes and sizes"
shasum -a 256 "$OUT"/*.xlsx > "$VER/sha256.txt"
ls -l "$OUT"/*.xlsx >> "$VER/sha256.txt"
cat "$VER/sha256.txt"

echo "ALL VERIFICATION STEPS PASSED"
