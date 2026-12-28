#!/bin/bash
# Multi-variant parity regression test suite (strictly offline, temp SIL_HOME).
# Covers MW2R Battle.net vs Own Files, Steam BO3/Mod Tools, Steam/Own BO2,
# Ghosts framed-windowed & t=iw6, Steam/Own MW2/CoD2/WaW/BO1/iw3spmod,
# AW & WWII screen/cap guards, CoD1/UO SIL_COD1_MP_STICK, Horizon MW launcher
# cursor_fix=0, and Swift GameCatalog/SettingsViews parity.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-$root/kit}
tmp=$(mktemp -d)
trap 'chmod -R u+w "$tmp" 2>/dev/null || true; rm -rf "$tmp"' EXIT
on() { [ "${!1:-1}" != 0 ]; }

# --- Part 1: MW2R Battle.net vs Own Files parity ---
(
  home="$tmp/mw2r-home"
  WINEPREFIX="$tmp/mw2r-pfx"
  mkdir -p "$home/cache" "$WINEPREFIX"
  . "$kit/tools/battlenet-games.sh"

  # 1A. bnet_cfg_batch: case-insensitive match, canonical key output, CRLF, read-only chmod u+w
  ro_cfg="$tmp/mw2r-ro.cfg"
  printf 'SETA 0x2f6f0b0f "1"\nSETA R_Mode "1280x720"\nseta other_key "keep"\n' > "$ro_cfg"
  chmod 0444 "$ro_cfg"
  bnet_cfg_batch "$ro_cfg" 0x2F6F0B0F=0 r_mode=2560x1440 0x72C6D8D9=1
  [ -w "$ro_cfg" ]
  [ "$(grep -ciE '^[[:space:]]*seta[[:space:]]+0x2f6f0b0f[[:space:]]' "$ro_cfg")" -eq 1 ]
  [ "$(grep -ciE '^[[:space:]]*seta[[:space:]]+r_mode[[:space:]]' "$ro_cfg")" -eq 1 ]
  grep -Fq $'seta 0x2F6F0B0F "0"\r' "$ro_cfg"
  grep -Fq $'seta r_mode "2560x1440"\r' "$ro_cfg"
  grep -Fq $'seta 0x72C6D8D9 "1"\r' "$ro_cfg"
  grep -Fq 'seta other_key "keep"' "$ro_cfg"

  # 1B. bnet_config mw2r (vanilla + h2mod) vs steam_config mw2r:
  #     case-insensitive Players2/, MW2R_PRELOAD unset/0/1, r_mode preservation, STEAM_SCREEN=0
  for mode in bnet-vanilla bnet-h2mod own-h2mod; do
    gdir="$tmp/mw2r-$mode"
    mkdir -p "$gdir/Players2/h2-mod"
    if [ "$mode" = bnet-vanilla ]; then
      cfg="$gdir/Players2/config.cfg"
      k_mode="0x118929AD"
      m_mod=none
    else
      cfg="$gdir/Players2/h2-mod/config.cfg"
      k_mode="r_mode"
      m_mod=h2mod
    fi
    # Pre-existing lowercase r_mode must survive first-launch .defaults-* intact
    printf 'SETA %s "1920x1080"\r\n' "$(printf '%s' "$k_mode" | tr '[:upper:]' '[:lower:]')" > "$cfg"
    marks="$tmp/marks-$mode"
    unset MW2R_PRELOAD STEAM_SCREEN
    SIL_RAM_GB=16 SIL_GPU_CORES=16 SIL_MAIN_MONITOR="Built-in Retina Display"
    if [ "$mode" = own-h2mod ]; then
      (
        . "$kit/tools/steam-games.sh"
        s_id=mw2r s_part=sp s_kind=h2 s_exe=h2-mod.exe
        steam_config "$gdir" 2560 1440 160 "$marks"
      )
    else
      b_id=mw2r
      bnet_config "$gdir" 2560 1440 160 160
    fi
    # Pre-existing 1920x1080 must NOT be overwritten by 2560x1440
    tr -d '\r' < "$cfg" | grep -Eiq "^seta $k_mode \"1920x1080\"$"
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x2F6F0B0F "0"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x5BFB3A52 "Built-in Retina Display"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x2950CB6D "0"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x8BF035B2 "0"'

    # Simulate user enabling preload in-game: unset MW2R_PRELOAD must preserve "1"
    sed -i '' 's/"0"/"1"/g' "$cfg"
    unset MW2R_PRELOAD
    if [ "$mode" = own-h2mod ]; then
      (
        . "$kit/tools/steam-games.sh"
        s_id=mw2r s_part=sp s_kind=h2 s_exe=h2-mod.exe
        steam_config "$gdir" 2560 1440 160 "$marks"
      )
    else
      bnet_config "$gdir" 2560 1440 160 160
    fi
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x2950CB6D "1"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x8BF035B2 "1"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x2F6F0B0F "0"'

    # Explicit MW2R_PRELOAD=0 forces both off; MW2R_PRELOAD=1 forces both on
    for val in 0 1; do
      if [ "$mode" = own-h2mod ]; then
        (
          . "$kit/tools/steam-games.sh"
          s_id=mw2r s_part=sp s_kind=h2 s_exe=h2-mod.exe
          MW2R_PRELOAD=$val steam_config "$gdir" 2560 1440 160 "$marks"
        )
      else
        MW2R_PRELOAD=$val bnet_config "$gdir" 2560 1440 160 160
      fi
      tr -d '\r' < "$cfg" | grep -Fxq "seta 0x2950CB6D \"$val\""
      tr -d '\r' < "$cfg" | grep -Fxq "seta 0x8BF035B2 \"$val\""
    done
  done

  # 1C. STEAM_SCREEN=0 on clean first start must NOT write r_mode in either Battle.net or Own MW2R
  for mode in bnet own; do
    gdir="$tmp/mw2r-noscr-$mode"
    mkdir -p "$gdir/players2/h2-mod"
    if [ "$mode" = bnet ]; then
      home="$tmp/mw2r-noscr-home"
      mkdir -p "$home/cache"
      b_id=mw2r m_mod=h2mod STEAM_SCREEN=0 bnet_config "$gdir" 2560 1440 160 160
    else
      (
        . "$kit/tools/steam-games.sh"
        s_id=mw2r s_part=sp s_kind=h2 s_exe=h2-mod.exe
        STEAM_SCREEN=0 steam_config "$gdir" 2560 1440 160 "$tmp/mw2r-noscr-marks"
      )
    fi
    ! grep -Eiq '^[[:space:]]*seta[[:space:]]+r_mode[[:space:]]' "$gdir/players2/h2-mod/config.cfg"
    tr -d '\r' < "$gdir/players2/h2-mod/config.cfg" | grep -Fxq 'seta 0x2F6F0B0F "0"'
  done

  # 1D. bnet_h2_args vs steam_args (h2) CLI parity
  SIL_MAIN_MONITOR="Studio Display" GAME_ARGS="+set custom_dvar 42"
  unset STEAM_SCREEN MW2R_AUTO_UPDATE
  bnet_h2_args 1 2560 1440 160
  b_args=" ${bnet_h2_argv[*]} "
  [[ $b_args == *" -singleplayer "* ]]
  [[ $b_args == *" +set 0x72C6D8D9 1 +set 0x6613E175 1 "* ]]
  [[ $b_args == *" +set 0x5BFB3A52 Studio Display "* ]]
  [[ $b_args == *" +set 0xDB27C739 160.00 Hz "* ]]
  [[ $b_args == *" +set r_mode 2560x1440 "* ]]
  [[ $b_args == *" +set cg_auto_update 0 "* ]]
  [[ $b_args == *" +set custom_dvar 42 "* ]]
  bnet_h2_args 0 2560 1440 160
  [[ " ${bnet_h2_argv[*]} " != *"r_mode"* ]]
  STEAM_SCREEN=0 bnet_h2_args 1 2560 1440 160
  [[ " ${bnet_h2_argv[*]} " != *"0x72C6D8D9"* ]]
  [[ " ${bnet_h2_argv[*]} " == *" +set cg_auto_update 0 "* ]]

  (
    . "$kit/tools/steam-games.sh"
    s_kind=h2 s_id=mw2r s_exe=h2-mod.exe
    SIL_MAIN_MONITOR="Studio Display"
    unset STEAM_SCREEN MW2R_AUTO_UPDATE
    steam_args 2560 1440 160 1
    o_args=" ${s_argv[*]} "
    [[ $o_args == *" +set 0x5BFB3A52 Studio Display "* ]]
    [[ $o_args == *" +set 0xDB27C739 160.00 Hz "* ]]
    [[ $o_args == *" +set r_mode 2560x1440 "* ]]
    [[ $o_args == *" +set cg_auto_update 0 "* ]]
  )
)
echo "Part 1 (MW2R Battle.net vs Own Files full parity) passed"

