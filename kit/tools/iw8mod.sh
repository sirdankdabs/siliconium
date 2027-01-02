# Siliconium: Call of Duty: Modern Warfare (2019) Warzone via IW8-Mod, sourced
# by launch.sh.
#
# Apple Silicon + macOS 27+ CrossArchitecture-only runtime:
#   - Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4
#     (Metal 3 default on Verdansk 1.44 / 1.38.3; Metal 4 on 1.64 / 1.67;
#     overridable via IW8MOD_D3DM_MTL4=0|1).
#   - Strictly isolated prefixes ($home/prefix-iw8-crossarch{,-144,-138}),
#     engine ($home/cache/iw8-crossarch-engine), cache ($home/cache/iw8-crossarch),
#     shader caches (io.siliconium.iw8mod{,.144,.138}.crossarch.*), and
#     session logs ($home/logs/iw8-gptk4/*-crossarch-*.log).
#   - Full DX12 parity: Direct Scanout default (libdx12-direct-scanout-arm64.dylib
#     + IW8MOD_MIC_CAPTURE=0 default), Siliconium Metal Reflex JIT v2
#     (libdx12-reflex-sleep-arm64.dylib), Metal Shader Cache Cap
#     (libdx12-shader-cache-arm64.dylib), shared Metal 4 Optimizer
#     (libdx12-metal4-opt-arm64.dylib: per-stage Compute-only bounds check
#     sbm=0x100 + Compute-only coherent coh=0x100 on 1.44/1.38.3, MetalFX
#     reactiveMaskMode=0, dynamic VRAM budget cap on <=20 GB Macs, and
#     cache-isolated opt-in RGB32 / Wave A2 IR spill controls),
#     Apple7 (M1) nan=0,0 + pi=0 with gotg.exe fragment-NaN flush on 1.44/1.38.3
#     (M2+ keeps nan=1,1 + pi=1), Mach Tier-0 Reflex QoS boost on Low Latency, libmw19-crossarch-arm64.dylib (HINT_NOP, Bink2 sync
#     decode, CompileHull skip, winemac.so AB-BA + ntdll.so SIGUSR1 stack guards,
#     verified wz144 Havok & Mem_Paged guards), dynamic brynhildr.sys / Randgrid.sys
#     kernel hosting, SymCrypt NIST ECC bcrypt.dll, SDL2 controller preservation,
#     pre-Metal rc=134|5 startup retry, and macOS Game Mode.
#
# Launch arguments are read from the folder's _StartGame.bat (falling back to
# the standard IW8-Mod Warzone token if no .bat is present). Only a stale
# four-byte lock may be removed from the player's game folder.

declare -F die >/dev/null 2>&1 || die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
declare -F log_cap >/dev/null 2>&1 || log_cap() {
  local f=${1:-}
  [ -n "$f" ] && [ -f "$f" ] || return 0
  if [ "$(stat -f%z "$f" 2>/dev/null || echo 0)" -gt 2097152 ]; then
    tail -c 1048576 "$f" > "$f.tmp" && mv -f "$f.tmp" "$f" || true
  fi
}

. "$kit/tools/iw8-profile.sh"
[ -f "$kit/tools/dx12-common.sh" ] && . "$kit/tools/dx12-common.sh"
[ -f "$kit/tools/dx12-display.sh" ] && . "$kit/tools/dx12-display.sh"
[ -f "$kit/tools/crossarch-engine.sh" ] && . "$kit/tools/crossarch-engine.sh"

iw8_gptk4_dir="$home/cache/gptk4"
iw8_gptk4_fw="$iw8_gptk4_dir/D3DMetal.framework"
iw8_gptk4_ca_fw="$iw8_gptk4_dir/CrossArchitecture.framework"
iw8_ca_engine="$home/cache/iw8-crossarch-engine"
iw8_ca_cache="$home/cache/iw8-crossarch"
iw8_ca_logs="$home/logs/iw8-gptk4"
iw8_ca_wine_url="https://github.com/callumgare/wine-mac-builds/releases/download/wine-macfixes-11.23-build8-macos-arm64/wine-macfixes-11.23-build8-macos-arm64.tar.xz"
iw8_ca_wine_sha256="8c201d6b3f7967790c528579186efd4633e526f759dd956a9ab04cc3514352f9"
iw8_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"
iw8_dir=
iw8_exe_name="ModernWarfare.exe"
iw8_is_replay=0
iw8_bat=
iw8_args=()
iw8_driver_path=
iw8_error=
iw8_build_family=unknown
iw8_build_version=
iw8_manifest_state=missing
iw8_build_key=
iw8_build_config_ok=0
iw8_discord_state=absent

sil_iw8_macos_version() {
  sil_ca_macos_version IW8MOD_MACOS_VERSION
}

sil_iw8_macos_major() {
  sil_ca_macos_major "$(sil_iw8_macos_version)"
}

sil_iw8_macos_is_at_least_27_3() {
  sil_ca_macos_is_27_3_plus "$(sil_iw8_macos_version)"
}

sil_iw8_os_build() {
  sil_dx12_os_build IW8MOD_OS_BUILD
}

sil_iw8_gptk4_bin() {
  if declare -F sil_ca_gptk4_bin >/dev/null 2>&1; then
    sil_ca_gptk4_bin "$iw8_gptk4_fw"
  elif [ -f "$iw8_gptk4_fw/Versions/A/D3DMetal" ]; then
    printf '%s\n' "$iw8_gptk4_fw/Versions/A/D3DMetal"
  elif [ -f "$iw8_gptk4_fw/D3DMetal" ]; then
    printf '%s\n' "$iw8_gptk4_fw/D3DMetal"
  fi
}

sil_iw8_gptk4_version() {
  sil_ca_gptk4_version "$iw8_gptk4_dir" "D3DMetal-4"
}

sil_iw8_gptk4_compare_4_0b4() {   # <version> -> older|exact|newer|unknown
  sil_ca_gptk4_compare_4_0b4 "${1:-}"
}

sil_iw8_warn_gptk4_compat() {   # <gptk4_ver> <log_file> [abi_checked] [ca_abi]
  local ver=$1 log_file=$2 abi_checked=${3:-0} ca_abi=${4:-} cmp_res
  cmp_res=$(sil_iw8_gptk4_compare_4_0b4 "$ver")
  if [ "$cmp_res" = "older" ] && sil_iw8_macos_is_at_least_27_3; then
    printf '%s WARNING: Imported GPTK 4 (%s) is older than D3DMetal-4.0b4 on macOS %s; re-import Apple GPTK 4.0b4+ to avoid macOS 27.3+ shader/CrossArch regressions.\n' \
      "$(date +%FT%T)" "$ver" "$(sil_iw8_macos_version)" >> "$log_file"
  fi
  if [ "$abi_checked" = 1 ] && [ -z "$ca_abi" ]; then
    case "$cmp_res" in
      newer|older)
        printf '%s WARNING: ARM64EC ABI gate fell back to standard (GPTK 4=%s, expected D3DMetal-4.0b4); private CrossArchitecture hooks are disabled.\n' \
          "$(date +%FT%T)" "${ver:-unknown}" >> "$log_file"
        ;;
    esac
  fi
}

sil_iw8_has_gptk4_crossarch() {
  sil_ca_has_gptk4_crossarch "$iw8_gptk4_dir" "$iw8_ca_overlay" "$(sil_iw8_macos_version)" 1
}

sil_iw8_check_platform() {
  local arch="${IW8MOD_ARCH:-$(uname -m)}"
  local ver maj
  if [ "$arch" != "arm64" ]; then
    iw8_error="MW2019 Warzone (IW8-Mod) requires Apple Silicon (ARM64) and macOS 27+ with Apple GPTK 4 CrossArchitecture."
    return 1
  fi
  ver=$(sil_iw8_macos_version)
  maj=$(sil_ca_macos_major "$ver")
  if [ "$maj" -lt 27 ]; then
    iw8_error="MW2019 Warzone (IW8-Mod) requires macOS 27 or later with Apple GPTK 4 CrossArchitecture (detected macOS ${ver})."
    return 1
  fi
  if ! sil_iw8_has_gptk4_crossarch; then
    iw8_error="MW2019 Warzone (IW8-Mod) requires Apple Game Porting Toolkit 4 with CrossArchitecture.framework and ARM64 DX12 modules. Import your Apple Developer GPTK 4 .dmg in Settings."
    return 1
  fi
  return 0
}

sil_iw8_find_file_ci() {   # <dir> <filename> -> prints matching path (fast even with 50k+ .ff files)
  if declare -F sil_dx12_find_file_ci >/dev/null 2>&1; then
    sil_dx12_find_file_ci "$1" "$2"
    return $?
  fi
  local d=$1 want=$2 found=""
  [ -d "$d" ] || return 1
  if [ -f "$d/$want" ]; then
    printf '%s\n' "$d/$want"
    return 0
  fi
  found=$(/usr/bin/find "$d" -maxdepth 1 -type f -iname "$want" -print -quit 2>/dev/null || true)
  if [ -n "$found" ]; then
    printf '%s\n' "$found"
    return 0
  fi
  return 1
}

# Dynamically detect the Ricochet kernel driver service name from the game
# folder (bootstrap.data.bin, start_game_.py, !start_cod.bat, or
# installscript_*.vdf) so MW 1.64 (atvi-brynhildr), Steam 1.67
# (atvi-brynhildr_steam_iw8), and offline packs all work without hardcoding.
sil_iw8_detect_driver_name() {   # <dir> [driver_filename]
  local d=$1 drv_file=${2:-} name="" f=""
  f=$(sil_iw8_find_file_ci "$d" "bootstrap.data.bin" 2>/dev/null || true)
  if [ -n "$f" ] && [ -f "$f" ]; then
    name=$(/usr/bin/strings "$f" 2>/dev/null | grep -oE 'atvi-(brynhildr|randgrid)[A-Za-z0-9_-]*' | head -1 || true)
  fi
  if [ -z "$name" ]; then
    f=$(sil_iw8_find_file_ci "$d" "start_game_.py" 2>/dev/null || true)
    if [ -n "$f" ] && [ -f "$f" ]; then
      name=$(sed -nE "s/^[[:space:]]*driver_name[[:space:]]*=[[:space:]]*['\"]([A-Za-z0-9_-]+)['\"].*/\1/p" "$f" | head -1 || true)
    fi
  fi
  if [ -z "$name" ]; then
    f=$(sil_iw8_find_file_ci "$d" "!start_cod.bat" 2>/dev/null || true)
    if [ -n "$f" ] && [ -f "$f" ]; then
      name=$(sed -nE 's/^[[:space:]]*@?[Ss][Ee][Tt][[:space:]]+"?DRIVERNAME[[:space:]]*=[[:space:]]*"?([A-Za-z0-9_-]+).*/\1/p' "$f" | head -1 || true)
    fi
  fi
  if [ -z "$name" ]; then
    for f in "$d"/installscript_*.vdf; do
      [ -f "$f" ] || continue
      name=$(grep -oE 'atvi-(brynhildr|randgrid)[A-Za-z0-9_-]*' "$f" 2>/dev/null | head -1 || true)
      [ -n "$name" ] && break
    done
  fi
  if [ -z "$name" ]; then
    case "$drv_file" in
      [Rr]andgrid.[Ss][Yy][Ss]) name="atvi-randgrid_sr" ;;
      *)
        if sil_iw8_find_file_ci "$d" "steam_api64.dll" >/dev/null 2>&1; then
          name="atvi-brynhildr_steam_iw8"
        else
          name="atvi-brynhildr"
        fi
        ;;
    esac
  fi
  printf '%s\n' "$name"
}

