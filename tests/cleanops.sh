#!/bin/bash
# Regression tests for Black Ops III Clean Ops 3.0.1 pinning, auto-updater
# (kit/tools/cleanops.py), Rosetta hot-pages scoping (cleanops vs plutonium vs
# other across macOS 15 Sequoia and macOS 26/27+), version-aware md_self
# selection, Steam-native launch routing, focus_helper cleanup, and self-update
# restart grace-window handling.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-"$repo/kit"}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/sil-cleanops-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# 1. Verify cleanops.files, steam-mods.sh, launch.sh, bo3-modtools.sh, and rosetta-hot-pages.sh
grep -Fq 'd38c5d27888b3a4e3b2a14c43879c9e4f2489b9fb70a0cda7f996f5fc28fce5f 10071568 d3d11.dll' \
  "$kit/payload/steam/mods/cleanops.files"
grep -Fq 'https://raw.githubusercontent.com/notnightwolf/cleanopsT7/5f57da63a38d517f93d027baf428c83170cb7a81/' \
  "$kit/tools/steam-mods.sh"
grep -Fq 'cleanops.py' "$kit/tools/steam-mods.sh"
grep -Fq 'sil_rosetta_hot_pages_resolve cleanops' "$kit/launch.sh"
grep -Fq 'sil_rosetta_hot_pages_resolve cleanops' "$kit/bo3-modtools.sh"
awk '/^focus_helper\(\)/,/^}/' "$kit/launch.sh" | grep -Fq 'stop_focus_helper'
bash -n "$kit/tools/steam-mods.sh"
bash -n "$kit/tools/rosetta-hot-pages.sh"
bash -n "$kit/launch.sh"
bash -n "$kit/bo3-modtools.sh"

# Build minimal valid PE32+ fixtures carrying VS_FIXEDFILEINFO + UTF-16LE InternalName cleanopsT7
/usr/bin/python3 -I - "$tmp" "$kit" <<'PY'
import hashlib
import importlib.util
import os
from pathlib import Path
import struct
import sys
from unittest.mock import patch

tmp = Path(sys.argv[1])
kit = Path(sys.argv[2])

def make_pe(path, version_tuple, payload_tag=b"base", internal_name="cleanopsT7",
            include_vffi=True, nul_sep=True, is_dll=True):
    # Minimal valid PE32+ with 1 section (raw_offset=0x200, raw_size=0x400)
    dos = bytearray(0x80)
    dos[0:2] = b"MZ"
    struct.pack_into("<I", dos, 0x3C, 0x80)
    pe_sig = b"PE\x00\x00"
    chars = 0x2022 if is_dll else 0x0022
    coff = struct.pack("<HHIIIHH", 0x8664, 1, 0, 0, 0, 0xF0, chars)
    opt = bytearray(0xF0)
    struct.pack_into("<H", opt, 0, 0x20B)
    sec = bytearray(40)
    sec[0:8] = b".rsrc\x00\x00\x00"
    struct.pack_into("<IIII", sec, 8, 0x400, 0x1000, 0x400, 0x200)
    hdr = dos + pe_sig + coff + opt + sec
    assert len(hdr) <= 0x200
    body = bytearray(0x400)
    pos = 0
    if include_vffi:
        maj, minor, build, rev = version_tuple
        vffi = struct.pack(
            "<IIIIIIIIIIIII",
            0xFEEF04BD, 0x00010000,
            (maj << 16) | minor, (build << 16) | rev,
            (maj << 16) | minor, (build << 16) | rev,
            0x3F, 0, 0x40004, 2, 0, 0, 0,
        )
        body[pos:pos+len(vffi)] = vffi
        pos += len(vffi) + 8
    sep = b"\x00\x00" if nul_sep else b""
    iname = "InternalName".encode("utf-16-le") + sep + internal_name.encode("utf-16-le") + b"\x00\x00"
    body[pos:pos+len(iname)] = iname
    pos += len(iname) + 8
    body[pos:pos+len(payload_tag)] = payload_tag
    data = bytes(hdr.ljust(0x200, b"\x00") + body)
    Path(path).write_bytes(data)
    return data

