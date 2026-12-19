#!/bin/bash
set -euo pipefail
kit=${KIT:-$(cd "$(dirname "$0")/../kit" && pwd)}
for file in launch.sh prepare-shaders.sh tools/bo2-cache.sh; do bash -n "$kit/$file"; done
for file in tools/bo2-maps.txt tools/bo2-map-state.awk tools/bo2-wine-load.awk payload/dxmt/i386-windows/{d3d11,dxgi,winemetal}.dll payload/dxmt/x86_64-unix/winemetal.so; do
  [ -s "$kit/$file" ] || { echo "Missing $file"; exit 1; }
done
LC_ALL=C grep -aFq 'd3d11.deferPipelineBinds' "$kit/payload/dxmt/i386-windows/d3d11.dll"
LC_ALL=C grep -aFq 'BO2 pipeline profile' "$kit/payload/dxmt/i386-windows/d3d11.dll"
check_load() { LC_ALL=C awk -f "$kit/tools/bo2-wine-load.awk"; }
[ -z "$(check_load <<'DATA'
99.9 0:30.00 winedevice.exe winedevice.exe
0.4 300:23.00 winedevice.exe winedevice.exe
100.0 230:10.00 unrelated something --log winedevice.exe
DATA
)" ]
report=$(check_load <<'DATA'
98.0 720:30.25 wine64-preloader C:\windows\system32\winedevice.exe
100.1 710:01.00 winedevice.exe winedevice.exe
DATA
)
[[ $report = *"2 Wine"*"198%"* ]]
echo "BO2 launch resource and CPU warning tests passed"

# Use the real stop dispatch, with no real Wine, process control or display access.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/engine/bin" "$tmp/tools" "$tmp/bin"
cp "$kit/launch.sh" "$tmp/"
cp "$kit/tools/configure-ds4.sh" "$kit/tools/sync-dxmt.sh" "$tmp/tools/"
mkdir -p "$tmp/prefix"
echo 2 > "$tmp/prefix/.sil-ds4-xinput"
for script in migrate dx-redist dl-progress winpath; do touch "$tmp/tools/$script.sh"; done
echo 'use_wine() { :; }' > "$tmp/tools/game-bundle.sh"
printf '#!/bin/bash\nexit 1\n' > "$tmp/bin/pgrep"
printf '#!/bin/bash\necho unexpected >> "$SIL_HOME/stops"\n' > "$tmp/bin/pkill"
printf '#!/bin/bash\necho "$WINEPREFIX $1" >> "$SIL_HOME/stops"\n' > "$tmp/engine/bin/wineserver"
printf '#!/bin/bash\nexit 0\n' > "$tmp/tools/displaymode"
chmod +x "$tmp/bin/"* "$tmp/engine/bin/wineserver" "$tmp/tools/displaymode"
PATH="$tmp/bin:$PATH" SIL_HOME="$tmp" "$tmp/launch.sh" stop bo2-prep
printf '%s -k\n%s -w\n' "$tmp/prefix" "$tmp/prefix" | cmp - "$tmp/stops"
echo "Scoped BO2 stop test passed"

# An idle prewarm should trim only oversized, visible logs in the top directory.
mkdir -p "$tmp/logs/subdir"
dd if=/dev/zero bs=1048576 count=2 2>/dev/null > "$tmp/logs/exact.log"
large="$tmp/logs/over size.log"
cp "$tmp/logs/exact.log" "$large"
printf '\nlatest entry\n' >> "$large"
for file in subdir/nested.log .hidden.log unrelated.txt; do cp "$large" "$tmp/logs/$file"; done
inode=$(stat -f %i "$large")
env -i PATH="/usr/bin:/bin" HOME="$tmp" SIL_HOME="$tmp" "$tmp/launch.sh" prewarm
[[ $(stat -f %z "$tmp/logs/exact.log") = 2097152 ]]
[[ $(stat -f %i "$large") = "$inode" && $(stat -f %z "$large") -lt 2097152 ]]
grep -aq 'latest entry' "$large"
for file in subdir/nested.log .hidden.log unrelated.txt; do
  [[ $(stat -f %z "$tmp/logs/$file") -gt 2097152 ]]
