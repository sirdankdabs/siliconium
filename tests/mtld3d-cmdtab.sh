#!/bin/bash
# Isolated unit and end-to-end tests for universal conditional mtld3d unpaced
# Cmd+Tab handling across all affected D3D9 titles. No Wine, network, UI, host
# defaults, or real user game profiles are touched.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
sourceKit=${KIT:-$root/kit}

# Static syntax checks on the scripts we exercise.
bash -n "$sourceKit/launch.sh" "$sourceKit/tools/steam-games.sh" "$sourceKit/tools/steam-mods.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# ==============================================================================
# PART 1: Direct unit tests of real helpers extracted from kit/launch.sh
#         plus real kit/tools/steam-games.sh & kit/tools/steam-mods.sh
# ==============================================================================
helper_lib="$tmp/mtld3d-helpers.sh"
/usr/bin/python3 -I - "$sourceKit/launch.sh" "$helper_lib" <<'PY'
import sys
src = open(sys.argv[1], "r", encoding="utf-8").read().splitlines()
wanted = [
    "cfg_get_cvar() {",
    "cfg_set_cvar() {",
    "fullscreen_cfg() {",
    "hold_1x() {",
    "keep_hidpi() {",
    "hold_1x_size() {",
    "mtld3d_init_config() {",
    "mtld3d_unhidden_reason() {",
    "mtld3d_apply_unpaced() {",
]
out = []
for marker in wanted:
    idx = next((i for i, line in enumerate(src) if line.startswith(marker)), None)
    if idx is None:
        raise SystemExit(f"Missing helper definition: {marker}")
    if src[idx].rstrip().endswith("}") and "{" in src[idx]:
        out.append(src[idx])
        continue
    depth = 0
    for j in range(idx, len(src)):
        line = src[j]
        out.append(line)
        if j == idx:
            depth = 1
        elif line == "}":
            depth = 0
            break
    if depth != 0:
        raise SystemExit(f"Unterminated helper definition: {marker}")
open(sys.argv[2], "w", encoding="utf-8").write("\n".join(out) + "\n")
PY

