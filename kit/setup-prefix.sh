#!/bin/bash
# Siliconium: the Wine prefix the games run in, with Plutonium.
#
#   setup-prefix.sh init                    new prefix only (no Plutonium)
#   setup-prefix.sh init-iw6                isolated Ghosts campaign prefix
#   setup-prefix.sh setup <game> <folder> [installer folder]
#                                           sign in once and link the selected game
#   setup-prefix.sh import <prefix>         copy an existing prefix (keeps the
#                                           Plutonium login and game settings)
#   setup-prefix.sh plutonium <game folder> (re)install Plutonium in the prefix
#
# Progress lines start with "==> "; errors with "ERROR: ".
set -uo pipefail
kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/tools/migrate.sh"   # an install of the previous name
engine="$home/engine"
export WINEPREFIX="$home/prefix" CX_ROOT="$engine" WINESERVER="$engine/bin/wineserver"
export WINEDLLPATH="$engine/lib/wine/x86_64-windows:$engine/lib/wine/x86_64-unix"
# plutonium.exe (Plutonium's installer, downloaded from plutonium.pw) is a .NET program: keep Wine Mono on
# here (launch.sh turns it off for the games and the launcher, which are not).
export WINEMSYNC=1 WINEDEBUG=-all WINEDLLOVERRIDES="mshtml="
if [ "${1:-}" = init-iw6 ]; then
  export WINEPREFIX="$home/prefix-iw6" WINEDLLOVERRIDES="mscoree,mshtml="
fi
wine="$engine/lib/wine/x86_64-unix/wine"
plutonium="$WINEPREFIX/drive_c/users/crossover/AppData/Local/Plutonium"
cfg="$plutonium/config.json"
. "$kit/tools/winpath.sh"
[ -f "$kit/tools/configure-ds4.sh" ] && . "$kit/tools/configure-ds4.sh"
if [ -f "$kit/tools/rosetta-hot-pages.sh" ]; then
  . "$kit/tools/rosetta-hot-pages.sh"
  sil_rosetta_hot_pages_load_settings "$home/settings.conf"
  case "${1:-}" in
    setup|create|plutonium|sign-in) sil_rosetta_hot_pages_resolve plutonium ;;
    *)                              sil_rosetta_hot_pages_resolve other ;;
  esac
fi
step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[ -x "$wine" ] || die "install the engine first"
mkdir -p "$home/logs"

plutonium_binaries_installed() {
  [ -f "$plutonium/bin/plutonium-launcher-win32.exe" ] &&
    [ -f "$plutonium/bin/plutonium-bootstrapper-win32.exe" ]
}

plutonium_ready() {
  plutonium_binaries_installed && [ -s "$cfg" ] &&
    /usr/bin/python3 -I "$kit/tools/plutonium-config.py" signed-in "$cfg"
}

configure_prefix_controllers() {
  declare -F configure_ds4_env >/dev/null 2>&1 || return 0
  configure_ds4_env
  configure_ds4_xinput "$WINEPREFIX" "$wine" ||
    printf '%s\n' 'Warning: could not set up PlayStation controller XInput mapping.' >&2
  configure_ds4_cx_env "$WINEPREFIX" || true
}

init_prefix() {
  local log=${1:-wineboot.log}
  if [ ! -f "$WINEPREFIX/system.reg" ] || [ ! -d "$WINEPREFIX/drive_c" ]; then
    step "Creating the Wine prefix"
    "$wine" wineboot --init > "$home/logs/$log" 2>&1 ||
      die "Wine could not create the prefix (see logs/$log)"
    "$WINESERVER" -w 2>/dev/null
    [ -f "$WINEPREFIX/system.reg" ] && [ -d "$WINEPREFIX/drive_c" ] ||
      die "Wine could not create the prefix (see logs/$log)"
  fi
  configure_prefix_controllers
}

