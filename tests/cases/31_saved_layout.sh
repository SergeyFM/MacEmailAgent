#!/bin/bash
# Restoring folder widths can synchronously call the delegate before messageTable exists.
source "$(dirname "$0")/../lib.sh"
seed
python3 - "$SUP/settings.json" <<'PY'
import json,sys
p=sys.argv[1]
s=json.load(open(p))
s["llm"]["autoRun"]=False
s["uiLayout"].update(columnWidth1=220,columnWidth2=769,tables={
 "folders":{"order":["name","count"],"widths":{"name":150,"count":40}},
 "messages":{"order":["id","agent","flag","date","from","subject"],"widths":{"from":150,"date":130,"agent":26,"flag":24,"id":44,"subject":240}}
})
json.dump(s,open(p,"w"))
PY
for attempt in 1 2 3; do
  "${MEA_APP_BIN:-$ROOT/build/MacEmailAgent.app/Contents/MacOS/MacEmailAgent}" >"$SUP/output" 2>&1 &
  APP=$!
  for _ in {1..20}; do
    sleep 0.3
    if "$ROOT/tests/bin/winlist" "$APP" | grep -q '^WIN layer=0 '; then break; fi
  done
  if kill -0 "$APP" && "$ROOT/tests/bin/winlist" "$APP" | grep -q '^WIN layer=0 '; then
    ok "saved layout launch $attempt" "visible window"
  else bad "saved layout launch $attempt" "no visible main window"; fi
  stop_all
done
finish
