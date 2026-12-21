#!/bin/bash
# Offline unit & parity tests for unified DX12/CrossArch controllers,
# winebus.so SDL2 verification, Bash 3.2 trap/sync_module safety,
# <=16 GB VRAM clamping (MW4/BO6), and DX12 launcher hygiene.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
kit=${KIT:-$root/kit}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/crossarch-controllers.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# 1. Unit tests for sil_ca_setup_controller_env (with python3 absent and xcode-select failing)
empty_bin="$tmp/empty-bin"
mkdir -p "$empty_bin"
ln -s /usr/bin/env "$empty_bin/env"

run_ctrl_env() {
  env -i PATH="$empty_bin:/bin" "$@" /bin/bash -euo pipefail -c '
    . "'"$kit"'/tools/crossarch-controllers.sh"
    sil_ca_setup_controller_env
    printf "im=%s\n" "${SIL_INPUT_MONITORING-<unset>}"
    printf "bg=%s\n" "${SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS-<unset>}"
    printf "hidapi=%s\n" "${SDL_JOYSTICK_HIDAPI-<unset>}"
    printf "ps4=%s\n" "${SDL_JOYSTICK_HIDAPI_PS4-<unset>}"
    printf "ps4_rumble=%s\n" "${SDL_JOYSTICK_HIDAPI_PS4_RUMBLE-<unset>}"
    printf "ps5=%s\n" "${SDL_JOYSTICK_HIDAPI_PS5-<unset>}"
    printf "ps5_rumble=%s\n" "${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE-<unset>}"
    printf "switch=%s\n" "${SDL_JOYSTICK_HIDAPI_SWITCH-<unset>}"
  '
}

# 1a. SIL_INPUT_MONITORING=0 with no CLT / no python3 -> MUST NEVER force SDL_JOYSTICK_HIDAPI=0
out=$(run_ctrl_env SIL_INPUT_MONITORING=0 SIL_XCODE_SELECT_BIN=/nonexistent SIL_PYTHON3_BIN=/nonexistent)
printf '%s\n' "$out" | grep -Fxq 'im=0' || fail "1a im != 0: $out"
printf '%s\n' "$out" | grep -Fxq 'bg=1' || fail "1a bg != 1: $out"
printf '%s\n' "$out" | grep -Fxq 'hidapi=<unset>' || fail "1a hidapi forced: $out"
printf '%s\n' "$out" | grep -Fxq 'ps4=1' || fail "1a ps4 != 1: $out"
printf '%s\n' "$out" | grep -Fxq 'ps4_rumble=<unset>' || fail "1a ps4_rumble should default unset: $out"
printf '%s\n' "$out" | grep -Fxq 'ps5=1' || fail "1a ps5 != 1: $out"
printf '%s\n' "$out" | grep -Fxq 'ps5_rumble=<unset>' || fail "1a ps5_rumble should default unset: $out"
printf '%s\n' "$out" | grep -Fxq 'switch=1' || fail "1a switch != 1: $out"

# 1b. SIL_INPUT_MONITORING=1 with no CLT / no python3
out=$(run_ctrl_env SIL_INPUT_MONITORING=1 SIL_XCODE_SELECT_BIN=/nonexistent SIL_PYTHON3_BIN=/nonexistent)
printf '%s\n' "$out" | grep -Fxq 'im=1' || fail "1b im != 1: $out"
printf '%s\n' "$out" | grep -Fxq 'hidapi=<unset>' || fail "1b hidapi forced: $out"
printf '%s\n' "$out" | grep -Fxq 'ps4=1' || fail "1b ps4 != 1: $out"
printf '%s\n' "$out" | grep -Fxq 'ps4_rumble=<unset>' || fail "1b ps4_rumble should default unset: $out"
printf '%s\n' "$out" | grep -Fxq 'ps5_rumble=<unset>' || fail "1b ps5_rumble should default unset: $out"

# 1c. SIL_INPUT_MONITORING unset and xcode-select failing (no CLT installed) -> im=unknown, HIDAPI still enabled
out=$(run_ctrl_env SIL_XCODE_SELECT_BIN=/nonexistent SIL_PYTHON3_BIN=/nonexistent)
printf '%s\n' "$out" | grep -Fxq 'im=unknown' || fail "1c im != unknown: $out"
printf '%s\n' "$out" | grep -Fxq 'hidapi=<unset>' || fail "1c hidapi forced without CLT: $out"
printf '%s\n' "$out" | grep -Fxq 'ps4=1' || fail "1c ps4 != 1 without CLT: $out"

