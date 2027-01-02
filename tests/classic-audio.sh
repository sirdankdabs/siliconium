#!/bin/bash
# Behavioral tests for classic Call of Duty audio paths:
# - WAW_XAUDIO=1|0 across Plutonium T4, plutonium:online, Steam WaW (SP/MP), and Own Files WaW
# - Non-T4 Plutonium launches (BO1/BO2/MW3) preserve xaudio2_0=native unless WAW_XAUDIO=0
# - WAW_PERF_TUNE=0|1 (snd_losOcclusion & perf tuning) across Plutonium T4, Steam WaW, and Own Files WaW
# - WaW preflight diagnostic log line across Plutonium T4, Steam WaW, and Own Files WaW
# - BO1_XAUDIO=1|0 across Plutonium T5 and Steam BO1
# - DSOUND_SSE=1|0 install/restore and unknown-SHA guard
# - Universal IW-Pad IWPAD_EXE, noship_create_steam_appid.txt, iwpad_check
#   fallback, controller preflight logging, and __CX_UNIX_SDL_JOYSTICK_*
# - Rosetta DX12 (bo7-kronos.sh, mw19.sh) and battlenet.sh winemac.so/ntdll.so sync
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-"$root/kit"}
[ -f "$kit/launch.sh" ] || { echo "Missing $kit/launch.sh" >&2; exit 1; }

for _sc in "$kit/launch.sh" "$kit/bo3-modtools.sh" "$kit/tools/configure-ds4.sh" \
           "$kit/tools/rosetta-hot-pages.sh" "$kit/tools/steam-games.sh" "$kit/tools/dx-redist.sh" \
           "$kit/bo7-kronos.sh" "$kit/mw19.sh" "$kit/battlenet.sh" "$kit/steam.sh" "$kit/setup-prefix.sh"; do
  bash -n "$_sc"
done

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# --- Build isolated sandbox for launch.sh -------------------------------------
sb="$tmp/sb"
sb_kit="$sb/kit"
sb_home="$sb/home"
sb_bin="$sb/bin"
mkdir -p "$sb_kit/tools" "$sb_kit/payload/i386-windows" "$sb_kit/payload/dxvk64" "$sb_kit/payload/steam/mods" \
  "$sb_home/engine/bin" "$sb_home/engine/lib/wine/x86_64-unix" "$sb_home/engine/lib/wine/i386-windows" \
  "$sb_home/mods/iwpad/files/classic" \
  "$sb_home/prefix/drive_c/windows/syswow64" \
  "$sb_home/prefix/drive_c/users/crossover/AppData/Local/Plutonium/bin" \
  "$sb_home/prefix/drive_c/users/crossover/AppData/Local/Plutonium/storage/t4/players/profiles/\$\$\$" \
  "$sb_home/prefix/drive_c/users/crossover/AppData/Local/Plutonium/storage/t5/players" \
  "$sb_home/prefix/drive_c/users/crossover/AppData/Local/Plutonium/storage/t6/players" \
  "$sb_home/prefix/drive_c/users/crossover/AppData/Local/Plutonium/storage/iw5/players" \
  "$sb_home/prefix-steam/drive_c/windows/syswow64" \
  "$sb_home/prefix-steam/drive_c/windows/system32" \
  "$sb_home/prefix-steam/drive_c/Program Files (x86)/Steam/logs" \
  "$sb_home/prefix-steam/drive_c/users/crossover/AppData/Local/Activision/CoDWaW/players/profiles/Player" \
  "$sb_home/logs" "$sb_home/cache" "$sb_bin" "$sb/tmp"

cp "$kit/launch.sh" "$sb_kit/"
for sc in configure-ds4 rosetta-hot-pages sync-dxmt steam-games steam-mods steam-session steam-registration; do
  cp "$kit/tools/$sc.sh" "$sb_kit/tools/"
done
cp "$kit/tools/bo2-wine-load.awk" "$sb_kit/tools/"
cp "$kit/payload/i386-windows/dsound.dll" "$sb_kit/payload/i386-windows/dsound.dll"

# Fixture native XAudio DLLs (offline, deterministic SHA-256 verification)
mkdir -p "$sb/dx-fixtures"
printf 'SIL-MOCK-NATIVE-XAUDIO2-0-DLL\n' > "$sb/dx-fixtures/xaudio2_0.dll"
printf 'SIL-MOCK-NATIVE-XAUDIO2-7-DLL\n' > "$sb/dx-fixtures/xaudio2_7.dll"
xa0_sha=$(shasum -a 256 "$sb/dx-fixtures/xaudio2_0.dll" | awk '{print $1}')
xa7_sha=$(shasum -a 256 "$sb/dx-fixtures/xaudio2_7.dll" | awk '{print $1}')

cat > "$sb_kit/tools/dx-redist.sh" <<SH
sil_dx_meta() {
  sil_dx_cab= sil_dx_member= sil_dx_sha=
  case "\$1" in
    xaudio2_0) sil_dx_cab="Mar2008_XAudio_x86.cab"; sil_dx_member="XAudio2_0.dll"; sil_dx_sha="$xa0_sha" ;;
    xaudio2_7) sil_dx_cab="Jun2010_XAudio_x86.cab"; sil_dx_member="XAudio2_7.dll"; sil_dx_sha="$xa7_sha" ;;
    *) return 1 ;;
  esac
}
sil_dx_sha_ok() {
  [ -f "\$1" ] || return 1
  [ "\$(/usr/bin/shasum -a 256 "\$1" 2>/dev/null | awk '{print \$1}')" = "\$2" ]
}
sil_dx_ensure() {
  local key=\$1
  SIL_DX_DLL=
  if [ "\${TEST_DX_FAIL:-0}" = 1 ]; then return 1; fi
  if [ "\${TEST_DX_FAIL_KEY:-}" = "\$key" ]; then return 1; fi
  if [ -f "$sb/dx-fixtures/\$key.dll" ]; then
    SIL_DX_DLL="$sb/dx-fixtures/\$key.dll"
    return 0
  fi
  return 1
}
SH

for sc in migrate dl-progress; do : > "$sb_kit/tools/$sc.sh"; done
printf 'sil_moltenvk_ensure() { return 0; }\n' > "$sb_kit/tools/moltenvk.sh"
printf 'sil_picker_folders() { return 0; }\n' > "$sb_kit/tools/wine-folders.sh"
printf 'sil_winpath() { printf "Z:%%s\\n" "$1"; }\n' > "$sb_kit/tools/winpath.sh"
printf 'use_wine() { :; }\n' > "$sb_kit/tools/game-bundle.sh"
printf 'bo2_share_cache() { return 1; }\nbo2_restore_cache() { return 0; }\n' > "$sb_kit/tools/bo2-cache.sh"
printf 'steam_register_classic() { return 0; }\n' > "$sb_kit/tools/steam-registration.sh"
printf 'steam_ready() { return 0; }\n' > "$sb_kit/tools/steam-session.sh"
cat > "$sb_kit/tools/plutonium-config.py" <<'PY'
#!/usr/bin/env python3
import sys
sys.exit(0)
PY
cat > "$sb_kit/tools/steam-copy.sh" <<'SH'
#!/bin/bash
exit 0
SH
cat > "$sb_kit/tools/displaymode" <<'SH'
#!/bin/bash
case "${1:-}" in
  plan-full) echo "1920 1080 120 1920 1080 120 kept" ;;
  current)   echo "1920 1080 120" ;;
esac
exit 0
SH
cat > "$sb_kit/tools/statecache-merge.py" <<'PY'
#!/usr/bin/env python3
import sys
sys.exit(0)
PY

# Mock game folders
g_waw="$sb/games/waw"
g_bo1="$sb/games/bo1"
g_bo2="$sb/games/bo2"
g_mw3="$sb/games/mw3"
g_mw3_64="$sb/games/mw3-64"
g_mw2="$sb/games/mw2"
g_cod1="$sb/games/cod1"
g_uo="$sb/games/uo"
g_cod2="$sb/games/cod2"
mkdir -p "$g_waw/main" "$g_waw/zone" "$g_bo1/main" "$g_bo1/zone" "$g_bo1/players" \
  "$g_bo2/main" "$g_bo2/zone" "$g_mw3/main" "$g_mw3/zone" "$g_mw3/players2" \
  "$g_mw3_64/main" "$g_mw3_64/zone" "$g_mw3_64/players2" \
  "$g_mw2/main" "$g_mw2/zone" "$g_mw2/players" \
  "$g_cod1/Main" "$g_uo/uo" "$g_cod2/main/players/Player"
: > "$g_waw/CoDWaW.exe"
: > "$g_waw/CoDWaWmp.exe"
: > "$g_waw/main/iw_27.iwd"
: > "$g_bo1/BlackOps.exe"
: > "$g_bo1/BlackOpsMP.exe"
: > "$g_mw3/mss32.dll"
: > "$g_mw3/main/iw_00.iwd"

# Helper: craft a minimal valid PE32/PE32+ header for steam_mod_iwpad_check + file(1)
make_mock_pe() {   # <path> <32|64> <hex_ts> <hex_size_of_image>
  /usr/bin/python3 -I - "$1" "$2" "$3" "$4" <<'PY'
import struct, sys
path, bits, hex_ts, hex_sz = sys.argv[1], int(sys.argv[2]), int(sys.argv[3], 16), int(sys.argv[4], 16)
buf = bytearray(0x200)
buf[0:2] = b"MZ"
pe_off = 0x80
struct.pack_into("<I", buf, 0x3C, pe_off)
buf[pe_off:pe_off+4] = b"PE\x00\x00"
machine = 0x014C if bits == 32 else 0x8664
opt_sz = 0xE0 if bits == 32 else 0xF0
magic = 0x010B if bits == 32 else 0x020B
struct.pack_into("<HHIIIHH", buf, pe_off + 4, machine, 0, hex_ts, 0, 0, opt_sz, 0x0102)
struct.pack_into("<H", buf, pe_off + 24, magic)
struct.pack_into("<I", buf, pe_off + 24 + 56, hex_sz)
with open(path, "wb") as f:
    f.write(buf)
PY
}
make_mock_pe "$g_mw3/iw5sp.exe" 32 4ec2d1a0 2440000
make_mock_pe "$g_mw3_64/iw5sp.exe" 64 6a743a58 44be000
make_mock_pe "$g_mw2/iw4sp.exe" 32 4b7215e1 2150000
make_mock_pe "$g_cod1/CoDSP.exe" 32 40443fda 1467000
make_mock_pe "$g_uo/CoDUOSP.exe" 32 412653f0 452a000
make_mock_pe "$g_cod2/CoD2SP_s.exe" 32 442ca3f7 18cc000