d261 = make_pe(tmp / "co_261.dll", (2, 6, 1, 0), b"ver261", nul_sep=False)
d300 = make_pe(tmp / "co_300.dll", (3, 0, 0, 0), b"ver300")
d300_hf = make_pe(tmp / "co_300_hotfix.dll", (3, 0, 0, 0), b"ver300-hotfix")
d301 = make_pe(tmp / "co_301.dll", (3, 0, 1, 0), b"ver301")
d301_hf = make_pe(tmp / "co_301_hotfix.dll", (3, 0, 1, 0), b"ver301-hotfix")
d302 = make_pe(tmp / "co_302.dll", (3, 0, 2, 0), b"ver302")
dbad = make_pe(tmp / "co_bad_id.dll", (3, 0, 2, 0), b"badid", internal_name="otherDll")
dexe = make_pe(tmp / "co_not_dll.exe", (3, 0, 2, 0), b"notdll", is_dll=False)
dnov = make_pe(tmp / "co_novffi.dll", (0, 0, 0, 0), b"novffi", include_vffi=False)
dtrunc = d301[:0x300]
(tmp / "co_trunc.dll").write_bytes(dtrunc)

# 2. Unit test kit/tools/cleanops.py without touching the network
spec = importlib.util.spec_from_file_location("cleanops_updater", kit / "tools/cleanops.py")
co = importlib.util.module_from_spec(spec)
spec.loader.exec_module(co)

# PE validation checks
assert co.inspect_pe_dll(d301) == (3, 0, 1, 0)
assert co.inspect_pe_dll(d261) == (2, 6, 1, 0)
for bad in (b"<html>cloudflare</html>", dbad, dexe, dnov, dtrunc):
    try:
        co.inspect_pe_dll(bad)
        raise AssertionError("expected ValueError for invalid binary")
    except ValueError:
        pass

# Host allowlist checks
co.verify_https_host("https://cleanops.dev/download/d3d11.dll")
co.verify_https_host("https://raw.githubusercontent.com/notnightwolf/cleanopsT7/main/d3d11.dll")
for bad_url in ("http://cleanops.dev/download/d3d11.dll", "https://evil.example/d3d11.dll", "file:///etc/passwd"):
    try:
        co.verify_https_host(bad_url)
        raise AssertionError(f"expected ValueError for {bad_url}")
    except ValueError:
        pass

store = tmp / "co-updater-store"
# First-run fresh download of 3.0.1
with patch.object(co, "fetch_text", return_value="3.0.1\n"), \
     patch.object(co, "download_dll", return_value=(d301, "etag301a")) as dl:
    co.update(store)
    assert dl.call_count == 1
    assert dl.call_args.args[0] == co.DOWNLOAD_URL
assert co.cached(store / "files") == ("3.0.1", (3, 0, 1, 0), hashlib.sha256(d301).hexdigest(), "etag301a")
assert (store / "files/d3d11.dll").read_bytes() == d301
assert (store / "files/cleanops.files").is_file()

# Up-to-date check (matching version + ETag -> zero download)
with patch.object(co, "fetch_text", return_value="3.0.1"), \
     patch.object(co, "head_etag", return_value="etag301a"), \
     patch.object(co, "download_dll") as dl:
    co.update(store)
    assert dl.call_count == 0

# Same-version hotfix (same 3.0.1 version, changed ETag -> re-downloads cleanly)
with patch.object(co, "fetch_text", return_value="3.0.1"), \
     patch.object(co, "head_etag", return_value="etag301b"), \
     patch.object(co, "download_dll", return_value=(d301_hf, "etag301b")) as dl:
    co.update(store)
    assert dl.call_count == 1
assert (store / "files/d3d11.dll").read_bytes() == d301_hf

# Newer release 3.0.2 with stale self/d3d11.dll -> updates files/ and prunes stale self/
(store / "self").mkdir(parents=True, exist_ok=True)
(store / "self/d3d11.dll").write_bytes(d301)
with patch.object(co, "fetch_text", return_value="3.0.2"), \
     patch.object(co, "download_dll", return_value=(d302, "etag302")):
    co.update(store)
assert co.cached(store / "files")[0] == "3.0.2"
assert not (store / "self/d3d11.dll").exists()

# Reject corrupt download while preserving verified cache
with patch.object(co, "fetch_text", return_value="3.0.3"), \
     patch.object(co, "download_dll", return_value=(b"<html>error</html>", None)):
    co.update(store)
assert co.cached(store / "files")[0] == "3.0.2"
assert (store / "files/d3d11.dll").read_bytes() == d302

# Offline with verified cache + interrupted swap recovery (files.previous -> files)
(store / "files").rename(store / "files.previous")
with patch.object(co, "fetch_text", side_effect=OSError("offline")):
    co.update(store)
assert co.cached(store / "files")[0] == "3.0.2"