# --- Part 2: Steam BO3 STEAM_SCREEN=0 & Mod Tools parity ---
(
  . "$kit/tools/steam-games.sh"
  s_id=bo3 s_part=sp s_kind=t7 s_exe=BlackOps3.exe
  gdir="$tmp/bo3"
  marks="$tmp/bo3-marks"
  mkdir -p "$gdir/players" "$marks"
  printf 'FullScreenMode = "0"\r\nWindowSize = "1280x720"\r\nRefreshRate = "60"\r\n' > "$gdir/players/config.ini"
  : > "$marks/.defaults-bo3"
  STEAM_SCREEN=0 maxfps=160 steam_config "$gdir" 2560 1440 160 "$marks"
  tr -d '\r' < "$gdir/players/config.ini" | grep -Fxq 'FullScreenMode = "0"'
  tr -d '\r' < "$gdir/players/config.ini" | grep -Fxq 'WindowSize = "1280x720"'

  # Explicit STEAM_BO3_STEAM_SCREEN=1 overrides legacy BOIII_SCREEN=0
  STEAM_BO3_STEAM_SCREEN=1 BOIII_SCREEN=0 STEAM_SCREEN=1 maxfps=160 steam_config "$gdir" 2560 1440 160 "$marks"
  tr -d '\r' < "$gdir/players/config.ini" | grep -Fxq 'FullScreenMode = "1"'
  tr -d '\r' < "$gdir/players/config.ini" | grep -Fxq 'WindowSize = "2560x1440"'
  tr -d '\r' < "$gdir/players/config.ini" | grep -Fxq 'MaxFPS = "160"'
)
grep -Fq 'STEAM_BO3_${_mt_key}' "$kit/bo3-modtools.sh"
grep -Fq 'mt_sync_module winemac.so' "$kit/bo3-modtools.sh"
grep -Fq '.defaults-bo3' "$kit/bo3-modtools.sh"
echo "Part 2 (Steam BO3 STEAM_SCREEN=0 & Mod Tools parity) passed"

