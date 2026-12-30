#!/bin/bash
# Offline end-to-end launcher & isolation tests for BO6 (bo6.sh, bo6-crossarch.sh,
# bo6-arm64.reg) using stubbed Wine/wineserver/sc/displaymode/gamepolicyctl and a
# synthetic PE32+ x86-64 sp24-cod.exe. Never touches real games, app, or prefixes.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
orig_kit=${KIT:-$root/kit}

tmp=$(mktemp -d)
decoy_pids=()
cleanup_test() {
  local p
  for p in ${decoy_pids[@]+"${decoy_pids[@]}"}; do
    kill -KILL "$p" 2>/dev/null || true
  done
  rm -rf "$tmp"
}
trap cleanup_test EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

# 0. Verify bo6-arm64.reg required entries
reg="$orig_kit/tools/bo6-arm64.reg"
[ -f "$reg" ] || fail "missing $reg"
for pat in \
  '\[HKEY_LOCAL_MACHINE\\Software\\Microsoft\\Wow64\\amd64\]' \
  '@="libcrossarchitecture\.dll"' \
  '"CurrentBuild"="19045"' \
  '\[HKEY_LOCAL_MACHINE\\Software\\Microsoft\\Windows\\CurrentVersion\\Policies\\System\]' \
  '"EnableLUA"=dword:00000000' \
  '"HwSchMode"=dword:00000002' \
  '"TdrDelay"=dword:0000001e' \
  '"AllowSetGamma"=dword:00000000' \
  '"RetinaMode"="n"' \
  '"ci"="native"' \
  '"d3d12core"="builtin"' \
  '"nvngx"="builtin"' \
  '"DisableHidraw"=dword:00000001' \
  '"Enable SDL"=dword:00000001' \
  '"Map Controllers"=dword:00000001' \
  'Devices\\054c/0ce6' \
  'Devices\\057e/2009'; do
  grep -Eq "$pat" "$reg" || fail "bo6-arm64.reg missing pattern: $pat"
done
pass "bo6-arm64.reg contains all required CrossArch/MacDriver/DllOverrides/winebus entries"

# 1. Build a self-contained disposable kit copy so staging tests never depend on repo files
kit="$tmp/kit"
mkdir -p "$kit/tools" "$kit/payload/bo6" "$kit/payload/bo7" "$kit/payload/mw4" "$kit/payload/dx12"
cp "$orig_kit/bo6.sh" "$kit/bo6.sh"
cp "$orig_kit/tools/bo6-crossarch.sh" "$orig_kit/tools/bo6-profile.sh" "$orig_kit/tools/bo6-detect.sh" "$orig_kit/tools/bo6-arm64.reg" "$orig_kit/tools/crossarch-prefix.sh" "$orig_kit/tools/dx12-common.sh" "$kit/tools/"
[ -f "$orig_kit/tools/bo6-crossarch-abi.sh" ] && cp "$orig_kit/tools/bo6-crossarch-abi.sh" "$kit/tools/"
[ -f "$orig_kit/payload/bo6/libbo6-crossarch-arm64.dylib" ] && cp "$orig_kit/payload/bo6/libbo6-crossarch-arm64.dylib" "$kit/payload/bo6/"
chmod +x "$kit/bo6.sh"
printf 'stub-overlay' > "$kit/payload/bo7/crossarch-overlay.tar.xz"
# Build a real signed arm64 stub dylib for libmw4-msync-vmmap.dylib so dyld loads it cleanly
cat > "$tmp/stub_msync.c" <<'EOF'
void bo6_test_msync_stub(void) {}
EOF
clang -arch arm64 -O2 -dynamiclib -mmacosx-version-min=15.0 \
  -install_name "@rpath/libmw4-msync-vmmap.dylib" \
  -o "$kit/payload/mw4/libmw4-msync-vmmap.dylib" "$tmp/stub_msync.c"
codesign -fs - "$kit/payload/mw4/libmw4-msync-vmmap.dylib" >/dev/null 2>&1
if [ ! -f "$kit/payload/bo6/libbo6-crossarch-arm64.dylib" ]; then
  clang -arch arm64 -O2 -dynamiclib -mmacosx-version-min=15.0 \
    -install_name "@rpath/libbo6-crossarch-arm64.dylib" \
    -o "$kit/payload/bo6/libbo6-crossarch-arm64.dylib" "$tmp/stub_msync.c"
  codesign -fs - "$kit/payload/bo6/libbo6-crossarch-arm64.dylib" >/dev/null 2>&1
fi
clang -arch arm64 -O2 -dynamiclib -mmacosx-version-min=15.0 \
  -install_name "@rpath/libdx12-direct-scanout-arm64.dylib" \
  -o "$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib" "$tmp/stub_msync.c"
codesign -fs - "$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib" >/dev/null 2>&1
clang -arch arm64 -O2 -dynamiclib -mmacosx-version-min=15.0 \
  -install_name "@rpath/libdx12-shader-cache-arm64.dylib" \
  -o "$kit/payload/dx12/libdx12-shader-cache-arm64.dylib" "$tmp/stub_msync.c"
codesign -fs - "$kit/payload/dx12/libdx12-shader-cache-arm64.dylib" >/dev/null 2>&1
clang -arch arm64 -O2 -dynamiclib -mmacosx-version-min=15.0 \
  -install_name "@rpath/libdx12-metal4-opt-arm64.dylib" \
  -o "$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib" "$tmp/stub_msync.c"
codesign -fs - "$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib" >/dev/null 2>&1

# Non-SIP compiled arm64 wrapper so macOS preserves DYLD_INSERT_LIBRARIES for inspection,
# captures it into STUB_DYLD_SEEN, then execs /bin/bash on the real stub handler script.
cat > "$tmp/stub_wrap.c" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
int main(int argc, char **argv) {
    const char *dyld = getenv("DYLD_INSERT_LIBRARIES");
    setenv("STUB_DYLD_SEEN", dyld ? dyld : "", 1);
    unsetenv("DYLD_INSERT_LIBRARIES");
    size_t n = strlen(argv[0]) + 4;
    char *script = malloc(n);
    snprintf(script, n, "%s.sh", argv[0]);
    char **nargv = calloc((size_t)argc + 2, sizeof(char *));
    nargv[0] = "/bin/bash";
    nargv[1] = script;
    for (int i = 1; i < argc; i++) nargv[i + 1] = argv[i];
    execv("/bin/bash", nargv);
    perror("execv");
    return 127;
}
EOF
clang -arch arm64 -O2 -mmacosx-version-min=15.0 -o "$tmp/stub_wrap" "$tmp/stub_wrap.c"
codesign -fs - "$tmp/stub_wrap" >/dev/null 2>&1

# 2. Create synthetic game folder WITH SPACES in its path and valid PE32+ x86-64 sp24-cod.exe
game="$tmp/Call of Duty BO6 Campaign"
mkdir -p "$game/sp24" "$tmp/.MacPacker-9999/Call of Duty BO6 Campaign/sp24"

make_pe64() {
  /usr/bin/python3 -I - "$1" <<'PY'
import struct, sys
buf = bytearray(0x200)
buf[0:2] = b"MZ"
struct.pack_into("<I", buf, 0x3c, 0x80)
buf[0x80:0x84] = b"PE\0\0"
# Machine=AMD64 (0x8664), NumberOfSections=1, SizeOfOptionalHeader=0xF0, Characteristics=0x0022
struct.pack_into("<HHIIIHH", buf, 0x84, 0x8664, 1, 0, 0, 0, 0xF0, 0x0022)
# Optional header PE32+ (0x20b)
struct.pack_into("<H", buf, 0x98, 0x20b)
open(sys.argv[1], "wb").write(buf)
PY
}

make_pe64 "$game/sp24/sp24-cod.exe"
/usr/bin/file -b "$game/sp24/sp24-cod.exe" | grep -q 'PE32+.*x86-64' || fail "synthetic PE32+ generation failed"
printf 'cod24' > "$game/sp24/cod24.txt"
printf 'xpak' > "$game/sp24/sp24a.xpak"
printf 'shared' > "$game/codhq24_shared.xpak"
printf 'driver' > "$game/Randgrid.sys"

# Verbatim !start_sp24.bat structure (CRLF)
/usr/bin/python3 -I - "$game/!start_sp24.bat" "$game/sp24/bootstrap.data.bin" <<'PY'
import sys
bat = "\r\n".join([
    "@echo off",
    "set DRIVERNAME=atvi-randgrid_sr_offline",
    "set EXENAME=sp24-cod.exe",
    "set DIRNAME=sp24",
    "sc query %DRIVERNAME% >nul 2>&1",
    "cd %DIRNAME%",
    "bootstrapper.exe %EXENAME%",
    "rd /s /q %APPDATA%\\r4v3n_steam_files",
]) + "\r\n"
open(sys.argv[1], "wb").write(bat.encode("utf-8"))
# Synthetic bootstrap.data.bin with alternate driver name for fallback test
bdata = b"\x1f\x01\x00\x00\x00\x00\x00\x00" + "sp24-cod.exe".encode("utf-16le").ljust(128, b"\0") + b"atvi-randgrid_bin_test\0"
open(sys.argv[2], "wb").write(bdata)
PY

# 3. Create isolated SIL_HOME + HOME + stub GPTK4 + pre-staged stub CrossArch engine
export HOME="$tmp/home"
export SIL_HOME="$tmp/sil"
mkdir -p "$HOME/Documents" "$SIL_HOME/cache" "$SIL_HOME/logs"

gptk="$SIL_HOME/cache/gptk4"
mkdir -p "$gptk/D3DMetal.framework/Versions/A" \
         "$gptk/CrossArchitecture.framework" \
         "$gptk/external" \
         "$gptk/wine/aarch64-unix" \
         "$gptk/wine/aarch64-windows"
printf 'D3DMetal-4.0b4\n' > "$gptk/VERSION"
printf 'd3dmetal' > "$gptk/D3DMetal.framework/Versions/A/D3DMetal"
printf 'ca-fw' > "$gptk/CrossArchitecture.framework/CrossArchitecture"
printf 'd3dshared' > "$gptk/external/libd3dshared.dylib"
printf 'libca-so' > "$gptk/wine/aarch64-unix/libcrossarchitecture.so"
for dll in libcrossarchitecture.dll dxgi.dll d3d12core.dll d3d12.dll nvngx-on-metalfx.dll; do
  printf '%s' "$dll" > "$gptk/wine/aarch64-windows/$dll"
done

# Pre-stage stub engine with exact sig_expected so bo6_ensure_crossarch_engine uses our stubs without network
eng="$SIL_HOME/cache/bo6-crossarch-engine"
mkdir -p "$eng/bin" "$eng/lib/external" "$eng/lib/wine/aarch64-unix/wine.app" "$eng/lib/wine/aarch64-windows" "$eng/lib/wine/i386-windows"
ln -sfn "$gptk/D3DMetal.framework" "$eng/lib/external/D3DMetal.framework"
ln -sfn "$gptk/CrossArchitecture.framework" "$eng/lib/external/CrossArchitecture.framework"
ln -sfn "$gptk/external/libd3dshared.dylib" "$eng/lib/external/libd3dshared.dylib"
ln -sfn "../../external/libd3dshared.dylib" "$eng/lib/wine/aarch64-unix/d3d12.so"
cp "$gptk/wine/aarch64-unix/libcrossarchitecture.so" "$eng/lib/wine/aarch64-unix/"
cp "$gptk/wine/aarch64-windows/"*.dll "$eng/lib/wine/aarch64-windows/"
printf 'ntdll-so' > "$eng/lib/wine/aarch64-unix/ntdll.so"
printf 'bcrypt32' > "$eng/lib/wine/i386-windows/bcrypt.dll"
for m in ci.dll bcrypt.dll winedevice-ec.exe winedevice.exe services.exe ntoskrnl.exe ntdll.dll kernelbase.dll kernel32.dll win32u.dll winemac.drv \
         winebus.sys winehid.sys hidclass.sys hidparse.sys; do
  printf '%s' "$m" > "$eng/lib/wine/aarch64-windows/$m"
done

events="$tmp/events.log"
sc_state="$tmp/sc.state"
export TEST_EVENTS="$events"
export TEST_SC_STATE="$sc_state"

cp "$tmp/stub_wrap" "$eng/bin/wineserver"
cat > "$eng/bin/wineserver.sh" <<'WS'
#!/bin/bash
printf 'WINESERVER|dyld=%s|pfx=%s|args=%s\n' "${STUB_DYLD_SEEN:-}" "${WINEPREFIX:-}" "$*" >> "$TEST_EVENTS"
exit 0
WS
chmod +x "$eng/bin/wineserver" "$eng/bin/wineserver.sh"

