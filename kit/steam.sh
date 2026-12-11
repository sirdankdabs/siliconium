#!/bin/bash
# Siliconium: Steam for Windows, in its own Wine prefix (prefix-steam), apart
# from the other games. The player signs in with their account and downloads
# their Call of Duty games there; Steam starts the games it runs (and checks
# their licenses), and the Plutonium / IW4X / offline games can use the
# folders it downloads.
#
#   steam.sh status            steam=installed|missing  signedin=yes|no  running=yes|no
#   steam.sh library           one line per game in the catalog:
#                              <id>|<state>|<folder>|<part>:<state>,...|<DLC installed>|<tool>:<state>,...|<owned>|<progress>
#                              state: installed|downloading|missing; owned: yes|no|unknown
#                              progress (when downloading): <bytes_down>:<bytes_total>:<bytes_staged>:<bytes_to_stage>:<phase>
#                              (from Steam's local appcache/packageinfo.vdf & appmanifest_*.acf)
#   steam.sh setup             creates prefix-steam, installs Steam for Windows
#                              (Valve's installer) and opens it to sign in
#   steam.sh open              opens Steam's window (sign in, downloads)
#   steam.sh storage           lists Steam libraries (built-in + external drives):
#                              <win_path>|<mac_path>|<label>|<connected>|<fstype>|<free_bytes>|<total_bytes>|<builtin>|<external>
#   steam.sh drives            lists mounted external drives & their Wine letters:
#                              <letter>|<mountpoint>|<name>|<fstype>|<free_bytes>|<total_bytes>
#   steam.sh add-library <dir> maps a drive/folder into Wine and adds it to Steam
#   steam.sh remove-library <win_path>  removes an extra library from Steam (keeps files)
#   steam.sh download <id>     opens Steam's install dialog for a catalog game
#                              (each of its Steam apps: campaign, multiplayer…)
#   steam.sh cancel-download <id>  cancels an in-progress / queued Steam download
#                              for a catalog game (removes its downloading cache
#                              and incomplete manifest)
#   steam.sh download-all      the same for every catalog game not downloaded yet
#   steam.sh download-tool <id>  the same for a game's tools (Black Ops III:
#                              Mod Tools), never part of download / download-all
#   steam.sh store <id>        opens the game's store page in Steam
#   steam.sh sync-ownership    restarts Steam silently with a fresh packageinfo.vdf
#   steam.sh start             starts Steam in the background if it isn't open
#   steam.sh wait              waits (up to 3 minutes) until Steam is signed in
#   steam.sh gamedir <appid>   an app's folder (empty if not installed)
#   steam.sh state <appid>     installed|downloading|missing
#   steam.sh launch <appid>    asks Steam to start an app
#
# Progress lines start with "==> "; errors with "ERROR: ".
set -uo pipefail
kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/tools/migrate.sh"   # an install of the previous name
. "$kit/tools/external-drives.sh"
engine="$home/engine"
export WINEPREFIX="$home/prefix-steam" WINEMSYNC=1 WINEDEBUG=${WINEDEBUG:--all} CX_ROOT="$engine"
export WINEDLLOVERRIDES="${WINEDLLOVERRIDES:-mscoree,mshtml,winemenubuilder.exe=}"
# Steam stays open in the background: its Wine server runs through a link
# outside the engine folder, so the app doesn't count it as a game running
mkdir -p "$home/campaign" "$home/logs"
ln -sfn "$engine/bin/wineserver" "$home/campaign/wineserver"
export WINESERVER="$home/campaign/wineserver"
wine="$engine/lib/wine/x86_64-unix/wine"
steamdir="$WINEPREFIX/drive_c/Program Files (x86)/Steam"
downloads="$home/downloads"
step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# The catalog: <id> <Steam apps, the main one first>. The main app is the one
# whose folder the game uses; the others (multiplayer, zombies) install into
# the same folder and are downloaded with it when the account owns them.
catalog() {
  cat <<'EOF'
cod1 2620:Game
uo 2640:Game
cod2 2630:Game
cod4 7940:Game
waw 10090:Game
mw2 10180:Campaign 10190:Multiplayer
mw3 42680:Campaign 42690:Multiplayer
bo1 42700:Campaign 42710:Multiplayer
bo2 202970:Campaign 202990:Multiplayer 212910:Zombies
ghosts 209160:Campaign 209170:Multiplayer
aw 209650:Campaign 209660:Multiplayer
bo3 311210:Game
iw 292730:Game
mwr 393080:Campaign 393100:Multiplayer
wwii 476600:Campaign 476620:Multiplayer
EOF
}
# a game's Steam apps (numbers only), the main one first
apps_of() { catalog | awk -v id="$1" '$1 == id { for (i = 2; i <= NF; i++) { split($i, a, ":"); printf "%s ", a[1] } }'; }
# A game's Steam tools: apps made for creating content, not for playing (Black
# Ops III's Mod Tools: Radiant, the map compiler and linker, installed into
# the game's own folder). Never part of Download / Download all / Download the
# rest: each is downloaded only from its own button (download-tool).
tools() {
  cat <<'EOF'
bo3 455130:ModTools
EOF
}
tool_of() { tools | awk -v id="$1" '$1 == id { split($2, a, ":"); print a[1] }'; }

# signed in now: Steam's latest connection state is "Logged On"
signed_in() {
  grep -oE '^\[[^]]+\] \[[A-Za-z ]+,' "$steamdir/logs/connection_log.txt" 2>/dev/null | tail -1 | grep -q 'Logged On'
}
running() { pgrep -f 'Program Files \(x86\)\\Steam\\[Ss]team\.exe' >/dev/null 2>&1; }

