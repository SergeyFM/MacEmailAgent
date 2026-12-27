#!/bin/bash
# 16 — "agent pass finished" has its own logging option (v0.15.6): a separate
# checkbox in Settings → Logging, its own log category, and a real off switch.
source "$(dirname "$0")/../lib.sh"
LOGF="$SUP/logs/macemailagent.log"
boot_mocks
seed
mkdir -p "$(dirname "$LOGF")"
: > "$LOGF"   # deterministic: this case owns the agentpass line count
# The seeded settings point at the real upstream LLM (~60 s per pass); the
# mock answers in milliseconds and the case must stay short.
python3 - "$SUP/settings.json" <<'EOF'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["llm"]["baseURL"] = "http://127.0.0.1:19931/v1"
d["llm"]["model"] = "mock-model"
d["llm"]["autoRun"] = False
json.dump(d, open(p, "w"), indent=1, ensure_ascii=False)
EOF

launch MEA_OPEN_SETTINGS=1 MEA_SETTINGS_SECTION=7 MEA_TEXTDUMP=1
if axent | grep -q "^AXCheckBox|Log completed runs"; then
  ok "logging section offers the agent-pass option" ""
else
  bad "logging section offers the agent-pass option" "$(axent | grep -ci checkbox) checkboxes seen"
fi
stop_all
# v0.25.4: the pass below now syncs twice (sync → process → sync), so a dead
# mock burns two 30 s connect timeouts and misses the 45 s window — the mocks
# must be alive for the RUNNOW launch.
boot_mocks

# A pass must record the line under its own category. (A pass can need a
# warm-up after the transient launch segfault, so retry generously.)
# v0.25.5: 45 s proved tight when this case runs mid-suite on a loaded
# machine (the double-sync pass missed the window once). The mock answers
# in milliseconds, so a healthy run breaks this loop in ~1 s — a longer
# window only adds headroom on the slow path, not to the passing path.
launch MEA_RUNNOW=1 MEA_TEXTDUMP=1
for i in $(seq 1 60); do
  grep -q "\[agentpass\]" "$LOGF" 2>/dev/null && break
  sleep 1
done
if grep -q "\[agentpass\]" "$LOGF" 2>/dev/null; then
  ok "pass finished lands in the agentpass category" ""
else
  bad "pass finished lands in the agentpass category" "no [agentpass] line in the log"
fi
stop_all

# Turn the option off, save, run again: no new agentpass lines.
launch MEA_OPEN_SETTINGS=1 MEA_SETTINGS_SECTION=7 MEA_TEXTDUMP=1
read -r CX CY <<< "$(axpos AXCheckBox 'Log completed runs')"
click "$CX" "$CY"
sleep 0.4
read -r SX SY <<< "$(axpos AXButton Save)"
click "$SX" "$SY"
sleep 1.0
stop_all
before=$(grep -c "agentpass" "$LOGF" 2>/dev/null || true)
launch MEA_RUNNOW=1 MEA_TEXTDUMP=1
for i in $(seq 1 15); do
  now=$(grep -c "agentpass" "$LOGF" 2>/dev/null || true)
  [ "$now" != "$before" ] && break
  sleep 1
done
after=$(grep -c "agentpass" "$LOGF" 2>/dev/null || true)
if [ "$after" = "$before" ]; then
  ok "unchecked option stops the pass lines" "count stayed $after"
else
  bad "unchecked option stops the pass lines" "count $before -> $after"
fi
stop_all
finish