# Offline with legacy cache (no cleanops.files) + newer self/d3d11.dll -> adopts self/
legacy_store = tmp / "co-legacy-store"
(legacy_store / "files").mkdir(parents=True)
(legacy_store / "self").mkdir(parents=True)
(legacy_store / "files/d3d11.dll").write_bytes(d300)
(legacy_store / "self/d3d11.dll").write_bytes(d301)
with patch.object(co, "fetch_text", side_effect=OSError("offline")):
    co.update(legacy_store)
assert co.cached(legacy_store / "files")[0] == "3.0.1"
assert (legacy_store / "files/d3d11.dll").read_bytes() == d301

# Empty cache + cleanops.dev down -> falls back to pinned GitHub release with SHA-256 verification
fb_store = tmp / "co-fallback-store"
pinned_list = tmp / "pinned.files"
pinned_list.write_text(f"{hashlib.sha256(d301).hexdigest()} {len(d301)} d3d11.dll\n", encoding="utf-8")
with patch.object(co, "fetch_text", side_effect=OSError("cleanops.dev down")), \
     patch.object(co, "download_dll", return_value=(d301, None)) as dl:
    co.update(fb_store, str(pinned_list), "https://raw.githubusercontent.com/notnightwolf/cleanopsT7/5f57da63a38d/")
    assert dl.call_args.args[0] == "https://raw.githubusercontent.com/notnightwolf/cleanopsT7/5f57da63a38d/d3d11.dll"
assert co.cached(fb_store / "files")[0] == "3.0.1"

# Empty cache + completely offline -> raises SystemExit
empty_store = tmp / "co-empty-store"
with patch.object(co, "fetch_text", side_effect=OSError("offline")), \
     patch.object(co, "download_dll", side_effect=OSError("offline")):
    try:
        co.update(empty_store, str(pinned_list), "https://raw.githubusercontent.com/notnightwolf/cleanopsT7/5f57da63a38d/")
        raise AssertionError("expected SystemExit when offline with no cache")
    except SystemExit:
        pass
PY

# 3. Unit test rosetta-hot-pages.sh cleanops scope (Sequoia & macOS 26/27+, opt-outs, steam.sh preservation)
/bin/bash -s -- "$kit" "$tmp" <<'SH'
set -euo pipefail
kit=$1 tmp=$2

run_rhp() {
  env -i PATH="$PATH" HOME="$HOME" "$@" /bin/bash -c '
    . "'"$kit"'/tools/rosetta-hot-pages.sh"
    [ -n "${TEST_CONF:-}" ] && sil_rosetta_hot_pages_load_settings "$TEST_CONF"
    for sc in $TEST_SCOPES; do
      sil_rosetta_hot_pages_resolve "$sc"
    done
    printf "SIL=%s X87=%s\n" "${SIL_ROSETTA_HOT_PAGES-<unset>}" "${X87_JIT_HOT_PAGES-<unset>}"
  '
}

# Clean Ops enables hot pages with threshold 16 on both macOS 27 and Sequoia (rosetta.c fails closed if unrecognized)
[ "$(run_rhp SIL_MACOS_MAJOR=27 TEST_SCOPES="other cleanops")" = "SIL=1 X87=16" ]
[ "$(run_rhp SIL_MACOS_MAJOR=15 TEST_SCOPES="other cleanops")" = "SIL=1 X87=16" ]
# Re-resolving back to other or plutonium clears policy-injected X87_JIT_HOT_PAGES=16
[ "$(run_rhp SIL_MACOS_MAJOR=27 TEST_SCOPES="cleanops other")" = "SIL=0 X87=<unset>" ]
[ "$(run_rhp SIL_MACOS_MAJOR=15 TEST_SCOPES="cleanops plutonium")" = "SIL=0 X87=<unset>" ]
[ "$(run_rhp SIL_MACOS_MAJOR=27 TEST_SCOPES="cleanops plutonium")" = "SIL=1 X87=<unset>" ]
# Explicit user overrides always win (opt-out or custom threshold)
[ "$(run_rhp SIL_MACOS_MAJOR=27 SIL_ROSETTA_HOT_PAGES=0 TEST_SCOPES="other cleanops")" = "SIL=0 X87=<unset>" ]
[ "$(run_rhp SIL_MACOS_MAJOR=15 SIL_ROSETTA_HOT_PAGES=0 TEST_SCOPES="other cleanops")" = "SIL=0 X87=<unset>" ]
[ "$(run_rhp SIL_MACOS_MAJOR=27 X87_JIT_HOT_PAGES=0 TEST_SCOPES="other cleanops")" = "SIL=<unset> X87=0" ]
[ "$(run_rhp SIL_MACOS_MAJOR=27 X87_JIT_HOT_PAGES=64 TEST_SCOPES="other cleanops")" = "SIL=<unset> X87=64" ]
[ "$(run_rhp SIL_MACOS_MAJOR=15 SIL_ROSETTA_HOT_PAGES=1 TEST_SCOPES="other cleanops")" = "SIL=1 X87=16" ]
# Child steam.sh invoked with SIL_ROSETTA_HOT_PAGES=1 X87_JIT_HOT_PAGES=16 preserves BOTH through resolve other
[ "$(run_rhp SIL_MACOS_MAJOR=27 SIL_ROSETTA_HOT_PAGES=1 X87_JIT_HOT_PAGES=16 TEST_SCOPES="other")" = "SIL=1 X87=16" ]
[ "$(run_rhp SIL_MACOS_MAJOR=15 SIL_ROSETTA_HOT_PAGES=1 X87_JIT_HOT_PAGES=16 TEST_SCOPES="other")" = "SIL=1 X87=16" ]
SH

