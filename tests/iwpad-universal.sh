#!/bin/bash
# Permanent enforcement gate for Universal IW-Pad (x86 + x64), pad-mapper.exe,
# WineBus v3 + SDL2 controller env, self-healing deployment, and MW2/MW3 parity.
# Runs completely offline in /tmp (zero live Wine or app bundle touches).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-$root/kit}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/sil-iwpad-universal.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# 1. Payload PE gates: architecture, TimeDateStamp=0, non-DLL, zero static WINMM import, zero path leaks
/usr/bin/python3 -I - "$kit/payload/steam" <<'PY'
import os, struct, sys

base = sys.argv[1]
specs = [
    ("iw-pad32-auto.dll", 0x014C, 0x010B, True, True),
    ("iw-pad64-auto.dll", 0x8664, 0x020B, True, True),
    ("iw-pad-auto.exe",   0x8664, 0x020B, False, False),
    ("pad-mapper.exe",    0x014C, 0x010B, False, False),
]

def rva_to_off(data, pe_off, rva):
    nsec = struct.unpack_from("<H", data, pe_off + 6)[0]
    opt_sz = struct.unpack_from("<H", data, pe_off + 20)[0]
    sec = pe_off + 24 + opt_sz
    for i in range(nsec):
        off = sec + 40 * i
        vsz, va, rsz, rptr = struct.unpack_from("<IIII", data, off + 8)
        span = max(vsz, rsz)
        if va <= rva < va + span:
            return rptr + (rva - va)
    return None

def list_imports(data, pe_off, magic):
    opt = pe_off + 24
    dd_off = opt + (96 if magic == 0x010B else 112)
    imp_rva, imp_sz = struct.unpack_from("<II", data, dd_off + 8)
    if imp_rva == 0 or imp_sz == 0:
        return []
    off = rva_to_off(data, pe_off, imp_rva)
    if off is None:
        return []
    names = []
    while off + 20 <= len(data):
        oft, ts, fwd, name_rva, ft = struct.unpack_from("<IIIII", data, off)
        if oft == 0 and ts == 0 and fwd == 0 and name_rva == 0 and ft == 0:
            break
        noff = rva_to_off(data, pe_off, name_rva)
        if noff is not None:
            end = data.find(b"\x00", noff)
            if end > noff:
                names.append(data[noff:end].decode("ascii", errors="replace").lower())
        off += 20
    return names

for rel, want_mach, want_magic, want_dll, forbid_winmm in specs:
    path = os.path.join(base, rel)
    assert os.path.isfile(path), f"Missing payload: {path}"
    data = open(path, "rb").read()
    assert data[:2] == b"MZ", f"Bad DOS header: {rel}"
    pe_off = struct.unpack_from("<I", data, 60)[0]
    assert data[pe_off:pe_off+4] == b"PE\x00\x00", f"Bad PE signature: {rel}"
    mach, _, ts, _, _, opt_sz, chars = struct.unpack_from("<HHIIIHH", data, pe_off + 4)
    magic = struct.unpack_from("<H", data, pe_off + 24)[0]
    assert mach == want_mach, f"{rel}: wrong machine {hex(mach)}"
    assert magic == want_magic, f"{rel}: wrong magic {hex(magic)}"
    assert ts == 0, f"{rel}: non-zero TimeDateStamp {hex(ts)}"
    is_dll = bool(chars & 0x2000)
    assert is_dll == want_dll, f"{rel}: unexpected DLL flag {is_dll}"
    imps = list_imports(data, pe_off, magic)
    assert len(imps) > 0, f"{rel}: failed to parse imports"
    if forbid_winmm:
        assert "winmm.dll" not in imps, f"{rel}: static winmm.dll import breaks proxy games: {imps}"
    for leak in (b"/Users/", b"/home/"):
        assert leak not in data, f"{rel}: path leak {leak!r}"
PY
echo "1. Payload PE, determinism, dynamic-WINMM, and leak gates passed"

# 2. Required universal strings across BOTH IW-Pad DLLs
for dll in iw-pad32-auto.dll iw-pad64-auto.dll; do
  for s in \
    'controller: restoring %d missing bindings (%s)' \
    'IWPAD_ICONS' \
    'waiting for SteamStub unpack' \
    'matched %s by verified code layout' \
    'controller backend: %s' \
    'switched to XInput pad in slot %d' \
    'winmm: joyGetPosEx unavailable; using XInput only' \
    'gpad_rumble' \
    'gpad_button_layout' \
    'gpad_stick_layout' \
    'IWPAD_BUTTON_LAYOUT' \
    'IWPAD_STICK_LAYOUT' \
    'IWPAD_RUMBLE' \
    'rumble: slot %d ffb=%d' \
    'look-diag: yaw stalled'; do
    LC_ALL=C grep -aFq "$s" "$kit/payload/steam/$dll" || {
      echo "Missing expected string '$s' in $dll" >&2
      exit 1
    }
  done
done
for s in 'WaW: R_TextWidth hooked at' 'WaW: R_TextWidth scan missed'; do
  LC_ALL=C grep -aFq "$s" "$kit/payload/steam/iw-pad32-auto.dll" || {
    echo "Missing expected WaW x86 string '$s' in iw-pad32-auto.dll" >&2
    exit 1
  }
