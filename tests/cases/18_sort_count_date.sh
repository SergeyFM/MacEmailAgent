#!/bin/bash
# 18 — toolbar count label, seconds in the Date column, column sorting
# (v0.17.0). The sort itself is asserted through the MEA_SORT harness hook;
# the header click is verified by hand (see the sprint notes).
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
launch MEA_TEXTDUMP=1

# 1) the count label sits left of the search field and shows the folder total
if grep -m1 -qE 'AXE\|AXStaticText\|[0-9]+ messages' "$STDUMP"; then
  ok "count label shows the folder total" "$(grep -m1 -oE 'AXStaticText\|[0-9]+ messages' "$STDUMP")"
else
  bad "count label shows the folder total" "$(grep -c 'AXStaticText' "$STDUMP") static texts seen"
fi

# 2) the Date column shows seconds (21:00:05)
d=$(grep -m1 '^MSG|' "$STDUMP" | awk -F'|' '{print $7}')
if echo "$d" | grep -qE '[0-9]{2}:[0-9]{2}:[0-9]{2}'; then
  ok "date column shows seconds" "$d"
else
  bad "date column shows seconds" "first row date '$d'"
fi

# 3) default sort: date, newest first — matches the store's top row
exp=$(python3 -c "
import sqlite3, os, datetime
db = sqlite3.connect(os.path.expanduser(os.environ['HOMESUP'] + '/mailstore.sqlite3'))
r = db.execute(\"SELECT date FROM messages WHERE account_id='mock' AND mailbox='INBOX' AND flags NOT LIKE '%Deleted%' ORDER BY date_epoch DESC, uid DESC LIMIT 1\").fetchone()
if not r: print('')
else:
    for f in ('%a, %d %b %Y %H:%M:%S %z', '%d %b %Y %H:%M:%S %z'):
        try: dt = datetime.datetime.strptime(r[0], f); break
        except ValueError: pass
    print(dt.strftime('%d %b %H:%M:%S'))")
if [ -n "$exp" ] && [ "$d" = "$exp" ]; then
  ok "default sort is date newest-first" "$d"
else
  bad "default sort is date newest-first" "dump '$d' vs store '$exp'"
fi

# 4) while searching the label shows the filtered number of the folder
launch 'MEA_SEARCH=Invoice*' MEA_TEXTDUMP=1
if grep -m1 -qE 'AXE\|AXStaticText\|[0-9]+ of [0-9]+ filtered' "$STDUMP"; then
  ok "search label shows the filtered count" "$(grep -m1 -oE 'AXStaticText\|[0-9]+ of [0-9]+ filtered' "$STDUMP")"
else
  bad "search label shows the filtered count" "$(grep -c 'AXStaticText' "$STDUMP") static texts seen"
fi

# 5) clicking a column sorts it: MEA_SORT seeds the same state the header
# click writes (subject ascending here).
launch 'MEA_SORT=subject:asc' MEA_TEXTDUMP=1
a=$(grep -m1 '^MSG|' "$STDUMP" | awk -F'|' '{print $3}')
b=$(grep '^MSG|' "$STDUMP" | sed -n 2p | awk -F'|' '{print $3}')
ord=$(python3 -c "
a, b = '''$a''', '''$b'''
print('asc' if a.lower() <= b.lower() else 'desc')")
if [ "$ord" = "asc" ]; then
  ok "subject sort orders ascending" "'$a' <= '$b'"
else
  bad "subject sort orders ascending" "'$a' > '$b'"
fi

# 6) a real click on the From column header sorts it (gesture path)
launch MEA_TEXTDUMP=1
read -r X Y W H <<< "$(rect)"
click $((X + 508)) $((Y + 66))
sleep 2
two=$(awk '/^MSG\|/{run=run $0 "\n"; next} {if(run!=""){blk=run}; run=""} END{if(run!="")blk=run; printf "%s", blk}' "$STDUMP" | head -2 | awk -F'|' '{print $3}')
a=$(echo "$two" | sed -n 1p); b=$(echo "$two" | sed -n 2p)
if [ -n "$a" ] && { [ "$a" = "$b" ] || [ "$(echo "$a" | tr 'A-Z' 'a-z')" \< "$(echo "$b" | tr 'A-Z' 'a-z')" ]; }; then
  ok "From header click sorts ascending" "$a / $b"
else
  bad "From header click sorts ascending" "$a / $b"
fi
stop_all
finish