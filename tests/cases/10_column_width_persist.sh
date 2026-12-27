#!/bin/bash
# 10 — a column header drag resizes and the width survives a relaunch.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
launch
read -r X Y W H <<< "$(rect)"
# From|Subject separator at window x 595 (221 + 44+26+24+130+150 — the
# v0.20.0 Done/Star columns are 26/24 pt wide). A synthetic drag grabs the
# resize only ~85 pt right of it, so try a few offsets around the separator
# until the From column actually changes.
w1=""
for XS in 680 646 606 566; do
  drag $((X + XS)) $((Y + 66)) $((X + XS + 100)) $((Y + 66))
  sleep 1.0
  w1=$(cfg uiLayout.tables.messages.widths.from)
  [ -n "$w1" ] && [ "$w1" -gt 200 ] && break
done
if [ "$w1" -gt 200 ]; then
  ok "header drag resizes the From column" "width=$w1"
else
  bad "header drag resizes the From column" "width=$w1"
fi
launch    # relaunch: the saved width must come back
sleep 0
w2=$(cfg uiLayout.tables.messages.widths.from)
if [ -n "$w1" ] && [ "$w2" = "$w1" ]; then
  ok "width persists across relaunch" "$w2"
else
  bad "width persists across relaunch" "$w1 -> $w2"
fi
stop_all
finish