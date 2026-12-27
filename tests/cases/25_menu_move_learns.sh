#!/bin/bash
# 25 — right-click "Move to spam" starts the learning/processing at once
# (v0.25.6): the agent's previous status on the row is dropped, the lesson
# is recorded, and the agent is woken — the run button spins while the pass
# works and the log names the wake source. The pass then re-processes the
# row (the user-move note keeps the decision final) and marks it done again.
# Mock account — the live equivalent is case 22.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
launch MEA_TEXTDUMP=1
read -r X Y W H <<< "$(rect)"
CX=$((X + 300))
CY=$((Y + 140))
R0=$(dumpid 0)
if [ -z "$R0" ]; then
  bad "menu move: row visible" "text dump empty"
  stop_all
  finish
fi
D0=$((16#$R0))
click "$CX" "$CY" right
sleep 0.8
APP_PID="$APP"
MENULINE=$("$ROOT/tests/bin/winlist" "$APP_PID" | grep "layer=101" | head -1)
if [ -z "$MENULINE" ]; then
  bad "menu move: context menu opens" "no menu window after right-click"
  stop_all
  finish
fi
MX=$(echo "$MENULINE" | sed -E 's/.*x=([0-9]+).*/\1/')
MY=$(echo "$MENULINE" | sed -E 's/.*y=([0-9]+).*/\1/')
click $((MX + 80)) $((MY + 12))   # first item: Move to spam (learn)
MB=""
for _ in 1 2 3 4 5 6 8; do
  sleep 1
  MB=$(dbq "SELECT mailbox FROM messages WHERE account_id='mock' AND short_id = $D0")
  [ "$MB" = "Junk" ] && break
done
if [ "$MB" = "Junk" ]; then
  ok "menu move: filed into Junk" "short_id $R0 → $MB"
else
  bad "menu move: filed into Junk" "short_id $R0 mailbox='$MB'"
fi
# The startup sync re-sorts the list by the server's dates, so the row
# under the right-click is NOT necessarily the pre-launch store top row.
# The uid comes from the short_id of the row that actually moved — exact,
# no ordering assumption.
U0=$(dbq "SELECT uid FROM messages WHERE account_id='mock' AND short_id=$D0")
# The lesson: a user-move note and a spam example for the row.
NOTE=$(dbq "SELECT count(*) FROM notes WHERE account_id='mock' AND uid=$U0 AND kind='user-move'")
EX=$(dbq "SELECT count(*) FROM examples WHERE account_id='mock' AND uid=$U0 AND kind='spam'")
if [ "${NOTE:-0}" -ge 1 ] && [ "${EX:-0}" -ge 1 ]; then
  ok "menu move: lesson recorded" "user-move note=$NOTE spam example=$EX"
else
  bad "menu move: lesson recorded" "note=$NOTE example=$EX"
fi
# The move must wake the agent (processing visible: run button spins while
# the pass runs; the log names the wake source). The app log is truncated
# at every launch, so the whole file belongs to this run.
if grep -q "agent wake: user move" "$SUP/logs/macemailagent.log" 2>/dev/null; then
  ok "menu move: agent woken, processing started" ""
else
  bad "menu move: agent woken, processing started" "no 'agent wake: user move' in log"
fi
# The woken pass re-processes the row and marks it done again (the
# user-move note keeps it in Junk — the decision is final).
DONE=""
for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
  sleep 1
  DONE=$(dbq "SELECT agent_done FROM messages WHERE account_id='mock' AND uid=$U0")
  MB2=$(dbq "SELECT mailbox FROM messages WHERE account_id='mock' AND uid=$U0")
  [ "$DONE" = "1" ] && [ "$MB2" = "Junk" ] && break
done
if [ "$DONE" = "1" ] && [ "$MB2" = "Junk" ]; then
  ok "menu move: re-processed, decision final" "agent_done=1, still in Junk"
else
  bad "menu move: re-processed, decision final" "agent_done=$DONE mailbox=$MB2"
fi
stop_all
finish