# --- Part 3: Steam/Own BO2 config persistence, SKIP_INTRO, hardware_{mp,zm}.chp ---
(
  . "$kit/tools/steam-games.sh"
  s_id=bo2 s_kind=t6 s_exe=t6mp.exe s_part=mp maxfps=160
  gdir="$tmp/bo2"
  mkdir -p "$gdir/players"

  # Must NOT create a blank config_mp.cfg when missing
  steam_config "$gdir" 2560 1440 160 "$tmp/bo2-marks"
  [ ! -e "$gdir/players/config_mp.cfg" ]

  # When config exists: writes com_maxfps 0, r_vsync 0, primary borderless (0,0), MSAA_FIX 4, SKIP_INTRO
  printf 'seta r_fullscreen "2"\r\nseta vid_xpos "12"\r\nseta vid_ypos "9"\r\nseta r_aaSamples "8"\r\nseta com_maxfps "85"\r\nseta r_vsync "1"\r\n' > "$gdir/players/config_mp.cfg"
  SKIP_INTRO=0 steam_config "$gdir" 2560 1440 160 "$tmp/bo2-marks"
  tr -d '\r' < "$gdir/players/config_mp.cfg" | grep -Fxq 'seta com_maxfps "0"'
  tr -d '\r' < "$gdir/players/config_mp.cfg" | grep -Fxq 'seta r_vsync "0"'
  tr -d '\r' < "$gdir/players/config_mp.cfg" | grep -Fxq 'seta vid_xpos "0"'
  tr -d '\r' < "$gdir/players/config_mp.cfg" | grep -Fxq 'seta vid_ypos "0"'
  tr -d '\r' < "$gdir/players/config_mp.cfg" | grep -Fxq 'seta r_aaSamples "4"'
  tr -d '\r' < "$gdir/players/config_mp.cfg" | grep -Fxq 'seta com_introPlayed "0"'

  SKIP_INTRO=0 steam_args 2560 1440 160 0
  [[ " ${s_argv[*]} " == *" +set com_introPlayed 0 "* ]]

  # Framed windowed BO2 must NOT zero vid_xpos/vid_ypos
  printf 'seta r_fullscreen "0"\r\nseta vid_xpos "120"\r\nseta vid_ypos "80"\r\n' > "$gdir/players/config_zm.cfg"
  s_part=zm s_exe=t6zm.exe
  steam_config "$gdir" 2560 1440 160 "$tmp/bo2-marks"
  tr -d '\r' < "$gdir/players/config_zm.cfg" | grep -Fxq 'seta vid_xpos "120"'
  tr -d '\r' < "$gdir/players/config_zm.cfg" | grep -Fxq 'seta vid_ypos "80"'
)
grep -Fq 'mp) bo2_seed_profile "$bo2_players" hardware_mp ;;' "$kit/launch.sh"
grep -Fq 'zm) bo2_seed_profile "$bo2_players" hardware_zm ;;' "$kit/launch.sh"
echo "Part 3 (Steam/Own BO2 config persistence, SKIP_INTRO, hardware_{mp,zm}.chp) passed"

