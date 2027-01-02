#!/usr/bin/env bash
# Siliconium: CB Servers Launcher (cb-launcher.exe) integration for IW7-Mod,
# IW6X (Ghosts), and S1X Client (Advanced Warfare).
#
# Runs cb-launcher.exe independently in Steam's Wine prefix ($home/prefix-steam)
# so it shares the exact Wine server (named pipe \\.\pipe\cbservers-launcher)
# and %LOCALAPPDATA%\cbservers (user accounts, Discord/CB friends, identity
# keys, settings) with iw7-mod.exe, iw6x.exe, and s1x.exe.
#
# Can be sourced by launch.sh or invoked directly:
#   cblauncher.sh status             Print installed/running/local_sha1 key=value lines
#   cblauncher.sh check              Check official cb-launcher.json for updates
#   cblauncher.sh update             Download/verify/atomically install latest cb-launcher.exe
#   cblauncher.sh open [dir] [game]  Ensure installed, sync game paths, focus or launch detached
#   cblauncher.sh stop               Cleanly stop cb-launcher.exe without touching game processes
#   cblauncher.sh sync [dir] [game]  Sync game path(s) into properties.json

cbl_init_env() {
  if [ -z "${home:-}" ]; then
    home="${SIL_HOME:-${SILICONIUM_HOME:-$HOME/Library/Application Support/Siliconium}}"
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

# Resolve CB Launcher metadata for a game key or client ID.
sil_cbl_game_meta() {   # <iw|iw7mod|ghosts|iw6x|aw|s1x>
  cbl_gkey= cbl_gclient= cbl_gvar= cbl_gtitle= cbl_glabel= cbl_gdesk= cbl_glink=
  case "${1:-}" in
    iw|iw7mod)
      cbl_gkey=iw cbl_gclient=iw7mod cbl_gvar=IW7MOD_DIR
      cbl_gtitle="Infinite Warfare" cbl_glabel="IW7-Mod"
      cbl_gdesk="Infinite Warfare" cbl_glink=".sil-iw7" ;;
    ghosts|iw6x)
      cbl_gkey=ghosts cbl_gclient=iw6x cbl_gvar=IW6X_DIR
      cbl_gtitle="Ghosts" cbl_glabel="IW6X"
      cbl_gdesk="Ghosts" cbl_glink=".sil-iw6x" ;;
    aw|s1x)
      cbl_gkey=aw cbl_gclient=s1x cbl_gvar=S1X_DIR
      cbl_gtitle="Advanced Warfare" cbl_glabel="S1X Client"
      cbl_gdesk="Advanced Warfare" cbl_glink=".sil-s1x" ;;
    *) return 1 ;;
  esac
}

