#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc -j 6 Sources/Modules/*.swift Sources/UI/*.swift Sources/AppDelegate.swift tests/GuideScreens.swift -lsqlite3 -o "$tmp/guide"
MEA_TEST_ROOT="$tmp" "$tmp/guide"
