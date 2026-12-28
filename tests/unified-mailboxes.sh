#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
pids=()
cleanup() {
  for pid in "${pids[@]:-}"; do if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; fi; done
  rm -rf "$tmp"
}
trap cleanup EXIT
swiftc -j 6 Sources/Modules/*.swift Sources/UI/*.swift Sources/AppDelegate.swift tests/UnifiedMailboxes.swift -lsqlite3 -o "$tmp/test"
for port in 31941 31942; do
  if nc -z 127.0.0.1 "$port"; then echo "Busy port $port"; exit 1; fi
  export SMOKE_FIXTURE="$tmp/$port.json" SMOKE_IMAP_PORT="$port" SMOKE_IMAP_LOG="$tmp/$port.log"
  python3 - "$SMOKE_FIXTURE" <<'PY'
import json,sys
spam,trash=("Junk","Trash") if sys.argv[1].endswith("31941.json") else ("Indesirables","Corbeille")
boxes=[dict(name=n,messages=[],attributes=a) for n,a in [("INBOX",""),(spam,r"\Junk"),(trash,r"\Trash"),("Receipts","")]]
boxes[0]["messages"]=[dict(uid=i,flags=[],subject=f"Example {i}") for i in [41,42,43]]
json.dump(dict(mailboxes=boxes),open(sys.argv[1],"w"))
PY
  python3 tools/mock_imap.py >"$tmp/server-$port" 2>&1 &
  pids+=("$!")
done
sleep 1
kill -0 "${pids[@]}"
MEA_TEST_ROOT="$tmp" "$tmp/test"
python3 - "$tmp" <<'PY'
import json,sys
for port,spam,trash in [(31941,"Junk","Trash"),(31942,"Indesirables","Corbeille")]:
    boxes=json.load(open(f"{sys.argv[1]}/{port}.json"))["mailboxes"]
    actual={b["name"]:[m["uid"] for m in b["messages"] if "\\Deleted" not in m["flags"]] for b in boxes}
    assert {k:v for k,v in actual.items() if v}=={spam:[41],trash:[42],"Receipts":[43]},actual
    print("PASS server",port,actual)
PY
