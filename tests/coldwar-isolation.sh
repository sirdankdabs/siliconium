#!/bin/bash
# Offline checks, all paths and the private server are fixtures.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-$root/kit}
. "$kit/tools/coldwar-crossarch.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/mac" SIL_HOME="$tmp/Siliconium"
home="$SIL_HOME"
export WINEPREFIX="$home/prefix-coldwar-crossarch"
die() { echo "$*" >&2; exit 1; }
users="$WINEPREFIX/drive_c/users"
sourceDir="$HOME/Documents/Call Of Duty Black Ops Cold War/player"
importDir="$users/test/Documents/Call Of Duty Black Ops Cold War/player"
mkdir -p "$users/"{test,Public,Default} "$sourceDir" "$tmp/unrelated"
ln -s "$tmp/unrelated" "$users/other"
ln -s "$HOME/Documents" "$users/test/Documents"
echo original > "$sourceDir/config.ini"
coldwar_documents
test ! -L "$users/test/Documents"
test ! -e "$importDir/config.ini"
test ! -e "$tmp/unrelated/Documents"
test ! -e "$users/Default/Documents"
test ! -e "$users/Public/Documents"
mkdir -p "$home/prefix-coldwar-native"
touch "$home/prefix-coldwar-native/system.reg"
coldwar_documents
cmp "$sourceDir/config.ini" "$importDir/config.ini"
echo local > "$importDir/config.ini"
coldwar_documents
test "$(cat "$sourceDir/config.ini")" = original
test "$(cat "$importDir/config.ini")" = local
mkdir -p "$users/redirected"
ln -s "$tmp/unrelated" "$users/redirected/Documents"
if (coldwar_documents) >/dev/null 2>&1; then exit 1; fi
test -L "$users/redirected/Documents"
test ! -e "$tmp/unrelated/Call Of Duty Black Ops Cold War"
echo "PASS isolated profile, migration and linked folder checks"

sysctl() {
  case "$2" in
    machdep.cpu.brand_string) echo 'Apple M1 Pro' ;;
    hw.memsize) echo 17179869184 ;;
    hw.perflevel0.physicalcpu) echo 8 ;;
    *) return 1 ;;
  esac
}
ioreg() { printf '"gpu-core-count" = %s\n' "$coresForTest"; }
unset COLDWAR_D3DM_MTL4 COLDWAR_METALFX COLDWAR_CA_DRAWABLES COLDWAR_D3DM_BOUNDS_CHECK \
      COLDWAR_D3DM_POSITION_INVARIANCE COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO COLDWAR_D3DM_FLUSH_POS_INF_TO_NAN \
      COLDWAR_D3DM_EXE_OVERRIDE COLDWAR_FLUSH_FRAG_NAN COLDWAR_SKIP_TESS COLDWAR_D3DM_FAST_IR
export MW19_D3DM_MTL4=0 MW19_CA_DRAWABLES=2 MW19_METALFX=0 MW19_D3DM_FAST_IR=1
coresForTest=16
coldwar_graphics
test "$D3DM_MTL4/$D3DM_ENABLE_METALFX/$WINE_METAL_MAX_DRAWABLES/$D3DM_BOUNDS_CHECK/$D3DM_POSITION_INVARIANCE" = '1/1/3/1/0'
test "$DIRHELPER_USER_DIR_SUFFIX" = io.siliconium.coldwar.crossarch.mtl1
coresForTest=14
coldwar_graphics
test "$WINE_METAL_MAX_DRAWABLES" = 2
export COLDWAR_D3DM_MTL4=0 COLDWAR_CA_DRAWABLES=3 COLDWAR_METALFX=0
coldwar_graphics
test "$D3DM_MTL4/$D3DM_ENABLE_METALFX/$WINE_METAL_MAX_DRAWABLES" = '0/0/3'
test "$DIRHELPER_USER_DIR_SUFFIX" = io.siliconium.coldwar.crossarch.mtl0
export COLDWAR_D3DM_MTL4=bad COLDWAR_CA_DRAWABLES=4 COLDWAR_METALFX=bad
coldwar_graphics
test "$D3DM_MTL4/$D3DM_ENABLE_METALFX/$WINE_METAL_MAX_DRAWABLES" = '1/1/2'
test "$MW19_D3DM_MTL4/$MW19_CA_DRAWABLES/$MW19_METALFX/$MW19_D3DM_FAST_IR" = '0/2/0/1'
# Verify IR / override / tessellation toggles isolate Metal shader caches
unset COLDWAR_D3DM_MTL4 COLDWAR_CA_DRAWABLES COLDWAR_METALFX
COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO=1 COLDWAR_D3DM_POSITION_INVARIANCE=1 COLDWAR_FLUSH_FRAG_NAN=0 COLDWAR_SKIP_TESS=1 coldwar_graphics
test "$DIRHELPER_USER_DIR_SUFFIX" = io.siliconium.coldwar.crossarch.mtl1.nan1.pi1.ov1.nt1
COLDWAR_D3DM_FAST_IR=1 coldwar_graphics
test "$DIRHELPER_USER_DIR_SUFFIX" = io.siliconium.coldwar.crossarch.mtl1.fast
coldwar_graphics
test "$DIRHELPER_USER_DIR_SUFFIX" = io.siliconium.coldwar.crossarch.mtl1
echo "PASS Cold War ARM64 graphics defaults, override isolation, and cache suffix keying"