done
echo "2. Universal x86 + x64 IW-Pad string invariants passed"

# 3. Compile & run all 4 C++20 host unit test suites cleanly
for cpp in waw-input.cpp waw-buttons.cpp iwpad-universal.cpp cod1-input.cpp; do
  bin="$tmp/${cpp%.cpp}"
  clang++ -std=c++20 -Wall -Wextra -Werror "$root/tests/$cpp" -o "$bin"
  "$bin"
done
echo "3. All 4 C++20 host unit test suites compiled (-Wall -Wextra -Werror) and passed"

# 4. configure-ds4.sh WineBus v3 registry, BT rumble guard, and 16-var user.reg mirroring
(
  unset SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS SDL_JOYSTICK_HIDAPI SDL_JOYSTICK_HIDAPI_PS4 \
    SDL_JOYSTICK_HIDAPI_PS5 SDL_JOYSTICK_HIDAPI_PS3 SDL_JOYSTICK_HIDAPI_SWITCH \
    SDL_JOYSTICK_HIDAPI_JOY_CONS SDL_JOYSTICK_HIDAPI_COMBINE_JOY_CONS SDL_JOYSTICK_HIDAPI_GAMECUBE \
    SDL_JOYSTICK_HIDAPI_STADIA SDL_JOYSTICK_HIDAPI_LUNA SDL_JOYSTICK_HIDAPI_XBOX \
    SDL_JOYSTICK_HIDAPI_PS4_RUMBLE SDL_JOYSTICK_HIDAPI_PS5_RUMBLE \
    SDL_GAMECONTROLLER_USE_BUTTON_LABELS SIL_BATCH_SDL_STICKS SIL_PS4_BT_RUMBLE SIL_PS5_BT_RUMBLE \
    SIL_NINTENDO_BUTTON_LABELS SDL_STICKS SWITCH_STICKS

  pfx="$tmp/ds4-pfx"
  mkdir -p "$pfx" "$tmp/mock-eng/bin"
  printf 'WINE REGISTRY Version 2\n' > "$pfx/system.reg"
  cat > "$pfx/user.reg" <<'REG'
WINE REGISTRY Version 2

[Environment] 1000
"KEEP_ME"="yes"
"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS4_RUMBLE"="0"
"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS5_RUMBLE"="0"
REG
  reg_state="$tmp/reg_state.txt"
  : > "$reg_state"
  mock_wine="$tmp/mock-eng/bin/wine"
  mock_ws="$tmp/mock-eng/bin/wineserver"
  cat > "$mock_wine" <<'SH'
#!/bin/bash
set -euo pipefail
state=${MOCK_REG_STATE:?}
[ "${1:-}" = reg ] || exit 0
sub=$2 key=$3
shift 3
vname= vtype=REG_DWORD vdata=
while [ $# -gt 0 ]; do
  case "$1" in
    /v) vname=$2; shift 2 ;;
    /t) vtype=$2; shift 2 ;;
    /d) vdata=$2; shift 2 ;;
    /f) shift ;;
    *) shift ;;
  esac
done
if [ "$sub" = add ]; then
  hex=$(printf '0x%08x' "${vdata:-0}")
  grep -Fv "${key}|${vname}|" "$state" > "$state.tmp" 2>/dev/null || true
  printf '%s|%s|%s|%s\n' "$key" "$vname" "$vtype" "$hex" >> "$state.tmp"
  mv -f "$state.tmp" "$state"
elif [ "$sub" = query ]; then
  line=$(grep -F "${key}|${vname}|" "$state" 2>/dev/null | tail -n 1 || true)
  [ -n "$line" ] || exit 1
  IFS='|' read -r _ rn rt rd <<< "$line"
  printf '    %s    %s    %s\r\n' "$rn" "$rt" "$rd"