# --- Part 4: Ghosts framed-windowed CLI safety & t=iw6 parity ---
(
  . "$kit/tools/steam-games.sh"
  s_id=ghosts s_kind=iw6 s_part=sp s_exe=iw6sp64_ship.exe
  dir="$tmp/ghosts"
  mkdir -p "$dir/players2"
  printf 'seta r_displayMode "windowed"\r\nseta r_mode "1600x900"\r\n' > "$dir/players2/config.cfg"
  unset STEAM_SCREEN
  steam_args 2560 1440 160 0
  args=" ${s_argv[*]} "
  [[ $args != *"windowed (no border)"* ]]
  [[ $args != *"r_mode"* ]]

  # Exclusive fullscreen profile gets upgraded to borderless when STEAM_SCREEN!=0
  printf 'seta r_displayMode "fullscreen"\r\n' > "$dir/players2/config.cfg"
  steam_args 2560 1440 160 0
  [[ " ${s_argv[*]} " == *"windowed (no border)"* ]]

  # STEAM_SCREEN=0 skips borderless CLI & config override
  STEAM_SCREEN=0 steam_args 2560 1440 160 0
  [[ " ${s_argv[*]} " != *"windowed (no border)"* ]]
  STEAM_SCREEN=0 steam_config "$dir" 2560 1440 160 "$tmp/ghosts-marks"
  tr -d '\r' < "$dir/players2/config.cfg" | grep -Fxq 'seta r_displayMode "fullscreen"'
)
grep -Fq '[ -f "$profile" ] && console_aim "$profile"' "$kit/launch.sh"
grep -Fq ': "${IW6_ASYNC:=${BO2_ASYNC:-1}}" "${IW6_FRAME_PACING:=${BO2_FRAME_PACING:-1}}"' "$kit/launch.sh"
grep -Fq 'iw6_guard_pid=' "$kit/launch.sh"
echo "Part 4 (Ghosts framed-windowed CLI safety & t=iw6 parity) passed"

