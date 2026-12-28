#!/bin/bash
# Isolated binary, unit, and end-to-end tests for mtld3d v0.15.5 Cmd+Tab
# active/hidden/occlusion handling and preserved sub-ms Metal frame pacing
# across all mtld3d D3D9 titles. No Wine, network, UI, host defaults, or real
# user game profiles are touched.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
sourceKit=${KIT:-$root/kit}

# Static syntax checks on the scripts we exercise.
bash -n "$sourceKit/launch.sh" "$sourceKit/tools/steam-games.sh" "$sourceKit/tools/steam-mods.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# ==============================================================================
# PART 1: Rebuilt mtld3d.so binary, patch hygiene, Rosetta x86_64 dlopen & ABI
# ==============================================================================
mtld3d_so="$sourceKit/payload/mtld3d/x86_64-unix/mtld3d.so"
mtld3d_patch="$sourceKit/patches/mtld3d-cmdtab-occlusion-v0.15.5.patch"
mtld3d_vblank_patch="$sourceKit/patches/mtld3d-vblank-guard-v0.15.5.patch"
mtld3d_prewarm_patch="$sourceKit/patches/mtld3d-bg-prewarm-v0.15.5.patch"

[ -f "$mtld3d_so" ] && [ -x "$mtld3d_so" ]
[ -f "$mtld3d_patch" ] && [ -s "$mtld3d_patch" ]
[ -f "$mtld3d_vblank_patch" ] && [ -s "$mtld3d_vblank_patch" ]
[ -f "$mtld3d_prewarm_patch" ] && [ -s "$mtld3d_prewarm_patch" ]

# Architecture: thin x86_64 (Rosetta Wine unixlib).
lipo_out=$(lipo -info "$mtld3d_so")
[[ "$lipo_out" = *"Non-fat file:"*"is architecture: x86_64" ]]

# Install name: @rpath/mtld3d.so.
id_out=$(otool -D "$mtld3d_so")
[[ "$id_out" = *"@rpath/mtld3d.so"* ]]

# Deployment target: minos <= 15.0.
minos=$(otool -l "$mtld3d_so" | awk '/cmd LC_BUILD_VERSION/{f=1} f && /minos /{print $2; exit}')
/usr/bin/python3 -I - "$minos" <<'PY'
import sys
ver = tuple(int(x) for x in sys.argv[1].split("."))
assert ver <= (15, 0), f"mtld3d.so minos {sys.argv[1]} > 15.0"
PY

# Strict ad-hoc code signature.
codesign --verify --strict "$mtld3d_so"

# Zero host path leaks (/Users/ or /Volumes/) in binary or patches.
leaks=$(strings -a "$mtld3d_so" | grep -cE '/Users/|/Volumes/' || true)
[ "$leaks" -eq 0 ]
for pf in "$mtld3d_patch" "$mtld3d_vblank_patch" "$mtld3d_prewarm_patch"; do
  patch_leaks=$(grep -cE '/Users/|/Volumes/' "$pf" || true)
  [ "$patch_leaks" -eq 0 ]
done

# Required fix markers, AppKit lifecycle notifications, and preserved DXSO float clamps.
LC_ALL=C grep -aFq 'SIL_MTLD3D_OCCLUSION_FIX' "$mtld3d_so"
LC_ALL=C grep -aFq 'SIL_MTLD3D_VBLANK_GUARD' "$mtld3d_so"
LC_ALL=C grep -aFq 'SIL_MTLD3D_BG_PREWARM' "$mtld3d_so"
LC_ALL=C grep -aFq '3.402823466e+38f' "$mtld3d_so"
LC_ALL=C grep -aFq '1.17549435e-38f' "$mtld3d_so"
LC_ALL=C grep -Fq 'SIL_MTLD3D_OCCLUSION_FIX' "$mtld3d_patch"
LC_ALL=C grep -Fq 'NSApplicationWillHideNotification' "$mtld3d_patch"
LC_ALL=C grep -Fq 'SIL_MTLD3D_VBLANK_GUARD' "$mtld3d_vblank_patch"
LC_ALL=C grep -Fq 'SIL_MTLD3D_BG_PREWARM' "$mtld3d_prewarm_patch"

nm_syms=$(nm "$mtld3d_so")
for sym in \
  _NSApplicationDidBecomeActiveNotification \
  _NSApplicationDidResignActiveNotification \
  _NSApplicationWillHideNotification \
  _NSApplicationDidHideNotification \
  _NSApplicationDidUnhideNotification \
  _NSWindowDidChangeOcclusionStateNotification; do
  LC_ALL=C grep -Fq "$sym" <<< "$nm_syms"
done

nm_exports=$(nm -gU "$mtld3d_so")
for exp in ___wine_unix_call_funcs ___wine_unix_call_wow64_funcs ___CLASS_Mtld3dClientViewObserver; do
  LC_ALL=C grep -Fq "$exp" <<< "$nm_exports"
done

# Real x86_64 Rosetta dlopen + 22-slot Wine unixlib dispatch table parity check.
cat > "$tmp/mtld3d_dlopen_test.c" <<'C'
#include <dlfcn.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    void *h = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!h) {
        fprintf(stderr, "dlopen failed: %s\n", dlerror());
        return 1;
    }
    void **funcs = (void **)dlsym(h, "__wine_unix_call_funcs");
    void **wow64 = (void **)dlsym(h, "__wine_unix_call_wow64_funcs");
    if (!funcs || !wow64) {
        fprintf(stderr, "missing __wine_unix_call_funcs or __wine_unix_call_wow64_funcs\n");
        return 1;
    }
    ptrdiff_t stride = (char *)wow64 - (char *)funcs;
    if (stride != 22 * (ptrdiff_t)sizeof(void *)) {
        fprintf(stderr, "unexpected table stride %td (expected %td)\n",
                stride, 22 * (ptrdiff_t)sizeof(void *));
        return 1;
    }
    for (int i = 0; i < 22; i++) {
        if (!funcs[i] || funcs[i] != wow64[i]) {
            fprintf(stderr, "slot %d invalid (%p vs %p)\n", i, funcs[i], wow64[i]);
            return 1;
        }
    }
    return 0;
}
C
clang -arch x86_64 -mmacosx-version-min=15.0 -O2 -Wall -Wextra -Werror \
  -o "$tmp/mtld3d_dlopen_test" "$tmp/mtld3d_dlopen_test.c"
"$tmp/mtld3d_dlopen_test" "$mtld3d_so"

# Confirm obsolete unpaced workaround helpers are gone from kit/launch.sh,
# SIL_MTLD3D_VBLANK_GUARD & SIL_MTLD3D_BG_PREWARM are promoted via __CX_UNIX_*,
# winemac.so / ntdll.so allowlists cover the pre-rebuild digests, and
# prepare_mtld3d_engine() hashes mtld3d.so, mtld3d.dll (32/64), and winemetal.so.
! grep -qE 'mtld3d_unhidden_reason|mtld3d_apply_unpaced|mtld3d_unpaced_note' "$sourceKit/launch.sh"
grep -Fq 'SIL_MTLD3D_VBLANK_GUARD' "$sourceKit/launch.sh"
grep -Fq 'SIL_MTLD3D_BG_PREWARM' "$sourceKit/launch.sh"
for _allow in \
  2e976572e0a8ca15ac7a6df317d5a749c956c19d9cd44a9627f9c21e2028e4ed \
  d72f4350b1a9533fa772482e6734da57b4b5f611711d57994756a71fa0778715 \
  7d48fea8725d61f3fad9068e5693ee69f61680c961eafe6acf80b60501516531; do
  grep -Fq "$_allow" "$sourceKit/launch.sh"
