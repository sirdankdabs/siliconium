#!/bin/bash
# Called by launch.sh after settings.conf has been read. No game file staging.
set -euo pipefail
kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

if [ "${1:-}" = stop ]; then
  prefix="$home/prefix-coldwar-crossarch"
  ca="$home/cache/coldwar-crossarch-engine"
  for path in "$prefix" "$home/cache" "$ca" "$ca/bin" "$ca/bin/wineserver"; do
    [ ! -L "$path" ] || exit 1
  done
  default_home=0
  [ "$home" = "$HOME/Library/Application Support/Siliconium" ] && default_home=1
  if [ "$default_home" = 1 ] ||
     [ -n "${SIL_DISPLAYMODE_BIN:-}" ] || [ -f "$home/logs/displaymode.log" ]; then
    [ -x /Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl ] &&
      /Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl game-mode set auto >/dev/null 2>&1 || true
    dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
    if [ -x "$dm_bin" ]; then
      if [ "$default_home" = 1 ] && [ "$dm_bin" = "$kit/tools/displaymode" ]; then
        pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || true
        for _i in $(seq 1 25); do
          pgrep -qf '/tools/displaymode [0-9]' 2>/dev/null || break
          sleep 0.15
        done
      fi
      if [ -d "$home/logs" ] && [ ! -L "$home/logs" ] && [ ! -L "$home/logs/displaymode.log" ]; then
        env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
      else
        env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >/dev/null 2>&1 || true
      fi
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore-gamma 2>/dev/null || true
    fi
  fi
  if [ -d "$prefix" ] && [ -x "$ca/bin/wineserver" ]; then
    . "$kit/tools/coldwar-crossarch.sh"
    WINEPREFIX="$prefix" coldwar_stop_wineserver "$ca/bin/wineserver"
  fi
  exit 0
fi