for title in coldwar mw19 bo7 mw4; do
  bin="$home/cache/$title-crossarch-engine/bin"
  mkdir -p "$bin" "$home/prefix-$title-crossarch"
  cat >"$bin/wineserver" <<'SERVER'
#!/bin/bash
printf '%s %s %s\n' "$0" "$WINEPREFIX" "$*" >> "$SIL_HOME/calls"
SERVER
  chmod +x "$bin/wineserver"
done
/bin/bash "$kit/launch.sh" stop coldwar
expected_stop=$(printf '%s %s -k\n%s %s -w' \
  "$home/cache/coldwar-crossarch-engine/bin/wineserver" "$WINEPREFIX" \
  "$home/cache/coldwar-crossarch-engine/bin/wineserver" "$WINEPREFIX")
test "$(cat "$home/calls")" = "$expected_stop"
mv "$WINEPREFIX" "$WINEPREFIX.real"
ln -s "$home/prefix-mw19-crossarch" "$WINEPREFIX"
if /bin/bash "$kit/launch.sh" stop coldwar; then exit 1; fi
test "$(wc -l < "$home/calls")" -eq 2
rm -f "$WINEPREFIX"
mv "$WINEPREFIX.real" "$WINEPREFIX"
echo "PASS only the Cold War server receives Stop"

# Verify M2+ (Apple8+) NaN/Inf guards, M1 preservation, overrides, and sanitized .os<build> suffix
sysctl() {
  case "$2" in
    machdep.cpu.brand_string) echo "${MOCK_CPU:-Apple M1 Pro}" ;;
    hw.memsize) echo 17179869184 ;;
    hw.perflevel0.physicalcpu) echo 8 ;;
    kern.osversion) echo "${MOCK_OSBUILD:-26C62}" ;;
    *) return 1 ;;
  esac
}
unset COLDWAR_OS_BUILD COLDWAR_D3DM_MTL4 COLDWAR_METALFX COLDWAR_CA_DRAWABLES \
      COLDWAR_D3DM_BOUNDS_CHECK COLDWAR_D3DM_POSITION_INVARIANCE \
      COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO COLDWAR_D3DM_FLUSH_POS_INF_TO_NAN \
      COLDWAR_D3DM_EXE_OVERRIDE COLDWAR_FLUSH_FRAG_NAN COLDWAR_SKIP_TESS COLDWAR_D3DM_FAST_IR
MOCK_CPU="Apple M1 Pro" MOCK_OSBUILD="26C62" coldwar_graphics
test "$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$DIRHELPER_USER_DIR_SUFFIX" = "0/0/io.siliconium.coldwar.crossarch.mtl1.os26C62"
MOCK_CPU="Apple M2 Pro" MOCK_OSBUILD="26C62" coldwar_graphics
test "$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$DIRHELPER_USER_DIR_SUFFIX" = "1/1/io.siliconium.coldwar.crossarch.mtl1.nan1.os26C62"
MOCK_CPU="Apple M3 Max" COLDWAR_OS_BUILD="26C62-beta/1!" coldwar_graphics
test "$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$DIRHELPER_USER_DIR_SUFFIX" = "1/1/io.siliconium.coldwar.crossarch.mtl1.nan1.os26C62beta1"
MOCK_CPU="Apple M2 Pro" COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO=0 COLDWAR_D3DM_FLUSH_POS_INF_TO_NAN=0 MOCK_OSBUILD="26C62" coldwar_graphics
test "$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$DIRHELPER_USER_DIR_SUFFIX" = "0/0/io.siliconium.coldwar.crossarch.mtl1.os26C62"
MOCK_CPU="Apple M2 Pro" COLDWAR_D3DM_FAST_IR=1 MOCK_OSBUILD="26C62" coldwar_graphics
test "$D3DM_BOUNDS_CHECK/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$DIRHELPER_USER_DIR_SUFFIX" = "0/0/0/io.siliconium.coldwar.crossarch.mtl1.fast.os26C62"
echo "PASS Cold War M2+ NaN/Inf guards, M1 preservation, overrides, and .os<build> cache suffix"