# 1d. Opt-in SIL_PS4_BT_RUMBLE=1 and SIL_PS5_BT_RUMBLE=1 (and explicit =0 stays unset)
out=$(run_ctrl_env SIL_INPUT_MONITORING=1 SIL_PS4_BT_RUMBLE=1 SIL_PS5_BT_RUMBLE=1)
printf '%s\n' "$out" | grep -Fxq 'ps4_rumble=1' || fail "1d ps4_rumble opt-in failed: $out"
printf '%s\n' "$out" | grep -Fxq 'ps5_rumble=1' || fail "1d ps5_rumble opt-in failed: $out"
out=$(run_ctrl_env SIL_INPUT_MONITORING=1 SIL_PS4_BT_RUMBLE=0 SIL_PS5_BT_RUMBLE=0)
printf '%s\n' "$out" | grep -Fxq 'ps4_rumble=<unset>' || fail "1d ps4_rumble=0 should stay unset: $out"
printf '%s\n' "$out" | grep -Fxq 'ps5_rumble=<unset>' || fail "1d ps5_rumble=0 should stay unset: $out"

# 1e. Explicit caller overrides SDL_JOYSTICK_HIDAPI_PS4/PS5_RUMBLE and SDL_JOYSTICK_HIDAPI=0 respected
out=$(run_ctrl_env SIL_INPUT_MONITORING=1 SDL_JOYSTICK_HIDAPI_PS4_RUMBLE=1 SDL_JOYSTICK_HIDAPI_PS5_RUMBLE=1)
printf '%s\n' "$out" | grep -Fxq 'ps4_rumble=1' || fail "1e explicit ps4_rumble override lost: $out"
printf '%s\n' "$out" | grep -Fxq 'ps5_rumble=1' || fail "1e explicit ps5_rumble override lost: $out"
out=$(run_ctrl_env SIL_INPUT_MONITORING=1 SIL_PS5_BT_RUMBLE=1 SDL_JOYSTICK_HIDAPI_PS5_RUMBLE=0)
printf '%s\n' "$out" | grep -Fxq 'ps5_rumble=0' || fail "1e explicit ps5_rumble=0 override lost: $out"
out=$(run_ctrl_env SIL_INPUT_MONITORING=1 SDL_JOYSTICK_HIDAPI=0)
printf '%s\n' "$out" | grep -Fxq 'hidapi=0' || fail "1e explicit SDL_JOYSTICK_HIDAPI=0 override lost: $out"
echo "PASS sil_ca_setup_controller_env (SIL_INPUT_MONITORING 0/1/unknown, no-CLT safe, PS4/PS5 rumble opt-in)"

