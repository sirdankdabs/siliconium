"""Fetch the manual Wine package for Steam BO3, leaving game installation to steam-mods.sh."""
import hashlib
import io
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
import zlib

REPO = "Scroptss/T7Patch"
API = f"https://api.github.com/repos/{REPO}/releases/latest"
MANUAL = "Linux.Steamdeck.and.Manual.Windows.Install"
DLLS = ("dsound.dll", "t7patch.dll", "t7patchloader.dll")
TAG = r"(?:v\.?)?[0-9]+(?:\.[0-9]+)+"
SHA = r"[0-9a-f]{64}"


def fetch(url, seconds, limit):
    # Use the same system trust store and proxy configuration as Steam's other fixes.
    return subprocess.check_output([
        "/usr/bin/curl", "-q", "-fsSL", "--proto", "=https", "--connect-timeout", "5",
        "--max-time", str(seconds), "--max-filesize", str(limit), url
    ])


def latest():
    release = json.loads(fetch(API, 10, 1024 * 1024))
    tag = release["tag_name"]
    if release["draft"] or release["prerelease"] or not re.fullmatch(TAG, tag):
        raise ValueError("unexpected release tag")
    # Older releases omitted the version in the asset name, and upstream tags may
    # include an extra dot (e.g. v.3.13 with a v3.13 asset). Never select the Windows launcher.
    ver = re.sub(r"^v\.?", "", tag)
    names = {f"{MANUAL}.{tag}.zip", f"{MANUAL}.v{ver}.zip", f"{MANUAL}.{ver}.zip", f"{MANUAL}.zip"}
    assets = [a for a in release["assets"] if a["name"] in names and a["state"] == "uploaded"]
    if len(assets) != 1:
        raise ValueError("could not identify the manual package")
    asset = assets[0]
    url = f"https://github.com/{REPO}/releases/download/{tag}/{asset['name']}"
    if asset["browser_download_url"] != url or not re.fullmatch("sha256:" + SHA, asset["digest"]):
        raise ValueError("missing or invalid GitHub asset URL or SHA-256")
    return f"v{ver}", asset["digest"][7:], url


def unpack(data, digest):
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError("download does not match GitHub's SHA-256")
    files = {}
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        # Read only the three fixed names from a single linux/ directory. No archive
        # paths, links, Windows executables or default settings are installed.
        for name in DLLS:
            entries = [e for e in archive.infolist() if re.fullmatch(
                rf"(?:[A-Za-z0-9_-][A-Za-z0-9._ -]*/)?linux/{re.escape(name)}", e.filename)]
            if len(entries) != 1:
                raise ValueError(f"missing or duplicate {name}")
            entry = entries[0]
            if not files:
                folder = entry.filename[:-len(name)]
            if entry.filename != folder + name or entry.file_size > 16 * 1024 * 1024:
                raise ValueError(f"invalid {name} in manual package")
            dll = archive.read(entry)
            offset = int.from_bytes(dll[60:64], "little")
            if (dll[:2] != b"MZ" or offset < 64 or dll[offset:offset+6] != b"PE\0\0\x64\x86"
                    or dll[offset+24:offset+26] != b"\x0b\x02" or not (dll[offset+23] & 0x20)):
                raise ValueError(f"{name} is not a Windows x64 DLL")
            files[name] = dll
    return files


def manifest(tag, digest, files):
    # The first line identifies the release. Remaining lines match steam_mod_install.
    return f"# {tag} {digest}\n" + "".join(
        f"{hashlib.sha256(data).hexdigest()} {len(data)} {name}\n" for name, data in files.items())


def cached(folder):
    try:
        if folder.is_symlink() or any((folder / name).is_symlink() for name in (*DLLS, "t7patch.files")):
            return None
        listing = (folder / "t7patch.files").read_text()
        _, tag, digest = listing.splitlines()[0].split()
        if re.fullmatch(TAG, tag) and re.fullmatch(SHA, digest):
            files = {name: (folder / name).read_bytes() for name in DLLS}
            if listing == manifest(tag, digest, files):
                return tag, digest
    except (OSError, ValueError, IndexError):
        pass
    return None


def update(store):
    store.mkdir(parents=True, exist_ok=True)
    current, previous = store / "files", store / "files.previous"
    # Recover an interrupted directory swap before inspecting the cache.
    if not current.exists() and previous.is_dir():
        previous.rename(current)
    installed = cached(current)
    print("==> Checking for T7 Patch updates…", flush=True)
    try:
        tag, digest, url = latest()
        if installed and installed[1] == digest:
            print(f"==> T7 Patch {installed[0]} is up to date.")
            return
        print(f"==> Downloading T7 Patch {tag}…", flush=True)
        files = unpack(fetch(url, 45, 16 * 1024 * 1024), digest)
        with tempfile.TemporaryDirectory(dir=store) as tmp:
            stage = Path(tmp) / "files"
            stage.mkdir()
            for name, data in files.items():
                (stage / name).write_bytes(data)
            (stage / "t7patch.files").write_text(manifest(tag, digest, files))
            if previous.exists():
                shutil.rmtree(previous)
            if current.exists():
                current.rename(previous)
            try:
                stage.rename(current)
            except OSError:
                if previous.exists():
                    previous.rename(current)
                raise
        print(f"==> T7 Patch {tag} is ready.")
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError, TypeError,
            RuntimeError, zipfile.BadZipFile, zlib.error) as error:
        if not installed or cached(current) != installed:
            raise SystemExit(f"T7 Patch update failed ({error}). No verified copy is available.")
        print(f"T7 Patch update failed ({error}).", file=sys.stderr)
        print(f"==> Using cached T7 Patch {installed[0]}. Could not verify updates.")


if __name__ == "__main__":
    update(Path(sys.argv[1]))