# 4. Unit test steam_mod_pe_ver, steam_mod_self_newer, steam_mod_prepare, steam_mod_args, steam_cleanops_restarting
/bin/bash -s -- "$kit" "$tmp" <<'SH'
set -euo pipefail
kit=$1 tmp=$2
home="$tmp/home"
WINEPREFIX="$home/prefix-steam"
dir="$WINEPREFIX/drive_c/Program Files (x86)/Steam/steamapps/common/Call of Duty Black Ops III"
mkdir -p "$home/logs" "$home/cache" "$home/mods/cleanops/files" "$home/mods/cleanops/self" "$WINEPREFIX/dosdevices" "$dir"
ln -s ../drive_c "$WINEPREFIX/dosdevices/c:"
echo "original-bo3" > "$dir/BlackOps3.exe"
log="$home/logs/steam-bo3-sp.log"

. "$kit/tools/steam-games.sh"
s_id=bo3 s_part=sp
steam_title "$s_id" "$s_part"
. "$kit/tools/steam-mods.sh"

# Version extraction
[ "$(steam_mod_pe_ver "$tmp/co_261.dll")" = "2.6.1.0" ]
[ "$(steam_mod_pe_ver "$tmp/co_300.dll")" = "3.0.0.0" ]
[ "$(steam_mod_pe_ver "$tmp/co_301.dll")" = "3.0.1.0" ]
! steam_mod_pe_ver "$tmp/co_novffi.dll"

# Version comparison: older self (2.6.1) MUST return 2 (stale) against 3.0.0
rc=0; steam_mod_self_newer "$tmp/co_261.dll" "$tmp/co_300.dll" cleanopsT7 || rc=$?
[ "$rc" = 2 ]
# Newer self (3.0.1) MUST return 0 against 3.0.0 even if older mtime
touch -t 202601010000 "$tmp/co_301.dll"
touch -t 202612250000 "$tmp/co_300.dll"
steam_mod_self_newer "$tmp/co_301.dll" "$tmp/co_300.dll" cleanopsT7
# Same-version hotfix: newer mtime wins, older mtime does not
touch -t 202612250100 "$tmp/co_300_hotfix.dll"
steam_mod_self_newer "$tmp/co_300_hotfix.dll" "$tmp/co_300.dll" cleanopsT7
touch -t 202612240000 "$tmp/co_300_hotfix.dll"
rc=0; steam_mod_self_newer "$tmp/co_300_hotfix.dll" "$tmp/co_300.dll" cleanopsT7 || rc=$?
[ "$rc" = 1 ]
# Wrong InternalName or truncated PE rejected
rc=0; steam_mod_self_newer "$tmp/co_bad_id.dll" "$tmp/co_300.dll" cleanopsT7 || rc=$?
[ "$rc" = 1 ]
rc=0; steam_mod_self_newer "$tmp/co_trunc.dll" "$tmp/co_300.dll" cleanopsT7 || rc=$?
[ "$rc" = 1 ]

# Stub steam_mod_fetch so steam_mod_prepare runs offline against synthetic fixtures
steam_mod_fetch() { return 0; }
cp "$tmp/co_300.dll" "$m_store/cleanops/files/d3d11.dll"
cp "$tmp/co_261.dll" "$m_store/cleanops/self/d3d11.dll"

