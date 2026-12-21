#!/bin/bash
# Pass the cached Wine tar.xz as $1 to also test staging on macOS 27+.
# This test never downloads, launches or installs a runtime.
set -euo pipefail
kit=$(cd "$(dirname "$0")/../kit" && pwd)
overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"
helper="$kit/tools/crossarch-overlay.sh"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/sil-overlay.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/overlay"
/usr/bin/tar -xJf "$overlay" -C "$scratch/overlay"
patches="$scratch/overlay/patches"
unix=lib/wine/aarch64-unix

(cd "$scratch/overlay" && /usr/bin/shasum -a 256 --quiet --strict -c patches/deltas.sha256)
for name in dnsapi mountmgr nsiproxy ntdll opengl32 winebus winecoreaudio winevulkan ws2_32; do
  [ ! -e "$scratch/overlay/$unix/$name.so" ]
  [ "$(head -c 8 "$patches/$name.so.bsdiff")" = BSDIFF40 ]
  grep -Fq "  $unix/$name.so" "$patches/base.sha256"
  grep -Fq "  $unix/$name.so" "$patches/output.sha256"
done
/usr/bin/codesign --verify --strict "$scratch/overlay/bin/wineserver" "$scratch/overlay/$unix/"*.so

# Wave A3 hygiene & invariant gates (Inv #1, #14, #15):
# - Zero Apple GPTK / AppleDouble files in overlay tarball
if /usr/bin/tar -tJf "$overlay" | grep -Eq '(^\._|/\.|\.DS_Store|D3DMetal|CrossArchitecture|libd3dshared|d3d12|dxgi|nvngx|nvapi)'; then
  echo "Forbidden GPTK or AppleDouble entry in $overlay" >&2
  exit 1
fi
# - Sanitized USTAR tar headers: uid=0, gid=0, uname="", gname="", mtime=0, pax_headers={}
/usr/bin/python3 -I - "$overlay" <<'PY'
import sys, tarfile
with tarfile.open(sys.argv[1], "r:xz") as tf:
    members = tf.getmembers()
    assert members, "empty overlay archive"
    for m in members:
        if m.uid != 0 or m.gid != 0 or m.uname or m.gname or m.mtime != 0 or m.pax_headers:
            sys.exit(
                f"Unsanitized tar header on {m.name}: uid={m.uid} gid={m.gid} "
                f"uname={m.uname!r} gname={m.gname!r} mtime={m.mtime} pax={m.pax_headers!r}"
            )
PY
# - Verify H1, M8, M9 Codex fixes in source patches (and zero em dashes)
/usr/bin/python3 -I - "$kit/patches/crossarch" <<'PY'
from pathlib import Path
import sys
pdir = Path(sys.argv[1])
h1 = (pdir / "wine-socket-sync-send-fastpath.patch").read_text(encoding="utf-8")
m8 = (pdir / "wine-winebus-sdl-coalesce.patch").read_text(encoding="utf-8")
m9 = (pdir / "wine-coreaudio-devrate-period-timer.patch").read_text(encoding="utf-8")
for name, txt in (("H1", h1), ("M8", m8), ("M9", m9)):
    assert "\u2014" not in txt, f"Em dash found in {name} patch"
