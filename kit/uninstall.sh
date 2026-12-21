#!/bin/bash
# Siliconium: remove a game's setup so it can be set up again from scratch.
# Everything removed goes to the Trash (nothing is deleted for good), and the
# games themselves are never touched.
#
#   uninstall.sh waw    forget the World at War folder
#   uninstall.sh bo1    forget the Black Ops folder; its shader caches go
#   uninstall.sh bo2    forget the Black Ops II folder
#   uninstall.sh iw5    forget the Modern Warfare 3 folder
#   uninstall.sh iw4    forget the Modern Warfare 2 (IW4X) folder
#   uninstall.sh cod4x  forget the Call of Duty 4 (CoD4X) folder; CoD4X's copy of
#                       a Steam download goes to the Trash
#   uninstall.sh iw7mod forget the Infinite Warfare (IW7-Mod) folder and its
#                       switches; IW7-Mod's copy of a Steam download goes to
#                       the Trash (its profile and saves are kept)
#   uninstall.sh horizonmw forget the Horizon MW folder and its switches; its
#                       copy of a Steam download goes to the Trash (its profile
#                       is kept)
#   uninstall.sh iw8mod forget the IW8-Mod (Modern Warfare 2019) folder and its
#                       switches, and trash its private runtimes and caches
#   uninstall.sh mw19   reset both runtimes and caches, keep the chosen folder
#   uninstall.sh coldwar reset Cold War's runtime, T9 Mod Manager and caches,
#                       keep the chosen folder
#   uninstall.sh bo6    reset Black Ops 6's runtime and caches, keep the chosen folder
#   uninstall.sh mw4    reset Modern Warfare 4's runtime and caches, keep the chosen folder
#   uninstall.sh iw6    forget the Ghosts folder and trash its campaign prefix
#   uninstall.sh boiii  forget the Black Ops III (Windows) folder
#   uninstall.sh bo2s   Black Ops II campaign through Steam: Steam's prefix
#                       (Steam, its sign-in, the game it downloaded) to the Trash
#   uninstall.sh bo2c   the offline Black Ops II campaign of Siliconium 1.0-1.2.0:
#                       puts the original t6sp.exe back and removes its Wine
#                       prefixes; the game itself stays
#   uninstall.sh all    the engine, the Wine prefix (Plutonium and its login),
#                       caches, logs and settings: Black Ops and Black Ops II
#                       both start from the beginning (Black Ops III untouched)
#   uninstall.sh bo3    BO3 Mac Client: Steam's launcher goes back into the
#                       game, BO3MacFix and the server browser go; the identity
#                       key is kept for the next install
#
# Progress lines start with "==> "; errors with "ERROR: ".
set -uo pipefail
kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/tools/migrate.sh"   # an install of the previous name
step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# Move to the Trash under a unique name.
trash() {
  local p=$1 name dest n=1
  [ -L "$p" ] || [ -e "$p" ] || return 0
  name="$(basename "$p") (Siliconium $(date '+%Y-%m-%d %H.%M.%S'))"
  mkdir -p "$HOME/.Trash"
  # A cache and its log folder can have the same name (iw8-gptk4).
  dest="$HOME/.Trash/$name"
  while [ -L "$dest" ] || [ -e "$dest" ]; do
    n=$((n + 1))
    dest="$HOME/.Trash/$name $n"
  done
  mv "$p" "$dest" || die "cannot move $p to the Trash"
}
forget() {  # remove settings.conf lines
  local k
  [ -f "$home/settings.conf" ] || return 0
  for k in "$@"; do sed -i '' "/^$k=/d" "$home/settings.conf"; done
}
stop_games() { [ -x "$kit/launch.sh" ] && bash "$kit/launch.sh" stop >/dev/null 2>&1; true; }

# Only stop servers belonging to the selected runtime. Native Wine normally
# links bin to the shared engine, which is passed explicitly as a fallback.
is_default_home() {
  case "$home" in
    "$HOME/Library/Application Support/Siliconium"|"/Users/Shared/Siliconium-$UID") return 0 ;;
    *) return 1 ;;
  esac
}

