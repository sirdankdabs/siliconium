#!/bin/bash
# Exercise launch policy without opening Wine, the display or a real game.
set -euo pipefail
kit=${KIT:-"$(cd "$(dirname "$0")/../kit" && pwd)"}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/mw19-graphics.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
sed -n \
  '/^die() {/p; /^mw19_macos_major() {/,/^}/p; /^mw19_macos_version() {/,/^}/p; /^mw19_macos_is_at_least_27_3() {/,/^}/p; /^mw19_gptk4_compare_4_0b4() {/,/^}/p; /^mw19_warn_gptk4_compat() {/,/^}/p; /^mw19_resolve_engine() {/,/^}/p; /^mw19_check_platform() {/,/^}/p; /^mw19_start_ca_wineserver() {/,/^}/p; /^mw19_stop_wineserver() {/,/^}/p; /^mw19_crossarch_metal() {/,/^}/p; /^mw19_rosetta_metal() {/,/^}/p' \
  "$kit/mw19.sh" > "$tmp/functions.sh"
. "$tmp/functions.sh"
mw19_has_gptk4_crossarch() { return 0; }
test "$(MW19_ENGINE=auto mw19_resolve_engine)" = crossarch
test "$(mw19_steam_mode=1 MW19_ENGINE=auto mw19_resolve_engine)" = crossarch
test "$(mw19_steam_mode=1 MW19_ENGINE=rosetta mw19_resolve_engine 2>"$tmp/dep-steam.err")" = crossarch
grep -Fq 'Ignoring deprecated MW19_ENGINE=rosetta' "$tmp/dep-steam.err"
test "$(MW19_ENGINE=rosetta mw19_resolve_engine 2>"$tmp/dep-own.err")" = crossarch
grep -Fq 'Ignoring deprecated MW19_ENGINE=rosetta' "$tmp/dep-own.err"
test "$(MW19_ENGINE=rosetta mw19_resolve_engine --quiet 2>"$tmp/dep-quiet.err")" = crossarch
test ! -s "$tmp/dep-quiet.err"
test "$(MW19_ENGINE=arm64 mw19_resolve_engine)" = crossarch
MW19_MACOS_VERSION=27.3 mw19_check_platform
if (MW19_MACOS_VERSION=26.4 mw19_check_platform) 2>"$tmp/pre27.err"; then exit 1; fi
grep -Fq 'requires macOS 27 or newer for Wine ARM64 CrossArchitecture' "$tmp/pre27.err"
mw19_has_gptk4_crossarch() { return 1; }
test "$(mw19_steam_mode=1 MW19_ENGINE=auto mw19_resolve_engine)" = crossarch
test "$(MW19_ENGINE=crossarch mw19_resolve_engine)" = crossarch
if (MW19_MACOS_VERSION=27.3 mw19_check_platform) 2>"$tmp/noca.err"; then exit 1; fi
grep -Fq 'requires macOS 27+ and Apple Game Porting Toolkit 4 (with CrossArchitecture)' "$tmp/noca.err"
echo 'PASS MW19 CrossArch-only selection (Own Files + Steam), deprecated MW19_ENGINE=rosetta notice, and fail-closed platform gate'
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
  MW19_MAX_DRAWABLES MW19_CA_DRAWABLES MW19_AIR_DISCARD_NORETURN MW19_METALFE_REASSOCIATE MW19_AGX3_HOIST MW19_OS_BUILD \
  MW19_METAL4_OPT SIL_METAL4_OPT MW19_STAGE_BC SIL_STAGE_BC MW19_BC_STAGE_MASK SIL_BC_STAGE_MASK \
  MW19_VRAM_BUDGET_MB SIL_VRAM_BUDGET_MB MW19_MTLFX_REACTIVE_MODE SIL_MTLFX_REACTIVE_MODE \
  MW19_IR_COHERENT_MASK SIL_IR_COHERENT_MASK MW19_IR_FLUSH_FRAG_NAN SIL_IR_FLUSH_FRAG_NAN D3DM_ENABLE_METALFX \
  MW19_CAP_FIX SIL_CAP_FIX MW19_EFT_W3D_FIX SIL_EFT_W3D_FIX
check_metal() {
  local want=$1 want_suffix=$2 want_ov=${3:-} want_opt=${4:-}
  (
    mw19_crossarch_metal
    local got="$D3DM_MTL4:$WINE_METAL_MAX_DRAWABLES:$D3DM_BOUNDS_CHECK:$D3DM_SAMPLE_NAN_TO_ZERO:$D3DM_FLUSH_POS_INF_TO_NAN:$D3DM_POSITION_INVARIANCE:$flush_frag_nan"
    test "$got" = "$want"
    test "$DIRHELPER_USER_DIR_SUFFIX" = "$want_suffix"
    if [ -n "$want_ov" ]; then
      test "$D3DM_EXE_OVERRIDE" = "$want_ov"
    fi
    if [ -n "$want_opt" ]; then
      local got_opt="${mw19_eff_stage_bc}:${SIL_STAGE_BC:-unset}:${SIL_BC_STAGE_MASK:-unset}:${SIL_VRAM_BUDGET_MB:-unset}:${SIL_MTLFX_REACTIVE_MODE:-unset}"
      test "$got_opt" = "$want_opt"
    fi
  )
}
export MW19_OS_BUILD=26C62
chip_gen=1 mem_gb=16 pcores=8 gpu_cores=16
check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62 gotg.exe 1:1:0x100:6144:0
MW19_CA_DRAWABLES=2 check_metal 0:2:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62 gotg.exe
MW19_CA_DRAWABLES=2 MW19_MAX_DRAWABLES=3 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62 gotg.exe
MW19_CA_DRAWABLES=4 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62 gotg.exe
MW19_D3DM_MTL4=1 MW19_MAX_DRAWABLES=2 check_metal 1:2:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl1.bc1.nan11.pi1.fnf1.sbm100.os26C62 gotg.exe
MW19_D3DM_FAST_IR=1 MW19_D3DM_BOUNDS_CHECK=1 check_metal 0:3:1:0:0:0:0 io.siliconium.mw19.crossarch.mtl0.bc1.nan00.pi0.fnf0.sbm100.os26C62 MW19-Siliconium-CA
MW19_FAST_IR=1 check_metal 0:3:0:0:0:0:0 io.siliconium.mw19.crossarch.mtl0.bc0.nan00.pi0.fnf0.os26C62 MW19-Siliconium-CA 0:0:unset:6144:0
MW19_D3DM_FLUSH_POS_INF_TO_NAN=0 MW19_D3DM_SAMPLE_NAN_TO_ZERO=0 check_metal 0:3:1:0:0:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan00.pi1.fnf1.sbm100.os26C62 gotg.exe
# Opt-outs: MW19_STAGE_BC=0 disables Hook 1 explicitly (SIL_STAGE_BC=0) while keeping VRAM cap;
# MW19_METAL4_OPT=0 disables all metal4-opt env vars cleanly.
MW19_STAGE_BC=0 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.os26C62 gotg.exe 0:0:unset:6144:0
MW19_METAL4_OPT=0 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.os26C62 gotg.exe 0:unset:unset:unset:unset
D3DM_ENABLE_METALFX=0 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62 gotg.exe 1:1:0x100:6144:unset
MW19_IR_COHERENT_MASK=0x100 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.coh100.os26C62 gotg.exe
# SIL_IR_FLUSH_FRAG_NAN cache isolation (.ffn0/.ffn1), precedence, off/default, and MW19_METAL4_OPT=0 opt-out
SIL_IR_FLUSH_FRAG_NAN=0 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.ffn0.os26C62 gotg.exe
SIL_IR_FLUSH_FRAG_NAN=1 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.ffn1.os26C62 gotg.exe
MW19_IR_FLUSH_FRAG_NAN=1 SIL_IR_FLUSH_FRAG_NAN=0 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.ffn1.os26C62 gotg.exe
SIL_IR_FLOAT_TO_UNORM=1 MW19_IR_FLUSH_FRAG_NAN=0 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.ftu1.ffn0.os26C62 gotg.exe
(
  SIL_IR_FLUSH_FRAG_NAN=1 MW19_IR_FLUSH_FRAG_NAN=off mw19_crossarch_metal
  test "${SIL_IR_FLUSH_FRAG_NAN-<unset>}" = "<unset>"
  test "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62"
)
(
  SIL_IR_FLUSH_FRAG_NAN=1 MW19_METAL4_OPT=0 mw19_crossarch_metal
  test "${SIL_IR_FLUSH_FRAG_NAN-<unset>}" = "<unset>"
  test "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.os26C62"
)
grep -Fq '${SIL_IR_FLOAT_TO_UNORM:-}${SIL_IR_FLUSH_FRAG_NAN:-}' "$kit/mw19.sh"
# M10: position invariance & fragment-NaN/profile selection must never share cache namespaces
MW19_D3DM_POSITION_INVARIANCE=0 check_metal 0:3:1:1:1:0:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi0.fnf1.sbm100.os26C62 gotg.exe
MW19_FLUSH_FRAG_NAN=0 check_metal 0:3:1:1:1:1:0 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf0.sbm100.os26C62 MW19-Siliconium-CA
MW19_D3DM_POSITION_INVARIANCE=0 MW19_FLUSH_FRAG_NAN=0 check_metal 0:3:1:1:1:0:0 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi0.fnf0.sbm100.os26C62 MW19-Siliconium-CA
MW19_D3DM_EXE_OVERRIDE=custom.exe check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.ovcustomexe_464de0.sbm100.os26C62 custom.exe
MW19_D3DM_POSITION_INVARIANCE=0 MW19_D3DM_EXE_OVERRIDE=custom.exe check_metal 0:3:1:1:1:0:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi0.ovcustomexe_464de0.sbm100.os26C62 custom.exe
AIR_DISCARD_FRAGMENT_NORETURN=1 METALFE_EARLY_REASSOCIATE=1 LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF=1 \
  check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62 gotg.exe