dir=${OWN_COLDWAR_DIR:-}
[ -d "$dir" ] || die "Choose the extracted Black Ops: Cold War folder first."
dir=$(cd -P -- "$dir" && pwd -P) || die "Cannot open the Cold War folder."
case "$dir/" in */.MacPacker-*/*) die "Wait for extraction to finish and select the final Cold War folder." ;; esac
exe=$(find "$dir" -maxdepth 1 -type f -iname 'BlackOpsColdWar.exe' -print -quit)
[ -s "$exe" ] || die "BlackOpsColdWar.exe is missing or empty."
[ -s "$dir/Data/data/data.000" ] || die "Cold War game data is incomplete (Data/data/data.000)."
# QuickSFV size comments are optional. Compare only numbered CASC files,
# never interpret a manifest path as a command or follow it outside Data.
if [ -f "$dir/files.md5" ]; then
  (cd "$dir/Data/data" && stat -f '%N %z' data.[0-9][0-9][0-9]) |
    LC_ALL=C awk 'NR==FNR { size[$1]=$2; next }
      $1==";" && $2 ~ /^[0-9]+$/ {
        sub(/\r$/, "", $5)
        if ($5 ~ /^Data\\data\\data\.[0-9][0-9][0-9]$/) {
          key=substr($5,11)
          if (!(key in size) || size[key]!=$2) exit 1
        }
      }' - "$dir/files.md5" || die "Cold War data is missing or truncated. Finish extraction and verify the files."
fi
file -b "$exe" | grep -q 'PE32+.*x86-64' || die "Expected a 64-bit Windows Cold War executable."
os=${COLDWAR_OS_VERSION:-$(SYSTEM_VERSION_COMPAT=0 sw_vers -productVersion)}
engine="$home/cache/coldwar-crossarch-engine"
cache="$home/cache/coldwar-crossarch"
gptk="$home/cache/gptk4"
overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"
export WINEPREFIX="$home/prefix-coldwar-crossarch"
. "$kit/tools/digest.sh"
. "$kit/tools/coldwar-start.sh"
. "$kit/tools/coldwar-crossarch.sh"
. "$kit/tools/coldwar-crossarch-abi.sh"
. "$kit/tools/coldwar-profile.sh"
coldwar_check_kit
for path in "$home/cache" "$cache" "$engine" "$engine.old" "$WINEPREFIX" "$home/logs" "$home/logs/coldwar" \
            "$home/logs/coldwar/"{latest,previous,t9}.log "$home/logs/displaymode.log"; do
  [ ! -L "$path" ] || die "Cold War needs its own runtime folders."
done
mkdir -p "$cache" "$home/logs/coldwar"
/usr/bin/shlock -p $$ -f "$cache/launch.pid" || die "Cold War is already starting or running."

dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
gpctl="/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl"
dm_pid=""
dm_switched=0
game_started=0
t9_open=0
cw_server_started=0
cw_stop_server_on_exit=0
_cw_cleaned=0

cleanup_coldwar() {
  [ "$_cw_cleaned" = 1 ] && return 0
  _cw_cleaned=1
  trap - EXIT INT TERM
  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
  [ -x "$gpctl" ] && "$gpctl" game-mode set auto >/dev/null 2>&1 || true
  if [ "$game_started" = 1 ]; then
    coldwar_keep_settings "$dir" >/dev/null 2>&1 || true
  fi
  if [ -n "${dm_pid:-}" ] && kill -0 "$dm_pid" 2>/dev/null; then
    kill -TERM "$dm_pid" 2>/dev/null || true
    wait "$dm_pid" 2>/dev/null || true
  fi
  if [ "$dm_switched" = 1 ] && [ -x "$dm_bin" ]; then
    if [ "$home" = "$HOME/Library/Application Support/Siliconium" ] && [ "$dm_bin" = "$kit/tools/displaymode" ]; then
      pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || true
      local _ri
      for _ri in $(seq 1 25); do
        pgrep -qf '/tools/displaymode [0-9]' 2>/dev/null || break
        sleep 0.15
      done
    fi
    env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
    env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore-gamma 2>/dev/null || true
  fi
  if [ "${cw_stop_server_on_exit:-0}" = 1 ] && [ "${COLDWAR_T9:-1}" != 1 ] &&
     [ "${t9_open:-0}" = 0 ] && [ "${cw_server_started:-0}" = 1 ] &&
     [ -n "${WINESERVER:-}" ] && [ -x "$WINESERVER" ]; then
    coldwar_stop_wineserver "$WINESERVER"
  fi
  rm -f "$cache/launch.pid" 2>/dev/null || true
}
trap cleanup_coldwar EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if /bin/ps -axo comm= | coldwar_process_list; then
  die "Cold War is already running."
fi
coldwar_prepare_engine
for binary in wine wineserver; do
  /usr/bin/file -b "$engine/bin/$binary" | grep -F 'Mach-O 64-bit executable arm64' >/dev/null ||
    die "Cold War requires Wine ARM64. The private runtime is incomplete."
done

unset DYLD_INSERT_LIBRARIES CX_ROOT WINELOADER ROSETTA_ADVERTISE_AVX D3DM_MAX_FPS NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
wine="$engine/bin/wine"
export PATH="$engine/bin:$PATH" WINESERVER="$engine/bin/wineserver" WINEDLLPATH="$engine/lib/wine"
export WINEARCH=win64 WINEESYNC=1 WINEMSYNC=1 WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
export GST_REGISTRY_1_0="$cache/gstreamer-registry.bin" WINEDEBUG="${WINEDEBUG:--all,err+all}"
export WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b"
export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal CX_APPLEGPTK_LIBD3DSHARED_PATH="$engine/lib/external/libd3dshared.dylib"
coldwar_graphics
coldwar_controllers

if [ "$home" = "$HOME/Library/Application Support/Siliconium" ] &&
   [ -x "$dm_bin" ] && [ "$dm_bin" = "$kit/tools/displaymode" ]; then
  if pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null; then
    sleep 0.2
    env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
  fi
fi

mem_gb=16 gpu_cores=16 pcores=8 chip_gen=1 gpu_tier=1 workers=6 vram_scale=0.60
tex_qual=2 shadow_preset=2 mesh_qual=2 tex_filter=1 ssao=Disabled ssr=0 vol_qual=0 dlss_mode=Quality
target_res="none" cfg_w=1920 cfg_h=1080 cfg_hz=60
coldwar_plan_display

fps=${STEAM_COLDWAR_MAXFPS:-${MAXFPS:-auto}}
if [[ "$fps" =~ ^[1-9][0-9]*$ ]]; then export D3DM_MAX_FPS="$fps"; fi

ca_abi=$(sil_coldwar_crossarch_abi "$engine")
gptk4_ver=$(coldwar_gptk4_version "$gptk" || true)
use_ca_nop=0
if [ "${COLDWAR_CROSSARCH_NOP:-1}" != 0 ] && [ -f "$kit/payload/coldwar/libcoldwar-crossarch-arm64.dylib" ]; then
  use_ca_nop=1
fi
log="$home/logs/coldwar/latest.log"
if [ -s "$log" ]; then cp -f "$log" "$home/logs/coldwar/previous.log" || true; fi
printf 'Cold War | macOS %s | Wine ARM64 | GPTK 4 CrossArchitecture | MTL4=%s | drawables=%s | MetalFX=%s | FPS=%s\n' \
  "$os" "$D3DM_MTL4" "$WINE_METAL_MAX_DRAWABLES" "$D3DM_ENABLE_METALFX" "$fps" > "$log"
printf 'Runtime %s | %s | T9=%s | ABI=%s | res=%s | hw=M%s/%sGB/%sgpu(T%s)/%sp | w=%s | vram=%s | fastIR=%s | bounds=%s | nan=%s,%s | pi=%s | mic=%s | ov=%s | cache=%s\n' \
  "$("$wine" --version)" "${gptk4_ver:-GPTK 4}" "${COLDWAR_T9:-1}" \
  "${ca_abi:-standard}" "$target_res" "$chip_gen" "$mem_gb" "$gpu_cores" "$gpu_tier" "$pcores" \
  "$workers" "$vram_scale" "${COLDWAR_D3DM_FAST_IR:-0}" "$D3DM_BOUNDS_CHECK" \
  "$D3DM_SAMPLE_NAN_TO_ZERO" "$D3DM_FLUSH_POS_INF_TO_NAN" "$D3DM_POSITION_INVARIANCE" \
  "${COLDWAR_MIC_CAPTURE:-0}" "${D3DM_EXE_OVERRIDE:-none}" "${DIRHELPER_USER_DIR_SUFFIX:-}" >> "$log"
if [ "${coldwar_metalfx_degraded:-0}" = 1 ]; then
  printf '%s WARNING: Apple GPTK 4 is missing nvngx-on-metalfx.dll; disabling D3DM_ENABLE_METALFX=0 to prevent startup crash.\n' \
    "$(date +%FT%T)" >> "$log"
fi
coldwar_warn_gptk4_compat "$gptk4_ver" "$ca_abi" "$log" "$os" "$use_ca_nop" || true

if [ "${COLDWAR_T9:-1}" != 1 ] && [ ! -d "$home/t9mod" ]; then
  cw_stop_server_on_exit=1
fi
coldwar_prefix
coldwar_tune_prefix "$WINEPREFIX"

t9_open=0
if [ -d "$home/t9mod" ] || [ "${COLDWAR_T9:-1}" = 1 ]; then
  # Ensure the msync-guarded wineserver (with SDL_JOYSTICK_* env) is running before tasklist
  # so tasklist never spawns an unguarded wineserver after regedit restart or -p5 timeout.
  coldwar_server
  tasks=$(WINEDEBUG=-all "$wine" tasklist 2>>"$log") ||
    die "Could not check running programs in Cold War’s Wine session. See logs/coldwar/latest.log."
  if printf '%s\n' "$tasks" | coldwar_t9_list; then t9_open=1; fi
fi
if [ "${COLDWAR_T9:-1}" != 1 ] && [ "$t9_open" = 1 ]; then
  die "Quit T9 Mod Manager first to play Cold War without it."
fi
if [ "${COLDWAR_T9:-1}" != 1 ] && [ "$t9_open" = 0 ]; then
  cw_stop_server_on_exit=1
fi
link="$WINEPREFIX/drive_c/coldwar"
[ ! -e "$link" ] || [ -L "$link" ] || die "The Cold War drive mapping is occupied."
ln -sfn "$dir" "$link"
if [ "${COLDWAR_T9:-1}" = 1 ]; then
  manager="$WINEPREFIX/drive_c/T9Mod"
  [ ! -e "$manager" ] || [ -L "$manager" ] || die "The T9 Mod drive mapping is occupied."
  ln -sfn "$home/t9mod" "$manager"
  if [ "$t9_open" = 0 ]; then
    echo "==> Checking T9 Mod Manager on GitHub"
    /usr/bin/python3 -I "$kit/tools/t9-manager.py" "$home" || exit 1
  fi
fi

# Switch display to 1x direct-to-display scanout AFTER prefix/T9 checks and
# BEFORE game/manager window init, with triple-redundant HiDPI + Game Mode restore.
if [ "$target_res" != "none" ] && [ -x "$dm_bin" ]; then
  dm_switched=1
  env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" $target_res $$ >> "$home/logs/displaymode.log" 2>&1 &
  dm_pid=$!
  _dm_ready=0
  for _dm_i in $(seq 1 30); do
    kill -0 "$dm_pid" 2>/dev/null || break
    if env -u DYLD_INSERT_LIBRARIES "$dm_bin" info 2>/dev/null |
       awk -v w="$cfg_w" -v h="$cfg_h" '
         $0 == "desktop_width=" w  { width = 1 }
         $0 == "desktop_height=" h { height = 1 }
         $0 == "desktop_kind=1x"   { unscaled = 1 }
         END { exit !(width && height && unscaled) }
       ' && kill -0 "$dm_pid" 2>/dev/null; then
      _dm_ready=1
      break
    fi
    sleep 0.1
  done
  if [ "$_dm_ready" = 0 ]; then
    printf 'Cold War could not confirm %sx%s at 1x. Continuing with the current display mode.\n' \
      "$cfg_w" "$cfg_h" >> "$home/logs/displaymode.log" || true
  fi
fi

if [ "${COLDWAR_T9:-1}" = 1 ]; then
  if [ "$t9_open" = 0 ]; then
    echo "==> Opening T9 Mod Manager"
    coldwar_server
    (cd "$manager" && exec env -u DIRHELPER_USER_DIR_SUFFIX "$wine" 'C:\T9Mod\T9ModManager.exe') </dev/null >"$home/logs/coldwar/t9.log" 2>&1 &
    manager_pid=$!
    sleep 3
    kill -0 "$manager_pid" 2>/dev/null || die "T9 Mod Manager closed. See logs/coldwar/t9.log or choose Play without T9 Mod."
  else
    echo "==> Reusing T9 Mod Manager"
  fi
fi
coldwar_keep_settings "$dir"
export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${COLDWAR_HUD:-0}}"
export WINEDLLOVERRIDES="${WINEDLLOVERRIDES};C:\coldwar\vcruntime140,C:\coldwar\msvcp140,C:\coldwar\concrt140=n,b"
[ -x "$gpctl" ] && "$gpctl" game-mode set on >/dev/null 2>&1 || true

launch_args=()
if [ -n "${GAME_ARGS:-}" ]; then
  # shellcheck disable=SC2206
  launch_args+=($GAME_ARGS)
fi

coldwar_pre_metal_ca_abort() {   # <log> <start_line>
  LC_ALL=C awk -v start="${2:-0}" '
    NR <= start { next }
    /\[D3DMetal:|\[libMTLHud\]|metal-HUD: [0-9]+,/ { metal = 1; exit }
    /assertion failed:.*emulated forward to an arm pc|ThreadContextRegisterState\.cpp:[0-9]+|move_to_instruction_boundary/ { ca_abort = 1 }
    END { exit !(ca_abort && !metal) }
  ' "$1" 2>/dev/null
}

echo "==> Starting Black Ops: Cold War (Wine ARM64 + GPTK 4)"
coldwar_server
cd "$link"
game_started=1
rc=0
ca_nop_dylib="$kit/payload/coldwar/libcoldwar-crossarch-arm64.dylib"
reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
cw_dyld=""
if [ "${COLDWAR_CROSSARCH_NOP:-1}" != 0 ] && [ -f "$ca_nop_dylib" ]; then
  cw_dyld="$ca_nop_dylib"
fi
if [ "${COLDWAR_REFLEX_SLEEP:-1}" != 0 ] && [ "${SIL_REFLEX_SLEEP:-1}" != 0 ] && [ -f "$reflex_dylib" ]; then
  cw_dyld="${cw_dyld:+${cw_dyld}:}$reflex_dylib"
fi
cw_attempt=1
while :; do
  rc=0
  cw_log_start=$(wc -l < "$log" 2>/dev/null | tr -dc '0-9' || true)
  : "${cw_log_start:=0}"
  if [ -n "$cw_dyld" ]; then
    SIL_CW_CA_ABI="$ca_abi" \
    SIL_REFLEX_EXE="BlackOpsColdWar.exe" \
    COLDWAR_BINK_FIX="${COLDWAR_BINK_FIX:-0}" \
    COLDWAR_DISCORD_VEH="${COLDWAR_DISCORD_VEH:-1}" \
    COLDWAR_SKIP_TESS="${COLDWAR_SKIP_TESS:-0}" \
    COLDWAR_MIC_CAPTURE="${COLDWAR_MIC_CAPTURE:-0}" \
    DYLD_INSERT_LIBRARIES="$cw_dyld" \
      "$wine" "C:\\coldwar\\${exe##*/}" ${launch_args[@]+"${launch_args[@]}"} </dev/null >>"$log" 2>&1 || rc=$?
  else
    "$wine" "C:\\coldwar\\${exe##*/}" ${launch_args[@]+"${launch_args[@]}"} </dev/null >>"$log" 2>&1 || rc=$?
  fi
  if [ "$cw_attempt" = 1 ] && [ "$rc" = 134 ] && coldwar_pre_metal_ca_abort "$log" "$cw_log_start"; then
    echo "==> Cold War hit a pre-Metal CrossArchitecture abort (exit 134). Retrying once…"
    printf 'Cold War pre-Metal CrossArchitecture abort (exit 134); retrying once\n' >>"$log"
    cw_attempt=2
    sleep 1
    coldwar_server
    continue
  fi
  break
done
printf 'Cold War exit=%s\n' "$rc" >>"$log"
cleanup_coldwar
case "$rc" in
  0|137|143) exit 0 ;;
esac
die "$(coldwar_exit_reason "$rc" "$log")"
