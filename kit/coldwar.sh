#!/bin/bash
# Called by launch.sh after settings.conf has been read. No game file staging.
set -euo pipefail
kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
. "$kit/tools/dx12-common.sh"
if declare -F sil_dx12_load_settings >/dev/null 2>&1; then
  sil_dx12_load_settings "$home/settings.conf"
fi
. "$kit/tools/dx12-display.sh"
. "$kit/tools/crossarch-engine.sh"

if [ "${1:-}" = stop ]; then
  prefix="$home/prefix-coldwar-crossarch"
  steam_prefix="$home/prefix-coldwar-steam-crossarch"
  ca="$home/cache/coldwar-crossarch-engine"
  for path in "$prefix" "$steam_prefix" "$home/cache" "$ca" "$ca/bin" "$ca/bin/wineserver"; do
    [ ! -L "$path" ] || exit 1
  done
  if sil_dx12_display_should_restore_on_stop "$home"; then
    sil_dx12_display_restore "${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}" \
      "${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}" \
      "$home" "$kit" "" 1 1
  fi
  if [ -d "$steam_prefix" ] && [ -x "$ca/bin/wineserver" ]; then
    . "$kit/tools/coldwar-crossarch.sh"
    if [ -f "$kit/tools/coldwar-steam.sh" ] && [ -x "$ca/bin/wine" ]; then
      . "$kit/tools/coldwar-steam.sh"
      coldwar_steam_shutdown "$ca/bin/wine" "$steam_prefix" || true
    fi
    WINEPREFIX="$steam_prefix" coldwar_stop_wineserver "$ca/bin/wineserver"
  fi
  if [ -d "$prefix" ] && [ -x "$ca/bin/wineserver" ]; then
    . "$kit/tools/coldwar-crossarch.sh"
    WINEPREFIX="$prefix" coldwar_stop_wineserver "$ca/bin/wineserver"
  fi
  exit 0
fi

cw_steam_mode=0
cw_t9_flag=0
if [ "${1:-}" = launch ]; then shift; fi
while [ $# -gt 0 ]; do
  case "$1" in
    --steam) cw_steam_mode=1 ;;
    --t9) cw_t9_flag=1 ;;
    *) die "usage: coldwar.sh [launch] [--steam] [--t9] | stop" ;;
  esac
  shift
done

cw_host_user="${USER:-}"
cw_steam_user=""
if [ "$cw_steam_mode" = 1 ]; then
  . "$kit/tools/coldwar-steam.sh"
  if [ "$cw_t9_flag" = 1 ]; then
    COLDWAR_T9=1
  else
    COLDWAR_T9=0
  fi
  if [ -n "${COLDWAR_STEAM_DIR:-}" ]; then
    dir="$COLDWAR_STEAM_DIR"
  elif [ "$cw_t9_flag" = 1 ] && [ -n "${T9MOD_DIR:-}" ]; then
    dir="$T9MOD_DIR"
  else
    dir=$(coldwar_run_steam_sh gamedir 1985810 2>/dev/null || true)
  fi
  [ -n "$dir" ] && [ -d "$dir" ] || die "Call of Duty: Black Ops Cold War is not downloaded in Steam yet."
  dir=$(cd -P -- "$dir" && pwd -P) || die "Cannot open the Cold War folder."
  exe=$(find "$dir" -maxdepth 1 -type f -iname 'BlackOpsColdWar.exe' -print -quit)
  [ -s "$exe" ] || die "BlackOpsColdWar.exe is missing or empty."
  file -b "$exe" | grep -q 'PE32+.*x86-64' || die "Expected a 64-bit Windows Cold War executable."
else
  if [ "$cw_t9_flag" = 1 ]; then
    COLDWAR_T9=1
    dir=${T9MOD_DIR:-${OWN_COLDWAR_DIR:-}}
  else
    dir=${OWN_COLDWAR_DIR:-}
  fi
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
fi
os=${COLDWAR_OS_VERSION:-$(SYSTEM_VERSION_COMPAT=0 sw_vers -productVersion)}
engine="$home/cache/coldwar-crossarch-engine"
cache="$home/cache/coldwar-crossarch"
gptk="$home/cache/gptk4"
overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"
if [ "$cw_steam_mode" = 1 ]; then
  export WINEPREFIX="$home/prefix-coldwar-steam-crossarch"
  cw_steam_user=$(coldwar_steam_detect_user 2>/dev/null || true)
  if [[ "$cw_steam_user" =~ ^[A-Za-z0-9._-]+$ ]] && [ "$cw_steam_user" != "." ] && [ "$cw_steam_user" != ".." ]; then
    export USER="$cw_steam_user"
  else
    cw_steam_user=""
  fi
