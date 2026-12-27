# Shared harness for MacEmailAgent test cases.
#
# A case: boot_mocks; seed; launch [ENV=val ...]; act; assert via ok/bad;
# stop_all; finish. Everything is exported so `bash tests/cases/x.sh` from
# the runner (or by hand) behaves identically.

# System Events can resolve a different instance of the same bundle.
# Never begin desktop automation alongside a user's open mail window.
if pgrep -x MacEmailAgent >/dev/null; then
  echo "Close MacEmailAgent before running desktop tests." >&2
  exit 2
fi
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SUP=$(mktemp -d "${TMPDIR:-/tmp}/mea-ui.XXXXXXXX") || exit 1
export MEA_TEST_ROOT="$SUP"
export HOMESUP="$SUP"   # cases read the store from python via this env var
CASE_OUT="${CASE_OUT:-/tmp/mea-case-out.$$}"
: > "$CASE_OUT"
MOCK_PIDS=()
APP=""

boot_mocks() {
  export SMOKE_FIXTURE="${SMOKE_FIXTURE:-$SUP/fixture.json}"
  # Big-mailbox fixture (500 IMAP + 1000 POP3); deterministic, regenerated so
  # every case starts from the same mail.
  python3 "$ROOT/tools/make_fixture.py" "$SMOKE_FIXTURE" >/dev/null
  # These ports belong to the fixture. Never stop an unrelated process.
  for port in 19930 19931 19932 19933 19934 19935 19936; do
    if nc -z 127.0.0.1 "$port" 2>/dev/null; then echo "Test port $port already in use" >&2; exit 1; fi
  done
  for m in mock_imap mock_llm mock_telegram mock_smtp mock_pop3 mock_oauth; do
    python3 "$ROOT/tools/$m.py" >/dev/null 2>>"/tmp/mea-mock-${m}.err" &
    MOCK_PIDS+=($!)
  done
  sleep 0.8
  if ! kill -0 "${MOCK_PIDS[@]}" 2>/dev/null; then stop_all; exit 1; fi
}

stop_all() {
  [ -n "$APP" ] && kill "$APP" 2>/dev/null
  for p in ${MOCK_PIDS[@]+"${MOCK_PIDS[@]}"}; do kill "$p" 2>/dev/null; done
  sleep 0.3
  MOCK_PIDS=()
  APP=""
}

seed() {
  rm -f "$SUP/mailstore.sqlite3-wal" "$SUP/mailstore.sqlite3-shm"
  cp "$ROOT/tests/fixtures/settings-clean.json" "$SUP/settings.json"
  rm -f "$SUP/mailstore.sqlite3"
  sqlite3 -bail "$SUP/mailstore.sqlite3" < "$ROOT/tests/fixtures/demo.sql"
}
unseed() { :; }

# launch [ENV=val ...] — kill stale instances, start the built app, wait.
# The app segfaults on launch now and then (transient startup race); retry.
# stderr goes to $STDUMP so the MEA_TEXTDUMP hook output survives.
STDUMP="${STDUMP:-/tmp/mea-test-stderr.txt}"
# dumpid N — hex short_id of the N-th visible message row (0-based) from the
# text dump, waiting for the dump to appear. Cases that click rows use this
# instead of hardcoded ids: the fixture's row order changes with the store.
dumpid() {
  local n=$(( ${1:-0} + 1 ))
  local i
  for i in $(seq 1 40); do grep -q '^MSG|' "$STDUMP" 2>/dev/null && break; sleep 0.5; done
  grep '^MSG|' "$STDUMP" | sed -n "${n}p" | cut -d'|' -f2
}

launch() {
  [ -n "$APP" ] && kill "$APP" 2>/dev/null
  sleep 0.4
  : > "$STDUMP"
  local i
  for i in 1 2 3; do
    env "$@" "${MEA_APP_BIN:-$ROOT/build/MacEmailAgent.app/Contents/MacOS/MacEmailAgent}" >/dev/null 2>>"$STDUMP" &
    APP=$!
    echo "$APP" >/tmp/mea-test-app.pid
    sleep 3
    if kill -0 "$APP" 2>/dev/null; then break; fi
    sleep 0.4
  done
  sleep 3
}

# tgrep / thas — the MEA_TEXTDUMP hook writes message rows (MSG|hexid|sender|
# subject|flags|done) and log column titles (LOGHDR|…) to $STDUMP. Retried a
# few times because the dump lands ~2 s after the first visible layout.
tgrep() {
  local pat="$1" i
  for ((i = 0; i < 4; i++)); do
    if grep -q "$pat" "$STDUMP" 2>/dev/null; then return 0; fi
    sleep 1
  done
  return 1
}
thas() {
  local pat="$1" i
  for ((i = 0; i < 4; i++)); do
    if ! grep -q "$pat" "$STDUMP" 2>/dev/null; then return 0; fi
    sleep 1
  done
  return 1
}

