"""Keep a mod-local IW4X compatibility IWD in sync with the server download."""
import hashlib
import io
import os
from pathlib import Path
import re
import select
import signal
import stat
import sys
import tempfile
import time
import zipfile
import zlib
from contextlib import ExitStack


MOD = Path("mods/mw2r_iw4x_zombies")
SOURCE = MOD / "mw2r_iw4x_zombies_files.iwd"
PATCH = MOD / "zzz_iw4x_zombies_compat.iwd"
MARK = b"Siliconium IW4X Zombies compatibility v1"
# The first manually installed copy predated the ZIP comment.
LEGACY = "abcce56d9c87b1a4134d7606242b2e0b423003f5c3bba3c8d5fb72f36d68e038"
FIELDS = {
    "zombie_normal_zm": {b"reticleMinOfs"},
    "zombie_hellhound_zm": {b"reticleMinOfs"},
    "deathmachine_powerup_zm": {b"reticleCenterSize", b"reticleSideSize"},
    "cluster_grenade_zm": {b"explosionOuterDamage"},
}


def compatibility_iwd(source):
    """Rebuild from this revision's data. Never extract arbitrary ZIP entries."""
    output = io.BytesIO()
    with zipfile.ZipFile(source) as src, zipfile.ZipFile(output, "w") as out:
        out.comment = MARK
        for name, fields in FIELDS.items():
            path = "weapons/mp/" + name
            try:
                info = src.getinfo(path)
            except KeyError:
                continue
            if info.file_size > 128 * 1024:
                raise ValueError("oversized mod definition")
            data = src.read(info)
            parts = data.split(b"\\")
            if parts[0] != b"WEAPONFILE":
                continue
            # IW4X r5550 rejects fractional tokens in integer fields. Keep
            # every other byte, including legitimate decimals in other fields.
            for i in range(1, len(parts) - 1, 2):
                if parts[i] in fields and re.fullmatch(rb"-?[0-9]+\.[0-9]+", parts[i + 1]):
                    parts[i + 1] = parts[i + 1].split(b".")[0]
            fixed = b"\\".join(parts)
            if fixed != data:
                out.writestr(zipfile.ZipInfo(path), fixed, zipfile.ZIP_DEFLATED)
        if not out.namelist():
            return None
    return output.getvalue()


def signature(path):
    try:
        s = path.lstat()
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(s.st_mode):
        raise ValueError(f"expected a regular file at {path}")
    return s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns


def snapshot():
    if MOD.parent.is_symlink() or MOD.is_symlink():
        raise ValueError("skipping linked mod folder")
    return signature(SOURCE), signature(PATCH)


def sync(state):
    source, patch = state
    current = None
    if patch:
        if patch[1] > 1024 * 1024:
            raise ValueError("unrecognized compatibility IWD")
        current = PATCH.read_bytes()
        if hashlib.sha256(current).hexdigest() != LEGACY:
            with zipfile.ZipFile(io.BytesIO(current)) as archive:
                if archive.comment != MARK:
                    raise ValueError("leaving a third-party compatibility IWD untouched")
    desired = compatibility_iwd(SOURCE) if source else None
    if desired == current or state != snapshot():
        return
    if desired is None:
        PATCH.unlink()
        print("IW4X Zombies: removed obsolete compatibility IWD", flush=True)
        return
    # IW4X can enumerate *.iwd as soon as the download finishes.
    tmp = tempfile.NamedTemporaryFile(dir=MOD, suffix=".tmp", delete=False)
    try:
        with tmp:
            tmp.write(desired)
        if state == snapshot():
            os.replace(tmp.name, PATCH)
            print("IW4X Zombies: updated compatibility IWD", flush=True)
    finally:
        Path(tmp.name).unlink(missing_ok=True)


def wait_for_change(state):
    # Watch the nearest existing directory even before the first download.
    # Directory events cover atomic replacements, file events cover writes
    # to an existing IWD. Recheck after subscribing to close the setup race.
    if not hasattr(select, "kqueue"):
        time.sleep(0.1)
        return
    with ExitStack() as stack:
        queue = select.kqueue()
        stack.callback(queue.close)
        folder = next(p for p in (MOD, MOD.parent, Path(".")) if p.is_dir())
        events = []
        for path in (folder, SOURCE, PATCH):
            if path != folder and not path.is_file():
                continue
            fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            stack.callback(os.close, fd)
            events.append(select.kevent(fd, filter=select.KQ_FILTER_VNODE,
                                        flags=select.KQ_EV_ADD | select.KQ_EV_CLEAR,
                                        fflags=select.KQ_NOTE_WRITE | select.KQ_NOTE_DELETE |
                                        select.KQ_NOTE_RENAME | select.KQ_NOTE_ATTRIB))
        queue.control(events, 0, 0)
        if state == snapshot():
            queue.control(None, 1, 2)


def run(parent=None):
    last = None
    warning = None
    while parent is None or os.getppid() == parent:
        try:
            state = snapshot()
            if state != last:
                try:
                    sync(state)
                    warning = None
                except (zipfile.BadZipFile, EOFError, zlib.error) as exc:
                    # The central directory arrives last. While streaming,
                    # coalesce writes and wait for more data between attempts.
                    if str(exc) != warning:
                        print(f"IW4X Zombies: waiting for a complete IWD ({exc})",
                              file=sys.stderr, flush=True)
                        warning = str(exc)
                    time.sleep(0.01)
                last = state
            if parent is not None:
                wait_for_change(state)
        except (OSError, ValueError, RuntimeError) as exc:
            if str(exc) != warning:
                print(f"IW4X Zombies: {exc}", file=sys.stderr, flush=True)
                warning = str(exc)
            if parent is not None:
                time.sleep(1)
        if parent is None:
            break


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    run(int(sys.argv[1]) if len(sys.argv) > 1 else None)
