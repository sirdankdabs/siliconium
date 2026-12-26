#!/bin/bash
# Offline tests for Black Ops 6 smart build detection & T10-Mod exclusive runtime
# (kit/bo6.sh, kit/tools/bo6-detect.sh, kit/launch.sh).
# Verifies:
#   - Steam Library BO6 ALWAYS launches exclusively via t10-mod.exe (NEVER Steam), isolated prefix-bo6-steam-crossarch
#   - Own Files Campaign-only (<60 GB) stays 100% intact WITHOUT t10-mod.exe (Inv #13 preserved)
#   - Own Files Full build (>=120 GB, full-exe-only, structural MP/Zombies >=60 GB, or depot marker) auto-uses t10-mod.exe
#   - Explicit T10-Mod fix (OWN_MOD_BO6=t10mod / BO6_T10_MOD=1 / --t10) launches t10-mod.exe on Campaign build too
#   - Missing t10-mod.exe fails cleanly BEFORE displaymode/Wine with actionable error
#   - Drop-in payload lookup, atomic staging, symlink rejection, and Inv #13 no-double-hook scoping
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
orig_kit=${KIT:-$root/kit}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

make_pe64() {
  /usr/bin/python3 -I - "$1" <<'PY'
import struct, sys
buf = bytearray(0x200)
buf[0:2] = b"MZ"
struct.pack_into("<I", buf, 0x3c, 0x80)
buf[0x80:0x84] = b"PE\0\0"
struct.pack_into("<HHIIIHH", buf, 0x84, 0x8664, 1, 0, 0, 0, 0xF0, 0x0022)
struct.pack_into("<H", buf, 0x98, 0x20b)
open(sys.argv[1], "wb").write(buf)
PY
}

# 1. Build disposable kit copy with stubbed arm64 dylibs (including libdx12-reflex-sleep-arm64.dylib)
kit="$tmp/kit"
mkdir -p "$kit/tools" "$kit/payload/bo6" "$kit/payload/bo7" "$kit/payload/mw4" "$kit/payload/dx12"
cp "$orig_kit/bo6.sh" "$orig_kit/launch.sh" "$kit/"
cp "$orig_kit/tools/bo6-crossarch.sh" "$orig_kit/tools/bo6-profile.sh" "$orig_kit/tools/bo6-detect.sh" \
   "$orig_kit/tools/bo6-arm64.reg" "$orig_kit/tools/crossarch-prefix.sh" "$orig_kit/tools/dx12-common.sh" \
   "$orig_kit/tools/migrate.sh" "$kit/tools/"
[ -f "$orig_kit/tools/bo6-crossarch-abi.sh" ] && cp "$orig_kit/tools/bo6-crossarch-abi.sh" "$kit/tools/"
[ -f "$orig_kit/payload/bo6/tar.exe" ] && cp "$orig_kit/payload/bo6/tar.exe" "$kit/payload/bo6/"
chmod +x "$kit/bo6.sh" "$kit/launch.sh"
printf 'stub-overlay' > "$kit/payload/bo7/crossarch-overlay.tar.xz"

cat > "$tmp/stub.c" <<'EOF'
void sil_t10_test_stub(void) {}
EOF
for dylib in \
  "$kit/payload/mw4/libmw4-msync-vmmap.dylib" \
  "$kit/payload/bo6/libbo6-crossarch-arm64.dylib" \
  "$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib" \
  "$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib" \
  "$kit/payload/dx12/libdx12-shader-cache-arm64.dylib" \
  "$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"; do
  clang -arch arm64 -O2 -dynamiclib -mmacosx-version-min=15.0 \
    -install_name "@rpath/$(basename "$dylib")" -o "$dylib" "$tmp/stub.c"
  codesign -fs - "$dylib" >/dev/null 2>&1
done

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

export HOME="$tmp/home"
export SIL_HOME="$tmp/sil"
export SIL_TEST_MODE=1
export BO6_OS_VERSION="27.3"
export BO6_SC_POLL_DELAY=0.02
export BO6_WATCH_INTERVAL=0.05
mkdir -p "$HOME/Documents" "$SIL_HOME/cache" "$SIL_HOME/logs"