fi
SH
  printf '#!/bin/bash\nexit 0\n' > "$mock_ws"
  chmod +x "$mock_wine" "$mock_ws"

  export MOCK_REG_STATE="$reg_state" WINESERVER="$mock_ws"
  . "$kit/tools/configure-ds4.sh"
  # Classic Wine defaults leave PS4/PS5 rumble hints unset so sdl2-compat -> SDL3
  # keeps SDL_JOYSTICK_ENHANCED_REPORTS=1 and prunes stale ="0" user.reg keys.
  [ -z "${SDL_JOYSTICK_HIDAPI_PS4_RUMBLE+x}" ]
  [ -z "${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE+x}" ]

  # Preserve explicit user override while populating all remaining v3 keys
  "$mock_wine" reg add 'HKLM\System\CurrentControlSet\Services\WineBus\Devices\054c/05c4' /v Hidraw /t REG_DWORD /d 1 /f
  echo 2 > "$pfx/.sil-ds4-xinput"
  configure_ds4_xinput "$pfx" "$mock_wine" "$tmp/ds4.log"
  [ "$(cat "$pfx/.sil-ds4-xinput")" = 3 ]
  for gkey in "Enable SDL" "DisableHidraw" "Map Controllers"; do
    grep -Fq "HKLM\\System\\CurrentControlSet\\Services\\WineBus|${gkey}|REG_DWORD|0x00000001" "$reg_state"
  done
  grep -Fq 'HKLM\System\CurrentControlSet\Services\WineBus\Devices\054c/05c4|Hidraw|REG_DWORD|0x00000001' "$reg_state"
  for dev in 054c/0268 054c/05c5 054c/09cc 054c/0ba0 054c/0ce6 054c/0df2 057e/0337 057e/2006 057e/2007 057e/2008 057e/2009 057e/200e; do
    grep -Fq "HKLM\\System\\CurrentControlSet\\Services\\WineBus\\Devices\\${dev}|Hidraw|REG_DWORD|0x00000000" "$reg_state"
  done

  configure_ds4_cx_env "$pfx"
  for v in $CONFIGURE_DS4_CX_VARS; do
    case "$v" in
      SDL_JOYSTICK_HIDAPI_PS4_RUMBLE|SDL_JOYSTICK_HIDAPI_PS5_RUMBLE)
        ! grep -Fq "\"__CX_UNIX_${v}\"=" "$pfx/user.reg" || { echo "Stale __CX_UNIX_${v} was not pruned" >&2; exit 1; } ;;
      *)
        grep -Fq "\"__CX_UNIX_${v}\"=" "$pfx/user.reg" || { echo "Missing __CX_UNIX_${v}" >&2; exit 1; } ;;
    esac
  done
  grep -Fq '"KEEP_ME"="yes"' "$pfx/user.reg"

  # Explicit SIL_PS{4,5}_BT_RUMBLE=0|1 overrides write exact values and prune when unset again
  SIL_PS4_BT_RUMBLE=0 SIL_PS5_BT_RUMBLE=1 configure_ds4_env
  [ "$SDL_JOYSTICK_HIDAPI_PS4_RUMBLE:$SDL_JOYSTICK_HIDAPI_PS5_RUMBLE" = 0:1 ]
  configure_ds4_cx_env "$pfx"
  grep -Fq '"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS4_RUMBLE"="0"' "$pfx/user.reg"
  grep -Fq '"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS5_RUMBLE"="1"' "$pfx/user.reg"
  SIL_PS4_BT_RUMBLE=1 SIL_PS5_BT_RUMBLE=0 configure_ds4_env
  [ "$SDL_JOYSTICK_HIDAPI_PS4_RUMBLE:$SDL_JOYSTICK_HIDAPI_PS5_RUMBLE" = 1:0 ]
  configure_ds4_cx_env "$pfx"
  grep -Fq '"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS4_RUMBLE"="1"' "$pfx/user.reg"
  grep -Fq '"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS5_RUMBLE"="0"' "$pfx/user.reg"
  unset SIL_PS4_BT_RUMBLE SIL_PS5_BT_RUMBLE
  configure_ds4_env
  [ -z "${SDL_JOYSTICK_HIDAPI_PS4_RUMBLE+x}" ]
  [ -z "${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE+x}" ]
  configure_ds4_cx_env "$pfx"
  ! grep -Fq '"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS4_RUMBLE"=' "$pfx/user.reg"
  ! grep -Fq '"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS5_RUMBLE"=' "$pfx/user.reg"
  grep -Fq '"KEEP_ME"="yes"' "$pfx/user.reg"

  # Explicit caller SDL_JOYSTICK_HIDAPI_PS{4,5}_RUMBLE override is preserved
  (
    SDL_JOYSTICK_HIDAPI_PS4_RUMBLE=0 configure_ds4_env
    [ "$SDL_JOYSTICK_HIDAPI_PS4_RUMBLE" = 0 ]
    [ -z "${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE+x}" ]
  )
)
echo "4. configure-ds4.sh WineBus v3, SDL3 rumble defaults/pruning, and user.reg checks passed"