# Plutonium's official installer (the "Download" button on plutonium.pw)
plutonium_url=https://cdn.plutonium.pw/updater/plutonium.exe

# EXIT also runs when init_prefix aborts. Bash 3.2 unwinds function locals
# before running it, so keep the two resources it owns at script scope.
plutonium_download_pid=
plutonium_stage=
cleanup_plutonium_download() {
  if [ -n "$plutonium_download_pid" ]; then
    # curl can finish long before a failed wineboot. Only signal our live job.
    if [ "$(jobs -pr)" = "$plutonium_download_pid" ]; then
      kill "$plutonium_download_pid" 2>/dev/null || true
    fi
    wait "$plutonium_download_pid" 2>/dev/null || true
  fi
  [ -z "$plutonium_stage" ] || rm -rf "$plutonium_stage"
}

# Only curl runs in the background. Wine must finish before we can use
# either the downloaded installer or the offline copy from the game folder.
prepare_plutonium() {
  local out=$1 tmp size status=0 cancelled=0
  tmp="$out.part"
  # Defer cancellation until we have the child's PID.
  trap 'cancelled=1' HUP INT TERM
  curl -fsSL --proto '=https' --tlsv1.2 --retry 3 --connect-timeout 15 --speed-limit 1 --speed-time 30 -o "$tmp" "$plutonium_url" &
  plutonium_download_pid=$!
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  [ "$cancelled" = 0 ] || exit 130
  init_prefix
  wait "$plutonium_download_pid" || status=$?
  plutonium_download_pid=
  if [ "$status" != 0 ]; then rm -f "$tmp"; return 1; fi
  size=$(stat -f %z "$tmp" 2>/dev/null || echo 0)
  if [ "$size" -lt 1000000 ] || [ "$size" -gt 64000000 ] || [ "$(head -c 2 "$tmp")" != MZ ]; then
    rm -f "$tmp"; return 1
  fi
  mv -f "$tmp" "$out"
}

plutonium_launcher_renderer() {
  # The updater opens the launcher itself on first install. Give its window
  # the same renderer as sign-in and launch.sh, without changing any game.
  "$wine" reg add 'HKCU\Software\Wine\AppDefaults\plutonium-launcher-win32.exe\Direct3D' /v renderer /d gl /f > /dev/null 2>&1 || true
}

signin_plutonium() {
  init_prefix
  plutonium_binaries_installed || die "Plutonium is not installed yet"
  plutonium_launcher_renderer
  step "Plutonium is already installed — opening it to sign in (Siliconium closes it automatically when you are in)"
  (cd "$plutonium/bin" && exec "$wine" "$plutonium/bin/plutonium-launcher-win32.exe") > "$home/logs/plutonium-signin.log" 2>&1 &
  local launcher=$! token= quiet= i
  for i in $(seq 1 300); do
    if plutonium_ready; then token=1; break; fi
    if pgrep -f 'plutonium-(launcher|bootstrapper)-win32\.exe' >/dev/null 2>&1; then
      quiet=0
    else
      quiet=$((quiet + 1))
      [ "$quiet" -ge 5 ] && break
    fi
    sleep 1
  done
  if [ -n "$token" ]; then
    step "Signed in to Plutonium; closing it"
    sleep 1   # let the launcher flush config.json
  fi
  "$WINESERVER" -k 2>/dev/null
  "$WINESERVER" -w 2>/dev/null
  wait "$launcher" 2>/dev/null || true
  plutonium_ready ||
    die "You did not finish signing in to Plutonium. Press Sign in again and log in to your account; Siliconium closes it automatically when you are in."
  step "Signed in to Plutonium"
}