gptk="$SIL_HOME/cache/gptk4"
mkdir -p "$gptk/D3DMetal.framework/Versions/A" "$gptk/CrossArchitecture.framework" \
         "$gptk/external" "$gptk/wine/aarch64-unix" "$gptk/wine/aarch64-windows"
printf 'D3DMetal-4.0b4\n' > "$gptk/VERSION"
printf 'd3dmetal' > "$gptk/D3DMetal.framework/Versions/A/D3DMetal"
printf 'ca-fw' > "$gptk/CrossArchitecture.framework/CrossArchitecture"
printf 'd3dshared' > "$gptk/external/libd3dshared.dylib"
printf 'libca-so' > "$gptk/wine/aarch64-unix/libcrossarchitecture.so"
for dll in libcrossarchitecture.dll dxgi.dll d3d12core.dll d3d12.dll nvngx-on-metalfx.dll; do
  printf '%s' "$dll" > "$gptk/wine/aarch64-windows/$dll"
done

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
export TEST_EVENTS="$events"

cp "$tmp/stub_wrap" "$eng/bin/wineserver"
cat > "$eng/bin/wineserver.sh" <<'WS'
#!/bin/bash
printf 'WINESERVER|pfx=%s|dyld=%s|args=%s\n' "${WINEPREFIX:-}" "${STUB_DYLD_SEEN:-}" "$*" >> "$TEST_EVENTS"
exit 0
WS
chmod +x "$eng/bin/wineserver" "$eng/bin/wineserver.sh"

cp "$tmp/stub_wrap" "$eng/bin/wine"
cat > "$eng/bin/wine.sh" <<'WINE'
#!/bin/bash
cwd=$(pwd -P)
printf 'WINE|pfx=%s|cwd=%s|dyld=%s|ca_exe=%s|reflex_exe=%s|ds_exe=%s|sc_exe=%s|m4opt_exe=%s|dllov=%s|steam_id=%s|args=%s\n' \
  "${WINEPREFIX:-}" "$cwd" "${STUB_DYLD_SEEN:-}" "${SIL_CROSSARCH_EXE-<unset>}" "${SIL_REFLEX_EXE-<unset>}" \
  "${SIL_DIRECT_SCANOUT_EXE-<unset>}" "${SIL_MTL_CACHE_EXE-<unset>}" \
  "${SIL_METAL4_OPT_EXE-<unset>}" "${WINEDLLOVERRIDES-<unset>}" "${SteamAppId-<unset>}" "$*" >> "$TEST_EVENTS"
case "${1:-}" in
  wineboot)
    mkdir -p "$WINEPREFIX/drive_c/windows/system32" "$WINEPREFIX/drive_c/windows/syswow64" \
             "$WINEPREFIX/drive_c/users/player"
    cat > "$WINEPREFIX/system.reg" <<'REG'
WINE REGISTRY Version 2

[System\\ControlSet001\\Services\\PlugPlay] 1797637400
"ImagePath"=str(2):"C:\\windows\\system32\\svchost.exe -k LocalSystemNetworkRestricted"

[System\\ControlSet001\\Services\\winebus] 1797637404
"ImagePath"=str(2):"C:\\windows\\system32\\drivers\\winebus.sys"
REG
    exit 0
    ;;
  regedit|reg|sc)
    if [ "${1:-}" = "sc" ] && [ "${2:-}" = "query" ]; then
      echo "        STATE              : 4  RUNNING"
    fi
    exit 0
    ;;
  *sp24-cod.exe|*t10-mod.exe)
    if [ "${MOCK_T10_UNSUPPORTED:-0}" = "1" ]; then
      printf '[03:16:47] [INFO] (launcher) t10-mod launcher 1.0.1\r\n'
      printf '[03:16:49] [ERROR] (launcher) C:/bo6/cod2\r\n4-cod.exe could not be read, or is not a version of Black Ops 6 that t10-mod sup\r\nports.\r\n'
      exit 1
    fi
    if [ "${MOCK_T10_RUNAS_UNSUPPORTED:-0}" = "1" ]; then
      mkdir -p "$WINEPREFIX/drive_c/users/player/AppData/Local/t10-mod"
      printf '[2026-12-26 03:27:21] [ERROR] (launcher) C:/bo6/cod24-cod.exe could not be read, or is not a version of Black Ops 6 that t10-mod supports.\r\n' \
        > "$WINEPREFIX/drive_c/users/player/AppData/Local/t10-mod/launcher.log"
      printf '[03:27:18] [INFO] (launcher) Asking for administrator rights, which the game'\''s driver needs...\r\n'
      exit 0
    fi
    echo "[D3DMetal:LOG:717F] Starting Metal"
    exit 0
    ;;