# Steam's libraries: its own folder and any other the player added (on C:,
# external drives D:/E:/..., or Z:\Volumes\...)
libraries() {
  local lib mac vdf
  { printf '%s\n' 'C:\Program Files (x86)\Steam'
    for vdf in "$steamdir/config/libraryfolders.vdf" "$steamdir/steamapps/libraryfolders.vdf"; do
      [ -f "$vdf" ] || continue
      /usr/bin/sed -n -E 's/^[[:space:]]*"path"[[:space:]]*"(.*)"/\1/p' "$vdf" 2>/dev/null
    done
  } | while IFS= read -r lib; do
    [ -n "$lib" ] || continue
    mac=$(sil_ext_win_to_mac "$WINEPREFIX" "$lib") || continue
    [ -n "$mac" ] && printf '%s\n' "$mac"
  done | /usr/bin/awk '!seen[$0]++'
}
# An app's manifest: the library holding it
manifest() {
  local lib
  while IFS= read -r lib; do
    [ -f "$lib/steamapps/appmanifest_$1.acf" ] && { echo "$lib/steamapps/appmanifest_$1.acf"; return; }
  done < <(libraries)
}
gamedir() {
  local m dir
  m=$(manifest "$1"); [ -n "$m" ] || return 0
  dir=$(sed -n -E 's/^[[:space:]]*"installdir"[[:space:]]*"(.*)"/\1/p' "$m")
  [ -n "$dir" ] && [ -d "$(dirname "$m")/common/$dir" ] && echo "$(dirname "$m")/common/$dir"
}
# StateFlags 4 = fully installed (other values: downloading, update needed…).
# Installed also takes the game's files: Steam keeps the manifest (StateFlags 4)
# of a game whose files were deleted, and Steam Cloud puts its saves back in
# its folder (players/), so an .exe in the folder (or one level down: the Mod
# Tools' are in bin/). Without one the app is missing again (request_download).
# A part that shares its folder with another (Modern Warfare 2/3: campaign and
# multiplayer are two apps in one folder) is installed only with its own
# executable (tools/steam-games.sh), not with the other part's.
app_exe_table=
app_exes() {
  [ -n "$app_exe_table" ] || app_exe_table=$(sed -n -E 's/.*s_exe=([^ ]+) +s_app=([0-9]+) .*/\2 \1/p' "$kit/tools/steam-games.sh" 2>/dev/null)
  awk -v a="$1" '$1 == a {print $2}' <<< "$app_exe_table" | sort -u
}
app_state() {
  local m flags dir exes e lib bt bts
  m=$(manifest "$1"); [ -n "$m" ] || { echo missing; return; }
  flags=$(sed -n -E 's/^[[:space:]]*"StateFlags"[[:space:]]*"([0-9]+)"/\1/p' "$m")
  flags=${flags:-0}
  if [ "$flags" != 4 ]; then
    # Check whether Steam actually has an active/paused/allocating/staging
    # download rather than a stale "UpdateRequired" (StateFlags=6) manifest left
    # behind after a game's files were deleted.
    lib=$(dirname "$m")
    bt=$(sed -n -E 's/^[[:space:]]*"BytesToDownload"[[:space:]]*"([0-9]+)"/\1/p' "$m")
    bts=$(sed -n -E 's/^[[:space:]]*"BytesToStage"[[:space:]]*"([0-9]+)"/\1/p' "$m")
    if [ $((flags & 462592)) -ne 0 ] || [ "${bt:-0}" -gt 0 ] || [ "${bts:-0}" -gt 0 ] || [ -d "$lib/downloading/$1" ]; then
      # 462592 = 256 (Updating) | 512 (Preallocating) | 1024 (UpdateRunning) | 2048 (UpdatePaused) | 65536 (Staging) | 131072 (Committing) | 262144 (UpdateStopping)
      echo downloading
      return
    fi
    # Stale StateFlags=6 (Installed + UpdateRequired) with no active download:
    # if the game's executable is missing, treat it as missing instead of stuck queued.
    dir=$(gamedir "$1")
    [ -n "$dir" ] || { echo missing; return; }
    exes=$(app_exes "$1")
    if [ -n "$exes" ]; then
      while IFS= read -r e; do [ -f "$dir/$e" ] && { echo downloading; return; }; done <<< "$exes"
      echo missing; return
    elif [ -n "$(find "$dir" -maxdepth 2 -iname '*.exe' -print -quit 2>/dev/null)" ]; then
      echo downloading; return
    else
      echo missing; return
    fi
  fi
  dir=$(gamedir "$1")
  [ -n "$dir" ] || { echo missing; return; }
  exes=$(app_exes "$1")
  if [ -n "$exes" ]; then
    while IFS= read -r e; do [ -f "$dir/$e" ] && { echo installed; return; }; done <<< "$exes"
    echo missing
  elif [ -n "$(find "$dir" -maxdepth 2 -iname '*.exe' -print -quit 2>/dev/null)" ]; then
    echo installed
  else
    echo missing
  fi
}
# Asks Steam for a missing app: its install dialog, or, when Steam still has
# the app's manifest (its files were deleted), a check of its files, which
# downloads them again (Steam takes such an app for installed)
request_download() {
  if [ -n "$(manifest "$1")" ]; then steam_cmd "steam://validate/$1"; else steam_cmd "steam://install/$1"; fi
}
# DLC the account owns (map packs…) is downloaded by Steam with the game: its
# depots are listed in the game's manifests with a "dlcappid"
dlc_count() {
  local a m
  for a in $(apps_of "$1"); do
    m=$(manifest "$a"); [ -n "$m" ] || continue
    sed -n -E 's/^[[:space:]]*"dlcappid"[[:space:]]*"([0-9]+)"/\1/p' "$m"
  done | sort -u | grep -c .
}
# A game is installed when any of its apps is installed and none is still
# downloading (e.g. a player who only downloaded MWR Multiplayer for Horizon MW
# can play it right away and still gets "Download the rest" for Campaign).
game_state() {
  local a s any_inst=0
  for a in $(apps_of "$1"); do
    s=$(app_state "$a")
    [ "$s" = downloading ] && { echo downloading; return; }
    [ "$s" = installed ] && any_inst=1
  done
  [ "$any_inst" = 1 ] && echo installed || echo missing
}
game_dir() {
  local a d
  for a in $(apps_of "$1"); do
    d=$(gamedir "$a")
    [ -n "$d" ] && { echo "$d"; return; }
  done
}
# Aggregate live download / staging progress across a game's active appmanifests:
# prints <bytes_down>:<bytes_total>:<bytes_staged>:<bytes_to_stage>:<phase>
# Steam only flushes BytesDownloaded/BytesStaged into appmanifest_*.acf periodically
# (often only between depots), while writing chunks continuously into
# steamapps/downloading/<appid>/. Measuring allocated disk blocks (st_blocks * 512)
# on sparse APFS volumes (plus content_log.txt state/stats) tracks Steam's live
# download progress smoothly every 2 seconds.
game_progress() {
  local apps_list="" a m
  for a in $(apps_of "$1"); do
    m=$(manifest "$a")
    [ -n "$m" ] && apps_list="${apps_list}${a}|${m}"$'\n'
  done
  [ -n "$apps_list" ] || { printf '0:0:0:0:queued\n'; return 0; }
  /usr/bin/python3 -I - "$steamdir/logs/content_log.txt" "$apps_list" <<'PY' 2>/dev/null || printf '0:0:0:0:queued\n'
import ctypes, os, re, sys

content_log = sys.argv[1]
entries = [line.split("|", 1) for line in sys.argv[2].splitlines() if "|" in line]

def get_fstype(path):
    try:
        # macOS struct statfs: f_fstypename is char[16] at offset 88 on 64-bit Darwin
        libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
        buf = ctypes.create_string_buffer(4096)
        if libc.statfs(os.fsencode(path), buf) == 0:
            raw = buf.raw[88:104]
            return raw.split(b"\x00", 1)[0].decode("ascii", "ignore").lower()
    except Exception:
        pass
    return ""

def scan_downloading_dir(path):
    disk_bytes = 0
    logical_bytes = 0
    file_count = 0
    stack = [path]
    while stack:
        cur = stack.pop()
        try:
            with os.scandir(cur) as it:
                for ent in it:
                    try:
                        if ent.is_dir(follow_symlinks=False):
                            stack.append(ent.path)
                        elif ent.is_file(follow_symlinks=False):
                            st = ent.stat(follow_symlinks=False)
                            disk_bytes += st.st_blocks * 512
                            logical_bytes += st.st_size
                            file_count += 1
                    except OSError:
                        pass
        except OSError:
            pass
    return disk_bytes, logical_bytes, file_count

def parse_content_log_tail(log_path, app_ids):
    """Read tail of Steam's content_log.txt for live update phase and downloaded bytes."""
    phases = {}
    log_dl = {}
    if not log_path or not os.path.isfile(log_path):
        return phases, log_dl
    try:
        sz = os.path.getsize(log_path)
        with open(log_path, "rb") as f:
            if sz > 262144:
                f.seek(sz - 262144)
            txt = f.read().decode("utf-8", "replace")
    except OSError:
        return phases, log_dl

    wanted = set(app_ids)
    cur_app = None
    for line in txt.splitlines():
        m = re.search(r"AppID (\d+) App update changed : (.*)", line)
        if m and m.group(1) in wanted:
            aid = m.group(1)
            cur_app = aid
            states = m.group(2)
            if "Committing" in states:
                phases[aid] = "committing"
            elif "Preallocating" in states:
                phases[aid] = "allocating"
            elif "Verifying" in states or "Validating" in states:
                phases[aid] = "verifying"
            elif "Downloading" in states:
                phases[aid] = "downloading"
            elif "Staging" in states:
                phases[aid] = "staging"
            elif "None" in states:
                phases.pop(aid, None)
                if cur_app == aid:
                    cur_app = None
            continue
        m = re.search(r"AppID (\d+) finished update", line)
        if m and m.group(1) in wanted:
            aid = m.group(1)
            phases.pop(aid, None)
            log_dl.pop(aid, None)
            if cur_app == aid:
                cur_app = None
            continue
        m = re.search(r"AppID (\d+) update started : download (\d+)/(\d+)", line)
        if m and m.group(1) in wanted:
            aid = m.group(1)
            cur_app = aid
            log_dl[aid] = int(m.group(2))
            continue
        m = re.search(r"stats: \(Invalid, 0\) : (\d+) Bytes", line)
        if m and cur_app in wanted:
            log_dl[cur_app] = log_dl.get(cur_app, 0) + int(m.group(1))
    return phases, log_dl

app_ids = [a for a, _ in entries]
log_phases, log_dl = parse_content_log_tail(content_log, app_ids)

sum_bd = sum_bt = sum_bs = sum_bts = 0
any_paused = any_alloc = any_verify = any_commit = any_dl = any_stage = False

for aid, mpath in entries:
    try:
        txt = open(mpath, "r", encoding="utf-8", errors="replace").read()
    except OSError:
        continue
    def get_int(key):
        m = re.search(rf'"{key}"\s+"(\d+)"', txt)
        return int(m.group(1)) if m else 0
    flags = get_int("StateFlags")
    if flags == 4:
        continue
    bd = get_int("BytesDownloaded")
    bt = get_int("BytesToDownload")
    bs = get_int("BytesStaged")
    bts = get_int("BytesToStage")

    steamapps_dir = os.path.dirname(mpath)
    dl_dir = os.path.join(steamapps_dir, "downloading", aid)
    if os.path.isdir(dl_dir) and bts > 0:
        disk_b, logical_b, fcnt = scan_downloading_dir(dl_dir)
        fstype = get_fstype(dl_dir)
        # APFS preallocates sparse files (st_blocks == 0 until chunks are written), so
        # disk_b accurately tracks real-time staged bytes written to disk. Guard against
        # non-sparse filesystems (e.g. exFAT) where preallocation immediately allocates
        # 100% of blocks while manifest BytesDownloaded is still 0.
        is_sparse_live = (fstype == "apfs") or (logical_b > 0 and 0 < disk_b < int(logical_b * 0.98))
        if fcnt > 0 and is_sparse_live:
            eff_bs = max(bs, min(bts, disk_b))
            bs = eff_bs
            if bt > 0:
                est_bd = int((eff_bs * bt) // bts)
                bd = max(bd, min(bt, est_bd))
    if aid in log_dl and bt > 0:
        bd = max(bd, min(bt, log_dl[aid]))

    sum_bd += bd
    sum_bt += bt
    sum_bs += bs
    sum_bts += bts

    # Steam EAppState flags:
    #   256=UpdateRunning, 512=UpdatePaused, 131072=Validating,
    #   524288=Preallocating, 1048576=Downloading, 2097152=Staging, 4194304=Committing
    lphase = log_phases.get(aid)
    if (flags & 512) and not (flags & 256):
        any_paused = True
    elif lphase == "committing" or (flags & 4194304):
        any_commit = True
    elif lphase == "allocating" or (flags & 524288):
        any_alloc = True
    elif lphase == "verifying" or (flags & 131072):
        any_verify = True
    elif lphase == "downloading" or (flags & 1048576):
        any_dl = True
    elif lphase == "staging" or (flags & 2097152):
        any_stage = True

phase = "queued"
if any_paused:
    phase = "paused"
elif any_commit:
    phase = "committing"
elif any_alloc and sum_bd == 0:
    phase = "allocating"
elif any_verify and sum_bd == 0:
    phase = "verifying"
elif (any_dl or sum_bt > 0) and sum_bd < sum_bt:
    phase = "downloading"
elif (any_stage or sum_bts > 0) and sum_bs < sum_bts:
    phase = "staging"
elif any_verify:
    phase = "verifying"
elif any_alloc:
    phase = "allocating"
elif sum_bt > 0:
    phase = "downloading"

print(f"{sum_bd}:{sum_bt}:{sum_bs}:{sum_bts}:{phase}")
PY
}

# Steam's web windows draw with the engine's steamwebhelper fix (ntdll); the
# GPU and the sandbox stay off. The in-game overlay is off in Steam's own
# settings (tools/steam-overlay-off.py: it does not draw under Wine). Its DLLs
# stay in place: without them Steam reinstalled itself at every start, and an
# unsigned stand-in made it refuse to start games ("Corrupt file signature").
overlay_off() {
  local f
  # Siliconium 2026-11-19 builds moved the DLLs aside or put a stand-in there
  for f in GameOverlayRenderer.dll GameOverlayRenderer64.dll; do
    if [ -f "$steamdir/$f.off" ] && { [ ! -f "$steamdir/$f" ] || LC_ALL=C grep -aq SiliconiumNoOverlay "$steamdir/$f"; }; then
      mv -f "$steamdir/$f.off" "$steamdir/$f"
    fi
  done
  running && return 0   # Steam rewrites its settings when it exits
  python3 -I "$kit/tools/steam-overlay-off.py" "$steamdir" $(catalog | tr ' ' '\n' | sed -n 's/^\([0-9]*\):.*/\1/p') 2> /dev/null ||
    printf '%s\n' 'Warning: could not turn the Steam overlay off.' >&2
}
# A campaign's Multiplayer / Zombies button (steam://run/<app>) has Steam start
# that part itself: Steam's launch options of these apps put silrelay.exe in
# front, and tools/steam-relay.sh (beside Steam) starts the part through
# launch.sh, with Siliconium's settings and fixes (tools/silrelay.c).
relay_apps="209650 209660 202970 202990 212910 42700 42710 10180 10190 42680 42690 209160 209170 393080 393100"
relay_setup() {
  local pub="$WINEPREFIX/drive_c/users/Public/Siliconium"
  mkdir -p "$pub/relay" || return 1
  cmp -s "$kit/payload/steam/silrelay.exe" "$pub/silrelay.exe" || cp "$kit/payload/steam/silrelay.exe" "$pub/silrelay.exe"
  running || python3 -I "$kit/tools/steam-launch-options.py" "$steamdir" 'C:\\users\\Public\\Siliconium\\silrelay.exe' $relay_apps 2> /dev/null ||
    printf '%s\n' 'Warning: could not set Steam launch options for in-game part switches.' >&2
  (nohup bash "$kit/tools/steam-relay.sh" > /dev/null 2>&1 &)
}
# Anonymous fingerprint of Steam's per-account licensecache(s). Steam updates
# licensecache on login whenever licenses change (purchase, refund, Family
# Sharing, account switch), but never prunes removed packages from the global
# appcache/packageinfo.vdf. When the fingerprint changes (and Steam is not set
# to offline mode), dropping packageinfo.vdf before launch lets Steam fetch a
# fresh ~24 KB copy containing only the signed-in account's active packages.
license_fingerprint() {
  local f files=()
  for f in "$steamdir"/userdata/*/config/licensecache; do
    [ -f "$f" ] || continue
    case "$f" in */userdata/0/*) continue ;; esac
    files+=("$f")
  done
  [ "${#files[@]}" -gt 0 ] || return 1
  ( for f in "${files[@]}"; do
      printf '%s\n' "${f#"$steamdir"/userdata/}"
      cat "$f"
    done ) | /usr/bin/shasum -a 256 | awk '{print $1}'
}
wants_offline() {
  grep -qE '"WantsOfflineMode"[[:space:]]*"1"' "$steamdir/config/loginusers.vdf" 2>/dev/null
}
refresh_packageinfo_if_stale() {
  local fp stamp="$home/cache/steam-license.stamp" prev=""
  wants_offline && return 0
  fp=$(license_fingerprint) || return 0
  [ -f "$stamp" ] && prev=$(cat "$stamp" 2>/dev/null)
  if [ "$fp" != "$prev" ]; then
    mkdir -p "$home/cache"
    printf '%s\n' "$fp" > "$stamp"
    rm -f "$steamdir/appcache/packageinfo.vdf"
  fi
}
start_steam() {
  sil_ext_sync_prefix "$WINEPREFIX" "$wine"
  . "$kit/tools/configure-ds4.sh"
  configure_ds4_xinput || printf '%s\n' 'Warning: could not set up PlayStation controller XInput mapping.' >&2
  overlay_off
  relay_setup
  refresh_packageinfo_if_stale
  (cd "$steamdir" && nohup "$wine" Steam.exe "$@" -cef-disable-gpu -cef-disable-gpu-compositing \
    -cef-disable-sandbox > "$home/logs/steam.log" 2>&1 &)
}
# a URL or command for the Steam that is open (or a new one)
steam_cmd() { (cd "$steamdir" && "$wine" Steam.exe "$@" > /dev/null 2>&1 &); }
# A Steam that is starting drops requests: start it and wait until it has signed in
ensure_running() {
  running && return 0
  local seen
  seen=$(wc -l < "$steamdir/logs/connection_log.txt" 2>/dev/null | tr -d ' '); seen=${seen:-0}
  step "Starting Steam for Windows…"
  start_steam
  step "Waiting for Steam to sign in…"
  for _ in $(seq 1 360); do
    tail -n +$((seen + 1)) "$steamdir/logs/connection_log.txt" 2>/dev/null | grep -q '\[Logged On,' && break
    sleep 0.5
  done
  sleep 2
}
need_steam() { [ -f "$steamdir/Steam.exe" ] || die "Steam is not installed: press Install Steam first"; }

# Owned AppIDs from Steam's local appcache/packageinfo.vdf (sets owned_known=0|1
# and owned_apps=" 2620 2630 ... "). No network calls, works with private profiles.
owned_known=0
owned_apps=" "
load_owned() {
  local all_apps line first=1
  owned_known=0
  owned_apps=" "
  [ -f "$steamdir/appcache/packageinfo.vdf" ] || return 0
  all_apps=$(catalog | tr ' ' '\n' | sed -n 's/^\([0-9]*\):.*/\1/p')
  while IFS= read -r line; do
    if [ "$first" = 1 ]; then
      first=0
      [ "$line" = known ] && owned_known=1 || break
    elif [ -n "$line" ]; then
      owned_apps+="$line "
    fi
  done < <(/usr/bin/python3 -I "$kit/tools/steam-owned.py" "$steamdir" $all_apps 2>/dev/null)
}
game_owned() {   # <id> <state> -> yes|no|unknown
  local id=$1 a
  [ "$owned_known" = 1 ] || { echo unknown; return; }
  for a in $(apps_of "$id"); do
    case "$owned_apps" in *" $a "*) echo yes; return ;; esac
  done
  echo no
}

