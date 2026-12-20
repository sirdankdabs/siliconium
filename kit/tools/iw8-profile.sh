# Shared by the MW2019 and IW8-Mod launchers. The game directory is owned
# by the player. Only the four-byte crash marker may be removed.
sil_iw8_clear_lock() {   # <game directory>
  [ -n "${1:-}" ] || return 0
  local marker="$1/__ModernWarfare"
  [ ! -L "$marker" ] && [ -f "$marker" ] &&
    [ "$(/usr/bin/stat -f '%z' "$marker" 2>/dev/null)" = 4 ] || return 0
  rm -f -- "$marker" 2>/dev/null || true
}

# Keep the managed profile when IW8 offers to replace it after a hardware
# change. The helper shares this launch's private Wine server and never sends
# keyboard or mouse input. Verdansk can take several minutes. Prefix shutdown
# releases it on an early exit. Leave unmanaged profiles to the player.
sil_iw8_watch_settings() {
  local game=$1 loader=$2 log=$3 helper="$kit/payload/mw19/mw19-settings-guard.exe"
  case "$game" in
    mw19) [ "${MW19_PERF_TUNE:-1}" != 0 ] || return 0 ;;
    iw8mod)
      [ "${IW8MOD_PERF_TUNE:-1}" != 0 ] || return 0
      case "${4:-}" in
        1.44.0|1.38.3) game=iw8mod144 ;;
      esac ;;
    *) return 1 ;;
  esac
  if [ ! -s "$helper" ] || [ ! -x "$loader" ] || [ -z "${WINEPREFIX:-}" ]; then
    printf '%s\n' '==> Choose No if Modern Warfare asks to set optimal settings.'
    return 0
  fi
  WINEDEBUG=-all MTL_HUD_ENABLED=0 MTL_HUD_LOG_ENABLED=0 \
    "$loader" "$helper" "$game" </dev/null >>"$log" 2>&1 &
}

# Arguments: prefix, hardware stamp name and signature, tune, borderless,
# memory (GiB), video memory scale, workers, size, render %, texture, shadow, AA,
# optional IW8-Mod profile version and planned display refresh rate.
sil_iw8_tune_profiles() {
  /usr/bin/python3 -I - "$@" <<'PY'
import hashlib
import os
import stat
import sys
from fnmatch import fnmatchcase

(prefix, stamp, signature, tune, borderless, memory, scale, workers,
 size, render, texture, shadow, aa, *version) = sys.argv[1:]
ver = version[0] if version else ""
verdansk = ver == "1.44.0"
v138 = ver == "1.38.3"
pre_caldera = verdansk or v138
pro_preset = verdansk and signature.endswith(":verdansk-pro1")
tune = tune != "0"
low_memory = tune and int(memory) <= 20
index = stamp + ".profiles"
# Keep the v5 values shared by MW2019 and the versioned IW8-Mod profiles.
defaults = {
    "895653276": size, "-1202901244": render, "1950622058": render,
    "-2010075995": "TEXTURE_FILTER_ANISO16X", "1659218611": texture,
    "-1457215672": shadow, "834974127": aa, "-2074405569": aa,
}
guards = {
    "-653426476": "0_Off", "1389640589": "Off",
    "1607162157": "Off", "-1534246785": "Off",
}
# Toggling each option separately in 1.44 identified 1847523626 as Reflex.
# Leave that preference alone on 1.44 and unverified 1.38.3 builds. Cache Sun
# Shadows uses a numeric flag on 1.44.
caches = {"927356470": "Enabled"}
if verdansk:
    caches["-1956509584"] = "1"
elif not v138:
    caches["1847523626"] = "Enabled"
fullscreen = "-1492172900"
if borderless != "0":
    defaults[fullscreen] = "Fullscreen borderless window"
if pro_preset and len(version) > 1 and version[1].isdigit():
    defaults["1650431234"] = version[1] + ".000"

# Work relative to the open players directory. Never descend into a Wine
# Documents symlink or follow a linked config, INI, or stamp. Replace changed
# files atomically so interrupted launches cannot truncate a player's profile.
def regular_or_missing(name):
    try:
        return stat.S_ISREG(os.stat(name, dir_fd=folder, follow_symlinks=False).st_mode)
    except FileNotFoundError:
        return True

def read(name):
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=folder)
    except FileNotFoundError:
        return ""
    with os.fdopen(fd, encoding="utf-8", errors="surrogateescape", newline="") as f:
        return f.read()