# Offline IW-Pad + pad-mapper + 64-bit DXVK fixtures inside the isolated sandbox
printf 'MOCK-DXVK64-D3D9\n' > "$sb_kit/payload/dxvk64/d3d9.dll"
printf 'MOCK-PAD-MAPPER\n' > "$sb_kit/payload/steam/pad-mapper.exe"
printf 'MOCK-IWPAD32-AUTO\n' > "$sb_kit/payload/steam/iw-pad32-auto.dll"
printf 'MOCK-IWPAD64-AUTO\n' > "$sb_kit/payload/steam/iw-pad64-auto.dll"
printf 'MOCK-IWPAD-AUTO-EXE\n' > "$sb_kit/payload/steam/iw-pad-auto.exe"
: > "$sb_kit/payload/steam/mods/iwpad.files"
for _iwf in iw-pad.dll iw-pad32.dll iw-pad.exe classic/z_iwpad.pk3 classic/zz_iwpad.pk3 classic/zz_iwpad.iwd; do
  printf 'MOCK-IWPAD-%s\n' "$_iwf" > "$sb_home/mods/iwpad/files/$_iwf"
  _iws=$(shasum -a 256 "$sb_home/mods/iwpad/files/$_iwf" | awk '{print $1}')
  _iwz=$(stat -f %z "$sb_home/mods/iwpad/files/$_iwf")
  printf '%s %s %s\n' "$_iws" "$_iwz" "$_iwf" >> "$sb_kit/payload/steam/mods/iwpad.files"
done

cat > "$sb_kit/steam.sh" <<SH
#!/bin/bash
case "\${1:-}" in
  gamedir)
    case "\${2:-}" in
      waw|10090)       echo "$g_waw" ;;
      bo1|42700|42710) echo "$g_bo1" ;;
      *)               exit 1 ;;
    esac ;;
  ready) exit 0 ;;
  state) echo installed ;;
esac
exit 0
SH

# Stub Wine & process tools
reg_log="$sb/reg.log"
argv_log="$sb/argv.log"
pad_log="$sb/pad.log"
iwpad_env_log="$sb/iwpad_env.log"
rhp_env_log="$sb/rhp_env.log"
cat > "$sb_home/engine/bin/wineserver" <<'SH'
#!/bin/bash
exit 0
SH
cat > "$sb_home/engine/lib/wine/x86_64-unix/wine" <<SH
#!/bin/bash
printf 'SIL_ROSETTA_HOT_PAGES=%s X87_JIT_HOT_PAGES=%s ARGS=%s\n' "\${SIL_ROSETTA_HOT_PAGES-<unset>}" "\${X87_JIT_HOT_PAGES-<unset>}" "\$*" >> "$rhp_env_log"
if [ "\${1:-}" = reg ]; then
  printf '%s\n' "\$*" >> "$reg_log"
  exit 0
fi
case "\${1:-}" in
  *pad-mapper.exe)
    printf '%s\n' "\$*" >> "$pad_log"
    exit 0 ;;
  ./iw-pad.exe)
    printf 'IWPAD_EXE=%s\nIWPAD_ICONS=%s\nNOSHIP=%s\n' "\${IWPAD_EXE:-}" "\${IWPAD_ICONS:-}" "\$([ -f noship_create_steam_appid.txt ] && echo 1 || echo 0)" > "$iwpad_env_log"
    case "\${TEST_IWPAD_MODE:-}" in
      installed)
        printf 'IW-Pad loaded\nhooks installed\n' > iw-pad.log ;;
      installed-nopad)
        printf 'IW-Pad loaded\nno XInput pad in any slot or WinMM joystick\nhooks installed\n' > iw-pad.log ;;
      disabled)
        printf 'IW-Pad loaded\nauto-scan MW3 x86 failed\nunsupported game build (0xdeadbeef) controller support disabled\n' > iw-pad.log ;;
      slow)
        printf 'IW-Pad loaded\nwaiting for SteamStub unpack...\n' > iw-pad.log ;;
    esac ;;
esac
printf '%s\n' "\$*" > "$argv_log"
exit 0
SH
cat > "$sb_bin/pgrep" <<'SH'
#!/bin/bash
if [ "${TEST_ACTIVE_WINESERVER:-0}" = 1 ]; then
  case "$*" in *wineserver*) echo 99999; exit 0 ;; esac
fi
exit 1
SH
cat > "$sb_bin/pkill" <<'SH'
#!/bin/bash
exit 0
SH
cat > "$sb_bin/getconf" <<SH
#!/bin/bash
if [ "\${1:-}" = DARWIN_USER_TEMP_DIR ]; then
  printf '%s/\n' "$sb/tmp"
  exit 0
fi
exec /usr/bin/getconf "\$@"
SH
cat > "$sb_bin/ps" <<SH
#!/bin/bash
if [ "\${1:-}" = "-axo" ] && [ "\${2:-}" = "pid=,args=" ]; then
  c=\$(cat "$sb/ps_cnt" 2>/dev/null || echo 0)
  c=\$((c + 1))
  echo "\$c" > "$sb/ps_cnt"
  if [ "\$c" -le "\${TEST_PS_ALIVE:-1}" ]; then
    echo "77777 ./CoDWaW.exe"
    echo "77778 ./CoDWaWmp.exe"
    echo "77779 ./BlackOps.exe"
    echo "77780 ./iw5sp.exe"
    echo "77781 ./iw4sp.exe"
    echo "77782 ./CoDSP.exe"
    echo "77783 ./CoDUOSP.exe"
    echo "77784 ./CoD2SP_s.exe"
  fi
  exit 0
fi
if [ "\${1:-}" = "-o" ] && [ "\${2:-}" = "%cpu=" ]; then
  echo "85.0"
  exit 0
fi
if [ "\${1:-}" = "-o" ] && [ "\${2:-}" = "comm=" ]; then
  echo "CoDWaW.exe"
  exit 0
fi
exit 0
SH

chmod +x "$sb_kit/tools/plutonium-config.py" "$sb_kit/tools/steam-copy.sh" "$sb_kit/tools/displaymode" \
  "$sb_kit/tools/statecache-merge.py" "$sb_kit/steam.sh" \
  "$sb_home/engine/bin/wineserver" "$sb_home/engine/lib/wine/x86_64-unix/wine" "$sb_bin/"*

# Minimal Plutonium launcher binary + Steam console log + WaW AppData profile
: > "$sb_home/prefix/drive_c/users/crossover/AppData/Local/Plutonium/bin/plutonium-launcher-win32.exe"
: > "$sb_home/prefix/drive_c/users/crossover/AppData/Local/Plutonium/bin/plutonium-bootstrapper-win32.exe"
: > "$sb_home/prefix-steam/drive_c/Program Files (x86)/Steam/logs/console_log.txt"
printf 'Player\n' > "$sb_home/prefix-steam/drive_c/users/crossover/AppData/Local/Activision/CoDWaW/players/profiles/active.txt"
: > "$sb_home/.sil-migrated"

reset_hives() {
  printf 'WINE REGISTRY Version 2\n\n[Environment]\n' > "$sb_home/prefix/user.reg"
  printf 'WINE REGISTRY Version 2\n\n[Software\\\\Wine]\n' > "$sb_home/prefix/system.reg"
  printf 'WINE REGISTRY Version 2\n\n[Environment]\n' > "$sb_home/prefix-steam/user.reg"
  printf 'WINE REGISTRY Version 2\n\n[Software\\\\Wine]\n' > "$sb_home/prefix-steam/system.reg"
  rm -f "$sb_home/prefix/drive_c/windows/syswow64/xaudio2_0.dll" \
        "$sb_home/prefix/drive_c/windows/syswow64/xaudio2_7.dll" \
        "$sb_home/prefix-steam/drive_c/windows/syswow64/xaudio2_0.dll" \
        "$sb_home/prefix-steam/drive_c/windows/syswow64/xaudio2_7.dll"
  : > "$reg_log"
  : > "$argv_log"
  : > "$pad_log"
  : > "$iwpad_env_log"
}

# Helper: read a registry value inside a specific Wine v2 hive section
hive_has_kv() {   # <hive> <section_lower_unescaped> <key_lower> <expected_raw_val>
  /usr/bin/python3 -I - "$1" "$2" "$3" "$4" <<'PY'
import sys
path, want_sec, want_key, want_val = sys.argv[1:5]
cur = None
with open(path, "r", encoding="utf-8", errors="replace") as f:
    for raw in f:
        line = raw.rstrip("\r\n")
        if line.startswith("[") and "]" in line:
            cur = line[1:line.rfind("]")].replace("\\\\", "\\").lower()
        elif cur == want_sec and line.startswith('"'):
            k, sep, v = line.partition("=")
            if sep and k.strip('"').lower() == want_key:
                sys.exit(0 if v == want_val else 1)
sys.exit(1)
PY
}

assert_false() {
  if "$@"; then
    echo "Assertion failed (expected failure, got 0): $*" >&2
    exit 1
  fi
}

run_sb() {
  rm -f "$sb/ps_cnt"
  local rc=0
  env -i PATH="$sb_bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$sb" TMPDIR="$sb/tmp" SIL_HOME="$sb_home" \
    GAME_MODE=0 X87=0 DISPLAY_MODE=0 CURSOR_FIX=0 D3D9_MTLD3D=0 RUMBLE_FIX=0 \
    WAW_DIR="$g_waw" OWN_WAW_DIR="$g_waw" BO1_DIR="$g_bo1" BO2_DIR="$g_bo2" IW5_DIR="$g_mw3" \
    "$@" /bin/bash "$sb_kit/launch.sh" "${LAUNCH_ARGS[@]}" >"$sb/out" 2>"$sb/err" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "run_sb failed (rc=$rc) for: ${LAUNCH_ARGS[*]}" >&2
    cat "$sb/out" >&2
    cat "$sb/err" >&2
    return "$rc"
  fi
}

# Verify run_sb genuinely propagates non-zero exit codes (never masked by `if !`)
LAUNCH_ARGS=(invalid-game invalid-mode)
assert_false run_sb >/dev/null 2>&1

boot_dlls='software\wine\appdefaults\plutonium-bootstrapper-win32.exe\dlloverrides'

# --- 1. plutonium:online ensures BOTH xaudio2_7 and xaudio2_0 (and respects WAW_XAUDIO=0) ---
reset_hives
LAUNCH_ARGS=(plutonium online)
run_sb BO1_XAUDIO=1 BO2_XAUDIO=1 WAW_XAUDIO=1
cmp -s "$sb/dx-fixtures/xaudio2_7.dll" "$sb_home/prefix/drive_c/windows/syswow64/xaudio2_7.dll"
cmp -s "$sb/dx-fixtures/xaudio2_0.dll" "$sb_home/prefix/drive_c/windows/syswow64/xaudio2_0.dll"
grep -Fq 'reg add HKCU\Software\Wine\AppDefaults\plutonium-bootstrapper-win32.exe\DllOverrides /v xaudio2_7 /d native /f' "$reg_log"
grep -Fq 'reg add HKCU\Software\Wine\AppDefaults\plutonium-bootstrapper-win32.exe\DllOverrides /v xaudio2_0 /d native /f' "$reg_log"