(
  home="$tmp/unit space/home"
  kit="$tmp/unit space/kit"
  WINEPREFIX="$home/prefix"
  mkdir -p "$home/logs" "$kit/tools" "$WINEPREFIX"
  . "$sourceKit/tools/steam-games.sh"
  . "$helper_lib"

  on() { [ "${!1:-1}" != 0 ]; }
  set_env() {
    export "$1=$2"
    printf 'set %s=%s\n' "$1" "$2" >> "$tmp/unit-env.log"
  }
  clear_env() {
    unset "$1"
    printf 'clear %s\n' "$1" >> "$tmp/unit-env.log"
  }
  stop_displaymode() { :; }
  log_cap() { :; }

  # --- 1A. cfg_get_cvar / cfg_set_cvar: CRLF, duplicate last-wins, case, quotes ---
  cfg="$tmp/unit space/test.cfg"
  printf 'seta r_fullscreen "1"\r\nSETA R_Fullscreen "2" // borderless\r\nseta r_displayMode "Windowed (No Border)"\r\nset r_mode 1280x720 // custom\r\n' > "$cfg"
  [ "$(cfg_get_cvar "$cfg" r_fullscreen)" = "2" ]
  [ "$(cfg_get_cvar "$cfg" r_displayMode)" = "Windowed (No Border)" ]
  [ "$(cfg_get_cvar "$cfg" r_mode)" = "1280x720" ]
  [ -z "$(cfg_get_cvar "$cfg" missing_key)" ]

  cfg_set_cvar "$cfg" r_vsync 0
  cfg_set_cvar "$cfg" r_fullscreen 1
  # Deduplicated to one line and preserves CRLF.
  [ "$(grep -icE '^seta[[:space:]]+r_fullscreen[[:space:]]' "$cfg")" = 1 ]
  [ "$(cfg_get_cvar "$cfg" r_fullscreen)" = "1" ]
  [ "$(cfg_get_cvar "$cfg" r_vsync)" = "0" ]
  LC_ALL=C grep -q $'\r' "$cfg"

  # Malformed 2-field `seta <key>` with CRLF: cfg_get_cvar returns empty, cfg_set_cvar rewrites cleanly.
  mal_cfg="$tmp/unit space/malformed.cfg"
  printf 'seta r_fullscreen "1"\r\nseta r_fullscreen\r\nseta r_vsync\r\n' > "$mal_cfg"
  [ -z "$(cfg_get_cvar "$mal_cfg" r_fullscreen)" ]
  [ -z "$(cfg_get_cvar "$mal_cfg" r_vsync)" ]
  cfg_set_cvar "$mal_cfg" r_vsync 0
  [ "$(cfg_get_cvar "$mal_cfg" r_vsync)" = "0" ]
  [ "$(grep -icE '^seta[[:space:]]+r_vsync' "$mal_cfg")" = 1 ]
  LC_ALL=C grep -q $'\r' "$mal_cfg"

  # --- 1B. hold_1x_size displaymode log parsing (could not switch mode* & held_1x_res) ---
  cat > "$kit/tools/displaymode" <<'STUB'
#!/bin/bash
printf '%s\n' "$STUB_DM_LINE"
STUB
  chmod +x "$kit/tools/displaymode"

  t=iw4 mtld3d_active=1 wmgl_active=0 KEEP_HIDPI=0 DISPLAY_MODE=1
  held_1x= held_1x_res= display_1x_unavailable=0
  STUB_DM_LINE="displaymode: could not switch mode (forSession err=-10004)" \
    hold_1x_size "1920 1080"
  [ "$display_1x_unavailable" = 1 ]
  [ -z "$held_1x_res" ]

  held_1x= held_1x_res= display_1x_unavailable=0
  STUB_DM_LINE="displaymode: no 1x 1920x1080 mode; watching pid 999" \
    hold_1x_size "1920 1080"
  [ "$display_1x_unavailable" = 1 ]
  [ -z "$held_1x_res" ]

  held_1x= held_1x_res= display_1x_unavailable=0
  STUB_DM_LINE="displaymode: 1920x1080 at 1x, 160 Hz, until pid 999 ends" \
    hold_1x_size "1920 1080"
  [ "$display_1x_unavailable" = 0 ]
  [ "$held_1x_res" = "1920x1080" ]

  # hold_1x skips switching when r_displayMode is windowed* even if r_fullscreen=1
  dm_cfg="$tmp/unit space/iw4_borderless.cfg"
  printf 'seta r_fullscreen "1"\nseta r_displayMode "windowed (no border)"\nseta r_mode "1920x1080"\n' > "$dm_cfg"
  held_1x= held_1x_res= display_1x_unavailable=0
  STUB_DM_LINE="displaymode: 1920x1080 at 1x, 160 Hz, until pid 999 ends" \
    hold_1x "$dm_cfg"
  [ -z "$held_1x" ]

  # --- 1C. mtld3d_unhidden_reason: r_noborder stale vs active, active_screen vs held_1x_res ---
  t=iw4 s_id= s_kind= m_mod=none mtld3d_active=1 HIDE_ON_CMDTAB=1 display_1x_unavailable=0
  dw=2560 dh=1440 held_1x_res=

  # Stale r_noborder "1" alongside r_fullscreen "1" / r_displayMode "fullscreen": NOT unhidden
  stale_cfg="$tmp/unit space/stale_noborder.cfg"
  printf 'seta r_fullscreen "1"\nseta r_displayMode "fullscreen"\nseta r_noborder "1"\nseta r_mode "2560x1440"\n' > "$stale_cfg"
  [ -z "$(mtld3d_unhidden_reason "$stale_cfg")" ]

  # Active r_noborder "1" with neither fullscreen cvar: IS detected
  nb_cfg="$tmp/unit space/only_noborder.cfg"
  printf 'seta r_noborder "1"\nseta r_mode "2560x1440"\n' > "$nb_cfg"
  [ "$(mtld3d_unhidden_reason "$nb_cfg")" = "r_noborder=1" ]

  # r_mode smaller than desktop when display stayed at 2560x1440: IS detected
  small_cfg="$tmp/unit space/small_mode.cfg"
  printf 'seta r_displayMode "fullscreen"\nseta r_mode "1920x1080"\n' > "$small_cfg"
  [ "$(mtld3d_unhidden_reason "$small_cfg")" = "r_mode=1920x1080<2560x1440" ]

  # Same r_mode when hold_1x_size actually switched active display to 1920x1080: NOT false-positive
  held_1x_res="1920x1080"
  [ -z "$(mtld3d_unhidden_reason "$small_cfg")" ]
  held_1x_res=

  # --- 1D. MTLD3D_EXTRA global replace of multiple integer + float present.maxFps entries ---
  t=t5 s_id= s_kind= m_mod=none mtld3d_active=1 HIDE_ON_CMDTAB=1 display_1x_unavailable=0
  dw=2560 dh=1440 held_1x_res= maxfps=160 MTLD3D_EXTRA="present.maxFps=160;present.maxFps = 144.5;present.maxFps=120.25"
  bo1_cfg="$tmp/unit space/bo1_extra.cfg"
  printf 'seta r_fullscreen "2"\nseta r_mode "2560x1440"\nseta r_vsync "1"\nseta com_maxfps "0"\n' > "$bo1_cfg"
  mtld3d_init_config
  mtld3d_apply_unpaced "$bo1_cfg" 2>"$tmp/unit-err.log"
  [[ "$mtld3d_cfg" != *"present.maxFps=160"* && "$mtld3d_cfg" != *"144.5"* && "$mtld3d_cfg" != *"120.25"* && "$mtld3d_cfg" != *"present.maxFps=0.5"* && "$mtld3d_cfg" != *"present.maxFps=0.25"* ]]
  [[ "$mtld3d_cfg" = *"present.maxFps=0;present.maxFps=0;present.maxFps=0"* || "$mtld3d_cfg" = *"present.maxFps=0"* ]]
  ! printf '%s' "$mtld3d_cfg" | grep -qE 'present\.maxFps[[:space:]]*=[[:space:]]*[^0;]'
  [ "$(cfg_get_cvar "$bo1_cfg" r_vsync)" = "0" ]
  [ "$(cfg_get_cvar "$bo1_cfg" com_maxfps)" = "0" ]
  grep -Fq 'Siliconium: mtld3d unpaced (r_fullscreen=2; r_vsync=0, com_maxfps=0)' "$tmp/unit-err.log"
  unset MTLD3D_EXTRA

  # --- 1E. BO1 60 / 120 / 160 / 0 Hz cap policy + stale r_vsync=1 when MAXFPS=0 ---
  for case_spec in "60:60" "120:120" "160:0" "0:0"; do
    fps=${case_spec%%:*} want=${case_spec#*:}
    maxfps=$fps HIDE_ON_CMDTAB=0
    printf 'seta r_fullscreen "1"\nseta r_mode "2560x1440"\nseta r_vsync "1"\nseta com_maxfps "85"\n' > "$bo1_cfg"
    mtld3d_init_config
    mtld3d_apply_unpaced "$bo1_cfg" 2>/dev/null
    [[ "$mtld3d_cfg" = *"present.maxFps=0"* ]]
    [ "$(cfg_get_cvar "$bo1_cfg" r_vsync)" = "0" ]
    [ "$(cfg_get_cvar "$bo1_cfg" com_maxfps)" = "$want" ]
  done
  HIDE_ON_CMDTAB=1

  # --- 1F. Steam / Own / CoD4X / iw3spmod / CoD2 / COD1Plus / Stock CoD1 GLDirect+mtld3d ---
  # steam_active_cfgs with missing active.txt / missing cfg: rc=0 under set -e and zero stderr
  empty_dir="$tmp/unit space/empty-steam"
  mkdir -p "$empty_dir"
  for missing_id in cod2 cod4 bo1 waw; do
    t=steam s_id=$missing_id s_part=sp m_mod=none
    steam_active_cfgs "$empty_dir" 2>"$tmp/active-err.log"
    [ ! -s "$tmp/active-err.log" ]
    [ "${#steam_cfgs[@]}" = 0 ]
  done

  # Fresh STEAM_SCREEN=0 steam:bo1 (cfg created with no r_fullscreen/r_mode) -> triggers STEAM_SCREEN=0
  t=steam s_id=bo1 s_part=sp s_api=d3d9 s_kind=iw s_exe=BlackOps.exe s_client= m_mod=none
  fresh_bo1="$tmp/unit space/fresh-steam-bo1"
  mkdir -p "$fresh_bo1"
  STEAM_SCREEN=0 HIDE_ON_CMDTAB=1 mtld3d_active=1 wmgl_active=0 dw=2560 dh=1440 hz=160 maxfps=160
  steam_args "$dw" "$dh" "$hz" 1
  steam_config "$fresh_bo1" "$dw" "$dh" "$hz" "$tmp/unit space/marks-fresh-bo1"
  steam_active_cfgs "$fresh_bo1"
  [ "${#steam_cfgs[@]}" = 1 ]
  [ "$(mtld3d_unhidden_reason "${steam_cfgs[@]}")" = "STEAM_SCREEN=0" ]
  mtld3d_init_config
  mtld3d_apply_unpaced "${steam_cfgs[@]}" 2>/dev/null
  [[ "$mtld3d_cfg" = *"present.maxFps=0"* ]]
  [ "$(cfg_get_cvar "$fresh_bo1/players/config.cfg" r_vsync)" = "0" ]
  [ "$(cfg_get_cvar "$fresh_bo1/players/config.cfg" com_maxfps)" = "0" ]

  # Explicit fullscreen + desktop r_mode under STEAM_SCREEN=0 -> stays paced (no false positive)
  printf 'seta r_fullscreen "1"\r\nseta r_mode "2560x1440"\r\nseta r_vsync "0"\r\n' > "$fresh_bo1/players/config.cfg"
  [ -z "$(mtld3d_unhidden_reason "$fresh_bo1/players/config.cfg")" ]

  # Missing-profile CoD2 under STEAM_SCREEN=0 -> triggers STEAM_SCREEN=0 and updates s_argv
  t=steam s_id=cod2 s_part=sp s_api=d3d9 s_kind=q3 s_exe=CoD2SP_s.exe s_client= m_mod=none
  STEAM_SCREEN=0 HIDE_ON_CMDTAB=1 mtld3d_active=1 dw=2560 dh=1440 hz=144 maxfps=144
  steam_args "$dw" "$dh" "$hz" 1
  steam_active_cfgs "$empty_dir"
  [ "${#steam_cfgs[@]}" = 0 ]
  [ "$(mtld3d_unhidden_reason)" = "STEAM_SCREEN=0" ]
  mtld3d_init_config
  mtld3d_apply_unpaced 2>/dev/null
  [[ "$mtld3d_cfg" = *"present.maxFps=0"* ]]
  [[ " ${s_argv[*]} " = *" +set r_swapInterval 0 "* && " ${s_argv[*]} " = *" +set com_maxfps 144 "* ]]

  # Steam BO1 with STEAM_SCREEN=0 + r_fullscreen "2" at 120 Hz & 160 Hz
  t=steam s_id=bo1 s_part=sp s_api=d3d9 s_kind=iw s_exe=BlackOps.exe s_client= m_mod=none
  sdir="$tmp/unit space/steam-bo1"
  mkdir -p "$sdir/players"
  for spec in "120:120" "160:0"; do
    fps=${spec%%:*} want=${spec#*:}
    rm -rf "$tmp/unit space/marks-bo1"
    printf 'seta r_fullscreen "2"\r\nseta r_mode "1920x1080"\r\nseta r_vsync "1"\r\n' > "$sdir/players/config.cfg"
    STEAM_SCREEN=0 HIDE_ON_CMDTAB=1 mtld3d_active=1 wmgl_active=0 dw=1920 dh=1080 hz=$fps maxfps=$fps
    steam_args "$dw" "$dh" "$hz" 1
    [[ " ${s_argv[*]} " != *" +set r_fullscreen 1 "* && " ${s_argv[*]} " != *" +set r_mode 1920x1080 "* ]]
    steam_config "$sdir" "$dw" "$dh" "$hz" "$tmp/unit space/marks-bo1"
    [ "$(cfg_get_cvar "$sdir/players/config.cfg" r_fullscreen)" = "2" ]
    mtld3d_init_config
    steam_active_cfgs "$sdir"
    mtld3d_apply_unpaced "${steam_cfgs[@]}" 2>/dev/null
    [[ "$mtld3d_cfg" = *"present.maxFps=0"* ]]
    [ "$(cfg_get_cvar "$sdir/players/config.cfg" r_vsync)" = "0" ]
    [ "$(cfg_get_cvar "$sdir/players/config.cfg" com_maxfps)" = "$want" ]
    [[ " ${s_argv[*]} " = *" +set r_vsync 0 "* && " ${s_argv[*]} " = *" +set com_maxfps $want "* ]]
  done
  unset STEAM_SCREEN

  # CoD4X: s_argv + config_mp.cfg + MTLD3D_CONFIG under HIDE_ON_CMDTAB=0
  t=steam s_id=cod4 s_part=mp s_api=d3d9 s_kind=iw s_exe=iw3mp.exe s_client=cod4x m_mod=none
  c4h="$tmp/unit space/cod4x-appdata"
  mkdir -p "$c4h/players/profiles/Hero"
  printf 'Hero\r\n' > "$c4h/players/profiles/active.txt"
  printf 'seta r_fullscreen "1"\r\nseta r_mode "2560x1440"\r\nseta r_vsync "1"\r\n' > "$c4h/players/profiles/Hero/config_mp.cfg"
  HIDE_ON_CMDTAB=0 mtld3d_active=1 dw=2560 dh=1440 hz=160 maxfps=160
  steam_args "$dw" "$dh" "$hz" 0
  steam_config "$c4h" "$dw" "$dh" "$hz" "$tmp/unit space/marks-c4x"
  mtld3d_init_config
  steam_active_cfgs "$c4h"
  mtld3d_apply_unpaced "${steam_cfgs[@]}" 2>/dev/null
  [[ "$mtld3d_cfg" = *"present.maxFps=0"* ]]
  [ "$(cfg_get_cvar "$c4h/players/profiles/Hero/config_mp.cfg" r_vsync)" = "0" ]
  [ "$(cfg_get_cvar "$c4h/players/profiles/Hero/config_mp.cfg" com_maxfps)" = "160" ]
  [[ " ${s_argv[*]} " = *" +set com_maxfps 160 "* && " ${s_argv[*]} " = *" +set r_vsync 0 "* ]]
  [[ " ${s_argv[*]} " != *" +set com_maxfps 0 "* ]]

  # Steam CoD4 + iw3spmod: updates BOTH config.cfg and iw3sp_mod_config.cfg
  t=steam s_id=cod4 s_part=sp s_api=d3d9 s_kind=iw s_exe=iw3sp_mod.exe s_client= m_mod=iw3spmod
  c4d="$tmp/unit space/cod4-iw3"
  mkdir -p "$c4d/players/profiles/Player"
  printf 'Player\n' > "$c4d/players/profiles/active.txt"
  printf 'seta r_fullscreen "1"\r\nseta r_mode "1920x1080"\r\nseta r_vsync "1"\r\nseta com_maxfps "0"\r\n' > "$c4d/players/profiles/Player/config.cfg"
  printf 'seta r_fullscreen "1"\r\nseta r_mode "1920x1080"\r\nseta r_vsync "1"\r\nseta com_maxfps "0"\r\n' > "$c4d/players/profiles/Player/iw3sp_mod_config.cfg"
  HIDE_ON_CMDTAB=0 mtld3d_active=1 dw=1920 dh=1080 hz=144 maxfps=144
  steam_args "$dw" "$dh" "$hz" 0
  mtld3d_init_config
  steam_active_cfgs "$c4d"
  [ "${#steam_cfgs[@]}" = 2 ]
  mtld3d_apply_unpaced "${steam_cfgs[@]}" 2>/dev/null
  [ "$(cfg_get_cvar "$c4d/players/profiles/Player/config.cfg" com_maxfps)" = "144" ]
  [ "$(cfg_get_cvar "$c4d/players/profiles/Player/iw3sp_mod_config.cfg" com_maxfps)" = "144" ]
  [ "$(cfg_get_cvar "$c4d/players/profiles/Player/iw3sp_mod_config.cfg" r_vsync)" = "0" ]

  # Steam/Own CoD2: r_swapInterval 0 (NOT r_vsync) in both cfg and s_argv
  t=steam s_id=cod2 s_part=sp s_api=d3d9 s_kind=q3 s_exe=CoD2SP_s.exe s_client= m_mod=none
  c2d="$tmp/unit space/cod2"
  mkdir -p "$c2d/main/players/Soldiers"
  printf 'Soldiers\r\n' > "$c2d/main/players/active.txt"
  printf 'seta r_fullscreen "1"\r\nseta r_mode "1920x1080"\r\nseta r_swapInterval "1"\r\nseta com_maxfps "0"\r\n' > "$c2d/main/players/Soldiers/config.cfg"
  HIDE_ON_CMDTAB=0 mtld3d_active=1 dw=1920 dh=1080 hz=144 maxfps=144
  steam_args "$dw" "$dh" "$hz" 0
  mtld3d_init_config
  steam_active_cfgs "$c2d"
  mtld3d_apply_unpaced "${steam_cfgs[@]}" 2>/dev/null
  [[ "$mtld3d_cfg" = *"present.maxFps=0"* ]]
  [ "$(cfg_get_cvar "$c2d/main/players/Soldiers/config.cfg" r_swapInterval)" = "0" ]
  [ -z "$(cfg_get_cvar "$c2d/main/players/Soldiers/config.cfg" r_vsync)" ]
  [ "$(cfg_get_cvar "$c2d/main/players/Soldiers/config.cfg" com_maxfps)" = "144" ]
  [[ " ${s_argv[*]} " = *" +set r_swapInterval 0 "* && " ${s_argv[*]} " = *" +set com_maxfps 144 "* ]]
  [[ " ${s_argv[*]} " != *" +set r_vsync "* ]]

  # COD1Plus on GLDirect+mtld3d: com_maxfps MUST remain untouched (43..250 QPC cap)
  t=steam s_id=cod1 s_part=mp s_api=gl s_kind=q3 s_exe=CoDMP.exe s_client= m_mod=cod1plus
  c1d="$tmp/unit space/cod1plus"
  mkdir -p "$c1d/Main"
  printf 'seta r_fullscreen "1"\r\nseta r_mode "-1"\r\nseta r_customwidth "1280"\r\nseta r_customheight "720"\r\nseta r_swapInterval "1"\r\nseta com_maxfps "250"\r\n' > "$c1d/Main/config_mp.cfg"
  HIDE_ON_CMDTAB=0 mtld3d_active=1 wmgl_active=0 dw=2560 dh=1440 hz=144 maxfps=144
  steam_args "$dw" "$dh" "$hz" 0
  mtld3d_init_config
  steam_active_cfgs "$c1d"
  mtld3d_apply_unpaced "${steam_cfgs[@]}" 2>/dev/null
  [[ "$mtld3d_cfg" = *"present.maxFps=0"* ]]
  [ "$(cfg_get_cvar "$c1d/Main/config_mp.cfg" r_swapInterval)" = "0" ]
  [ "$(cfg_get_cvar "$c1d/Main/config_mp.cfg" com_maxfps)" = "250" ]
  [[ " ${s_argv[*]} " = *" +set com_maxfps 144 "* ]]

  # Stock CoD1 on GLDirect+mtld3d with Q3_RES < desktop: detects custom res < screen
  t=steam s_id=cod1 s_part=sp s_api=gl s_kind=q3 s_exe=CoDSP.exe s_client= m_mod=none
  c1s="$tmp/unit space/cod1-stock"
  mkdir -p "$c1s/Main"
  Q3_RES=1280x720 HIDE_ON_CMDTAB=1 mtld3d_active=1 wmgl_active=0 dw=2560 dh=1440 hz=144 maxfps=144
  steam_args "$dw" "$dh" "$hz" 1
  steam_config "$c1s" "$dw" "$dh" "$hz" "$tmp/unit space/marks-c1s"
  mtld3d_init_config
  steam_active_cfgs "$c1s"
  [ "$(mtld3d_unhidden_reason "${steam_cfgs[@]}")" = "r_mode=1280x720<2560x1440" ]
  mtld3d_apply_unpaced "${steam_cfgs[@]}" 2>/dev/null
  [[ "$mtld3d_cfg" = *"present.maxFps=0"* ]]
  [ "$(cfg_get_cvar "$c1s/Main/config.cfg" r_swapInterval)" = "0" ]
  [ "$(cfg_get_cvar "$c1s/Main/config.cfg" com_maxfps)" = "144" ]
  [[ " ${s_argv[*]} " = *" +set com_maxfps 144 "* ]]
  unset Q3_RES

  # Negative isolation: WineMetalGL (mtld3d_active=0), DXVK (mtld3d_active=0), DXMT (mtld3d_active=0)
  for neg_case in "wmgl:steam:cod1:gl" "dxvk:t5::" "dxmt:t6::"; do
    IFS=: read -r label nt nid napi <<< "$neg_case"
    t=$nt s_id=$nid s_api=$napi mtld3d_active=0 HIDE_ON_CMDTAB=0 mtld3d_cfg="UNCHANGED"
    : > "$tmp/unit-env.log"
    printf 'seta r_fullscreen "0"\nseta r_vsync "1"\nseta com_maxfps "99"\n' > "$bo1_cfg"
    mtld3d_apply_unpaced "$bo1_cfg" 2>/dev/null
    [ "$mtld3d_cfg" = "UNCHANGED" ]
    [ ! -s "$tmp/unit-env.log" ]
    [ "$(cfg_get_cvar "$bo1_cfg" r_vsync)" = "1" ]
    [ "$(cfg_get_cvar "$bo1_cfg" com_maxfps)" = "99" ]
  done
)
echo "Part 1 (unit helpers, cvars, Steam/Own/CoD4X/iw3spmod/CoD2/COD1Plus, negative isolation) passed"

# ==============================================================================
# PART 2: End-to-end sandboxed kit/launch.sh runs in SIL_HOME="$tmp/testing space"
# ==============================================================================
sb="$tmp/testing space"
sb_kit="$sb/kit"
sb_bin="$sb/bin"
export SIL_HOME="$sb/home"
mkdir -p "$sb_kit" "$sb_bin" "$SIL_HOME/logs" "$SIL_HOME/cache"

cp "$sourceKit/launch.sh" "$sb_kit/launch.sh"
cp -R "$sourceKit/tools" "$sb_kit/tools"
# Lightweight stub payload tree (avoids copying multi-MB binaries while exercising real paths).
mkdir -p "$sb_kit/payload/mtld3d/x86_64-unix" \
         "$sb_kit/payload/mtld3d/i386-windows" \
         "$sb_kit/payload/mtld3d/x86_64-windows" \
         "$sb_kit/payload/mtld3d/prefix-markers/syswow64" \
         "$sb_kit/payload/mtld3d/prefix-markers/system32" \
         "$sb_kit/payload/dxmt/x86_64-unix" \
         "$sb_kit/payload/dxmt/x86_64-windows" \
         "$sb_kit/payload/dxmt/i386-windows" \
         "$sb_kit/payload/steam/cod1-wmgl" \
         "$sb_kit/payload/steam/cod1-gl" \
         "$sb_kit/payload/bo2" \
         "$sb_kit/payload/iw6"
printf 'mtld3d-so'  > "$sb_kit/payload/mtld3d/x86_64-unix/mtld3d.so"
printf 'd3d9-32'    > "$sb_kit/payload/mtld3d/i386-windows/d3d9.dll"
printf 'mtld3d-32'  > "$sb_kit/payload/mtld3d/i386-windows/mtld3d.dll"
printf 'd3d9-64'    > "$sb_kit/payload/mtld3d/x86_64-windows/d3d9.dll"
printf 'mtld3d-64'  > "$sb_kit/payload/mtld3d/x86_64-windows/mtld3d.dll"
printf 'marker-32'  > "$sb_kit/payload/mtld3d/prefix-markers/syswow64/mtld3d.dll"
printf 'marker-64'  > "$sb_kit/payload/mtld3d/prefix-markers/system32/mtld3d.dll"
printf 'wm-so'      > "$sb_kit/payload/dxmt/x86_64-unix/winemetal.so"
printf 'wm-64'      > "$sb_kit/payload/dxmt/x86_64-windows/winemetal.dll"
printf 'd11-64'     > "$sb_kit/payload/dxmt/x86_64-windows/d3d11.dll"
printf 'wm-32'      > "$sb_kit/payload/dxmt/i386-windows/winemetal.dll"
printf 'd11-32'     > "$sb_kit/payload/dxmt/i386-windows/d3d11.dll"
printf 'wmgl-dy'    > "$sb_kit/payload/steam/cod1-wmgl/libwinemetalgl.dylib"
printf 'wmgl-so'    > "$sb_kit/payload/steam/cod1-wmgl/winemetalgl.so"
printf 'wmgl-dll'   > "$sb_kit/payload/steam/cod1-wmgl/winemetalgl.dll"
printf 'wmgl-gl'    > "$sb_kit/payload/steam/cod1-wmgl/opengl32.dll"
printf 'bo2-chp'    > "$sb_kit/payload/bo2/hardware.chp"

# Hermetic host command stubs (never touch real processes, macOS defaults, or codesign).
cat > "$sb_bin/curl" <<'STUB'
#!/bin/bash
exit 1
STUB
cat > "$sb_bin/defaults" <<'STUB'
#!/bin/bash
exit 0
STUB
cat > "$sb_bin/codesign" <<'STUB'
#!/bin/bash
exit 0
STUB
cat > "$sb_bin/xattr" <<'STUB'
#!/bin/bash
exit 1
STUB
cat > "$sb_bin/pkill" <<'STUB'
#!/bin/bash
exit 0
STUB
cat > "$sb_bin/pgrep" <<'STUB'
#!/bin/bash
exit 1
STUB
cat > "$sb_bin/sleep" <<'STUB'
#!/bin/bash
/bin/sleep 0.02
STUB
cat > "$sb_bin/sw_vers" <<'STUB'
#!/bin/bash
printf '15.8.3\n'
STUB
cat > "$sb_bin/ps" <<'STUB'
#!/bin/bash
# For t=steam game_pids() startup detection: report active once, then exited.
if [ "${1:-}" = "-axo" ] && [ -n "${STUB_STEAM_EXE:-}" ]; then
  cnt=0
  [ -f "$SIL_HOME/stub-ps-count" ] && cnt=$(cat "$SIL_HOME/stub-ps-count")
  cnt=$((cnt + 1))
  printf '%s' "$cnt" > "$SIL_HOME/stub-ps-count"
  if [ "$cnt" -le 2 ]; then
    printf '42424 %s\n' "$STUB_STEAM_EXE"
  fi
  exit 0
fi
if [ "${1:-}" = "-o" ] && [ "${2:-}" = "%cpu=" ]; then
  printf '85.0\n'
  exit 0
fi
if [ "${1:-}" = "-o" ] && [ "${2:-}" = "comm=" ]; then
  printf '%s\n' "${STUB_STEAM_EXE:-}"
  exit 0
fi
exit 0
STUB
chmod 700 "$sb_bin/"*

# Controllable displaymode stub.
cat > "$sb_kit/tools/displaymode" <<'STUB'
#!/bin/bash
w=${STUB_DW:-2560}
h=${STUB_DH:-1440}
hz=${STUB_HZ:-160}
kind=${STUB_PLAN_KIND:-kept}
case "${1:-}" in
  restore|restore-gamma) exit 0 ;;
  current) printf '%s %s %s\n' "$w" "$h" "$hz" ;;
  name) printf 'Stub Display\n' ;;
  plan-full) printf '%s %s %s %s %s %s %s\n' "$w" "$h" "$hz" "$w" "$h" "$hz" "$kind" ;;
  *)
    case "${STUB_HOLD_RESULT:-kept}" in
      fail)   printf 'displaymode: could not switch mode (forSession err=-10004)\n' ;;
      none)   printf 'displaymode: no 1x %sx%s mode; watching pid %s\n' "$1" "$2" "${3:-0}" ;;
      switch) printf 'displaymode: %sx%s at 1x, %s Hz, until pid %s ends\n' "$1" "$2" "$hz" "${3:-0}" ;;
      *)      printf "displaymode: kept the desktop's %sx%s mode (HiDPI at %sx%s, %s Hz); watching pid %s\n" "$1" "$2" "$1" "$2" "$hz" "${3:-0}" ;;
    esac ;;