# tcount PATTERN — count of matching lines in the app log. Cases that need
# PER-RUN counts truncate the log BEFORE launch (case 16's pattern).
tcount() { grep -c "$1" "$SUP/logs/macemailagent.log" 2>/dev/null || true; }

# mock_append MAILBOX SUBJECT SENDER BODY — the "new mail arrives" half of a
# real user flow: APPEND a message to the mock IMAP and print the
# server-assigned uid (mock accepts the fixture login test/test). The mock
# persists the fixture, so each case's boot_mocks starts from a clean one.
mock_append() {
  python3 - "$@" <<'EOF'
import re, socket, sys
mb, subject, sender, body = sys.argv[1:5]
date = sys.argv[5] if len(sys.argv) > 5 else "Thu, 24 Dec 2026 18:00:00 +0300"
mid = "append-%s@dev.example" % subject.lower().replace(" ", "-")[:24]
msg = ("From: %s\r\nTo: test@dev.example\r\nSubject: %s\r\nDate: %s\r\n"
       "Message-ID: <%s>\r\n\r\n%s\r\n" % (sender, subject, date, mid, body)).encode()
s = socket.create_connection(("127.0.0.1", 19930), timeout=10)
buf = b""
def rd():
    # Line-based read with a PERSISTENT buffer: one recv may carry several
    # lines (the mock's "+ Ready for literal" continuation can ride on the
    # LOGIN OK packet) — dropping the remainder races the APPEND literal.
    global buf
    while b"\r\n" not in buf:
        chunk = s.recv(65536)
        if not chunk: break
        buf += chunk
    line, buf = buf.split(b"\r\n", 1)
    return line.decode("utf-8", "replace")
rd()                                   # banner
s.send(b"A1 LOGIN test test\r\n"); rd()
s.send(("A2 APPEND %s (\\Seen) {%d}+\r\n" % (mb, len(msg))).encode())
rd()                                   # "+ Ready for message literal"
s.sendall(msg)
resp = rd()                            # A2 OK [APPENDUID 1 uid]
s.send(b"A3 LOGOUT\r\n")
m = re.search(r"APPENDUID 1 (\d+)", resp)
if not m: sys.exit("mock_append: no APPENDUID in %r" % resp)
print(m.group(1))
EOF
}

# Window geometry comes directly from CoreGraphics, scoped to the launched PID.
rect() {
  "$ROOT/tests/bin/winlist" "$APP" | sed -nE 's/^WIN layer=0 .* x=([-0-9]+) y=([-0-9]+) w=([0-9]+) h=([0-9]+)$/\1 \2 \3 \4/p' | head -1
}

require_test_window() {
  if [ -z "$APP" ] || [ "$(pgrep -x MacEmailAgent)" != "$APP" ] ||
     ! "$ROOT/tests/bin/winlist" "$APP" "$1" "$2" >/dev/null; then
    echo "Refusing input outside the isolated test window" >&2
    stop_all
    exit 2
  fi
}

# axdump → one "role|value" line per visible UI element with a label.
# Flat role collections (staticTexts/buttons/textAreas) instead of a
# recursive walk: the log panel's rows make a per-element walk take minutes.
axdump() {
osascript -l JavaScript -e "
var se = Application('System Events');
var ps = se.processes.whose({unixId: $APP})();
if (!ps.length) { ''; } else {
  var w = ps[0].windows[0];
  var out = [];
  function grab(coll, role) {
    try {
      var a = coll();
      for (var i = 0; i < a.length; i++) {
        var v = '';
        try { v = String(a[i].value()); } catch (e) {}
        if (v === 'null' || v === 'missing value' || !v) {
          try { v = String(a[i].title()); } catch (e2) {}
        }
        if (v) out.push(role + '|' + v);
      }
    } catch (e) {}
  }
  grab(function () { return w.staticTexts(); }, 'AXStaticText');
  grab(function () { return w.buttons(); }, 'AXButton');
  grab(function () { return w.textAreas(); }, 'AXTextArea');
  grab(function () { return w.textFields(); }, 'AXTextField');
  function collect(el, d) {
    grab(function () { return el.staticTexts(); }, 'AXStaticText');
    grab(function () { return el.buttons(); }, 'AXButton');
    grab(function () { return el.textAreas(); }, 'AXTextArea');
    grab(function () { return el.textFields(); }, 'AXTextField');
    if (d >= 5) return;
    var kids = [];
    try { kids = el.uiElements(); } catch (e) {}
    for (var i = 0; i < kids.length && i < 30; i++) {
      var role = '';
      try { role = kids[i].role(); } catch (e) {}
      // Tables/rows come from the MEA_TEXTDUMP hook instead: with the log
      // panel open every AX event costs ~1 s, so row text stays out of here.
      if (role === 'AXTable' || role === 'AXOutline') continue;
      if (role === 'AXScrollArea' || role === 'AXSplitGroup' ||
          role === 'AXGroup' || role === 'AXToolbar' || role === 'AXSplitter') {
        collect(kids[i], d + 1);
      }
    }
  }
  collect(w, 0);
  out.join('\n');
}" 2>/dev/null
}

