#!/bin/bash
# Siliconium: Battle.net (Blizzard's desktop app for Windows), in its own Wine
# prefix (prefix-battlenet), apart from Steam and the other games. The player
# signs in with their Battle.net account and installs their Call of Duty games
# there (Black Ops 4 is sold only on Battle.net); Battle.net starts them (and
# checks their licences).
#
# Its own prefix, not Steam's: a game start stops everything in its prefix
# (launch.sh restarts the launcher so it and the game get Siliconium's
# settings), so in Steam's prefix every Steam game would have closed Battle.net
# and its downloads, and every Battle.net game Steam.
#
#   battlenet.sh status          battlenet=installed|missing  signedin=yes|no  running=yes|no
#   battlenet.sh library         one line per game in the catalog:
#                                <id>|<state>|<folder>   state: installed|downloading|missing
#   battlenet.sh setup           creates prefix-battlenet, downloads Blizzard's
#                                installer, installs Battle.net (its window) and
#                                opens it to sign in
#   battlenet.sh open            opens Battle.net's window (sign in, installs)
#   battlenet.sh drives          lists mounted external drives & their Wine letters:
#                                <letter>|<mountpoint>|<name>|<fstype>|<free_bytes>|<total_bytes>
#   battlenet.sh map-drive <dir> maps a drive/folder as a fixed Windows drive in Battle.net
#   battlenet.sh download <id>   opens the game's page in Battle.net (Install there)
#   battlenet.sh start           starts Battle.net in the background if it isn't open
#   battlenet.sh wait            waits (up to 3 minutes) until Battle.net is signed in
#   battlenet.sh gamedir <id>    the game's folder (empty if not installed)
#   battlenet.sh state <id>      installed|downloading|missing
#   battlenet.sh launch <id>     asks Battle.net to start the game
#   battlenet.sh stop            closes Battle.net (everything in its prefix)
#
# Progress lines start with "==> "; errors with "ERROR: ".
set -uo pipefail
kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$kit/tools/migrate.sh"   # an install of the previous name
. "$kit/tools/external-drives.sh"
if [ -f "$kit/tools/rosetta-hot-pages.sh" ]; then
  . "$kit/tools/rosetta-hot-pages.sh"
  sil_rosetta_hot_pages_load_settings "$home/settings.conf"
  sil_rosetta_hot_pages_resolve other
fi
engine="$home/engine"
export WINEPREFIX="$home/prefix-battlenet" WINEMSYNC=1 WINEDEBUG=${WINEDEBUG:--all} CX_ROOT="$engine"
# Battle.net stays open in the background: its Wine server runs through a link
# outside the engine folder (as Steam's), so the app doesn't count it as a game
case ${1:-} in
  status|library|drives|state|gamedir|wait) ;;
  *)
    mkdir -p "$home/campaign" "$home/logs"
    ln -sfn "$engine/bin/wineserver" "$home/campaign/wineserver"
    ;;
esac
export WINESERVER="$home/campaign/wineserver"
wine="$engine/lib/wine/x86_64-unix/wine"
. "$kit/tools/battlenet-games.sh"
# Battle.net runs from its own clone of the engine (bnet_use_engine, see
# tools/battlenet-games.sh), for every command that may start it. Sync DXMT
# winemetal.so and core Wine Unix modules (winemac.so, ntdll.so) into $engine
# first so Open Battle.net also receives updated payloads without launch.sh.
bnet_sync_own_engine_module() {   # <module_name>
  local mod=$1
  local driver="$engine/lib/wine/x86_64-unix/$mod"
  local patched="$kit/payload/x86_64-unix/$mod" allow digest staged
  [ -f "$kit/launch.sh" ] && [ -f "$patched" ] && [ -f "$driver" ] &&
    grep -Fxq 'base=own 0.2.3' "$engine/siliconium.version" 2>/dev/null || return 0
  cmp -s "$driver" "$patched" && return 0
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
  digest=$(/usr/bin/shasum -a 256 < "$driver" 2>/dev/null) || return 1
  case " $allow " in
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
case "${1:-}" in
  setup|open|download|start|launch)
    [ -f "$kit/tools/sync-dxmt.sh" ] && . "$kit/tools/sync-dxmt.sh" && install_own_winemetal || true
    bnet_sync_own_engine_module winemac.so || true
    bnet_sync_own_engine_module ntdll.so || true
    bnet_use_engine
    ;;
esac
downloads="$home/downloads"
step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

