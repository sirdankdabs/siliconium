#!/bin/bash
# Behavioral & binary tests for Black Ops III external CoreAudio output routing:
# - settings.conf UID preservation (#, spaces, ":", ",", "=", quotes, backslashes)
# - BO3 Steam (steam bo3-sp): Auto + Pinned (via settings.conf & env), __CX_UNIX_*
#   registry mirroring, and stale DefaultOutput/DefaultVoiceOutput cleanup
# - BO3 EZZ / BOIII (boiii play): Auto + Pinned, __CX_UNIX_* mirroring, stale pin cleanup
# - BO3 Mod Tools (bo3-modtools.sh start): UID-safe settings.conf parsing, env export,
#   UTF-16LE regedit import (__CX_UNIX_* + DefaultOutput/DefaultVoiceOutput deletion)
# - Non-BO3 isolation: Steam (bo1-sp), Plutonium play (bo1 zombies), and plutonium:online
#   clear stale BO3 __CX_UNIX_SIL_AUDIO_* keys and never inherit BO3-pinned outputs
# - winecoreaudio.so binary strings, imports, and allowlist parity
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-"$root/kit"}

bash -n "$kit/launch.sh"
bash -n "$kit/bo3-modtools.sh"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/sil-bo3-audio.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# --- 1. Binary strings, imports, and allowlist parity for winecoreaudio.so ----
ca_bin="$kit/payload/x86_64-unix/winecoreaudio.so"
[ -f "$ca_bin" ] || { echo "FAIL: missing $ca_bin" >&2; exit 1; }
for needle in \
  SIL_COREAUDIO_HAL_PERIOD \
  SIL_AUDIO_OUTPUT_UID \
  SIL_AUDIO_FOLLOW_DEFAULT \
  "Couldn't set HAL channel map"; do
  LC_ALL=C grep -aFq "$needle" "$ca_bin" || { echo "FAIL: winecoreaudio.so missing '$needle'" >&2; exit 1; }
done
ca_undef=$(nm -u "$ca_bin")
for imp in _AudioUnitGetPropertyInfo _AudioUnitGetProperty _AudioUnitSetProperty _AudioObjectGetPropertyData; do
  grep -Fq "$imp" <<< "$ca_undef" || { echo "FAIL: winecoreaudio.so missing import $imp" >&2; exit 1; }
done
prev_sha="01261c3e94eb9e0de78aaeca4b1704e7f31e4887a9201c550fcb523f3ce1f2e0"
awk '/^install_own_engine_module winecoreaudio\.so/,/Warning: could not install the audio driver update/' "$kit/launch.sh" |
  grep -Fq "$prev_sha" || { echo "FAIL: kit/launch.sh missing previous winecoreaudio.so SHA-256 $prev_sha" >&2; exit 1; }
awk '/^[[:space:]]*mt_sync_module winecoreaudio\.so/,/\|\| true/' "$kit/bo3-modtools.sh" |
  grep -Fq "$prev_sha" || { echo "FAIL: kit/bo3-modtools.sh missing previous winecoreaudio.so SHA-256 $prev_sha" >&2; exit 1; }
echo "1. winecoreaudio.so binary strings, imports, and allowlist checks passed"

# --- 2. Build isolated sandbox for launch.sh & bo3-modtools.sh ----------------
sb="$tmp/sb"
sb_kit="$sb/kit"
sb_home="$sb/home"
sb_bin="$sb/bin"
mkdir -p "$sb_kit/tools" "$sb_kit/payload/bo3-modtools" "$sb_kit/payload/i386-windows" \
  "$sb_home/engine/bin" "$sb_home/engine/lib/wine/x86_64-unix" "$sb_home/engine/lib/wine/i386-windows" \
  "$sb_home/engine/lib64/gstreamer-1.0" \
  "$sb_home/prefix/drive_c/windows/system32" "$sb_home/prefix/drive_c/windows/syswow64" \
  "$sb_home/prefix/drive_c/users/crossover/AppData/Local/Plutonium/bin" \
  "$sb_home/prefix/drive_c/users/crossover/AppData/Local/Plutonium/storage/t5/players" \
  "$sb_home/prefix-steam/drive_c/windows/system32" "$sb_home/prefix-steam/drive_c/windows/syswow64" \
  "$sb_home/prefix-steam/drive_c/Program Files (x86)/Steam/logs" \
  "$sb_home/logs" "$sb_home/cache" "$sb_bin" "$sb/tmp"

