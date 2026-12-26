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
import errno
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
STAGE_OWNER_FILE = ".siliconium-mw3-owner"
ROLLBACK_DIR_NAME = ".rollback"
MERGE_JOURNAL_FILE = ".siliconium-mw3-merge-journal.json"
STATE_FILE = ".siliconium-iw5-depots.json"
STAGE_CONTROL_FILES = frozenset({STATE_FILE, STAGE_OWNER_FILE, MERGE_JOURNAL_FILE})
APPLEDOUBLE_MAGIC = b"\x00\x05\x16\x07"
APPLEDOUBLE_MAX_BYTES = 2 * 1024 * 1024  # generous cap for macOS AppleDouble xattr/resource sidecars
SESSIONS_SUBDIR = "mw3-dl-sessions"
SESSION_META_FILE = ".siliconium-session.json"
HEADROOM_BYTES = 2 * 1024 * 1024 * 1024  # 2 GiB max headroom
MIN_HEADROOM_BYTES = 256 * 1024 * 1024   # 256 MiB min headroom for incremental resume/merge

MANIFEST_PAYLOAD_MAGIC = 0x71F617D0
MANIFEST_METADATA_MAGIC = 0x1F4812BE
MANIFEST_SIGNATURE_MAGIC = 0x1B81B817
MANIFEST_EOF_MAGIC = 0x32C415AB

# SteamKit 3.2.0 EDepotFileFlag bitmask (pinned by DepotDownloader 3.4.0)
DEPOT_FILE_FLAG_EXECUTABLE = 0x20
DEPOT_FILE_FLAG_DIRECTORY = 0x40
DEPOT_FILE_FLAG_SYMLINK = 0x200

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
ACTIVE_INSTALL_DIR: str | None = None
ACTIVE_DONE_DEPOTS: dict[str, str] | None = None
ACTIVE_PROC_UNCONFIRMED = False
TEARDOWN_IN_PROGRESS = False
_SPAWN_GUARD_ACTIVE = False
_PENDING_SIGNAL: int | None = None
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
    except OSError as exc:
        return exc.errno != errno.ESRCH


def terminate_process_group(proc: subprocess.Popen | None, grace_sec: float = 2.5) -> bool:
    """
    Terminate child and its entire process group; return True ONLY when both
    proc.poll() is not None AND os.killpg(pgid, 0) raises ESRCH.
    """
    if proc is None:
        return True
    pgid = proc.pid

    def _confirmed_gone() -> bool:
        return (proc.poll() is not None) and (not _pgid_alive(pgid))

    if _confirmed_gone():
        return True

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
        if _confirmed_gone():
            return True
        time.sleep(0.05)

    if not _confirmed_gone():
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
            if _confirmed_gone():
                return True
            time.sleep(0.05)

    if proc.poll() is None:
        try:
            proc.wait(timeout=0.5)
        except Exception:
            pass

    return _confirmed_gone()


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


def _write_session_meta(
    session_dir: str,
    supervisor_pid: int,
    child_pgid: int = 0,
    child_exe: str = "",
    unconfirmed: bool = False,
) -> None:
    if not session_dir or not os.path.isdir(session_dir) or os.path.islink(session_dir):
        return
    meta_path = os.path.join(session_dir, SESSION_META_FILE)
    payload = {
        "version": 1,
        "supervisor_pid": int(supervisor_pid),
        "child_pgid": int(child_pgid),
        "child_exe": str(child_exe or ""),
        "unconfirmed": bool(unconfirmed),
    }
    try:
        _write_json_durable(meta_path, payload, mode=0o600)
    except OSError:
        pass


def _read_session_meta(session_dir: str) -> tuple[bool, dict | None]:
    """
    Read SESSION_META_FILE from session_dir without following symlinks.
    Returns (is_corrupt_or_unreadable, meta_dict_or_None).
    """
    meta_path = os.path.join(session_dir, SESSION_META_FILE)
    if not os.path.lexists(meta_path):
        return False, None
    try:
        st = os.lstat(meta_path)
    except OSError:
        return True, None
    if not stat.S_ISREG(st.st_mode):
        return True, None
    try:
        with open(meta_path, "r", encoding="utf-8") as f:
            data = json.load(f)
        if not isinstance(data, dict):
            return True, None
        return False, data
    except Exception:
        return True, None


def cleanup_session_dir() -> bool:
    global ACTIVE_SESSION_DIR, ACTIVE_PROC, ACTIVE_PROC_UNCONFIRMED
    sdir = ACTIVE_SESSION_DIR
    if not sdir or not os.path.lexists(sdir):
        ACTIVE_SESSION_DIR = None
        return True
    if ACTIVE_PROC_UNCONFIRMED:
        if ACTIVE_PROC is not None:
            _write_session_meta(sdir, os.getpid(), child_pgid=ACTIVE_PROC.pid, unconfirmed=True)
        return False
    if ACTIVE_PROC is not None:
        if not terminate_process_group(ACTIVE_PROC):
            ACTIVE_PROC_UNCONFIRMED = True
            _write_session_meta(sdir, os.getpid(), child_pgid=ACTIVE_PROC.pid, unconfirmed=True)
            emit(
                "ERROR: Could not confirm termination of DepotDownloader process group; "
                "preserving temporary Steam session folder to avoid racing a live process. "
                "Stop any remaining DepotDownloader process and retry."
            )
            return False
        _write_session_meta(sdir, os.getpid(), child_pgid=0, unconfirmed=False)
        ACTIVE_PROC = None
    ok = _force_remove_tree(sdir)
    if not ok:
        emit(
            "ERROR: Could not remove temporary Steam session folder; "
            "check permissions or retry so Siliconium can finish cleanup."
        )
        return False
    ACTIVE_SESSION_DIR = None
    return True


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
    except OSError as exc:
        return exc.errno != errno.ESRCH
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


def sweep_abandoned_sessions(cache_dir: str, sessions_root: str) -> tuple[int, list[str]]:
    """
    Remove abandoned private session directories left behind by SIGKILL or crashes.
    Checks BOTH supervisor PID AND persisted downloader process group (child_pgid)
    so a subsequent sweep never deletes a session whose downloader group is still alive.
    Returns (removed_count, error_messages) and surfaces every cleanup failure.
    """
    removed = 0
    errors: list[str] = []
    if sessions_root and os.path.isdir(sessions_root) and not os.path.islink(sessions_root):
        try:
            entries = os.listdir(sessions_root)
        except OSError as exc:
            msg = f"could not inspect abandoned Steam session directory ({exc.strerror or exc})"
            errors.append(msg)
            emit(f"==> Warning: {msg}.")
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

            meta_bad, meta = _read_session_meta(full)
            if meta_bad:
                msg = f"could not read Steam session metadata ({name}); preserving folder"
                errors.append(msg)
                emit(f"==> Warning: {msg}.")
                continue
            if meta is not None:
                sup_pid = meta.get("supervisor_pid", 0)
                if isinstance(sup_pid, int) and sup_pid > 0:
                    if sup_pid == os.getpid() or _pid_is_mw3_orchestrator(sup_pid):
                        continue
                child_pgid = meta.get("child_pgid", 0)
                if isinstance(child_pgid, int) and child_pgid > 0 and _pgid_alive(child_pgid):
                    msg = (
                        f"abandoned Steam session ({name}) still has a live downloader "
                        f"process group (pgid {child_pgid}); preserving folder"
                    )
                    errors.append(msg)
                    emit(f"==> Warning: {msg}.")
                    continue

            if _force_remove_tree(full):
                removed += 1
            else:
                msg = f"could not remove abandoned temporary Steam session folder ({name})"
                errors.append(msg)
                emit(f"==> Warning: {msg}.")

    # Also sweep legacy mw3-session-* dirs directly under cache_dir if no other mw3-depot.py is live.
    if cache_dir and os.path.isdir(cache_dir) and not os.path.islink(cache_dir):
        try:
            legacy = [n for n in os.listdir(cache_dir) if n.startswith("mw3-session-")]
        except OSError as exc:
            msg = f"could not inspect cache directory for legacy Steam sessions ({exc.strerror or exc})"
            errors.append(msg)
            emit(f"==> Warning: {msg}.")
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
                    else:
                        msg = f"could not remove legacy temporary Steam session folder ({name})"
                        errors.append(msg)
                        emit(f"==> Warning: {msg}.")
    return removed, errors


def _install_signal_handlers() -> None:
    def _on_signal(signum, _frame):
        global TEARDOWN_IN_PROGRESS, _PENDING_SIGNAL
        if TEARDOWN_IN_PROGRESS:
            return
        if _SPAWN_GUARD_ACTIVE:
            _PENDING_SIGNAL = signum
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


def _is_macos_root_symlink(path: str) -> bool:
    """Allow only macOS's standard /var -> private/var and /tmp -> private/tmp root symlinks."""
    if path not in ("/var", "/tmp"):
        return False
    try:
        target = os.readlink(path)
    except OSError:
        return False
    return (path == "/var" and target in ("private/var", "/private/var")) or (
        path == "/tmp" and target in ("private/tmp", "/private/tmp")
    )


def _find_symlink_ancestor(path: str) -> str | None:
    """Return the first non-system symlink component along path, or None."""
    abs_p = os.path.abspath(os.path.expanduser(path))
    parts = [p for p in abs_p.split("/") if p]
    cur = ""
    for comp in parts:
        cur = cur + "/" + comp
        if os.path.islink(cur) and not _is_macos_root_symlink(cur):
            return cur
    return None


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
    # Reject symlinked target directly, symlinked ancestors, or non-directory file at target.
    if os.path.islink(raw_abs):
        return False, "", "Destination folder cannot be a symbolic link. Choose a real folder."
    sym_anc = _find_symlink_ancestor(raw_abs)
    if sym_anc is not None:
        return False, "", "Destination folder cannot reside under a symbolic link. Choose a real folder."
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


def _parse_file_mapping(buf: bytes) -> tuple[str, int, int, bytes] | None:
    pos = 0
    end = len(buf)
    filename = ""
    size = 0
    flags = 0
    sha_content = b""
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
        elif fnum == 5 and wtype == 2:
            ln, pos = _read_varint(buf, pos)
            if pos + ln > end:
                raise ValueError("truncated sha_content")
            sha_content = buf[pos : pos + ln]
            if sha_content and len(sha_content) != 20:
                raise ValueError("invalid sha_content length")
            pos += ln
        else:
            pos = _skip_proto_field(buf, pos, wtype)
    if not filename:
        return None
    return filename, size, flags, sha_content


def parse_steam_depot_manifest(manifest_path: str) -> tuple[int, int, list[tuple[str, int, int, bytes]], int] | None:
    """
    Parse a Steam DepotManifest binary file saved by DepotDownloader v3.4.0.
    Strictly requires:
    - Present regular non-symlink companion .sha file containing the exact 20-byte SHA-1 digest.
    - Complete SteamKit 3.2.0 binary framing (PAYLOAD, METADATA, SIGNATURE, EOF magic at exact EOF).
    - Unencrypted filenames (filenames_encrypted == 0).
    Returns (depot_id, manifest_gid, [(rel_path, size, flags, sha1_bytes), ...], compressed_size) or None.
    """
    if not manifest_path:
        return None
    try:
        mst = os.lstat(manifest_path)
    except OSError:
        return None
    if not stat.S_ISREG(mst.st_mode) or mst.st_size == 0:
        return None
    try:
        with open(manifest_path, "rb") as f:
            data = f.read()
    except OSError:
        return None
    if not data:
        return None

    # Require present, non-symlink, exact 20-byte SHA-1 checksum companion (.sha).
    sha_path = manifest_path + ".sha"
    try:
        sst = os.lstat(sha_path)
    except OSError:
        return None
    if not stat.S_ISREG(sst.st_mode) or sst.st_size != 20:
        return None
    try:
        with open(sha_path, "rb") as sf:
            expected_sha = sf.read()
    except OSError:
        return None
    if len(expected_sha) != 20 or hashlib.sha1(data).digest() != expected_sha:
        return None

    pos = 0
    n = len(data)
    payload_bytes = None
    meta_bytes = None
    saw_signature = False
    saw_eof = False

    while pos + 4 <= n:
        magic = struct.unpack_from("<I", data, pos)[0]
        pos += 4
        if magic == MANIFEST_EOF_MAGIC:
            saw_eof = True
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
            if payload_bytes is not None:
                return None
            payload_bytes = chunk
        elif magic == MANIFEST_METADATA_MAGIC:
            if meta_bytes is not None:
                return None
            meta_bytes = chunk
        elif magic == MANIFEST_SIGNATURE_MAGIC:
            if saw_signature:
                return None
            saw_signature = True
        else:
            return None

    if payload_bytes is None or meta_bytes is None or not saw_signature or not saw_eof or pos != n:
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

    if meta_fields.get(4, 0) != 0:
        # filenames_encrypted must be 0
        return None

    depot_id = int(meta_fields.get(1, 0))
    manifest_gid = int(meta_fields.get(2, 0))
    compressed_size = int(meta_fields.get(6) or meta_fields.get(5) or 0)

    # Parse ContentManifestPayload
    files: list[tuple[str, int, int, bytes]] = []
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