# Verify MetalFX graceful degradation, GPTK 4 version/ABI warnings, engine sig, and *.so staging check
gptk="$home/cache/gptk4"
overlay="$tmp/stub-overlay.tar.xz"
printf 'stub-overlay' > "$overlay"
mkdir -p "$gptk/D3DMetal.framework/Versions/A" "$gptk/CrossArchitecture.framework/Versions/A" \
         "$gptk/external" "$gptk/wine/aarch64-unix" "$gptk/wine/aarch64-windows"
printf 'D3DMetal-4.0b4\n' > "$gptk/VERSION"
printf 'd3dmetal' > "$gptk/D3DMetal.framework/Versions/A/D3DMetal"
printf 'ca-fw' > "$gptk/CrossArchitecture.framework/Versions/A/CrossArchitecture"
printf 'd3dshared' > "$gptk/external/libd3dshared.dylib"
printf 'libca-so' > "$gptk/wine/aarch64-unix/libcrossarchitecture.so"
for dll in libcrossarchitecture.dll dxgi.dll d3d12core.dll d3d12.dll; do
  printf '%s' "$dll" > "$gptk/wine/aarch64-windows/$dll"
done
os="27.3"
coldwar_check_kit
# Without nvngx-on-metalfx.dll, coldwar_graphics degrades D3DM_ENABLE_METALFX=0 gracefully
mfx_out=$(MOCK_CPU="Apple M2 Pro" coldwar_graphics)
echo "$mfx_out" | grep -Fq "missing nvngx-on-metalfx.dll"
MOCK_CPU="Apple M2 Pro" coldwar_graphics >/dev/null
test "$D3DM_ENABLE_METALFX/$coldwar_metalfx_degraded" = "0/1"
# With nvngx-on-metalfx.dll present, MetalFX stays enabled and engine sig updates
sig1=$(coldwar_engine_sig)
printf 'mfx-dll' > "$gptk/wine/aarch64-windows/nvngx-on-metalfx.dll"
MOCK_CPU="Apple M2 Pro" coldwar_graphics >/dev/null
test "$D3DM_ENABLE_METALFX/$coldwar_metalfx_degraded" = "1/0"
sig2=$(coldwar_engine_sig)
test "$sig1" != "$sig2"
printf 'extra-so' > "$gptk/wine/aarch64-unix/libextra.so"
sig3=$(coldwar_engine_sig)
test "$sig2" != "$sig3"
rm -f "$gptk/wine/aarch64-unix/libextra.so"

cw_wlog="$tmp/cw-warn.log"
: > "$cw_wlog"
if coldwar_warn_gptk4_compat "D3DMetal-4.0b4" "" "$cw_wlog" "27.3" 1 >/dev/null; then exit 1; fi
test ! -s "$cw_wlog"
if coldwar_warn_gptk4_compat "D3DMetal-4.0b3" "" "$cw_wlog" "27.2.1" 1 >/dev/null; then exit 1; fi
coldwar_warn_gptk4_compat "D3DMetal-4.0b3" "" "$cw_wlog" "27.3" 1 >/dev/null
grep -Fq "older than 4.0b4 on macOS 27.3" "$cw_wlog"
: > "$cw_wlog"
coldwar_warn_gptk4_compat "D3DMetal-4.0b5" "" "$cw_wlog" "27.3" 1 >/dev/null
grep -Fq "coldwar-crossarch-abi.sh fell back to standard ABI on newer GPTK 4 (D3DMetal-4.0b5)" "$cw_wlog"
: > "$cw_wlog"
if coldwar_warn_gptk4_compat "D3DMetal-4.0b5" "gptk4b4" "$cw_wlog" "27.3" 1 >/dev/null; then exit 1; fi
if coldwar_warn_gptk4_compat "D3DMetal-4.0b5" "" "$cw_wlog" "27.3" 0 >/dev/null; then exit 1; fi
echo "PASS Cold War GPTK 4 kit/sig checks, MetalFX fallback, and version/ABI warnings"

