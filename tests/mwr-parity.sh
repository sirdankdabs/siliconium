#!/bin/bash
# Verify Modern Warfare Remastered (Own SP, Steam SP/MP, Horizon MW) shader &
# config parity, BO2_ASYNC/BO2_FRAME_PACING inheritance, MWR_PRELOAD semantics,
# STEAM_MWR_* isolation, HMW_SCREEN=0 behavior, and Wave 2 payload allowlists.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
sourceKit=${KIT:-$root/kit}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/mwr-parity.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

bash -n "$sourceKit/launch.sh" "$sourceKit/tools/steam-games.sh"

# ==============================================================================
# PART 1: Direct steam_config unit tests (Vanilla MWR SP/MP & Horizon MW)
# ==============================================================================
(
  . "$sourceKit/tools/steam-games.sh"
  on() { [ "${!1:-1}" != 0 ]; }
  SIL_MAIN_MONITOR="Stub Display"
  SIL_RAM_GB=16

  # --- 1A. Vanilla MWR (Steam & Own): defaults, MWR_PRELOAD unset/0/1, r_mode preserve, 0x2F6F0B0F every launch ---
  for client in "" own; do
    for part in sp mp; do
      gdir="$tmp/mwr-${client:-steam}-$part"
      marks="$tmp/marks-${client:-steam}-$part"
      mkdir -p "$gdir" "$marks"
      cfg_name=config.cfg; [ "$part" = mp ] && cfg_name=config_mp.cfg
      cfg="$gdir/players2/$cfg_name"

      s_client=$client s_id=mwr s_part=$part s_kind=h1 s_api=d3d11x64
      unset MWR_PRELOAD STEAM_SCREEN

      # First launch (MWR_PRELOAD unset): seeds off + 11 Apple-GPU defaults + desktop r_mode
      steam_config "$gdir" 2560 1440 160 "$marks"
      [ -f "$marks/.defaults-mwr-$part-v2" ]
      tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x118929AD "2560x1440"'
      tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x2950CB6D "0"'
      tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x8BF035B2 "0"'
      tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x2F6F0B0F "0"'
      tr -d '\r' < "$cfg" | grep -Fxq 'seta 0xA42A64D5 "All"'
      tr -d '\r' < "$cfg" | grep -Fxq 'seta 0xAA43BEFB "Disabled"'
      tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x99435B40 "Disabled"'
      tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x2CF72D9E "FXAA"'
      tr -d '\r' < "$cfg" | grep -Fxq 'seta 0xFD7E2506 "0.80"'

      # Simulate player enabling Shader Preload in-game, picking 1920x1080, and
      # graphics reset turning r_fill_texture_memory back to 1.
      steam_cfg_batch "$cfg" 0x2950CB6D=1 0x8BF035B2=1 0x118929AD=1920x1080 0x2F6F0B0F=1
      unset MWR_PRELOAD
      steam_config "$gdir" 2560 1440 160 "$marks"
      tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x2950CB6D "1"'
      tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x8BF035B2 "1"'
      tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x118929AD "1920x1080"'
      tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x2F6F0B0F "0"'

      # Explicit MWR_PRELOAD=0 forces both off
      MWR_PRELOAD=0 steam_config "$gdir" 2560 1440 160 "$marks"
      tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x2950CB6D "0"'
      tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x8BF035B2 "0"'

      # Explicit MWR_PRELOAD=1 forces BOTH pre-level & post-cinematic on
      MWR_PRELOAD=1 steam_config "$gdir" 2560 1440 160 "$marks"
      tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x2950CB6D "1"'
      tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x8BF035B2 "1"'
    done
  done

  # --- 1B. Horizon MW: both config paths, 11 Apple-GPU defaults, r_mode preserve, MWR_PRELOAD, HMW_SCREEN=0 ---
  hmw_dir="$tmp/hmw"
  hmw_marks="$tmp/marks-hmw"
  mkdir -p "$hmw_dir" "$hmw_marks"
  s_client=horizonmw s_id=mwr s_part=mp s_kind=h1 s_api=d3d11x64 H1_SCREEN=1
  unset MWR_PRELOAD

  steam_config "$hmw_dir" 2560 1440 160 "$hmw_marks"
  [ -f "$hmw_marks/.defaults-horizonmw-v2" ]
  for cfg in "$hmw_dir/players2/config_mp.cfg" "$hmw_dir/players2/user/config_mp.cfg"; do
    [ -f "$cfg" ]
    tr -d '\r' < "$cfg" | grep -Fxq 'seta r_mode "2560x1440"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta r_preloadShaders "0"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x8BF035B2 "0"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x2F6F0B0F "0"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0xA42A64D5 "All"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0xAA43BEFB "Disabled"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x99435B40 "Disabled"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x2CF72D9E "FXAA"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0xED3C2D60 "0"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x559BE264 "4"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x4A2D6B61 "0"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x7B0FAEDC "0"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0xFD7E2506 "0.80"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta r_vsync "0"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta com_maxfps "0"'
  done

  # Preserve user-chosen resolution & in-game shader preload when MWR_PRELOAD unset
  for cfg in "$hmw_dir/players2/config_mp.cfg" "$hmw_dir/players2/user/config_mp.cfg"; do
    steam_cfg_batch "$cfg" r_mode=1920x1080 r_preloadShaders=1 0x8BF035B2=1 0x2F6F0B0F=1
  done
  unset MWR_PRELOAD
  steam_config "$hmw_dir" 2560 1440 160 "$hmw_marks"
  for cfg in "$hmw_dir/players2/config_mp.cfg" "$hmw_dir/players2/user/config_mp.cfg"; do
    tr -d '\r' < "$cfg" | grep -Fxq 'seta r_mode "1920x1080"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta r_preloadShaders "1"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x8BF035B2 "1"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x2F6F0B0F "0"'
  done

  # HMW_SCREEN=0 (H1_SCREEN=0) must NOT skip defaults, 0x2F6F0B0F=0, or MWR_PRELOAD=1
  hmw_noscr="$tmp/hmw-noscreen"
  hmw_noscr_marks="$tmp/marks-hmw-noscreen"
  mkdir -p "$hmw_noscr" "$hmw_noscr_marks"
  H1_SCREEN=0 MWR_PRELOAD=1 steam_config "$hmw_noscr" 2560 1440 160 "$hmw_noscr_marks"
  for cfg in "$hmw_noscr/players2/config_mp.cfg" "$hmw_noscr/players2/user/config_mp.cfg"; do
    ! grep -Fq 'r_mode' "$cfg"
    ! grep -Fq '0x72C6D8D9' "$cfg"
    tr -d '\r' < "$cfg" | grep -Fxq 'seta r_preloadShaders "1"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x8BF035B2 "1"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0x2F6F0B0F "0"'
    tr -d '\r' < "$cfg" | grep -Fxq 'seta 0xA42A64D5 "All"'
  done
)
echo "Part 1 (Vanilla MWR SP/MP & Horizon MW config, MWR_PRELOAD, r_mode preserve, HMW_SCREEN=0) passed"