# --- Part 5: 32-bit MW2 r_gpuSync=off, CoD2 borderless, WaW DXVK warm, BO1 VSync/MSAA, iw3spmod ---
(
  home="$tmp/iw3-home"
  . "$kit/tools/steam-games.sh"
  . "$kit/tools/steam-mods.sh"

  # 5A. 32-bit & 64-bit MW2 under mtld3d write IW4X-parity cvars, clamp MSAA 8 -> 4,
  #     apply first-start quality defaults once (without overwriting existing player AA),
  #     and honor IW_PRELOAD=0 and IW4_VSYNC=1.
  for mw2_api in d3d9 d3d9x64; do
    mw2_dir="$tmp/mw2-$mw2_api"
    mw2_marks="$tmp/mw2-marks-$mw2_api"
    mkdir -p "$mw2_dir/players"
    printf 'seta r_aaSamples "8"\r\n' > "$mw2_dir/players/config.cfg"
    s_id=mw2 s_kind=iw s_api=$mw2_api s_part=sp s_exe=iw4sp.exe mtld3d_active=1 maxfps=160
    unset IW_PRELOAD IW4_VSYNC STEAM_SCREEN
    steam_config "$mw2_dir" 2560 1440 160 "$mw2_marks"
    tr -d '\r' < "$mw2_dir/players/config.cfg" | grep -Fxq 'seta r_multiGpu "1"'
    tr -d '\r' < "$mw2_dir/players/config.cfg" | grep -Fxq 'seta in_gpuSync "0"'
    tr -d '\r' < "$mw2_dir/players/config.cfg" | grep -Fxq 'seta r_gpuSync "off"'
    tr -d '\r' < "$mw2_dir/players/config.cfg" | grep -Fxq 'seta r_gpuSync2 "0"'
    tr -d '\r' < "$mw2_dir/players/config.cfg" | grep -Fxq 'seta r_preloadShaders "1"'
    tr -d '\r' < "$mw2_dir/players/config.cfg" | grep -Fxq 'seta r_vsync "0"'
    tr -d '\r' < "$mw2_dir/players/config.cfg" | grep -Fxq 'seta r_aspectRatio "auto"'
    tr -d '\r' < "$mw2_dir/players/config.cfg" | grep -Fxq 'seta r_aaSamples "4"'
    tr -d '\r' < "$mw2_dir/players/config.cfg" | grep -Fxq 'seta r_picmip_manual "0"'
    tr -d '\r' < "$mw2_dir/players/config.cfg" | grep -Fxq 'seta r_texFilterAnisoMax "16"'
    # Subsequent launch preserves player's chosen AA (2x), honors IW_PRELOAD=0 and IW4_VSYNC=1
    printf 'seta r_aaSamples "2"\r\nseta r_vsync "1"\r\n' > "$mw2_dir/players/config.cfg"
    IW_PRELOAD=0 IW4_VSYNC=1 steam_config "$mw2_dir" 2560 1440 160 "$mw2_marks"
    tr -d '\r' < "$mw2_dir/players/config.cfg" | grep -Fxq 'seta r_aaSamples "2"'
    tr -d '\r' < "$mw2_dir/players/config.cfg" | grep -Fxq 'seta r_preloadShaders "0"'
    tr -d '\r' < "$mw2_dir/players/config.cfg" | grep -Fxq 'seta r_vsync "1"'
  done

  # 5B. CoD2 primary borderless zeroes vid_xpos/vid_ypos
  cod2_dir="$tmp/cod2"
  mkdir -p "$cod2_dir/main/players/P1"
  printf 'P1' > "$cod2_dir/main/players/active.txt"
  printf 'seta r_fullscreen "2"\r\nseta vid_xpos "15"\r\nseta vid_ypos "15"\r\n' > "$cod2_dir/main/players/P1/config.cfg"
  s_id=cod2 s_kind=q3 s_api=d3d9 s_part=sp s_exe=CoD2SP_s.exe
  STEAM_SCREEN=0 steam_config "$cod2_dir" 2560 1440 160 "$tmp/cod2-marks"
  tr -d '\r' < "$cod2_dir/main/players/P1/config.cfg" | grep -Fxq 'seta vid_xpos "0"'
  tr -d '\r' < "$cod2_dir/main/players/P1/config.cfg" | grep -Fxq 'seta vid_ypos "0"'

  # 5C. WaW DXVK fallback writes r_shaderWarming=1 (and 0 when WAW_WARM=0), and steam_args passes +set r_shaderWarming on first launch
  waw_pfx="$tmp/waw-pfx"
  waw_prof="$waw_pfx/drive_c/users/crossover/AppData/Local/Activision/CoDWaW/players/profiles"
  mkdir -p "$waw_prof/Player"
  printf 'Player' > "$waw_prof/active.txt"
  printf 'seta r_shaderWarming "0"\r\n' > "$waw_prof/Player/config.cfg"
  WINEPREFIX="$waw_pfx" s_id=waw s_kind=iw s_api=d3d9 s_part=sp s_exe=CoDWaW.exe mtld3d_active=0 maxfps=160
  unset WAW_WARM STEAM_SCREEN
  steam_args 2560 1440 160 1
  [[ " ${s_argv[*]} " == *" +set r_shaderWarming 1 "* ]]
  WAW_WARM=0 steam_args 2560 1440 160 1
  [[ " ${s_argv[*]} " == *" +set r_shaderWarming 0 "* ]]
  steam_config "$tmp/waw-game" 2560 1440 160 "$tmp/waw-marks"
  tr -d '\r' < "$waw_prof/Player/config.cfg" | grep -Fxq 'seta r_shaderWarming "1"'
  WAW_WARM=0 steam_config "$tmp/waw-game" 2560 1440 160 "$tmp/waw-marks"
  tr -d '\r' < "$waw_prof/Player/config.cfg" | grep -Fxq 'seta r_shaderWarming "0"'

  # 5D. BO1 honors BO1_VSYNC=1, clamps r_aaSamples 16 -> 4, and writes r_shaderWarming=0 when BO1_WARM=0 under DXVK
  bo1_dir="$tmp/bo1"
  mkdir -p "$bo1_dir/players"
  printf 'seta r_vsync "1"\r\nseta r_aaSamples "16"\r\nseta r_shaderWarming "1"\r\n' > "$bo1_dir/players/config.cfg"
  s_id=bo1 s_kind=iw s_api=d3d9 s_part=sp s_exe=BlackOps.exe mtld3d_active=1 maxfps=160
  BO1_VSYNC=1 steam_config "$bo1_dir" 2560 1440 160 "$tmp/bo1-marks"
  tr -d '\r' < "$bo1_dir/players/config.cfg" | grep -Fxq 'seta r_vsync "1"'
  tr -d '\r' < "$bo1_dir/players/config.cfg" | grep -Fxq 'seta r_aaSamples "4"'
  tr -d '\r' < "$bo1_dir/players/config.cfg" | grep -Fxq 'seta r_shaderWarming "0"'
  printf 'seta r_shaderWarming "1"\r\n' > "$bo1_dir/players/config.cfg"
  mtld3d_active=0 BO1_WARM=0 steam_config "$bo1_dir" 2560 1440 160 "$tmp/bo1-marks"
  tr -d '\r' < "$bo1_dir/players/config.cfg" | grep -Fxq 'seta r_shaderWarming "0"'

  # 5D2. 64-bit Steam MW3 under mtld3d writes Plutonium IW5 parity cvars & first-start defaults without clobbering existing AA, and clamps MSAA 8 -> 4
  mw3_dir="$tmp/mw3"
  mw3_marks="$tmp/mw3-marks"
  mkdir -p "$mw3_dir/players2"
  printf 'seta r_preloadShaders "0"\r\n' > "$mw3_dir/players2/config.cfg"
  s_id=mw3 s_kind=iw s_api=d3d9x64 s_part=sp s_exe=iw5sp.exe mtld3d_active=1 maxfps=160
  unset IW_PRELOAD IW5_VSYNC STEAM_SCREEN
  steam_config "$mw3_dir" 2560 1440 160 "$mw3_marks"
  tr -d '\r' < "$mw3_dir/players2/config.cfg" | grep -Fxq 'seta r_preloadShaders "1"'
  tr -d '\r' < "$mw3_dir/players2/config.cfg" | grep -Fxq 'seta r_vsync "0"'
  tr -d '\r' < "$mw3_dir/players2/config.cfg" | grep -Fxq 'seta r_aspectRatio "auto"'
  tr -d '\r' < "$mw3_dir/players2/config.cfg" | grep -Fxq 'seta r_aaSamples "2"'
  tr -d '\r' < "$mw3_dir/players2/config.cfg" | grep -Fxq 'seta r_picmip_manual "0"'
  tr -d '\r' < "$mw3_dir/players2/config.cfg" | grep -Fxq 'seta r_texFilterAnisoMax "16"'
  printf 'seta r_aaSamples "4"\r\nseta r_vsync "1"\r\n' > "$mw3_dir/players2/config.cfg"
  IW_PRELOAD=0 IW5_VSYNC=1 steam_config "$mw3_dir" 2560 1440 160 "$mw3_marks"
  tr -d '\r' < "$mw3_dir/players2/config.cfg" | grep -Fxq 'seta r_aaSamples "4"'
  tr -d '\r' < "$mw3_dir/players2/config.cfg" | grep -Fxq 'seta r_preloadShaders "0"'
  tr -d '\r' < "$mw3_dir/players2/config.cfg" | grep -Fxq 'seta r_vsync "1"'
  printf 'seta r_aaSamples "8"\r\n' > "$mw3_dir/players2/config.cfg"
  steam_config "$mw3_dir" 2560 1440 160 "$mw3_marks"
  tr -d '\r' < "$mw3_dir/players2/config.cfg" | grep -Fxq 'seta r_aaSamples "4"'

  # 5E. iw3spmod: case-insensitive Players/, DXVK com_maxfps=0, IW_PRELOAD=0, SKIP_INTRO=0, MSAA_FIX, borderless (0,0)
  iw3_dir="$tmp/cod4"
  mkdir -p "$iw3_dir/Players/profiles/P1" "$tmp/iw3-home/cache/steam-cod4"
  printf 'P1' > "$iw3_dir/Players/profiles/active.txt"
  printf 'seta r_fullscreen "2"\r\nseta vid_xpos "11"\r\nseta vid_ypos "9"\r\nseta r_aaSamples "8"\r\nseta r_preloadShaders "1"\r\nseta gpad_buttonConfig "buttons_default"\r\n' > "$iw3_dir/Players/profiles/P1/iw3sp_mod_config.cfg"
  home="$tmp/iw3-home" m_store="$tmp/iw3-home/mods" m_record="$tmp/iw3-rec"
  s_id=cod4 s_part=sp s_api=d3d9 s_exe=iw3sp_mod.exe m_mod=iw3spmod s_argv=()
  reg() { :; }
  dw=2560 dh=1440 hz=160 maxfps=160 mtld3d_active=0 SKIP_INTRO=0 STEAM_SCREEN=0 steam_mod_args "$iw3_dir"
  tr -d '\r' < "$iw3_dir/Players/profiles/P1/iw3sp_mod_config.cfg" | grep -Fxq 'seta com_maxfps "0"'
  tr -d '\r' < "$iw3_dir/Players/profiles/P1/iw3sp_mod_config.cfg" | grep -Fxq 'seta com_introPlayed "0"'
  tr -d '\r' < "$iw3_dir/Players/profiles/P1/iw3sp_mod_config.cfg" | grep -Fxq 'seta vid_xpos "0"'
  tr -d '\r' < "$iw3_dir/Players/profiles/P1/iw3sp_mod_config.cfg" | grep -Fxq 'seta vid_ypos "0"'
  tr -d '\r' < "$iw3_dir/Players/profiles/P1/iw3sp_mod_config.cfg" | grep -Fxq 'seta r_aaSamples "4"'
  mtld3d_active=1 IW_PRELOAD=0 steam_mod_args "$iw3_dir"
  tr -d '\r' < "$iw3_dir/Players/profiles/P1/iw3sp_mod_config.cfg" | grep -Fxq 'seta r_preloadShaders "0"'
)
echo "Part 5 (MW2 r_gpuSync=off, CoD2 borderless, WaW DXVK warm, BO1 VSync/MSAA, iw3spmod) passed"

