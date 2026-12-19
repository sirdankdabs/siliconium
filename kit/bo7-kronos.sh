#!/bin/bash
# Siliconium: Call of Duty: Black Ops 7 (Kronos Depot Downloader + Kronos Launcher)
#
#   bo7-kronos.sh status                  key=value status (installed packs, folder, cached Steam user)
#   bo7-kronos.sh download <pack> <dir> [options...]
#                                         download a Kronos BO7 pack via native arm64 DepotDownloader
#   bo7-kronos.sh locate <dir>            link an existing Black Ops 7 / cod25 folder
#   bo7-kronos.sh clear-auth              clear saved DepotDownloader Steam login tokens
#   bo7-kronos.sh launch                  launch KronosLauncher.exe via Native Rosetta 2 + Wine 11.0 + Apple GPTK 4
#   bo7-kronos.sh stop                    stop Kronos Launcher / BO7 session
#   bo7-kronos.sh gptk-status             key=value status of user-imported Apple GPTK 4 (D3DMetal 4)
#   bo7-kronos.sh gptk-import <path>      import D3DMetal.framework from user's Apple GPTK 4 .dmg or .framework
#   bo7-kronos.sh gptk-remove             remove locally imported Apple GPTK 4 framework
#
# Isolated completely from MW2019, IW8-Mod, Steam, Battle.net, and Plutonium:
#   - DepotDownloader (arm64):  $home/cache/bo7-depotdownloader/
#   - Native Wine engine:       $home/cache/bo7-native-engine/
#   - Native Wine prefix:       $home/prefix-bo7-native/
#   - Native cache & logs:      $home/cache/bo7-native/, $home/logs/bo7-kronos/
set -uo pipefail
kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$kit/tools/migrate.sh"
if [ -f "$home/settings.conf" ]; then
  while IFS='=' read -r k v; do
    case "$k" in ''|\#*) continue ;; esac
    k=${k//[[:space:]]/}
    case "$k" in *_DIR) ;; *) v=${v%%#*}; v=${v%"${v##*[![:space:]]}"} ;; esac
    [[ "$k" =~ ^[A-Z_][A-Z0-9_]*$ ]] && [ -z "${!k+x}" ] && export "$k=$v"
  done < "$home/settings.conf"
fi
mkdir -p "$home/logs" "$home/cache"
. "$kit/tools/dl-progress.sh"

step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# On-demand DepotDownloader 3.4.0 (native Apple Silicon arm64)
bo7_dd_dir="$home/cache/bo7-depotdownloader"
bo7_dd_bin="$bo7_dd_dir/DepotDownloader"
bo7_dd_xdg="$bo7_dd_dir/xdg-data"
bo7_dd_url="https://github.com/SteamRE/DepotDownloader/releases/download/DepotDownloader_3.4.0/DepotDownloader-macos-arm64.zip"
bo7_dd_sha256="60e80c7c496f3f9a079cd3c62036b35d088c27bc0149baf38f009eb57a52f6a5"

# Isolated BO7 prefixes, engines, caches, and logs
# - Native ARM64 CrossArchitecture + Wine 12 + Apple GPTK 4 (macOS 27+, default when imported)
# - Native Rosetta 2 + Wine 11.0 + Apple GPTK 4 (macOS 15/26 and fallback)
bo7_native_engine="$home/cache/bo7-native-engine"
bo7_native_prefix="$home/prefix-bo7-native"
bo7_native_cache="$home/cache/bo7-native"
bo7_crossarch_engine="$home/cache/bo7-crossarch-engine"
bo7_crossarch_prefix="$home/prefix-bo7-crossarch"
bo7_crossarch_cache="$home/cache/bo7-crossarch"
bo7_logs="$home/logs/bo7-kronos"

# On-demand signed ARM64 Wine runtime for Apple CrossArchitecture (macOS 27+ only; open source)
bo7_ca_wine_url="https://github.com/callumgare/wine-mac-builds/releases/download/wine-macfixes-11.23-build7-macos-arm64/wine-macfixes-11.23-build7-macos-arm64.tar.xz"
bo7_ca_wine_sha256="8e927ee9cb8aa65085f4e354042c2a52ac076a5380bafd7977c8e4ba314721c0"
bo7_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"

# User-imported Apple Game Porting Toolkit 4 (D3DMetal + CrossArchitecture, never bundled in Siliconium)
bo7_gptk4_dir="$home/cache/gptk4"
bo7_gptk4_fw="$bo7_gptk4_dir/D3DMetal.framework"
bo7_gptk4_ca_fw="$bo7_gptk4_dir/CrossArchitecture.framework"

bo7_macos_version() {
  if [ "${BO7_OS_VERSION+x}" = x ]; then
    printf '%s\n' "$BO7_OS_VERSION"
  else
    SYSTEM_VERSION_COMPAT=0 sw_vers -productVersion 2>/dev/null || echo "15.0"
  fi
}

bo7_macos_major() {
  local v
  v=$(bo7_macos_version)
  v=${v%%.*}
  case "$v" in ''|*[!0-9]*) v=15 ;; esac
  printf '%s\n' "$v"
}