else
  export WINEPREFIX="$home/prefix-coldwar-crossarch"
fi
. "$kit/tools/digest.sh"
. "$kit/tools/coldwar-start.sh"
. "$kit/tools/coldwar-crossarch.sh"
. "$kit/tools/coldwar-crossarch-abi.sh"
. "$kit/tools/coldwar-profile.sh"
coldwar_check_kit
for path in "$home/cache" "$cache" "$engine" "$engine.old" "$WINEPREFIX" "$home/logs" "$home/logs/coldwar" \
            "$home/logs/coldwar/"{latest,previous,t9,steam}.log "$home/logs/displaymode.log"; do
  [ ! -L "$path" ] || die "Cold War needs its own runtime folders."
done
mkdir -p "$cache" "$home/logs/coldwar"
sil_ca_acquire_lock "$cache/launch.pid" "Cold War is already starting or running."

dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
dm_pid=""
dm_switched=0
game_started=0
t9_open=0
cw_server_started=0
cw_stop_server_on_exit=0
cw_steam_started=0
cw_has_drv=0
cw_drv_name=""
cw_win_drv=""
_cw_cleaned=0

cleanup_coldwar() {
  [ "$_cw_cleaned" = 1 ] && return 0
  _cw_cleaned=1
  trap - EXIT INT TERM
  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
  if [ "$game_started" = 1 ]; then
    coldwar_keep_settings "$dir" >/dev/null 2>&1 || true
  fi
  sil_dx12_display_restore "$dm_bin" "$gpctl" "${home:-}" "${kit:-}" "${dm_pid:-}" "$dm_switched" 1
  if [ "${cw_has_drv:-0}" = 1 ] && [ -n "${cw_drv_name:-}" ] && [ -n "${wine:-}" ] && [ -x "${wine:-}" ]; then
    WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
      "$wine" sc stop "$cw_drv_name" </dev/null >/dev/null 2>&1 || true
    sleep 0.2
  fi
  if [ "${cw_steam_mode:-0}" = 1 ] && [ "${cw_steam_started:-0}" = 1 ] &&
     declare -F coldwar_steam_shutdown >/dev/null 2>&1 && [ -n "${wine:-}" ] && [ -x "${wine:-}" ]; then
    coldwar_steam_shutdown "$wine" "${WINEPREFIX:-}" || true
  fi
  if [ "${cw_stop_server_on_exit:-0}" = 1 ] && [ "${COLDWAR_T9:-1}" != 1 ] &&
     [ "${t9_open:-0}" = 0 ] && [ "${cw_server_started:-0}" = 1 ] &&
     [ -n "${WINESERVER:-}" ] && [ -x "$WINESERVER" ]; then
    coldwar_stop_wineserver "$WINESERVER"
  fi
  sil_ca_release_lock "$cache/launch.pid"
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
export GST_REGISTRY_1_0="$cache/gstreamer-registry.bin" WINEDEBUG="${WINEDEBUG:--all}"
if [ "$cw_steam_mode" = 1 ]; then
  export WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n;discord_game_sdk=n,b;steam_api64=n,b;ucrtbase=b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b"
else
  export WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b"
fi
export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal CX_APPLEGPTK_LIBD3DSHARED_PATH="$engine/lib/external/libd3dshared.dylib"
coldwar_graphics
coldwar_controllers

sil_dx12_display_clear_stale "$dm_bin" "$home" "$kit" if_killed

mem_gb=16 gpu_cores=16 pcores=8 chip_gen=1 gpu_tier=1 workers=6 vram_scale=0.60
tex_qual=2 shadow_preset=2 mesh_qual=2 tex_filter=1 ssao=Disabled ssr=0 vol_qual=0 dlss_mode=Quality
target_res="none" cfg_w=1920 cfg_h=1080 cfg_hz=60
coldwar_plan_display

fps=${STEAM_COLDWAR_MAXFPS:-${MAXFPS:-auto}}
sil_dx12_apply_maxfps "$fps"

ca_abi=$(sil_coldwar_crossarch_abi "$engine")
gptk4_ver=$(coldwar_gptk4_version "$gptk" || true)
use_ca_nop=0
if [ "${COLDWAR_CROSSARCH_NOP:-1}" != 0 ] && [ -f "$kit/payload/coldwar/libcoldwar-crossarch-arm64.dylib" ]; then
  use_ca_nop=1
fi
log="$home/logs/coldwar/latest.log"
if [ -s "$log" ]; then cp -f "$log" "$home/logs/coldwar/previous.log" || true; fi
cw_mode_label=""
[ "$cw_steam_mode" = 1 ] && cw_mode_label=" [Steam]"
printf 'Cold War%s | macOS %s | Wine ARM64 | GPTK 4 CrossArchitecture | MTL4=%s | drawables=%s | MetalFX=%s | FPS=%s\n' \
  "$cw_mode_label" "$os" "$D3DM_MTL4" "$WINE_METAL_MAX_DRAWABLES" "$D3DM_ENABLE_METALFX" "$fps" > "$log"
printf 'Runtime %s | %s | T9=%s | ABI=%s | res=%s | hw=M%s/%sGB/%sgpu(T%s)/%sp | w=%s | vram=%s | fastIR=%s | bounds=%s | sbm=%s | rgb32=%s | rtz=%s | m4opt=%s | cap=%s | rm=%s | vram_cap=%s | nan=%s,%s | snm=%s | pi=%s | mic=%s | ov=%s | %s | cache=%s\n' \
  "$("$wine" --version)" "${gptk4_ver:-GPTK 4}" "${COLDWAR_T9:-1}" \
  "${ca_abi:-standard}" "$target_res" "$chip_gen" "$mem_gb" "$gpu_cores" "$gpu_tier" "$pcores" \
  "$workers" "$vram_scale" "${COLDWAR_D3DM_FAST_IR:-0}" "$D3DM_BOUNDS_CHECK" \
  "${SIL_BC_STAGE_MASK:-off}" "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-default}" \
  "${D3DM_FORCE_RTZ_TEXWRITE:-def}" \
  "${coldwar_eff_m4opt:-0}" "${coldwar_eff_cap_fix:-0}" "${coldwar_eff_rm:-off}" "${coldwar_eff_vram_cap:-off}" \
  "$D3DM_SAMPLE_NAN_TO_ZERO" "$D3DM_FLUSH_POS_INF_TO_NAN" "${SIL_SAMPLE_NAN_STAGE_MASK:-off}" \
  "$D3DM_POSITION_INVARIANCE" \
  "${COLDWAR_MIC_CAPTURE:-0}" "${D3DM_EXE_OVERRIDE:-none}" \
  "$(sil_ca_controller_log_summary "$engine")" "${DIRHELPER_USER_DIR_SUFFIX:-}" >> "$log"
if [ "${coldwar_metalfx_degraded:-0}" = 1 ]; then
  printf '%s WARNING: Apple GPTK 4 is missing nvngx-on-metalfx.dll; disabling D3DM_ENABLE_METALFX=0 to prevent startup crash.\n' \
    "$(date +%FT%T)" >> "$log"
fi
coldwar_warn_gptk4_compat "$gptk4_ver" "$ca_abi" "$log" "$os" "$use_ca_nop" || true

if [ "${COLDWAR_T9:-1}" != 1 ] && [ ! -d "$home/t9mod" ]; then
  cw_stop_server_on_exit=1
fi
coldwar_prefix
if [ "$cw_steam_mode" = 1 ]; then
  coldwar_steam_handoff
  coldwar_steam_prepare_prefix "$WINEPREFIX" "$wine" "$WINESERVER" "$log"
fi
coldwar_tune_prefix "$WINEPREFIX"

t9_open=0
if { [ "$cw_steam_mode" != 1 ] || [ "${COLDWAR_T9:-1}" = 1 ] || [ -L "$WINEPREFIX/drive_c/T9Mod" ]; } &&
   { [ -d "$home/t9mod" ] || [ "${COLDWAR_T9:-1}" = 1 ]; }; then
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
  if [ "$cw_steam_mode" = 1 ] && [ -L "$WINEPREFIX/drive_c/T9Mod" ]; then
    rm -f "$WINEPREFIX/drive_c/T9Mod"
  fi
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
  sil_dx12_display_hold "$dm_bin" "$cfg_w" "$cfg_h" "$home/logs/displaymode.log" "Cold War" "$$" wh
fi

coldwar_start_t9_manager() {
  [ "${COLDWAR_T9:-1}" = 1 ] || return 0
  echo "==> Opening T9-Mod Manager"
  coldwar_server
  (cd "$manager" && exec env -u DIRHELPER_USER_DIR_SUFFIX -u D3DM_FORCE_RTZ_TEXWRITE -u SIL_BC_STAGE_MASK -u SIL_SAMPLE_NAN_STAGE_MASK -u SIL_MTLFX_REACTIVE_MODE -u SIL_VRAM_BUDGET_MB -u SIL_CAP_FIX -u SIL_EFT_W3D_FIX "$wine" 'C:\T9Mod\T9ModManager.exe') </dev/null >"$home/logs/coldwar/t9.log" 2>&1 &
  manager_pid=$!
  disown "$manager_pid" 2>/dev/null || true
  sleep 3
  kill -0 "$manager_pid" 2>/dev/null || die "T9-Mod Manager closed. See logs/coldwar/t9.log or choose Play without T9-Mod."
}

if [ "${COLDWAR_T9:-1}" = 1 ]; then
  if [ "$t9_open" = 0 ]; then
    coldwar_start_t9_manager
  else
    echo "==> Reusing T9-Mod Manager"
  fi
fi
coldwar_keep_settings "$dir"
export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${COLDWAR_HUD:-0}}"
if [ "$cw_steam_mode" = 1 ]; then
  export WINEDLLOVERRIDES="${WINEDLLOVERRIDES};vcruntime140,msvcp140,concrt140=n,b"