esac
STUB
chmod 700 "$sb_kit/tools/displaymode"

# Minimal stub Wine engine in SIL_HOME/engine (matches install_own_winemetal & prepare_mtld3d_engine).
eng="$SIL_HOME/engine"
mkdir -p "$eng/bin" "$eng/lib/wine/x86_64-unix" "$eng/lib/wine/x86_64-windows" "$eng/lib/wine/i386-windows"
printf '1.5.8\n' > "$eng/siliconium.version"
cp "$sb_kit/payload/dxmt/x86_64-unix/winemetal.so"     "$eng/lib/wine/x86_64-unix/winemetal.so"
cp "$sb_kit/payload/dxmt/x86_64-windows/winemetal.dll" "$eng/lib/wine/x86_64-windows/winemetal.dll"
cp "$sb_kit/payload/dxmt/x86_64-windows/d3d11.dll"     "$eng/lib/wine/x86_64-windows/d3d11.dll"
cp "$sb_kit/payload/dxmt/i386-windows/winemetal.dll"   "$eng/lib/wine/i386-windows/winemetal.dll"
cp "$sb_kit/payload/dxmt/i386-windows/d3d11.dll"       "$eng/lib/wine/i386-windows/d3d11.dll"
touch "$eng/lib/wine/x86_64-unix/"{winemac.so,winecoreaudio.so,ntdll.so,winebus.so} \
      "$eng/lib/wine/i386-windows/"{xinput1_3.dll,dsound.dll,d3d9.dll} \
      "$eng/lib/wine/x86_64-windows/winebus.sys"