done
echo "Idle log trimming tests passed"

# Exercise the Plutonium launcher's separate configuration path without Wine.
wine_dir="$tmp/engine/lib/wine/x86_64-unix"
pl_bin="$tmp/prefix/drive_c/users/crossover/AppData/Local/Plutonium/bin"
mkdir -p "$wine_dir" "$pl_bin"
touch "$pl_bin/plutonium-launcher-win32.exe"
printf '#!/bin/bash\necho "1920 1080 $TEST_HZ"\n' > "$tmp/tools/displaymode"
printf '#!/bin/bash\necho "$CX_GRAPHICS_BACKEND $DXMT_CONFIG"\n' > "$wine_dir/wine"
chmod +x "$wine_dir/wine"
simulate_launcher() {
  env -i PATH="/usr/bin:/bin" HOME="$tmp" SIL_HOME="$tmp" BO1_XAUDIO=0 BO2_XAUDIO=0 CURSOR_FIX=0 \
    "$@" "$tmp/launch.sh" plutonium online
  cat "$tmp/logs/plutonium-online.log"
}
for hz in 60 120 144 160; do
  output=$(simulate_launcher TEST_HZ="$hz")
  [[ $output = "dxmt d3d11.preferredMaxFrameRate=$hz;d3d11.asyncPipelineCompile=True;"*"maxFrameLatency=1;"* ]]
done
output=$(simulate_launcher TEST_HZ=120 MAXFPS=0 BO2_ASYNC=0 BO2_MAX_LATENCY=2)
[[ $output != *preferredMaxFrameRate* && $output = *'asyncPipelineCompile=False;'*'maxFrameLatency=2;'* ]]
output=$(simulate_launcher TEST_HZ=144 BO2_FRAME_PACING=0 DXMT_MAX_LATENCY=3 BO2_MAX_LATENCY=2)
[[ $output != *preferredMaxFrameRate* && $output = *'maxFrameLatency=3;'* ]]
output=$(simulate_launcher TEST_HZ=160 BO2_DEFER_BINDS=0)
[[ $output = *'asyncPipelineCompile=True;'*'deferPipelineBinds=False;'* ]]
echo "Plutonium DXMT defaults and override tests passed"

# Exercise the real updater against a disposable copy of a recognized engine.
mkdir -p "$tmp/payload"
ln -s "$kit/payload/dxmt" "$tmp/payload/dxmt"
for rel in x86_64-unix/winemetal.so x86_64-windows/{d3d11,winemetal}.dll i386-windows/{d3d11,winemetal}.dll; do
  mkdir -p "$tmp/engine/lib/wine/${rel%/*}"
  cp "$kit/payload/dxmt/$rel" "$tmp/engine/lib/wine/$rel"
done
dll="$tmp/engine/lib/wine/i386-windows/d3d11.dll"
printf 'previous fixture' > "$dll"
simulate_launcher TEST_HZ=160 >/dev/null
cmp "$dll" "$kit/payload/dxmt/i386-windows/d3d11.dll"
[ "$(cat "$dll.sil-original")" = 'previous fixture' ]
simulate_launcher TEST_HZ=160 DXMT_LATENCY_FIX=0 >/dev/null
[ "$(cat "$dll")" = 'previous fixture' ]
printf 'unrecognized engine' > "$tmp/engine/lib/wine/x86_64-windows/winemetal.dll"
simulate_launcher TEST_HZ=160 >/dev/null
[ "$(cat "$dll")" = 'previous fixture' ]
echo "Plutonium engine upgrade, restore and unknown-engine checks passed"