MW19_AGX3_HOIST=1 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.hoist1.sbm100.os26C62 gotg.exe
MW19_METALFE_REASSOCIATE=1 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.reassoc1.sbm100.os26C62 gotg.exe
MW19_AIR_DISCARD_NORETURN=1 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.air1.sbm100.os26C62 gotg.exe
MW19_OS_BUILD='../26C62-beta' check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62beta gotg.exe
MW19_OS_BUILD='' check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100 gotg.exe
# All Apple Silicon M1-M5+ generations get drawables=3 on >=16 GB, 2 on <=12 GB,
# and dynamic VRAM budget cap on <=20 GB (3584/6144/8192 MiB; unset >=24 GB).
chip_gen=5 mem_gb=16 gpu_cores=10 pcores=4
check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62 gotg.exe 1:1:0x100:6144:0
mem_gb=8
check_metal 0:2:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62 gotg.exe 1:1:0x100:3584:0
mem_gb=12
check_metal 0:2:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62 gotg.exe 1:1:0x100:3584:0
mem_gb=18
check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62 gotg.exe 1:1:0x100:8192:0
mem_gb=24
check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62 gotg.exe 1:1:0x100:unset:0
MW19_VRAM_BUDGET_MB=5120 check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62 gotg.exe 1:1:0x100:5120:0
mem_gb=16 MW19_VRAM_BUDGET_MB=off check_metal 0:3:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62 gotg.exe 1:1:0x100:unset:0
MW19_CA_DRAWABLES=2 check_metal 0:2:1:1:1:1:1 io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62 gotg.exe
# Hook 7 (SIL_CAP_FIX) + Fix A (SIL_EFT_W3D_FIX + .eft1) & arm64 LC_UUID preflight on MW19
(
  /usr/bin/perl -e '
    use File::Path qw(make_path);
    sub mkfat {
      my ($p, $x86, $arm, $aoff, $asz) = @_;
      $aoff //= 128; $asz //= 56;
      (my $d = $p) =~ s{/[^/]+$}{};
      make_path($d);
      open my $fh, ">", $p or die $!;
      binmode $fh;
      print $fh pack("NN", 0xCAFEBABE, 2);
      print $fh pack("NNNNN", 0x01000007, 3, 64, 56, 3);
      print $fh pack("NNNNN", 0x0100000C, 0, $aoff, $asz, 3);
      print $fh ("\0" x 16);
      print $fh pack("VVVVVVVV VV H32", 0xFEEDFACF, 0x01000007, 3, 6, 1, 24, 0, 0, 0x1B, 24, $x86);
      print $fh ("\0" x 8);
      print $fh pack("VVVVVVVV VV H32", 0xFEEDFACF, 0x0100000C, 0, 6, 1, 24, 0, 0, 0x1B, 24, $arm);
      close $fh;
    }
    mkfat("$ARGV[0]/mw19-ir-ok/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib",
          "FB83BFE5000000000000000000000000", "2C8A7377716C33F79B43A553F437692A");
    mkfat("$ARGV[0]/mw19-ir-bad/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib",
          "2C8A7377716C33F79B43A553F437692A", "DEADBEEF000040008000000000000001");
  ' "$tmp"
  . "$kit/tools/dx12-common.sh"
  mem_gb=16 chip_gen=1
  mw19_ca_engine="$tmp/mw19-ir-ok" mw19_gptk4_dir="$tmp/no-gptk" mw19_crossarch_metal
  test "$D3DM_MTL4/$SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$DIRHELPER_USER_DIR_SUFFIX" = "0/1/1/io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.eft1.os26C62"
  mw19_ca_engine="$tmp/mw19-ir-ok" mw19_gptk4_dir="$tmp/no-gptk" MW19_METAL4_OPT=0 mw19_crossarch_metal
  test "$D3DM_MTL4/$SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$DIRHELPER_USER_DIR_SUFFIX" = "0/1/1/io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.eft1.os26C62"
  mw19_ca_engine="$tmp/mw19-ir-bad" mw19_gptk4_dir="$tmp/no-gptk" MW19_EFT_W3D_FIX=1 mw19_crossarch_metal
  test "$SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$DIRHELPER_USER_DIR_SUFFIX" = "1/0/io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62"
  mw19_ca_engine="$tmp/mw19-ir-ok" mw19_gptk4_dir="$tmp/no-gptk" MW19_CAP_FIX=0 MW19_EFT_W3D_FIX=0 mw19_crossarch_metal
  test "$SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$DIRHELPER_USER_DIR_SUFFIX" = "0/0/io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62"
)
echo 'PASS MW19 CrossArch Metal 3, M1-M5+ drawables, sbm=0x100, VRAM budget tiers, MetalFX rm=0, Hook 7 CAP_FIX + Fix A EFT_W3D_FIX (.eft1), .pi/.fnf/.ov/.sbm/.coh/.os isolation'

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
# <=16 GB Macs default to Metal 3 under Rosetta 2 on macOS 27+ (prevents jetsam OOM);
# >16 GB (18/24+ GB) Macs keep Metal 4 on macOS 27+; macOS <=26 always Metal 3.
chip_gen=1 mem_gb=24
check_rosetta 27 1:2:0:0:0:1:1 io.siliconium.mw19.rosetta.mtl1.bc0.nan00.pi1.fnf1.os26C62
check_rosetta 26 0:2:0:0:0:1:1 io.siliconium.mw19.rosetta.mtl0.bc0.nan00.pi1.fnf1.os26C62
mem_gb=16
check_rosetta 27 0:2:0:0:0:1:1 io.siliconium.mw19.rosetta.mtl0.bc0.nan00.pi1.fnf1.os26C62
MW19_D3DM_MTL4=1 check_rosetta 27 1:2:0:0:0:1:1 io.siliconium.mw19.rosetta.mtl1.bc0.nan00.pi1.fnf1.os26C62
mem_gb=24 MW19_D3DM_BOUNDS_CHECK=1 check_rosetta 27 1:2:1:0:0:1:1 io.siliconium.mw19.rosetta.mtl1.bc1.nan00.pi1.fnf1.os26C62
for gen in 2 3 5; do
  chip_gen=$gen mem_gb=16
  check_rosetta 27 0:2:1:1:1:1:1 io.siliconium.mw19.rosetta.mtl0.bc1.nan11.pi1.fnf1.os26C62
  chip_gen=$gen mem_gb=18
  check_rosetta 27 1:2:1:1:1:1:1 io.siliconium.mw19.rosetta.mtl1.bc1.nan11.pi1.fnf1.os26C62
  chip_gen=$gen mem_gb=24
  check_rosetta 27 1:2:1:1:1:1:1 io.siliconium.mw19.rosetta.mtl1.bc1.nan11.pi1.fnf1.os26C62
