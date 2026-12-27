#!/bin/bash
# run-smoke.sh — boots the three mock services, runs the app headless against
# them (--smoke), prints the results. Exit code = number of failed checks.
# Usage: tools/run-smoke.sh [--upstream URL]   (live LLM instead of mock)
set -u
cd "$(dirname "$0")/.."
umask 077
RUN=$(mktemp -d /tmp/mea-smoke-run.XXXXXXXX) || exit 1
export MEA_TEST_ROOT="$RUN"

export SMOKE_FIXTURE="$RUN/fixture.json"
export SMOKE_IMAP_LOG="$RUN/imap.log"
export SMOKE_LLM_LOG="$RUN/llm.log"
export SMOKE_TG_LOG="$RUN/tg.log"
export SMOKE_IMAP_PORT=${SMOKE_IMAP_PORT:-19930}
export SMOKE_LLM_PORT=${SMOKE_LLM_PORT:-19931}
export SMOKE_TG_PORT=${SMOKE_TG_PORT:-19932}
export SMOKE_SMTP_PORT=${SMOKE_SMTP_PORT:-19933}
export SMOKE_SMTP_TLS_PORT=${SMOKE_SMTP_TLS_PORT:-19934}
export SMOKE_SMTP_OUTBOX="$RUN/smtp"
export SMOKE_SMTP_LOG="$RUN/smtp.log"
export SMOKE_OAUTH_PORT=${SMOKE_OAUTH_PORT:-19935}
export SMOKE_OAUTH_LOG="$RUN/oauth.log"
export SMOKE_POP3_PORT=${SMOKE_POP3_PORT:-19936}
export SMOKE_POP3_LOG="$RUN/pop3.log"

python3 tools/make_fixture.py "$SMOKE_FIXTURE" >/dev/null
# Never terminate another test or attach the app to an unrelated service.
ports=("$SMOKE_IMAP_PORT" "$SMOKE_LLM_PORT" "$SMOKE_TG_PORT" "$SMOKE_SMTP_PORT" "$SMOKE_SMTP_TLS_PORT" "$SMOKE_OAUTH_PORT" "$SMOKE_POP3_PORT")
for port in "${ports[@]}"; do
  if nc -z 127.0.0.1 "$port" 2>/dev/null; then echo "Test port $port already in use" >&2; exit 1; fi
done
python3 tools/mock_imap.py & IMAP_PID=$!
if [ "${1:-}" = "--upstream" ]; then
  python3 tools/mock_llm.py --upstream "${2:-http://127.0.0.1:1235/v1}" &
else
  python3 tools/mock_llm.py &
fi
LLM_PID=$!
python3 tools/mock_telegram.py & TG_PID=$!
python3 tools/mock_smtp.py & SMTP_PID=$!
python3 tools/mock_oauth.py & OAUTH_PID=$!
python3 tools/mock_pop3.py & POP3_PID=$!
trap 'kill $IMAP_PID $LLM_PID $TG_PID $SMTP_PID $OAUTH_PID $POP3_PID 2>/dev/null' EXIT

# Wait for the ports.
for port in "${ports[@]}"; do
  for i in $(seq 1 60); do
    nc -z 127.0.0.1 "$port" 2>/dev/null && break
    if [ "$i" = 60 ]; then echo "Mock failed to start on $port" >&2; exit 1; fi
    sleep 0.1
  done
done

kill -0 "$IMAP_PID" "$LLM_PID" "$TG_PID" "$SMTP_PID" "$OAUTH_PID" "$POP3_PID" 2>/dev/null || exit 1
./build/MacEmailAgent.app/Contents/MacOS/MacEmailAgent \
  --smoke "$RUN/settings.json" "$RUN/results.json"
CODE=$?
echo "--- results.json: $RUN/results.json"
exit $CODE
