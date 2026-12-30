# Siliconium: Steam Library bridge for Call of Duty: Black Ops Cold War (AppID 1985810).
# Runs genuine Steam Cold War in an isolated CrossArchitecture prefix
# ($home/prefix-coldwar-steam-crossarch) linked to prefix-steam's Steam
# installation and saved sign-in so steam_api64.dll authenticates cleanly
# without putting GPTK 4, CrossArch, or anti-cheat drivers into prefix-steam,
# while preserving all Own Files Cold War patches and runtime isolation.

coldwar_run_steam_sh() {
  local host_user="${cw_host_user:-${USER:-}}"
  env -u WINEPREFIX -u WINESERVER -u WINELOADER -u WINEDLLPATH -u WINEDLLOVERRIDES \
      -u WINEARCH -u WINEESYNC -u WINEMSYNC -u DYLD_INSERT_LIBRARIES -u CX_ROOT \
      -u D3DM_MTL4 -u D3DM_EXE_OVERRIDE -u D3DM_ENABLE_METALFX -u DIRHELPER_USER_DIR_SUFFIX \
      -u SIL_BC_STAGE_MASK -u SIL_MTLFX_REACTIVE_MODE -u SIL_VRAM_BUDGET_MB -u SIL_IR_FLUSH_FRAG_NAN \
      -u SIL_CAP_FIX -u SIL_EFT_W3D_FIX \
      -u SteamAppId -u SteamGameId -u SteamOverlayDisableDX12 \
      ${host_user:+"USER=$host_user"} \
      /bin/bash "$kit/steam.sh" "$@"
}

# Detect the Wine username inside prefix-steam (typically "crossover") so Wine 12
# CrossArch uses the same GetUserNameA() DPAPI key to decrypt local.vdf tokens.
coldwar_steam_detect_user() {
  local src_pfx="$home/prefix-steam"
  [ ! -L "$src_pfx" ] && [ -d "$src_pfx/drive_c/users" ] && [ ! -L "$src_pfx/drive_c/users" ] || return 1
  /usr/bin/python3 -I - "$src_pfx" <<'PY'
import os, re, stat, sys

src_pfx = sys.argv[1]
users = os.path.join(src_pfx, "drive_c", "users")
if not os.path.isdir(users) or os.path.islink(users):
    sys.exit(1)

skip = {"public", "default", "all users", "default user"}
candidates = []
for name in sorted(os.listdir(users)):
    if name.startswith(".") or name.casefold() in skip:
        continue
    if not re.match(r"^[A-Za-z0-9._-]+$", name):
        continue
    u = os.path.join(users, name)
    try:
        st = os.lstat(u)
    except OSError:
        continue
    if stat.S_ISDIR(st.st_mode):
        candidates.append((name, u))

def score_user(name, u):
    cur = u
    for part in ("AppData", "Local", "Steam"):
        cur = os.path.join(cur, part)
        try:
            st = os.lstat(cur)
        except FileNotFoundError:
            return 1 if name.casefold() == "crossover" else 0
        except OSError:
            return -1
        if not stat.S_ISDIR(st.st_mode):
            return -1
    lv = os.path.join(cur, "local.vdf")
    try:
        if stat.S_ISREG(os.lstat(lv).st_mode):
            return 3
    except OSError:
        pass
    return 2

best = None
best_score = -1
for name, u in candidates:
    sc = score_user(name, u)
    if sc > best_score:
        best_score = sc
        best = name

if best is None or best_score < 0:
    sys.exit(1)
print(best)
PY
}

coldwar_steam_handoff() {
  [ "${COLDWAR_STEAM_CLIENT:-1}" != 0 ] || return 0
  local src_pfx="$home/prefix-steam"
  local steamdir="$src_pfx/drive_c/Program Files (x86)/Steam"
  [ ! -L "$src_pfx" ] && [ -f "$steamdir/Steam.exe" ] ||
    die "Install Steam for Windows in Siliconium's Steam Library first."
  [ -s "$steamdir/config/loginusers.vdf" ] ||
    die "Sign in to Steam in Siliconium's Steam Library first (tick Remember me), then launch Call of Duty: Black Ops Cold War again."
  . "$kit/tools/steam-session.sh"
  local st=0
  steam_client_running || st=$?
  if [ "$st" -eq 0 ]; then
    echo "==> Handing off Steam session to Black Ops Cold War…"
    coldwar_run_steam_sh quit ||
      die "Close Steam or finish any active Steam download before launching Call of Duty: Black Ops Cold War."
  fi
}