# Verify shared DXMT winemetal.so sync helper and HIDE_ON_CMDTAB / BO2 mod-cfg guards
for script in "$kit/launch.sh" "$kit/steam.sh" "$kit/battlenet.sh" "$kit/bo3-modtools.sh"; do
  bash -n "$script"
  grep -Fq 'tools/sync-dxmt.sh' "$script" || { echo "Missing sync-dxmt.sh in $script" >&2; exit 1; }
done
bash -n "$kit/tools/sync-dxmt.sh" "$kit/tools/battlenet-games.sh" "$kit/tools/steam-games.sh"
grep -Fq 'SIL_HIDE_ON_DEACTIVATE="$bnet_hide"' "$kit/tools/battlenet-games.sh"
grep -Fq 'HIDE_ON_CMDTAB' "$kit/bo3-modtools.sh"
grep -Fq 'SIL_HIDE_ON_DEACTIVATE="$mt_hide"' "$kit/bo3-modtools.sh"
grep -Fq 'SIL_HIDE_ON_DEACTIVATE=0' "$kit/bo3-modtools.sh"
grep -Fq 'mods/*/"$c"' "$kit/launch.sh"
grep -Fq '__CX_UNIX_SIL_HIDE_ON_DEACTIVATE' "$kit/launch.sh"
echo "Shared DXMT sync, HIDE_ON_CMDTAB forwarding, and BO2 mod-subdir r_vsync checks passed"

# Verify plutonium:online plan-full Hz selection, cursor reg sync, and BO2 cfg parity
reg_log="$tmp/reg.log"
cat > "$tmp/tools/displaymode" <<'SH'
#!/bin/bash
if [ "${1:-}" = plan-full ]; then
  if [ "${TEST_PLAN_EMPTY:-0}" = 1 ]; then exit 0; fi
  echo "2560 1440 153 2560 1440 ${TEST_PLAN_HZ:-160} 1x"
elif [ "${1:-}" = current ]; then
  echo "2560 1440 ${TEST_CUR_HZ:-153}"
fi
SH
cat > "$wine_dir/wine" <<SH
#!/bin/bash
if [ "\${1:-}" = reg ]; then
  printf '%s\n' "\$*" >> "$reg_log"
  exit 0
fi
echo "\$CX_GRAPHICS_BACKEND \$DXMT_CONFIG"
SH
chmod +x "$tmp/tools/displaymode" "$wine_dir/wine"
t6_players="$tmp/prefix/drive_c/users/crossover/AppData/Local/Plutonium/storage/t6/players"
mkdir -p "$t6_players/mods/zm_test" "$t6_players/mods/sym_test"
printf 'seta com_maxfps "85"\nseta r_vsync "1"\n' > "$t6_players/plutonium_zm.cfg"
printf 'seta com_maxfps "120"\nseta r_vsync "1"\n' > "$t6_players/plutonium_mp.cfg"
printf 'seta com_maxfps "90"\nseta r_vsync "1"\n' > "$t6_players/mods/zm_test/plutonium_zm.cfg"
printf 'seta com_maxfps "75"\nseta r_vsync "1"\n' > "$tmp/outside.cfg"
ln -s "$tmp/outside.cfg" "$t6_players/mods/sym_test/plutonium_zm.cfg"
: > "$reg_log"
output=$(env -i PATH="/usr/bin:/bin" HOME="$tmp" SIL_HOME="$tmp" BO1_XAUDIO=0 BO2_XAUDIO=0 CURSOR_FIX=1 \
  TEST_PLAN_HZ=160 TEST_CUR_HZ=153 "$tmp/launch.sh" plutonium online && cat "$tmp/logs/plutonium-online.log")
