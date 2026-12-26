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
    printf "use_labels=%s\n" "${SDL_GAMECONTROLLER_USE_BUTTON_LABELS-<unset>}"
    printf "hidapi=%s\n" "${SDL_JOYSTICK_HIDAPI-<unset>}"
    printf "ps3=%s\n" "${SDL_JOYSTICK_HIDAPI_PS3-<unset>}"
    printf "ps4=%s\n" "${SDL_JOYSTICK_HIDAPI_PS4-<unset>}"
    printf "ps4_rumble=%s\n" "${SDL_JOYSTICK_HIDAPI_PS4_RUMBLE-<unset>}"
    printf "ps5=%s\n" "${SDL_JOYSTICK_HIDAPI_PS5-<unset>}"
    printf "ps5_rumble=%s\n" "${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE-<unset>}"
    printf "switch=%s\n" "${SDL_JOYSTICK_HIDAPI_SWITCH-<unset>}"
    printf "joy_cons=%s\n" "${SDL_JOYSTICK_HIDAPI_JOY_CONS-<unset>}"
    printf "combine_jc=%s\n" "${SDL_JOYSTICK_HIDAPI_COMBINE_JOY_CONS-<unset>}"
    printf "gamecube=%s\n" "${SDL_JOYSTICK_HIDAPI_GAMECUBE-<unset>}"
    printf "stadia=%s\n" "${SDL_JOYSTICK_HIDAPI_STADIA-<unset>}"
    printf "luna=%s\n" "${SDL_JOYSTICK_HIDAPI_LUNA-<unset>}"
    printf "xbox=%s\n" "${SDL_JOYSTICK_HIDAPI_XBOX-<unset>}"
    printf "mfi=%s\n" "${SDL_JOYSTICK_MFI-<unset>}"
    printf "iokit=%s\n" "${SDL_JOYSTICK_IOKIT-<unset>}"
  '
}

# 1a. SIL_INPUT_MONITORING=0 with no CLT / no python3 -> MUST NEVER force SDL_JOYSTICK_HIDAPI=0
out=$(run_ctrl_env SIL_INPUT_MONITORING=0 SIL_XCODE_SELECT_BIN=/nonexistent SIL_PYTHON3_BIN=/nonexistent)
printf '%s\n' "$out" | grep -Fxq 'im=0' || fail "1a im != 0: $out"
printf '%s\n' "$out" | grep -Fxq 'bg=1' || fail "1a bg != 1: $out"
printf '%s\n' "$out" | grep -Fxq 'use_labels=0' || fail "1a use_labels != 0: $out"
printf '%s\n' "$out" | grep -Fxq 'hidapi=<unset>' || fail "1a hidapi forced: $out"
printf '%s\n' "$out" | grep -Fxq 'ps3=1' || fail "1a ps3 != 1: $out"
printf '%s\n' "$out" | grep -Fxq 'ps4=1' || fail "1a ps4 != 1: $out"
printf '%s\n' "$out" | grep -Fxq 'ps4_rumble=<unset>' || fail "1a ps4_rumble should default unset: $out"
printf '%s\n' "$out" | grep -Fxq 'ps5=1' || fail "1a ps5 != 1: $out"
printf '%s\n' "$out" | grep -Fxq 'ps5_rumble=<unset>' || fail "1a ps5_rumble should default unset: $out"
printf '%s\n' "$out" | grep -Fxq 'switch=1' || fail "1a switch != 1: $out"
printf '%s\n' "$out" | grep -Fxq 'joy_cons=1' || fail "1a joy_cons != 1: $out"
printf '%s\n' "$out" | grep -Fxq 'combine_jc=1' || fail "1a combine_jc != 1: $out"
printf '%s\n' "$out" | grep -Fxq 'gamecube=1' || fail "1a gamecube != 1: $out"
printf '%s\n' "$out" | grep -Fxq 'stadia=1' || fail "1a stadia != 1: $out"
printf '%s\n' "$out" | grep -Fxq 'luna=1' || fail "1a luna != 1: $out"
printf '%s\n' "$out" | grep -Fxq 'xbox=1' || fail "1a xbox != 1: $out"
printf '%s\n' "$out" | grep -Fxq 'mfi=<unset>' || fail "1a SDL_JOYSTICK_MFI should stay unset: $out"
printf '%s\n' "$out" | grep -Fxq 'iokit=<unset>' || fail "1a SDL_JOYSTICK_IOKIT should stay unset: $out"

# 1b. SIL_INPUT_MONITORING=1 with no CLT / no python3
out=$(run_ctrl_env SIL_INPUT_MONITORING=1 SIL_XCODE_SELECT_BIN=/nonexistent SIL_PYTHON3_BIN=/nonexistent)
printf '%s\n' "$out" | grep -Fxq 'im=1' || fail "1b im != 1: $out"
printf '%s\n' "$out" | grep -Fxq 'use_labels=0' || fail "1b use_labels != 0: $out"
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

# 1e. Explicit caller overrides SDL_JOYSTICK_HIDAPI_PS4/PS5_RUMBLE, SDL_JOYSTICK_HIDAPI=0 master opt-out,
#     per-driver opt-outs, and SIL_NINTENDO_BUTTON_LABELS / SDL_GAMECONTROLLER_USE_BUTTON_LABELS precedence
out=$(run_ctrl_env SIL_INPUT_MONITORING=1 SDL_JOYSTICK_HIDAPI_PS4_RUMBLE=1 SDL_JOYSTICK_HIDAPI_PS5_RUMBLE=1)
printf '%s\n' "$out" | grep -Fxq 'ps4_rumble=1' || fail "1e explicit ps4_rumble override lost: $out"
printf '%s\n' "$out" | grep -Fxq 'ps5_rumble=1' || fail "1e explicit ps5_rumble override lost: $out"
out=$(run_ctrl_env SIL_INPUT_MONITORING=1 SIL_PS5_BT_RUMBLE=1 SDL_JOYSTICK_HIDAPI_PS5_RUMBLE=0)
printf '%s\n' "$out" | grep -Fxq 'ps5_rumble=0' || fail "1e explicit ps5_rumble=0 override lost: $out"
out=$(run_ctrl_env SIL_INPUT_MONITORING=1 SDL_JOYSTICK_HIDAPI=0)
printf '%s\n' "$out" | grep -Fxq 'hidapi=0' || fail "1e explicit SDL_JOYSTICK_HIDAPI=0 override lost: $out"
printf '%s\n' "$out" | grep -Fxq 'use_labels=0' || fail "1e use_labels should still default 0 under SDL_JOYSTICK_HIDAPI=0: $out"
for k in ps3 ps4 ps5 switch joy_cons combine_jc gamecube stadia luna xbox; do
  printf '%s\n' "$out" | grep -Fxq "${k}=<unset>" || fail "1e ${k} forced despite SDL_JOYSTICK_HIDAPI=0: $out"