coldwar_steam_prepare_prefix() {   # <target_prefix> <wine_bin> <wineserver_bin> <log_file>
  local pfx=$1 wbin=$2 wsbin=$3 log_file=$4
  local src_pfx="$home/prefix-steam"
  local src_steam="$src_pfx/drive_c/Program Files (x86)/Steam"
  [ ! -L "$src_pfx" ] && [ -d "$src_pfx" ] || die "Install Steam for Windows in Siliconium's Steam Library first."
  [ ! -L "$src_steam" ] && [ -d "$src_steam" ] && [ -f "$src_steam/Steam.exe" ] ||
    die "Install Steam for Windows in Siliconium's Steam Library first."
  [ ! -L "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx/drive_c" ] && [ -d "$pfx/drive_c" ] ||
    die "Invalid Cold War Steam prefix layout."
  [ ! -L "$pfx/drive_c/users" ] && [ -d "$pfx/drive_c/users" ] ||
    die "Invalid Cold War Steam prefix users folder."

  # Sync optional ci.dll (for kernel driver hosting if present) and 32-bit
  # syswow64/bcrypt.dll (for 32-bit Steam.exe TLS/crypto).
  local sys32="$pfx/drive_c/windows/system32"
  local syswow64="$pfx/drive_c/windows/syswow64"
  if [ -n "${engine:-}" ] && [ -d "$sys32" ] && [ ! -L "$sys32" ] &&
     [ -f "$engine/lib/wine/aarch64-windows/ci.dll" ]; then
    sil_mw19_sync_module "$engine/lib/wine/aarch64-windows/ci.dll" "$sys32/ci.dll" ||
      die "Cannot update Cold War's ci.dll."
  fi
  if [ -n "${engine:-}" ] && [ -d "$syswow64" ] && [ ! -L "$syswow64" ] &&
     [ -f "$engine/lib/wine/i386-windows/bcrypt.dll" ]; then
    sil_mw19_sync_module "$engine/lib/wine/i386-windows/bcrypt.dll" "$syswow64/bcrypt.dll" ||
      die "Cannot update Cold War's 32-bit bcrypt.dll."
  fi

  # 1. Link Steam installation directory (and Common Files\Steam for Steam Client Service)
  #    into the isolated Cold War Steam prefix.
  local pfx_pf86="$pfx/drive_c/Program Files (x86)"
  [ ! -L "$pfx_pf86" ] || die "Invalid Program Files (x86) link in Cold War Steam prefix."
  mkdir -p "$pfx_pf86"
  local pfx_steam="$pfx_pf86/Steam"
  if [ -d "$pfx_steam" ] && [ ! -L "$pfx_steam" ]; then
    rmdir "$pfx_steam" 2>/dev/null ||
      die "Unexpected Steam folder in Cold War's Steam prefix. Reset Cold War runtime in Settings and try again."
  fi
  ln -sfn "$src_steam" "$pfx_steam" || die "Could not link Steam into Cold War's Steam prefix."

  local src_common="$src_pfx/drive_c/Program Files (x86)/Common Files"
  local src_common_steam="$src_common/Steam"
  if [ ! -L "$src_common" ] && [ ! -L "$src_common_steam" ] && [ -d "$src_common_steam" ]; then
    local pfx_common="$pfx_pf86/Common Files"
    [ ! -L "$pfx_common" ] || die "Invalid Common Files link in Cold War Steam prefix."
    mkdir -p "$pfx_common"
    local pfx_common_steam="$pfx_common/Steam"
    if [ -d "$pfx_common_steam" ] && [ ! -L "$pfx_common_steam" ]; then
      rmdir "$pfx_common_steam" 2>/dev/null ||
        die "Unexpected Common Files/Steam folder in Cold War's Steam prefix. Reset Cold War runtime in Settings and try again."
    fi
    ln -sfn "$src_common_steam" "$pfx_common_steam" ||
      die "Could not link Steam Service files into Cold War's Steam prefix."
  fi

  # 2. Link AppData/Local/Steam (local.vdf refresh token & htmlcache) from prefix-steam.
  local src_steam_local=""
  src_steam_local=$(/usr/bin/python3 -I - "$src_pfx" <<'PY'
import os, stat, sys

src_pfx = sys.argv[1]
users = os.path.join(src_pfx, "drive_c", "users")
if not os.path.isdir(users) or os.path.islink(users):
    sys.exit(1)

skip = {"public", "default", "all users", "default user"}
candidates = []
for name in sorted(os.listdir(users)):
    if name.startswith(".") or name.casefold() in skip:
        continue
    u = os.path.join(users, name)
    try:
        st = os.lstat(u)
    except OSError:
        continue
    if stat.S_ISDIR(st.st_mode):
        candidates.append((name, u))

def safe_steam_local(u):
    cur = u
    for part in ("AppData", "Local", "Steam"):
        cur = os.path.join(cur, part)
        try:
            st = os.lstat(cur)
        except FileNotFoundError:
            return cur, False, False
        except OSError:
            return None, False, False
        if not stat.S_ISDIR(st.st_mode):
            return None, False, False
    has_local = False
    lv = os.path.join(cur, "local.vdf")
    try:
        has_local = stat.S_ISREG(os.lstat(lv).st_mode)
    except OSError:
        has_local = False
    return cur, True, has_local

picked = None
for score_target in (3, 2, 1, 0):
    for name, u in candidates:
        path, exists, has_local = safe_steam_local(u)
        if path is None:
            continue
        score = 3 if has_local else (2 if exists else (1 if name.casefold() == "crossover" else 0))
        if score == score_target:
            picked = path
            break
    if picked is not None:
        break

if picked is None:
    sys.exit(1)

cur = os.path.dirname(os.path.dirname(os.path.dirname(picked)))
for part in ("AppData", "Local", "Steam"):
    cur = os.path.join(cur, part)
    try:
        st = os.lstat(cur)
        if not stat.S_ISDIR(st.st_mode):
            sys.exit(1)
    except FileNotFoundError:
        os.mkdir(cur, 0o755)
print(picked)
PY
  ) || die "Could not locate Steam user data in Steam's prefix."

  local src_steam_user=""
  src_steam_user=$(basename -- "$(dirname -- "$(dirname -- "$(dirname -- "$src_steam_local")")")")
  if [[ "$src_steam_user" =~ ^[A-Za-z0-9._-]+$ ]] && [ "$src_steam_user" != "." ] && [ "$src_steam_user" != ".." ]; then
    [ ! -L "$pfx/drive_c/users/$src_steam_user" ] || die "Invalid Steam user link in Cold War Steam prefix."
    mkdir -p "$pfx/drive_c/users/$src_steam_user"
  fi

  local udir ubase
  for udir in "$pfx"/drive_c/users/*; do
    [ ! -L "$udir" ] && [ -d "$udir" ] || continue
    ubase=$(basename -- "$udir")
    case "$(printf '%s' "$ubase" | tr 'A-Z' 'a-z')" in
      .*|public|default|"all users"|"default user") continue ;;
    esac
    [ ! -L "$udir/AppData" ] && [ ! -L "$udir/AppData/Local" ] ||
      die "Invalid AppData link in Cold War Steam prefix."
    mkdir -p "$udir/AppData/Local"
    if [ -d "$udir/AppData/Local/Steam" ] && [ ! -L "$udir/AppData/Local/Steam" ]; then
      rmdir "$udir/AppData/Local/Steam" 2>/dev/null ||
        die "Unexpected AppData/Local/Steam folder in Cold War's Steam prefix. Reset Cold War runtime in Settings and try again."
    fi
    ln -sfn "$src_steam_local" "$udir/AppData/Local/Steam" ||
      die "Could not link Steam user data into Cold War's Steam prefix."
  done

  # 3. Mirror external drive letters from prefix-steam and external-drives.conf.
  [ ! -L "$pfx/dosdevices" ] || die "Invalid dosdevices link in Cold War Steam prefix."
  mkdir -p "$pfx/dosdevices"
  if [ ! -L "$src_pfx/dosdevices" ] && [ -d "$src_pfx/dosdevices" ]; then
    local dlink dname dtarget
    for dlink in "$src_pfx/dosdevices"/[d-y]:; do
      [ -L "$dlink" ] || continue
      dname=$(basename -- "$dlink")
      dtarget=$(readlink "$dlink" 2>/dev/null || true)
      [ -n "$dtarget" ] && ln -sfn "$dtarget" "$pfx/dosdevices/$dname" 2>/dev/null || true
    done
  fi
  if [ -f "$kit/tools/external-drives.sh" ]; then
    . "$kit/tools/external-drives.sh"
    sil_ext_sync_prefix "$pfx" "" || true
  fi

  # 4. Sync MachineGuid (Wine DPAPI local.vdf key), Steam install paths, drive types,
  #    DllOverrides (ci=native, ucrtbase=builtin), and HKCU\Software\Valve\Steam login
  #    settings from prefix-steam (SHA-256 cached).
  local reg_file="$pfx/drive_c/coldwar-steam-sync.reg"
  local reg_stamp="$pfx/.sil-coldwar-steam-reg-sig"
  local reg_sig=""
  [ ! -L "$reg_file" ] || die "Invalid Cold War Steam sync registry path."
  [ ! -L "$reg_stamp" ] || die "Invalid Cold War Steam sync stamp path."
  umask 077
  /usr/bin/python3 -I - "$src_pfx" "$pfx" "$reg_file" <<'PY' || die "Could not prepare Steam registry sync for Cold War."
import os, re, stat, sys, tempfile

src_pfx, dst_pfx, out_path = sys.argv[1:4]

def read_reg_sections(path, wanted):
    results = {w: [] for w in wanted}
    try:
        st = os.lstat(path)
        if not stat.S_ISREG(st.st_mode):
            return results
        with open(path, "r", encoding="utf-8", errors="surrogateescape") as f:
            lines = f.readlines()
    except OSError:
        return results

    cur_sec = None
    buf = []
    def flush_entry():
        nonlocal buf
        if cur_sec is not None and buf:
            results[cur_sec].append("".join(buf))
        buf = []

    for idx, line in enumerate(lines):
        if idx == 0 and line.startswith("\ufeff"):
            line = line[1:]
        s = line.strip()
        if s.startswith("["):
            flush_entry()
            cur_sec = None
            m = re.match(r"^\[([^\]]+)\]", s)
            if m:
                key = m.group(1).lower()
                if key in results:
                    cur_sec = key
            continue
        if cur_sec is None:
            continue
        if buf:
            buf.append(line)
            if not s.endswith("\\"):
                flush_entry()
            continue
        if not s or s.startswith("#") or s.startswith(";"):
            continue
        if "=" in s:
            buf = [line]
            if not s.endswith("\\"):
                flush_entry()
    flush_entry()
    return results

sys_secs = read_reg_sections(os.path.join(src_pfx, "system.reg"), [
    r"software\\microsoft\\cryptography",
    r"software\\valve\\steam",
    r"software\\wow6432node\\valve\\steam",
    r"software\\wow6432node\\valve\\steamservice",
    r"system\\controlset001\\services\\steam client service",
    r"software\\wine\\drives",
])
usr_secs = read_reg_sections(os.path.join(src_pfx, "user.reg"), [
    r"software\\valve\\steam",
])

def convert_wine_reg_entry(entry):
    stripped = entry.rstrip("\r\n")
    m = re.match(r'^((?:"(?:\\.|[^"\\])*"|@)\s*)=str\(2\):"(.*)"$', stripped)
    if not m:
        return entry if entry.endswith("\n") else entry + "\n"
    lhs, raw = m.group(1), m.group(2)
    unescaped = []
    i = 0
    n = len(raw)
    while i < n:
        ch = raw[i]
        if ch == "\\" and i + 1 < n:
            nxt = raw[i + 1]
            if nxt in ("\\", '"'):
                unescaped.append(nxt)
                i += 2
                continue
        unescaped.append(ch)
        i += 1
    data = ("".join(unescaped) + "\0").encode("utf-16le")
    hex_bytes = ",".join(f"{b:02x}" for b in data)
    return f"{lhs}=hex(2):{hex_bytes}\n"

def extract_named(entries, keep_names=None, drop_names=None):
    out = []
    for entry in entries:
        first = entry.splitlines()[0].strip()
        k = first.split("=", 1)[0].strip().lower()
        if keep_names is not None and k not in keep_names:
            continue
        if drop_names is not None and k in drop_names:
            continue
        out.append(convert_wine_reg_entry(entry))
    return out

out = ["Windows Registry Editor Version 5.00\n\n"]

mguid = extract_named(sys_secs[r"software\\microsoft\\cryptography"], keep_names={'"machineguid"'})
if mguid:
    out.append("[HKEY_LOCAL_MACHINE\\Software\\Microsoft\\Cryptography]\n")
    out.extend(mguid)
    out.append("\n")

for sec_key, hklm_path in (
    (r"software\\valve\\steam", r"HKEY_LOCAL_MACHINE\Software\Valve\Steam"),
    (r"software\\wow6432node\\valve\\steam", r"HKEY_LOCAL_MACHINE\Software\Wow6432Node\Valve\Steam"),
):
    vals = extract_named(sys_secs[sec_key], drop_names={'"steampid"', '"activeuser"'})
    out.append(f"[{hklm_path}]\n")
    if not any(v.strip().lower().startswith('"installpath"=') for v in vals):
        out.append('"InstallPath"="C:\\\\Program Files (x86)\\\\Steam"\n')
    out.extend(vals)
    out.append("\n")

for sec_key, hklm_path in (
    (r"software\\wow6432node\\valve\\steamservice", r"HKEY_LOCAL_MACHINE\Software\Wow6432Node\Valve\SteamService"),
    (r"system\\controlset001\\services\\steam client service", r"HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\Steam Client Service"),
):
    vals = extract_named(sys_secs[sec_key])
    if vals:
        out.append(f"[{hklm_path}]\n")
        out.extend(vals)
        out.append("\n")

drives = {}
for entry in sys_secs[r"software\\wine\\drives"]:
    first = entry.strip()
    m = re.match(r'^"([a-zA-Z]:)"=(.+)$', first)
    if m:
        drives[m.group(1).lower()] = m.group(2)
dd_dir = os.path.join(dst_pfx, "dosdevices")
if os.path.isdir(dd_dir) and not os.path.islink(dd_dir):
    for name in sorted(os.listdir(dd_dir)):
        if len(name) == 2 and name[1] == ":" and "d" <= name[0].lower() <= "y":
            drives.setdefault(name.lower(), '"hd"')
if drives:
    out.append("[HKEY_LOCAL_MACHINE\\Software\\Wine\\Drives]\n")
    for k in sorted(drives):
        out.append(f'"{k}"={drives[k]}\n')
    out.append("\n")

out.append("[HKEY_CURRENT_USER\\Software\\Wine\\DllOverrides]\n")
out.append('"ci"="native"\n')
out.append('"ucrtbase"="builtin"\n\n')

out.append("[HKEY_CURRENT_USER\\Software\\Valve\\Steam]\n")
out.append('"AutoLoginUser"=""\n')
out.append('"RememberPassword"=dword:00000000\n')
out.append('"AlreadyRetriedOfflineMode"=dword:00000000\n')
out.append('"SteamPath"="c:/program files (x86)/steam"\n')
out.append('"SteamExe"="c:/program files (x86)/steam/steam.exe"\n')
steam_usr_vals = extract_named(
    usr_secs[r"software\\valve\\steam"],
    drop_names={'"runningappid"', '"startupmodetmp"', '"steambeta"'},
)
out.extend(steam_usr_vals)
out.append("\n")

out.append("[HKEY_CURRENT_USER\\Software\\Valve\\Steam\\ActiveProcess]\n")
out.append('"ActiveUser"=dword:00000000\n')
out.append('"pid"=dword:00000000\n')

# Write Windows Registry Editor Version 5.00 files as UTF-16LE with BOM so
# Wine 12 regedit decodes UTF-16LE hex(2): (REG_EXPAND_SZ) values such as
# Steam Client Service ImagePath cleanly without embedding NUL bytes.
payload = "".join(out).replace("\r\n", "\n").replace("\n", "\r\n")
if os.path.islink(out_path):
    raise SystemExit("Refusing symlinked output path")
out_dir = os.path.dirname(out_path)
tmp_fd, tmp_path = tempfile.mkstemp(prefix=".sil-cw-reg-", dir=out_dir)
try:
    with os.fdopen(tmp_fd, "wb") as f:
        f.write(b"\xff\xfe" + payload.encode("utf-16le", errors="replace"))
    os.replace(tmp_path, out_path)
except Exception:
    try:
        os.unlink(tmp_path)
    except OSError:
        pass
    raise
PY
  umask 022

  reg_sig=$(/usr/bin/shasum -a 256 "$reg_file" 2>/dev/null | awk '{print $1}') || true
  if [ -n "$reg_sig" ] && [ "$(cat "$reg_stamp" 2>/dev/null || true)" != "$reg_sig" ]; then
    local rc=0 stamp_tmp=""
    coldwar_server
    WINEPREFIX="$pfx" WINESERVER="$wsbin" WINEDEBUG="-all,+err" \
      "$wbin" regedit "C:\\coldwar-steam-sync.reg" </dev/null >> "$log_file" 2>&1 || rc=$?
    coldwar_stop_wineserver "$wsbin"
    rm -f "$reg_file"
    [ "$rc" -eq 0 ] || die "Could not sync Steam settings into Cold War's Steam prefix (exit $rc)."
    if [ ! -L "$reg_stamp" ]; then
      stamp_tmp=$(mktemp "$pfx/.sil-cw-sig.XXXXXX" 2>/dev/null || true)
      if [ -n "$stamp_tmp" ]; then
        printf '%s\n' "$reg_sig" > "$stamp_tmp" && mv -f "$stamp_tmp" "$reg_stamp" || rm -f "$stamp_tmp"
      fi
    fi
  else
    rm -f "$reg_file"
  fi
}

# Dynamically detect any Ricochet kernel driver bundled in a Steam Cold War folder
# (e.g. brynhildr.sys or Randgrid.sys) so driver hosting works automatically when present
# and is cleanly skipped when absent.
coldwar_steam_detect_driver_name_explicit() {   # <game_dir>
  local d=$1 name="" f=""
  f=$(sil_dx12_find_file_ci "$d" "bootstrap.data.bin" 2>/dev/null || true)
  if [ -n "$f" ] && [ -f "$f" ]; then
    name=$(/usr/bin/strings "$f" 2>/dev/null | LC_ALL=C awk '
      !found && match($0, /atvi-(brynhildr|randgrid)[A-Za-z0-9_-]*/) {
        print substr($0, RSTART, RLENGTH); found = 1
      }' || true)
  fi
  if [ -z "$name" ]; then
    while IFS= read -r f; do
      [ -n "$f" ] && [ -f "$f" ] || continue
      name=$(LC_ALL=C awk '
        !found && match($0, /atvi-(brynhildr|randgrid)[A-Za-z0-9_-]*/) {
          print substr($0, RSTART, RLENGTH); found = 1
        }' "$f" 2>/dev/null || true)
      [ -n "$name" ] && break
    done < <(find "$d" -maxdepth 1 -type f -iname 'installscript_*.vdf' 2>/dev/null | LC_ALL=C sort)
  fi
  printf '%s\n' "$name"
}

