#!/bin/bash
# Only the test process and synthetic data are used. No Wine or game required.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/sil-mw19-nop.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
/usr/bin/clang -std=c11 -O2 -arch x86_64 -Wall -Wextra -Werror \
  "$root/tests/mw19-hot-nop.c" -o "$tmp/test"
"$tmp/test"
