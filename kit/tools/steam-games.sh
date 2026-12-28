# Siliconium: the games of the Steam Library section, sourced by launch.sh.
# They run from Steam's own (original) files in Steam's prefix (prefix-steam);
# Steam starts them and checks their licenses. Siliconium's work is in the
# engine and the environment Steam passes on: DXVK / DXMT, the x87
# accelerator, the 1x display mode at the display's refresh rate, shader
# caches, controllers.
#
# steam_title <id> <part> sets:
#   s_exe   the game's executable          s_app   its Steam app
#   s_api   gl | d3d9 | d3d9x64 | d3d11 | d3d11x64
#   s_own   1: Steam starts it (-applaunch); 0: the executable is started,
#           with Steam's app ID in the environment. A game Steam starts
#           opens behind the other apps (Windows' foreground rule: Steam is
#           not the foreground app), so on a captured display the player
#           saw only black (MW2 Multiplayer): 0 wherever the game allows it.
#   s_kind  q3 (CoD, CoD 2) | iw (CoD 4 … MW3, BO1) | t6 | iw6 (Ghosts) | s1 (AW) | t7 (BO3)
#           | iw7 (Infinite Warfare) | s2 (WWII)
#   s_name  the title shown in errors
steam_title() {
  # s_async: DXVK_ASYNC. 2 compiles every new pipeline in the background, even
  # for a render target bound for the first time this frame (as for IW4X):
  # no hitch when a new effect or area appears, it shows a frame later.
  # Black Ops keeps 1 (with 2 new materials drew black until compiled, T5).
  # The 64-bit DXVK (MW2, MW3) knows 1 and 2 (patches/dxvk-x64-async2.patch);
  # MW3 keeps 1: with 2 its world was not drawn and the HUD text smeared
  # across the screen (Steam, 2026-11-19), as Plutonium's MW3 drew HUD
  # numbers twice.
  # s_pad: map (no controller support on PC: kit/tools/pad-mapper.c plays the
  # controller as keyboard and mouse) | native (the game's own, as Plutonium
  # turns on for World at War and Black Ops: never both, or input doubles)
  s_own=1 s_kind=iw s_async=2 s_pad=map
  case "$1:$2" in
    cod1:sp)  s_exe=CoDSP.exe         s_app=2620   s_api=gl       s_own=0 s_kind=q3 s_name="Call of Duty" ;;
    cod1:mp)  s_exe=CoDMP.exe         s_app=2620   s_api=gl       s_own=0 s_kind=q3 s_name="Call of Duty Multiplayer" ;;
    # United Offensive (the expansion: its own Steam app, installed into Call of
    # Duty's folder, its files in uo/): the same engine, setup as Call of Duty
    uo:sp)    s_exe=CoDUOSP.exe       s_app=2640   s_api=gl       s_own=0 s_kind=q3 s_name="United Offensive" ;;
    uo:mp)    s_exe=CoDUOMP.exe       s_app=2640   s_api=gl       s_own=0 s_kind=q3 s_name="United Offensive Multiplayer" ;;
    cod2:sp)  s_exe=CoD2SP_s.exe      s_app=2630   s_api=d3d9     s_own=0 s_kind=q3 s_name="Call of Duty 2" ;;
    cod2:mp)  s_exe=CoD2MP_s.exe      s_app=2630   s_api=d3d9     s_own=0 s_kind=q3 s_name="Call of Duty 2 Multiplayer" ;;
    cod4:sp)  s_exe=iw3sp.exe         s_app=7940   s_api=d3d9     s_own=0 s_name="Call of Duty 4" ;;
    cod4:mp)  s_exe=iw3mp.exe         s_app=7940   s_api=d3d9     s_own=0 s_name="Call of Duty 4 Multiplayer" ;;
    # World at War: with 2 its weapon and some surfaces drew half invisible
    # until their pipelines were compiled (a cold Steam copy has no cache)
    waw:sp)   s_exe=CoDWaW.exe        s_app=10090  s_api=d3d9     s_own=0 s_async=1 s_pad=native s_name="World at War" ;;
    waw:mp)   s_exe=CoDWaWmp.exe      s_app=10090  s_api=d3d9     s_own=0 s_async=1 s_pad=native s_name="World at War Multiplayer" ;;
    mw2:sp)   s_exe=iw4sp.exe         s_app=10180  s_api=d3d9x64  s_own=0 s_async=2 s_name="Modern Warfare 2" ;;
    mw2:mp)   s_exe=iw4mp.exe         s_app=10190  s_api=d3d9x64  s_own=0 s_async=2 s_name="Modern Warfare 2 Multiplayer" ;;
    mw3:sp)   s_exe=iw5sp.exe         s_app=42680  s_api=d3d9x64  s_own=0 s_async=1 s_name="Modern Warfare 3" ;;
    mw3:mp)   s_exe=iw5mp.exe         s_app=42690  s_api=d3d9x64  s_own=0 s_async=1 s_name="Modern Warfare 3 Multiplayer" ;;
    # Black Ops: 2 as Plutonium's (launch.sh, BO1_ASYNC_LEVEL; 2026-11-23: new
    # maps loaded 3x faster without the 0.4-1 s render-thread compiles)
    bo1:sp)   s_exe=BlackOps.exe      s_app=42700  s_api=d3d9     s_own=0 s_async=2 s_pad=native s_name="Black Ops" ;;
    bo1:mp)   s_exe=BlackOpsMP.exe    s_app=42710  s_api=d3d9     s_own=0 s_async=2 s_pad=native s_name="Black Ops Multiplayer" ;;
    bo2:sp)   s_exe=t6sp.exe          s_app=202970 s_api=d3d11    s_own=0 s_kind=t6 s_pad=native s_name="Black Ops II" ;;
    bo2:mp)   s_exe=t6mp.exe          s_app=202990 s_api=d3d11    s_own=0 s_kind=t6 s_pad=native s_name="Black Ops II Multiplayer" ;;
    bo2:zm)   s_exe=t6zm.exe          s_app=212910 s_api=d3d11    s_own=0 s_kind=t6 s_pad=native s_name="Black Ops II Zombies" ;;
    ghosts:sp) s_exe=iw6sp64_ship.exe s_app=209160 s_api=d3d11x64 s_own=0 s_kind=iw6 s_pad=native s_name="Ghosts" ;;
    ghosts:mp) s_exe=iw6mp64_ship.exe s_app=209170 s_api=d3d11x64 s_own=0 s_kind=iw6 s_pad=native s_name="Ghosts Multiplayer" ;;
    aw:sp)    s_exe=s1_sp64_ship.exe  s_app=209650 s_api=d3d11x64 s_own=0 s_kind=s1 s_pad=native s_name="Advanced Warfare" ;;
    aw:mp)    s_exe=s1_mp64_ship.exe  s_app=209660 s_api=d3d11x64 s_own=0 s_kind=s1 s_pad=native s_name="Advanced Warfare Multiplayer" ;;
    # Black Ops III: one executable for the campaign, Zombies and Multiplayer
    # (chosen in its menu); its own setup (t7: BOIII's, see steam_config)
    bo3:sp)   s_exe=BlackOps3.exe     s_app=311210 s_api=d3d11x64 s_own=0 s_kind=t7 s_pad=native s_name="Black Ops III" ;;
    # Infinite Warfare: one executable for the campaign, Multiplayer and
    # Zombies in Spaceland (chosen in its menu); its own setup (iw7): nothing
    # is taken from Ghosts / Advanced Warfare until tested on it
    iw:sp)    s_exe=iw7_ship.exe      s_app=292730 s_api=d3d11x64 s_own=0 s_kind=iw7 s_pad=native s_name="Infinite Warfare" ;;
    # WWII: the campaign (s2_sp64_ship.exe) and the multiplayer executable
    # (s2_mp64_ship.exe, its own Steam app 476620, Nazi Zombies inside it);
    # its own setup (s2): nothing taken from Advanced Warfare until tested on it
    wwii:sp)  s_exe=s2_sp64_ship.exe  s_app=476600 s_api=d3d11x64 s_own=0 s_kind=s2 s_pad=native s_name="WWII" ;;
    wwii:mp)  s_exe=s2_mp64_ship.exe  s_app=476620 s_api=d3d11x64 s_own=0 s_kind=s2 s_pad=native s_name="WWII Multiplayer" ;;
    # Nazi Zombies: the multiplayer executable with +zombiesMode 1 (as Steam's
    # own Zombies launch option and the campaign's Nazi Zombies button ask)
    wwii:zm)  s_exe=s2_mp64_ship.exe  s_app=476620 s_api=d3d11x64 s_own=0 s_kind=s2 s_pad=native s_name="WWII Nazi Zombies" ;;
    # Call of Duty: Modern Warfare (2019) (IW8, Direct3D 12 via Apple GPTK 4;
    # launched via kit/mw19.sh launch --steam with Ricochet driver hosting)
    mw19:play) s_exe=ModernWarfare.exe s_app=2000950 s_api=d3d12 s_own=0 s_kind=iw8 s_pad=native s_name="Modern Warfare" ;;
    # Call of Duty: Black Ops Cold War (T9, Direct3D 12 via Wine 12 ARM64 CrossArch +
    # Apple GPTK 4; launched via kit/coldwar.sh --steam with Own Files Cold War patches)
    coldwar:play) s_exe=BlackOpsColdWar.exe s_app=1985810 s_api=d3d12 s_own=0 s_kind=t9 s_pad=native s_name="Black Ops: Cold War" ;;
    # Call of Duty 4: Modern Warfare Remastered (Raven/Sledgehammer h1 engine):
    # Campaign (h1_sp64_ship.exe) and Multiplayer / Horizon MW (h1_mp64_ship.exe / hmw-mod.exe)
    mwr:sp)   s_exe=h1_sp64_ship.exe  s_app=393080 s_api=d3d11x64 s_own=0 s_kind=h1 s_pad=native s_name="Modern Warfare Remastered" ;;
    mwr:mp)   s_exe=h1_mp64_ship.exe  s_app=393100 s_api=d3d11x64 s_own=0 s_kind=h1 s_pad=native s_name="Modern Warfare Remastered Multiplayer" ;;
    # Modern Warfare 2 Campaign Remastered (Beenox/Raven h2 engine, launched
    # offline via h2-mod.exe -singleplayer)
    mw2r:sp)  s_exe=MW2CR.exe         s_app=0      s_api=d3d11x64 s_own=0 s_kind=h2 s_pad=native s_name="Modern Warfare 2 Remastered" ;;
    *) return 1 ;;
  esac
}

# Call of Duty and United Offensive (OpenGL) draw through WineMetalGL 4.6.0
# (direct OpenGL -> Metal with GPU VBOs, GPU gamma LUT, and 16:9 cinematic fix,
# macOS 15+) by default; COD1_WINEMETALGL / UO_WINEMETALGL=0 falls back to
# GLDirect 5 (-> mtld3d / DXVK), and COD1_GLDIRECT / UO_GLDIRECT=0 falls back
# to Apple's OpenGL.
steam_winemetalgl() {
  [ "${macos_major:-15}" -ge 15 ] 2>/dev/null || return 1
  case "${s_id:-}" in
    cod1) [ "${COD1_WINEMETALGL:-1}" = 1 ] ;;
    uo)   [ "${UO_WINEMETALGL:-1}" = 1 ] ;;
    *)    return 1 ;;
  esac
}
steam_gldirect() {
  case "${s_id:-}" in
    cod1) [ "${COD1_GLDIRECT:-1}" = 1 ] ;;
    uo)   [ "${UO_GLDIRECT:-1}" = 1 ] ;;
    *)    return 1 ;;
  esac
}

# Every 32-bit executable of the section: x87 maths goes to the accelerator
steam_x87_programs=CoDSP.exe:CoDMP.exe:CoDUOSP.exe:CoDUOMP.exe:CoD2SP_s.exe:CoD2MP_s.exe:iw3sp.exe:iw3mp.exe:cod4x18_dedrun.exe:CoDWaW.exe:CoDWaWmp.exe:BlackOps.exe:BlackOpsMP.exe:t6mp.exe:t6zm.exe

# Modern Warfare 2 and 3 on Steam are 64-bit Direct3D 9 games. The engine's
# DXVK is 32-bit, and Wine's own Direct3D 9 (OpenGL) is slow. Our 64-bit
# d3d9.dll (payload/dxvk64): Gcenx's DXVK-macOS 1.10.3-async with the D3D9
# part of patches/dxvk-d3d9.patch (patches/dxvk-d3d9-x64.patch): geometry
# shaders and cull distance optional (Metal has neither: stock DXVK fails to
# create its device, "DirectX encountered an unrecoverable error") and the
# depth-compare samplers on their own bindings. Native in Steam's prefix for
# those two games only (launch.sh); the game folders are not touched.
steam_dxvk64() {   # <prefix> <kit>
  local sys32="$1/drive_c/windows/system32" dll="$2/payload/dxvk64/d3d9.dll"
  [ -f "$dll" ] || return 1
  cmp -s "$dll" "$sys32/d3d9.dll" || cp "$dll" "$sys32/d3d9.dll"
}