# 2. Unit tests for sil_ca_winebus_has_sdl and sil_ca_controller_log_summary (including SIGPIPE safety under pipefail)
(
  . "$kit/tools/crossarch-controllers.sh"
  eng_miss="$tmp/eng-miss"
  eng_nosdl="$tmp/eng-nosdl"
  eng_sdl="$tmp/eng-sdl"
  eng_ros="$tmp/eng-ros"
  mkdir -p "$eng_miss" "$eng_nosdl/lib/wine/aarch64-unix" "$eng_sdl/lib/wine/aarch64-unix" "$eng_ros/lib/wine/x86_64-unix"
  if sil_ca_winebus_has_sdl "$eng_miss"; then fail "missing winebus.so accepted"; fi
  printf 'winebus_no_sdl_here\0' > "$eng_nosdl/lib/wine/aarch64-unix/winebus.so"
  if sil_ca_winebus_has_sdl "$eng_nosdl"; then fail "no-SDL winebus.so accepted"; fi
  # >256 KB binary with SDL_Init near start so grep -Fq closes pipe early (tests pipefail SIGPIPE safety)
  /usr/bin/python3 -I - "$eng_sdl/lib/wine/aarch64-unix/winebus.so" <<'PY'
import sys
with open(sys.argv[1], "wb") as f:
    f.write(b"\x00_SDL_Init\x00" + b"ABCD1234\x00" * 40000)
PY
  sil_ca_winebus_has_sdl "$eng_sdl" || fail "large SDL_Init winebus.so failed (possible SIGPIPE)"
  printf '\0_SDL_Init\0' > "$eng_ros/lib/wine/x86_64-unix/winebus.so"

  SIL_INPUT_MONITORING=1 sil_ca_setup_controller_env
  s_miss=$(SIL_CONTROLLERS="" sil_ca_controller_log_summary "$eng_miss")
  s_nosdl=$(SIL_CONTROLLERS="" sil_ca_controller_log_summary "$eng_nosdl")
  s_sdl=$(SIL_CONTROLLERS="" sil_ca_controller_log_summary "$eng_sdl")
  s_ros=$(SIL_CONTROLLERS="" sil_ca_controller_log_summary "$eng_ros")
  [ "$s_miss" = "input_mon=1 sdl_hidapi=auto ps4_rumble=0 ps5_rumble=0 winebus_sdl=missing" ] || fail "bad summary miss: $s_miss"
  [ "$s_nosdl" = "input_mon=1 sdl_hidapi=auto ps4_rumble=0 ps5_rumble=0 winebus_sdl=0" ] || fail "bad summary nosdl: $s_nosdl"
  [ "$s_sdl" = "input_mon=1 sdl_hidapi=auto ps4_rumble=0 ps5_rumble=0 winebus_sdl=1" ] || fail "bad summary sdl: $s_sdl"
  [ "$s_ros" = "input_mon=1 sdl_hidapi=auto ps4_rumble=0 ps5_rumble=0 winebus_sdl=1" ] || fail "bad summary ros: $s_ros"

  # Verify ps5_rumble=1 and sanitized SIL_CONTROLLERS forwarding (newlines/CR/tabs stripped in pure Bash 3.2)
  s_ctrl=$(SIL_CONTROLLERS=$'DualSense(054c:0ce6,BT,tcc=1)\nline2\tcol' SDL_JOYSTICK_HIDAPI_PS5_RUMBLE=1 sil_ca_controller_log_summary "$eng_sdl")
  [ "$s_ctrl" = "input_mon=1 sdl_hidapi=auto ps4_rumble=0 ps5_rumble=1 winebus_sdl=1 controllers=DualSense(054c:0ce6,BT,tcc=1)_line2_col" ] || fail "bad summary with SIL_CONTROLLERS: $s_ctrl"
)
echo "PASS sil_ca_winebus_has_sdl & sil_ca_controller_log_summary (incl. >256 KB pipefail SIGPIPE safety & SIL_CONTROLLERS)"

# 3. Static parity assertions across all 6 DX12 launchers + Rosetta lanes + native-wine.sh
launchers=(
  "$kit/mw4.sh"
  "$kit/bo7-kronos.sh"
  "$kit/mw19.sh"
  "$kit/tools/iw8mod.sh"
  "$kit/tools/bo6-crossarch.sh"
  "$kit/tools/coldwar-crossarch.sh"
)
for f in "${launchers[@]}"; do
  grep -Fq 'crossarch-controllers.sh' "$f" || fail "$f does not source crossarch-controllers.sh"
  grep -Fq 'sil_ca_setup_controller_env' "$f" || fail "$f does not call sil_ca_setup_controller_env"
  grep -Fq 'sil_ca_winebus_has_sdl' "$f" || fail "$f does not check sil_ca_winebus_has_sdl"
  if grep -Fq 'SDL_JOYSTICK_HIDAPI=0' "$f"; then
    fail "$f still forces SDL_JOYSTICK_HIDAPI=0"
  fi
done

reg_files=(
  "$kit/mw4.sh"
  "$kit/bo7-kronos.sh"
  "$kit/mw19.sh"
  "$kit/tools/iw8mod.sh"
  "$kit/tools/bo6-arm64.reg"
  "$kit/tools/coldwar-arm64.reg"
)
vidpids=(054c/05c4 054c/09cc 054c/0ba0 054c/0ce6 054c/0df2 057e/2006 057e/2007 057e/2008 057e/2009 057e/200e)
for f in "${reg_files[@]}"; do
  grep -Fq '"DisableHidraw"=dword:00000001' "$f" || fail "$f missing DisableHidraw=1"
  grep -Fq '"Enable SDL"=dword:00000001' "$f" || fail "$f missing Enable SDL=1"
  grep -Fq '"Map Controllers"=dword:00000001' "$f" || fail "$f missing Map Controllers=1"
  for vp in "${vidpids[@]}"; do
    grep -Fq "Services\\winebus\\Devices\\$vp]" "$f" || fail "$f missing Hidraw=0 key for $vp"
  done