done
chip_gen=2 mem_gb=24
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
echo 'PASS MW19 Rosetta <=16 GB Metal 3 OOM protection, >16 GB Metal 4, M2+/M3+/M5+ shader guards, and namespace isolation'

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
  unset MW19_MSYNC_LOG
  mw19_start_ca_wineserver "$tmp/ws-out.log"
  MW19_MSYNC_LOG=1 mw19_start_ca_wineserver "$tmp/ws-out.log"
  MW19_MSYNC_FIX=0 mw19_start_ca_wineserver "$tmp/ws-out.log"
  grep -Fxq -- "-p60|$fake_kit/payload/mw4/libmw4-msync-vmmap.dylib|" "$ws_log"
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
  # IW8-Mod (wz144 & wz138): suppressed by default for Direct Scanout; IW8MOD_MIC_CAPTURE=1 enables unless SIL_MIC_CAPTURE=0
  mw19_ca_check 0 SIL_REFLEX_APP=iw8mod
  mw19_ca_check 0 SIL_IW8_CA_ABI=wz138
  mw19_ca_check 0 SIL_REFLEX_APP=iw8mod SIL_MIC_CAPTURE=1
  mw19_ca_check 2 SIL_REFLEX_APP=iw8mod IW8MOD_MIC_CAPTURE=1
  mw19_ca_check 2 SIL_IW8_CA_ABI=wz138 IW8MOD_MIC_CAPTURE=1
  mw19_ca_check 2 SIL_REFLEX_APP=iw8mod IW8MOD_MIC_CAPTURE=1 SIL_MIC_CAPTURE=1
  mw19_ca_check 0 SIL_REFLEX_APP=iw8mod IW8MOD_MIC_CAPTURE=1 SIL_MIC_CAPTURE=0
  mw19_ca_check 0 SIL_REFLEX_APP=iw8mod IW8MOD_MIC_CAPTURE=0
  mw19_ca_check 0 SIL_REFLEX_APP=iw8mod SIL_MIC_CAPTURE=0
  mw19_ca_check 0 SIL_IW8_CA_ABI=wz138 SIL_MIC_CAPTURE=0
  echo 'PASS MW19 & IW8-Mod CoreAudio eCapture guard (Direct scanout default OFF, opt-in IW8MOD_MIC_CAPTURE=1, SIL_MIC_CAPTURE=0 force-suppress)'

  # Verify bink_patch_thread scans from 0x10000 (catches non-HIGH_ENTROPY_VA bink2w64.dll < 4 GiB),
  # finds 64 KiB-aligned PE32+ images inside coalesced mappings, patches Bink2 CPU sync / sync-only
  # / opt-out modes, and stubs GfeSDK!NVGSDK_Create -> -1022.
  grep -Fq 'mach_vm_address_t addr = 0x10000ULL;' "$kit/tools/mw19-crossarch-nop.c"
  cat > "$tmp/mw19_bink_probe.c" <<'EOF'
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

static void build_pe(uint8_t *base, const char *dll_name,
                     const char **names, const uint32_t *rvas, uint32_t n) {
    memset(base, 0, 0x10000);
    base[0] = 'M'; base[1] = 'Z';
    uint32_t pe = 0x80;
    memcpy(base + 0x3c, &pe, 4);
    base[pe] = 'P'; base[pe + 1] = 'E';
    uint16_t magic = 0x20b;
    uint32_t img_sz = 0x10000;
    uint32_t exp_rva = 0x2000, exp_sz = 0x400;
    memcpy(base + pe + 24, &magic, 2);
    memcpy(base + pe + 24 + 56, &img_sz, 4);
    memcpy(base + pe + 24 + 112, &exp_rva, 4);
    memcpy(base + pe + 24 + 116, &exp_sz, 4);

    uint32_t name_rva = 0x2100;
    uint32_t funcs_rva = 0x2140;
    uint32_t names_rva = 0x2180;
    uint32_t ords_rva = 0x21c0;
    uint32_t exp_dir[10] = { 0, 0, 0, name_rva, 1, n, n, funcs_rva, names_rva, ords_rva };
    memcpy(base + exp_rva, exp_dir, sizeof(exp_dir));
    strcpy((char *)(base + name_rva), dll_name);

    uint32_t str_cur = 0x2200;
    for (uint32_t i = 0; i < n; i++) {
        memcpy(base + funcs_rva + i * 4, &rvas[i], 4);
        memcpy(base + names_rva + i * 4, &str_cur, 4);
        uint16_t ord = (uint16_t)i;
        memcpy(base + ords_rva + i * 2, &ord, 2);
        strcpy((char *)(base + str_cur), names[i]);
        str_cur += (uint32_t)strlen(names[i]) + 1;
        /* Distinct sentinel prologue at each export RVA */
        memset(base + rvas[i], 0x90, 32);
    }
}

