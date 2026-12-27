#!/bin/bash
# 05 — the { } source view replaces the reading pane with the raw RFC 5322.
# v0.25.6: a row whose stored raw is a bare "{n}" marker (the pre-fix
# multi-literal parser bug — the source view showed nothing) must show the
# REAL source. The app repairs it while displaying: the view fetches the
# raw on demand (or the startup pass's repair sweep heals the row first —
# either way the user sees the source and the store row is repaired).
#
# Target row: uid 100 — the NEWEST fixture message (make_fixture:
# generate(496, 100, base)), so after the startup sync refreshes the
# store dates it is row 0 of the mock INBOX and the initial selection the
# source view renders. It also carries subject_literal (i%64==0), so the
# repair fetch exercises the two-literal FETCH path.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
N=$(dbq "SELECT count(*) FROM messages WHERE account_id='mock' AND uid=100 AND mailbox='INBOX'")
if [ "${N:-0}" -ne 1 ]; then
  bad "source view: fixture row uid 100 present" "count=$N (fixture changed?)"
  stop_all
  finish
fi
dbq "UPDATE messages SET raw_source='{1234}' WHERE account_id='mock' AND uid=100"
launch MEA_SOURCE=1
if axgrep "Message-ID\|boundary\|MIME-Version"; then
  ok "raw source visible" ""
else
  bad "raw source visible" "no MIME markers in AX dump"
fi
RAW=$(dbq "SELECT raw_source FROM messages WHERE account_id='mock' AND uid=100")
if [ "${#RAW}" -gt 100 ] && echo "$RAW" | grep -q "Subject:"; then
  ok "junk raw repaired" "raw is ${#RAW} bytes with headers"
else
  bad "junk raw repaired" "raw='$RAW' after the source view"
fi
stop_all
finish
