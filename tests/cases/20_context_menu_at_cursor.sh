#!/bin/bash
# 20 — the row context menu opens at the cursor, and "Move to spam" from it
# files the message. The menu window's bounds come from the window list:
# `popUp(at:in:)` landed a window-width away once and nothing caught it.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
launch MEA_TEXTDUMP=1
read -r X Y W H <<< "$(rect)"
CX=$((X + 300))
CY=$((Y + 140))
click "$CX" "$CY" right
sleep 0.8
# $APP is the pid of the `env` wrapper launch used, not of the app itself.
APP_PID="$APP"
MENULINE=$("$ROOT/tests/bin/winlist" "$APP_PID" | grep "layer=101" | head -1)
if [ -z "$MENULINE" ]; then
  bad "context menu opens" "no menu window after right-click at $CX,$CY"
else
  MX=$(echo "$MENULINE" | sed -E 's/.*x=([0-9]+).*/\1/')
  MY=$(echo "$MENULINE" | sed -E 's/.*y=([0-9]+).*/\1/')
  DX=$((MX - CX)); [ $DX -lt 0 ] && DX=$(( - DX ))
  DY=$((MY - CY)); [ $DY -lt 0 ] && DY=$(( - DY ))
  if [ "$DX" -le 3 ] && [ "$DY" -le 8 ]; then
    ok "context menu opens at the cursor" "menu $MX,$MY vs click $CX,$CY"
  else
    bad "context menu opens at the cursor" "menu $MX,$MY vs click $CX,$CY (d=$DX,$DY)"
  fi
  R0=$(dumpid 0)
  if [ -n "$R0" ]; then
    D0=$((16#$R0))
    click $((MX + 80)) $((MY + 12))   # first item: Move to spam
    sleep 1.5
    MB=$(dbq "SELECT mailbox FROM messages WHERE short_id = $D0")
    if [ "$MB" = "Junk" ]; then
      ok "Move to spam from the menu files the message" "short_id $R0 -> $MB"
    else
      bad "Move to spam from the menu files the message" "short_id $R0 mailbox='$MB'"
    fi
  fi
fi
stop_all
finish