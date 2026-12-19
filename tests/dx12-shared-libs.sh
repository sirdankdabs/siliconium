#!/bin/bash
# Unit tests for shared DX12 Bash 3.2 libraries:
#   kit/tools/dx12-common.sh
#   kit/tools/dx12-display.sh
#   kit/tools/crossarch-engine.sh
# Fully offline, isolated to temp directories, zero host display/Wine side effects.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-"$root/kit"}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/dx12-shared-libs.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT

# 1. Syntax & strict-mode sourcing checks
/bin/bash -n \
  "$kit/tools/dx12-common.sh" \
  "$kit/tools/dx12-display.sh" \
  "$kit/tools/crossarch-engine.sh"

err=$(/bin/bash -euo pipefail -c '
  kit="'"$kit"'"
  . "$kit/tools/dx12-common.sh"
  . "$kit/tools/dx12-display.sh"
  . "$kit/tools/crossarch-engine.sh"
' 2>&1)
test -z "$err"
echo "PASS shared DX12 libraries syntax and strict set -euo pipefail sourcing"

# 2. dx12-common.sh: sil_dx12_load_settings (CRLF, no-newline EOF, caller env precedence, *_DIR)
(
  . "$kit/tools/dx12-common.sh"
  conf="$tmp/settings.conf"
  {
    printf '# top comment\r\n'
    printf '   # indented comment\r\n'
    printf '\r\n'
    printf 'NOT_A_PAIR\r\n'
    printf 'bad_lower=1\r\n'
    printf '1BAD_KEY=2\r\n'
    printf 'FOO-BAR=3\r\n'
    printf 'PRE_SET=from_file\r\n'
    printf 'PRE_EMPTY=from_file\r\n'
    printf '  SPACED_KEY  =  hello world  # inline comment  \r\n'
    printf 'CRLF_NUM=120\r\n'
    printf 'OWN_GAME_DIR=/Volumes/Games #1/CoD  \r\n'
    printf 'EOF_KEY=last_val'
  } > "$conf"

  unset SPACED_KEY CRLF_NUM OWN_GAME_DIR EOF_KEY bad_lower
  export PRE_SET="from_caller"
  export PRE_EMPTY=""
  sil_dx12_load_settings "$conf"
  sil_dx12_load_settings "$tmp/nonexistent.conf"

  test "$PRE_SET" = "from_caller"
  test "${PRE_EMPTY+x}" = "x" && test "$PRE_EMPTY" = ""
  test "$SPACED_KEY" = "  hello world"
  test "$CRLF_NUM" = "120"
  test "$OWN_GAME_DIR" = "/Volumes/Games #1/CoD  "
  test "$EOF_KEY" = "last_val"
  test -z "${bad_lower+x}"
)
echo "PASS sil_dx12_load_settings (CRLF, EOF without newline, env precedence, comments, *_DIR)"

# 3. dx12-common.sh: sil_dx12_detect_hw across M1-M6+ & malformed fallbacks
(
  . "$kit/tools/dx12-common.sh"
  sysctl() {
    case "$2" in
      hw.memsize) printf '%s\n' "$mock_mem" ;;
      hw.perflevel0.physicalcpu) printf '%s\n' "$mock_pc" ;;
      hw.physicalcpu) printf '%s\n' "${mock_phys:-$mock_pc}" ;;
      machdep.cpu.brand_string) printf '%s\n' "$mock_brand" ;;
      *) return 1 ;;
    esac
  }
  ioreg() { printf '    "gpu-core-count" = %s\n' "$mock_gc"; }

  check_hw() {
    local brand=$1 mem_gb_in=$2 gc=$3 pc=$4 t4=$5 mode=$6 expect=$7
    mock_brand="$brand"
    mock_mem="$mem_gb_in"
    mock_gc="$gc"
    mock_pc="$pc"
    mock_phys="$pc"
    sil_dx12_detect_hw "$t4" "$mode"
    local got="${chip_gen}/${gpu_weight}/${gpu_score}/${gpu_tier}/${mem_gb}/${ram_gb}/${gpu_cores}/${pcores}/${hw_detected}"
    if [ "$got" != "$expect" ]; then
      echo "FAIL detect_hw($brand,$gc,$pc,t4=$t4,$mode): got $got expected $expect" >&2
      exit 1
    fi
  }

  # M1..M7+ Apple Silicon tiers + tier4 threshold differences (0 vs 640 vs 650)
  check_hw "Apple M1"        $((8*1073741824))   7  4 640 standard "1/10/70/1/8/8/7/4/1"
  check_hw "Apple M2 Pro"    $((16*1073741824)) 19  8 640 standard "2/12/228/1/16/16/19/8/1"
  check_hw "Apple M3 Pro"    $((18*1073741824)) 18  6 640 standard "3/14/252/2/18/18/18/6/1"
  check_hw "Apple M4 Max"    $((48*1073741824)) 40 12 0   standard "4/16/640/3/48/48/40/12/1"
  check_hw "Apple M4 Max"    $((48*1073741824)) 40 12 640 standard "4/16/640/4/48/48/40/12/1"
  check_hw "Apple M4 Max"    $((48*1073741824)) 40 12 650 standard "4/16/640/3/48/48/40/12/1"
  check_hw "Apple M5 Pro"    $((24*1073741824)) 20 12 650 standard "5/19/380/2/24/24/20/12/1"
  check_hw "Apple M5 Max"    $((64*1073741824)) 40 16 650 standard "5/19/760/4/64/64/40/16/1"
  check_hw "Apple M5 Max"    $((64*1073741824)) 40 16 0   standard "5/19/760/3/64/64/40/16/1"
  check_hw "Apple M6 Max"    $((64*1073741824)) 40 16 650 standard "6/22/880/4/64/64/40/16/1"
  check_hw "Apple M7 Ultra"  $((128*1073741824)) 80 24 650 standard "7/22/1760/4/128/128/80/24/1"

  # Malformed inputs: standard vs strict fallback
  check_hw "Unknown CPU"     "bad"             "0x10" "unknown" 640 standard "1/10/160/1/16/16/16/8/0"
  check_hw "Apple M1 Pro"    "bad"             "12.3" "unknown" 650 strict   "1/10/80/1/16/16/8/4/0"
)
echo "PASS sil_dx12_detect_hw across M1-M7+ generations, tier4 thresholds, and malformed fallbacks"