bo7_macos_is_27_3_plus() {
  local v=${1:-}
  [ -n "$v" ] || v=$(bo7_macos_version)
  v=${v#v}
  if [[ "$v" =~ ^([0-9]+)\.([0-9]+) ]]; then
    local maj=$((10#${BASH_REMATCH[1]})) min=$((10#${BASH_REMATCH[2]}))
    [ "$maj" -gt 27 ] || { [ "$maj" -eq 27 ] && [ "$min" -ge 3 ]; }
    return $?
  fi
  return 1
}

bo7_gptk4_is_older_than_4_0b4() {
  local v=${1:-}
  v=${v#D3DMetal-}
  local maj min patch=0 tag="" pre=0
  if [[ "$v" =~ ^([0-9]+)\.([0-9]+)(\.([0-9]+))?(([ab])([0-9]+))?($|[^0-9]) ]]; then
    maj=$((10#${BASH_REMATCH[1]}))
    min=$((10#${BASH_REMATCH[2]}))
    [ -n "${BASH_REMATCH[4]:-}" ] && patch=$((10#${BASH_REMATCH[4]}))
    tag="${BASH_REMATCH[6]:-}"
    [ -n "${BASH_REMATCH[7]:-}" ] && pre=$((10#${BASH_REMATCH[7]}))
    [ "$maj" -lt 4 ] && return 0
    [ "$maj" -gt 4 ] && return 1
    [ "$min" -gt 0 ] && return 1
    [ "$patch" -gt 0 ] && return 1
    case "$tag" in
      a) return 0 ;;
      b) [ "$pre" -lt 4 ] && return 0 || return 1 ;;
      "") return 1 ;;
    esac
  fi
  return 1
}

bo7_gptk4_warn_if_old() {   # <gptk4_ver> [log_file] [os_ver]
  local ver=${1:-} logf=${2:-} os_ver=${3:-}
  [ -n "$os_ver" ] || os_ver=$(bo7_macos_version)
  if bo7_macos_is_27_3_plus "$os_ver" && bo7_gptk4_is_older_than_4_0b4 "$ver"; then
    step "Warning: Imported Apple GPTK 4 (${ver}) is older than 4.0b4 on macOS ${os_ver}. Re-import GPTK 4.0b4+ to avoid macOS 27.3+ Metal 4 and CrossArchitecture crashes."
    [ -n "$logf" ] && printf '%s Warning: imported Apple GPTK 4 (%s) is older than 4.0b4 on macOS %s; re-import GPTK 4.0b4+\n' \
      "$(date +%FT%T)" "$ver" "$os_ver" >> "$logf"
    return 0
  fi
  return 1
}

bo7_save_setting() {   # <KEY> <VALUE>
  local key=$1 val=$2 tmp
  mkdir -p "$home"
  tmp=$(mktemp "$home/.settings.XXXXXX") || return 1
  if [ -f "$home/settings.conf" ]; then
    awk -v k="$key" 'index($0, k "=") != 1' "$home/settings.conf" > "$tmp"
  fi
  printf '%s=%s\n' "$key" "$val" >> "$tmp"
  mv -f "$tmp" "$home/settings.conf"
}

bo7_default_install_dir() {
  local steam_common="$home/prefix-steam/drive_c/Program Files (x86)/Steam/steamapps/common"
  if [ -d "$home/prefix-steam/drive_c/Program Files (x86)/Steam" ]; then
    printf '%s/Call of Duty Black Ops 7\n' "$steam_common"
  else
    printf '%s/games/Call of Duty Black Ops 7\n' "$home"
  fi
}

bo7_resolve_dir() {
  local cand
  if [ -n "${BO7_DIR:-}" ] && [ -d "$BO7_DIR" ]; then
    printf '%s\n' "$BO7_DIR"
    return 0
  fi
  for cand in \
    "$home/prefix-steam/drive_c/Program Files (x86)/Steam/steamapps/common/Call of Duty Black Ops 7" \
    "$home/games/Call of Duty Black Ops 7"
  do
    if [ -d "$cand" ] && { [ -f "$cand/.siliconium-bo7-packs.json" ] || [ -d "$cand/cod25" ] || [ -f "$cand/cod25-cod.exe" ]; }; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

bo7_detect_steam_login_user() {
  local vdf="$home/prefix-steam/drive_c/Program Files (x86)/Steam/config/loginusers.vdf"
  [ -f "$vdf" ] || return 0
  /usr/bin/python3 -I -c '
import re, sys
txt = open(sys.argv[1], "r", errors="replace").read()
# Prefer the account with MostRecent "1", else first AccountName
blocks = re.findall(r"\"[0-9]+\"\s*\{([^}]*)\}", txt, re.S)
best = ""
for b in blocks:
    m_user = re.search(r"\"AccountName\"\s+\"([^\"]+)\"", b)
    if not m_user:
        continue
    if not best:
        best = m_user.group(1)
    if re.search(r"\"MostRecent\"\s+\"1\"", b):
        best = m_user.group(1)
        break
print(best)
' "$vdf" 2>/dev/null || true
}

bo7_ensure_depotdownloader() {
  local tmpzip stage got_sha
  if [ -x "$bo7_dd_bin" ]; then
    xattr -p com.apple.quarantine "$bo7_dd_bin" >/dev/null 2>&1 &&
      xattr -dr com.apple.quarantine "$bo7_dd_dir" 2>/dev/null || true
    return 0
  fi
  mkdir -p "$bo7_dd_dir" "$bo7_dd_xdg" || return 1
  chmod 700 "$bo7_dd_xdg" 2>/dev/null || true
  tmpzip="$bo7_dd_dir/DepotDownloader-macos-arm64.zip.part"
  stage="$bo7_dd_dir/.stage"
  rm -rf "$tmpzip" "$stage"
  step "Downloading Kronos Depot Downloader (Apple Silicon · 31 MB)"
  sil_curl_progress "Downloading Kronos Depot Downloader" 31 "$tmpzip" -fSL --retry 3 "$bo7_dd_url" || {
    rm -f "$tmpzip"
    return 1
  }
  step "Verifying Depot Downloader (SHA-256)"
  got_sha=$(/usr/bin/shasum -a 256 "$tmpzip" 2>/dev/null | awk '{print $1}')
  if [ "$got_sha" != "$bo7_dd_sha256" ]; then
    rm -f "$tmpzip"
    die "DepotDownloader failed SHA-256 verification (got ${got_sha:-none})."
  fi
  step "Extracting Depot Downloader"
  mkdir -p "$stage" || { rm -f "$tmpzip"; return 1; }
  /usr/bin/ditto -x -k "$tmpzip" "$stage" || { rm -rf "$tmpzip" "$stage"; return 1; }
  rm -f "$tmpzip"
  [ -f "$stage/DepotDownloader" ] || { rm -rf "$stage"; die "Downloaded archive did not contain DepotDownloader."; }
  chmod 755 "$stage/DepotDownloader"
  xattr -dr com.apple.quarantine "$stage" 2>/dev/null || true
  mv -f "$stage/DepotDownloader" "$bo7_dd_bin" || { rm -rf "$stage"; return 1; }
  rm -rf "$stage"
  return 0
}

bo7_start_crossarch_wineserver() {
  local shim="$kit/payload/mw4/libmw4-msync-vmmap.dylib"
  if [ "${BO7_MSYNC_FIX:-1}" != 0 ] && [ -f "$shim" ]; then
    DYLD_INSERT_LIBRARIES="$shim" "$WINESERVER" -p60 2>/dev/null || true
  else
    "$WINESERVER" -p60 2>/dev/null || true
  fi
}

bo7_stop_wineserver() {
  local ws=${1:-"${WINESERVER:-}"} wait_pid="" i=0
  [ -n "$ws" ] && [ -x "$ws" ] || return 0
  "$ws" -k 2>/dev/null || true
  "$ws" -w 2>/dev/null &
  wait_pid=$!
  while [ "$i" -lt 25 ] && kill -0 "$wait_pid" 2>/dev/null; do
    sleep 0.1
    i=$((i + 1))
  done
  if kill -0 "$wait_pid" 2>/dev/null; then
    "$ws" -k9 2>/dev/null || true
    kill -TERM "$wait_pid" 2>/dev/null || true
  fi
  wait "$wait_pid" 2>/dev/null || true
}

bo7_stop() {
  local default_home=0 dm_bin gpctl
  [ "${home:-}" = "$HOME/Library/Application Support/Siliconium" ] && default_home=1
  if [ "$default_home" = 1 ]; then
    pkill -TERM -f 'KronosLauncher\.exe' 2>/dev/null || true
    pkill -TERM -f 'cod25-cod\.exe' 2>/dev/null || true
  fi
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  if [ "$default_home" = 1 ] || [ -n "${SIL_DISPLAYMODE_BIN:-}" ] || [ -f "$home/logs/displaymode.log" ]; then
    [ -x "$gpctl" ] && "$gpctl" game-mode set auto >/dev/null 2>&1 || true
    if [ -x "$dm_bin" ]; then
      if [ "$default_home" = 1 ] && [ "$dm_bin" = "$kit/tools/displaymode" ]; then
        pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || true
        local _i
        for _i in $(seq 1 25); do
          pgrep -qf '/tools/displaymode [0-9]' 2>/dev/null || break
          sleep 0.15
        done
      fi
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore-gamma 2>/dev/null || true
      if [ -d "$home/logs" ] && [ ! -L "$home/logs" ] && [ ! -L "$home/logs/displaymode.log" ]; then
        env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
      else
        env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >/dev/null 2>&1 || true
      fi
    fi
  fi
  if [ -d "$bo7_crossarch_prefix" ] && [ -x "$bo7_crossarch_engine/bin/wineserver" ]; then
    if [ -x "$bo7_crossarch_engine/bin/wine" ] && pgrep -qf "$bo7_crossarch_engine/bin/wineserver" 2>/dev/null; then
      WINEPREFIX="$bo7_crossarch_prefix" WINESERVER="$bo7_crossarch_engine/bin/wineserver" \
        WINEDLLPATH="$bo7_crossarch_engine/lib/wine" WINEDEBUG=-all \
        WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
        "$bo7_crossarch_engine/bin/wine" sc stop lumen_randgrid_sat </dev/null >/dev/null 2>&1 || true
      sleep 0.2
    fi
    WINEPREFIX="$bo7_crossarch_prefix" bo7_stop_wineserver "$bo7_crossarch_engine/bin/wineserver"
  fi
  if [ -d "$bo7_native_prefix" ]; then
    if [ -x "$bo7_native_engine/bin/wineserver" ]; then
      WINEPREFIX="$bo7_native_prefix" bo7_stop_wineserver "$bo7_native_engine/bin/wineserver"
    elif [ -x "$home/engine/bin/wineserver" ]; then
      WINEPREFIX="$bo7_native_prefix" bo7_stop_wineserver "$home/engine/bin/wineserver"
    fi
  fi
}

bo7_sync_module() {   # <src> <dst>
  local temp
  [[ -f "$1" && ! -L "$2" && ( ! -e "$2" || -f "$2" ) ]] || return 1
  cmp -s "$1" "$2" 2>/dev/null && return 0
  temp=$(mktemp "${2%/*}/.bo7-module.XXXXXX") || return 1
  trap 'rm -f "$temp"' EXIT
  cp -p "$1" "$temp" && cmp -s "$1" "$temp" && mv -f "$temp" "$2"
}

bo7_sc_run() {   # <wine_bin> <verb> <service> [args...]
  local wbin=$1 verb=$2 svc=$3 out rc=0
  shift 3
  out=$(mktemp "${bo7_logs:-$home/logs}/.bo7-sc.XXXXXX") || return 1
  WINEDEBUG="-all,err+sc" "$wbin" sc "$verb" "$svc" "$@" </dev/null >"$out" 2>&1 || rc=$?
  bo7_last_sc_out=$(tr -d '\r' < "$out" 2>/dev/null || true)
  rm -f "$out"
  return "$rc"
}

bo7_service_ready() {   # <wine_bin> <service> <win_binpath>
  local wbin=$1 svc=$2 binpath=$3 i=0
  if ! bo7_sc_run "$wbin" query "$svc"; then
    bo7_sc_run "$wbin" create "$svc" type= kernel start= demand binPath= "$binpath" || true
  else
    bo7_sc_run "$wbin" config "$svc" binPath= "$binpath" || true
  fi
  if bo7_sc_run "$wbin" query "$svc" && printf '%s\n' "$bo7_last_sc_out" | grep -q 'RUNNING'; then
    return 0
  fi
  bo7_sc_run "$wbin" start "$svc" || true
  while [ "$i" -lt 10 ]; do
    if bo7_sc_run "$wbin" query "$svc" && printf '%s\n' "$bo7_last_sc_out" | grep -q 'RUNNING'; then
      return 0
    fi
    i=$((i + 1))
    [ "$i" -lt 10 ] && sleep 0.25
  done
  return 1
}

bo7_pre_metal_ca_abort() {   # <session_log>
  LC_ALL=C awk '
    /\[D3DMetal:|\[libMTLHud\]|metal-HUD: [0-9]+,/ { metal = 1; exit }
    /assertion failed:.*emulated forward to an arm pc|ThreadContextRegisterState\.cpp:[0-9]+|move_to_instruction_boundary/ { ca_abort = 1 }
    END { exit !(ca_abort && !metal) }
  ' "$1" 2>/dev/null
}

bo7_snapshot_fresh_defaults() {   # <prefix> [game_pid]
  local pfx=$1 gpid=${2:-}
  [ -d "$pfx" ] || return 0
  [ ! -e "$pfx/.sil-bo7-native-preset-v4" ] && [ ! -e "$pfx/.sil-bo7-native-preset-v3" ] &&
    [ ! -e "$pfx/.sil-bo7-initial-v1.json" ] || return 0
  /usr/bin/python3 -I - "$pfx" "$gpid" <<'PY' 2>/dev/null || true
import json, os, re, sys, tempfile, time
from pathlib import Path

prefix = Path(sys.argv[1]).resolve()
gpid = int(sys.argv[2]) if len(sys.argv) > 2 and sys.argv[2].isdigit() else 0
snap_path = prefix / ".sil-bo7-initial-v1.json"
if snap_path.exists():
    sys.exit(0)
setting = re.compile(
    r"^\ufeff?[ \t]*(\w+)@(\d+)(?:;[^=\r\n]*)?[ \t]*=[ \t]*"
    r"([^\r\n]*?)(?=[ \t]*(?://[^\r\n]*)?\r?$)", re.MULTILINE)
players_glob = "drive_c/users/*/AppData/Local/Activision/Call of Duty/players"

def read_kv(pattern):
    out = {}
    for path in sorted(prefix.glob(players_glob + "/" + pattern)):
        if path.is_symlink() or not path.is_file() or not re.search(r"\.txt\d*$", path.name) or prefix not in path.resolve().parents:
            continue
        text = path.read_bytes().decode("utf-8", "surrogateescape")
        for name, slot, val in setting.findall(text):
            out[f"{name}@{slot}"] = val
            out.setdefault(name, val)
    return out

gfx, audio = {}, {}
for _ in range(30):
    gfx = read_kv("s.1.0.cod25.txt*")
    audio = read_kv("*/g.cod25.1.0.l.txt*")
    if gfx:
        break
    if gpid:
        try:
            os.kill(gpid, 0)
        except OSError:
            break
    time.sleep(1)

if not gfx and not audio:
    sys.exit(0)
payload = json.dumps({"graphics": gfx, "audio": audio}, sort_keys=True).encode()
fd, tmp = tempfile.mkstemp(dir=prefix)
try:
    with os.fdopen(fd, "wb") as f:
        os.fchmod(fd, 0o600)
        f.write(payload)
    os.replace(tmp, snap_path)
finally:
    if os.path.exists(tmp):
        os.unlink(tmp)
PY
}

bo7_ensure_launcher_exe() {   # <dir>
  local d=$1
  [ -d "$d" ] || return 0
  if [ ! -f "$d/KronosLauncher.exe" ] && [ -f "$kit/payload/bo7/KronosLauncher.exe" ]; then
    cp -f "$kit/payload/bo7/KronosLauncher.exe" "$d/KronosLauncher.exe"
  fi
}

bo7_gptk4_bin() {
  local fw=${1:-$bo7_gptk4_fw}
  if [ -f "$fw/Versions/A/D3DMetal" ]; then
    printf '%s\n' "$fw/Versions/A/D3DMetal"
  elif [ -f "$fw/D3DMetal" ]; then
    printf '%s\n' "$fw/D3DMetal"
  fi
}

bo7_gptk4_ca_bin() {
  local fw=${1:-$bo7_gptk4_ca_fw}
  if [ -f "$fw/Versions/A/CrossArchitecture" ]; then
    printf '%s\n' "$fw/Versions/A/CrossArchitecture"
  elif [ -f "$fw/CrossArchitecture" ]; then
    printf '%s\n' "$fw/CrossArchitecture"
  fi
}

bo7_has_metalfx_dll() {   # <arch_subdir> [gptk4_dir] [sys32_dir]
  local arch=$1 gdir=${2:-$bo7_gptk4_dir} s32=${3:-}
  [ -f "$gdir/wine/$arch/nvngx-on-metalfx.dll" ] &&
    [ -n "$s32" ] && [ -f "$s32/nvngx.dll" ] && [ -f "$s32/_nvngx.dll" ]
}

bo7_gptk4_detect_version() {
  local bin=$1 ver=""
  [ -f "$bin" ] || return 0
  ver=$(/usr/bin/strings "$bin" 2>/dev/null | awk '/PROJECT:D3DMetal-/ && !found { sub(/.*PROJECT:/, ""); print; found=1 }')
  printf '%s\n' "$ver"
}

bo7_gptk4_installed_version() {
  local bin
  bin=$(bo7_gptk4_bin)
  [ -n "$bin" ] || return 0
  if [ -f "$bo7_gptk4_dir/VERSION" ]; then
    tr -d '\r\n' < "$bo7_gptk4_dir/VERSION"
    printf '\n'
    return 0
  fi
  bo7_gptk4_detect_version "$bin"
}

bo7_attach_dmg_ro() {   # <dmg> <mountpoint>
  local dmg=$1 mnt=$2
  # Apple's inner GPTK DMG contains a software license agreement prompt ("Agree Y/N?").
  # Use diskutil image attach on macOS 26+ (with hdiutil fallback for macOS 15), avoiding
  # SIGPIPE under pipefail when feeding 'Y' to the SLA prompt.
  if diskutil image attach --help >/dev/null 2>&1; then
    (set +o pipefail; printf 'Y\nY\nY\n' | diskutil image attach --readOnly --mountOptions nobrowse --mountPoint "$mnt" "$dmg" >/dev/null 2>&1) && return 0
  fi
  (set +o pipefail; printf 'Y\nY\nY\n' | PAGER=cat hdiutil attach -readonly -nobrowse -mountpoint "$mnt" "$dmg" >/dev/null 2>&1) && return 0
  return 1
}

bo7_detach_dmg() {   # <mountpoint>
  local mnt=$1
  [ -n "$mnt" ] && [ -d "$mnt" ] || return 0
  diskutil unmount force "$mnt" >/dev/null 2>&1 || hdiutil detach -force "$mnt" >/dev/null 2>&1 || true
}

bo7_import_gptk4() {   # <dmg-or-framework-path>
  local src=${1:-}
  [ -n "$src" ] && [ -e "$src" ] || die "Choose a valid Apple Game Porting Toolkit 4 .dmg or D3DMetal.framework."
  local mnt_outer="" mnt_inner="" fw_src="" inner_dmg="" bin="" ver="" stage=""
  cleanup_gptk_mounts() {
    [ -n "${mnt_inner:-}" ] && { bo7_detach_dmg "$mnt_inner"; rmdir "$mnt_inner" 2>/dev/null || true; }
    [ -n "${mnt_outer:-}" ] && { bo7_detach_dmg "$mnt_outer"; rmdir "$mnt_outer" 2>/dev/null || true; }
  }
  trap cleanup_gptk_mounts EXIT

  if [ -d "$src" ]; then
    if [ -n "$(bo7_gptk4_bin "$src")" ]; then
      fw_src="$src"
    else
      fw_src=$(find "$src" -maxdepth 4 -name "D3DMetal.framework" -type d -print -quit 2>/dev/null || true)
    fi
    [ -n "$fw_src" ] || die "Could not find D3DMetal.framework inside \"$src\"."
  else
    step "Mounting Apple Game Porting Toolkit disk image…"
    mnt_outer=$(mktemp -d "${TMPDIR:-/tmp}/sil-gptk-outer.XXXXXX") || die "Could not create temporary mount folder."
    bo7_attach_dmg_ro "$src" "$mnt_outer" || die "Could not mount \"$(basename "$src")\". Make sure the download completed and is a valid Apple GPTK .dmg."

    fw_src=$(find "$mnt_outer" -maxdepth 4 -name "D3DMetal.framework" -type d -print -quit 2>/dev/null || true)
    if [ -z "$fw_src" ]; then
      inner_dmg=$(find "$mnt_outer" -maxdepth 2 -name "*.dmg" -type f -print -quit 2>/dev/null || true)
      [ -n "$inner_dmg" ] || die "That .dmg does not contain Apple's Game Porting Toolkit (D3DMetal.framework or Evaluation environment .dmg not found)."
      step "Mounting $(basename "$inner_dmg")…"
      mnt_inner=$(mktemp -d "${TMPDIR:-/tmp}/sil-gptk-inner.XXXXXX") || die "Could not create inner temporary mount folder."
      bo7_attach_dmg_ro "$inner_dmg" "$mnt_inner" || die "Could not mount \"$(basename "$inner_dmg")\"."
      fw_src=$(find "$mnt_inner" -maxdepth 5 -name "D3DMetal.framework" -type d -print -quit 2>/dev/null || true)
    fi
    [ -n "$fw_src" ] || die "D3DMetal.framework was not found inside the disk image."
  fi

  bin=$(bo7_gptk4_bin "$fw_src")
  [ -n "$bin" ] && [ -f "$bin" ] || die "D3DMetal binary is missing inside D3DMetal.framework."
  if ! /usr/bin/lipo -archs "$bin" 2>/dev/null | grep -qE '\b(x86_64|arm64)\b'; then
    die "D3DMetal.framework does not contain an Apple Silicon or x86_64 binary."
  fi
  ver=$(bo7_gptk4_detect_version "$bin")
  case "$ver" in
    D3DMetal-4.*) ;;
    D3DMetal-*)
      die "Detected $ver, but Black Ops 7 requires Apple Game Porting Toolkit 4.0 (D3DMetal 4.x)."
      ;;
    *)
      die "Unrecognized D3DMetal.framework binary (missing D3DMetal version signature)."
      ;;
  esac

  step "Importing Apple $ver into Siliconium…"
  mkdir -p "$bo7_gptk4_dir" || die "Could not create $bo7_gptk4_dir."
  stage="$bo7_gptk4_dir/D3DMetal.framework.tmp.$$"
  rm -rf "$stage"
  /usr/bin/ditto "$fw_src" "$stage" || { rm -rf "$stage"; die "Failed to copy D3DMetal.framework."; }
  xattr -dr com.apple.quarantine "$stage" 2>/dev/null || true
  rm -rf "$bo7_gptk4_fw"
  mv -f "$stage" "$bo7_gptk4_fw" || { rm -rf "$stage"; die "Failed to finalize D3DMetal.framework install."; }

  # Also stage Apple's sibling CrossArchitecture.framework, libd3dshared.dylib, and GPTK 4 Wine DLLs
  local fw_parent lib_root shared_src="" ca_src="" wine_src="" stage_ext="" stage_ca="" stage_wine=""
  fw_parent=$(dirname "$fw_src")
  lib_root=$(dirname "$fw_parent")
  [ -d "$fw_parent/CrossArchitecture.framework" ] && ca_src="$fw_parent/CrossArchitecture.framework"
  if [ -z "$ca_src" ] && [ -n "${mnt_inner:-}" ]; then
    ca_src=$(find "$mnt_inner" -maxdepth 5 -name "CrossArchitecture.framework" -type d -print -quit 2>/dev/null || true)
  fi
  if [ -z "$ca_src" ] && [ -n "${mnt_outer:-}" ]; then
    ca_src=$(find "$mnt_outer" -maxdepth 5 -name "CrossArchitecture.framework" -type d -print -quit 2>/dev/null || true)
  fi
  if [ -n "$ca_src" ] && [ -d "$ca_src" ]; then
    stage_ca="$bo7_gptk4_dir/CrossArchitecture.framework.tmp.$$"
    rm -rf "$stage_ca"
    if /usr/bin/ditto "$ca_src" "$stage_ca"; then
      xattr -dr com.apple.quarantine "$stage_ca" 2>/dev/null || true
      rm -rf "$bo7_gptk4_ca_fw"
      mv -f "$stage_ca" "$bo7_gptk4_ca_fw" || rm -rf "$stage_ca"
    else
      rm -rf "$stage_ca"
    fi
  fi
  [ -f "$fw_parent/libd3dshared.dylib" ] && shared_src="$fw_parent/libd3dshared.dylib"
  if [ -z "$shared_src" ] && [ -n "${mnt_inner:-}" ]; then
    shared_src=$(find "$mnt_inner" -maxdepth 5 -name "libd3dshared.dylib" -type f -print -quit 2>/dev/null || true)
  fi
  if [ -z "$shared_src" ] && [ -n "${mnt_outer:-}" ]; then
    shared_src=$(find "$mnt_outer" -maxdepth 5 -name "libd3dshared.dylib" -type f -print -quit 2>/dev/null || true)
  fi
  if [ -n "$shared_src" ] && [ -f "$shared_src" ]; then
    stage_ext="$bo7_gptk4_dir/external.tmp.$$"
    rm -rf "$stage_ext" && mkdir -p "$stage_ext"
    if /usr/bin/ditto "$shared_src" "$stage_ext/libd3dshared.dylib"; then
      ln -sfn "../D3DMetal.framework" "$stage_ext/D3DMetal.framework"
      [ -d "$bo7_gptk4_ca_fw" ] && ln -sfn "../CrossArchitecture.framework" "$stage_ext/CrossArchitecture.framework"
      xattr -dr com.apple.quarantine "$stage_ext" 2>/dev/null || true
      rm -rf "$bo7_gptk4_dir/external"
      mv -f "$stage_ext" "$bo7_gptk4_dir/external" || rm -rf "$stage_ext"
    else
      rm -rf "$stage_ext"
    fi
  fi
  [ -d "$lib_root/wine/x86_64-windows" ] && wine_src="$lib_root/wine"
  if [ -z "$wine_src" ] && [ -n "${mnt_inner:-}" ]; then
    wine_src=$(find "$mnt_inner" -maxdepth 5 -path '*/wine/x86_64-windows' -type d -print -quit 2>/dev/null || true)
    [ -n "$wine_src" ] && wine_src=$(dirname "$wine_src")
  fi
  if [ -z "$wine_src" ] && [ -n "${mnt_outer:-}" ]; then
    wine_src=$(find "$mnt_outer" -maxdepth 5 -path '*/wine/x86_64-windows' -type d -print -quit 2>/dev/null || true)
    [ -n "$wine_src" ] && wine_src=$(dirname "$wine_src")
  fi
  if [ -n "$wine_src" ] && [ -d "$wine_src/x86_64-windows" ]; then
    stage_wine="$bo7_gptk4_dir/wine.tmp.$$"
    rm -rf "$stage_wine"
    if /usr/bin/ditto "$wine_src" "$stage_wine"; then
      xattr -dr com.apple.quarantine "$stage_wine" 2>/dev/null || true
      rm -rf "$bo7_gptk4_dir/wine"
      mv -f "$stage_wine" "$bo7_gptk4_dir/wine" || rm -rf "$stage_wine"
    else
      rm -rf "$stage_wine"
    fi
  fi

  printf '%s\n' "$ver" > "$bo7_gptk4_dir/VERSION"

  cleanup_gptk_mounts
  trap - EXIT
  step "Apple GPTK 4 ready ($ver)"
  bo7_gptk4_warn_if_old "$ver" "$home/logs/bo7-kronos.log" || true
}

bo7_has_gptk4_native() {
  [ -n "$(bo7_gptk4_bin)" ] &&
    [ -f "$bo7_gptk4_dir/external/libd3dshared.dylib" ] &&
    [ -f "$bo7_gptk4_dir/wine/x86_64-windows/d3d12.dll" ] &&
    [ -f "$kit/payload/bo7/native-wine/x86_64-unix/ntdll.so" ]
}

bo7_has_gptk4_crossarch() {
  [ "$(bo7_macos_major)" -ge 27 ] &&
    [ -n "$(bo7_gptk4_bin)" ] &&
    [ -d "$bo7_gptk4_ca_fw" ] &&
    [ -n "$(bo7_gptk4_ca_bin)" ] &&
    [ -f "$bo7_gptk4_dir/external/libd3dshared.dylib" ] &&
    [ -f "$bo7_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so" ] &&
    [ -f "$bo7_gptk4_dir/wine/aarch64-windows/libcrossarchitecture.dll" ] &&
    [ -f "$bo7_gptk4_dir/wine/aarch64-windows/d3d12.dll" ] &&
    [ -f "$bo7_gptk4_dir/wine/aarch64-windows/d3d12core.dll" ] &&
    [ -f "$bo7_gptk4_dir/wine/aarch64-windows/dxgi.dll" ] &&
    [ -f "$bo7_ca_overlay" ]
}

bo7_resolve_engine() {
  local req="${BO7_ENGINE:-auto}"
  case "$req" in
    rosetta|native) printf 'rosetta\n' ;;
    crossarch|arm64)
      if bo7_has_gptk4_crossarch; then printf 'crossarch\n'; else printf 'rosetta\n'; fi
      ;;
    *)
      if bo7_has_gptk4_crossarch; then printf 'crossarch\n'; else printf 'rosetta\n'; fi
      ;;
  esac
}

bo7_crossarch_engine_sig() {
  type sil_digest_files >/dev/null 2>&1 || . "$kit/tools/digest.sh" || return 1
  local gptk_ver ca_bin f sig_files=("$bo7_ca_overlay")
  gptk_ver=$(bo7_gptk4_installed_version)
  ca_bin=$(bo7_gptk4_ca_bin)
  [ -n "$ca_bin" ] && sig_files+=("$ca_bin")
  for f in \
    "$bo7_gptk4_dir/external/libd3dshared.dylib" \
    "$bo7_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so" \
    "$bo7_gptk4_dir/wine/aarch64-windows/libcrossarchitecture.dll" \
    "$bo7_gptk4_dir/wine/aarch64-windows/d3d12.dll" \
    "$bo7_gptk4_dir/wine/aarch64-windows/d3d12core.dll" \
    "$bo7_gptk4_dir/wine/aarch64-windows/dxgi.dll" \
    "$bo7_gptk4_dir/wine/aarch64-windows/nvapi64.dll" \
    "$bo7_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll"
  do
    [ -f "$f" ] && sig_files+=("$f")
  done
  {
    printf 'bo7-ca-v4\n'
    printf '%s\n' "$bo7_ca_wine_sha256"
    printf '%s\n' "$gptk_ver"
    sil_digest_files "${sig_files[@]}"
  } | /usr/bin/openssl dgst -sha256 -r | awk '{print $1}'
}

bo7_ensure_crossarch_engine() {
  local sig_expected sig_cur dl_cache tar_file stage top backup=""
  [ -f "$bo7_ca_overlay" ] || die "Missing Siliconium CrossArchitecture Wine overlay."
  . "$kit/tools/digest.sh" || die "Missing file integrity helpers."
  sig_expected=$(bo7_crossarch_engine_sig)
  sig_cur=$(cat "$bo7_crossarch_engine/.sil-ca-sig" 2>/dev/null || true)

  if [ "$sig_cur" = "$sig_expected" ] &&
     [ -x "$bo7_crossarch_engine/bin/wineserver" ] &&
     [ -d "$bo7_crossarch_engine/lib/wine/aarch64-unix/wine.app" ] &&
     [ -e "$bo7_crossarch_engine/lib/external/CrossArchitecture.framework" ] &&
     [ -e "$bo7_crossarch_engine/lib/external/D3DMetal.framework" ] &&
     [ -f "$bo7_crossarch_engine/lib/wine/aarch64-windows/dxgi.dll" ] &&
     [ -f "$bo7_crossarch_engine/lib/wine/aarch64-windows/d3d12core.dll" ]; then
    return 0
  fi

  dl_cache="$home/cache/bo7-crossarch-downloads"
  tar_file="$dl_cache/wine-macfixes-11.23-build7-macos-arm64.tar.xz"
  mkdir -p "$dl_cache" "$home/cache"
  if [ ! -f "$tar_file" ] || [ "$(/usr/bin/shasum -a 256 "$tar_file" 2>/dev/null | awk '{print $1}')" != "$bo7_ca_wine_sha256" ]; then
    rm -f "$tar_file.part"
    step "Downloading Signed ARM64 Wine Runtime for CrossArchitecture (one-time · 172 MB)"
    sil_curl_progress "Downloading Native ARM64 Wine Runtime" 172 "$tar_file.part" -fSL --retry 3 "$bo7_ca_wine_url" || {
      rm -f "$tar_file.part"
      die "Failed to download signed ARM64 Wine runtime."
    }
    local got_sha
    got_sha=$(/usr/bin/shasum -a 256 "$tar_file.part" 2>/dev/null | awk '{print $1}')
    [ "$got_sha" = "$bo7_ca_wine_sha256" ] || { rm -f "$tar_file.part"; die "ARM64 Wine runtime failed SHA-256 verification."; }
    mv -f "$tar_file.part" "$tar_file"
  fi

  step "Staging Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 engine"
  stage=$(mktemp -d "$home/cache/bo7-crossarch-engine.tmp.XXXXXX") || die "Could not create CrossArchitecture staging folder."
  trap 'rm -rf "${stage:-}"' RETURN
  /usr/bin/tar -xJf "$tar_file" -C "$stage" || die "Failed to extract ARM64 Wine runtime."
  top=$(find "$stage" -mindepth 1 -maxdepth 1 -type d | head -n 1)
  [ -n "$top" ] && [ -d "$top/lib/wine/aarch64-unix/wine.app" ] || die "Extracted ARM64 Wine archive is missing wine.app."

  # Overlay Siliconium's optimized Wine 12 CrossArchitecture modules (ntdll.so, wineserver, win32u.so, winecoreaudio.so, ntoskrnl.exe, ci.dll, winedevice-ec.exe, etc.),
  # preserving the stock SDL2-enabled winebus.so when the overlay's winebus.so lacks SDL2 support.
  cp -f "$top/lib/wine/aarch64-unix/winebus.so" "$top/lib/wine/aarch64-unix/winebus.so.stock" 2>/dev/null || true
  /bin/bash "$kit/tools/crossarch-overlay.sh" "$bo7_ca_overlay" "$top" || die "Failed to apply Siliconium CrossArchitecture overlay."
  if [ -f "$top/lib/wine/aarch64-unix/winebus.so.stock" ]; then
    if ! /usr/bin/strings "$top/lib/wine/aarch64-unix/winebus.so" 2>/dev/null | grep -F 'SDL_Init' >/dev/null; then
      mv -f "$top/lib/wine/aarch64-unix/winebus.so.stock" "$top/lib/wine/aarch64-unix/winebus.so"
    else
      rm -f "$top/lib/wine/aarch64-unix/winebus.so.stock"
    fi
  fi

  # Link user-imported Apple GPTK 4 frameworks & ARM64 Wine modules (never bundled in Siliconium)
  mkdir -p "$top/lib/external"
  ln -sfn "$bo7_gptk4_fw" "$top/lib/external/D3DMetal.framework"
  ln -sfn "$bo7_gptk4_ca_fw" "$top/lib/external/CrossArchitecture.framework"
  ln -sfn "$bo7_gptk4_dir/external/libd3dshared.dylib" "$top/lib/external/libd3dshared.dylib"
  local f bn
  for f in "$bo7_gptk4_dir/wine/aarch64-unix"/*.so; do
    [ -f "$f" ] || continue
    bn=$(basename "$f")
    case "$bn" in
      d3d10.so|d3d11.so|d3d12.so|d3d12core.so|dxgi.so|nvapi64.so|nvngx-on-metalfx.so|nvngx.so|_nvngx.so) continue ;;
    esac
    rm -f "$top/lib/wine/aarch64-unix/$bn"
    cp -f "$f" "$top/lib/wine/aarch64-unix/$bn"
  done
  # libd3dshared.dylib resolves D3DMetal.framework via @loader_path, so D3D/DXGI/NVNGX unixlibs
  # MUST remain symlinks into lib/external/libd3dshared.dylib (never plain copies in aarch64-unix/).
  for bn in d3d10.so d3d11.so d3d12.so d3d12core.so dxgi.so nvapi64.so nvngx-on-metalfx.so; do
    ln -sfn "../../external/libd3dshared.dylib" "$top/lib/wine/aarch64-unix/$bn" || die "Could not link $bn."
  done
  ln -sfn "nvngx-on-metalfx.so" "$top/lib/wine/aarch64-unix/nvngx.so"
  ln -sfn "nvngx-on-metalfx.so" "$top/lib/wine/aarch64-unix/_nvngx.so"
  for f in "$bo7_gptk4_dir/wine/aarch64-windows"/*.dll; do
    [ -f "$f" ] || continue
    bn=$(basename "$f")
    rm -f "$top/lib/wine/aarch64-windows/$bn"
    cp -f "$f" "$top/lib/wine/aarch64-windows/$bn"
  done
  if [ -f "$bo7_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" ]; then
    cp -f "$bo7_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$top/lib/wine/aarch64-windows/nvngx.dll"
    cp -f "$bo7_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$top/lib/wine/aarch64-windows/_nvngx.dll"
  fi
  xattr -drs com.apple.quarantine "$top" 2>/dev/null || true
  printf '%s\n' "$sig_expected" > "$top/.sil-ca-sig"
  if [ -e "$bo7_crossarch_engine" ]; then
    backup="${bo7_crossarch_engine}.old.$$"
    rm -rf "$backup"
    mv "$bo7_crossarch_engine" "$backup" || die "Could not replace previous CrossArchitecture engine."
  fi
  if ! mv "$top" "$bo7_crossarch_engine"; then
    if [ -n "$backup" ] && [ -e "$backup" ] && [ ! -e "$bo7_crossarch_engine" ]; then
      mv "$backup" "$bo7_crossarch_engine" 2>/dev/null || true
    fi
    rm -rf "$stage"
    die "Could not finalize CrossArchitecture engine."
  fi
  [ -n "$backup" ] && rm -rf "$backup" 2>/dev/null || true
  rm -rf "$stage"
  trap - RETURN
}

bo7_ensure_native_engine() {
  local base="$home/engine"
  if [ ! -x "$base/lib/wine/x86_64-unix/wine" ] || [ ! -x "$base/bin/wineserver" ]; then
    step "Installing Siliconium Wine engine (one-time setup)"
    /bin/bash "$kit/install-engine.sh" || die "Could not install Siliconium Wine engine."
  fi

  local native_payload="$kit/payload/bo7/native-wine"
  . "$kit/tools/native-wine.sh" || die "Missing native Wine helpers."
  sil_native_prepare "$base" "$native_payload" "$bo7_gptk4_dir" "$bo7_native_engine" \
    ".sil-native-sig" "Black Ops 7" || die "Could not prepare the Black Ops 7 engine."
}

bo7_sync_shadercache_dir() {   # <cod25_root> <gfx_backend>
  local cod25_root=$1 gfx_backend=$2
  local bo7_sc="$cod25_root/shadercache"
  local bo7_sc_marker="$bo7_sc/.sil-backend"
  local bo7_sc_cur
  bo7_sc_cur=$(cat "$bo7_sc_marker" 2>/dev/null || true)
  if [ "$bo7_sc_cur" != "$gfx_backend" ]; then
    if [ -d "$bo7_sc" ]; then
      if [ -n "$bo7_sc_cur" ] && [ ! -e "${bo7_sc}.${bo7_sc_cur}" ]; then
        mv "$bo7_sc" "${bo7_sc}.${bo7_sc_cur}" 2>/dev/null || true
      elif [ -z "$bo7_sc_cur" ] && [ ! -e "${bo7_sc}.legacy" ]; then
        mv "$bo7_sc" "${bo7_sc}.legacy" 2>/dev/null || true
      else
        # Never delete BO7's own PSO cache (.psolib / ppsod.dat): set it aside.
        mv "$bo7_sc" "${bo7_sc}.preserved-$(date +%Y%m%d%H%M%S)" 2>/dev/null || true
      fi
    fi
    if [ -d "${bo7_sc}.${gfx_backend}" ] && [ ! -e "$bo7_sc" ]; then
      mv "${bo7_sc}.${gfx_backend}" "$bo7_sc" 2>/dev/null || true
    fi
    mkdir -p "$bo7_sc"
    printf '%s\n' "$gfx_backend" > "$bo7_sc_marker" 2>/dev/null || true
  fi
}

# Apply each engine's initial preset once. On a different Mac, update only
# hardware-dependent values that still match the previous Mac's defaults.
bo7_tune_profiles() {
  /usr/bin/python3 -I - "$@" <<'PY'
import glob, os, re, sys
import json, stat, tempfile
pfx, cfg_w, cfg_h = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
mem_gb, gpu_cores, pcores, gpu_tier, chip_gen = map(int, sys.argv[4:9])
crossarch = sys.argv[9] == "crossarch"
if crossarch:
    ca_mtl4, ca_mfx, ca_dlss_fg = sys.argv[10:13]
    mfx_on = ca_mfx != "0"
else:
    ca_mtl4, ca_mfx, ca_dlss_fg = "0", (sys.argv[10] if len(sys.argv) > 10 else "1"), "0"
    mfx_on = ca_mfx != "0"
native_dlss_fg_avail = crossarch and ca_mtl4 == "1" and ca_mfx == "1"
preset_stamp = os.path.join(pfx, ".sil-bo7-native-preset-v4")
legacy_v3 = os.path.join(pfx, ".sil-bo7-native-preset-v3")
had_v2 = not crossarch and os.path.isfile(os.path.join(pfx, ".sil-bo7-native-preset-v2"))
had_v3 = os.path.isfile(legacy_v3) and not os.path.islink(legacy_v3)
first = not os.path.lexists(preset_stamp) and not had_v3
upgrading_v3 = not os.path.lexists(preset_stamp) and had_v3
old = None
stamp_src = preset_stamp if (os.path.isfile(preset_stamp) and not os.path.islink(preset_stamp)) else (legacy_v3 if had_v3 else None)
legacy_v3_empty = False
if stamp_src is not None:
    # An empty stamp marks a migrated profile. Unknown stamps are also left alone.
    try:
        with open(stamp_src, encoding="utf-8", errors="replace") as f:
            stamp_txt = f.read().strip()
            if stamp_src == legacy_v3 and not stamp_txt:
                legacy_v3_empty = True
            old = re.fullmatch(r"res=\d+x\d+ mem_gb=(\d+) gpu_cores=(\d+) pcores=(\d+)"
                               r"(?: engine=crossarch)?(?: chip_gen=(\d+) gpu_tier=(\d+))?", stamp_txt)
    except OSError:
        pass

def hardware_defaults(memory, cores, tier):
    if memory > 36:
        texture, scale, world = "0", "0.750000", "High"
    elif memory > 20:
        texture, scale, world = "1", "0.600000", "High"
    elif memory <= 12:
        # 8-12 GB unified RAM safety tier: protect low-RAM Macs from swap/OOM cliffs.
        texture, scale, world = "2", ("0.450000" if crossarch else "0.350000"), "Low"
    else:
        texture, scale, world = "2", ("0.480000" if crossarch else "0.380000"), "Low"
    values = {
        "TextureQuality": texture, "VideoMemoryScaleMP": scale, "WorldStreamingQuality": world,
        "RendererWorkerCount": "8" if cores >= 12 else ("6" if cores >= 8 else "4"),
    }
    # Legacy v3 stamps have neither generation nor GPU tier. Do not guess them.
    if tier is None:
        return values
    if tier >= 3:
        dlss, model, terrain = "Maximum Quality", "High Quality", "High"
        shadow, vol, ao, particles = "Medium", "QUALITY_MEDIUM", "Low", "medium"
    elif tier == 2:
        dlss, model, terrain = "Balanced", "Medium Quality", "Medium"
        shadow, vol, ao, particles = "Low", "QUALITY_LOW", "Off", "low"
    else:
        dlss, model, terrain = "Maximum Performance", "Low Quality", ("Very Low" if crossarch else "Low")
        shadow, vol, ao, particles = "Very_Low", "QUALITY_LOW", "Off", "very low"
    values.update({
        "DLSSPerfModeMP": dlss, "ModelQuality": model, "TerrainQuality": terrain,
        "ShadowQuality": shadow, "VolumetricQuality": vol,
        "AmbientLightingQuality": ao, "ParticleQuality": particles,
    })
    if crossarch:
        fg = native_dlss_fg_avail and (ca_dlss_fg == "1" or (ca_dlss_fg == "auto" and tier >= 2))
        values.update({
            "DLSSFrameGeneration": "true" if fg else "false",
            "StaticSunshadowClipmapResolution": "512" if tier < 2 else "1024",
            "ReflectionProbeHalfResolution": "true" if tier < 2 else "false",
            "PersistentDamageLayer": "false" if tier < 2 else "true",
            "CorpseLimit": "5" if tier < 2 else "28",
        })
    return values

defaults = hardware_defaults(mem_gb, pcores, gpu_tier)
previous = {}
write_stamp = first or upgrading_v3
if old:
    prior = tuple(int(v) if v else None for v in old.groups())
    # Monitor changes never trigger a graphics reset. Upgrade old v3 metadata
    # even on the same machine, so future generation-only changes are detectable.
    hw_changed = prior != (mem_gb, gpu_cores, pcores, chip_gen, gpu_tier)
    write_stamp = write_stamp or hw_changed
    if hw_changed:
        previous = hardware_defaults(prior[0], prior[2], prior[4])

changes = [(k, defaults[k]) for k, v in previous.items() if defaults[k] != v]
expected_map = dict(previous)
if upgrading_v3:
    # Non-destructive v3 -> v4 upgrade: disable GPUUploadHeaps (proven in BO6/MW4)
    # and apply Reflex thermal menu/OOF caps ONLY when still at raw IW9 stock defaults.
    # Never alter MaxFpsInGame or custom user values.
    for k, old_v, new_v in (
        ("GPUUploadHeaps", "true", "false"),
        ("CapFps", "false", "true"),
        ("MaxFpsInMenu", "120", "60"),
        ("MaxFpsOutOfFocus", "30", "5"),
    ):
        if k not in expected_map:
            expected_map[k] = old_v
            changes.append((k, new_v))

aa_pref = "DLSS" if mfx_on else "SMAA"
preset_kv = [
    ("Resolution", f"{cfg_w}x{cfg_h}"),
    ("WindowWidth", str(cfg_w)),
    ("WindowHeight", str(cfg_h)),
    ("ResolutionMultiplier", "100"),
    ("DisplayMode", "Fullscreen borderless window"),
    ("PreferredDisplayMode", "Fullscreen borderless window"),
    ("VSync", "disabled"),
    ("AATechniquePreferredMP", aa_pref),
    ("DLSSModeMP", "DLSS"),
    ("DLSSSharpnessMP", "0.800000" if crossarch else "0.700000"),
    ("NvidiaReflex", "Enabled + boost" if crossarch else "Enabled"),
    ("CapFps", "true"),
    ("MaxFpsInMenu", "60"),
    ("MaxFpsOutOfFocus", "5"),
    ("TextureFilter", "aniso 16x"),
    ("SSRQuality", "Off"),
    ("ScreenSpaceShadowQuality", "Off"),
    ("WeatherGridVolumesQuality", "Off"),
    ("WaterCausticsMode", "Off"),
    ("DepthOfField@0", "false"),
    ("DepthOfField@1", "Off"),
    ("BloodLimit", "true"),
    ("ShowBrass", "false"),
    ("GPUUploadHeaps", "false"),
]
if crossarch:
    preset_kv += [
        ("VSyncInMenu", "disabled"), ("DLSSFrameGenerationmulti", "1"),
        ("FSRFrameInterpolation", "false"), ("SustainabilityMenuSceneResolution", "full"),
        ("EnableVelocityBasedBlur", "false"),
    ]

# Enforce the Metal lighting, crash, pacing and audio guards on every launch
# (including migrated profiles and Tier 2/3 Macs: ShaderQuality above Low can
# produce black operator/character shading under GPTK 4.0b4 Metal 4).
always_kv = [
    ("ShaderQuality", "Low"),
    ("Tessellation", "0_Off"),
    ("DxrMode@0", "Off"),
    ("DxrMode@1", "Off"),
    ("DisableHWChangeDetection", "true"),
    ("DynamicSceneResolution", "false"),
    ("VRS", "false"),
    ("HDR", "Off"),
    ("WindowsSonicEnable", "false"),
    ("AudioWantedChannelsNumber", "2"),
]
if not mfx_on:
    always_kv.append(("AATechniquePreferredMP", "SMAA"))
if not crossarch:
    always_kv += [("DLSSFrameGeneration", "false"), ("FSRFrameInterpolation", "false"), ("VSyncInMenu", "100%")]
elif not native_dlss_fg_avail or ca_dlss_fg == "0":
    always_kv.append(("DLSSFrameGeneration", "false"))
elif ca_dlss_fg == "1":
    always_kv.append(("DLSSFrameGeneration", "true"))
    always_kv.append(("DLSSFrameGenerationmulti", "1"))
    always_kv.append(("FSRFrameInterpolation", "false"))

http_stream_mb = "1024" if mem_gb <= 12 else ("2048" if mem_gb <= 20 else "4096")
# Profile audio & HTTP stream preset (applied once on fresh installs so Treyarch Mix / flat_cer
# doesn't bury 3D Zombies/explosion cues and HTTP texture cache stays bounded).
profile_preset_kv = [
    ("AudioMixPreset", "headphones"),
    ("ImmerseSpatialAudio", "false"),
    ("MonoSound", "false"),
    ("EffectsVolume", "1.000000"),
    ("VoiceVolume", "1.000000"),
    ("Volume", "1.000000"),
    ("HTTPStreamUsageLimit", "true"),
    ("HTTPStreamLimitMBytes", http_stream_mb),
]
profile_upgrade_kv = [
    ("ImmerseSpatialAudio", "false"),
    ("MonoSound", "false"),
    ("HTTPStreamUsageLimit", "true"),
    ("HTTPStreamLimitMBytes", http_stream_mb),
]
http_upgrade_expected = {"HTTPStreamUsageLimit": "false", "HTTPStreamLimitMBytes": "0"}
http_upgrade_kv = [("HTTPStreamUsageLimit", "true"), ("HTTPStreamLimitMBytes", http_stream_mb)]

# First-boot snapshot preserves Session 1 user edits while upgrading untouched stock defaults.
snap_path = os.path.join(pfx, ".sil-bo7-initial-v1.json")
snap_data = {}
if first and os.path.isfile(snap_path) and not os.path.islink(snap_path):
    try:
        with open(snap_path, encoding="utf-8") as f:
            snap_data = json.load(f)
    except (OSError, ValueError):
        snap_data = {}

def atomic_write(path, data):
    mode = stat.S_IMODE(os.stat(path).st_mode) if os.path.exists(path) else 0o600
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "wb") as f:
            os.fchmod(fd, mode)
            f.write(data)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)

def apply_pairs(text, pairs, expected=None):
    for k, v in pairs:
        if "@" in k:
            pat = re.compile(
                rf'^(\ufeff?[ \t]*{re.escape(k)}(?:;[^=\r\n]*)?[ \t]*=[ \t]*)'
                r'([^/\r\n]*?)(?=[ \t]*(?://[^\r\n]*)?\r?$)', re.MULTILINE)
        else:
            pat = re.compile(
                rf'^(\ufeff?[ \t]*{re.escape(k)}@\d+(?:;[^=\r\n]*)?[ \t]*=[ \t]*)'
                r'([^/\r\n]*?)(?=[ \t]*(?://[^\r\n]*)?\r?$)', re.MULTILINE)
        def _sub(m, _k=k, _v=v):
            if expected is not None:
                exp_val = expected.get(_k)
                if exp_val is None or m.group(2) != exp_val:
                    return m.group(0)
            return f"{m.group(1)}{_v}"
        text = pat.sub(_sub, text)
    return text

low_memory = mem_gb <= 16
vram_cap_str = defaults["VideoMemoryScaleMP"]
vram_cap_val = float(vram_cap_str)
vram_pat = re.compile(
    r'^(\ufeff?[ \t]*VideoMemoryScaleMP@\d+(?:;[^=\r\n]*)?[ \t]*=[ \t]*)'
    r'([0-9]+(?:\.[0-9]+)?)(?=[ \t]*(?://[^\r\n]*)?\r?$)', re.MULTILINE)

def clamp_low_mem_vram(text):
    if not low_memory:
        return text
    def _clamp(m):
        try:
            if float(m.group(2)) > vram_cap_val + 1e-6:
                return f"{m.group(1)}{vram_cap_str}"
        except ValueError:
            pass
        return m.group(0)
    return vram_pat.sub(_clamp, text)

cfg_files = glob.glob(os.path.join(pfx, "drive_c/users/*/AppData/Local/Activision/Call of Duty/players/s.1.0.cod25.txt*"))
touched_any = False
snap_gfx = snap_data.get("graphics") if isinstance(snap_data, dict) else None
for path in cfg_files:
    if os.path.islink(path) or not os.path.isfile(path) or not re.search(r"\.txt\d*$", path):
        continue
    try:
        orig = open(path, "rb").read().decode("utf-8", "surrogateescape")
    except OSError:
        continue
    txt = orig
    if first:
        first_pairs = preset_kv + list(defaults.items())
        if isinstance(snap_gfx, dict) and snap_gfx:
            txt = apply_pairs(txt, first_pairs, snap_gfx)
        else:
            txt = apply_pairs(txt, first_pairs)
    elif changes:
        txt = apply_pairs(txt, changes, expected_map)
    txt = apply_pairs(txt, always_kv)
    txt = clamp_low_mem_vram(txt)
    if txt != orig:
        atomic_write(path, txt.encode("utf-8", "surrogateescape"))
    touched_any = True

if first or upgrading_v3:
    profile_files = glob.glob(os.path.join(pfx, "drive_c/users/*/AppData/Local/Activision/Call of Duty/players/*/g.cod25.1.0.l.txt*"))
    snap_audio = snap_data.get("audio") if isinstance(snap_data, dict) else None
    for path in profile_files:
        if os.path.islink(path) or not os.path.isfile(path) or not re.search(r"\.txt\d*$", path):
            continue
        try:
            orig = open(path, "rb").read().decode("utf-8", "surrogateescape")
        except OSError:
            continue
        if first:
            p_kv = profile_upgrade_kv if had_v2 else profile_preset_kv
            if isinstance(snap_audio, dict) and snap_audio:
                txt = apply_pairs(orig, p_kv, snap_audio)
            else:
                txt = apply_pairs(orig, p_kv)
        else:
            txt = apply_pairs(orig, http_upgrade_kv, http_upgrade_expected)
        if txt != orig:
            atomic_write(path, txt.encode("utf-8", "surrogateescape"))

if write_stamp and touched_any and not os.path.islink(preset_stamp):
    if upgrading_v3 and legacy_v3_empty:
        atomic_write(preset_stamp, b"")
    else:
        engine = " engine=crossarch" if crossarch else ""
        atomic_write(
            preset_stamp,
            f"res={cfg_w}x{cfg_h} mem_gb={mem_gb} gpu_cores={gpu_cores} pcores={pcores}"
            f"{engine} chip_gen={chip_gen} gpu_tier={gpu_tier}\n".encode("utf-8"),
        )
    if os.path.isfile(snap_path) and not os.path.islink(snap_path):
        try:
            os.unlink(snap_path)
        except OSError:
            pass
PY
}

bo7_launch_native() {   # <bo7_dir> <cod25_root>
  local bo7_dir=$1 cod25_root=$2
  bo7_ensure_native_engine || die "Could not prepare Native Rosetta 2 + GPTK 4 engine."
  mkdir -p "$bo7_native_prefix" "$bo7_native_cache" "$bo7_logs"
  bo7_gptk4_warn_if_old "$(bo7_gptk4_installed_version)" "$home/logs/bo7-kronos.log" || true

  # Never leak Bridgeplay DYLD_INSERT_LIBRARIES or base engine CX_ROOT into BO7 native
  unset DYLD_INSERT_LIBRARIES SIL_REFLEX_EXE NOTPROTON_FRAMEGEN CX_ROOT

  export WINEPREFIX="$bo7_native_prefix"
  export WINELOADER="$bo7_native_engine/lib/wine/x86_64-unix/wine"
  export WINESERVER="$bo7_native_engine/bin/wineserver"
  export WINEDLLPATH="$bo7_native_engine/lib/wine"
  export WINEARCH=win64
  export WINEESYNC=1
  export WINEMSYNC=1
  export ROSETTA_ADVERTISE_AVX=1
  export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
  export GST_PLUGIN_SYSTEM_PATH_1_0="$bo7_native_engine/lib64/gstreamer-1.0"
  export GST_PLUGIN_PATH_1_0=""
  export GST_REGISTRY_1_0="$bo7_native_cache/gstreamer-registry.bin"
  export WINEDLLOVERRIDES="winemenubuilder.exe=d;dxdiag.exe=d;ci=n;xinput9_1_0=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,dxgi=b"
  export WINEDEBUG="${WINEDEBUG:--all}"
  export SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS="${SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS:-1}"
  if [ -z "${SDL_JOYSTICK_HIDAPI+x}" ]; then
    if /usr/bin/python3 -I -c 'import ctypes, sys; cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"); cg.CGPreflightListenEventAccess.restype = ctypes.c_bool; sys.exit(0 if cg.CGPreflightListenEventAccess() else 1)' 2>/dev/null; then
      export SDL_JOYSTICK_HIDAPI_PS4="${SDL_JOYSTICK_HIDAPI_PS4:-1}"
      export SDL_JOYSTICK_HIDAPI_PS4_RUMBLE="${SDL_JOYSTICK_HIDAPI_PS4_RUMBLE:-1}"
      export SDL_JOYSTICK_HIDAPI_PS5="${SDL_JOYSTICK_HIDAPI_PS5:-1}"
      export SDL_JOYSTICK_HIDAPI_PS5_RUMBLE="${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE:-1}"
      export SDL_JOYSTICK_HIDAPI_SWITCH="${SDL_JOYSTICK_HIDAPI_SWITCH:-1}"
    else
      export SDL_JOYSTICK_HIDAPI=0
    fi
  fi
  [ "${SDL_STICKS:-1}" != 0 ] && export SIL_BATCH_SDL_STICKS=1

  # 1. Initialize isolated Native Rosetta 2 Wine 11.0 prefix (first launch only)
  if [ ! -f "$bo7_native_prefix/system.reg" ] || [ ! -d "$bo7_native_prefix/drive_c/windows/system32" ]; then
    step "Preparing isolated Native Rosetta 2 prefix for Black Ops 7 (one-time setup)"
    WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$WINELOADER" wineboot --init < /dev/null > "$home/logs/bo7-native-wineboot.log" 2>&1 ||
      die "Failed to initialize Black Ops 7 native Wine prefix (see logs/bo7-native-wineboot.log)."
    "$WINESERVER" -w 2>/dev/null || true
  fi

  # Keep Documents prefix-local so macOS TCC never blocks BO7 configs
  local udir
  for udir in "$bo7_native_prefix/drive_c/users"/*; do
    [ -d "$udir" ] || continue
    case "${udir##*/}" in Public) continue ;; esac
    if [ -L "$udir/Documents" ]; then
      rm -f "$udir/Documents" && mkdir -p "$udir/Documents/Call of Duty/players"
    elif [ ! -d "$udir/Documents" ]; then
      mkdir -p "$udir/Documents/Call of Duty/players"
    fi
  done

  # 2. Install ci.dll + bcrypt.dll (SymCrypt NIST P-224/ECC curves) + GPTK 4 Windows DLLs into system32
  local sys32="$bo7_native_prefix/drive_c/windows/system32"
  mkdir -p "$sys32"
  local mod_name mod_src
  for mod_name in ci.dll bcrypt.dll; do
    mod_src="$kit/payload/bo7/native-wine/x86_64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    cmp -s "$mod_src" "$sys32/$mod_name" 2>/dev/null || cp -f "$mod_src" "$sys32/$mod_name"
  done
  local dll bn
  for dll in "$bo7_gptk4_dir/wine/x86_64-windows"/*.dll; do
    [ -f "$dll" ] || continue
    bn=$(basename "$dll")
    [ "$bn" = "nvngx-on-metalfx.dll" ] && continue
    cmp -s "$dll" "$sys32/$bn" 2>/dev/null || cp -f "$dll" "$sys32/$bn"
  done
  if [ -f "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" ]; then
    cmp -s "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/nvngx.dll" 2>/dev/null ||
      cp -f "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/nvngx.dll"
    cmp -s "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/_nvngx.dll" 2>/dev/null ||
      cp -f "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/_nvngx.dll"
  fi
  printf 'Echo is OFF\n' > "$bo7_native_prefix/drive_c/bo7-poke.on"

  # 3. Configure Wine Mac Driver (no RetinaMode / no CaptureDisplays / no gamma hijack),
  #    DllOverrides, Kronos GameDir, and 30 s TDR delay (cached by SHA-256).
  local win_cod25="Z:${cod25_root//\//\\}"
  local win_cod25_reg="${win_cod25//\\/\\\\}"
  local reg_file="$bo7_native_prefix/drive_c/bo7-native-setup.reg"
  cat > "$reg_file" <<REG
Windows Registry Editor Version 5.00

[HKEY_CURRENT_USER\Software\Wine\Mac Driver]
"AllowSetGamma"=dword:00000000
"CaptureDisplaysForFullscreen"="n"
"RetinaMode"="n"

[HKEY_CURRENT_USER\Software\Wine\DllOverrides]
"ci"="native"
"d3d10"="builtin"
"d3d11"="builtin"
"d3d12"="builtin"
"d3d12core"="builtin"
"dxgi"="builtin"
"nvapi64"="builtin"
"nvngx"="builtin"
"_nvngx"="builtin"

[HKEY_CURRENT_USER\Software\Kronos\Launcher]
"GameDir"="$win_cod25_reg"

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Control\GraphicsDrivers]
"HwSchMode"=dword:00000002
"TdrDelay"=dword:0000001e
"TdrDdiDelay"=dword:0000001e

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus]
"DisableHidraw"=dword:00000001
"Enable SDL"=dword:00000001
"Map Controllers"=dword:00000001

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/05c4]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/09cc]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0ba0]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0ce6]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0df2]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2006]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2007]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2008]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2009]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/200e]
"Hidraw"=dword:00000000
REG
  local native_reg_stamp="$bo7_native_prefix/.sil-bo7-native-reg-sig"
  local native_reg_prev
  native_reg_prev=$(cat "$native_reg_stamp" 2>/dev/null || true)
  sil_native_registry "$reg_file" "$native_reg_stamp" "bo7-native-wineboot.log"
  if [ "$(cat "$native_reg_stamp" 2>/dev/null || true)" != "$native_reg_prev" ]; then
    "$WINESERVER" -k 2>/dev/null || true
    "$WINESERVER" -w 2>/dev/null || true
  fi

  # 4. Hardware detection (Apple Silicon gen + GPU cores + RAM + P-cores) + display policy
  #    (NEVER 1280x720; ALWAYS auto-restore exact original display/HiDPI mode on exit!)
  local mem_gb gpu_cores pcores cpu_brand chip_gen gpu_weight gpu_score gpu_tier
  mem_gb=$(( $(sysctl -n hw.memsize 2>/dev/null || echo 17179869184) / 1073741824 ))
  case "$mem_gb" in ''|*[!0-9]*) mem_gb=16 ;; esac
  gpu_cores=$(ioreg -rd1 -c AGXAccelerator 2>/dev/null | awk -F= '/"gpu-core-count"/ {gsub(/[^0-9]/,"",$2); print $2; exit}')
  case "$gpu_cores" in ''|*[!0-9]*) gpu_cores=16 ;; esac
  pcores=$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || sysctl -n hw.physicalcpu 2>/dev/null || echo 8)
  case "$pcores" in ''|*[!0-9]*) pcores=8 ;; esac
  cpu_brand=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "Apple M1")
  chip_gen=$(printf '%s\n' "$cpu_brand" | sed -nE 's/.*Apple M([0-9]+).*/\1/p')
  case "$chip_gen" in ''|*[!0-9]*) chip_gen=1 ;; esac
  # Per-core GPU throughput weight (x10) across Apple Silicon generations:
  # M1=10, M2=12, M3=14 (Dynamic Caching), M4=16, M5+=19.
  if [ "$chip_gen" -ge 6 ]; then gpu_weight=22
  elif [ "$chip_gen" -eq 5 ]; then gpu_weight=19
  elif [ "$chip_gen" -eq 4 ]; then gpu_weight=16
  elif [ "$chip_gen" -eq 3 ]; then gpu_weight=14
  elif [ "$chip_gen" -eq 2 ]; then gpu_weight=12
  else gpu_weight=10; fi
  gpu_score=$(( gpu_cores * gpu_weight ))
  # Tier 1 (<240): M1/M2/M3/M4/M5 base, M1 Pro, M2 Pro -> 1080p, low latency, FG default OFF
  # Tier 2 (240..419): M1 Max, M2 Max 30c, M3 Pro 18c, M4 Pro, M5 Pro -> up to 1440p, Balanced/Medium
  # Tier 3 (>=420): M2 Max 38c, M3/M4/M5 Max & Ultra -> up to 1440p, Quality/High
  if [ "$gpu_score" -ge 420 ]; then gpu_tier=3
  elif [ "$gpu_score" -ge 240 ]; then gpu_tier=2
  else gpu_tier=1; fi

  local dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  if [ "$home" = "$HOME/Library/Application Support/Siliconium" ] &&
     [ -x "$dm_bin" ] && [ "$dm_bin" = "$kit/tools/displaymode" ]; then
    # Clear any stale hold from an earlier crash before reading desktop size
    if pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null; then sleep 0.2; fi
    env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
  fi
  local cur_w=1920 cur_h=1080 cur_hz=60
  if [ -x "$dm_bin" ]; then
    read -r cur_w cur_h cur_hz < <("$dm_bin" current 2>/dev/null || echo "1920 1080 60")
    case "$cur_w" in ''|*[!0-9]*) cur_w=1920 ;; esac
    case "$cur_h" in ''|*[!0-9]*) cur_h=1080 ;; esac
    case "$cur_hz" in ''|*[!0-9]*) cur_hz=60 ;; esac
  fi

  local eff_display_mode="${STEAM_BO7_DISPLAY_MODE:-${BO7_DISPLAY_MODE:-${DISPLAY_MODE:-1}}}"
  local target_res="" cfg_w="$cur_w" cfg_h="$cur_h"
  if [ -n "${BO7_RES:-}" ]; then
    target_res="$BO7_RES"
    if [ "$target_res" != "none" ]; then
      read -r cfg_w cfg_h <<< "$target_res"
    fi
  elif [ "$eff_display_mode" = 0 ]; then
    target_res="none"
  else
    # Keep user's exact logical resolution at 1x (never downscale to 720p; cap >1080p logical
    # displays to 1920x1080 on Tier 1 Macs and 2560x1440 on Tier 2/3 Macs: M3/M4/M5 Pro, Max, Ultra).
    if [ "$gpu_tier" -lt 2 ] && [ "$cur_w" -gt 1920 ]; then
      cfg_w=1920; cfg_h=1080
    elif [ "$gpu_tier" -ge 2 ] && [ "$cur_w" -gt 2560 ]; then
      cfg_w=2560; cfg_h=1440
    fi
    target_res="$cfg_w $cfg_h"
  fi

  # 5. Apply the shared hardware preset and per-engine stability guards.
  local nat_pre_mfx="${BO7_METALFX:-1}"
  if [ "$nat_pre_mfx" != "0" ] && ! bo7_has_metalfx_dll "x86_64-windows" "$bo7_gptk4_dir" "$sys32"; then
    nat_pre_mfx="0"
  fi
  bo7_tune_profiles "$bo7_native_prefix" "$cfg_w" "$cfg_h" "$mem_gb" "$gpu_cores" "$pcores" "$gpu_tier" "$chip_gen" native "$nat_pre_mfx" 2>/dev/null || true

  # 6. Switch display to 1x target resolution BEFORE wineserver boots, with TRIPLE-REDUNDANT
  #    HiDPI auto-restore on exit (normal quit, Cmd+Q, Stop, or crash).
  local randgrid_sys=""
  if [ -f "$bo7_dir/Randgrid.sys" ]; then
    randgrid_sys="$bo7_dir/Randgrid.sys"
  elif [ -f "$cod25_root/Randgrid.sys" ]; then
    randgrid_sys="$cod25_root/Randgrid.sys"
  fi

  local use_launcher=0
  if [ "${BO7_USE_LAUNCHER:-1}" = 1 ] || [ ! -f "$cod25_root/cod25-cod.exe" ] || [ ! -f "$cod25_root/XINPUT9_1_0.dll" ] || [ -z "$randgrid_sys" ]; then
    use_launcher=1
  fi

  find_cod25_pid() {
    ps -axo pid=,command= 2>/dev/null | awk '
      {
        low = tolower($0)
        if (low ~ /cod25-cod\.exe/ && low !~ /cmd\.exe|start\.exe|codcrashhandler|kronoslauncher|awk/) {
          print $1
          exit
        }
      }'
  }

  local dm_pid="" dm_watch_pid="" party_pid="" _bo7_nat_cleaned=0
  local gpctl="/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl"
  cleanup_native_display() {
    [ "$_bo7_nat_cleaned" = 1 ] && return 0
    _bo7_nat_cleaned=1
    unset DYLD_INSERT_LIBRARIES SIL_REFLEX_EXE
    [ -x "$gpctl" ] && "$gpctl" game-mode set auto >/dev/null 2>&1 || true
    if [ -n "${party_pid:-}" ]; then
      kill -TERM "$party_pid" 2>/dev/null || true
      wait "$party_pid" 2>/dev/null || true
      party_pid=""
    fi
    if [ -n "${dm_watch_pid:-}" ] && kill -0 "$dm_watch_pid" 2>/dev/null; then
      kill -TERM "$dm_watch_pid" 2>/dev/null || true
      wait "$dm_watch_pid" 2>/dev/null || true
    fi
    if [ -n "${dm_pid:-}" ] && kill -0 "$dm_pid" 2>/dev/null; then
      kill -TERM "$dm_pid" 2>/dev/null || true
      wait "$dm_pid" 2>/dev/null || true
    fi
    if [ -x "$dm_bin" ]; then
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
  }
  trap cleanup_native_display EXIT INT TERM

  if [ "$use_launcher" = 0 ] && [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" $target_res $$ >> "$home/logs/displaymode.log" 2>&1 &
    dm_pid=$!
    local _dm_i
    for _dm_i in $(seq 1 30); do
      if env -u DYLD_INSERT_LIBRARIES "$dm_bin" info 2>/dev/null | grep -q 'desktop_kind=1x'; then
        break
      fi
      sleep 0.1
    done
  elif [ "$use_launcher" = 1 ] && [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    # Keep desktop crisp HiDPI while Kronos Launcher UI is open, then switch to 1x target_res
    # once cod25-cod.exe appears and hold a SINGLE displaymode instance across any transient
    # bootstrapper/child cod25-cod.exe PIDs until ALL cod25-cod.exe processes have exited.
    (
      _dm_child=""
      _dm_sentinel=""
      _dm_stop_children() {
        [ -n "${_dm_sentinel:-}" ] && kill -TERM "$_dm_sentinel" 2>/dev/null || true
        [ -n "${_dm_child:-}" ] && kill -TERM "$_dm_child" 2>/dev/null || true
        [ -n "${_dm_child:-}" ] && wait "$_dm_child" 2>/dev/null || true
        [ -n "${_dm_sentinel:-}" ] && wait "$_dm_sentinel" 2>/dev/null || true
        exit 0
      }
      trap _dm_stop_children TERM INT
      while true; do
        _cod_pid=$(find_cod25_pid)
        if [ -n "$_cod_pid" ]; then
          # Sentinel stays alive while any cod25-cod.exe is running (5 consecutive empty polls = 1.5s grace
          # so bootstrapper -> game handoffs never trigger a premature restore/re-switch).
          (
            _gone=0
            while [ "$_gone" -lt 5 ]; do
              if [ -n "$(find_cod25_pid)" ]; then
                _gone=0
              else
                _gone=$((_gone + 1))
              fi
              sleep 0.3
            done
          ) &
          _dm_sentinel=$!
          env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" $target_res "$_dm_sentinel" >> "$home/logs/displaymode.log" 2>&1 &
          _dm_child=$!
          wait "$_dm_sentinel" 2>/dev/null || true
          _dm_sentinel=""
          wait "$_dm_child" 2>/dev/null || true
          _dm_child=""
          env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
        fi
        sleep 0.25
      done
    ) &
    dm_watch_pid=$!
  fi

  # 7. Start persistent wineserver & Randgrid kernel driver service (clean env, BEFORE FrameGen)
  # Wine parses a separate number as a positional argument, leaving -p unlimited.
  "$WINESERVER" -p60 2>/dev/null || true
  if [ -n "$randgrid_sys" ]; then
    local win_randgrid="Z:${randgrid_sys//\//\\}"
    if ! "$WINELOADER" sc query lumen_randgrid_sat >/dev/null 2>&1; then
      "$WINELOADER" sc create lumen_randgrid_sat type= kernel start= demand binPath= "$win_randgrid" >/dev/null 2>&1 || true
    else
      "$WINELOADER" sc config lumen_randgrid_sat binPath= "$win_randgrid" >/dev/null 2>&1 || true
    fi
    if ! "$WINELOADER" sc query lumen_randgrid_sat 2>/dev/null | grep -q "RUNNING"; then
      "$WINELOADER" sc start lumen_randgrid_sat >/dev/null 2>&1 || true
      sleep 1
    fi
  fi

  # 8. Export Apple GPTK 4 (Metal 4 on macOS 27+, Metal 3 on macOS 15-26 + MetalFX Temporal)
  #    + D3DMetal IR safety defaults + persistent per-config Metal shader cache.
  local mtl4_default="0"
  [ "$(bo7_macos_major)" -ge 27 ] && mtl4_default="1"
  local nat_mfx="${BO7_METALFX:-1}"
  if [ "$nat_mfx" != "0" ] && ! bo7_has_metalfx_dll "x86_64-windows" "$bo7_gptk4_dir" "$sys32"; then
    step "Warning: nvngx-on-metalfx.dll is missing from Apple GPTK 4 / system32; disabling MetalFX (D3DM_ENABLE_METALFX=0). Re-import GPTK 4.0b4+ to restore MetalFX."
    printf '%s Warning: nvngx-on-metalfx.dll missing from GPTK 4 (x86_64) / system32; degrading D3DM_ENABLE_METALFX=0\n' \
      "$(date +%FT%T)" >> "$home/logs/bo7-kronos.log"
    nat_mfx="0"
  fi
  local nan_default="0"
  [ "$chip_gen" -ge 2 ] && nan_default="1"
  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$bo7_gptk4_dir/external/libd3dshared.dylib"
  export D3DM_EXE_OVERRIDE="${BO7_D3DM_EXE_OVERRIDE:-KronosBO7-native-poc}"
  export D3DM_MTL4="${BO7_D3DM_MTL4:-$mtl4_default}"
  export D3DM_SUPPORT_DXR="${D3DM_SUPPORT_DXR:-0}"
  export D3DM_ENABLE_METALFX="$nat_mfx"
  export D3DM_NVNGX_PATH="C:\\windows\\system32"
  export D3DM_BOUNDS_CHECK="${BO7_D3DM_BOUNDS_CHECK:-1}"
  export D3DM_SAMPLE_NAN_TO_ZERO="${BO7_D3DM_SAMPLE_NAN_TO_ZERO:-$nan_default}"
  export D3DM_FLUSH_POS_INF_TO_NAN="${BO7_D3DM_FLUSH_POS_INF_TO_NAN:-$nan_default}"
  export D3DM_POSITION_INVARIANCE="${BO7_D3DM_POSITION_INVARIANCE:-0}"
  if [ "${BO7_AIR_DISCARD_NORETURN:-0}" != 0 ]; then export AIR_DISCARD_FRAGMENT_NORETURN="$BO7_AIR_DISCARD_NORETURN"; else unset AIR_DISCARD_FRAGMENT_NORETURN; fi
  if [ "${BO7_METALFE_REASSOCIATE:-0}" != 0 ]; then export METALFE_EARLY_REASSOCIATE="$BO7_METALFE_REASSOCIATE"; else unset METALFE_EARLY_REASSOCIATE; fi
  if [ "${BO7_AGX3_HOIST:-0}" != 0 ]; then export LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF="$BO7_AGX3_HOIST"; else unset LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF; fi
  local nat_cache_tag="mtl${D3DM_MTL4}.bc${D3DM_BOUNDS_CHECK}"
  if [ "$D3DM_SAMPLE_NAN_TO_ZERO" != "0" ] || [ "$D3DM_FLUSH_POS_INF_TO_NAN" != "0" ]; then
    nat_cache_tag="${nat_cache_tag}.nan1"
  fi
  if [ -n "${AIR_DISCARD_FRAGMENT_NORETURN:-}${METALFE_EARLY_REASSOCIATE:-}${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-}" ]; then
    nat_cache_tag="${nat_cache_tag}.opt1"
  fi
  local bo7_os_build=""
  if [ "${BO7_OS_BUILD+x}" = x ]; then
    bo7_os_build="$BO7_OS_BUILD"
  else
    bo7_os_build=$(/usr/sbin/sysctl -n kern.osversion 2>/dev/null || true)
  fi
  bo7_os_build=$(printf '%s' "$bo7_os_build" | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9')
  if [ -n "$bo7_os_build" ]; then
    nat_cache_tag="${nat_cache_tag}.os${bo7_os_build}"
  fi
  export DIRHELPER_USER_DIR_SUFFIX="${BO7_CACHE_SUFFIX:-io.siliconium.bo7.rosetta.${nat_cache_tag}}"
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${BO7_HUD:-0}}"
  [ -x "$gpctl" ] && "$gpctl" game-mode set on >/dev/null 2>&1 || true

  # Default Bridgeplay 2x FrameGen OFF on Tier 1 Macs (M1/M2 base/Pro where sub-30 FPS
  # adds +50 ms latency & fast-motion skips); ON on Tier 2/3 Macs (M3/M4/M5 Pro, Max, Ultra).
  local fg_default="0"
  [ "$gpu_tier" -ge 2 ] && fg_default="2"
  local fg_mode="${BO7_FRAMEGEN:-$fg_default}"
  local fg_dylib="$kit/payload/bo7/libbo7-framegen-x86_64.dylib"
  local audio_dylib="$kit/payload/bo7/libbo7-rosetta-audio-x86_64.dylib"
  local reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-x86_64.dylib"
  local audio_insert=""
  if [ "${BO7_ROSETTA_AUDIO_FIX:-1}" != "0" ] && [ -f "$audio_dylib" ]; then
    audio_insert="$audio_dylib"
  fi
  local fg_label="OFF"
  if [ "$fg_mode" != "0" ] && [ "$fg_mode" != "off" ] && [ -f "$fg_dylib" ]; then
    unset D3DM_MAX_FPS SIL_REFLEX_EXE
    export DYLD_INSERT_LIBRARIES="${fg_dylib}${audio_insert:+:$audio_insert}"
    export NOTPROTON_FRAMEGEN="$fg_mode"
    export NOTPROTON_FRAMEGEN_EXE="cod25-cod.exe"
    export NOTPROTON_FRAMEGEN_ENGINE="${BO7_FG_ENGINE:-own}"
    local fg_default_quality="performance"
    [ "$gpu_tier" -ge 2 ] && fg_default_quality="balanced"
    export NOTPROTON_FRAMEGEN_QUALITY="${BO7_FG_QUALITY:-$fg_default_quality}"
    export NOTPROTON_FRAMEGEN_UI="${BO7_FG_UI:-1}"
    export NOTPROTON_FRAMEGEN_FALLBACK="${BO7_FG_FALLBACK:-1}"
    fg_label="${fg_mode}x/${NOTPROTON_FRAMEGEN_ENGINE}/${NOTPROTON_FRAMEGEN_QUALITY}"
  else
    local bo7_dyld="$audio_insert"
    if [ "${BO7_REFLEX_SLEEP:-1}" != "0" ] && [ "${SIL_REFLEX_SLEEP:-1}" != "0" ] && [ -f "$reflex_dylib" ]; then
      bo7_dyld="${bo7_dyld:+${bo7_dyld}:}$reflex_dylib"
      export SIL_REFLEX_EXE="cod25-cod.exe"
    else
      unset SIL_REFLEX_EXE
    fi
    if [ -n "$bo7_dyld" ]; then
      export DYLD_INSERT_LIBRARIES="$bo7_dyld"
    else
      unset DYLD_INSERT_LIBRARIES
    fi
    unset NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
    local eff_maxfps="${BO7_MAX_FPS:-${STEAM_BO7_MAXFPS:-${MAXFPS:-}}}"
    if [[ "$eff_maxfps" =~ ^[1-9][0-9]*$ ]]; then
      export D3DM_MAX_FPS="$eff_maxfps"
    else
      unset D3DM_MAX_FPS
    fi
  fi

  local session_log="$bo7_logs/$(date +%Y%m%dT%H%M%S)-native-$$.log"
  local bo7_log="$home/logs/bo7-kronos.log"
  local gptk4_ver
  gptk4_ver=$(bo7_gptk4_installed_version)
  printf '%s\n' "--- $(date) Black Ops 7 [Native Rosetta 2 + Wine 11.0 + Apple GPTK 4 (${gptk4_ver}) + Bridgeplay FG=${fg_label}] dir=$bo7_dir cod25=$cod25_root res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p metalfx=${D3DM_ENABLE_METALFX} launcher=${use_launcher}" >> "$bo7_log"
  printf 'session log: %s\n' "$session_log" >> "$bo7_log"

  local rc=0
  if [ "$use_launcher" = 1 ]; then
    step "Opening Kronos Launcher (Native Rosetta 2 + GPTK 4 + Bridgeplay ${fg_label})…"
    rm -f "$cod25_root/__cod25-cod" "$bo7_dir/__cod25-cod"
    cd "$bo7_dir" || exit 1
    # Observe only normal Kronos Play. The helper is optional, read-only and
    # outside the updater's game tree. Never pass the game overlays to it.
    local monitor="$kit/payload/bo7/party-check"
    if [ "${BO7_PARTY_LOG:-1}" = 1 ] && [ ! -e "$home/bo7-party.off" ] && [ -x "$monitor" ]; then
      env -u DYLD_INSERT_LIBRARIES -u SIL_REFLEX_EXE -u NOTPROTON_FRAMEGEN "$monitor" \
        -game "$cod25_root" -parent "$$" -wine-log "$session_log" \
        -out "$bo7_logs/party" -gptk "$gptk4_ver" </dev/null >>"$bo7_log" 2>&1 &
      party_pid=$!
    fi
    "$WINELOADER" "Z:${bo7_dir//\//\\}\\KronosLauncher.exe" > "$session_log" 2>&1 || rc=$?
    # If Kronos Launcher exits while cod25-cod.exe is still launching or running, keep
    # Randgrid, wineserver, and the displaymode watcher alive until the game finishes.
    local _wait_i=0 _live_cod=""
    while true; do
      _live_cod=$(ps -axo pid=,command= 2>/dev/null | awk '
        {
          low = tolower($0)
          if (low ~ /cod25-cod\.exe/ && low !~ /codcrashhandler|kronoslauncher|awk/) {
            print $1
            exit
          }
        }')
      if [ -n "$_live_cod" ]; then
        _wait_i=1
        sleep 1
      elif [ "$_wait_i" = 0 ]; then
        _wait_i=1
        sleep 0.5
      else
        break
      fi
    done
  else
    step "Launching Black Ops 7 (Native Rosetta 2 + GPTK 4 + Bridgeplay ${fg_mode}x)…"
    rm -f "$cod25_root/__cod25-cod" "$bo7_dir/__cod25-cod"
    cd "$cod25_root" || exit 1
    "$WINELOADER" "Z:${cod25_root//\//\\}\\cod25-cod.exe" hdeyguxs3zaumvlgvybm2vyc > "$session_log" 2>&1 || rc=$?
  fi

  # 9. Restore HiDPI display & Game Mode BEFORE stopping Randgrid & persistent wineserver
  unset DYLD_INSERT_LIBRARIES SIL_REFLEX_EXE NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
  cleanup_native_display
  WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe=d;dxdiag.exe=d;ci=n" \
    "$WINELOADER" sc stop lumen_randgrid_sat </dev/null >/dev/null 2>&1 || true
  sleep 0.2
  "$WINESERVER" -k 2>/dev/null || true
  trap - EXIT INT TERM

  # Exit codes 0, 137 (Command-Q SIGKILL), and 143 (Siliconium Stop SIGTERM) are clean exits
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 137 ] && [ "$rc" -ne 143 ]; then
    die "Black Ops 7 exited unexpectedly (code $rc). See logs/bo7-kronos/$(basename "$session_log")."
  fi
  return 0
}

bo7_launch_crossarch() {   # <bo7_dir> <cod25_root>
  local bo7_dir=$1 cod25_root=$2
  bo7_ensure_crossarch_engine || die "Could not prepare Native ARM64 CrossArchitecture + GPTK 4 engine."
  . "$kit/tools/native-wine.sh" || die "Missing native Wine helpers."
  mkdir -p "$bo7_crossarch_prefix" "$bo7_crossarch_cache" "$bo7_logs"
  bo7_gptk4_warn_if_old "$(bo7_gptk4_installed_version)" "$home/logs/bo7-kronos.log" || true

  # Never leak Rosetta FrameGen, Rosetta audio shim, or base engine CX_ROOT into ARM64 CrossArch
  unset DYLD_INSERT_LIBRARIES SIL_REFLEX_EXE NOTPROTON_FRAMEGEN CX_ROOT WINELOADER ROSETTA_ADVERTISE_AVX

  local wine_bin="$bo7_crossarch_engine/bin/wine"
  export PATH="$bo7_crossarch_engine/bin:$PATH"
  export WINEPREFIX="$bo7_crossarch_prefix"
  export WINESERVER="$bo7_crossarch_engine/bin/wineserver"
  export WINEDLLPATH="$bo7_crossarch_engine/lib/wine"
  export WINEARCH=win64
  export WINEESYNC=1
  export WINEMSYNC=1
  export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
  export GST_REGISTRY_1_0="$bo7_crossarch_cache/gstreamer-registry.bin"
  export WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n;xinput9_1_0=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,dxgi=b"
  export WINEDEBUG="${WINEDEBUG:--all}"
  export SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS="${SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS:-1}"
  if [ -z "${SDL_JOYSTICK_HIDAPI+x}" ]; then
    if /usr/bin/python3 -I -c 'import ctypes, sys; cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"); cg.CGPreflightListenEventAccess.restype = ctypes.c_bool; sys.exit(0 if cg.CGPreflightListenEventAccess() else 1)' 2>/dev/null; then
      export SDL_JOYSTICK_HIDAPI_PS4="${SDL_JOYSTICK_HIDAPI_PS4:-1}"
      export SDL_JOYSTICK_HIDAPI_PS4_RUMBLE="${SDL_JOYSTICK_HIDAPI_PS4_RUMBLE:-1}"
      export SDL_JOYSTICK_HIDAPI_PS5="${SDL_JOYSTICK_HIDAPI_PS5:-1}"
      export SDL_JOYSTICK_HIDAPI_PS5_RUMBLE="${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE:-1}"
      export SDL_JOYSTICK_HIDAPI_SWITCH="${SDL_JOYSTICK_HIDAPI_SWITCH:-1}"
    else
      export SDL_JOYSTICK_HIDAPI=0
    fi
  fi

  # 1. Initialize isolated Native ARM64 CrossArchitecture prefix (first launch only).
  #    Never pre-start wineserver -p* ahead of wineboot --init on an empty prefix:
  #    doing so causes services.exe to fail with ERROR_DIRECTORY (267) and drop
  #    PlugPlay/winebus/winehid. Run with WINEMSYNC=0 WINEESYNC=0 + wineserver -w.
  [ -f "$kit/tools/crossarch-prefix.sh" ] && . "$kit/tools/crossarch-prefix.sh"
  local prefix_fresh=0
  if [ ! -f "$bo7_crossarch_prefix/system.reg" ] || [ ! -d "$bo7_crossarch_prefix/drive_c/windows/system32" ]; then
    prefix_fresh=1
    step "Preparing isolated Native ARM64 CrossArchitecture prefix for Black Ops 7 (one-time setup)"
    bo7_stop_wineserver "$WINESERVER"
    WINEMSYNC=0 WINEESYNC=0 WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$wine_bin" wineboot --init < /dev/null > "$home/logs/bo7-crossarch-wineboot.log" 2>&1 || {
      bo7_stop_wineserver "$WINESERVER"
      die "Failed to initialize Black Ops 7 CrossArchitecture Wine prefix (see logs/bo7-crossarch-wineboot.log)."
    }
    "$WINESERVER" -w < /dev/null >> "$home/logs/bo7-crossarch-wineboot.log" 2>&1 || true
  fi

  # Keep Documents prefix-local so macOS TCC never blocks BO7 configs, and seamlessly migrate
  # any existing BO7 players/ settings from prefix-bo7-native on first CrossArch launch.
  local udir ubase src_players dst_players
  for udir in "$bo7_crossarch_prefix/drive_c/users"/*; do
    [ -d "$udir" ] || continue
    ubase="${udir##*/}"
    case "$ubase" in Public) continue ;; esac
    if [ -L "$udir/Documents" ]; then
      rm -f "$udir/Documents" && mkdir -p "$udir/Documents/Call of Duty/players"
    elif [ ! -d "$udir/Documents" ]; then
      mkdir -p "$udir/Documents/Call of Duty/players"
    fi
    src_players="$bo7_native_prefix/drive_c/users/$ubase/AppData/Local/Activision/Call of Duty/players"
    dst_players="$udir/AppData/Local/Activision/Call of Duty/players"
    if [ -d "$src_players" ] && [ ! -f "$dst_players/s.1.0.cod25.txt0" ]; then
      mkdir -p "$dst_players"
      /usr/bin/ditto "$src_players" "$dst_players" 2>/dev/null || true
      # Preserve migrated user graphics settings verbatim (mark preset as already applied)
      [ -f "$dst_players/s.1.0.cod25.txt0" ] && touch "$bo7_crossarch_prefix/.sil-bo7-native-preset-v3" 2>/dev/null || true
    fi
  done

  # 2. Keep patched ARM64EC Wine modules, controller drivers, and GPTK 4 ARM64 Windows DLLs
  #    synchronized atomically in system32 (symlink-safe).
  local sys32="$bo7_crossarch_prefix/drive_c/windows/system32"
  local syswow64="$bo7_crossarch_prefix/drive_c/windows/syswow64"
  [ ! -L "$bo7_crossarch_prefix/drive_c/windows" ] && [ ! -L "$sys32" ] && [ ! -L "$sys32/drivers" ] ||
    die "Unsafe Black Ops 7 Wine prefix layout."
  mkdir -p "$sys32" "$sys32/drivers"
  local mod_name mod_src
  for mod_name in ci.dll bcrypt.dll winedevice-ec.exe winedevice.exe services.exe ntoskrnl.exe ntdll.dll kernelbase.dll kernel32.dll win32u.dll winemac.drv; do
    mod_src="$bo7_crossarch_engine/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    (bo7_sync_module "$mod_src" "$sys32/$mod_name") ||
      die "Could not synchronize $mod_name in Black Ops 7's ARM64 prefix."
  done
  for mod_name in winebus.sys winehid.sys hidclass.sys hidparse.sys; do
    mod_src="$bo7_crossarch_engine/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    (bo7_sync_module "$mod_src" "$sys32/drivers/$mod_name") ||
      die "Could not synchronize drivers/$mod_name in Black Ops 7's ARM64 prefix."
  done
  if [ -d "$syswow64" ] && [ ! -L "$syswow64" ] && [ -f "$bo7_crossarch_engine/lib/wine/i386-windows/bcrypt.dll" ]; then
    (bo7_sync_module "$bo7_crossarch_engine/lib/wine/i386-windows/bcrypt.dll" "$syswow64/bcrypt.dll") ||
      die "Could not synchronize 32-bit bcrypt.dll in Black Ops 7's ARM64 prefix."
  fi
  local dll bn
  for dll in "$bo7_gptk4_dir/wine/aarch64-windows"/*.dll; do
    [ -f "$dll" ] || continue
    bn=$(basename "$dll")
    [ "$bn" = "nvngx-on-metalfx.dll" ] && continue
    (bo7_sync_module "$dll" "$sys32/$bn") ||
      die "Could not synchronize $bn in Black Ops 7's ARM64 prefix."
  done
  if [ -f "$bo7_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" ]; then
    for bn in nvngx.dll _nvngx.dll; do
      (bo7_sync_module "$bo7_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$sys32/$bn") ||
        die "Could not synchronize $bn in Black Ops 7's ARM64 prefix."
    done
  fi
  printf 'Echo is OFF\n' > "$bo7_crossarch_prefix/drive_c/bo7-poke.on"

  # 3. Configure CrossArchitecture translator registration (Wow64\amd64 -> libcrossarchitecture.dll),
  #    Windows 10 22H2 build, Wine Mac Driver, DllOverrides, Kronos GameDir, and 30 s TDR delay (cached by SHA-256).
  local win_cod25="Z:${cod25_root//\//\\}"
  local win_cod25_reg="${win_cod25//\\/\\\\}"
  local reg_file="$bo7_crossarch_prefix/drive_c/bo7-crossarch-setup.reg"
  cat > "$reg_file" <<REG
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\Software\Microsoft\Wow64\amd64]
@="libcrossarchitecture.dll"

[HKEY_LOCAL_MACHINE\Software\Microsoft\Windows NT\CurrentVersion]
"CurrentBuild"="19045"
"CurrentBuildNumber"="19045"

[HKEY_CURRENT_USER\Software\Wine\Mac Driver]
"AllowSetGamma"=dword:00000000
"CaptureDisplaysForFullscreen"="n"
"RetinaMode"="n"

[HKEY_CURRENT_USER\Software\Wine\DllOverrides]
"ci"="native"
"d3d10"="builtin"
"d3d11"="builtin"
"d3d12"="builtin"
"d3d12core"="builtin"
"dxgi"="builtin"
"nvapi64"="builtin"
"nvngx"="builtin"
"_nvngx"="builtin"

[HKEY_CURRENT_USER\Software\Kronos\Launcher]
"GameDir"="$win_cod25_reg"

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Control\GraphicsDrivers]
"HwSchMode"=dword:00000002
"TdrDelay"=dword:0000001e
"TdrDdiDelay"=dword:0000001e

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus]
"DisableHidraw"=dword:00000001
"Enable SDL"=dword:00000001
"Map Controllers"=dword:00000001

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/05c4]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/09cc]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0ba0]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0ce6]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0df2]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2006]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2007]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2008]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2009]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/200e]
"Hidraw"=dword:00000000
REG
  local ca_reg_sig ca_reg_stamp="$bo7_crossarch_prefix/.sil-bo7-ca-reg-sig" ca_reg_rc
  if [ "$prefix_fresh" = 0 ] && declare -F sil_ca_prefix_needs_service_repair >/dev/null 2>&1 &&
     sil_ca_prefix_needs_service_repair "$bo7_crossarch_prefix"; then
    step "Repairing Black Ops 7 Wine controller services (keeps saves and settings)"
    sil_ca_repair_prefix_services "$bo7_crossarch_prefix" "$wine_bin" "$WINESERVER" "$home/logs/bo7-crossarch-wineboot.log" "$ca_reg_stamp" ||
      die "Failed to repair Black Ops 7 Wine controller services (see logs/bo7-crossarch-wineboot.log)."
  fi
  ca_reg_sig=$(sil_digest_files "$reg_file" "$bo7_crossarch_engine/lib/wine/aarch64-unix/ntdll.so") ||
    die "Could not verify CrossArchitecture Wine setup files."
  if [ "$(cat "$ca_reg_stamp" 2>/dev/null || true)" != "$ca_reg_sig" ]; then
    bo7_stop_wineserver "$WINESERVER"
    bo7_start_crossarch_wineserver
    WINEDEBUG="-all,+err" "$wine_bin" regedit "C:\\${reg_file##*/}" </dev/null >>"$home/logs/bo7-crossarch-wineboot.log" 2>&1 || {
      ca_reg_rc=$?
      rm -f "$reg_file"
      bo7_stop_wineserver "$WINESERVER"
      die "CrossArchitecture Wine registry setup failed (exit $ca_reg_rc). See logs/bo7-crossarch-wineboot.log."
    }
    printf '%s\n' "$ca_reg_sig" > "$ca_reg_stamp" || die "Could not save CrossArchitecture Wine setup status."
    bo7_stop_wineserver "$WINESERVER"
  fi
  rm -f "$reg_file"

  # 4. Hardware detection (Apple Silicon gen + GPU cores + RAM + P-cores) + display policy
  local mem_gb gpu_cores pcores cpu_brand chip_gen gpu_weight gpu_score gpu_tier
  mem_gb=$(( $(sysctl -n hw.memsize 2>/dev/null || echo 17179869184) / 1073741824 ))
  case "$mem_gb" in ''|*[!0-9]*) mem_gb=16 ;; esac
  gpu_cores=$(ioreg -rd1 -c AGXAccelerator 2>/dev/null | awk -F= '/"gpu-core-count"/ {gsub(/[^0-9]/,"",$2); print $2; exit}')
  case "$gpu_cores" in ''|*[!0-9]*) gpu_cores=16 ;; esac
  pcores=$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || sysctl -n hw.physicalcpu 2>/dev/null || echo 8)
  case "$pcores" in ''|*[!0-9]*) pcores=8 ;; esac
  cpu_brand=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "Apple M1")
  chip_gen=$(printf '%s\n' "$cpu_brand" | sed -nE 's/.*Apple M([0-9]+).*/\1/p')
  case "$chip_gen" in ''|*[!0-9]*) chip_gen=1 ;; esac
  if [ "$chip_gen" -ge 6 ]; then gpu_weight=22
  elif [ "$chip_gen" -eq 5 ]; then gpu_weight=19
  elif [ "$chip_gen" -eq 4 ]; then gpu_weight=16
  elif [ "$chip_gen" -eq 3 ]; then gpu_weight=14
  elif [ "$chip_gen" -eq 2 ]; then gpu_weight=12
  else gpu_weight=10; fi
  gpu_score=$(( gpu_cores * gpu_weight ))
  if [ "$gpu_score" -ge 420 ]; then gpu_tier=3
  elif [ "$gpu_score" -ge 240 ]; then gpu_tier=2
  else gpu_tier=1; fi

  local dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  if [ "$home" = "$HOME/Library/Application Support/Siliconium" ] &&
     [ -x "$dm_bin" ] && [ "$dm_bin" = "$kit/tools/displaymode" ]; then
    if pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null; then sleep 0.2; fi
    env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
  fi
  local cur_w=1920 cur_h=1080 cur_hz=60
  if [ -x "$dm_bin" ]; then
    read -r cur_w cur_h cur_hz < <("$dm_bin" current 2>/dev/null || echo "1920 1080 60")
    case "$cur_w" in ''|*[!0-9]*) cur_w=1920 ;; esac
    case "$cur_h" in ''|*[!0-9]*) cur_h=1080 ;; esac
    case "$cur_hz" in ''|*[!0-9]*) cur_hz=60 ;; esac
  fi

  local eff_display_mode="${STEAM_BO7_DISPLAY_MODE:-${BO7_DISPLAY_MODE:-${DISPLAY_MODE:-1}}}"
  local target_res="" cfg_w="$cur_w" cfg_h="$cur_h"
  if [ -n "${BO7_RES:-}" ]; then
    target_res="$BO7_RES"
    if [ "$target_res" != "none" ]; then
      read -r cfg_w cfg_h <<< "$target_res"
    fi
  elif [ "$eff_display_mode" = 0 ]; then
    target_res="none"
  else
    if [ "$gpu_tier" -lt 2 ] && [ "$cur_w" -gt 1920 ]; then
      cfg_w=1920; cfg_h=1080
    elif [ "$gpu_tier" -ge 2 ] && [ "$cur_w" -gt 2560 ]; then
      cfg_w=2560; cfg_h=1440
    fi
    target_res="$cfg_w $cfg_h"
  fi

  # 5. Apply the shared hardware preset and per-engine stability guards.
  local ca_mtl4="${BO7_D3DM_MTL4:-1}" ca_mfx="${BO7_METALFX:-1}" ca_dlss_fg="${BO7_DLSS_FG:-auto}"
  if [ "$ca_mfx" != "0" ] && ! bo7_has_metalfx_dll "aarch64-windows" "$bo7_gptk4_dir" "$sys32"; then
    step "Warning: nvngx-on-metalfx.dll is missing from Apple GPTK 4 / system32; disabling MetalFX (D3DM_ENABLE_METALFX=0). Re-import GPTK 4.0b4+ to restore MetalFX."
    printf '%s Warning: nvngx-on-metalfx.dll missing from GPTK 4 (aarch64) / system32; degrading D3DM_ENABLE_METALFX=0\n' \
      "$(date +%FT%T)" >> "$home/logs/bo7-kronos.log"
    ca_mfx="0"
  fi
  bo7_tune_profiles "$bo7_crossarch_prefix" "$cfg_w" "$cfg_h" "$mem_gb" "$gpu_cores" "$pcores" "$gpu_tier" "$chip_gen" crossarch \
    "$ca_mtl4" "$ca_mfx" "$ca_dlss_fg" 2>/dev/null || true

  # 6. Display mode hold + HiDPI & Game Mode guaranteed restore on exit
  local randgrid_sys=""
  if [ -f "$bo7_dir/Randgrid.sys" ]; then
    randgrid_sys="$bo7_dir/Randgrid.sys"
  elif [ -f "$cod25_root/Randgrid.sys" ]; then
    randgrid_sys="$cod25_root/Randgrid.sys"
  fi

  local use_launcher=0
  if [ "${BO7_USE_LAUNCHER:-1}" = 1 ] || [ ! -f "$cod25_root/cod25-cod.exe" ] || [ ! -f "$cod25_root/XINPUT9_1_0.dll" ] || [ -z "$randgrid_sys" ]; then
    use_launcher=1
  fi

  find_cod25_pid() {
    ps -axo pid=,command= 2>/dev/null | awk '
      {
        low = tolower($0)
        if (low ~ /cod25-cod\.exe/ && low !~ /cmd\.exe|start\.exe|codcrashhandler|kronoslauncher|awk/) {
          print $1
          exit
        }
      }'
  }

  local dm_pid="" dm_watch_pid="" party_pid="" _bo7_ca_cleaned=0
  local gpctl="/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl"
  cleanup_ca_display() {
    [ "$_bo7_ca_cleaned" = 1 ] && return 0
    _bo7_ca_cleaned=1
    unset DYLD_INSERT_LIBRARIES SIL_REFLEX_EXE
    [ -x "$gpctl" ] && "$gpctl" game-mode set auto >/dev/null 2>&1 || true
    if [ -n "${party_pid:-}" ]; then
      kill -TERM "$party_pid" 2>/dev/null || true
      wait "$party_pid" 2>/dev/null || true
      party_pid=""
    fi
    if [ -n "${dm_watch_pid:-}" ] && kill -0 "$dm_watch_pid" 2>/dev/null; then
      kill -TERM "$dm_watch_pid" 2>/dev/null || true
      wait "$dm_watch_pid" 2>/dev/null || true
    fi
    if [ -n "${dm_pid:-}" ] && kill -0 "$dm_pid" 2>/dev/null; then
      kill -TERM "$dm_pid" 2>/dev/null || true
      wait "$dm_pid" 2>/dev/null || true
    fi
    if [ -x "$dm_bin" ]; then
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
  }
  trap cleanup_ca_display EXIT INT TERM

  if [ "$use_launcher" = 0 ] && [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" $target_res $$ >> "$home/logs/displaymode.log" 2>&1 &
    dm_pid=$!
    local _dm_i
    for _dm_i in $(seq 1 30); do
      if env -u DYLD_INSERT_LIBRARIES "$dm_bin" info 2>/dev/null | grep -q 'desktop_kind=1x'; then
        break
      fi
      sleep 0.1
    done
  elif [ "$use_launcher" = 1 ] && [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    (
      _dm_child=""
      _dm_sentinel=""
      _dm_stop_children() {
        [ -n "${_dm_sentinel:-}" ] && kill -TERM "$_dm_sentinel" 2>/dev/null || true
        [ -n "${_dm_child:-}" ] && kill -TERM "$_dm_child" 2>/dev/null || true
        [ -n "${_dm_child:-}" ] && wait "$_dm_child" 2>/dev/null || true
        [ -n "${_dm_sentinel:-}" ] && wait "$_dm_sentinel" 2>/dev/null || true
        exit 0
      }
      trap _dm_stop_children TERM INT
      while true; do
        _cod_pid=$(find_cod25_pid)
        if [ -n "$_cod_pid" ]; then
          (
            _gone=0
            while [ "$_gone" -lt 5 ]; do
              if [ -n "$(find_cod25_pid)" ]; then
                _gone=0
              else
                _gone=$((_gone + 1))
              fi
              sleep 0.3
            done
          ) &
          _dm_sentinel=$!
          env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" $target_res "$_dm_sentinel" >> "$home/logs/displaymode.log" 2>&1 &
          _dm_child=$!
          wait "$_dm_sentinel" 2>/dev/null || true
          _dm_sentinel=""
          wait "$_dm_child" 2>/dev/null || true
          _dm_child=""
          env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
        fi
        sleep 0.25
      done
    ) &
    dm_watch_pid=$!
  fi

  # 7. Start persistent ARM64 wineserver with the msync mach_vm_map recovery shim
  #    & Randgrid kernel driver service (hosted via winedevice-ec.exe)
  bo7_stop_wineserver "$WINESERVER"
  bo7_start_crossarch_wineserver
  if [ -n "$randgrid_sys" ]; then
    local win_randgrid="Z:${randgrid_sys//\//\\}"
    if ! bo7_service_ready "$wine_bin" lumen_randgrid_sat "$win_randgrid"; then
      printf '%s WARNING: Black Ops 7 Randgrid service lumen_randgrid_sat did not confirm RUNNING before launch.\n' \
        "$(date +%FT%T)" >> "$home/logs/bo7-kronos.log" 2>/dev/null || true
    fi
  fi

  # 8. Export Apple GPTK 4 (Metal 4 + MetalFX Temporal) + D3DMetal IR safety defaults
  #    + persistent per-config Metal shader cache + macOS Game Mode.
  #    - D3DM_BOUNDS_CHECK=1 avoids OOB GPU corruption/faults across all Apple Silicon GPUs.
  #    - On M2+ (Apple8+, matching D3DMCompiler's 0x3f0 IRCompilerEnableShaderDetection=1
  #      threshold), keep Apple's NaN/Inf guards on by default to prevent black-character
  #      lighting artifacts and shader faults; M1 (Apple7) keeps spill defaults (0).
  #    - Keep the three experimental LLVM/AIR overrides unset by default (opt-in via BO7_*=1)
  #      because AGX3 hoisting/reassociation can miscompile lighting shaders on newer GPUs.
  local nan_default="0"
  [ "$chip_gen" -ge 2 ] && nan_default="1"
  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$bo7_crossarch_engine/lib/external/libd3dshared.dylib"
  export D3DM_EXE_OVERRIDE="${BO7_D3DM_EXE_OVERRIDE:-KronosBO7-native-poc}"
  export D3DM_MTL4="$ca_mtl4"
  export D3DM_SUPPORT_DXR="${D3DM_SUPPORT_DXR:-0}"
  export D3DM_ENABLE_METALFX="$ca_mfx"
  export D3DM_NVNGX_PATH="C:\\windows\\system32"
  export D3DM_BOUNDS_CHECK="${BO7_D3DM_BOUNDS_CHECK:-1}"
  export D3DM_SAMPLE_NAN_TO_ZERO="${BO7_D3DM_SAMPLE_NAN_TO_ZERO:-$nan_default}"
  export D3DM_FLUSH_POS_INF_TO_NAN="${BO7_D3DM_FLUSH_POS_INF_TO_NAN:-$nan_default}"
  export D3DM_POSITION_INVARIANCE="${BO7_D3DM_POSITION_INVARIANCE:-0}"
  if [ "${BO7_AIR_DISCARD_NORETURN:-0}" != 0 ]; then export AIR_DISCARD_FRAGMENT_NORETURN="$BO7_AIR_DISCARD_NORETURN"; else unset AIR_DISCARD_FRAGMENT_NORETURN; fi
  if [ "${BO7_METALFE_REASSOCIATE:-0}" != 0 ]; then export METALFE_EARLY_REASSOCIATE="$BO7_METALFE_REASSOCIATE"; else unset METALFE_EARLY_REASSOCIATE; fi
  if [ "${BO7_AGX3_HOIST:-0}" != 0 ]; then export LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF="$BO7_AGX3_HOIST"; else unset LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF; fi
  local ca_cache_tag="mtl${D3DM_MTL4}.bc${D3DM_BOUNDS_CHECK}"
  if [ "$D3DM_SAMPLE_NAN_TO_ZERO" != "0" ] || [ "$D3DM_FLUSH_POS_INF_TO_NAN" != "0" ]; then
    ca_cache_tag="${ca_cache_tag}.nan1"
  fi
  if [ -n "${AIR_DISCARD_FRAGMENT_NORETURN:-}${METALFE_EARLY_REASSOCIATE:-}${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-}" ]; then
    ca_cache_tag="${ca_cache_tag}.opt1"
  fi
  local bo7_os_build=""
  if [ "${BO7_OS_BUILD+x}" = x ]; then
    bo7_os_build="$BO7_OS_BUILD"
  else
    bo7_os_build=$(/usr/sbin/sysctl -n kern.osversion 2>/dev/null || true)
  fi
  bo7_os_build=$(printf '%s' "$bo7_os_build" | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9')
  if [ -n "$bo7_os_build" ]; then
    ca_cache_tag="${ca_cache_tag}.os${bo7_os_build}"
  fi
  export DIRHELPER_USER_DIR_SUFFIX="${BO7_CACHE_SUFFIX:-io.siliconium.bo7.crossarch.${ca_cache_tag}}"
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${BO7_HUD:-0}}"
  if [ "$ca_dlss_fg" = "1" ] || { [ "$ca_dlss_fg" = "auto" ] && [ "$gpu_tier" -ge 2 ] && [ "$D3DM_MTL4" = "1" ] && [ "$D3DM_ENABLE_METALFX" = "1" ]; }; then
    export WINE_METAL_MAX_DRAWABLES="${BO7_MAX_DRAWABLES:-3}"
  else
    export WINE_METAL_MAX_DRAWABLES="${BO7_MAX_DRAWABLES:-2}"
  fi
  [ -x "$gpctl" ] && "$gpctl" game-mode set on >/dev/null 2>&1 || true

  # Bind BO7's bundled x86_64 MSVC CRT DLLs for KronosLauncher/cod25-cod under ARM64EC CrossArch
  local crt_ov="${win_cod25}\\vcruntime140,${win_cod25}\\vcruntime140_1,${win_cod25}\\msvcp140,${win_cod25}\\concrt140=n,b"
  export WINEDLLOVERRIDES="${WINEDLLOVERRIDES};${crt_ov}"

  # CrossArch uses Apple's native Metal 4 MTL4FXFrameInterpolator (BO7_DLSS_FG)
  # instead of the Rosetta Bridgeplay optical-flow overlay (BO7_FRAMEGEN), avoiding
  # framebufferOnly=NO copy overhead and double frame generation. Keep Bridgeplay
  # opt-in only via BO7_CROSSARCH_BRIDGEPLAY for explicit testing.
  local fg_mode="${BO7_CROSSARCH_BRIDGEPLAY:-0}"
  local fg_dylib="$kit/payload/bo7/libbo7-framegen-arm64.dylib"
  local reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
  local fg_label="OFF"
  if [ "$fg_mode" != "0" ] && [ "$fg_mode" != "off" ] && [ -f "$fg_dylib" ]; then
    unset D3DM_MAX_FPS SIL_REFLEX_EXE
    export DYLD_INSERT_LIBRARIES="$fg_dylib"
    export NOTPROTON_FRAMEGEN="$fg_mode"
    export NOTPROTON_FRAMEGEN_EXE="cod25-cod.exe"
    export NOTPROTON_FRAMEGEN_ENGINE="${BO7_FG_ENGINE:-own}"
    local fg_default_quality="performance"
    [ "$gpu_tier" -ge 2 ] && fg_default_quality="balanced"
    export NOTPROTON_FRAMEGEN_QUALITY="${BO7_FG_QUALITY:-$fg_default_quality}"
    export NOTPROTON_FRAMEGEN_UI="${BO7_FG_UI:-1}"
    export NOTPROTON_FRAMEGEN_FALLBACK="${BO7_FG_FALLBACK:-1}"
    fg_label="${fg_mode}x/${NOTPROTON_FRAMEGEN_ENGINE}/${NOTPROTON_FRAMEGEN_QUALITY}"
  else
    if [ "${BO7_REFLEX_SLEEP:-1}" != "0" ] && [ "${SIL_REFLEX_SLEEP:-1}" != "0" ] && [ -f "$reflex_dylib" ]; then
      export DYLD_INSERT_LIBRARIES="$reflex_dylib"
      export SIL_REFLEX_EXE="cod25-cod.exe"
    else
      unset DYLD_INSERT_LIBRARIES SIL_REFLEX_EXE
    fi
    unset NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
    local eff_maxfps="${BO7_MAX_FPS:-${STEAM_BO7_MAXFPS:-${MAXFPS:-}}}"
    if [[ "$eff_maxfps" =~ ^[1-9][0-9]*$ ]]; then
      export D3DM_MAX_FPS="$eff_maxfps"
    else
      unset D3DM_MAX_FPS
    fi
  fi

  local session_log="$bo7_logs/$(date +%Y%m%dT%H%M%S)-crossarch-$$.log"
  local bo7_log="$home/logs/bo7-kronos.log"
  local gptk4_ver
  gptk4_ver=$(bo7_gptk4_installed_version)
  local mtl_ver=3
  [ "$D3DM_MTL4" = 1 ] && mtl_ver=4
  printf '%s\n' "--- $(date) Black Ops 7 [Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 (${gptk4_ver}) + Metal ${mtl_ver} + DLSS_FG=${ca_dlss_fg} + Bridgeplay=${fg_label}] dir=$bo7_dir cod25=$cod25_root res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p metalfx=${D3DM_ENABLE_METALFX} mtl4=${D3DM_MTL4} bounds=${D3DM_BOUNDS_CHECK} nan=${D3DM_SAMPLE_NAN_TO_ZERO},${D3DM_FLUSH_POS_INF_TO_NAN} llvm=${AIR_DISCARD_FRAGMENT_NORETURN:-0},${METALFE_EARLY_REASSOCIATE:-0},${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-0} cache=${DIRHELPER_USER_DIR_SUFFIX} launcher=${use_launcher}" >> "$bo7_log"
  printf 'session log: %s\n' "$session_log" >> "$bo7_log"

  bo7_snapshot_fresh_defaults "$bo7_crossarch_prefix" "$$" &
  local rc=0 bo7_attempt=1
  if [ "$use_launcher" = 1 ]; then
    step "Opening Kronos Launcher (Native ARM64 CrossArchitecture + GPTK 4 Metal 4 + FG=${fg_label})…"
    rm -f "$cod25_root/__cod25-cod" "$bo7_dir/__cod25-cod"
    cd "$bo7_dir" || exit 1
    local monitor="$kit/payload/bo7/party-check"
    if [ "${BO7_PARTY_LOG:-1}" = 1 ] && [ ! -e "$home/bo7-party.off" ] && [ -x "$monitor" ]; then
      env -u DYLD_INSERT_LIBRARIES -u SIL_REFLEX_EXE -u NOTPROTON_FRAMEGEN "$monitor" \
        -game "$cod25_root" -parent "$$" -wine-log "$session_log" \
        -out "$bo7_logs/party" -gptk "$gptk4_ver" </dev/null >>"$bo7_log" 2>&1 &
      party_pid=$!
    fi
    while :; do
      rc=0
      "$wine_bin" "Z:${bo7_dir//\//\\}\\KronosLauncher.exe" > "$session_log" 2>&1 || rc=$?
      local _wait_i=0 _live_cod=""
      while true; do
        _live_cod=$(ps -axo pid=,command= 2>/dev/null | awk '
          {
            low = tolower($0)
            if (low ~ /cod25-cod\.exe/ && low !~ /codcrashhandler|kronoslauncher|awk/) {
              print $1
              exit
            }
          }')
        if [ -n "$_live_cod" ]; then
          _wait_i=1
          sleep 1
        elif [ "$_wait_i" = 0 ]; then
          _wait_i=1
          sleep 0.5
        else
          break
        fi
      done
      if [ "$bo7_attempt" = 1 ] && [ "$rc" = 134 ] && bo7_pre_metal_ca_abort "$session_log"; then
        step "Black Ops 7 hit a pre-Metal CrossArchitecture abort (exit 134). Retrying once…"
        printf 'pre-Metal CrossArchitecture abort (exit 134); retrying once\n' >> "$bo7_log"
        bo7_attempt=2
        sleep 1
        continue
      fi
      break
    done
  else
    step "Launching Black Ops 7 (Native ARM64 CrossArchitecture + GPTK 4 Metal 4)…"
    cd "$cod25_root" || exit 1
    while :; do
      rc=0
      rm -f "$cod25_root/__cod25-cod" "$bo7_dir/__cod25-cod"
      "$wine_bin" "Z:${cod25_root//\//\\}\\cod25-cod.exe" hdeyguxs3zaumvlgvybm2vyc > "$session_log" 2>&1 || rc=$?
      if [ "$bo7_attempt" = 1 ] && [ "$rc" = 134 ] && bo7_pre_metal_ca_abort "$session_log"; then
        step "Black Ops 7 hit a pre-Metal CrossArchitecture abort (exit 134). Retrying once…"
        printf 'pre-Metal CrossArchitecture abort (exit 134); retrying once\n' >> "$bo7_log"
        bo7_attempt=2
        sleep 1
        continue
      fi
      break
    done
  fi

  # 9. Restore HiDPI & Game Mode BEFORE stopping Randgrid & persistent ARM64 wineserver
  unset DYLD_INSERT_LIBRARIES SIL_REFLEX_EXE NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
  cleanup_ca_display
  WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
    "$wine_bin" sc stop lumen_randgrid_sat </dev/null >/dev/null 2>&1 || true
  sleep 0.2
  bo7_stop_wineserver "$WINESERVER"
  trap - EXIT INT TERM

  if [ "$rc" -ne 0 ] && [ "$rc" -ne 137 ] && [ "$rc" -ne 143 ]; then
    die "Black Ops 7 exited unexpectedly (code $rc). See logs/bo7-kronos/$(basename "$session_log")."
  fi
  return 0
}

case "${1:-}" in
status)
  dir=$(bo7_resolve_dir 2>/dev/null || true)
  def_dir=$(bo7_default_install_dir)
  cached_user=$(/usr/bin/python3 -I -c '
import sys
sys.path.insert(0, sys.argv[1])
import importlib.util
spec = importlib.util.spec_from_file_location("bo7depot", sys.argv[2])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
print(mod.detect_cached_username(sys.argv[3]))
' "$kit/tools" "$kit/tools/bo7-depot.py" "$bo7_dd_xdg" 2>/dev/null || true)
  has_token=no
  [ -n "$cached_user" ] && has_token=yes
  if [ -z "$cached_user" ]; then
    cached_user=$(bo7_detect_steam_login_user)
  fi

  gptk4_state=missing
  gptk4_ver=""
  if [ -n "$(bo7_gptk4_bin)" ]; then
    gptk4_state=installed
    gptk4_ver=$(bo7_gptk4_installed_version)
  fi
  ca_state=missing
  if bo7_has_gptk4_crossarch; then
    ca_state=installed
  fi
  bo7_active_engine=$(bo7_resolve_engine)

  /usr/bin/python3 -I - "$dir" "$def_dir" "$cached_user" "$has_token" "$bo7_dd_bin" "$gptk4_state" "$gptk4_ver" "$ca_state" "$bo7_active_engine" <<'PY'
import json, os, sys

install_dir, def_dir, cached_user, has_token, dd_bin, gptk4_state, gptk4_ver, ca_state, bo7_active_engine = sys.argv[1:10]

packs_done = set()
langs_done = []
installed = False
gamedir = ""

if install_dir and os.path.isdir(install_dir):
    pack_file = os.path.join(install_dir, ".siliconium-bo7-packs.json")
    if os.path.isfile(pack_file):
        try:
            st = json.load(open(pack_file, "r", encoding="utf-8"))
            packs_done = set(st.get("packs", []))
            langs_done = list(st.get("languages", []))
            if packs_done or st.get("depots"):
                installed = True
        except Exception:
            pass
    cod25 = os.path.join(install_dir, "cod25")
    if os.path.isdir(cod25):
        gamedir = cod25
        # Consider installed if cod25 has game files (e.g. user located an existing BO7 folder)
        try:
            entries = [e for e in os.listdir(cod25) if not e.startswith(".")]
            if entries:
                installed = True
        except OSError:
            pass
    elif os.path.isfile(os.path.join(install_dir, "cod25-cod.exe")):
        gamedir = install_dir
        installed = True
    elif os.path.isdir(os.path.join(install_dir, "main")) and os.path.isdir(os.path.join(install_dir, "Data")):
        gamedir = install_dir
        installed = True

core_order = [("Campaign", "campaign"), ("Multiplayer", "multiplayer"), ("Zombies", "zombies"), ("Warzone", "warzone")]
everything = ("everything" in packs_done) or all(k in packs_done for _, k in core_order)
# If user located an existing folder without .siliconium-bo7-packs.json, don't fake individual pack flags
parts_str = ",".join(f"{label}:{'installed' if k in packs_done else 'missing'}" for label, k in core_order)

print(f"state={'installed' if installed else 'missing'}")
print(f"folder={install_dir}")
print(f"gamedir={gamedir}")
print(f"everything={'yes' if everything else 'no'}")
print(f"packs={parts_str}")
print(f"langs={','.join(langs_done)}")
print(f"cached_user={cached_user}")
print(f"has_saved_token={has_token}")
print(f"depot_downloader={'installed' if os.path.isfile(dd_bin) else 'missing'}")
print(f"kronos_wine=missing")
print(f"gptk4={gptk4_state}")
print(f"gptk4_version={gptk4_ver}")
print(f"crossarch={ca_state}")
print(f"engine={bo7_active_engine}")
print(f"graphics=d3dmetal")
print(f"default_dir={def_dir}")
PY
  ;;

gptk-status)
  if [ -n "$(bo7_gptk4_bin)" ]; then
    printf 'gptk4=installed\n'
    printf 'gptk4_version=%s\n' "$(bo7_gptk4_installed_version)"
    printf 'gptk4_path=%s\n' "$bo7_gptk4_fw"
    if bo7_has_gptk4_crossarch; then printf 'crossarch=installed\n'; else printf 'crossarch=missing\n'; fi
    printf 'engine=%s\n' "$(bo7_resolve_engine)"
  else
    printf 'gptk4=missing\n'
    printf 'gptk4_version=\n'
    printf 'gptk4_path=%s\n' "$bo7_gptk4_fw"
    printf 'crossarch=missing\n'
    printf 'engine=rosetta\n'
  fi
  ;;

gptk-import)
  bo7_import_gptk4 "${2:-}"
  ;;

