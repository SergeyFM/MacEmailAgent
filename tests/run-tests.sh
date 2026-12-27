#!/bin/bash
# Runner: boots nothing itself (cases do), executes tests/cases/*.sh in
# order, aggregates into tests/results/results-<ts>.json + latest.md.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RES="$ROOT/tests/results"
mkdir -p "$RES"
TS=$(date -u +%Y%m%d-%H%M%S)
TMP=$(mktemp -d)

for b in clickbin dragbin dblbin axwalk winlist; do
  if [ ! -x "$ROOT/tests/bin/$b" ] || [ "$ROOT/tests/bin/$b.swift" -nt "$ROOT/tests/bin/$b" ]; then
    swiftc -O "$ROOT/tests/bin/$b.swift" -o "$ROOT/tests/bin/$b" || {
      echo "failed to compile $b"; exit 1; }
  fi
done

: > "$TMP/lines.tsv"
TOTAL_OK=0
TOTAL_FAIL=0
for c in "$ROOT"/tests/cases/*.sh; do
  [ -e "$c" ] || continue
  name=$(basename "$c" .sh)
  CASE_OUT="$TMP/$name.out"
  export CASE_OUT
  bash "$c" >"$TMP/$name.log" 2>&1
  rc=$?
  if [ ! -s "$CASE_OUT" ] || { [ "$rc" -ne 0 ] && ! grep -q '|FAIL|' "$CASE_OUT"; }; then
    echo "case execution|FAIL|exit $rc, see $TMP/$name.log" >> "$CASE_OUT"
  fi
  while IFS='|' read -r nm st det; do
    [ -n "$nm" ] || continue
    printf '%s\t%s\t%s\t%s\n' "$name" "$nm" "$st" "$det" >> "$TMP/lines.tsv"
    if [ "$st" = OK ]; then TOTAL_OK=$((TOTAL_OK + 1)); else TOTAL_FAIL=$((TOTAL_FAIL + 1)); fi
  done < "$CASE_OUT"
  po=$(grep -c '|OK|' "$CASE_OUT" 2>/dev/null); po=${po:-0}
  pf=$(grep -c '|FAIL|' "$CASE_OUT" 2>/dev/null); pf=${pf:-0}
  printf '%-28s %2d ok  %2d fail\n' "$name" "$po" "$pf"
done

python3 - "$TMP/lines.tsv" "$RES/results-$TS.json" "$RES/latest.md" "$TS" "$TOTAL_OK" "$TOTAL_FAIL" <<'EOF'
import json, sys
lines, jpath, mpath, ts, tok, tfail = sys.argv[1:7]
cases = []
for ln in open(lines):
    ln = ln.rstrip("\n")
    if not ln:
        continue
    case, name, st, det = ln.split("\t", 3)
    cases.append({"case": case, "check": name, "status": st, "detail": det})
seen, order = set(), []
for c in cases:
    if c["case"] not in seen:
        seen.add(c["case"])
        order.append(c["case"])
grouped = [{"case": c, "checks": [x for x in cases if x["case"] == c]} for c in order]
doc = {"started_utc": ts, "passed": int(tok), "failed": int(tfail),
       "cases": grouped}
json.dump(doc, open(jpath, "w"), indent=1, ensure_ascii=False)
out = ["# Test results — %s UTC" % ts, "",
       "**%d passed, %d failed** across %d cases." % (int(tok), int(tfail), len(order)), "",
       "| Case | Check | Status | Detail |", "|---|---|---|---|"]
for c in cases:
    out.append("| %s | %s | %s | %s |" % (c["case"], c["check"], c["status"], c["detail"]))
open(mpath, "w").write("\n".join(out) + "\n")
EOF

echo "--- $TOTAL_OK passed, $TOTAL_FAIL failed"
echo "results: $RES/results-$TS.json"
echo "summary: $RES/latest.md"
[ "$TOTAL_FAIL" -eq 0 ]