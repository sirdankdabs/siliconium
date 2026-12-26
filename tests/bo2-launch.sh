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
echo 3 > "$tmp/prefix/.sil-ds4-xinput"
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
grep -Fq 'on BO2_FRAME_PACING && cfg_set_cvar "$t6s_cfg" com_maxfps 0' "$kit/launch.sh"
grep -Fq 'pgrep -iqf '\''plutonium-bootstrapper-win32\.exe|t6sp\.exe|t6sp-mod\.exe|iw4x(-launcher)?\.exe'\''' "$kit/launch.sh"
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

# Behavioral test 5: t6s (bo2s play) native XAudio2_7 override + BO2_XAUDIO=0 cleanup + safe-mode marker cleanup
t6s_xa_dll="$t6s_tmp/native-xaudio2_7.dll"
printf 'native-xa27' > "$t6s_xa_dll"
printf 'sil_dx_ensure() { [ "$1" = xaudio2_7 ] || return 1; SIL_DX_DLL="%s"; return 0; }\n' "$t6s_xa_dll" > "$t6s_tmp/kit/tools/dx-redist.sh"
: > "$t6s_game/__t6sp"
: > "$t6s_game/__T6SP-Mod"
rm -f "$t6s_tmp/pgc"
env -i PATH="$t6s_tmp/bin:/usr/bin:/bin" HOME="$t6s_tmp" SIL_HOME="$t6s_home" GAME_MODE=0 X87=0 BO2_SCREEN=0 BO2_HW_PROFILE=0 BO2_SHARED_CACHE=0 CURSOR_FIX=0 BO2_XAUDIO=1 \
  /bin/bash "$t6s_tmp/kit/launch.sh" bo2s play >"$t6s_tmp/out" 2>"$t6s_tmp/err"
! grep -Fq 'command not found' "$t6s_tmp/err"
cmp -s "$t6s_xa_dll" "$t6s_home/prefix-steam/drive_c/windows/syswow64/xaudio2_7.dll"
grep -Fq '"xaudio2_7"="native"' "$t6s_home/prefix-steam/user.reg"
[ ! -e "$t6s_game/__t6sp" ] && [ ! -e "$t6s_game/__T6SP-Mod" ]
rm -f "$t6s_tmp/pgc"
env -i PATH="$t6s_tmp/bin:/usr/bin:/bin" HOME="$t6s_tmp" SIL_HOME="$t6s_home" GAME_MODE=0 X87=0 BO2_SCREEN=0 BO2_HW_PROFILE=0 BO2_SHARED_CACHE=0 CURSOR_FIX=0 BO2_XAUDIO=0 \
  /bin/bash "$t6s_tmp/kit/launch.sh" bo2s play >"$t6s_tmp/out" 2>"$t6s_tmp/err"
! grep -Fq '"xaudio2_7"="native"' "$t6s_home/prefix-steam/user.reg"
echo "Behavioral t6s native XAudio2_7 and marker cleanup tests passed"

# Behavioral test 6: BO2 Own Files ("Your Own Game Files") XAudio2_7 (t6sp.exe + T6SP-Mod.exe),
# localization.txt auto-repair/creation, fail-fast on missing sound banks / Campaign fastfiles,
# symlink/read-only safety, case-safe library/players, canonical long-path mapping, and md_extra cleanup.
own_tmp="$tmp/own-bo2"
own_home="$own_tmp/home"
own_kit="$own_tmp/kit"
own_bin="$own_tmp/bin"
mkdir -p "$own_home/engine/bin" "$own_home/engine/lib/wine/x86_64-unix" \
  "$own_home/prefix-steam/drive_c/windows/syswow64" "$own_home/prefix-steam/dosdevices" \
  "$own_home/mods/t6spmod/files" "$own_home/logs" \
  "$own_kit/tools" "$own_kit/payload/steam/mods" "$own_kit/payload/bo2" "$own_bin"
ln -s "$own_home/prefix-steam/drive_c" "$own_home/prefix-steam/dosdevices/c:"
ln -s / "$own_home/prefix-steam/dosdevices/z:"
cp "$kit/launch.sh" "$own_kit/"
for sc in configure-ds4.sh sync-dxmt.sh steam-games.sh steam-mods.sh winpath.sh bo2-wine-load.awk; do
  cp "$kit/tools/$sc" "$own_kit/tools/"
