#!/bin/bash
# macOS launch-path tests with a disposable game tree. No Steam or Wine needed.
set -euo pipefail
kit=${KIT:-$(cd "$(dirname "$0")/../kit" && pwd)}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
home="$tmp/home" dir="$tmp/Game Files" log="$tmp/launch.log"
export WINEPREFIX="$tmp/prefix" CX_ROOT="$tmp/engine"
mkdir -p "$home" "$dir" "$CX_ROOT"
. "$kit/tools/steam-games.sh"
. "$kit/tools/steam-mods.sh"
on() { [ "${!1:-1}" != 0 ]; }
select_title() {
  s_id=$1 s_part=$2 m_mod=none m_start= m_iwpad_auto=0 m_iwpad_auto64=0
  steam_title "$s_id" "$s_part"
}
probe="$kit/payload/steam/miles-waveout.exe"
[ -s "$probe" ] && [ "$(steam_mod_le "$probe" 2 0)" = 23117 ] || exit 1
# An upstream download still contains the stock controller DLL. Verify the
# actual install path selects the adapter from this build and removes it again.
(
  select_title waw sp
  cp "$probe" "$dir/$s_exe"
  steam_waw_controller "$dir/$s_exe"
  steam_mod_iwpad_check "$dir"
  m_mod=iwpad
  steam_mod_def "$m_mod"
  mkdir -p "$m_store/iwpad/files"
  for name in iw-pad.exe iw-pad.dll iw-pad32.dll; do
    printf 'upstream' > "$m_store/iwpad/files/$name"
  done
  steam_mod_install "$dir"
  cmp "$dir/iw-pad32.dll" "$kit/payload/steam/iw-pad32-auto.dll"
  cmp "$dir/iw-pad.dll" "$kit/payload/steam/iw-pad64-auto.dll"
  cmp "$dir/iw-pad.exe" "$kit/payload/steam/iw-pad-auto.exe"
  LC_ALL=C grep -aFq 'WaW: controller button icons ready' "$dir/iw-pad32.dll"
  LC_ALL=C grep -aFq 'WaW: controller bindings verified' "$dir/iw-pad32.dll"
  LC_ALL=C grep -aFq 'WAW_IWPAD_ICONS' "$dir/iw-pad32.dll"
  LC_ALL=C grep -aFq 'IWPAD_ICONS' "$dir/iw-pad32.dll"
  LC_ALL=C grep -aFq 'controller: restoring %d missing bindings (%s)' "$dir/iw-pad32.dll"
  steam_mod_remove "$dir"
  [ ! -e "$dir/iw-pad32.dll" ] && [ ! -e "$dir/iw-pad.dll" ] && [ ! -e "$dir/iw-pad.exe" ] || exit 1
  cmp "$dir/$s_exe" "$probe"
  # Reject unknown third-party iw-pad.dll without modifying or deleting it
  printf 'custom-third-party-dll' > "$dir/iw-pad.dll"
  if steam_mod_install "$dir"; then exit 1; fi
  [ "$(cat "$dir/iw-pad.dll")" = custom-third-party-dll ]
  rm -f "$dir/iw-pad.dll"
)
# MW3 (Steam 64-bit, Own Game Files 64-bit, Own Game Files 32-bit known 1.9.461
# and 32-bit unknown builds) must install Siliconium's bundled universal x64/x86
# controller adapters (multi-slot XInput + WinMM PS4/third-party fallback + MW3
# unbindall binding recovery) and remove them cleanly on exit.
(
  make_pe() {   # <path> <magic_hex> <ts_hex> <size_hex>
    /usr/bin/python3 -I - "$1" "$2" "$3" "$4" <<'PY'
import struct, sys
path, magic, ts, sz = sys.argv[1], int(sys.argv[2], 16), int(sys.argv[3], 16), int(sys.argv[4], 16)
buf = bytearray(0x200)
buf[0:2] = b"MZ"
struct.pack_into("<I", buf, 60, 0x80)
buf[0x80:0x84] = b"PE\0\0"
struct.pack_into("<H", buf, 0x84, 0x8664 if magic == 0x020B else 0x014C)
struct.pack_into("<I", buf, 0x88, ts)
struct.pack_into("<H", buf, 0x98, magic)
struct.pack_into("<I", buf, 0x98 + 56, sz)
with open(path, "wb") as f:
    f.write(buf)
PY
  }
  mkdir -p "$m_store/iwpad/files"
  for name in iw-pad.exe iw-pad.dll iw-pad32.dll; do
    printf 'upstream' > "$m_store/iwpad/files/$name"
  done
  for client in '' own; do
    s_client=$client
    if [ "$s_client" = own ]; then m_record="$home/cache/own-mw3/mod-installed.list"
    else m_record="$home/cache/steam-mw3/mod-installed.list"; fi
    # 1. 64-bit Steam/Own MW3 (0x6a743a58 / 0x44be000) -> iw-pad64-auto.dll
    rm -rf "$dir" && mkdir -p "$dir"
    select_title mw3 sp
    make_pe "$dir/iw5sp.exe" 020b 6a743a58 44be000
    steam_mod_iwpad_check "$dir"
    [ "$m_iwpad_auto:$m_iwpad_auto64" = 0:1 ]
    m_mod=iwpad
    steam_mod_def "$m_mod"
    steam_mod_install "$dir"
    cmp "$dir/iw-pad.dll" "$kit/payload/steam/iw-pad64-auto.dll"
    cmp "$dir/iw-pad32.dll" "$kit/payload/steam/iw-pad32-auto.dll"
    cmp "$dir/iw-pad.exe" "$kit/payload/steam/iw-pad-auto.exe"
    LC_ALL=C grep -aFq 'MW3: restoring default controller bindings' "$dir/iw-pad.dll"
    LC_ALL=C grep -aFq 'controller: restoring %d missing bindings (%s)' "$dir/iw-pad.dll"
    LC_ALL=C grep -aFq 'switched to XInput pad in slot %d' "$dir/iw-pad.dll"
    LC_ALL=C grep -aFq 'controller backend: %s' "$dir/iw-pad.dll"
    steam_mod_remove "$dir"
    [ ! -e "$dir/iw-pad.dll" ] && [ ! -e "$dir/iw-pad32.dll" ] && [ ! -e "$dir/iw-pad.exe" ] || exit 1

    # 2. Known 32-bit MW3 1.9.461 (0x50b8e96c / 0x2444000) -> iw-pad32-auto.dll
    rm -rf "$dir" && mkdir -p "$dir"
    select_title mw3 sp
    make_pe "$dir/iw5sp.exe" 010b 50b8e96c 2444000
    steam_mod_iwpad_check "$dir"
    [ "$m_iwpad_auto:$m_iwpad_auto64" = 1:0 ]
    m_mod=iwpad
    steam_mod_def "$m_mod"
    steam_mod_install "$dir"
    cmp "$dir/iw-pad32.dll" "$kit/payload/steam/iw-pad32-auto.dll"
    cmp "$dir/iw-pad.dll" "$kit/payload/steam/iw-pad64-auto.dll"
    cmp "$dir/iw-pad.exe" "$kit/payload/steam/iw-pad-auto.exe"
    LC_ALL=C grep -aFq 'MW3: restoring default controller bindings' "$dir/iw-pad32.dll"
    steam_mod_remove "$dir"
    [ ! -e "$dir/iw-pad.dll" ] && [ ! -e "$dir/iw-pad32.dll" ] && [ ! -e "$dir/iw-pad.exe" ] || exit 1

    # 3. Other / SteamStub-repacked 32-bit & 64-bit MW3 SP builds -> reach auto/code matcher
    rm -rf "$dir" && mkdir -p "$dir"
    select_title mw3 sp
    make_pe "$dir/iw5sp.exe" 010b 4ea85000 2440000
    steam_mod_iwpad_check "$dir"
    [ "$m_iwpad_auto:$m_iwpad_auto64" = 1:0 ]
    make_pe "$dir/iw5sp.exe" 020b 70000000 44c0000
    steam_mod_iwpad_check "$dir"
    [ "$m_iwpad_auto:$m_iwpad_auto64" = 0:1 ]
    # Corrupt / DLL masquerading as iw5sp.exe must still fail pre-check
    cp "$kit/payload/dxmt/x86_64-windows/d3d11.dll" "$dir/iw5sp.exe"
    if steam_mod_iwpad_check "$dir"; then exit 1; fi

    # 4. MW2 (known + repacked 64-bit & 32-bit builds)
    rm -rf "$dir" && mkdir -p "$dir"
    select_title mw2 sp
    make_pe "$dir/iw4sp.exe" 020b 6aaaa257 4942000
    steam_mod_iwpad_check "$dir"
    [ "$m_iwpad_auto:$m_iwpad_auto64" = 0:1 ]
    make_pe "$dir/iw4sp.exe" 020b 70000000 4945000
    steam_mod_iwpad_check "$dir"
    [ "$m_iwpad_auto:$m_iwpad_auto64" = 0:1 ]
    make_pe "$dir/iw4sp.exe" 010b 4b7215e1 2150000
    steam_mod_iwpad_check "$dir"
    [ "$m_iwpad_auto:$m_iwpad_auto64" = 1:0 ]
    make_pe "$dir/iw4sp.exe" 010b 70000000 2158000
    steam_mod_iwpad_check "$dir"
    [ "$m_iwpad_auto:$m_iwpad_auto64" = 1:0 ]
    m_mod=iwpad
    steam_mod_def "$m_mod"
    steam_mod_install "$dir"
    cmp "$dir/iw-pad32.dll" "$kit/payload/steam/iw-pad32-auto.dll"
    cmp "$dir/iw-pad.dll" "$kit/payload/steam/iw-pad64-auto.dll"
    cmp "$dir/iw-pad.exe" "$kit/payload/steam/iw-pad-auto.exe"
    steam_mod_remove "$dir"
    [ ! -e "$dir/iw-pad.dll" ] && [ ! -e "$dir/iw-pad32.dll" ] && [ ! -e "$dir/iw-pad.exe" ] || exit 1
    cp "$kit/payload/dxmt/x86_64-windows/d3d11.dll" "$dir/iw4sp.exe"
    if steam_mod_iwpad_check "$dir"; then exit 1; fi
  done
  # 5. CoD1, UO, CoD2 install all 3 bundled payloads + classic archive and clean up
  mkdir -p "$m_store/iwpad/files/classic"
  printf 'cod1pk3' > "$m_store/iwpad/files/classic/z_iwpad.pk3"
  printf 'uopk3'   > "$m_store/iwpad/files/classic/zz_iwpad.pk3"
  printf 'cod2iwd' > "$m_store/iwpad/files/classic/zz_iwpad.iwd"
  s_client= m_record="$home/cache/steam-classic/mod-installed.list"
  for spec in "cod1:CoDSP.exe:40443fda:1467000:Main/z_iwpad.pk3" \
              "uo:CoDUOSP.exe:412653f0:452a000:uo/zz_iwpad.pk3" \
              "cod2:CoD2SP_s.exe:442ca3f7:18cc000:main/zz_iwpad.iwd"; do
    IFS=: read -r cid cexe cts csz cpack <<< "$spec"
    rm -rf "$dir" && mkdir -p "$dir"
    select_title "$cid" sp
    make_pe "$dir/$cexe" 010b "$cts" "$csz"
    steam_mod_iwpad_check "$dir"
    [ "$m_iwpad_auto" = 1 ]
    m_mod=iwpad
    steam_mod_def "$m_mod"
    steam_mod_install "$dir"
    cmp "$dir/iw-pad32.dll" "$kit/payload/steam/iw-pad32-auto.dll"
    cmp "$dir/iw-pad.dll" "$kit/payload/steam/iw-pad64-auto.dll"
    cmp "$dir/iw-pad.exe" "$kit/payload/steam/iw-pad-auto.exe"
    [ -f "$dir/$cpack" ]
    steam_mod_remove "$dir"
    [ ! -e "$dir/iw-pad.dll" ] && [ ! -e "$dir/iw-pad32.dll" ] && [ ! -e "$dir/iw-pad.exe" ] && [ ! -e "$dir/$cpack" ] || exit 1
  done
  rm -rf "$dir" && mkdir -p "$dir"
)
# Omit network and file installation, exercise the real title/mod decisions.
steam_mod_fetch() { :; }
steam_mod_install() { :; }
steam_mod_remove() { :; }
STEAM_MOD_WAW=iwpad OWN_MOD_WAW=iwpad
profiles="$WINEPREFIX/drive_c/users/test/AppData/Local/Activision/CoDWaW/players/profiles"
mkdir -p "$profiles/player"
printf 'player\r\n' > "$profiles/active.txt"
for s_client in '' own; do
  for part in sp mp; do
    select_title waw "$part"
    printf MZ > "$dir/$s_exe"
    steam_waw_controller "$dir/$s_exe"
    if steam_mod_iwpad_check "$dir"; then exit 1; fi
    cp "$kit/payload/dxmt/x86_64-windows/d3d11.dll" "$dir/$s_exe"
    if steam_mod_iwpad_check "$dir"; then exit 1; fi
    cp "$probe" "$dir/$s_exe"
    steam_waw_controller "$dir/$s_exe"
    [ "$waw_has_gpad:$s_pad" = 0:map ]
    steam_mod_prepare "$dir"
    if [ "$part" = sp ]; then
      [ "$m_start:$m_iwpad_auto:$s_pad" = iw-pad.exe:1:native ]
    else
      [ "$m_mod:$s_pad" = none:map ]
    fi
    steam_args 1920 1080 120 1
    [[ "${s_argv[*]}" != *gpad_enabled* ]]
    if [ "$part" = sp ]; then
      [[ "${s_argv[*]}" = *'aim_lockon_enabled 1'* && "${s_argv[*]}" != *thumbstick_default* ]]
    fi
    # Real WaW 1.7 binaries have gpad_present / XInputGetState (no gpad_enabled!),
    # SteamStub builds carry .bind, and 1.2-1.7 folders ship main/iw_27.iwd.
    # All of them must detect native gamepad (never launching pad-mapper) AND
    # still accept IW-Pad on SP (iw-pad32-auto.dll suppresses native XInput).
    for marker_kind in gpad_present XInputGetState steamstub iwd27; do
      rm -rf "$dir/main"
      cp "$probe" "$dir/$s_exe"
      case "$marker_kind" in
        gpad_present)   printf gpad_present >> "$dir/$s_exe" ;;
        XInputGetState) printf XInputGetState >> "$dir/$s_exe" ;;
        steamstub)      printf '.bind' >> "$dir/$s_exe" ;;
        iwd27)          mkdir -p "$dir/main"; : > "$dir/main/iw_27.iwd" ;;
      esac
      select_title waw "$part"
      steam_waw_controller "$dir/$s_exe"
      [ "$waw_has_gpad:$s_pad" = 1:native ]
      steam_mod_prepare "$dir"
      if [ "$part" = sp ]; then
        [ "$m_mod:$m_start:$m_iwpad_auto:$s_pad" = iwpad:iw-pad.exe:1:native ]
        steam_args 1920 1080 120 1
        [[ "${s_argv[*]}" != *gpad_enabled* && "${s_argv[*]}" != *thumbstick_default* && "${s_argv[*]}" = *'aim_lockon_enabled 1'* ]]
      else
        [ "$m_mod:$s_pad:$waw_has_gpad" = none:native:1 ]
      fi
    done
    rm -rf "$dir/main"
    # T4Me on WaW SP must also keep s_pad=native (never launching pad-mapper).
    if [ "$part" = sp ]; then
      STEAM_MOD_WAW=t4me OWN_MOD_WAW=t4me
      select_title waw sp
      cp "$probe" "$dir/$s_exe"
      printf gpad_present >> "$dir/$s_exe"
      steam_waw_controller "$dir/$s_exe"
      steam_mod_prepare "$dir"
      [ "$m_mod:$s_pad:$waw_has_gpad" = t4me:native:1 ]
      STEAM_MOD_WAW=iwpad OWN_MOD_WAW=iwpad
    fi
    # Native WaW 1.7 with no mod selected: gpad_enabled + console aim + profile repair.
    STEAM_MOD_WAW=none OWN_MOD_WAW=none
    select_title waw "$part"
    cp "$probe" "$dir/$s_exe"
    printf gpad_present >> "$dir/$s_exe"
    steam_waw_controller "$dir/$s_exe"
    steam_mod_prepare "$dir"
    [ "$m_mod:$s_pad:$waw_has_gpad" = none:native:1 ]
    cfg="$profiles/player/config.cfg"
    [ "$part" = sp ] || cfg="$profiles/player/config_mp.cfg"
    [ "$(steam_waw_profile)" = "$cfg" ]
    rm -f "$cfg"
    steam_args 1920 1080 120 1
    [[ "${s_argv[*]}" = *'gpad_enabled 1'*'aim_lockon_enabled 1'*thumbstick_default*buttons_default_alt* ]]
    printf 'bind BUTTON_A "+custom"\r\n' > "$cfg"
    steam_args 1920 1080 120 0
    [[ "${s_argv[*]}" = *thumbstick_default* && "${s_argv[*]}" != *buttons_default_alt* ]]
    printf 'bindaxis A_RTRIGGER VA_ATTACK\r\n' > "$cfg"
    steam_args 1920 1080 120 0
    [[ "${s_argv[*]}" != *thumbstick_default* && "${s_argv[*]}" = *buttons_default_alt* ]]
    printf 'bind BUTTON_B "+custom"\n' >> "$cfg"
    steam_args 1920 1080 120 0
    [[ "${s_argv[*]}" != *thumbstick_default* && "${s_argv[*]}" != *buttons_default_alt* ]]
    [ -z "$(steam_waw_mapper_layout)" ]
    printf 'bind KP_INS "+speed_throw"\r\n' >> "$cfg"
    [ "$(steam_waw_mapper_layout)" = keys ]
    STEAM_MOD_WAW=iwpad OWN_MOD_WAW=iwpad
  done
