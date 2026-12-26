#!/bin/bash
# Siliconium: Steam for Windows, in its own Wine prefix (prefix-steam), apart
# from the other games. The player signs in with their account and downloads
# their Call of Duty games there; Steam starts the games it runs (and checks
# their licenses), and the Plutonium / IW4X / offline games can use the
# folders it downloads.
#
#   steam.sh quit              asks Steam to exit, never kills a shared Wine server
#   steam.sh logout            closes Steam and clears saved Steam sign-in (keeps installed games)
#   steam.sh status            steam=installed|missing  signedin=yes|no  running=yes|no
#   steam.sh library           one line per game in the catalog:
#                              <id>|<state>|<folder>|<part>:<state>,...|<DLC installed>|<tool>:<state>,...|<owned>|<progress>
#                              state: installed|downloading|missing; owned: yes|no|unknown
#                              progress (when downloading): <bytes_down>:<bytes_total>:<bytes_staged>:<bytes_to_stage>:<phase>
#                              (from Steam's local appcache/packageinfo.vdf & appmanifest_*.acf)
#   steam.sh setup             creates prefix-steam, installs Steam for Windows
#                              (Valve's installer) and opens it to sign in
#   steam.sh open              opens Steam's window (sign in, downloads)
#   steam.sh open-console      opens Steam's Console tab (starts Steam if needed)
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
#   steam.sh ready             starts Steam as needed and verifies this session's sign-in
#   steam.sh wait              waits (up to 3 minutes) until Steam is signed in
#   steam.sh gamedir <appid>   an app's folder (empty if not installed)
#   steam.sh lookup <id>       Steam installation and one launch row, without ownership or live progress
#   steam.sh detect <appid...> installed app IDs and their directories, one id|path per line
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
. "$kit/tools/configure-ds4.sh"
if [ -f "$kit/tools/rosetta-hot-pages.sh" ]; then
  . "$kit/tools/rosetta-hot-pages.sh"
  sil_rosetta_hot_pages_load_settings "$home/settings.conf"
  sil_rosetta_hot_pages_resolve other
fi
export WINEPREFIX="$home/prefix-steam" WINEMSYNC=1 WINEDEBUG=${WINEDEBUG:--all} CX_ROOT="$engine"
export WINEDLLOVERRIDES="${WINEDLLOVERRIDES:-mscoree,mshtml,winemenubuilder.exe=}"
# Steam stays open in the background: its Wine server runs through a link
# outside the engine folder, so the app doesn't count it as a game running
case ${1:-} in
  status|library|lookup|storage|drives|state|gamedir|detect|wait) ;;
  *)
    mkdir -p "$home/campaign" "$home/logs"
    ln -sfn "$engine/bin/wineserver" "$home/campaign/wineserver"
    ;;
