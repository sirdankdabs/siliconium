#!/usr/bin/env python3
"""
Siliconium: Steam DepotDownloader orchestrator for Call of Duty: Black Ops 6
(Standalone Steam AppID 4384550).

Verified against live Steam PICS metadata (AppID 4384550, split out of Call of
Duty HQ 1938090 in July 2026; legacy DLC 2933620 redirects to AppID 4384550):
  - Base Game & Zombies (core, always included):
      * 4384552 (Main content: shared engine, Zombies, shared MP/SP assets, ~68.3 GiB)
      * 4384553 (Core executables & runtime binaries: cod-cod24.exe, DLLs, ~669 MiB)
      * 4384554 (English base localization, ~717 MiB)
      * Regional one-of: 4384871 | 4384872 | 4384873 (WW / SA-ME / JP, ~33-40 MiB)
  - Campaign (DLC 4384860):
      * 4384860 (Campaign content, ~36.1 GiB)
      * 4384874 (Campaign binaries: sp24/sp24-cod.exe, ~684 MiB)
      * 4384875 (English Campaign localization, ~921 MiB)
      * Regional one-of: 4384940 | 4384941 | 4384942 (WW / SA-ME / JP, ~28-36 MiB)
  - Multiplayer (DLC 4384870 - Multiplayer Pack 1):
      * 4384870 (Multiplayer Pack 1 content, ~26.7 GiB)
      * 4384944 (English Multiplayer localization, ~3.5 MiB)
      * Regional one-of: 4384959 | 4384960 | 4384961 (WW / SA-ME / JP, ~11 MiB)

Always fetches the latest public-branch manifests from Steam (no stale hardcoded
manifest IDs), resolves the user's regional depot automatically in one session,
streams structured BO6_EVENT|... lines for Siliconium's UI, and persists verified
depot manifests in <install_dir>/.siliconium-bo6-packs.json.
"""

from __future__ import annotations

import argparse
import codecs
import ctypes
import glob
import json
import os
import pty
import re
import select
import signal
import struct
import subprocess
import sys
import termios
import threading
import time
import zlib

APP_ID = "4384550"
BRANCH = "public"

# Verified AppID 4384550 depot layout (Steam PICS).
# Each pack has:
#   required: depots that MUST succeed for every Steam account owning the pack
#   regional_group: 3 region-specific variants (Worldwide / SA-ME / Japan);
#                   DepotDownloader downloads whichever 1 variant the account owns.
PACK_DEFS = {
    "zombies": {
        "label": "Base Game & Zombies",
        "required": ["4384552", "4384553", "4384554"],
        "regional_group": ("4384871", "4384872", "4384873"),
        "est_bytes": 74_850_000_000,
    },
    "multiplayer": {
        "label": "Multiplayer",
        "dlc_appid": "4384870",
        "required": ["4384870", "4384944"],
        "regional_group": ("4384959", "4384960", "4384961"),
        "est_bytes": 28_665_000_000,
    },
    "campaign": {
        "label": "Campaign",
        "dlc_appid": "4384860",
        "required": ["4384860", "4384874", "4384875"],
        "regional_group": ("4384940", "4384941", "4384942"),
        "est_bytes": 40_445_000_000,
    },
}

CORE_PACK_ORDER = ("zombies", "multiplayer", "campaign")

# Approximate compressed/uncompressed per-depot sizes (fallback until .manifest lands)
DEPOT_EST_BYTES = {
    "4384552": 72_813_652_272,
    "4384553": 491_952_416,
    "4384554": 640_734_304,
    "4384871": 41_715_392,
    "4384872": 41_220_832,
    "4384873": 34_433_696,
    "4384860": 38_461_793_200,
    "4384874": 469_775_104,
    "4384875": 885_688_448,
    "4384940": 36_882_432,
    "4384941": 29_263_472,
    "4384942": 30_639_504,
    "4384870": 28_576_868_912,
    "4384944": 3_415_280,
    "4384959": 11_218_704,
    "4384960": 11_218_480,
    "4384961": 11_218_992,
}

# Verified 14 extra languages matching BO7Language keys:
#   key -> (Display Title, base_depot, campaign_depot, multiplayer_depot)
LANGUAGES = {
    "italian": ("Italian", "4384557", "4384878", "4384947"),
    "spanish_eu": ("Spanish (EU)", "4384558", "4384879", "4384948"),
    "spanish_latam": ("Spanish (LATAM)", "4384862", "4384932", "4384951"),
    "french": ("French", "4384555", "4384876", "4384945"),
    "german": ("German", "4384556", "4384877", "4384946"),
    "polish": ("Polish", "4384867", "4384937", "4384956"),
    "portuguese_br": ("Portuguese (BR)", "4384861", "4384931", "4384950"),
    "russian": ("Russian", "4384868", "4384938", "4384957"),
    "arabic": ("Arabic", "4384865", "4384935", "4384954"),
    "korean": ("Korean", "4384559", "4384930", "4384949"),
    "japanese": ("Japanese", "4384866", "4384936", "4384955"),
    "chinese_simplified": ("Chinese (Simplified)", "4384864", "4384934", "4384953"),
    "chinese_traditional": ("Chinese (Traditional)", "4384863", "4384933", "4384952"),
    "thai": ("Thai", "4384869", "4384939", "4384958"),
}