stop_iw8_server() {  # <prefix> <engine> [fallback engine]
  local prefix=$1 engine
  shift
  [ ! -L "$prefix" ] && [ -d "$prefix" ] || return 0
  for engine in "$@"; do
    [ ! -L "$engine" ] && [ ! -L "$engine/bin" ] &&
      [ ! -L "$engine/bin/wineserver" ] && [ -x "$engine/bin/wineserver" ] || continue
    WINEPREFIX="$prefix" "$engine/bin/wineserver" -k 2>/dev/null || true
    return 0
  done
}

# Unlink Steam bridge symlinks inside MW2019 Steam prefixes before trashing
# so prefix-steam's installation and sign-in data are never referenced in Trash.
unlink_mw19_steam_links() {  # <prefix>
  local pfx=$1 udir
  [ ! -L "$pfx" ] && [ -d "$pfx" ] || return 0
  if [ ! -L "$pfx/drive_c" ] && [ ! -L "$pfx/drive_c/Program Files (x86)" ]; then
    [ -L "$pfx/drive_c/Program Files (x86)/Steam" ] && rm -f "$pfx/drive_c/Program Files (x86)/Steam"
    if [ ! -L "$pfx/drive_c/Program Files (x86)/Common Files" ] &&
       [ -L "$pfx/drive_c/Program Files (x86)/Common Files/Steam" ]; then
      rm -f "$pfx/drive_c/Program Files (x86)/Common Files/Steam"
    fi
  fi
  if [ ! -L "$pfx/drive_c" ] && [ ! -L "$pfx/drive_c/users" ] && [ -d "$pfx/drive_c/users" ]; then
    for udir in "$pfx"/drive_c/users/*; do
      [ ! -L "$udir" ] && [ -d "$udir" ] || continue
      if [ ! -L "$udir/AppData" ] && [ ! -L "$udir/AppData/Local" ] && [ -L "$udir/AppData/Local/Steam" ]; then
        rm -f "$udir/AppData/Local/Steam"
      fi
    done
  fi
  return 0
}

trash_iw8_metal() {  # <mw19|iw8mod|iw8mod.144|iw8mod.138>
  local root id p
  [ -n "${1:-}" ] || return 0
  root=$(env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || return 0
  root=${root%/}
  [[ "$root" = /* ]] && [ ! -L "$root" ] && [ -d "$root" ] || return 0
  # Custom SIL_HOME test sandboxes must not trash the normal user's caches.
  case "$home" in
    "$HOME/Library/Application Support/Siliconium"|"/Users/Shared/Siliconium-$UID"|"$root/Siliconium") ;;
    *) [[ "$root" = "$home"/* ]] || return 0 ;;
  esac
  # Glob all Metal shader cache variants (legacy .mtl*, .bc*.nan*.opt1.os*, etc.).
  local ids=("$1")
  [ "$1" = iw8mod ] && ids+=(iw8)
  for id in "${ids[@]}"; do
    for p in "$root"/io.siliconium."$id".*; do
      [ -L "$p" ] || [ -e "$p" ] || continue
      trash "$p"
    done
  done
}

trash_coldwar_metal() {
  local root p
  root=$(env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || return 0
  root=${root%/}
  [[ "$root" = /* ]] && [ ! -L "$root" ] && [ -d "$root" ] || return 0
  # Custom SIL_HOME test sandboxes must not trash the normal user's caches.
  case "$home" in
    "$HOME/Library/Application Support/Siliconium"|"/Users/Shared/Siliconium-$UID"|"$root/Siliconium") ;;
    *) [[ "$root" = "$home"/* ]] || return 0 ;;
  esac
  for p in "$root"/io.siliconium.coldwar.*; do
    [ -L "$p" ] || [ -e "$p" ] || continue
    trash "$p"
  done
}

trash_bo6_metal() {
  local root p
  root=$(env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || return 0
  root=${root%/}
  [[ "$root" = /* ]] && [ ! -L "$root" ] && [ -d "$root" ] || return 0
  # Custom SIL_HOME test sandboxes must not trash the normal user's caches.
  case "$home" in
    "$HOME/Library/Application Support/Siliconium"|"/Users/Shared/Siliconium-$UID"|"$root/Siliconium") ;;
    *) [[ "$root" = "$home"/* ]] || return 0 ;;
  esac
  for p in "$root"/io.siliconium.bo6.*; do
    [ -L "$p" ] || [ -e "$p" ] || continue
    trash "$p"
  done
}

trash_bo7_metal() {
  local root p
  root=$(env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || return 0
  root=${root%/}
  [[ "$root" = /* ]] && [ ! -L "$root" ] && [ -d "$root" ] || return 0
  # Custom SIL_HOME test sandboxes must not trash the normal user's caches.
  case "$home" in
    "$HOME/Library/Application Support/Siliconium"|"/Users/Shared/Siliconium-$UID"|"$root/Siliconium") ;;
    *) [[ "$root" = "$home"/* ]] || return 0 ;;
  esac
  for p in "$root"/io.siliconium.bo7.*; do
    [ -L "$p" ] || [ -e "$p" ] || continue
    trash "$p"
  done
}

trash_mw4_metal() {
  local root p
  root=$(env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || return 0
  root=${root%/}
  [[ "$root" = /* ]] && [ ! -L "$root" ] && [ -d "$root" ] || return 0
  # Custom SIL_HOME test sandboxes must not trash the normal user's caches.
  case "$home" in
    "$HOME/Library/Application Support/Siliconium"|"/Users/Shared/Siliconium-$UID"|"$root/Siliconium") ;;
    *) [[ "$root" = "$home"/* ]] || return 0 ;;
  esac
  for p in "$root"/io.siliconium.mw4.*; do
    [ -L "$p" ] || [ -e "$p" ] || continue
    trash "$p"
  done
}

trash_iw8_engine() {
  local p
  for p in "$1" "$1.old" "$1.old".* "$1.new" "$1".tmp.?????? "$1.pid" "$1.lock"; do trash "$p"; done
}

case "${1:-}" in
waw)
  stop_games
  step "Removing the World at War setup"
  forget WAW_DIR
  trash "$home/cache/t4"
  step "World at War can be set up again"
  ;;
bo1)
  stop_games
  step "Removing the Black Ops setup"
  forget BO1_DIR
  trash "$home/cache/bo1"
  trash "$home/cache/bo1-mp"
  trash "$home/cache/plutonium-bootstrapper-win32.dxvk-cache"
  for f in "$home"/engine/lib64/mvkcache.bin.*; do trash "$f"; done
  step "Black Ops can be set up again"
  ;;
boiii)
  stop_games
  step "Removing the Black Ops III (Windows) setup"
  forget BOIII_DIR
  step "Black Ops III (Windows) can be set up again"
  ;;
bo2s)
  WINEPREFIX="$home/prefix-steam" "$home/engine/bin/wineserver" -k 2>/dev/null
  step "Removing Steam for Windows and its campaign"
  [ -d "$home/prefix-steam" ] && trash "$home/prefix-steam"
  step "Steam's prefix is in the Trash"
  ;;
bo2c)
  WINEPREFIX="$home/prefix-bo2c" "$home/engine/bin/wineserver" -k 2>/dev/null
  step "Removing the Black Ops II campaign setup"
  g=$(sed -n 's/^BO2C_DIR=//p' "$home/settings.conf" 2>/dev/null | tail -1)
  if [ -n "$g" ] && [ -d "$g" ]; then
    if [ -f "$g/t6sp.exe.steam" ]; then
      step "Putting the original t6sp.exe back"
      mv -f "$g/t6sp.exe.steam" "$g/t6sp.exe"
    fi
    rm -f "$g/steam_appid.txt"
    if [ -d "$g/Plugins.campaign-off" ] && [ ! -d "$g/Plugins" ]; then
      mv "$g/Plugins.campaign-off" "$g/Plugins"
    fi
    if [ -f "$g/players/.sil-defaults-hardware" ]; then
      trash "$g/players/hardware.chp"; rm -f "$g/players/.sil-defaults-hardware"
    fi
  fi
  forget BO2C_DIR
  trash "$home/prefix-bo2c"
  trash "$home/prefix-steamless"
  # Keep $home/campaign and $home/campaign/wineserver: Steam, Battle.net,
  # BO3 Mod Tools and Own Files share that wineserver symlink.
  for _f in "$home/campaign"/*; do
    [ -L "$_f" ] || [ -e "$_f" ] || continue
    [ "${_f##*/}" = wineserver ] && continue
    trash "$_f"
  done
  step "The campaign can be set up again"
  ;;
