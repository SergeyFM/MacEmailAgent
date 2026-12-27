#!/bin/bash
# 03 — the query language: trailing wildcard and a quoted phrase with a `?`
# wildcard. NOTE: quoted phrases compile to GLOB and are case-sensitive.
# Patterns match the fixture's actual subjects (prefix wildcard on a
# subject-leading token), not on ids or row order.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
# The wildcard must match mail that STAYS in the open INBOX after the
# agent sorts spam out of it (a spam-only pattern would match nothing).
launch MEA_SEARCH="Invoice*" MEA_TEXTDUMP=1
if tgrep "Invoice"; then
  ok "wildcard Invoice* finds the invoice mail" ""
else
  bad "wildcard Invoice* finds the invoice mail" "no hit for Invoice*"
fi
stop_all
seed
launch 'MEA_SEARCH="Lunch on Friday?"' MEA_TEXTDUMP=1
if tgrep "John Doe"; then
  ok "quoted phrase with ? wildcard finds John Doe" ""
else
  bad "quoted phrase with ? wildcard finds John Doe" "no hit for the phrase"
fi
stop_all
finish