else
  export WINEDLLOVERRIDES="${WINEDLLOVERRIDES};C:\coldwar\vcruntime140,C:\coldwar\msvcp140,C:\coldwar\concrt140=n,b"
fi
sil_dx12_gamemode on "$gpctl"

launch_args=()
if [ -n "${GAME_ARGS:-}" ]; then
  # shellcheck disable=SC2206
  launch_args+=($GAME_ARGS)
fi

coldwar_pre_metal_ca_abort() {   # <log> <start_line>
  sil_dx12_pre_metal_ca_abort "$1" "${2:-0}"
}

ca_nop_dylib="$kit/payload/coldwar/libcoldwar-crossarch-arm64.dylib"
reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
ds_dylib="$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib"
sc_dylib="$kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
m4_opt_dylib="$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
eff_sc_cap="${COLDWAR_MTL_CACHE_CAP_GB:-${SIL_MTL_CACHE_CAP_GB:-4}}"
cw_dyld=""
if [ "${COLDWAR_CROSSARCH_NOP:-1}" != 0 ] && [ -f "$ca_nop_dylib" ]; then
  cw_dyld="$ca_nop_dylib"
fi
if [ "${COLDWAR_REFLEX_SLEEP:-1}" != 0 ] && [ "${SIL_REFLEX_SLEEP:-1}" != 0 ] && [ -f "$reflex_dylib" ]; then
  cw_dyld="${cw_dyld:+${cw_dyld}:}$reflex_dylib"