esac
exit 0
WINE
chmod +x "$eng/bin/wine" "$eng/bin/wine.sh"

sig_expected=$( (home="$SIL_HOME"; bo6_gptk4_dir="$gptk"; bo6_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"; . "$kit/tools/bo6-crossarch.sh"; bo6_crossarch_engine_sig) )
printf '%s\n' "$sig_expected" > "$eng/.sil-bo6-ca-sig"

mock_dm="$tmp/mock-dm"
cat > "$mock_dm" <<'DM'
#!/bin/bash
printf 'DISPLAYMODE|args=%s\n' "$*" >> "$TEST_EVENTS"
case "${1:-}" in
  current) echo "1920 1080 60" ;;
  plan) echo "1920 1080 60 1x 1920 1080" ;;
  *) exit 0 ;;
esac
DM
chmod +x "$mock_dm"
mock_gp="$tmp/mock-gp"
cat > "$mock_gp" <<'GP'
#!/bin/bash
printf 'GAMEPOLICYCTL|args=%s\n' "$*" >> "$TEST_EVENTS"
exit 0
GP
chmod +x "$mock_gp"
export SIL_DISPLAYMODE_BIN="$mock_dm"
export SIL_GAMEPOLICYCTL_BIN="$mock_gp"

# 2. Build synthetic game directories for every smart-detection scenario
camp_dir="$tmp/BO6 Campaign 48GB"
mkdir -p "$camp_dir/sp24"
make_pe64 "$camp_dir/sp24/sp24-cod.exe"
printf 'cod24' > "$camp_dir/sp24/cod24.txt"
printf 'xpak' > "$camp_dir/sp24/sp24a.xpak"

full_dir="$tmp/BO6 Full 135GB"
mkdir -p "$full_dir/sp24" "$full_dir/mp24"
make_pe64 "$full_dir/sp24/sp24-cod.exe"
make_pe64 "$full_dir/cod-cod24.exe"
printf 'cod24' > "$full_dir/sp24/cod24.txt"

full_exe_only_dir="$tmp/BO6 Full Exe Only"
mkdir -p "$full_exe_only_dir"
make_pe64 "$full_exe_only_dir/cod-cod24.exe"

steam_dir="$tmp/Steam BO6"
mkdir -p "$steam_dir"
make_pe64 "$steam_dir/cod-cod24.exe"
printf '{"app_id":"4384550","packs":["zombies","multiplayer"],"depots":{"4384552":"1"}}\n' > "$steam_dir/.siliconium-bo6-packs.json"
# Add an orphan 0-block sparse file to verify Steam pre-launch cleanup
/usr/bin/python3 -I -c 'import sys; f=open(sys.argv[1],"wb"); f.truncate(65536); f.close()' "$steam_dir/cancelled.xpak"

# 3. Verify smart detection matrix via `bo6.sh detect`
check_det() {
  local label=$1 dir=$2 src=$3 size_b=$4 extra_env=$5 want_kind=$6 want_t10=$7 want_reason=$8
  local out
  out=$(env SIL_TEST_MODE=1 SIL_BO6_TEST_SIZE_BYTES="$size_b" $extra_env /bin/bash "$kit/bo6.sh" detect "$dir" "$src")
  echo "$out" | grep -Fxq "valid=yes" || fail "[$label] expected valid=yes:\n$out"
  echo "$out" | grep -Fxq "build_kind=$want_kind" || fail "[$label] expected build_kind=$want_kind:\n$out"
  echo "$out" | grep -Fxq "use_t10=$want_t10" || fail "[$label] expected use_t10=$want_t10:\n$out"
  echo "$out" | grep -Fxq "reason=$want_reason" || fail "[$label] expected reason=$want_reason:\n$out"
}