[[ $output = *"preferredMaxFrameRate=160;"* ]]
grep -Fq 'seta com_maxfps "0"' "$t6_players/plutonium_zm.cfg"
grep -Fq 'seta r_vsync "0"' "$t6_players/plutonium_zm.cfg"
grep -Fq 'seta com_maxfps "0"' "$t6_players/plutonium_mp.cfg"
grep -Fq 'seta r_vsync "0"' "$t6_players/plutonium_mp.cfg"
grep -Fq 'seta com_maxfps "0"' "$t6_players/mods/zm_test/plutonium_zm.cfg"
grep -Fq 'seta r_vsync "0"' "$t6_players/mods/zm_test/plutonium_zm.cfg"
# Symlinked cfg must never be overwritten
grep -Fq 'seta com_maxfps "75"' "$tmp/outside.cfg"
grep -Fq 'seta r_vsync "1"' "$tmp/outside.cfg"
if [ "$(sw_vers -productVersion 2>/dev/null | cut -d. -f1)" -ge 26 ] 2>/dev/null; then
  grep -Fq 'reg add HKCU\Environment /v __CX_UNIX_SIL_BO2_TRANSPARENT_CURSOR /d 1 /f' "$reg_log"
fi
# Fallback to displaymode current when plan-full returns empty + CURSOR_FIX=0 deletes reg key + BO2_VSYNC=1/BO2_FRAME_PACING=0 respected
printf 'seta com_maxfps "85"\nseta r_vsync "1"\n' > "$t6_players/plutonium_zm.cfg"
: > "$reg_log"
output=$(env -i PATH="/usr/bin:/bin" HOME="$tmp" SIL_HOME="$tmp" BO1_XAUDIO=0 BO2_XAUDIO=0 CURSOR_FIX=0 \
  BO2_VSYNC=1 BO2_FRAME_PACING=0 TEST_PLAN_EMPTY=1 TEST_CUR_HZ=144 "$tmp/launch.sh" plutonium online && cat "$tmp/logs/plutonium-online.log")
[[ $output != *preferredMaxFrameRate* ]]
grep -Fq 'reg delete HKCU\Environment /v __CX_UNIX_SIL_BO2_TRANSPARENT_CURSOR /f' "$reg_log"
grep -Fq 'seta com_maxfps "85"' "$t6_players/plutonium_zm.cfg"
grep -Fq 'seta r_vsync "1"' "$t6_players/plutonium_zm.cfg"
echo "Plutonium online plan-full, cursor reg sync, and BO2 cfg parity checks passed"

# Verify Steam/Own BO2 (s_kind=t6) steam_args com_maxfps + r_vsync parity, t6s, BO3 Mod Tools, and iw6-focus
(
  . "$kit/tools/steam-games.sh"
  s_kind=t6 s_id=bo2 s_exe=t6mp.exe maxfps=160 BO2_FRAME_PACING=1 BO2_VSYNC=0
  steam_args 2560 1440 160 0
  args=" ${s_argv[*]} "
  [[ $args == *" +set com_maxfps 0 "* ]]
  [[ $args == *" +set r_vsync 0 "* ]]
  BO2_FRAME_PACING=0 BO2_VSYNC=1
  steam_args 2560 1440 160 0
  args=" ${s_argv[*]} "
  [[ $args != *"com_maxfps"* ]]
  [[ $args != *"r_vsync"* ]]
)
grep -Fq 'on BO2_FRAME_PACING && cfg_set_cvar "$dir/players/config.cfg" com_maxfps 0' "$kit/launch.sh"
for key in MAXFPS BO2_FRAME_PACING BO2_ASYNC DXMT_LATENCY_FIX; do
  grep -Fq "$key" "$kit/bo3-modtools.sh" || { echo "Missing $key in bo3-modtools.sh" >&2; exit 1; }
done
grep -Fq 'CGGetActiveDisplayList' "$kit/tools/iw6-focus.swift"
grep -Fq 'gameCoversScreen' "$kit/tools/iw6-focus.swift"
echo "Steam BO2, t6s, BO3 Mod Tools DXMT settings, and iw6-focus screen-coverage checks passed"

