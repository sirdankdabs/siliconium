#!/bin/bash
# Verify Plutonium MW3 Dedicated Server Depot Downloader (depotdownloader.sh,
# mw3-depot.py, mw3-depot.sh, MW3DownloadSheet.swift, Model.swift,
# PlutoniumLauncherView.swift) in complete isolation without touching any real
# user files, Steam installs, or network.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
kit=${KIT:-"$root/kit"}

bash -n "$kit/tools/depotdownloader.sh"
bash -n "$kit/mw3-depot.sh"
/usr/bin/python3 -m py_compile "$kit/tools/mw3-depot.py"

tmp=$(mktemp -d)
cleanup() {
  rm -rf "$tmp"
}
trap cleanup EXIT

# ---------------------------------------------------------------------------
# 1. Unit tests: Wine DPAPI round-trip decrypt + protobuf account.config +
#    privacy sanitizer + IW5 verification.
# ---------------------------------------------------------------------------
/usr/bin/python3 - "$kit/tools/mw3-depot.py" "$tmp" <<'PY'
import base64, importlib.util, json, os, sys, time, zlib

mod_path, tmp_dir = sys.argv[1], sys.argv[2]
spec = importlib.util.spec_from_file_location("mw3_depot", mod_path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

def make_jwt(exp_offset=3600, aud=None):
    hdr = base64.urlsafe_b64encode(json.dumps({"typ": "JWT", "alg": "EdDSA"}).encode()).rstrip(b"=").decode()
    pay = base64.urlsafe_b64encode(json.dumps({
        "sub": "76561198000000001",
        "aud": ["client", "web"] if aud is None else aud,
        "exp": int(time.time()) + exp_offset,
    }).encode()).rstrip(b"=").decode()
    sig = base64.urlsafe_b64encode(b"synthetic-signature-bytes-0123456789").rstrip(b"=").decode()
    return f"{hdr}.{pay}.{sig}"

valid_jwt = make_jwt(7200)
expired_jwt = make_jwt(-120)
acct = "SecretSteamUser42"

# Round-trip Wine DPAPI encryption + decryption via macOS libSystem CCCrypt
blob = mod.encrypt_wine_dpapi(valid_jwt.encode("utf-8") + b"\x00", win_user="crossover", entropy=acct.encode("utf-8"))
plain = mod.decrypt_wine_dpapi(blob, ["crossover"], [acct.encode("utf-8")])
assert plain is not None and plain.rstrip(b"\x00").decode("utf-8") == valid_jwt, "DPAPI round-trip failed"

# Wrong entropy must fail fingerprint verification cleanly
assert mod.decrypt_wine_dpapi(blob, ["crossover"], [b"wrong_user"]) is None, "Wrong entropy must fail"

# Extract token from synthetic prefix-steam layout
pfx = os.path.join(tmp_dir, "unit-prefix")
steam_cfg = os.path.join(pfx, "drive_c", "Program Files (x86)", "Steam", "config")
local_dir = os.path.join(pfx, "drive_c", "users", "crossover", "AppData", "Local", "Steam")
os.makedirs(steam_cfg, exist_ok=True)
os.makedirs(local_dir, exist_ok=True)
crc = zlib.crc32(acct.encode("utf-8")) & 0xFFFFFFFF
with open(os.path.join(steam_cfg, "loginusers.vdf"), "w", encoding="utf-8") as f:
    f.write(f'"users" {{ "76561198000000001" {{ "AccountName" "{acct}" "MostRecent" "1" "Timestamp" "1700000000" }} }}\n')
with open(os.path.join(local_dir, "local.vdf"), "w", encoding="utf-8") as f:
    f.write(f'"MachineUserConfigStore" {{ "Software" {{ "Valve" {{ "Steam" {{ "ConnectCache" {{ "{crc:x}1" "{blob.hex()}" }} }} }} }} }}\n')

got_user, got_jwt = mod.extract_steam_token(pfx)
assert got_user == acct and got_jwt == valid_jwt, f"Token extraction failed: {got_user}"

# Expired JWT must be rejected
exp_blob = mod.encrypt_wine_dpapi(expired_jwt.encode("utf-8"), win_user="crossover", entropy=acct.encode("utf-8"))
with open(os.path.join(local_dir, "local.vdf"), "w", encoding="utf-8") as f:
    f.write(f'"MachineUserConfigStore" {{ "Software" {{ "Valve" {{ "Steam" {{ "ConnectCache" {{ "{crc:x}1" "{exp_blob.hex()}" }} }} }} }} }}\n')
assert mod.extract_steam_token(pfx) == (None, None), "Expired token must be rejected"

# Protobuf AccountSettingsStore raw-Deflate round-trip
raw_cfg = mod.encode_account_config(acct, valid_jwt)
decoded = mod.decode_account_config_tokens(raw_cfg)
assert decoded == {acct: valid_jwt}, f"account.config round-trip failed: {decoded}"

# Privacy sanitizer strips username, JWT, long hex, install dir, session dir, and home dir
dirty = f"Logging '{acct}' into Steam3 with {valid_jwt} hex {'ab'*40} at {tmp_dir}/mw3/main/iw_00.iwd"
clean = mod.sanitize_line(dirty, [acct, valid_jwt], os.path.join(tmp_dir, "mw3"), os.path.join(tmp_dir, "sess"))
assert acct not in clean and valid_jwt not in clean and "ab" * 32 not in clean, f"Sanitizer leaked secret: {clean}"

print("UNIT OK")
PY

# ---------------------------------------------------------------------------
# 2. Integration tests with isolated SIL_HOME (with spaces), mock Steam & mock
#    DepotDownloader (no real network, no real Wine).
# ---------------------------------------------------------------------------
home="$tmp/Siliconium With Spaces"
prefix="$home/prefix-steam"
steamdir="$prefix/drive_c/Program Files (x86)/Steam"
plut_root="$home/prefix/drive_c/users/crossover/AppData/Local/Plutonium"
fakebin="$tmp/fakebin"
wine_bin="$home/engine/lib/wine/x86_64-unix/wine"
wineserver_bin="$home/engine/bin/wineserver"
mock_dd="$tmp/mock-depotdownloader"

mkdir -p "$fakebin" "$(dirname -- "$wine_bin")" "$(dirname -- "$wineserver_bin")" \
         "$steamdir/config" "$steamdir/logs" \
         "$prefix/drive_c/users/crossover/AppData/Local/Steam" \
         "$plut_root" "$home/cache"
touch "$steamdir/Steam.exe"
printf '{"token":"plut-test-token"}\n' > "$plut_root/config.json"

SECRET_USER="PrivateGamer99"
SECRET_JWT=$(/usr/bin/python3 -c '
import base64, json, time
h = base64.urlsafe_b64encode(json.dumps({"typ":"JWT","alg":"EdDSA"}).encode()).rstrip(b"=").decode()
p = base64.urlsafe_b64encode(json.dumps({"sub":"76561198000000099","aud":["client","web"],"exp":int(time.time())+7200}).encode()).rstrip(b"=").decode()
s = base64.urlsafe_b64encode(b"sig-secret-value-9876543210").rstrip(b"=").decode()
print(f"{h}.{p}.{s}")
')
SECRET_HEX=$(/usr/bin/python3 - "$kit/tools/mw3-depot.py" "$SECRET_USER" "$SECRET_JWT" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("mw3_depot", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
print(mod.encrypt_wine_dpapi(sys.argv[3].encode() + b"\x00", win_user="crossover", entropy=sys.argv[2].encode()).hex())
PY
)
SECRET_CRC=$(/usr/bin/python3 -c 'import sys, zlib; print(f"{zlib.crc32(sys.argv[1].encode()) & 0xffffffff:x}1")' "$SECRET_USER")

cat > "$fakebin/ps" <<'EOF'
#!/bin/bash
if [ -e "$SIL_HOME/steam-running" ]; then
  echo "  4321 00:05 Steam.exe"
fi
EOF

cat > "$fakebin/lsof" <<'EOF'
#!/bin/bash
printf 'n%s\n' "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam"
EOF

cat > "$wineserver_bin" <<'EOF'
#!/bin/bash
exit 0
EOF

cat > "$wine_bin" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >> "\$SIL_HOME/wine-calls.log"
if [ "\${1:-}" = "Steam.exe" ] && [ "\${2:-}" = "-shutdown" ]; then
  rm -f "\$SIL_HOME/steam-running"
  exit 0
fi
if [ "\${1:-}" = "Steam.exe" ]; then
  touch "\$SIL_HOME/steam-running"
  if [ -e "\$SIL_HOME/auto-signin" ]; then
    (
      /bin/sleep 0.08
      printf '"users" { "76561198000000099" { "AccountName" "$SECRET_USER" "MostRecent" "1" "Timestamp" "1700000000" } }\n' \
        > "\$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam/config/loginusers.vdf"
      printf '"MachineUserConfigStore" { "Software" { "Valve" { "Steam" { "ConnectCache" { "$SECRET_CRC" "$SECRET_HEX" } } } } }\n' \
        > "\$SIL_HOME/prefix-steam/drive_c/users/crossover/AppData/Local/Steam/local.vdf"
      printf '[2026-12-20 12:00:00] [Logged On, 5, 16]\n' \
        > "\$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam/logs/connection_log.txt"
    ) &
  fi
fi
exit 0
EOF

# Mock DepotDownloader executable validating IsolatedStorage seeding, app/depot/manifest args,
# fallback modes (42750->42690, QR fallback), and SIGTERM pause for cancel/resume testing.
cat > "$mock_dd" <<'PY'
#!/usr/bin/env python3
import os, stat, struct, sys, time, zlib

args = sys.argv[1:]
home = os.environ.get("HOME", "")
assem = os.path.join(home, "Library", "Application Support", "IsolatedStorage", "r1", "r2", "Url.mock", "AssemFiles")

if args == ["-V"]:
    os.makedirs(assem, exist_ok=True)
    print("DepotDownloader v3.4.0 (mock)")
    sys.exit(0)

def get_arg(flag):
    if flag in args:
        idx = args.index(flag)
        if idx + 1 < len(args):
            return args[idx + 1]
    return ""

app_id = get_arg("-app")
depot_id = get_arg("-depot")
manifest_id = get_arg("-manifest")
out_dir = get_arg("-dir")
username = get_arg("-username")
use_qr = "-qr" in args

# Record invocation
log_path = os.environ.get("SIL_MOCK_DD_LOG", "")
if log_path:
    with open(log_path, "a", encoding="utf-8") as f:
        f.write(f"app={app_id} depot={depot_id} manifest={manifest_id} qr={int(use_qr)} user_set={int(bool(username))} home={home}\n")

# Verify ephemeral HOME permissions are 0700
if home and os.path.isdir(home):
    mode = stat.S_IMODE(os.stat(home).st_mode)
    if mode != 0o700:
        print(f"ERROR: session HOME mode was {oct(mode)}, expected 0o700")
        sys.exit(9)

mode_flag = os.environ.get("SIL_MOCK_DD_MODE", "normal")

if mode_flag == "reject_42750" and app_id == "42750":
    print(f"App {app_id} is not available from this account.")
    sys.exit(1)

if mode_flag == "reject_token_then_qr" and not use_qr and depot_id == "42682":
    print("Access token was rejected by Steam.")
    sys.exit(1)

if use_qr:
    print("Use the Steam Mobile App to sign in with this QR code:")
    print("https://s.team/q/1/9999999999")
    # Save a remembered token into IsolatedStorage so Depot 2 reuses username!
    os.makedirs(assem, exist_ok=True)
    u = b"QrUser77"
    t = b"eyJhbGciOiJFZERTQSJ9.eyJleHAiOjk5OTk5OTk5OTl9.sig"
    entry = b"\x0a" + bytes([len(u)]) + u + b"\x12" + bytes([len(t)]) + t
    payload = b"\x22" + bytes([len(entry)]) + entry
    comp = zlib.compressobj(level=6, method=zlib.DEFLATED, wbits=-15)
    blob = comp.compress(payload) + comp.flush()
    fd = os.open(os.path.join(assem, "account.config"), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.write(fd, blob)
    os.close(fd)
    print("Got session token!")
else:
    # Verify 0600 account.config exists and was seeded
    cfg = os.path.join(assem, "account.config")
    if not os.path.isfile(cfg):
        print("ERROR: missing seeded account.config")
        sys.exit(8)
    cmode = stat.S_IMODE(os.stat(cfg).st_mode)
    if cmode != 0o600:
        print(f"ERROR: account.config mode was {oct(cmode)}, expected 0o600")
        sys.exit(8)
    print(f"Logging '{username}' into Steam3...")
    print("Got session token!")

if mode_flag == "hang_depot2" and depot_id == "42683":
    # Create an orphan 0-block sparse file before hanging for SIGTERM
    sparse_p = os.path.join(out_dir, "main", "orphan_sparse.iwd")
    os.makedirs(os.path.dirname(sparse_p), exist_ok=True)
    with open(sparse_p, "wb") as f:
        f.truncate(1024 * 1024)
    marker = os.environ.get("SIL_MOCK_DD_READY_FILE", "")
    if marker:
        open(marker, "w").write("ready\n")
    print(f"Downloading depot {depot_id} - {manifest_id}", flush=True)
    time.sleep(30)
    sys.exit(0)

print(f"Downloading depot {depot_id} - {manifest_id}", flush=True)
dd_meta = os.path.join(out_dir, ".DepotDownloader")
os.makedirs(dd_meta, exist_ok=True)
# Write minimal manifest marker
open(os.path.join(dd_meta, f"{depot_id}_{manifest_id}.manifest"), "wb").write(b"MANIFEST" + b"\x00" * 32)

if depot_id == "42682":
    assert manifest_id == "2661317971072643596", f"unexpected 42682 manifest {manifest_id}"
    os.makedirs(os.path.join(out_dir, "main"), exist_ok=True)
    os.makedirs(os.path.join(out_dir, "miles"), exist_ok=True)
    open(os.path.join(out_dir, "mss32.dll"), "wb").write(b"MZ" + b"X" * 4096)
    open(os.path.join(out_dir, "binkw32.dll"), "wb").write(b"MZ" + b"Y" * 4096)
    open(os.path.join(out_dir, "main", "iw_00.iwd"), "wb").write(b"PK\x03\x04" + b"A" * 4096)
    open(os.path.join(out_dir, "miles", "mssmp3.asi"), "wb").write(b"MZ" + b"M" * 512)
    print(f"50.00% {os.path.join(out_dir, 'main', 'iw_00.iwd')}", flush=True)
    print(f"100.00% {os.path.join(out_dir, 'mss32.dll')}", flush=True)
elif depot_id == "42683":
    assert manifest_id == "1595601894688570808", f"unexpected 42683 manifest {manifest_id}"
    os.makedirs(os.path.join(out_dir, "main"), exist_ok=True)
    os.makedirs(os.path.join(out_dir, "zone", "english"), exist_ok=True)
    open(os.path.join(out_dir, "localization.txt"), "wb").write(b"english\n")
    open(os.path.join(out_dir, "main", "localized_english_iw00.iwd"), "wb").write(b"PK\x03\x04" + b"B" * 4096)
    open(os.path.join(out_dir, "zone", "english", "so_survival_mp_dome.ff"), "wb").write(b"IWffu100" + b"Z" * 4096)
    print(f"50.00% {os.path.join(out_dir, 'zone', 'english', 'so_survival_mp_dome.ff')}", flush=True)
    print(f"100.00% {os.path.join(out_dir, 'localization.txt')}", flush=True)
else:
    print(f"ERROR: unexpected depot {depot_id}")
    sys.exit(7)

print(f"Total downloaded: 16384 bytes (16384 bytes uncompressed) from 2 depots", flush=True)
sys.exit(0)
PY

chmod 700 "$fakebin/ps" "$fakebin/lsof" "$wineserver_bin" "$wine_bin" "$mock_dd"

run_mw3() {
  SIL_HOME="$home" PATH="$fakebin:$PATH" \
    SIL_DEPOTDOWNLOADER_BIN="$mock_dd" \
    SIL_MW3_SIGNIN_POLL_STEP=0.05 \
    SIL_MW3_SIGNIN_MAX_POLLS=80 \
    SIL_MW3_TOKEN_GRACE_POLLS=10 \
    SIL_MW3_POST_QUIT_SLEEP=0 \
    SIL_MW3_MIN_FREE_BYTES=1024 \
    /bin/bash "$kit/mw3-depot.sh" "$@"
}

# 2a. status before sign-in
st=$(run_mw3 status)
printf '%s\n' "$st" | grep -Fq "steam_installed=yes"
printf '%s\n' "$st" | grep -Fq "steam_signedin=no"
printf '%s\n' "$st" | grep -Fq "steam_has_token=no"
printf '%s\n' "$st" | grep -Fq "depot_downloader=installed"
printf '%s\n' "$st" | grep -Fq "completed_depots=0"

# 2b. Reject destination inside steamapps/common
if out=$(run_mw3 download "$steamdir/steamapps/common/Call of Duty Modern Warfare 3" 2>&1); then
  echo "ERROR: expected rejection for steamapps/common destination" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "steamapps/common"

# 2c. Low free disk space preflight fails with user-friendly ERROR
target_low="$tmp/mw3-low-space"
if out=$(SIL_HOME="$home" PATH="$fakebin:$PATH" SIL_DEPOTDOWNLOADER_BIN="$mock_dd" \
    SIL_MW3_MIN_FREE_BYTES=99999999999999999 /bin/bash "$kit/mw3-depot.sh" download "$target_low" --qr 2>&1); then
  echo "ERROR: expected disk space error" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "Not enough free disk space"

# 2d. Full end-to-end download: wait for Steam sign-in -> close Steam -> DPAPI bridge ->
#     2 depots into ONE unified folder -> verify -> clean .DepotDownloader -> persist IW5_DIR + Plutonium -> zero leaks!
target_ok="$tmp/MW3 Unified With Spaces"
dd_log="$tmp/dd-normal.log"
rm -f "$dd_log" "$home/wine-calls.log"
touch "$home/auto-signin"
out=$(SIL_MOCK_DD_LOG="$dd_log" run_mw3 download "$target_ok" 2>&1)

printf '%s\n' "$out" | grep -Fq "MW3_EVENT|STAGE|waiting_signin|"
printf '%s\n' "$out" | grep -Fq "MW3_EVENT|STAGE|closing_steam|"
printf '%s\n' "$out" | grep -Fq "MW3_EVENT|PROGRESS|1|2|42682|Base Game Content|"
printf '%s\n' "$out" | grep -Fq "MW3_EVENT|PROGRESS|2|2|42683|English Language Files|"
printf '%s\n' "$out" | grep -Fq "MW3_EVENT|STAGE|verifying|"
printf '%s\n' "$out" | grep -Fq "MW3_EVENT|COMPLETE"

# Verify Steam was shut down cleanly before DepotDownloader ran
grep -Fq "Steam.exe -shutdown" "$home/wine-calls.log"
[ ! -e "$home/steam-running" ]

# Verify both depots ran with exact App/Depot/Manifest IDs and bridged username (not QR)
grep -Fq "app=42750 depot=42682 manifest=2661317971072643596 qr=0 user_set=1" "$dd_log"
grep -Fq "app=42750 depot=42683 manifest=1595601894688570808 qr=0 user_set=1" "$dd_log"

# Verify unified folder contains files from BOTH depots and .DepotDownloader was cleaned after verify
[ -f "$target_ok/mss32.dll" ]
[ -f "$target_ok/binkw32.dll" ]
[ -f "$target_ok/localization.txt" ]
[ -f "$target_ok/main/iw_00.iwd" ]
[ -f "$target_ok/main/localized_english_iw00.iwd" ]
[ -f "$target_ok/zone/english/so_survival_mp_dome.ff" ]
[ ! -e "$target_ok/.DepotDownloader" ]
[ ! -e "$target_ok/.siliconium-iw5-depots.json" ]

# Verify IW5_DIR persisted in settings.conf and linked in Plutonium config.json
grep -Fq "IW5_DIR=$target_ok" "$home/settings.conf"
grep -Fq '"iw5Path":' "$plut_root/config.json"

# Verify ephemeral 0700 session temp dir was wiped unconditionally
if compgen -G "$home/cache/mw3-session-*" >/dev/null; then
  echo "ERROR: ephemeral mw3-session temp dir was not wiped on normal exit" >&2
  exit 1
fi

# Verify ZERO leak of JWT, ConnectCache hex, or Steam username in stdout/stderr
if printf '%s\n' "$out" | grep -Fq "$SECRET_JWT"; then
  echo "ERROR: JWT leaked in output!" >&2
  exit 1
fi
if printf '%s\n' "$out" | grep -Fq "$SECRET_USER"; then
  echo "ERROR: Steam username leaked in output!" >&2
  exit 1
fi
if printf '%s\n' "$out" | grep -Fq "${SECRET_HEX:0:32}"; then
  echo "ERROR: ConnectCache hex blob leaked in output!" >&2
  exit 1
fi

# 2e. App 42750 -> 42690 fallback
target_fb="$tmp/MW3 Fallback"
dd_log_fb="$tmp/dd-fb.log"
rm -f "$dd_log_fb"
out_fb=$(SIL_MOCK_DD_MODE="reject_42750" SIL_MOCK_DD_LOG="$dd_log_fb" run_mw3 download "$target_fb" 2>&1)
printf '%s\n' "$out_fb" | grep -Fq "MW3_EVENT|COMPLETE"
grep -Fq "app=42750 depot=42682" "$dd_log_fb"
grep -Fq "app=42690 depot=42682" "$dd_log_fb"
grep -Fq "app=42690 depot=42683" "$dd_log_fb"

# 2f. Token rejected -> automatic QR fallback emitting MW3_EVENT|QR_URL|... and Depot 2 reusing remembered user
target_qr="$tmp/MW3 QR Fallback"
dd_log_qr="$tmp/dd-qr.log"
rm -f "$dd_log_qr"
out_qr=$(SIL_MOCK_DD_MODE="reject_token_then_qr" SIL_MOCK_DD_LOG="$dd_log_qr" run_mw3 download "$target_qr" 2>&1)
printf '%s\n' "$out_qr" | grep -Fq "MW3_EVENT|QR_URL|https://s.team/q/1/9999999999"
printf '%s\n' "$out_qr" | grep -Fq "MW3_EVENT|COMPLETE"
grep -Fq "depot=42682 manifest=2661317971072643596 qr=1 user_set=0" "$dd_log_qr"
grep -Fq "depot=42683 manifest=1595601894688570808 qr=0 user_set=1" "$dd_log_qr"
if compgen -G "$home/cache/mw3-session-*" >/dev/null; then
  echo "ERROR: ephemeral mw3-session temp dir leaked after QR fallback" >&2
  exit 1
fi

# 2g. SIGTERM cancel cleanup + resumable restart (skips completed Depot 1!)
target_res="$tmp/MW3 Resume"
dd_log_res="$tmp/dd-res.log"
ready_marker="$tmp/depot2-ready"
rm -f "$dd_log_res" "$ready_marker"
SIL_HOME="$home" PATH="$fakebin:$PATH" \
  SIL_DEPOTDOWNLOADER_BIN="$mock_dd" \
  SIL_MW3_POST_QUIT_SLEEP=0 \
  SIL_MW3_MIN_FREE_BYTES=1024 \
  SIL_MOCK_DD_MODE="hang_depot2" \
  SIL_MOCK_DD_LOG="$dd_log_res" \
  SIL_MOCK_DD_READY_FILE="$ready_marker" \
  /bin/bash "$kit/mw3-depot.sh" download "$target_res" > "$tmp/cancel.out" 2>&1 &
dl_pid=$!

for _ in $(seq 1 100); do
  [ -f "$ready_marker" ] && break
  /bin/sleep 0.05
done
[ -f "$ready_marker" ]
kill -TERM "$dl_pid"
rc=0
wait "$dl_pid" || rc=$?
[ "$rc" -eq 143 ]

# Ephemeral session dir MUST be wiped and orphan sparse file removed, while Depot 1 state is kept
if compgen -G "$home/cache/mw3-session-*" >/dev/null; then
  echo "ERROR: ephemeral mw3-session temp dir was not wiped on SIGTERM" >&2
  exit 1
fi
[ ! -e "$target_res/main/orphan_sparse.iwd" ]
[ -f "$target_res/.DepotDownloader/42682_2661317971072643596.manifest" ]
[ -f "$target_res/.siliconium-iw5-depots.json" ]

# Resume run skips Depot 1 and only downloads Depot 2
rm -f "$dd_log_res"
out_res=$(SIL_MOCK_DD_LOG="$dd_log_res" run_mw3 download "$target_res" 2>&1)
printf '%s\n' "$out_res" | grep -Fq "MW3_EVENT|COMPLETE"
if grep -Fq "depot=42682" "$dd_log_res"; then
  echo "ERROR: resumed download should have skipped already-completed depot 42682" >&2
  exit 1
fi
grep -Fq "depot=42683 manifest=1595601894688570808" "$dd_log_res"
[ ! -e "$target_res/.DepotDownloader" ]

# 2h. Remember-me unchecked fallback: Steam logs on without local.vdf token -> grace expires -> closes Steam -> QR download completes.
rm -f "$steamdir/config/loginusers.vdf" \
      "$prefix/drive_c/users/crossover/AppData/Local/Steam/local.vdf" \
      "$steamdir/logs/connection_log.txt" \
      "$home/auto-signin" "$home/steam-running"
touch "$home/steam-running"
printf '[2026-12-20 12:00:00] [Logged On, 5, 16]\n' > "$steamdir/logs/connection_log.txt"
target_norem="$tmp/MW3 NoRemember"
dd_log_norem="$tmp/dd-norem.log"
rm -f "$dd_log_norem"
out_norem=$(SIL_MOCK_DD_LOG="$dd_log_norem" SIL_MW3_TOKEN_GRACE_POLLS=2 run_mw3 download "$target_norem" 2>&1)
printf '%s\n' "$out_norem" | grep -Fq "Remember me may be unchecked"
printf '%s\n' "$out_norem" | grep -Fq "MW3_EVENT|STAGE|closing_steam|"
printf '%s\n' "$out_norem" | grep -Fq "MW3_EVENT|QR_URL|https://s.team/q/1/9999999999"
printf '%s\n' "$out_norem" | grep -Fq "MW3_EVENT|COMPLETE"

# 2i. depotdownloader.sh SHA-256 tamper rejection + BO7 cache reuse + pinned digests.
(
  dd_test_home="$tmp/dd-helper-test"
  mkdir -p "$dd_test_home/cache" "$dd_test_home/fakebin"
  cat > "$dd_test_home/fakebin/curl" <<'MOCKCURL'
#!/bin/bash
out=""
while [ "$#" -gt 0 ]; do
  if [ "$1" = "-o" ]; then out=$2; shift 2; continue; fi
  shift
done
printf 'corrupted-zip-bytes' > "$out"
MOCKCURL
  chmod 700 "$dd_test_home/fakebin/curl"
  home="$dd_test_home"
  step() { printf '==> %s\n' "$*"; }
  die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
  . "$kit/tools/depotdownloader.sh"
  [ "$SIL_DD_ARM64_SHA256" = "60e80c7c496f3f9a079cd3c62036b35d088c27bc0149baf38f009eb57a52f6a5" ]
  [ "$SIL_DD_X64_SHA256" = "3214b689564d73e9342a8a4aef693de6ad3d293801b0f300a4466f60ec75befb" ]
  if bad_out=$(PATH="$dd_test_home/fakebin:$PATH" SIL_DD_ARCH=arm64 sil_ensure_depotdownloader 2>&1); then
    echo "ERROR: expected SHA-256 rejection for corrupted DepotDownloader zip" >&2
    exit 1
  fi
  printf '%s\n' "$bad_out" | grep -Fq "failed SHA-256 verification"
  [ ! -e "$dd_test_home/cache/depotdownloader/DepotDownloader" ]

  # Reuses cached BO7 arm64 DepotDownloader cleanly without downloading again
  mkdir -p "$dd_test_home/cache/bo7-depotdownloader"
  printf '#!/bin/bash\nexit 0\n' > "$dd_test_home/cache/bo7-depotdownloader/DepotDownloader"
  chmod 755 "$dd_test_home/cache/bo7-depotdownloader/DepotDownloader"
  SIL_DD_ARCH=arm64 sil_ensure_depotdownloader
  [ -x "$dd_test_home/cache/depotdownloader/DepotDownloader" ]
  [ "$SIL_DD_BIN" = "$dd_test_home/cache/depotdownloader/DepotDownloader" ]
)

# 3. SwiftUI & AppState wiring + zero em-dash check on all new/edited files.
grep -Fq 'struct MW3DownloadSheet: View' "$root/app/Sources/Siliconium/MW3DownloadSheet.swift"
grep -Fq 'CIFilter.qrCodeGenerator()' "$root/app/Sources/Siliconium/MW3DownloadSheet.swift"
grep -Fq 'Label("Download Game Files", systemImage: "arrow.down.circle.fill")' "$root/app/Sources/Siliconium/PlutoniumLauncherView.swift"
grep -Fq 'MW3 Dedicated Server from Steam (~15 GB)' "$root/app/Sources/Siliconium/PlutoniumLauncherView.swift"
grep -Fq 'func startMW3Download(' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'func cancelMW3Download()' "$root/app/Sources/Siliconium/Model.swift"
em_dash=$(printf '\xe2\x80\x94')
for f in \
  "$kit/tools/depotdownloader.sh" \
  "$kit/mw3-depot.sh" \
  "$kit/tools/mw3-depot.py" \
  "$root/app/Sources/Siliconium/MW3DownloadSheet.swift" \
  "$root/tests/steam-logout.sh" \
  "$root/tests/mw3-depot.sh"; do
  if grep -Fq "$em_dash" "$f"; then
    echo "ERROR: em dash found in $f" >&2
    exit 1
  fi
done

echo "PASS mw3 depot DPAPI bridge, protobuf seeding, 0700 cleanup, 2-depot unified merge, fallback, QR, resume, privacy, and SwiftUI wiring"