# True if a path (or its physical target) is inside a Steam Library folder.
sil_cbl_is_steam_path() {
  local raw=${1:-} p canon low
  [ -n "$raw" ] || return 1
  canon=$raw
  if [ -d "$raw" ]; then
    canon=$(cd -P -- "$raw" 2>/dev/null && pwd -P) || canon=$raw
  fi
  for p in "$raw" "$canon"; do
    low=$(printf '%s/' "$p" | tr '[:upper:]' '[:lower:]')
    case "$low" in */steamapps/common/*) return 0 ;; esac
  done
  return 1
}

# Sync connected external Mac drives into CB Launcher's Wine prefix before
# picker folders are refreshed so every mounted disk appears immediately.
sil_cbl_sync_external_drives() {   # [wine_bin]
  if [ -f "$kit/tools/external-drives.sh" ]; then
    declare -F sil_ext_sync_prefix >/dev/null 2>&1 || . "$kit/tools/external-drives.sh"
    sil_ext_home="$home"
    sil_ext_sync_prefix "$cbl_prefix" "${1:-}" || true
  fi
}

# Sync only the two properties for <game_key>. A standalone Open must not
# create an empty Steam copy or point the launcher at a Steam installation.
# Ghosts (IW6X) and Advanced Warfare (S1X Client) never use Steam Library
# folders and reject steamapps/common/ paths explicitly.
sil_cbl_sync_game_path() {   # <game_key> [dir] [required]
  local raw_key=${1:-} target=${2:-} required=${3:-0} win_path missing="" valid=0
  local desk="$cbl_prefix/drive_c/users/crossover/Desktop"
  sil_cbl_game_meta "$raw_key" || { cbl_error="Unknown CB Launcher game: ${raw_key:-<empty>}"; return 1; }
  if [ -z "$target" ]; then
    target=${!cbl_gvar:-}
  fi
  if [ "$target" != "/" ]; then target=${target%/}; fi
  declare -F sil_picker_folders >/dev/null 2>&1 || . "$kit/tools/wine-folders.sh"
  sil_picker_folders "$cbl_prefix"
  if [ "$cbl_gkey" = iw ]; then
    # Never rewrite a path that is already a prepared Siliconium IW7-Mod copy
    # (guards against double-mapping if an ancestor contains steamapps/common).
    case "$target/" in
      "$home/iw7mod/"*|*/.siliconium/iw7mod/*) ;;
      */[Ss][Tt][Ee][Aa][Mm][Aa][Pp][Pp][Ss]/[Cc][Oo][Mm][Mm][Oo][Nn]/*)
        target=$( . "$kit/tools/steam-copy.sh"; sil_copy_target_dir iw7mod "$target" ) || return 1 ;;
    esac
    if [ -n "$target" ] && [ -f "$target/iw7_ship.exe" ] && [ -f "$target/common.ff" ] && [ -d "$target/main" ]; then
      valid=1
    elif [ -n "$target" ] && [ -d "$target" ]; then
      [ -f "$target/iw7_ship.exe" ] || missing="${missing:+$missing, }iw7_ship.exe"
      [ -f "$target/common.ff" ]    || missing="${missing:+$missing, }common.ff"
      [ -d "$target/main" ]         || missing="${missing:+$missing, }main/"
    fi
  else
    if [ -n "$target" ] && sil_cbl_is_steam_path "$target"; then
      [ "$required" != 1 ] && return 0
      if mkdir -p "$home/logs" 2>/dev/null; then
        printf '%s\n' "--- $(date) CB Launcher sync failed: game=$cbl_gkey target=$target rejected=steamapps" >> "$cbl_log"
      fi
      cbl_error="$cbl_glabel requires its own $cbl_gtitle game files (for example downloaded via CB Launcher), not a Steam Library folder. Choose a standalone $cbl_gtitle folder instead."
      return 1
    fi
    if [ "$cbl_gkey" = ghosts ]; then
      if [ -n "$target" ] && { [ -f "$target/iw6mp64_ship.exe" ] || [ -f "$target/iw6sp64_ship.exe" ]; }; then
        valid=1
      elif [ -n "$target" ] && [ -d "$target" ]; then
        missing="iw6mp64_ship.exe or iw6sp64_ship.exe"
      fi
    elif [ "$cbl_gkey" = aw ]; then
      if [ -n "$target" ] && { [ -f "$target/s1_mp64_ship.exe" ] || [ -f "$target/s1_sp64_ship.exe" ]; }; then
        valid=1
      elif [ -n "$target" ] && [ -d "$target" ]; then
        missing="s1_mp64_ship.exe or s1_sp64_ship.exe"
      fi
    fi
  fi
  if [ "$valid" != 1 ]; then
    [ "$required" != 1 ] && return 0
    if mkdir -p "$home/logs" 2>/dev/null; then
      printf '%s\n' "--- $(date) CB Launcher sync failed: game=$cbl_gkey target=${target:-<empty>} exists=$([ -d "${target:-/nonexistent}" ] && echo 1 || echo 0) missing=${missing:-folder}" >> "$cbl_log"
    fi
    if [ -n "$missing" ]; then
      cbl_error="The $cbl_gtitle game folder is incomplete (missing $missing). Choose the folder again."
    else
      cbl_error="The $cbl_gtitle game folder is unavailable. Choose the folder again."
    fi
    return 1
  fi
  win_path=$( . "$kit/tools/winpath.sh"; WINEPREFIX="$cbl_prefix" sil_winpath "$target" ) || win_path=
  if [ -z "$win_path" ] || ! mkdir -p "$(dirname "$cbl_props")"; then
    cbl_error="Could not prepare the $cbl_gtitle folder for CB Launcher."
    return 1
  fi
  /usr/bin/python3 -I - "$cbl_props" "$win_path" "$cbl_gkey" <<'PY' || {
import json, os, sys, tempfile
from pathlib import Path
props, win, gkey = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
install_key = f"{gkey}-install"
installed_key = f"{gkey}-is-installed"
def read():
    if props.is_symlink():
        sys.exit("CB Launcher settings are a symbolic link.")
    return props.read_bytes() if props.exists() else None
raw = read()
data = json.loads(raw.decode('utf-8-sig')) if raw is not None else {}
if not isinstance(data, dict):
    sys.exit("Unexpected CB Launcher settings format.")
if data.get(install_key) == win and data.get(installed_key) == "true":
    sys.exit(0)
data.update({install_key: win, installed_key: "true"})
fd, tmp = tempfile.mkstemp(dir=props.parent, prefix=f".sil-{gkey}-")
try:
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=4, ensure_ascii=True)
    if raw != read():
        sys.exit("CB Launcher settings changed during setup.")
    os.replace(tmp, props)
finally:
    if os.path.exists(tmp):
        os.unlink(tmp)
PY
    cbl_error="Could not safely update CB Launcher settings. Close CB Launcher and try again."
    return 1
  }
  # Keep a stable shortcut even when the player chooses a different folder.
  local link="$cbl_prefix/drive_c/users/crossover/$cbl_glink"
  if [ -d "$desk" ] && [ ! -L "$desk" ] && { [ ! -e "$link" ] || [ -L "$link" ]; }; then
    ln -sfn "$target" "$link" && sil_picker_link "$desk/$cbl_gdesk" "$link" ""
  fi
  return 0
}

# Backward-compatible IW7-Mod path sync wrapper.
sil_cbl_sync_iw7_path() {   # [iw7mod_dir] [required]
  sil_cbl_sync_game_path iw "${1:-${IW7MOD_DIR:-}}" "${2:-0}"
}

# Sync any configured valid IW7MOD_DIR, IW6X_DIR, and S1X_DIR into
# properties.json without erasing existing CB Launcher keys when unset.
sil_cbl_sync_all_paths() {   # [preferred_game_key] [preferred_dir]
  local pref_key="" pref_dir=${2:-} g d synced_any=0
  if [ -n "${1:-}" ] && sil_cbl_game_meta "$1"; then
    pref_key=$cbl_gkey
  fi
  sil_cbl_sync_external_drives "${wine_bin:-}"
  for g in iw ghosts aw; do
    sil_cbl_game_meta "$g" || continue
    d=${!cbl_gvar:-}
    if [ "$g" = "$pref_key" ] && [ -n "$pref_dir" ]; then
      d=$pref_dir
    fi
    if [ -n "$d" ]; then
      sil_cbl_sync_game_path "$g" "$d" 0 || return 1
      synced_any=1
    fi
  done
  if [ "$synced_any" = 0 ]; then
    declare -F sil_picker_folders >/dev/null 2>&1 || . "$kit/tools/wine-folders.sh"
    sil_picker_folders "$cbl_prefix"
  fi
  return 0
}

# Clear any stale transparent-cursor key left in prefix-steam by an earlier
# game so CB Launcher's Chromium UI always shows the macOS cursor.
sil_cbl_clear_cursor_reg() {   # <wine_bin>
  local wine_bin=$1
  grep -q '^"__CX_UNIX_SIL_BO2_TRANSPARENT_CURSOR"=' "$cbl_prefix/user.reg" 2>/dev/null || return 0
  env -u WINELOADER WINEPREFIX="$cbl_prefix" "$wine_bin" reg delete 'HKCU\Environment' /v __CX_UNIX_SIL_BO2_TRANSPARENT_CURSOR /f >/dev/null 2>&1 || true
}

# Return 0 if CB Launcher should enable 64-bit Rosetta hardware execution
# breakpoint emulation (ntdll.so SIL_HWBP64=1) for <game_key|open>.
# hwbp64.c is a zero-overhead no-op unless a process arms DR0-DR3, so enabling
# it on standalone open ensures a resident cb-launcher.exe propagates
# SIL_HWBP64=1 to iw6x.exe and s1x.exe child processes.
sil_cbl_want_hwbp64() {   # <ghosts|aw|iw|open>
  [ "${SIL_HWBP64:-1}" != 0 ] || return 1
  case "${1:-}" in
    ghosts|iw6x) [ "${IW6X_HWBP64:-${IW6_HWBP64:-1}}" != 0 ] ;;
    aw|s1x)      [ "${S1X_HWBP64:-${AW_HWBP64:-1}}" != 0 ] ;;
    open)        return 0 ;;
    *)           return 1 ;;
  esac
}

# Keep HKCU\Environment __CX_UNIX_SIL_HWBP64 aligned when launching CB Launcher
# directly (outside launch.sh's Play reg_flush) so child clients inherit it.
sil_cbl_sync_hwbp64_reg() {   # <wine_bin> <0|1>
  local wine_bin=$1 want=${2:-1}
  [ -f "$cbl_prefix/user.reg" ] || return 0
  if [ "$want" = 1 ]; then
    grep -q '^"__CX_UNIX_SIL_HWBP64"="1"' "$cbl_prefix/user.reg" 2>/dev/null && return 0
    env -u WINELOADER WINEPREFIX="$cbl_prefix" "$wine_bin" reg add 'HKCU\Environment' /v __CX_UNIX_SIL_HWBP64 /d 1 /f >/dev/null 2>&1 || true
  else
    grep -qE '^"(__CX_UNIX_)?SIL_HWBP64"=' "$cbl_prefix/user.reg" 2>/dev/null || return 0
    env -u WINELOADER WINEPREFIX="$cbl_prefix" "$wine_bin" reg delete 'HKCU\Environment' /v __CX_UNIX_SIL_HWBP64 /f >/dev/null 2>&1 || true
    env -u WINELOADER WINEPREFIX="$cbl_prefix" "$wine_bin" reg delete 'HKCU\Environment' /v SIL_HWBP64 /f >/dev/null 2>&1 || true
  fi
}

# Return 0 iff a live cb-launcher.exe belonging to this exact WINEPREFIX
# disagrees with <want:0|1> for SIL_HWBP64 (so its spawned game child would
# inherit the wrong setting) and no CB game process is active right now.
sil_cbl_running_hwbp64_mismatch() {   # <want:0|1>
  local want=${1:-0} found=0 has_on=0 p env_line
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    env_line=$(ps eww -p "$p" -o command= 2>/dev/null || true)
    case " $env_line " in
      *" WINEPREFIX=$cbl_prefix "*)
        found=1
        case " $env_line " in
          *" SIL_HWBP64=1 "*) has_on=1 ;;
        esac
        ;;
    esac
  done < <(pgrep -if 'cb-launcher\.exe' 2>/dev/null || true)
  [ "$found" = 1 ] || return 1
  [ "$has_on" != "$want" ] || return 1
  if pgrep -if 'iw7-mod\.exe|iw6x\.exe|s1x\.exe' >/dev/null 2>&1; then
    return 1
  fi
  return 0
}

# Resolve classic QoS DYLD_INSERT_LIBRARIES for CB Launcher (both cold start
# and existing-client routes). Passed as an explicit `env` argument AFTER
# SIP-protected /usr/bin/nohup and /usr/bin/env so macOS dyld does not strip it.
sil_cbl_qos_dyld() {
  if [ "${SIL_CLASSIC_QOS_DYLD+x}" = x ]; then
    printf '%s' "$SIL_CLASSIC_QOS_DYLD"
    return 0
  fi
  if declare -F sil_classic_qos_dyld >/dev/null 2>&1; then
    sil_classic_qos_dyld
    return 0
  fi
  local cur="${DYLD_INSERT_LIBRARIES:-}" lib="${kit:-}/payload/lib64/libsil-classic-qos-x86_64.dylib"
  if [ "${SIL_CLASSIC_QOS:-1}" = 0 ] || [ -z "${kit:-}" ] || [ ! -f "$lib" ]; then
    printf '%s' "$cur"
    return 0
  fi
  case ":$cur:" in
    *":$lib:"*) printf '%s' "$cur" ;;
    "::")       printf '%s' "$lib" ;;
    *)          printf '%s:%s' "$cur" "$lib" ;;
  esac
}

# A running CB Launcher only forwards protocol URLs to the first instance.
# Use the same prefix and account for both routes.
sil_cbl_play_game() {   # <game_key> <game_dir> <wine_bin> [mode]
  local raw_key=${1:-} target=${2:-} wine_bin=${3:-} mode=${4:-} args qos_dyld="" qos_kv=()
  local want_hwbp64=0 hwbp_kv=() warm=0
  cbl_error=
  sil_cbl_game_meta "$raw_key" || { cbl_error="Unknown CB Launcher game: ${raw_key:-<empty>}"; return 1; }
  local gkey=$cbl_gkey gtitle=$cbl_gtitle
  [ -x "$wine_bin" ] || { cbl_error="Install the Siliconium engine first."; return 1; }
  if [ ! -f "$cbl_exe" ]; then sil_cbl_fetch 0 || return 1; fi
  sil_cbl_sync_external_drives "$wine_bin"
  sil_cbl_sync_game_path "$gkey" "$target" 1 || return 1
  mkdir -p "$home/logs" || { cbl_error="Could not create the CB Launcher log folder."; return 1; }
  sil_cbl_clear_cursor_reg "$wine_bin"
  if sil_cbl_want_hwbp64 "$gkey"; then
    want_hwbp64=1
    hwbp_kv=(SIL_HWBP64=1 __CX_UNIX_SIL_HWBP64=1)
  fi
  if sil_cbl_is_running; then
    if { [ "$gkey" = ghosts ] || [ "$gkey" = aw ]; } && sil_cbl_running_hwbp64_mismatch "$want_hwbp64"; then
      printf '%s\n' "--- $(date) Restarting CB Launcher to apply SIL_HWBP64=$want_hwbp64 for $gkey" >> "$cbl_log"
      sil_cbl_stop || true
    fi
  fi
  if sil_cbl_is_running; then
    warm=1
    if [ -n "$mode" ]; then
      args=("cbservers://play/$gkey/$mode")
    else
      args=("cbservers://play/$gkey")
    fi
    printf '==> %s\n' "Opening $gtitle in the running CB Launcher..."
  else
    args=(-launch "$gkey")
    [ -n "$mode" ] && args+=(-mode "$mode")
    printf '==> %s\n' "Starting $gtitle through CB Launcher. Sign in if prompted."
  fi
  qos_dyld=$(sil_cbl_qos_dyld)
  [ -n "$qos_dyld" ] && qos_kv=("DYLD_INSERT_LIBRARIES=$qos_dyld")
  (
    cd "$cbl_store" || exit 1
    nohup env -u WINELOADER -u SIL_BO2_TRANSPARENT_CURSOR -u __CX_UNIX_SIL_BO2_TRANSPARENT_CURSOR \
      -u SIL_CLASSIC_QOS_DYLD -u SIL_HWBP64 -u __CX_UNIX_SIL_HWBP64 \
      WINEPREFIX="$cbl_prefix" ${qos_kv[@]+"${qos_kv[@]}"} ${hwbp_kv[@]+"${hwbp_kv[@]}"} \
      "$wine_bin" "./cb-launcher.exe" "${args[@]}" >> "$cbl_log" 2>&1 </dev/null &
  ) || { cbl_error="Could not start CB Launcher."; return 1; }
  sil_cbl_focus_after_play "$warm"
}

# Backward-compatible IW7-Mod play wrapper.
sil_cbl_play_iw7() {   # prepared game folder, stable Wine binary
  sil_cbl_play_game iw "${1:-}" "${2:-}" ""
}

# Bring an already-running CB Launcher window to the foreground on macOS
# without requiring Accessibility or System Events permissions.
# Usage: sil_cbl_focus [--on-screen-only]
# Returns 0 if a window was raised (or focus is suppressed via SIL_CBL_NO_FOCUS=1),
# 2 if cb-launcher.exe is running with no visible window yet (--on-screen-only),
# or 1 if cb-launcher.exe is not running.
sil_cbl_focus() {
  [ "${SIL_CBL_NO_FOCUS:-0}" = 1 ] && return 0
  local on_screen_only=0 p rc=0
  local pids=()
  [ "${1:-}" = "--on-screen-only" ] && on_screen_only=1
  while IFS= read -r p; do
    [ -n "$p" ] && pids+=("$p")
  done < <(pgrep -if 'cb-launcher\.exe' 2>/dev/null || true)
  [ "${#pids[@]}" -gt 0 ] || return 1
  /usr/bin/python3 -I - "$on_screen_only" "${pids[@]}" <<'PY' >/dev/null 2>&1 || rc=$?
import ctypes, sys

on_screen_only = sys.argv[1] == "1"
pids = []
for arg in sys.argv[2:]:
    try:
        v = int(arg)
        if v > 0:
            pids.append(v)
    except ValueError:
        pass
if not pids:
    sys.exit(1)
pid_set = set(pids)

cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
ctypes.CDLL("/System/Library/Frameworks/AppKit.framework/AppKit")
appsvc = ctypes.CDLL("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices")
try:
    sky = ctypes.CDLL("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight")
except OSError:
    sky = None
objc = ctypes.CDLL("/usr/lib/libobjc.A.dylib")

cg.CGWindowListCopyWindowInfo.argtypes = [ctypes.c_uint32, ctypes.c_uint32]
cg.CGWindowListCopyWindowInfo.restype = ctypes.c_void_p
cf.CFArrayGetCount.argtypes = [ctypes.c_void_p]
cf.CFArrayGetCount.restype = ctypes.c_long
cf.CFArrayGetValueAtIndex.argtypes = [ctypes.c_void_p, ctypes.c_long]
cf.CFArrayGetValueAtIndex.restype = ctypes.c_void_p
cf.CFDictionaryGetValue.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
cf.CFDictionaryGetValue.restype = ctypes.c_void_p
cf.CFNumberGetValue.argtypes = [ctypes.c_void_p, ctypes.c_long, ctypes.c_void_p]
cf.CFNumberGetValue.restype = ctypes.c_bool
cf.CFStringCreateWithCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint32]
cf.CFStringCreateWithCString.restype = ctypes.c_void_p
cf.CFRelease.argtypes = [ctypes.c_void_p]

def cfstr(s):
    return cf.CFStringCreateWithCString(None, s.encode("utf-8"), 0x08000100)

def get_i64(d, k, default=0):
    v = cf.CFDictionaryGetValue(d, k)
    if not v:
        return default
    out = ctypes.c_int64(0)
    return out.value if cf.CFNumberGetValue(v, 4, ctypes.byref(out)) else default

def get_f64(d, k, default=0.0):
    v = cf.CFDictionaryGetValue(d, k)
    if not v:
        return default
    out = ctypes.c_double(0.0)
    return out.value if cf.CFNumberGetValue(v, 13, ctypes.byref(out)) else default

k_pid = cfstr("kCGWindowOwnerPID")
k_layer = cfstr("kCGWindowLayer")
k_num = cfstr("kCGWindowNumber")
k_bounds = cfstr("kCGWindowBounds")
k_w = cfstr("Width")
k_h = cfstr("Height")

def find_window(opts):
    arr = cg.CGWindowListCopyWindowInfo(opts, 0)
    if not arr:
        return (0, 0)
    try:
        n = cf.CFArrayGetCount(arr)
        fallback = (0, 0)
        for i in range(n):
            d = cf.CFArrayGetValueAtIndex(arr, i)
            owner = get_i64(d, k_pid)
            if owner not in pid_set:
                continue
            layer = get_i64(d, k_layer, -1)
            if layer != 0:
                continue
            wid = get_i64(d, k_num)
            if wid <= 0:
                continue
            b = cf.CFDictionaryGetValue(d, k_bounds)
            w = get_f64(b, k_w) if b else 0.0
            h = get_f64(b, k_h) if b else 0.0
            if w >= 50.0 and h >= 50.0:
                return (owner, wid)
            if fallback[0] == 0:
                fallback = (owner, wid)
        return fallback
    finally:
        cf.CFRelease(arr)

# kCGWindowListOptionOnScreenOnly (1) | kCGWindowListExcludeDesktopElements (16)
target_pid, target_wid = find_window(1 | 16)
if on_screen_only and target_wid == 0:
    sys.exit(2)
if target_pid == 0:
    target_pid, target_wid = find_window(16)
if target_pid == 0:
    target_pid = pids[0]

objc.objc_getClass.argtypes = [ctypes.c_char_p]
objc.objc_getClass.restype = ctypes.c_void_p
objc.sel_registerName.argtypes = [ctypes.c_char_p]
objc.sel_registerName.restype = ctypes.c_void_p
cls_nsra = objc.objc_getClass(b"NSRunningApplication")
if cls_nsra:
    msg_pid = ctypes.CFUNCTYPE(ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int32)(("objc_msgSend", objc))
    app = msg_pid(cls_nsra, objc.sel_registerName(b"runningApplicationWithProcessIdentifier:"), target_pid)
    if app:
        msg_bool = ctypes.CFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)(("objc_msgSend", objc))
        msg_bool(app, objc.sel_registerName(b"unhide"))
        msg_act = ctypes.CFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint64)(("objc_msgSend", objc))
        # NSApplicationActivateAllWindows (1) | NSApplicationActivateIgnoringOtherApps (2)
        msg_act(app, objc.sel_registerName(b"activateWithOptions:"), 3)

if sky is not None and hasattr(appsvc, "GetProcessForPID") and hasattr(sky, "_SLPSSetFrontProcessWithOptions"):
    appsvc.GetProcessForPID.argtypes = [ctypes.c_int32, ctypes.POINTER(ctypes.c_uint32)]
    appsvc.GetProcessForPID.restype = ctypes.c_int32
    sky._SLPSSetFrontProcessWithOptions.argtypes = [ctypes.POINTER(ctypes.c_uint32), ctypes.c_uint32, ctypes.c_uint32]
    sky._SLPSSetFrontProcessWithOptions.restype = ctypes.c_int32
    psn = (ctypes.c_uint32 * 2)(0, 0)
    if appsvc.GetProcessForPID(target_pid, psn) == 0:
        sky._SLPSSetFrontProcessWithOptions(psn, ctypes.c_uint32(target_wid), ctypes.c_uint32(0x200))

sys.exit(0)
PY
  if [ "$rc" = 0 ] || [ "$rc" = 2 ]; then
    return "$rc"
  fi
  [ "$on_screen_only" = 1 ] && return 2
  /usr/bin/osascript - "${pids[0]}" <<'OSA' >/dev/null 2>&1 || true
on run argv
  set targetPid to (item 1 of argv) as integer
  tell application "System Events"
    set procs to every process whose unix id is targetPid
    repeat with p in procs
      try
        set frontmost of p to true
        return
      end try
    end repeat
  end tell
end run
OSA
  return 0
}

# Raise CB Launcher above Siliconium after Play (warm handoff or cold start),
# stopping immediately if a CB game executable has already started so we never
# pull CB Launcher in front of the game window.
sil_cbl_focus_after_play() {   # <warm:0|1>
  [ "${SIL_CBL_NO_FOCUS:-0}" = 1 ] && return 0
  local warm=${1:-0}
  if [ "$warm" = 1 ]; then
    sil_cbl_focus || true
    (
      sleep 0.4
      pgrep -if 'iw7-mod\.exe|iw6x\.exe|s1x\.exe' >/dev/null 2>&1 && exit 0
      sil_cbl_focus >/dev/null 2>&1 || true
    ) >/dev/null 2>&1 </dev/null &
  else
    (
      local i=0 rc
      while [ "$i" -lt 60 ]; do
        sleep 0.35
        i=$((i + 1))
        pgrep -if 'iw7-mod\.exe|iw6x\.exe|s1x\.exe' >/dev/null 2>&1 && exit 0
        rc=0
        sil_cbl_focus --on-screen-only >/dev/null 2>&1 || rc=$?
        if [ "$rc" = 0 ]; then
          sleep 0.5
          pgrep -if 'iw7-mod\.exe|iw6x\.exe|s1x\.exe' >/dev/null 2>&1 && exit 0
          sil_cbl_focus --on-screen-only >/dev/null 2>&1 || true
          exit 0
        fi
        if [ "$i" -ge 10 ] && ! sil_cbl_is_running; then
          exit 0
        fi
      done
    ) >/dev/null 2>&1 </dev/null &
  fi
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
# %LOCALAPPDATA%\cbservers with iw7-mod.exe, iw6x.exe, and s1x.exe, while
# running independently. Accepts either [game_key] [dir] or [dir] [game_key].
sil_cbl_open() {   # [game_key|dir] [dir|game_key]
  local req_key="" req_dir=""
  if [ $# -ge 1 ]; then
    case "${1:-}" in
      iw|iw7mod|ghosts|iw6x|aw|s1x)
        req_key=$1; req_dir=${2:-} ;;
      *)
        req_dir=$1; req_key=${2:-iw} ;;
    esac
  fi
  cbl_error=

  if [ ! -x "$engine/lib/wine/x86_64-unix/wine" ]; then
    cbl_error="Siliconium's engine is not installed yet. Run Install first."
    return 1
  fi

  # Single-instance: if already running, bring the existing window forward.
  if sil_cbl_is_running; then
    sil_cbl_sync_all_paths "$req_key" "$req_dir" || return 1
    printf '==> %s\n' "CB Launcher is already running: bringing window to front."
    sil_cbl_focus || true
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

  # Make connected external drives, selected games, and Mac folders available before the UI opens.
  sil_cbl_sync_external_drives "$wine_bin"
  sil_cbl_sync_all_paths "$req_key" "$req_dir" || return 1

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

  sil_cbl_clear_cursor_reg "$wine_bin"
  local open_hwbp64=0 hwbp_kv=()
  if sil_cbl_want_hwbp64 open; then
    open_hwbp64=1
    hwbp_kv=(SIL_HWBP64=1 __CX_UNIX_SIL_HWBP64=1)
  fi
  sil_cbl_sync_hwbp64_reg "$wine_bin" "$open_hwbp64"
  local qos_dyld="" qos_kv=()
  qos_dyld=$(sil_cbl_qos_dyld)
  [ -n "$qos_dyld" ] && qos_kv=("DYLD_INSERT_LIBRARIES=$qos_dyld")
  # Launch fully detached so closing Siliconium's task or starting/stopping the
  # game never interrupts CB Launcher, and vice versa.
  (
    cd "$cbl_store" || exit 1
    nohup env -u WINELOADER -u SIL_BO2_TRANSPARENT_CURSOR -u __CX_UNIX_SIL_BO2_TRANSPARENT_CURSOR \
      -u SIL_CLASSIC_QOS_DYLD -u SIL_HWBP64 -u __CX_UNIX_SIL_HWBP64 \
      ${qos_kv[@]+"${qos_kv[@]}"} ${hwbp_kv[@]+"${hwbp_kv[@]}"} \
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
        sil_cbl_focus || true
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
        if sil_cbl_focus --on-screen-only; then
          return 0
        fi
      fi
    fi
  done

  if sil_cbl_is_running; then
    sil_cbl_focus || true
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
  # Load settings.conf for IW7MOD_DIR, IW6X_DIR, and S1X_DIR if not already in env.
  if [ -f "$home/settings.conf" ]; then
    while IFS='=' read -r _k _v; do
      case "$_k" in ''|\#*) continue ;; esac
      _k=${_k//[[:space:]]/}
      case "$_k" in *_DIR) ;; *) _v=${_v%%#*}; _v=${_v%"${_v##*[![:space:]]}"} ;; esac
      case "$_k" in
        IW7MOD_DIR|IW6X_DIR|S1X_DIR|SIL_HWBP64|IW6X_HWBP64|S1X_HWBP64|IW6_HWBP64|AW_HWBP64|SIL_CLASSIC_QOS|SIL_CLASSIC_THREAD_QOS|SIL_ROSETTA_EXCSRV_QOS|SIL_CLASSIC_QOS_LOG)
          [ -z "${!_k+x}" ] && export "$_k=$_v"
          ;;
      esac
    done < "$home/settings.conf"
  fi
  case "${1:-}" in
    status) sil_cbl_status ;;
    check)  sil_cbl_check ;;
    update) sil_cbl_fetch 1 || { printf 'ERROR: %s\n' "$cbl_error" >&2; exit 1; } ;;
    open)   sil_cbl_open "${2:-}" "${3:-}" || { printf 'ERROR: %s\n' "$cbl_error" >&2; exit 1; } ;;
    stop)   sil_cbl_stop ;;
    sync)
      case "${2:-}" in
        iw|iw7mod|ghosts|iw6x|aw|s1x)
          sil_cbl_sync_game_path "$2" "${3:-}" 0 || { printf 'ERROR: %s\n' "$cbl_error" >&2; exit 1; } ;;
        "")
          sil_cbl_sync_all_paths || { printf 'ERROR: %s\n' "$cbl_error" >&2; exit 1; } ;;
        *)
          sil_cbl_sync_game_path "${3:-iw}" "$2" 0 || { printf 'ERROR: %s\n' "$cbl_error" >&2; exit 1; } ;;
      esac ;;
    *)      printf 'usage: cblauncher.sh status|check|update|open|stop|sync\n' >&2; exit 1 ;;
  esac
fi
