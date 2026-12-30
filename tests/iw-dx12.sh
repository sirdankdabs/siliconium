#!/bin/bash
# Offline end-to-end tests for MWII, MWIII, and Vanguard Own Files DX12 foundation
# (kit/iw-dx12.sh and kit/launch.sh dispatch).
# Verifies:
#   - Executable resolution (sp22/, sp23/, _retail_/, root exes, parent step-up, PE32+ check, .MacPacker-* rejection)
#   - CrossArch default on macOS 27+ + Rosetta 2 fallback on macOS 15-26 or <P>_ENGINE=rosetta
#   - Generic safe DX12 shims ONLY (Direct Scanout, Shader Cache, Metal4-Opt, Reflex Sleep, msync on wineserver only)
#   - ZERO MW2019-specific binaries/patches/env ever loaded (no libmw19-*, mw19-settings-guard, SIL_IW8_CA_ABI)
#   - Dynamic Ricochet driver (Randgrid.sys / brynhildr.sys) lifecycle, display restore-before-teardown,
#     Documents isolation, symlink guards, pre-Metal rc=134 retry, and zero python3 runtime dependency.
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

# 1. Build disposable kit copy
kit="$tmp/kit"
mkdir -p "$kit/tools" "$kit/payload/bo6" "$kit/payload/bo7/native-wine/x86_64-unix" "$kit/payload/bo7/native-wine/x86_64-windows" \
         "$kit/payload/mw4" "$kit/payload/dx12" "$kit/payload/mw19"
cp "$orig_kit/iw-dx12.sh" "$orig_kit/launch.sh" "$kit/"
cp "$orig_kit/tools/migrate.sh" "$orig_kit/tools/dx12-common.sh" "$orig_kit/tools/dx12-display.sh" \
   "$orig_kit/tools/crossarch-engine.sh" "$orig_kit/tools/crossarch-prefix.sh" \
   "$orig_kit/tools/crossarch-controllers.sh" "$orig_kit/tools/bo6-crossarch-abi.sh" \
   "$orig_kit/tools/digest.sh" "$kit/tools/"
chmod +x "$kit/iw-dx12.sh" "$kit/launch.sh"
printf 'stub-overlay' > "$kit/payload/bo7/crossarch-overlay.tar.xz"
printf 'ntdll' > "$kit/payload/bo7/native-wine/x86_64-unix/ntdll.so"
printf 'ci' > "$kit/payload/bo7/native-wine/x86_64-windows/ci.dll"
printf 'bcrypt' > "$kit/payload/bo7/native-wine/x86_64-windows/bcrypt.dll"

# Stub native-wine.sh so Rosetta 2 fallback uses our pre-staged stub engine offline
# and preserves a snapshot of the generated .reg file for test assertions.
cat > "$kit/tools/native-wine.sh" <<'NW'
sil_native_prepare() { return 0; }
sil_native_registry() {
  local reg_file=$1 stamp=$2
  [ -f "$reg_file" ] && cp "$reg_file" "${reg_file}.snap" 2>/dev/null || true
  rm -f "$reg_file"
  printf 'stub-reg\n' > "$stamp"
}
NW

cat > "$tmp/stub.c" <<'EOF'
void sil_iw_test_stub(void) {}
EOF
for dylib in \
  "$kit/payload/bo6/libbo6-crossarch-arm64.dylib" \
  "$kit/payload/mw4/libmw4-msync-vmmap.dylib" \
  "$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib" \
  "$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib" \
  "$kit/payload/dx12/libdx12-shader-cache-arm64.dylib" \
  "$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib" \
  "$kit/payload/mw19/libmw19-crossarch-arm64.dylib"; do
  clang -arch arm64 -O2 -dynamiclib -mmacosx-version-min=15.0 \
    -install_name "@rpath/$(basename "$dylib")" -o "$dylib" "$tmp/stub.c"
  codesign -fs - "$dylib" >/dev/null 2>&1
done
# Create x86_64/arm64 stubs for Rosetta dylibs (and decoy libmw19-rosetta-nop that must NEVER load)
cp "$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib" "$kit/payload/dx12/libdx12-reflex-sleep-x86_64.dylib"
cp "$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib" "$kit/payload/dx12/libdx12-rosetta-nop-x86_64.dylib"
cp "$kit/payload/mw19/libmw19-crossarch-arm64.dylib" "$kit/payload/mw19/libmw19-rosetta-nop-x86_64.dylib"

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
mkdir -p "$HOME/Documents" "$SIL_HOME/cache" "$SIL_HOME/logs" "$SIL_HOME/engine/bin" "$SIL_HOME/engine/lib/wine/x86_64-unix"
printf '#!/bin/sh\nexit 0\n' > "$SIL_HOME/engine/lib/wine/x86_64-unix/wine"
printf '#!/bin/sh\nexit 0\n' > "$SIL_HOME/engine/bin/wineserver"
chmod +x "$SIL_HOME/engine/lib/wine/x86_64-unix/wine" "$SIL_HOME/engine/bin/wineserver"

gptk="$SIL_HOME/cache/gptk4"
mkdir -p "$gptk/D3DMetal.framework/Versions/A" "$gptk/CrossArchitecture.framework" \
         "$gptk/external" "$gptk/wine/aarch64-unix" "$gptk/wine/aarch64-windows" "$gptk/wine/x86_64-windows"
printf 'D3DMetal-4.0b4\n' > "$gptk/VERSION"
printf 'd3dmetal' > "$gptk/D3DMetal.framework/Versions/A/D3DMetal"
printf 'ca-fw' > "$gptk/CrossArchitecture.framework/CrossArchitecture"
printf 'd3dshared' > "$gptk/external/libd3dshared.dylib"
printf 'libca-so' > "$gptk/wine/aarch64-unix/libcrossarchitecture.so"
for dll in libcrossarchitecture.dll dxgi.dll d3d12core.dll d3d12.dll nvngx-on-metalfx.dll; do
  printf '%s' "$dll" > "$gptk/wine/aarch64-windows/$dll"
  printf '%s' "$dll" > "$gptk/wine/x86_64-windows/$dll"
done

events="$tmp/events.log"
export TEST_EVENTS="$events"

stage_engines_for() {
  local id=$1
  local eng="$SIL_HOME/cache/${id}-crossarch-engine"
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
if [ "${1:-}" = "regedit" ] && [ -n "${2:-}" ]; then
  reg_rel="${2#C:\\}"
  reg_rel="${reg_rel//\\//}"
  [ -f "$WINEPREFIX/drive_c/$reg_rel" ] && cp "$WINEPREFIX/drive_c/$reg_rel" "$WINEPREFIX/drive_c/last-reg.snap" 2>/dev/null || true
fi
printf 'WINE|pfx=%s|cwd=%s|dyld=%s|ca_exe=%s|ca_abi=%s|drv_host=%s|rwx_elide=%s|ntqit=%s|sysfast=%s|keyguard=%s|fsprom=%s|sfg=%s|sig1=%s|tap=%s|bink=%s|stess=%s|dopt=%s|ov_nodx12=%s|mvk_log=%s|exe_ov=%s|nan=%s,%s|ffn=%s|uat=%s|rsc=%s|snm=%s|srm=%s|ros_nop_exe=%s|winedebug=%s|msync=%s|esync=%s|drawables=%s|vram=%s|fake_vram=%s|mtl_cache=%s|jit_depth=%s|reflex_jit=%s|coh=%s|rgb32=%s|rtz=%s|dllov=%s|reflex_app=%s|reflex_exe=%s|ds_exe=%s|sc_exe=%s|m4opt_exe=%s|iw8_abi=%s|avx=%s|teb16k=%s|oodle=%s|cap_fix=%s|eft_fix=%s|cache=%s|args=%s\n' \
  "${WINEPREFIX:-}" "$cwd" "${STUB_DYLD_SEEN:-}" "${SIL_CROSSARCH_EXE-<unset>}" \
  "${SIL_CROSSARCH_ABI-<unset>}" "${SIL_CROSSARCH_DRV_HOST-<unset>}" \
  "${SIL_CROSSARCH_RWX_ELIDE-<unset>}" "${SIL_NTQIT_FAST-<unset>}" \
  "${SIL_CROSSARCH_SYSCALL_FAST-<unset>}" "${SIL_ASYNC_KEY_GUARD-<unset>}" \
  "${BO6_CA_FS_PROMOTE-<unset>}" \
  "${SIL_SURFACE_FLUSH_GUARD-<unset>}" "${SIL_SIGUSR1_GUARD-<unset>}" \
  "${SIL_REFLEX_METAL_TAP-<unset>}" "${BO6_BINK_FIX-<unset>}" \
  "${BO6_SKIP_TESS-<unset>}" "${BO6_DISMISS_OPTIMAL-<unset>}" \
  "${SteamOverlayDisableDX12-<unset>}" "${MVK_CONFIG_LOG_LEVEL-<unset>}" "${D3DM_EXE_OVERRIDE-<unset>}" \
  "${D3DM_SAMPLE_NAN_TO_ZERO-<unset>}" "${D3DM_FLUSH_POS_INF_TO_NAN-<unset>}" \
  "${SIL_IR_FLUSH_FRAG_NAN-<unset>}" "${SIL_IR_UNALIGNED_TYPED-<unset>}" \
  "${SIL_IR_REDUCE_SINCOS-<unset>}" "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}" \
  "${SIL_MTLFX_REACTIVE_MODE-<unset>}" \
  "${SIL_ROSETTA_NOP_EXE-<unset>}" \
  "${WINEDEBUG-<unset>}" "${WINEMSYNC-<unset>}" "${WINEESYNC-<unset>}" \
  "${WINE_METAL_MAX_DRAWABLES-<unset>}" "${SIL_VRAM_BUDGET_MB-<unset>}" \
  "${DX12_FAKE_VRAM_MB-<unset>}" "${MTL_SHADER_CACHE_SIZE-<unset>}" \
  "${SIL_REFLEX_JIT_DEPTH-<unset>}" "${SIL_REFLEX_JIT-<unset>}" \
  "${SIL_IR_COHERENT_MASK-<unset>}" "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS-<unset>}" \
  "${D3DM_FORCE_RTZ_TEXWRITE-<unset>}" \
  "${WINEDLLOVERRIDES-<unset>}" \
  "${SIL_REFLEX_APP-<unset>}" "${SIL_REFLEX_EXE-<unset>}" \
  "${SIL_DIRECT_SCANOUT_EXE-<unset>}" "${SIL_MTL_CACHE_EXE-<unset>}" \
  "${SIL_METAL4_OPT_EXE-<unset>}" "${SIL_IW8_CA_ABI-<unset>}" \
  "${ROSETTA_ADVERTISE_AVX-<unset>}" "${SIL_TEB_16K-<unset>}" \
  "${SIL_OODLE_JIT-<unset>}" \
  "${SIL_CAP_FIX-<unset>}" "${SIL_EFT_W3D_FIX-<unset>}" \
  "${DIRHELPER_USER_DIR_SUFFIX:-}" "$*" >> "$TEST_EVENTS"
case "${1:-}" in
  wineboot)
    mkdir -p "$WINEPREFIX/drive_c/windows/system32" "$WINEPREFIX/drive_c/windows/syswow64" \
             "$WINEPREFIX/drive_c/users/player/AppData/Roaming/r4v3n_steam_files"
    ln -sfn "$HOME/Documents" "$WINEPREFIX/drive_c/users/player/Documents"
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
    if [ "${1:-}" = "sc" ]; then
      if [ "${2:-}" = "config" ] && [ "${TEST_SC_FAIL_CONFIG:-0}" = "1" ]; then
        exit 1
      fi
      if [ "${2:-}" = "start" ] && [ "${TEST_SC_STAY_STOPPED:-0}" != "1" ]; then
        [ -n "${TEST_SC_STATE_FILE:-}" ] && printf 'RUNNING\n' > "$TEST_SC_STATE_FILE"
      fi
      if [ "${2:-}" = "query" ]; then
        if [ "${TEST_SC_INIT_STOPPED:-0}" = "1" ] && { [ -z "${TEST_SC_STATE_FILE:-}" ] || [ ! -f "$TEST_SC_STATE_FILE" ]; }; then
          echo "        STATE              : 1  STOPPED"
        else
          echo "        STATE              : 4  RUNNING"
        fi
      fi
    fi
    exit 0
    ;;
  *.exe)
    if [ "${TEST_RETRY_ONCE:-0}" = "1" ] && [ ! -f "$TEST_RETRY_FLAG" ]; then
      : > "$TEST_RETRY_FLAG"
      printf 'assertion failed: emulated forward to an arm pc (ThreadContextRegisterState.cpp:395 move_to_instruction_boundary)\n'
      exit 134
    fi
    if [ "${TEST_CRASH_EXIT:-0}" != "0" ]; then
      exit "$TEST_CRASH_EXIT"
    fi
    echo "[D3DMetal:LOG:717F] Starting Metal"
    printf '1234' > "$cwd/__cod"
    exit 0
    ;;
esac
exit 0
WINE
  chmod +x "$eng/bin/wine" "$eng/bin/wine.sh"

  local sig
  sig=$({
    printf '%s-ca-v1\n%s\n' "$id" "8c201d6b3f7967790c528579186efd4633e526f759dd956a9ab04cc3514352f9"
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
      /usr/bin/openssl dgst -sha256 -r "$f" | LC_ALL=C /usr/bin/sed 's/ \*/  /'
    done
  } | /usr/bin/openssl dgst -sha256 -r | awk '{print $1}')
  printf '%s\n' "$sig" > "$eng/.sil-${id}-ca-sig"

  # Native Rosetta 2 stub engine
  local neng="$SIL_HOME/cache/${id}-native-engine"
  mkdir -p "$neng/bin" "$neng/lib/wine/x86_64-unix"
  cp "$eng/bin/wineserver" "$eng/bin/wineserver.sh" "$neng/bin/"
  cp "$eng/bin/wine" "$neng/lib/wine/x86_64-unix/wine"
  cp "$eng/bin/wine.sh" "$neng/lib/wine/x86_64-unix/wine.sh"
}

stage_engines_for mwii
stage_engines_for mwiii
stage_engines_for vanguard

mock_dm="$tmp/mock-dm"
cat > "$mock_dm" <<'DM'
#!/bin/bash
printf 'DISPLAYMODE|args=%s\n' "$*" >> "$TEST_EVENTS"
case "${1:-}" in
  current) echo "1920 1080 60" ;;
  plan) echo "1920 1080 60 1x 1920 1080" ;;
  name) echo "${TEST_MON_NAME:-XB273K V6}" ;;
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

# 2. Build synthetic game directories for MWII, MWIII, and Vanguard
mwii_dir="$tmp/Modern Warfare II"
mkdir -p "$mwii_dir/sp22"
make_pe64 "$mwii_dir/sp22/sp22-cod.exe"
printf 'driver' > "$mwii_dir/Randgrid.sys"
printf '@echo off\r\nset DRIVERNAME=atvi-randgrid_mwii_test\r\n' > "$mwii_dir/!start_sp22.bat"

mwiii_dir="$tmp/Modern Warfare III"
mkdir -p "$mwiii_dir/_retail_/sp23"
make_pe64 "$mwiii_dir/_retail_/sp23/sp23-cod.exe"
printf 'driver' > "$mwiii_dir/Randgrid.sys"

vg_dir="$tmp/Call of Duty Vanguard"
mkdir -p "$vg_dir/_retail_"
make_pe64 "$vg_dir/_retail_/Vanguard.exe"
printf 'driver' > "$vg_dir/_retail_/brynhildr.sys"

# 3. MWII E2E CrossArch launch (sp22/ parent step-up, shadowed python3, pre-Metal rc=134 retry,
#    MWII-native-opt Metal 4 IR/RTZ/RGB32/CS-SNM safety triad, ARM64 CrossArch fast-paths,
#    SteamOverlayDisableDX12=1, vulkan-1=/libxess=/ARM64X CRT overrides, dual Documents/Call of Duty MWII
#    + Call of Duty Launch-1 preseed, .sil-mwii-tune-v6 water/SSR/weather/DoF + safety-guard tuner,
#    SteamRIP outer-wrapper dual SP/MP modes, atvi-hrist_sr_offline Ricochet service, language
#    defense-in-depth, crash summarizer)
nopy="$tmp/nopy"
mock_m1="$tmp/mock-m1"
mock_m5="$tmp/mock-m5"
mkdir -p "$nopy" "$mock_m1" "$mock_m5"
printf '#!/bin/sh\necho "FAIL: python3 invoked" >&2\nexit 99\n' > "$nopy/python3"
chmod +x "$nopy/python3"
cat > "$mock_m1/sysctl" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "-n" ] && [ "${2:-}" = "machdep.cpu.brand_string" ]; then
  echo "Apple M1 Pro"
  exit 0
fi
exec /usr/sbin/sysctl "$@"
EOF
cat > "$mock_m5/sysctl" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "-n" ] && [ "${2:-}" = "machdep.cpu.brand_string" ]; then
  echo "Apple M5"
  exit 0
fi
exec /usr/sbin/sysctl "$@"
EOF
chmod +x "$mock_m1/sysctl" "$mock_m5/sysctl"

host_snm_tag=""
host_snm_val="<unset>"

mwii_ov_hash=$(printf '%s' "MWII-native-opt" | /usr/bin/shasum -a 256 | awk '{print substr($1, 1, 6)}')
fake_mwii_cache="$SIL_HOME/darwin-cache-mwii"
mkdir -p "$fake_mwii_cache/io.siliconium.mwii.crossarch.mtl1.bc1.nan11.g40b4.os25A1" \
         "$fake_mwii_cache/io.siliconium.mwii.crossarch.mtl1.bc1.nan00.g30b1.os26C62" \
         "$fake_mwii_cache/io.siliconium.mwii.crossarch.mtl1.bc1.nan11.g40b4.os26C62"

: > "$events"
rm -f "$tmp/retry-mwii"
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_dir/sp22" MWII_OS_VERSION="27.3" MWII_OS_BUILD="26C62" \
  SIL_DARWIN_CACHE_DIR="$fake_mwii_cache" MWII_SC_POLL_DELAY=0.01 \
  TEST_RETRY_ONCE=1 TEST_RETRY_FLAG="$tmp/retry-mwii" \
  /bin/bash "$kit/launch.sh" own mwii-play > "$tmp/mwii.out" 2>&1 || {
    cat "$tmp/mwii.out"; fail "MWII CrossArch launch failed"
  }