done
for status in disabled installed partial pending; do
  case "$status" in
    disabled) msg='unsupported game build (timestamp abc, size 9000); controller support disabled' ;;
    installed) msg='hooks installed' ;;
    partial) msg='some hooks failed' ;;
    pending) msg='IW-Pad loaded'; status= ;;
  esac
  printf 'IW-Pad loaded\r\nauto-scan MW3 x86 failed\r\n%s\r\n' "$msg" > "$tmp/pad.log"
  [ -z "$(steam_waw_iwpad_status "$tmp/pad.log" "$(stat -f %i "$tmp/pad.log")")" ]
  [ "$(steam_waw_iwpad_status "$tmp/pad.log")" = "$status" ]
done
echo 'WaW controller selection, profiles and IW-Pad messages passed'

unset SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS SDL_JOYSTICK_HIDAPI SDL_JOYSTICK_HIDAPI_PS4 \
  SDL_JOYSTICK_HIDAPI_PS5 SDL_JOYSTICK_HIDAPI_PS3 SDL_JOYSTICK_HIDAPI_SWITCH \
  SDL_JOYSTICK_HIDAPI_JOY_CONS SDL_JOYSTICK_HIDAPI_COMBINE_JOY_CONS SDL_JOYSTICK_HIDAPI_GAMECUBE \
  SDL_JOYSTICK_HIDAPI_STADIA SDL_JOYSTICK_HIDAPI_LUNA SDL_JOYSTICK_HIDAPI_XBOX \
  SDL_JOYSTICK_HIDAPI_PS4_RUMBLE SDL_JOYSTICK_HIDAPI_PS5_RUMBLE \
  SDL_GAMECONTROLLER_USE_BUTTON_LABELS SIL_BATCH_SDL_STICKS SIL_PS4_BT_RUMBLE SIL_PS5_BT_RUMBLE \
  SIL_NINTENDO_BUTTON_LABELS SDL_STICKS SWITCH_STICKS