coldwar_steam_select_driver() {   # <game_dir>
  local d=$1 bryn="" rand="" explicit=""
  bryn=$(sil_dx12_find_file_ci "$d" "brynhildr.sys" 2>/dev/null || true)
  rand=$(sil_dx12_find_file_ci "$d" "Randgrid.sys" 2>/dev/null || true)
  if [ -n "$bryn" ] && [ -n "$rand" ]; then
    explicit=$(coldwar_steam_detect_driver_name_explicit "$d")
    case "$explicit" in
      *[Rr][Aa][Nn][Dd][Gg][Rr][Ii][Dd]*) printf '%s\n' "$rand"; return 0 ;;
      *) printf '%s\n' "$bryn"; return 0 ;;
    esac
  fi
  if [ -n "$bryn" ]; then
    printf '%s\n' "$bryn"
  elif [ -n "$rand" ]; then
    printf '%s\n' "$rand"
  fi
}

coldwar_steam_detect_driver_name() {   # <game_dir> [driver_filename]
  local d=$1 drv_file=${2:-} name=""
  name=$(coldwar_steam_detect_driver_name_explicit "$d")
  if [ -z "$name" ]; then
    case "$drv_file" in
      [Rr]andgrid.[Ss][Yy][Ss]) name="atvi-randgrid_sr" ;;
      *)
        if sil_dx12_find_file_ci "$d" "steam_api64.dll" >/dev/null 2>&1; then
          name="atvi-brynhildr_steam_t9"
        else
          name="atvi-brynhildr"
        fi
        ;;
    esac
  fi
  printf '%s\n' "$name"
}