# WAW_XAUDIO=0 in plutonium:online removes xaudio2_0 while keeping xaudio2_7
reset_hives
LAUNCH_ARGS=(plutonium online)
run_sb BO1_XAUDIO=1 BO2_XAUDIO=1 WAW_XAUDIO=0
cmp -s "$sb/dx-fixtures/xaudio2_7.dll" "$sb_home/prefix/drive_c/windows/syswow64/xaudio2_7.dll"
[ ! -e "$sb_home/prefix/drive_c/windows/syswow64/xaudio2_0.dll" ]
grep -Fq 'reg add HKCU\Software\Wine\AppDefaults\plutonium-bootstrapper-win32.exe\DllOverrides /v xaudio2_7 /d native /f' "$reg_log"
grep -Fq 'reg delete HKCU\Software\Wine\AppDefaults\plutonium-bootstrapper-win32.exe\DllOverrides /v xaudio2_0 /f' "$reg_log"

# plutonium:online cleans stale xaudio2_0 override when xaudio2_0 DLL is unavailable
reset_hives
LAUNCH_ARGS=(plutonium online)
run_sb BO1_XAUDIO=1 WAW_XAUDIO=1 TEST_DX_FAIL_KEY=xaudio2_0
grep -Fq 'reg add HKCU\Software\Wine\AppDefaults\plutonium-bootstrapper-win32.exe\DllOverrides /v xaudio2_7 /d native /f' "$reg_log"
grep -Fq 'reg delete HKCU\Software\Wine\AppDefaults\plutonium-bootstrapper-win32.exe\DllOverrides /v xaudio2_0 /f' "$reg_log"
echo "1. plutonium:online xaudio2_0 + xaudio2_7 tests passed"

# --- 2. Plutonium T4 WAW_XAUDIO=1|0, unavailable fallback, WaW preflight & WAW_PERF_TUNE=0|1 ---
reset_hives
t4_cfg="$sb_home/prefix/drive_c/users/crossover/AppData/Local/Plutonium/storage/t4/players/profiles/\$\$\$/config.cfg"
printf 'seta r_fullscreen "1"\nseta snd_losOcclusion "1"\n' > "$t4_cfg"
rm -f "$sb_home/prefix/drive_c/users/crossover/AppData/Local/Plutonium/storage/t4/players/profiles/\$\$\$"/.sil-*
LAUNCH_ARGS=(waw zombies Player --lan)
run_sb WAW_XAUDIO=1 WAW_PERF_TUNE=1
cmp -s "$sb/dx-fixtures/xaudio2_0.dll" "$sb_home/prefix/drive_c/windows/syswow64/xaudio2_0.dll"
hive_has_kv "$sb_home/prefix/user.reg" "$boot_dlls" "xaudio2_0" '"native"'
grep -Fq 'Siliconium: WaW preflight (mode=plutonium:zombies exe=plutonium-bootstrapper-win32.exe WAW_XAUDIO=1 xaudio2_0=native/verified WAW_PERF_TUNE=1 mod=none)' "$sb_home/logs/waw-zombies.log"
grep -Fxq 'seta snd_losOcclusion "0"' "$t4_cfg"
grep -Fxq 'seta sm_maxLights "1"' "$t4_cfg"

# WAW_PERF_TUNE=0 & WAW_XAUDIO=0 on Plutonium T4
printf 'seta r_fullscreen "1"\nseta snd_losOcclusion "1"\n' > "$t4_cfg"
rm -f "$sb_home/prefix/drive_c/users/crossover/AppData/Local/Plutonium/storage/t4/players/profiles/\$\$\$"/.sil-*
LAUNCH_ARGS=(waw zombies Player --lan)
run_sb WAW_XAUDIO=0 WAW_PERF_TUNE=0
assert_false hive_has_kv "$sb_home/prefix/user.reg" "$boot_dlls" "xaudio2_0" '"native"'
grep -Fq 'Siliconium: WaW preflight (mode=plutonium:zombies exe=plutonium-bootstrapper-win32.exe WAW_XAUDIO=0 xaudio2_0=builtin/disabled WAW_PERF_TUNE=0 mod=none)' "$sb_home/logs/waw-zombies.log"
grep -Fxq 'seta snd_losOcclusion "1"' "$t4_cfg"
assert_false grep -Fq 'sm_maxLights' "$t4_cfg"

# Plutonium T4 unavailable xaudio2_0 clears stale native override and logs builtin/unavailable
reset_hives
printf '\n[Software\\\\Wine\\\\AppDefaults\\\\plutonium-bootstrapper-win32.exe\\\\DllOverrides] 1\n"xaudio2_0"="native"\n' >> "$sb_home/prefix/user.reg"
LAUNCH_ARGS=(waw mp Player --lan)
run_sb WAW_XAUDIO=1 WAW_PERF_TUNE=0 TEST_DX_FAIL=1
assert_false hive_has_kv "$sb_home/prefix/user.reg" "$boot_dlls" "xaudio2_0" '"native"'
grep -Fq 'Siliconium: WaW preflight (mode=plutonium:mp exe=plutonium-bootstrapper-win32.exe WAW_XAUDIO=1 xaudio2_0=builtin/unavailable WAW_PERF_TUNE=0 mod=none)' "$sb_home/logs/waw-mp.log"
echo "2. Plutonium T4 WAW_XAUDIO, WAW_PERF_TUNE, and WaW preflight tests passed"

# --- 3. Non-T4 Plutonium launches (BO1/BO2/MW3) preserve xaudio2_0=native unless WAW_XAUDIO=0 ---
reset_hives
LAUNCH_ARGS=(waw zombies Player --lan)
run_sb WAW_XAUDIO=1
hive_has_kv "$sb_home/prefix/user.reg" "$boot_dlls" "xaudio2_0" '"native"'

# BO1 (t5) preserves xaudio2_0=native AND sets xaudio2_7=native (BO1_XAUDIO=1)
LAUNCH_ARGS=(bo1 zombies Player --lan)
run_sb BO1_XAUDIO=1 WAW_XAUDIO=1
hive_has_kv "$sb_home/prefix/user.reg" "$boot_dlls" "xaudio2_0" '"native"'
hive_has_kv "$sb_home/prefix/user.reg" "$boot_dlls" "xaudio2_7" '"native"'
cmp -s "$sb/dx-fixtures/xaudio2_7.dll" "$sb_home/prefix/drive_c/windows/syswow64/xaudio2_7.dll"

# BO2 (t6) preserves xaudio2_0=native
LAUNCH_ARGS=(bo2 zombies Player --lan)
run_sb BO2_XAUDIO=1 BO2_HW_PROFILE=0 BO2_SCREEN=0 WAW_XAUDIO=1
hive_has_kv "$sb_home/prefix/user.reg" "$boot_dlls" "xaudio2_0" '"native"'
hive_has_kv "$sb_home/prefix/user.reg" "$boot_dlls" "xaudio2_7" '"native"'

# MW3 (iw5) preserves xaudio2_0=native
LAUNCH_ARGS=(iw5 mp Player --lan)
run_sb IW5_GRAPHICS=0 WAW_XAUDIO=1
hive_has_kv "$sb_home/prefix/user.reg" "$boot_dlls" "xaudio2_0" '"native"'

# BO1 with BO1_XAUDIO=0 removes xaudio2_7 while STILL preserving xaudio2_0=native
LAUNCH_ARGS=(bo1 zombies Player --lan)
run_sb BO1_XAUDIO=0 WAW_XAUDIO=1
assert_false hive_has_kv "$sb_home/prefix/user.reg" "$boot_dlls" "xaudio2_7" '"native"'
hive_has_kv "$sb_home/prefix/user.reg" "$boot_dlls" "xaudio2_0" '"native"'

# Non-T4 launch with WAW_XAUDIO=0 DOES remove xaudio2_0=native
LAUNCH_ARGS=(bo1 zombies Player --lan)
run_sb BO1_XAUDIO=1 WAW_XAUDIO=0
hive_has_kv "$sb_home/prefix/user.reg" "$boot_dlls" "xaudio2_7" '"native"'
assert_false hive_has_kv "$sb_home/prefix/user.reg" "$boot_dlls" "xaudio2_0" '"native"'
echo "3. Non-T4 Plutonium preservation of xaudio2_0=native and BO1_XAUDIO tests passed"

# --- 4. Steam WaW (SP/MP) and Own Files WaW (SP): WAW_XAUDIO, WAW_PERF_TUNE, WaW preflight ---
waw_appdata_cfg="$sb_home/prefix-steam/drive_c/users/crossover/AppData/Local/Activision/CoDWaW/players/profiles/Player/config.cfg"
waw_appdata_mp="$sb_home/prefix-steam/drive_c/users/crossover/AppData/Local/Activision/CoDWaW/players/profiles/Player/config_mp.cfg"

# 4a. Steam WaW SP: WAW_XAUDIO=1, WAW_PERF_TUNE=1
reset_hives
rm -rf "$sb_home/cache/steam-waw"
printf 'seta r_fullscreen "1"\nseta snd_losOcclusion "1"\n' > "$waw_appdata_cfg"
printf 'seta r_fullscreen "1"\nseta snd_losOcclusion "1"\n' > "$waw_appdata_mp"
LAUNCH_ARGS=(steam waw-sp)
run_sb WAW_XAUDIO=1 WAW_PERF_TUNE=1 STEAM_MOD_WAW=none
cmp -s "$sb/dx-fixtures/xaudio2_0.dll" "$sb_home/prefix-steam/drive_c/windows/syswow64/xaudio2_0.dll"
hive_has_kv "$sb_home/prefix-steam/user.reg" 'software\wine\appdefaults\codwaw.exe\dlloverrides' "xaudio2_0" '"native"'
grep -Fq 'Siliconium: WaW preflight (mode=steam:sp exe=CoDWaW.exe WAW_XAUDIO=1 xaudio2_0=native/verified WAW_PERF_TUNE=1 mod=none)' "$sb_home/logs/steam-waw-sp.log"
grep -Fq '+set snd_losOcclusion 0' "$argv_log"
tr -d '\r' < "$waw_appdata_cfg" | grep -Fxq 'seta snd_losOcclusion "0"'