bo2)
  stop_games
  step "Removing the Black Ops II setup"
  forget BO2_DIR BO2_MODS
  step "Black Ops II can be set up again"
  ;;
iw5)
  stop_games
  step "Removing the Modern Warfare 3 setup"
  forget IW5_DIR
  trash "$home/cache/iw5"
  step "Modern Warfare 3 can be set up again"
  ;;
iw4)
  stop_games
  step "Removing the Modern Warfare 2 setup"
  forget IW4_DIR
  trash "$home/cache/iw4"
  step "Modern Warfare 2 can be set up again"
  ;;
cod4x)
  stop_games
  step "Removing the CoD4X setup"
  forget COD4X_DIR
  # CoD4X's copy of Steam's Call of Duty 4 (APFS clones, made again by Play);
  # CoD4X's profiles and identity stay in Steam's prefix (AppData\Local\CallofDuty4MW).
  # Steam's files leave it first, so the Trash never holds the game itself
  bash "$kit/tools/steam-copy.sh" release-all cod4x > /dev/null 2>&1
  trash "$home/cod4x"
  step "CoD4X can be set up again"
  ;;
iw7mod)
  stop_games
  step "Removing the IW7-Mod setup"
  forget IW7MOD_DIR IW7MOD_DXMT_FIX IW7MOD_SCREEN IW7MOD_DISPLAY_MODE IW7MOD_ASYNC IW7MOD_FRAME_PACING STEAM_MOD_IW
  # its download, and its APFS copies of Steam's Infinite Warfare (made again
  # by Play); each copy's iw7-mod folder (profile, saves) is kept and comes
  # back with the next copy. A folder the player chose keeps iw7-mod.exe;
  # IW7-Mod's identity and data stay in Steam's prefix. Steam's files leave
  # the copies first, so the Trash never holds the game itself
  bash "$kit/tools/steam-copy.sh" release-all iw7mod > /dev/null 2>&1
  trash "$home/mods/iw7mod"
  for c in "$home/iw7mod"/*; do
    [ -d "$c/iw7-mod" ] || continue
    mkdir -p "$home/iw7mod/kept/${c##*/}" && trash "$home/iw7mod/kept/${c##*/}/iw7-mod" &&
      mv "$c/iw7-mod" "$home/iw7mod/kept/${c##*/}/iw7-mod"
  done
  for c in "$home/iw7mod"/*; do [ "${c##*/}" = kept ] || trash "$c"; done
  step "IW7-Mod can be set up again"
  ;;
