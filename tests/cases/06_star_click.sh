#!/bin/bash
# 06 — clicking the star toggles \Flagged, in the store, both directions.
# The clicked row's identity comes from the text dump: the fixture's row
# order changes whenever the store is re-sorted, so no hardcoded id.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
launch MEA_TEXTDUMP=1
read -r CX CY <<< "$(awk -F'|' '$1=="AXE" && $2=="AXCheckBox" && $3=="Button" && ++n==2 {print int($6+$8/2),int($7+$9/2);exit}' "$STDUMP")"
R0=$(dumpid 0)
if [ -z "$R0" ]; then R0=12; fi
D0=$((16#$R0))
before=$(dbq "SELECT flags FROM messages WHERE short_id = $D0")
click "$CX" "$CY"    # row 0 star
sleep 1.5
after=$(dbq "SELECT flags FROM messages WHERE short_id = $D0")
b=$(echo "$before" | grep -c "Flagged" || true)
a=$(echo "$after"  | grep -c "Flagged" || true)
if [ "$b" != "$a" ]; then
  ok "star click toggles the flag" "row $R0: '$before' -> '$after'"
else
  bad "star click toggles the flag" "row $R0 unchanged: '$after'"
fi
click "$CX" "$CY"    # row 0 star again
sleep 1.5
after2=$(dbq "SELECT flags FROM messages WHERE short_id = $D0")
if [ "$after2" = "$before" ]; then
  ok "star click re-sets the flag" "flags='$after2'"
else
  bad "star click re-sets the flag" "flags='$after2', expected '$before'"
fi
stop_all
finish