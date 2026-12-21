#!/usr/bin/env python3
"""
Siliconium: Plutonium Modern Warfare 3 (IW5) Depot Downloader orchestrator.

Downloads the official 32-bit Modern Warfare 3 Dedicated Server files from Steam
(Depots 42682 and 42683 under App 42750, with fallback to App 42690) sequentially
into one unified folder using native DepotDownloader v3.4.0.

Authentication bridge:
- Decrypts Steam's Wine DPAPI ConnectCache entry from prefix-steam's local.vdf
  using macOS CommonCrypto (CCCrypt 3DES-CBC) in-process.
- Seeds an ephemeral 0700 temp HOME's .NET IsolatedStorage account.config (0600)
  and wipes it unconditionally on exit, cancel, or error.
- Automatically falls back to Steam QR code sign-in if no saved token is present
  or if Steam rejects the bridged token.

Privacy:
- Never prints, logs, or persists the user's Steam JWT, ConnectCache blob, Steam
  username, or personal home/destination paths to stdout, stderr, or logs.
"""

from __future__ import annotations

import argparse
import atexit
import base64
import codecs
import ctypes
import glob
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
import zlib

PRIMARY_APP_ID = "42750"
FALLBACK_APP_ID = "42690"

DEPOTS = [
    ("42682", "2661317971072643596", "Base Game Content", 8_458_000_000),
    ("42683", "1595601894688570808", "English Language Files", 7_784_000_000),
]

STATE_FILE = ".siliconium-iw5-depots.json"
HEADROOM_BYTES = 2 * 1024 * 1024 * 1024  # 2 GiB safety margin

ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[a-zA-Z]")
PCT_RE = re.compile(r"^\s*(\d+(?:\.\d+)?)%\s+(.+?)\s*$")
QR_URL_RE = re.compile(r"(https://s\.team/q/\S+)")
JWT_RE = re.compile(r"eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}")
LONG_HEX_RE = re.compile(r"\b[0-9a-fA-F]{64,}\b")

WINE_DPAPI_MAGIC = b"Wine Crypt32 ok\x00"
WINE_DPAPI_SECRET = b"I'm hunting wabbits"
CALG_3DES = 0x6603
CALG_SHA1 = 0x8004

KCC_ENCRYPT = 0
KCC_DECRYPT = 1
KCC_ALG_3DES = 2
KCC_OPT_PKCS7 = 1

EMIT_LOCK = threading.Lock()
ACTIVE_PROC: subprocess.Popen | None = None
ACTIVE_SESSION_DIR: str | None = None
ACTIVE_INSTALL_DIR: str | None = None
ACTIVE_DONE_DEPOTS: dict[str, str] | None = None
_LIBSYSTEM = None


def emit(line: str) -> None:
    with EMIT_LOCK:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()


def _get_libsystem():
    global _LIBSYSTEM
    if _LIBSYSTEM is None:
        lib = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
        lib.CCCrypt.argtypes = [
            ctypes.c_uint32,  # op
            ctypes.c_uint32,  # alg
            ctypes.c_uint32,  # options
            ctypes.c_void_p,  # key
            ctypes.c_size_t,  # keyLength
            ctypes.c_void_p,  # iv
            ctypes.c_void_p,  # dataIn
            ctypes.c_size_t,  # dataInLength
            ctypes.c_void_p,  # dataOut
            ctypes.c_size_t,  # dataOutAvailable
            ctypes.POINTER(ctypes.c_size_t),  # dataOutMoved
        ]
        lib.CCCrypt.restype = ctypes.c_int32
        _LIBSYSTEM = lib
    return _LIBSYSTEM


def cleanup_session_dir() -> None:
    global ACTIVE_SESSION_DIR
    sdir = ACTIVE_SESSION_DIR
    ACTIVE_SESSION_DIR = None
    if sdir and os.path.isdir(sdir):
        shutil.rmtree(sdir, ignore_errors=True)


atexit.register(cleanup_session_dir)


# ---------------------------------------------------------------------------
# Wine DPAPI (dlls/crypt32/protectdata.c) + CommonCrypto 3DES-CBC
# ---------------------------------------------------------------------------


def _cccrypt_3des_cbc(op: int, key: bytes, data: bytes) -> bytes | None:
    if len(key) != 24:
        return None
    lib = _get_libsystem()
    iv = b"\x00" * 8
    out_cap = len(data) + 16
    out_buf = ctypes.create_string_buffer(out_cap)
    moved = ctypes.c_size_t(0)
    status = lib.CCCrypt(
        ctypes.c_uint32(op),
        ctypes.c_uint32(KCC_ALG_3DES),
        ctypes.c_uint32(KCC_OPT_PKCS7),
        ctypes.c_char_p(key),
        ctypes.c_size_t(len(key)),
        ctypes.c_char_p(iv),
        ctypes.c_char_p(data),
        ctypes.c_size_t(len(data)),
        out_buf,
        ctypes.c_size_t(out_cap),
        ctypes.byref(moved),
    )
    if status != 0:
        return None
    return out_buf.raw[: moved.value]


def derive_wine_3des_key(win_user: str | None, salt: bytes, entropy: bytes | None) -> bytes:
    """Derive 168-bit (24-byte) 3DES key matching Wine crypt32 + CryptoAPI CryptDeriveKey."""
    h = hashlib.sha1()
    if win_user is not None:
        h.update(win_user.encode("utf-8") + b"\x00")
    h.update(WINE_DPAPI_SECRET)
    h.update(salt)
    if entropy:
        h.update(entropy)
    digest = h.digest()
    buf1 = bytes(b ^ 0x36 for b in digest) + (b"\x36" * (64 - len(digest)))
    buf2 = bytes(b ^ 0x5C for b in digest) + (b"\x5C" * (64 - len(digest)))
    material = hashlib.sha1(buf1).digest() + hashlib.sha1(buf2).digest()
    return material[:24]


