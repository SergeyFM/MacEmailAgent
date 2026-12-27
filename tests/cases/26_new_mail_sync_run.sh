#!/bin/bash
# 26 — real user flow (v0.25.7): new mail arrives, the user Syncs, then
# Runs. Sync (⌘⇧R) receives the mail but must NOT start the agent —
# "receive emails should not start agent, run agent should" (user
# correction, 2026-12-24). Run (⌘R) is what processes what was received:
# the promo lands in Junk, the plain mail stays, both get marked done.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
# The app log is not truncated at launch (case 16 truncates itself) — do it
# here, BEFORE the launch, so the pass counts below are this run's.
mkdir -p "$SUP/logs"
: > "$SUP/logs/macemailagent.log"
launch MEA_TEXTDUMP=1
sleep 2
# No pass has run yet: there is no launch pass (v0.25.0) and the fixture
# settings keep the timer off (autoRun=false).
P0=$(tcount "agent pass started")
# New mail arrives on the server side (the mock persists it; the app only
# learns about it on the next sync — exactly the real user situation).
UA=$(mock_append INBOX "Weekly promo: 50% discount today" "deals@promo-box.example" "50% discount on everything, today only.")
UB=$(mock_append INBOX "Quarterly budget review" "finance@corp.example" "Please review the budget notes before Friday.")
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
  SAVED=$(dbq "SELECT count(*) FROM messages WHERE account_id='mock' AND uid IN ($UA,$UB) AND mailbox='INBOX'")
  [ "${SAVED:-0}" -ge 2 ] && break
done
if [ "${SAVED:-0}" -ge 2 ]; then
  ok "Sync: both new messages received" "uid $UA + $UB in the store"
else
  bad "Sync: both new messages received" "stored count=$SAVED (want 2)"
fi
# …and the agent stays asleep — the Sync started no pass.
P1=$(tcount "agent pass started")
if [ "${P1:-0}" -le "${P0:-0}" ]; then
  ok "Sync did not start the agent" "pass count $P0 → $P1"
else
  bad "Sync did not start the agent" "pass count $P0 → $P1"
fi
# Run: the agent processes exactly what was received.
if click_toolbtn "Run agent now"; then
  ok "Run button clicked" ""
else
  bad "Run button clicked" "AXButton 'Run agent now' not found"
fi
MA=""; MB2=""; DA=""; DB2=""
for _ in 1 2 3 4 5 6 7 8 9 10 12; do
  sleep 1
  MA=$(dbq "SELECT mailbox FROM messages WHERE account_id='mock' AND uid=$UA")
  MB2=$(dbq "SELECT mailbox FROM messages WHERE account_id='mock' AND uid=$UB")
  DA=$(dbq "SELECT agent_done FROM messages WHERE account_id='mock' AND uid=$UA")
  DB2=$(dbq "SELECT agent_done FROM messages WHERE account_id='mock' AND uid=$UB")
  [ "$DA" = "1" ] && [ "$DB2" = "1" ] && break
done
if [ "$DB2" = "1" ] && [ "$MB2" = "INBOX" ]; then
  ok "Run: plain mail processed, stays in INBOX" "uid $UB done, mailbox=$MB2"
else
  bad "Run: plain mail processed, stays in INBOX" "uid $UB done=$DB2 mailbox=$MB2"
fi
if [ "$DA" = "1" ] && [ "$MA" = "Junk" ]; then
  ok "Run: promo filed into Junk" "uid $UA → $MA, done=$DA"
else
  bad "Run: promo filed into Junk" "uid $UA mailbox=$MA done=$DA"
fi
stop_all
finish