int main(void) {
    /* Allocate one contiguous 320 KiB mapping so we can place 64 KiB-aligned
     * PE32+ images strictly inside a coalesced VM region (matching Win32
     * 64 KiB allocation granularity even when macOS mmap returns a 16 KiB base). */
    uint8_t *region = mmap(NULL, 0x50000, PROT_READ | PROT_WRITE,
                           MAP_PRIVATE | MAP_ANON, -1, 0);
    if (region == MAP_FAILED) return 11;
    region[0] = 0xAA;

    uint8_t *bink = (uint8_t *)(((uintptr_t)region + 0x10000ULL) & ~0xFFFFULL);
    if (bink == region) bink += 0x10000;
    const char *bink_names[4] = {
        "BinkDoFrame", "BinkDoFrameAsyncMulti", "BinkGetGPUDataBuffersInfo", "BinkShouldSkip"
    };
    const uint32_t bink_rvas[4] = { 0x4000, 0x4100, 0x4200, 0x4300 };
    build_pe(bink, "bink2w64.dll", bink_names, bink_rvas, 4);

    uint8_t *gfe = bink + 0x10000;
    const char *gfe_names[1] = { "NVGSDK_Create" };
    const uint32_t gfe_rvas[1] = { 0x4000 };
    build_pe(gfe, "GfeSDK.dll", gfe_names, gfe_rvas, 1);

    /* Wait up to 2 s for background bink_patch_thread (50 ms fast burst). */
    const char *want_bink = getenv("MW19_BINK_FIX");
    int expect_bink = (!want_bink || want_bink[0] != '0');
    for (int i = 0; i < 40; i++) {
        int gfe_ok = (gfe[0x4000] == 0xB8);
        int bink_ok = (!expect_bink || bink[0x4300] == 0x31);
        if (gfe_ok && bink_ok) break;
        usleep(50000);
    }

    int gpu_patched = (bink[0x4200] == 0x31 && bink[0x4201] == 0xC0 && bink[0x4202] == 0xC3);
    int skip_patched = (bink[0x4300] == 0x31 && bink[0x4301] == 0xC0 && bink[0x4302] == 0xC3);
    int async_patched = (bink[0x4100] == 0x48 && bink[0x4101] == 0x83 && bink[0x4102] == 0xEC &&
                         bink[0x4103] == 0x28 && bink[0x4104] == 0xE8 && bink[0x4112] == 0xC3);
    int32_t rel = 0;
    memcpy(&rel, bink + 0x4105, 4);
    int async_target_ok = async_patched && ((int64_t)0x4109 + (int64_t)rel == (int64_t)0x4000);
    int gfe_patched = (gfe[0x4000] == 0xB8 && gfe[0x4001] == 0x02 && gfe[0x4002] == 0xFC &&
                       gfe[0x4003] == 0xFF && gfe[0x4004] == 0xFF && gfe[0x4005] == 0xC3);
    printf("BINK gpu=%d skip=%d async=%d gfe=%d\n",
           gpu_patched, skip_patched, async_target_ok, gfe_patched);
    return 0;
}
EOF
  clang -arch arm64 -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0 \
    -o "$tmp/mw19_bink_probe" "$tmp/mw19_bink_probe.c"
  codesign -fs - "$tmp/mw19_bink_probe" >/dev/null 2>&1
  bink_out=$(SIL_REFLEX_APP=iw8mod MW19_BINK_FIX=1 DYLD_INSERT_LIBRARIES="$mw19_dylib" \
    "$tmp/mw19_bink_probe" 'C:\iw8mod\ModernWarfare.exe' 2>&1)
  echo "$bink_out" | grep -Fq 'BINK gpu=1 skip=1 async=1 gfe=1'
  echo "$bink_out" | grep -Fq 'applied 3 Bink2 cutscene fixes (CPU sync decode, base=0x'
  echo "$bink_out" | grep -Fq 'stubbed GfeSDK!NVGSDK_Create -> -1022'
  bink_sync_out=$(SIL_REFLEX_APP=iw8mod MW19_BINK_FIX=1 MW19_BINK_SYNC_ONLY=1 DYLD_INSERT_LIBRARIES="$mw19_dylib" \
    "$tmp/mw19_bink_probe" 'C:\iw8mod\ModernWarfare.exe' 2>&1)
  echo "$bink_sync_out" | grep -Fq 'BINK gpu=0 skip=1 async=1 gfe=1'
  echo "$bink_sync_out" | grep -Fq 'applied 2 Bink2 cutscene fixes (sync-only decode, base=0x'
  bink_off_out=$(SIL_REFLEX_APP=iw8mod MW19_BINK_FIX=0 DYLD_INSERT_LIBRARIES="$mw19_dylib" \
    "$tmp/mw19_bink_probe" 'C:\iw8mod\ModernWarfare.exe' 2>&1)
  echo "$bink_off_out" | grep -Fq 'BINK gpu=0 skip=0 async=0 gfe=1'
  echo 'PASS MW19 & IW8-Mod Bink2 cutscene patcher (coalesced 64 KiB scan, CPU sync / sync-only / opt-out, GfeSDK stub)'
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
/usr/bin/iconv -f UTF-16 -t UTF-8 "\$WINEPREFIX/drive_c/mw19-steam-sync.reg" > "$captured_reg" 2>/dev/null || cp "\$WINEPREFIX/drive_c/mw19-steam-sync.reg" "$captured_reg"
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

# Verify mw19_tune_prefix display_plan pre-check (notched Apple M5 1800x1169 @ 120 Hz):
# unavailable 1x mode degrades cleanly to target_res=none (zero 3s hold stall);
# available 1x planned mode adopts the planned dimensions.
(
  sed -n '/^die() {/p; /^mw19_tune_prefix() {/,/^}/p' "$kit/mw19.sh" > "$tmp/tune.sh"
  . "$kit/tools/dx12-common.sh"
  . "$kit/tools/dx12-display.sh"
  . "$tmp/tune.sh"
  home="$tmp/plan-home"
  mkdir -p "$home/logs" "$home/pfx"
  sil_dx12_detect_hw() {
    chip_gen=5 mem_gb=16 gpu_cores=10 pcores=4 gpu_tier=1 cpu_brand="Apple M5"
  }
  sil_iw8_tune_profiles() {
    printf 'tuned:%s\n' "$9" > "$tmp/tuned-size"
    return 0
  }
  dm_fake="$tmp/dm-plan-fake"
  cat > "$dm_fake" <<'EOF'
#!/bin/bash
case "${1:-}" in
  current) echo "1800 1169 120" ;;
  plan)
    if [ "${PLAN_AVAIL:-0}" = 1 ]; then
      echo "1800 1125 120 1x"
    else
      echo "1800 1169 120 none"
    fi
    ;;
esac
EOF
  chmod +x "$dm_fake"
  SIL_DISPLAYMODE_BIN="$dm_fake" PLAN_AVAIL=0 mw19_tune_prefix "$home/pfx" ".sil-test-sig"
  test "$target_res" = "none"
  test "$cfg_w:$cfg_h" = "1800:1169"
  grep -Fq 'Modern Warfare: 1800x1169 at 1x unavailable. Keeping 1800x1169 desktop.' "$home/logs/displaymode.log"
  grep -Fxq 'tuned:1800x1169' "$tmp/tuned-size"

  SIL_DISPLAYMODE_BIN="$dm_fake" PLAN_AVAIL=1 mw19_tune_prefix "$home/pfx" ".sil-test-sig"
  test "$target_res" = "1800 1125"
  test "$cfg_w:$cfg_h" = "1800:1125"
  grep -Fxq 'tuned:1800x1125' "$tmp/tuned-size"
)
echo 'PASS MW19 display_plan pre-check handles notched M5 1800x1169 1x-unavailable and planned 1x modes'