# 3a. Own Files Campaign-only (< 60 GB) -> campaign, use_t10=no
check_det "own-campaign-48gb" "$camp_dir" own 48000000000 "OWN_MOD_BO6=" campaign no campaign_only
# 3b. Own Files Campaign-only (< 60 GB) + explicit OWN_MOD_BO6=t10mod -> campaign, use_t10=yes
check_det "own-campaign-explicit-fix" "$camp_dir" own 48000000000 "OWN_MOD_BO6=t10mod" campaign yes explicit_t10
# 3c. Own Files Campaign-only (< 60 GB) + explicit BO6_T10_MOD=1 -> campaign, use_t10=yes
check_det "own-campaign-env-t10" "$camp_dir" own 48000000000 "BO6_T10_MOD=1" campaign yes explicit_t10
# 3d. Own Files Full build (>= 120 GB) -> full, use_t10=yes
check_det "own-full-135gb" "$full_dir" own 135000000000 "OWN_MOD_BO6=" full yes size_full_build
# 3e. Own Files Full build (70 GB, full exe only) -> full, use_t10=yes
check_det "own-full-exe-only" "$full_exe_only_dir" own 70000000000 "OWN_MOD_BO6=" full yes full_exe_only
# 3f. Own Files Structural full build (105 GB with sp24 + mp24/cod-cod24.exe) -> full, use_t10=yes
check_det "own-structural-105gb" "$full_dir" own 105000000000 "OWN_MOD_BO6=" full yes structural_full_build
# 3g. Own Files depot-marked folder (< 60 GB + .siliconium-bo6-packs.json) -> full, use_t10=yes
check_det "own-pack-marker" "$steam_dir" own 40000000000 "OWN_MOD_BO6=" full yes steam_pack_marker
# 3h. Steam Library BO6 -> ALWAYS steam, use_t10=yes
check_det "steam-library" "$steam_dir" steam 50000000000 "OWN_MOD_BO6=" steam yes steam_library
pass "smart build detection matrix verified across all 8 scenarios"

# 4. Missing t10-mod.exe fails cleanly BEFORE touching displaymode/gamepolicyctl/Wine!
#    Also verify Siliconium never bundles or reads t10-mod.exe from kit/payload/bo6/.
[ ! -e "$orig_kit/payload/bo6/t10-mod.exe" ] && [ ! -L "$orig_kit/payload/bo6/t10-mod.exe" ] || fail "kit/payload/bo6/t10-mod.exe must NEVER be bundled!"
make_pe64 "$kit/payload/bo6/t10-mod.exe"
: > "$events"
if BO6_STEAM_DIR="$steam_dir" /bin/bash "$kit/bo6.sh" launch --steam > "$tmp/missing_t10.out" 2>&1; then
  fail "launch --steam should fail when user-supplied t10-mod.exe is missing (must ignore kit/payload/bo6/t10-mod.exe)"
fi
rm -f "$kit/payload/bo6/t10-mod.exe"
grep -Fq "t10-mod.exe is not installed yet" "$tmp/missing_t10.out" || fail "missing actionable error:\n$(cat "$tmp/missing_t10.out")"
grep -Fq "Download t10-mod.exe" "$tmp/missing_t10.out" || fail "error missing user-download guidance:\n$(cat "$tmp/missing_t10.out")"
grep -Fq "Nebula Discord server" "$tmp/missing_t10.out" || fail "error missing Nebula Discord guidance:\n$(cat "$tmp/missing_t10.out")"
grep -Fq "https://discord.gg/4hpEXFqvNR" "$tmp/missing_t10.out" || fail "error missing Siliconium Discord link:\n$(cat "$tmp/missing_t10.out")"
grep -Fq "Siliconium/t10mod/t10-mod.exe" "$tmp/missing_t10.out" || fail "error missing user drop-in path:\n$(cat "$tmp/missing_t10.out")"
if grep -Fq "kit/payload/bo6/t10-mod.exe" "$tmp/missing_t10.out"; then
  fail "error must not point users into kit/payload/bo6/t10-mod.exe:\n$(cat "$tmp/missing_t10.out")"
fi
[ ! -s "$events" ] || fail "missing t10-mod.exe must abort BEFORE touching displaymode/Wine! Events:\n$(cat "$events")"
pass "missing t10-mod.exe fails fast BEFORE displaymode/Wine with user-download instructions and never reads kit/payload/bo6"