case "${1:-}" in
status)
  bnet_installed && echo "battlenet=installed" || echo "battlenet=missing"
  bnet_signed_in && echo "signedin=yes" || echo "signedin=no"
  bnet_running && echo "running=yes" || echo "running=no"
  ;;
library)
  products=$(bnet_products)
  while read -r id uid code exe name; do
    bnet_read_product "$uid" "$exe" "$products"
    printf '%s|%s|%s\n' "$id" "$bnet_status" "$bnet_folder"
  done < <(bnet_catalog)
  ;;
setup)
  [ -x "$wine" ] || die "install the Siliconium engine first"
  if [ ! -f "$WINEPREFIX/system.reg" ]; then
    step "Creating Battle.net's own Wine prefix"
    WINEDLLOVERRIDES="mscoree,mshtml=" "$wine" wineboot --init > "$home/logs/battlenet-wineboot.log" 2>&1
    "$WINESERVER" -w
    [ -f "$WINEPREFIX/system.reg" ] || die "Wine could not create Battle.net's prefix (see logs/battlenet-wineboot.log)"
  fi
  bnet_prefix_settings
  sil_ext_sync_prefix "$WINEPREFIX" "$wine"
  if ! bnet_installed; then
    mkdir -p "$downloads"
    step "Downloading Battle.net for Windows (Blizzard)"
    curl -fsSL --retry 3 -o "$downloads/Battle.net-Setup.exe.part" \
      "https://www.battle.net/download/getInstallerForGame?os=win&gameProgram=BATTLENET_APP&version=Live" || {
      rm -f "$downloads/Battle.net-Setup.exe.part"; die "cannot download Battle.net"; }
    mv -f "$downloads/Battle.net-Setup.exe.part" "$downloads/Battle.net-Setup.exe"
    # Blizzard's signed installer (its signing certificate names the company).
    # grep reads the file itself: `strings | grep -q` ends strings early with
    # SIGPIPE, which pipefail counts as a failure (exit 141)
    LC_ALL=C grep -aq 'Blizzard Entertainment, Inc\.' "$downloads/Battle.net-Setup.exe" ||
      { rm -f "$downloads/Battle.net-Setup.exe"; die "unexpected Battle.net installer"; }
    step "Installing Battle.net: confirm in its window (Continue)"
    "$wine" "$downloads/Battle.net-Setup.exe" --lang=enUS \
      --installpath="C:\\Program Files (x86)\\Battle.net" > "$home/logs/battlenet-setup.log" 2>&1
    # (the installer opens Battle.net itself when it is done; Battle.net
    # updates itself, a new setup downloads the installer again)
    for _ in $(seq 1 300); do bnet_installed && break; sleep 2; done
    rm -f "$downloads/Battle.net-Setup.exe"; rmdir "$downloads" 2> /dev/null || true
    bnet_installed || die "Battle.net did not install (see logs/battlenet-setup.log)"
  fi
  step "Opening Battle.net: sign in with your account (tick Keep me logged in)"
  bnet_running || bnet_start_client
  ;;
open)
  bnet_installed || die "Battle.net is not installed: press Install Battle.net first"
  bnet_prefix_settings
  sil_ext_sync_prefix "$WINEPREFIX" "$wine"
  if bnet_running; then bnet_cmd; else bnet_start_client; fi
  ;;
