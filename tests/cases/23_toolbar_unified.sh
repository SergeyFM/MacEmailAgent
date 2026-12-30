#!/bin/bash
# 23 — unified toolbar + shared spin (v0.25.5).
#
# The Sync and Run-agent buttons were oversized custom-view items (44x32,
# their own glyph host) that read as a different control type from the
# rest of the bar. They are now standard bordered items — the same control,
# bezel, glyph tint and 44x28 size as Chat/Log/Settings — and
# both carry the ONE shared spin animation (a vsync-locked CADisplayLink,
# one turn in 1.1 s, clockwise).
#
# Assertions:
#   1. Each ordinary icon button is standard: view=nil, min=max=44x28 (SPEC §6.3).
#   2. The Sync button runs the shared spin during a sync (SPIN [sync]).
#   3. The Run button runs the same shared spin (SPIN [run]).
#
# Geometry comes from the app's own MEA_DBG_TOOLBAR per-item dump; the spin
# is observed via the MEA_DBG_SPIN start/stop lines, driven deterministically
# by the MEA_SYNCNOW / MEA_RUNSPIN harness gates (shell launches can't click
# standard toolbar items reliably — see the MEA_RUNNOW precedent).
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
launch MEA_TEXTDUMP=1 MEA_DBG_TOOLBAR=1
sleep 2
TB=$(grep '^\[toolbar\]' "$STDUMP" | tail -30)
if [ -z "$TB" ]; then
  bad "icon buttons are standard 44x28" "no [toolbar] dump lines in stderr"
else
  BADITEMS=""
  if echo "$TB" | grep -q '^\[toolbar\] finishStop '; then
    BADITEMS="unexpected finishStop"
  fi
  for id in receiveNow runNow chat log settings; do
    LINE=$(echo "$TB" | grep "^\[toolbar\] $id " | tail -1)
    if [ -z "$LINE" ]; then
      BADITEMS="$BADITEMS $id(missing)"
    elif ! echo "$LINE" | grep -q 'view=nil' \
      || ! echo "$LINE" | grep -q 'min=(44.0, 28.0)' \
      || ! echo "$LINE" | grep -q 'max=(44.0, 28.0)'; then
      BADITEMS="$BADITEMS $id"
    fi
  done
  if [ -z "$BADITEMS" ]; then
    ok "all 5 ordinary icon buttons are standard 44x28 (no custom views)" \
       "receiveNow runNow chat log settings"
  else
    bad "all 5 ordinary icon buttons are standard 44x28 (no custom views)" \
        "non-conforming:$BADITEMS"
  fi
fi
stop_all

# 2. Sync button: the shared spin runs during a sync.
launch MEA_TEXTDUMP=1 MEA_DBG_SPIN=1 MEA_SYNCNOW=1 MEA_SYNC_HOLD=2
# gate fires at +1 s; the sync (mock) + 2 s hold keep the spinner busy;
# launch already waits ~6 s, so allow a little more for the stop to land.
sleep 4
if grep -q 'SPIN start \[sync\]' "$STDUMP" && grep -q 'SPIN stop \[sync\]' "$STDUMP"; then
  ok "Sync button runs the shared spin during sync" "SPIN start/stop [sync]"
else
  bad "Sync button runs the shared spin during sync" "SPIN [sync] start/stop missing"
fi
stop_all

# 3. Run button: the same shared spin (driven deterministically).
launch MEA_TEXTDUMP=1 MEA_DBG_SPIN=1 MEA_RUNSPIN=2
sleep 5
if grep -q 'SPIN start \[run\]' "$STDUMP" && grep -q 'SPIN stop \[run\]' "$STDUMP"; then
  ok "Run button runs the same shared spin" "SPIN start/stop [run]"
else
  bad "Run button runs the same shared spin" "SPIN [run] start/stop missing"
fi
stop_all
finish