PACK_FILE = ".siliconium-bo6-packs.json"
ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[a-zA-Z]")
PCT_RE = re.compile(r"^\s*(\d+(?:\.\d+)?)%\s+(.+?)\s*$")
PROC_DEPOT_RE = re.compile(r"Processing depot (\d+)\b")
DL_DEPOT_RE = re.compile(r"Downloading depot (\d+)\b")
MANIFEST_LINE_RE = re.compile(r"Manifest (\d+)\s*\(")
ALREADY_MANIFEST_RE = re.compile(r"Already have manifest (\d+) for depot (\d+)\b")
DONE_DEPOT_RE = re.compile(r"Depot (\d+) - Downloaded (\d+) bytes \((\d+) bytes uncompressed\)")
UNAVAIL_DEPOT_RE = re.compile(
    r"(?:Depot (\d+) is not available from this account|No valid depot key for (\d+))",
    re.IGNORECASE,
)

EMIT_LOCK = threading.Lock()


def emit(line: str) -> None:
    with EMIT_LOCK:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()


def read_proc_disk_io(pid: int) -> tuple[int, int] | None:
    """Zero-overhead macOS proc_pid_rusage(RUSAGE_INFO_V4) -> (bytes_read, bytes_written)."""
    try:
        lib = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
        buf = (ctypes.c_uint64 * 40)()
        rc = lib.proc_pid_rusage(ctypes.c_int(pid), ctypes.c_int(4), ctypes.byref(buf))
        if rc == 0:
            return int(buf[18]), int(buf[19])
    except Exception:
        pass
    return None


def find_latest_manifest_for_depot(install_dir: str, depot_id: str) -> tuple[str, str] | None:
    """Return (manifest_gid, manifest_path) for the newest cached manifest of depot_id."""
    dd_dir = os.path.join(install_dir, ".DepotDownloader")
    if not os.path.isdir(dd_dir):
        return None
    best_mtime = -1.0
    best: tuple[str, str] | None = None
    pat = re.compile(rf"^{re.escape(depot_id)}_(\d+)\.manifest$")
    try:
        for name in os.listdir(dd_dir):
            m = pat.match(name)
            if not m:
                continue
            full = os.path.join(dd_dir, name)
            try:
                st = os.lstat(full)
            except OSError:
                continue
            if os.path.islink(full) or not os.path.isfile(full) or st.st_size == 0:
                continue
            if st.st_mtime >= best_mtime:
                best_mtime = st.st_mtime
                best = (m.group(1), full)
    except OSError:
        return None
    return best


def read_manifest_compressed_size(install_dir: str, depot_id: str) -> int:
    """Read cb_disk_compressed from DepotDownloader's cached Steam .manifest header."""
    found = find_latest_manifest_for_depot(install_dir, depot_id)
    if not found:
        return DEPOT_EST_BYTES.get(depot_id, 0)
    _, path = found
    try:
        with open(path, "rb") as f:
            data = f.read()
        idx = data.find(struct.pack("<I", 0x1F4812BE))
        if idx == -1:
            return DEPOT_EST_BYTES.get(depot_id, 0)
        mlen = struct.unpack_from("<I", data, idx + 4)[0]
        meta = data[idx + 8 : idx + 8 + mlen]
        pos = 0
        fields = {}
        while pos < len(meta):
            tag = meta[pos]
            pos += 1
            fnum = tag >> 3
            wtype = tag & 7
            if wtype == 0:
                val = 0
                shift = 0
                while pos < len(meta):
                    b = meta[pos]
                    pos += 1
                    val |= (b & 0x7F) << shift
                    if not (b & 0x80):
                        break
                    shift += 7
                fields[fnum] = val
            else:
                break
        return int(fields.get(6) or fields.get(5) or DEPOT_EST_BYTES.get(depot_id, 0))
    except Exception:
        return DEPOT_EST_BYTES.get(depot_id, 0)


def read_proc_net_in(pid: int) -> int | None:
    """Read cumulative network bytes_in for a specific PID via macOS nettop."""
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


def load_state(install_dir: str) -> dict:
    p = os.path.join(install_dir, PACK_FILE)
    try:
        with open(p, "r", encoding="utf-8") as f:
            data = json.load(f)
            if isinstance(data, dict):
                data.setdefault("app_id", APP_ID)
                data.setdefault("depots", {})
                data.setdefault("packs", [])
                data.setdefault("languages", [])
                return data
    except Exception:
        pass
    return {"app_id": APP_ID, "depots": {}, "packs": [], "languages": []}


def is_pack_complete(pack_key: str, done_depots: dict[str, str]) -> bool:
    pdef = PACK_DEFS[pack_key]
    if not all(d in done_depots for d in pdef["required"]):
        return False
    reg = pdef.get("regional_group", ())
    if reg and not any(d in done_depots for d in reg):
        return False
    return True


def recompute_packs(state: dict) -> dict:
    done_depots = state.get("depots", {})
    if not isinstance(done_depots, dict):
        done_depots = {}
        state["depots"] = done_depots
    packs = []
    for key in CORE_PACK_ORDER:
        if is_pack_complete(key, done_depots):
            packs.append(key)
    if len(packs) == len(CORE_PACK_ORDER):
        packs.append("everything")
    langs = []
    has_campaign = "campaign" in packs
    has_mp = "multiplayer" in packs
    for lkey, (_, base_d, sp_d, mp_d) in LANGUAGES.items():
        if base_d not in done_depots:
            continue
        if has_campaign and sp_d not in done_depots:
            continue
        if has_mp and mp_d not in done_depots:
            continue
        langs.append(lkey)
    state["app_id"] = APP_ID
    state["packs"] = packs
    state["languages"] = langs
    return state