def unserialize_wine_dpapi(blob: bytes) -> tuple[bytes, bytes, bytes] | None:
    """Parse Wine protect_data_t opaque blob into (salt, cipher, fingerprint)."""
    pos = 0
    size = len(blob)

    def read_u32():
        nonlocal pos
        if pos + 4 > size:
            return None
        val = struct.unpack_from("<I", blob, pos)[0]
        pos += 4
        return val

    def read_fixed(n: int):
        nonlocal pos
        if pos + n > size:
            return None
        val = blob[pos : pos + n]
        pos += n
        return val

    def read_blob():
        ln = read_u32()
        if ln is None or ln > size - pos:
            return None
        return read_fixed(ln)

    count0 = read_u32()
    info0 = read_fixed(16)
    count1 = read_u32()
    info1 = read_fixed(16)
    null0 = read_u32()
    descr = read_blob()
    cipher_alg = read_u32()
    cipher_key_len = read_u32()
    data0 = read_blob()
    null1 = read_u32()
    hash_alg = read_u32()
    hash_len = read_u32()
    salt = read_blob()
    cipher = read_blob()
    fingerprint = read_blob()

    if None in (
        count0, info0, count1, info1, null0, descr,
        cipher_alg, cipher_key_len, data0, null1,
        hash_alg, hash_len, salt, cipher, fingerprint,
    ):
        return None
    if count0 != 1 or count1 != 1 or null0 != 0 or null1 != 0:
        return None
    if info0 != WINE_DPAPI_MAGIC:
        return None
    if cipher_alg != CALG_3DES or hash_alg != CALG_SHA1:
        return None
    return salt, cipher, fingerprint


def encrypt_wine_dpapi(
    plaintext: bytes,
    win_user: str = "crossover",
    entropy: bytes | None = None,
    salt: bytes | None = None,
    description: str = "",
) -> bytes:
    """Build a Wine CryptProtectData-compatible blob (used for unit tests)."""
    if salt is None:
        salt = os.urandom(16)
    key = derive_wine_3des_key(win_user, salt, entropy)
    cipher = _cccrypt_3des_cbc(KCC_ENCRYPT, key, plaintext)
    if cipher is None:
        raise RuntimeError("CCCrypt 3DES encryption failed")
    fingerprint = hashlib.sha1(plaintext).digest()
    descr_bytes = (description + "\x00").encode("utf-16-le")

    def pack_blob(b: bytes) -> bytes:
        return struct.pack("<I", len(b)) + b

    return b"".join([
        struct.pack("<I", 1),
        WINE_DPAPI_MAGIC,
        struct.pack("<I", 1),
        WINE_DPAPI_MAGIC,
        struct.pack("<I", 0),
        pack_blob(descr_bytes),
        struct.pack("<II", CALG_3DES, 168),
        pack_blob(WINE_DPAPI_MAGIC),
        struct.pack("<III", 0, CALG_SHA1, 160),
        pack_blob(salt),
        pack_blob(cipher),
        pack_blob(fingerprint),
    ])


def decrypt_wine_dpapi(
    blob: bytes,
    win_users: list[str],
    entropies: list[bytes | None],
) -> bytes | None:
    parsed = unserialize_wine_dpapi(blob)
    if parsed is None:
        return None
    salt, cipher, fingerprint = parsed
    seen_users: list[str | None] = []
    for u in win_users:
        if u and u not in seen_users:
            seen_users.append(u)
    seen_users.append(None)

    seen_ent: list[bytes | None] = []
    for ent in entropies:
        if ent not in seen_ent:
            seen_ent.append(ent)

    for u in seen_users:
        for ent in seen_ent:
            key = derive_wine_3des_key(u, salt, ent)
            plain = _cccrypt_3des_cbc(KCC_DECRYPT, key, cipher)
            if plain is not None and hashlib.sha1(plain).digest() == fingerprint:
                return plain
    return None


# ---------------------------------------------------------------------------
# Steam VDF parsing and JWT extraction
# ---------------------------------------------------------------------------


def parse_vdf(text: str) -> dict:
    """Minimal Valve KeyValues (VDF) parser supporting nested dicts and escapes."""
    n = len(text)
    pos = 0

    def skip_ws():
        nonlocal pos
        while pos < n:
            ch = text[pos]
            if ch in " \t\r\n":
                pos += 1
            elif ch == "/" and pos + 1 < n and text[pos + 1] == "/":
                nl = text.find("\n", pos + 2)
                pos = n if nl == -1 else nl + 1
            else:
                break

    def read_str():
        nonlocal pos
        if pos >= n or text[pos] != '"':
            return None
        pos += 1
        out = []
        while pos < n:
            ch = text[pos]
            if ch == "\\" and pos + 1 < n:
                out.append(text[pos + 1])
                pos += 2
            elif ch == '"':
                pos += 1
                return "".join(out)
            else:
                out.append(ch)
                pos += 1
        return None

    def read_obj(stop_brace: bool):
        nonlocal pos
        obj = {}
        while True:
            skip_ws()
            if pos >= n:
                return obj
            if text[pos] == "}":
                if stop_brace:
                    pos += 1
                return obj
            key = read_str()
            if key is None:
                return obj
            skip_ws()
            if pos >= n:
                return obj
            if text[pos] == "{":
                pos += 1
                obj[key] = read_obj(True)
            elif text[pos] == '"':
                val = read_str()
                if val is None:
                    return obj
                obj[key] = val
            else:
                return obj

    return read_obj(False)


def _vdf_get_ci(node: object, *keys: str) -> object:
    cur = node
    for k in keys:
        if not isinstance(cur, dict):
            return None
        kl = k.lower()
        found = None
        for ck, cv in cur.items():
            if ck.lower() == kl:
                found = cv
                break
        if found is None:
            return None
        cur = found
    return cur