# 5. Own Files Campaign-only (<60 GB) STILL launches sp24-cod.exe even when t10-mod.exe is absent!
: > "$events"
OWN_BO6_DIR="$camp_dir" SIL_BO6_TEST_SIZE_BYTES=48000000000 \
  /bin/bash "$kit/launch.sh" own bo6-play > "$tmp/camp_launch.out" 2>&1 || {
    cat "$tmp/camp_launch.out"; fail "Campaign-only launch failed"
  }
camp_line=$(grep 'args=C:\\bo6\\sp24\\sp24-cod\.exe' "$events" || true)
[ -n "$camp_line" ] || fail "Campaign-only did not launch sp24-cod.exe:\n$(cat "$events")"
echo "$camp_line" | grep -Fq "pfx=$SIL_HOME/prefix-bo6-crossarch|" || fail "wrong prefix for Own Campaign: $camp_line"
echo "$camp_line" | grep -Fq "ca_exe=<unset>|" || fail "Campaign-only should keep default sp24-cod.exe CrossArch scoping: $camp_line"
if echo "$camp_line" | grep -Fq "version=n,b"; then
  fail "Campaign-only must NOT inject version=n,b override: $camp_line"
fi
if echo "$camp_line" | grep -q 'libdx12-reflex-sleep'; then
  fail "Inv #13 violation on Campaign-only launch: $camp_line"
fi
[ ! -e "$camp_dir/t10-mod.exe" ] || fail "Campaign-only launch must NEVER touch or stage t10-mod.exe!"
pass "Own Files <60 GB Campaign-only stays 100% intact (sp24-cod.exe, prefix-bo6-crossarch, Inv #13 preserved)"

# 6. Drop user-supplied t10-mod.exe into $SIL_HOME/t10mod/t10-mod.exe -> Steam Library launches EXCLUSIVELY via t10-mod.exe
mkdir -p "$SIL_HOME/t10mod"
make_pe64 "$SIL_HOME/t10mod/t10-mod.exe"
: > "$events"
BO6_STEAM_DIR="$steam_dir" /bin/bash "$kit/launch.sh" steam bo6-play > "$tmp/steam_launch.out" 2>&1 || {
  cat "$tmp/steam_launch.out"; fail "Steam BO6 T10-Mod launch failed"
}
[ -f "$steam_dir/t10-mod.exe" ] || fail "t10-mod.exe was not atomically staged into Steam BO6 folder"
[ ! -e "$steam_dir/cancelled.xpak" ] || fail "Steam pre-launch did not clean orphan 0-block sparse file!"
[ -f "$SIL_HOME/prefix-bo6-steam-crossarch/drive_c/windows/system32/tar.exe" ] || fail "tar.exe shim was not synchronized into prefix system32"
steam_line=$(grep 'args=C:\\bo6\\t10-mod\.exe' "$events" || true)
[ -n "$steam_line" ] || fail "Steam BO6 did not launch C:\\bo6\\t10-mod.exe:\n$(cat "$events")"
echo "$steam_line" | grep -Fq "pfx=$SIL_HOME/prefix-bo6-steam-crossarch|" || fail "Steam BO6 did not use isolated prefix-bo6-steam-crossarch: $steam_line"
echo "$steam_line" | grep -Fq "steam_id=<unset>|" || fail "Steam BO6 must NEVER set SteamAppId: $steam_line"
echo "$steam_line" | grep -Fq "ca_exe=cod-cod24.exe,cod24-cod.exe,mp24-cod.exe,cod.exe,sp24-cod.exe|" || fail "T10-Mod SIL_CROSSARCH_EXE mismatch: $steam_line"
echo "$steam_line" | grep -Fq "reflex_exe=cod-cod24.exe,cod24-cod.exe,mp24-cod.exe,cod.exe|" || fail "Inv #13 SIL_REFLEX_EXE scoping mismatch: $steam_line"
echo "$steam_line" | grep -Fq "ds_exe=cod-cod24.exe,cod24-cod.exe,mp24-cod.exe,cod.exe,sp24-cod.exe|" || fail "SIL_DIRECT_SCANOUT_EXE mismatch: $steam_line"
echo "$steam_line" | grep -Fq "sc_exe=cod-cod24.exe,cod24-cod.exe,mp24-cod.exe,cod.exe,sp24-cod.exe|" || fail "SIL_MTL_CACHE_EXE mismatch: $steam_line"
echo "$steam_line" | grep -Fq "m4opt_exe=cod-cod24.exe,cod24-cod.exe,mp24-cod.exe,cod.exe,sp24-cod.exe|" || fail "SIL_METAL4_OPT_EXE mismatch: $steam_line"
echo "$steam_line" | grep -Fq "version=n,b;" || fail "T10-Mod mode missing version=n,b in WINEDLLOVERRIDES: $steam_line"
echo "$steam_line" | grep -Fq "libbo6-crossarch-arm64.dylib" || fail "T10-Mod mode missing libbo6-crossarch-arm64.dylib: $steam_line"
if echo "$steam_line" | grep -q 'libdx12-reflex-sleep-arm64\.dylib'; then
  fail "Inv #13 violation: T10-Mod chained standalone libdx12-reflex-sleep-arm64 alongside libbo6-crossarch-arm64: $steam_line"
