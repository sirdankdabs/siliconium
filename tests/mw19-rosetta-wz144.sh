#!/bin/bash
# Live Rosetta 2 x86_64 tests for Verdansk 1.44 Havok and Mem_Paged guards in
# kit/tools/mw19-rosetta-nop.c. No Wine or game files required.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/sil-mw19-wz144.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT

dylib="$tmp/libmw19-rosetta-nop-x86_64.dylib"
exe="$tmp/ModernWarfare.exe"

/usr/bin/clang -O2 -Wall -Wextra -Werror -dynamiclib -arch x86_64 \
  -mmacosx-version-min=15.0 \
  -install_name "@rpath/libmw19-rosetta-nop-x86_64.dylib" \
  -o "$dylib" "$root/kit/tools/mw19-rosetta-nop.c"

/usr/bin/clang -std=c11 -O2 -arch x86_64 -Wall -Wextra -Werror \
  "$root/tests/mw19-rosetta-wz144.c" -o "$exe"

run_case() {
  local label=$1 wz=$2 hk=$3 mp=$4 want_hk=$5 want_mp=$6
  local out_file="$tmp/out.log"
  local env_args=(
    "DYLD_INSERT_LIBRARIES=$dylib"
    "MW19_SKIP_TESS=0"
    "MW19_BINK_FIX=0"
    "MW19_FLUSH_FRAG_NAN=0"
    "MW19_HOT_NOP=0"
  )
  [ "$wz" != "UNSET" ] && env_args+=("SIL_IW8_WZ144=$wz")
  [ "$hk" != "UNSET" ] && env_args+=("MW19_HAVOK_GUARD=$hk")
  [ "$mp" != "UNSET" ] && env_args+=("MW19_MEMPAGED_GUARD=$mp")

  if ! env -u SIL_IW8_WZ144 -u MW19_HAVOK_GUARD -u MW19_MEMPAGED_GUARD \
    "${env_args[@]}" "$exe" "$want_hk" "$want_mp" >"$out_file" 2>&1; then
    cat "$out_file" >&2
    return 1
  fi
  cat "$out_file"
  if [ "$want_hk" = 1 ]; then
    grep -Fq "[mw19-rosetta] guarded wz144 Havok unloaded-shape raycast cleanly" "$out_file"
  else
    ! grep -Fq "guarded wz144 Havok" "$out_file"
  fi
  if [ "$want_mp" = 1 ]; then
    grep -Fq "[mw19-rosetta] recommitted wz144 Mem_Paged region 0x" "$out_file"
  else
    ! grep -Fq "recommitted wz144 Mem_Paged" "$out_file"
  fi
  echo "PASS $label"
}

run_case "SIL_IW8_WZ144=1 (both guards active)" 1 UNSET UNSET 1 1
run_case "SIL_IW8_WZ144=0 (inactive, 1.64/1.67 safe)" 0 UNSET UNSET 0 0
run_case "SIL_IW8_WZ144 unset (inactive, 1.64/1.67 safe)" UNSET UNSET UNSET 0 0
run_case "MW19_HAVOK_GUARD=0 opt-out" 1 0 1 0 1
run_case "MW19_MEMPAGED_GUARD=0 opt-out" 1 1 0 1 0
run_case "both opt-out under SIL_IW8_WZ144=1" 1 0 0 0 0