# Standalone packs can hold a library per mode. Never replace the active
# library when switching back from SP unless it still matches the SP copy.
steam_bo2_library() {   # <game directory> <sp|mp|zm>
  local dir=$1 part=$2 active sp_src zmp_src source tmp
  active="$dir/steam_api.dll"
  if [ ! -e "$active" ] && [ ! -L "$active" ]; then
    tmp=$(find "$dir" -maxdepth 1 -iname 'steam_api.dll' -print -quit 2>/dev/null || true)
    [ -n "$tmp" ] && active=$tmp
  fi
  [ ! -L "$active" ] || return 0
  sp_src="$dir/steam_api.dll_sp"
  if [ ! -e "$sp_src" ]; then
    tmp=$(find "$dir" -maxdepth 1 -type f -iname 'steam_api.dll_sp' -print -quit 2>/dev/null || true)
    [ -n "$tmp" ] && sp_src=$tmp
  fi
  zmp_src="$dir/steam_api.dll_zmp"
  if [ ! -e "$zmp_src" ]; then
    tmp=$(find "$dir" -maxdepth 1 -type f -iname 'steam_api.dll_zmp' -print -quit 2>/dev/null || true)
    [ -n "$tmp" ] && zmp_src=$tmp
  fi
  case "$part" in
    sp) source=$sp_src ;;
    mp|zm) source=$zmp_src; [ -f "$sp_src" ] && cmp -s "$sp_src" "$active" || return 0 ;;
    *) return 0 ;;
  esac
  [ -s "$source" ] && [ ! -L "$source" ] && ! cmp -s "$source" "$active" || return 0
  if [ -f "$active" ] && ! cmp -s "$active" "$zmp_src" && ! cmp -s "$active" "$sp_src"; then
    # Preserve the original on initial setup. Respect a later custom DLL.
    [ ! -e "$active.sil-orig" ] && [ ! -L "$active.sil-orig" ] && cp -p "$active" "$active.sil-orig" || return 0
  fi
  tmp=$(mktemp "$active.XXXXXX" 2>/dev/null) || return 0
  if cp -p "$source" "$tmp" && mv -f "$tmp" "$active"; then
    printf 'Siliconium: selected the BO2 %s library.\n' "$part" >> "${log:-/dev/null}"
  else
    rm -f "$tmp"
  fi
}

# Probe in the selected engine, with the same prefix as the game. Use
# command-line settings on the first start, even without a profile yet.
steam_miles_audio() {   # <Wine invocation...>
  case "$s_id" in cod1|uo) ;; *) return 0 ;; esac
  [ "${MILES_AUDIO_FALLBACK:-1}" != 0 ] || return 0
  [[ "${s_argv[*]:-}" != *[sS]_[kK][hH][zZ]* ]] || return 0
  if [ "$s_id" = uo ]; then miles_cfg="$(steam_subdir "$dir" uo)/uoconfig"
  else miles_cfg="$(steam_subdir "$dir" Main)/config"; fi
  [ "$s_part" = mp ] && miles_cfg="${miles_cfg}_mp"
  miles_cfg="$miles_cfg.cfg"
  miles_prior=$(/usr/bin/python3 -I "$kit/tools/miles-audio.py" probe "$miles_cfg" \
    "$@" "$kit/payload/steam/miles-waveout.exe" 2>> "$log") || miles_prior=
  if [ -n "$miles_prior" ]; then
    printf '%s\n' 'Siliconium: Miles 44.1 kHz failed, using 22.05 kHz for this launch.' >> "$log"
    s_argv+=(+set s_khz 22)
  fi
}

steam_waw_profile() {
  local wp p wc=config.cfg
  [ "$s_part" = mp ] && wc=config_mp.cfg
  for wp in "$WINEPREFIX"/drive_c/users/*/AppData/Local/Activision/CoDWaW/players/profiles; do
    [ -f "$wp/active.txt" ] || continue
    p=$(tr -d '\r\n' < "$wp/active.txt")
    case "$p" in ''|.|..|*/*) continue ;; esac
    printf '%s\n' "$wp/$p/$wc"
    break
  done
}

steam_waw_mapper_layout() {
  if LC_ALL=C grep -Eiq '^bind[[:space:]]+KP_INS[[:space:]]+"\+speed_throw"' "$(steam_waw_profile)" 2>/dev/null; then
    printf 'keys'
  fi
}