# 5. Offline IW-Pad fetch/install, 3-file substitution, historical self-healing, refusal & mw2enhanced ini
(
  home="$tmp/m-home" game="$tmp/m-game"
  mkdir -p "$home/cache" "$home/logs" "$game"
  m_store="$home/mods" m_record="$home/cache/mod-installed.list"
  . "$kit/tools/steam-mods.sh"
  reg() { :; }
  curl() {
    case " $* " in
      *"api.github.com"*) printf '{"tag_name":"v1.7.5","assets":[]}\n' ;;
      *) echo "Unexpected network call: $*" >&2; return 99 ;;
    esac
  }
  for g in waw mw2 mw3; do
    s_id=$g; steam_mod_def iwpad
    steam_mod_fetch iwpad
  done
  s_id=mw3 s_part=sp s_exe=iw5sp.exe m_mod=iwpad
  steam_mod_def iwpad
  steam_mod_install "$game" iwpad
  cmp -s "$kit/payload/steam/iw-pad32-auto.dll" "$game/iw-pad32.dll"
  cmp -s "$kit/payload/steam/iw-pad64-auto.dll" "$game/iw-pad.dll"
  cmp -s "$kit/payload/steam/iw-pad-auto.exe"  "$game/iw-pad.exe"
  grep -Fxq 'x iw-pad32.dll' "$m_record"
  grep -Fxq 'x iw-pad.dll' "$m_record"
  grep -Fxq 'x iw-pad.exe' "$m_record"
  steam_mod_remove "$game"
  [ ! -e "$game/iw-pad32.dll" ] && [ ! -e "$game/iw-pad.dll" ] && [ ! -e "$game/iw-pad.exe" ]

  # Self-heal historical Siliconium payloads + crash-leftover exe when inside git tree
  if command -v git >/dev/null 2>&1 && git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    for h in 51423ff c8bc478 151a8ee 8338e4c abb92f1; do
      git -C "$root" show "$h:kit/payload/steam/iw-pad32-auto.dll" > "$game/iw-pad32.dll"
      git -C "$root" show abb92f1:kit/payload/steam/iw-pad64-auto.dll > "$game/iw-pad.dll"
      cp "$kit/payload/steam/iw-pad-auto.exe" "$game/iw-pad.exe"
      steam_mod_install "$game" iwpad
      cmp -s "$kit/payload/steam/iw-pad32-auto.dll" "$game/iw-pad32.dll"
      cmp -s "$kit/payload/steam/iw-pad64-auto.dll" "$game/iw-pad.dll"
      cmp -s "$kit/payload/steam/iw-pad-auto.exe"  "$game/iw-pad.exe"
      steam_mod_remove "$game"
      [ ! -e "$game/iw-pad32.dll" ] && [ ! -e "$game/iw-pad.dll" ] && [ ! -e "$game/iw-pad.exe" ]
    done
  fi
  # Verify steam_mod_iwpad_known_sha accepts current payloads on disk and self-heals
  # prior shipped digests (v1.6.x ed289011/361bd2b6 and v1.7.0-v1.7.2 69af8d79/30d07aea)
  # while rejecting unknown files.
  steam_mod_iwpad_known_sha iw-pad32.dll "$kit/payload/steam/iw-pad32-auto.dll"
  steam_mod_iwpad_known_sha iw-pad.dll "$kit/payload/steam/iw-pad64-auto.dll"
  steam_mod_iwpad_known_sha iw-pad.exe "$kit/payload/steam/iw-pad-auto.exe"
  for pair in \
    "ed28901115448e0ca4f40fab9db79b9b7f52a8bf690cce81d9c2a15f99ae4a13:361bd2b6154c133b725528618d69deb54ba31795c8928969875f7eab49ffb8ac" \
    "69af8d7925dc5ae1232c775d97316d0bbc8af0867d3edf057cb1880e14fdfcea:30d07aea88764e0475297a88a56c30ea9de50a13ff719218ba57c9abcde68648"; do
    old32=${pair%%:*}
    old64=${pair#*:}
    (
      printf 'prior-32' > "$game/iw-pad32.dll"
      printf 'prior-64' > "$game/iw-pad.dll"
      shasum() {
        case "${3:-}" in
          "$game/iw-pad32.dll") printf '%s  %s\n' "$old32" "$3" ;;
          "$game/iw-pad.dll")   printf '%s  %s\n' "$old64" "$3" ;;
          *) command shasum "$@" ;;
        esac
      }
      steam_mod_install "$game" iwpad
      cmp -s "$kit/payload/steam/iw-pad32-auto.dll" "$game/iw-pad32.dll"
      cmp -s "$kit/payload/steam/iw-pad64-auto.dll" "$game/iw-pad.dll"
      cmp -s "$kit/payload/steam/iw-pad-auto.exe"  "$game/iw-pad.exe"
      steam_mod_remove "$game"
      [ ! -e "$game/iw-pad32.dll" ] && [ ! -e "$game/iw-pad.dll" ] && [ ! -e "$game/iw-pad.exe" ]
    )
  done
  # Unknown file or symlink must still be rejected cleanly
  printf 'custom' > "$game/iw-pad.dll"
  if steam_mod_iwpad_known_sha iw-pad.dll "$game/iw-pad.dll"; then exit 1; fi
  if steam_mod_install "$game" iwpad; then exit 1; fi
  [ "$(cat "$game/iw-pad.dll")" = custom ]
  rm -f "$game/iw-pad.dll"

  # Existing mw2coop/settings.ini enforces sdlpads=0 + check=0 + crashdump=0 + padwidth=0 + solopad=0 while preserving custom keys
  m2e_cache="$home/mods/mw2enhanced/files/x86"
  mkdir -p "$m2e_cache/mw2coop/scripts/maps"
  cp "$kit/payload/steam/iw-pad32-auto.dll" "$m2e_cache/winmm.dll"
  : > "$m2e_cache/mw2coop/scripts/maps/_mw2coop.gsc"
  printf 'v1.7.5\n' > "$home/mods/mw2enhanced/version-x86.txt"
  cat > "$m2e_cache/mw2coop/settings.ini" <<'INI'
[update]
check=1

[input]
sdlpads=1
rawinput=1

[log]
crashdump=1

[native]
padwidth=1
solopad=1
INI
  m2edir="$tmp/mw2-m2e"
  mkdir -p "$m2edir"
  /usr/bin/python3 -I - "$m2edir/iw4x-sp.exe" <<'PY'
