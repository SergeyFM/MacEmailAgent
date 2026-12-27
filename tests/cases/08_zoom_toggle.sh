#!/bin/bash
# 08 — double-click the title bar zooms to the screen and toggles back.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
launch
read -r X Y W H <<< "$(rect)"
if [ "$W" = "1250" ]; then
  ok "starts at the saved size" "${W}x${H}"
else
  bad "starts at the saved size" "unexpected ${W}x${H}"
fi
dbl $((X + W / 2)) $((Y + 22))
sleep 2
read -r X Y W H <<< "$(rect)"
if [ "$W" -gt 1400 ]; then
  ok "double click zooms to the screen" "${W}x${H}"
else
  bad "double click zooms to the screen" "${W}x${H}"
fi
dbl $((X + W / 2)) $((Y + 22))
sleep 2
read -r X Y W H <<< "$(rect)"
if [ "$W" = "1250" ]; then
  ok "double click again restores" "${W}x${H}"
else
  bad "double click again restores" "${W}x${H}"
fi
stop_all
finish