cp "$kit/launch.sh" "$kit/bo3-modtools.sh" "$sb_kit/"
for sc in configure-ds4 sync-dxmt steam-games steam-mods steam-session steam-registration; do
  cp "$kit/tools/$sc.sh" "$sb_kit/tools/"
done
cp "$kit/tools/bo2-wine-load.awk" "$sb_kit/tools/"
cp "$kit/payload/i386-windows/dsound.dll" "$sb_kit/payload/i386-windows/dsound.dll"

for sc in migrate dl-progress dx-redist; do : > "$sb_kit/tools/$sc.sh"; done
printf 'sil_moltenvk_ensure() { return 0; }\n' > "$sb_kit/tools/moltenvk.sh"
printf 'sil_picker_folders() { return 0; }\n' > "$sb_kit/tools/wine-folders.sh"
printf 'sil_winpath() { printf "Z:%%s\\n" "$1"; }\n' > "$sb_kit/tools/winpath.sh"
printf 'use_wine() { :; }\ngame_bundle() { return 1; }\n' > "$sb_kit/tools/game-bundle.sh"
printf 'bo2_share_cache() { return 1; }\nbo2_restore_cache() { return 0; }\n' > "$sb_kit/tools/bo2-cache.sh"
printf 'steam_register_classic() { return 0; }\n' > "$sb_kit/tools/steam-registration.sh"
printf 'steam_ready() { return 0; }\n' > "$sb_kit/tools/steam-session.sh"
cat > "$sb_kit/tools/steam-copy.sh" <<'SH'
#!/bin/bash
sil_copy_target_dir() { printf '%s/%s/Call of Duty Black Ops III\n' "$home" "$1"; }
sil_copy_exe() { printf 'FAKE_MODTOOLS_PROC_NONE\n'; }
sil_copy_make() {
  mkdir -p "$3/bin" "$3/sound" "$3/players" "$3/gdtdb"
  : > "$3/BlackOps3.exe"
  : > "$3/sound/snd_convert.exe"
  sil_copy_dir="$3"
  sil_copy_gen=1
  return 0
}
sil_drive_for() { return 1; }
SH
cat > "$sb_kit/tools/plutonium-config.py" <<'PY'
#!/usr/bin/env python3
import sys
sys.exit(0)
PY
cat > "$sb_kit/tools/displaymode" <<'SH'
#!/bin/bash
case "${1:-}" in
  plan-full) echo "1920 1080 120 1920 1080 120 kept" ;;
  plan)      echo "1920 1080 120" ;;
  current)   echo "1920 1080 120" ;;
esac
exit 0
SH
cat > "$sb_kit/tools/statecache-merge.py" <<'PY'
#!/usr/bin/env python3
import sys
sys.exit(0)
PY

# Mock game folders & BO3 Mod Tools fixtures
g_bo3="$sb/games/bo3"
g_bo3_mt="$sb/games/bo3-modtools"
g_bo1="$sb/games/bo1"
mkdir -p "$g_bo3/players" "$g_bo3/steamcmd/mac" "$g_bo3_mt/bin" "$g_bo1/main" "$g_bo1/zone" "$g_bo1/players"
: > "$g_bo3/BlackOps3.exe"
: > "$g_bo3/boiii.exe"
printf '#!/bin/bash\nexit 0\n' > "$g_bo3/steamcmd/mac/steamcmd"
chmod +x "$g_bo3/steamcmd/mac/steamcmd"
: > "$g_bo3_mt/bin/modlauncher.exe"
: > "$g_bo3_mt/bin/embree64r.dll"
: > "$g_bo1/BlackOps.exe"
: > "$g_bo1/BlackOpsMP.exe"