done
cp "$kit/payload/bo2/hardware.chp" "$own_kit/payload/bo2/"
for sc in migrate dl-progress; do touch "$own_kit/tools/$sc.sh"; done
printf 'sil_picker_folders() { :; }\n' > "$own_kit/tools/wine-folders.sh"
printf 'use_wine() { :; }\n' > "$own_kit/tools/game-bundle.sh"
printf 'bo2_share_cache() { return 1; }\nbo2_restore_cache() { return 0; }\n' > "$own_kit/tools/bo2-cache.sh"
own_xa_dll="$own_tmp/native-xaudio2_7.dll"
printf 'native-bo2-xa27' > "$own_xa_dll"
printf 'sil_dx_ensure() { [ "$1" = xaudio2_7 ] || return 1; SIL_DX_DLL="%s"; return 0; }\n' "$own_xa_dll" > "$own_kit/tools/dx-redist.sh"
printf '#!/bin/bash\n[ "${1:-}" = plan-full ] && echo "1920 1080 60 1920 1080 60 kept"\nexit 0\n' > "$own_kit/tools/displaymode"
printf '#!/bin/bash\nexit 0\n' > "$own_home/engine/bin/wineserver"
cat > "$own_home/engine/lib/wine/x86_64-unix/wine" <<SH
#!/bin/bash
printf '%s|%s\n' "\$(pwd -P)" "\$*" >> "$own_tmp/wine.log"
[ "\${1:-}" = "./T6SP-Mod.exe" ] && : > __T6SP-Mod
exit 0
SH
# Stub ps: reports the launched exe on the 1st poll of each run so launch.sh completes fast.
cat > "$own_bin/ps" <<'SH'
#!/bin/bash
if [ "${1:-}" = "-axo" ]; then
  c=$(cat "$OWN_PS_CNT" 2>/dev/null || echo 0)
  c=$((c + 1))
  echo "$c" > "$OWN_PS_CNT"
  if [ "$c" -le 2 ]; then
    printf '55555 ./%s\n' "${OWN_EXPECT_EXE:-t6sp.exe}"
  fi
  exit 0
fi
if [ "${1:-}" = "-o" ] && [ "${2:-}" = "%cpu=" ]; then
  echo "85.0"
  exit 0
fi
if [ "${1:-}" = "-o" ] && [ "${2:-}" = "comm=" ]; then
  echo "${OWN_EXPECT_EXE:-t6sp.exe}"
  exit 0
fi
exit 0
SH
printf '#!/bin/bash\nexit 1\n' > "$own_bin/pgrep"
printf '#!/bin/bash\nexit 0\n' > "$own_bin/pkill"
chmod +x "$own_kit/tools/displaymode" "$own_home/engine/bin/wineserver" "$own_home/engine/lib/wine/x86_64-unix/wine" "$own_bin/"*

# Build local checksummed T6SP-Mod fixture so real steam_mod_fetch/install/remove run offline
printf 'fake-t6sp-mod-exe' > "$own_home/mods/t6spmod/files/T6SP-Mod.exe"
printf 'fake-t6sp-mod-dll' > "$own_home/mods/t6spmod/files/t6sp-mod.dll"
{
  printf '%s %s T6SP-Mod.exe\n' "$(shasum -a 256 "$own_home/mods/t6spmod/files/T6SP-Mod.exe" | awk '{print $1}')" "$(stat -f %z "$own_home/mods/t6spmod/files/T6SP-Mod.exe")"
  printf '%s %s t6sp-mod.dll\n' "$(shasum -a 256 "$own_home/mods/t6spmod/files/t6sp-mod.dll" | awk '{print $1}')" "$(stat -f %z "$own_home/mods/t6spmod/files/t6sp-mod.dll")"
} > "$own_kit/payload/steam/mods/t6spmod.files"

make_bo2_dir() {
  local d=$1 lang=${2:-english}
  rm -rf "$d"
  mkdir -p "$d/sound" "$d/zone/all" "$d/zone/$lang" "$d/players"
  printf 'exe' > "$d/t6sp.exe"
  printf 'api' > "$d/steam_api.dll"
  printf '%s\r\nWIN_ERROR\r\nError\r\n' "$lang" > "$d/localization.txt"
  printf 'sabs' > "$d/sound/cmn_root.all.sabs"
  printf 'sabl' > "$d/sound/cmn_root.all.sabl"
  printf 'lang' > "$d/sound/cmn_root.$lang.sabs"
  printf 'pre'  > "$d/zone/all/code_pre_gfx.ff"
  printf 'post' > "$d/zone/all/code_post_gfx.ff"
}