# Behavioral test 1: t6s (bo2s play) executes cfg_set_cvar (defined above t6s) without command-not-found
t6s_tmp="$tmp/t6s"
t6s_home="$t6s_tmp/home"
t6s_game="$t6s_tmp/bo2"
mkdir -p "$t6s_home/engine/bin" "$t6s_home/engine/lib/wine/x86_64-unix" "$t6s_home/prefix-steam/drive_c/Program Files (x86)/Steam/logs" \
  "$t6s_game/players" "$t6s_tmp/kit/tools" "$t6s_tmp/bin"
cp "$kit/launch.sh" "$t6s_tmp/kit/"
for sc in configure-ds4 sync-dxmt; do cp "$kit/tools/$sc.sh" "$t6s_tmp/kit/tools/"; done
cp "$kit/tools/bo2-wine-load.awk" "$t6s_tmp/kit/tools/"
for sc in migrate dx-redist dl-progress; do touch "$t6s_tmp/kit/tools/$sc.sh"; done
printf 'sil_winpath() { printf "Z:%%s\\n" "$1"; }\n' > "$t6s_tmp/kit/tools/winpath.sh"
echo 'use_wine() { :; }' > "$t6s_tmp/kit/tools/game-bundle.sh"
printf 'bo2_share_cache() { return 1; }\nbo2_restore_cache() { return 0; }\n' > "$t6s_tmp/kit/tools/bo2-cache.sh"
printf '#!/bin/bash\n[ "${1:-}" = plan-full ] && echo "1920 1080 160 1920 1080 160 kept"\nexit 0\n' > "$t6s_tmp/kit/tools/displaymode"
printf '#!/bin/bash\n[ "${1:-}" = gamedir ] && echo "%s"\nexit 0\n' "$t6s_game" > "$t6s_tmp/kit/steam.sh"
printf '#!/bin/bash\n[ "${1:-}" = gamedir ] && echo "%s"\nexit 0\n' "$t6s_game" > "$t6s_tmp/kit/bo2-steam.sh"
touch "$t6s_game/t6sp.exe"
printf '#!/bin/bash\nexit 0\n' > "$t6s_home/engine/bin/wineserver"
printf '#!/bin/bash\nexit 0\n' > "$t6s_home/engine/lib/wine/x86_64-unix/wine"
printf '#!/bin/bash\n[ "${2:-}" = "t6sp\\.exe" ] && { c=$(cat "%s/pgc" 2>/dev/null || echo 0); c=$((c+1)); echo "$c" > "%s/pgc"; [ "$c" -eq 1 ] && { echo 55555; exit 0; }; }\nexit 1\n' "$t6s_tmp" "$t6s_tmp" > "$t6s_tmp/bin/pgrep"
printf '#!/bin/bash\n[ "${1:-}" = "-o" ] && [ "${2:-}" = "%%cpu=" ] && { echo "80.0"; exit 0; }\nexit 0\n' > "$t6s_tmp/bin/ps"
printf '#!/bin/bash\nexit 0\n' > "$t6s_tmp/bin/pkill"
chmod +x "$t6s_tmp/kit/tools/displaymode" "$t6s_tmp/kit/steam.sh" "$t6s_tmp/kit/bo2-steam.sh" \
  "$t6s_home/engine/bin/wineserver" "$t6s_home/engine/lib/wine/x86_64-unix/wine" "$t6s_tmp/bin/"*
printf 'WINE REGISTRY Version 2\n\n[Environment]\n' > "$t6s_home/prefix-steam/user.reg"
printf 'WINE REGISTRY Version 2\n\n[Software\\\\Wine]\n' > "$t6s_home/prefix-steam/system.reg"
printf 'seta com_maxfps "85"\nseta r_vsync "1"\n' > "$t6s_game/players/config.cfg"
env -i PATH="$t6s_tmp/bin:/usr/bin:/bin" HOME="$t6s_tmp" SIL_HOME="$t6s_home" GAME_MODE=0 X87=0 BO2_SCREEN=0 BO2_HW_PROFILE=0 BO2_SHARED_CACHE=0 CURSOR_FIX=0 \
  /bin/bash "$t6s_tmp/kit/launch.sh" bo2s play >"$t6s_tmp/out" 2>"$t6s_tmp/err"
