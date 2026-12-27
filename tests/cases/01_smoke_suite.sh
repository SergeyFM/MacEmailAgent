#!/bin/bash
source "$(dirname "$0")/../lib.sh"
if ! bash "$ROOT/tools/run-smoke.sh" >"$SUP/smoke.log" 2>&1; then
  bad "smoke suite" "see $SUP/smoke.log"
  exit 1
fi
path=$(sed -n 's/^--- results.json: //p' "$SUP/smoke.log")
summary=$(python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); print(r["passed"],r["failed"])' "$path")
read -r NP NF <<< "$summary"
if [ "$NF" = "0" ]; then
  ok "smoke suite green" "$NP passed, 0 failed"
else
  bad "smoke suite green" "$NP passed, $NF failed"
fi
stop_all
finish