fi
if [ "${COLDWAR_DIRECT_SCANOUT:-1}" != 0 ] && [ "${SIL_DIRECT_SCANOUT:-1}" != 0 ] && [ -f "$ds_dylib" ]; then
  cw_dyld="${cw_dyld:+${cw_dyld}:}$ds_dylib"
fi
if [ "$eff_sc_cap" != 0 ] && [ "${SIL_MTL_CACHE_CAP_GB:-4}" != 0 ] && [ -f "$sc_dylib" ]; then
  cw_dyld="${cw_dyld:+${cw_dyld}:}$sc_dylib"
fi
if [ -f "$m4_opt_dylib" ] && {
     { [ "${COLDWAR_METAL4_OPT:-1}" != 0 ] && [ "${SIL_METAL4_OPT:-1}" != 0 ]; } ||
     [ "${coldwar_eff_cap_fix:-0}" = 1 ];
   }; then
  cw_dyld="${cw_dyld:+${cw_dyld}:}$m4_opt_dylib"
fi
cw_steam_game_dyld="$cw_dyld"
cw_steam_pid=""

if [ "$cw_steam_mode" = 1 ]; then
  echo "==> Steam Library: let shaders finish compiling on the menu; choose No if asked for optimal settings."
fi
echo "==> Starting Black Ops: Cold War (Wine ARM64 + GPTK 4)"
coldwar_server
if [ "$cw_steam_mode" = 1 ]; then
  cw_drv_path=$(coldwar_steam_select_driver "$dir")
  if [ -n "$cw_drv_path" ] && [ -f "$cw_drv_path" ]; then
    cw_has_drv=1
    cw_drv_name=$(coldwar_steam_detect_driver_name "$dir" "${cw_drv_path##*/}")
    cw_win_drv="C:\\coldwar\\${cw_drv_path##*/}"
    coldwar_steam_service_ready "$wine" "$log" "$cw_drv_name" "$cw_win_drv" ||
      die "Could not confirm the Cold War game service is running under Wine ARM64. See logs/coldwar/latest.log."
  fi
  export SIL_CW_CA_ABI="$ca_abi" \
         SIL_REFLEX_EXE="BlackOpsColdWar.exe" \
         SIL_MTL_CACHE_CAP_GB="$eff_sc_cap" \
         COLDWAR_BINK_FIX="${COLDWAR_BINK_FIX:-0}" \
         COLDWAR_DISCORD_VEH="${COLDWAR_DISCORD_VEH:-1}" \
         COLDWAR_SKIP_TESS="${COLDWAR_SKIP_TESS:-0}" \
         COLDWAR_MIC_CAPTURE="${COLDWAR_MIC_CAPTURE:-0}"
  if [ "${COLDWAR_STEAM_OVERLAY_DISABLE_DX12:-1}" != 0 ]; then
    export SteamOverlayDisableDX12=1
  else
    unset SteamOverlayDisableDX12
  fi
  if [ "${COLDWAR_STEAM_CLIENT:-1}" != 0 ] && [ "${COLDWAR_STEAM_APPLAUNCH:-1}" != 0 ]; then
    coldwar_steam_start "$wine" "$home/logs/coldwar/steam.log" "$log"
  else
    coldwar_steam_start "$wine" "$home/logs/coldwar/steam.log"
    export SteamAppId=1985810 SteamGameId=1985810
  fi