# 4. dx12-common.sh: sil_dx12_sync_module under set -euo pipefail (atomic, symlink/hardlink safe, codesign)
(
  sync_dir="$tmp/sync"
  mkdir -p "$sync_dir"
  printf 'payload-v1\n' > "$sync_dir/src"
  printf 'outside\n' > "$sync_dir/outside"
  ln -s "$sync_dir/outside" "$sync_dir/symdst"
  printf 'old-peer\n' > "$sync_dir/peer"
  ln "$sync_dir/peer" "$sync_dir/harddst"

  err=$(/bin/bash -euo pipefail -c '
    . "'"$kit"'/tools/dx12-common.sh"
    sil_dx12_sync_module "'"$sync_dir"'/src" "'"$sync_dir"'/dst" ".unit-mod"
    sil_dx12_sync_module "'"$sync_dir"'/src" "'"$sync_dir"'/dst" ".unit-mod"
    sil_dx12_sync_module "'"$sync_dir"'/src" "'"$sync_dir"'/harddst" ".unit-mod"
    if sil_dx12_sync_module "'"$sync_dir"'/src" "'"$sync_dir"'/symdst" ".unit-mod"; then exit 1; fi
    ( cd "'"$sync_dir"'" && sil_dx12_sync_module src bare_dst ".unit-mod" )
  ' 2>&1)
  test -z "$err"
  cmp "$sync_dir/src" "$sync_dir/dst"
  cmp "$sync_dir/src" "$sync_dir/harddst"
  cmp "$sync_dir/src" "$sync_dir/bare_dst"
  test "$(cat "$sync_dir/peer")" = "old-peer"
  test -L "$sync_dir/symdst" && test "$(cat "$sync_dir/outside")" = "outside"
  test -z "$(find "$sync_dir" -name '.unit-mod.*' -print)"

  # Verify optional ad-hoc codesign path on a real minimal Mach-O dylib (if clang available)
  if command -v clang >/dev/null 2>&1; then
    printf 'int sil_stub(void) { return 42; }\n' > "$sync_dir/stub.c"
    clang -dynamiclib -o "$sync_dir/stub.dylib" "$sync_dir/stub.c"
    /bin/bash -euo pipefail -c '
      . "'"$kit"'/tools/dx12-common.sh"
      sil_dx12_sync_module "'"$sync_dir"'/stub.dylib" "'"$sync_dir"'/signed.dylib" ".unit-sign" 1
    '
    /usr/bin/codesign -v "$sync_dir/signed.dylib" 2>/dev/null
  fi
)
echo "PASS sil_dx12_sync_module (zero stderr under set -u, atomic, symlink/hardlink safe, ad-hoc codesign)"

# 5. dx12-common.sh: validate_res, parse/apply_maxfps, os_build, find_file_ci, pre_metal_ca_abort
(
  . "$kit/tools/dx12-common.sh"
  test "$(sil_dx12_validate_res "1920 1080")" = "1920 1080"
  test "$(sil_dx12_validate_res "2560x1440")" = "2560 1440"
  test "$(sil_dx12_validate_res "  1600 X 900  ")" = "1600 900"
  test "$(sil_dx12_validate_res "1920×1080")" = "1920 1080"
  for bad in "" "none" "auto" "0 1080" "1920 0" "32768x1080" "1920x1080x60" "-1 720" "abc def"; do
    if sil_dx12_validate_res "$bad" >/dev/null; then
      echo "FAIL validate_res unexpectedly accepted: $bad" >&2
      exit 1
    fi
  done
  if sil_dx12_validate_res "4096 2160" 3840 >/dev/null; then exit 1; fi

  test "$(sil_dx12_parse_maxfps "60")" = "60"
  test "$(sil_dx12_parse_maxfps "  144  ")" = "144"
  for bad in "" "0" "auto" "off" "-60" "120fps" "0120"; do
    if sil_dx12_parse_maxfps "$bad" >/dev/null; then
      echo "FAIL parse_maxfps unexpectedly accepted: $bad" >&2
      exit 1
    fi
  done
  sil_dx12_apply_maxfps "120"
  test "$D3DM_MAX_FPS" = "120"
  sil_dx12_apply_maxfps "0"
  test -z "${D3DM_MAX_FPS+x}"
  export D3DM_MAX_FPS=99
  sil_dx12_apply_maxfps "auto"
  test -z "${D3DM_MAX_FPS+x}"

  TEST_OS_BUILD='../26C-62/beta!'
  test "$(sil_dx12_os_build TEST_OS_BUILD)" = "26C62beta"
  TEST_OS_BUILD=''
  test -z "$(sil_dx12_os_build TEST_OS_BUILD)"

  ci_dir="$tmp/ci"
  mkdir -p "$ci_dir"
  : > "$ci_dir/TargetFile.EXE"
  found=$(sil_dx12_find_file_ci "$ci_dir" "targetfile.exe")
  test -f "$found"
  if sil_dx12_find_file_ci "$ci_dir" "missing.exe" >/dev/null; then exit 1; fi

  logf="$tmp/ca.log"
  printf 'line1\nassertion failed: ThreadContextRegisterState.cpp:395\n' > "$logf"
  sil_dx12_pre_metal_ca_abort "$logf"
  printf '[D3DMetal: ready]\nassertion failed: ThreadContextRegisterState.cpp:395\n' > "$logf"
  if sil_dx12_pre_metal_ca_abort "$logf"; then exit 1; fi
  # Starting after line 1 skips the earlier Metal banner (attempt 2 offset check)
  sil_dx12_pre_metal_ca_abort "$logf" 1
)
echo "PASS sil_dx12_validate_res, parse/apply_maxfps, os_build, find_file_ci, pre_metal_ca_abort"

# 6. dx12-display.sh: plan, hold, restore-before-gamma, dm_switched gate, SIL_GAMEPOLICYCTL_BIN, EXIT trap safety
(
  . "$kit/tools/dx12-display.sh"
  disp_dir="$tmp/disp"
  mkdir -p "$disp_dir/logs"
  events="$disp_dir/events.log"
  state="$disp_dir/state"
  : > "$events"

  gpctl="$disp_dir/gpctl"
  cat > "$gpctl" <<SH
#!/bin/bash
printf 'gpctl:%s\n' "\$*" >> "$events"
SH
  dm="$disp_dir/displaymode"
  cat > "$dm" <<SH
#!/bin/bash
printf 'dm:%s|dyld=%s|keep=%s\n' "\$*" "\${DYLD_INSERT_LIBRARIES:-}" "\${SIL_KEEP_UNSCALED:-}" >> "$events"
case "\${1:-}" in
  current)
    printf '%s\n' "\${MOCK_CUR:-2560 1440 120}"
    ;;
  plan)
    if [ "\${MOCK_PLAN:-ok}" = "none" ]; then
      printf '0 0 0 none\n'
    elif [ "\${MOCK_PLAN:-ok}" = "fail" ]; then
      exit 1
    else
      printf '%s %s 120 1x\n' "\$2" "\$3"
    fi
    ;;
  info)
    n=\$(cat "$state" 2>/dev/null || echo 0)
    n=\$((n + 1))
    printf '%s\n' "\$n" > "$state"
    if [ "\$n" -ge 2 ]; then
      printf 'desktop_width=1920\ndesktop_height=1080\ndesktop_kind=1x\n'
    else
      printf 'desktop_width=2560\ndesktop_height=1440\ndesktop_kind=2x\n'
    fi
    ;;
  restore|restore-gamma)
    exit 0
    ;;
  *)
    sleep 30 &
    sp=\$!
    trap 'kill "\$sp" 2>/dev/null || true; printf "dm:holder-term\n" >> "$events"; exit 0' TERM
    wait "\$sp"
    ;;