[ -f "$tmp/retry-mwii" ] || fail "MWII pre-Metal rc=134 retry did not execute"
grep -Fq "Retrying once" "$tmp/mwii.out" || fail "MWII missing retry message"
mwii_line=$(grep 'args=C:\\mwii\\sp22\\sp22-cod\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" | tail -n 1 || true)
[ -n "$mwii_line" ] || fail "MWII did not launch C:\\mwii\\sp22\\sp22-cod.exe with bootstrapper arg:\n$(cat "$events")"
echo "$mwii_line" | grep -Fq "pfx=$SIL_HOME/prefix-mwii-crossarch|" || fail "wrong MWII prefix: $mwii_line"
echo "$mwii_line" | grep -Fq "ca_exe=sp22-cod.exe,cod22-cod.exe,cod.exe|" || fail "wrong MWII SIL_CROSSARCH_EXE: $mwii_line"
echo "$mwii_line" | grep -Fq "rwx_elide=1|" || fail "MWII missing SIL_CROSSARCH_RWX_ELIDE=1: $mwii_line"
echo "$mwii_line" | grep -Fq "ntqit=1|sysfast=1|keyguard=1|fsprom=1|" || fail "MWII wrong CrossArch fast-hook defaults (expected ntqit=1|sysfast=1|keyguard=1|fsprom=1): $mwii_line"
echo "$mwii_line" | grep -Fq "sfg=0|sig1=0|" || fail "MWII missing single-owner m4opt guard suppression: $mwii_line"
echo "$mwii_line" | grep -Fq "tap=0|" || fail "MWII should disable SIL_REFLEX_METAL_TAP when SIL_REFLEX_JIT=0: $mwii_line"
echo "$mwii_line" | grep -Fq "bink=1|stess=0|dopt=1|" || fail "MWII wrong bink/stess/dopt defaults (bink should default 1): $mwii_line"
echo "$mwii_line" | grep -Fq "ov_nodx12=1|" || fail "MWII missing SteamOverlayDisableDX12=1: $mwii_line"
echo "$mwii_line" | grep -Fq "exe_ov=MWII-native-opt|" || fail "MWII should default D3DM_EXE_OVERRIDE=MWII-native-opt: $mwii_line"
echo "$mwii_line" | grep -Fq "nan=1,1|" || fail "MWII should default nan=1,1 across all M1-M5+: $mwii_line"
echo "$mwii_line" | grep -Fq "ffn=1|" || fail "MWII default METAL4_OPT=1 missing SIL_IR_FLUSH_FRAG_NAN=1: $mwii_line"
echo "$mwii_line" | grep -Fq "snm=${host_snm_val}|" || fail "MWII default SIL_SAMPLE_NAN_STAGE_MASK mismatch (expected ${host_snm_val}): $mwii_line"
echo "$mwii_line" | grep -Fq "srm=0|" || fail "MWII should keep SIL_MTLFX_REACTIVE_MODE=0: $mwii_line"
echo "$mwii_line" | grep -Fq "coh=0x100|" || fail "MWII default METAL4_OPT=1 missing SIL_IR_COHERENT_MASK=0x100: $mwii_line"
echo "$mwii_line" | grep -Fq "rgb32=1|" || fail "MWII missing default D3DM_SUPPORT_RGB32_TYPED_BUFFERS=1: $mwii_line"
echo "$mwii_line" | grep -Fq "rtz=1|" || fail "MWII missing default D3DM_FORCE_RTZ_TEXWRITE=1: $mwii_line"
echo "$mwii_line" | grep -Fq "winedebug=-all|" || fail "MWII normal launch should keep WINEDEBUG=-all: $mwii_line"
echo "$mwii_line" | grep -Fq ';C:\mwii\sp22\vcruntime140,C:\mwii\sp22\vcruntime140_1,C:\mwii\sp22\msvcp140,C:\mwii\sp22\concrt140=n,b' || \
  fail "MWII default crt_def=0 missing native MSVC CRT bundle override: $mwii_line"
if echo "$mwii_line" | grep -Fq ";vcruntime140,msvcp140,dbghelp=b,n;"; then
  fail "MWII must not split ARM64X CRT builtins (causes 0x05C22CA8 Lua readStats crash): $mwii_line"
fi
echo "$mwii_line" | grep -Fq ";vulkan-1=;winevulkan=" || fail "MWII missing vulkan-1=/winevulkan= MoltenVK suppression: $mwii_line"
echo "$mwii_line" | grep -Fq "mvk_log=0|" || fail "MWII missing MVK_CONFIG_LOG_LEVEL=0: $mwii_line"
echo "$mwii_line" | grep -Fq ";libxess=" || fail "MWII missing libxess= suppression when MetalFX active: $mwii_line"
if echo "$mwii_line" | grep -Fq ";GameOverlayRenderer64="; then
  fail "MWII default launch must NOT disable GameOverlayRenderer64 via empty override: $mwii_line"
fi
echo "$mwii_line" | grep -Fq "reflex_jit=0|" || fail "MWII should default SIL_REFLEX_JIT=0: $mwii_line"
echo "$mwii_line" | grep -Fq "mtl_cache=4294967296|" || fail "MWII missing MTL_SHADER_CACHE_SIZE=4294967296: $mwii_line"
echo "$mwii_line" | grep -Fq "libbo6-crossarch-arm64.dylib" || fail "MWII missing CrossArch interposer: $mwii_line"
echo "$mwii_line" | grep -Fq "libdx12-direct-scanout-arm64.dylib" || fail "MWII missing Direct Scanout dylib: $mwii_line"
echo "$mwii_line" | grep -Fq "libdx12-shader-cache-arm64.dylib" || fail "MWII missing Shader Cache dylib: $mwii_line"
echo "$mwii_line" | grep -Fq "libdx12-metal4-opt-arm64.dylib" || fail "MWII default launch missing libdx12-metal4-opt-arm64.dylib: $mwii_line"
if echo "$mwii_line" | grep -q 'libdx12-reflex-sleep-arm64\.dylib'; then
  fail "Inv #13 violation: MWII chained standalone libdx12-reflex-sleep-arm64 alongside libbo6-crossarch-arm64: $mwii_line"
fi
echo "$mwii_line" | grep -Fq "reflex_app=mwii|" || fail "wrong MWII reflex app: $mwii_line"
echo "$mwii_line" | grep -Fq "ds_exe=sp22-cod.exe,cod22-cod.exe,cod.exe|" || fail "wrong MWII SIL_DIRECT_SCANOUT_EXE: $mwii_line"
echo "$mwii_line" | grep -Fq "sc_exe=sp22-cod.exe,cod22-cod.exe,cod.exe|" || fail "wrong MWII SIL_MTL_CACHE_EXE: $mwii_line"
echo "$mwii_line" | grep -Fq "m4opt_exe=sp22-cod.exe,cod22-cod.exe,cod.exe|" || fail "wrong MWII metal4-opt scope: $mwii_line"
echo "$mwii_line" | grep -Fq "iw8_abi=<unset>|" || fail "MW2019-specific SIL_IW8_CA_ABI leaked to MWII: $mwii_line"
echo "$mwii_line" | grep -Fq "teb16k=1|" || fail "MWII missing default SIL_TEB_16K=1: $mwii_line"
echo "$mwii_line" | grep -Fq "oodle=1|" || fail "MWII missing default SIL_OODLE_JIT=1: $mwii_line"
echo "$mwii_line" | grep -Fq "cache=io.siliconium.mwii.crossarch.mtl1.bc1.nan11.sbm100${host_snm_tag}.coh100.rgb1.rtz1.ffn1.ovMWIInativeopt_${mwii_ov_hash}.g40b4.os26C62|" || \
  fail "MWII default cache suffix wrong (expected .nan11.sbm100${host_snm_tag}.coh100.rgb1.rtz1.ffn1.ovMWIInativeopt_${mwii_ov_hash}.g40b4.os26C62): $mwii_line"
[ ! -d "$fake_mwii_cache/io.siliconium.mwii.crossarch.mtl1.bc1.nan11.g40b4.os25A1" ] || fail "MWII stale older-OS Metal cache not pruned"
[ ! -d "$fake_mwii_cache/io.siliconium.mwii.crossarch.mtl1.bc1.nan00.g30b1.os26C62" ] || fail "MWII stale older-GPTK Metal cache not pruned"
[ -d "$fake_mwii_cache/io.siliconium.mwii.crossarch.mtl1.bc1.nan11.g40b4.os26C62" ] || fail "MWII same-OS/GPTK sibling cache wrongly pruned"
grep -Fq '"RelayInclude"=-' "$SIL_HOME/prefix-mwii-crossarch/drive_c/last-reg.snap" || \
  fail "MWII CrossArch registry missing explicit RelayInclude=- deletion for existing user.reg cleanup"
if grep -Fq '"RelayInclude"="user32.GetSystemMetrics"' "$SIL_HOME/prefix-mwii-crossarch/drive_c/last-reg.snap"; then
  fail "MWII CrossArch registry must NEVER set RelayInclude=user32.GetSystemMetrics (poisons Arxan ~PEB)"
fi
grep -Fq '@="libcrossarchitecture.dll"' "$SIL_HOME/prefix-mwii-crossarch/drive_c/last-reg.snap" || \
  fail "MWII CrossArch registry missing Wow64 libcrossarchitecture.dll"
grep -Fq '[-HKEY_CURRENT_USER\Software\Valve\Steam\ActiveProcess]' "$SIL_HOME/prefix-mwii-crossarch/drive_c/last-reg.snap" || \
  fail "MWII CrossArch registry missing ActiveProcess cleanup rule"
if grep -Fq 'SteamClientDll64' "$SIL_HOME/prefix-mwii-crossarch/drive_c/last-reg.snap"; then
  fail "MWII must not point ActiveProcess SteamClientDll64 at official Valve steamclient64.dll!"
fi
mwii_sc_line=$(grep 'args=sc query atvi-randgrid_mwii_test' "$events" | head -n 1 || true)
echo "$mwii_sc_line" | grep -Fq "drv_host=1|" || fail "MWII CrossArch sc service start missing SIL_CROSSARCH_DRV_HOST=1: $mwii_sc_line"
echo "$mwii_sc_line" | grep -Fq "libbo6-crossarch-arm64.dylib" || fail "MWII CrossArch sc service start missing libbo6-crossarch-arm64.dylib: $mwii_sc_line"
mwii_def_vram=$(echo "$mwii_line" | sed -nE 's/.*\|vram=([0-9]+)\|fake_vram=([0-9]+)\|.*/\1:\2/p')
[ -n "$mwii_def_vram" ] && [ "${mwii_def_vram%%:*}" = "${mwii_def_vram##*:}" ] || \
  fail "MWII default METAL4_OPT=1 SIL_VRAM_BUDGET_MB / DX12_FAKE_VRAM_MB missing or mismatched: $mwii_line"

# Dual Documents folders (standalone July 2025 Call of Duty MWII + legacy Call of Duty) & Launch-1 preseed
mwii_players_sa="$SIL_HOME/prefix-mwii-crossarch/drive_c/users/player/Documents/Call of Duty MWII/players"
mwii_players_hq="$SIL_HOME/prefix-mwii-crossarch/drive_c/users/player/Documents/Call of Duty/players"
[ -d "$mwii_players_sa" ] && [ -d "$mwii_players_hq" ] || fail "MWII did not create both Call of Duty MWII and Call of Duty players dirs"
[ -d "$SIL_HOME/prefix-mwii-crossarch/drive_c/users/player/AppData/Local/Activision/Call of Duty MWII/players" ] || \
  fail "MWII missing AppData/Local/Activision/Call of Duty MWII/players"
[ -d "$SIL_HOME/prefix-mwii-crossarch/drive_c/users/player/AppData/Local/Activision/Call of Duty/players" ] || \
  fail "MWII missing AppData/Local/Activision/Call of Duty/players"
for pdir in "$mwii_players_sa" "$mwii_players_hq"; do
  [ -f "$pdir/options.3.cod22.cst" ] || fail "MWII Launch-1 preseed missing options.3.cod22.cst in $pdir"
  grep -Fq 'Monitor:0.0 = "XB273K V6"' "$pdir/options.3.cod22.cst" || fail "MWII preseed missed Monitor sync in $pdir"
  grep -Fq 'VideoMemoryScale:0.0 = "' "$pdir/options.3.cod22.cst" || fail "MWII preseed missed VideoMemoryScale:0.0 in $pdir"
  grep -Fq 'RendererWorkerCount:0.0 = "' "$pdir/options.3.cod22.cst" || fail "MWII preseed missed RendererWorkerCount:0.0 in $pdir"
  grep -Fq 'AsyncCompute:0.0 = "false"' "$pdir/options.3.cod22.cst" || fail "MWII preseed missed AsyncCompute:0.0=false in $pdir"
  grep -Fq 'MaxFpsOutOfFocus:0.0 = "60"' "$pdir/options.3.cod22.cst" || fail "MWII preseed missed MaxFpsOutOfFocus:0.0=60 in $pdir"
  grep -Fq 'VSync:0.0 = "0"' "$pdir/options.3.cod22.cst" || fail "MWII preseed missed VSync:0.0=0 in $pdir"
  grep -Fq 'VSyncInMenu:0.0 = "false"' "$pdir/options.3.cod22.cst" || fail "MWII preseed missed VSyncInMenu:0.0=false in $pdir"
  grep -Fq 'WorldStreamingQuality:0.0 = "Low"' "$pdir/options.3.cod22.cst" || fail "MWII preseed missed WorldStreamingQuality:0.0=Low in $pdir"
  grep -Fq 'AATechniquePreferred:0.0 = "DLSS"' "$pdir/options.3.cod22.cst" || fail "MWII preseed missed AATechniquePreferred:0.0=DLSS in $pdir"
  grep -Fq 'DLSSSharpness:0.0 = "0.000000"' "$pdir/options.3.cod22.cst" || fail "MWII preseed missed DLSSSharpness:0.0=0.000000 in $pdir"
  grep -Fq 'NvidiaReflex:0.0 = "Enabled + boost"' "$pdir/options.3.cod22.cst" || fail "MWII preseed missed NvidiaReflex in $pdir"
  grep -Fq 'ShaderQuality:0.0 = "Low"' "$pdir/options.3.cod22.cst" || fail "MWII preseed missed ShaderQuality=Low in $pdir"
  grep -Fq 'SSRMode:0.0 = "Off"' "$pdir/options.3.cod22.cst" || fail "MWII preseed missed SSRMode=Off in $pdir"
  grep -Fq 'WaterCausticsMode:0.0 = "Off"' "$pdir/options.3.cod22.cst" || fail "MWII preseed missed WaterCausticsMode=Off in $pdir"
  grep -Fq 'WeatherGridVolumesQuality:0.0 = "Off"' "$pdir/options.3.cod22.cst" || fail "MWII preseed missed WeatherGridVolumesQuality=Off in $pdir"
  grep -Fq 'ScreenSpaceShadowQuality:0.0 = "Off"' "$pdir/options.3.cod22.cst" || fail "MWII preseed missed ScreenSpaceShadowQuality=Off in $pdir"
  grep -Fq 'DepthOfField:0.0 = "false"' "$pdir/options.3.cod22.cst" || fail "MWII preseed missed DepthOfField=false in $pdir"
  if grep -Eq '^(VideoMemoryScale:1\.0|RendererWorkerCount:1\.0|VSync:0\.1|VSyncInMenu:1\.1|AATechniquePreferred:0\.2|DLSSSharpness:2\.0|VirtualTexturingMemoryMode:0\.1)' "$pdir/options.3.cod22.cst"; then
    fail "MWII preseed emitted wrong non-:0.0 version tags in $pdir"
  fi
  if grep -q 'DLSSFrameGeneration:' "$pdir/options.3.cod22.cst"; then
    fail "MWII preseed should not emit DLSSFrameGeneration (no Streamline sl.*.dll): $pdir"
  fi
  [ ! -f "$pdir/.sil-mwii-tune-v6" ] || fail "MWII Launch-1 preseed prematurely wrote .sil-mwii-tune-v6 before Version: expansion"
done

# Verify MWII_CROSSARCH_NOP=0 opt-out restores standalone Reflex dylib cleanly AND Launch-2 before
# sp22 expands options.3.cod22.cst (no Version: line yet) still withholds .sil-mwii-tune-v6 stamp
: > "$events"
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_SC_POLL_DELAY=0.01 \
  MWII_CROSSARCH_NOP=0 /bin/bash "$kit/launch.sh" own mwii-play > "$tmp/mwii_nonop.out" 2>&1 || {
    cat "$tmp/mwii_nonop.out"; fail "MWII_CROSSARCH_NOP=0 launch failed"
  }
[ ! -f "$mwii_players_sa/.sil-mwii-tune-v6" ] || \
  fail "MWII wrote .sil-mwii-tune-v6 prematurely on unexpanded preseed without Version: line!"
mwii_nonop_line=$(grep 'args=C:\\mwii\\sp22\\sp22-cod\.exe' "$events" | tail -n 1 || true)
echo "$mwii_nonop_line" | grep -Fq "libdx12-reflex-sleep-arm64.dylib" || fail "MWII_CROSSARCH_NOP=0 missing standalone Reflex: $mwii_nonop_line"
echo "$mwii_nonop_line" | grep -Fq "reflex_exe=sp22-cod.exe,cod22-cod.exe,cod.exe|" || fail "MWII_CROSSARCH_NOP=0 wrong SIL_REFLEX_EXE: $mwii_nonop_line"
if echo "$mwii_nonop_line" | grep -q 'libbo6-crossarch-arm64\.dylib'; then
  fail "MWII_CROSSARCH_NOP=0 still loaded libbo6-crossarch-arm64: $mwii_nonop_line"
fi

# Missing MP exe rejection via launch.sh own mwii-mp
if OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" /bin/bash "$kit/launch.sh" own mwii-mp > "$tmp/mwii_nomp.out" 2>&1; then
  fail "MWII own mwii-mp should fail when cod22-cod.exe is absent"
fi
grep -Fq "Multiplayer / Spec Ops (cod22-cod.exe) was not found" "$tmp/mwii_nomp.out" || \
  fail "wrong error for missing MWII MP exe:\n$(cat "$tmp/mwii_nomp.out")"

# 3a. MWII .sil-mwii-tune-v6 water/SSR/weather/DoF + safety-guard config tuner across BOTH
#     Call of Duty MWII (options.3.cod22.cst) and Call of Duty (options.4.cod22.cst), stale
#     :1.0/:0.1/:1.1/:0.2/:2.0 deduplication, firstboot backup, v5->v6 non-destructive migration,
#     hw_sig migration & ~crash cleanup in both dirs
mwii_cfg="$mwii_players_sa/options.3.cod22.cst"
mwii_cfg4="$mwii_players_hq/options.4.cod22.cst"
rm -f "$mwii_players_hq/options.3.cod22.cst" \
      "$mwii_players_sa/.sil-mwii-tune-v4" "$mwii_players_sa/.sil-mwii-tune-v5" "$mwii_players_sa/.sil-mwii-tune-v6" "$mwii_players_sa/.sil-mwii-preseeded" "$mwii_players_sa/.sil-mwii-firstboot.bak" \
      "$mwii_players_hq/.sil-mwii-tune-v4" "$mwii_players_hq/.sil-mwii-tune-v5" "$mwii_players_hq/.sil-mwii-tune-v6" "$mwii_players_hq/.sil-mwii-preseeded" "$mwii_players_hq/.sil-mwii-firstboot.bak"
printf 'stale-v4\n' > "$mwii_players_sa/.sil-mwii-tune-v4"
cat > "$mwii_cfg" <<'MWIICFG'
0

// system settings version.
Version:0.0 = "1"

AsyncCompute:0.0 = "true"
DepthOfField:0.0 = "true"
DisplayMode:0.0 = "Fullscreen" // one of [Windowed, Fullscreen, Fullscreen borderless window]
PreferredDisplayMode:0.0 = "Fullscreen" // one of [Fullscreen, Fullscreen borderless window]
Monitor:0.0 = "Built-in Retina Display"
RendererWorkerCount:0.0 = "7" // -1 to 16
VSync:0.0 = "1" // 0 to 4
VSyncInMenu:0.0 = "true"
NvidiaReflex:0.0 = "Disabled" // one of [Disabled, Enabled, Enabled + boost]
AATechniquePreferred:0.0 = "Filmic SMAA T2x" // one of [SMAA T2x, Filmic SMAA T2x, DLSS, DLAA, XeSS]
DLSSPerfMode:0.0 = "Maximum Quality" // one of [Ultra Performance, Maximum Performance, Balanced, Maximum Quality]
DLSSSharpness:0.0 = "0.650000" // -1.000000 to 1.000000
ResolutionMultiplier:0.0 = "59" // 0 to 200
VideoMemoryScale:0.0 = "0.850000" // 0.000000 to 2.000000
SSRMode:0.0 = "Deferred HQ" // one of [Off, Deferred LQ, Deferred HQ]
ScreenSpaceShadowQuality:0.0 = "High" // one of [Off, Low, High]
ShaderQuality:0.0 = "Default" // one of [Default, Medium, Low]
Tessellation:0.0 = "2_All" // one of [0_Off, 1_Near, 2_All]
SubdivisionLevel:0.0 = "4" // 0 to 8
DxrMode:0.0 = "On" // one of [Off, On]
VRS:0.0 = "true"
WaterCausticsMode:0.0 = "High Quality" // one of [Off, Low Quality, High Quality]
WeatherGridVolumesQuality:0.0 = "Ultra" // one of [Ultra, High, Medium, Low, Off]
WindowsSonicEnable:0.0 = "true"
GPUUploadHeaps:0.0 = "true"
VirtualTexturingLargeMemory:0.0 = "true"
WorldStreamingQuality:0.0 = "High" // one of [Low, High]
ReflectionProbeHalfResolution:0.0 = "false"
SpotShadowCacheSize:0.0 = "3" // 0 to 3
StaticSunshadowClipmapResolution:0.0 = "1024" // 0 to 2147483647
CorpseLimit:0.0 = "28" // 0 to 28
DisableHWChangeDetection:0.0 = "false"
ConfigCloudStorageEnabled:1.0 = "true"
HDR:0.0 = "Automatic" // one of [Off, On, Automatic]
SkipIntro:0.0 = "false"
SkipSeasonIntroVideo:0.0 = "false"
CapFps:0.0 = "false"
MaxFpsInMenu:1.0 = "120" // 30 to 300
MaxFpsOutOfFocus:0.0 = "5" // 5 to 300
SustainabilityMenuSceneResolution:0.0 = "min" // one of [off, min, full]

VideoMemoryScale:1.0 = "0.480000"

RendererWorkerCount:1.0 = "5"

VSync:0.1 = "0"

VSyncInMenu:1.1 = "false"

AATechniquePreferred:0.2 = ""

DLSSSharpness:2.0 = "0.000000"

VirtualTexturingMemoryMode:0.1 = "Small"
MWIICFG
cp "$mwii_cfg" "$mwii_cfg4"

# Full opt-out MWII_PERF_TUNE=0 + MWII_SAFETY_GUARDS=0 leaves config untouched
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_SC_POLL_DELAY=0.01 \
  MWII_PERF_TUNE=0 MWII_SAFETY_GUARDS=0 /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_notune_all.out" 2>&1 || {
    cat "$tmp/mwii_notune_all.out"; fail "MWII_PERF_TUNE=0 MWII_SAFETY_GUARDS=0 launch failed"
  }
grep -Fq 'DisplayMode:0.0 = "Fullscreen"' "$mwii_cfg" || fail "MWII_PERF_TUNE=0 SAFETY_GUARDS=0 mutated DisplayMode"
grep -Fq 'GPUUploadHeaps:0.0 = "true"' "$mwii_cfg" || fail "MWII_PERF_TUNE=0 SAFETY_GUARDS=0 mutated GPUUploadHeaps"
grep -Fq 'AsyncCompute:0.0 = "true"' "$mwii_cfg" || fail "MWII_PERF_TUNE=0 SAFETY_GUARDS=0 mutated AsyncCompute"
grep -Fq 'SSRMode:0.0 = "Deferred HQ"' "$mwii_cfg" || fail "MWII_PERF_TUNE=0 SAFETY_GUARDS=0 mutated SSRMode"
[ ! -f "$mwii_players_sa/.sil-mwii-tune-v6" ] || fail "MWII_PERF_TUNE=0 created tune stamp"

# MWII_PERF_TUNE=0 (default MWII_SAFETY_GUARDS=1) preserves user DisplayMode/ResolutionMultiplier/SSRMode/DoF while enforcing safety guards
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_SC_POLL_DELAY=0.01 \
  MWII_PERF_TUNE=0 /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_notune.out" 2>&1 || {
    cat "$tmp/mwii_notune.out"; fail "MWII_PERF_TUNE=0 launch failed"
  }
grep -Fq 'DisplayMode:0.0 = "Fullscreen"' "$mwii_cfg" || fail "MWII_PERF_TUNE=0 mutated DisplayMode"
grep -Fq 'ResolutionMultiplier:0.0 = "59"' "$mwii_cfg" || fail "MWII_PERF_TUNE=0 mutated ResolutionMultiplier"
grep -Fq 'SSRMode:0.0 = "Deferred HQ"' "$mwii_cfg" || fail "MWII_PERF_TUNE=0 mutated SSRMode"
grep -Fq 'DepthOfField:0.0 = "true"' "$mwii_cfg" || fail "MWII_PERF_TUNE=0 mutated DepthOfField"
grep -Fq 'AsyncCompute:0.0 = "false"' "$mwii_cfg" || fail "MWII safety guard missed AsyncCompute=false"
grep -Fq 'MaxFpsOutOfFocus:0.0 = "60"' "$mwii_cfg" || fail "MWII safety guard did not rescue MaxFpsOutOfFocus=5 to 60"
grep -Fq 'ShaderQuality:0.0 = "Low"' "$mwii_cfg" || fail "MWII safety guard missed ShaderQuality=Low"
grep -Fq 'Tessellation:0.0 = "0_Off"' "$mwii_cfg" || fail "MWII safety guard missed Tessellation=0_Off"
grep -Fq 'SubdivisionLevel:0.0 = "0"' "$mwii_cfg" || fail "MWII safety guard missed SubdivisionLevel=0"
grep -Fq 'DxrMode:0.0 = "Off"' "$mwii_cfg" || fail "MWII safety guard missed DxrMode=Off"
grep -Fq 'VRS:0.0 = "false"' "$mwii_cfg" || fail "MWII safety guard missed VRS=false"
grep -Fq 'HDR:0.0 = "Off"' "$mwii_cfg" || fail "MWII safety guard missed HDR=Off"
grep -Fq 'GPUUploadHeaps:0.0 = "false"' "$mwii_cfg" || fail "MWII safety guard missed GPUUploadHeaps=false"
grep -Fq 'WindowsSonicEnable:0.0 = "false"' "$mwii_cfg" || fail "MWII safety guard missed WindowsSonicEnable=false"
[ ! -f "$mwii_players_sa/.sil-mwii-tune-v6" ] || fail "MWII_PERF_TUNE=0 created tune stamp"

# Default MWII_PERF_TUNE=1 snapshots .sil-mwii-firstboot.bak, strips stale duplicate non-:0.0 keys,
# and tunes BOTH Call of Duty MWII/options.3 & Call of Duty/options.4
mkdir -p "$SIL_HOME/prefix-mwii-crossarch/drive_c/users/player/Documents/Call of Duty MWII/report" \
         "$SIL_HOME/prefix-mwii-crossarch/drive_c/users/player/Documents/Call of Duty/report"
printf 'crash' > "$SIL_HOME/prefix-mwii-crossarch/drive_c/users/player/Documents/Call of Duty MWII/report/~crash"
printf 'crash' > "$SIL_HOME/prefix-mwii-crossarch/drive_c/users/player/Documents/Call of Duty/report/~crash"
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_SC_POLL_DELAY=0.01 \
  MWII_RENDERER_WORKERS=4 /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_tune.out" 2>&1 || {
    cat "$tmp/mwii_tune.out"; fail "MWII perf-tune launch failed"
  }
[ ! -e "$SIL_HOME/prefix-mwii-crossarch/drive_c/users/player/Documents/Call of Duty MWII/report/~crash" ] || \
  fail "MWII ~crash not cleaned under Call of Duty MWII/report"
[ ! -e "$SIL_HOME/prefix-mwii-crossarch/drive_c/users/player/Documents/Call of Duty/report/~crash" ] || \
  fail "MWII ~crash not cleaned under Call of Duty/report"
