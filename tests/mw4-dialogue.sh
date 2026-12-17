#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc app/MW4DialogueKeys/Detector.swift tests/mw4-dialogue.swift -o "$tmp/tiles"
"$tmp/tiles"
swiftc -target arm64-apple-macosx15.0 app/MW4DialogueKeys/*.swift -o "$tmp/keys"
rc=0
"$tmp/keys" --pid 0 2>/dev/null || rc=$?
test "$rc" = 2
echo 'PASS MW4 dialogue rejects invalid targets before accessing the screen'
