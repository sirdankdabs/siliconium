#!/bin/bash
# Offline end-to-end tests for Black Ops 6 Steam Library DepotDownloader
# (kit/bo6.sh status|download|locate|clear-auth and kit/tools/bo6-depot.py).
# Uses a mock DepotDownloader binary in an isolated sandbox SIL_HOME; never touches
# network, real Steam installs, or user profiles.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
kit=${KIT:-$root/kit}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

# 1. Verify catalog metadata (standalone Steam AppID 4384550, branch=public, exact depots & 14 languages)
cat_json=$(/usr/bin/python3 -I "$kit/tools/bo6-depot.py" --dir "$tmp/unused" --list-packs)
/usr/bin/python3 -I - "$cat_json" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["app_id"] == "4384550", d
assert d["branch"] == "public", d
packs = d["packs"]
assert packs["zombies"]["required"] == ["4384552", "4384553", "4384554"], packs["zombies"]
assert packs["zombies"]["regional_group"] == ["4384871", "4384872", "4384873"], packs["zombies"]
assert packs["multiplayer"]["dlc_appid"] == "4384870", packs["multiplayer"]
assert packs["multiplayer"]["required"] == ["4384870", "4384944"], packs["multiplayer"]
assert packs["multiplayer"]["regional_group"] == ["4384959", "4384960", "4384961"], packs["multiplayer"]
assert packs["campaign"]["dlc_appid"] == "4384860", packs["campaign"]
assert packs["campaign"]["required"] == ["4384860", "4384874", "4384875"], packs["campaign"]
assert packs["campaign"]["regional_group"] == ["4384940", "4384941", "4384942"], packs["campaign"]
langs = d["languages"]
expected_langs = {
    "italian", "spanish_eu", "spanish_latam", "french", "german", "polish",
    "portuguese_br", "russian", "arabic", "korean", "japanese",
    "chinese_simplified", "chinese_traditional", "thai",
}
assert set(langs.keys()) == expected_langs, set(langs.keys())
assert langs["italian"]["base"] == "4384557"
assert langs["italian"]["campaign"] == "4384878"
assert langs["italian"]["multiplayer"] == "4384947"
PY
pass "bo6-depot.py catalog verified (AppID 4384550, branch=public, core/MP/Campaign/regional depots, 14 languages)"

# 2. Build mock DepotDownloader binary + isolated sandbox SIL_HOME
export HOME="$tmp/home"
export SIL_HOME="$tmp/sil"
export SIL_TEST_MODE=1
mkdir -p "$HOME" "$SIL_HOME/cache" "$SIL_HOME/logs"

dd_log="$tmp/dd-invocations.log"
mock_dd="$tmp/mock-DepotDownloader"
cat > "$mock_dd" <<'PY'
#!/usr/bin/env python3
import os, sys, zlib

log_path = os.environ["MOCK_DD_LOG"]
mode = os.environ.get("MOCK_DD_MODE", "ww_ok")
argv = sys.argv[1:]
with open(log_path, "a", encoding="utf-8") as lf:
    lf.write("ARGV|" + " ".join(argv) + "\n")
    lf.write("ENV_PW_PRESENT|" + ("yes" if "SIL_BO6_PASSWORD" in os.environ else "no") + "\n")

# Parse -app, -branch, -dir, -depot <ids...>
app_id = ""
branch = ""
target_dir = ""
depots = []
has_manifest_flag = False
has_validate = False
has_qr = False
username = ""
i = 0
while i < len(argv):
    a = argv[i]
    if a == "-app" and i + 1 < len(argv):
        app_id = argv[i + 1]; i += 2
    elif a == "-branch" and i + 1 < len(argv):
        branch = argv[i + 1]; i += 2
    elif a == "-dir" and i + 1 < len(argv):
        target_dir = argv[i + 1]; i += 2
    elif a == "-manifest":
        has_manifest_flag = True; i += 2
    elif a == "-validate":
        has_validate = True; i += 1
    elif a == "-qr":
        has_qr = True; i += 1
    elif a == "-username" and i + 1 < len(argv):
        username = argv[i + 1]; i += 2
    elif a == "-depot":
        i += 1
        while i < len(argv) and not argv[i].startswith("-"):
            depots.append(argv[i])
            i += 1
    else:
        i += 1

assert app_id == "4384550", f"Expected app 4384550, got {app_id}"
assert branch == "public", f"Expected branch public, got {branch}"
assert not has_manifest_flag, "Must NOT hardcode -manifest; must fetch latest public manifests"