esac
export WINESERVER="$home/campaign/wineserver"
wine="$engine/lib/wine/x86_64-unix/wine"
steamdir="$WINEPREFIX/drive_c/Program Files (x86)/Steam"
downloads="$home/downloads"
step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# Prefix-scoped mutual exclusion lock for Steam lifecycle operations so
# Store/Workshop/Open/Launch commands cannot race logout or start Steam
# while sign-in state is being cleared (M17).
steam_lock_dir="$home/cache/steam-lifecycle.lock"
steam_lock_ctl="$home/cache/.steam-lifecycle.ctl"
steam_lock_owned=0
steam_lock_attempt=0
release_steam_lifecycle_lock() {
  local owner="" owner_pid=""
  [ "$steam_lock_owned" -eq 1 ] || [ "$steam_lock_attempt" -eq 1 ] || return 0
  steam_lock_owned=0
  steam_lock_attempt=0
  /usr/bin/python3 -I - "$steam_lock_dir" "$steam_lock_ctl" "$$" <<'PY' 2>/dev/null || {
import fcntl, os, shutil, sys

lock_dir, ctl_path, my_pid = sys.argv[1:4]
fd = None
try:
    fd = os.open(ctl_path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    fcntl.flock(fd, fcntl.LOCK_EX)
except OSError:
    fd = None

try:
    owner_path = os.path.join(lock_dir, "owner")
    try:
        with open(owner_path, "r", encoding="utf-8", errors="replace") as f:
            owner = f.readline().strip()
    except OSError:
        owner = ""
    owner_pid = owner.split(":", 1)[0] if owner else ""
    if owner_pid and owner_pid != my_pid:
        sys.exit(0)
    if owner_pid == my_pid:
        shutil.rmtree(lock_dir, ignore_errors=True)
finally:
    if fd is not None:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        except OSError:
            pass
        os.close(fd)
PY
    if [ -f "$steam_lock_dir/owner" ]; then
      IFS= read -r owner < "$steam_lock_dir/owner" 2>/dev/null || owner=""
      owner_pid=${owner%%:*}
      if [ -n "$owner_pid" ] && [ "$owner_pid" != "$$" ]; then
        return 0
      fi
    fi
    rm -rf "$steam_lock_dir" 2>/dev/null || true
  }
}
acquire_steam_lifecycle_lock() {
  local cmd=${1:-operation} rc=0 out=""
  mkdir -p "$home/cache" 2>/dev/null || die "Could not prepare Steam cache directory."
  steam_lock_attempt=1
  trap 'release_steam_lifecycle_lock' EXIT
  trap 'release_steam_lifecycle_lock; exit 130' INT
  trap 'release_steam_lifecycle_lock; exit 143' TERM
  out=$(/usr/bin/python3 -I - "$steam_lock_dir" "$steam_lock_ctl" "$$" "$cmd" <<'PY'
import errno, fcntl, os, shutil, stat, sys, time

lock_dir, ctl_path, my_pid_s, cmd = sys.argv[1:5]
my_pid = int(my_pid_s)

def pid_alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False

def fail_write(msg):
    print(msg)
    sys.exit(2)

try:
    ctl_fd = os.open(ctl_path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
except OSError as exc:
    fail_write(f"Could not open Steam lifecycle lock control file ({exc.strerror or exc}).")

try:
    for attempt in range(4):
        fcntl.flock(ctl_fd, fcntl.LOCK_EX)
        need_retry = False
        try:
            try:
                st = os.lstat(lock_dir)
            except FileNotFoundError:
                st = None
            except OSError as exc:
                fail_write(f"Could not inspect Steam lifecycle lock ({exc.strerror or exc}).")

            if st is not None:
                if not stat.S_ISDIR(st.st_mode):
                    try:
                        os.unlink(lock_dir)
                    except OSError as exc:
                        fail_write(f"Could not replace invalid Steam lifecycle lock ({exc.strerror or exc}).")
                else:
                    owner_path = os.path.join(lock_dir, "owner")
                    owner = ""
                    try:
                        ost = os.lstat(owner_path)
                        if stat.S_ISREG(ost.st_mode):
                            with open(owner_path, "r", encoding="utf-8", errors="replace") as f:
                                owner = f.readline().strip()
                    except FileNotFoundError:
                        owner = ""
                    except OSError:
                        owner = ""

                    if not owner:
                        if attempt < 3 and (time.time() - st.st_mtime) < 0.5:
                            need_retry = True
                        else:
                            stale_dir = f"{lock_dir}.stale.{my_pid}"
                            shutil.rmtree(stale_dir, ignore_errors=True)
                            try:
                                os.rename(lock_dir, stale_dir)
                            except OSError as exc:
                                fail_write(f"Could not reclaim stale Steam lifecycle lock ({exc.strerror or exc}).")
                            shutil.rmtree(stale_dir, ignore_errors=True)
                    else:
                        if ":" in owner:
                            owner_pid_s, owner_cmd = owner.split(":", 1)
                        else:
                            owner_pid_s, owner_cmd = owner, "another operation"
                        if not owner_cmd:
                            owner_cmd = "another operation"
                        if owner_pid_s.isdigit() and int(owner_pid_s) > 0 and pid_alive(int(owner_pid_s)):
                            print(owner_cmd)
                            sys.exit(3)
                        # Dead PID: reclaim atomically while holding LOCK_EX on ctl_fd so no
                        # concurrent waiter can observe and remove a subsequent holder's lock.
                        stale_dir = f"{lock_dir}.stale.{my_pid}"
                        shutil.rmtree(stale_dir, ignore_errors=True)
                        try:
                            os.rename(lock_dir, stale_dir)
                        except OSError as exc:
                            fail_write(f"Could not reclaim stale Steam lifecycle lock ({exc.strerror or exc}).")
                        shutil.rmtree(stale_dir, ignore_errors=True)

            if need_retry:
                continue

            try:
                os.mkdir(lock_dir, 0o700)
            except OSError as exc:
                fail_write(f"Could not create Steam lifecycle lock ({exc.strerror or exc}).")

            tmp_owner = os.path.join(lock_dir, f".owner.{my_pid}")
            final_owner = os.path.join(lock_dir, "owner")
            try:
                ofd = os.open(tmp_owner, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
                with os.fdopen(ofd, "w", encoding="utf-8") as f:
                    f.write(f"{my_pid}:{cmd}\n")
                    f.flush()
                    os.fsync(f.fileno())
                os.replace(tmp_owner, final_owner)
            except OSError as exc:
                try:
                    os.unlink(tmp_owner)
                except OSError:
                    pass
                shutil.rmtree(lock_dir, ignore_errors=True)
                fail_write(f"Could not publish Steam lifecycle lock owner ({exc.strerror or exc}).")

            sys.exit(0)
        finally:
            try:
                fcntl.flock(ctl_fd, fcntl.LOCK_UN)
            except OSError:
                pass
        if need_retry:
            time.sleep(0.05)

    print("another operation")
    sys.exit(3)
finally:
    os.close(ctl_fd)
PY
  ) || rc=$?
  if [ "$rc" -eq 0 ]; then
    steam_lock_owned=1
    return 0
  fi
  steam_lock_attempt=0
  trap - EXIT INT TERM
  if [ "$rc" -eq 3 ]; then
    die "Another Steam operation (${out:-another operation}) is already in progress. Wait for it to finish and try again."
  fi
  die "${out:-Could not acquire Steam lifecycle lock.}"
}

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
mw19 2000950:Game
coldwar 1985810:Game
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

. "$kit/tools/steam-session.sh"
running() { steam_client_running; }

# Steam's libraries: its own folder and any other the player added (on C:,
# external drives D:/E:/..., or Z:\Volumes\...)
libraries() {
  local lib mac vdf
  printf '%s\n' "$steamdir"
  set --
  for vdf in "$steamdir/config/libraryfolders.vdf" "$steamdir/steamapps/libraryfolders.vdf"; do
    [ -f "$vdf" ] && set -- "$@" "$vdf"
  done
  [ "$#" -gt 0 ] || return 0
  # Read both copies in one pass. VDF escapes must survive until drive mapping.
  LC_ALL=C /usr/bin/awk '
    /^[[:space:]]*"path"[[:space:]]*".*"/ {
      sub(/^[[:space:]]*"path"[[:space:]]*"/, "")
      sub(/"[^"]*$/, "")
      if (!seen[$0]++) print
    }' "$@" 2>/dev/null | while IFS= read -r lib; do
    case "$lib" in ''|'C:\\Program Files (x86)\\Steam'|'C:\Program Files (x86)\Steam') continue ;; esac
    mac=$(sil_ext_win_to_mac "$WINEPREFIX" "$lib") || continue
    [ -n "$mac" ] && printf '%s\n' "$mac"
  done | /usr/bin/awk '!seen[$0]++'
}
# Resolve Wine drives once per request. Keep no cross-request cache, so drive
# changes, repairs and Steam's atomic manifest replacements show up immediately.
library_paths=()
app_exe_table=
prepare_scan() {
  local lib
  while IFS= read -r lib; do library_paths+=("$lib"); done < <(libraries)
  [ "${1:-}" != gamedir ] || return 0
  # Extract all alternatives from the actual launch rows. In Bash 3, doing
  # this inside $(app_state ...) lost the cached value on every subshell exit.
  app_exe_table=$(sed -n -E 's/.*s_exe=([^ ]+) +s_app=([0-9]+) .*/\2 \1/p' "$kit/tools/steam-games.sh")
}

find_manifest() {
  local lib
  app_manifest=
  for lib in "${library_paths[@]}"; do
    if [ -f "$lib/steamapps/appmanifest_$1.acf" ]; then
      app_manifest="$lib/steamapps/appmanifest_$1.acf"
      break
    fi
  done
}

# One manifest read supplies part state, directory, and DLC. Steam Cloud
# restores saves even after deletion, so require the right executable for
# each part. Tools and unlisted apps may have an executable one level down.
read_app() {
  local id=$1 key value flags=0 dir= bt=0 bts=0 known= found= aid exe
  app_status=missing app_folder= app_dlc=
  find_manifest "$id"
  [ -n "$app_manifest" ] || return 0
  while IFS= read -r key; do
    value=${key#* }
    case ${key%% *} in
      installdir) dir=$value ;;
      StateFlags) flags=$value ;;
      BytesToDownload) bt=$value ;;
      BytesToStage) bts=$value ;;
      dlcappid) app_dlc+=" $value" ;;
    esac
  done < <(LC_ALL=C sed -En '
    s/^[[:space:]]*"(StateFlags|BytesToDownload|BytesToStage|dlcappid)"[[:space:]]*"([0-9]+)".*/\1 \2/p
    s/^[[:space:]]*"(installdir)"[[:space:]]*"(.*)".*/\1 \2/p
  ' "$app_manifest")
  if [ -n "$dir" ] && [ -d "${app_manifest%/*}/common/$dir" ]; then
    app_folder="${app_manifest%/*}/common/$dir"
  fi
  [ "${2:-}" != folder ] || return 0
  if [ "$flags" != 4 ] && { [ $((10#$flags & 462592)) -ne 0 ] ||
      [ "$bt" -gt 0 ] || [ "$bts" -gt 0 ] || [ -d "${app_manifest%/*}/downloading/$id" ]; }; then
    app_status=downloading
    return
  fi
  [ -n "$app_folder" ] || return 0
  while read -r aid exe; do
    [ "$aid" = "$id" ] || continue
    known=yes
    if [ -f "$app_folder/$exe" ]; then found=yes; break; fi
  done <<< "$app_exe_table"
  if [ -z "$known" ] && [ -n "$(find "$app_folder" -maxdepth 2 -iname '*.exe' -print -quit 2>/dev/null)" ]; then
    found=yes
  fi
  # A stale UpdateRequired (6) manifest without files is missing, not queued.
  if [ -n "$found" ]; then
    if [ "$flags" = 4 ]; then app_status=installed; else app_status=downloading; fi
  fi
}

# Asks Steam for a missing app. A retained manifest needs validation
# (Steam still believes the game is installed).
request_download() {
  find_manifest "$1"
  if [ -n "$app_manifest" ]; then steam_cmd "steam://validate/$1"; else steam_cmd "steam://install/$1"; fi
}

print_library() {
  local id parts p a st dir list tl seen dlc d own prog entries game_tools tid tool
  game_tools=$(tools)
  while read -r id parts; do
    [ -z "${1:-}" ] || [ "$id" = "$1" ] || continue
    st=missing dir= list= tl= seen=" " dlc=0 own=unknown prog= entries=
    [ "$owned_known" = 1 ] && own=no
    for p in $parts; do
      a=${p%%:*}
      read_app "$a"
      list+="${p#*:}:$app_status,"
      if [ "$app_status" = downloading ] || [ "$st" = missing ]; then st=$app_status; fi
      if [ -z "$dir" ]; then dir=$app_folder; fi
      case "$owned_apps" in *" $a "*) own=yes ;; esac
      for d in $app_dlc; do
        case "$seen" in *" $d "*) ;; *) seen+="$d "; dlc=$((dlc + 1)) ;; esac
      done
      [ -z "$app_manifest" ] || entries+="$a|$app_manifest"$'\n'
    done
    while read -r tid tool; do
      [ "$tid" = "$id" ] || continue
      for p in $tool; do
        read_app "${p%%:*}"
        tl+="${p#*:}:$app_status,"
      done
    done <<< "$game_tools"
    [ -n "${1:-}" ] || [ "$st" != downloading ] || prog=$(game_progress "$entries")
    printf '%s|%s|%s|%s|%s|%s|%s|%s\n' "$id" "$st" "$dir" "${list%,}" "$dlc" "${tl%,}" "$own" "$prog"
  done < <(catalog)
}
# Aggregate live download / staging progress across a game's active appmanifests:
# prints <bytes_down>:<bytes_total>:<bytes_staged>:<bytes_to_stage>:<phase>
# Steam only flushes BytesDownloaded/BytesStaged into appmanifest_*.acf periodically
# (often only between depots), while writing chunks continuously into
# steamapps/downloading/<appid>/. Measuring allocated disk blocks (st_blocks * 512)
# on sparse APFS volumes (plus content_log.txt state/stats) tracks Steam's live
# download progress smoothly every 2 seconds.
game_progress() {
  local apps_list=$1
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
restore_overlay_dlls() {
  local f
  # Siliconium 2026-11-19 builds moved the DLLs aside or put a stand-in there
  for f in GameOverlayRenderer.dll GameOverlayRenderer64.dll; do
    if [ -f "$steamdir/$f.off" ] && { [ ! -f "$steamdir/$f" ] || LC_ALL=C grep -aq SiliconiumNoOverlay "$steamdir/$f"; }; then
      mv -f "$steamdir/$f.off" "$steamdir/$f"
    fi
  done
}
# A campaign's Multiplayer / Zombies button (steam://run/<app>) has Steam start
# that part itself: Steam's launch options of these apps put silrelay.exe in
# front, and tools/steam-relay.sh (beside Steam) starts the part through
# launch.sh, with Siliconium's settings and fixes (tools/silrelay.c).
relay_apps="209650 209660 202970 202990 212910 42700 42710 10180 10190 42680 42690 209160 209170 393080 393100"
relay_setup() {
  local pub="$WINEPREFIX/drive_c/users/Public/Siliconium"
  local id parts p overlay_apps=() launch_apps=$relay_apps
  if ! mkdir -p "$pub/relay" || {
      ! cmp -s "$kit/payload/steam/silrelay.exe" "$pub/silrelay.exe" &&
      ! cp "$kit/payload/steam/silrelay.exe" "$pub/silrelay.exe"
  }; then
    launch_apps=
    printf '%s\n' 'Warning: could not install the Steam mode switch helper.' >&2
  fi
  if ! running; then
    while read -r id parts; do
      for p in $parts; do overlay_apps+=("${p%%:*}"); done
    done < <(catalog)
    /usr/bin/python3 -IB "$kit/tools/steam-launch-options.py" "$steamdir" 'C:\\users\\Public\\Siliconium\\silrelay.exe' \
      $launch_apps --overlay "${overlay_apps[@]}" 2> /dev/null ||
      printf '%s\n' 'Warning: could not update Steam overlay or launch settings.' >&2
  fi
  [ -n "$launch_apps" ] || return 0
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
clear_bo3_audio_env_for_standalone_steam() {
  # Clear BO3-only CoreAudio output pins when opening Steam standalone so a
  # previous BO3 session never leaks its pinned audio interface into other games.
  if [ -z "${SIL_AUDIO_OUTPUT_UID:-}" ] && [ -z "${SIL_AUDIO_FOLLOW_DEFAULT:-}" ]; then
    "$wine" reg delete 'HKCU\Environment' /v __CX_UNIX_SIL_AUDIO_OUTPUT_UID /f > /dev/null 2>&1 || true
    "$wine" reg delete 'HKCU\Environment' /v __CX_UNIX_SIL_AUDIO_FOLLOW_DEFAULT /f > /dev/null 2>&1 || true
  fi
  for _st_rhp in SIL_ROSETTA_HOT_PAGES X87_JIT_HOT_PAGES; do
    if [ -n "${!_st_rhp:-}" ]; then
      "$wine" reg add 'HKCU\Environment' /v "__CX_UNIX_${_st_rhp}" /d "${!_st_rhp}" /f > /dev/null 2>&1 || true
    else
      "$wine" reg delete 'HKCU\Environment' /v "__CX_UNIX_${_st_rhp}" /f > /dev/null 2>&1 || true
    fi
  done
}
start_steam() {
  sil_ext_sync_prefix "$WINEPREFIX" "$wine"
  configure_ds4_env
  configure_ds4_xinput "$WINEPREFIX" "$wine" || printf '%s\n' 'Warning: could not set up PlayStation controller XInput mapping.' >&2
  configure_ds4_cx_env "$WINEPREFIX" || true
  clear_bo3_audio_env_for_standalone_steam
  restore_overlay_dlls
  relay_setup
  refresh_packageinfo_if_stale
  steam_record_session_mark
  (cd "$steamdir" && nohup "$wine" Steam.exe -cef-disable-gpu -cef-disable-gpu-compositing \
    -cef-disable-sandbox "$@" > "$home/logs/steam.log" 2>&1 &)
}
start_steam_checked() {
  local pid rc=0 i tries=${SIL_STEAM_START_CHECK_TRIES:-6} step_s=${SIL_STEAM_START_CHECK_STEP:-0.1}
  sil_ext_sync_prefix "$WINEPREFIX" "$wine"
  configure_ds4_env
  configure_ds4_xinput "$WINEPREFIX" "$wine" || printf '%s\n' 'Warning: could not set up PlayStation controller XInput mapping.' >&2
  configure_ds4_cx_env "$WINEPREFIX" || true
  clear_bo3_audio_env_for_standalone_steam
  restore_overlay_dlls
  relay_setup
  refresh_packageinfo_if_stale
  steam_record_session_mark
  (
    cd "$steamdir" || exit 1
    trap '' HUP
    exec "$wine" Steam.exe -cef-disable-gpu -cef-disable-gpu-compositing \
      -cef-disable-sandbox "$@"
  ) < /dev/null > "$home/logs/steam.log" 2>&1 &
  pid=$!
  for ((i = 0; i < tries; i++)); do
    if ! kill -0 "$pid" 2>/dev/null; then
      wait "$pid" || rc=$?
      [ "$rc" -eq 0 ] && return 0
      die "Could not start Steam for Windows (exit $rc). See logs/steam.log."
    fi
    sleep "$step_s"
  done
  if ! kill -0 "$pid" 2>/dev/null; then
    wait "$pid" || rc=$?
    [ "$rc" -eq 0 ] && return 0
    die "Could not start Steam for Windows (exit $rc). See logs/steam.log."
  fi
  return 0
}
# a URL or command for the Steam that is open (or a new one)
steam_cmd() { (cd "$steamdir" && "$wine" Steam.exe "$@" > /dev/null 2>&1 &); }
steam_cmd_checked() {
  local pid rc=0 i tries=${SIL_STEAM_CMD_CHECK_TRIES:-20} step_s=${SIL_STEAM_CMD_CHECK_STEP:-0.1}
  local cmd_log="$home/logs/steam-console.log"
  (
    cd "$steamdir" || exit 1
    trap '' HUP
    exec "$wine" Steam.exe "$@"
  ) < /dev/null > "$cmd_log" 2>&1 &
  pid=$!
  for ((i = 0; i < tries; i++)); do
    if ! kill -0 "$pid" 2>/dev/null; then
      wait "$pid" || rc=$?
      [ "$rc" -eq 0 ] && return 0
      die "Could not open Steam Console (exit $rc). See logs/steam-console.log."
    fi
    sleep "$step_s"
  done
  if ! kill -0 "$pid" 2>/dev/null; then
    wait "$pid" || rc=$?
    [ "$rc" -eq 0 ] && return 0
    die "Could not open Steam Console (exit $rc). See logs/steam-console.log."
  fi
  return 0
}
wait_steam_console_ipc() {
  local obs_mark=${1:-} tries=${SIL_STEAM_CONSOLE_WAIT_TRIES:-20} step_s=${SIL_STEAM_CONSOLE_WAIT_STEP:-0.25} i
  for ((i = 0; i < tries; i++)); do
    running || return 1
    if [ -n "$obs_mark" ]; then
      steam_session_logged_on "$obs_mark" && return 0
    else
      steam_session_logged_on && return 0
    fi
    sleep "$step_s"
  done
  running || return 1
  if [ -n "$obs_mark" ]; then
    steam_session_logged_on "$obs_mark" && return 0
  else
    steam_session_logged_on && return 0
  fi
  return 2
}
open_steam_console() {
  local wait_rc=0 grace=${SIL_STEAM_CONSOLE_IPC_GRACE:-1} obs_mark="" conn now_sec ready_pid=""
  need_engine
  need_steam
  if running; then
    if ! steam_session_logged_on; then
      # When both launch marker and process age are absent/ambiguous, snapshot
      # the current log offset and wait ONLY for a newly written current-session login.
      if ! steam_session_mark >/dev/null 2>&1 && ! steam_etime_seconds "${STEAM_CLIENT_ETIME:-}" >/dev/null 2>&1; then
        conn=$(steam_connection_mark)
        now_sec=$(date +%s 2>/dev/null || echo 0)
        obs_mark="${conn}:${now_sec}:${STEAM_CLIENT_PID:-0}"
      fi
      step "Waiting for Steam to finish starting..."
      wait_steam_console_ipc "$obs_mark" || wait_rc=$?
      if [ "$wait_rc" -eq 0 ]; then
        ready_pid=${STEAM_CLIENT_PID:-}
        [ "$grace" = 0 ] || sleep "$grace"
        if running; then
          if [ -n "$ready_pid" ] && [ "${STEAM_CLIENT_PID:-}" != "$ready_pid" ]; then
            # Steam.exe restarted during the IPC grace interval: revalidate the new
            # PID's session attribution before forwarding IPC.
            obs_mark=""
            if ! steam_session_logged_on; then
              if ! steam_session_mark >/dev/null 2>&1 && ! steam_etime_seconds "${STEAM_CLIENT_ETIME:-}" >/dev/null 2>&1; then
                conn=$(steam_connection_mark)
                now_sec=$(date +%s 2>/dev/null || echo 0)
                obs_mark="${conn}:${now_sec}:${STEAM_CLIENT_PID:-0}"
              fi
              wait_rc=0
              wait_steam_console_ipc "$obs_mark" || wait_rc=$?
              if [ "$wait_rc" -eq 0 ]; then
                ready_pid=${STEAM_CLIENT_PID:-}
                [ "$grace" = 0 ] || sleep "$grace"
                if ! running; then
                  start_steam_checked -console steam://open/console
                  return 0
                fi
                if [ -n "$ready_pid" ] && [ "${STEAM_CLIENT_PID:-}" != "$ready_pid" ]; then
                  die "Steam restarted while opening Steam Console. Finish signing in to Steam, then try Open Steam Console again."
                fi
                if ! steam_session_logged_on "$obs_mark"; then
                  die "Steam is still starting up or waiting for you to sign in. Finish signing in to Steam, then try Open Steam Console again."
                fi
              elif [ "$wait_rc" -eq 1 ]; then
                start_steam_checked -console steam://open/console
                return 0
              else
                die "Steam restarted while opening Steam Console and is still starting up. Finish signing in to Steam, then try Open Steam Console again."
              fi
            fi
          elif ! steam_session_logged_on "$obs_mark"; then
            die "Steam is still starting up or waiting for you to sign in. Finish signing in to Steam, then try Open Steam Console again."
          fi
          sil_ext_sync_prefix "$WINEPREFIX" "$wine"
          steam_cmd_checked -console steam://open/console
        else
          start_steam_checked -console steam://open/console
        fi
      elif [ "$wait_rc" -eq 1 ]; then
        start_steam_checked -console steam://open/console
      else
        die "Steam is still starting up or waiting for you to sign in. Finish signing in to Steam, then try Open Steam Console again."
      fi
    else
      sil_ext_sync_prefix "$WINEPREFIX" "$wine"
      steam_cmd_checked -console steam://open/console
    fi
  else
    start_steam_checked -console steam://open/console
  fi
}
# Wait for wineserver -w with a bounded deadline. Never kills wineserver itself;
# fails non-zero (127) if the configured wineserver executable is unavailable,
# and escalates TERM -> bounded wait -> KILL -> bounded reap on timeout (never
# an unbounded wait).
wait_wineserver_bounded() {
  local max_tries=${SIL_STEAM_WINESERVER_WAIT_TRIES:-20} step_s=${SIL_STEAM_WINESERVER_WAIT_STEP:-0.5}
  local term_tries=${SIL_STEAM_WINESERVER_TERM_TRIES:-15} term_step=${SIL_STEAM_WINESERVER_TERM_STEP:-0.1}
  local kill_tries=${SIL_STEAM_WINESERVER_KILL_TRIES:-10} kill_step=${SIL_STEAM_WINESERVER_KILL_STEP:-0.05}
  local wpid rc=0 i
  if [ -z "${WINESERVER:-}" ] || [ ! -x "${WINESERVER:-}" ] || [ -d "${WINESERVER:-}" ]; then
    return 127
  fi
  "$WINESERVER" -w >/dev/null 2>&1 &
  wpid=$!
  for ((i = 0; i < max_tries; i++)); do
    if ! kill -0 "$wpid" 2>/dev/null; then
      wait "$wpid" || rc=$?
      return "$rc"
    fi
    sleep "$step_s"
  done
  if ! kill -0 "$wpid" 2>/dev/null; then
    wait "$wpid" || rc=$?
    return "$rc"
  fi
  kill -TERM "$wpid" 2>/dev/null || true
  for ((i = 0; i < term_tries; i++)); do
    if ! kill -0 "$wpid" 2>/dev/null; then
      wait "$wpid" 2>/dev/null || true
      return 124
    fi
    sleep "$term_step"
  done
  if ! kill -0 "$wpid" 2>/dev/null; then
    wait "$wpid" 2>/dev/null || true
    return 124
  fi
  kill -KILL "$wpid" 2>/dev/null || true
  for ((i = 0; i < kill_tries; i++)); do
    if ! kill -0 "$wpid" 2>/dev/null; then
      wait "$wpid" 2>/dev/null || true
      return 124
    fi
    sleep "$kill_step"
  done
  if ! kill -0 "$wpid" 2>/dev/null; then
    wait "$wpid" 2>/dev/null || true
  fi
  return 124
}
# Steam may be saving data or waiting for the player. Never kill a server
# shared by Steam, its helpers and a running game to complete maintenance.
# Positively verifies that Steam.exe AND all prefix-scoped Steam helpers have
# exited before returning 0, failing safely if process inspection fails.
shutdown_steam() {
  local keep_mark=0 i tries=${SIL_STEAM_SHUTDOWN_TRIES:-30} step_s=${SIL_STEAM_SHUTDOWN_STEP:-0.5} st=0
  local probe_errs=0 max_probe_errs=${SIL_STEAM_SHUTDOWN_PROBE_ERRS:-4}
  [ "${1:-}" = "--keep-mark" ] && keep_mark=1
  steam_prefix_processes_state || st=$?
  if [ "$st" -eq 2 ]; then
    die "Could not verify whether Steam is running (process inspection failed). Close Steam manually and try again."
  fi
  if [ "$st" -eq 1 ]; then
    [ "$keep_mark" -eq 1 ] || steam_clear_session_mark
    return 0
  fi
  if [ -n "${STEAM_CLIENT_PID:-}" ]; then
    steam_cmd -shutdown
  fi
  for ((i = 0; i < tries; i++)); do
    st=0
    steam_prefix_processes_state || st=$?
    if [ "$st" -eq 2 ]; then
      probe_errs=$((probe_errs + 1))
      if [ "$probe_errs" -ge "$max_probe_errs" ]; then
        die "Could not verify Steam shutdown (process inspection failed). Close Steam manually and try again."
      fi
      sleep "$step_s"
      continue
    fi
    probe_errs=0
    if [ "$st" -eq 1 ]; then
      [ "$keep_mark" -eq 1 ] || steam_clear_session_mark
      return 0
    fi
    sleep "$step_s"
  done
  st=0
  steam_prefix_processes_state || st=$?
  if [ "$st" -eq 2 ]; then
    die "Could not verify Steam shutdown (process inspection failed). Close Steam manually and try again."
  fi
  if [ "$st" -eq 0 ]; then
    die "Steam is still running. Finish any open game and close Steam before retrying."
  fi
  [ "$keep_mark" -eq 1 ] || steam_clear_session_mark
  return 0
}
# Atomically strip only "Accounts" and "ConnectCache" blocks from Steam's
# config/config.vdf while preserving all other settings verbatim.
# Handles UTF-8 BOM safely and fails non-zero on read errors, non-regular files,
# write errors, or malformed VDF (preserving the original file untouched).
strip_steam_config_auth() {
  local cfg=$1
  if [ ! -e "$cfg" ] && [ ! -L "$cfg" ]; then
    return 0
  fi
  if [ -L "$cfg" ] || [ ! -f "$cfg" ]; then
    printf 'ERROR: Refusing to modify non-regular Steam config.vdf.\n' >&2
    return 1
  fi
  /usr/bin/python3 -I - "$cfg" <<'PY'
import os, stat, sys, tempfile

path = sys.argv[1]
try:
    st = os.lstat(path)
    if not stat.S_ISREG(st.st_mode):
        sys.stderr.write("ERROR: Steam config.vdf is not a regular file.\n")
        sys.exit(1)
    with open(path, "r", encoding="utf-8", errors="surrogateescape") as f:
        raw_text = f.read()
except OSError as exc:
    sys.stderr.write(f"ERROR: Could not read Steam config.vdf: {exc.strerror or exc}\n")
    sys.exit(1)

has_bom = raw_text.startswith("\ufeff")
text = raw_text[1:] if has_bom else raw_text
n = len(text)
remove_spans = []

def skip_ws_comments(pos):
    while pos < n:
        ch = text[pos]
        if ch in " \t\r\n":
            pos += 1
        elif ch == "/" and pos + 1 < n and text[pos + 1] == "/":
            nl = text.find("\n", pos + 2)
            pos = n if nl == -1 else nl + 1
        else:
            break
    return pos

def parse_quoted(pos):
    if pos >= n or text[pos] != '"':
        return None, pos
    pos += 1
    chars = []
    while pos < n:
        ch = text[pos]
        if ch == "\\" and pos + 1 < n:
            chars.append(text[pos + 1])
            pos += 2
        elif ch == '"':
            return "".join(chars), pos + 1
        else:
            chars.append(ch)
            pos += 1
    return None, pos

def expand_span_to_lines(start, end):
    ls = text.rfind("\n", 0, start)
    ls = 0 if ls == -1 else ls + 1
    if text[ls:start].strip(" \t") == "":
        start = ls
    while end < n and text[end] in " \t":
        end += 1
    if end < n and text[end] == "\r":
        end += 1
    if end < n and text[end] == "\n":
        end += 1
    return start, end

def parse_entries(pos, stop_brace):
    while True:
        pos = skip_ws_comments(pos)
        if pos >= n:
            return pos, not stop_brace
        if text[pos] == "}":
            return (pos + 1, True) if stop_brace else (pos, False)
        key_start = pos
        key, pos = parse_quoted(pos)
        if key is None:
            return pos, False
        pos = skip_ws_comments(pos)
        if pos >= n:
            return pos, False
        strip_key = key.lower() in ("accounts", "connectcache")
        if text[pos] == "{":
            val_pos, ok = parse_entries(pos + 1, True)
            if not ok:
                return val_pos, False
            if strip_key:
                remove_spans.append(expand_span_to_lines(key_start, val_pos))
            pos = val_pos
        elif text[pos] == '"':
            val, val_pos = parse_quoted(pos)
            if val is None:
                return val_pos, False
            if strip_key:
                remove_spans.append(expand_span_to_lines(key_start, val_pos))
            pos = val_pos
        else:
            return pos, False

_, ok = parse_entries(0, False)
if not ok:
    sys.stderr.write("ERROR: Steam config.vdf is malformed; left untouched.\n")
    sys.exit(1)
if not remove_spans:
    sys.exit(0)

# Merge overlapping/nested spans (e.g. ConnectCache inside Accounts) cleanly.
remove_spans.sort()
merged = []
for s, e in remove_spans:
    if merged and s <= merged[-1][1]:
        if e > merged[-1][1]:
            merged[-1] = (merged[-1][0], e)
    else:
        merged.append((s, e))

parts = []
cur = 0
for s, e in merged:
    parts.append(text[cur:s])
    cur = e
parts.append(text[cur:])
new_text = ("\ufeff" if has_bom else "") + "".join(parts)
if new_text == raw_text:
    sys.exit(0)

tmp = ""
try:
    fd, tmp = tempfile.mkstemp(prefix=".sil-vdf-", dir=os.path.dirname(path))
    os.chmod(tmp, stat.S_IMODE(st.st_mode))
    with os.fdopen(fd, "w", encoding="utf-8", errors="surrogateescape") as f:
        f.write(new_text)
    os.replace(tmp, path)
except OSError as exc:
    sys.stderr.write(f"ERROR: Could not write Steam config.vdf: {exc.strerror or exc}\n")
    sys.exit(1)
finally:
    if tmp and os.path.exists(tmp):
        try:
            os.unlink(tmp)
        except OSError:
            pass
PY
}
# Reset Steam auto-login registry keys directly in user.reg when Wine is absent.
# Fails non-zero on read/write errors or non-regular files.
reset_steam_user_reg_offline() {
  local reg=$1
  if [ ! -e "$reg" ] && [ ! -L "$reg" ]; then
    return 0
  fi
  if [ -L "$reg" ] || [ ! -f "$reg" ]; then
    printf 'ERROR: Refusing to modify non-regular user.reg.\n' >&2
    return 1
  fi
  /usr/bin/python3 -I - "$reg" <<'PY'
import os, stat, sys, tempfile

path = sys.argv[1]
try:
    st = os.lstat(path)
    if not stat.S_ISREG(st.st_mode):
        sys.stderr.write("ERROR: Steam user.reg is not a regular file.\n")
        sys.exit(1)
    with open(path, "r", encoding="utf-8", errors="surrogateescape") as f:
        lines = f.readlines()
except OSError as exc:
    sys.stderr.write(f"ERROR: Could not read Steam user.reg: {exc.strerror or exc}\n")
    sys.exit(1)

steam_updates = {
    '"AutoLoginUser"': '"AutoLoginUser"=""\n',
    '"RememberPassword"': '"RememberPassword"=dword:00000000\n',
    '"AlreadyRetriedOfflineMode"': '"AlreadyRetriedOfflineMode"=dword:00000000\n',
}
active_updates = {
    '"ActiveUser"': '"ActiveUser"=dword:00000000\n',
    '"pid"': '"pid"=dword:00000000\n',
}

section = None
changed = False
out = []
for line in lines:
    stripped = line.strip()
    if stripped.startswith("["):
        low = stripped.lower()
        if low == "[software\\\\valve\\\\steam]" or low.startswith("[software\\\\valve\\\\steam] "):
            section = "steam"
        elif low == "[software\\\\valve\\\\steam\\\\activeprocess]" or low.startswith("[software\\\\valve\\\\steam\\\\activeprocess] "):
            section = "active"
        else:
            section = None
        out.append(line)
        continue
    table = steam_updates if section == "steam" else (active_updates if section == "active" else None)
    if table is not None and "=" in stripped:
        key = stripped.split("=", 1)[0].strip()
        matched = None
        for k, replacement in table.items():
            if key.lower() == k.lower():
                matched = replacement
                break
        if matched is not None:
            if line != matched:
                changed = True
            out.append(matched)
            continue
    out.append(line)

if not changed:
    sys.exit(0)

tmp = ""
try:
    fd, tmp = tempfile.mkstemp(prefix=".sil-reg-", dir=os.path.dirname(path))
    os.chmod(tmp, stat.S_IMODE(st.st_mode))
    with os.fdopen(fd, "w", encoding="utf-8", errors="surrogateescape") as f:
        f.writelines(out)
    os.replace(tmp, path)
except OSError as exc:
    sys.stderr.write(f"ERROR: Could not write Steam user.reg: {exc.strerror or exc}\n")
    sys.exit(1)
finally:
    if tmp and os.path.exists(tmp):
        try:
            os.unlink(tmp)
        except OSError:
            pass
PY
}
# Classify user.reg without conflating absent (ENOENT) with inaccessible
# (EACCES) or non-regular (symlink/directory/FIFO). Prints one of:
#   absent | regular | nonreg | inaccessible
inspect_steam_user_reg() {
  local reg=$1
  /usr/bin/python3 -I - "$reg" <<'PY'
import errno, os, stat, sys

path = sys.argv[1]
try:
    st = os.lstat(path)
except FileNotFoundError:
    print("absent")
    sys.exit(0)
except OSError:
    print("inaccessible")
    sys.exit(0)

if not stat.S_ISREG(st.st_mode):
    print("nonreg")
    sys.exit(0)

try:
    with open(path, "rb"):
        pass
except OSError:
    print("inaccessible")
    sys.exit(0)

print("regular")
PY
}
# Post-verify all Steam logout invariants after flushing registry changes (H3):
# - Distinguishes absent (ENOENT) from inaccessible (EACCES/OSError)
# - Confirms mandatory auth artifacts (including symlink/file htmlcache) are gone
# - Re-parses config/config.vdf to confirm no Accounts or ConnectCache keys remain
# - Inspects user.reg to confirm AutoLoginUser, RememberPassword,
#   AlreadyRetriedOfflineMode, ActiveProcess\ActiveUser, and ActiveProcess\pid
#   are actually cleared on disk (catching silent no-op Wine reg calls)
verify_steam_logout_state() {
  local h=$1 pref=$2 sdir=$3 reg_used_wine=${4:-0} had_user_reg=${5:-0}
  /usr/bin/python3 -I - "$h" "$pref" "$sdir" "$reg_used_wine" "$had_user_reg" <<'PY'
import errno, os, re, stat, sys

home_dir, prefix_dir, steam_dir, reg_used_wine_s, had_user_reg_s = sys.argv[1:6]
reg_used_wine = (reg_used_wine_s == "1")
had_user_reg = (had_user_reg_s == "1")
errors = []

def check_absent(path, label):
    try:
        os.lstat(path)
    except FileNotFoundError:
        return
    except NotADirectoryError:
        return
    except OSError as exc:
        errors.append(f"{label} is inaccessible ({exc.strerror or exc})")
        return
    errors.append(f"{label} still present")

def check_optional_dir_accessible(path, label):
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        return False
    except OSError as exc:
        errors.append(f"{label} is inaccessible ({exc.strerror or exc})")
        return False
    if not stat.S_ISDIR(st.st_mode):
        errors.append(f"{label} is not a directory")
        return False
    return True

# 1. Session & cache files
check_absent(os.path.join(home_dir, "cache", "steam-session.mark"), "steam-session.mark")
check_absent(os.path.join(home_dir, "cache", "steam-license.stamp"), "steam-license.stamp")

# 2. Core Steam auth files & directory accessibility
if check_optional_dir_accessible(os.path.join(steam_dir, "config"), "config directory"):
    check_absent(os.path.join(steam_dir, "config", "loginusers.vdf"), "loginusers.vdf")
if check_optional_dir_accessible(os.path.join(steam_dir, "logs"), "logs directory"):
    check_absent(os.path.join(steam_dir, "logs", "connection_log.txt"), "connection_log.txt")
if check_optional_dir_accessible(os.path.join(steam_dir, "appcache"), "appcache directory"):
    check_absent(os.path.join(steam_dir, "appcache", "packageinfo.vdf"), "packageinfo.vdf")

# 3. Sentry files (ssfn*)
try:
    steam_entries = os.listdir(steam_dir)
except OSError as exc:
    errors.append(f"Steam directory is inaccessible ({exc.strerror or exc})")
    steam_entries = []
for name in steam_entries:
    if name.startswith("ssfn"):
        full = os.path.join(steam_dir, name)
        try:
            st = os.lstat(full)
        except FileNotFoundError:
            continue
        except OSError as exc:
            errors.append(f"{name} is inaccessible ({exc.strerror or exc})")
            continue
        if not stat.S_ISDIR(st.st_mode):
            errors.append(f"sentry file {name} still present")

# 4. Per-user local.vdf and htmlcache (strict intermediate directory containment, H3-A)
drive_c_dir = os.path.join(prefix_dir, "drive_c")
users_dir = os.path.join(drive_c_dir, "users")
if check_optional_dir_accessible(drive_c_dir, "Wine drive_c directory") and check_optional_dir_accessible(users_dir, "Wine users directory"):
    try:
        user_entries = os.listdir(users_dir)
    except OSError as exc:
        errors.append(f"Wine users directory is inaccessible ({exc.strerror or exc})")
        user_entries = []
    for u in user_entries:
        u_path = os.path.join(users_dir, u)
        try:
            u_st = os.lstat(u_path)
        except FileNotFoundError:
            continue
        except OSError as exc:
            errors.append(f"user directory {u} is inaccessible ({exc.strerror or exc})")
            continue
        if not stat.S_ISDIR(u_st.st_mode):
            continue
        cur = u_path
        steam_local_exists = True
        for part in ("AppData", "Local", "Steam"):
            cur = os.path.join(cur, part)
            try:
                pst = os.lstat(cur)
            except FileNotFoundError:
                steam_local_exists = False
                break
            except OSError as exc:
                errors.append(f"user {u} Steam AppData is inaccessible ({exc.strerror or exc})")
                steam_local_exists = False
                break
            if stat.S_ISLNK(pst.st_mode):
                errors.append(f"user {u} {part} is a symlink")
                steam_local_exists = False
                break
            if not stat.S_ISDIR(pst.st_mode):
                errors.append(f"user {u} {part} is not a directory")
                steam_local_exists = False
                break
        if steam_local_exists:
            check_absent(os.path.join(cur, "local.vdf"), f"{u}/local.vdf")
            check_absent(os.path.join(cur, "htmlcache"), f"{u}/htmlcache")

# 5. Re-parse config/config.vdf to confirm no Accounts or ConnectCache blocks remain
cfg_path = os.path.join(steam_dir, "config", "config.vdf")
try:
    cfg_st = os.lstat(cfg_path)
except FileNotFoundError:
    cfg_st = None
except NotADirectoryError:
    cfg_st = None
except OSError as exc:
    errors.append(f"config.vdf is inaccessible ({exc.strerror or exc})")
    cfg_st = None

if cfg_st is not None:
    if not stat.S_ISREG(cfg_st.st_mode):
        errors.append("config.vdf is not a regular file")
    else:
        try:
            with open(cfg_path, "r", encoding="utf-8", errors="surrogateescape") as f:
                raw_text = f.read()
        except OSError as exc:
            errors.append(f"config.vdf is unreadable ({exc.strerror or exc})")
            raw_text = None
        if raw_text is not None:
            text = raw_text[1:] if raw_text.startswith("\ufeff") else raw_text
            n = len(text)
            found_auth_keys = []

            def skip_ws_comments(pos):
                while pos < n:
                    ch = text[pos]
                    if ch in " \t\r\n":
                        pos += 1
                    elif ch == "/" and pos + 1 < n and text[pos + 1] == "/":
                        nl = text.find("\n", pos + 2)
                        pos = n if nl == -1 else nl + 1
                    else:
                        break
                return pos

            def parse_quoted(pos):
                if pos >= n or text[pos] != '"':
                    return None, pos
                pos += 1
                chars = []
                while pos < n:
                    ch = text[pos]
                    if ch == "\\" and pos + 1 < n:
                        chars.append(text[pos + 1])
                        pos += 2
                    elif ch == '"':
                        return "".join(chars), pos + 1
                    else:
                        chars.append(ch)
                        pos += 1
                return None, pos

            def parse_entries(pos, stop_brace):
                while True:
                    pos = skip_ws_comments(pos)
                    if pos >= n:
                        return pos, not stop_brace
                    if text[pos] == "}":
                        return (pos + 1, True) if stop_brace else (pos, False)
                    key, pos = parse_quoted(pos)
                    if key is None:
                        return pos, False
                    pos = skip_ws_comments(pos)
                    if pos >= n:
                        return pos, False
                    if key.lower() in ("accounts", "connectcache"):
                        found_auth_keys.append(key)
                    if text[pos] == "{":
                        pos, ok = parse_entries(pos + 1, True)
                        if not ok:
                            return pos, False
                    elif text[pos] == '"':
                        val, pos = parse_quoted(pos)
                        if val is None:
                            return pos, False
                    else:
                        return pos, False

            _, ok = parse_entries(0, False)
            if not ok:
                errors.append("config.vdf failed post-verification parse")
            elif found_auth_keys:
                errors.append(f"config.vdf still contains {found_auth_keys[0]}")

# 6. Post-verify user.reg final registry state (H3-B: fail if pre-existing user.reg disappeared)
reg_path = os.path.join(prefix_dir, "user.reg")
try:
    reg_st = os.lstat(reg_path)
except FileNotFoundError:
    reg_st = None
    if had_user_reg or reg_used_wine:
        errors.append("user.reg disappeared during logout")
except OSError as exc:
    errors.append(f"user.reg is inaccessible ({exc.strerror or exc})")
    reg_st = None

if reg_st is not None:
    if not stat.S_ISREG(reg_st.st_mode):
        errors.append("user.reg is not a regular file")
    else:
        try:
            with open(reg_path, "r", encoding="utf-8", errors="surrogateescape") as f:
                reg_lines = f.readlines()
        except OSError as exc:
            errors.append(f"user.reg is unreadable ({exc.strerror or exc})")
            reg_lines = None
        if reg_lines is not None:
            section = None
            seen_steam = {}
            seen_active = {}
            dword_re = re.compile(r"^dword:([0-9a-fA-F]+)$")
            for idx, line in enumerate(reg_lines):
                if idx == 0 and line.startswith("\ufeff"):
                    line = line[1:]
                stripped = line.strip()
                if stripped.startswith("["):
                    low = stripped.lower()
                    if low == "[software\\\\valve\\\\steam]" or low.startswith("[software\\\\valve\\\\steam] "):
                        section = "steam"
                    elif low == "[software\\\\valve\\\\steam\\\\activeprocess]" or low.startswith("[software\\\\valve\\\\steam\\\\activeprocess] "):
                        section = "active"
                    else:
                        section = None
                    continue
                if section is None or "=" not in stripped:
                    continue
                k_raw, v_raw = stripped.split("=", 1)
                k = k_raw.strip().lower()
                v = v_raw.strip()
                if section == "steam":
                    if k == '"autologinuser"':
                        seen_steam[k] = v
                        if v != '""':
                            errors.append("user.reg AutoLoginUser was not cleared")
                    elif k in ('"rememberpassword"', '"alreadyretriedofflinemode"'):
                        seen_steam[k] = v
                        m = dword_re.match(v)
                        if not m or int(m.group(1), 16) != 0:
                            errors.append(f"user.reg {k.strip(chr(34))} was not reset to 0")
                elif section == "active":
                    if k in ('"activeuser"', '"pid"'):
                        seen_active[k] = v
                        m = dword_re.match(v)
                        if not m or int(m.group(1), 16) != 0:
                            errors.append(f"user.reg ActiveProcess {k.strip(chr(34))} was not reset to 0")
            if reg_used_wine:
                for req_k in ('"autologinuser"', '"rememberpassword"', '"alreadyretriedofflinemode"'):
                    if req_k not in seen_steam:
                        errors.append(f"user.reg missing cleared {req_k.strip(chr(34))} after Wine reg update")
                for req_k in ('"activeuser"', '"pid"'):
                    if req_k not in seen_active:
                        errors.append(f"user.reg missing cleared ActiveProcess {req_k.strip(chr(34))} after Wine reg update")

if errors:
    for err in errors:
        print(err)
    sys.exit(1)
sys.exit(0)
PY
}
# Steam drops commands while it is starting. Reusing a signed-in client
# needs no new log line. A fresh client must produce its own login.
ensure_running() {
  local mark=0:0 tries=360 started=0 i
  [ "${1:-}" != optional ] || tries=180
  if [ "${1:-}" = reconnect ]; then
    # Steam writes Logging Off a few seconds before its process exits.
    # Do not send a launch command to a client that is shutting down.
    for ((i=0; i<20; i++)); do
      running || break
      steam_logged_on && return 0
      sleep 0.25
    done
  fi
  if ! running; then
    mark=$(steam_connection_mark)
    step "Starting Steam for Windows…"
    if [ -n "${1:-}" ]; then start_steam -silent; else start_steam; fi
    started=1
  elif steam_logged_on; then
    return 0
  fi
  step "Waiting for Steam to sign in…"
  if ! steam_wait_login "$mark" "$tries"; then
    [ "${1:-}" != optional ] || return 1
    if running; then steam_cmd steam://open/main; fi
    die "Steam didn't sign in. Open Steam, sign in and try again."
  fi
  # Keep the existing grace period for download and store URLs.
  if [ "$started" = 1 ] && [ -z "${1:-}" ]; then sleep 2; fi
  return 0
}
need_engine() { [ -x "$wine" ] || die "Siliconium engine is not installed: install the Siliconium engine first"; }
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
# Sync allowlisted core Wine Unix modules (winemac.so, ntdll.so) into $engine
# so Open Steam receives updated window/webhelper fixes without requiring a
# separate classic game launch first (mirrors kit/battlenet.sh).
steam_sync_own_engine_module() {   # <module_name>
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
  library|lookup|state|gamedir|detect) prepare_scan "$1" ;;
  setup|open|open-console|console|quit|logout|add-library|remove-library|download|cancel-download|download-all|download-tool|store|workshop|sync-ownership|start|ready|launch)
    acquire_steam_lifecycle_lock "$1"
    case "$1" in
      quit|logout) ;;
      *)
        [ -f "$kit/tools/sync-dxmt.sh" ] && . "$kit/tools/sync-dxmt.sh" && install_own_winemetal || true
        steam_sync_own_engine_module winemac.so || true
        steam_sync_own_engine_module ntdll.so || true
        ;;
    esac
    ;;
