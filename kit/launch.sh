#!/bin/bash
# Siliconium: start World at War (t4), Black Ops (t5), Black Ops II (t6) or
# Modern Warfare 3 (iw5) through Plutonium, and Modern Warfare 2 (iw4) through
# IW4X, on the Siliconium engine (install-engine.sh) in its prefix (setup-prefix.sh).
#
#   launch.sh waw|bo1|bo2|iw5 online      Open Plutonium to manage its session
#   launch.sh waw|bo1|bo2|iw5 <mode> [name] [--lan]
#                                         Use the saved Plutonium session by default
#   launch.sh bo2 declassified [name]          offline Zombies with the Zombies
#                                         Declassified mod (zombies-declassified.sh)
#   launch.sh iw4 play|launcher [name]    Modern Warfare 2 through the IW4X launcher
#   launch.sh iw6 play                     Ghosts campaign in its own prefix
#   launch.sh stop                         stop everything
#
# Settings come from $SIL_HOME/settings.conf (NAME=value lines; the
# environment wins):
#   BO1_DIR, BO2_DIR, IW5_DIR, IW4_DIR   game folders
#   MAXFPS             frame-rate cap (default: the display's refresh rate; 0: none)
#   X87=0              no x87 acceleration
#   CONSOLE_AIM=0      leave the games' controller aim settings as they are
#   SDL_STICKS=0       keep individual stick reports for SDL gamepads
#   SWITCH_STICKS=0    legacy equivalent of SDL_STICKS=0
#   BO1_SWITCH_STICKS=0 disable SDL stick batching for Black Ops only
#   STICK_DEADZONE     stick deadzone (default 0.08)
#   RAW_INPUT=0        keep the games' raw_input (default: on)
#   STREAM=1           keep BO1's texture streaming (default: off)
#   Patches (on unless set to the value shown):
#   EXEC_ON_DEMAND=0   DEP-off code made executable all at once (BO2 slow motion)
#   RUMBLE_FIX=0       CrossOver's xinput (vibration stalls controller input)
#   CAPTURE_DISPLAY=0  borderless instead of real fullscreen (the games never
#                      capture the display: fullscreen goes through the window
#                      compositor, so the screen can be recorded; owner 2026-11-24)
#   DISPLAY_MODE=0     keep the desktop's display mode while in fullscreen
#   KEEP_HIDPI=0       fullscreen games are held in a 1x mode on an unscaled HiDPI
#                      desktop too (default: an unscaled one, e.g. "looks like
#                      1920x1080" on a 4K panel, keeps its mode; a scaled one goes
#                      to the 1x mode of its size); KEEP_HIDPI=2: scaled ones kept too
#   HIDE_ON_CMDTAB=0   a fullscreen game is not hidden when another app comes to
#                      the front (Cmd-Tab)
#   CMDTAB_DESKTOP_MODE=1  while a game is hidden after Cmd-Tab, a HiDPI desktop
#                      gets its own mode back (two display switches per Cmd-Tab;
#                      default: the game's 1x mode stays until it quits)
#   D3D9_MTLD3D=0      use DXVK + MoltenVK instead of mtld3d (Direct3D 9 -> Metal)
#   SIL_CLASSIC_QOS=0  disable classic Rosetta mtld3d/DXMT thread QoS + Rosetta exceptionserver boost
#   MSAA_FIX=0         allow the games' 8x+ MSAA (not supported by Apple GPUs)
#   BO1_ASYNC=0        BO1 shaders compile while drawing (stutters)
#   BO1_ASYNC_LEVEL=1  BO1 compiles a newly drawn surface's shaders on the render
#                      thread (1.3.0: longer first loads, short freezes on new maps)
#   BO1_WARM=0         BO1 shaders compile during play instead of on the loading screen
#   BO1_SHADER_CACHE=0 BO1 keeps no shader caches between runs
#   BO1_MP_FAST_LOAD=0 restore the original T5 Multiplayer shader preparation
#   BO1_METAL_PARALLEL=0  Metal compiles a few shaders at a time
#   BO1_NO_SHADOWS=0   BO1 shadow setting left to the game
#   WAW_SCREEN=0       WaW keeps its own fullscreen resolution and the
#                      game's "Set Optimal Settings?" video detection
#   WAW_WARM=0         WaW compiles shaders while playing instead of warming
#                      them (drawing every material) on the loading screen
#   WAW_XAUDIO=0       WaW uses Wine's XAudio2 2.0 instead of its own (music,
#                      power-ups and the Mystery Box are silent with Wine's)
#   WAW_PERF_TUNE=0    leave WaW graphics/audio perf tuning (incl. snd_losOcclusion) untouched
#   WAW_PIPELINES=0    WaW does not merge the pipeline list shipped for its maps
#   BO1_XAUDIO=0       Wine's XAudio2 (BO1 gunfire is silent)
#   BO1_VIDMEM=0       BO1 sees 128 MB of video memory (low-res textures)
#   BO2_DEFER_BINDS=0 restore the previous missing-draw behavior for comparison
#   BO2_ASYNC=0        BO2 shaders compile while drawing
#   BO2_FRAME_PACING=0 no DXMT frame pacing at the frame-rate cap
#   BO2_MOUSE_LAG_FIX=0 disable Plutonium's high-polling-rate mouse fix in BO2
#   BO2_HW_PROFILE=0   BO2 keeps its own hardware profile
#   BO2_XAUDIO=0       Wine's XAudio2 for BO2 Campaign/Zombies/MP, Plutonium and Steam (on
#                      some Macs its gunfire and most weapon sounds are silent)
#   BO2_MODS="..."     extra arguments for BO2 offline, e.g. "+set fs_game mods/dlc5"
#   IW5_GRAPHICS=0     Modern Warfare 3 keeps its own first-start video defaults
#   IW5_ASYNC=0        MW3 shaders compile while drawing
#   IW5_SHADER_CACHE=0 MW3 keeps no shader caches between runs
#   IW5_PRELOAD=1      MW3 preloads a map's shaders on its loading screen
#                      instead of instant map entry (default: off)
#   IW5_METAL_PARALLEL=0  Metal compiles a few shaders at a time
#   IW4_GRAPHICS=0     Modern Warfare 2 keeps its own first-start video defaults
#   IW4_SCREEN=0       MW2 keeps the resolution set in the game
#   IW4_PRELOAD=1      MW2 preloads a map's shaders while it loads: the first
#                      visit takes longer to load and nothing appears late (default: off)
#   WW2_PRELOAD=1      WWII's campaign preloads a mission's shaders while it loads
#                      (~45 s longer; under DXMT nothing appears sooner in play)
#   STEAM_SCREEN=0     Steam Library games keep a windowed mode chosen in their
#                      options (default: fullscreen at the desktop's size every start)
#   WW2_SCREEN=0       the same for WWII only
#   WW2_NETSTATE=0     WWII multiplayer / Zombies ask Wine's network state on
#                      every frame online (~10 ms each) instead of a cached answer
#   AW_PRELOAD=1       Advanced Warfare's campaign preloads a mission's shaders (as WWII's)
#   AW_MP_MAXFPS=0     AW multiplayer keeps the frame cap saved in its profile
#   AW_NETSTATE=0      AW multiplayer / Exo Zombies get Wine's own network-state answer
#   AW_HWBP64=0        disable 64-bit Rosetta hardware-breakpoint emulation for AW MP / S1X
#   IW6_HWBP64=0       disable 64-bit Rosetta hardware-breakpoint emulation for Ghosts MP / IW6X
#   S1X_HWBP64=0       disable 64-bit Rosetta hardware-breakpoint emulation for S1X Client
#   IW6X_HWBP64=0      disable 64-bit Rosetta hardware-breakpoint emulation for IW6X
#   IW6_TUNE=0         Ghosts keeps its own tessellation/motion blur and may
#                      load NVIDIA's HBAO+/TXAA/APEX libraries
#   CURSOR_FIX=0       on macOS 26+, keep the transparent-cursor fix (a fast
#                      mouse no longer lowers the frame rate) to Black Ops II
#   SKIP_INTRO=0       play the logo movies when WaW, BO2 and MW3 start
#   BO1_SKIP_INTRO=1   skip Black Ops' startup intro movie (default: play it)
#   BOIII_SCREEN=0     Black Ops III keeps its own window mode, size and frame cap
#   IW7_SCREEN=0       Infinite Warfare (Steam) keeps the resolution and refresh
#                      rate saved in its profile
#   IW7_ASYNC=0        Infinite Warfare shaders compile while drawing
#   IW7_FRAME_PACING=0 no DXMT frame pacing at the frame-rate cap (Infinite Warfare)
#   IW7_DXMT_FIX=0     Infinite Warfare on the engine's DXMT instead of Advanced
#                      Warfare's fixed one (its tessellation crashes it there)
#   MILES_AUDIO_FALLBACK=0  keep the CoD/UO audio setting without a WinMM probe
#   WW2_DIAGNOSTICS=0  omit WWII context from crash reports
#   SETTINGS_GUARD=0   "Set Optimal Settings?" may apply the game's own guesses
#   GAME_ARGS="..."    extra game arguments (offline modes)
set -uo pipefail
kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/tools/migrate.sh"   # an install of the previous name
if [ -f "$home/settings.conf" ]; then
  while IFS= read -r _set_line || [ -n "${_set_line:-}" ]; do
    _set_line=${_set_line%$'\r'}
    case "$_set_line" in *=*) ;; *) continue ;; esac
    k=${_set_line%%=*}
    v=${_set_line#*=}
    case "$k" in ''|\#*) continue ;; esac
    k=${k//[[:space:]]/}
    # Folder and CoreAudio device values are taken as written: a "#", trailing
    # space, or trailing "=" can be part of a Mac folder name or CoreAudio UID.
    case "$k" in
      *_DIR) ;;
      *_AUDIO_DEVICE|*_AUDIO_DEVICE_NAME) v=${v//$'\r'/} ;;
      *) v=${v%%#*}; v=${v%"${v##*[![:space:]]}"} ;;
    esac
    [[ "$k" =~ ^[A-Z_][A-Z0-9_]*$ ]] && [ -z "${!k+x}" ] && export "$k=$v"
  done < "$home/settings.conf"
fi
if [ -f "$kit/tools/rosetta-hot-pages.sh" ]; then
  . "$kit/tools/rosetta-hot-pages.sh"
  sil_rosetta_hot_pages_capture_user
fi
case "${1:-}:${2:-}" in
  own:coldwar-play) exec /bin/bash "$kit/coldwar.sh" ;;
  steam:coldwar-play|steam:coldwar-sp) exec /bin/bash "$kit/coldwar.sh" --steam ;;
  t9mod:steam-play) exec /bin/bash "$kit/coldwar.sh" --steam --t9 ;;
  t9mod:play) exec /bin/bash "$kit/coldwar.sh" --t9 ;;
  stop:coldwar) exec /bin/bash "$kit/coldwar.sh" stop ;;
  own:bo6-sp|own:bo6-play) exec /bin/bash "$kit/bo6.sh" launch --own ;;
  steam:bo6-play|steam:bo6-t10) exec /bin/bash "$kit/bo6.sh" launch --steam ;;
  t10mod:play|bo6:t10) exec /bin/bash "$kit/bo6.sh" launch --t10 ;;
  bo6:*) exec /bin/bash "$kit/bo6.sh" launch ;;
  stop:bo6) exec /bin/bash "$kit/bo6.sh" stop ;;
  bo7:*|steam:bo7-kronos) exec /bin/bash "$kit/bo7-kronos.sh" launch ;;
  stop:bo7) exec /bin/bash "$kit/bo7-kronos.sh" stop ;;
  mw19:*|own:mw19-play|own:mw19-sp) exec /bin/bash "$kit/mw19.sh" launch ;;
  steam:mw19-play|steam:mw19-sp) exec /bin/bash "$kit/mw19.sh" launch --steam ;;
  stop:mw19) exec /bin/bash "$kit/mw19.sh" stop ;;
  mwii:sp|own:mwii-sp) exec /bin/bash "$kit/iw-dx12.sh" mwii launch --mode sp ;;
  mwii:mp|own:mwii-mp) exec /bin/bash "$kit/iw-dx12.sh" mwii launch --mode mp ;;
  mwii:*|own:mwii-play) exec /bin/bash "$kit/iw-dx12.sh" mwii launch ;;
  stop:mwii) exec /bin/bash "$kit/iw-dx12.sh" mwii stop ;;
  mwiii:sp|own:mwiii-sp) exec /bin/bash "$kit/iw-dx12.sh" mwiii launch --mode sp ;;
  mwiii:mp|own:mwiii-mp) exec /bin/bash "$kit/iw-dx12.sh" mwiii launch --mode mp ;;
  mwiii:*|own:mwiii-play) exec /bin/bash "$kit/iw-dx12.sh" mwiii launch ;;
  stop:mwiii) exec /bin/bash "$kit/iw-dx12.sh" mwiii stop ;;
  vanguard:*|own:vanguard-play|own:vanguard-sp) exec /bin/bash "$kit/iw-dx12.sh" vanguard launch ;;
  stop:vanguard) exec /bin/bash "$kit/iw-dx12.sh" vanguard stop ;;
  mw4:*|own:mw4-sp|own:mw4-play) exec /bin/bash "$kit/mw4.sh" launch ;;
  stop:mw4) exec /bin/bash "$kit/mw4.sh" stop ;;
  iw8mod:warzone|iw8mod:play)
    . "$kit/tools/iw8mod.sh"
    sil_iw8_use "${IW8MOD_DIR:-}" || die "$iw8_error"
    sil_iw8_crossarch_play
    exit $?
    ;;
  stop:iw8mod)
    . "$kit/tools/iw8mod.sh"
    sil_iw8_crossarch_stop
    exit 0
    ;;
  iw8x:play|iw8x:launch) exec /bin/bash "$kit/iw8x.sh" launch ;;
  iw8x:install) exec /bin/bash "$kit/iw8x.sh" install "${3:-}" ;;
  stop:iw8x) exec /bin/bash "$kit/iw8x.sh" stop ;;
esac
engine="$home/engine"
# Validate optional direct-connect target (IPv4:port) from live server double-click.
sil_valid_connect_server() {
  local v=${1:-} ip port o
  case "$v" in
    *:*:*) return 1 ;;
    *:*) ip=${v%:*}; port=${v#*:} ;;
    *) return 1 ;;
  esac
  case "$port" in ''|*[!0-9]*) return 1 ;; esac
  [ "$port" -ge 1 ] && [ "$port" -le 65535 ] || return 1
  local IFS=.
  # shellcheck disable=SC2086
  set -- $ip
  [ "$#" -eq 4 ] || return 1
  for o in "$1" "$2" "$3" "$4"; do
    case "$o" in ''|*[!0-9]*) return 1 ;; esac
    [ "$o" -ge 0 ] && [ "$o" -le 255 ] || return 1
  done
  return 0
}
sil_connect_server=""
if [ -n "${SIL_CONNECT_SERVER:-}" ] && sil_valid_connect_server "$SIL_CONNECT_SERVER"; then
  sil_connect_server=$SIL_CONNECT_SERVER
fi
# Validate optional Plutonium fs_game (mods/<name>) for Instant Join pre-mounted mods.
sil_valid_fs_game() {
  local v=${1:-} mod
  case "$v" in
    mods/*) mod=${v#mods/} ;;
    *) return 1 ;;
  esac
  [ -n "$mod" ] && [ "${#v}" -le 160 ] || return 1
  case "$mod" in
    */*|*\\*|.|..|.*|*.|*' '|*$'\t'|' '*|$'\t'*|*+*|*\"*|*\;*|*:*|*\**|*\?*|*\<*|*\>*|*\|*|*'/*'*) return 1 ;;
  esac
  case "$v" in
    *'//'*|*'/*'*) return 1 ;;
  esac
  if LC_ALL=C printf '%s' "$v" | grep -q '[[:cntrl:]]'; then return 1; fi
  return 0
}
sil_fs_game=""
if [ -n "${SIL_FS_GAME:-}" ] && sil_valid_fs_game "$SIL_FS_GAME"; then
  sil_fs_game=$SIL_FS_GAME
fi
export WINEPREFIX="$home/prefix" CX_ROOT="$engine" WINESERVER="$engine/bin/wineserver"
# Black Ops II's offline campaign had its own prefix (removed in 1.2.1;
# `bo2c` only stops with a message now)
if [ "${1:-}" = bo2c ] || [ "${1:-}" = bo2s ] || [ "${1:-}" = steam ] || [ "${1:-}" = cod4x ] || [ "${1:-}" = iw7mod ] || [ "${1:-}" = iw6x ] || [ "${1:-}" = s1x ] || [ "${1:-}" = horizonmw ] || [ "${1:-}" = own ]; then
  # bo2s and the Steam Library (steam): Steam for Windows in its own prefix
  # (steam.sh), which starts the game. CoD4X (cod4x), IW7-Mod (iw7mod),
  # IW6X (iw6x), S1X Client (s1x), Horizon MW (horizonmw) and Your Own Game
  # Files (own): the same prefix and Steam's game setup, without Steam
  if [ "${1:-}" = bo2c ]; then export WINEPREFIX="$home/prefix-bo2c"; else export WINEPREFIX="$home/prefix-steam"; fi
  # its Wine server runs through a link outside the engine folder, so the app
  # doesn't count the campaign's prefix as a game running
  mkdir -p "$home/campaign"; ln -sfn "$engine/bin/wineserver" "$home/campaign/wineserver"
  export WINESERVER="$home/campaign/wineserver"
elif [ "${1:-}" = iw6 ]; then
  export WINEPREFIX="$home/prefix-iw6"
elif [ "${1:-}" = battlenet ]; then
  # the Battle.net section (battlenet.sh): Battle.net in its own prefix, which
  # starts the game; its Wine server through the same link as Steam's
  export WINEPREFIX="$home/prefix-battlenet"
  mkdir -p "$home/campaign"; ln -sfn "$engine/bin/wineserver" "$home/campaign/wineserver"
  export WINESERVER="$home/campaign/wineserver"
fi
export WINEDLLPATH="$engine/lib/wine/x86_64-windows:$engine/lib/wine/x86_64-unix"
export WINEMSYNC=1 WINEDEBUG=${WINEDEBUG:--all} WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe="
plain_wine="$engine/lib/wine/x86_64-unix/wine"
wine="$plain_wine"
plutonium="$WINEPREFIX/drive_c/users/crossover/AppData/Local/Plutonium"
mkdir -p "$home/logs" "$home/cache"
. "$kit/tools/dx-redist.sh"
. "$kit/tools/configure-ds4.sh"

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
# log_cap <log>: the logs every start appends to (Steam Library games, CoD4X,
# IW7-Mod, the display mode helper) keep only their newest 1 MB once they pass
# 2 MB (Advanced Warfare's had reached 23 MB of DXMT messages); called before
# a start writes to it, so the start's own lines are always there in full.
# The file stays the same file, so a program still appending to it goes on.
log_cap() {
  local f=$1 t
  [ -f "$f" ] && [ "$(stat -f %z "$f" 2>/dev/null || echo 0)" -gt 2097152 ] || return 0
  t=$(mktemp "${TMPDIR:-/tmp}/siliconium-log.XXXXXX") || return 0
  { printf '%s\n' "--- $(date) (older lines removed: Siliconium keeps the newest 1 MB of this log)"
    tail -c 1048576 "$f" | tail -n +2
    printf '\n--- End of retained Siliconium log ---\n'; } > "$t" && cat "$t" > "$f"
  rm -f "$t"
}
# Cap any oversized logs (> 2 MB) during idle prewarm/stop so logs/ never bloats.
log_cap_sweep() {
  local f
  # One scan instead of one stat process per log before Wine can start.
  # log_cap still checks the size again just before trimming a candidate.
  while IFS= read -r -d '' f; do
    log_cap "$f"
  done < <(find -H "$home/logs" -maxdepth 1 -type f -name '*.log' ! -name '.*' -size +2097152c -print0 2>/dev/null)
}
# Match a running Wine executable while ignoring Siliconium's own helpers
# (iw6-focus receives the target exe name as its final argument).
# Drain ps to EOF (never `exit` early inside awk) so `set -o pipefail` cannot
# turn a matching ps|awk pipeline into SIGPIPE (exit 141 = false).
sil_wine_running() {   # <eregex>
  ps -axww -o args= | awk -v pat="$1" 'BEGIN{rc=1; p=tolower(pat)} {l=tolower($0)} l ~ p && l !~ /iw6-focus|iw6-restore\.exe|launch\.sh|awk/ {rc=0} END{exit rc}'
}
. "$kit/tools/dl-progress.sh"
# A community client's copy of a Steam game (CoD4X, IW7-Mod: tools/steam-copy.sh):
# Steam's files leave it a minute after this start ends, however it ends (the
# game quit, Stop, an error); a start in that minute keeps them
copy_release() {
  [ -n "${sil_copy_dir:-}" ] || return 0
  ( /bin/bash "$kit/tools/steam-copy.sh" release "${sil_copy_client:-$s_client}" "$sil_copy_dir" "$sil_copy_gen" 60 > /dev/null 2>&1 & )
}
. "$kit/tools/winpath.sh"
. "$kit/tools/game-bundle.sh"
use_wine "$wine"   # macOS Game Mode for every game (tools/game-bundle.sh)
# Classic Rosetta QoS interposer (kit/tools/classic-qos-x86_64.c ->
# payload/lib64/libsil-classic-qos-x86_64.dylib): elevates mtld3d & DXMT
# frame-critical threads to QOS_CLASS_USER_INTERACTIVE and boosts Rosetta's
# com.apple.rosetta.exceptionserver to Tier-0 Mach QoS (includes a no-op arm64
# slice so DYLD_INSERT_LIBRARIES passes cleanly through x87-bundle/x87sidecar).
# Opt-outs: SIL_CLASSIC_QOS=0 (master), SIL_CLASSIC_THREAD_QOS=0, SIL_ROSETTA_EXCSRV_QOS=0.
sil_classic_qos_dyld() {
  local cur="${DYLD_INSERT_LIBRARIES:-}" lib="$kit/payload/lib64/libsil-classic-qos-x86_64.dylib"
  if [ "${SIL_CLASSIC_QOS:-1}" = 0 ] || [ ! -f "$lib" ]; then
    printf '%s' "$cur"
    return 0
  fi
  case ":$cur:" in
    *":$lib:"*) printf '%s' "$cur" ;;
    "::")       printf '%s' "$lib" ;;
    *)          printf '%s:%s' "$cur" "$lib" ;;
  esac
}
sil_classic_qos_env_args=()
sil_classic_qos_env_kv=()
sil_prepare_classic_qos_env() {
  local dyld
  dyld=$(sil_classic_qos_dyld)
  if [ -n "$dyld" ]; then
    sil_classic_qos_env_args=(env "DYLD_INSERT_LIBRARIES=$dyld")
    sil_classic_qos_env_kv=("DYLD_INSERT_LIBRARIES=$dyld")
  else
    sil_classic_qos_env_args=()
    sil_classic_qos_env_kv=()
  fi
}
# focus_helper <program> [pid]: payload/iw6/iw6-focus (tools/iw6-focus.swift)
# for the game's Mac process (that pid, or 0: found by its program name once
# its window is up, when a launcher or another Windows program starts it):
# the game is made the active app when its window appears, if Siliconium,
# Steam, Battle.net or the game's launcher is still in front (macOS does not
# bring forward a program a background process starts: the menu bar stayed
# over the game until a click, and Game Mode stayed off), and its window is
# restored at once after Cmd-Tab (a restore helper kept running in Wine). It
# ends with the game; never over another app the player switched to.
exit_hooks=()
run_exit_hooks() {
  local i
  for ((i=${#exit_hooks[@]}-1; i>=0; i--)); do
    eval "${exit_hooks[$i]}"
  done
}
add_exit_hook() {
  local h
  for h in ${exit_hooks[@]+"${exit_hooks[@]}"}; do
    [ "$h" = "$1" ] && return 0
  done
  exit_hooks+=("$1")
  trap run_exit_hooks EXIT
}
is_default_home() {
  case "$home" in
    "$HOME/Library/Application Support/Siliconium"|"/Users/Shared/Siliconium-$UID") return 0 ;;
    *) return 1 ;;
  esac
}
sil_focus_from="io.github.siliconium:Steam.exe:Battle.net.exe:plutonium-launcher-win32.exe:iw4x-launcher.exe"
focus_pid=
stop_focus_helper() {
  if [ -n "${focus_pid:-}" ]; then
    kill "$focus_pid" 2>/dev/null || true
    wait "$focus_pid" 2>/dev/null || true
    focus_pid=
  fi
}
focus_helper() {
  stop_focus_helper
  [ -x "$kit/payload/iw6/iw6-focus" ] && [ -f "$kit/payload/iw6/iw6-restore.exe" ] || return 1
  local hide_on_deactivate=1
  [ "${HIDE_ON_CMDTAB:-1}" = 0 ] && hide_on_deactivate=0
  SIL_FOCUS_FROM="$sil_focus_from" SIL_HIDE_ON_DEACTIVATE="$hide_on_deactivate" \
    SIL_RESTORE_GAMMA_ON_DEACTIVATE="${SIL_REAPPLY_GAMMA:-0}" \
    "$kit/payload/iw6/iw6-focus" "${2:-0}" "$wine" "$kit/payload/iw6/iw6-restore.exe" "$1" \
    >> "${log:-/dev/null}" 2>&1 &
  focus_pid=$!
  add_exit_hook stop_focus_helper
}
prefix_wineserver_alive() {   # <prefix>
  local pfx="${1:-${WINEPREFIX:-}}" pfx_real="" dev="" ino="" sdir=""
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 1
  pfx_real=$(cd -P -- "$pfx" 2>/dev/null && pwd -P) || pfx_real="$pfx"
  read -r dev ino < <(/usr/bin/stat -f '%d %i' "$pfx_real" 2>/dev/null) || return 1
  case "$dev:$ino" in ''|*[!0-9:]*) return 1 ;; esac
  sdir=$(printf '/private/tmp/.wine-%s/server-%x-%x' "$(/usr/bin/id -u)" "$dev" "$ino")
  [ -S "$sdir/socket" ] || return 1
  /usr/sbin/lsof -t "$sdir/lock" >/dev/null 2>&1
}
reap_orphan_winedevices() {   # <prefix>
  local pfx="${1:-${WINEPREFIX:-}}" pfx_real="" pid="" cwd=""
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0
  pfx_real=$(cd -P -- "$pfx" 2>/dev/null && pwd -P) || pfx_real="$pfx"
  pfx_real=${pfx_real%/}
  [ -n "$pfx_real" ] && [ "$pfx_real" != "/" ] || return 0
  for pid in $(/usr/bin/pgrep -if 'winedevice(-ec)?\.exe|plugplay\.exe|explorer\.exe|services\.exe|svchost\.exe|rpcss\.exe|conhost\.exe' 2>/dev/null || true); do
    cwd=$(/usr/sbin/lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | awk '/^n/ && !seen { print substr($0, 2); seen=1 }' || true)
    case "$cwd/" in "$pfx_real/"*) kill -KILL "$pid" 2>/dev/null || true ;; esac
  done
}
stop_all() { "$WINESERVER" -k 2>/dev/null; "$WINESERVER" -w 2>/dev/null; reap_orphan_winedevices "$WINEPREFIX"; }
# A display mode hold (hold_1x_size) that was killed before it could put the
# desktop's mode back: put it back now, unless the player chose another mode
# since (tools/displaymode restore). A hold that is still on is left alone: it
# restores the mode itself once its game has ended.
restore_display() { "$kit/tools/displaymode" restore >> "$home/logs/displaymode.log" 2>&1 || true; }
held_1x_watcher=
held_1x_dm=
release_displaymode() {
  [ -n "${held_1x:-}" ] || return 0
  held_1x=
  if [ -n "${held_1x_dm:-}" ]; then
    kill -TERM "$held_1x_dm" 2>/dev/null || true
    wait "$held_1x_dm" 2>/dev/null || true
    held_1x_dm=
  fi
  if [ -n "${held_1x_watcher:-}" ]; then
    kill -TERM "$held_1x_watcher" 2>/dev/null || true
    held_1x_watcher=
  fi
  restore_display
}

game=${1:-}; mode=${2:-}
# Offline BO2 preparation only owns the Plutonium prefix. Keep Steam downloads
# and other prefixes running between maps.
[ "$game:$mode" = stop:bo2-prep ] && { restore_display; stop_all; exit 0; }
[ "$game:$mode" = stop:iw6 ] && { restore_display; WINEPREFIX="$home/prefix-iw6" stop_all; exit 0; }
[ "$game:$mode" = stop:iw7mod ] && {
  if is_default_home; then
    pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || true
  fi
  restore_display
  if is_default_home; then
    pkill -TERM -if 'iw7-mod\.exe|iw7_ship\.exe' 2>/dev/null || true
    for _i in $(seq 1 15); do pgrep -if 'iw7-mod\.exe|iw7_ship\.exe' >/dev/null 2>&1 || break; sleep 0.2; done
    pkill -KILL -if 'iw7-mod\.exe|iw7_ship\.exe' 2>/dev/null || true
  fi
  exit 0; }
[ "$game:$mode" = stop:iw6x ] && {
  if is_default_home; then
    pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || true
  fi
  restore_display
  if is_default_home; then
    pkill -TERM -if 'iw6x\.exe' 2>/dev/null || true
    for _i in $(seq 1 15); do pgrep -if 'iw6x\.exe' >/dev/null 2>&1 || break; sleep 0.2; done
    pkill -KILL -if 'iw6x\.exe' 2>/dev/null || true
  fi
  exit 0; }
[ "$game:$mode" = stop:s1x ] && {
  if is_default_home; then
    pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || true
  fi
  restore_display
  if is_default_home; then
    pkill -TERM -if 's1x\.exe' 2>/dev/null || true
    for _i in $(seq 1 15); do pgrep -if 's1x\.exe' >/dev/null 2>&1 || break; sleep 0.2; done
    pkill -KILL -if 's1x\.exe' 2>/dev/null || true
  fi
  exit 0; }
[ "$game" = stop ] && {
  rm -f "$home/cache/.sil-prewarmed"
  # Restore display mode & gamma BEFORE stopping wineservers so macOS never
  # tears down a live fullscreen surface while stuck in a 1x display mode.
  if is_default_home; then
    pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || true
    for _i in $(seq 1 25); do pgrep -qf '/tools/displaymode [0-9]' 2>/dev/null || break; sleep 0.15; done
  fi
  restore_display
  "$kit/tools/displaymode" restore-gamma 2>/dev/null || true
  if is_default_home; then
    pkill -f 'cod4x18_dedrun\.exe' 2>/dev/null || true
    pkill -TERM -f 'KronosLauncher\.exe' 2>/dev/null || true
    pkill -TERM -f 'cod25-cod\.exe' 2>/dev/null || true
    pkill -TERM -if '(^|[[:space:]"])C:\\mw4\\(sp26\\)?sp26-cod\.exe([[:space:]"]|$)' 2>/dev/null || true
    pkill -TERM -if 'C:\\mw2019\\ModernWarfare\.exe' 2>/dev/null || true
    pkill -TERM -if 'C:\\iw8mod\\(iw8-mod|ModernWarfare|game_dx12_ship_replay)\.exe' 2>/dev/null || true
    pkill -TERM -if '(^|[[:space:]"])(C:\\Program Files\\IW8x\\IW8x|[A-Za-z]:\\(.*\\)?(ModernWarfare|game_dx12_ship_replay))\.exe([[:space:]"]|$)' 2>/dev/null || true
  fi
  stop_all
  # Rosetta prefixes only (Wine 12 CrossArch prefixes are stopped with their own
  # Wine 12 servers or delegated DX12 stop handlers below).
  for pfx in "$home/prefix-bo2c" "$home/prefix-steam" "$home/prefix-battlenet" "$home/prefix-iw6" "$home/prefix-bo7-native" "$home/prefix-mw19-native" "$home/prefix-mw19-steam-native" "$home/prefix-mwii-native" "$home/prefix-mwiii-native" "$home/prefix-vanguard-native"; do
    [ ! -L "$pfx" ] && [ -d "$pfx" ] || continue
    WINEPREFIX="$pfx" "$WINESERVER" -k 2>/dev/null || true
    reap_orphan_winedevices "$pfx"
  done
  # Delegate DX12 stop handlers when present (display already restored above).
  if [ -f "$kit/coldwar.sh" ] && { [ -d "$home/prefix-coldwar-crossarch" ] || [ -d "$home/prefix-coldwar-steam-crossarch" ] || [ -d "$home/prefix-coldwar-native" ]; }; then
    SIL_DISPLAYMODE_BIN=/nonexistent /bin/bash "$kit/coldwar.sh" stop || true
  fi
  if [ -f "$kit/bo6.sh" ] && { [ -d "$home/prefix-bo6-crossarch" ] || [ -d "$home/prefix-bo6-steam-crossarch" ] || [ -f "$home/cache/bo6-crossarch/launch.pid" ]; }; then
    SIL_DISPLAYMODE_BIN=/nonexistent /bin/bash "$kit/bo6.sh" stop || true
  fi
  if [ -f "$kit/bo7-kronos.sh" ] && { [ -d "$home/prefix-bo7-crossarch" ] || [ -d "$home/prefix-bo7-native" ]; }; then
    SIL_DISPLAYMODE_BIN=/nonexistent /bin/bash "$kit/bo7-kronos.sh" stop || true
  fi
  if [ -f "$kit/mw19.sh" ] && { [ -d "$home/prefix-mw19-crossarch" ] || [ -d "$home/prefix-mw19-native" ] || [ -d "$home/prefix-mw19-steam-crossarch" ] || [ -d "$home/prefix-mw19-steam-native" ]; }; then
    SIL_DISPLAYMODE_BIN=/nonexistent /bin/bash "$kit/mw19.sh" stop || true
  fi
  if [ -f "$kit/iw-dx12.sh" ]; then
    for iw_id in mwii mwiii vanguard; do
      if [ -d "$home/prefix-${iw_id}-crossarch" ] || [ -d "$home/prefix-${iw_id}-native" ] || [ -f "$home/cache/${iw_id}-crossarch/launch.pid" ]; then
        SIL_DISPLAYMODE_BIN=/nonexistent /bin/bash "$kit/iw-dx12.sh" "$iw_id" stop || true
      fi
    done
  fi
  if [ -f "$kit/mw4.sh" ] && { [ -d "$home/prefix-mw4-crossarch" ] || [ -f "$home/cache/mw4-crossarch/launch.pid" ]; }; then
    SIL_DISPLAYMODE_BIN=/nonexistent /bin/bash "$kit/mw4.sh" stop || true
  fi
  if [ -f "$kit/iw8x.sh" ] && { [ -d "$home/prefix-iw8x-crossarch" ] || [ -f "$home/cache/iw8x-crossarch/launch.pid" ]; }; then
    SIL_DISPLAYMODE_BIN=/nonexistent /bin/bash "$kit/iw8x.sh" stop || true
  fi
  # Use the matching Wine 12 ARM64 server for every CrossArch prefix (covers
  # prefixes whose dedicated script was not present or already skipped).
  for pfx in "$home/prefix-bo6-crossarch" "$home/prefix-bo6-steam-crossarch" "$home/prefix-bo7-crossarch" "$home/prefix-mw4-crossarch" "$home/prefix-mw19-crossarch" "$home/prefix-mw19-steam-crossarch" "$home/prefix-coldwar-crossarch" "$home/prefix-coldwar-steam-crossarch" "$home/prefix-mwii-crossarch" "$home/prefix-mwiii-crossarch" "$home/prefix-vanguard-crossarch" "$home/prefix-iw8-crossarch" "$home/prefix-iw8-crossarch-144" "$home/prefix-iw8-crossarch-138" "$home/prefix-iw8x-crossarch"; do
    [ ! -L "$pfx" ] && [ -d "$pfx" ] || continue
    ca_name=${pfx##*/prefix-}
    ca_name=${ca_name%-144}
    ca_name=${ca_name%-138}
    [ "$ca_name" = "mw19-steam-crossarch" ] && ca_name="mw19-crossarch"
    [ "$ca_name" = "coldwar-steam-crossarch" ] && ca_name="coldwar-crossarch"
    [ "$ca_name" = "bo6-steam-crossarch" ] && ca_name="bo6-crossarch"
    ca_engine="$home/cache/${ca_name}-engine"
    if [ ! -L "$home/cache" ] && [ ! -L "$ca_engine" ] && [ ! -L "$ca_engine/bin" ] &&
       [ ! -L "$ca_engine/bin/wineserver" ] && [ -x "$ca_engine/bin/wineserver" ]; then
      WINEPREFIX="$pfx" "$ca_engine/bin/wineserver" -k 2>/dev/null || true
    fi
    reap_orphan_winedevices "$pfx"
  done
  [ -x /Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl ] &&
    /Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl game-mode set auto >/dev/null 2>&1 || true
  log_cap_sweep
  exit 0; }
if [ "$game" = prewarm ]; then
  log_cap_sweep
  if [ "$mode" = steam ]; then
    export WINEPREFIX="$home/prefix-steam"
    mkdir -p "$home/campaign"
    ln -sfn "$engine/bin/wineserver" "$home/campaign/wineserver"
    export WINESERVER="$home/campaign/wineserver"
    pgrep -if 'steam\.exe' >/dev/null 2>&1 && exit 0
  fi
  [ -x "$plain_wine" ] && [ -x "$WINESERVER" ] && [ -d "$WINEPREFIX/drive_c" ] || exit 0
  # Only pre-warm when idle (no game running and no wineserver already up).
  sil_wine_running 't4mp\.exe|t4sp\.exe|t5mp\.exe|t5sp\.exe|t6mp\.exe|t6zm\.exe|t6sp\.exe|t6sp-mod\.exe|iw3sp\.exe|iw3sp_mod\.exe|iw3mp\.exe|iw4sp\.exe|iw4mp\.exe|iw5mp\.exe|iw5sp\.exe|boiii(-[[:alnum:]._-]+)?\.exe|blackops3\.exe|blackops4\.exe|iw4x(-launcher)?\.exe|iw6sp64_ship\.exe|iw6mp64_ship\.exe|iw6x\.exe|s1_sp64_ship\.exe|s1_mp64_ship\.exe|s1x\.exe|s2_sp64_ship\.exe|s2_mp64_ship\.exe|iw7_ship\.exe|iw7-mod\.exe|h1_sp64_ship\.exe|h1_mp64_ship\.exe|hmw-mod\.exe|h2-mod\.exe|mw2cr\.exe|h2_sp64_bnet_ship\.exe|hmw launcher\.exe|cb-launcher\.exe|codsp\.exe|codmp\.exe|coduosp\.exe|coduomp\.exe|cod2sp_s\.exe|cod2mp_s\.exe|codwaw\.exe|codwawmp\.exe|blackops\.exe|blackopsmp\.exe|modlauncher\.exe|plutonium-launcher-win32\.exe|plutonium-bootstrapper-win32\.exe' && exit 0
  pgrep -f "$WINESERVER" >/dev/null 2>&1 && exit 0
  if ! prefix_wineserver_alive "$WINEPREFIX"; then
    reap_orphan_winedevices "$WINEPREFIX"
  fi
  declare -F sil_rosetta_hot_pages_resolve >/dev/null 2>&1 && sil_rosetta_hot_pages_resolve other
  declare -F configure_ds4_env >/dev/null 2>&1 && configure_ds4_env
  if declare -F configure_ds4_cx_env >/dev/null 2>&1; then
    configure_ds4_cx_env "$WINEPREFIX" || true
  fi
  "$WINESERVER" -p 120 >/dev/null 2>&1 </dev/null || exit 0
  env -u WINELOADER "$plain_wine" cmd /c exit 0 >/dev/null 2>&1 </dev/null || true
  [ "$mode" != steam ] && : > "$home/cache/.sil-prewarmed"
  exit 0
fi
# Wait for the game to exit. When reusing a pre-warmed persistent wineserver
# (wineserver -p 120), poll the game process instead of blocking 120 s on
# wineserver -w, then cleanly stop wineserver so its registry flushes to disk.
wait_wine_exit() {   # wait_wine_exit <eregex> [wait_for_spawn:0|1]
  local pat=$1 spawn=${2:-0} i
  if [ "${prewarm_active:-0}" = 1 ]; then
    if [ "$spawn" = 1 ]; then
      for i in $(seq 20); do sil_wine_running "$pat" && break; sleep 0.25; done
    fi
    while sil_wine_running "$pat"; do sleep 1; done
    release_displaymode
    declare -F mtld3d_save_cache >/dev/null 2>&1 && mtld3d_save_cache
    "$WINESERVER" -k 2>/dev/null; "$WINESERVER" -w 2>/dev/null
  else
    "$WINESERVER" -w 2>/dev/null
    release_displaymode
    declare -F mtld3d_save_cache >/dev/null 2>&1 && mtld3d_save_cache
  fi
  stop_focus_helper
  if ! prefix_wineserver_alive "$WINEPREFIX"; then
    reap_orphan_winedevices "$WINEPREFIX"
  fi
}
[ -x "$wine" ] || die "the engine is not installed"
# CoD4X, IW7-Mod or Your Own Game Files without the Steam Library set up yet:
# Steam's prefix, without Steam (Steam for Windows can be added to it later)
if { [ "$game" = cod4x ] || [ "$game" = iw7mod ] || [ "$game" = iw6x ] || [ "$game" = s1x ] || [ "$game" = horizonmw ] || [ "$game" = own ]; } && [ ! -f "$WINEPREFIX/system.reg" ]; then
  case "$game" in
    cod4x)     own_init_label="CoD4X" ;;
    iw7mod)    own_init_label="IW7-Mod" ;;
    iw6x)      own_init_label="IW6X" ;;
    s1x)       own_init_label="S1X Client" ;;
    horizonmw) own_init_label="Horizon MW" ;;
    *)         own_init_label="offline games" ;;
  esac
  printf '==> %s\n' "Preparing Wine for $own_init_label"
  "$wine" wineboot --init > "$home/logs/steam-wineboot.log" 2>&1
  "$WINESERVER" -w 2>/dev/null
fi
[ -d "$WINEPREFIX/drive_c" ] || die "the Wine prefix is not set up"
if ! prefix_wineserver_alive "$WINEPREFIX"; then
  reap_orphan_winedevices "$WINEPREFIX"
fi
# Engines installed by a quarantined (browser-downloaded) Siliconium carry the
# quarantine flag, and Gatekeeper refuses to load them ("winemetal.so Not
# Opened"). Checking two files is cheap; clear the engine when one has it.
for f in "$wine" "$engine/lib/wine/x86_64-unix/winemetal.so" "$engine/lib/wine/x86_64-unix/winemac.so"; do
  if xattr -p com.apple.quarantine "$f" > /dev/null 2>&1; then
    xattr -dr com.apple.quarantine "$engine" "$kit" 2>/dev/null; break
  fi
done
# Unified DXMT v0.80 updater (shared with steam.sh, battlenet.sh, bo3-modtools.sh).
if [ -f "$kit/tools/sync-dxmt.sh" ]; then
  . "$kit/tools/sync-dxmt.sh"
else
  install_own_winemetal() { return 0; }
fi

# Patches and settings are on unless set to 0.
on() { [ "${!1:-1}" != 0 ]; }
# The D3D11 games share DXMT's shader and frame-pacing settings.
dxmt_config() {
  local settings=$1 cap=$2 config
  if on "${settings}_ASYNC"; then config="d3d11.asyncPipelineCompile=True;"
  else config="d3d11.asyncPipelineCompile=False;"; fi
  if [ "$settings" = BO2 ] && [ "${BO2_DEFER_BINDS:-1}" = 0 ]; then
    config="${config}d3d11.deferPipelineBinds=False;"
  fi
  if [ "$cap" != 0 ] && on "${settings}_FRAME_PACING"; then
    config="d3d11.preferredMaxFrameRate=$cap;$config"
  fi
  # Low-latency presentation & phase-locked CPU frame pacing
  # (patches/dxmt-low-latency-present-v0.80.patch):
  # - displaySyncEnabled=0 avoids macOS WindowServer/input contention with mouse look
  #   while presentDrawableAfterMinimumDuration (-0.5 ms VBlank guard) stays tear-free.
  # - maximumDrawableCount=-1 (auto): 2 drawables at <=90 Hz paced, 3 at >90 Hz / uncapped.
  # - presentSyncMode=1: phase-locked steady CPU frame pacer with damped feedback on
  #   nextDrawable() wait (cuts 60 Hz Present->Glass from ~92 ms to ~37 ms with 0 drops
  #   and 0 mouse-sweep jitter, while holding 160.00 FPS flat at 160 Hz 1x).
  # DXMT_LATENCY_FIX=0 restores stock DXMT.
  if [ "${DXMT_LATENCY_FIX:-1}" != 0 ]; then
    # Heavy 2020 Beenox SP (MW2R / H2) benefits from maxFrameLatency=2 so
    # Rosetta 2 CPU encoding overlaps with Metal GPU work instead of serializing.
    local lat_var="${settings}_MAX_LATENCY" lat_default=1
    [ "$settings" = H2 ] && lat_default=2
    local lat="${DXMT_MAX_LATENCY:-${!lat_var:-$lat_default}}"
    config="${config}d3d11.displaySyncEnabled=${DXMT_DISPLAY_SYNC:-0};d3d11.maxFrameLatency=${lat};d3d11.maximumDrawableCount=${DXMT_MAX_DRAWABLES:--1};d3d11.presentSyncMode=${DXMT_PRESENT_SYNC:-1};d3d11.framebufferOnly=True;"
  fi
  # Optional DXMT spatial upscale factor (opt-in only via DXMT_UPSCALE_FACTOR,
  # e.g. 1.3334 when running a game at 1080p on a 1440p monitor; DXMT upscales
  # the swapchain UP from the game's resolution, unlike mtld3d's render.scale).
  if [ -n "${DXMT_UPSCALE_FACTOR:-}" ]; then
    local fx_factor
    fx_factor=$(awk -v f="$DXMT_UPSCALE_FACTOR" 'BEGIN { if (f > 1.0 && f <= 2.0) printf "%.4f", f }')
    [ -n "$fx_factor" ] && config="${config}d3d11.metalSpatialUpscaleFactor=${fx_factor};"
  fi
  # <GAME>_TESS_FACTOR=1..64: d3d11.maxTessFactor (upstream ef11653, built into
  # payload/steam/aw-d3d11.dll via patches/dxmt-ts-indirect-v0.80.patch). MW2R
  # (H2) defaults to 4 (keeps 3D terrain tessellation while cutting GPU time by
  # ~17% vs 8; set H2_TESS_FACTOR=0 or 8 in settings.conf to override).
  local tf="${settings}_TESS_FACTOR" tf_default=""
  [ "$settings" = H2 ] && tf_default=4
  local tf_val="${!tf:-$tf_default}"
  case "$tf_val" in [1-9]|[1-5][0-9]|6[0-4]) config="${config}d3d11.maxTessFactor=${tf_val};" ;; esac
  printf '%s' "$config"
}

# Update a known Siliconium 0.2.3 module when Wine is stopped.
install_own_engine_module() {
  local driver="$engine/lib/wine/x86_64-unix/$1"
  local patched="$kit/payload/x86_64-unix/$1" digest staged
  shift
  [ -f "$patched" ] && grep -Fxq 'base=own 0.2.3' "$engine/siliconium.version" 2>/dev/null || return 0
  cmp -s "$driver" "$patched" && return 0
  digest=$(shasum -a 256 < "$driver") || return 1
  case " $* " in
    *" ${digest%% *} "*) ;;
    *) return 0 ;;
  esac
  staged=$(mktemp "$driver.XXXXXX") || return 1
  if ! cp -p "$patched" "$staged" ||
     { ! codesign -v "$staged" 2>/dev/null && ! codesign -fs - "$staged" 2>/dev/null; } ||
     { [ ! -e "$driver.sil-original" ] && ! ln "$driver" "$driver.sil-original"; } ||
     ! mv -f "$staged" "$driver"; then
    rm -f "$staged"
    return 1
  fi
}

# Reuse launch.sh's canonical allowlist block on early-exit routes (e.g.
# plutonium:online) without duplicating module SHA-256 lists.
sync_own_engine_module_from_allowlist() {   # <module_name>
  local mod=$1 allow
  [ -f "$kit/launch.sh" ] || return 0
  allow=$(awk -v m="$mod" '
    $1 == "install_own_engine_module" && $2 == m { in_blk = 1 }
    in_blk {
      for (i = 1; i <= NF; i++) {
        if (length($i) == 64 && $i ~ /^[0-9a-f]+$/) printf "%s ", $i
      }
      if ($0 ~ /\|\|/) exit
    }
  ' "$kit/launch.sh" 2>/dev/null)
  [ -n "$allow" ] || return 0
  # shellcheck disable=SC2086
  install_own_engine_module "$mod" $allow
}

sil_plutonium_auto_update() {
  [ "${PLUTONIUM_AUTO_UPDATE:-1}" != 0 ] || return 0
  [ -f "$plutonium/bin/plutonium-launcher-win32.exe" ] || return 0
  [ -f "$kit/tools/plutonium-update.py" ] || return 0
  if sil_wine_running 'plutonium-(launcher|bootstrapper)-win32\.exe'; then
    return 0
  fi
  /usr/bin/python3 -I "$kit/tools/plutonium-update.py" update "$plutonium" --best-effort --timeout 8 --quiet-up-to-date || true
}

case "$game:$mode" in
  plutonium:online)
    pl_root="$WINEPREFIX/drive_c/users/crossover/AppData/Local/Plutonium"
    pl_bin="$pl_root/bin"
    [ -f "$pl_bin/plutonium-launcher-win32.exe" ] || die "Plutonium is not installed in the prefix. Run Install first."
    declare -F sil_rosetta_hot_pages_resolve >/dev/null 2>&1 && sil_rosetta_hot_pages_resolve plutonium
    sil_plutonium_auto_update
    # This route exits before regular game setup. Upgrade existing engines too.
    install_own_winemetal ||
      printf '%s\n' 'Warning: could not install the unified DXMT translator update.' >&2
    # This shortcut bypasses the normal game block. Only update core Wine Unix
    # modules or initialize a prefix when no wineserver is active (never
    # interrupt an existing Plutonium session).
    if ! pgrep -f "$engine/bin/wineserver" >/dev/null 2>&1; then
      sync_own_engine_module_from_allowlist ntdll.so ||
        printf '%s\n' 'Warning: could not install the ntdll update.' >&2
      sync_own_engine_module_from_allowlist winebus.so ||
        printf '%s\n' 'Warning: could not install the SDL controller update.' >&2
      sync_own_engine_module_from_allowlist winecoreaudio.so ||
        printf '%s\n' 'Warning: could not install the audio driver update.' >&2
      sync_own_engine_module_from_allowlist winemac.so ||
        printf '%s\n' 'Warning: could not install the Mac window driver update (mouse, cursor, Cmd-Tab).' >&2
    fi
    declare -F configure_ds4_env >/dev/null 2>&1 && configure_ds4_env
    if ! sil_wine_running 'plutonium-(launcher|bootstrapper)-win32\.exe'; then
      configure_ds4_xinput "$WINEPREFIX" "$wine" ||
        printf '%s\n' 'Warning: could not set up PlayStation controller XInput mapping.' >&2
    fi
    _pl_ds4_warm=0
    if prefix_wineserver_alive "$WINEPREFIX"; then
      _pl_ds4_warm=1
    elif declare -F configure_ds4_cx_env >/dev/null 2>&1; then
      configure_ds4_cx_env "$WINEPREFIX" || true
    fi
    # Refresh saved game paths with short Windows drive letters before opening
    # the launcher so previously linked long Steam Library paths (issue #3) work
    # even when launched directly from Plutonium's own window.
    for pl_pair in "t4:${WAW_DIR:-}" "t5:${BO1_DIR:-}" "t6:${BO2_DIR:-${OWN_BO2_DIR:-}}" "iw5:${IW5_DIR:-${OWN_MW3_DIR:-}}"; do
      pl_id=${pl_pair%%:*} pl_dir=${pl_pair#*:}
      if [ -n "$pl_dir" ] && [ -d "$pl_dir/zone" ]; then
        /usr/bin/python3 -I "$kit/tools/plutonium-config.py" link "$pl_root/config.json" "$pl_id" "$(sil_winpath "$pl_dir")" || true
      fi
    done
    # Apply core macOS/DXMT/mtld3d/audio environment so games started directly
    # from Plutonium's own window also get Cmd+Tab hide, low-latency pacing,
    # non-captured fullscreen, and native XAudio2_7 / XAudio2_0 when enabled.
    if [ "${HIDE_ON_CMDTAB:-1}" != 0 ]; then
      export SIL_HIDE_ON_DEACTIVATE=1
      "$wine" reg add 'HKCU\Environment' /v __CX_UNIX_SIL_HIDE_ON_DEACTIVATE /d 1 /f > /dev/null 2>&1 || true
    else
      unset SIL_HIDE_ON_DEACTIVATE
      "$wine" reg delete 'HKCU\Environment' /v __CX_UNIX_SIL_HIDE_ON_DEACTIVATE /f > /dev/null 2>&1 || true
    fi
    if [ "${CURSOR_FIX:-1}" != 0 ] && [ "$(sw_vers -productVersion 2>/dev/null | cut -d. -f1)" -ge 26 ] 2>/dev/null; then
      export SIL_BO2_TRANSPARENT_CURSOR=1
      "$wine" reg add 'HKCU\Environment' /v __CX_UNIX_SIL_BO2_TRANSPARENT_CURSOR /d 1 /f > /dev/null 2>&1 || true
    else
      unset SIL_BO2_TRANSPARENT_CURSOR
      "$wine" reg delete 'HKCU\Environment' /v __CX_UNIX_SIL_BO2_TRANSPARENT_CURSOR /f > /dev/null 2>&1 || true
    fi
    for _pl_env in SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED SIL_WINEMAC_REGULAR_CONHOST SIL_WINEMAC_PRESERVE_HIDE_FOCUS \
                   SIL_ROSETTA_HOT_PAGES X87_JIT_HOT_PAGES; do
      if [ -n "${!_pl_env:-}" ]; then
        export "$_pl_env=${!_pl_env}"
        "$wine" reg add 'HKCU\Environment' /v "__CX_UNIX_${_pl_env}" /d "${!_pl_env}" /f > /dev/null 2>&1 || true
      else
        "$wine" reg delete 'HKCU\Environment' /v "__CX_UNIX_${_pl_env}" /f > /dev/null 2>&1 || true
      fi
    done
    # Never leak a BO3-pinned CoreAudio output device from shared prefix into Plutonium.
    unset SIL_AUDIO_OUTPUT_UID SIL_AUDIO_FOLLOW_DEFAULT __CX_UNIX_SIL_AUDIO_OUTPUT_UID __CX_UNIX_SIL_AUDIO_FOLLOW_DEFAULT
    "$wine" reg delete 'HKCU\Environment' /v __CX_UNIX_SIL_AUDIO_OUTPUT_UID /f > /dev/null 2>&1 || true
    "$wine" reg delete 'HKCU\Environment' /v __CX_UNIX_SIL_AUDIO_FOLLOW_DEFAULT /f > /dev/null 2>&1 || true
    if [ "$_pl_ds4_warm" = 1 ]; then
      for _pl_env in ${CONFIGURE_DS4_CX_VARS:-}; do
        if [ -n "${!_pl_env:-}" ]; then
          "$wine" reg add 'HKCU\Environment' /v "__CX_UNIX_${_pl_env}" /d "${!_pl_env}" /f > /dev/null 2>&1 || true
        else
          "$wine" reg delete 'HKCU\Environment' /v "__CX_UNIX_${_pl_env}" /f > /dev/null 2>&1 || true
        fi
      done
    fi
    export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
    export CX_GRAPHICS_BACKEND=dxmt
    case "${KEEP_HIDPI:-1}" in 0) pl_keep=0 ;; 2) pl_keep=2 ;; *) pl_keep=3 ;; esac
    read -r _ _ pl_cur_hz _ _ pl_plan_hz _ < <(SIL_KEEP_UNSCALED=$pl_keep "$kit/tools/displaymode" plan-full 2>/dev/null || true)
    pl_hz=${pl_plan_hz:-${pl_cur_hz:-}}
    [[ $pl_hz =~ ^[1-9][0-9]*$ ]] || pl_hz=$("$kit/tools/displaymode" current 2>/dev/null | awk '{print $3}')
    pl_cap=${MAXFPS:-${pl_hz:-0}}
    [[ $pl_cap =~ ^[1-9][0-9]*$ ]] || pl_cap=0
    pl_dxmt=$(dxmt_config BO2 "$pl_cap")
    export DXMT_CONFIG="$pl_dxmt"
    # A saved HKCU value overrides the exported environment on a reused prefix.
    "$wine" reg add 'HKCU\Environment' /v DXMT_CONFIG /d "$pl_dxmt" /f > /dev/null 2>&1 || true
    # Keep BO2 configs aligned with DXMT frame pacing when launched from Plutonium's own window.
    if [ "$pl_cap" != 0 ] && { on BO2_FRAME_PACING || [ "${BO2_VSYNC:-0}" != 1 ]; }; then
      pl_t6_players="$pl_root/storage/t6/players"
      pl_set_cvar() {
        local f=$1 k=$2 v=$3 tmp
        [ -f "$f" ] && [ ! -L "$f" ] || return 0
        tmp=$(mktemp "$f.sil.XXXXXX") || return 0
        if awk -v k="$k" -v v="$v" '
          $1 == "seta" && $2 == k { if (!seen) { printf "seta %s \"%s\"\n", k, v; seen = 1 }; next }
          { print }
          END { if (!seen) printf "seta %s \"%s\"\n", k, v }
        ' "$f" > "$tmp"; then
          cmp -s "$tmp" "$f" && rm -f "$tmp" || mv -f "$tmp" "$f"
        else
          rm -f "$tmp"
        fi
      }
      for pl_cfg in "$pl_t6_players/plutonium_zm.cfg" "$pl_t6_players/plutonium_mp.cfg" \
                    "$pl_t6_players"/mods/*/plutonium_zm.cfg "$pl_t6_players"/mods/*/plutonium_mp.cfg; do
        [ -f "$pl_cfg" ] && [ ! -L "$pl_cfg" ] || continue
        on BO2_FRAME_PACING && pl_set_cvar "$pl_cfg" com_maxfps 0
        [ "${BO2_VSYNC:-0}" != 1 ] && pl_set_cvar "$pl_cfg" r_vsync 0
      done
    fi
    if { [ "${BO1_XAUDIO:-1}" != 0 ] || [ "${BO2_XAUDIO:-1}" != 0 ]; } &&
       declare -F sil_dx_ensure >/dev/null 2>&1 &&
       sil_dx_ensure xaudio2_7 "${BO1_DIR:-}" "${BO2_DIR:-${OWN_BO2_DIR:-}}"; then
      mkdir -p "$WINEPREFIX/drive_c/windows/syswow64"
      if cmp -s "$SIL_DX_DLL" "$WINEPREFIX/drive_c/windows/syswow64/xaudio2_7.dll" ||
         cp "$SIL_DX_DLL" "$WINEPREFIX/drive_c/windows/syswow64/xaudio2_7.dll"; then
        "$wine" reg add 'HKCU\Software\Wine\AppDefaults\plutonium-bootstrapper-win32.exe\DllOverrides' /v xaudio2_7 /d native /f > /dev/null 2>&1 || true
      fi
    fi
    if [ "${WAW_XAUDIO:-1}" = 0 ]; then
      "$wine" reg delete 'HKCU\Software\Wine\AppDefaults\plutonium-bootstrapper-win32.exe\DllOverrides' /v xaudio2_0 /f > /dev/null 2>&1 || true
    elif declare -F sil_dx_ensure >/dev/null 2>&1; then
      if sil_dx_ensure xaudio2_0 "${WAW_DIR:-}" "${OWN_WAW_DIR:-}" &&
         mkdir -p "$WINEPREFIX/drive_c/windows/syswow64" &&
         { cmp -s "$SIL_DX_DLL" "$WINEPREFIX/drive_c/windows/syswow64/xaudio2_0.dll" ||
           cp "$SIL_DX_DLL" "$WINEPREFIX/drive_c/windows/syswow64/xaudio2_0.dll"; }; then
        "$wine" reg add 'HKCU\Software\Wine\AppDefaults\plutonium-bootstrapper-win32.exe\DllOverrides' /v xaudio2_0 /d native /f > /dev/null 2>&1 || true
      else
        "$wine" reg delete 'HKCU\Software\Wine\AppDefaults\plutonium-bootstrapper-win32.exe\DllOverrides' /v xaudio2_0 /f > /dev/null 2>&1 || true
      fi
    fi
    "$wine" reg add 'HKCU\Software\Wine\AppDefaults\plutonium-launcher-win32.exe\Direct3D' /v renderer /d gl /f > /dev/null 2>&1 || true
    if [ "${CAPTURE_DISPLAY:-0}" != 2 ]; then
      "$wine" reg add 'HKCU\Software\Wine\Mac Driver' /v CaptureDisplaysForFullscreen /d n /f > /dev/null 2>&1 || true
    fi
    "$wine" reg add 'HKCU\Software\Wine\AppDefaults\plutonium-bootstrapper-win32.exe\Mac Driver' /v CaptureDisplaysForFullscreen /d n /f > /dev/null 2>&1 || true
    cd "$pl_bin" || exit 1
    sil_prepare_classic_qos_env
    exec ${sil_classic_qos_env_args[@]+"${sil_classic_qos_env_args[@]}"} "$wine" "$pl_bin/plutonium-launcher-win32.exe" > "$home/logs/plutonium-online.log" 2>&1 ;;
  waw:online|waw:zombies|waw:campaign|waw:mp) dir=${WAW_DIR:-} t=t4 ;;
  bo1:online|bo1:zombies|bo1:campaign|bo1:mp) dir=${BO1_DIR:-} t=t5 ;;
  bo2:online|bo2:zombies|bo2:mp|bo2:declassified) dir=${BO2_DIR:-${OWN_BO2_DIR:-}} t=t6 ;;
  iw5:online|iw5:mp) dir=${IW5_DIR:-${OWN_MW3_DIR:-}} t=iw5 ;;
  iw4:play|iw4:launcher|iw4:bots) dir=${IW4_DIR:-${OWN_MW2_DIR:-}} t=iw4
    iw4_bots=0
    if [ "$mode" = bots ]; then
      [ -n "$dir" ] && [ -f "$dir/mods/mp_bots/z_svr_bots.iwd" ] ||
        die "Bot Warfare is not installed for IW4X yet. Install it first."
      iw4_bots=1
    fi ;;
  iw6:play) dir=${IW6_DIR:-} t=iw6 ;;
  boiii:play) dir=${BOIII_DIR:-} t=t7 GAME_ARGS=${GAME_ARGS---launch} ;;
  boiii:launcher) dir=${BOIII_DIR:-} t=t7 ;;
  # (the offline Black Ops II campaign was removed in 1.2.1: its setup took
  # Steam's DRM off t6sp.exe; Steam's campaign plays from the Steam Library)
  bo2c:play) die "the offline Black Ops II campaign was removed in Siliconium 1.2.1: play its campaign from the Steam Library" ;;
  bo2s:play) dir=$(bash "$kit/bo2-steam.sh" gamedir) t=t6s
    [ -f "$dir/t6sp.exe" ] || die "Black Ops II is not downloaded in Steam yet: press Download (or install it in Steam), then Play Campaign" ;;
  steam:*)   # the Steam Library: Steam's own files, started by Steam
    . "$kit/tools/steam-games.sh"
    s_id=${mode%-*} s_part=${mode#*-}
    steam_title "$s_id" "$s_part" || die "unknown Steam Library game: $mode"
    # STEAM_APPLAUNCH=1 (settings.conf, for testing): let Steam start parts
    # through Steam, as its Play button does (only for parts with their own app)
    [ "${STEAM_APPLAUNCH:-}" = 1 ] && s_own=1
    dir=$(bash "$kit/steam.sh" gamedir "$s_app") t=steam s_client=
    steam_original_dir=$dir
    [ -n "$dir" ] && [ -f "$dir/$s_exe" ] ||
      die "$s_name is not downloaded in Steam yet: press Download in the Steam Library, then Play"
    # A saved shortcut may run while Steam is still staging or updating BO3.
    if [ "$s_id" = bo3 ] && { [ "${STEAM_MOD_BO3:-}" = t7patch ] || [ "${STEAM_MOD_BO3:-}" = cleanops ]; }; then
      bo3_mod_label="T7 Patch"; [ "${STEAM_MOD_BO3:-}" = cleanops ] && bo3_mod_label="Clean Ops"
      [ "$(bash "$kit/steam.sh" state "$s_app")" = installed ] ||
        die "Wait for Steam to finish installing Black Ops III before starting $bo3_mod_label."
    fi
    # Infinite Warfare with IW7-Mod chosen in its Fixes menu (STEAM_MOD_IW=iw7mod):
    # this Steam download through IW7-Mod, exactly as the IW7-Mod tab plays it
    # (its own copy; None: Steam's game as it is)
    if [ "$s_id" = iw ] && [ "${STEAM_MOD_IW:-}" = iw7mod ]; then
      . "$kit/tools/iw7mod.sh"
      sil_iw7mod_use "$dir" || die "$i7_error"
      . "$kit/tools/cblauncher.sh"
      dir=$i7_dir cbl_game_key=iw cbl_play_mode=
    fi ;;
  # CoD4X (tools/cod4x.sh): Call of Duty 4 multiplayer with the Steam Library's
  # setup for it (steam cod4-mp) from CoD4X's own folder (a copy of Steam's
  # download, or the folder the player chose), started without Steam
  cod4x:play|cod4x:bots)
    . "$kit/tools/steam-games.sh"
    s_id=cod4 s_part=mp
    steam_title cod4 mp || die "unknown Steam Library game: cod4-mp"
    s_own=0 s_client=cod4x s_name=CoD4X
    . "$kit/tools/cod4x.sh"
    sil_cod4x_prepare "${COD4X_DIR:-${OWN_COD4_DIR:-}}" || die "$c4_error"
    dir=$c4_dir t=steam cod4x_bots=0
    if [ "$mode" = bots ]; then
      bw_c4="$home/mods/botwarfare/cod4x"
      [ -f "$bw_c4/cod4x18_dedrun.exe" ] && [ -f "$bw_c4/mods/mp_bots/z_svr_bots.iwd" ] ||
        die "Bot Warfare is not installed for CoD4X yet. Install it first."
      cod4x_bots=1
      # Disable macOS Game Mode for cod4x:bots so gamepolicyd does not throttle
      # the local cod4x18_dedrun.exe server to background QoS (pri=20 -> 3-5 s
      # server hitches / "Connection Interrupted"). CoD4X on mtld3d + x87sidecar
      # easily holds 160 FPS without Game Mode.
      GAME_MODE=0
      use_wine "$plain_wine"
      mkdir -p "$dir/mods" "$dir/main" || die "Could not prepare Bot Warfare folders in $dir"
      cmp -s "$bw_c4/cod4x18_dedrun.exe" "$dir/cod4x18_dedrun.exe" || cp -f "$bw_c4/cod4x18_dedrun.exe" "$dir/cod4x18_dedrun.exe"
      if [ ! -f "$dir/mods/mp_bots/z_svr_bots.iwd" ] || ! cmp -s "$bw_c4/mods/mp_bots/z_svr_bots.iwd" "$dir/mods/mp_bots/z_svr_bots.iwd"; then
        rm -rf "$dir/mods/mp_bots"
        cp -Rp "$bw_c4/mods/mp_bots" "$dir/mods/mp_bots"
      fi
      [ -f "$bw_c4/main/localbotserver.cfg" ] &&
        { cmp -s "$bw_c4/main/localbotserver.cfg" "$dir/main/localbotserver.cfg" || cp -f "$bw_c4/main/localbotserver.cfg" "$dir/main/localbotserver.cfg"; }
      if [ -f "$home/mods/cod4x/cod4x_patchv2.ff" ] && [ ! -f "$dir/usermaps/cod4x_patchv2/cod4x_patchv2.ff" ]; then
        mkdir -p "$dir/usermaps/cod4x_patchv2" && cp -f "$home/mods/cod4x/cod4x_patchv2.ff" "$dir/usermaps/cod4x_patchv2/cod4x_patchv2.ff"
      fi
    fi ;;
  # IW7-Mod (tools/iw7mod.sh): Infinite Warfare with the Steam Library's setup
  # for it (steam iw-sp: AW's DXMT fixes, 1x display mode, resolution and
  # refresh rate in its profile) from the folder the player chose, or from its
  # own APFS copy of Steam's download (Steam's files are never changed),
  # started without Steam. The game runs inside iw7-mod.exe: every
  # per-executable setting follows that name. Its own switches (IW7MOD_*, the
  # IW7-Mod tab's patches) stand in for the Steam Library's IW7_* and the shared
  # DISPLAY_MODE
  iw7mod:play)
    . "$kit/tools/steam-games.sh"
    . "$kit/tools/iw7mod.sh"
    sil_iw7mod_use "${IW7MOD_DIR:-}" || die "$i7_error"
    . "$kit/tools/cblauncher.sh"
    dir=$i7_dir t=steam cbl_game_key=iw cbl_play_mode= ;;
  iw7mod:launcher)
    . "$kit/tools/cblauncher.sh"
    sync_own_engine_module_from_allowlist ntdll.so ||
      printf '%s\n' 'Warning: could not install the ntdll update.' >&2
    iw7_qos_dyld=$(sil_classic_qos_dyld)
    SIL_CLASSIC_QOS_DYLD="$iw7_qos_dyld" sil_cbl_open iw "${IW7MOD_DIR:-}" || die "$cbl_error"
    exit 0 ;;
  iw7mod:launcher-update)
    . "$kit/tools/cblauncher.sh"
    sil_cbl_fetch 1 || die "$cbl_error"
    exit 0 ;;
  iw7mod:launcher-stop)
    . "$kit/tools/cblauncher.sh"
    sil_cbl_stop
    exit 0 ;;
  # IW6X (tools/iw6x.sh): Call of Duty: Ghosts through CB Launcher from a
  # standalone Ghosts folder (never Steam Library), sharing prefix-steam's CB
  # Launcher account/pipe with all Ghosts patches adapted via IW6X_* switches.
  iw6x:play|iw6x:sp|iw6x:mp)
    . "$kit/tools/steam-games.sh"
    . "$kit/tools/iw6x.sh"
    sil_iw6x_use "${IW6X_DIR:-}" || die "$iw6x_error"
    . "$kit/tools/cblauncher.sh"
    dir=$iw6x_dir t=steam cbl_game_key=ghosts cbl_play_mode=
    [ "$mode" != play ] && cbl_play_mode=$mode ;;
  iw6x:launcher)
    . "$kit/tools/cblauncher.sh"
    sync_own_engine_module_from_allowlist ntdll.so ||
      printf '%s\n' 'Warning: could not install the ntdll update.' >&2
    iw6x_qos_dyld=$(sil_classic_qos_dyld)
    SIL_CLASSIC_QOS_DYLD="$iw6x_qos_dyld" sil_cbl_open ghosts "${IW6X_DIR:-}" || die "$cbl_error"
    exit 0 ;;
  iw6x:launcher-update)
    . "$kit/tools/cblauncher.sh"
    sil_cbl_fetch 1 || die "$cbl_error"
    exit 0 ;;
  iw6x:launcher-stop)
    . "$kit/tools/cblauncher.sh"
    sil_cbl_stop
    exit 0 ;;
  # S1X Client (tools/s1x.sh): Call of Duty: Advanced Warfare through CB
  # Launcher from a standalone AW folder (never Steam Library), sharing
  # prefix-steam's CB Launcher account/pipe with all AW patches adapted via
  # S1X_* switches.
  s1x:play|s1x:sp|s1x:mp|s1x:zm|s1x:sv)
    . "$kit/tools/steam-games.sh"
    . "$kit/tools/s1x.sh"
    sil_s1x_use "${S1X_DIR:-}" || die "$s1x_error"
    . "$kit/tools/cblauncher.sh"
    dir=$s1x_dir t=steam cbl_game_key=aw cbl_play_mode=
    [ "$mode" != play ] && cbl_play_mode=$mode ;;
  s1x:launcher)
    . "$kit/tools/cblauncher.sh"
    sync_own_engine_module_from_allowlist ntdll.so ||
      printf '%s\n' 'Warning: could not install the ntdll update.' >&2
    s1x_qos_dyld=$(sil_classic_qos_dyld)
    SIL_CLASSIC_QOS_DYLD="$s1x_qos_dyld" sil_cbl_open aw "${S1X_DIR:-}" || die "$cbl_error"
    exit 0 ;;
  s1x:launcher-update)
    . "$kit/tools/cblauncher.sh"
    sil_cbl_fetch 1 || die "$cbl_error"
    exit 0 ;;
  s1x:launcher-stop)
    . "$kit/tools/cblauncher.sh"
    sil_cbl_stop
    exit 0 ;;
  # Horizon MW (tools/horizonmw.sh): Call of Duty 4: Modern Warfare Remastered
  # Multiplayer (hmw-mod.exe -multiplayer -nosteam) and official HMW Launcher 2.x
  # (Avalonia/.NET 8, with DOTNET_EnableWriteXorExecute=0 and full h1 DXMT /
  # display setup so clicking Play inside HMW Launcher also gets every patch).
  horizonmw:play)
    . "$kit/tools/steam-games.sh"
    . "$kit/tools/horizonmw.sh"
    sil_hmw_use "${HMW_DIR:-}" || die "$hmw_error"
    dir=$hmw_dir t=steam ;;
  horizonmw:launcher|horizonmw:update)
    . "$kit/tools/steam-games.sh"
    . "$kit/tools/horizonmw.sh"
    hmw_force=0; [ "$mode" = update ] && hmw_force=1
    sil_hmw_use_launcher "${HMW_DIR:-}" "$hmw_force" || die "$hmw_error"
    dir=$hmw_dir t=steam hmw_open_launcher=1 ;;
  # Offline -> "Your Own Game Files" (disc / retail / offline Windows folders
  # chosen by the player, started directly without Steam with the same
  # Siliconium patches as Plutonium and the Steam Library). Auto-detects 32-bit
  # vs 64-bit PE binaries for retail MW2/MW3 so 32-bit copies automatically use
  # mtld3d (D3D9 -> Metal) + Smart HiDPI + x87sidecar, while 64-bit MW2 & MW3
  # also use mtld3d + Smart HiDPI by default (without 32-bit x87sidecar).
  own:*)
    . "$kit/tools/steam-games.sh"
    s_id=${mode%-*} s_part=${mode#*-}
    case "$s_id:$s_part" in
      cod1:sp|cod1:mp)         dir=${OWN_COD1_DIR:-} ;;
      uo:sp|uo:mp)             dir=${OWN_UO_DIR:-} ;;
      cod2:sp|cod2:mp)         dir=${OWN_COD2_DIR:-} ;;
      cod4:sp|cod4:mp)         dir=${OWN_COD4_DIR:-} ;;
      waw:sp)                  dir=${OWN_WAW_DIR:-} ;;
      mw2:sp|mw2:mp)           dir=${OWN_MW2_DIR:-} ;;
      mw3:sp|mw3:mp)           dir=${OWN_MW3_DIR:-} ;;
      bo2:sp|bo2:mp|bo2:zm)    dir=${OWN_BO2_DIR:-} ;;
      ghosts:sp)               dir=${OWN_GHOSTS_DIR:-${IW6_DIR:-}} ;;
      aw:sp|aw:mp)             dir=${OWN_AW_DIR:-} ;;
      mwr:sp)                  dir=${OWN_MWR_DIR:-} ;;
      wwii:sp|wwii:mp|wwii:zm) dir=${OWN_WWII_DIR:-} ;;
      mw2r:sp)                 dir=${OWN_MW2R_DIR:-} ;;
      *) die "unknown offline game: $mode" ;;
    esac
    steam_title "$s_id" "$s_part" || die "unknown offline game: $mode"
    [ -n "$dir" ] && [ -d "$dir" ] ||
      die "Choose your $s_name folder in Your Own Game Files first"
    # Canonicalize symlinked folders once before mod staging, sil_winpath, and
    # launch so steam_mod_prepare/remove and Wine's drive mapping share one path.
    dir_phys=$(cd -P -- "$dir" 2>/dev/null && pwd -P) && [ -n "$dir_phys" ] && dir=$dir_phys
    if [ "$s_id:$s_part" = mw2r:sp ]; then
      . "$kit/tools/h2mod.sh"
      sil_h2mod_prepare "$dir" || die "$h2_error"
      dir=$h2_dir s_exe=h2-mod.exe
    else
      if [ ! -f "$dir/$s_exe" ]; then
        own_match=$(find "$dir" -maxdepth 1 -iname "$s_exe" -print -quit 2>/dev/null || true)
        if [ -z "$own_match" ] && [ "$s_id:$s_part" = cod2:sp ]; then
          own_match=$(find "$dir" -maxdepth 1 -iname "CoD2SP.exe" -print -quit 2>/dev/null || true)
        fi
        [ -n "$own_match" ] && s_exe=${own_match##*/}
      fi
      [ -f "$dir/$s_exe" ] ||
        die "$s_exe was not found in the chosen $s_name folder"
    fi
    s_own=0 s_client=own t=steam ;;
  # The Battle.net section (battlenet.sh, tools/battlenet-games.sh): Battle.net's
  # own files, started by Battle.net (bnet_play, below)
  battlenet:*)
    . "$kit/tools/battlenet-games.sh"
    bnet_title "$mode" || die "unknown Battle.net game: $mode"
    dir=$(bnet_gamedir "$b_id") t=bnet
    [ -n "$dir" ] || die "$b_name is not installed in Battle.net yet: press Install in the Battle.net section, then Play" ;;
  *) die "usage: launch.sh waw|bo1|bo2|iw5 online|zombies|campaign|mp [name], launch.sh iw4 play|launcher|bots, launch.sh iw6 play, launch.sh boiii play|launcher, launch.sh steam <game>-<sp|mp|zm>, launch.sh own <cod1|uo|cod2|cod4|waw|mw2|mw3|bo2|ghosts|aw|mwr|wwii|mw2r>-<sp|mp|zm>, launch.sh cod4x play|bots, launch.sh iw6x play|launcher, launch.sh s1x play|launcher, launch.sh iw7mod play|launcher, launch.sh horizonmw play|launcher|update, launch.sh iw8mod warzone, launch.sh battlenet <game>, or launch.sh stop" ;;
esac
# Scope ntdll.so Rosetta 2 hot-pages runtime patching strictly to Plutonium on
# macOS 26+ by default (off on macOS < 26 and all non-Plutonium titles such as
# BO3, Steam BO2, BOIII/EZZ, Own Files, IW4X, CoD4X, and Battle.net unless
# explicitly overridden via SIL_ROSETTA_HOT_PAGES or X87_JIT_HOT_PAGES).
if declare -F sil_rosetta_hot_pages_resolve >/dev/null 2>&1; then
  case "${t:-}" in
    t4|t5|t6|iw5) sil_rosetta_hot_pages_resolve plutonium ;;
    *)            sil_rosetta_hot_pages_resolve other ;;
  esac
fi
# Per-game Steam Library / Offline / Battle.net overrides (STEAM_<ID>_<KEY> in
# settings.conf): lets each title toggle patches or cap FPS independently while
# inheriting global settings when unset. Standalone client tabs (horizonmw,
# cod4x, iw7mod) manage their own switches and are never clobbered by STEAM_*.
if { [ "$t" = steam ] && [ -n "${s_id:-}" ] && { [ -z "${s_client:-}" ] || [ "${s_client:-}" = own ]; }; } ||
   { [ "$t" = bnet ] && [ -n "${b_id:-}" ]; }; then
  _sid_raw=${s_id:-${b_id:-}}
  _sid=$(printf '%s' "$_sid_raw" | tr '[:lower:]' '[:upper:]')
  for _k in MAXFPS D3D9_MTLD3D X87 DISPLAY_MODE KEEP_HIDPI HIDE_ON_CMDTAB CURSOR_FIX CONTROLLER_MAP CONSOLE_AIM SKIP_INTRO STEAM_SCREEN STEAM_ASYNC STEAM_SHADER_CACHE RUMBLE_FIX DSOUND_SSE DXMT_LATENCY_FIX WINEMETAL_FIX Q3_RES WMGL_STRETCH; do
    _pk="STEAM_${_sid}_${_k}"
    if [ -n "${!_pk+x}" ]; then
      if [ "$_k" = MAXFPS ] && [ "${!_pk}" = auto ]; then unset MAXFPS
      else export "$_k=${!_pk}"; fi
    fi
  done
  [ "${s_id:-}" = ghosts ] && [ -n "${STEAM_GHOSTS_MAXFPS+x}" ] && unset IW6_MAXFPS
fi
# (a client's copy was made above: Steam's files leave it after this start)
[ -n "${sil_copy_dir:-}" ] && add_exit_hook copy_release
# The community fix the player chose for this Steam or offline game, if any
# (tools/steam-mods.sh; none: nothing here changes). CoD4X / IW7-Mod skip this.
if [ "$t" = steam ]; then
  . "$kit/tools/steam-mods.sh"
  bo3_lock=
  if [ -z "${s_client:-}" ] || [ "${s_client:-}" = own ]; then
    [ "$s_id" != waw ] || steam_waw_controller "$dir/$s_exe"
    # Campaign settings live in the original folder, even when COD1Plus
    # runs from a separate Multiplayer copy.
    if [ "$s_id" = cod1 ]; then cod1_base_dir=$dir; fi
    if [ "$s_id" = bo3 ] && [ -z "${s_client:-}" ]; then
      steam_bo3_lock || die "Black Ops III is already starting or running. Wait for it to close before pressing Play again."
      bo3_lock="${m_record%/*}/launch.lock"
      add_exit_hook '[ -n "${bo3_lock:-}" ] && rm -f "$bo3_lock"'
    fi
    steam_mod_prepare "$dir" || die "$m_error"
    if [ "$m_mod" = cleanops ] && declare -F sil_rosetta_hot_pages_resolve >/dev/null 2>&1; then
      sil_rosetta_hot_pages_resolve cleanops
    fi
    [ "$m_mod" = none ] || printf '==> Preparing %s…\n' "$s_name"
    [ -n "${m_dir:-}" ] && dir=$m_dir
    # Downgrade d3d9x64 -> d3d9 for 32-bit PE32 executables across BOTH Steam
    # Library and Own Files after steam_mod_prepare (which may switch s_exe to
    # iw4x-sp.exe / iw5-mod.exe or find a retail 32-bit binary), enabling x87
    # sidecar, mtld3d, and 32-bit DXVK parity.
    if [ "${s_api:-}" = d3d9x64 ]; then
      _d3d9_exe="$dir/$s_exe"
      if [ ! -f "$_d3d9_exe" ]; then
        _d3d9_match=$(find "$dir" -maxdepth 1 -iname "$s_exe" -print -quit 2>/dev/null || true)
        [ -n "$_d3d9_match" ] && _d3d9_exe=$_d3d9_match
      fi
      if steam_mod_is_pe32 "$_d3d9_exe" || file -b "$_d3d9_exe" 2>/dev/null | grep -qiE 'PE32 executable|Intel 80386'; then
        s_api=d3d9
      fi
    fi
    # Cover early startup/preflight errors (including BO2 preflight die) until
    # the full steam_cleanup trap takes over. steam_mod_remove is idempotent.
    if [ "$m_mod" != none ] || [ -n "${bo3_lock:-}" ]; then
      add_exit_hook 'steam_mod_remove "$dir"'
    fi
    [ -n "${sil_copy_dir:-}" ] && add_exit_hook copy_release
  fi
fi
if [ "$t" = t7 ]; then
  [ -n "$dir" ] && [ -d "$dir" ] || die "the Black Ops III (Windows) folder is not set"
  # boiii.exe (Ezz's client): downloaded here the first time, checked against
  # its published SHA-256; Ezz's launcher updates it afterwards
  if [ ! -f "$dir/boiii.exe" ]; then
    BOIII_DIR="$dir" bash "$kit/boiii.sh" download ||
      die "Could not download boiii.exe: check your internet connection and press Play again."
  fi
elif [ "$t" = t6 ] || [ "$t" = t6c ] || [ "$t" = t6s ] || [ "$t" = steam ] || [ "$t" = bnet ]; then
  :   # BO2 keeps the desktop's mode (see the t6:mp note above); Steam's and Battle.net's games were checked above
elif [ "$t" = iw5 ]; then
  [ -n "$dir" ] && [ -d "$dir/main" ] && [ -d "$dir/zone" ] ||
    die "the Modern Warfare 3 game folder is not set (or has no main/ and zone/ folders)"
  [ -f "$dir/mss32.dll" ] ||
    die "this Modern Warfare 3 is not the 32-bit version Plutonium needs (Steam's September 2026 update made it 64-bit): choose a 32-bit game folder (main/, zone/ and mss32.dll)"
  compgen -G "$dir/main/iw_*.iwd" > /dev/null ||
    die "the Modern Warfare 3 folder's main/ has no iw_00.iwd (only the localized files): the game's data is missing, copy the whole main folder of Modern Warfare 3"
elif [ "$t" = iw4 ]; then
  [ -n "$dir" ] && [ -d "$dir/main" ] && [ -d "$dir/zone" ] ||
    die "Choose the Modern Warfare 2 game folder (the one with main/ and zone/)."
  # IW4X's launcher: downloaded or updated automatically to the latest official
  # release on every launch (kit/tools/iw4x.sh). Only fall back to an existing
  # iw4x.exe when genuinely offline (iw4x_online=0).
  . "$kit/tools/iw4x.sh"
  if ! sil_iw4x_prepare "$dir"; then
    [ "${iw4x_online:-0}" = 0 ] && [ -f "$dir/iw4x.exe" ] ||
      die "Could not download the latest IW4X launcher: check your internet connection and press Play again."
  fi
elif [ "$t" = iw6 ]; then
  [ -n "$dir" ] && [ -f "$dir/iw6sp64_ship.exe" ] && [ -f "$dir/zone/prologue.ff" ] &&
    [ -f "$dir/bink2w64.dll" ] && [ -f "$dir/steam_api64.dll" ] ||
    die "Choose the Ghosts campaign folder with iw6sp64_ship.exe, zone/prologue.ff, bink2w64.dll and steam_api64.dll."
else
  [ -n "$dir" ] && [ -d "$dir/zone" ] || die "the $game game folder is not set (or has no zone folder)"
  [ "$t" != t6c ] || [ -f "$dir/t6sp.exe" ] || die "the Black Ops II campaign folder has no t6sp.exe"
fi
# Auto-upgrade bundled patched x87sidecar (PR #54/#57 fixes) on existing engines
# unless a strictly newer official release is already installed.
if [ -x "$kit/payload/x87/x87sidecar" ] && [ -f "$kit/payload/x87/VERSION" ] && [ -d "$engine/bin" ]; then
  x87_want=$(tr -d '\r\n' < "$kit/payload/x87/VERSION")
  x87_cur=$(awk -F= '/^x87sidecar=/{print $2; exit}' "$engine/siliconium.version" 2>/dev/null || true)
  [ -n "$x87_cur" ] || x87_cur=$(tr -d '\r\n' < "$engine/x87sidecar.version" 2>/dev/null || true)
  if [ "$x87_cur" != "$x87_want" ] && { [ "$x87_cur" = "v1.9.1" ] || [ -z "$x87_cur" ]; } &&
     "$kit/payload/x87/x87sidecar" --probe >/dev/null 2>&1; then
    if cp -pf "$kit/payload/x87/x87sidecar" "$engine/bin/x87sidecar.new" &&
       mv -f "$engine/bin/x87sidecar.new" "$engine/bin/x87sidecar"; then
      printf '%s\n' "$x87_want" > "$engine/x87sidecar.version" 2>/dev/null || true
      if [ -f "$engine/siliconium.version" ]; then
        if grep -q '^x87sidecar=' "$engine/siliconium.version" 2>/dev/null; then
          sed -i '' -E "s|^x87sidecar=.*|x87sidecar=$x87_want|" "$engine/siliconium.version" 2>/dev/null || true
        else
          printf 'x87sidecar=%s\n' "$x87_want" >> "$engine/siliconium.version" 2>/dev/null || true
        fi
      fi
    else
      rm -f "$engine/bin/x87sidecar.new"
    fi
  fi
fi
# Reuse a pre-warmed wineserver (started silently when Siliconium opened) when
# launching Plutonium/IW4X play modes and no engine module updates are pending (~4 s faster).
prewarm_active=0
need_stop=1
# The first server reset used to close CB Launcher before Play could hand
# the request to it. Keep the same account and Wine session throughout.
case "${s_client:-}" in iw7mod|iw6x|s1x) need_stop=0 ;; esac
if [ -f "$home/cache/.sil-prewarmed" ] && [ "$mode" != online ] &&
   case "$t" in t4|t5|t6|iw5|iw4) true ;; *) false ;; esac; then
  if pgrep -f "$engine/bin/wineserver" >/dev/null 2>&1 &&
     ! pgrep -if 't4mp\.exe|t4sp\.exe|t5mp\.exe|t5sp\.exe|t6mp\.exe|t6zm\.exe|t6sp\.exe|iw5mp\.exe|iw5sp\.exe|iw4x(-launcher)?\.exe|plutonium-launcher-win32\.exe|plutonium-bootstrapper-win32\.exe' >/dev/null 2>&1; then
    mods_match=1
    for m in ntdll.so winebus.so winecoreaudio.so winemac.so; do
      [ ! -f "$kit/payload/x86_64-unix/$m" ] || cmp -s "$engine/lib/wine/x86_64-unix/$m" "$kit/payload/x86_64-unix/$m" || { mods_match=0; break; }
    done
    if [ "$mods_match" = 1 ]; then
      for rel in x86_64-unix/winemetal.so x86_64-windows/winemetal.dll x86_64-windows/d3d11.dll i386-windows/winemetal.dll i386-windows/d3d11.dll; do
        if [ "${WINEMETAL_FIX:-1}" = 0 ] || [ "${DXMT_LATENCY_FIX:-1}" = 0 ]; then
          [ ! -f "$engine/lib/wine/$rel.sil-original" ] || cmp -s "$engine/lib/wine/$rel" "$engine/lib/wine/$rel.sil-original" || { mods_match=0; break; }
        else
          [ ! -f "$kit/payload/dxmt/$rel" ] || cmp -s "$engine/lib/wine/$rel" "$kit/payload/dxmt/$rel" || { mods_match=0; break; }
        fi
      done
    fi
    if [ "$mods_match" = 1 ] && [ -f "$engine/lib/wine/i386-windows/dsound.dll" ]; then
      if [ "${DSOUND_SSE:-1}" = 0 ]; then
        [ ! -f "$engine/lib/wine/i386-windows/dsound.dll.sil-original" ] || cmp -s "$engine/lib/wine/i386-windows/dsound.dll" "$engine/lib/wine/i386-windows/dsound.dll.sil-original" || mods_match=0
      elif [ -f "$kit/payload/i386-windows/dsound.dll" ]; then
        cmp -s "$engine/lib/wine/i386-windows/dsound.dll" "$kit/payload/i386-windows/dsound.dll" || mods_match=0
      fi
    fi
    if [ "$mods_match" = 1 ]; then
      if on RUMBLE_FIX; then _px=sil; else _px=cx; fi
      [ ! -f "$engine/lib/wine/i386-windows/xinput1_3.$_px.dll" ] || cmp -s "$engine/lib/wine/i386-windows/xinput1_3.$_px.dll" "$engine/lib/wine/i386-windows/xinput1_3.dll" || mods_match=0
      [ ! -f "$engine/lib/wine/x86_64-windows/winebus.$_px.sys" ] || cmp -s "$engine/lib/wine/x86_64-windows/winebus.$_px.sys" "$engine/lib/wine/x86_64-windows/winebus.sys" || mods_match=0
    fi
    [ ! -f "$kit/payload/lib64/libMoltenVK.dylib" ] || [ ! -f "$engine/lib64/libMoltenVK.real.dylib" ] ||
      cmp -s "$engine/lib64/libMoltenVK.dylib" "$kit/payload/lib64/libMoltenVK.dylib" || mods_match=0
    if [ "${SDL_STICKS:-${SWITCH_STICKS:-1}}" = 0 ] ||
       { { [ "$t" = t5 ] || { [ "$t" = steam ] && [ "${s_id:-}" = bo1 ]; }; } && [ "${BO1_SWITCH_STICKS:-1}" = 0 ]; }; then
      mods_match=0
    fi
    if [ "$mods_match" = 1 ]; then
      need_stop=0
      prewarm_active=1
    fi
  fi
fi
rm -f "$home/cache/.sil-prewarmed"
[ "$need_stop" = 1 ] && stop_all
# A device helper can spin for hours in a different Wine prefix. Report
# contention once, without terminating another app or polling during play.
if [ "$t" = t6 ] || [ "$t" = t6s ] || { [ "$t" = steam ] && [ "${s_kind:-}" = t6 ]; }; then
  LC_ALL=C ps -U "$(id -u)" -o %cpu=,time=,ucomm=,args= 2>/dev/null |
    LC_ALL=C awk -f "$kit/tools/bo2-wine-load.awk" >&2 || true
fi
# Clients' copies nobody is using (an earlier start that never got to clean
# up): Steam's files leave them (tools/steam-copy.sh; this start's own copy is
# in use and stays), in the background
( /bin/bash "$kit/tools/steam-copy.sh" tidy > /dev/null 2>&1 & )
# The Direct3D 9 games run on MoltenVK: make sure the engine has the build for
# this macOS (1.4.0 left Black Ops unable to start on macOS 15).
case "$t" in
  t4|t5|iw4|iw5|steam)
    . "$kit/tools/moltenvk.sh"
    sil_moltenvk_ensure "$engine" "$home/downloads" ||
      printf '%s\n' 'Warning: could not update MoltenVK; the game may not start (check your internet connection).' >&2 ;;
esac
# Wine keeps per-loader copies in $TMPDIR/winetemp-*, with ntdll.so linked by
# its absolute path. When the engine moves (the data folder was renamed, or a
# reinstall elsewhere) that link points nowhere and Wine cannot start ("could
# not load ntdll.so"). Wine is stopped here: drop folders with a broken link,
# Wine makes them again.
for wt in "$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || echo "${TMPDIR:-/tmp}")"/winetemp-*; do
  [ -L "$wt/ntdll.so" ] && [ ! -e "$wt/ntdll.so" ] && rm -rf -- "$wt"
done
# One-time-settings markers and backups of the previous name (once): every
# prefix, Plutonium's profiles, the engine and every game folder
if [ ! -f "$home/.sil-migrated" ]; then
  sil_migrate_markers 1 "$home"/prefix*
  sil_migrate_markers 3 "$home"/prefix*/drive_c/windows
  sil_migrate_markers 6 "$home"/prefix/drive_c/users/crossover/AppData/Local/Plutonium/storage
  sil_migrate_markers 2 "$engine/lib/wine"
  sil_migrate_markers 3 ${WAW_DIR:+"$WAW_DIR"} ${BO1_DIR:+"$BO1_DIR"} ${BO2_DIR:+"$BO2_DIR"} \
    ${IW4_DIR:+"$IW4_DIR"} ${IW5_DIR:+"$IW5_DIR"} ${IW6_DIR:+"$IW6_DIR"} ${BOIII_DIR:+"$BOIII_DIR"} \
    ${BO2C_DIR:+"$BO2C_DIR"}
  : > "$home/.sil-migrated"
fi
# A game folder below a folder Windows cannot name ("CoD " with its trailing
# space) gets a drive letter in this prefix before Wine starts, so the game's
# working directory and every path handed to it are ones Windows can use.
[ -n "${dir:-}" ] && sil_winpath "$dir" > /dev/null

# Our MoltenVK wrapper (payload/lib64/libMoltenVK.dylib, tools/mvkcache.c) for
# engines installed with an earlier one (install-engine.sh signs its copy
# again, so both digests of each earlier build are listed): since 2026-11-24
# it reads its 8 saved caches in parallel (MoltenVK compiles their Metal
# libraries while reading them; one at a time, Black Ops' intro and menu
# stayed black for minutes when Metal had not kept them). Running games keep
# the file they loaded (a new file is moved over the old one).
install_own_moltenvk() {
  local lib="$engine/lib64/libMoltenVK.dylib" new="$kit/payload/lib64/libMoltenVK.dylib" digest staged
  [ -f "$new" ] && [ -f "$lib" ] && [ -f "$engine/lib64/libMoltenVK.real.dylib" ] || return 0
  cmp -s "$lib" "$new" && return 0
  digest=$(shasum -a 256 < "$lib") || return 1
  case " $* " in
    *" ${digest%% *} "*) ;;
    *) return 0 ;;
  esac
  staged=$(mktemp "$lib.XXXXXX") || return 1
  if ! cp -p "$new" "$staged" || ! mv -f "$staged" "$lib"; then rm -f "$staged"; return 1; fi
}
install_own_moltenvk \
  a7524c6e8691c4b54d9450d7441c89f12614ada76731b9d311c32d3902ba334d \
  c9f3818ae802cc2ea20c37260edfba0190dd9632ad3df23c63c07b085ffdd343 \
  c1ac59e3290653e9a8c2e22c98682b2ec5c6904478f3c9131d8ca0f7906df733 \
  af8dd8ec76e9e45f1aaff10ae0179495d3b74b3fa10f8fe1224f5edf57cc174b \
  70afe20d589926bfa0cb25ddb9d48908e4669a320168fc1e0281231002d8b53a ||
  printf '%s\n' 'Warning: could not install the shader cache update (MoltenVK).' >&2
# ntdll.so with the renamed SIL_ variables (the 0.9.x builds read the old ones),
# 64-bit PE32+ x87sidecar exclusion (keeps x87sidecar strictly i386-only), and
# opt-in BO_QOS (restoring v1.6.0 scheduling for v1.6.1..v1.6.5 engines)
install_own_engine_module ntdll.so \
  d3cbebc31c425a6edeb275f1fa1dc43af6db66af452febafb799e42a534bad6f \
  ecd38a1b1eb54e8626b02916dc0c8ad670f9c73d01b2c349d251469297e0d720 \
  d72f4350b1a9533fa772482e6734da57b4b5f611711d57994756a71fa0778715 \
  7d48fea8725d61f3fad9068e5693ee69f61680c961eafe6acf80b60501516531 \
  8062ae779b0fa10f5913d0cff992ef69bd16243ae1f1c6789bc562147d713ca8 \
  2068ba701d0c64ec4a9a4304103380582487beaa8f6df4f98bee997c75623dfc \
  cf6619544a4201c18b4b337f6cbc15dc6a3a2cf489ab4d3aedbadcc167d64ae4 \
  1de9e9e85c2733340b94d3414e1272b939e6e16b1ccb2a8820c1529604f976d6 ||
  printf '%s\n' 'Warning: could not install the ntdll update.' >&2
export SIL_BATCH_SDL_STICKS=0
unset SIL_BO1_BATCH_SWITCH_STICKS
if [ "${SDL_STICKS:-${SWITCH_STICKS:-1}}" != 0 ] && { { [ "$t" != t5 ] && { [ "$t" != steam ] || [ "${s_id:-}" != bo1 ]; }; } || [ "${BO1_SWITCH_STICKS:-1}" != 0 ]; }; then
  # Wine can fall behind when a 1 kHz receiver generates one SDL event per
  # changed axis. Batch closely spaced stick events for SDL gamepads.
  export SIL_BATCH_SDL_STICKS=1
  install_own_engine_module winebus.so \
    b6790857a870c4fb717b048f9524e9754548c21ccd89a30c1b04a8c4d68b64da \
    3c859730eaf6256ce2fac5fae0641d9db00bbf70ff591661b62fca7e26a82bca \
    dcebc1e398e2a2ea96d8a481391aca5c7329f2b9de613032ea46c7cc3f7d0d71 \
    84af9eed34201aedb4a7fb76a890c87031696ac35f28e6bff29a5b0d9342763f \
    1e8e5e30b24ff999a97d97cd5733f59c694dc1e01d1f66bbd7c5aa6e3d1b60a0 \
    2491ada4fb6774e48089e027725bf89bf0230a454ac71e58149bd23ff035dc5c ||
    printf '%s\n' 'Warning: could not install the SDL controller update.' >&2
fi
declare -F configure_ds4_env >/dev/null 2>&1 && configure_ds4_env
# CoreAudio render period matching the output device's HAL block (prevents
# crackling/fluttering on 44.1 kHz / Bluetooth / 512-frame devices for every game).
install_own_engine_module winecoreaudio.so \
  570a756b9f72d4e26769431ea419719cebfbd14c9f1c52ddcd8abd2b61510883 \
  fb6c9d52aefb1180e4c716c52f873929f91e6e0290a6955f23fe69cf7ab85c8d \
  ac720fac925251b1d22065cca7c7f7c73e16d4610edc4ec6c393e3d16f7f4744 \
  e718898df611dc623e33eb1858994a4647506e3a97db881273e942a1593411f9 \
  01261c3e94eb9e0de78aaeca4b1704e7f31e4887a9201c550fcb523f3ce1f2e0 ||
  printf '%s\n' 'Warning: could not install the audio driver update.' >&2
install_own_winemetal ||
  printf '%s\n' 'Warning: could not install the unified DXMT translator update.' >&2
# 32-bit DirectSound FIR resampler with SSE2 + SIMD (patches/wine-dsound-sse2-mixer.patch):
# ~7x faster audio mixing on Rosetta (-86% CPU, 0 dropouts even without x87sidecar).
# DSOUND_SSE=0 restores CrossOver's stock i386 dsound.dll (.sil-original).
install_own_dsound() {
  local dll="$engine/lib/wine/i386-windows/dsound.dll"
  local patched="$kit/payload/i386-windows/dsound.dll" digest staged
  [ -f "$patched" ] && [ -f "$dll" ] || return 0
  if [ "${DSOUND_SSE:-1}" = 0 ]; then
    if [ -f "$dll.sil-original" ] && ! cmp -s "$dll" "$dll.sil-original"; then
      staged=$(mktemp "$dll.XXXXXX") || return 1
      cp -p "$dll.sil-original" "$staged" && mv -f "$staged" "$dll" || { rm -f "$staged"; return 1; }
    fi
    return 0
  fi
  cmp -s "$dll" "$patched" && return 0
  digest=$(shasum -a 256 < "$dll") || return 1
  case " $* " in
    *" ${digest%% *} "*) ;;
    *) return 0 ;;
  esac
  staged=$(mktemp "$dll.XXXXXX") || return 1
  if ! cp -p "$patched" "$staged" ||
     { [ ! -e "$dll.sil-original" ] && ! ln "$dll" "$dll.sil-original"; } ||
     ! mv -f "$staged" "$dll"; then
    rm -f "$staged"
    return 1
  fi
}
install_own_dsound \
  c3bd733e6956709dfe8f6ebefd014a42ae862391e7292016de814dd9165258da ||
  printf '%s\n' 'Warning: could not install the SSE2 DirectSound update.' >&2
# The cursor fix (see SIL_BO2_TRANSPARENT_CURSOR below): Black Ops II always;
# on macOS 26 and later every game, since there the stall it fixes (a fast
# mouse dropping the frame rate) is the system's, not BO2's. CURSOR_FIX=0
# keeps it to Black Ops II.
macos_major=$(sw_vers -productVersion 2>/dev/null); macos_major=${macos_major%%.*}
cursor_fix=0
case "$t" in
  t6|t6c|t6s) cursor_fix=1 ;;
  iw6) cursor_fix=1 ;;   # Ghosts turns it on itself; it needs the module too
  # the Battle.net and BOIII sections' games: as the Steam Library's (CURSOR_FIX=0: off)
  bnet|t7) [ "${CURSOR_FIX:-1}" != 0 ] && cursor_fix=1 ;;
  steam)
    # every game of the Steam Library: they draw their own pointer, and Wine's
    # re-centred Mac cursor showed in the middle of the screen whenever the
    # mouse stopped (MW2); CURSOR_FIX=0 keeps it to BO2, Ghosts and AW
    case "$s_id" in
      bo2|ghosts|aw) cursor_fix=1 ;;
      *) [ "${CURSOR_FIX:-1}" != 0 ] && cursor_fix=1 ;;
    esac ;;
  *) [ "${macos_major:-0}" -ge 26 ] 2>/dev/null && [ "${CURSOR_FIX:-1}" != 0 ] && cursor_fix=1 ;;
esac
# CB Launcher's Chromium sign-in UI and HMW Launcher's Avalonia UI run in
# prefix-steam: keep the macOS pointer visible so opening either launcher
# never writes __CX_UNIX_SIL_BO2_TRANSPARENT_CURSOR=1 into user.reg.
case "${s_client:-}" in iw7mod|iw6x|s1x) cursor_fix=0 ;; esac
[ "${hmw_open_launcher:-0}" = 1 ] && cursor_fix=0
# Our winemac.so carries the mouse-look input fix (ADS+shoot jumping & 1000 Hz
# coalescing), cursor fix, and Cmd-Tab hide for every game; optional changes
# stay off unless their variables are set.
# Accept the original and earlier modules so existing engines can update.
install_own_engine_module winemac.so \
  9e1546c897a168aec2387f771a058a9afae0eea0c392a98339137e6fc464bf9f \
  db3332fdf57b72dda60dfdaf59ef978fdd55a7a7e0596455195b7edbdd4e350a \
  c44cf8ab1819267438299b0ce2573ffa015ca77260fbbb63e26823b26d3a639c \
  6afccb6313e968b4ba6d8ba9346f1d33f36be14b32967eb9af4079376fdea1c2 \
  60213e14b7d1c501219605d9d523b9f1888ca946565d9dc0c4069db1ccd038cb \
  9b5bb6fc39ff94d1020576e3155f79a6afc81dcc91b4b3b70c60e6841553b4a0 \
  5624f8cc1a09006bbb3f6c57938ef76ac48e566d820ca1e0f39d216da85d5a69 \
  f3a79c3d8d1f09588e78726263bab22f6acd045849de2a479bfae25150b04045 \
  6be7a63ece9504e8f4a7d8e8f4b2409f5bb683ea281cdd39509eef105eff380e \
  2509d6c5a391e5da36a1c97a9cc61bfbffa5b2275f36e197bc4c777ca1e27dd0 \
  5412976bc72c5b4843eed6fac2048910befbebef21abf50ebf5627a44386547a \
  0724dd99b4ad120402a956b9b1836647ccc9431201916c77938ac69f9e55ac95 \
  eb5eb337107f33cf3fe728e2abd6b3ee6b84bc000768ff0f9d790e045b00108e \
  2af530d00139527d319ddf3821c1c849029842b2b02c9490453eab610066debd \
  4e621b5de62d1f4e9f26d3c6219693298ec4edb23f3a693ab793232bb2106137 \
  96033465f2e08f71281d46e7a97b44545a05b182290e3992c47945c17b8a09b7 \
  c730b0cefc86a1654bea4c42a18a537a18dbf134b904d4536c2cdab5078e427e \
  23f4edc1dd8364a7a20c63a51a3c361a9404ab8d846ef6536bfb073057200ae9 \
  a366206465593aa556e7545e06318385afd1f97d35085e877f599bb5a6a40cfa \
  3bd209cc5f59c7e797a743993097a42f0007e4830f8dfdc6f942fcddcef4dc87 \
  35ecf0321046b4113d0451cd33936a6b8f0a979a13c351c2156a4797483438a2 \
  2e976572e0a8ca15ac7a6df317d5a749c956c19d9cd44a9627f9c21e2028e4ed \
  83509a4ac62cdaf219323e2349f0cd8ee4421c7018d0b98c0d1e00425bc94b30 \
  22b7ca4e6bab572c54bac7172944d2cf4dd196482cea16333a9b78a4282da1d8 \
  df03e116ae509ba5a89dddba7b685adc45b99863f8642f85a66b93edb5f3c4b3 \
  b5d7d9df4d61caf1c1c1f04b22a26b765c6fb4b5ba529f813bb4a1caa087960d \
  08e935394e5fa2007ae9be5f44d9c5adeb4ea0a57298f2684cfa33f7bda689dd \
  a966a2aa05ce3560242febe51dab9ca931d5e1f0cb11228ea18231fbdb693bc5 \
  24312ae4de1846aa71d7d6f0df0ecd02d3f4d1c48bd6bae6e2dfc081f14e93ac \
  61605201fb844ee08a49201a5576acbada102db678eac8fefbf77b8e6a93932f \
  21c6edac00000713fd43dbe09f50e3c47efdc3e4c6ff87b456351ae44ee452b6 ||
  printf '%s\n' 'Warning: could not install the Mac window driver update (mouse, cursor, Cmd-Tab).' >&2
# (exported here for the games started from this script, Ghosts included; the
# prefix's copy for programs that a launcher starts is set further down)
unset SIL_HIDE_ON_DEACTIVATE SIL_DISPLAYMODE_RECORD
if [ "${HIDE_ON_CMDTAB:-1}" != 0 ]; then
  export SIL_HIDE_ON_DEACTIVATE=1
  [ "${CMDTAB_DESKTOP_MODE:-0}" = 1 ] && export SIL_DISPLAYMODE_RECORD="$home/cache/displaymode-desktop"
fi

configure_ds4_xinput "$WINEPREFIX" "$wine" || printf '%s\n' 'Warning: could not set up PlayStation controller XInput mapping.' >&2
if [ "${prewarm_active:-0}" = 1 ] && ! prefix_wineserver_alive "$WINEPREFIX"; then
  prewarm_active=0
  reg_disk_synced=1
fi

# Fullscreen (1) or fullscreen window (2): a 1x display mode of the game's
# resolution while it runs, so a HiDPI-scaled desktop does not make macOS
# scale every frame (WindowServer at 100%, dropped frames, heavy-feeling aim).
# - Before any Wine process: Wine records the desktop's mode when it starts
#   and, for a fullscreen game at that size, switches back to it (the scaled
#   one) if it recorded the scaled mode.
# - Until the game ends, not this script: in online mode this process becomes
#   Plutonium's launcher, which closes as soon as it has started the game.
held_1x=
held_1x_res=
display_1x_unavailable=0
# Read the effective (last) value of `seta <key> "<val>"` (or `set`) from a
# Quake3 / IW / Treyarch .cfg file, stripping trailing CR and quotes.
cfg_get_cvar() {   # <file> <key>
  local f=$1 key=$2
  [ -f "$f" ] && [ -r "$f" ] || return 0
  LC_ALL=C awk -v want="$(printf '%s' "$key" | tr '[:upper:]' '[:lower:]')" '
    {
      sub(/\r$/, "")
      t1 = tolower($1)
      if (t1 != "seta" && t1 != "set") next
      if (tolower($2) != want) next
      if (NF < 3) { val = ""; found = 1; next }
      line = $0
      sub(/^[[:space:]]+/, "", line)
      sub(/^[^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+/, "", line)
      if (substr(line, 1, 1) == "\"") {
        line = substr(line, 2)
        q = index(line, "\"")
        if (q > 0) line = substr(line, 1, q - 1)
      } else {
        sub(/[[:space:]]*(\/\/.*)?$/, "", line)
      }
      val = line
      found = 1
    }
    END { if (found) print val }
  ' "$f"
}
# Update or append `seta <key> "<val>"` (case-insensitive, deduplicating any
# earlier/later copies so last-wins cannot be shadowed, preserving CRLF).
cfg_set_cvar() {   # <file> <key> <val> [lf|crlf]
  local f=$1 key=$2 val=$3 eol=${4:-} tmp cr=""
  [ -f "$f" ] || return 0
  [ ! -w "$f" ] && chmod u+w "$f" 2>/dev/null || true
  if [ "$eol" = crlf ] || { [ -z "$eol" ] && LC_ALL=C grep -q $'\r' "$f" 2>/dev/null; }; then
    cr=$'\r'
  fi
  tmp=$(mktemp "$f.sil.XXXXXX") || return 1
  if LC_ALL=C awk -v key="$key" -v val="$val" -v cr="$cr" '
    BEGIN { want = tolower(key) }
    {
      k2 = $2
      sub(/\r$/, "", k2)
      if ((tolower($1) == "seta" || tolower($1) == "set") && tolower(k2) == want) {
        if (!seen) { printf "seta %s \"%s\"%s\n", key, val, cr; seen = 1 }
        next
      }
      print
    }
    END {
      if (!seen) printf "seta %s \"%s\"%s\n", key, val, cr
    }
  ' "$f" > "$tmp"; then
    cmp -s "$tmp" "$f" && rm -f "$tmp" || mv -f "$tmp" "$f"
  else
    rm -f "$tmp"
    return 1
  fi
}
# True (0) when <cfg> is configured for Borderless Fullscreen on the primary
# display (r_monitor unset or 0) — never true for genuine framed windowed mode
# or secondary-monitor placement.
cfg_borderless_primary() {   # <cfg>
  [ -f "${1:-}" ] || return 1
  local dm fs nb mon
  mon=$(cfg_get_cvar "$1" r_monitor)
  [ -n "$mon" ] && [ "$mon" != 0 ] && return 1
  dm=$(cfg_get_cvar "$1" r_displayMode | tr '[:upper:]' '[:lower:]')
  [ "$dm" = "windowed (no border)" ] && return 0
  [ "$dm" = windowed ] && return 1
  fs=$(cfg_get_cvar "$1" r_fullscreen)
  nb=$(cfg_get_cvar "$1" r_noborder)
  [ "$nb" = 1 ] || [ "$fs" = 2 ]
}
# A display mode held for an earlier launch (the game closed to start another
# mode) restores the desktop's mode when it ends, which can land after this
# launch switched to 1x and undo it: end it first and let it restore.
stop_displaymode() {
  pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || return 0
  local i
  for i in $(seq 25); do pgrep -qf '/tools/displaymode [0-9]' || return 0; sleep 0.2; done
}
# Direct fullscreen: the fullscreen window mode (2) becomes fullscreen (1)
# Not for Black Ops II (t6): its display mode is the player's (fullscreen,
# fullscreen window or windowed, as chosen in its options); the game starts
# with the one in its binary hardware profile, and a different r_fullscreen
# in the .cfg only applied once the game restarted its renderer, so it
# switched modes while it ran (2026-11-24).
fullscreen_cfg() { [ "$t" = t6 ] && return 0; [ "${CAPTURE_DISPLAY:-0}" != 0 ] && [ -f "$1" ] && sed -i '' 's/^seta r_fullscreen "2"/seta r_fullscreen "1"/' "$1"; return 0; }
# bo2_hw_screen <players folder> <cfg|-> <chp>...: Black Ops II starts with the
# resolution in its binary hardware profile, not the .cfg's r_mode (that one
# only applies when the game restarts its renderer): after the Mac's
# resolution changed it opened at the previous game's resolution and switched
# the display's mode while it ran (2026-11-24). Each start, when the game is
# fullscreen (its .cfg's r_mode is the desktop's: common_cvars; "-": Steam,
# fullscreen every start), the profiles get the desktop's resolution
# (tools/bo2-hwprofile.py: only that text field changes; a profile it cannot
# read is left alone). BO2_SCREEN=0: left to the game.
bo2_hw_screen() {
  local cfg=$2 f size=${dw:+${dw}x${dh:-}}; shift 2
  on BO2_SCREEN && [[ $size =~ ^[0-9]+x[0-9]+$ ]] || return 0
  if [ "$cfg" != - ]; then
    grep -Fxq "seta r_mode \"$size\"" "$cfg" 2>/dev/null && ! grep -q '^seta r_fullscreen "0"' "$cfg" || return 0
  fi
  for f in "$@"; do
    [ -f "$f" ] && /usr/bin/python3 -I "$kit/tools/bo2-hwprofile.py" "$f" "$size" >&2
  done
  return 0
}
# A missing Siliconium marker alone does not mean this is a new player.
# Keep imported hardware settings, including non-default quality options.
bo2_seed_profile() {   # <players folder> <hardware|hardware_mp|hardware_zm>
  on BO2_HW_PROFILE && [ ! -e "$1/.sil-defaults-$2" ] &&
    [ ! -s "$1/$2.chp" ] && [ ! -L "$1/$2.chp" ] || return 0
  mkdir -p "$1" && cp "$kit/payload/bo2/hardware.chp" "$1/$2.chp" && : > "$1/.sil-defaults-$2"
}

hold_1x() { # <game cfg>
  fullscreen_cfg "$1"
  [ -f "$1" ] || return 0
  local dm fs nb
  dm=$(cfg_get_cvar "$1" r_displayMode | tr '[:upper:]' '[:lower:]')
  fs=$(cfg_get_cvar "$1" r_fullscreen)
  nb=$(cfg_get_cvar "$1" r_noborder)
  case "$dm" in
    "windowed (no border)") ;;
    windowed*) return 0 ;;
    fullscreen) ;;
    "")
      case "$fs:$nb" in
        1:*|2:*|*:1) ;;
        *) return 0 ;;
      esac ;;
    *) return 0 ;;
  esac
  local mode
  mode=$(cfg_get_cvar "$1" r_mode)
  if [[ $mode =~ ^([1-9][0-9]*)x([1-9][0-9]*)$ ]]; then
    hold_1x_size "${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"
  fi
}

# Determine early whether mtld3d (Direct3D 9 -> Metal) will render this title,
# so Smart HiDPI can keep macOS HiDPI active without switching to 1x.
macos_major=${macos_major:-$(sw_vers -productVersion 2>/dev/null)}
macos_major=${macos_major%%.*}
mtld3d_active=0
mtld3d_engine=
mtld3d_cache_file=
mtld3d_plut_bin=
wmgl_active=0
wmgl_engine=
wmgl_gamma_file=
if [ "$t" = steam ] && { [ "${s_id:-}" = cod1 ] || [ "${s_id:-}" = uo ]; } &&
   [ "${s_own:-0}" = 0 ] && [ "${macos_major:-15}" -ge 15 ] 2>/dev/null &&
   [ -f "$kit/payload/steam/cod1-wmgl/libwinemetalgl.dylib" ] &&
   [ -f "$kit/payload/steam/cod1-wmgl/winemetalgl.so" ] &&
   steam_winemetalgl; then
  # CoD 1 / UO direct OpenGL -> Metal via WineMetalGL 4.9.1 (native GPU VBOs,
  # interval-0 latest-Ready mailbox swap, LC_UUID shader cache, GPU gamma LUT,
  # 16:9 intro cinematic fix, Smart HiDPI).
  # COD1_WINEMETALGL=0 / UO_WINEMETALGL=0 falls back to GLDirect -> mtld3d.
  wmgl_active=1
fi
if [ "$wmgl_active" = 0 ] && on D3D9_MTLD3D && [ "${macos_major:-15}" -ge 15 ] 2>/dev/null &&
   [ -f "$kit/payload/mtld3d/x86_64-unix/mtld3d.so" ] &&
   [ "${s_own:-0}" = 0 ]; then
  case "$t:${s_id:-}" in
    t4:*|t5:*|iw5:*|iw4:*|steam:cod4|steam:bo1|steam:cod2)
      mtld3d_active=1 ;;
    steam:waw)
      # T4M-Enhanced (t4me) ships a native d3d9.dll proxy + DXVK dxvk.dll;
      # forcing mtld3d builtin d3d9=b would bypass T4M-Enhanced completely.
      [ "${m_mod:-none}" = t4me ] || mtld3d_active=1 ;;
    steam:cod1|steam:uo)
      # CoD 1 / UO fallback via GLDirect 5 -> D3D9 -> Metal (mtld3d): keeps
      # GLDirect's HLSL alpha-test/fog/gamma fixes, unlocks Direct presentation
      # + Smart HiDPI, and falls back to DXVK with D3D9_MTLD3D=0 (or Apple GL
      # with *_GLDIRECT=0).
      steam_gldirect && mtld3d_active=1 ;;
    steam:mw2|steam:mw3)
      # Both 64-bit Steam and 32-bit retail/offline MW2 & MW3 use IW4X/IW5's
      # patched mtld3d v0.15.5 D3D9 -> Metal path (bg shader pre-warming,
      # VBlank guard, Cmd+Tab occlusion fix, DXSO float clamp, Smart HiDPI,
      # r_preloadShaders). D3D9_MTLD3D=0 / STEAM_MW{2,3}_D3D9_MTLD3D=0 falls
      # back to DXVK64. When MW2 Enhanced DirectX 12 + MetalFX (Apple GPTK 4)
      # is active, DirectX 12 replaces Direct3D 9 completely.
      if [ "$s_id" = mw2 ] && [ "${m2e_dx12_active:-0}" = 1 ]; then
        :
      elif [ "${s_api:-}" = d3d9 ] ||
         { [ "${s_api:-}" = d3d9x64 ] && [ -f "$kit/payload/mtld3d/x86_64-windows/d3d9.dll" ] &&
           [ -f "$kit/payload/mtld3d/x86_64-windows/mtld3d.dll" ]; }; then
        mtld3d_active=1
      fi ;;
  esac
fi
# displaymode's SIL_KEEP_UNSCALED for KEEP_HIDPI (0, 1 = Smart HiDPI default, 2):
# On mtld3d (D3D9->Metal) and BO2 (lightweight DXMT), presenting a 1x drawable
# over a scaled 5K HiDPI desktop holds 160 FPS flat with zero 5K stall — return
# 3 so macOS stays razor-sharp HiDPI whenever 1x does not offer a higher Hz.
# Heavy GPU-bound D3D11 titles (BO3/Ghosts/AW/IW/WWII/BO4) and DXVK/MoltenVK
# fallback keep mode 1 (unscaled HiDPI kept; scaled 5K switched to 1x).
keep_hidpi() {
  case "${KEEP_HIDPI:-1}" in
    0) echo 0 ;;
    2) echo 2 ;;
    *)
      # World at War (Plutonium T4, Steam & standalone Campaign) has 1700-2100 draw
      # calls/frame (2x-3x CoD4/BO1): use mode 1 so unscaled HiDPI stays sharp
      # while scaled 5K displays switch to 1x Direct scanout (eliminating
      # WindowServer 5K compositing overhead) and restore cleanly on exit.
      # MW2 Enhanced DirectX 12 + MetalFX (Apple GPTK 4): switch HiDPI displays
      # to 1x so D3DMetal presents straight to Direct Scanout without WindowServer
      # 4K/5K compositing overhead, restoring HiDPI cleanly on exit.
      if [ "$t" = steam ] && [ "${s_id:-}" = mw2 ] && [ "${m2e_dx12_active:-0}" = 1 ]; then
        echo 0
      elif [ "$t" = t4 ] || { [ "$t" = steam ] && [ "${s_id:-}" = waw ]; }; then
        echo 1
      elif [ "$wmgl_active" = 1 ] || [ "$mtld3d_active" = 1 ] || [ "$t" = t6 ] || [ "$t" = t6s ] ||
           { [ "$t" = steam ] && [ "${s_kind:-}" = t6 ]; }; then
        echo 3
      else
        echo 1
      fi ;;
  esac
}
hold_1x_size() { # "<width> <height>"
  [ -z "$held_1x" ] && [ "${DISPLAY_MODE:-1}" != 0 ] && [ -n "$1" ] || return 0
  local res=$1 log="$home/logs/displaymode.log" size i launch_pid=$$ keep=0 watcher dm_logged=0 last_line
  # A HiDPI desktop that is not scaled (its pixels are the panel's own, e.g.
  # "looks like 1920x1080" on a 4K panel) stays as it is when no 1x mode of
  # its size has a higher refresh rate (displaymode SIL_KEEP_UNSCALED=1): no
  # mode switch, a sharp desktop after Cmd-Tab. Black Ops, 2026-11-23 (Kino,
  # 40 s): 159.0 FPS held at 1x, 158.9 in the HiDPI mode; owner, 2026-11-24:
  # BO1 and BO2 "excelente" in that mode at 160 Hz. A scaled desktop ("looks
  # like 2560x1440" on a 4K panel, drawn at 5K) is held at the 1x mode of its
  # size: kept, every frame cost a 5K composition (BO1 ~75 FPS, Black Ops 4
  # 52; Plutonium BO2 lost its steady 160 FPS to spikes). Either way the
  # games' refresh rate and frame cap are the rate of the mode the display
  # ends up in (hz, read after restore_display has settled).
  # KEEP_HIDPI=0: every HiDPI desktop at 1x; KEEP_HIDPI=2: scaled ones kept too.
  keep=$(keep_hidpi)
  ( while kill -0 "$launch_pid" 2>/dev/null; do sleep 2; done
    sleep 3   # the launcher may close a moment before the game window is up
    while pgrep -iqf 'plutonium-bootstrapper-win32\.exe|t6sp\.exe|t6sp-mod\.exe|iw4x(-launcher)?\.exe'; do sleep 2; done
  ) > /dev/null 2>&1 &
  watcher=$!
  held_1x_watcher=$watcher
  stop_displaymode
  log_cap "$log"
  size=$(stat -f %z "$log" 2>/dev/null || echo 0)
  # shellcheck disable=SC2086
  SIL_KEEP_UNSCALED=$keep "$kit/tools/displaymode" $res "$watcher" >> "$log" 2>&1 &
  held_1x_dm=$!
  held_1x=1
  declare -F add_exit_hook >/dev/null 2>&1 && add_exit_hook release_displaymode
  for i in $(seq 80); do   # wait (up to 8 s) while displaymode finishes its bounded switch
    if [ "$(stat -f %z "$log" 2>/dev/null || echo 0)" != "$size" ]; then
      dm_logged=1
      break
    fi
    kill -0 "$held_1x_dm" 2>/dev/null || break
    sleep 0.1
  done
  if [ "$dm_logged" = 0 ] && [ "$(stat -f %z "$log" 2>/dev/null || echo 0)" != "$size" ]; then
    dm_logged=1
  fi
  if [ "$dm_logged" = 1 ]; then
    last_line=$(tail -n 1 "$log")
    case "$last_line" in
      "displaymode: no 1x "*|"displaymode: could not switch mode"*)
        display_1x_unavailable=1 ;;
      "displaymode: already "*|"displaymode: "[0-9]*"x"[0-9]*" at 1x,"*)
        if [[ $res =~ ^([1-9][0-9]*)[[:space:]]+([1-9][0-9]*)$ ]]; then
          held_1x_res="${BASH_REMATCH[1]}x${BASH_REMATCH[2]}"
        fi ;;
    esac
  fi
  if [ "$display_1x_unavailable" = 1 ] && [[ ${cur_hz:-} =~ ^[1-9][0-9]*$ ]]; then
    hz=$cur_hz
    maxfps=${MAXFPS:-${hz:-0}}
  fi
}
# Return 0 only when STEAM_SCREEN=0 and the active Steam/Own profile config
# clearly configures a framed window (never skipping for fullscreen, borderless
# fullscreen, missing/unset configs, or default STEAM_SCREEN=1).
steam_cfg_is_windowed() {
  [ "${STEAM_SCREEN:-1}" = 0 ] || return 1
  local cfg= sub p cfg_name=config.cfg base=${dir:-}
  [ "${s_part:-sp}" = mp ] && cfg_name=config_mp.cfg
  case "${s_id:-}" in
    cod4)
      [ "${s_client:-}" = cod4x ] && base=${c4_home:-}
      [ -n "$base" ] || return 1
      sub=$(steam_subdir "$base" players)
      [ -f "$sub/profiles/active.txt" ] || return 1
      p=$(tr -d '\r\n' < "$sub/profiles/active.txt" 2>/dev/null || true)
      case "$p" in ''|.|..|*/*) return 1 ;; esac
      cfg="$sub/profiles/$p/$cfg_name" ;;
    waw)
      cfg=$(steam_waw_profile) ;;
    mw2|bo1)
      [ -n "$base" ] || return 1
      sub=$(steam_subdir "$base" players)
      cfg="$sub/$cfg_name" ;;
    mw3)
      [ -n "$base" ] || return 1
      sub=$(steam_subdir "$base" players2)
      cfg="$sub/$cfg_name" ;;
    cod2)
      [ -n "$base" ] || return 1
      sub=$(steam_subdir "$base" main)
      sub=$(steam_subdir "$sub" players)
      [ -f "$sub/active.txt" ] || return 1
      p=$(tr -d '\r\n' < "$sub/active.txt" 2>/dev/null || true)
      case "$p" in ''|.|..|*/*) return 1 ;; esac
      cfg="$sub/$p/$cfg_name" ;;
    cod1)
      [ -n "$base" ] || return 1
      cfg=$(steam_cod1_profile "$base") ;;
    uo)
      [ -n "$base" ] || return 1
      sub=$(steam_subdir "$base" uo)
      cfg_name=uoconfig.cfg; [ "${s_part:-sp}" = mp ] && cfg_name=uoconfig_mp.cfg
      cfg="$sub/$cfg_name" ;;
    *) return 1 ;;
  esac
  [ -n "$cfg" ] && [ -f "$cfg" ] || return 1
  local dm fs nb
  dm=$(cfg_get_cvar "$cfg" r_displayMode | tr '[:upper:]' '[:lower:]')
  fs=$(cfg_get_cvar "$cfg" r_fullscreen)
  nb=$(cfg_get_cvar "$cfg" r_noborder)
  case "$dm" in
    "windowed (no border)") return 1 ;;
    windowed) return 0 ;;
    fullscreen) return 1 ;;
  esac
  [ "$fs" = 0 ] && [ "$nb" != 1 ]
}
# Controller aim as on the consoles: turn acceleration, the console turn
# rates (260/90 degrees/s left-right/up-down, 90/55 aiming down sights) and
# aim assist (slowdown and lock-on over targets). Mouse aim is not affected.
# Single-pass awk replacement (avoids 24 grep/sed forks per .cfg file).
console_aim() { # <game cfg>
  [ "${CONSOLE_AIM:-1}" != 0 ] && [ -f "$1" ] || return 0
  local tmp
  tmp=$(mktemp "$1.sil.XXXXXX") || return 0
  if awk '
    BEGIN {
      n = split("aim_accel_turnrate_enabled=1 aim_accel_turnrate_lerp=1200 aim_input_graph_enabled=1 aim_input_graph_index=3 aim_scale_view_axis=1 aim_turnrate_yaw=260 aim_turnrate_pitch=90 aim_turnrate_yaw_ads=90 aim_turnrate_pitch_ads=55 aim_autoaim_enabled=1 aim_lockon_enabled=1 aim_slowdown_enabled=1", a, " ")
      for (i = 1; i <= n; i++) {
        p = index(a[i], "=")
        k = substr(a[i], 1, p - 1); v = substr(a[i], p + 1)
        order[i] = k; want[k] = v
      }
    }
    $1 == "seta" && ($2 in want) {
      k = $2; seen[k] = 1
      if (sub(/^seta [^ ]+ "[^"]*"/, "seta " k " \"" want[k] "\"")) { print; next }
      printf "seta %s \"%s\"\n", k, want[k]; next
    }
    { print }
    END {
      for (i = 1; i <= n; i++) {
        k = order[i]
        if (!(k in seen)) printf "seta %s \"%s\"\n", k, want[k]
      }
    }
  ' "$1" > "$tmp"; then
    cmp -s "$tmp" "$1" && rm -f "$tmp" || mv -f "$tmp" "$1"
  else
    rm -f "$tmp"
  fi
}
# The desktop's logical size and refresh rate. Read before the display block:
# hold_1x_size starts the body from there, and on a first run there is no game
# profile to read the size from. (After restore_display: never the size a
# killed hold left the display in.) A hold of an earlier launch that is still
# on (its game has just closed and this one starts) is ended first, as
# hold_1x_size would do: it puts the desktop's mode back, and read before that
# the desktop's mode was the old hold's 1x one.
case "$t" in t4|t5|t6|t6s|iw4|iw5|t7|steam|bnet|iw6) stop_displaymode ;; esac
restore_display
desktop_rate=0
# Single displaymode call replaces separate current + plan invocations.
read -r dw dh hz _ _ plan_hz plan_kind < <(SIL_KEEP_UNSCALED=$(keep_hidpi) "$kit/tools/displaymode" plan-full 2>/dev/null || true)
cur_hz=${hz:-}
SIL_MAIN_MONITOR=
if { [ "$t" = steam ] && { [ "${s_kind:-}" = iw7 ] || [ "${s_kind:-}" = s2 ] || [ "${s_kind:-}" = h1 ] || [ "${s_kind:-}" = h2 ]; }; } ||
   { [ "$t" = bnet ] && [ "${b_id:-}" = mw2r ]; }; then
  SIL_MAIN_MONITOR=$("$kit/tools/displaymode" name 2>/dev/null || true)
fi
export SIL_MAIN_MONITOR
if [ "$desktop_rate" = 0 ] && on DISPLAY_MODE && [ -n "${dw:-}" ] && [ -n "${dh:-}" ]; then
  [[ ${plan_hz:-} =~ ^[1-9][0-9]*$ ]] && hz=$plan_hz
  printf 'Siliconium: display %sx%s, %s Hz while the game runs (%s)\n' "$dw" "$dh" "${hz:-?}" "${plan_kind:-?}" >&2
fi
maxfps=${MAXFPS:-${hz:-0}}
# DXVK's shader compiler threads: one per performance core, at most 8 (what an
# M1 Pro/Max uses). On a 4-performance-core Mac (M1, M2, M3) 8 threads competed
# with the game's own threads on the efficiency cores and made hitches longer.
dxvk_threads=$(sysctl -n hw.perflevel0.logicalcpu 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 8)
[[ $dxvk_threads =~ ^[0-9]+$ ]] || dxvk_threads=8
[ "$dxvk_threads" -gt 8 ] && dxvk_threads=8
[ "$dxvk_threads" -lt 2 ] && dxvk_threads=2
# Universal Apple Silicon hardware probes (M1-M5+, 8-128 GB RAM) used by
# first-start graphics defaults for heavy D3D11 titles (BO3, BO4, WWII).
sil_ram_gb=$(( $(sysctl -n hw.memsize 2>/dev/null || echo 17179869184) / 1073741824 ))
sil_gpu_cores=$(ioreg -rd1 -c IOAccelerator 2>/dev/null | awk -F'= ' '/gpu-core-count/ && !seen {print $2; seen=1}')
[[ ${sil_gpu_cores:-} =~ ^[0-9]+$ ]] || sil_gpu_cores=10
export SIL_RAM_GB="$sil_ram_gb" SIL_GPU_CORES="$sil_gpu_cores" SIL_P_CORES="$dxvk_threads"
case "$t:$mode" in
  t6c:*|t6s:*)   # the campaign: its own folder; fullscreen at the desktop's size
    # No fullscreen or display-mode change for BO2 (see the t6:mp note below).
    for c in "$dir"/players/*.cfg; do console_aim "$c"; done ;;
  # BO2 keeps its own fullscreen mode and the desktop's display mode (HiDPI on a
  # 4K panel). Forcing real fullscreen made Wine switch the display to a 1x mode
  # of the game's size, which was slower here and left the window without frames.
  t6:*) : ;;
  # Steam Library: the fullscreen games (Direct3D 9, OpenGL) are held in a 1x
  # mode of the desktop's size; Ghosts runs borderless. Advanced Warfare is
  # held too (its own setup, s1; not Ghosts'), and Black Ops III (t7) as
  # BOIII is (DISPLAY_MODE: on a HiDPI desktop it otherwise switches to the
  # panel's full pixel size). Infinite Warfare (iw7) too: it is an exclusive-
  # fullscreen game like AW, and the hold puts the desktop's mode back when it
  # ends (Wine does not when a game is killed).
  # Black Ops II too, as Plutonium's BO2 is (hold_1x of its profile, further
  # down): on the scaled desktop (a 4K panel mode at 153 Hz) Steam's BO2 Zombies
  # missed 13-33 % of the refreshes; Plutonium's, held at 1x 160 Hz, none.
  # The Battle.net section's games (Black Ops 4: exclusive fullscreen, as
  # Black Ops III): held at the 1x mode of the desktop's size too
  # WWII (s2) too: exclusive fullscreen; left alone it switched the display
  # to the 1280x720 60 Hz mode of its first profile (2026-11-22)
  bnet:*) [ -n "${dw:-}" ] && [ -n "${dh:-}" ] && hold_1x_size "$dw $dh" ;;
  iw6:*)
    # Ghosts runs Borderless Fullscreen: hold 1x on scaled 5K displays (matching
    # BO3/AW/IW/WWII), skipping only genuine framed windowed mode.
    if [ -n "${dw:-}" ] && [ -n "${dh:-}" ] &&
       [ "$(cfg_get_cvar "${dir:-}/players2/config.cfg" r_displayMode | tr '[:upper:]' '[:lower:]')" != windowed ]; then
      hold_1x_size "$dw $dh"
    fi ;;
  steam:*)
    case "$s_api:$s_kind" in
      d3d11x64:iw6)
        iw6_cfg_name=config.cfg; [ "${s_part:-sp}" = mp ] && iw6_cfg_name=config_mp.cfg
        if [ -n "${dw:-}" ] && [ -n "${dh:-}" ] &&
           [ "$(cfg_get_cvar "${dir:-}/players2/$iw6_cfg_name" r_displayMode | tr '[:upper:]' '[:lower:]')" != windowed ]; then
          hold_1x_size "$dw $dh"
        fi ;;
      d3d11x64:h1|d3d11x64:h2)
        # MWR / Horizon MW (h1) and MW2 Remastered (h2) follow the same Smart
        # HiDPI policy as AW / IW / WWII / BO3 / BO4: adapt to the player's
        # desktop logical resolution ($dw x $dh) at full refresh rate (unscaled
        # HiDPI kept with zero mode switch; scaled 5K switched to 1x of the same
        # size) and run Borderless Fullscreen so screenshots, recording and
        # Cmd+Tab work cleanly. Skip when opening HMW Launcher's desktop UI.
        if [ "${hmw_open_launcher:-0}" != 1 ] && [ -n "${dw:-}" ] && [ -n "${dh:-}" ]; then
          hold_1x_size "$dw $dh"
        fi ;;
      gl:*|d3d9:*|d3d9x64:*|d3d11:t6|d3d11x64:s1|d3d11x64:t7|d3d11x64:iw7|d3d11x64:s2)
        if [ -n "${dw:-}" ] && [ -n "${dh:-}" ]; then
          if steam_cfg_is_windowed; then
            if [[ ${cur_hz:-} =~ ^[1-9][0-9]*$ ]]; then
              hz=$cur_hz
              maxfps=${MAXFPS:-${hz:-0}}
            fi
          else
            hold_1x_size "$dw $dh"
          fi
        fi ;;
    esac ;;
  # Black Ops (t5) is held further down (hold_1x "$gamecfg"), as Black Ops II
  # is: after common_cvars has fitted its profile's r_mode to the desktop.
  # Held from the profile here, a desktop made smaller since the last game
  # (2560x1440 -> 1920x1080) got a 2560x1440 mode for the whole game, with the
  # game drawn 1920x1080 inside it and the Mac's windows rearranged.
  t4:*)
    # World at War: hold the mode it will run at from the desktop's *logical*
    # size, not from the profile. A first run has no profile yet, and the
    # game's own "Set Optimal Settings?" detection can leave one fullscreen at
    # the panel's pixel size (3840x2160 on a 1920x1080 desktop here): Wine then
    # makes a 4K window on a 1080p display, which looks hidden/black until the
    # game is minimized and reopened (that re-captures the display). Fitting
    # the profile to the desktop below keeps the window and the display mode
    # the same size, so minimizing cannot leave it off screen.
    waw_pcfg="$plutonium/storage/t4/players/profiles/\$\$\$"
    waw_cfg="$waw_pcfg/config.cfg"; [ "$mode" = mp ] && waw_cfg="$waw_pcfg/config_mp.cfg"
    if [ -n "${dw:-}" ] && [ -n "${dh:-}" ] && [ "$(cfg_get_cvar "$waw_cfg" r_fullscreen)" != 0 ]; then
      waw_res="$dw $dh"
      if ! on WAW_SCREEN; then
        # WAW_SCREEN=0: keep the size the player picked, as hold_1x used to.
        waw_saved=$(cfg_get_cvar "$waw_cfg" r_mode)
        if [[ $waw_saved =~ ^([1-9][0-9]*)x([1-9][0-9]*)$ ]]; then
          waw_res="${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"
        fi
      fi
      fullscreen_cfg "$waw_cfg"
      hold_1x_size "$waw_res"
    fi ;;
esac

# --- Environment for the games ---------------------------------------------
# Plutonium starts the games with an environment built from HKCU\Environment.
# Clean any temp .reg files left behind by an interrupted earlier run.
rm -f "$home/cache"/sil-reg.* 2>/dev/null
# stop_all has flushed Wine's registry to disk (or prewarm left it unchanged),
# so reg_flush can diff queued changes against user.reg / system.reg and skip
# spawning wine regedit /S completely when every setting already matches (~3-9 s saved).
reg_disk_synced=1
[ "$need_stop" = 0 ] && reg_disk_synced=0
reg_pending=()
reg() {   # reg add|delete <key> /v <name> [/d <data>] /f
  local op=$1 key=$2 name= data= s
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in /v) name=$2; shift 2 ;; /d) data=$2; shift 2 ;; *) shift ;; esac
  done
  case "$key" in
    HKCU\\*) key="HKEY_CURRENT_USER\\${key#HKCU\\}" ;;
    HKLM\\*) key="HKEY_LOCAL_MACHINE\\${key#HKLM\\}" ;;
  esac
  s=${name//\\/\\\\}; name=${s//\"/\\\"}
  if [ "$op" = add ]; then
    s=${data//\\/\\\\}; data=${s//\"/\\\"}
    reg_pending+=("[$key]" "\"$name\"=\"$data\"")
  else
    reg_pending+=("[$key]" "\"$name\"=-")
  fi
}
reg_flush() {
  [ ${#reg_pending[@]} -gt 0 ] || return 0
  local file rc=0
  file=$(mktemp "$home/cache/sil-reg.XXXXXX") || return 0
  # Diff queued changes against Wine's on-disk registry (when Wine is stopped,
  # reg_disk_synced=1). If every setting already matches -> exit 10 (no-op).
  # If changes are needed while Wine is stopped -> atomically patch user.reg /
  # system.reg directly in ~15 ms (exit 11), skipping a 3-4 s cold wine regedit
  # boot on every game switch. Falls back to plain-loader wine regedit /S (exit 0)
  # if Wine is running or a hive cannot be patched directly.
  /usr/bin/python3 -I - "$WINEPREFIX" "$reg_disk_synced" "${prewarm_active:-0}" "$file" "${reg_pending[@]}" <<'PY'
import os, sys, tempfile, time

prefix, synced, prewarm, out_path = sys.argv[1], sys.argv[2] == "1", sys.argv[3] == "1", sys.argv[4]
pairs = sys.argv[5:]

def parse_val_line(line):
    if not line.startswith('"'):
        return None
    i, n = 1, len(line)
    while i < n:
        c = line[i]
        if c == '\\' and i + 1 < n:
            i += 2
            continue
        if c == '"':
            if i + 1 < n and line[i + 1] == '=':
                return line[1:i], line[i + 2:]
            return None
        i += 1
    return None

def load_wine_reg(path):
    if not os.path.isfile(path):
        return None
    try:
        with open(path, "r", encoding="utf-8", errors="surrogateescape") as f:
            lines = f.read().splitlines()
    except OSError:
        return None
    if not lines or lines[0] != "WINE REGISTRY Version 2":
        return None
    data = {}
    sec = None
    for line in lines:
        if line.startswith("["):
            r = line.rfind("]")
            if r > 1:
                sec = line[1:r].replace("\\\\", "\\").lower()
        elif sec is not None and line.startswith('"'):
            parsed = parse_val_line(line)
            if parsed is not None:
                data[(sec, parsed[0].lower())] = parsed[1]
    return data, lines

def patch_hive(path, lines, changes):
    """Apply (sub_orig, sub_low, nlow, vline, val) ops to a Wine v2 hive file."""
    by_sec = {}
    sec_order = []
    for sub_orig, sub_low, nlow, vline, val in changes:
        if sub_low not in by_sec:
            by_sec[sub_low] = (sub_orig, {})
            sec_order.append(sub_low)
        by_sec[sub_low][1][nlow] = (vline, val)

    out = []
    cur_sec = None
    handled_secs = set()
    pending_add = {}

    def flush_pending():
        nonlocal pending_add
        if not pending_add:
            return
        # Insert before trailing blank lines of the section
        blanks = []
        while out and out[-1] == "":
            blanks.append(out.pop())
        for nlow, (vline, val) in pending_add.items():
            if val != "-":
                out.append(vline)
        out.extend(reversed(blanks))
        pending_add = {}

    for line in lines:
        if line.startswith("["):
            flush_pending()
            r = line.rfind("]")
            cur_sec = line[1:r].replace("\\\\", "\\").lower() if r > 1 else None
            out.append(line)
            if cur_sec in by_sec and cur_sec not in handled_secs:
                handled_secs.add(cur_sec)
                pending_add = dict(by_sec[cur_sec][1])
            continue
        if cur_sec is not None and line.startswith('"'):
            parsed = parse_val_line(line)
            if parsed is not None:
                nlow = parsed[0].lower()
                if pending_add and nlow in pending_add:
                    vline, val = pending_add.pop(nlow)
                    if val != "-":
                        out.append(vline)
                    continue
                if cur_sec in handled_secs and cur_sec in by_sec and nlow in by_sec[cur_sec][1]:
                    # Already updated or deleted in the first occurrence of this section.
                    continue
        out.append(line)
    flush_pending()

    ts = str(int(time.time()))
    for sub_low in sec_order:
        if sub_low in handled_secs:
            continue
        sub_orig, kv = by_sec[sub_low]
        adds = [vline for vline, val in kv.values() if val != "-"]
        if not adds:
            continue
        if out and out[-1] != "":
            out.append("")
        out.append("[%s] %s" % (sub_orig.replace("\\", "\\\\"), ts))
        out.extend(adds)
        out.append("")

    payload = ("\n".join(out) + "\n").encode("utf-8", errors="surrogateescape")
    folder = os.path.dirname(os.path.abspath(path))
    fd, tmp = tempfile.mkstemp(prefix=".sil-hive-", dir=folder)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(payload)
        try:
            os.chmod(tmp, os.stat(path).st_mode & 0o777)
        except OSError:
            pass
        os.replace(tmp, path)
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise

# Collapse pending ops in order (last write wins per (section, value)).
ops = {}
order = []
for i in range(0, len(pairs) - 1, 2):
    hdr, vline = pairs[i], pairs[i + 1]
    if not (hdr.startswith("[") and hdr.endswith("]")):
        continue
    key = hdr[1:-1]
    parsed = parse_val_line(vline)
    if parsed is None:
        continue
    name, val = parsed
    uk = key.upper()
    if uk.startswith("HKEY_CURRENT_USER\\"):
        hive, sub_orig = "user.reg", key[len("HKEY_CURRENT_USER\\"):]
    elif uk.startswith("HKEY_LOCAL_MACHINE\\"):
        hive, sub_orig = "system.reg", key[len("HKEY_LOCAL_MACHINE\\"):]
    else:
        hive, sub_orig = None, key
    sub = sub_orig.lower()
    slot = (hive, sub, name.lower())
    if slot not in ops:
        order.append(slot)
    ops[slot] = (hdr, sub_orig, vline, val)

hives = {}
kept = []
diff_disk = synced or prewarm
direct_ok = synced
per_hive_changes = {}
for slot in order:
    hive, sub, nlow = slot
    hdr, sub_orig, vline, val = ops[slot]
    if hive is None:
        direct_ok = False
    if diff_disk and hive is not None:
        if hive not in hives:
            hives[hive] = load_wine_reg(os.path.join(prefix, hive))
        loaded = hives[hive]
        if loaded is not None:
            reg_map = loaded[0]
            cur = reg_map.get((sub, nlow))
            if val == "-":
                if cur is None:
                    continue
            else:
                if cur == val:
                    continue
            per_hive_changes.setdefault(hive, []).append((sub_orig, sub, nlow, vline, val))
        else:
            direct_ok = False
    kept.append((hdr, vline))

if not kept:
    sys.exit(10)

if direct_ok and per_hive_changes:
    try:
        for hive, changes in per_hive_changes.items():
            patch_hive(os.path.join(prefix, hive), hives[hive][1], changes)
        sys.exit(11)
    except OSError:
        pass

out = ["Windows Registry Editor Version 5.00", ""]
last_hdr = None
for hdr, vline in kept:
    if hdr != last_hdr:
        out.append(hdr)
        last_hdr = hdr
    out.append(vline)
payload = ("\r\n".join(out) + "\r\n").encode("utf-16-le")
with open(out_path, "wb") as f:
    f.write(b"\xff\xfe" + payload)
PY
  rc=$?
  if [ "$rc" = 10 ] || [ "$rc" = 11 ]; then
    rm -f "$file"
    reg_pending=()
    return 0
  elif [ "$rc" != 0 ]; then
    # Fallback to direct UTF-16LE write if Python failed unexpectedly
    local line
    { printf '\xff\xfe'
      { printf 'Windows Registry Editor Version 5.00\r\n\r\n'
        for line in "${reg_pending[@]}"; do printf '%s\r\n' "$line"; done
      } | iconv -f UTF-8 -t UTF-16LE
    } > "$file"
  fi
  env -u WINELOADER "$plain_wine" regedit /S "$(sil_winpath "$file")" > /dev/null 2>&1 || true
  rm -f "$file"
  reg_pending=()
  reg_disk_synced=0
}
set_env() {
  export "$1=$2"
  reg add 'HKCU\Environment' /v "$1" /d "$2" /f
}
clear_env() {
  unset "$1"
  reg delete 'HKCU\Environment' /v "$1" /f
}
sync_ds4_cx_env() {
  declare -F configure_ds4_env >/dev/null 2>&1 && configure_ds4_env
  if [ "${prewarm_active:-0}" = 1 ] || prefix_wineserver_alive "$WINEPREFIX"; then
    local v
    for v in ${CONFIGURE_DS4_CX_VARS:-}; do
      if [ -n "${!v:-}" ]; then
        set_env "__CX_UNIX_${v}" "${!v}"
      else
        clear_env "__CX_UNIX_${v}"
      fi
    done
  elif declare -F configure_ds4_cx_env >/dev/null 2>&1; then
    configure_ds4_cx_env "$WINEPREFIX" || true
  fi
}
# Fast mtime+size stamp wrapper around statecache-merge.py: avoids spawning
# Python and SHA-1 hashing 20k+ entries on every launch when nothing changed.
merge_statecache() {   # merge_statecache <target> <source>...
  local target=$1 stamp sig= f st
  shift
  stamp="${target}.sil-merge.stamp"
  for f in "$target" "$@"; do
    if [ -f "$f" ]; then
      st=$(stat -f '%m:%z' "$f" 2>/dev/null || echo 0:0)
      sig+="${f}=${st};"
    fi
  done
  [ -f "$target" ] && [ -f "$stamp" ] && [ "$(cat "$stamp" 2>/dev/null)" = "$sig" ] && return 0
  mkdir -p "$(dirname -- "$target")" 2>/dev/null || true
  /usr/bin/python3 -I "$kit/tools/statecache-merge.py" "$target" "$@" 2>/dev/null || return 0
  sig=
  for f in "$target" "$@"; do
    if [ -f "$f" ]; then
      st=$(stat -f '%m:%z' "$f" 2>/dev/null || echo 0:0)
      sig+="${f}=${st};"
    fi
  done
  printf '%s' "$sig" > "$stamp" 2>/dev/null || true
}
# Variables an install of the previous name left in the prefix's environment
legacy_env=$(printf 'B%sM_' O)
while IFS= read -r v; do [ -n "$v" ] && clear_env "$v"; done \
  < <(grep -oE "^\"(__CX_UNIX_)?${legacy_env}[A-Z0-9_]+\"=" "$WINEPREFIX/user.reg" 2>/dev/null | tr -d '"=')


xi="$engine/lib/wine/i386-windows"
if on RUMBLE_FIX; then xsrc="$xi/xinput1_3.sil.dll"; else xsrc="$xi/xinput1_3.cx.dll"; fi
[ -f "$xsrc" ] && ! cmp -s "$xsrc" "$xi/xinput1_3.dll" && cp "$xsrc" "$xi/xinput1_3.dll"
wb="$engine/lib/wine/x86_64-windows"
if on RUMBLE_FIX; then wsrc="$wb/winebus.sil.sys"; else wsrc="$wb/winebus.cx.sys"; fi
[ -f "$wsrc" ] && ! cmp -s "$wsrc" "$wb/winebus.sys" && cp "$wsrc" "$wb/winebus.sys"

if [ "$t" = iw6 ]; then
  # Ghosts reads these values from config.cfg before opening its swap chain.
  # Existing windowed choices are kept. Move exclusive profiles to borderless
  # too, so Wine stops switching the physical display (often to 60 Hz).
  iw6_p2="$dir/players2"
  if [ ! -d "$iw6_p2" ]; then
    _iw6_p2_found=$(find "$dir" -maxdepth 1 -mindepth 1 -type d -iname players2 -print -quit 2>/dev/null || true)
    [ -n "$_iw6_p2_found" ] && iw6_p2=$_iw6_p2_found
  fi
  profile="$iw6_p2/config.cfg"
  if ! grep -Eiq '^[[:space:]]*seta[[:space:]]+r_displayMode[[:space:]]+"windowed( \(no border\))?"' "$profile" 2>/dev/null; then
    mkdir -p "$(dirname -- "$profile")" || die "Could not create the Ghosts profile folder."
    original=/dev/null
    [ ! -f "$profile" ] || original="$profile"
    staged=$(mktemp "$profile.XXXXXX") || die "Could not stage the Ghosts video settings."
    if ! awk -v width="${dw:-}" -v height="${dh:-}" -v hz="${hz:-}" '
      BEGIN {
        mode = width ~ /^[1-9][0-9]*$/ && height ~ /^[1-9][0-9]*$/ ? width "x" height : ""
        refresh = hz ~ /^[1-9][0-9]*$/ ? hz " Hz" : ""
      }
      tolower($1) == "seta" {
        name = tolower($2)
        if (name == "r_displaymode" || name == "r_monitor" || name == "com_recommendedset" ||
            name == "vid_xpos" || name == "vid_ypos" ||
            (mode && name == "r_mode") || (refresh && name == "r_displayrefresh")) next
      }
      { print }
      END {
        print "seta com_recommendedSet \"1\""
        print "seta r_displayMode \"windowed (no border)\""
        print "seta r_monitor \"0\""
        print "seta vid_xpos \"0\""
        print "seta vid_ypos \"0\""
        if (mode) printf "seta r_mode \"%s\"\n", mode
        if (refresh) printf "seta r_displayRefresh \"%s\"\n", refresh
      }
    ' "$original" > "$staged" || ! mv -f -- "$staged" "$profile"; then
      rm -f -- "$staged"
      die "Could not save the Ghosts video settings."
    fi
  elif cfg_borderless_primary "$profile"; then
    cfg_set_cvar "$profile" vid_xpos 0
    cfg_set_cvar "$profile" vid_ypos 0
    [[ ${hz:-} =~ ^[1-9][0-9]*$ ]] && cfg_set_cvar "$profile" r_displayRefresh "$hz Hz"
  fi

  # Apple-GPU tuning (IW6_TUNE=0 leaves the profile alone):
  # - every launch: never load NVIDIA's HBAO+/TXAA libraries nor run APEX
  #   turbulence (GPU PhysX): they are NVIDIA-only and only cost start-up time
  #   and memory under Wine;
  # - once per profile: tessellation off (Direct3D 11 hull/domain shaders are
  #   emulated on Metal and were the heaviest part of a frame) and motion blur
  #   off. What the player changes in the game's options afterwards is kept.
  if on IW6_TUNE && [ -f "$profile" ]; then
    tune_once=0; [ -f "$iw6_p2/.sil-defaults-iw6" ] || tune_once=1
    iw6_picmip=0; [ "${sil_ram_gb:-16}" -le 8 ] && iw6_picmip=1
    staged=$(mktemp "$profile.XXXXXX") || die "Could not stage the Ghosts video settings."
    if awk -v once="$tune_once" -v picmip="$iw6_picmip" '
      BEGIN {
        # r_subdiv: subdivision surfaces stream their vertices out of a
        # shader into several buffers; DXMT emulates only the first ("only
        # slot 0 supported") and the GPU faulted (page fault, then every
        # command buffer ignored: the game froze after a few minutes).
        # r_ssao: its compute shader read far outside its buffer under DXMT
        # (Metal shader validation: "Invalid device load at offset
        # 18446743983515238400, executing kernel function cs_...") and the
        # GPU faulted: every command buffer ignored, the game froze.
        # r_subdivLimit 0: Catmull-Clark subdivision of characters and weapons
        # runs through the tessellation emulation of DXMT, which wrote outside its
        # threadgroup memory ~800 000 times in a few minutes ("Invalid
        # threadgroup store ... vshs_..."): heavy lag. Both every launch.
        n = split("cl_loadHBAODLL=0 cl_loadTXAADLL=0 r_apex_turbulence=0 r_ssao=0_Off r_tessellation=0_Off r_subdivLimit=0", a, " ")
        for (i = 1; i <= n; i++) { split(a[i], kv, "="); want[tolower(kv[1])] = kv[2]; name[tolower(kv[1])] = kv[1] }
        if (once) {
          # textures at full resolution on 16+ GB Macs (8 GB Macs use picmip=1
          # to avoid swap thrashing on Ghosts 6.7 GB footprint); VSync off so
          # DXMT preferredMaxFrameRate paces cleanly.
          n = split("r_vsync=0 r_mbEnable=0 r_mbEnableA=0 r_fur_shader=0 r_picmip_manual=1 r_picmip=" picmip " r_picmip_bump=" picmip " r_picmip_spec=" picmip " r_picmip_water=0", a, " ")
          for (i = 1; i <= n; i++) { split(a[i], kv, "="); want[tolower(kv[1])] = kv[2]; name[tolower(kv[1])] = kv[1] }
        }
      }
      tolower($1) == "seta" && (tolower($2) in want) { next }
      { print }
      END { for (k in want) printf "seta %s \"%s\"\n", name[k], want[k] }
    ' "$profile" > "$staged" && mv -f -- "$staged" "$profile"; then
      [ "$tune_once" = 1 ] && : > "$iw6_p2/.sil-defaults-iw6"
    else
      rm -f -- "$staged"
    fi
  fi
  [ -f "$profile" ] && console_aim "$profile"

  # Ghosts sizes its texture streaming for the GPU vendor it sees, and Apple's
  # (0x106b) is unknown to it: it streamed low-resolution textures however the
  # picmip settings were set. Present the GPU as an AMD Radeon (IW6_GPU_ID=0
  # keeps Apple's IDs); Metal does the drawing either way.
  # Inherit shared DXMT toggles (BO2_ASYNC / BO2_FRAME_PACING) matching Steam/Own Ghosts.
  : "${IW6_ASYNC:=${BO2_ASYNC:-1}}" "${IW6_FRAME_PACING:=${BO2_FRAME_PACING:-1}}"
  iw6_ids=
  on IW6_GPU_ID && iw6_ids="dxgi.customVendorId=1002;dxgi.customDeviceId=67df;"
  export CX_GRAPHICS_BACKEND=dxmt DXMT_CONFIG="$iw6_ids$(dxmt_config IW6 "${IW6_MAXFPS:-$maxfps}")"
  if [ -n "${DXMT_UPSCALE_FACTOR:-}" ] &&
     [ -n "$(awk -v f="$DXMT_UPSCALE_FACTOR" 'BEGIN { if (f > 1.0 && f <= 2.0) print 1 }')" ]; then
    set_env DXMT_METALFX_SPATIAL_SWAPCHAIN 1
  elif grep -q '^"DXMT_METALFX_SPATIAL_SWAPCHAIN"=' "$WINEPREFIX/user.reg" 2>/dev/null; then
    clear_env DXMT_METALFX_SPATIAL_SWAPCHAIN
  fi
  if [ -n "${SIL_DXMT_OCCLUSION_GUARD:-}" ]; then
    export SIL_DXMT_OCCLUSION_GUARD
    set_env __CX_UNIX_SIL_DXMT_OCCLUSION_GUARD "$SIL_DXMT_OCCLUSION_GUARD"
  elif grep -q '^"__CX_UNIX_SIL_DXMT_OCCLUSION_GUARD"=' "$WINEPREFIX/user.reg" 2>/dev/null; then
    clear_env __CX_UNIX_SIL_DXMT_OCCLUSION_GUARD
  fi
  unset SIL_AUDIO_OUTPUT_UID SIL_AUDIO_FOLLOW_DEFAULT
  clear_env __CX_UNIX_SIL_AUDIO_OUTPUT_UID
  clear_env __CX_UNIX_SIL_AUDIO_FOLLOW_DEFAULT
  if [ "${SIL_BO2_TRANSPARENT_CURSOR:-1}" = 0 ]; then unset SIL_BO2_TRANSPARENT_CURSOR
  else export SIL_BO2_TRANSPARENT_CURSOR=1; fi
  sync_ds4_cx_env
  log="$home/logs/iw6-play.log"
  : > "$log"
  declare -F sil_log_controller_preflight >/dev/null 2>&1 && sil_log_controller_preflight "$log" native none
  reg add 'HKCU\Software\Wine\AppDefaults\iw6sp64_ship.exe\Mac Driver' /v CaptureDisplaysForFullscreen /d n /f
  reg_flush
  cd -- "$dir" || die "Could not open the Ghosts game folder."
  # Ghosts writes __iw6sp64_ship while it runs and removes it when it quits.
  # A game stopped from the app (or that crashed) leaves it, and the next start
  # asks "Run In Safe Mode?", whose "Yes" lowers every video setting. The app
  # only starts Ghosts when it is not running, so the marker is stale here.
  rm -f -- __iw6sp64_ship
  iw6_guard_pid=
  stop_iw6_guard() { [ -n "${iw6_guard_pid:-}" ] && kill "$iw6_guard_pid" 2>/dev/null || true; }
  if [ -f "$kit/payload/steam/dialog-guard.exe" ]; then
    env -u WINELOADER "$plain_wine" "$kit/payload/steam/dialog-guard.exe" 21600 > /dev/null 2>&1 &
    iw6_guard_pid=$!
    add_exit_hook stop_iw6_guard
  fi

  # Keep Wine's cursor attached for Ghosts' menu. On Mac app reactivation,
  # restore the Win32 window if Ghosts still has it minimized.
  # shellcheck disable=SC2086
  iw6_args=
  # Catmull-Clark subdivision streams vertices out to several buffers; DXMT
  # emulates only the first and the GPU faulted (the game froze). Not a saved
  # setting, so it goes on the command line.
  on IW6_TUNE && iw6_args="+set r_subdiv 0 +set r_adaptiveSubdiv 0"
  sil_prepare_classic_qos_env
  WINE_MAC_MOUSELOOK=0 ${sil_classic_qos_env_args[@]+"${sil_classic_qos_env_args[@]}"} "$wine" ./iw6sp64_ship.exe $iw6_args ${GAME_ARGS:-} >> "$log" 2>&1 &
  game_pid=$!
  SIL_FOCUS_FROM="$sil_focus_from" SIL_HIDE_ON_DEACTIVATE="${SIL_HIDE_ON_DEACTIVATE:-0}" "$kit/payload/iw6/iw6-focus" "$game_pid" "$wine" "$kit/payload/iw6/iw6-restore.exe" >> "$log" 2>&1 &
  focus_pid=$!
  add_exit_hook stop_focus_helper
  wait "$game_pid" || die "Ghosts exited with an error (see logs/iw6-play.log)"
  exit 0
fi

# Black Ops II (all of it: Plutonium MP/Zombies and the campaign): two of our
# winemac changes are gated by these, so the other games keep Wine's behaviour.
# - SIL_BO2_TRANSPARENT_CURSOR: on macOS 26+ hiding the native cursor makes
#   frame presentation wait on cursor movement, so a 1000 Hz mouse dropped the
#   game from its 160 FPS cap to 90-100 whenever it moved (Wine MR !11880). Use
#   an invisible cursor instead, and hide the Dock/menu bar so the pointer
#   cannot reveal them at the screen edges (BO2's menus are not captured).
# (A pixel-perfect 1x display mode was tried too; on this 4K panel it made the
# game slower, so it is not applied. Do not set SIL_PIXEL_PERFECT_FULLSCREEN.)
case "$cursor_fix" in
  1)
    if [ "${SIL_BO2_TRANSPARENT_CURSOR:-1}" = 0 ]; then
      unset SIL_BO2_TRANSPARENT_CURSOR
      clear_env __CX_UNIX_SIL_BO2_TRANSPARENT_CURSOR
    else
      export SIL_BO2_TRANSPARENT_CURSOR=1
      # CrossOver promotes __CX_UNIX_ variables for Windows-launched children.
      set_env __CX_UNIX_SIL_BO2_TRANSPARENT_CURSOR 1
    fi
    ;;
  *)
    unset SIL_BO2_TRANSPARENT_CURSOR
    if [ -n "${__CX_UNIX_SIL_BO2_TRANSPARENT_CURSOR:-}" ] ||
       grep -q '^"__CX_UNIX_SIL_BO2_TRANSPARENT_CURSOR"=' "$WINEPREFIX/user.reg" 2>/dev/null; then
      clear_env __CX_UNIX_SIL_BO2_TRANSPARENT_CURSOR
    fi
    ;;
esac
# - SIL_REAPPLY_GAMMA (Call of Duty & United Offensive, Steam and Offline):
#   id Tech 3 applies a ~2x overbright hardware gamma ramp once at startup.
#   iw6-focus (SIL_RESTORE_GAMMA_ON_DEACTIVATE=1) restores macOS ColorSync
#   brightness on Cmd+Tab away and on exit so desktop apps never stay washed
#   out, and winemac re-applies the game's ramp when Cmd+Tabbing back in.
# - SIL_REAPPLY_GAMMA (Call of Duty 1 / United Offensive, Apple OpenGL fallback only):
#   With WineMetalGL (default) or GLDirect active, opengl32.dll intercepts
#   SetDeviceGammaRamp and applies the game's 256-entry RGB gamma LUT purely on
#   the GPU, so macOS display gamma is NEVER modified at all. Only when running on
#   Apple OpenGL (*_WINEMETALGL=0 and *_GLDIRECT=0) or software gamma disabled do
#   we need winemac/iw6-focus to manage macOS hardware gamma on Cmd+Tab.
if [ "$t" = steam ] && { [ "${s_id:-}" = cod1 ] || [ "${s_id:-}" = uo ]; } &&
   { { [ "$wmgl_active" = 1 ] && [ "${WMGL_SOFTWARE_GAMMA:-1}" = 0 ]; } ||
     { [ "$wmgl_active" = 0 ] && { ! steam_gldirect || [ "${GLD_SOFTWARE_GAMMA:-1}" = 0 ]; }; }; }; then
  export SIL_REAPPLY_GAMMA=1
  set_env __CX_UNIX_SIL_REAPPLY_GAMMA 1
else
  unset SIL_REAPPLY_GAMMA
  if [ -n "${__CX_UNIX_SIL_REAPPLY_GAMMA:-}" ] ||
     grep -q '^"__CX_UNIX_SIL_REAPPLY_GAMMA"=' "$WINEPREFIX/user.reg" 2>/dev/null; then
    clear_env __CX_UNIX_SIL_REAPPLY_GAMMA
  fi
fi
# - SIL_HIDE_ON_DEACTIVATE (every game; HIDE_ON_CMDTAB=0 in settings.conf: off):
#   without display capture (so the screen can be recorded) macOS handles
#   Cmd-Tab itself and the game was only deactivated: its fullscreen window
#   stayed on screen, black, behind the other app (2026-11-24). winemac now
#   hides the game when another regular app comes to the front, as Wine did on
#   Cmd-Tab while the displays were captured (1.0.0) and as Windows does on
#   Alt-Tab (wine-winemac-hide-on-deactivate.patch); Cmd-Tab back shows it.
#   Only a window that covers the screen, never in the game's first 3 s in
#   front. iw6-focus's own hide could not do it (macOS hides another app
#   asynchronously, and the helper is throttled while Game Mode is on).
#   With it, a program the player left neither activates nor unhides itself
#   until the player brings it back (Windows' foreground lock): Black Ops II,
#   after its display mode was changed in its options, came back in front by
#   itself 17-29 ms after each Cmd-Tab and then took no click (2026-11-24).
#   Whatever the game does with its window then (fullscreen, fullscreen
#   window, windowed) cannot pull it in front.
# - SIL_DISPLAYMODE_RECORD (only with CMDTAB_DESKTOP_MODE=1, off by default):
#   while the game is hidden, the desktop has its own mode back (HiDPI, sharp)
#   and the game's 1x mode returns when the player comes back. Off since
#   2026-11-24 (owner: "TODOS LOS JUEGOS en 1x, en su mejor performance"):
#   each Cmd-Tab then reconfigured the display twice (the monitor resyncs, black,
#   on every return) and Wine told the game the display changed each time
#   (DisplayModeChanged -> WM_DISPLAYCHANGE), not shown to be harmless for
#   exclusive-fullscreen D3D9 / DXMT games (6 switches in the owner's black
#   Black Ops run). The game stays at 1x until it quits; the hold then puts the
#   desktop's mode back.
unset SIL_HIDE_ON_DEACTIVATE SIL_DISPLAYMODE_RECORD
clear_vars=
if [ "${HIDE_ON_CMDTAB:-1}" != 0 ]; then
  export SIL_HIDE_ON_DEACTIVATE=1
  set_env __CX_UNIX_SIL_HIDE_ON_DEACTIVATE 1
  if [ "${CMDTAB_DESKTOP_MODE:-0}" = 1 ]; then
    export SIL_DISPLAYMODE_RECORD="$home/cache/displaymode-desktop"
    set_env __CX_UNIX_SIL_DISPLAYMODE_RECORD "$home/cache/displaymode-desktop"
  else clear_vars=__CX_UNIX_SIL_DISPLAYMODE_RECORD; fi
else
  clear_vars="__CX_UNIX_SIL_HIDE_ON_DEACTIVATE __CX_UNIX_SIL_DISPLAYMODE_RECORD"
fi
for v in $clear_vars; do
  if [ -n "${!v:-}" ] || grep -q "^\"$v\"=" "$WINEPREFIX/user.reg" 2>/dev/null; then clear_env "$v"; fi
done
# Mouse look (winemac): keep Wine's cursor position while mouse look is active
# (WINE_MAC_MOUSELOOK=2; wine-winemac-mouselook-position.patch +
# wine-winemac-mouselook-input.patch) across every game and launcher (Plutonium,
# IW4X, CoD4X, BOIII/Ezz, Steam, Battle.net), except Ghosts and Advanced Warfare.
case "$t:${s_kind:-}" in
  iw6:*|steam:iw6|steam:s1) ml_mode="${WINE_MAC_MOUSELOOK:-0}" ;;
  *)                        ml_mode="${WINE_MAC_MOUSELOOK:-2}" ;;
esac
export WINE_MAC_MOUSELOOK="$ml_mode"
set_env __CX_UNIX_WINE_MAC_MOUSELOOK "$ml_mode"
# Promote DXMT/mtld3d/WineMetalGL/winemac kill switches through CrossOver's
# __CX_UNIX_* mechanism so launcher-spawned games (Steam, Battle.net,
# Plutonium, IW4X, CB Launcher) honor explicit opt-outs (e.g.
# SIL_DXMT_OCCLUSION_GUARD=0, SIL_WMGL_OCCLUSION_GUARD=0,
# SIL_FOCUS_LATENCY_CRITICAL=0, SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED=1,
# SIL_WINEMAC_REGULAR_CONHOST=1, SIL_WINEMAC_PRESERVE_HIDE_FOCUS=0,
# SIL_BORDERLESS_DIRECT=0,
# SDL_JOYSTICK_* HIDAPI/background-event settings for winedevice.exe,
# SIL_MTLD3D_VBLANK_GUARD=0, SIL_MTLD3D_BG_PREWARM=0).
for _occ_v in SIL_DXMT_OCCLUSION_GUARD SIL_WMGL_OCCLUSION_GUARD SIL_FOCUS_LATENCY_CRITICAL SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED SIL_WINEMAC_REGULAR_CONHOST SIL_WINEMAC_PRESERVE_HIDE_FOCUS SIL_BORDERLESS_DIRECT SIL_ROSETTA_HOT_PAGES X87_JIT_HOT_PAGES SIL_MTLD3D_OCCLUSION_FIX SIL_MTLD3D_VBLANK_GUARD SIL_MTLD3D_BG_PREWARM SIL_CLASSIC_QOS SIL_CLASSIC_THREAD_QOS SIL_ROSETTA_EXCSRV_QOS SIL_CLASSIC_QOS_LOG; do
  _occ_cx="__CX_UNIX_${_occ_v}"
  if [ -n "${!_occ_v:-}" ]; then
    export "$_occ_v=${!_occ_v}"
    set_env "$_occ_cx" "${!_occ_v}"
  elif [ -n "${!_occ_cx:-}" ] || grep -q "^\"${_occ_cx}\"=" "$WINEPREFIX/user.reg" 2>/dev/null; then
    clear_env "$_occ_cx"
  fi
done
# Black Ops III (Steam and EZZ/BOIII): route CoreAudio output to the player's
# chosen macOS output device (BO3_AUDIO_DEVICE) or live macOS Default Output
# (Automatic), mirrored via __CX_UNIX_* for Steam/launcher child processes,
# and clear stale winecfg DefaultOutput/DefaultVoiceOutput pins. Non-BO3 titles
# clear BO3 audio env vars so a BO3-pinned interface never leaks across games.
if [ "$t" = t7 ] || { [ "$t" = steam ] && [ "${s_id:-}" = bo3 ]; }; then
  _bo3_audio_uid=${BO3_AUDIO_DEVICE:-}
  _bo3_audio_uid=${_bo3_audio_uid//$'\r'/}
  _bo3_audio_uid=${_bo3_audio_uid//$'\n'/}
  _bo3_audio_low=$(printf '%s' "$_bo3_audio_uid" | tr '[:upper:]' '[:lower:]')
  if [ -n "$_bo3_audio_uid" ] && [ "$_bo3_audio_low" != auto ] && [ "$_bo3_audio_low" != default ]; then
    export SIL_AUDIO_OUTPUT_UID="$_bo3_audio_uid"
    unset SIL_AUDIO_FOLLOW_DEFAULT
    set_env __CX_UNIX_SIL_AUDIO_OUTPUT_UID "$_bo3_audio_uid"
    clear_env __CX_UNIX_SIL_AUDIO_FOLLOW_DEFAULT
  else
    unset SIL_AUDIO_OUTPUT_UID
    export SIL_AUDIO_FOLLOW_DEFAULT=1
    clear_env __CX_UNIX_SIL_AUDIO_OUTPUT_UID
    set_env __CX_UNIX_SIL_AUDIO_FOLLOW_DEFAULT 1
  fi
  reg delete 'HKCU\Software\Wine\Drivers\winecoreaudio.drv' /v DefaultOutput /f
  reg delete 'HKCU\Software\Wine\Drivers\winecoreaudio.drv' /v DefaultVoiceOutput /f
else
  unset SIL_AUDIO_OUTPUT_UID SIL_AUDIO_FOLLOW_DEFAULT
  clear_env __CX_UNIX_SIL_AUDIO_OUTPUT_UID
  clear_env __CX_UNIX_SIL_AUDIO_FOLLOW_DEFAULT
fi
# 64-bit Rosetta hardware execution breakpoint emulation (ntdll.so SIL_HWBP64=1,
# zero guest memory writes via PROT_READ NX + near-slab shadow basic blocks):
# required by Arxan's DR0-DR3 Demonware sign-in path in Advanced Warfare MP
# (Steam s1_mp64_ship.exe and S1X Client s1x.exe) and Ghosts MP (Steam
# iw6mp64_ship.exe and IW6X iw6x.exe). Promote via __CX_UNIX_SIL_HWBP64 in
# HKCU\Environment so launcher-spawned children (CB Launcher -> s1x.exe /
# iw6x.exe) inherit it, and clear on non-HWBP games or explicit opt-outs.
sil_hwbp64_active=0
if [ "${SIL_HWBP64:-1}" != 0 ]; then
  case "$t:${s_id:-}:${s_part:-}" in
    steam:aw:mp)     [ "${AW_HWBP64:-1}" != 0 ]  && sil_hwbp64_active=1 ;;
    steam:ghosts:mp) [ "${IW6_HWBP64:-1}" != 0 ] && sil_hwbp64_active=1 ;;
  esac
fi
if [ "$sil_hwbp64_active" = 1 ]; then
  set_env SIL_HWBP64 1
  set_env __CX_UNIX_SIL_HWBP64 1
else
  if [ "${SIL_HWBP64:-}" = 1 ]; then unset SIL_HWBP64; fi
  if [ -n "${__CX_UNIX_SIL_HWBP64:-}" ] ||
     grep -qE '^"(__CX_UNIX_)?SIL_HWBP64"=' "$WINEPREFIX/user.reg" 2>/dev/null; then
    clear_env __CX_UNIX_SIL_HWBP64
    reg delete 'HKCU\Environment' /v SIL_HWBP64 /f
  fi
fi
sync_ds4_cx_env

# Return 0 iff <file> is a 64-bit Windows PE binary (PE32+ x86-64 or ARM64).
pe_is_64bit() {
  local f=${1:-} sz o hdr
  [ -f "$f" ] && [ -r "$f" ] && [ -s "$f" ] || return 1
  sz=$(stat -f %z "$f" 2>/dev/null) || return 1
  [ "${sz:-0}" -ge 64 ] || return 1
  [ "$(od -An -t x1 -N 2 "$f" 2>/dev/null | tr -d ' \n')" = "4d5a" ] || return 1
  o=$(od -An -t u4 -j 60 -N 4 "$f" 2>/dev/null | tr -d ' \n')
  [[ "$o" =~ ^[0-9]+$ ]] && [ $((10#$o + 6)) -le "$sz" ] || return 1
  hdr=$(od -An -t x1 -j $((10#$o)) -N 6 "$f" 2>/dev/null | tr -d ' \n')
  [ "$hdr" = "504500006486" ] || [ "$hdr" = "5045000064aa" ]
}

if [ "${X87:-1}" = 1 ] && [ -x "$engine/bin/x87sidecar" ]; then
  # Through payload/x87/x87-bundle (tools/x87-bundle.c) when the Game Mode
  # bundle is in use: Wine starts these programs under the sidecar from a bare
  # link of its loader, so they had no Game Mode and macOS would not make them
  # the active app (the menu bar stayed over the game until a click); the
  # shim hands the sidecar the bundle's copy of the loader instead
  if [ -x "$kit/payload/x87/x87-bundle" ] && [ -n "${WINELOADER:-}" ]; then
    # Stage x87-bundle into $engine/bin so user.reg never records a transient
    # AppTranslocation path if Siliconium.app is opened directly from Downloads.
    x87_bundle_path="$engine/bin/x87-bundle"
    if [ ! -x "$x87_bundle_path" ] || ! cmp -s "$kit/payload/x87/x87-bundle" "$x87_bundle_path" 2>/dev/null; then
      x87_bundle_tmp=$(mktemp "$engine/bin/.x87-bundle.XXXXXX" 2>/dev/null || true)
      if [ -n "$x87_bundle_tmp" ] && cp -p "$kit/payload/x87/x87-bundle" "$x87_bundle_tmp" 2>/dev/null; then
        xattr -d com.apple.quarantine "$x87_bundle_tmp" 2>/dev/null || true
        chmod 755 "$x87_bundle_tmp" 2>/dev/null || true
        mv -f "$x87_bundle_tmp" "$x87_bundle_path" 2>/dev/null || { rm -f "$x87_bundle_tmp"; x87_bundle_path="$kit/payload/x87/x87-bundle"; }
      else
        rm -f "${x87_bundle_tmp:-}" 2>/dev/null || true
        x87_bundle_path="$kit/payload/x87/x87-bundle"
      fi
    fi
    set_env X87_SIDECAR_PATH "$x87_bundle_path"
    set_env SIL_X87_SIDECAR "$engine/bin/x87sidecar"
  else
    set_env X87_SIDECAR_PATH "$engine/bin/x87sidecar"
  fi
  # Plutonium's games, the campaign's t6sp.exe (it crashed under an older
  # sidecar; with x87sidecar 1.9 it runs, and is CPU-bound without it),
  # Modern Warfare 3's iw5mp.exe and 32-bit Modern Warfare 2's iw4x.exe.
  # Never attach x87sidecar to 64-bit PE32+ binaries (e.g. x86-64 iw4x.exe):
  # they execute native SSE2 via Rosetta and x87 cache resets add hitches,
  # while WINELOADER's Siliconium Game.app bundle keeps macOS Game Mode active.
  if [ "$t" = steam ]; then
    x87_list="t6sp.exe:$steam_x87_programs"
    # 32-bit retail/offline MW2 & MW3 (or mixed-case 32-bit exes) also run under x87sidecar
    if [ "${s_api:-}" = gl ] || [ "${s_api:-}" = d3d9 ] || [ "${s_api:-}" = d3d11 ]; then
      if [ -z "${dir:-}" ] || ! pe_is_64bit "$dir/$s_exe"; then
        case ":$x87_list:" in *":$s_exe:"*) ;; *) x87_list="$x87_list:$s_exe" ;; esac
      fi
    fi
    set_env X87_SIDECAR_PROGRAMS "$x87_list"
  else
    x87_list="plutonium-bootstrapper-win32.exe:t6sp.exe:iw5mp.exe"
    if [ "$t" != iw4 ] || [ -z "${dir:-}" ] || ! pe_is_64bit "$dir/iw4x.exe"; then
      x87_list="$x87_list:iw4x.exe"
    fi
    if [ "$t" != iw4 ] || [ -z "${dir:-}" ] || ! pe_is_64bit "$dir/iw4x-sp.exe"; then
      x87_list="$x87_list:iw4x-sp.exe"
    fi
    set_env X87_SIDECAR_PROGRAMS "$x87_list"
  fi
else
  # X87=0: Rosetta's own x87 emulation (exact, if slower)
  clear_env X87_SIDECAR_PATH; clear_env X87_SIDECAR_PROGRAMS; clear_env SIL_X87_SIDECAR
fi
if on EXEC_ON_DEMAND; then clear_env BO_EXEC_ON_DEMAND; else set_env BO_EXEC_ON_DEMAND 0; fi
# Black Ops 1 (DXVK): background pipeline compilation and a persistent
# pipeline list; MoltenVK's translated shaders are kept by the engine's shim.
# Our DXVK also compiles in the background during BO1's one-frame shader
# warming pass (it reads the game's warming flag), so warming only queues.
dxvk_cache="$home/cache"
if [ "$t" = iw5 ] || [ "$t" = iw4 ] || [ "$t" = steam ]; then
  # Both Modern Warfare clients use the patched D3D9 renderer. The shader
  # warming flag and wait in that renderer are specific to Black Ops.
  shader_settings=BO1
  dxvk_config_dir="$dxvk_cache/$t"
  if [ "$t" = iw5 ]; then
    shader_settings=IW5
    # Plutonium runs both BO1 and MW3 as plutonium-bootstrapper-win32.exe.
    # Keep MW3's pipeline list separate from the BO1 list we ship and merge.
    dxvk_cache="$dxvk_config_dir"
  elif [ "$t" = steam ]; then
    # Steam Library / Your Own Game Files: each game its own pipeline list and settings
    shader_settings=STEAM
    steam_cache_tag="steam-$s_id"
    [ "${s_client:-}" = own ] && steam_cache_tag="own-$s_id"
    dxvk_config_dir="$dxvk_cache/$steam_cache_tag"
    dxvk_cache="$dxvk_config_dir"
  fi
  mkdir -p "$dxvk_config_dir" || die "Could not create the $game graphics cache directory."
  dxvk_config="$dxvk_config_dir/dxvk.conf"
  {
    printf '%s\n' 'd3d9.numBackBuffers = 2' 'd3d9.maxFrameLatency = 1' "dxvk.numCompilerThreads = $dxvk_threads" "dxvk.numAsyncThreads = $dxvk_threads"
    if [ "$maxfps" != 0 ]; then printf 'd3d9.maxFrameRate = %s\n' "$maxfps"; fi
  } > "$dxvk_config" || die "Could not write the $game graphics configuration."
  set_env DXVK_CONFIG_FILE "Z:${dxvk_config//\//\\}"
  # IW4X: compile every missing pipeline in the background, even for a render
  # target bound for the first time this frame (DXVK_ASYNC=2). Its new areas
  # and effects otherwise compile on the render thread for the first frames
  # and freeze the game; with 2 they are queued and appear a frame later.
  if on "${shader_settings}_ASYNC"; then
    if [ "$t" = iw4 ]; then set_env DXVK_ASYNC "${IW4_ASYNC_LEVEL:-2}"
    elif [ "$t" = steam ]; then set_env DXVK_ASYNC "${STEAM_ASYNC_LEVEL:-$s_async}"
    else set_env DXVK_ASYNC "${IW5_ASYNC_LEVEL:-1}"; fi
  else set_env DXVK_ASYNC 0; fi
  set_env DXVK_WARM_ASYNC 0; set_env DXVK_WARM_WAIT 0
  # Black Ops on Steam: its BlackOps.exe is the executable Plutonium runs (the
  # warming tag our DXVK reads is at the same address), so its one-frame
  # shader warming pass compiles in the background and the load screen waits
  # for it, as with Plutonium (BO1_WARM=0: off)
  if { [ "$t:${s_exe:-}" = steam:BlackOps.exe ] || [ "$t:${s_exe:-}" = steam:BlackOpsMP.exe ]; } && on BO1_WARM; then
    clear_env DXVK_WARM_ASYNC; clear_env DXVK_WARM_WAIT
  fi
  if on "${shader_settings}_SHADER_CACHE"; then clear_env MVKCACHE_OFF; clear_env DXVK_STATE_CACHE
  else set_env MVKCACHE_OFF 1; set_env DXVK_STATE_CACHE 0; fi
  if on "${shader_settings}_METAL_PARALLEL"; then set_env MVK_CONFIG_SHOULD_MAXIMIZE_CONCURRENT_COMPILATION 1
  else clear_env MVK_CONFIG_SHOULD_MAXIMIZE_CONCURRENT_COMPILATION; fi
else
  # Plutonium can build a fresh environment from the registry for its child.
  # Drop the managed Modern Warfare config before starting another game.
  registry_cache_path="Z:${dxvk_cache//\//\\\\}"
  if grep -Fq -e "\"DXVK_CONFIG_FILE\"=\"${registry_cache_path}\\\\iw4\\\\dxvk.conf\"" \
               -e "\"DXVK_CONFIG_FILE\"=\"${registry_cache_path}\\\\iw5\\\\dxvk.conf\"" "$WINEPREFIX/user.reg" 2>/dev/null; then
    reg delete 'HKCU\Environment' /v DXVK_CONFIG_FILE /f
  fi
  # BO1 runs inside Plutonium's bootstrapper, where DXVK's warming-flag
  # detection (a fixed address in t5sp.exe) never matches: the warming pass
  # compiled on the render thread, so the first visit to a multiplayer map
  # took a minute and new effects hitched (and crackled the audio). Compile
  # every missing pipeline in the background instead, as for IW4X
  # (DXVK_ASYNC=2); the map's pipelines queue while it loads and a new effect
  # appears a frame later instead of stopping the frame that draws it.
  # T5 had gone back to 1 (with 2 and a cold MoltenVK cache on a fresh engine,
  # new in-game materials stayed black until their pipeline finished). Measured
  # again 2026-11-23 on maps never loaded before (warm engine): with 1 the
  # render thread compiled every pipeline of a newly bound render target, so a
  # new multiplayer map loaded in 38 s and froze 0.4-1 s in play and on the
  # class menu; with 2: 12 s, worst frame 56-69 ms in Multiplayer, Zombies and
  # the campaign, every material drawn from the first frames. Both T4 and T5
  # use 2; BO1_ASYNC_LEVEL / WAW_ASYNC_LEVEL=1 bring back the render-thread
  # compiles.
  if on BO1_ASYNC; then
    if [ "$t" = t4 ]; then set_env DXVK_ASYNC "${WAW_ASYNC_LEVEL:-2}"; else set_env DXVK_ASYNC "${BO1_ASYNC_LEVEL:-2}"; fi
    clear_env DXVK_WARM_ASYNC
  else set_env DXVK_ASYNC 0; set_env DXVK_WARM_ASYNC 0; fi
  if on BO1_WARM; then clear_env DXVK_WARM_WAIT; else set_env DXVK_WARM_WAIT 0; fi
  # Let Metal compile on every core at once (by default macOS runs only a few
  # shader compilations at a time, and BO1's first shader warming took minutes),
  # and skip MoltenVK's timing of every call.
  if on BO1_METAL_PARALLEL; then set_env MVK_CONFIG_SHOULD_MAXIMIZE_CONCURRENT_COMPILATION 1
  else clear_env MVK_CONFIG_SHOULD_MAXIMIZE_CONCURRENT_COMPILATION; fi
  if on BO1_SHADER_CACHE; then clear_env MVKCACHE_OFF; clear_env DXVK_STATE_CACHE
  else set_env MVKCACHE_OFF 1; set_env DXVK_STATE_CACHE 0; fi
fi
set_env MVK_CONFIG_PERFORMANCE_TRACKING 0
# Silence MoltenVK info extension spam (360+ lines per VkInstance) and DXVK
# info log file creation by default; explicit caller overrides still win.
set_env MVK_CONFIG_LOG_LEVEL "${MVK_CONFIG_LOG_LEVEL:-1}"
set_env DXVK_LOG_LEVEL "${DXVK_LOG_LEVEL:-none}"
# Never leak BO1 MP's DXVK_T5MP_WARM into other Plutonium / Steam / IW games.
if [ "$t" != t5 ] && grep -q '^"DXVK_T5MP_WARM"=' "$WINEPREFIX/user.reg" 2>/dev/null; then
  clear_env DXVK_T5MP_WARM
fi
mtld3d_cfg=
mtld3d_init_config() {
  local mtld3d_logs mtld3d_fps mtld3d_lat mtld3d_scale
  mtld3d_logs="$home/logs/mtld3d"
  mkdir -p "$mtld3d_logs" 2>/dev/null || true
  mtld3d_fps=${maxfps:-0}
  if [ "${m_mod:-none}" = cod1plus ]; then mtld3d_fps=0; fi
  mtld3d_lat=${MTLD3D_MAX_LATENCY:-1}
  # At >90 Hz or uncapped (matching DXMT's >90 Hz gpu_depth=2 overlap rule),
  # allow 2 frames in flight so FrameSignal::wait on addPresentedHandler never
  # stalls CPU+Rosetta+encoder across a high-Hz VBlank boundary. World at War
  # always needs 2 frames in flight for its ~1700-2100 draws/frame even <=90 Hz.
  if [ -z "${MTLD3D_MAX_LATENCY:-}" ]; then
    if [ "$t" = t4 ] || { [ "$t" = steam ] && [ "${s_id:-}" = waw ]; } ||
       [ "$mtld3d_fps" -eq 0 ] 2>/dev/null || [ "$mtld3d_fps" -gt 90 ] 2>/dev/null; then
      mtld3d_lat=2
    fi
  fi
  mtld3d_cfg="log.dir=\"Z:${mtld3d_logs//\//\\}\";present.maxFps=$mtld3d_fps;present.maxFrameLatency=$mtld3d_lat;color.hdr.enable=false;query.eventImmediate=true"
  # WaW and BO1 (Treyarch T4/T5 engine) poll occlusion queries with
  # D3DGETDATA_FLUSH (sun flares, spotlights, fire); answering immediately avoids
  # mid-frame Metal command-buffer flushes and periodic sawtooth frame spikes.
  # Because mtld3d stubs GetData(FLUSH) to 0xFFFFFFFF (fully visible) when true,
  # keep it off by default on IW3/IW4/IW5 daytime sun-flare titles (already flat
  # 160 FPS without it) while honoring explicit MTLD3D_QUERY_FLUSH_IMM=1/0.
  if [ "${MTLD3D_QUERY_FLUSH_IMM:-}" = 1 ]; then
    mtld3d_cfg+=";query.flushImmediate=true"
  elif [ "${MTLD3D_QUERY_FLUSH_IMM:-}" != 0 ] &&
       { [ "$t" = t4 ] || [ "$t" = t5 ] || { [ "$t" = steam ] && { [ "${s_id:-}" = waw ] || [ "${s_id:-}" = bo1 ]; }; }; }; then
    mtld3d_cfg+=";query.flushImmediate=true"
  fi
  if [ "$t" = iw5 ]; then
    on IW5_SHADER_CACHE || mtld3d_cfg+=";shaderCache.enable=false"
    on IW5_ASYNC || mtld3d_cfg+=";shader.asyncCompile=false"
  elif [ "$t" = steam ]; then
    on STEAM_SHADER_CACHE || mtld3d_cfg+=";shaderCache.enable=false"
    on STEAM_ASYNC || mtld3d_cfg+=";shader.asyncCompile=false"
  else
    on BO1_SHADER_CACHE || mtld3d_cfg+=";shaderCache.enable=false"
    on BO1_ASYNC || mtld3d_cfg+=";shader.asyncCompile=false"
  fi
  # Optional MetalFX spatial scaling (METALFX_SCALE in [0.5, 0.99], default native 1.0).
  if [ -n "${METALFX_SCALE:-}" ]; then
    mtld3d_scale=$(awk -v s="$METALFX_SCALE" 'BEGIN { if (s >= 0.5 && s < 0.99) printf "%.2f", s }')
    [ -n "$mtld3d_scale" ] && mtld3d_cfg+=";render.scale=$mtld3d_scale"
  fi
  [ -n "${MTLD3D_EXTRA:-}" ] && mtld3d_cfg+=";$MTLD3D_EXTRA"
  set_env MTLD3D_CONFIG "$mtld3d_cfg"
  set_env RUST_LOG "${RUST_LOG:-mtld3d=warn}"
}
if [ "$mtld3d_active" = 1 ]; then
  mtld3d_init_config
else
  grep -q '^"MTLD3D_CONFIG"=' "$WINEPREFIX/user.reg" 2>/dev/null && clear_env MTLD3D_CONFIG
  grep -q '^"RUST_LOG"=' "$WINEPREFIX/user.reg" 2>/dev/null && clear_env RUST_LOG
fi
bo1_cache="$home/cache/bo1"
bo1_mp_cache="$home/cache/bo1-mp"
t4_cache="$home/cache/t4"
if [ "$t:$mode" = t5:mp ]; then
  mkdir -p "$bo1_mp_cache" || die "Could not create the Black Ops Multiplayer graphics cache directory."
  dxvk_cache="$bo1_mp_cache"
elif [ "$t" = t5 ]; then
  mkdir -p "$bo1_cache" || die "Could not create the Black Ops graphics cache directory."
  dxvk_cache="$bo1_cache"
elif [ "$t" = t4 ]; then
  mkdir -p "$t4_cache" || die "Could not create the World at War graphics cache directory."
  dxvk_cache="$t4_cache"
fi
set_env DXVK_STATE_CACHE_PATH "Z:${dxvk_cache//\//\\}"
# Keep every D3D9 game's MoltenVK shader cache isolated so games never share or
# bloat one another's pipeline shards (T4 WaW, T5 BO1 SP/ZM, T5 MP, IW4X, IW5).
iw4_mvk_cache="$home/cache/iw4/mvkcache.bin"
iw5_mvk_cache="$home/cache/iw5/mvkcache.bin"
bo1_mvk_cache="$bo1_cache/mvkcache.bin"
bo1_mp_mvk_cache="$bo1_mp_cache/mvkcache.bin"
t4_mvk_cache="$t4_cache/mvkcache.bin"
if [ "$t" = iw4 ]; then
  set_env MVKCACHE_FILE "${MVKCACHE_FILE:-$iw4_mvk_cache}"
elif [ "$t:$mode" = iw5:mp ]; then
  set_env MVKCACHE_FILE "${MVKCACHE_FILE:-$iw5_mvk_cache}"
elif [ "$t:$mode" = t5:mp ]; then
  set_env MVKCACHE_FILE "${MVKCACHE_FILE:-$bo1_mp_mvk_cache}"
elif [ "$t" = t5 ]; then
  set_env MVKCACHE_FILE "${MVKCACHE_FILE:-$bo1_mvk_cache}"
elif [ "$t" = t4 ]; then
  set_env MVKCACHE_FILE "${MVKCACHE_FILE:-$t4_mvk_cache}"
elif [ "$t" = steam ]; then
  # Black Ops Multiplayer keeps its own, as with Plutonium (bo1-mp)
  if [ "${s_exe:-}" = BlackOpsMP.exe ]; then mkdir -p "$home/cache/$steam_cache_tag/mp"; set_env MVKCACHE_FILE "${MVKCACHE_FILE:-$home/cache/$steam_cache_tag/mp/mvkcache.bin}"
  else set_env MVKCACHE_FILE "${MVKCACHE_FILE:-$home/cache/$steam_cache_tag/mvkcache.bin}"; fi
elif grep -Fxq -e "\"MVKCACHE_FILE\"=\"$iw4_mvk_cache\"" \
                -e "\"MVKCACHE_FILE\"=\"$iw5_mvk_cache\"" \
                -e "\"MVKCACHE_FILE\"=\"$bo1_mvk_cache\"" \
                -e "\"MVKCACHE_FILE\"=\"$bo1_mp_mvk_cache\"" \
                -e "\"MVKCACHE_FILE\"=\"$t4_mvk_cache\"" "$WINEPREFIX/user.reg" 2>/dev/null; then
  reg delete 'HKCU\Environment' /v MVKCACHE_FILE /f
fi
# Black Ops III (BOIII and Steam BO3): always run at native desktop WindowSize
# (using BO3's own ResolutionPercent for crisp native-resolution HUD/menus;
# DXMT's swapchain-level metalSpatialUpscaleFactor zooms/clips 1x fullscreen
# menus and supersamples to 3413x1920 after Cmd+Tab or display-mode changes).
# Advanced/dev callers can still set DXMT_UPSCALE_FACTOR explicitly.
bo3_win_w=${dw:-} bo3_win_h=${dh:-} bo3_metalfx_active=0
export SIL_BO3_WIN_W="$bo3_win_w" SIL_BO3_WIN_H="$bo3_win_h" SIL_BO3_METALFX="$bo3_metalfx_active"
if { [ "$t" = steam ] && { [ -z "${s_client:-}" ] || [ "${s_client:-}" = own ]; }; } || [ "$t" = bnet ]; then
  # Settings exposes shared DXMT toggles (BO2_ASYNC / BO2_FRAME_PACING) as
  # fallbackKey across Steam Library, Your Own Game Files, and Battle.net:
  # let Ghosts, AW, IW, WWII, MWR, MW2R, and BO4 inherit them when no
  # per-title override is set in settings.conf.
  : "${IW6_ASYNC:=${BO2_ASYNC:-1}}" "${IW6_FRAME_PACING:=${BO2_FRAME_PACING:-1}}"
  : "${AW_ASYNC:=${BO2_ASYNC:-1}}"  "${AW_FRAME_PACING:=${BO2_FRAME_PACING:-1}}"
  : "${IW7_ASYNC:=${BO2_ASYNC:-1}}" "${IW7_FRAME_PACING:=${BO2_FRAME_PACING:-1}}"
  : "${WW2_ASYNC:=${BO2_ASYNC:-1}}" "${WW2_FRAME_PACING:=${BO2_FRAME_PACING:-1}}"
  : "${H1_ASYNC:=${BO2_ASYNC:-1}}"  "${H1_FRAME_PACING:=${BO2_FRAME_PACING:-1}}"
  : "${H2_ASYNC:=${BO2_ASYNC:-1}}"  "${H2_FRAME_PACING:=${BO2_FRAME_PACING:-1}}"
  : "${BO4_ASYNC:=${BO2_ASYNC:-1}}" "${BO4_FRAME_PACING:=${BO2_FRAME_PACING:-1}}"
fi
set_env DXMT_CONFIG "$(dxmt_config BO2 "$maxfps")"
if [ "$t" = steam ] && [ "$s_kind" = iw6 ]; then
  steam_ids=; on IW6_GPU_ID && steam_ids="dxgi.customVendorId=1002;dxgi.customDeviceId=67df;"
  iw6_dxmt_cap=${IW6_MAXFPS:-$maxfps}
  [ "${s_client:-}" = iw6x ] && iw6_dxmt_cap=${IW6X_MAXFPS:-$maxfps}
  set_env DXMT_CONFIG "$steam_ids$(dxmt_config IW6 "$iw6_dxmt_cap")"
fi
# Advanced Warfare: DXMT's defaults (async pipelines, pacing at the refresh
# rate) without Ghosts' AMD GPU id; AW_ASYNC / AW_FRAME_PACING=0 turn them off
[ "$t" = steam ] && [ "${s_kind:-}" = s1 ] && set_env DXMT_CONFIG "$(dxmt_config AW "$maxfps")"
# Infinite Warfare: the same defaults under its own switches (IW7_ASYNC /
# IW7_FRAME_PACING=0), no GPU id change (it reads the Apple GPU as is)
[ "$t" = steam ] && [ "${s_kind:-}" = iw7 ] && set_env DXMT_CONFIG "$(dxmt_config IW7 "$maxfps")"
# WWII: the same defaults under its own switches (WW2_ASYNC /
# WW2_FRAME_PACING=0), no GPU id change
[ "$t" = steam ] && [ "${s_kind:-}" = s2 ] && set_env DXMT_CONFIG "$(dxmt_config WW2 "$maxfps")"
# Modern Warfare Remastered & Horizon MW (h1) and MW2 Remastered (h2): DXMT defaults
[ "$t" = steam ] && [ "${s_kind:-}" = h1 ] && set_env DXMT_CONFIG "$(dxmt_config H1 "$maxfps")"
[ "$t" = steam ] && [ "${s_kind:-}" = h2 ] && set_env DXMT_CONFIG "$(dxmt_config H2 "$maxfps")"
# The Battle.net section's games: DXMT's defaults under their own switches
# (Black Ops 4: BO4_ASYNC / BO4_FRAME_PACING=0 turn them off)
[ "$t" = bnet ] && set_env DXMT_CONFIG "$(dxmt_config "$b_dxmt" "$maxfps")"
# IW7-Mod's Metal folder = Steam's Infinite Warfare's (DXMT keeps Metal's
# compiled shaders in dxmt/<executable>/com.apple.metal and has no setting for
# it): a link, made once; translations IW7-Mod had made on its own are merged
# into Steam's game's databases first (insert or ignore: same keys, same
# shaders)
iw7_shared_metal() {   # <DXMT's cache folder>
  local dxmt=$1 shared own db
  case "$dxmt" in /?*/dxmt) ;; *) return 0 ;; esac
  shared="$dxmt/iw7_ship.exe" own="$dxmt/$s_exe"
  mkdir -p "$shared/com.apple.metal" "$own" || return 0
  [ -L "$own/com.apple.metal" ] && return 0
  for db in "$own"/shaders_*.db "$own"/airconv-aw5/shaders_*.db; do
    [ -f "$db" ] || continue
    mkdir -p "$(dirname "$shared/${db#"$own"/}")" || continue
    /usr/bin/sqlite3 "$shared/${db#"$own"/}" "attach '$db' as s; create table if not exists main.cache_18 (key BLOB PRIMARY KEY, value BLOB NOT NULL); insert or ignore into main.cache_18 select key, value from s.cache_18;" 2>/dev/null || true
  done
  rm -rf "$own/com.apple.metal" && ln -s "$shared/com.apple.metal" "$own/com.apple.metal"
}
# Black Ops II (Steam, standalone and T6SP-Mod): the shader caches of Plutonium's BO2. DXMT keeps one
# per executable (dxmt/<exe>/ in the user cache folder: shaders_*.db, the
# translated shaders, and com.apple.metal, Metal's compiled ones), so Steam's
# t6sp/t6mp/t6zm started cold although they draw the same shaders (620 of
# t6mp's first 851 keys were already in Plutonium's): a 1.1 s freeze at the
# first shot and textures black for a moment. DXMT_SHADER_CACHE_PATH moves the
# database; Metal's folder has no setting, so it becomes a link. Steam's own
# entries are merged in once. BO2_SHARED_CACHE=0 keeps them apart.
bo2_cache_exe=
if [ "$t" = t6s ]; then bo2_cache_exe=t6sp.exe
elif [ "$t" = steam ] && [ "${s_kind:-}" = t6 ]; then bo2_cache_exe=$s_exe; fi
if [ -n "$bo2_cache_exe" ]; then
  . "$kit/tools/bo2-cache.sh"
  user_cache=$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null || true)
  dxmt_cache="${user_cache%/}/dxmt"
  if ! on BO2_SHARED_CACHE; then
    case "$dxmt_cache" in /?*/dxmt) bo2_restore_cache "$dxmt_cache" "$bo2_cache_exe" ;; esac
  fi
fi
if [ -n "$bo2_cache_exe" ] && on BO2_SHARED_CACHE; then
  if bo2_share_cache "$dxmt_cache" "$bo2_cache_exe"; then
    set_env DXMT_SHADER_CACHE_PATH "$dxmt_cache/plutonium-bootstrapper-win32.exe"
  else
    printf '%s\n' "Siliconium: could not share the BO2 shader cache. Using the client's cache." >&2
    clear_env DXMT_SHADER_CACHE_PATH
  fi
# Advanced Warfare with Siliconium's tessellation-fixed DXMT translator (now unified
# in the engine's winemetal.so): keep its airconv-aw5 shader database so warm caches
# stay hot and never reload stale pre-fix shaders from the default root folder.
elif [ "$t" = steam ] && [ "${s_kind:-}" = s1 ] && { [ -f "${AW_DXMT_DIR:-/nonexistent}/x86_64-unix/winemetal.so" ] ||
     { on AW_DXMT_FIX && [ "${DXMT_LATENCY_FIX:-1}" != 0 ] && [ "${WINEMETAL_FIX:-1}" != 0 ]; }; }; then
  aw_cache="$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)dxmt/$s_exe/airconv-aw5"
  # a whole DXMT build under test (AW_DXMT_DIR): its own database
  [ -f "${AW_DXMT_DIR:-/nonexistent}/x86_64-unix/winemetal.so" ] && aw_cache="${aw_cache%/*}/test-$(basename "$AW_DXMT_DIR")"
  if [ "${aw_cache#/}" != "$aw_cache" ] && mkdir -p "$aw_cache"; then set_env DXMT_SHADER_CACHE_PATH "$aw_cache"
  else clear_env DXMT_SHADER_CACHE_PATH; fi
# Infinite Warfare & IW7-Mod with the unified tessellation-fixed DXMT translator:
# share iw7_ship.exe/airconv-aw5 and Metal's compiled shaders so neither starts
# cold after the other was played (first cold "Preloading Shaders" ~3.5 min).
elif [ "$t" = steam ] && [ "${s_kind:-}" = iw7 ] && on IW7_DXMT_FIX &&
     [ "${DXMT_LATENCY_FIX:-1}" != 0 ] && [ "${WINEMETAL_FIX:-1}" != 0 ]; then
  iw_cache="$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)dxmt/iw7_ship.exe/airconv-aw5"
  if [ "${iw_cache#/}" != "$iw_cache" ] && mkdir -p "$iw_cache"; then set_env DXMT_SHADER_CACHE_PATH "$iw_cache"
  else clear_env DXMT_SHADER_CACHE_PATH; fi
  [ "$s_exe" = iw7_ship.exe ] || iw7_shared_metal "$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)dxmt"
# IW7-Mod on the engine's DXMT (IW7_DXMT_FIX=0): Steam's Infinite Warfare's
# engine-translator database and Metal folder, as above
elif [ "$t" = steam ] && [ "${s_kind:-}" = iw7 ] && [ "$s_exe" != iw7_ship.exe ]; then
  iw_cache="$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)dxmt/iw7_ship.exe"
  if [ "${iw_cache#/}" != "$iw_cache" ] && mkdir -p "$iw_cache"; then set_env DXMT_SHADER_CACHE_PATH "$iw_cache"
  else clear_env DXMT_SHADER_CACHE_PATH; fi
  iw7_shared_metal "$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)dxmt"
# Modern Warfare Remastered / Horizon MW (h1) and MW2 Remastered (h2, Offline &
# Battle.net) with Siliconium's tessellation-fixed DXMT: keep isolated
# airconv-aw5 shader caches
elif [ "$t" = steam ] && [ "${DXMT_LATENCY_FIX:-1}" != 0 ] && [ "${WINEMETAL_FIX:-1}" != 0 ] &&
     { { [ "${s_kind:-}" = h1 ] && on H1_DXMT_FIX; } || { [ "${s_kind:-}" = h2 ] && on H2_DXMT_FIX; }; }; then
  h_cache="$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)dxmt/$s_exe/airconv-aw5"
  if [ "${h_cache#/}" != "$h_cache" ] && mkdir -p "$h_cache"; then set_env DXMT_SHADER_CACHE_PATH "$h_cache"
  else clear_env DXMT_SHADER_CACHE_PATH; fi
elif [ "$t" = bnet ] && [ "${b_id:-}" = mw2r ] && on H2_DXMT_FIX &&
     [ "${DXMT_LATENCY_FIX:-1}" != 0 ] && [ "${WINEMETAL_FIX:-1}" != 0 ]; then
  h2_bnet_exe=$b_exe
  [ "${STEAM_MOD_MW2R:-none}" = h2mod ] && h2_bnet_exe=h2-mod.exe
  h_cache="$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)dxmt/$h2_bnet_exe/airconv-aw5"
  if [ "${h_cache#/}" != "$h_cache" ] && mkdir -p "$h_cache"; then set_env DXMT_SHADER_CACHE_PATH "$h_cache"
  else clear_env DXMT_SHADER_CACHE_PATH; fi
elif [ "$t" = bnet ]; then
  clear_env DXMT_SHADER_CACHE_PATH
# SIL_DXMT_SO=<winemetal.so> SIL_DXMT_CACHE=<absolute folder> (development
# only): a Steam Library Direct3D 11 game runs from a clone of the engine with
# that DXMT translator (see the Steam block) and its own translated-shader
# database; nothing changes unless both are set
elif [ "$t" = steam ] && [ -f "${SIL_DXMT_SO:-/nonexistent}" ] && case "${SIL_DXMT_CACHE:-}" in /?*) true ;; *) false ;; esac; then
  mkdir -p "$SIL_DXMT_CACHE" && set_env DXMT_SHADER_CACHE_PATH "$SIL_DXMT_CACHE"
elif [ "$t" = steam ] || [ "$t" = t6s ]; then
  clear_env DXMT_SHADER_CACHE_PATH
fi
# Enable DXMT MetalFX spatial swapchain only when DXMT_UPSCALE_FACTOR is
# explicitly set in (1.0, 2.0]; otherwise clear any stale registry entry.
if [ -n "${DXMT_UPSCALE_FACTOR:-}" ] &&
   [ -n "$(awk -v f="$DXMT_UPSCALE_FACTOR" 'BEGIN { if (f > 1.0 && f <= 2.0) print 1 }')" ]; then
  set_env DXMT_METALFX_SPATIAL_SWAPCHAIN 1
else
  { grep -q '^"DXMT_METALFX_SPATIAL_SWAPCHAIN"=' "$WINEPREFIX/user.reg" 2>/dev/null &&
    clear_env DXMT_METALFX_SPATIAL_SWAPCHAIN; }
fi
set_env CX_GRAPHICS_BACKEND dxmt
# Shared helpers for Steam Black Ops III (s_kind=t7) and BOIII (t=t7):
# share Metal's compiled shader cache across BlackOps3.exe and boiii*.exe,
# and register winegstreamer.dll in prefixes created before it existed.
bo3_shared_metal() {   # <DXMT's cache folder>
  local dxmt=$1 shared own a b exe
  case "$dxmt" in /?*/dxmt) ;; *) return 0 ;; esac
  shared="$dxmt/BlackOps3.exe/com.apple.metal"
  pgrep -f '[B]lackOps3\.exe|[b]oiii(-beta)?\.exe' > /dev/null && return 0
  for exe in boiii.exe boiii-beta.exe; do
    own="$dxmt/$exe/com.apple.metal"
    [ -L "$own" ] && continue
    mkdir -p "$dxmt/$exe" "$dxmt/BlackOps3.exe" || continue
    if [ -d "$own" ]; then
      a=$(du -sk "$own" 2>/dev/null | cut -f1) b=$(du -sk "$shared" 2>/dev/null | cut -f1)
      if [ "${a:-0}" -gt "${b:-0}" ]; then rm -rf "$shared" && mv "$own" "$shared" || continue
      else rm -rf "$own" || continue; fi
    fi
    mkdir -p "$shared" && ln -s "$shared" "$own"
  done
}
ensure_winegstreamer() {
  local sys="$WINEPREFIX/drive_c/windows"
  if [ ! -f "$sys/system32/winegstreamer.dll" ] && [ -f "$engine/lib/wine/x86_64-windows/winegstreamer.dll" ]; then
    cp "$engine/lib/wine/x86_64-windows/winegstreamer.dll" "$sys/system32/"
    cp "$engine/lib/wine/i386-windows/winegstreamer.dll" "$sys/syswow64/" 2>/dev/null || true
    env -u WINELOADER "$plain_wine" regsvr32 /s winegstreamer.dll > /dev/null 2>&1 || true
    env -u WINELOADER "$plain_wine" 'C:\windows\syswow64\regsvr32.exe' /s winegstreamer.dll > /dev/null 2>&1 || true
  fi
}
for v in MTL_HUD_ENABLED MVKCACHE_FPS MVKCACHE_LOG BO_STATS BO_DRLOG; do
  if [ -n "${!v:-}" ]; then set_env "$v" "${!v}"; else clear_env "$v"; fi
done
# Settings of older setups' engines (prefixes imported from them): unused here.
for v in WINE_ROSETTA_CALL_WORKAROUND WINE_ROSETTA_EXEC_BREAKPOINTS WINE_ROSETTA_LAZY_EXEC \
         WINE_ROSETTA_WOW64_BREAKPOINTS WINE_SOCK_FASTPATH WINE_X87_SIDECAR; do
  grep -q "^\"$v\"=" "$WINEPREFIX/user.reg" 2>/dev/null && clear_env "$v"
done

# --- Wine settings -------------------------------------------------------------
bootstrapper='HKCU\Software\Wine\AppDefaults\plutonium-bootstrapper-win32.exe'
# World at War's native XAudio2_0 override on plutonium-bootstrapper-win32.exe
# is ignored by Black Ops / BO2 (which load xaudio2_7) and MW3 (Miles), so keep
# it across non-T4 launches (allowing Plutonium Online -> T4 to retain native
# audio) and only remove it when WAW_XAUDIO=0.
if ! on WAW_XAUDIO && { grep -q '"xaudio2_0"="native"' "$WINEPREFIX/user.reg" 2>/dev/null || [ "${prewarm_active:-0}" = 1 ]; }; then
  reg delete "$bootstrapper\\DllOverrides" /v xaudio2_0 /f
fi
# Direct3D is DXVK's (9) or DXMT's (11); wined3d only backs DirectDraw, where
# BO1 reads its video memory (no3d reports 128 MB and caps textures to it).
reg add "$bootstrapper\\Direct3D" /v renderer /d no3d /f
if on BO1_VIDMEM; then reg add "$bootstrapper\\Direct3D" /v VideoMemorySize /d 4096 /f
else reg delete "$bootstrapper\\Direct3D" /v VideoMemorySize /f; fi
# Fullscreen without capturing the display (owner's choice, 2026-11-24): a
# captured display could not be recorded, showed black behind a windowed game
# and made Cmd-Tab slower. The games still start in real fullscreen (their
# configs below) at the held mode, through the window compositor.
# (CAPTURE_DISPLAY=2: capture as before, kept for A/B tests only)
if [ "${CAPTURE_DISPLAY:-0}" = 2 ]; then
  reg add 'HKCU\Software\Wine\Mac Driver' /v CaptureDisplaysForFullscreen /d y /f
  reg add "$bootstrapper\\Mac Driver" /v CaptureDisplaysForFullscreen /d y /f
else
  reg add 'HKCU\Software\Wine\Mac Driver' /v CaptureDisplaysForFullscreen /d n /f
  reg add "$bootstrapper\\Mac Driver" /v CaptureDisplaysForFullscreen /d n /f
fi
if [ "$t" = iw5 ]; then
  for exe in iw5mp.exe iw5sp.exe; do
    if [ "${CAPTURE_DISPLAY:-0}" = 2 ]; then reg add "HKCU\\Software\\Wine\\AppDefaults\\$exe\\Mac Driver" /v CaptureDisplaysForFullscreen /d y /f
    else reg add "HKCU\\Software\\Wine\\AppDefaults\\$exe\\Mac Driver" /v CaptureDisplaysForFullscreen /d n /f; fi
  done
fi
if [ "$t" = iw4 ]; then
  for exe in iw4x.exe iw4x-sp.exe iw4sp.exe; do
    if [ "${CAPTURE_DISPLAY:-0}" = 2 ]; then reg add "HKCU\\Software\\Wine\\AppDefaults\\$exe\\Mac Driver" /v CaptureDisplaysForFullscreen /d y /f
    else reg add "HKCU\\Software\\Wine\\AppDefaults\\$exe\\Mac Driver" /v CaptureDisplaysForFullscreen /d n /f; fi
  done
fi
# The Plutonium launcher's window is drawn with OpenGL.
reg add 'HKCU\Software\Wine\AppDefaults\plutonium-launcher-win32.exe\Direct3D' /v renderer /d gl /f
# (Each launch branch flushes the combined registry queue once right before
# starting Wine, avoiding redundant cold regedit + wineserver -w round trips.)

# --- macOS input ----------------------------------------------------------------
# Holding a key (W, A, S, D…) would open macOS's accent menu in the game's window:
# turn press-and-hold off for Wine's process only.
defaults write com.codeweavers.CrossOver.wineloader ApplePressAndHoldEnabled -bool false 2>/dev/null

# --- File pickers ---------------------------------------------------------------
# Wine's file dialogs (Plutonium's "Browse" for the game folder) open on the
# Windows desktop: give it shortcuts to the Mac's folders and the game folders,
# and the home folder as drive H:.
. "$kit/tools/wine-folders.sh"
sil_picker_folders "$WINEPREFIX"
wdesk="$WINEPREFIX/drive_c/users/crossover/Desktop"
if [ -d "$wdesk" ] && [ ! -L "$wdesk" ]; then
  [ -d "${BO1_DIR:-}" ] && ln -sfn "$BO1_DIR" "$wdesk/Black Ops" || rm -f "$wdesk/Black Ops"
  [ -d "${BO2_DIR:-}" ] && ln -sfn "$BO2_DIR" "$wdesk/Black Ops II" || rm -f "$wdesk/Black Ops II"
  [ -d "${IW5_DIR:-}" ] && ln -sfn "$IW5_DIR" "$wdesk/Modern Warfare 3" || rm -f "$wdesk/Modern Warfare 3"
  [ -d "${IW4_DIR:-}" ] && ln -sfn "$IW4_DIR" "$wdesk/Modern Warfare 2" || rm -f "$wdesk/Modern Warfare 2"
  [ -d "${BOIII_DIR:-}" ] && ln -sfn "$BOIII_DIR" "$wdesk/Black Ops III" || rm -f "$wdesk/Black Ops III"
fi

# --- The Battle.net section (prefix-battlenet) ----------------------------------
# Battle.net (stopped above with its prefix, started again by bnet_play with
# this environment and the 1x display mode) signs in and starts the game from
# its launch code; this script waits until the game has quit
if [ "$t" = bnet ]; then
  bnet_qos_dyld=$(sil_classic_qos_dyld)
  SIL_CLASSIC_QOS_DYLD="$bnet_qos_dyld" bnet_play
  exit $?
fi

# Direct3D 9 -> Metal (patched mtld3d v0.15.5, macOS 15+) in its own persistent
# stamped engine clone so the base engine stays clean for DXVK fallback
# (D3D9_MTLD3D=0) and LaunchServices / Apple Metal binary caches stay warm.
mtld3d_cache_clean=0
prepare_mtld3d_engine() {
  local src="$kit/payload/mtld3d" persist="$home/cache/mtld3d-engine" new sig entry win
  [ -f "$src/x86_64-unix/mtld3d.so" ] && [ -f "$src/i386-windows/d3d9.dll" ] || return 1
  win="$WINEPREFIX/drive_c/windows"
  mkdir -p "$win/syswow64" "$win/system32" 2>/dev/null || true
  if [ -f "$src/prefix-markers/syswow64/mtld3d.dll" ]; then
    cmp -s "$src/prefix-markers/syswow64/mtld3d.dll" "$win/syswow64/mtld3d.dll" ||
      cp "$src/prefix-markers/syswow64/mtld3d.dll" "$win/syswow64/mtld3d.dll" || return 1
  fi
  if [ -f "$src/prefix-markers/system32/mtld3d.dll" ]; then
    cmp -s "$src/prefix-markers/system32/mtld3d.dll" "$win/system32/mtld3d.dll" ||
      cp "$src/prefix-markers/system32/mtld3d.dll" "$win/system32/mtld3d.dll" || return 1
  fi
  sig=$(stat -f '%m:%z' \
    "$engine/siliconium.version" \
    "$engine/lib/wine/x86_64-unix/winemac.so" \
    "$engine/lib/wine/x86_64-unix/winecoreaudio.so" \
    "$engine/lib/wine/x86_64-unix/ntdll.so" \
    "$engine/lib/wine/x86_64-unix/winebus.so" \
    "$engine/lib/wine/x86_64-unix/winemetal.so" \
    "$engine/lib/wine/i386-windows/xinput1_3.dll" \
    "$engine/lib/wine/i386-windows/dsound.dll" \
    "$engine/lib/wine/x86_64-windows/winebus.sys" \
    "$src/x86_64-unix/mtld3d.so" \
    "$src/i386-windows/d3d9.dll" \
    "$src/i386-windows/mtld3d.dll" \
    "$src/x86_64-windows/d3d9.dll" \
    "$src/x86_64-windows/mtld3d.dll" 2>/dev/null | tr '\n' ';')
  if [ -x "$persist/lib/wine/x86_64-unix/wine" ] &&
     [ -f "$persist/lib/wine/x86_64-unix/mtld3d.so" ] &&
     [ -f "$persist/lib/wine/x86_64-windows/d3d9.dll" ] &&
     [ -f "$persist/lib/wine/x86_64-windows/mtld3d.dll" ] &&
     [ "$(cat "$persist/.sil-stamp" 2>/dev/null)" = "$sig" ]; then
    mtld3d_engine=$persist
    return 0
  fi
  new="$persist.new"
  rm -rf "$new"
  mkdir -p "$new/lib" || return 1
  for entry in "$engine"/*; do
    [ "${entry##*/}" = lib ] || ln -s "$entry" "$new/" || { rm -rf "$new"; return 1; }
  done
  for entry in "$engine/lib"/*; do
    [ "${entry##*/}" = wine ] || ln -s "$entry" "$new/lib/" || { rm -rf "$new"; return 1; }
  done
  if cp -cRp "$engine/lib/wine" "$new/lib/wine" &&
     cp "$src/i386-windows/d3d9.dll" "$src/i386-windows/mtld3d.dll" "$new/lib/wine/i386-windows/" &&
     cp "$src/x86_64-windows/d3d9.dll" "$src/x86_64-windows/mtld3d.dll" "$new/lib/wine/x86_64-windows/" &&
     cp "$src/x86_64-unix/mtld3d.so" "$new/lib/wine/x86_64-unix/" &&
     codesign -fs - "$new/lib/wine/x86_64-unix/mtld3d.so" 2>/dev/null &&
     printf '%s' "$sig" > "$new/.sil-stamp" &&
     { rm -rf "$persist" && mv "$new" "$persist"; }; then
    mtld3d_engine=$persist
    return 0
  fi
  rm -rf "$new"
  return 1
}

# Direct OpenGL -> Metal (patched WineMetalGL 4.9.1, macOS 15+) in its own
# persistent stamped APFS engine clone so the base engine and mtld3d-engine
# stay cleanly isolated for instant fallback (COD1_WINEMETALGL=0).
prepare_wmgl_engine() {
  local src="$kit/payload/steam/cod1-wmgl" persist="$home/cache/wmgl-engine" new sig entry
  [ -f "$src/libwinemetalgl.dylib" ] && [ -f "$src/winemetalgl.so" ] &&
    [ -f "$src/winemetalgl.dll" ] && [ -f "$src/opengl32.dll" ] || return 1
  sig=$(stat -f '%m:%z' \
    "$engine/siliconium.version" \
    "$engine/lib/wine/x86_64-unix/winemac.so" \
    "$engine/lib/wine/x86_64-unix/winecoreaudio.so" \
    "$engine/lib/wine/x86_64-unix/ntdll.so" \
    "$engine/lib/wine/x86_64-unix/winebus.so" \
    "$engine/lib/wine/i386-windows/xinput1_3.dll" \
    "$engine/lib/wine/i386-windows/dsound.dll" \
    "$src/libwinemetalgl.dylib" \
    "$src/winemetalgl.so" \
    "$src/winemetalgl.dll" \
    "$src/opengl32.dll" 2>/dev/null | tr '\n' ';')
  if [ -x "$persist/lib/wine/x86_64-unix/wine" ] &&
     [ -f "$persist/lib/wine/x86_64-unix/winemetalgl.so" ] &&
     [ -f "$persist/lib/wine/x86_64-unix/libwinemetalgl.dylib" ] &&
     [ "$(cat "$persist/.sil-stamp" 2>/dev/null)" = "$sig" ]; then
    wmgl_engine=$persist
    return 0
  fi
  new="$persist.new"
  rm -rf "$new"
  mkdir -p "$new/lib" || return 1
  for entry in "$engine"/*; do
    [ "${entry##*/}" = lib ] || ln -s "$entry" "$new/" || { rm -rf "$new"; return 1; }
  done
  for entry in "$engine/lib"/*; do
    [ "${entry##*/}" = wine ] || ln -s "$entry" "$new/lib/" || { rm -rf "$new"; return 1; }
  done
  if cp -cRp "$engine/lib/wine" "$new/lib/wine" &&
     cp "$src/winemetalgl.dll" "$new/lib/wine/i386-windows/" &&
     cp "$src/winemetalgl.so" "$src/libwinemetalgl.dylib" "$new/lib/wine/x86_64-unix/" &&
     codesign -fs - "$new/lib/wine/x86_64-unix/winemetalgl.so" "$new/lib/wine/x86_64-unix/libwinemetalgl.dylib" 2>/dev/null &&
     printf '%s' "$sig" > "$new/.sil-stamp" &&
     { rm -rf "$persist" && mv "$new" "$persist"; }; then
    wmgl_engine=$persist
    return 0
  fi
  rm -rf "$new"
  return 1
}

# Keep each D3D9 game's mtld3d_shaders.bin isolated under cache/<game>/
# (Plutonium shares plutonium/bin across T4/T5/T5 MP/IW5; Steam game folders stay clean).
mtld3d_save_cache() {
  if [ -n "${mtld3d_cache_file:-}" ] && [ -f "${mtld3d_plut_bin:-}" ]; then
    mkdir -p "$(dirname -- "$mtld3d_cache_file")" 2>/dev/null || true
    cp -f "$mtld3d_plut_bin" "${mtld3d_cache_file}.tmp" 2>/dev/null &&
      mv -f "${mtld3d_cache_file}.tmp" "$mtld3d_cache_file" 2>/dev/null || true
    [ "${mtld3d_cache_clean:-0}" = 1 ] && rm -f "$mtld3d_plut_bin" "${mtld3d_plut_bin}.tmp" "${mtld3d_plut_bin}.lock" 2>/dev/null || true
  fi
}
mtld3d_stage_cache() {   # mtld3d_stage_cache <per-game cache file> [run_dir] [clean]
  local target=$1 run_dir=${2:-"$plutonium/bin"} clean_flag=${3:-0} owner_file prev
  mtld3d_cache_file=$target
  mtld3d_plut_bin="$run_dir/mtld3d_shaders.bin"
  mtld3d_cache_clean=0
  [ "$clean_flag" = clean ] && mtld3d_cache_clean=1
  [ -d "$run_dir" ] || return 0
  owner_file="$run_dir/.sil-mtld3d-owner"
  if [ "$mtld3d_cache_clean" = 0 ]; then
    prev=$(cat "$owner_file" 2>/dev/null || true)
    if [ -n "$prev" ] && [ "$prev" != "$target" ] && [ -f "$mtld3d_plut_bin" ]; then
      mkdir -p "$(dirname -- "$prev")" 2>/dev/null || true
      cp -f "$mtld3d_plut_bin" "${prev}.tmp" 2>/dev/null && mv -f "${prev}.tmp" "$prev" 2>/dev/null || true
    fi
    printf '%s' "$target" > "$owner_file" 2>/dev/null || true
  fi
  if [ -f "$target" ]; then
    cp -f "$target" "$mtld3d_plut_bin" 2>/dev/null || true
  else
    rm -f "$mtld3d_plut_bin" "${mtld3d_plut_bin}.tmp" 2>/dev/null || true
  fi
  [ "${t:-}" != steam ] && add_exit_hook mtld3d_save_cache
}

# --- The Steam Library (prefix-steam) -------------------------------------------
# Steam (restarted above, so it and the game it starts get this environment
# and the 1x display mode) signs in by itself and starts the game: as its own
# Steam app when the part has one, else its executable with Steam's app ID.
if [ "$t" = steam ]; then
  if [ "$wmgl_active" = 1 ]; then
    if ! prepare_wmgl_engine; then
      wmgl_active=0
      wmgl_engine=
      if on D3D9_MTLD3D && steam_gldirect && [ -f "$kit/payload/mtld3d/x86_64-unix/mtld3d.so" ]; then
        mtld3d_active=1
        mtld3d_init_config
      fi
    fi
  fi
  mw2e_dx12_engine=
  if [ "${m2e_dx12_active:-0}" = 1 ] && [ "$s_id" = mw2 ] && [ "${s_part:-}" = sp ]; then
    . "$kit/tools/native-wine.sh"
    if sil_native_prepare "$engine" "$kit/payload/bo7/native-wine" "$home/cache/gptk4" \
         "$home/cache/mw2e-dx12-engine" ".sil-mw2e-dx12-sig" "MW2 Enhanced DirectX 12"; then
      mw2e_dx12_engine="$home/cache/mw2e-dx12-engine"
      sil_mw2enhanced_apply_dx12_tuning "$dir" "${dw:-0}" "${dh:-0}" "${hz:-60}"
    else
      m2e_dx12_active=0
      mw2e_dx12_engine=
      sil_m2e_sanitize_dx12_ini "$dir/mw2coop/settings.ini"
    fi
  fi
  if [ "$mtld3d_active" = 1 ]; then
    if ! prepare_mtld3d_engine; then
      mtld3d_active=0
      mtld3d_engine=
      clear_env MTLD3D_CONFIG
      clear_env RUST_LOG
    fi
  fi
  steamdir="$WINEPREFIX/drive_c/Program Files (x86)/Steam"
  log="$home/logs/steam-$s_id-$s_part.log"
  if [ "${s_client:-}" = own ]; then log="$home/logs/own-$s_id-$s_part.log"
  elif [ -n "${s_client:-}" ]; then log="$home/logs/$s_client.log"; fi
  log_cap "$log"
  case "$s_kind" in
    iw6) capture=n ;;            # borderless
    t6)  capture=n ;;            # BO2 keeps the desktop's mode
    # Black Ops III as its Mod Tools' map test (bo3-modtools.sh): fullscreen
    # through the window compositor (held at the desktop's size, below, so no
    # mode switch): a captured display could not be recorded (2026-11-23)
    t7)  capture=n ;;
    *)   if [ "${CAPTURE_DISPLAY:-0}" = 2 ]; then capture=y; else capture=n; fi ;;
  esac
  reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\Mac Driver" /v CaptureDisplaysForFullscreen /d "$capture" /f
  if [ "$s_api" = d3d9x64 ]; then
    if [ "$mtld3d_active" = 1 ] || [ -n "${mw2e_dx12_engine:-}" ]; then
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3d9 /d builtin /f
    else
      steam_dxvk64 "$WINEPREFIX" "$kit" ||
        die "Could not install DXVK for $s_name (64-bit Direct3D 9): reinstall Siliconium."
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3d9 /d native /f
    fi
  fi
  # Black Ops Multiplayer: Plutonium's multiplayer renderer (payload/bo1/
  # mp-d3d9.dll, our DXVK with the multiplayer warming flag, DXVK_T5MP_WARM;
  # Steam's BlackOpsMP.exe is the executable Plutonium runs) for that
  # executable only, from Steam's 32-bit system folder; every other 32-bit
  # Direct3D 9 game of the section keeps the engine's own DXVK or mtld3d (builtin)
  if [ "$s_api" = d3d9 ] || [ "$s_api" = gl ]; then
    if [ "$mtld3d_active" = 1 ]; then
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3d9 /d builtin /f
      clear_env DXVK_T5MP_WARM
    elif [ "$s_exe" = BlackOpsMP.exe ] && on BO1_MP_FAST_LOAD && on BO1_WARM && on BO1_ASYNC &&
       [ -f "$kit/payload/bo1/mp-d3d9.dll" ]; then
      # The renderer carries Wine's builtin mark (Plutonium puts it in a copy of
      # the engine's DLL folder); as a native DLL Wine would take it for a
      # placeholder and the game would not start: a copy with the standard
      # DOS-stub text instead of the mark (bytes 64-79, never run)
      mpdll="$WINEPREFIX/bo1-mp-d3d9.native.dll"
      if [ ! -f "$mpdll" ] || [ "$kit/payload/bo1/mp-d3d9.dll" -nt "$mpdll" ]; then
        cp "$kit/payload/bo1/mp-d3d9.dll" "$mpdll.tmp" &&
          printf 'This program can' | dd of="$mpdll.tmp" bs=1 seek=64 conv=notrunc 2> /dev/null &&
          mv -f "$mpdll.tmp" "$mpdll"
      fi
      cmp -s "$mpdll" "$WINEPREFIX/drive_c/windows/syswow64/d3d9.dll" ||
        cp "$mpdll" "$WINEPREFIX/drive_c/windows/syswow64/d3d9.dll"
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3d9 /d native /f
      set_env DXVK_T5MP_WARM 1
    elif [ "$s_id" = cod2 ] && [ -f "$kit/payload/steam/cod2-d3d9.dll" ]; then
      # Call of Duty 2: our DXVK plus own bindings for the 3D and cube variants
      # of shader model 1 samplers (patches/dxvk-d3d9-sm1-samplers.patch);
      # Metal cannot share them and the menus were never drawn (black screen
      # with the menu's sound). For its executables only, from Steam's 32-bit
      # system folder, as Black Ops Multiplayer's renderer
      cmp -s "$kit/payload/steam/cod2-d3d9.dll" "$WINEPREFIX/drive_c/windows/syswow64/d3d9.dll" ||
        cp "$kit/payload/steam/cod2-d3d9.dll" "$WINEPREFIX/drive_c/windows/syswow64/d3d9.dll"
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3d9 /d native /f
      clear_env DXVK_T5MP_WARM
    else
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3d9 /d builtin /f
      clear_env DXVK_T5MP_WARM
    fi
  fi
  # Advanced Warfare: the engine's DXMT 0.80 (same 4 patches) plus upstream
  # ab984cf (patches/dxmt-mesh-no-ps-v0.80.patch): a tessellation (mesh)
  # pipeline with no pixel shader gets no colour attachments, else Metal
  # aborts the game ("fragmentFunction must not be nil", after the first
  # cutscene). For its executables only, from Steam's 64-bit system folder
  # as a native DLL; every other game keeps the builtin (Wine's default for
  # d3d11 loads the builtin even with this file there: it is not marked
  # prefer-native). AW_DXMT_FIX=0: the engine's DXMT, as before.
  # AW_DXMT_DIR=<folder with x86_64-windows/{d3d11,dxgi,d3d10core,winemetal}.dll
  # and x86_64-unix/winemetal.so, builtin-marked>: a whole DXMT build under
  # test for Advanced Warfare (development only; the engine stays untouched)
  aw_dxmt_dir=
  [ "${s_kind:-}" = s1 ] && [ -f "${AW_DXMT_DIR:-/nonexistent}/x86_64-unix/winemetal.so" ] &&
    [ -f "$AW_DXMT_DIR/x86_64-windows/d3d11.dll" ] && aw_dxmt_dir=$AW_DXMT_DIR
  # AW_D3D=dxvk AW_DXVK_DIR=<folder with a 64-bit DXVK d3d11.dll + dxgi.dll>:
  # Advanced Warfare on DXVK (Vulkan → MoltenVK) instead of DXMT (development
  # only). Native from Steam's 64-bit system folder for AW's exe only; the
  # other games keep the builtin DXMT (not prefer-native, see below)
  aw_dxvk=
  [ "${s_kind:-}" = s1 ] && [ "${AW_D3D:-}" = dxvk ] && [ -f "${AW_DXVK_DIR:-/nonexistent}/d3d11.dll" ] &&
    [ -f "$AW_DXVK_DIR/dxgi.dll" ] && aw_dxvk=$AW_DXVK_DIR
  if [ "${s_kind:-}" = s1 ]; then
    if [ -n "$aw_dxvk" ]; then
      for d in d3d11 dxgi; do
        cmp -s "$aw_dxvk/$d.dll" "$WINEPREFIX/drive_c/windows/system32/$d.dll" ||
          cp "$aw_dxvk/$d.dll" "$WINEPREFIX/drive_c/windows/system32/$d.dll"
        reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v $d /d native /f
      done
    else
      reg delete "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v dxgi /f
    fi
  fi
  if [ "${s_kind:-}" = s1 ] && [ -z "$aw_dxvk" ]; then
    if [ -n "$aw_dxmt_dir" ]; then
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3d11 /d builtin /f
    elif on AW_DXMT_FIX && [ "${DXMT_LATENCY_FIX:-1}" != 0 ] && [ "${WINEMETAL_FIX:-1}" != 0 ] &&
         [ -f "$kit/payload/steam/aw-d3d11.dll" ]; then
      cmp -s "$kit/payload/steam/aw-d3d11.dll" "$WINEPREFIX/drive_c/windows/system32/d3d11.dll" ||
        cp "$kit/payload/steam/aw-d3d11.dll" "$WINEPREFIX/drive_c/windows/system32/d3d11.dll"
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3d11 /d native /f
    else
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3d11 /d builtin /f
    fi
  fi
  # Infinite Warfare (iw7) needs the same DLL: right after its brightness
  # screen it creates depth-only tessellation pipelines and the engine's DXMT
  # aborted it with the same "fragmentFunction must not be nil" (session 20).
  # Its executable only; IW7_DXMT_FIX=0: the engine's DXMT
  if [ "${s_kind:-}" = iw7 ]; then
    if on IW7_DXMT_FIX && [ "${DXMT_LATENCY_FIX:-1}" != 0 ] && [ "${WINEMETAL_FIX:-1}" != 0 ] &&
       [ -f "$kit/payload/steam/aw-d3d11.dll" ]; then
      cmp -s "$kit/payload/steam/aw-d3d11.dll" "$WINEPREFIX/drive_c/windows/system32/d3d11.dll" ||
        cp "$kit/payload/steam/aw-d3d11.dll" "$WINEPREFIX/drive_c/windows/system32/d3d11.dll"
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3d11 /d native /f
    else
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3d11 /d builtin /f
    fi
  fi
  # Modern Warfare Remastered / Horizon MW (h1) and MW2 Remastered (h2) share
  # Sledgehammer/Raven's tessellation mesh pipeline (maxtessfactor=64) and need
  # aw-d3d11.dll (dxmt-mesh-no-ps-v0.80.patch) just like AW and IW.
  if [ "${s_kind:-}" = h1 ] || [ "${s_kind:-}" = h2 ]; then
    h_dxmt_sw=H1_DXMT_FIX; [ "${s_kind:-}" = h2 ] && h_dxmt_sw=H2_DXMT_FIX
    if on "$h_dxmt_sw" && [ "${DXMT_LATENCY_FIX:-1}" != 0 ] && [ "${WINEMETAL_FIX:-1}" != 0 ] &&
       [ -f "$kit/payload/steam/aw-d3d11.dll" ]; then
      cmp -s "$kit/payload/steam/aw-d3d11.dll" "$WINEPREFIX/drive_c/windows/system32/d3d11.dll" ||
        cp "$kit/payload/steam/aw-d3d11.dll" "$WINEPREFIX/drive_c/windows/system32/d3d11.dll"
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3d11 /d native /f
    else
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3d11 /d builtin /f
    fi
  fi
  # WWII's multiplayer executable (Multiplayer and Zombies) asks
  # InternetGetConnectedState on every frame while online. Wine answers it by
  # listing every network adapter through its nsiproxy driver: ~10 ms a call
  # on the test Mac (27 adapters), and an online match held ~27 ms a frame
  # (38.6 FPS; 63.6 with this, 2026-11-23). payload/steam/wwii-wininet.dll
  # (tools/wininet-netstate.c) answers from a result its own thread refreshes
  # every second and forwards everything else to the engine's own wininet.dll,
  # copied beside it as wininet_wine.dll; that executable alone loads it
  # (other programs keep Wine's wininet.dll). WW2_NETSTATE=0: Wine's own.
  # Advanced Warfare's multiplayer executable (Multiplayer and Exo Zombies,
  # Sledgehammer's previous engine) gets the same: inferred from WWII, not
  # measured (AW was not installed, 2026-11-23); when it does not ask, the DLL
  # changes nothing. AW_NETSTATE=0: Wine's own.
  netstate_switch=
  case "$s_id:$s_part" in wwii:mp|wwii:zm) netstate_switch=WW2_NETSTATE ;; aw:mp) netstate_switch=AW_NETSTATE ;; esac
  [ "${s_client:-}" = s1x ] && netstate_switch=AW_NETSTATE
  if [ -n "$netstate_switch" ]; then
    s32="$WINEPREFIX/drive_c/windows/system32" wn="$engine/lib/wine/x86_64-windows/wininet.dll"
    if on "$netstate_switch" && [ -f "$kit/payload/steam/wwii-wininet.dll" ] && [ -f "$wn" ] &&
       { cmp -s "$wn" "$s32/wininet_wine.dll" || cp "$wn" "$s32/wininet_wine.dll"; } &&
       { cmp -s "$kit/payload/steam/wwii-wininet.dll" "$s32/wininet.dll" || cp "$kit/payload/steam/wwii-wininet.dll" "$s32/wininet.dll"; }; then
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v wininet /d native /f
      wwii_netstate=native
    else
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v wininet /d builtin /f
      wwii_netstate=builtin
    fi
  fi
  # Modern Warfare 2 Campaign Remastered via H2-Mod (h2-mod.exe only):
  # payload/steam/h2-dwmapi.dll (tools/h2-dwmapi.c) prevents H2-Mod's motd
  # background thread from re-entering MW2CR.exe's Arxan-packed TLS callback
  # mid-unpack under Rosetta 2 (0x180264B30). Forwarded to Wine's builtin
  # dwmapi.dll copied as dwmapi_wine.dll; every other program keeps builtin.
  if [ "$s_exe" = h2-mod.exe ]; then
    s32="$WINEPREFIX/drive_c/windows/system32" dw_src="$engine/lib/wine/x86_64-windows/dwmapi.dll"
    if on H2_TLS_FIX && [ -f "$kit/payload/steam/h2-dwmapi.dll" ] && [ -f "$dw_src" ] &&
       { cmp -s "$dw_src" "$s32/dwmapi_wine.dll" || cp "$dw_src" "$s32/dwmapi_wine.dll"; } &&
       { cmp -s "$kit/payload/steam/h2-dwmapi.dll" "$s32/dwmapi.dll" || cp "$kit/payload/steam/h2-dwmapi.dll" "$s32/dwmapi.dll"; }; then
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v dwmapi /d native /f
    else
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v dwmapi /d builtin /f
    fi
  fi
  # The tessellation-fixed DXMT winemetal.so (patches/dxmt-airconv-ts-workloads-v0.80.patch)
  # is now unified directly into the base engine, so AW, IW, and IW7-Mod run straight
  # on $engine with zero clone overhead. Keep ephemeral engine clones only for the
  # AW_DXMT_DIR and SIL_DXMT_SO developer A/B testing hooks, and remove any legacy
  # $home/cache/aw-engine clone left by older builds.
  aw_engine=
  aw_engine_ephemeral=0
  sil_so=
  [ -f "${SIL_DXMT_SO:-/nonexistent}" ] && case "${SIL_DXMT_CACHE:-}" in /?*) true ;; *) false ;; esac && sil_so=$SIL_DXMT_SO
  [ -d "$home/cache/aw-engine" ] && rm -rf "$home/cache/aw-engine" 2>/dev/null || true
  if [ -n "${aw_dxmt_dir:-}" ] || [ -n "$sil_so" ]; then
    for old in "$home/cache"/aw-engine.*; do   # left by earlier ephemeral runs
      [ -d "$old" ] && /usr/bin/python3 -I -c 'import shutil, sys; shutil.rmtree(sys.argv[1])' "$old"
    done
    aw_so="$kit/payload/dxmt/x86_64-unix/winemetal.so"; [ -n "${aw_dxmt_dir:-}" ] && aw_so="$aw_dxmt_dir/x86_64-unix/winemetal.so"
    [ -n "$sil_so" ] && aw_so=$sil_so
    if aw_engine=$(mktemp -d "$home/cache/aw-engine.XXXXXX") && mkdir "$aw_engine/lib"; then
      aw_engine_ephemeral=1
      for entry in "$engine"/*; do [ "${entry##*/}" = lib ] || ln -s "$entry" "$aw_engine/"; done
      for entry in "$engine/lib"/*; do [ "${entry##*/}" = wine ] || ln -s "$entry" "$aw_engine/lib/"; done
      if ! { cp -cRp "$engine/lib/wine" "$aw_engine/lib/wine" &&
             { [ -z "${aw_dxmt_dir:-}" ] || cp "$aw_dxmt_dir"/x86_64-windows/*.dll "$aw_engine/lib/wine/x86_64-windows/"; } &&
             cp "$aw_so" "$aw_engine/lib/wine/x86_64-unix/winemetal.so" &&
             codesign -fs - "$aw_engine/lib/wine/x86_64-unix/winemetal.so" 2>/dev/null; }; then
        /usr/bin/python3 -I -c 'import shutil, sys; shutil.rmtree(sys.argv[1])' "$aw_engine"; aw_engine=; aw_engine_ephemeral=0
      fi
    else
      aw_engine=
    fi
  fi
  # The pipeline lists shipped for Black Ops (gathered in Zombies) and World
  # at War (Der Riese), and what Plutonium learned on this Mac: the same game
  # files, so the same pipelines; DXVK compiles them while the game starts
  # instead of while it is played. As with Plutonium: World at War's list for
  # both parts (Plutonium's T4 multiplayer uses the same cache), Black Ops'
  # for the campaign/Zombies only (its multiplayer learns its own)
  if [ "$mtld3d_active" = 0 ]; then
    case "$s_id:$s_exe" in
      *:BlackOps.exe) on BO1_SHADER_CACHE && merge_statecache \
        "$home/cache/$steam_cache_tag/BlackOps.dxvk-cache" "$kit/payload/bo1/pipelines.dxvk-cache" \
        "$home/cache/bo1/plutonium-bootstrapper-win32.dxvk-cache" \
        "$home/cache/plutonium-bootstrapper-win32.dxvk-cache" ;;
      waw:*|*:CoDWaW.exe|*:CoDWaWmp.exe) on WAW_PIPELINES && merge_statecache \
        "$home/cache/$steam_cache_tag/${s_exe%.exe}.dxvk-cache" "$kit/payload/waw/pipelines.dxvk-cache" \
        "$home/cache/t4/plutonium-bootstrapper-win32.dxvk-cache" \
        "$home/cache/steam-waw/CoDWaW.dxvk-cache" ;;
    esac
  fi
  # Black Ops, Black Ops II (Campaign, Zombies and Multiplayer) and World at War:
  # their own Microsoft XAudio2 from the game's redist (or verified one-time MS
  # DirectX Jun2010 download), as with Plutonium. Wine's builtin FAudio xaudio2_7
  # left Black Ops' gunfire silent, broke BO2's audio on some Macs, and could
  # crash/stall BO2 Campaign's unguarded 6/8-ch 48 kHz voice setup right after
  # R_Init; World at War's music broke under Wine's xaudio2_0. Black Ops also
  # reads its video memory through DirectDraw (no3d reports 128 MB and caps the
  # textures to it). Per executable.
  xa_dll= xa_key= xa_dir=syswow64 xa_cab= xa_on= bo2_xa_mode=builtin waw_xa_status=builtin/disabled
  case "$s_id:$s_part" in
    bo2:sp|bo2:zm|bo2:mp) xa_dll=XAudio2_7 xa_cab=Jun2010_XAudio_x86.cab xa_on=BO2_XAUDIO ;;
    bo1:*)
      xa_dll=XAudio2_7 xa_cab=Jun2010_XAudio_x86.cab xa_on=BO1_XAUDIO
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\Direct3D" /v renderer /d no3d /f
      if on BO1_VIDMEM; then reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\Direct3D" /v VideoMemorySize /d 4096 /f
      else reg delete "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\Direct3D" /v VideoMemorySize /f; fi ;;
    waw:*) xa_dll=XAudio2_0 xa_cab=Mar2008_XAudio_x86.cab xa_on=WAW_XAUDIO ;;
    mw2:sp)
      # 64-bit MW2 Enhanced (v1.8.x src/sndfx.c) wraps IXAudio2MasteringVoice's
      # vtable, which causes Wine's builtin FAudio xaudio2_7.dll
      # (wrap_voice_sends +0x2028d) to reject the voice and crash on the first
      # sound right after the intro. Microsoft's native 64-bit XAudio2_7.dll
      # works natively with sndfx.c (enabling EAX reverb + EQ without crashing).
      if [ "${s_api:-}" = d3d9x64 ] && { [ "${m_mod:-}" = mw2enhanced ] || [ "${m_mod:-}" = mw2enhanced_iwpad ]; }; then
        xa_dll=XAudio2_7 xa_key=xaudio2_7_x64 xa_dir=system32 xa_cab=Jun2010_XAudio_x64.cab xa_on=MW2_XAUDIO
      else
        reg delete "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v xaudio2_7 /f
      fi ;;
  esac
  if [ -n "$xa_dll" ]; then
    xa_lc=$(printf '%s' "$xa_dll" | tr '[:upper:]' '[:lower:]')
    [ -n "$xa_key" ] || xa_key=$xa_lc
    xa_installed=0
    if on "$xa_on" && declare -F sil_dx_ensure >/dev/null 2>&1 && sil_dx_ensure "$xa_key" "$dir"; then
      mkdir -p "$WINEPREFIX/drive_c/windows/$xa_dir"
      if cmp -s "$SIL_DX_DLL" "$WINEPREFIX/drive_c/windows/$xa_dir/$xa_lc.dll" ||
         cp "$SIL_DX_DLL" "$WINEPREFIX/drive_c/windows/$xa_dir/$xa_lc.dll"; then
        reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v "$xa_lc" /d native /f
        xa_installed=1
        [ "$s_id" = bo2 ] && bo2_xa_mode=native
        [ "$s_id" = mw2 ] && printf 'Siliconium: MW2 Enhanced native 64-bit XAudio2_7 active (%s)\n' "$xa_dir/$xa_lc.dll" >> "$log"
        if [ "$s_id" = waw ]; then
          waw_xa_status=native/verified
          if declare -F sil_dx_meta >/dev/null 2>&1 && declare -F sil_dx_sha_ok >/dev/null 2>&1 &&
             sil_dx_meta xaudio2_0 && ! sil_dx_sha_ok "$WINEPREFIX/drive_c/windows/syswow64/xaudio2_0.dll" "$sil_dx_sha"; then
            waw_xa_status=native/unverified
          fi
        fi
      else
        printf '%s\n' "Warning: could not copy $xa_dll.dll into the Wine prefix; falling back to builtin audio." >> "$log"
        [ "$s_id" = waw ] && waw_xa_status=builtin/copy-failed
      fi
    elif on "$xa_on"; then
      printf '%s\n' "Warning: $xa_dll.dll could not be obtained (offline and no local DirectX redist found); audio may be missing." >> "$log"
      [ "$s_id" = waw ] && waw_xa_status=builtin/unavailable
    else
      [ "$s_id" = waw ] && waw_xa_status=builtin/disabled
    fi
    if [ "$xa_installed" != 1 ]; then
      reg delete "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v "$xa_lc" /f
      # Clear both Campaign executables so toggling T6SP-Mod leaves no stale override.
      if [ "$s_id:$s_part" = bo2:sp ]; then
        for bo2_xa_exe in t6sp.exe T6SP-Mod.exe; do
          [ "$bo2_xa_exe" = "$s_exe" ] || reg delete "HKCU\\Software\\Wine\\AppDefaults\\$bo2_xa_exe\\DllOverrides" /v "$xa_lc" /f
        done
      fi
    fi
  fi
  # Black Ops II preflight & offline auto-repair ("Your Own Game Files"):
  # BO2's async sound-bank loader (sub_52ba60 -> sub_576b30 -> sub_56bac0) has an
  # engine bug where any missing startup bank (cmn_root.all.{sabs,sabl} or
  # cmn_root.<lang>.sabs) leaves the bank's I/O-in-flight flag set forever, causing
  # a silent infinite black-screen hang right after R_Init with zero ERROR output.
  # Validate required files, repair or create mismatched/missing localization.txt
  # (case-insensitively, preserving backups & lines 2..N), and switch steam_api.dll_sp.
  bo2_loc_eff= bo2_sound_ok= bo2_steam_api_info=
  if [ "$s_id" = bo2 ]; then
    bo2_find_file() {
      local d=$1 n=$2 hit=
      [ -d "$d" ] || return 1
      if [ -f "$d/$n" ] && [ -s "$d/$n" ]; then printf '%s' "$d/$n"; return 0; fi
      hit=$(find "$d" -maxdepth 1 -type f -iname "$n" -print -quit 2>/dev/null || true)
      [ -n "$hit" ] && [ -s "$hit" ] && { printf '%s' "$hit"; return 0; }
      return 1
    }
    bo2_sound=$(steam_subdir "$dir" sound)
    bo2_zone=$(steam_subdir "$dir" zone)
    bo2_zone_all=$(steam_subdir "$bo2_zone" all)
    bo2_loc_file=
    if [ -f "$dir/localization.txt" ] || [ -L "$dir/localization.txt" ]; then
      bo2_loc_file="$dir/localization.txt"
    else
      bo2_loc_file=$(find "$dir" -maxdepth 1 \( -type f -o -type l \) -iname 'localization.txt' -print -quit 2>/dev/null || true)
    fi
    bo2_lang_ok() {
      local l=$1 zd
      [ -n "$l" ] && [ "$l" != all ] || return 1
      bo2_find_file "$bo2_sound" "cmn_root.$l.sabs" >/dev/null || return 1
      zd=$(steam_subdir "$bo2_zone" "$l")
      [ -d "$zd" ]
    }
    if [ "${s_client:-}" = own ]; then
      [ -d "$bo2_sound" ] ||
        die "Black Ops II is missing its sound/ folder ($dir). Re-copy or verify your complete Black Ops II game files before playing."
      bo2_missing_banks=
      for bo2_bank in cmn_root.all.sabs cmn_root.all.sabl; do
        bo2_find_file "$bo2_sound" "$bo2_bank" >/dev/null || bo2_missing_banks="${bo2_missing_banks:+$bo2_missing_banks, }$bo2_bank"
      done
      [ -z "$bo2_missing_banks" ] ||
        die "Black Ops II is missing required startup sound bank(s) in sound/ ($bo2_missing_banks), which causes a black-screen hang right after R_Init. Verify or re-copy your Black Ops II game files."
      [ -d "$bo2_zone" ] && [ -d "$bo2_zone_all" ] ||
        die "Black Ops II is missing its zone/all/ folder ($dir). Re-copy or verify your complete Black Ops II game files before playing."
      if [ "$s_part" = sp ]; then
        bo2_missing_zones=
        for bo2_ff in code_pre_gfx.ff code_post_gfx.ff; do
          bo2_find_file "$bo2_zone_all" "$bo2_ff" >/dev/null || bo2_missing_zones="${bo2_missing_zones:+$bo2_missing_zones, }$bo2_ff"
        done
        [ -z "$bo2_missing_zones" ] ||
          die "Black Ops II Campaign is missing required fastfile(s) in zone/all/ ($bo2_missing_zones). Make sure your folder includes Campaign files (not Multiplayer/Zombies only)."
      fi
      bo2_loc_raw=
      bo2_loc_missing=0
      if [ -n "$bo2_loc_file" ] && [ -f "$bo2_loc_file" ]; then
        bo2_loc_raw=$(head -n 1 "$bo2_loc_file" 2>/dev/null | LC_ALL=C tr -cd 'A-Za-z_' | tr '[:upper:]' '[:lower:]')
        bo2_loc=$bo2_loc_raw
      else
        bo2_loc=english
        bo2_loc_missing=1
      fi
      if [ "$bo2_loc_missing" = 1 ] || ! bo2_lang_ok "$bo2_loc"; then
        bo2_pick=
        for bo2_cand in english spanish french german italian russian polish; do
          if bo2_lang_ok "$bo2_cand"; then bo2_pick=$bo2_cand; break; fi
        done
        if [ -z "$bo2_pick" ]; then
          while IFS= read -r bo2_sabs; do
            [ -n "$bo2_sabs" ] || continue
            bo2_cand=$(printf '%s' "${bo2_sabs##*/}" | LC_ALL=C tr '[:upper:]' '[:lower:]')
            bo2_cand=${bo2_cand#cmn_root.}
            bo2_cand=${bo2_cand%.sabs}
            if bo2_lang_ok "$bo2_cand"; then bo2_pick=$bo2_cand; break; fi
          done < <(find "$bo2_sound" -maxdepth 1 -type f -iname 'cmn_root.*.sabs' 2>/dev/null)
        fi
        if [ -z "$bo2_pick" ]; then
          die "Black Ops II is missing sound/cmn_root.${bo2_loc:-english}.sabs or zone/${bo2_loc:-english}/ (and no other complete language pack was found in sound/ and zone/). This causes a black-screen hang right after R_Init. Verify or re-copy your Black Ops II sound/ and zone/ folders."
        fi
        bo2_reason="missing sound/cmn_root.${bo2_loc:-english}.sabs or zone/${bo2_loc:-english}"
        [ "$bo2_loc_missing" = 1 ] && bo2_reason="missing localization.txt"
        bo2_loc_target=${bo2_loc_file:-"$dir/localization.txt"}
        if [ -L "$bo2_loc_target" ]; then
          die "Black Ops II needs localization.txt set to '$bo2_pick' ($bo2_reason), but $bo2_loc_target is a symlink. Update it manually before playing."
        fi
        if [ -n "$bo2_loc_file" ] && [ -f "$bo2_loc_file" ]; then
          bo2_orig="$dir/localization.txt.sil-orig"
          if [ -L "$bo2_orig" ] || { [ -e "$bo2_orig" ] && [ ! -f "$bo2_orig" ]; }; then
            die "Black Ops II needs to back up $bo2_loc_file before repairing it, but $bo2_orig is not a regular file (symlink or directory). Remove it or update localization.txt manually."
          elif [ ! -f "$bo2_orig" ]; then
            if ! cp -p "$bo2_loc_file" "$bo2_orig" 2>/dev/null; then
              die "Black Ops II needs localization.txt set to '$bo2_pick' (current: '${bo2_loc_raw:-missing}'), but could not back up $bo2_loc_file ($dir is not writable). Make the folder writable or update localization.txt manually."
            fi
          fi
        fi
        bo2_sw=
        if [ -d "$dir/_Language Switcher" ]; then
          bo2_sw=$(find "$dir/_Language Switcher" -maxdepth 2 -type f -iname 'localization.txt' 2>/dev/null | awk -v lang="$bo2_pick" 'tolower($0) ~ "/" lang "/localization\\.txt$" && !seen { print; seen=1 }')
        fi
        bo2_wrote=0
        bo2_tmp=$(mktemp "$dir/localization.txt.XXXXXX" 2>/dev/null || true)
        if [ -n "$bo2_tmp" ]; then
          bo2_tmpl=
          if [ -n "$bo2_sw" ] && [ -f "$bo2_sw" ] && [ -s "$bo2_sw" ]; then
            bo2_tmpl=$bo2_sw
          elif [ -n "$bo2_loc_file" ] && [ -f "$bo2_loc_file" ] && [ -s "$bo2_loc_file" ]; then
            bo2_tmpl=$bo2_loc_file
          else
            for bo2_alt in localization_mp.txt localization_zm.txt; do
              bo2_alt_f=$(bo2_find_file "$dir" "$bo2_alt" || true)
              [ -n "$bo2_alt_f" ] && { bo2_tmpl=$bo2_alt_f; break; }
            done
          fi
          if [ -n "$bo2_tmpl" ]; then
            awk -v lang="$bo2_pick" 'NR == 1 { printf "%s\r\n", lang; next } { print } END { if (NR == 0) printf "%s\r\n", lang }' "$bo2_tmpl" > "$bo2_tmp" 2>/dev/null &&
              mv -f "$bo2_tmp" "$bo2_loc_target" 2>/dev/null && bo2_wrote=1
          else
            printf '%s\r\n' "$bo2_pick" > "$bo2_tmp" 2>/dev/null &&
              mv -f "$bo2_tmp" "$bo2_loc_target" 2>/dev/null && bo2_wrote=1
          fi
          [ "$bo2_wrote" = 1 ] || rm -f "$bo2_tmp" 2>/dev/null || true
        fi
        if [ "$bo2_wrote" != 1 ]; then
          die "Black Ops II needs localization.txt set to '$bo2_pick' (current: '${bo2_loc_raw:-missing}'), but $dir is not writable. Make the folder writable or update localization.txt manually."
        fi
        printf '%s\n' "--- $(date) BO2 offline auto-repair: localization.txt (${bo2_loc_raw:-missing} -> $bo2_pick; $bo2_reason)" >> "$log"
        bo2_loc=$bo2_pick
      fi
      steam_bo2_library "$dir" "$s_part"
      bo2_loc_eff=$bo2_loc
      bo2_sound_ok=ok
    else
      if [ -n "$bo2_loc_file" ] && [ -f "$bo2_loc_file" ]; then
        bo2_loc_eff=$(head -n 1 "$bo2_loc_file" 2>/dev/null | LC_ALL=C tr -cd 'A-Za-z_' | tr '[:upper:]' '[:lower:]')
      fi
      : "${bo2_loc_eff:=english}"
      if bo2_find_file "$bo2_sound" cmn_root.all.sabs >/dev/null &&
         bo2_find_file "$bo2_sound" cmn_root.all.sabl >/dev/null &&
         bo2_lang_ok "$bo2_loc_eff"; then
        bo2_sound_ok=ok
      else
        bo2_sound_ok=incomplete
      fi
    fi
    bo2_api_f=$(bo2_find_file "$dir" steam_api.dll || true)
    if [ -n "$bo2_api_f" ]; then
      bo2_steam_api_info=$(stat -f %z "$bo2_api_f" 2>/dev/null || echo present)
    else
      bo2_steam_api_info=missing
    fi
  fi
  # Black Ops II: the hardware profile made on an Apple GPU, once (matching
  # Plutonium T6: hardware.chp for SP, hardware_mp.chp for MP, hardware_zm.chp for ZM).
  if [ "$s_kind" = t6 ]; then
    bo2_players=$(steam_subdir "$dir" players)
    case "${s_part:-sp}" in
      mp) bo2_seed_profile "$bo2_players" hardware_mp ;;
      zm) bo2_seed_profile "$bo2_players" hardware_zm ;;
      *)  bo2_seed_profile "$bo2_players" hardware ;;
    esac
  fi
  # (fullscreen at the desktop's size every start, as the Steam Library's
  # other games: STEAM_SCREEN=0 leaves BO2's own choice)
  [ "$s_kind" = t6 ] && [ "${STEAM_SCREEN:-1}" != 0 ] && bo2_hw_screen "$bo2_players" - "$bo2_players"/hardware*.chp
  # "did not quit properly / run in safe mode?" markers (__<exe>) left by a
  # game stopped from the app or a crash: the app starts a game only when it
  # is not running, so they are stale here
  rm -f -- "$dir/__${s_exe%.exe}"
  case "${s_kind:-}" in
    t6)  rm -f -- "$dir/__t6sp" "$dir/__T6SP-Mod" ;;
    iw6) rm -f -- "$dir/__iw6sp64_ship" "$dir/__iw6mp64_ship" ;;
    s1)  rm -f -- "$dir/__s1Exe" "$dir/__s1_sp64_ship" "$dir/__s1_mp64_ship" ;;
    h1)  rm -f -- "$dir/__h1Exe" "$dir/__h1_sp64_ship" "$dir/__h1_mp64_ship" ;;
    h2)  rm -f -- "$dir/__h2Exe" "$dir/__MW2CR" ;;
  esac
  # Call of Duty (OpenGL), COD1_GLDIRECT (on by default; 0 = Apple's OpenGL): GLDirect 5
  # (github.com/MrRendroc/gldirect, MIT: Mesa's OpenGL on Direct3D 9) as its
  # opengl32, so it draws through the engine's DXVK like Call of Duty 2 instead of
  # Apple's OpenGL (which waits for the GPU at each of ~45 vertex-buffer updates a
  # frame). Wine finds a native opengl32 only next to the executable (not on the
  # search path while its own is in the system folder), so the wrapper and its
  # settings sit in the game folder (none of the game's files change) and are
  # native for the game's two executables only (per-executable override; the
  # multiplayer's CoDMP.exe is the one GLDirect was measured with: official
  # Timedemo1, 45 → 138 fps); no3d keeps Wine's DirectDraw (the game asks it
  # for video memory) from starting its own OpenGL through it. Off: the two
  # files go (only if ours).
  # United Offensive (UO_GLDIRECT): the same engine in the same folder, its own
  # two executables (CoDUOSP.exe / CoDUOMP.exe) get the same override
  if [ "$s_id" = cod1 ] || [ "$s_id" = uo ]; then
    wmgl_ready=0
    gld_ready=0
    if [ "$wmgl_active" = 1 ] && [ -n "${wmgl_engine:-}" ]; then
      wmgl_ready=1
      for f in opengl32.dll winemetalgl.dll; do
        [ -f "$dir/$f" ] && [ ! -w "$dir/$f" ] && chmod u+w "$dir/$f" 2>/dev/null || true
        if ! cmp -s "$kit/payload/steam/cod1-wmgl/$f" "$dir/$f"; then
          if ! cp -f "$kit/payload/steam/cod1-wmgl/$f" "$dir/$f" 2>/dev/null; then
            printf '%s\n' "Warning: could not write WineMetalGL $f to $dir; falling back." >> "$log"
            wmgl_ready=0; wmgl_active=0; wmgl_engine=; break
          fi
        fi
      done
    fi
    if [ "$wmgl_ready" = 1 ]; then
      # Remove stale GLDirect config when WineMetalGL is active
      [ -f "$dir/gldirect.ini" ] && [ -f "$kit/payload/steam/cod1-gl/gldirect.ini" ] &&
        cmp -s "$kit/payload/steam/cod1-gl/gldirect.ini" "$dir/gldirect.ini" && rm -f "$dir/gldirect.ini"
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v opengl32 /d native /f
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v winemetalgl /d builtin /f
      reg delete "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3dx9_43 /f
      reg delete "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3dcompiler_43 /f
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\Direct3D" /v renderer /d no3d /f
      if [ "${WMGL_SOFTWARE_GAMMA:-1}" != 0 ]; then
        mkdir -p "$home/cache/steam-$s_id"
        wmgl_gamma_file="$home/cache/steam-$s_id/wmgl-gamma-$$.bin"
        dd if=/dev/zero of="$wmgl_gamma_file" bs=4096 count=1 2>/dev/null || wmgl_gamma_file=
      fi
    else
      # Clean up any staged WineMetalGL files before falling back to GLDirect or Apple OpenGL
      for f in opengl32.dll winemetalgl.dll; do
        [ -f "$dir/$f" ] && [ -f "$kit/payload/steam/cod1-wmgl/$f" ] &&
          cmp -s "$kit/payload/steam/cod1-wmgl/$f" "$dir/$f" && rm -f "$dir/$f"
      done
      reg delete "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v winemetalgl /f
      if steam_gldirect && [ -f "$kit/payload/steam/cod1-gl/opengl32.dll" ]; then
        # GLDirect 5 imports d3dx9_43.dll and compiles fx_2_0 HLSL effects via
        # d3dcompiler_43.dll. Wine 8.16's builtin d3dcompiler_43 (vkd3d) cannot
        # compile fx_2_0 effects, leaving fresh prefixes (without a newer DirectX
        # June 2010 game installed) at a 100% black screen while audio/input work.
        # Ensure Microsoft's verified native DLLs before activating GLDirect.
        gld_d3dx9= gld_d3dc=
        if sil_dx_ensure d3dx9_43 "$dir"; then gld_d3dx9=$SIL_DX_DLL; fi
        if sil_dx_ensure d3dcompiler_43 "$dir"; then gld_d3dc=$SIL_DX_DLL; fi
        if [ -n "$gld_d3dx9" ] && [ -n "$gld_d3dc" ]; then
          cmp -s "$gld_d3dx9" "$WINEPREFIX/drive_c/windows/syswow64/d3dx9_43.dll" ||
            cp "$gld_d3dx9" "$WINEPREFIX/drive_c/windows/syswow64/d3dx9_43.dll"
          cmp -s "$gld_d3dc" "$WINEPREFIX/drive_c/windows/syswow64/d3dcompiler_43.dll" ||
            cp "$gld_d3dc" "$WINEPREFIX/drive_c/windows/syswow64/d3dcompiler_43.dll"
          gld_ready=1
        else
          printf '%s\n' "Warning: native d3dx9_43.dll / d3dcompiler_43.dll unavailable (offline); falling back to Apple OpenGL so $s_name does not render black." >> "$log"
        fi
      fi
      if [ "$gld_ready" = 1 ]; then
        for f in opengl32.dll gldirect.ini; do
          [ -f "$dir/$f" ] && [ ! -w "$dir/$f" ] && chmod u+w "$dir/$f" 2>/dev/null || true
          if ! cmp -s "$kit/payload/steam/cod1-gl/$f" "$dir/$f"; then
            if ! cp -f "$kit/payload/steam/cod1-gl/$f" "$dir/$f" 2>/dev/null; then
              printf '%s\n' "Warning: could not write $f to $dir; falling back to Apple OpenGL." >> "$log"
              gld_ready=0; break
            fi
          fi
        done
      fi
      if [ "$gld_ready" = 1 ]; then
        reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v opengl32 /d native /f
        reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3dx9_43 /d native /f
        reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3dcompiler_43 /d native /f
        reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\Direct3D" /v renderer /d no3d /f
        mkdir -p "$home/cache/steam-cod1/gld"
        gld_cache="$home/cache/steam-cod1/gld"
        export GLD_SHADER_CACHE="Z:${gld_cache//\//\\}"
        export GLD_ASYNC_EFFECTS="${GLD_ASYNC_EFFECTS:-1}"
        export GLD_CINEMATIC_FIX="${GLD_CINEMATIC_FIX:-1}"
        export GLD_SOFTWARE_GAMMA="${GLD_SOFTWARE_GAMMA:-1}"
      else
        if [ "$mtld3d_active" = 1 ]; then
          mtld3d_active=0
          mtld3d_engine=
          clear_env MTLD3D_CONFIG
          clear_env RUST_LOG
        fi
        export SIL_REAPPLY_GAMMA=1
        set_env __CX_UNIX_SIL_REAPPLY_GAMMA 1
        for f in opengl32.dll gldirect.ini; do
          [ -f "$dir/$f" ] && [ -f "$kit/payload/steam/cod1-gl/$f" ] && cmp -s "$kit/payload/steam/cod1-gl/$f" "$dir/$f" && rm -f "$dir/$f"
        done
        reg delete "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v opengl32 /f
        reg delete "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3dx9_43 /f
        reg delete "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v d3dcompiler_43 /f
        reg delete "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\Direct3D" /v renderer /f
      fi
    fi
  fi
  # Wine's mouse look (winemac patch) keeps the Mac cursor detached while the
  # game hides it; without it every recentring warps the Mac cursor and aiming
  # feels heavy. Modern Warfare 2 and 3 draw their menus' pointer from Wine's
  # cursor position, which jumped to the centre whenever the mouse stopped
  # (Wine then asked the detached Mac cursor): 2 keeps Wine's position
  # (wine-winemac-mouselook-position.patch). Ghosts / AW: off, as for Ghosts'
  # campaign. WINE_MAC_MOUSELOOK in settings.conf wins.
  # The other games draw their menu pointer the same way (Black Ops' jumped
  # to the centre too): 2 for all but Ghosts / Advanced Warfare.
  case "$s_kind" in
    iw6|s1) export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-0}" ;;   # until tested in AW
    *)      export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}" ;;
  esac
  # Black Ops III checks for Media Foundation's video decoders ("requires the
  # Windows Media Feature Pack"): as for BOIII, register winegstreamer if this
  # prefix predates it, share Metal's compiled cache with BOIII, and point
  # GStreamer at the engine's plugins in lib64.
  if [ "$s_kind" = t7 ]; then
    bo3_shared_metal "$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)dxmt"
    ensure_winegstreamer
    export GST_PLUGIN_SYSTEM_PATH_1_0="$engine/lib64/gstreamer-1.0" GST_PLUGIN_PATH_1_0= \
           GST_REGISTRY_1_0="$home/cache/gstreamer-registry.bin"
  fi
  # 32-bit games: 4 GB of address space instead of 2 (as Plutonium's
  # bootstrapper has). Steam's executables are not large-address-aware and
  # World at War ran out of memory under DXVK at 1440p (std::bad_alloc).
  case "$s_api" in gl|d3d9|d3d11) set_env WINE_LARGE_ADDRESS_AWARE 1 ;; *) clear_env WINE_LARGE_ADDRESS_AWARE ;; esac
  # DXVK's logs go to Siliconium's logs, not into the game's folder
  mkdir -p "$home/logs/dxvk"; set_env DXVK_LOG_PATH "Z:${home//\//\\}\\logs\\dxvk"
  marker="$home/cache/$steam_cache_tag/.started-$s_part"; mkdir -p "$home/cache/$steam_cache_tag"
  [ -n "${s_client:-}" ] && [ "${s_client:-}" != own ] && marker="$home/cache/$steam_cache_tag/.started-$s_client"
  first=1; [ -f "$marker" ] && first=0
  steam_args "${dw:-}" "${dh:-}" "${hz:-}" "$first"
  if [ "${s_client:-}" = cod4x ]; then
    # CoD4X keeps its profiles in its AppData folder (fs_savepath
    # %LOCALAPPDATA%\CallofDuty4MW: players\profiles\<name>, seen on its first
    # start 2026-11-21), not in the game's folder: its settings go there
    mkdir -p "$c4_home/players/profiles"
    steam_config "$c4_home" "${dw:-}" "${dh:-}" "${hz:-}" "$home/cache/steam-$s_id/$s_client-home"
  elif [ "${s_client:-}" = iw7mod ]; then
    # IW7-Mod moves the game's profile to <game>\iw7-mod\players2 (its
    # filesystem.cpp) and writes the dvars without a readable name as the game
    # does (setcl <checksum>): the same two values, in its profile
    steam_config "$dir/iw7-mod" "${dw:-}" "${dh:-}" "${hz:-}" "$home/cache/steam-$s_id/$s_client-home"
  elif [ "${s_client:-}" = iw6x ] || [ "${s_client:-}" = s1x ]; then
    # IW6X and S1X Client keep their profiles directly in <game>/players2/
    # (no subfolder redirect), writing both config.cfg and config_mp.cfg.
    steam_config "$dir" "${dw:-}" "${dh:-}" "${hz:-}" "$home/cache/steam-$s_id/$s_client-home"
  elif [ -n "${dir:-}" ]; then
    steam_config "$dir" "${dw:-}" "${dh:-}" "${hz:-}" "$home/cache/$steam_cache_tag"
  fi
  # Controller aim as on the consoles (after steam_config so first-start profiles exist)
  case "$s_kind" in
    t6)  for c in "$dir"/players/*.cfg; do console_aim "$c"; done ;;
    iw6) for c in "$dir"/players2/*.cfg; do console_aim "$c"; done ;;
  esac
  # shellcheck disable=SC2206
  [ -n "${GAME_ARGS:-}" ] && s_argv+=($GAME_ARGS)
  if [ -z "${s_client:-}" ] || [ "${s_client:-}" = own ]; then steam_mod_args "$dir"; fi
  # CB Launcher builds IW7-Mod's arguments from its own game settings.
  # Horizon MW without Steam and H2-Mod offline Campaign.
  [ "${s_client:-}" = horizonmw ] && s_argv+=(-multiplayer -nosteam)
  [ "$s_exe" = h2-mod.exe ] && s_argv+=(-singleplayer)
  if [ -n "${sil_connect_server:-}" ] && { [ "${s_client:-}" = cod4x ] || [ "${s_client:-}" = horizonmw ]; } \
     && [ "${cod4x_bots:-0}" != 1 ] && [ "${hmw_open_launcher:-0}" != 1 ]; then
    [ -n "${sil_fs_game:-}" ] && s_argv+=(+set fs_game "$sil_fs_game")
    s_argv+=(+connect "$sil_connect_server")
  fi
  # Frame statistics (MVKCACHE_FPS) for the OpenGL games, which do not go
  # through MoltenVK: Wine's own frame-rate trace (every few seconds)
  [ -n "${MVKCACHE_FPS:-}" ] && [ "$s_api" = gl ] && [ "$WINEDEBUG" = -all ] && export WINEDEBUG=-all,+fps
  if [ "${hmw_open_launcher:-0}" = 1 ]; then
    # Pre-link the chosen MWR MP folder in HMW Launcher 2.x's registry settings
    # (using sil_winpath so paths with trailing spaces map to a clean drive letter),
    # flush all hmw-mod.exe DXMT/display/fullscreen overrides so clicking Play
    # inside HMW Launcher also gets every Siliconium patch, and launch HMW
    # Launcher 2.x with DOTNET_EnableWriteXorExecute=0 (avoids .NET 8 0x80131506).
    if [ -n "${dir:-}" ]; then
      hmw_win_dir=$(sil_winpath "$dir")
      reg add 'HKCU\SOFTWARE\HorizonMW\Launcher' /v InstallDirectory /t REG_SZ /d "$hmw_win_dir" /f
      reg add 'HKCU\SOFTWARE\HorizonMW\Launcher' /v IsFirstRun /t REG_DWORD /d 0 /f
      reg add 'HKCU\SOFTWARE\HorizonMW\Launcher' /v JsonMigrationCompleted /t REG_DWORD /d 1 /f
    fi
    reg_flush
    "$WINESERVER" -k 2>/dev/null; "$WINESERVER" -w 2>/dev/null
    hmw_llog="$home/logs/horizonmw-launcher.log"
    log_cap "$hmw_llog"
    printf '%s\n' "--- $(date) HMW Launcher ($hmw_launcher_dir)" >> "$hmw_llog"
    printf '==> %s\n' "Starting HMW Launcher..."
    sil_prepare_classic_qos_env
    (cd "$hmw_launcher_dir" && \
      env -u WINELOADER -u SIL_BO2_TRANSPARENT_CURSOR \
          DOTNET_EnableWriteXorExecute=0 COMPlus_EnableWriteXorExecute=0 \
          ${sil_classic_qos_env_kv[@]+"${sil_classic_qos_env_kv[@]}"} \
          "$plain_wine" "./$hmw_launcher_exe" >> "$hmw_llog" 2>&1 &)
    sleep 3
    while sil_wine_running 'hmw launcher\.exe|hmw updater\.exe|hmw-mod\.exe'; do sleep 2; done
    "$WINESERVER" -k 2>/dev/null; "$WINESERVER" -w 2>/dev/null
    copy_release
    exit 0
  fi
  reg_flush
  # A Steam opened meanwhile (the app's Open Steam) would not have this
  # environment: close it, Steam starts again below. Keep CB Launcher alive
  # when launching IW7-Mod, IW6X, or S1X Client so the shared wineserver
  # named pipe stays connected.
  case "${s_client:-}" in
    iw7mod|iw6x|s1x) ;;
    *)
      "$WINESERVER" -k 2>/dev/null; "$WINESERVER" -w 2>/dev/null
      declare -F configure_ds4_cx_env >/dev/null 2>&1 && configure_ds4_cx_env "$WINEPREFIX" || true ;;
  esac
  console=/nonexistent cseen=0
  # Steam for Windows starts the Steam Library's games; the community clients
  # (s_client) start their own executable without it. CoD4X too, but a CoD4X
  # server can require Steam (the server's sv_steamforce, set by its admin;
  # default off): it asks the game for a Steam ticket and drops a player
  # without Steam ("Steam is not installed/running…"), on Windows too. So when
  # Steam for Windows is installed in this prefix and signs in by itself (a
  # remembered account), it runs in the background while CoD4X plays, as on
  # Windows; COD4X_STEAM=0: never. Without it CoD4X plays as before, on the
  # servers that do not require Steam.
  use_steam=1
  if [ -n "${s_client:-}" ]; then
    use_steam=0
    [ "${cod4x_bots:-0}" != 1 ] && [ "$s_client" = cod4x ] && on COD4X_STEAM && [ -f "$steamdir/Steam.exe" ] &&
      grep -q '^"AutoLoginUser"="[^"]' "$WINEPREFIX/user.reg" 2>/dev/null && use_steam=1
  fi
  printf '%s\n' "--- $(date) $s_name: ${s_argv[*]:-}" >> "$log"
  if [ "$s_id" = bo2 ]; then
    printf 'Siliconium: BO2 preflight (mode=%s exe=%s xaudio2_7=%s lang=%s cmn_root=%s steam_api=%s)\n' \
      "${s_client:-steam}:$s_part" "$s_exe" "${bo2_xa_mode:-builtin}" "${bo2_loc_eff:-?}" "${bo2_sound_ok:-?}" "${bo2_steam_api_info:-?}" >> "$log"
  fi
  if [ "$s_id" = waw ]; then
    printf 'Siliconium: WaW preflight (mode=%s exe=%s WAW_XAUDIO=%s xaudio2_0=%s WAW_PERF_TUNE=%s mod=%s)\n' \
      "${s_client:-steam}:$s_part" "$s_exe" "${WAW_XAUDIO:-1}" "${waw_xa_status:-builtin/disabled}" "${WAW_PERF_TUNE:-1}" "${m_mod:-none}" >> "$log"
  fi
  ctl_pad_mode=${s_pad:-native}
  [ "$ctl_pad_mode" = map ] && ! on CONTROLLER_MAP && ctl_pad_mode=map-off
  declare -F sil_log_controller_preflight >/dev/null 2>&1 && sil_log_controller_preflight "$log" "$ctl_pad_mode" "${m_mod:-none}"
  [ "$wmgl_active" = 1 ] && printf '%s\n' "Siliconium: WineMetalGL 4.9.1 active (direct OpenGL -> Metal${wmgl_gamma_file:+, GPU gamma LUT})" >> "$log"
  [ "$mtld3d_active" = 1 ] && [ -n "${mtld3d_engine:-}" ] && printf '%s\n' "Siliconium: mtld3d v0.15.5 active (direct Direct3D 9 -> Metal, api=$s_api)" >> "$log"
  [ -n "${c1p_ver:-}" ] && printf '%s\n' "Siliconium: COD1Plus $c1p_ver active (APFS clone: $dir)" >> "$log"
  if [ "${m_mod:-}" = t7patch ]; then
    printf 'Siliconium: T7 Patch %s prepared for %s\n' "$(awk 'NR==1 {print $2}' "$m_store/t7patch/files/t7patch.files")" "$s_exe" >> "$log"
  elif [ "${m_mod:-}" = cleanops ] && [ -f "$dir/d3d11.dll" ]; then
    printf 'Siliconium: Clean Ops %s prepared for %s (s_own=%s, hot_pages=%s/%s)\n' \
      "$(steam_mod_pe_ver "$dir/d3d11.dll" 2>/dev/null || echo unknown)" "$s_exe" "${s_own:-0}" \
      "${SIL_ROSETTA_HOT_PAGES:-auto}" "${X87_JIT_HOT_PAGES:-default}" >> "$log"
  fi
  [ -n "${m2e_ver:-}" ] && printf '%s\n' "Siliconium: MW2 Enhanced $m2e_ver active${m_start:+ (combined with IW-Pad)}" >> "$log"
  if [ -n "${mw2e_dx12_engine:-}" ]; then
    printf 'Siliconium: MW2 Enhanced DirectX 12 active (%s, metalfx=%s, d3dcompiler_47=%s%s)\n' \
      "${m2e_dx12_chip_summary:-Apple Silicon}" "${m2e_dx12_metalfx:-0}" "${m2e_dx12_d3dc:-0}" \
      "$([ "${m2e_dx12_fsr3_mapped:-0}" = 1 ] && printf ', fsr3->metalfx=1' || true)" >> "$log"
  elif [ "${m2e_dx12_missing_gptk4:-0}" = 1 ]; then
    printf '%s\n' "Siliconium: MW2 Enhanced DirectX 12 requires Apple GPTK 4; disabled in-game DX12/upscaling and fell back to Direct3D 9." >> "$log"
  elif [ "${m2e_dx12_sanitized:-0}" = 1 ]; then
    printf '%s\n' "Siliconium: Reset MW2 Enhanced in-game DX12/upscaling settings (directx12/d3d9on12/fsr3/dlss=0) because DirectX 12 is off in MW2 Settings." >> "$log"
  fi
  [ -n "${m_iwpad_warn:-}" ] && { printf '%s\n' "Siliconium: $m_iwpad_warn" >> "$log"; printf '==> %s\n' "$m_iwpad_warn"; }
  [ "${m_iwpad_auto:-0}" = 1 ] && printf '%s\n' "Siliconium: using bundled IW-Pad controller adapter (iw-pad32-auto.dll)" >> "$log"
  [ "${m_iwpad_auto64:-0}" = 1 ] && printf '%s\n' "Siliconium: using bundled IW-Pad controller adapter (iw-pad64-auto.dll)" >> "$log"
  # "Set Optimal Settings?" / "Run In Safe Mode?": answered No as they appear
  # (kit/tools/dialog-guard.c), so the settings are never replaced
  guard="$kit/payload/steam/dialog-guard.exe"
  guard_pid= pad_pid= bots_pid=
  # Only trust a new log. An earlier failed scan must never enable a second
  # input path alongside a successful launch. Covers every IW-Pad title
  # (CoD1, UO, CoD2, WaW, MW2, MW3).
  iwpad_check=
  iwpad_before=
  if [ "${m_start:-}" = iw-pad.exe ]; then
    # The adapter renames its previous log before opening the next one.
    if [ ! -e "$dir/iw-pad.log" ] || iwpad_before=$(stat -f %i "$dir/iw-pad.log" 2>/dev/null); then
      iwpad_check=1
    fi
  fi
  miles_prior=
  steam_cleanup() {
    if [ -n "$miles_prior" ]; then
      /usr/bin/python3 -I "$kit/tools/miles-audio.py" restore "$miles_cfg" "$miles_prior" 2>> "$log"
    fi
    [ -n "${guard_pid:-}" ] && kill "$guard_pid" 2>/dev/null || true
    stop_focus_helper
    [ -n "$pad_pid" ] && kill "$pad_pid" 2>/dev/null || true
    [ -n "$bots_pid" ] && kill "$bots_pid" 2>/dev/null || true
    release_displaymode
    if [ "${SIL_REAPPLY_GAMMA:-0}" = 1 ] || [ "${s_id:-}" = cod1 ] || [ "${s_id:-}" = uo ]; then
      "$kit/tools/displaymode" restore-gamma 2>/dev/null || true
    fi
    [ "${m_mod:-none}" = cod1plus ] && [ -s "$dir/cod1reloaded.log" ] && cp -f "$dir/cod1reloaded.log" "$home/logs/cod1plus.log" 2>/dev/null || true
    [ -n "${wmgl_gamma_file:-}" ] && rm -f "$wmgl_gamma_file" 2>/dev/null || true
    if [ "${wmgl_active:-0}" = 1 ] && [ -n "${dir:-}" ]; then
      for f in opengl32.dll winemetalgl.dll; do
        [ -f "$dir/$f" ] && [ -f "$kit/payload/steam/cod1-wmgl/$f" ] &&
          cmp -s "$kit/payload/steam/cod1-wmgl/$f" "$dir/$f" && rm -f "$dir/$f" 2>/dev/null || true
      done
    fi
    mtld3d_save_cache
    if [ -z "${s_client:-}" ] || [ "${s_client:-}" = own ]; then steam_mod_remove "$dir"; fi
    copy_release
    if [ -n "${bo3_lock:-}" ]; then rm -f "$bo3_lock"; bo3_lock=; fi
    true
  }
  add_exit_hook steam_cleanup
  if [ "$use_steam" = 1 ]; then
    # Steam on its normal loader, never the game bundle. CoD4X can
    # still play on servers that don't require a Steam account.
    . "$kit/tools/steam-session.sh"
    if [ -n "${s_client:-}" ]; then
      if ! env -u WINELOADER bash "$kit/steam.sh" ready optional; then
        printf '%s\n' "--- $(date) No Steam session. Starting $s_name without Steam." >> "$log"
        use_steam=0
      fi
    else
      env -u WINELOADER bash "$kit/steam.sh" ready || exit 1
    fi
  fi
  if [ "$use_steam" = 1 ] && [ -z "${s_client:-}" ]; then
    . "$kit/tools/steam-registration.sh"
    steam_register_classic
    # Verify again after first-run setup. One reconnect at most. Never
    # send a second activation request or run a game against a dead client.
    if ! steam_ready; then
      printf '==> Reconnecting to Steam…\n'
      env -u WINELOADER bash "$kit/steam.sh" ready reconnect || exit 1
      steam_ready || die "Steam disconnected before $s_name could start. Open Steam and sign in again."
    fi
    console="$steamdir/logs/console_log.txt"
    cseen=$(wc -l 2>/dev/null < "$console" | tr -d ' '); cseen=${cseen:-0}
  fi
  printf '==> Starting %s…\n' "$s_name"
  if [ -f "$guard" ]; then
    env -u WINELOADER "$plain_wine" "$guard" 21600 > /dev/null 2>&1 &
    guard_pid=$!
  fi
  # Controllers in the games without controller support on PC: played as
  # keyboard and mouse (kit/tools/pad-mapper.c); CONTROLLER_MAP=0 turns it off
  if [ "$s_id" = waw ]; then
    printf 'Siliconium: WaW %s input=%s launcher=%s\n' "$s_part" "$s_pad" "${m_start:-game}" >> "$log"
  fi
  unset SIL_COD1_MP_STICK
  steam_start_pad_mapper() {   # [startup|runtime]
    local mode=${1:-startup}
    [ -z "${pad_pid:-}" ] || return 0
    on CONTROLLER_MAP && [ -f "$kit/payload/steam/pad-mapper.exe" ] || return 1
    # Call of Duty 4, Modern Warfare 2 and 3: every button holds a numpad
    # key bound to its exact command in the game's settings
    # (steam_pad_binds); the keyboard keeps the player's bindings.
    # In runtime fallback mode (after the game has already loaded its config),
    # never edit saved configs underneath the running process: match numpad
    # keys only if already bound at startup, else use stock PC bindings.
    pad_ads=
    if [ "$s_id" = waw ]; then
      # Keep the previous mapper layout if already bound. A new
      # retail profile has no keypad bindings until after launch.
      pad_ads=$(steam_waw_mapper_layout)
    elif [ "$s_kind" = iw ]; then
      if [ "$mode" = runtime ]; then
        local sp_cfg= iw_sub= iw_prof=
        case "$s_id" in
          mw3) sp_cfg="$(steam_subdir "$dir" players2)/config.cfg" ;;
          mw2) sp_cfg="$(steam_subdir "$dir" players)/config.cfg" ;;
          cod4)
            if [ -n "${c4_home:-}" ]; then iw_sub="$c4_home/players"
            else iw_sub=$(steam_subdir "$dir" players); fi
            iw_prof=$(tr -d '\r\n' < "$iw_sub/profiles/active.txt" 2>/dev/null || true)
            [ -n "$iw_prof" ] && sp_cfg="$iw_sub/profiles/$iw_prof/config.cfg" ;;
        esac
        if [ -n "$sp_cfg" ] && LC_ALL=C grep -Eiq '^bind[[:space:]]+KP_INS[[:space:]]+"\+speed_throw"' "$sp_cfg" 2>/dev/null; then
          pad_ads=keys
        fi
      else
        pad_ads=keys
        # (CoD4X: the profiles in its AppData folder, c4_home. No comment
        # inside the <( ) below: macOS's bash 3.2 parses it again when it
        # runs, and an apostrophe in a comment there ended the whole
        # Steam block with "bad substitution" in 1.1.0 and 1.1.1)
        while IFS= read -r c; do steam_pad_binds "$c"; done \
          < <(if [ -n "${c4_home:-}" ]; then find "$c4_home/players" -maxdepth 3 -name 'config*.cfg' 2>/dev/null
              else find "$(steam_subdir "$dir" players)" "$(steam_subdir "$dir" players2)" -maxdepth 3 -name 'config*.cfg' 2>/dev/null; fi)
      fi
    elif [ "$s_id" = cod1 ]; then
      if [ "$mode" = runtime ]; then
        if LC_ALL=C grep -Eiq '^bind[[:space:]]+KP_INS[[:space:]]+"\+speed"' "$(steam_cod1_profile "$dir")" 2>/dev/null; then
          pad_ads="keys q3"
        fi
      else
        # Call of Duty: the same keys, its own commands (X also holds F11)
        pad_ads=$(steam_cod1_mapper_layout "$cod1_base_dir" "$dir")
        if [ "$s_part" = mp ]; then
          printf 'Siliconium: CoD1 Multiplayer controller mapper (%s)\n' "$pad_ads" >> "$log"
          if [ "${wmgl_active:-0}" = 1 ]; then
            export SIL_COD1_MP_STICK="SilCoD1-$$-$RANDOM-$RANDOM"
          fi
        fi
        steam_pad_binds "$(steam_cod1_profile "$dir")"
      fi
    elif [ "$s_id" = uo ]; then
      uo_dir=$(steam_subdir "$dir" uo)
      if [ "$mode" = runtime ]; then
        if LC_ALL=C grep -Eiq '^bind[[:space:]]+KP_INS[[:space:]]+"\+speed"' "$uo_dir/uoconfig.cfg" 2>/dev/null; then
          pad_ads="keys q3"
        fi
      else
        # United Offensive: as Call of Duty, its settings in uo/ (CoDUOMP.exe
        # also uses WineMetalGL's shared right-stick memory when active)
        pad_ads=$(steam_cod1_mapper_layout "$dir" "$dir")
        if [ "$s_part" = mp ]; then
          printf 'Siliconium: United Offensive Multiplayer controller mapper (%s)\n' "$pad_ads" >> "$log"
          if [ "${wmgl_active:-0}" = 1 ]; then
            export SIL_COD1_MP_STICK="SilCoD1-$$-$RANDOM-$RANDOM"
          fi
        fi
        for c in "$uo_dir/uoconfig.cfg" "$uo_dir/uoconfig_mp.cfg"; do steam_pad_binds "$c"; done
      fi
    elif [ "$s_id" = cod2 ]; then
      cod2_main=$(steam_subdir "$dir" main)
      cod2_players=$(steam_subdir "$cod2_main" players)
      if [ "$mode" = runtime ]; then
        local cod2_prof=
        [ -f "$cod2_players/active.txt" ] && cod2_prof=$(tr -d '\r\n' < "$cod2_players/active.txt" 2>/dev/null || true)
        if [ -n "$cod2_prof" ] && LC_ALL=C grep -Eiq '^bind[[:space:]]+KP_INS[[:space:]]+"\+speed"' "$cod2_players/$cod2_prof/config.cfg" 2>/dev/null; then
          pad_ads="keys q3"
        fi
      else
        # Call of Duty 2: as Call of Duty; its settings are in the
        # profiles it makes on the first start (main/players)
        pad_ads="keys q3"
        while IFS= read -r c; do steam_pad_binds "$c"; done \
          < <(find "$cod2_players" -maxdepth 3 -name 'config*.cfg' 2>/dev/null)
      fi
    fi
    pad_log=/dev/null
    [ -z "${SIL_COD1_MP_STICK:-}" ] || pad_log=$log
    env -u WINELOADER "$plain_wine" "$kit/payload/steam/pad-mapper.exe" 21600 $pad_ads >> "$pad_log" 2>&1 &
    pad_pid=$!
  }
  case "$s_pad" in
    map) steam_start_pad_mapper || true ;;
  esac
  if [ "${cod4x_bots:-0}" = 1 ]; then
    pkill -f 'cod4x18_dedrun\.exe' 2>/dev/null || true
    # Prevent macOS App Nap from pausing the background Wine server window
    defaults write com.codeweavers.CrossOver.wineloader NSAppSleepDisabled -bool YES 2>/dev/null || true
    bw_map=${COD4X_BOTS_MAP:-mp_crash}
    [[ $bw_map =~ ^[A-Za-z0-9_]+$ ]] || bw_map=mp_crash
    bw_mode=${COD4X_BOTS_MODE:-war}
    case "$bw_mode" in war|dm|dom|sd|koth|sab) ;; *) bw_mode=war ;; esac
    bw_rot="map $bw_map"
    for _m in mp_crash mp_shipment mp_killhouse mp_crossfire mp_strike mp_backlot mp_vacant mp_overgrown mp_broadcast; do
      [ "$_m" = "$bw_map" ] || bw_rot="$bw_rot map $_m"
    done
    printf '==> %s\n' "Starting local Bot Warfare server ($bw_map)…"
    (cd "$dir" && exec env -u WINELOADER "$plain_wine" ./cod4x18_dedrun.exe \
      +set dedicated 1 +set sv_lanonly 1 +set net_port 28965 \
      +set sv_maxclients 18 +set com_hunkmegs 256 +set sv_fps 20 +set fs_game mods/mp_bots \
      +exec localbotserver.cfg +set g_allowVote 1 +set rcon_password bots \
      +set g_gametype "$bw_mode" +set sv_mapRotation "$bw_rot" +map "$bw_map" \
      > "$home/logs/cod4x-bots-server.log" 2>&1) &
    bots_pid=$!
    /usr/bin/python3 -I - <<'PY' || true
import socket, time
for _ in range(35):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(0.8)
    try:
        s.sendto(b"\xff\xff\xff\xffgetinfo sil\n", ("127.0.0.1", 28965))
        data, _ = s.recvfrom(4096)
        if b"infoResponse" in data:
            break
    except Exception:
        time.sleep(1)
    finally:
        s.close()
PY
    s_argv+=(+connect 127.0.0.1:28965)
    printf '%s\n' "--- $(date) CoD4X local Bot Warfare server started (127.0.0.1:28965)" >> "$log"
  fi
  # Use the existing launch stream for context. Only the global monitor
  # creates a crash report, and only on a fatal exception.
  if [ "$s_id" = wwii ] && on WW2_DIAGNOSTICS; then
    wwii_mode=$s_part
    case "$s_part ${GAME_ARGS:-} " in "mp"*' +zombiesMode 1 '*) wwii_mode=zm ;; esac
    wwii_cache=$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null || true)
    SIL_WWII_CACHE="${DXMT_SHADER_CACHE_PATH:-${wwii_cache%/}/dxmt}" \
      /usr/bin/python3 -I "$kit/tools/wwii-context.py" "$wwii_mode" "$dir" "${wwii_netstate:-default}" >> "$log" 2>/dev/null || true
  fi
  t7_failed=0 t7_attempt=1
  t7_check_until=
  cleanops_dll_sha= cleanops_restart_waited=0
  if [ "${m_mod:-}" = t7patch ]; then
    t7_process_log="$steamdir/logs/gameprocess_log.txt"
    steam_t7patch_begin
  elif [ "${m_mod:-}" = cleanops ] && [ -f "$dir/d3d11.dll" ]; then
    cleanops_dll_sha=$(shasum -a 256 "$dir/d3d11.dll" 2>/dev/null | cut -d' ' -f1)
  fi
  if [ "${s_client:-}" = iw7mod ] || [ "${s_client:-}" = iw6x ] || [ "${s_client:-}" = s1x ]; then
    printf 'Siliconium: %s via CB Launcher\n' "$s_name" >> "$log"
    cbl_qos_dyld=$(sil_classic_qos_dyld)
    SIL_CLASSIC_QOS_DYLD="$cbl_qos_dyld" sil_cbl_play_game "${cbl_game_key:-iw}" "$dir" "$plain_wine" "${cbl_play_mode:-}" || die "$cbl_error"
  elif [ "$s_own" = 1 ]; then
    steam_miles_audio env -u WINELOADER "$engine/lib/wine/x86_64-unix/wine"
    # BO3 uses one executable for every mode and has no in-game switch relay.
    if [ "$s_id" != bo3 ]; then
      mkdir -p "$WINEPREFIX/drive_c/users/Public/Siliconium/relay" &&
        : > "$WINEPREFIX/drive_c/users/Public/Siliconium/relay/bypass-$s_app"
    fi
    sil_prepare_classic_qos_env
    steam_launch_via_client() {
      (cd "$steamdir" && env -u WINELOADER ${sil_classic_qos_env_kv[@]+"${sil_classic_qos_env_kv[@]}"} "$engine/lib/wine/x86_64-unix/wine" Steam.exe -applaunch "$s_app" ${s_argv[@]+"${s_argv[@]}"} >> "$log" 2>&1 &)
    }
    steam_launch_via_client
  else
    # Call of Duty and Call of Duty 2 load steam.dll by name ("Failed to find
    # Steam." otherwise): Steam's folder on their search path, as when Steam
    # starts them. Offline "Your Own Game Files" (s_client=own) run without
    # SteamAppId/SteamGameId so retail/disc/offline folders work cleanly.
    steam_env=()
    [ "${s_client:-}" != own ] && steam_env=(SteamAppId="$s_app" SteamGameId="$s_app")
    [ "$s_kind" = q3 ] && steam_env+=(WINEPATH='C:\Program Files (x86)\Steam')
    # 64-bit Rosetta hardware execution breakpoint emulation (ntdll.so SIL_HWBP64=1,
    # zero guest memory writes via PROT_READ NX + near-slab shadow basic blocks):
    # required by Arxan's DR0-DR3 (DR7=0x155) Demonware sign-in path in Steam
    # Advanced Warfare MP/Exo Zombies (s1_mp64_ship.exe) and Ghosts MP (iw6mp64_ship.exe).
    [ "${sil_hwbp64_active:-0}" = 1 ] && steam_env+=(SIL_HWBP64=1)
    # Always pass IWPAD_EXE="$s_exe" when launching via iw-pad.exe (CoD1, UO,
    # CoD2, WaW, MW2, MW3) so case-mismatched or multi-exe folders launch the
    # exact target executable. Because iw-pad.exe skips creating
    # noship_create_steam_appid.txt when IWPAD_EXE is set, create it here for
    # MW2/MW3 (already tracked in md_extra and removed cleanly on exit).
    if [ "${m_start:-}" = iw-pad.exe ] && [ -n "${s_exe:-}" ]; then
      steam_env+=(IWPAD_EXE="$s_exe")
      _iwpad_icons=${IWPAD_ICONS:-${WAW_IWPAD_ICONS:-}}
      [ -n "$_iwpad_icons" ] && steam_env+=(IWPAD_ICONS="$_iwpad_icons")
      for _iwpad_var in IWPAD_SENSITIVITY IWPAD_DEADZONE IWPAD_INVERT IWPAD_RUMBLE IWPAD_BUTTON_LAYOUT IWPAD_STICK_LAYOUT; do
        _iwpad_val=${!_iwpad_var:-}
        case "$_iwpad_val" in
          ''|auto|AUTO) ;;
          *) steam_env+=("$_iwpad_var=$_iwpad_val") ;;
        esac
      done
      if [ "$s_id" = mw2 ] || [ "$s_id" = mw3 ]; then
        [ -e "$dir/noship_create_steam_appid.txt" ] || : > "$dir/noship_create_steam_appid.txt" 2>/dev/null || true
      fi
    fi
    game_wine=$wine game_unset=
    # (Advanced Warfare / Infinite Warfare's engine clone, or mtld3d's D3D9->Metal
    # engine clone: each uses its own Game Mode bundle, never the main engine's WINELOADER)
    if [ -n "${aw_engine:-}" ]; then
      game_wine="$aw_engine/lib/wine/x86_64-unix/wine"
      if [ -n "${WINELOADER:-}" ] && gb=$(game_bundle "$game_wine"); then
        game_wine=$gb; steam_env+=(WINELOADER="$gb")
      else game_unset=1; fi
    elif [ -n "${wmgl_engine:-}" ]; then
      game_wine="$wmgl_engine/lib/wine/x86_64-unix/wine"
      wmgl_fps=${maxfps:-0}
      if [ "${m_mod:-none}" = cod1plus ]; then wmgl_fps=0; fi
      steam_env+=(CX_ROOT="$wmgl_engine"
                  WINEDLLPATH="$wmgl_engine/lib/wine/x86_64-windows:$wmgl_engine/lib/wine/i386-windows:$wmgl_engine/lib/wine/x86_64-unix"
                  WINEDLLOVERRIDES="${WINEDLLOVERRIDES};opengl32=n;winemetalgl=b"
                  WINEMETALGL_ARGUMENT_SAMPLERS=1
                  WINEMETALGL_THREAD_QOS=1
                  WINEMETALGL_X87=0
                  WINEMETALGL_MAX_FRAME_RATE="$wmgl_fps"
                  SIL_COD1_CINEMATIC_FIX="${WMGL_CINEMATIC_FIX:-1}"
                  SIL_WMGL_ALLOW_CUSTOM_MODES=1
                  SIL_WMGL_STRETCH="${WMGL_STRETCH:-1}")
      [ -n "${wmgl_gamma_file:-}" ] && steam_env+=(SIL_WMGL_GAMMA_FILE="$wmgl_gamma_file")
      if [ -n "${WINELOADER:-}" ] && gb=$(game_bundle "$game_wine"); then
        game_wine=$gb; steam_env+=(WINELOADER="$gb")
      else game_unset=1; fi
    elif [ -n "${mtld3d_engine:-}" ]; then
      game_wine="$mtld3d_engine/lib/wine/x86_64-unix/wine"
      steam_env+=(CX_ROOT="$mtld3d_engine"
                  WINEDLLPATH="$mtld3d_engine/lib/wine/x86_64-windows:$mtld3d_engine/lib/wine/i386-windows:$mtld3d_engine/lib/wine/x86_64-unix"
                  WINEDLLOVERRIDES="${WINEDLLOVERRIDES};d3d9=b")
      mtld3d_cache_part="$s_part"
      [ -n "${s_client:-}" ] && [ "${s_client:-}" != own ] && mtld3d_cache_part="$s_client"
      mtld3d_target="$home/cache/$steam_cache_tag/${mtld3d_cache_part}-mtld3d_shaders.bin"
      # Local on-machine cross-seeding across sibling D3D9 installs (never ships
      # copyrighted game shaders; copies only an existing local cache on this Mac).
      if [ ! -f "$mtld3d_target" ]; then
        mtld3d_seeds=()
        case "$s_id" in
          cod1) mtld3d_seeds=("$home/cache/steam-cod1/sp-mtld3d_shaders.bin" "$home/cache/steam-cod1/mp-mtld3d_shaders.bin" "$home/cache/own-cod1/"{sp,mp}-mtld3d_shaders.bin "$home/cache/steam-uo/sp-mtld3d_shaders.bin" "$home/cache/steam-uo/mp-mtld3d_shaders.bin" "$home/cache/own-uo/"{sp,mp}-mtld3d_shaders.bin) ;;
          uo)   mtld3d_seeds=("$home/cache/steam-uo/sp-mtld3d_shaders.bin" "$home/cache/steam-uo/mp-mtld3d_shaders.bin" "$home/cache/own-uo/"{sp,mp}-mtld3d_shaders.bin "$home/cache/steam-cod1/sp-mtld3d_shaders.bin" "$home/cache/steam-cod1/mp-mtld3d_shaders.bin" "$home/cache/own-cod1/"{sp,mp}-mtld3d_shaders.bin) ;;
          cod2) mtld3d_seeds=("$home/cache/steam-cod2/sp-mtld3d_shaders.bin" "$home/cache/steam-cod2/mp-mtld3d_shaders.bin" "$home/cache/own-cod2/"{sp,mp}-mtld3d_shaders.bin) ;;
          cod4) mtld3d_seeds=("$home/cache/steam-cod4/sp-mtld3d_shaders.bin" "$home/cache/steam-cod4/mp-mtld3d_shaders.bin" "$home/cache/steam-cod4/cod4x-mtld3d_shaders.bin" "$home/cache/own-cod4/"{sp,mp}-mtld3d_shaders.bin) ;;
          waw)  mtld3d_seeds=("$home/cache/t4/mtld3d_shaders.bin" "$home/cache/steam-waw/sp-mtld3d_shaders.bin" "$home/cache/steam-waw/mp-mtld3d_shaders.bin" "$home/cache/own-waw/"{sp,mp}-mtld3d_shaders.bin) ;;
          bo1)  mtld3d_seeds=("$home/cache/bo1/mtld3d_shaders.bin" "$home/cache/bo1-mp/mtld3d_shaders.bin" "$home/cache/steam-bo1/sp-mtld3d_shaders.bin" "$home/cache/steam-bo1/mp-mtld3d_shaders.bin") ;;
          mw2)  mtld3d_seeds=("$home/cache/iw4/mtld3d_shaders.bin" "$home/cache/steam-mw2/"{sp,mp}-mtld3d_shaders.bin "$home/cache/own-mw2/"{sp,mp}-mtld3d_shaders.bin) ;;
          mw3)  mtld3d_seeds=("$home/cache/iw5/mtld3d_shaders.bin" "$home/cache/steam-mw3/"{sp,mp}-mtld3d_shaders.bin "$home/cache/own-mw3/"{sp,mp}-mtld3d_shaders.bin) ;;
        esac
        for mtld3d_seed in ${mtld3d_seeds[@]+"${mtld3d_seeds[@]}"}; do
          if [ "$mtld3d_seed" != "$mtld3d_target" ] && [ -s "$mtld3d_seed" ]; then
            mkdir -p "$(dirname -- "$mtld3d_target")" && cp -f "$mtld3d_seed" "$mtld3d_target" && break
          fi
        done
      fi
      mtld3d_stage_cache "$mtld3d_target" "$dir" clean
      if [ -n "${WINELOADER:-}" ] && gb=$(game_bundle "$game_wine"); then
        game_wine=$gb; steam_env+=(WINELOADER="$gb")
      else game_unset=1; fi
    elif [ -n "${mw2e_dx12_engine:-}" ]; then
      # CrossOver's GPTK-compatible native-wine ntdll.so resolves x86_64-windows
      # builtins relative to WINELOADER ($mw2e_dx12_engine/lib/wine/x86_64-unix/wine)
      # and WINEDLLPATH ($mw2e_dx12_engine/lib/wine). Wrapping in game_bundle
      # (Siliconium Game.app/Contents/MacOS/wine, 3 dirs deeper) or setting CX_ROOT
      # causes ntdll.so to miss GPTK 4 dxgi.dll/d3d12.dll and load prefix-steam's
      # DXMT dxgi.dll instead (E_NOINTERFACE -> nat_destroy NULL fence crash).
      game_wine="$mw2e_dx12_engine/lib/wine/x86_64-unix/wine"
      mw2e_dlss_win=$(steam_mod_dospath "$dir/mw2coop/dlss" 2>/dev/null || sil_winpath "$dir/mw2coop/dlss" 2>/dev/null || true)
      declare -F sil_dx12_os_build >/dev/null 2>&1 || . "$kit/tools/dx12-common.sh"
      mw2e_os_build=$(sil_dx12_os_build)
      mw2e_cache_suffix="com.siliconium.mw2e-dx12-m${m2e_dx12_mtl4:-0}-${mw2e_os_build:-macos}"
      steam_env+=(WINELOADER="$game_wine"
                  WINEDLLPATH="$mw2e_dx12_engine/lib/wine"
                  WINEDLLOVERRIDES="${WINEDLLOVERRIDES};winmm=n,b;d3dcompiler_47=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b"
                  CX_GRAPHICS_BACKEND=d3dmetal
                  CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
                  CX_APPLEGPTK_LIBD3DSHARED_PATH="$home/cache/gptk4/external/libd3dshared.dylib"
                  D3DM_MTL4="${m2e_dx12_mtl4:-0}"
                  D3DM_ENABLE_METALFX="${MW2E_METALFX:-1}"
                  D3DM_FAST_IR="${MW2E_D3DM_FAST_IR:-1}"
                  D3DM_BOUNDS_CHECK="${MW2E_D3DM_BOUNDS_CHECK:-0}"
                  D3DM_SAMPLE_NAN_TO_ZERO="${MW2E_D3DM_SAMPLE_NAN_TO_ZERO:-0}"
                  D3DM_FLUSH_POS_INF_TO_NAN="${MW2E_D3DM_FLUSH_POS_INF_TO_NAN:-0}"
                  WINE_METAL_MAX_DRAWABLES="${m2e_dx12_drawables:-3}"
                  DIRHELPER_USER_DIR_SUFFIX="$mw2e_cache_suffix")
      if [ "${m2e_dx12_metalfx:-0}" = 1 ] && [ -n "${mw2e_dlss_win:-}" ]; then
        steam_env+=(D3DM_NVNGX_PATH="$mw2e_dlss_win")
      fi
      if [ "${MAXFPS:-}" != 0 ] && mw2e_maxfps=$(sil_dx12_parse_maxfps "${maxfps:-}"); then
        steam_env+=(D3DM_MAX_FPS="$mw2e_maxfps")
      fi
    fi
    steam_miles_audio env ${game_unset:+-u WINELOADER} ${mw2e_dx12_engine:+-u CX_ROOT -u DXMT_CONFIG} ${steam_env[@]+"${steam_env[@]}"} "$game_wine"
    sil_prepare_classic_qos_env
    if [ -n "${mw2e_dx12_engine:-}" ] && [ "${SIL_DIRECT_SCANOUT:-1}" != 0 ] && [ "${MW2E_DIRECT_SCANOUT:-1}" != 0 ] &&
       [ -f "$kit/payload/dx12/libdx12-direct-scanout-x86_64.dylib" ]; then
      mw2e_ds_lib="$kit/payload/dx12/libdx12-direct-scanout-x86_64.dylib"
      mw2e_dyld=$(sil_classic_qos_dyld)
      case ":$mw2e_dyld:" in
        *":$mw2e_ds_lib:"*) ;;
        "::") mw2e_dyld="$mw2e_ds_lib" ;;
        *)    mw2e_dyld="$mw2e_dyld:$mw2e_ds_lib" ;;
      esac
      steam_env+=("DYLD_INSERT_LIBRARIES=$mw2e_dyld")
    elif [ "${#sil_classic_qos_env_kv[@]}" -gt 0 ]; then
      steam_env+=("${sil_classic_qos_env_kv[@]}")
    fi
    (cd -P -- "$dir" && env ${game_unset:+-u WINELOADER} ${mw2e_dx12_engine:+-u CX_ROOT -u DXMT_CONFIG} ${steam_env[@]+"${steam_env[@]}"} "$game_wine" "./${m_start:-$s_exe}" ${s_argv[@]+"${s_argv[@]}"} >> "$log" 2>&1 &)
  fi
  # The game is running when its executable works the CPU; Steam says right
  # away when it will not start it. Match only actual game processes, never our
  # own iw6-focus / iw6-restore helpers (which receive the exe name as an arg).
  game_pids() {
    if [ -n "${bo3_lock:-}" ]; then steam_bo3_pids; return; fi
    ps -axo pid=,args= | awk -v name="$1" 'BEGIN { n = tolower(name) } { l = tolower($0) } index(l, n) && l !~ /iw6-focus|iw6-restore\.exe|launch\.sh|awk/ { print $1 }'
  }
  game_pid=
  # CB Launcher clients (IW7-Mod, IW6X, S1X) may fetch client data files or
  # run game repairs before launching, at a low CPU load: wait up to 20 minutes.
  cbl_is_client=0
  cbl_dl_dir= cbl_dl_est_kb=0 cbl_dl_est_mb=0 cbl_dl_label= cbl_game_title=
  case "${s_client:-}" in
    iw7mod)
      cbl_is_client=1
      cbl_dl_dir="$dir/iw7-mod" cbl_dl_est_kb=385024 cbl_dl_est_mb=376
      cbl_dl_label="IW7-Mod" cbl_game_title="Infinite Warfare" ;;
    iw6x)
      cbl_is_client=1
      cbl_dl_dir="$dir/data" cbl_dl_est_kb=23552 cbl_dl_est_mb=23
      cbl_dl_label="IW6X" cbl_game_title="Ghosts" ;;
    s1x)
      cbl_is_client=1
      cbl_dl_dir="$dir/data" cbl_dl_est_kb=8397 cbl_dl_est_mb=8
      cbl_dl_label="S1X Client" cbl_game_title="Advanced Warfare" ;;
  esac
  start_wait=720; [ "$cbl_is_client" = 1 ] && start_wait=4800
  # Steam may need to finish installing the shared redistributables first.
  if [ "${m_mod:-}" = t7patch ] || [ "${m_mod:-}" = cleanops ]; then start_wait=2400; fi
  i7_t0= i7_kb0=0 i7_last_kb=0 i7_last_msg=""
  if [ "$cbl_is_client" = 1 ] && [ -n "$cbl_dl_dir" ] && [ -d "$cbl_dl_dir" ]; then
    i7_kb0=$(du -sk "$cbl_dl_dir" 2>/dev/null | awk '{print $1}')
    i7_kb0=${i7_kb0:-0}; i7_last_kb=$i7_kb0
  fi
  for _w in $(seq 1 "$start_wait"); do
    candidates=$(game_pids "$s_exe")
    if [ "$cbl_is_client" = 1 ] && [ -z "$candidates" ] && [ "$_w" -ge 40 ] &&
       [ $((_w % 8)) = 0 ] && ! sil_cbl_is_running; then
      die "CB Launcher closed before $cbl_game_title started. Check logs/cb-launcher.log."
    fi
    for pid in $candidates; do
      if [ "${m_mod:-}" = t7patch ]; then
        game_pid=$pid
        steam_t7patch_started
        break 2
      elif [ "${m_mod:-}" = cleanops ]; then
        game_pid=$pid
        break 2
      fi
      cpu=$(ps -o %cpu= -p "$pid" 2>/dev/null | tr -d ' '); cpu=${cpu%%.*}
      [ "${cpu:-0}" -gt 20 ] && { game_pid=$pid; break 2; }
    done
    if [ "$cbl_is_client" = 1 ] && [ $((_w % 8)) = 0 ] && [ -n "$cbl_dl_dir" ] && [ -d "$cbl_dl_dir" ]; then
      i7_kb=$(du -sk "$cbl_dl_dir" 2>/dev/null | awk '{print $1}'); i7_kb=${i7_kb:-0}
      if [ "$i7_kb" -gt "$i7_last_kb" ]; then
        i7_now=$(date +%s)
        [ -z "$i7_t0" ] && { i7_t0=$i7_now; i7_kb0=$i7_kb; }
        i7_mb=$((i7_kb / 1024))
        i7_dt=$((i7_now - i7_t0))
        i7_dkb=$((i7_kb - i7_kb0))
        i7_extra=""
        if [ "$i7_dt" -ge 2 ] && [ "$i7_dkb" -gt 256 ]; then
          i7_spd=$(awk -v d="$i7_dkb" -v t="$i7_dt" 'BEGIN { printf "%.1f MB/s", (d / 1024.0) / t }')
          i7_rem_kb=$((cbl_dl_est_kb - i7_kb))
          if [ "$i7_rem_kb" -gt 0 ]; then
            i7_rem=$((i7_rem_kb * i7_dt / i7_dkb))
            i7_eta=$(sil_fmt_eta "$i7_rem")
            i7_extra=" · $i7_spd · $i7_eta"
          else
            i7_extra=" · $i7_spd"
          fi
        fi
        i7_msg="Downloading $cbl_dl_label data: ${i7_mb} / ~${cbl_dl_est_mb} MB${i7_extra}"
        if [ "$i7_msg" != "$i7_last_msg" ]; then
          printf '==> %s\n' "$i7_msg"
          i7_last_msg=$i7_msg
        fi
        i7_last_kb=$i7_kb
      fi
    fi
    err=$(tail -n +$((cseen + 1)) "$console" 2>/dev/null | grep -oE "AppID $s_app.*LaunchApp failed with [A-Za-z_]+[0-9]*" | grep -oE '[A-Za-z]+Error_[0-9]+|k_E[A-Za-z0-9_]+' | tail -1)
    case "$err" in
      AppError_5) die "Steam has no license for $s_name on this account: sign in with the account that owns it (Open Steam)" ;;
      ?*) env -u WINELOADER bash "$kit/steam.sh" open; die "Steam could not start $s_name ($err): look at Steam's window" ;;
    esac
    sleep 0.25
  done
  if [ -z "$game_pid" ] && [ "$cbl_is_client" = 1 ]; then
    die "$cbl_game_title did not start. Check CB Launcher for sign-in or update messages."
  elif [ -z "$game_pid" ] && [ -n "${s_client:-}" ]; then
    if [ "$s_client" = own ] && [ "$s_id" = bo2 ] &&
       printf '%s' "$dir" | grep -iq '/steamapps/common/' &&
       [ -z "$(find "$dir" -maxdepth 1 -type f -iname 'steam_api.dll_sp' -print -quit 2>/dev/null || true)" ]; then
      die "$s_name did not start (see logs/${log##*/}). This folder is inside Steam's steamapps/common — if you own Black Ops II on Steam, play it from the Steam Library tab instead."
    fi
    die "$s_name did not start (see logs/${log##*/})"
  elif [ -z "$game_pid" ]; then
    env -u WINELOADER bash "$kit/steam.sh" open
    die "Steam did not start $s_name: look at Steam's window (license, an update, or a first-time setup step)"
  fi
  [ "${m_mod:-}" = t7patch ] || : > "$marker"
  # Call of Duty 2 minimizes its fullscreen window when it loses focus, and
  # Wine did not restore it when the player came back (black screen): Ghosts'
  # helper restores the game's window when its Mac app is activated again
  focus_pid=
  # Every part (2026-11-23): the game is made the active app when its window
  # is up, and its window is restored after Cmd+Tab (focus_helper above).
  # Call of Duty, United Offensive (GLDirect) and Call of Duty 2 minimized
  # their fullscreen window when they lost the focus and stayed black, and
  # WWII (s2) left its window iconic at -32000,-32000 (2026-11-22): restoring
  # it in Wine brought the picture back.
  # The helper needs the game's own Mac process: the one found above can be
  # Wine's start.exe (its command line names the game too), which is never
  # the frontmost app, so the window was never restored (Call of Duty and
  # Call of Duty 2's campaign: after Cmd+Tab the window stayed minimized)
  app_pid=$game_pid
  for pid in $(game_pids "$s_exe"); do
    case "$(ps -o comm= -p "$pid" 2>/dev/null)" in *"$s_exe") app_pid=$pid; break ;; esac
  done
  # (other parts: found by program name, the fix's executable when it runs
  # the game in its own process, e.g. iw3sp_mod.exe: comm is cut to 16
  # characters there and named start.exe's pid instead, 2026-11-23)
  if [ "$s_exe" = iw6sp64_ship.exe ] && [ -x "$kit/payload/iw6/iw6-focus" ]; then
    # Ghosts' campaign: the helper exactly as Siliconium's own Ghosts runs it
    # (no executable name: it also hides Ghosts' black fullscreen window while
    # another app is in front)
    SIL_FOCUS_FROM="$sil_focus_from" SIL_HIDE_ON_DEACTIVATE="${SIL_HIDE_ON_DEACTIVATE:-0}" "$kit/payload/iw6/iw6-focus" "$app_pid" "$wine" "$kit/payload/iw6/iw6-restore.exe" >> "$log" 2>&1 &
    focus_pid=$!
    add_exit_hook stop_focus_helper
  else
    # (Ghosts' multiplayer passes its executable: a Ghosts name keeps the hiding)
    focus_helper "${m_start:+${m_start##*/}:}$s_exe" 0
  fi
  # Monitor IW-Pad initialization for every title using iw-pad.exe (CoD1, UO,
  # CoD2, WaW, MW2, MW3). If IW-Pad rejects the build or fails to initialize,
  # copy iw-pad.log for diagnostics and fall back cleanly to pad-mapper.exe.
  iwpad_limit=${SIL_IWPAD_CHECK_LIMIT:-15}
  iwpad_poll_sec=${SIL_IWPAD_POLL_SEC:-2}
  while [ -n "$(game_pids "$s_exe")" ] || steam_t7patch_retry || steam_cleanops_restarting; do
    if [ -n "$t7_check_until" ] && [ "$SECONDS" -le "$t7_check_until" ]; then
      steam_t7patch_check_crash
    fi
    if [ -n "$iwpad_check" ]; then
      iwpad_check=$((iwpad_check + 1))
      iwpad_log_dst="logs/iw-pad-${s_id:-game}.log"
      iwpad_st=$(steam_waw_iwpad_status "$dir/iw-pad.log" "$iwpad_before")
      case "$iwpad_st" in
        disabled)
          iwpad_check=
          [ -s "$dir/iw-pad.log" ] && cp -f "$dir/iw-pad.log" "$home/$iwpad_log_dst" 2>/dev/null || true
          iwpad_reason=$(LC_ALL=C grep -m1 -E '^(auto-scan .* failed|unsupported game build|no game image found)' "$dir/iw-pad.log" 2>/dev/null | tr -d '\r' || true)
          if [ "$s_id" = waw ] && [ "${waw_has_gpad:-0}" = 1 ]; then
            printf 'Siliconium: IW-Pad rejected this %s build%s. Keeping native controller support (see %s).\n' \
              "$s_name" "${iwpad_reason:+ ($iwpad_reason)}" "$iwpad_log_dst" >> "$log"
          elif steam_start_pad_mapper runtime; then
            printf 'Siliconium: IW-Pad rejected this %s build%s. Using controller mapper (see %s).\n' \
              "$s_name" "${iwpad_reason:+ ($iwpad_reason)}" "$iwpad_log_dst" >> "$log"
          else
            printf 'Siliconium: IW-Pad rejected this %s build%s (see %s).\n' \
              "$s_name" "${iwpad_reason:+ ($iwpad_reason)}" "$iwpad_log_dst" >> "$log"
          fi ;;
        installed)
          iwpad_check=
          [ -s "$dir/iw-pad.log" ] && cp -f "$dir/iw-pad.log" "$home/$iwpad_log_dst" 2>/dev/null || true
          if [ "${SIL_INPUT_MONITORING:-}" = 0 ] && LC_ALL=C grep -Fq 'no XInput pad in any slot or WinMM joystick' "$dir/iw-pad.log" 2>/dev/null; then
            printf 'Siliconium: IW-Pad hooked %s but Wine saw no controller while macOS Input Monitoring is off (see %s).\n' \
              "$s_name" "$iwpad_log_dst" >> "$log"
          fi ;;
        partial)
          iwpad_check=
          [ -s "$dir/iw-pad.log" ] && cp -f "$dir/iw-pad.log" "$home/$iwpad_log_dst" 2>/dev/null || true
          printf 'Siliconium: IW-Pad installed only some hooks for %s (see %s). Choose None and relaunch to use the mapper.\n' \
            "$s_name" "$iwpad_log_dst" >> "$log" ;;
        *) if [ "$iwpad_check" -gt "$iwpad_limit" ]; then
             iwpad_check=
             iwpad_new_log=0
             if [ -f "$dir/iw-pad.log" ] && [ ! -L "$dir/iw-pad.log" ] && [ -s "$dir/iw-pad.log" ]; then
               if [ -z "$iwpad_before" ] || [ "$(stat -f %i "$dir/iw-pad.log" 2>/dev/null || true)" != "$iwpad_before" ]; then
                 iwpad_new_log=1
                 cp -f "$dir/iw-pad.log" "$home/$iwpad_log_dst" 2>/dev/null || true
               fi
             fi
             # Never spawn pad-mapper.exe on an ambiguous timeout (whether the
             # log is missing, empty, reused-inode, or still initializing): only
             # a confirmed pre-hook rejection ("disabled") can safely enable a
             # second input path without risking duplicate controller input.
             if [ "$iwpad_new_log" = 1 ]; then
               iwpad_reason=$(LC_ALL=C grep -m1 -E '(auto-scan .* failed|unsupported game build|no game image found|failed)' "$dir/iw-pad.log" 2>/dev/null | tr -d '\r' || true)
               [ -n "$iwpad_reason" ] || iwpad_reason="did not reach hooks installed"
               printf 'Siliconium: IW-Pad initialization unconfirmed for %s (%s). Check %s (choose None and relaunch to use the controller mapper).\n' \
                 "$s_name" "$iwpad_reason" "$iwpad_log_dst" >> "$log"
             else
               printf 'Siliconium: IW-Pad initialization unconfirmed for %s (no new iw-pad.log written). Check %s or choose None and relaunch to use the controller mapper.\n' \
                 "$s_name" "$iwpad_log_dst" >> "$log"
             fi
           fi ;;
      esac
    fi
    sleep "$iwpad_poll_sec"
  done
  mtld3d_save_cache
  if [ "$s_id" = bo3 ]; then
    clear_env __CX_UNIX_SIL_AUDIO_OUTPUT_UID
    clear_env __CX_UNIX_SIL_AUDIO_FOLLOW_DEFAULT
  fi
  if [ -z "${s_client:-}" ] || [ "${s_client:-}" = own ]; then steam_mod_remove "$dir"; fi
  [ -n "$focus_pid" ] && kill "$focus_pid" 2>/dev/null
  # Only remove ephemeral dev clones (AW_DXMT_DIR / SIL_DXMT_SO); the standard
  # persistent $home/cache/aw-engine stays warm across launches.
  [ "$aw_engine_ephemeral" = 1 ] && [ -n "${aw_engine:-}" ] &&
    (sleep 120; /usr/bin/python3 -I -c 'import shutil, sys; shutil.rmtree(sys.argv[1])' "$aw_engine") > /dev/null 2>&1 &
  exit "$t7_failed"
fi

# --- Black Ops II's campaign through Steam for Windows (prefix-steam) ----------
# Steam (restarted above, so Wine sees the 1x display mode and Steam gets this
# environment: x87 accelerator, DXMT settings) signs in by itself and starts
# the game, checking its license; Siliconium's patches are in the engine and the
# environment, the game's files are Steam's own.
if [ "$t" = t6s ]; then
  if [ "${CAPTURE_DISPLAY:-0}" = 2 ]; then reg add 'HKCU\Software\Wine\AppDefaults\t6sp.exe\Mac Driver' /v CaptureDisplaysForFullscreen /d y /f
  else reg add 'HKCU\Software\Wine\AppDefaults\t6sp.exe\Mac Driver' /v CaptureDisplaysForFullscreen /d n /f; fi
  if on BO2_XAUDIO && declare -F sil_dx_ensure >/dev/null 2>&1 && sil_dx_ensure xaudio2_7 "$dir"; then
    mkdir -p "$WINEPREFIX/drive_c/windows/syswow64"
    cmp -s "$SIL_DX_DLL" "$WINEPREFIX/drive_c/windows/syswow64/xaudio2_7.dll" ||
      cp "$SIL_DX_DLL" "$WINEPREFIX/drive_c/windows/syswow64/xaudio2_7.dll"
    reg add 'HKCU\Software\Wine\AppDefaults\t6sp.exe\DllOverrides' /v xaudio2_7 /d native /f
  else
    reg delete 'HKCU\Software\Wine\AppDefaults\t6sp.exe\DllOverrides' /v xaudio2_7 /f
  fi
  t6s_players="$dir/players"
  if [ ! -d "$t6s_players" ]; then
    t6s_p=$(find "$dir" -maxdepth 1 -mindepth 1 -type d -iname players -print -quit 2>/dev/null || true)
    [ -n "$t6s_p" ] && t6s_players=$t6s_p
  fi
  # a hardware profile made on an Apple GPU (fullscreen 1920x1080), once, as for BO2
  bo2_seed_profile "$t6s_players" hardware
  [ "${STEAM_SCREEN:-1}" != 0 ] && bo2_hw_screen "$t6s_players" - "$t6s_players"/hardware*.chp
  t6s_cfg="$t6s_players/config.cfg"
  if [ ! -f "$t6s_cfg" ] && [ -d "$t6s_players" ]; then
    t6s_c=$(find "$t6s_players" -maxdepth 1 -type f -iname config.cfg -print -quit 2>/dev/null || true)
    [ -n "$t6s_c" ] && t6s_cfg=$t6s_c
  fi
  if [ "${maxfps:-0}" != 0 ] && [ -f "$t6s_cfg" ] && [ ! -L "$t6s_cfg" ]; then
    on BO2_FRAME_PACING && cfg_set_cvar "$t6s_cfg" com_maxfps 0
    [ "${BO2_VSYNC:-0}" != 1 ] && cfg_set_cvar "$t6s_cfg" r_vsync 0
  fi
  rm -f -- "$dir/__t6sp" "$dir/__T6SP-Mod"
  bs="$kit/bo2-steam.sh"
  reg_flush
  env -u WINELOADER bash "$kit/steam.sh" ready || exit 1
  printf '==> Starting Black Ops II Campaign…\n'
  console="$WINEPREFIX/drive_c/Program Files (x86)/Steam/logs/console_log.txt"
  cseen=$(wc -l < "$console" 2>/dev/null | tr -d ' '); cseen=${cseen:-0}
  bash "$bs" launch || exit 1
  # The game is running when t6sp.exe works the CPU; Steam says right away
  # when it will not start it
  game_pid=
  for _ in $(seq 1 720); do
    for pid in $(pgrep -f 't6sp\.exe'); do
      cpu=$(ps -o %cpu= -p "$pid" 2>/dev/null | tr -d ' '); cpu=${cpu%%.*}
      [ "${cpu:-0}" -gt 20 ] && { game_pid=$pid; break 2; }
    done
    err=$(tail -n +$((cseen + 1)) "$console" 2>/dev/null | grep -oE 'AppID 202970.*LaunchApp failed with [A-Za-z_]+[0-9]*' | grep -oE '[A-Za-z]+Error_[0-9]+|k_E[A-Za-z0-9_]+' | tail -1)
    case "$err" in
      AppError_5) die "Steam has no license for Black Ops II on this account: sign in with the account that owns it (Open Steam)" ;;
      ?*) bash "$bs" open; die "Steam could not start the campaign ($err): look at Steam's window" ;;
    esac
    sleep 0.25
  done
  if [ -z "$game_pid" ]; then
    bash "$bs" open
    die "Steam did not start the campaign: look at Steam's window (license, an update, or a first-time setup step)"
  fi
  log="$home/logs/bo2-steam-campaign.log"; log_cap "$log"
  focus_helper t6sp.exe
  while pgrep -f 't6sp\.exe' >/dev/null; do sleep 2; done
  stop_focus_helper
  exit 0
fi

# --- Black Ops III for Windows through boiii (BOIII / Ezz client) ----------------
# boiii.exe sits in the game folder and starts the game from there (it is the
# working directory), on DXMT (Direct3D 11 -> Metal, 64-bit).
if [ "$t" = t7 ]; then
  for exe in boiii.exe boiii-beta.exe BlackOps3.exe; do
    if [ "${CAPTURE_DISPLAY:-0}" = 2 ]; then reg add "HKCU\\Software\\Wine\\AppDefaults\\$exe\\Mac Driver" /v CaptureDisplaysForFullscreen /d y /f
    else reg add "HKCU\\Software\\Wine\\AppDefaults\\$exe\\Mac Driver" /v CaptureDisplaysForFullscreen /d n /f; fi
  done
  # Shaders shared with the Steam Library's Black Ops III (helper defined above).
  bo3_shared_metal "$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)dxmt"
  # The game refuses to start unless Steam is installed ("Steam must be
  # installed for the game to run"), but boiii plays without it: register an
  # empty Steam folder whose steam.exe does nothing (no Steam, no login).
  steam="$WINEPREFIX/drive_c/Program Files (x86)/Steam"
  mkdir -p "$steam"
  [ -f "$steam/steam.exe" ] || cp "$WINEPREFIX/drive_c/windows/system32/rundll32.exe" "$steam/steam.exe"
  reg add 'HKCU\Software\Valve\Steam' /v SteamExe /d 'c:/program files (x86)/steam/steam.exe' /f
  reg add 'HKCU\Software\Valve\Steam' /v SteamPath /d 'c:/program files (x86)/steam' /f
  reg add 'HKLM\Software\Wow6432Node\Valve\Steam' /v InstallPath /d 'C:\Program Files (x86)\Steam' /f
  # boiii's launcher is Internet Explorer's browser control (Wine's mshtml,
  # drawn by Wine Gecko). The prefix is made with mshtml off (Plutonium's
  # installer), which leaves its registration incomplete (the HTML document
  # class may be there, its content types are not) and the launcher white:
  # run mshtml's own registration once per prefix.
  reg_flush
  if [ ! -f "$WINEPREFIX/.sil-mshtml" ]; then
    env -u WINELOADER WINEDLLOVERRIDES="mscoree,winemenubuilder.exe=" "$plain_wine" regsvr32 /s mshtml.dll > /dev/null 2>&1 &&
    env -u WINELOADER WINEDLLOVERRIDES="mscoree,winemenubuilder.exe=" "$plain_wine" 'C:\windows\syswow64\regsvr32.exe' /s mshtml.dll > /dev/null 2>&1 &&
      : > "$WINEPREFIX/.sil-mshtml"
  fi
  # Prefixes made before the engine had winegstreamer: register it once.
  ensure_winegstreamer
  [ "${prewarm_active:-0}" = 0 ] && [ "$reg_disk_synced" = 0 ] && { "$WINESERVER" -w 2>/dev/null; reg_disk_synced=1; }
  # Black Ops III checks for Media Foundation's video decoders ("requires the
  # Windows Media Feature Pack"): the engine's winegstreamer, with GStreamer
  # and its plugins (Apple's VideoToolbox decoder among them) in lib64.
  export GST_PLUGIN_SYSTEM_PATH_1_0="$engine/lib64/gstreamer-1.0" GST_PLUGIN_PATH_1_0= \
         GST_REGISTRY_1_0="$home/cache/gstreamer-registry.bin"
  # boiii keeps the game's location in AppData\Local\boiii\user\game_path.txt
  # (Windows path, no newline; it guesses Steam's default otherwise): point
  # it at the chosen folder, so the folder never has to be picked in boiii.
  bdir="$WINEPREFIX/drive_c/users/crossover/AppData/Local/boiii/user"
  mkdir -p "$bdir"
  printf '%s' "$(sil_winpath "$dir")" > "$bdir/game_path.txt"
  log="$home/logs/boiii-play.log"
  # boiii's launcher window: mshtml stays on here
  export WINEDLLOVERRIDES="mscoree,winemenubuilder.exe="
  # (DXMT's MetalFX swapchain was tried: it scales the game's own back buffer
  # up, 2560x1440 -> 3840x2160 at 1.5, which cost frames instead of saving them.)
  # mods' unsafe Lua functions: boiii asks first unless the player turned
  # "Ask before unsafe Lua" off (BOIII_SAFE_LUA=0), then -unsafe-lua
  on BOIII_SAFE_LUA || GAME_ARGS="${GAME_ARGS:+$GAME_ARGS }-unsafe-lua"
  # Workshop mods: boiii takes Wine for Linux and runs steamcmd/steamcmd.sh
  # (it would fetch Linux SteamCMD, which can't run on macOS: "Retry Limit
  # Reached"). Give it Valve's macOS SteamCMD (checked against Valve's
  # signature) behind a steamcmd.sh of ours: SteamCMD gets its own home in the
  # game folder (never the Mac Steam app's), and its steamapps is linked
  # where boiii looks for the downloaded mod.
  scmd="$dir/steamcmd"
  if [ ! -x "$scmd/mac/steamcmd" ]; then
    tmp=$(mktemp -d)
    if curl -fsSL --retry 2 -o "$tmp/s.tgz" https://steamcdn-a.akamaihd.net/client/installer/steamcmd_osx.tar.gz &&
       mkdir -p "$tmp/x" && tar -xzf "$tmp/s.tgz" -C "$tmp/x" &&
       codesign -v "$tmp/x/steamcmd" 2>/dev/null &&
       codesign -dv "$tmp/x/steamcmd" 2>&1 | grep 'TeamIdentifier=MXGJJ98X76' > /dev/null; then
      rm -rf "$scmd/mac"; mkdir -p "$scmd"; mv "$tmp/x" "$scmd/mac"
    fi
    rm -rf "$tmp"
  fi
  if [ -x "$scmd/mac/steamcmd" ]; then
    rm -rf "$dir/steamcmd.tar.gz" "$scmd/linux32"
    # steamcmd.sh is a small Windows program of ours (kit/tools/steamcmd-bridge.c):
    # boiii can only wait for Windows programs; it runs the Mac script below
    cp "$kit/payload/bo3w/steamcmd-bridge.exe" "$scmd/steamcmd.sh"
    cat > "$scmd/sil-steamcmd.sh" <<'SH'
#!/bin/bash
# Siliconium: Valve's macOS SteamCMD for boiii's Workshop downloads, started by
# steamcmd.sh (our Windows bridge), which waits for done.<token>
here="$(cd "${0%/*}" && pwd -P)"
token=$1; shift
export HOME="$here/home"
root="$HOME/Library/Application Support/Steam"
mkdir -p "$root/steamapps"
[ -L "$here/steamapps" ] || rm -rf "$here/steamapps"
ln -sfn "$root/steamapps" "$here/steamapps"
# SteamCMD's log stays out of boiii's sight: when boiii reads "update
# started" in steamcmd/logs/content_log.txt it empties the download folder
# (Windows SteamCMD's leftovers), which the macOS one is still writing
rm -rf "$here/logs"
"$here/mac/steamcmd.sh" "$@"
rc=$?
echo "$rc" > "$here/done.$token.tmp" && mv "$here/done.$token.tmp" "$here/done.$token"
exit "$rc"
SH
    chmod +x "$scmd/sil-steamcmd.sh"
  fi
  cd "$dir" || exit 1
  # BlackOps3.start stays behind when the game is stopped from the app, and the
  # next start would offer Safe Mode (which lowers the graphics settings).
  rm -f BlackOps3.start
  # The player name from the app's settings, in boiii's own profile, only
  # while boiii has none of its own: the name typed in boiii's launcher is kept
  # Siliconium 1.0.0 padded short names with "^7" to 16 bytes (Ezz v3.0.0
  # crashed on its server thread with shorter names). Ezz v3.1.0 crashed with
  # the padded "Player^7^7^7^7^7" as the lobby loaded, and played with an
  # unpadded 11-character name: no padding any more, and 1.0.0's is removed.
  # Without a name of the player's own (the app's generic "Player" included),
  # boiii's name is "Siliconium".
  boiii_version=$(/usr/bin/python3 -I - "$dir/boiii_players/properties.json" "${3:-${PLAYER_NAME:-}}" <<'PY' 2>/dev/null || true
import json, os, sys
p, name = sys.argv[1], sys.argv[2]
d = {}
if os.path.exists(p):
    try: d = json.load(open(p, encoding="utf-8-sig"))   # boiii writes a UTF-8 byte order mark
    except Exception: sys.exit(0)                        # unreadable: leave it alone
current = d.get("playerName", "")
while current.endswith("^7") and len(current) > 2:     # Siliconium 1.0.0's padding
    current = current[:-2]
if name == "Player":                                    # the app's generic default
    name = ""
if current in ("", "crossover", "Unknown Soldier", "Player"):
    current = name or "Siliconium"
if d.get("playerName") != current:
    d["playerName"] = current
    os.makedirs(os.path.dirname(p), exist_ok=True)
    json.dump(d, open(p, "w", encoding="utf-8-sig"), separators=(",", ":"))
ver = d.get("selectedVersion", "")
if isinstance(ver, str) and ver:
    print(ver)
PY
)
  # First start: the game's auto-detect picks for an unknown GPU (half
  # resolution, no shadows, no ambient occlusion). Set it up once with Apple
  # Silicon-tuned DXMT pipelining (BackbufferCount=3, MaxFrameLatency=2, Vsync=0,
  # OITLayers=8, SpotShadowTextureSize=2048, Volumetric/SSS off) and RAM/GPU
  # scaling for base/8 GB Macs. Afterwards the game's own options always rule.
  bo3_ini_batch() {
    local f=$1 tmp
    shift
    [ $# -gt 0 ] || return 0
    tmp=$(mktemp "$f.XXXXXX") || return 0
    if awk -v n="$#" '
      BEGIN {
        for (i = 1; i <= n; i++) {
          kv = ARGV[i]; ARGV[i] = ""
          p = index(kv, "=")
          k = substr(kv, 1, p - 1); v = substr(kv, p + 1)
          order[i] = k; want[k] = v
        }
      }
      {
        eq = index($0, " = \"")
        if (eq > 1) {
          k = substr($0, 1, eq - 1)
          if (k in want) {
            if (!(k in seen)) {
              rest = substr($0, eq + 4); q = index(rest, "\"")
              tail = q ? substr(rest, q + 1) : ""
              print k " = \"" want[k] "\"" tail
              seen[k] = 1
            }
            next
          }
        }
        print
      }
      END {
        for (i = 1; i <= n; i++) {
          k = order[i]
          if (!(k in seen)) { printf "%s = \"%s\"\n", k, want[k]; seen[k] = 1 }
        }
      }
    ' "$@" "$f" > "$tmp"; then
      cmp -s "$tmp" "$f" && rm -f "$tmp" || mv -f "$tmp" "$f"
    else
      rm -f "$tmp"
    fi
  }
  ini="$dir/boiii_players/config.ini"
  if on BOIII_GRAPHICS && [ ! -f "$dir/boiii_players/.sil-defaults-config.ini" ] && [ -n "${dw:-}" ]; then
    mkdir -p "$dir/boiii_players"; [ -f "$ini" ] || : > "$ini"
    bo3_vmem=0.95 bo3_tex=0 bo3_res=100
    [ "${sil_ram_gb:-16}" -le 8 ] && { bo3_vmem=0.75; bo3_tex=1; }
    if [ "${dw:-0}" -ge 3200 ]; then bo3_res=70
    elif [ "${dw:-0}" -ge 2000 ]; then bo3_res=80
    elif [ "${sil_gpu_cores:-16}" -le 10 ] && [ "${dw:-0}" -ge 1900 ]; then bo3_res=85
    fi
    bo3_ini_batch "$ini" AutoDetectHasRun=1 RestrictGraphicsOptions=0 FullScreenMode=1 "WindowSize=${bo3_win_w:-$dw}x${bo3_win_h:-$dh}" \
      "RefreshRate=${hz:-60}" Vsync=0 BackbufferCount=3 MaxFrameLatency=2 "VideoMemory=$bo3_vmem" \
      "ResolutionPercent=$bo3_res" MeshQuality=0 "TextureQuality=$bo3_tex" TextureFilter=2 \
      DisableDynamicLightShadows=0 DisableDynamicSunShadows=0 SpotShadowTextureSize=2048 \
      ShadowFiltering=1 VolumetricLightingEnabled=0 OITLayers=8 "SSAOTechnique=GTAO Medium Quality" \
      "AATechnique=Filmic SMAA T2x" SubsurfaceScattering=0 MotionBlur=Off
    : > "$dir/boiii_players/.sil-defaults-config.ini"
  fi
  # Every launch (BOIII_SCREEN=0 leaves it to the game): fullscreen at the
  # display's native size and refresh rate, and the game's frame cap at that
  # rate. Its own default cap is 60 (MaxFPS = "60"), and a crash or the
  # launcher could leave it windowed.
  if on BOIII_SCREEN && [ -n "${dw:-}" ] && [ -n "${dh:-}" ]; then
    mkdir -p "$dir/boiii_players"; [ -f "$ini" ] || : > "$ini"
    bo3_pairs=(FullScreenMode=1 "WindowSize=${bo3_win_w:-$dw}x${bo3_win_h:-$dh}" "MaxFPS=${maxfps:-0}")
    [ -n "${hz:-}" ] && bo3_pairs+=("RefreshRate=$hz")
    bo3_ini_batch "$ini" "${bo3_pairs[@]}"
    # Ezz keeps the engine's own cap in boiii_players/user/config.cfg
    # (set com_maxfps "60"), and it overrides MaxFPS: the game stopped at 60-62.
    ucfg="$dir/boiii_players/user/config.cfg"
    if [ -f "$ucfg" ]; then
      if grep -q '^set com_maxfps ' "$ucfg"; then
        sed -i '' -E "s/^set com_maxfps \"[^\"]*\"/set com_maxfps \"${maxfps:-0}\"/" "$ucfg"
      else
        printf 'set com_maxfps "%s"\n' "${maxfps:-0}" >> "$ucfg"
      fi
    fi
  fi
  # Fullscreen: a 1x display mode of the desktop's size while the game runs
  # (as for BO1/BO2). On a HiDPI desktop the game otherwise switches to the
  # panel's full pixel size and shows its 1080p picture in one corner.
  if on DISPLAY_MODE && [ -n "${dw:-}" ] && [ -n "${dh:-}" ]; then
    stop_displaymode
    log_cap "$home/logs/displaymode.log"
    keep=$(keep_hidpi)   # (see hold_1x_size)
    boiii_dm_size=$(stat -f %z "$home/logs/displaymode.log" 2>/dev/null || echo 0)
    SIL_KEEP_UNSCALED=$keep "$kit/tools/displaymode" "$dw" "$dh" $$ >> "$home/logs/displaymode.log" 2>&1 &
    for _ in $(seq 50); do
      [ "$(stat -f %z "$home/logs/displaymode.log" 2>/dev/null || echo 0)" != "$boiii_dm_size" ] && break
      sleep 0.1
    done
  fi
  # Ezz can exit the launcher after starting versions/boiii-beta.exe.
  # Keep this session and its display mode alive until Wine finishes.
  # Keep the Wine-compatible version picker through this launch. Ezz still
  # fetches the selected version and forces its data update on first use.
  if [ "$mode" = launcher ] &&
     /usr/bin/python3 -I "$kit/tools/boiii-launcher-compat.py" boiii.exe "${bdir%/user}/data/launcher/main.js"; then
    GAME_ARGS="${GAME_ARGS:+$GAME_ARGS }-noupdate"
  fi
  reg_flush
  # "Play" starts the version chosen in Ezz's launcher (Stable or Beta,
  # boiii_players/properties.json "selectedVersion"): -launch alone always
  # started the Stable build, which stops with "Connection Interrupted".
  boiii_exe=boiii.exe
  if [ "$mode" != launcher ] && [ "${boiii_version:-}" = beta ] && [ -f versions/boiii-beta.exe ]; then
    boiii_exe=versions/boiii-beta.exe
    case " ${GAME_ARGS:-} " in *" -noupdate "*) ;; *) GAME_ARGS="${GAME_ARGS:+$GAME_ARGS }-noupdate" ;; esac
  fi
  if [ -n "${sil_connect_server:-}" ]; then
    if [ "$mode" = play ] && [ ! -d "${bdir%/user}/data" ]; then
      GAME_ARGS=" ${GAME_ARGS:-} "
      GAME_ARGS=${GAME_ARGS// -launch / }
      GAME_ARGS=${GAME_ARGS# }; GAME_ARGS=${GAME_ARGS% }
    fi
    GAME_ARGS="${GAME_ARGS:+$GAME_ARGS }+connect $sil_connect_server"
  fi
  # shellcheck disable=SC2086
  : > "$log"
  declare -F sil_log_controller_preflight >/dev/null 2>&1 && sil_log_controller_preflight "$log" native none
  printf '==> %s\n' "Starting Black Ops III..."
  focus_helper "${boiii_exe##*/}"
  boiii_watch_pid=
  boiii_stop_watch() { [ -n "${boiii_watch_pid:-}" ] && { kill "$boiii_watch_pid" 2>/dev/null; wait "$boiii_watch_pid" 2>/dev/null; boiii_watch_pid=; } || true; }
  boiii_data_root="${bdir%/user}"
  # On first start (or in Ezz's launcher), boiii.exe downloads its data/version
  # files (~80 MB). Watch folder growth and report live speed & ETA, then stop
  # automatically once idle so nothing polls during gameplay.
  if [ ! -d "$boiii_data_root/data" ] || [ "$mode" = launcher ]; then
    boiii_first=0; [ -d "$boiii_data_root/data" ] || boiii_first=1
    boiii_kb0=$(du -sk "$boiii_data_root" "$dir/versions" 2>/dev/null | awk '{s+=$1} END{print s+0}')
    add_exit_hook boiii_stop_watch
    (
      b_t0="" b_last_kb=${boiii_kb0:-0} b_idle=0 b_last_msg=""
      while sleep 1.5; do
        b_kb=$(du -sk "$boiii_data_root" "$dir/versions" 2>/dev/null | awk '{s+=$1} END{print s+0}')
        if [ "$b_kb" -gt "$b_last_kb" ]; then
          b_idle=0
          b_dkb=$((b_kb - ${boiii_kb0:-0}))
          if [ "$b_dkb" -gt 256 ]; then
            b_now=$(date +%s)
            [ -z "$b_t0" ] && b_t0=$b_now
            b_mb=$((b_dkb / 1024)); [ "$b_mb" -lt 1 ] && b_mb=1
            b_dt=$((b_now - b_t0))
            b_extra=""
            if [ "$b_dt" -ge 2 ]; then
              b_spd=$(awk -v d="$b_dkb" -v t="$b_dt" 'BEGIN { printf "%.1f MB/s", (d / 1024.0) / t }')
              if [ "$boiii_first" = 1 ] && [ "$b_dkb" -lt 81920 ]; then
                b_rem=$(( (81920 - b_dkb) * b_dt / b_dkb ))
                b_extra=" ($b_spd · $(sil_fmt_eta "$b_rem"))"
              else
                b_extra=" ($b_spd)"
              fi
            fi
            b_msg="Downloading BOIII data: ${b_mb} MB${b_extra}"
            if [ "$b_msg" != "$b_last_msg" ]; then
              printf '==> %s\n' "$b_msg"
              b_last_msg=$b_msg
            fi
          fi
          b_last_kb=$b_kb
        else
          b_idle=$((b_idle + 1))
          [ "$b_idle" -ge 15 ] && break
        fi
      done
    ) &
    boiii_watch_pid=$!
  fi
  sil_prepare_classic_qos_env
  ${sil_classic_qos_env_args[@]+"${sil_classic_qos_env_args[@]}"} "$wine" "$boiii_exe" ${GAME_ARGS:-} >> "$log" 2>&1
  boiii_status=$?
  boiii_stop_watch
  wait_wine_exit 'boiii(-[[:alnum:]._-]+)?\.exe|BlackOps3\.exe' 1
  exit "$boiii_status"
fi

# --- Plutonium and game settings -----------------------------------------------
winpath=$(sil_winpath "$dir")
plutonium_cfg="$plutonium/config.json"
set_cvar() { sed -i '' -E "s/^seta $2 \"[^\"]*\"/seta $2 \"$3\"/" "$1"; }
set_or_add() { if grep -q "^seta $2 " "$1"; then set_cvar "$@"; else printf 'seta %s "%s"\n' "$2" "$3" >> "$1"; fi; }
# Single-pass awk cvar updater (avoids dozens of grep/sed forks per .cfg file).
# Uses ARGV[1..n] instead of -v with embedded newlines (macOS BSD awk rejects
# literal newlines in -v variable assignments).
cfg_batch() {   # cfg_batch <file> name val [name val ...]
  local cfg=$1 tmp
  shift
  [ $# -ge 2 ] || return 0
  [ -f "$cfg" ] || : > "$cfg"
  tmp=$(mktemp "$cfg.sil.XXXXXX") || return 1
  if awk -v n="$#" '
    BEGIN {
      m = 0
      for (i = 1; i + 1 <= n; i += 2) {
        k = ARGV[i]; v = ARGV[i + 1]
        ARGV[i] = ""; ARGV[i + 1] = ""
        if (k == "") continue
        if (!(k in want)) order[++m] = k
        want[k] = v
      }
    }
    $1 == "seta" && ($2 in want) {
      k = $2; seen[k] = 1
      if (sub(/^seta [^ ]+ "[^"]*"/, "seta " k " \"" want[k] "\"")) { print; next }
      printf "seta %s \"%s\"\n", k, want[k]; next
    }
    { print }
    END {
      for (i = 1; i <= m; i++) {
        k = order[i]
        if (!(k in seen)) printf "seta %s \"%s\"\n", k, want[k]
      }
    }
  ' "$@" "$cfg" > "$tmp"; then
    cmp -s "$tmp" "$cfg" && rm -f "$tmp" || mv -f "$tmp" "$cfg"
    return 0
  else
    rm -f "$tmp"
    return 1
  fi
}
desktop=${dw:+${dw}x$dh}
# Default settings, applied once per game profile (marker file), so what the
# player changes in the game afterwards is kept: fullscreen at the display's
# resolution, sync every frame, automatic texture quality, 16x anisotropy.
defaults_once() {   # defaults_once <cfg> <marker> name value ...
  local cfg=$1 marker=$2; shift 2
  [ -f "$marker" ] && return 0
  cfg_batch "$cfg" "$@" && : > "$marker"
}
common_cvars() {
  local cfg=$1 tmp fs_fix=0 msaa_fix=0 raw_in=0 c_aim=0 intro_val=0 do_startup=1
  [ -f "$cfg" ] || : > "$cfg"
  [ "$t" != t6 ] && [ "${CAPTURE_DISPLAY:-0}" != 0 ] && fs_fix=1
  on MSAA_FIX && msaa_fix=1
  [ "${RAW_INPUT:-1}" = 1 ] && raw_in=1
  [ "${CONSOLE_AIM:-1}" != 0 ] && c_aim=1
  if [ "$t" = t5 ]; then
    [ "${BO1_SKIP_INTRO:-0}" = 1 ] && intro_val=1
  elif on SKIP_INTRO; then
    intro_val=1
  fi
  [ "$t" = t6 ] && do_startup=0
  tmp=$(mktemp "$cfg.sil.XXXXXX") || return 0
  if awk \
    -v t="$t" -v desktop="$desktop" -v fs_fix="$fs_fix" -v msaa_fix="$msaa_fix" \
    -v raw_in="$raw_in" -v c_aim="$c_aim" -v deadzone="${STICK_DEADZONE:-0.08}" \
    -v intro_val="$intro_val" -v do_startup="$do_startup" '
    BEGIN {
      m = 0
      if (raw_in == 1) { order[++m] = "raw_input"; want["raw_input"] = "1"; order[++m] = "m_filter"; want["m_filter"] = "0" }
      if (c_aim == 1) {
        nc = split("aim_accel_turnrate_enabled=1 aim_accel_turnrate_lerp=1200 aim_input_graph_enabled=1 aim_input_graph_index=3 aim_scale_view_axis=1 aim_turnrate_yaw=260 aim_turnrate_pitch=90 aim_turnrate_yaw_ads=90 aim_turnrate_pitch_ads=55 aim_autoaim_enabled=1 aim_lockon_enabled=1 aim_slowdown_enabled=1", a, " ")
        for (i = 1; i <= nc; i++) {
          p = index(a[i], "="); k = substr(a[i], 1, p - 1); v = substr(a[i], p + 1)
          order[++m] = k; want[k] = v
        }
      }
      order[++m] = "gpad_stick_deadzone_min"; want["gpad_stick_deadzone_min"] = deadzone
      order[++m] = "cl_mouseAccel"; want["cl_mouseAccel"] = "0"
      order[++m] = "com_introPlayed"; want["com_introPlayed"] = intro_val
      if (do_startup == 1) { order[++m] = "com_startupIntroPlayed"; want["com_startupIntroPlayed"] = intro_val }
      mon = 0; mon_str = ""; cur_mode = ""; rmode_w = ""; dm = ""; fs = ""; nb = ""
    }
    {
      lines[NR] = $0
      if ($0 ~ /^seta r_monitor "[0-9]+"/) {
        s = $0; sub(/^seta r_monitor "/, "", s); sub(/".*/, "", s); mon_str = s; mon = s + 0
      } else if ($0 ~ /^seta r_mode "[0-9]+x[0-9]+"/) {
        s = $0; sub(/^seta r_mode "/, "", s); sub(/".*/, "", s); cur_mode = s
        w = s; sub(/x.*/, "", w); rmode_w = w
      } else if ($0 ~ /^[[:space:]]*(set|seta)[[:space:]]+[Rr]_display[Mm]ode[[:space:]]+"[^"]*"/) {
        s = $0; sub(/^[[:space:]]*(set|seta)[[:space:]]+[^[:space:]]+[[:space:]]+"/, "", s); sub(/".*/, "", s); dm = tolower(s)
      } else if ($0 ~ /^[[:space:]]*(set|seta)[[:space:]]+[Rr]_fullscreen[[:space:]]+"[^"]*"/) {
        s = $0; sub(/^[[:space:]]*(set|seta)[[:space:]]+[^[:space:]]+[[:space:]]+"/, "", s); sub(/".*/, "", s); fs = s
      } else if ($0 ~ /^[[:space:]]*(set|seta)[[:space:]]+[Rr]_noborder[[:space:]]+"[^"]*"/) {
        s = $0; sub(/^[[:space:]]*(set|seta)[[:space:]]+[^[:space:]]+[[:space:]]+"/, "", s); sub(/".*/, "", s); nb = s
      }
    }
    END {
      is_borderless = (dm == "windowed (no border)" || (dm != "windowed" && (nb == "1" || (!fs_fix && fs == "2"))))
      is_windowed = (dm == "windowed" || (dm == "" && fs == "0" && nb != "1"))
      if (is_borderless && (mon_str == "" || mon_str == "0")) {
        order[++m] = "vid_xpos"; want["vid_xpos"] = "0"
        order[++m] = "vid_ypos"; want["vid_ypos"] = "0"
      }
      fit_mode = 0
      if (desktop != "") {
        if (rmode_w == "800" || ((t != "t6" || mon <= 1) && cur_mode != "" && cur_mode != desktop && !is_windowed)) {
          fit_mode = 1
        }
      }
      for (i = 1; i <= NR; i++) {
        line = lines[i]
        if (fs_fix && line ~ /^seta r_fullscreen "2"/) {
          sub(/^seta r_fullscreen "2"/, "seta r_fullscreen \"1\"", line)
        }
        if (msaa_fix && line ~ /^seta r_aaSamples "(8|16|32)"/) {
          sub(/^seta r_aaSamples "(8|16|32)"/, "seta r_aaSamples \"4\"", line)
        }
        if (fit_mode && line ~ /^seta r_mode "[^"]*"/) {
          sub(/^seta r_mode "[^"]*"/, "seta r_mode \"" desktop "\"", line)
        }
        split(line, f, " ")
        if (f[1] == "seta" && (f[2] in want)) {
          k = f[2]; seen[k] = 1
          if (sub(/^seta [^ ]+ "[^"]*"/, "seta " k " \"" want[k] "\"", line)) { print line; continue }
          printf "seta %s \"%s\"\n", k, want[k]; continue
        }
        print line
      }
      for (i = 1; i <= m; i++) {
        k = order[i]
        if (!(k in seen)) printf "seta %s \"%s\"\n", k, want[k]
      }
      if (desktop != "" && cur_mode == "" && !is_windowed) {
        printf "seta r_mode \"%s\"\n", desktop
      }
    }
  ' "$cfg" > "$tmp"; then
    cmp -s "$tmp" "$cfg" && rm -f "$tmp" || mv -f "$tmp" "$cfg"
  else
    rm -f "$tmp"
  fi
}
t5mp_engine=
prepare_t5mp_engine() {
  local mp_exe="$plutonium/games/t5mp.exe" entry persist="$home/cache/t5mp-engine" new sig mp_stat old
  local renderer="$kit/payload/bo1/mp-d3d9.dll"
  [ -f "$renderer" ] && [ -f "$mp_exe" ] || return 1
  cmp -s "$engine/lib/wine/i386-windows/d3d9.dll" "$kit/payload/i386-windows/d3d9.dll" || return 1
  # Verify this renderer matches this exact t5mp.exe image (cached by mtime:size).
  mp_stat=$(stat -f '%m:%z' "$mp_exe" 2>/dev/null || echo 0:0)
  if [ "$(cat "$persist/.sil-mp-stat" 2>/dev/null)" != "$mp_stat" ]; then
    [ "$(shasum -a 256 < "$mp_exe")" = "6a544494722aaf90ae241d687fca0aebd73f97f0d79412d0f8c311f6c369c3fb  -" ] || return 1
  fi
  # Clean up any legacy random t5mp-engine.* directories left by older builds.
  for old in "$home/cache"/t5mp-engine.*; do
    [ -d "$old" ] && /usr/bin/python3 -I -c 'import shutil, sys; shutil.rmtree(sys.argv[1])' "$old"
  done
  # Persistent stamped clone: eliminates ~18 s of cold LaunchServices bundle
  # registration and preserves macOS's com.apple.metal compiled shader cache
  # (up to 70x faster MoltenVK shard loading) across every BO1 MP Online start.
  sig=$(stat -f '%m:%z' \
    "$engine/siliconium.version" \
    "$engine/lib/wine/x86_64-unix/winemac.so" \
    "$engine/lib/wine/x86_64-unix/winecoreaudio.so" \
    "$engine/lib/wine/x86_64-unix/ntdll.so" \
    "$engine/lib/wine/x86_64-unix/winebus.so" \
    "$engine/lib/wine/i386-windows/xinput1_3.dll" \
    "$engine/lib/wine/i386-windows/dsound.dll" \
    "$engine/lib/wine/x86_64-windows/winebus.sys" \
    "$renderer" 2>/dev/null | tr '\n' ';')
  if [ -x "$persist/lib/wine/x86_64-unix/wine" ] &&
     [ "$(cat "$persist/.sil-stamp" 2>/dev/null)" = "$sig" ]; then
    printf '%s' "$mp_stat" > "$persist/.sil-mp-stat" 2>/dev/null || true
    t5mp_engine=$persist
    return 0
  fi
  new="$persist.new"
  rm -rf "$new"
  mkdir -p "$new/lib" || return 1
  for entry in "$engine"/*; do
    [ "${entry##*/}" = lib ] || ln -s "$entry" "$new/" || { rm -rf "$new"; return 1; }
  done
  for entry in "$engine/lib"/*; do
    [ "${entry##*/}" = wine ] || ln -s "$entry" "$new/lib/" || { rm -rf "$new"; return 1; }
  done
  if cp -cRp "$engine/lib/wine" "$new/lib/wine" &&
     cp "$renderer" "$new/lib/wine/i386-windows/d3d9.dll" &&
     printf '%s' "$sig" > "$new/.sil-stamp" &&
     printf '%s' "$mp_stat" > "$new/.sil-mp-stat" &&
     { rm -rf "$persist" && mv "$new" "$persist"; }; then
    t5mp_engine=$persist
    return 0
  fi
  rm -rf "$new"
  return 1
}

cleanup_t5mp_engine() {
  # Persistent clone is intentionally kept warm across launches.
  t5mp_engine=
}

if [ "$mtld3d_active" = 1 ]; then
  if ! prepare_mtld3d_engine; then
    mtld3d_active=0
    mtld3d_engine=
    clear_env MTLD3D_CONFIG
    clear_env RUST_LOG
  fi
fi

if [ "$t" = t5 ]; then
  # (cleared for every other Black Ops start too: Zombies and the campaign
  # kept an online Multiplayer start's value in the prefix)
  if [ "$mtld3d_active" = 0 ] && [ "$mode" = mp ] && [ "${4:-}" != --lan ] &&
     on BO1_MP_FAST_LOAD && on BO1_WARM && on BO1_ASYNC &&
     prepare_t5mp_engine; then
    set_env DXVK_T5MP_WARM 1
    add_exit_hook cleanup_t5mp_engine
  else
    cleanup_t5mp_engine
    clear_env DXVK_T5MP_WARM
  fi
fi

if [ "$t" = t5 ]; then
  players="$plutonium/storage/t5/players"
  # The shipped list was collected in Zombies. Keep BO1 SP/ZM in its own cache
  # (migrating any previously learned entries from the legacy shared cache once).
  # MP learns its own pipelines in cache/bo1-mp as maps load.
  if [ "$mtld3d_active" = 0 ] && [ "$mode" != mp ] && on BO1_SHADER_CACHE; then
    merge_statecache "$bo1_cache/plutonium-bootstrapper-win32.dxvk-cache" \
      "$kit/payload/bo1/pipelines.dxvk-cache" \
      "$home/cache/plutonium-bootstrapper-win32.dxvk-cache" \
      "$dir/plutonium-bootstrapper-win32.dxvk-cache" "$dir"/*/cache/plutonium-bootstrapper-win32.dxvk-cache
  fi
  mkdir -p "$players"
  for c in config.cfg config_mp.cfg; do
    [ -f "$players/$c" ] || printf 'seta %s "%s"\n' com_first_time_pc 0 com_recommendedSet 1 sm_enable 0 \
      r_blur_allowed 0 r_distortion 0 com_maxfps 0 r_fullscreen 1 > "$players/$c"
    defaults_once "$players/$c" "$players/.sil-defaults-$c" r_fullscreen 1 r_mode "${desktop:-1920x1080}" \
      r_vsync 1 r_picmip_manual 0 r_texFilterAnisoMax 16 r_aaSamples 4 r_aspectRatio auto \
      r_dof_enable 1 r_glow_allowed 1 r_shaderWarming 1
    common_cvars "$players/$c"
    [ -n "${hz:-}" ] && set_or_add "$players/$c" r_displayRefresh "$hz Hz"
    on BO1_NO_SHADOWS && set_cvar "$players/$c" sm_enable 0   # shadows froze BO1
    # Under mtld3d, native async shader compilation compiles only the ~300
    # shaders actually drawn instead of BO1's 5,838-shader warming pass (>50 s).
    if [ "$mtld3d_active" = 1 ]; then
      set_or_add "$players/$c" r_shaderWarming 0
    elif [ "$mode:$c" = mp:config_mp.cfg ] && on BO1_MP_FAST_LOAD && [ -z "$t5mp_engine" ]; then
      set_or_add "$players/$c" r_shaderWarming 0
    elif on BO1_WARM; then
      set_or_add "$players/$c" r_shaderWarming 1
    else
      set_or_add "$players/$c" r_shaderWarming 0
    fi
    if [ "${STREAM:-0}" = 1 ]; then sed -i '' '/^seta r_stream "/d' "$players/$c"
    else set_or_add "$players/$c" r_stream 0; fi
    # Avoid Vulkan FIFO + DXVK maxFrameRate double-throttling on high-refresh
    # displays (same as Steam BO1; macOS WindowServer still composites tear-free).
    # BO1_VSYNC=1 keeps the profile's in-game VSync setting.
    if [ "$maxfps" != 0 ] && [ "${BO1_VSYNC:-0}" != 1 ]; then set_or_add "$players/$c" r_vsync 0; fi
    set_or_add "$players/$c" com_maxfps 0
  done
  gamecfg="$players/config.cfg"; [ "$mode" = mp ] && gamecfg="$players/config_mp.cfg"
  # Also guard an active pre-mounted mod's config (if present) so mtld3d avoids 50 s r_shaderWarming stalls.
  if [ -n "${sil_fs_game:-}" ] && [ -d "$plutonium/storage/t5/$sil_fs_game" ]; then
    for mod_cfg in "$plutonium/storage/t5/$sil_fs_game/config.cfg" "$plutonium/storage/t5/$sil_fs_game/config_mp.cfg"; do
      [ -f "$mod_cfg" ] && [ ! -L "$mod_cfg" ] || continue
      if [ "$mtld3d_active" = 1 ]; then set_or_add "$mod_cfg" r_shaderWarming 0; fi
      if [ "$maxfps" != 0 ] && [ "${BO1_VSYNC:-0}" != 1 ]; then set_or_add "$mod_cfg" r_vsync 0; fi
      set_or_add "$mod_cfg" com_maxfps 0
    done
  fi
  # DXVK reads dxvk.conf from the working directory
  dxvk="d3d9.numBackBuffers = 2"$'\n'"d3d9.maxFrameLatency = 1"$'\n'"dxvk.numCompilerThreads = $dxvk_threads"$'\n'"dxvk.numAsyncThreads = $dxvk_threads"$'\n'
  [ "$maxfps" != 0 ] && dxvk+="d3d9.maxFrameRate = $maxfps"$'\n'
  for d in "$dir" "$plutonium" "$plutonium/bin"; do [ -d "$d" ] && printf '%s' "$dxvk" > "$d/dxvk.conf"; done
  # XAudio2 2.7: Wine's builtin leaves BO1's gunfire silent. Search local
  # folders/prefixes first, then fetch Microsoft's official Jun2010 redist once
  # so standalone / "Own game file source" installs without redist/ work too.
  if ! on BO1_XAUDIO; then
    reg delete "$bootstrapper\\DllOverrides" /v xaudio2_7 /f
  elif declare -F sil_dx_ensure >/dev/null 2>&1 && sil_dx_ensure xaudio2_7 "$dir"; then
    mkdir -p "$WINEPREFIX/drive_c/windows/syswow64"
    if cmp -s "$SIL_DX_DLL" "$WINEPREFIX/drive_c/windows/syswow64/xaudio2_7.dll" ||
       cp "$SIL_DX_DLL" "$WINEPREFIX/drive_c/windows/syswow64/xaudio2_7.dll"; then
      reg add "$bootstrapper\\DllOverrides" /v xaudio2_7 /d native /f
    else
      printf '%s\n' "Warning: could not copy XAudio2_7.dll into the Wine prefix; Black Ops gunfire audio may be silent." >&2
      reg delete "$bootstrapper\\DllOverrides" /v xaudio2_7 /f
    fi
  else
    printf '%s\n' "Warning: XAudio2_7.dll could not be obtained (offline and no local DirectX redist found); Black Ops gunfire audio may be silent." >&2
    reg delete "$bootstrapper\\DllOverrides" /v xaudio2_7 /f
  fi
elif [ "$t" = t4 ]; then
  # World at War: Direct3D 9 like Black Ops, so the same DXVK setup (background
  # pipeline compilation, persistent caches, the x87 accelerator); the game's
  # defaults like BO1's: fullscreen at the display's resolution with sync,
  # full textures, 16x anisotropy, 4x anti-aliasing (what Apple GPUs support)
  players="$plutonium/storage/t4/players"
  # WaW keeps its settings per profile (players/profiles/<name>/config.cfg;
  # "$$$" is the one Plutonium uses offline): set up every profile, and the
  # offline one before the game creates it with windowed 1024x768
  mkdir -p "$players/profiles/\$\$\$"
  offline="$players/profiles/\$\$\$"
  # DXVK compiles every pipeline in its state cache as the map's shaders are
  # registered, so fold in the list gathered on WaW's maps into WaW's own
  # isolated cache (without Black Ops' 22k pipelines).
  [ "$mtld3d_active" = 0 ] && on WAW_PIPELINES && merge_statecache \
    "$t4_cache/plutonium-bootstrapper-win32.dxvk-cache" \
    "$kit/payload/waw/pipelines.dxvk-cache" \
    "$dir/plutonium-bootstrapper-win32.dxvk-cache"
  t4_aa=4
  if [ "${sil_ram_gb:-16}" -le 8 ]; then t4_aa=0
  elif [ "${dw:-0}" -ge 2000 ]; then t4_aa=2; fi
  for f in "$players"/config.cfg "$players"/config_mp.cfg "$offline/config.cfg" "$offline/config_mp.cfg" \
           "$players"/profiles/*/config.cfg "$players"/profiles/*/config_mp.cfg; do
    case "$f" in *'*'*) continue ;; esac
    defaults_once "$f" "$(dirname "$f")/.sil-defaults-$(basename "$f")" r_fullscreen 1 r_mode "${desktop:-1920x1080}" \
      r_vsync 1 r_picmip_manual 0 r_texFilterAnisoMax 16 r_aaSamples "$t4_aa" r_aspectRatio auto \
      com_recommendedSet 1
    if [ "${WAW_PERF_TUNE:-1}" != 0 ]; then
      defaults_once "$f" "$(dirname "$f")/.sil-perf-waw-v1-$(basename "$f")" \
        sm_maxLights 1 r_blur_allowed 0 r_distortion 0 r_motionblur_enable 0 \
        r_zFeather 0 r_gfxopt_water_simulation 0 r_gfxopt_dynamic_foliage 0 \
        r_aaSamples "$t4_aa"
    fi
    common_cvars "$f"
    [ "${WAW_PERF_TUNE:-1}" != 0 ] && set_or_add "$f" snd_losOcclusion 0
    # WaW's "Set Optimal Settings?" detection is what left the first profile at
    # the panel's 3840x2160 (not the desktop's 1920x1080), vsync off, 4x
    # anisotropy and an 85 FPS cap, rewriting the settings this script writes:
    # com_recommendedSet=1 says it has already been done. Fit the display
    # every launch too (a profile can still be left at 960x600 in fullscreen);
    # the game's own options rule for everything else.
    on WAW_SCREEN && set_or_add "$f" com_recommendedSet 1
    if on WAW_SCREEN && [ -n "$desktop" ] && grep -q '^seta r_fullscreen "1"' "$f"; then
      set_or_add "$f" r_mode "$desktop"
      set_or_add "$f" r_aspectRatio auto
    fi
    [ -n "${hz:-}" ] && set_or_add "$f" r_displayRefresh "$hz Hz"
    # A profile WaW has just created has no com_maxfps line: set_or_add, not
    # set_cvar, or the game's own cap (85 FPS here) stays.
    set_or_add "$f" com_maxfps 0
    # Avoid Vulkan FIFO + DXVK maxFrameRate double-throttling (WAW_VSYNC=1 keeps VSync).
    if [ "$maxfps" != 0 ] && [ "${WAW_VSYNC:-0}" != 1 ]; then set_or_add "$f" r_vsync 0; fi
    # Allow CPU/GPU frame overlap under mtld3d (eliminates sawtooth frame pacing).
    [ "$mtld3d_active" = 1 ] && set_or_add "$f" r_multiGpu 1
    # Draw every material while the map loads. Under both DXVK_ASYNC=2 and mtld3d
    # (WaW only has ~400 shaders/map), warming on load prevents mid-game shader spikes.
    if on WAW_WARM; then set_or_add "$f" r_shaderWarming 1; else set_or_add "$f" r_shaderWarming 0; fi
  done
  gamecfg="$players/profiles/\$\$\$/config.cfg"; [ "$mode" = mp ] && gamecfg="$players/profiles/\$\$\$/config_mp.cfg"
  if [ -n "${sil_fs_game:-}" ] && [ -d "$plutonium/storage/t4/$sil_fs_game" ]; then
    for mod_cfg in "$plutonium/storage/t4/$sil_fs_game/config.cfg" "$plutonium/storage/t4/$sil_fs_game/config_mp.cfg"; do
      [ -f "$mod_cfg" ] && [ ! -L "$mod_cfg" ] || continue
      set_or_add "$mod_cfg" com_maxfps 0
      if [ "$maxfps" != 0 ] && [ "${WAW_VSYNC:-0}" != 1 ]; then set_or_add "$mod_cfg" r_vsync 0; fi
      [ "$mtld3d_active" = 1 ] && set_or_add "$mod_cfg" r_multiGpu 1
    done
  fi
  dxvk="d3d9.numBackBuffers = 2"$'\n'"d3d9.maxFrameLatency = 1"$'\n'"dxvk.numCompilerThreads = $dxvk_threads"$'\n'"dxvk.numAsyncThreads = $dxvk_threads"$'\n'
  [ "$maxfps" != 0 ] && dxvk+="d3d9.maxFrameRate = $maxfps"$'\n'
  for d in "$dir" "$plutonium" "$plutonium/bin"; do [ -d "$d" ] && printf '%s' "$dxvk" > "$d/dxvk.conf"; done
  # World at War's audio is XAudio2 2.0, and Wine's builtin xaudio2_0 (FAudio)
  # leaves the game's streamed music/2D sounds silent here (the round-change
  # music, the power-up jingles, the Mystery Box). Use Microsoft's verified
  # native XAudio2_0 (from local redist or one-time official DirectX Jun2010
  # download) on plutonium-bootstrapper-win32.exe (ignored by BO1/BO2/MW3).
  waw_xa_status=builtin/disabled
  if on WAW_XAUDIO && declare -F sil_dx_ensure >/dev/null 2>&1 && sil_dx_ensure xaudio2_0 "$dir"; then
    mkdir -p "$WINEPREFIX/drive_c/windows/syswow64"
    if cmp -s "$SIL_DX_DLL" "$WINEPREFIX/drive_c/windows/syswow64/xaudio2_0.dll" ||
       cp "$SIL_DX_DLL" "$WINEPREFIX/drive_c/windows/syswow64/xaudio2_0.dll"; then
      reg add "$bootstrapper\\DllOverrides" /v xaudio2_0 /d native /f
      waw_xa_status=native/verified
      if declare -F sil_dx_meta >/dev/null 2>&1 && declare -F sil_dx_sha_ok >/dev/null 2>&1 &&
         sil_dx_meta xaudio2_0 && ! sil_dx_sha_ok "$WINEPREFIX/drive_c/windows/syswow64/xaudio2_0.dll" "$sil_dx_sha"; then
        waw_xa_status=native/unverified
      fi
    else
      printf '%s\n' "Warning: could not copy XAudio2_0.dll into the Wine prefix; World at War audio may be missing." >&2
      reg delete "$bootstrapper\\DllOverrides" /v xaudio2_0 /f
      waw_xa_status=builtin/copy-failed
    fi
  else
    if on WAW_XAUDIO; then
      printf '%s\n' "Warning: XAudio2_0.dll could not be obtained (offline and no local DirectX redist found); World at War audio may be missing." >&2
      waw_xa_status=builtin/unavailable
    fi
    reg delete "$bootstrapper\\DllOverrides" /v xaudio2_0 /f
  fi
elif [ "$t" = iw5 ]; then
  # Modern Warfare 3: Direct3D 9 (DXVK), like Black Ops. Fullscreen at the
  # display's used size with sync, 2x anti-aliasing, 16x anisotropy and full
  # textures on the first start (IW5_GRAPHICS); native pixels were too heavy on
  # an M1 Pro. Afterwards the game's own options rule.
  players="$plutonium/storage/iw5/players"
  mkdir -p "$players"
  cfg="$players/config_mp.cfg"
  if on IW5_GRAPHICS; then
    defaults_once "$cfg" "$players/.sil-defaults-config_mp.cfg" \
      r_displayMode "fullscreen" r_mode "${desktop:-1920x1080}" r_vsync 1 \
      r_aaSamples 2 r_picmip_manual 0 r_texFilterAnisoMax 16
  fi
  [ -f "$cfg" ] || : > "$cfg"
  # The game's shader preload (r_preloadShaders): keep OFF by default for fast,
  # instant map loading; set IW5_PRELOAD=1 to opt in to loading-screen preloads.
  if [ "${IW5_PRELOAD:-0}" = 1 ]; then set_or_add "$cfg" r_preloadShaders 1
  else set_or_add "$cfg" r_preloadShaders 0; fi
  # No "Set Optimal Settings?" question at start-up (it waits for a click
  # before the game window opens, and would replace the settings above).
  set_or_add "$cfg" com_recommendedSet 1
  # Straight to the menu: no intro movie (Plutonium's plutonium.bik). Bink
  # decodes on one CPU thread under Rosetta (85-95 % busy, GPU idle) and only
  # reached ~27 of its 30 FPS, so the movie skipped frames.
  if on SKIP_INTRO; then set_or_add "$cfg" intro 0; else set_or_add "$cfg" intro 1; fi
  # Real fullscreen when CAPTURE_DISPLAY is explicitly enabled; default (0) keeps
  # borderless/windowed modes chosen by the player in-game.
  [ "${CAPTURE_DISPLAY:-0}" != 0 ] && sed -i '' -E 's/^seta r_displayMode "windowed \(no border\)"/seta r_displayMode "fullscreen"/' "$cfg"
  if cfg_borderless_primary "$cfg"; then
    cfg_set_cvar "$cfg" vid_xpos 0
    cfg_set_cvar "$cfg" vid_ypos 0
  fi
  # Let DXVK's d3d9.maxFrameRate handle sub-ms frame pacing cleanly without
  # fighting the engine's integer-ms com_maxfps (matching BO1, WaW, IW4X, BO2).
  set_or_add "$cfg" com_maxfps 0
  # Avoid Vulkan FIFO + DXVK maxFrameRate double-throttling (IW5_VSYNC=1 keeps VSync).
  if [ "$maxfps" != 0 ] && [ "${IW5_VSYNC:-0}" != 1 ]; then set_or_add "$cfg" r_vsync 0; fi
  # Apple GPUs support 4x MSAA at most
  on MSAA_FIX && sed -i '' -E 's/^seta r_aaSamples "(8|16|32)"/seta r_aaSamples "4"/' "$cfg"
  gamecfg="$cfg"
  if [ -n "${sil_fs_game:-}" ] && [ -d "$plutonium/storage/iw5/$sil_fs_game" ]; then
    mod_cfg="$plutonium/storage/iw5/$sil_fs_game/config_mp.cfg"
    if [ -f "$mod_cfg" ] && [ ! -L "$mod_cfg" ]; then
      if [ "${IW5_PRELOAD:-0}" = 1 ]; then set_or_add "$mod_cfg" r_preloadShaders 1
      else set_or_add "$mod_cfg" r_preloadShaders 0; fi
      set_or_add "$mod_cfg" com_recommendedSet 1
      set_or_add "$mod_cfg" com_maxfps 0
      if [ "$maxfps" != 0 ] && [ "${IW5_VSYNC:-0}" != 1 ]; then set_or_add "$mod_cfg" r_vsync 0; fi
      on MSAA_FIX && sed -i '' -E 's/^seta r_aaSamples "(8|16|32)"/seta r_aaSamples "4"/' "$mod_cfg"
    fi
  fi
elif [ "$t" = iw4 ]; then
  # Modern Warfare 2 (IW4X): Direct3D 9 (DXVK), like Black Ops. Fullscreen at
  # the display's size with sync, 4x anti-aliasing (what Apple GPUs support),
  # 16x anisotropy and full textures on the first start (IW4_GRAPHICS);
  # afterwards the game's own options rule.
  players="$dir/players"
  mkdir -p "$players"
  cfg="$players/iw4x_config.cfg"
  on IW4_GRAPHICS && defaults_once "$cfg" "$players/.sil-defaults-iw4x_config.cfg" \
    r_fullscreen 1 r_displayMode fullscreen r_noborder 0 r_mode "${desktop:-1920x1080}" r_vsync 1 \
    r_aaSamples 4 r_picmip_manual 0 r_texFilterAnisoMax 16
  [ -f "$cfg" ] || : > "$cfg"
  # Use the D3D9Ex device path for IW4X under DXVK.
  on IW4_GRAPHICS && set_or_add "$cfg" r_useD3D9Ex 1
  if on IW4_MENU_CURSOR; then set_or_add "$cfg" ui_nativeCursor 1; else set_or_add "$cfg" ui_nativeCursor 0; fi
  # IW4X's own shader preload: keep OFF by default for fast, instant map loading;
  # set IW4_PRELOAD=1 to opt in to loading-screen preloads.
  if [ "${IW4_PRELOAD:-0}" = 1 ]; then set_or_add "$cfg" r_preloadShaders 1
  else set_or_add "$cfg" r_preloadShaders 0; fi
  [ -n "${hz:-}" ] && set_or_add "$cfg" r_displayRefresh "$hz Hz"
  set_or_add "$cfg" com_maxfps 0
  # Avoid Vulkan FIFO + DXVK maxFrameRate double-throttling (IW4_VSYNC=1 keeps VSync).
  if [ "$maxfps" != 0 ] && [ "${IW4_VSYNC:-0}" != 1 ]; then set_or_add "$cfg" r_vsync 0; fi
  # Allow CPU/GPU frame overlap without engine sync stalls under mtld3d (matches Steam MW2).
  # Write both r_gpuSync "off" (registered by iw4x.exe & 32-bit iw4mp.exe) and r_gpuSync2 "0".
  if [ "$mtld3d_active" = 1 ]; then
    set_or_add "$cfg" r_multiGpu 1
    set_or_add "$cfg" in_gpuSync 0
    set_or_add "$cfg" r_gpuSync off
    set_or_add "$cfg" r_gpuSync2 0
  fi
  # IW4X's "Set Optimal Settings?" question waits for a click before the game
  # window opens (it sat hidden behind other windows, so MW2 looked frozen)
  # and would rewrite the settings above: mark the detection as done.
  set_or_add "$cfg" com_recommendedSet 1
  # Fit the display every launch: IW4X's "Set Optimal Settings?" prompt can
  # leave it in a small 960x600 window; this keeps it at the user's screen.
  if on IW4_SCREEN && [ -n "$desktop" ]; then
    set_or_add "$cfg" r_mode "$desktop"
    set_or_add "$cfg" r_aspectRatio auto
  fi
  on MSAA_FIX && sed -i '' -E 's/^seta r_aaSamples "(8|16|32)"/seta r_aaSamples "4"/' "$cfg"
  # Borderless Fullscreen on primary display: zero vid_xpos/vid_ypos so iw4x.exe
  # aligns to (0,0) instead of default (3,22)/(7,3), unlocking Direct-to-Display
  # scanout and macOS Game Mode (160 FPS locked vs 100-120 FPS composited).
  if cfg_borderless_primary "$cfg"; then
    cfg_set_cvar "$cfg" vid_xpos 0
    cfg_set_cvar "$cfg" vid_ypos 0
  fi
  gamecfg="$cfg"
else
  players="$plutonium/storage/t6/players"
  mkdir -p "$players"
  # an all-zero hardware profile makes BO2 detect a safe one (Apple GPUs stop at 4x MSAA)
  # BO2 keeps its display settings in a binary hardware profile (the cfg's
  # r_fullscreen/r_mode are overwritten from it). New profiles start from one
  # made on an Apple GPU: fullscreen 1920x1080, anti-aliasing Apple GPUs
  # support. Once per profile; the game re-detects if the hardware differs.
  for m in mp zm; do bo2_seed_profile "$players" "hardware_$m"; done
  mouse_lag_fix=0
  if on BO2_MOUSE_LAG_FIX; then mouse_lag_fix=1; fi
  for c in plutonium_zm.cfg plutonium_mp.cfg; do
    defaults_once "$players/$c" "$players/.sil-defaults-$c" r_fullscreen 1 r_mode "${desktop:-1920x1080}" \
      r_vsync 0 r_monitor 0 r_picmip_manual 0 r_texFilterAnisoMax 16 r_aaSamples 1
    common_cvars "$players/$c"
    set_or_add "$players/$c" fix_mouse_lag "$mouse_lag_fix"
    if [ "$maxfps" != 0 ] && on BO2_FRAME_PACING; then
      set_or_add "$players/$c" com_maxfps 0
      for mod_cfg in "$players"/mods/*/"$c"; do
        [ -f "$mod_cfg" ] && [ ! -L "$mod_cfg" ] && set_or_add "$mod_cfg" com_maxfps 0
      done
    fi
    # Avoid DXMT SyncInterval=1 + preferredMaxFrameRate double-pacing (BO2_VSYNC=1 keeps VSync).
    if [ "$maxfps" != 0 ] && [ "${BO2_VSYNC:-0}" != 1 ]; then
      set_or_add "$players/$c" r_vsync 0
      for mod_cfg in "$players"/mods/*/"$c"; do
        [ -f "$mod_cfg" ] && [ ! -L "$mod_cfg" ] && set_or_add "$mod_cfg" r_vsync 0
      done
    fi
  done
  bo2_hw_screen "$players" "$players/plutonium_zm.cfg" "$players/hardware_zm.chp"
  bo2_hw_screen "$players" "$players/plutonium_mp.cfg" "$players/hardware_mp.chp"
  gamecfg="$players/plutonium_zm.cfg"; [ "$mode" = mp ] && gamecfg="$players/plutonium_mp.cfg"
  # Black Ops II creates XAudio2 2.7 like Black Ops (the same COM class), and
  # Wine's builtin left its gunfire and most weapon sounds silent on some Macs
  # (GitHub issue #2). Use Microsoft's verified native XAudio2_7 (from local
  # redist or one-time official DirectX Jun2010 download).
  if on BO2_XAUDIO && declare -F sil_dx_ensure >/dev/null 2>&1 && sil_dx_ensure xaudio2_7 "$dir"; then
    mkdir -p "$WINEPREFIX/drive_c/windows/syswow64"
    if cmp -s "$SIL_DX_DLL" "$WINEPREFIX/drive_c/windows/syswow64/xaudio2_7.dll" ||
       cp "$SIL_DX_DLL" "$WINEPREFIX/drive_c/windows/syswow64/xaudio2_7.dll"; then
      reg add "$bootstrapper\\DllOverrides" /v xaudio2_7 /d native /f
    else
      reg delete "$bootstrapper\\DllOverrides" /v xaudio2_7 /f
    fi
  else
    reg delete "$bootstrapper\\DllOverrides" /v xaudio2_7 /f
  fi
fi

if [ "$t" = iw5 ]; then
  # Fullscreen / Borderless Fullscreen at the desktop's own resolution, every
  # start, as the other games (common_cvars; IW5_SCREEN=0 keeps the profile's).
  iw5_dm=$(cfg_get_cvar "$gamecfg" r_displayMode | tr '[:upper:]' '[:lower:]')
  if [ "$iw5_dm" = fullscreen ] || [ "$iw5_dm" = "windowed (no border)" ]; then
    if on IW5_SCREEN && [ -n "$desktop" ] && ! grep -Fxq "seta r_mode \"$desktop\"" "$gamecfg"; then
      set_or_add "$gamecfg" r_mode "$desktop"
    fi
    if on DISPLAY_MODE && [[ ${hz:-} =~ ^[1-9][0-9]*$ ]] && grep -Fxq "seta r_mode \"$desktop\"" "$gamecfg"; then
      set_or_add "$gamecfg" r_displayRefresh "$hz Hz"
    fi
    if on DISPLAY_MODE; then
      iw5_mode=$(cfg_get_cvar "$gamecfg" r_mode)
      if [[ $iw5_mode =~ ^([1-9][0-9]*)x([1-9][0-9]*)$ ]]; then
        hold_1x_size "${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"
      fi
    fi
  fi
else
  hold_1x "$gamecfg"
fi
if [ "$display_1x_unavailable" = 1 ] && [[ ${cur_hz:-} =~ ^[1-9][0-9]*$ ]] && [ "${hz:-}" = "$cur_hz" ] && [ "${plan_hz:-}" != "$cur_hz" ]; then
  [ "$mtld3d_active" = 1 ] && mtld3d_init_config
  case "$t" in
    t5|iw4|iw5) [ -f "${gamecfg:-}" ] && set_or_add "$gamecfg" r_displayRefresh "$hz Hz" ;;
  esac
  if [ "$t" = iw4 ] || [ "$t" = iw5 ]; then
    if [ -n "${dxvk_config:-}" ] && [ -f "$dxvk_config" ]; then
      {
        printf '%s\n' 'd3d9.numBackBuffers = 2' 'd3d9.maxFrameLatency = 1' "dxvk.numCompilerThreads = $dxvk_threads" "dxvk.numAsyncThreads = $dxvk_threads"
        if [ "$maxfps" != 0 ]; then printf 'd3d9.maxFrameRate = %s\n' "$maxfps"; fi
      } > "$dxvk_config"
    fi
  elif [ "$t" = t5 ]; then
    dxvk="d3d9.numBackBuffers = 2"$'\n'"d3d9.maxFrameLatency = 1"$'\n'"dxvk.numCompilerThreads = $dxvk_threads"$'\n'"dxvk.numAsyncThreads = $dxvk_threads"$'\n'
    [ "$maxfps" != 0 ] && dxvk+="d3d9.maxFrameRate = $maxfps"$'\n'
    for d in "$dir" "$plutonium" "$plutonium/bin"; do [ -d "$d" ] && printf '%s' "$dxvk" > "$d/dxvk.conf"; done
  fi
fi
if [ "$t" = iw4 ] && [ "$display_1x_unavailable" = 1 ]; then
  # Wine's fullscreen swap chain can stay black when the requested 1x mode
  # does not exist. Borderless at (0,0) keeps the current macOS display mode
  # and stays eligible for Direct-to-Display scanout.
  cfg_set_cvar "$gamecfg" r_displayMode "windowed (no border)"
  cfg_set_cvar "$gamecfg" r_fullscreen 0
  cfg_set_cvar "$gamecfg" r_noborder 1
  cfg_set_cvar "$gamecfg" vid_xpos 0
  cfg_set_cvar "$gamecfg" vid_ypos 0
fi

# "Set Optimal Settings?" (asked when the game thinks the hardware changed,
# e.g. a profile from a Windows PC) runs configure[_mp].cfg on "Yes", which
# puts the game's guesses for an unknown GPU over the settings above (lower
# resolution, no anti-aliasing, a 60 Hz mode). A configure file of ours, in a
# folder the game searches first, does nothing: "Yes" then keeps the settings
# exactly as "No" does. The games only run it for that question.
# SETTINGS_GUARD=0 removes ours (a file someone else put there is never touched).
guard_configure() {   # guard_configure <file>
  local f=$1
  if [ -f "$f" ] && ! grep -qE '^// .* settings guard' "$f"; then return 0; fi
  if on SETTINGS_GUARD; then
    mkdir -p "$(dirname -- "$f")" &&
      printf '%s\r\n' '// Siliconium settings guard: "Set Optimal Settings?" keeps your settings.' > "$f"
  else
    rm -f -- "$f"
  fi
}
case "$t" in
  t4|t5) guard_configure "$plutonium/storage/$t/raw/configure.cfg"
         guard_configure "$plutonium/storage/$t/raw/configure_mp.cfg" ;;
  iw5)   guard_configure "$plutonium/storage/iw5/configure_mp.cfg" ;;
  iw4)   guard_configure "$dir/userraw/configure_mp.cfg"
         guard_configure "$dir/userraw/safemode_mp.cfg" ;;
esac

log="$home/logs/$game-$mode.log"
reg_flush
if [ -n "$mtld3d_engine" ]; then
  [ "${prewarm_active:-0}" = 0 ] && [ "$reg_disk_synced" = 0 ] && { "$WINESERVER" -w 2>/dev/null; reg_disk_synced=1; }
  export CX_ROOT="$mtld3d_engine"
  export WINEDLLPATH="$mtld3d_engine/lib/wine/x86_64-windows:$mtld3d_engine/lib/wine/i386-windows:$mtld3d_engine/lib/wine/x86_64-unix"
  export WINEDLLOVERRIDES="${WINEDLLOVERRIDES};d3d9=b"
  use_wine "$mtld3d_engine/lib/wine/x86_64-unix/wine"   # (its own Game Mode bundle)
  if [ "$t" = iw4 ]; then
    iw4_mtld3d_target="$home/cache/iw4/mtld3d_shaders.bin"
    if [ ! -f "$iw4_mtld3d_target" ]; then
      if [ -s "$dir/mtld3d_shaders.bin" ]; then
        mkdir -p "$home/cache/iw4" && cp -f "$dir/mtld3d_shaders.bin" "$iw4_mtld3d_target" || true
      else
        for plut_seed in "$home/cache/steam-mw2/"{sp,mp}-mtld3d_shaders.bin "$home/cache/own-mw2/"{sp,mp}-mtld3d_shaders.bin; do
          if [ -s "$plut_seed" ]; then
            mkdir -p "$home/cache/iw4" && cp -f "$plut_seed" "$iw4_mtld3d_target" && break
          fi
        done
      fi
    fi
    mtld3d_stage_cache "$iw4_mtld3d_target" "$dir" clean
  else
    if [ ! -f "$dxvk_cache/mtld3d_shaders.bin" ]; then
      plut_mtld3d_seeds=()
      case "$t" in
        t4)  plut_mtld3d_seeds=("$home/cache/steam-waw/sp-mtld3d_shaders.bin" "$home/cache/steam-waw/mp-mtld3d_shaders.bin" "$home/cache/own-waw/"{sp,mp}-mtld3d_shaders.bin) ;;
        t5)  plut_mtld3d_seeds=("$home/cache/bo1/mtld3d_shaders.bin" "$home/cache/steam-bo1/sp-mtld3d_shaders.bin" "$home/cache/steam-bo1/mp-mtld3d_shaders.bin") ;;
        iw5) plut_mtld3d_seeds=("$home/cache/own-mw3/"{sp,mp}-mtld3d_shaders.bin "$home/cache/steam-mw3/"{sp,mp}-mtld3d_shaders.bin) ;;
      esac
      for plut_seed in "${plut_mtld3d_seeds[@]}"; do
        if [ "$plut_seed" != "$dxvk_cache/mtld3d_shaders.bin" ] && [ -s "$plut_seed" ]; then
          mkdir -p "$dxvk_cache" && cp -f "$plut_seed" "$dxvk_cache/mtld3d_shaders.bin" && break
        fi
      done
    fi
    mtld3d_stage_cache "$dxvk_cache/mtld3d_shaders.bin"
  fi
elif [ -n "$t5mp_engine" ]; then
  [ "${prewarm_active:-0}" = 0 ] && [ "$reg_disk_synced" = 0 ] && { "$WINESERVER" -w 2>/dev/null; reg_disk_synced=1; }
  export CX_ROOT="$t5mp_engine"
  export WINEDLLPATH="$t5mp_engine/lib/wine/x86_64-windows:$t5mp_engine/lib/wine/x86_64-unix"
  use_wine "$t5mp_engine/lib/wine/x86_64-unix/wine"   # (its own Game Mode bundle)
fi
if [ "$t" = iw4 ]; then
  cd "$dir" || exit 1
  # Same "did not quit properly / run in safe mode?" marker as Ghosts (IW4's
  # __<exe> files), left by a game stopped from the app or a crash.
  rm -f -- __iw4x __iw4mp __iw4x-sp __iw4sp
  iw4_args=(--arch x86 --no-self-update --no-shortcuts --game-args -stdout --game-args -nointro)
  if [ "${iw4_bots:-0}" = 1 ]; then
    iw4_args+=(--game-args +set --game-args fs_game --game-args mods/mp_bots)
  fi
  # GAME_ARGS (e.g. "+devmap mp_rust") are handed to the game too
  # shellcheck disable=SC2206
  for a in ${GAME_ARGS:-}; do iw4_args+=(--game-args "$a"); done
  if [ -n "${sil_connect_server:-}" ] && [ "${iw4_bots:-0}" != 1 ]; then
    [ -n "${sil_fs_game:-}" ] && iw4_args+=(--game-args +set --game-args fs_game --game-args "$sil_fs_game")
    iw4_args+=(--game-args +connect --game-args "$sil_connect_server")
  fi
  # IW4X's launcher verifies and updates all client/rawfiles/DLC components,
  # then starts the 32-bit client (--arch x86: our patched D3D9 and x87 paths).
  # Only fall back to launching iw4x.exe directly when offline; when online,
  # retry once after clearing a potentially stale cache/iw4x.db before failing.
  : > "$log"
  declare -F sil_log_controller_preflight >/dev/null 2>&1 && sil_log_controller_preflight "$log" native none
  iw4_first=0
  if [ ! -f iw4x.exe ] || { [ ! -d iw4x ] && [ ! -d main/iw4x ]; }; then
    iw4_first=1
    printf '==> %s\n' "Setting up IW4X (first start downloads ~3 GB of maps and assets, please wait)…"
  else
    printf '==> %s\n' "Starting IW4X (checking for updates)…"
  fi
  focus_helper iw4x.exe   # (the launcher starts the client)
  declare -F sil_iw4x_watch_log >/dev/null || . "$kit/tools/iw4x.sh"
  add_exit_hook 'sil_iw4x_stop_zombies; sil_iw4x_stop_watch'
  sil_iw4x_start_zombies
  if [ -f iw4x-launcher.exe ]; then
    sil_iw4x_watch_log "$log" 1 "$iw4_first"
  fi
  iw4_ran=0
  sil_prepare_classic_qos_env
  if [ -f iw4x-launcher.exe ]; then
    if ${sil_classic_qos_env_args[@]+"${sil_classic_qos_env_args[@]}"} "$wine" iw4x-launcher.exe "${iw4_args[@]}" --no-connect-protocol >> "$log" 2>&1; then
      iw4_ran=1
    elif [ "${iw4x_online:-0}" = 1 ] && [ -f "$dir/cache/iw4x.db" ]; then
      printf '==> %s\n' "Re-verifying IW4X files…"
      printf '\nRetrying IW4X launcher with a clean cache database.\n' >> "$log"
      sil_iw4x_clear_db "$dir"
      if ${sil_classic_qos_env_args[@]+"${sil_classic_qos_env_args[@]}"} "$wine" iw4x-launcher.exe "${iw4_args[@]}" --no-connect-protocol >> "$log" 2>&1; then
        iw4_ran=1
      fi
    fi
  fi
  if [ "$iw4_ran" = 1 ]; then
    sil_iw4x_stop_watch
    printf '==> %s\n' "Starting IW4X…"
  elif [ "${iw4x_online:-0}" = 0 ] && [ -f iw4x.exe ]; then
    sil_iw4x_stop_watch
    printf '==> %s\n' "Starting IW4X (offline)…"
    printf '\nOffline: starting the installed IW4X client directly.\n' >> "$log"
    # shellcheck disable=SC2086
    iw4_offline_bots=()
    [ "${iw4_bots:-0}" = 1 ] && iw4_offline_bots=(+set fs_game mods/mp_bots)
    if [ -n "${sil_connect_server:-}" ] && [ "${iw4_bots:-0}" != 1 ]; then
      [ -n "${sil_fs_game:-}" ] && iw4_offline_bots+=(+set fs_game "$sil_fs_game")
      iw4_offline_bots+=(+connect "$sil_connect_server")
    fi
    if [ -n "$mtld3d_cache_file" ] || [ -n "$held_1x" ] || [ -n "$focus_pid" ] || [ "${prewarm_active:-0}" = 1 ]; then
      ${sil_classic_qos_env_args[@]+"${sil_classic_qos_env_args[@]}"} "$wine" iw4x.exe -stdout -nointro ${iw4_offline_bots[@]+"${iw4_offline_bots[@]}"} ${GAME_ARGS:-} >> "$log" 2>&1
    else
      exec ${sil_classic_qos_env_args[@]+"${sil_classic_qos_env_args[@]}"} "$wine" iw4x.exe -stdout -nointro ${iw4_offline_bots[@]+"${iw4_offline_bots[@]}"} ${GAME_ARGS:-} >> "$log" 2>&1
    fi
  else
    sil_iw4x_stop_watch
    die "The IW4X launcher could not update or start IW4X (see logs/$game-$mode.log)."
  fi
  wait_wine_exit 'iw4x(-launcher)?\.exe' 1
  exit
fi
case "$t:$mode" in
  t4:zombies|t4:campaign) pmode=t4sp ;; t4:mp) pmode=t4mp ;;
  t5:zombies|t5:campaign) pmode=t5sp ;; t5:mp) pmode=t5mp ;;
  t6:zombies) pmode=t6zm ;; t6:mp) pmode=t6mp ;;
  iw5:mp) pmode=iw5mp ;;
  *:online) pmode="${t}mp" ;;
  t6:declassified) pmode=t6zm
    [ -f "$plutonium/storage/t6/mods/dlc5/mod.ff" ] || [ -d "$plutonium/storage/t6/mods/dlc5" ] || die "Zombies Declassified is not installed"
    GAME_ARGS="+set fs_game mods/dlc5 ${GAME_ARGS:-}" ;;
esac
# (Plutonium's launcher starts the bootstrapper, which runs the game)
: > "$log"
declare -F sil_log_controller_preflight >/dev/null 2>&1 && sil_log_controller_preflight "$log" native none
if [ "$t" = t4 ]; then
  printf 'Siliconium: WaW preflight (mode=plutonium:%s exe=plutonium-bootstrapper-win32.exe WAW_XAUDIO=%s xaudio2_0=%s WAW_PERF_TUNE=%s mod=none)\n' \
    "$mode" "${WAW_XAUDIO:-1}" "${waw_xa_status:-builtin/disabled}" "${WAW_PERF_TUNE:-1}" >> "$log"
fi
printf '==> %s\n' "Starting Plutonium…"
focus_helper plutonium-bootstrapper-win32.exe
if [ "${4:-}" != --lan ] && [ "$mode" != declassified ]; then
  launcher="$plutonium/bin/plutonium-launcher-win32.exe"
  [ -f "$launcher" ] || die "Plutonium is not installed in the prefix. Run Install first."
  sil_plutonium_auto_update
  cd "$plutonium/bin" || exit 1
  sil_prepare_classic_qos_env
  if [ "$mode" = online ]; then
    # Opening the launcher also lets the user sign in again if its session expired.
    /usr/bin/python3 -I "$kit/tools/plutonium-config.py" link "$plutonium_cfg" "$t" "$winpath" "$pmode" || true
    exec ${sil_classic_qos_env_args[@]+"${sil_classic_qos_env_args[@]}"} "$wine" "$launcher" >> "$log" 2>&1
  fi
  /usr/bin/python3 -I "$kit/tools/plutonium-config.py" link "$plutonium_cfg" "$t" "$winpath" ||
    die "Could not load your Plutonium setup. Open Plutonium to sign in again, or run Install."
  pl_restore_connect() {
    /usr/bin/python3 -I "$kit/tools/plutonium-config.py" restore-connect "$plutonium_cfg" >/dev/null 2>&1 || true
  }
  if [ -n "${sil_connect_server:-}" ]; then
    if [ -n "${sil_fs_game:-}" ]; then
      /usr/bin/python3 -I "$kit/tools/plutonium-config.py" set-connect "$plutonium_cfg" "$pmode" "$sil_connect_server" --fs-game "$sil_fs_game" || true
    else
      /usr/bin/python3 -I "$kit/tools/plutonium-config.py" set-connect "$plutonium_cfg" "$pmode" "$sil_connect_server" || true
    fi
    add_exit_hook pl_restore_connect
  fi
  # The launcher's URI skips game selection and hands an online session to
  # the bootstrapper. Keep the Wine configuration and patches set above.
  # Stream download speed & ETA if Plutonium downloads first-time game assets
  # or a client update before starting the bootstrapper.
  pl_watch_pid=
  pl_stop_watch() { [ -n "${pl_watch_pid:-}" ] && { kill "$pl_watch_pid" 2>/dev/null; wait "$pl_watch_pid" 2>/dev/null; pl_watch_pid=; } || true; }
  pl_first=0; [ -d "$plutonium/storage/$t" ] || pl_first=1
  pl_kb0=$(du -sk "$plutonium" 2>/dev/null | awk '{print $1}'); pl_kb0=${pl_kb0:-0}
  add_exit_hook pl_stop_watch
  (
    p_t0="" p_last_kb=$pl_kb0 p_last_msg=""
    while sleep 1.5; do
      sil_wine_running 'plutonium-bootstrapper-win32\.exe' && break
      p_kb=$(du -sk "$plutonium" 2>/dev/null | awk '{print $1}'); p_kb=${p_kb:-0}
      if [ "$p_kb" -gt "$p_last_kb" ]; then
        p_dkb=$((p_kb - pl_kb0))
        if [ "$p_dkb" -gt 256 ]; then
          p_now=$(date +%s)
          [ -z "$p_t0" ] && p_t0=$p_now
          p_mb=$((p_dkb / 1024)); [ "$p_mb" -lt 1 ] && p_mb=1
          p_dt=$((p_now - p_t0))
          p_extra=""
          if [ "$p_dt" -ge 2 ]; then
            p_spd=$(awk -v d="$p_dkb" -v t="$p_dt" 'BEGIN { printf "%.1f MB/s", (d / 1024.0) / t }')
            if [ "$pl_first" = 1 ] && [ "$p_dkb" -lt 81920 ]; then
              p_rem=$(( (81920 - p_dkb) * p_dt / p_dkb ))
              p_extra=" ($p_spd · $(sil_fmt_eta "$p_rem"))"
            else
              p_extra=" ($p_spd)"
            fi
          fi
          p_msg="Updating Plutonium: ${p_mb} MB${p_extra}…"
          if [ "$p_msg" != "$p_last_msg" ]; then
            printf '==> %s\n' "$p_msg"
            p_last_msg=$p_msg
          fi
        fi
        p_last_kb=$p_kb
      fi
    done
  ) &
  pl_watch_pid=$!
  ${sil_classic_qos_env_args[@]+"${sil_classic_qos_env_args[@]}"} "$wine" "$launcher" "plutonium://play/$pmode" >> "$log" 2>&1 || {
    pl_stop_watch
    pl_restore_connect
    die "Plutonium could not start $pmode (see logs/$game-$mode.log). Open Plutonium to check your session."
  }
  pl_stop_watch
  pl_restore_connect
  wait_wine_exit 'plutonium-bootstrapper-win32\.exe|plutonium-launcher-win32\.exe' 1
  exit
fi
extra=${GAME_ARGS:-}
[ "$t" = t6 ] && extra="${BO2_MODS:-} $extra"
pl_lan_connect_args=()
[ -n "${sil_fs_game:-}" ] && pl_lan_connect_args+=(+set fs_game "$sil_fs_game")
[ -n "${sil_connect_server:-}" ] && pl_lan_connect_args+=(+connect "$sil_connect_server")
cd "$plutonium" || exit 1
sil_prepare_classic_qos_env
# shellcheck disable=SC2086
if [ "$t" = iw5 ]; then
  on SKIP_INTRO && extra="+set intro 0 $extra"
  if [ -n "$mtld3d_cache_file" ] || [ -n "$held_1x" ] || [ -n "$focus_pid" ] || [ "${prewarm_active:-0}" = 1 ]; then
    ${sil_classic_qos_env_args[@]+"${sil_classic_qos_env_args[@]}"} "$wine" bin/plutonium-bootstrapper-win32.exe "$pmode" "$winpath" +set name "${3:-Player}" -lan $extra ${pl_lan_connect_args[@]+"${pl_lan_connect_args[@]}"} >> "$log" 2>&1
    wait_wine_exit 'plutonium-bootstrapper-win32\.exe' 0
    exit
  fi
  exec ${sil_classic_qos_env_args[@]+"${sil_classic_qos_env_args[@]}"} "$wine" bin/plutonium-bootstrapper-win32.exe "$pmode" "$winpath" +set name "${3:-Player}" -lan $extra ${pl_lan_connect_args[@]+"${pl_lan_connect_args[@]}"} >> "$log" 2>&1
fi
# shellcheck disable=SC2086
if [ -n "$mtld3d_cache_file" ] || [ -n "$held_1x" ] || [ -n "$focus_pid" ] || [ "${prewarm_active:-0}" = 1 ]; then
  ${sil_classic_qos_env_args[@]+"${sil_classic_qos_env_args[@]}"} "$wine" bin/plutonium-bootstrapper-win32.exe "$pmode" "$winpath" +name "${3:-Player}" -lan $extra ${pl_lan_connect_args[@]+"${pl_lan_connect_args[@]}"} >> "$log" 2>&1
  wait_wine_exit 'plutonium-bootstrapper-win32\.exe' 0
  exit
fi
exec ${sil_classic_qos_env_args[@]+"${sil_classic_qos_env_args[@]}"} "$wine" bin/plutonium-bootstrapper-win32.exe "$pmode" "$winpath" +name "${3:-Player}" -lan $extra ${pl_lan_connect_args[@]+"${pl_lan_connect_args[@]}"} >> "$log" 2>&1