# ==============================================================================
# PART 2: End-to-end sandboxed launch.sh parity (Own MWR vs Steam MWR vs Horizon MW)
# ==============================================================================
sb="$tmp/sb"
sb_kit="$sb/kit"
sb_bin="$sb/bin"
export SIL_HOME="$sb/home"
mkdir -p "$sb_kit/payload/dxmt/x86_64-unix" "$sb_kit/payload/dxmt/x86_64-windows" \
         "$sb_kit/payload/dxmt/i386-windows" "$sb_kit/payload/steam" "$sb_kit/payload/iw6" \
         "$sb_bin" "$SIL_HOME/logs" "$SIL_HOME/cache" \
         "$SIL_HOME/engine/bin" "$SIL_HOME/engine/lib/wine/x86_64-unix" \
         "$SIL_HOME/engine/lib/wine/x86_64-windows" "$SIL_HOME/engine/lib/wine/i386-windows" \
         "$SIL_HOME/prefix-steam/drive_c/windows/system32" \
         "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam/logs"

cp "$sourceKit/launch.sh" "$sb_kit/launch.sh"
cp -R "$sourceKit/tools" "$sb_kit/tools"
printf 'aw-d3d11-stub' > "$sb_kit/payload/steam/aw-d3d11.dll"
printf 'wm-so'  > "$sb_kit/payload/dxmt/x86_64-unix/winemetal.so"
printf 'wm-64'  > "$sb_kit/payload/dxmt/x86_64-windows/winemetal.dll"
printf 'd11-64' > "$sb_kit/payload/dxmt/x86_64-windows/d3d11.dll"
printf 'wm-32'  > "$sb_kit/payload/dxmt/i386-windows/winemetal.dll"
printf 'd11-32' > "$sb_kit/payload/dxmt/i386-windows/d3d11.dll"
cp "$sb_kit/payload/dxmt/x86_64-unix/winemetal.so"     "$SIL_HOME/engine/lib/wine/x86_64-unix/winemetal.so"
cp "$sb_kit/payload/dxmt/x86_64-windows/winemetal.dll" "$SIL_HOME/engine/lib/wine/x86_64-windows/winemetal.dll"
cp "$sb_kit/payload/dxmt/x86_64-windows/d3d11.dll"     "$SIL_HOME/engine/lib/wine/x86_64-windows/d3d11.dll"
cp "$sb_kit/payload/dxmt/i386-windows/winemetal.dll"   "$SIL_HOME/engine/lib/wine/i386-windows/winemetal.dll"
cp "$sb_kit/payload/dxmt/i386-windows/d3d11.dll"       "$SIL_HOME/engine/lib/wine/i386-windows/d3d11.dll"
printf '1.6.0\n' > "$SIL_HOME/engine/siliconium.version"
printf 'WINE REGISTRY Version 2\n\n[Software\\\\Wine]\n' > "$SIL_HOME/prefix-steam/system.reg"
printf 'WINE REGISTRY Version 2\n\n[Environment]\n' > "$SIL_HOME/prefix-steam/user.reg"