# The command line (array s_argv): fullscreen at the display's size and
# refresh rate, no intro movies, and never the "Set Optimal Settings?" /
# safe-mode questions (com_recommendedSet 1: the detection already ran).
steam_args() {   # <width> <height> <hz> <first run: 1|0>
  local w=$1 h=$2 hz=$3 first=$4
  s_argv=()
  case "$s_kind" in
    q3)
      if [ "${STEAM_SCREEN:-1}" != 0 ]; then
        s_argv+=(+set r_fullscreen 1)
        if [ "$s_api" = gl ]; then
          case "${Q3_RES:-}" in
            custom)
              # Player manages r_mode / r_customwidth / r_customheight in config or console.
              ;;
            [0-9]*x[0-9]*)
              local cw=${Q3_RES%x*} ch=${Q3_RES#*x}
              s_argv+=(+set r_mode -1 +set r_customwidth "$cw" +set r_customheight "$ch")
              ;;
            *)
              [ -n "$w" ] && [ -n "$h" ] && s_argv+=(+set r_mode -1 +set r_customwidth "$w" +set r_customheight "$h")
              ;;
          esac
        else
          [ -n "$w" ] && [ -n "$h" ] && s_argv+=(+set r_mode "${w}x$h")
        fi
      elif [ "$s_api" = gl ]; then
        case "${Q3_RES:-}" in
          [0-9]*x[0-9]*)
            local cw=${Q3_RES%x*} ch=${Q3_RES#*x}
            s_argv+=(+set r_mode -1 +set r_customwidth "$cw" +set r_customheight "$ch")
            ;;
        esac
      fi
      # Call of Duty 2 (Direct3D 9) and Call of Duty / UO (GLDirect 5 -> D3D9):
      # under mtld3d, let present.maxFps pace at sub-ms precision instead of the
      # Q3/IW2 integer-ms com_maxfps quantisation (holds 160.0 FPS 1% low flat).
      if [ "$s_api" = d3d9 ]; then
        if [ -n "$hz" ]; then
          if [ "${maxfps:-0}" != 0 ] || [ "${MAXFPS:-}" = 0 ]; then
            s_argv+=(+set r_displayRefresh "$hz Hz" +set com_maxfps 0)
          else
            s_argv+=(+set r_displayRefresh "$hz Hz" +set com_maxfps "$hz")
          fi
        fi
        s_argv+=(+set r_swapInterval 0)
        if [ "${SKIP_INTRO:-1}" != 0 ]; then s_argv+=(+set com_introPlayed 1); else s_argv+=(+set com_introPlayed 0); fi
        [ "$first" = 1 ] && s_argv+=(+set r_aaSamples 4 +set r_textureMode trilinear)
      else
        # Call of Duty / United Offensive: com_recommendedSet 1 stops the game's
        # configure.csv / configure_mp.csv hardware auto-detect (which sees
        # sys_vidMB 128 under GLDirect) from downgrading textures to picmip 1 /
        # bilinear on first start.
        s_argv+=(+set com_recommendedSet 1)
        if [ "${SKIP_INTRO:-1}" != 0 ]; then s_argv+=(+set com_introPlayed 1); else s_argv+=(+set com_introPlayed 0); fi
        if [ -n "$hz" ]; then
          if [ "${m_mod:-none}" = cod1plus ]; then
            # COD1Plus runs its own locked QPC frame limiter reading com_maxfps
            # and competitive 1.6X/PB rulesets require 43..250 (never 0).
            # If the player explicitly chose "No cap" (MAXFPS=0), raise to 250.
            local c1p_cap=${maxfps:-$hz}
            if [ "${MAXFPS:-}" = 0 ]; then c1p_cap=250
            elif [ "${c1p_cap:-0}" -le 0 ] 2>/dev/null; then c1p_cap=$hz; fi
            [ "${c1p_cap:-125}" -lt 43 ] 2>/dev/null && c1p_cap=125
            [ "${c1p_cap:-125}" -gt 250 ] 2>/dev/null && c1p_cap=250
            s_argv+=(+set r_displayRefresh "$hz" +set com_maxfps "$c1p_cap")
          elif [ "${MAXFPS:-}" = 0 ]; then
            s_argv+=(+set r_displayRefresh "$hz" +set com_maxfps 0)
          elif { [ "${wmgl_active:-0}" = 1 ] || [ "${mtld3d_active:-0}" = 1 ]; } && [ "${maxfps:-0}" != 0 ]; then
            s_argv+=(+set r_displayRefresh "$hz" +set com_maxfps 0)
          else
            s_argv+=(+set r_displayRefresh "$hz" +set com_maxfps "${maxfps:-$hz}")
          fi
        fi
        s_argv+=(+set r_swapInterval 0)
        if [ "$first" = 1 ]; then
          s_argv+=(+set com_hunkmegs 256 +set r_picmip 0 +set r_picmip2 0 +set r_texturebits 32 +set r_texturemode GL_LINEAR_MIPMAP_LINEAR +set r_ext_texture_filter_anisotropic 1 +set r_lodbias 0)
          [ "${wmgl_active:-0}" = 1 ] && s_argv+=(+set r_vbo_interleave 1 +set r_vbo_stream_draw 1 +set r_vbo_smc_static_draw 1 +set cod1x_static_flatlight 0)
        fi
      fi ;;
    iw)
      s_argv+=(+set com_recommendedSet 1)
      [ "${STEAM_SCREEN:-1}" != 0 ] && s_argv+=(+set r_fullscreen 1)
      if [ "$s_id" = bo1 ]; then
        if [ "${BO1_SKIP_INTRO:-0}" = 1 ]; then s_argv+=(+set com_introPlayed 1 +set com_startupIntroPlayed 1)
        else s_argv+=(+set com_introPlayed 0 +set com_startupIntroPlayed 0); fi
      elif [ "${SKIP_INTRO:-1}" != 0 ]; then
        s_argv+=(+set com_introPlayed 1 +set com_startupIntroPlayed 1)
      else
        s_argv+=(+set com_introPlayed 0 +set com_startupIntroPlayed 0)
      fi
      [ "${STEAM_SCREEN:-1}" != 0 ] && [ -n "$w" ] && [ -n "$h" ] && s_argv+=(+set r_mode "${w}x$h")
      # the frame-rate cap at the refresh rate (under mtld3d or DXVK D3D9, let
      # present.maxFps / d3d9.maxFrameRate pace at sub-ms precision instead of
      # fighting the engine's integer-ms com_maxfps — matches steam_config)
      if [ -n "$hz" ]; then
        if [ "${MAXFPS:-}" = 0 ]; then
          s_argv+=(+set r_displayRefresh "$hz Hz" +set com_maxfps 0)
        elif [ "${maxfps:-0}" != 0 ] && { [ "${mtld3d_active:-0}" = 1 ] || [ "$s_api" = d3d9 ] || [ "$s_api" = d3d9x64 ]; }; then
          s_argv+=(+set r_displayRefresh "$hz Hz" +set com_maxfps 0)
        else
          s_argv+=(+set r_displayRefresh "$hz Hz" +set com_maxfps "$(steam_maxfps "${maxfps:-$hz}")")
        fi
      fi
      case "$s_exe" in iw4sp.exe|iw4mp.exe|iw5sp.exe|iw5mp.exe)
        if [ "${SKIP_INTRO:-1}" != 0 ]; then s_argv+=(+set intro 0); else s_argv+=(+set intro 1); fi ;; esac
      # Modern Warfare 2 (Steam & "Your Own Game Files"): match IW4X's mtld3d
      # graphics, sync, shader preload, aspect ratio, and first-start defaults
      # on the command line too (in addition to steam_config).
      if [ "$s_id" = mw2 ]; then
        [ "${STEAM_SCREEN:-1}" != 0 ] && s_argv+=(+set r_aspectRatio auto)
        [ "${IW4_VSYNC:-0}" != 1 ] && s_argv+=(+set r_vsync 0)
        if [ "${mtld3d_active:-0}" = 1 ]; then
          s_argv+=(+set r_multiGpu 1 +set in_gpuSync 0 +set r_gpuSync off +set r_gpuSync2 0)
          if [ "${IW_PRELOAD:-1}" != 0 ]; then s_argv+=(+set r_preloadShaders 1); else s_argv+=(+set r_preloadShaders 0); fi
        fi
        if [ "$first" = 1 ]; then
          s_argv+=(+set r_aaSamples 4 +set r_picmip_manual 0 +set r_texFilterAnisoMax 16)
        fi
      fi
      # Modern Warfare 3 (Steam & "Your Own Game Files"): match Plutonium IW5's
      # mtld3d graphics, preload, VSync, aspect ratio, and first-start defaults
      # on the command line too (in addition to steam_config).
      if [ "$s_id" = mw3 ]; then
        [ "${STEAM_SCREEN:-1}" != 0 ] && s_argv+=(+set r_aspectRatio auto)
        [ "${IW5_VSYNC:-0}" != 1 ] && s_argv+=(+set r_vsync 0)
        if [ "${mtld3d_active:-0}" = 1 ]; then
          if [ "${IW_PRELOAD:-1}" != 0 ]; then s_argv+=(+set r_preloadShaders 1); else s_argv+=(+set r_preloadShaders 0); fi
        fi
        if [ "$first" = 1 ]; then
          s_argv+=(+set r_aaSamples 2 +set r_picmip_manual 0 +set r_texFilterAnisoMax 16)
        fi
      fi
      if [ "$s_id" = bo1 ]; then
        [ "${maxfps:-0}" != 0 ] && [ "${BO1_VSYNC:-0}" != 1 ] && s_argv+=(+set r_vsync 0)
      fi
      # World at War (Steam & "Your Own Game Files"): apply verified Apple
      # Silicon mtld3d/mouse/quality defaults on the command line too so even
      # the very first launch (before an AppData profile exists) gets smooth
      # frame pacing, raw-like mouse input, and crisp textures.
      if [ "$s_id" = waw ]; then
        s_argv+=(+set r_aspectRatio auto +set m_filter 0 +set cl_mouseAccel 0)
        if [ "${WAW_WARM:-1}" != 0 ]; then s_argv+=(+set r_shaderWarming 1); else s_argv+=(+set r_shaderWarming 0); fi
        if [ "${WAW_PERF_TUNE:-1}" != 0 ]; then
          s_argv+=(+set snd_losOcclusion 0)
        fi
        if [ "${mtld3d_active:-0}" = 1 ]; then
          s_argv+=(+set r_multiGpu 1)
          [ "${maxfps:-0}" != 0 ] && [ "${WAW_VSYNC:-0}" != 1 ] && s_argv+=(+set r_vsync 0)
        elif [ "${maxfps:-0}" != 0 ] && [ "${WAW_VSYNC:-0}" != 1 ]; then
          s_argv+=(+set r_vsync 0)
        fi
        if [ "$first" = 1 ]; then
          local waw_aa=4
          if [ "${SIL_RAM_GB:-16}" -le 8 ]; then waw_aa=0
          elif [ "${w:-0}" -ge 2000 ]; then waw_aa=2; fi
          s_argv+=(+set r_picmip_manual 0 +set r_texFilterAnisoMax 16 +set r_aaSamples "$waw_aa")
          if [ "${WAW_PERF_TUNE:-1}" != 0 ]; then
            s_argv+=(+set sm_maxLights 1 +set r_blur_allowed 0 +set r_distortion 0 +set r_motionblur_enable 0
                     +set r_zFeather 0 +set r_gfxopt_water_simulation 0 +set r_gfxopt_dynamic_foliage 0)
          fi
        fi
      fi ;;
    t6)
      s_argv+=(+set com_recommendedSet 1)
      if [ "${SKIP_INTRO:-1}" != 0 ]; then s_argv+=(+set com_introPlayed 1); else s_argv+=(+set com_introPlayed 0); fi
      if [ "${maxfps:-0}" != 0 ]; then
        [ "${BO2_FRAME_PACING:-1}" != 0 ] && s_argv+=(+set com_maxfps 0)
        [ "${BO2_VSYNC:-0}" != 1 ] && s_argv+=(+set r_vsync 0)
      fi ;;
    iw6)
      # As for Ghosts' campaign (launch.sh, IW6_TUNE): borderless at the
      # display's size (unless STEAM_SCREEN=0 or the player chose a framed
      # window), no NVIDIA-only libraries, no subdivision or SSAO (they
      # faulted the GPU under DXMT); tessellation, motion blur and automatic
      # texture sizing off the first time only.
      local iw6_sub iw6_cfg iw6_windowed=0
      if [ -n "${dir:-}" ]; then
        iw6_sub=$(steam_subdir "$dir" players2)
        case "$s_part" in mp) iw6_cfg="$iw6_sub/config_mp.cfg" ;; *) iw6_cfg="$iw6_sub/config.cfg" ;; esac
        if [ -f "$iw6_cfg" ] && grep -Eiq '^[[:space:]]*seta[[:space:]]+r_displayMode[[:space:]]+"windowed"' "$iw6_cfg" 2>/dev/null; then
          iw6_windowed=1
        fi
      fi
      s_argv+=(+set com_recommendedSet 1)
      if [ "${STEAM_SCREEN:-1}" != 0 ] && [ "$iw6_windowed" = 0 ]; then
        s_argv+=(+set r_displayMode "windowed (no border)" +set r_monitor 0 +set vid_xpos 0 +set vid_ypos 0)
        [ -n "$w" ] && [ -n "$h" ] && s_argv+=(+set r_mode "${w}x$h")
        [ -n "$hz" ] && s_argv+=(+set r_displayRefresh "$hz Hz")
      fi
      # Ghosts' enum values as its own path writes them ("0_Off"); Advanced
      # Warfare keeps 0 until it is tested
      if on IW6_TUNE; then
        local off=0 g_picmip=0
        [ "$s_id" = ghosts ] && off=0_Off
        [ "${SIL_RAM_GB:-16}" -le 8 ] && g_picmip=1
        s_argv+=(+set cl_loadHBAODLL 0 +set cl_loadTXAADLL 0 +set r_apex_turbulence 0 +set r_ssao "$off"
                 +set r_subdiv 0 +set r_adaptiveSubdiv 0 +set r_subdivLimit 0)
        [ "$first" = 1 ] && s_argv+=(+set r_tessellation "$off" +set r_mbEnable 0 +set r_picmip_manual 1
                                     +set r_picmip "$g_picmip" +set r_picmip_bump "$g_picmip" +set r_picmip_spec "$g_picmip")
      fi ;;
    s2)
      # WWII: its multiplayer executable took the resolution from its
      # encrypted system_config_mp.cfg, not from the profile (it went back to
      # 1280x720, 2026-11-22); on the command line it holds. Every start: the
      # desktop's size unless WW2_SCREEN/STEAM_SCREEN=0. (Its frame-rate cap
      # is not taken from the command line: steam_config writes it into the profile)
      [ "$s_part" = zm ] && s_argv+=(+zombiesMode 1)
      [ "${WW2_SCREEN:-${STEAM_SCREEN:-1}}" != 0 ] && [ -n "$w" ] && [ -n "$h" ] && s_argv+=(+set r_mode "${w}x$h") ;;
    h1)
      # Horizon MW (hmw-mod.exe) & MWR SP (h1_sp64_ship.exe): run in Borderless
      # Fullscreen (0x72C6D8D9=1, 0x6613E175=1) so Cmd+Tab, macOS screenshots
      # and screen recording never trigger Wine's display-capture shielding
      # window. Pass r_mode only when no valid saved resolution exists yet.
      if [ "${s_client:-}" = horizonmw ]; then
        if on H1_SCREEN; then
          s_argv+=(+set 0x72C6D8D9 1 +set 0x6613E175 1)
          [ -n "${SIL_MAIN_MONITOR:-}" ] && s_argv+=(+set r_monitor "$SIL_MAIN_MONITOR")
          [ -n "$hz" ] && s_argv+=(+set 0xDB27C739 "$hz.00 Hz")
          if [ "$first" = 1 ] && [ -n "$w" ] && [ -n "$h" ]; then
            s_argv+=(+set r_mode "${w}x$h")
          fi
        fi
      elif [ "${STEAM_SCREEN:-1}" != 0 ]; then
        s_argv+=(+set 0x72C6D8D9 1 +set 0x6613E175 1)
        [ -n "${SIL_MAIN_MONITOR:-}" ] && s_argv+=(+set 0x5BFB3A52 "$SIL_MAIN_MONITOR")
        [ -n "$hz" ] && s_argv+=(+set 0xDB27C739 "$hz.00 Hz")
        if [ "$first" = 1 ] && [ -n "$w" ] && [ -n "$h" ]; then
          s_argv+=(+set 0x118929AD "${w}x$h")
        fi
      fi ;;
    h2)
      # Modern Warfare 2 Campaign Remastered (H2-Mod): Borderless Fullscreen
      # (0x72C6D8D9=1, 0x6613E175=1) keeps Cmd+Tab, screenshots and screen
      # recording working cleanly; r_mode is only passed on first launch so
      # in-game resolution changes (e.g. 2560x1440) stay saved.
      if [ "${STEAM_SCREEN:-1}" != 0 ]; then
        s_argv+=(+set 0x72C6D8D9 1 +set 0x6613E175 1)
        [ -n "${SIL_MAIN_MONITOR:-}" ] && s_argv+=(+set 0x5BFB3A52 "$SIL_MAIN_MONITOR")
        [ -n "$hz" ] && s_argv+=(+set 0xDB27C739 "$hz.00 Hz")
        if [ "$first" = 1 ] && [ -n "$w" ] && [ -n "$h" ]; then
          s_argv+=(+set r_mode "${w}x$h")
        fi
      fi
      [ "${MW2R_AUTO_UPDATE:-0}" != 1 ] && s_argv+=(+set cg_auto_update 0) ;;
  esac
  # The games' own controller support (World at War 1.2+/1.7, Black Ops): on,
  # with console aim as Siliconium sets it for Plutonium (CONSOLE_AIM=0: off).
  # When World at War runs with IW-Pad, IW-Pad manages gpad_enabled/bindings
  # itself while still reading the engine's live aim_* dvars (PC WaW defaults
  # aim_lockon_enabled to 0, so passing console aim_* keeps full lock-on active).
  case "$s_id:$s_exe" in
    waw:*|*:CoDWaW.exe|*:CoDWaWmp.exe)
      if [ "${waw_has_gpad:-1}" = 1 ] && [ "${m_mod:-none}" != iwpad ]; then
        s_argv+=(+set gpad_enabled 1 +set gpad_stick_deadzone_min "${STICK_DEADZONE:-0.08}")
      fi
      if { [ "${waw_has_gpad:-1}" = 1 ] || [ "${m_mod:-none}" = iwpad ]; } && [ "${CONSOLE_AIM:-1}" != 0 ]; then
        s_argv+=(+set aim_accel_turnrate_enabled 1 +set aim_accel_turnrate_lerp 1200 +set aim_input_graph_enabled 1
                 +set aim_input_graph_index 3 +set aim_scale_view_axis 1 +set aim_turnrate_yaw 260 +set aim_turnrate_pitch 90
                 +set aim_turnrate_yaw_ads 90 +set aim_turnrate_pitch_ads 55 +set aim_autoaim_enabled 1
                 +set aim_lockon_enabled 1 +set aim_slowdown_enabled 1)
      fi ;;
    *:BlackOps.exe|*:BlackOpsMP.exe)
      s_argv+=(+set gpad_enabled 1 +set gpad_stick_deadzone_min "${STICK_DEADZONE:-0.08}")
      if [ "${CONSOLE_AIM:-1}" != 0 ]; then
        s_argv+=(+set aim_accel_turnrate_enabled 1 +set aim_accel_turnrate_lerp 1200 +set aim_input_graph_enabled 1
                 +set aim_input_graph_index 3 +set aim_scale_view_axis 1 +set aim_turnrate_yaw 260 +set aim_turnrate_pitch 90
                 +set aim_turnrate_yaw_ads 90 +set aim_turnrate_pitch_ads 55 +set aim_autoaim_enabled 1
                 +set aim_lockon_enabled 1 +set aim_slowdown_enabled 1)
      fi ;;
  esac
  # World at War's campaign: its profile (in AppData) names the console's
  # layout "buttons_default", which the PC game does not have, so the
  # controller had no bindings at all. The first time (no button bound yet):
  # the PC game's own default layouts, as choosing them in its menu does;
  # afterwards the player's choice stays. The multiplayer (CoDWaWmp.exe) has
  # the same default and the same layouts (main/iw_00.iwd) and keeps its
  # bindings in the same profile's config_mp.cfg
  if { [ "$s_id" = waw ] || [ "$s_exe" = CoDWaW.exe ] || [ "$s_exe" = CoDWaWmp.exe ]; } &&
     [ "${waw_has_gpad:-1}" = 1 ] && [ "${m_mod:-none}" != iwpad ]; then
    local profile
    profile=$(steam_waw_profile)
    # Button and stick bindings are independent. Repair only a missing
    # group, including profiles with old IW-Pad buttons but no native axes.
    if ! LC_ALL=C grep -Eiq '^[[:space:]]*bindaxis[[:space:]]' "$profile" 2>/dev/null; then
      s_argv+=(+set gpad_sticksConfig thumbstick_default +exec thumbstick_default)
    fi
    if ! LC_ALL=C grep -Eiq '^[[:space:]]*bind[[:space:]]+"?(BUTTON_|DPAD_)' "$profile" 2>/dev/null; then
      s_argv+=(+exec buttons_default_alt)
    fi
  fi
  return 0
}

# The game's own settings file, written before every start: Steam does not
# pass Play's command line to every game (MW2 started at its 1024x768/60 Hz
# defaults). The first time: fullscreen at the display's size, no "Set
# Optimal Settings?", no intro; every time: the display's refresh rate and a
# resolution no larger than the display. What the player sets in the game
# otherwise stays. Prints nothing; the files are created when missing.
# Resolve an existing subdirectory case-insensitively (e.g. main vs Main, uo vs
# UO, players2 vs Players2) so retail/offline folders on case-sensitive volumes
# never end up with duplicate directories.
steam_subdir() {   # <parent> <preferred name>
  local parent=$1 want=$2 found
  if [ -d "$parent/$want" ]; then printf '%s' "$parent/$want"; return 0; fi
  found=$(find "$parent" -maxdepth 1 -mindepth 1 -type d -iname "$want" -print -quit 2>/dev/null || true)
  if [ -n "$found" ]; then printf '%s' "$found"; else printf '%s' "$parent/$want"; fi
}

steam_cod1_profile() {   # <game folder>
  local sub
  sub=$(steam_subdir "$1" Main)
  if [ "$s_part" = mp ]; then printf '%s/config_mp.cfg\n' "$sub"
  else printf '%s/config.cfg\n' "$sub"; fi
}

