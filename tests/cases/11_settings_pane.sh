#!/bin/bash
# 11 — the settings pane replaces the window and carries Save and Close.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
launch MEA_OPEN_SETTINGS=1 MEA_TEXTDUMP=1
dump=$(axent)
if echo "$dump" | grep -q "|Save"; then
  ok "settings Save button" ""
else
  bad "settings Save button" "no Save in AX dump"
fi
if echo "$dump" | grep -q "|Close"; then
  ok "settings Close button" ""
else
  bad "settings Close button" "no Close in AX dump"
fi
stop_all
finish