# 4b. Steam WaW SP: WAW_XAUDIO=0, WAW_PERF_TUNE=0
rm -rf "$sb_home/cache/steam-waw"
printf 'seta r_fullscreen "1"\nseta snd_losOcclusion "1"\n' > "$waw_appdata_cfg"
printf 'seta r_fullscreen "1"\nseta snd_losOcclusion "1"\n' > "$waw_appdata_mp"
: > "$sb_home/logs/steam-waw-sp.log"
LAUNCH_ARGS=(steam waw-sp)
run_sb WAW_XAUDIO=0 WAW_PERF_TUNE=0 STEAM_MOD_WAW=none
assert_false hive_has_kv "$sb_home/prefix-steam/user.reg" 'software\wine\appdefaults\codwaw.exe\dlloverrides' "xaudio2_0" '"native"'
grep -Fq 'Siliconium: WaW preflight (mode=steam:sp exe=CoDWaW.exe WAW_XAUDIO=0 xaudio2_0=builtin/disabled WAW_PERF_TUNE=0 mod=none)' "$sb_home/logs/steam-waw-sp.log"
assert_false grep -Fq 'snd_losOcclusion' "$argv_log"
tr -d '\r' < "$waw_appdata_cfg" | grep -Fxq 'seta snd_losOcclusion "1"'

# 4c. Steam WaW MP: WAW_XAUDIO=1 -> CoDWaWmp.exe
LAUNCH_ARGS=(steam waw-mp)
run_sb WAW_XAUDIO=1 WAW_PERF_TUNE=1 STEAM_MOD_WAW=none
hive_has_kv "$sb_home/prefix-steam/user.reg" 'software\wine\appdefaults\codwawmp.exe\dlloverrides' "xaudio2_0" '"native"'
grep -Fq 'Siliconium: WaW preflight (mode=steam:mp exe=CoDWaWmp.exe WAW_XAUDIO=1 xaudio2_0=native/verified WAW_PERF_TUNE=1 mod=none)' "$sb_home/logs/steam-waw-mp.log"

# 4d. Own Files WaW SP: WAW_XAUDIO=1|0, WAW_PERF_TUNE=0|1
reset_hives
rm -rf "$sb_home/cache/own-waw"
printf 'seta r_fullscreen "1"\nseta snd_losOcclusion "1"\n' > "$waw_appdata_cfg"
LAUNCH_ARGS=(own waw-sp)
run_sb WAW_XAUDIO=1 WAW_PERF_TUNE=0 OWN_MOD_WAW=none
cmp -s "$sb/dx-fixtures/xaudio2_0.dll" "$sb_home/prefix-steam/drive_c/windows/syswow64/xaudio2_0.dll"
hive_has_kv "$sb_home/prefix-steam/user.reg" 'software\wine\appdefaults\codwaw.exe\dlloverrides' "xaudio2_0" '"native"'
grep -Fq 'Siliconium: WaW preflight (mode=own:sp exe=CoDWaW.exe WAW_XAUDIO=1 xaudio2_0=native/verified WAW_PERF_TUNE=0 mod=none)' "$sb_home/logs/own-waw-sp.log"
assert_false grep -Fq 'snd_losOcclusion' "$argv_log"
tr -d '\r' < "$waw_appdata_cfg" | grep -Fxq 'seta snd_losOcclusion "1"'

: > "$sb_home/logs/own-waw-sp.log"
LAUNCH_ARGS=(own waw-sp)
run_sb WAW_XAUDIO=0 WAW_PERF_TUNE=1 OWN_MOD_WAW=none
assert_false hive_has_kv "$sb_home/prefix-steam/user.reg" 'software\wine\appdefaults\codwaw.exe\dlloverrides' "xaudio2_0" '"native"'
grep -Fq 'Siliconium: WaW preflight (mode=own:sp exe=CoDWaW.exe WAW_XAUDIO=0 xaudio2_0=builtin/disabled WAW_PERF_TUNE=1 mod=none)' "$sb_home/logs/own-waw-sp.log"
grep -Fq '+set snd_losOcclusion 0' "$argv_log"
tr -d '\r' < "$waw_appdata_cfg" | grep -Fxq 'seta snd_losOcclusion "0"'
echo "4. Steam WaW and Own Files WaW audio + preflight + WAW_PERF_TUNE tests passed"

# --- 5. Steam BO1: BO1_XAUDIO=1|0 ---
reset_hives
LAUNCH_ARGS=(steam bo1-sp)
run_sb BO1_XAUDIO=1
cmp -s "$sb/dx-fixtures/xaudio2_7.dll" "$sb_home/prefix-steam/drive_c/windows/syswow64/xaudio2_7.dll"
hive_has_kv "$sb_home/prefix-steam/user.reg" 'software\wine\appdefaults\blackops.exe\dlloverrides' "xaudio2_7" '"native"'

LAUNCH_ARGS=(steam bo1-sp)
run_sb BO1_XAUDIO=0
assert_false hive_has_kv "$sb_home/prefix-steam/user.reg" 'software\wine\appdefaults\blackops.exe\dlloverrides' "xaudio2_7" '"native"'
echo "5. Steam BO1 BO1_XAUDIO=1|0 tests passed"

# --- 6. DSOUND_SSE=1|0 install/restore and unknown-SHA guard ---
(
  ds_tmp="$tmp/dsound"
  engine="$ds_tmp/engine"
  kit_ds="$kit"
  mkdir -p "$engine/lib/wine/i386-windows"
  printf 'STOCK-CROSSOVER-DSOUND-FIXTURE\n' > "$engine/lib/wine/i386-windows/dsound.dll"
  stock_sha=$(shasum -a 256 "$engine/lib/wine/i386-windows/dsound.dll" | awk '{print $1}')

  # Extract install_own_dsound verbatim from kit/launch.sh
  ds_fn=$(awk '/^install_own_dsound\(\)/,/^}/' "$kit/launch.sh")
  [ -n "$ds_fn" ] || { echo "Missing install_own_dsound in kit/launch.sh" >&2; exit 1; }
  kit="$kit_ds"
  eval "$ds_fn"

  # 6a. DSOUND_SSE=1 upgrades known stock SHA and creates .sil-original backup
  DSOUND_SSE=1 install_own_dsound "$stock_sha"
  cmp -s "$kit/payload/i386-windows/dsound.dll" "$engine/lib/wine/i386-windows/dsound.dll"
  [ -f "$engine/lib/wine/i386-windows/dsound.dll.sil-original" ]
  [ "$(cat "$engine/lib/wine/i386-windows/dsound.dll.sil-original")" = "STOCK-CROSSOVER-DSOUND-FIXTURE" ]

  # 6b. DSOUND_SSE=0 restores .sil-original cleanly
  DSOUND_SSE=0 install_own_dsound "$stock_sha"
  cmp -s "$engine/lib/wine/i386-windows/dsound.dll.sil-original" "$engine/lib/wine/i386-windows/dsound.dll"

  # 6c. Re-enabling DSOUND_SSE=1 re-installs patched SSE2 dsound without clobbering .sil-original
  DSOUND_SSE=1 install_own_dsound "$stock_sha"
  cmp -s "$kit/payload/i386-windows/dsound.dll" "$engine/lib/wine/i386-windows/dsound.dll"
  [ "$(cat "$engine/lib/wine/i386-windows/dsound.dll.sil-original")" = "STOCK-CROSSOVER-DSOUND-FIXTURE" ]

  # 6d. Unknown dsound.dll SHA must never be overwritten
  rm -f "$engine/lib/wine/i386-windows/dsound.dll.sil-original"
  printf 'CUSTOM-THIRD-PARTY-DSOUND\n' > "$engine/lib/wine/i386-windows/dsound.dll"
  DSOUND_SSE=1 install_own_dsound "$stock_sha"
  [ "$(cat "$engine/lib/wine/i386-windows/dsound.dll")" = "CUSTOM-THIRD-PARTY-DSOUND" ]
  [ ! -e "$engine/lib/wine/i386-windows/dsound.dll.sil-original" ]
)
# Verify end-to-end launch.sh DSOUND_SSE=0 restore path and pinned stock SHA allowlist
cp "$kit/payload/i386-windows/dsound.dll" "$sb_home/engine/lib/wine/i386-windows/dsound.dll"
printf 'STOCK-DSOUND-BACKUP\n' > "$sb_home/engine/lib/wine/i386-windows/dsound.dll.sil-original"
LAUNCH_ARGS=(waw zombies Player --lan)
run_sb DSOUND_SSE=0 WAW_XAUDIO=1
[ "$(cat "$sb_home/engine/lib/wine/i386-windows/dsound.dll")" = "STOCK-DSOUND-BACKUP" ]
grep -Fq 'c3bd733e6956709dfe8f6ebefd014a42ae862391e7292016de814dd9165258da' "$kit/launch.sh"
# Verify v1.6.1..v1.6.7 ntdll.so and winemac.so digests are allowlisted for automatic engine upgrade
awk '/^install_own_engine_module ntdll\.so/,/Warning: could not install the ntdll update/' "$kit/launch.sh" |
  grep -Fq '8062ae779b0fa10f5913d0cff992ef69bd16243ae1f1c6789bc562147d713ca8'
awk '/^install_own_engine_module ntdll\.so/,/Warning: could not install the ntdll update/' "$kit/launch.sh" |
  grep -Fq '2068ba701d0c64ec4a9a4304103380582487beaa8f6df4f98bee997c75623dfc'
awk '/^install_own_engine_module ntdll\.so/,/Warning: could not install the ntdll update/' "$kit/launch.sh" |
  grep -Fq '1de9e9e85c2733340b94d3414e1272b939e6e16b1ccb2a8820c1529604f976d6'
awk '/^[[:space:]]*mt_sync_module ntdll\.so/,/\|\| true/' "$kit/bo3-modtools.sh" |
  grep -Fq '8062ae779b0fa10f5913d0cff992ef69bd16243ae1f1c6789bc562147d713ca8'
awk '/^[[:space:]]*mt_sync_module ntdll\.so/,/\|\| true/' "$kit/bo3-modtools.sh" |
  grep -Fq '2068ba701d0c64ec4a9a4304103380582487beaa8f6df4f98bee997c75623dfc'
awk '/^[[:space:]]*mt_sync_module ntdll\.so/,/\|\| true/' "$kit/bo3-modtools.sh" |
  grep -Fq '1de9e9e85c2733340b94d3414e1272b939e6e16b1ccb2a8820c1529604f976d6'
awk '/^install_own_engine_module winemac\.so/,/Warning: could not install the Mac window driver update/' "$kit/launch.sh" |
  grep -Fq 'b5d7d9df4d61caf1c1c1f04b22a26b765c6fb4b5ba529f813bb4a1caa087960d'
awk '/^install_own_engine_module winemac\.so/,/Warning: could not install the Mac window driver update/' "$kit/launch.sh" |
  grep -Fq '08e935394e5fa2007ae9be5f44d9c5adeb4ea0a57298f2684cfa33f7bda689dd'
awk '/^install_own_engine_module winemac\.so/,/Warning: could not install the Mac window driver update/' "$kit/launch.sh" |
  grep -Fq 'a966a2aa05ce3560242febe51dab9ca931d5e1f0cb11228ea18231fbdb693bc5'
awk '/^install_own_engine_module winemac\.so/,/Warning: could not install the Mac window driver update/' "$kit/launch.sh" |
  grep -Fq '24312ae4de1846aa71d7d6f0df0ecd02d3f4d1c48bd6bae6e2dfc081f14e93ac'