install_plutonium() {
  local game=${1:-}
  # Repair an existing prefix before deciding whether to download anything.
  # A fresh prefix can be created while the independent download is running.
  if [ -e "$WINEPREFIX" ] || [ -L "$WINEPREFIX" ]; then init_prefix; fi
  # If Plutonium's binaries are already installed in the prefix (e.g. the user
  # logged out of Plutonium and restarted), never wipe or re-download plutonium.exe:
  # open the installed launcher directly so they can sign back in.
  if plutonium_binaries_installed && [ "${FORCE_REINSTALL:-0}" != 1 ]; then
    signin_plutonium
    return $?
  fi
  # Run the installer from a copy in Siliconium's own folder: Plutonium's
  # installer is a .NET program, and .NET cannot open a file below a folder
  # whose name Windows does not allow (a trailing space, as in "CoD ", or a
  # dot): it crashed with DirectoryNotFoundException before its window opened.
  # It is an updater that writes plutonium.new.exe next to itself; keep that
  # out of the game folder too.
  mkdir -p "$home/cache" || die "could not prepare Plutonium's installer"
  plutonium_stage=$(mktemp -d "$home/cache/plutonium-installer.XXXXXX") ||
    die "could not prepare Plutonium's installer"
  trap cleanup_plutonium_download EXIT
  # The latest installer from plutonium.pw, as for boiii.exe; a plutonium.exe
  # in the game folder is only used when plutonium.pw cannot be reached.
  step "Downloading Plutonium's installer from plutonium.pw"
  if ! prepare_plutonium "$plutonium_stage/plutonium.exe"; then
    if [ -n "$game" ] && [ -f "$game/plutonium.exe" ]; then
      step "plutonium.pw could not be reached: using the plutonium.exe in the game folder"
      cp "$game/plutonium.exe" "$plutonium_stage/plutonium.exe" || die "could not copy plutonium.exe from $game"
    else
      die "could not download Plutonium from plutonium.pw: check your internet connection and press Install again"
    fi
  fi
  step "Starting the Plutonium updater…"
  plutonium_launcher_renderer
  trap - EXIT HUP INT TERM
  (cd "$plutonium_stage" && exec "$wine" plutonium.exe) > "$home/logs/plutonium-install.log" 2>&1 &
  local installer=$! token= quiet= i p_t0= p_kb0=0 p_last_kb=0 p_kb p_now p_dt p_dkb p_mb p_extra p_ready_shown=0
  for i in $(seq 1 300); do
    if plutonium_ready; then token=1; break; fi
    # The updater writes the launcher before the rest of the files and
    # exposes no reliable total. Report disk growth until it opens the client.
    if [ "$p_ready_shown" = 0 ] && [ $((i % 2)) = 0 ] && [ -d "$plutonium" ]; then
      p_kb=$(du -sk "$plutonium" 2>/dev/null | awk '{print $1}'); p_kb=${p_kb:-0}
      if plutonium_binaries_installed && pgrep -if 'plutonium-launcher-win32\.exe' >/dev/null 2>&1; then
        step "Sign in to Plutonium to finish setup."
        p_ready_shown=1
      elif [ "$p_kb" -gt "$p_last_kb" ]; then
        p_now=$(date +%s)
        [ -z "$p_t0" ] && { p_t0=$p_now; p_kb0=$p_kb; }
        p_mb=$((p_kb / 1024))
        p_dt=$((p_now - p_t0))
        p_dkb=$((p_kb - p_kb0))
        p_extra=""
        if [ "$p_dt" -ge 2 ] && [ "$p_dkb" -gt 256 ]; then
          p_extra=$(awk -v d="$p_dkb" -v t="$p_dt" 'BEGIN { printf " (%.1f MB/s)", (d / 1024.0) / t }')
        fi
        step "Installing Plutonium · ${p_mb} MB${p_extra}"
        p_last_kb=$p_kb
      fi
    fi
    # plutonium.exe is an updater: it downloads plutonium.new.exe and exits
    # before the new installer opens the launcher. Do not mistake that exit
    # for a failed install (which used to kill wineserver too early).
    if kill -0 "$installer" 2>/dev/null ||
       pgrep -f 'plutonium(\.new)?\.exe|plutonium-(launcher|bootstrapper)-win32\.exe' >/dev/null 2>&1; then
      quiet=0
    else
      quiet=$((quiet + 1))
      [ "$quiet" -ge 30 ] && break
    fi
    sleep 1
  done
  if [ -n "$token" ]; then
    step "Signed in to Plutonium; closing it"
    sleep 1   # let the launcher flush config.json
  fi
  "$WINESERVER" -k 2>/dev/null
  "$WINESERVER" -w 2>/dev/null
  wait "$installer" 2>/dev/null || true
  cleanup_plutonium_download
  [ -f "$plutonium/bin/plutonium-launcher-win32.exe" ] ||
    die "Plutonium did not finish installing (see logs/plutonium-install.log)"
  plutonium_ready ||
    die "Plutonium is installed, but you did not sign in. Run Install again and sign in in Plutonium's window; Siliconium closes it when you are in."
  step "Plutonium installed and signed in"
}