def _sha1_file(path: str) -> bytes | None:
    h = hashlib.sha1()
    try:
        with open(path, "rb") as f:
            while True:
                chunk = f.read(1024 * 1024)
                if not chunk:
                    break
                h.update(chunk)
        return h.digest()
    except OSError:
        return None


def _verify_file_against_manifest_entry(
    root_dir: str,
    rel: str,
    expected_size: int,
    expected_sha: bytes,
    label_prefix: str,
    verify_hashes: bool = True,
) -> tuple[bool, str]:
    full = os.path.join(root_dir, rel)
    try:
        st = os.lstat(full)
    except OSError:
        return False, f"{label_prefix} {rel} is missing."
    if not stat.S_ISREG(st.st_mode):
        return False, f"{label_prefix} {rel} is not a regular file."
    if st.st_size != expected_size:
        return False, f"{label_prefix} {rel} size mismatch (incomplete or truncated)."
    if expected_size >= 4096 and st.st_blocks == 0:
        return False, f"{label_prefix} {rel} is an unallocated sparse placeholder."
    if verify_hashes:
        if expected_size > 0 and len(expected_sha) != 20:
            return False, f"{label_prefix} {rel} is missing a valid SHA-1 content hash in the manifest."
        if len(expected_sha) == 20:
            got_sha = _sha1_file(full)
            if got_sha is None:
                return False, f"{label_prefix} {rel} could not be read for SHA-1 verification."
            if got_sha != expected_sha:
                return False, f"{label_prefix} {rel} failed SHA-1 content integrity verification."
    return True, ""


def collect_manifest_inventory(
    manifest_dir: str,
    require_all: bool = True,
) -> tuple[bool, dict[str, tuple[str, int, bytes]], set[str], str]:
    """
    Build the exact pinned manifest inventory (last-depot-wins across 42682 + 42683).
    Skips only EDepotFileFlag.Directory (0x40) and EDepotFileFlag.Symlink (0x200).
    Includes EDepotFileFlag.Executable (0x20) and all regular files.
    Returns (ok, {rel_lower: (rel_path, size, sha1_bytes)}, allowed_dirs_lower, error_message).
    """
    merged: dict[str, tuple[str, int, bytes]] = {}
    allowed_dirs: set[str] = set()

    def _add_ancestors(rel_path: str, include_self: bool = False) -> None:
        parts = rel_path.split(os.sep)
        limit = len(parts) if include_self else len(parts) - 1
        cur = ""
        for comp in parts[:limit]:
            cur = comp if not cur else os.path.join(cur, comp)
            allowed_dirs.add(cur.lower())

    for depot_id, manifest_id, _, _ in DEPOTS:
        mpath = os.path.join(manifest_dir, f"{depot_id}_{manifest_id}.manifest")
        if not require_all and not os.path.lexists(mpath):
            continue
        parsed = parse_steam_depot_manifest(mpath)
        if parsed is None:
            return False, {}, set(), f"Pinned manifest for depot {depot_id} is missing or corrupted."
        got_dep, got_man, files, _ = parsed
        if str(got_dep) != depot_id or str(got_man) != manifest_id:
            return False, {}, set(), f"Manifest metadata mismatch for depot {depot_id}."
        count = 0
        for raw_name, size, flags, sha_content in files:
            if flags & DEPOT_FILE_FLAG_DIRECTORY:
                rel_d = _normalize_manifest_relpath(raw_name)
                if rel_d is None:
                    return False, {}, set(), f"Manifest for depot {depot_id} contains an unsafe directory path."
                _add_ancestors(rel_d, include_self=True)
                continue
            if flags & DEPOT_FILE_FLAG_SYMLINK:
                continue
            rel = _normalize_manifest_relpath(raw_name)
            if rel is None:
                return False, {}, set(), f"Manifest for depot {depot_id} contains an unsafe file path."
            if size > 0 and len(sha_content) != 20:
                return False, {}, set(), f"Manifest entry {rel} for depot {depot_id} is missing a SHA-1 content hash."
            merged[rel.lower()] = (rel, size, sha_content)
            _add_ancestors(rel, include_self=False)
            count += 1
        if count == 0:
            return False, {}, set(), f"Manifest for depot {depot_id} listed no files."

    return True, merged, allowed_dirs, ""


def verify_depot_manifest_files(
    root_dir: str,
    manifest_dir: str,
    depot_id: str,
    manifest_id: str,
    overridden_paths: set[str] | None = None,
    verify_hashes: bool = True,
) -> tuple[bool, str]:
    """Verify a single depot manifest's integrity and confirm every file it lists is intact on disk."""
    mpath = os.path.join(manifest_dir, f"{depot_id}_{manifest_id}.manifest")
    parsed = parse_steam_depot_manifest(mpath)
    if parsed is None:
        return False, f"Depot {depot_id} manifest {manifest_id} is missing or corrupted."
    got_dep, got_man, files, _ = parsed
    if str(got_dep) != depot_id or str(got_man) != manifest_id:
        return False, f"Depot {depot_id} manifest metadata does not match expected pinned IDs."

    reg_files: list[tuple[str, int, bytes]] = []
    for raw_name, size, flags, sha_content in files:
        if flags & DEPOT_FILE_FLAG_DIRECTORY:
            continue
        if flags & DEPOT_FILE_FLAG_SYMLINK:
            continue
        rel = _normalize_manifest_relpath(raw_name)
        if rel is None:
            return False, f"Depot {depot_id} manifest contains an invalid file path."
        reg_files.append((rel, size, sha_content))

    if not reg_files:
        return False, f"Depot {depot_id} manifest contains no downloadable files."

    skip_set = overridden_paths or set()
    for rel, expected_size, expected_sha in reg_files:
        if rel.lower() in skip_set:
            continue
        ok_f, err_f = _verify_file_against_manifest_entry(
            root_dir,
            rel,
            expected_size,
            expected_sha,
            f"Expected file (depot {depot_id})",
            verify_hashes=verify_hashes,
        )
        if not ok_f:
            return False, err_f
    return True, ""


def verify_all_manifests_complete(
    root_dir: str,
    manifest_dir: str,
    verify_hashes: bool = True,
) -> tuple[bool, str]:
    """Verify all pinned depot manifests (last-depot-wins for overlapping paths) match files on disk."""
    ok_inv, merged, _, inv_err = collect_manifest_inventory(manifest_dir, require_all=True)
    if not ok_inv:
        return False, inv_err

    for _, (rel, expected_size, expected_sha) in sorted(merged.items()):
        ok_f, err_f = _verify_file_against_manifest_entry(
            root_dir,
            rel,
            expected_size,
            expected_sha,
            "Required depot file",
            verify_hashes=verify_hashes,
        )
        if not ok_f:
            return False, err_f
    return True, ""


def verify_pe32_binary(path: str, min_size: int = 4096) -> tuple[bool, str]:
    """
    Validate a real 32-bit x86 Windows PE32 executable/DLL.
    Rejects small stubs, PE32+ 64-bit, zero sections, short optional headers,
    and out-of-bounds section headers.
    """
    try:
        st = os.lstat(path)
    except OSError:
        return False, "missing"
    if not stat.S_ISREG(st.st_mode):
        return False, "not a regular file"
    if st.st_size < min_size:
        return False, f"too small ({st.st_size} bytes, minimum {min_size})"
    if st.st_blocks == 0:
        return False, "sparse/unallocated"
    try:
        with open(path, "rb") as f:
            dos = f.read(64)
            if len(dos) < 64 or dos[:2] != b"MZ":
                return False, "missing DOS MZ header"
            e_lfanew = struct.unpack_from("<I", dos, 0x3C)[0]
            if e_lfanew < 0x40 or e_lfanew + 24 > st.st_size:
                return False, "invalid PE header offset"
            f.seek(e_lfanew)
            pe_hdr = f.read(24)
            if len(pe_hdr) < 24 or pe_hdr[:4] != b"PE\x00\x00":
                return False, "missing PE signature"
            machine = struct.unpack_from("<H", pe_hdr, 4)[0]
            num_sections = struct.unpack_from("<H", pe_hdr, 6)[0]
            opt_size = struct.unpack_from("<H", pe_hdr, 20)[0]
            if machine != IMAGE_FILE_MACHINE_I386:
                return False, f"not 32-bit x86 PE (machine 0x{machine:04x})"
            if num_sections < 1 or num_sections > 96:
                return False, f"invalid PE section count ({num_sections})"
            if opt_size < 96:
                return False, f"truncated PE32 optional header ({opt_size} bytes)"
            opt_off = e_lfanew + 24
            sec_off = opt_off + opt_size
            sec_table_size = num_sections * 40
            sec_table_end = sec_off + sec_table_size
            if sec_table_end > st.st_size:
                return False, "PE headers and section table extend past EOF"
            opt_buf = f.read(opt_size)
            if len(opt_buf) < opt_size:
                return False, "truncated PE32 optional header"
            opt_magic = struct.unpack_from("<H", opt_buf, 0)[0]
            if opt_magic != IMAGE_NT_OPTIONAL_HDR32_MAGIC:
                return False, f"not 32-bit PE32 optional header (magic 0x{opt_magic:04x})"
            size_of_image = struct.unpack_from("<I", opt_buf, 56)[0]
            size_of_headers = struct.unpack_from("<I", opt_buf, 60)[0]
            if size_of_headers < sec_table_end or size_of_headers > st.st_size:
                return False, "invalid PE32 SizeOfHeaders"
            if size_of_image < size_of_headers:
                return False, "invalid PE32 SizeOfImage"

            sec_buf = f.read(sec_table_size)
            if len(sec_buf) < sec_table_size:
                return False, "truncated PE32 section table"
            has_raw_data = False
            for idx in range(num_sections):
                off = idx * 40
                virt_size, _virt_addr, raw_size, raw_ptr = struct.unpack_from("<IIII", sec_buf, off + 8)
                if virt_size == 0 and raw_size == 0:
                    return False, f"empty PE section header at index {idx}"
                if raw_size > 0:
                    if raw_ptr < size_of_headers:
                        return False, f"PE section {idx} overlaps header region"
                    if raw_ptr + raw_size > st.st_size:
                        return False, f"PE section {idx} extends past EOF"
                    has_raw_data = True
            if not has_raw_data:
                return False, "PE32 binary has no section with raw file data"
    except OSError:
        return False, "unreadable"
    return True, ""