# Parse _StartGame.bat (or another .bat starting ModernWarfare.exe) for the
# launch arguments IW8-Mod passes to ModernWarfare.exe.
sil_iw8_parse_bat() {   # <dir>
  local d=$1 bat parsed line
  iw8_bat=
  iw8_args=()
  bat=$(sil_iw8_find_file_ci "$d" "_startgame.bat" 2>/dev/null || true)
  if [ -z "$bat" ]; then
    for line in "$d"/*.bat "$d"/*.BAT; do
      [ -f "$line" ] || continue
      if grep -qi 'ModernWarfare\.exe' "$line" 2>/dev/null; then
        bat=$line
        break
      fi
    done
  fi
  if [ -n "$bat" ] && [ -f "$bat" ]; then
    iw8_bat=$bat
    parsed=$(/usr/bin/python3 -I -c 'import re, sys
txt = open(sys.argv[1], "r", errors="replace").read()
for line in txt.splitlines():
    s = line.strip()
    if not s or s.lower().startswith(("rem ", "::", "echo ")):
        continue
    m = re.search(r"ModernWarfare\.exe[\"\x27]?\s+(.*)$", s, re.I)
    if m:
        tokens = []
        for tok in m.group(1).split():
            t = tok.strip("\"\x27")
            if not t or t in ("%*", "%1", "%2", "%3") or t.startswith("%"):
                continue
            tokens.append(t)
        if tokens:
            print("\n".join(tokens))
            break' "$bat" 2>/dev/null || true)
    if [ -n "$parsed" ]; then
      while IFS= read -r line; do
        [ -n "$line" ] && iw8_args+=("$line")
      done <<< "$parsed"
    fi
  fi
  if [ "${#iw8_args[@]}" -eq 0 ]; then
    iw8_args=("hdeyguxs3zaumvlgvybm2vyc")
  fi
}

# Mirror IW8Folder.inspectBuild in the app. Read-only discovery supporting both
# dotted .build.info and undotted build.info without ever modifying game files.
# Sets iw8_build_family (138|144|164|167|other|unknown), iw8_build_version,
# iw8_manifest_state (dotted|undotted|conflict|symlink|invalid|missing),
# iw8_build_key, and iw8_build_config_ok.
sil_iw8_detect_build() {
  iw8_build_family=unknown
  iw8_build_version=
  iw8_manifest_state=missing
  iw8_build_key=
  iw8_build_config_ok=0
  local out
  out=$(/usr/bin/python3 -I - "$1" <<'PY'
import os
import stat
import sys

MAX_SIZE = 1048576

def emit(family="unknown", version="", state="missing", key="", cfg_ok="0"):
    print(f"{family}|{version}|{state}|{key}|{cfg_ok}")
    sys.exit(0)

def stat_file(dfd, name):
    try:
        st = os.stat(name, dir_fd=dfd, follow_symlinks=False)
    except FileNotFoundError:
        return ("absent", None)
    except OSError:
        return ("error", None)
    if not stat.S_ISREG(st.st_mode):
        return ("nonreg", None)
    if st.st_size > MAX_SIZE:
        return ("oversize", None)
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=dfd)
        with os.fdopen(fd, "rb") as f:
            data = f.read(MAX_SIZE + 1)
    except OSError:
        return ("error", None)
    if len(data) > MAX_SIZE:
        return ("oversize", None)
    return ("ok", data)

def parse_manifest(data):
    try:
        text = data.decode("utf-8-sig")
    except UnicodeError:
        return None
    rows = [line for line in text.splitlines() if line]
    if not rows:
        return None
    headers = [field.partition("!")[0].strip().lower() for field in rows[0].split("|")]
    if headers.count("active") != 1 or headers.count("version") != 1:
        return None
    active_i = headers.index("active")
    ver_i = headers.index("version")
    key_i = headers.index("build key") if headers.count("build key") == 1 else None
    active_vers = set()
    active_keys = set()
    for row in rows[1:]:
        fields = row.split("|")
        if len(fields) <= active_i or fields[active_i].strip() != "1":
            continue
        if len(fields) <= ver_i:
            return None
        ver = fields[ver_i].strip()
        parts = ver.split(".")
        if len(parts) < 2 or not all(p and p.isascii() and p.isdigit() for p in parts):
            return None
        active_vers.add(ver)
        if key_i is not None and len(fields) > key_i:
            bk = fields[key_i].strip().lower()
            if len(bk) == 32 and all(c in "0123456789abcdef" for c in bk):
                active_keys.add(bk)
    if len(active_vers) != 1:
        return None
    ver = next(iter(active_vers))
    parts = ver.split(".")
    if parts[:2] == ["1", "38"]:
        family = "138"
    elif parts[:2] == ["1", "44"]:
        family = "144"
    elif parts[:2] == ["1", "64"]:
        family = "164"
    elif parts[:2] == ["1", "67"]:
        family = "167"
    else:
        family = "other"
    bk = next(iter(active_keys)) if len(active_keys) == 1 else ""
    return (family, ver, bk)

def check_build_config(root, bk):
    if not bk:
        return "0"
    for data_name in ("Data", "data"):
        cfg = os.path.join(root, data_name, "config", bk[:2], bk[2:4], bk)
        try:
            st = os.stat(cfg, follow_symlinks=False)
            if stat.S_ISREG(st.st_mode):
                return "1"
        except OSError:
            pass
    return "0"

root = sys.argv[1]
try:
    dfd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
except OSError:
    emit()

try:
    dot_st, dot_data = stat_file(dfd, ".build.info")
    undot_st, undot_data = stat_file(dfd, "build.info")
finally:
    os.close(dfd)

if dot_st == "nonreg" or undot_st == "nonreg":
    emit(state="symlink")
if dot_st in ("oversize", "error") or undot_st in ("oversize", "error"):
    emit(state="invalid")
if dot_st == "absent" and undot_st == "absent":
    emit(state="missing")
if dot_st == "ok" and undot_st == "ok":
    if dot_data != undot_data:
        emit(state="conflict")
    parsed = parse_manifest(dot_data)
    if not parsed:
        emit(state="invalid")
    family, ver, bk = parsed
    emit(family, ver, "dotted", bk, check_build_config(root, bk))
if dot_st == "ok":
    parsed = parse_manifest(dot_data)
    if not parsed:
        emit(state="invalid")
    family, ver, bk = parsed
    emit(family, ver, "dotted", bk, check_build_config(root, bk))
parsed = parse_manifest(undot_data)
if not parsed:
    emit(state="invalid")
family, ver, bk = parsed
emit(family, ver, "undotted", bk, check_build_config(root, bk))
PY
  ) || return 1
  IFS='|' read -r iw8_build_family iw8_build_version iw8_manifest_state iw8_build_key iw8_build_config_ok <<< "$out"
  [ -n "$iw8_build_family" ] || iw8_build_family=unknown
  [ -n "$iw8_manifest_state" ] || iw8_manifest_state=missing
  [ -n "$iw8_build_config_ok" ] || iw8_build_config_ok=0
}

# Mirror IW8Folder.isVerdansk in the app. Both versions can have the same
# executable FileVersion. Never infer a build from a folder or an old row.
sil_iw8_is_verdansk() {
  (
    sil_iw8_detect_build "$1" >/dev/null 2>&1 &&
      [ "$iw8_build_family" = 144 ] &&
      [ "$iw8_manifest_state" = dotted ]
  )
}

# Safely copy an undotted build.info to .build.info after user approval.
# Atomic exclusive creation, no symlink following, no overwrite on conflict,
# byte-for-byte verification, and idempotent no-op when already identical.
sil_iw8_repair_build_info() {
  /usr/bin/python3 -I - "$1" <<'PY'
import errno
import os
import stat
import sys

MAX_SIZE = 1048576

def parse_valid(data):
    try:
        text = data.decode("utf-8-sig")
    except UnicodeError:
        return False
    rows = [line for line in text.splitlines() if line]
    if not rows:
        return False
    headers = [field.partition("!")[0].strip().lower() for field in rows[0].split("|")]
    if headers.count("active") != 1 or headers.count("version") != 1:
        return False
    active_i, ver_i = headers.index("active"), headers.index("version")
    vers = set()
    for row in rows[1:]:
        fields = row.split("|")
        if len(fields) <= active_i or fields[active_i].strip() != "1":
            continue
        if len(fields) <= ver_i:
            return False
        ver = fields[ver_i].strip()
        parts = ver.split(".")
        if len(parts) < 2 or not all(p and p.isascii() and p.isdigit() for p in parts):
            return False
        vers.add(ver)
    return len(vers) == 1

def read_reg(dfd, name):
    st = os.stat(name, dir_fd=dfd, follow_symlinks=False)
    if not stat.S_ISREG(st.st_mode):
        sys.exit(f"{name} must be a regular file, not a symbolic link.")
    if st.st_size > MAX_SIZE:
        sys.exit(f"{name} is too large to be a valid build manifest.")
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=dfd)
    with os.fdopen(fd, "rb") as f:
        data = f.read(MAX_SIZE + 1)
    if len(data) > MAX_SIZE:
        sys.exit(f"{name} is too large to be a valid build manifest.")
    return data

try:
    dfd = os.open(sys.argv[1], os.O_RDONLY | os.O_DIRECTORY)
except OSError as exc:
    sys.exit(f"Could not open game folder: {exc.strerror or exc}")

try:
    try:
        src = read_reg(dfd, "build.info")
    except FileNotFoundError:
        sys.exit("build.info was not found in the game folder.")
    if not parse_valid(src):
        sys.exit("build.info is not a valid build manifest.")

    try:
        existing = read_reg(dfd, ".build.info")
    except FileNotFoundError:
        existing = None
    if existing is not None:
        if existing == src:
            sys.exit(0)
        sys.exit("Both .build.info and build.info exist with different contents. Both files were preserved.")

    tmp = f".sil-build-info-{os.getpid()}.tmp"
    try:
        tfd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644, dir_fd=dfd)
    except OSError as exc:
        if exc.errno in (errno.EACCES, errno.EROFS, errno.EPERM):
            sys.exit("The game folder is read-only. Make it writable or copy build.info to .build.info manually.")
        sys.exit(f"Could not stage .build.info: {exc.strerror or exc}")

    try:
        with os.fdopen(tfd, "wb") as f:
            f.write(src)
            f.flush()
            os.fsync(f.fileno())
        try:
            os.link(tmp, ".build.info", src_dir_fd=dfd, dst_dir_fd=dfd, follow_symlinks=False)
        except FileExistsError:
            if read_reg(dfd, ".build.info") == src:
                sys.exit(0)
            sys.exit("Both .build.info and build.info exist with different contents. Both files were preserved.")
        except OSError as exc:
            if exc.errno not in (errno.ENOTSUP, errno.EPERM, errno.ENOSYS):
                sys.exit(f"Could not create .build.info: {exc.strerror or exc}")
            # External filesystems (e.g. exFAT) may not support hard links.
            try:
                dfd_out = os.open(".build.info", os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644, dir_fd=dfd)
            except FileExistsError:
                if read_reg(dfd, ".build.info") == src:
                    sys.exit(0)
                sys.exit("Both .build.info and build.info exist with different contents. Both files were preserved.")
            try:
                with os.fdopen(dfd_out, "wb") as f:
                    f.write(src)
                    f.flush()
                    os.fsync(f.fileno())
            except OSError as wexc:
                try:
                    os.unlink(".build.info", dir_fd=dfd)
                except OSError:
                    pass
                sys.exit(f"Could not write .build.info: {wexc.strerror or wexc}")
    finally:
        try:
            os.unlink(tmp, dir_fd=dfd)
        except OSError:
            pass

    if read_reg(dfd, ".build.info") != src:
        sys.exit("Verification failed: .build.info did not match build.info.")
except OSError as exc:
    sys.exit(f"Could not repair .build.info: {exc.strerror or exc}")
finally:
    os.close(dfd)
PY
}

# Read-only, non-executing inspection of discord_game_sdk.dll.
# Sets iw8_discord_state to: absent | themida | known_good | unknown | invalid.
sil_iw8_inspect_discord_dll() {
  iw8_discord_state=absent
  local out
  out=$(/usr/bin/python3 -I - "$1" <<'PY'
import hashlib
import os
import stat
import struct
import sys

KNOWN_THEMIDA_SHA256 = "11a82098c7e1dc817ebf4992bbf22fbf5a7441fda36124984aeff3e6dd2723f8"
KNOWN_GOOD_SHA256 = "527768710ddb0953fce5eb1700c2566b6451135d76f1d0610b63907cd5ba94c5"

root = sys.argv[1]
try:
    dfd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
except OSError:
    print("absent")
    sys.exit(0)

try:
    matches = [item for item in os.listdir(dfd) if item.lower() == "discord_game_sdk.dll"]
    if not matches:
        print("absent")
        sys.exit(0)
    if len(matches) > 1:
        print("invalid")
        sys.exit(0)
    name = matches[0]
    st = os.stat(name, dir_fd=dfd, follow_symlinks=False)
    if not stat.S_ISREG(st.st_mode) or st.st_size < 0x100:
        print("invalid")
        sys.exit(0)
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=dfd)
    h = hashlib.sha256()
    head = b""
    with os.fdopen(fd, "rb") as f:
        while True:
            chunk = f.read(1048576)
            if not chunk:
                break
            if len(head) < 4096:
                head += chunk[:4096 - len(head)]
            h.update(chunk)
    digest = h.hexdigest()
    if digest == KNOWN_THEMIDA_SHA256:
        print("themida")
        sys.exit(0)
    if digest == KNOWN_GOOD_SHA256:
        print("known_good")
        sys.exit(0)
    if len(head) < 0x100 or head[:2] != b"MZ":
        print("invalid")
        sys.exit(0)
    pe = struct.unpack_from("<I", head, 0x3C)[0]
    if pe + 24 > len(head) or head[pe:pe + 4] != b"PE\0\0":
        print("invalid")
        sys.exit(0)
    machine, nsec = struct.unpack_from("<HH", head, pe + 4)
    opt_sz = struct.unpack_from("<H", head, pe + 20)[0]
    if machine != 0x8664:
        print("invalid")
        sys.exit(0)
    sec_off = pe + 24 + opt_sz
    for i in range(min(nsec, 32)):
        off = sec_off + i * 40
        if off + 8 > len(head):
            break
        sname = head[off:off + 8].rstrip(b"\0").lower()
        if any(tag in sname for tag in (b"themida", b"winlice", b"oreans")):
            print("themida")
            sys.exit(0)
    print("unknown")
except OSError:
    print("invalid")
finally:
    os.close(dfd)
PY
  ) || out=unknown
  iw8_discord_state="${out:-unknown}"
}

# Share the CrossArchitecture engine with Caldera while keeping player profiles,
# prefixes, and Metal shader caches private to each build family.
sil_iw8_paths() {
  local suffix=""
  iw8_cache_id=io.siliconium.iw8mod
  iw8_profile_version=1.64.5
  case "${1:-}" in
    144)
      suffix=-144
      iw8_cache_id+=.144
      iw8_profile_version=1.44.0
      ;;
    138)
      suffix=-138
      iw8_cache_id+=.138
      iw8_profile_version=1.38.3
      ;;
  esac
  iw8_ca_prefix="$home/prefix-iw8-crossarch$suffix"
}
sil_iw8_paths

sil_iw8_link_game() {
  local dest="$1/drive_c/iw8mod"
  [ ! -L "$1" ] && [ ! -L "$1/drive_c" ] &&
    { [ ! -e "$dest" ] || [ -L "$dest" ]; } &&
    ln -sfn "$iw8_dir" "$dest" && [ -L "$dest" ] && [ "$dest" -ef "$iw8_dir" ]
}

# All IW8-Mod launch paths share this step, including shortcuts. Validate
# the folder, manifest, prefix, and platform/CrossArch GPTK 4 before adding
# anything to the game folder.
sil_iw8_use() {   # <game folder>
  sil_iw8_select "$1" || return 1
  sil_iw8_check_platform || return 1
  if [ "$iw8_manifest_state" = undotted ]; then
    if [ "${IW8MOD_REPAIR_BUILD_INFO:-0}" = 1 ]; then
      if ! iw8_error=$(sil_iw8_repair_build_info "$iw8_dir" 2>&1); then
        iw8_error="Could not create .build.info from build.info. $iw8_error"
        return 1
      fi
      sil_iw8_detect_build "$iw8_dir" || true
    elif [ "${IW8MOD_ALLOW_UNDOTTED_BUILD_INFO:-0}" != 1 ]; then
      iw8_error="This folder has build.info without .build.info, which causes DEV ERROR 6036 on startup. Create the .build.info copy in Siliconium (or run: cp -n build.info .build.info) and try again."
      return 1
    fi
  fi
  if ! iw8_error=$(SIL_HOME="$home" /usr/bin/python3 -I "$kit/tools/iw8-defaults.py" "$iw8_dir" "$home" 2>&1); then
    case "$iw8_error" in
      "IW8-Mod client"*) ;;
      *) iw8_error="Could not install IW8-Mod defaults. $iw8_error" ;;
    esac
    return 1
  fi
}

sil_iw8_select() {
  local src=$1 exe_path="" replay_path=""
  iw8_dir= iw8_error= iw8_driver_path= iw8_exe_name="ModernWarfare.exe" iw8_is_replay=0
  iw8_build_family=unknown iw8_build_version= iw8_manifest_state=missing
  iw8_build_key= iw8_build_config_ok=0 iw8_discord_state=absent
  sil_iw8_paths
  exe_path=$(sil_iw8_find_file_ci "$src" "ModernWarfare.exe" 2>/dev/null || true)
  if [ -z "$exe_path" ] || [ ! -f "$exe_path" ]; then
    replay_path=$(sil_iw8_find_file_ci "$src" "game_dx12_ship_replay.exe" 2>/dev/null || true)
    if [ -n "$replay_path" ] && [ -f "$replay_path" ]; then
      exe_path="$replay_path"
      iw8_is_replay=1
    else
      iw8_error="Choose your Modern Warfare (2019) / Warzone folder containing ModernWarfare.exe or game_dx12_ship_replay.exe."
      return 1
    fi
  fi
  sil_iw8_detect_build "$src" || true
  case "$iw8_manifest_state" in
    conflict)
      iw8_error="Both .build.info and build.info exist with different contents. Keep only the matching manifest in your game folder."
      return 1
      ;;
    symlink)
      iw8_error="The build manifest (.build.info or build.info) must be a regular file, not a symbolic link."
      return 1
      ;;
  esac
  case "$iw8_build_family" in
    144) sil_iw8_paths 144 ;;
    138) sil_iw8_paths 138 ;;
  esac
  if [ -L "$iw8_ca_prefix" ] || [ -L "$iw8_ca_prefix/drive_c" ]; then
    iw8_error="Cannot use IW8-Mod through a linked Wine prefix. Check ${iw8_ca_prefix##*/}."
    return 1
  fi
  iw8_dir=$src
  iw8_exe_name=${exe_path##*/}
  iw8_bat=
  iw8_args=()
  [ "$iw8_is_replay" = 1 ] && iw8_args=("-replay")
  sil_iw8_inspect_discord_dll "$iw8_dir"
  iw8_driver_path=$(sil_iw8_find_file_ci "$iw8_dir" "brynhildr.sys" ||
                    sil_iw8_find_file_ci "$iw8_dir" "Randgrid.sys" || true)
  return 0
}

# Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4
# engine staging for IW8-Mod (macOS 27+, shares the signed ARM64 Wine download
# archive with BO7/MW4/BO6/Cold War/MW19, stages strictly isolated
# $home/cache/iw8-crossarch-engine).
sil_iw8_crossarch_ensure_engine() (
  set -o pipefail
  sil_iw8_check_platform || die "$iw8_error"
  . "$kit/tools/digest.sh" || die "Missing file integrity helpers."

  local sig_expected dl_cache tar_file stage="" top ver_txt header ca_bin
  local sig_files=()
  ver_txt=$(cat "$iw8_gptk4_dir/VERSION" 2>/dev/null || true)
  header="iw8-ca-v3"$'\n'"${iw8_ca_wine_sha256}"$'\n'"${ver_txt}"
  [ -f "$iw8_gptk4_dir/VERSION" ] && header="${header}"$'\n'
  sig_files=(
    "$iw8_ca_overlay"
    "$iw8_gptk4_dir/external/libd3dshared.dylib"
    "$iw8_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so"
    "$iw8_gptk4_dir/wine/aarch64-windows/libcrossarchitecture.dll"
    "$iw8_gptk4_dir/wine/aarch64-windows/d3d12.dll"
    "$iw8_gptk4_dir/wine/aarch64-windows/d3d12core.dll"
    "$iw8_gptk4_dir/wine/aarch64-windows/dxgi.dll"
  )
  [ -f "$iw8_gptk4_dir/wine/aarch64-windows/nvapi64.dll" ] && sig_files+=("$iw8_gptk4_dir/wine/aarch64-windows/nvapi64.dll")
  [ -f "$iw8_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" ] && sig_files+=("$iw8_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll")
  ca_bin=$(sil_ca_gptk4_ca_bin "$iw8_gptk4_ca_fw" 2>/dev/null || true)
  [ -n "$ca_bin" ] && [ -f "$ca_bin" ] && sig_files+=("$ca_bin")
  sig_expected=$(sil_ca_engine_sig "$header" "${sig_files[@]}")

  if [ -x "$iw8_ca_engine/bin/wine" ] &&
     [ -x "$iw8_ca_engine/bin/wineserver" ] &&
     [ -f "$iw8_ca_engine/.sil-iw8-ca-sig" ] &&
     [ "$(cat "$iw8_ca_engine/.sil-iw8-ca-sig" 2>/dev/null || true)" = "$sig_expected" ] &&
     [ -d "$iw8_ca_engine/lib/wine/aarch64-unix/wine.app" ] &&
     [ "$iw8_ca_engine/lib/external/CrossArchitecture.framework" -ef "$iw8_gptk4_ca_fw" ] &&
     [ "$iw8_ca_engine/lib/external/D3DMetal.framework" -ef "$iw8_gptk4_fw" ] &&
     [ "$iw8_ca_engine/lib/wine/aarch64-unix/d3d12.so" -ef "$iw8_gptk4_dir/external/libd3dshared.dylib" ] &&
     cmp -s "$iw8_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so" "$iw8_ca_engine/lib/wine/aarch64-unix/libcrossarchitecture.so" 2>/dev/null &&
     cmp -s "$iw8_gptk4_dir/wine/aarch64-windows/libcrossarchitecture.dll" "$iw8_ca_engine/lib/wine/aarch64-windows/libcrossarchitecture.dll" 2>/dev/null &&
     cmp -s "$iw8_gptk4_dir/wine/aarch64-windows/d3d12.dll" "$iw8_ca_engine/lib/wine/aarch64-windows/d3d12.dll" 2>/dev/null &&
     cmp -s "$iw8_gptk4_dir/wine/aarch64-windows/d3d12core.dll" "$iw8_ca_engine/lib/wine/aarch64-windows/d3d12core.dll" 2>/dev/null &&
     cmp -s "$iw8_gptk4_dir/wine/aarch64-windows/dxgi.dll" "$iw8_ca_engine/lib/wine/aarch64-windows/dxgi.dll" 2>/dev/null &&
     { [ ! -f "$iw8_gptk4_dir/wine/aarch64-windows/nvapi64.dll" ] ||
       cmp -s "$iw8_gptk4_dir/wine/aarch64-windows/nvapi64.dll" "$iw8_ca_engine/lib/wine/aarch64-windows/nvapi64.dll" 2>/dev/null; } &&
     { [ ! -f "$iw8_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" ] ||
       cmp -s "$iw8_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$iw8_ca_engine/lib/wine/aarch64-windows/nvngx-on-metalfx.dll" 2>/dev/null; } &&
     { [ ! -f "$iw8_ca_engine/lib/wine/aarch64-unix/winebus.so" ] ||
       { [ -f "$kit/tools/crossarch-controllers.sh" ] && . "$kit/tools/crossarch-controllers.sh" && sil_ca_winebus_has_sdl "$iw8_ca_engine"; }; } &&
     { ! declare -F sil_ca_engine_layout_ok >/dev/null 2>&1 ||
       sil_ca_engine_layout_ok "$iw8_ca_engine" "$home" "${SIL_CA_WINE_VERSION:-wine-macfixes-11.23-build8-macos-arm64}" "$iw8_ca_wine_sha256" "$iw8_ca_overlay"; }; then
    return 0
  fi

  mkdir -p "$home/cache" || die "Could not create Siliconium cache directory."
  sil_ca_acquire_lock "$iw8_ca_engine.pid" "Cannot lock the IW8-Mod CrossArchitecture engine cache."
  trap 'if [ -n "$stage" ]; then rm -rf "$stage"; fi; sil_ca_release_lock "$iw8_ca_engine.pid"' EXIT
  sil_ca_recover_engine "$iw8_ca_engine" || die "Could not restore the previous IW8-Mod ARM64 engine."

  dl_cache="$home/cache/bo7-crossarch-downloads"
  tar_file="$dl_cache/wine-macfixes-11.23-build8-macos-arm64.tar.xz"
  printf '==> %s\n' "Staging Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 engine for IW8-Mod (Warzone)"
  stage=$(mktemp -d "$home/cache/iw8-crossarch-engine.tmp.XXXXXX") || die "Could not create CrossArchitecture staging folder."
  if declare -F sil_ca_stage_shared_engine >/dev/null 2>&1; then
    top=$(sil_ca_stage_shared_engine "$home" "$tar_file" "" "$iw8_ca_wine_url" \
      "${SIL_CA_WINE_VERSION:-wine-macfixes-11.23-build8-macos-arm64}" "$iw8_ca_wine_sha256" \
      "$iw8_ca_overlay" "$stage" "Downloading Native ARM64 Wine Runtime") ||
      die "Failed to download or stage shared ARM64 Wine runtime for IW8-Mod."
  else
    tar_file=$(sil_ca_ensure_wine_archive "$tar_file" "" "$iw8_ca_wine_url" "$iw8_ca_wine_sha256" "Downloading Native ARM64 Wine Runtime") ||
      die "Failed to download or verify signed ARM64 Wine runtime."
    /usr/bin/tar -xJf "$tar_file" -C "$stage" || die "Failed to extract ARM64 Wine runtime."
    top=$(find "$stage" -mindepth 1 -maxdepth 1 -type d | head -n 1)
    [ -n "$top" ] && [ -d "$top/lib/wine/aarch64-unix/wine.app" ] || die "Extracted ARM64 Wine archive is missing wine.app."

    # Overlay Siliconium's optimized Wine 12 CrossArchitecture modules, preserving stock SDL2 winebus.so when needed.
    cp -f "$top/lib/wine/aarch64-unix/winebus.so" "$top/lib/wine/aarch64-unix/winebus.so.stock" 2>/dev/null || true
    /bin/bash "$kit/tools/crossarch-overlay.sh" "$iw8_ca_overlay" "$top" || die "Failed to apply Siliconium CrossArchitecture overlay."
    sil_ca_restore_sdl_winebus "$top" "$top/lib/wine/aarch64-unix/winebus.so.stock"
  fi

  # Link user-imported Apple GPTK 4 frameworks & ARM64 Wine modules (never bundled in Siliconium)
  sil_ca_link_gptk4_runtime "$top" "$iw8_gptk4_dir" || die "Could not stage Apple GPTK 4 CrossArchitecture modules."
  printf '%s\n' "$sig_expected" > "$top/.sil-iw8-ca-sig" || die "Could not save the IW8-Mod engine signature."
  [[ -x "$top/bin/wineserver" && -d "$top/lib/external/CrossArchitecture.framework" &&
     -d "$top/lib/external/D3DMetal.framework" && -f "$top/lib/external/libd3dshared.dylib" ]] ||
    die "Incomplete IW8-Mod CrossArchitecture runtime."
  sil_ca_swap_engine "$iw8_ca_engine" "$top" .sil-iw8-ca-sig bin/wine ||
    die "Could not finalize CrossArchitecture engine for IW8-Mod."
)

sil_iw8_sync_module() (   # <src> <dst>
  if declare -F sil_dx12_sync_module >/dev/null 2>&1; then
    sil_dx12_sync_module "$1" "$2" ".iw8-module"
    exit $?
  fi
  local temp
  [[ -f "$1" && ! -L "$2" && ( ! -e "$2" || -f "$2" ) ]] || return 1
  cmp -s "$1" "$2" 2>/dev/null && return 0
  temp=$(mktemp "${2%/*}/.iw8-module.XXXXXX") || return 1
  trap 'rm -f "$temp"' EXIT
  cp -p "$1" "$temp" && cmp -s "$1" "$temp" && mv -f "$temp" "$2"
)

sil_iw8_has_metalfx_dll() {   # <arch_subdir> [gptk4_dir] [sys32_dir]
  sil_ca_has_metalfx_dll "$1" "${2:-$iw8_gptk4_dir}" "${3:-}"
}

sil_iw8_pre_metal_ca_abort() {   # <session_log>
  sil_dx12_pre_metal_ca_abort "$1"
}

sil_iw8_controllers() {
  declare -F sil_ca_setup_controller_env >/dev/null 2>&1 || . "$kit/tools/crossarch-controllers.sh"
  sil_ca_setup_controller_env
}

sil_iw8_active_pids() {   # <active_pfx>
  local pfx=${1:-} pfx_real="" default_home=0
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0
  [ "${home:-}" = "$HOME/Library/Application Support/Siliconium" ] && default_home=1
  pfx_real=$(cd -P -- "$pfx" 2>/dev/null && pwd -P) || pfx_real="$pfx"
  pfx_real=${pfx_real%/}
  local pid cmd cwd
  while IFS= read -r pid; do
    [ -n "$pid" ] && [ "$pid" != "$$" ] || continue
    if [ "$default_home" = 1 ]; then
      cmd=$(/bin/ps -p "$pid" -o command= 2>/dev/null || true)
      if printf '%s' "$cmd" | grep -iqE '(^|[[:space:]"])C:\\iw8mod\\(iw8-mod|ModernWarfare|game_dx12_ship_replay)\.exe([[:space:]"]|$)'; then
        printf '%s\n' "$pid"
        continue
      fi
    fi
    cwd=$(/usr/sbin/lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | awk '/^n/ && !seen { print substr($0, 2); seen=1 }' || true)
    case "$cwd/" in "$pfx_real/"*) printf '%s\n' "$pid" ;; esac
  done < <(/bin/ps -axo pid=,command= 2>/dev/null | LC_ALL=C awk '
    {
      pid = $1
      low = tolower($0)
      if (low ~ /awk|iw8mod\.sh/) next
      if (low ~ /(^|[[:space:]"\\\/])(iw8-mod|modernwarfare|game_dx12_ship_replay)\.exe([[:space:]"]|$)/) {
        print pid
      }
    }' || true)
}