horizonmw)
  stop_games
  step "Removing the Horizon MW setup"
  forget HMW_DIR HMW_DXMT_FIX HMW_SCREEN HMW_DISPLAY_MODE HMW_ASYNC HMW_FRAME_PACING
  bash "$kit/tools/steam-copy.sh" release-all horizonmw > /dev/null 2>&1
  trash "$home/mods/horizonmw"
  for c in "$home/horizonmw"/*; do
    [ -d "$c/players2" ] || continue
    mkdir -p "$home/horizonmw/kept/${c##*/}" && trash "$home/horizonmw/kept/${c##*/}/players2" &&
      mv "$c/players2" "$home/horizonmw/kept/${c##*/}/players2"
  done
  for c in "$home/horizonmw"/*; do [ "${c##*/}" = kept ] || trash "$c"; done
  step "Horizon MW can be set up again"
  ;;
iw8mod|mw19)
  # Never traverse a redirected cache or logs directory during a reset.
  for d in "$home" "$home/cache" "$home/logs" "$home/settings.conf" "$HOME/.Trash"; do
    [ ! -L "$d" ] || die "Cannot reset an IW8 runtime through a symbolic link ($d)."
  done
  if [ "$1" = mw19 ]; then
    id=mw19
    title="Modern Warfare (2019)"
    native=prefix-mw19-native
    cache=mw19-native
  else
    id=iw8
    title=IW8-Mod
    native=prefix-iw8
    cache=iw8-gptk4
  fi
  step "Removing the $title runtime setup"
  stop_iw8_server "$home/$native" "$home/cache/$cache-engine" "$home/engine"
  stop_iw8_server "$home/prefix-$id-crossarch" "$home/cache/$id-crossarch-engine"
  if [ "$1" = mw19 ]; then
    stop_iw8_server "$home/prefix-mw19-steam-native" "$home/cache/mw19-native-engine" "$home/engine"
    stop_iw8_server "$home/prefix-mw19-steam-crossarch" "$home/cache/mw19-crossarch-engine"
    unlink_mw19_steam_links "$home/prefix-mw19-steam-native"
    unlink_mw19_steam_links "$home/prefix-mw19-steam-crossarch"
    # This is the runtime reset action. Users can launch again from OWN_MW19_DIR or Steam Library.
    forget '[[:space:]]*MW19_[A-Z0-9_]*[[:space:]]*' '[[:space:]]*STEAM_MW19_[A-Z0-9_]*[[:space:]]*'
    trash "$home/prefix-mw19-steam-native"
    trash "$home/prefix-mw19-steam-crossarch"
  else
    # Stop 1.44 and 1.38 with the same engines before moving any shared runtime.
    stop_iw8_server "$home/prefix-iw8-144" "$home/cache/iw8-gptk4-engine" "$home/engine"
    stop_iw8_server "$home/prefix-iw8-138" "$home/cache/iw8-gptk4-engine" "$home/engine"
    stop_iw8_server "$home/prefix-iw8-crossarch-144" "$home/cache/iw8-crossarch-engine"
    stop_iw8_server "$home/prefix-iw8-crossarch-138" "$home/cache/iw8-crossarch-engine"
    if is_default_home; then
      pkill -TERM -f 'metalsharp-apps/IW8-Mod' 2>/dev/null || true
      pkill -TERM -f 'iw8-fex-engine/MetalSharp-Wine\.app' 2>/dev/null || true
    fi
    forget '[[:space:]]*IW8MOD_[A-Z0-9_]*[[:space:]]*'
    trash "$home/prefix-iw8-144"
    trash "$home/prefix-iw8-138"
    trash "$home/prefix-iw8-crossarch-144"
    trash "$home/prefix-iw8-crossarch-138"
    for fex_prefix in "$home/prefix-iw8-fex" "$home/prefix-iw8-fex-144" "$home/prefix-iw8-fex-138"; do
      trash "$fex_prefix"
      trash "$fex_prefix.linuxhost-home"
    done
    trash_iw8_metal iw8mod.144
    trash_iw8_metal iw8mod.138
    trash_iw8_engine "$home/cache/iw8-engine"
    trash_iw8_engine "$home/cache/iw8-fex-engine"
    trash "$home/logs/iw8-linuxhost"
    trash "$home/logs/iw8-gptk4"
  fi
  trash "$home/$native"
  trash "$home/prefix-$id-crossarch"
  trash_iw8_engine "$home/cache/$cache-engine"
  trash_iw8_engine "$home/cache/$id-crossarch-engine"
  trash "$home/cache/$cache"
  trash "$home/cache/$id-crossarch"
  trash_iw8_metal "$1"
  [ "$1" != mw19 ] || trash "$home/logs/mw19"
  for log in "$home/logs/$1.log" "$home/logs/$1-wineboot.log" "$home/logs/$1"-*-wineboot.log "$home/logs/$1-steam"*.log; do
    trash "$log"
  done
  step "$title runtime can be set up again (game files were kept)"
  ;;