if has_qr:
    print("Use the Steam Mobile App to sign in with this QR code:", flush=True)
    for r in range(21):
        row = "".join("\u2588\u2588" if (r + c) % 2 == 0 else "  " for c in range(21))
        print(row, flush=True)
    print("", flush=True)
    print("Logging 'qrplayer' into Steam3...", flush=True)
    xdg = os.environ.get("XDG_DATA_HOME", "")
    if xdg:
        ac_dir = os.path.join(xdg, "DepotDownloader")
        os.makedirs(ac_dir, exist_ok=True)
        blob = b"qrplayer\x00\x01eyJhbGciOiJFUzI1NiJ9.mocktoken"
        comp = zlib.compressobj(wbits=-zlib.MAX_WBITS)
        raw = comp.compress(blob) + comp.flush()
        with open(os.path.join(ac_dir, "account.config"), "wb") as fh:
            fh.write(raw)
elif username:
    sys.stdout.write(f"Enter account password for \"{username}\": ")
    sys.stdout.flush()
    pw = sys.stdin.readline().rstrip("\r\n")
    with open(log_path, "a", encoding="utf-8") as lf:
        lf.write(f"STDIN_PW_MATCH|{'yes' if pw == 's3cr3t_pw_never_leak' else 'no'}\n")
    print(f"Logging '{username}' into Steam3...", flush=True)

print("Logged on!", flush=True)

if mode == "no_license":
    print("Error: No license for app 4384550", flush=True)
    sys.exit(1)

if mode == "fail_with_sparse":
    os.makedirs(target_dir, exist_ok=True)
    sp = os.path.join(target_dir, "incomplete_pack.xpak")
    with open(sp, "wb") as fh:
        fh.truncate(1024 * 1024)  # 1 MiB 0-block sparse file
    print("Connection timed out", flush=True)
    sys.exit(1)

# Simulate Worldwide (WW) account: owns WW regional depots (4384871, 4384959, 4384940),
# while SA/ME (4384872, 4384960, 4384941) and JP (4384873, 4384961, 4384942) are unlicensed.
unlicensed = {"4384872", "4384873", "4384960", "4384961", "4384941", "4384942"}

dd_meta = os.path.join(target_dir, ".DepotDownloader")
os.makedirs(dd_meta, exist_ok=True)

for dep in depots:
    if dep in unlicensed:
        print(f"Depot {dep} is not available from this account.", flush=True)
        continue
    man_id = f"900000000000{dep[-4:]}"
    print(f"Processing depot {dep} - manifest {man_id}", flush=True)
    print(f"Downloading depot {dep} - manifest {man_id}", flush=True)
    with open(os.path.join(dd_meta, f"{dep}_{man_id}.manifest"), "wb") as fh:
        fh.write(b"mock-manifest")
    if dep == "4384553":
        with open(os.path.join(target_dir, "cod-cod24.exe"), "wb") as fh:
            fh.write(b"MZ" + b"\x00" * 256)
    elif dep == "4384874":
        os.makedirs(os.path.join(target_dir, "sp24"), exist_ok=True)
        with open(os.path.join(target_dir, "sp24", "sp24-cod.exe"), "wb") as fh:
            fh.write(b"MZ" + b"\x00" * 256)
    print(f" 50.00% {dep}/chunk1.xpak", flush=True)
    print(f"100.00% {dep}/chunk2.xpak", flush=True)
    print(f"Depot {dep} - Downloaded 123456 bytes (123456 bytes uncompressed)", flush=True)

print("Total downloaded: 123456 bytes", flush=True)
sys.exit(0)
PY
chmod +x "$mock_dd"
export SIL_DEPOTDOWNLOADER_TEST_BIN="$mock_dd"
export MOCK_DD_LOG="$dd_log"

# Preserve an unrelated OWN_BO6_DIR in settings.conf and verify Steam download NEVER mutates it
mkdir -p "$SIL_HOME"
printf 'OWN_BO6_DIR=/tmp/my-own-campaign-dir\n' > "$SIL_HOME/settings.conf"

# 3. Selectable DLC download: "multiplayer" must auto-include core "zombies", omit "campaign", resolve WW region
steam_dir="$tmp/Steam BO6"
: > "$dd_log"
MOCK_DD_MODE=ww_ok /bin/bash "$kit/bo6.sh" download multiplayer "$steam_dir" --auth qr > "$tmp/dl_mp.out" 2>&1 || {
  cat "$tmp/dl_mp.out"
  fail "bo6.sh download multiplayer failed"
}