def save_state(install_dir: str, state: dict) -> None:
    recompute_packs(state)
    os.makedirs(install_dir, exist_ok=True)
    p = os.path.join(install_dir, PACK_FILE)
    tmp = f"{p}.tmp.{os.getpid()}"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(state, f, indent=2, sort_keys=True)
        f.write("\n")
    os.replace(tmp, p)


def detect_cached_username(xdg_data_home: str) -> str:
    """Extract cached Steam username from DepotDownloader's IsolatedStorage account.config."""
    if not xdg_data_home or not os.path.isdir(xdg_data_home):
        return ""
    candidates = glob.glob(os.path.join(xdg_data_home, "**", "account.config"), recursive=True)
    candidates.sort(key=lambda p: os.path.getmtime(p), reverse=True)
    for path in candidates:
        try:
            with open(path, "rb") as f:
                raw = f.read()
            if not raw:
                continue
            try:
                blob = zlib.decompress(raw, -zlib.MAX_WBITS)
            except Exception:
                blob = raw
            m = re.search(rb"([a-zA-Z0-9_.-]{3,64})[^\x20-\x7e]{1,8}eyJ[A-Za-z0-9_-]{10,}", blob)
            if m:
                return m.group(1).decode("ascii", errors="ignore")
        except Exception:
            continue
    return ""


def parse_qr_block(lines: list[str]):
    """Convert DepotDownloader's full-block (`██` / `  `) QR text into (width, height, bitstring)."""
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


def parse_pack_spec(spec: str, state: dict) -> tuple[list[str], list[str], str]:
    """
    Parse --pack specification.
    Accepts:
      - "everything"
      - single pack: "zombies" | "multiplayer" | "campaign" | "core"
      - comma-separated multi-select: "zombies,multiplayer", "zombies,campaign", etc.
      - language packs: "lang:<key>" (alone or combined with core/DLC packs)
    Returns (selected_core_packs, selected_langs, human_label).
    Always ensures "zombies" (Base Game & Zombies core) is included whenever any
    core/DLC pack is requested so BO6 always boots cleanly.
    """
    tokens = [t.strip().lower() for t in spec.split(",") if t.strip()]
    if not tokens:
        raise ValueError("No Black Ops 6 packs were selected.")

    selected_packs: list[str] = []
    selected_langs: list[str] = []
    for tok in tokens:
        if tok == "everything":
            for k in CORE_PACK_ORDER:
                if k not in selected_packs:
                    selected_packs.append(k)
        elif tok in ("core", "base", "zombies"):
            if "zombies" not in selected_packs:
                selected_packs.append("zombies")
        elif tok in ("multiplayer", "mp"):
            if "multiplayer" not in selected_packs:
                selected_packs.append("multiplayer")
        elif tok in ("campaign", "sp"):
            if "campaign" not in selected_packs:
                selected_packs.append("campaign")
        elif tok.startswith("lang:"):
            lkey = tok.split(":", 1)[1]
            if lkey not in LANGUAGES:
                raise ValueError(f"Unknown language pack: {lkey}")
            if lkey not in selected_langs:
                selected_langs.append(lkey)
        else:
            raise ValueError(f"Unknown Black Ops 6 pack: {tok}")

    # Any playable mode requires Base Game & Zombies core depots (cod-cod24.exe & base content).
    if selected_packs and "zombies" not in selected_packs:
        selected_packs.insert(0, "zombies")
    # Preserve canonical order: zombies -> multiplayer -> campaign
    selected_packs = [k for k in CORE_PACK_ORDER if k in selected_packs]

    # Build human-readable label
    if len(selected_packs) == len(CORE_PACK_ORDER) and not selected_langs:
        label = "Everything (All Packs)"
    elif selected_packs and not selected_langs:
        label = " + ".join(PACK_DEFS[k]["label"] for k in selected_packs)
    elif selected_langs and not selected_packs:
        if len(selected_langs) == 1:
            label = f"{LANGUAGES[selected_langs[0]][0]} Language"
        else:
            label = ", ".join(LANGUAGES[k][0] for k in selected_langs) + " Languages"
    else:
        parts = [PACK_DEFS[k]["label"] for k in selected_packs] + [
            f"{LANGUAGES[k][0]} Language" for k in selected_langs
        ]
        label = " + ".join(parts)

    return selected_packs, selected_langs, label