run_own_bo2() {   # <part> <dir> <expect_exe> [extra env...]
  local part=$1 gdir=$2 exp=$3; shift 3
  rm -f "$own_tmp/ps.cnt" "$own_tmp/wine.log"
  : > "$own_home/logs/own-bo2-$part.log"
  env -i PATH="$own_bin:/usr/bin:/bin" HOME="$own_tmp" SIL_HOME="$own_home" \
    OWN_BO2_DIR="$gdir" OWN_PS_CNT="$own_tmp/ps.cnt" OWN_EXPECT_EXE="$exp" \
    GAME_MODE=0 X87=0 BO2_SCREEN=0 BO2_HW_PROFILE=0 BO2_SHARED_CACHE=0 CURSOR_FIX=0 DISPLAY_MODE=0 \
    "$@" /bin/bash "$own_kit/launch.sh" own "bo2-$part" >"$own_tmp/out" 2>"$own_tmp/err"
}

reset_own_reg() {
  printf 'WINE REGISTRY Version 2\n\n[Environment]\n' > "$own_home/prefix-steam/user.reg"
  printf 'WINE REGISTRY Version 2\n\n[Software\\\\Wine]\n' > "$own_home/prefix-steam/system.reg"
}

# 6a. Native XAudio2_7 for t6sp.exe (OWN_MOD_BO2=none) & T6SP-Mod.exe (OWN_MOD_BO2=t6spmod),
#     BO2_XAUDIO=0 removes override from BOTH executables, __t6sp/__T6SP-Mod & md_extra cleaned up.
own_game="$own_tmp/bo2-game"
make_bo2_dir "$own_game" english
reset_own_reg
: > "$own_game/__t6sp"
: > "$own_game/__T6SP-Mod"
run_own_bo2 sp "$own_game" t6sp.exe OWN_MOD_BO2=none BO2_XAUDIO=1
cmp -s "$own_xa_dll" "$own_home/prefix-steam/drive_c/windows/syswow64/xaudio2_7.dll"
grep -Fq '[Software\\Wine\\AppDefaults\\t6sp.exe\\DllOverrides]' "$own_home/prefix-steam/user.reg"
grep -Fq '"xaudio2_7"="native"' "$own_home/prefix-steam/user.reg"
[ ! -e "$own_game/__t6sp" ] && [ ! -e "$own_game/__T6SP-Mod" ]
grep -Fq 'BO2 preflight (mode=own:sp exe=t6sp.exe xaudio2_7=native lang=english cmn_root=ok' "$own_home/logs/own-bo2-sp.log"

# Launch with default T6SP-Mod.exe: sets T6SP-Mod.exe xaudio2_7=native and cleans up mod + __T6SP-Mod on exit
run_own_bo2 sp "$own_game" T6SP-Mod.exe BO2_XAUDIO=1
grep -Fq '[Software\\Wine\\AppDefaults\\T6SP-Mod.exe\\DllOverrides]' "$own_home/prefix-steam/user.reg"
grep -Fq 'BO2 preflight (mode=own:sp exe=T6SP-Mod.exe xaudio2_7=native lang=english cmn_root=ok' "$own_home/logs/own-bo2-sp.log"
[ ! -e "$own_game/T6SP-Mod.exe" ] && [ ! -e "$own_game/t6sp-mod.dll" ] && [ ! -e "$own_game/__T6SP-Mod" ]

# Verify md_extra=__T6SP-Mod is declared (and above wine stub created __T6SP-Mod during T6SP-Mod run and steam_mod_remove deleted it!)
(
  home="$own_home"
  . "$own_kit/tools/steam-mods.sh"
  steam_mod_def t6spmod
  [[ " $md_extra " == *" __T6SP-Mod "* ]]
)

# BO2_XAUDIO=0 must remove xaudio2_7=native from BOTH t6sp.exe AND T6SP-Mod.exe
run_own_bo2 sp "$own_game" T6SP-Mod.exe BO2_XAUDIO=0
! grep -Fq '"xaudio2_7"="native"' "$own_home/prefix-steam/user.reg"
grep -Fq 'BO2 preflight (mode=own:sp exe=T6SP-Mod.exe xaudio2_7=builtin lang=english cmn_root=ok' "$own_home/logs/own-bo2-sp.log"