coldwar)
  # Never traverse a redirected cache or logs directory during a reset.
  for d in "$home" "$home/cache" "$home/logs" "$home/settings.conf" "$HOME/.Trash"; do
    [ ! -L "$d" ] || die "Cannot reset the Cold War runtime through a symbolic link ($d)."
  done
  step "Removing the Black Ops: Cold War runtime setup"
  stop_iw8_server "$home/prefix-coldwar-crossarch" "$home/cache/coldwar-crossarch-engine"
  stop_iw8_server "$home/prefix-coldwar-native" "$home/engine"
  if is_default_home; then
    pkill -TERM -if '(^|[[:space:]"])C:\\(coldwar\\BlackOpsColdWar|T9Mod\\T9ModManager)\.exe([[:space:]"]|$)' 2>/dev/null || true
  fi
  # This is the runtime reset action. Users can launch again from OWN_COLDWAR_DIR.
  forget '[[:space:]]*COLDWAR_[A-Z0-9_]*[[:space:]]*' '[[:space:]]*STEAM_COLDWAR_[A-Z0-9_]*[[:space:]]*'
  trash "$home/prefix-coldwar-crossarch"
  trash "$home/prefix-coldwar-native"
  trash_iw8_engine "$home/cache/coldwar-crossarch-engine"
  trash "$home/cache/coldwar-crossarch"
  trash "$home/t9mod"
  trash "$home/cache/t9mod"
  trash "$home/.t9-previous"
  for _t9 in "$home"/.t9-recovered-*; do
    [ -L "$_t9" ] || [ -e "$_t9" ] || continue
    trash "$_t9"
  done
  trash_coldwar_metal
  trash "$home/logs/coldwar"
  for log in "$home/logs/coldwar.log" "$home/logs/coldwar-wineboot.log" "$home/logs/coldwar"-*-wineboot.log; do
    trash "$log"
  done
  step "Black Ops: Cold War runtime can be set up again (game files were kept)"
  ;;