# Non-Wine-builtin mock MS CRT & Mod Tools payloads so bo3-modtools.sh skips installers
for f in msvcr110.dll msvcp110.dll windowscodecs.dll; do
  printf '%-96s' "MOCK-MS-PE-$f" > "$sb_home/prefix-steam/drive_c/windows/system32/$f"
done
for f in msvcr110.dll msvcr110_ms.dll msvcp110.dll; do
  printf '%-96s' "MOCK-MS-PE32-$f" > "$sb_home/prefix-steam/drive_c/windows/syswow64/$f"
done
for f in msvcr110.dll msvcr110-x86.dll windowscodecs.dll d3d11.dll embree64r.dll; do
  printf '%-96s' "MOCK-MT-PAYLOAD-$f" > "$sb_kit/payload/bo3-modtools/$f"
done
mkdir -p "$sb_home/prefix/drive_c/windows/system32"
: > "$sb_home/prefix/drive_c/windows/system32/rundll32.exe"
: > "$sb_home/prefix/.sil-mshtml"
: > "$sb_home/prefix/.sil-winegstreamer"
: > "$sb_home/prefix-steam/.sil-winegstreamer"
: > "$sb_home/prefix/drive_c/users/crossover/AppData/Local/Plutonium/bin/plutonium-launcher-win32.exe"
: > "$sb_home/prefix/drive_c/users/crossover/AppData/Local/Plutonium/bin/plutonium-bootstrapper-win32.exe"
: > "$sb_home/prefix-steam/drive_c/Program Files (x86)/Steam/logs/console_log.txt"
: > "$sb_home/.sil-migrated"

cat > "$sb_kit/steam.sh" <<SH
#!/bin/bash
case "\${1:-}" in
  gamedir)
    case "\${2:-}" in
      bo3|311210) echo "$g_bo3" ;;
      455130)     echo "$g_bo3_mt" ;;
      bo1|42700)  echo "$g_bo1" ;;
      *)          exit 1 ;;
    esac ;;
  ready) exit 0 ;;
  state) echo installed ;;
esac
exit 0
SH

reg_log="$sb/reg.log"
regedit_log="$sb/regedit.log"
env_log="$sb/env.log"
cat > "$sb_home/engine/bin/wineserver" <<'SH'
#!/bin/bash
exit 0
SH
cat > "$sb_home/engine/lib/wine/x86_64-unix/wine" <<SH
#!/bin/bash
if [ "\${1:-}" = reg ]; then
  printf '%s\n' "\$*" >> "$reg_log"
  exit 0
fi
if [ "\${1:-}" = regedit ]; then
  # Capture the decoded UTF-16LE .reg payload before bo3-modtools.sh deletes it
  reg_win="\${3:-}"
  reg_mac="\${reg_win#Z:}"
  if [ -f "\$reg_mac" ]; then
    /usr/bin/python3 -I - "\$reg_mac" >> "$regedit_log" <<'PY'
import sys
raw = open(sys.argv[1], "rb").read()
if raw.startswith(b"\xff\xfe"):
    raw = raw[2:]
print(raw.decode("utf-16-le", errors="replace"))
PY
  fi
  exit 0