# H1: partial-progress recovery must precede normal STATUS_ALERTED / server-error exit
pos_rec = h1.find("if (NT_ERROR(status) && async->sent_len)")
pos_alrt = h1.find("if (status == STATUS_ALERTED)\n     {\n         status = try_send")
assert pos_rec != -1 and pos_alrt != -1 and pos_rec < pos_alrt, "H1 recovery missing or misplaced"
assert "if (status == STATUS_DEVICE_NOT_READY && async->iov_cursor < async->count)" in h1[pos_rec:pos_alrt]
assert "file_complete_async( handle, complete_options, event, NULL, NULL, io, STATUS_SUCCESS, async->sent_len )" in h1[pos_rec:pos_alrt]
# M8: SDL_JOYBALLMOTION must flush immediately and clear relative axes back to 0
pos_ball = m8.find("case SDL_JOYBALLMOTION:")
assert pos_ball != -1, "M8 SDL_JOYBALLMOTION hunk missing"
ball_seg = m8[pos_ball:pos_ball + 600]
assert "queue_report(impl, TRUE);" in ball_seg, "M8 ball must flush immediately"
assert "hid_device_set_rel_axis(iface, 2 * ie->ball, 0);" in ball_seg, "M8 ball xrel not cleared"
assert "hid_device_set_rel_axis(iface, 2 * ie->ball + 1, 0);" in ball_seg, "M8 ball yrel not cleared"
# M9: CoreAudio timer creation failure rolls back playing/timer_started and sets failed params->result
assert "NTSTATUS status = create_unix_thread(" in m9, "M9 must check create_unix_thread status"
assert "__atomic_store_n(&stream->playing, FALSE, __ATOMIC_RELEASE);" in m9, "M9 must roll back playing"
assert "stream->timer_started = FALSE;" in m9, "M9 must roll back timer_started"
assert "HRESULT_FROM_NT(status)" in m9, "M9 must propagate failed HRESULT"
PY
# - All raw Mach-O binaries inside overlay must have minos <= 15.0
for macho in "$scratch/overlay/bin/wineserver" "$scratch/overlay/$unix/"*.so; do
  minos=$(/usr/bin/otool -arch all -l "$macho" | awk '/minos /{print $2; exit}')
  awk -v m="$minos" 'BEGIN { exit !(m + 0 <= 15.0) }' || {
    echo "Mach-O minos > 15.0 on $macho ($minos)" >&2
    exit 1
  }
done
# - Zero $HOME/ build path leaks inside unpacked overlay
home_slug=$(printf '%s' "$HOME" | tr / -)-
if grep -rlaF -e "$HOME/" -e "$home_slug" "$scratch/overlay" >/dev/null 2>&1; then
  echo "Build path leak detected in $overlay" >&2
  exit 1
fi
# - Wave A3 direct binary markers (CrossArch protect-lock, GCMouse queue+coalesce, orderout/1x, msync dedup, MW19 ntoskrnl.exe)
grep -aFq 'libcrossarchitecture.dll' "$scratch/overlay/lib/wine/aarch64-windows/ntdll.dll"
grep -aFq 'NotifyMemoryProtect' "$scratch/overlay/lib/wine/aarch64-windows/ntdll.dll"
grep -aFq 'setHandlerQueue:' "$scratch/overlay/$unix/winemac.so"
grep -aFq 'org.winehq.winemac.gcmouse' "$scratch/overlay/$unix/winemac.so"
grep -aFq 'SIL_GCMOUSE_QUEUE' "$scratch/overlay/$unix/winemac.so"
grep -aFq 'SIL_GCMOUSE_COALESCE' "$scratch/overlay/$unix/winemac.so"
grep -aFq 'clearBackingForDirectDisplay' "$scratch/overlay/$unix/winemac.so"
grep -aFq 'node memory pool exhausted' "$scratch/overlay/bin/wineserver"
[ "$(/usr/bin/shasum -a 256 "$scratch/overlay/lib/wine/aarch64-windows/ntoskrnl.exe" | awk '{print $1}')" = \
  "e591d3f18699e1bb2b5bc0e8d810eac4d3c3eade6f34fa1f238195c8a7bc49f4" ]