done
out=$(run_ctrl_env SIL_INPUT_MONITORING=1 SDL_JOYSTICK_HIDAPI_XBOX=0 SDL_JOYSTICK_HIDAPI_PS3=0)
printf '%s\n' "$out" | grep -Fxq 'xbox=0' || fail "1e explicit SDL_JOYSTICK_HIDAPI_XBOX=0 override lost: $out"
printf '%s\n' "$out" | grep -Fxq 'ps3=0' || fail "1e explicit SDL_JOYSTICK_HIDAPI_PS3=0 override lost: $out"
out=$(run_ctrl_env SIL_INPUT_MONITORING=1 SIL_NINTENDO_BUTTON_LABELS=1)
printf '%s\n' "$out" | grep -Fxq 'use_labels=1' || fail "1e SIL_NINTENDO_BUTTON_LABELS=1 failed: $out"
out=$(run_ctrl_env SIL_INPUT_MONITORING=1 SIL_NINTENDO_BUTTON_LABELS=1 SDL_GAMECONTROLLER_USE_BUTTON_LABELS=0)
printf '%s\n' "$out" | grep -Fxq 'use_labels=0' || fail "1e explicit SDL_GAMECONTROLLER_USE_BUTTON_LABELS=0 lost: $out"
out=$(run_ctrl_env SIL_INPUT_MONITORING=1 SIL_NINTENDO_BUTTON_LABELS=0 SDL_GAMECONTROLLER_USE_BUTTON_LABELS=1)
printf '%s\n' "$out" | grep -Fxq 'use_labels=1' || fail "1e explicit SDL_GAMECONTROLLER_USE_BUTTON_LABELS=1 lost: $out"
echo "PASS sil_ca_setup_controller_env (SIL_INPUT_MONITORING 0/1/unknown, no-CLT safe, expanded HIDAPI, button labels, PS4/PS5 rumble opt-in)"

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
# Verify IW8-Mod CrossArch-only winebus registry block has DisableHidraw=1 (single lane; Rosetta removed)
[ "$(grep -Fc '"DisableHidraw"=dword:00000001' "$kit/tools/iw8mod.sh")" -eq 1 ] ||
  fail "iw8mod.sh must set DisableHidraw=1 in its single CrossArch registry block"

# Verify wineserver pre-launch restart parity (mw4 + bo6 stop before start; coldwar preserves T9 server)
awk '/mw4_stop_wineserver "\$WINESERVER"/{s=NR} /mw4_start_wineserver$/{if (s && NR-s<=2) ok=1} END{exit !ok}' "$kit/mw4.sh" ||
  fail "mw4.sh missing mw4_stop_wineserver before mw4_start_wineserver"
awk '/bo6_stop_wineserver "\$WINESERVER"/{s=NR} /bo6_start_wineserver "\$WINESERVER"/{if (s && NR-s<=2) ok=1} END{exit !ok}' "$kit/bo6.sh" ||
  fail "bo6.sh missing bo6_stop_wineserver before bo6_start_wineserver"
if grep -q 'coldwar_stop_wineserver' "$kit/coldwar.sh" && awk 'NR>45 && /coldwar_stop_wineserver/ && !/cleanup_coldwar/ { bad=1 } END { exit !bad }' <(sed -n '130,315p' "$kit/coldwar.sh"); then
  fail "coldwar.sh must NOT stop wineserver before launch (would break T9 Mod Manager)"
fi