fi
/usr/bin/python3 -I - "\$*" > "$env_log" <<'PY'
import json, os, sys
keys = [
    "BO3_AUDIO_DEVICE",
    "BO3_AUDIO_DEVICE_NAME",
    "SIL_AUDIO_OUTPUT_UID",
    "SIL_AUDIO_FOLLOW_DEFAULT",
    "__CX_UNIX_SIL_AUDIO_OUTPUT_UID",
    "__CX_UNIX_SIL_AUDIO_FOLLOW_DEFAULT",
    "MAXFPS",
]
data = {"argv": sys.argv[1], "env": {k: os.environ.get(k) for k in keys}}
print(json.dumps(data))
PY
exit 0
SH
cat > "$sb_bin/pgrep" <<SH
#!/bin/bash
if [ "\${TEST_MT_PGREP:-0}" = 1 ]; then
  case "\$*" in
    *FAKE_MODTOOLS_PROC_NONE*)
      c=\$(cat "$sb/mt_pgrep_cnt" 2>/dev/null || echo 0)
      c=\$((c + 1))
      echo "\$c" > "$sb/mt_pgrep_cnt"
      # Call 1: already-open check (not running); Call 2+3: wait-for-start & confirm (running); Call 4+: exited
      if [ "\$c" = 2 ] || [ "\$c" = 3 ]; then echo 88888; exit 0; fi
      exit 1 ;;
  esac
fi
exit 1
SH
cat > "$sb_bin/pkill" <<'SH'
#!/bin/bash
exit 0
SH
cat > "$sb_bin/ps" <<SH
#!/bin/bash
if [ "\${1:-}" = "-axww" ] && [ "\${2:-}" = "-o" ] && [ "\${3:-}" = "pid=,comm=" ]; then
  c=\$(cat "$sb/ps_bo3_cnt" 2>/dev/null || echo 0)
  c=\$((c + 1))
  echo "\$c" > "$sb/ps_bo3_cnt"
  # Call 1: steam_bo3_lock (must see no BO3 running); Call 2: game_pids start wait (sees BO3); Call 3+: exited
  if [ "\$c" = 2 ]; then
    echo "77771 ./BlackOps3.exe"
  fi
  exit 0
fi
if [ "\${1:-}" = "-axo" ] && [ "\${2:-}" = "pid=,args=" ]; then
  c=\$(cat "$sb/ps_cnt" 2>/dev/null || echo 0)
  c=\$((c + 1))
  echo "\$c" > "$sb/ps_cnt"
  if [ "\$c" -le 1 ]; then
    echo "77771 ./BlackOps3.exe"
    echo "77772 ./BlackOps.exe"
  fi
  exit 0
fi
if [ "\${1:-}" = "-o" ] && [ "\${2:-}" = "%cpu=" ]; then echo "85.0"; exit 0; fi
if [ "\${1:-}" = "-o" ] && [ "\${2:-}" = "comm=" ]; then echo "BlackOps3.exe"; exit 0; fi
exit 0
SH

chmod +x "$sb_kit/tools/plutonium-config.py" "$sb_kit/tools/steam-copy.sh" "$sb_kit/tools/displaymode" \
  "$sb_kit/tools/statecache-merge.py" "$sb_kit/steam.sh" \
  "$sb_home/engine/bin/wineserver" "$sb_home/engine/lib/wine/x86_64-unix/wine" "$sb_bin/"*

reset_hives() {
  for pfx in prefix prefix-steam; do
    cat > "$sb_home/$pfx/user.reg" <<'REG'
WINE REGISTRY Version 2

[Environment] 1700000000

[Software\\Wine\\Drivers\\winecoreaudio.drv] 1700000000
"DefaultOutput"="{0.0.0.00000000}.{11111111-2222-3333-4444-555555555555}"
"DefaultVoiceOutput"="{0.0.0.00000000}.{11111111-2222-3333-4444-555555555555}"

REG
    printf 'WINE REGISTRY Version 2\n\n[Software\\\\Wine]\n' > "$sb_home/$pfx/system.reg"
  done
  rm -f "$sb_home/settings.conf" "$sb/ps_cnt" "$sb/ps_bo3_cnt" "$sb/mt_pgrep_cnt"
  : > "$reg_log"
  : > "$regedit_log"
  : > "$env_log"
}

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
            i, n = 1, len(line)
            while i < n:
                if line[i] == '\\' and i + 1 < n:
                    i += 2; continue
                if line[i] == '"':
                    if i + 1 < n and line[i + 1] == '=':
                        k, v = line[1:i], line[i + 2:]
                        if k.lower() == want_key:
                            sys.exit(0 if v == want_val else 1)
                    break
                i += 1