awk '/^[[:space:]]*mt_sync_module winemac\.so/,/\|\| true/' "$kit/bo3-modtools.sh" |
  grep -Fq 'b5d7d9df4d61caf1c1c1f04b22a26b765c6fb4b5ba529f813bb4a1caa087960d'
awk '/^[[:space:]]*mt_sync_module winemac\.so/,/\|\| true/' "$kit/bo3-modtools.sh" |
  grep -Fq '08e935394e5fa2007ae9be5f44d9c5adeb4ea0a57298f2684cfa33f7bda689dd'
awk '/^[[:space:]]*mt_sync_module winemac\.so/,/\|\| true/' "$kit/bo3-modtools.sh" |
  grep -Fq 'a966a2aa05ce3560242febe51dab9ca931d5e1f0cb11228ea18231fbdb693bc5'
awk '/^[[:space:]]*mt_sync_module winemac\.so/,/\|\| true/' "$kit/bo3-modtools.sh" |
  grep -Fq '24312ae4de1846aa71d7d6f0df0ecd02d3f4d1c48bd6bae6e2dfc081f14e93ac'
grep -Fq 'SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED' "$kit/launch.sh"
grep -Fq 'SIL_WINEMAC_REGULAR_CONHOST' "$kit/launch.sh"
grep -Fq 'SIL_WINEMAC_PRESERVE_HIDE_FOCUS' "$kit/launch.sh"
echo "6. DSOUND_SSE=1|0 install/restore, unknown-SHA guard, and ntdll.so/winemac.so allowlist tests passed"

# --- 7. Universal IW-Pad IWPAD_EXE, noship_create_steam_appid.txt, iwpad_check
#        fallback, controller preflight log, and __CX_UNIX_SDL_JOYSTICK_* ---
# 7a. Own Files MW3 SP (32-bit) + IW-Pad installed: exports IWPAD_EXE, creates
#     and cleans noship_create_steam_appid.txt, no pad-mapper, logs preflight +
#     mirrors __CX_UNIX_SDL_JOYSTICK_* into user.reg, and isolates winetemp-* cleanup.
reset_hives
rm -f "$sb_home/logs/own-mw3-sp.log" "$sb_home/logs/iw-pad-mw3.log"
mkdir -p "$sb/tmp/winetemp-sandbox-stale"
ln -sf /nonexistent/ntdll.so "$sb/tmp/winetemp-sandbox-stale/ntdll.so"
printf 'seta r_fullscreen "1"\n' > "$g_mw3/players2/config.cfg"
LAUNCH_ARGS=(own mw3-sp)
run_sb OWN_MW3_DIR="$g_mw3" OWN_MOD_MW3=iwpad TEST_PS_ALIVE=3 TEST_IWPAD_MODE=installed \
  SIL_IWPAD_POLL_SEC=0 SIL_INPUT_MONITORING=1 SIL_CONTROLLERS="Xbox_Pad(045e:0b12,USB,tcc=0)" \
  IWPAD_ICONS=xbox \
  SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS=1 SDL_JOYSTICK_HIDAPI=1 SDL_JOYSTICK_HIDAPI_PS4=1 \
  SDL_JOYSTICK_HIDAPI_PS5=1 SDL_JOYSTICK_HIDAPI_SWITCH=1
[ ! -e "$sb/tmp/winetemp-sandbox-stale" ]
grep -Fxq 'IWPAD_EXE=iw5sp.exe' "$iwpad_env_log"
grep -Fxq 'IWPAD_ICONS=xbox' "$iwpad_env_log"
grep -Fxq 'NOSHIP=1' "$iwpad_env_log"
[ ! -e "$g_mw3/noship_create_steam_appid.txt" ]
[ ! -s "$pad_log" ]
grep -Fq 'Siliconium: using bundled IW-Pad controller adapter (iw-pad32-auto.dll)' "$sb_home/logs/own-mw3-sp.log"
grep -Fq 'Siliconium: controller preflight (input_mon=1 controllers=Xbox_Pad(045e:0b12,USB,tcc=0) pad=native mod=iwpad)' "$sb_home/logs/own-mw3-sp.log"
[ -s "$sb_home/logs/iw-pad-mw3.log" ]
for _jk in __cx_unix_sdl_joystick_allow_background_events __cx_unix_sdl_joystick_hidapi \
           __cx_unix_sdl_joystick_hidapi_ps4 __cx_unix_sdl_joystick_hidapi_ps5 \
           __cx_unix_sdl_joystick_hidapi_ps3 __cx_unix_sdl_joystick_hidapi_switch \
           __cx_unix_sdl_joystick_hidapi_joy_cons __cx_unix_sdl_joystick_hidapi_combine_joy_cons \
           __cx_unix_sdl_joystick_hidapi_gamecube __cx_unix_sdl_joystick_hidapi_stadia \
           __cx_unix_sdl_joystick_hidapi_luna __cx_unix_sdl_joystick_hidapi_xbox \
           __cx_unix_sil_batch_sdl_sticks; do
  hive_has_kv "$sb_home/prefix-steam/user.reg" 'environment' "$_jk" '"1"'
done
hive_has_kv "$sb_home/prefix-steam/user.reg" 'environment' '__cx_unix_sdl_gamecontroller_use_button_labels' '"0"'
assert_false grep -Fqi '__cx_unix_sdl_joystick_hidapi_ps4_rumble' "$sb_home/prefix-steam/user.reg"
assert_false grep -Fqi '__cx_unix_sdl_joystick_hidapi_ps5_rumble' "$sb_home/prefix-steam/user.reg"

# 7b. Own Files MW3 SP (64-bit Steam build 6a743a58:44be000) + IW-Pad
reset_hives
rm -f "$sb_home/logs/own-mw3-sp.log"
LAUNCH_ARGS=(own mw3-sp)
run_sb OWN_MW3_DIR="$g_mw3_64" OWN_MOD_MW3=iwpad TEST_PS_ALIVE=3 TEST_IWPAD_MODE=installed \
  SIL_IWPAD_POLL_SEC=0
grep -Fxq 'IWPAD_EXE=iw5sp.exe' "$iwpad_env_log"
grep -Fxq 'NOSHIP=1' "$iwpad_env_log"
[ ! -e "$g_mw3_64/noship_create_steam_appid.txt" ]
grep -Fq 'Siliconium: using bundled IW-Pad controller adapter (iw-pad64-auto.dll)' "$sb_home/logs/own-mw3-sp.log"

# 7c. Own Files MW3 SP + IW-Pad runtime disabled (no pre-existing SP KP_INS binds,
#     even when config_mp.cfg DOES have KP_INS) -> pad-mapper uses default PC layout
#     WITHOUT editing config.cfg underneath the game
reset_hives
rm -f "$sb_home/logs/own-mw3-sp.log" "$sb_home/logs/iw-pad-mw3.log"
printf 'seta r_fullscreen "1"\n' > "$g_mw3/players2/config.cfg"
printf 'bind KP_INS "+speed_throw"\n' > "$g_mw3/players2/config_mp.cfg"
LAUNCH_ARGS=(own mw3-sp)
run_sb OWN_MW3_DIR="$g_mw3" OWN_MOD_MW3=iwpad CONTROLLER_MAP=1 TEST_PS_ALIVE=3 TEST_IWPAD_MODE=disabled \
  SIL_IWPAD_POLL_SEC=0
grep -Fq 'pad-mapper.exe 21600' "$pad_log"
assert_false grep -Fq 'pad-mapper.exe 21600 keys' "$pad_log"
assert_false grep -Fq 'KP_INS' "$g_mw3/players2/config.cfg"
grep -Fq 'auto-scan MW3 x86 failed' "$sb_home/logs/own-mw3-sp.log"
grep -Fq 'Using controller mapper (see logs/iw-pad-mw3.log)' "$sb_home/logs/own-mw3-sp.log"
grep -Fq 'auto-scan MW3 x86 failed' "$sb_home/logs/iw-pad-mw3.log"

# 7c2. Own Files MW3 SP + IW-Pad runtime disabled WITH pre-existing SP KP_INS binds ->
#      pad-mapper uses already-loaded `keys` layout without modifying config.cfg
reset_hives
rm -f "$sb_home/logs/own-mw3-sp.log" "$sb_home/logs/iw-pad-mw3.log"
printf 'seta r_fullscreen "1"\nbind KP_INS "+speed_throw"\n' > "$g_mw3/players2/config.cfg"
LAUNCH_ARGS=(own mw3-sp)
run_sb OWN_MW3_DIR="$g_mw3" OWN_MOD_MW3=iwpad CONTROLLER_MAP=1 TEST_PS_ALIVE=3 TEST_IWPAD_MODE=disabled \
  SIL_IWPAD_POLL_SEC=0
grep -Fq 'pad-mapper.exe 21600 keys' "$pad_log"
assert_false grep -Fq 'KP_PGDN' "$g_mw3/players2/config.cfg"
rm -f "$g_mw3/players2/config_mp.cfg"

# 7c3. UO & CoD2 runtime disabled fallback strictly inspects active SP profile only
#      (ignores uoconfig_mp.cfg, inactive CoD2 profiles, and CoD2 config_mp.cfg)
reset_hives
printf 'seta r_fullscreen "1"\n' > "$g_uo/uo/uoconfig.cfg"
printf 'bind KP_INS "+speed"\n' > "$g_uo/uo/uoconfig_mp.cfg"
LAUNCH_ARGS=(own uo-sp)
run_sb OWN_UO_DIR="$g_uo" OWN_MOD_UO=iwpad CONTROLLER_MAP=1 TEST_PS_ALIVE=3 TEST_IWPAD_MODE=disabled \
  SIL_IWPAD_POLL_SEC=0
grep -Fq 'pad-mapper.exe 21600' "$pad_log"
assert_false grep -Fq 'pad-mapper.exe 21600 keys' "$pad_log"
reset_hives
printf 'bind KP_INS "+speed"\n' > "$g_uo/uo/uoconfig.cfg"
LAUNCH_ARGS=(own uo-sp)
run_sb OWN_UO_DIR="$g_uo" OWN_MOD_UO=iwpad CONTROLLER_MAP=1 TEST_PS_ALIVE=3 TEST_IWPAD_MODE=disabled \
  SIL_IWPAD_POLL_SEC=0
grep -Fq 'pad-mapper.exe 21600 keys q3' "$pad_log"
rm -f "$g_uo/uo/uoconfig.cfg" "$g_uo/uo/uoconfig_mp.cfg"