import struct, sys
b = bytearray(0x200); b[0:2] = b"MZ"; struct.pack_into("<I", b, 60, 0x80)
b[0x80:0x84] = b"PE\0\0"; struct.pack_into("<H", b, 0x84, 0x014c)
struct.pack_into("<H", b, 0x98, 0x010b); struct.pack_into("<I", b, 0x98+56, 0x2000000)
open(sys.argv[1], "wb").write(b)
PY
  s_id=mw2 s_part=sp s_exe=iw4sp.exe s_api=d3d9x64 s_client=own OWN_MOD_MW2=mw2enhanced_iwpad
  steam_x87_programs=""
  steam_mod_prepare "$m2edir"
  case ":$steam_x87_programs:" in *:iw4x-sp.exe:*) ;; *) echo "x87 missing iw4x-sp.exe" >&2; exit 1 ;; esac
  grep -Fxq 'check=0' "$m2edir/mw2coop/settings.ini"
  grep -Fxq 'sdlpads=0' "$m2edir/mw2coop/settings.ini"
  grep -Fxq 'crashdump=0' "$m2edir/mw2coop/settings.ini"
  grep -Fxq 'rawinput=1' "$m2edir/mw2coop/settings.ini"
  grep -Fxq 'padwidth=0' "$m2edir/mw2coop/settings.ini"
  grep -Fxq 'solopad=0' "$m2edir/mw2coop/settings.ini"
  steam_mod_remove "$m2edir"
)
echo "5. Self-healing IW-Pad, refusal, and MW2 Enhanced settings.ini parity passed"

