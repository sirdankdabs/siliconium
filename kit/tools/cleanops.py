"""Fetch and verify the latest Clean Ops DLL for Steam BO3, leaving game installation to steam-mods.sh."""
import hashlib
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit

VERSION_URL = "https://cleanops.dev/version.txt"
DOWNLOAD_URL = "https://cleanops.dev/download/"
DIRECT_DOWNLOAD_URL = "https://cleanops.dev/download/d3d11.dll"
MIRROR_URL = "https://raw.githubusercontent.com/notnightwolf/cleanopsT7/main/d3d11.dll"
DLL_NAME = "d3d11.dll"
MANIFEST_NAME = "cleanops.files"
INTERNAL_NAME = "cleanopsT7"
ALLOWED_HOSTS = frozenset({
    "cleanops.dev",
    "www.cleanops.dev",
    "raw.githubusercontent.com",
    "github.com",
    "objects.githubusercontent.com",
})
VERSION_RE = re.compile(r"^[0-9]+(?:\.[0-9]+){1,3}$")
SHA_RE = re.compile(r"^[0-9a-f]{64}$")
ETAG_SAFE_RE = re.compile(r"^[A-Za-z0-9._:/+-]{1,128}$")
INTERNAL_NAME_RE = re.compile(
    re.escape("InternalName".encode("utf-16-le"))
    + rb"(?:\x00\x00){0,2}"
    + re.escape(INTERNAL_NAME.encode("utf-16-le"))
)
MAX_DLL_BYTES = 64 * 1024 * 1024
VFFI_SIG = b"\xbd\x04\xef\xfe"


def parse_version(text):
    raw = text.strip()
    if not VERSION_RE.fullmatch(raw):
        raise ValueError(f"unexpected version string: {raw!r}")
    parts = [int(p) for p in raw.split(".")]
    while len(parts) < 4:
        parts.append(0)
    return raw, tuple(parts[:4])


def format_version(ver_tuple):
    a, b, c, d = ver_tuple
    return f"{a}.{b}.{c}" if d == 0 else f"{a}.{b}.{c}.{d}"


def normalize_etag(raw):
    if not raw:
        return None
    val = raw.strip()
    if val.startswith(("W/", "w/")):
        val = val[2:].strip()
    val = val.strip('"').strip()
    if ETAG_SAFE_RE.fullmatch(val):
        return val
    return None


def extract_etag(headers_text):
    etag = None
    for line in headers_text.splitlines():
        if ":" in line:
            k, v = line.split(":", 1)
            if k.strip().lower() == "etag":
                norm = normalize_etag(v)
                if norm:
                    etag = norm
    return etag


def verify_https_host(url):
    parsed = urlsplit(url.strip())
    host = (parsed.hostname or "").lower()
    if parsed.scheme != "https" or host not in ALLOWED_HOSTS:
        raise ValueError(f"disallowed download URL: {url!r}")


def fetch_text(url, seconds=10, limit=1024):
    verify_https_host(url)
    out = subprocess.check_output([
        "/usr/bin/curl", "-q", "-fsSL", "--proto", "=https", "--proto-redir", "=https",
        "--max-redirs", "3", "--connect-timeout", "5", "--max-time", str(seconds),
        "--max-filesize", str(limit), url,
    ])
    return out.decode("utf-8", errors="strict")


def head_etag(url, seconds=6):
    verify_https_host(url)
    try:
        out = subprocess.check_output([
            "/usr/bin/curl", "-q", "-fsSLI", "--proto", "=https", "--proto-redir", "=https",
            "--max-redirs", "3", "--connect-timeout", "4", "--max-time", str(seconds),
            "-w", "\n__SIL_URL__:%{url_effective}\n", url,
        ])
    except (OSError, subprocess.CalledProcessError):
        return None
    text = out.decode("latin-1", errors="ignore")
    marker = "__SIL_URL__:"
    idx = text.rfind(marker)
    if idx != -1:
        eff_url = text[idx + len(marker):].strip()
        try:
            verify_https_host(eff_url)
        except ValueError:
            return None
        text = text[:idx]
    return extract_etag(text)