mkdir -p "$g_cod2/main/players/OtherP"
printf 'Player\n' > "$g_cod2/main/players/active.txt"
printf 'seta r_fullscreen "1"\n' > "$g_cod2/main/players/Player/config.cfg"
printf 'bind KP_INS "+speed"\n' > "$g_cod2/main/players/Player/config_mp.cfg"
printf 'bind KP_INS "+speed"\n' > "$g_cod2/main/players/OtherP/config.cfg"
reset_hives
LAUNCH_ARGS=(own cod2-sp)
run_sb OWN_COD2_DIR="$g_cod2" OWN_MOD_COD2=iwpad CONTROLLER_MAP=1 TEST_PS_ALIVE=3 TEST_IWPAD_MODE=disabled \
  SIL_IWPAD_POLL_SEC=0
grep -Fq 'pad-mapper.exe 21600' "$pad_log"
assert_false grep -Fq 'pad-mapper.exe 21600 keys' "$pad_log"
reset_hives
printf 'bind KP_INS "+speed"\n' > "$g_cod2/main/players/Player/config.cfg"
LAUNCH_ARGS=(own cod2-sp)
run_sb OWN_COD2_DIR="$g_cod2" OWN_MOD_COD2=iwpad CONTROLLER_MAP=1 TEST_PS_ALIVE=3 TEST_IWPAD_MODE=disabled \
  SIL_IWPAD_POLL_SEC=0
grep -Fq 'pad-mapper.exe 21600 keys q3' "$pad_log"
rm -f "$g_cod2/main/players/Player/config.cfg" "$g_cod2/main/players/Player/config_mp.cfg"
rm -rf "$g_cod2/main/players/OtherP"

# 7d. Own Files MW3 SP + IW-Pad ambiguous timeout (no iw-pad.log written) ->
#     MUST NOT spawn pad-mapper.exe (prevents double controller input on delayed init)
reset_hives
rm -f "$sb_home/logs/own-mw3-sp.log" "$sb_home/logs/iw-pad-mw3.log"
printf 'seta r_fullscreen "1"\n' > "$g_mw3/players2/config.cfg"
LAUNCH_ARGS=(own mw3-sp)
run_sb OWN_MW3_DIR="$g_mw3" OWN_MOD_MW3=iwpad CONTROLLER_MAP=1 TEST_PS_ALIVE=3 TEST_IWPAD_MODE=timeout \
  SIL_IWPAD_CHECK_LIMIT=1 SIL_IWPAD_POLL_SEC=0
[ ! -s "$pad_log" ]
assert_false grep -Fq 'KP_INS' "$g_mw3/players2/config.cfg"
grep -Fq 'IW-Pad initialization unconfirmed for Modern Warfare 3 (no new iw-pad.log written).' "$sb_home/logs/own-mw3-sp.log"

# 7d2. Own Files MW3 SP + IW-Pad slow init (fresh iw-pad.log without disabled) ->
#      timeout MUST NOT spawn pad-mapper.exe (prevents double controller input)
reset_hives
rm -f "$sb_home/logs/own-mw3-sp.log" "$sb_home/logs/iw-pad-mw3.log"
LAUNCH_ARGS=(own mw3-sp)
run_sb OWN_MW3_DIR="$g_mw3" OWN_MOD_MW3=iwpad CONTROLLER_MAP=1 TEST_PS_ALIVE=3 TEST_IWPAD_MODE=slow \
  SIL_IWPAD_CHECK_LIMIT=1 SIL_IWPAD_POLL_SEC=0
[ ! -s "$pad_log" ]
grep -Fq 'IW-Pad initialization unconfirmed for Modern Warfare 3 (did not reach hooks installed). Check logs/iw-pad-mw3.log' "$sb_home/logs/own-mw3-sp.log"
grep -Fq 'waiting for SteamStub unpack' "$sb_home/logs/iw-pad-mw3.log"

# 7e. Universal IWPAD_EXE + IWPAD_ICONS + iwpad_check confirmed-disabled fallback across MW2, CoD1, UO, CoD2
for _case in "mw2:$g_mw2:iw4sp.exe:1" "cod1:$g_cod1:CoDSP.exe:0" "uo:$g_uo:CoDUOSP.exe:0" "cod2:$g_cod2:CoD2SP_s.exe:0"; do
  IFS=: read -r _cid _cdir _cexe _cnoship <<< "$_case"
  _cup=$(printf '%s' "$_cid" | tr '[:lower:]' '[:upper:]')
  reset_hives
  rm -f "$sb_home/logs/own-${_cid}-sp.log" "$sb_home/logs/iw-pad-${_cid}.log"
  LAUNCH_ARGS=(own "${_cid}-sp")
  run_sb "OWN_${_cup}_DIR=$_cdir" "OWN_MOD_${_cup}=iwpad" CONTROLLER_MAP=1 TEST_PS_ALIVE=3 \
    TEST_IWPAD_MODE=disabled SIL_IWPAD_POLL_SEC=0 IWPAD_ICONS=ps
  grep -Fxq "IWPAD_EXE=$_cexe" "$iwpad_env_log"
  grep -Fxq "IWPAD_ICONS=ps" "$iwpad_env_log"
  grep -Fxq "NOSHIP=$_cnoship" "$iwpad_env_log"
  [ ! -e "$_cdir/noship_create_steam_appid.txt" ]
  grep -Fq 'pad-mapper.exe 21600' "$pad_log"
  assert_false grep -Fq 'pad-mapper.exe 21600 keys' "$pad_log"
  grep -Fq "Using controller mapper (see logs/iw-pad-${_cid}.log)" "$sb_home/logs/own-${_cid}-sp.log"
  [ -s "$sb_home/logs/iw-pad-${_cid}.log" ]
done

# 7f. Swift ControllerDiagnostics.summary BT transport token warning + IW-Pad no-pad hint
reset_hives
rm -f "$sb_home/logs/own-mw3-sp.log"
LAUNCH_ARGS=(own mw3-sp)
run_sb OWN_MW3_DIR="$g_mw3" OWN_MOD_MW3=iwpad TEST_PS_ALIVE=3 TEST_IWPAD_MODE=installed-nopad \
  SIL_IWPAD_POLL_SEC=0 SIL_INPUT_MONITORING=0 SIL_CONTROLLERS="DualSense(054c:0ce6,BT,tcc=1)"
grep -Fq 'Siliconium: controller preflight (input_mon=0 controllers=DualSense(054c:0ce6,BT,tcc=1) pad=native mod=iwpad)' "$sb_home/logs/own-mw3-sp.log"
grep -Fq 'Bluetooth controller detected without macOS Input Monitoring' "$sb_home/logs/own-mw3-sp.log"
grep -Fq 'IW-Pad hooked Modern Warfare 3 but Wine saw no controller while macOS Input Monitoring is off' "$sb_home/logs/own-mw3-sp.log"

# Wired USB controllers with "BT" or "Bluetooth" in product name must never false-positive
for _usb_tok in "8BitDo_Ultimate_BT(2dc8:3106,USB,tcc=0)" "Bluetooth_USB_Dongle(054c:0ba0,USB,tcc=0)"; do
  reset_hives
  rm -f "$sb_home/logs/own-mw3-sp.log"
  LAUNCH_ARGS=(own mw3-sp)
  run_sb OWN_MW3_DIR="$g_mw3" OWN_MOD_MW3=iwpad TEST_PS_ALIVE=3 TEST_IWPAD_MODE=installed \
    SIL_IWPAD_POLL_SEC=0 SIL_INPUT_MONITORING=0 SIL_CONTROLLERS="$_usb_tok"
  grep -Fq "Siliconium: controller preflight (input_mon=0 controllers=$_usb_tok pad=native mod=iwpad)" "$sb_home/logs/own-mw3-sp.log"
  assert_false grep -Fq 'Bluetooth controller detected without macOS Input Monitoring' "$sb_home/logs/own-mw3-sp.log"
done

# 7g. plutonium:online mirrors universal SDL2 + SIL_BATCH_SDL_STICKS via
#     configure_ds4_cx_env + SIL_WINEMAC_* opt-outs, upgrades allowlisted
#     ntdll.so/winemac.so when idle (and skips when wineserver is active),
#     and Plutonium logs preflight
reset_hives
LAUNCH_ARGS=(plutonium online)
run_sb SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED=1 SIL_WINEMAC_REGULAR_CONHOST=1 SIL_WINEMAC_PRESERVE_HIDE_FOCUS=0
grep -Fq 'reg add HKCU\Environment /v __CX_UNIX_SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED /d 1 /f' "$reg_log"
grep -Fq 'reg add HKCU\Environment /v __CX_UNIX_SIL_WINEMAC_REGULAR_CONHOST /d 1 /f' "$reg_log"
grep -Fq 'reg add HKCU\Environment /v __CX_UNIX_SIL_WINEMAC_PRESERVE_HIDE_FOCUS /d 0 /f' "$reg_log"
for _jk in __cx_unix_sdl_joystick_allow_background_events __cx_unix_sdl_joystick_hidapi \
           __cx_unix_sdl_joystick_hidapi_ps4 __cx_unix_sdl_joystick_hidapi_ps5 \
           __cx_unix_sdl_joystick_hidapi_ps3 __cx_unix_sdl_joystick_hidapi_switch \
           __cx_unix_sdl_joystick_hidapi_joy_cons __cx_unix_sdl_joystick_hidapi_combine_joy_cons \
           __cx_unix_sdl_joystick_hidapi_gamecube __cx_unix_sdl_joystick_hidapi_stadia \
           __cx_unix_sdl_joystick_hidapi_luna __cx_unix_sdl_joystick_hidapi_xbox \
           __cx_unix_sil_batch_sdl_sticks; do
  hive_has_kv "$sb_home/prefix/user.reg" 'environment' "$_jk" '"1"'
done
hive_has_kv "$sb_home/prefix/user.reg" 'environment' '__cx_unix_sdl_gamecontroller_use_button_labels' '"0"'
assert_false grep -Fqi '__cx_unix_sdl_joystick_hidapi_ps4_rumble' "$sb_home/prefix/user.reg"
assert_false grep -Fqi '__cx_unix_sdl_joystick_hidapi_ps5_rumble' "$sb_home/prefix/user.reg"
# Explicit SIL_PS4_BT_RUMBLE=0 / SIL_PS5_BT_RUMBLE=1 write __CX_UNIX_* keys, and subsequent default run prunes them
LAUNCH_ARGS=(plutonium online)
run_sb SIL_PS4_BT_RUMBLE=0 SIL_PS5_BT_RUMBLE=1
hive_has_kv "$sb_home/prefix/user.reg" 'environment' '__cx_unix_sdl_joystick_hidapi_ps4_rumble' '"0"'
hive_has_kv "$sb_home/prefix/user.reg" 'environment' '__cx_unix_sdl_joystick_hidapi_ps5_rumble' '"1"'
LAUNCH_ARGS=(plutonium online)
run_sb
assert_false grep -Fqi '__cx_unix_sdl_joystick_hidapi_ps4_rumble' "$sb_home/prefix/user.reg"
assert_false grep -Fqi '__cx_unix_sdl_joystick_hidapi_ps5_rumble' "$sb_home/prefix/user.reg"
# Explicit SDL_JOYSTICK_HIDAPI=0 removes per-device HIDAPI __CX_UNIX_* keys cleanly
reset_hives
LAUNCH_ARGS=(plutonium online)
run_sb SDL_JOYSTICK_HIDAPI=0
hive_has_kv "$sb_home/prefix/user.reg" 'environment' '__cx_unix_sdl_joystick_hidapi' '"0"'
assert_false hive_has_kv "$sb_home/prefix/user.reg" 'environment' '__cx_unix_sdl_joystick_hidapi_ps4' '"1"'

