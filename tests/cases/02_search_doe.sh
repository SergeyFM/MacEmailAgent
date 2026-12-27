#!/bin/bash
# 02 — toolbar search: a bare token matches sender display names.
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
launch MEA_SEARCH=doe MEA_TEXTDUMP=1
if tgrep "MSG|12|John Doe"; then
  ok "search doe finds John Doe" ""
else
  bad "search doe finds John Doe" "no 'John Doe' in AX dump"
fi
if tgrep "John Doe|Re: Lunch"; then
  ok "search doe shows the subject" ""
else
  bad "search doe shows the subject" "no 'Re: Lunch' in AX dump"
fi
if thas "MSG|[0-9a-f]*|Promo Team"; then
  ok "search doe excludes others" ""
else
  bad "search doe excludes others" "Promo Team leaked into a Doe-only search"
fi
stop_all
finish