done
grep -Fq '"$src/x86_64-unix/mtld3d.so"' "$sourceKit/launch.sh"
grep -Fq '"$src/i386-windows/mtld3d.dll"' "$sourceKit/launch.sh"
grep -Fq '"$src/x86_64-windows/mtld3d.dll"' "$sourceKit/launch.sh"
grep -Fq '"$engine/lib/wine/x86_64-unix/winemetal.so"' "$sourceKit/launch.sh"

echo "Part 1 (mtld3d.so x86_64 binary, patch, AppKit lifecycle hooks, DXSO clamp, Rosetta dlopen & 22-slot ABI) passed"

# ==============================================================================
# PART 2: Direct unit tests of real helpers extracted from kit/launch.sh
#         plus real kit/tools/steam-games.sh & kit/tools/steam-mods.sh
# ==============================================================================
helper_lib="$tmp/mtld3d-helpers.sh"
/usr/bin/python3 -I - "$sourceKit/launch.sh" "$helper_lib" <<'PY'
import sys
src = open(sys.argv[1], "r", encoding="utf-8").read().splitlines()
wanted = [
    "cfg_get_cvar() {",
    "cfg_set_cvar() {",
    "fullscreen_cfg() {",
    "hold_1x() {",
    "keep_hidpi() {",
    "hold_1x_size() {",
    "pe_is_64bit() {",
    "mtld3d_init_config() {",
]
out = []
for marker in wanted:
    idx = next((i for i, line in enumerate(src) if line.startswith(marker)), None)
    if idx is None:
        raise SystemExit(f"Missing helper definition: {marker}")
    if src[idx].rstrip().endswith("}") and "{" in src[idx]:
        out.append(src[idx])
        continue
    depth = 0
    for j in range(idx, len(src)):
        line = src[j]
        out.append(line)
        if j == idx:
            depth = 1
        elif line == "}":
            depth = 0
            break
    if depth != 0:
        raise SystemExit(f"Unterminated helper definition: {marker}")
open(sys.argv[2], "w", encoding="utf-8").write("\n".join(out) + "\n")
PY

