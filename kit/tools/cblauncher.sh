#!/usr/bin/env bash
# Siliconium: CB Servers Launcher (cb-launcher.exe) integration for IW7-Mod.
#
# Runs cb-launcher.exe independently in Steam's Wine prefix ($home/prefix-steam)
# so it shares the exact Wine server (named pipe \\.\pipe\cbservers-launcher)
# and %LOCALAPPDATA%\cbservers (user accounts, Discord/CB friends, identity
# keys, settings) with iw7-mod.exe.
#
# Can be sourced by launch.sh or invoked directly:
#   cblauncher.sh status   Print installed/running/local_sha1 key=value lines
#   cblauncher.sh check    Check official cb-launcher.json for updates
#   cblauncher.sh update   Download/verify/atomically install latest cb-launcher.exe
#   cblauncher.sh open     Ensure installed, sync IW7 path, focus or launch detached
#   cblauncher.sh stop     Cleanly stop cb-launcher.exe without touching iw7-mod.exe

cbl_init_env() {
  if [ -z "${home:-}" ]; then
    home="${SILICONIUM_HOME:-$HOME/Library/Application Support/Siliconium}"
  fi
  if [ -z "${kit:-}" ]; then
    kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  fi
  if [ -z "${engine:-}" ]; then
    engine="$home/engine"
  fi
  cbl_prefix="$home/prefix-steam"
  cbl_store="$home/mods/cb-launcher"
  cbl_exe="$cbl_store/cb-launcher.exe"
  cbl_appdata="$cbl_prefix/drive_c/users/crossover/AppData/Local/cbservers"
  cbl_props="$cbl_appdata/user/properties.json"
  cbl_log="$home/logs/cb-launcher.log"
  cbl_manifest_urls="https://raw.githubusercontent.com/CBServers/updater/main/updater/cb-launcher.json https://cdn-na.cbservers.dev/updater/cb-launcher.json"
  cbl_exe_urls="https://github.com/CBServers/updater/raw/main/updater/cb-launcher/cb-launcher.exe https://cdn-na.cbservers.dev/updater/cb-launcher/cb-launcher.exe"
  cbl_error=
}

cbl_init_env

# True if cb-launcher.exe is currently running under Wine.
sil_cbl_is_running() {
  pgrep -if 'cb-launcher\.exe' >/dev/null 2>&1
}

# Local SHA-1 (uppercase, matching cb-launcher.json) of installed cb-launcher.exe.
sil_cbl_local_sha1() {
  [ -f "$cbl_exe" ] || return 1
  shasum -a 1 "$cbl_exe" 2>/dev/null | awk '{print toupper($1)}'
}

# Fetch cb-launcher.json from official mirrors and print "<size> <SHA1>" for cb-launcher.exe.
sil_cbl_remote_meta() {
  local url tmp out
  tmp=$(mktemp "${TMPDIR:-/tmp}/siliconium-cbl-manifest.XXXXXX") || return 1
  for url in $cbl_manifest_urls; do
    if curl -fsSL --proto '=https' --retry 1 --connect-timeout 10 --max-time 20 -o "$tmp" "$url" 2>/dev/null; then
      out=$(/usr/bin/python3 -I - "$tmp" <<'PY' 2>/dev/null
import json, sys
try:
    data = json.load(open(sys.argv[1], "r", encoding="utf-8-sig"))
    if isinstance(data, list):
        for item in data:
            if isinstance(item, list) and len(item) >= 3 and item[0] == "cb-launcher.exe":
                size = int(item[1])
                sha1 = str(item[2]).strip().upper()
                if size > 100000 and len(sha1) == 40:
                    print(f"{size} {sha1}")
                    sys.exit(0)
except Exception:
    pass
sys.exit(1)
PY
      )
      if [ -n "$out" ]; then
        rm -f "$tmp"
        printf '%s\n' "$out"
        return 0
      fi
    fi
  done
  rm -f "$tmp"
  return 1
}

# Verify a candidate PE executable (exists, MZ header, optional expected size + SHA-1).
sil_cbl_verify_file() {   # <path> [expected_size] [expected_sha1]
  local f=$1 exp_size=${2:-} exp_sha=${3:-} got_size got_sha magic
  [ -f "$f" ] && [ -s "$f" ] || return 1
  magic=$(LC_ALL=C head -c 2 "$f" 2>/dev/null)
  [ "$magic" = "MZ" ] || return 1
  got_size=$(stat -f %z "$f" 2>/dev/null || echo 0)
  [ "${got_size:-0}" -gt 100000 ] || return 1
  if [ -n "$exp_size" ] && [ "$got_size" != "$exp_size" ]; then
    return 1
  fi
  if [ -n "$exp_sha" ]; then
    got_sha=$(shasum -a 1 "$f" 2>/dev/null | awk '{print toupper($1)}')
    [ "$got_sha" = "$exp_sha" ] || return 1
  fi
  return 0
}