esac

case "${1:-}" in
status)
  [ -f "$steamdir/Steam.exe" ] && echo "steam=installed" || echo "steam=missing"
  steam_logged_on && echo "signedin=yes" || echo "signedin=no"
  running && echo "running=yes" || echo "running=no"
  ;;
library)
  load_owned
  print_library
  ;;
lookup)
  [ -f "$steamdir/Steam.exe" ] && echo "steam=installed" || echo "steam=missing"
  print_library "${2:?id}"
  ;;
detect)
  shift
  for a in "$@"; do
    case "$a" in ''|*[!0-9]*) die "invalid app id" ;; esac
    read_app "$a"
    if [ "$app_status" = installed ]; then printf '%s|%s\n' "$a" "$app_folder"; fi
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
    # grep reads the file itself: `strings | grep -q` ends strings early with
    # SIGPIPE, which pipefail counts as a failure (exit 141).
    LC_ALL=C grep -aq "Valve Corp" "$downloads/SteamSetup.exe" || { rm -f "$downloads/SteamSetup.exe"; die "unexpected Steam installer"; }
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
  need_engine
  need_steam
  if running; then
    sil_ext_sync_prefix "$WINEPREFIX" "$wine"
    steam_cmd steam://open/main
  else
    start_steam
  fi
  ;;