def save(name, old, new):
    if old == new:
        return
    tmp = ".sil-iw8-%d.tmp" % os.getpid()
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=folder)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(new.encode("utf-8", "surrogateescape") if isinstance(new, str) else new)
        os.replace(tmp, name, src_dir_fd=folder, dst_dir_fd=folder)
    except Exception:
        os.unlink(tmp, dir_fd=folder)
        raise

def update(name, old, lines):
    newline = "\r\n" if "\r\n" in old else "\n"
    if lines == old.splitlines():
        return old
    new = newline.join(lines) + newline
    save(name, old, new)
    return new

def pending_key(name, text):
    digest = hashlib.sha256(text.encode("utf-8", "surrogateescape")).hexdigest()
    return f"pending {digest} {name}"

def known_settings(name):
    # Only the 1.64 / 1.67 SEMV 40 layout observed on disk. Match record
    # tags and types on both sides of AB04, leaving their option values free.
    if not regular_or_missing(name):
        return None
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=folder)
    except FileNotFoundError:
        return None
    with os.fdopen(fd, "rb") as f:
        data = f.read(3202)
    if (len(data) == 3201 and data[:12] == bytes.fromhex("53454d56 28000000 0b000000")
            and data[2853:2867:6] == b"\xa9\xaa\xab" and data[2854:2867:6] == b"\x04" * 3
            and data[2871:2873] == b"\xac\x05" and data[2877:2879] == b"\xad\x05"
            and data[3195:3197] == b"\xfd\x04"):
        return data
    return None

def disable_streaming(name):
    # High and Standard both set bit 0x40. High also sets bit 0x02 in
    # the last byte. Preserve unrelated bits, including those in 1.64.
    old = known_settings(name)
    if old is None or not old[2868] & 0x40:
        return
    backup = ".sil-" + name + ".before-streaming"
    try:
        fd = os.open(backup, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                     0o600, dir_fd=folder)
    except FileExistsError:
        if known_settings(backup) is None:
            return
    else:
        with os.fdopen(fd, "wb") as f:
            f.write(old)
            f.flush()
            os.fsync(f.fileno())
    new = bytearray(old)
    new[2868] &= ~0x40
    new[2870] &= ~0x02
    save(name, old, new)