# Verify bounded wineserver stop escalates to -k9 on hanging -w
hang_ws="$tmp/hang-wineserver"
hang_log="$tmp/hang-ws.log"
cat > "$hang_ws" <<'HANGWS'
#!/bin/bash
printf '%s\n' "$*" >> "$HANG_LOG"
if [ "${1:-}" = "-w" ]; then
  sleep 30
fi
exit 0
HANGWS
chmod +x "$hang_ws"
: > "$hang_log"
HANG_LOG="$hang_log" COLDWAR_WS_STOP_TICKS=2 coldwar_stop_wineserver "$hang_ws"
grep -Fxq -- "-k" "$hang_log"
grep -Fxq -- "-w" "$hang_log"
grep -Fxq -- "-k9" "$hang_log"
echo "PASS Cold War bounded wineserver stop escalates to -k9 on hang"

# Verify cleanup_coldwar stops wineserver when COLDWAR_T9=0 (and preserves it when T9 is open)
cw_clean_calls="$tmp/cw-clean-calls.log"
cat > "$tmp/cw-clean-ws" <<'CWS'
#!/bin/bash
printf '%s\n' "$*" >> "$CW_CLEAN_LOG"
exit 0
CWS
chmod +x "$tmp/cw-clean-ws"
(
  # Extract and exercise cleanup_coldwar logic directly with stubbed WINESERVER
  CW_CLEAN_LOG="$cw_clean_calls"
  export CW_CLEAN_LOG
  WINESERVER="$tmp/cw-clean-ws"
  gpctl=/nonexistent
  dm_bin=/nonexistent
  dm_pid=""
  dm_switched=0
  game_started=0
  cache="$tmp/cw-cache"
  mkdir -p "$cache"
  eval "$(sed -n '/^cleanup_coldwar() {/,/^}/p' "$kit/coldwar.sh")"

  # Case 1: COLDWAR_T9=0, t9_open=0, cw_server_started=1, cw_stop_server_on_exit=1 -> stops wineserver
  : > "$cw_clean_calls"
  COLDWAR_T9=0 t9_open=0 cw_server_started=1 cw_stop_server_on_exit=1 _cw_cleaned=0
  cleanup_coldwar
  grep -Fxq -- "-k" "$cw_clean_calls"
  grep -Fxq -- "-w" "$cw_clean_calls"

  # Case 2: COLDWAR_T9=0, t9_open=1 -> does NOT kill running T9 session's wineserver
  : > "$cw_clean_calls"
  COLDWAR_T9=0 t9_open=1 cw_server_started=1 cw_stop_server_on_exit=1 _cw_cleaned=0
  cleanup_coldwar
  test ! -s "$cw_clean_calls"

  # Case 3: COLDWAR_T9=1, t9_open=0 -> keeps wineserver alive for T9 Mod Manager
  : > "$cw_clean_calls"
  COLDWAR_T9=1 t9_open=0 cw_server_started=1 cw_stop_server_on_exit=1 _cw_cleaned=0
  cleanup_coldwar
  test ! -s "$cw_clean_calls"

  # Case 4: COLDWAR_T9=0 before T9 probe completes (cw_stop_server_on_exit=0) -> does NOT kill wineserver
  : > "$cw_clean_calls"
  COLDWAR_T9=0 t9_open=0 cw_server_started=1 cw_stop_server_on_exit=0 _cw_cleaned=0
  cleanup_coldwar
  test ! -s "$cw_clean_calls"
)
echo "PASS cleanup_coldwar stops wineserver when COLDWAR_T9=0 without disrupting T9 sessions"

# Regression: coldwar_gptk4_version on a >2 MB D3DMetal binary without VERSION must not SIGPIPE under set -euo pipefail
cw_big_gptk="$tmp/gptk4-no-version"
mkdir -p "$cw_big_gptk/D3DMetal.framework/Versions/A"
cw_big_bin="$cw_big_gptk/D3DMetal.framework/Versions/A/D3DMetal"
/usr/bin/python3 -I - "$cw_big_bin" <<'PY'
import sys
with open(sys.argv[1], "wb") as f:
    f.write(b"\x00@(#)PROGRAM:D3DMetal  PROJECT:D3DMetal-4.0b4\x00")
    # >3 MB of printable ASCII tokens so /usr/bin/strings far exceeds the pipe buffer
    chunk = b"D3DMETAL_PAYLOAD_FILLER_0123456789\x00" * 64
    for _ in range(1536):
        f.write(chunk)
    f.write(b"\x00@(#)PROGRAM:D3DMetal  PROJECT:D3DMetal-9.9b9\x00")