cat > "$eng/bin/wineserver" <<'STUB'
#!/bin/bash
exit 0
STUB
cat > "$eng/lib/wine/x86_64-unix/wine" <<'STUB'
#!/bin/bash
case "${1:-}" in
  regedit|wineboot|cmd) exit 0 ;;
esac
{
  printf 'CX_ROOT=%s\n' "${CX_ROOT:-}"
  printf 'MTLD3D_CONFIG=%s\n' "${MTLD3D_CONFIG:-}"
  printf 'DXMT_CONFIG=%s\n' "${DXMT_CONFIG:-}"
  printf 'SIL_HIDE_ON_DEACTIVATE=%s\n' "${SIL_HIDE_ON_DEACTIVATE:-}"
  printf 'ARGV=%s\n' "$*"
} > "$SIL_HOME/wine-last.env"
exit 0
STUB
chmod 700 "$eng/bin/wineserver" "$eng/lib/wine/x86_64-unix/wine"

# Seed Plutonium & Steam prefixes with minimal valid user.reg / system.reg.
seed_prefix() {
  local pfx=$1
  mkdir -p "$pfx/drive_c/windows/system32" "$pfx/drive_c/windows/syswow64" \
           "$pfx/drive_c/users/crossover/AppData/Local/Plutonium/bin" \
           "$pfx/drive_c/users/crossover/AppData/Local/Plutonium/storage"
  printf 'WINE REGISTRY Version 2\n\n[Software\\\\Wine]\n' > "$pfx/system.reg"
  printf 'WINE REGISTRY Version 2\n\n[Environment]\n' > "$pfx/user.reg"
}
seed_prefix "$SIL_HOME/prefix"
seed_prefix "$SIL_HOME/prefix-steam"
touch "$SIL_HOME/prefix/drive_c/users/crossover/AppData/Local/Plutonium/bin/plutonium-bootstrapper-win32.exe" \
      "$SIL_HOME/prefix/drive_c/users/crossover/AppData/Local/Plutonium/bin/plutonium-launcher-win32.exe"