# Verify SIL_REFLEX_APP isolation for MW19 (2 lanes) vs IW8-Mod (CrossArch-only 1 lane),
# and BO6 only gates libdx12-reflex-sleep-arm64.dylib on [ "$bo6_use_t10" = 1 ] while excluding sp24-cod.exe (Inv #13)
[ "$(grep -Fc 'SIL_REFLEX_APP=mw19' "$kit/mw19.sh")" -ge 2 ] || fail "mw19.sh missing SIL_REFLEX_APP=mw19 on both lanes"
[ "$(grep -Fc 'SIL_REFLEX_APP=iw8mod' "$kit/tools/iw8mod.sh")" -eq 1 ] || fail "iw8mod.sh missing SIL_REFLEX_APP=iw8mod on its CrossArch lane"
if grep -Fq 'libdx12-reflex-sleep-arm64.dylib' "$kit/bo6.sh"; then
  awk '
    /if \[ "\$bo6_use_t10" = 1 \].*-f "\$reflex_dylib"/ { in_gate=1 }
    in_gate && /bo6_dyld=.*\$reflex_dylib/ { gated_ok=1 }
    in_gate && /^[[:space:]]*fi[[:space:]]*$/ { in_gate=0 }
    !in_gate && /bo6_dyld=.*(\$reflex_dylib|libdx12-reflex-sleep-arm64\.dylib)/ { bad=1 }
    /SIL_REFLEX_EXE=/ {
      has_exe=1
      if ($0 ~ /sp24-cod\.exe/) bad_sp24=1
    }
    END { exit !(gated_ok && has_exe && !bad && !bad_sp24) }
  ' "$kit/bo6.sh" ||
    fail "bo6.sh must gate \$reflex_dylib strictly on [ \"\$bo6_use_t10\" = 1 ] and exclude sp24-cod.exe from SIL_REFLEX_EXE"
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
#     (per-profile $profile_dir/.sil-mw4-aim-auto-v1 tracking: preserves deliberate existing
#     Mouse & Keyboard preferences on upgrade, stamps ALL pre-existing profile dirs during
#     baseline discovery even when g.cod26.1.0.l.txt or EnableGamepad@0 is missing/unreadable,
#     auto-enables brand-new post-baseline profiles once when a controller is connected,
#     tracks multiple profiles independently, and stays decoupled from MW4_PERF_TUNE=0).
aim_pfx="$tmp/mw4-aim"
aim_players="$aim_pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
aim_sub="$aim_players/76561198000000001"
mkdir -p "$aim_players"
aim_file="$aim_sub/g.cod26.1.0.l.txt"
# Case 1: Fresh prefix Launch #1 (no profile dirs exist yet, even if s.1.0.cod26.txt stamps .sil-mw4-preset-v7)
#         establishes .sil-mw4-aim-per-profile-v1; a newly created post-baseline profile dir without
#         g.cod26.1.0.l.txt yet must NOT burn $aim_sub/.sil-mw4-aim-auto-v1 before the config exists.
printf '1\n\nShaderQuality@0;19450;7764 = Low\nShadingQuality@0;14472;11445 = Low\n' > "$aim_players/s.1.0.cod26.txt"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_pfx" 1920 1080 16 16 8 1 1 1 1 auto 1 160
[ -f "$aim_pfx/.sil-mw4-preset-v7" ] || fail "MW4 Launch #1 did not stamp graphics preset"
[ -f "$aim_pfx/.sil-mw4-aim-per-profile-v1" ] || fail "MW4 Launch #1 did not write per-profile baseline marker"
mkdir -p "$aim_sub"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_pfx" 1920 1080 16 16 8 1 1 1 1 auto 1 160
[ ! -e "$aim_sub/.sil-mw4-aim-auto-v1" ] || fail "MW4 auto aim burned per-profile stamp before g.cod26.1.0.l.txt existed"
# Next launch once g.cod26.1.0.l.txt appears -> seeds EnableGamepad@0 = true and writes $aim_sub/.sil-mw4-aim-auto-v1
printf '1\n\nEnableGamepad@0;57752;48403 = false\nEnableGamepadHandheld@0;57752;20945 = true\nAudioMixPreset@0;5555;35888 = headphones\n' > "$aim_file"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_pfx" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -Fq 'EnableGamepad@0;57752;48403 = true' "$aim_file" || fail "MW4 auto aim seed did not enable gamepad: $(cat "$aim_file")"
grep -Fq 'EnableGamepadHandheld@0;57752;20945 = true' "$aim_file" || fail "MW4 auto aim touched EnableGamepadHandheld"
[ -f "$aim_sub/.sil-mw4-aim-auto-v1" ] || fail "MW4 auto aim did not write per-profile .sil-mw4-aim-auto-v1"
[ ! -e "$aim_pfx/.sil-mw4-aim-auto-v1" ] || fail "MW4 auto aim should track per-profile, not prefix-wide .sil-mw4-aim-auto-v1"
# Subsequent run in auto mode must NOT clobber player switching back to false
printf '1\n\nEnableGamepad@0;57752;48403 = false\nEnableGamepadHandheld@0;57752;20945 = true\n' > "$aim_file"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_pfx" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -Fq 'EnableGamepad@0;57752;48403 = false' "$aim_file" || fail "MW4 auto aim clobbered player choice on repeat launch"
# Second profile created later in the same prefix gets independent auto-init while Profile 1 stays false!
aim_sub2="$aim_players/76561198000000099"
mkdir -p "$aim_sub2"
aim_file2="$aim_sub2/g.cod26.1.0.l.txt"
printf '1\n\nEnableGamepad@0;57752;48403 = false\n' > "$aim_file2"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_pfx" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -Fq 'EnableGamepad@0;57752;48403 = false' "$aim_file" || fail "MW4 auto aim clobbered Profile 1 when initializing Profile 2"
grep -Fq 'EnableGamepad@0;57752;48403 = true' "$aim_file2" || fail "MW4 auto aim did not auto-enable brand-new Profile 2: $(cat "$aim_file2")"
[ -f "$aim_sub2/.sil-mw4-aim-auto-v1" ] || fail "MW4 auto aim did not stamp Profile 2 .sil-mw4-aim-auto-v1"
# Explicit MW4_AIM_INPUT=controller enforces true; explicit MW4_AIM_INPUT=mouse enforces false
SIL_CONTROLLER_CONNECTED=0 MW4_AIM_INPUT=controller /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_pfx" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -Fq 'EnableGamepad@0;57752;48403 = true' "$aim_file" || fail "MW4_AIM_INPUT=controller did not enforce true"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=mouse /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_pfx" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -Fq 'EnableGamepad@0;57752;48403 = false' "$aim_file" || fail "MW4_AIM_INPUT=mouse did not enforce false"

# Case 2: Existing prefix upgrading from an earlier release (already has .sil-mw4-profile-preset-v1
#         and/or .sil-mw4-preset-v1 and an existing g.cod26.1.0.l.txt with EnableGamepad@0 = false):
#         MUST preserve deliberate Mouse & Keyboard preference (do NOT flip false -> true!),
#         stamp $profile_dir/.sil-mw4-aim-auto-v1, AND still auto-enable a newly added second profile!
aim_exist="$tmp/mw4-aim-existing"
aim_exist_players="$aim_exist/drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
aim_exist_sub="$aim_exist_players/76561198000000002"
mkdir -p "$aim_exist_sub"
printf 'mw4-v1:M1:16g:16g:t1:8p\n' > "$aim_exist/.sil-mw4-preset-v1"
printf 'mw4-profile-v1:M1:16g:16g:t1:8p\n' > "$aim_exist/.sil-mw4-profile-preset-v1"
printf '1\n\nEnableGamepad@0;57752;48403 = false\nEnableGamepadHandheld@0;57752;20945 = true\n' > "$aim_exist_sub/g.cod26.1.0.l.txt"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_exist" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -Fq 'EnableGamepad@0;57752;48403 = false' "$aim_exist_sub/g.cod26.1.0.l.txt" ||
  fail "MW4 upgrade unexpectedly overwrote existing Mouse & Keyboard preference: $(cat "$aim_exist_sub/g.cod26.1.0.l.txt")"
[ -f "$aim_exist_sub/.sil-mw4-aim-auto-v1" ] || fail "MW4 upgrade did not stamp per-profile .sil-mw4-aim-auto-v1 on existing profile"
# Adding a brand-new second profile after upgrade still auto-enables gamepad while Profile 1 stays false
aim_exist_sub2="$aim_exist_players/76561198000000004"
mkdir -p "$aim_exist_sub2"
printf '1\n\nEnableGamepad@0;57752;48403 = false\n' > "$aim_exist_sub2/g.cod26.1.0.l.txt"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_exist" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -Fq 'EnableGamepad@0;57752;48403 = false' "$aim_exist_sub/g.cod26.1.0.l.txt" ||
  fail "MW4 second-profile launch clobbered existing upgraded profile"
grep -Fq 'EnableGamepad@0;57752;48403 = true' "$aim_exist_sub2/g.cod26.1.0.l.txt" ||
  fail "MW4 brand-new second profile on upgraded prefix did not auto-enable gamepad: $(cat "$aim_exist_sub2/g.cod26.1.0.l.txt")"