def build_depot_plan(
    selected_packs: list[str],
    selected_langs: list[str],
    state: dict,
    install_dir: str,
    revalidate: bool,
) -> tuple[list[str], set[str], list[tuple[str, ...]]]:
    """
    Build the deduplicated list of Depot IDs to pass to DepotDownloader.
    Returns (ordered_depot_ids, required_depot_ids, required_regional_groups).
    """
    done_depots = state.get("depots", {}) if isinstance(state.get("depots"), dict) else {}
    installed_packs = set(state.get("packs", [])) if isinstance(state.get("packs"), list) else set()
    installed_langs = list(state.get("languages", [])) if isinstance(state.get("languages"), list) else []

    effective_packs = installed_packs | set(selected_packs)
    ordered: list[str] = []
    required_depots: set[str] = set()
    regional_groups: list[tuple[str, ...]] = []

    def add_depot(did: str) -> None:
        if did not in ordered:
            ordered.append(did)

    def depot_verified(did: str) -> bool:
        if revalidate:
            return False
        if did not in done_depots:
            return False
        return find_latest_manifest_for_depot(install_dir, did) is not None

    for pkey in selected_packs:
        pdef = PACK_DEFS[pkey]
        for did in pdef["required"]:
            if not depot_verified(did):
                add_depot(did)
                required_depots.add(did)
        reg = pdef.get("regional_group", ())
        if reg:
            reg_done = (not revalidate) and any(depot_verified(d) for d in reg)
            if not reg_done:
                for did in reg:
                    add_depot(did)
                regional_groups.append(reg)

    # Extra languages: include base depot always, plus Campaign/MP language depots
    # for every DLC pack that is installed or selected in this run.
    langs_to_process = list(selected_langs)
    # If the user previously installed an extra language and is now adding Campaign or MP,
    # pull that language's Campaign/MP localization depot too so localization stays complete.
    if selected_packs:
        for lkey in installed_langs:
            if lkey in LANGUAGES and lkey not in langs_to_process:
                langs_to_process.append(lkey)

    for lkey in langs_to_process:
        _, base_d, sp_d, mp_d = LANGUAGES[lkey]
        lang_depots = [base_d]
        if "campaign" in effective_packs:
            lang_depots.append(sp_d)
        if "multiplayer" in effective_packs:
            lang_depots.append(mp_d)
        for did in lang_depots:
            if not depot_verified(did):
                add_depot(did)
                required_depots.add(did)

    return ordered, required_depots, regional_groups


def cleanup_orphan_sparse_files(install_dir: str, completed_depots: dict[str, str] | None = None) -> int:
    """Remove 0-block pre-allocated sparse files left behind by a cancelled DepotDownloader run."""
    removed = 0
    if os.path.isdir(install_dir):
        for root, dirs, files in os.walk(install_dir):
            # Never walk inside DepotDownloader's metadata dir or symlinks
            dirs[:] = [
                d for d in dirs
                if d != ".DepotDownloader" and not os.path.islink(os.path.join(root, d))
            ]
            for name in files:
                p = os.path.join(root, name)
                try:
                    st = os.lstat(p)
                except OSError:
                    continue
                if not os.path.isfile(p) or os.path.islink(p):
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
        dd_dir = os.path.join(install_dir, ".DepotDownloader")
        if os.path.isdir(dd_dir):
            try:
                for name in os.listdir(dd_dir):
                    m = re.match(r"^(\d+)_(\d+)\.manifest(?:\.sha)?$", name)
                    if not m:
                        continue
                    dep_id, man_id = m.group(1), m.group(2)
                    if completed_depots.get(dep_id) != man_id:
                        try:
                            os.unlink(os.path.join(dd_dir, name))
                        except OSError:
                            pass
            except OSError:
                pass
    return removed