cp "$tmp/stub_wrap" "$eng/bin/wine"
cat > "$eng/bin/wine.sh" <<'WINE'
#!/bin/bash
cwd=$(pwd -P)
printf 'WINE|cwd=%s|dyld=%s|overrides=%s|abi=%s|ss=%s|dismiss=%s|perf=%s|mic=%s|mtl4=%s|mfx=%s|bc=%s|sbm=%s|rm=%s|vram=%s|rgb32=%s|rtz=%s|nan=%s,%s|snm=%s|cache=%s|draw=%s|maxfps=%s|hud=%s|cap=%s|eft=%s|args=%s\n' \
  "$cwd" "${STUB_DYLD_SEEN:-}" "${WINEDLLOVERRIDES:-}" "${SIL_BO6_CA_ABI:-}" \
  "${BO6_CA_SINGLE_STEP-<unset>}" \
  "${BO6_DISMISS_OPTIMAL-<unset>}" "${BO6_PERF_TUNE-<unset>}" "${BO6_MIC_CAPTURE-<unset>}" \
  "${D3DM_MTL4:-}" "${D3DM_ENABLE_METALFX:-}" "${D3DM_BOUNDS_CHECK:-}" \
  "${SIL_BC_STAGE_MASK-<unset>}" "${SIL_MTLFX_REACTIVE_MODE-<unset>}" \
  "${SIL_VRAM_BUDGET_MB-<unset>}" \
  "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS-<unset>}" \
  "${D3DM_FORCE_RTZ_TEXWRITE-<unset>}" \
  "${D3DM_SAMPLE_NAN_TO_ZERO-<unset>}" "${D3DM_FLUSH_POS_INF_TO_NAN-<unset>}" \
  "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}" "${DIRHELPER_USER_DIR_SUFFIX:-}" \
  "${WINE_METAL_MAX_DRAWABLES:-}" \
  "${D3DM_MAX_FPS:-}" "${MTL_HUD_ENABLED:-}" \
  "${SIL_CAP_FIX-<unset>}" "${SIL_EFT_W3D_FIX-<unset>}" "$*" >> "$TEST_EVENTS"

cmd="${1:-}"
case "$cmd" in
  wineboot)
    mkdir -p "$WINEPREFIX/drive_c/windows/system32" "$WINEPREFIX/drive_c/windows/syswow64" \
             "$WINEPREFIX/drive_c/users/player/AppData/Roaming/r4v3n_steam_files"
    cat > "$WINEPREFIX/system.reg" <<'SYSREG'
WINE REGISTRY Version 2

[System\\ControlSet001\\Services\\PlugPlay] 1797637400
"ImagePath"=str(2):"C:\\windows\\system32\\svchost.exe -k LocalSystemNetworkRestricted"

[System\\ControlSet001\\Services\\winebus] 1797637404
"Group"="WinePlugPlay"
"ImagePath"=str(2):"C:\\windows\\system32\\drivers\\winebus.sys"
"Start"=dword:00000003
"Type"=dword:00000001
SYSREG
    if [ "${2:-}" = "--init" ]; then
      ln -sfn "$HOME/Documents" "$WINEPREFIX/drive_c/users/player/Documents"
      printf 'junk' > "$WINEPREFIX/drive_c/users/player/AppData/Roaming/r4v3n_steam_files/cache.dat"
    fi
    exit 0
    ;;
  reg)
    exit 0
    ;;
  regedit)
    [ -f "$WINEPREFIX/drive_c/bo6-arm64.reg" ] || exit 2
    exit 0
    ;;
  sc)
    verb="${2:-}"
    svc="${3:-}"
    case "$verb" in
      query)
        if [ -f "$TEST_SC_STATE" ] && grep -qx "RUNNING:$svc" "$TEST_SC_STATE"; then
          echo "        STATE              : 4  RUNNING"
          exit 0
        elif [ -f "$TEST_SC_STATE" ] && grep -qx "CREATED:$svc" "$TEST_SC_STATE"; then
          echo "        STATE              : 1  STOPPED"
          exit 0
        fi
        exit 1060
        ;;
      create)
        echo "CREATED:$svc" > "$TEST_SC_STATE"
        exit 0
        ;;
      config)
        exit 0
        ;;
      start)
        echo "RUNNING:$svc" > "$TEST_SC_STATE"
        exit 0
        ;;
      stop)
        echo "STOPPED:$svc" > "$TEST_SC_STATE"
        exit 0
        ;;
    esac
    exit 0
    ;;
  *sp24-cod.exe)
    if [ -n "${TEST_ATTEMPT_FILE:-}" ]; then
      att=0
      [ -f "$TEST_ATTEMPT_FILE" ] && att=$(cat "$TEST_ATTEMPT_FILE" 2>/dev/null || echo 0)
      att=$((att + 1))
      printf '%s\n' "$att" > "$TEST_ATTEMPT_FILE"
      if [ "${TEST_GAME_MODE:-}" = "pre_metal_ca_abort_once" ] && [ "$att" = 1 ]; then
        printf '%s\n' "assertion failed: emulated forward to an arm pc that isn't in translated code.  arm_pc=0x17457705840"
        printf '%s\n' "(ThreadContextRegisterState.cpp:395 move_to_instruction_boundary)"
        printf ' '
        exit 134
      elif [ "${TEST_GAME_MODE:-}" = "post_metal_ca_abort" ]; then
        echo "[D3DMetal:LOG:717F] Starting Metal"
        printf '%s\n' "(ThreadContextRegisterState.cpp:395 move_to_instruction_boundary)"
        printf ' '
        exit 134
      fi
    fi
    echo "[D3DMetal:LOG:717F] Starting Metal"
    # Create a 4-byte lock file and r4v3n_steam_files during game run to verify exit cleanup
    printf '1234' > "$cwd/__sp24-cod"
    mkdir -p "$WINEPREFIX/drive_c/users/player/AppData/Roaming/r4v3n_steam_files"
    printf 'temp' > "$WINEPREFIX/drive_c/users/player/AppData/Roaming/r4v3n_steam_files/session.bin"
    exit 0
    ;;
esac
exit 0
WINE
chmod +x "$eng/bin/wine" "$eng/bin/wine.sh"

# Compute exact engine signature using bo6-crossarch's bo6-ca-v2 digest logic
sig_expected=$({
  printf 'bo6-ca-v2\n%s\n' "8c201d6b3f7967790c528579186efd4633e526f759dd956a9ab04cc3514352f9"
  cat "$gptk/VERSION"
  for f in "$kit/payload/bo7/crossarch-overlay.tar.xz" \
           "$gptk/external/libd3dshared.dylib" \
           "$gptk/wine/aarch64-unix/libcrossarchitecture.so" \
           "$gptk/wine/aarch64-windows/libcrossarchitecture.dll" \
           "$gptk/wine/aarch64-windows/dxgi.dll" \
           "$gptk/wine/aarch64-windows/d3d12core.dll" \
           "$gptk/wine/aarch64-windows/d3d12.dll" \
           "$gptk/CrossArchitecture.framework/CrossArchitecture" \
           "$gptk/wine/aarch64-windows/nvngx-on-metalfx.dll"; do
    out=$(/usr/bin/openssl dgst -sha256 -r "$f")
    printf '%s\n' "$out" | LC_ALL=C /usr/bin/sed 's/ \*/  /'
  done
} | /usr/bin/openssl dgst -sha256 -r | awk '{print $1}')
printf '%s\n' "$sig_expected" > "$eng/.sil-bo6-ca-sig"

# Stub displaymode & gamepolicyctl
mock_dm="$tmp/mock-displaymode"
cat > "$mock_dm" <<'DM'
#!/bin/bash
printf 'DISPLAYMODE|args=%s\n' "$*" >> "$TEST_EVENTS"
case "${1:-}" in
  current) echo "2560 1440 120" ;;
  plan) echo "$2 $3 120 1x $2 $3" ;;
  info) printf 'desktop_width=1920\ndesktop_height=1080\ndesktop_kind=1x\n' ;;
  restore|restore-gamma) exit 0 ;;
  *)
    # Hold mode until signaled
    trap 'exit 0' TERM INT
    while true; do sleep 0.05; done
    ;;
esac
DM
chmod +x "$mock_dm"

mock_gpctl="$tmp/mock-gamepolicyctl"
cat > "$mock_gpctl" <<'GP'
#!/bin/bash
printf 'GAMEPOLICYCTL|args=%s\n' "$*" >> "$TEST_EVENTS"
exit 0
GP
chmod +x "$mock_gpctl"

export SIL_DISPLAYMODE_BIN="$mock_dm"
export SIL_GAMEPOLICYCTL_BIN="$mock_gpctl"
export BO6_SC_POLL_DELAY=0.02
export BO6_WATCH_INTERVAL=0.05

# Helper to expect rejection
reject() {
  local want=$1
  shift
  if "$@" > "$tmp/out" 2>&1; then
    fail "expected failure matching '$want', but succeeded"
  fi
  grep -Fq "$want" "$tmp/out" || fail "expected error '$want', got: $(cat "$tmp/out")"
}

# 4. Negative validation checks
unset OWN_BO6_DIR
reject "Choose your Call of Duty: Black Ops 6 Campaign folder" /bin/bash "$kit/bo6.sh" launch

# .MacPacker-* rejection
make_pe64 "$tmp/.MacPacker-9999/Call of Duty BO6 Campaign/sp24/sp24-cod.exe"
printf 'cod24' > "$tmp/.MacPacker-9999/Call of Duty BO6 Campaign/sp24/cod24.txt"
OWN_BO6_DIR="$tmp/.MacPacker-9999/Call of Duty BO6 Campaign" \
  reject "Wait for extraction" /bin/bash "$kit/bo6.sh" launch

# Non-PE32+ fake executable rejection
bad_game="$tmp/Bad BO6"
mkdir -p "$bad_game/sp24"
printf 'not-a-pe' > "$bad_game/sp24/sp24-cod.exe"
printf 'cod24' > "$bad_game/sp24/cod24.txt"
OWN_BO6_DIR="$bad_game" reject "PE32+ x86-64" /bin/bash "$kit/bo6.sh" launch

# Missing corroborating BO6 markers rejection
no_markers="$tmp/No Markers BO6"
mkdir -p "$no_markers/sp24"
make_pe64 "$no_markers/sp24/sp24-cod.exe"
OWN_BO6_DIR="$no_markers" reject "missing Black Ops 6 Campaign data" /bin/bash "$kit/bo6.sh" launch

# Symlink guard on runtime prefix dir
ln -s "$tmp" "$SIL_HOME/prefix-bo6-crossarch"
OWN_BO6_DIR="$game" reject "symlink rejected" /bin/bash "$kit/bo6.sh" launch
if /bin/bash "$kit/bo6.sh" stop >/dev/null 2>&1; then
  fail "bo6.sh stop should reject symlinked prefix-bo6-crossarch"
fi
rm -f "$SIL_HOME/prefix-bo6-crossarch"
pass "folder rejections (.MacPacker-*, non-PE32+, missing markers) and runtime symlink guards"

# 5. Full E2E launch test via sp24/ parent step-up with spaces in path!
# Snapshot game folder before launch (verify zero edits to game files)
before_game_tree=$(cd "$game" && find . -type f | sort | while read -r f; do shasum -a 256 "$f"; done)

: > "$events"
rm -f "$sc_state"
OWN_BO6_DIR="$game/sp24" BO6_DISMISS_OPTIMAL=0 STEAM_BO6_MAXFPS=120 \
  /bin/bash "$kit/bo6.sh" launch > "$tmp/launch.out" 2>&1 || { cat "$tmp/launch.out"; fail "bo6.sh launch failed"; }

# 5a. Verify sp24/ parent step-up + drive_c/bo6 symlink + zero game folder mutation
real_game=$(cd -P "$game" && pwd -P)
[ "$(readlink "$SIL_HOME/prefix-bo6-crossarch/drive_c/bo6")" = "$real_game" ] || \
  fail "drive_c/bo6 symlink did not step up to parent: $(readlink "$SIL_HOME/prefix-bo6-crossarch/drive_c/bo6")"
after_game_tree=$(cd "$game" && find . -type f | sort | while read -r f; do shasum -a 256 "$f"; done)
[ "$before_game_tree" = "$after_game_tree" ] || fail "game folder was mutated!\nBEFORE:\n$before_game_tree\nAFTER:\n$after_game_tree"