[ -f "$aim_exist_sub2/.sil-mw4-aim-auto-v1" ] || fail "MW4 second profile missing per-profile .sil-mw4-aim-auto-v1"
# Explicit MW4_AIM_INPUT=controller still works on the upgraded prefix when the player requests it
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=controller /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_exist" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -Fq 'EnableGamepad@0;57752;48403 = true' "$aim_exist_sub/g.cod26.1.0.l.txt" ||
  fail "MW4_AIM_INPUT=controller did not override upgraded profile"

# Case 2b (MW4-1 unstamped MW4_PERF_TUNE=0 upgrade): existing prefix with ZERO .sil-mw4-* stamps
#          and an existing g.cod26.1.0.l.txt with EnableGamepad@0 = false MUST preserve M&K
#          on upgrade even with SIL_CONTROLLER_CONNECTED=1, while still auto-enabling any
#          newly created profile afterwards!
aim_unstamped="$tmp/mw4-aim-unstamped-upgrade"
aim_unstamped_players="$aim_unstamped/drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
aim_unstamped_sub="$aim_unstamped_players/76561198000000011"
mkdir -p "$aim_unstamped_sub"
printf '1\n\nEnableGamepad@0;57752;48403 = false\nEnableGamepadHandheld@0;57752;20945 = true\n' > "$aim_unstamped_sub/g.cod26.1.0.l.txt"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_unstamped" 1920 1080 16 16 8 1 1 1 1 auto 0 160
grep -Fq 'EnableGamepad@0;57752;48403 = false' "$aim_unstamped_sub/g.cod26.1.0.l.txt" ||
  fail "MW4 unstamped MW4_PERF_TUNE=0 upgrade overwrote existing M&K preference: $(cat "$aim_unstamped_sub/g.cod26.1.0.l.txt")"
[ -f "$aim_unstamped_sub/.sil-mw4-aim-auto-v1" ] || fail "MW4 unstamped upgrade missing per-profile stamp"
[ -f "$aim_unstamped/.sil-mw4-aim-per-profile-v1" ] || fail "MW4 unstamped upgrade missing per-profile baseline marker"
aim_unstamped_sub2="$aim_unstamped_players/76561198000000012"
mkdir -p "$aim_unstamped_sub2"
printf '1\n\nEnableGamepad@0;57752;48403 = false\n' > "$aim_unstamped_sub2/g.cod26.1.0.l.txt"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_unstamped" 1920 1080 16 16 8 1 1 1 1 auto 0 160
grep -Fq 'EnableGamepad@0;57752;48403 = false' "$aim_unstamped_sub/g.cod26.1.0.l.txt" ||
  fail "MW4 unstamped upgrade clobbered Profile 1 on Profile 2 creation"
grep -Fq 'EnableGamepad@0;57752;48403 = true' "$aim_unstamped_sub2/g.cod26.1.0.l.txt" ||
  fail "MW4 newly created Profile 2 on unstamped MW4_PERF_TUNE=0 prefix did not auto-enable gamepad"

# Case 2c (MW4-1 baseline discovery completeness): pre-existing profile directories present
#          at baseline migration whose g.cod26.1.0.l.txt is missing, lacks EnableGamepad@0,
#          or is temporarily unreadable MUST ALL be stamped preserved during baseline discovery,
#          so when their configs are later restored with EnableGamepad@0 = false they are NEVER
#          auto-converted, while a brand-new profile dir created afterwards still auto-enables!
aim_bl="$tmp/mw4-aim-baseline-dirs"
aim_bl_players="$aim_bl/drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
aim_bl_empty="$aim_bl_players/76561198000000021"
aim_bl_nokey="$aim_bl_players/76561198000000022"
aim_bl_unreadable="$aim_bl_players/76561198000000023"
mkdir -p "$aim_bl_empty" "$aim_bl_nokey" "$aim_bl_unreadable"
printf '1\n\nAudioMixPreset@0;5555;35888 = headphones\n' > "$aim_bl_nokey/g.cod26.1.0.l.txt"
printf '1\n\nEnableGamepad@0;57752;48403 = false\n' > "$aim_bl_unreadable/g.cod26.1.0.l.txt"
chmod 000 "$aim_bl_unreadable/g.cod26.1.0.l.txt"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_bl" 1920 1080 16 16 8 1 1 1 1 auto 0 160
chmod 600 "$aim_bl_unreadable/g.cod26.1.0.l.txt"
[ -f "$aim_bl/.sil-mw4-aim-per-profile-v1" ] || fail "MW4-1 baseline missing prefix marker"
[ -f "$aim_bl_empty/.sil-mw4-aim-auto-v1" ] || fail "MW4-1 baseline missed empty existing profile dir"
[ -f "$aim_bl_nokey/.sil-mw4-aim-auto-v1" ] || fail "MW4-1 baseline missed existing profile dir lacking EnableGamepad@0"
[ -f "$aim_bl_unreadable/.sil-mw4-aim-auto-v1" ] || fail "MW4-1 baseline missed existing profile dir with unreadable config"
# Now restore deliberate M&K configs in all 3 pre-existing dirs AND add a brand-new 4th profile dir
printf '1\n\nEnableGamepad@0;57752;48403 = false\n' > "$aim_bl_empty/g.cod26.1.0.l.txt"
printf '1\n\nEnableGamepad@0;57752;48403 = false\nAudioMixPreset@0;5555;35888 = headphones\n' > "$aim_bl_nokey/g.cod26.1.0.l.txt"
aim_bl_new="$aim_bl_players/76561198000000024"
mkdir -p "$aim_bl_new"
printf '1\n\nEnableGamepad@0;57752;48403 = false\n' > "$aim_bl_new/g.cod26.1.0.l.txt"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_bl" 1920 1080 16 16 8 1 1 1 1 auto 0 160
grep -Fq 'EnableGamepad@0;57752;48403 = false' "$aim_bl_empty/g.cod26.1.0.l.txt" ||
  fail "MW4-1 auto-converted previously empty existing profile dir after config restore"
grep -Fq 'EnableGamepad@0;57752;48403 = false' "$aim_bl_nokey/g.cod26.1.0.l.txt" ||
  fail "MW4-1 auto-converted existing profile dir that lacked EnableGamepad@0 at baseline"
grep -Fq 'EnableGamepad@0;57752;48403 = false' "$aim_bl_unreadable/g.cod26.1.0.l.txt" ||
  fail "MW4-1 auto-converted existing profile dir whose config was unreadable at baseline"