( . "$kit/tools/configure-ds4.sh"
  [ "$SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS:$SDL_JOYSTICK_HIDAPI:$SDL_JOYSTICK_HIDAPI_PS4:$SDL_JOYSTICK_HIDAPI_PS5:$SDL_JOYSTICK_HIDAPI_PS3:$SDL_JOYSTICK_HIDAPI_SWITCH:$SDL_JOYSTICK_HIDAPI_XBOX" = 1:1:1:1:1:1:1 ]
  [ -z "${SDL_JOYSTICK_HIDAPI_PS4_RUMBLE+x}" ] && [ -z "${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE+x}" ]
  [ "$SDL_GAMECONTROLLER_USE_BUTTON_LABELS:$SIL_BATCH_SDL_STICKS" = 0:1 ]
  # Stale ="0" rumble keys from v1.7.0-v1.7.2 user.reg are pruned by default, while explicit 0/1 writes them.
  mkdir -p "$tmp/ds4-reg-pfx"
  cat > "$tmp/ds4-reg-pfx/user.reg" <<'REG'
WINE REGISTRY Version 2

[Environment] 1700000000
"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS4_RUMBLE"="0"
"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS5_RUMBLE"="0"
"UNRELATED_KEY"="keep"
REG
  configure_ds4_cx_env "$tmp/ds4-reg-pfx"
  ! grep -Fq '__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS4_RUMBLE' "$tmp/ds4-reg-pfx/user.reg"
  ! grep -Fq '__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS5_RUMBLE' "$tmp/ds4-reg-pfx/user.reg"
  grep -Fq '"UNRELATED_KEY"="keep"' "$tmp/ds4-reg-pfx/user.reg"
  SIL_PS4_BT_RUMBLE=0 SIL_PS5_BT_RUMBLE=1 configure_ds4_env
  [ "$SDL_JOYSTICK_HIDAPI_PS4_RUMBLE:$SDL_JOYSTICK_HIDAPI_PS5_RUMBLE" = 0:1 ]
  configure_ds4_cx_env "$tmp/ds4-reg-pfx"
  grep -Fq '"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS4_RUMBLE"="0"' "$tmp/ds4-reg-pfx/user.reg"
  grep -Fq '"__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS5_RUMBLE"="1"' "$tmp/ds4-reg-pfx/user.reg"
  unset SIL_PS4_BT_RUMBLE SIL_PS5_BT_RUMBLE
  configure_ds4_env
  [ -z "${SDL_JOYSTICK_HIDAPI_PS4_RUMBLE+x}" ] && [ -z "${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE+x}" ]
  configure_ds4_cx_env "$tmp/ds4-reg-pfx"
  ! grep -Fq '__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS4_RUMBLE' "$tmp/ds4-reg-pfx/user.reg"
  ! grep -Fq '__CX_UNIX_SDL_JOYSTICK_HIDAPI_PS5_RUMBLE' "$tmp/ds4-reg-pfx/user.reg" )
