#!/usr/bin/env python3
"""
Siliconium: Plutonium Modern Warfare 3 (IW5) Depot Downloader orchestrator.

Downloads the official 32-bit Modern Warfare 3 Dedicated Server files from Steam
(Depots 42682 and 42683 under App 42750, with fallback to App 42690) into a
Siliconium-owned staging subfolder (<dest>/.siliconium-mw3-stage/) using native
DepotDownloader v3.4.0, verifies 32-bit PE headers and manifest completeness,
then atomically merges only verified depot files into <dest>.

Privacy & lifecycle:
- Never passes any Steam username or account identifier in child process argv
  (authenticates exclusively via Steam mobile app QR code in one multi-depot
  session per attempt).
- Never forwards raw DepotDownloader output lines to stdout, stderr, or logs;
  emits only explicitly allowlisted structured MW3_EVENT|... lines and fixed
  generic error messages.
- Isolates DepotDownloader's HOME in an ephemeral 0700 private session folder
  under <cache_dir>/mw3-dl-sessions/, sweeps abandoned dirs from prior crashes
  on startup, supervises the entire child process group (SIGTERM/SIGINT/SIGHUP),
  and confirms process-group termination before removing temporary session data.
"""

from __future__ import annotations

import argparse
import atexit
import codecs
import ctypes
import hashlib
import json
import os
import pty
import re
import select
import shutil
import signal
import stat
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time
import zipfile

PRIMARY_APP_ID = "42750"
FALLBACK_APP_ID = "42690"

DEPOTS = [
    ("42682", "2661317971072643596", "Base Game Content", 8_458_000_000),
    ("42683", "1595601894688570808", "English Language Files", 7_784_000_000),
]
DEPOT_BY_ID = {d[0]: (idx, d[1], d[2], d[3]) for idx, d in enumerate(DEPOTS, start=1)}
EXPECTED_DEPOTS = {d[0]: d[1] for d in DEPOTS}

STAGE_DIR_NAME = ".siliconium-mw3-stage"
STATE_FILE = ".siliconium-iw5-depots.json"
SESSIONS_SUBDIR = "mw3-dl-sessions"
HEADROOM_BYTES = 2 * 1024 * 1024 * 1024  # 2 GiB safety margin

MANIFEST_PAYLOAD_MAGIC = 0x71F617D0
MANIFEST_METADATA_MAGIC = 0x1F4812BE
MANIFEST_SIGNATURE_MAGIC = 0x1B81B817
MANIFEST_EOF_MAGIC = 0x32C415AB

IMAGE_FILE_MACHINE_I386 = 0x014C
IMAGE_NT_OPTIONAL_HDR32_MAGIC = 0x010B
FORBIDDEN_X64_FILES = ("bink2w64.dll", "steam_api64.dll", "iw5mp_server.exe")
FASTFILE_MAGICS = (b"IWffu100", b"IWff0100")

ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[a-zA-Z]")
PCT_RE = re.compile(r"^\s*(\d+(?:\.\d+)?)%\s+(.+?)\s*$")
QR_URL_RE = re.compile(r"(https://s\.team/q/[A-Za-z0-9_./?=&%-]+)")
PROC_DEPOT_RE = re.compile(r"Processing depot (\d+)\b")
DL_DEPOT_RE = re.compile(r"Downloading depot (\d+)\b")
DONE_DEPOT_RE = re.compile(r"Depot (\d+) - Downloaded (\d+) bytes \((\d+) bytes uncompressed\)")
TOTAL_DL_RE = re.compile(r"Total downloaded:\s*(\d+)\s+bytes\s+\((\d+)\s+bytes uncompressed\)\s+from\s+(\d+)\s+depots")
PREALLOC_RE = re.compile(r"^Pre-allocating\s+(.+?)\s*$")
VALIDATE_RE = re.compile(r"^Validating\s+(.+?)\s*$")
UNRECOGNIZED_PROMPT_RE = re.compile(r"(?:enter\s+.*|username|password|code|token|passphrase|confirm).*[:?]\s*$", re.IGNORECASE)

EMIT_LOCK = threading.Lock()
ACTIVE_PROC: subprocess.Popen | None = None
ACTIVE_SESSION_DIR: str | None = None
ACTIVE_STAGE_DIR: str | None = None
ACTIVE_DONE_DEPOTS: dict[str, str] | None = None
TEARDOWN_IN_PROGRESS = False
_LIBSYSTEM = None


class _CancelledBySignal(BaseException):
    def __init__(self, signum: int):
        super().__init__(f"signal {signum}")
        self.signum = signum


def emit(line: str) -> None:
    with EMIT_LOCK:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()


def _get_libsystem():
    global _LIBSYSTEM
    if _LIBSYSTEM is None:
        _LIBSYSTEM = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
    return _LIBSYSTEM


# ---------------------------------------------------------------------------
# Process-group supervision & ephemeral 0700 session lifecycle (H7)
# ---------------------------------------------------------------------------