for cmd in curl defaults codesign pkill; do
  printf '#!/bin/bash\nexit 0\n' > "$sb_bin/$cmd"
done
printf '#!/bin/bash\nexit 1\n' > "$sb_bin/pgrep"
printf '#!/bin/bash\n/bin/sleep 0.02\n' > "$sb_bin/sleep"
printf '#!/bin/bash\nprintf "15.8.3\\n"\n' > "$sb_bin/sw_vers"
cat > "$sb_bin/ps" <<'STUB'
#!/bin/bash
if [ "${1:-}" = "-axo" ] && [ -n "${STUB_EXE:-}" ]; then
  cnt=0
  [ -f "$SIL_HOME/ps-cnt" ] && cnt=$(cat "$SIL_HOME/ps-cnt")
  cnt=$((cnt + 1))
  printf '%s' "$cnt" > "$SIL_HOME/ps-cnt"
  [ "$cnt" -le 2 ] && printf '42424 %s\n' "$STUB_EXE"
  exit 0
fi
[ "${1:-}" = "-o" ] && [ "${2:-}" = "%cpu=" ] && { printf '85.0\n'; exit 0; }
[ "${1:-}" = "-o" ] && [ "${2:-}" = "comm=" ] && { printf '%s\n' "${STUB_EXE:-}"; exit 0; }
exit 0
STUB
cat > "$sb_kit/tools/displaymode" <<'STUB'
#!/bin/bash
case "${1:-}" in
  restore|restore-gamma) exit 0 ;;
  current) printf '2560 1440 160\n' ;;
  name) printf 'Stub Display\n' ;;
  plan-full) printf '2560 1440 160 2560 1440 160 kept\n' ;;
  *) printf 'displaymode: kept 2560x1440\n' ;;
esac
STUB
cat > "$SIL_HOME/engine/bin/wineserver" <<'STUB'
#!/bin/bash
exit 0
STUB
cat > "$SIL_HOME/engine/lib/wine/x86_64-unix/wine" <<'STUB'
#!/bin/bash
case "${1:-}" in regedit|wineboot|cmd) exit 0 ;; esac
{
  printf 'DXMT_CONFIG=%s\n' "${DXMT_CONFIG:-}"
  printf 'DXMT_SHADER_CACHE_PATH=%s\n' "${DXMT_SHADER_CACHE_PATH:-}"
  printf 'DISPLAY_MODE=%s\n' "${DISPLAY_MODE:-}"
  printf 'MAXFPS=%s\n' "${MAXFPS:-}"
  printf 'ARGV=%s\n' "$*"
} > "$SIL_HOME/wine-last.env"
exit 0
STUB
cat > "$sb_kit/steam.sh" <<STUB
#!/bin/bash
case "\${1:-}" in
  gamedir)
    case "\${2:-}" in
      393080) printf '%s\n' "$sb/games/steam-mwr" ;;
      393100) printf '%s\n' "$sb/games/steam-mwr" ;;
    esac ;;
  *) exit 0 ;;
esac
STUB
printf '\nsteam_ready() { return 0; }\n' >> "$sb_kit/tools/steam-session.sh"
chmod 700 "$sb_bin/"* "$sb_kit/tools/displaymode" "$SIL_HOME/engine/bin/wineserver" \
          "$SIL_HOME/engine/lib/wine/x86_64-unix/wine" "$sb_kit/steam.sh"

for g in own-mwr steam-mwr hmw-game; do
  mkdir -p "$sb/games/$g"
done
touch "$sb/games/own-mwr/h1_sp64_ship.exe" \
      "$sb/games/steam-mwr/h1_sp64_ship.exe" "$sb/games/steam-mwr/h1_mp64_ship.exe" \
      "$sb/games/hmw-game/h1_mp64_ship.exe" "$sb/games/hmw-game/hmw-mod.exe"

env_val() { sed -n "s/^$1=//p" "$SIL_HOME/wine-last.env"; }
run_sb() {
  rm -f "$SIL_HOME/wine-last.env" "$SIL_HOME/ps-cnt"
  PATH="$sb_bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    GAME_MODE=0 X87=0 RUMBLE_FIX=0 DSOUND_SSE=0 \
    /bin/bash "$sb_kit/launch.sh" "$@" >"$sb/run.out" 2>"$sb/run.err"
}