def validate_steam_jwt(token: str) -> bool:
    """Verify structural validity, client audience, and non-expiry of a Steam3 JWT."""
    if not token or token.count(".") != 2:
        return False
    parts = token.split(".")
    if any(not p for p in parts):
        return False
    try:
        hdr_raw = parts[0] + "=" * (-len(parts[0]) % 4)
        pay_raw = parts[1] + "=" * (-len(parts[1]) % 4)
        hdr = json.loads(base64.urlsafe_b64decode(hdr_raw).decode("utf-8"))
        pay = json.loads(base64.urlsafe_b64decode(pay_raw).decode("utf-8"))
    except Exception:
        return False
    if not isinstance(hdr, dict) or not isinstance(pay, dict):
        return False
    if hdr.get("typ") not in (None, "JWT"):
        return False
    exp = pay.get("exp")
    if not isinstance(exp, (int, float)) or exp <= time.time() + 60:
        return False
    aud = pay.get("aud")
    if isinstance(aud, list) and "client" not in aud:
        return False
    if isinstance(aud, str) and aud != "client":
        return False
    return True


def extract_steam_token(steam_prefix: str) -> tuple[str | None, str | None]:
    """Extract (account_name, jwt) from prefix-steam loginusers.vdf + local.vdf ConnectCache."""
    if not steam_prefix or not os.path.isdir(steam_prefix):
        return None, None
    steam_dir = os.path.join(steam_prefix, "drive_c", "Program Files (x86)", "Steam")
    loginusers_path = os.path.join(steam_dir, "config", "loginusers.vdf")
    if not os.path.isfile(loginusers_path):
        return None, None

    try:
        with open(loginusers_path, "r", encoding="utf-8", errors="replace") as f:
            lu_vdf = parse_vdf(f.read())
    except OSError:
        return None, None

    users_node = _vdf_get_ci(lu_vdf, "users")
    if not isinstance(users_node, dict):
        return None, None

    accounts: list[tuple[int, int, str]] = []
    for _, entry in users_node.items():
        if not isinstance(entry, dict):
            continue
        acct = _vdf_get_ci(entry, "AccountName")
        if not isinstance(acct, str) or not acct.strip():
            continue
        most_recent = 1 if str(_vdf_get_ci(entry, "MostRecent") or "0") == "1" else 0
        try:
            ts = int(str(_vdf_get_ci(entry, "Timestamp") or "0"))
        except ValueError:
            ts = 0
        accounts.append((most_recent, ts, acct.strip()))
    if not accounts:
        return None, None
    accounts.sort(key=lambda item: (item[0], item[1]), reverse=True)

    # Collect ConnectCache dictionaries and candidate Windows user names.
    users_root = os.path.join(steam_prefix, "drive_c", "users")
    win_users: list[str] = ["crossover"]
    local_vdfs: list[str] = []
    if os.path.isdir(users_root):
        try:
            entries = sorted(os.listdir(users_root))
        except OSError:
            entries = []
        # Put crossover first if present
        ordered = ["crossover"] + [u for u in entries if u != "crossover"]
        for uname in ordered:
            udir = os.path.join(users_root, uname)
            if not os.path.isdir(udir) or os.path.islink(udir):
                continue
            if uname.lower() not in ("public", "default", "all users") and uname not in win_users:
                win_users.append(uname)
            lv = os.path.join(udir, "AppData", "Local", "Steam", "local.vdf")
            if os.path.isfile(lv) and lv not in local_vdfs:
                local_vdfs.append(lv)
    env_user = os.environ.get("USER", "")
    if env_user and env_user not in win_users:
        win_users.append(env_user)

    connect_caches: list[dict[str, str]] = []
    for lv in local_vdfs:
        try:
            with open(lv, "r", encoding="utf-8", errors="replace") as f:
                v = parse_vdf(f.read())
            cc = _vdf_get_ci(v, "MachineUserConfigStore", "Software", "Valve", "Steam", "ConnectCache")
            if isinstance(cc, dict):
                connect_caches.append({k.lower(): str(val) for k, val in cc.items() if isinstance(val, str)})
        except OSError:
            continue

    config_vdf_path = os.path.join(steam_dir, "config", "config.vdf")
    if os.path.isfile(config_vdf_path):
        try:
            with open(config_vdf_path, "r", encoding="utf-8", errors="replace") as f:
                cv = parse_vdf(f.read())
            cc = _vdf_get_ci(cv, "InstallConfigStore", "Software", "Valve", "Steam", "ConnectCache")
            if isinstance(cc, dict):
                connect_caches.append({k.lower(): str(val) for k, val in cc.items() if isinstance(val, str)})
        except OSError:
            pass

    if not connect_caches:
        return None, None

    for _, _, acct in accounts:
        crc_variants = []
        for variant in (acct, acct.lower()):
            crc = zlib.crc32(variant.encode("utf-8")) & 0xFFFFFFFF
            for key in (f"{crc:x}1", f"{crc:08x}1"):
                if key not in crc_variants:
                    crc_variants.append(key)
        entropies: list[bytes | None] = [acct.encode("utf-8")]
        low_b = acct.lower().encode("utf-8")
        if low_b not in entropies:
            entropies.append(low_b)
        entropies.append(None)

        for cc in connect_caches:
            for ckey in crc_variants:
                hex_val = cc.get(ckey)
                if not hex_val:
                    continue
                try:
                    raw_blob = bytes.fromhex(hex_val.strip())
                except ValueError:
                    continue
                plain = decrypt_wine_dpapi(raw_blob, win_users, entropies)
                if not plain:
                    continue
                try:
                    token = plain.rstrip(b"\x00").decode("utf-8")
                except UnicodeDecodeError:
                    continue
                if validate_steam_jwt(token):
                    return acct, token

    return None, None


# ---------------------------------------------------------------------------
# Ephemeral .NET IsolatedStorage AccountSettingsStore protobuf seeder
# ---------------------------------------------------------------------------


def encode_varint(n: int) -> bytes:
    if n < 0:
        raise ValueError("varint must be non-negative")
    out = bytearray()
    while n >= 0x80:
        out.append((n & 0x7F) | 0x80)
        n >>= 7
    out.append(n)
    return bytes(out)


def encode_account_config(username: str, jwt: str) -> bytes:
    """Encode DepotDownloader v3.4.0 AccountSettingsStore (raw Deflate protobuf)."""
    u_bytes = username.encode("utf-8")
    t_bytes = jwt.encode("utf-8")
    entry = b"\x0a" + encode_varint(len(u_bytes)) + u_bytes + b"\x12" + encode_varint(len(t_bytes)) + t_bytes
    payload = b"\x22" + encode_varint(len(entry)) + entry
    comp = zlib.compressobj(level=6, method=zlib.DEFLATED, wbits=-15)
    return comp.compress(payload) + comp.flush()