# --- Part 6: AW & WWII STEAM_SCREEN=0 / WW2_SCREEN=0 + TESTING.md:108 com_maxfps guard ---
(
  . "$kit/tools/steam-games.sh"
  ww2_dir="$tmp/wwii"
  mkdir -p "$ww2_dir/players2"
  printf 'seta r_mode "1600x900"\nseta r_refreshRate "60.00 Hz"\nseta r_fullscreen "0"\n' > "$ww2_dir/players2/user_config_mp.cfg"
  s_id=wwii s_kind=s2 s_part=mp s_exe=s2_mp64_ship.exe
  unset MAXFPS maxfps
  WW2_SCREEN=0 steam_args 2560 1440 160 0
  [[ " ${s_argv[*]:-} " != *"r_mode"* ]]
  WW2_SCREEN=0 steam_config "$ww2_dir" 2560 1440 160 "$tmp/wwii-marks"
  grep -Fxq 'seta r_mode "1600x900"' "$ww2_dir/players2/user_config_mp.cfg"
  grep -Fxq 'seta r_refreshRate "60.00 Hz"' "$ww2_dir/players2/user_config_mp.cfg"
  grep -Fxq 'seta r_fullscreen "0"' "$ww2_dir/players2/user_config_mp.cfg"
  # TESTING.md:108 guard: WWII MP still sets com_maxfps to display Hz when MAXFPS unset
  grep -Fxq 'seta com_maxfps "160"' "$ww2_dir/players2/user_config_mp.cfg"

  aw_dir="$tmp/aw"
  mkdir -p "$aw_dir/players2"
  printf 'seta r_mode "1600x900"\r\nseta r_refreshRate "60.00 Hz"\r\nseta r_fullscreen "0"\r\n' > "$aw_dir/players2/config.cfg"
  s_id=aw s_kind=s1 s_part=sp s_exe=s1_sp64_ship.exe
  STEAM_SCREEN=0 steam_config "$aw_dir" 2560 1440 160 "$tmp/aw-marks"
  tr -d '\r' < "$aw_dir/players2/config.cfg" | grep -Fxq 'seta r_mode "1600x900"'
  tr -d '\r' < "$aw_dir/players2/config.cfg" | grep -Fxq 'seta r_fullscreen "0"'
)
echo "Part 6 (AW & WWII screen opt-out + TESTING.md:108 guard) passed"

