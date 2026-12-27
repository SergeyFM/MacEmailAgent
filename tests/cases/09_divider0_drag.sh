#!/bin/bash
# 09 — the first column seam eats into its own column and the drag persists.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
launch
read -r X Y W H <<< "$(rect)"
before=$(cfg uiLayout.columnWidth1)
drag $((X + before)) $((Y + 400)) $((X + before + 60)) $((Y + 400))
sleep 1.2
after=$(cfg uiLayout.columnWidth1)
if [ "$after" -ge $((before + 40)) ]; then
  ok "seam drag widens the mailbox column" "$before -> $after"
else
  bad "seam drag widens the mailbox column" "$before -> $after"
fi
stop_all
finish