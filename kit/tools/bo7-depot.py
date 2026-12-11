#!/usr/bin/env python3
"""
Siliconium: Kronos Depot Downloader orchestrator for Call of Duty: Black Ops 7
(AppID 1938090).

Runs SteamRE's native Apple Silicon arm64 DepotDownloader over a PTY for each
depot/manifest pair in the chosen Kronos pack (Everything, Campaign,
Multiplayer, Zombies, Warzone, or Extra Languages), streaming structured
BO7_EVENT|... lines for Siliconium's UI (QR code bitmatrix, Steam Guard 2FA
prompts, live depot/file percentage progress) and recording completed depots in
<install_dir>/.siliconium-bo7-packs.json.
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

APP_ID = "1938090"

# Kronos manifests for the worldwide Steam edition. The alternative sa_ depots
# are licensed separately and are not required alongside the ww_ depots.
PACKS = {
    "warzone": [
        ("2278284", "4057137807799911775"),
    ],
    "campaign": [
        ("4098669", "6526385639908902861"),
        ("4098668", "70898899935997720"),
        ("4085132", "2186653859153498824"),
        ("5092426", "4988215358019026924"),
    ],
    "multiplayer": [
        ("4085128", "4481592489556551884"),
        ("4085127", "6329265834529252883"),
        ("4085111", "7609476797596275912"),
        ("5092425", "1355830956517463092"),
    ],
    "zombies": [
        ("4085097", "8274763178703616603"),
        ("4085096", "5321560636191814492"),
        ("4085079", "3873151052960831502"),
        ("5092424", "4535629253245344069"),
    ],
}

PACKS["everything"] = (
    PACKS["warzone"]
    + PACKS["campaign"]
    + PACKS["multiplayer"]
    + PACKS["zombies"]
)

LANGUAGES = {
    "italian": (
        "Italian",
        [
            ("4098665", "3722002992346234916"),
            ("2278288", "1856890904760248562"),
            ("1938096", "5320454335404488233"),
            ("4085093", "2799534235224287311"),
            ("4085124", "7416230853127747337"),
        ],
    ),
    "spanish_eu": (
        "Spanish (EU)",
        [
            ("4085123", "2641092487233374007"),
            ("4085092", "1221215426539261078"),
            ("1938097", "8538886908680449359"),
            ("2278289", "3895107258877174280"),
            ("4098664", "5363862101053351994"),
        ],
    ),
    "spanish_latam": (
        "Spanish (LATAM)",
        [
            ("4085119", "5842699432237208389"),
            ("4085088", "1777388116841270379"),
            ("1962664", "2077392998675736848"),
            ("2228971", "4048505656804721158"),
            ("4098661", "6713210238337038157"),
        ],
    ),
    "french": (
        "French",
        [
            ("4085126", "8539228801015406691"),
            ("4085095", "7624564147129433540"),
            ("1938094", "5057772349641266072"),
            ("4098667", "6747148847787052336"),
            ("2278286", "8546673368606133484"),
        ],
    ),
    "german": (
        "German",
        [
            ("4098666", "2346214869825928490"),
            ("2278287", "3220233176011080089"),
            ("1938095", "6524275887817180363"),
            ("4085094", "2769827250973770951"),
            ("4085125", "7055579467614242716"),
        ],
    ),
    "polish": (
        "Polish",
        [
            ("4085135", "689875198990458448"),
            ("2228976", "4124185823227990343"),
            ("1962669", "4706784482187741826"),
            ("4085083", "7995869061409690505"),
            ("4085114", "3896098903450736410"),
        ],
    ),
    "portuguese_br": (
        "Portuguese (BR)",
        [
            ("4098662", "8013577166048479842"),
            ("2170979", "1950689207524516642"),
            ("1938099", "2136262248433500198"),
            ("4085089", "404908195939882504"),
            ("4085121", "3063351343753107988"),
        ],
    ),
    "russian": (
        "Russian",
        [
            ("4085134", "1025333522906945384"),
            ("2228977", "7014668225878070334"),
            ("2014030", "4575215445304222267"),
            ("4085082", "9057670042958371301"),
            ("4085113", "8530620462701138208"),
        ],
    ),
    "arabic": (
        "Arabic",
        [
            ("4085137", "9058762585134471083"),
            ("2228974", "1577392383650563229"),
            ("1962667", "9117027541123161870"),
            ("4085085", "9083278435625672163"),
            ("4085116", "1878166073478063737"),
        ],
    ),
    "korean": (
        "Korean",
        [
            ("4098663", "1231522264909407155"),
            ("2316851", "653532509980881731"),
            ("1938098", "153291919543494402"),
            ("4085091", "723768180690284635"),
            ("4085122", "2649554885079839078"),
        ],
    ),
    "japanese": (
        "Japanese",
        [
            ("4085136", "3795874551149663438"),
            ("2228975", "5655387924179151451"),
            ("1962668", "2426693068960696110"),
            ("4085084", "5260986120888257640"),
            ("4085115", "221600882484472751"),
        ],
    ),
    "chinese_simplified": (
        "Chinese (Simplified)",
        [
            ("4085138", "5819704621029866221"),
            ("2228973", "5707657203316770686"),
            ("1962666", "8827238215976851465"),
            ("4085086", "1522620968925805752"),
            ("4085117", "6761532112723983381"),
        ],
    ),
    "chinese_traditional": (
        "Chinese (Traditional)",
        [
            ("4085139", "7283474817282295065"),
            ("2228972", "375355952300985049"),
            ("1962665", "4186125340525914864"),
            ("4085087", "4916489065571523663"),
            ("4085118", "7464159696059884055"),
        ],
    ),
    "thai": (
        "Thai",
        [
            ("4085133", "5267611056842453913"),
            ("2228978", "1223537520067800519"),
            ("2021995", "907775133299320063"),
            ("4085081", "3271257159657518469"),
            ("4085112", "7893141386532832016"),
        ],
    ),
}

PACK_LABELS = {
    "everything": "Everything (All Packs)",
    "warzone": "Warzone",
    "campaign": "Campaign",
    "multiplayer": "Multiplayer",
    "zombies": "Zombies",
}

PACK_FILE = ".siliconium-bo7-packs.json"
ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[a-zA-Z]")
PCT_RE = re.compile(r"^\s*(\d+(?:\.\d+)?)%\s+(.+?)\s*$")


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


def read_manifest_compressed_size(install_dir: str, depot_id: str, manifest_id: str) -> int:
    """Read exact cb_disk_compressed total bytes from DepotDownloader's cached Steam .manifest header."""
    path = os.path.join(install_dir, ".DepotDownloader", f"{depot_id}_{manifest_id}.manifest")
    try:
        data = open(path, "rb").read()
        idx = data.find(struct.pack("<I", 0x1F4812BE))
        if idx == -1:
            return 0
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
        # field 6 = cb_disk_compressed, fallback to field 5 = cb_disk_original
        return int(fields.get(6) or fields.get(5) or 0)
    except Exception:
        return 0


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
                return data
    except Exception:
        pass
    return {"depots": {}, "packs": [], "languages": []}


