#!/usr/bin/env python3
"""Check and update Plutonium directly from its official CDN manifest.

Usage:
  plutonium-update.py status <plutonium_dir> [--timeout SEC]
  plutonium-update.py update <plutonium_dir> [--timeout SEC] [--best-effort]
                                              [--verify] [--check-only]

Official manifest flow (same as plutonium.exe / Plutonium.Updater.Core.dll):
  1. https://cdn.plutonium.pw/updater/prod.json
  2. Every manifest URL in prod["manifests"] (e.g. info.json), summing revisions
  3. Per-manifest info["baseUrl"] (falling back to prod["baseUrl"]) + file["hash"]
     (verified against file["size"] and SHA-1 file["hash"])
  4. prod["yeet"] cleanup of stale non-manifest files (e.g. old bin/* DLLs,
     launcher/* assets) with strict root containment and symlink-escape rejection

Progress lines use Siliconium's "==> " convention; fatal errors use "ERROR: ".
Never deletes or overwrites user/Siliconium files outside the manifest
(config.json, info.json, dxvk.conf, mtld3d_shaders.bin*, .sil-mtld3d-owner,
console.log, crashdumps/, storage/*/{players,mods,demos,screenshots}/).
"""

import argparse
import fnmatch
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
from typing import Dict, Iterable, List, Optional, Set, Tuple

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
PROTECTED_NAMES_LOWER = frozenset(name.lower() for name in PROTECTED_NAMES)
PROTECTED_NAME_PREFIXES = ("mtld3d_shaders.bin",)
PROTECTED_PREFIXES = ("crashdumps/",)
PROTECTED_STORAGE_SUBDIRS = frozenset({"players", "mods", "demos", "screenshots"})
GLOB_CHARS = frozenset("*?[]")
HEX_CHARS = frozenset("0123456789abcdefABCDEF")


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


def _build_safe_opener(allow_loopback_http: bool = False) -> urllib.request.OpenerDirector:
    class _ValidatedRedirectHandler(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):
            resolved = urllib.parse.urljoin(req.full_url, newurl)
            if not is_allowed_url(resolved, allow_loopback_http=allow_loopback_http):
                raise ValueError(f"Refusing untrusted redirect URL: {resolved}")
            return super().redirect_request(req, fp, code, msg, headers, resolved)

    return urllib.request.build_opener(_ValidatedRedirectHandler())


def is_protected_relpath(norm: str) -> bool:
    norm_lower = norm.lower()
    base_lower = posixpath.basename(norm_lower)
    if base_lower in PROTECTED_NAMES_LOWER:
        return True
    for name_prefix in PROTECTED_NAME_PREFIXES:
        if base_lower.startswith(name_prefix):
            return True
    for prefix in PROTECTED_PREFIXES:
        if norm_lower == prefix.rstrip("/") or norm_lower.startswith(prefix):
            return True
    parts = norm_lower.split("/")
    if parts[0] == "storage" and len(parts) <= 2:
        return True
    if len(parts) >= 3 and parts[0] == "storage" and parts[2] in PROTECTED_STORAGE_SUBDIRS:
        return True
    return False


def is_within_root(path_real: str, root_real: str, allow_equal: bool = False) -> bool:
    try:
        common = os.path.commonpath([root_real, path_real])
    except ValueError:
        return False
    if common != root_real:
        return False
    if not allow_equal and path_real == root_real:
        return False
    return True


def has_symlink_component(pl_dir: str, parts: List[str]) -> bool:
    cur = pl_dir
    for part in parts:
        cur = os.path.join(cur, part)
        if os.path.islink(cur):
            return True
        if not os.path.exists(cur):
            break
    return False


def validate_relpath(rel: str) -> Optional[str]:
    if not isinstance(rel, str) or not rel or "\x00" in rel or "\\" in rel:
        return None
    if rel.startswith("/") or rel.startswith("~"):
        return None
    if ".." in rel.split("/"):
        return None
    norm = posixpath.normpath(rel)
    if norm in ("", ".", "..") or norm.startswith("../") or "/../" in norm:
        return None
    if is_protected_relpath(norm):
        return None
    return norm