# CoD1 MP uses mouse counts, IW-Pad SP uses degrees. Read only the saved
# controller settings from Campaign and the mouse scale from the MP copy.
# Never source config files, copy bindings, or change the player's mouse.
steam_cod1_mapper_layout() {   # <original folder> <active folder>
  if [ "$s_part" != mp ]; then printf 'keys q3\n'; return; fi
  local sp mp
  if [ "${s_id:-cod1}" = uo ]; then
    sp="$(steam_subdir "$1" uo)/uoconfig.cfg"
    mp="$(steam_subdir "$2" uo)/uoconfig_mp.cfg"
  else
    sp="$(steam_subdir "$1" Main)/config.cfg"
    mp="$(steam_cod1_profile "$2")"
  fi
  [ -f "$sp" ] && [ -r "$sp" ] || sp=/dev/null
  [ -f "$mp" ] && [ -r "$mp" ] || mp=/dev/null
  LC_ALL=C awk '
    function setting(key, def, low, high) {
      return (key in values && values[key] >= low && values[key] <= high) ? values[key] : def
    }
    function scale(axis,    n) {
      n = setting(axis, .022, -1, 1)
      return (n > -.001 && n < .001) ? .022 : n
    }
    tolower($1) ~ /^seta?$/ {
      key = tolower($2)
      if (mode == "sp" && key !~ /^(gpad_(deadzone|sensitivity|invert)|aim_turnrate_(pitch|yaw)(_ads)?)$/) next
      if (mode == "mp" && key !~ /^(sensitivity|m_yaw|m_pitch)$/) next
      v = $3
      sub(/\r$/, "", v)
      if (v ~ /^"[^"]*"$/) v = substr(v, 2, length(v)-2)
      if (length(v) <= 20 && v ~ /^-?([0-9]+([.][0-9]*)?|[.][0-9]+)$/) values[key] = v + 0
    }
    END {
      factor = setting("gpad_sensitivity", 1, .1, 5) / setting("sensitivity", 5, .1, 100)
      x = factor / scale("m_yaw")
      y = factor / scale("m_pitch") * (setting("gpad_invert", 0, 0, 1) ? -1 : 1)
      printf "keys q3 cod1-mp %.9g %.9g %.9g %.9g %.9g\n", setting("gpad_deadzone", .2, 0, .9),
        x * setting("aim_turnrate_yaw", 260, 0, 1080), y * setting("aim_turnrate_pitch", 90, 0, 1080),
        x * setting("aim_turnrate_yaw_ads", 90, 0, 1080), y * setting("aim_turnrate_pitch_ads", 55, 0, 1080)
    }
  ' mode=sp "$sp" mode=mp "$mp" || printf 'keys q3 cod1-mp\n'
}

