#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc -j 6 Sources/Modules/*.swift Sources/UI/*.swift Sources/AppDelegate.swift tests/FolderAudit.swift -lsqlite3 -o "$tmp/audit"
sqlite3 -readonly "$HOME/Library/Application Support/MacEmailAgent/mailstore.sqlite3" ".backup '$tmp/mailstore.sqlite3'"
"$tmp/audit" "$tmp" "${1:?Supply an IMAP account ID}"