def validate_yeet_pattern(pattern: str) -> Optional[str]:
    if not isinstance(pattern, str) or not pattern or "\x00" in pattern or "\\" in pattern:
        return None
    if pattern.startswith("/") or pattern.startswith("~"):
        return None
    if ".." in pattern.split("/"):
        return None
    norm = posixpath.normpath(pattern)
    if norm in ("", ".", "..") or norm.startswith("../") or "/../" in norm:
        return None
    if is_protected_relpath(norm):
        return None
    parts = norm.split("/")
    if any(ch in parts[0] for ch in GLOB_CHARS):
        return None
    return norm


def matches_yeet_pattern(rel: str, pattern: str) -> bool:
    rel_l = rel.lower()
    pat_l = pattern.lower()
    if pat_l.endswith("/*"):
        prefix = pat_l[:-1]
        if not any(ch in prefix for ch in GLOB_CHARS):
            return rel_l.startswith(prefix)
    if any(ch in pat_l for ch in GLOB_CHARS):
        return fnmatch.fnmatchcase(rel_l, pat_l)
    return rel_l == pat_l


def yeet_obsolete_files(
    pl_dir: str,
    yeet_patterns: Iterable[str],
    manifest_paths_lower: Set[str],
) -> int:
    if os.path.islink(pl_dir):
        raise ValueError(f"Refusing symlinked Plutonium directory: {pl_dir}")
    required_bins = ("bin/plutonium-launcher-win32.exe", "bin/plutonium-bootstrapper-win32.exe")
    if not all(b in manifest_paths_lower for b in required_bins):
        return 0
    pl_root_real = os.path.realpath(pl_dir)
    valid_patterns: List[str] = []
    seen_patterns: Set[str] = set()
    for raw_pat in yeet_patterns:
        pat = validate_yeet_pattern(raw_pat)
        if pat is not None and pat.lower() not in seen_patterns:
            seen_patterns.add(pat.lower())
            valid_patterns.append(pat)

    if not valid_patterns:
        return 0

    candidates: Dict[str, str] = {}
    for pat in valid_patterns:
        parts = pat.split("/")
        first_glob = next(
            (idx for idx, part in enumerate(parts) if any(ch in part for ch in GLOB_CHARS)),
            None,
        )
        if first_glob is None:
            if pat.lower() in manifest_paths_lower or is_protected_relpath(pat):
                continue
            if has_symlink_component(pl_dir, parts):
                continue
            full = os.path.join(pl_dir, *parts)
            if not os.path.isfile(full) or os.path.islink(full):
                continue
            if not is_within_root(os.path.realpath(full), pl_root_real, allow_equal=False):
                continue
            candidates[pat.lower()] = full
            continue

        static_parts = parts[:first_glob]
        if has_symlink_component(pl_dir, static_parts):
            continue
        walk_root = os.path.join(pl_dir, *static_parts)
        if not os.path.isdir(walk_root) or os.path.islink(walk_root):
            continue
        if not is_within_root(os.path.realpath(walk_root), pl_root_real, allow_equal=False):
            continue

        for dirpath, dirnames, filenames in os.walk(walk_root, topdown=True, followlinks=False):
            dir_real = os.path.realpath(dirpath)
            if not is_within_root(dir_real, pl_root_real, allow_equal=False):
                dirnames[:] = []
                continue
            rel_dir_os = os.path.relpath(dirpath, pl_dir)
            rel_dir = "" if rel_dir_os == "." else rel_dir_os.replace(os.sep, "/")

            kept_dirs: List[str] = []
            for dname in dirnames:
                sub_full = os.path.join(dirpath, dname)
                if os.path.islink(sub_full):
                    continue
                sub_rel = posixpath.join(rel_dir, dname) if rel_dir else dname
                if is_protected_relpath(sub_rel):
                    continue
                if not is_within_root(os.path.realpath(sub_full), pl_root_real, allow_equal=False):
                    continue
                kept_dirs.append(dname)
            dirnames[:] = kept_dirs

            for fname in filenames:
                full = os.path.join(dirpath, fname)
                if os.path.islink(full):
                    continue
                rel = posixpath.join(rel_dir, fname) if rel_dir else fname
                if not matches_yeet_pattern(rel, pat):
                    continue
                if rel.lower() in manifest_paths_lower or is_protected_relpath(rel):
                    continue
                if not is_within_root(os.path.realpath(full), pl_root_real, allow_equal=False):
                    continue
                candidates[rel.lower()] = full

    removed = 0
    touched_dirs: Set[str] = set()
    for full in candidates.values():
        try:
            if os.path.islink(full):
                continue
            if not is_within_root(os.path.realpath(full), pl_root_real, allow_equal=False):
                continue
            os.unlink(full)
            removed += 1
            touched_dirs.add(os.path.dirname(full))
        except OSError:
            pass

    for start_dir in sorted(touched_dirs, key=lambda p: len(p.split(os.sep)), reverse=True):
        cur = start_dir
        while True:
            if os.path.islink(cur):
                break
            cur_real = os.path.realpath(cur)
            if not is_within_root(cur_real, pl_root_real, allow_equal=False):
                break
            rel_cur = os.path.relpath(cur, pl_dir).replace(os.sep, "/")
            if is_protected_relpath(rel_cur):
                break
            try:
                os.rmdir(cur)
            except OSError:
                break
            cur = os.path.dirname(cur)

    return removed