bo6)
  # Never traverse a redirected cache or logs directory during a reset.
  for d in "$home" "$home/cache" "$home/logs" "$home/settings.conf" "$HOME/.Trash"; do
    [ ! -L "$d" ] || die "Cannot reset the Black Ops 6 runtime through a symbolic link ($d)."
  done
  step "Removing the Black Ops 6 runtime setup"
  stop_iw8_server "$home/prefix-bo6-crossarch" "$home/cache/bo6-crossarch-engine"
  if is_default_home; then
    pkill -TERM -if '(^|[[:space:]"])C:\\bo6\\((sp24\\)?sp24-cod|cod)\.exe([[:space:]"]|$)' 2>/dev/null || true
  fi
  # This is the runtime reset action. Users can launch again from OWN_BO6_DIR.
  forget '[[:space:]]*BO6_[A-Z0-9_]*[[:space:]]*' '[[:space:]]*STEAM_BO6_[A-Z0-9_]*[[:space:]]*'
  trash "$home/prefix-bo6-crossarch"
  trash_iw8_engine "$home/cache/bo6-crossarch-engine"
  trash "$home/cache/bo6-crossarch"
  trash_bo6_metal
  trash "$home/logs/bo6"
  for log in "$home/logs/bo6.log" "$home/logs/bo6-wineboot.log" "$home/logs/bo6"-*-wineboot.log; do
    trash "$log"
  done
  step "Black Ops 6 runtime can be set up again (game files were kept)"
  ;;
bo7)
  # Never traverse a redirected cache or logs directory during a reset.
  for d in "$home" "$home/cache" "$home/logs" "$home/settings.conf" "$HOME/.Trash"; do
    [ ! -L "$d" ] || die "Cannot reset the Black Ops 7 runtime through a symbolic link ($d)."
  done
  step "Removing the Black Ops 7 runtime setup"
  stop_iw8_server "$home/prefix-bo7-native" "$home/cache/bo7-native-engine" "$home/engine"
  stop_iw8_server "$home/prefix-bo7-crossarch" "$home/cache/bo7-crossarch-engine"
  if is_default_home; then
    pkill -TERM -f 'metalsharp-apps/Kronos-BO7' 2>/dev/null || true
    pkill -TERM -f 'bo7-kronos-wine' 2>/dev/null || true
    pkill -TERM -if '(^|[[:space:]"])([A-Z]:\\.*\\)?(KronosLauncher|cod25-cod)\.exe([[:space:]"]|$)' 2>/dev/null || true
  fi
  forget '[[:space:]]*BO7_[A-Z0-9_]*[[:space:]]*' '[[:space:]]*STEAM_BO7_[A-Z0-9_]*[[:space:]]*'
  trash "$home/prefix-bo7-native"
  trash_iw8_engine "$home/cache/bo7-native-engine"
  trash "$home/cache/bo7-native"
  trash "$home/prefix-bo7-crossarch"
  trash_iw8_engine "$home/cache/bo7-crossarch-engine"
  trash "$home/cache/bo7-crossarch"
  # Keep $home/cache/bo7-crossarch-downloads on single-game BO7 reset: it is
  # the shared CrossArch Wine 12 archive cache used by BO7/MW19/CW/BO6/MW4.
  trash "$home/prefix-bo7-fex"
  trash "$home/prefix-bo7-fex.linuxhost-home"
  trash_iw8_engine "$home/cache/bo7-kronos-wine"
  trash_bo7_metal
  trash "$home/logs/bo7-kronos"
  for log in "$home/logs/bo7-kronos.log" "$home/logs/bo7-kronos-wineboot.log" "$home/logs/bo7-kronos"-*-wineboot.log \
             "$home/logs/bo7-wineboot.log" "$home/logs/bo7"-*-wineboot.log; do
    trash "$log"
  done
  step "Black Ops 7 runtime can be set up again (game files were kept)"
  ;;