[ ! -e "$mwii_players_sa/.sil-mwii-tune-v4" ] || fail "MWII tuner did not remove superseded .sil-mwii-tune-v4 stamp"
for cfile in "$mwii_cfg" "$mwii_cfg4"; do
  pdir="${cfile%/*}"
  [ -f "$pdir/.sil-mwii-firstboot.bak" ] || fail "MWII tuner missing .sil-mwii-firstboot.bak in $pdir"
  [ -f "$pdir/.sil-mwii-tune-v6" ] || fail "MWII tuner missing .sil-mwii-tune-v6 stamp in $pdir"
  grep -Fq 'Monitor:0.0 = "XB273K V6"' "$cfile" || fail "MWII Monitor not synced in $cfile"
  grep -Fq 'AsyncCompute:0.0 = "false"' "$cfile" || fail "MWII tune missed AsyncCompute:0.0=false in $cfile"
  grep -Fq 'DisplayMode:0.0 = "Fullscreen borderless window"' "$cfile" || fail "MWII tune missed DisplayMode in $cfile"
  grep -Fq 'RendererWorkerCount:0.0 = "4"' "$cfile" || fail "MWII_RENDERER_WORKERS=4 missed on RendererWorkerCount:0.0 in $cfile"
  grep -Fq 'AATechniquePreferred:0.0 = "DLSS"' "$cfile" || fail "MWII tune missed AATechniquePreferred:0.0=DLSS in $cfile"
  grep -Fq 'DLSSSharpness:0.0 = "0.000000"' "$cfile" || fail "MWII tune missed DLSSSharpness:0.0=0.000000 in $cfile"
  grep -Fq 'NvidiaReflex:0.0 = "Enabled + boost"' "$cfile" || fail "MWII tune missed NvidiaReflex in $cfile"
  grep -Fq 'VSync:0.0 = "0"' "$cfile" || fail "MWII tune missed VSync:0.0=0 in $cfile"
  grep -Fq 'VSyncInMenu:0.0 = "false"' "$cfile" || fail "MWII tune missed VSyncInMenu:0.0=false in $cfile"
  grep -Fq 'WorldStreamingQuality:0.0 = "Low"' "$cfile" || fail "MWII tune missed WorldStreamingQuality:0.0=Low in $cfile"
  grep -Fq 'ConfigCloudStorageEnabled:1.0 = "false"' "$cfile" || fail "MWII tune missed ConfigCloudStorageEnabled=false in $cfile"
  grep -Fq 'SkipSeasonIntroVideo:0.0 = "true"' "$cfile" || fail "MWII tune missed SkipSeasonIntroVideo=true in $cfile"
  grep -Fq 'CapFps:0.0 = "true"' "$cfile" || fail "MWII tune missed CapFps=true in $cfile"
  grep -Fq 'MaxFpsInMenu:1.0 = "60"' "$cfile" || fail "MWII tune missed MaxFpsInMenu=60 in $cfile"
  grep -Fq 'MaxFpsOutOfFocus:0.0 = "60"' "$cfile" || fail "MWII tune missed MaxFpsOutOfFocus=60 in $cfile"
  grep -Fq 'SustainabilityMenuSceneResolution:0.0 = "full"' "$cfile" || fail "MWII tune missed SustainabilityMenuSceneResolution=full in $cfile"
  grep -Fq 'SSRMode:0.0 = "Off" // one of [Off, Deferred LQ, Deferred HQ]' "$cfile" || fail "MWII tune missed SSRMode=Off in $cfile"
  grep -Fq 'WaterCausticsMode:0.0 = "Off" // one of [Off, Low Quality, High Quality]' "$cfile" || fail "MWII tune missed WaterCausticsMode=Off in $cfile"
  grep -Fq 'WeatherGridVolumesQuality:0.0 = "Off" // one of [Ultra, High, Medium, Low, Off]' "$cfile" || fail "MWII tune missed WeatherGridVolumesQuality=Off in $cfile"
  grep -Fq 'ScreenSpaceShadowQuality:0.0 = "Off" // one of [Off, Low, High]' "$cfile" || fail "MWII tune missed ScreenSpaceShadowQuality=Off in $cfile"
  grep -Fq 'DepthOfField:0.0 = "false"' "$cfile" || fail "MWII tune missed DepthOfField=false in $cfile"
  grep -Fq 'GPUUploadHeaps:0.0 = "false"' "$cfile" || fail "MWII tune missed GPUUploadHeaps=false in $cfile"
  grep -Fq 'DisableHWChangeDetection:0.0 = "true"' "$cfile" || fail "MWII tune missed DisableHWChangeDetection=true in $cfile"
  grep -Fq 'HDR:0.0 = "Off"' "$cfile" || fail "MWII tune missed HDR=Off in $cfile"
  grep -Fq 'SkipIntro:0.0 = "true"' "$cfile" || fail "MWII tune missed SkipIntro=true in $cfile"
  if [ "$(($(sysctl -n hw.memsize 2>/dev/null || echo 17179869184) / 1073741824))" -le 16 ]; then
    grep -Fq 'VideoMemoryScale:0.0 = "0.650000"' "$cfile" || fail "MWII 16 GB tune missed VideoMemoryScale:0.0=0.650000 in $cfile"
    grep -Fq 'SpotShadowCacheSize:0.0 = "1"' "$cfile" || fail "MWII 16 GB tune missed SpotShadowCacheSize:0.0=1 in $cfile"
  fi
  if grep -Eq '^(VideoMemoryScale:1\.0|RendererWorkerCount:1\.0|VSync:0\.1|VSyncInMenu:1\.1|AATechniquePreferred:0\.2|DLSSSharpness:2\.0|VirtualTexturingMemoryMode:0\.1)' "$cfile"; then
    fail "MWII tune failed to strip stale duplicate non-:0.0 lines in $cfile"
  fi
done
# User edits (including SSRMode & DepthOfField) preserved while hw_sig matches, yet safety guard still re-clamps unsafe Tessellation
sed -i '' 's/ResolutionMultiplier:0.0 = "100"/ResolutionMultiplier:0.0 = "88"/; s/SSRMode:0.0 = "Off"/SSRMode:0.0 = "Deferred LQ"/; s/DepthOfField:0.0 = "false"/DepthOfField:0.0 = "true"/; s/Tessellation:0.0 = "0_Off"/Tessellation:0.0 = "2_All"/' "$mwii_cfg"
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_SC_POLL_DELAY=0.01 \
  MWII_RENDERER_WORKERS=4 /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_idem.out" 2>&1 || {
    cat "$tmp/mwii_idem.out"; fail "MWII idempotency launch failed"
  }
grep -Fq 'ResolutionMultiplier:0.0 = "88"' "$mwii_cfg" || fail "MWII tune overwrote subsequent user ResolutionMultiplier edit!"
grep -Fq 'SSRMode:0.0 = "Deferred LQ"' "$mwii_cfg" || fail "MWII tune clobbered subsequent user SSRMode edit!"
grep -Fq 'DepthOfField:0.0 = "true"' "$mwii_cfg" || fail "MWII tune clobbered subsequent user DepthOfField edit!"
grep -Fq 'Tessellation:0.0 = "0_Off"' "$mwii_cfg" || fail "MWII safety guard did not re-clamp Tessellation!"
# Non-destructive .sil-mwii-tune-v5 -> .sil-mwii-tune-v6 upgrade protects water/SSR/weather/DoF ONCE without clobbering existing user edits
sed 's/^v8:/v7:/' "$mwii_players_sa/.sil-mwii-tune-v6" > "$mwii_players_sa/.sil-mwii-tune-v5"
rm -f "$mwii_players_sa/.sil-mwii-tune-v6"
sed -i '' 's/ResolutionMultiplier:0.0 = "88"/ResolutionMultiplier:0.0 = "77"/; s/WaterCausticsMode:0.0 = "Off"/WaterCausticsMode:0.0 = "High Quality"/; s/WeatherGridVolumesQuality:0.0 = "Off"/WeatherGridVolumesQuality:0.0 = "Ultra"/; s/ScreenSpaceShadowQuality:0.0 = "Off"/ScreenSpaceShadowQuality:0.0 = "High"/' "$mwii_cfg"
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_SC_POLL_DELAY=0.01 \
  MWII_RENDERER_WORKERS=4 /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_v5_v6.out" 2>&1 || {
    cat "$tmp/mwii_v5_v6.out"; fail "MWII v5->v6 migration launch failed"
  }
[ ! -e "$mwii_players_sa/.sil-mwii-tune-v5" ] || fail "MWII v5->v6 migration did not remove .sil-mwii-tune-v5"
[ -f "$mwii_players_sa/.sil-mwii-tune-v6" ] || fail "MWII v5->v6 migration did not write .sil-mwii-tune-v6"
grep -Fq 'ResolutionMultiplier:0.0 = "77"' "$mwii_cfg" || fail "MWII v5->v6 migration clobbered existing user ResolutionMultiplier!"
grep -Fq 'SSRMode:0.0 = "Off"' "$mwii_cfg" || fail "MWII v5->v6 migration missed SSRMode=Off!"
grep -Fq 'WaterCausticsMode:0.0 = "Off"' "$mwii_cfg" || fail "MWII v5->v6 migration missed WaterCausticsMode=Off!"
grep -Fq 'WeatherGridVolumesQuality:0.0 = "Off"' "$mwii_cfg" || fail "MWII v5->v6 migration missed WeatherGridVolumesQuality=Off!"
grep -Fq 'ScreenSpaceShadowQuality:0.0 = "Off"' "$mwii_cfg" || fail "MWII v5->v6 migration missed ScreenSpaceShadowQuality=Off!"
grep -Fq 'DepthOfField:0.0 = "false"' "$mwii_cfg" || fail "MWII v5->v6 migration missed DepthOfField=false!"
# hw_sig change re-tunes RendererWorkerCount
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_SC_POLL_DELAY=0.01 \
  MWII_RENDERER_WORKERS=5 /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_hwsig.out" 2>&1 || {
    cat "$tmp/mwii_hwsig.out"; fail "MWII hw_sig migration launch failed"
  }
grep -Fq 'RendererWorkerCount:0.0 = "5"' "$mwii_cfg" || fail "MWII hw_sig change did not update RendererWorkerCount:0.0 to 5!"

# Verify M1 (chip_gen=1) vs M5 (chip_gen=5) full-stage NaN Guard + RTZ + RGB32 defaults & explicit opt-in/opt-out on MWII
: > "$events"
PATH="$mock_m1:$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_OS_BUILD="26C62" MWII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_m1.out" 2>&1 || {
    cat "$tmp/mwii_m1.out"; fail "MWII mocked M1 launch failed"
  }
mwii_m1_line=$(grep 'args=C:\\mwii\\sp22\\sp22-cod\.exe' "$events" | tail -n 1 || true)
echo "$mwii_m1_line" | grep -Fq "nan=1,1|" || fail "MWII M1 must default nan=1,1: $mwii_m1_line"
echo "$mwii_m1_line" | grep -Fq "snm=<unset>|" || fail "MWII M1 must leave SIL_SAMPLE_NAN_STAGE_MASK unset (full-stage Apple guard): $mwii_m1_line"
echo "$mwii_m1_line" | grep -Fq "rgb32=1|rtz=1|" || fail "MWII M1 must default rgb32=1 rtz=1: $mwii_m1_line"
echo "$mwii_m1_line" | grep -Fq "cache=io.siliconium.mwii.crossarch.mtl1.bc1.nan11.sbm100.coh100.rgb1.rtz1.ffn1.ovMWIInativeopt_${mwii_ov_hash}.g40b4.os26C62|" || \
  fail "MWII M1 cache suffix wrong: $mwii_m1_line"

: > "$events"
PATH="$mock_m1:$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_OS_BUILD="26C62" MWII_SC_POLL_DELAY=0.01 \
  MWII_SAMPLE_NAN_STAGE_MASK=0x100 /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_m1_snm.out" 2>&1 || {
    cat "$tmp/mwii_m1_snm.out"; fail "MWII mocked M1 opt-in snm launch failed"
  }
mwii_m1_snm_line=$(grep 'args=C:\\mwii\\sp22\\sp22-cod\.exe' "$events" | tail -n 1 || true)
echo "$mwii_m1_snm_line" | grep -Fq "snm=0x100|" || fail "MWII explicit MWII_SAMPLE_NAN_STAGE_MASK=0x100 failed: $mwii_m1_snm_line"
echo "$mwii_m1_snm_line" | grep -Fq "cache=io.siliconium.mwii.crossarch.mtl1.bc1.nan11.sbm100.snm100.coh100.rgb1.rtz1.ffn1.ovMWIInativeopt_${mwii_ov_hash}.g40b4.os26C62|" || \
  fail "MWII opt-in snm=0x100 cache suffix wrong: $mwii_m1_snm_line"

: > "$events"
PATH="$mock_m5:$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_OS_BUILD="26C62" MWII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_m5.out" 2>&1 || {
    cat "$tmp/mwii_m5.out"; fail "MWII mocked M5 launch failed"
  }
mwii_m5_line=$(grep 'args=C:\\mwii\\sp22\\sp22-cod\.exe' "$events" | tail -n 1 || true)
echo "$mwii_m5_line" | grep -Fq "nan=1,1|" || fail "MWII M5 must default nan=1,1: $mwii_m5_line"
echo "$mwii_m5_line" | grep -Fq "snm=<unset>|" || fail "MWII M5 must leave SIL_SAMPLE_NAN_STAGE_MASK unset: $mwii_m5_line"
echo "$mwii_m5_line" | grep -Fq "rgb32=1|rtz=1|" || fail "MWII M5 must default rgb32=1 rtz=1: $mwii_m5_line"
echo "$mwii_m5_line" | grep -Fq "cache=io.siliconium.mwii.crossarch.mtl1.bc1.nan11.sbm100.coh100.rgb1.rtz1.ffn1.ovMWIInativeopt_${mwii_ov_hash}.g40b4.os26C62|" || \
  fail "MWII M5 cache suffix wrong (must omit .snm): $mwii_m5_line"

: > "$events"
PATH="$mock_m1:$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_OS_BUILD="26C62" MWII_SC_POLL_DELAY=0.01 \
  MWII_D3DM_FORCE_RTZ_TEXWRITE=0 MWII_D3DM_RGB32_TYPED_BUFFERS=0 MWII_SAMPLE_NAN_STAGE_MASK=off SIL_SAMPLE_NAN_STAGE_MASK=0x100 \
  /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_optout.out" 2>&1 || {
    cat "$tmp/mwii_optout.out"; fail "MWII RTZ/RGB32/SNM opt-out launch failed"
  }
mwii_optout_line=$(grep 'args=C:\\mwii\\sp22\\sp22-cod\.exe' "$events" | tail -n 1 || true)
echo "$mwii_optout_line" | grep -Fq "snm=<unset>|" || fail "MWII_SAMPLE_NAN_STAGE_MASK=off did not unset snm: $mwii_optout_line"
echo "$mwii_optout_line" | grep -Fq "rgb32=0|rtz=0|" || fail "MWII RTZ/RGB32 opt-out failed: $mwii_optout_line"
echo "$mwii_optout_line" | grep -Fq "cache=io.siliconium.mwii.crossarch.mtl1.bc1.nan11.sbm100.coh100.rgb0.rtz0.ffn1.ovMWIInativeopt_${mwii_ov_hash}.g40b4.os26C62|" || \
  fail "MWII RTZ/RGB32/SNM opt-out cache suffix wrong: $mwii_optout_line"

: > "$events"
PATH="$mock_m1:$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_OS_BUILD="26C62" MWII_SC_POLL_DELAY=0.01 \
  D3DM_FORCE_RTZ_TEXWRITE=0 MWII_D3DM_SAMPLE_NAN_TO_ZERO=0 \
  /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_glob_rtz.out" 2>&1 || {
    cat "$tmp/mwii_glob_rtz.out"; fail "MWII global D3DM_FORCE_RTZ_TEXWRITE=0 launch failed"
  }
mwii_glob_line=$(grep 'args=C:\\mwii\\sp22\\sp22-cod\.exe' "$events" | tail -n 1 || true)
echo "$mwii_glob_line" | grep -Fq "nan=0,1|" || fail "MWII_D3DM_SAMPLE_NAN_TO_ZERO=0 did not set nan=0,1: $mwii_glob_line"
echo "$mwii_glob_line" | grep -Fq "snm=<unset>|" || fail "MWII_D3DM_SAMPLE_NAN_TO_ZERO=0 must unset auto snm: $mwii_glob_line"
echo "$mwii_glob_line" | grep -Fq "rgb32=1|rtz=0|" || fail "Global D3DM_FORCE_RTZ_TEXWRITE=0 opt-out failed on MWII: $mwii_glob_line"
echo "$mwii_glob_line" | grep -Fq ".nan01.sbm100.coh100.rgb1.rtz0.ffn1.ovMWIInativeopt_${mwii_ov_hash}.g40b4.os26C62|" || \
  fail "MWII global RTZ=0 / nan01 cache suffix wrong: $mwii_glob_line"

# Verify custom MWII_BC_STAGE_MASK=0x40 isolates cache suffix AND MWII_METAL4_OPT=0 opt-out falls closed to gotg.exe + nan=1,1 + rgb1 + rtz1
: > "$events"
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_OS_BUILD="26C62" MWII_SC_POLL_DELAY=0.01 \
  MWII_BC_STAGE_MASK=0x40 /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_sbm.out" 2>&1 || {
    cat "$tmp/mwii_sbm.out"; fail "MWII custom stage mask launch failed"
  }
mwii_sbm_line=$(grep 'args=C:\\mwii\\sp22\\sp22-cod\.exe' "$events" | tail -n 1 || true)
echo "$mwii_sbm_line" | grep -Fq ".sbm40${host_snm_tag}.coh100.rgb1.rtz1.ffn1.ovMWIInativeopt_${mwii_ov_hash}.g40b4.os26C62|" || \
  fail "MWII_BC_STAGE_MASK=0x40 did not isolate cache suffix (.sbm40): $mwii_sbm_line"
: > "$events"
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_OS_BUILD="26C62" MWII_SC_POLL_DELAY=0.01 \
  MWII_METAL4_OPT=0 /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_nom4.out" 2>&1 || {
    cat "$tmp/mwii_nom4.out"; fail "MWII_METAL4_OPT=0 opt-out launch failed"
  }
mwii_nom4_line=$(grep 'args=C:\\mwii\\sp22\\sp22-cod\.exe' "$events" | tail -n 1 || true)
# MWII_METAL4_OPT=0 disables Hooks 1-5 while keeping SIL_CAP_FIX=1 armed via libdx12-metal4-opt-arm64.dylib
echo "$mwii_nom4_line" | grep -Fq 'libdx12-metal4-opt-arm64.dylib' || \
  fail "MWII_METAL4_OPT=0 must still load libdx12-metal4-opt-arm64.dylib for SIL_CAP_FIX=1: $mwii_nom4_line"
echo "$mwii_nom4_line" | grep -Fq "cap_fix=1|eft_fix=0|" || \
  fail "MWII_METAL4_OPT=0 without converter UUID should export cap_fix=1 eft_fix=0: $mwii_nom4_line"
echo "$mwii_nom4_line" | grep -Fq "exe_ov=gotg.exe|nan=1,1|ffn=<unset>|uat=<unset>|rsc=<unset>|snm=<unset>|srm=<unset>|" || \
  fail "MWII_METAL4_OPT=0 did not fail closed cleanly: $mwii_nom4_line"
echo "$mwii_nom4_line" | grep -Fq "rgb32=1|rtz=1|" || fail "MWII_METAL4_OPT=0 did not preserve rgb32=1 rtz=1: $mwii_nom4_line"
echo "$mwii_nom4_line" | grep -Fq "vram=<unset>|fake_vram=<unset>|" || fail "MWII_METAL4_OPT=0 did not unset VRAM cap: $mwii_nom4_line"
echo "$mwii_nom4_line" | grep -Fq "cache=io.siliconium.mwii.crossarch.mtl1.bc1.nan11.rgb1.rtz1.g40b4.os26C62|" || \
  fail "MWII_METAL4_OPT=0 did not isolate gotg.exe + nan11 + rgb1 + rtz1 cache suffix: $mwii_nom4_line"
: > "$events"
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_OS_BUILD="26C62" MWII_SC_POLL_DELAY=0.01 \
  MWII_METAL4_OPT=0 MWII_CAP_FIX=0 MWII_EFT_W3D_FIX=0 /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_nom4_all0.out" 2>&1 || {
    cat "$tmp/mwii_nom4_all0.out"; fail "MWII_METAL4_OPT=0 CAP_FIX=0 EFT_W3D_FIX=0 launch failed"
  }
mwii_nom4_all0_line=$(grep 'args=C:\\mwii\\sp22\\sp22-cod\.exe' "$events" | tail -n 1 || true)
if echo "$mwii_nom4_all0_line" | grep -q 'libdx12-metal4-opt-arm64\.dylib'; then
  fail "MWII_METAL4_OPT=0 + CAP_FIX=0 + EFT_W3D_FIX=0 still loaded libdx12-metal4-opt-arm64.dylib: $mwii_nom4_all0_line"
fi
echo "$mwii_nom4_all0_line" | grep -Fq "cap_fix=0|eft_fix=0|" || \
  fail "MWII_CAP_FIX=0 MWII_EFT_W3D_FIX=0 did not export 0/0: $mwii_nom4_all0_line"
if echo "$mwii_line" | grep -q 'libmw19-'; then
  fail "MW2019-specific dylib leaked into MWII: $mwii_line"
fi
grep -q 'args=sc stop atvi-randgrid_mwii_test' "$events" || fail "MWII Randgrid service not stopped"
[ ! -e "$mwii_dir/sp22/__cod" ] || fail "MWII 4-byte __cod lock not cleaned"
[ ! -L "$SIL_HOME/prefix-mwii-crossarch/drive_c/users/player/Documents" ] || fail "MWII Documents symlink not isolated"
[ ! -e "$SIL_HOME/prefix-mwii-crossarch/drive_c/users/player/AppData/Roaming/r4v3n_steam_files" ] || fail "MWII r4v3n_steam_files not cleaned"
# Verify display restore happens BEFORE sc stop and wineserver -k
res_ln=$(grep -n '^DISPLAYMODE|args=restore$' "$events" | tail -n 1 | cut -d: -f1)
sc_ln=$(grep -n 'args=sc stop atvi-randgrid_mwii_test' "$events" | tail -n 1 | cut -d: -f1)
ws_ln=$(grep -n '^WINESERVER|.*|args=-k$' "$events" | tail -n 1 | cut -d: -f1)
[ "$res_ln" -lt "$sc_ln" ] && [ "$sc_ln" -lt "$ws_ln" ] || fail "MWII teardown ordering wrong: $res_ln $sc_ln $ws_ln"

# 3b. SteamRIP nested dual-mode MWII fixture (outer wrapper -> Call of Duty - Modern Warfare II,
#     own mwii-sp + own mwii-mp, atvi-hrist_sr_offline in .bat/bootstrap.data.bin/default fallback,
#     language defense-in-depth preserving existing user language=spanish while repairing japanese,
#     MWII_D3DM_FAST_IR=1 / MWII_METAL4_OPT=0 fail-closed, and Call of Duty MWII crash summarizer)
mwii_outer="$tmp/COD-Modern-Warfare-2-SteamRIP.com"
mwii_inner="$mwii_outer/Call of Duty - Modern Warfare II"
mkdir -p "$mwii_inner/sp22/steam_settings" "$mwii_inner/steam_settings"
make_pe64 "$mwii_inner/sp22/sp22-cod.exe"
make_pe64 "$mwii_inner/cod22-cod.exe"
printf 'MZ-pe-stub-.themida-.boot\0' > "$mwii_inner/discord_game_sdk.dll"
printf 'MZ-gse-stub\0' > "$mwii_inner/steam_api64_GSE.dll"
printf 'driver' > "$mwii_inner/Randgrid.sys"
printf '\0atvi-hrist_sr_offline\0bootstrapper\0' > "$mwii_inner/bootstrap.data.bin"
printf '\0atvi-hrist_sr_offline\0bootstrapper\0' > "$mwii_inner/sp22/bootstrap.data.bin"
printf '@echo off\r\nset DRIVERNAME=atvi-hrist_sr_offline\r\nset EXENAME=sp22-cod.exe\r\nbootstrapper.exe %%EXENAME%%\r\n' > "$mwii_inner/!start_sp22.bat"
printf '@echo off\r\nset DRIVERNAME=atvi-hrist_sr_offline\r\nset EXENAME=cod22-cod.exe\r\nbootstrapper.exe %%EXENAME%%\r\n' > "$mwii_inner/!start_cod22.bat"
printf 'english\r\nspanish\r\nfrench\r\njapanese\r\n' > "$mwii_inner/steam_settings/supported_languages.txt"
printf 'english\r\nspanish\r\nfrench\r\njapanese\r\n' > "$mwii_inner/sp22/steam_settings/supported_languages.txt"
printf '[user::general]\r\naccount_name=Player\r\nlanguage=spanish\r\n\r\n[user::saves]\r\nlocal_save_path=\r\n' > "$mwii_inner/steam_settings/configs.user.ini"
printf '[user::general]\r\naccount_name=Player\r\nlanguage=japanese\r\n\r\n[user::saves]\r\nlocal_save_path=\r\n' > "$mwii_inner/sp22/steam_settings/configs.user.ini"

: > "$events"
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_outer" MWII_OS_VERSION="27.3" MWII_OS_BUILD="26C62" MWII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_rip_sp.out" 2>&1 || {
    cat "$tmp/mwii_rip_sp.out"; fail "MWII outer-wrapper own mwii-sp launch failed"
  }
grep -q 'args=C:\\mwii\\sp22\\sp22-cod\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" || \
  fail "MWII own mwii-sp from outer wrapper did not launch sp22-cod.exe:\n$(cat "$events")"
if grep -Fq "mismatched May 2025 Themida DLL" "$tmp/mwii_rip_sp.out"; then
  fail "MWII Campaign (sp22-cod.exe) should not warn about root MP Themida discord_game_sdk.dll"
fi
tr -d '\r' < "$mwii_inner/sp22/steam_settings/configs.user.ini" | grep -Fxq 'language=english' || \
  fail "MWII language defense-in-depth did not repair repack language=japanese to english"
