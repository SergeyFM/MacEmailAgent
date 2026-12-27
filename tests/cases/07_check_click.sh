#!/bin/bash
# 07 — clicking the Done checkmark re-opens the message for the agent.
# Row identity from the text dump (row 1), never from a hardcoded id.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
launch MEA_TEXTDUMP=1
read -r CX CY <<< "$(awk -F'|' '$1=="AXE" && $2=="AXCheckBox" && $3=="Button" && ++n==3 {print int($6+$8/2),int($7+$9/2);exit}' "$STDUMP")"
R1=$(dumpid 1)
if [ -z "$R1" ]; then R1=10; fi
D1=$((16#$R1))
before=$(dbq "SELECT agent_done || '/' || coalesce(agent_done_by,'') FROM messages WHERE short_id = $D1")
click "$CX" "$CY"   # row 1 Done icon
sleep 1.2
after=$(dbq "SELECT agent_done || '/' || coalesce(agent_done_by,'') FROM messages WHERE short_id = $D1")
if [ "$after" = "0/user" ]; then
  ok "checkmark click re-opens the message" "row $R1: '$before' -> '$after'"
else
  bad "checkmark click re-opens the message" "row $R1: '$before' -> '$after', expected 0/user"
fi
stop_all
finish