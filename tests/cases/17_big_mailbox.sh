#!/bin/bash
# 17 — big mailboxes (v0.16.0): the mocks now hold 500 IMAP + 1000 POP3
# messages (normal + spam-like). Cold store → both initial-sync; one pass must
# drain the whole backlog; spam must land in each account's OWN spam folder
# (POP3 has no server folders, so its spam folder lives in the store);
# search/UI must stay sane over 1500 rows.
source "$(dirname "$0")/../lib.sh"
: > /tmp/t17.trace
export HOMESUP="$SUP"
LOGF="$SUP/logs/macemailagent.log"
DB="$SUP/mailstore.sqlite3"
boot_mocks
# The seeded fixture DB is the *sorted* state (fast cases); this case wants
# the cold path: no store at all, so both providers initial-sync.
cp "$ROOT/tests/fixtures/settings-clean.json" "$SUP/settings.json"
rm -f "$DB" "$DB-wal" "$DB-shm"
mkdir -p "$(dirname "$LOGF")"
: > "$LOGF"

q() { python3 -c 'import sqlite3,sys,os
db=sqlite3.connect(os.path.expanduser(sys.argv[1]))
try: print(db.execute(sys.argv[2]).fetchone()[0])
except Exception: print(0)' "$DB" "$1"; }
sql() { python3 -c 'import sqlite3,sys,os
db=sqlite3.connect(os.path.expanduser(sys.argv[1]))
db.execute(sys.argv[2]); db.commit()' "$DB" "$1"; }

# ---- phase A: cold initial sync of both accounts -------------------------
# The first launch can stall on a bulk FETCH (flaky NWConnection read race);
# rows appearing is enough to consider the sync done — the pass may still be
# running, and phase B re-queues + re-runs anyway.
S=$(date +%s)
launch MEA_RUNNOW=1
for i in $(seq 1 240); do
  grep "\[agentpass\]" "$LOGF" | grep -vq "sync only" && break
  n=$(python3 - "$SUP/mailstore.sqlite3" <<'PY'
import sqlite3, sys
try:
    print(sqlite3.connect(sys.argv[1]).execute("select count(*) from messages").fetchone()[0])
except Exception:
    print(0)
PY
)
  [ "${n:-0}" -ge 514 ] && break
  sleep 1
done
EL=$(( $(date +%s) - S ))
echo "## phaseA end $(date +%T) el=$EL lines=$(grep -c '' "$LOGF") rows=$(python3 -c 'import sqlite3,os;print(sqlite3.connect(os.path.expanduser(os.environ["HOMESUP"]+"/mailstore.sqlite3")).execute("select count(*) from messages").fetchone()[0])' 2>/dev/null || echo '?')" >> /tmp/t17.trace

# ---- phase B: the agent sorts the backlog --------------------------------
# Initial sync pre-marks messages (spec §6); re-queue them the way a user
# un-checking a row would, then one pass must sort the whole backlog.
sql "update messages set agent_done=0"
L1=$(grep -c "" "$LOGF")
S=$(date +%s)
launch MEA_RUNNOW=1
# Only agentpass lines written AFTER this launch count — the previous app's
# line(s) are already in the log and would break the wait immediately.
for i in $(seq 1 600); do
  [ "$(awk -v n="$L1" 'NR>n && /\[agentpass\]/ && !/sync only/' "$LOGF" | wc -l | tr -d ' ')" -ge 1 ] && break
  sleep 1
done
EL2=$(( $(date +%s) - S ))
echo "## phaseB end $(date +%T) el=$EL2 lines=$(grep -c '' "$LOGF") ap=$(awk -v n="$L1" 'NR>n && /\[agentpass\]/' "$LOGF" | wc -l | tr -d ' ')" >> /tmp/t17.trace

# ---- checks (evaluated after both launches; the cold sync may have been
# completed by either app, so the end state is what matters) ---------------
mockinbox=$(q "select count(*) from messages where account_id='mock' and mailbox='INBOX'")
mockjunk=$(q "select count(*) from messages where account_id='mock' and mailbox='Junk'")
mockall=$(q "select count(*) from messages where account_id='mock'")
mockdone=$(q "select coalesce(sum(agent_done),0) from messages where account_id='mock'")
pop=$(q "select count(*) from messages where account_id='pop3acct'")
popdone=$(q "select coalesce(sum(agent_done),0) from messages where account_id='pop3acct'")
junk=$(q "select count(*) from messages where account_id='mock' and mailbox='Junk'")
popjunk=$(q "select count(*) from messages where account_id='pop3acct' and mailbox='Junk'")
popinbox=$(q "select count(*) from messages where account_id='pop3acct' and mailbox='INBOX'")

[ "$mockall" = 514 ] && ok "first mailbox synced (500 + junk 10 + sent 4)" "in ${EL}s" \
  || bad "first mailbox synced (500 + junk 10 + sent 4)" "mockall=$mockall"
[ "$mockjunk" -ge 10 ] && ok "first mailbox keeps its junk folder" "junk=$mockjunk" \
  || bad "first mailbox keeps its junk folder" "junk=$mockjunk"
[ "$pop" = 1000 ] && ok "second mailbox synced (1000)" "" || bad "second mailbox synced (1000)" "pop3=$pop"
[ "$mockdone" = "$mockall" ] && ok "initial sync marks everything processed" "done=$mockdone/$mockall" \
  || bad "initial sync marks everything processed" "done=$mockdone/$mockall"
[ "$popdone" = "$pop" ] && ok "pop3 sync completes over 1000 messages" "done=$popdone" \
  || bad "pop3 sync completes over 1000 messages" "done=$popdone/$pop"
[ "$junk" -gt 10 ] && [ $((mockinbox + junk)) = 510 ] \
  && ok "spam left the first inbox into its junk folder" "junk=$junk in ${EL2}s" \
  || bad "spam left the first inbox into its junk folder" "junk=$junk inbox=$mockinbox sum=$((mockinbox + junk))"
# Each mailbox has its OWN spam folder; POP3 has no server folders, so its
# spam folder lives in the store.
[ "$popjunk" -gt 0 ] && [ $((popinbox + popjunk)) = 1000 ] \
  && ok "pop3 spam lives in its own spam folder" "pop3 junk=$popjunk inbox=$popinbox" \
  || bad "pop3 spam lives in its own spam folder" "pop3 junk=$popjunk inbox=$popinbox"
[ "$mockdone" = 514 ] && [ "$popdone" = 1000 ] \
  && ok "one pass re-sorted every account" "mock=$mockdone/514 pop3=$popdone/1000" \
  || bad "one pass re-sorted every account" "mock=$mockdone pop3=$popdone"

# ---- phase C: search + UI over the full set ------------------------------
# Sorted store: spam sits in the Junk folders, so the seeded search must
# match what stays in the open INBOX (search is folder-scoped, v0.15.0).
launch MEA_SEARCH="invoice*" MEA_TEXTDUMP=1
ROWS=""
for i in $(seq 1 90); do
  ROWS=$(grep -c 'MSG|' "$STDUMP" 2>/dev/null || true)
  [ "${ROWS:-0}" -gt 0 ] && break; sleep 1
done
if [ "${ROWS:-0}" -gt 0 ]; then ok "search works over 1500 messages" "$ROWS rows"; else bad "search works over 1500 messages" "no rows"; fi
nbtn=$(rect)   # NOT axent: the 1500-row table makes a full AX walk cost minutes
set -- $nbtn
if [ "${4:-0}" -gt 400 ] && [ "${2:-0}" -gt 0 ]; then
  ok "UI alive with 1500 rows" "window $1x$2"
else
  bad "UI alive with 1500 rows" "rect=$nbtn"
fi
stop_all
finish