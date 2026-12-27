#!/bin/bash
# 28 — clean start (v0.25.7): with NO settings at all (fresh install, or the
# user wiped the app's folder), the app must start, create its defaults,
# and not crash. The whole Application Support folder is moved aside for
# the run and restored on exit, so the live store always survives the case.
source "$(dirname "$0")/../lib.sh"
ASIDE="$SUP.aside-$$"
restore() {
  if [ -d "$ASIDE" ]; then
    [ -d "$SUP" ] && rm -rf "$SUP"
    mv "$ASIDE" "$SUP"
  fi
}
trap restore EXIT
boot_mocks   # default settings carry no accounts; the mocks keep a stray connect fast
mv "$SUP" "$ASIDE"
launch MEA_TEXTDUMP=1
sleep 6
if kill -0 "$(cat /tmp/mea-test-app.pid 2>/dev/null)" 2>/dev/null; then
  ok "no-settings start: app alive" "process running after 6 s"
else
  bad "no-settings start: app alive" "process gone (crash?)"
fi
if grep -qi "fatal\|segfault\|exception" "$STDUMP" 2>/dev/null; then
  bad "no-settings start: no crash in stderr" "$(grep -i 'fatal\|segfault\|exception' "$STDUMP" | head -2)"
else
  ok "no-settings start: no crash in stderr" ""
fi
if [ -f "$SUP/settings.json" ] && python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
sys.exit(0 if ('llm' in d and 'accounts' in d) else 1)
" "$SUP/settings.json"; then
  ok "no-settings start: defaults created" "settings.json with llm + accounts"
else
  bad "no-settings start: defaults created" "no valid $SUP/settings.json"
fi
if [ -f "$SUP/mailstore.sqlite3" ]; then
  ok "no-settings start: store created" ""
else
  bad "no-settings start: store created" "no mailstore.sqlite3"
fi
stop_all
finish