# 5b. Verify Documents symlink was unlinked to prefix-local dir & HID/controller drivers synced
[ ! -L "$SIL_HOME/prefix-bo6-crossarch/drive_c/users/player/Documents" ] || fail "Documents symlink was not unlinked"
[ -d "$SIL_HOME/prefix-bo6-crossarch/drive_c/users/player/Documents/Call of Duty/players" ] || fail "prefix-local Documents/Call of Duty/players missing"
for drv in winebus.sys winehid.sys hidclass.sys hidparse.sys; do
  cmp -s "$eng/lib/wine/aarch64-windows/$drv" "$SIL_HOME/prefix-bo6-crossarch/drive_c/windows/system32/drivers/$drv" || \
    fail "system32/drivers/$drv was not synced from engine"
done

# 5c. Verify sc create/start/stop lifecycle with atvi-randgrid_sr_offline
grep -q 'WINE|.*|args=sc create atvi-randgrid_sr_offline type= kernel start= demand binPath= C:\\bo6\\Randgrid\.sys' "$events" || \
  fail "sc create mismatch:\n$(cat "$events")"
grep -q 'WINE|.*|args=sc start atvi-randgrid_sr_offline' "$events" || fail "sc start missing"
grep -q 'WINE|.*|args=sc stop atvi-randgrid_sr_offline' "$events" || fail "sc stop missing"

# 5d. Verify game CWD (sp24), arg (hdeyguxs3zaumvlgvybm2vyc), post-sc overrides, and forwarded env
game_line=$(grep 'args=C:\\bo6\\sp24\\sp24-cod\.exe' "$events" || true)
[ -n "$game_line" ] || fail "sp24-cod.exe launch line missing:\n$(cat "$events")"
echo "$game_line" | grep -Fq "cwd=$real_game/sp24|" || fail "wrong CWD: $game_line"
echo "$game_line" | grep -Fq 'args=C:\bo6\sp24\sp24-cod.exe hdeyguxs3zaumvlgvybm2vyc' || fail "wrong game args: $game_line"
echo "$game_line" | grep -Fq 'ss=1|' || fail "BO6_CA_SINGLE_STEP=1 default not exported on game launch: $game_line"
echo "$game_line" | grep -Fq 'dismiss=0|' || fail "BO6_DISMISS_OPTIMAL=0 not forwarded: $game_line"
echo "$game_line" | grep -Fq 'maxfps=120|' || fail "STEAM_BO6_MAXFPS=120 not propagated: $game_line"
for ov in \
  'ci=n' \
  'discord_game_sdk=n,b' \
  'steam_api64=n,b' \
  'steam_api64_GSE=n,b' \
  'amd_ags_x64=n,b' \
  'amd_fidelityfx_dx12=n,b' \
  'nvapi64,nvngx,_nvngx=b' \
  'd3d12,d3d12core,d3d11,d3d10,dxgi=b' \
  'C:\bo6\sp24\vcruntime140,C:\bo6\sp24\vcruntime140_1,C:\bo6\sp24\msvcp140,C:\bo6\sp24\concrt140=n,b'; do
  echo "$game_line" | grep -Fq "$ov" || fail "missing override '$ov' on game: $game_line"
done
if echo "$game_line" | grep -q 'ucrtbase'; then
  fail "ucrtbase must stay Wine ARM64EC builtin: $game_line"
fi
# Verify pre-sc wine calls NEVER got crack/CRT overrides
if grep -E 'args=(wineboot|regedit|sc )' "$events" | grep -qE 'discord_game_sdk|vcruntime140'; then
  fail "game crack/CRT overrides leaked to wineboot/regedit/sc!"
fi

# 5e. Verify DYLD_INSERT_LIBRARIES strict separation & fresh wineboot ordering:
#   - wineboot --init MUST NOT be preceded by wineserver -p60 (prevents services.exe error 267)
#   - libmw4-msync-vmmap.dylib strictly on wineserver -p60 ONLY
#   - libbo6-crossarch-arm64.dylib strictly on sp24-cod.exe ONLY
wb_init_ln=$(grep -n '^WINE|.*args=wineboot --init$' "$events" | head -n 1 | cut -d: -f1)
first_p60_ln=$(grep -n '^WINESERVER|.*args=-p60$' "$events" | head -n 1 | cut -d: -f1)
[ -n "$wb_init_ln" ] && [ -n "$first_p60_ln" ] && [ "$wb_init_ln" -lt "$first_p60_ln" ] || \
  fail "wineserver -p60 must not start before wineboot --init (wb=$wb_init_ln p60=$first_p60_ln):\n$(cat "$events")"
grep -E 'WINESERVER\|.*args=-p60' "$events" | grep -q 'libmw4-msync-vmmap\.dylib' || \
  fail "wineserver -p60 missing libmw4-msync-vmmap.dylib"
if grep '^WINE|' "$events" | grep -q 'libmw4-msync-vmmap\.dylib'; then
  fail "libmw4-msync-vmmap.dylib leaked to wine/game!"
fi
echo "$game_line" | grep -Fq "dyld=$kit/payload/bo6/libbo6-crossarch-arm64.dylib:$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib:$kit/payload/dx12/libdx12-shader-cache-arm64.dylib:$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib|" || \
  fail "game missing bo6/direct-scanout/shader-cache/metal4-opt dylibs: $game_line"
if echo "$game_line" | grep -q 'libdx12-reflex-sleep'; then
  fail "Invariant #13 violation: libdx12-reflex-sleep chained into BO6: $game_line"
fi
host_mem_bytes=$(/usr/sbin/sysctl -n hw.memsize 2>/dev/null || echo 17179869184)
host_mem_gb=$(( (host_mem_bytes + 536870912) / 1073741824 ))
if [ "$host_mem_gb" -le 12 ]; then host_vram_want="3584"
elif [ "$host_mem_gb" -le 16 ]; then host_vram_want="6144"
elif [ "$host_mem_gb" -le 20 ]; then host_vram_want="8192"
else host_vram_want="<unset>"
fi
host_snm_want="<unset>"
host_snm_tag=""
echo "$game_line" | grep -Fq "sbm=0x100|rm=0|vram=${host_vram_want}|rgb32=1|rtz=1|nan=1,1|snm=${host_snm_want}|" || \
  fail "BO6 default Metal 4 opt env mismatch (host_mem_gb=$host_mem_gb): $game_line"
echo "$game_line" | grep -Eq "cache=[^|]+\\.sbm100\\.snan1\\.fnan1\\.rgb1\\.rtz1(\\.os[^|]+)?\\|" || \
  fail "BO6 default cache tag missing .sbm100/.snan1/.fnan1/.rgb1/.rtz1: $game_line"
if grep -v 'args=C:\\bo6\\sp24\\sp24-cod\.exe' "$events" | grep -qE 'libbo6-crossarch-arm64\.dylib|libdx12-direct-scanout-arm64\.dylib|libdx12-shader-cache-arm64\.dylib|libdx12-metal4-opt-arm64\.dylib'; then
  fail "game shim, Direct Scanout, Shader Cache, or Metal4-Opt dylib leaked to non-game process!"
fi

# 5f. Verify 4-byte __sp24-cod lockfile and r4v3n_steam_files were cleaned on exit
[ ! -e "$game/sp24/__sp24-cod" ] || fail "4-byte __sp24-cod lockfile was not cleaned"
[ ! -e "$SIL_HOME/prefix-bo6-crossarch/drive_c/users/player/AppData/Roaming/r4v3n_steam_files" ] || \
  fail "r4v3n_steam_files was not cleaned on exit"

# 5g. Verify displaymode restore & restore-gamma happen BEFORE sc stop and wineserver -k!
restore_ln=$(grep -n '^DISPLAYMODE|args=restore$' "$events" | tail -n 1 | cut -d: -f1)
gamma_ln=$(grep -n '^DISPLAYMODE|args=restore-gamma$' "$events" | tail -n 1 | cut -d: -f1)
sc_stop_ln=$(grep -n 'args=sc stop atvi-randgrid_sr_offline' "$events" | tail -n 1 | cut -d: -f1)
ws_kill_ln=$(grep -n '^WINESERVER|.*|args=-k$' "$events" | tail -n 1 | cut -d: -f1)
[ -n "$restore_ln" ] && [ -n "$gamma_ln" ] && [ -n "$sc_stop_ln" ] && [ -n "$ws_kill_ln" ] || \
  fail "missing teardown events:\n$(cat "$events")"
[ "$restore_ln" -lt "$sc_stop_ln" ] && [ "$gamma_ln" -lt "$sc_stop_ln" ] && [ "$sc_stop_ln" -lt "$ws_kill_ln" ] || \
  fail "wrong teardown ordering: restore=$restore_ln gamma=$gamma_ln sc_stop=$sc_stop_ln ws_kill=$ws_kill_ln"
grep -q '^GAMEPOLICYCTL|args=game-mode set on$' "$events" || fail "gamepolicyctl on missing"
grep -q '^GAMEPOLICYCTL|args=game-mode set auto$' "$events" || fail "gamepolicyctl auto missing"
pass "E2E launch (sp24/ step-up, spaces, sc lifecycle, CWD, overrides, DYLD separation, restore-before-teardown)"

# 6. Verify BO6_CROSSARCH_NOP=0, BO6_DIRECT_SCANOUT=0, SIL_DIRECT_SCANOUT=0, BO6_MTL_CACHE_CAP_GB=0, SIL_MTL_CACHE_CAP_GB=0, BO6_METAL4_OPT=0, SIL_METAL4_OPT=0, and BO6_CA_SINGLE_STEP=0
: > "$events"
OWN_BO6_DIR="$game" BO6_CROSSARCH_NOP=0 /bin/bash "$kit/bo6.sh" launch > "$tmp/nop0.out" 2>&1 || fail "launch with BO6_CROSSARCH_NOP=0 failed"
game_line0=$(grep 'args=C:\\bo6\\sp24\\sp24-cod\.exe' "$events" || true)
echo "$game_line0" | grep -Fq "dyld=$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib:$kit/payload/dx12/libdx12-shader-cache-arm64.dylib:$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib|" || fail "BO6_CROSSARCH_NOP=0 should keep Direct Scanout + Shader Cache + Metal4-Opt only: $game_line0"
: > "$events"
# BO6_METAL4_OPT=0 alone disables Hooks 1-5 while STILL injecting libdx12-metal4-opt-arm64.dylib for SIL_CAP_FIX=1
OWN_BO6_DIR="$game" BO6_CROSSARCH_NOP=0 BO6_DIRECT_SCANOUT=0 BO6_MTL_CACHE_CAP_GB=0 BO6_METAL4_OPT=0 /bin/bash "$kit/bo6.sh" launch > "$tmp/nop0_ds0_cap1.out" 2>&1 || fail "launch with BO6_METAL4_OPT=0 failed"
game_line0_cap1=$(grep 'args=C:\\bo6\\sp24\\sp24-cod\.exe' "$events" || true)
echo "$game_line0_cap1" | grep -Fq "dyld=$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib|" || fail "BO6_METAL4_OPT=0 should still inject libdx12-metal4-opt-arm64.dylib for SIL_CAP_FIX=1: $game_line0_cap1"
echo "$game_line0_cap1" | grep -Fq 'cap=1|eft=0|' || fail "BO6_METAL4_OPT=0 expected cap=1 eft=0 without converter UUID: $game_line0_cap1"
: > "$events"
OWN_BO6_DIR="$game" BO6_CROSSARCH_NOP=0 BO6_DIRECT_SCANOUT=0 BO6_MTL_CACHE_CAP_GB=0 BO6_METAL4_OPT=0 BO6_CAP_FIX=0 BO6_EFT_W3D_FIX=0 /bin/bash "$kit/bo6.sh" launch > "$tmp/nop0_ds0.out" 2>&1 || fail "launch with all per-title opt-outs failed"
game_line0_ds0=$(grep 'args=C:\\bo6\\sp24\\sp24-cod\.exe' "$events" || true)
echo "$game_line0_ds0" | grep -Fq 'dyld=|' || fail "all per-title opt-outs still injected DYLD_INSERT_LIBRARIES: $game_line0_ds0"
echo "$game_line0_ds0" | grep -Fq 'cap=0|eft=0|' || fail "BO6_CAP_FIX=0 BO6_EFT_W3D_FIX=0 not exported as 0/0: $game_line0_ds0"
: > "$events"
OWN_BO6_DIR="$game" BO6_CROSSARCH_NOP=0 SIL_DIRECT_SCANOUT=0 SIL_MTL_CACHE_CAP_GB=0 SIL_METAL4_OPT=0 SIL_CAP_FIX=0 SIL_EFT_W3D_FIX=0 /bin/bash "$kit/bo6.sh" launch > "$tmp/nop0_silds0.out" 2>&1 || fail "launch with SIL_*=0 failed"
game_line0_silds0=$(grep 'args=C:\\bo6\\sp24\\sp24-cod\.exe' "$events" || true)
echo "$game_line0_silds0" | grep -Fq 'dyld=|' || fail "all global SIL_*=0 opt-outs still injected DYLD_INSERT_LIBRARIES: $game_line0_silds0"
echo "$game_line0_silds0" | grep -Fq 'cap=0|eft=0|' || fail "SIL_CAP_FIX=0 SIL_EFT_W3D_FIX=0 not exported as 0/0: $game_line0_silds0"
: > "$events"
OWN_BO6_DIR="$game" BO6_CA_SINGLE_STEP=0 /bin/bash "$kit/bo6.sh" launch > "$tmp/ss0.out" 2>&1 || fail "launch with BO6_CA_SINGLE_STEP=0 failed"
game_line_ss0=$(grep 'args=C:\\bo6\\sp24\\sp24-cod\.exe' "$events" || true)
echo "$game_line_ss0" | grep -Fq 'ss=0|' || fail "BO6_CA_SINGLE_STEP=0 override not honored: $game_line_ss0"
echo "$game_line_ss0" | grep -Fq "dyld=$kit/payload/bo6/libbo6-crossarch-arm64.dylib:$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib:$kit/payload/dx12/libdx12-shader-cache-arm64.dylib:$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib|" || fail "BO6_CA_SINGLE_STEP=0 should still inject all 4 dylibs: $game_line_ss0"
echo "$game_line_ss0" | grep -Fq "sbm=0x100|rm=0|vram=${host_vram_want}|rgb32=1|rtz=1|nan=1,1|snm=${host_snm_want}|" || fail "default BO6 launch should export sbm=0x100, rm=0, vram=$host_vram_want, rgb32=1, rtz=1, nan=1,1, snm=$host_snm_want: $game_line_ss0"
: > "$events"
OWN_BO6_DIR="$game" BO6_STAGE_BC=0 BO6_SAMPLE_NAN_STAGE_MASK=off SIL_SAMPLE_NAN_STAGE_MASK=0x100 BO6_MTLFX_REACTIVE_MODE=off BO6_VRAM_BUDGET_MB=0 BO6_D3DM_RGB32_TYPED_BUFFERS=0 BO6_D3DM_FORCE_RTZ_TEXWRITE=0 /bin/bash "$kit/bo6.sh" launch > "$tmp/rgb0_rtz0.out" 2>&1 || fail "launch with BO6 opt-outs failed"
game_line_rgb0=$(grep 'args=C:\\bo6\\sp24\\sp24-cod\.exe' "$events" || true)
echo "$game_line_rgb0" | grep -Fq 'sbm=<unset>|rm=<unset>|vram=<unset>|rgb32=0|rtz=0|nan=1,1|snm=<unset>|' || fail "BO6 stage-bc/snm/reactive/vram/rgb32/rtz opt-outs not honored: $game_line_rgb0"
echo "$game_line_rgb0" | grep -Eq 'cache=[^|]+\.snan1\.fnan1\.rgb0\.rtz0(\.os[^|]+)?\|' || fail "BO6 rgb32=0 rtz=0 did not isolate cache suffix: $game_line_rgb0"
if echo "$game_line_rgb0" | grep -Eq '\.(sbm|snm)'; then
  fail "BO6_STAGE_BC=0 / BO6_SAMPLE_NAN_STAGE_MASK=off unexpectedly tagged .sbm/.snm in cache suffix: $game_line_rgb0"
