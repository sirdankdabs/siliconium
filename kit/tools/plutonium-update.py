#!/usr/bin/env python3
"""Check and update Plutonium directly from its official CDN manifest.

Usage:
  plutonium-update.py status <plutonium_dir> [--timeout SEC]
  plutonium-update.py update <plutonium_dir> [--timeout SEC] [--best-effort]
                                              [--verify] [--check-only]

Official manifest flow (same as plutonium.exe):
  1. https://cdn.plutonium.pw/updater/prod.json
  2. manifests[0] (e.g. https://cdn.plutoniummod.com/updater/prod/info.json)
  3. baseUrl + file["hash"] (verified against file["size"] and SHA-1 file["hash"])

Progress lines use Siliconium's "==> " convention; fatal errors use "ERROR: ".
Never deletes or overwrites user/Siliconium files outside the manifest
(config.json, dxvk.conf, mtld3d_shaders.bin*, .sil-mtld3d-owner, players/,
mods/, games/, crashdumps/, console.log).
"""

import argparse
import hashlib
import json
import os
import posixpath
import stat
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from typing import Dict, List, Optional, Tuple

PROD_MANIFEST_URL = "https://cdn.plutonium.pw/updater/prod.json"
ALLOWED_HOSTS = ("plutonium.pw", "plutoniummod.com")
USER_AGENT = "Siliconium-PlutoniumUpdater/1.0"
PROTECTED_NAMES = {
    "config.json",
    "info.json",
    "dxvk.conf",
    "console.log",
    ".sil-mtld3d-owner",
    "mtld3d_shaders.bin",
    "mtld3d_shaders.bin.lock",
}
PROTECTED_PREFIXES = ("crashdumps/", "games/")


def step(msg: str) -> None:
    print(f"==> {msg}", flush=True)


def warn(msg: str) -> None:
    print(f"Warning: {msg}", file=sys.stderr, flush=True)


def err(msg: str) -> None:
    print(f"ERROR: {msg}", file=sys.stderr, flush=True)


def is_allowed_url(url: str, allow_loopback_http: bool = False) -> bool:
    parsed = urllib.parse.urlparse(url)
    host = (parsed.hostname or "").lower()
    if allow_loopback_http and parsed.scheme == "http" and host in ("127.0.0.1", "localhost"):
        return True
    if parsed.scheme != "https":
        return False
    return any(host == d or host.endswith("." + d) for d in ALLOWED_HOSTS)


def validate_relpath(rel: str) -> Optional[str]:
    if not isinstance(rel, str) or not rel or "\x00" in rel or "\\" in rel:
        return None
    if rel.startswith("/") or rel.startswith("~"):
        return None
    norm = posixpath.normpath(rel)
    if norm in ("", ".", "..") or norm.startswith("../") or "/../" in norm:
        return None
    if norm in PROTECTED_NAMES or os.path.basename(norm) in PROTECTED_NAMES:
        return None
    for prefix in PROTECTED_PREFIXES:
        if norm.startswith(prefix):
            return None
    return norm