# --- Part 7: CoD1 MP & United Offensive MP SIL_COD1_MP_STICK + Horizon MW launcher cursor_fix ---
(
  . "$kit/tools/steam-games.sh"
  uo_dir="$tmp/uo"
  mkdir -p "$uo_dir/uo"
  printf 'seta gpad_deadzone "0.1"\r\nseta gpad_sensitivity "2"\r\nseta aim_turnrate_yaw "300"\r\n' > "$uo_dir/uo/uoconfig.cfg"
  printf 'seta sensitivity "10"\r\nseta m_yaw "0.02"\r\nseta m_pitch "0.025"\r\n' > "$uo_dir/uo/uoconfig_mp.cfg"
  s_id=uo s_part=sp
  [ "$(steam_cod1_mapper_layout "$uo_dir" "$uo_dir")" = 'keys q3' ]
  s_part=mp
  [ "$(steam_cod1_mapper_layout "$uo_dir" "$uo_dir")" = 'keys q3 cod1-mp 0.1 3000 720 900 440' ]
)
grep -Fq 'United Offensive Multiplayer controller mapper' "$kit/launch.sh"
! grep -Fq 'm_mod:-none}:$wmgl_active" = cod1plus:1' "$kit/launch.sh"
grep -Fq '[ "${hmw_open_launcher:-0}" = 1 ] && cursor_fix=0' "$kit/launch.sh"
grep -Fq 'bo3_shared_metal "$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)dxmt"' "$kit/launch.sh"
grep -Fq 'ensure_winegstreamer' "$kit/launch.sh"

