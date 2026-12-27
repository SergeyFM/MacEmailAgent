#!/bin/bash
# 15 — Save is live only while there is something to save (2026-12-15).
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
launch MEA_OPEN_SETTINGS=1 MEA_TEXTDUMP=1

if axent | grep -q "^AXButton|Save||false$"; then
  ok "Save starts disabled on a clean pane" ""
else
  bad "Save starts disabled on a clean pane" "$(axent | grep '^AXButton|Save' | head -1)"
fi

# Type into the first account field inside the visible window band: per-
# keystroke dirty tracking must wake Save. (The settings form is taller than
# the window; off-screen rows would swallow the click.)
read -r FX FY <<< "$(axpos AXTextField test)"
if [ "$FX" = none ]; then bad "mailbox field" "no username field"; stop_all; finish; exit 1; fi
click "$FX" "$FY"
sleep 0.4
osascript -e 'tell application "System Events" to keystroke "z"' 2>/dev/null
sleep 1.4
if axent | grep -q "^AXButton|Save||true$"; then
  ok "typing enables Save" ""
else
  bad "typing enables Save" "$(axent | grep '^AXButton|Save' | head -1)"
fi

# Commit the edit, then save: the draft equals the persisted settings again.
osascript -e 'tell application "System Events" to keystroke return' 2>/dev/null
sleep 0.6
read -r SX SY <<< "$(axpos AXButton Save)"
click "$SX" "$SY"
sleep 1.0
if axent | grep -q "^AXButton|Save||false$"; then
  ok "Save disables again after saving" ""
else
  bad "Save disables again after saving" "$(axent | grep '^AXButton|Save' | head -1)"
fi
case "$(cfg accounts.0.username)" in
  *z*) ok "the typed change reached the settings file" "username=$(cfg accounts.0.username)" ;;
  *)   bad "the typed change reached the settings file" "username=$(cfg accounts.0.username)" ;;
esac
stop_all
finish