# White-box unit test for mw19-crossarch-nop.c:
#   1. Shadow PE VA-reuse re-patching (g_shadow_non_arm64x_base never caches patched shadow ARM64X PEs;
#      is_hex bypasses cache even if VA previously held a pure x86-64 PE)
#   2. kind==1 (SIGSEGV) shadow-PE safety net redirects ARM64-as-x86 NULL-page fault cleanly,
#      while normal PAGE_GUARD/Arxan faults never invoke convert_to_x86_context
#   3. Passive log_fastfail_diag decodes DispatcherContext + orig_rec + orig_context (+ PE RVA)
cat > "$tmp/test_shadow_and_fastfail.c" <<'EOF'
#include <assert.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include "mw19-crossarch-nop.c"

static void build_arm64x_pe(uint8_t *base, const char *dll_name, int with_hexpthk)
{
    memset(base, 0, 0x30000);
    base[0] = 'M'; base[1] = 'Z';
    uint32_t pe = 0x80;
    memcpy(base + 0x3c, &pe, 4);
    base[pe] = 'P'; base[pe + 1] = 'E';
    uint16_t nsec = with_hexpthk ? 3 : 2;
    uint16_t opt_sz = 0xf0;
    uint16_t magic = 0x20b;
    uint32_t entry = 0x10000;
    uint32_t img_sz = 0x30000;
    uint32_t exp_rva = 0x20200, exp_sz = 0x100;
    memcpy(base + pe + 6, &nsec, 2);
    memcpy(base + pe + 20, &opt_sz, 2);
    memcpy(base + pe + 24, &magic, 2);
    memcpy(base + pe + 24 + 16, &entry, 4);
    memcpy(base + pe + 24 + 56, &img_sz, 4);
    memcpy(base + pe + 24 + 112, &exp_rva, 4);
    memcpy(base + pe + 24 + 116, &exp_sz, 4);

    /* Export directory with DLL name */
    uint32_t name_rva = 0x20240;
    memcpy(base + exp_rva + 12, &name_rva, 4);
    strcpy((char *)(base + name_rva), dll_name);

    uint32_t sec_off = pe + 24 + opt_sz;
    /* Section 0: .text at 0x10000, size 0x4000 */
    memcpy(base + sec_off, ".text\0\0\0", 8);
    uint32_t tvsz = 0x4000, tva = 0x10000;
    memcpy(base + sec_off + 8, &tvsz, 4);
    memcpy(base + sec_off + 12, &tva, 4);
    /* Section 1: .rdata at 0x20000, size 0x4000 */
    memcpy(base + sec_off + 40, ".rdata\0\0", 8);
    uint32_t rvsz = 0x4000, rva = 0x20000;
    memcpy(base + sec_off + 48, &rvsz, 4);
    memcpy(base + sec_off + 52, &rva, 4);
    /* Put an FF 25 rel32 IAT stub at .text + 0x200 -> .rdata + 0x10 */
    uint8_t *ff = base + 0x10200;
    ff[0] = 0xFF; ff[1] = 0x25;
    int32_t disp = (int32_t)(0x20010 - (0x10200 + 6));
    memcpy(ff + 2, &disp, 4);

    /* ARM64 StretchBlt prologue at .text + 0x100 (`ff 43 02 d1` -> x86 inc [rbx+2]) */
    base[0x10100] = 0xFF; base[0x10101] = 0x43; base[0x10102] = 0x02; base[0x10103] = 0xD1;

    if (with_hexpthk) {
        /* Section 2: .hexpthk at 0x18000, size 0x100 */
        memcpy(base + sec_off + 80, ".hexpthk", 8);
        uint32_t hvsz = 0x100, hva = 0x18000;
        memcpy(base + sec_off + 88, &hvsz, 4);
        memcpy(base + sec_off + 92, &hva, 4);
        /* Slot 0 at 0x18000: 48 8B C4 48 89 58 20 55 5D E9 <rel32 to 0x10100> CC CC */
        uint8_t *thk = base + 0x18000;
        static const uint8_t hdr9[9] = { 0x48, 0x8B, 0xC4, 0x48, 0x89, 0x58, 0x20, 0x55, 0x5D };
        memcpy(thk, hdr9, 9);
        thk[9] = 0xE9;
        int32_t rel = (int32_t)(0x10100 - (0x18000 + 14));
        memcpy(thk + 10, &rel, 4);
        thk[14] = 0xCC; thk[15] = 0xCC;
    }
}

static int g_mock_convert_x86_calls = 0;
static uint64_t g_mock_fault_rip = 0;
static uint64_t g_mock_fault_rdi = 0;
static uint64_t g_mock_resumed_rip = 0;

static int mock_determine_action(uint32_t t, void *c, void *e) { (void)t; (void)c; (void)e; return 1; }
static void mock_convert_to_x86(uint32_t t, void *c, void *e, void *out)
{
    (void)t; (void)c; (void)e;
    g_mock_convert_x86_calls++;
    uint8_t *x = (uint8_t *)out;
    memset(x, 0, 0x100);
    memcpy(x + 0x38, &g_mock_fault_rdi, 8);
    memcpy(x + 0x98, &g_mock_fault_rip, 8);
}
static void mock_convert_to_arm(uint32_t t, void *c, void *in, void *e)
{
    (void)t; (void)c; (void)e;
    memcpy(&g_mock_resumed_rip, (const uint8_t *)in + 0x98, 8);
}