def decode_account_config_tokens(raw: bytes) -> dict[str, str]:
    """Decode raw-Deflate AccountSettingsStore field 4 (LoginTokens) map."""
    try:
        data = zlib.decompress(raw, -zlib.MAX_WBITS)
    except Exception:
        data = raw

    def read_varint(buf: bytes, pos: int) -> tuple[int, int]:
        val = 0
        shift = 0
        while pos < len(buf):
            b = buf[pos]
            pos += 1
            val |= (b & 0x7F) << shift
            if not (b & 0x80):
                return val, pos
            shift += 7
        raise ValueError("truncated varint")

    tokens: dict[str, str] = {}
    pos = 0
    while pos < len(data):
        tag, pos = read_varint(data, pos)
        fnum = tag >> 3
        wtype = tag & 7
        if wtype == 2:
            ln, pos = read_varint(data, pos)
            sub = data[pos : pos + ln]
            pos += ln
            if fnum == 4:
                spos = 0
                k = ""
                v = ""
                while spos < len(sub):
                    stag, spos = read_varint(sub, spos)
                    sf = stag >> 3
                    sw = stag & 7
                    if sw == 2:
                        sln, spos = read_varint(sub, spos)
                        sval = sub[spos : spos + sln].decode("utf-8", errors="replace")
                        spos += sln
                        if sf == 1:
                            k = sval
                        elif sf == 2:
                            v = sval
                    else:
                        break
                if k and v:
                    tokens[k] = v
        elif wtype == 0:
            _, pos = read_varint(data, pos)
        else:
            break
    return tokens