def download_dll(url, seconds=90, limit=MAX_DLL_BYTES):
    verify_https_host(url)
    with tempfile.TemporaryDirectory() as tmp:
        body_path = Path(tmp) / DLL_NAME
        hdr_path = Path(tmp) / "headers.txt"
        eff = subprocess.check_output([
            "/usr/bin/curl", "-q", "-fsSL", "--proto", "=https", "--proto-redir", "=https",
            "--max-redirs", "3", "--connect-timeout", "10", "--max-time", str(seconds),
            "--max-filesize", str(limit), "-D", str(hdr_path), "-o", str(body_path),
            "-w", "%{url_effective}", url,
        ]).decode("utf-8", errors="strict").strip()
        verify_https_host(eff)
        eff_host = (urlsplit(eff).hostname or "").lower()
        data = body_path.read_bytes()
        headers = hdr_path.read_text(encoding="latin-1", errors="ignore") if hdr_path.exists() else ""
        etag = extract_etag(headers) if eff_host in ("cleanops.dev", "www.cleanops.dev") else None
        return data, etag


def inspect_pe_dll(data):
    """Validate a Windows x64 PE32+ Clean Ops DLL and return its 4-part FileVersion tuple."""
    if len(data) < 256 or data[:2] != b"MZ":
        raise ValueError("not a Windows PE binary")
    offset = struct.unpack_from("<I", data, 60)[0]
    if offset < 64 or offset + 26 > len(data):
        raise ValueError("invalid PE header offset")
    if data[offset:offset + 6] != b"PE\x00\x00\x64\x86":
        raise ValueError("not a Windows x64 PE binary")
    num_sections = struct.unpack_from("<H", data, offset + 6)[0]
    opt_size = struct.unpack_from("<H", data, offset + 20)[0]
    characteristics = struct.unpack_from("<H", data, offset + 22)[0]
    magic = struct.unpack_from("<H", data, offset + 24)[0]
    if magic != 0x020B or not (characteristics & 0x2000):
        raise ValueError("not a Windows x64 DLL")
    sec_start = offset + 24 + opt_size
    sec_end = sec_start + 40 * num_sections
    if num_sections == 0 or sec_end > len(data):
        raise ValueError("truncated PE section table")
    max_end = 0
    for i in range(num_sections):
        raw_size, raw_ptr = struct.unpack_from("<II", data, sec_start + 40 * i + 16)
        end = raw_ptr + raw_size
        if end > max_end:
            max_end = end
    if max_end == 0 or len(data) < max_end:
        raise ValueError("truncated PE image")
    if not INTERNAL_NAME_RE.search(data):
        raise ValueError(f"missing {INTERNAL_NAME} version marker")
    vffi = data.find(VFFI_SIG)
    if vffi < 0 or vffi + 16 > len(data):
        raise ValueError("missing PE VS_FIXEDFILEINFO version")
    _, _, fms, fls = struct.unpack_from("<IIII", data, vffi)
    ver_tuple = ((fms >> 16) & 0xFFFF, fms & 0xFFFF, (fls >> 16) & 0xFFFF, fls & 0xFFFF)
    if ver_tuple == (0, 0, 0, 0):
        raise ValueError("zero PE FileVersion")
    return ver_tuple


def build_manifest(ver_str, sha256_hex, size, etag=None):
    header = f"# {ver_str} {sha256_hex}"
    if etag:
        header += f" {etag}"
    return f"{header}\n{sha256_hex} {size} {DLL_NAME}\n"