fi
: > "$events"
OWN_BO6_DIR="$game" BO6_VRAM_BUDGET_MB=5120 /bin/bash "$kit/bo6.sh" launch > "$tmp/vram5120.out" 2>&1 || fail "launch with BO6_VRAM_BUDGET_MB=5120 failed"
game_line_vram=$(grep 'args=C:\\bo6\\sp24\\sp24-cod\.exe' "$events" || true)
echo "$game_line_vram" | grep -Fq "sbm=0x100|rm=0|vram=5120|rgb32=1|rtz=1|nan=1,1|snm=${host_snm_want}|" || fail "BO6_VRAM_BUDGET_MB=5120 override not honored: $game_line_vram"
echo "$game_line_vram" | grep -Eq "cache=[^|]+\\.sbm100\\.snan1\\.fnan1\\.rgb1\\.rtz1${host_snm_tag}(\\.os[^|]+)?\\|" || fail "BO6_VRAM_BUDGET_MB=5120 unexpectedly changed shader cache tag: $game_line_vram"
pass "BO6_CROSSARCH_NOP=0, BO6_DIRECT_SCANOUT=0, BO6_METAL4_OPT=0, BO6_STAGE_BC=0, BO6_SAMPLE_NAN_STAGE_MASK=off, BO6_MTLFX_REACTIVE_MODE=off, BO6_VRAM_BUDGET_MB, BO6_CA_SINGLE_STEP=0, BO6_D3DM_RGB32_TYPED_BUFFERS, and BO6_D3DM_FORCE_RTZ_TEXWRITE honored"

# 7. Verify lockfile safety (ignore symlinks and non-4-byte files) & symlinked r4v3n_steam_files safety
keep_4b="$tmp/keep-4b"
printf 'KEEP' > "$keep_4b"
ln -s "$keep_4b" "$game/sp24/__sp24-cod"
printf '12345' > "$game/sp24/__cod"   # 5 bytes -> must NOT be removed
printf '1234' > "$game/__sp24-cod"    # 4-byte regular file -> MUST be removed

outside_r4v3n="$tmp/outside-r4v3n"
mkdir -p "$outside_r4v3n"
printf 'precious' > "$outside_r4v3n/save.bin"
ln -s "$outside_r4v3n" "$SIL_HOME/prefix-bo6-crossarch/drive_c/users/player/AppData/Roaming/r4v3n_steam_files"

# Source bo6_clear_locks & bo6_clean_r4v3n_files directly via bo6.sh stop
: > "$events"
printf 'atvi-randgrid_sr_offline\n' > "$SIL_HOME/cache/bo6-crossarch/driver.name"
OWN_BO6_DIR="$game" /bin/bash "$kit/bo6.sh" stop
[ ! -e "$game/__sp24-cod" ] || fail "4-byte regular __sp24-cod should be removed"
[ -L "$game/sp24/__sp24-cod" ] && [ "$(cat "$keep_4b")" = "KEEP" ] || fail "symlinked __sp24-cod or its target was touched!"
[ -f "$game/sp24/__cod" ] && [ "$(cat "$game/sp24/__cod")" = "12345" ] || fail "non-4-byte __cod was removed!"
[ -L "$SIL_HOME/prefix-bo6-crossarch/drive_c/users/player/AppData/Roaming/r4v3n_steam_files" ] && \
  [ "$(cat "$outside_r4v3n/save.bin")" = "precious" ] || fail "symlinked r4v3n_steam_files target was touched!"
rm -f "$game/sp24/__sp24-cod" "$game/sp24/__cod" \
      "$SIL_HOME/prefix-bo6-crossarch/drive_c/users/player/AppData/Roaming/r4v3n_steam_files"

# Verify bo6.sh stop also restores displaymode BEFORE sc stop & wineserver -k
s_restore=$(grep -n '^DISPLAYMODE|args=restore$' "$events" | head -n 1 | cut -d: -f1)
s_sc_stop=$(grep -n 'args=sc stop atvi-randgrid_sr_offline' "$events" | head -n 1 | cut -d: -f1)
s_ws_kill=$(grep -n '^WINESERVER|.*|args=-k$' "$events" | head -n 1 | cut -d: -f1)
[ -n "$s_restore" ] && [ -n "$s_sc_stop" ] && [ -n "$s_ws_kill" ] && \
  [ "$s_restore" -lt "$s_sc_stop" ] && [ "$s_sc_stop" -lt "$s_ws_kill" ] || \
  fail "bo6.sh stop wrong ordering: restore=$s_restore sc_stop=$s_sc_stop ws_kill=$s_ws_kill"
pass "lockfile safety (4-byte regular only), symlinked r4v3n_steam_files protection, and bo6.sh stop ordering"

# 8. Verify bootstrap.data.bin driver fallback & resilient !start_sp24.bat arg parsing
mv "$game/!start_sp24.bat" "$tmp/orig.bat"
: > "$events"
OWN_BO6_DIR="$game" /bin/bash "$kit/bo6.sh" launch > "$tmp/bin.out" 2>&1 || fail "launch without bat failed"
grep -q 'args=sc create atvi-randgrid_bin_test ' "$events" || fail "bootstrap.data.bin driver fallback failed:\n$(cat "$events")"

# Tricky !start_sp24.bat containing 'if exist sp24-cod.exe goto' & 'taskkill /f /im sp24-cod.exe >nul 2>&1'
cat > "$game/!start_sp24.bat" <<'BAT'
@echo off
set DRIVERNAME=atvi-randgrid_sr_offline
set EXENAME=sp24-cod.exe
if exist sp24-cod.exe goto startgame
:startgame
taskkill /f /im sp24-cod.exe >nul 2>&1
bootstrapper.exe %EXENAME%
BAT
: > "$events"
OWN_BO6_DIR="$game" /bin/bash "$kit/bo6.sh" launch > "$tmp/tricky.out" 2>&1 || fail "launch with tricky bat failed"
tricky_line=$(grep 'args=C:\\bo6\\sp24\\sp24-cod\.exe' "$events" || true)
echo "$tricky_line" | grep -Fq 'args=C:\bo6\sp24\sp24-cod.exe hdeyguxs3zaumvlgvybm2vyc' || \
  fail "bo6_detect_launch_args misparsed non-launch batch line: $tricky_line"
pass "bootstrap.data.bin driver fallback and resilient !start_sp24.bat arg parsing"

# 9. Verify Documents symlink pointing outside $HOME/Documents is rejected cleanly
outside_docs="$tmp/outside-docs"
mkdir -p "$outside_docs"
rm -rf "$SIL_HOME/prefix-bo6-crossarch/drive_c/users/player/Documents"
ln -s "$outside_docs" "$SIL_HOME/prefix-bo6-crossarch/drive_c/users/player/Documents"
OWN_BO6_DIR="$game" reject "Documents symlink points outside" /bin/bash "$kit/bo6.sh" launch
[ -L "$SIL_HOME/prefix-bo6-crossarch/drive_c/users/player/Documents" ] || fail "outside Documents symlink should remain untouched on rejection"
[ ! -e "$outside_docs/Call of Duty" ] || fail "created directory inside outside symlink target!"
rm -f "$SIL_HOME/prefix-bo6-crossarch/drive_c/users/player/Documents"
mkdir -p "$SIL_HOME/prefix-bo6-crossarch/drive_c/users/player/Documents/Call of Duty/players"
pass "Documents symlink pointing outside HOME/Documents is rejected without creating files"

# 10. Sandbox bo6.sh stop MUST NOT run host-wide pkill against foreign C:\bo6\ processes
#     (while still terminating processes owned by its own sandbox launch.pid)
/usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\bo6\sp24\sp24-cod.exe' 'hdeyguxs3zaumvlgvybm2vyc' &
foreign_game_pid=$!
decoy_pids+=("$foreign_game_pid")
/usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\bo6\sp24\codCrashHandler.exe' &
foreign_crash_pid=$!
decoy_pids+=("$foreign_crash_pid")
/usr/bin/python3 -I -c 'import time; time.sleep(30)' 'sandbox-owned-session' &
sandbox_lock_pid=$!
decoy_pids+=("$sandbox_lock_pid")
printf '%s\n' "$sandbox_lock_pid" > "$SIL_HOME/cache/bo6-crossarch/launch.pid"

OWN_BO6_DIR="$game" /bin/bash "$kit/bo6.sh" stop
sleep 0.15
kill -0 "$foreign_game_pid" 2>/dev/null || fail "sandbox bo6.sh stop killed foreign C:\\bo6\\sp24\\sp24-cod.exe process!"
kill -0 "$foreign_crash_pid" 2>/dev/null || fail "sandbox bo6.sh stop killed foreign C:\\bo6\\sp24\\codCrashHandler.exe process!"
if kill -0 "$sandbox_lock_pid" 2>/dev/null; then
  fail "sandbox bo6.sh stop failed to terminate its own launch.pid process!"
fi
kill -KILL "$foreign_game_pid" "$foreign_crash_pid" 2>/dev/null || true
wait "$foreign_game_pid" "$foreign_crash_pid" "$sandbox_lock_pid" 2>/dev/null || true
pass "sandbox bo6.sh stop scopes teardown strictly to SIL_HOME (zero host-wide pkill)"