gptk-remove)
  rm -rf "$bo7_gptk4_dir"
  step "Removed locally imported Apple GPTK 4 framework"
  ;;

download)
  pack=${2:-}
  target_dir=${3:-}
  [ -n "$pack" ] || die "missing pack name (everything|campaign|multiplayer|zombies|warzone|lang:<key>)"
  [ -n "$target_dir" ] || target_dir=$(bo7_default_install_dir)
  shift 3 || shift $#

  mkdir -p "$target_dir" || die "Cannot create folder \"$target_dir\". Check permissions and try again."
  bo7_ensure_depotdownloader || die "Could not prepare Kronos Depot Downloader."
  bo7_save_setting "BO7_DIR" "$target_dir"
  bo7_ensure_launcher_exe "$target_dir"

  exec /usr/bin/python3 -I "$kit/tools/bo7-depot.py" \
    --dd "$bo7_dd_bin" \
    --pack "$pack" \
    --dir "$target_dir" \
    --work-dir "$bo7_dd_dir" \
    --xdg-data "$bo7_dd_xdg" \
    "$@"
  ;;

locate)
  target_dir=${2:-}
  [ -n "$target_dir" ] && [ -d "$target_dir" ] || die "Choose an existing Black Ops 7 folder."
  target_dir=$(cd -P -- "$target_dir" 2>/dev/null && pwd -P) || target_dir=${target_dir%/}
  # If the user selected the inner cod25/ folder directly and its parent looks like the BO7 root, link parent
  if [ "$(basename -- "$target_dir")" = "cod25" ] && [ -f "$(dirname -- "$target_dir")/KronosLauncher.exe" ]; then
    target_dir=$(dirname -- "$target_dir")
  fi
  if [ ! -d "$target_dir/cod25" ] && [ ! -f "$target_dir/cod25-cod.exe" ] && [ ! -f "$target_dir/KronosLauncher.exe" ] && [ ! -f "$target_dir/.siliconium-bo7-packs.json" ]; then
    die "That folder does not look like a Black Ops 7 installation (expected a cod25/ subfolder or cod25-cod.exe)."
  fi
  bo7_save_setting "BO7_DIR" "$target_dir"
  bo7_ensure_launcher_exe "$target_dir"
  step "Linked Black Ops 7 folder: $target_dir"
  ;;