(
  home="$tmp/unit space/home"
  kit="$tmp/unit space/kit"
  WINEPREFIX="$home/prefix"
  mkdir -p "$home/logs" "$kit/tools" "$WINEPREFIX"
  . "$sourceKit/tools/steam-games.sh"
  . "$helper_lib"

  on() { [ "${!1:-1}" != 0 ]; }
  set_env() {
    export "$1=$2"
    printf 'set %s=%s\n' "$1" "$2" >> "$tmp/unit-env.log"
  }
  clear_env() {
    unset "$1"
    printf 'clear %s\n' "$1" >> "$tmp/unit-env.log"
  }
  stop_displaymode() { :; }
  log_cap() { :; }

  # --- 2A. cfg_get_cvar / cfg_set_cvar: CRLF, duplicate last-wins, case, quotes ---
  cfg="$tmp/unit space/test.cfg"
  printf 'seta r_fullscreen "1"\r\nSETA R_Fullscreen "2" // borderless\r\nseta r_displayMode "Windowed (No Border)"\r\nset r_mode 1280x720 // custom\r\n' > "$cfg"
  [ "$(cfg_get_cvar "$cfg" r_fullscreen)" = "2" ]
  [ "$(cfg_get_cvar "$cfg" r_displayMode)" = "Windowed (No Border)" ]
  [ "$(cfg_get_cvar "$cfg" r_mode)" = "1280x720" ]
  [ -z "$(cfg_get_cvar "$cfg" missing_key)" ]

  cfg_set_cvar "$cfg" r_vsync 0
  cfg_set_cvar "$cfg" r_fullscreen 1
  [ "$(grep -icE '^seta[[:space:]]+r_fullscreen[[:space:]]' "$cfg")" = 1 ]
  [ "$(cfg_get_cvar "$cfg" r_fullscreen)" = "1" ]
  [ "$(cfg_get_cvar "$cfg" r_vsync)" = "0" ]
  LC_ALL=C grep -q $'\r' "$cfg"

  mal_cfg="$tmp/unit space/malformed.cfg"
  printf 'seta r_fullscreen "1"\r\nseta r_fullscreen\r\nseta r_vsync\r\n' > "$mal_cfg"
  [ -z "$(cfg_get_cvar "$mal_cfg" r_fullscreen)" ]
  [ -z "$(cfg_get_cvar "$mal_cfg" r_vsync)" ]
  cfg_set_cvar "$mal_cfg" r_vsync 0
  [ "$(cfg_get_cvar "$mal_cfg" r_vsync)" = "0" ]
  [ "$(grep -icE '^seta[[:space:]]+r_vsync' "$mal_cfg")" = 1 ]
  LC_ALL=C grep -q $'\r' "$mal_cfg"

  # --- 2B. hold_1x_size & hold_1x displaymode behavior ---
  cat > "$kit/tools/displaymode" <<'STUB'
#!/bin/bash
printf '%s\n' "$STUB_DM_LINE"
STUB
  chmod +x "$kit/tools/displaymode"

  t=iw4 mtld3d_active=1 wmgl_active=0 KEEP_HIDPI=0 DISPLAY_MODE=1
  held_1x= held_1x_res= display_1x_unavailable=0
  STUB_DM_LINE="displaymode: could not switch mode (forSession err=-10004)" \
    hold_1x_size "1920 1080"
  [ "$display_1x_unavailable" = 1 ]
  [ -z "$held_1x_res" ]

  held_1x= held_1x_res= display_1x_unavailable=0
  STUB_DM_LINE="displaymode: no 1x 1920x1080 mode; watching pid 999" \
    hold_1x_size "1920 1080"
  [ "$display_1x_unavailable" = 1 ]
  [ -z "$held_1x_res" ]

  held_1x= held_1x_res= display_1x_unavailable=0
  STUB_DM_LINE="displaymode: 1920x1080 at 1x, 160 Hz, until pid 999 ends" \
    hold_1x_size "1920 1080"
  [ "$display_1x_unavailable" = 0 ]
  [ "$held_1x_res" = "1920x1080" ]

  # hold_1x DOES hold 1x for Borderless Fullscreen ("windowed (no border)" or r_noborder=1)
  # so Borderless gets identical Direct-to-Display performance, while genuine framed
  # windowed mode ("windowed" or r_fullscreen=0 + r_noborder=0) NEVER switches display mode.
  dm_cfg="$tmp/unit space/iw4_borderless.cfg"
  printf 'seta r_fullscreen "0"\nseta r_displayMode "windowed (no border)"\nseta r_mode "1920x1080"\n' > "$dm_cfg"
  held_1x= held_1x_res= display_1x_unavailable=0
  STUB_DM_LINE="displaymode: 1920x1080 at 1x, 160 Hz, until pid 999 ends" \
    hold_1x "$dm_cfg"
  [ "$held_1x" = 1 ]
  [ "$held_1x_res" = "1920x1080" ]

  dm_win_cfg="$tmp/unit space/iw4_windowed.cfg"
  printf 'seta r_fullscreen "1"\nseta r_displayMode "windowed"\nseta r_mode "1920x1080"\n' > "$dm_win_cfg"
  held_1x= held_1x_res= display_1x_unavailable=0
  STUB_DM_LINE="displaymode: 1920x1080 at 1x, 160 Hz, until pid 999 ends" \
    hold_1x "$dm_win_cfg"
  [ -z "$held_1x" ]

  dm_fs0_cfg="$tmp/unit space/bo1_windowed.cfg"
  printf 'seta r_fullscreen "0"\nseta r_noborder "0"\nseta r_mode "1920x1080"\n' > "$dm_fs0_cfg"
  held_1x= held_1x_res= display_1x_unavailable=0
  STUB_DM_LINE="displaymode: 1920x1080 at 1x, 160 Hz, until pid 999 ends" \
    hold_1x "$dm_fs0_cfg"
  [ -z "$held_1x" ]

  dm_nb1_cfg="$tmp/unit space/bo1_noborder.cfg"
  printf 'seta r_fullscreen "0"\nseta r_noborder "1"\nseta r_mode "1920x1080"\n' > "$dm_nb1_cfg"
  held_1x= held_1x_res= display_1x_unavailable=0
  STUB_DM_LINE="displaymode: 1920x1080 at 1x, 160 Hz, until pid 999 ends" \
    hold_1x "$dm_nb1_cfg"
  [ "$held_1x" = 1 ]
  [ "$held_1x_res" = "1920x1080" ]

  # --- 2C. pe_is_64bit, keep_hidpi & mtld3d_init_config parity across WaW/BO1/IW4x/IW5/COD1Plus ---
  /usr/bin/python3 -I - "$tmp/unit space" <<'PY'
import os, struct, sys
d = sys.argv[1]
def write_pe(name, machine, opt_magic):
    b = bytearray(256)
    b[0:2] = b"MZ"
    struct.pack_into("<I", b, 60, 128)
    struct.pack_into("<IHH", b, 128, 0x4550, machine, 1)
    struct.pack_into("<H", b, 152, opt_magic)
    open(os.path.join(d, name), "wb").write(b)
write_pe("pe64_x64.exe", 0x8664, 0x020B)
write_pe("pe64_arm.exe", 0xAA64, 0x020B)
write_pe("pe32_x86.exe", 0x014C, 0x010B)
open(os.path.join(d, "empty.exe"), "wb").write(b"")
open(os.path.join(d, "notpe.txt"), "wb").write(b"not a PE file" * 8)
PY
  pe_is_64bit "$tmp/unit space/pe64_x64.exe"
  pe_is_64bit "$tmp/unit space/pe64_arm.exe"
  ! pe_is_64bit "$tmp/unit space/pe32_x86.exe"
  ! pe_is_64bit "$tmp/unit space/empty.exe"
  ! pe_is_64bit "$tmp/unit space/notpe.txt"
  ! pe_is_64bit "$tmp/unit space/missing.exe"

  unset KEEP_HIDPI MTLD3D_MAX_LATENCY MTLD3D_QUERY_FLUSH_IMM MTLD3D_EXTRA
  mtld3d_active=1 wmgl_active=0 maxfps=160 m_mod=none

  # Plutonium WaW, Steam WaW, and Own WaW all get keep_hidpi=1, maxFrameLatency=2, query.flushImmediate=true (even <=90 Hz).
  for spec in "t4::" "steam:waw:" "steam:waw:own"; do
    IFS=: read -r t s_id s_client <<< "$spec"
    [ "$(keep_hidpi)" = "1" ]
    for fps in 60 90 160 0; do
      maxfps=$fps
      mtld3d_init_config
      [[ "$mtld3d_cfg" = *"present.maxFps=$fps"* ]]
      [[ "$mtld3d_cfg" = *"present.maxFrameLatency=2"* ]]
      [[ "$mtld3d_cfg" = *"query.flushImmediate=true"* ]]
    done
  done

  # IW4x, Steam MW2, and Steam MW3 keep Smart HiDPI (3), maxFrameLatency=2 at >90 Hz or uncapped (0), maxFrameLatency=1 at <=90 Hz,
  # and NO query.flushImmediate by default (MTLD3D_QUERY_FLUSH_IMM=1 opts in).
  for spec in "iw4::" "steam:mw2:" "steam:mw2:own" "steam:mw3:" "steam:mw3:own"; do
    IFS=: read -r t s_id s_client <<< "$spec"
    m_mod=none
    [ "$(keep_hidpi)" = "3" ]
    for fps in 160 120 91 0; do
      maxfps=$fps
      mtld3d_init_config
      [[ "$mtld3d_cfg" = *"present.maxFps=$fps"* ]]
      [[ "$mtld3d_cfg" = *"present.maxFrameLatency=2"* ]]
      [[ "$mtld3d_cfg" != *"query.flushImmediate=true"* ]]
    done
    for fps in 60 75 90; do
      maxfps=$fps
      mtld3d_init_config
      [[ "$mtld3d_cfg" = *"present.maxFps=$fps"* ]]
      [[ "$mtld3d_cfg" = *"present.maxFrameLatency=1"* ]]
      [[ "$mtld3d_cfg" != *"query.flushImmediate=true"* ]]
    done
  done
  t=iw4 s_id= s_client= m_mod=none
  # Explicit overrides win for both MTLD3D_MAX_LATENCY and MTLD3D_QUERY_FLUSH_IMM.
  maxfps=160 MTLD3D_MAX_LATENCY=1 MTLD3D_QUERY_FLUSH_IMM=1 mtld3d_init_config
  [[ "$mtld3d_cfg" = *"present.maxFrameLatency=1"* ]]
  [[ "$mtld3d_cfg" = *"query.flushImmediate=true"* ]]
  maxfps=60 MTLD3D_MAX_LATENCY=3 mtld3d_init_config
  [[ "$mtld3d_cfg" = *"present.maxFrameLatency=3"* ]]

  # BO1 keeps Smart HiDPI (3), maxFrameLatency=2 at >90 Hz (1 at <=90 Hz), query.flushImmediate=true by default (0 opts out).
  t=t5 s_id= s_client= m_mod=none
  [ "$(keep_hidpi)" = "3" ]
  maxfps=160 mtld3d_init_config
  [[ "$mtld3d_cfg" = *"present.maxFps=160"* ]]
  [[ "$mtld3d_cfg" = *"present.maxFrameLatency=2"* ]]
  [[ "$mtld3d_cfg" = *"query.flushImmediate=true"* ]]
  maxfps=60 MTLD3D_QUERY_FLUSH_IMM=0 mtld3d_init_config
  [[ "$mtld3d_cfg" = *"present.maxFrameLatency=1"* ]]
  [[ "$mtld3d_cfg" != *"query.flushImmediate=true"* ]]

  # COD1Plus keeps present.maxFps=0 (uncapped for its own QPC limiter) and gets present.maxFrameLatency=2.
  t=steam s_id=cod1 s_client= m_mod=cod1plus maxfps=160
  mtld3d_init_config
  [[ "$mtld3d_cfg" = *"present.maxFps=0"* ]]
  [[ "$mtld3d_cfg" = *"present.maxFrameLatency=2"* ]]
)
echo "Part 2 (unit helpers, cvars, pe_is_64bit, WaW/BO1/IW4x/COD1Plus keep_hidpi & mtld3d_init_config parity) passed"

# ==============================================================================
# PART 3: End-to-end sandboxed kit/launch.sh runs in SIL_HOME="$tmp/testing space"
# ==============================================================================
sb="$tmp/testing space"
sb_kit="$sb/kit"
sb_bin="$sb/bin"
export SIL_HOME="$sb/home"
mkdir -p "$sb_kit" "$sb_bin" "$SIL_HOME/logs" "$SIL_HOME/cache"

cp "$sourceKit/launch.sh" "$sb_kit/launch.sh"
cp -R "$sourceKit/tools" "$sb_kit/tools"
# Lightweight stub payload tree (avoids copying multi-MB binaries while exercising real paths).
mkdir -p "$sb_kit/payload/mtld3d/x86_64-unix" \
         "$sb_kit/payload/mtld3d/i386-windows" \
         "$sb_kit/payload/mtld3d/x86_64-windows" \
         "$sb_kit/payload/mtld3d/prefix-markers/syswow64" \
         "$sb_kit/payload/mtld3d/prefix-markers/system32" \
         "$sb_kit/payload/dxvk64" \
         "$sb_kit/payload/dxmt/x86_64-unix" \
         "$sb_kit/payload/dxmt/x86_64-windows" \
         "$sb_kit/payload/dxmt/i386-windows" \
         "$sb_kit/payload/steam/cod1-wmgl" \
         "$sb_kit/payload/steam/cod1-gl" \
         "$sb_kit/payload/bo2" \
         "$sb_kit/payload/iw6"