( export SDL_JOYSTICK_HIDAPI=0; . "$kit/tools/configure-ds4.sh"; [ "$SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS:$SDL_JOYSTICK_HIDAPI" = 1:0 ] && [ -z "${SDL_JOYSTICK_HIDAPI_PS4+x}" ] && [ -z "${SDL_JOYSTICK_HIDAPI_PS5+x}" ] && [ -z "${SDL_JOYSTICK_HIDAPI_SWITCH+x}" ] )
( export SDL_JOYSTICK_HIDAPI_PS4=0 SDL_JOYSTICK_HIDAPI_SWITCH=0 SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS=0 SIL_PS4_BT_RUMBLE=1 SIL_NINTENDO_BUTTON_LABELS=1
  . "$kit/tools/configure-ds4.sh"
  [ "$SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS:$SDL_JOYSTICK_HIDAPI_PS4:$SDL_JOYSTICK_HIDAPI_PS5:$SDL_JOYSTICK_HIDAPI_SWITCH" = 0:0:1:0 ]
  [ "$SDL_JOYSTICK_HIDAPI_PS4_RUMBLE:$SDL_GAMECONTROLLER_USE_BUTTON_LABELS" = 1:1 ] && [ -z "${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE+x}" ] )
( export SDL_JOYSTICK_HIDAPI_PS4_RUMBLE=0 SIL_PS4_BT_RUMBLE=1
  . "$kit/tools/configure-ds4.sh"
  [ "$SDL_JOYSTICK_HIDAPI_PS4_RUMBLE" = 0 ] )