mw4)
  # Never traverse a redirected cache or logs directory during a reset.
  for d in "$home" "$home/cache" "$home/logs" "$home/settings.conf" "$HOME/.Trash"; do
    [ ! -L "$d" ] || die "Cannot reset the Modern Warfare 4 runtime through a symbolic link ($d)."
  done
  step "Removing the Modern Warfare 4 runtime setup"
  stop_iw8_server "$home/prefix-mw4-crossarch" "$home/cache/mw4-crossarch-engine"
  if is_default_home; then
    pkill -TERM -if '(^|[[:space:]"])C:\\mw4\\(sp26\\)?sp26-cod\.exe([[:space:]"]|$)' 2>/dev/null || true
  fi
  # This is the runtime reset action. Users can launch again from OWN_MW4_DIR.
  forget '[[:space:]]*MW4_[A-Z0-9_]*[[:space:]]*' '[[:space:]]*STEAM_MW4_[A-Z0-9_]*[[:space:]]*'
  trash "$home/prefix-mw4-crossarch"
  trash_iw8_engine "$home/cache/mw4-crossarch-engine"
  trash "$home/cache/mw4-crossarch"
  trash_mw4_metal
  trash "$home/logs/mw4"
  for log in "$home/logs/mw4.log" "$home/logs/mw4-wineboot.log" "$home/logs/mw4"-*-wineboot.log; do
    trash "$log"
  done
  step "Modern Warfare 4 runtime can be set up again (game files were kept)"
  ;;
iw6)
  if [ -d "$home/prefix-iw6" ] && [ -x "$home/engine/bin/wineserver" ]; then
    WINEPREFIX="$home/prefix-iw6" "$home/engine/bin/wineserver" -k 2>/dev/null || true
    WINEPREFIX="$home/prefix-iw6" "$home/engine/bin/wineserver" -w 2>/dev/null || true
  fi
  step "Removing the Ghosts campaign setup"
  forget IW6_DIR IW6_ASYNC IW6_FRAME_PACING IW6_MAXFPS IW6_TUNE IW6_GPU_ID
  trash "$home/prefix-iw6"
  step "Ghosts can be set up again"
  ;;