grep -Fq "BO6_EVENT|QR|" "$tmp/dl_mp.out" || fail "missing BO6_EVENT|QR in output:\n$(cat "$tmp/dl_mp.out")"
grep -Fq "BO6_EVENT|AUTH_OK|" "$tmp/dl_mp.out" || fail "missing BO6_EVENT|AUTH_OK"
grep -Fq "BO6_EVENT|PROGRESS|multiplayer|" "$tmp/dl_mp.out" || fail "missing BO6_EVENT|PROGRESS"
grep -Fq "BO6_EVENT|PACK_DONE|multiplayer" "$tmp/dl_mp.out" || fail "missing BO6_EVENT|PACK_DONE"

# Check requested depots in mock DD invocation
argv_line=$(grep '^ARGV|' "$dd_log" | head -n 1)
for must_have in 4384552 4384553 4384554 4384871 4384872 4384873 4384870 4384944 4384959 4384960 4384961; do
  echo "$argv_line" | grep -Fq " $must_have" || fail "missing depot $must_have in: $argv_line"
done
if echo "$argv_line" | grep -Eq ' 4384860( |$)'; then
  fail "campaign depot 4384860 must NOT be requested when only multiplayer was selected: $argv_line"
fi

# Verify BO6_STEAM_DIR saved and OWN_BO6_DIR preserved untouched
grep -Fxq "BO6_STEAM_DIR=$steam_dir" "$SIL_HOME/settings.conf" || fail "BO6_STEAM_DIR not saved in settings.conf"
grep -Fxq "OWN_BO6_DIR=/tmp/my-own-campaign-dir" "$SIL_HOME/settings.conf" || fail "OWN_BO6_DIR was clobbered by Steam download!"

# Verify .siliconium-bo6-packs.json & bo6.sh status
[ -f "$steam_dir/.siliconium-bo6-packs.json" ] || fail "missing .siliconium-bo6-packs.json"
st_mp=$(/bin/bash "$kit/bo6.sh" status)
echo "$st_mp" | grep -Fxq "state=installed" || fail "status state mismatch:\n$st_mp"
echo "$st_mp" | grep -Fxq "folder=$steam_dir" || fail "status folder mismatch:\n$st_mp"
echo "$st_mp" | grep -Fxq "everything=no" || fail "status everything should be no:\n$st_mp"
echo "$st_mp" | grep -Fxq "packs=Zombies:installed,Multiplayer:installed,Campaign:missing" || fail "status packs mismatch:\n$st_mp"
echo "$st_mp" | grep -Fxq "cached_user=qrplayer" || fail "status cached_user mismatch:\n$st_mp"
echo "$st_mp" | grep -Fxq "has_saved_token=yes" || fail "status has_saved_token mismatch:\n$st_mp"
echo "$st_mp" | grep -Fxq "depot_downloader=installed" || fail "status depot_downloader mismatch:\n$st_mp"
echo "$st_mp" | grep -Fxq "own_dir=/tmp/my-own-campaign-dir" || fail "status own_dir mismatch:\n$st_mp"
pass "multiplayer download auto-included core Zombies, resolved WW regional depots, emitted BO6_EVENTs, preserved OWN_BO6_DIR"

# 4. Add Campaign via credentials auth (password via SIL_BO6_PASSWORD env, NEVER leaked in argv/output/env)
: > "$dd_log"
SIL_BO6_PASSWORD="s3cr3t_pw_never_leak" MOCK_DD_MODE=ww_ok \
  /bin/bash "$kit/bo6.sh" download campaign "$steam_dir" --auth credentials --username testuser > "$tmp/dl_cp.out" 2>&1 || {
    cat "$tmp/dl_cp.out"
    fail "bo6.sh download campaign failed"
  }
grep -Fq "ENV_PW_PRESENT|no" "$dd_log" || fail "SIL_BO6_PASSWORD leaked into DepotDownloader child env!"
grep -Fq "STDIN_PW_MATCH|yes" "$dd_log" || fail "password was not piped to DepotDownloader PTY stdin!"
if grep -Fq "s3cr3t_pw_never_leak" "$tmp/dl_cp.out" "$dd_log"; then
  fail "password leaked into output or argv!"
