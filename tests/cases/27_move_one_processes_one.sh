#!/bin/bash
# 27 — real user flow (v0.25.7): "I moved ONE mail to spam and suddenly ALL
# new emails were marked as done — what the heck?" A user move wakes the
# agent for THAT message only (the single-move pass): it is (re)processed
# and stays in Junk, while the other pending new mail is left untouched
# (agent_done=0, still in INBOX) until the user actually Runs.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
# The app log is not truncated at launch (case 16 truncates itself) — do it
# here, BEFORE the launch, so the pass counts below are this run's.
mkdir -p "$SUP/logs"
: > "$SUP/logs/macemailagent.log"
launch MEA_RUNNOW=1 MEA_TEXTDUMP=1
# The launch pass (MEA_RUNNOW) drains the fixture backlog first, so the
# case starts from a clean slate: nothing pending in any INBOX.
for _ in 1 2 3 4 5 6 8; do
  sleep 1
  grep -q "agent pass finished" "$SUP/logs/macemailagent.log" 2>/dev/null && break
done
PEND=$(dbq "SELECT count(*) FROM messages WHERE agent_done=0 AND mailbox='INBOX'")
if [ "${PEND:-1}" -eq 0 ]; then
  ok "clean slate after the launch pass" "0 pending INBOX rows"
else
  bad "clean slate after the launch pass" "pending=$PEND"
fi
# Two new messages arrive; Sync receives them (and starts no agent).
UA=$(mock_append INBOX "Monthly newsletter: top deals" "news@deals-daily.example" "This month's top deals, inside.")
UB=$(mock_append INBOX "Project kickoff notes" "pm@corp.example" "Kickoff notes for the Q1 project are attached.")
if [ -z "$UA" ] || [ -z "$UB" ]; then
  bad "new mail: APPEND to mock" "uidA='$UA' uidB='$UB'"
  stop_all
  finish
fi
if click_toolbtn "Sync"; then
  ok "Sync button clicked" ""
else
  bad "Sync button clicked" "AXButton 'Sync' not found"
fi
SAVED=""
for _ in 1 2 3 4 5 6 7 8; do
  sleep 1
  SAVED=$(dbq "SELECT count(*) FROM messages WHERE account_id='mock' AND uid IN ($UA,$UB) AND agent_done=0 AND mailbox='INBOX'")
  [ "${SAVED:-0}" -ge 2 ] && break
done
if [ "${SAVED:-0}" -ge 2 ]; then
  ok "Sync: both new messages pending" "uid $UA + $UB, agent_done=0"
else
  bad "Sync: both new messages pending" "pending count=$SAVED (want 2)"
fi
PASS_BEFORE=$(tcount "agent pass started")
# Move the PLAIN one (B) to spam — right-click, first menu item.
APP_PID="$APP"
read -r SX SY <<< "$(wait_axtext AXStaticText 'Project kickoff notes' 8)"
if [ "$SX" = "none" ] || [ -z "$SX" ]; then
  bad "move: pending row located" "no AXStaticText 'Project kickoff notes' in the table"
  stop_all
  finish
fi
click "$SX" "$SY" right
sleep 0.8
APP_PID="$APP"
MENULINE=$("$ROOT/tests/bin/winlist" "$APP_PID" | grep "layer=101" | head -1)
if [ -z "$MENULINE" ]; then
  bad "move: context menu opened" "no layer=101 window in winlist"
  stop_all
  finish
fi
MX=$(echo "$MENULINE" | sed -E 's/.*x=([0-9]+).*/\1/')
MY=$(echo "$MENULINE" | sed -E 's/.*y=([0-9]+).*/\1/')
click $((MX + 80)) $((MY + 12))   # first item: Move to spam
# The single-move pass must land: B is in Junk and done…
MB=""; DB=""
for _ in 1 2 3 4 5 6 7 8; do
  sleep 1
  MB=$(dbq "SELECT mailbox FROM messages WHERE account_id='mock' AND uid=$UB")
  DB=$(dbq "SELECT agent_done FROM messages WHERE account_id='mock' AND uid=$UB")
  [ "$MB" = "Junk" ] && [ "$DB" = "1" ] && break
done
if [ "$MB" = "Junk" ] && [ "$DB" = "1" ]; then
  ok "moved mail: re-processed, stays in Junk" "uid $UB → $MB, done=$DB"
else
  bad "moved mail: re-processed, stays in Junk" "uid $UB mailbox=$MB done=$DB"
fi
if grep -q "agent pass started (user move: 1 message(s)" "$SUP/logs/macemailagent.log" 2>/dev/null; then
  ok "wake was a single-move pass" "log names the single pass (backlog untouched)"
else
  bad "wake was a single-move pass" "no 'user move: 1 message(s)' pass in the log"
fi
# …and the wake is over (its pass finished)…
for _ in 1 2 3 4 5 6; do
  grep -q "agent pass finished (scoped" "$SUP/logs/macemailagent.log" 2>/dev/null && break
  sleep 1
done
sleep 2   # grace: a full pass would have picked the other row up by now
MA2=$(dbq "SELECT mailbox FROM messages WHERE account_id='mock' AND uid=$UA")
DA2=$(dbq "SELECT agent_done FROM messages WHERE account_id='mock' AND uid=$UA")
if [ "$MA2" = "INBOX" ] && [ "$DA2" = "0" ]; then
  ok "other pending mail: untouched by the move" "uid $UA still INBOX, agent_done=0"
else
  bad "other pending mail: untouched by the move" "uid $UA mailbox=$MA2 done=$DA2 (the move woke the backlog!)"
fi
PASS_AFTER=$(tcount "agent pass started")
if [ "${PASS_AFTER:-0}" -le $(( ${PASS_BEFORE:-0} + 1 )) ]; then
  ok "only one pass ran for the move" "pass count $PASS_BEFORE → $PASS_AFTER"
else
  bad "only one pass ran for the move" "pass count $PASS_BEFORE → $PASS_AFTER"
fi
# Run: the user's explicit action processes what is still pending.
if click_toolbtn "Run agent now"; then
  ok "Run button clicked" ""
else
  bad "Run button clicked" "AXButton 'Run agent now' not found"
fi
MA3=""; DA3=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
  sleep 1
  MA3=$(dbq "SELECT mailbox FROM messages WHERE account_id='mock' AND uid=$UA")
  DA3=$(dbq "SELECT agent_done FROM messages WHERE account_id='mock' AND uid=$UA")
  [ "$DA3" = "1" ] && break
done
if [ "$DA3" = "1" ] && [ "$MA3" = "Junk" ]; then
  ok "Run: the remaining pending mail was processed" "uid $UA → $MA3, done=$DA3"
else
  bad "Run: the remaining pending mail was processed" "uid $UA mailbox=$MA3 done=$DA3"
fi
stop_all
finish
