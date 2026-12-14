#!/bin/bash
# Siliconium: compile a game's shaders for every map, once.
#
# Offline preparation warms the shaders used at spawn. Effects, new areas
# and other views may still need compilation during gameplay.
#
#   prepare-shaders.sh <game> [zm|mp|all|<map>...]
#     game: bo1 (default), waw, iw4, bo2 (DXMT: its own shader cache)
#     (not Modern Warfare 3: Plutonium's IW5 ignores +map/+devmap at start)
#
# Only installed maps are prepared. BO2 stops at the first failure.
# Progress lines start with "==> "; errors with "ERROR: ".
set -uo pipefail
kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/tools/migrate.sh"   # an install of the previous name
step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

case "${1:-bo1}" in
  bo1|waw|iw4|bo2) game=${1:-bo1}; shift ;;
  *) game=bo1 ;;
esac
conf() { sed -n "s/^$1=//p" "$home/settings.conf" 2>/dev/null | tail -1; }
case "$game" in
  bo1) dir=${BO1_DIR:-$(conf BO1_DIR)}
    zm="zombie_theater zombie_pentagon zombie_cosmodrome zombie_coast zombie_temple zombie_moon
zombie_cod5_prototype zombie_cod5_asylum zombie_cod5_sumpf zombie_cod5_factory"
    mp="mp_array mp_cracked mp_crisis mp_firingrange mp_duga mp_hanoi mp_cairo mp_havoc mp_cosmodrome
mp_nuked mp_radiation mp_mountain mp_villa mp_russianbase mp_berlinwall2 mp_discovery mp_kowloon
mp_stadium mp_gridlock mp_hotel mp_outskirts mp_zoo mp_drivein mp_area51 mp_golfcourse mp_silo" ;;
  waw) dir=${WAW_DIR:-$(conf WAW_DIR)}
    zm="nazi_zombie_prototype nazi_zombie_asylum nazi_zombie_sumpf nazi_zombie_factory"
    mp="mp_airfield mp_asylum mp_bgate mp_castle mp_courtyard mp_docks mp_dome mp_downfall mp_drum
mp_hangar mp_kneedeep mp_kwai mp_makin mp_makin_day mp_nachtfeuer mp_outskirts mp_roundhouse
mp_seelow mp_shrine mp_stalingrad mp_suburban mp_subway mp_vodka" ;;
  iw4) dir=${IW4_DIR:-$(conf IW4_DIR)}
    zm=""
    mp="mp_afghan mp_derail mp_estate mp_favela mp_highrise mp_invasion mp_checkpoint mp_quarry
mp_rundown mp_rust mp_boneyard mp_nightshift mp_subbase mp_terminal mp_underpass mp_brecourt
mp_complex mp_compact mp_storm mp_abandon mp_fuel2 mp_trailerpark mp_crash mp_overgrown mp_strike
mp_vacant mp_nuked mp_cross_fire mp_cargoship mp_bloc mp_killhouse mp_firingrange mp_shipment_long
mp_rust_long mp_farm mp_backlot mp_pipeline mp_countdown mp_carentan mp_crash_snow" ;;
  iw5) dir=${IW5_DIR:-$(conf IW5_DIR)}
    zm=""
    mp="mp_alpha mp_bootleg mp_bravo mp_carbon mp_dome mp_exchange mp_hardhat mp_interchange
mp_lambeth mp_mogadishu mp_paris mp_plaza2 mp_radar mp_seatown mp_underground mp_village
mp_aground_ss mp_courtyard_ss mp_hillside_ss mp_restrepo_ss mp_crosswalk_ss mp_burn_ss mp_six_ss
mp_italy mp_park mp_overwatch mp_morningwood mp_meteora mp_qadeem mp_cement mp_shipbreaker
mp_roughneck mp_moab mp_boardwalk mp_nola mp_terminal_cls mp_favela mp_highrise mp_nightshift
mp_nuked mp_rust" ;;
  bo2) dir=${BO2_DIR:-$(conf BO2_DIR)}
    dir=${dir:-${OWN_BO2_DIR:-$(conf OWN_BO2_DIR)}}
    export BO2_DIR="$dir"
    # map[:start location:game type] followed by the title shown in Settings
    zm= mp= starts=
    while read -r spec title; do
      case "$spec" in
        # Extra Survival starts are individually selectable. Keep the
        # existing batch modes at one launch per fastfile.
        zm_transit:*:zstandard) starts="$starts $spec" ;;
        zm_*) zm="$zm $spec" ;;
        mp_*) mp="$mp $spec" ;;
      esac
    done < "$kit/tools/bo2-maps.txt" || die "Missing Black Ops II map list." ;;