# 2A. BO2_ASYNC=0 & BO2_FRAME_PACING=0 must inherit identically on Own MWR SP, Steam MWR SP, AND Steam MWR MP
printf 'OWN_MWR_DIR=%s\nHMW_DIR=%s\nBO2_ASYNC=0\nBO2_FRAME_PACING=0\n' \
  "$sb/games/own-mwr" "$sb/games/hmw-game" > "$SIL_HOME/settings.conf"

STUB_EXE=h1_sp64_ship.exe run_sb own mwr-sp
[[ "$(env_val DXMT_CONFIG)" == *"d3d11.asyncPipelineCompile=False;"* ]]
[[ "$(env_val DXMT_CONFIG)" != *"preferredMaxFrameRate"* ]]
[[ "$(env_val DXMT_SHADER_CACHE_PATH)" == *"/dxmt/h1_sp64_ship.exe/airconv-aw5" ]]
grep -Fq '"d3d11"="native"' "$SIL_HOME/prefix-steam/user.reg"

STUB_EXE=h1_sp64_ship.exe run_sb steam mwr-sp
[[ "$(env_val DXMT_CONFIG)" == *"d3d11.asyncPipelineCompile=False;"* ]]
[[ "$(env_val DXMT_CONFIG)" != *"preferredMaxFrameRate"* ]]
[[ "$(env_val DXMT_SHADER_CACHE_PATH)" == *"/dxmt/h1_sp64_ship.exe/airconv-aw5" ]]

STUB_EXE=h1_mp64_ship.exe run_sb steam mwr-mp
[[ "$(env_val DXMT_CONFIG)" == *"d3d11.asyncPipelineCompile=False;"* ]]
[[ "$(env_val DXMT_CONFIG)" != *"preferredMaxFrameRate"* ]]
[[ "$(env_val DXMT_SHADER_CACHE_PATH)" == *"/dxmt/h1_mp64_ship.exe/airconv-aw5" ]]

# 2B. DXMT_LATENCY_FIX=0 must skip BOTH aw-d3d11.dll (builtin) AND airconv-aw5 cache path
STUB_EXE=h1_sp64_ship.exe DXMT_LATENCY_FIX=0 run_sb steam mwr-sp
[ -z "$(env_val DXMT_SHADER_CACHE_PATH)" ]
grep -Fq '"d3d11"="builtin"' "$SIL_HOME/prefix-steam/user.reg"

# 2C. STEAM_MWR_* overrides MUST NOT clobber Horizon MW's HMW_* settings
printf 'OWN_MWR_DIR=%s\nHMW_DIR=%s\nSTEAM_MWR_DISPLAY_MODE=0\nSTEAM_MWR_MAXFPS=60\nHMW_DISPLAY_MODE=1\nHMW_ASYNC=0\n' \
  "$sb/games/own-mwr" "$sb/games/hmw-game" > "$SIL_HOME/settings.conf"
STUB_EXE=hmw-mod.exe run_sb horizonmw play
[[ "$(env_val DXMT_CONFIG)" == *"d3d11.preferredMaxFrameRate=160;"* ]]
[[ "$(env_val DXMT_CONFIG)" == *"d3d11.asyncPipelineCompile=False;"* ]]
[ -f "$sb/games/hmw-game/players2/config_mp.cfg" ]
[ -f "$sb/games/hmw-game/players2/user/config_mp.cfg" ]
echo "Part 2 (End-to-end Own/Steam/Horizon MW BO2_ASYNC inheritance, DXMT_LATENCY_FIX=0 guard & STEAM_MWR_* isolation) passed"

# ==============================================================================
# PART 3: Wave 2 payload SHA-256 allowlist coverage in kit/launch.sh
# ==============================================================================
for h in \
  3bd209cc5f59c7e797a743993097a42f0007e4830f8dfdc6f942fcddcef4dc87 \
  35ecf0321046b4113d0451cd33936a6b8f0a979a13c351c2156a4797483438a2 \
  e718898df611dc623e33eb1858994a4647506e3a97db881273e942a1593411f9 \
  2491ada4fb6774e48089e027725bf89bf0230a454ac71e58149bd23ff035dc5c \
  70afe20d589926bfa0cb25ddb9d48908e4669a320168fc1e0281231002d8b53a; do
  grep -Fq "$h" "$sourceKit/launch.sh" || { echo "Missing allowlist digest $h in kit/launch.sh" >&2; exit 1; }
done
echo "Part 3 (Wave 2 winemac/winecoreaudio/winebus/libMoltenVK SHA-256 allowlists) passed"
echo "All MWR parity & Wave 2 allowlist tests passed"