# 6b. Mismatched localization.txt auto-repair (polish -> english) preserves lines 2..N & backs up once
printf 'polish\r\nWIN_ERROR\r\nCustomLine\r\n' > "$own_game/localization.txt"
rm -f "$own_game/localization.txt.sil-orig"
run_own_bo2 sp "$own_game" t6sp.exe OWN_MOD_BO2=none
[ "$(head -n 1 "$own_game/localization.txt" | tr -d '\r')" = english ]
grep -Fq 'CustomLine' "$own_game/localization.txt"
[ "$(head -n 1 "$own_game/localization.txt.sil-orig" | tr -d '\r')" = polish ]
grep -Fq 'BO2 offline auto-repair: localization.txt (polish -> english;' "$own_home/logs/own-bo2-sp.log"

# 6c. Missing localization.txt with non-English-only pack (spanish) auto-creates localization.txt using localization_mp.txt template
make_bo2_dir "$own_game" spanish
rm -f "$own_game/localization.txt"
printf 'english\r\nWIN_ERROR\r\nTemplateLine\r\n' > "$own_game/localization_mp.txt"
run_own_bo2 sp "$own_game" t6sp.exe OWN_MOD_BO2=none
[ "$(head -n 1 "$own_game/localization.txt" | tr -d '\r')" = spanish ]
grep -Fq 'TemplateLine' "$own_game/localization.txt"
grep -Fq 'BO2 offline auto-repair: localization.txt (missing -> spanish; missing localization.txt)' "$own_home/logs/own-bo2-sp.log"
grep -Fq 'BO2 preflight (mode=own:sp exe=t6sp.exe xaudio2_7=native lang=spanish cmn_root=ok' "$own_home/logs/own-bo2-sp.log"

# 6c-en. Missing localization.txt on English-only install MUST still create localization.txt
#        (both with localization_mp.txt template and standalone without any template)
make_bo2_dir "$own_game" english
rm -f "$own_game/localization.txt"
printf 'english\r\nWIN_ERROR\r\nEnglishTemplate\r\n' > "$own_game/localization_mp.txt"
run_own_bo2 sp "$own_game" t6sp.exe OWN_MOD_BO2=none
[ -f "$own_game/localization.txt" ]
[ "$(head -n 1 "$own_game/localization.txt" | tr -d '\r')" = english ]
grep -Fq 'EnglishTemplate' "$own_game/localization.txt"
grep -Fq 'BO2 offline auto-repair: localization.txt (missing -> english; missing localization.txt)' "$own_home/logs/own-bo2-sp.log"

make_bo2_dir "$own_game" english
rm -f "$own_game/localization.txt"
run_own_bo2 sp "$own_game" t6sp.exe OWN_MOD_BO2=none
[ -f "$own_game/localization.txt" ]
[ "$(head -n 1 "$own_game/localization.txt" | tr -d '\r')" = english ]
grep -Fq 'BO2 offline auto-repair: localization.txt (missing -> english; missing localization.txt)' "$own_home/logs/own-bo2-sp.log"

# 6c-sw. _Language Switcher template with wrong language OR 0-byte empty file must still write verified bo2_pick on line 1
make_bo2_dir "$own_game" english
rm -f "$own_game/localization.txt"
mkdir -p "$own_game/_Language Switcher/English"
printf 'polish\r\nWIN_ERROR\r\nSwitcherBody\r\n' > "$own_game/_Language Switcher/English/localization.txt"
run_own_bo2 sp "$own_game" t6sp.exe OWN_MOD_BO2=none
[ "$(head -n 1 "$own_game/localization.txt" | tr -d '\r')" = english ]
grep -Fq 'SwitcherBody' "$own_game/localization.txt"

make_bo2_dir "$own_game" english
rm -f "$own_game/localization.txt"
mkdir -p "$own_game/_Language Switcher/English"
: > "$own_game/_Language Switcher/English/localization.txt"
printf 'polish\r\nWIN_ERROR\r\nFallbackMpBody\r\n' > "$own_game/localization_mp.txt"
run_own_bo2 sp "$own_game" t6sp.exe OWN_MOD_BO2=none
[ "$(head -n 1 "$own_game/localization.txt" | tr -d '\r')" = english ]
grep -Fq 'FallbackMpBody' "$own_game/localization.txt"