grep -Fq 'EnableGamepad@0;57752;48403 = true' "$aim_bl_new/g.cod26.1.0.l.txt" ||
  fail "MW4-1 failed to auto-enable brand-new profile dir created after baseline"

# Case 3: Fresh profile initialized without a controller connected stays false even if a controller is plugged in later
aim_mk="$tmp/mw4-aim-mk"
aim_mk_players="$aim_mk/drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
aim_mk_sub="$aim_mk_players/76561198000000005"
mkdir -p "$aim_mk_players"
# Launch #1 establishes per-profile tracking before the profile directory is created by the game
SIL_CONTROLLER_CONNECTED=0 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_mk" 1920 1080 16 16 8 1 1 1 1 auto 1 160
[ -f "$aim_mk/.sil-mw4-aim-per-profile-v1" ] || fail "MW4 Launch #1 missing per-profile marker"
mkdir -p "$aim_mk_sub"
printf '1\n\nEnableGamepad@0;57752;48403 = false\n' > "$aim_mk_sub/g.cod26.1.0.l.txt"
SIL_CONTROLLER_CONNECTED=0 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_mk" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -Fq 'EnableGamepad@0;57752;48403 = false' "$aim_mk_sub/g.cod26.1.0.l.txt" || fail "MW4 auto aim flipped without controller"
[ -f "$aim_mk_sub/.sil-mw4-aim-auto-v1" ] || fail "MW4 auto aim did not stamp M&K profile after initial setup"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_mk" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -Fq 'EnableGamepad@0;57752;48403 = false' "$aim_mk_sub/g.cod26.1.0.l.txt" || fail "MW4 auto aim clobbered established M&K profile when controller connected later"

# Case 4: Fresh MW4_PERF_TUNE=0 (perf_tune=0) prefix Launch #1 -> Launch #2 auto-enables once when controller connected
aim_notune="$tmp/mw4-aim-notune"
aim_notune_players="$aim_notune/drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
aim_notune_sub="$aim_notune_players/76561198000000003"
mkdir -p "$aim_notune_players"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_notune" 1920 1080 16 16 8 1 1 1 1 auto 0 160
[ -f "$aim_notune/.sil-mw4-aim-per-profile-v1" ] || fail "MW4 perf_tune=0 Launch #1 missing per-profile marker"
[ ! -e "$aim_notune/.sil-mw4-preset-v7" ] || fail "MW4 perf_tune=0 unexpectedly stamped preset-v7"
mkdir -p "$aim_notune_sub"
printf '1\n\nEnableGamepad@0;57752;48403 = false\n' > "$aim_notune_sub/g.cod26.1.0.l.txt"
SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto /usr/bin/perl "$tmp/mw4-tune.pl" "$aim_notune" 1920 1080 16 16 8 1 1 1 1 auto 0 160
grep -Fq 'EnableGamepad@0;57752;48403 = true' "$aim_notune_sub/g.cod26.1.0.l.txt" ||
  fail "MW4 auto aim failed with MW4_PERF_TUNE=0: $(cat "$aim_notune_sub/g.cod26.1.0.l.txt")"
[ -f "$aim_notune_sub/.sil-mw4-aim-auto-v1" ] || fail "MW4 auto aim missing per-profile .sil-mw4-aim-auto-v1 with MW4_PERF_TUNE=0"
echo "PASS MW4_AIM_INPUT + SIL_CONTROLLER_CONNECTED (per-profile stamps, baseline discovery of empty/no-key/unreadable dirs, stamped & unstamped upgrade M&K preservation, Launch #1->#2 defer, multi-profile, MW4_PERF_TUNE=0, explicit controller/mouse)"

# 6c. Behavioral test: MW4 GameInputRedist.dll default disablement + MW4_DISABLE_GAMEINPUT=0 opt-out,
#     incoming WINEDLLOVERRIDES preservation with deterministic precedence (MW4-2), and full
#     registry import + signature 1 -> 0 -> 1 toggle & failed-import lifecycle.
sed -n '/^  local crt_prefix="C:\\\\mw4" mw4_gameinput_ov=""/,/^  export WINEDLLOVERRIDES=/p' "$kit/mw4.sh" > "$tmp/mw4-gi-ov.sh"
sed -n '/^  local reg_file="\$mw4_ca_prefix\/drive_c\/mw4-crossarch-setup\.reg"$/,/^  rm -f "\$reg_file"$/p' "$kit/mw4.sh" > "$tmp/mw4-gi-reg-full.sh"
[ -s "$tmp/mw4-gi-ov.sh" ] || fail "could not extract MW4 GameInput WINEDLLOVERRIDES block from kit/mw4.sh"
[ -s "$tmp/mw4-gi-reg-full.sh" ] || fail "could not extract MW4 GameInput registry import block from kit/mw4.sh"

gi_def_out=$(env -i PATH=/usr/bin:/bin /bin/bash -eu -c '
  sp26_sub="sp26"
  f() { . "'"$tmp/mw4-gi-ov.sh"'"; printf "%s\n" "$WINEDLLOVERRIDES"; }
  f
')
printf '%s\n' "$gi_def_out" | grep -Fq '*gameinputredist=d;gameinputredist=d;gameinput=d;' ||
  fail "MW4 default WINEDLLOVERRIDES missing GameInput disable overrides: $gi_def_out"
case "$gi_def_out" in \;*) fail "MW4 default WINEDLLOVERRIDES has stray leading semicolon: $gi_def_out" ;; esac