coldwar_steam_sc() {   # <wine> <log_file> <verb> <service> [arguments...]
  local wbin=$1 logf=$2 verb=$3 service=$4 output summary rc=0
  shift 4
  output=$(mktemp "$home/logs/coldwar/.cw-sc.XXXXXX") || return 1
  WINEDEBUG=-all,err+sc WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
    "$wbin" sc "$verb" "$service" "$@" </dev/null > "$output" 2>&1 || rc=$?
  summary=$(LC_ALL=C awk -v target="$service" -v rc="$rc" -v verb="$verb" '
    { sub(/\r$/, "") }
    /err:sc:/ { error=substr($0,1,180); next }
    /^[[:space:]]*(SERVICE_NAME|STATE|WIN32_EXIT_CODE|SERVICE_EXIT_CODE|WAIT_HINT)[[:space:]]*:/ {
      sub(/[[:space:]]*:[[:space:]]*/, " ")
      if ($1=="SERVICE_NAME") { names++; match_name=(NF==2 && $2==target) }
      else if ($1=="STATE") { states++; if (NF==3) state=$2 " " $3 }
      else if ($2 ~ /^(0x)?[0-9a-fA-F]+$/) details=details " " $1 "=" $2
    }
    END {
      result="UNKNOWN"
      if (!rc && verb=="create") result="CREATED"
      else if (rc && !names && !states && error ~ /failed to open service 1060$/) result="MISSING"
      else if (!rc && names==1 && match_name && states==1) {
        if (state=="4 RUNNING") result="RUNNING"
        if (state=="2 START_PENDING") result="START_PENDING"
        if (state=="1 STOPPED") result="STOPPED"
      }
      print result details (error ? " " error : "")
    }' "$output") || { rm -f "$output"; return 1; }
  rm -f "$output"
  printf '%s Cold War Steam CrossArch: sc %s %s rc=%s state=%s\n' \
    "$(date +%FT%T)" "$verb" "$service" "$rc" "$summary" >> "$logf"
  printf '%s\n' "${summary%% *}"
  return "$rc"
}

coldwar_steam_service_ready() {   # <wine> <log_file> <service> <driver_path>
  local wbin=$1 logf=$2 service=$3 drv_win=$4 state attempt
  state=$(coldwar_steam_sc "$wbin" "$logf" query "$service") || {
    [ "$state" = MISSING ] || return 1
    coldwar_steam_sc "$wbin" "$logf" create "$service" type= kernel start= demand binPath= "$drv_win" >/dev/null || return 1
    state=STOPPED
  }
  case "$state" in
    RUNNING) return 0 ;;
    START_PENDING) ;;
    STOPPED) coldwar_steam_sc "$wbin" "$logf" start "$service" >/dev/null || true ;;
    *) return 1 ;;
  esac
  for attempt in {1..10}; do
    sleep 1
    state=$(coldwar_steam_sc "$wbin" "$logf" query "$service") || return 1
    case "$state" in
      RUNNING) return 0 ;;
      START_PENDING) ;;
      STOPPED) [ "$attempt" -lt 3 ] || return 1 ;;
      *) return 1 ;;
    esac
  done
  return 1
}