# 11. Pre-Metal CrossArch ThreadContextRegisterState.cpp rc=134 triggers single auto-retry,
#     while post-Metal rc=134 NEVER retries.
rm -f "$tmp/att1" "$tmp/att2"
OWN_BO6_DIR="$game" TEST_GAME_MODE=pre_metal_ca_abort_once TEST_ATTEMPT_FILE="$tmp/att1" \
  /bin/bash "$kit/bo6.sh" launch > "$tmp/retry1.out" 2>&1 || { cat "$tmp/retry1.out"; fail "pre-Metal rc=134 did not auto-retry cleanly"; }
[ "$(cat "$tmp/att1" 2>/dev/null || echo 0)" = "2" ] || fail "expected 2 attempts for pre-Metal rc=134, got: $(cat "$tmp/att1" 2>/dev/null || echo 0)"
grep -Fq "Retrying once" "$tmp/retry1.out" || fail "missing retry step message:\n$(cat "$tmp/retry1.out")"

OWN_BO6_DIR="$game" TEST_GAME_MODE=post_metal_ca_abort TEST_ATTEMPT_FILE="$tmp/att2" \
  reject "exited unexpectedly (code 134)" /bin/bash "$kit/bo6.sh" launch
[ "$(cat "$tmp/att2" 2>/dev/null || echo 0)" = "1" ] || fail "post-Metal rc=134 unexpectedly retried: $(cat "$tmp/att2" 2>/dev/null || echo 0)"
pass "pre-Metal CrossArch rc=134 auto-retries once while post-Metal rc=134 never retries"