sil_iw8_wait_for_game() {   # <wine_pid> <active_pfx>
  local pid=$1 pfx=${2:-${iw8_ca_prefix:-}} rc=0
  wait "$pid" || rc=$?
  # If iw8-mod.exe exited 0 after spawning a replacement (-updated self-update,
  # runas elevation, or detached cmd.exe /d /c start "" /wait child), keep
  # waiting until all IW8-Mod launcher/game processes in this prefix finish.
  if [ "$rc" = 0 ]; then
    local settle_delay="0.5" poll_delay="1"
    if [ "${SIL_TEST_MODE:-0}" = "1" ]; then
      settle_delay="0.05"
      poll_delay="0.05"
    fi
    sleep "$settle_delay"
    while [ -n "$(sil_iw8_active_pids "$pfx")" ]; do
      sleep "$poll_delay"
    done
  fi
  return "$rc"
}

sil_iw8_extract_launcher_error() {   # <session_log> <active_pfx> [min_epoch]
  local logf=${1:-} pfx=${2:-} min_epoch=${3:-0} err="" u llog lname mt="" txt="" best_mt=-1 best_err="" saw_closed=0
  if [ -n "$pfx" ] && [ -d "$pfx/drive_c/users" ] && [ ! -L "$pfx/drive_c/users" ]; then
    for u in "$pfx/drive_c/users/"*; do
      [ -d "$u" ] && [ ! -L "$u" ] || continue
      for lname in launcher.log launcher-2.log; do
        llog="$u/AppData/Local/iw8-mod/$lname"
        [ -f "$llog" ] && [ ! -L "$llog" ] && [ -s "$llog" ] || continue
        mt=$(/usr/bin/stat -f '%m' "$llog" 2>/dev/null || echo 0)
        case "$mt" in ''|*[!0-9]*) mt=0 ;; esac
        [ "$mt" -ge "$min_epoch" ] || continue
        txt=$(LC_ALL=C tr -d '\r' < "$llog" 2>/dev/null || true)
        if printf '%s\n' "$txt" | grep -Fq 'The game closed.'; then
          saw_closed=1
          continue
        fi
        err=$(printf '%s\n' "$txt" | awk '/\[ERROR\]/ { line = $0 } END { print line }')
        if [ -n "$err" ] && [ "$mt" -ge "$best_mt" ]; then
          best_mt=$mt
          best_err="$err"
        fi
      done
    done
  fi
  if [ -n "$best_err" ]; then
    printf '%s\n' "$best_err"
    return 0
  fi
  [ "$saw_closed" = 1 ] && return 0
  if [ -n "$logf" ] && [ -f "$logf" ] && [ ! -L "$logf" ]; then
    # Wine conhost wraps stdout lines at 80 cols; join continuation lines that do not start with '['.
    err=$(LC_ALL=C tr -d '\r' < "$logf" 2>/dev/null | awk '
      /^\[/ {
        if (cur != "" && index(cur, "[ERROR]") > 0) last = cur
        cur = $0
        next
      }
      cur != "" { cur = cur $0 }
      END {
        if (cur != "" && index(cur, "[ERROR]") > 0) last = cur
        print last
      }
    ')
  fi
  [ -n "$err" ] && printf '%s\n' "$err"
}

sil_iw8_crossarch_stop() {
  local dm_bin gpctl pfx stop_wine=""
  if [ "${home:-}" = "$HOME/Library/Application Support/Siliconium" ]; then
    pkill -TERM -if 'C:\\iw8mod\\(iw8-mod|ModernWarfare|game_dx12_ship_replay)\.exe' 2>/dev/null || true
  fi
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  dm_bin="${SIL_DISPLAYMODE_BIN:-${kit:-}/tools/displaymode}"
  if sil_dx12_display_should_restore_on_stop "${home:-}"; then
    sil_dx12_display_restore "$dm_bin" "$gpctl" "${home:-}" "${kit:-}" "" 1
  fi
  if [ ! -L "$home/cache" ] && [ ! -L "$iw8_ca_engine" ] && [ ! -L "$iw8_ca_engine/bin" ] &&
     [ ! -L "$iw8_ca_engine/bin/wineserver" ] && [ -x "$iw8_ca_engine/bin/wineserver" ]; then
    if [ ! -L "$iw8_ca_engine/bin/wine" ] && [ -x "$iw8_ca_engine/bin/wine" ]; then
      stop_wine="$iw8_ca_engine/bin/wine"
    fi
    for pfx in "$home/prefix-iw8-crossarch" "$home/prefix-iw8-crossarch-144" "$home/prefix-iw8-crossarch-138"; do
      [ ! -L "$pfx" ] && [ -d "$pfx" ] || continue
      if [ -n "$stop_wine" ] && pgrep -qf "$iw8_ca_engine/bin/wineserver" 2>/dev/null; then
        WINEPREFIX="$pfx" WINESERVER="$iw8_ca_engine/bin/wineserver" \
          WINEDLLPATH="$iw8_ca_engine/lib/wine" WINEDEBUG=-all \
          WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
          "$stop_wine" sc stop zprx-brynhildr </dev/null >/dev/null 2>&1 || true
      fi
      WINEPREFIX="$pfx" sil_ca_stop_wineserver "$iw8_ca_engine/bin/wineserver"
    done
    if [ -n "${iw8_ca_prefix:-}" ] &&
       [ "$iw8_ca_prefix" != "$home/prefix-iw8-crossarch" ] &&
       [ "$iw8_ca_prefix" != "$home/prefix-iw8-crossarch-144" ] &&
       [ "$iw8_ca_prefix" != "$home/prefix-iw8-crossarch-138" ] &&
       [ ! -L "$iw8_ca_prefix" ] && [ -d "$iw8_ca_prefix" ]; then
      if [ -n "$stop_wine" ] && pgrep -qf "$iw8_ca_engine/bin/wineserver" 2>/dev/null; then
        WINEPREFIX="$iw8_ca_prefix" WINESERVER="$iw8_ca_engine/bin/wineserver" \
          WINEDLLPATH="$iw8_ca_engine/lib/wine" WINEDEBUG=-all \
          WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
          "$stop_wine" sc stop zprx-brynhildr </dev/null >/dev/null 2>&1 || true
      fi
      WINEPREFIX="$iw8_ca_prefix" sil_ca_stop_wineserver "$iw8_ca_engine/bin/wineserver"
    fi
  fi
}

# Apple Silicon M1-M6+ hardware-adaptive preset + always-enforced IW8
# stability guards for CrossArchitecture.
# Sets callers' hw/display vars: mem_gb, gpu_cores, pcores, chip_gen, gpu_tier,
# workers, vram_scale, tex_res, shadow_res, render_res, aa_mode, cfg_w, cfg_h,
# target_res, dm_bin, iw8_drawables.
sil_iw8_tune_prefix() {   # <prefix> <stamp_name> [allow_verdansk_pro]
  local pfx=$1 stamp_name=$2
  local ram_gb cpu_brand gpu_weight gpu_score hw_detected cur_w=1920 cur_h=1080 cur_hz=60 hw_sig
  local detected=1 game_hz="" sil_plan_w="" sil_plan_h="" sil_plan_hz="" sil_plan_kind="" plan_rc=0
  local res_pattern='^[[:blank:]]*([1-9][0-9]{0,4})[[:blank:]]*([[:blank:]xX]|×)[[:blank:]]*([1-9][0-9]{0,4})[[:blank:]]*$'
  local raw_drawables=""
  sil_dx12_detect_hw 650 strict
  detected=$hw_detected

  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  sil_dx12_display_clear_stale "$dm_bin" "${home:-}" "$kit" always
  sil_dx12_display_current "$dm_bin"

  target_res="" cfg_w="$cur_w" cfg_h="$cur_h"
  if [[ ${IW8MOD_RES:-} =~ $res_pattern ]] && [ "${BASH_REMATCH[1]}" -le 32767 ] && [ "${BASH_REMATCH[3]}" -le 32767 ]; then
    cfg_w="${BASH_REMATCH[1]}"; cfg_h="${BASH_REMATCH[3]}"
    target_res="$cfg_w $cfg_h"
  elif [ "${IW8MOD_RES:-}" = "none" ] || [ "${IW8MOD_DISPLAY_MODE:-${DISPLAY_MODE:-1}}" = 0 ]; then
    target_res="none"
  else
    if [ "$gpu_tier" -lt 2 ] && [ "$cur_w" -gt 1920 ]; then
      cfg_w=1920; cfg_h=1080
    elif [ "$gpu_tier" -lt 4 ] && [ "$cur_w" -gt 2560 ]; then
      cfg_w=2560; cfg_h=1440
    elif [ "$cur_w" -gt 3840 ]; then
      cfg_w=3840; cfg_h=2160
    fi
    target_res="$cfg_w $cfg_h"
  fi

  if [ "$target_res" != "none" ] && [ -x "$dm_bin" ]; then
    plan_rc=0
    sil_dx12_display_plan "$dm_bin" "$cfg_w" "$cfg_h" "${home:-}/logs/displaymode.log" "IW8-Mod" "$cur_w" "$cur_h" || plan_rc=$?
    if [ "$plan_rc" -eq 2 ]; then
      target_res="none"
      cfg_w="$cur_w"; cfg_h="$cur_h"
    elif [ "$plan_rc" -eq 0 ]; then
      case "${sil_plan_w:-}" in [1-9]*) cfg_w="$sil_plan_w" ;; esac
      case "${sil_plan_h:-}" in [1-9]*) cfg_h="$sil_plan_h" ;; esac
      target_res="$cfg_w $cfg_h"
    fi
  fi

  if [ "$pcores" -ge 12 ]; then workers=8
  elif [ "$pcores" -ge 8 ]; then workers=6
  elif [ "$pcores" -ge 6 ]; then workers=4
  elif [ "$pcores" -ge 4 ]; then workers=3
  else workers=2; fi
  [ -n "${IW8MOD_WORKERS:-}" ] && workers="$IW8MOD_WORKERS"

  if [ "$mem_gb" -le 12 ]; then
    vram_scale="0.50"; tex_res="3"; shadow_res="Low"; render_res="80"; aa_mode="SMAA 1x"
  elif [ "$mem_gb" -le 20 ]; then
    # High reached 15.75 GB App on Caldera, with the 3D scene lost
    # while the HUD still rendered. Use Normal for the low-memory tier.
    vram_scale="0.50"; tex_res="1"; shadow_res="Low"; render_res="85"; aa_mode="SMAA 1x"
  elif [ "$mem_gb" -le 36 ]; then
    render_res="100"; aa_mode="SMAA T2x"
    if [ "$mem_gb" -ge 32 ] && [ "$gpu_tier" -ge 2 ]; then
      vram_scale="0.75"; tex_res="0"; shadow_res="High"
    elif [ "$gpu_tier" -ge 2 ]; then
      vram_scale="0.65"; tex_res="1"; shadow_res="Normal"
    else
      vram_scale="0.60"; tex_res="1"; shadow_res="Low"
    fi
  else
    vram_scale="0.85"; tex_res="0"; shadow_res="High"; render_res="100"; aa_mode="SMAA T2x"
  fi
  [ -n "${IW8MOD_VRAM_SCALE:-}" ] && vram_scale="$IW8MOD_VRAM_SCALE"

  # Omit monitor resolution from hw_sig so plugging/unplugging an external
  # display never resets the player's customized in-game graphics settings.
  hw_sig="iw8-v5:M${chip_gen}:${mem_gb}g:${gpu_cores}g:t${gpu_tier}:${pcores}p:w${workers}:${tex_res}:${shadow_res}:${render_res}:${vram_scale}"

  # Match BO7/BO6/Cold War/MW4 triple-buffering default (3 on >=16 GB Macs,
  # 2 on <=12 GB Macs) so Direct Scanout never stalls on CAMetalLayer.nextDrawable.
  if [ "$mem_gb" -ge 16 ]; then
    iw8_drawables=3
  else
    iw8_drawables=2
  fi
  if [ "${3:-0}" = 1 ] && [ "$iw8_profile_version" = 1.44.0 ] &&
     [ "${IW8MOD_PERF_TUNE:-1}" != 0 ] && [ "$detected" = 1 ] &&
     [ "$cpu_brand" = "Apple M1 Pro" ] && [ "$mem_gb" -ge 16 ]; then
    # The 1.44 menu saved High as 0. Keep the RAM and P-core tiers, and
    # query the target display instead of copying the test monitor's 160 Hz.
    tex_res=0
    hw_sig="$hw_sig:verdansk-pro1"
    if [ "$target_res" != none ] && [[ "${sil_plan_hz:-}" =~ ^[1-9][0-9]{1,2}$ ]]; then
      game_hz=$sil_plan_hz
    fi
  fi
  raw_drawables="${IW8MOD_CA_DRAWABLES:-${IW8MOD_MAX_DRAWABLES:-}}"
  case "$raw_drawables" in
    2|3) iw8_drawables="$raw_drawables" ;;
  esac

  sil_iw8_tune_profiles "$pfx" "$stamp_name" "$hw_sig" \
    "${IW8MOD_PERF_TUNE:-1}" "${IW8MOD_BORDERLESS:-1}" "$mem_gb" "$vram_scale" "$workers" \
    "${cfg_w}x${cfg_h}" "$render_res" "$tex_res" "$shadow_res" "$aa_mode" "$iw8_profile_version" "$game_hz" ||
    die "Could not safely update the IW8 settings in the Wine prefix."
}