coldwar_steam_log_mark() {
  stat -f '%i:%z' "$1" 2>/dev/null || printf '0:0\n'
}

coldwar_steam_log_since() {   # <path> <mark>
  local path=$1 from=${2:-0:0} now offset=0
  [ -f "$path" ] || return 1
  if [ "$from" != "0:0" ]; then
    now=$(coldwar_steam_log_mark "$path")
    if [ "${from%:*}" = "${now%:*}" ] && [ "${now#*:}" -ge "${from#*:}" ]; then
      offset=${from#*:}
    fi
  fi
  LC_ALL=C tail -c "+$((offset + 1))" "$path" 2>/dev/null
}

coldwar_steam_wait_ui_ready() {   # <steamdir> <ui_mark> <console_mark>
  local sdir=$1 ui_mark=$2 con_mark=$3
  local ui_log="$sdir/logs/steamui_login.txt"
  local con_log="$sdir/logs/console_log.txt"
  local grace="${COLDWAR_STEAM_IPC_GRACE:-1}"
  local tries="${COLDWAR_STEAM_READY_TRIES:-50}"
  local poll="${COLDWAR_STEAM_READY_POLL_SEC:-0.5}"
  local settle="${COLDWAR_STEAM_READY_SETTLE_SEC:-0.5}"
  [ "$grace" != 0 ] || return 0

  # On a fresh CrossArch prefix or fast Apple Silicon (e.g. M5), Steam writes
  # [Logged On,] to connection_log.txt up to 12+ seconds BEFORE SteamUI leaves
  # WaitingForLibraryReady (SetLoginState: Success) and finishes System startup
  # time. Sending -applaunch before that point causes Steam to silently drop it.
  local i ui_delta con_delta saw_startup_log=0
  for ((i = 0; i < tries; i++)); do
    if [ -n "${cw_steam_pid:-}" ] && ! kill -0 "$cw_steam_pid" 2>/dev/null; then
      if ! declare -F steam_client_running >/dev/null 2>&1 || ! steam_client_running; then
        return 0
      fi
    fi
    ui_delta=$(coldwar_steam_log_since "$ui_log" "$ui_mark" || true)
    con_delta=$(coldwar_steam_log_since "$con_log" "$con_mark" || true)
    if [ -n "$ui_delta" ] || [ -n "$con_delta" ]; then
      saw_startup_log=1
    fi
    case "$ui_delta" in
      *"SetLoginState: Success"*)
        [ "$settle" = 0 ] || sleep "$settle"
        return 0
        ;;
    esac
    case "$con_delta" in
      *"System startup time:"*)
        [ "$settle" = 0 ] || sleep "$settle"
        return 0
        ;;
    esac
    # In minimal/mocked environments without steamui_login/console_log output,
    # avoid stalling for the full 25 s wait.
    if [ "$saw_startup_log" = 0 ] && [ "$i" -ge 2 ]; then
      break
    fi
    sleep "$poll"
  done
  if [ "$saw_startup_log" = 0 ]; then
    sleep "$grace"
  fi
  return 0
}

coldwar_steam_activate_window() {
  local pids=() p="" wh_pids=""
  case "${cw_steam_pid:-}" in ''|*[!0-9]*) ;; *) pids+=("$cw_steam_pid") ;; esac
  if declare -F steam_client_running >/dev/null 2>&1; then
    steam_client_running || true
    case "${STEAM_CLIENT_PID:-}" in
      ''|*[!0-9]*) ;;
      *)
        if [ "$STEAM_CLIENT_PID" != "${cw_steam_pid:-}" ]; then
          pids+=("$STEAM_CLIENT_PID")
        fi
        ;;
    esac
  fi
  # Steam EULA / interstitial popups are hosted by steamwebhelper.exe, which is
  # a separate Wine Cocoa process on macOS. Activate scoped helpers too.
  wh_pids=$(ps -axww -o pid=,args= 2>/dev/null | LC_ALL=C awk '
    tolower($0) ~ /(^|[[:space:]\\\/])steamwebhelper[.]exe([[:space:]]|$)/ &&
    tolower($0) !~ /--type=(renderer|gpu-process|utility)/ {
      print $1
    }' || true)
  for p in $wh_pids; do
    case "$p" in ''|*[!0-9]*) continue ;; esac
    pids+=("$p")
  done
  [ "${#pids[@]}" -gt 0 ] || return 0
  /usr/bin/python3 -I - "${pids[@]}" <<'PY' >/dev/null 2>&1 || true
import ctypes, sys