fi
grep -q 'args=sc stop lumen_randgrid_cer' "$events" || fail "T10-Mod cleanup did not stop lumen_randgrid_cer"
if grep -qi 'Steam\.exe' "$events"; then
  fail "Steam BO6 MUST NEVER invoke Steam.exe!"
fi
pass "Steam Library BO6 launches EXCLUSIVELY via t10-mod.exe in prefix-bo6-steam-crossarch with CrossArch VMProtect + version=n,b + tar.exe + Inv #13"

# 6b. BO6_CROSSARCH_NOP=0 in T10-Mod mode falls back to standalone libdx12-reflex-sleep-arm64.dylib
: > "$events"
BO6_STEAM_DIR="$steam_dir" BO6_CROSSARCH_NOP=0 /bin/bash "$kit/launch.sh" steam bo6-play > "$tmp/steam_nonop.out" 2>&1 || {
  cat "$tmp/steam_nonop.out"; fail "Steam BO6 T10-Mod BO6_CROSSARCH_NOP=0 launch failed"
}
nonop_line=$(grep 'args=C:\\bo6\\t10-mod\.exe' "$events" || true)
[ -n "$nonop_line" ] || fail "BO6_CROSSARCH_NOP=0 did not launch t10-mod.exe:\n$(cat "$events")"
if echo "$nonop_line" | grep -q 'libbo6-crossarch-arm64\.dylib'; then
  fail "BO6_CROSSARCH_NOP=0 still loaded libbo6-crossarch-arm64.dylib: $nonop_line"
fi
echo "$nonop_line" | grep -Fq "libdx12-reflex-sleep-arm64.dylib" || fail "BO6_CROSSARCH_NOP=0 should chain standalone libdx12-reflex-sleep-arm64.dylib: $nonop_line"
pass "BO6_CROSSARCH_NOP=0 falls back cleanly to standalone libdx12-reflex-sleep-arm64.dylib"

# 6c. Unsupported BO6 version error from t10-mod.exe is unwrapped and surfaced clearly
if MOCK_T10_UNSUPPORTED=1 BO6_STEAM_DIR="$steam_dir" /bin/bash "$kit/bo6.sh" launch --steam > "$tmp/t10_unsup.out" 2>&1; then
  fail "Unsupported BO6 build exit 1 should fail launch"
fi
grep -Fq "t10-mod.exe does not support this Black Ops 6 build yet" "$tmp/t10_unsup.out" || fail "missing clear unsupported-version guidance:\n$(cat "$tmp/t10_unsup.out")"
grep -Fq "Season 6 (1.22.0)" "$tmp/t10_unsup.out" || fail "missing Season 6 (1.22.0) compatibility note:\n$(cat "$tmp/t10_unsup.out")"
# Also verify runas handoff (Process 1 exits 0 while elevated Process 2 logs [ERROR] in launcher.log)
if MOCK_T10_RUNAS_UNSUPPORTED=1 BO6_STEAM_DIR="$steam_dir" /bin/bash "$kit/bo6.sh" launch --steam > "$tmp/t10_runas_unsup.out" 2>&1; then
  fail "runas handoff with [ERROR] in launcher.log should fail launch"
fi
grep -Fq "t10-mod.exe does not support this Black Ops 6 build yet" "$tmp/t10_runas_unsup.out" || fail "missing runas launcher.log error guidance:\n$(cat "$tmp/t10_runas_unsup.out")"
rm -f "$SIL_HOME/prefix-bo6-steam-crossarch/drive_c/users/player/AppData/Local/t10-mod/launcher.log"
pass "t10-mod.exe unsupported-version error unwrapped and surfaced cleanly (direct & runas handoff)"