# Download and atomically install/update cb-launcher.exe.
# Never replaces a working installation with an incomplete or unverified file.
# Preserves all user accounts, friends, identity keys, and settings in AppData.
sil_cbl_fetch() {   # [force_update:0|1]
  local force=${1:-0} meta exp_size="" exp_sha="" local_sha="" tmp url
  cbl_error=
  mkdir -p "$cbl_store" || { cbl_error="Could not create $cbl_store."; return 1; }

  meta=$(sil_cbl_remote_meta || true)
  if [ -n "$meta" ]; then
    exp_size=${meta%% *}
    exp_sha=${meta#* }
  fi

  if [ -f "$cbl_exe" ]; then
    local_sha=$(sil_cbl_local_sha1 || true)
    if [ "$force" != 1 ]; then
      # Already installed and either matches remote or offline: keep working copy.
      if [ -z "$exp_sha" ] || [ "$local_sha" = "$exp_sha" ]; then
        return 0
      fi
    else
      # Explicit update check: if offline, never replace working installation.
      if [ -z "$exp_sha" ]; then
        cbl_error="Could not reach CB Servers update servers to check for updates. Your existing CB Launcher installation was kept untouched."
        return 1
      fi
      if [ "$local_sha" = "$exp_sha" ]; then
        printf '==> %s\n' "CB Launcher is already up to date."
        return 0
      fi
    fi
  fi

  # If updating while cb-launcher.exe is running, stop only cb-launcher.exe first
  # (never touch iw7-mod.exe) so the executable is not locked.
  if [ -f "$cbl_exe" ] && sil_cbl_is_running; then
    sil_cbl_stop || true
  fi

  printf '==> %s\n' "Downloading CB Launcher..."
  tmp="$cbl_exe.download.$$"
  rm -f "$tmp"
  for url in $cbl_exe_urls; do
    if curl -fsSL --proto '=https' --retry 2 --connect-timeout 15 --max-time 180 -o "$tmp" "$url" 2>/dev/null; then
      if sil_cbl_verify_file "$tmp" "$exp_size" "$exp_sha"; then
        chmod 755 "$tmp" 2>/dev/null || true
        if mv -f "$tmp" "$cbl_exe"; then
          rm -f "$cbl_exe.old" 2>/dev/null || true
          printf '==> %s\n' "CB Launcher installed and verified."
          return 0
        fi
      fi
      rm -f "$tmp"
    fi
  done

  rm -f "$tmp"
  if [ -f "$cbl_exe" ]; then
    cbl_error="Could not download or verify the CB Launcher update. Your existing installation was kept untouched."
  else
    cbl_error="Could not download CB Launcher from CB Servers: check your internet connection and try again."
  fi
  return 1
}

# Sync IW7-Mod's active directory into CB Launcher's user/properties.json so
# CB Launcher's IPC server (try_adopt_running_game) automatically adopts
# iw7-mod.exe when launched from Siliconium — enabling live friends, presence,
# and invites without modifying any other user settings or credentials.
sil_cbl_sync_iw7_path() {   # [iw7mod_dir]
  local src=${1:-${IW7MOD_DIR:-}} target win_path
  [ -n "$src" ] && [ -d "$src" ] && [ -f "$src/iw7_ship.exe" ] || return 0

  # Resolve the exact directory iw7-mod.exe runs from (APFS clone for Steam,
  # in-place for standalone folders).
  case "$src/" in
    */steamapps/common/*)
      if [ -f "$kit/tools/steam-copy.sh" ]; then
        . "$kit/tools/steam-copy.sh"
        target=$(sil_copy_target_dir iw7mod "$src")
      else
        target="$home/iw7mod/$(basename "$src")"
      fi
      ;;
    *)
      target=$src
      ;;
  esac
  [ -n "$target" ] || return 0
  mkdir -p "$target" "$(dirname "$cbl_props")" 2>/dev/null || return 0

  # Convert macOS POSIX path to Wine Z:\ Windows path.
  win_path=$(/usr/bin/python3 -I - "$target" <<'PY' 2>/dev/null
import os, sys
p = os.path.abspath(sys.argv[1])
print("Z:" + p.replace("/", "\\"))
PY
  )
  [ -n "$win_path" ] || return 0

  # Atomically update ONLY iw-install and iw-is-installed in properties.json,
  # preserving all accounts, Discord/CB tokens, friends, and other games.
  /usr/bin/python3 -I - "$cbl_props" "$win_path" <<'PY' 2>/dev/null || true
import json, os, sys
props_path, win_path = sys.argv[1], sys.argv[2]
data = {}
if os.path.isfile(props_path):
    try:
        with open(props_path, "r", encoding="utf-8-sig") as f:
            loaded = json.load(f)
        if isinstance(loaded, dict):
            data = loaded
    except Exception:
        # Never overwrite a corrupted/unreadable user properties file blindly.
        sys.exit(0)
if data.get("iw-install") == win_path and data.get("iw-is-installed") == "true":
    sys.exit(0)
data["iw-install"] = win_path
data["iw-is-installed"] = "true"
tmp = props_path + ".sil.tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=4, ensure_ascii=True)
os.replace(tmp, props_path)
PY
}

# Bring an already-running CB Launcher window to the foreground on macOS.
sil_cbl_focus() {
  local pid
  pid=$(pgrep -if 'cb-launcher\.exe' | head -n 1 || true)
  [ -n "$pid" ] || return 1
  /usr/bin/osascript -e '
    tell application "System Events"
      set procs to every process whose name is "cb-launcher.exe" or name is "wine"
      repeat with p in procs
        try
          if (count of windows of p) > 0 then
            set frontmost of p to true
            return
          end if
        end try
      end repeat
    end tell
  ' >/dev/null 2>&1 || true
  return 0
}

# Cleanly terminate cb-launcher.exe (and its CEF subprocesses) without affecting
# iw7-mod.exe or shutting down the shared wineserver.
sil_cbl_stop() {
  sil_cbl_is_running || return 0
  pkill -TERM -if 'cb-launcher\.exe' 2>/dev/null || true
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    sil_cbl_is_running || return 0
    sleep 0.3
  done
  pkill -KILL -if 'cb-launcher\.exe' 2>/dev/null || true
  sleep 0.2
  return 0
}

# Launch CB Launcher detached in prefix-steam so it shares the Wine server and
# %LOCALAPPDATA%\cbservers with iw7-mod.exe, while running independently.
sil_cbl_open() {   # [iw7mod_dir]
  local iw7_dir=${1:-${IW7MOD_DIR:-}}
  cbl_error=

  if [ ! -x "$engine/lib/wine/x86_64-unix/wine" ]; then
    cbl_error="Siliconium's engine is not installed yet. Run Install first."
    return 1
  fi

  # Single-instance: if already running, bring the existing window forward.
  if sil_cbl_is_running; then
    sil_cbl_sync_iw7_path "$iw7_dir"
    printf '==> %s\n' "CB Launcher is already running — bringing window to front."
    sil_cbl_focus
    return 0
  fi

  # Ensure cb-launcher.exe is installed (download + verify if missing).
  if [ ! -f "$cbl_exe" ]; then
    sil_cbl_fetch 0 || return 1
  fi

  # Ensure prefix-steam exists (create silently if never initialized).
  mkdir -p "$home/campaign" "$home/logs" "$cbl_appdata"
  ln -sfn "$engine/bin/wineserver" "$home/campaign/wineserver"
  local wine_bin="$engine/lib/wine/x86_64-unix/wine"
  export WINEPREFIX="$cbl_prefix"
  export CX_ROOT="$engine"
  export WINESERVER="$home/campaign/wineserver"
  export WINEDLLPATH="$engine/lib/wine/x86_64-windows:$engine/lib/wine/x86_64-unix"
  export WINEMSYNC=1
  export WINEDEBUG="${WINEDEBUG:--all}"
  export WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe="

  if [ ! -f "$WINEPREFIX/system.reg" ]; then
    printf '==> %s\n' "Preparing Wine environment for CB Launcher..."
    mkdir -p "$WINEPREFIX"
    env -u WINELOADER "$wine_bin" wineboot -u >> "$cbl_log" 2>&1 || true
    "$WINESERVER" -w 2>/dev/null || true
  fi

  # Keep IW7-Mod's active directory synced so CB Launcher adopts iw7-mod.exe.
  sil_cbl_sync_iw7_path "$iw7_dir"

  # Cap log size if needed.
  if [ -f "$cbl_log" ] && [ "$(stat -f %z "$cbl_log" 2>/dev/null || echo 0)" -gt 2097152 ]; then
    tail -c 1048576 "$cbl_log" > "$cbl_log.tmp" && mv -f "$cbl_log.tmp" "$cbl_log" || rm -f "$cbl_log.tmp"
  fi

  local first_run=0
  [ -f "$cbl_appdata/data/cef/release/libcef.dll" ] || first_run=1

  printf '%s\n' "--- $(date) CB Launcher ($cbl_exe)" >> "$cbl_log"
  if [ "$first_run" = 1 ]; then
    printf '==> %s\n' "Starting CB Launcher (first run downloads UI & Chromium components, ~250 MB)..."
  else
    printf '==> %s\n' "Starting CB Launcher..."
  fi

  # Launch fully detached so closing Siliconium's task or starting/stopping the
  # game never interrupts CB Launcher, and vice versa.
  (
    cd "$cbl_store" || exit 1
    nohup env -u WINELOADER -u SIL_BO2_TRANSPARENT_CURSOR \
      "$wine_bin" "./cb-launcher.exe" >> "$cbl_log" 2>&1 </dev/null &
  )

  # Wait briefly for process startup; on first run wait until CEF is downloaded
  # (or cb-launcher exits) so the user sees progress.
  local wait_ticks=20
  [ "$first_run" = 1 ] && wait_ticks=240
  local w=0 last_mb=0 cur_kb cur_mb
  while [ "$w" -lt "$wait_ticks" ]; do
    sleep 0.5
    w=$((w + 1))
    if [ "$first_run" = 1 ]; then
      if [ -f "$cbl_appdata/data/cef/release/libcef.dll" ] && sil_cbl_is_running; then
        # Give CEF a moment to create its window after updater finishes
        sleep 2
        sil_cbl_focus
        return 0
      fi
      if [ $((w % 4)) = 0 ] && [ -d "$cbl_appdata/data" ]; then
        cur_kb=$(du -sk "$cbl_appdata/data" 2>/dev/null | awk '{print $1}')
        cur_mb=$(( ${cur_kb:-0} / 1024 ))
        if [ "$cur_mb" -gt "$last_mb" ]; then
          printf '==> %s\n' "Downloading CB Launcher components: ${cur_mb} / ~250 MB..."
          last_mb=$cur_mb
        fi
      fi
      if [ "$w" -gt 12 ] && ! sil_cbl_is_running; then
        cbl_error="CB Launcher exited during initial setup (see logs/cb-launcher.log)."
        return 1
      fi
    else
      if sil_cbl_is_running && [ "$w" -ge 4 ]; then
        sil_cbl_focus
        return 0
      fi
    fi
  done

  if sil_cbl_is_running; then
    sil_cbl_focus
    return 0
  fi
  cbl_error="CB Launcher did not start (see logs/cb-launcher.log)."
  return 1
}

# Report status (fast, local only, no network).
sil_cbl_status() {
  local installed=0 running=0 sha=""
  [ -f "$cbl_exe" ] && { installed=1; sha=$(sil_cbl_local_sha1 || true); }
  sil_cbl_is_running && running=1
  printf 'installed=%s\nrunning=%s\nlocal_sha1=%s\n' "$installed" "$running" "$sha"
}

# Check for updates against official cb-launcher.json (read-only).
sil_cbl_check() {
  local installed=0 running=0 local_sha="" meta remote_size="" remote_sha="" state=""
  [ -f "$cbl_exe" ] && { installed=1; local_sha=$(sil_cbl_local_sha1 || true); }
  sil_cbl_is_running && running=1
  meta=$(sil_cbl_remote_meta || true)
  if [ -z "$meta" ]; then
    state="offline"
  else
    remote_size=${meta%% *}
    remote_sha=${meta#* }
    if [ "$installed" = 0 ]; then
      state="not-installed"
    elif [ "$local_sha" = "$remote_sha" ]; then
      state="up-to-date"
    else
      state="update-available"
    fi
  fi
  printf 'state=%s\ninstalled=%s\nrunning=%s\nlocal_sha1=%s\nremote_sha1=%s\nremote_size=%s\n' \
    "$state" "$installed" "$running" "$local_sha" "$remote_sha" "$remote_size"
}

# Direct CLI entrypoint when executed (not sourced).
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  # Load settings.conf for IW7MOD_DIR if not already in env.
  if [ -f "$home/settings.conf" ]; then
    while IFS='=' read -r _k _v; do
      case "$_k" in ''|\#*) continue ;; esac
      _k=${_k//[[:space:]]/}
      case "$_k" in *_DIR) ;; *) _v=${_v%%#*}; _v=${_v%"${_v##*[![:space:]]}"} ;; esac
      case "$_k" in IW7MOD_DIR) [ -z "${IW7MOD_DIR+x}" ] && export IW7MOD_DIR="$_v" ;; esac
    done < "$home/settings.conf"
  fi
  case "${1:-}" in
    status) sil_cbl_status ;;
    check)  sil_cbl_check ;;
    update) sil_cbl_fetch 1 || { printf 'ERROR: %s\n' "$cbl_error" >&2; exit 1; } ;;
    open)   sil_cbl_open "${2:-${IW7MOD_DIR:-}}" || { printf 'ERROR: %s\n' "$cbl_error" >&2; exit 1; } ;;
    stop)   sil_cbl_stop ;;
    sync)   sil_cbl_sync_iw7_path "${2:-${IW7MOD_DIR:-}}" ;;
    *)      printf 'usage: cblauncher.sh status|check|update|open|stop|sync\n' >&2; exit 1 ;;
  esac
fi
