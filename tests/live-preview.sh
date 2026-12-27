#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc -j 6 Sources/Modules/*.swift Sources/UI/*.swift Sources/AppDelegate.swift tests/LivePreview.swift -lsqlite3 -o "$tmp/preview"
"$tmp/preview" "$@"