# 6. 32/64-bit MW2/MW3 s_api downgrade (post-steam_mod_prepare) + x87 routing + build-app gate
(
  grep -Fq 'payload/steam/iw-pad-auto.exe' "$root/build-app.sh"
  grep -Fq 'payload/steam/pad-mapper.exe' "$root/build-app.sh"

  mk_pe() {
    /usr/bin/python3 -I - "$1" "$2" "$3" "$4" <<'PY'
import struct, sys
p, bits, ts, sz = sys.argv[1], int(sys.argv[2]), int(sys.argv[3], 16), int(sys.argv[4], 16)
b = bytearray(0x200); b[0:2] = b"MZ"; struct.pack_into("<I", b, 60, 0x80)
b[0x80:0x84] = b"PE\0\0"
struct.pack_into("<H", b, 0x84, 0x014C if bits == 32 else 0x8664)
struct.pack_into("<I", b, 0x88, ts)
struct.pack_into("<H", b, 0x98, 0x010B if bits == 32 else 0x020B)
struct.pack_into("<I", b, 0x98 + 56, sz)
open(p, "wb").write(b)
PY
  }

  sb="$tmp/launch-sb"
  mkdir -p "$sb/kit/tools" "$sb/kit/payload/steam/mods" "$sb/kit/payload/dxmt/i386-windows" "$sb/kit/payload/dxmt/x86_64-windows" \
           "$sb/kit/payload/x86_64-unix" "$sb/kit/payload/i386-windows" "$sb/kit/payload/dxvk64" "$sb/kit/payload/lib64" \
           "$sb/home/engine/bin" "$sb/home/engine/lib/wine/x86_64-unix" "$sb/home/engine/lib/wine/i386-windows" "$sb/home/engine/lib/wine/x86_64-windows" \
           "$sb/home/engine/lib64" "$sb/home/prefix/drive_c/windows/system32" "$sb/home/prefix-steam/drive_c/windows/system32" \
           "$sb/home/prefix-steam/drive_c/windows/syswow64" "$sb/home/logs" "$sb/home/cache" "$sb/bin" "$sb/out" "$sb/tmp"
  : > "$sb/home/.sil-migrated"
  cp "$kit/launch.sh" "$sb/kit/"
  for s in configure-ds4 sync-dxmt steam-games steam-mods steam-session steam-registration; do
    cp "$kit/tools/$s.sh" "$sb/kit/tools/"
  done
  cp "$kit/tools/bo2-wine-load.awk" "$sb/kit/tools/"
  cp "$kit/payload/steam/iw-pad32-auto.dll" "$kit/payload/steam/iw-pad64-auto.dll" "$kit/payload/steam/iw-pad-auto.exe" "$kit/payload/steam/pad-mapper.exe" "$sb/kit/payload/steam/"
  cp "$kit/payload/steam/mods/iwpad.files" "$sb/kit/payload/steam/mods/"
  printf 'stub' > "$sb/kit/payload/dxvk64/d3d9.dll"
  printf 'sil_moltenvk_ensure() { return 0; }\n' > "$sb/kit/tools/moltenvk.sh"
  printf 'sil_picker_folders() { return 0; }\n' > "$sb/kit/tools/wine-folders.sh"
  printf 'sil_winpath() { printf "Z:%%s\\n" "$1"; }\n' > "$sb/kit/tools/winpath.sh"
  printf 'use_wine() { :; }\n' > "$sb/kit/tools/game-bundle.sh"
  printf 'bo2_share_cache() { return 1; }\n' > "$sb/kit/tools/bo2-cache.sh"
  printf 'steam_register_classic() { return 0; }\n' > "$sb/kit/tools/steam-registration.sh"
  printf 'steam_ready() { return 0; }\n' > "$sb/kit/tools/steam-session.sh"
  for empty in migrate dl-progress; do : > "$sb/kit/tools/$empty.sh"; done
  printf '#!/bin/bash\nexit 0\n' > "$sb/kit/tools/steam-copy.sh"
  cat > "$sb/kit/tools/dx-redist.sh" <<'SH'
sil_dx_ensure() { return 1; }
SH
  printf '#!/bin/bash\necho "1920 1080 120 1920 1080 120 kept"\n' > "$sb/kit/tools/displaymode"
  printf '#!/bin/bash\nexit 0\n' > "$sb/kit/tools/statecache-merge.py"
  cat > "$sb/bin/getconf" <<SH
#!/bin/bash
if [ "\${1:-}" = DARWIN_USER_TEMP_DIR ]; then printf '%s/\n' "$sb/tmp"; exit 0; fi
exec /usr/bin/getconf "\$@"
SH
  cat > "$sb/home/engine/bin/wineserver" <<'SH'
#!/bin/bash
exit 0
SH
  cat > "$sb/home/engine/lib/wine/x86_64-unix/wine" <<'SH'
#!/bin/bash
printf 'WINE_ARGS=%s\nWINE_PS=%s\n' "$*" "${X87_SIDECAR_PROGRAMS:-}" >> "${MOCK_WINE_LOG:?}"
if [ "${1:-}" = ./iw-pad.exe ]; then
  if [ -n "${MOCK_IWPAD_ENV:-}" ]; then
    : > "$MOCK_IWPAD_ENV"
    for _ev in IWPAD_SENSITIVITY IWPAD_DEADZONE IWPAD_INVERT IWPAD_RUMBLE IWPAD_BUTTON_LAYOUT IWPAD_STICK_LAYOUT; do
      [ -n "${!_ev+x}" ] && printf '%s=%s\n' "$_ev" "${!_ev}" >> "$MOCK_IWPAD_ENV"
    done
  fi
  printf 'IW-Pad loaded\nhooks installed\n' > iw-pad.log
  : > "${TEST_WINE_STARTED:?}"
fi
exit 0
SH
  cat > "$sb/bin/pgrep" <<'SH'
#!/bin/bash
exit 1
SH
  cat > "$sb/bin/pkill" <<'SH'
#!/bin/bash
exit 0
SH
  cat > "$sb/bin/ps" <<'SH'
#!/bin/bash
if [ "${1:-}" = "-axo" ] && [ -n "${SIL_TEST_PS:-}" ] && [ -f "${TEST_WINE_STARTED:-/nonexistent}" ]; then
  c=$(cat "${TEST_PS_CNT:?}" 2>/dev/null || echo 0)
  c=$((c + 1))
  echo "$c" > "$TEST_PS_CNT"
  [ "$c" -le "${TEST_PS_ALIVE:-2}" ] && echo "77777 ./${SIL_TEST_PS}"
elif [ "${1:-}" = "-o" ] && [ "${2:-}" = "%cpu=" ]; then
  echo "85.0"
elif [ "${1:-}" = "-o" ] && [ "${2:-}" = "comm=" ]; then
  echo "${SIL_TEST_PS:-iw4sp.exe}"
fi
exit 0
SH
  chmod +x "$sb/kit/tools/"*.sh "$sb/kit/tools/displaymode" "$sb/kit/tools/statecache-merge.py" \
           "$sb/home/engine/bin/wineserver" "$sb/home/engine/lib/wine/x86_64-unix/wine" "$sb/bin/"*

  # Verify launch.sh prewarm mirrors universal SDL2 + SIL_BATCH_SDL_STICKS and prunes stale PS4/PS5 rumble=0 keys before wineserver starts
  printf 'WINE REGISTRY Version 2\n' > "$sb/home/prefix/system.reg"
  cat > "$sb/home/prefix/user.reg" <<'REG'
WINE REGISTRY Version 2

[Environment]
"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS4_RUMBLE"="0"
"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS5_RUMBLE"="0"
REG
  env -i PATH="$sb/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$sb" TMPDIR="$sb/tmp" SIL_HOME="$sb/home" \
    MOCK_WINE_LOG="$sb/prewarm.log" /bin/bash "$sb/kit/launch.sh" prewarm classic
  ! grep -Fq '"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS4_RUMBLE"=' "$sb/home/prefix/user.reg"
  ! grep -Fq '"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS5_RUMBLE"=' "$sb/home/prefix/user.reg"
  grep -Fq '"__CX_UNIX_SDL_GAMECONTROLLER_USE_BUTTON_LABELS"="0"' "$sb/home/prefix/user.reg"
  grep -Fq '"__CX_UNIX_SIL_BATCH_SDL_STICKS"="1"' "$sb/home/prefix/user.reg"

  mw2_64="$sb/games/mw2-64" mw2_32="$sb/games/mw2-32" mw3_rep="$sb/games/mw3-repacked"
  mkdir -p "$mw2_64" "$mw2_32" "$mw3_rep"
  mk_pe "$mw2_64/iw4sp.exe" 64 6aaaa257 4942000
  mk_pe "$mw2_32/iw4sp.exe" 64 6aaaa257 4942000
  mk_pe "$mw2_32/iw4x-sp.exe" 32 70000001 2158000
  mk_pe "$mw3_rep/iw5sp.exe" 64 70000002 44c0000

  cat > "$sb/kit/steam.sh" <<SH
#!/bin/bash
case "\${1:-}" in
  gamedir)
    case "\${2:-}" in
      10180|mw2) echo "\${TEST_STEAM_MW2:-$mw2_64}" ;;
      42680|mw3) echo "\${TEST_STEAM_MW3:-$mw3_rep}" ;;
    esac ;;
  ready) exit 0 ;;
  state) echo installed ;;