done
# Verify BOTH CrossArch and Rosetta winebus blocks in iw8mod.sh have DisableHidraw=1
[ "$(grep -Fc '"DisableHidraw"=dword:00000001' "$kit/tools/iw8mod.sh")" -ge 2 ] ||
  fail "iw8mod.sh must set DisableHidraw=1 in both CrossArch and Rosetta registry blocks"

# Verify wineserver pre-launch restart parity (mw4 + bo6 stop before start; coldwar preserves T9 server)
awk '/mw4_stop_wineserver "\$WINESERVER"/{s=NR} /mw4_start_wineserver$/{if (s && NR-s<=2) ok=1} END{exit !ok}' "$kit/mw4.sh" ||
  fail "mw4.sh missing mw4_stop_wineserver before mw4_start_wineserver"
awk '/bo6_stop_wineserver "\$WINESERVER"/{s=NR} /bo6_start_wineserver "\$WINESERVER"/{if (s && NR-s<=2) ok=1} END{exit !ok}' "$kit/bo6.sh" ||
  fail "bo6.sh missing bo6_stop_wineserver before bo6_start_wineserver"
if grep -q 'coldwar_stop_wineserver' "$kit/coldwar.sh" && awk 'NR>45 && /coldwar_stop_wineserver/ && !/cleanup_coldwar/ { bad=1 } END { exit !bad }' <(sed -n '130,315p' "$kit/coldwar.sh"); then
  fail "coldwar.sh must NOT stop wineserver before launch (would break T9 Mod Manager)"
fi

# Verify SIL_REFLEX_APP isolation for MW19 vs IW8-Mod, and BO6 does not double-inject standalone Reflex dylib
[ "$(grep -Fc 'SIL_REFLEX_APP=mw19' "$kit/mw19.sh")" -ge 2 ] || fail "mw19.sh missing SIL_REFLEX_APP=mw19 on both lanes"
[ "$(grep -Fc 'SIL_REFLEX_APP=iw8mod' "$kit/tools/iw8mod.sh")" -ge 2 ] || fail "iw8mod.sh missing SIL_REFLEX_APP=iw8mod on both lanes"
if grep -Fq 'libdx12-reflex-sleep-arm64.dylib' "$kit/bo6.sh"; then
  fail "bo6.sh must not inject libdx12-reflex-sleep-arm64.dylib alongside libbo6-crossarch-arm64.dylib"
fi

# Verify BO7 maxfps precedence, restore-before-restore-gamma order, and native-wine.sh fixes
grep -Fq '${STEAM_BO7_MAXFPS:-${BO7_MAX_FPS:-${MAXFPS:-}}}' "$kit/bo7-kronos.sh" ||
  fail "bo7-kronos.sh missing STEAM_BO7_MAXFPS precedence"
awk '
  /^bo7_stop\(\)/ { in_stop=1 }
  in_stop && /^}/ { in_stop=0 }
  in_stop && /" restore / { r=NR }
  in_stop && /" restore-gamma/ { rg=NR }
  END { exit !(r && rg && r < rg) }
' "$kit/bo7-kronos.sh" || fail "bo7_stop must run displaymode restore BEFORE restore-gamma"
grep -Fq '_nvngx.so' "$kit/tools/native-wine.sh" || fail "native-wine.sh missing _nvngx.so symlink"
grep -Fq 'codesign' "$kit/tools/native-wine.sh" || fail "native-wine.sh missing codesign for winecoreaudio.so"
grep -Fq 'COLDWAR_MSYNC_FIX' "$kit/tools/coldwar-crossarch.sh" || fail "coldwar-crossarch.sh missing COLDWAR_MSYNC_FIX opt-out"
echo "PASS 6-launcher controller parity, registry keys, wineserver hygiene, SIL_REFLEX_APP, BO7 order, and native-wine.sh"