sys.exit(1)
PY
}

hive_has_key() {   # <hive> <section_lower_unescaped> <key_lower>
  /usr/bin/python3 -I - "$1" "$2" "$3" <<'PY'
import sys
path, want_sec, want_key = sys.argv[1:4]
cur = None
with open(path, "r", encoding="utf-8", errors="replace") as f:
    for raw in f:
        line = raw.rstrip("\r\n")
        if line.startswith("[") and "]" in line:
            cur = line[1:line.rfind("]")].replace("\\\\", "\\").lower()
        elif cur == want_sec and line.startswith('"'):
            k = line[1:].split('"', 1)[0]
            if k.lower() == want_key:
                sys.exit(0)
sys.exit(1)
PY
}

assert_false() {
  if "$@"; then
    echo "FAIL: expected failure but got 0: $*" >&2
    exit 1
  fi
}

check_env_json() {   # <key> <expected_or___NONE__>
  /usr/bin/python3 -I - "$env_log" "$1" "$2" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
k, want = sys.argv[2], sys.argv[3]
got = data["env"].get(k)
if want == "__NONE__":
    if got is not None:
        sys.exit(f"FAIL: expected env {k} unset, got {got!r}")
else:
    if got != want:
        sys.exit(f"FAIL: env {k} expected {want!r}, got {got!r}")
PY
}

run_launch() {
  rm -f "$sb/ps_cnt" "$sb/ps_bo3_cnt"
  local rc=0
  env -i PATH="$sb_bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$sb" TMPDIR="$sb/tmp" SIL_HOME="$sb_home" \
    GAME_MODE=0 X87=0 DISPLAY_MODE=0 CURSOR_FIX=0 D3D9_MTLD3D=0 RUMBLE_FIX=0 \
    BOIII_DIR="$g_bo3" BO1_DIR="$g_bo1" BO1_XAUDIO=0 \
    "$@" /bin/bash "$sb_kit/launch.sh" "${LAUNCH_ARGS[@]}" >"$sb/out" 2>"$sb/err" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "FAIL: launch.sh (rc=$rc) for ${LAUNCH_ARGS[*]}" >&2
    cat "$sb/out" >&2
    cat "$sb/err" >&2
    exit "$rc"
  fi
}

# Complex realistic CoreAudio UID with spaces, ":", ",", "#", quotes, backslash, "=", trailing space
COMPLEX_UID='AppleUSBAudioEngine:Focusrite:Scarlett 18i20 #2 "Studio"\Main:1,2=out '
COMPLEX_UID_REG='"AppleUSBAudioEngine:Focusrite:Scarlett 18i20 #2 \"Studio\"\\Main:1,2=out "'
COMPLEX_NAME='Scarlett 18i20 #2 "Studio" '

# --- 3. BO3 Steam: Automatic mode + stale DefaultOutput/DefaultVoiceOutput cleanup ---
reset_hives
printf 'MAXFPS=120 # inline comment   \nBO3_AUDIO_DEVICE=\n' > "$sb_home/settings.conf"
LAUNCH_ARGS=(steam bo3-sp)
run_launch STEAM_MOD_BO3=none
check_env_json MAXFPS "120"
check_env_json SIL_AUDIO_OUTPUT_UID "__NONE__"
check_env_json SIL_AUDIO_FOLLOW_DEFAULT "1"
hive_has_kv "$sb_home/prefix-steam/user.reg" 'environment' '__cx_unix_sil_audio_follow_default' '"1"'
assert_false hive_has_key "$sb_home/prefix-steam/user.reg" 'environment' '__cx_unix_sil_audio_output_uid'
assert_false hive_has_key "$sb_home/prefix-steam/user.reg" 'software\wine\drivers\winecoreaudio.drv' 'defaultoutput'
assert_false hive_has_key "$sb_home/prefix-steam/user.reg" 'software\wine\drivers\winecoreaudio.drv' 'defaultvoiceoutput'
echo "2. BO3 Steam Automatic mode + settings.conf comment stripping + stale pin cleanup passed"