# Permanent ABI allowlist guard: every *-crossarch-abi.sh script MUST accept the actual
# aarch64-windows/ntdll.dll shipped inside crossarch-overlay.tar.xz (while rejecting unknown hashes).
(
  ov_ntdll_sha=$(/usr/bin/shasum -a 256 "$scratch/overlay/lib/wine/aarch64-windows/ntdll.dll" | awk '{print $1}')
  abi_eng="$scratch/abi-eng"
  mkdir -p "$abi_eng/lib/wine/aarch64-windows" "$abi_eng/lib/wine/aarch64-unix" \
           "$abi_eng/lib/external/CrossArchitecture.framework"
  cp "$scratch/overlay/lib/wine/aarch64-windows/ntdll.dll" "$abi_eng/lib/wine/aarch64-windows/ntdll.dll"
  : > "$abi_eng/lib/wine/aarch64-windows/libcrossarchitecture.dll"
  : > "$abi_eng/lib/wine/aarch64-unix/libcrossarchitecture.so"
  : > "$abi_eng/lib/external/CrossArchitecture.framework/CrossArchitecture"
  : > "$scratch/abi-mw167"
  . "$kit/tools/coldwar-crossarch-abi.sh"
  . "$kit/tools/bo6-crossarch-abi.sh"
  . "$kit/tools/iw8-crossarch-abi.sh"
  sil_digest_file() {
    case "${1##*/}" in
      ntdll.dll) /usr/bin/shasum -a 256 < "$1" | awk '{print $1}' ;;
      libcrossarchitecture.dll) echo ac9f3084ebac6506b8712608d78b3bb4afe198edd393106d74df9a09ba3d8144 ;;
      libcrossarchitecture.so)  echo 66bbc0c74a120be7dd4b15f42e73508127dfedfd0dd72deb0d104e817f9d1a33 ;;
      CrossArchitecture)        echo 124d02333d0f2dc4c282f6791e7dd0561fd3bd3101ebbdd2863866ba86efe0c9 ;;
      abi-mw167)                echo f2db05ac8b69e6a4042c896a8cabe03b3074e2df72cf610de606b76f6bdd192a ;;
    esac
  }
  [ "$(sil_coldwar_crossarch_abi "$abi_eng")" = "gptk4b4" ] || {
    echo "FAIL: coldwar-crossarch-abi.sh rejected overlay ntdll.dll ($ov_ntdll_sha)" >&2; exit 1
  }
  [ "$(sil_bo6_crossarch_abi "$abi_eng")" = "gptk4b4" ] || {
    echo "FAIL: bo6-crossarch-abi.sh rejected overlay ntdll.dll ($ov_ntdll_sha)" >&2; exit 1
  }
  [ "$(sil_iw8_crossarch_abi mw167 "$scratch/abi-mw167" "$abi_eng")" = "mw167" ] || {
    echo "FAIL: iw8-crossarch-abi.sh rejected overlay ntdll.dll ($ov_ntdll_sha)" >&2; exit 1
  }
  printf 'tampered' > "$abi_eng/lib/wine/aarch64-windows/ntdll.dll"
  [ -z "$(sil_coldwar_crossarch_abi "$abi_eng")" ] || { echo "FAIL: coldwar-crossarch-abi.sh accepted unknown ntdll.dll" >&2; exit 1; }
  [ -z "$(sil_bo6_crossarch_abi "$abi_eng")" ]     || { echo "FAIL: bo6-crossarch-abi.sh accepted unknown ntdll.dll" >&2; exit 1; }
  [ -z "$(sil_iw8_crossarch_abi mw167 "$scratch/abi-mw167" "$abi_eng")" ] || { echo "FAIL: iw8-crossarch-abi.sh accepted unknown ntdll.dll" >&2; exit 1; }
)

sha=8c201d6b3f7967790c528579186efd4633e526f759dd956a9ab04cc3514352f9
for script in bo7-kronos mw4 mw19 tools/iw8mod; do
  source="$kit/$script.sh"
  grep -Fq "_ca_wine_sha256=\"$sha\"" "$source"
  grep -Fq -- '-crossarch-engine.tmp.XXXXXX' "$source"
  grep -Fq '/bin/bash "$kit/tools/crossarch-overlay.sh"' "$source"
done
grep -Fq "SIL_CA_WINE_SHA256=\"$sha\"" "$kit/tools/crossarch-engine.sh"
grep -Fq "$sha" "$kit/tools/bo6-crossarch.sh"
echo "PASS  Wine delta payload (v3), invariants, and launcher references"
[ "$#" -gt 0 ] || exit 0