all)
  stop_games
  stop_iw8_server "$home/prefix-iw6" "$home/engine"
  stop_iw8_server "$home/prefix-battlenet" "$home/engine"
  stop_iw8_server "$home/prefix-mw19-native" "$home/cache/mw19-native-engine" "$home/engine"
  stop_iw8_server "$home/prefix-mw19-crossarch" "$home/cache/mw19-crossarch-engine"
  stop_iw8_server "$home/prefix-mw19-steam-native" "$home/cache/mw19-native-engine" "$home/engine"
  stop_iw8_server "$home/prefix-mw19-steam-crossarch" "$home/cache/mw19-crossarch-engine"
  unlink_mw19_steam_links "$home/prefix-mw19-steam-native"
  unlink_mw19_steam_links "$home/prefix-mw19-steam-crossarch"
  stop_iw8_server "$home/prefix-iw8" "$home/cache/iw8-gptk4-engine" "$home/engine"
  stop_iw8_server "$home/prefix-iw8-144" "$home/cache/iw8-gptk4-engine" "$home/engine"
  stop_iw8_server "$home/prefix-iw8-138" "$home/cache/iw8-gptk4-engine" "$home/engine"
  stop_iw8_server "$home/prefix-iw8-crossarch" "$home/cache/iw8-crossarch-engine"
  stop_iw8_server "$home/prefix-iw8-crossarch-144" "$home/cache/iw8-crossarch-engine"
  stop_iw8_server "$home/prefix-iw8-crossarch-138" "$home/cache/iw8-crossarch-engine"
  stop_iw8_server "$home/prefix-coldwar-crossarch" "$home/cache/coldwar-crossarch-engine"
  stop_iw8_server "$home/prefix-coldwar-native" "$home/engine"
  stop_iw8_server "$home/prefix-bo6-crossarch" "$home/cache/bo6-crossarch-engine"
  stop_iw8_server "$home/prefix-bo7-native" "$home/cache/bo7-native-engine" "$home/engine"
  stop_iw8_server "$home/prefix-bo7-crossarch" "$home/cache/bo7-crossarch-engine"
  stop_iw8_server "$home/prefix-mw4-crossarch" "$home/cache/mw4-crossarch-engine"
  step "Removing the engine, Plutonium, Direct3D 12 runtimes and settings"
  for d in engine prefix prefix-iw6 battlenet \
           prefix-mw19-native prefix-mw19-crossarch \
           prefix-mw19-steam-native prefix-mw19-steam-crossarch \
           prefix-iw8 prefix-iw8-144 prefix-iw8-138 prefix-iw8-crossarch prefix-iw8-crossarch-144 prefix-iw8-crossarch-138 \
           prefix-iw8-fex prefix-iw8-fex.linuxhost-home prefix-iw8-fex-144 prefix-iw8-fex-144.linuxhost-home prefix-iw8-fex-138 prefix-iw8-fex-138.linuxhost-home \
           prefix-coldwar-crossarch prefix-coldwar-native \
           prefix-bo6-crossarch \
           prefix-bo7-native prefix-bo7-crossarch prefix-bo7-fex prefix-bo7-fex.linuxhost-home \
           prefix-mw4-crossarch \
           t9mod logs downloads; do
    trash "$home/$d"
  done
  # Preserve user-imported Apple GPTK 4 ($home/cache/gptk4) across full resets.
  if [ -d "$home/cache" ] && [ ! -L "$home/cache" ]; then
    for _c in "$home/cache"/* "$home/cache"/.*; do
      case "${_c##*/}" in .|..|gptk4) continue ;; esac
      [ -L "$_c" ] || [ -e "$_c" ] || continue
      trash "$_c"
    done
    rmdir "$home/cache" 2>/dev/null || true
  fi
  trash_iw8_metal mw19
  trash_iw8_metal iw8mod
  trash_iw8_metal iw8mod.144
  trash_iw8_metal iw8mod.138
  trash_coldwar_metal
  trash_bo6_metal
  trash_bo7_metal
  trash_mw4_metal
  # BO3's choice stays with BO3
  if [ -f "$home/settings.conf" ]; then
    grep '^BO3_' "$home/settings.conf" > "$home/settings.keep" || true
    trash "$home/settings.conf"
    if [ -s "$home/settings.keep" ]; then mv "$home/settings.keep" "$home/settings.conf"; else rm -f "$home/settings.keep"; fi
  fi
  step "Black Ops, Black Ops II, Modern Warfare 2 and Modern Warfare 3 can be set up again"
  ;;
bo3)
  pgrep -f CoDBlkOps3_Exe >/dev/null && die "quit Black Ops III first"
  osascript -e 'quit app id "io.github.bo3macclient"' >/dev/null 2>&1
  g=$(bash "$kit/bo3.sh" status 2>/dev/null | sed -n 's/^game=//p')
  step "Removing BO3 Mac Client"
  if [ -n "$g" ] && [ -d "$g/BO3MacFix" ]; then
    # keep the identity key (rank and VIP on community servers): the
    # installer restores identity-key-*.dat from bo3/Personal
    if [ -f "$g/BO3MacFix/boiii_key.dat" ]; then
      mkdir -p "$home/bo3/Personal"
      cp -p "$g/BO3MacFix/boiii_key.dat" "$home/bo3/Personal/identity-key-saved.dat"
      step "Identity key kept in Siliconium/bo3/Personal"
    fi
    m="$g/CoDBlkOps3.app/Contents/MacOS"
    if [ -f "$m/AppBundleExe_backup" ]; then
      mv -f "$m/AppBundleExe_backup" "$m/AppBundleExe" || die "cannot restore Steam's launcher"
      step "Steam's launcher is back in the game"
    fi
    trash "$g/BO3MacFix"
  fi
  trash "$home/bo3/T7 Server Browser.app"
  rm -f "$home/bo3/version"
  step "BO3 Mac Client removed"
  ;;
*)
  die "usage: uninstall.sh waw | bo1 | bo2 | iw5 | iw4 | cod4x | iw7mod | horizonmw | iw8mod | bo7 | mw19 | coldwar | bo6 | mw4 | iw6 | bo2s | bo2c | boiii | all | bo3"
  ;;
esac