printf 'mtld3d-so'  > "$sb_kit/payload/mtld3d/x86_64-unix/mtld3d.so"
printf 'd3d9-32'    > "$sb_kit/payload/mtld3d/i386-windows/d3d9.dll"
printf 'mtld3d-32'  > "$sb_kit/payload/mtld3d/i386-windows/mtld3d.dll"
printf 'd3d9-64'    > "$sb_kit/payload/mtld3d/x86_64-windows/d3d9.dll"
printf 'mtld3d-64'  > "$sb_kit/payload/mtld3d/x86_64-windows/mtld3d.dll"
printf 'marker-32'  > "$sb_kit/payload/mtld3d/prefix-markers/syswow64/mtld3d.dll"
printf 'marker-64'  > "$sb_kit/payload/mtld3d/prefix-markers/system32/mtld3d.dll"
printf 'dxvk64-d3d' > "$sb_kit/payload/dxvk64/d3d9.dll"
printf 'wm-so'      > "$sb_kit/payload/dxmt/x86_64-unix/winemetal.so"
printf 'wm-64'      > "$sb_kit/payload/dxmt/x86_64-windows/winemetal.dll"
printf 'd11-64'     > "$sb_kit/payload/dxmt/x86_64-windows/d3d11.dll"
printf 'wm-32'      > "$sb_kit/payload/dxmt/i386-windows/winemetal.dll"
printf 'd11-32'     > "$sb_kit/payload/dxmt/i386-windows/d3d11.dll"
printf 'wmgl-dy'    > "$sb_kit/payload/steam/cod1-wmgl/libwinemetalgl.dylib"
printf 'wmgl-so'    > "$sb_kit/payload/steam/cod1-wmgl/winemetalgl.so"
printf 'wmgl-dll'   > "$sb_kit/payload/steam/cod1-wmgl/winemetalgl.dll"
printf 'wmgl-gl'    > "$sb_kit/payload/steam/cod1-wmgl/opengl32.dll"
printf 'bo2-chp'    > "$sb_kit/payload/bo2/hardware.chp"

# Hermetic host command stubs (never touch real processes, macOS defaults, or codesign).
cat > "$sb_bin/curl" <<'STUB'
#!/bin/bash
exit 1
STUB
cat > "$sb_bin/defaults" <<'STUB'
#!/bin/bash
exit 0
STUB
cat > "$sb_bin/codesign" <<'STUB'
#!/bin/bash
exit 0
STUB
cat > "$sb_bin/xattr" <<'STUB'
#!/bin/bash
exit 1
STUB
cat > "$sb_bin/pkill" <<'STUB'
#!/bin/bash
exit 0
STUB
cat > "$sb_bin/pgrep" <<'STUB'
#!/bin/bash
exit 1
STUB
cat > "$sb_bin/sleep" <<'STUB'
#!/bin/bash
/bin/sleep 0.02
STUB
cat > "$sb_bin/sw_vers" <<'STUB'
#!/bin/bash
printf '15.8.3\n'
STUB
cat > "$sb_bin/ps" <<'STUB'
#!/bin/bash
if [ "${1:-}" = "-axo" ] && [ -n "${STUB_STEAM_EXE:-}" ]; then
  cnt=0
  [ -f "$SIL_HOME/stub-ps-count" ] && cnt=$(cat "$SIL_HOME/stub-ps-count")
  cnt=$((cnt + 1))
  printf '%s' "$cnt" > "$SIL_HOME/stub-ps-count"
  if [ "$cnt" -le 2 ]; then
    printf '42424 %s\n' "$STUB_STEAM_EXE"
  fi
  exit 0
fi
if [ "${1:-}" = "-o" ] && [ "${2:-}" = "%cpu=" ]; then
  printf '85.0\n'
  exit 0
fi
if [ "${1:-}" = "-o" ] && [ "${2:-}" = "comm=" ]; then
  printf '%s\n' "${STUB_STEAM_EXE:-}"
  exit 0
fi
exit 0
STUB
chmod 700 "$sb_bin/"*

# Controllable displaymode stub.
cat > "$sb_kit/tools/displaymode" <<'STUB'
#!/bin/bash
w=${STUB_DW:-2560}
h=${STUB_DH:-1440}
hz=${STUB_HZ:-160}
kind=${STUB_PLAN_KIND:-kept}
case "${1:-}" in
  restore|restore-gamma) exit 0 ;;
  current) printf '%s %s %s\n' "$w" "$h" "$hz" ;;
  name) printf 'Stub Display\n' ;;
  plan-full) printf '%s %s %s %s %s %s %s\n' "$w" "$h" "$hz" "$w" "$h" "$hz" "$kind" ;;
  *)
    case "${STUB_HOLD_RESULT:-kept}" in
      fail)   printf 'displaymode: could not switch mode (forSession err=-10004)\n' ;;
      none)   printf 'displaymode: no 1x %sx%s mode; watching pid %s\n' "$1" "$2" "${3:-0}" ;;
      switch) printf 'displaymode: %sx%s at 1x, %s Hz, until pid %s ends\n' "$1" "$2" "$hz" "${3:-0}" ;;
      *)      printf "displaymode: kept the desktop's %sx%s mode (HiDPI at %sx%s, %s Hz); watching pid %s\n" "$1" "$2" "$1" "$2" "$hz" "${3:-0}" ;;
    esac ;;
esac
STUB
chmod 700 "$sb_kit/tools/displaymode"

# Minimal stub Wine engine in SIL_HOME/engine.
eng="$SIL_HOME/engine"
mkdir -p "$eng/bin" "$eng/lib/wine/x86_64-unix" "$eng/lib/wine/x86_64-windows" "$eng/lib/wine/i386-windows"
printf '1.6.0\n' > "$eng/siliconium.version"
cp "$sb_kit/payload/dxmt/x86_64-unix/winemetal.so"     "$eng/lib/wine/x86_64-unix/winemetal.so"
cp "$sb_kit/payload/dxmt/x86_64-windows/winemetal.dll" "$eng/lib/wine/x86_64-windows/winemetal.dll"
cp "$sb_kit/payload/dxmt/x86_64-windows/d3d11.dll"     "$eng/lib/wine/x86_64-windows/d3d11.dll"
cp "$sb_kit/payload/dxmt/i386-windows/winemetal.dll"   "$eng/lib/wine/i386-windows/winemetal.dll"
cp "$sb_kit/payload/dxmt/i386-windows/d3d11.dll"       "$eng/lib/wine/i386-windows/d3d11.dll"
touch "$eng/lib/wine/x86_64-unix/"{winemac.so,winecoreaudio.so,ntdll.so,winebus.so} \
      "$eng/lib/wine/i386-windows/"{xinput1_3.dll,dsound.dll,d3d9.dll} \
      "$eng/lib/wine/x86_64-windows/winebus.sys"

cat > "$eng/bin/wineserver" <<'STUB'
#!/bin/bash
exit 0
STUB
cat > "$eng/bin/x87sidecar" <<'STUB'
#!/bin/bash
exit 0
STUB
cat > "$eng/lib/wine/x86_64-unix/wine" <<'STUB'
#!/bin/bash
case "${1:-}" in
  regedit|wineboot|cmd) exit 0 ;;
esac
{
  printf 'CX_ROOT=%s\n' "${CX_ROOT:-}"
  printf 'MTLD3D_CONFIG=%s\n' "${MTLD3D_CONFIG:-}"
  printf 'DXMT_CONFIG=%s\n' "${DXMT_CONFIG:-}"
  printf 'SIL_HIDE_ON_DEACTIVATE=%s\n' "${SIL_HIDE_ON_DEACTIVATE:-}"
  printf 'ARGV=%s\n' "$*"
} > "$SIL_HOME/wine-last.env"
exit 0
STUB
chmod 700 "$eng/bin/wineserver" "$eng/bin/x87sidecar" "$eng/lib/wine/x86_64-unix/wine"

