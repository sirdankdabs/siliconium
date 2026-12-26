#!/bin/bash
# Regression tests for Black Ops III Clean Ops 3.0.0 pinning, version-aware
# md_self selection (preventing stale self-updated DLL downgrades), Steam-native
# launch routing, and self-update restart grace-window handling.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-"$repo/kit"}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/sil-cleanops-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# 1. Verify cleanops.files and steam-mods.sh pin Clean Ops 3.0.0 consistently
grep -Fq 'df778425daf1e5bff025ac21d7ec06f0986fa6fa655834a33141e720cc526783 10170896 d3d11.dll' \
  "$kit/payload/steam/mods/cleanops.files"
grep -Fq 'https://raw.githubusercontent.com/notnightwolf/cleanopsT7/c111b24be990/' \
  "$kit/tools/steam-mods.sh"
bash -n "$kit/tools/steam-mods.sh"
bash -n "$kit/launch.sh"

# Build minimal valid PE32+ fixtures carrying VS_FIXEDFILEINFO + UTF-16LE InternalNamecleanopsT7
/usr/bin/python3 - "$tmp" <<'PY'
import os, struct, sys

tmp = sys.argv[1]

def make_pe(path, version_tuple, payload_tag=b"base", internal_name="cleanopsT7", include_vffi=True):
    # Minimal valid PE32+ with 1 section (raw_offset=0x200, raw_size=0x400)
    dos = bytearray(0x80)
    dos[0:2] = b"MZ"
    struct.pack_into("<I", dos, 0x3C, 0x80)
    pe_sig = b"PE\x00\x00"
    coff = struct.pack("<HHIIIHH", 0x8664, 1, 0, 0, 0, 0xF0, 0x2022)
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
    iname = f"InternalName{internal_name}".encode("utf-16-le")
    body[pos:pos+len(iname)] = iname
    pos += len(iname) + 8
    body[pos:pos+len(payload_tag)] = payload_tag
    with open(path, "wb") as f:
        f.write(hdr.ljust(0x200, b"\x00") + body)

make_pe(os.path.join(tmp, "co_261.dll"), (2, 6, 1, 0), b"ver261")
make_pe(os.path.join(tmp, "co_300.dll"), (3, 0, 0, 0), b"ver300")
make_pe(os.path.join(tmp, "co_300_hotfix.dll"), (3, 0, 0, 0), b"ver300-hotfix")
make_pe(os.path.join(tmp, "co_301.dll"), (3, 0, 1, 0), b"ver301")
make_pe(os.path.join(tmp, "co_bad_id.dll"), (3, 0, 2, 0), b"badid", internal_name="otherDll")
make_pe(os.path.join(tmp, "co_novffi.dll"), (0, 0, 0, 0), b"novffi", include_vffi=False)
with open(os.path.join(tmp, "co_trunc.dll"), "wb") as f:
    f.write(open(os.path.join(tmp, "co_301.dll"), "rb").read()[:0x300])
PY

# 2. Unit test steam_mod_pe_ver, steam_mod_self_newer, steam_mod_prepare, steam_mod_args, steam_cleanops_restarting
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
