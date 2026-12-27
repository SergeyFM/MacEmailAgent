#!/bin/bash
source "$(dirname "$0")/../lib.sh"
boot_mocks
seed
python3 - "$SUP/settings.json" <<'PY'
import json,sys
p=sys.argv[1]
s=json.load(open(p))
s["accounts"]=s["accounts"][:1]
s["llm"].update(autoRun=True,timerStart="last",agentTickSeconds=10)
s["notifications"].update(dailyReportEnabled=True,dailyReportHour=0,dailyReportMinute=0,enabled=False)
json.dump(s,open(p,'w'))
PY
promo=$(mock_append INBOX 'Promo discount' 'sale@test.example' 'Offer')
plain=$(mock_append INBOX 'Reading list' 'club@test.example' 'Here are some books.')
invoice=$(mock_append INBOX 'Invoice due' 'billing@test.example' 'Payment deadline')
launch MEA_CLOSE_WINDOW=1
for i in {1..25}; do
  grep -q 'report.*New: 3' "$SUP/logs/macemailagent.log" && break
  sleep 1
done
if grep -q 'test window closed: true' "$SUP/logs/macemailagent.log" && kill -0 "$APP"; then
  ok "closed window" "app remains running"
else bad "closed window" "no running background app"; fi
for item in "$promo:Junk:0" "$plain:INBOX:0" "$invoice:INBOX:1"; do
  IFS=: read -r num folder star <<< "$item"
  actual=$(dbq "select mailbox||':'||(instr(flags,'Flagged')>0)||':'||agent_done from messages where account_id='mock' and uid=$num")
  if [ "$actual" = "$folder:$star:1" ];then ok "scheduled UID $num" "$actual";else bad "scheduled UID $num" "$actual";fi
done
if grep -q 'report.*New: 3 · Spam: 1 · Important: 1' "$SUP/logs/macemailagent.log"; then
  ok "report" "three arrivals, one spam, one important"
else bad "report" "incorrect counts or timer did not fire"; fi
stop_all
finish