tr -d '\r' < "$mwii_inner/steam_settings/configs.user.ini" | grep -Fxq 'language=spanish' || \
  fail "MWII language defense-in-depth overwrote existing user language=spanish!"

# Explicit MWII_LANGUAGE=french overrides both; MWII_D3DM_FAST_IR=1 + MWII_BINK_FIX=0 + MWII_SYSCALL_FAST=0 + MWII_CA_FS_PROMOTE=0 + MWII_CROSSARCH_DRV_HOST=0 opt-outs work on own mwii-mp
: > "$events"
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_outer" MWII_OS_VERSION="27.3" MWII_OS_BUILD="26C62" MWII_SC_POLL_DELAY=0.01 \
  MWII_LANGUAGE=french MWII_D3DM_FAST_IR=1 MWII_BINK_FIX=0 MWII_SYSCALL_FAST=0 MWII_CA_FS_PROMOTE=0 MWII_CROSSARCH_DRV_HOST=0 MWII_OODLE_ARM64=0 \
  /bin/bash "$kit/launch.sh" own mwii-mp > "$tmp/mwii_rip_mp.out" 2>&1 || {
    cat "$tmp/mwii_rip_mp.out"; fail "MWII outer-wrapper own mwii-mp launch failed"
  }
mwii_rip_sc_optout=$(grep 'args=sc query atvi-hrist_sr_offline' "$events" | head -n 1 || true)
echo "$mwii_rip_sc_optout" | grep -Fq "drv_host=<unset>|" || fail "MWII_CROSSARCH_DRV_HOST=0 opt-out still set SIL_CROSSARCH_DRV_HOST: $mwii_rip_sc_optout"
mwii_rip_mp_line=$(grep 'args=C:\\mwii\\cod22-cod\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" | tail -n 1 || true)
[ -n "$mwii_rip_mp_line" ] || fail "MWII own mwii-mp did not launch cod22-cod.exe:\n$(cat "$events")"
echo "$mwii_rip_mp_line" | grep -Fq "ntqit=1|sysfast=0|keyguard=1|fsprom=0|" || fail "MWII_SYSCALL_FAST=0 / MWII_CA_FS_PROMOTE=0 opt-outs did not propagate: $mwii_rip_mp_line"
echo "$mwii_rip_mp_line" | grep -Fq "bink=0|stess=0|dopt=1|" || fail "MWII_BINK_FIX=0 opt-out did not propagate: $mwii_rip_mp_line"
echo "$mwii_rip_mp_line" | grep -Fq "oodle=0|" || fail "MWII_OODLE_ARM64=0 opt-out did not propagate: $mwii_rip_mp_line"
echo "$mwii_rip_mp_line" | grep -Fq "exe_ov=MWII-native-opt|nan=0,0|" || fail "MWII own mwii-mp FAST_IR should keep MWII-native-opt with nan=0,0: $mwii_rip_mp_line"
echo "$mwii_rip_mp_line" | grep -Fq "snm=<unset>|" || fail "MWII_D3DM_FAST_IR=1 must unset snm: $mwii_rip_mp_line"
echo "$mwii_rip_mp_line" | grep -Fq "rgb32=0|rtz=0|" || fail "MWII_D3DM_FAST_IR=1 must set rgb32=0 rtz=0: $mwii_rip_mp_line"
echo "$mwii_rip_mp_line" | grep -Fq ".bc0.nan00.coh100.rgb0.rtz0.ffn1.ovMWIInativeopt_${mwii_ov_hash}.g40b4.os26C62|" || \
  fail "MWII_D3DM_FAST_IR=1 cache suffix wrong: $mwii_rip_mp_line"
tr -d '\r' < "$mwii_inner/steam_settings/configs.user.ini" | grep -Fxq 'language=french' || \
  fail "explicit MWII_LANGUAGE=french did not update configs.user.ini"
grep -q 'args=sc stop atvi-hrist_sr_offline' "$events" || fail "MWII own mwii-mp did not stop atvi-hrist_sr_offline"
grep -Fq "mismatched May 2025 Themida DLL" "$tmp/mwii_rip_mp.out" || \
  fail "MWII own mwii-mp did not emit diagnostic warning for mismatched Themida discord_game_sdk.dll"
grep -Fq "mismatched May 2025 Themida DLL" "$SIL_HOME/logs/mwii.log" || \
  fail "MWII logs/mwii.log missing diagnostic warning for mismatched Themida discord_game_sdk.dll"
printf 'MZ-pe-stub-.r4v3n0-.r4v3n1\0' > "$mwii_inner/discord_game_sdk.dll"

# Remove .bat files -> bootstrap.data.bin detects atvi-hrist_sr_offline; genuine .r4v3n discord_game_sdk.dll emits NO warning; MWII_METAL4_OPT=0 fails closed to gotg.exe + nan11
rm -f "$mwii_inner/!start_sp22.bat" "$mwii_inner/!start_cod22.bat"
: > "$events"
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_inner" MWII_OS_VERSION="27.3" MWII_OS_BUILD="26C62" MWII_SC_POLL_DELAY=0.01 \
  MWII_METAL4_OPT=0 /bin/bash "$kit/launch.sh" own mwii-mp > "$tmp/mwii_nobat.out" 2>&1 || {
    cat "$tmp/mwii_nobat.out"; fail "MWII bat-less launch failed"
  }
if grep -Fq "mismatched May 2025 Themida DLL" "$tmp/mwii_nobat.out"; then
  fail "genuine .r4v3n discord_game_sdk.dll wrongly triggered Themida mismatch warning!"
fi
mwii_nom4_line=$(grep 'args=C:\\mwii\\cod22-cod\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" | tail -n 1 || true)
echo "$mwii_nom4_line" | grep -Fq "exe_ov=gotg.exe|nan=1,1|ffn=<unset>|" || fail "MWII_METAL4_OPT=0 did not fail closed to gotg.exe: $mwii_nom4_line"
echo "$mwii_nom4_line" | grep -Fq "vram=<unset>|fake_vram=<unset>|" || fail "MWII_METAL4_OPT=0 still exported SIL_VRAM_BUDGET_MB: $mwii_nom4_line"
echo "$mwii_nom4_line" | grep -Fq ".bc1.nan11.rgb1.rtz1.g40b4.os26C62|" || fail "MWII_METAL4_OPT=0 cache suffix wrong: $mwii_nom4_line"
grep -q 'args=sc stop atvi-hrist_sr_offline' "$events" || fail "MWII bootstrap.data.bin fallback missed atvi-hrist_sr_offline"
rm -f "$mwii_inner/bootstrap.data.bin" "$mwii_inner/sp22/bootstrap.data.bin"
: > "$events"
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_inner" MWII_OS_VERSION="27.3" MWII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwii-mp > "$tmp/mwii_defdrv.out" 2>&1 || {
    cat "$tmp/mwii_defdrv.out"; fail "MWII default driver fallback launch failed"
  }
grep -q 'args=sc stop atvi-hrist_sr_offline' "$events" || fail "MWII default_drv_name fallback should be atvi-hrist_sr_offline"

# Verify iw_summarize_crash finds crash reports under AppData/Local/Temp/Activision/Call of Duty MWII/
mwii_crash_dir="$SIL_HOME/prefix-mwii-crossarch/drive_c/users/player/AppData/Local/Temp/Activision/Call of Duty MWII/crash-mwii-01"
mkdir -p "$mwii_crash_dir"
printf '{"sys_error":"0x887A0005"}\n' > "$mwii_crash_dir/datafile.json"
touch "$mwii_crash_dir/datafile.json"
if PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_inner" MWII_OS_VERSION="27.3" MWII_SC_POLL_DELAY=0.01 \
   TEST_CRASH_EXIT=1 /bin/bash "$kit/launch.sh" own mwii-mp > "$tmp/mwii_crash.out" 2>&1; then
  fail "MWII TEST_CRASH_EXIT=1 should fail non-zero"
fi
grep -Fq "sys_error=0x887A0005" "$tmp/mwii_crash.out" || \
  fail "iw_summarize_crash did not read AppData/Local/Temp/Activision/Call of Duty MWII crash report:\n$(cat "$tmp/mwii_crash.out")"
rm -rf "$mwii_crash_dir"
pass "MWII CrossArch E2E (dual SP/MP + outer wrapper, MWII-native-opt Metal 4 IR/RTZ/RGB32/CS-SNM safety triad, M1 vs M5 snm, opt-outs, ARM64 fast-paths, atvi-hrist_sr_offline, dual Call of Duty MWII/Call of Duty .sil-mwii-tune-v6 water/SSR/weather/DoF + Launch-1 preseed, language safety, crash summary)"

# 4. MWIII CrossArch launch (_retail_/sp23/sp23-cod.exe, VMProtect CrossArch shim + Inv #13, dual SP/MP modes,
#    atvi-sigrun_sr_offline, BO7/BO6/IW8 Metal 4 IR parity, ARM64 fast-paths, SteamOverlayDisableDX12=1,
#    vulkan-1=/libxess=/ARM64 CRT overrides, Launch-1 preseed, stale Metal cache pruning, crash handler reap)
fake_darwin_cache="$SIL_HOME/darwin-cache"
mkdir -p "$fake_darwin_cache/io.siliconium.mwiii.crossarch.mtl1.bc1.nan11.g40b4.os25A1" \
         "$fake_darwin_cache/io.siliconium.mwiii.crossarch.mtl1.bc1.nan00.g30b1.os26C62" \
         "$fake_darwin_cache/io.siliconium.mwiii.crossarch.mtl1.bc1.nan11.g40b4.os26C62"
: > "$events"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_dir" MWIII_OS_VERSION="27.3" MWIII_OS_BUILD="26C62" \
  SIL_DARWIN_CACHE_DIR="$fake_darwin_cache" MWIII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwiii-play > "$tmp/mwiii.out" 2>&1 || {
    cat "$tmp/mwiii.out"; fail "MWIII CrossArch launch failed"
  }
mwiii_line=$(grep 'args=C:\\mwiii\\_retail_\\sp23\\sp23-cod\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" || true)
[ -n "$mwiii_line" ] || fail "MWIII did not launch _retail_/sp23/sp23-cod.exe with bootstrapper arg:\n$(cat "$events")"
echo "$mwiii_line" | grep -Fq "pfx=$SIL_HOME/prefix-mwiii-crossarch|" || fail "wrong MWIII prefix"
echo "$mwiii_line" | grep -Fq "ca_exe=sp23-cod.exe,cod23-cod.exe,cod.exe|" || fail "wrong MWIII SIL_CROSSARCH_EXE: $mwiii_line"
echo "$mwiii_line" | grep -Fq "rwx_elide=1|" || fail "MWIII missing SIL_CROSSARCH_RWX_ELIDE=1: $mwiii_line"
echo "$mwiii_line" | grep -Fq "ntqit=1|sysfast=1|keyguard=1|" || fail "MWIII missing ARM64 CrossArch fast-paths: $mwiii_line"
echo "$mwiii_line" | grep -Fq "sfg=0|sig1=0|" || fail "MWIII missing single-owner m4opt guard suppression: $mwiii_line"
echo "$mwiii_line" | grep -Fq "tap=0|" || fail "MWIII should disable SIL_REFLEX_METAL_TAP when SIL_REFLEX_JIT=0: $mwiii_line"
echo "$mwiii_line" | grep -Fq "bink=1|stess=0|dopt=1|" || fail "MWIII wrong bink/stess/dopt defaults: $mwiii_line"
echo "$mwiii_line" | grep -Fq "ov_nodx12=1|" || fail "MWIII missing SteamOverlayDisableDX12=1: $mwiii_line"
echo "$mwiii_line" | grep -Fq "exe_ov=MWIII-native-opt|" || fail "MWIII should use UnknownApp D3DM_EXE_OVERRIDE=MWIII-native-opt: $mwiii_line"
echo "$mwiii_line" | grep -Fq "nan=1,1|" || fail "MWIII should default nan=1,1 across all M1-M5+: $mwiii_line"
echo "$mwiii_line" | grep -Fq "ffn=1|" || fail "MWIII missing SIL_IR_FLUSH_FRAG_NAN=1: $mwiii_line"
echo "$mwiii_line" | grep -Fq "snm=${host_snm_val}|" || fail "MWIII default SIL_SAMPLE_NAN_STAGE_MASK mismatch (expected ${host_snm_val}): $mwiii_line"
echo "$mwiii_line" | grep -Fq "srm=0|" || fail "MWIII should keep SIL_MTLFX_REACTIVE_MODE=0: $mwiii_line"
echo "$mwiii_line" | grep -Fq "coh=0x100|" || fail "MWIII missing default SIL_IR_COHERENT_MASK=0x100: $mwiii_line"
echo "$mwiii_line" | grep -Fq "rgb32=1|rtz=1|" || fail "MWIII missing default rgb32=1 rtz=1: $mwiii_line"
echo "$mwiii_line" | grep -Fq "winedebug=-all|" || fail "MWIII normal launch should keep WINEDEBUG=-all: $mwiii_line"
echo "$mwiii_line" | grep -Fq ";vcruntime140,msvcp140,dbghelp=b,n;" || fail "MWIII missing ARM64X CRT builtin override: $mwiii_line"
echo "$mwiii_line" | grep -Fq ";vulkan-1=;winevulkan=" || fail "MWIII missing vulkan-1=/winevulkan= MoltenVK suppression: $mwiii_line"
echo "$mwiii_line" | grep -Fq "mvk_log=0|" || fail "MWIII missing MVK_CONFIG_LOG_LEVEL=0: $mwiii_line"
echo "$mwiii_line" | grep -Fq ";libxess=" || fail "MWIII missing libxess= suppression when MetalFX active: $mwiii_line"
if echo "$mwiii_line" | grep -Fq ";GameOverlayRenderer64="; then
  fail "MWIII default launch must NOT disable GameOverlayRenderer64 via empty override: $mwiii_line"
fi
echo "$mwiii_line" | grep -Fq "reflex_jit=0|" || fail "MWIII should default SIL_REFLEX_JIT=0: $mwiii_line"
echo "$mwiii_line" | grep -Fq "mtl_cache=4294967296|" || fail "MWIII missing MTL_SHADER_CACHE_SIZE=4294967296: $mwiii_line"
echo "$mwiii_line" | grep -Fq "libbo6-crossarch-arm64.dylib" || fail "MWIII missing CrossArch VMProtect interposer: $mwiii_line"
if echo "$mwiii_line" | grep -q 'libdx12-reflex-sleep-arm64\.dylib'; then
  fail "Inv #13 violation: MWIII chained standalone libdx12-reflex-sleep-arm64 alongside libbo6-crossarch-arm64: $mwiii_line"
fi
echo "$mwiii_line" | grep -Fq "ds_exe=sp23-cod.exe,cod23-cod.exe,cod.exe|" || fail "wrong MWIII SIL_DIRECT_SCANOUT_EXE"
echo "$mwiii_line" | grep -Fq "sc_exe=sp23-cod.exe,cod23-cod.exe,cod.exe|" || fail "wrong MWIII SIL_MTL_CACHE_EXE"
echo "$mwiii_line" | grep -Fq ".nan11.sbm100${host_snm_tag}.coh100.rgb1.rtz1.ffn1.ovMWIIInativeopt_123ece.g40b4.os26C62|" || fail "MWIII cache suffix missing full IR/RTZ/RGB32/SNM/ov/GPTK/OS isolation: $mwiii_line"
# Stale Metal shader cache pruning: older OS build & older GPTK tag pruned; same OS + GPTK sibling preserved
[ ! -d "$fake_darwin_cache/io.siliconium.mwiii.crossarch.mtl1.bc1.nan11.g40b4.os25A1" ] || fail "stale older-OS Metal cache not pruned"
[ ! -d "$fake_darwin_cache/io.siliconium.mwiii.crossarch.mtl1.bc1.nan00.g30b1.os26C62" ] || fail "stale older-GPTK Metal cache not pruned"
[ -d "$fake_darwin_cache/io.siliconium.mwiii.crossarch.mtl1.bc1.nan11.g40b4.os26C62" ] || fail "same-OS/GPTK sibling cache was wrongly pruned"
# Fast-path iw_service_ready: RUNNING query must NOT run redundant sc config/start, and .sil-driver-path is prefix-scoped & service|path-keyed
if grep -q 'args=sc config atvi-sigrun_sr_offline' "$events"; then
  fail "iw_service_ready ran redundant sc config despite service already RUNNING:\n$(cat "$events")"
fi
[ ! -e "$SIL_HOME/cache/mwiii-crossarch/driver.path" ] || fail "iw_service_ready wrote shared cache/driver.path instead of prefix-scoped .sil-driver-path"
grep -Fxq 'atvi-sigrun_sr_offline|C:\mwiii\Randgrid.sys' "$SIL_HOME/prefix-mwiii-crossarch/.sil-driver-path" || \
  fail "iw_service_ready did not write prefix-scoped svc|win_path .sil-driver-path"
[ -d "$SIL_HOME/prefix-mwiii-crossarch/drive_c/users/player/Documents/Call of Duty MWIII/players" ] || \
  fail "MWIII did not create isolated Documents/Call of Duty MWIII/players directory"
# Launch-1 preseed created minimal options.4.cod23.cst with primary monitor synced
mwiii_players="$SIL_HOME/prefix-mwiii-crossarch/drive_c/users/player/Documents/Call of Duty MWIII/players"
mwiii_cfg="$mwiii_players/options.4.cod23.cst"
[ -f "$mwiii_cfg" ] || fail "MWIII Launch-1 preseed did not create options.4.cod23.cst"
grep -Fq 'Monitor:0.0 = "XB273K V6"' "$mwiii_cfg" || fail "MWIII Launch-1 preseed missed Monitor sync"
grep -Fq 'NvidiaReflex:0.0 = "Enabled + boost"' "$mwiii_cfg" || fail "MWIII Launch-1 preseed missed NvidiaReflex"
grep -Fq 'ShaderQuality:0.0 = "Low"' "$mwiii_cfg" || fail "MWIII Launch-1 preseed missed ShaderQuality"
grep -Fq 'SSRMode:0.0 = "Off"' "$mwiii_cfg" || fail "MWIII Launch-1 preseed missed SSRMode=Off"
grep -Fq 'WaterCausticsMode:0.0 = "Off"' "$mwiii_cfg" || fail "MWIII Launch-1 preseed missed WaterCausticsMode=Off"
grep -Fq 'WeatherGridVolumesQuality:0.0 = "Off"' "$mwiii_cfg" || fail "MWIII Launch-1 preseed missed WeatherGridVolumesQuality=Off"
grep -Fq 'ScreenSpaceShadowQuality:0.0 = "Off"' "$mwiii_cfg" || fail "MWIII Launch-1 preseed missed ScreenSpaceShadowQuality=Off"
grep -Fq 'DepthOfField:0.0 = "false"' "$mwiii_cfg" || fail "MWIII Launch-1 preseed missed DepthOfField=false"
grep -q 'args=sc stop atvi-sigrun_sr_offline' "$events" || fail "MWIII default driver should be atvi-sigrun_sr_offline:\n$(cat "$events")"
if echo "$mwiii_line" | grep -q 'libmw19-'; then fail "libmw19 leaked into MWIII!"; fi
echo "$mwiii_line" | grep -Fq "teb16k=0|" || fail "MWIII should default SIL_TEB_16K=0: $mwiii_line"
echo "$mwiii_line" | grep -Fq "oodle=1|" || fail "MWIII missing default SIL_OODLE_JIT=1: $mwiii_line"

# 4a. MWIII BO6/MW4 safety-guard config tuner (.sil-mwiii-tune-v8 + first-boot backup + v7->v8
#     non-destructive water/SSR/weather/DoF migration + hw_sig migration + always-enforced safety
#     guards + VirtualTexturingMemoryMode=Small on <=16 GB + A/B env hooks)
cat > "$mwiii_cfg" <<'CFG'
DepthOfField:0.0 = "true"
DisplayMode:0.0 = "Fullscreen" // one of [Windowed, Fullscreen, Fullscreen borderless window, Fullscreen borderless extended window]
PreferredDisplayMode:0.0 = "Fullscreen" // one of [Fullscreen, Fullscreen borderless window, Fullscreen borderless extended window]
Monitor:0.0 = "Built-in Retina Display"
RendererWorkerCount:1.0 = "7" // -1 to 16
VSync:0.1 = "100%" // one of [disabled, 100%, 50%, 33%, 25%]
VSyncInMenu:1.1 = "100%" // one of [disabled, 100%, 50%, 33%, 25%]
NvidiaReflex:0.0 = "Disabled" // one of [Disabled, Enabled, Enabled + boost]
WorldStreamingQuality:0.0 = "High" // one of [Low, High]
AATechniquePreferred:0.3 = "Filmic SMAA T2x" // one of [Filmic SMAA T2x, DLSS, XeSS, FSR AA]
StaticSunshadowClipmapResolution:0.0 = "1024" // 0 to 2147483647
DLSSPerfMode:0.0 = "Maximum Quality" // one of [Ultra Performance, Maximum Performance, Balanced, Maximum Quality, Ultra Quality]
DLSSSharpness:2.0 = "0.500000" // 0.000000 to 1.000000
DLSSFrameGeneration:0.0 = "true"
ResolutionMultiplier:0.0 = "59" // 0 to 200
VideoMemoryScale:1.0 = "0.850000" // 0.000000 to 2.000000
SSRMode:0.0 = "Deferred HQ" // one of [Off, Deferred LQ, Deferred HQ]
ScreenSpaceShadowQuality:0.0 = "High" // one of [Off, Low, High]
ShaderQuality:0.0 = "Default" // one of [Default, Medium, Low]
Tessellation:0.0 = "2_All" // one of [0_Off, 1_Near, 2_All]
SubdivisionLevel:0.0 = "4" // 0 to 8
DxrMode:0.0 = "On" // one of [Off, On]
VRS:0.0 = "true"
WaterCausticsMode:0.0 = "High Quality" // one of [Off, Low Quality, High Quality]
WeatherGridVolumesQuality:0.0 = "Ultra" // one of [Ultra, High, Medium, Low, Off]
WindowsSonicEnable:0.0 = "true"
HDR:0.0 = "Automatic" // one of [Off, On, Automatic]
ReflectionProbeHalfResolution:0.0 = "false"
VirtualTexturingMemoryMode:0.1 = "Medium" // one of [Extra Small, Small, Medium, Large, Extra Large]
GPUUploadHeaps:0.0 = "true"
CorpseLimit:0.0 = "28" // 0 to 28
DisableHWChangeDetection:0.0 = "false"
ConfigCloudStorageEnabled:1.0 = "true"
SkipIntro:0.0 = "false"
SkipSeasonIntroVideo:0.0 = "false"
VSyncInMenu:0.0 = "true"
CapFps:0.0 = "false"
MaxFpsInMenu:1.0 = "120" // 30 to 300
MaxFpsOutOfFocus:0.0 = "30" // 5 to 300
SustainabilityMenuSceneResolution:0.0 = "min" // one of [off, min, full]
AATechniquePreferred:0.2 = "Filmic SMAA T2x" // one of [Filmic SMAA T2x, DLSS, XeSS, FSR2]
AATechniquePreferred:0.2 = "Filmic SMAA T2x" // one of [Filmic SMAA T2x, DLSS, XeSS, FSR2]
CFG
rm -f "$mwiii_players/.sil-mwiii-tune-v6" "$mwiii_players/.sil-mwiii-tune-v7" "$mwiii_players/.sil-mwiii-tune-v8" \
      "$mwiii_players/.sil-mwiii-preseeded" "$mwiii_players/.sil-mwiii-firstboot.bak"
# Opt-out MWIII_PERF_TUNE=0 + MWIII_SAFETY_GUARDS=0 leaves config 100% untouched
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_dir" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  MWIII_PERF_TUNE=0 MWIII_SAFETY_GUARDS=0 /bin/bash "$kit/launch.sh" own mwiii-play > "$tmp/mwiii_notune_all.out" 2>&1 || {
    cat "$tmp/mwiii_notune_all.out"; fail "MWIII_PERF_TUNE=0 MWIII_SAFETY_GUARDS=0 launch failed"
  }