def cached(folder):
    """Return (ver_str, ver_tuple, sha256_hex, etag_or_none) if folder holds a verified Clean Ops copy."""
    try:
        if folder.is_symlink():
            return None
        dll_path = folder / DLL_NAME
        mf_path = folder / MANIFEST_NAME
        if dll_path.is_symlink() or mf_path.is_symlink():
            return None
        if not dll_path.is_file():
            return None
        data = dll_path.read_bytes()
        ver_tuple = inspect_pe_dll(data)
        sha = hashlib.sha256(data).hexdigest()
        if mf_path.is_file():
            listing = mf_path.read_text(encoding="utf-8")
            lines = listing.splitlines()
            if len(lines) >= 2 and lines[0].startswith("# "):
                parts = lines[0].split()
                if len(parts) in (3, 4):
                    ver_str, mf_sha = parts[1], parts[2]
                    etag = normalize_etag(parts[3]) if len(parts) == 4 else None
                    if VERSION_RE.fullmatch(ver_str) and SHA_RE.fullmatch(mf_sha) and mf_sha == sha:
                        if listing == build_manifest(ver_str, sha, len(data), etag):
                            return ver_str, ver_tuple, sha, etag
            return None
        # Legacy cache from older Siliconium releases (d3d11.dll without cleanops.files).
        return format_version(ver_tuple), ver_tuple, sha, None
    except (OSError, ValueError, UnicodeDecodeError):
        return None


def publish(store, current, previous, data, ver_str, sha, etag):
    with tempfile.TemporaryDirectory(dir=store) as tmp:
        stage = Path(tmp) / "files"
        stage.mkdir()
        (stage / DLL_NAME).write_bytes(data)
        (stage / MANIFEST_NAME).write_text(build_manifest(ver_str, sha, len(data), etag), encoding="utf-8")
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
    if previous.exists():
        shutil.rmtree(previous, ignore_errors=True)


def prune_stale_self(store, new_ver_tuple, new_sha):
    self_dll = store / "self" / DLL_NAME
    try:
        if self_dll.is_symlink() or not self_dll.is_file():
            return
        data = self_dll.read_bytes()
        self_sha = hashlib.sha256(data).hexdigest()
        if self_sha == new_sha:
            self_dll.unlink()
            return
        self_ver = inspect_pe_dll(data)
        if self_ver <= new_ver_tuple:
            self_dll.unlink()
    except (OSError, ValueError):
        pass


def adopt_self_if_newer(store, current, previous, installed):
    """If an in-game self-updated DLL in self/ is valid and newer than files/, keep it available offline."""
    self_dll = store / "self" / DLL_NAME
    try:
        if self_dll.is_symlink() or not self_dll.is_file():
            return installed
        data = self_dll.read_bytes()
        self_ver = inspect_pe_dll(data)
        if installed and self_ver <= installed[1]:
            return installed
        sha = hashlib.sha256(data).hexdigest()
        ver_str = format_version(self_ver)
        publish(store, current, previous, data, ver_str, sha, None)
        return ver_str, self_ver, sha, None
    except (OSError, ValueError):
        return installed


def load_pinned(pinned_list, pinned_base):
    if not pinned_list or not pinned_base:
        return None
    try:
        for line in Path(pinned_list).read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split()
            if len(parts) == 3 and parts[2] == DLL_NAME and SHA_RE.fullmatch(parts[0]):
                return parts[0], int(parts[1]), pinned_base.rstrip("/") + "/" + DLL_NAME
    except (OSError, ValueError):
        pass
    return None


def fetch_verified_candidate(url, expected_ver_tuple=None):
    data, etag = download_dll(url)
    pe_ver = inspect_pe_dll(data)
    sha = hashlib.sha256(data).hexdigest()
    return data, pe_ver, sha, etag


