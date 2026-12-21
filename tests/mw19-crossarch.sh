#!/bin/bash
# Exercise launch policy without opening Wine, the display or a real game.
set -euo pipefail
kit=${KIT:-"$(cd "$(dirname "$0")/../kit" && pwd)"}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/mw19-graphics.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
sed -n \
  '/^mw19_macos_version() {/,/^}/p; /^mw19_macos_is_at_least_27_3() {/,/^}/p; /^mw19_gptk4_compare_4_0b4() {/,/^}/p; /^mw19_warn_gptk4_compat() {/,/^}/p; /^mw19_resolve_engine() {/,/^}/p; /^mw19_start_ca_wineserver() {/,/^}/p; /^mw19_stop_wineserver() {/,/^}/p; /^mw19_crossarch_metal() {/,/^}/p; /^mw19_rosetta_metal() {/,/^}/p' \
  "$kit/mw19.sh" > "$tmp/functions.sh"
. "$tmp/functions.sh"
mw19_has_gptk4_crossarch() { return 0; }
test "$(MW19_ENGINE=auto mw19_resolve_engine)" = rosetta
test "$(mw19_steam_mode=1 MW19_ENGINE=auto mw19_resolve_engine)" = crossarch
test "$(mw19_steam_mode=1 MW19_ENGINE=rosetta mw19_resolve_engine)" = rosetta
test "$(MW19_ENGINE=rosetta mw19_resolve_engine)" = rosetta
test "$(MW19_ENGINE=arm64 mw19_resolve_engine)" = crossarch
mw19_has_gptk4_crossarch() { return 1; }
test "$(mw19_steam_mode=1 MW19_ENGINE=auto mw19_resolve_engine)" = rosetta
test "$(MW19_ENGINE=crossarch mw19_resolve_engine)" = rosetta
echo 'PASS MW19 ARM64 selection, Steam CrossArch default, and Rosetta fallback'
(
  sed -n '/^die() {/p; /^mw19_crossarch_result() {/,/^}/p' "$kit/mw19.sh" > "$tmp/result.sh"
  . "$tmp/result.sh"
  name=20261216T175108-crossarch-16496.log
  for rc in 0 137 143; do
    mw19_crossarch_result "$rc" "$tmp/$name" D3DMetal-4.0b4 3 1
    test ! -e "$tmp/$name"
  done
  if (mw19_crossarch_result 66 "$tmp/$name" D3DMetal-4.0b4 3 1) 2>"$tmp/error"; then exit 1; fi
  grep -Fq 'Wine ARM64 CrossArch · D3DMetal-4.0b4 · Metal 3 · service at launch=RUNNING · exit=66' "$tmp/$name"
  grep -Fq "ERROR: Modern Warfare exited under Wine ARM64 (code 66)." "$tmp/error"
  grep -Fq "See logs/mw19/$name." "$tmp/error"
  echo 'Earlier Wine output' > "$tmp/$name"
  if (mw19_crossarch_result 7 "$tmp/$name" D3DMetal-4.0b4 4 0) 2>"$tmp/error"; then exit 1; fi
  grep -Fq 'Earlier Wine output' "$tmp/$name"
  grep -Fq 'Metal 4 · service at launch=unchecked · exit=7' "$tmp/$name"
  ! grep -Fq 'discord_game_sdk' "$tmp/error"
)
echo 'PASS MW19 ARM64 session log retains Wine output, startup state and game exit code'
(
  sed -n '/^mw19_crossarch_sc() {/,/^}/p; /^mw19_crossarch_service_ready() {/,/^}/p' "$kit/mw19.sh" > "$tmp/service.sh"
  . "$tmp/service.sh"
  home="$tmp"
  mkdir "$home/logs"
  log="$home/logs/mw19.log"
  sleep() { :; }
  fixture_wine() {
    test "$1:$3:$WINEDEBUG" = sc:example:-all,err+sc || return 1
    # A daemon can keep sc's stderr open long after its parent exits.
    test -f /dev/fd/2 || return 1
    echo "$2" >> "$tmp/calls"
    local n response
    n=$(awk 'END {print NR}' "$tmp/calls")
    response=$(sed -n "${n}p" "$tmp/replies")
    case "$response" in
      missing) echo '012c:err:sc:query_service failed to open service 1060' >&2; return 36 ;;
      created) test "$*" = 'sc create example type= kernel start= demand binPath= C:\foo.sys'; return ;;
      timeout) echo '012c:err:sc:wmain failed to start service 1053' >&2; return 29 ;;
      denied) echo '012c:err:sc:query_service failed to open service 5' >&2; return 5 ;;
      wrong) printf 'SERVICE_NAME: another\r\nSTATE : 4 RUNNING\r\n'; return ;;
      ambiguous) printf 'STATE : 1 STOPPED\r\n'; response='4 RUNNING' ;;
      error) printf 'SERVICE_NAME: example\r\nSTATE : 4 RUNNING\r\n'; return 1 ;;
    esac
    printf 'SERVICE_NAME: example\r\n        TYPE : 1  \r\n        STATE              : %s\r\n' "$response"
    printf '        WIN32_EXIT_CODE    : 0  (0x0)\r\n        SERVICE_EXIT_CODE  : 0  (0x0)\r\n        WAIT_HINT : 0x2710\r\n'
  }
  check_service() {
    local expected=$1 calls=$2 rc=0
    shift 2
    printf '%s\n' "$@" > "$tmp/replies"
    : > "$tmp/calls"
    : > "$log"
    mw19_crossarch_service_ready fixture_wine example 'C:\foo.sys' || rc=$?
    test "$rc" = "$expected"
    test "$(paste -sd ' ' "$tmp/calls")" = "$calls"
    test "$(awk 'END {print NR}' "$log")" = "$(awk 'END {print NR}' "$tmp/calls")"
    ! compgen -G "$home/logs/.mw19-sc.*" >/dev/null || return 1
  }
  running='4  RUNNING' pending='2  START_PENDING' stopped='1  STOPPED'
  check_service 0 query "$running"
  check_service 0 'query query' "$pending" "$running"
  check_service 0 'query create start query' missing created "$running" "$running"
  check_service 0 'query start query query' "$stopped" "$pending" "$pending" "$running"
  check_service 1 'query start query query query' "$stopped" timeout "$stopped" "$stopped" "$stopped"
  grep -q 'sc start example rc=29 .*failed to start service 1053' "$log"
  grep -q 'state=STOPPED WIN32_EXIT_CODE=0 SERVICE_EXIT_CODE=0 WAIT_HINT=0x2710' "$log"
  check_service 1 'query start query' "$stopped" "$running" denied
  check_service 1 'query create' missing denied
  # A pending service must time out after ten polls without a second start.
  polls=query replies=("$pending")
  for _ in {1..10}; do
    polls="$polls query"
    replies+=("$pending")
  done
  check_service 1 "$polls" "${replies[@]}"
  for response in denied wrong ambiguous error '1 RUNNING' ''; do
    check_service 1 query "$response"
  done
)
echo 'PASS MW19 verifies ARM64 service state, bounded retries and native sc errors'
unset MW19_D3DM_MTL4 MW19_D3DM_FAST_IR MW19_FAST_IR MW19_D3DM_BOUNDS_CHECK MW19_D3DM_SAMPLE_NAN_TO_ZERO \
  MW19_D3DM_FLUSH_POS_INF_TO_NAN MW19_D3DM_POSITION_INVARIANCE MW19_FLUSH_FRAG_NAN MW19_D3DM_EXE_OVERRIDE \
  MW19_MAX_DRAWABLES MW19_CA_DRAWABLES MW19_AIR_DISCARD_NORETURN MW19_METALFE_REASSOCIATE MW19_AGX3_HOIST MW19_OS_BUILD
