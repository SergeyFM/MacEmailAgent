#!/bin/bash
# 04 — short hex ids: the ID column shows the app-assigned handles, and the
# rendered ids agree with the store for the same rows.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
launch MEA_TEXTDUMP=1
R0=$(dumpid 0)
R1=$(dumpid 1)
if [ -n "$R0" ] && [ -n "$R1" ]; then
  ok "id column rendered" "rows $R0 / $R1"
else
  bad "id column rendered" "dump empty (R0='$R0' R1='$R1')"
fi
# The store must hold those exact rows once each, at the top of the list
# (date desc, uid desc) — the dump and the DB must agree.
TOP=$(python3 -c "
import sqlite3, os
db = sqlite3.connect(os.path.expanduser(os.environ['HOMESUP'] + '/mailstore.sqlite3'))
ids = [str(r[0]) for r in db.execute(\"SELECT short_id FROM messages WHERE account_id='mock' AND mailbox='INBOX' ORDER BY date_epoch DESC, uid DESC LIMIT 2\")]
print(' '.join(ids))" 2>/dev/null)
set -- $TOP
if [ "$1" = "$((16#${R0:-0}))" ] && [ "$2" = "$((16#${R1:-0}))" ]; then
  ok "dump ids match the store order" "$1 / $2"
else
  bad "dump ids match the store order" "dump $R0/$R1 vs store $1/$2"
fi
n=$(dbq "SELECT COUNT(*) FROM messages WHERE short_id = $((16#${R0:-0}))")
if [ "$n" = "1" ]; then
  ok "short_id stored and stable" "short_id $((16#${R0:-0})) present once"
else
  bad "short_id stored and stable" "short_id $((16#${R0:-0})) count=$n"
fi
stop_all
finish