# 12. macOS 27.3 / Apple M2+ NaN/Inf guards, OS build cache suffix, CrossArch binary check,
#     engine signature invalidation, MetalFX graceful fallback, and GPTK 4 version/ABI warnings.
(
  home="$SIL_HOME"
  bo6_gptk4_dir="$gptk"
  bo6_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"
  . "$kit/tools/bo6-crossarch.sh"

  # 12a. M1 vs M2+ NaN/Inf defaults, explicit overrides, FAST_IR, Hook 5 VRAM scaling, and sanitized .os<build> suffix
  sysctl() {
    case "${2:-}" in
      machdep.cpu.brand_string) echo "${MOCK_CPU:-Apple M1 Pro}" ;;
      hw.memsize) echo "${MOCK_MEM:-17179869184}" ;;
      kern.osversion) echo "${MOCK_OSBUILD:-26C62}" ;;
      *) return 1 ;;
    esac
  }
  unset BO6_OS_BUILD BO6_D3DM_MTL4 BO6_METALFX BO6_D3DM_FAST_IR BO6_D3DM_BOUNDS_CHECK \
        BO6_D3DM_SAMPLE_NAN_TO_ZERO BO6_D3DM_FLUSH_POS_INF_TO_NAN BO6_D3DM_POSITION_INVARIANCE \
        BO6_D3DM_RGB32_TYPED_BUFFERS D3DM_SUPPORT_RGB32_TYPED_BUFFERS \
        BO6_D3DM_FORCE_RTZ_TEXWRITE D3DM_FORCE_RTZ_TEXWRITE \
        BO6_SAMPLE_NAN_STAGE_MASK SIL_SAMPLE_NAN_STAGE_MASK \
        BO6_D3DM_EXE_OVERRIDE BO6_FLUSH_FRAG_NAN BO6_SKIP_TESS BO6_CACHE_SUFFIX \
        BO6_AIR_DISCARD_NORETURN BO6_METALFE_REASSOCIATE BO6_AGX3_HOIST \
        BO6_VRAM_BUDGET_MB SIL_VRAM_BUDGET_MB BO6_IR_FLUSH_FRAG_NAN SIL_IR_FLUSH_FRAG_NAN

  BO6_OS_VERSION="27.3" MOCK_CPU="Apple M1 Pro" MOCK_OSBUILD="26C62" bo6_graphics
  [ "$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$D3DM_EXE_OVERRIDE/${SIL_MTLFX_REACTIVE_MODE-<unset>}/${SIL_IR_COHERENT_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "1/1/1/1/<unset>/gotg.exe/0/<unset>/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.os26C62" ] || \
    fail "M1 safety triad/.os<build> mismatch: $D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$D3DM_EXE_OVERRIDE/${SIL_MTLFX_REACTIVE_MODE-<unset>}/${SIL_IR_COHERENT_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX"

  # M5+ (Apple10+) keeps nan=1,1 + rtz=1 + rgb32=1 while leaving SIL_SAMPLE_NAN_STAGE_MASK unset
  BO6_OS_VERSION="27.3" MOCK_CPU="Apple M5 Pro" MOCK_OSBUILD="26C62" bo6_graphics
  [ "$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "1/1/1/1/<unset>/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.os26C62" ] || \
    fail "M5 Pro safety triad mismatch: $D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX"

  # Hook 5 universal RAM scaling across 8..64 GB (incl. 16->32 GB repeated-call non-bleed via bo6_auto_vram_mb)
  GB=1073741824
  for spec in "8:3584" "12:3584" "16:6144" "18:8192" "20:8192" "24:<unset>" "32:<unset>" "64:<unset>"; do
    IFS=: read -r ram want <<< "$spec"
    BO6_OS_VERSION="27.3" MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((ram*GB)) MOCK_OSBUILD="26C62" bo6_graphics
    [ "${SIL_VRAM_BUDGET_MB-<unset>}" = "$want" ] || \
      fail "bo6_graphics RAM=${ram}GB SIL_VRAM_BUDGET_MB expected $want, got ${SIL_VRAM_BUDGET_MB-<unset>}"
    [ "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.os26C62" ] || \
      fail "bo6_graphics VRAM budget changed cache suffix: $DIRHELPER_USER_DIR_SUFFIX"
  done
  BO6_OS_VERSION="27.3" MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((16*GB)) BO6_VRAM_BUDGET_MB=0 MOCK_OSBUILD="26C62" bo6_graphics
  [ "${SIL_VRAM_BUDGET_MB-<unset>}" = "<unset>" ] || fail "BO6_VRAM_BUDGET_MB=0 did not unset SIL_VRAM_BUDGET_MB"
  BO6_OS_VERSION="27.3" MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((16*GB)) BO6_VRAM_BUDGET_MB=1024 MOCK_OSBUILD="26C62" bo6_graphics
  [ "${SIL_VRAM_BUDGET_MB-<unset>}" = "<unset>" ] || fail "invalid BO6_VRAM_BUDGET_MB=1024 did not fail closed"
  BO6_OS_VERSION="27.3" MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((32*GB)) BO6_VRAM_BUDGET_MB=5120 MOCK_OSBUILD="26C62" bo6_graphics
  [ "${SIL_VRAM_BUDGET_MB-<unset>}" = "5120" ] || fail "BO6_VRAM_BUDGET_MB=5120 override failed on 32GB"
  unset SIL_VRAM_BUDGET_MB
  BO6_OS_VERSION="27.3" MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((16*GB)) BO6_METAL4_OPT=0 SIL_IR_FLUSH_FRAG_NAN=1 MOCK_OSBUILD="26C62" bo6_graphics
  [ "${SIL_VRAM_BUDGET_MB-<unset>}/${SIL_IR_FLUSH_FRAG_NAN-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}" = "<unset>/<unset>/<unset>" ] || \
    fail "BO6_METAL4_OPT=0 did not unset SIL_VRAM_BUDGET_MB/SIL_IR_FLUSH_FRAG_NAN/SIL_SAMPLE_NAN_STAGE_MASK"
  [ "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.bo6.crossarch.mtl1.bc1.snan1.fnan1.rgb1.rtz1.os26C62" ] || \
    fail "BO6_METAL4_OPT=0 leaked .sbm/.snm/.ffn tag: $DIRHELPER_USER_DIR_SUFFIX"
  unset SIL_IR_FLUSH_FRAG_NAN
  BO6_OS_VERSION="27.3" MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((16*GB)) SIL_IR_FLUSH_FRAG_NAN=0 MOCK_OSBUILD="26C62" bo6_graphics
  [ "${SIL_IR_FLUSH_FRAG_NAN-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "0/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ffn0.os26C62" ] || \
    fail "BO6 SIL_IR_FLUSH_FRAG_NAN=0 cache isolation mismatch: ${SIL_IR_FLUSH_FRAG_NAN-<unset>}/$DIRHELPER_USER_DIR_SUFFIX"
  unset SIL_IR_FLUSH_FRAG_NAN
  BO6_OS_VERSION="27.3" MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((16*GB)) BO6_IR_FLUSH_FRAG_NAN=1 SIL_IR_FLUSH_FRAG_NAN=0 MOCK_OSBUILD="26C62" bo6_graphics
  [ "${SIL_IR_FLUSH_FRAG_NAN-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "1/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ffn1.os26C62" ] || \
    fail "BO6 BO6_IR_FLUSH_FRAG_NAN=1 precedence/tag mismatch: ${SIL_IR_FLUSH_FRAG_NAN-<unset>}/$DIRHELPER_USER_DIR_SUFFIX"
  unset SIL_IR_FLUSH_FRAG_NAN
  BO6_OS_VERSION="27.3" MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((16*GB)) BO6_IR_FLUSH_FRAG_NAN=off SIL_IR_FLUSH_FRAG_NAN=1 MOCK_OSBUILD="26C62" bo6_graphics
  [ "${SIL_IR_FLUSH_FRAG_NAN-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "<unset>/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.os26C62" ] || \
    fail "BO6 BO6_IR_FLUSH_FRAG_NAN=off did not unset/omit .ffn: ${SIL_IR_FLUSH_FRAG_NAN-<unset>}/$DIRHELPER_USER_DIR_SUFFIX"
  unset SIL_IR_FLUSH_FRAG_NAN
  (
    kit="$tmp/no-m4-bo6-kit"
    BO6_OS_VERSION="27.3" MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((16*GB)) SIL_IR_FLUSH_FRAG_NAN=1 MOCK_OSBUILD="26C62" bo6_graphics
    [ "${SIL_VRAM_BUDGET_MB-<unset>}/${SIL_IR_FLUSH_FRAG_NAN-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}" = "<unset>/<unset>/<unset>" ] || \
      fail "missing dylib did not unset SIL_VRAM_BUDGET_MB/SIL_IR_FLUSH_FRAG_NAN/SIL_SAMPLE_NAN_STAGE_MASK"
    [ "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.bo6.crossarch.mtl1.bc1.snan1.fnan1.rgb1.rtz1.os26C62" ] || \
      fail "missing dylib leaked .sbm/.snm/.ffn tag: $DIRHELPER_USER_DIR_SUFFIX"
  )

  BO6_OS_VERSION="27.3" MOCK_CPU="Apple M2 Pro" MOCK_OSBUILD="26C62" bo6_graphics
  [ "$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/$D3DM_FORCE_RTZ_TEXWRITE/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "1/1/1/1/<unset>/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.os26C62" ] || \
    fail "M2 Pro NaN/RTZ/RGB32/.os<build> mismatch: $D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/$D3DM_FORCE_RTZ_TEXWRITE/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX"

  BO6_OS_VERSION="27.3" MOCK_CPU="Apple M2 Max" BO6_OS_BUILD="26C62-beta/1!" bo6_graphics
  [ "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.os26C62beta1" ] || \
    fail "BO6_OS_BUILD sanitization mismatch: $DIRHELPER_USER_DIR_SUFFIX"

  BO6_OS_VERSION="27.3" MOCK_CPU="Apple M2 Pro" BO6_D3DM_SAMPLE_NAN_TO_ZERO=0 BO6_D3DM_FLUSH_POS_INF_TO_NAN=0 BO6_OS_BUILD="26C62" bo6_graphics
  [ "$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "0/0/<unset>/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.rgb1.rtz1.os26C62" ] || \
    fail "M2 explicit NaN=0 override failed: $D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX"

  BO6_OS_VERSION="27.3" MOCK_CPU="Apple M1 Pro" BO6_D3DM_FORCE_RTZ_TEXWRITE=0 BO6_OS_BUILD="26C62" bo6_graphics
  [ "${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "0/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz0.os26C62" ] || \
    fail "BO6_D3DM_FORCE_RTZ_TEXWRITE=0 override failed: ${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/$DIRHELPER_USER_DIR_SUFFIX"
  unset D3DM_FORCE_RTZ_TEXWRITE

  BO6_OS_VERSION="27.3" MOCK_CPU="Apple M1 Pro" BO6_D3DM_FORCE_RTZ_TEXWRITE=off D3DM_FORCE_RTZ_TEXWRITE=1 BO6_OS_BUILD="26C62" bo6_graphics
  [ "${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "<unset>/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.os26C62" ] || \
    fail "BO6_D3DM_FORCE_RTZ_TEXWRITE=off override failed: ${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/$DIRHELPER_USER_DIR_SUFFIX"

  BO6_OS_VERSION="27.3" MOCK_CPU="Apple M1 Pro" BO6_SAMPLE_NAN_STAGE_MASK=off SIL_SAMPLE_NAN_STAGE_MASK=0x100 BO6_OS_BUILD="26C62" bo6_graphics
  [ "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "<unset>/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.os26C62" ] || \
    fail "BO6_SAMPLE_NAN_STAGE_MASK=off override failed: ${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX"

  BO6_OS_VERSION="27.3" MOCK_CPU="Apple M5 Max" BO6_SAMPLE_NAN_STAGE_MASK=0x104 BO6_OS_BUILD="26C62" bo6_graphics
  [ "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "0x104/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.snm104.os26C62" ] || \
    fail "M5 explicit BO6_SAMPLE_NAN_STAGE_MASK=0x104 override failed: ${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX"
  unset SIL_SAMPLE_NAN_STAGE_MASK

  BO6_OS_VERSION="27.3" MOCK_CPU="Apple M2 Pro" BO6_D3DM_FAST_IR=1 BO6_OS_BUILD="26C62" bo6_graphics
  [ "$D3DM_BOUNDS_CHECK/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "0/0/0/0/<unset>/<unset>/io.siliconium.bo6.crossarch.mtl1.bc0.rgb0.os26C62" ] || \
    fail "M2 FAST_IR=1 override failed: $D3DM_BOUNDS_CHECK/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX"

  # 12b. CrossArchitecture binary pre-flight check & engine signature invalidation on DLL/CA changes
  BO6_OS_VERSION="27.3" bo6_has_gptk4_crossarch || fail "bo6_has_gptk4_crossarch should succeed with valid stub GPTK4"
  sig_base=$(bo6_crossarch_engine_sig)
  [ "$sig_base" = "$sig_expected" ] || fail "bo6_crossarch_engine_sig mismatch: $sig_base vs $sig_expected"

  mv "$gptk/CrossArchitecture.framework/CrossArchitecture" "$tmp/ca.bak"
  if BO6_OS_VERSION="27.3" bo6_has_gptk4_crossarch; then
    fail "bo6_has_gptk4_crossarch must fail when CrossArchitecture binary is missing"
  fi
  printf 'ca-fw-v2' > "$gptk/CrossArchitecture.framework/CrossArchitecture"
  sig_ca2=$(bo6_crossarch_engine_sig)
  [ "$sig_ca2" != "$sig_base" ] || fail "CrossArchitecture binary change did not invalidate engine signature"
  mv -f "$tmp/ca.bak" "$gptk/CrossArchitecture.framework/CrossArchitecture"

  printf 'nvapi-v1' > "$gptk/wine/aarch64-windows/nvapi64.dll"
  sig_nvapi=$(bo6_crossarch_engine_sig)
  [ "$sig_nvapi" != "$sig_base" ] || fail "adding nvapi64.dll did not invalidate engine signature"
  rm -f "$gptk/wine/aarch64-windows/nvapi64.dll"

  printf 'mfx-v2' > "$gptk/wine/aarch64-windows/nvngx-on-metalfx.dll"
  sig_mfx2=$(bo6_crossarch_engine_sig)
  [ "$sig_mfx2" != "$sig_base" ] || fail "updating nvngx-on-metalfx.dll did not invalidate engine signature"
  printf 'nvngx-on-metalfx.dll' > "$gptk/wine/aarch64-windows/nvngx-on-metalfx.dll"

  # 12c. GPTK 4 version / ABI compatibility warning helper checks
  wlog="$tmp/compat-warn.log"
  : > "$wlog"
  if bo6_warn_gptk4_compat "D3DMetal-4.0b4" "" "$wlog" "27.3" 1; then
    fail "4.0b4 on 27.3 should not emit old or newer-ABI warning"
  fi
  [ ! -s "$wlog" ] || fail "unexpected warning logged for 4.0b4: $(cat "$wlog")"

  if bo6_warn_gptk4_compat "D3DMetal-4.0b3" "" "$wlog" "27.2.1" 1; then
    fail "4.0b3 on 27.2.1 should not emit 27.3+ warning"
  fi
  bo6_warn_gptk4_compat "D3DMetal-4.0b3" "" "$wlog" "27.3" 1 || fail "4.0b3 on 27.3 should warn"
  grep -Fq "older than 4.0b4 on macOS 27.3" "$wlog" || fail "missing <4.0b4 warning: $(cat "$wlog")"

  : > "$wlog"
  bo6_warn_gptk4_compat "D3DMetal-4.0b5" "" "$wlog" "27.3" 1 || fail "4.0b5 standard ABI fallback should warn"
  grep -Fq "bo6-crossarch-abi.sh fell back to standard ABI on newer GPTK 4 (D3DMetal-4.0b5)" "$wlog" || \
    fail "missing 4.0b5 ABI warning: $(cat "$wlog")"

  : > "$wlog"
  bo6_warn_gptk4_compat "D3DMetal-4.0" "standard" "$wlog" "27.3" 1 || fail "4.0 GA standard ABI fallback should warn"
  grep -Fq "newer GPTK 4 (D3DMetal-4.0)" "$wlog" || fail "missing 4.0 GA ABI warning: $(cat "$wlog")"

  : > "$wlog"
  if bo6_warn_gptk4_compat "D3DMetal-4.0b5" "gptk4b4" "$wlog" "27.3" 1; then
    fail "matched ABI should not emit fallback warning"
  fi
  if bo6_warn_gptk4_compat "D3DMetal-4.0b5" "" "$wlog" "27.3" 0; then
    fail "use_ca_nop=0 should not emit ABI fallback warning"
  fi
)

# 12d. E2E launch: missing nvngx-on-metalfx.dll gracefully degrades D3DM_ENABLE_METALFX=0 + warns,
#      and GPTK 4.0b3 on 27.3 / GPTK 4.0b5 ABI fallback log warnings in logs/bo6.log
mv "$gptk/wine/aarch64-windows/nvngx-on-metalfx.dll" "$tmp/mfx.bak"
rm -f "$eng/lib/wine/aarch64-windows/nvngx-on-metalfx.dll"
# Refresh stub engine sig after removing optional nvngx-on-metalfx.dll
sig_nomfx=$( (home="$SIL_HOME"; bo6_gptk4_dir="$gptk"; bo6_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"; . "$kit/tools/bo6-crossarch.sh"; bo6_crossarch_engine_sig) )
printf '%s\n' "$sig_nomfx" > "$eng/.sil-bo6-ca-sig"
: > "$events"
: > "$SIL_HOME/logs/bo6.log"
OWN_BO6_DIR="$game" BO6_OS_VERSION="27.3" /bin/bash "$kit/bo6.sh" launch > "$tmp/nomfx.out" 2>&1 || \
  { cat "$tmp/nomfx.out"; fail "launch without nvngx-on-metalfx.dll should degrade gracefully"; }
nomfx_line=$(grep 'args=C:\\bo6\\sp24\\sp24-cod\.exe' "$events" || true)
echo "$nomfx_line" | grep -Fq 'mfx=0|' || fail "missing nvngx-on-metalfx.dll did not disable D3DM_ENABLE_METALFX=0: $nomfx_line"
grep -Fq "missing nvngx-on-metalfx.dll" "$SIL_HOME/logs/bo6.log" || fail "missing MetalFX warning in logs/bo6.log"

# Restore nvngx-on-metalfx.dll and test GPTK 4.0b5 ABI fallback warning in E2E launch
mv -f "$tmp/mfx.bak" "$gptk/wine/aarch64-windows/nvngx-on-metalfx.dll"
cp "$gptk/wine/aarch64-windows/nvngx-on-metalfx.dll" "$eng/lib/wine/aarch64-windows/"
printf 'D3DMetal-4.0b5\n' > "$gptk/VERSION"
sig_b5=$( (home="$SIL_HOME"; bo6_gptk4_dir="$gptk"; bo6_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"; . "$kit/tools/bo6-crossarch.sh"; bo6_crossarch_engine_sig) )
printf '%s\n' "$sig_b5" > "$eng/.sil-bo6-ca-sig"
: > "$SIL_HOME/logs/bo6.log"
OWN_BO6_DIR="$game" BO6_OS_VERSION="27.3" /bin/bash "$kit/bo6.sh" launch > "$tmp/b5.out" 2>&1 || \
  { cat "$tmp/b5.out"; fail "launch with 4.0b5 stub failed"; }
grep -Fq "bo6-crossarch-abi.sh fell back to standard ABI on newer GPTK 4 (D3DMetal-4.0b5)" "$SIL_HOME/logs/bo6.log" || \
  fail "missing 4.0b5 ABI warning in logs/bo6.log: $(cat "$SIL_HOME/logs/bo6.log")"

# Test GPTK 4.0b3 on macOS 27.3 warning in E2E launch
printf 'D3DMetal-4.0b3\n' > "$gptk/VERSION"
sig_b3=$( (home="$SIL_HOME"; bo6_gptk4_dir="$gptk"; bo6_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"; . "$kit/tools/bo6-crossarch.sh"; bo6_crossarch_engine_sig) )
printf '%s\n' "$sig_b3" > "$eng/.sil-bo6-ca-sig"
: > "$SIL_HOME/logs/bo6.log"
OWN_BO6_DIR="$game" BO6_OS_VERSION="27.3" /bin/bash "$kit/bo6.sh" launch > "$tmp/b3.out" 2>&1 || \
  { cat "$tmp/b3.out"; fail "launch with 4.0b3 stub failed"; }
grep -Fq "older than 4.0b4 on macOS 27.3" "$SIL_HOME/logs/bo6.log" || \
  fail "missing <4.0b4 warning in logs/bo6.log: $(cat "$SIL_HOME/logs/bo6.log")"
pass "M2+ NaN/Inf guards, .os<build> cache suffix, CrossArch binary/DLL sig, MetalFX fallback, and GPTK 4 compat warnings"

# 13. Non-destructive controller service self-heal on broken system.reg (and no-op on healthy prefix)
# Restore 4.0b4 stub VERSION for clean launch check
printf 'D3DMetal-4.0b4\n' > "$gptk/VERSION"
sig_b4=$( (home="$SIL_HOME"; bo6_gptk4_dir="$gptk"; bo6_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"; . "$kit/tools/bo6-crossarch.sh"; bo6_crossarch_engine_sig) )
printf '%s\n' "$sig_b4" > "$eng/.sil-bo6-ca-sig"

# 13a. Healthy prefix must NOT trigger self-heal
: > "$events"
OWN_BO6_DIR="$game" BO6_OS_VERSION="27.3" /bin/bash "$kit/bo6.sh" launch > "$tmp/healthy.out" 2>&1 || \
  { cat "$tmp/healthy.out"; fail "healthy prefix launch failed"; }
if grep -qE 'args=(wineboot -u|reg delete )' "$events"; then
  fail "healthy prefix unexpectedly triggered controller service repair:\n$(cat "$events")"
fi

# 13b. Broken prefix (hollow winebus stub, missing PlugPlay & winebus ImagePath) triggers non-destructive self-heal,
#      re-imports bo6-arm64.reg, preserves user saves, and never pre-starts wineserver -p60 before wineboot -u
save_file="$SIL_HOME/prefix-bo6-crossarch/drive_c/users/player/Documents/Call of Duty/players/save.dat"
printf 'bo6-campaign-save\n' > "$save_file"
printf '12345\n' > "$SIL_HOME/prefix-bo6-crossarch/.update-timestamp"
cat > "$SIL_HOME/prefix-bo6-crossarch/system.reg" <<'BROKENREG'
WINE REGISTRY Version 2

[System\\ControlSet001\\Services\\winebus] 1797622899
"DisableHidraw"=dword:00000001
"Enable SDL"=dword:00000001
"Map Controllers"=dword:00000001
BROKENREG
: > "$events"
OWN_BO6_DIR="$game" BO6_OS_VERSION="27.3" /bin/bash "$kit/bo6.sh" launch > "$tmp/repair.out" 2>&1 || \
  { cat "$tmp/repair.out"; fail "broken prefix self-heal launch failed"; }
grep -Fq "Repairing Black Ops 6 Wine controller services" "$tmp/repair.out" || \
  fail "missing self-heal status message:\n$(cat "$tmp/repair.out")"
grep -Fq 'args=reg delete HKLM\System\CurrentControlSet\Enum\ROOT\WINE /f' "$events" || \
  fail "self-heal did not delete orphan Enum\\ROOT\\WINE:\n$(cat "$events")"
grep -Fq 'args=reg delete HKLM\System\CurrentControlSet\Services\winebus /f' "$events" || \
  fail "self-heal did not delete hollow Services\\winebus:\n$(cat "$events")"
grep -Fq 'args=wineboot -u' "$events" || fail "self-heal did not run wineboot -u:\n$(cat "$events")"
grep -Fq 'args=regedit C:\bo6-arm64.reg' "$events" || fail "self-heal did not re-import bo6-arm64.reg:\n$(cat "$events")"
wb_u_ln=$(grep -n 'args=wineboot -u$' "$events" | head -n 1 | cut -d: -f1)
first_p60_repair_ln=$(grep -n '^WINESERVER|.*args=-p60$' "$events" | head -n 1 | cut -d: -f1)
[ -n "$wb_u_ln" ] && [ -n "$first_p60_repair_ln" ] && [ "$wb_u_ln" -lt "$first_p60_repair_ln" ] || \
  fail "self-heal started wineserver -p60 before wineboot -u (wb_u=$wb_u_ln p60=$first_p60_repair_ln):\n$(cat "$events")"
[ "$(cat "$save_file")" = "bo6-campaign-save" ] || fail "self-heal did not preserve user save!"
[ ! -e "$SIL_HOME/prefix-bo6-crossarch/.update-timestamp" ] || fail "self-heal did not clear .update-timestamp!"

# 13c. Next launch after repair is healthy and must NOT re-trigger self-heal
: > "$events"
OWN_BO6_DIR="$game" BO6_OS_VERSION="27.3" /bin/bash "$kit/bo6.sh" launch > "$tmp/postrepair.out" 2>&1 || \
  { cat "$tmp/postrepair.out"; fail "post-repair launch failed"; }
if grep -qE 'args=(wineboot -u|reg delete )' "$events"; then
  fail "post-repair healthy prefix re-triggered self-heal:\n$(cat "$events")"
fi
pass "non-destructive controller service self-heal repairs broken system.reg, preserves saves, and skips healthy prefixes"

# 14. Zero python3 dependency on BO6 runtime launch/arg-parsing/r4v3n-cleanup (shadowed failing python3 in PATH)
nopy_bin="$tmp/no-python-bin"
mkdir -p "$nopy_bin"
cat > "$nopy_bin/python3" <<'STUB'
#!/bin/sh
echo "FAIL: python3 stub invoked" >&2
exit 99
STUB
cp "$nopy_bin/python3" "$nopy_bin/python"
chmod +x "$nopy_bin/python3" "$nopy_bin/python"

# Exercise explicit !start_sp24.bat args with quotes, redirection, shell chaining, and %VAR% filtering
cat > "$game/!start_sp24.bat" <<'BAT'
@echo off
set DRIVERNAME=atvi-randgrid_sr_offline
set EXENAME=sp24-cod.exe
start "" "sp24\sp24-cod.exe" custom_tok "spaced arg" %SKIPME% >nul 2>&1 & echo done
BAT
: > "$events"
PATH="$nopy_bin:$PATH" OWN_BO6_DIR="$game" BO6_OS_VERSION="27.3" \
  /bin/bash "$kit/bo6.sh" launch > "$tmp/nopy-launch.out" 2>&1 || \
  { cat "$tmp/nopy-launch.out"; fail "bo6.sh launch failed under shadowed failing python3"; }
nopy_game_line=$(grep 'args=C:\\bo6\\sp24\\sp24-cod\.exe' "$events" || true)
echo "$nopy_game_line" | grep -Fq 'args=C:\bo6\sp24\sp24-cod.exe custom_tok spaced arg' || \
  fail "bo6_detect_launch_args Perl parser mismatch under shadowed python3: $nopy_game_line"
[ ! -e "$SIL_HOME/prefix-bo6-crossarch/drive_c/users/player/AppData/Roaming/r4v3n_steam_files" ] || \
  fail "bo6_clean_r4v3n_files failed under shadowed python3"
pass "bo6.sh launch, !start_sp24.bat parser (quotes/redirs/chains), and r4v3n cleanup work with zero python3"

# 15. Fix B: bo6_stop_wineserver fallback reaps orphaned Wine daemons (winedevice.exe,
#     plugplay.exe, explorer.exe /desktop, services.exe, svchost.exe, rpcss.exe, conhost.exe)
#     strictly within target WINEPREFIX while sparing sibling prefixes and rejecting symlinks and "/".
pfx_a="$tmp/reap-pfx-a"
pfx_b="$tmp/reap-pfx-b"
mkdir -p "$pfx_a/drive_c/windows/system32" "$pfx_b/drive_c/windows/system32"
ln -s "$pfx_b" "$tmp/reap-pfx-link"
(cd "$pfx_a/drive_c" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\winedevice.exe') &
wd_a=$!
decoy_pids+=("$wd_a")
(cd "$pfx_a/drive_c/windows" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\plugplay.exe') &
pp_a=$!
decoy_pids+=("$pp_a")
(cd "$pfx_a/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\explorer.exe' '/desktop') &
exp_a=$!
decoy_pids+=("$exp_a")
(cd "$pfx_a/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\services.exe') &
svc_a=$!
decoy_pids+=("$svc_a")
(cd "$pfx_a/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\svchost.exe') &
svh_a=$!
decoy_pids+=("$svh_a")
(cd "$pfx_a/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\rpcss.exe') &
rpc_a=$!
decoy_pids+=("$rpc_a")
(cd "$pfx_a/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\conhost.exe') &
con_a=$!
decoy_pids+=("$con_a")
(cd "$pfx_b/drive_c" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\winedevice-ec.exe') &
wd_b=$!
decoy_pids+=("$wd_b")
(cd "$pfx_b/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\explorer.exe' '/desktop') &
exp_b=$!
decoy_pids+=("$exp_b")
sleep 0.25
(
  home="$SIL_HOME"
  . "$kit/tools/bo6-crossarch.sh"
  unset -f sil_ca_stop_wineserver 2>/dev/null || true
  WINEPREFIX="$pfx_a" bo6_stop_wineserver "$eng/bin/wineserver"
  # Symlinked prefix pointing to pfx_b and "/" MUST be ignored
  WINEPREFIX="$tmp/reap-pfx-link" bo6_stop_wineserver "$eng/bin/wineserver"
  WINEPREFIX="/" bo6_stop_wineserver "$eng/bin/wineserver"
)
sleep 0.15
if kill -0 "$wd_a" 2>/dev/null; then fail "bo6_stop_wineserver failed to reap target prefix winedevice.exe"; fi
if kill -0 "$pp_a" 2>/dev/null; then fail "bo6_stop_wineserver failed to reap target prefix plugplay.exe"; fi
if kill -0 "$exp_a" 2>/dev/null; then fail "bo6_stop_wineserver failed to reap target prefix explorer.exe /desktop"; fi
if kill -0 "$svc_a" 2>/dev/null; then fail "bo6_stop_wineserver failed to reap target prefix services.exe"; fi
if kill -0 "$svh_a" 2>/dev/null; then fail "bo6_stop_wineserver failed to reap target prefix svchost.exe"; fi
if kill -0 "$rpc_a" 2>/dev/null; then fail "bo6_stop_wineserver failed to reap target prefix rpcss.exe"; fi
if kill -0 "$con_a" 2>/dev/null; then fail "bo6_stop_wineserver failed to reap target prefix conhost.exe"; fi
kill -0 "$wd_b" 2>/dev/null || fail "bo6_stop_wineserver killed sibling prefix winedevice-ec.exe!"
kill -0 "$exp_b" 2>/dev/null || fail "bo6_stop_wineserver killed sibling prefix explorer.exe /desktop!"
kill -KILL "$wd_b" "$exp_b" 2>/dev/null || true
wait "$wd_a" "$pp_a" "$exp_a" "$svc_a" "$svh_a" "$rpc_a" "$con_a" "$wd_b" "$exp_b" 2>/dev/null || true
pass "bo6_stop_wineserver reaps orphan Wine daemons (including explorer.exe /desktop) strictly scoped to target prefix"

# 16. Non-destructive ppsod.dat shader cache sync (bo6_sync_shadercache):
#     rotates ONLY stale ppsod.dat -> ppsod.dat.sil-prev, NEVER touches *.psolib,
#     preserves warm matching caches, honors BO6_SYNC_SHADERCACHE=0, and rejects symlinks.
(
  home="$SIL_HOME"
  . "$kit/tools/bo6-crossarch.sh"
  sc_cache_root="$tmp/darwin-cache"
  sc_game="$tmp/bo6-sc-game"
  sc_log="$tmp/bo6-sc.log"
  mkdir -p "$sc_cache_root" "$sc_game/sp24/shadercache" "$sc_game/cod24/shadercache"
  export SIL_DARWIN_CACHE_DIR="$sc_cache_root"
  export D3DM_MTL4=1
  export DIRHELPER_USER_DIR_SUFFIX="io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.snm100.os26C62"
  bo6_dir="$sc_game"
  sp24_dir="$sc_game/sp24"
  bo6_use_t10=0

  # 16a. Empty Metal 4 shader cache -> rotates ppsod.dat to ppsod.dat.sil-prev while preserving *.psolib
  printf 'stale-ppsod' > "$sp24_dir/shadercache/ppsod.dat"
  printf 'shipped-psolib' > "$sp24_dir/shadercache/sp24.psolib"
  bo6_sync_shadercache "$sc_log"
  [ ! -e "$sp24_dir/shadercache/ppsod.dat" ] || fail "bo6_sync_shadercache did not rotate stale ppsod.dat on empty Metal 4 cache"
  [ "$(cat "$sp24_dir/shadercache/ppsod.dat.sil-prev")" = "stale-ppsod" ] || fail "ppsod.dat.sil-prev contents mismatch"
  [ "$(cat "$sp24_dir/shadercache/sp24.psolib")" = "shipped-psolib" ] || fail "bo6_sync_shadercache touched *.psolib!"
  [ "$(cat "$sp24_dir/shadercache/.sil-metal-cache-suffix")" = "$DIRHELPER_USER_DIR_SUFFIX" ] || fail "marker suffix mismatch"
  grep -Fq "Metal 4 shader cache is empty" "$sc_log" || fail "missing empty-cache note in log"

  # 16b. Warm Metal 4 cache (>=1 MiB stage_cache.bin, older version.bin) -> preserves ppsod.dat untouched
  mtl_dir="$sc_cache_root/$DIRHELPER_USER_DIR_SUFFIX/d3dm/sp24-cod.exe/shaders.cache/MTLGPUFamilyApple7"
  mkdir -p "$mtl_dir"
  dd if=/dev/zero of="$mtl_dir/stage_cache.bin" bs=1024 count=1025 >/dev/null 2>&1
  printf 'ver1' > "$mtl_dir/version.bin"
  touch -t 202601010000 "$mtl_dir/version.bin"
  printf 'fresh-ppsod' > "$sp24_dir/shadercache/ppsod.dat"
  touch -t 202601020000 "$sp24_dir/shadercache/ppsod.dat"
  rm -f "$sp24_dir/shadercache/ppsod.dat.sil-prev"
  bo6_sync_shadercache "$sc_log"
  [ "$(cat "$sp24_dir/shadercache/ppsod.dat")" = "fresh-ppsod" ] || fail "warm matching cache rotated fresh ppsod.dat!"
  [ ! -e "$sp24_dir/shadercache/ppsod.dat.sil-prev" ] || fail "unexpected rotation on warm matching cache"

  # 16c. Newer version.bin (mtime > ppsod.dat) -> rotates ppsod.dat
  touch -t 202601030000 "$mtl_dir/version.bin"
  bo6_sync_shadercache "$sc_log"
  [ ! -e "$sp24_dir/shadercache/ppsod.dat" ] && [ "$(cat "$sp24_dir/shadercache/ppsod.dat.sil-prev")" = "fresh-ppsod" ] || \
    fail "newer version.bin did not rotate stale ppsod.dat"
  [ "$(cat "$sp24_dir/shadercache/sp24.psolib")" = "shipped-psolib" ] || fail "*.psolib altered after version.bin rotation"

  # 16d. Metal cache suffix change -> rotates ppsod.dat even when new Metal cache is warm
  printf 'v1-ppsod' > "$sp24_dir/shadercache/ppsod.dat"
  export DIRHELPER_USER_DIR_SUFFIX="io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz0.snm100.os26C62"
  mtl_dir2="$sc_cache_root/$DIRHELPER_USER_DIR_SUFFIX/d3dm/sp24-cod.exe/shaders.cache/MTLGPUFamilyApple7"
  mkdir -p "$mtl_dir2"
  dd if=/dev/zero of="$mtl_dir2/stage_cache.bin" bs=1024 count=1025 >/dev/null 2>&1
  bo6_sync_shadercache "$sc_log"
  [ ! -e "$sp24_dir/shadercache/ppsod.dat" ] && [ "$(cat "$sp24_dir/shadercache/ppsod.dat.sil-prev")" = "v1-ppsod" ] || \
    fail "cache suffix change did not rotate ppsod.dat"
  [ "$(cat "$sp24_dir/shadercache/.sil-metal-cache-suffix")" = "$DIRHELPER_USER_DIR_SUFFIX" ] || fail "marker not updated after suffix change"

  # 16e. Opt-out BO6_SYNC_SHADERCACHE=0 leaves ppsod.dat untouched
  printf 'keep-optout' > "$sp24_dir/shadercache/ppsod.dat"
  printf 'other-suffix\n' > "$sp24_dir/shadercache/.sil-metal-cache-suffix"
  BO6_SYNC_SHADERCACHE=0 bo6_sync_shadercache "$sc_log"
  [ "$(cat "$sp24_dir/shadercache/ppsod.dat")" = "keep-optout" ] || fail "BO6_SYNC_SHADERCACHE=0 still rotated ppsod.dat"

  # 16f. T10-Mod mode rotates cod24/shadercache/ppsod.dat while preserving *.psolib
  bo6_use_t10=1
  printf 'cod24-ppsod' > "$sc_game/cod24/shadercache/ppsod.dat"
  printf 'cod24-psolib' > "$sc_game/cod24/shadercache/cod24.psolib"
  printf 'old-suffix\n' > "$sc_game/cod24/shadercache/.sil-metal-cache-suffix"
  bo6_sync_shadercache "$sc_log"
  [ ! -e "$sc_game/cod24/shadercache/ppsod.dat" ] && [ "$(cat "$sc_game/cod24/shadercache/ppsod.dat.sil-prev")" = "cod24-ppsod" ] || \
    fail "T10-Mod cod24/shadercache/ppsod.dat not rotated"
  [ "$(cat "$sc_game/cod24/shadercache/cod24.psolib")" = "cod24-psolib" ] || fail "T10-Mod cod24.psolib touched!"

  # 16g. Symlink safety: symlinked ppsod.dat or shadercache is ignored
  outside_ppsod="$tmp/outside-ppsod.dat"
  printf 'precious-ppsod' > "$outside_ppsod"
  rm -f "$sp24_dir/shadercache/ppsod.dat" "$sp24_dir/shadercache/ppsod.dat.sil-prev"
  ln -s "$outside_ppsod" "$sp24_dir/shadercache/ppsod.dat"
  printf 'old-suffix\n' > "$sp24_dir/shadercache/.sil-metal-cache-suffix"
  bo6_sync_shadercache "$sc_log"
  [ -L "$sp24_dir/shadercache/ppsod.dat" ] && [ "$(cat "$outside_ppsod")" = "precious-ppsod" ] || \
    fail "symlinked ppsod.dat was followed or moved!"
)
pass "bo6_sync_shadercache rotates stale ppsod.dat -> ppsod.dat.sil-prev, preserves *.psolib, honors opt-out, and rejects symlinks"

# 17. Hook 7 (SIL_CAP_FIX) + Fix A (SIL_EFT_W3D_FIX + .eft1) & arm64 LC_UUID preflight
(
  bo6_make_ir_fat() {
    mkdir -p "$(dirname "$1")"
    /usr/bin/perl -e '
      my ($p, $x86, $arm, $aoff, $asz) = @ARGV;
      $aoff = 128 unless defined $aoff && $aoff ne "";
      $asz  = 56  unless defined $asz  && $asz  ne "";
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
    ' "$1" "$2" "$3" "${4:-}" "${5:-}"
  }
  bo6_make_ir_thin() {
    mkdir -p "$(dirname "$1")"
    /usr/bin/perl -e '
      my ($p, $arm) = @ARGV;
      open my $fh, ">", $p or die $!;
      binmode $fh;
      print $fh pack("VVVVVVVV VV H32", 0xFEEDFACF, 0x0100000C, 0, 6, 1, 24, 0, 0, 0x1B, 24, $arm);
      close $fh;
    ' "$1" "$2"
  }
  . "$kit/tools/bo6-crossarch.sh"
  unset BO6_METAL4_OPT SIL_METAL4_OPT BO6_CAP_FIX SIL_CAP_FIX BO6_EFT_W3D_FIX SIL_EFT_W3D_FIX \
        BO6_D3DM_FORCE_RTZ_TEXWRITE D3DM_FORCE_RTZ_TEXWRITE BO6_SAMPLE_NAN_STAGE_MASK SIL_SAMPLE_NAN_STAGE_MASK

  eng_ok="$tmp/bo6-ir-ok"
  eng_thin="$tmp/bo6-ir-thin"
  eng_bad="$tmp/bo6-ir-bad"
  eng_oob="$tmp/bo6-ir-oob"
  eng_miss="$tmp/bo6-ir-miss"
  mkdir -p "$eng_miss"
  bo6_make_ir_fat "$eng_ok/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib" \
    "FB83BFE5000000000000000000000000" "2C8A7377716C33F79B43A553F437692A"
  bo6_make_ir_thin "$eng_thin/lib/external/D3DMetal.framework/Versions/A/Resources/libmetalirconverter.dylib" \
    "2C8A7377716C33F79B43A553F437692A"
  bo6_make_ir_fat "$eng_bad/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib" \
    "2C8A7377716C33F79B43A553F437692A" "DEADBEEF000040008000000000000001"
  bo6_make_ir_fat "$eng_oob/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib" \
    "FB83BFE5000000000000000000000000" "2C8A7377716C33F79B43A553F437692A" 128 9999

  # Missing -> fails closed (cap=1, eft=0, no .eft1), then matching -> repeated-call non-bleed activates eft=1 + .eft1!
  bo6_ca_engine="$eng_miss" bo6_gptk4_dir="$tmp/no-gptk" BO6_OS_VERSION="27.3" BO6_OS_BUILD="26C62" bo6_graphics
  [ "$SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$D3DM_FORCE_RTZ_TEXWRITE/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$DIRHELPER_USER_DIR_SUFFIX" = \
    "1/0/1/1/1/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.os26C62" ] || \
    fail "BO6 missing converter failed: $SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$DIRHELPER_USER_DIR_SUFFIX"

  for good_e in "$eng_ok" "$eng_thin"; do
    bo6_ca_engine="$good_e" bo6_gptk4_dir="$tmp/no-gptk" BO6_OS_VERSION="27.3" BO6_OS_BUILD="26C62" bo6_graphics
    [ "$SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$D3DM_FORCE_RTZ_TEXWRITE/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = \
      "1/1/1/1/1/<unset>/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.eft1.os26C62" ] || \
      fail "BO6 good converter ($good_e) failed: $SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$DIRHELPER_USER_DIR_SUFFIX"
  done

  # BO6_METAL4_OPT=0 with matching UUID still keeps SIL_CAP_FIX=1 + SIL_EFT_W3D_FIX=1 + .eft1!
  bo6_ca_engine="$eng_ok" bo6_gptk4_dir="$tmp/no-gptk" BO6_OS_VERSION="27.3" BO6_OS_BUILD="26C62" BO6_METAL4_OPT=0 bo6_graphics
  [ "$SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$DIRHELPER_USER_DIR_SUFFIX" = \
    "1/1/io.siliconium.bo6.crossarch.mtl1.bc1.snan1.fnan1.rgb1.rtz1.eft1.os26C62" ] || \
    fail "BO6_METAL4_OPT=0 with matching UUID failed: $SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$DIRHELPER_USER_DIR_SUFFIX"

  # Bad / OOB converter fails closed even if BO6_EFT_W3D_FIX=1 and even if gdir has a good converter
  for bad_e in "$eng_bad" "$eng_oob"; do
    bo6_ca_engine="$bad_e" bo6_gptk4_dir="$eng_ok/lib/external" BO6_OS_VERSION="27.3" BO6_OS_BUILD="26C62" BO6_EFT_W3D_FIX=1 bo6_graphics
    [ "$SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$DIRHELPER_USER_DIR_SUFFIX" = \
      "1/0/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.os26C62" ] || \
      fail "BO6 bad converter ($bad_e) did not fail closed: $SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$DIRHELPER_USER_DIR_SUFFIX"
  done

  # Opt-outs & precedence (BO6_* > SIL_*)
  bo6_ca_engine="$eng_ok" bo6_gptk4_dir="$tmp/no-gptk" BO6_OS_VERSION="27.3" BO6_OS_BUILD="26C62" BO6_CAP_FIX=0 BO6_EFT_W3D_FIX=0 bo6_graphics
  [ "$SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$DIRHELPER_USER_DIR_SUFFIX" = \
    "0/0/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.os26C62" ] || \
    fail "BO6 CAP/EFT opt-outs failed: $SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$DIRHELPER_USER_DIR_SUFFIX"
  bo6_ca_engine="$eng_ok" bo6_gptk4_dir="$tmp/no-gptk" BO6_OS_VERSION="27.3" BO6_OS_BUILD="26C62" BO6_CAP_FIX=1 SIL_CAP_FIX=0 BO6_EFT_W3D_FIX=1 SIL_EFT_W3D_FIX=0 bo6_graphics
  [ "$SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$DIRHELPER_USER_DIR_SUFFIX" = \
    "1/1/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.eft1.os26C62" ] || \
    fail "BO6 CAP/EFT precedence failed: $SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$DIRHELPER_USER_DIR_SUFFIX"

  # Missing dylib fails closed to 0/0 without .eft1
  (
    kit="$tmp/no-m4-bo6-kit2"
    bo6_ca_engine="$eng_ok" bo6_gptk4_dir="$tmp/no-gptk" BO6_OS_VERSION="27.3" BO6_OS_BUILD="26C62" bo6_graphics
    [ "$SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$DIRHELPER_USER_DIR_SUFFIX" = \
      "0/0/io.siliconium.bo6.crossarch.mtl1.bc1.snan1.fnan1.rgb1.rtz1.os26C62" ] || \
      fail "BO6 missing dylib failed closed check: $SIL_CAP_FIX/$SIL_EFT_W3D_FIX/$DIRHELPER_USER_DIR_SUFFIX"
  )

  # E2E launch with matching GPTK 4.0b4 converter UUID in $gptk -> cap=1, eft=1, .eft1 (including BO6_METAL4_OPT=0)
  bo6_make_ir_fat "$gptk/D3DMetal.framework/Versions/A/Resources/libmetalirconverter.dylib" \
    "FB83BFE5000000000000000000000000" "2C8A7377716C33F79B43A553F437692A"
  ln -sfn Versions/A/Resources "$gptk/D3DMetal.framework/Resources"
  : > "$events"
  OWN_BO6_DIR="$game" BO6_OS_BUILD="26C62" BO6_METAL4_OPT=0 /bin/bash "$kit/bo6.sh" launch > "$tmp/bo6_eft_e2e.out" 2>&1 || fail "BO6 E2E EFT launch failed"
  e2e_eft_line=$(grep 'args=C:\\bo6\\sp24\\sp24-cod\.exe' "$events" || true)
  echo "$e2e_eft_line" | grep -Fq "libdx12-metal4-opt-arm64.dylib" || fail "BO6 E2E BO6_METAL4_OPT=0 + UUID dropped m4opt dylib: $e2e_eft_line"
  echo "$e2e_eft_line" | grep -Fq "cap=1|eft=1|" || fail "BO6 E2E BO6_METAL4_OPT=0 + UUID missing cap=1 eft=1: $e2e_eft_line"
  echo "$e2e_eft_line" | grep -Fq "cache=io.siliconium.bo6.crossarch.mtl1.bc1.snan1.fnan1.rgb1.rtz1.eft1.os26C62|" || \
    fail "BO6 E2E BO6_METAL4_OPT=0 + UUID missing .eft1 suffix: $e2e_eft_line"
  rm -f "$gptk/D3DMetal.framework/Versions/A/Resources/libmetalirconverter.dylib" "$gptk/D3DMetal.framework/Resources"
)
pass "BO6 Hook 7 (SIL_CAP_FIX) + Fix A (SIL_EFT_W3D_FIX + .eft1) & arm64 LC_UUID preflight verified"

echo "ALL BO6 LAUNCHER & ISOLATION CHECKS PASSED"