steam_config() {   # <game folder> <width> <height> <hz> <marker dir>
  local dir=$1 w=$2 h=$3 hz=$4 marks=$5 files=() f p sub
  case "$s_id" in
    cod4|waw)
      # World at War reads its profiles from AppData (Activision\CoDWaW, made
      # by its first start), not from the game's folder: writing them there
      # changed nothing and left a players folder in the game's folder. Before
      # its first start (no AppData profile yet) its command line does it all.
      if [ "$s_id" = waw ]; then
        local profile
        profile=$(steam_waw_profile)
        [ -n "$profile" ] || return 0
        files=("${profile%/*}/config.cfg" "${profile%/*}/config_mp.cfg")
      else
        # CoD4 profiles: the active one, else a "Player" profile made for it
        sub=$(steam_subdir "$dir" players)
        p=$(tr -d '\r\n' < "$sub/profiles/active.txt" 2>/dev/null)
        if [ -z "$p" ]; then p=Player; mkdir -p "$sub/profiles/$p"; printf '%s' "$p" > "$sub/profiles/active.txt"; fi
        mkdir -p "$sub/profiles/$p"
        files=("$sub/profiles/$p/config.cfg" "$sub/profiles/$p/config_mp.cfg")
      fi ;;
    mw2|bo1) sub=$(steam_subdir "$dir" players);  mkdir -p "$sub"; files=("$sub/config.cfg" "$sub/config_mp.cfg") ;;
    mw3)     sub=$(steam_subdir "$dir" players2); mkdir -p "$sub"; files=("$sub/config.cfg" "$sub/config_mp.cfg") ;;
    cod1)    files=("$(steam_cod1_profile "$dir")"); mkdir -p "$(dirname "${files[0]}")" ;;
    uo)      sub=$(steam_subdir "$dir" uo);       mkdir -p "$sub"; files=("$sub/uoconfig.cfg" "$sub/uoconfig_mp.cfg") ;;
    cod2)
      # Call of Duty 2: the active profile's files (main/players/<profile>,
      # made by the game on its first start); its settings load after the
      # command line, so without this a new profile played at 640x480/60 Hz
      sub=$(steam_subdir "$dir" main)
      sub=$(steam_subdir "$sub" players)
      p=
      [ -f "$sub/active.txt" ] && p=$(tr -d '\r\n' < "$sub/active.txt" 2>/dev/null)
      [ -n "$p" ] && [ -d "$sub/$p" ] || return 0
      files=("$sub/$p/config.cfg" "$sub/$p/config_mp.cfg")
      mkdir -p "$marks"
      for f in "${files[@]}"; do
        [ -f "$f" ] || continue
        local m="$marks/.config-cod2-$p-$(basename "$f")" cur cod2_pairs=()
        if [ ! -f "$m" ]; then
          cod2_pairs+=(r_textureMode=trilinear r_aaSamples=4 r_anisotropy=16 r_aspectRatio=auto)
          [ "${STEAM_SCREEN:-1}" != 0 ] && [ -n "$w" ] && [ -n "$h" ] && cod2_pairs+=("r_mode=${w}x$h")
          : > "$m"
        fi
        # fullscreen every start, as the other Steam games (its profile loads
        # after the command line); STEAM_SCREEN=0 keeps a window
        [ "${STEAM_SCREEN:-1}" != 0 ] && cod2_pairs+=(r_fullscreen=1)
        if [ -n "$w" ] && [ -n "$h" ]; then
          cur=$(sed -n -E 's/^seta r_mode "([0-9]+)x([0-9]+)".*/\1 \2/p' "$f" | tail -1)
          if [ "${STEAM_SCREEN:-1}" != 0 ] && [ -n "$cur" ] && [ "$cur" != "$w $h" ]; then cod2_pairs+=("r_mode=${w}x$h"); fi
        fi
        if [ -n "$hz" ]; then
          cod2_pairs+=("r_displayRefresh=$hz Hz")
          if [ "${maxfps:-0}" != 0 ] || [ "${MAXFPS:-}" = 0 ]; then
            cod2_pairs+=(com_maxfps=0)
          else
            cod2_pairs+=("com_maxfps=$hz")
          fi
        fi
        cod2_pairs+=(r_swapInterval=0 m_filter=0 cl_mouseAccel=0)
        # Straight to the menu, as with Plutonium (SKIP_INTRO): the logo and
        # intro movies (cinematic IW_logo / cod_intro) froze the game at
        # random right after the menu loaded (console.log: nextmap cinematic)
        if [ "${SKIP_INTRO:-1}" != 0 ]; then cod2_pairs+=(com_introPlayed=1); else cod2_pairs+=(com_introPlayed=0); fi
        steam_cfg_borderless_primary "$f" && cod2_pairs+=(vid_xpos=0 vid_ypos=0)
        steam_cfg_batch "$f" "${cod2_pairs[@]}"
      done
      return 0 ;;
    ghosts)
      # Ghosts: what Siliconium's own Ghosts writes (launch.sh, t=iw6) in the
      # profile it reads before opening its swap chain: borderless at the
      # desktop's size and rate unless the player chose a window, and
      # (IW6_TUNE) no NVIDIA libraries, SSAO or tessellation (both page-faulted
      # the GPU under DXMT) or subdivision every start; motion blur, fur, vsync
      # and automatic texture sizing off the first time only. The multiplayer
      # (iw6mp64_ship.exe: same renderer and setting names) keeps its own in
      # players2/config_mp.cfg (its strings: players2, config_mp.cfg). IW6X
      # plays SP and MP from the same tab via CB Launcher, so write both configs
      # and include r_subdiv / r_adaptiveSubdiv directly in config*.cfg.
      sub=$(steam_subdir "$dir" players2)
      local g_mark="" g_first=0 g_screen=1
      if [ "${s_client:-}" = iw6x ]; then
        files=("$sub/config.cfg" "$sub/config_mp.cfg")
        g_mark="$marks/.defaults-iw6x"
        [ "${IW6_SCREEN:-${STEAM_SCREEN:-1}}" != 0 ] || g_screen=0
      else
        case "$s_part" in sp) files=("$sub/config.cfg") ;; mp) files=("$sub/config_mp.cfg") ;; *) return 0 ;; esac
        g_mark="$marks/.defaults-ghosts-$s_part"
        [ "${STEAM_SCREEN:-1}" != 0 ] || g_screen=0
      fi
      mkdir -p "$sub" "$marks" || return 0
      if on IW6_TUNE && [ ! -f "$g_mark" ]; then g_first=1; fi
      for f in "${files[@]}"; do
        [ -f "$f" ] || : > "$f" || continue
        local ghosts_pairs=()
        if [ "$g_screen" = 1 ] && ! grep -Eiq '^[[:space:]]*seta[[:space:]]+r_displayMode[[:space:]]+"windowed( \(no border\))?"' "$f"; then
          ghosts_pairs+=(com_recommendedSet=1 "r_displayMode=windowed (no border)" r_monitor=0 vid_xpos=0 vid_ypos=0)
          [ -n "$w" ] && [ -n "$h" ] && ghosts_pairs+=("r_mode=${w}x$h")
          [ -n "$hz" ] && ghosts_pairs+=("r_displayRefresh=$hz Hz")
        elif steam_cfg_borderless_primary "$f"; then
          ghosts_pairs+=(vid_xpos=0 vid_ypos=0)
          [ "$g_screen" = 1 ] && [ -n "$hz" ] && ghosts_pairs+=("r_displayRefresh=$hz Hz")
        fi
        if on IW6_TUNE; then
          # SSAO and tessellation every start: both page-faulted the GPU on Steam's
          # Ghosts (2026-11-20: SSAO High after ~3.5 min, tessellation Near after
          # ~45 s; with both, Apple's shader compiler crashed), even when the
          # player turned them on in the game's options
          ghosts_pairs+=(cl_loadHBAODLL=0 cl_loadTXAADLL=0 r_apex_turbulence=0 r_ssao=0_Off r_tessellation=0_Off r_subdivLimit=0)
          [ "${s_client:-}" = iw6x ] && ghosts_pairs+=(r_subdiv=0 r_adaptiveSubdiv=0)
          if [ "$g_first" = 1 ]; then
            local g_picmip=0
            [ "${SIL_RAM_GB:-16}" -le 8 ] && g_picmip=1
            ghosts_pairs+=(r_vsync=0 r_mbEnable=0 r_mbEnableA=0 r_fur_shader=0 r_picmip_manual=1
                           "r_picmip=$g_picmip" "r_picmip_bump=$g_picmip" "r_picmip_spec=$g_picmip" r_picmip_water=0)
          fi
        fi
        [ "${#ghosts_pairs[@]}" -gt 0 ] && steam_cfg_batch "$f" "${ghosts_pairs[@]}"
      done
      [ "$g_first" = 1 ] && : > "$g_mark"
      return 0 ;;
    aw)
      # Advanced Warfare (Sledgehammer s1 engine): left alone it chose exclusive
      # fullscreen at 3840x2160/60 Hz over the held 1x mode. Every start: the
      # desktop's size and held rate; once: fullscreen, 16x anisotropy, VSync off,
      # Apple-tuned AO/SSS/motion-blur defaults (same Sledgehammer family verified
      # on WWII), and safe video-memory budget to avoid swap thrashing on 8-16 GB Macs.
      # S1X Client launches SP, MP, Zombies, and Survival from one tab via CB
      # Launcher, so write both config.cfg and config_mp.cfg.
      sub=$(steam_subdir "$dir" players2)
      local aw_mark="" aw_first=0
      if [ "${s_client:-}" = s1x ]; then
        files=("$sub/config.cfg" "$sub/config_mp.cfg")
        aw_mark="$marks/.defaults-s1x"
      else
        case "$s_part" in sp) files=("$sub/config.cfg") ;; mp) files=("$sub/config_mp.cfg") ;; *) return 0 ;; esac
        aw_mark="$marks/.defaults-aw-$s_part"
      fi
      mkdir -p "$sub" "$marks" || return 0
      [ -f "$aw_mark" ] || aw_first=1
      for f in "${files[@]}"; do
        [ -f "$f" ] || : > "$f" || continue
        local aw_pairs=() aw_is_sp=0
        if [ "${s_client:-}" = s1x ]; then
          [ "$(basename "$f")" = config.cfg ] && aw_is_sp=1
        elif [ "$s_part" = sp ]; then
          aw_is_sp=1
        fi
        if [ "${STEAM_SCREEN:-1}" != 0 ]; then   # fullscreen at desktop size every start (STEAM_SCREEN=0 preserves player's mode)
          [ -n "$w" ] && [ -n "$h" ] && aw_pairs+=("r_mode=${w}x$h")
          [ -n "$hz" ] && aw_pairs+=("r_refreshRate=$hz.00 Hz")
          aw_pairs+=(r_fullscreen=1 r_fullscreenWindow=0)
        fi
        if [ "$aw_first" = 1 ]; then
          local aw_vmem=0.85
          [ "${SIL_RAM_GB:-16}" -le 8 ] && aw_vmem=0.75
          aw_pairs+=(r_texFilterAnisoMax=16
                     r_vsync=0 r_ssaoLimit=1 r_mdaoLimit=0 r_sssLimit=0 r_mbLimit=0
                     "r_videoMemoryScale=$aw_vmem")
        fi
        # WWII's two engine fixes (Sledgehammer's next engine, s2):
        # - campaign shader preload off by default (AW_PRELOAD=1 leaves it on)
        # - multiplayer frame cap in profile (AW_MP_MAXFPS=0 leaves it alone)
        if [ "$aw_is_sp" = 1 ]; then
          if [ "${AW_PRELOAD:-0}" = 1 ]; then aw_pairs+=(r_preloadShaders=1); else aw_pairs+=(r_preloadShaders=0); fi
        elif [ "${AW_MP_MAXFPS:-1}" != 0 ] && [ -n "$hz" ]; then
          local aw_cap=$hz
          [[ ${maxfps:-} =~ ^[1-9][0-9]*$ ]] && aw_cap=$maxfps
          aw_pairs+=("com_maxfps=$aw_cap")
        fi
        [ "${#aw_pairs[@]}" -gt 0 ] && steam_cfg_batch "$f" "${aw_pairs[@]}"
      done
      [ "$aw_first" = 1 ] && : > "$aw_mark"
      return 0 ;;
    bo3)
      # Black Ops III: what Siliconium writes for BOIII (Ezz's client, launch.sh
      # t=t7) in the same settings file (BOIII uses boiii_players/config.ini,
      # Steam's game players/config.ini). Once (BOIII_GRAPHICS): its
      # auto-detect does not know Apple GPUs (half resolution, no shadows), so
      # fullscreen at the display's size and rate, full resolution and detail;
      # volumetric lighting and subsurface scattering off (the costliest passes
      # on Apple GPUs). Every start (BOIII_SCREEN): fullscreen at the display's
      # size and rate, and the frame cap at that rate (its own default is 60).
      f="$dir/players/config.ini"
      mkdir -p "$dir/players" "$marks" && { [ -f "$f" ] || : > "$f"; } || return 0
      local bo3_w="${SIL_BO3_WIN_W:-$w}" bo3_h="${SIL_BO3_WIN_H:-$h}"
      if on BOIII_GRAPHICS && [ ! -f "$marks/.defaults-bo3" ] && [ -n "$w" ] && [ -n "$h" ]; then
        local bo3_vmem=0.95 bo3_tex=0 bo3_res=100
        [ "${SIL_RAM_GB:-16}" -le 8 ] && { bo3_vmem=0.75; bo3_tex=1; }
        if [ "${w:-0}" -ge 3200 ]; then bo3_res=70
        elif [ "${w:-0}" -ge 2000 ]; then bo3_res=80
        elif [ "${SIL_GPU_CORES:-16}" -le 10 ] && [ "${w:-0}" -ge 1900 ]; then bo3_res=85
        fi
        steam_ini_batch "$f" AutoDetectHasRun=1 RestrictGraphicsOptions=0 FullScreenMode=1 "WindowSize=${bo3_w}x${bo3_h}" \
          "RefreshRate=${hz:-60}" Vsync=0 BackbufferCount=3 MaxFrameLatency=2 "VideoMemory=$bo3_vmem" \
          "ResolutionPercent=$bo3_res" MeshQuality=0 "TextureQuality=$bo3_tex" TextureFilter=2 \
          DisableDynamicLightShadows=0 DisableDynamicSunShadows=0 SpotShadowTextureSize=2048 \
          ShadowFiltering=1 VolumetricLightingEnabled=0 OITLayers=8 "SSAOTechnique=GTAO Medium Quality" \
          "AATechnique=Filmic SMAA T2x" SubsurfaceScattering=0 MotionBlur=Off
        : > "$marks/.defaults-bo3"
      fi
      if { [ "${STEAM_BO3_STEAM_SCREEN:-}" = 1 ] || { [ "${STEAM_SCREEN:-1}" != 0 ] && [ "${BOIII_SCREEN:-1}" != 0 ]; }; } && [ -n "$w" ] && [ -n "$h" ]; then
        local bo3_pairs=(FullScreenMode=1 "WindowSize=${bo3_w}x${bo3_h}" "MaxFPS=${maxfps:-${hz:-0}}")
        [ -n "$hz" ] && bo3_pairs+=("RefreshRate=$hz")
        steam_ini_batch "$f" "${bo3_pairs[@]}"
      fi
      return 0 ;;
    iw)
      # Infinite Warfare: one profile for every mode, players2/config_mp.cfg
      # (Steam Cloud's list names it too). Its settings are saved by hash, not
      # by name (`setcl <hash> "value"`), so only three values are written, each
      # verified on this Mac:
      #   1924964882  = r_monitor (macOS NSScreen.localizedName; prevents dual-
      #                 monitor setups from opening on the built-in Mac display
      #                 when an external display is set as primary)
      #   1984923617  = r_mode ("1920x1080")
      #   -1226230005 = r_refreshRate ("60.00 Hz", AW/WWII format)
      # Every start (IW7_SCREEN): active primary monitor, size, and held rate.
      f="$dir/players2/config_mp.cfg"
      on IW7_SCREEN || return 0
      mkdir -p "$dir/players2" && { [ -f "$f" ] || : > "$f"; } || return 0
      if [ "${s_client:-}" = iw7mod ]; then
        # IW7-Mod knows these dvars' names and saves them by name; remove hashed lines.
        [ -n "${SIL_MAIN_MONITOR:-}" ] && steam_iw7_seta "$f" r_monitor "$SIL_MAIN_MONITOR" 1924964882
        [ -n "$w" ] && [ -n "$h" ] && steam_iw7_seta "$f" r_mode "${w}x$h" 1984923617
        [ -n "$hz" ] && steam_iw7_seta "$f" r_refreshRate "$hz.00 Hz" -1226230005
        return 0
      fi
      [ -n "${SIL_MAIN_MONITOR:-}" ] && steam_setcl "$f" 1924964882 "$SIL_MAIN_MONITOR"
      [ -n "$w" ] && [ -n "$h" ] && steam_setcl "$f" 1984923617 "${w}x$h"
      [ -n "$hz" ] && steam_setcl "$f" -1226230005 "$hz.00 Hz"
      return 0 ;;
    mwr)
      # Call of Duty 4: Modern Warfare Remastered (h1 engine):
      #   - Vanilla SP (h1_sp64_ship.exe): players2/config.cfg, hashed seta 0x...
      #     0x5BFB3A52 = r_monitor          0x118929AD = r_mode ("1920x1080")
      #     0xDB27C739 = r_refreshRate      0x72C6D8D9 = r_fullscreen
      #     0x6613E175 = r_fullscreenWindow 0x2950CB6D = r_preloadShaders
      #     0x8BF035B2 = r_preloadShadersAfterCinematic
      #     0x6012A6FF = r_vsync            0x168987A1 = r_texFilterAnisoMax
      #   - Horizon MW (hmw-mod.exe): players2/user/config_mp.cfg (2.x/H1-Mod)
      #     and players2/config_mp.cfg (legacy); resolves r_monitor, r_mode,
      #     r_preloadShaders, r_vsync, r_texFilterAnisoMax, com_maxfps by name
      #     and the remaining h1 dvars by hash.
      sub=$(steam_subdir "$dir" players2)
      if [ "${s_client:-}" = horizonmw ]; then
        mkdir -p "$sub/user" "$marks" || return 0
        local need_hmw_defaults=0
        [ -f "$marks/.defaults-horizonmw-v2" ] || need_hmw_defaults=1
        local hmw_vmem=0.80 hmw_picmip=0
        if [ "${SIL_RAM_GB:-16}" -le 8 ]; then
          hmw_vmem=0.60 hmw_picmip=1
        fi
        for f in "$sub/config_mp.cfg" "$sub/user/config_mp.cfg"; do
          [ -f "$f" ] || : > "$f"
          local hmw_pairs=()
          if on H1_SCREEN; then
            [ -n "${SIL_MAIN_MONITOR:-}" ] && hmw_pairs+=("r_monitor=$SIL_MAIN_MONITOR")
            if [ -n "$w" ] && [ -n "$h" ] && ! grep -Eiq '^[[:space:]]*seta[[:space:]]+(r_mode|0x118929AD)[[:space:]]+"[0-9]' "$f" 2>/dev/null; then
              hmw_pairs+=("r_mode=${w}x$h")
            fi
            [ -n "$hz" ] && hmw_pairs+=("0xDB27C739=$hz.00 Hz")
            hmw_pairs+=(0x72C6D8D9=1 0x6613E175=1)
          fi
          # MWR_PRELOAD=1 enables both pre-level & post-cinematic shader preload;
          # MWR_PRELOAD=0 enforces off; unset seeds off once so in-game choices stay.
          if [ "${MWR_PRELOAD:-}" = 1 ]; then
            hmw_pairs+=(r_preloadShaders=1 0x8BF035B2=1)
          elif [ "${MWR_PRELOAD:-}" = 0 ]; then
            hmw_pairs+=(r_preloadShaders=0 0x8BF035B2=0)
          fi
          # Keep r_fill_texture_memory off every launch (matches MW2R) to prevent
          # unified-memory pressure if graphics settings are reset in-game.
          hmw_pairs+=(0x2F6F0B0F=0)
          if [ "$need_hmw_defaults" = 1 ]; then
            [ -z "${MWR_PRELOAD+x}" ] && hmw_pairs+=(r_preloadShaders=0 0x8BF035B2=0)
            hmw_pairs+=(r_vsync=0 r_texFilterAnisoMax=16 com_maxfps=0
                        0xA42A64D5=All 0xAA43BEFB=Disabled 0x99435B40=Disabled
                        0x2CF72D9E=FXAA 0xED3C2D60=0 0x559BE264=4
                        0x4A2D6B61=0 0x7B0FAEDC=0
                        "0xFD7E2506=$hmw_vmem")
            [ "$hmw_picmip" != 0 ] && hmw_pairs+=("0xE6B7FE18=$hmw_picmip" "0x74AC4725=$hmw_picmip" "0x5AC2DFA2=$hmw_picmip")
          fi
          steam_cfg_batch "$f" "${hmw_pairs[@]}"
        done
        [ "$need_hmw_defaults" = 1 ] && : > "$marks/.defaults-horizonmw-v2"
        return 0
      fi
      mkdir -p "$sub" "$marks" || return 0
      case "$s_part" in mp) f="$sub/config_mp.cfg" ;; *) f="$sub/config.cfg" ;; esac
      [ -f "$f" ] || : > "$f"
      local h1_pairs=()
      if [ "${STEAM_SCREEN:-1}" != 0 ]; then
        [ -n "${SIL_MAIN_MONITOR:-}" ] && h1_pairs+=("0x5BFB3A52=$SIL_MAIN_MONITOR")
        if [ -n "$w" ] && [ -n "$h" ] && ! grep -Eiq '^[[:space:]]*seta[[:space:]]+(0x118929AD|r_mode)[[:space:]]+"[0-9]' "$f" 2>/dev/null; then
          h1_pairs+=("0x118929AD=${w}x$h")
        fi
        [ -n "$hz" ] && h1_pairs+=("0xDB27C739=$hz.00 Hz")
        h1_pairs+=(0x72C6D8D9=1 0x6613E175=1)
      fi
      # MWR_PRELOAD=1 enables both pre-level & post-cinematic shader preload;
      # MWR_PRELOAD=0 enforces off; unset seeds off once so in-game choices stay.
      if [ "${MWR_PRELOAD:-}" = 1 ]; then
        h1_pairs+=(0x2950CB6D=1 0x8BF035B2=1)
      elif [ "${MWR_PRELOAD:-}" = 0 ]; then
        h1_pairs+=(0x2950CB6D=0 0x8BF035B2=0)
      fi
      # Keep r_fill_texture_memory off every launch (matches MW2R).
      h1_pairs+=(0x2F6F0B0F=0)
      if [ ! -f "$marks/.defaults-mwr-$s_part-v2" ]; then
        local h1_vmem=0.80 h1_picmip=0
        if [ "${SIL_RAM_GB:-16}" -le 8 ]; then
          h1_vmem=0.60 h1_picmip=1
        fi
        [ -z "${MWR_PRELOAD+x}" ] && h1_pairs+=(0x2950CB6D=0 0x8BF035B2=0)
        h1_pairs+=(0x6012A6FF=0 0x168987A1=8
                   0xA42A64D5=All 0xAA43BEFB=Disabled 0x99435B40=Disabled
                   0x2CF72D9E=FXAA 0xED3C2D60=0 0x559BE264=4
                   0x4A2D6B61=0 0x7B0FAEDC=0
                   "0xFD7E2506=$h1_vmem")
        [ "$h1_picmip" != 0 ] && h1_pairs+=("0xE6B7FE18=$h1_picmip" "0x74AC4725=$h1_picmip" "0x5AC2DFA2=$h1_picmip")
        : > "$marks/.defaults-mwr-$s_part-v2"
      fi
      steam_cfg_batch "$f" "${h1_pairs[@]}"
      return 0 ;;
    mw2r)
      # Modern Warfare 2 Campaign Remastered via H2-Mod (h2 engine): H2-Mod
      # keeps its profile in players2/h2-mod/config.cfg, resolving r_mode /
      # r_vsync / r_depthPrepass / r_postAA / sm_cacheSunShadow / com_maxfps by
      # name and the remaining Sledgehammer/Beenox H2 dvars by hash:
      #   0x5BFB3A52 = r_monitor          0xDB27C739 = r_refreshRate
      #   0x72C6D8D9 = r_fullscreen       0x6613E175 = r_fullscreenWindow
      #   0x2950CB6D = r_preloadShaders   0x8BF035B2 = r_preloadShadersAfterCinematic
      #   0x2A70F30B = r_renderResolutionNative  0x4675958A = r_renderResolution
      #   0xFD7E2506 = r_videoMemoryScale 0xED3C2D60 = r_uav_overlap
      #   0xE6B7FE18 = r_picmip           0x74AC4725 = r_picmip_bump
      #   0x5AC2DFA2 = r_picmip_spec      0x2F6F0B0F = r_fill_texture_memory
      #   0x4996A1BD = r_ssaoLimit        0xBC06745C = r_mdaoLimit
      #   0x78FF9C00 = r_sssLimit         0x7B0FAEDC = r_mbLimit
      #   0x4A2D6B61 = r_dof_limit        0x559BE264 = r_dlightForceLimit
      #   0xE6D365B0 = sm_tileResolution
      # Adapts to the player's desktop resolution ($w x $h) in Borderless
      # Fullscreen (0x6613E175=1) for reliable Cmd+Tab, screenshots and screen
      # recording. On unified-memory Macs (<=18 GB), caps r_videoMemoryScale,
      # disables cached sun shadows (which bloated VRAM by ~2 GB and caused
      # Metal kIOGPUCommandBufferCallbackErrorOutOfMemory failures), enables
      # early-Z depth prepass (r_depthPrepass=All), disables UAV overlap and
      # heavy post-processing (SMAA/DoF/MDAO/SSS), and uses High textures
      # (picmip=1) so FPS matches MWR/Horizon MW smoothly with zero OOMs.
      sub=$(steam_subdir "$dir" players2)
      mkdir -p "$sub/h2-mod" "$marks" || return 0
      f="$sub/h2-mod/config.cfg"
      [ -f "$f" ] || : > "$f"
      local h2_pairs=()
      if [ "${STEAM_SCREEN:-1}" != 0 ]; then
        [ -n "${SIL_MAIN_MONITOR:-}" ] && h2_pairs+=("0x5BFB3A52=$SIL_MAIN_MONITOR")
        if [ -n "$w" ] && [ -n "$h" ] && ! grep -Eiq '^[[:space:]]*seta[[:space:]]+(0x118929AD|r_mode)[[:space:]]+"[0-9]' "$f" 2>/dev/null; then
          h2_pairs+=("r_mode=${w}x$h")
        fi
        [ -n "$hz" ] && h2_pairs+=("0xDB27C739=$hz.00 Hz")
        h2_pairs+=(0x72C6D8D9=1 0x6613E175=1)
      fi
      # MW2R_PRELOAD=1 enables both pre-level & post-cinematic shader preload;
      # MW2R_PRELOAD=0 enforces off; unset seeds off once so in-game choices stay.
      if [ "${MW2R_PRELOAD:-}" = 1 ]; then
        h2_pairs+=(0x2950CB6D=1 0x8BF035B2=1)
      elif [ "${MW2R_PRELOAD:-}" = 0 ]; then
        h2_pairs+=(0x2950CB6D=0 0x8BF035B2=0)
      fi
      if [ "${MW2R_AUTO_UPDATE:-0}" != 1 ]; then
        h2_pairs+=(cg_auto_update=0)
      fi
      h2_pairs+=(0x2F6F0B0F=0)
      if [ ! -f "$marks/.defaults-mw2r-sp-v3" ]; then
        local h2_vmem=0.70 h2_picmip=0 h2_shadow=Normal h2_ssao=1 h2_scale=1.0 h2_native=1 h2_mp=""
        if [ "${SIL_RAM_GB:-16}" -le 8 ]; then
          h2_vmem=0.45 h2_picmip=2 h2_shadow=Low h2_ssao=0
        elif [ "${SIL_RAM_GB:-16}" -le 18 ]; then
          h2_vmem=0.55 h2_picmip=1 h2_shadow=Normal
          [ "${SIL_GPU_CORES:-16}" -le 10 ] && h2_ssao=0
        fi
        if [ -n "$w" ] && [ -n "$h" ]; then
          if [ "${w:-0}" -ge 3200 ] && [ "${SIL_GPU_CORES:-16}" -le 20 ]; then
            h2_scale=0.65 h2_native=0
          elif [ "${w:-0}" -ge 2000 ] && [ "${SIL_GPU_CORES:-16}" -le 20 ]; then
            h2_scale=0.75 h2_native=0
          elif [ "${w:-0}" -ge 1900 ] && [ "${SIL_GPU_CORES:-16}" -le 10 ]; then
            h2_scale=0.85 h2_native=0
          fi
          h2_mp=$(awk -v w="$w" -v h="$h" -v s="$h2_scale" 'BEGIN { printf "%.4f", (w * s * h * s) / 1000000.0 }')
          [ -n "$h2_mp" ] && h2_pairs+=("0x2A70F30B=$h2_native" "0x4675958A=$h2_mp")
        fi
        [ -z "${MW2R_PRELOAD+x}" ] && h2_pairs+=(0x2950CB6D=0 0x8BF035B2=0)
        h2_pairs+=(r_vsync=0 r_texFilterAnisoMax=8 com_maxfps=0
                   r_depthPrepass=All r_postAA=FXAA
                   sm_cacheSunShadow=Disabled sm_cacheSpotShadows=Disabled
                   0xED3C2D60=0 0x559BE264=4
                   "0xE6D365B0=$h2_shadow" "0x4996A1BD=$h2_ssao"
                   0xBC06745C=0 0x78FF9C00=0 0x7B0FAEDC=0 0x4A2D6B61=0
                   "0xE6B7FE18=$h2_picmip" "0x74AC4725=$h2_picmip" "0x5AC2DFA2=$h2_picmip"
                   "0xFD7E2506=$h2_vmem")
        : > "$marks/.defaults-mw2r-sp-v3"
      fi
      steam_cfg_batch "$f" "${h2_pairs[@]}"
      return 0 ;;
    wwii)
      # WWII: the campaign's profile is players2/user_config.cfg (made on its
      # first start, 2026-11-22: seta r_mode "1280x720", seta r_refreshRate
      # "60.00 Hz", r_fullscreen 1: exclusive fullscreen at that mode; LF line
      # ends; system_config.cfg next to it is not plain text). Every start:
      # the desktop's size and the rate of the 1x mode launch.sh holds.
      # Multiplayer / Zombies (s2_mp64_ship.exe): user_config_mp.cfg (made on its
      # first start, 2026-11-22: r_mode "1280x720", our r_refreshRate kept,
      # com_maxfps "85"); it takes r_mode from its encrypted system_config_mp.cfg
      # instead, so steam_args puts that on the command line.
      sub=$(steam_subdir "$dir" players2)
      case "$s_part" in sp) f="$sub/user_config.cfg" ;; mp|zm) f="$sub/user_config_mp.cfg" ;; *) return 0 ;; esac
      mkdir -p "$sub" "$marks" && { [ -f "$f" ] || : > "$f"; } || return 0
      local ww2_pairs=()
      # Fullscreen at desktop size/rate every start unless WW2_SCREEN/STEAM_SCREEN=0
      # (keeps a window, resolution, or monitor the player chose in-game).
      if [ "${WW2_SCREEN:-${STEAM_SCREEN:-1}}" != 0 ]; then
        [ -n "$w" ] && [ -n "$h" ] && ww2_pairs+=("r_mode=${w}x$h")
        [ -n "$hz" ] && ww2_pairs+=("r_refreshRate=$hz.00 Hz")
        ww2_pairs+=(r_fullscreen=1 r_fullscreenWindow=0)
        [ -n "${SIL_MAIN_MONITOR:-}" ] && ww2_pairs+=("r_monitor=$SIL_MAIN_MONITOR")
      fi
      # First-start Apple Silicon defaults (live-verified +18% FPS, -62.5% p99
      # frame spikes, -280 MB RAM on WWII): VSync off so DXMT preferredMaxFrameRate
      # paces cleanly, cached sun shadows, lean AO/SSR/SSS/motion-blur passes,
      # and anti-swap video-memory scaling on 8 GB Macs.
      if [ ! -f "$marks/.defaults-wwii-$s_part" ]; then
        ww2_pairs+=(r_vsync=0 r_ssaoLimit=1 r_mdaoLimit=0 r_sssLimit=0 r_ssrEnabled=0
                    r_mbLimit=0 sm_cacheSunShadow=Enabled sm_tileResolution=Medium)
        [ "${SIL_RAM_GB:-16}" -le 8 ] && ww2_pairs+=(r_videoMemoryScale=0.75 r_picmip=1)
        : > "$marks/.defaults-wwii-$s_part"
      fi
      # Disable Logitech LED SDK polling under Wine every start.
      ww2_pairs+=(logitech_led=0)
      # Multiplayer/Zombies frame cap in profile (its own default is 85).
      if [ "$s_part" != sp ] && [ -n "$hz" ]; then
        local ww2_cap=$hz
        [[ ${maxfps:-} =~ ^[1-9][0-9]*$ ]] && ww2_cap=$maxfps
        ww2_pairs+=("com_maxfps=$ww2_cap")
      fi
      # Campaign shader preload off by default (WW2_PRELOAD=1 leaves it on).
      if [ "$s_part" = sp ]; then
        if [ "${WW2_PRELOAD:-0}" = 1 ]; then ww2_pairs+=(r_preloadShaders=1); else ww2_pairs+=(r_preloadShaders=0); fi
      fi
      steam_cfg_batch "$f" "${ww2_pairs[@]}"
      sed -i '' $'s/\r$//' "$f"
      return 0 ;;
    bo2)
      # Black Ops II (Steam & Your Own Game Files): persist Plutonium/t6s frame
      # pacing, intro, primary borderless (0,0), and Apple GPU 4x MSAA cap in
      # existing players/config*.cfg files (never create a blank config before
      # BO2 writes its default key bindings).
      sub=$(steam_subdir "$dir" players)
      case "$s_part" in mp) f="$sub/config_mp.cfg" ;; zm) f="$sub/config_zm.cfg" ;; *) f="$sub/config.cfg" ;; esac
      [ -f "$f" ] && [ ! -L "$f" ] || return 0
      local bo2_pairs=()
      if [ "${maxfps:-0}" != 0 ]; then
        [ "${BO2_FRAME_PACING:-1}" != 0 ] && bo2_pairs+=(com_maxfps=0)
        [ "${BO2_VSYNC:-0}" != 1 ] && bo2_pairs+=(r_vsync=0)
      fi
      if [ "${SKIP_INTRO:-1}" != 0 ]; then bo2_pairs+=(com_introPlayed=1); else bo2_pairs+=(com_introPlayed=0); fi
      steam_cfg_borderless_primary "$f" && bo2_pairs+=(vid_xpos=0 vid_ypos=0)
      if [ "${MSAA_FIX:-1}" != 0 ] && grep -Eiq '^[[:space:]]*seta[[:space:]]+r_aaSamples[[:space:]]+"(8|16|32)"' "$f" 2>/dev/null; then
        bo2_pairs+=(r_aaSamples=4)
      fi
      [ ${#bo2_pairs[@]} -gt 0 ] && steam_cfg_batch "$f" "${bo2_pairs[@]}"
      return 0 ;;
    *) return 0 ;;
  esac
  mkdir -p "$marks"
  for f in "${files[@]}"; do
    [ -f "$f" ] || printf '' > "$f"
    if [ "$s_kind" = q3 ]; then steam_q3_config "$f" "$w" "$h" "$hz" "$marks"; continue; fi
    local m="$marks/.config-$(basename "$f")" iw_pairs=()
    if [ ! -f "$m" ]; then
      iw_pairs+=(com_recommendedSet=1)
      [ "${STEAM_SCREEN:-1}" != 0 ] && [ -n "$w" ] && [ -n "$h" ] && iw_pairs+=("r_mode=${w}x$h")
      if [ "$s_id" = mw2 ]; then
        iw_pairs+=(r_aaSamples=4 r_picmip_manual=0 r_texFilterAnisoMax=16)
      elif [ "$s_id" = mw3 ]; then
        iw_pairs+=(r_aaSamples=2 r_picmip_manual=0 r_texFilterAnisoMax=16)
      fi
      : > "$m"
    fi
    if [ "$s_id" = bo1 ]; then
      if [ "${BO1_SKIP_INTRO:-0}" = 1 ]; then
        iw_pairs+=(com_introPlayed=1 com_startupIntroPlayed=1)
      else
        iw_pairs+=(com_introPlayed=0 com_startupIntroPlayed=0)
      fi
    elif [ "${SKIP_INTRO:-1}" != 0 ]; then
      iw_pairs+=(com_introPlayed=1)
    else
      iw_pairs+=(com_introPlayed=0)
    fi
    # Fullscreen every start, also in the profile (Modern Warfare 2 ignored
    # "+set" on the command line; WWII's profile had turned windowed by itself).
    # STEAM_SCREEN=0 keeps a window the player chose in the game's options.
    [ "${STEAM_SCREEN:-1}" != 0 ] && iw_pairs+=(r_fullscreen=1)
    if [ -n "$w" ] && [ -n "$h" ]; then
      local cur
      cur=$(sed -n -E 's/^seta r_mode "([0-9]+)x([0-9]+)".*/\1 \2/p' "$f" | tail -1)
      # the desktop's own resolution, every start (the player's choice,
      # 2026-11-24: the games follow the Mac's resolution; another one made
      # Wine switch the display's mode)
      if [ "${STEAM_SCREEN:-1}" != 0 ] && [ -n "$cur" ] && [ "$cur" != "$w $h" ]; then iw_pairs+=("r_mode=${w}x$h"); fi
    fi
    # the frame-rate cap at the refresh rate (MW2's 64-bit update defaults to 60;
    # under mtld3d let present.maxFps pace at sub-ms precision cleanly)
    if [ -n "$hz" ]; then
      iw_pairs+=("r_displayRefresh=$hz Hz")
      if [ "${MAXFPS:-}" = 0 ]; then
        iw_pairs+=(com_maxfps=0)
      elif [ "${maxfps:-0}" != 0 ] && { [ "${mtld3d_active:-0}" = 1 ] || [ "$s_api" = d3d9 ] || [ "$s_api" = d3d9x64 ]; }; then
        iw_pairs+=(com_maxfps=0)
      else
        iw_pairs+=("com_maxfps=$(steam_maxfps "${maxfps:-$hz}")")
      fi
    fi
    # Modern Warfare 2 and 3 (and CoD4 under mtld3d): no vsync, let the
    # frame cap / mtld3d present.maxFps pace frames cleanly without FIFO stalls.
    case "$s_id" in
      mw2)
        [ "${IW4_VSYNC:-0}" != 1 ] && iw_pairs+=(r_vsync=0)
        [ "${STEAM_SCREEN:-1}" != 0 ] && iw_pairs+=(r_aspectRatio=auto) ;;
      mw3)
        [ "${IW5_VSYNC:-0}" != 1 ] && iw_pairs+=(r_vsync=0)
        [ "${STEAM_SCREEN:-1}" != 0 ] && iw_pairs+=(r_aspectRatio=auto) ;;
      cod4) [ "${mtld3d_active:-0}" = 1 ] && [ "${maxfps:-0}" != 0 ] && iw_pairs+=(r_vsync=0) ;;
    esac
    if [ "$s_id" = waw ]; then
      [ "${mtld3d_active:-0}" = 1 ] && iw_pairs+=(r_multiGpu=1)
      if [ "${WAW_WARM:-1}" != 0 ]; then iw_pairs+=(r_shaderWarming=1); else iw_pairs+=(r_shaderWarming=0); fi
    fi
    # World at War (Steam & "Your Own Game Files"): match Plutonium T4's
    # verified Apple Silicon first-start quality defaults, mouse precision,
    # aspect ratio, VSync off when frame-capped, 4x MSAA cap, and Campaign
    # CPU/draw-call tuning (WAW_PERF_TUNE=0 leaves all graphics/audio options untouched).
    if [ "$s_id" = waw ]; then
      local waw_aa=4
      if [ "${SIL_RAM_GB:-16}" -le 8 ]; then waw_aa=0
      elif [ "${w:-0}" -ge 2000 ]; then waw_aa=2; fi
      if [ ! -f "$marks/.defaults-waw-$(basename "$f")" ]; then
        iw_pairs+=(r_picmip_manual=0 r_texFilterAnisoMax=16 "r_aaSamples=$waw_aa" r_aspectRatio=auto)
        : > "$marks/.defaults-waw-$(basename "$f")"
      fi
      if [ "${WAW_PERF_TUNE:-1}" != 0 ] && [ ! -f "$marks/.perf-waw-v1-$(basename "$f")" ]; then
        # Cut WaW Campaign's ~1700-2100 draw calls / 19-22 render passes per frame
        # (sm_maxLights=4 + full-res MSAA post-processing blits + Pacific water/foliage sim)
        # while preserving real sun/primary shadows and crisp textures; user can still
        # override any option in-game afterwards.
        iw_pairs+=(sm_maxLights=1 r_blur_allowed=0 r_distortion=0 r_motionblur_enable=0
                   r_zFeather=0 r_gfxopt_water_simulation=0 r_gfxopt_dynamic_foliage=0
                   "r_aaSamples=$waw_aa")
        : > "$marks/.perf-waw-v1-$(basename "$f")"
      fi
      if [ "${WAW_PERF_TUNE:-1}" != 0 ]; then
        # Stop WaW's audio LOS occlusion thread from burning ~41% of a P-core on
        # continuous BSP raycasts while keeping full 3D stereo/spatial audio.
        iw_pairs+=(snd_losOcclusion=0)
      fi
      iw_pairs+=(m_filter=0 cl_mouseAccel=0)
      [ "${STEAM_SCREEN:-1}" != 0 ] && iw_pairs+=(r_aspectRatio=auto)
      [ "${maxfps:-0}" != 0 ] && [ "${WAW_VSYNC:-0}" != 1 ] && iw_pairs+=(r_vsync=0)
    fi
    # CoD4, MW2 and MW3: preload map shaders on the loading screen under mtld3d
    # (IW_PRELOAD=0 disables) so first-visit map entry avoids shader-compile hitches.
    # Also disable CPU/GPU sync stalls on CoD4/MW2 under mtld3d (eliminates the
    # periodic 8-frame sawtooth blip on MW2: 147-151 -> 160.0 FPS flat).
    # Under DXVK, MW3 keeps IW5_PRELOAD.
    if [ "${mtld3d_active:-0}" = 1 ]; then
      case "$s_id" in
        cod4)
          iw_pairs+=(r_multiGpu=1 in_gpuSync=0 r_gpuSync=off)
          if [ "${IW_PRELOAD:-1}" != 0 ]; then iw_pairs+=(r_preloadShaders=1); else iw_pairs+=(r_preloadShaders=0); fi ;;
        mw2)
          iw_pairs+=(r_multiGpu=1 in_gpuSync=0 r_gpuSync=off r_gpuSync2=0)
          if [ "${IW_PRELOAD:-1}" != 0 ]; then iw_pairs+=(r_preloadShaders=1); else iw_pairs+=(r_preloadShaders=0); fi ;;
        mw3)
          if [ "${IW_PRELOAD:-1}" != 0 ]; then iw_pairs+=(r_preloadShaders=1); else iw_pairs+=(r_preloadShaders=0); fi ;;
      esac
    elif [ "$s_id" = mw3 ]; then
      if on IW5_PRELOAD; then iw_pairs+=(r_preloadShaders=1); else iw_pairs+=(r_preloadShaders=0); fi
    fi
    # Black Ops, as Siliconium sets it for Plutonium: no shadow maps (they
    # froze it, BO1_NO_SHADOWS=0 keeps them) and no texture streaming
    # (STREAM=1 keeps it)
    if [ "$s_id" = bo1 ]; then
      # Plutonium's first-start defaults (once): full textures, 16x anisotropy,
      # 4x anti-aliasing (what Apple GPUs support), no blur or distortion
      if [ ! -f "$marks/.defaults-$(basename "$f")" ]; then
        iw_pairs+=(com_first_time_pc=0 r_blur_allowed=0 r_distortion=0
          r_picmip_manual=0 r_texFilterAnisoMax=16 r_aaSamples=4 r_aspectRatio=auto
          r_dof_enable=1 r_glow_allowed=1)
        : > "$marks/.defaults-$(basename "$f")"
      fi
      iw_pairs+=(cl_mouseAccel=0)
      [ "${maxfps:-0}" != 0 ] && [ "${BO1_VSYNC:-0}" != 1 ] && iw_pairs+=(r_vsync=0)
      if [ "${RAW_INPUT:-1}" = 1 ]; then iw_pairs+=(raw_input=1 m_filter=0); fi
      [ "${BO1_NO_SHADOWS:-1}" != 0 ] && iw_pairs+=(sm_enable=0)
      [ "${STREAM:-0}" = 1 ] || iw_pairs+=(r_stream=0)
      if [ "${mtld3d_active:-0}" = 1 ]; then
        iw_pairs+=(r_shaderWarming=0)
      elif [ "${BO1_WARM:-1}" != 0 ]; then
        iw_pairs+=(r_shaderWarming=1)
      else
        iw_pairs+=(r_shaderWarming=0)
      fi
    fi
    # Borderless Fullscreen on primary monitor (r_monitor unset or 0): zero
    # vid_xpos/vid_ypos so winemac.drv covers [screen frame] at (0,0) for
    # Direct-to-Display scanout & Game Mode. Never touch genuine framed windows
    # or secondary-monitor placements. Also cap unsupported 8x-32x MSAA to 4x
    # (Apple Silicon max MSAA, matching Plutonium's common_cvars MSAA_FIX).
    case "$s_id" in
      cod4|mw2|mw3|waw|bo1)
        steam_cfg_borderless_primary "$f" && iw_pairs+=(vid_xpos=0 vid_ypos=0)
        if [ "${MSAA_FIX:-1}" != 0 ] && grep -Eiq '^[[:space:]]*seta[[:space:]]+r_aaSamples[[:space:]]+"(8|16|32)"' "$f" 2>/dev/null; then
          iw_pairs+=(r_aaSamples=4)
        fi ;;
    esac
    iw_pairs+=(com_recommendedSet=1)
    steam_cfg_batch "$f" "${iw_pairs[@]}"
  done
}
# Call of Duty (id Tech 3, OpenGL): its own settings names. The first time:
# fullscreen at the display's size (r_mode -1 = r_customwidth x
# r_customheight; its list stops at 4:3 sizes), full-size textures with
# trilinear filtering (the engine's defaults halve them), and in the campaign
# the 4:3 view widened to the display's shape (the game keeps the horizontal
# field of view and cuts the vertical one: 80 at 4:3 = 96 at 16:9; the
# multiplayer locks cg_fov). Every time: the display's refresh rate, the frame
# cap at it and no vsync (the cap paces the frames).
steam_q3_config() {   # <cfg> <width> <height> <hz> <marker dir>
  local f=$1 w=$2 h=$3 hz=$4 marks=$5 m qm wm fov cur q3_pairs=()
  # COD1Plus uses a separate Multiplayer profile inside the copy.
  if [ "${m_mod:-none}" = cod1plus ]; then marks="$marks/cod1plus"; mkdir -p "$marks"; fi
  m="$marks/.config-$(basename "$f")"
  qm="$marks/.q3-quality-v1-$(basename "$f")"
  wm="$marks/.q3-wmgl-v1-$(basename "$f")"
  if [ ! -f "$m" ]; then
    q3_pairs+=(com_recommendedSet=1 com_hunkmegs=256 r_picmip=0 r_picmip2=0 r_lodbias=0 r_texturebits=32 r_texturemode=GL_LINEAR_MIPMAP_LINEAR r_ext_texture_filter_anisotropic=1)
    if [ "${STEAM_SCREEN:-1}" != 0 ] && [ -n "$w" ] && [ -n "$h" ]; then
      q3_pairs+=(r_mode=-1 "r_customwidth=$w" "r_customheight=$h")
      if [ -z "${Q3_RES:-}" ] && { [ "$(basename "$f")" = config.cfg ] || [ "$(basename "$f")" = uoconfig.cfg ]; }; then
        fov=$(awk -v w="$w" -v h="$h" 'BEGIN { pi = atan2(0, -1); t = sin(40 * pi / 180) / cos(40 * pi / 180) * (w / h) * 0.75
                                               printf "%d", 2 * atan2(t, 1) * 180 / pi + 0.5 }')
        [ "${fov:-0}" -gt 80 ] 2>/dev/null && q3_pairs+=("cg_fov=$fov")
      fi
    fi
    : > "$m"
    : > "$qm"
  elif [ ! -f "$qm" ]; then
    # One-time upgrade for installs previously downgraded by CoD1/UO's first-run
    # configure.csv (sys_vidMB 128 -> picmip 1, picmip2 1, texturebits 0,
    # bilinear, no anisotropy).
    q3_pairs+=(com_recommendedSet=1 com_hunkmegs=256 r_picmip=0 r_picmip2=0 r_lodbias=0 r_texturebits=32 r_texturemode=GL_LINEAR_MIPMAP_LINEAR r_ext_texture_filter_anisotropic=1)
    : > "$qm"
  fi
  if [ "${wmgl_active:-0}" = 1 ] && [ ! -f "$wm" ]; then
    # One-time GPU VBO tuning for WineMetalGL (all 100% legal under COD1Plus
    # competitive rulesets; cod1x_static_flatlight 0 keeps Cached[0xd] GPU VBOs).
    q3_pairs+=(r_vbo_interleave=1 r_vbo_stream_draw=1 r_vbo_smc_static_draw=1 r_lodbias=0 cod1x_static_flatlight=0)
    if [ "${m_mod:-none}" = cod1plus ]; then
      q3_pairs+=(rate=25000 cl_maxpackets=125 snaps=40)
    fi
    : > "$wm"
  fi
  case "${Q3_RES:-}" in
    custom)
      # Keep the player's own r_mode / r_customwidth / r_customheight untouched.
      ;;
    [0-9]*x[0-9]*)
      local cw=${Q3_RES%x*} ch=${Q3_RES#*x}
      q3_pairs+=(r_mode=-1 "r_customwidth=$cw" "r_customheight=$ch")
      ;;
    *)
      # a custom size larger than the display comes back to the display's
      if [ -n "$w" ] && [ -n "$h" ]; then
        cur=$(sed -n -E 's/^seta r_customwidth "([0-9]+)".*/\1/p' "$f" | tail -1)
        [ -n "$cur" ] && [ "$cur" -gt "$w" ] && q3_pairs+=("r_customwidth=$w")
        cur=$(sed -n -E 's/^seta r_customheight "([0-9]+)".*/\1/p' "$f" | tail -1)
        [ -n "$cur" ] && [ "$cur" -gt "$h" ] && q3_pairs+=("r_customheight=$h")
      fi
      ;;
  esac
  if [ -n "$hz" ]; then
    q3_pairs+=("r_displayRefresh=$hz")
    if [ "${m_mod:-none}" = cod1plus ]; then
      local c1p_cap=${maxfps:-$hz}
      if [ "${MAXFPS:-}" = 0 ]; then c1p_cap=250
      elif [ "${c1p_cap:-0}" -le 0 ] 2>/dev/null; then c1p_cap=$hz; fi
      [ "${c1p_cap:-125}" -lt 43 ] 2>/dev/null && c1p_cap=125
      [ "${c1p_cap:-125}" -gt 250 ] 2>/dev/null && c1p_cap=250
      q3_pairs+=("com_maxfps=$c1p_cap")
    elif [ "${MAXFPS:-}" = 0 ]; then
      q3_pairs+=(com_maxfps=0)
    elif { [ "${wmgl_active:-0}" = 1 ] || [ "${mtld3d_active:-0}" = 1 ]; } && [ "${maxfps:-0}" != 0 ]; then
      q3_pairs+=(com_maxfps=0)
    else
      q3_pairs+=("com_maxfps=${maxfps:-$hz}")
    fi
  fi
  # no vsync (frame cap paces cleanly) and raw mouse defaults
  [ "${STEAM_SCREEN:-1}" != 0 ] && q3_pairs+=(r_fullscreen=1)
  if [ "${SKIP_INTRO:-1}" != 0 ]; then q3_pairs+=(com_introPlayed=1); else q3_pairs+=(com_introPlayed=0); fi
  q3_pairs+=(com_recommendedSet=1 r_swapInterval=0 m_filter=0 cl_mouseAccel=0)
  steam_cfg_batch "$f" "${q3_pairs[@]}"
}