case "${1:-}" in
status)
  [ -f "$steamdir/Steam.exe" ] && echo "steam=installed" || echo "steam=missing"
  signed_in && echo "signedin=yes" || echo "signedin=no"
  running && echo "running=yes" || echo "running=no"
  ;;
library)
  load_owned
  catalog | while read -r id parts; do
    main=${parts%%:*} list= tl= st= own= prog=
    st=$(game_state "$id")
    own=$(game_owned "$id" "$st")
    for p in $parts; do list+="${p#*:}:$(app_state "${p%%:*}"),"; done
    # (6th field: the game's tools, as <name>:<state>; 7th: ownership yes|no|unknown; 8th: live download progress)
    for p in $(tools | awk -v id="$id" '$1 == id { $1 = ""; print }'); do tl+="${p#*:}:$(app_state "${p%%:*}"),"; done
    [ "$st" = downloading ] && prog=$(game_progress "$id")
    printf '%s|%s|%s|%s|%s|%s|%s|%s\n' "$id" "$st" "$(game_dir "$id")" "${list%,}" "$(dlc_count "$id")" "${tl%,}" "$own" "$prog"
  done
  ;;
setup)
  [ -x "$wine" ] || die "install the Siliconium engine first"
  mkdir -p "$downloads"
  if [ ! -f "$WINEPREFIX/system.reg" ]; then
    step "Creating Steam's own Wine prefix"
    WINEDLLOVERRIDES="mscoree,mshtml=" "$wine" wineboot --init > "$home/logs/steam-wineboot.log" 2>&1
    "$WINESERVER" -w
    [ -f "$WINEPREFIX/system.reg" ] || die "Wine could not create Steam's prefix (see logs/steam-wineboot.log)"
  fi
  sil_ext_sync_prefix "$WINEPREFIX" "$wine"
  if [ ! -f "$steamdir/Steam.exe" ]; then
    step "Downloading Steam for Windows (Valve)"
    curl -fsSL --retry 3 -o "$downloads/SteamSetup.exe.part" \
      https://cdn.cloudflare.steamstatic.com/client/installer/SteamSetup.exe || {
      rm -f "$downloads/SteamSetup.exe.part"; die "cannot download Steam"; }
    mv -f "$downloads/SteamSetup.exe.part" "$downloads/SteamSetup.exe"
    strings -a "$downloads/SteamSetup.exe" | grep -q "Valve Corp" || { rm -f "$downloads/SteamSetup.exe"; die "unexpected Steam installer"; }
    step "Installing Steam for Windows"
    "$wine" "$downloads/SteamSetup.exe" /S > /dev/null 2>&1
    "$WINESERVER" -w
    # (the installer is not kept: Steam updates itself, a new setup downloads it again)
    rm -f "$downloads/SteamSetup.exe"; rmdir "$downloads" 2> /dev/null || true
    [ -f "$steamdir/Steam.exe" ] || die "Steam did not install"
  fi
  step "Opening Steam: sign in with your account (tick Remember me)"
  running || start_steam
  ;;
