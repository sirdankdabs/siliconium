#!/bin/bash
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/controller-support.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
swiftc "$root/app/Sources/Siliconium/ControllerDiagnostics.swift" "$root/tests/controller-support.swift" -o "$tmp/controller-support"
"$tmp/controller-support"