int main(void)
{
    /* Map synthetic real Wine DLL above 0x600000000000 (where find_real_wine_dll scans) */
    uint8_t *real_base = mmap((void *)0x600100000000ULL, 0x30000,
                              PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0);
    assert(real_base != MAP_FAILED && (uintptr_t)real_base >= 0x600000000000ULL);
    build_arm64x_pe(real_base, "gdi32.dll", 1);

    /* Map shadow PE region below 0x600000000000 on a 64 KiB boundary */
    uint8_t *sh_raw = mmap(NULL, 0x50000, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    assert(sh_raw != MAP_FAILED);
    uint8_t *shadow = (uint8_t *)(((uintptr_t)sh_raw + 0xFFFFULL) & ~0xFFFFULL);
    assert((uintptr_t)shadow < 0x600000000000ULL);

    /* 1a. First allocation at shadow VA: pre-JIT patches both .hexpthk and FF 25 */
    build_arm64x_pe(shadow, "gdi32.dll", 1);
    try_redirect_shadow_pe_prejit((uint64_t)(uintptr_t)(shadow + 0x18000), 1);
    uint64_t want_hex = (uint64_t)(uintptr_t)(real_base + 0x18000);
    uint64_t want_ff  = (uint64_t)(uintptr_t)(real_base + 0x10200);
    uint64_t got_hex = 0, got_ff = 0;
    assert(shadow[0x18000] == 0x48 && shadow[0x18001] == 0xB8 && shadow[0x1800a] == 0xFF && shadow[0x1800b] == 0xE0);
    memcpy(&got_hex, shadow + 0x18002, 8);
    assert(got_hex == want_hex);
    assert(shadow[0x10200] == 0x48 && shadow[0x10201] == 0xB8);
    memcpy(&got_ff, shadow + 0x10202, 8);
    assert(got_ff == want_ff);

    /* 1b. Simulate VirtualFree + VirtualAlloc VA reuse at the EXACT SAME VA:
     * fresh unpatched shadow PE must be re-patched on BOTH is_hex=0 (FF 25) and is_hex=1! */
    build_arm64x_pe(shadow, "gdi32.dll", 1);
    assert(shadow[0x18000] == 0x48 && shadow[0x18001] == 0x8B);
    try_redirect_shadow_pe_prejit((uint64_t)(uintptr_t)(shadow + 0x10200), 0);
    assert(shadow[0x18000] == 0x48 && shadow[0x18001] == 0xB8);
    assert(shadow[0x10200] == 0x48 && shadow[0x10201] == 0xB8);

    /* 1c. Simulate pure x86-64 PE cached in g_shadow_non_arm64x_base, then VA reused by
     * shadow ARM64X PE: is_hex=1 must bypass non-ARM64X cache, evict VA, and patch! */
    build_arm64x_pe(shadow, "purex64.dll", 0);
    try_redirect_shadow_pe_prejit((uint64_t)(uintptr_t)(shadow + 0x10200), 0);
    build_arm64x_pe(shadow, "gdi32.dll", 1);
    try_redirect_shadow_pe_prejit((uint64_t)(uintptr_t)(shadow + 0x18000), 1);
    assert(shadow[0x18000] == 0x48 && shadow[0x18001] == 0xB8);

    /* 2. kind==1 (SIGSEGV) safety net in my_determine_action */
    g_orig_determine_action = mock_determine_action;
    g_orig_convert_to_x86   = mock_convert_to_x86;
    g_orig_convert_to_arm   = mock_convert_to_arm;
    g_shadow_ff25_enabled   = 1;
    g_wz144_havok_guard     = 0;
    g_wz144_mempaged_guard  = 0;

    /* 2a. Normal PAGE_GUARD / Arxan fault (pre_far >= 0x10000, rdi outside shadow PE):
     * must return 1 WITHOUT ever calling convert_to_x86_context! */
    uint64_t ss[33];
    memset(ss, 0, sizeof(ss));
    struct { uint32_t kind; uint32_t pad; uint64_t acc; uint64_t far; uint64_t *ss; } exc;
    exc.kind = 1; exc.pad = 0; exc.acc = 1; exc.far = 0x20000000ULL; exc.ss = ss;
    g_mock_convert_x86_calls = 0;
    assert(my_determine_action(1, (void *)1, &exc) == 1);
    assert(g_mock_convert_x86_calls == 0);

    /* 2b. Unpatched shadow gdi32!StretchBlt ARM64-as-x86 NULL-page SIGSEGV (pre_far=2):
     * must return 4, redirect RIP to real_base + .hexpthk[0], and patch shadow PE! */
    build_arm64x_pe(shadow, "gdi32.dll", 1);
    exc.kind = 1; exc.acc = 1; exc.far = 0x2ULL; exc.ss = ss;
    g_mock_fault_rip = (uint64_t)(uintptr_t)(shadow + 0x10100);
    g_mock_fault_rdi = 0;
    g_mock_resumed_rip = 0;
    assert(my_determine_action(1, (void *)1, &exc) == 4);
    assert(g_mock_resumed_rip == want_hex);
    assert(shadow[0x18000] == 0x48 && shadow[0x18001] == 0xB8);

    /* 3. Passive log_fastfail_diag DispatcherContext + orig_rec + orig_context decode */
    uint8_t *fake_stk = mmap(NULL, 0x8000, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    assert(fake_stk != MAP_FAILED);
    memset(fake_stk, 0, 0x8000);
    uint64_t rsp_va = (uint64_t)(uintptr_t)fake_stk;
    uint64_t dc_va  = rsp_va + 0x5d8ULL;
    uint64_t octx_va = dc_va + 0x3b8ULL;
    uint64_t orec_va = dc_va + 0x8a8ULL;
    uint64_t est_frame = rsp_va + 0x1540ULL;
    uint64_t orig_rsp  = rsp_va + 0x1530ULL;
    uint64_t orig_rbp  = rsp_va + 0x6000ULL;
    uint64_t orig_rip  = (uint64_t)(uintptr_t)(shadow + 0x10100);
    /* stk[5] = &DispatcherContext */
    memcpy(fake_stk + 5 * 8, &dc_va, 8);
    uint64_t dc[8] = {
        orig_rip, (uint64_t)(uintptr_t)shadow, 0x1234, est_frame,
        0, rsp_va + 0x100ULL, (uint64_t)(uintptr_t)(shadow + 0x10200), 0x5678
    };
    memcpy(fake_stk + 0x5d8, dc, sizeof(dc));
    /* orig_rec at dc + 0x8a8 (rsp + 0xe80) */
    uint32_t ocode = 0xC0000005U, oflags = 0U, onp = 2U;
    uint64_t op0 = 0ULL, op1 = 0x2ULL;
    memcpy(fake_stk + (orec_va - rsp_va) + 0x00, &ocode, 4);
    memcpy(fake_stk + (orec_va - rsp_va) + 0x04, &oflags, 4);
    memcpy(fake_stk + (orec_va - rsp_va) + 0x10, &orig_rip, 8);
    memcpy(fake_stk + (orec_va - rsp_va) + 0x18, &onp, 4);
    memcpy(fake_stk + (orec_va - rsp_va) + 0x20, &op0, 8);
    memcpy(fake_stk + (orec_va - rsp_va) + 0x28, &op1, 8);
    /* orig_ctx at dc + 0x3b8 (rsp + 0x990) */
    uint32_t cflags = 0x0010000bU;
    uint64_t orax = 0x1111ULL, orbx = 0x2222ULL, orcx = 0x3333ULL;
    memcpy(fake_stk + (octx_va - rsp_va) + 0x30, &cflags, 4);
    memcpy(fake_stk + (octx_va - rsp_va) + 0x78, &orax, 8);
    memcpy(fake_stk + (octx_va - rsp_va) + 0x80, &orcx, 8);
    memcpy(fake_stk + (octx_va - rsp_va) + 0x90, &orbx, 8);
    memcpy(fake_stk + (octx_va - rsp_va) + 0x98, &orig_rsp, 8);
    memcpy(fake_stk + (octx_va - rsp_va) + 0xa0, &orig_rbp, 8);
    memcpy(fake_stk + (octx_va - rsp_va) + 0xf8, &orig_rip, 8);

    uint8_t x86_ctx[0x100];
    memset(x86_ctx, 0, sizeof(x86_ctx));
    uint64_t rcx_ff = 2ULL;
    memcpy(x86_ctx + 0x28, &rcx_ff, 8);
    memcpy(x86_ctx + 0x50, &rsp_va, 8);
    atomic_store(&g_fastfail_logged, 0);
    log_fastfail_diag(6, 1, x86_ctx, (uint64_t)(uintptr_t)(shadow + 0x10200));

    printf("WHITEBOX_OK\n");
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=15.0 \
  -I"$kit/tools" -o "$tmp/test_shadow_and_fastfail" \
  "$tmp/test_shadow_and_fastfail.c" "$kit/tools/mw19-crossarch-tramp.S"
codesign -fs - "$tmp/test_shadow_and_fastfail" >/dev/null 2>&1
wb_out=$("$tmp/test_shadow_and_fastfail" 2>&1)
echo "$wb_out" | grep -Fxq 'WHITEBOX_OK'
echo "$wb_out" | grep -Fq '[mw19-ca] fastfail seh_dc=0x'
echo "$wb_out" | grep -Fq '[mw19-ca] fastfail orig_exc code=0xc0000005 flags=0x00000000'
echo "$wb_out" | grep -Fq 'p0=0x0000000000000000 p1=0x0000000000000002'
echo "$wb_out" | grep -Fq 'rva=0x0000000000010100 mod=gdi32.dll'
echo 'PASS mw19-crossarch-nop shadow-PE VA reuse, kind=1 SIGSEGV safety net, and passive fastfail SEH decode'

# White-box regression tests for MW 1.67 ReleaseDC NULL-slot guard and zero-guest-write GfeSDK JIT
cat >"$tmp/test_mw167_releasedc_and_gfesdk.S" <<'EOF'
.text
.p2align 14
.globl _fake_decode_insn
_fake_decode_insn:
    .long 0xd503237f            // pacibsp
    sub  sp, sp, #0x90
    stp  x28, x27, [sp, #0x30]
    stp  x26, x25, [sp, #0x40]
    ldr  x9,  [x0, #0x08]
    add  x9,  x9, w1, uxtw
    ldrb w10, [x9, #0]
    ldrb w11, [x9, #1]
    ldrb w12, [x9, #2]
    ldrb w13, [x9, #3]
    ldrb w14, [x9, #4]
    strb w10, [x2, #0]
    strb w11, [x2, #1]
    strb w12, [x2, #2]
    strb w13, [x2, #3]
    strb w14, [x2, #4]
    mov  w0,  #5
    ldp  x26, x25, [sp, #0x40]
    ldp  x28, x27, [sp, #0x30]
    add  sp, sp, #0x90
    .long 0xd50323ff            // autibsp
    ret
.p2align 14
EOF
cat >"$tmp/test_mw167_releasedc_and_gfesdk.c" <<'EOF'
#include <assert.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

#define mw19_ca_init mw19_ca_init_disabled
#include "mw19-crossarch-nop.c"
#undef mw19_ca_init

extern uint32_t fake_decode_insn(void *dec, uint32_t off, void *out);

static uint8_t g_wb_x86[0x480];
static int g_wb_x86_calls = 0;
static int g_wb_arm_calls = 0;

static int wb_determine_action(uint32_t t, void *c, void *e) { (void)t; (void)c; (void)e; return 1; }
static void wb_convert_to_x86(uint32_t t, void *c, void *e, void *out)
{
    (void)t; (void)c; (void)e;
    g_wb_x86_calls++;
    memcpy(out, g_wb_x86, sizeof(g_wb_x86));
}
static void wb_convert_to_arm(uint32_t t, void *c, void *in, void *e)
{
    (void)t; (void)c; (void)e;
    g_wb_arm_calls++;
    memcpy(g_wb_x86, in, sizeof(g_wb_x86));
}

static void build_min_export_dll(uint8_t *base, uint32_t img_sz, const char *dll_name,
                                 const char *fn_name, uint32_t fn_rva, uint8_t first_byte)
{
    memset(base, 0, img_sz);
    base[0] = 'M'; base[1] = 'Z';
    uint32_t pe = 0x80;
    memcpy(base + 0x3c, &pe, 4);
    base[pe] = 'P'; base[pe + 1] = 'E';
    uint16_t magic = 0x20b;
    uint32_t exp_rva = 0x2000, exp_sz = 0x400;
    memcpy(base + pe + 24, &magic, 2);
    memcpy(base + pe + 24 + 56, &img_sz, 4);
    memcpy(base + pe + 24 + 112, &exp_rva, 4);
    memcpy(base + pe + 24 + 116, &exp_sz, 4);

    uint32_t ed[10] = { 0, 0, 0, 0x2100, 1, 1, 1, 0x2040, 0x2050, 0x2060 };
    memcpy(base + exp_rva, ed, sizeof(ed));
    strcpy((char *)(base + 0x2100), dll_name);
    strcpy((char *)(base + 0x2140), fn_name);
    uint32_t name_rva = 0x2140;
    uint16_t ord = 0;
    memcpy(base + 0x2040, &fn_rva, 4);
    memcpy(base + 0x2050, &name_rva, 4);
    memcpy(base + 0x2060, &ord, 2);
    base[fn_rva] = first_byte;
    base[fn_rva + 1] = 0x25;
}

int main(void)
{
    /* 1. MW 1.67 ReleaseDC NULL-slot guard */
    mach_vm_address_t u32_addr = 0x600200000000ULL;
    uint32_t u32_sz = 0x20000U;
    assert(mach_vm_allocate(mach_task_self(), &u32_addr, u32_sz, VM_FLAGS_FIXED) == KERN_SUCCESS);
    build_min_export_dll((uint8_t *)(uintptr_t)u32_addr, u32_sz, "user32.dll", "ReleaseDC", 0x10200U, 0xFF);
    uint64_t want_rel = (uint64_t)u32_addr + 0x10200ULL;

    uint32_t mw_sz = 0x21679200U;
    void *mw_mem = mmap(NULL, mw_sz + 0x10000U, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
    assert(mw_mem != MAP_FAILED);
    uint64_t mw_base = ((uint64_t)(uintptr_t)mw_mem + 0xFFFFULL) & ~0xFFFFULL;
    uint64_t bss_pg  = (mw_base + 0x0b25df60ULL) & ~0x3FFFULL;
    uint64_t c1_pg   = (mw_base + 0x1ce8198fULL) & ~0x3FFFULL;
    uint64_t c2_pg   = (mw_base + 0x1ac395aaULL) & ~0x3FFFULL;
    assert(mprotect((void *)(uintptr_t)mw_base, 0x4000, PROT_READ | PROT_WRITE) == 0);
    assert(mprotect((void *)(uintptr_t)bss_pg,  0x4000, PROT_READ | PROT_WRITE) == 0);
    assert(mprotect((void *)(uintptr_t)c1_pg,   0x4000, PROT_READ | PROT_WRITE) == 0);
    assert(mprotect((void *)(uintptr_t)c2_pg,   0x4000, PROT_READ | PROT_WRITE) == 0);

    uint8_t *hdr = (uint8_t *)(uintptr_t)mw_base;
    hdr[0] = 'M'; hdr[1] = 'Z';
    uint32_t pe_off = 0x100;
    uint16_t magic = 0x20b;
    memcpy(hdr + 0x3c, &pe_off, 4);
    hdr[pe_off] = 'P'; hdr[pe_off + 1] = 'E';
    memcpy(hdr + pe_off + 24, &magic, 2);
    memcpy(hdr + pe_off + 24 + 56, &mw_sz, 4);

    static const uint8_t site1[15] = {
        0x48, 0x8B, 0x0D, 0xCA, 0xC5, 0x3D, 0xEE,
        0x0F, 0xB6, 0x09, 0x83, 0xF1, 0x3D, 0x3B, 0xC1
    };
    static const uint8_t site2[15] = {
        0x48, 0x8B, 0x0D, 0xAF, 0x49, 0x62, 0xF0,
        0x0F, 0xB6, 0x09, 0x83, 0xF1, 0x3D, 0x3B, 0xC1
    };
    memcpy((void *)(uintptr_t)(mw_base + 0x1ce8198fULL), site1, sizeof(site1));
    memcpy((void *)(uintptr_t)(mw_base + 0x1ac395aaULL), site2, sizeof(site2));

    uint64_t *slot = (uint64_t *)(uintptr_t)(mw_base + 0x0b25df60ULL);
    *slot = 0ULL;

    g_orig_determine_action = wb_determine_action;
    g_orig_convert_to_x86   = wb_convert_to_x86;
    g_orig_convert_to_arm   = wb_convert_to_arm;
    g_shadow_ff25_enabled   = 0;
    g_wz144_havok_guard     = 0;
    g_wz144_mempaged_guard  = 0;
    g_mw167_releasedc_fix   = 1;

    uint64_t ss[34];
    memset(ss, 0, sizeof(ss));
    struct { uint32_t kind; uint32_t pad; uint64_t acc; uint64_t far; uint64_t *ss; } exc;
    exc.kind = 1; exc.pad = 0; exc.acc = 1; exc.far = 0ULL; exc.ss = ss;

    /* 1a. Reject 0xCC first byte on target export */
    ((uint8_t *)(uintptr_t)want_rel)[0] = 0xCC;
    memset(g_wb_x86, 0, sizeof(g_wb_x86));
    uint64_t rip1 = mw_base + 0x1ce81996ULL;
    memcpy(g_wb_x86 + 0x98, &rip1, 8);
    assert(my_determine_action(1, (void *)1, &exc) == 1 && *slot == 0ULL);
    ((uint8_t *)(uintptr_t)want_rel)[0] = 0xFF;

    /* 1b. Reject read-only .bss page */
    assert(mprotect((void *)(uintptr_t)bss_pg, 0x4000, PROT_READ) == 0);
    assert(my_determine_action(1, (void *)1, &exc) == 1 && *slot == 0ULL);
    assert(mprotect((void *)(uintptr_t)bss_pg, 0x4000, PROT_READ | PROT_WRITE) == 0);

    /* 1c. Resolve +0x1ce81996 cleanly and populate +0xb25df60 */
    assert(my_determine_action(1, (void *)1, &exc) == 4);
    uint64_t got_rcx = 0, got_rip = 0;
    memcpy(&got_rcx, g_wb_x86 + 0x28, 8);
    memcpy(&got_rip, g_wb_x86 + 0x98, 8);
    assert(got_rcx == want_rel && got_rip == rip1 && *slot == want_rel);

    /* 1d. Second site +0x1ac395b1 hits cached user32!ReleaseDC */
    *slot = 0ULL;
    uint64_t rip2 = mw_base + 0x1ac395b1ULL;
    memset(g_wb_x86, 0, sizeof(g_wb_x86));
    memcpy(g_wb_x86 + 0x98, &rip2, 8);
    assert(my_determine_action(1, (void *)1, &exc) == 4);
    memcpy(&got_rcx, g_wb_x86 + 0x28, 8);
    assert(got_rcx == want_rel && *slot == want_rel);

    /* 1e. Negative filters: non-NULL, write fault, wrong xor key, opt-out */
    int before_x86 = g_wb_x86_calls;
    exc.far = 0x20ULL;
    assert(my_determine_action(1, (void *)1, &exc) == 1 && g_wb_x86_calls == before_x86);
    exc.far = 0ULL; exc.acc = 2;
    assert(my_determine_action(1, (void *)1, &exc) == 1 && g_wb_x86_calls == before_x86);
    exc.acc = 1; *slot = 0ULL;
    ((uint8_t *)(uintptr_t)(mw_base + 0x1ce81996ULL))[5] = 0x3E;
    memset(g_wb_x86, 0, sizeof(g_wb_x86));
    memcpy(g_wb_x86 + 0x98, &rip1, 8);
    assert(my_determine_action(1, (void *)1, &exc) == 1 && *slot == 0ULL);
    ((uint8_t *)(uintptr_t)(mw_base + 0x1ce81996ULL))[5] = 0x3D;
    g_mw167_releasedc_fix = 0;
    before_x86 = g_wb_x86_calls;
    assert(my_determine_action(1, (void *)1, &exc) == 1 && g_wb_x86_calls == before_x86);

    /* 2. Zero-guest-write GfeSDK!NVGSDK_Create -> -1022 via CrossArch decode_insn trampoline */
    uint8_t *gfe = mmap(NULL, 0x10000, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    assert(gfe != MAP_FAILED);
    build_min_export_dll(gfe, 0x10000U, "GfeSDK.dll", "NVGSDK_Create", 0x4000U, 0x55);
    gfe[0x4001] = 0x48; gfe[0x4002] = 0x89; gfe[0x4003] = 0xE5; gfe[0x4004] = 0x90; gfe[0x4005] = 0x90;
    assert(mprotect(gfe, 0x10000, PROT_READ) == 0);

    /* 2a. Forced JIT skips guest writes if decode_insn is not hooked */
    g_gfesdk_done = 0; g_gfesdk_enabled = 1; g_gfesdk_jit_enabled = 1; g_gfesdk_jit_forced = 1;
    atomic_store(&g_decode_insn_patched, 0);
    atomic_store(&g_framework_init_done, 1);
    try_patch_guest_dll_at((uint64_t)(uintptr_t)gfe, 0, 0, NULL);
    assert(g_gfesdk_done == 1 && gfe[0x4000] == 0x55);

    /* 2b. Armed JIT rewrites entry (+0) to mov eax, -1022 and (+5) to ret with zero guest writes */
    g_gfesdk_done = 0;
    g_mw19_decode_insn_resume = (uint64_t)(uintptr_t)&fake_decode_insn + 16ULL;
    atomic_store(&g_decode_insn_patched, 1);
    try_patch_guest_dll_at((uint64_t)(uintptr_t)gfe, 0, 0, NULL);
    assert(g_gfesdk_done == 1 && atomic_load(&g_mw19_gfesdk_jit_base) == (uint64_t)(uintptr_t)gfe);

    struct { uint64_t pad; uint64_t base; uint64_t end; } dec;
    dec.pad = 0; dec.base = (uint64_t)(uintptr_t)gfe; dec.end = dec.base + 0x10000ULL;
    uint8_t out[8] = {0};
    assert(mw19_decode_insn_tramp(&dec, 0x4000U, out) == 5U);
    assert(out[0] == 0xB8 && out[1] == 0x02 && out[2] == 0xFC && out[3] == 0xFF && out[4] == 0xFF);
    memset(out, 0, sizeof(out));
    assert(mw19_decode_insn_tramp(&dec, 0x4005U, out) == 5U);
    assert(out[0] == 0xC3);
    assert(gfe[0x4000] == 0x55 && gfe[0x4005] == 0x90); /* guest page untouched */

    munmap(gfe, 0x10000);
    munmap(mw_mem, mw_sz + 0x10000U);
    mach_vm_deallocate(mach_task_self(), u32_addr, u32_sz);
    printf("RELEASEDC_AND_GFESDK_OK\n");
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=15.0 \
  -I"$kit/tools" -o "$tmp/test_mw167_releasedc_and_gfesdk" \
  "$tmp/test_mw167_releasedc_and_gfesdk.c" "$tmp/test_mw167_releasedc_and_gfesdk.S" "$kit/tools/mw19-crossarch-tramp.S"
codesign -fs - "$tmp/test_mw167_releasedc_and_gfesdk" >/dev/null 2>&1
rg_out=$("$tmp/test_mw167_releasedc_and_gfesdk" 2>&1)
echo "$rg_out" | grep -Fxq 'RELEASEDC_AND_GFESDK_OK'
echo "$rg_out" | grep -Fq '[mw19-ca] resolved NULL ReleaseDC slot (+0xb25df60) -> user32.dll!ReleaseDC'
echo "$rg_out" | grep -Fq '[mw19-ca] JIT-rewrote GfeSDK!NVGSDK_Create -> -1022'
echo 'PASS mw19-crossarch-nop MW 1.67 ReleaseDC NULL-slot guard and zero-guest-write GfeSDK JIT'