def _verify_iwd_archive(path: str, allow_empty: bool = False) -> bool:
    """Verify .iwd is a non-sparse, structurally complete ZIP archive (EOCD + central dir + local header bounds)."""
    try:
        st = os.lstat(path)
    except OSError:
        return False
    if not stat.S_ISREG(st.st_mode) or st.st_size < 22:
        return False
    if st.st_size >= 4096 and st.st_blocks == 0:
        return False
    # Official MW3 ships valid 22-byte empty ZIP patch placeholders (e.g. iw_24.iwd,
    # localized_english_iw04/06/08/10.iwd): exact PK\x05\x06 EOCD + 18 zero bytes.
    if st.st_size == 22:
        if not allow_empty or st.st_blocks == 0:
            return False
        try:
            with open(path, "rb") as f:
                return f.read(22) == (b"PK\x05\x06" + b"\x00" * 18)
        except OSError:
            return False
    try:
        with zipfile.ZipFile(path, "r") as zf:
            infos = zf.infolist()
            if not infos:
                return False
            for info in infos:
                if info.header_offset < 0 or info.header_offset + 30 + info.compress_size > st.st_size:
                    return False
        with open(path, "rb") as f:
            for check_info in (infos[0], infos[-1]):
                f.seek(check_info.header_offset)
                if f.read(4) != b"PK\x03\x04":
                    return False
        return True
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
    """Validate a complete 32-bit MW3 folder for Plutonium IW5 (PE32 + ALL archives/FFs + manifests & SHA-1)."""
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
        ok_pe, reason = verify_pe32_binary(os.path.join(install_dir, actual), min_size=4096)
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

    # Validate EVERY base and English .iwd archive (not just one representative archive!).
    # Allow official 22-byte empty ZIP placeholders (e.g. iw_24.iwd, localized_english_iw04.iwd)
    # while still requiring at least one real non-empty base archive and one non-empty English archive.
    iw_nonempty = 0
    loc_nonempty = 0
    try:
        for name in sorted(os.listdir(main_dir)):
            low = name.lower()
            full = os.path.join(main_dir, name)
            if low.startswith("iw_") and low.endswith(".iwd"):
                if not _verify_iwd_archive(full, allow_empty=True):
                    return False, f"Base game archive main/{name} is corrupted or truncated."
                if os.lstat(full).st_size > 22:
                    iw_nonempty += 1
            elif low.startswith("localized_english_iw") and low.endswith(".iwd"):
                if not _verify_iwd_archive(full, allow_empty=True):
                    return False, f"English language archive main/{name} is corrupted or truncated."
                if os.lstat(full).st_size > 22:
                    loc_nonempty += 1
    except OSError:
        return False, "Could not inspect main/ directory."

    if iw_nonempty == 0:
        return False, "Base game archives (main/iw_*.iwd) are missing or corrupted."
    if loc_nonempty == 0:
        return False, "English language archives (main/localized_english_iw*.iwd) are missing or corrupted."

    # Validate EVERY so_survival_*.ff FastFile under zone/ (never stop at the first valid one!).
    survival_count = 0
    for root, _, files in os.walk(zone_dir):
        for name in sorted(files):
            low = name.lower()
            if low.startswith("so_survival_") and low.endswith(".ff"):
                full_ff = os.path.join(root, name)
                if not _verify_fastfile(full_ff):
                    rel_ff = os.path.relpath(full_ff, install_dir)
                    return False, f"Survival map FastFile {rel_ff} is corrupted or truncated."
                survival_count += 1

    if survival_count == 0:
        return False, "Required Modern Warfare 3 Survival maps (zone/**/so_survival_*.ff) are missing or corrupted."

    if require_manifests:
        mdir = manifest_dir or os.path.join(install_dir, ".DepotDownloader")
        ok_man, man_err = verify_all_manifests_complete(install_dir, mdir, verify_hashes=True)
        if not ok_man:
            return False, man_err
        # Also validate every manifest-listed .iwd and so_survival_*.ff structurally.
        ok_inv, merged, _, inv_err = collect_manifest_inventory(mdir, require_all=True)
        if not ok_inv:
            return False, inv_err
        for _, (rel, _, _) in sorted(merged.items()):
            low_rel = rel.lower()
            full_p = os.path.join(install_dir, rel)
            if low_rel.endswith(".iwd") and not _verify_iwd_archive(full_p, allow_empty=True):
                return False, f"Manifest archive {rel} failed ZIP central-directory verification."
            if os.path.basename(low_rel).startswith("so_survival_") and low_rel.endswith(".ff"):
                if not _verify_fastfile(full_p):
                    return False, f"Manifest Survival map {rel} failed FastFile verification."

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


def _is_stage_temp_filename(name: str) -> bool:
    return (
        name.startswith(".sil-")
        or name.endswith(".tmp")
        or name.endswith(".part")
    )


def _is_macos_metadata_file(path: str, name: str, expected_uid: int | None = None) -> bool:
    """
    Return True ONLY for benign macOS filesystem metadata sidecars:
    - .DS_Store (regular non-symlink owned file)
    - AppleDouble ._<name> files created by macOS on exFAT/FAT32/NTFS/SMB
      (regular non-symlink owned file starting with the 4-byte AppleDouble
      magic 0x00051607).
    Rejects symlinks, directories, foreign-UID files, and non-AppleDouble files
    merely prefixed with '._'.
    """
    if name != ".DS_Store" and not (name.startswith("._") and len(name) > 2):
        return False
    try:
        st = os.lstat(path)
    except OSError:
        return False
    if not stat.S_ISREG(st.st_mode):
        return False
    if expected_uid is not None and st.st_uid != expected_uid:
        return False
    if name == ".DS_Store":
        return True
    if st.st_size < 4 or st.st_size > APPLEDOUBLE_MAX_BYTES:
        return False
    try:
        with open(path, "rb") as f:
            return f.read(4) == APPLEDOUBLE_MAGIC
    except OSError:
        return False


def scan_allocated_bytes(root_dir: str) -> int:
    total = 0
    if not os.path.isdir(root_dir) or os.path.islink(root_dir):
        return 0
    my_uid = os.getuid()
    stack = [root_dir]
    while stack:
        cur = stack.pop()
        is_root = cur == root_dir
        try:
            with os.scandir(cur) as it:
                for ent in it:
                    if is_root and ent.name in (".DepotDownloader", ROLLBACK_DIR_NAME):
                        continue
                    if is_root and ent.name in STAGE_CONTROL_FILES:
                        continue
                    if _is_stage_temp_filename(ent.name):
                        continue
                    try:
                        if ent.is_symlink():
                            continue
                        if ent.is_dir(follow_symlinks=False):
                            stack.append(ent.path)
                        elif ent.is_file(follow_symlinks=False):
                            if _is_macos_metadata_file(ent.path, ent.name, expected_uid=my_uid):
                                continue
                            st = ent.stat(follow_symlinks=False)
                            if st.st_size < 4096:
                                total += st.st_size
                            else:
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


def _write_json_durable(path: str, payload: dict, mode: int = 0o600) -> None:
    parent = os.path.dirname(os.path.abspath(path))
    os.makedirs(parent, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".sil-mw3-json-", dir=parent)
    try:
        os.chmod(tmp, mode)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(payload, f, indent=2, sort_keys=True)
            f.flush()
            try:
                os.fsync(f.fileno())
            except OSError as exc:
                if exc.errno not in (
                    errno.EINVAL,
                    errno.ENOTSUP,
                    getattr(errno, "EOPNOTSUPP", errno.ENOTSUP),
                ):
                    raise
        os.replace(tmp, path)
        try:
            dir_fd = os.open(parent, os.O_RDONLY)
            try:
                os.fsync(dir_fd)
            finally:
                os.close(dir_fd)
        except OSError as exc:
            if exc.errno not in (
                errno.EINVAL,
                errno.ENOTSUP,
                getattr(errno, "EOPNOTSUPP", errno.ENOTSUP),
                errno.EBADF,
                errno.EACCES,
            ):
                raise
    finally:
        if os.path.lexists(tmp):
            try:
                os.unlink(tmp)
            except OSError:
                pass


def write_stage_owner_marker(stage_dir: str, install_dir: str) -> None:
    owner_path = os.path.join(stage_dir, STAGE_OWNER_FILE)
    payload = {
        "owner": "siliconium-mw3-stage",
        "version": 1,
        "uid": os.getuid(),
        "install_dir": os.path.realpath(install_dir),
    }
    _write_json_durable(owner_path, payload, mode=0o600)


def validate_stage_ownership(stage_dir: str, install_dir: str | None = None) -> tuple[bool, str]:
    """
    Validate Siliconium ownership of <dest>/.siliconium-mw3-stage/ before reusing,
    cleaning, or merging:
    - Rejects symlinked stage dir or any non-system symlinked ancestor.
    - Requires regular non-symlink .siliconium-mw3-owner owned by current UID with
      matching metadata and install_dir.
    - Rejects any nested symlinks, special files, or foreign-UID entries inside stage_dir.
    """
    if not stage_dir or os.path.basename(stage_dir.rstrip("/")) != STAGE_DIR_NAME:
        return False, "Invalid staging directory path."
    sym_anc = _find_symlink_ancestor(stage_dir)
    if sym_anc is not None:
        return False, f"Staging directory or an ancestor is a symbolic link ({os.path.basename(sym_anc)})."
    try:
        st_dir = os.lstat(stage_dir)
    except OSError:
        return False, "Staging directory does not exist."
    if not stat.S_ISDIR(st_dir.st_mode):
        return False, "Staging path is not a directory."
    my_uid = os.getuid()
    if st_dir.st_uid != my_uid:
        return False, "Staging directory is not owned by the current user."

    expected_real_install = ""
    if install_dir:
        sym_inst = _find_symlink_ancestor(install_dir)
        if sym_inst is not None:
            return False, f"Destination folder or an ancestor is a symbolic link ({os.path.basename(sym_inst)})."
        expected_real_install = os.path.realpath(install_dir)
        stage_parent_real = os.path.realpath(os.path.dirname(os.path.abspath(stage_dir)))
        if stage_parent_real != expected_real_install:
            return False, "Staging directory does not reside directly inside the destination folder."

    owner_path = os.path.join(stage_dir, STAGE_OWNER_FILE)
    try:
        st_own = os.lstat(owner_path)
    except OSError:
        return False, "Existing staging directory is missing its Siliconium ownership marker."
    if not stat.S_ISREG(st_own.st_mode):
        return False, "Staging ownership marker is not a regular file."
    if st_own.st_uid != my_uid:
        return False, "Staging ownership marker is not owned by the current user."
    try:
        with open(owner_path, "r", encoding="utf-8") as f:
            meta = json.load(f)
    except Exception:
        return False, "Staging ownership marker is corrupted."
    if not isinstance(meta, dict):
        return False, "Staging ownership marker is invalid."
    if meta.get("owner") != "siliconium-mw3-stage" or meta.get("uid") != my_uid:
        return False, "Staging ownership marker does not match this user."
    recorded_install = meta.get("install_dir")
    if not isinstance(recorded_install, str) or not recorded_install.strip():
        return False, "Staging ownership marker is missing destination binding."
    stage_parent_real = os.path.realpath(os.path.dirname(os.path.abspath(stage_dir)))
    if os.path.realpath(recorded_install) != stage_parent_real:
        return False, "Staging ownership marker belongs to a different destination folder."
    if expected_real_install and os.path.realpath(recorded_install) != expected_real_install:
        return False, "Staging ownership marker belongs to a different destination folder."

    # Inspect every nested entry without following symlinks.
    # Official DepotDownloader v3.4.0 creates .DepotDownloader/staging/ (and nested
    # subdirectories inside it); allow ONLY that staging subtree under .DepotDownloader/
    # while still recursively enforcing ownership, regular-file, and no-symlink checks.
    dd_root_abs = os.path.abspath(os.path.join(stage_dir, ".DepotDownloader"))
    stack = [stage_dir]
    while stack:
        cur = stack.pop()
        in_dd = os.path.abspath(cur) == dd_root_abs
        try:
            entries = os.listdir(cur)
        except OSError as exc:
            return False, f"Could not inspect staging directory ({exc.strerror or exc})."
        for name in entries:
            full = os.path.join(cur, name)
            try:
                est = os.lstat(full)
            except OSError:
                return False, f"Could not inspect staged entry ({name})."
            if stat.S_ISLNK(est.st_mode):
                return False, f"Staging directory contains an unexpected symbolic link ({name})."
            if est.st_uid != my_uid:
                return False, f"Staging directory contains an entry not owned by the current user ({name})."
            if stat.S_ISDIR(est.st_mode):
                if in_dd and name != "staging":
                    return False, f"Staging .DepotDownloader contains an unexpected subdirectory ({name})."
                stack.append(full)
            elif not stat.S_ISREG(est.st_mode):
                return False, f"Staging directory contains a non-regular file ({name})."

    return True, ""