select_title bo3 sp
[ "$s_pad:$s_kind" = native:t7 ]
for part in sp mp zm; do
  select_title bo2 "$part"
  [ "$s_kind:$s_api:$s_exe" = "t6:d3d11:t6$part.exe" ]
  steam_mod_prepare "$dir"
  if [ "$part" = sp ]; then [ "$s_exe" = T6SP-Mod.exe ]; else [ "$s_exe" = "t6$part.exe" ]; fi
  select_title wwii "$part"
  steam_args 2560 1440 160 0
  case "$part" in
    sp) [ "$s_app:$s_exe" = 476600:s2_sp64_ship.exe ] ;;
    mp) [ "$s_app:$s_exe" = 476620:s2_mp64_ship.exe ] && [[ "${s_argv[*]}" != *zombiesMode* ]] || exit 1 ;;
    zm) [ "$s_app:$s_exe" = 476620:s2_mp64_ship.exe ] && [[ "${s_argv[*]}" = *'+zombiesMode 1'* ]] || exit 1 ;;
  esac
done
printf sp > "$dir/steam_api.dll_sp"
printf shared > "$dir/steam_api.dll_zmp"
for part in sp mp sp zm; do
  steam_bo2_library "$dir" "$part"
  if [ "$part" = sp ]; then expected=sp; else expected=shared; fi
  [ "$(cat "$dir/steam_api.dll")" = "$expected" ]