esac
[ -n "$dir" ] && [ -d "$dir/zone" ] || die "choose the game folder first"
# DXMT (Black Ops II) keeps its compiled shaders here, per program
# Disk allocation can stay flat during SQLite WAL reuse, or while
# Metal adds pipelines to an existing archive. Compare logical sizes and
# modification times. Exclude locks and the shared-memory index.
bo2_cache_state() {
  local db ready=0
  [ -d "$1/com.apple.metal" ] || return 1
  for db in "$1"/shaders_*.db; do
    [ -f "$db" ] && [ -s "$db" ] && ready=1
  done
  [ "$ready" = 1 ] || return 1
  find "$1" -type f \
    \( -name 'shaders_*.db' -o -name 'shaders_*.db-wal' -o -name '*.data' -o -name '*.list' \) \
    -exec stat -f '%N %z %m' {} + 2>/dev/null | LC_ALL=C sort
}
cache_size() { if [ -d "$1" ]; then du -sk "$1" 2>/dev/null | cut -f1; else stat -f %z "$1" 2>/dev/null || echo 0; fi; }

sel=${1:-all}
case "$sel" in
  zm) maps=$zm ;; mp) maps=$mp ;; all) maps="$zm $mp" ;; *) maps="$*" ;;
esac
# keep the maps this copy of the game has
have=
plut="$home/prefix/drive_c/users/crossover/AppData/Local/Plutonium/storage/$game"
if [ "$game" = bo2 ]; then
  cache=$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)
  case "$cache" in /?*) dxmt_cache="${cache%/}/dxmt/plutonium-bootstrapper-win32.exe" ;;
    *) die "Cannot locate the macOS shader cache." ;; esac
  plut="${plut%/*}/t6"
  [ -x "$kit/launch.sh" ] && [ -f "${plut%/storage/t6}/bin/plutonium-bootstrapper-win32.exe" ] ||
    die "Install Plutonium before preparing Black Ops II maps."
  if pgrep -U "$(id -u)" -if 'plutonium-(bootstrapper|launcher)-win32\.exe|iw4x(-launcher)?\.exe' >/dev/null 2>&1; then
    die "Close Plutonium and IW4X before preparing a Black Ops II map."
  fi
fi
for m in $maps; do
  # A single Zombies map supplied by name needs the same settings as "all".
  if [ "$game" = bo2 ]; then
    for spec in $zm; do [ "$m" = "${spec%%:*}" ] && m=$spec; done
    case "$m" in
      *:*) case " $zm $starts " in *" $m "*) ;; *) die "Unknown BO2 Zombies start." ;; esac ;;
    esac
    [[ $m =~ ^(mp|zm)_[a-z0-9_]+(:[a-z0-9_]+:[a-z0-9_]+)?$ ]] || die "Invalid BO2 map name."
  fi
  if find "$dir/zone" -maxdepth 2 -name "${m%%:*}.ff" -print -quit 2>/dev/null | grep . > /dev/null ||
     find "$plut/zone" -maxdepth 2 -name "${m%%:*}.ff" -print -quit 2>/dev/null | grep . > /dev/null; then
    have="$have $m"
  fi
done
maps=$have
[ -n "$maps" ] || die "no maps of this game were found in its zone folder"