def _pgid_alive(pgid: int) -> bool:
    if pgid <= 0:
        return False
    try:
        os.killpg(pgid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False


def terminate_process_group(proc: subprocess.Popen | None, grace_sec: float = 3.0) -> None:
    """Terminate child and its entire process group; wait until confirmed gone."""
    if proc is None:
        return
    pgid = proc.pid
    if proc.poll() is None or _pgid_alive(pgid):
        try:
            os.killpg(pgid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        except OSError:
            try:
                proc.terminate()
            except OSError:
                pass

        deadline = time.monotonic() + max(0.2, grace_sec)
        while time.monotonic() < deadline:
            if proc.poll() is not None and not _pgid_alive(pgid):
                break
            time.sleep(0.05)

        if proc.poll() is None or _pgid_alive(pgid):
            try:
                os.killpg(pgid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            except OSError:
                try:
                    proc.kill()
                except OSError:
                    pass
            kill_deadline = time.monotonic() + 2.0
            while time.monotonic() < kill_deadline:
                if proc.poll() is not None and not _pgid_alive(pgid):
                    break
                time.sleep(0.05)
    try:
        proc.wait(timeout=1.0)
    except Exception:
        pass


def _force_remove_tree(path: str) -> bool:
    """Remove a directory tree, fixing read-only permissions if needed. Returns True if gone."""
    if not path or not os.path.lexists(path):
        return True

    def _on_error(func, target, _exc_info):
        try:
            parent = os.path.dirname(target)
            if parent and os.path.isdir(parent):
                os.chmod(parent, 0o700)
            if os.path.isdir(target) and not os.path.islink(target):
                os.chmod(target, 0o700)
            elif os.path.exists(target) and not os.path.islink(target):
                os.chmod(target, 0o600)
            func(target)
        except OSError:
            pass

    try:
        if os.path.islink(path) or not os.path.isdir(path):
            os.unlink(path)
        else:
            os.chmod(path, 0o700)
            shutil.rmtree(path, onerror=_on_error)
    except OSError:
        pass
    return not os.path.lexists(path)


def cleanup_session_dir() -> bool:
    global ACTIVE_SESSION_DIR
    sdir = ACTIVE_SESSION_DIR
    ACTIVE_SESSION_DIR = None
    if not sdir or not os.path.lexists(sdir):
        return True
    ok = _force_remove_tree(sdir)
    if not ok:
        emit("==> Warning: could not remove temporary Steam session folder; it will be retried on next start.")
    return ok


def _pid_is_mw3_orchestrator(pid: int) -> bool:
    if pid <= 0:
        return False
    if pid == os.getpid():
        return True
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False
    try:
        out = subprocess.check_output(
            ["/bin/ps", "-p", str(pid), "-o", "command="],
            text=True,
            stderr=subprocess.DEVNULL,
            timeout=3,
        ).strip()
        return "mw3-depot.py" in out
    except Exception:
        # Conservatively treat unreadable live PID as active so we never delete an active peer's dir.
        return True


def sweep_abandoned_sessions(cache_dir: str, sessions_root: str) -> int:
    """Remove abandoned private session directories left behind by SIGKILL or crashes."""
    removed = 0
    if sessions_root and os.path.isdir(sessions_root) and not os.path.islink(sessions_root):
        try:
            entries = os.listdir(sessions_root)
        except OSError:
            entries = []
        for name in entries:
            if not name.startswith("sess-"):
                continue
            full = os.path.join(sessions_root, name)
            owner_pid = 0
            m = re.match(r"^sess-(\d+)-", name)
            if m:
                owner_pid = int(m.group(1))
            if owner_pid == os.getpid():
                continue
            if owner_pid > 0 and _pid_is_mw3_orchestrator(owner_pid):
                continue
            if _force_remove_tree(full):
                removed += 1
            else:
                emit("==> Warning: could not clean up an abandoned temporary session folder.")

    # Also sweep legacy mw3-session-* dirs directly under cache_dir if no other mw3-depot.py is live.
    if cache_dir and os.path.isdir(cache_dir) and not os.path.islink(cache_dir):
        try:
            legacy = [n for n in os.listdir(cache_dir) if n.startswith("mw3-session-")]
        except OSError:
            legacy = []
        if legacy:
            other_live = False
            try:
                ps_out = subprocess.check_output(
                    ["/bin/ps", "-axww", "-o", "pid=,command="],
                    text=True,
                    stderr=subprocess.DEVNULL,
                    timeout=3,
                )
                my_pid = str(os.getpid())
                for ln in ps_out.splitlines():
                    parts = ln.strip().split(None, 1)
                    if len(parts) == 2 and parts[0] != my_pid and "mw3-depot.py" in parts[1]:
                        other_live = True
                        break
            except Exception:
                other_live = True
            if not other_live:
                for name in legacy:
                    if _force_remove_tree(os.path.join(cache_dir, name)):
                        removed += 1
    return removed


def _install_signal_handlers() -> None:
    def _on_signal(signum, _frame):
        global TEARDOWN_IN_PROGRESS
        if TEARDOWN_IN_PROGRESS:
            return
        TEARDOWN_IN_PROGRESS = True
        raise _CancelledBySignal(signum)

    signal.signal(signal.SIGTERM, _on_signal)
    signal.signal(signal.SIGINT, _on_signal)
    signal.signal(signal.SIGHUP, _on_signal)


atexit.register(cleanup_session_dir)


# ---------------------------------------------------------------------------
# Canonical destination validation & containment (H2)
# ---------------------------------------------------------------------------


def canonicalize_target_path(raw_path: str) -> str:
    """Resolve symlinks on all existing ancestors and normalize remaining components."""
    expanded = os.path.abspath(os.path.expanduser(raw_path))
    parts: list[str] = []
    cur = expanded
    while not os.path.lexists(cur):
        parent = os.path.dirname(cur)
        if parent == cur:
            break
        parts.append(os.path.basename(cur))
        cur = parent
    base = os.path.realpath(cur)
    for comp in reversed(parts):
        base = os.path.normpath(os.path.join(base, comp))
    return base


def _steam_library_common_paths(steam_prefix: str) -> list[str]:
    paths: list[str] = []
    if not steam_prefix:
        return paths
    real_pfx = canonicalize_target_path(steam_prefix)
    paths.append(real_pfx)
    steam_dir = os.path.join(steam_prefix, "drive_c", "Program Files (x86)", "Steam")
    paths.append(canonicalize_target_path(steam_dir))
    paths.append(canonicalize_target_path(os.path.join(steam_dir, "steamapps", "common")))

    # Also inspect libraryfolders.vdf for external/additional Steam library roots.
    dosdevices = os.path.join(steam_prefix, "dosdevices")
    for rel in ("config/libraryfolders.vdf", "steamapps/libraryfolders.vdf"):
        vdf_path = os.path.join(steam_dir, rel)
        if not os.path.isfile(vdf_path):
            continue
        try:
            text = open(vdf_path, "r", encoding="utf-8", errors="replace").read()
        except OSError:
            continue
        for m in re.finditer(r'"path"\s*"([^"]+)"', text, flags=re.IGNORECASE):
            win_p = m.group(1).replace("\\\\", "\\")
            if len(win_p) >= 2 and win_p[1] == ":":
                drv = win_p[0].lower() + ":"
                rest = win_p[2:].lstrip("\\").replace("\\", "/")
                dev_link = os.path.join(dosdevices, drv)
                if os.path.exists(dev_link):
                    mac_root = os.path.realpath(dev_link)
                    mac_lib = os.path.join(mac_root, rest) if rest else mac_root
                    paths.append(canonicalize_target_path(os.path.join(mac_lib, "steamapps", "common")))
    return paths


def _is_same_or_child_ci(candidate: str, root: str) -> bool:
    c = candidate.rstrip("/").lower()
    r = root.rstrip("/").lower()
    if not r:
        return c == ""
    return c == r or c.startswith(r + "/")


def validate_destination_dir(raw_path: str, steam_prefix: str = "") -> tuple[bool, str, str]:
    """
    Validate destination directory containment, symlinks, system paths, and steamapps/common.
    Returns (ok, canonical_path, error_message).
    """
    if not raw_path or not raw_path.strip():
        return False, "", "Choose a destination folder for Modern Warfare 3."

    raw_abs = os.path.abspath(os.path.expanduser(raw_path.strip()))
    # Reject symlinked target directly or non-directory file at target.
    if os.path.islink(raw_abs):
        return False, "", "Destination folder cannot be a symbolic link. Choose a real folder."
    if os.path.exists(raw_abs) and not os.path.isdir(raw_abs):
        return False, "", "Selected destination is a file, not a folder. Choose a folder."

    # Also reject if any path segment in an existing parent is a symlink escaping into a forbidden dir;
    # canonicalize_target_path resolves all symlinks so the real destination is checked below.
    real_target = canonicalize_target_path(raw_abs)
    low = real_target.rstrip("/").lower()

    if not low or low == "/":
        return False, "", "Choose a dedicated subfolder for Modern Warfare 3, not the root directory."

    # Reject home directory root itself.
    home_real = canonicalize_target_path(os.path.expanduser("~"))
    if low == home_real.rstrip("/").lower():
        return False, "", "Choose a dedicated subfolder for Modern Warfare 3, not your home folder root."

    # Reject macOS system directories (case-insensitive for APFS/HFS+).
    forbidden_exact_or_under = (
        "/system",
        "/library",
        "/applications",
        "/usr",
        "/bin",
        "/sbin",
        "/etc",
        "/private/etc",
        "/dev",
        "/cores",
        "/private/var/db",
        "/private/var/root",
        "/private/var/log",
        "/private/var/run",
        "/var/db",
        "/var/root",
        "/var/log",
        "/var/run",
    )
    for root in forbidden_exact_or_under:
        if _is_same_or_child_ci(real_target, root):
            return False, "", "Choose a user or external drive folder outside macOS system directories."

    # Reject bare /Volumes or bare mount root /Volumes/<DriveName>.
    if low == "/volumes":
        return False, "", "Choose a folder on a mounted drive, not /Volumes."
    if low.startswith("/volumes/"):
        vol_parts = [p for p in low.split("/") if p]
        if len(vol_parts) <= 2:
            return False, "", "Choose a subfolder on the external drive (for example, Call of Duty Modern Warfare 3)."

    # Reject ANY path inside ANY steamapps/common (any casing or symlink!).
    if "/steamapps/common/" in (low + "/") or low.endswith("/steamapps/common"):
        return False, "", (
            "Choose a folder outside Steam's steamapps/common directory so Steam "
            "cannot overwrite the 32-bit files with its 64-bit update."
        )

    # Reject ANY path inside Siliconium's Steam prefix or registered Steam library folders.
    for steam_root in _steam_library_common_paths(steam_prefix):
        if _is_same_or_child_ci(real_target, steam_root):
            return False, "", (
                "Choose a folder outside Steam's library folder so Steam "
                "cannot overwrite the 32-bit files."
            )

    # Reject mixing 32-bit IW5 files into an existing 64-bit MW3 folder.
    if os.path.isdir(real_target):
        try:
            existing_lower = {name.lower() for name in os.listdir(real_target)}
        except OSError:
            return False, "", "Siliconium cannot inspect the selected destination folder. Check permissions and try again."
        for x64_name in FORBIDDEN_X64_FILES:
            if x64_name in existing_lower:
                return False, "", (
                    f"The selected folder contains Steam's 64-bit Modern Warfare 3 ({x64_name}). "
                    "Choose a separate folder for the 32-bit Plutonium files."
                )

    return True, real_target, ""


# ---------------------------------------------------------------------------
# Steam binary DepotManifest parser & real 32-bit PE / IW5 validation (M14)
# ---------------------------------------------------------------------------


def _read_varint(buf: bytes, pos: int) -> tuple[int, int]:
    val = 0
    shift = 0
    end = len(buf)
    while pos < end:
        b = buf[pos]
        pos += 1
        val |= (b & 0x7F) << shift
        if not (b & 0x80):
            return val, pos
        shift += 7
        if shift > 70:
            raise ValueError("varint overflow")
    raise ValueError("truncated varint")


def _skip_proto_field(buf: bytes, pos: int, wire_type: int) -> int:
    if wire_type == 0:
        _, pos = _read_varint(buf, pos)
        return pos
    if wire_type == 1:
        if pos + 8 > len(buf):
            raise ValueError("truncated fixed64")
        return pos + 8
    if wire_type == 2:
        ln, pos = _read_varint(buf, pos)
        if pos + ln > len(buf):
            raise ValueError("truncated length-delimited")
        return pos + ln
    if wire_type == 5:
        if pos + 4 > len(buf):
            raise ValueError("truncated fixed32")
        return pos + 4
    raise ValueError(f"unsupported wire type {wire_type}")


def _parse_file_mapping(buf: bytes) -> tuple[str, int, int] | None:
    pos = 0
    end = len(buf)
    filename = ""
    size = 0
    flags = 0
    while pos < end:
        tag, pos = _read_varint(buf, pos)
        fnum = tag >> 3
        wtype = tag & 7
        if fnum == 1 and wtype == 2:
            ln, pos = _read_varint(buf, pos)
            if pos + ln > end:
                raise ValueError("truncated filename")
            filename = buf[pos : pos + ln].decode("utf-8", errors="strict")
            pos += ln
        elif fnum == 2 and wtype == 0:
            size, pos = _read_varint(buf, pos)
        elif fnum == 3 and wtype == 0:
            flags, pos = _read_varint(buf, pos)
        else:
            pos = _skip_proto_field(buf, pos, wtype)
    if not filename:
        return None
    return filename, size, flags


def parse_steam_depot_manifest(manifest_path: str) -> tuple[int, int, list[tuple[str, int, int]], int] | None:
    """
    Parse a Steam DepotManifest binary file saved by DepotDownloader.
    Verifies companion .sha (SHA-1) if present.
    Returns (depot_id, manifest_gid, [(rel_path, size, flags), ...], compressed_size) or None.
    """
    if not manifest_path or not os.path.isfile(manifest_path) or os.path.islink(manifest_path):
        return None
    try:
        data = open(manifest_path, "rb").read()
    except OSError:
        return None

    sha_path = manifest_path + ".sha"
    if os.path.isfile(sha_path) and not os.path.islink(sha_path):
        try:
            expected_sha = open(sha_path, "rb").read()
            if expected_sha and hashlib.sha1(data).digest() != expected_sha:
                return None
        except OSError:
            return None

    pos = 0
    n = len(data)
    payload_bytes = None
    meta_bytes = None

    while pos + 4 <= n:
        magic = struct.unpack_from("<I", data, pos)[0]
        pos += 4
        if magic == MANIFEST_EOF_MAGIC:
            break
        if pos + 4 > n:
            return None
        length = struct.unpack_from("<I", data, pos)[0]
        pos += 4
        if pos + length > n:
            return None
        chunk = data[pos : pos + length]
        pos += length
        if magic == MANIFEST_PAYLOAD_MAGIC:
            payload_bytes = chunk
        elif magic == MANIFEST_METADATA_MAGIC:
            meta_bytes = chunk
        elif magic == MANIFEST_SIGNATURE_MAGIC:
            pass
        else:
            return None

    if payload_bytes is None or meta_bytes is None:
        return None

    # Parse ContentManifestMetadata
    meta_fields: dict[int, int] = {}
    try:
        mpos = 0
        while mpos < len(meta_bytes):
            tag, mpos = _read_varint(meta_bytes, mpos)
            fnum = tag >> 3
            wtype = tag & 7
            if wtype == 0:
                val, mpos = _read_varint(meta_bytes, mpos)
                meta_fields[fnum] = val
            else:
                mpos = _skip_proto_field(meta_bytes, mpos, wtype)
    except ValueError:
        return None

    depot_id = int(meta_fields.get(1, 0))
    manifest_gid = int(meta_fields.get(2, 0))
    compressed_size = int(meta_fields.get(6) or meta_fields.get(5) or 0)

    # Parse ContentManifestPayload
    files: list[tuple[str, int, int]] = []
    try:
        ppos = 0
        while ppos < len(payload_bytes):
            tag, ppos = _read_varint(payload_bytes, ppos)
            fnum = tag >> 3
            wtype = tag & 7
            if fnum == 1 and wtype == 2:
                ln, ppos = _read_varint(payload_bytes, ppos)
                if ppos + ln > len(payload_bytes):
                    return None
                entry = _parse_file_mapping(payload_bytes[ppos : ppos + ln])
                ppos += ln
                if entry is not None:
                    files.append(entry)
            else:
                ppos = _skip_proto_field(payload_bytes, ppos, wtype)
    except (ValueError, UnicodeDecodeError):
        return None

    return depot_id, manifest_gid, files, compressed_size


def read_manifest_compressed_size(stage_dir: str, depot_id: str, manifest_id: str) -> int:
    path = os.path.join(stage_dir, ".DepotDownloader", f"{depot_id}_{manifest_id}.manifest")
    parsed = parse_steam_depot_manifest(path)
    if parsed is None:
        return 0
    return parsed[3]


def _normalize_manifest_relpath(raw_name: str) -> str | None:
    rel = raw_name.replace("\\", "/").strip()
    while rel.startswith("./"):
        rel = rel[2:]
    if not rel or rel.startswith("/") or "\x00" in rel:
        return None
    parts = rel.split("/")
    if any(p in ("", ".", "..") for p in parts):
        return None
    return os.path.join(*parts)


def verify_depot_manifest_files(
    root_dir: str,
    manifest_dir: str,
    depot_id: str,
    manifest_id: str,
    overridden_paths: set[str] | None = None,
) -> tuple[bool, str]:
    """Verify a single depot manifest's integrity and confirm every file it lists is intact on disk."""
    mpath = os.path.join(manifest_dir, f"{depot_id}_{manifest_id}.manifest")
    parsed = parse_steam_depot_manifest(mpath)
    if parsed is None:
        return False, f"Depot {depot_id} manifest {manifest_id} is missing or corrupted."
    got_dep, got_man, files, _ = parsed
    if str(got_dep) != depot_id or str(got_man) != manifest_id:
        return False, f"Depot {depot_id} manifest metadata does not match expected pinned IDs."

    reg_files = []
    for raw_name, size, flags in files:
        if flags & 0x40:  # EDepotFileFlag.Directory
            continue
        if flags & 0x20:  # EDepotFileFlag.Symlink
            continue
        rel = _normalize_manifest_relpath(raw_name)
        if rel is None:
            return False, f"Depot {depot_id} manifest contains an invalid file path."
        reg_files.append((rel, size))

    if not reg_files:
        return False, f"Depot {depot_id} manifest contains no downloadable files."

    skip_set = overridden_paths or set()
    for rel, expected_size in reg_files:
        if rel.lower() in skip_set:
            continue
        full = os.path.join(root_dir, rel)
        try:
            st = os.lstat(full)
        except OSError:
            return False, f"Expected file {rel} from depot {depot_id} is missing."
        if not stat.S_ISREG(st.st_mode):
            return False, f"Expected file {rel} from depot {depot_id} is not a regular file."
        if st.st_size != expected_size:
            return False, f"File {rel} size mismatch (incomplete or truncated)."
        if expected_size >= 4096 and st.st_blocks == 0:
            return False, f"File {rel} is an unallocated sparse placeholder."
    return True, ""


def verify_all_manifests_complete(root_dir: str, manifest_dir: str) -> tuple[bool, str]:
    """Verify all pinned depot manifests (last-depot-wins for overlapping paths) match files on disk."""
    merged: dict[str, tuple[int, str]] = {}
    for depot_id, manifest_id, _, _ in DEPOTS:
        mpath = os.path.join(manifest_dir, f"{depot_id}_{manifest_id}.manifest")
        parsed = parse_steam_depot_manifest(mpath)
        if parsed is None:
            return False, f"Pinned manifest for depot {depot_id} is missing or corrupted."
        got_dep, got_man, files, _ = parsed
        if str(got_dep) != depot_id or str(got_man) != manifest_id:
            return False, f"Manifest metadata mismatch for depot {depot_id}."
        count = 0
        for raw_name, size, flags in files:
            if flags & 0x40 or flags & 0x20:
                continue
            rel = _normalize_manifest_relpath(raw_name)
            if rel is None:
                return False, f"Manifest for depot {depot_id} contains an unsafe file path."
            merged[rel.lower()] = (size, rel)
            count += 1
        if count == 0:
            return False, f"Manifest for depot {depot_id} listed no files."

    for _, (expected_size, rel) in merged.items():
        full = os.path.join(root_dir, rel)
        try:
            st = os.lstat(full)
        except OSError:
            return False, f"Required depot file {rel} is missing."
        if not stat.S_ISREG(st.st_mode):
            return False, f"Required depot file {rel} is not a regular file."
        if st.st_size != expected_size:
            return False, f"Required depot file {rel} is truncated or size-mismatched."
        if expected_size >= 4096 and st.st_blocks == 0:
            return False, f"Required depot file {rel} is an unpopulated sparse file."
    return True, ""


def verify_pe32_binary(path: str, min_size: int = 1024) -> tuple[bool, str]:
    """Validate a real 32-bit x86 Windows PE32 executable/DLL (rejects stubs & PE32+ 64-bit)."""
    try:
        st = os.lstat(path)
    except OSError:
        return False, "missing"
    if not stat.S_ISREG(st.st_mode):
        return False, "not a regular file"
    if st.st_size < min_size:
        return False, "truncated"
    if st.st_size >= 4096 and st.st_blocks == 0:
        return False, "sparse/unallocated"
    try:
        with open(path, "rb") as f:
            dos = f.read(64)
            if len(dos) < 64 or dos[:2] != b"MZ":
                return False, "missing DOS MZ header"
            e_lfanew = struct.unpack_from("<I", dos, 0x3C)[0]
            if e_lfanew < 0x40 or e_lfanew + 26 > st.st_size:
                return False, "invalid PE header offset"
            f.seek(e_lfanew)
            pe_hdr = f.read(26)
            if len(pe_hdr) < 26 or pe_hdr[:4] != b"PE\x00\x00":
                return False, "missing PE signature"
            machine = struct.unpack_from("<H", pe_hdr, 4)[0]
            opt_size = struct.unpack_from("<H", pe_hdr, 20)[0]
            opt_magic = struct.unpack_from("<H", pe_hdr, 24)[0]
            if machine != IMAGE_FILE_MACHINE_I386:
                return False, f"not 32-bit x86 PE (machine 0x{machine:04x})"
            if opt_size < 2 or opt_magic != IMAGE_NT_OPTIONAL_HDR32_MAGIC:
                return False, f"not 32-bit PE32 optional header (magic 0x{opt_magic:04x})"
    except OSError:
        return False, "unreadable"
    return True, ""


def _verify_iwd_archive(path: str) -> bool:
    """Verify .iwd is a non-sparse, structurally complete ZIP archive (reads EOCD/central dir)."""
    try:
        st = os.lstat(path)
    except OSError:
        return False
    if not stat.S_ISREG(st.st_mode) or st.st_size < 22:
        return False
    if st.st_size >= 4096 and st.st_blocks == 0:
        return False
    try:
        with zipfile.ZipFile(path, "r") as zf:
            return len(zf.infolist()) > 0
    except (zipfile.BadZipFile, OSError, RuntimeError):
        return False


def _verify_fastfile(path: str, min_size: int = 4096) -> bool:
    """Verify .ff has valid Call of Duty FastFile magic and realistic non-sparse size."""
    try:
        st = os.lstat(path)
    except OSError:
        return False
    if not stat.S_ISREG(st.st_mode) or st.st_size < min_size or st.st_blocks == 0:
        return False
    try:
        with open(path, "rb") as f:
            magic = f.read(8)
        return magic in FASTFILE_MAGICS
    except OSError:
        return False


def verify_iw5_folder(
    install_dir: str,
    manifest_dir: str | None = None,
    require_manifests: bool = False,
) -> tuple[bool, str]:
    """Validate a complete 32-bit MW3 folder for Plutonium IW5 (PE32 + archives + manifests)."""
    if not os.path.isdir(install_dir):
        return False, "Target folder does not exist."

    try:
        top_lower = {name.lower(): name for name in os.listdir(install_dir)}
    except OSError:
        return False, "Could not inspect destination folder."

    for forbidden in FORBIDDEN_X64_FILES:
        if forbidden in top_lower:
            return False, f"Detected 64-bit file ({top_lower[forbidden]}) instead of 32-bit Modern Warfare 3 files."

    for dll in ("mss32.dll", "binkw32.dll"):
        actual = top_lower.get(dll, dll)
        ok_pe, reason = verify_pe32_binary(os.path.join(install_dir, actual))
        if not ok_pe:
            return False, f"Required 32-bit library {dll} failed PE32 verification ({reason})."

    loc_name = top_lower.get("localization.txt", "localization.txt")
    loc_path = os.path.join(install_dir, loc_name)
    try:
        loc_st = os.lstat(loc_path)
        if not stat.S_ISREG(loc_st.st_mode) or loc_st.st_size < 3:
            return False, "Required file localization.txt is missing or empty."
        loc_text = open(loc_path, "r", encoding="utf-8", errors="replace").read(256).strip()
        if len(loc_text) < 3:
            return False, "Required file localization.txt is incomplete."
    except OSError:
        return False, "Required file localization.txt is missing or unreadable."

    main_dir = os.path.join(install_dir, top_lower.get("main", "main"))
    zone_dir = os.path.join(install_dir, top_lower.get("zone", "zone"))
    if not os.path.isdir(main_dir) or not os.path.isdir(zone_dir):
        return False, "Required main/ or zone/ directory is missing."

    has_iw = False
    has_localized = False
    try:
        for name in os.listdir(main_dir):
            low = name.lower()
            full = os.path.join(main_dir, name)
            if low.startswith("iw_") and low.endswith(".iwd") and _verify_iwd_archive(full):
                has_iw = True
            elif low.startswith("localized_english_iw") and low.endswith(".iwd") and _verify_iwd_archive(full):
                has_localized = True
    except OSError:
        return False, "Could not inspect main/ directory."

    if not has_iw:
        return False, "Base game archives (main/iw_*.iwd) are missing or corrupted."
    if not has_localized:
        return False, "English language archives (main/localized_english_iw*.iwd) are missing or corrupted."

    has_survival = False
    for root, _, files in os.walk(zone_dir):
        for name in files:
            low = name.lower()
            if low.startswith("so_survival_") and low.endswith(".ff"):
                if _verify_fastfile(os.path.join(root, name)):
                    has_survival = True
                    break
        if has_survival:
            break

    if not has_survival:
        return False, "Required Modern Warfare 3 Survival maps (zone/**/so_survival_*.ff) are missing or corrupted."

    if require_manifests:
        mdir = manifest_dir or os.path.join(install_dir, ".DepotDownloader")
        ok_man, man_err = verify_all_manifests_complete(install_dir, mdir)
        if not ok_man:
            return False, man_err

    return True, ""


# ---------------------------------------------------------------------------
# Safe staging, ownership-scoped cleanup, telemetry, and atomic merge (H2/M13)
# ---------------------------------------------------------------------------


def shorten_safe_stage_relpath(raw_path: str, stage_dir: str, install_dir: str) -> str:
    """Extract only a clean relative file path inside stage_dir (never leaks personal/home paths)."""
    p = raw_path.strip().replace("\\", "/")
    candidates = []
    if stage_dir:
        candidates.append(os.path.abspath(stage_dir).rstrip("/") + "/")
        candidates.append(os.path.realpath(stage_dir).rstrip("/") + "/")
        candidates.append(stage_dir.rstrip("/") + "/")
    if install_dir:
        candidates.append(os.path.abspath(install_dir).rstrip("/") + "/")
        candidates.append(os.path.realpath(install_dir).rstrip("/") + "/")
        candidates.append(install_dir.rstrip("/") + "/")

    matched = False
    for prefix in candidates:
        if prefix and p.startswith(prefix):
            p = p[len(prefix) :]
            matched = True
            break
    if not matched:
        # Never expose unknown absolute paths; reduce to basename only.
        if p.startswith("/") or ":" in p.split("/", 1)[0]:
            p = os.path.basename(p)
    p = p.lstrip("/")
    if not p or ".." in p.split("/"):
        return ""
    if len(p) > 64:
        p = "..." + p[-60:]
    return p


def read_proc_disk_io(pid: int) -> tuple[int, int] | None:
    try:
        lib = _get_libsystem()
        buf = (ctypes.c_uint64 * 40)()
        rc = lib.proc_pid_rusage(ctypes.c_int(pid), ctypes.c_int(4), ctypes.byref(buf))
        if rc == 0:
            return int(buf[18]), int(buf[19])
    except Exception:
        pass
    return None


def read_proc_net_in(pid: int) -> int | None:
    try:
        out = subprocess.check_output(
            ["/usr/bin/nettop", "-P", "-L", "1", "-x", "-J", "bytes_in"],
            text=True,
            stderr=subprocess.DEVNULL,
            timeout=5,
        )
        needle = f".{pid},"
        for line in out.splitlines():
            if needle in line:
                parts = line.split(",")
                if len(parts) >= 2 and parts[1].strip().isdigit():
                    return int(parts[1].strip())
    except Exception:
        pass
    return None


def scan_allocated_bytes(root_dir: str) -> int:
    total = 0
    if not os.path.isdir(root_dir):
        return 0
    stack = [root_dir]
    while stack:
        cur = stack.pop()
        try:
            with os.scandir(cur) as it:
                for ent in it:
                    if ent.name == ".DepotDownloader":
                        continue
                    try:
                        if ent.is_dir(follow_symlinks=False):
                            stack.append(ent.path)
                        elif ent.is_file(follow_symlinks=False):
                            st = ent.stat(follow_symlinks=False)
                            alloc = st.st_blocks * 512
                            total += min(st.st_size, alloc) if alloc > 0 else 0
                    except OSError:
                        pass
        except OSError:
            pass
    return total


def parse_qr_block(lines: list[str]) -> tuple[int, int, str] | None:
    rows = []
    for raw in lines:
        s = ANSI_RE.sub("", raw).replace("\r", "").rstrip("\n")
        if "█" in s:
            rows.append(s)
    if len(rows) < 15:
        return None
    min_left = min(r.find("█") for r in rows)
    max_right = max(r.rfind("█") + 1 for r in rows)
    trimmed = [r[min_left:max_right] for r in rows]
    max_len = max_right - min_left
    if max_len % 2 == 1:
        max_len += 1
    w = max_len // 2
    h = len(trimmed)
    if w < 15 or h < 15:
        return None
    bits = []
    for r in trimmed:
        r = r.ljust(max_len, " ")
        for col in range(0, max_len, 2):
            cell = r[col : col + 2]
            bits.append("1" if "█" in cell else "0")
    return w, h, "".join(bits)


def load_state(stage_dir: str) -> dict:
    p = os.path.join(stage_dir, STATE_FILE)
    try:
        with open(p, "r", encoding="utf-8") as f:
            data = json.load(f)
            if isinstance(data, dict):
                return data
    except Exception:
        pass
    return {"depots": {}, "in_progress": [], "last_verify_failed": False}


def save_state(stage_dir: str, state: dict) -> None:
    os.makedirs(stage_dir, exist_ok=True)
    p = os.path.join(stage_dir, STATE_FILE)
    fd, tmp = tempfile.mkstemp(prefix=".sil-mw3-state-", dir=stage_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(state, f, indent=2, sort_keys=True)
        os.replace(tmp, p)
    finally:
        if os.path.exists(tmp):
            try:
                os.unlink(tmp)
            except OSError:
                pass


def build_download_queue(stage_dir: str, state: dict, revalidate: bool) -> list[tuple[str, str, str, int]]:
    """
    Determine which depots must be downloaded/verified.
    Always re-queues any depot marked in_progress, any depot after a failed final
    verification, or any depot whose staged manifest/files are missing or incomplete.
    """
    done_depots = state.get("depots", {})
    if not isinstance(done_depots, dict):
        done_depots = {}
    in_progress = set(state.get("in_progress", [])) if isinstance(state.get("in_progress"), list) else set()
    last_verify_failed = bool(state.get("last_verify_failed", False))
    manifest_dir = os.path.join(stage_dir, ".DepotDownloader")

    queue: list[tuple[str, str, str, int]] = []
    for item in DEPOTS:
        dep_id, man_id, _, _ = item
        if revalidate or last_verify_failed or (dep_id in in_progress):
            queue.append(item)
            continue
        if done_depots.get(dep_id) != man_id:
            queue.append(item)
            continue
        ok_dep, _ = verify_depot_manifest_files(stage_dir, manifest_dir, dep_id, man_id)
        if not ok_dep:
            queue.append(item)
    return queue


def cleanup_orphan_sparse_files(stage_dir: str, completed_depots: dict[str, str] | None = None) -> int:
    """
    Ownership-scoped cleanup: operates STRICTLY inside Siliconium's staging folder
    (<dest>/.siliconium-mw3-stage/). Never touches pre-existing user files or
    unrelated .DepotDownloader metadata in <dest>.
    """
    if not stage_dir or os.path.basename(stage_dir.rstrip("/")) != STAGE_DIR_NAME:
        return 0
    if not os.path.isdir(stage_dir) or os.path.islink(stage_dir):
        return 0

    removed = 0
    for root, dirs, files in os.walk(stage_dir):
        dirs[:] = [d for d in dirs if d != ".DepotDownloader"]
        for name in files:
            if name == STATE_FILE:
                continue
            p = os.path.join(root, name)
            try:
                st = os.lstat(p)
            except OSError:
                continue
            if not stat.S_ISREG(st.st_mode):
                continue
            if st.st_size >= 4096 and st.st_blocks == 0:
                try:
                    with open(p, "rb") as f:
                        head = f.read(64)
                    if head == b"\x00" * len(head):
                        os.unlink(p)
                        removed += 1
                except OSError:
                    pass

    if completed_depots is not None:
        dd_dir = os.path.join(stage_dir, ".DepotDownloader")
        if os.path.isdir(dd_dir) and not os.path.islink(dd_dir):
            try:
                for name in os.listdir(dd_dir):
                    m = re.match(r"^(\d+)_(\d+)\.manifest(?:\.sha)?$", name)
                    if not m:
                        continue
                    dep_id, man_id = m.group(1), m.group(2)
                    if dep_id in EXPECTED_DEPOTS and completed_depots.get(dep_id) != man_id:
                        try:
                            os.unlink(os.path.join(dd_dir, name))
                        except OSError:
                            pass
            except OSError:
                pass
    return removed


def merge_stage_to_install(stage_dir: str, install_dir: str) -> tuple[bool, str]:
    """
    Atomically move verified depot files from <dest>/.siliconium-mw3-stage/ into <dest>.
    Verifies every target path stays contained inside <dest> (rejecting symlink escapes)
    and never removes or modifies unrelated files or unrelated .DepotDownloader data in <dest>.
    """
    real_install = os.path.realpath(install_dir)
    if not os.path.isdir(real_install):
        return False, "Destination directory disappeared before merge."

    files_to_move: list[tuple[str, str]] = []
    for root, dirs, files in os.walk(stage_dir):
        rel_root = os.path.relpath(root, stage_dir)
        if rel_root == ".":
            dirs[:] = [d for d in dirs if d != ".DepotDownloader"]
        for name in files:
            if rel_root == "." and name == STATE_FILE:
                continue
            src = os.path.join(root, name)
            if os.path.islink(src):
                return False, f"Refusing to merge unexpected symbolic link ({name})."
            rel = name if rel_root == "." else os.path.join(rel_root, name)
            files_to_move.append((src, rel))

    if not files_to_move:
        return False, "Staging directory contained no verified files to merge."

    # Pre-validate containment on every destination directory and file BEFORE moving anything.
    for _, rel in files_to_move:
        parts = rel.split(os.sep)
        cur = real_install
        for comp in parts[:-1]:
            cur = os.path.join(cur, comp)
            if os.path.islink(cur):
                return False, f"Refusing to write through symbolic link inside destination ({comp})."
            if os.path.exists(cur) and not os.path.isdir(cur):
                return False, f"Destination path conflict: {comp} is a file, not a directory."
        dst = os.path.join(cur, parts[-1])
        if os.path.islink(dst):
            return False, f"Refusing to overwrite symbolic link inside destination ({rel})."
        if os.path.isdir(dst):
            return False, f"Destination path conflict: {rel} is an existing directory."

    try:
        for src, rel in files_to_move:
            dst = os.path.join(real_install, rel)
            dst_parent = os.path.dirname(dst)
            os.makedirs(dst_parent, exist_ok=True)
            real_parent = os.path.realpath(dst_parent)
            if not _is_same_or_child_ci(real_parent, real_install):
                return False, "Destination path escaped target directory via symlink."
            os.replace(src, dst)
    except OSError as exc:
        return False, f"Could not move verified files into destination ({exc.strerror or exc})."

    return True, ""


def check_free_space(install_dir: str, remaining_depots: list[tuple[str, str, str, int]]) -> tuple[bool, int, int]:
    """Return (ok, avail_bytes, required_bytes) for the destination volume."""
    env_override = os.environ.get("SIL_MW3_MIN_FREE_BYTES", "").strip()
    if env_override.isdigit():
        required = int(env_override)
    else:
        required = sum(est for _, _, _, est in remaining_depots) + HEADROOM_BYTES

    probe = os.path.abspath(install_dir)
    while not os.path.exists(probe):
        parent = os.path.dirname(probe)
        if parent == probe:
            break
        probe = parent
    st = os.statvfs(probe)
    avail = st.f_bavail * st.f_frsize
    return avail >= required, avail, required


# ---------------------------------------------------------------------------
# Strict settings.conf persistence & Plutonium config.json linking (M15)
# ---------------------------------------------------------------------------


def persist_iw5_setting(settings_path: str, install_dir: str) -> tuple[bool, str]:
    """
    Atomically set IW5_DIR=<install_dir> in Siliconium's settings.conf.
    Never falls back to an empty list when reading an existing settings.conf fails.
    """
    if not settings_path:
        return True, ""
    abs_path = os.path.abspath(settings_path)
    parent = os.path.dirname(abs_path)
    try:
        os.makedirs(parent, exist_ok=True)
    except OSError as exc:
        return False, f"could not prepare settings directory ({exc.strerror or exc})"

    existing_lines: list[str] = []
    mode = 0o644
    if os.path.lexists(abs_path):
        if os.path.islink(abs_path) or not os.path.isfile(abs_path):
            return False, "settings.conf is not a regular file; left untouched"
        try:
            st = os.lstat(abs_path)
            mode = stat.S_IMODE(st.st_mode)
            with open(abs_path, "r", encoding="utf-8", errors="surrogateescape") as f:
                existing_lines = [ln for ln in f.readlines() if not ln.startswith("IW5_DIR=")]
        except OSError as exc:
            return False, f"could not read existing settings.conf ({exc.strerror or exc}); left untouched"

    if existing_lines and not existing_lines[-1].endswith("\n"):
        existing_lines[-1] += "\n"
    existing_lines.append(f"IW5_DIR={install_dir}\n")

    tmp = ""
    try:
        fd, tmp = tempfile.mkstemp(prefix=".sil-settings-", dir=parent)
        os.chmod(tmp, mode)
        with os.fdopen(fd, "w", encoding="utf-8", errors="surrogateescape") as f:
            f.writelines(existing_lines)
        os.replace(tmp, abs_path)
    except OSError as exc:
        return False, f"could not write settings.conf ({exc.strerror or exc})"
    finally:
        if tmp and os.path.exists(tmp):
            try:
                os.unlink(tmp)
            except OSError:
                pass
    return True, ""


def link_plutonium_config(kit_dir: str, plutonium_root: str, install_dir: str) -> tuple[str, str]:
    """
    Update Plutonium config.json iw5Path when Plutonium is already set up.
    Returns (status, error_message) where status is 'linked', 'not_setup', or 'error'.
    """
    if not plutonium_root:
        return "not_setup", ""
    cfg = os.path.join(plutonium_root, "config.json")
    if not os.path.lexists(cfg):
        return "not_setup", ""
    if os.path.islink(cfg) or not os.path.isfile(cfg):
        return "error", "Plutonium config.json is not a regular file"

    pl_script = os.path.join(kit_dir, "tools", "plutonium-config.py") if kit_dir else ""
    if not pl_script or not os.path.isfile(pl_script):
        return "error", "plutonium-config.py helper is missing"

    win_path = install_dir
    winpath_sh = os.path.join(kit_dir, "tools", "winpath.sh")
    prefix_dir = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(plutonium_root)))))
    if os.path.isfile(winpath_sh) and os.path.isdir(prefix_dir):
        try:
            proc_wp = subprocess.run(
                ["/bin/bash", "-c", '. "$1" && sil_winpath "$2"', "_", winpath_sh, install_dir],
                env=dict(os.environ, WINEPREFIX=prefix_dir),
                text=True,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                timeout=10,
                check=False,
            )
            if proc_wp.returncode == 0 and proc_wp.stdout.strip():
                win_path = proc_wp.stdout.strip()
        except Exception:
            pass

    try:
        res = subprocess.run(
            ["/usr/bin/python3", "-I", pl_script, "link", cfg, "iw5", win_path],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=15,
            check=False,
        )
    except Exception as exc:
        return "error", f"failed to invoke plutonium-config.py ({exc})"

    if res.returncode != 0:
        return "error", f"plutonium-config.py exited with status {res.returncode} (config.json may be malformed or unwritable)"
    return "linked", ""