def validate_stage_entries(stage_dir: str, require_all_manifests: bool = False) -> tuple[bool, str]:
    """
    Reject any unexpected non-manifest files or directories inside stage_dir.
    Control files (.siliconium-mw3-owner, .siliconium-iw5-depots.json, merge journal),
    benign macOS metadata sidecars (.DS_Store and verified AppleDouble ._* files),
    .DepotDownloader/, and .rollback/ are ignored; every other entry MUST belong to
    a validated pinned manifest (42682 or 42683).
    """
    manifest_dir = os.path.join(stage_dir, ".DepotDownloader")
    ok_inv, manifest_files, allowed_dirs, inv_err = collect_manifest_inventory(
        manifest_dir, require_all=require_all_manifests
    )
    if not ok_inv:
        return False, inv_err

    my_uid = os.getuid()
    for root, dirs, files in os.walk(stage_dir, followlinks=False):
        rel_root = os.path.relpath(root, stage_dir)
        if rel_root == ".":
            dirs[:] = [d for d in dirs if d not in (".DepotDownloader", ROLLBACK_DIR_NAME)]
        for dname in list(dirs):
            full_d = os.path.join(root, dname)
            if os.path.islink(full_d):
                return False, f"Staging directory contains an unexpected symbolic link ({dname})."
            rel_d = dname if rel_root == "." else os.path.join(rel_root, dname)
            if rel_d.lower() not in allowed_dirs:
                return False, f"Staging directory contains an unexpected non-manifest directory ({rel_d})."
        for fname in files:
            if rel_root == "." and fname in STAGE_CONTROL_FILES:
                continue
            full_f = os.path.join(root, fname)
            if os.path.islink(full_f):
                return False, f"Staging directory contains an unexpected symbolic link ({fname})."
            if _is_macos_metadata_file(full_f, fname, expected_uid=my_uid):
                continue
            rel_f = fname if rel_root == "." else os.path.join(rel_root, fname)
            if rel_f.lower() not in manifest_files:
                return False, f"Staging directory contains an unexpected non-manifest file ({rel_f})."
    return True, ""


def ensure_owned_stage_dir(install_dir: str) -> tuple[bool, str, str]:
    """
    Create a new Siliconium-owned staging dir or validate ownership & recover any
    interrupted merge on an existing staging dir before reuse.
    """
    sym_inst = _find_symlink_ancestor(install_dir)
    if sym_inst is not None:
        return False, "", "Destination folder cannot reside under a symbolic link."
    stage_dir = os.path.join(install_dir, STAGE_DIR_NAME)
    if os.path.lexists(stage_dir):
        ok_own, own_err = validate_stage_ownership(stage_dir, install_dir)
        if not ok_own:
            return False, "", own_err
        # Clean up any stray .sil-mw3-json-* / .sil-mw3-state-* temp files left by
        # an interrupted atomic JSON write before entry validation (ownership/symlink
        # checks already passed above).
        try:
            for name in os.listdir(stage_dir):
                if name.startswith((".sil-mw3-json-", ".sil-mw3-state-")):
                    tmp_p = os.path.join(stage_dir, name)
                    try:
                        st_tmp = os.lstat(tmp_p)
                        if stat.S_ISREG(st_tmp.st_mode) and st_tmp.st_uid == os.getuid():
                            os.unlink(tmp_p)
                    except OSError:
                        pass
        except OSError:
            pass
        journal_path = os.path.join(stage_dir, MERGE_JOURNAL_FILE)
        rollback_dir = os.path.join(stage_dir, ROLLBACK_DIR_NAME)
        if os.path.lexists(journal_path) or os.path.lexists(rollback_dir):
            ok_rb, rb_err = rollback_merge(stage_dir, install_dir)
            if not ok_rb:
                return False, "", f"Could not recover an interrupted prior installation ({rb_err})."
        ok_ent, ent_err = validate_stage_entries(stage_dir, require_all_manifests=False)
        if not ok_ent:
            return False, "", ent_err
        return True, stage_dir, ""

    try:
        os.mkdir(stage_dir, 0o700)
        os.chmod(stage_dir, 0o700)
        write_stage_owner_marker(stage_dir, install_dir)
    except OSError as exc:
        return False, "", f"Could not create staging directory ({exc.strerror or exc})."
    return True, stage_dir, ""


def cleanup_orphan_sparse_files(
    stage_dir: str,
    completed_depots: dict[str, str] | None = None,
    install_dir: str | None = None,
) -> int:
    """
    Ownership-scoped cleanup: verifies Siliconium ownership marker and operates
    STRICTLY inside Siliconium's staging folder (<dest>/.siliconium-mw3-stage/).
    Never touches pre-existing user files or unrelated .DepotDownloader metadata in <dest>.
    """
    ok_own, _ = validate_stage_ownership(stage_dir, install_dir)
    if not ok_own:
        return 0

    removed = 0
    my_uid = os.getuid()
    for root, dirs, files in os.walk(stage_dir, followlinks=False):
        rel_root = os.path.relpath(root, stage_dir)
        if rel_root == ".":
            dirs[:] = [d for d in dirs if d not in (".DepotDownloader", ROLLBACK_DIR_NAME)]
        for name in files:
            if rel_root == "." and name in STAGE_CONTROL_FILES:
                continue
            p = os.path.join(root, name)
            if _is_macos_metadata_file(p, name, expected_uid=my_uid):
                continue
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

    # Clean up corrupted or non-pinned manifests in stage/.DepotDownloader while keeping
    # valid pinned manifests so resumable staged files remain verifiable and credited (M13/H2).
    if completed_depots is not None:
        dd_dir = os.path.join(stage_dir, ".DepotDownloader")
        if os.path.isdir(dd_dir) and not os.path.islink(dd_dir):
            try:
                for name in os.listdir(dd_dir):
                    m = re.match(r"^(\d+)_(\d+)\.manifest$", name)
                    if not m:
                        continue
                    dep_id, man_id = m.group(1), m.group(2)
                    full_m = os.path.join(dd_dir, name)
                    is_pinned = dep_id in EXPECTED_DEPOTS and EXPECTED_DEPOTS[dep_id] == man_id
                    if not is_pinned or parse_steam_depot_manifest(full_m) is None:
                        for target in (full_m, full_m + ".sha"):
                            try:
                                if os.path.lexists(target):
                                    os.unlink(target)
                            except OSError:
                                pass
            except OSError:
                pass
    return removed


def _backup_file_to_rollback(dst: str, backup_path: str) -> None:
    """Back up an existing destination file into .rollback/ without moving dst yet."""
    try:
        os.link(dst, backup_path)
        return
    except OSError:
        pass
    # Fallback for filesystems without hardlinks (e.g. exFAT): atomic copy + fsync.
    rb_dir = os.path.dirname(backup_path)
    fd, tmp_bak = tempfile.mkstemp(prefix=".bak-", dir=rb_dir)
    try:
        st = os.lstat(dst)
        with open(dst, "rb") as src_f, os.fdopen(fd, "wb") as dst_f:
            shutil.copyfileobj(src_f, dst_f, length=1024 * 1024)
            dst_f.flush()
            try:
                os.fsync(dst_f.fileno())
            except OSError:
                pass
        try:
            os.chmod(tmp_bak, stat.S_IMODE(st.st_mode))
        except OSError:
            pass
        os.replace(tmp_bak, backup_path)
    finally:
        if os.path.lexists(tmp_bak):
            try:
                os.unlink(tmp_bak)
            except OSError:
                pass


def commit_merge_journal(stage_dir: str) -> tuple[bool, str]:
    """
    Durably record status='committed' in the merge journal BEFORE removing .rollback/.
    If the process is interrupted during post-commit cleanup, rollback_merge() observes
    the durable committed state and finishes cleanup without undoing verified files (H2-B).
    """
    journal_path = os.path.join(stage_dir, MERGE_JOURNAL_FILE)
    if not os.path.lexists(journal_path):
        return True, ""
    try:
        with open(journal_path, "r", encoding="utf-8") as f:
            journal = json.load(f)
        if not isinstance(journal, dict):
            return False, "merge journal is invalid"
        journal["status"] = "committed"
        _write_json_durable(journal_path, journal, mode=0o600)
        return True, ""
    except Exception as exc:
        return False, f"could not commit merge journal ({exc})"


def rollback_merge(stage_dir: str, install_dir: str) -> tuple[bool, str]:
    """
    Restore every previously replaced file from <stage_dir>/.rollback/ and delete
    every newly created file recorded in the durable merge journal.
    - If the journal durably recorded status='committed', finishes post-commit
      cleanup without modifying the verified installation.
    - If an in-progress journal is missing any required backup for a replaced file,
      aborts before deleting newly created files so recovery never leaves a mixed install.
    """
    real_install = os.path.realpath(install_dir)
    rollback_dir = os.path.join(stage_dir, ROLLBACK_DIR_NAME)
    journal_path = os.path.join(stage_dir, MERGE_JOURNAL_FILE)
    errors: list[str] = []

    journal: dict | None = None
    if os.path.lexists(journal_path):
        try:
            with open(journal_path, "r", encoding="utf-8") as f:
                loaded = json.load(f)
                if isinstance(loaded, dict):
                    journal = loaded
                else:
                    errors.append("merge journal is invalid")
        except Exception as exc:
            errors.append(f"could not read merge journal ({exc})")
    elif os.path.lexists(rollback_dir):
        try:
            if os.path.isdir(rollback_dir) and not os.path.islink(rollback_dir):
                my_uid = os.getuid()
                real_backups = [
                    n
                    for n in os.listdir(rollback_dir)
                    if not _is_macos_metadata_file(os.path.join(rollback_dir, n), n, expected_uid=my_uid)
                ]
                if real_backups:
                    return False, "rollback backups exist without a merge journal"
        except OSError as exc:
            return False, f"could not inspect rollback directory ({exc.strerror or exc})"

    if errors:
        return False, "; ".join(errors)

    # Durable committed state: installation was already verified; only finish cleanup.
    if journal is not None and journal.get("status") == "committed":
        if os.path.lexists(rollback_dir) and not _force_remove_tree(rollback_dir):
            return False, "could not remove committed rollback directory"
        if os.path.lexists(journal_path):
            try:
                os.unlink(journal_path)
            except OSError as exc:
                return False, f"could not remove committed merge journal ({exc.strerror or exc})"
        return True, ""

    if journal is not None:
        replaced = journal.get("replaced", [])
        if isinstance(replaced, list):
            # Pre-check that EVERY replaced entry still has its backup before mutating anything.
            for entry in replaced:
                if not isinstance(entry, dict):
                    continue
                rel = entry.get("rel", "")
                backup_name = entry.get("backup", "")
                if not rel or not backup_name:
                    continue
                dst = os.path.join(real_install, rel)
                src = os.path.join(stage_dir, rel)
                backup_path = os.path.join(rollback_dir, backup_name)
                was_replaced = bool(entry.get("replaced", False))
                if not was_replaced and not os.path.lexists(src) and os.path.lexists(dst):
                    was_replaced = True
                if was_replaced and not os.path.lexists(backup_path):
                    errors.append(f"missing rollback backup for replaced file {rel}")
            if errors:
                return False, "; ".join(errors)

            for entry in reversed(replaced):
                if not isinstance(entry, dict):
                    continue
                rel = entry.get("rel", "")
                backup_name = entry.get("backup", "")
                if not rel or not backup_name:
                    continue
                dst = os.path.join(real_install, rel)
                src = os.path.join(stage_dir, rel)
                backup_path = os.path.join(rollback_dir, backup_name)
                was_replaced = bool(entry.get("replaced", False))
                if not was_replaced and os.path.lexists(backup_path) and not os.path.lexists(src):
                    # Crash occurred right after os.replace(src, dst) before journal commit.
                    was_replaced = True
                if was_replaced and os.path.lexists(backup_path):
                    try:
                        # Move the newly merged file back into stage_dir if stage slot is empty.
                        if os.path.lexists(dst) and not os.path.islink(dst) and not os.path.lexists(src):
                            os.makedirs(os.path.dirname(src), exist_ok=True)
                            try:
                                os.replace(dst, src)
                            except OSError:
                                pass
                        os.makedirs(os.path.dirname(dst), exist_ok=True)
                        os.replace(backup_path, dst)
                    except OSError as exc:
                        errors.append(f"restore {rel}: {exc.strerror or exc}")
                elif os.path.lexists(backup_path):
                    try:
                        os.unlink(backup_path)
                    except OSError:
                        pass

        created_files = journal.get("created_files", [])
        if isinstance(created_files, list):
            for entry in reversed(created_files):
                rel = entry.get("rel", "") if isinstance(entry, dict) else (entry if isinstance(entry, str) else "")
                was_created = bool(entry.get("created", True)) if isinstance(entry, dict) else True
                if not rel:
                    continue
                dst = os.path.join(real_install, rel)
                src = os.path.join(stage_dir, rel)
                if not was_created and not os.path.lexists(src) and os.path.lexists(dst):
                    was_created = True
                if was_created and os.path.lexists(dst) and not os.path.islink(dst) and os.path.isfile(dst):
                    try:
                        if not os.path.lexists(src):
                            os.makedirs(os.path.dirname(src), exist_ok=True)
                            os.replace(dst, src)
                        else:
                            os.unlink(dst)
                    except OSError as exc:
                        errors.append(f"remove {rel}: {exc.strerror or exc}")

        created_dirs = journal.get("created_dirs", [])
        if isinstance(created_dirs, list):
            for rel_dir in reversed(created_dirs):
                if not isinstance(rel_dir, str) or not rel_dir:
                    continue
                full_d = os.path.join(real_install, rel_dir)
                try:
                    if os.path.isdir(full_d) and not os.path.islink(full_d):
                        os.rmdir(full_d)
                except OSError:
                    pass

    if errors:
        return False, "; ".join(errors)

    if os.path.lexists(rollback_dir):
        _force_remove_tree(rollback_dir)
    if os.path.lexists(journal_path):
        try:
            os.unlink(journal_path)
        except OSError as exc:
            return False, f"could not remove merge journal ({exc.strerror or exc})"
    return True, ""