def recompute_packs(state: dict) -> dict:
    done_depots = set(state.get("depots", {}).keys())
    packs = []
    for key in ("warzone", "campaign", "multiplayer", "zombies"):
        if all(d in done_depots for d, _ in PACKS[key]):
            packs.append(key)
    if len(packs) == 4:
        packs.append("everything")
    langs = []
    for lkey, (_, pairs) in LANGUAGES.items():
        if all(d in done_depots for d, _ in pairs):
            langs.append(lkey)
    state["packs"] = packs
    state["languages"] = langs
    return state


def save_state(install_dir: str, state: dict) -> None:
    recompute_packs(state)
    os.makedirs(install_dir, exist_ok=True)
    p = os.path.join(install_dir, PACK_FILE)
    tmp = p + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(state, f, indent=2, sort_keys=True)
    os.replace(tmp, p)


def detect_cached_username(xdg_data_home: str) -> str:
    """
    Attempt to extract a cached Steam username from DepotDownloader's
    IsolatedStorage account.config (Deflate-compressed protobuf map<string, string>)
    so subsequent depots in a QR-code download reuse -remember-password cleanly.
    """
    if not xdg_data_home or not os.path.isdir(xdg_data_home):
        return ""
    candidates = glob.glob(os.path.join(xdg_data_home, "**", "account.config"), recursive=True)
    candidates.sort(key=lambda p: os.path.getmtime(p), reverse=True)
    for path in candidates:
        try:
            raw = open(path, "rb").read()
            if not raw:
                continue
            try:
                blob = zlib.decompress(raw, -zlib.MAX_WBITS)
            except Exception:
                blob = raw
            # DepotDownloader AccountSettingsStore stores protobuf entries where
            # the username is a length-delimited ASCII identifier preceding a JWT ("eyJ").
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
    # Locate exact bounding box of block glyphs (each QR module is 2 chars wide: `██` or `  `)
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