ctypes.CDLL("/System/Library/Frameworks/AppKit.framework/AppKit")
objc = ctypes.CDLL("/usr/lib/libobjc.A.dylib")
objc.objc_getClass.restype = ctypes.c_void_p
objc.objc_getClass.argtypes = [ctypes.c_char_p]
objc.sel_registerName.restype = ctypes.c_void_p
objc.sel_registerName.argtypes = [ctypes.c_char_p]
msg_addr = ctypes.cast(objc.objc_msgSend, ctypes.c_void_p).value
cls = objc.objc_getClass(b"NSRunningApplication")
if not cls:
    sys.exit(0)
sel_pid = objc.sel_registerName(b"runningApplicationWithProcessIdentifier:")
sel_act = objc.sel_registerName(b"activateWithOptions:")
f_pid = ctypes.CFUNCTYPE(ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int)(msg_addr)
f_act = ctypes.CFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_ulong)(msg_addr)
for raw in sys.argv[1:]:
    try:
        pid = int(raw)
    except ValueError:
        continue
    app = f_pid(cls, sel_pid, pid)
    if app:
        f_act(app, sel_act, 3)
PY
}

coldwar_steam_send_cmd() {   # <wine_bin> <target_steam> <steam_log> <args...>
  local wbin=$1 target_steam=$2 steam_log=$3
  shift 3
  (
    cd "$target_steam" || exit 1
    unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT \
          SteamAppId SteamGameId
    export WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=;d3d11=b;dxgi=b"
    export WINEDEBUG="-all"
    "$wbin" Steam.exe "$@"
  ) < /dev/null >> "$steam_log" 2>&1 || true
}

coldwar_steam_inspect_applaunch() {   # reads console_log delta on stdin -> "<has_action>|<waiting_prompt>|<setup_busy>|<failed_line>"
  LC_ALL=C awk '
    { sub(/\r$/, "") }
    /GameAction \[AppID 1985810|Game process added : AppID 1985810/ { has_action = 1 }
    /GameAction \[AppID 1985810,/ {
      if ($0 ~ /LaunchApp waiting for user response to / && $0 !~ /LaunchApp waiting for user response to CreatingProcess([^A-Za-z0-9_]|$)/) {
        waiting_prompt = 1
      } else if ($0 ~ /LaunchApp continues with user response|LaunchApp changed task to (CreatingProcess|WaitingGameWindow|Completed)/) {
        waiting_prompt = 0
        setup_busy = 0
      } else if ($0 ~ /LaunchApp changed task to (RunningInstallScript|SynchronizingCloud|UpdatingAppInfo|Downloading|Validating|Preallocating)/) {
        setup_busy = 1
      } else if ($0 ~ /LaunchApp (failed|canceled)/) {
        waiting_prompt = 0
        setup_busy = 0
        failed_line = $0
      }
    }
    END {
      gsub(/\|/, "/", failed_line)
      printf "%d|%d|%d|%s\n", has_action + 0, waiting_prompt + 0, setup_busy + 0, failed_line
    }'
}

coldwar_steam_log_diagnostics() {   # <steamdir> <game_log> <con_mark> <ct_mark> <ui_mark>
  local sdir=$1 game_log=$2 con_mark=$3 ct_mark=$4 ui_mark=$5
  local con_snip="" ct_snip="" ui_last=""
  if [ -f "$sdir/logs/console_log.txt" ]; then
    con_snip=$(coldwar_steam_log_since "$sdir/logs/console_log.txt" "$con_mark" |
      LC_ALL=C tr -d '\r' |
      grep -E '1985810|ExecCommandLine|System startup time|LaunchApp|AppError|Failed|Canceled' |
      tail -n 25 || true)
  fi
  if [ -f "$sdir/logs/content_log.txt" ]; then
    ct_snip=$(coldwar_steam_log_since "$sdir/logs/content_log.txt" "$ct_mark" |
      LC_ALL=C tr -d '\r' |
      grep -F '1985810' | tail -n 10 || true)
  fi
  if [ -f "$sdir/logs/steamui_login.txt" ]; then
    ui_last=$(coldwar_steam_log_since "$sdir/logs/steamui_login.txt" "$ui_mark" |
      LC_ALL=C tr -d '\r' |
      grep -F 'SetLoginState:' | tail -n 3 || true)
  fi
  if [ -n "$ui_last" ] || [ -n "$con_snip" ] || [ -n "$ct_snip" ]; then
    {
      printf '%s Cold War Steam diagnostics:\n' "$(date +%FT%T)"
      [ -n "$ui_last" ] && printf '%s\n' "$ui_last"
      [ -n "$con_snip" ] && printf '%s\n' "$con_snip"
      [ -n "$ct_snip" ] && printf '%s\n' "$ct_snip"
    } >> "$game_log" 2>/dev/null || true
  fi
}

coldwar_steam_start() {   # <wine_bin> <steam_log> [game_log]
  [ "${COLDWAR_STEAM_CLIENT:-1}" != 0 ] || return 0
  local wbin=$1 steam_log=$2 game_log=${3:-}
  local steamdir="$home/prefix-steam/drive_c/Program Files (x86)/Steam"
  local target_steam="$WINEPREFIX/drive_c/Program Files (x86)/Steam"
  [ -f "$target_steam/Steam.exe" ] || die "Steam.exe was not found in Cold War's Steam prefix."
  . "$kit/tools/steam-session.sh"
  local mark out_log="$steam_log"
  local inherit_game_env=0
  if [ "${COLDWAR_STEAM_APPLAUNCH:-1}" != 0 ] && [ -n "$game_log" ]; then
    inherit_game_env=1
    out_log="$game_log"
  fi
  mark=$(steam_connection_mark)
  cw_steam_ui_mark=$(coldwar_steam_log_mark "$steamdir/logs/steamui_login.txt")
  cw_steam_console_mark=$(coldwar_steam_log_mark "$steamdir/logs/console_log.txt")
  steam_record_session_mark
  echo "==> Signing in to Steam for Call of Duty: Black Ops Cold War…"
  if [ "$inherit_game_env" = 1 ]; then
    # Steam Cold War (cod_SteamShip.exe) verifies at startup that its parent
    # process is steam.exe (NtQuerySystemInformation FNV-1a + WinVerifyTrust).
    # Keep the Cold War runtime env on Steam.exe so BlackOpsColdWar.exe spawned
    # via -applaunch 1985810 inherits all 5 Cold War dylibs and Metal 4 tuning.
    # Every dylib strictly allowlists BlackOpsColdWar.exe and ignores Steam.exe.
    (
      cd "$target_steam" || exit 1
      unset NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT SteamAppId SteamGameId
      if [ -n "${cw_steam_game_dyld:-}" ]; then
        export DYLD_INSERT_LIBRARIES="$cw_steam_game_dyld"
      else
        unset DYLD_INSERT_LIBRARIES
      fi
      local ov="${WINEDLLOVERRIDES:-}"
      case ";$ov;" in
        *";mscoree,"*|*";mscoree="*) ;;
        *) ov="mscoree,mshtml,winemenubuilder.exe=${ov:+;$ov}" ;;
      esac
      export WINEDLLOVERRIDES="$ov"
      export WINEDEBUG="${WINEDEBUG:--all}"
      trap '' HUP
      exec "$wbin" Steam.exe -silent -cef-disable-gpu -cef-disable-gpu-compositing -cef-disable-sandbox
    ) < /dev/null >> "$out_log" 2>&1 &
  else
    (
      cd "$target_steam" || exit 1
      unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT \
            CX_ACTIVE_GRAPHICS_BACKEND CX_APPLEGPTK_LIBD3DSHARED_PATH \
            D3DM_MTL4 D3DM_EXE_OVERRIDE D3DM_ENABLE_METALFX D3DM_SUPPORT_DXR \
            D3DM_BOUNDS_CHECK D3DM_SAMPLE_NAN_TO_ZERO D3DM_FLUSH_POS_INF_TO_NAN \
            D3DM_POSITION_INVARIANCE D3DM_SUPPORT_RGB32_TYPED_BUFFERS \
            D3DM_FORCE_RTZ_TEXWRITE DIRHELPER_USER_DIR_SUFFIX SIL_BC_STAGE_MASK \
            SIL_SAMPLE_NAN_STAGE_MASK SIL_MTLFX_REACTIVE_MODE \
            SIL_VRAM_BUDGET_MB SIL_IR_FLUSH_FRAG_NAN SIL_CAP_FIX SIL_EFT_W3D_FIX \
            SteamAppId SteamGameId SteamOverlayDisableDX12
      export WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=;d3d11=b;dxgi=b"
      export WINEDEBUG="-all,+err"
      trap '' HUP
      exec "$wbin" Steam.exe -silent -cef-disable-gpu -cef-disable-gpu-compositing -cef-disable-sandbox
    ) < /dev/null > "$out_log" 2>&1 &
  fi
  cw_steam_pid=$!
  disown "$cw_steam_pid" 2>/dev/null || true
  cw_steam_started=1
  if ! steam_wait_login "$mark" "${COLDWAR_STEAM_LOGIN_TRIES:-240}"; then
    die "Steam did not finish signing in for Call of Duty: Black Ops Cold War. Open Steam in Steam Library, sign in with Remember me enabled, and try again. See logs/coldwar/$(basename -- "$out_log")."
  fi
  coldwar_steam_wait_ui_ready "$steamdir" "$cw_steam_ui_mark" "$cw_steam_console_mark"
}