check_metal() {
  local want=$1 want_suffix=$2 want_ov=${3:-}
  (
    mw19_crossarch_metal
    local got="$D3DM_MTL4:$WINE_METAL_MAX_DRAWABLES:$D3DM_BOUNDS_CHECK:$D3DM_SAMPLE_NAN_TO_ZERO:$D3DM_FLUSH_POS_INF_TO_NAN:$D3DM_POSITION_INVARIANCE:$flush_frag_nan"
    test "$got" = "$want"
    test "$DIRHELPER_USER_DIR_SUFFIX" = "$want_suffix"
    if [ -n "$want_ov" ]; then
      test "$D3DM_EXE_OVERRIDE" = "$want_ov"
    fi
  )
}
export MW19_OS_BUILD=26C62
chip_gen=1 mem_gb=16 pcores=8 gpu_cores=16
check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.os26C62 gotg.exe
MW19_CA_DRAWABLES=2 check_metal 0:2:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.os26C62 gotg.exe
MW19_CA_DRAWABLES=2 MW19_MAX_DRAWABLES=3 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.os26C62 gotg.exe
MW19_CA_DRAWABLES=4 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.os26C62 gotg.exe
MW19_D3DM_MTL4=1 MW19_MAX_DRAWABLES=2 check_metal 1:2:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl1.bc1.nan11.pi1.fnf1.os26C62 gotg.exe
MW19_D3DM_FAST_IR=1 MW19_D3DM_BOUNDS_CHECK=1 check_metal 0:3:1:0:0:0:0 io.siliconium.mw19.crossarch.mtl0.bc1.nan00.pi0.fnf0.os26C62 MW19-Siliconium-CA
MW19_FAST_IR=1 check_metal 0:3:0:0:0:0:0 io.siliconium.mw19.crossarch.mtl0.bc0.nan00.pi0.fnf0.os26C62 MW19-Siliconium-CA
MW19_D3DM_FLUSH_POS_INF_TO_NAN=0 MW19_D3DM_SAMPLE_NAN_TO_ZERO=0 check_metal 0:3:1:0:0:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan00.pi1.fnf1.os26C62 gotg.exe
# M10: position invariance & fragment-NaN/profile selection must never share cache namespaces
MW19_D3DM_POSITION_INVARIANCE=0 check_metal 0:3:1:1:1:0:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi0.fnf1.os26C62 gotg.exe
MW19_FLUSH_FRAG_NAN=0 check_metal 0:3:1:1:1:1:0 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf0.os26C62 MW19-Siliconium-CA
MW19_D3DM_POSITION_INVARIANCE=0 MW19_FLUSH_FRAG_NAN=0 check_metal 0:3:1:1:1:0:0 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi0.fnf0.os26C62 MW19-Siliconium-CA
MW19_D3DM_EXE_OVERRIDE=custom.exe check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.ovcustomexe_464de0.os26C62 custom.exe
MW19_D3DM_POSITION_INVARIANCE=0 MW19_D3DM_EXE_OVERRIDE=custom.exe check_metal 0:3:1:1:1:0:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi0.ovcustomexe_464de0.os26C62 custom.exe
AIR_DISCARD_FRAGMENT_NORETURN=1 METALFE_EARLY_REASSOCIATE=1 LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF=1 \
  check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.os26C62 gotg.exe