# ---------------------------------------------------------------------------
# Supervised multi-depot QR DepotDownloader runner (H5, H7, M16)
# ---------------------------------------------------------------------------


def run_depots_session(
    dd_bin: str,
    app_id: str,
    pending_depots: list[tuple[str, str, str, int]],
    prior_done_bytes: int,
    overall_est_total: int,
    stage_dir: str,
    install_dir: str,
    session_dir: str,
    validate: bool,
    max_downloads: int,
    state: dict,
    done_depots: dict[str, str],
    in_progress: set[str],
) -> tuple[bool, str, bool]:
    """
    Run one DepotDownloader v3.4.0 multi-depot invocation over a PTY using -qr.
    Never passes any -username in argv and never forwards raw child output lines.
    Returns (ok, generic_error_msg, app_unavail).
    """
    global ACTIVE_PROC

    if not pending_depots:
        return True, "", False

    depot_ids = [d[0] for d in pending_depots]
    manifest_ids = [d[1] for d in pending_depots]

    cmd = [
        dd_bin,
        "-app", app_id,
        "-depot", *depot_ids,
        "-manifest", *manifest_ids,
        "-os", "windows",
        "-dir", stage_dir,
        "-max-downloads", str(max_downloads),
        "-qr",
    ]
    if validate:
        cmd.append("-validate")

    env = os.environ.copy()
    env["HOME"] = session_dir
    env["CFFIXED_USER_HOME"] = session_dir
    env["XDG_DATA_HOME"] = session_dir
    env["XDG_CONFIG_HOME"] = session_dir
    env["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1"
    env["TERM"] = "dumb"

    auth_timeout_sec = float(os.environ.get("SIL_MW3_AUTH_TIMEOUT_SEC", "300"))
    inactivity_timeout_sec = float(os.environ.get("SIL_MW3_INACTIVITY_TIMEOUT_SEC", "180"))
    prompt_timeout_sec = float(os.environ.get("SIL_MW3_PROMPT_TIMEOUT_SEC", "15"))

    master, slave = pty.openpty()
    try:
        attrs = termios.tcgetattr(slave)
        attrs[3] &= ~termios.ECHO
        termios.tcsetattr(slave, termios.TCSANOW, attrs)
    except Exception:
        pass

    baseline_disk = scan_allocated_bytes(stage_dir)
    proc = subprocess.Popen(
        cmd,
        stdin=slave,
        stdout=slave,
        stderr=slave,
        cwd=session_dir,
        env=env,
        close_fds=True,
        start_new_session=True,
    )
    os.close(slave)
    ACTIVE_PROC = proc

    total_depots = len(DEPOTS)
    first_dep = pending_depots[0]
    active_depot_id = first_dep[0]
    active_depot_idx, _, active_depot_label, active_depot_est = DEPOT_BY_ID[active_depot_id]

    buf = ""
    utf8_dec = codecs.getincrementaldecoder("utf-8")(errors="replace")
    qr_collecting = False
    qr_lines: list[str] = []
    qr_last_line_time = 0.0
    auth_cleared = False
    app_unavail = False
    chunk_failed = False
    generic_error = ""
    last_pct = 0.0
    last_emit_t = 0.0
    stdin_fd = sys.stdin.fileno()
    stdin_open = True
    stop_telemetry = threading.Event()
    depot_bytes_done = [0]
    depot_total_bytes = [active_depot_est]
    phase_hint = ["connecting"]
    completed_in_run: set[str] = set()
    active_state = [active_depot_id, active_depot_idx, active_depot_label, prior_done_bytes]

    start_mono = time.monotonic()
    last_activity_mono = [start_mono]
    last_buf_change_mono = start_mono
    prev_disk_bytes = [0]

    def mark_activity() -> None:
        last_activity_mono[0] = time.monotonic()

    def telemetry_loop():
        prev_bytes = None
        prev_t = None
        ema_mbps = None
        prev_read = None
        prev_read_t = None
        while not stop_telemetry.wait(1.0):
            if proc.poll() is not None:
                break
            now = time.time()
            cur_dep_id = active_state[0]
            cur_man_id = EXPECTED_DEPOTS.get(cur_dep_id, "")
            mf_sz = read_manifest_compressed_size(stage_dir, cur_dep_id, cur_man_id)
            if mf_sz > 0:
                depot_total_bytes[0] = mf_sz
            net_b = read_proc_net_in(proc.pid)
            disk_delta = max(0, scan_allocated_bytes(stage_dir) - baseline_disk)
            cur_b = max(net_b or 0, disk_delta)

            if cur_b > prev_disk_bytes[0]:
                prev_disk_bytes[0] = cur_b
                mark_activity()

            if cur_b > 0:
                tot = depot_total_bytes[0]
                if tot > 0:
                    cur_b = min(cur_b, tot)
                depot_bytes_done[0] = cur_b
                inst_mbps = 0.0
                if prev_bytes is not None and prev_t is not None and now > prev_t:
                    inst_mbps = max(0.0, (cur_b - prev_bytes) / (now - prev_t) / (1024.0 * 1024.0))
                    ema_mbps = inst_mbps if ema_mbps is None else (0.6 * inst_mbps + 0.4 * ema_mbps)
                prev_bytes = cur_b
                prev_t = now
                mbps = ema_mbps if ema_mbps is not None else inst_mbps
                ov_done = active_state[3] + cur_b
                ov_total = max(overall_est_total, active_state[3] + tot)
                eta_sec = -1
                if mbps >= 0.05 and ov_total > ov_done:
                    eta_sec = int((ov_total - ov_done) / (mbps * 1024.0 * 1024.0))
                emit(
                    f"MW3_EVENT|SPEED|{mbps:.1f}|{cur_b}|{tot}|{ov_done}|{ov_total}|{eta_sec}|downloading"
                )
            else:
                io = read_proc_disk_io(proc.pid)
                if io is not None:
                    r_b, w_b = io
                    if prev_read is not None and r_b > prev_read:
                        mark_activity()
                    if phase_hint[0] == "validating" or (r_b > 32 * 1024 * 1024 and w_b < 8 * 1024 * 1024):
                        mbps = 0.0
                        if prev_read is not None and prev_read_t is not None and now > prev_read_t:
                            mbps = max(0.0, (r_b - prev_read) / (now - prev_read_t) / (1024.0 * 1024.0))
                        prev_read = r_b
                        prev_read_t = now
                        tot = depot_total_bytes[0]
                        emit(
                            f"MW3_EVENT|SPEED|{mbps:.1f}|{r_b}|{tot}|{active_state[3]}|{overall_est_total}|-1|validating"
                        )

    telemetry_thread = threading.Thread(target=telemetry_loop, daemon=True)
    telemetry_thread.start()

    def flush_qr_if_ready():
        nonlocal qr_collecting, qr_lines
        if qr_collecting and qr_lines:
            parsed = parse_qr_block(qr_lines)
            if parsed:
                w, h, bits = parsed
                emit(f"MW3_EVENT|QR|{w}|{h}|{bits}")
                emit("MW3_EVENT|STAGE|qr|Scan the QR code with the Steam mobile app to start downloading.")
            qr_collecting = False
            qr_lines = []

    def switch_active_depot(dep_id: str) -> None:
        nonlocal active_depot_id, active_depot_idx, active_depot_label, active_depot_est, last_pct
        if dep_id not in DEPOT_BY_ID:
            return
        idx, _, label, est = DEPOT_BY_ID[dep_id]
        if dep_id != active_depot_id:
            active_depot_id = dep_id
            active_depot_idx = idx
            active_depot_label = label
            active_depot_est = est
            last_pct = 0.0
            depot_bytes_done[0] = 0
            depot_total_bytes[0] = est
            active_state[0] = dep_id
            active_state[1] = idx
            active_state[2] = label

    def mark_auth_cleared() -> None:
        nonlocal auth_cleared
        if not auth_cleared:
            auth_cleared = True
            emit("MW3_EVENT|AUTH_OK")
            emit(f"MW3_EVENT|STAGE|downloading|Downloading Depot {active_depot_idx} of {total_depots}: {active_depot_label}")

    def process_line(raw_line: str, is_prompt: bool = False) -> bool:
        """
        Strict allowlist parser for DepotDownloader v3.4.0 output.
        Returns True if the run must abort immediately (e.g., unexpected interactive prompt).
        Never forwards raw child text to stdout, stderr, or logs.
        """
        nonlocal qr_collecting, qr_lines, qr_last_line_time, app_unavail, chunk_failed
        nonlocal generic_error, last_pct, last_emit_t

        clean = ANSI_RE.sub("", raw_line).rstrip("\r\n")
        stripped = clean.strip()
        if not stripped and not qr_collecting:
            return False

        if qr_collecting:
            if "█" in clean:
                qr_lines.append(clean)
                qr_last_line_time = time.time()
                return False
            elif stripped == "":
                if qr_lines and (time.time() - qr_last_line_time > 0.15):
                    flush_qr_if_ready()
                return False
            else:
                flush_qr_if_ready()

        # QR URL fallback (e.g. Steam challenge URL)
        qr_url_m = QR_URL_RE.search(stripped)
        if qr_url_m:
            emit(f"MW3_EVENT|QR_URL|{qr_url_m.group(1)}")
            emit("MW3_EVENT|STAGE|qr|Scan the QR code with the Steam mobile app to start downloading.")
            return False

        if "Use the Steam Mobile App to sign in with this QR code" in clean or "The QR code has changed" in clean:
            qr_collecting = True
            qr_lines = []
            qr_last_line_time = time.time()
            return False

        # Unexpected password prompt (should never occur in -qr mode; abort cleanly without echoing username)
        if "Enter account password for" in clean:
            generic_error = "Steam requested a password instead of QR sign-in. Retry and scan the QR code."
            return True

        if "Use the Steam Mobile App to confirm your sign in" in clean:
            emit("MW3_EVENT|AUTH_MOBILE|Approve the sign-in request in your Steam Mobile App")
            return False

        if (
            "Please enter your 2-factor auth code" in clean
            or "Please enter your 2 factor auth code" in clean
            or "Please enter the auth code sent to the email" in clean
            or "Please enter the authentication code sent to your email" in clean
        ):
            emit("MW3_EVENT|AUTH_CODE|Enter your Steam Guard code")
            return False

        # Recognize QR auth success WITHOUT forwarding the line (which contains the Steam username in v3.4.0!)
        if (
            "Success! Next time you can login with" in clean
            or "Got session token" in clean
            or "Using Steam3 suggested CellID" in clean
            or "licenses for account!" in clean
        ):
            mark_auth_cleared()
            return False

        # Depot transition markers
        m_proc = PROC_DEPOT_RE.search(clean)
        if m_proc:
            mark_auth_cleared()
            dep_id = m_proc.group(1)
            switch_active_depot(dep_id)
            overall = ((active_depot_idx - 1) / max(1, total_depots)) * 100.0
            emit(
                f"MW3_EVENT|PROGRESS|{active_depot_idx}|{total_depots}|{active_depot_id}|{active_depot_label}|{overall:.1f}|0.0|Preparing depot {active_depot_id}"
            )
            return False

        m_dl = DL_DEPOT_RE.search(clean)
        if m_dl:
            mark_auth_cleared()
            dep_id = m_dl.group(1)
            switch_active_depot(dep_id)
            phase_hint[0] = "downloading"
            emit(f"MW3_EVENT|STAGE|downloading|Downloading Depot {active_depot_idx} of {total_depots}: {active_depot_label}")
            overall = ((active_depot_idx - 1) + last_pct / 100.0) / max(1, total_depots) * 100.0
            emit(
                f"MW3_EVENT|PROGRESS|{active_depot_idx}|{total_depots}|{active_depot_id}|{active_depot_label}|{overall:.1f}|{last_pct:.1f}|Downloading depot {active_depot_id}"
            )
            return False

        m_done = DONE_DEPOT_RE.search(clean)
        if m_done:
            dep_id = m_done.group(1)
            if dep_id in EXPECTED_DEPOTS:
                switch_active_depot(dep_id)
                man_id = EXPECTED_DEPOTS[dep_id]
                manifest_dir = os.path.join(stage_dir, ".DepotDownloader")
                if os.path.isfile(os.path.join(manifest_dir, f"{dep_id}_{man_id}.manifest")):
                    completed_in_run.add(dep_id)
                    in_progress.discard(dep_id)
                    done_depots[dep_id] = man_id
                    state["in_progress"] = sorted(in_progress)
                    save_state(stage_dir, state)
                overall = (active_depot_idx / max(1, total_depots)) * 100.0
                emit(
                    f"MW3_EVENT|PROGRESS|{active_depot_idx}|{total_depots}|{active_depot_id}|{active_depot_label}|{overall:.1f}|100.0|Depot {dep_id} complete"
                )
            return False

        m_pre = PREALLOC_RE.match(stripped)
        if m_pre:
            mark_auth_cleared()
            phase_hint[0] = "allocating"
            rel = shorten_safe_stage_relpath(m_pre.group(1), stage_dir, install_dir)
            overall = ((active_depot_idx - 1) + last_pct / 100.0) / max(1, total_depots) * 100.0
            emit(
                f"MW3_EVENT|PROGRESS|{active_depot_idx}|{total_depots}|{active_depot_id}|{active_depot_label}|{overall:.1f}|{last_pct:.1f}|Pre-allocating {rel}"
            )
            return False

        m_val = VALIDATE_RE.match(stripped)
        if m_val:
            mark_auth_cleared()
            phase_hint[0] = "validating"
            rel = shorten_safe_stage_relpath(m_val.group(1), stage_dir, install_dir)
            overall = ((active_depot_idx - 1) + last_pct / 100.0) / max(1, total_depots) * 100.0
            emit(
                f"MW3_EVENT|PROGRESS|{active_depot_idx}|{total_depots}|{active_depot_id}|{active_depot_label}|{overall:.1f}|{last_pct:.1f}|Validating {rel}"
            )
            return False

        m_pct = PCT_RE.match(stripped)
        if m_pct:
            mark_auth_cleared()
            phase_hint[0] = "downloading"
            pct = float(m_pct.group(1))
            rel = shorten_safe_stage_relpath(m_pct.group(2), stage_dir, install_dir)
            last_pct = pct
            now = time.time()
            if now - last_emit_t >= 0.25 or pct >= 99.9:
                last_emit_t = now
                overall = ((active_depot_idx - 1) + pct / 100.0) / max(1, total_depots) * 100.0
                emit(
                    f"MW3_EVENT|PROGRESS|{active_depot_idx}|{total_depots}|{active_depot_id}|{active_depot_label}|{overall:.1f}|{pct:.1f}|{rel}"
                )
            return False

        if TOTAL_DL_RE.search(clean):
            return False

        # Classify known errors into FIXED generic Siliconium error messages (NEVER echo raw child text!)
        low = stripped.lower()
        if any(
            k in low
            for k in (
                "is not available from this account",
                "no valid depot key for",
                "unable to get license",
                "no license",
                "not licensed",
                "manifest not available",
                "missing public subsection",
            )
        ):
            app_unavail = True
            generic_error = (
                f"Steam did not grant access to Modern Warfare 3 depot {active_depot_id}. "
                "Make sure you are signed in to a regular Steam account."
            )
            return False

        if "ratelimitexceeded" in low:
            generic_error = "Too many Steam sign-in attempts. Wait a few minutes and try again."
            return False

        if any(
            k in low
            for k in (
                "access token was rejected",
                "invalidpassword",
                "accountlogondenied",
                "unable to login to steam3",
                "failed to authenticate with steam",
                "unable to get steam3 credentials",
                "could not connect to steam after",
                "initializeSteam failed".lower(),
            )
        ):
            generic_error = "Steam QR sign-in failed or was declined. Scan the QR code again to retry."
            return False

        if any(
            k in low
            for k in (
                "aborting.",
                "failed to find any server with chunk",
                "unable to download manifest",
                "was not completely downloaded",
                "download failed",
                "failed to resize file",
                "unable to create install directories",
            )
        ):
            chunk_failed = True
            generic_error = "Steam chunk download failed before completing. Check your connection and retry to resume."
            return False

        if is_prompt and UNRECOGNIZED_PROMPT_RE.search(stripped):
            generic_error = "Steam requested an unexpected interactive prompt. Retry with QR sign-in."
            return True

        # STRICT ALLOWLIST: drop EVERY other line silently so zero account names or paths ever leak.
        return False

    abort_early = False
    try:
        while True:
            now_mono = time.monotonic()
            if not auth_cleared and (now_mono - start_mono) >= auth_timeout_sec:
                generic_error = "Timed out waiting for Steam QR sign-in. Scan the QR code and try again."
                abort_early = True
                break
            if auth_cleared and (now_mono - last_activity_mono[0]) >= inactivity_timeout_sec:
                generic_error = "Download stalled with no progress from Steam. Check your connection and retry to resume."
                abort_early = True
                break

            watch = [master]
            if stdin_open:
                watch.append(stdin_fd)
            r, _, _ = select.select(watch, [], [], 0.2)

            if qr_collecting and qr_lines and (time.time() - qr_last_line_time > 0.35):
                flush_qr_if_ready()

            if stdin_open and stdin_fd in r:
                try:
                    user_in = os.read(stdin_fd, 1024)
                    if not user_in:
                        stdin_open = False
                    else:
                        os.write(master, user_in)
                        mark_activity()
                except OSError:
                    stdin_open = False

            if master in r:
                try:
                    chunk = os.read(master, 4096)
                except OSError:
                    chunk = b""
                if not chunk:
                    break
                mark_activity()
                last_buf_change_mono = time.monotonic()
                buf += utf8_dec.decode(chunk, final=False)
                while "\n" in buf:
                    line, buf = buf.split("\n", 1)
                    if process_line(line):
                        abort_early = True
                        break
                if abort_early:
                    break
                if buf and (
                    "Enter account password for" in buf
                    or "2-factor auth code" in buf
                    or "2 factor auth code" in buf
                    or "auth code sent to the email" in buf
                    or "authentication code sent to your email" in buf
                    or "confirm your sign in" in buf
                ):
                    if process_line(buf, is_prompt=True):
                        abort_early = True
                        break
                    buf = ""
            else:
                if buf.strip() and (time.monotonic() - last_buf_change_mono) >= prompt_timeout_sec:
                    if process_line(buf, is_prompt=True):
                        abort_early = True
                        break
                    buf = ""
                if proc.poll() is not None:
                    while select.select([master], [], [], 0.05)[0]:
                        try:
                            chunk = os.read(master, 4096)
                            if not chunk:
                                break
                            buf += utf8_dec.decode(chunk, final=False)
                        except OSError:
                            break
                    break

        if not abort_early:
            buf += utf8_dec.decode(b"", final=True)
            if buf.strip():
                process_line(buf)
            flush_qr_if_ready()
            rc = proc.wait()
        else:
            terminate_process_group(proc)
            rc = 124
    finally:
        stop_telemetry.set()
        telemetry_thread.join(timeout=1.5)
        terminate_process_group(proc)
        ACTIVE_PROC = None
        try:
            os.close(master)
        except OSError:
            pass

    if abort_early or chunk_failed:
        rc = rc or 1

    # Confirm every queued depot produced a valid manifest and complete files in stage_dir
    # (respecting last-depot-wins for any path shared across multiple depots).
    manifest_dir = os.path.join(stage_dir, ".DepotDownloader")
    if rc == 0 and not app_unavail:
        claimed_by_later: set[str] = set()
        check_order = list(reversed(pending_depots))
        verified_ids: list[tuple[str, str]] = []
        for dep_id, man_id, _, _ in check_order:
            ok_dep, dep_err = verify_depot_manifest_files(
                stage_dir, manifest_dir, dep_id, man_id, overridden_paths=claimed_by_later
            )
            if not ok_dep:
                generic_error = dep_err
                rc = 1
                break
            parsed = parse_steam_depot_manifest(os.path.join(manifest_dir, f"{dep_id}_{man_id}.manifest"))
            if parsed is not None:
                for raw_name, _, flags in parsed[2]:
                    if flags & 0x40 or flags & 0x20:
                        continue
                    rel = _normalize_manifest_relpath(raw_name)
                    if rel:
                        claimed_by_later.add(rel.lower())
            verified_ids.append((dep_id, man_id))
        if rc == 0:
            for dep_id, man_id in verified_ids:
                in_progress.discard(dep_id)
                done_depots[dep_id] = man_id
            state["in_progress"] = sorted(in_progress)
            save_state(stage_dir, state)

    if rc == 0 and not app_unavail:
        return True, "", False

    if not generic_error:
        generic_error = f"DepotDownloader exited with status {rc} while downloading Modern Warfare 3."
    return False, generic_error, app_unavail


# ---------------------------------------------------------------------------
# CLI entrypoint
# ---------------------------------------------------------------------------


def main() -> int:
    global ACTIVE_SESSION_DIR, ACTIVE_STAGE_DIR, ACTIVE_DONE_DEPOTS, TEARDOWN_IN_PROGRESS

    _install_signal_handlers()

    ap = argparse.ArgumentParser()
    ap.add_argument("--validate-dir", default="", help="Validate a target MW3 directory path and exit 0/1")
    ap.add_argument("--count-completed", default="", help="Count verified resumable depots in a target dir's stage")
    ap.add_argument("--dd", default="", help="Path to native DepotDownloader binary")
    ap.add_argument("--dir", default="", help="Unified target MW3 directory")
    ap.add_argument("--steam-prefix", default="", help="Path to Siliconium prefix-steam")
    ap.add_argument("--cache-dir", default="", help="Directory for private 0700 ephemeral session dirs")
    ap.add_argument("--settings", default="", help="Path to Siliconium settings.conf")
    ap.add_argument("--plutonium-root", default="", help="Path to Plutonium AppData folder")
    ap.add_argument("--kit", default="", help="Path to Siliconium kit directory")
    ap.add_argument("--qr", action="store_true", help="Sign in with Steam QR code (always used for zero argv leaks)")
    ap.add_argument("--revalidate", action="store_true", help="Re-verify and repair all depots")
    ap.add_argument("--max-downloads", type=int, default=16)
    args = ap.parse_args()

    if args.validate_dir:
        ok, _, err = validate_destination_dir(args.validate_dir, args.steam_prefix)
        if not ok:
            emit(f"ERROR: {err}")
            return 1
        return 0

    if args.count_completed:
        stage_dir = os.path.join(args.count_completed, STAGE_DIR_NAME)
        if not os.path.isdir(stage_dir):
            print(0)
            return 0
        st = load_state(stage_dir)
        if st.get("last_verify_failed"):
            print(0)
            return 0
        in_prog = set(st.get("in_progress", [])) if isinstance(st.get("in_progress"), list) else set()
        done_map = st.get("depots", {}) if isinstance(st.get("depots"), dict) else {}
        mdir = os.path.join(stage_dir, ".DepotDownloader")
        count = 0
        for dep_id, man_id in EXPECTED_DEPOTS.items():
            if dep_id in in_prog:
                continue
            if done_map.get(dep_id) == man_id:
                ok_dep, _ = verify_depot_manifest_files(stage_dir, mdir, dep_id, man_id)
                if ok_dep:
                    count += 1
        print(count)
        return 0

    if not args.dd or not args.dir:
        emit("ERROR: Missing --dd or --dir for Modern Warfare 3 download.")
        return 2

    ok_dir, install_dir, dir_err = validate_destination_dir(args.dir, args.steam_prefix)
    if not ok_dir:
        emit(f"ERROR: {dir_err}")
        return 1

    try:
        os.makedirs(install_dir, exist_ok=True)
        stage_dir = os.path.join(install_dir, STAGE_DIR_NAME)
        if os.path.islink(stage_dir):
            emit("ERROR: Staging directory cannot be a symbolic link.")
            return 1
        os.makedirs(stage_dir, exist_ok=True)
    except OSError as exc:
        emit(f"ERROR: Could not prepare destination folder ({exc.strerror or exc}).")
        return 1

    ACTIVE_STAGE_DIR = stage_dir
    state = load_state(stage_dir)
    done_depots = state.setdefault("depots", {})
    if not isinstance(done_depots, dict):
        done_depots = {}
        state["depots"] = done_depots
    ACTIVE_DONE_DEPOTS = done_depots

    queue = build_download_queue(stage_dir, state, revalidate=bool(args.revalidate))

    ok_space, avail_b, req_b = check_free_space(install_dir, queue)
    if not ok_space:
        avail_gb = avail_b / (1024.0 ** 3)
        req_gb = req_b / (1024.0 ** 3)
        emit(
            f"ERROR: Not enough free disk space on this drive ({avail_gb:.1f} GB available, "
            f"at least {req_gb:.1f} GB required for Modern Warfare 3). Free up space or choose an external drive."
        )
        return 1

    cache_base = args.cache_dir if args.cache_dir else tempfile.gettempdir()
    sessions_root = os.path.join(cache_base, SESSIONS_SUBDIR)
    try:
        os.makedirs(sessions_root, mode=0o700, exist_ok=True)
        os.chmod(sessions_root, 0o700)
    except OSError as exc:
        emit(f"ERROR: Could not prepare private temporary session directory ({exc.strerror or exc}).")
        return 1

    # Sweep any abandoned private session dirs left by a prior SIGKILL or power loss.
    sweep_abandoned_sessions(cache_base, sessions_root)

    try:
        session_dir = tempfile.mkdtemp(prefix=f"sess-{os.getpid()}-", dir=sessions_root)
        os.chmod(session_dir, 0o700)
        ACTIVE_SESSION_DIR = session_dir
    except OSError as exc:
        emit(f"ERROR: Could not create temporary session directory ({exc.strerror or exc}).")
        return 1

    try:
        total_depots = len(DEPOTS)
        overall_est_total = sum(est for _, _, _, est in DEPOTS)
        queued_ids = {q[0] for q in queue}
        completed_bytes = sum(est for dep_id, _, _, est in DEPOTS if dep_id not in queued_ids)

        # Emit completed status for already-staged depots on resume.
        for idx, (dep_id, _, label, _) in enumerate(DEPOTS, start=1):
            if dep_id not in queued_ids:
                overall = (idx / total_depots) * 100.0
                emit(
                    f"MW3_EVENT|PROGRESS|{idx}|{total_depots}|{dep_id}|{label}|{overall:.1f}|100.0|Already downloaded"
                )

        if queue:
            in_progress = set(state.get("in_progress", [])) if isinstance(state.get("in_progress"), list) else set()
            manifest_dir = os.path.join(stage_dir, ".DepotDownloader")
            need_validate = bool(args.revalidate) or bool(state.get("last_verify_failed")) or any(
                (dep_id in in_progress) or os.path.isfile(os.path.join(manifest_dir, f"{dep_id}_{man_id}.manifest"))
                for dep_id, man_id, _, _ in queue
            )
            for dep_id, _, _, _ in queue:
                in_progress.add(dep_id)
            state["in_progress"] = sorted(in_progress)
            state["last_verify_failed"] = False
            save_state(stage_dir, state)

            first_idx = DEPOT_BY_ID[queue[0][0]][0]
            emit("MW3_EVENT|STAGE|qr|Requesting Steam QR sign-in code...")
            emit(
                f"MW3_EVENT|PROGRESS|{first_idx}|{total_depots}|{queue[0][0]}|{queue[0][2]}|"
                f"{((first_idx - 1) / total_depots) * 100.0:.1f}|0.0|Connecting to Steam..."
            )

            app_id = PRIMARY_APP_ID
            tried_fallback_app = False

            while True:
                ok_dl, dl_err, app_unavail = run_depots_session(
                    dd_bin=args.dd,
                    app_id=app_id,
                    pending_depots=queue,
                    prior_done_bytes=completed_bytes,
                    overall_est_total=overall_est_total,
                    stage_dir=stage_dir,
                    install_dir=install_dir,
                    session_dir=session_dir,
                    validate=need_validate,
                    max_downloads=args.max_downloads,
                    state=state,
                    done_depots=done_depots,
                    in_progress=in_progress,
                )
                if ok_dl:
                    break

                if app_unavail and not tried_fallback_app and app_id == PRIMARY_APP_ID:
                    tried_fallback_app = True
                    app_id = FALLBACK_APP_ID
                    # Refresh remaining queue in case Depot 1 already completed before error
                    queue = build_download_queue(stage_dir, state, revalidate=bool(args.revalidate))
                    if not queue:
                        break
                    emit("==> Retrying Modern Warfare 3 download with fallback Steam app 42690...")
                    continue

                cleanup_orphan_sparse_files(stage_dir, done_depots)
                emit(f"ERROR: {dl_err}")
                return 1

        # 1. Verify staged 32-bit files + PE32 headers + pinned manifest completeness BEFORE touching <dest>
        emit("MW3_EVENT|STAGE|verifying|Verifying 32-bit Modern Warfare 3 files...")
        stage_manifest_dir = os.path.join(stage_dir, ".DepotDownloader")
        ok_stage_verify, stage_verify_err = verify_iw5_folder(
            stage_dir, manifest_dir=stage_manifest_dir, require_manifests=True
        )
        if not ok_stage_verify:
            # Invalidate completed markers so retry re-verifies/repairs instead of building an empty queue (M13).
            done_depots.clear()
            state["depots"] = done_depots
            state["in_progress"] = sorted(EXPECTED_DEPOTS.keys())
            state["last_verify_failed"] = True
            save_state(stage_dir, state)
            emit(f"ERROR: Downloaded files failed verification: {stage_verify_err}")
            return 1

        # 2. Atomically merge verified depot files from stage_dir into <dest> (preserving pre-existing unrelated files!)
        emit("MW3_EVENT|STAGE|verifying|Installing verified files into destination folder...")
        ok_merge, merge_err = merge_stage_to_install(stage_dir, install_dir)
        if not ok_merge:
            done_depots.clear()
            state["depots"] = done_depots
            state["last_verify_failed"] = True
            save_state(stage_dir, state)
            emit(f"ERROR: Could not finish installing verified files: {merge_err}")
            return 1

        # 3. Verify final merged destination against pinned manifests & PE32 rules
        ok_final, final_err = verify_iw5_folder(
            install_dir, manifest_dir=stage_manifest_dir, require_manifests=True
        )
        if not ok_final:
            done_depots.clear()
            state["depots"] = done_depots
            state["last_verify_failed"] = True
            save_state(stage_dir, state)
            emit(f"ERROR: Installed files failed final verification: {final_err}")
            return 1

        # 4. Remove ONLY Siliconium's owned staging folder (never touching pre-existing files or .DepotDownloader in <dest>)
        if not _force_remove_tree(stage_dir):
            emit("==> Warning: could not remove temporary MW3 staging folder.")

        # 5. Strictly persist IW5_DIR in settings.conf (aborting if existing settings.conf is unreadable)
        ok_set, set_err = persist_iw5_setting(args.settings, install_dir)
        if not ok_set:
            emit(
                "MW3_EVENT|STAGE|downloaded|"
                "Modern Warfare 3 files were downloaded and verified, but Siliconium settings.conf could not be updated."
            )
            emit(
                f"ERROR: Modern Warfare 3 files were downloaded and verified, but Siliconium could not save the folder path ({set_err})."
            )
            return 1

        # 6. Strictly link Plutonium config.json (reporting downloaded vs linked vs error separately)
        link_state, link_err = link_plutonium_config(args.kit, args.plutonium_root, install_dir)
        if link_state == "error":
            emit(
                "MW3_EVENT|STAGE|downloaded|"
                "Modern Warfare 3 files were downloaded and verified, but Plutonium config.json could not be updated."
            )
            emit(
                "ERROR: Modern Warfare 3 files were downloaded and verified, but Plutonium config.json could not be updated "
                f"({link_err}). Your existing Plutonium config was left untouched."
            )
            return 1

        if link_state == "linked":
            emit("MW3_EVENT|STAGE|done|Modern Warfare 3 is ready to play.")
            emit("MW3_EVENT|COMPLETE|linked")
        else:
            emit("MW3_EVENT|STAGE|done|Modern Warfare 3 files downloaded and verified. Complete Plutonium setup to play.")
            emit("MW3_EVENT|COMPLETE|downloaded")
        return 0

    except _CancelledBySignal as exc:
        TEARDOWN_IN_PROGRESS = True
        terminate_process_group(ACTIVE_PROC)
        if ACTIVE_STAGE_DIR:
            cleanup_orphan_sparse_files(ACTIVE_STAGE_DIR, ACTIVE_DONE_DEPOTS)
        cleanup_session_dir()
        return 128 + exc.signum
    finally:
        TEARDOWN_IN_PROGRESS = True
        terminate_process_group(ACTIVE_PROC)
        cleanup_session_dir()


if __name__ == "__main__":
    sys.exit(main())
