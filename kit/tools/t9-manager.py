"""Install the official per-user T9 package without redistributing its files."""
import fcntl
import hashlib
import json
import io
import zipfile
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile

REPO = "FanaticSoftware/T9ModManager"
ASSET = "t9_mod_manager_installer.exe"
BASE = ("v1.0.4", "ed7e08146acea83d77674178111823c6ae0c3271a2db9428d86a21c69423dafe")
REQUIRED = ("T9ModManager.exe", "THIRD-PARTY-NOTICES.txt", "platforms/qwindows.dll", "Qt6Core.dll")
ERRORS = (OSError, ValueError, subprocess.SubprocessError, KeyError, TypeError, IndexError, zipfile.BadZipFile)


def download(url, seconds):
    return subprocess.check_output(["/usr/bin/curl", "--proto", "=https", "-fsSL",
                                    "--connect-timeout", "5", "--max-time", str(seconds),
                                    "--max-filesize", "134217728", url])


def release(info):
    tag = info["tag_name"]
    if info["draft"] or info["prerelease"] or not re.fullmatch(r"v?\d+\.\d+\.\d+", tag):
        raise ValueError("Unexpected release")
    asset = [a for a in info["assets"] if a["name"] == ASSET][0]
    digest = asset["digest"]
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
        raise ValueError("Missing GitHub SHA-256")
    return tag, digest[7:]


def verified_package(path, url, digest, label):
    """Retain only a verified, complete download for later offline repair."""
    if path.is_symlink():
        raise ValueError("Unexpected package link")
    if path.is_file():
        cached = path.read_bytes()
        if hashlib.sha256(cached).hexdigest() == digest:
            return cached
    data = download(url, 120)
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError(label + " checksum mismatch")
    with tempfile.TemporaryDirectory(dir=path.parent, prefix=".download-") as tmp:
        staged = Path(tmp) / path.name
        staged.write_bytes(data)
        staged.replace(path)
    return data


def unpack(data, dest):
    # Locate a complete standard Microsoft Cabinet. A setup stub can also
    # contain the magic string, so validate the size and table of contents.
    for match in re.finditer(b"MSCF\0\0\0\0", data):
        start = match.start()
        if start + 36 > len(data):
            continue
        length = struct.unpack_from("<I", data, start + 8)[0]
        if not 36 <= length <= len(data) - start:
            continue
        cab = data[start:start + length]
        listing = subprocess.run(["/usr/bin/bsdtar", "-tf", "-"], input=cab, capture_output=True)
        names = listing.stdout.decode().splitlines()
        if listing.returncode or not set(REQUIRED).issubset(names):
            continue
        if not all(re.fullmatch(r"[a-zA-Z0-9_. +/-]+", n) and not n.startswith("/")
                   and ".." not in n.split("/") for n in names):
            raise ValueError("Invalid package path")
        subprocess.run(["/usr/bin/bsdtar", "-xf", "-", "-C", str(dest)], input=cab, check=True)
        if any(p.is_symlink() for p in dest.rglob("*")) or not ready(dest):
            raise ValueError("Incomplete package")
        return
    raise ValueError("Unsupported T9 installer format")


def present(folder, names):
    for name in names:
        p = folder / name
        if p.is_symlink() or not p.is_file() or p.stat().st_size == 0:
            return False
    return True


def ready(folder):
    return not folder.is_symlink() and not (folder / "platforms").is_symlink() and present(folder, REQUIRED)


def add_icu(cache, stage):
    # Wine 11 lacks Windows ICU. Forward the Qt conversion API to ICU4C.
    if (stage / "icuuc.dll").is_file():
        raise ValueError("Review changed ICU package layout")
    package = cache / "icu78.zip"
    expected = "7cdb80d49dddc74371788dcbd55907ae4ac2353db38bca74f10c0560f1bb8538"
    data = verified_package(package, "https://github.com/unicode-org/icu/releases/download/release-78.1/icu4c-78.1-Win64-MSVC2022.zip", expected, "ICU")
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        for name in ("icudt78.dll", "icuuc78.dll"):
            (stage / name).write_bytes(archive.read("bin64/" + name))
        (stage / "ICU-LICENSE.txt").write_bytes(archive.read("LICENSE"))
    shutil.copy2(Path(__file__).resolve().parents[1] / "payload/t9/icuuc.dll", stage)


def installed(folder):
    return ready(folder) and present(folder, ("icuuc.dll", "icuuc78.dll", "icudt78.dll"))


def install(home, cache, version, digest):
    live = home / "t9mod"
    marker = live / ".sil-release"
    if installed(live) and marker.is_file() and marker.read_text().strip() == version + " " + digest:
        return
    package = cache / (digest + ".exe")
    data = verified_package(package, f"https://github.com/{REPO}/releases/download/{version}/{ASSET}", digest, "T9")
    print("==> Installing T9 Mod Manager " + version, flush=True)
    with tempfile.TemporaryDirectory(dir=home, prefix=".t9-stage-") as tmp:
        stage = Path(tmp) / "app"
        stage.mkdir()
        unpack(data, stage)
        add_icu(cache, stage)
        if not installed(stage):
            raise ValueError("Incomplete T9 package")
        # Preserve settings, mods and projects next to the manager.
        if live.exists():
            for src in live.rglob("*"):
                target = stage / src.relative_to(live)
                if src.is_symlink():
                    raise ValueError("Unexpected link in T9 folder")
                user_data = src.relative_to(live).parts[0].casefold() in {"t9modmanager.settings", "mods", "projects"}
                if src.is_file() and (not target.exists() or user_data) and src != marker:
                    target.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(src, target)
        (stage / marker.name).write_text(version + " " + digest + "\n")
        backup = home / ".t9-previous"
        if live.exists():
            live.rename(backup)
        try:
            stage.rename(live)
        except OSError:
            if backup.exists():
                backup.rename(live)
            raise
        if backup.exists():
            shutil.rmtree(backup)


def update(home):
    cache = home / "cache/t9mod"
    live = home / "t9mod"
    backup = home / ".t9-previous"
    if (home / "cache").is_symlink() or cache.is_symlink() or (cache / ".lock").is_symlink():
        raise ValueError("Invalid T9 cache")
    cache.mkdir(parents=True, exist_ok=True)
    with (cache / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if live.is_symlink() or backup.is_symlink():
            raise ValueError("Invalid T9 folder")
        if backup.exists():
            if live.exists():
                # An interruption after the second rename can leave both trees.
                # Keep both copies until the user has checked their data.
                recovered = Path(tempfile.mkdtemp(dir=home, prefix=".t9-recovered-"))
                if not installed(live) and installed(backup):
                    live.rename(recovered / "incomplete")
                else:
                    backup.rename(recovered / "previous")
            if not live.exists():
                backup.rename(live)
        try:
            latest = release(json.loads(download(f"https://api.github.com/repos/{REPO}/releases/latest", 10)))
        except ERRORS:
            if installed(live):
                print("==> GitHub unavailable. Using the installed T9 Mod Manager.")
                return
            latest = BASE
        try:
            install(home, cache, *latest)
        except ERRORS:
            if not installed(live):
                raise
            print("==> T9 update failed. Keeping the installed version.")


if __name__ == "__main__":
    try:
        update(Path(sys.argv[1]))
    except ERRORS as error:
        sys.exit("ERROR: T9 setup failed (" + str(error) + "). Choose Play without T9 Mod to continue.")