[ "$(/usr/bin/shasum -a 256 < "$1" | awk '{print $1}')" = "$sha" ]
mkdir "$scratch/base"
/usr/bin/tar -xJf "$1" -C "$scratch/base"
stock=$(find "$scratch/base" -mindepth 1 -maxdepth 1 -type d)
for game in bo7 mw4 mw19 iw8; do
  stage=$(mktemp -d "$scratch/$game-crossarch-engine.tmp.XXXXXX")
  top="$stage/${stock##*/}"
  mkdir -p "$top/bin" "$top/$unix" "$top/lib/wine/"{aarch64,i386}-windows
  cp "$stock/$unix/"*.so "$top/$unix/"
  cp "$top/$unix/winebus.so" "$top/$unix/winebus.so.stock"
  if [ "$game" = bo7 ]; then
    printf '\n' >> "$top/$unix/ntdll.so"
    if /bin/bash "$helper" "$overlay" "$top" >"$scratch/error" 2>&1; then
      echo "Unexpected success on modified input" >&2
      exit 1
    fi
    grep -Fq 'SHA-256 mismatch in base' "$scratch/error"
    [ ! -e "$top/bin/wineserver" ]
    cp "$stock/$unix/ntdll.so" "$top/$unix/ntdll.so"
  fi
  /bin/bash "$helper" "$overlay" "$top"
  (cd "$top" && /usr/bin/shasum -a 256 --quiet --strict -c "$patches/output.sha256")
  cmp "$stock/$unix/winebus.so" "$top/$unix/winebus.so.stock"
  [ -x "$top/bin/wineserver" ] && [ -x "$top/$unix/ntdll.so" ] || exit 1
  if [ "$game" = bo7 ]; then
    # Wave A3 patched Unix .so verification (SDL2 retained per Inv #14, minos <= 15.0, feature markers)
    grep -aFq 'SDL_Init' "$top/$unix/winebus.so"
    grep -aFq 'libSDL2-2.0.0.dylib' "$top/$unix/winebus.so"
    grep -aFq 'SIL_SDL_REPORT_MS' "$top/$unix/winebus.so"
    /usr/bin/otool -l "$top/$unix/winebus.so" | grep -Fq '@loader_path/../../'
    grep -aFq 'SIL_SOCK_SYNC_SEND' "$top/$unix/ntdll.so"
    grep -aFq 'SIL_COREAUDIO_DEV_PERIOD' "$top/$unix/winecoreaudio.so"
    # Verify H1/M8/M9 fixes and runtime shim hooks in reconstructed Unix modules
    /usr/bin/python3 -I - "$top/$unix" <<'PY'
from pathlib import Path
import struct, subprocess, sys

unix = Path(sys.argv[1])

def disasm_fn(path, sym):
    nm = subprocess.check_output(["/usr/bin/nm", "-n", str(path)], text=True).splitlines()
    syms = []
    for line in nm:
        p = line.split()
        if len(p) == 3 and p[1] in ("t", "T"):
            syms.append((int(p[0], 16), p[2]))
    for i, (addr, name) in enumerate(syms):
        if name == sym:
            end = syms[i + 1][0] if i + 1 < len(syms) else addr + 0x800
            return subprocess.check_output(
                ["/usr/bin/objdump", "-d", f"--start-address={hex(addr)}", f"--stop-address={hex(end)}", str(path)],
                text=True,
            )
    raise AssertionError(f"{sym} not found in {path}")

def load_va_map(path):
    data = path.read_bytes()
    _, _, _, _, ncmds, _, _, _ = struct.unpack("<IIIIIIII", data[:32])
    pos, segs = 32, []
    for _ in range(ncmds):
        cmd, csz = struct.unpack("<II", data[pos:pos + 8])
        if cmd == 0x19:
            vm, vs, fo, fs = struct.unpack("<QQQQ", data[pos + 24:pos + 56])
            segs.append((vm, vs, fo, fs))
        pos += csz
    def va_to_foff(va):
        for vm, vs, fo, fs in segs:
            if vm <= va < vm + fs:
                return fo + (va - vm)
        raise AssertionError(f"VA {va:#x} unmapped in {path}")
    nm = {}
    for line in subprocess.check_output(["/usr/bin/nm", "-n", str(path)], text=True).splitlines():
        p = line.split()
        if len(p) == 3:
            nm[p[2]] = int(p[0], 16)
    return data, va_to_foff, nm