PY
test ! -e "$cw_big_gptk/VERSION"
test "$(stat -f '%z' "$cw_big_bin")" -gt 2097152
(
  set -euo pipefail
  got_ver=$(coldwar_gptk4_version "$cw_big_gptk")
  test "$got_ver" = "D3DMetal-4.0b4"
)
echo "PASS coldwar_gptk4_version drains multi-MB D3DMetal binary without SIGPIPE under set -euo pipefail"

# Verify coldwar.sh stop restores displaymode BEFORE stopping wineserver
cw_ord_log="$tmp/cw-stop-order.log"
cw_ord_dm="$tmp/cw-ord-dm"
cat > "$cw_ord_dm" <<'ORDDM'
#!/bin/bash
printf 'dm:%s\n' "$*" >> "$CW_ORD_LOG"
ORDDM
chmod +x "$cw_ord_dm"
cat > "$home/cache/coldwar-crossarch-engine/bin/wineserver" <<'ORDWS'
#!/bin/bash
printf 'ws:%s\n' "$*" >> "$CW_ORD_LOG"
ORDWS
chmod +x "$home/cache/coldwar-crossarch-engine/bin/wineserver"
: > "$cw_ord_log"
CW_ORD_LOG="$cw_ord_log" SIL_DISPLAYMODE_BIN="$cw_ord_dm" /bin/bash "$kit/coldwar.sh" stop
first_dm=$(grep -n '^dm:restore$' "$cw_ord_log" | head -n1 | cut -d: -f1)
first_ws=$(grep -n '^ws:-k$' "$cw_ord_log" | head -n1 | cut -d: -f1)
test -n "$first_dm" && test -n "$first_ws" && test "$first_dm" -lt "$first_ws"
echo "PASS coldwar.sh stop restores displaymode before stopping wineserver"

# Verify coldwar_pre_metal_ca_abort detects pre-Metal CrossArch abort and ignores post-Metal aborts
(
  eval "$(sed -n '/^coldwar_pre_metal_ca_abort() {/,/^}/p' "$kit/coldwar.sh")"
  f1="$tmp/cw-pre.log"
  printf 'header\nassertion failed: ThreadContextRegisterState.cpp:395\n' > "$f1"
  coldwar_pre_metal_ca_abort "$f1" 1
  if coldwar_pre_metal_ca_abort "$f1" 2; then exit 1; fi
  f2="$tmp/cw-post.log"
  printf 'header\n[D3DMetal: init]\nThreadContextRegisterState.cpp:395\n' > "$f2"
  if coldwar_pre_metal_ca_abort "$f2" 1; then exit 1; fi
)
echo "PASS coldwar_pre_metal_ca_abort detects pre-Metal CrossArch aborts accurately"

# Verify coldwar_prefix does NOT pre-start wineserver ahead of wineboot --init,
# starts coldwar_server before regedit, and self-heals broken 0-service prefixes safely.
cw_pfx_body=$(sed -n '/^coldwar_prefix() {/,/^}/p' "$kit/tools/coldwar-crossarch.sh")
printf '%s\n' "$cw_pfx_body" | awk '
  /coldwar_server/ { seen_srv = 1 }
  /wineboot --init/ { if (seen_srv) exit 1; ok_boot = 1 }
  /regedit/ { if (!seen_srv) exit 1; ok_reg = 1 }
  END { exit !(ok_boot && ok_reg) }
'
printf '%s\n' "$cw_pfx_body" | grep -Fq 'WINEMSYNC=0 WINEESYNC=0'
printf '%s\n' "$cw_pfx_body" | grep -Fq 'sil_ca_repair_prefix_services'

. "$kit/tools/crossarch-prefix.sh"
cw_hlth="$tmp/cw-pfx-health"
mkdir -p "$cw_hlth/drive_c/users/player/Documents/Call Of Duty Black Ops Cold War/player"
printf 'cw-user-config\n' > "$cw_hlth/drive_c/users/player/Documents/Call Of Duty Black Ops Cold War/player/config.ini"
printf 'stamp\n' > "$cw_hlth/.sil-coldwar-ca-reg"
printf '999\n' > "$cw_hlth/.update-timestamp"