seed_prefix() {
  local pfx=$1
  mkdir -p "$pfx/drive_c/windows/system32" "$pfx/drive_c/windows/syswow64" \
           "$pfx/drive_c/users/crossover/AppData/Local/Plutonium/bin" \
           "$pfx/drive_c/users/crossover/AppData/Local/Plutonium/storage"
  printf 'WINE REGISTRY Version 2\n\n[Software\\\\Wine]\n' > "$pfx/system.reg"
  printf 'WINE REGISTRY Version 2\n\n[Environment]\n' > "$pfx/user.reg"
}
seed_prefix "$SIL_HOME/prefix"
seed_prefix "$SIL_HOME/prefix-steam"
touch "$SIL_HOME/prefix/drive_c/users/crossover/AppData/Local/Plutonium/bin/plutonium-bootstrapper-win32.exe" \
      "$SIL_HOME/prefix/drive_c/users/crossover/AppData/Local/Plutonium/bin/plutonium-launcher-win32.exe"
printf '{"token":"fixture"}\n' > "$SIL_HOME/prefix/drive_c/users/crossover/AppData/Local/Plutonium/config.json"

for g in bo1 waw iw5 iw4 bo2 steam-bo1 steam-mw2 steam-mw3 own-mw2 own-cod1; do
  mkdir -p "$sb/games/$g/main" "$sb/games/$g/zone" "$sb/games/$g/players" "$sb/games/$g/players2"
done
touch "$sb/games/bo1/zone/common.ff" "$sb/games/waw/zone/common.ff" \
      "$sb/games/iw5/main/iw_00.iwd" "$sb/games/iw5/mss32.dll" "$sb/games/iw4/iw4x.exe" \
      "$sb/games/bo2/zone/common.ff" "$sb/games/steam-bo1/BlackOps.exe" \
      "$sb/games/own-cod1/CoDSP.exe"
/usr/bin/python3 -I - "$sb/games/own-mw2/iw4sp.exe" "$sb/games/steam-mw2/iw4sp.exe" "$sb/games/steam-mw2/iw4mp.exe" "$sb/games/steam-mw3/iw5sp.exe" "$sb/games/steam-mw3/iw5mp.exe" <<'PY'
import struct, sys
def write_pe(path, machine, opt_magic):
    b = bytearray(256)
    b[0:2] = b"MZ"
    struct.pack_into("<I", b, 60, 128)
    struct.pack_into("<IHH", b, 128, 0x4550, machine, 1)
    struct.pack_into("<H", b, 152, opt_magic)
    open(path, "wb").write(b)
write_pe(sys.argv[1], 0x014C, 0x010B)
write_pe(sys.argv[2], 0x8664, 0x020B)
write_pe(sys.argv[3], 0x8664, 0x020B)
write_pe(sys.argv[4], 0x8664, 0x020B)
write_pe(sys.argv[5], 0x8664, 0x020B)
PY

reg_has() { LC_ALL=C grep -Fq "$2" "$1/user.reg"; }
env_val() { sed -n "s/^$1=//p" "$SIL_HOME/wine-last.env"; }
run_launch() {
  rm -f "$SIL_HOME/wine-last.env" "$SIL_HOME/stub-ps-count" "$SIL_HOME/stub-steam-exe"
  if ! PATH="$sb_bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    GAME_MODE=0 X87="${X87:-0}" BO1_XAUDIO=0 WAW_XAUDIO=0 BO2_XAUDIO=0 RUMBLE_FIX=0 DSOUND_SSE=0 \
    /bin/bash "$sb_kit/launch.sh" "$@" >"$sb/run.out" 2>"$sb/run.err"; then
    echo "run_launch $* failed:" >&2
    cat "$sb/run.out" "$sb/run.err" >&2
    return 1
  fi
}

plut="$SIL_HOME/prefix/drive_c/users/crossover/AppData/Local/Plutonium/storage"

mkdir -p "$plut/t5/players"
: > "$plut/t5/players/.sil-defaults-config.cfg"
: > "$plut/t5/players/.sil-defaults-config_mp.cfg"
printf 'BO1_DIR=%s\nWAW_DIR=%s\nIW5_DIR=%s\nIW4_DIR=%s\nBO2_DIR=%s\nOWN_MW2_DIR=%s\nOWN_COD1_DIR=%s\n' \
  "$sb/games/bo1" "$sb/games/waw" "$sb/games/iw5" "$sb/games/iw4" "$sb/games/bo2" "$sb/games/own-mw2" "$sb/games/own-cod1" \
  > "$SIL_HOME/settings.conf"

