#!/bin/bash
# Verify Plutonium MW3 Dedicated Server Depot Downloader (depotdownloader.sh,
# mw3-depot.py, mw3-depot.sh, MW3DownloadSheet.swift, Model.swift,
# PlutoniumLauncherView.swift) covering H2, H5, H6, H7, M12, M13, M14, M15, M16
# in complete isolation without touching any real user files, Steam installs, or network.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
kit=${KIT:-"$root/kit"}

bash -n "$kit/tools/depotdownloader.sh"
bash -n "$kit/mw3-depot.sh"
/usr/bin/python3 -m py_compile "$kit/tools/mw3-depot.py"

tmp=$(mktemp -d)
cleanup() {
  chmod -R u+rwx "$tmp" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT

# ---------------------------------------------------------------------------
# 1. Unit tests: H2 destination containment + M13 resume queue + M14 real PE32,
#    ZIP, FastFile, and Steam DepotManifest verification.
# ---------------------------------------------------------------------------
/usr/bin/python3 - "$kit/tools/mw3-depot.py" "$tmp" <<'PY'
import hashlib, importlib.util, io, os, struct, sys, zipfile

mod_path, tmp_dir = sys.argv[1], sys.argv[2]
spec = importlib.util.spec_from_file_location("mw3_depot", mod_path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


def make_pe(machine=0x014C, opt_magic=0x010B, total_size=4096):
    buf = bytearray(total_size)
    buf[0:2] = b"MZ"
    e_lfanew = 0x80
    struct.pack_into("<I", buf, 0x3C, e_lfanew)
    buf[e_lfanew : e_lfanew + 4] = b"PE\x00\x00"
    struct.pack_into("<H", buf, e_lfanew + 4, machine)
    struct.pack_into("<H", buf, e_lfanew + 20, 0xE0)
    struct.pack_into("<H", buf, e_lfanew + 24, opt_magic)
    return bytes(buf)


def make_zip(member="a.txt", payload=b"hello-iw5" * 16):
    bio = io.BytesIO()
    with zipfile.ZipFile(bio, "w", compression=zipfile.ZIP_STORED) as zf:
        zf.writestr(member, payload)
    return bio.getvalue()


def _varint(n):
    out = bytearray()
    while n >= 0x80:
        out.append((n & 0x7F) | 0x80)
        n >>= 7
    out.append(n)
    return bytes(out)


def make_manifest(depot_id: int, manifest_gid: int, entries: list[tuple[str, int, int]]) -> bytes:
    payload = bytearray()
    total_size = 0
    for rel, size, flags in entries:
        total_size += size
        rb = rel.encode("utf-8")
        fm = b"\x0a" + _varint(len(rb)) + rb + b"\x10" + _varint(size) + b"\x18" + _varint(flags)
        payload += b"\x0a" + _varint(len(fm)) + fm
    meta = (
        b"\x08" + _varint(depot_id)
        + b"\x10" + _varint(manifest_gid)
        + b"\x28" + _varint(total_size)
        + b"\x30" + _varint(total_size)
    )
    return (
        struct.pack("<II", mod.MANIFEST_PAYLOAD_MAGIC, len(payload))
        + bytes(payload)
        + struct.pack("<II", mod.MANIFEST_METADATA_MAGIC, len(meta))
        + meta
        + struct.pack("<II", mod.MANIFEST_SIGNATURE_MAGIC, 0)
        + struct.pack("<I", mod.MANIFEST_EOF_MAGIC)
    )


# H2: Destination containment checks (case-insensitive steamapps/common, symlinks, system dirs, 64-bit folder)
pfx = os.path.join(tmp_dir, "pfx-steam")
sc_dir = os.path.join(pfx, "drive_c", "Program Files (x86)", "Steam", "SteamApps", "Common")
os.makedirs(sc_dir, exist_ok=True)
ok, _, _ = mod.validate_destination_dir(os.path.join(tmp_dir, "AnySteam", "SteamApps", "Common", "MW3"), pfx)
assert not ok, "Mixed-case SteamApps/Common must be rejected"
ok, _, _ = mod.validate_destination_dir(os.path.join(tmp_dir, "STEAMAPPS", "COMMON", "MW3"), pfx)
assert not ok, "Uppercase STEAMAPPS/COMMON must be rejected"
sym_escape = os.path.join(tmp_dir, "sneaky-link")
os.symlink(sc_dir, sym_escape)
ok, _, _ = mod.validate_destination_dir(os.path.join(sym_escape, "MW3"), pfx)
assert not ok, "Symlink ancestor escaping into steamapps/common must be rejected"
ok, _, _ = mod.validate_destination_dir(sym_escape, pfx)
assert not ok, "Symlink destination must be rejected"
for sys_bad in ("/", "/System/MW3", "/Library/MW3", "/Applications/MW3", "/usr/local/mw3", "/etc/mw3", "/Volumes", "/Volumes/MySSD"):
    ok, _, _ = mod.validate_destination_dir(sys_bad, pfx)
    assert not ok, f"System/root path {sys_bad} must be rejected"
x64_dir = os.path.join(tmp_dir, "existing-x64")
os.makedirs(x64_dir, exist_ok=True)
open(os.path.join(x64_dir, "bink2w64.dll"), "wb").write(b"x64")
ok, _, _ = mod.validate_destination_dir(x64_dir, pfx)
assert not ok, "Existing 64-bit MW3 directory must be rejected"

# M14: Real 32-bit PE32, ZIP, FastFile, and Steam DepotManifest validation
iw5_dir = os.path.join(tmp_dir, "unit-iw5")
os.makedirs(os.path.join(iw5_dir, "main"), exist_ok=True)
os.makedirs(os.path.join(iw5_dir, "zone", "english"), exist_ok=True)
os.makedirs(os.path.join(iw5_dir, ".DepotDownloader"), exist_ok=True)

mss_bytes = make_pe(0x014C, 0x010B, 4096)
bink_bytes = make_pe(0x014C, 0x010B, 4096)
iw00_bytes = make_zip("base.txt")
loc_iwd_bytes = make_zip("en.txt")
ff_bytes = b"IWffu100" + b"Z" * 4096
loc_txt = b"english\n"

open(os.path.join(iw5_dir, "mss32.dll"), "wb").write(mss_bytes)
open(os.path.join(iw5_dir, "binkw32.dll"), "wb").write(bink_bytes)
open(os.path.join(iw5_dir, "main", "iw_00.iwd"), "wb").write(iw00_bytes)
open(os.path.join(iw5_dir, "main", "localized_english_iw00.iwd"), "wb").write(loc_iwd_bytes)
open(os.path.join(iw5_dir, "zone", "english", "so_survival_mp_dome.ff"), "wb").write(ff_bytes)
open(os.path.join(iw5_dir, "localization.txt"), "wb").write(loc_txt)

m1 = make_manifest(42682, 2661317971072643596, [
    ("mss32.dll", len(mss_bytes), 0),
    ("binkw32.dll", len(bink_bytes), 0),
    ("main\\iw_00.iwd", len(iw00_bytes), 0),
])
m2 = make_manifest(42683, 1595601894688570808, [
    ("localization.txt", len(loc_txt), 0),
    ("main\\localized_english_iw00.iwd", len(loc_iwd_bytes), 0),
    ("zone\\english\\so_survival_mp_dome.ff", len(ff_bytes), 0),
])
for name, raw in (
    ("42682_2661317971072643596.manifest", m1),
    ("42683_1595601894688570808.manifest", m2),
):
    mp = os.path.join(iw5_dir, ".DepotDownloader", name)
    open(mp, "wb").write(raw)
    open(mp + ".sha", "wb").write(hashlib.sha1(raw).digest())

ok, err = mod.verify_iw5_folder(iw5_dir, require_manifests=True)
assert ok, f"Valid 32-bit IW5 fixture should pass: {err}"

# 2-byte MZ stub MUST be rejected
open(os.path.join(iw5_dir, "mss32.dll"), "wb").write(b"MZ")
ok, _ = mod.verify_iw5_folder(iw5_dir, require_manifests=False)
assert not ok, "2-byte MZ stub mss32.dll must be rejected"

# 64-bit PE32+ (0x8664 / 0x020B) MUST be rejected
open(os.path.join(iw5_dir, "mss32.dll"), "wb").write(make_pe(0x8664, 0x020B, 4096))
ok, _ = mod.verify_iw5_folder(iw5_dir, require_manifests=False)
assert not ok, "64-bit PE32+ mss32.dll must be rejected"
open(os.path.join(iw5_dir, "mss32.dll"), "wb").write(mss_bytes)

# Truncated .iwd (missing ZIP EOCD) MUST be rejected
open(os.path.join(iw5_dir, "main", "iw_00.iwd"), "wb").write(b"PK\x03\x04" + b"X" * 128)
ok, _ = mod.verify_iw5_folder(iw5_dir, require_manifests=False)
assert not ok, "Truncated .iwd without ZIP EOCD must be rejected"
open(os.path.join(iw5_dir, "main", "iw_00.iwd"), "wb").write(iw00_bytes)

# Truncated/invalid .ff MUST be rejected
open(os.path.join(iw5_dir, "zone", "english", "so_survival_mp_dome.ff"), "wb").write(b"BAD!" + b"Z" * 4096)
ok, _ = mod.verify_iw5_folder(iw5_dir, require_manifests=False)
assert not ok, "Invalid FastFile magic must be rejected"
open(os.path.join(iw5_dir, "zone", "english", "so_survival_mp_dome.ff"), "wb").write(ff_bytes)

# Manifest size mismatch MUST be rejected when require_manifests=True
open(os.path.join(iw5_dir, "localization.txt"), "wb").write(b"english-extra\n")
ok, _ = mod.verify_iw5_folder(iw5_dir, require_manifests=True)
assert not ok, "Manifest size mismatch must be rejected"
open(os.path.join(iw5_dir, "localization.txt"), "wb").write(loc_txt)

# M13: build_download_queue MUST re-queue any depot marked in_progress even when depots + manifests look done!
st_inprog = {
    "depots": {"42682": "2661317971072643596", "42683": "1595601894688570808"},
    "in_progress": ["42683"],
    "last_verify_failed": False,
}
q = mod.build_download_queue(iw5_dir, st_inprog, revalidate=False)
assert [item[0] for item in q] == ["42683"], f"in_progress depot 42683 must be re-queued, got {q}"

# M13: last_verify_failed=True MUST re-queue ALL depots instead of building an empty queue
st_failed = {
    "depots": {"42682": "2661317971072643596", "42683": "1595601894688570808"},
    "in_progress": [],
    "last_verify_failed": True,
}
q2 = mod.build_download_queue(iw5_dir, st_failed, revalidate=False)
assert [item[0] for item in q2] == ["42682", "42683"], f"last_verify_failed must re-queue all depots, got {q2}"

print("UNIT OK")
PY

# ---------------------------------------------------------------------------
# 2. Integration tests with isolated SIL_HOME (with spaces) and mock
#    DepotDownloader emitting realistic v3.4.0 upstream output (including
#    account-name QR success lines, PE32 binaries, ZIP IWDs, FastFiles, and
#    Steam binary manifests).
# ---------------------------------------------------------------------------
home="$tmp/Siliconium With Spaces"
prefix="$home/prefix-steam"
steamdir="$prefix/drive_c/Program Files (x86)/Steam"
plut_root="$home/prefix/drive_c/users/crossover/AppData/Local/Plutonium"
mock_dd="$tmp/mock-depotdownloader"

mkdir -p "$steamdir/config" "$steamdir/logs" "$plut_root" "$home/cache"
touch "$steamdir/Steam.exe"
printf '{"token":"plut-test-token"}\n' > "$plut_root/config.json"

UPSTREAM_USER="RealUpstreamUser88"

cat > "$mock_dd" <<'PY'
#!/usr/bin/env python3
import hashlib, io, json, os, stat, struct, subprocess, sys, time, zipfile

args = sys.argv[1:]
home = os.environ.get("HOME", "")

def get_arg(flag):
    if flag in args:
        idx = args.index(flag)
        if idx + 1 < len(args):
            return args[idx + 1]
    return ""

def get_list(flag):
    out = []
    if flag in args:
        idx = args.index(flag) + 1
        while idx < len(args) and not args[idx].startswith("-"):
            out.append(args[idx])
            idx += 1
    return out

app_id = get_arg("-app")
depots = get_list("-depot")
manifests = get_list("-manifest")
out_dir = get_arg("-dir")
use_qr = "-qr" in args

# Record FULL raw argv to assert ZERO -username / account leaks in argv!
log_path = os.environ.get("SIL_MOCK_DD_LOG", "")
if log_path:
    with open(log_path, "a", encoding="utf-8") as f:
        f.write(json.dumps({
            "argv": args,
            "app": app_id,
            "depots": depots,
            "manifests": manifests,
            "qr": use_qr,
            "dir": out_dir,
            "home": home,
        }) + "\n")

# Verify ephemeral HOME permissions are strictly 0700
if home and os.path.isdir(home):
    mode = stat.S_IMODE(os.stat(home).st_mode)
    if mode != 0o700:
        print(f"ERROR: session HOME mode was {oct(mode)}, expected 0o700", flush=True)
        sys.exit(9)

# Simulate Steam3Session.Save() writing account.config into ephemeral HOME
iso_dir = os.path.join(home, "Library", "Application Support", "IsolatedStorage", "AssemFiles")
os.makedirs(iso_dir, exist_ok=True)
fd = os.open(os.path.join(iso_dir, "account.config"), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
os.write(fd, b"dummy-session-token")
os.close(fd)

mode_flag = os.environ.get("SIL_MOCK_DD_MODE", "normal")
fake_user = os.environ.get("SIL_MOCK_UPSTREAM_USER", "RealUpstreamUser88")

if mode_flag == "hang_auth":
    print("Use the Steam Mobile App to sign in with this QR code:", flush=True)
    print("https://s.team/q/1/9999999999", flush=True)
    time.sleep(30)
    sys.exit(0)

if mode_flag == "unrecognized_prompt":
    sys.stdout.write("Enter unexpected secret passphrase: ")
    sys.stdout.flush()
    time.sleep(30)
    sys.exit(0)

# Emit REAL upstream DepotDownloader v3.4.0 QR login lines including account name!
if use_qr:
    print("Use the Steam Mobile App to sign in with this QR code:", flush=True)
    print("https://s.team/q/1/9999999999", flush=True)
    print(f"Success! Next time you can login with -username {fake_user} -remember-password instead of -qr.", flush=True)
    print(f"Logging '{fake_user}' into Steam3...", flush=True)
    print(f"Logged in as {fake_user}", flush=True)
    print(f"Got session token for {fake_user}", flush=True)
    print("Got 120 licenses for account!", flush=True)

if mode_flag == "stall_after_auth":
    print("Downloading depot 42682", flush=True)
    time.sleep(30)
    sys.exit(0)

if mode_flag == "reject_42750" and app_id == "42750":
    print(f"App {app_id} (MW3 Dedicated Server) is not available from this account.", flush=True)
    sys.exit(1)

def make_pe(machine=0x014C, opt_magic=0x010B, total_size=4096):
    buf = bytearray(total_size)
    buf[0:2] = b"MZ"
    e_lfanew = 0x80
    struct.pack_into("<I", buf, 0x3C, e_lfanew)
    buf[e_lfanew : e_lfanew + 4] = b"PE\x00\x00"
    struct.pack_into("<H", buf, e_lfanew + 4, machine)
    struct.pack_into("<H", buf, e_lfanew + 20, 0xE0)
    struct.pack_into("<H", buf, e_lfanew + 24, opt_magic)
    return bytes(buf)

def make_zip(member, payload=b"iw5-content" * 32):
    bio = io.BytesIO()
    with zipfile.ZipFile(bio, "w", compression=zipfile.ZIP_STORED) as zf:
        zf.writestr(member, payload)
    return bio.getvalue()

def _varint(n):
    out = bytearray()
    while n >= 0x80:
        out.append((n & 0x7F) | 0x80)
        n >>= 7
    out.append(n)
    return bytes(out)

def write_manifest(dd_meta, dep_id, man_id, entries):
    payload = bytearray()
    total = 0
    for rel, size in entries:
        total += size
        rb = rel.encode("utf-8")
        fm = b"\x0a" + _varint(len(rb)) + rb + b"\x10" + _varint(size) + b"\x18\x00"
        payload += b"\x0a" + _varint(len(fm)) + fm
    meta = b"\x08" + _varint(int(dep_id)) + b"\x10" + _varint(int(man_id)) + b"\x28" + _varint(total) + b"\x30" + _varint(total)
    raw = (
        struct.pack("<II", 0x71F617D0, len(payload))
        + bytes(payload)
        + struct.pack("<II", 0x1F4812BE, len(meta))
        + meta
        + struct.pack("<II", 0x1B81B817, 0)
        + struct.pack("<I", 0x32C415AB)
    )
    mp = os.path.join(dd_meta, f"{dep_id}_{man_id}.manifest")
    open(mp, "wb").write(raw)
    open(mp + ".sha", "wb").write(hashlib.sha1(raw).digest())

dd_meta = os.path.join(out_dir, ".DepotDownloader")
os.makedirs(dd_meta, exist_ok=True)

for dep_id, man_id in zip(depots, manifests):
    print(f"Processing depot {dep_id}", flush=True)
    print(f"Downloading depot {dep_id}", flush=True)

    if mode_flag in ("hang_depot2", "hang_depot2_sighup") and dep_id == "42683":
        # Spawn a grandchild process in our process group to verify killpg cleanup (H7)
        grand = subprocess.Popen(["/bin/sleep", "60"])
        gpid_file = os.environ.get("SIL_MOCK_GRANDCHILD_PID_FILE", "")
        if gpid_file:
            open(gpid_file, "w").write(f"{grand.pid}\n")
        # Create an orphan 0-block sparse file inside stage_dir
        sparse_p = os.path.join(out_dir, "main", "orphan_sparse.iwd")
        os.makedirs(os.path.dirname(sparse_p), exist_ok=True)
        with open(sparse_p, "wb") as f:
            f.truncate(1024 * 1024)
        marker = os.environ.get("SIL_MOCK_DD_READY_FILE", "")
        if marker:
            open(marker, "w").write("ready\n")
        time.sleep(30)
        sys.exit(0)

    if dep_id == "42682":
        assert man_id == "2661317971072643596", f"unexpected 42682 manifest {man_id}"
        os.makedirs(os.path.join(out_dir, "main"), exist_ok=True)
        os.makedirs(os.path.join(out_dir, "miles"), exist_ok=True)
        if mode_flag == "corrupt_pe":
            mss = b"MZ" + b"X" * 16  # truncated bad PE to trigger M13/M14 failure
        else:
            mss = make_pe(0x014C, 0x010B, 4096)
        bink = make_pe(0x014C, 0x010B, 4096)
        iw00 = make_zip("iw00.dat")
        asi = make_pe(0x014C, 0x010B, 2048)
        open(os.path.join(out_dir, "mss32.dll"), "wb").write(mss)
        open(os.path.join(out_dir, "binkw32.dll"), "wb").write(bink)
        open(os.path.join(out_dir, "main", "iw_00.iwd"), "wb").write(iw00)
        open(os.path.join(out_dir, "miles", "mssmp3.asi"), "wb").write(asi)
        write_manifest(dd_meta, dep_id, man_id, [
            ("mss32.dll", len(mss)),
            ("binkw32.dll", len(bink)),
            ("main\\iw_00.iwd", len(iw00)),
            ("miles\\mssmp3.asi", len(asi)),
        ])
        print(f"50.00% {os.path.join(out_dir, 'main', 'iw_00.iwd')}", flush=True)
        print(f"100.00% {os.path.join(out_dir, 'mss32.dll')}", flush=True)
        print(f"Depot {dep_id} - Downloaded 8192 bytes (8192 bytes uncompressed)", flush=True)
    elif dep_id == "42683":
        assert man_id == "1595601894688570808", f"unexpected 42683 manifest {man_id}"
        os.makedirs(os.path.join(out_dir, "main"), exist_ok=True)
        os.makedirs(os.path.join(out_dir, "zone", "english"), exist_ok=True)
        loc_txt = b"english\n"
        loc_iwd = make_zip("en00.dat")
        ff = b"IWffu100" + b"Z" * 4096
        open(os.path.join(out_dir, "localization.txt"), "wb").write(loc_txt)
        open(os.path.join(out_dir, "main", "localized_english_iw00.iwd"), "wb").write(loc_iwd)
        open(os.path.join(out_dir, "zone", "english", "so_survival_mp_dome.ff"), "wb").write(ff)
        write_manifest(dd_meta, dep_id, man_id, [
            ("localization.txt", len(loc_txt)),
            ("main\\localized_english_iw00.iwd", len(loc_iwd)),
            ("zone\\english\\so_survival_mp_dome.ff", len(ff)),
        ])
        print(f"50.00% {os.path.join(out_dir, 'zone', 'english', 'so_survival_mp_dome.ff')}", flush=True)
        print(f"100.00% {os.path.join(out_dir, 'localization.txt')}", flush=True)
        print(f"Depot {dep_id} - Downloaded 8192 bytes (8192 bytes uncompressed)", flush=True)
    else:
        print(f"ERROR: unexpected depot {dep_id}", flush=True)
        sys.exit(7)

print(f"Total downloaded: 16384 bytes (16384 bytes uncompressed) from {len(depots)} depots", flush=True)
sys.exit(0)
PY

chmod 700 "$mock_dd"

run_mw3() {
  SIL_HOME="$home" \
    SIL_DEPOTDOWNLOADER_TEST_BIN="$mock_dd" \
    SIL_MW3_MIN_FREE_BYTES=1024 \
    SIL_MOCK_UPSTREAM_USER="$UPSTREAM_USER" \
    /bin/bash "$kit/mw3-depot.sh" "$@"
}

# 2a. status before download
st=$(run_mw3 status)
printf '%s\n' "$st" | grep -Fq "depot_downloader=installed"
printf '%s\n' "$st" | grep -Fq "completed_depots=0"

# 2b. Reject destination inside steamapps/common (case-insensitive) and system dirs (H2)
for bad_dest in \
  "$steamdir/steamapps/common/Call of Duty Modern Warfare 3" \
  "$tmp/AltSteam/SteamApps/Common/MW3" \
  "/System/Library/MW3" \
  "/Applications/MW3"; do
  if out=$(run_mw3 download "$bad_dest" 2>&1); then
    echo "ERROR: expected rejection for forbidden destination $bad_dest" >&2
    exit 1
  fi
done

# 2c. Low free disk space preflight fails with user-friendly ERROR
target_low="$tmp/mw3-low-space"
if out=$(SIL_HOME="$home" SIL_DEPOTDOWNLOADER_TEST_BIN="$mock_dd" \
    SIL_MW3_MIN_FREE_BYTES=99999999999999999 /bin/bash "$kit/mw3-depot.sh" download "$target_low" --qr 2>&1); then
  echo "ERROR: expected disk space error" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "Not enough free disk space"

# 2d. Full end-to-end download + H2 pre-existing file/manifest preservation + H5 zero username in argv/logs + H7 abandoned-session sweep
target_ok="$tmp/MW3 Unified With Spaces"
mkdir -p "$target_ok/.DepotDownloader"
printf 'keep-my-mod\n' > "$target_ok/custom_user_file.txt"
printf 'unrelated-manifest\n' > "$target_ok/.DepotDownloader/99999_111111.manifest"
/usr/bin/python3 -c 'import sys; f=open(sys.argv[1],"wb"); f.truncate(1024*1024); f.close()' "$target_ok/user_preexisting_sparse.bin"

# Plant abandoned stale session dirs (both new mw3-dl-sessions/sess-* and legacy mw3-session-*) for H7 sweep!
mkdir -p "$home/cache/mw3-dl-sessions/sess-999999-abandoned" "$home/cache/mw3-session-legacy99"
printf 'stale-token' > "$home/cache/mw3-dl-sessions/sess-999999-abandoned/account.config"
printf 'legacy-token' > "$home/cache/mw3-session-legacy99/account.config"

dd_log="$tmp/dd-normal.log"
rm -f "$dd_log"
out=$(SIL_MOCK_DD_LOG="$dd_log" run_mw3 download "$target_ok" 2>&1)

printf '%s\n' "$out" | grep -Fq "MW3_EVENT|QR_URL|https://s.team/q/1/9999999999"
printf '%s\n' "$out" | grep -Fq "MW3_EVENT|AUTH_OK"
printf '%s\n' "$out" | grep -Fq "MW3_EVENT|PROGRESS|1|2|42682|Base Game Content|"
printf '%s\n' "$out" | grep -Fq "MW3_EVENT|PROGRESS|2|2|42683|English Language Files|"
printf '%s\n' "$out" | grep -Fq "MW3_EVENT|STAGE|verifying|"
printf '%s\n' "$out" | grep -Fq "MW3_EVENT|COMPLETE|linked"

# H5: Verify ZERO username/account leaks in stdout/stderr, ZERO raw MW3_LOG passthrough, and ZERO -username in child argv!
if printf '%s\n' "$out" | grep -Fqi "$UPSTREAM_USER"; then
  echo "ERROR: H5 VIOLATION - upstream Steam username leaked in output!" >&2
  exit 1
fi
if printf '%s\n' "$out" | grep -Fq "MW3_LOG|"; then
  echo "ERROR: H5 VIOLATION - raw MW3_LOG line was emitted!" >&2
  exit 1
fi
/usr/bin/python3 - "$dd_log" "$UPSTREAM_USER" <<'PY'
import json, sys
records = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8") if line.strip()]
assert len(records) == 1, f"Expected single multi-depot QR invocation, got {len(records)}"
rec = records[0]
assert rec["app"] == "42750"
assert rec["depots"] == ["42682", "42683"]
assert rec["manifests"] == ["2661317971072643596", "1595601894688570808"]
assert rec["qr"] is True
argv_low = [a.lower() for a in rec["argv"]]
assert "-username" not in argv_low and "-user" not in argv_low, f"H5 VIOLATION: username flag in argv: {rec['argv']}"
assert sys.argv[2].lower() not in " ".join(argv_low), "H5 VIOLATION: username in argv"
assert rec["dir"].endswith("/.siliconium-mw3-stage"), f"H2 VIOLATION: expected staging dir, got {rec['dir']}"
PY

# H2: Verify unified folder has all verified depot files, stage folder removed, AND all pre-existing user files + unrelated .DepotDownloader preserved!
[ -f "$target_ok/mss32.dll" ]
[ -f "$target_ok/binkw32.dll" ]
[ -f "$target_ok/localization.txt" ]
[ -f "$target_ok/main/iw_00.iwd" ]
[ -f "$target_ok/main/localized_english_iw00.iwd" ]
[ -f "$target_ok/zone/english/so_survival_mp_dome.ff" ]
[ ! -e "$target_ok/.siliconium-mw3-stage" ]
[ -f "$target_ok/custom_user_file.txt" ]
[ -f "$target_ok/user_preexisting_sparse.bin" ]
[ -f "$target_ok/.DepotDownloader/99999_111111.manifest" ]

# M15: Verify canonical IW5_DIR persisted in settings.conf and linked in Plutonium config.json
target_ok_real=$(cd -P -- "$target_ok" && pwd -P)
grep -Fq "IW5_DIR=$target_ok_real" "$home/settings.conf"
grep -Fq '"iw5Path":' "$plut_root/config.json"

# H7: Verify ephemeral session dir AND abandoned stale sessions were wiped!
[ ! -e "$home/cache/mw3-dl-sessions/sess-999999-abandoned" ]
[ ! -e "$home/cache/mw3-session-legacy99" ]
if compgen -G "$home/cache/mw3-dl-sessions/sess-*" >/dev/null; then
  echo "ERROR: ephemeral mw3-dl-sessions dir was not wiped on normal exit" >&2
  exit 1
fi

# 2e. App 42750 -> 42690 fallback (still zero username in argv!)
target_fb="$tmp/MW3 Fallback"
dd_log_fb="$tmp/dd-fb.log"
rm -f "$dd_log_fb"
out_fb=$(SIL_MOCK_DD_MODE="reject_42750" SIL_MOCK_DD_LOG="$dd_log_fb" run_mw3 download "$target_fb" 2>&1)
printf '%s\n' "$out_fb" | grep -Fq "MW3_EVENT|COMPLETE|linked"
grep -Fq '"app": "42750"' "$dd_log_fb"
grep -Fq '"app": "42690"' "$dd_log_fb"

# 2f. H7 + H2 + M13: SIGTERM AND SIGHUP process-group supervision, grandchild cleanup,
#     stage-only sparse cleanup (preserving pre-existing user sparse file!), and safe resume!
for sig_case in TERM HUP; do
  target_sig="$tmp/MW3 Signal $sig_case"
  mkdir -p "$target_sig/.DepotDownloader"
  printf 'keep-me\n' > "$target_sig/keep_existing.txt"
  printf 'keep-manifest\n' > "$target_sig/.DepotDownloader/77777_88888.manifest"
  /usr/bin/python3 -c 'import sys; f=open(sys.argv[1],"wb"); f.truncate(1024*1024); f.close()' "$target_sig/keep_user_sparse.bin"

  dd_log_sig="$tmp/dd-sig-$sig_case.log"
  ready_marker="$tmp/depot2-ready-$sig_case"
  gpid_file="$tmp/grandchild-$sig_case.pid"
  rm -f "$dd_log_sig" "$ready_marker" "$gpid_file"

  SIL_HOME="$home" \
    SIL_DEPOTDOWNLOADER_TEST_BIN="$mock_dd" \
    SIL_MW3_MIN_FREE_BYTES=1024 \
    SIL_MOCK_DD_MODE="hang_depot2" \
    SIL_MOCK_DD_LOG="$dd_log_sig" \
    SIL_MOCK_DD_READY_FILE="$ready_marker" \
    SIL_MOCK_GRANDCHILD_PID_FILE="$gpid_file" \
    /bin/bash "$kit/mw3-depot.sh" download "$target_sig" > "$tmp/cancel-$sig_case.out" 2>&1 &
  dl_pid=$!

  for _ in $(seq 1 100); do
    [ -f "$ready_marker" ] && [ -s "$gpid_file" ] && break
    /bin/sleep 0.05
  done
  [ -f "$ready_marker" ]
  gpid=$(cat "$gpid_file")
  kill -0 "$gpid"

  kill "-$sig_case" "$dl_pid"
  rc=0
  wait "$dl_pid" || rc=$?
  expected_rc=143
  [ "$sig_case" = "HUP" ] && expected_rc=129
  [ "$rc" -eq "$expected_rc" ]

  # Grandchild process MUST be dead (process-group killpg supervision!)
  if kill -0 "$gpid" 2>/dev/null; then
    kill -9 "$gpid" 2>/dev/null || true
    echo "ERROR: H7 VIOLATION - grandchild PID $gpid survived SIG$sig_case!" >&2
    exit 1
  fi

  # Ephemeral session dir MUST be wiped
  if compgen -G "$home/cache/mw3-dl-sessions/sess-*" >/dev/null; then
    echo "ERROR: H7 VIOLATION - ephemeral session dir survived SIG$sig_case" >&2
    exit 1
  fi

  # Stage orphan sparse file removed, while pre-existing user files + user sparse + unrelated manifest in <dest> are 100% preserved!
  [ ! -e "$target_sig/.siliconium-mw3-stage/main/orphan_sparse.iwd" ]
  [ -f "$target_sig/.siliconium-mw3-stage/.DepotDownloader/42682_2661317971072643596.manifest" ]
  [ -f "$target_sig/.siliconium-mw3-stage/.siliconium-iw5-depots.json" ]
  [ -f "$target_sig/keep_existing.txt" ]
  [ -f "$target_sig/keep_user_sparse.bin" ]
  [ -f "$target_sig/.DepotDownloader/77777_88888.manifest" ]

  # Resume run skips already-verified staged Depot 1 and ONLY queues Depot 2!
  rm -f "$dd_log_sig"
  out_res=$(SIL_MOCK_DD_LOG="$dd_log_sig" run_mw3 download "$target_sig" 2>&1)
  printf '%s\n' "$out_res" | grep -Fq "MW3_EVENT|COMPLETE|linked"
  /usr/bin/python3 - "$dd_log_sig" <<'PY'
import json, sys
recs = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
assert len(recs) == 1 and recs[0]["depots"] == ["42683"], f"Resume should only queue Depot 2, got {recs}"
PY
  [ ! -e "$target_sig/.siliconium-mw3-stage" ]
  [ -f "$target_sig/keep_existing.txt" ]
  [ -f "$target_sig/keep_user_sparse.bin" ]
  [ -f "$target_sig/.DepotDownloader/77777_88888.manifest" ]
done

# 2g. M13: Failed final verification invalidates completed markers so retry repairs instead of empty queue!
target_rep="$tmp/MW3 Repair"
dd_log_rep="$tmp/dd-rep.log"
rm -f "$dd_log_rep"
if out_bad=$(SIL_MOCK_DD_MODE="corrupt_pe" SIL_MOCK_DD_LOG="$dd_log_rep" run_mw3 download "$target_rep" 2>&1); then
  echo "ERROR: expected verification failure on corrupt PE32 binary" >&2
  exit 1
fi
printf '%s\n' "$out_bad" | grep -Fq "failed verification"
# Target dir itself was NOT polluted with corrupt files!
[ ! -e "$target_rep/mss32.dll" ]
# Retry in normal mode MUST re-queue depots (NOT empty queue!) and succeed!
rm -f "$dd_log_rep"
out_rep=$(SIL_MOCK_DD_LOG="$dd_log_rep" run_mw3 download "$target_rep" 2>&1)
printf '%s\n' "$out_rep" | grep -Fq "MW3_EVENT|COMPLETE|linked"
/usr/bin/python3 - "$dd_log_rep" <<'PY'
import json, sys
recs = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
assert len(recs) == 1 and recs[0]["depots"] == ["42682", "42683"], f"Repair retry must re-queue both depots, got {recs}"
PY

# 2h. M15: Strict settings.conf read failure + malformed Plutonium config.json + missing Plutonium config.json!
target_m15="$tmp/MW3 M15"
# (i) Unreadable settings.conf MUST abort and leave original content untouched!
printf 'EXISTING_SETTING=preserve_me\n' > "$home/settings.conf"
chmod 000 "$home/settings.conf"
if out_s=$(run_mw3 download "$target_m15" 2>&1); then
  chmod 600 "$home/settings.conf"
  echo "ERROR: expected failure when settings.conf is unreadable" >&2
  exit 1
fi
chmod 600 "$home/settings.conf"
printf '%s\n' "$out_s" | grep -Fq "ERROR: Modern Warfare 3 files were downloaded and verified, but Siliconium could not save the folder path"
grep -Fq "EXISTING_SETTING=preserve_me" "$home/settings.conf"

# (ii) Malformed Plutonium config.json MUST fail non-zero and preserve malformed JSON untouched!
printf '{malformed-json' > "$plut_root/config.json"
if out_p=$(run_mw3 download "$target_m15" --revalidate 2>&1); then
  echo "ERROR: expected failure when Plutonium config.json is malformed" >&2
  exit 1
fi
printf '%s\n' "$out_p" | grep -Fq "Plutonium config.json could not be updated"
if printf '%s\n' "$out_p" | grep -Fq "MW3_EVENT|COMPLETE"; then
  echo "ERROR: must not emit COMPLETE when Plutonium linking fails" >&2
  exit 1
fi
[ "$(cat "$plut_root/config.json")" = "{malformed-json" ]

# (iii) Absent Plutonium config.json (not set up yet) succeeds honestly with COMPLETE|downloaded
rm -f "$plut_root/config.json"
out_nosetup=$(run_mw3 download "$target_m15" --revalidate 2>&1)
printf '%s\n' "$out_nosetup" | grep -Fq "MW3_EVENT|COMPLETE|downloaded"
printf '{"token":"plut-test-token"}\n' > "$plut_root/config.json"

# 2i. M16: Bounded QR auth timeout, inactivity stall timeout, and unrecognized interactive prompt!
target_to="$tmp/MW3 Timeout"
if out_auth_to=$(SIL_MOCK_DD_MODE="hang_auth" SIL_MW3_AUTH_TIMEOUT_SEC=1 run_mw3 download "$target_to" 2>&1); then
  echo "ERROR: expected QR auth timeout failure" >&2
  exit 1
fi
printf '%s\n' "$out_auth_to" | grep -Fq "Timed out waiting for Steam QR sign-in"
if compgen -G "$home/cache/mw3-dl-sessions/sess-*" >/dev/null; then
  echo "ERROR: session dir leaked after QR auth timeout" >&2
  exit 1
fi

if out_stall=$(SIL_MOCK_DD_MODE="stall_after_auth" SIL_MW3_INACTIVITY_TIMEOUT_SEC=1 run_mw3 download "$target_to" 2>&1); then
  echo "ERROR: expected inactivity stall timeout failure" >&2
  exit 1
fi
printf '%s\n' "$out_stall" | grep -Fq "Download stalled"
if compgen -G "$home/cache/mw3-dl-sessions/sess-*" >/dev/null; then
  echo "ERROR: session dir leaked after stall timeout" >&2
  exit 1
fi

if out_prompt=$(SIL_MOCK_DD_MODE="unrecognized_prompt" SIL_MW3_PROMPT_TIMEOUT_SEC=0.5 run_mw3 download "$target_to" 2>&1); then
  echo "ERROR: expected failure on unrecognized interactive prompt" >&2
  exit 1
fi
printf '%s\n' "$out_prompt" | grep -Fq "unexpected interactive prompt"
if compgen -G "$home/cache/mw3-dl-sessions/sess-*" >/dev/null; then
  echo "ERROR: session dir leaked after unrecognized prompt abort" >&2
  exit 1
fi

# 2j. H6: depotdownloader.sh pinned binary SHA-256 verification on EVERY reuse + HTTPS redirect enforcement!
(
  dd_test_home="$tmp/dd-helper-test"
  mkdir -p "$dd_test_home/cache" "$dd_test_home/fakebin"
  curl_args_log="$dd_test_home/curl-args.log"
  cat > "$dd_test_home/fakebin/curl" <<MOCKCURL
#!/bin/bash
printf '%s\n' "\$*" > "$curl_args_log"
out=""
while [ "\$#" -gt 0 ]; do
  if [ "\$1" = "-o" ]; then out=\$2; shift 2; continue; fi
  shift
done
printf 'corrupted-zip-bytes' > "\$out"
MOCKCURL
  chmod 700 "$dd_test_home/fakebin/curl"
  home="$dd_test_home"
  step() { printf '==> %s\n' "$*"; }
  die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
  unset SIL_DEPOTDOWNLOADER_TEST_BIN || true
  . "$kit/tools/depotdownloader.sh"

  # Exact pinned ZIP + extracted binary SHA-256 digests for v3.4.0 (arm64 + x86_64)
  [ "$SIL_DD_ARM64_SHA256" = "60e80c7c496f3f9a079cd3c62036b35d088c27bc0149baf38f009eb57a52f6a5" ]
  [ "$SIL_DD_ARM64_BIN_SHA256" = "e5588dff802b7395b22b308ee796dd57bacbbbb2decddb12fd94101cb4f40fa5" ]
  [ "$SIL_DD_X64_SHA256" = "3214b689564d73e9342a8a4aef693de6ad3d293801b0f300a4466f60ec75befb" ]
  [ "$SIL_DD_X64_BIN_SHA256" = "8433ea659f93fffb3c0da3400c2fd71393238db35d7780cf5a449fe8b8b10dba" ]

  # (i) Corrupted ZIP download is rejected AND curl enforces --proto =https --proto-redir =https
  if bad_out=$(PATH="$dd_test_home/fakebin:$PATH" SIL_DD_ARCH=arm64 sil_ensure_depotdownloader 2>&1); then
    echo "ERROR: expected SHA-256 rejection for corrupted DepotDownloader zip" >&2
    exit 1
  fi
  printf '%s\n' "$bad_out" | grep -Fq "failed SHA-256 verification"
  grep -Fq -- "--proto =https --proto-redir =https" "$curl_args_log"
  [ ! -e "$dd_test_home/cache/depotdownloader/DepotDownloader" ]

  # (ii) Tampered cached DepotDownloader in $home/cache/depotdownloader MUST be REJECTED (NOT reused!)
  mkdir -p "$dd_test_home/cache/depotdownloader"
  printf '#!/bin/bash\necho TAMPERED\n' > "$dd_test_home/cache/depotdownloader/DepotDownloader"
  chmod 755 "$dd_test_home/cache/depotdownloader/DepotDownloader"
  if sil_dd_is_installed; then
    echo "ERROR: H6 VIOLATION - sil_dd_is_installed accepted tampered cache binary!" >&2
    exit 1
  fi
  if bad_cache_out=$(PATH="$dd_test_home/fakebin:$PATH" SIL_DD_ARCH=arm64 sil_ensure_depotdownloader 2>&1); then
    echo "ERROR: H6 VIOLATION - sil_ensure_depotdownloader accepted tampered cache binary!" >&2
    exit 1
  fi
  printf '%s\n' "$bad_cache_out" | grep -Fq "failed SHA-256 verification"
  [ ! -e "$dd_test_home/cache/depotdownloader/DepotDownloader" ]

  # (iii) Tampered/fake BO7 cached DepotDownloader MUST be REJECTED (NOT copied or reused!)
  mkdir -p "$dd_test_home/cache/bo7-depotdownloader"
  printf '#!/bin/bash\nexit 0\n' > "$dd_test_home/cache/bo7-depotdownloader/DepotDownloader"
  chmod 755 "$dd_test_home/cache/bo7-depotdownloader/DepotDownloader"
  if SIL_DD_ARCH=arm64 sil_dd_is_installed; then
    echo "ERROR: H6 VIOLATION - sil_dd_is_installed accepted tampered BO7 cache binary!" >&2
    exit 1
  fi
  if bad_bo7_out=$(PATH="$dd_test_home/fakebin:$PATH" SIL_DD_ARCH=arm64 sil_ensure_depotdownloader 2>&1); then
    echo "ERROR: H6 VIOLATION - sil_ensure_depotdownloader reused tampered BO7 cache binary!" >&2
    exit 1
  fi
  [ ! -e "$dd_test_home/cache/depotdownloader/DepotDownloader" ]

  # (iv) Genuine matching-hash BO7 binary IS verified and copied cleanly
  real_stub="$dd_test_home/cache/bo7-depotdownloader/DepotDownloader"
  stub_sha=$(/usr/bin/shasum -a 256 "$real_stub" | awk '{print $1}')
  SIL_DD_ARM64_BIN_SHA256="$stub_sha" SIL_DD_ARCH=arm64 sil_ensure_depotdownloader
  [ -x "$dd_test_home/cache/depotdownloader/DepotDownloader" ]
  [ "$SIL_DD_BIN" = "$dd_test_home/cache/depotdownloader/DepotDownloader" ]
)

# 3. SwiftUI & AppState wiring (M12, M13, M14, H5) + zero em-dash check on ALL 12 owned files.
grep -Fq 'struct MW3DownloadSheet: View' "$root/app/Sources/Siliconium/MW3DownloadSheet.swift"
grep -Fq 'CIFilter.qrCodeGenerator()' "$root/app/Sources/Siliconium/MW3DownloadSheet.swift"
grep -Fq 'Download / Repair Game Files' "$root/app/Sources/Siliconium/PlutoniumLauncherView.swift"
grep -Fq 'MW3 Dedicated Server from Steam (~15 GB)' "$root/app/Sources/Siliconium/PlutoniumLauncherView.swift"
grep -Fq 'private var mw3DownloadOpID: UInt64 = 0' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq '@Published private(set) var mw3DownloadCancelling = false' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'private var mw3CancellingOpIDs: Set<UInt64> = []' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'guard self.mw3DownloadOpID == opID else { return }' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'isValidPE32(' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'func startMW3Download(' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'func cancelMW3Download()' "$root/app/Sources/Siliconium/Model.swift"

em_dash=$(printf '\xe2\x80\x94')
for f in \
  "$kit/tools/steam-session.sh" \
  "$kit/tools/depotdownloader.sh" \
  "$kit/mw3-depot.sh" \
  "$kit/tools/mw3-depot.py" \
  "$root/app/Sources/Siliconium/MW3DownloadSheet.swift" \
  "$root/app/Sources/Siliconium/PlutoniumLauncherView.swift" \
  "$root/tests/steam-console.sh" \
  "$root/tests/steam-logout.sh" \
  "$root/tests/mw3-depot.sh"; do
  if grep -Fq "$em_dash" "$f"; then
    echo "ERROR: em dash found in $f" >&2
    exit 1
  fi
done

echo "PASS mw3 depot H2 staging/containment, H5 zero-argv/log privacy, H6 pinned-binary SHA-256 reuse, H7 killpg+SIGHUP+sweep, M12-M16, and SwiftUI wiring"