coldwar_steam_game_running() {
  "${COLDWAR_PS_BIN:-/bin/ps}" -axo comm= 2>/dev/null | coldwar_process_list
}

coldwar_steam_applaunch() {   # <wine_bin> <steam_log> <game_log> <log_start> [game_args...]
  local wbin=$1 steam_log=$2 game_log=$3 log_start=${4:-0}
  shift 4
  local steamdir="$home/prefix-steam/drive_c/Program Files (x86)/Steam"
  local target_steam="$WINEPREFIX/drive_c/Program Files (x86)/Steam"
  [ -f "$target_steam/Steam.exe" ] || return 67

  local cmark ct_mark ui_mark
  cmark=$(coldwar_steam_log_mark "$steamdir/logs/console_log.txt")
  ct_mark=$(coldwar_steam_log_mark "$steamdir/logs/content_log.txt")
  ui_mark="${cw_steam_ui_mark:-0:0}"

  echo "==> Launching Call of Duty: Black Ops Cold War via Steam…"
  coldwar_steam_send_cmd "$wbin" "$target_steam" "$steam_log" -applaunch 1985810 "$@"

  local i tries="${COLDWAR_STEAM_LAUNCH_TRIES:-180}"
  local poll="${COLDWAR_STEAM_POLL_SEC:-0.5}"
  local wait_sec="${COLDWAR_STEAM_WAIT_SEC:-1}"
  local inspect_every="${COLDWAR_STEAM_INSPECT_EVERY:-4}"
  local relaunch_t1="${COLDWAR_STEAM_RELAUNCH_T1:-12}"
  local relaunch_t2="${COLDWAR_STEAM_RELAUNCH_T2:-28}"
  local prompt_extend="${COLDWAR_STEAM_PROMPT_EXTEND:-180}"
  local seen=0 relaunch_count=0 prompt_ticks=0 prompt_surfaced=0 prompt_extended=0 setup_notified=0
  local con_delta="" inspect_out="" has_action=0 waiting_prompt=0 setup_busy=0 failed_line="" launch_fail_line=""

  for ((i = 0; i < tries; i++)); do
    if coldwar_steam_game_running; then
      seen=1
      break
    fi
    if declare -F coldwar_pre_metal_ca_abort >/dev/null 2>&1 &&
       coldwar_pre_metal_ca_abort "$game_log" "$log_start"; then
      return 134
    fi
    if [ -n "${cw_steam_pid:-}" ] && ! kill -0 "$cw_steam_pid" 2>/dev/null; then
      if ! declare -F steam_client_running >/dev/null 2>&1 || ! steam_client_running; then
        break
      fi
    fi
    if [ "$inspect_every" -gt 0 ] && [ $((i % inspect_every)) -eq 0 ] && [ "$i" -gt 0 ] &&
       [ -f "$steamdir/logs/console_log.txt" ]; then
      con_delta=$(coldwar_steam_log_since "$steamdir/logs/console_log.txt" "$cmark" || true)
      inspect_out=$(printf '%s\n' "$con_delta" | coldwar_steam_inspect_applaunch)
      IFS='|' read -r has_action waiting_prompt setup_busy failed_line <<< "$inspect_out" || true
      if [ -n "$failed_line" ]; then
        sleep "$poll"
        if coldwar_steam_game_running; then
          seen=1
          break
        fi
        launch_fail_line="$failed_line"
        break
      fi
      if [ "${has_action:-0}" = 0 ]; then
        if [ "$relaunch_count" = 0 ] && [ "$i" -ge "$relaunch_t1" ]; then
          relaunch_count=1
          printf '%s Cold War Steam: no LaunchApp activity after applaunch; retrying -applaunch 1985810\n' \
            "$(date +%FT%T)" >> "$game_log" 2>/dev/null || true
          coldwar_steam_send_cmd "$wbin" "$target_steam" "$steam_log" -applaunch 1985810 "$@"
        elif [ "$relaunch_count" = 1 ] && [ "$i" -ge "$relaunch_t2" ]; then
          relaunch_count=2
          printf '%s Cold War Steam: still no LaunchApp activity; retrying launch via Steam\n' \
            "$(date +%FT%T)" >> "$game_log" 2>/dev/null || true
          if [ "$#" -eq 0 ]; then
            coldwar_steam_send_cmd "$wbin" "$target_steam" "$steam_log" "steam://rungameid/1985810"
          else
            coldwar_steam_send_cmd "$wbin" "$target_steam" "$steam_log" -applaunch 1985810 "$@"
          fi
        fi
      fi
      if [ "${waiting_prompt:-0}" = 1 ]; then
        prompt_ticks=$((prompt_ticks + 1))
        if [ "$prompt_ticks" -ge 2 ] && [ "$prompt_surfaced" = 0 ]; then
          prompt_surfaced=1
          echo "==> Steam is waiting for confirmation — check Steam's window to accept the Cold War EULA or prompt."
          printf '%s Cold War Steam: LaunchApp waiting for user response (EULA/ShowInterstitials); surfacing Steam window\n' \
            "$(date +%FT%T)" >> "$game_log" 2>/dev/null || true
          coldwar_steam_send_cmd "$wbin" "$target_steam" "$steam_log" "steam://open/main"
          coldwar_steam_activate_window
          if [ "$prompt_extended" = 0 ] && [ "$prompt_extend" -gt 0 ]; then
            prompt_extended=1
            tries=$((tries + prompt_extend))
          fi
        fi
      else
        prompt_ticks=0
      fi
      if [ "${setup_busy:-0}" = 1 ] && [ "$setup_notified" = 0 ] && [ "$i" -ge "$relaunch_t1" ]; then
        setup_notified=1
        echo "==> Steam is finishing first-time setup or updates for Cold War…"
      fi
    fi
    sleep "$poll"
  done
  if [ "$seen" != 1 ]; then
    if declare -F coldwar_pre_metal_ca_abort >/dev/null 2>&1 &&
       coldwar_pre_metal_ca_abort "$game_log" "$log_start"; then
      return 134
    fi
    coldwar_steam_log_diagnostics "$steamdir" "$game_log" "${cw_steam_console_mark:-$cmark}" "$ct_mark" "$ui_mark"
    if [ -n "$launch_fail_line" ]; then
      printf '%s Cold War Steam applaunch failed: %s\n' \
        "$(date +%FT%T)" "$launch_fail_line" >> "$game_log" 2>/dev/null || true
    elif [ "$prompt_surfaced" = 1 ]; then
      printf '%s Cold War Steam applaunch timed out waiting for user confirmation in Steam (EULA/ShowInterstitials)\n' \
        "$(date +%FT%T)" >> "$game_log" 2>/dev/null || true
    else
      printf '%s Cold War Steam applaunch timed out waiting for BlackOpsColdWar.exe\n' \
        "$(date +%FT%T)" >> "$game_log" 2>/dev/null || true
    fi
    return 67
  fi
  while coldwar_steam_game_running; do
    sleep "$wait_sec"
  done
  if declare -F coldwar_pre_metal_ca_abort >/dev/null 2>&1 &&
     coldwar_pre_metal_ca_abort "$game_log" "$log_start"; then
    return 134
  fi
  return 0
}