# 6d. Symlinked localization.txt (broken lang OR dangling symlink) fails fast, preserves symlink,
#     and cleans up staged T6SP-Mod files when default T6SP-Mod is enabled
make_bo2_dir "$own_game" english
printf 'polish\r\n' > "$own_tmp/ext-loc.txt"
rm -f "$own_game/localization.txt"
ln -s "$own_tmp/ext-loc.txt" "$own_game/localization.txt"
if run_own_bo2 sp "$own_game" T6SP-Mod.exe; then
  echo "Expected symlinked broken localization.txt to fail fast" >&2; exit 1
fi
grep -Fq 'symlink' "$own_tmp/err"
[ "$(tr -d '\r\n' < "$own_tmp/ext-loc.txt")" = polish ]
[ ! -e "$own_game/T6SP-Mod.exe" ] && [ ! -e "$own_game/t6sp-mod.dll" ] && [ ! -e "$own_home/cache/own-bo2/mod-installed.list" ]

make_bo2_dir "$own_game" english
rm -f "$own_game/localization.txt"
ln -s "$own_tmp/does-not-exist-loc.txt" "$own_game/localization.txt"
if run_own_bo2 sp "$own_game" T6SP-Mod.exe; then
  echo "Expected dangling symlink localization.txt to fail fast" >&2; exit 1
fi
grep -Fq 'symlink' "$own_tmp/err"
[ -L "$own_game/localization.txt" ]
[ ! -e "$own_game/T6SP-Mod.exe" ] && [ ! -e "$own_game/t6sp-mod.dll" ]

# 6d-orig. Dangling or non-regular localization.txt.sil-orig must prevent overwriting localization.txt & clean up T6SP-Mod
make_bo2_dir "$own_game" english
printf 'polish\r\nWIN_ERROR\r\nOriginalBody\r\n' > "$own_game/localization.txt"
ln -s "$own_tmp/dangling-orig-target" "$own_game/localization.txt.sil-orig"
if run_own_bo2 sp "$own_game" T6SP-Mod.exe; then
  echo "Expected dangling localization.txt.sil-orig symlink to abort before overwriting localization.txt" >&2; exit 1
fi
grep -Fq 'localization.txt.sil-orig' "$own_tmp/err"
[ "$(head -n 1 "$own_game/localization.txt" | tr -d '\r')" = polish ]
grep -Fq 'OriginalBody' "$own_game/localization.txt"
[ ! -e "$own_tmp/dangling-orig-target" ]
[ ! -e "$own_game/T6SP-Mod.exe" ] && [ ! -e "$own_game/t6sp-mod.dll" ] && [ ! -e "$own_home/cache/own-bo2/mod-installed.list" ]

# 6e. Read-only folder with mismatched localization.txt fails cleanly with actionable message (no mktemp crash)
make_bo2_dir "$own_game" english
printf 'polish\r\n' > "$own_game/localization.txt"
chmod 555 "$own_game"
if run_own_bo2 sp "$own_game" t6sp.exe OWN_MOD_BO2=none; then
  chmod 755 "$own_game"
  echo "Expected read-only folder with broken localization.txt to fail fast" >&2; exit 1
fi
chmod 755 "$own_game"
grep -Fq 'not writable' "$own_tmp/err"

# 6f. Fail-fast preflight on missing sound/, cmn_root.all.{sabs,sabl}, cmn_root.<lang>.sabs, and Campaign code_post_gfx.ff
#     MUST clean up staged T6SP-Mod files when default T6SP-Mod is enabled
make_bo2_dir "$own_game" english
rm -rf "$own_game/sound"
if run_own_bo2 sp "$own_game" T6SP-Mod.exe; then exit 1; fi
grep -Fq 'missing its sound/ folder' "$own_tmp/err"
[ ! -e "$own_game/T6SP-Mod.exe" ] && [ ! -e "$own_game/t6sp-mod.dll" ] && [ ! -e "$own_home/cache/own-bo2/mod-installed.list" ]

make_bo2_dir "$own_game" english
: > "$own_game/sound/cmn_root.all.sabl"   # 0-byte sound bank must fail fast and clean up T6SP-Mod
if run_own_bo2 sp "$own_game" T6SP-Mod.exe; then exit 1; fi
grep -Fq 'cmn_root.all.sabl' "$own_tmp/err"
grep -Fq 'R_Init' "$own_tmp/err"
[ ! -e "$own_game/T6SP-Mod.exe" ] && [ ! -e "$own_game/t6sp-mod.dll" ] && [ ! -e "$own_home/cache/own-bo2/mod-installed.list" ]