printf '{"token":"fixture"}\n' > "$SIL_HOME/prefix/drive_c/users/crossover/AppData/Local/Plutonium/config.json"

# Seed synthetic game folders.
for g in bo1 waw iw5 iw4 bo2 steam-bo1 own-mw2 own-cod1; do
  mkdir -p "$sb/games/$g/main" "$sb/games/$g/zone" "$sb/games/$g/players"
done
touch "$sb/games/bo1/zone/common.ff" "$sb/games/waw/zone/common.ff" \
      "$sb/games/iw5/main/iw_00.iwd" "$sb/games/iw5/mss32.dll" "$sb/games/iw4/iw4x.exe" \
      "$sb/games/bo2/zone/common.ff" "$sb/games/steam-bo1/BlackOps.exe" \
      "$sb/games/own-cod1/CoDSP.exe"
# Minimal PE32 header for 32-bit retail Own MW2 so own:mw2 detects s_api=d3d9 -> mtld3d.
/usr/bin/python3 -I - "$sb/games/own-mw2/iw4sp.exe" <<'PY'
import struct, sys
b = bytearray(256)
b[0:2] = b"MZ"
struct.pack_into("<I", b, 60, 128)
struct.pack_into("<IHH", b, 128, 0x4550, 0x014C, 1)
struct.pack_into("<H", b, 152, 0x010B)
open(sys.argv[1], "wb").write(b)
PY