def prime_and_seed_isolated_storage(dd_bin: str, session_dir: str, username: str, jwt: str) -> bool:
    """Prime .NET IsolatedStorage via DepotDownloader -V and write 0600 account.config."""
    os.chmod(session_dir, 0o700)
    env = os.environ.copy()
    env["HOME"] = session_dir
    env["CFFIXED_USER_HOME"] = session_dir
    env["XDG_DATA_HOME"] = session_dir
    env["XDG_CONFIG_HOME"] = session_dir
    env["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1"
    try:
        subprocess.run(
            [dd_bin, "-V"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            cwd=session_dir,
            env=env,
            timeout=20,
            check=False,
        )
    except Exception:
        return False

    assem_dirs = glob.glob(os.path.join(session_dir, "**", "AssemFiles"), recursive=True)
    assem_dirs = [d for d in assem_dirs if os.path.isdir(d)]
    if not assem_dirs:
        return False

    blob = encode_account_config(username, jwt)
    wrote = False
    for adir in assem_dirs:
        target = os.path.join(adir, "account.config")
        fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            os.write(fd, blob)
            wrote = True
        finally:
            os.close(fd)
    return wrote


def detect_session_cached_username(session_dir: str) -> str:
    """Read cached Steam username saved in ephemeral session's account.config (for Depot 2 after QR)."""
    if not session_dir or not os.path.isdir(session_dir):
        return ""
    candidates = glob.glob(os.path.join(session_dir, "**", "account.config"), recursive=True)
    candidates.sort(key=lambda p: os.path.getmtime(p), reverse=True)
    for path in candidates:
        try:
            raw = open(path, "rb").read()
            if not raw:
                continue
            tokens = decode_account_config_tokens(raw)
            for user in tokens.keys():
                if user:
                    return user
        except Exception:
            continue
    return ""


# ---------------------------------------------------------------------------
# Telemetry, privacy scrubbing, sparse cleanup, verification & config linking
# ---------------------------------------------------------------------------


def sanitize_line(
    text: str,
    secrets: list[str],
    install_dir: str,
    session_dir: str,
) -> str:
    s = text
    for sec in secrets:
        if sec:
            s = re.sub(re.escape(sec), "<account>", s, flags=re.IGNORECASE)
    s = JWT_RE.sub("<redacted>", s)
    s = LONG_HEX_RE.sub("<redacted>", s)
    if session_dir:
        s = s.replace(session_dir, "<session>")
    if install_dir:
        s = s.replace(install_dir + "/", "")
        s = s.replace(install_dir, "<mw3>")
    home = os.path.expanduser("~")
    if home and home != "/":
        s = s.replace(home, "~")
    return s


def shorten_rel_path(fpath: str, install_dir: str) -> str:
    p = fpath.strip()
    if install_dir:
        norm_dir = os.path.abspath(install_dir).rstrip("/") + "/"
        if p.startswith(norm_dir):
            p = p[len(norm_dir) :]
        elif p.startswith(install_dir.rstrip("/") + "/"):
            p = p[len(install_dir.rstrip("/") + "/") :]
    p = p.lstrip("/")
    home = os.path.expanduser("~")
    if home and home != "/" and p.startswith(home.lstrip("/")):
        p = os.path.basename(p)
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


def read_manifest_compressed_size(install_dir: str, depot_id: str, manifest_id: str) -> int:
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
        return int(fields.get(6) or fields.get(5) or 0)
    except Exception:
        return 0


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


def load_state(install_dir: str) -> dict:
    p = os.path.join(install_dir, STATE_FILE)
    try:
        with open(p, "r", encoding="utf-8") as f:
            data = json.load(f)
            if isinstance(data, dict):
                return data
    except Exception:
        pass
    return {"depots": {}, "in_progress": []}


def save_state(install_dir: str, state: dict) -> None:
    os.makedirs(install_dir, exist_ok=True)
    p = os.path.join(install_dir, STATE_FILE)
    fd, tmp = tempfile.mkstemp(prefix=".sil-mw3-state-", dir=install_dir)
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


def cleanup_orphan_sparse_files(install_dir: str, completed_depots: dict[str, str] | None = None) -> int:
    """Remove 0-block pre-allocated sparse files left behind by an interrupted download."""
    removed = 0
    if os.path.isdir(install_dir):
        for root, dirs, files in os.walk(install_dir):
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


def verify_iw5_folder(install_dir: str) -> tuple[bool, str]:
    """Validate all required 32-bit MW3 files for Plutonium IW5."""
    def _is_real_file(path: str, require_mz: bool = False) -> bool:
        try:
            st = os.lstat(path)
        except OSError:
            return False
        if not stat.S_ISREG(st.st_mode) or st.st_size <= 0:
            return False
        if st.st_size >= 4096 and st.st_blocks == 0:
            return False
        if require_mz:
            try:
                with open(path, "rb") as f:
                    if f.read(2) != b"MZ":
                        return False
            except OSError:
                return False
        return True

    for forbidden in ("bink2w64.dll", "steam_api64.dll", "iw5mp_server.exe"):
        if os.path.exists(os.path.join(install_dir, forbidden)):
            return False, f"Detected 64-bit file ({forbidden}) instead of 32-bit Modern Warfare 3 files."

    for dll in ("mss32.dll", "binkw32.dll"):
        if not _is_real_file(os.path.join(install_dir, dll), require_mz=True):
            return False, f"Required 32-bit library {dll} is missing or incomplete."

    if not _is_real_file(os.path.join(install_dir, "localization.txt"), require_mz=False):
        return False, "Required file localization.txt is missing or incomplete."

    main_dir = os.path.join(install_dir, "main")
    zone_dir = os.path.join(install_dir, "zone")
    if not os.path.isdir(main_dir) or not os.path.isdir(zone_dir):
        return False, "Required main/ or zone/ directory is missing."

    has_iw = False
    has_localized = False
    try:
        for name in os.listdir(main_dir):
            low = name.lower()
            full = os.path.join(main_dir, name)
            if low.startswith("iw_") and low.endswith(".iwd") and _is_real_file(full):
                has_iw = True
            elif low.startswith("localized_english_iw") and low.endswith(".iwd") and _is_real_file(full):
                has_localized = True
    except OSError:
        return False, "Could not inspect main/ directory."

    if not has_iw:
        return False, "Base game archives (main/iw_*.iwd) are missing or incomplete."
    if not has_localized:
        return False, "English language archives (main/localized_english_iw*.iwd) are missing or incomplete."

    has_survival = False
    for root, _, files in os.walk(zone_dir):
        for name in files:
            low = name.lower()
            if low.startswith("so_survival_") and low.endswith(".ff"):
                if _is_real_file(os.path.join(root, name)):
                    has_survival = True
                    break
        if has_survival:
            break

    if not has_survival:
        return False, "Required Modern Warfare 3 Survival maps (zone/**/so_survival_*.ff) are missing."

    return True, ""


def persist_iw5_setting(settings_path: str, install_dir: str) -> None:
    """Atomically set IW5_DIR=<install_dir> in Siliconium's settings.conf."""
    if not settings_path:
        return
    parent = os.path.dirname(os.path.abspath(settings_path))
    os.makedirs(parent, exist_ok=True)
    existing_lines: list[str] = []
    mode = 0o644
    if os.path.isfile(settings_path):
        try:
            mode = stat.S_IMODE(os.stat(settings_path).st_mode)
            with open(settings_path, "r", encoding="utf-8", errors="surrogateescape") as f:
                existing_lines = [ln for ln in f.readlines() if not ln.startswith("IW5_DIR=")]
        except OSError:
            existing_lines = []
    if existing_lines and not existing_lines[-1].endswith("\n"):
        existing_lines[-1] += "\n"
    existing_lines.append(f"IW5_DIR={install_dir}\n")

    fd, tmp = tempfile.mkstemp(prefix=".sil-settings-", dir=parent)
    try:
        os.chmod(tmp, mode)
        with os.fdopen(fd, "w", encoding="utf-8", errors="surrogateescape") as f:
            f.writelines(existing_lines)
        os.replace(tmp, settings_path)
    finally:
        if os.path.exists(tmp):
            try:
                os.unlink(tmp)
            except OSError:
                pass


def link_plutonium_config(kit_dir: str, plutonium_root: str, install_dir: str) -> None:
    """Update Plutonium config.json iw5Path if Plutonium is already set up."""
    if not plutonium_root:
        return
    cfg = os.path.join(plutonium_root, "config.json")
    if not os.path.isfile(cfg):
        return
    pl_script = os.path.join(kit_dir, "tools", "plutonium-config.py") if kit_dir else ""
    if not pl_script or not os.path.isfile(pl_script):
        return

    win_path = install_dir
    winpath_sh = os.path.join(kit_dir, "tools", "winpath.sh")
    prefix_dir = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(plutonium_root)))))
    if os.path.isfile(winpath_sh) and os.path.isdir(prefix_dir):
        try:
            out = subprocess.check_output(
                ["/bin/bash", "-c", '. "$1" && sil_winpath "$2"', "_", winpath_sh, install_dir],
                env=dict(os.environ, WINEPREFIX=prefix_dir),
                text=True,
                stderr=subprocess.DEVNULL,
                timeout=10,
            ).strip()
            if out:
                win_path = out
        except Exception:
            pass

    try:
        subprocess.run(
            ["/usr/bin/python3", "-I", pl_script, "link", cfg, "iw5", win_path],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=10,
            check=False,
        )
    except Exception:
        pass


# ---------------------------------------------------------------------------
# DepotDownloader runner
# ---------------------------------------------------------------------------