clear-auth)
  rm -rf "$bo7_dd_xdg"
  mkdir -p "$bo7_dd_xdg" && chmod 700 "$bo7_dd_xdg"
  step "Cleared saved Depot Downloader Steam login"
  ;;

stop)
  bo7_stop
  ;;

launch)
  bo7_dir=$(bo7_resolve_dir 2>/dev/null || true)
  [ -n "$bo7_dir" ] && [ -d "$bo7_dir" ] ||
    die "Black Ops 7 is not downloaded yet. Click Download on Black Ops 7 in Steam Library first."

  bo7_ensure_launcher_exe "$bo7_dir"
  [ -f "$bo7_dir/KronosLauncher.exe" ] || die "KronosLauncher.exe is missing from $bo7_dir."

  # Shared pre-launch checks (sparse cleanup, Carry-Forward guard, shader cache)
  /usr/bin/python3 -I "$kit/tools/bo7-depot.py" --dir "$bo7_dir" --cleanup-sparse 2>/dev/null || true
  # If Warzone (wz25.xpak) is not installed, KronosLauncher greys out the Carry-Forward
  # toggle in its UI but leaves stale "carryForward": true in cod25/kronos/settings.json,
  # causing XINPUT9_1_0.dll to force-load global_stream_cfwd_mp and crash Zombies with
  # DEV ERROR 0x4456CDC6. Only touch it when wz25.xpak is absent; Warzone/Everything
  # installs keep full user control of Carry-Forward.
  /usr/bin/python3 -I - "$bo7_dir" <<'PY' 2>/dev/null || true
