#!/bin/bash
# 12 — the window frame is remembered across launches.
# NOTE: the toolbar puts a ~1176 pt floor on the window and the app clamps
# resizes to the saved frame, so the probe resizes BETWEEN floor and saved.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
launch
osascript -l JavaScript -e "
var se = Application('System Events');
var all = se.processes.whose({name: 'MacEmailAgent'})();
var ps = all;
for (var q = 0; q < all.length; q++) { try { if (all[q].unixId() === $APP) ps = [all[q]]; } catch (e0) {} }
ps[0].windows[0].size = [1200, 700];" 2>/dev/null
sleep 1.5
saved=$(cfg uiLayout.windowWidth)
if [ "$saved" = "1200" ]; then
  ok "resized window is saved" "windowWidth=$saved"
else
  bad "resized window is saved" "windowWidth=$saved"
fi
launch
read -r X Y W H <<< "$(rect)"
if [ "$W" = "1200" ]; then
  ok "resized window is restored" "${W}x${H}"
else
  bad "resized window is restored" "${W}x${H}"
fi
stop_all
finish