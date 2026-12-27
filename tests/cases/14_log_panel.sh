#!/bin/bash
# 14 — the log panel is on screen with its four column headers.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
launch MEA_LOG=1 MEA_TEXTDUMP=1
if tgrep "LOGHDR|Time|Cat"; then
  ok "log panel headers rendered" ""
else
  bad "log panel headers rendered" "Time/Cat headers missing"
fi
if tgrep "Cat|Level|Message"; then
  ok "log Level/Message headers rendered" ""
else
  bad "log Level/Message headers rendered" "Level/Message headers missing"
fi
stop_all
finish