# --- 4. BO3 Steam: Pinned mode via settings.conf (complex UID with #, spaces, quotes, \, =) ---
reset_hives
printf 'BO3_AUDIO_DEVICE=%s\nBO3_AUDIO_DEVICE_NAME=%s\nMAXFPS=144 # comment\n' "$COMPLEX_UID" "$COMPLEX_NAME" > "$sb_home/settings.conf"
LAUNCH_ARGS=(steam bo3-sp)
run_launch STEAM_MOD_BO3=none
check_env_json MAXFPS "144"
check_env_json BO3_AUDIO_DEVICE "$COMPLEX_UID"
check_env_json BO3_AUDIO_DEVICE_NAME "$COMPLEX_NAME"
check_env_json SIL_AUDIO_OUTPUT_UID "$COMPLEX_UID"
check_env_json SIL_AUDIO_FOLLOW_DEFAULT "__NONE__"
hive_has_kv "$sb_home/prefix-steam/user.reg" 'environment' '__cx_unix_sil_audio_output_uid' "$COMPLEX_UID_REG"
assert_false hive_has_key "$sb_home/prefix-steam/user.reg" 'environment' '__cx_unix_sil_audio_follow_default'
assert_false hive_has_key "$sb_home/prefix-steam/user.reg" 'software\wine\drivers\winecoreaudio.drv' 'defaultoutput'
assert_false hive_has_key "$sb_home/prefix-steam/user.reg" 'software\wine\drivers\winecoreaudio.drv' 'defaultvoiceoutput'
echo "3. BO3 Steam Pinned mode (complex UID via settings.conf + .reg escaping) passed"

# --- 5. Non-BO3 Steam title clears BO3 audio env & __CX_UNIX_SIL_AUDIO_* from prefix-steam ---
LAUNCH_ARGS=(steam bo1-sp)
run_launch STEAM_MOD_BO1=none
check_env_json SIL_AUDIO_OUTPUT_UID "__NONE__"
check_env_json SIL_AUDIO_FOLLOW_DEFAULT "__NONE__"
assert_false hive_has_key "$sb_home/prefix-steam/user.reg" 'environment' '__cx_unix_sil_audio_output_uid'
assert_false hive_has_key "$sb_home/prefix-steam/user.reg" 'environment' '__cx_unix_sil_audio_follow_default'
echo "4. Non-BO3 Steam isolation cleanup passed"

# --- 6. BO3 EZZ / BOIII: Pinned mode & Automatic ("auto") mode ---
reset_hives
printf 'BO3_AUDIO_DEVICE=%s\n' "$COMPLEX_UID" > "$sb_home/settings.conf"
LAUNCH_ARGS=(boiii play)
run_launch
check_env_json SIL_AUDIO_OUTPUT_UID "$COMPLEX_UID"
check_env_json SIL_AUDIO_FOLLOW_DEFAULT "__NONE__"
hive_has_kv "$sb_home/prefix/user.reg" 'environment' '__cx_unix_sil_audio_output_uid' "$COMPLEX_UID_REG"
assert_false hive_has_key "$sb_home/prefix/user.reg" 'environment' '__cx_unix_sil_audio_follow_default'
assert_false hive_has_key "$sb_home/prefix/user.reg" 'software\wine\drivers\winecoreaudio.drv' 'defaultoutput'
assert_false hive_has_key "$sb_home/prefix/user.reg" 'software\wine\drivers\winecoreaudio.drv' 'defaultvoiceoutput'

# Non-BO3 Plutonium play clears BO3-pinned keys from shared prefix
LAUNCH_ARGS=(bo1 zombies Player --lan)
run_launch
check_env_json SIL_AUDIO_OUTPUT_UID "__NONE__"
check_env_json SIL_AUDIO_FOLLOW_DEFAULT "__NONE__"
assert_false hive_has_key "$sb_home/prefix/user.reg" 'environment' '__cx_unix_sil_audio_output_uid'
assert_false hive_has_key "$sb_home/prefix/user.reg" 'environment' '__cx_unix_sil_audio_follow_default'