def run_depot(
    dd_bin: str,
    install_dir: str,
    depot_id: str,
    manifest_id: str,
    pack_id: str,
    pack_label: str,
    idx: int,
    total: int,
    auth_mode: str,
    username: str,
    password: str,
    no_mobile: bool,
    max_downloads: int,
    work_dir: str,
    xdg_data_home: str,
    use_cached_token: bool,
    validate: bool = False,
    prior_bytes: int = 0,
) -> tuple[bool, str, str, int]:
    """Run a single DepotDownloader invocation over a PTY. Returns (ok, error_msg, detected_user, depot_bytes)."""
    cmd = [
        dd_bin,
        "-app", APP_ID,
        "-depot", depot_id,
        "-manifest", manifest_id,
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
    env.pop("SIL_BO7_PASSWORD", None)
    env["XDG_DATA_HOME"] = xdg_data_home
    env["XDG_CONFIG_HOME"] = xdg_data_home
    env["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1"
    env["TERM"] = "dumb"

    os.makedirs(work_dir, exist_ok=True)
    os.makedirs(xdg_data_home, exist_ok=True)
    os.chmod(xdg_data_home, 0o700)

    master, slave = pty.openpty()
    # Disable echo on slave so typed passwords/2FA codes are never echoed back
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
    )
    os.close(slave)

    def handle_term(signum, frame):
        try:
            proc.terminate()
        except Exception:
            pass
        sys.exit(143)

    prev_sigterm = signal.signal(signal.SIGTERM, handle_term)
    prev_sigint = signal.signal(signal.SIGINT, handle_term)

    buf = ""
    utf8_dec = codecs.getincrementaldecoder("utf-8")(errors="replace")
    qr_collecting = False
    qr_lines: list[str] = []
    qr_last_line_time = 0.0
    password_sent = False
    auth_cleared = False
    last_error = ""
    depot_access_error = ""
    last_pct = 0.0
    last_emit_t = 0.0
    stdin_fd = sys.stdin.fileno()
    stdin_open = True
    stop_telemetry = threading.Event()
    depot_net_bytes = [0]
    depot_total_bytes = [0]
    phase_hint = ["connecting"]

    def telemetry_loop():
        prev_net = None
        prev_net_t = None
        ema_mbps = None
        prev_read = None
        prev_read_t = None
        while not stop_telemetry.wait(1.5):
            if proc.poll() is not None:
                break
            now = time.time()
            if depot_total_bytes[0] <= 0:
                depot_total_bytes[0] = read_manifest_compressed_size(install_dir, depot_id, manifest_id)
            net_b = read_proc_net_in(proc.pid)
            if net_b is not None and net_b > 0:
                depot_net_bytes[0] = net_b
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
                    depot_pct_live = min(99.9, (net_b / float(tot)) * 100.0)
                    if mbps >= 0.1 and tot > net_b:
                        eta_sec = int((tot - net_b) / (mbps * 1024.0 * 1024.0))
                emit(f"BO7_EVENT|SPEED|{mbps:.1f}|{net_b}|{tot}|{depot_pct_live:.1f}|{eta_sec}|downloading")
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
                        emit(f"BO7_EVENT|SPEED|{mbps:.1f}|{r_b}|{tot}|-1.0|-1|validating")

    telemetry_thread = threading.Thread(target=telemetry_loop, daemon=True)
    telemetry_thread.start()

    def flush_qr_if_ready():
        nonlocal qr_collecting, qr_lines
        if qr_collecting and qr_lines:
            parsed = parse_qr_block(qr_lines)
            if parsed:
                w, h, bits = parsed
                emit(f"BO7_EVENT|QR|{w}|{h}|{bits}")
                emit(f"==> Scan the Steam QR code to start {pack_label}")
            qr_collecting = False
            qr_lines = []

    def process_line(raw_line: str, is_prompt: bool = False):
        nonlocal qr_collecting, qr_lines, qr_last_line_time, password_sent, auth_cleared, last_error, last_pct, last_emit_t
        nonlocal depot_access_error
        clean = ANSI_RE.sub("", raw_line).rstrip("\r\n")
        stripped = clean.strip()

        # QR block collection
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
                emit("BO7_EVENT|AUTH_PASSWORD|Enter your Steam password")
            return

        if "Use the Steam Mobile App to confirm your sign in" in clean:
            emit("BO7_EVENT|AUTH_MOBILE|Approve the sign-in request in your Steam Mobile App")
            emit("==> Approve sign-in in your Steam Mobile App…")
            return

        if (
            "Please enter your 2-factor auth code" in clean
            or "Please enter your 2 factor auth code" in clean
            or "Please enter the auth code sent to the email" in clean
        ):
            emit(f"BO7_EVENT|AUTH_CODE|{stripped}")
            emit("==> Waiting for Steam Guard code…")
            return

        if any(tok in clean for tok in ("Got session token!", "Using Steam3 suggested CellID", "Downloading depot", "Pre-allocating", "Validating")):
            if not auth_cleared:
                auth_cleared = True
                emit(f"BO7_EVENT|AUTH_OK|{username}")

        if "Downloading depot" in clean or "Pre-allocating" in clean or "Validating" in clean:
            if "Validating" in clean:
                phase_hint[0] = "validating"
            elif "Pre-allocating" in clean:
                phase_hint[0] = "allocating"
            else:
                phase_hint[0] = "downloading"
            overall = ((idx - 1) + last_pct / 100.0) / max(1, total) * 100.0
            emit(f"BO7_EVENT|PROGRESS|{pack_id}|{idx}|{total}|{depot_id}|{overall:.1f}|{last_pct:.1f}|{stripped}")
            emit(f"==> {pack_label} (Depot {idx}/{total}) · {stripped}")
            return

        m = PCT_RE.match(stripped)
        if m:
            phase_hint[0] = "downloading"
            if not auth_cleared:
                auth_cleared = True
                emit(f"BO7_EVENT|AUTH_OK|{username}")
            pct = float(m.group(1))
            fpath = m.group(2)
            # Shorten path to basename/cod25-relative for clean display
            if "/cod25/" in fpath:
                fpath = "cod25/" + fpath.split("/cod25/", 1)[1]
            elif len(fpath) > 64:
                fpath = "…" + fpath[-60:]
            last_pct = pct
            now = time.time()
            if now - last_emit_t >= 0.25 or pct >= 99.9:
                last_emit_t = now
                overall = ((idx - 1) + pct / 100.0) / max(1, total) * 100.0
                emit(f"BO7_EVENT|PROGRESS|{pack_id}|{idx}|{total}|{depot_id}|{overall:.1f}|{pct:.1f}|{fpath}")
                emit(f"==> Downloading {pack_label} (Depot {idx}/{total} · {pct:.1f}%)")
            return

        # Capture meaningful errors
        low = stripped.lower()
        if low.startswith((
            f"depot {depot_id} is not available from this account",
            f"no valid depot key for {depot_id},",
        )):
            depot_access_error = stripped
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
            emit(f"BO7_LOG|{stripped}")
        elif stripped and not is_prompt:
            # Avoid ever echoing passwords
            if password and password in stripped:
                return
            emit(f"BO7_LOG|{stripped}")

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
                        # Forward interactive Steam Guard 2FA code or password to DepotDownloader PTY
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
                # Handle interactive prompts that don't end with newline (e.g. ": ")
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
                # Drain any remaining bytes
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
        try:
            os.close(master)
        except OSError:
            pass

    detected_user = username or detect_cached_username(xdg_data_home)
    # DepotDownloader can exit 0 on a refusal, even if a manifest is cached
    # from an earlier attempt. A completed run also needs the pinned manifest.
    manifest_path = os.path.join(install_dir, ".DepotDownloader", f"{depot_id}_{manifest_id}.manifest")
    if depot_access_error:
        rc = rc or 1
        last_error = depot_access_error
    elif rc == 0 and not os.path.isfile(manifest_path):
        if not last_error:
            last_error = f"Depot {depot_id} finished without its pinned manifest."
        rc = 1
    if rc == 0:
        overall = (idx / max(1, total)) * 100.0
        emit(f"BO7_EVENT|PROGRESS|{pack_id}|{idx}|{total}|{depot_id}|{overall:.1f}|100.0|Depot {depot_id} verified")
        return True, "", detected_user, depot_net_bytes[0]
    if not last_error:
        last_error = f"DepotDownloader exited with status {rc} on depot {depot_id}."
    return False, last_error, detected_user, depot_net_bytes[0]


def cleanup_orphan_sparse_files(install_dir: str, completed_depots: dict[str, str] | None = None) -> int:
    """Remove 0-block pre-allocated sparse files left behind by a cancelled DepotDownloader run.

    When DepotDownloader is cancelled mid-depot on APFS, it leaves thousands of
    pre-allocated files with logical st_size > 0 and st_blocks == 0 (all zero bytes).
    If left in cod25/ (e.g. wz25.xpak from a cancelled Everything/Warzone run while
    only Zombies is installed), BO7 tries to parse the all-zero file and crashes with
    DEV ERROR 0xA2ED20A4.
    """
    removed = 0
    cod25 = os.path.join(install_dir, "cod25")
    if os.path.isdir(cod25):
        for root, _, files in os.walk(cod25):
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


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--dd", default="", help="Path to native arm64 DepotDownloader binary")
    ap.add_argument("--pack", default="", help="everything|campaign|multiplayer|zombies|warzone|lang:<key>")
    ap.add_argument("--dir", required=True, help="Target BO7 installation directory")
    ap.add_argument("--work-dir", default="", help="Working directory for DepotDownloader cache")
    ap.add_argument("--xdg-data", default="", help="Isolated XDG_DATA_HOME for remembered login tokens")
    ap.add_argument("--auth", choices=["qr", "credentials"], default="qr")
    ap.add_argument("--username", default="")
    ap.add_argument("--no-mobile", action="store_true")
    ap.add_argument("--max-downloads", type=int, default=16)
    ap.add_argument("--revalidate", action="store_true")
    ap.add_argument("--cleanup-sparse", action="store_true", help="Remove orphan 0-block sparse files from cancelled downloads")
    args = ap.parse_args()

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

    password = os.environ.pop("SIL_BO7_PASSWORD", "")

    pack_id = args.pack.strip().lower()
    if pack_id.startswith("lang:"):
        lkey = pack_id.split(":", 1)[1]
        if lkey not in LANGUAGES:
            emit(f"ERROR: Unknown language pack: {lkey}")
            return 1
        pack_label, depots = LANGUAGES[lkey]
        pack_label = f"{pack_label} Language"
    elif pack_id in PACKS:
        depots = PACKS[pack_id]
        pack_label = PACK_LABELS[pack_id]
    else:
        emit(f"ERROR: Unknown BO7 pack: {pack_id}")
        return 1

    os.makedirs(install_dir, exist_ok=True)
    state = load_state(install_dir)
    done_depots = state.setdefault("depots", {})

    # Skip already completed depots unless --revalidate was requested. A depot
    # recorded as done but without its manifest (Steam refused it) is retried.
    queue = [
        (d, m)
        for d, m in depots
        if args.revalidate
        or done_depots.get(d) != m
        or not os.path.isfile(os.path.join(install_dir, ".DepotDownloader", f"{d}_{m}.manifest"))
    ]
    if not queue:
        save_state(install_dir, state)
        emit(f"BO7_EVENT|PACK_DONE|{pack_id}")
        emit(f"==> {pack_label} is already downloaded and verified")
        return 0

    total = len(queue)
    username = args.username.strip()
    auth_mode = args.auth
    # If user didn't pass username in QR mode, check if we already cached a token from an earlier pack
    cached_user = detect_cached_username(args.xdg_data)
    use_cached = False
    if auth_mode == "qr" and username and cached_user and cached_user.lower() == username.lower():
        use_cached = True

    emit(f"==> Starting {pack_label} ({total} depot{'s' if total != 1 else ''})…")
    emit(f"BO7_EVENT|PROGRESS|{pack_id}|0|{total}||0.0|0.0|Connecting to Steam…")

    in_progress = set(state.get("in_progress", []))
    cumulative_bytes = 0

    for i, (depot_id, manifest_id) in enumerate(queue, start=1):
        # Only run -validate when explicitly requested OR when resuming a depot that
        # was previously interrupted mid-download (avoids hashing 100+ GB of sparse
        # pre-allocated files when starting fresh or switching packs).
        manifest_file = os.path.join(install_dir, ".DepotDownloader", f"{depot_id}_{manifest_id}.manifest")
        need_validate = args.revalidate or (depot_id in in_progress) or os.path.isfile(manifest_file)
        in_progress.add(depot_id)
        state["in_progress"] = sorted(in_progress)
        save_state(install_dir, state)

        ok, err, detected_user, depot_bytes = run_depot(
            dd_bin=args.dd,
            install_dir=install_dir,
            depot_id=depot_id,
            manifest_id=manifest_id,
            pack_id=pack_id,
            pack_label=pack_label,
            idx=i,
            total=total,
            auth_mode=auth_mode,
            username=username,
            password=password,
            no_mobile=args.no_mobile,
            max_downloads=args.max_downloads,
            work_dir=args.work_dir,
            xdg_data_home=args.xdg_data,
            use_cached_token=use_cached,
            validate=need_validate,
            prior_bytes=cumulative_bytes,
        )
        cumulative_bytes += depot_bytes
        if not ok:
            cleanup_orphan_sparse_files(install_dir, done_depots)
            # Friendly error translations for common Steam DepotDownloader failures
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
                    f"ERROR: Steam did not grant access to depot {depot_id} for {pack_label}. "
                    "Check that the signed-in account owns the edition that includes this depot."
                )
            elif "invalidpassword" in low:
                emit("ERROR: Incorrect Steam username or password. Please check your credentials and try again.")
            elif "ratelimitexceeded" in low:
                emit("ERROR: Too many Steam login attempts. Wait a few minutes and try again (or sign in using QR Code).")
            else:
                emit(f"ERROR: {err}")
            return 1

        # Record completed depot immediately so partial downloads resume cleanly
        in_progress.discard(depot_id)
        state["in_progress"] = sorted(in_progress)
        done_depots[depot_id] = manifest_id
        save_state(install_dir, state)

        if detected_user and not username:
            username = detected_user
        if username:
            # Token was saved by -remember-password during depot 1!
            use_cached = True
            password = ""

    emit(f"BO7_EVENT|PACK_DONE|{pack_id}")
    emit(f"==> Finished downloading {pack_label}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