def run_depot(
    dd_bin: str,
    app_id: str,
    depot_id: str,
    manifest_id: str,
    depot_label: str,
    depot_est_bytes: int,
    depot_idx: int,
    depot_total: int,
    prior_done_bytes: int,
    overall_est_total: int,
    install_dir: str,
    session_dir: str,
    use_qr: bool,
    username: str,
    validate: bool,
    max_downloads: int,
    secrets: list[str],
) -> tuple[bool, str, str, int, bool, bool]:
    """
    Run one DepotDownloader invocation over a PTY.
    Returns (ok, error_msg, detected_user, bytes_done, auth_failed, app_unavail).
    """
    global ACTIVE_PROC

    cmd = [
        dd_bin,
        "-app", app_id,
        "-depot", depot_id,
        "-manifest", manifest_id,
        "-os", "windows",
        "-dir", install_dir,
        "-max-downloads", str(max_downloads),
    ]
    if validate:
        cmd.append("-validate")
    if use_qr or not username:
        cmd.extend(["-qr", "-remember-password"])
    else:
        cmd.extend(["-username", username, "-remember-password"])

    env = os.environ.copy()
    env["HOME"] = session_dir
    env["CFFIXED_USER_HOME"] = session_dir
    env["XDG_DATA_HOME"] = session_dir
    env["XDG_CONFIG_HOME"] = session_dir
    env["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1"
    env["TERM"] = "dumb"

    master, slave = pty.openpty()
    try:
        attrs = termios.tcgetattr(slave)
        attrs[3] &= ~termios.ECHO
        termios.tcsetattr(slave, termios.TCSANOW, attrs)
    except Exception:
        pass

    baseline_disk = scan_allocated_bytes(install_dir)
    proc = subprocess.Popen(
        cmd,
        stdin=slave,
        stdout=slave,
        stderr=slave,
        cwd=session_dir,
        env=env,
        close_fds=True,
    )
    os.close(slave)
    ACTIVE_PROC = proc

    buf = ""
    utf8_dec = codecs.getincrementaldecoder("utf-8")(errors="replace")
    qr_collecting = False
    qr_lines: list[str] = []
    qr_last_line_time = 0.0
    auth_cleared = False
    auth_failed = False
    app_unavail = False
    last_error = ""
    depot_access_error = ""
    last_pct = 0.0
    last_emit_t = 0.0
    stdin_fd = sys.stdin.fileno()
    stdin_open = True
    stop_telemetry = threading.Event()
    depot_bytes_done = [0]
    depot_total_bytes = [depot_est_bytes]
    phase_hint = ["connecting"]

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
            mf_sz = read_manifest_compressed_size(install_dir, depot_id, manifest_id)
            if mf_sz > 0:
                depot_total_bytes[0] = mf_sz
            net_b = read_proc_net_in(proc.pid)
            disk_delta = max(0, scan_allocated_bytes(install_dir) - baseline_disk)
            cur_b = max(net_b or 0, disk_delta)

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
                ov_done = prior_done_bytes + cur_b
                ov_total = max(overall_est_total, prior_done_bytes + tot)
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
                    if phase_hint[0] == "validating" or (r_b > 32 * 1024 * 1024 and w_b < 8 * 1024 * 1024):
                        mbps = 0.0
                        if prev_read is not None and prev_read_t is not None and now > prev_read_t:
                            mbps = max(0.0, (r_b - prev_read) / (now - prev_read_t) / (1024.0 * 1024.0))
                        prev_read = r_b
                        prev_read_t = now
                        tot = depot_total_bytes[0]
                        emit(
                            f"MW3_EVENT|SPEED|{mbps:.1f}|{r_b}|{tot}|{prior_done_bytes}|{overall_est_total}|-1|validating"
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

    def process_line(raw_line: str, is_prompt: bool = False):
        nonlocal qr_collecting, qr_lines, qr_last_line_time, auth_cleared, auth_failed
        nonlocal app_unavail, last_error, depot_access_error, last_pct, last_emit_t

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

        # Check URL-based QR fallback if emitted by DepotDownloader or mock
        qr_url_m = QR_URL_RE.search(stripped)
        if qr_url_m:
            emit(f"MW3_EVENT|QR_URL|{qr_url_m.group(1)}")
            emit("MW3_EVENT|STAGE|qr|Scan the QR code with the Steam mobile app to start downloading.")
            return

        if "Use the Steam Mobile App to sign in with this QR code" in clean or "The QR code has changed" in clean:
            qr_collecting = True
            qr_lines = []
            qr_last_line_time = time.time()
            return

        # If bridged token wasn't accepted, DepotDownloader asks for password interactively.
        if "Enter account password for" in clean:
            if not use_qr:
                auth_failed = True
                try:
                    proc.terminate()
                except Exception:
                    pass
                return
            emit("MW3_EVENT|AUTH_PASSWORD|Enter your Steam password")
            return

        if "Use the Steam Mobile App to confirm your sign in" in clean:
            emit("MW3_EVENT|AUTH_MOBILE|Approve the sign-in request in your Steam Mobile App")
            return

        if (
            "Please enter your 2-factor auth code" in clean
            or "Please enter your 2 factor auth code" in clean
            or "Please enter the auth code sent to the email" in clean
        ):
            emit("MW3_EVENT|AUTH_CODE|Enter your Steam Guard code")
            return

        if any(
            tok in clean
            for tok in (
                "Got session token!",
                "Using Steam3 suggested CellID",
                "Downloading depot",
                "Pre-allocating",
                "Validating",
            )
        ):
            if not auth_cleared:
                auth_cleared = True
                emit("MW3_EVENT|AUTH_OK")
                emit(f"MW3_EVENT|STAGE|downloading|Downloading Depot {depot_idx} of {depot_total}: {depot_label}")

        if "Downloading depot" in clean or "Pre-allocating" in clean or "Validating" in clean:
            if "Validating" in clean:
                phase_hint[0] = "validating"
            elif "Pre-allocating" in clean:
                phase_hint[0] = "allocating"
            else:
                phase_hint[0] = "downloading"
            overall = ((depot_idx - 1) + last_pct / 100.0) / max(1, depot_total) * 100.0
            safe_msg = sanitize_line(stripped, secrets, install_dir, session_dir)
            emit(
                f"MW3_EVENT|PROGRESS|{depot_idx}|{depot_total}|{depot_id}|{depot_label}|{overall:.1f}|{last_pct:.1f}|{safe_msg}"
            )
            return

        m = PCT_RE.match(stripped)
        if m:
            phase_hint[0] = "downloading"
            if not auth_cleared:
                auth_cleared = True
                emit("MW3_EVENT|AUTH_OK")
                emit(f"MW3_EVENT|STAGE|downloading|Downloading Depot {depot_idx} of {depot_total}: {depot_label}")
            pct = float(m.group(1))
            rel = shorten_rel_path(m.group(2), install_dir)
            last_pct = pct
            now = time.time()
            if now - last_emit_t >= 0.25 or pct >= 99.9:
                last_emit_t = now
                overall = ((depot_idx - 1) + pct / 100.0) / max(1, depot_total) * 100.0
                emit(
                    f"MW3_EVENT|PROGRESS|{depot_idx}|{depot_total}|{depot_id}|{depot_label}|{overall:.1f}|{pct:.1f}|{rel}"
                )
            return

        low = stripped.lower()
        safe = sanitize_line(stripped, secrets, install_dir, session_dir)

        if any(
            k in low
            for k in (
                "access token was rejected",
                "invalidpassword",
                "accountlogondenied",
                "expired",
                "revoked",
                "unable to login to steam3",
                "failed to login",
            )
        ):
            if not use_qr and not auth_cleared:
                auth_failed = True
            last_error = safe
            emit(f"MW3_LOG|{safe}")
            return

        if any(
            k in low
            for k in (
                f"app {app_id} is not available from this account",
                f"depot {depot_id} is not available from this account",
                f"no valid depot key for {depot_id}",
                "unable to get license",
                "no license",
                "not licensed",
                "manifest not available",
            )
        ):
            depot_access_error = safe
            app_unavail = True
            last_error = safe
            emit(f"MW3_LOG|{safe}")
            return

        if any(k in low for k in ("error:", "accessdenied", "ratelimitexceeded", "cannot download", "depot not found")):
            last_error = safe
            emit(f"MW3_LOG|{safe}")
        elif safe and not is_prompt:
            emit(f"MW3_LOG|{safe}")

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
        ACTIVE_PROC = None
        try:
            os.close(master)
        except OSError:
            pass

    detected_user = username or detect_session_cached_username(session_dir)
    if detected_user and detected_user not in secrets:
        secrets.append(detected_user)

    manifest_path = os.path.join(install_dir, ".DepotDownloader", f"{depot_id}_{manifest_id}.manifest")
    if depot_access_error:
        rc = rc or 1
        last_error = depot_access_error
    elif rc == 0 and not os.path.isfile(manifest_path):
        if not last_error:
            last_error = f"Depot {depot_id} finished without its pinned manifest."
        rc = 1

    final_bytes = max(depot_bytes_done[0], read_manifest_compressed_size(install_dir, depot_id, manifest_id) or depot_est_bytes)
    if rc == 0 and not auth_failed:
        overall = (depot_idx / max(1, depot_total)) * 100.0
        emit(
            f"MW3_EVENT|PROGRESS|{depot_idx}|{depot_total}|{depot_id}|{depot_label}|{overall:.1f}|100.0|Depot {depot_id} complete"
        )
        return True, "", detected_user, final_bytes, False, False

    if not last_error:
        last_error = f"DepotDownloader exited with status {rc} on depot {depot_id}."
    return False, last_error, detected_user, depot_bytes_done[0], auth_failed, app_unavail


def _install_signal_handlers() -> None:
    def _on_signal(signum, frame):
        proc = ACTIVE_PROC
        if proc is not None and proc.poll() is None:
            try:
                proc.terminate()
                try:
                    proc.wait(timeout=2.0)
                except subprocess.TimeoutExpired:
                    proc.kill()
            except Exception:
                pass
        if ACTIVE_INSTALL_DIR:
            cleanup_orphan_sparse_files(ACTIVE_INSTALL_DIR, ACTIVE_DONE_DEPOTS)
        cleanup_session_dir()
        sys.exit(128 + signum)

    signal.signal(signal.SIGTERM, _on_signal)
    signal.signal(signal.SIGINT, _on_signal)


def main() -> int:
    global ACTIVE_SESSION_DIR, ACTIVE_INSTALL_DIR, ACTIVE_DONE_DEPOTS

    ap = argparse.ArgumentParser()
    ap.add_argument("--check-steam-token", default="", help="Check whether prefix-steam has a valid decryptable Steam token")
    ap.add_argument("--dd", default="", help="Path to native DepotDownloader binary")
    ap.add_argument("--dir", default="", help="Unified target MW3 directory")
    ap.add_argument("--steam-prefix", default="", help="Path to Siliconium prefix-steam")
    ap.add_argument("--cache-dir", default="", help="Directory for ephemeral 0700 session temp dir")
    ap.add_argument("--settings", default="", help="Path to Siliconium settings.conf")
    ap.add_argument("--plutonium-root", default="", help="Path to Plutonium AppData folder")
    ap.add_argument("--kit", default="", help="Path to Siliconium kit directory")
    ap.add_argument("--qr", action="store_true", help="Force Steam QR sign-in")
    ap.add_argument("--revalidate", action="store_true", help="Re-verify all depots")
    ap.add_argument("--max-downloads", type=int, default=16)
    args = ap.parse_args()

    if args.check_steam_token:
        acct, tok = extract_steam_token(args.check_steam_token)
        return 0 if (acct and tok) else 1

    if not args.dd or not args.dir:
        emit("ERROR: Missing --dd or --dir for Modern Warfare 3 download.")
        return 2

    _install_signal_handlers()
    install_dir = os.path.abspath(args.dir)
    ACTIVE_INSTALL_DIR = install_dir
    os.makedirs(install_dir, exist_ok=True)

    state = load_state(install_dir)
    done_depots = state.setdefault("depots", {})
    if not isinstance(done_depots, dict):
        done_depots = {}
        state["depots"] = done_depots
    ACTIVE_DONE_DEPOTS = done_depots

    queue = [
        item
        for item in DEPOTS
        if args.revalidate
        or done_depots.get(item[0]) != item[1]
        or not os.path.isfile(os.path.join(install_dir, ".DepotDownloader", f"{item[0]}_{item[1]}.manifest"))
    ]

    ok_space, avail_b, req_b = check_free_space(install_dir, queue)
    if not ok_space:
        avail_gb = avail_b / (1024.0 ** 3)
        req_gb = req_b / (1024.0 ** 3)
        emit(
            f"ERROR: Not enough free disk space on this drive ({avail_gb:.1f} GB available, at least {req_gb:.1f} GB required for Modern Warfare 3). Free up space or choose an external drive."
        )
        return 1

    session_parent = args.cache_dir if args.cache_dir else tempfile.gettempdir()
    os.makedirs(session_parent, exist_ok=True)
    session_dir = tempfile.mkdtemp(prefix="mw3-session-", dir=session_parent)
    os.chmod(session_dir, 0o700)
    ACTIVE_SESSION_DIR = session_dir

    secrets: list[str] = []
    use_qr = bool(args.qr)
    username = ""

    try:
        if queue and not use_qr:
            acct, jwt = extract_steam_token(args.steam_prefix)
            if acct and jwt:
                secrets.extend([acct, jwt])
                emit("MW3_EVENT|STAGE|preparing|Preparing Steam session...")
                if prime_and_seed_isolated_storage(args.dd, session_dir, acct, jwt):
                    username = acct
                else:
                    use_qr = True
            else:
                use_qr = True

        total_depots = len(DEPOTS)
        overall_est_total = sum(est for _, _, _, est in DEPOTS)
        completed_bytes = sum(
            est for dep_id, man_id, _, est in DEPOTS
            if (dep_id, man_id) not in [(q[0], q[1]) for q in queue]
        )

        in_progress = set(state.get("in_progress", []))

        for idx, (depot_id, manifest_id, label, est_bytes) in enumerate(DEPOTS, start=1):
            if (depot_id, manifest_id, label, est_bytes) not in queue:
                overall = (idx / total_depots) * 100.0
                emit(
                    f"MW3_EVENT|PROGRESS|{idx}|{total_depots}|{depot_id}|{label}|{overall:.1f}|100.0|Already downloaded"
                )
                continue

            manifest_file = os.path.join(install_dir, ".DepotDownloader", f"{depot_id}_{manifest_id}.manifest")
            need_validate = args.revalidate or (depot_id in in_progress) or os.path.isfile(manifest_file)
            in_progress.add(depot_id)
            state["in_progress"] = sorted(in_progress)
            save_state(install_dir, state)

            emit(f"MW3_EVENT|STAGE|downloading|Downloading Depot {idx} of {total_depots}: {label}")
            emit(
                f"MW3_EVENT|PROGRESS|{idx}|{total_depots}|{depot_id}|{label}|{((idx - 1) / total_depots) * 100.0:.1f}|0.0|Connecting to Steam..."
            )

            app_id = PRIMARY_APP_ID
            tried_fallback_app = False
            tried_qr_fallback = use_qr

            while True:
                ok, err, detected_user, depot_b, auth_failed, app_unavail = run_depot(
                    dd_bin=args.dd,
                    app_id=app_id,
                    depot_id=depot_id,
                    manifest_id=manifest_id,
                    depot_label=label,
                    depot_est_bytes=est_bytes,
                    depot_idx=idx,
                    depot_total=total_depots,
                    prior_done_bytes=completed_bytes,
                    overall_est_total=overall_est_total,
                    install_dir=install_dir,
                    session_dir=session_dir,
                    use_qr=use_qr,
                    username=username,
                    validate=need_validate,
                    max_downloads=args.max_downloads,
                    secrets=secrets,
                )

                if ok:
                    completed_bytes += depot_b
                    if detected_user:
                        username = detected_user
                        use_qr = False  # Reuse remembered token for Depot 2
                    break

                if auth_failed and not tried_qr_fallback:
                    tried_qr_fallback = True
                    use_qr = True
                    username = ""
                    emit("MW3_EVENT|STAGE|qr|Steam session could not be reused. Scan the QR code with the Steam mobile app.")
                    continue

                if app_unavail and not tried_fallback_app and app_id == PRIMARY_APP_ID:
                    tried_fallback_app = True
                    app_id = FALLBACK_APP_ID
                    emit(f"MW3_LOG|Retrying depot {depot_id} with fallback app {FALLBACK_APP_ID}.")
                    continue

                cleanup_orphan_sparse_files(install_dir, done_depots)
                low = err.lower()
                if any(k in low for k in ("no license", "unable to get license", "not licensed", "accessdenied", "not available from this account")):
                    emit(
                        f"ERROR: Steam did not grant access to Modern Warfare 3 depot {depot_id}. Make sure you are signed in to a regular Steam account."
                    )
                elif "ratelimitexceeded" in low:
                    emit("ERROR: Too many Steam sign-in attempts. Wait a few minutes and try again.")
                else:
                    emit(f"ERROR: {err}")
                return 1

            in_progress.discard(depot_id)
            state["in_progress"] = sorted(in_progress)
            done_depots[depot_id] = manifest_id
            save_state(install_dir, state)

        # Post-download verification
        emit("MW3_EVENT|STAGE|verifying|Verifying Modern Warfare 3 files...")
        ok_verify, verify_err = verify_iw5_folder(install_dir)
        if not ok_verify:
            emit(f"ERROR: Downloaded files failed verification: {verify_err}")
            return 1

        # Clean up .DepotDownloader metadata only after full verification succeeds
        dd_meta = os.path.join(install_dir, ".DepotDownloader")
        if os.path.isdir(dd_meta):
            shutil.rmtree(dd_meta, ignore_errors=True)
        state_file = os.path.join(install_dir, STATE_FILE)
        if os.path.isfile(state_file):
            try:
                os.unlink(state_file)
            except OSError:
                pass

        # Persist IW5_DIR and link Plutonium config.json if present
        persist_iw5_setting(args.settings, install_dir)
        link_plutonium_config(args.kit, args.plutonium_root, install_dir)

        emit("MW3_EVENT|STAGE|done|Modern Warfare 3 is ready to play.")
        emit("MW3_EVENT|COMPLETE")
        return 0
    finally:
        cleanup_session_dir()


if __name__ == "__main__":
    sys.exit(main())