done
printf custom > "$dir/steam_api.dll"
steam_bo2_library "$dir" mp
[ "$(cat "$dir/steam_api.dll")" = custom ]
echo 'Controller preferences, BO3, BO2 and WWII routes passed'

fail44='printf "waveOutOpen(44100)=32\r\nwaveOutOpen(44100)=32\r\nwaveOutOpen(22050)=0\r\nwaveOutOpen(44100)=32\r\n"; exit 22'
restore() { /usr/bin/python3 -I "$kit/tools/miles-audio.py" restore "$miles_cfg" "$miles_prior"; }
# No legacy audio probe, override or config restoration on newer engines.
for game in waw bo2 iw; do
  for part in sp mp; do
    s_id=$game s_part=$part miles_cfg= miles_prior=
    s_argv=(+set r_fullscreen 1)
    steam_miles_audio /bin/sh -c 'touch "$1"' sh "$tmp/unexpected-audio-probe"
    [ ! -e "$tmp/unexpected-audio-probe" ] && [ -z "$miles_cfg$miles_prior" ] &&
      [ "${s_argv[*]}" = "+set r_fullscreen 1" ] || exit 1
  done
done
for game in cod1 uo; do
  for part in sp mp; do
    select_title "$game" "$part"
    s_argv=(+set r_fullscreen 1)
    steam_miles_audio /bin/sh -c "$fail44"
    stem=Main/config
    [ "$game" = cod1 ] || stem=uo/uoconfig
    [ "$part" = sp ] || stem=${stem}_mp
    [ "$miles_cfg" = "$dir/$stem.cfg" ]
    [ "$miles_prior" = absent ]
    [[ "${s_argv[*]}" = *'+set s_khz 22' ]]
    mkdir -p "${miles_cfg%/*}"
    printf 'seta s_khz "22"\r\nseta r_mode "5"\r\n' > "$miles_cfg"
    restore
    printf 'seta r_mode "5"\r\n' | cmp - "$miles_cfg"
  done