def fetch_json(url: str, timeout: float, allow_loopback_http: bool = False) -> Dict:
    if not is_allowed_url(url, allow_loopback_http=allow_loopback_http):
        raise ValueError(f"Refusing untrusted manifest URL: {url}")
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        raw = resp.read(8 * 1024 * 1024)
    data = json.loads(raw.decode("utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"Invalid JSON object from {url}")
    return data


def read_local_info(pl_dir: str) -> Tuple[Optional[int], str]:
    info_path = os.path.join(pl_dir, "info.json")
    try:
        with open(info_path, "r", encoding="utf-8") as fh:
            data = json.load(fh)
        rev = data.get("revision")
        if not isinstance(rev, int):
            rev = None
        target = data.get("launchTarget")
        if not isinstance(target, str) or not target:
            target = "bin/plutonium-launcher-win32.exe"
        return rev, target
    except (OSError, ValueError, TypeError):
        return None, "bin/plutonium-launcher-win32.exe"


def write_local_info(pl_dir: str, revision: int, launch_target: str) -> None:
    info_path = os.path.join(pl_dir, "info.json")
    payload = json.dumps(
        {"revision": int(revision), "launchTarget": launch_target},
        separators=(",", ":"),
    )
    fd, tmp_path = tempfile.mkstemp(prefix=".info.json.", dir=pl_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(payload)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp_path, 0o644)
        os.replace(tmp_path, info_path)
    except Exception:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise


def sha1_file(path: str) -> str:
    h = hashlib.sha1()
    with open(path, "rb") as fh:
        while True:
            chunk = fh.read(1 << 20)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def binaries_present(pl_dir: str) -> bool:
    return (
        os.path.isfile(os.path.join(pl_dir, "bin", "plutonium-launcher-win32.exe"))
        and os.path.isfile(os.path.join(pl_dir, "bin", "plutonium-bootstrapper-win32.exe"))
    )


def fetch_manifests(manifest_url: str, timeout: float, allow_loopback_http: bool) -> Tuple[int, str, str, List[Dict]]:
    prod = fetch_json(manifest_url, timeout=timeout, allow_loopback_http=allow_loopback_http)
    manifests = prod.get("manifests")
    base_url = prod.get("baseUrl")
    launch_target = prod.get("launchTarget") or "bin/plutonium-launcher-win32.exe"
    if not isinstance(manifests, list) or not manifests or not isinstance(manifests[0], str):
        raise ValueError("Plutonium prod.json did not include a valid manifest URL")
    if not isinstance(base_url, str) or not base_url:
        raise ValueError("Plutonium prod.json did not include a valid baseUrl")
    if not base_url.endswith("/"):
        base_url += "/"
    if not is_allowed_url(base_url, allow_loopback_http=allow_loopback_http):
        raise ValueError(f"Refusing untrusted Plutonium baseUrl: {base_url}")

    info = fetch_json(manifests[0], timeout=timeout, allow_loopback_http=allow_loopback_http)
    remote_rev = info.get("revision")
    files = info.get("files")
    if not isinstance(remote_rev, int) or remote_rev <= 0:
        raise ValueError("Plutonium info.json did not include a valid revision")
    if not isinstance(files, list) or not files:
        raise ValueError("Plutonium info.json did not include a file list")
    return remote_rev, launch_target, base_url, files


def download_and_replace(
    url: str,
    dest_path: str,
    expected_size: int,
    expected_sha1: str,
    timeout: float,
    allow_loopback_http: bool,
) -> None:
    if not is_allowed_url(url, allow_loopback_http=allow_loopback_http):
        raise ValueError(f"Refusing untrusted file URL: {url}")
    parent = os.path.dirname(dest_path)
    os.makedirs(parent, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(prefix=".plutonium-update.", dir=parent)
    try:
        h = hashlib.sha1()
        total = 0
        req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
        with urllib.request.urlopen(req, timeout=timeout) as resp, os.fdopen(fd, "wb") as out:
            fd = -1
            while True:
                chunk = resp.read(256 * 1024)
                if not chunk:
                    break
                out.write(chunk)
                h.update(chunk)
                total += len(chunk)
                if total > expected_size:
                    raise ValueError(f"Downloaded file exceeds expected size ({expected_size} bytes)")
            out.flush()
            os.fsync(out.fileno())
        if total != expected_size:
            raise ValueError(f"Size mismatch (got {total}, expected {expected_size})")
        digest = h.hexdigest()
        if digest.lower() != expected_sha1.lower():
            raise ValueError(f"SHA-1 mismatch (got {digest}, expected {expected_sha1})")

        lower = dest_path.lower()
        if lower.endswith(".exe"):
            mode = 0o755
        else:
            mode = 0o644
        try:
            existing_mode = os.stat(dest_path).st_mode
            if existing_mode & stat.S_IXUSR:
                mode |= 0o111
        except OSError:
            pass
        os.chmod(tmp_path, mode)
        os.replace(tmp_path, dest_path)
    except Exception:
        if fd >= 0:
            try:
                os.close(fd)
            except OSError:
                pass
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise


def cmd_status(args: argparse.Namespace) -> int:
    pl_dir = os.path.abspath(args.plutonium_dir)
    local_rev, launch_target = read_local_info(pl_dir)
    allow_loopback = bool(os.environ.get("SIL_PLUTONIUM_TEST_MANIFEST"))
    manifest_url = os.environ.get("SIL_PLUTONIUM_TEST_MANIFEST") or PROD_MANIFEST_URL
    try:
        remote_rev, remote_target, _, _ = fetch_manifests(manifest_url, args.timeout, allow_loopback)
        payload = {
            "localRevision": local_rev,
            "remoteRevision": remote_rev,
            "updateAvailable": (local_rev is None or local_rev != remote_rev or not binaries_present(pl_dir)),
            "launchTarget": remote_target or launch_target,
        }
        print(json.dumps(payload))
        return 0
    except Exception as exc:
        err(f"Could not check Plutonium version: {exc}")
        return 1


def cmd_update(args: argparse.Namespace) -> int:
    pl_dir = os.path.abspath(args.plutonium_dir)
    if not os.path.isdir(pl_dir):
        msg = f"Plutonium folder not found: {pl_dir}"
        if args.best_effort:
            warn(msg)
            return 0
        err(msg)
        return 1

    allow_loopback = bool(os.environ.get("SIL_PLUTONIUM_TEST_MANIFEST"))
    manifest_url = os.environ.get("SIL_PLUTONIUM_TEST_MANIFEST") or PROD_MANIFEST_URL
    local_rev, _ = read_local_info(pl_dir)

    try:
        remote_rev, launch_target, base_url, files = fetch_manifests(
            manifest_url, args.timeout, allow_loopback
        )
    except Exception as exc:
        msg = f"Could not check Plutonium updates ({exc})"
        if args.best_effort:
            warn(f"{msg}; starting the installed version.")
            return 0
        err(msg)
        return 1

    if not args.verify and local_rev == remote_rev and binaries_present(pl_dir):
        if not args.quiet_up_to_date:
            step(f"Plutonium is up to date (r{remote_rev})")
        return 0

    if args.check_only:
        if local_rev is None:
            step(f"Plutonium update available: r{remote_rev}")
        elif local_rev != remote_rev:
            step(f"Plutonium update available: r{local_rev} -> r{remote_rev}")
        else:
            step(f"Plutonium is up to date (r{remote_rev})")
        return 0

    pending: List[Tuple[str, int, str, str]] = []
    for entry in files:
        if not isinstance(entry, dict):
            continue
        raw_name = entry.get("name")
        size = entry.get("size")
        digest = entry.get("hash")
        rel = validate_relpath(raw_name)
        if rel is None or not isinstance(size, int) or size < 0 or not isinstance(digest, str) or len(digest) != 40:
            if rel is None:
                continue
            continue
        dest = os.path.join(pl_dir, *rel.split("/"))
        needs = False
        if not os.path.isfile(dest):
            needs = True
        else:
            try:
                if os.path.getsize(dest) != size:
                    needs = True
                elif sha1_file(dest).lower() != digest.lower():
                    needs = True
            except OSError:
                needs = True
        if needs:
            pending.append((rel, size, digest, base_url + digest.lower()))

    if not pending:
        write_local_info(pl_dir, remote_rev, launch_target)
        if not args.quiet_up_to_date:
            step(f"Plutonium is up to date (r{remote_rev})")
        return 0

    total_bytes = sum(item[1] for item in pending)
    total_mb = total_bytes / (1024 * 1024)
    if local_rev is not None and local_rev != remote_rev:
        step(f"Updating Plutonium r{local_rev} → r{remote_rev} ({len(pending)} files, {total_mb:.1f} MB)")
    else:
        step(f"Updating Plutonium to r{remote_rev} ({len(pending)} files, {total_mb:.1f} MB)")

    done_bytes = 0
    for idx, (rel, size, digest, url) in enumerate(pending, start=1):
        dest = os.path.join(pl_dir, *rel.split("/"))
        step(f"Updating Plutonium r{remote_rev} ({idx}/{len(pending)}): {os.path.basename(rel)}")
        try:
            download_and_replace(
                url=url,
                dest_path=dest,
                expected_size=size,
                expected_sha1=digest,
                timeout=max(args.timeout, 30.0),
                allow_loopback_http=allow_loopback,
            )
        except Exception as exc:
            msg = f"Failed to update {rel} ({exc})"
            if args.best_effort:
                warn(f"{msg}; continuing with installed version.")
                return 0
            err(msg)
            return 1
        done_bytes += size

    write_local_info(pl_dir, remote_rev, launch_target)
    step(f"Plutonium updated to r{remote_rev} ({done_bytes / (1024 * 1024):.1f} MB)")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Check and update Plutonium from its official CDN.")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_status = sub.add_parser("status")
    p_status.add_argument("plutonium_dir")
    p_status.add_argument("--timeout", type=float, default=10.0)
    p_status.set_defaults(func=cmd_status)

    p_update = sub.add_parser("update")
    p_update.add_argument("plutonium_dir")
    p_update.add_argument("--timeout", type=float, default=15.0)
    p_update.add_argument("--best-effort", action="store_true")
    p_update.add_argument("--verify", action="store_true")
    p_update.add_argument("--check-only", action="store_true")
    p_update.add_argument("--quiet-up-to-date", action="store_true")
    p_update.set_defaults(func=cmd_update)

    args = parser.parse_args()
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