# H1: _sock_send has reachable partial-progress recovery (3 calls to _sock_send_queue_remaining, >=2 _file_complete_async)
ss = disasm_fn(unix / "ntdll.so", "_sock_send")
assert ss.count("<_sock_send_queue_remaining>") >= 3, "H1: missing reachable _sock_send_queue_remaining recovery call"
assert ss.count("<_file_complete_async>") >= 2, "H1: missing _file_complete_async on partial-progress recovery"

# M8: _set_report_from_joystick_event flushes ball immediately and clears rel axes (4 calls to _hid_device_set_rel_axis)
je = disasm_fn(unix / "winebus.so", "_set_report_from_joystick_event")
assert je.count("<_hid_device_set_rel_axis>") >= 4, "M8: expected set+clear _hid_device_set_rel_axis calls"

# M9: _unix_start checks _create_unix_thread status and rolls back playing with stlr wzr
us = disasm_fn(unix / "winecoreaudio.so", "_unix_start")
assert "<_create_unix_thread>" in us, "M9: missing _create_unix_thread call in _unix_start"
assert "stlr\twzr," in us, "M9: missing atomic rollback of playing in _unix_start"

# Runtime shim opcodes: ntdll.so (_usr1_handler + _restore_context+0x1c) and winecoreaudio.so (_unix_get_endpoint_ids+0x3c)
data, v2f, nm = load_va_map(unix / "ntdll.so")
u_pro = struct.unpack("<7I", data[v2f(nm["_usr1_handler"]):v2f(nm["_usr1_handler"]) + 28])
assert u_pro[4] == 0xa9044ff4 and u_pro[5] == 0xa9057bfd and u_pro[6] == 0x910143fd
rc = struct.unpack("<4I", data[v2f(nm["_restore_context"] + 0x1c):v2f(nm["_restore_context"] + 0x1c) + 16])
assert rc[0] == 0xf9408420 and (rc[1] & 0xFC000000) == 0x94000000 and rc[2] == 0xf94082a8 and (rc[3] & 0xFF00001F) == 0x34000000

data, v2f, nm = load_va_map(unix / "winecoreaudio.so")
ep = struct.unpack("<3I", data[v2f(nm["_unix_get_endpoint_ids"] + 0x3c):v2f(nm["_unix_get_endpoint_ids"] + 0x3c) + 12])
assert ep[0] == 0xb9400008 and (ep[1] & 0xFF00001F) == 0x34000008 and ep[2] == 0x7100051f
PY
    for mod in ntdll winebus winecoreaudio; do
      minos=$(/usr/bin/otool -arch all -l "$top/$unix/$mod.so" | awk '/minos /{print $2; exit}')
      awk -v m="$minos" 'BEGIN { exit !(m + 0 <= 15.0) }' || {
        echo "Patched $mod.so minos > 15.0 ($minos)" >&2
        exit 1
      }
    done
    (
      . "$kit/tools/crossarch-engine.sh"
      sil_ca_verify_winebus_sdl "$top"
      cp "$top/$unix/winebus.so.stock" "$scratch/winebus.so.stock.copy"
      sil_ca_restore_sdl_winebus "$top" "$scratch/winebus.so.stock.copy"
      [ ! -e "$scratch/winebus.so.stock.copy" ]
      grep -aFq 'SIL_SDL_REPORT_MS' "$top/$unix/winebus.so"
      grep -aFq 'SDL_Init' "$top/$unix/winebus.so"
    )
  fi
  echo "PASS  $game Wine stage"
done