MW19_AGX3_HOIST=1 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.hoist1.os26C62 gotg.exe
MW19_METALFE_REASSOCIATE=1 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.reassoc1.os26C62 gotg.exe
MW19_AIR_DISCARD_NORETURN=1 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.air1.os26C62 gotg.exe
MW19_OS_BUILD='../26C62-beta' check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.os26C62beta gotg.exe
MW19_OS_BUILD='' check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1 gotg.exe
chip_gen=2
check_metal 0:2:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.os26C62 gotg.exe
MW19_CA_DRAWABLES=3 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.os26C62 gotg.exe
echo 'PASS MW19 CrossArch Metal 3, shader defaults, M1 Pro drawables, .pi/.fnf/.ov/.air1/.reassoc1/.hoist1/.os<build> isolation and overrides'

check_rosetta() {
  local macos=$1 want=$2 want_suffix=$3
  (
    mw19_macos_major() { echo "$macos"; }
    export D3DM_EXE_OVERRIDE=stale.exe
    mw19_rosetta_metal
    local got="$D3DM_MTL4:$WINE_METAL_MAX_DRAWABLES:$D3DM_BOUNDS_CHECK:$D3DM_SAMPLE_NAN_TO_ZERO:$D3DM_FLUSH_POS_INF_TO_NAN:$D3DM_POSITION_INVARIANCE:$MW19_FLUSH_FRAG_NAN"
    test "$got" = "$want"
    test -z "${D3DM_EXE_OVERRIDE+x}"
    test "$DIRHELPER_USER_DIR_SUFFIX" = "$want_suffix"
  )
}
chip_gen=1
check_rosetta 27 1:2:0:0:0:1:1 io.siliconium.mw19.rosetta.mtl1.bc0.nan00.pi1.fnf1.os26C62
check_rosetta 26 0:2:0:0:0:1:1 io.siliconium.mw19.rosetta.mtl0.bc0.nan00.pi1.fnf1.os26C62
MW19_D3DM_BOUNDS_CHECK=1 check_rosetta 27 1:2:1:0:0:1:1 io.siliconium.mw19.rosetta.mtl1.bc1.nan00.pi1.fnf1.os26C62
for gen in 2 3 5; do
  chip_gen=$gen
  check_rosetta 27 1:2:1:1:1:1:1 io.siliconium.mw19.rosetta.mtl1.bc1.nan11.pi1.fnf1.os26C62
done
chip_gen=2
MW19_D3DM_FAST_IR=1 check_rosetta 27 1:2:0:0:0:0:0 io.siliconium.mw19.rosetta.mtl1.bc0.nan00.pi0.fnf0.os26C62
MW19_FAST_IR=1 check_rosetta 27 1:2:0:0:0:0:0 io.siliconium.mw19.rosetta.mtl1.bc0.nan00.pi0.fnf0.os26C62
# M10: Rosetta position invariance & fragment-NaN flush combinations produce distinct namespaces
MW19_D3DM_POSITION_INVARIANCE=0 check_rosetta 27 1:2:1:1:1:0:1 io.siliconium.mw19.rosetta.mtl1.bc1.nan11.pi0.fnf1.os26C62
MW19_FLUSH_FRAG_NAN=0 check_rosetta 27 1:2:1:1:1:1:0 io.siliconium.mw19.rosetta.mtl1.bc1.nan11.pi1.fnf0.os26C62
MW19_D3DM_POSITION_INVARIANCE=0 MW19_FLUSH_FRAG_NAN=0 check_rosetta 27 1:2:1:1:1:0:0 io.siliconium.mw19.rosetta.mtl1.bc1.nan11.pi0.fnf0.os26C62
MW19_AIR_DISCARD_NORETURN=1 check_rosetta 27 1:2:1:1:1:1:1 io.siliconium.mw19.rosetta.mtl1.bc1.nan11.pi1.fnf1.air1.os26C62
MW19_METALFE_REASSOCIATE=1 check_rosetta 27 1:2:1:1:1:1:1 io.siliconium.mw19.rosetta.mtl1.bc1.nan11.pi1.fnf1.reassoc1.os26C62
MW19_AGX3_HOIST=1 check_rosetta 27 1:2:1:1:1:1:1 io.siliconium.mw19.rosetta.mtl1.bc1.nan11.pi1.fnf1.hoist1.os26C62
AIR_DISCARD_FRAGMENT_NORETURN=1 check_rosetta 27 1:2:1:1:1:1:1 io.siliconium.mw19.rosetta.mtl1.bc1.nan11.pi1.fnf1.os26C62
MW19_OS_BUILD='' check_rosetta 27 1:2:1:1:1:1:1 io.siliconium.mw19.rosetta.mtl1.bc1.nan11.pi1.fnf1
unset MW19_OS_BUILD
echo 'PASS MW19 Rosetta M1 preservation, M2+/M3+/M5+ shader guards, .pi/.fnf/.air1/.reassoc1/.hoist1/.os<build> isolation and fast-IR opt-out'

# Verify GPTK 4 version and ABI mismatch warnings on macOS 27.3+.
(
  warn_log="$tmp/mw19-warn.log"
  test "$(mw19_gptk4_compare_4_0b4 D3DMetal-4.0b3)" = older
  test "$(mw19_gptk4_compare_4_0b4 D3DMetal-4.0b4)" = exact
  test "$(mw19_gptk4_compare_4_0b4 D3DMetal-4.0b5)" = newer
  test "$(mw19_gptk4_compare_4_0b4 D3DMetal-4.0)" = newer
  : > "$warn_log"
  MW19_MACOS_VERSION=27.2.1 mw19_warn_gptk4_compat D3DMetal-4.0b3 "$warn_log" 0 ""
  test ! -s "$warn_log"
  MW19_MACOS_VERSION=27.3 mw19_warn_gptk4_compat D3DMetal-4.0b3 "$warn_log" 0 ""
  grep -Fq 'older than D3DMetal-4.0b4 on macOS 27.3' "$warn_log"
  : > "$warn_log"
  MW19_MACOS_VERSION=27.3 mw19_warn_gptk4_compat D3DMetal-4.0b4 "$warn_log" 1 ""
  test ! -s "$warn_log"
  MW19_MACOS_VERSION=27.3 mw19_warn_gptk4_compat D3DMetal-4.0b5 "$warn_log" 1 ""
  grep -Fq 'ARM64EC ABI gate fell back to standard (GPTK 4=D3DMetal-4.0b5' "$warn_log"
  : > "$warn_log"
  MW19_MACOS_VERSION=27.3 mw19_warn_gptk4_compat D3DMetal-4.0 "$warn_log" 1 ""
  grep -Fq 'ARM64EC ABI gate fell back to standard (GPTK 4=D3DMetal-4.0' "$warn_log"
)
echo 'PASS MW19 GPTK 4 version and ARM64EC ABI mismatch warnings on macOS 27.3+'

