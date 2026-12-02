#!/usr/bin/env bash
# Per-target line coverage from the last `swift test --enable-code-coverage` run.
# Fails if any target is below its threshold.
set -euo pipefail
cd "$(dirname "$0")/.."

BIN_DIR="$(swift build --show-bin-path)"
PROFDATA="$BIN_DIR/codecov/default.profdata"
# Older SwiftPM builds one <Package>PackageTests.xctest; newer builds one bundle per test target.
OBJECTS=()
while IFS= read -r bundle; do
  bin="$bundle/Contents/MacOS/$(basename "$bundle" .xctest)"
  [[ -f "$bin" ]] && OBJECTS+=("$bin")
done < <(find "$BIN_DIR" -maxdepth 1 -name '*.xctest' | sort)

[[ -f "$PROFDATA" ]] || { echo "No profdata at $PROFDATA. Run: swift test --enable-code-coverage" >&2; exit 1; }
[[ ${#OBJECTS[@]} -gt 0 ]] || { echo "No test binaries in $BIN_DIR" >&2; exit 1; }
OBJECT_ARGS=("${OBJECTS[0]}")
for obj in "${OBJECTS[@]:1}"; do OBJECT_ARGS+=(-object "$obj"); done

# target:minimum-percent (0 = report only)
THRESHOLDS=(
  "GCAdapterCore:95"
  "GCOutputs:90"
  "GCAdapterHID:0"
  "BridgeEngine:0"
  "AppCore:0"
)

status=0
printf "%-16s %8s %8s %8s\n" "Target" "Lines" "Missed" "Cover"
for entry in "${THRESHOLDS[@]}"; do
  target="${entry%%:*}"
  min="${entry##*:}"
  # TOTAL row of llvm-cov report: ... Lines(8) MissedLines(9) Cover(10) ...
  read -r lines missed <<<"$(xcrun llvm-cov report "${OBJECT_ARGS[@]}" -instr-profile "$PROFDATA" \
    "Sources/$target" 2>/dev/null | awk '/^TOTAL/ {print $8, $9}')"
  lines="${lines:-0}"
  missed="${missed:-0}"
  if [[ "$lines" -eq 0 ]]; then
    pct="100.00"
  else
    pct="$(awk -v l="$lines" -v m="$missed" 'BEGIN {printf "%.2f", (l - m) * 100 / l}')"
  fi
  verdict=""
  if [[ "$min" -gt 0 ]] && awk -v p="$pct" -v m="$min" 'BEGIN {exit !(p < m)}'; then
    verdict="  FAIL (< ${min}%)"
    status=1
  elif [[ "$min" -gt 0 ]]; then
    verdict="  ok (>= ${min}%)"
  fi
  printf "%-16s %8s %8s %7s%%%s\n" "$target" "$lines" "$missed" "$pct" "$verdict"
done
exit $status