# Swift UI parity assertions
grep -Fq 'SteamTitlePatch(key: "IW7_ASYNC", fallbackKey: "BO2_ASYNC"' "$root/app/Sources/Siliconium/GameCatalog.swift"
grep -Fq 'SteamTitlePatch(key: "IW7_FRAME_PACING", fallbackKey: "BO2_FRAME_PACING"' "$root/app/Sources/Siliconium/GameCatalog.swift"
grep -Fq 'SteamTitlePatch(key: "MW2R_PRELOAD"' "$root/app/Sources/Siliconium/GameCatalog.swift"
grep -Fq 'Patch(key: "MWR_PRELOAD", offValue: "0", onValue: "1", defaultOn: false,' "$root/app/Sources/Siliconium/GameCatalog.swift"
grep -Fq 'if p.key == "MWR_PRELOAD" || p.key == "MW2R_PRELOAD"' "$root/app/Sources/Siliconium/SettingsViews.swift"
grep -Fq 'Patch(key: "IW6X_HWBP64"' "$root/app/Sources/Siliconium/GameCatalog.swift"
grep -Fq 'Patch(key: "IW6X_TUNE"' "$root/app/Sources/Siliconium/GameCatalog.swift"
grep -Fq 'Patch(key: "IW6X_GPU_ID"' "$root/app/Sources/Siliconium/GameCatalog.swift"
grep -Fq 'Patch(key: "S1X_HWBP64"' "$root/app/Sources/Siliconium/GameCatalog.swift"
grep -Fq 'Patch(key: "S1X_DXMT_FIX"' "$root/app/Sources/Siliconium/GameCatalog.swift"
grep -Fq 'Patch(key: "S1X_NETSTATE"' "$root/app/Sources/Siliconium/GameCatalog.swift"
! grep -Fq 'Sign in to CB Launcher for friends, invites, and game downloads.' "$root/app/Sources/Siliconium/Views.swift"
grep -Fq '} else if game.usesCBLauncher {' "$root/app/Sources/Siliconium/SettingsViews.swift"
grep -Fq 'case .iw6x: .init(executable: "iw6x.exe", acceptsFullscreenWindows: true)' "$root/app/Sources/Siliconium/GameWindowWatcher.swift"
grep -Fq 'case .s1x: .init(executable: "s1x.exe", acceptsFullscreenWindows: true)' "$root/app/Sources/Siliconium/GameWindowWatcher.swift"
grep -Fq 'IW6X cannot use a Steam Library folder' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'S1X Client cannot use a Steam Library folder' "$root/app/Sources/Siliconium/Model.swift"
! grep -Fq 'WaW (Steam)' "$root/app/Sources/Siliconium/GameWindowWatcher.swift"
echo "Part 7 (CoD1/UO stick, Horizon MW launcher cursor_fix=0, BO3 shared helpers, Swift UI parity) passed"
echo "All multi-variant parity tests passed"
