#!/bin/bash
source "$(dirname "$0")/../lib.sh"
export MOCK_LLM_DELAY=35
boot_mocks
seed
dbq "UPDATE messages SET agent_done=1"
python3 - "$SUP/settings.json" <<'PY'
import json,sys
p=sys.argv[1]
s=json.load(open(p))
s["accounts"]=s["accounts"][:1]
s["llm"].update(autoRun=True,timerStart="last",agentTickSeconds=10)
s["notifications"].update(dailyReportEnabled=False,enabled=False)
json.dump(s,open(p,'w'))
PY
uid=$(mock_append INBOX 'Reading list' 'club@test.example' 'Here are some books.')
launch
log="$SUP/logs/macemailagent.log"
for i in {1..20}; do grep -q 'llm request #' "$log" && break; sleep 1; done
if click_toolbtn "Open emergency stop cover" && click_toolbtn "Sync" && [ "$(cfg llm.autoRun)" = True ]; then
  ok "cancel" "outside click leaves timer enabled"
else bad "cancel" "cover or timer state"; fi
if click_toolbtn "Open emergency stop cover" && click_toolbtn "Stop immediately" && sleep 1 && [ "$(cfg llm.autoRun)" = False ] && grep -q 'agent stop — immediate' "$log"; then
  ok "confirm" "timer disabled"
else bad "confirm" "cover or timer state"; fi
sleep 12
if [ "$(grep -c 'llm request #' "$log")" = 1 ] && [ "$(dbq "SELECT agent_done FROM messages WHERE account_id='mock' AND mailbox='INBOX' AND uid=$uid")" = 0 ]; then
  ok "interrupted" "pending without a second request"
else bad "interrupted" "check request count and Done"; fi
stop_all
finish