else
  unset SteamAppId SteamGameId SteamOverlayDisableDX12
fi
cd "$link"
game_started=1
rc=0
cw_attempt=1
while :; do
  rc=0
  cw_log_start=$(wc -l < "$log" 2>/dev/null | tr -dc '0-9' || true)
  : "${cw_log_start:=0}"
  if [ "$cw_steam_mode" = 1 ] && [ "${COLDWAR_STEAM_CLIENT:-1}" != 0 ] && [ "${COLDWAR_STEAM_APPLAUNCH:-1}" != 0 ]; then
    coldwar_steam_applaunch "$wine" "$home/logs/coldwar/steam.log" "$log" "$cw_log_start" ${launch_args[@]+"${launch_args[@]}"} || rc=$?
  elif [ -n "$cw_dyld" ]; then
    SIL_CW_CA_ABI="$ca_abi" \
    SIL_REFLEX_EXE="BlackOpsColdWar.exe" \
    SIL_MTL_CACHE_CAP_GB="$eff_sc_cap" \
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
    if [ "$cw_steam_mode" = 1 ]; then
      coldwar_steam_retry_reset "$wine" "$WINESERVER" "$WINEPREFIX" "$log" "$home/logs/coldwar/steam.log"
      if [ "${COLDWAR_T9:-1}" = 1 ]; then
        coldwar_start_t9_manager
      fi
    else
      coldwar_server
    fi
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