# --- 3A. Plutonium BO1 (t5): fullscreen, borderless, and HIDE_ON_CMDTAB=0 all preserve present.maxFps=160 + maxFrameLatency=2 + com_maxfps 0 + r_shaderWarming 0 ---
for cfg_fs in 1 2; do
  printf 'seta r_fullscreen "%s"\nseta r_mode "2560x1440"\nseta r_vsync "1"\nseta com_maxfps "85"\nseta r_shaderWarming "1"\n' "$cfg_fs" > "$plut/t5/players/config.cfg"
  STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch bo1 zombies Tester --lan
  [[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=160"* ]]
  [[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFrameLatency=2"* ]]
  reg_has "$SIL_HOME/prefix" 'present.maxFps=160'
  grep -q '^seta com_maxfps "0"$' "$plut/t5/players/config.cfg"
  grep -q '^seta r_vsync "0"$' "$plut/t5/players/config.cfg"
  grep -q '^seta r_shaderWarming "0"$' "$plut/t5/players/config.cfg"
  ! grep -q 'mtld3d unpaced' "$sb/run.err"
done

printf 'seta r_fullscreen "1"\nseta r_mode "2560x1440"\nseta r_vsync "1"\n' > "$plut/t5/players/config.cfg"
STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 HIDE_ON_CMDTAB=0 run_launch bo1 zombies Tester --lan
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=160"* ]]
grep -q '^seta com_maxfps "0"$' "$plut/t5/players/config.cfg"

# --- 3B. Plutonium WaW (t4): preserves present.maxFps=160, present.maxFrameLatency=2, query.flushImmediate=true ---
mkdir -p "$plut/t4/players/profiles/\$\$\$"
for pdir in "$plut/t4/players" "$plut/t4/players/profiles/\$\$\$"; do
  : > "$pdir/.sil-defaults-config.cfg"
  : > "$pdir/.sil-perf-waw-v1-config.cfg"
  printf 'seta r_fullscreen "2"\nseta r_mode "1920x1080"\nseta r_vsync "1"\n' > "$pdir/config.cfg"
done
STUB_DW=1920 STUB_DH=1080 STUB_HZ=160 run_launch waw zombies Tester --lan
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=160"* ]]
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFrameLatency=2"* ]]
[[ "$(env_val MTLD3D_CONFIG)" = *"query.flushImmediate=true"* ]]
grep -q '^seta com_maxfps "0"$' "$plut/t4/players/config.cfg"

# --- 3C. Plutonium IW5 (iw5): fullscreen & borderless preserve present.maxFps=160 + maxFrameLatency=2 + r_preloadShaders=0 default (IW5_PRELOAD=1 opt-in) + com_maxfps 0 + borderless (0,0) & Hz ---
mkdir -p "$plut/iw5/players"
: > "$plut/iw5/players/.sil-defaults-config_mp.cfg"
for dm in "fullscreen" "windowed (no border)"; do
  printf 'seta r_displayMode "%s"\nseta r_mode "2560x1440"\nseta r_displayRefresh "60 Hz"\nseta vid_xpos "7"\nseta vid_ypos "3"\nseta r_vsync "1"\nseta r_preloadShaders "1"\n' "$dm" > "$plut/iw5/players/config_mp.cfg"
  STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch iw5 mp Tester --lan
  [[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=160"* ]]
  [[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFrameLatency=2"* ]]
  grep -q '^seta com_maxfps "0"$' "$plut/iw5/players/config_mp.cfg"
  grep -q '^seta r_vsync "0"$' "$plut/iw5/players/config_mp.cfg"
  grep -q '^seta r_preloadShaders "0"$' "$plut/iw5/players/config_mp.cfg"
  grep -q '^seta r_displayRefresh "160 Hz"$' "$plut/iw5/players/config_mp.cfg"
  if [ "$dm" = "windowed (no border)" ]; then
    grep -q '^seta vid_xpos "0"$' "$plut/iw5/players/config_mp.cfg"
    grep -q '^seta vid_ypos "0"$' "$plut/iw5/players/config_mp.cfg"
  fi
done
IW5_PRELOAD=1 STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch iw5 mp Tester --lan
grep -q '^seta r_preloadShaders "1"$' "$plut/iw5/players/config_mp.cfg"

# --- 3D. IW4X (iw4): windowed, borderless, fullscreen, preload (0 default / 1 opt-in), r_gpuSync off, maxFrameLatency >90Hz vs <=90Hz, 64-bit vs 32-bit x87sidecar, VBlank kill-switch, and display_1x_unavailable ---
: > "$sb/games/iw4/players/.sil-defaults-iw4x_config.cfg"
# Genuine framed windowed: preserves vid_xpos/vid_ypos untouched, defaults r_preloadShaders=0, r_gpuSync=off, maxFrameLatency=2 @ 160 Hz
printf 'seta r_fullscreen "0"\nseta r_displayMode "windowed"\nseta r_noborder "0"\nseta vid_xpos "7"\nseta vid_ypos "3"\nseta r_mode "2560x1440"\nseta r_vsync "1"\nseta r_gpuSync "adaptive"\nseta r_gpuSync2 "1"\nseta r_preloadShaders "1"\nseta com_maxfps "160"\n' > "$sb/games/iw4/players/iw4x_config.cfg"
STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch iw4 play
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=160"* ]]
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFrameLatency=2"* ]]
[[ "$(env_val MTLD3D_CONFIG)" != *"present.maxFps=0"* ]]
[[ "$(env_val MTLD3D_CONFIG)" != *"query.flushImmediate=true"* ]]
reg_has "$SIL_HOME/prefix" 'present.maxFps=160'
reg_has "$SIL_HOME/prefix" 'present.maxFrameLatency=2'
grep -q '^seta com_maxfps "0"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta r_vsync "0"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta r_preloadShaders "0"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta r_multiGpu "1"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta in_gpuSync "0"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta r_gpuSync "off"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta r_gpuSync2 "0"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta vid_xpos "7"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta vid_ypos "3"$' "$sb/games/iw4/players/iw4x_config.cfg"
! grep -q 'mtld3d unpaced' "$sb/run.err"

# IW4_PRELOAD=1 opt-in, <=90 Hz keeps maxFrameLatency=1, SIL_MTLD3D_VBLANK_GUARD=0 & SIL_MTLD3D_BG_PREWARM=0 promoted via __CX_UNIX_*
IW4_PRELOAD=1 SIL_MTLD3D_VBLANK_GUARD=0 SIL_MTLD3D_BG_PREWARM=0 STUB_DW=2560 STUB_DH=1440 STUB_HZ=60 run_launch iw4 play
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=60"* ]]
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFrameLatency=1"* ]]
grep -q '^seta r_preloadShaders "1"$' "$sb/games/iw4/players/iw4x_config.cfg"
reg_has "$SIL_HOME/prefix" '"__CX_UNIX_SIL_MTLD3D_VBLANK_GUARD"="0"'
reg_has "$SIL_HOME/prefix" '"__CX_UNIX_SIL_MTLD3D_BG_PREWARM"="0"'

# 64-bit PE32+ iw4x.exe is excluded from X87_SIDECAR_PROGRAMS while 32-bit PE32 iw4x.exe stays included
/usr/bin/python3 -I - "$sb/games/iw4/iw4x.exe" 0x8664 0x020B <<'PY'
import struct, sys
b = bytearray(256); b[0:2] = b"MZ"
struct.pack_into("<I", b, 60, 128)
struct.pack_into("<IHH", b, 128, 0x4550, int(sys.argv[2], 0), 1)
struct.pack_into("<H", b, 152, int(sys.argv[3], 0))
open(sys.argv[1], "wb").write(b)
PY
X87=1 STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch iw4 play
reg_has "$SIL_HOME/prefix" '"X87_SIDECAR_PROGRAMS"="plutonium-bootstrapper-win32.exe:t6sp.exe:iw5mp.exe:iw4x-sp.exe"'
! reg_has "$SIL_HOME/prefix" '"__CX_UNIX_SIL_MTLD3D_VBLANK_GUARD"='
! reg_has "$SIL_HOME/prefix" '"__CX_UNIX_SIL_MTLD3D_BG_PREWARM"='

/usr/bin/python3 -I - "$sb/games/iw4/iw4x.exe" 0x014C 0x010B <<'PY'
import struct, sys
b = bytearray(256); b[0:2] = b"MZ"
struct.pack_into("<I", b, 60, 128)
struct.pack_into("<IHH", b, 128, 0x4550, int(sys.argv[2], 0), 1)
struct.pack_into("<H", b, 152, int(sys.argv[3], 0))
open(sys.argv[1], "wb").write(b)
PY
X87=1 STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch iw4 play
reg_has "$SIL_HOME/prefix" '"X87_SIDECAR_PROGRAMS"="plutonium-bootstrapper-win32.exe:t6sp.exe:iw5mp.exe:iw4x.exe:iw4x-sp.exe"'

# Borderless Fullscreen on primary monitor: zeroes rogue vid_xpos/vid_ypos to (0,0)
printf 'seta r_fullscreen "0"\nseta r_displayMode "windowed (no border)"\nseta r_noborder "1"\nseta vid_xpos "7"\nseta vid_ypos "3"\nseta r_mode "2560x1440"\nseta r_vsync "1"\n' > "$sb/games/iw4/players/iw4x_config.cfg"
STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch iw4 play
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=160"* ]]
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFrameLatency=2"* ]]
[[ "$(env_val MTLD3D_CONFIG)" != *"query.flushImmediate=true"* ]]
grep -q '^seta vid_xpos "0"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta vid_ypos "0"$' "$sb/games/iw4/players/iw4x_config.cfg"

# Borderless Fullscreen on secondary monitor (r_monitor 1): preserves custom vid_xpos/vid_ypos
printf 'seta r_fullscreen "0"\nseta r_displayMode "windowed (no border)"\nseta r_monitor "1"\nseta vid_xpos "2560"\nseta vid_ypos "0"\nseta r_mode "2560x1440"\n' > "$sb/games/iw4/players/iw4x_config.cfg"
STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch iw4 play
grep -q '^seta vid_xpos "2560"$' "$sb/games/iw4/players/iw4x_config.cfg"

# display_1x_unavailable fallback: writes r_displayMode "windowed (no border)" + (0,0) + compat cvars
printf 'seta r_fullscreen "1"\nseta r_displayMode "fullscreen"\nseta r_noborder "0"\nseta vid_xpos "7"\nseta vid_ypos "3"\nseta r_mode "2560x1440"\nseta r_vsync "1"\nseta r_gpuSync2 "1"\n' > "$sb/games/iw4/players/iw4x_config.cfg"
STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 STUB_HOLD_RESULT=fail run_launch iw4 play
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=160"* ]]
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFrameLatency=2"* ]]
grep -q '^seta r_displayMode "windowed (no border)"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta r_fullscreen "0"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta r_noborder "1"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta vid_xpos "0"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta vid_ypos "0"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta com_maxfps "0"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta r_gpuSync "off"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta r_gpuSync2 "0"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta r_preloadShaders "0"$' "$sb/games/iw4/players/iw4x_config.cfg"

# --- 3E. Steam/Own pipeline: Own MW2 windowed, 64-bit Steam MW2 mtld3d parity + cross-seed + fallback, and Steam BO1 ---
printf 'seta r_fullscreen "1"\r\nseta r_displayMode "windowed"\r\nseta r_mode "2560x1440"\r\nseta r_vsync "1"\r\n' > "$sb/games/own-mw2/players/config.cfg"
STUB_STEAM_EXE=iw4sp.exe STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch own mw2-sp
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=160"* ]]
reg_has "$SIL_HOME/prefix-steam" 'present.maxFps=160'
[[ "$(env_val ARGV)" = *"+set com_maxfps 0"* ]]
[[ "$(env_val ARGV)" = *"+set r_vsync 0"* ]]

cat > "$sb_kit/steam.sh" <<STUB
#!/bin/bash
case "\${1:-}:\${2:-}" in
  gamedir:10180|gamedir:10190) printf '%s\n' "$sb/games/steam-mw2" ;;
  gamedir:42680|gamedir:42690) printf '%s\n' "$sb/games/steam-mw3" ;;
  gamedir:*) printf '%s\n' "$sb/games/steam-bo1" ;;
  *) exit 0 ;;
esac
STUB
chmod 700 "$sb_kit/steam.sh"
printf '\nsteam_ready() { return 0; }\n' >> "$sb_kit/tools/steam-session.sh"

# 64-bit Steam MW2 (iw4sp.exe / iw4mp.exe) gets IW4X's mtld3d v0.15.5 path by default
# without attaching 32-bit x87sidecar, cross-seeds mtld3d_shaders.bin across IW4X / SP / MP,
# writes mtld3d engine/preload/quality cvars, and cleanly falls back to DXVK64 on STEAM_MW2_D3D9_MTLD3D=0.
mkdir -p "$SIL_HOME/cache/iw4"
printf 'iw4-seed-shaders' > "$SIL_HOME/cache/iw4/mtld3d_shaders.bin"
rm -rf "$SIL_HOME/cache/steam-mw2"
printf 'seta r_fullscreen "1"\r\nseta r_mode "1024x768"\r\nseta r_vsync "1"\r\nseta r_multiGpu "0"\r\nseta in_gpuSync "1"\r\nseta r_gpuSync2 "1"\r\nseta r_preloadShaders "0"\r\n' > "$sb/games/steam-mw2/players/config.cfg"
X87=1 STUB_STEAM_EXE=iw4sp.exe STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch steam mw2-sp
[[ "$(env_val CX_ROOT)" = *"/cache/mtld3d-engine" ]]
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=160"* ]]
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFrameLatency=2"* ]]
[[ "$(env_val MTLD3D_CONFIG)" != *"query.flushImmediate=true"* ]]
[[ "$(env_val ARGV)" = *"+set com_maxfps 0"* ]]
[[ "$(env_val ARGV)" = *"+set r_vsync 0"* ]]
[[ "$(env_val ARGV)" = *"+set r_multiGpu 1"* ]]
[[ "$(env_val ARGV)" = *"+set in_gpuSync 0"* ]]
[[ "$(env_val ARGV)" = *"+set r_gpuSync off"* ]]
[[ "$(env_val ARGV)" = *"+set r_gpuSync2 0"* ]]
[[ "$(env_val ARGV)" = *"+set r_preloadShaders 1"* ]]
[[ "$(env_val ARGV)" = *"+set r_aspectRatio auto"* ]]
reg_has "$SIL_HOME/prefix-steam" 'present.maxFps=160'
reg_has "$SIL_HOME/prefix-steam" '[Software\\Wine\\AppDefaults\\iw4sp.exe\\DllOverrides]'
reg_has "$SIL_HOME/prefix-steam" '"d3d9"="builtin"'
! grep -Fq 'iw4sp.exe' <(grep '^"X87_SIDECAR_PROGRAMS"=' "$SIL_HOME/prefix-steam/user.reg")
tr -d '\r' < "$sb/games/steam-mw2/players/config.cfg" | grep -Fxq 'seta r_multiGpu "1"'
tr -d '\r' < "$sb/games/steam-mw2/players/config.cfg" | grep -Fxq 'seta in_gpuSync "0"'
tr -d '\r' < "$sb/games/steam-mw2/players/config.cfg" | grep -Fxq 'seta r_gpuSync "off"'
tr -d '\r' < "$sb/games/steam-mw2/players/config.cfg" | grep -Fxq 'seta r_gpuSync2 "0"'
tr -d '\r' < "$sb/games/steam-mw2/players/config.cfg" | grep -Fxq 'seta r_preloadShaders "1"'
tr -d '\r' < "$sb/games/steam-mw2/players/config.cfg" | grep -Fxq 'seta r_vsync "0"'
tr -d '\r' < "$sb/games/steam-mw2/players/config.cfg" | grep -Fxq 'seta r_aspectRatio "auto"'
tr -d '\r' < "$sb/games/steam-mw2/players/config.cfg" | grep -Fxq 'seta r_aaSamples "4"'
tr -d '\r' < "$sb/games/steam-mw2/players/config.cfg" | grep -Fxq 'seta r_picmip_manual "0"'
tr -d '\r' < "$sb/games/steam-mw2/players/config.cfg" | grep -Fxq 'seta r_texFilterAnisoMax "16"'
[ "$(cat "$SIL_HOME/cache/steam-mw2/sp-mtld3d_shaders.bin")" = "iw4-seed-shaders" ]
[ ! -e "$sb/games/steam-mw2/mtld3d_shaders.bin" ]

# Steam MW2 MP cross-seeds from Steam MW2 SP's mtld3d_shaders.bin when IW4X cache is absent
rm -f "$SIL_HOME/cache/iw4/mtld3d_shaders.bin"
printf 'sp-seed-shaders' > "$SIL_HOME/cache/steam-mw2/sp-mtld3d_shaders.bin"
STUB_STEAM_EXE=iw4mp.exe STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch steam mw2-mp
[[ "$(env_val CX_ROOT)" = *"/cache/mtld3d-engine" ]]
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=160"* ]]
[ "$(cat "$SIL_HOME/cache/steam-mw2/mp-mtld3d_shaders.bin")" = "sp-seed-shaders" ]

# STEAM_MW2_D3D9_MTLD3D=0 cleanly falls back to 64-bit DXVK (d3d9=native, no MTLD3D_CONFIG)
printf 'STEAM_MW2_D3D9_MTLD3D=0\n' >> "$SIL_HOME/settings.conf"
STUB_STEAM_EXE=iw4sp.exe STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch steam mw2-sp
[ -z "$(env_val MTLD3D_CONFIG)" ]
! reg_has "$SIL_HOME/prefix-steam" '"MTLD3D_CONFIG"='
reg_has "$SIL_HOME/prefix-steam" '"d3d9"="native"'
sed -i '' '/^STEAM_MW2_D3D9_MTLD3D=/d' "$SIL_HOME/settings.conf"

# 64-bit Steam MW3 (iw5sp.exe / iw5mp.exe) gets Plutonium IW5's mtld3d v0.15.5 path by default,
# excludes 64-bit iw5sp.exe from X87_SIDECAR_PROGRAMS, cross-seeds across IW5 / SP / MP,
# writes mtld3d preload/VSync/quality cvars, and falls back to DXVK64 on STEAM_MW3_D3D9_MTLD3D=0.
mkdir -p "$SIL_HOME/cache/iw5"
printf 'iw5-seed-shaders' > "$SIL_HOME/cache/iw5/mtld3d_shaders.bin"
rm -rf "$SIL_HOME/cache/steam-mw3"
printf 'seta r_fullscreen "1"\r\nseta r_mode "1024x768"\r\nseta r_vsync "1"\r\nseta r_preloadShaders "0"\r\n' > "$sb/games/steam-mw3/players2/config.cfg"
X87=1 STUB_STEAM_EXE=iw5sp.exe STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch steam mw3-sp
[[ "$(env_val CX_ROOT)" = *"/cache/mtld3d-engine" ]]
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=160"* ]]
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFrameLatency=2"* ]]
[[ "$(env_val MTLD3D_CONFIG)" != *"query.flushImmediate=true"* ]]
[[ "$(env_val ARGV)" = *"+set com_maxfps 0"* ]]
[[ "$(env_val ARGV)" = *"+set r_vsync 0"* ]]
[[ "$(env_val ARGV)" = *"+set r_preloadShaders 1"* ]]
[[ "$(env_val ARGV)" = *"+set r_aspectRatio auto"* ]]
reg_has "$SIL_HOME/prefix-steam" '[Software\\Wine\\AppDefaults\\iw5sp.exe\\DllOverrides]'
! grep -Fq 'iw5sp.exe' <(grep '^"X87_SIDECAR_PROGRAMS"=' "$SIL_HOME/prefix-steam/user.reg")
tr -d '\r' < "$sb/games/steam-mw3/players2/config.cfg" | grep -Fxq 'seta r_preloadShaders "1"'
tr -d '\r' < "$sb/games/steam-mw3/players2/config.cfg" | grep -Fxq 'seta r_vsync "0"'
tr -d '\r' < "$sb/games/steam-mw3/players2/config.cfg" | grep -Fxq 'seta r_aspectRatio "auto"'
tr -d '\r' < "$sb/games/steam-mw3/players2/config.cfg" | grep -Fxq 'seta r_aaSamples "2"'
tr -d '\r' < "$sb/games/steam-mw3/players2/config.cfg" | grep -Fxq 'seta r_picmip_manual "0"'
tr -d '\r' < "$sb/games/steam-mw3/players2/config.cfg" | grep -Fxq 'seta r_texFilterAnisoMax "16"'
[ "$(cat "$SIL_HOME/cache/steam-mw3/sp-mtld3d_shaders.bin")" = "iw5-seed-shaders" ]
[ ! -e "$sb/games/steam-mw3/mtld3d_shaders.bin" ]

rm -f "$SIL_HOME/cache/iw5/mtld3d_shaders.bin"
printf 'mw3-sp-seed-shaders' > "$SIL_HOME/cache/steam-mw3/sp-mtld3d_shaders.bin"
STUB_STEAM_EXE=iw5mp.exe STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch steam mw3-mp
[[ "$(env_val CX_ROOT)" = *"/cache/mtld3d-engine" ]]
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=160"* ]]
[ "$(cat "$SIL_HOME/cache/steam-mw3/mp-mtld3d_shaders.bin")" = "mw3-sp-seed-shaders" ]

printf 'STEAM_MW3_D3D9_MTLD3D=0\n' >> "$SIL_HOME/settings.conf"
STUB_STEAM_EXE=iw5sp.exe STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch steam mw3-sp
[ -z "$(env_val MTLD3D_CONFIG)" ]
! reg_has "$SIL_HOME/prefix-steam" '"MTLD3D_CONFIG"='
sed -i '' '/^STEAM_MW3_D3D9_MTLD3D=/d' "$SIL_HOME/settings.conf"

printf 'STEAM_BO1_HIDE_ON_CMDTAB=0\n' >> "$SIL_HOME/settings.conf"
printf 'seta r_fullscreen "1"\r\nseta r_mode "2560x1440"\r\nseta r_vsync "1"\r\n' > "$sb/games/steam-bo1/players/config.cfg"
STUB_STEAM_EXE=BlackOps.exe STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch steam bo1-sp
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=160"* ]]
reg_has "$SIL_HOME/prefix-steam" 'present.maxFps=160'
[[ "$(env_val ARGV)" = *"+set com_maxfps 0"* ]]
[[ "$(env_val ARGV)" = *"+set r_vsync 0"* ]]

# --- 3F. Negative end-to-end isolation: DXMT (BO2), DXVK (D3D9_MTLD3D=0), WineMetalGL, CoD1 GLDirect+mtld3d & Apple GL ---
mkdir -p "$plut/t6/players"
: > "$plut/t6/players/.sil-defaults-plutonium_zm.cfg"
printf 'seta r_fullscreen "2"\nseta r_mode "2560x1440"\n' > "$plut/t6/players/plutonium_zm.cfg"
STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 HIDE_ON_CMDTAB=0 run_launch bo2 zombies Tester --lan
[ -z "$(env_val MTLD3D_CONFIG)" ]
[[ "$(env_val DXMT_CONFIG)" = *"d3d11.presentSyncMode=1"* ]]
! reg_has "$SIL_HOME/prefix" '"MTLD3D_CONFIG"='

printf 'seta r_fullscreen "2"\nseta r_mode "2560x1440"\n' > "$plut/t5/players/config.cfg"
STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 D3D9_MTLD3D=0 run_launch bo1 zombies Tester --lan
[ -z "$(env_val MTLD3D_CONFIG)" ]
! reg_has "$SIL_HOME/prefix" '"MTLD3D_CONFIG"='

mkdir -p "$sb/games/own-cod1/Main"
printf 'seta r_fullscreen "0"\r\nseta r_mode "-1"\r\n' > "$sb/games/own-cod1/Main/config.cfg"
STUB_STEAM_EXE=CoDSP.exe STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 HIDE_ON_CMDTAB=0 run_launch own cod1-sp
[ -z "$(env_val MTLD3D_CONFIG)" ]
! reg_has "$SIL_HOME/prefix-steam" '"MTLD3D_CONFIG"='

mkdir -p "$sb/games/own-cod1/redist"
printf 'gld-gl' > "$sb_kit/payload/steam/cod1-gl/opengl32.dll"
printf 'gld-ini' > "$sb_kit/payload/steam/cod1-gl/gldirect.ini"
printf 'dx9' > "$SIL_HOME/prefix-steam/drive_c/windows/syswow64/d3dx9_43.dll"
printf 'dxc' > "$SIL_HOME/prefix-steam/drive_c/windows/syswow64/d3dcompiler_43.dll"
printf 'seta r_fullscreen "1"\r\nseta r_mode "-1"\r\nseta r_customwidth "1280"\r\nseta r_customheight "720"\r\n' > "$sb/games/own-cod1/Main/config.cfg"
STUB_STEAM_EXE=CoDSP.exe STUB_DW=2560 STUB_DH=1440 STUB_HZ=144 COD1_WINEMETALGL=0 COD1_GLDIRECT=1 Q3_RES=1280x720 run_launch own cod1-sp
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=144"* ]]
reg_has "$SIL_HOME/prefix-steam" 'present.maxFps=144'

rm -f "$sb_kit/payload/steam/cod1-gl/opengl32.dll"
STUB_STEAM_EXE=CoDSP.exe STUB_DW=2560 STUB_DH=1440 STUB_HZ=144 COD1_WINEMETALGL=0 COD1_GLDIRECT=1 HIDE_ON_CMDTAB=0 run_launch own cod1-sp
[ -z "$(env_val MTLD3D_CONFIG)" ]
! reg_has "$SIL_HOME/prefix-steam" '"MTLD3D_CONFIG"='

echo "Part 3 (end-to-end sandboxed launch.sh across BO1, WaW, IW5, IW4X, Steam BO1, Own MW2, BO2 DXMT, DXVK, WineMetalGL, CoD1 GLDirect+mtld3d & Apple GL fallback) passed"
echo "All mtld3d Cmd+Tab tests passed"