# Keep each version/backend/IR-flag Metal shader cache isolated.
# Sets caller-visible iw8_eff_stage_bc, iw8_eff_rm, iw8_eff_vram_cap, flush_frag_nan.
sil_iw8_crossarch_metal() {
  local mtl4_default=1 bc_default=0 nan_default=0 precise=1 fnf_default=1 gen="${chip_gen:-1}"
  local fast_ir="${IW8MOD_D3DM_FAST_IR:-${IW8MOD_FAST_IR:-0}}"
  local raw_mtl4="${IW8MOD_D3DM_MTL4:-}"
  local raw_rgb32="" raw_mlc="" raw_ldb="" raw_uat="" raw_rsc="" raw_ftu="" raw_ffn=""
  local raw_stage_bc="" raw_coh="" coh_default="" raw_rm="" raw_vram_mb=""
  [[ "$gen" =~ ^[0-9]+$ ]] || gen=1
  if [ "${iw8_profile_version:-}" = 1.44.0 ] || [ "${iw8_profile_version:-}" = 1.38.3 ]; then
    # Live Verdansk 1.44 A/B verified: Metal 3 beats Metal 4 in 16-bot grounded
    # gameplay; Compute-only bounds check (sbm=0x100) + Compute-only coherent
    # (coh=0x100) eliminate AGX variant-limit warnings across all Macs; Apple7
    # (M1 family) defaults to nan=0,0 + pi=0 with gotg.exe fragment-NaN flush
    # (+17-27% FPS, -350 MB Metal RAM, 100% pixel-clean), while Apple8+ (M2+)
    # keeps nan=1,1 + pi=1 for M2+ NaN/Inf speckle & Z-invariance protection.
    mtl4_default=0
    bc_default=1
    coh_default="0x100"
    if [ "$gen" -ge 2 ]; then
      nan_default=1
      precise=1
    else
      nan_default=0
      precise=0
    fi
  elif [ "$gen" -ge 2 ]; then
    # M2/M3/M4/M5+ GPUs (Apple8+, where D3DMetal enables
    # IRCompilerEnableShaderDetection) keep Apple's D3DMetal bounds/NaN/Inf
    # defaults on while preserving M1 (Apple7) 1.64/1.67 fast defaults.
    bc_default=1
    nan_default=1
  fi
  if [ "$fast_ir" != 0 ]; then
    bc_default=0
    nan_default=0
    precise=0
    fnf_default=0
  fi
  case "$raw_mtl4" in
    0|1) export D3DM_MTL4="$raw_mtl4" ;;
    *)   export D3DM_MTL4="$mtl4_default" ;;
  esac
  export D3DM_BOUNDS_CHECK="${IW8MOD_D3DM_BOUNDS_CHECK:-$bc_default}"
  export D3DM_SAMPLE_NAN_TO_ZERO="${IW8MOD_D3DM_SAMPLE_NAN_TO_ZERO:-$nan_default}"
  export D3DM_FLUSH_POS_INF_TO_NAN="${IW8MOD_D3DM_FLUSH_POS_INF_TO_NAN:-$nan_default}"
  export D3DM_POSITION_INVARIANCE="${IW8MOD_D3DM_POSITION_INVARIANCE:-$precise}"
  flush_frag_nan="${IW8MOD_FLUSH_FRAG_NAN:-${MW19_FLUSH_FRAG_NAN:-$fnf_default}}"
  if [ -n "${IW8MOD_D3DM_EXE_OVERRIDE:-}" ]; then
    export D3DM_EXE_OVERRIDE="$IW8MOD_D3DM_EXE_OVERRIDE"
  elif [ "$flush_frag_nan" != 0 ]; then
    # D3DMetal's built-in gotg.exe profile enables IRCompilerFlushFragmentColorNanToZero.
    export D3DM_EXE_OVERRIDE="gotg.exe"
  else
    export D3DM_EXE_OVERRIDE="IW8Mod-Siliconium-CA"
  fi
  raw_rgb32="${IW8MOD_D3DM_RGB32_TYPED_BUFFERS:-${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}}"
  case "$raw_rgb32" in
    0|1) export D3DM_SUPPORT_RGB32_TYPED_BUFFERS="$raw_rgb32" ;;
    off|OFF|default|DEFAULT) unset D3DM_SUPPORT_RGB32_TYPED_BUFFERS ;;
  esac
  raw_mlc="${IW8MOD_D3DM_MIN_LOD_CLAMP:-${D3DM_MIN_LOD_CLAMP:-}}"
  case "$raw_mlc" in
    0|1) export D3DM_MIN_LOD_CLAMP="$raw_mlc" ;;
    off|OFF|default|DEFAULT) unset D3DM_MIN_LOD_CLAMP ;;
  esac
  raw_ldb="${IW8MOD_D3DM_LOD_BIAS:-${D3DM_LOD_BIAS:-}}"
  case "$raw_ldb" in
    0|1) export D3DM_LOD_BIAS="$raw_ldb" ;;
    off|OFF|default|DEFAULT) unset D3DM_LOD_BIAS ;;
  esac
  # Keep BO7's LLVM/AIR overrides unset by default on IW8 (2019 DX12 shaders):
  # live Rebirth Island / Caldera bisection showed those flags corrupt IW8
  # terrain and lighting shaders. Leave them absent unless explicitly requested.
  if [ "${IW8MOD_AIR_DISCARD_NORETURN:-0}" != 0 ]; then export AIR_DISCARD_FRAGMENT_NORETURN="$IW8MOD_AIR_DISCARD_NORETURN"; else unset AIR_DISCARD_FRAGMENT_NORETURN; fi
  if [ "${IW8MOD_METALFE_REASSOCIATE:-0}" != 0 ]; then export METALFE_EARLY_REASSOCIATE="$IW8MOD_METALFE_REASSOCIATE"; else unset METALFE_EARLY_REASSOCIATE; fi
  if [ "${IW8MOD_AGX3_HOIST:-0}" != 0 ]; then export LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF="$IW8MOD_AGX3_HOIST"; else unset LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF; fi

  # Shared Metal 4 optimizer interposer (libdx12-metal4-opt-arm64.dylib):
  # - Per-stage D3DM_BOUNDS_CHECK (IW8MOD_STAGE_BC=1 default, SIL_BC_STAGE_MASK=0x100
  #   Compute-only / Graphics bc=0): live-verified on Verdansk 1.44 (+8.4% aerial,
  #   +3.4% skydive, -31% cutscene GPU time, lower RAM, 100% pixel-clean, rc=0).
  # - Dynamic DXGI/NVAPI VRAM budget cap on <=20 GB unified-memory Macs
  #   (3584 / 6144 / 8192 MiB; unset on >=24 GB or when overridden to 0/off).
  # - MetalFX reactiveMaskMode and Wave A2 IR spill knobs remain opt-in & cache-isolated.
  # - Explicitly export SIL_STAGE_BC=0 whenever per-stage BC is inactive (e.g.
  #   IW8MOD_STAGE_BC=0 or D3DM_BOUNDS_CHECK=0) so attaching libdx12-metal4-opt-arm64.dylib
  #   for VRAM cap never falls back to its internal Hook 1 default.
  iw8_eff_stage_bc=0
  iw8_eff_rm=""
  iw8_eff_vram_cap=""
  if [ -n "${iw8_auto_cap_fix:-}" ] && [ "${SIL_CAP_FIX:-}" = "$iw8_auto_cap_fix" ]; then
    unset SIL_CAP_FIX
  fi
  if [ -n "${iw8_auto_eft_w3d:-}" ] && [ "${SIL_EFT_W3D_FIX:-}" = "$iw8_auto_eft_w3d" ]; then
    unset SIL_EFT_W3D_FIX
  fi
  iw8_eff_cap_fix=0
  iw8_eff_eft_w3d=0
  iw8_auto_cap_fix=""
  iw8_auto_eft_w3d=""
  local had_sil_cap=0 had_sil_eft=0
  [ -n "${SIL_CAP_FIX+x}" ] && had_sil_cap=1
  [ -n "${SIL_EFT_W3D_FIX+x}" ] && had_sil_eft=1
  local m4_opt_dylib="${kit:+${kit}/payload/dx12/libdx12-metal4-opt-arm64.dylib}"
  if [ -z "${kit:-}" ] || [ -f "$m4_opt_dylib" ]; then
    local raw_cap_fix="${IW8MOD_CAP_FIX:-${SIL_CAP_FIX:-1}}" raw_eft_w3d="" ir_root="${iw8_ca_engine:-}"
    case "$raw_cap_fix" in
      0|off|OFF|disabled|DISABLED) iw8_eff_cap_fix=0 ;;
      *)                           iw8_eff_cap_fix=1 ;;
    esac
    export SIL_CAP_FIX="$iw8_eff_cap_fix"
    [ "$had_sil_cap" = 0 ] && iw8_auto_cap_fix="$iw8_eff_cap_fix"

    declare -F sil_dx12_ir_converter_uuid_matches >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/dx12-common.sh" ] || . "$kit/tools/dx12-common.sh"
    if { [ -z "$ir_root" ] || [ ! -e "$ir_root/lib/external/D3DMetal.framework" ]; } &&
       [ -n "${iw8_gptk4_dir:-}" ] && [ -e "${iw8_gptk4_dir}/D3DMetal.framework" ]; then
      ir_root="$iw8_gptk4_dir"
    fi
    if declare -F sil_dx12_ir_converter_uuid_matches >/dev/null 2>&1 &&
       sil_dx12_ir_converter_uuid_matches "$ir_root"; then
      raw_eft_w3d="${IW8MOD_EFT_W3D_FIX:-${SIL_EFT_W3D_FIX:-1}}"
      case "$raw_eft_w3d" in
        0|off|OFF|disabled|DISABLED) iw8_eff_eft_w3d=0 ;;
        *)                           iw8_eff_eft_w3d=1 ;;
      esac
      export SIL_EFT_W3D_FIX="$iw8_eff_eft_w3d"
      [ "$had_sil_eft" = 0 ] && iw8_auto_eft_w3d="$iw8_eff_eft_w3d"
    else
      iw8_eff_eft_w3d=0
      [ "$had_sil_eft" = 0 ] && iw8_auto_eft_w3d=0
      export SIL_EFT_W3D_FIX=0
    fi
  else
    [ "$had_sil_cap" = 0 ] && iw8_auto_cap_fix=0
    [ "$had_sil_eft" = 0 ] && iw8_auto_eft_w3d=0
    export SIL_CAP_FIX=0
    export SIL_EFT_W3D_FIX=0
  fi
  if [ "${IW8MOD_METAL4_OPT:-1}" != 0 ] && [ "${SIL_METAL4_OPT:-1}" != 0 ]; then
    declare -F sil_dx12_norm_mask >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/dx12-common.sh" ] || . "$kit/tools/dx12-common.sh"
    raw_uat="${IW8MOD_IR_UNALIGNED_TYPED:-${SIL_IR_UNALIGNED_TYPED:-}}"
    case "$raw_uat" in
      0|1) export SIL_IR_UNALIGNED_TYPED="$raw_uat" ;;
      off|OFF|default|DEFAULT) unset SIL_IR_UNALIGNED_TYPED ;;
    esac
    raw_rsc="${IW8MOD_IR_REDUCE_SINCOS:-${SIL_IR_REDUCE_SINCOS:-}}"
    case "$raw_rsc" in
      0|1) export SIL_IR_REDUCE_SINCOS="$raw_rsc" ;;
      off|OFF|default|DEFAULT) unset SIL_IR_REDUCE_SINCOS ;;
    esac
    raw_ftu="${IW8MOD_IR_FLOAT_TO_UNORM:-${SIL_IR_FLOAT_TO_UNORM:-}}"
    case "$raw_ftu" in
      0|1) export SIL_IR_FLOAT_TO_UNORM="$raw_ftu" ;;
      off|OFF|default|DEFAULT) unset SIL_IR_FLOAT_TO_UNORM ;;
    esac
    raw_ffn="${IW8MOD_IR_FLUSH_FRAG_NAN:-${SIL_IR_FLUSH_FRAG_NAN:-}}"
    case "$raw_ffn" in
      0|1) export SIL_IR_FLUSH_FRAG_NAN="$raw_ffn" ;;
      *)   unset SIL_IR_FLUSH_FRAG_NAN ;;
    esac

    raw_stage_bc="${IW8MOD_STAGE_BC:-${SIL_STAGE_BC:-1}}"
    if [ "$D3DM_BOUNDS_CHECK" != 0 ] && [ "$raw_stage_bc" != 0 ]; then
      iw8_eff_stage_bc=1
      export SIL_STAGE_BC=1
      export SIL_BC_STAGE_MASK="${IW8MOD_BC_STAGE_MASK:-${SIL_BC_STAGE_MASK:-0x100}}"
    else
      export SIL_STAGE_BC=0
      unset SIL_BC_STAGE_MASK
    fi

    # Compute-only coherent (coh=0x100) removes device_coherent L1 cache bypass
    # from Graphics VS/FS shaders on Verdansk 1.44 / 1.38.3 (+30% skydive,
    # 100% pixel-clean, 0 AGX warnings); opt out via IW8MOD_IR_COHERENT_MASK=off.
    raw_coh="${IW8MOD_IR_COHERENT_MASK:-${SIL_IR_COHERENT_MASK:-$coh_default}}"
    case "$raw_coh" in
      ''|off|OFF|default|DEFAULT|all|ALL)
        unset SIL_IR_COHERENT_MASK
        ;;
      *)
        export SIL_IR_COHERENT_MASK="$raw_coh"
        ;;
    esac

    if [ "${D3DM_ENABLE_METALFX:-1}" != 0 ]; then
      # Default MetalFX reactiveMaskMode=0 (off) when MetalFX & metal4-opt are
      # active (parity with BO6/Cold War/MW4; live-verified -6% GPU & zero
      # ghosting with NVIDIA DLSS Quality on Verdansk 1.44).
      raw_rm="${IW8MOD_MTLFX_REACTIVE_MODE:-${SIL_MTLFX_REACTIVE_MODE:-0}}"
      case "$raw_rm" in
        0|1|2)
          iw8_eff_rm="$raw_rm"
          export SIL_MTLFX_REACTIVE_MODE="$iw8_eff_rm"
          ;;
        auto|AUTO)
          iw8_eff_rm="0"
          export SIL_MTLFX_REACTIVE_MODE="0"
          ;;
        *)
          unset SIL_MTLFX_REACTIVE_MODE
          ;;
      esac
    else
      unset SIL_MTLFX_REACTIVE_MODE
    fi

    if [ -n "${IW8MOD_VRAM_BUDGET_MB:-}" ]; then
      raw_vram_mb="$IW8MOD_VRAM_BUDGET_MB"
    elif [ -n "${SIL_VRAM_BUDGET_MB:-}" ]; then
      raw_vram_mb="$SIL_VRAM_BUDGET_MB"
    elif [ -n "${mem_gb:-}" ]; then
      if [ "$mem_gb" -le 12 ]; then
        raw_vram_mb="3584"
      elif [ "$mem_gb" -le 16 ]; then
        raw_vram_mb="6144"
      elif [ "$mem_gb" -le 20 ]; then
        raw_vram_mb="8192"
      fi
    fi
    case "$raw_vram_mb" in
      ''|0|off|OFF|*[!0-9]*)
        unset SIL_VRAM_BUDGET_MB
        ;;
      *)
        if [ "$raw_vram_mb" -ge 2048 ] && [ "$raw_vram_mb" -le 131072 ]; then
          iw8_eff_vram_cap="$raw_vram_mb"
          export SIL_VRAM_BUDGET_MB="$iw8_eff_vram_cap"
        else
          unset SIL_VRAM_BUDGET_MB
        fi
        ;;
    esac
  else
    unset SIL_STAGE_BC SIL_BC_STAGE_MASK SIL_IR_COHERENT_MASK SIL_MTLFX_REACTIVE_MODE SIL_VRAM_BUDGET_MB \
          SIL_IR_UNALIGNED_TYPED SIL_IR_REDUCE_SINCOS SIL_IR_FLOAT_TO_UNORM SIL_IR_FLUSH_FRAG_NAN
  fi

  local bc_tag=0 sn_tag=0 fi_tag=0 pi_tag=0 ov_tag="" ov_hash="" cache_suffix os_build
  [ "$D3DM_BOUNDS_CHECK" != 0 ] && bc_tag=1
  [ "$D3DM_SAMPLE_NAN_TO_ZERO" != 0 ] && sn_tag=1
  [ "$D3DM_FLUSH_POS_INF_TO_NAN" != 0 ] && fi_tag=1
  [ "$D3DM_POSITION_INVARIANCE" != 0 ] && pi_tag=1
  cache_suffix="$iw8_cache_id.crossarch.mtl${D3DM_MTL4}.bc${bc_tag}.nan${sn_tag}${fi_tag}.pi${pi_tag}"
  if [ "$D3DM_EXE_OVERRIDE" = "gotg.exe" ]; then
    cache_suffix="${cache_suffix}.fnf1"
  elif [ "$D3DM_EXE_OVERRIDE" = "IW8Mod-Siliconium-CA" ]; then
    cache_suffix="${cache_suffix}.fnf0"
  else
    ov_tag=$(printf '%s' "$D3DM_EXE_OVERRIDE" | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9' | /usr/bin/cut -c1-24)
    ov_hash=$(printf '%s' "$D3DM_EXE_OVERRIDE" | /usr/bin/shasum -a 256 | /usr/bin/awk '{print substr($1, 1, 6)}')
    cache_suffix="${cache_suffix}.ov${ov_tag:-custom}_${ov_hash}"
  fi
  [ -n "${AIR_DISCARD_FRAGMENT_NORETURN:-}" ] && cache_suffix="${cache_suffix}.air1"
  [ -n "${METALFE_EARLY_REASSOCIATE:-}" ] && cache_suffix="${cache_suffix}.reassoc1"
  [ -n "${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-}" ] && cache_suffix="${cache_suffix}.hoist1"
  case "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}" in 0|1) cache_suffix="${cache_suffix}.rgb${D3DM_SUPPORT_RGB32_TYPED_BUFFERS}" ;; esac
  case "${D3DM_MIN_LOD_CLAMP:-}" in 0|1) cache_suffix="${cache_suffix}.mlc${D3DM_MIN_LOD_CLAMP}" ;; esac
  case "${D3DM_LOD_BIAS:-}" in 0|1) cache_suffix="${cache_suffix}.ldb${D3DM_LOD_BIAS}" ;; esac
  if [ "${IW8MOD_METAL4_OPT:-1}" != 0 ] && [ "${SIL_METAL4_OPT:-1}" != 0 ]; then
    if [ "$iw8_eff_stage_bc" = 1 ]; then
      local eff_sbm_tag="100"
      if [ -n "${SIL_BC_STAGE_MASK:-}" ] && declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
        eff_sbm_tag=$(sil_dx12_norm_mask "$SIL_BC_STAGE_MASK" sbm)
        [ -n "$eff_sbm_tag" ] || eff_sbm_tag="100"
      fi
      cache_suffix="${cache_suffix}.sbm${eff_sbm_tag}"
    fi
    if [ -n "${SIL_SAMPLE_NAN_STAGE_MASK:-}" ]; then
      local eff_snm_tag=""
      eff_snm_tag=$(sil_dx12_norm_mask "$SIL_SAMPLE_NAN_STAGE_MASK" stage3)
      [ -n "$eff_snm_tag" ] && cache_suffix="${cache_suffix}.snm${eff_snm_tag}"
    fi
    case "${SIL_IR_UNALIGNED_TYPED:-}" in 0|1) cache_suffix="${cache_suffix}.uat${SIL_IR_UNALIGNED_TYPED}" ;; esac
    case "${SIL_IR_REDUCE_SINCOS:-}" in 0|1) cache_suffix="${cache_suffix}.rsc${SIL_IR_REDUCE_SINCOS}" ;; esac
    case "${SIL_IR_FLOAT_TO_UNORM:-}" in 0|1) cache_suffix="${cache_suffix}.ftu${SIL_IR_FLOAT_TO_UNORM}" ;; esac
    case "${SIL_IR_FLUSH_FRAG_NAN:-}" in 0|1) cache_suffix="${cache_suffix}.ffn${SIL_IR_FLUSH_FRAG_NAN}" ;; esac
    if [ -n "${SIL_IR_COHERENT_MASK:-}" ]; then
      local eff_coh_tag=""
      eff_coh_tag=$(sil_dx12_norm_mask "$SIL_IR_COHERENT_MASK" stage)
      [ -n "$eff_coh_tag" ] && cache_suffix="${cache_suffix}.coh${eff_coh_tag}"
    fi
    if [ -n "${SIL_IR_COMPAT_CLEAR_MASK:-}" ]; then
      local eff_cm_tag=""
      eff_cm_tag=$(sil_dx12_norm_mask "$SIL_IR_COMPAT_CLEAR_MASK" compat)
      if [ -n "$eff_cm_tag" ] && [ "$eff_cm_tag" != "0" ]; then
        cache_suffix="${cache_suffix}.cm${eff_cm_tag}"
        if [ -n "${SIL_IR_COMPAT_STAGE_MASK:-}" ]; then
          local eff_cms_tag=""
          eff_cms_tag=$(sil_dx12_norm_mask "$SIL_IR_COMPAT_STAGE_MASK" stage3)
          case "$eff_cms_tag" in
            ""|all|1fe|1ff|01fe|01ff) ;;
            *) cache_suffix="${cache_suffix}.cms${eff_cms_tag}" ;;
          esac
        fi
      fi
    fi
  fi
  if [ "${iw8_eff_eft_w3d:-0}" = 1 ]; then
    cache_suffix="${cache_suffix}.eft1"
  fi
  os_build=$(sil_iw8_os_build)
  [ -n "$os_build" ] && cache_suffix="${cache_suffix}.os${os_build}"
  export DIRHELPER_USER_DIR_SUFFIX="$cache_suffix"
  export WINE_METAL_MAX_DRAWABLES="${iw8_drawables:-3}"
}