gi_off_out=$(env -i PATH=/usr/bin:/bin MW4_DISABLE_GAMEINPUT=0 /bin/bash -eu -c '
  sp26_sub="sp26"
  f() { . "'"$tmp/mw4-gi-ov.sh"'"; printf "%s\n" "$WINEDLLOVERRIDES"; }
  f
')
if printf '%s\n' "$gi_off_out" | grep -Fqi 'gameinput'; then
  fail "MW4_DISABLE_GAMEINPUT=0 unexpectedly disabled GameInput in WINEDLLOVERRIDES: $gi_off_out"
fi

# MW4-2: preserve unrelated incoming WINEDLLOVERRIDES entries while stripping path-qualified,
#        wildcard, bare, mixed-case, .dll, comma-, space-, and tab-grouped GameInput conflicts
#        (matching Wine ntdll loadorder.c separator grammar).
gi_merge_def=$(env -i PATH=/usr/bin:/bin WINEDLLOVERRIDES="dinput8=n,b;custom_mod=n" /bin/bash -eu -c '
  sp26_sub="sp26"
  f() { . "'"$tmp/mw4-gi-ov.sh"'"; printf "%s\n" "$WINEDLLOVERRIDES"; }
  f
')
[ "$gi_merge_def" = "dinput8=n,b;custom_mod=n;${gi_def_out}" ] ||
  fail "MW4 WINEDLLOVERRIDES did not preserve incoming entries with deterministic precedence: got=$gi_merge_def"

gi_merge_strip=$(env -i PATH=/usr/bin:/bin \
  WINEDLLOVERRIDES='C:\mw4\sp26\gameinputredist=n;C:/mw4/sp26/GameInput.DLL=n;c:GameInputRedist.dll=n,b;dinput8,C:\MW4\GameInputRedist.dll,*GameInput=n,b;*\gameinputredist=n;custom_gameinput_helper=n;gameinput=n' \
  /bin/bash -eu -c '
    sp26_sub="sp26"
    f() { . "'"$tmp/mw4-gi-ov.sh"'"; printf "%s\n" "$WINEDLLOVERRIDES"; }
    f
  ')
[ "$gi_merge_strip" = "dinput8=n,b;custom_gameinput_helper=n;${gi_def_out}" ] ||
  fail "MW4 WINEDLLOVERRIDES did not strip path-qualified/wildcard GameInput conflicts: got=$gi_merge_strip"

# Space- and tab-separated module groups in both orders (GameInput first vs unrelated first, mixed separators)
gi_merge_ws=$(env -i PATH=/usr/bin:/bin \
  WINEDLLOVERRIDES=$'C:\\mw4\\sp26\\gameinputredist.dll dinput8=n;xinput1_4 C:\\mw4\\sp26\\GameInput.dll=n,b;dsound\t*GameInputRedist.dll\tcustom_mod=n; , \t C:/mw4/gameinput.dll \t , *gameinputredist , winmm =b;gameinput *gameinputredist=n' \
  /bin/bash -eu -c '
    sp26_sub="sp26"
    f() { . "'"$tmp/mw4-gi-ov.sh"'"; printf "%s\n" "$WINEDLLOVERRIDES"; }
    f
  ')
[ "$gi_merge_ws" = "dinput8=n;xinput1_4=n,b;dsound,custom_mod=n;winmm=b;${gi_def_out}" ] ||
  fail "MW4 WINEDLLOVERRIDES mishandled space/tab-grouped overrides: got=$gi_merge_ws"

gi_merge_only_gi=$(env -i PATH=/usr/bin:/bin WINEDLLOVERRIDES='C:\mw4\sp26\gameinputredist=n;*gameinput=n' /bin/bash -eu -c '
  sp26_sub="sp26"
  f() { . "'"$tmp/mw4-gi-ov.sh"'"; printf "%s\n" "$WINEDLLOVERRIDES"; }
  f
')
[ "$gi_merge_only_gi" = "$gi_def_out" ] ||
  fail "MW4 WINEDLLOVERRIDES stripping all incoming GameInput entries left stray prefix: got=$gi_merge_only_gi"

gi_merge_off=$(env -i PATH=/usr/bin:/bin MW4_DISABLE_GAMEINPUT=0 WINEDLLOVERRIDES=';;dinput8=n,b;C:\mw4\sp26\gameinputredist=n,b;;' /bin/bash -eu -c '
  sp26_sub="sp26"
  f() { . "'"$tmp/mw4-gi-ov.sh"'"; printf "%s\n" "$WINEDLLOVERRIDES"; }
  f
')
[ "$gi_merge_off" = 'dinput8=n,b;C:\mw4\sp26\gameinputredist=n,b;'"${gi_off_out}" ] ||
  fail "MW4_DISABLE_GAMEINPUT=0 WINEDLLOVERRIDES merge/trim failed: got=$gi_merge_off"

# Full registry import + ca_reg_sig toggle lifecycle: 1 -> repeat (cached) -> 0 -> fail (stamp untouched) -> 1
gi_pfx="$tmp/mw4-gi-pfx"
gi_eng="$tmp/mw4-gi-eng"
gi_home="$tmp/mw4-gi-home"
mkdir -p "$gi_pfx/drive_c" "$gi_eng/lib/wine/aarch64-unix" "$gi_home/logs"
printf 'mock-ntdll-so\n' > "$gi_eng/lib/wine/aarch64-unix/ntdll.so"
gi_mock_wine="$tmp/mw4-gi-wine"
gi_reg_log="$tmp/mw4-gi-reg.calls"
gi_reg_dump="$tmp/mw4-gi-last.reg"
cat > "$gi_mock_wine" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >> "$GI_REG_LOG"
if [ -f "$GI_PFX/drive_c/mw4-crossarch-setup.reg" ]; then
  cp "$GI_PFX/drive_c/mw4-crossarch-setup.reg" "$GI_REG_DUMP"
fi
exit "${GI_WINE_RC:-0}"
SH
chmod 700 "$gi_mock_wine"

run_mw4_reg_step() {
  env -i PATH=/usr/bin:/bin \
    GI_REG_LOG="$gi_reg_log" GI_REG_DUMP="$gi_reg_dump" GI_PFX="$gi_pfx" \
    "$@" /bin/bash -eu -c '
      . "'"$kit/tools/digest.sh"'"
      mw4_ca_prefix="'"$gi_pfx"'"
      mw4_ca_engine="'"$gi_eng"'"
      home="'"$gi_home"'"
      wine_bin="'"$gi_mock_wine"'"
      WINESERVER="/bin/true"
      prefix_fresh=1
      die() { printf "ERROR: %s\n" "$*" >&2; exit 1; }
      mw4_stop_wineserver() { :; }
      mw4_start_wineserver() { :; }
      sleep() { :; }
      f() { . "'"$tmp/mw4-gi-reg-full.sh"'"; }
      f
    '
}
: > "$gi_reg_log"
# Step 1: default (MW4_DISABLE_GAMEINPUT=1) imports DisableGameInput=1 and writes stamp
run_mw4_reg_step
[ "$(wc -l < "$gi_reg_log" | tr -d ' ')" -eq 1 ] || fail "expected 1 regedit import on initial default run"
grep -Fq '[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\GameInputRedist\Exe\sp26-cod.exe]' "$gi_reg_dump" || fail "missing GameInputRedist key"
grep -Fq '"DisableGameInput"=dword:00000001' "$gi_reg_dump" || fail "missing DisableGameInput=1"
sig_1=$(cat "$gi_pfx/.sil-mw4-ca-reg-sig")
[ -n "$sig_1" ] || fail "missing .sil-mw4-ca-reg-sig after step 1"
# Step 2: repeat default run hits cached signature (0 additional regedit calls)
run_mw4_reg_step
[ "$(wc -l < "$gi_reg_log" | tr -d ' ')" -eq 1 ] || fail "cached default run unexpectedly re-ran regedit"
# Step 3: toggle to MW4_DISABLE_GAMEINPUT=0 invalidates signature and imports DisableGameInput=0
run_mw4_reg_step MW4_DISABLE_GAMEINPUT=0
[ "$(wc -l < "$gi_reg_log" | tr -d ' ')" -eq 2 ] || fail "toggle to 0 did not trigger regedit import"
grep -Fq '"DisableGameInput"=dword:00000000' "$gi_reg_dump" || fail "missing DisableGameInput=0 after toggle"
sig_0=$(cat "$gi_pfx/.sil-mw4-ca-reg-sig")
[ "$sig_0" != "$sig_1" ] || fail "signature did not change between 1 and 0"
# Step 4: failed import when toggling back to 1 retries 3 times, fails cleanly, and MUST NOT overwrite stamp!
if run_mw4_reg_step MW4_DISABLE_GAMEINPUT=1 GI_WINE_RC=7 2>/dev/null; then
  fail "expected regedit failure to abort launch"
fi
[ "$(wc -l < "$gi_reg_log" | tr -d ' ')" -eq 5 ] || fail "failed import should retry 3 times (expected 5 total calls)"
[ "$(cat "$gi_pfx/.sil-mw4-ca-reg-sig")" = "$sig_0" ] || fail "failed import corrupted cached signature stamp"
# Step 5: toggling back to 1 with working regedit imports DisableGameInput=1 and restores sig_1
run_mw4_reg_step MW4_DISABLE_GAMEINPUT=1
[ "$(wc -l < "$gi_reg_log" | tr -d ' ')" -eq 6 ] || fail "toggle back to 1 did not trigger regedit import"
grep -Fq '"DisableGameInput"=dword:00000001' "$gi_reg_dump" || fail "missing DisableGameInput=1 on toggle back"
[ "$(cat "$gi_pfx/.sil-mw4-ca-reg-sig")" = "$sig_1" ] || fail "signature did not return to sig_1 on 1 -> 0 -> 1 toggle"
echo "PASS MW4 GameInputRedist disablement, incoming WINEDLLOVERRIDES merge (MW4-2), and full 1 -> 0 -> fail -> 1 registry signature lifecycle"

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

# 7. MW4 controller hardening regressions:
#    - crossarch-prefix.sh Services\winehid validation (without requiring dynamic Services\xinput)
#    - MW4 winebus 057e/0337 GameCube parity + winexinput.sys / xinput*.dll sync
#    - MW4 aim_cfg inspection & non-intrusive controller diagnostic notices
(
  . "$kit/tools/crossarch-prefix.sh"
  mkdir -p "$tmp/pfx-wh-ok" "$tmp/pfx-wh-missing" "$tmp/pfx-wh-hollow" "$tmp/pfx-min-ok"
  # 7a-1: Full Wine hive with MountMgr + PlugPlay + winebus + winehid (NO Services\xinput) -> healthy
  cat > "$tmp/pfx-wh-ok/system.reg" <<'REG'
WINE REGISTRY Version 2

[System\\ControlSet001\\Services\\MountMgr] 1797391100
"ImagePath"=str(2):"C:\\windows\\system32\\drivers\\mountmgr.sys"

[System\\ControlSet001\\Services\\PlugPlay] 1797391106
"ImagePath"=str(2):"C:\\windows\\system32\\plugplay.exe"

[System\\ControlSet001\\Services\\winebus] 1797391108
"ImagePath"=str(2):"C:\\windows\\system32\\drivers\\winebus.sys"

[System\\ControlSet001\\Services\\winehid] 1797391109
"ImagePath"=str(2):"C:\\windows\\system32\\drivers\\winehid.sys"
REG
  if sil_ca_prefix_needs_service_repair "$tmp/pfx-wh-ok"; then
    fail "7a-1 healthy full prefix without Services\\xinput falsely flagged for repair"
  fi

  # 7a-2: Full Wine hive missing Services\winehid -> MUST flag for repair
  cat > "$tmp/pfx-wh-missing/system.reg" <<'REG'
WINE REGISTRY Version 2

[System\\ControlSet001\\Services\\MountMgr] 1797391100
[System\\ControlSet001\\Services\\PlugPlay] 1797391106
[System\\ControlSet001\\Services\\winebus] 1797391108
"ImagePath"=str(2):"C:\\windows\\system32\\drivers\\winebus.sys"
REG
  sil_ca_prefix_needs_service_repair "$tmp/pfx-wh-missing" ||
    fail "7a-2 full prefix missing Services\\winehid was not flagged for repair"

  # 7a-3: Hollow Services\winehid (lacks winehid.sys ImagePath) -> MUST flag for repair
  cat > "$tmp/pfx-wh-hollow/system.reg" <<'REG'
WINE REGISTRY Version 2

[System\\ControlSet001\\Services\\PlugPlay] 1797391106
[System\\ControlSet001\\Services\\winebus] 1797391108
"ImagePath"=str(2):"C:\\windows\\system32\\drivers\\winebus.sys"
[System\\ControlSet001\\Services\\winehid] 1797391109
"Start"=dword:00000003
REG
  sil_ca_prefix_needs_service_repair "$tmp/pfx-wh-hollow" ||
    fail "7a-3 hollow Services\\winehid was not flagged for repair"

  # 7a-4: Minimal synthetic PlugPlay+winebus fixture (no MountMgr/winehid) -> stays healthy
  cat > "$tmp/pfx-min-ok/system.reg" <<'REG'
[System\\ControlSet001\\Services\\PlugPlay] 1797391106
[System\\ControlSet001\\Services\\winebus] 1797391108
"ImagePath"=str(2):"C:\\windows\\system32\\drivers\\winebus.sys"
REG
  if sil_ca_prefix_needs_service_repair "$tmp/pfx-min-ok"; then
    fail "7a-4 minimal synthetic PlugPlay+winebus fixture falsely flagged for repair"
  fi
)

# 7b: MW4 057e/0337 GameCube adapter Hidraw=0 + winexinput.sys / xinput*.dll sync
grep -Fq 'Services\winebus\Devices\057e/0337]' "$kit/mw4.sh" || fail "mw4.sh missing 057e/0337 GameCube Hidraw=0 key"
grep -Fq 'Services\winebus\Devices\057e/0337]' "$gi_reg_dump" || fail "MW4 generated setup.reg missing 057e/0337 key"
for mod in xinput1_4.dll xinput9_1_0.dll xinput1_3.dll; do
  awk -v m="$mod" '/for mod_name in ci\.dll / && index($0, m) { ok=1 } END { exit !ok }' "$kit/mw4.sh" ||
    fail "mw4.sh system32 sync missing $mod"
done
awk '/for mod_name in winebus\.sys / && /winexinput\.sys/ { ok=1 } END { exit !ok }' "$kit/mw4.sh" ||
  fail "mw4.sh drivers sync missing winexinput.sys"

# 7c: Behavioral test for mw4_inspect_aim_cfg + mw4_log_controller_diagnostics
sed -n '/^mw4_inspect_aim_cfg() {/,/^}$/p; /^mw4_log_controller_diagnostics() {/,/^}$/p' "$kit/mw4.sh" > "$tmp/mw4-diag.sh"
[ -s "$tmp/mw4-diag.sh" ] || fail "could not extract mw4_inspect_aim_cfg / mw4_log_controller_diagnostics from kit/mw4.sh"

(
  step() { printf 'STEP: %s\n' "$*"; }
  . "$tmp/mw4-diag.sh"

  dpfx="$tmp/mw4-diag-pfx"
  dplayers="$dpfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
  mkdir -p "$dplayers"
  [ "$(mw4_inspect_aim_cfg "$dpfx")" = "none" ] || fail "7c expected none on fresh prefix"

  # Symlinked config file outside prefix must be ignored
  printf 'EnableGamepad@0;57752;48403 = false\n' > "$tmp/outside-g.txt"
  mkdir -p "$dplayers/76561198000000100"
  ln -s "$tmp/outside-g.txt" "$dplayers/76561198000000100/g.cod26.1.0.l.txt"
  [ "$(mw4_inspect_aim_cfg "$dpfx")" = "none" ] || fail "7c followed symlinked g.cod26.1.0.l.txt"
  rm -f "$dplayers/76561198000000100/g.cod26.1.0.l.txt"

  # Single profile with UTF-8 BOM, CRLF, and trailing comment -> false
  printf '\357\273\277EnableGamepad@0;57752;48403 = false // mouse\r\nEnableGamepadHandheld@0;57752;20945 = true\r\n' \
    > "$dplayers/76561198000000100/g.cod26.1.0.l.txt"
  [ "$(mw4_inspect_aim_cfg "$dpfx")" = "false" ] || fail "7c expected false for BOM+CRLF profile"

  # Preserved M&K + controller connected + auto -> emits actionable notice + log, does NOT alter config
  dlog="$tmp/mw4-diag-1.log"
  dout=$(SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=auto SIL_INPUT_MONITORING=1 SIL_CONTROLLERS='DualSense(054c:0ce6,USB,tcc=0)' \
    mw4_log_controller_diagnostics "$dpfx" "$dlog" "input_mon=1 winebus_sdl=1")
  printf '%s\n' "$dout" | grep -Fq 'EnableGamepad@0=false' || fail "7c missing preserved-M&K notice: $dout"
  grep -Fq 'aim_mode=auto aim_cfg=false ctrl_connected=1' "$dlog" || fail "7c missing aim_cfg=false in log: $(cat "$dlog")"
  grep -Fq 'EnableGamepad@0;57752;48403 = false' "$dplayers/76561198000000100/g.cod26.1.0.l.txt" || fail "7c diagnostics modified user config"
  if printf '%s\n' "$dout" | grep -Fq 'Input Monitoring'; then
    fail "7c unexpectedly emitted BT TCC warning when input_mon=1"
  fi

  # Deliberate mouse mode or no controller -> stays quiet on stdout
  dlog_mk="$tmp/mw4-diag-mk.log"
  dout_mk=$(SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=mouse SIL_INPUT_MONITORING=1 SIL_CONTROLLERS='DualSense(054c:0ce6,USB,tcc=0)' \
    mw4_log_controller_diagnostics "$dpfx" "$dlog_mk" "")
  [ -z "$dout_mk" ] || fail "7c unexpected stdout notice in explicit mouse mode: $dout_mk"

  # BT controller + SIL_INPUT_MONITORING=0 -> emits Input Monitoring warning; USB + SIL_INPUT_MONITORING=0 stays quiet
  dlog_bt="$tmp/mw4-diag-bt.log"
  dout_bt=$(SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=controller SIL_INPUT_MONITORING=0 SIL_CONTROLLERS='DualSense(054c:0ce6,BT,tcc=1)' \
    mw4_log_controller_diagnostics "$dpfx" "$dlog_bt" "")
  printf '%s\n' "$dout_bt" | grep -Fq 'Input Monitoring' || fail "7c missing BT Input Monitoring warning: $dout_bt"
  grep -Fq 'SIL_INPUT_MONITORING=0' "$dlog_bt" || fail "7c missing BT TCC log line: $(cat "$dlog_bt")"
  dout_usb=$(SIL_CONTROLLER_CONNECTED=1 MW4_AIM_INPUT=controller SIL_INPUT_MONITORING=0 SIL_CONTROLLERS='DualSense(054c:0ce6,USB,tcc=0)' \
    mw4_log_controller_diagnostics "$dpfx" "$tmp/mw4-diag-usb.log" "")
  [ -z "$dout_usb" ] || fail "7c falsely emitted BT TCC warning for wired USB controller: $dout_usb"

  # Second profile true -> mixed; both true -> true
  mkdir -p "$dplayers/76561198000000200"
  printf '1\n\nEnableGamepad@0;57752;48403 = true\n' > "$dplayers/76561198000000200/g.cod26.1.0.l.txt"
  [ "$(mw4_inspect_aim_cfg "$dpfx")" = "mixed" ] || fail "7c expected mixed across false+true profiles"
  printf '1\n\nEnableGamepad@0;57752;48403 = true\n' > "$dplayers/76561198000000100/g.cod26.1.0.l.txt"
  [ "$(mw4_inspect_aim_cfg "$dpfx")" = "true" ] || fail "7c expected true when all profiles enabled"
)
echo "PASS MW4 controller hardening (Services\\winehid repair, 057e/0337, winexinput/xinput sync, aim_cfg & BT TCC diagnostics)"

echo "ALL crossarch-controllers checks passed"
