#!/bin/bash
source "$(dirname "$0")/../lib.sh"
seed
if python3 - "$SUP" <<'PY'
import json, sqlite3, sys
from pathlib import Path
from urllib.parse import urlparse
root = Path(sys.argv[1])
settings = json.loads((root / "settings.json").read_text())
accounts = settings["accounts"]
assert all(a["host"] == "127.0.0.1" for a in accounts)
assert all(urlparse(p["baseURL"]).hostname == "127.0.0.1" for p in settings["llm"]["profiles"])
assert urlparse(settings["notifications"]["telegramBaseURL"]).hostname == "127.0.0.1"
db = sqlite3.connect(root / "mailstore.sqlite3")
for table in ("messages", "examples", "notes", "mailboxes", "tasks"):
    assert {row[0] for row in db.execute("select distinct account_id from " + table)} <= {"mock", "pop3acct"}
PY
then ok 'isolated fixtures' 'only local services and synthetic accounts'
else bad 'isolated fixtures' 'unexpected fixture data'
fi
finish