def run_multi_depot_session(
    dd_bin: str,
    install_dir: str,
    depot_ids: list[str],
    required_depots: set[str],
    regional_groups: list[tuple[str, ...]],
    pack_spec: str,
    pack_label: str,
    auth_mode: str,
    username: str,
    password: str,
    no_mobile: bool,
    max_downloads: int,
    work_dir: str,
    xdg_data_home: str,
    use_cached_token: bool,
    validate: bool,
    state: dict,
) -> tuple[bool, str, str]:
    """Run one DepotDownloader multi-depot invocation for AppID 4384550 (latest manifests)."""
    regional_all = {d for grp in regional_groups for d in grp}
    # Effective depot count shown in UI: every required depot + 1 regional depot per group
    effective_total = max(1, len(required_depots) + len(regional_groups))

    cmd = [
        dd_bin,
        "-app", APP_ID,
        "-depot", *depot_ids,
        "-branch", BRANCH,
        "-os", "windows",
        "-osarch", "64",
        "-dir", install_dir,
        "-max-downloads", str(max_downloads),
    ]
    if validate:
        cmd.append("-validate")
    if auth_mode == "qr" and not use_cached_token:
        cmd.extend(["-qr", "-remember-password"])
    else:
        if username:
            cmd.extend(["-username", username, "-remember-password"])
        else:
            cmd.extend(["-qr", "-remember-password"])
        if no_mobile:
            cmd.append("-no-mobile")

    env = os.environ.copy()
    env.pop("SIL_BO6_PASSWORD", None)
    env["XDG_DATA_HOME"] = xdg_data_home
    env["XDG_CONFIG_HOME"] = xdg_data_home
    env["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1"
    env["TERM"] = "dumb"

    os.makedirs(work_dir, exist_ok=True)
    os.makedirs(xdg_data_home, exist_ok=True)
    os.chmod(xdg_data_home, 0o700)

    master, slave = pty.openpty()
    try:
        attrs = termios.tcgetattr(slave)
        attrs[3] &= ~termios.ECHO
        termios.tcsetattr(slave, termios.TCSANOW, attrs)
    except Exception:
        pass

    proc = subprocess.Popen(
        cmd,
        stdin=slave,
        stdout=slave,
        stderr=slave,
        cwd=work_dir,
        env=env,
        close_fds=True,
        start_new_session=True,
    )
    os.close(slave)

    cancelled = [False]

    def handle_term(signum, frame):
        cancelled[0] = True
        try:
            os.killpg(proc.pid, signal.SIGTERM)
        except OSError:
            try:
                proc.terminate()
            except OSError:
                pass
        sys.exit(128 + signum)

    prev_sigterm = signal.signal(signal.SIGTERM, handle_term)
    prev_sigint = signal.signal(signal.SIGINT, handle_term)
    prev_sighup = signal.signal(signal.SIGHUP, handle_term)

    buf = ""
    utf8_dec = codecs.getincrementaldecoder("utf-8")(errors="replace")
    qr_collecting = False
    qr_lines: list[str] = []
    qr_last_line_time = 0.0
    password_sent = False
    auth_cleared = False
    last_error = ""
    unavailable_depots: dict[str, str] = {}
    completed_this_run: dict[str, str] = {}
    seen_manifests: dict[str, str] = {}
    current_depot = [""]
    current_idx = [0]
    depot_order_seen: list[str] = []
    last_pct = [0.0]
    last_emit_t = [0.0]
    stdin_fd = sys.stdin.fileno()
    stdin_open = True
    stop_telemetry = threading.Event()
    phase_hint = ["connecting"]
    depot_total_bytes = [0]
    depot_net_base = [0]
    last_net_raw = [0]

    done_depots = state.setdefault("depots", {})
    in_progress = set(state.get("in_progress", []))

    def record_depot_done(dep_id: str) -> None:
        man_id = seen_manifests.get(dep_id, "")
        if not man_id:
            found = find_latest_manifest_for_depot(install_dir, dep_id)
            if found:
                man_id = found[0]
        if not man_id:
            man_id = "latest"
        completed_this_run[dep_id] = man_id
        done_depots[dep_id] = man_id
        in_progress.discard(dep_id)
        state["in_progress"] = sorted(in_progress)
        save_state(install_dir, state)

    def telemetry_loop():
        prev_net = None
        prev_net_t = None
        ema_mbps = None
        prev_read = None
        prev_read_t = None
        tracked_depot = ""
        while not stop_telemetry.wait(1.5):
            if proc.poll() is not None:
                break
            now = time.time()
            cur_dep = current_depot[0]
            if cur_dep and cur_dep != tracked_depot:
                tracked_depot = cur_dep
                depot_total_bytes[0] = read_manifest_compressed_size(install_dir, cur_dep)
                depot_net_base[0] = last_net_raw[0]
            elif cur_dep and depot_total_bytes[0] <= 0:
                depot_total_bytes[0] = read_manifest_compressed_size(install_dir, cur_dep)

            net_b = read_proc_net_in(proc.pid)
            if net_b is not None and net_b > 0:
                last_net_raw[0] = net_b
                dep_net = max(0, net_b - depot_net_base[0])
                inst_mbps = 0.0
                if prev_net is not None and prev_net_t is not None and now > prev_net_t:
                    inst_mbps = max(0.0, (net_b - prev_net) / (now - prev_net_t) / (1024.0 * 1024.0))
                    ema_mbps = inst_mbps if ema_mbps is None else (0.6 * inst_mbps + 0.4 * ema_mbps)
                prev_net = net_b
                prev_net_t = now
                mbps = ema_mbps if ema_mbps is not None else inst_mbps
                tot = depot_total_bytes[0]
                eta_sec = -1
                depot_pct_live = -1.0
                if tot > 0:
                    depot_pct_live = min(99.9, (dep_net / float(tot)) * 100.0)
                    if mbps >= 0.1 and tot > dep_net:
                        eta_sec = int((tot - dep_net) / (mbps * 1024.0 * 1024.0))
                emit(f"BO6_EVENT|SPEED|{mbps:.1f}|{dep_net}|{tot}|{depot_pct_live:.1f}|{eta_sec}|downloading")
            else:
                io = read_proc_disk_io(proc.pid)
                if io is not None:
                    r_b, w_b = io
                    if phase_hint[0] == "validating" or (r_b > 32 * 1024 * 1024 and w_b < 8 * 1024 * 1024):
                        mbps = 0.0
                        if prev_read is not None and prev_read_t is not None and now > prev_read_t:
                            mbps = max(0.0, (r_b - prev_read) / (now - prev_read_t) / (1024.0 * 1024.0))
                        prev_read = r_b
                        prev_read_t = now
                        tot = depot_total_bytes[0]
                        emit(f"BO6_EVENT|SPEED|{mbps:.1f}|{r_b}|{tot}|-1.0|-1|validating")

    telemetry_thread = threading.Thread(target=telemetry_loop, daemon=True)
    telemetry_thread.start()

    def flush_qr_if_ready():
        nonlocal qr_collecting, qr_lines
        if qr_collecting and qr_lines:
            parsed = parse_qr_block(qr_lines)
            if parsed:
                w, h, bits = parsed
                emit(f"BO6_EVENT|QR|{w}|{h}|{bits}")
                emit(f"==> Scan the Steam QR code to start {pack_label}")
            qr_collecting = False
            qr_lines = []

    def switch_active_depot(dep_id: str) -> None:
        if dep_id not in depot_order_seen:
            depot_order_seen.append(dep_id)
        current_depot[0] = dep_id
        current_idx[0] = min(effective_total, len(depot_order_seen))
        last_pct[0] = 0.0
        depot_total_bytes[0] = read_manifest_compressed_size(install_dir, dep_id)

    def process_line(raw_line: str, is_prompt: bool = False):
        nonlocal qr_collecting, qr_lines, qr_last_line_time, password_sent, auth_cleared, last_error
        clean = ANSI_RE.sub("", raw_line).rstrip("\r\n")
        stripped = clean.strip()

        if qr_collecting:
            if "█" in clean:
                qr_lines.append(clean)
                qr_last_line_time = time.time()
                return
            elif stripped == "":
                if qr_lines and (time.time() - qr_last_line_time > 0.15):
                    flush_qr_if_ready()
                return
            else:
                flush_qr_if_ready()

        if "Use the Steam Mobile App to sign in with this QR code" in clean or "The QR code has changed" in clean:
            qr_collecting = True
            qr_lines = []
            qr_last_line_time = time.time()
            return

        if "Enter account password for" in clean:
            if password and not password_sent:
                password_sent = True
                try:
                    os.write(master, (password + "\n").encode("utf-8"))
                except OSError:
                    pass
            elif not password_sent:
                emit("BO6_EVENT|AUTH_PASSWORD|Enter your Steam password")
            return

        if "Use the Steam Mobile App to confirm your sign in" in clean:
            emit("BO6_EVENT|AUTH_MOBILE|Approve the sign-in request in your Steam Mobile App")
            emit("==> Approve sign-in in your Steam Mobile App…")
            return

        if (
            "Please enter your 2-factor auth code" in clean
            or "Please enter your 2 factor auth code" in clean
            or "Please enter the auth code sent to the email" in clean
        ):
            emit(f"BO6_EVENT|AUTH_CODE|{stripped}")
            emit("==> Waiting for Steam Guard code…")
            return

        if any(
            tok in clean
            for tok in (
                "Got session token!",
                "Using Steam3 suggested CellID",
                "Processing depot",
                "Downloading depot",
                "Pre-allocating",
                "Validating",
            )
        ):
            if not auth_cleared:
                auth_cleared = True
                emit(f"BO6_EVENT|AUTH_OK|{username}")

        m_unavail = UNAVAIL_DEPOT_RE.search(stripped)
        if m_unavail:
            dep_u = m_unavail.group(1) or m_unavail.group(2)
            unavailable_depots[dep_u] = stripped
            # Unlicensed regional siblings are completely normal (every Steam account owns 1 of 3).
            if dep_u not in regional_all:
                last_error = stripped
            emit(f"BO6_LOG|{stripped}")
            return

        m_already = ALREADY_MANIFEST_RE.search(stripped)
        if m_already:
            seen_manifests[m_already.group(2)] = m_already.group(1)

        m_proc = PROC_DEPOT_RE.search(stripped)
        if m_proc:
            dep_id = m_proc.group(1)
            current_depot[0] = dep_id
            emit(f"BO6_LOG|{stripped}")
            return

        m_man = MANIFEST_LINE_RE.search(stripped)
        if m_man and current_depot[0]:
            seen_manifests[current_depot[0]] = m_man.group(1)

        m_dl = DL_DEPOT_RE.search(stripped)
        if m_dl and "manifest" not in stripped.lower():
            dep_id = m_dl.group(1)
            switch_active_depot(dep_id)
            phase_hint[0] = "downloading"
            idx = max(1, current_idx[0])
            overall = ((idx - 1) / float(effective_total)) * 100.0
            emit(f"BO6_EVENT|PROGRESS|{pack_spec}|{idx}|{effective_total}|{dep_id}|{overall:.1f}|0.0|{stripped}")
            emit(f"==> {pack_label} (Depot {idx}/{effective_total}) · {stripped}")
            return

        m_done = DONE_DEPOT_RE.search(stripped)
        if m_done:
            dep_id = m_done.group(1)
            if dep_id not in depot_order_seen:
                switch_active_depot(dep_id)
            record_depot_done(dep_id)
            idx = max(1, min(effective_total, len(completed_this_run)))
            overall = (idx / float(effective_total)) * 100.0
            emit(f"BO6_EVENT|PROGRESS|{pack_spec}|{idx}|{effective_total}|{dep_id}|{overall:.1f}|100.0|Depot {dep_id} verified")
            emit(f"BO6_LOG|{stripped}")
            return

        if "Pre-allocating" in clean or "Validating" in clean or "Downloading depot" in clean:
            if "Validating" in clean:
                phase_hint[0] = "validating"
            elif "Pre-allocating" in clean:
                phase_hint[0] = "allocating"
            else:
                phase_hint[0] = "downloading"
            idx = max(1, current_idx[0])
            overall = ((idx - 1) + last_pct[0] / 100.0) / float(effective_total) * 100.0
            emit(f"BO6_EVENT|PROGRESS|{pack_spec}|{idx}|{effective_total}|{current_depot[0]}|{overall:.1f}|{last_pct[0]:.1f}|{stripped}")
            emit(f"==> {pack_label} (Depot {idx}/{effective_total}) · {stripped}")
            return

        m_pct = PCT_RE.match(stripped)
        if m_pct:
            phase_hint[0] = "downloading"
            if current_depot[0] and current_depot[0] not in depot_order_seen:
                switch_active_depot(current_depot[0])
            if not auth_cleared:
                auth_cleared = True
                emit(f"BO6_EVENT|AUTH_OK|{username}")
            pct = float(m_pct.group(1))
            fpath = m_pct.group(2)
            if len(fpath) > 64:
                fpath = "…" + fpath[-60:]
            last_pct[0] = pct
            now = time.time()
            if now - last_emit_t[0] >= 0.25 or pct >= 99.9:
                last_emit_t[0] = now
                idx = max(1, current_idx[0])
                overall = ((idx - 1) + pct / 100.0) / float(effective_total) * 100.0
                emit(f"BO6_EVENT|PROGRESS|{pack_spec}|{idx}|{effective_total}|{current_depot[0]}|{overall:.1f}|{pct:.1f}|{fpath}")
                emit(f"==> Downloading {pack_label} (Depot {idx}/{effective_total} · {pct:.1f}%)")
            return

        low = stripped.lower()
        if any(
            k in low
            for k in (
                "invalidpassword",
                "accountlogondenied",
                "unable to get license",
                "depot not found",
                "no license",
                "error:",
                "failed to login",
                "accessdenied",
                "expired",
                "ratelimitexceeded",
                "not licensed",
                "cannot download",
                "not available from this account",
            )
        ):
            last_error = stripped
            emit(f"BO6_LOG|{stripped}")
        elif stripped and not is_prompt:
            if password and password in stripped:
                return
            emit(f"BO6_LOG|{stripped}")

    try:
        while True:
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
                except OSError:
                    stdin_open = False

            if master in r:
                try:
                    chunk = os.read(master, 4096)
                except OSError:
                    chunk = b""
                if not chunk:
                    break
                buf += utf8_dec.decode(chunk, final=False)
                while "\n" in buf:
                    line, buf = buf.split("\n", 1)
                    process_line(line)
                if buf and (
                    "Enter account password for" in buf
                    or "2-factor auth code" in buf
                    or "2 factor auth code" in buf
                    or "auth code sent to the email" in buf
                    or "confirm your sign in" in buf
                ):
                    process_line(buf, is_prompt=True)
                    buf = ""
            elif proc.poll() is not None:
                while select.select([master], [], [], 0.05)[0]:
                    try:
                        chunk = os.read(master, 4096)
                        if not chunk:
                            break
                        buf += utf8_dec.decode(chunk, final=False)
                    except OSError:
                        break
                break

        buf += utf8_dec.decode(b"", final=True)
        if buf.strip():
            process_line(buf)
        flush_qr_if_ready()
        rc = proc.wait()
    finally:
        stop_telemetry.set()
        telemetry_thread.join(timeout=1.0)
        signal.signal(signal.SIGTERM, prev_sigterm)
        signal.signal(signal.SIGINT, prev_sigint)
        signal.signal(signal.SIGHUP, prev_sighup)
        try:
            os.close(master)
        except OSError:
            pass

    detected_user = username or detect_cached_username(xdg_data_home)

    # Reconcile any depots that wrote a valid manifest without emitting a "Depot X - Downloaded" line
    # (e.g., already-up-to-date depots on rc == 0) while strictly rejecting refused depots.
    if rc == 0:
        for dep_id in depot_ids:
            if dep_id in unavailable_depots or dep_id in completed_this_run:
                continue
            found = find_latest_manifest_for_depot(install_dir, dep_id)
            if found is not None:
                seen_manifests[dep_id] = found[0]
                record_depot_done(dep_id)

    # Verify EVERY required depot succeeded and at least ONE regional depot per group succeeded.
    missing_req = [
        d for d in sorted(required_depots)
        if d in unavailable_depots or d not in completed_this_run or find_latest_manifest_for_depot(install_dir, d) is None
    ]
    missing_reg_groups = [
        grp for grp in regional_groups
        if not any(
            d not in unavailable_depots and d in completed_this_run and find_latest_manifest_for_depot(install_dir, d) is not None
            for d in grp
        )
    ]

    if rc == 0 and not missing_req and not missing_reg_groups:
        return True, "", detected_user

    if missing_req:
        bad = missing_req[0]
        if bad in unavailable_depots:
            last_error = unavailable_depots[bad]
        elif not last_error:
            last_error = f"Depot {bad} did not finish with a verified manifest."
    elif missing_reg_groups:
        grp_str = "/".join(missing_reg_groups[0])
        if not last_error:
            last_error = f"None of the regional depots ({grp_str}) were available from this Steam account."
    elif not last_error:
        last_error = f"DepotDownloader exited with status {rc}."

    return False, last_error, detected_user


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--dd", default="", help="Path to native arm64 DepotDownloader binary")
    ap.add_argument(
        "--pack",
        default="",
        help="everything | zombies | multiplayer | campaign | comma-separated packs | lang:<key>",
    )
    ap.add_argument("--dir", required=True, help="Target Black Ops 6 installation directory")
    ap.add_argument("--work-dir", default="", help="Working directory for DepotDownloader cache")
    ap.add_argument("--xdg-data", default="", help="Isolated XDG_DATA_HOME for remembered login tokens")
    ap.add_argument("--auth", choices=["qr", "credentials"], default="qr")
    ap.add_argument("--username", default="")
    ap.add_argument("--no-mobile", action="store_true")
    ap.add_argument("--max-downloads", type=int, default=16)
    ap.add_argument("--revalidate", action="store_true")
    ap.add_argument(
        "--cleanup-sparse",
        action="store_true",
        help="Remove orphan 0-block sparse files from cancelled downloads",
    )
    ap.add_argument("--list-packs", action="store_true", help="Print JSON catalog of BO6 packs & depots and exit")
    args = ap.parse_args()

    if args.list_packs:
        catalog = {
            "app_id": APP_ID,
            "branch": BRANCH,
            "packs": PACK_DEFS,
            "languages": {
                k: {"title": v[0], "base": v[1], "campaign": v[2], "multiplayer": v[3]}
                for k, v in LANGUAGES.items()
            },
        }
        sys.stdout.write(json.dumps(catalog, indent=2, sort_keys=True) + "\n")
        return 0

    install_dir = os.path.abspath(args.dir)
    if args.cleanup_sparse:
        state = load_state(install_dir)
        done_depots = state.get("depots", {}) if isinstance(state.get("depots"), dict) else None
        removed = cleanup_orphan_sparse_files(install_dir, done_depots)
        if removed:
            emit(f"==> Cleaned up {removed} incomplete pre-allocated file(s) from a cancelled download")
        return 0

    if not args.dd or not args.pack or not args.work_dir or not args.xdg_data:
        emit("ERROR: --dd, --pack, --work-dir, and --xdg-data are required")
        return 2

    password = os.environ.pop("SIL_BO6_PASSWORD", "")

    os.makedirs(install_dir, exist_ok=True)
    state = load_state(install_dir)

    pack_spec = args.pack.strip().lower()
    try:
        selected_packs, selected_langs, pack_label = parse_pack_spec(pack_spec, state)
    except ValueError as exc:
        emit(f"ERROR: {exc}")
        return 1

    depot_ids, required_depots, regional_groups = build_depot_plan(
        selected_packs=selected_packs,
        selected_langs=selected_langs,
        state=state,
        install_dir=install_dir,
        revalidate=args.revalidate,
    )

    if not depot_ids:
        save_state(install_dir, state)
        emit(f"BO6_EVENT|PACK_DONE|{pack_spec}")
        emit(f"==> {pack_label} is already downloaded and verified")
        return 0

    effective_total = max(1, len(required_depots) + len(regional_groups))
    username = args.username.strip()
    auth_mode = args.auth
    cached_user = detect_cached_username(args.xdg_data)
    use_cached = False
    if auth_mode == "qr" and username and cached_user and cached_user.lower() == username.lower():
        use_cached = True

    in_progress = set(state.get("in_progress", []))
    resuming = any(d in in_progress for d in depot_ids) or any(
        find_latest_manifest_for_depot(install_dir, d) is not None for d in required_depots
    )
    need_validate = args.revalidate or resuming

    for d in required_depots:
        in_progress.add(d)
    state["in_progress"] = sorted(in_progress)
    save_state(install_dir, state)

    emit(f"==> Starting {pack_label} ({effective_total} depot{'s' if effective_total != 1 else ''}, latest Steam manifests)…")
    emit(f"BO6_EVENT|PROGRESS|{pack_spec}|0|{effective_total}||0.0|0.0|Connecting to Steam…")

    ok, err, _detected_user = run_multi_depot_session(
        dd_bin=args.dd,
        install_dir=install_dir,
        depot_ids=depot_ids,
        required_depots=required_depots,
        regional_groups=regional_groups,
        pack_spec=pack_spec,
        pack_label=pack_label,
        auth_mode=auth_mode,
        username=username,
        password=password,
        no_mobile=args.no_mobile,
        max_downloads=args.max_downloads,
        work_dir=args.work_dir,
        xdg_data_home=args.xdg_data,
        use_cached_token=use_cached,
        validate=need_validate,
        state=state,
    )

    if not ok:
        cleanup_orphan_sparse_files(install_dir, state.get("depots", {}))
        low = err.lower()
        if (
            "no license" in low
            or "unable to get license" in low
            or "not licensed" in low
            or "accessdenied" in low
            or "not available from this account" in low
            or "no valid depot key" in low
        ):
            emit(
                f"ERROR: Steam did not grant access to Call of Duty: Black Ops 6 (AppID {APP_ID}) for {pack_label}. "
                "Check that the signed-in Steam account owns Call of Duty: Black Ops 6 and the selected DLC packs."
            )
        elif "invalidpassword" in low or "accountlogondenied" in low:
            emit("ERROR: Incorrect Steam username or password. Please check your credentials and try again.")
        elif "ratelimitexceeded" in low:
            emit("ERROR: Too many Steam login attempts. Wait a few minutes and try again (or sign in using QR Code).")
        else:
            emit(f"ERROR: {err}")
        return 1

    # Clear remaining in_progress entries for completed regional groups
    state["in_progress"] = []
    save_state(install_dir, state)
    emit(f"BO6_EVENT|PACK_DONE|{pack_spec}")
    emit(f"==> Finished downloading {pack_label}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