import json, os, sys
bo7_dir = sys.argv[1]
cod25 = os.path.join(bo7_dir, "cod25")
if not os.path.isdir(cod25):
    cod25 = bo7_dir
wz_xpak = os.path.join(cod25, "wz25.xpak")
has_wz = False
try:
    st = os.stat(wz_xpak)
    has_wz = (st.st_size > 0 and st.st_blocks > 0)
except OSError:
    has_wz = False
cfg_path = os.path.join(cod25, "kronos", "settings.json")
if not has_wz and os.path.isfile(cfg_path):
    with open(cfg_path, "r", encoding="utf-8") as f:
        data = json.load(f)
    game = data.setdefault("game", {})
    changed = False
    if game.get("carryForward") is not False:
        game["carryForward"] = False
        changed = True
    if game.get("bo6Operators") is True:
        game["bo6Operators"] = False
        changed = True
    if changed:
        tmp = cfg_path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=4)
            f.write("\n")
        os.replace(tmp, cfg_path)
PY

  cod25_root="$bo7_dir"
  [ -d "$bo7_dir/cod25" ] && cod25_root="$bo7_dir/cod25"

  # Prefer Native ARM64 CrossArchitecture + Optimized Wine 12 + Metal 4 on macOS 27+ when
  # CrossArchitecture.framework is imported from GPTK 4; automatically fall back to Native
  # Rosetta 2 + Wine 11.0 + GPTK 4 on macOS 15-26 or when BO7_ENGINE=rosetta is chosen.
  active_engine=$(bo7_resolve_engine)
  if [ "$active_engine" = "crossarch" ]; then
    bo7_sync_shadercache_dir "$cod25_root" "d3dmetal-crossarch"
    bo7_launch_crossarch "$bo7_dir" "$cod25_root"
    exit $?
  fi

  bo7_has_gptk4_native ||
    die "Apple Game Porting Toolkit 4 (D3DMetal 4) is required for Call of Duty: Black Ops 7. Click Setup GPTK 4 on the Black Ops 7 row or in Settings to import your Apple Developer GPTK 4 .dmg."

  bo7_sync_shadercache_dir "$cod25_root" "d3dmetal"
  bo7_launch_native "$bo7_dir" "$cod25_root"
  exit $?
  ;;

*)
  die "usage: bo7-kronos.sh status | download <pack> <dir> [...] | locate <dir> | clear-auth | gptk-status | gptk-import <path> | gptk-remove | launch | stop"
  ;;
esac