# When SIL_WINEMAC_* are unset on plutonium:online, stale HKCU\Environment keys are deleted
reset_hives
LAUNCH_ARGS=(plutonium online)
run_sb
grep -Fq 'reg delete HKCU\Environment /v __CX_UNIX_SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED /f' "$reg_log"
grep -Fq 'reg delete HKCU\Environment /v __CX_UNIX_SIL_WINEMAC_REGULAR_CONHOST /f' "$reg_log"
grep -Fq 'reg delete HKCU\Environment /v __CX_UNIX_SIL_WINEMAC_PRESERVE_HIDE_FOCUS /f' "$reg_log"

# plutonium:online upgrades allowlisted winemac.so/ntdll.so when idle and skips when wineserver is active
(
  pl_eng_kit="$sb_kit/payload/x86_64-unix"
  mkdir -p "$pl_eng_kit"
  cp "$kit/payload/x86_64-unix/winemac.so" "$pl_eng_kit/winemac.so"
  cp "$kit/payload/x86_64-unix/ntdll.so" "$pl_eng_kit/ntdll.so"
  printf 'base=own 0.2.3\n' > "$sb_home/engine/siliconium.version"
  # Craft deterministic fixture allowlist entries appended to sandbox launch.sh
  printf 'OLD-PL-WINEMAC\n' > "$sb/old-pl-winemac.so"
  printf 'OLD-PL-NTDLL\n'   > "$sb/old-pl-ntdll.so"
  pl_wm_sha=$(shasum -a 256 "$sb/old-pl-winemac.so" | awk '{print $1}')
  pl_nt_sha=$(shasum -a 256 "$sb/old-pl-ntdll.so"   | awk '{print $1}')
  /usr/bin/python3 -I - "$sb_kit/launch.sh" "$pl_wm_sha" "$pl_nt_sha" <<'PY'
import pathlib, sys
p, wm, nt = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
t = p.read_text(encoding="utf-8")
t = t.replace("install_own_engine_module winemac.so \\\n", f"install_own_engine_module winemac.so \\\n  {wm} \\\n", 1)
t = t.replace("install_own_engine_module ntdll.so \\\n", f"install_own_engine_module ntdll.so \\\n  {nt} \\\n", 1)
p.write_text(t, encoding="utf-8")
PY
  # Active wineserver -> must NOT replace running modules
  cp "$sb/old-pl-winemac.so" "$sb_home/engine/lib/wine/x86_64-unix/winemac.so"
  cp "$sb/old-pl-ntdll.so"   "$sb_home/engine/lib/wine/x86_64-unix/ntdll.so"
  rm -f "$sb_home/engine/lib/wine/x86_64-unix/winemac.so.sil-original" "$sb_home/engine/lib/wine/x86_64-unix/ntdll.so.sil-original"
  LAUNCH_ARGS=(plutonium online)
  run_sb TEST_ACTIVE_WINESERVER=1
  cmp -s "$sb/old-pl-winemac.so" "$sb_home/engine/lib/wine/x86_64-unix/winemac.so"
  cmp -s "$sb/old-pl-ntdll.so"   "$sb_home/engine/lib/wine/x86_64-unix/ntdll.so"
  # Idle (no wineserver) -> upgrades both modules cleanly and preserves .sil-original
  LAUNCH_ARGS=(plutonium online)
  run_sb TEST_ACTIVE_WINESERVER=0
  cmp -s "$pl_eng_kit/winemac.so" "$sb_home/engine/lib/wine/x86_64-unix/winemac.so"
  cmp -s "$pl_eng_kit/ntdll.so"   "$sb_home/engine/lib/wine/x86_64-unix/ntdll.so"
  cmp -s "$sb/old-pl-winemac.so"  "$sb_home/engine/lib/wine/x86_64-unix/winemac.so.sil-original"
  cmp -s "$sb/old-pl-ntdll.so"    "$sb_home/engine/lib/wine/x86_64-unix/ntdll.so.sil-original"
  # Restore clean launch.sh & remove engine version/modules so subsequent groups stay isolated
  cp "$kit/launch.sh" "$sb_kit/launch.sh"
  rm -f "$sb_home/engine/siliconium.version" "$sb_home/engine/lib/wine/x86_64-unix/"*.so*
)

# 7h. dx-redist.sh per-launch download failure cache avoids repeated network retries
#     while still allowing local cached/prefix lookup for subsequent DLLs
(
  dx_tmp="$tmp/dx-cache-test"
  home="$dx_tmp/home"
  mkdir -p "$home/prefix" "$home/prefix-steam/drive_c/windows/syswow64" "$home/cache"
  . "$kit/tools/dx-redist.sh"
  SIL_DX_REDIST_URL="file:///nonexistent/directx_Jun2010_redist.exe"
  assert_false sil_dx_ensure xaudio2_7 >"$dx_tmp/out1" 2>&1
  [ "$SIL_DX_REDIST_DOWNLOAD_FAILED" = 1 ]
  grep -Fq 'Downloading DirectX June 2010 runtime from Microsoft' "$dx_tmp/out1"
  # Second failed lookup must NOT retry download
  assert_false sil_dx_ensure xaudio2_0 >"$dx_tmp/out2" 2>&1
  assert_false grep -Fq 'Downloading DirectX June 2010 runtime' "$dx_tmp/out2"
  # Local verified lookup still succeeds even after SIL_DX_REDIST_DOWNLOAD_FAILED=1
  printf 'LOCAL-VERIFIED-XA0\n' > "$home/prefix/xaudio2_0.native.dll"
  local_sha=$(/usr/bin/shasum -a 256 "$home/prefix/xaudio2_0.native.dll" | awk '{print $1}')
  sil_dx_meta() {
    sil_dx_cab="Mar2008_XAudio_x86.cab"
    sil_dx_member="XAudio2_0.dll"
    sil_dx_sha="$local_sha"
  }
  sil_dx_ensure xaudio2_0
  cmp -s "$home/prefix/xaudio2_0.native.dll" "$SIL_DX_DLL"
)

LAUNCH_ARGS=(iw5 mp Player --lan)
run_sb IW5_GRAPHICS=0 SIL_INPUT_MONITORING=1 SIL_CONTROLLERS="DualSense(054c:0ce6,USB,tcc=0)"
grep -Fq 'Siliconium: controller preflight (input_mon=1 controllers=DualSense(054c:0ce6,USB,tcc=0) pad=native mod=none)' "$sb_home/logs/iw5-mp.log"
echo "7. Universal IW-Pad IWPAD_EXE, fallback, controller preflight, and __CX_UNIX_SDL_JOYSTICK_* tests passed"

# --- 8. Rosetta DX12 (bo7-kronos.sh, mw19.sh) & battlenet.sh winemac.so/ntdll.so sync ---
(
  sync_tmp="$tmp/engine-sync"
  sync_kit="$sync_tmp/kit"
  mkdir -p "$sync_kit/payload/x86_64-unix"
  printf 'PATCHED-WINEMAC-SO-FIXTURE\n' > "$sync_kit/payload/x86_64-unix/winemac.so"
  printf 'PATCHED-NTDLL-SO-FIXTURE\n'   > "$sync_kit/payload/x86_64-unix/ntdll.so"
  printf 'OLD-ALLOWLISTED-WINEMAC\n'    > "$sync_tmp/old-winemac.so"
  printf 'OLD-ALLOWLISTED-NTDLL\n'      > "$sync_tmp/old-ntdll.so"
  wm_old_sha=$(shasum -a 256 "$sync_tmp/old-winemac.so" | awk '{print $1}')
  nt_old_sha=$(shasum -a 256 "$sync_tmp/old-ntdll.so"   | awk '{print $1}')
  cat > "$sync_kit/launch.sh" <<SH
install_own_engine_module winemac.so \\
  $wm_old_sha || true
install_own_engine_module ntdll.so \\
  $nt_old_sha || true
SH

  # Stub codesign on PATH so fixture text files test copy/backup/mv logic faithfully
  sync_bin="$sync_tmp/bin"
  mkdir -p "$sync_bin"
  printf '#!/bin/bash\nexit 0\n' > "$sync_bin/codesign"
  chmod +x "$sync_bin/codesign"

  for _entry in "bo7-kronos.sh:bo7_sync_own_engine_module:2" \
                "mw19.sh:mw19_sync_own_engine_module:2" \
                "battlenet.sh:bnet_sync_own_engine_module:1" \
                "steam.sh:steam_sync_own_engine_module:1"; do
    IFS=: read -r _sc _fn _arity <<< "$_entry"
    _body=$(awk -v f="$_fn" '$0 ~ ("^" f "\\(\\)") { p=1 } p { print; if (/^}/) exit }' "$kit/$_sc")
    [ -n "$_body" ] || { echo "Missing $_fn in $kit/$_sc" >&2; exit 1; }
    (
      PATH="$sync_bin:/usr/bin:/bin"
      kit="$sync_kit"
      eval "$_body"
      eng="$sync_tmp/eng-$_fn"
      mkdir -p "$eng/lib/wine/x86_64-unix"
      printf 'base=own 0.2.3\n' > "$eng/siliconium.version"
      cp "$sync_tmp/old-winemac.so" "$eng/lib/wine/x86_64-unix/winemac.so"
      cp "$sync_tmp/old-ntdll.so"   "$eng/lib/wine/x86_64-unix/ntdll.so"
      engine="$eng"

      # 8a. Allowlisted modules upgrade cleanly + create .sil-original backups
      for _m in winemac.so ntdll.so; do
        if [ "$_arity" = 2 ]; then "$_fn" "$eng" "$_m"; else "$_fn" "$_m"; fi
        cmp -s "$sync_kit/payload/x86_64-unix/$_m" "$eng/lib/wine/x86_64-unix/$_m"
        [ -f "$eng/lib/wine/x86_64-unix/$_m.sil-original" ]
      done
      cmp -s "$sync_tmp/old-winemac.so" "$eng/lib/wine/x86_64-unix/winemac.so.sil-original"
      cmp -s "$sync_tmp/old-ntdll.so"   "$eng/lib/wine/x86_64-unix/ntdll.so.sil-original"

      # 8b. Second run is idempotent and preserves .sil-original
      for _m in winemac.so ntdll.so; do
        if [ "$_arity" = 2 ]; then "$_fn" "$eng" "$_m"; else "$_fn" "$_m"; fi
      done
      cmp -s "$sync_tmp/old-winemac.so" "$eng/lib/wine/x86_64-unix/winemac.so.sil-original"

      # 8c. Unknown SHA must never be overwritten
      rm -f "$eng/lib/wine/x86_64-unix/winemac.so.sil-original"
      printf 'CUSTOM-UNKNOWN-WINEMAC\n' > "$eng/lib/wine/x86_64-unix/winemac.so"
      if [ "$_arity" = 2 ]; then "$_fn" "$eng" winemac.so; else "$_fn" winemac.so; fi
      [ "$(cat "$eng/lib/wine/x86_64-unix/winemac.so")" = "CUSTOM-UNKNOWN-WINEMAC" ]
      [ ! -e "$eng/lib/wine/x86_64-unix/winemac.so.sil-original" ]

      # 8d. Non-'base=own 0.2.3' engine must never be modified
      printf 'base=custom 9.9.9\n' > "$eng/siliconium.version"
      cp "$sync_tmp/old-winemac.so" "$eng/lib/wine/x86_64-unix/winemac.so"
      if [ "$_arity" = 2 ]; then "$_fn" "$eng" winemac.so; else "$_fn" winemac.so; fi
      cmp -s "$sync_tmp/old-winemac.so" "$eng/lib/wine/x86_64-unix/winemac.so"
    )
  done
)
# Verify call-site wiring before sil_native_prepare / bnet_use_engine and zero python3 in bo7-kronos.sh
awk '/^bo7_ensure_native_engine\(\)/,/^}/' "$kit/bo7-kronos.sh" | grep -Fq 'bo7_sync_own_engine_module "$base" winemac.so'
awk '/^bo7_ensure_native_engine\(\)/,/^}/' "$kit/bo7-kronos.sh" | grep -Fq 'bo7_sync_own_engine_module "$base" ntdll.so'
awk '/^mw19_ensure_engine\(\)/,/^}/' "$kit/mw19.sh" | grep -Fq 'mw19_sync_own_engine_module "$base" winemac.so'
awk '/^mw19_ensure_engine\(\)/,/^}/' "$kit/mw19.sh" | grep -Fq 'mw19_sync_own_engine_module "$base" ntdll.so'
awk '/setup\|open\|download\|start\|launch\)/,/esac/' "$kit/battlenet.sh" | grep -Fq 'bnet_sync_own_engine_module winemac.so'
awk '/setup\|open\|download\|start\|launch\)/,/esac/' "$kit/battlenet.sh" | grep -Fq 'bnet_sync_own_engine_module ntdll.so'
awk '/setup\|open\|open-console\|console\|quit\|logout/,/esac/' "$kit/steam.sh" | grep -Fq 'steam_sync_own_engine_module winemac.so'
awk '/setup\|open\|open-console\|console\|quit\|logout/,/esac/' "$kit/steam.sh" | grep -Fq 'steam_sync_own_engine_module ntdll.so'
assert_false grep -Fq 'python3' <(awk '/^bo7_sync_own_engine_module\(\)/,/^}/' "$kit/bo7-kronos.sh")
echo "8. Rosetta DX12 (bo7-kronos.sh, mw19.sh), battlenet.sh, and steam.sh winemac.so/ntdll.so sync tests passed"