def merge_stage_to_install(
    stage_dir: str,
    install_dir: str,
    keep_rollback: bool = False,
) -> tuple[bool, str]:
    """
    Transactionally move ONLY files listed in the validated pinned manifests
    (42682 + 42683) from <dest>/.siliconium-mw3-stage/ into <dest>.
    - Verifies Siliconium stage ownership marker, zero symlinked ancestors,
      and zero unexpected non-manifest entries inside stage_dir.
    - Never recursively sweeps arbitrary staged files into <dest>.
    - Backs up every pre-existing destination file into .siliconium-mw3-stage/.rollback/
      with a durable journal; if ANY replacement hits an I/O error, rolls back EVERY
      previously replaced file and removes newly placed files cleanly.
    """
    ok_own, own_err = validate_stage_ownership(stage_dir, install_dir)
    if not ok_own:
        return False, own_err

    real_install = os.path.realpath(install_dir)
    if not os.path.isdir(real_install):
        return False, "Destination directory disappeared before merge."

    # Reject any unexpected non-manifest entries inside stage_dir before touching <dest>.
    ok_ent, ent_err = validate_stage_entries(stage_dir, require_all_manifests=True)
    if not ok_ent:
        return False, ent_err

    # Build merge inventory EXCLUSIVELY from validated pinned manifests (42682 + 42683).
    manifest_dir = os.path.join(stage_dir, ".DepotDownloader")
    ok_inv, manifest_files, _, inv_err = collect_manifest_inventory(manifest_dir, require_all=True)
    if not ok_inv:
        return False, inv_err
    if not manifest_files:
        return False, "Pinned manifests contained no files to merge."

    files_to_move: list[tuple[str, str]] = []
    for _, (rel, expected_size, _) in sorted(manifest_files.items()):
        src = os.path.join(stage_dir, rel)
        try:
            st_src = os.lstat(src)
        except OSError:
            return False, f"Staged manifest file {rel} is missing before merge."
        if not stat.S_ISREG(st_src.st_mode):
            return False, f"Refusing to merge non-regular staged file ({rel})."
        if st_src.st_size != expected_size:
            return False, f"Staged manifest file {rel} size changed before merge."
        files_to_move.append((src, rel))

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

    rollback_dir = os.path.join(stage_dir, ROLLBACK_DIR_NAME)
    journal_path = os.path.join(stage_dir, MERGE_JOURNAL_FILE)
    if os.path.lexists(rollback_dir):
        _force_remove_tree(rollback_dir)

    journal: dict = {
        "version": 1,
        "install_dir": real_install,
        "status": "in_progress",
        "replaced": [],
        "created_files": [],
        "created_dirs": [],
    }
    created_dirs_set: set[str] = set()

    try:
        os.mkdir(rollback_dir, 0o700)
        os.chmod(rollback_dir, 0o700)
        _write_json_durable(journal_path, journal, mode=0o600)

        for idx, (src, rel) in enumerate(files_to_move):
            parts = rel.split(os.sep)
            cur = real_install
            rel_accum = ""
            for comp in parts[:-1]:
                cur = os.path.join(cur, comp)
                rel_accum = comp if not rel_accum else os.path.join(rel_accum, comp)
                if os.path.islink(cur):
                    raise OSError(errno.ELOOP, f"symbolic link in destination ({comp})")
                if not os.path.exists(cur):
                    os.mkdir(cur)
                    if rel_accum not in created_dirs_set:
                        created_dirs_set.add(rel_accum)
                        journal["created_dirs"].append(rel_accum)

            dst = os.path.join(real_install, rel)
            dst_parent = os.path.dirname(dst)
            real_parent = os.path.realpath(dst_parent)
            if not _is_same_or_child_ci(real_parent, real_install):
                raise OSError(errno.EPERM, "destination path escaped target directory via symlink")

            if os.path.lexists(dst):
                if os.path.islink(dst) or not os.path.isfile(dst):
                    raise OSError(errno.EEXIST, f"destination conflict at {rel}")
                backup_name = f"{idx:06d}.bak"
                backup_path = os.path.join(rollback_dir, backup_name)
                _backup_file_to_rollback(dst, backup_path)
                rec = {"rel": rel, "backup": backup_name, "replaced": False}
                journal["replaced"].append(rec)
                _write_json_durable(journal_path, journal, mode=0o600)
                os.replace(src, dst)
                rec["replaced"] = True
                _write_json_durable(journal_path, journal, mode=0o600)
            else:
                rec = {"rel": rel, "created": False}
                journal["created_files"].append(rec)
                _write_json_durable(journal_path, journal, mode=0o600)
                os.replace(src, dst)
                rec["created"] = True
                _write_json_durable(journal_path, journal, mode=0o600)
    except OSError as exc:
        rb_ok, rb_err = rollback_merge(stage_dir, real_install)
        if rb_ok:
            return (
                False,
                f"Could not move verified files into destination ({exc.strerror or exc}); "
                "all partial changes were rolled back.",
            )
        return (
            False,
            f"Could not move verified files into destination ({exc.strerror or exc}); "
            f"rollback reported errors ({rb_err}).",
        )

    if not keep_rollback:
        ok_commit, commit_err = commit_merge_journal(stage_dir)
        if not ok_commit:
            return False, f"Could not commit merge journal ({commit_err})."
        _force_remove_tree(rollback_dir)
        if os.path.lexists(journal_path):
            try:
                os.unlink(journal_path)
            except OSError:
                pass

    return True, ""


def compute_staged_reusable_bytes(
    stage_dir: str,
    remaining_depots: list[tuple[str, str, str, int]],
) -> int:
    """
    Calculate reusable allocated bytes already inside <dest>/.siliconium-mw3-stage/
    belonging to the pending depots (M13). Never credits 0-block sparse files,
    symlinks, temp files, foreign-UID files, or already-completed depots.
    """
    if not remaining_depots or not stage_dir:
        return 0
    if _find_symlink_ancestor(stage_dir) is not None:
        return 0
    try:
        st_dir = os.lstat(stage_dir)
    except OSError:
        return 0
    my_uid = os.getuid()
    if not stat.S_ISDIR(st_dir.st_mode) or st_dir.st_uid != my_uid:
        return 0

    # Require valid Siliconium ownership marker owned by current UID before crediting bytes.
    owner_path = os.path.join(stage_dir, STAGE_OWNER_FILE)
    try:
        st_own = os.lstat(owner_path)
    except OSError:
        return 0
    if not stat.S_ISREG(st_own.st_mode) or st_own.st_uid != my_uid:
        return 0

    pending_ids = {d[0] for d in remaining_depots}
    gross_pending = sum(est for _, _, _, est in remaining_depots)
    manifest_dir = os.path.join(stage_dir, ".DepotDownloader")

    # Collect paths belonging to already-completed depots so they are NOT double-credited.
    completed_paths: set[str] = set()
    for dep_id, man_id, _, _ in DEPOTS:
        if dep_id in pending_ids:
            continue
        parsed = parse_steam_depot_manifest(os.path.join(manifest_dir, f"{dep_id}_{man_id}.manifest"))
        if parsed is None:
            continue
        for raw_name, _, flags, _ in parsed[2]:
            if flags & (DEPOT_FILE_FLAG_DIRECTORY | DEPOT_FILE_FLAG_SYMLINK):
                continue
            rel = _normalize_manifest_relpath(raw_name)
            if rel:
                completed_paths.add(rel.lower())

    # Check if every pending depot has a valid pinned manifest on disk.
    pending_manifest_files: dict[str, tuple[str, int]] = {}
    all_pending_have_manifests = True
    for dep_id, man_id, _, _ in remaining_depots:
        parsed = parse_steam_depot_manifest(os.path.join(manifest_dir, f"{dep_id}_{man_id}.manifest"))
        if parsed is None or str(parsed[0]) != dep_id or str(parsed[1]) != man_id:
            all_pending_have_manifests = False
            continue
        for raw_name, size, flags, _ in parsed[2]:
            if flags & (DEPOT_FILE_FLAG_DIRECTORY | DEPOT_FILE_FLAG_SYMLINK):
                continue
            rel = _normalize_manifest_relpath(raw_name)
            if rel:
                pending_manifest_files[rel.lower()] = (rel, size)

    def _file_alloc_bytes(path: str) -> int:
        try:
            st = os.lstat(path)
        except OSError:
            return 0
        if not stat.S_ISREG(st.st_mode) or st.st_uid != my_uid:
            return 0
        if st.st_size <= 0:
            return 0
        alloc = st.st_blocks * 512
        return min(st.st_size, alloc) if alloc > 0 else 0

    reusable = 0
    if all_pending_have_manifests and pending_manifest_files:
        for _, (rel, expected_size) in pending_manifest_files.items():
            alloc = _file_alloc_bytes(os.path.join(stage_dir, rel))
            reusable += min(expected_size, alloc)
    else:
        for root, dirs, files in os.walk(stage_dir, followlinks=False):
            rel_root = os.path.relpath(root, stage_dir)
            if rel_root == ".":
                dirs[:] = [d for d in dirs if d not in (".DepotDownloader", ROLLBACK_DIR_NAME)]
            dirs[:] = [d for d in dirs if not os.path.islink(os.path.join(root, d))]
            for fname in files:
                if rel_root == "." and fname in STAGE_CONTROL_FILES:
                    continue
                if _is_stage_temp_filename(fname):
                    continue
                full_p = os.path.join(root, fname)
                if _is_macos_metadata_file(full_p, fname, expected_uid=my_uid):
                    continue
                rel = fname if rel_root == "." else os.path.join(rel_root, fname)
                rel_low = rel.lower()
                if rel_low in completed_paths and rel_low not in pending_manifest_files:
                    continue
                alloc = _file_alloc_bytes(full_p)
                if rel_low in pending_manifest_files:
                    alloc = min(pending_manifest_files[rel_low][1], alloc)
                reusable += alloc

    return min(gross_pending, reusable)