case "${1:-}" in
init)
  # a prefix without Plutonium (Black Ops III for Windows through boiii)
  init_prefix
  step "Prefix ready"
  ;;
init-iw6)
  init_prefix iw6-wineboot.log
  step "Ghosts prefix ready"
  ;;
setup)
  game=${2:-}; folder=${3:-}; installer=${4:-$folder}
  case "$game" in
    t4|t5|t6|iw5) ;;
    *) die "unknown Plutonium game" ;;
  esac
  [ -n "$folder" ] && [ -d "$folder/zone" ] || die "choose the game folder containing zone/"
  if [ "$game" = iw5 ]; then
    [ -d "$folder/main" ] && [ -f "$folder/mss32.dll" ] || die "choose the 32-bit Modern Warfare 3 folder"
  fi
  if ! plutonium_ready; then
    install_plutonium "$installer"
  elif ! pgrep -if 'plutonium-(launcher|bootstrapper)-win32\.exe' >/dev/null 2>&1; then
    configure_prefix_controllers
  fi
  /usr/bin/python3 -I "$kit/tools/plutonium-config.py" link "$cfg" "$game" "$(sil_winpath "$folder")" ||
    die "Could not save the game folder in Plutonium. Close Plutonium and try Install again."
  step "Game folder linked to Plutonium"
  ;;
create)
  game=${2:-}
  [ -d "$game/zone" ] || die "pick the game folder (the one with zone/)"
  install_plutonium "$game"
  ;;
import)
  src=${2:-}
  [ -f "$src/system.reg" ] && [ -d "$src/drive_c" ] || die "not a Wine prefix: $src"
  [ -e "$WINEPREFIX" ] && die "a prefix already exists in $WINEPREFIX"
  step "Copying the prefix (Plutonium login and game settings included)"
  cp -cR "$src" "$WINEPREFIX" 2>/dev/null || cp -R "$src" "$WINEPREFIX"
  step "Updating it for this engine"
  "$wine" wineboot -u > "$home/logs/wineboot.log" 2>&1
  "$WINESERVER" -w 2>/dev/null
  configure_prefix_controllers
  step "Prefix ready"
  ;;
plutonium)
  install_plutonium "${2:-}"
  ;;
update-plutonium)
  plutonium_binaries_installed || die "Plutonium is not installed yet"
  if pgrep -if 'plutonium-(launcher|bootstrapper)-win32\.exe' >/dev/null 2>&1; then
    die "Close Plutonium and any running Plutonium game before updating."
  fi
  step "Checking Plutonium for updates"
  /usr/bin/python3 -I "$kit/tools/plutonium-update.py" update "$plutonium" || exit $?
  ;;
sign-in)
  signin_plutonium
  ;;
*)
  die "usage: setup-prefix.sh init | init-iw6 | setup <game> <folder> [installer folder] | import <prefix> | plutonium | update-plutonium | sign-in"
  ;;
esac