esac
exit 0
SH
  chmod +x "$sb/kit/steam.sh"

  # Exercise BOTH direct s_api logic AND full sandbox launch.sh execution for 32/64-bit MW2 & repacked MW3
  for case_spec in \
    "steam:mw2-sp:$mw2_64:iw4sp.exe:d3d9x64:no" \
    "steam:mw2-sp:$mw2_32:iw4x-sp.exe:d3d9:yes" \
    "own:mw2-sp:$mw2_32:iw4x-sp.exe:d3d9:yes" \
    "steam:mw3-sp:$mw3_rep:iw5sp.exe:d3d9x64:no"; do
    IFS=: read -r l1 l2 ldir lexp_exe lexp_api lexp_x87 <<< "$case_spec"
    printf 'WINE REGISTRY Version 2\n\n[Environment]\n' > "$sb/home/prefix-steam/user.reg"
    printf 'WINE REGISTRY Version 2\n' > "$sb/home/prefix-steam/system.reg"
    echo 3 > "$sb/home/prefix-steam/.sil-ds4-xinput"
    env -i PATH="$sb/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$sb" TMPDIR="$sb/tmp" SIL_HOME="$sb/home" \
      GAME_MODE=0 X87=1 DISPLAY_MODE=0 CURSOR_FIX=0 D3D9_MTLD3D=0 RUMBLE_FIX=0 \
      TEST_STEAM_MW2="$ldir" OWN_MW2_DIR="$ldir" OWN_MOD_MW2=iwpad STEAM_MOD_MW2=iwpad STEAM_MOD_MW3=iwpad \
      SIL_IWPAD_POLL_SEC=0 SIL_TEST_PS="$lexp_exe" \
      /bin/bash -c "
        set -euo pipefail
        kit=\"$sb/kit\" home=\"$sb/home\"
        reg() { :; }
        . \"$sb/kit/tools/steam-games.sh\"
        s_id=\"${l2%-*}\" s_part=\"${l2#*-}\" steam_x87_programs=\"\"
        steam_title \"\$s_id\" \"\$s_part\"
        [ \"\${1}\" = own ] && s_client=own s_own=0
        . \"$sb/kit/tools/steam-mods.sh\"
        steam_mod_prepare \"$ldir\"
        _d3d9_exe=\"$ldir/\$s_exe\"
        if [ \"\$s_api\" = d3d9x64 ] && { steam_mod_is_pe32 \"\$_d3d9_exe\" || file -b \"\$_d3d9_exe\" 2>/dev/null | grep -qiE 'PE32 executable|Intel 80386'; }; then
          s_api=d3d9
        fi
        [ \"\$s_exe\" = \"$lexp_exe\" ] || { echo \"FAIL exe: \$s_exe != $lexp_exe\"; exit 1; }
        [ \"\$s_api\" = \"$lexp_api\" ] || { echo \"FAIL s_api: \$s_api != $lexp_api\"; exit 1; }
        if [ \"$lexp_x87\" = yes ]; then
          case \":\$steam_x87_programs:\" in *:\"$lexp_exe\":*) ;; *) echo \"FAIL missing x87 \$steam_x87_programs\"; exit 1 ;; esac
        else
          case \":\$steam_x87_programs:\" in *:\"$lexp_exe\":*) echo \"FAIL unexpected x87 \$steam_x87_programs\"; exit 1 ;; esac
        fi
        steam_mod_remove \"$ldir\"
      " _ "$l1"
  done

  # End-to-end sandboxed launch.sh routing verification (32-bit iw4x-sp.exe gets X87_SIDECAR_PROGRAMS + d3d9; 64-bit iw4sp.exe stays d3d9x64)
  # plus 6-var IWPAD_* forwarding via settings.conf, omission when unset/auto/AUTO, and stale PS4/PS5 rumble=0 key pruning.
  cat > "$sb/home/prefix-steam/user.reg" <<'REG'
WINE REGISTRY Version 2

[Environment]
"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS4_RUMBLE"="0"
"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS5_RUMBLE"="0"
REG
  printf 'WINE REGISTRY Version 2\n' > "$sb/home/prefix-steam/system.reg"
  echo 3 > "$sb/home/prefix-steam/.sil-ds4-xinput"
  cat > "$sb/home/settings.conf" <<'CONF'
IWPAD_SENSITIVITY=2.2
IWPAD_DEADZONE=0.15
IWPAD_INVERT=1
IWPAD_RUMBLE=0
IWPAD_BUTTON_LAYOUT=tactical
IWPAD_STICK_LAYOUT=southpaw
CONF
  : > "$sb/mw2_e2e.log"
  : > "$sb/iwpad_env.log"
  rm -f "$sb/ps_cnt" "$sb/wine_started"
  env -i PATH="$sb/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$sb" TMPDIR="$sb/tmp" SIL_HOME="$sb/home" \
    MOCK_WINE_LOG="$sb/mw2_e2e.log" MOCK_IWPAD_ENV="$sb/iwpad_env.log" TEST_PS_CNT="$sb/ps_cnt" TEST_PS_ALIVE=2 TEST_WINE_STARTED="$sb/wine_started" \
    GAME_MODE=0 X87=1 DISPLAY_MODE=0 CURSOR_FIX=0 D3D9_MTLD3D=0 RUMBLE_FIX=0 \
    OWN_MW2_DIR="$mw2_32" OWN_MOD_MW2=iwpad SIL_IWPAD_POLL_SEC=0 SIL_TEST_PS=iw4x-sp.exe \
    /bin/bash "$sb/kit/launch.sh" own mw2-sp >/dev/null 2>&1
  grep -Fq 'iw4x-sp.exe' "$sb/home/prefix-steam/user.reg"
  ! grep -Fq '"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS4_RUMBLE"=' "$sb/home/prefix-steam/user.reg"
  ! grep -Fq '"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS5_RUMBLE"=' "$sb/home/prefix-steam/user.reg"
  grep -Fq '"__CX_UNIX_SIL_BATCH_SDL_STICKS"="1"' "$sb/home/prefix-steam/user.reg"
  for _kv in IWPAD_SENSITIVITY=2.2 IWPAD_DEADZONE=0.15 IWPAD_INVERT=1 IWPAD_RUMBLE=0 IWPAD_BUTTON_LAYOUT=tactical IWPAD_STICK_LAYOUT=southpaw; do
    grep -Fxq "$_kv" "$sb/iwpad_env.log" || { echo "Missing forwarded $_kv" >&2; exit 1; }
  done
  rm -f "$sb/home/settings.conf"

  printf 'WINE REGISTRY Version 2\n\n[Environment]\n' > "$sb/home/prefix-steam/user.reg"
  printf 'WINE REGISTRY Version 2\n' > "$sb/home/prefix-steam/system.reg"
  : > "$sb/mw2_64_e2e.log"
  : > "$sb/iwpad_env_unset.log"
  rm -f "$sb/ps_cnt" "$sb/wine_started"
  env -i PATH="$sb/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$sb" TMPDIR="$sb/tmp" SIL_HOME="$sb/home" \
    MOCK_WINE_LOG="$sb/mw2_64_e2e.log" MOCK_IWPAD_ENV="$sb/iwpad_env_unset.log" TEST_PS_CNT="$sb/ps_cnt" TEST_PS_ALIVE=2 TEST_WINE_STARTED="$sb/wine_started" \
    GAME_MODE=0 X87=1 DISPLAY_MODE=0 CURSOR_FIX=0 D3D9_MTLD3D=0 RUMBLE_FIX=0 \
    OWN_MW2_DIR="$mw2_64" OWN_MOD_MW2=iwpad SIL_IWPAD_POLL_SEC=0 SIL_TEST_PS=iw4sp.exe \
    /bin/bash "$sb/kit/launch.sh" own mw2-sp >/dev/null 2>&1
  ! grep -Fq 'iw4sp.exe' "$sb/home/prefix-steam/user.reg"
  ! grep -Fq '"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS4_RUMBLE"=' "$sb/home/prefix-steam/user.reg"
  ! grep -Fq '"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS5_RUMBLE"=' "$sb/home/prefix-steam/user.reg"
  grep -Fq '"__CX_UNIX_SIL_BATCH_SDL_STICKS"="1"' "$sb/home/prefix-steam/user.reg"
  [ ! -s "$sb/iwpad_env_unset.log" ] || { echo "Unexpected IWPAD_* env forwarded when unset:" >&2; cat "$sb/iwpad_env_unset.log" >&2; exit 1; }

  # Directly verify kit/launch.sh's IWPAD_* steam_env loop omits empty, auto, and AUTO values
  _iwpad_loop=$(awk '/for _iwpad_var in IWPAD_SENSITIVITY/,/^[[:space:]]*done$/' "$kit/launch.sh")
  [ -n "$_iwpad_loop" ] || { echo "Missing IWPAD_* loop in kit/launch.sh" >&2; exit 1; }
  /bin/bash -e -c "
    steam_env=()
    IWPAD_SENSITIVITY=''
    IWPAD_DEADZONE=auto
    IWPAD_INVERT=AUTO
    IWPAD_RUMBLE=1
    IWPAD_BUTTON_LAYOUT=bumper_jumper
    IWPAD_STICK_LAYOUT=auto
    $_iwpad_loop
    [ \"\${#steam_env[@]}\" -eq 2 ]
    [ \"\${steam_env[0]}\" = 'IWPAD_RUMBLE=1' ]
    [ \"\${steam_env[1]}\" = 'IWPAD_BUTTON_LAYOUT=bumper_jumper' ]
  "
)
echo "6. 32/64-bit MW2/MW3 s_api downgrade, x87 routing, and build-app bundle gate checks passed"
echo "ALL UNIVERSAL IWPAD CHECKS PASSED"