esac
SH
  chmod +x "$gpctl" "$dm"

  # sil_dx12_gamemode with SIL_GAMEPOLICYCTL_BIN
  SIL_GAMEPOLICYCTL_BIN="$gpctl" sil_dx12_gamemode on
  SIL_GAMEPOLICYCTL_BIN="$gpctl" sil_dx12_gamemode auto
  grep -Fxq 'gpctl:game-mode set on' "$events"
  grep -Fxq 'gpctl:game-mode set auto' "$events"

  # sil_dx12_display_current (normal & garbage sanitization)
  sil_dx12_display_current "$dm"
  test "$cur_w/$cur_h/$cur_hz" = "2560/1440/120"
  MOCK_CUR="bad nope x" sil_dx12_display_current "$dm"
  test "$cur_w/$cur_h/$cur_hz" = "1920/1080/60"

  # sil_dx12_display_plan (ok / none / fail)
  sil_dx12_display_plan "$dm" 1920 1080 "$disp_dir/logs/dm.log" "TestTitle" 2560 1440
  test "$sil_plan_w/$sil_plan_h/$sil_plan_hz/$sil_plan_kind" = "1920/1080/120/1x"
  rc=0
  MOCK_PLAN=none sil_dx12_display_plan "$dm" 1920 1080 "$disp_dir/logs/dm.log" "TestTitle" 2560 1440 || rc=$?
  test "$rc" -eq 2
  grep -Fq 'TestTitle: 1920x1080 at 1x unavailable. Keeping 2560x1440 desktop.' "$disp_dir/logs/dm.log"
  rc=0
  MOCK_PLAN=fail sil_dx12_display_plan "$dm" 1920 1080 || rc=$?
  test "$rc" -eq 1

  # sil_dx12_display_hold + sil_dx12_display_restore ordering (restore BEFORE restore-gamma!)
  : > "$events"
  : > "$state"
  DYLD_INSERT_LIBRARIES="/should/not/leak.dylib" sil_dx12_display_hold "$dm" 1920 1080 "$disp_dir/logs/displaymode.log" "TestTitle" $$ wh
  test "$dm_switched" = 1
  test -n "$dm_pid" && kill -0 "$dm_pid" 2>/dev/null
  grep -Fq "dm:1920 1080 $$|dyld=|keep=0" "$events"

  sil_dx12_display_restore "$dm" "$gpctl" "$disp_dir" "$kit" "$dm_pid" "$dm_switched" 0
  ! kill -0 "$dm_pid" 2>/dev/null
  l_gm=$(grep -n '^gpctl:game-mode set auto$' "$events" | head -n1 | cut -d: -f1)
  l_res=$(grep -n '^dm:restore|dyld=|keep=$' "$events" | head -n1 | cut -d: -f1)
  l_gam=$(grep -n '^dm:restore-gamma|dyld=|keep=$' "$events" | head -n1 | cut -d: -f1)
  test -n "$l_gm" && test -n "$l_res" && test -n "$l_gam"
  test "$l_gm" -lt "$l_res" && test "$l_res" -lt "$l_gam"

  # dm_switched=0 gate skips displaymode while still resetting Game Mode to auto
  : > "$events"
  sil_dx12_display_restore "$dm" "$gpctl" "$disp_dir" "$kit" "" 0 0
  grep -Fxq 'gpctl:game-mode set auto' "$events"
  ! grep -q '^dm:' "$events"

  # Bash 3.2 EXIT trap safety under set -euo pipefail when exiting from inside a function
  : > "$events"
  rc=0
  /bin/bash -euo pipefail -c '
    . "'"$kit"'/tools/dx12-display.sh"
    run_inner() {
      dm_bin="'"$dm"'"
      gpctl="'"$gpctl"'"
      dm_pid=""
      dm_switched=1
      trap '\''sil_dx12_display_restore "${dm_bin:-}" "${gpctl:-}" "'"$disp_dir"'" "'"$kit"'" "${dm_pid:-}" "${dm_switched:-0}" 0'\'' EXIT
      return 1
    }
    run_inner
  ' || rc=$?
  test "$rc" -eq 1
  l_res=$(grep -n '^dm:restore|' "$events" | head -n1 | cut -d: -f1)
  l_gam=$(grep -n '^dm:restore-gamma|' "$events" | head -n1 | cut -d: -f1)
  test -n "$l_res" && test -n "$l_gam" && test "$l_res" -lt "$l_gam"
)
echo "PASS dx12-display.sh (plan, 1x hold, restore-before-gamma, dm_switched gate, SIL_GAMEPOLICYCTL_BIN, EXIT trap)"