# Log Wine sc operations cleanly without holding a pipe open if a Wine service
# inherits stderr (matching mw19_crossarch_sc).
sil_iw8_crossarch_sc() {   # <wine> <log_file> <verb> <service> [arguments...]
  local wine=$1 log_file=$2 verb=$3 service=$4 output summary rc=0
  shift 4
  output=$(mktemp "$home/logs/.iw8-sc.XXXXXX") || return 1
  WINEDEBUG=-all,err+sc "$wine" sc "$verb" "$service" "$@" > "$output" 2>&1 || rc=$?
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
      if (!rc && (verb=="create" || verb=="config")) result="OK"
      else if (rc && !names && !states && error ~ /failed to open service 1060$/) result="MISSING"
      else if (!rc && names==1 && match_name && states==1) {
        if (state=="4 RUNNING") result="RUNNING"
        if (state=="2 START_PENDING") result="START_PENDING"
        if (state=="1 STOPPED") result="STOPPED"
      }
      print result details (error ? " " error : "")
    }' "$output") || { rm -f "$output"; return 1; }
  rm -f "$output"
  printf '%s IW8-Mod CrossArch: sc %s %s rc=%s state=%s\n' "$(date +%FT%T)" "$verb" "$service" "$rc" "$summary" >> "$log_file"
  printf '%s\n' "${summary%% *}"
  return "$rc"
}

# Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 lane
# for IW8-Mod (1.44 / 1.38.3 / 1.64 / 1.67). Strictly isolated in
# prefix-iw8-crossarch{,-144,-138}.
sil_iw8_crossarch_play() {
  sil_iw8_check_platform || die "$iw8_error"
  mkdir -p "$home/cache" "$iw8_ca_cache" "$iw8_ca_logs" "$home/logs"

  # Script-scoped so Bash 3.2 EXIT traps still see them after die() or signals unwind locals.
  iw8_lock_held=0
  dm_pid="" dm_switched=0 drv_name="" has_drv=0 iw8_has_brynhildr=0 _iw8_ca_cleaned=0 wine_bin="" iw8_wine_pid=""
  dm_bin=""
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"

  sil_ca_acquire_lock "$iw8_ca_cache/launch.pid" "IW8-Mod (Warzone) is already starting or running."
  iw8_lock_held=1

  sil_iw8_start_ca_wineserver() {
    local mlog=0 mtarget="/dev/null"
    if [ "${IW8MOD_MSYNC_LOG:-0}" != 0 ]; then
      mlog=1
      mtarget="${1:-/dev/null}"
    fi
    sil_ca_start_wineserver "${WINESERVER:-}" -p60 "$kit/payload/mw4/libmw4-msync-vmmap.dylib" "${IW8MOD_MSYNC_FIX:-1}" "$mtarget" "$mlog" || true
  }

  sil_iw8_stop_ca_wineserver() {
    sil_ca_stop_wineserver "${1:-${WINESERVER:-}}"
  }

  cleanup_iw8_crossarch() {
    [ "${_iw8_ca_cleaned:-0}" = 1 ] && return 0
    _iw8_ca_cleaned=1
    trap - EXIT INT TERM
    unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
    if [ -n "${iw8_wine_pid:-}" ] && kill -0 "$iw8_wine_pid" 2>/dev/null; then
      kill -TERM "$iw8_wine_pid" 2>/dev/null || true
    fi
    # Restore HiDPI desktop & gamma BEFORE stopping driver service / wineserver.
    sil_dx12_display_restore "${dm_bin:-}" "${gpctl:-}" "${home:-}" "$kit" "${dm_pid:-}" "${dm_switched:-0}"
    if [ -x "${wine_bin:-}" ]; then
      local stopped_drv=0
      if [ "${has_drv:-0}" = 1 ] && [ -n "${drv_name:-}" ] && [ "$drv_name" != "zprx-brynhildr" ]; then
        WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
          "$wine_bin" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
        stopped_drv=1
      fi
      if [ "${iw8_has_brynhildr:-0}" = 1 ] || [ "${drv_name:-}" = "zprx-brynhildr" ]; then
        WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
          "$wine_bin" sc stop zprx-brynhildr </dev/null >/dev/null 2>&1 || true
        stopped_drv=1
      fi
      [ "$stopped_drv" = 1 ] && sleep 0.2
    fi
    if [ -n "${WINESERVER:-}" ] && [ -x "$WINESERVER" ]; then
      sil_iw8_stop_ca_wineserver "$WINESERVER"
    fi
    [ -n "${iw8_dir:-}" ] && sil_iw8_clear_lock "$iw8_dir"
    if [ -n "${iw8_ca_prefix:-}" ]; then
      rm -f -- "$iw8_ca_prefix"/drive_c/users/*/Documents/"Call of Duty Modern Warfare"*/report/~crash 2>/dev/null || true
    fi
    if [ "${iw8_lock_held:-0}" = 1 ]; then
      sil_ca_release_lock "$iw8_ca_cache/launch.pid"
      iw8_lock_held=0
    fi
  }
  trap cleanup_iw8_crossarch EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  sil_iw8_crossarch_ensure_engine || die "Could not prepare Native ARM64 CrossArchitecture + Apple GPTK 4 engine for IW8-Mod."
  . "$kit/tools/digest.sh" || die "Missing file integrity helpers."
  mkdir -p "$iw8_ca_prefix"

  # Never leak Rosetta FrameGen, Rosetta NOP/audio dylibs, or base engine CX_ROOT into ARM64 CrossArch
  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT WINELOADER ROSETTA_ADVERTISE_AVX D3DM_MAX_FPS

  wine_bin="$iw8_ca_engine/bin/wine"
  export PATH="$iw8_ca_engine/bin:$PATH"
  export WINEPREFIX="$iw8_ca_prefix"
  export WINESERVER="$iw8_ca_engine/bin/wineserver"
  export WINEDLLPATH="$iw8_ca_engine/lib/wine"
  export WINEARCH=win64
  export WINEESYNC=1
  export WINEMSYNC=1
  export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
  export GST_REGISTRY_1_0="$iw8_ca_cache/gstreamer-registry.bin"
  export WINEDEBUG="${WINEDEBUG:--all}"

  # Force Apple GPTK 4 DX12/DXGI/NVNGX and ARM64EC ucrtbase builtins so WZ 1.44 /
  # MW 1.64's game-root Win7 D3D12On7 d3d12.dll and x86_64 ucrtbase.dll are never
  # loaded; game-dir MSVC CRT overrides are appended after wineboot/regedit/sc so
  # system tools keep stock Wine builtins.
  export WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n;version=n,b;powrprof=n,b;discord_game_sdk=n,b;steam_api64=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi,ucrtbase=b"

  [ -f "$kit/tools/crossarch-prefix.sh" ] && . "$kit/tools/crossarch-prefix.sh"
  local prefix_fresh=0
  if [ ! -f "$iw8_ca_prefix/system.reg" ] || [ ! -d "$iw8_ca_prefix/drive_c/windows/system32" ]; then
    prefix_fresh=1
    printf '==> %s\n' "Preparing isolated Native ARM64 CrossArchitecture prefix for IW8-Mod (Warzone)"
    # Never pre-start wineserver -p* ahead of wineboot --init on an empty prefix:
    # doing so causes services.exe to fail with ERROR_DIRECTORY (267) and drop
    # PlugPlay/winebus/winehid. Run with WINEMSYNC=0 WINEESYNC=0 + wineserver -w.
    sil_iw8_stop_ca_wineserver "$WINESERVER"
    WINEMSYNC=0 WINEESYNC=0 WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$wine_bin" wineboot --init < /dev/null > "$home/logs/iw8mod-crossarch-wineboot.log" 2>&1 ||
      die "Failed to initialize IW8-Mod CrossArchitecture Wine prefix (see logs/iw8mod-crossarch-wineboot.log)."
    "$WINESERVER" -w < /dev/null >> "$home/logs/iw8mod-crossarch-wineboot.log" 2>&1 || true
  fi

  # Keep Documents prefix-local so macOS TCC never blocks MW19/IW8-Mod configs.
  local udir ubase docs_dir src_ini
  for udir in "$iw8_ca_prefix/drive_c/users"/*; do
    [ -d "$udir" ] || continue
    ubase="${udir##*/}"
    case "$ubase" in Public) continue ;; esac
    docs_dir="$udir/Documents"
    if [ -L "$docs_dir" ]; then
      rm -f "$docs_dir"
    fi
    mkdir -p "$docs_dir/iw8-mod" \
      "$docs_dir/Call of Duty Modern Warfare/players" \
      "$docs_dir/Call of Duty Modern Warfare ($iw8_profile_version)/players"
    # Only the older unversioned Caldera/1.67 builds share the legacy storage.
    [ "$iw8_profile_version" != 1.44.0 ] && [ "$iw8_profile_version" != 1.38.3 ] || continue
    if [ ! -f "$docs_dir/iw8-mod/storage.ini" ]; then
      for src_ini in \
        "$home/prefix-iw8/drive_c/users/$ubase/Documents/iw8-mod/storage.ini" \
        "$HOME/Documents/iw8-mod/storage.ini"
      do
        if [ -f "$src_ini" ]; then
          cp "$src_ini" "$docs_dir/iw8-mod/storage.ini" 2>/dev/null || true
          break
        fi
      done
    fi
  done

  # Symlink game folder to C:\iw8mod: zero duplication, zero modification of user
  # files, and short ASCII Win32 path (bypasses Ricochet/bootstrapper \Music\ path rules).
  sil_iw8_link_game "$iw8_ca_prefix" || die "Could not safely link the selected IW8-Mod folder."

  # Keep patched ARM64EC Wine modules, controller drivers, and GPTK 4 ARM64 Windows DLLs
  # synchronized atomically in system32 (symlink-safe).
  local sys32="$iw8_ca_prefix/drive_c/windows/system32"
  local syswow64="$iw8_ca_prefix/drive_c/windows/syswow64"
  [ ! -L "$iw8_ca_prefix/drive_c/windows" ] && [ ! -L "$sys32" ] && [ ! -L "$sys32/drivers" ] ||
    die "Unsafe IW8-Mod Wine prefix layout."
  mkdir -p "$sys32" "$sys32/drivers"
  local mod_name mod_src
  for mod_name in ci.dll bcrypt.dll winedevice-ec.exe winedevice.exe services.exe ntoskrnl.exe ntdll.dll kernelbase.dll kernel32.dll win32u.dll winemac.drv; do
    mod_src="$iw8_ca_engine/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    (sil_iw8_sync_module "$mod_src" "$sys32/$mod_name") ||
      die "Could not synchronize $mod_name in IW8-Mod's ARM64 prefix."
  done
  for mod_name in winebus.sys winehid.sys hidclass.sys hidparse.sys; do
    mod_src="$iw8_ca_engine/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    (sil_iw8_sync_module "$mod_src" "$sys32/drivers/$mod_name") ||
      die "Could not synchronize drivers/$mod_name in IW8-Mod's ARM64 prefix."
  done
  if [ -d "$syswow64" ] && [ ! -L "$syswow64" ] && [ -f "$iw8_ca_engine/lib/wine/i386-windows/bcrypt.dll" ]; then
    (sil_iw8_sync_module "$iw8_ca_engine/lib/wine/i386-windows/bcrypt.dll" "$syswow64/bcrypt.dll") ||
      die "Could not synchronize 32-bit bcrypt.dll in IW8-Mod's ARM64 prefix."
  fi
  local dll bn
  for dll in "$iw8_gptk4_dir/wine/aarch64-windows"/*.dll; do
    [ -f "$dll" ] || continue
    bn=$(basename "$dll")
    [ "$bn" = "nvngx-on-metalfx.dll" ] && continue
    (sil_iw8_sync_module "$dll" "$sys32/$bn") ||
      die "Could not synchronize $bn in IW8-Mod's ARM64 prefix."
  done
  if [ -f "$iw8_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" ]; then
    for bn in nvngx.dll _nvngx.dll; do
      (sil_iw8_sync_module "$iw8_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$sys32/$bn") ||
        die "Could not synchronize $bn in IW8-Mod's ARM64 prefix."
    done
  fi

  local reg_file="$iw8_ca_prefix/drive_c/iw8-crossarch-setup.reg"
  cat > "$reg_file" <<'REG'
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\Software\Microsoft\Wow64\amd64]
@="libcrossarchitecture.dll"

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
"ucrtbase"="builtin"

[HKEY_LOCAL_MACHINE\Software\Microsoft\Windows NT\CurrentVersion]
"CurrentBuild"="19045"
"CurrentBuildNumber"="19045"

[HKEY_LOCAL_MACHINE\Software\Microsoft\Windows\CurrentVersion\Policies\System]
"EnableLUA"=dword:00000000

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
  local ca_reg_sig ca_reg_stamp="$iw8_ca_prefix/.sil-iw8-ca-reg-sig" ca_reg_rc=1 ca_reg_try
  if [ "$prefix_fresh" = 0 ] && declare -F sil_ca_prefix_needs_service_repair >/dev/null 2>&1 &&
     sil_ca_prefix_needs_service_repair "$iw8_ca_prefix"; then
    printf '==> %s\n' "Repairing IW8-Mod Wine controller services (keeps saves and settings)"
    sil_ca_repair_prefix_services "$iw8_ca_prefix" "$wine_bin" "$WINESERVER" "$home/logs/iw8mod-crossarch-wineboot.log" "$ca_reg_stamp" ||
      die "Failed to repair IW8-Mod Wine controller services (see logs/iw8mod-crossarch-wineboot.log)."
  fi
  ca_reg_sig=$(sil_digest_files "$reg_file" "$iw8_ca_engine/lib/wine/aarch64-unix/ntdll.so") ||
    die "Could not verify CrossArchitecture Wine setup files."
  if [ "$(cat "$ca_reg_stamp" 2>/dev/null || true)" != "$ca_reg_sig" ]; then
    for ca_reg_try in 1 2 3; do
      ca_reg_rc=0
      sil_iw8_start_ca_wineserver "$home/logs/iw8mod-crossarch-wineboot.log"
      WINEDEBUG="-all,+err" "$wine_bin" regedit "C:\\${reg_file##*/}" </dev/null >>"$home/logs/iw8mod-crossarch-wineboot.log" 2>&1 || ca_reg_rc=$?
      [ "$ca_reg_rc" -eq 0 ] && break
      sil_iw8_stop_ca_wineserver "$WINESERVER"
      sleep 1
    done
    if [ "$ca_reg_rc" -ne 0 ]; then
      rm -f "$reg_file"
      die "CrossArchitecture Wine registry setup failed (exit $ca_reg_rc). See logs/iw8mod-crossarch-wineboot.log."
    fi
    printf '%s\n' "$ca_reg_sig" > "$ca_reg_stamp" || die "Could not save CrossArchitecture Wine setup status."
    # Restart wineserver so winebus.sys re-reads WineBus\Devices\054c/* on clean startup
    sil_iw8_stop_ca_wineserver "$WINESERVER"
  fi
  rm -f "$reg_file"

  local mem_gb gpu_cores pcores chip_gen gpu_tier workers vram_scale tex_res shadow_res render_res aa_mode cfg_w cfg_h target_res
  local iw8_drawables
  sil_iw8_tune_prefix "$iw8_ca_prefix" ".sil-iw8-ca-hw" 1

  sil_iw8_clear_lock "$iw8_dir"
  rm -f -- "$iw8_ca_prefix"/drive_c/users/*/Documents/"Call of Duty Modern Warfare"*/report/~crash 2>/dev/null || true

  if [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    sil_dx12_display_hold "$dm_bin" "$cfg_w" "$cfg_h" "$home/logs/displaymode.log" "IW8-Mod" $$ wh
  fi

  # Export SDL2 controller hints (background GCController delivery + Input Monitoring probe)
  # BEFORE wineserver/winebus.sys boots so PS4/PS5/Switch/Xbox controllers work over USB & Bluetooth.
  sil_iw8_controllers

  # Ensure any lingering un-shimmed wineserver from a previous run is replaced,
  # then start persistent ARM64 wineserver (-p60) with the msync vm_map shim.
  local iw8_log="$home/logs/iw8mod.log"
  log_cap "$iw8_log" 2>/dev/null || true
  sil_iw8_stop_ca_wineserver "$WINESERVER"
  sil_iw8_start_ca_wineserver "$iw8_log"
  local drv_path="$iw8_driver_path" win_drv="" drv_base_lc=""
  iw8_has_brynhildr=0
  if [ -n "$drv_path" ] && [ -f "$drv_path" ]; then
    drv_base_lc=$(printf '%s' "${drv_path##*/}" | tr '[:upper:]' '[:lower:]')
    if [ "$drv_base_lc" = "randgrid.sys" ]; then
      has_drv=1
      drv_name=$(sil_iw8_detect_driver_name "$iw8_dir" "${drv_path##*/}")
      win_drv="C:\\iw8mod\\${drv_path##*/}"
      local sc_state="" sc_try=0
      sc_state=$(sil_iw8_crossarch_sc "$wine_bin" "$iw8_log" query "$drv_name") || true
      if [ "$sc_state" = "MISSING" ] || [ "$sc_state" = "UNKNOWN" ]; then
        sil_iw8_crossarch_sc "$wine_bin" "$iw8_log" create "$drv_name" type= kernel start= demand binPath= "$win_drv" >/dev/null || true
        sc_state="STOPPED"
      else
        sil_iw8_crossarch_sc "$wine_bin" "$iw8_log" config "$drv_name" binPath= "$win_drv" >/dev/null || true
      fi
      if [ "$sc_state" != "RUNNING" ]; then
        if [ "$sc_state" != "START_PENDING" ]; then
          sil_iw8_crossarch_sc "$wine_bin" "$iw8_log" start "$drv_name" >/dev/null || true
        fi
        for sc_try in 1 2 3; do
          sleep 1
          sc_state=$(sil_iw8_crossarch_sc "$wine_bin" "$iw8_log" query "$drv_name") || true
          [ "$sc_state" = "RUNNING" ] && break
        done
        if [ "$sc_state" != "RUNNING" ]; then
          printf '%s WARNING: IW8-Mod CrossArch driver service %s did not reach RUNNING (state=%s)\n' \
            "$(date +%FT%T)" "$drv_name" "${sc_state:-UNKNOWN}" >> "$iw8_log"
        fi
      fi
    else
      # iw8-mod.exe registers and starts brynhildr.sys under SCM service
      # zprx-brynhildr itself; do not pre-register a conflicting atvi-brynhildr service.
      iw8_has_brynhildr=1
      drv_name="zprx-brynhildr"
    fi
  fi

  # Export Apple GPTK 4 (Metal + MetalFX Temporal) + isolated Metal shader cache
  # + Direct Scanout drawables + macOS Game Mode.
  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$iw8_ca_engine/lib/external/libd3dshared.dylib"
  export D3DM_SUPPORT_DXR="${D3DM_SUPPORT_DXR:-0}"
  export D3DM_ENABLE_METALFX="${IW8MOD_METALFX:-1}"
  if [ "$D3DM_ENABLE_METALFX" != "0" ] && ! sil_iw8_has_metalfx_dll "aarch64-windows" "$iw8_gptk4_dir" "$sys32"; then
    export D3DM_ENABLE_METALFX=0
    printf '==> %s\n' "Warning: Apple GPTK 4 is missing nvngx-on-metalfx.dll; disabling MetalFX (D3DM_ENABLE_METALFX=0) for this session."
    printf '%s WARNING: Apple GPTK 4 is missing nvngx-on-metalfx.dll (aarch64); degrading D3DM_ENABLE_METALFX=0.\n' \
      "$(date +%FT%T)" >> "$iw8_log" 2>/dev/null || true
  fi
  export D3DM_NVNGX_PATH="C:\\windows\\system32"
  local flush_frag_nan iw8_eff_stage_bc=0 iw8_eff_rm="" iw8_eff_vram_cap=""
  sil_iw8_crossarch_metal
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${IW8MOD_HUD:-0}}"
  sil_dx12_gamemode on "$gpctl"

  # Bind bundled game-dir x86_64 MSVC CRT DLLs individually while keeping
  # vcruntime140_1, msvcp140_atomic_wait, and ucrtbase as Wine builtins (ZeroProxy
  # version.dll imports msvcp140_atomic_wait & vcruntime140_1, absent from 1.64).
  local crt_ov="C:\\iw8mod\\vcruntime140,C:\\iw8mod\\msvcp140,C:\\iw8mod\\concrt140=n,b"
  export WINEDLLOVERRIDES="${WINEDLLOVERRIDES};${crt_ov}"

  sil_dx12_apply_maxfps "${IW8MOD_MAX_FPS:-${MAXFPS:-}}"

  local iw8_launcher_path="" iw8_launcher_name="iw8-mod.exe"
  iw8_launcher_path=$(sil_iw8_find_file_ci "$iw8_dir" "iw8-mod.exe" 2>/dev/null || true)
  [ -n "$iw8_launcher_path" ] && iw8_launcher_name="${iw8_launcher_path##*/}"

  local launch_args=()
  [ "${iw8_is_replay:-0}" = 1 ] && launch_args+=("-replay")
  if [ -n "${GAME_ARGS:-}" ]; then
    # shellcheck disable=SC2206
    launch_args+=($GAME_ARGS)
  fi

  local rc=0 ca_nop_dylib="$kit/payload/mw19/libmw19-crossarch-arm64.dylib"
  local reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
  local ds_dylib="$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib"
  local sc_dylib="$kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
  local m4_opt_dylib="$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
  local eff_sc_cap="${IW8MOD_MTL_CACHE_CAP_GB:-${SIL_MTL_CACHE_CAP_GB:-4}}"
  local eff_bink_fix="${IW8MOD_BINK_FIX:-${MW19_BINK_FIX:-1}}"
  local eff_mic="${IW8MOD_MIC_CAPTURE:-0}"
  local eff_ds=0 eff_sc=0 eff_m4opt=0
  local iw8_dyld="" ca_abi="" want_abi=""
  local iw8_game_exes="ModernWarfare.exe,game_dx12_ship_replay.exe"

  cd "$iw8_ca_prefix/drive_c/iw8mod" || die "Could not enter IW8-Mod game folder."

  local session_log="$iw8_ca_logs/$(date +%Y%m%dT%H%M%S)-crossarch-$$.log"
  local gptk4_ver mtl_ver=3 ctrl_summary
  gptk4_ver=$(sil_iw8_gptk4_version)
  [ "$D3DM_MTL4" = 1 ] && mtl_ver=4
  ctrl_summary=$(sil_ca_controller_log_summary "$iw8_ca_engine")

  if [ "${IW8MOD_CROSSARCH_NOP:-1}" != 0 ] && [ -f "$ca_nop_dylib" ]; then
    case "$iw8_profile_version" in
      1.44.0) want_abi=wz144 ;;
      1.38.3) want_abi=wz138 ;;
    esac
    if [ -n "$want_abi" ]; then
      . "$kit/tools/iw8-crossarch-abi.sh" || die "Missing ARM64EC compatibility check."
      ca_abi=$(sil_iw8_crossarch_abi "$want_abi" "$iw8_exe_name" "$iw8_ca_engine")
    fi
    iw8_dyld="$ca_nop_dylib"
  fi
  if [ "${IW8MOD_REFLEX_SLEEP:-1}" != 0 ] && [ "${SIL_REFLEX_SLEEP:-1}" != 0 ] && [ -f "$reflex_dylib" ]; then
    iw8_dyld="${iw8_dyld:+${iw8_dyld}:}$reflex_dylib"
  fi
  if [ "${IW8MOD_DIRECT_SCANOUT:-1}" != 0 ] && [ "${SIL_DIRECT_SCANOUT:-1}" != 0 ] && [ -f "$ds_dylib" ]; then
    eff_ds=1
    iw8_dyld="${iw8_dyld:+${iw8_dyld}:}$ds_dylib"
  fi
  if [ "$eff_sc_cap" != 0 ] && [ "${SIL_MTL_CACHE_CAP_GB:-4}" != 0 ] && [ -f "$sc_dylib" ]; then
    eff_sc=1
    iw8_dyld="${iw8_dyld:+${iw8_dyld}:}$sc_dylib"
  fi
  if [ -f "$m4_opt_dylib" ] && {
       { [ "${IW8MOD_METAL4_OPT:-1}" != 0 ] && [ "${SIL_METAL4_OPT:-1}" != 0 ] &&
         { [ "$iw8_eff_stage_bc" = 1 ] || [ -n "$iw8_eff_vram_cap" ] || [ -n "$iw8_eff_rm" ] ||
           [ -n "${SIL_SAMPLE_NAN_STAGE_MASK:-}${SIL_IR_UNALIGNED_TYPED:-}${SIL_IR_REDUCE_SINCOS:-}${SIL_IR_FLOAT_TO_UNORM:-}${SIL_IR_FLUSH_FRAG_NAN:-}${SIL_IR_COHERENT_MASK:-}${SIL_IR_COMPAT_CLEAR_MASK:-}" ]; }; } ||
       [ "${iw8_eff_cap_fix:-0}" = 1 ] || [ "${iw8_eff_eft_w3d:-0}" = 1 ];
     }; then
    eff_m4opt=1
    iw8_dyld="${iw8_dyld:+${iw8_dyld}:}$m4_opt_dylib"
    export SIL_METAL4_OPT_EXE="${SIL_METAL4_OPT_EXE:-$iw8_game_exes}"
  fi

  printf '%s\n' "--- $(date) IW8-Mod (Warzone) [Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 (${gptk4_ver}) + Metal ${mtl_ver}] dir=$iw8_dir exe=${iw8_exe_name} launcher=${iw8_launcher_name} build=${iw8_build_version:-unknown} manifest=${iw8_manifest_state:-missing} discord_dll=${iw8_discord_state:-absent} res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p workers=${workers} vram=${vram_scale} driver=${drv_name:-none} metalfx=${D3DM_ENABLE_METALFX} mtl4=${D3DM_MTL4} bounds=${D3DM_BOUNDS_CHECK} sbm=${SIL_BC_STAGE_MASK:-off} coh=${SIL_IR_COHERENT_MASK:-off} rgb32=${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-default} mlc=${D3DM_MIN_LOD_CLAMP:-def} ir=${SIL_IR_UNALIGNED_TYPED:-def},${SIL_IR_REDUCE_SINCOS:-def} sample_nan=${D3DM_SAMPLE_NAN_TO_ZERO} flush_inf=${D3DM_FLUSH_POS_INF_TO_NAN} fragnan=${flush_frag_nan} exe_ov=${D3DM_EXE_OVERRIDE} drawables=${WINE_METAL_MAX_DRAWABLES} ds=${eff_ds} sc=${eff_sc} m4opt=${eff_m4opt} rm=${iw8_eff_rm:-off} vram_cap=${iw8_eff_vram_cap:-off} mic=${eff_mic} binkfix=${eff_bink_fix} cap=${iw8_eff_cap_fix:-0} eft=${iw8_eff_eft_w3d:-0} ${ctrl_summary} cache=${DIRHELPER_USER_DIR_SUFFIX} args=${launch_args[*]:-}" >> "$iw8_log"
  printf 'session log: %s\n' "$session_log" >> "$iw8_log"
  case "${IW8MOD_ENGINE:-auto}" in
    auto|crossarch|arm64|'') ;;
    *) printf '%s NOTE: Ignoring deprecated IW8MOD_ENGINE=%s (IW8-Mod is CrossArchitecture-only on macOS 27+).\n' "$(date +%FT%T)" "$IW8MOD_ENGINE" >> "$iw8_log" ;;
  esac
  if [ "${IW8MOD_GPTK4:-1}" = 0 ] || [ "${IW8MOD_FEX:-0}" = 1 ]; then
    printf '%s NOTE: Ignoring deprecated IW8MOD_GPTK4/IW8MOD_FEX override (IW8-Mod is CrossArchitecture-only on macOS 27+).\n' "$(date +%FT%T)" >> "$iw8_log"
  fi
  if [ -n "$want_abi" ]; then
    printf 'ARM64EC profile=%s want=%s bounds=%s sample_nan=%s flush_inf=%s\n' "${ca_abi:-standard}" "$want_abi" "$D3DM_BOUNDS_CHECK" "$D3DM_SAMPLE_NAN_TO_ZERO" "$D3DM_FLUSH_POS_INF_TO_NAN" >> "$iw8_log"
    sil_iw8_warn_gptk4_compat "$gptk4_ver" "$iw8_log" 1 "$ca_abi"
  else
    sil_iw8_warn_gptk4_compat "$gptk4_ver" "$iw8_log" 0 ""
  fi
  if [ "${iw8_discord_state:-}" = themida ]; then
    printf '==> %s\n' "Warning: discord_game_sdk.dll appears Themida-packed and may stall startup on macOS."
    printf 'WARNING: discord_game_sdk.dll appears Themida-packed and may stall startup.\n' >> "$iw8_log"
  fi

  if [ "$iw8_profile_version" = 1.44.0 ]; then
    printf '==> %s\n' "Opening Verdansk (CrossArch · Metal ${mtl_ver})…"
  elif [ "$iw8_profile_version" = 1.38.3 ]; then
    printf '==> %s\n' "Opening MW2019 1.38 (CrossArch · Metal ${mtl_ver})…"
  else
    printf '==> %s\n' "Starting Modern Warfare (2019) (IW8-Mod · Native ARM64 CrossArchitecture + Apple GPTK 4 Metal ${mtl_ver})…"
  fi
  sil_iw8_watch_settings iw8mod "$wine_bin" "$iw8_log" "$iw8_profile_version"

  local iw8_attempt=1 game_debug="$WINEDEBUG" iw8_launch_epoch=0
  iw8_wine_pid=""
  if [ "$game_debug" = "-all" ]; then
    game_debug="-all,err+virtual,err+seh"
  fi
  : > "$session_log"
  while :; do
    rc=0
    iw8_launch_epoch=$(date +%s)
    if [ -n "$iw8_dyld" ]; then
      WINEDEBUG="$game_debug" SIL_REFLEX_APP=iw8mod SIL_IW8_CA_ABI="$ca_abi" \
        SIL_METAL4_OPT_EXE="${SIL_METAL4_OPT_EXE:-$iw8_game_exes}" \
        SIL_DIRECT_SCANOUT_EXE="${SIL_DIRECT_SCANOUT_EXE:-$iw8_game_exes}" \
        SIL_REFLEX_EXE="${SIL_REFLEX_EXE:-$iw8_game_exes}" \
        SIL_MTL_CACHE_EXE="${SIL_MTL_CACHE_EXE:-$iw8_game_exes}" \
        SIL_REFLEX_BOOST_ON_LL="${IW8MOD_REFLEX_BOOST_ON_LL:-${SIL_REFLEX_BOOST_ON_LL:-1}}" \
        SIL_MTL_CACHE_CAP_GB="$eff_sc_cap" DYLD_INSERT_LIBRARIES="$iw8_dyld" \
        IW8MOD_MIC_CAPTURE="$eff_mic" \
        MW19_SKIP_TESS="${IW8MOD_SKIP_TESS:-${MW19_SKIP_TESS:-1}}" \
        MW19_BINK_FIX="$eff_bink_fix" \
        MW19_BINK_SYNC_ONLY="${IW8MOD_BINK_SYNC_ONLY:-${MW19_BINK_SYNC_ONLY:-0}}" \
        "$wine_bin" "C:\\iw8mod\\${iw8_launcher_name}" ${launch_args[@]+"${launch_args[@]}"} </dev/null >> "$session_log" 2>&1 &
    else
      WINEDEBUG="$game_debug" "$wine_bin" "C:\\iw8mod\\${iw8_launcher_name}" ${launch_args[@]+"${launch_args[@]}"} </dev/null >> "$session_log" 2>&1 &
    fi
    iw8_wine_pid=$!
    sil_iw8_wait_for_game "$iw8_wine_pid" "$iw8_ca_prefix" || rc=$?
    iw8_wine_pid=""
    if [ "$iw8_attempt" = 1 ] && {
         { [ "$rc" = 134 ] && sil_iw8_pre_metal_ca_abort "$session_log"; } ||
         { [ "$rc" = 5 ] && ! grep -qE '\[D3DMetal:|\[sil-mtl-cache\]' "$session_log" 2>/dev/null && grep -q 'Unhandled page fault' "$session_log" 2>/dev/null; };
       }; then
      printf '==> %s\n' "IW8-Mod hit a pre-Metal CrossArchitecture startup fault (exit $rc). Retrying once…"
      printf 'pre-Metal CrossArchitecture startup fault (exit %s); retrying once\n' "$rc" >> "$iw8_log"
      printf '\n--- retry attempt 2 ---\n' >> "$session_log"
      iw8_attempt=2
      sleep 1
      sil_iw8_clear_lock "$iw8_dir"
      sil_iw8_stop_ca_wineserver "$WINESERVER"
      sil_iw8_start_ca_wineserver "$iw8_log"
      if [ "${has_drv:-0}" = 1 ] && [ -n "${drv_name:-}" ] && [ -n "${win_drv:-}" ]; then
        local r_sc_state="" r_sc_try=0
        WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
          sil_iw8_crossarch_sc "$wine_bin" "$iw8_log" start "$drv_name" >/dev/null || true
        for r_sc_try in 1 2 3; do
          sleep 1
          r_sc_state=$(WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
            sil_iw8_crossarch_sc "$wine_bin" "$iw8_log" query "$drv_name") || true
          [ "$r_sc_state" = "RUNNING" ] && break
        done
      fi
      sil_iw8_watch_settings iw8mod "$wine_bin" "$iw8_log" "$iw8_profile_version"
      continue
    fi
    break
  done

  printf 'exit rc=%s at %s\n' "$rc" "$(date)" >> "$iw8_log"
  local iw8_launcher_err=""
  if [ "$rc" -ne 130 ] && [ "$rc" -ne 137 ] && [ "$rc" -ne 143 ]; then
    iw8_launcher_err=$(sil_iw8_extract_launcher_error "$session_log" "$iw8_ca_prefix" "$iw8_launch_epoch" 2>/dev/null || true)
    if [ "$rc" -eq 0 ] && [ -n "$iw8_launcher_err" ]; then
      rc=1
    fi
  fi
  cleanup_iw8_crossarch
  trap - EXIT INT TERM

  if [ "$rc" -ne 0 ] && [ "$rc" -ne 130 ] && [ "$rc" -ne 137 ] && [ "$rc" -ne 143 ]; then
    if [ -n "$iw8_launcher_err" ]; then
      die "iw8-mod.exe reported an error (code $rc): $iw8_launcher_err. See logs/iw8-gptk4/$(basename "$session_log")."
    fi
    die "IW8-Mod exited unexpectedly (code $rc). See logs/iw8-gptk4/$(basename "$session_log")."
  fi
  return 0
}