stop_preparation() {
  if [ "$game" = bo2 ]; then
    "$kit/launch.sh" stop bo2-prep
  else
    "$kit/launch.sh" stop
  fi
}
trap 'stop_preparation >/dev/null 2>&1; exit 130' INT TERM
# launch.sh already checks the Plutonium prefix and handles prewarm.
[ "$game" = bo2 ] || stop_preparation >/dev/null 2>&1
n=0 total=$(echo $maps | wc -w | tr -d ' ') failed=0
for entry in $maps; do
  n=$((n + 1))
  map=${entry%%:*} extra=
  case "$entry" in
    *:*:*)
      loc=${entry#*:}
      group=${loc#*:}
      # Nuketown's Survival group and standard game type are distinct.
      [ "$group" = zstandard ] && group=zsurvival
      extra="+set ui_zm_mapstartlocation ${loc%%:*} +set ui_zm_gamemodegroup $group +set ui_gametype ${loc#*:} +set g_gametype ${loc#*:}" ;;
  esac
  case "$game:$map" in
    iw5:*)    mode=mp;      scache="$home/cache/iw5/plutonium-bootstrapper-win32.dxvk-cache" ;;
    bo2:mp_*) mode=mp;      scache=$dxmt_cache ;;
    bo2:*)    mode=zombies; scache=$dxmt_cache ;;
    iw4:*)  mode=play;    scache="$home/cache/iw4x.dxvk-cache" ;;
    waw:mp_*) mode=mp;      scache="$home/cache/t4/plutonium-bootstrapper-win32.dxvk-cache" ;;
    waw:*)    mode=zombies; scache="$home/cache/t4/plutonium-bootstrapper-win32.dxvk-cache" ;;
    bo1:mp_*) mode=mp;      scache="$home/cache/bo1-mp/plutonium-bootstrapper-win32.dxvk-cache" ;;
    bo1:*)    mode=zombies; scache="$home/cache/bo1/plutonium-bootstrapper-win32.dxvk-cache" ;;
    *:mp_*) mode=mp;      scache="$home/cache/plutonium-bootstrapper-win32.dxvk-cache" ;;
    *)      mode=zombies; scache="$home/cache/plutonium-bootstrapper-win32.dxvk-cache" ;;
  esac
  log="$home/logs/$game-$mode.log"
  # MW3 does not print its console there: Plutonium's console.log names the map
  # as it loads ("maps/mp/<map>_fx.gsc")
  [ "$game" = iw5 ] && log="$home/prefix/drive_c/users/crossover/AppData/Local/Plutonium/console.log"
  label=$map
  if [ "$game" = bo2 ]; then
    label=$(awk -v key="$entry" '$1 == key { sub(/^[^ ]+ /, ""); print; exit }' "$kit/tools/bo2-maps.txt")
    label=${label:-$map}
  fi
  step "[$n/$total] $label"
  rm -f "$log"
  # offline (-lan for Plutonium): no sign-in, and the map loads directly
  if [ "$game" = iw4 ]; then
    GAME_ARGS="+devmap $map" "$kit/launch.sh" iw4 play Player < /dev/null > /dev/null 2>&1 &
  elif [ "$game" = bo2 ]; then
    # During this offline pass only, wait for a pipeline instead of
    # skipping its first draw. A normal launch reads the player's setting.
    BO2_ASYNC=0 GAME_ARGS="$extra +devmap $map" "$kit/launch.sh" bo2 "$mode" Player --lan < /dev/null > /dev/null 2>&1 &
  else
    GAME_ARGS="$extra +devmap $map" "$kit/launch.sh" "$game" "$mode" Player --lan < /dev/null > /dev/null 2>&1 &
  fi
  launch_pid=$!
  start=$(date +%s) seen=0 ok=0 connected_at=0
  while [ $(( $(date +%s) - start )) -lt 240 ]; do
    sleep 3
    if [ "$game" = bo2 ]; then
      kill -0 "$launch_pid" 2>/dev/null || break
      state=$(LC_ALL=C awk -v map="$map" -f "$kit/tools/bo2-map-state.awk" "$log" 2>/dev/null) || continue
      case "$state" in
        failed) break ;;
        loading) continue ;;
        ended)
          # A full idle match can end while new shaders are still being
          # written. Count it only after a confirmed in-map dwell.
          if [ "$connected_at" -gt 0 ] && [ $(( $(date +%s) - connected_at )) -ge 36 ] &&
             [ -n "$(bo2_cache_state "$scache")" ]; then ok=1; fi
          break ;;
      esac
      if [ "$mode" = zombies ]; then
        # Zombies can add another wave of shaders ~33 s after connecting.
        # Start the 12 s stability check after the first 24 s.
        [ "$connected_at" -gt 0 ] || connected_at=$(date +%s)
        [ $(( $(date +%s) - connected_at )) -ge 24 ] || continue
      fi
      a=$(bo2_cache_state "$scache") || continue
      sleep 12
      kill -0 "$launch_pid" 2>/dev/null || break
      state=$(LC_ALL=C awk -v map="$map" -f "$kit/tools/bo2-map-state.awk" "$log" 2>/dev/null) || break
      case "$state" in
        ready) ;;
        ended) continue ;; # verify elapsed time and cache above
        *) break ;;
      esac
      b=$(bo2_cache_state "$scache") || continue
      if [ -n "$a" ] && [ "$a" = "$b" ]; then ok=1; break; fi
      continue
    fi
    # grep reads all of it (-q would close the pipe early, and with pipefail
    # sed's SIGPIPE made the test fail on a long log)
    sed 's/\x1b\[[0-9;]*[A-Za-z]//g' "$log" 2>/dev/null |
      grep -E "Loading fastfile '?$map'?([^a-z0-9_]|\$)|maps/mp/${map}(_fx)?\.gsc" > /dev/null && seen=1
    [ "$seen" = 1 ] || continue
    # the map is compiled when DXVK's state cache stops growing
    a=$(cache_size "$scache")
    sleep 12
    b=$(cache_size "$scache")
    if [ -d "$scache" ]; then [ $((b - a)) -le 256 ] && { ok=1; break; }
    else [ "$a" = "$b" ] && { ok=1; break; }; fi
  done
  # four minutes on the loaded map compiled what it shows first
  [ $ok = 0 ] && [ $seen = 1 ] && ok=1
  stop_preparation >/dev/null 2>&1
  sleep 3
  if [ "$game" = bo2 ]; then
    [ "$ok" = 1 ] || die "$label did not finish loading or caching shaders. See $game-$mode.log."
    ! kill -0 "$launch_pid" 2>/dev/null || die "The previous map is still closing. Preparation stopped."
  fi
  if [ $ok = 1 ]; then step "[$n/$total] $label ready"
  else printf 'ERROR: %s did not finish loading\n' "$map" >&2; failed=$((failed + 1)); fi
done
[ $failed = 0 ] || die "$failed of $total maps did not finish"
if [ "$total" = 1 ]; then step "Map preparation complete"
else step "All $total maps are ready"; fi