# Helper to query user.reg value & wine-last.env cleanly.
reg_has() { LC_ALL=C grep -Fq "$2" "$1/user.reg"; }
env_val() { sed -n "s/^$1=//p" "$SIL_HOME/wine-last.env"; }
run_launch() {
  rm -f "$SIL_HOME/wine-last.env" "$SIL_HOME/stub-ps-count" "$SIL_HOME/stub-steam-exe"
  if ! PATH="$sb_bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    GAME_MODE=0 X87=0 BO1_XAUDIO=0 WAW_XAUDIO=0 BO2_XAUDIO=0 RUMBLE_FIX=0 DSOUND_SSE=0 \
    /bin/bash "$sb_kit/launch.sh" "$@" >"$sb/run.out" 2>"$sb/run.err"; then
    echo "run_launch $* failed:" >&2
    cat "$sb/run.out" "$sb/run.err" >&2
    return 1
  fi
}

plut="$SIL_HOME/prefix/drive_c/users/crossover/AppData/Local/Plutonium/storage"

# --- 2A. Plutonium BO1 (t5): fullscreen paced vs borderless 160 Hz vs borderless 120 Hz vs HIDE_ON_CMDTAB=0 + MAXFPS=0 + stale r_vsync=1 ---
mkdir -p "$plut/t5/players"
: > "$plut/t5/players/.sil-defaults-config.cfg"
: > "$plut/t5/players/.sil-defaults-config_mp.cfg"
printf 'BO1_DIR=%s\nWAW_DIR=%s\nIW5_DIR=%s\nIW4_DIR=%s\nBO2_DIR=%s\nOWN_MW2_DIR=%s\nOWN_COD1_DIR=%s\n' \
  "$sb/games/bo1" "$sb/games/waw" "$sb/games/iw5" "$sb/games/iw4" "$sb/games/bo2" "$sb/games/own-mw2" "$sb/games/own-cod1" \
  > "$SIL_HOME/settings.conf"

# BO1 standard fullscreen 160 Hz: stays paced
printf 'seta r_fullscreen "1"\nseta r_mode "2560x1440"\nseta r_vsync "1"\nseta com_maxfps "85"\n' > "$plut/t5/players/config.cfg"
STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch bo1 zombies Tester --lan
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=160"* ]]
reg_has "$SIL_HOME/prefix" 'present.maxFps=160'
grep -q '^seta com_maxfps "0"$' "$plut/t5/players/config.cfg"
! grep -q 'mtld3d unpaced' "$sb/run.err"

# BO1 borderless (r_fullscreen "2") at 160 Hz: unpaced + com_maxfps "0" (preserves >120 Hz)
printf 'seta r_fullscreen "2"\nseta r_mode "2560x1440"\nseta r_vsync "1"\nseta com_maxfps "85"\n' > "$plut/t5/players/config.cfg"
STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch bo1 zombies Tester --lan
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=0"* && "$(env_val MTLD3D_CONFIG)" != *"present.maxFps=160"* ]]
reg_has "$SIL_HOME/prefix" 'present.maxFps=0'
grep -q '^seta r_vsync "0"$' "$plut/t5/players/config.cfg"
grep -q '^seta com_maxfps "0"$' "$plut/t5/players/config.cfg"
grep -q 'Siliconium: mtld3d unpaced (r_fullscreen=2; r_vsync=0, com_maxfps=0)' "$sb/run.err"

# BO1 borderless (r_fullscreen "2") at 120 Hz: unpaced + com_maxfps "120"
printf 'seta r_fullscreen "2"\nseta r_mode "1920x1080"\nseta r_vsync "1"\n' > "$plut/t5/players/config.cfg"
STUB_DW=1920 STUB_DH=1080 STUB_HZ=120 run_launch bo1 zombies Tester --lan
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=0"* ]]
grep -q '^seta r_vsync "0"$' "$plut/t5/players/config.cfg"
grep -q '^seta com_maxfps "120"$' "$plut/t5/players/config.cfg"

# BO1 fullscreen + HIDE_ON_CMDTAB=0 + MAXFPS=0 + stale r_vsync "1": forces r_vsync "0"
printf 'seta r_fullscreen "1"\nseta r_mode "2560x1440"\nseta r_vsync "1"\n' > "$plut/t5/players/config.cfg"
STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 HIDE_ON_CMDTAB=0 MAXFPS=0 run_launch bo1 zombies Tester --lan
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=0"* ]]
grep -q '^seta r_vsync "0"$' "$plut/t5/players/config.cfg"
grep -q '^seta com_maxfps "0"$' "$plut/t5/players/config.cfg"