make_bo2_dir "$own_game" english
rm -f "$own_game/sound/cmn_root.english.sabs"
if run_own_bo2 sp "$own_game" T6SP-Mod.exe; then exit 1; fi
grep -Fq 'cmn_root.english.sabs' "$own_tmp/err"
grep -Fq 'R_Init' "$own_tmp/err"
[ ! -e "$own_game/T6SP-Mod.exe" ] && [ ! -e "$own_game/t6sp-mod.dll" ] && [ ! -e "$own_home/cache/own-bo2/mod-installed.list" ]

make_bo2_dir "$own_game" english
rm -f "$own_game/zone/all/code_post_gfx.ff"
if run_own_bo2 sp "$own_game" T6SP-Mod.exe; then exit 1; fi
grep -Fq 'code_post_gfx.ff' "$own_tmp/err"
[ ! -e "$own_game/T6SP-Mod.exe" ] && [ ! -e "$own_game/t6sp-mod.dll" ] && [ ! -e "$own_home/cache/own-bo2/mod-installed.list" ]

# 6f-dir. Directories masquerading as required assets (cmn_root.all.sabs, code_pre_gfx.ff) must be rejected & clean up T6SP-Mod
make_bo2_dir "$own_game" english
rm -f "$own_game/sound/cmn_root.all.sabs"
mkdir -p "$own_game/sound/cmn_root.all.sabs"
if run_own_bo2 sp "$own_game" T6SP-Mod.exe; then exit 1; fi
grep -Fq 'cmn_root.all.sabs' "$own_tmp/err"
[ ! -e "$own_game/T6SP-Mod.exe" ] && [ ! -e "$own_game/t6sp-mod.dll" ] && [ ! -e "$own_home/cache/own-bo2/mod-installed.list" ]

make_bo2_dir "$own_game" english
rm -f "$own_game/zone/all/code_pre_gfx.ff"
mkdir -p "$own_game/zone/all/code_pre_gfx.ff"
if run_own_bo2 sp "$own_game" T6SP-Mod.exe; then exit 1; fi
grep -Fq 'code_pre_gfx.ff' "$own_tmp/err"
[ ! -e "$own_game/T6SP-Mod.exe" ] && [ ! -e "$own_game/t6sp-mod.dll" ] && [ ! -e "$own_home/cache/own-bo2/mod-installed.list" ]

# MP-only folder (no SP code_post_gfx.ff) must NOT false-fail on own bo2-mp
printf 'mpexe' > "$own_game/t6mp.exe"
printf 'mppost' > "$own_game/zone/all/code_post_gfx_mp.ff"
run_own_bo2 mp "$own_game" t6mp.exe OWN_MOD_BO2=none
grep -Fq 'BO2 preflight (mode=own:mp exe=t6mp.exe xaudio2_7=native lang=english cmn_root=ok' "$own_home/logs/own-bo2-mp.log"

# 6g. Symlinked OWN_BO2_DIR pointing to a >80-char physical folder maps a short drive letter & stays consistent
long_phys="$own_tmp/very_long_external_library_segment_one/very_long_segment_two/Call of Duty Black Ops II"
make_bo2_dir "$long_phys" english
[ "${#long_phys}" -gt 80 ]
ln -s "$long_phys" "$own_tmp/short-bo2"
run_own_bo2 sp "$own_tmp/short-bo2" T6SP-Mod.exe
[ -L "$own_home/prefix-steam/dosdevices/p:" ]
[ ! -e "$long_phys/T6SP-Mod.exe" ] && [ ! -e "$long_phys/t6sp-mod.dll" ]

# 6h. winpath.sh maps canonical /private/var/.../drive_c path back to C:\ when WINEPREFIX uses /var/... symlink
(
  . "$kit/tools/winpath.sh"
  WINEPREFIX="$own_home/prefix-steam"
  phys_c_game="$(cd -P -- "$WINEPREFIX/drive_c" && pwd -P)/Program Files (x86)/Steam/steamapps/common/Call of Duty Black Ops II"
  mkdir -p "$phys_c_game"
  [ "$(sil_winpath "$phys_c_game")" = 'C:\Program Files (x86)\Steam\steamapps\common\Call of Duty Black Ops II' ]
)
echo "Behavioral BO2 Own Files XAudio2_7, preflight/auto-repair, symlink/RO safety, and winpath tests passed"