# 7. Own Files >=120 GB full build automatically stages & launches t10-mod.exe in prefix-bo6-crossarch
: > "$events"
OWN_BO6_DIR="$full_dir" SIL_BO6_TEST_SIZE_BYTES=135000000000 \
  /bin/bash "$kit/launch.sh" own bo6-play > "$tmp/full_launch.out" 2>&1 || {
    cat "$tmp/full_launch.out"; fail "Own Files full build T10-Mod launch failed"
  }
full_line=$(grep 'args=C:\\bo6\\t10-mod\.exe' "$events" || true)
[ -n "$full_line" ] || fail "Own Files >=120 GB full build did not launch t10-mod.exe:\n$(cat "$events")"
echo "$full_line" | grep -Fq "pfx=$SIL_HOME/prefix-bo6-crossarch|" || fail "Own Files full build used wrong prefix: $full_line"
echo "$full_line" | grep -Fq "ds_exe=cod-cod24.exe,cod24-cod.exe,mp24-cod.exe,cod.exe,sp24-cod.exe|" || fail "Own Files full build missing SIL_DIRECT_SCANOUT_EXE: $full_line"
echo "$full_line" | grep -Fq "sc_exe=cod-cod24.exe,cod24-cod.exe,mp24-cod.exe,cod.exe,sp24-cod.exe|" || fail "Own Files full build missing SIL_MTL_CACHE_EXE: $full_line"

# 7b. cod24-cod.exe / mp24-cod.exe + Randgrid.sys + t10-mod.log preservation check
nebula_dir="$tmp/BO6 Nebula Layout"
mkdir -p "$nebula_dir/cod24"
make_pe64 "$nebula_dir/cod24/cod24-cod.exe"
make_pe64 "$nebula_dir/mp24-cod.exe"
printf 'driver' > "$nebula_dir/Randgrid.sys"
printf 'previous-t10-log\n' > "$nebula_dir/t10-mod.log"
check_det "nebula-cod24-mp24" "$nebula_dir" own 75000000000 "OWN_MOD_BO6=" full yes full_exe_only
: > "$events"
OWN_BO6_DIR="$nebula_dir" SIL_BO6_TEST_SIZE_BYTES=75000000000 \
  /bin/bash "$kit/launch.sh" own bo6-play > "$tmp/nebula_launch.out" 2>&1 || {
    cat "$tmp/nebula_launch.out"; fail "Nebula layout T10-Mod launch failed"
  }
grep -q 'args=sc stop atvi-randgrid_sr_offline' "$events" || fail "Randgrid.sys service not hosted/stopped for Nebula T10-Mod build"
[ "$(cat "$nebula_dir/t10-mod.log")" = "previous-t10-log" ] || fail "t10-mod.log was altered or removed!"
grep -Fq "t10-mod log: $(cd -P "$nebula_dir" && pwd -P)/t10-mod.log" "$SIL_HOME/logs/bo6.log" || fail "t10-mod.log path not recorded in logs/bo6.log"
pass "cod24-cod.exe/mp24-cod.exe detection, Randgrid.sys hosting, and t10-mod.log preservation verified"
pass "Own Files >=120 GB full build auto-switches to t10-mod.exe in prefix-bo6-crossarch"

# 8. Own Files Campaign-only (<60 GB) with explicit OWN_MOD_BO6=t10mod launches t10-mod.exe
: > "$events"
OWN_BO6_DIR="$camp_dir" OWN_MOD_BO6=t10mod SIL_BO6_TEST_SIZE_BYTES=48000000000 \
  /bin/bash "$kit/launch.sh" own bo6-play > "$tmp/fix_launch.out" 2>&1 || {
    cat "$tmp/fix_launch.out"; fail "Explicit OWN_MOD_BO6=t10mod launch failed"
  }
grep -q 'args=C:\\bo6\\t10-mod\.exe' "$events" || fail "OWN_MOD_BO6=t10mod did not launch t10-mod.exe:\n$(cat "$events")"
rm -f "$camp_dir/t10-mod.exe"
pass "explicit OWN_MOD_BO6=t10mod overrides <60 GB Campaign build to launch t10-mod.exe"