# BO1 online mode: inspects and syncs BOTH config.cfg and config_mp.cfg
printf 'seta r_fullscreen "1"\nseta r_mode "1920x1080"\nseta r_vsync "1"\n' > "$plut/t5/players/config.cfg"
printf 'seta r_fullscreen "2"\nseta r_mode "1920x1080"\nseta r_vsync "1"\n' > "$plut/t5/players/config_mp.cfg"
STUB_DW=1920 STUB_DH=1080 STUB_HZ=120 run_launch bo1 online
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=0"* ]]
grep -q '^seta r_vsync "0"$' "$plut/t5/players/config.cfg"
grep -q '^seta com_maxfps "120"$' "$plut/t5/players/config.cfg"
grep -q '^seta r_vsync "0"$' "$plut/t5/players/config_mp.cfg"
grep -q '^seta com_maxfps "120"$' "$plut/t5/players/config_mp.cfg"

# --- 2B. Plutonium WaW (t4): multi-profile detection & full sync at 120 Hz and 160 Hz ---
mkdir -p "$plut/t4/players/profiles/\$\$\$" "$plut/t4/players/profiles/OnlineUser"
for pdir in "$plut/t4/players" "$plut/t4/players/profiles/\$\$\$" "$plut/t4/players/profiles/OnlineUser"; do
  : > "$pdir/.sil-defaults-config.cfg"
  : > "$pdir/.sil-perf-waw-v1-config.cfg"
  : > "$pdir/.sil-defaults-config_mp.cfg"
  : > "$pdir/.sil-perf-waw-v1-config_mp.cfg"
  printf 'seta r_fullscreen "1"\nseta r_mode "1920x1080"\nseta r_vsync "1"\n' > "$pdir/config.cfg"
  printf 'seta r_fullscreen "1"\nseta r_mode "1920x1080"\nseta r_vsync "1"\n' > "$pdir/config_mp.cfg"
done
# Make ONLY the online profile borderless (r_fullscreen "2") while $$$ stays fullscreen:
printf 'seta r_fullscreen "2"\nseta r_mode "1920x1080"\nseta r_vsync "1"\n' > "$plut/t4/players/profiles/OnlineUser/config.cfg"
STUB_DW=1920 STUB_DH=1080 STUB_HZ=120 run_launch waw zombies Tester --lan
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=0"* ]]
for pdir in "$plut/t4/players" "$plut/t4/players/profiles/\$\$\$" "$plut/t4/players/profiles/OnlineUser"; do
  grep -q '^seta r_vsync "0"$' "$pdir/config.cfg"
  grep -q '^seta com_maxfps "120"$' "$pdir/config.cfg"
done
# At 160 Hz, all WaW profiles get com_maxfps "0" (not capped at 120):
STUB_DW=1920 STUB_DH=1080 STUB_HZ=160 run_launch waw zombies Tester --lan
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=0"* ]]
for pdir in "$plut/t4/players" "$plut/t4/players/profiles/\$\$\$" "$plut/t4/players/profiles/OnlineUser"; do
  grep -q '^seta com_maxfps "0"$' "$pdir/config.cfg"
done
# WaW online mode: detects borderless config_mp.cfg and syncs BOTH config.cfg & config_mp.cfg across all profiles
for pdir in "$plut/t4/players" "$plut/t4/players/profiles/\$\$\$" "$plut/t4/players/profiles/OnlineUser"; do
  printf 'seta r_fullscreen "1"\nseta r_mode "1920x1080"\nseta r_vsync "1"\n' > "$pdir/config.cfg"
  printf 'seta r_fullscreen "1"\nseta r_mode "1920x1080"\nseta r_vsync "1"\n' > "$pdir/config_mp.cfg"
done
printf 'seta r_fullscreen "2"\nseta r_mode "1920x1080"\nseta r_vsync "1"\n' > "$plut/t4/players/profiles/OnlineUser/config_mp.cfg"
STUB_DW=1920 STUB_DH=1080 STUB_HZ=120 run_launch waw online
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=0"* ]]
for pdir in "$plut/t4/players" "$plut/t4/players/profiles/\$\$\$" "$plut/t4/players/profiles/OnlineUser"; do
  grep -q '^seta r_vsync "0"$' "$pdir/config.cfg"
  grep -q '^seta com_maxfps "120"$' "$pdir/config.cfg"
  grep -q '^seta r_vsync "0"$' "$pdir/config_mp.cfg"
  grep -q '^seta com_maxfps "120"$' "$pdir/config_mp.cfg"
done
# WaW WAW_SCREEN=0 with CRLF r_mode passes clean args to displaymode (no trailing CR)
printf 'seta r_fullscreen "1"\r\nseta r_mode "1920x1080"\r\nseta r_vsync "0"\r\n' > "$plut/t4/players/profiles/\$\$\$/config.cfg"
printf 'seta r_fullscreen "1"\r\nseta r_mode "1920x1080"\r\nseta r_vsync "0"\r\n' > "$plut/t4/players/profiles/OnlineUser/config.cfg"
printf 'seta r_fullscreen "1"\r\nseta r_mode "1920x1080"\r\nseta r_vsync "0"\r\n' > "$plut/t4/players/config.cfg"
STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 STUB_HOLD_RESULT=switch WAW_SCREEN=0 run_launch waw zombies Tester --lan
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=160"* ]]
! grep -q 'mtld3d unpaced' "$sb/run.err"

# --- 2C. Plutonium IW5 (iw5): fullscreen paced vs borderless 160 Hz vs IW5_SCREEN=0 smaller res ---
mkdir -p "$plut/iw5/players"
: > "$plut/iw5/players/.sil-defaults-config_mp.cfg"
printf 'seta r_displayMode "fullscreen"\nseta r_mode "2560x1440"\nseta r_vsync "1"\n' > "$plut/iw5/players/config_mp.cfg"
STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch iw5 mp Tester --lan
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=160"* ]]
grep -q '^seta com_maxfps "0"$' "$plut/iw5/players/config_mp.cfg"

printf 'seta r_displayMode "windowed (no border)"\nseta r_mode "2560x1440"\nseta r_vsync "1"\n' > "$plut/iw5/players/config_mp.cfg"
STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch iw5 mp Tester --lan
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=0"* ]]
grep -q '^seta r_vsync "0"$' "$plut/iw5/players/config_mp.cfg"
grep -q '^seta com_maxfps "160"$' "$plut/iw5/players/config_mp.cfg"

printf 'seta r_displayMode "fullscreen"\nseta r_mode "1280x720"\nseta r_vsync "1"\n' > "$plut/iw5/players/config_mp.cfg"
STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 IW5_SCREEN=0 DISPLAY_MODE=0 run_launch iw5 mp Tester --lan
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=0"* ]]
grep -q '^seta com_maxfps "160"$' "$plut/iw5/players/config_mp.cfg"
grep -q 'r_mode=1280x720<2560x1440' "$sb/run.err"

# --- 2D. IW4X (iw4): display_1x_unavailable via "could not switch mode (detail)" ---
: > "$sb/games/iw4/players/.sil-defaults-iw4x_config.cfg"
printf 'seta r_fullscreen "1"\nseta r_displayMode "fullscreen"\nseta r_noborder "0"\nseta r_mode "2560x1440"\nseta r_vsync "1"\n' > "$sb/games/iw4/players/iw4x_config.cfg"
STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 STUB_HOLD_RESULT=fail run_launch iw4 play
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=0"* ]]
grep -q '^seta r_fullscreen "0"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta r_noborder "1"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta r_vsync "0"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta com_maxfps "160"$' "$sb/games/iw4/players/iw4x_config.cfg"