# BO3 EZZ with explicit "auto" -> Automatic mode (Follow macOS Default)
reset_hives
printf 'BO3_AUDIO_DEVICE=auto\n' > "$sb_home/settings.conf"
LAUNCH_ARGS=(boiii play)
run_launch
check_env_json SIL_AUDIO_OUTPUT_UID "__NONE__"
check_env_json SIL_AUDIO_FOLLOW_DEFAULT "1"
hive_has_kv "$sb_home/prefix/user.reg" 'environment' '__cx_unix_sil_audio_follow_default' '"1"'
assert_false hive_has_key "$sb_home/prefix/user.reg" 'environment' '__cx_unix_sil_audio_output_uid'

# plutonium:online early-exit clears BO3 keys from shared prefix
: > "$reg_log"
LAUNCH_ARGS=(plutonium online)
run_launch
grep -Fq 'reg delete HKCU\Environment /v __CX_UNIX_SIL_AUDIO_OUTPUT_UID /f' "$reg_log"
grep -Fq 'reg delete HKCU\Environment /v __CX_UNIX_SIL_AUDIO_FOLLOW_DEFAULT /f' "$reg_log"
echo "5. BO3 EZZ (BOIII) Pinned/Auto modes + Plutonium play/online isolation cleanup passed"

# --- 7. BO3 Mod Tools (bo3-modtools.sh): Pinned & Auto modes via settings.conf ---
run_modtools() {
  rm -f "$sb/mt_pgrep_cnt"
  : > "$regedit_log"
  : > "$env_log"
  local rc=0
  env -i PATH="$sb_bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$sb" TMPDIR="$sb/tmp" SIL_HOME="$sb_home" \
    GAME_MODE=0 DISPLAY_MODE=0 TEST_MT_PGREP=1 \
    /bin/bash "$sb_kit/bo3-modtools.sh" start >"$sb/out" 2>"$sb/err" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "FAIL: bo3-modtools.sh start (rc=$rc)" >&2
    cat "$sb/out" >&2
    cat "$sb/err" >&2
    exit "$rc"
  fi
}

reset_hives
printf 'BO3_AUDIO_DEVICE=%s\n' "$COMPLEX_UID" > "$sb_home/settings.conf"
run_modtools
check_env_json SIL_AUDIO_OUTPUT_UID "$COMPLEX_UID"
check_env_json SIL_AUDIO_FOLLOW_DEFAULT "__NONE__"
grep -Fq "\"__CX_UNIX_SIL_AUDIO_OUTPUT_UID\"=${COMPLEX_UID_REG}" "$regedit_log"
grep -Fq '"__CX_UNIX_SIL_AUDIO_FOLLOW_DEFAULT"=-' "$regedit_log"
grep -Fq '[HKEY_CURRENT_USER\Software\Wine\Drivers\winecoreaudio.drv]' "$regedit_log"
grep -Fq '"DefaultOutput"=-' "$regedit_log"
grep -Fq '"DefaultVoiceOutput"=-' "$regedit_log"

reset_hives
printf 'BO3_AUDIO_DEVICE=default\n' > "$sb_home/settings.conf"
run_modtools
check_env_json SIL_AUDIO_OUTPUT_UID "__NONE__"
check_env_json SIL_AUDIO_FOLLOW_DEFAULT "1"
grep -Fq '"__CX_UNIX_SIL_AUDIO_OUTPUT_UID"=-' "$regedit_log"
grep -Fq '"__CX_UNIX_SIL_AUDIO_FOLLOW_DEFAULT"="1"' "$regedit_log"
grep -Fq '"DefaultOutput"=-' "$regedit_log"
grep -Fq '"DefaultVoiceOutput"=-' "$regedit_log"
echo "6. BO3 Mod Tools (bo3-modtools.sh) Pinned + Auto UID-safe settings & reg_import passed"
echo "ALL BO3 AUDIO TESTS PASSED"