fi
# Already-installed Zombies depots must NOT be re-downloaded when adding Campaign without --revalidate
argv_cp=$(grep '^ARGV|' "$dd_log" | head -n 1)
for cp_dep in 4384860 4384874 4384875 4384940 4384941 4384942; do
  echo "$argv_cp" | grep -Fq " $cp_dep" || fail "missing campaign depot $cp_dep: $argv_cp"
done
if echo "$argv_cp" | grep -Eq ' 4384552( |$)'; then
  fail "already-verified base depot 4384552 should be skipped without --revalidate: $argv_cp"
fi
st_all=$(/bin/bash "$kit/bo6.sh" status)
echo "$st_all" | grep -Fxq "everything=yes" || fail "everything should be yes after Zombies+MP+Campaign:\n$st_all"
echo "$st_all" | grep -Fxq "packs=Zombies:installed,Multiplayer:installed,Campaign:installed" || fail "packs mismatch:\n$st_all"
pass "Campaign incremental download via credentials (password isolated, verified depots skipped, everything=yes)"

# 5. Extra language pack (lang:italian) + --revalidate passes -validate
: > "$dd_log"
MOCK_DD_MODE=ww_ok /bin/bash "$kit/bo6.sh" download lang:italian "$steam_dir" --auth qr --revalidate > "$tmp/dl_it.out" 2>&1 || {
  cat "$tmp/dl_it.out"
  fail "bo6.sh download lang:italian failed"
}
argv_it=$(grep '^ARGV|' "$dd_log" | head -n 1)
echo "$argv_it" | grep -Fq " -validate" || fail "--revalidate did not pass -validate: $argv_it"
for it_dep in 4384557 4384878 4384947; do
  echo "$argv_it" | grep -Fq " $it_dep" || fail "missing Italian depot $it_dep: $argv_it"
done
st_it=$(/bin/bash "$kit/bo6.sh" status)
echo "$st_it" | grep -Fxq "langs=italian" || fail "langs=italian missing in status:\n$st_it"
pass "extra language pack (lang:italian) downloads base+campaign+MP Italian depots and --revalidate passes -validate"

# 6. License refusal & sparse orphan cleanup on failure
fail_dir="$tmp/Fail BO6"
if MOCK_DD_MODE=no_license /bin/bash "$kit/bo6.sh" download zombies "$fail_dir" --auth qr > "$tmp/nolic.out" 2>&1; then
  fail "no_license should fail"
fi
grep -Fq "AppID 4384550" "$tmp/nolic.out" || fail "missing actionable AppID 4384550 license error:\n$(cat "$tmp/nolic.out")"

sparse_dir="$tmp/Sparse BO6"
if MOCK_DD_MODE=fail_with_sparse /bin/bash "$kit/bo6.sh" download zombies "$sparse_dir" --auth qr > "$tmp/sparse.out" 2>&1; then
  fail "fail_with_sparse should fail"
fi
[ ! -e "$sparse_dir/incomplete_pack.xpak" ] || fail "orphan 0-block sparse file was not cleaned up on failure!"
pass "license denial emits actionable AppID 4384550 error and failed runs clean 0-block sparse files"

# 7. locate (auto-step-up from sp24/, saves BO6_STEAM_DIR only) & clear-auth
loc_dir="$tmp/Located BO6"
mkdir -p "$loc_dir/sp24"
printf 'MZ' > "$loc_dir/cod-cod24.exe"
printf 'MZ' > "$loc_dir/sp24/sp24-cod.exe"
/bin/bash "$kit/bo6.sh" locate "$loc_dir/sp24" > "$tmp/loc.out" 2>&1 || { cat "$tmp/loc.out"; fail "locate failed"; }
real_loc=$(cd -P "$loc_dir" && pwd -P)
grep -Fxq "BO6_STEAM_DIR=$real_loc" "$SIL_HOME/settings.conf" || fail "locate did not save stepped-up BO6_STEAM_DIR"
grep -Fxq "OWN_BO6_DIR=/tmp/my-own-campaign-dir" "$SIL_HOME/settings.conf" || fail "locate modified OWN_BO6_DIR!"

/bin/bash "$kit/bo6.sh" clear-auth > "$tmp/clear.out" 2>&1 || fail "clear-auth failed"
st_cleared=$(/bin/bash "$kit/bo6.sh" status)
echo "$st_cleared" | grep -Fxq "has_saved_token=no" || fail "clear-auth did not clear saved token:\n$st_cleared"
pass "bo6.sh locate (sp24 step-up, BO6_STEAM_DIR isolation) and clear-auth verified"

echo "ALL BO6 DEPOT DOWNLOADER CHECKS PASSED"