# True (0) when <cfg> is configured for Borderless Fullscreen on the primary
# display (r_monitor unset or 0) — never true for genuine framed windowed mode
# or secondary-monitor placement.
steam_cfg_borderless_primary() {   # <cfg>
  [ -f "${1:-}" ] || return 1
  LC_ALL=C awk '
    BEGIN { dm = ""; fs = ""; nb = ""; mon = "" }
    {
      line = $0; sub(/\r$/, "", line)
      if (line !~ /^[[:space:]]*(set|seta)[[:space:]]+/) next
      sub(/^[[:space:]]*(set|seta)[[:space:]]+/, "", line)
      sp = index(line, " ")
      tb = index(line, "\t")
      if (tb > 0 && (sp == 0 || tb < sp)) sp = tb
      if (sp == 0) next
      k = tolower(substr(line, 1, sp - 1))
      v = substr(line, sp + 1)
      sub(/^[[:space:]]+/, "", v)
      if (substr(v, 1, 1) == "\"") {
        v = substr(v, 2); q = index(v, "\"")
        if (q > 0) v = substr(v, 1, q - 1)
      } else {
        sub(/[[:space:]]*(\/\/.*)?$/, "", v)
      }
      if (k == "r_displaymode") dm = tolower(v)
      else if (k == "r_fullscreen") fs = v
      else if (k == "r_noborder") nb = v
      else if (k == "r_monitor") mon = v
    }
    END {
      if (mon != "" && mon != "0") exit 1
      if (dm == "windowed (no border)") exit 0
      if (dm == "windowed") exit 1
      if (nb == "1" || fs == "2") exit 0
      exit 1
    }
  ' "$1" 2>/dev/null
}