def fetch_json(url: str, timeout: float, allow_loopback_http: bool = False) -> Dict:
    if not is_allowed_url(url, allow_loopback_http=allow_loopback_http):
        raise ValueError(f"Refusing untrusted manifest URL: {url}")
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    opener = _build_safe_opener(allow_loopback_http=allow_loopback_http)
    with opener.open(req, timeout=timeout) as resp:
        final_url = resp.geturl()
        if final_url and not is_allowed_url(final_url, allow_loopback_http=allow_loopback_http):
            raise ValueError(f"Refusing untrusted redirected manifest URL: {final_url}")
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
        if not isinstance(rev, int) or isinstance(rev, bool):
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


def fetch_manifests(
    manifest_url: str, timeout: float, allow_loopback_http: bool
) -> Tuple[int, str, List[Tuple[str, int, str, str]], List[str]]:
    prod = fetch_json(manifest_url, timeout=timeout, allow_loopback_http=allow_loopback_http)
    manifests = prod.get("manifests")
    top_base_url = prod.get("baseUrl")
    launch_target = prod.get("launchTarget") or "bin/plutonium-launcher-win32.exe"
    if not isinstance(manifests, list) or not manifests or not all(isinstance(u, str) and u for u in manifests):
        raise ValueError("Plutonium prod.json did not include valid manifest URLs")

    normalized_top_base: Optional[str] = None
    if top_base_url is not None and top_base_url != "":
        if not isinstance(top_base_url, str):
            raise ValueError("Plutonium prod.json included an invalid baseUrl")
        normalized_top_base = top_base_url if top_base_url.endswith("/") else top_base_url + "/"
        if not is_allowed_url(normalized_top_base, allow_loopback_http=allow_loopback_http):
            raise ValueError(f"Refusing untrusted Plutonium baseUrl: {normalized_top_base}")

    yeet_patterns: List[str] = []
    raw_prod_yeet = prod.get("yeet")
    if isinstance(raw_prod_yeet, list):
        yeet_patterns.extend(p for p in raw_prod_yeet if isinstance(p, str))

    total_rev = 0
    merged_by_key: Dict[str, Tuple[str, int, str, str]] = {}
    for m_url in manifests:
        info = fetch_json(m_url, timeout=timeout, allow_loopback_http=allow_loopback_http)
        m_rev = info.get("revision")
        if not isinstance(m_rev, int) or isinstance(m_rev, bool) or m_rev <= 0:
            raise ValueError(f"Plutonium manifest {m_url} did not include a valid revision")
        total_rev += m_rev

        m_base = info.get("baseUrl")
        if isinstance(m_base, str) and m_base:
            eff_base = m_base if m_base.endswith("/") else m_base + "/"
        elif normalized_top_base:
            eff_base = normalized_top_base
        else:
            raise ValueError(f"Plutonium manifest {m_url} did not include a valid baseUrl")
        if not is_allowed_url(eff_base, allow_loopback_http=allow_loopback_http):
            raise ValueError(f"Refusing untrusted Plutonium baseUrl: {eff_base}")

        raw_info_yeet = info.get("yeet")
        if isinstance(raw_info_yeet, list):
            yeet_patterns.extend(p for p in raw_info_yeet if isinstance(p, str))

        m_files = info.get("files")
        if not isinstance(m_files, list):
            raise ValueError(f"Plutonium manifest {m_url} did not include a file list")

        for entry in m_files:
            if not isinstance(entry, dict):
                raise ValueError(f"Malformed file entry in Plutonium manifest {m_url}")
            raw_name = entry.get("name")
            size = entry.get("size")
            digest = entry.get("hash")
            rel = validate_relpath(raw_name)
            if rel is None:
                continue
            if (
                not isinstance(size, int)
                or isinstance(size, bool)
                or size < 0
                or not isinstance(digest, str)
                or len(digest) != 40
                or not all(ch in HEX_CHARS for ch in digest)
            ):
                raise ValueError(f"Malformed metadata for {rel} in Plutonium manifest {m_url}")
            digest_lower = digest.lower()
            merged_by_key[rel.lower()] = (rel, size, digest_lower, eff_base + digest_lower)

    merged_files = list(merged_by_key.values())
    if not merged_files:
        raise ValueError("Plutonium manifests did not include any valid files")
    return total_rev, launch_target, merged_files, yeet_patterns


