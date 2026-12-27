#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc -j 6 Sources/Modules/*.swift Sources/UI/*.swift Sources/AppDelegate.swift tests/PanelLayout.swift -lsqlite3 -o "$tmp/layout"
MEA_TEST_ROOT="$tmp" "$tmp/layout"
if [[ -n "${CASE_OUT:-}" ]]; then echo "Middle pane layout|OK|both sizes and all panel combinations" >> "$CASE_OUT"; fi