# Verify CrossArch wineserver msync shim wrapper and bounded -w / -k9 stop.
(
  kit_real="$kit/mw19.sh"
  fake_kit="$tmp/ws-kit"
  mkdir -p "$fake_kit/payload/mw4"
  touch "$fake_kit/payload/mw4/libmw4-msync-vmmap.dylib"
  ws_log="$tmp/ws-calls"
  export WS_CALLS="$ws_log"
  fake_ws_fn() {
    printf '%s|%s|%s\n' "$*" "${DYLD_INSERT_LIBRARIES:-}" "${MW4_MSYNC_LOG:-}" >> "$WS_CALLS"
  }
  fake_ws="$tmp/fake-wineserver"
  cat > "$fake_ws" <<'WS'
#!/bin/bash
printf '%s\n' "$*" >> "$WS_CALLS"
if [ "${1:-}" = "-w" ] && [ "${WS_HANG:-0}" = 1 ]; then
  sleep 10
fi
WS
  chmod +x "$fake_ws"
  kit="$fake_kit" WINESERVER=fake_ws_fn
  : > "$ws_log"
  mw19_start_ca_wineserver "$tmp/ws-out.log"
  MW19_MSYNC_FIX=0 mw19_start_ca_wineserver "$tmp/ws-out.log"
  grep -Fxq -- "-p60|$fake_kit/payload/mw4/libmw4-msync-vmmap.dylib|1" "$ws_log"
  grep -Fxq -- "-p60||" "$ws_log"
  : > "$ws_log"
  sleep() { :; }
  WS_HANG=1 mw19_stop_wineserver "$fake_ws"
  grep -Fxq -- "-k" "$ws_log"
  grep -Fxq -- "-w" "$ws_log"
  grep -Fxq -- "-k9" "$ws_log"
  # Verify CrossArch wineboot does NOT pre-start wineserver (avoids services.exe error 267),
  # while regedit and game launch invoke mw19_start_ca_wineserver.
  awk '
    /^mw19_launch_crossarch\(\)/ { in_ca = 1 }
    /^mw19_launch\(\)/ { in_ca = 0 }
    in_ca && /wineboot --init/ { ok_boot = (prev !~ /mw19_start_ca_wineserver/) }
    in_ca && /regedit/ { ok_reg = (prev ~ /mw19_start_ca_wineserver/) }
    in_ca && /mw19_start_ca_wineserver|wineboot --init|regedit/ { prev = $0 }
    END { exit !(ok_boot && ok_reg) }
  ' "$kit_real"
)
echo 'PASS MW19 CrossArch clean wineboot --init, msync shim on regedit/launch, and bounded -k9 stop'
. "$kit/tools/iw8-crossarch-abi.sh"
eng="$tmp/engine"
mkdir -p "$eng/lib/wine/aarch64-windows"
touch "$eng/lib/wine/aarch64-windows/"{ntdll,libcrossarchitecture}.dll
mkdir -p "$eng/lib/wine/aarch64-unix" "$eng/lib/external/CrossArchitecture.framework"
touch "$tmp/mw" "$tmp/mw_steam" "$tmp/wz" "$tmp/wz138" "$eng/lib/wine/aarch64-unix/libcrossarchitecture.so" "$eng/lib/external/CrossArchitecture.framework/CrossArchitecture"
sil_digest_file() {
  case "${1##*/}" in
    ntdll.dll) echo "${wine_override:-a05f032e31980a075d7dad18b6b33132ef88fcdf21124ea89ca7048591d03208}" ;;
    libcrossarchitecture.dll) echo ac9f3084ebac6506b8712608d78b3bb4afe198edd393106d74df9a09ba3d8144 ;;
    mw) echo f2db05ac8b69e6a4042c896a8cabe03b3074e2df72cf610de606b76f6bdd192a ;;
    mw_steam) echo f9d5ea88b4537e2e5eb4ada4f678362e5689698e7a76bd0ea80c74fe15dd9b8b ;;
    wz) echo 742af29b060f94c3ff22b8c638455f927721836aee4c6b80f3525c2e633db997 ;;
    wz138) echo da42a3b63632a3cfb1a111044e800c1c436a581bdac1cc2ca2e2885d4711a3e8 ;;
    libcrossarchitecture.so) echo 66bbc0c74a120be7dd4b15f42e73508127dfedfd0dd72deb0d104e817f9d1a33 ;;
    CrossArchitecture) echo "${override:-124d02333d0f2dc4c282f6791e7dd0561fd3bd3101ebbdd2863866ba86efe0c9}" ;;
  esac
}
test "$(sil_iw8_crossarch_abi mw167 "$tmp/mw" "$eng")" = mw167
test "$(sil_iw8_crossarch_abi mw167 "$tmp/mw_steam" "$eng")" = mw167
test "$(wine_override=4b8ce816a6bd1d9845366104b3f49fbc7749d019a1976876cbdc24dbec1fe8ac sil_iw8_crossarch_abi mw167 "$tmp/mw" "$eng")" = mw167
test "$(wine_override=4b8ce816a6bd1d9845366104b3f49fbc7749d019a1976876cbdc24dbec1fe8ac sil_iw8_crossarch_abi mw167 "$tmp/mw_steam" "$eng")" = mw167
test -z "$(override=changed sil_iw8_crossarch_abi mw167 "$tmp/mw_steam" "$eng")"
test "$(sil_iw8_crossarch_abi wz144 "$tmp/wz" "$eng")" = wz144
test "$(sil_iw8_crossarch_abi wz138 "$tmp/wz138" "$eng")" = wz138
test -z "$(sil_iw8_crossarch_abi wz138 "$tmp/wz" "$eng")"
test -z "$(sil_iw8_crossarch_abi wz144 "$tmp/wz138" "$eng")"
test -z "$(sil_iw8_crossarch_abi wz144 "$tmp/mw" "$eng")"
test -z "$(sil_iw8_crossarch_abi wz164 "$tmp/wz" "$eng")"
test -z "$(override=changed sil_iw8_crossarch_abi mw167 "$tmp/mw" "$eng")"
test -z "$(override=changed sil_iw8_crossarch_abi wz138 "$tmp/wz138" "$eng")"
test -z "$(wine_override=changed sil_iw8_crossarch_abi wz144 "$tmp/wz" "$eng")"
test -z "$(wine_override=changed sil_iw8_crossarch_abi wz138 "$tmp/wz138" "$eng")"
# Verify wz138 enables only Tier B universal boundary & IW8-Mod mic behavior, never mw167 single-step or wz144 guards.
grep -Fq '!strcmp(abi, "wz138")' "$kit/tools/mw19-crossarch-nop.c"
grep -Fq 'strcasecmp(abi, "wz138") == 0' "$kit/tools/mw19-crossarch-nop.c"
grep -Fq 'g_ss_enabled = abi && !strcmp(abi, "mw167")' "$kit/tools/mw19-crossarch-nop.c"
grep -Fq 'g_wz144_havok_guard = abi && !strcmp(abi, "wz144")' "$kit/tools/mw19-crossarch-nop.c"
grep -Fq 'g_wz144_mempaged_guard = abi && !strcmp(abi, "wz144")' "$kit/tools/mw19-crossarch-nop.c"
rm "$eng/lib/wine/aarch64-windows/libcrossarchitecture.dll"
test -z "$(sil_iw8_crossarch_abi mw167 "$tmp/mw" "$eng")"
test -z "$(sil_iw8_crossarch_abi wz138 "$tmp/wz138" "$eng")"
test -z "$(sil_iw8_crossarch_abi mw167 "$tmp/mw" "$tmp/missing")"
echo 'PASS exact runtime and build selection (mw167, wz144, wz138), no Caldera opt-in'