# The game's frame cap: the refresh rate, or none for Black Ops and World at
# War, as with Plutonium (their cap stopped at 120; DXVK caps them instead)
steam_maxfps() {   # <hz>
  case "$s_id:$s_exe" in bo1:*|waw:*|*:BlackOps*|*:CoDWaW*) echo 0 ;; *) echo "$1" ;; esac
}
steam_cfg_batch() {   # <cfg> key=value ...: single-pass awk replacement
  local f=$1 tmp
  shift
  [ $# -gt 0 ] || return 0
  [ -f "$f" ] && [ ! -w "$f" ] && chmod u+w "$f" 2>/dev/null || true
  tmp=$(mktemp "$f.XXXXXX") || return 0
  if awk -v n="$#" '
    BEGIN {
      for (i = 1; i <= n; i++) {
        kv = ARGV[i]; ARGV[i] = ""
        p = index(kv, "=")
        k = substr(kv, 1, p - 1); v = substr(kv, p + 1)
        lk = tolower(k); order[i] = lk; orig[lk] = k; want[lk] = v
      }
    }
    tolower($1) == "seta" && (tolower($2) in want) {
      lk = tolower($2)
      if (!(lk in seen)) { printf "seta %s \"%s\"\r\n", orig[lk], want[lk]; seen[lk] = 1 }
      next
    }
    { print }
    END {
      for (i = 1; i <= n; i++) {
        lk = order[i]
        if (!(lk in seen)) { printf "seta %s \"%s\"\r\n", orig[lk], want[lk]; seen[lk] = 1 }
      }
    }
  ' "$@" "$f" > "$tmp"; then
    cmp -s "$tmp" "$f" && rm -f "$tmp" || mv -f "$tmp" "$f"
  else
    rm -f "$tmp"
  fi
}

steam_cfg_set() {   # <cfg> <name> <value>: the name in any case, kept once
  steam_cfg_batch "$1" "$2=$3"
}

# Infinite Warfare's profile: `setcl <hash> "value"` lines (LF), the value
# replaced or the line added
steam_setcl() {   # <cfg> <hash> <value>
  local tmp
  tmp=$(mktemp "$1.XXXXXX") || return 0
  awk -v k="$2" -v v="$3" '
    $1 == "setcl" && $2 == k { if (!done) { printf "setcl %s \"%s\"\n", k, v; done = 1 } next }
    { print }
    END { if (!done) printf "setcl %s \"%s\"\n", k, v }
  ' "$1" > "$tmp" && mv -f "$tmp" "$1" || rm -f "$tmp"
}

# IW7-Mod's profile (LF): `seta <name> "value"` replaced or added, the game's
# hashed line for the same dvar removed
steam_iw7_seta() {   # <cfg> <name> <value> <hash>
  local tmp
  tmp=$(mktemp "$1.XXXXXX") || return 0
  awk -v n="$2" -v v="$3" -v k="$4" '
    BEGIN { ln = tolower(n) }
    $1 == "setcl" && $2 == k { next }
    tolower($1) == "seta" && tolower($2) == ln { if (!done) { printf "seta %s \"%s\"\n", n, v; done = 1 } next }
    { print }
    END { if (!done) printf "seta %s \"%s\"\n", n, v }
  ' "$1" > "$tmp" && mv -f "$tmp" "$1" || rm -f "$tmp"
}

# Black Ops III's config.ini (Key = "value" // range, CRLF): the value
# replaced with the rest of the line kept, or the line added (as launch.sh's
# ini_put does for BOIII)
steam_ini_batch() {   # <ini> key=value ...: single-pass awk replacement
  local f=$1 tmp
  shift
  [ $# -gt 0 ] || return 0
  tmp=$(mktemp "$f.XXXXXX") || return 0
  if awk -v n="$#" '
    BEGIN {
      for (i = 1; i <= n; i++) {
        kv = ARGV[i]; ARGV[i] = ""
        p = index(kv, "=")
        k = substr(kv, 1, p - 1); v = substr(kv, p + 1)
        order[i] = k; want[k] = v
      }
    }
    {
      eq = index($0, " = \"")
      if (eq > 1) {
        k = substr($0, 1, eq - 1)
        if (k in want) {
          if (!(k in seen)) {
            rest = substr($0, eq + 4); q = index(rest, "\"")
            tail = q ? substr(rest, q + 1) : ""
            print k " = \"" want[k] "\"" tail
            seen[k] = 1
          }
          next
        }
      }
      print
    }
    END {
      for (i = 1; i <= n; i++) {
        k = order[i]
        if (!(k in seen)) { printf "%s = \"%s\"\r\n", k, want[k]; seen[k] = 1 }
      }
    }
  ' "$@" "$f" > "$tmp"; then
    cmp -s "$tmp" "$f" && rm -f "$tmp" || mv -f "$tmp" "$f"
  else
    rm -f "$tmp"
  fi
}

steam_ini_set() {   # <ini> <key> <value>
  steam_ini_batch "$1" "$2=$3"
}

# The controller's own keys (pad-mapper.exe keys): each pad button holds a
# numpad key that only the controller uses, bound here to the exact command,
# so it works whatever the player's keyboard bindings are. Written in every
# settings file of the game before each start (a first start too: the games
# load their default bindings and then this file).
# Call of Duty (q3, pad-mapper keys q3) has other commands: LT +speed (aims
# while held; the right mouse button toggles), X reloads (+reload) and uses
# (F11, +activate), no frag/smoke buttons (grenades are a weapon slot: RB picks
# them, RT throws), lean on the d-pad's sides, its weapon slots on the rest.
steam_pad_binds() {   # <cfg>
  local f=$1 tmp table
  [ -f "$f" ] || return 0
  table="KP_INS|+speed_throw;KP_5|+gostand;KP_END|togglecrouch;KP_DOWNARROW|toggleprone;KP_PGDN|+usereload;KP_LEFTARROW|weapnext;KP_RIGHTARROW|+smoke;KP_HOME|+frag;KP_UPARROW|+breath_sprint;KP_PGUP|+melee;KP_DEL|+actionslot 1;KP_MINUS|+actionslot 2;KP_PLUS|+actionslot 3;KP_STAR|+actionslot 4"
  # Call of Duty 2: LT +speed (aim while held), LB smoke, RB frag, L3 hold
  # breath, R3 melee, d-pad up binoculars / down scores / sides lean
  [ "$s_id" = cod2 ] && table="KP_INS|+speed;KP_5|+gostand;KP_END|togglecrouch;KP_DOWNARROW|toggleprone;KP_PGDN|+reload;F11|+activate;KP_LEFTARROW|weapnext;KP_RIGHTARROW|+smoke;KP_HOME|+frag;KP_UPARROW|+holdbreath;KP_PGUP|+melee;KP_DEL|+binoculars;KP_MINUS|+scores;KP_PLUS|+leanleft;KP_STAR|+leanright"
  [ "$s_id" = cod1 ] && table="KP_INS|+speed;KP_5|+gostand;KP_END|togglecrouch;KP_DOWNARROW|toggleprone;KP_PGDN|+reload;F11|+activate;KP_LEFTARROW|weapnext;KP_RIGHTARROW|weaponslot pistol;KP_HOME|weaponslot grenade;KP_UPARROW|weapalt;KP_PGUP|+melee;KP_DEL|weaponslot primary;KP_MINUS|weaponslot primaryb;KP_PLUS|+leanleft;KP_STAR|+leanright"
  # United Offensive (its options menus, uo/localized_english_pakuo00.pk3):
  # Call of Duty's commands plus sprint (+sprint, L3 as in the later games);
  # its multiplayer also has binoculars (artillery) and smoke grenades: d-pad
  # up / down there (the campaign keeps its two primary weapons on them)
  if [ "$s_id" = uo ]; then
    table="KP_INS|+speed;KP_5|+gostand;KP_END|togglecrouch;KP_DOWNARROW|toggleprone;KP_PGDN|+reload;F11|+activate;KP_LEFTARROW|weapnext;KP_RIGHTARROW|weaponslot pistol;KP_HOME|weaponslot grenade;KP_UPARROW|+sprint;KP_PGUP|+melee;KP_PLUS|+leanleft;KP_STAR|+leanright"
    case "$f" in
      *_mp.cfg) table="$table;KP_DEL|weaponslot binocular;KP_MINUS|weaponslot smokegrenade" ;;
      *)        table="$table;KP_DEL|weaponslot primary;KP_MINUS|weaponslot primaryb" ;;
    esac
  fi
  tmp=$(mktemp "$f.XXXXXX") || return 0
  awk -v table="$table" '
    BEGIN {
      n = split(table, pairs, ";")
      for (i = 1; i <= n; i++) { split(pairs[i], kv, "|"); k[i] = kv[1]; c[i] = kv[2]; ours[toupper(kv[1])] = 1 }
    }
    tolower($1) == "bind" && (toupper($2) in ours) { next }
    { print }
    END { for (i = 1; i <= n; i++) printf "bind %s \"%s\"\r\n", k[i], c[i] }
  ' "$f" > "$tmp" && mv -f "$tmp" "$f" || rm -f "$tmp"
}