! grep -Fq 'command not found' "$t6s_tmp/err"
grep -Fxq 'seta com_maxfps "0"' "$t6s_game/players/config.cfg"
grep -Fxq 'seta r_vsync "0"' "$t6s_game/players/config.cfg"
echo "Behavioral t6s cfg_set_cvar test passed"

# Behavioral test 2: Steam WaW WAW_PERF_TUNE parity, MAXFPS=0 classic parity & t4me mtld3d bypass
(
  . "$kit/tools/steam-games.sh"
  waw_dir="$tmp/steam-waw"
  waw_cfg="$waw_dir/players/profiles/Player/config.cfg"
  mkdir -p "$(dirname "$waw_cfg")" "$tmp/waw-marks"
  printf 'Player\n' > "$waw_dir/players/profiles/active.txt"
  printf 'seta r_fullscreen "1"\nseta r_mode "2560x1440"\nseta r_aaSamples "8"\n' > "$waw_cfg"
  # Steam WaW (s_client="") must receive WAW_PERF_TUNE identically to Own WaW
  s_client="" s_id=waw s_part=sp s_kind=iw s_api=d3d9 s_exe=CoDWaW.exe mtld3d_active=1 maxfps=160 WAW_PERF_TUNE=1
  steam_waw_profile() { printf '%s\n' "$waw_cfg"; }
  s_argv=()
  steam_args 2560 1440 160 1
  [[ " ${s_argv[*]} " == *" +set snd_losOcclusion 0 "* ]]
  steam_config "$waw_dir" 2560 1440 160 "$tmp/waw-marks"
  tr -d '\r' < "$waw_cfg" | grep -Fxq 'seta snd_losOcclusion "0"'
  tr -d '\r' < "$waw_cfg" | grep -Fxq 'seta sm_maxLights "1"'
  tr -d '\r' < "$waw_cfg" | grep -Fxq 'seta r_aaSamples "4"'
  # WAW_PERF_TUNE=0 must skip snd_losOcclusion & perf defaults
  printf 'seta r_fullscreen "1"\n' > "$waw_cfg"
  rm -rf "$tmp/waw-marks" && mkdir -p "$tmp/waw-marks"
  WAW_PERF_TUNE=0 s_argv=()
  steam_args 2560 1440 160 1
  [[ " ${s_argv[*]} " != *"snd_losOcclusion"* ]]
  steam_config "$waw_dir" 2560 1440 160 "$tmp/waw-marks"
  ! grep -Fq 'snd_losOcclusion' "$waw_cfg"
  # MAXFPS=0 ("No cap") must write com_maxfps 0 on CoD2, CoD4/MW2/MW3, and CoD1 GLDirect
  MAXFPS=0 maxfps=0
  s_id=cod2 s_kind=q3 s_api=d3d9 s_exe=CoD2SP_s.exe mtld3d_active=1 s_argv=()
  steam_args 2560 1440 160 0
  [[ " ${s_argv[*]} " == *" +set com_maxfps 0 "* ]]
  s_id=cod4 s_kind=iw s_api=d3d9 s_exe=iw3sp.exe mtld3d_active=1 s_argv=()
  steam_args 2560 1440 160 0
  [[ " ${s_argv[*]} " == *" +set com_maxfps 0 "* ]]
  s_id=cod1 s_kind=q3 s_api=gl s_exe=CoDSP.exe wmgl_active=0 mtld3d_active=1 m_mod=none s_argv=()
  steam_args 2560 1440 160 0
  [[ " ${s_argv[*]} " == *" +set com_maxfps 0 "* ]]
  # AW MP & WWII MP respect explicit nonzero maxfps and keep hz when MAXFPS=0
  aw_dir="$tmp/steam-aw"
  mkdir -p "$aw_dir/players2" "$tmp/aw-marks"
  s_id=aw s_part=mp s_kind=s1 s_api=d3d11x64 s_exe=s1_mp64_ship.exe MAXFPS=120 maxfps=120
  steam_config "$aw_dir" 2560 1440 160 "$tmp/aw-marks"
  tr -d '\r' < "$aw_dir/players2/config_mp.cfg" | grep -Fxq 'seta com_maxfps "120"'
  MAXFPS=0 maxfps=0
  steam_config "$aw_dir" 2560 1440 160 "$tmp/aw-marks"
  tr -d '\r' < "$aw_dir/players2/config_mp.cfg" | grep -Fxq 'seta com_maxfps "160"'
)
# Verify t4me disables mtld3d_active in kit/launch.sh
grep -Fq '[ "${m_mod:-none}" = t4me ] || mtld3d_active=1' "$kit/launch.sh"
echo "Behavioral Steam WaW WAW_PERF_TUNE, MAXFPS=0 classic parity, and t4me mtld3d bypass checks passed"