def _volume_lacks_hardlinks(path: str) -> bool:
    """Return True if path resides on a filesystem without hardlink support (e.g. exFAT/FAT)."""
    probe = os.path.abspath(path)
    while not os.path.exists(probe):
        parent = os.path.dirname(probe)
        if parent == probe:
            break
        probe = parent
    try:
        lib = _get_libsystem()
        # macOS 64-bit struct statfs is 2168 bytes; f_fstypename (16 bytes) sits at offset 72.
        buf = ctypes.create_string_buffer(2200)
        rc = lib.statfs(os.fsencode(probe), buf)
        if rc != 0:
            return False
        fstype = buf.raw[72:88].split(b"\x00", 1)[0].decode("ascii", "ignore").lower()
        return fstype in ("exfat", "msdos", "fat32", "smbfs")
    except Exception:
        return False


def _compute_copy_rollback_bytes(install_dir: str, stage_dir: str) -> int:
    """
    On filesystems without hardlinks (exFAT), transactional replacement copies
    pre-existing destination files into .rollback/ before replacing them. Reserve
    that extra copy space so merges on nearly full exFAT drives do not run out of space.
    """
    if not install_dir or not os.path.isdir(install_dir) or not _volume_lacks_hardlinks(install_dir):
        return 0
    max_cap = sum(est for _, _, _, est in DEPOTS)
    manifest_dir = os.path.join(stage_dir, ".DepotDownloader")
    ok_inv, manifest_files, _, _ = collect_manifest_inventory(manifest_dir, require_all=False)
    total = 0
    if ok_inv and manifest_files:
        for _, (rel, _, _) in manifest_files.items():
            dst = os.path.join(install_dir, rel)
            try:
                st = os.lstat(dst)
                if stat.S_ISREG(st.st_mode) and st.st_size > 0:
                    total += st.st_size
            except OSError:
                pass
    else:
        my_uid = os.getuid()
        for root, dirs, files in os.walk(install_dir, followlinks=False):
            rel_root = os.path.relpath(root, install_dir)
            if rel_root == ".":
                dirs[:] = [d for d in dirs if d != STAGE_DIR_NAME]
            dirs[:] = [d for d in dirs if not os.path.islink(os.path.join(root, d))]
            for fname in files:
                p = os.path.join(root, fname)
                if _is_macos_metadata_file(p, fname, expected_uid=my_uid):
                    continue
                try:
                    st = os.lstat(p)
                    if stat.S_ISREG(st.st_mode) and st.st_size > 0:
                        total += st.st_size
                except OSError:
                    pass
    return min(max_cap, total)