# Healthy system.reg -> must NOT trigger repair
cat > "$cw_hlth/system.reg" <<'REG'
WINE REGISTRY Version 2

[System\\ControlSet001\\Services\\PlugPlay] 1797391106
"ImagePath"=str(2):"C:\\windows\\system32\\svchost.exe"

[System\\ControlSet001\\Services\\winebus] 1797391108
"DisableHidraw"=dword:00000001
"ImagePath"=str(2):"C:\\windows\\system32\\drivers\\winebus.sys"
"Start"=dword:00000003
REG
if sil_ca_prefix_needs_service_repair "$cw_hlth"; then exit 1; fi

# Broken system.reg (hollow winebus, missing PlugPlay) -> MUST trigger repair
cat > "$cw_hlth/system.reg" <<'REG'
WINE REGISTRY Version 2

[System\\ControlSet001\\Services\\winebus] 1797585276
"DisableHidraw"=dword:00000001
"Enable SDL"=dword:00000001
"Map Controllers"=dword:00000001
REG
sil_ca_prefix_needs_service_repair "$cw_hlth"

# Symlinked prefix must NEVER be touched
ln -s "$cw_hlth" "$tmp/cw-pfx-link"
if sil_ca_prefix_needs_service_repair "$tmp/cw-pfx-link"; then exit 1; fi

# Exercise sil_ca_repair_prefix_services with stubbed wine/wineserver
cw_rep_ev="$tmp/cw-repair-events.log"
: > "$cw_rep_ev"
cat > "$tmp/cw-rep-ws" <<'WS'
#!/bin/bash
printf 'WS|dyld=%s|args=%s\n' "${DYLD_INSERT_LIBRARIES:-}" "$*" >> "$CW_REP_EV"
exit 0
WS
cat > "$tmp/cw-rep-wine" <<'WINE'
#!/bin/bash
printf 'WINE|msync=%s|esync=%s|dyld=%s|args=%s\n' "${WINEMSYNC:-}" "${WINEESYNC:-}" "${DYLD_INSERT_LIBRARIES:-}" "$*" >> "$CW_REP_EV"
if [ "${1:-}" = "wineboot" ] && [ "${2:-}" = "-u" ]; then
  cat > "$WINEPREFIX/system.reg" <<'FIXED'
WINE REGISTRY Version 2

[System\\ControlSet001\\Services\\PlugPlay] 1797637700
"ImagePath"=str(2):"C:\\windows\\system32\\svchost.exe"

[System\\ControlSet001\\Services\\winebus] 1797637702
"ImagePath"=str(2):"C:\\windows\\system32\\drivers\\winebus.sys"
"Start"=dword:00000003
FIXED
fi
exit 0
WINE
chmod +x "$tmp/cw-rep-ws" "$tmp/cw-rep-wine"
CW_REP_EV="$cw_rep_ev" DYLD_INSERT_LIBRARIES="/tmp/ambient.dylib" \
  sil_ca_repair_prefix_services "$cw_hlth" "$tmp/cw-rep-wine" "$tmp/cw-rep-ws" "$tmp/cw-rep.log" "$cw_hlth/.sil-coldwar-ca-reg"
grep -Fq 'WINE|msync=0|esync=0|dyld=|args=reg delete HKLM\System\CurrentControlSet\Enum\ROOT\WINE /f' "$cw_rep_ev"
grep -Fq 'WINE|msync=0|esync=0|dyld=|args=reg delete HKLM\System\CurrentControlSet\Services\winebus /f' "$cw_rep_ev"
grep -Fq 'WINE|msync=0|esync=0|dyld=|args=wineboot -u' "$cw_rep_ev"
test ! -e "$cw_hlth/.update-timestamp"
test ! -e "$cw_hlth/.sil-coldwar-ca-reg"
test "$(cat "$cw_hlth/drive_c/users/player/Documents/Call Of Duty Black Ops Cold War/player/config.ini")" = "cw-user-config"
if sil_ca_prefix_needs_service_repair "$cw_hlth"; then exit 1; fi
echo "PASS Cold War fresh wineboot avoids pre-started wineserver and non-destructive controller service self-heal works"