open)
  need_steam
  sil_ext_sync_prefix "$WINEPREFIX" "$wine"
  if running; then steam_cmd steam://open/main; else start_steam; fi
  ;;
storage)
  [ -d "$WINEPREFIX" ] || exit 0
  vdf_lines=$(sil_ext_vdf_list "$steamdir")
  while IFS='|' read -r idx win_p lbl cid; do
    [ -n "$win_p" ] || continue
    mac_p=$(sil_ext_win_to_mac "$WINEPREFIX" "$win_p" 2>/dev/null || true)
    win_lc=$(printf '%s' "$win_p" | tr 'A-Z/' 'a-z\\')
    while [ "${#win_lc}" -gt 3 ] && [ "${win_lc%\\}" != "$win_lc" ]; do win_lc=${win_lc%\\}; done
    builtin=no
    [ "$win_lc" = 'c:\program files (x86)\steam' ] && builtin=yes
    conn=no fs=unknown free_b=0 total_b=0 ext=no
    if [ -n "$mac_p" ] && [ -d "$mac_p" ]; then
      conn=yes
      mi=$(sil_ext_mount_info "$mac_p" 2>/dev/null || true)
      if [ -n "$mi" ]; then
        IFS='|' read -r m_mp m_fs m_ro m_tot m_avail m_ext <<< "$mi"
        fs=$m_fs free_b=$m_avail total_b=$m_tot
        [ "$m_ext" = 1 ] && ext=yes
        if [ -z "$lbl" ]; then
          if [ "$m_ext" = 1 ]; then lbl=$(basename -- "$m_mp")
          elif [ "$builtin" = yes ]; then lbl="Mac Internal Drive"
          else lbl=$(basename -- "$mac_p"); fi
        fi
      fi
    else
      case "$mac_p" in /Volumes/*)
        ext=yes
        if [ -z "$lbl" ]; then
          vol=${mac_p#/Volumes/}; lbl=${vol%%/*}
        fi ;;
      esac
    fi
    [ -n "$lbl" ] || lbl="Steam Library"
    # Sanitize pipe characters just in case a volume name contains '|'
    lbl=${lbl//|/ }
    printf '%s|%s|%s|%s|%s|%s|%s|%s|%s\n' "$win_p" "$mac_p" "$lbl" "$conn" "$fs" "$free_b" "$total_b" "$builtin" "$ext"
  done <<< "$vdf_lines"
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
add-library)
  need_steam
  raw=${2:-}
  [ -n "$raw" ] && [ -d "$raw" ] || die "choose an existing drive or folder for your Steam library"
  raw=$(cd -P -- "$raw" 2>/dev/null && pwd -P) || raw=${raw%/}
  steam_real=$(cd -P -- "$steamdir" 2>/dev/null && pwd -P) || steam_real=$steamdir
  case "$raw/" in
    "$steam_real/"*) die "That folder is already inside Steam's built-in library on your Mac." ;;
  esac
  mi=$(sil_ext_mount_info "$raw") ||
    die "Could not inspect this drive: make sure it is connected and try again."
  IFS='|' read -r m_mp m_fs m_ro m_tot m_avail m_ext <<< "$mi"
  if [ "$m_ro" = 1 ]; then
    if [ "$m_fs" = ntfs ]; then
      die "This drive is formatted as NTFS, which is read-only on macOS. Format it as APFS in Disk Utility (back up your files first) or choose an APFS / exFAT drive."
    fi
    die "This drive is read-only. Choose a writable drive (APFS or exFAT)."
  fi
  lib=$(sil_ext_normalize_steam_dir "$raw") || die "Could not prepare that folder for Steam."
  if ! mkdir -p "$lib/steamapps/common" 2>/dev/null; then
    die "Siliconium cannot write to \"$lib\". Allow Siliconium under System Settings → Privacy & Security → Files and Folders (Removable Volumes), then try again."
  fi
  probe="$lib/.siliconium-write-test.$$"
  if ! : > "$probe" 2>/dev/null; then
    die "Siliconium cannot write to \"$lib\". Check drive permissions (System Settings → Privacy & Security → Files and Folders) and try again."
  fi
  rm -f "$probe"
  was_running=0
  if running; then
    was_running=1
    step "Closing Steam briefly to register the new drive"
    steam_cmd -shutdown
    for _ in $(seq 1 40); do running || break; sleep 0.5; done
    if running; then
      "$WINESERVER" -k 2>/dev/null || true
      for _ in $(seq 1 10); do running || break; sleep 0.5; done
    fi
  fi
  step "Mapping the drive for Steam"
  sil_ext_sync_prefix "$WINEPREFIX" "$wine"
  mapped=$(sil_ext_map_steam_dir "$WINEPREFIX" "$lib" "$wine") ||
    die "Could not assign a Windows drive letter to this folder."
  IFS='|' read -r letter win_path mp <<< "$mapped"
  if [ "$m_ext" = 1 ]; then label=$(basename -- "$m_mp"); else label=$(basename -- "$lib"); fi
  cid=$(sil_ext_ensure_libraryfolder_vdf "$lib" "$label") ||
    die "Could not create libraryfolder.vdf in $lib."
  apps_tmp=$(mktemp "$home/cache/.steam-apps.XXXXXX" 2>/dev/null || mktemp "/tmp/.steam-apps.XXXXXX")
  sil_ext_scan_library_apps "$lib" > "$apps_tmp" 2>/dev/null || true
  step "Adding $win_path to Steam's storage libraries"
  mkdir -p "$steamdir/config" "$steamdir/steamapps"
  # Keep config/ and steamapps/ libraryfolders.vdf in sync: Steam reads config/
  # first on startup and mirrors it to steamapps/.
  if [ ! -s "$steamdir/config/libraryfolders.vdf" ] && [ -s "$steamdir/steamapps/libraryfolders.vdf" ]; then
    cp -f "$steamdir/steamapps/libraryfolders.vdf" "$steamdir/config/libraryfolders.vdf"
  fi
  sil_ext_vdf_add "$steamdir/config/libraryfolders.vdf" "$win_path" "$label" "$cid" "${m_tot:-0}" "$apps_tmp" ||
    { rm -f "$apps_tmp"; die "Could not update Steam's config/libraryfolders.vdf."; }
  cp -f "$steamdir/config/libraryfolders.vdf" "$steamdir/steamapps/libraryfolders.vdf" 2>/dev/null ||
    sil_ext_vdf_add "$steamdir/steamapps/libraryfolders.vdf" "$win_path" "$label" "$cid" "${m_tot:-0}" "$apps_tmp" || true
  rm -f "$apps_tmp"
  if [ "$was_running" = 1 ]; then
    step "Reopening Steam in the background"
    start_steam -silent
    sleep 2
  fi
  step "Added Steam library ($win_path)"
  ;;
remove-library)
  need_steam
  win_path=${2:-}
  [ -n "$win_path" ] || die "missing library path"
  win_lc=$(printf '%s' "$win_path" | tr 'A-Z/' 'a-z\\')
  while [ "${#win_lc}" -gt 3 ] && [ "${win_lc%\\}" != "$win_lc" ]; do win_lc=${win_lc%\\}; done
  [ "$win_lc" = 'c:\program files (x86)\steam' ] && die "Steam's built-in Mac library cannot be removed."
  was_running=0
  if running; then
    was_running=1
    step "Closing Steam briefly to update storage libraries"
    steam_cmd -shutdown
    for _ in $(seq 1 40); do running || break; sleep 0.5; done
    if running; then
      "$WINESERVER" -k 2>/dev/null || true
      for _ in $(seq 1 10); do running || break; sleep 0.5; done
    fi
  fi
  [ -s "$steamdir/config/libraryfolders.vdf" ] && sil_ext_vdf_remove "$steamdir/config/libraryfolders.vdf" "$win_path"
  [ -s "$steamdir/steamapps/libraryfolders.vdf" ] && sil_ext_vdf_remove "$steamdir/steamapps/libraryfolders.vdf" "$win_path"
  if [ "$was_running" = 1 ]; then
    step "Reopening Steam in the background"
    start_steam -silent
    sleep 2
  fi
  step "Removed library from Steam (your files were kept)"
  ;;
download)
  need_steam
  apps=$(apps_of "${2:-}"); [ -n "$apps" ] || die "unknown game: ${2:-}"
  sil_ext_sync_prefix "$WINEPREFIX" "$wine"
  ensure_running
  step "Opening Steam install dialog…"
  for a in $apps; do
    [ "$(app_state "$a")" = missing ] || continue
    request_download "$a"; sleep 2
  done
  ;;
cancel-download)
  need_steam
  raw_id=${2:-}
  if [[ "$raw_id" == *:tool ]]; then
    base_id=${raw_id%:tool}
    apps=$(tool_of "$base_id")
  else
    apps=$(apps_of "$raw_id")
  fi
  [ -n "$apps" ] || die "unknown game: $raw_id"
  cancel_apps=()
  for a in $apps; do
    m=$(manifest "$a")
    st=$(app_state "$a")
    if [ "$st" = downloading ] || { [ -n "$m" ] && [ "$st" != installed ]; }; then
      cancel_apps+=("$a")
    else
      while IFS= read -r lib; do
        [ -d "$lib/steamapps/downloading/$a" ] && { cancel_apps+=("$a"); break; }
      done < <(libraries)
    fi
  done
  if [ "${#cancel_apps[@]}" -eq 0 ]; then
    step "No active Steam download to cancel"
    exit 0
  fi
  was_running=0
  if running; then
    was_running=1
    step "Stopping Steam download…"
    steam_cmd -shutdown
    for _ in $(seq 1 30); do running || break; sleep 0.5; done
    if running; then
      "$WINESERVER" -k 2>/dev/null || true
      for _ in $(seq 1 10); do running || break; sleep 0.5; done
    fi
  fi
  step "Cleaning up incomplete download files…"
  for a in "${cancel_apps[@]}"; do
    while IFS= read -r lib; do
      [ -d "$lib/steamapps" ] || continue
      rm -f "$lib/steamapps/appmanifest_${a}.acf" 2>/dev/null || true
      rm -rf "$lib/steamapps/downloading/${a}" "$lib/steamapps/temp/${a}" 2>/dev/null || true
      rm -f "$lib/steamapps/downloading/state_${a}_"* 2>/dev/null || true
    done < <(libraries)
  done
  if [ "$was_running" = 1 ]; then
    step "Reopening Steam in the background…"
    start_steam -silent
    sleep 2
  fi
  step "Cancelled Steam download"
  ;;
download-all)
  need_steam
  sil_ext_sync_prefix "$WINEPREFIX" "$wine"
  ensure_running
  load_owned
  # Steam queues the downloads; its install dialogs come one after another
  # (skip games the account does not own when ownership is known)
  for id in $(catalog | awk '{print $1}'); do
    [ "$(game_owned "$id" "$(game_state "$id")")" = no ] && continue
    for a in $(apps_of "$id"); do
      [ "$(app_state "$a")" = missing ] || continue
      step "Asking Steam to download $id ($a)"
      request_download "$a"; sleep 4
    done
  done
  step "Confirm each download in Steam's window"
  ;;
# A game's tools (Black Ops III: Mod Tools), only when asked for: Steam's
# install dialog for that app (Steam checks the account may have it)
download-tool)
  need_steam
  a=$(tool_of "${2:-}"); [ -n "$a" ] || die "no tools for: ${2:-}"
  sil_ext_sync_prefix "$WINEPREFIX" "$wine"
  ensure_running
  step "Opening Steam install dialog for Mod Tools…"
  if [ "$(app_state "$a")" = missing ]; then request_download "$a"; fi
  ;;
store)
  need_steam
  if [ "${2:-}" = "bo7" ]; then
    main=1938090
  else
    read -r main _ <<< "$(apps_of "${2:-}")"; [ -n "${main:-}" ] || die "unknown game: ${2:-}"
  fi
  ensure_running
  steam_cmd "steam://store/$main"
  ;;
# The game's Steam Workshop page (mods and maps): Steam downloads what the
# player subscribes to and the game lists it (Black Ops III: its Mods menu)
workshop)
  need_steam
  read -r main _ <<< "$(apps_of "${2:-}")"; [ -n "${main:-}" ] || die "unknown game: ${2:-}"
  ensure_running
  steam_cmd "steam://url/SteamWorkshopPage/$main"
  ;;
sync-ownership)
  need_steam
  if running; then
    step "Restarting Steam to refresh owned games"
    steam_cmd -shutdown
    for _ in $(seq 1 40); do running || break; sleep 0.5; done
    if running; then
      "$WINESERVER" -k 2>/dev/null || true
      for _ in $(seq 1 10); do running || break; sleep 0.5; done
    fi
  fi
  rm -f "$steamdir/appcache/packageinfo.vdf" "$home/cache/steam-license.stamp"
  step "Syncing owned games with Steam"
  seen=$(wc -l < "$steamdir/logs/connection_log.txt" 2>/dev/null | tr -d ' '); seen=${seen:-0}
  start_steam -silent
  for _ in $(seq 1 120); do
    tail -n +$((seen + 1)) "$steamdir/logs/connection_log.txt" 2>/dev/null | grep -q '\[Logged On,' && break
    sleep 0.5
  done
  for _ in $(seq 1 30); do
    [ -s "$steamdir/appcache/packageinfo.vdf" ] && break
    sleep 0.5
  done
  sleep 1
  if fp=$(license_fingerprint); then
    mkdir -p "$home/cache"
    printf '%s\n' "$fp" > "$home/cache/steam-license.stamp"
  fi
  ;;
start)
  need_steam
  running || start_steam -silent
  ;;
wait)
  for _ in $(seq 1 360); do signed_in && exit 0; sleep 0.5; done
  die "Steam did not sign in: sign in in Steam's window (tick Remember me), then try again"
  ;;
gamedir) gamedir "${2:?appid}" ;;
state) app_state "${2:?appid}" ;;
launch) steam_cmd -applaunch "${2:?appid}" ;;
*)
  die "usage: steam.sh status | library | storage | drives | add-library <dir> | remove-library <win_path> | setup | open | download <id> | cancel-download <id> | download-all | download-tool <id> | store <id> | workshop <id> | sync-ownership | start | wait | gamedir <appid> | state <appid> | launch <appid>"
  ;;
esac