def update(store, pinned_list=None, pinned_base=None):
    store.mkdir(parents=True, exist_ok=True)
    current, previous = store / "files", store / "files.previous"
    # Recover an interrupted directory swap before inspecting the cache.
    if not current.exists() and previous.is_dir():
        previous.rename(current)
    installed = cached(current)
    print("==> Checking for Clean Ops updates…", flush=True)
    try:
        remote_ver_str, remote_ver_tuple = parse_version(fetch_text(VERSION_URL))
        if installed and installed[1] >= remote_ver_tuple:
            # Check ETag when we have one cached so same-version hotfixes are also picked up.
            need_hotfix = False
            if installed[3] is not None:
                remote_etag = head_etag(DIRECT_DOWNLOAD_URL)
                if remote_etag and remote_etag != installed[3]:
                    need_hotfix = True
            if not need_hotfix:
                # Ensure legacy cache gains a verified cleanops.files manifest.
                if not (current / MANIFEST_NAME).is_file():
                    data = (current / DLL_NAME).read_bytes()
                    publish(store, current, previous, data, installed[0], installed[2], installed[3])
                print(f"==> Clean Ops {installed[0]} is up to date.")
                return

        print(f"==> Downloading Clean Ops {remote_ver_str}…", flush=True)
        chosen = None
        first_err = None
        try:
            cand = fetch_verified_candidate(DOWNLOAD_URL, remote_ver_tuple)
            if cand[1] == remote_ver_tuple:
                chosen = cand
            else:
                # Try GitHub mirror in case cleanops.dev is mid-deploy.
                try:
                    mirror = fetch_verified_candidate(MIRROR_URL, remote_ver_tuple)
                    if mirror[1] == remote_ver_tuple:
                        chosen = mirror
                except (OSError, subprocess.CalledProcessError, ValueError):
                    pass
                if chosen is None and (installed is None or cand[1] >= installed[1]):
                    chosen = cand
                elif chosen is None:
                    raise ValueError(
                        f"downloaded version {format_version(cand[1])} is older than cached {installed[0]}"
                    )
        except (OSError, subprocess.CalledProcessError, ValueError) as exc:
            first_err = exc
            mirror = fetch_verified_candidate(MIRROR_URL, remote_ver_tuple)
            if installed is not None and mirror[1] < installed[1]:
                raise ValueError(
                    f"mirror version {format_version(mirror[1])} is older than cached {installed[0]}"
                ) from first_err
            chosen = mirror

        data, pe_ver, sha, etag = chosen
        ver_str = format_version(pe_ver)
        publish(store, current, previous, data, ver_str, sha, etag)
        prune_stale_self(store, pe_ver, sha)
        print(f"==> Clean Ops {ver_str} is ready.")
    except (OSError, subprocess.CalledProcessError, ValueError, UnicodeDecodeError) as error:
        installed = adopt_self_if_newer(store, current, previous, installed)
        if installed and cached(current) == installed:
            if not (current / MANIFEST_NAME).is_file():
                data = (current / DLL_NAME).read_bytes()
                publish(store, current, previous, data, installed[0], installed[2], installed[3])
            print(f"Clean Ops update check failed ({error}).", file=sys.stderr)
            print(f"==> Using cached Clean Ops {installed[0]}. Could not verify updates.")
            return
        # No verified cache yet: fall back to the pinned GitHub release if reachable.
        pinned = load_pinned(pinned_list, pinned_base)
        if pinned:
            want_sha, want_size, pinned_url = pinned
            try:
                print("==> Downloading Clean Ops from fallback release…", flush=True)
                data, etag = download_dll(pinned_url)
                if len(data) != want_size or hashlib.sha256(data).hexdigest() != want_sha:
                    raise ValueError("pinned fallback SHA-256 mismatch")
                pe_ver = inspect_pe_dll(data)
                ver_str = format_version(pe_ver)
                publish(store, current, previous, data, ver_str, want_sha, etag)
                print(f"==> Clean Ops {ver_str} is ready.")
                return
            except (OSError, subprocess.CalledProcessError, ValueError) as fb_err:
                error = f"{error}; fallback failed: {fb_err}"
        raise SystemExit(f"Clean Ops update failed ({error}). No verified copy is available.")


if __name__ == "__main__":
    store_arg = Path(sys.argv[1])
    list_arg = sys.argv[2] if len(sys.argv) > 2 and sys.argv[2] else None
    base_arg = sys.argv[3] if len(sys.argv) > 3 and sys.argv[3] else None
    update(store_arg, list_arg, base_arg)