def download_to_staged_temp(
    url: str,
    dest_path: str,
    expected_size: int,
    expected_sha1: str,
    timeout: float,
    allow_loopback_http: bool,
    pl_dir: Optional[str] = None,
) -> Tuple[str, int]:
    if not is_allowed_url(url, allow_loopback_http=allow_loopback_http):
        raise ValueError(f"Refusing untrusted file URL: {url}")
    parent = os.path.dirname(dest_path)
    if pl_dir is not None:
        if os.path.islink(pl_dir):
            raise ValueError(f"Refusing symlinked Plutonium directory: {pl_dir}")
        pl_root_real = os.path.realpath(pl_dir)
        rel_parts = os.path.relpath(dest_path, pl_dir).split(os.sep)
        if has_symlink_component(pl_dir, rel_parts):
            raise ValueError(f"Refusing symlink path in Plutonium directory: {dest_path}")
        os.makedirs(parent, exist_ok=True)
        if not is_within_root(os.path.realpath(parent), pl_root_real, allow_equal=True):
            raise ValueError(f"Refusing destination outside Plutonium directory: {dest_path}")
    else:
        os.makedirs(parent, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(prefix=".plutonium-update.", dir=parent)
    try:
        h = hashlib.sha1()
        total = 0
        req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
        opener = _build_safe_opener(allow_loopback_http=allow_loopback_http)
        with opener.open(req, timeout=timeout) as resp, os.fdopen(fd, "wb") as out:
            fd = -1
            final_url = resp.geturl()
            if final_url and not is_allowed_url(final_url, allow_loopback_http=allow_loopback_http):
                raise ValueError(f"Refusing untrusted redirected file URL: {final_url}")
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
        mode = 0o755 if lower.endswith(".exe") else 0o644
        try:
            existing_mode = os.lstat(dest_path).st_mode
            if stat.S_ISREG(existing_mode) and (existing_mode & stat.S_IXUSR):
                mode |= 0o111
        except OSError:
            pass
        os.chmod(tmp_path, mode)
        return tmp_path, mode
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


def download_and_replace(
    url: str,
    dest_path: str,
    expected_size: int,
    expected_sha1: str,
    timeout: float,
    allow_loopback_http: bool,
    pl_dir: Optional[str] = None,
) -> None:
    tmp_path, _ = download_to_staged_temp(
        url=url,
        dest_path=dest_path,
        expected_size=expected_size,
        expected_sha1=expected_sha1,
        timeout=timeout,
        allow_loopback_http=allow_loopback_http,
        pl_dir=pl_dir,
    )
    try:
        if pl_dir is not None:
            if os.path.islink(pl_dir):
                raise ValueError(f"Refusing symlinked Plutonium directory: {pl_dir}")
            rel_parts = os.path.relpath(dest_path, pl_dir).split(os.sep)
            if has_symlink_component(pl_dir, rel_parts):
                raise ValueError(f"Refusing symlink path in Plutonium directory: {dest_path}")
        os.replace(tmp_path, dest_path)
    except Exception:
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
    if os.path.islink(pl_dir) or not os.path.isdir(pl_dir):
        msg = f"Plutonium folder not found or is a symbolic link: {pl_dir}"
        if args.best_effort:
            warn(msg)
            return 0
        err(msg)
        return 1

    allow_loopback = bool(os.environ.get("SIL_PLUTONIUM_TEST_MANIFEST"))
    manifest_url = os.environ.get("SIL_PLUTONIUM_TEST_MANIFEST") or PROD_MANIFEST_URL
    local_rev, _ = read_local_info(pl_dir)

    try:
        remote_rev, launch_target, files, yeet_patterns = fetch_manifests(
            manifest_url, args.timeout, allow_loopback
        )
    except Exception as exc:
        msg = f"Could not check Plutonium updates ({exc})"
        if args.best_effort:
            warn(f"{msg}; starting the installed version.")
            return 0
        err(msg)
        return 1

    manifest_paths_lower = {rel.lower() for rel, _, _, _ in files}

    if args.check_only:
        if local_rev is None:
            step(f"Plutonium update available: r{remote_rev}")
        elif local_rev != remote_rev:
            step(f"Plutonium update available: r{local_rev} -> r{remote_rev}")
        else:
            step(f"Plutonium is up to date (r{remote_rev})")
        return 0

    if not args.verify and local_rev == remote_rev and binaries_present(pl_dir):
        removed = yeet_obsolete_files(pl_dir, yeet_patterns, manifest_paths_lower)
        if removed > 0:
            step(f"Cleaned {removed} obsolete Plutonium file(s)")
        if not args.quiet_up_to_date:
            step(f"Plutonium is up to date (r{remote_rev})")
        return 0

    # Reject file/directory prefix conflicts within the manifest before touching disk.
    manifest_dir_prefixes: Set[str] = set()
    for rel, _, _, _ in files:
        parts = rel.lower().split("/")
        for depth in range(1, len(parts)):
            manifest_dir_prefixes.add("/".join(parts[:depth]))
    for rel, _, _, _ in files:
        if rel.lower() in manifest_dir_prefixes:
            msg = f"Plutonium manifest contains file/directory path conflict: {rel}"
            if args.best_effort:
                warn(f"{msg}; continuing with installed version.")
                return 0
            err(msg)
            return 1

    pending: List[Tuple[str, int, str, str]] = []
    for rel, size, digest, url in files:
        dest = os.path.join(pl_dir, *rel.split("/"))
        rel_parts = rel.split("/")
        if has_symlink_component(pl_dir, rel_parts):
            msg = f"Refusing symlink path in Plutonium directory: {dest}"
            if args.best_effort:
                warn(f"{msg}; continuing with installed version.")
                return 0
            err(msg)
            return 1
        if os.path.lexists(dest) and not os.path.isfile(dest):
            msg = f"Refusing to replace existing non-regular path in Plutonium directory: {rel}"
            if args.best_effort:
                warn(f"{msg}; continuing with installed version.")
                return 0
            err(msg)
            return 1
        needs = False
        if not os.path.isfile(dest) or os.path.islink(dest):
            needs = True
        else:
            try:
                if os.path.getsize(dest) != size:
                    needs = True
                elif sha1_file(dest).lower() != digest:
                    needs = True
            except OSError:
                needs = True
        if needs:
            pending.append((rel, size, digest, url))

    if not pending:
        removed = yeet_obsolete_files(pl_dir, yeet_patterns, manifest_paths_lower)
        write_local_info(pl_dir, remote_rev, launch_target)
        if removed > 0:
            step(f"Cleaned {removed} obsolete Plutonium file(s)")
        if not args.quiet_up_to_date:
            step(f"Plutonium is up to date (r{remote_rev})")
        return 0

    total_bytes = sum(item[1] for item in pending)
    total_mb = total_bytes / (1024 * 1024)
    if local_rev is not None and local_rev != remote_rev:
        step(f"Updating Plutonium r{local_rev} → r{remote_rev} ({len(pending)} files, {total_mb:.1f} MB)")
    else:
        step(f"Updating Plutonium to r{remote_rev} ({len(pending)} files, {total_mb:.1f} MB)")

    # Stage and verify ALL pending files before committing ANY replacement so
    # an interrupted or failed update never leaves a mixed-revision install.
    staged: List[Tuple[str, str, str, int]] = []  # (rel, dest, tmp_path, size)
    done_bytes = 0
    try:
        for idx, (rel, size, digest, url) in enumerate(pending, start=1):
            dest = os.path.join(pl_dir, *rel.split("/"))
            step(f"Updating Plutonium r{remote_rev} ({idx}/{len(pending)}): {os.path.basename(rel)}")
            tmp_path, _ = download_to_staged_temp(
                url=url,
                dest_path=dest,
                expected_size=size,
                expected_sha1=digest,
                timeout=max(args.timeout, 30.0),
                allow_loopback_http=allow_loopback,
                pl_dir=pl_dir,
            )
            staged.append((rel, dest, tmp_path, size))
            done_bytes += size
    except Exception as exc:
        for _, _, tmp_path, _ in staged:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
        msg = f"Failed to stage Plutonium update ({exc})"
        if args.best_effort:
            warn(f"{msg}; continuing with installed version.")
            return 0
        err(msg)
        return 1

    # Commit staged files atomically with rollback copies on unexpected OS errors.
    backups: List[Tuple[str, Optional[str]]] = []
    try:
        if os.path.islink(pl_dir):
            raise ValueError(f"Refusing symlinked Plutonium directory: {pl_dir}")
        for rel, dest, tmp_path, _ in staged:
            rel_parts = os.path.relpath(dest, pl_dir).split(os.sep)
            if has_symlink_component(pl_dir, rel_parts):
                raise ValueError(f"Refusing symlink path in Plutonium directory: {dest}")
            bak_path: Optional[str] = None
            if os.path.lexists(dest):
                if os.path.islink(dest) or not os.path.isfile(dest):
                    raise ValueError(f"Refusing to replace non-regular path in Plutonium directory: {dest}")
                bak_fd, bak_path = tempfile.mkstemp(prefix=".plutonium-bak.", dir=os.path.dirname(dest))
                os.close(bak_fd)
                os.unlink(bak_path)
                os.replace(dest, bak_path)
            backups.append((dest, bak_path))
            os.replace(tmp_path, dest)
    except Exception as exc:
        for _, _, tmp_path, _ in staged:
            if os.path.exists(tmp_path):
                try:
                    os.unlink(tmp_path)
                except OSError:
                    pass
        for dest, bak_path in reversed(backups):
            try:
                if bak_path is not None and os.path.exists(bak_path):
                    os.replace(bak_path, dest)
                elif os.path.exists(dest):
                    os.unlink(dest)
            except OSError:
                pass
        msg = f"Failed to commit Plutonium update ({exc})"
        if args.best_effort:
            warn(f"{msg}; continuing with installed version.")
            return 0
        err(msg)
        return 1
    else:
        for _, bak_path in backups:
            if bak_path is not None and os.path.exists(bak_path):
                try:
                    os.unlink(bak_path)
                except OSError:
                    pass

    removed = yeet_obsolete_files(pl_dir, yeet_patterns, manifest_paths_lower)
    write_local_info(pl_dir, remote_rev, launch_target)
    if removed > 0:
        step(f"Cleaned {removed} obsolete Plutonium file(s)")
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