# 9. T10-Mod sidebar tab (`launch.sh t10mod play`) honors BO6_T10_SOURCE=own vs steam
: > "$events"
OWN_BO6_DIR="$camp_dir" BO6_STEAM_DIR="$steam_dir" BO6_T10_SOURCE=own SIL_BO6_TEST_SIZE_BYTES=48000000000 \
  /bin/bash "$kit/launch.sh" t10mod play > "$tmp/tab_own.out" 2>&1 || {
    cat "$tmp/tab_own.out"; fail "launch.sh t10mod play (own) failed"
  }
grep 'args=C:\\bo6\\t10-mod\.exe' "$events" | grep -Fq "pfx=$SIL_HOME/prefix-bo6-crossarch|" || \
  fail "BO6_T10_SOURCE=own did not use Own prefix"
rm -f "$camp_dir/t10-mod.exe"

: > "$events"
OWN_BO6_DIR="$camp_dir" BO6_STEAM_DIR="$steam_dir" BO6_T10_SOURCE=steam \
  /bin/bash "$kit/launch.sh" t10mod play > "$tmp/tab_steam.out" 2>&1 || {
    cat "$tmp/tab_steam.out"; fail "launch.sh t10mod play (steam) failed"
  }
grep 'args=C:\\bo6\\t10-mod\.exe' "$events" | grep -Fq "pfx=$SIL_HOME/prefix-bo6-steam-crossarch|" || \
  fail "BO6_T10_SOURCE=steam did not use Steam prefix"
pass "launch.sh t10mod play honors BO6_T10_SOURCE=own|steam"

# 10. Symlinked t10-mod.exe inside game dir is strictly rejected; $home/t10mod/t10-mod.exe drop-in works
rm -f "$steam_dir/t10-mod.exe"
make_pe64 "$tmp/ext_t10.exe"
ln -s "$tmp/ext_t10.exe" "$steam_dir/t10-mod.exe"
if BO6_STEAM_DIR="$steam_dir" /bin/bash "$kit/bo6.sh" launch --steam > "$tmp/sym_t10.out" 2>&1; then
  fail "symlinked t10-mod.exe in game dir must be rejected!"
fi
grep -Fq "Refusing to overwrite symlinked t10-mod.exe" "$tmp/sym_t10.out" || fail "wrong symlink rejection message:\n$(cat "$tmp/sym_t10.out")"
rm -f "$steam_dir/t10-mod.exe"

# Drop-in $home/t10mod/t10-mod.exe works AND status/detect/launch work with ZERO python3!
nopy="$tmp/nopy"
mkdir -p "$nopy"
printf '#!/bin/sh\necho "FAIL: python3 invoked" >&2\nexit 99\n' > "$nopy/python3"
chmod +x "$nopy/python3"
: > "$events"
PATH="$nopy:$PATH" BO6_STEAM_DIR="$steam_dir" OWN_BO6_DIR="$camp_dir" SIL_BO6_TEST_SIZE_BYTES=48000000000 \
  /bin/bash "$kit/bo6.sh" status > "$tmp/st_nopy.out" 2>&1 || { cat "$tmp/st_nopy.out"; fail "status failed without python3"; }
grep -Fxq "t10_mod=installed" "$tmp/st_nopy.out" || fail "t10_mod=installed missing:\n$(cat "$tmp/st_nopy.out")"
grep -Fxq "own_build_kind=campaign" "$tmp/st_nopy.out" || fail "own_build_kind=campaign missing:\n$(cat "$tmp/st_nopy.out")"
grep -Fxq "own_uses_t10=no" "$tmp/st_nopy.out" || fail "own_uses_t10=no missing:\n$(cat "$tmp/st_nopy.out")"
PATH="$nopy:$PATH" BO6_STEAM_DIR="$steam_dir" /bin/bash "$kit/bo6.sh" launch --steam > "$tmp/t10_nopy.out" 2>&1 || {
  cat "$tmp/t10_nopy.out"; fail "T10-Mod launch failed without python3"
}
pass "symlinked t10-mod.exe rejected, \$home/t10mod drop-in works, and status/detect/launch have zero python3 dependency"

echo "ALL BO6 T10-MOD & SMART BUILD DETECTION CHECKS PASSED"