def compute_required_free_bytes(
    install_dir: str,
    remaining_depots: list[tuple[str, str, str, int]],
) -> int:
    """
    Compute incremental free disk space required, crediting reusable staged bytes
    in <install_dir>/.siliconium-mw3-stage/. Matches MW3DownloadSheet.swift identically.
    """
    gross_pending = sum(est for _, _, _, est in remaining_depots)
    stage_dir = os.path.join(install_dir, STAGE_DIR_NAME)
    reusable = compute_staged_reusable_bytes(stage_dir, remaining_depots)
    remaining_net = max(0, gross_pending - reusable)
    headroom = min(HEADROOM_BYTES, max(MIN_HEADROOM_BYTES, remaining_net // 16))
    copy_rb = _compute_copy_rollback_bytes(install_dir, stage_dir)
    return remaining_net + headroom + copy_rb


def check_free_space(
    install_dir: str,
    remaining_depots: list[tuple[str, str, str, int]],
    avail_override: int | None = None,
) -> tuple[bool, int, int]:
    """Return (ok, avail_bytes, required_bytes) for the destination volume."""
    env_override = os.environ.get("SIL_MW3_MIN_FREE_BYTES", "").strip()
    if env_override.isdigit():
        required = int(env_override)
    else:
        required = compute_required_free_bytes(install_dir, remaining_depots)

    if avail_override is not None:
        avail = avail_override
    else:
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


def _resolve_plutonium_prefix(plutonium_root: str, plutonium_prefix: str = "") -> str:
    """Resolve the real Plutonium Wine prefix (never .../drive_c)."""
    if plutonium_prefix and plutonium_prefix.strip():
        return os.path.abspath(os.path.expanduser(plutonium_prefix.strip()))
    norm_root = os.path.abspath(os.path.expanduser(plutonium_root)).rstrip("/")
    parts = norm_root.split("/")
    if "drive_c" in parts:
        idx = len(parts) - 1 - parts[::-1].index("drive_c")
        return "/".join(parts[:idx]) or "/"
    # Fallback: Plutonium root is 6 components below WINEPREFIX:
    # drive_c/users/crossover/AppData/Local/Plutonium
    cur = norm_root
    for _ in range(6):
        cur = os.path.dirname(cur)
    return cur


def _is_valid_windows_drive_path(win_path: str) -> bool:
    if not win_path or "\n" in win_path or "\r" in win_path or "\x00" in win_path:
        return False
    if not re.match(r"^[A-Za-z]:\\", win_path):
        return False
    # Ensure no path component after <Drive>:\ contains Windows-illegal chars or trailing space/dot.
    rest = win_path[3:]
    if rest:
        for comp in rest.split("\\"):
            if not comp:
                continue
            if comp.endswith(" ") or comp.endswith("."):
                if comp not in (".", ".."):
                    return False
            if any(ch in comp for ch in '<>:"|?*'):
                return False
    return True


def link_plutonium_config(
    kit_dir: str,
    plutonium_root: str,
    install_dir: str,
    plutonium_prefix: str = "",
) -> tuple[str, str]:
    """
    Update Plutonium config.json iw5Path when Plutonium is already set up.
    Explicitly uses the real Plutonium WINEPREFIX and strictly checks winpath.sh
    exit status, output validity, drive mapping, and resulting JSON state.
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

    winpath_sh = os.path.join(kit_dir, "tools", "winpath.sh") if kit_dir else ""
    if not winpath_sh or not os.path.isfile(winpath_sh):
        return "error", "winpath.sh helper is missing"

    prefix_dir = _resolve_plutonium_prefix(plutonium_root, plutonium_prefix)
    if not prefix_dir or not os.path.isdir(prefix_dir):
        return "error", "Plutonium Wine prefix directory is missing"

    try:
        proc_wp = subprocess.run(
            ["/bin/bash", "-c", '. "$1" && sil_winpath "$2"', "_", winpath_sh, install_dir],
            env=dict(os.environ, WINEPREFIX=prefix_dir),
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=10,
            check=False,
        )
    except Exception as exc:
        return "error", f"failed to run winpath.sh ({exc})"

    if proc_wp.returncode != 0:
        return "error", f"winpath.sh failed with exit status {proc_wp.returncode}"

    win_path = proc_wp.stdout.strip()
    if not _is_valid_windows_drive_path(win_path):
        return "error", "winpath.sh returned an empty or invalid Windows drive path"

    # Verify the mapped drive letter resolves in the Plutonium prefix (including Z:)
    # AND that the complete resulting path resolves to the selected installation dir.
    drv = win_path[0].lower()
    if drv == "c":
        drive_root = os.path.join(prefix_dir, "drive_c")
        if not os.path.isdir(drive_root):
            return "error", "Plutonium prefix drive_c directory is missing"
    else:
        drive_root = os.path.join(prefix_dir, "dosdevices", f"{drv}:")
        if not os.path.islink(drive_root) or not os.path.isdir(drive_root):
            return "error", f"Plutonium prefix drive mapping ({drv}:) is missing or broken"

    win_tail = win_path[2:].replace("\\", "/").lstrip("/")
    mapped_host = os.path.join(drive_root, win_tail) if win_tail else drive_root
    try:
        if not os.path.isdir(mapped_host) or not os.path.samefile(mapped_host, install_dir):
            return "error", f"Plutonium prefix drive mapping ({drv}:) does not resolve to the selected MW3 folder"
    except OSError:
        return "error", f"Plutonium prefix drive mapping ({drv}:) could not be resolved to the selected MW3 folder"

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

    # Post-verify config.json actually contains the linked Windows path.
    try:
        with open(cfg, "r", encoding="utf-8") as f:
            updated = json.load(f)
        if not isinstance(updated, dict) or updated.get("iw5Path") != win_path:
            return "error", "Plutonium config.json verification failed after linking"
    except Exception as exc:
        return "error", f"Plutonium config.json could not be verified ({exc})"

    return "linked", ""


# ---------------------------------------------------------------------------
# Supervised multi-depot QR DepotDownloader runner (H5, H7, M16)
# ---------------------------------------------------------------------------


class DepotTelemetryTracker:
    """
    Maintains per-depot network and disk byte baselines across a single
    multi-depot DepotDownloader process while tracking a separately accumulated
    overall progress total and monotonic session transfer speed/ETA.
    """

    def __init__(
        self,
        first_depot_id: str,
        first_depot_est: int,
        prior_done_bytes: int,
        overall_est_total: int,
        initial_disk_bytes: int,
        initial_net_bytes: int = 0,
    ) -> None:
        self._lock = threading.Lock()
        self.active_depot_id = first_depot_id
        self.depot_total_bytes = first_depot_est
        self.depot_bytes_done = 0
        self.completed_overall_bytes = max(0, prior_done_bytes)
        self.overall_est_total = max(0, overall_est_total)
        self.initial_disk_bytes = max(0, initial_disk_bytes)
        self.depot_disk_baseline = max(0, initial_disk_bytes)
        self.depot_net_baseline = max(0, initial_net_bytes)
        self.last_net_bytes = max(0, initial_net_bytes)
        self.last_disk_bytes = max(0, initial_disk_bytes)
        self.depot_sizes: dict[str, int] = {d[0]: d[3] for d in DEPOTS}
        self.completed_depots: set[str] = set()
        self._prev_raw_bytes: int | None = None
        self._prev_t: float | None = None
        self._ema_mbps: float | None = None

    def get_active_depot_id(self) -> str:
        with self._lock:
            return self.active_depot_id

    def get_depot_total_bytes(self) -> int:
        with self._lock:
            return self.depot_total_bytes

    def get_completed_overall_bytes(self) -> int:
        with self._lock:
            return self.completed_overall_bytes

    def get_overall_total_bytes(self) -> int:
        with self._lock:
            return max(
                self.overall_est_total,
                self.completed_overall_bytes + self.depot_total_bytes,
                sum(self.depot_sizes.values()),
            )

    def on_depot_completed(
        self,
        dep_id: str,
        downloaded_bytes: int | None = None,
        cur_net: int | None = None,
        cur_disk: int | None = None,
    ) -> None:
        with self._lock:
            if cur_net is not None:
                self.last_net_bytes = max(self.last_net_bytes, cur_net)
            elif downloaded_bytes is not None and downloaded_bytes > 0:
                self.last_net_bytes = max(self.last_net_bytes, self.depot_net_baseline + downloaded_bytes)
            if cur_disk is not None:
                self.last_disk_bytes = max(0, cur_disk)
            if dep_id not in self.completed_depots:
                self.completed_depots.add(dep_id)
                dep_total = self.depot_sizes.get(dep_id, DEPOT_BY_ID.get(dep_id, (0, "", "", 0))[3])
                if downloaded_bytes is not None and downloaded_bytes > 0 and dep_id == self.active_depot_id:
                    dep_total = max(dep_total, downloaded_bytes)
                self.completed_overall_bytes += max(0, dep_total)
            self.depot_bytes_done = 0
            self.depot_net_baseline = self.last_net_bytes
            self.depot_disk_baseline = self.last_disk_bytes

    def on_switch_depot(
        self,
        new_dep_id: str,
        new_depot_est: int,
        cur_net: int | None = None,
        cur_disk: int | None = None,
    ) -> None:
        with self._lock:
            if cur_net is not None:
                self.last_net_bytes = max(self.last_net_bytes, cur_net)
            if cur_disk is not None:
                self.last_disk_bytes = max(0, cur_disk)
            if new_dep_id == self.active_depot_id:
                return
            self.active_depot_id = new_dep_id
            self.depot_total_bytes = new_depot_est
            self.depot_bytes_done = 0
            self.depot_net_baseline = self.last_net_bytes
            self.depot_disk_baseline = self.last_disk_bytes

    def sample(
        self,
        now: float,
        cur_net: int | None,
        cur_disk: int,
        manifest_size: int = 0,
    ) -> tuple[bool, float, int, int, int, int, int]:
        """
        Update counters from current cumulative process net/disk measurements.
        Returns (did_advance, mbps, depot_done, depot_total, overall_done, overall_total, eta_sec).
        """
        with self._lock:
            if manifest_size > 0:
                self.depot_total_bytes = manifest_size
                self.depot_sizes[self.active_depot_id] = manifest_size
            if cur_net is not None:
                self.last_net_bytes = max(self.last_net_bytes, cur_net)
            self.last_disk_bytes = max(0, cur_disk)

            net_delta = max(0, cur_net - self.depot_net_baseline) if cur_net is not None else 0
            disk_delta = max(0, cur_disk - self.depot_disk_baseline)
            cur_depot_b = max(net_delta, disk_delta)
            tot = self.depot_total_bytes
            if tot > 0:
                cur_depot_b = min(cur_depot_b, tot)

            did_advance = cur_depot_b > self.depot_bytes_done
            if cur_depot_b > self.depot_bytes_done:
                self.depot_bytes_done = cur_depot_b

            ov_done = self.completed_overall_bytes + self.depot_bytes_done
            ov_total = max(self.overall_est_total, self.completed_overall_bytes + tot, ov_done)

            raw_session_b = max(
                self.last_net_bytes,
                max(0, cur_disk - self.initial_disk_bytes),
            )
            inst_mbps = 0.0
            if self._prev_raw_bytes is not None and self._prev_t is not None and now > self._prev_t:
                delta_b = max(0, raw_session_b - self._prev_raw_bytes)
                inst_mbps = delta_b / (now - self._prev_t) / (1024.0 * 1024.0)
                self._ema_mbps = inst_mbps if self._ema_mbps is None else (0.6 * inst_mbps + 0.4 * self._ema_mbps)
            self._prev_raw_bytes = raw_session_b
            self._prev_t = now

            mbps = self._ema_mbps if self._ema_mbps is not None else inst_mbps
            eta_sec = -1
            if mbps >= 0.05 and ov_total > ov_done:
                eta_sec = int((ov_total - ov_done) / (mbps * 1024.0 * 1024.0))

            return did_advance, mbps, self.depot_bytes_done, tot, ov_done, ov_total, eta_sec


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
    global ACTIVE_PROC, ACTIVE_PROC_UNCONFIRMED, _SPAWN_GUARD_ACTIVE, _PENDING_SIGNAL, TEARDOWN_IN_PROGRESS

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
    eof_wait_sec = float(os.environ.get("SIL_MW3_EOF_WAIT_SEC", "15"))

    master, slave = pty.openpty()
    try:
        try:
            attrs = termios.tcgetattr(slave)
            attrs[3] &= ~termios.ECHO
            termios.tcsetattr(slave, termios.TCSANOW, attrs)
        except Exception:
            pass
        baseline_disk = scan_allocated_bytes(stage_dir)
    except BaseException:
        for fd in (master, slave):
            try:
                os.close(fd)
            except OSError:
                pass
        raise

    # Close the signal race between Popen() and ACTIVE_PROC registration (H7).
    _PENDING_SIGNAL = None
    _SPAWN_GUARD_ACTIVE = True
    ACTIVE_PROC_UNCONFIRMED = False
    proc: subprocess.Popen | None = None
    try:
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
        ACTIVE_PROC = proc
        _write_session_meta(
            session_dir,
            os.getpid(),
            child_pgid=proc.pid,
            child_exe=os.path.basename(dd_bin),
            unconfirmed=False,
        )
    except BaseException:
        try:
            os.close(master)
        except OSError:
            pass
        raise
    finally:
        _SPAWN_GUARD_ACTIVE = False
        try:
            os.close(slave)
        except OSError:
            pass

    if _PENDING_SIGNAL is not None:
        sig = _PENDING_SIGNAL
        _PENDING_SIGNAL = None
        try:
            os.close(master)
        except OSError:
            pass
        TEARDOWN_IN_PROGRESS = True
        raise _CancelledBySignal(sig)

    total_depots = len(DEPOTS)
    first_dep = pending_depots[0]
    active_depot_id = first_dep[0]
    active_depot_idx, _, active_depot_label, active_depot_est = DEPOT_BY_ID[active_depot_id]

    tracker = DepotTelemetryTracker(
        first_depot_id=active_depot_id,
        first_depot_est=active_depot_est,
        prior_done_bytes=prior_done_bytes,
        overall_est_total=overall_est_total,
        initial_disk_bytes=baseline_disk,
        initial_net_bytes=0,
    )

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
    phase_hint = ["connecting"]
    completed_in_run: set[str] = set()
    active_state = [active_depot_id, active_depot_idx, active_depot_label, prior_done_bytes]

    start_mono = time.monotonic()
    last_activity_mono = [start_mono]
    last_buf_change_mono = start_mono

    def mark_activity() -> None:
        last_activity_mono[0] = time.monotonic()

    def telemetry_loop():
        prev_read = None
        prev_read_t = None
        while not stop_telemetry.wait(1.0):
            if proc.poll() is not None:
                break
            now = time.time()
            cur_dep_id = tracker.get_active_depot_id()
            cur_man_id = EXPECTED_DEPOTS.get(cur_dep_id, "")
            mf_sz = read_manifest_compressed_size(stage_dir, cur_dep_id, cur_man_id)
            net_b = read_proc_net_in(proc.pid)
            cur_disk = scan_allocated_bytes(stage_dir)
            did_advance, mbps, cur_b, tot, ov_done, ov_total, eta_sec = tracker.sample(
                now=now,
                cur_net=net_b,
                cur_disk=cur_disk,
                manifest_size=mf_sz,
            )
            active_state[3] = tracker.get_completed_overall_bytes()

            if did_advance:
                mark_activity()

            if cur_b > 0 or phase_hint[0] == "downloading":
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
                        val_mbps = 0.0
                        if prev_read is not None and prev_read_t is not None and now > prev_read_t:
                            val_mbps = max(0.0, (r_b - prev_read) / (now - prev_read_t) / (1024.0 * 1024.0))
                        prev_read = r_b
                        prev_read_t = now
                        tot = tracker.get_depot_total_bytes()
                        ov_base = tracker.get_completed_overall_bytes()
                        ov_tot = tracker.get_overall_total_bytes()
                        emit(
                            f"MW3_EVENT|SPEED|{val_mbps:.1f}|{r_b}|{tot}|{ov_base}|{ov_tot}|-1|validating"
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
            cur_disk = scan_allocated_bytes(stage_dir)
            tracker.on_switch_depot(dep_id, est, cur_net=None, cur_disk=cur_disk)
            active_depot_id = dep_id
            active_depot_idx = idx
            active_depot_label = label
            active_depot_est = est
            last_pct = 0.0
            active_state[0] = dep_id
            active_state[1] = idx
            active_state[2] = label
            active_state[3] = tracker.get_completed_overall_bytes()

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

        def _completed_other_count(cur_dep_id: str) -> int:
            return sum(
                1
                for dep_k, man_k in EXPECTED_DEPOTS.items()
                if dep_k != cur_dep_id and (dep_k in completed_in_run or done_depots.get(dep_k) == man_k)
            )

        # Depot manifest preparation (upstream fetches manifests for ALL depots before transfer starts).
        # Never mark a previous depot complete or jump overall percent during manifest preparation.
        m_proc = PROC_DEPOT_RE.search(clean)
        if m_proc:
            mark_auth_cleared()
            dep_id = m_proc.group(1)
            if dep_id in DEPOT_BY_ID:
                p_idx, _, p_label, _ = DEPOT_BY_ID[dep_id]
                done_cnt = sum(
                    1
                    for dep_k, man_k in EXPECTED_DEPOTS.items()
                    if dep_k in completed_in_run or done_depots.get(dep_k) == man_k
                )
                overall = (done_cnt / max(1, total_depots)) * 100.0
                emit(
                    f"MW3_EVENT|PROGRESS|{p_idx}|{total_depots}|{dep_id}|{p_label}|{overall:.1f}|0.0|Preparing depot {dep_id}"
                )
            return False

        m_dl = DL_DEPOT_RE.search(clean)
        if m_dl:
            mark_auth_cleared()
            dep_id = m_dl.group(1)
            switch_active_depot(dep_id)
            phase_hint[0] = "downloading"
            emit(f"MW3_EVENT|STAGE|downloading|Downloading Depot {active_depot_idx} of {total_depots}: {active_depot_label}")
            overall = ((_completed_other_count(active_depot_id) + last_pct / 100.0) / max(1, total_depots)) * 100.0
            emit(
                f"MW3_EVENT|PROGRESS|{active_depot_idx}|{total_depots}|{active_depot_id}|{active_depot_label}|{overall:.1f}|{last_pct:.1f}|Downloading depot {active_depot_id}"
            )
            return False

        m_done = DONE_DEPOT_RE.search(clean)
        if m_done:
            dep_id = m_done.group(1)
            dl_bytes = int(m_done.group(2)) if m_done.group(2).isdigit() else 0
            if dep_id in EXPECTED_DEPOTS:
                switch_active_depot(dep_id)
                man_id = EXPECTED_DEPOTS[dep_id]
                manifest_dir = os.path.join(stage_dir, ".DepotDownloader")
                mpath = os.path.join(manifest_dir, f"{dep_id}_{man_id}.manifest")
                parsed = parse_steam_depot_manifest(mpath)
                if parsed is not None and str(parsed[0]) == dep_id and str(parsed[1]) == man_id:
                    completed_in_run.add(dep_id)
                    in_progress.discard(dep_id)
                    done_depots[dep_id] = man_id
                    state["in_progress"] = sorted(in_progress)
                    dep_bytes_map = state.setdefault("depot_bytes", {})
                    if isinstance(dep_bytes_map, dict):
                        actual_dep_bytes = sum(
                            sz
                            for _, sz, fl, _ in parsed[2]
                            if not (fl & (DEPOT_FILE_FLAG_DIRECTORY | DEPOT_FILE_FLAG_SYMLINK))
                        )
                        dep_bytes_map[dep_id] = actual_dep_bytes
                    save_state(stage_dir, state)
                cur_disk = scan_allocated_bytes(stage_dir)
                tracker.on_depot_completed(dep_id, downloaded_bytes=dl_bytes, cur_net=None, cur_disk=cur_disk)
                active_state[3] = tracker.get_completed_overall_bytes()
                done_cnt = sum(
                    1
                    for dep_k, man_k in EXPECTED_DEPOTS.items()
                    if dep_k == dep_id or dep_k in completed_in_run or done_depots.get(dep_k) == man_k
                )
                overall = (done_cnt / max(1, total_depots)) * 100.0
                emit(
                    f"MW3_EVENT|PROGRESS|{active_depot_idx}|{total_depots}|{active_depot_id}|{active_depot_label}|{overall:.1f}|100.0|Depot {dep_id} complete"
                )
            return False

        m_pre = PREALLOC_RE.match(stripped)
        if m_pre:
            mark_auth_cleared()
            phase_hint[0] = "allocating"
            rel = shorten_safe_stage_relpath(m_pre.group(1), stage_dir, install_dir)
            overall = ((_completed_other_count(active_depot_id) + last_pct / 100.0) / max(1, total_depots)) * 100.0
            emit(
                f"MW3_EVENT|PROGRESS|{active_depot_idx}|{total_depots}|{active_depot_id}|{active_depot_label}|{overall:.1f}|{last_pct:.1f}|Pre-allocating {rel}"
            )
            return False

        m_val = VALIDATE_RE.match(stripped)
        if m_val:
            mark_auth_cleared()
            phase_hint[0] = "validating"
            rel = shorten_safe_stage_relpath(m_val.group(1), stage_dir, install_dir)
            overall = ((_completed_other_count(active_depot_id) + last_pct / 100.0) / max(1, total_depots)) * 100.0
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
                overall = ((_completed_other_count(active_depot_id) + pct / 100.0) / max(1, total_depots)) * 100.0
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
    terminated_ok = True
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
                if process_line(buf):
                    abort_early = True
            flush_qr_if_ready()

        # M16: NEVER call unbounded proc.wait() after PTY EOF / EIO.
        if not abort_early:
            try:
                rc = proc.wait(timeout=max(0.5, eof_wait_sec))
            except subprocess.TimeoutExpired:
                generic_error = (
                    "DepotDownloader closed its terminal output without exiting in time. "
                    "Retry to resume."
                )
                abort_early = True
                terminated_ok = terminate_process_group(proc)
                rc = 124
        else:
            terminated_ok = terminate_process_group(proc)
            rc = 124
    finally:
        stop_telemetry.set()
        telemetry_thread.join(timeout=1.5)
        if not terminate_process_group(proc):
            terminated_ok = False
            ACTIVE_PROC_UNCONFIRMED = True
            _write_session_meta(
                session_dir,
                os.getpid(),
                child_pgid=proc.pid,
                child_exe=os.path.basename(dd_bin),
                unconfirmed=True,
            )
        else:
            ACTIVE_PROC = None
            ACTIVE_PROC_UNCONFIRMED = False
            _write_session_meta(
                session_dir,
                os.getpid(),
                child_pgid=0,
                child_exe="",
                unconfirmed=False,
            )
        try:
            os.close(master)
        except OSError:
            pass

    if not terminated_ok:
        generic_error = (
            "Could not confirm termination of the DepotDownloader process group; "
            "preserving temporary Steam session folder to avoid racing a live process."
        )
        return False, generic_error, False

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
                stage_dir, manifest_dir, dep_id, man_id, overridden_paths=claimed_by_later, verify_hashes=True
            )
            if not ok_dep:
                generic_error = dep_err
                rc = 1
                break
            parsed = parse_steam_depot_manifest(os.path.join(manifest_dir, f"{dep_id}_{man_id}.manifest"))
            if parsed is not None:
                dep_bytes_map = state.setdefault("depot_bytes", {})
                actual_dep_bytes = 0
                for raw_name, sz, flags, _ in parsed[2]:
                    if flags & (DEPOT_FILE_FLAG_DIRECTORY | DEPOT_FILE_FLAG_SYMLINK):
                        continue
                    actual_dep_bytes += sz
                    rel = _normalize_manifest_relpath(raw_name)
                    if rel:
                        claimed_by_later.add(rel.lower())
                if isinstance(dep_bytes_map, dict):
                    dep_bytes_map[dep_id] = actual_dep_bytes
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
    global ACTIVE_SESSION_DIR, ACTIVE_STAGE_DIR, ACTIVE_INSTALL_DIR, ACTIVE_DONE_DEPOTS, ACTIVE_PROC, ACTIVE_PROC_UNCONFIRMED, TEARDOWN_IN_PROGRESS

    _install_signal_handlers()

    ap = argparse.ArgumentParser()
    ap.add_argument("--sweep-sessions", action="store_true", help="Sweep abandoned temporary Steam sessions and exit")
    ap.add_argument("--validate-dir", default="", help="Validate a target MW3 directory path and exit 0/1")
    ap.add_argument("--count-completed", default="", help="Count verified resumable depots in a target dir's stage")
    ap.add_argument("--is-resumable", default="", help="Exit 0 if target dir has a valid owned resumable stage")
    ap.add_argument("--dd", default="", help="Path to native DepotDownloader binary")
    ap.add_argument("--dir", default="", help="Unified target MW3 directory")
    ap.add_argument("--steam-prefix", default="", help="Path to Siliconium prefix-steam")
    ap.add_argument("--cache-dir", default="", help="Directory for private 0700 ephemeral session dirs")
    ap.add_argument("--settings", default="", help="Path to Siliconium settings.conf")
    ap.add_argument("--plutonium-root", default="", help="Path to Plutonium AppData folder")
    ap.add_argument("--plutonium-prefix", default="", help="Path to Plutonium Wine prefix")
    ap.add_argument("--kit", default="", help="Path to Siliconium kit directory")
    ap.add_argument("--qr", action="store_true", help="Sign in with Steam QR code (always used for zero argv leaks)")
    ap.add_argument("--revalidate", action="store_true", help="Re-verify and repair all depots")
    ap.add_argument("--max-downloads", type=int, default=16)
    args = ap.parse_args()

    if args.sweep_sessions:
        cache_base = args.cache_dir if args.cache_dir else tempfile.gettempdir()
        sessions_root = os.path.join(cache_base, SESSIONS_SUBDIR)
        _, sweep_errs = sweep_abandoned_sessions(cache_base, sessions_root)
        return 1 if sweep_errs else 0

    if args.validate_dir:
        ok, _, err = validate_destination_dir(args.validate_dir, args.steam_prefix)
        if not ok:
            emit(f"ERROR: {err}")
            return 1
        return 0

    if args.count_completed:
        stage_dir = os.path.join(args.count_completed, STAGE_DIR_NAME)
        ok_own, _ = validate_stage_ownership(stage_dir, args.count_completed)
        if not ok_own:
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
                ok_dep, _ = verify_depot_manifest_files(stage_dir, mdir, dep_id, man_id, verify_hashes=False)
                if ok_dep:
                    count += 1
        print(count)
        return 0

    if args.is_resumable:
        stage_dir = os.path.join(args.is_resumable, STAGE_DIR_NAME)
        ok_own, _ = validate_stage_ownership(stage_dir, args.is_resumable)
        if not ok_own:
            return 1
        st = load_state(stage_dir)
        if st.get("last_verify_failed") or scan_allocated_bytes(stage_dir) > 0:
            return 0
        done_map = st.get("depots", {}) if isinstance(st.get("depots"), dict) else {}
        if any(done_map.get(d) == m for d, m in EXPECTED_DEPOTS.items()):
            return 0
        return 1

    # H7: Sweep abandoned private session directories IMMEDIATELY at startup
    # (BEFORE destination validation, stage preparation, or free-space checks!).
    cache_base = args.cache_dir if args.cache_dir else tempfile.gettempdir()
    sessions_root = os.path.join(cache_base, SESSIONS_SUBDIR)
    _, sweep_errs = sweep_abandoned_sessions(cache_base, sessions_root)
    if any("live downloader process group" in err for err in sweep_errs):
        emit(
            "ERROR: A previous DepotDownloader process is still running from an interrupted download. "
            "Stop any remaining DepotDownloader process and retry."
        )
        return 1

    if not args.dd or not args.dir:
        emit("ERROR: Missing --dd or --dir for Modern Warfare 3 download.")
        return 2

    ok_dir, install_dir, dir_err = validate_destination_dir(args.dir, args.steam_prefix)
    if not ok_dir:
        emit(f"ERROR: {dir_err}")
        return 1

    try:
        os.makedirs(install_dir, exist_ok=True)
    except OSError as exc:
        emit(f"ERROR: Could not prepare destination folder ({exc.strerror or exc}).")
        return 1

    ok_stage, stage_dir, stage_err = ensure_owned_stage_dir(install_dir)
    if not ok_stage:
        emit(f"ERROR: {stage_err}")
        return 1

    ACTIVE_INSTALL_DIR = install_dir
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

    try:
        os.makedirs(sessions_root, mode=0o700, exist_ok=True)
        os.chmod(sessions_root, 0o700)
    except OSError as exc:
        emit(f"ERROR: Could not prepare private temporary session directory ({exc.strerror or exc}).")
        return 1

    try:
        session_dir = tempfile.mkdtemp(prefix=f"sess-{os.getpid()}-", dir=sessions_root)
        os.chmod(session_dir, 0o700)
        _write_session_meta(session_dir, os.getpid(), child_pgid=0, unconfirmed=False)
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

                if ACTIVE_PROC is None:
                    cleanup_orphan_sparse_files(stage_dir, done_depots, install_dir)
                emit(f"ERROR: {dl_err}")
                return 1

        # 1. Verify staged 32-bit files + PE32 headers + pinned manifest completeness & SHA-1 BEFORE touching <dest>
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

        # 2. Transactionally merge ONLY manifest-listed files from stage_dir into <dest> (with .rollback/ journal!)
        emit("MW3_EVENT|STAGE|verifying|Installing verified files into destination folder...")
        ok_merge, merge_err = merge_stage_to_install(stage_dir, install_dir, keep_rollback=True)
        if not ok_merge:
            done_depots.clear()
            state["depots"] = done_depots
            state["last_verify_failed"] = True
            save_state(stage_dir, state)
            emit(f"ERROR: Could not finish installing verified files: {merge_err}")
            return 1

        # 3. Verify final merged destination against pinned manifests, SHA-1 hashes & PE32 rules
        ok_final, final_err = verify_iw5_folder(
            install_dir, manifest_dir=stage_manifest_dir, require_manifests=True
        )
        if not ok_final:
            rollback_merge(stage_dir, install_dir)
            done_depots.clear()
            state["depots"] = done_depots
            state["last_verify_failed"] = True
            save_state(stage_dir, state)
            emit(f"ERROR: Installed files failed final verification: {final_err}")
            return 1

        # 4. Durably commit the merge journal BEFORE removing .rollback/, journal, and staging folder (H2-B)
        ok_commit, commit_err = commit_merge_journal(stage_dir)
        if not ok_commit:
            emit(f"ERROR: Verified files were installed, but final merge commit failed ({commit_err}).")
            return 1
        rollback_dir = os.path.join(stage_dir, ROLLBACK_DIR_NAME)
        journal_path = os.path.join(stage_dir, MERGE_JOURNAL_FILE)
        _force_remove_tree(rollback_dir)
        if os.path.lexists(journal_path):
            try:
                os.unlink(journal_path)
            except OSError:
                pass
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

        # 6. Strictly link Plutonium config.json using explicit Plutonium WINEPREFIX + checked winpath.sh
        link_state, link_err = link_plutonium_config(
            args.kit, args.plutonium_root, install_dir, plutonium_prefix=args.plutonium_prefix
        )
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

        # Confirm ephemeral Steam session dir removal before reporting completion.
        if not cleanup_session_dir():
            return 1

        if link_state == "linked":
            emit("MW3_EVENT|STAGE|done|Downloaded and linked Modern Warfare 3 game files.")
            emit("MW3_EVENT|COMPLETE|linked")
        else:
            emit("MW3_EVENT|STAGE|done|Downloaded and verified Modern Warfare 3 game files. Complete Plutonium setup to link them.")
            emit("MW3_EVENT|COMPLETE|downloaded")
        return 0

    except _CancelledBySignal as exc:
        TEARDOWN_IN_PROGRESS = True
        term_ok = (not ACTIVE_PROC_UNCONFIRMED) and terminate_process_group(ACTIVE_PROC)
        if term_ok:
            ACTIVE_PROC = None
            ACTIVE_PROC_UNCONFIRMED = False
            if ACTIVE_STAGE_DIR:
                cleanup_orphan_sparse_files(ACTIVE_STAGE_DIR, ACTIVE_DONE_DEPOTS, ACTIVE_INSTALL_DIR)
            cleanup_session_dir()
        else:
            ACTIVE_PROC_UNCONFIRMED = True
            if ACTIVE_SESSION_DIR and ACTIVE_PROC is not None:
                _write_session_meta(ACTIVE_SESSION_DIR, os.getpid(), child_pgid=ACTIVE_PROC.pid, unconfirmed=True)
            emit(
                "ERROR: Could not confirm termination of DepotDownloader process group on cancellation; "
                "temporary Steam session folder was preserved to avoid racing a live process."
            )
        return 128 + exc.signum
    finally:
        TEARDOWN_IN_PROGRESS = True
        if ACTIVE_PROC is not None and not ACTIVE_PROC_UNCONFIRMED:
            if terminate_process_group(ACTIVE_PROC):
                ACTIVE_PROC = None
            else:
                ACTIVE_PROC_UNCONFIRMED = True
        cleanup_session_dir()


if __name__ == "__main__":
    sys.exit(main())
