#!/bin/bash
# 13 — the timer tumbler: switched on at launch, the status line counts down.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
launch MEA_TUMBLER_ON=1
if axgrep "next execution in"; then
  ok "tumbler on shows the countdown" ""
else
  bad "tumbler on shows the countdown" "no 'next execution in' in AX dump"
fi
stop_all
finish