# Behavioral test 3: sync-dxmt.sh last-wins + EOF-no-newline parsing
(
  sd_tmp="$tmp/sync-dxmt-eof"
  home="$sd_tmp/home" engine="$sd_tmp/engine"
  mkdir -p "$home" "$engine/lib/wine/x86_64-unix" "$engine/lib/wine/x86_64-windows" "$engine/lib/wine/i386-windows"
  for rel in x86_64-unix/winemetal.so x86_64-windows/{d3d11,winemetal}.dll i386-windows/{d3d11,winemetal}.dll; do
    cp "$kit/payload/dxmt/$rel" "$engine/lib/wine/$rel"
    printf 'orig-%s' "$rel" > "$engine/lib/wine/$rel.sil-original"
  done
  # Duplicate key with NO trailing newline: last-wins (WINEMETAL_FIX=0) must restore .sil-original
  printf 'WINEMETAL_FIX=1\nWINEMETAL_FIX=0' > "$home/settings.conf"
  unset WINEMETAL_FIX DXMT_LATENCY_FIX
  . "$kit/tools/sync-dxmt.sh"
  install_own_winemetal
  [ "$(cat "$engine/lib/wine/i386-windows/d3d11.dll")" = 'orig-i386-windows/d3d11.dll' ]
)
echo "Behavioral sync-dxmt.sh last-wins and EOF-no-newline test passed"

# Behavioral test 4: uninstall.sh bo2c MUST preserve shared $home/campaign/wineserver
u_tmp="$tmp/uninst"
u_home="$u_tmp/home"
mkdir -p "$u_home/campaign" "$u_home/prefix-bo2c" "$u_home/prefix-steamless" "$u_home/engine/bin" "$u_tmp/.Trash"
printf '#!/bin/bash\nexit 0\n' > "$u_home/engine/bin/wineserver"
chmod +x "$u_home/engine/bin/wineserver"
ln -sfn "$u_home/engine/bin/wineserver" "$u_home/campaign/wineserver"
touch "$u_home/campaign/legacy-bo2c-marker"
printf 'BO2C_DIR=/nonexistent\nKEEP_KEY=1\n' > "$u_home/settings.conf"
HOME="$u_tmp" SIL_HOME="$u_home" /bin/bash "$kit/uninstall.sh" bo2c >/dev/null
[ -d "$u_home/campaign" ]
[ -L "$u_home/campaign/wineserver" ]
[ ! -e "$u_home/campaign/legacy-bo2c-marker" ]
[ ! -e "$u_home/prefix-bo2c" ]
[ ! -e "$u_home/prefix-steamless" ]
grep -Fxq 'KEEP_KEY=1' "$u_home/settings.conf"
! grep -Fq 'BO2C_DIR=' "$u_home/settings.conf"
echo "Behavioral uninstall.sh bo2c shared campaign/wineserver preservation test passed"