def apply(files):
    if low_memory and not pre_caldera:
        for name in files:
            if fnmatchcase(name, "settings.*.iw8"):
                disable_streaming(name)

    # Migrate an existing v5 stamp without resetting customized profiles.
    # A new UUID may be created later, after the generic config is tuned.
    safe_stamp = regular_or_missing(stamp) and regular_or_missing(index)
    previous = read(stamp) if safe_stamp else ""
    tracked = read(index) if safe_stamp else ""
    # Move a managed M1 Pro profile to the new defaults once. An existing
    # monitor, renderer or custom graphics choice must survive that migration.
    upgrade = (tune and safe_stamp and pro_preset and
               previous.strip() + ":verdansk-pro1" == signature)
    reset = tune and safe_stamp and not upgrade and previous.strip() != signature
    known = set(tracked.splitlines())
    user_graphics = set()
    if regular_or_missing(".sil-iw8-user-graphics"):
        user_graphics = set(read(".sil-iw8-user-graphics").splitlines())
    profiles = {f for f in files if fnmatchcase(f, "config-*.cfg")}
    if tune or "config.cfg" in files:
        profiles.add("config.cfg")
    profiles = {f for f in profiles if regular_or_missing(f)}

    ini = "adv_options.ini"
    if tune and regular_or_missing(ini):
        old = read(ini)
        lines = old.splitlines() or ["// generated by Infinity Ward"]
        options = {"version": "1", "VideoMemoryScale": scale,
                   "RendererWorkerCount": workers, "ConfigCloudStorageEnabled": "0"}
        seen = set()
        for i, line in enumerate(lines):
            key = line.partition("=")[0].strip()
            if key in options:
                seen.add(key)
                if (reset and key != "version") or (low_memory and key == "VideoMemoryScale"):
                    lines[i] = f"{key} = {options[key]}"
        lines.extend(f"{k} = {v}" for k, v in options.items() if k not in seen)
        update(ini, old, lines)

    indexed = set()
    for name in sorted(profiles):
        old = read(name)
        old_digest = hashlib.sha256(old.encode("utf-8", "surrogateescape")).hexdigest() if old else ""
        user_edited = bool(old_digest) and f"{old_digest} {name}" in user_graphics
        fresh = (not user_edited) and (reset or (tune and bool(known) and name not in known))
        lines = old.splitlines() or (["// generated by Infinity Ward, do not modify"] if tune else [])
        values = {**defaults, **caches, **guards} if tune else guards
        seen = set()
        for i, line in enumerate(lines):
            parts = line.split(None, 2)
            if len(parts) != 3 or parts[0] != "setcl":
                continue
            key, value = parts[1:]
            seen.add(key)
            force_fullscreen = (borderless != "0" and key == fullscreen and
                                value in ('"Fullscreen"', '"Fullscreen Borderless"'))
            if force_fullscreen:
                lines[i] = f'setcl {key} "{defaults[key]}"'
            elif upgrade and not fresh and key in defaults and (
                    (key == "1659218611" and value == '"1"') or
                    (key == "1650431234" and value == '"50.000"')):
                lines[i] = f'setcl {key} "{defaults[key]}"'
            elif key in values and (fresh or key in guards or (low_memory and key in caches)):
                lines[i] = f'setcl {key} "{values[key]}"'
        if tune:
            lines.extend(f'setcl {k} "{v}"' for k, v in values.items() if k not in seen)
        new = update(name, old, lines)
        # Pre-Caldera builds (1.44 and 1.38) replace our initial config on first
        # startup. Track the exact placeholder separately until the game writes
        # its own file, even if a different profile in this folder already has a
        # v5 stamp. Explicit Graphics Editor saves are already real user configs.
        if pre_caldera and tune and not user_edited and (not old.strip() or pending_key(name, old) in known):
            indexed.add(pending_key(name, new))
        else:
            indexed.add(name)

    if tune and safe_stamp and profiles:
        save(index, tracked, "\n".join(sorted(indexed)) + "\n")
        if indexed & profiles:
            save(stamp, previous, signature + "\n")

# Prune unrelated directories before walking, especially drive_c/iw8mod and
# drive_c/mw2019, which are links to the player's game files. Only IW8-Mod
# passes a version and uses versioned Documents folders.
game = "Call of Duty Modern Warfare" + ("*" if version else "")
levels = ("drive_c", "users", "*", "Documents", game, "players")
for path, dirs, files, folder in os.fwalk(prefix, follow_symlinks=False):
    relative = os.path.relpath(path, prefix)
    depth = 0 if relative == "." else len(relative.split(os.sep))
    if depth < len(levels):
        dirs[:] = [d for d in dirs if fnmatchcase(d, levels[depth])]
        if not version and depth == 2:
            dirs[:] = [d for d in dirs if not d.startswith(".") and
                       d.casefold() not in ("public", "default", "all users", "default user")]
    else:
        dirs.clear()
        apply(files)
PY
}