# 4. Behavioral test: subshell *_sync_module runs cleanly under set -uo pipefail with zero unbound variable stderr
for pair in "mw4_sync_module:$kit/mw4.sh" "bo7_sync_module:$kit/bo7-kronos.sh" "sil_iw8_sync_module:$kit/tools/iw8mod.sh"; do
  fn=${pair%%:*}
  src_file=${pair#*:}
  err_log="$tmp/$fn.err"
  /bin/bash -uo pipefail -c '
    eval "$(sed -n "/^'"$fn"'() (/,/^)/p" "'"$src_file"'")"
    declare -F "'"$fn"'" >/dev/null || exit 99
    mkdir -p "'"$tmp"'/sync-'"$fn"'"
    printf "payload-v1\n" > "'"$tmp"'/sync-'"$fn"'/src"
    ("'"$fn"'" "'"$tmp"'/sync-'"$fn"'/src" "'"$tmp"'/sync-'"$fn"'/dst")
    cmp -s "'"$tmp"'/sync-'"$fn"'/src" "'"$tmp"'/sync-'"$fn"'/dst"
  ' 2>"$err_log"
  [ ! -s "$err_log" ] || fail "$fn emitted stderr under set -uo pipefail: $(cat "$err_log")"
done
echo "PASS mw4_sync_module / bo7_sync_module / sil_iw8_sync_module subshell traps clean under set -uo pipefail"

# 5. Behavioral test: Cold War coldwar_server degrades gracefully with COLDWAR_MSYNC_FIX=0 or missing dylib
(
  cw_ws="$tmp/cw-ws"
  cw_log="$tmp/cw-ws.log"
  cw_out="$tmp/cw-ws.calls"
  cat > "$cw_ws" <<'SH'
#!/bin/bash
printf 'dyld=%s args=%s\n' "${DYLD_INSERT_LIBRARIES:-}" "$*" >> "$CW_OUT"
exit 0
SH
  chmod +x "$cw_ws"
  . "$kit/tools/coldwar-crossarch.sh"
  export CW_OUT="$cw_out"
  kit="$tmp/empty-kit" log="$cw_log" WINESERVER="$cw_ws" cw_server_started=0
  mkdir -p "$kit"
  : > "$cw_out"
  coldwar_server
  [ "$cw_server_started" = 1 ] || fail "coldwar_server did not set cw_server_started when dylib missing"
  grep -Fxq 'dyld= args=-p5' "$cw_out" || fail "unexpected coldwar_server call: $(cat "$cw_out")"
)
echo "PASS coldwar_server degrades cleanly when COLDWAR_MSYNC_FIX=0 or msync dylib is absent"

# 6. Behavioral test: <=16 GB always-on VideoMemoryScale clamp in MW4 and BO6 (never throttles >=24 GB or *_PERF_TUNE=0)
#    plus MW4_AIM_INPUT / SIL_CONTROLLER_CONNECTED EnableGamepad seeding & enforcement (pure stock /usr/bin/perl).
sed -n '/^# MW4_TUNE_PERL_BEGIN$/,/^# MW4_TUNE_PERL_END$/p' "$kit/mw4.sh" > "$tmp/mw4-tune.pl"
[ -s "$tmp/mw4-tune.pl" ] || fail "could not extract MW4_TUNE_PERL_BEGIN..MW4_TUNE_PERL_END from kit/mw4.sh"

for spec in "12:1:0.450000:1" "16:1:0.550000:1" "16:1:0.850000:0" "24:2:0.850000:1"; do
  IFS=: read -r ram tier want tune <<< "$spec"
  pfx="$tmp/mw4-clamp-$ram-$tune"
  players="$pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
  mkdir -p "$players/player"
  live="$players/s.1.0.cod26.txt"
  printf '1\n\nShaderQuality@0;19450;7764 = Low\nShadingQuality@0;14472;11445 = Low\nVideoMemoryScaleMP@0;59710;7707 = 0.850000 // 0.000000 to 2.000000\n' > "$live"
  # Run once with tune=1 to establish the real hardware preset stamp, then simulate
  # the game bumping VideoMemoryScaleMP back to 0.850000 so only the always-on clamp runs.
  /usr/bin/perl "$tmp/mw4-tune.pl" "$pfx" 1920 1080 "$ram" 16 8 "$tier" 1 1 1 auto 1 160
  printf '1\n\nShaderQuality@0;19450;7764 = Low\nShadingQuality@0;14472;11445 = Low\nVideoMemoryScaleMP@0;59710;7707 = 0.850000 // 0.000000 to 2.000000\n' > "$live"
  /usr/bin/perl "$tmp/mw4-tune.pl" "$pfx" 1920 1080 "$ram" 16 8 "$tier" 1 1 1 auto "$tune" 160
  grep -Fq "VideoMemoryScaleMP@0;59710;7707 = $want" "$live" ||
    fail "MW4 clamp ram=$ram tune=$tune expected $want, got: $(cat "$live")"
done

# 6b. Behavioral test: MW4_AIM_INPUT + SIL_CONTROLLER_CONNECTED on */g.cod26.1.0.l.txt
#     (including decoupling from .sil-mw4-preset-v1 / .sil-mw4-profile-preset-v1 / MW4_PERF_TUNE=0
#     and fresh-prefix Launch #1 -> Launch #2 deferral via dedicated .sil-mw4-aim-auto-v1 stamp).
aim_pfx="$tmp/mw4-aim"
aim_sub="$aim_pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players/76561198000000001"
mkdir -p "$aim_sub"
aim_file="$aim_sub/g.cod26.1.0.l.txt"
# Case 1: Fresh prefix Launch #1 (g.cod26.1.0.l.txt absent) must NOT burn .sil-mw4-aim-auto-v1
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_pfx" 1920 1080 16 16 8 1 1 1 1 auto 1 160
[ ! -e "$aim_pfx/.sil-mw4-aim-auto-v1" ] || fail "MW4 auto aim burned .sil-mw4-aim-auto-v1 before g.cod26.1.0.l.txt existed"
# Launch #2 once g.cod26.1.0.l.txt appears -> seeds EnableGamepad@0 = true and writes .sil-mw4-aim-auto-v1
printf '1\n\nEnableGamepad@0;57752;48403 = false\nEnableGamepadHandheld@0;57752;20945 = true\nAudioMixPreset@0;5555;35888 = headphones\n' > "$aim_file"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_pfx" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -Fq 'EnableGamepad@0;57752;48403 = true' "$aim_file" || fail "MW4 auto aim seed did not enable gamepad: $(cat "$aim_file")"
grep -Fq 'EnableGamepadHandheld@0;57752;20945 = true' "$aim_file" || fail "MW4 auto aim touched EnableGamepadHandheld"
[ -f "$aim_pfx/.sil-mw4-aim-auto-v1" ] || fail "MW4 auto aim did not write .sil-mw4-aim-auto-v1"
# Subsequent run in auto mode must NOT clobber player switching back to false
printf '1\n\nEnableGamepad@0;57752;48403 = false\nEnableGamepadHandheld@0;57752;20945 = true\n' > "$aim_file"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_pfx" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -Fq 'EnableGamepad@0;57752;48403 = false' "$aim_file" || fail "MW4 auto aim clobbered player choice on repeat launch"
# Explicit MW4_AIM_INPUT=controller enforces true; explicit MW4_AIM_INPUT=mouse enforces false
SIL_CONTROLLER_CONNECTED=0 MW4_AIM_INPUT=controller /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_pfx" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -Fq 'EnableGamepad@0;57752;48403 = true' "$aim_file" || fail "MW4_AIM_INPUT=controller did not enforce true"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=mouse /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_pfx" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -Fq 'EnableGamepad@0;57752;48403 = false' "$aim_file" || fail "MW4_AIM_INPUT=mouse did not enforce false"

# Case 2: Existing prefix with legacy .sil-mw4-preset-v1 AND .sil-mw4-profile-preset-v1 already stamped
#         (upgraders / returning players who ran MW4 before plugging in a controller) -> MUST flip false -> true once.
aim_exist="$tmp/mw4-aim-existing"
aim_exist_sub="$aim_exist/drive_c/users/player/AppData/Local/Activision/Call of Duty/players/76561198000000002"
mkdir -p "$aim_exist_sub"
printf 'mw4-v1:M1:16g:16g:t1:8p\n' > "$aim_exist/.sil-mw4-preset-v1"
printf 'mw4-profile-v1:M1:16g:16g:t1:8p\n' > "$aim_exist/.sil-mw4-profile-preset-v1"
printf '1\n\nEnableGamepad@0;57752;48403 = false\nEnableGamepadHandheld@0;57752;20945 = true\n' > "$aim_exist_sub/g.cod26.1.0.l.txt"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_exist" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -Fq 'EnableGamepad@0;57752;48403 = true' "$aim_exist_sub/g.cod26.1.0.l.txt" ||
  fail "MW4 auto aim failed on existing stamped prefix: $(cat "$aim_exist_sub/g.cod26.1.0.l.txt")"
[ -f "$aim_exist/.sil-mw4-aim-auto-v1" ] || fail "MW4 auto aim missing .sil-mw4-aim-auto-v1 on existing prefix"
# Manual switch back to false is preserved on subsequent launch
printf '1\n\nEnableGamepad@0;57752;48403 = false\n' > "$aim_exist_sub/g.cod26.1.0.l.txt"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_exist" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -Fq 'EnableGamepad@0;57752;48403 = false' "$aim_exist_sub/g.cod26.1.0.l.txt" ||
  fail "MW4 auto aim clobbered manual false on existing prefix repeat launch"

# Case 3: MW4_PERF_TUNE=0 (perf_tune=0) -> MUST still flip false -> true once when controller connected
aim_notune="$tmp/mw4-aim-notune"
aim_notune_sub="$aim_notune/drive_c/users/player/AppData/Local/Activision/Call of Duty/players/76561198000000003"
mkdir -p "$aim_notune_sub"
printf '1\n\nEnableGamepad@0;57752;48403 = false\n' > "$aim_notune_sub/g.cod26.1.0.l.txt"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_notune" 1920 1080 16 16 8 1 1 1 1 auto 0 160
grep -Fq 'EnableGamepad@0;57752;48403 = true' "$aim_notune_sub/g.cod26.1.0.l.txt" ||
  fail "MW4 auto aim failed with MW4_PERF_TUNE=0: $(cat "$aim_notune_sub/g.cod26.1.0.l.txt")"
[ -f "$aim_notune/.sil-mw4-aim-auto-v1" ] || fail "MW4 auto aim missing .sil-mw4-aim-auto-v1 with MW4_PERF_TUNE=0"
echo "PASS MW4_AIM_INPUT + SIL_CONTROLLER_CONNECTED (fresh defer, existing stamped prefix, MW4_PERF_TUNE=0, no-clobber, explicit controller/mouse)"

# 6c. Behavioral test: MW4 GameInputRedist.dll default disablement + MW4_DISABLE_GAMEINPUT=0 opt-out
#     (both WINEDLLOVERRIDES and HKLM\SOFTWARE\Microsoft\GameInputRedist\Exe\sp26-cod.exe quirk key)
sed -n '/^  local crt_prefix="C:\\\\mw4" mw4_gameinput_ov=""$/,/^  export WINEDLLOVERRIDES=/p' "$kit/mw4.sh" > "$tmp/mw4-gi-ov.sh"
sed -n '/^  if \[ "\${MW4_DISABLE_GAMEINPUT:-1}" != 0 \]; then$/,/^  fi$/p' "$kit/mw4.sh" |
  awk '/DisableGameInput/{seen=1} {buf=buf $0 "\n"} /^  fi$/{if (seen) {printf "%s", buf; exit} buf=""}' > "$tmp/mw4-gi-reg.sh"
[ -s "$tmp/mw4-gi-ov.sh" ] || fail "could not extract MW4 GameInput WINEDLLOVERRIDES block from kit/mw4.sh"
[ -s "$tmp/mw4-gi-reg.sh" ] || fail "could not extract MW4 GameInput registry block from kit/mw4.sh"

gi_def_out=$(env -i PATH=/usr/bin:/bin /bin/bash -eu -c '
  sp26_sub="sp26" reg_file="'"$tmp/gi-def.reg"'"
  : > "$reg_file"
  f() { . "'"$tmp/mw4-gi-ov.sh"'"; . "'"$tmp/mw4-gi-reg.sh"'"; printf "%s\n" "$WINEDLLOVERRIDES"; }
  f
')
printf '%s\n' "$gi_def_out" | grep -Fq '*gameinputredist=d;gameinputredist=d;gameinput=d;' ||
  fail "MW4 default WINEDLLOVERRIDES missing GameInput disable overrides: $gi_def_out"
grep -Fq '[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\GameInputRedist\Exe\sp26-cod.exe]' "$tmp/gi-def.reg" ||
  fail "MW4 default reg missing GameInputRedist quirk key: $(cat "$tmp/gi-def.reg")"
grep -Fq '"DisableGameInput"=dword:00000001' "$tmp/gi-def.reg" ||
  fail "MW4 default reg missing DisableGameInput=1: $(cat "$tmp/gi-def.reg")"

gi_off_out=$(env -i PATH=/usr/bin:/bin MW4_DISABLE_GAMEINPUT=0 /bin/bash -eu -c '
  sp26_sub="sp26" reg_file="'"$tmp/gi-off.reg"'"
  : > "$reg_file"
  f() { . "'"$tmp/mw4-gi-ov.sh"'"; . "'"$tmp/mw4-gi-reg.sh"'"; printf "%s\n" "$WINEDLLOVERRIDES"; }
  f
')
if printf '%s\n' "$gi_off_out" | grep -Fqi 'gameinput'; then
  fail "MW4_DISABLE_GAMEINPUT=0 unexpectedly disabled GameInput in WINEDLLOVERRIDES: $gi_off_out"
fi
grep -Fq '[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\GameInputRedist\Exe\sp26-cod.exe]' "$tmp/gi-off.reg" ||
  fail "MW4_DISABLE_GAMEINPUT=0 reg missing GameInputRedist quirk key: $(cat "$tmp/gi-off.reg")"
grep -Fq '"DisableGameInput"=dword:00000000' "$tmp/gi-off.reg" ||
  fail "MW4_DISABLE_GAMEINPUT=0 reg missing DisableGameInput=0: $(cat "$tmp/gi-off.reg")"
# Confirm the GameInput reg block is written before ca_reg_sig digests $reg_file (auto-applies to existing prefixes)
awk '/DisableGameInput/{gi=NR} /ca_reg_sig=\$\(sil_digest_files "\$reg_file"/{sig=NR} END{exit !(gi && sig && gi < sig)}' "$kit/mw4.sh" ||
  fail "kit/mw4.sh must append DisableGameInput to reg_file BEFORE sil_digest_files computes ca_reg_sig"
echo "PASS MW4 GameInputRedist disablement (WINEDLLOVERRIDES + DisableGameInput registry quirk + MW4_DISABLE_GAMEINPUT=0 opt-out)"

(
  . "$kit/tools/bo6-profile.sh"
  for stamp_ver in v3 v2; do
    for spec in "12:0.450000:1" "16:0.650000:1" "16:0.850000:0" "24:0.850000:1"; do
      IFS=: read -r ram want tune <<< "$spec"
      pfx="$tmp/bo6-clamp-$stamp_ver-$ram-$tune"
      pdir="$pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
      mkdir -p "$pdir"
      printf 'VideoMemoryScale@0;59710 = 0.850000 // 0.000000 to 2.000000\nShaderQuality@0;19450 = Low // one of [Default, Medium, Low]\n' > "$pdir/s.1.0.cod24.txt"
      # Test both steady-state v3 stamp AND v2->v3 migration launch for <=16GB clamp safety
      printf 'bo6-%s:M1:%sg:16g:s160:t1:8p:w6:v%s\n' "$stamp_ver" "$ram" "$([ "$ram" = 12 ] && echo 0.450000 || ([ "$ram" = 16 ] && echo 0.480000 || echo 0.600000))" > "$pfx/.sil-bo6-preset-$stamp_ver"
      printf 'bo6-audio-v1\n' > "$pfx/.sil-bo6-profile-preset-v1"
      mem_gb=$ram gpu_cores=16 pcores=8 chip_gen=1 gpu_score=160 gpu_tier=1
      cfg_w=1920 cfg_h=1080 cfg_hz=60 D3DM_MTL4=1 D3DM_ENABLE_METALFX=1
      BO6_PERF_TUNE=$tune BO6_VRAM_SCALE= bo6_tune_prefix "$pfx"
      grep -Fq "VideoMemoryScale@0;59710 = $want " "$pdir/s.1.0.cod24.txt" ||
        fail "BO6 clamp ($stamp_ver) ram=$ram tune=$tune expected $want, got: $(cat "$pdir/s.1.0.cod24.txt")"
    done
  done
)
echo "PASS always-on <=16 GB VideoMemoryScale clamp in MW4 and BO6 (preserves >=24 GB and *_PERF_TUNE=0)"

echo "ALL crossarch-controllers checks passed"