open-console|console)
  open_steam_console
  ;;
quit)
  need_steam
  if running; then shutdown_steam; fi
  ;;
logout)
  need_steam
  logout_st=0
  steam_prefix_processes_state || logout_st=$?
  if [ "$logout_st" -eq 2 ]; then
    die "Could not verify whether Steam is running (process inspection failed). Close Steam manually and try again."
  fi
  if [ "$logout_st" -eq 0 ]; then
    if [ -n "${STEAM_CLIENT_PID:-}" ]; then
      need_engine
    fi
    step "Closing Steam for Windows..."
    shutdown_steam --keep-mark
  fi
  # Quiesce the prefix Wine server BEFORE mutating any auth file, VDF, or registry key (H4).
  ws_rc=0
  wait_wineserver_bounded || ws_rc=$?
  if [ "$ws_rc" -eq 127 ]; then
    die "Steam Wine server is unavailable; cannot verify that Steam has finished closing. Reinstall the Siliconium engine and try again."
  elif [ "$ws_rc" -eq 124 ]; then
    die "Steam is still closing in the background (timed out waiting for Wine server). Wait a moment and try again."
  elif [ "$ws_rc" -ne 0 ]; then
    die "Could not verify that Steam's Wine server stopped (exit $ws_rc). Close Steam manually and try again."
  fi

  step "Clearing saved Steam sign-in..."
  logout_errors=()
  logout_rm_file() {
    local target=$1 label=$2
    if [ -e "$target" ] || [ -L "$target" ]; then
      if ! rm -f "$target" 2>/dev/null || [ -e "$target" ] || [ -L "$target" ]; then
        logout_errors+=("could not remove $label")
      fi
    fi
  }
  logout_rm_path() {
    local target=$1 label=$2
    if [ -L "$target" ]; then
      if ! rm -f "$target" 2>/dev/null || [ -L "$target" ]; then
        logout_errors+=("could not remove $label")
      fi
    elif [ -d "$target" ]; then
      if ! rm -rf "$target" 2>/dev/null || [ -e "$target" ] || [ -L "$target" ]; then
        logout_errors+=("could not remove $label")
      fi
    elif [ -e "$target" ]; then
      if ! rm -f "$target" 2>/dev/null || [ -e "$target" ] || [ -L "$target" ]; then
        logout_errors+=("could not remove $label")
      fi
    fi
  }

  logout_rm_file "$home/cache/steam-session.mark" "steam-session.mark"
  logout_rm_file "$steamdir/config/loginusers.vdf" "loginusers.vdf"
  if [ -L "$WINEPREFIX/drive_c" ]; then
    logout_errors+=("Wine drive_c directory is a symlink")
  elif [ -d "$WINEPREFIX/drive_c" ]; then
    if [ -L "$WINEPREFIX/drive_c/users" ]; then
      logout_errors+=("Wine users directory is a symlink")
    elif [ -d "$WINEPREFIX/drive_c/users" ]; then
      for udir in "$WINEPREFIX"/drive_c/users/*; do
        [ -d "$udir" ] && [ ! -L "$udir" ] || continue
        uname=$(basename -- "$udir")
        u_cur="$udir"
        u_chain_ok=1
        for u_part in AppData Local Steam; do
          u_cur="$u_cur/$u_part"
          if [ -L "$u_cur" ]; then
            logout_errors+=("user $uname $u_part is a symlink")
            u_chain_ok=0
            break
          elif [ ! -e "$u_cur" ]; then
            u_chain_ok=0
            break
          elif [ ! -d "$u_cur" ]; then
            logout_errors+=("user $uname $u_part is not a directory")
            u_chain_ok=0
            break
          fi
        done
        if [ "$u_chain_ok" -eq 1 ]; then
          logout_rm_file "$u_cur/local.vdf" "local.vdf"
          logout_rm_path "$u_cur/htmlcache" "htmlcache"
        fi
      done
    fi
  fi
  for f in "$steamdir"/ssfn*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    [ -d "$f" ] && [ ! -L "$f" ] && continue
    logout_rm_file "$f" "$(basename -- "$f")"
  done
  if ! strip_steam_config_auth "$steamdir/config/config.vdf"; then
    logout_errors+=("could not clear saved account blocks from config.vdf")
  fi
  logout_rm_file "$steamdir/appcache/packageinfo.vdf" "packageinfo.vdf"
  logout_rm_file "$home/cache/steam-license.stamp" "steam-license.stamp"
  logout_rm_file "$steamdir/logs/connection_log.txt" "connection_log.txt"

  reg_used_wine=0
  had_user_reg=0
  user_reg_state=$(inspect_steam_user_reg "$WINEPREFIX/user.reg")
  case "$user_reg_state" in
    absent)
      ;;
    nonreg)
      logout_errors+=("user.reg is not a regular file")
      ;;
    inaccessible)
      logout_errors+=("user.reg is inaccessible")
      ;;
    regular)
      had_user_reg=1
      if [ -x "$wine" ]; then
        reg_ok=1
        "$wine" reg add 'HKCU\Software\Valve\Steam' /v AutoLoginUser /t REG_SZ /d "" /f >/dev/null 2>&1 || reg_ok=0
        "$wine" reg add 'HKCU\Software\Valve\Steam' /v RememberPassword /t REG_DWORD /d 0 /f >/dev/null 2>&1 || reg_ok=0
        "$wine" reg add 'HKCU\Software\Valve\Steam' /v AlreadyRetriedOfflineMode /t REG_DWORD /d 0 /f >/dev/null 2>&1 || reg_ok=0
        "$wine" reg add 'HKCU\Software\Valve\Steam\ActiveProcess' /v ActiveUser /t REG_DWORD /d 0 /f >/dev/null 2>&1 || reg_ok=0
        "$wine" reg add 'HKCU\Software\Valve\Steam\ActiveProcess' /v pid /t REG_DWORD /d 0 /f >/dev/null 2>&1 || reg_ok=0
        if [ "$reg_ok" -ne 1 ]; then
          logout_errors+=("could not reset Steam registry keys via Wine")
        else
          reg_used_wine=1
        fi
        # Always bound-wait wineserver after any Wine reg invocation, including partial failure (H4-B).
        ws_post_rc=0
        wait_wineserver_bounded || ws_post_rc=$?
        if [ "$ws_post_rc" -ne 0 ]; then
          logout_errors+=("timed out waiting for Steam Wine server to flush registry changes")
        fi
      else
        if ! reset_steam_user_reg_offline "$WINEPREFIX/user.reg"; then
          logout_errors+=("could not reset Steam registry keys in user.reg")
        fi
      fi
      ;;
    *)
      logout_errors+=("could not inspect user.reg")
      ;;
  esac

  # Also clear any synced Steam auto-login keys and registry signatures in isolated Steam DX12 prefixes.
  for steam_bridge_pfx in "$home/prefix-mw19-steam-native" "$home/prefix-mw19-steam-crossarch" "$home/prefix-coldwar-steam-crossarch"; do
    [ ! -L "$steam_bridge_pfx" ] || { logout_errors+=("refused symlinked bridge prefix $(basename -- "$steam_bridge_pfx")"); continue; }
    if [ -f "$steam_bridge_pfx/user.reg" ] && [ ! -L "$steam_bridge_pfx/user.reg" ]; then
      if ! reset_steam_user_reg_offline "$steam_bridge_pfx/user.reg"; then
        logout_errors+=("could not reset Steam registry keys in $(basename -- "$steam_bridge_pfx")/user.reg")
      fi
    fi
    for _reg_sig in "$steam_bridge_pfx/.sil-mw19-steam-reg-sig" "$steam_bridge_pfx/.sil-coldwar-steam-reg-sig"; do
      if [ -f "$_reg_sig" ] && [ ! -L "$_reg_sig" ]; then
        rm -f "$_reg_sig" || logout_errors+=("could not clear $(basename -- "$_reg_sig") in $(basename -- "$steam_bridge_pfx")")
      fi
    done
  done

  # Post-verification (H3): confirm absent auth files, clean config.vdf, and flushed user.reg values.
  verify_out=""
  if ! verify_out=$(verify_steam_logout_state "$home" "$WINEPREFIX" "$steamdir" "$reg_used_wine" "$had_user_reg"); then
    while IFS= read -r vline; do
      [ -n "$vline" ] && logout_errors+=("$vline")
    done <<< "$verify_out"
    [ "${#logout_errors[@]}" -gt 0 ] || logout_errors+=("post-verification failed")
  fi

  if [ "${#logout_errors[@]}" -gt 0 ]; then
    die "Steam logout was incomplete (${logout_errors[0]}). Close Steam, check folder permissions, and try again."
  fi
  step "Logged out of Steam"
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
    shutdown_steam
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
    shutdown_steam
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
  if running; then sil_ext_sync_prefix "$WINEPREFIX" "$wine"; fi
  ensure_running
  prepare_scan
  step "Opening Steam install dialog…"
  for a in $apps; do
    read_app "$a"
    [ "$app_status" = missing ] || continue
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
  prepare_scan
  # Recheck each individual copy after shutdown. A finished download on a
  # different drive or an installed game's update must keep its manifest.
  incomplete_copy() {
    local dir=$1 id=$2 flags
    manifest="$dir/appmanifest_$id.acf"
    if [ ! -f "$manifest" ]; then
      [ -d "$dir/downloading/$id" ]
      return
    fi
    flags=$(LC_ALL=C sed -En 's/^[[:space:]]*"StateFlags"[[:space:]]*"([0-9]+)".*/\1/p' "$manifest")
    [[ "$flags" =~ ^[0-9]{1,10}$ ]] || return 1
    [ $((10#$flags & 4)) -eq 0 ]
  }
  pending=0
  for a in $apps; do
    for lib in "${library_paths[@]}"; do
      if incomplete_copy "$lib/steamapps" "$a"; then pending=1; break 2; fi
    done
  done
  if [ "$pending" = 0 ]; then
    step "No incomplete Steam install to cancel. Manage installed game updates in Steam."
    exit 0
  fi
  was_running=0
  if running; then
    was_running=1
    step "Stopping Steam download…"
    shutdown_steam
  fi
  step "Cleaning up incomplete download files…"
  for a in $apps; do
    for lib in "${library_paths[@]}"; do
      dir="$lib/steamapps"
      incomplete_copy "$dir" "$a" || continue
      rm -f "$manifest" "$dir/downloading/state_${a}_"* || die "Could not remove the incomplete manifest"
      rm -rf "$dir/downloading/$a" "$dir/temp/$a" || die "Could not remove the incomplete download"
    done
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
  shift || true
  approved_games=""
  allow_protected=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --games) approved_games="${2:-}"; shift 2 || break ;;
      --allow-protected) allow_protected="${2:-}"; shift 2 || break ;;
      *) shift ;;
    esac
  done
  if running; then sil_ext_sync_prefix "$WINEPREFIX" "$wine"; fi
  ensure_running
  prepare_scan
  load_owned
  # Steam queues the downloads; its install dialogs come one after another
  # (skip games the account does not own when ownership is known).
  # Anti-cheat ban-risk titles (mw19, coldwar) require explicit per-invocation
  # authorization via --allow-protected so ownership/state races never bypass
  # the mandatory confirmation sheet.
  while read -r id parts; do
    if [ -n "$approved_games" ]; then
      case ",$approved_games," in
        *",$id,"*) ;;
        *) continue ;;
      esac
    fi
    case "$id" in
      mw19|coldwar)
        case ",$allow_protected," in
          *",$id,"*) ;;
          *) continue ;;
        esac ;;
    esac
    if [ "$owned_known" = 1 ]; then
      owned=no
      for p in $parts; do
        case "$owned_apps" in *" ${p%%:*} "*) owned=yes; break ;; esac
      done
      [ "$owned" = yes ] || continue
    fi
    for p in $parts; do
      a=${p%%:*}
      read_app "$a"
      [ "$app_status" = missing ] || continue
      step "Asking Steam to download $id ($a)"
      request_download "$a"; sleep 4
    done
  done < <(catalog)
  step "Confirm each download in Steam's window"
  ;;
