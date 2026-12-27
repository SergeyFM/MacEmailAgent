#!/bin/bash
# 24 — multi-select drag to spam (v0.25.6): selecting two rows and dragging
# them onto the Junk row files BOTH. A synthetic HID drag never emits
# mouseDragged, so MEA_DND_TEST=2 drives the same drag payload (one
# pasteboard item, one line per selected row) through the same drop
# handlers the real session uses. The startup sync refreshes the store
# dates and re-sorts the list, so rows 0..1 at the hook's fire time are
# NOT necessarily the pre-launch store top rows — the hook names the uids
# it actually dragged in stderr ("DND-TEST payload … uids=") and the case
# reads its assertion uids from there.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
launch MEA_TEXTDUMP=1 MEA_DBG_DND=1 MEA_DND_TEST=2
# The self-test fires ~2 s after launch (after the startup sync settled
# the list order). Wait for its payload line — it is the ground truth of
# which rows were dragged.
UIDLINE=""
for _ in 1 2 3 4 5 6 8; do
  UIDLINE=$(grep '^DND-TEST payload' "$STDUMP" 2>/dev/null | tail -1)
  [ -n "$UIDLINE" ] && break
  sleep 1
done
UIDS=$(echo "$UIDLINE" | sed -E 's/.*uids=([0-9,]+).*/\1/')
IFS=',' read -r U0 U1 <<< "$UIDS"
if [ -z "$U0" ] || [ -z "$U1" ]; then
  bad "multi-drag: self-test dragged two rows" "no uids in '$(grep '^DND-TEST' "$STDUMP" 2>/dev/null | tr '\n' ' ')"
  stop_all
  finish
fi
# Poll for both moves to land (server COPY + store update).
MB0=""; MB1=""
for _ in 1 2 3 4 5 6 7 8; do
  sleep 1
  MB0=$(dbq "SELECT mailbox FROM messages WHERE account_id='mock' AND uid=$U0")
  MB1=$(dbq "SELECT mailbox FROM messages WHERE account_id='mock' AND uid=$U1")
  [ "$MB0" = "Junk" ] && [ "$MB1" = "Junk" ] && break
done
if [ "$MB0" = "Junk" ] && [ "$MB1" = "Junk" ]; then
  ok "multi-drag: both rows filed into Junk" "uid $U0 + $U1 → $MB0/$MB1"
else
  bad "multi-drag: both rows filed into Junk" "uid $U0 mailbox='$MB0', uid $U1 mailbox='$MB1'"
fi
# A drag onto a folder is a teaching gesture for every dragged row.
N1=$(dbq "SELECT count(*) FROM notes WHERE account_id='mock' AND uid=$U0 AND kind='user-move'")
N2=$(dbq "SELECT count(*) FROM notes WHERE account_id='mock' AND uid=$U1 AND kind='user-move'")
if [ "${N1:-0}" -ge 1 ] && [ "${N2:-0}" -ge 1 ]; then
  ok "multi-drag: learning recorded for both" "user-move notes $N1/$N2"
else
  bad "multi-drag: learning recorded for both" "user-move notes $N1/$N2"
fi
# The drag must start processing at once — the agent is woken (the run
# button spins while the pass runs; the log names the wake source). The
# app log is truncated at every launch, so the whole file is this run's.
if grep -q "agent wake: user move" "$SUP/logs/macemailagent.log" 2>/dev/null; then
  ok "multi-drag: agent woken by the move" ""
else
  bad "multi-drag: agent woken by the move" "no 'agent wake: user move' in log"
fi
# The woken pass re-processes both rows (the user-move notes keep the
# decisions final) and marks them done again — without moving them back.
DONE=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
  sleep 1
  DONE=$(dbq "SELECT count(*) FROM messages WHERE account_id='mock' AND uid IN ($U0,$U1) AND agent_done=1 AND mailbox='Junk'")
  [ "${DONE:-0}" -ge 2 ] && break
done
if [ "${DONE:-0}" -ge 2 ]; then
  ok "multi-drag: re-processed, decision final" "agent_done=1 in Junk on both rows"
else
  bad "multi-drag: re-processed, decision final" "done+Junk count=$DONE (want 2)"
fi
stop_all
finish