dbq() { sqlite3 "$SUP/mailstore.sqlite3" "$1"; }

# axent — one Apple event: the whole window tree as "role|title|value|enabled".
# entireContents is a single server-side flatten, unlike the per-node walks.
# axent / axpos read the app's own control dump (MEA_TEXTDUMP=1 writes
# AXE|role|title|value|enabled|x|y|w|h lines in top-left-origin screen
# coordinates). An external AX walk is hopeless here: JXA entireContents
# costs ~0.4 s per node and the 1500-row table never finishes, and the
# raw-AX axwalk binary lacks the TCC grant when the case shell launches it.
axent() { grep '^AXE|' "$STDUMP" 2>/dev/null | awk -F'|' '{print $2"|"$3"|"$4"|"$5}'; }

# axpos ROLE [TITLE] [needValue] — centre of the first matching element.
axpos() {
  local hit
  hit=$(awk -F'|' -v r="$1" -v t="${2:-}" -v nv="${3:-}" \
        '$1=="AXE" && $2==r && (t=="" || $3==t) && (nv!="1" || $4!="") { hx=$6+$8/2; hy=$7+$9/2; found=1 } END { if (found) printf "%d %d", int(hx+0.5), int(hy+0.5) }' \
        "$STDUMP" 2>/dev/null)
  if [ -z "$hit" ]; then echo "none none"; else echo "$hit"; fi
}

# cfg uiLayout.tables.messages.widths.from — dotted path into settings.json.
cfg() {
  python3 -c "
import json, os, sys
d = json.load(open(os.path.join(os.environ['MEA_TEST_ROOT'], 'settings.json')))
for k in sys.argv[1].split('.'):
    d = d[int(k)] if isinstance(d, list) else d[k]
print(d)" "$1"
}

click() { require_test_window "$1" "$2"; "$ROOT/tests/bin/clickbin" "$1" "$2" "${3:-}"; }

# click_toolbtn TITLE — AX-click a toolbar button whose tooltip (AXHelp)
# contains TITLE. The v0.25.5 standard items expose an EMPTY AXTitle (the
# label is not the button's AX title), so the help text is the identity.
# Retried: right after a launch pass the toolbar can lag the first display.
# Returns 1 when the button is not found.
click_toolbtn() {
  local pid pos x y i
  pid="$APP"
  for i in 1 2 3 4 5; do
    pos=$("$ROOT/tests/bin/axwalk" posh "$pid" "$1" 2>/dev/null)
    read -r x y <<< "$pos"
    if [ "$x" != "none" ] && [ -n "$x" ]; then
      click "$x" "$y"
      return 0
    fi
    sleep 1.2
  done
  echo "click_toolbtn: AXButton with help '$1' not found" >&2
  return 1
}
drag()  { require_test_window "$1" "$2"; "$ROOT/tests/bin/dragbin" "$1" "$2" "$3" "$4"; }
dbl()   { require_test_window "$1" "$2"; "$ROOT/tests/bin/dblbin" "$1" "$2"; }

# wait_axtext ROLE TEXT [TIMEOUT_S] — poll `axwalk pos` until the text is in
# the UI (the table view refreshes a beat after the store does), or timeout.
# Prints "X Y" on success, "none none" on timeout; returns 1 on timeout.
wait_axtext() {
  local pid out
  local role=$1 txt=$2 t=${3:-6} i
  pid="$APP"
  for i in $(seq 1 $((t * 2))); do
    out=$("$ROOT/tests/bin/axwalk" pos "$pid" "$role" "$txt" 2>/dev/null)
    if [ "${out%% *}" != "none" ]; then
      printf '%s\n' "$out"
      return 0
    fi
    sleep 0.5
  done
  printf 'none none\n'
  return 1
}

# axgrep PATTERN [tries] — the AX tree can lag a sync by a second; retry the
# dump until PATTERN matches (or the attempts run out).
axgrep() {
  local pat="$1" n="${2:-4}" i d
  for ((i = 0; i < n; i++)); do
    d=$(axdump)
    if echo "$d" | grep -q "$pat"; then return 0; fi
    sleep 1.5
  done
  return 1
}
# axhas PATTERN [tries] — the inverse: passes when PATTERN never appears.
axhas() {
  local pat="$1" n="${2:-4}" i d
  for ((i = 0; i < n; i++)); do
    d=$(axdump)
    if ! echo "$d" | grep -q "$pat"; then return 0; fi
    sleep 1.5
  done
  return 1
}

ok()  { echo "$1|OK|${2:-}" >> "$CASE_OUT"; }
bad() { echo "$1|FAIL|${2:-}" >> "$CASE_OUT"; }

# finish — prints the case summary; exit code = number of failures.
finish() {
  local p f
  p=$(grep -c '|OK|' "$CASE_OUT" || true)
  f=$(grep -c '|FAIL|' "$CASE_OUT" || true)
  echo "CASE $(basename "${BASH_SOURCE[1]:-$0}") pass=$p fail=$f"
  [ "$f" -eq 0 ]
}