# Prepare with stale 2.6.1 in self/: MUST install 3.0.0, prune stale self, and set s_own=1
STEAM_MOD_BO3=cleanops
steam_title bo3 sp
steam_mod_prepare "$dir"
[ "$m_mod" = cleanops ]
[ "$s_own" = 1 ]
cmp -s "$tmp/co_300.dll" "$dir/d3d11.dll"
[ ! -e "$m_store/cleanops/self/d3d11.dll" ]

# Verify per-path md_load DllOverrides
reg() { echo "$*" >> "$tmp/reg.log"; }
steam_mod_args "$dir"
grep -Fq 'HKCU\Software\Wine\AppDefaults\BlackOps3.exe\DllOverrides /v C:\Program Files (x86)\Steam\steamapps\common\Call of Duty Black Ops III\d3d11 /d native,builtin /f' "$tmp/reg.log"

# Verify dynamic cleanops.files manifest written by cleanops.py is honored by steam_mod_install
steam_mod_remove "$dir"
cp "$tmp/co_301.dll" "$m_store/cleanops/files/d3d11.dll"
sha301=$(shasum -a 256 "$tmp/co_301.dll" | cut -d' ' -f1)
sz301=$(stat -f %z "$tmp/co_301.dll")
printf '# 3.0.1 %s etag301\n%s %s d3d11.dll\n' "$sha301" "$sha301" "$sz301" > "$m_store/cleanops/files/cleanops.files"
steam_title bo3 sp
steam_mod_prepare "$dir"
cmp -s "$tmp/co_301.dll" "$dir/d3d11.dll"
rm -f "$m_store/cleanops/files/cleanops.files"
cp "$tmp/co_300.dll" "$m_store/cleanops/files/d3d11.dll"

# Verify STEAM_APPLAUNCH=0 opt-out keeps s_own=0
steam_mod_remove "$dir"
[ ! -e "$dir/d3d11.dll" ]
steam_title bo3 sp
STEAM_APPLAUNCH=0 steam_mod_prepare "$dir"
[ "$s_own" = 0 ]

# Verify Mod Tools (m_tools=1) leaves s_own=0 unchanged
steam_mod_remove "$dir"
steam_title bo3 sp
m_tools=1 steam_mod_prepare "$dir"
[ "$s_own" = 0 ]

# Verify newer 3.0.1 saved by steam_mod_remove is preferred on next prepare
cp "$tmp/co_301.dll" "$dir/d3d11.dll"
echo "old" > "$dir/d3d11.dll.old"
steam_mod_remove "$dir"
[ ! -e "$dir/d3d11.dll" ]
[ ! -e "$dir/d3d11.dll.old" ]
cmp -s "$tmp/co_301.dll" "$m_store/cleanops/self/d3d11.dll"
steam_title bo3 sp
m_tools= steam_mod_prepare "$dir"
cmp -s "$tmp/co_301.dll" "$dir/d3d11.dll"
[ "$s_own" = 1 ]

# Verify steam_cleanops_restarting:
#  (a) Normal exit (d3d11.dll unchanged) -> returns 1 immediately
cleanops_dll_sha=$(shasum -a 256 "$dir/d3d11.dll" | cut -d' ' -f1)
cleanops_restart_waited=0
focus_calls=0
focus_helper() { focus_calls=$((focus_calls + 1)); }
polls=0
game_pids() { polls=$((polls + 1)); return 1; }
SIL_CLEANOPS_RESTART_TICKS=5 SIL_CLEANOPS_RESTART_SLEEP=0.01
if steam_cleanops_restarting; then exit 1; fi
[ "$cleanops_restart_waited" = 0 ]
[ "$polls" = 0 ]

#  (b) Clean Ops self-update swapped d3d11.dll -> waits, catches relaunched BO3, refreshes SHA + focus_helper
cp "$tmp/co_300_hotfix.dll" "$dir/d3d11.dll"
echo "swap" > "$dir/d3d11.dll.old"
polls=0
game_pids() {
  polls=$((polls + 1))
  [ "$polls" -ge 2 ] && { echo 99999; return 0; }
  return 1
}
steam_cleanops_restarting
[ "$cleanops_restart_waited" = 1 ]
[ "$focus_calls" = 1 ]
[ "$cleanops_dll_sha" = "$(shasum -a 256 "$tmp/co_300_hotfix.dll" | cut -d' ' -f1)" ]
#  (c) Second exit in same session never loops again
if steam_cleanops_restarting; then exit 1; fi

steam_mod_remove "$dir"
[ ! -e "$dir/d3d11.dll" ]
[ ! -e "$dir/d3d11.dll.old" ]
SH

echo "cleanops: PASS"