# --- 2E. Steam/Own pipeline: Own MW2 with r_displayMode "windowed" + per-game STEAM_BO1_HIDE_ON_CMDTAB=0 ---
printf 'seta r_fullscreen "1"\r\nseta r_displayMode "windowed"\r\nseta r_mode "2560x1440"\r\nseta r_vsync "1"\r\n' > "$sb/games/own-mw2/players/config.cfg"
STUB_STEAM_EXE=iw4sp.exe STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch own mw2-sp
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=0"* ]]
reg_has "$SIL_HOME/prefix-steam" 'present.maxFps=0'
grep -q '^seta r_vsync "0"' "$sb/games/own-mw2/players/config.cfg"
grep -q '^seta com_maxfps "160"' "$sb/games/own-mw2/players/config.cfg"
[[ "$(env_val ARGV)" = *"+set com_maxfps 160"* && "$(env_val ARGV)" = *"+set r_vsync 0"* ]]

# Per-game STEAM_BO1_HIDE_ON_CMDTAB=0 via settings.conf (Steam BO1 via steam.sh stub)
cat > "$sb_kit/steam.sh" <<STUB
#!/bin/bash
case "\${1:-}" in
  gamedir) printf '%s\n' "$sb/games/steam-bo1" ;;
  *) exit 0 ;;
esac
STUB
chmod 700 "$sb_kit/steam.sh"
printf '\nsteam_ready() { return 0; }\n' >> "$sb_kit/tools/steam-session.sh"
printf 'STEAM_BO1_HIDE_ON_CMDTAB=0\n' >> "$SIL_HOME/settings.conf"
printf 'seta r_fullscreen "1"\r\nseta r_mode "2560x1440"\r\nseta r_vsync "1"\r\n' > "$sb/games/steam-bo1/players/config.cfg"
STUB_STEAM_EXE=BlackOps.exe STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 run_launch steam bo1-sp
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=0"* ]]
reg_has "$SIL_HOME/prefix-steam" 'present.maxFps=0'
grep -q '^seta r_vsync "0"' "$sb/games/steam-bo1/players/config.cfg"
grep -q '^seta com_maxfps "0"' "$sb/games/steam-bo1/players/config.cfg"
[[ "$(env_val ARGV)" = *"+set com_maxfps 0"* && "$(env_val ARGV)" = *"+set r_vsync 0"* ]]

# --- 2F. Negative end-to-end isolation: DXMT (BO2) & DXVK (D3D9_MTLD3D=0) ---
mkdir -p "$plut/t6/players"
: > "$plut/t6/players/.sil-defaults-plutonium_zm.cfg"
printf 'seta r_fullscreen "2"\nseta r_mode "2560x1440"\n' > "$plut/t6/players/plutonium_zm.cfg"
STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 HIDE_ON_CMDTAB=0 run_launch bo2 zombies Tester --lan
[ -z "$(env_val MTLD3D_CONFIG)" ]
[[ "$(env_val DXMT_CONFIG)" = *"d3d11.presentSyncMode=1"* ]]
! reg_has "$SIL_HOME/prefix" '"MTLD3D_CONFIG"='

# DXVK fallback (D3D9_MTLD3D=0) on BO1: clears MTLD3D_CONFIG and does NOT emit mtld3d unpaced
printf 'seta r_fullscreen "2"\nseta r_mode "2560x1440"\n' > "$plut/t5/players/config.cfg"
STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 D3D9_MTLD3D=0 run_launch bo1 zombies Tester --lan
[ -z "$(env_val MTLD3D_CONFIG)" ]
! reg_has "$SIL_HOME/prefix" '"MTLD3D_CONFIG"='
! grep -q 'mtld3d unpaced' "$sb/run.err"

# WineMetalGL (default Own CoD1): clears MTLD3D_CONFIG and does NOT emit mtld3d unpaced
mkdir -p "$sb/games/own-cod1/Main"
printf 'seta r_fullscreen "0"\r\nseta r_mode "-1"\r\n' > "$sb/games/own-cod1/Main/config.cfg"
STUB_STEAM_EXE=CoDSP.exe STUB_DW=2560 STUB_DH=1440 STUB_HZ=160 HIDE_ON_CMDTAB=0 run_launch own cod1-sp
[ -z "$(env_val MTLD3D_CONFIG)" ]
! reg_has "$SIL_HOME/prefix-steam" '"MTLD3D_CONFIG"='
! grep -q 'mtld3d unpaced' "$sb/run.err"

# CoD1 GLDirect+mtld3d fallback (COD1_WINEMETALGL=0 + COD1_GLDIRECT=1): initializes MTLD3D_CONFIG and applies unpaced
mkdir -p "$sb/games/own-cod1/redist"
printf 'gld-gl' > "$sb_kit/payload/steam/cod1-gl/opengl32.dll"
printf 'gld-ini' > "$sb_kit/payload/steam/cod1-gl/gldirect.ini"
printf 'dx9' > "$SIL_HOME/prefix-steam/drive_c/windows/syswow64/d3dx9_43.dll"
printf 'dxc' > "$SIL_HOME/prefix-steam/drive_c/windows/syswow64/d3dcompiler_43.dll"
printf 'seta r_fullscreen "1"\r\nseta r_mode "-1"\r\nseta r_customwidth "1280"\r\nseta r_customheight "720"\r\n' > "$sb/games/own-cod1/Main/config.cfg"
STUB_STEAM_EXE=CoDSP.exe STUB_DW=2560 STUB_DH=1440 STUB_HZ=144 COD1_WINEMETALGL=0 COD1_GLDIRECT=1 Q3_RES=1280x720 run_launch own cod1-sp
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=0"* ]]
reg_has "$SIL_HOME/prefix-steam" 'present.maxFps=0'
grep -q '^seta r_swapInterval "0"' "$sb/games/own-cod1/Main/config.cfg"
grep -q '^seta com_maxfps "144"' "$sb/games/own-cod1/Main/config.cfg"
[[ "$(env_val ARGV)" = *"+set com_maxfps 144"* && "$(env_val ARGV)" = *"+set r_swapInterval 0"* ]]

# CoD1 Apple OpenGL fallback when cod1-gl/opengl32.dll is missing: clears MTLD3D_CONFIG & mtld3d_active
rm -f "$sb_kit/payload/steam/cod1-gl/opengl32.dll"
STUB_STEAM_EXE=CoDSP.exe STUB_DW=2560 STUB_DH=1440 STUB_HZ=144 COD1_WINEMETALGL=0 COD1_GLDIRECT=1 HIDE_ON_CMDTAB=0 run_launch own cod1-sp
[ -z "$(env_val MTLD3D_CONFIG)" ]
! reg_has "$SIL_HOME/prefix-steam" '"MTLD3D_CONFIG"='
! grep -q 'mtld3d unpaced' "$sb/run.err"

echo "Part 2 (end-to-end sandboxed launch.sh across BO1, WaW, IW5, IW4X, Steam BO1, Own MW2, BO2 DXMT, DXVK, WineMetalGL, CoD1 GLDirect+mtld3d & Apple GL fallback) passed"
echo "All mtld3d Cmd+Tab unpaced tests passed"