# Verify MW19 MetalFX DLL guard, pre-Metal rc=134 abort detector, controller drivers, and stop restore order.
(
  sed -n '/^mw19_has_metalfx_dll() {/,/^}/p; /^mw19_pre_metal_ca_abort() {/,/^}/p; /^mw19_stop() {/,/^}/p' "$kit/mw19.sh" > "$tmp/extra.sh"
  . "$tmp/extra.sh"
  gdir="$tmp/g4" s32="$tmp/s32"
  mkdir -p "$gdir/wine/aarch64-windows" "$s32"
  if mw19_has_metalfx_dll aarch64-windows "$gdir" "$s32"; then exit 1; fi
  printf 'x' > "$gdir/wine/aarch64-windows/nvngx-on-metalfx.dll"
  printf 'x' > "$s32/nvngx.dll"
  printf 'x' > "$s32/_nvngx.dll"
  mw19_has_metalfx_dll aarch64-windows "$gdir" "$s32"

  printf 'assertion failed: ThreadContextRegisterState.cpp:395\n' > "$tmp/pre.log"
  mw19_pre_metal_ca_abort "$tmp/pre.log"
  printf '[D3DMetal: init]\nThreadContextRegisterState.cpp:395\n' > "$tmp/post.log"
  if mw19_pre_metal_ca_abort "$tmp/post.log"; then exit 1; fi

  home="$tmp/mw19-home"
  mw19_ca_prefix="$home/prefix-mw19-crossarch"
  mw19_prefix="$home/prefix-mw19-native"
  mw19_ca_engine="$home/cache/mw19-crossarch-engine"
  mw19_engine="$home/cache/mw19-engine"
  mkdir -p "$home/logs" "$mw19_ca_prefix" "$mw19_ca_engine/bin"
  ord="$tmp/mw19-stop-order"
  : > "$ord"
  cat > "$tmp/dm" <<SH
#!/bin/bash
printf 'dm:%s\n' "\$*" >> "$ord"
SH
  cat > "$mw19_ca_engine/bin/wineserver" <<SH
#!/bin/bash
printf 'ws:%s\n' "\$*" >> "$ord"
SH
  chmod +x "$tmp/dm" "$mw19_ca_engine/bin/wineserver"
  SIL_DISPLAYMODE_BIN="$tmp/dm" mw19_stop
  dm_ln=$(grep -n '^dm:restore$' "$ord" | head -n1 | cut -d: -f1)
  ws_ln=$(grep -n '^ws:-k$' "$ord" | head -n1 | cut -d: -f1)
  test -n "$dm_ln" && test -n "$ws_ln" && test "$dm_ln" -lt "$ws_ln"
  grep -q 'winebus\.sys winehid\.sys hidclass\.sys hidparse\.sys' "$kit/mw19.sh"
)
echo 'PASS MW19 MetalFX guard, pre-Metal abort check, controller driver sync, and stop restore order'