grep -Fq 'DisplayMode:0.0 = "Fullscreen"' "$mwiii_cfg" || fail "MWIII_PERF_TUNE=0 SAFETY_GUARDS=0 mutated DisplayMode"
grep -Fq 'GPUUploadHeaps:0.0 = "true"' "$mwiii_cfg" || fail "MWIII_PERF_TUNE=0 SAFETY_GUARDS=0 mutated GPUUploadHeaps"
grep -Fq 'SSRMode:0.0 = "Deferred HQ"' "$mwiii_cfg" || fail "MWIII_PERF_TUNE=0 SAFETY_GUARDS=0 mutated SSRMode"
[ ! -f "$mwiii_players/.sil-mwiii-tune-v8" ] || fail "MWIII_PERF_TUNE=0 created tune stamp"
# Opt-out MWIII_PERF_TUNE=0 preserves user DisplayMode/ResolutionMultiplier/SSRMode/DoF while enforcing crash/OOM safety guards
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_dir" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  MWIII_PERF_TUNE=0 /bin/bash "$kit/launch.sh" own mwiii-play > "$tmp/mwiii_notune.out" 2>&1 || {
    cat "$tmp/mwiii_notune.out"; fail "MWIII_PERF_TUNE=0 launch failed"
  }
grep -Fq 'DisplayMode:0.0 = "Fullscreen"' "$mwiii_cfg" || fail "MWIII_PERF_TUNE=0 mutated DisplayMode"
grep -Fq 'ResolutionMultiplier:0.0 = "59"' "$mwiii_cfg" || fail "MWIII_PERF_TUNE=0 mutated ResolutionMultiplier"
grep -Fq 'SSRMode:0.0 = "Deferred HQ"' "$mwiii_cfg" || fail "MWIII_PERF_TUNE=0 mutated SSRMode"
grep -Fq 'DepthOfField:0.0 = "true"' "$mwiii_cfg" || fail "MWIII_PERF_TUNE=0 mutated DepthOfField"
grep -Fq 'ShaderQuality:0.0 = "Low"' "$mwiii_cfg" || fail "MWIII safety guard missed ShaderQuality=Low"
grep -Fq 'Tessellation:0.0 = "0_Off"' "$mwiii_cfg" || fail "MWIII safety guard missed Tessellation=0_Off"
grep -Fq 'DxrMode:0.0 = "Off"' "$mwiii_cfg" || fail "MWIII safety guard missed DxrMode=Off"
grep -Fq 'VRS:0.0 = "false"' "$mwiii_cfg" || fail "MWIII safety guard missed VRS=false"
grep -Fq 'HDR:0.0 = "Off"' "$mwiii_cfg" || fail "MWIII safety guard missed HDR=Off"
grep -Fq 'GPUUploadHeaps:0.0 = "false"' "$mwiii_cfg" || fail "MWIII safety guard missed GPUUploadHeaps=false"
grep -Fq 'WindowsSonicEnable:0.0 = "false"' "$mwiii_cfg" || fail "MWIII safety guard missed WindowsSonicEnable=false"
[ ! -f "$mwiii_players/.sil-mwiii-tune-v8" ] || fail "MWIII_PERF_TUNE=0 created tune stamp"

# Default tuning snapshots .sil-mwiii-firstboot.bak, applies full tuning + hw_sig stamp, and exercises A/B env overrides
: > "$events"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_dir" MWIII_OS_VERSION="27.3" MWIII_OS_BUILD="26C62" MWIII_SC_POLL_DELAY=0.01 \
  MWIII_DISABLE_OVERLAY=1 MWIII_REFLEX_JIT_DEPTH=1 MWIII_CROSSARCH_RWX_ELIDE=0 \
  MWIII_NTQIT_FAST=0 MWIII_CROSSARCH_SYSCALL_FAST=0 MWIII_ASYNC_KEY_GUARD=0 \
  MWIII_ARM64_CRT=0 MWIII_SKIP_VULKAN=0 MWIII_SKIP_XESS=0 MWIII_STEAM_OVERLAY_DISABLE_DX12=0 \
  MWIII_IR_UNALIGNED_TYPED=1 MWIII_IR_REDUCE_SINCOS=1 MWIII_SAMPLE_NAN_STAGE_MASK=0x104 \
  MWIII_SKIP_TESS=1 MWIII_BINK_FIX=0 MWIII_DISMISS_OPTIMAL=0 MWIII_RENDERER_WORKERS=4 \
  MWIII_DEBUG=1 \
  /bin/bash "$kit/launch.sh" own mwiii-play > "$tmp/mwiii_tune.out" 2>&1 || {
    cat "$tmp/mwiii_tune.out"; fail "MWIII perf-tune launch failed"
  }
mwiii_ab_line=$(grep 'args=C:\\mwiii\\_retail_\\sp23\\sp23-cod\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" | tail -n 1 || true)
echo "$mwiii_ab_line" | grep -Fq "rwx_elide=0|" || fail "MWIII_CROSSARCH_RWX_ELIDE=0 did not propagate: $mwiii_ab_line"
echo "$mwiii_ab_line" | grep -Fq "ntqit=0|sysfast=0|keyguard=0|fsprom=1|" || fail "MWIII fast-path opt-outs did not propagate: $mwiii_ab_line"
echo "$mwiii_ab_line" | grep -Fq "bink=0|stess=1|dopt=0|" || fail "MWIII bink/stess/dopt overrides did not propagate: $mwiii_ab_line"
echo "$mwiii_ab_line" | grep -Fq "ov_nodx12=<unset>|" || fail "MWIII_STEAM_OVERLAY_DISABLE_DX12=0 did not unset SteamOverlayDisableDX12: $mwiii_ab_line"
echo "$mwiii_ab_line" | grep -Fq "uat=1|rsc=1|snm=0x104|" || fail "MWIII Wave A2 IR overrides did not propagate: $mwiii_ab_line"
echo "$mwiii_ab_line" | grep -Fq "winedebug=-all,err+virtual,err+seh|" || fail "MWIII_DEBUG=1 did not enable virtual/seh debug channels: $mwiii_ab_line"
echo "$mwiii_ab_line" | grep -Fq "jit_depth=1|" || fail "MWIII_REFLEX_JIT_DEPTH=1 did not propagate: $mwiii_ab_line"
echo "$mwiii_ab_line" | grep -Fq ".snm104.coh100.rgb1.rtz1.ffn1.ut1.rs1.stess1.ovMWIIInativeopt_123ece.g40b4.os26C62|" || fail "MWIII opt-in IR/stess/ov cache isolation tags wrong: $mwiii_ab_line"
echo "$mwiii_ab_line" | grep -Fq ";GameOverlayRenderer64=|" || fail "MWIII_DISABLE_OVERLAY=1 did not append GameOverlayRenderer64= override: $mwiii_ab_line"
if echo "$mwiii_ab_line" | grep -Eq ";(vulkan-1|winevulkan)="; then fail "MWIII_SKIP_VULKAN=0 still suppressed vulkan-1/winevulkan: $mwiii_ab_line"; fi
echo "$mwiii_ab_line" | grep -Fq "mvk_log=<unset>|" || fail "MWIII_SKIP_VULKAN=0 still exported MVK_CONFIG_LOG_LEVEL: $mwiii_ab_line"
if echo "$mwiii_ab_line" | grep -Fq ";libxess="; then fail "MWIII_SKIP_XESS=0 still suppressed libxess: $mwiii_ab_line"; fi
[ -f "$mwiii_players/.sil-mwiii-firstboot.bak" ] || fail "MWIII tuner did not create .sil-mwiii-firstboot.bak backup"
grep -Fq 'Monitor:0.0 = "XB273K V6"' "$mwiii_cfg" || fail "iw_sync_primary_monitor did not sync Monitor to XB273K V6"
grep -Fq 'DisplayMode:0.0 = "Fullscreen borderless window"' "$mwiii_cfg" || fail "MWIII tune missed borderless DisplayMode"
grep -Fq 'PreferredDisplayMode:0.0 = "Fullscreen borderless window"' "$mwiii_cfg" || fail "MWIII tune missed PreferredDisplayMode"
grep -Fq 'RendererWorkerCount:1.0 = "4"' "$mwiii_cfg" || fail "MWIII_RENDERER_WORKERS=4 did not apply"
grep -Fq 'NvidiaReflex:0.0 = "Enabled + boost"' "$mwiii_cfg" || fail "MWIII tune missed NvidiaReflex=Enabled + boost"
grep -Fq 'VSync:0.1 = "disabled"' "$mwiii_cfg" || fail "MWIII tune missed VSync=disabled"
grep -Fq 'DLSSSharpness:2.0 = "0.000000"' "$mwiii_cfg" || fail "MWIII tune missed DLSSSharpness=0.000000"
grep -Fq 'ConfigCloudStorageEnabled:1.0 = "false"' "$mwiii_cfg" || fail "MWIII tune missed ConfigCloudStorageEnabled=false"
grep -Fq 'SkipSeasonIntroVideo:0.0 = "true"' "$mwiii_cfg" || fail "MWIII tune missed SkipSeasonIntroVideo=true"
grep -Fq 'AATechniquePreferred:0.3 = "DLSS" // one of [Filmic SMAA T2x, DLSS, XeSS, FSR AA]' "$mwiii_cfg" || fail "MWIII tune did not preserve AATechniquePreferred:0.3"
grep -Fq 'AATechniquePreferred:0.2 = "DLSS" // one of [Filmic SMAA T2x, DLSS, XeSS, FSR2]' "$mwiii_cfg" || fail "MWIII tune did not preserve AATechniquePreferred:0.2 for sp23-cod.exe"
[ "$(grep -c '^AATechniquePreferred:0\.2' "$mwiii_cfg")" = "1" ] || fail "MWIII tune did not deduplicate identical AATechniquePreferred:0.2 lines"
grep -Fq 'CapFps:0.0 = "true"' "$mwiii_cfg" || fail "MWIII tune missed CapFps=true"
grep -Fq 'MaxFpsInMenu:1.0 = "60"' "$mwiii_cfg" || fail "MWIII tune missed MaxFpsInMenu=60"
grep -Fq 'MaxFpsOutOfFocus:0.0 = "5"' "$mwiii_cfg" || fail "MWIII tune missed MaxFpsOutOfFocus=5"
grep -Fq 'SustainabilityMenuSceneResolution:0.0 = "full"' "$mwiii_cfg" || fail "MWIII tune missed SustainabilityMenuSceneResolution=full"
grep -Fq 'SSRMode:0.0 = "Off" // one of [Off, Deferred LQ, Deferred HQ]' "$mwiii_cfg" || fail "MWIII tune missed SSRMode=Off"
grep -Fq 'WaterCausticsMode:0.0 = "Off" // one of [Off, Low Quality, High Quality]' "$mwiii_cfg" || fail "MWIII tune missed WaterCausticsMode=Off"
grep -Fq 'WeatherGridVolumesQuality:0.0 = "Off" // one of [Ultra, High, Medium, Low, Off]' "$mwiii_cfg" || fail "MWIII tune missed WeatherGridVolumesQuality=Off"
grep -Fq 'ScreenSpaceShadowQuality:0.0 = "Off" // one of [Off, Low, High]' "$mwiii_cfg" || fail "MWIII tune missed ScreenSpaceShadowQuality=Off"
grep -Fq 'DepthOfField:0.0 = "false"' "$mwiii_cfg" || fail "MWIII tune missed DepthOfField=false"
grep -Fq 'ResolutionMultiplier:0.0 = "100"' "$mwiii_cfg" || fail "MWIII tune missed ResolutionMultiplier 100"
grep -Fq 'GPUUploadHeaps:0.0 = "false"' "$mwiii_cfg" || fail "MWIII tune missed GPUUploadHeaps=false"
grep -Fq 'DisableHWChangeDetection:0.0 = "true"' "$mwiii_cfg" || fail "MWIII tune missed DisableHWChangeDetection=true"
grep -Fq 'HDR:0.0 = "Off"' "$mwiii_cfg" || fail "MWIII tune missed HDR=Off"
grep -Fq 'VSyncInMenu:1.1 = "disabled"' "$mwiii_cfg" || fail "MWIII tune missed VSyncInMenu:1.1=disabled"
grep -Fq 'VSyncInMenu:0.0 = "false"' "$mwiii_cfg" || fail "MWIII tune missed VSyncInMenu:0.0=false"
grep -Fq 'SkipIntro:0.0 = "true"' "$mwiii_cfg" || fail "MWIII tune missed SkipIntro"
[ -f "$mwiii_players/.sil-mwiii-tune-v8" ] || fail "MWIII tune did not write .sil-mwiii-tune-v8 hw_sig stamp"
# Subsequent user edits (including SSRMode & DepthOfField) preserved while hw_sig matches, yet safety guards still re-clamp unsafe Tessellation
sed -i '' 's/ResolutionMultiplier:0.0 = "100"/ResolutionMultiplier:0.0 = "90"/; s/SSRMode:0.0 = "Off"/SSRMode:0.0 = "Deferred LQ"/; s/DepthOfField:0.0 = "false"/DepthOfField:0.0 = "true"/; s/Tessellation:0.0 = "0_Off"/Tessellation:0.0 = "2_All"/' "$mwiii_cfg"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_dir" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  MWIII_RENDERER_WORKERS=4 /bin/bash "$kit/launch.sh" own mwiii-play > "$tmp/mwiii_idem.out" 2>&1 || {
    cat "$tmp/mwiii_idem.out"; fail "MWIII stamped idempotency launch failed"
  }
grep -Fq 'ResolutionMultiplier:0.0 = "90"' "$mwiii_cfg" || fail "MWIII tune overwrote subsequent user edit despite matching hw_sig!"
grep -Fq 'SSRMode:0.0 = "Deferred LQ"' "$mwiii_cfg" || fail "MWIII tune clobbered subsequent user SSRMode edit!"
grep -Fq 'DepthOfField:0.0 = "true"' "$mwiii_cfg" || fail "MWIII tune clobbered subsequent user DepthOfField edit!"
grep -Fq 'Tessellation:0.0 = "0_Off"' "$mwiii_cfg" || fail "MWIII always-on safety guard did not re-clamp Tessellation!"
# Non-destructive .sil-mwiii-tune-v7 -> .sil-mwiii-tune-v8 upgrade protects water/SSR/weather/DoF ONCE without clobbering existing user edits
sed 's/^v8:/v7:/' "$mwiii_players/.sil-mwiii-tune-v8" > "$mwiii_players/.sil-mwiii-tune-v7"
rm -f "$mwiii_players/.sil-mwiii-tune-v8"
sed -i '' 's/ResolutionMultiplier:0.0 = "90"/ResolutionMultiplier:0.0 = "77"/; s/WaterCausticsMode:0.0 = "Off"/WaterCausticsMode:0.0 = "High Quality"/; s/WeatherGridVolumesQuality:0.0 = "Off"/WeatherGridVolumesQuality:0.0 = "Ultra"/; s/ScreenSpaceShadowQuality:0.0 = "Off"/ScreenSpaceShadowQuality:0.0 = "High"/' "$mwiii_cfg"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_dir" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  MWIII_RENDERER_WORKERS=4 /bin/bash "$kit/launch.sh" own mwiii-play > "$tmp/mwiii_v7_v8.out" 2>&1 || {
    cat "$tmp/mwiii_v7_v8.out"; fail "MWIII v7->v8 migration launch failed"
  }
[ ! -e "$mwiii_players/.sil-mwiii-tune-v7" ] || fail "MWIII v7->v8 migration did not remove .sil-mwiii-tune-v7"
[ -f "$mwiii_players/.sil-mwiii-tune-v8" ] || fail "MWIII v7->v8 migration did not write .sil-mwiii-tune-v8"
grep -Fq 'ResolutionMultiplier:0.0 = "77"' "$mwiii_cfg" || fail "MWIII v7->v8 migration clobbered existing user ResolutionMultiplier!"
grep -Fq 'SSRMode:0.0 = "Off"' "$mwiii_cfg" || fail "MWIII v7->v8 migration missed SSRMode=Off!"
grep -Fq 'WaterCausticsMode:0.0 = "Off"' "$mwiii_cfg" || fail "MWIII v7->v8 migration missed WaterCausticsMode=Off!"
grep -Fq 'WeatherGridVolumesQuality:0.0 = "Off"' "$mwiii_cfg" || fail "MWIII v7->v8 migration missed WeatherGridVolumesQuality=Off!"
grep -Fq 'ScreenSpaceShadowQuality:0.0 = "Off"' "$mwiii_cfg" || fail "MWIII v7->v8 migration missed ScreenSpaceShadowQuality=Off!"
grep -Fq 'DepthOfField:0.0 = "false"' "$mwiii_cfg" || fail "MWIII v7->v8 migration missed DepthOfField=false!"
# hw_sig migration: changing MWIII_RENDERER_WORKERS triggers clean re-tune
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_dir" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  MWIII_RENDERER_WORKERS=5 /bin/bash "$kit/launch.sh" own mwiii-play > "$tmp/mwiii_hwsig.out" 2>&1 || {
    cat "$tmp/mwiii_hwsig.out"; fail "MWIII hw_sig migration launch failed"
  }
grep -Fq 'RendererWorkerCount:1.0 = "5"' "$mwiii_cfg" || fail "MWIII hw_sig change did not update RendererWorkerCount to 5!"

# Monitor name with ERE regex metacharacters (parens/plus/brackets) syncs literally and is idempotent (no needless rewrite)
TEST_MON_NAME='Studio Display (2)+[HDMI]' PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_dir" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwiii-play > "$tmp/mwiii_mon1.out" 2>&1 || {
    cat "$tmp/mwiii_mon1.out"; fail "MWIII regex-metachar monitor sync launch failed"
  }
grep -Fq 'Monitor:0.0 = "Studio Display (2)+[HDMI]"' "$mwiii_cfg" || fail "iw_sync_primary_monitor failed on regex metacharacters"
mon_ino_before=$(/usr/bin/stat -f '%i' "$mwiii_cfg")
TEST_MON_NAME='Studio Display (2)+[HDMI]' PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_dir" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwiii-play > "$tmp/mwiii_mon2.out" 2>&1 || {
    cat "$tmp/mwiii_mon2.out"; fail "MWIII regex-metachar monitor idempotency launch failed"
  }
mon_ino_after=$(/usr/bin/stat -f '%i' "$mwiii_cfg")
[ "$mon_ino_before" = "$mon_ino_after" ] || fail "iw_sync_primary_monitor needlessly rewrote already-matching regex-metachar Monitor line!"
# Restore XB273K V6 for downstream assertions
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_dir" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwiii-play > "$tmp/mwiii_mon3.out" 2>&1 || fail "MWIII monitor restore launch failed"
grep -Fq 'Monitor:0.0 = "XB273K V6"' "$mwiii_cfg" || fail "iw_sync_primary_monitor did not restore XB273K V6"

# 4b. SteamRIP nested dual-mode fixture (outer wrapper -> Call of Duty - Modern Warfare III with SP + MP/Zombies)
mwiii_outer="$tmp/COD-Modern-Warfare-3-SteamRIP.com"
mwiii_inner="$mwiii_outer/Call of Duty - Modern Warfare III"
mkdir -p "$mwiii_inner/sp23/steam_settings" "$mwiii_inner/cod23" "$mwiii_inner/steam_settings"
make_pe64 "$mwiii_inner/sp23/sp23-cod.exe"
make_pe64 "$mwiii_inner/cod23-cod.exe"
printf 'driver' > "$mwiii_inner/Randgrid.sys"
printf '\0atvi-sigrun_sr_offline\0bootstrapper\0' > "$mwiii_inner/bootstrap.data.bin"
printf '\0atvi-sigrun_sr_offline\0bootstrapper\0' > "$mwiii_inner/sp23/bootstrap.data.bin"
printf '@echo off\r\nset DRIVERNAME=atvi-sigrun_sr_offline\r\nset EXENAME=sp23-cod.exe\r\nbootstrapper.exe %%EXENAME%%\r\n' > "$mwiii_inner/!start_sp23.bat"
printf '@echo off\r\nset DRIVERNAME=atvi-sigrun_sr_offline\r\nset EXENAME=cod23-cod.exe\r\nbootstrapper.exe %%EXENAME%%\r\n' > "$mwiii_inner/!start_cod23.bat"
printf 'english\r\nspanish\r\njapanese\r\n' > "$mwiii_inner/steam_settings/supported_languages.txt"
printf 'english\r\nspanish\r\njapanese\r\n' > "$mwiii_inner/sp23/steam_settings/supported_languages.txt"
printf '[user::general]\r\naccount_name=Player\r\naccount_steamid=76561197960287930\r\nlanguage=english\r\n\r\n[user::saves]\r\nlocal_save_path=./local_saves\r\n' > "$mwiii_inner/steam_settings/configs.user.ini"
printf '[user::general]\r\naccount_name=Player\r\naccount_steamid=76561197960287930\r\nlanguage=japanese\r\n\r\n[user::saves]\r\nlocal_save_path=./local_saves\r\n' > "$mwiii_inner/sp23/steam_settings/configs.user.ini"

# MWIII_LANGUAGE=keep preserves existing language=japanese untouched
: > "$events"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_outer" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  MWIII_LANGUAGE=keep /bin/bash "$kit/launch.sh" own mwiii-sp > "$tmp/mwiii_lang_keep.out" 2>&1 || {
    cat "$tmp/mwiii_lang_keep.out"; fail "MWIII_LANGUAGE=keep launch failed"
  }
tr -d '\r' < "$mwiii_inner/sp23/steam_settings/configs.user.ini" | grep -Fxq 'language=japanese' || \
  fail "MWIII_LANGUAGE=keep mutated sp23/steam_settings/configs.user.ini"

# Outer folder + own mwiii-sp -> auto-steps into inner folder, enforces default English, and launches sp23/sp23-cod.exe
: > "$events"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_outer" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwiii-sp > "$tmp/mwiii_sp.out" 2>&1 || {
    cat "$tmp/mwiii_sp.out"; fail "MWIII own mwiii-sp launch failed"
  }
tr -d '\r' < "$mwiii_inner/sp23/steam_settings/configs.user.ini" | grep -Fxq 'language=english' || \
  fail "MWIII default launch did not switch sp23/steam_settings/configs.user.ini to language=english"
tr -d '\r' < "$mwiii_inner/sp23/steam_settings/configs.user.ini" | grep -Fxq 'local_save_path=./local_saves' || \
  fail "MWIII language update dropped local_save_path"
LC_ALL=C grep -q $'\r' "$mwiii_inner/sp23/steam_settings/configs.user.ini" || \
  fail "MWIII language update dropped CRLF line endings"

# Custom supported override MWIII_LANGUAGE=spanish works; unsupported MWIII_LANGUAGE=klingon is safely ignored
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_outer" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  MWIII_LANGUAGE=spanish /bin/bash "$kit/launch.sh" own mwiii-sp > "$tmp/mwiii_lang_es.out" 2>&1 || {
    cat "$tmp/mwiii_lang_es.out"; fail "MWIII_LANGUAGE=spanish launch failed"
  }
tr -d '\r' < "$mwiii_inner/sp23/steam_settings/configs.user.ini" | grep -Fxq 'language=spanish' || \
  fail "MWIII_LANGUAGE=spanish did not apply"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_outer" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  MWIII_LANGUAGE=klingon /bin/bash "$kit/launch.sh" own mwiii-sp > "$tmp/mwiii_lang_bad.out" 2>&1 || {
    cat "$tmp/mwiii_lang_bad.out"; fail "MWIII unsupported language launch failed"
  }
tr -d '\r' < "$mwiii_inner/sp23/steam_settings/configs.user.ini" | grep -Fxq 'language=spanish' || \
  fail "MWIII unsupported language overwrote configs.user.ini"

# Symlink guard: symlinked configs.user.ini pointing outside is never modified
outside_ini="$tmp/outside_configs.user.ini"
printf '[user::general]\nlanguage=japanese\n' > "$outside_ini"
ln -sfn "$outside_ini" "$mwiii_inner/sp23/steam_settings/configs.user.ini"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_outer" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwiii-sp > "$tmp/mwiii_lang_sym.out" 2>&1 || {
    cat "$tmp/mwiii_lang_sym.out"; fail "MWIII symlinked configs.user.ini launch failed"
  }
grep -Fxq 'language=japanese' "$outside_ini" || fail "iw_ensure_mwiii_language followed symlink outside game folder!"
rm -f "$mwiii_inner/sp23/steam_settings/configs.user.ini"
# Case-insensitive key handling: uppercase Language=japanese must be replaced cleanly without duplicates
printf '[user::general]\r\naccount_name=Player\r\nLanguage=japanese\r\n' > "$mwiii_inner/sp23/steam_settings/configs.user.ini"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_outer" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwiii-sp > "$tmp/mwiii_lang_ci.out" 2>&1 || {
    cat "$tmp/mwiii_lang_ci.out"; fail "MWIII uppercase Language= launch failed"
  }