# --- 9. Rosetta 2 hot-pages macOS-version & title scoping ---------------------
(
  # 9a. Helper policy matrix across macOS 15 (Sequoia) vs macOS 26/27+ and overrides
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
  [ "$(run_rhp SIL_MACOS_MAJOR=15 TEST_SCOPES="plutonium")" = "SIL=0 X87=<unset>" ]
  [ "$(run_rhp SIL_MACOS_MAJOR=15 TEST_SCOPES="other")" = "SIL=0 X87=<unset>" ]
  [ "$(run_rhp SIL_MACOS_MAJOR=26 TEST_SCOPES="plutonium")" = "SIL=1 X87=<unset>" ]
  [ "$(run_rhp SIL_MACOS_MAJOR=27 TEST_SCOPES="plutonium")" = "SIL=1 X87=<unset>" ]
  [ "$(run_rhp SIL_MACOS_MAJOR=27 TEST_SCOPES="other")" = "SIL=0 X87=<unset>" ]
  # Re-resolving other -> plutonium must not mistake policy default 0 for user override
  [ "$(run_rhp SIL_MACOS_MAJOR=27 TEST_SCOPES="other plutonium")" = "SIL=1 X87=<unset>" ]
  # Explicit user overrides always win (env and settings.conf)
  [ "$(run_rhp SIL_MACOS_MAJOR=27 SIL_ROSETTA_HOT_PAGES=0 TEST_SCOPES="plutonium")" = "SIL=0 X87=<unset>" ]
  [ "$(run_rhp SIL_MACOS_MAJOR=15 SIL_ROSETTA_HOT_PAGES=1 TEST_SCOPES="plutonium")" = "SIL=1 X87=<unset>" ]
  [ "$(run_rhp SIL_MACOS_MAJOR=15 X87_JIT_HOT_PAGES=2048 TEST_SCOPES="plutonium")" = "SIL=<unset> X87=2048" ]
  [ "$(run_rhp SIL_MACOS_MAJOR=27 X87_JIT_HOT_PAGES=0 TEST_SCOPES="plutonium")" = "SIL=<unset> X87=0" ]
  rhp_conf="$tmp/rhp-settings.conf"
  printf 'SIL_ROSETTA_HOT_PAGES=1 # explicit test\n' > "$rhp_conf"
  [ "$(run_rhp SIL_MACOS_MAJOR=15 TEST_CONF="$rhp_conf" TEST_SCOPES="other")" = "SIL=1 X87=<unset>" ]
  [ "$(run_rhp SIL_MACOS_MAJOR=15 SIL_ROSETTA_HOT_PAGES=0 TEST_CONF="$rhp_conf" TEST_SCOPES="other")" = "SIL=0 X87=<unset>" ]

  # 9b. End-to-end sandboxed launch.sh checks across macOS 15 vs 27 and Plutonium vs Steam vs prewarm
  : > "$rhp_env_log"
  LAUNCH_ARGS=(plutonium online)
  run_sb SIL_MACOS_MAJOR=15
  [ -s "$rhp_env_log" ]
  assert_false grep -vq '^SIL_ROSETTA_HOT_PAGES=0 ' "$rhp_env_log"
  grep -Fq 'reg add HKCU\Environment /v __CX_UNIX_SIL_ROSETTA_HOT_PAGES /d 0 /f' "$reg_log"

  : > "$rhp_env_log"
  LAUNCH_ARGS=(plutonium online)
  run_sb SIL_MACOS_MAJOR=27
  [ -s "$rhp_env_log" ]
  assert_false grep -vq '^SIL_ROSETTA_HOT_PAGES=1 ' "$rhp_env_log"
  grep -Fq 'reg add HKCU\Environment /v __CX_UNIX_SIL_ROSETTA_HOT_PAGES /d 1 /f' "$reg_log"

  : > "$rhp_env_log"
  LAUNCH_ARGS=(bo2 zombies Player --lan)
  run_sb SIL_MACOS_MAJOR=15
  [ -s "$rhp_env_log" ]
  assert_false grep -vq '^SIL_ROSETTA_HOT_PAGES=0 ' "$rhp_env_log"
  grep -Fq '"__CX_UNIX_SIL_ROSETTA_HOT_PAGES"="0"' "$sb_home/prefix/user.reg"

  : > "$rhp_env_log"
  LAUNCH_ARGS=(bo2 zombies Player --lan)
  run_sb SIL_MACOS_MAJOR=27
  [ -s "$rhp_env_log" ]
  assert_false grep -vq '^SIL_ROSETTA_HOT_PAGES=1 ' "$rhp_env_log"
  grep -Fq '"__CX_UNIX_SIL_ROSETTA_HOT_PAGES"="1"' "$sb_home/prefix/user.reg"

  : > "$rhp_env_log"
  LAUNCH_ARGS=(steam bo1-sp)
  run_sb SIL_MACOS_MAJOR=27
  [ -s "$rhp_env_log" ]
  assert_false grep -vq '^SIL_ROSETTA_HOT_PAGES=0 ' "$rhp_env_log"
  grep -Fq '"__CX_UNIX_SIL_ROSETTA_HOT_PAGES"="0"' "$sb_home/prefix-steam/user.reg"

  : > "$rhp_env_log"
  LAUNCH_ARGS=(prewarm)
  run_sb SIL_MACOS_MAJOR=27
  [ -s "$rhp_env_log" ]
  assert_false grep -vq '^SIL_ROSETTA_HOT_PAGES=0 ' "$rhp_env_log"

  : > "$rhp_env_log"
  LAUNCH_ARGS=(bo2 zombies Player --lan)
  run_sb SIL_MACOS_MAJOR=15 SIL_ROSETTA_HOT_PAGES=1
  [ -s "$rhp_env_log" ]
  assert_false grep -vq '^SIL_ROSETTA_HOT_PAGES=1 ' "$rhp_env_log"

  # 9c. Verify helper wiring across standalone classic Wine scripts
  for _rhp_sc in "$kit/steam.sh" "$kit/bo3-modtools.sh" "$kit/battlenet.sh" "$kit/setup-prefix.sh"; do
    grep -Fq 'rosetta-hot-pages.sh' "$_rhp_sc"
    grep -Fq 'sil_rosetta_hot_pages_resolve' "$_rhp_sc"
  done

  # 9d. Verify x87-bundle is staged into $engine/bin (never AppTranslocation $kit path in user.reg)
  mkdir -p "$sb_kit/payload/x87"
  cp -p "$kit/payload/x87/x87-bundle" "$sb_kit/payload/x87/x87-bundle"
  printf '#!/bin/sh\nexit 0\n' > "$sb_home/engine/bin/x87sidecar"
  chmod +x "$sb_home/engine/bin/x87sidecar"
  rm -f "$sb_home/engine/bin/x87-bundle"
  LAUNCH_ARGS=(bo2 zombies Player --lan)
  run_sb SIL_MACOS_MAJOR=27 X87=1 WINELOADER="$sb_home/engine/lib/wine/x86_64-unix/wine"
  [ -x "$sb_home/engine/bin/x87-bundle" ]
  cmp -s "$kit/payload/x87/x87-bundle" "$sb_home/engine/bin/x87-bundle"
  grep -Fq "\"X87_SIDECAR_PATH\"=\"$sb_home/engine/bin/x87-bundle\"" "$sb_home/prefix/user.reg"
  rm -f "$sb_home/engine/bin/x87sidecar" "$sb_home/engine/bin/x87-bundle"
)
echo "9. Rosetta 2 hot-pages macOS version & title scoping tests passed"

echo "All classic audio tests passed"
