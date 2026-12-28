#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
export MEA_TEST_ROOT="$(mktemp -d)"
trap 'rm -rf "$MEA_TEST_ROOT"' EXIT
app=build/MacEmailAgent.app/Contents/MacOS/MacEmailAgent
"$app" --check-settings settings-example.json
test ! -e "$MEA_TEST_ROOT/settings.json"
"$app" --import-settings settings-example.json
python3 - "$MEA_TEST_ROOT" <<'PY'
import json,sys,pathlib
root=pathlib.Path(sys.argv[1])
data=json.loads((root/'settings.json').read_text())
data['accounts']=[dict(id='studio',username='test@example.org',host='imap.example.org',password='dummy')]
(root/'candidate.json').write_text(json.dumps(data))
data['accounts']*=2
(root/'bad.json').write_text(json.dumps(data))
PY
cp "$MEA_TEST_ROOT/settings.json" "$MEA_TEST_ROOT/before"
if "$app" --import-settings "$MEA_TEST_ROOT/bad.json"; then exit 1; fi
cmp "$MEA_TEST_ROOT/settings.json" "$MEA_TEST_ROOT/before"
"$app" --import-settings "$MEA_TEST_ROOT/candidate.json"
cmp "$MEA_TEST_ROOT"/settings-backup-*.json "$MEA_TEST_ROOT/before"
for path in "$MEA_TEST_ROOT"/settings*.json; do test "$(stat -f %Lp "$path")" = 600; done
test "$(plutil -extract accounts.0.id raw "$MEA_TEST_ROOT/settings.json")" = studio
echo 'PASS private import, backup, validation and rejection'