coldwar_steam_shutdown() {   # <wine_bin> <target_prefix>
  local wbin=$1 pfx=$2
  local steamdir="$home/prefix-steam/drive_c/Program Files (x86)/Steam"
  local target_steam="$pfx/drive_c/Program Files (x86)/Steam"
  [ -x "$wbin" ] && [ -f "$target_steam/Steam.exe" ] || return 0
  [ -f "$kit/tools/steam-session.sh" ] || return 0
  . "$kit/tools/steam-session.sh"
  if ! steam_client_running; then
    return 0
  fi
  (
    cd "$target_steam" || exit 0
    unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT \
          CX_ACTIVE_GRAPHICS_BACKEND CX_APPLEGPTK_LIBD3DSHARED_PATH \
          D3DM_MTL4 D3DM_EXE_OVERRIDE D3DM_ENABLE_METALFX D3DM_SUPPORT_DXR \
          D3DM_FORCE_RTZ_TEXWRITE DIRHELPER_USER_DIR_SUFFIX SIL_BC_STAGE_MASK \
          SIL_SAMPLE_NAN_STAGE_MASK SIL_MTLFX_REACTIVE_MODE \
          SIL_VRAM_BUDGET_MB SIL_IR_FLUSH_FRAG_NAN SIL_CAP_FIX SIL_EFT_W3D_FIX \
          SteamAppId SteamGameId SteamOverlayDisableDX12
    local suser=""
    if declare -F coldwar_steam_detect_user >/dev/null 2>&1; then
      suser=$(coldwar_steam_detect_user 2>/dev/null || true)
    fi
    if [[ "$suser" =~ ^[A-Za-z0-9._-]+$ ]] && [ "$suser" != "." ] && [ "$suser" != ".." ]; then
      export USER="$suser"
    fi
    export WINEPREFIX="$pfx"
    export WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=;d3d11=b;dxgi=b"
    export WINEDEBUG="-all"
    "$wbin" Steam.exe -shutdown < /dev/null > /dev/null 2>&1
  ) || true
  local i tries="${COLDWAR_STEAM_SHUTDOWN_TRIES:-16}"
  for ((i = 0; i < tries; i++)); do
    steam_client_running || break
    sleep 0.5
  done
  steam_clear_session_mark
  return 0
}

coldwar_steam_retry_reset() {   # <wine_bin> <wineserver_bin> <prefix> <log_file> <steam_log>
  local wbin=$1 wsbin=$2 pfx=$3 logf=$4 steam_log=$5
  if [ "${cw_steam_started:-0}" = 1 ]; then
    coldwar_steam_shutdown "$wbin" "$pfx" || true
    cw_steam_started=0
  fi
  coldwar_stop_wineserver "$wsbin"
  coldwar_server
  if [ "${cw_has_drv:-0}" = 1 ] && [ -n "${cw_drv_name:-}" ] && [ -n "${cw_win_drv:-}" ]; then
    coldwar_steam_service_ready "$wbin" "$logf" "$cw_drv_name" "$cw_win_drv" || true
  fi
  if [ "${COLDWAR_STEAM_APPLAUNCH:-1}" != 0 ]; then
    coldwar_steam_start "$wbin" "$steam_log" "$logf"
  else
    coldwar_steam_start "$wbin" "$steam_log"
  fi
}