tr -d '\r' < "$mwiii_inner/sp23/steam_settings/configs.user.ini" | grep -Fxq 'language=english' || \
  fail "iw_ensure_mwiii_language failed on uppercase Language=japanese"
[ "$(tr -d '\r' < "$mwiii_inner/sp23/steam_settings/configs.user.ini" | grep -Eic '^[[:space:]]*language[[:space:]]*=')" = "1" ] || \
  fail "iw_ensure_mwiii_language left duplicate language= lines after uppercase key!"

mwiii_sp_line=$(grep 'args=C:\\mwiii\\sp23\\sp23-cod\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" | tail -n 1 || true)
[ -n "$mwiii_sp_line" ] || fail "mwiii-sp did not launch sp23-cod.exe with bootstrapper arg:\n$(cat "$events")"
grep -q 'args=sc stop atvi-sigrun_sr_offline' "$events" || fail "mwiii-sp did not manage atvi-sigrun_sr_offline"

# own mwiii-mp -> launches cod23-cod.exe WITH mandatory hdeyguxs3zaumvlgvybm2vyc arg & atvi-sigrun_sr_offline
: > "$events"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_outer" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_mp.out" 2>&1 || {
    cat "$tmp/mwiii_mp.out"; fail "MWIII own mwiii-mp launch failed"
  }
mwiii_mp_line=$(grep 'args=C:\\mwiii\\cod23-cod\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" || true)
[ -n "$mwiii_mp_line" ] || fail "mwiii-mp did not launch cod23-cod.exe with bootstrapper arg:\n$(cat "$events")"
echo "$mwiii_mp_line" | grep -Fq "ca_exe=sp23-cod.exe,cod23-cod.exe,cod.exe|" || fail "mwiii-mp missing SIL_CROSSARCH_EXE"
echo "$mwiii_mp_line" | grep -Fq "libbo6-crossarch-arm64.dylib" || fail "mwiii-mp missing CrossArch VMProtect interposer"
if echo "$mwiii_mp_line" | grep -q 'libdx12-reflex-sleep-arm64\.dylib'; then
  fail "Inv #13 violation on mwiii-mp: $mwiii_mp_line"
fi
grep -q 'args=sc stop atvi-sigrun_sr_offline' "$events" || fail "mwiii-mp did not manage atvi-sigrun_sr_offline"

# Remove .bat files -> verify bootstrap.data.bin still resolves atvi-sigrun_sr_offline cleanly
rm -f "$mwiii_inner/!start_sp23.bat" "$mwiii_inner/!start_cod23.bat"
: > "$events"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_inner" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_nobat.out" 2>&1 || {
    cat "$tmp/mwiii_nobat.out"; fail "MWIII bat-less launch failed"
  }
grep -q 'args=sc stop atvi-sigrun_sr_offline' "$events" || fail "bootstrap.data.bin fallback missed atvi-sigrun_sr_offline"

# Opt-out MWIII_CROSSARCH_NOP=0 -> omits libbo6-crossarch-arm64 and restores standalone libdx12-reflex-sleep-arm64
: > "$events"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_inner" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  MWIII_CROSSARCH_NOP=0 /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_nonop.out" 2>&1 || {
    cat "$tmp/mwiii_nonop.out"; fail "MWIII_CROSSARCH_NOP=0 opt-out failed"
  }
mwiii_nonop_line=$(grep 'args=C:\\mwiii\\cod23-cod\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" || true)
echo "$mwiii_nonop_line" | grep -Fq "libdx12-reflex-sleep-arm64.dylib" || fail "MWIII_CROSSARCH_NOP=0 did not restore standalone Reflex dylib: $mwiii_nonop_line"
if echo "$mwiii_nonop_line" | grep -q 'libbo6-crossarch-arm64\.dylib'; then
  fail "MWIII_CROSSARCH_NOP=0 still loaded libbo6-crossarch-arm64: $mwiii_nonop_line"
fi

# Verify M1 (chip_gen=1) vs M5 (chip_gen=5) full-stage NaN Guard + RTZ + RGB32 defaults & explicit opt-outs on MWIII
: > "$events"
PATH="$mock_m1:$nopy:$PATH" OWN_MWIII_DIR="$mwiii_inner" MWIII_OS_VERSION="27.3" MWIII_OS_BUILD="26C62" MWIII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_m1.out" 2>&1 || {
    cat "$tmp/mwiii_m1.out"; fail "MWIII mocked M1 launch failed"
  }
mwiii_m1_line=$(grep 'args=C:\\mwiii\\cod23-cod\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" | tail -n 1 || true)
echo "$mwiii_m1_line" | grep -Fq "nan=1,1|" || fail "MWIII M1 must default nan=1,1: $mwiii_m1_line"
echo "$mwiii_m1_line" | grep -Fq "snm=<unset>|" || fail "MWIII M1 must leave SIL_SAMPLE_NAN_STAGE_MASK unset (full-stage Apple guard): $mwiii_m1_line"
echo "$mwiii_m1_line" | grep -Fq "rgb32=1|rtz=1|" || fail "MWIII M1 must default rgb32=1 rtz=1: $mwiii_m1_line"
echo "$mwiii_m1_line" | grep -Fq "cache=io.siliconium.mwiii.crossarch.mtl1.bc1.nan11.sbm100.coh100.rgb1.rtz1.ffn1.ovMWIIInativeopt_123ece.g40b4.os26C62|" || \
  fail "MWIII M1 cache suffix wrong: $mwiii_m1_line"

: > "$events"
PATH="$mock_m5:$nopy:$PATH" OWN_MWIII_DIR="$mwiii_inner" MWIII_OS_VERSION="27.3" MWIII_OS_BUILD="26C62" MWIII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_m5.out" 2>&1 || {
    cat "$tmp/mwiii_m5.out"; fail "MWIII mocked M5 launch failed"
  }
mwiii_m5_line=$(grep 'args=C:\\mwiii\\cod23-cod\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" | tail -n 1 || true)
echo "$mwiii_m5_line" | grep -Fq "nan=1,1|" || fail "MWIII M5 must default nan=1,1: $mwiii_m5_line"
echo "$mwiii_m5_line" | grep -Fq "snm=<unset>|" || fail "MWIII M5 must leave SIL_SAMPLE_NAN_STAGE_MASK unset: $mwiii_m5_line"
echo "$mwiii_m5_line" | grep -Fq "rgb32=1|rtz=1|" || fail "MWIII M5 must default rgb32=1 rtz=1: $mwiii_m5_line"
echo "$mwiii_m5_line" | grep -Fq "cache=io.siliconium.mwiii.crossarch.mtl1.bc1.nan11.sbm100.coh100.rgb1.rtz1.ffn1.ovMWIIInativeopt_123ece.g40b4.os26C62|" || \
  fail "MWIII M5 cache suffix wrong (must omit .snm): $mwiii_m5_line"

: > "$events"
PATH="$mock_m1:$nopy:$PATH" OWN_MWIII_DIR="$mwiii_inner" MWIII_OS_VERSION="27.3" MWIII_OS_BUILD="26C62" MWIII_SC_POLL_DELAY=0.01 \
  MWIII_D3DM_FORCE_RTZ_TEXWRITE=0 MWIII_D3DM_RGB32_TYPED_BUFFERS=0 MWIII_SAMPLE_NAN_STAGE_MASK=off SIL_SAMPLE_NAN_STAGE_MASK=0x100 \
  /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_optout.out" 2>&1 || {
    cat "$tmp/mwiii_optout.out"; fail "MWIII RTZ/RGB32/SNM opt-out launch failed"
  }
mwiii_optout_line=$(grep 'args=C:\\mwiii\\cod23-cod\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" | tail -n 1 || true)
echo "$mwiii_optout_line" | grep -Fq "snm=<unset>|" || fail "MWIII_SAMPLE_NAN_STAGE_MASK=off did not unset snm: $mwiii_optout_line"
echo "$mwiii_optout_line" | grep -Fq "rgb32=0|rtz=0|" || fail "MWIII RTZ/RGB32 opt-out failed: $mwiii_optout_line"
echo "$mwiii_optout_line" | grep -Fq "cache=io.siliconium.mwiii.crossarch.mtl1.bc1.nan11.sbm100.coh100.rgb0.rtz0.ffn1.ovMWIIInativeopt_123ece.g40b4.os26C62|" || \
  fail "MWIII RTZ/RGB32/SNM opt-out cache suffix wrong: $mwiii_optout_line"

# Verify MWIII_D3DM_FAST_IR=1 isolates .bc0.nan00.coh100.rgb0.rtz0 cache and MWIII_METAL4_OPT=0 fails closed to gotg.exe + nan11 + rgb1 + rtz1
: > "$events"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_inner" MWIII_OS_VERSION="27.3" MWIII_OS_BUILD="26C62" MWIII_SC_POLL_DELAY=0.01 \
  MWIII_D3DM_FAST_IR=1 /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_fastir.out" 2>&1 || {
    cat "$tmp/mwiii_fastir.out"; fail "MWIII_D3DM_FAST_IR=1 launch failed"
  }
mwiii_fastir_line=$(grep 'args=C:\\mwiii\\cod23-cod\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" | tail -n 1 || true)
echo "$mwiii_fastir_line" | grep -Fq "nan=0,0|" || fail "MWIII_D3DM_FAST_IR=1 must set nan=0,0: $mwiii_fastir_line"
echo "$mwiii_fastir_line" | grep -Fq "snm=<unset>|" || fail "MWIII_D3DM_FAST_IR=1 must unset snm: $mwiii_fastir_line"
echo "$mwiii_fastir_line" | grep -Fq "rgb32=0|rtz=0|" || fail "MWIII_D3DM_FAST_IR=1 must set rgb32=0 rtz=0: $mwiii_fastir_line"
echo "$mwiii_fastir_line" | grep -Fq ".bc0.nan00.coh100.rgb0.rtz0.ffn1.ovMWIIInativeopt_123ece.g40b4.os26C62|" || fail "MWIII_D3DM_FAST_IR=1 cache suffix wrong: $mwiii_fastir_line"
: > "$events"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_inner" MWIII_OS_VERSION="27.3" MWIII_OS_BUILD="26C62" MWIII_SC_POLL_DELAY=0.01 \
  MWIII_METAL4_OPT=0 /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_nom4.out" 2>&1 || {
    cat "$tmp/mwiii_nom4.out"; fail "MWIII_METAL4_OPT=0 launch failed"
  }
mwiii_nom4_line=$(grep 'args=C:\\mwiii\\cod23-cod\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" | tail -n 1 || true)
echo "$mwiii_nom4_line" | grep -Fq "exe_ov=gotg.exe|nan=1,1|ffn=<unset>|uat=<unset>|rsc=<unset>|snm=<unset>|srm=<unset>|" || fail "MWIII_METAL4_OPT=0 did not fail closed to gotg.exe: $mwiii_nom4_line"
echo "$mwiii_nom4_line" | grep -Fq "rgb32=1|rtz=1|" || fail "MWIII_METAL4_OPT=0 did not preserve rgb32=1 rtz=1: $mwiii_nom4_line"
echo "$mwiii_nom4_line" | grep -Fq ".bc1.nan11.rgb1.rtz1.g40b4.os26C62|" || fail "MWIII_METAL4_OPT=0 did not fail closed to .nan11.rgb1.rtz1 without .ov/.ffn/.coh/.snm: $mwiii_nom4_line"

# Regression #1: missing libdx12-metal4-opt-arm64.dylib fails closed to gotg.exe + nan11 + rgb1 + rtz1 with zero poisoned m4opt cache tags
mv "$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib" "$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib.bak"
: > "$events"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_inner" MWIII_OS_VERSION="27.3" MWIII_OS_BUILD="26C62" MWIII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_missing_m4.out" 2>&1 || {
    mv "$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib.bak" "$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
    cat "$tmp/mwiii_missing_m4.out"; fail "MWIII missing m4opt dylib launch failed"
  }
mv "$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib.bak" "$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
mwiii_missing_m4_line=$(grep 'args=C:\\mwiii\\cod23-cod\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" | tail -n 1 || true)
echo "$mwiii_missing_m4_line" | grep -Fq "exe_ov=gotg.exe|nan=1,1|ffn=<unset>|uat=<unset>|rsc=<unset>|snm=<unset>|srm=<unset>|" || \
  fail "missing m4opt dylib did not fail closed to gotg.exe + unset SIL_* vars: $mwiii_missing_m4_line"
echo "$mwiii_missing_m4_line" | grep -Fq "rgb32=1|rtz=1|" || \
  fail "missing m4opt dylib did not keep rgb32=1 rtz=1: $mwiii_missing_m4_line"
echo "$mwiii_missing_m4_line" | grep -Fq "vram=<unset>|fake_vram=<unset>|" || \
  fail "missing m4opt dylib still exported SIL_VRAM_BUDGET_MB: $mwiii_missing_m4_line"
echo "$mwiii_missing_m4_line" | grep -Fq "cache=io.siliconium.mwiii.crossarch.mtl1.bc1.nan11.rgb1.rtz1.g40b4.os26C62|" || \
  fail "missing m4opt dylib poisoned cache suffix or omitted nan11/rgb1/rtz1 fallback: $mwiii_missing_m4_line"

# Regression #2: MWIII-native-opt with all m4opt IR flags disabled NEVER collides cache suffix with MWIII_METAL4_OPT=0 (gotg.exe)
: > "$events"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_inner" MWIII_OS_VERSION="27.3" MWIII_OS_BUILD="26C62" MWIII_SC_POLL_DELAY=0.01 \
  MWIII_METAL4_OPT=1 MWIII_STAGE_BC=0 MWIII_IR_COHERENT_MASK=off MWIII_IR_FLUSH_FRAG_NAN=off \
  MWIII_SAMPLE_NAN_STAGE_MASK=off MWIII_D3DM_SAMPLE_NAN_TO_ZERO=1 MWIII_D3DM_FLUSH_POS_INF_TO_NAN=1 \
  /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_ov_nocollide.out" 2>&1 || {
    cat "$tmp/mwiii_ov_nocollide.out"; fail "MWIII ov non-collision launch failed"
  }
mwiii_ov_line=$(grep 'args=C:\\mwiii\\cod23-cod\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" | tail -n 1 || true)
mwiii_nom4_cache=$(printf '%s\n' "$mwiii_nom4_line" | sed -nE 's/.*\|cache=([^|]+)\|.*/\1/p')
mwiii_ov_cache=$(printf '%s\n' "$mwiii_ov_line" | sed -nE 's/.*\|cache=([^|]+)\|.*/\1/p')
[ -n "$mwiii_nom4_cache" ] && [ -n "$mwiii_ov_cache" ] && [ "$mwiii_nom4_cache" != "$mwiii_ov_cache" ] || \
  fail "shader cache collision between gotg.exe ($mwiii_nom4_cache) and MWIII-native-opt ($mwiii_ov_cache)!"
echo "$mwiii_ov_cache" | grep -Fq ".ovMWIIInativeopt_123ece." || fail "MWIII-native-opt missing .ov tag: $mwiii_ov_cache"

# Regression #3: iw_service_ready does NOT update .sil-driver-path on failed sc config (even if old binPath still reaches RUNNING) or already-RUNNING stale stamp, and retries sc config next run
printf 'other-svc|C:\\mwiii\\Old.sys\n' > "$SIL_HOME/prefix-mwiii-crossarch/.sil-driver-path"
: > "$events"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_inner" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.005 \
  /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_sc_running_stale.out" 2>&1 || {
    cat "$tmp/mwiii_sc_running_stale.out"; fail "MWIII already-running stale stamp launch failed"
  }
grep -Fxq 'other-svc|C:\mwiii\Old.sys' "$SIL_HOME/prefix-mwiii-crossarch/.sil-driver-path" || \
  fail "iw_service_ready overwrote existing stale .sil-driver-path during RUNNING fast-path!"
rm -f "$tmp/sc-state"
: > "$events"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_inner" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.005 \
  TEST_SC_INIT_STOPPED=1 TEST_SC_FAIL_CONFIG=1 TEST_SC_STATE_FILE="$tmp/sc-state" \
  /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_sc_fail.out" 2>&1 || {
    cat "$tmp/mwiii_sc_fail.out"; fail "MWIII failed sc config launch failed"
  }
grep -q 'args=sc config atvi-sigrun_sr_offline binPath= C:\\mwiii\\Randgrid.sys' "$events" || \
  fail "iw_service_ready did not attempt sc config on mismatched .sil-driver-path"
grep -Fxq 'other-svc|C:\mwiii\Old.sys' "$SIL_HOME/prefix-mwiii-crossarch/.sil-driver-path" || \
  fail "iw_service_ready overwrote .sil-driver-path despite failed sc config when old service started!"
# Next launch with working sc config retries sc config and persists updated svc|win_path; warm STOPPED launch then skips sc config
: > "$events"
rm -f "$tmp/sc-state"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_inner" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.005 \
  TEST_SC_INIT_STOPPED=1 TEST_SC_STATE_FILE="$tmp/sc-state" \
  /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_sc_retry.out" 2>&1 || {
    cat "$tmp/mwiii_sc_retry.out"; fail "MWIII sc config retry launch failed"
  }
grep -q 'args=sc config atvi-sigrun_sr_offline binPath= C:\\mwiii\\Randgrid.sys' "$events" || \
  fail "iw_service_ready suppressed sc config retry after prior failure!"
grep -Fxq 'atvi-sigrun_sr_offline|C:\mwiii\Randgrid.sys' "$SIL_HOME/prefix-mwiii-crossarch/.sil-driver-path" || \
  fail "iw_service_ready did not persist .sil-driver-path after successful sc config + RUNNING"
: > "$events"
rm -f "$tmp/sc-state"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_inner" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.005 \
  TEST_SC_INIT_STOPPED=1 TEST_SC_STATE_FILE="$tmp/sc-state" \
  /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_sc_warm.out" 2>&1 || {
    cat "$tmp/mwiii_sc_warm.out"; fail "MWIII warm stopped sc launch failed"
  }
if grep -q 'args=sc config atvi-sigrun_sr_offline' "$events"; then
  fail "iw_service_ready ran redundant sc config on warm stopped launch with matching svc|win_path"
fi
# Rank 1 startup fast-path verification:
# - Pre-launch skipped iw_stop_wineserver when no server was alive (first WINESERVER event is -p60, never -k)
# - Cold-started fresh_server=1 with matching .sil-driver-path skipped initial sc query and jumped straight to sc start
first_ws_ev=$(grep '^WINESERVER|' "$events" | head -n 1 || true)
echo "$first_ws_ev" | grep -Fq "args=-p60" || fail "warm launch ran redundant pre-launch wineserver -k when no server was alive: $first_ws_ev"
first_sc_ev=$(grep '|args=sc ' "$events" | head -n 1 || true)
echo "$first_sc_ev" | grep -Fq "|args=sc start atvi-sigrun_sr_offline" || \
  fail "cold-started fresh_server=1 with matching .sil-driver-path did not jump straight to sc start: $first_sc_ev"
# When TEST_WINESERVER_ALIVE=1 simulates a live prefix wineserver, pre-launch stops it before -p60
: > "$events"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_inner" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.005 \
  TEST_WINESERVER_ALIVE=1 /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_ws_alive.out" 2>&1 || {
    cat "$tmp/mwiii_ws_alive.out"; fail "MWIII TEST_WINESERVER_ALIVE=1 launch failed"
  }
first_ws_alive=$(grep '^WINESERVER|' "$events" | head -n 1 || true)
echo "$first_ws_alive" | grep -Fq "args=-k" || fail "TEST_WINESERVER_ALIVE=1 did not stop live prefix wineserver before -p60: $first_ws_alive"

# Regression #4: missing nvngx-on-metalfx.dll disables D3DM_ENABLE_METALFX BEFORE iw_crossarch_metal exports SIL_MTLFX_REACTIVE_MODE or suppresses libxess
cp "$SIL_HOME/cache/mwiii-crossarch-engine/.sil-mwiii-ca-sig" "$tmp/mwiii-ca-sig.bak"
mv "$gptk/wine/aarch64-windows/nvngx-on-metalfx.dll" "$gptk/wine/aarch64-windows/nvngx-on-metalfx.dll.bak"
{
  printf 'mwiii-ca-v1\n%s\n' "8c201d6b3f7967790c528579186efd4633e526f759dd956a9ab04cc3514352f9"
  cat "$gptk/VERSION"
  for f in "$kit/payload/bo7/crossarch-overlay.tar.xz" \
           "$gptk/external/libd3dshared.dylib" \
           "$gptk/wine/aarch64-unix/libcrossarchitecture.so" \
           "$gptk/wine/aarch64-windows/libcrossarchitecture.dll" \
           "$gptk/wine/aarch64-windows/dxgi.dll" \
           "$gptk/wine/aarch64-windows/d3d12core.dll" \
           "$gptk/wine/aarch64-windows/d3d12.dll" \
           "$gptk/CrossArchitecture.framework/CrossArchitecture"; do
    /usr/bin/openssl dgst -sha256 -r "$f" | LC_ALL=C /usr/bin/sed 's/ \*/  /'
  done
} | /usr/bin/openssl dgst -sha256 -r | awk '{print $1}' > "$SIL_HOME/cache/mwiii-crossarch-engine/.sil-mwiii-ca-sig"
: > "$events"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_inner" MWIII_OS_VERSION="27.3" MWIII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_nomfx.out" 2>&1 || {
    mv "$gptk/wine/aarch64-windows/nvngx-on-metalfx.dll.bak" "$gptk/wine/aarch64-windows/nvngx-on-metalfx.dll"
    mv "$tmp/mwiii-ca-sig.bak" "$SIL_HOME/cache/mwiii-crossarch-engine/.sil-mwiii-ca-sig"
    cat "$tmp/mwiii_nomfx.out"; fail "MWIII missing nvngx-on-metalfx.dll launch failed"
  }
mv "$gptk/wine/aarch64-windows/nvngx-on-metalfx.dll.bak" "$gptk/wine/aarch64-windows/nvngx-on-metalfx.dll"
mv "$tmp/mwiii-ca-sig.bak" "$SIL_HOME/cache/mwiii-crossarch-engine/.sil-mwiii-ca-sig"
mwiii_nomfx_line=$(grep 'args=C:\\mwiii\\cod23-cod\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" | tail -n 1 || true)
echo "$mwiii_nomfx_line" | grep -Fq "srm=<unset>|" || \
  fail "missing nvngx-on-metalfx.dll still exported SIL_MTLFX_REACTIVE_MODE: $mwiii_nomfx_line"
if echo "$mwiii_nomfx_line" | grep -Fq ";libxess="; then
  fail "missing nvngx-on-metalfx.dll still suppressed libxess despite MetalFX fallback: $mwiii_nomfx_line"
fi

# Missing mode rejection: own mwiii-mp on Campaign-only folder fails with clear message
if OWN_MWIII_DIR="$mwiii_dir" MWIII_OS_VERSION="27.3" /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_nomp.out" 2>&1; then
  fail "own mwiii-mp should fail on Campaign-only folder"
fi
grep -Fq "Multiplayer / Zombies (cod23-cod.exe) was not found" "$tmp/mwiii_nomp.out" || \
  fail "wrong error for missing MP exe:\n$(cat "$tmp/mwiii_nomp.out")"

# Crash handler reaper: scoped strictly to SIL_HOME prefix (never touches unrelated processes)
/usr/bin/python3 -I -c 'import time; time.sleep(30)' "$SIL_HOME/prefix-mwiii-crossarch/drive_c/mwiii/CrashLogsGenerator.exe" &
fake_crash_pid=$!
/usr/bin/python3 -I -c 'import time; time.sleep(30)' "/tmp/unrelated-prefix/CrashLogsGenerator.exe" &
unrel_crash_pid=$!
sleep 0.1
/bin/bash "$kit/launch.sh" stop mwiii
sleep 0.2
if kill -0 "$fake_crash_pid" 2>/dev/null; then
  kill -9 "$fake_crash_pid" 2>/dev/null || true
  kill -9 "$unrel_crash_pid" 2>/dev/null || true
  fail "iw_reap_crash_handlers did not reap prefix-scoped CrashLogsGenerator.exe"
fi
if ! kill -0 "$unrel_crash_pid" 2>/dev/null; then
  fail "iw_reap_crash_handlers killed unrelated CrashLogsGenerator.exe outside SIL_HOME!"
fi
kill -TERM "$unrel_crash_pid" 2>/dev/null || true
wait "$unrel_crash_pid" 2>/dev/null || true
pass "MWIII CrossArch E2E (dual SP/MP modes, outer wrapper step-into, atvi-sigrun_sr_offline, bootstrapper arg, VMProtect CrossArch shim + Inv #13, crash handler reap)"

# 5. Vanguard: 100% Native ARM64 CrossArchitecture default on macOS 27+ (SIL_CROSSARCH_DRV_HOST=1 on
#    atvi-geirdriful, RelayInclude=user32.GetSystemMetrics + lean WINEDEBUG=-all,err+virtual,err+seh,
#    SIL_CROSSARCH_RWX_ELIDE=1, SIL_CROSSARCH_ALIGN_JIT=1, VANGUARD_MSYNC toggleable default=1,
#    MTL_SHADER_CACHE_SIZE=4294967296, pure-AWK options.Vanguard tuning)
#    PLUS explicit VANGUARD_ENGINE=rosetta fallback & SteamRIP CODV/Call of Duty layout + crash handler reap.
vg_outer="$tmp/COD-Vanguard-SteamRIP.com"
vg_codv="$vg_outer/CODV"
vg_inner="$vg_codv/Call of Duty"
mkdir -p "$vg_inner"
make_pe64 "$vg_inner/Vanguard.exe"
printf 'driver' > "$vg_inner/geirdriful.sys"
printf '\0atvi-geirdriful\0bootstrapper\0' > "$vg_inner/bootstrap.data.bin"
printf '[Settings]\nname=SteamRIP\nlanguage=enUS\n' > "$vg_codv/config.ini"
printf '@echo off\r\nsc.exe create atvi-geirdriful type= kernel binPath= "%%~dp0Call of Duty\\geirdriful.sys"\r\n' > "$vg_codv/install.bat"
printf '@echo off\r\ncd /d "%%~dp0Call of Duty"\r\nstart "" bootstrapper.exe Vanguard.exe\r\n' > "$vg_codv/StartGame.bat"

# 5a. Default Vanguard (auto on macOS 27.3) routes 100% to CrossArch + driver-host DR0..DR7 + RelayInclude + Inv #13
#     and keeps Vanguard's default flags & Metal shader cache suffix 100% UNCHANGED!
: > "$events"
PATH="$mock_m1:$nopy:$PATH" OWN_VANGUARD_DIR="$vg_dir" VANGUARD_OS_VERSION="27.3" VANGUARD_OS_BUILD="26C62" VANGUARD_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own vanguard-play > "$tmp/vg_ca.out" 2>&1 || {
    cat "$tmp/vg_ca.out"; fail "Vanguard default CrossArch launch failed"
  }
vg_line=$(grep 'args=C:\\vanguard\\_retail_\\Vanguard\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" || true)
[ -n "$vg_line" ] || fail "Vanguard default CrossArch did not launch _retail_/Vanguard.exe with bootstrapper arg:\n$(cat "$events")"
echo "$vg_line" | grep -Fq "pfx=$SIL_HOME/prefix-vanguard-crossarch|" || fail "Vanguard auto should default to prefix-vanguard-crossarch: $vg_line"
echo "$vg_line" | grep -Fq "ca_exe=Vanguard.exe|" || fail "wrong Vanguard SIL_CROSSARCH_EXE: $vg_line"
echo "$vg_line" | grep -Fq "rwx_elide=1|" || fail "Vanguard CrossArch missing SIL_CROSSARCH_RWX_ELIDE=1: $vg_line"
echo "$vg_line" | grep -Fq "exe_ov=gotg.exe|nan=1,1|ffn=<unset>|uat=<unset>|rsc=<unset>|snm=<unset>|srm=0|" || \
  fail "Vanguard default IR/NaN/SNM/FFN/SRM flags changed unexpectedly: $vg_line"
echo "$vg_line" | grep -Fq "coh=<unset>|rgb32=<unset>|rtz=<unset>|" || \
  fail "Vanguard default coh/rgb32/rtz flags changed unexpectedly: $vg_line"
echo "$vg_line" | grep -Fq "cache=io.siliconium.vanguard.crossarch.mtl1.bc1.nan11.sbm100.g40b4.os26C62|" || \
  fail "Vanguard default cache suffix changed unexpectedly: $vg_line"
echo "$vg_line" | grep -Fq "winedebug=-all,err+virtual,err+seh|" || fail "Vanguard CrossArch missing lean WINEDEBUG=-all,err+virtual,err+seh: $vg_line"
echo "$vg_line" | grep -Fq "msync=1|esync=1|" || fail "Vanguard CrossArch missing default msync=1/esync=1: $vg_line"
echo "$vg_line" | grep -Fq "mtl_cache=4294967296|" || fail "Vanguard CrossArch missing MTL_SHADER_CACHE_SIZE=4294967296: $vg_line"
echo "$vg_line" | grep -Fq "libbo6-crossarch-arm64.dylib" || fail "Vanguard missing CrossArch Arxan/Themida interposer: $vg_line"
echo "$vg_line" | grep -Fq "libdx12-metal4-opt-arm64.dylib" || fail "Vanguard CrossArch missing metal4-opt dylib: $vg_line"
if echo "$vg_line" | grep -q 'libdx12-reflex-sleep-arm64\.dylib'; then
  fail "Inv #13 violation on Vanguard CrossArch: $vg_line"
fi
echo "$vg_line" | grep -Fq "ds_exe=Vanguard.exe|" || fail "wrong Vanguard SIL_DIRECT_SCANOUT_EXE"
echo "$vg_line" | grep -Fq "sc_exe=Vanguard.exe|" || fail "wrong Vanguard SIL_MTL_CACHE_EXE"
vg_sc_line=$(grep 'args=sc query atvi-brynhildr' "$events" | head -n 1 || true)
echo "$vg_sc_line" | grep -Fq "drv_host=1|" || fail "Vanguard CrossArch sc service start missing SIL_CROSSARCH_DRV_HOST=1: $vg_sc_line"
echo "$vg_sc_line" | grep -Fq "libbo6-crossarch-arm64.dylib" || fail "Vanguard CrossArch sc service start missing libbo6-crossarch-arm64.dylib: $vg_sc_line"
grep -Fq '"RelayInclude"="user32.GetSystemMetrics"' "$SIL_HOME/prefix-vanguard-crossarch/drive_c/last-reg.snap" || \
  fail "Vanguard CrossArch registry missing RelayInclude=user32.GetSystemMetrics"
grep -Fq '@="libcrossarchitecture.dll"' "$SIL_HOME/prefix-vanguard-crossarch/drive_c/last-reg.snap" || \
  fail "Vanguard CrossArch registry missing Wow64 libcrossarchitecture.dll"
grep -q 'args=sc stop atvi-brynhildr' "$events" || fail "Vanguard brynhildr.sys service not stopped"

# All 3 SteamRIP folder picks default to CrossArch + preserve ../config.ini + VANGUARD_MSYNC=0 toggle works
for pick in "$vg_outer" "$vg_codv" "$vg_inner"; do
  : > "$events"
  PATH="$nopy:$PATH" OWN_VANGUARD_DIR="$pick" VANGUARD_OS_VERSION="27.3" VANGUARD_SC_POLL_DELAY=0.01 \
    /bin/bash "$kit/launch.sh" own vanguard-play > "$tmp/vg_rip.out" 2>&1 || {
      cat "$tmp/vg_rip.out"; fail "Vanguard default CrossArch launch failed from $pick"
    }
  vg_rip_line=$(grep 'args=C:\\vanguard\\Call of Duty\\Vanguard\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" || true)
  [ -n "$vg_rip_line" ] || fail "Vanguard from $pick did not launch C:\\vanguard\\Call of Duty\\Vanguard.exe:\n$(cat "$events")"
  echo "$vg_rip_line" | grep -Fq "pfx=$SIL_HOME/prefix-vanguard-crossarch|" || fail "Vanguard auto from $pick did not default to CrossArch: $vg_rip_line"
  if echo "$vg_rip_line" | grep -q 'libmw19-'; then fail "libmw19 leaked into Vanguard CrossArch!"; fi
  [ "$SIL_HOME/prefix-vanguard-crossarch/drive_c/vanguard" -ef "$vg_codv" ] || \
    fail "C:\\vanguard symlink from $pick did not point to CODV/ (needed for ../config.ini)!"
  [ -f "$SIL_HOME/prefix-vanguard-crossarch/drive_c/vanguard/config.ini" ] || fail "config.ini unreachable via C:\\vanguard"
  vg_geir_sc=$(grep 'args=sc query atvi-geirdriful' "$events" | head -n 1 || true)
  echo "$vg_geir_sc" | grep -Fq "drv_host=1|" || fail "Vanguard atvi-geirdriful missing SIL_CROSSARCH_DRV_HOST=1: $vg_geir_sc"
  grep -q 'args=sc stop atvi-geirdriful' "$events" || fail "Vanguard from $pick did not manage atvi-geirdriful"
done

# Toggle VANGUARD_MSYNC=0 on CrossArch + opt-out VANGUARD_CROSSARCH_NOP=0 restores standalone Reflex dylib
: > "$events"
PATH="$nopy:$PATH" OWN_VANGUARD_DIR="$vg_codv" VANGUARD_OS_VERSION="27.3" VANGUARD_SC_POLL_DELAY=0.01 \
  VANGUARD_MSYNC=0 VANGUARD_CROSSARCH_NOP=0 /bin/bash "$kit/launch.sh" own vanguard-play > "$tmp/vg_nonop.out" 2>&1 || {
    cat "$tmp/vg_nonop.out"; fail "Vanguard CrossArch MSYNC=0 / CROSSARCH_NOP=0 failed"
  }
vg_nonop_line=$(grep 'args=C:\\vanguard\\Call of Duty\\Vanguard\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" || true)
echo "$vg_nonop_line" | grep -Fq "msync=0|esync=1|" || fail "VANGUARD_MSYNC=0 did not disable msync on CrossArch: $vg_nonop_line"
echo "$vg_nonop_line" | grep -Fq "libdx12-reflex-sleep-arm64.dylib" || fail "VANGUARD_CROSSARCH_NOP=0 missing standalone Reflex"
if echo "$vg_nonop_line" | grep -q 'libbo6-crossarch-arm64\.dylib'; then fail "VANGUARD_CROSSARCH_NOP=0 still loaded libbo6-crossarch-arm64"; fi

# Remove .bat files -> bootstrap.data.bin fallback still detects atvi-geirdriful cleanly on CrossArch
rm -f "$vg_codv/install.bat" "$vg_codv/StartGame.bat"
: > "$events"
PATH="$nopy:$PATH" OWN_VANGUARD_DIR="$vg_codv" VANGUARD_OS_VERSION="27.3" VANGUARD_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own vanguard-play > "$tmp/vg_nobat.out" 2>&1 || {
    cat "$tmp/vg_nobat.out"; fail "Vanguard bat-less CrossArch launch failed"
  }
grep -q 'args=sc stop atvi-geirdriful' "$events" || fail "Vanguard bootstrap.data.bin fallback missed atvi-geirdriful"

# 5b. Vanguard options.Vanguard pure-AWK one-time tuning on CrossArch + VANGUARD_PERF_TUNE=0 opt-out + idempotency
vg_players="$SIL_HOME/prefix-vanguard-crossarch/drive_c/users/player/Documents/Call of Duty Vanguard/players"
mkdir -p "$vg_players"
vg_cfg="$vg_players/options.Vanguard"
cat > "$vg_cfg" <<'VGCFG'
VideoMemoryScale = "0.85" // 0 to 2
RendererWorkerCount = "8" // -1 to 16
ElevatedPriority = "1" // 0 or 1
DisplayMode = "Fullscreen" //  Windowed, Fullscreen, Fullscreen borderless window, or Fullscreen borderless extended window
PreferredDisplayMode = "1" // 1 to 3
ResolutionMultiplier = "83" // 0 to 200
NvidiaReflex = "Enabled" //  Disabled, Enabled, or Enabled + boost
Tessellation = "1_Near" //  0_Off, 1_Near, or 2_All
SubdivisionLevel = "2" // 0 to 8
VolumetricQuality = "QUALITY_MEDIUM" //  QUALITY_LOW, QUALITY_MEDIUM, or QUALITY_HIGH
ParticleQualityLevel = "medium" //  very low, low, medium, or high
ParticleLighting = "4" // 0 to 5
VirtualTexturingLargeMemoryMode = "1" // 0 or 1
ScreenSpaceShadowQuality = "Low" //  Off, Low, or High
ShadowMapResolution = "Normal    (512 / 1024)" //  Normal
SpotCacheSize = "3" // 0 to 3
AATechniquePreferred = "SMAA T2x" //  SMAA T2x, Filmic SMAA T2x, or DLSS
DLSSPerfMode = "Maximum Quality" //  Ultra Performance, Maximum Performance, Balanced, or Maximum Quality
SkipIntro = "0" // 0 or 1
CapFps = "0" // 0 or 1
MaxFpsInMenu = "120" // 30 to 335
MaxFpsOutOfFocus = "30" // 5 to 335
VGCFG
rm -f "$vg_players/.sil-vanguard-tune-v3"
PATH="$nopy:$PATH" OWN_VANGUARD_DIR="$vg_codv" VANGUARD_OS_VERSION="27.3" VANGUARD_SC_POLL_DELAY=0.01 \
  VANGUARD_PERF_TUNE=0 /bin/bash "$kit/launch.sh" own vanguard-play > "$tmp/vg_notune.out" 2>&1 || {
    cat "$tmp/vg_notune.out"; fail "VANGUARD_PERF_TUNE=0 launch failed"
  }
grep -Fq 'DisplayMode = "Fullscreen"' "$vg_cfg" || fail "VANGUARD_PERF_TUNE=0 mutated DisplayMode"
[ ! -f "$vg_players/.sil-vanguard-tune-v3" ] || fail "VANGUARD_PERF_TUNE=0 created tune stamp"
PATH="$nopy:$PATH" OWN_VANGUARD_DIR="$vg_codv" VANGUARD_OS_VERSION="27.3" VANGUARD_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own vanguard-play > "$tmp/vg_tune.out" 2>&1 || {
    cat "$tmp/vg_tune.out"; fail "Vanguard perf-tune launch failed"
  }
grep -Fq 'DisplayMode = "Fullscreen borderless window"' "$vg_cfg" || fail "Vanguard tune missed borderless DisplayMode"
grep -Fq 'PreferredDisplayMode = "2"' "$vg_cfg" || fail "Vanguard tune missed PreferredDisplayMode=2"
grep -Fq 'CapFps = "1"' "$vg_cfg" || fail "Vanguard tune missed CapFps=1"
grep -Fq 'MaxFpsInMenu = "60"' "$vg_cfg" || fail "Vanguard tune missed MaxFpsInMenu=60"
grep -Fq 'MaxFpsOutOfFocus = "5"' "$vg_cfg" || fail "Vanguard tune missed MaxFpsOutOfFocus=5"
grep -Fq 'Tessellation = "0_Off"' "$vg_cfg" || fail "Vanguard tune missed Tessellation=0_Off"
grep -Fq 'SubdivisionLevel = "0"' "$vg_cfg" || fail "Vanguard tune missed SubdivisionLevel=0"
grep -Fq 'AATechniquePreferred = "DLSS"' "$vg_cfg" || fail "Vanguard tune missed DLSS"
grep -Fq 'ResolutionMultiplier = "100"' "$vg_cfg" || fail "Vanguard tune missed ResolutionMultiplier=100"
grep -Fq 'NvidiaReflex = "Disabled"' "$vg_cfg" || fail "Vanguard tune missed NvidiaReflex=Disabled"
grep -Fq 'ElevatedPriority = "0"' "$vg_cfg" || fail "Vanguard tune missed ElevatedPriority=0"
grep -Fq 'SkipIntro = "1"' "$vg_cfg" || fail "Vanguard tune missed SkipIntro=1"
[ -f "$vg_players/.sil-vanguard-tune-v3" ] || fail "Vanguard tune did not write .sil-vanguard-tune-v3 stamp"
sed -i '' 's/ResolutionMultiplier = "100"/ResolutionMultiplier = "95"/' "$vg_cfg"
PATH="$nopy:$PATH" OWN_VANGUARD_DIR="$vg_codv" VANGUARD_OS_VERSION="27.3" VANGUARD_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own vanguard-play > "$tmp/vg_idem.out" 2>&1 || {
    cat "$tmp/vg_idem.out"; fail "Vanguard stamped idempotency launch failed"
  }
grep -Fq 'ResolutionMultiplier = "95"' "$vg_cfg" || fail "Vanguard tune overwrote subsequent user edit despite stamp!"

# 5c. CrossArch-only enforcement: deprecated <P>_ENGINE=rosetta|native logs a note and still runs CrossArch
#     (never creates prefix-*-native), and missing macOS 27+ / CrossArchitecture fails closed without Rosetta fallback.
: > "$events"
PATH="$nopy:$PATH" OWN_VANGUARD_DIR="$vg_codv" VANGUARD_ENGINE=rosetta VANGUARD_OS_VERSION="27.3" VANGUARD_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own vanguard-play > "$tmp/vg_dep.out" 2>&1 || {
    cat "$tmp/vg_dep.out"; fail "Vanguard deprecated VANGUARD_ENGINE=rosetta launch failed"
  }
grep -Fq 'Ignoring deprecated VANGUARD_ENGINE=rosetta' "$tmp/vg_dep.out" || fail "Missing stderr deprecation note for VANGUARD_ENGINE=rosetta:\n$(cat "$tmp/vg_dep.out")"
grep -Fq 'NOTE: Ignoring deprecated VANGUARD_ENGINE=rosetta' "$SIL_HOME/logs/vanguard.log" || fail "Missing vanguard.log deprecation note for VANGUARD_ENGINE=rosetta"
vg_dep_line=$(grep 'args=C:\\vanguard\\Call of Duty\\Vanguard\.exe hdeyguxs3zaumvlgvybm2vyc$' "$events" || true)
[ -n "$vg_dep_line" ] || fail "Vanguard deprecated VANGUARD_ENGINE=rosetta did not launch Vanguard.exe:\n$(cat "$events")"
echo "$vg_dep_line" | grep -Fq "pfx=$SIL_HOME/prefix-vanguard-crossarch|" || fail "Vanguard deprecated VANGUARD_ENGINE=rosetta did not stay on CrossArch prefix: $vg_dep_line"
echo "$vg_dep_line" | grep -Fq "libbo6-crossarch-arm64.dylib" || fail "Vanguard deprecated VANGUARD_ENGINE=rosetta missing libbo6-crossarch-arm64.dylib: $vg_dep_line"
[ ! -e "$SIL_HOME/prefix-vanguard-native" ] || fail "Vanguard created Rosetta prefix-vanguard-native under CrossArch-only policy"

# Fail-closed on macOS < 27 (never falls back to Rosetta 2)
if PATH="$nopy:$PATH" OWN_VANGUARD_DIR="$vg_codv" VANGUARD_OS_VERSION="26.4" \
     /bin/bash "$kit/launch.sh" own vanguard-play > "$tmp/vg_pre27.out" 2>&1; then
  fail "Vanguard should fail closed on macOS 26.4 instead of falling back to Rosetta 2"
fi
grep -Fq 'requires macOS 27 or newer for Wine ARM64 CrossArchitecture' "$tmp/vg_pre27.out" || \
  fail "Missing macOS 27+ error on pre-27 launch:\n$(cat "$tmp/vg_pre27.out")"
[ ! -e "$SIL_HOME/prefix-vanguard-native" ] || fail "Pre-27 failure created prefix-vanguard-native"

# Fail-closed when CrossArchitecture.framework is absent even if x86_64 GPTK 4 files exist
mv "$SIL_HOME/cache/gptk4/CrossArchitecture.framework" "$SIL_HOME/cache/gptk4/CrossArchitecture.framework.off"
if PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_inner" MWIII_ENGINE=rosetta MWIII_OS_VERSION="27.3" \
     /bin/bash "$kit/launch.sh" own mwiii-mp > "$tmp/mwiii_noca.out" 2>&1; then
  mv "$SIL_HOME/cache/gptk4/CrossArchitecture.framework.off" "$SIL_HOME/cache/gptk4/CrossArchitecture.framework"
  fail "MWIII should fail closed when CrossArchitecture.framework is absent"
fi
mv "$SIL_HOME/cache/gptk4/CrossArchitecture.framework.off" "$SIL_HOME/cache/gptk4/CrossArchitecture.framework"
grep -Fq 'requires macOS 27+ and Apple Game Porting Toolkit 4 (with CrossArchitecture)' "$tmp/mwiii_noca.out" || \
  fail "Missing CrossArchitecture requirement message:\n$(cat "$tmp/mwiii_noca.out")"
[ ! -e "$SIL_HOME/prefix-mwiii-native" ] || fail "Missing CrossArchitecture fallback created prefix-mwiii-native"

# Crash handler reaper for VanguardCrashHandler.exe
/usr/bin/python3 -I -c 'import time; time.sleep(30)' "$SIL_HOME/prefix-vanguard-crossarch/drive_c/vanguard/Call of Duty/VanguardCrashHandler.exe" &
vg_crash_pid=$!
sleep 0.1
/bin/bash "$kit/launch.sh" stop vanguard
sleep 0.2
if kill -0 "$vg_crash_pid" 2>/dev/null; then
  kill -9 "$vg_crash_pid" 2>/dev/null || true
  fail "iw_reap_crash_handlers did not reap VanguardCrashHandler.exe"
fi
pass "Vanguard/MWIII/MWII 100% CrossArch-only (SIL_CROSSARCH_DRV_HOST=1, RelayInclude, deprecated *_ENGINE=rosetta ignored, fail-closed without CrossArch) + geirdriful.sys + crash handler reap"

# 6. Negative checks: missing dir, non-PE32+, .MacPacker-*, symlink guard, and stop command
if OWN_MWII_DIR="$tmp/nonexistent" /bin/bash "$kit/iw-dx12.sh" mwii launch >/dev/null 2>&1; then
  fail "missing OWN_MWII_DIR should fail"
fi
bad_mwii="$tmp/Bad MWII"
mkdir -p "$bad_mwii"
printf 'not-pe' > "$bad_mwii/cod.exe"
if OWN_MWII_DIR="$bad_mwii" /bin/bash "$kit/iw-dx12.sh" mwii launch >/dev/null 2>&1; then
  fail "non-PE32+ executable should fail"
fi
/bin/bash "$kit/launch.sh" stop mwii
/bin/bash "$kit/launch.sh" stop mwiii
/bin/bash "$kit/launch.sh" stop vanguard
# 6b. Pre-Metal CrossArch hung abort watcher (ThreadContextRegisterState.cpp:395 spin) returns 75 on attempt 1
abort_log="$tmp/ca_abort_hang.log"
printf 'Assertion failed: (false), function move_to_instruction_boundary, file ThreadContextRegisterState.cpp, line 395.\n' > "$abort_log"
watch_test="$tmp/iw_watch_abort_test.sh"
{
  printf '#!/bin/bash\nset -uo pipefail\nshort_title="Modern Warfare II"\nstep() { :; }\n'
  sed -n '/^iw_startup_state()/,/^iw_has_gptk4_rosetta()/p' "$kit/iw-dx12.sh" | sed '$d'
  cat <<'WATCH_EOF'
IW_WATCH_FAST_TICK=0.05
IW_WATCH_INTERVAL=0.1
IW_WATCH_ABORT_GRACE=1
sleep 20 &
hang_pid=$!
rc=0
iw_watch_startup "$hang_pid" "$1" 4 1 || rc=$?
kill -KILL "$hang_pid" 2>/dev/null || true
wait "$hang_pid" 2>/dev/null || true
[ "$rc" -eq 75 ] || { echo "expected rc=75 for hung CrossArch abort, got $rc" >&2; exit 1; }
# Attempt 2 must not return 75 (single retry cap)
sleep 2 &
hang_pid2=$!
rc2=0
iw_watch_startup "$hang_pid2" "$1" 4 2 || rc2=$?
wait "$hang_pid2" 2>/dev/null || true
[ "$rc2" -ne 75 ] || { echo "attempt 2 must not trigger retry rc=75" >&2; exit 1; }
WATCH_EOF
} > "$watch_test"
/bin/bash "$watch_test" "$abort_log" || fail "iw_watch_startup hung CrossArch abort retry test failed"
# 6c. IW9 shadercache/ppsod.dat <-> Metal 4 shaders.cache sync & 16 GB MWII vs MWIII VRAM profile
sc_test="$tmp/iw_sync_sc_test.sh"
{
  printf '#!/bin/bash\nset -euo pipefail\n'
  printf 'iw_cfg() { local k="${cfg_prefix}_$1"; printf "%%s\\n" "${!k:-$2}"; }\n'
  printf 'step() { printf "STEP: %%s\\n" "$*"; }\n'
  sed -n '/^iw_compute_iw9_hw_profile()/,/^iw_tune_iw9_cst_file()/p' "$kit/iw-dx12.sh" | sed '$d'
  sed -n '/^iw_sync_shadercache()/,/^iw_rosetta_metal()/p' "$kit/iw-dx12.sh" | sed '$d'
  cat <<'SC_EOF'
troot=$1
# Verify 16 GB MWII vs MWIII VideoMemoryScale profile independent of host RAM
mem_gb=16; gpu_tier=1; pcores=8; cfg_prefix=MWII; game_id=mwii
iw_compute_iw9_hw_profile
[ "$iw9_vmem_scale" = "0.650000" ] && [ "$iw9_vmem_ceiling" = "0.700000" ] || { echo "MWII 16GB vmem wrong: $iw9_vmem_scale/$iw9_vmem_ceiling" >&2; exit 1; }
cfg_prefix=MWIII; game_id=mwiii
iw_compute_iw9_hw_profile
[ "$iw9_vmem_scale" = "0.480000" ] && [ "$iw9_vmem_ceiling" = "0.550000" ] || { echo "MWIII 16GB vmem wrong: $iw9_vmem_scale/$iw9_vmem_ceiling" >&2; exit 1; }

# Shadercache sync tests
game_id=mwii; cfg_prefix=MWII; short_title="Modern Warfare II"
iw_exe_dir="$troot/sp22"; iw_exe_name="sp22-cod.exe"
export SIL_DARWIN_CACHE_DIR="$troot/darwin"
export DIRHELPER_USER_DIR_SUFFIX="io.siliconium.mwii.crossarch.mtl1.test"
mtl_gpu="$SIL_DARWIN_CACHE_DIR/$DIRHELPER_USER_DIR_SUFFIX/d3dm/$iw_exe_name/shaders.cache/MTLGPUFamilyApple7_0"
mkdir -p "$iw_exe_dir/shadercache" "$mtl_gpu"

# Case 1: Stale ppsod.dat + empty Metal 4 cache -> stashed to shadercache.sil-prev
printf 'ppso' > "$iw_exe_dir/shadercache/ppsod.dat"
printf 'PSL0' > "$iw_exe_dir/shadercache/techsets_strike.psolib"
out1=$(iw_sync_shadercache "$troot/mwii.log")
[ ! -f "$iw_exe_dir/shadercache/ppsod.dat" ] || { echo "Case 1 did not clear stale ppsod.dat" >&2; exit 1; }
[ -f "$iw_exe_dir/shadercache.sil-prev/ppsod.dat" ] || { echo "Case 1 did not stash shadercache.sil-prev" >&2; exit 1; }
grep -Fxq "$DIRHELPER_USER_DIR_SUFFIX" "$iw_exe_dir/shadercache/.sil-metal-cache-suffix" || { echo "Case 1 missing suffix marker" >&2; exit 1; }
echo "$out1" | grep -Fq "Metal 4 shader cache is empty" || { echo "Case 1 wrong reason: $out1" >&2; exit 1; }

# Case 2: Stale ppsod.dat + version.bin recreated AFTER ppsod.dat (exact user scenario!) -> stashed
dd if=/dev/zero of="$mtl_gpu/stage_cache.bin" bs=1024 count=1200 2>/dev/null
printf 'ppso' > "$iw_exe_dir/shadercache/ppsod.dat"
touch -t 202612261126.20 "$iw_exe_dir/shadercache/ppsod.dat"
printf 'ver1' > "$mtl_gpu/version.bin"
touch -t 202612261144.57 "$mtl_gpu/version.bin"
out2=$(iw_sync_shadercache "$troot/mwii.log")
[ ! -f "$iw_exe_dir/shadercache/ppsod.dat" ] || { echo "Case 2 did not reset ppsod.dat older than version.bin" >&2; exit 1; }
echo "$out2" | grep -Fq "recreated after ppsod.dat" || { echo "Case 2 wrong reason: $out2" >&2; exit 1; }

# Case 3: Warm synced cache (stage >= 1 MiB, version.bin <= ppsod.dat, matching suffix) -> preserved!
printf 'ppso-warm' > "$iw_exe_dir/shadercache/ppsod.dat"
touch -t 202612261250.00 "$iw_exe_dir/shadercache/ppsod.dat"
out3=$(iw_sync_shadercache "$troot/mwii.log")
[ -z "$out3" ] || { echo "Case 3 unexpectedly synced warm cache: $out3" >&2; exit 1; }
grep -Fxq "ppso-warm" "$iw_exe_dir/shadercache/ppsod.dat" || { echo "Case 3 mutated warm ppsod.dat" >&2; exit 1; }

# Case 4: DIRHELPER_USER_DIR_SUFFIX changed (e.g. old .rgb320 -> new .nan11.sbm100.snm100.coh100.rgb1.rtz1.ffn1) -> stashed!
export DIRHELPER_USER_DIR_SUFFIX="io.siliconium.mwii.crossarch.mtl1.bc1.nan11.sbm100.snm100.coh100.rgb1.rtz1.ffn1.ovMWIInativeopt_test.g40b4.os26C62"
out4=$(iw_sync_shadercache "$troot/mwii.log")
[ ! -f "$iw_exe_dir/shadercache/ppsod.dat" ] || { echo "Case 4 did not reset on suffix change" >&2; exit 1; }
echo "$out4" | grep -Fq "Metal cache profile changed" || { echo "Case 4 wrong reason: $out4" >&2; exit 1; }
grep -Fxq "$DIRHELPER_USER_DIR_SUFFIX" "$iw_exe_dir/shadercache/.sil-metal-cache-suffix" || { echo "Case 4 did not record updated MWII suffix" >&2; exit 1; }

# Case 4b: MWIII suffix upgrade from legacy .rgb320 to new .snm100.coh100.rgb1.rtz1.ffn1 -> stashed cleanly
game_id=mwiii; cfg_prefix=MWIII; short_title="Modern Warfare III"
iw_exe_dir="$troot/sp23"; iw_exe_name="sp23-cod.exe"
mkdir -p "$iw_exe_dir/shadercache"
printf 'ppso-mwiii' > "$iw_exe_dir/shadercache/ppsod.dat"
printf 'io.siliconium.mwiii.crossarch.mtl1.bc1.nan00.sbm100.coh100.rgb320.ffn1.ovMWIIInativeopt_123ece.g40b4.os26C62\n' > "$iw_exe_dir/shadercache/.sil-metal-cache-suffix"
export DIRHELPER_USER_DIR_SUFFIX="io.siliconium.mwiii.crossarch.mtl1.bc1.nan11.sbm100.snm100.coh100.rgb1.rtz1.ffn1.ovMWIIInativeopt_123ece.g40b4.os26C62"
out4b=$(iw_sync_shadercache "$troot/mwiii.log")
[ ! -f "$iw_exe_dir/shadercache/ppsod.dat" ] || { echo "Case 4b did not reset MWIII ppsod.dat on suffix upgrade" >&2; exit 1; }
[ -f "$iw_exe_dir/shadercache.sil-prev/ppsod.dat" ] || { echo "Case 4b did not stash MWIII shadercache.sil-prev" >&2; exit 1; }
echo "$out4b" | grep -Fq "Metal cache profile changed" || { echo "Case 4b wrong reason: $out4b" >&2; exit 1; }
grep -Fxq "$DIRHELPER_USER_DIR_SUFFIX" "$iw_exe_dir/shadercache/.sil-metal-cache-suffix" || { echo "Case 4b did not record updated MWIII suffix" >&2; exit 1; }
game_id=mwii; cfg_prefix=MWII; short_title="Modern Warfare II"
iw_exe_dir="$troot/sp22"; iw_exe_name="sp22-cod.exe"

# Case 5: MWII_SYNC_SHADERCACHE=0 opt-out preserves stale ppsod.dat
printf 'ppso-keep' > "$iw_exe_dir/shadercache/ppsod.dat"
MWII_SYNC_SHADERCACHE=0 iw_sync_shadercache "$troot/mwii.log"
grep -Fxq "ppso-keep" "$iw_exe_dir/shadercache/ppsod.dat" || { echo "Case 5 opt-out mutated ppsod.dat" >&2; exit 1; }

# Case 6: Symlinked shadercache is never followed or moved
rm -rf "$iw_exe_dir/shadercache"
mkdir -p "$troot/outside-sc"
printf 'outside' > "$troot/outside-sc/ppsod.dat"
ln -sfn "$troot/outside-sc" "$iw_exe_dir/shadercache"
iw_sync_shadercache "$troot/mwii.log"
[ -L "$iw_exe_dir/shadercache" ] && [ -f "$troot/outside-sc/ppsod.dat" ] || { echo "Case 6 followed symlinked shadercache!" >&2; exit 1; }
SC_EOF
} > "$sc_test"
/bin/bash "$sc_test" "$tmp/sc-unit" || fail "iw_sync_shadercache / 16 GB MWII VRAM unit tests failed"
pass "negative validations, hung CrossArch abort watcher, iw_sync_shadercache & 16 GB MWII VRAM profile, and launch.sh stop dispatch verified for mwii/mwiii/vanguard"

# 7. Verify Hook 7 (SIL_CAP_FIX) + Fix A (SIL_EFT_W3D_FIX + .eft1) & zero-CLT arm64 LC_UUID preflight
#    across MWII, MWIII, and Vanguard (matching FAT32/FAT64/thin/host UUID, mismatched/malformed/missing
#    fail-closed, *_METAL4_OPT=0 independence, opt-outs, and preserved RTZ/NaN/Vanguard defaults).
make_fake_ir_fat() {   # <dest_path> <x86_uuid_hex32> <arm64_uuid_hex32> [arm64_off] [arm64_size]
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
make_fake_ir_fat64() {   # <dest_path> <x86_uuid_hex32> <arm64_uuid_hex32> [arm64_size_hex16]
  mkdir -p "$(dirname "$1")"
  /usr/bin/perl -e '
    my ($p, $x86, $arm, $asz_hex) = @ARGV;
    $asz_hex = "0000000000000038" unless defined $asz_hex && $asz_hex ne "";
    open my $fh, ">", $p or die $!;
    binmode $fh;
    print $fh pack("NN", 0xCAFEBABF, 2);
    print $fh pack("NNQ>Q>NN", 0x01000007, 3, 80, 56, 3, 0);
    print $fh pack("NNQ>H16NN", 0x0100000C, 0, 144, $asz_hex, 3, 0);
    print $fh ("\0" x 8);
    print $fh pack("VVVVVVVV VV H32", 0xFEEDFACF, 0x01000007, 3, 6, 1, 24, 0, 0, 0x1B, 24, $x86);
    print $fh ("\0" x 8);
    print $fh pack("VVVVVVVV VV H32", 0xFEEDFACF, 0x0100000C, 0, 6, 1, 24, 0, 0, 0x1B, 24, $arm);
    close $fh;
  ' "$1" "$2" "$3" "${4:-}"
}
make_fake_ir_thin() {   # <dest_path> <arm64_uuid_hex32>
  mkdir -p "$(dirname "$1")"
  /usr/bin/perl -e '
    my ($p, $arm) = @ARGV;
    open my $fh, ">", $p or die $!;
    binmode $fh;
    print $fh pack("VVVVVVVV VV H32", 0xFEEDFACF, 0x0100000C, 0, 6, 1, 24, 0, 0, 0x1B, 24, $arm);
    close $fh;
  ' "$1" "$2"
}

# 7a. Direct unit verification of sil_dx12_ir_converter_uuid_matches across FAT32/FAT64/thin/malformed/host
(
  . "$kit/tools/dx12-common.sh"
  u_root="$tmp/uuid-unit"
  make_fake_ir_fat "$u_root/fat32/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib" \
    "FB83BFE5000000000000000000000000" "2C8A7377716C33F79B43A553F437692A"
  make_fake_ir_fat64 "$u_root/fat64/D3DMetal.framework/Versions/A/Resources/libmetalirconverter.dylib" \
    "FB83BFE5000000000000000000000000" "2C8A7377716C33F79B43A553F437692A"
  make_fake_ir_thin "$u_root/thin/Resources/libmetalirconverter.dylib" \
    "2C8A7377716C33F79B43A553F437692A"
  make_fake_ir_fat "$u_root/bad/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib" \
    "2C8A7377716C33F79B43A553F437692A" "DEADBEEF000040008000000000000001"
  make_fake_ir_fat "$u_root/trunc/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib" \
    "FB83BFE5000000000000000000000000" "2C8A7377716C33F79B43A553F437692A" 128 40
  make_fake_ir_fat "$u_root/oob/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib" \
    "FB83BFE5000000000000000000000000" "2C8A7377716C33F79B43A553F437692A" 128 9999
  make_fake_ir_fat "$u_root/tiny/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib" \
    "FB83BFE5000000000000000000000000" "2C8A7377716C33F79B43A553F437692A" 128 16
  make_fake_ir_fat "$u_root/overlap/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib" \
    "FB83BFE5000000000000000000000000" "2C8A7377716C33F79B43A553F437692A" 8 56
  make_fake_ir_fat64 "$u_root/fat64-oob/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib" \
    "FB83BFE5000000000000000000000000" "2C8A7377716C33F79B43A553F437692A" "FFFFFFFFFFFFFFFF"
  mkdir -p "$u_root/corrupt/lib/external/D3DMetal.framework/Resources" "$u_root/missing"
  printf 'not-a-macho' > "$u_root/corrupt/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib"

  sil_dx12_ir_converter_uuid_matches "$u_root/fat32" || exit 1
  sil_dx12_ir_converter_uuid_matches "$u_root/fat64" || exit 1
  sil_dx12_ir_converter_uuid_matches "$u_root/thin" || exit 1
  sil_dx12_ir_converter_uuid_matches "$u_root/thin/Resources/libmetalirconverter.dylib" || exit 1
  for bad_p in bad trunc oob tiny overlap fat64-oob corrupt missing; do
    if sil_dx12_ir_converter_uuid_matches "$u_root/$bad_p"; then
      echo "FAIL: malformed/bad converter $bad_p matched UUID!" >&2; exit 1
    fi
  done
  host_ir="$HOME/Library/Application Support/Siliconium/cache/gptk4/D3DMetal.framework/Versions/A/Resources/libmetalirconverter.dylib"
  if [ -f "$host_ir" ]; then
    sil_dx12_ir_converter_uuid_matches "$host_ir" || { echo "FAIL: host GPTK 4.0b4 converter did not match UUID" >&2; exit 1; }
  fi
) || fail "sil_dx12_ir_converter_uuid_matches unit checks failed"

# 7b. End-to-end MWII, MWIII, and Vanguard launches with matching GPTK 4.0b4 converter UUID
gptk_ir="$gptk/D3DMetal.framework/Versions/A/Resources/libmetalirconverter.dylib"
make_fake_ir_fat "$gptk_ir" "FB83BFE5000000000000000000000000" "2C8A7377716C33F79B43A553F437692A"
ln -sfn Versions/A/Resources "$gptk/D3DMetal.framework/Resources"

# MWII with matching UUID -> cap_fix=1 eft_fix=1 + .eft1 (and RTZ=1/RGB32=1/NaN=1,1 unchanged)
: > "$events"
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_OS_BUILD="26C62" MWII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_eft1.out" 2>&1 || { cat "$tmp/mwii_eft1.out"; fail "MWII EFT launch failed"; }
mwii_eft_line=$(grep 'args=C:\\mwii\\sp22\\sp22-cod\.exe' "$events" | tail -n 1 || true)
echo "$mwii_eft_line" | grep -Fq "cap_fix=1|eft_fix=1|" || fail "MWII matching UUID did not export cap_fix=1 eft_fix=1: $mwii_eft_line"
echo "$mwii_eft_line" | grep -Fq "rgb32=1|rtz=1|" || fail "MWII matching UUID altered rgb32/rtz: $mwii_eft_line"
echo "$mwii_eft_line" | grep -Fq ".rgb1.rtz1.ffn1.eft1.ovMWIInativeopt_" || fail "MWII matching UUID missing .eft1 cache tag: $mwii_eft_line"

# MWII with MWII_METAL4_OPT=0 + matching UUID -> STILL loads libdx12-metal4-opt-arm64.dylib with cap_fix=1 eft_fix=1 + .eft1, fails closed to gotg.exe
: > "$events"
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_OS_BUILD="26C62" MWII_SC_POLL_DELAY=0.01 \
  MWII_METAL4_OPT=0 /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_nom4_eft1.out" 2>&1 || { cat "$tmp/mwii_nom4_eft1.out"; fail "MWII_METAL4_OPT=0 EFT launch failed"; }
mwii_nom4_eft_line=$(grep 'args=C:\\mwii\\sp22\\sp22-cod\.exe' "$events" | tail -n 1 || true)
echo "$mwii_nom4_eft_line" | grep -Fq 'libdx12-metal4-opt-arm64.dylib' || fail "MWII_METAL4_OPT=0 + UUID dropped libdx12-metal4-opt-arm64.dylib: $mwii_nom4_eft_line"
echo "$mwii_nom4_eft_line" | grep -Fq "exe_ov=gotg.exe|nan=1,1|ffn=<unset>|" || fail "MWII_METAL4_OPT=0 + UUID leaked M4 opt hooks: $mwii_nom4_eft_line"
echo "$mwii_nom4_eft_line" | grep -Fq "cap_fix=1|eft_fix=1|" || fail "MWII_METAL4_OPT=0 + UUID did not keep cap_fix=1 eft_fix=1: $mwii_nom4_eft_line"
echo "$mwii_nom4_eft_line" | grep -Fq "cache=io.siliconium.mwii.crossarch.mtl1.bc1.nan11.rgb1.rtz1.eft1.g40b4.os26C62|" || \
  fail "MWII_METAL4_OPT=0 + UUID wrong .eft1 cache suffix: $mwii_nom4_eft_line"

# MWII opt-outs: MWII_EFT_W3D_FIX=0 omits .eft1; MWII_CAP_FIX=0 disables cap_fix without cache change
: > "$events"
PATH="$nopy:$PATH" OWN_MWII_DIR="$mwii_dir" MWII_OS_VERSION="27.3" MWII_OS_BUILD="26C62" MWII_SC_POLL_DELAY=0.01 \
  MWII_CAP_FIX=0 MWII_EFT_W3D_FIX=0 /bin/bash "$kit/launch.sh" own mwii-sp > "$tmp/mwii_optout.out" 2>&1 || { cat "$tmp/mwii_optout.out"; fail "MWII cap/eft opt-out launch failed"; }
mwii_optout_line=$(grep 'args=C:\\mwii\\sp22\\sp22-cod\.exe' "$events" | tail -n 1 || true)
echo "$mwii_optout_line" | grep -Fq "cap_fix=0|eft_fix=0|" || fail "MWII CAP/EFT opt-outs not honored: $mwii_optout_line"
if echo "$mwii_optout_line" | grep -Fq ".eft1"; then fail "MWII_EFT_W3D_FIX=0 leaked .eft1: $mwii_optout_line"; fi

# MWIII with matching UUID -> cap_fix=1 eft_fix=1 + .eft1 (RTZ=1/RGB32=1/NaN=1,1 unchanged)
: > "$events"
PATH="$nopy:$PATH" OWN_MWIII_DIR="$mwiii_dir" MWIII_OS_VERSION="27.3" MWIII_OS_BUILD="26C62" MWIII_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own mwiii-sp > "$tmp/mwiii_eft1.out" 2>&1 || { cat "$tmp/mwiii_eft1.out"; fail "MWIII EFT launch failed"; }
mwiii_eft_line=$(grep 'args=C:\\mwiii\\_retail_\\sp23\\sp23-cod\.exe' "$events" | tail -n 1 || true)
echo "$mwiii_eft_line" | grep -Fq "cap_fix=1|eft_fix=1|" || fail "MWIII matching UUID did not export cap_fix=1 eft_fix=1: $mwiii_eft_line"
echo "$mwiii_eft_line" | grep -Fq "rgb32=1|rtz=1|" || fail "MWIII matching UUID altered rgb32/rtz: $mwiii_eft_line"
echo "$mwiii_eft_line" | grep -Fq ".rgb1.rtz1.ffn1.eft1.ovMWIIInativeopt_" || fail "MWIII matching UUID missing .eft1 cache tag: $mwiii_eft_line"

# Vanguard with matching UUID -> cap_fix=1 eft_fix=1 + .eft1 while preserving Vanguard's exact RTZ/RGB32/NaN defaults
: > "$events"
PATH="$nopy:$PATH" OWN_VANGUARD_DIR="$vg_dir" VANGUARD_OS_VERSION="27.3" VANGUARD_OS_BUILD="26C62" VANGUARD_SC_POLL_DELAY=0.01 \
  /bin/bash "$kit/launch.sh" own vanguard-play > "$tmp/vg_eft1.out" 2>&1 || { cat "$tmp/vg_eft1.out"; fail "Vanguard EFT launch failed"; }
vg_eft_line=$(grep 'args=C:\\vanguard\\_retail_\\Vanguard\.exe' "$events" | tail -n 1 || true)
echo "$vg_eft_line" | grep -Fq "cap_fix=1|eft_fix=1|" || fail "Vanguard matching UUID did not export cap_fix=1 eft_fix=1: $vg_eft_line"
echo "$vg_eft_line" | grep -Fq "exe_ov=gotg.exe|nan=1,1|ffn=<unset>|uat=<unset>|rsc=<unset>|snm=<unset>|srm=0|" || \
  fail "Vanguard matching UUID altered IR/NaN defaults: $vg_eft_line"
echo "$vg_eft_line" | grep -Fq "coh=<unset>|rgb32=<unset>|rtz=<unset>|" || \
  fail "Vanguard matching UUID altered coh/rgb32/rtz defaults: $vg_eft_line"
echo "$vg_eft_line" | grep -Fq "cache=io.siliconium.vanguard.crossarch.mtl1.bc1.nan11.sbm100.eft1.g40b4.os26C62|" || \
  fail "Vanguard matching UUID cache suffix mismatch: $vg_eft_line"

# Mismatched arm64 UUID (x86_64 trap) -> fails closed to eft_fix=0 + NO .eft1 even with explicit VANGUARD_EFT_W3D_FIX=1
make_fake_ir_fat "$gptk_ir" "2C8A7377716C33F79B43A553F437692A" "DEADBEEF000040008000000000000001"
: > "$events"
PATH="$nopy:$PATH" OWN_VANGUARD_DIR="$vg_dir" VANGUARD_OS_VERSION="27.3" VANGUARD_OS_BUILD="26C62" VANGUARD_SC_POLL_DELAY=0.01 \
  VANGUARD_EFT_W3D_FIX=1 SIL_EFT_W3D_FIX=1 /bin/bash "$kit/launch.sh" own vanguard-play > "$tmp/vg_bad_uuid.out" 2>&1 || { cat "$tmp/vg_bad_uuid.out"; fail "Vanguard bad-UUID launch failed"; }
vg_bad_line=$(grep 'args=C:\\vanguard\\_retail_\\Vanguard\.exe' "$events" | tail -n 1 || true)
echo "$vg_bad_line" | grep -Fq "cap_fix=1|eft_fix=0|" || fail "Vanguard bad UUID did not fail closed to eft_fix=0: $vg_bad_line"
echo "$vg_bad_line" | grep -Fq "cache=io.siliconium.vanguard.crossarch.mtl1.bc1.nan11.sbm100.g40b4.os26C62|" || \
  fail "Vanguard bad UUID leaked .eft1: $vg_bad_line"
rm -f "$gptk_ir" "$gptk/D3DMetal.framework/Resources"
pass "Hook 7 (SIL_CAP_FIX) + Fix A (SIL_EFT_W3D_FIX + .eft1) & arm64 LC_UUID preflight verified across MWII, MWIII, and Vanguard"

echo "ALL IW-DX12 (MWII / MWIII / VANGUARD) FOUNDATION CHECKS PASSED"
