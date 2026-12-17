# Seed an empty MW2019 CrossArchitecture profile from the isolated Rosetta
# prefix. Call after creating prefix-local players directories, before tuning.
# Pass the current signature when tuning. Standalone copies inherit Rosetta's
# stamp if available. Prints the stamp name to use on every launch.
sil_mw19_import_players() {  # <native prefix> <CrossArchitecture prefix> [current hardware signature]
  /usr/bin/python3 -I - "$1" "$2" "${3:-}" <<'PY'
import errno
import os
import shutil
import stat
import sys
from contextlib import ExitStack

native, crossarch, signature = sys.argv[1:]
standard = ".sil-mw19-ca-hw-sig"
imported = ".sil-mw19-ca-imported-hw-sig"
pending = ".sil-mw19-importing"

def directory(name, parent=None):
    try:
        fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
    except OSError as exc:
        if exc.errno in (errno.ENOENT, errno.ELOOP, errno.ENOTDIR):
            return None
        raise
    handles.callback(os.close, fd)
    return fd

def profile(prefix):
    # macOS provides these fixed aliases. Reject links in all other components.
    if sys.platform == "darwin" and prefix.startswith(("/tmp/", "/var/")):
        prefix = "/private" + prefix
    if not os.path.isabs(prefix) or ".." in prefix.split("/"):
        return None
    folder = directory("/")
    for name in prefix.split("/") + ["drive_c", "users"]:
        if name and name != ".":
            folder = directory(name, folder)
            if folder is None:
                return None
    users = [name for name in os.listdir(folder)
             if not name.startswith(".") and
             name.casefold() not in ("public", "default", "all users", "default user") and
             stat.S_ISDIR(os.stat(name, dir_fd=folder, follow_symlinks=False).st_mode)]
    if len(users) != 1:
        return None
    for name in (users[0], "Documents", "Call of Duty Modern Warfare", "players"):
        folder = directory(name, folder)
        if folder is None:
            return None
    return users[0], folder

def regular(folder, name):
    info = os.stat(name, dir_fd=folder, follow_symlinks=False)
    return stat.S_ISREG(info.st_mode) and info.st_nlink == 1

def seed(src, dst, files, current):
    # Stage complete files before publishing any. linkat never replaces an
    # existing entry. Leave the pending directory on interruption so a later
    # launch cannot silently use an incomplete or mixed save.
    os.mkdir(pending, 0o700, dir_fd=dst)
    stage = directory(pending, dst)
    if stage is None:
        raise SystemExit("MW2019 profile staging directory unavailable.")
    for name in files + [imported]:
        fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=stage)
        with os.fdopen(fd, "wb") as out:
            if name == imported:
                out.write(current)
            else:
                fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=src)
                with os.fdopen(fd, "rb") as source:
                    info = os.fstat(fd)
                    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                        raise SystemExit("MW2019 source profile changed during import.")
                    shutil.copyfileobj(source, out)
    for name in files + [imported]:
        os.link(name, name, src_dir_fd=stage, dst_dir_fd=dst, follow_symlinks=False)
        os.unlink(name, dir_fd=stage)
    os.rmdir(pending, dir_fd=dst)

def migrate():
    target = profile(crossarch)
    if target is None:
        return standard
    user, dst = target
    existing = set(os.listdir(dst))
    if pending in existing:
        raise SystemExit("MW2019 profile import in progress or incomplete.")
    if imported in existing and regular(dst, imported):
        return imported
    # Any save, settings file or unrecognized entry means this user has
    # already started playing here. Never combine two profiles.
    allowed = {"adv_options.ini", ".DS_Store", standard, standard + ".profiles"}
    if existing - allowed or not all(regular(dst, name) for name in existing):
        return standard
    origin = profile(native)
    if origin is None or origin[0].casefold() not in ("crossover", user.casefold()):
        return standard
    src = origin[1]
    # MW2019's controls, graphics, saves and progress are regular files in
    # players. Leave per-engine stamps, backup directories and links behind.
    names = os.listdir(src)
    taken = {name.casefold() for name in existing}
    files = [name for name in names
             if not name.startswith(".") and name.casefold() not in taken and regular(src, name)]
    if "config.cfg" not in files:
        return standard
    # A separate signature keeps pre-existing CrossArchitecture stamps intact
    # and lets tuning fill missing keys without resetting imported settings.
    current = (signature + "\n").encode()
    previous = ".sil-mw19-hw-sig"
    if not signature and previous in names and regular(src, previous):
        fd = os.open(previous, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=src)
        with os.fdopen(fd, "rb") as stamp:
            current = stamp.readline(1024)
    seed(src, dst, files, current)
    return imported

with ExitStack() as handles:
    print(migrate())
PY
}