done
printf 'seta s_khz "44" // original\r\n' > "$miles_cfg"
for cmd in 'echo "waveOutOpen(44100)=0"' 'exit 22' 'echo "waveOutOpen(22050)=1"; exit 22' 'exit 1'; do
  s_argv=(+set r_mode 5)
  steam_miles_audio /bin/sh -c "$cmd"
  [ -z "$miles_prior" ]
done
steam_miles_audio /bin/sh -c "$fail44"
printf 'seta r_mode "6"\r\nseta s_khz "22"\r\n' > "$miles_cfg"
restore
printf 'seta r_mode "6"\r\nseta s_khz "44" // original\r\n' | cmp - "$miles_cfg"
for rate in 11 22 48 custom; do
  printf 'seta s_khz "%s"\r\n' "$rate" > "$miles_cfg"
  s_argv=(+set r_mode 5)
  steam_miles_audio /bin/sh -c "$fail44"
  [ -z "$miles_prior" ]
done
rm "$miles_cfg"
s_argv=(+set S_KHZ 44)
steam_miles_audio /bin/sh -c "$fail44"
[ "${s_argv[*]}" = '+set S_KHZ 44' ]
echo 'CoD/UO audio fallback, explicit overrides and config restoration passed'

game="$tmp/steamapps/common/WWII"
mkdir -p "$game/players2"
printf '"buildid" "22081346"\r\n"LastOwner" "12345678901234567"\r\n' > "$game/../../appmanifest_476600.acf"
printf 'seta r_mode "1280x720"\r\nseta name "PRIVATE"\n' > "$game/players2/user_config.cfg"
printf executable > "$game/s2_sp64_ship.exe"
export SIL_STEAM_RELAY=1 DXMT_CONFIG='d3d11.maxFrameLatency=2;private=PRIVATE;'
result=$(/usr/bin/python3 -I "$kit/tools/wwii-context.py" sp "$game" native)
[[ "$result" = *'WWII mode=sp'*'WWII relay=True'*'WWII wininet=native'*'WWII build-476600=22081346'* ]]
[[ "$result" = *'WWII exe-bytes=10'*'WWII resolution=1280x720'*'WWII frame-latency=2'* ]]
[[ "$result" != *PRIVATE* && "$result" != *12345678901234567* && "$result" != *'/Users/'* && "$result" != *"$tmp"* ]]
echo 'WWII mode, asset and graphics context privacy passed'
