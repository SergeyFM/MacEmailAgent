#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc -j 6 Sources/Modules/*.swift Sources/UI/*.swift Sources/AppDelegate.swift tests/SettingsFlows.swift -lsqlite3 -o "$tmp/flows"
export SMOKE_IMAP_STOP_PROBE="$tmp/stop-imap"
export SMOKE_FIXTURE="$tmp/fixture.json" SMOKE_TG_LOG="$tmp/telegram.log"
python3 tools/make_fixture.py "$SMOKE_FIXTURE" >/dev/null
SMOKE_IMAP_PORT=29930 python3 tools/mock_imap.py >"$tmp/imap" 2>&1 &
imap=$!
SMOKE_TG_PORT=29932 python3 tools/mock_telegram.py >"$tmp/tg" 2>&1 &
tg=$!
SMOKE_LLM_PORT=29931 SMOKE_LLM_LOG="$tmp/llm.log" python3 tools/mock_llm.py >"$tmp/model" 2>&1 &
model=$!
trap 'kill "$imap" "$tg" "$model" 2>/dev/null || true; rm -rf "$tmp"' EXIT
sleep 1
kill -0 "$imap" "$tg" "$model"
MEA_TEST_ROOT="$tmp" "$tmp/flows"
test ! -s "$SMOKE_TG_LOG"
MEA_TEST_ROOT="$tmp" "$tmp/flows" --stop-control
test -s "$SMOKE_IMAP_STOP_PROBE.success"
MEA_TEST_ROOT="$tmp" "$tmp/flows" --sync-animation
grep -q 'Sync complete' "$SMOKE_TG_LOG"