# A game's tools (Black Ops III: Mod Tools), only when asked for: Steam's
# install dialog for that app (Steam checks the account may have it)
download-tool)
  need_steam
  a=$(tool_of "${2:-}"); [ -n "$a" ] || die "no tools for: ${2:-}"
  if running; then sil_ext_sync_prefix "$WINEPREFIX" "$wine"; fi
  ensure_running
  prepare_scan
  step "Opening Steam install dialog for Mod Tools…"
  read_app "$a"
  if [ "$app_status" = missing ]; then request_download "$a"; fi
  ;;
store)
  need_steam
  if [ "${2:-}" = "bo7" ]; then
    main=1938090
  elif [ "${2:-}" = "bo6" ]; then
    main=4384550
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
    shutdown_steam
  fi
  rm -f "$steamdir/appcache/packageinfo.vdf" "$home/cache/steam-license.stamp"
  step "Syncing owned games with Steam"
  mark=$(steam_connection_mark)
  start_steam -silent
  steam_wait_login "$mark" 120 || die "Steam didn't sign in. Open Steam and try Refresh again."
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
ready)
  need_steam
  ensure_running "${2:-silent}" || exit 1
  ;;
wait)
  steam_wait_login 0:0 360 || die "Steam didn't sign in. Open Steam, sign in and try again."
  ;;
gamedir) read_app "${2:?appid}" folder; if [ -n "$app_folder" ]; then printf '%s\n' "$app_folder"; fi ;;
state) read_app "${2:?appid}"; echo "$app_status" ;;
launch)
  need_steam
  ensure_running silent || exit 1
  steam_cmd -applaunch "${2:?appid}" ;;
*)
  die "usage: steam.sh status | library | storage | drives | add-library <dir> | remove-library <win_path> | setup | open | open-console | quit | logout | download <id> | cancel-download <id> | download-all | download-tool <id> | store <id> | workshop <id> | sync-ownership | start | ready | wait | gamedir <appid> | state <appid> | detect <appid...> | lookup <id> | launch <appid>"
  ;;
esac