# 7. crossarch-engine.sh: macOS/GPTK4 version checks, SIGPIPE safety, sig hash, shlock, swap, winebus SDL, wineserver
(
  . "$kit/tools/crossarch-engine.sh"

  # Version & macOS 27.3+ comparisons
  MOCK_OS="27.2.9"
  test "$(sil_ca_macos_version MOCK_OS)" = "27.2.9"
  test "$(sil_ca_macos_major 27.2.9)" = "27"
  if sil_ca_macos_is_27_3_plus "27.2.9"; then exit 1; fi
  sil_ca_macos_is_27_3_plus "27.3"
  sil_ca_macos_is_27_3_plus "28.0"

  test "$(sil_ca_gptk4_compare_4_0b4 D3DMetal-3.2)" = "older"
  test "$(sil_ca_gptk4_compare_4_0b4 D3DMetal-4.0a2)" = "older"
  test "$(sil_ca_gptk4_compare_4_0b4 D3DMetal-4.0b3)" = "older"
  test "$(sil_ca_gptk4_compare_4_0b4 D3DMetal-4.0b4)" = "exact"
  test "$(sil_ca_gptk4_compare_4_0b4 D3DMetal-4.0b5)" = "newer"
  test "$(sil_ca_gptk4_compare_4_0b4 D3DMetal-4.0rc1)" = "newer"
  test "$(sil_ca_gptk4_compare_4_0b4 D3DMetal-4.0)" = "newer"
  test "$(sil_ca_gptk4_compare_4_0b4 D3DMetal-4.1)" = "newer"
  test "$(sil_ca_gptk4_compare_4_0b4 D3DMetal-4)" = "unknown"

  # GPTK4 framework detection + SIGPIPE-safe strings scan on >256 KB binary
  gdir="$tmp/gptk4"
  s32="$tmp/sys32"
  mkdir -p "$gdir/D3DMetal.framework/Versions/A" "$gdir/CrossArchitecture.framework/Versions/A" \
    "$gdir/external" "$gdir/wine/aarch64-unix" "$gdir/wine/aarch64-windows" "$s32"
  {
    printf 'PROJECT:D3DMetal-4.0b4\n'
    dd if=/dev/zero bs=1024 count=320 2>/dev/null | tr '\0' 'A'
    printf '\n'
  } > "$gdir/D3DMetal.framework/Versions/A/D3DMetal"
  test "$(sil_ca_gptk4_version "$gdir")" = "D3DMetal-4.0b4"
  printf 'D3DMetal-4.0b5\r\n' > "$gdir/VERSION"
  test "$(sil_ca_gptk4_version "$gdir")" = "D3DMetal-4.0b5"
  test "$(sil_ca_gptk4_version "$tmp/empty-gptk" "D3DMetal-4")" = "D3DMetal-4"

  printf 'ca\n' > "$gdir/CrossArchitecture.framework/Versions/A/CrossArchitecture"
  printf 'd3dshared\n' > "$gdir/external/libd3dshared.dylib"
  printf 'ca-so\n' > "$gdir/wine/aarch64-unix/libcrossarchitecture.so"
  for dll in libcrossarchitecture.dll d3d12.dll d3d12core.dll dxgi.dll nvngx-on-metalfx.dll; do
    printf '%s\n' "$dll" > "$gdir/wine/aarch64-windows/$dll"
  done
  printf 'ov\n' > "$tmp/overlay.tar.xz"
  sil_ca_has_gptk4_crossarch "$gdir" "$tmp/overlay.tar.xz" "27.3" 1
  if sil_ca_has_gptk4_crossarch "$gdir" "$tmp/overlay.tar.xz" "26.4" 1; then exit 1; fi
  if sil_ca_has_metalfx_dll aarch64-windows "$gdir" "$s32"; then exit 1; fi
  cp "$gdir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$s32/nvngx.dll"
  cp "$gdir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$s32/_nvngx.dll"
  sil_ca_has_metalfx_dll aarch64-windows "$gdir" "$s32"

  # Engine signature hash changes when any file changes
  sig1=$(sil_ca_engine_sig "hdr-v1"$'\n' "$tmp/overlay.tar.xz" "$gdir/wine/aarch64-windows/d3d12.dll")
  [[ "$sig1" =~ ^[0-9a-f]{64}$ ]]
  printf 'changed\n' >> "$gdir/wine/aarch64-windows/d3d12.dll"
  sig2=$(sil_ca_engine_sig "hdr-v1"$'\n' "$tmp/overlay.tar.xz" "$gdir/wine/aarch64-windows/d3d12.dll")
  test "$sig1" != "$sig2"

  # shlock mutual exclusion
  lockf="$tmp/lock/engine.pid"
  sil_ca_acquire_lock "$lockf"
  test -f "$lockf"
  if /bin/bash -euo pipefail -c '. "'"$kit"'/tools/crossarch-engine.sh"; sil_ca_acquire_lock "'"$lockf"'"'; then
    echo "FAIL second process acquired active shlock" >&2
    exit 1
  fi
  sil_ca_release_lock "$lockf"
  test ! -e "$lockf"
  sil_ca_acquire_lock "$lockf"
  sil_ca_release_lock "$lockf"

  # Atomic engine swap + rejection of incomplete staging + recovery
  live="$tmp/live-engine"
  staged="$tmp/staged-engine"
  bad_staged="$tmp/bad-staged"
  mkdir -p "$live/bin" "$staged/bin" "$bad_staged/bin"
  printf 'old\n' > "$live/.sil-ca-sig"
  printf '#!/bin/bash\nexit 0\n' > "$live/bin/wine"
  printf 'new\n' > "$staged/.sil-ca-sig"
  printf '#!/bin/bash\nexit 0\n' > "$staged/bin/wine"
  chmod +x "$live/bin/wine" "$staged/bin/wine"

  if sil_ca_swap_engine "$live" "$bad_staged" .sil-ca-sig bin/wine; then exit 1; fi
  test "$(cat "$live/.sil-ca-sig")" = "old"
  sil_ca_swap_engine "$live" "$staged" .sil-ca-sig bin/wine
  test "$(cat "$live/.sil-ca-sig")" = "new"
  test ! -e "$live.old"
  mv "$live" "$live.old"
  sil_ca_recover_engine "$live"
  test "$(cat "$live/.sil-ca-sig")" = "new"

  # winebus SDL2 verification & stock restore
  top="$tmp/top"
  mkdir -p "$top/lib/wine/aarch64-unix"
  printf 'stock binary with SDL_Init symbol\n' > "$top/lib/wine/aarch64-unix/winebus.so.stock"
  printf 'overlay binary without sdl\n' > "$top/lib/wine/aarch64-unix/winebus.so"
  if sil_ca_verify_winebus_sdl "$top"; then exit 1; fi
  sil_ca_restore_sdl_winebus "$top" "$top/lib/wine/aarch64-unix/winebus.so.stock"
  sil_ca_verify_winebus_sdl "$top"
  test ! -e "$top/lib/wine/aarch64-unix/winebus.so.stock"

  printf 'stock binary with SDL_Init\n' > "$top/lib/wine/aarch64-unix/winebus.so.stock"
  printf 'overlay binary also has SDL_Init\n' > "$top/lib/wine/aarch64-unix/winebus.so"
  sil_ca_restore_sdl_winebus "$top" "$top/lib/wine/aarch64-unix/winebus.so.stock"
  grep -Fq 'overlay binary also has SDL_Init' "$top/lib/wine/aarch64-unix/winebus.so"
  test ! -e "$top/lib/wine/aarch64-unix/winebus.so.stock"

  # sil_ca_start_wineserver (-p60, -p5, opt-out=0, missing shim, msync_log=1, rc=2 passthrough)
  ws_calls="$tmp/ws.calls"
  shim="$tmp/libmw4-msync-vmmap.dylib"
  printf 'fake-shim\n' > "$shim"
  fake_ws() {
    printf '%s|%s|%s\n' "$*" "${DYLD_INSERT_LIBRARIES:-}" "${MW4_MSYNC_LOG:-}" >> "$ws_calls"
    return "${MOCK_WS_RC:-0}"
  }
  unset DYLD_INSERT_LIBRARIES MW4_MSYNC_LOG
  : > "$ws_calls"
  sil_ca_start_wineserver fake_ws -p60 "$shim" 1 "$tmp/ws.log" 1
  test -z "${DYLD_INSERT_LIBRARIES+x}" && test -z "${MW4_MSYNC_LOG+x}"
  sil_ca_start_wineserver fake_ws -p5 "$shim" 1 "$tmp/ws.log" ""
  sil_ca_start_wineserver fake_ws -p5 "$shim" 0 "$tmp/ws.log" 1
  sil_ca_start_wineserver fake_ws -p60 "$tmp/no-such-shim.dylib" 1 "$tmp/ws.log" 1
  rc=0
  MOCK_WS_RC=2 sil_ca_start_wineserver fake_ws -p5 "$shim" 1 "$tmp/ws.log" "" || rc=$?
  test "$rc" -eq 2

  grep -Fxq -- "-p60|$shim|1" "$ws_calls"
  grep -Fxq -- "-p5|$shim|" "$ws_calls"
  grep -Fxq -- "-p5||" "$ws_calls"
  grep -Fxq -- "-p60||" "$ws_calls"

  # sil_ca_stop_wineserver escalates to -k9 on hung -w
  hang_ws="$tmp/hang-ws"
  stop_calls="$tmp/stop.calls"
  cat > "$hang_ws" <<SH
#!/bin/bash
printf '%s\n' "\$*" >> "$stop_calls"
[ "\${1:-}" = "-w" ] && exec sleep 10
exit 0
SH
  chmod +x "$hang_ws"
  : > "$stop_calls"
  sleep() { :; }
  sil_ca_stop_wineserver "$hang_ws" 3
  grep -Fxq -- "-k" "$stop_calls"
  grep -Fxq -- "-w" "$stop_calls"
  grep -Fxq -- "-k9" "$stop_calls"
)
echo "PASS crossarch-engine.sh (version/SIGPIPE, sig hash, shlock, swap, winebus SDL, wineserver -p60/-p5/opt-out/-k9)"

echo "ALL dx12-shared-libs unit tests passed"