drives)
  [ -d "$WINEPREFIX/dosdevices" ] && sil_ext_sync_prefix "$WINEPREFIX" ""
  mounted_lines=$(sil_ext_list_mounted_external)
  [ -n "$mounted_lines" ] || exit 0
  while IFS=$'\t' read -r mp fs; do
    [ -n "$mp" ] || continue
    l=$(sil_ext_letter_for "$mp" "$WINEPREFIX" 2>/dev/null || true)
    [ -n "$l" ] || continue
    win_l=$(printf '%s' "$l" | tr 'a-z' 'A-Z')
    name=$(basename -- "$mp"); name=${name//|/ }
    free_b=0 total_b=0
    mi=$(sil_ext_mount_info "$mp" 2>/dev/null || true)
    [ -n "$mi" ] && IFS='|' read -r _ _ _ total_b free_b _ <<< "$mi"
    printf '%s:|%s|%s|%s|%s|%s\n' "$win_l" "$mp" "$name" "$fs" "${free_b:-0}" "${total_b:-0}"
  done <<< "$mounted_lines"
  ;;
map-drive)
  bnet_installed || die "Battle.net is not installed: press Install Battle.net first"
  raw=${2:-}
  [ -n "$raw" ] && [ -d "$raw" ] || die "choose an existing drive or folder for Battle.net games"
  raw=$(cd -P -- "$raw" 2>/dev/null && pwd -P) || raw=${raw%/}
  mi=$(sil_ext_mount_info "$raw") ||
    die "Could not inspect this drive: make sure it is connected and try again."
  IFS='|' read -r m_mp m_fs m_ro m_tot m_avail m_ext <<< "$mi"
  if [ "$m_ro" = 1 ]; then
    if [ "$m_fs" = ntfs ]; then
      die "This drive is formatted as NTFS, which is read-only on macOS. Format it as APFS in Disk Utility (back up your files first) or choose an APFS / exFAT drive."
    fi
    die "This drive is read-only. Choose a writable drive (APFS or exFAT)."
  fi
  probe="$raw/.siliconium-write-test.$$"
  if ! : > "$probe" 2>/dev/null; then
    die "Siliconium cannot write to \"$raw\". Allow Siliconium under System Settings → Privacy & Security → Files and Folders (Removable Volumes), then try again."
  fi
  rm -f "$probe"
  target=$raw
  [ "$m_ext" = 1 ] && target=$m_mp
  step "Mapping the drive for Battle.net"
  letter=$(sil_ext_letter_for "$target" "$WINEPREFIX") || die "Could not assign a Windows drive letter to this drive."
  sil_ext_link_drive "$WINEPREFIX" "$letter" "$target" "$wine" || die "Could not map drive in Battle.net."
  [ -d "$home/prefix-steam/dosdevices" ] && sil_ext_link_drive "$home/prefix-steam" "$letter" "$target" "" || true
  win_l=$(printf '%s' "$letter" | tr 'a-z' 'A-Z')
  step "Mapped as ${win_l}:\\ in Battle.net (choose ${win_l}:\\ when installing a game)"
  ;;
download)
  bnet_installed || die "Battle.net is not installed: press Install Battle.net first"
  code=$(bnet_field "${2:-}" 3); [ -n "$code" ] || die "unknown game: ${2:-}"
  sil_ext_sync_prefix "$WINEPREFIX" "$wine"
  bnet_ensure_running || die "Battle.net did not finish signing in: sign in in Battle.net's window and try again"
  bnet_cmd --game="$(bnet_field "$2" 2)"
  ;;
start)
  bnet_installed || die "Battle.net is not installed: press Install Battle.net first"
  bnet_prefix_settings
  sil_ext_sync_prefix "$WINEPREFIX" "$wine"
  # in the background (its window stays minimized), as Steam's -silent
  bnet_running || bnet_start_client --autostarted
  ;;
wait)
  for _ in $(seq 1 90); do bnet_signed_in && exit 0; sleep 2; done
  die "Battle.net did not sign in: sign in in Battle.net's window, then try again"
  ;;
gamedir) bnet_gamedir "${2:?id}" ;;
state) bnet_state "${2:?id}" ;;
launch)
  code=$(bnet_field "${2:-}" 3); [ -n "$code" ] || die "unknown game: ${2:-}"
  bnet_cmd --exec="launch $code"
  ;;
stop)
  "$WINESERVER" -k 2> /dev/null
  "$WINESERVER" -w 2> /dev/null
  if [ -n "${WINEPREFIX:-}" ] && [ -d "$WINEPREFIX" ] && [ ! -L "$WINEPREFIX" ]; then
    _pfx_real=$(cd -P -- "$WINEPREFIX" 2>/dev/null && pwd -P) || _pfx_real="$WINEPREFIX"
    _pfx_real=${_pfx_real%/}
    if [ -n "$_pfx_real" ] && [ "$_pfx_real" != "/" ]; then
      for _pid in $(/usr/bin/pgrep -if 'winedevice(-ec)?\.exe|plugplay\.exe|explorer\.exe|services\.exe|svchost\.exe|rpcss\.exe|conhost\.exe' 2>/dev/null || true); do
        _cwd=$(/usr/sbin/lsof -a -p "$_pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1 || true)
        case "$_cwd/" in "$_pfx_real/"*) kill -KILL "$_pid" 2>/dev/null || true ;; esac
      done
    fi
  fi
  true
  ;;
*)
  die "usage: battlenet.sh status | library | drives | map-drive <dir> | setup | open | download <id> | start | wait | gamedir <id> | state <id> | launch <id> | stop"
  ;;
esac