# Verify libmw19-crossarch-arm64.dylib CoreAudio eCapture guard + SIL_MIC_CAPTURE=0 override
# (preserves Invariant #4: IW8-Mod MP voice ON by default when SIL_MIC_CAPTURE is unset/1)
mw19_dylib="$kit/payload/mw19/libmw19-crossarch-arm64.dylib"
if [ -f "$mw19_dylib" ]; then
  mkdir -p "$tmp/mw19_ca_ok"
  cat > "$tmp/fake_mw19_ca.S" <<'EOF'
.text
.p2align 4
.globl _fake_mw19_get_ep
_fake_mw19_get_ep:
    .rept 15
        nop
    .endr
    ldr w8, [x0]
    cbz w8, .Lmw19_ca_ren
    cmp w8, #1
    b.ne .Lmw19_ca_err
    mov w9, #2
    str w9, [x0, #0x18]
    str wzr, [x0, #0x14]
    mov w0, #0
    ret
.Lmw19_ca_ren:
    mov w9, #3
    str w9, [x0, #0x18]
    str wzr, [x0, #0x14]
    mov w0, #0
    ret
.Lmw19_ca_err:
    mov w9, #1
    str w9, [x0, #0x14]
    mov w0, #0
    ret
.section __DATA_CONST,__const
.p2align 3
.globl ___wine_unix_call_funcs
___wine_unix_call_funcs:
    .quad 0, 0, 0, 0, _fake_mw19_get_ep, 0
EOF
  clang -arch arm64 -dynamiclib -mmacosx-version-min=15.0 -install_name "@rpath/winecoreaudio.so" \
    -o "$tmp/mw19_ca_ok/winecoreaudio.so" "$tmp/fake_mw19_ca.S"
  codesign -fs - "$tmp/mw19_ca_ok/winecoreaudio.so" >/dev/null 2>&1
  cat > "$tmp/mw19_ca_probe.c" <<'EOF'
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
typedef unsigned int (*unix_fn)(void *);
typedef struct { uint32_t flow, pad; void *endpoints; uint32_t size, result, num, default_idx; } Params;
int main(void) {
    void *h = dlopen(getenv("FAKE_CA"), RTLD_NOW);
    if (!h) return 11;
    unix_fn *tbl = (unix_fn *)dlsym(h, "__wine_unix_call_funcs");
    if (!tbl || !tbl[4]) return 12;
    Params cap = { .flow = 1, .result = 0xdeadbeefU, .num = 99 };
    Params ren = { .flow = 0, .result = 0xdeadbeefU, .num = 99 };
    unsigned int rc_c = tbl[4](&cap), rc_r = tbl[4](&ren);
    printf("CA cap_rc=%u cap_hr=0x%x cap_num=%u ren_rc=%u ren_hr=0x%x ren_num=%u\n",
           rc_c, cap.result, cap.num, rc_r, ren.result, ren.num);
    return 0;
}
EOF
  clang -arch arm64 -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0 -o "$tmp/mw19_ca_probe" "$tmp/mw19_ca_probe.c"
  codesign -fs - "$tmp/mw19_ca_probe" >/dev/null 2>&1
  mw19_ca_check() {
    local want_cap="$1"; shift
    local out
    out=$(env "$@" FAKE_CA="$tmp/mw19_ca_ok/winecoreaudio.so" DYLD_INSERT_LIBRARIES="$mw19_dylib" \
      "$tmp/mw19_ca_probe" 'C:\mw19\ModernWarfare.exe' 2>&1)
    echo "$out" | grep -q "CA cap_rc=0 cap_hr=0x0 cap_num=$want_cap ren_rc=0 ren_hr=0x0 ren_num=3" \
      || { echo "FAIL: MW19 CA check expected cap=$want_cap ($*), got: $out" >&2; exit 1; }
  }
  # MW19 SP: suppressed by default; MW19_MIC_CAPTURE=1 enables unless SIL_MIC_CAPTURE=0
  mw19_ca_check 0 SIL_REFLEX_APP=mw19
  mw19_ca_check 2 SIL_REFLEX_APP=mw19 MW19_MIC_CAPTURE=1
  mw19_ca_check 2 SIL_REFLEX_APP=mw19 MW19_MIC_CAPTURE=1 SIL_MIC_CAPTURE=1
  mw19_ca_check 0 SIL_REFLEX_APP=mw19 MW19_MIC_CAPTURE=1 SIL_MIC_CAPTURE=0
  # IW8-Mod MP (wz144 & wz138): voice ON by default (Invariant #4); IW8MOD_MIC_CAPTURE=0 or SIL_MIC_CAPTURE=0 suppresses
  mw19_ca_check 2 SIL_REFLEX_APP=iw8mod
  mw19_ca_check 2 SIL_IW8_CA_ABI=wz138
  mw19_ca_check 2 SIL_REFLEX_APP=iw8mod SIL_MIC_CAPTURE=1
  mw19_ca_check 0 SIL_REFLEX_APP=iw8mod IW8MOD_MIC_CAPTURE=0
  mw19_ca_check 0 SIL_REFLEX_APP=iw8mod SIL_MIC_CAPTURE=0
  mw19_ca_check 0 SIL_IW8_CA_ABI=wz138 SIL_MIC_CAPTURE=0
  echo 'PASS MW19 & IW8-Mod CoreAudio eCapture guard (IW8-Mod default MP voice ON preserved, SIL_MIC_CAPTURE=0 force-suppress)'
fi

# Verify MW2019 Steam Library mode: driver selection (brynhildr.sys & Randgrid.sys),
# Steam prefix bridge (symlinks, MachineGuid, HKCU Valve\Steam sync, ActiveProcess reset,
# signed-out clearing, cache hit, prefix-steam preservation), and mw19_stop Steam prefixes.
(
  sed -n \
    '/^die() {/p; /^step() {/p; /^mw19_find_file_ci() {/,/^}/p; /^mw19_detect_driver_name_explicit() {/,/^}/p; /^mw19_select_driver() {/,/^}/p; /^mw19_detect_driver_name() {/,/^}/p; /^mw19_start_ca_wineserver() {/,/^}/p; /^mw19_stop_wineserver() {/,/^}/p; /^mw19_steam_prepare_prefix() {/,/^}/p; /^mw19_stop() {/,/^}/p' \
    "$kit/mw19.sh" > "$tmp/steam-mw19.sh"
  . "$kit/tools/dx12-common.sh"
  . "$tmp/steam-mw19.sh"

  # 1. Driver selection & service name detection (Steam 1.67, Randgrid, and dual-driver folders)
  d_steam="$tmp/drv-steam"
  mkdir -p "$d_steam"
  touch "$d_steam/brynhildr.sys" "$d_steam/steam_api64.dll"
  printf '"InstallScript" { "Run Process" { "service" "atvi-brynhildr_steam_iw8" } }\n' > "$d_steam/InstallScript_2000950.VDF"
  test "$(mw19_select_driver "$d_steam")" = "$d_steam/brynhildr.sys"
  test "$(mw19_detect_driver_name "$d_steam" brynhildr.sys)" = "atvi-brynhildr_steam_iw8"

  d_rand="$tmp/drv-rand"
  mkdir -p "$d_rand"
  touch "$d_rand/Randgrid.sys"
  test "$(mw19_select_driver "$d_rand")" = "$d_rand/Randgrid.sys"
  test "$(mw19_detect_driver_name "$d_rand" Randgrid.sys)" = "atvi-randgrid_sr"

  d_both_rand="$tmp/drv-both-rand"
  mkdir -p "$d_both_rand"
  touch "$d_both_rand/brynhildr.sys" "$d_both_rand/Randgrid.sys"
  printf 'dummy\0atvi-randgrid_sr\0dummy' > "$d_both_rand/bootstrap.data.bin"
  test "$(mw19_select_driver "$d_both_rand")" = "$d_both_rand/Randgrid.sys"
  test "$(mw19_detect_driver_name "$d_both_rand" Randgrid.sys)" = "atvi-randgrid_sr"

  d_both_bryn="$tmp/drv-both-bryn"
  mkdir -p "$d_both_bryn"
  touch "$d_both_bryn/brynhildr.sys" "$d_both_bryn/Randgrid.sys"
  printf 'dummy\0atvi-brynhildr_steam_iw8\0dummy' > "$d_both_bryn/bootstrap.data.bin"
  test "$(mw19_select_driver "$d_both_bryn")" = "$d_both_bryn/brynhildr.sys"
  test "$(mw19_detect_driver_name "$d_both_bryn" brynhildr.sys)" = "atvi-brynhildr_steam_iw8"

  # 2. Steam prefix bridge (symlinks + DPAPI MachineGuid + HKCU Valve\Steam + signed-out sync)
  home="$tmp/steam-bridge-home"
  src_pfx="$home/prefix-steam"
  dst_pfx="$home/prefix-mw19-steam-native"
  ext_drv="$tmp/fake-ext-drive"
  mkdir -p "$home/logs" "$ext_drv" \
    "$src_pfx/drive_c/Program Files (x86)/Steam/config" \
    "$src_pfx/drive_c/Program Files (x86)/Common Files/Steam" \
    "$src_pfx/drive_c/users/crossover/AppData/Local/Steam" \
    "$src_pfx/dosdevices" \
    "$dst_pfx/drive_c/users/player1" \
    "$dst_pfx/dosdevices"
  printf 'steam-exe\n' > "$src_pfx/drive_c/Program Files (x86)/Steam/Steam.exe"
  printf 'steam-svc\n' > "$src_pfx/drive_c/Program Files (x86)/Common Files/Steam/steamservice.exe"
  printf 'refresh-token\n' > "$src_pfx/drive_c/users/crossover/AppData/Local/Steam/local.vdf"
  ln -s "$ext_drv" "$src_pfx/dosdevices/e:"
  cat > "$src_pfx/system.reg" <<'SYSREG'
WINE REGISTRY Version 2

[Software\\Microsoft\\Cryptography] 1700000000
"MachineGuid"="11111111-2222-3333-4444-555555555555"

[Software\\Wow6432Node\\Valve\\Steam] 1700000000
"InstallPath"="C:\\Program Files (x86)\\Steam"

[Software\\Wow6432Node\\Valve\\SteamService] 1700000000
"installpath_default"="C:\\Program Files (x86)\\Steam"
"Version"=hex(b):22,ed,22,6b,00,00,00,00

[System\\ControlSet001\\Services\\Steam Client Service] 1700000000
"DisplayName"="Steam Client Service"
"ImagePath"=str(2):"\"C:\\Program Files (x86)\\Common Files\\Steam\\steamservice.exe\" /RunAsService"
"Start"=dword:00000003
"Type"=dword:00000010

[Software\\Wine\\Drives] 1700000000
"e:"="hd"
SYSREG
  cat > "$src_pfx/user.reg" <<'USRREG'
WINE REGISTRY Version 2

[Software\\Valve\\Steam] 1700000000
"AutoLoginUser"="testplayer"
"RememberPassword"=dword:00000001
"Language"="english"
"RunningAppID"=dword:00001234

[Software\\Valve\\Steam\\ActiveProcess] 1700000000
"ActiveUser"=dword:00009999
"pid"=dword:00004321
USRREG
  cp "$src_pfx/system.reg" "$tmp/src-sys.orig"
  cp "$src_pfx/user.reg" "$tmp/src-usr.orig"

  fake_wine="$tmp/fake-steam-wine"
  fake_ws="$tmp/fake-steam-ws"
  reg_calls="$tmp/steam-reg-calls"
  captured_reg="$tmp/captured-steam.reg"
  cat > "$fake_wine" <<WINE
#!/bin/bash
printf '%s\n' "\$*" >> "$reg_calls"
cp "\$WINEPREFIX/drive_c/mw19-steam-sync.reg" "$captured_reg"
exit 0
WINE
  cat > "$fake_ws" <<'WS'
#!/bin/bash
exit 0
WS
  chmod +x "$fake_wine" "$fake_ws"
  : > "$reg_calls"

  mw19_steam_prepare_prefix "$dst_pfx" rosetta "$fake_wine" "$fake_ws" "$home/logs/mw19-steam-wineboot.log"
  test -L "$dst_pfx/drive_c/Program Files (x86)/Steam"
  test "$(readlink "$dst_pfx/drive_c/Program Files (x86)/Steam")" = "$src_pfx/drive_c/Program Files (x86)/Steam"
  test -L "$dst_pfx/drive_c/Program Files (x86)/Common Files/Steam"
  test "$(readlink "$dst_pfx/drive_c/Program Files (x86)/Common Files/Steam")" = "$src_pfx/drive_c/Program Files (x86)/Common Files/Steam"
  test -L "$dst_pfx/drive_c/users/player1/AppData/Local/Steam"
  test "$(readlink "$dst_pfx/drive_c/users/player1/AppData/Local/Steam")" = "$src_pfx/drive_c/users/crossover/AppData/Local/Steam"
  test -L "$dst_pfx/dosdevices/e:"
  test "$(readlink "$dst_pfx/dosdevices/e:")" = "$ext_drv"
  test ! -e "$dst_pfx/drive_c/mw19-steam-sync.reg"
  test "$(wc -l < "$reg_calls")" -eq 1
  grep -Fq '"MachineGuid"="11111111-2222-3333-4444-555555555555"' "$captured_reg"
  grep -Fq '[HKEY_LOCAL_MACHINE\Software\Wow6432Node\Valve\SteamService]' "$captured_reg"
  grep -Fq '[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\Steam Client Service]' "$captured_reg"
  grep -Fq '"ImagePath"=hex(2):22,00,43,00,3a,00,5c,00' "$captured_reg"
  ! grep -Fq 'str(2):' "$captured_reg"
  grep -Fq '"e:"="hd"' "$captured_reg"
  grep -Fq '"AutoLoginUser"="testplayer"' "$captured_reg"
  grep -Fq '"RememberPassword"=dword:00000001' "$captured_reg"
  grep -Fq '"pid"=dword:00000000' "$captured_reg"
  ! grep -Fq 'RunningAppID' "$captured_reg"
  ! grep -Fq '00004321' "$captured_reg"
  cmp "$tmp/src-sys.orig" "$src_pfx/system.reg"
  cmp "$tmp/src-usr.orig" "$src_pfx/user.reg"
  test "$(cat "$src_pfx/drive_c/users/crossover/AppData/Local/Steam/local.vdf")" = "refresh-token"

  # Second call with identical prefix-steam state must hit SHA-256 cache (0 extra regedit calls).
  mw19_steam_prepare_prefix "$dst_pfx" rosetta "$fake_wine" "$fake_ws" "$home/logs/mw19-steam-wineboot.log"
  test "$(wc -l < "$reg_calls")" -eq 1

  # After sign-out in prefix-steam, prepare_prefix must detect the change and re-sync cleared keys.
  cat > "$src_pfx/user.reg" <<'USRREG2'
WINE REGISTRY Version 2

[Software\\Valve\\Steam] 1700000001
"AutoLoginUser"=""
"RememberPassword"=dword:00000000
USRREG2
  mw19_steam_prepare_prefix "$dst_pfx" rosetta "$fake_wine" "$fake_ws" "$home/logs/mw19-steam-wineboot.log"
  test "$(wc -l < "$reg_calls")" -eq 2
  ! grep -Fq '"testplayer"' "$captured_reg"
  grep -Fq '"RememberPassword"=dword:00000000' "$captured_reg"

  # 3. mw19_stop stops Steam MW19 prefixes as well as Own Files prefixes.
  mw19_ca_prefix="$home/prefix-mw19-crossarch"
  mw19_prefix="$home/prefix-mw19-native"
  mw19_steam_ca_prefix="$home/prefix-mw19-steam-crossarch"
  mw19_steam_prefix="$home/prefix-mw19-steam-native"
  mw19_ca_engine="$home/cache/mw19-crossarch-engine"
  mw19_engine="$home/cache/mw19-native-engine"
  mkdir -p "$mw19_steam_ca_prefix" "$mw19_ca_engine/bin" "$mw19_engine/bin"
  stop_log="$tmp/steam-mw19-stops"
  : > "$stop_log"
  cat > "$mw19_ca_engine/bin/wineserver" <<SH
#!/bin/bash
printf 'ca:%s:%s\n' "\$WINEPREFIX" "\$*" >> "$stop_log"
SH
  cat > "$mw19_engine/bin/wineserver" <<SH
#!/bin/bash
printf 'ros:%s:%s\n' "\$WINEPREFIX" "\$*" >> "$stop_log"
SH
  chmod +x "$mw19_ca_engine/bin/wineserver" "$mw19_engine/bin/wineserver"
  SIL_DISPLAYMODE_BIN=/nonexistent mw19_stop
  grep -Fxq "ca:$mw19_steam_ca_prefix:-k" "$stop_log"
  grep -Fxq "ros:$mw19_steam_prefix:-k" "$stop_log"
)
echo 'PASS MW19 Steam Library driver selection, prefix bridge, registry sync, and stop coverage'
