#!/bin/bash
# Exercise preparation without launching Wine, touching installed maps, or waiting four minutes.
set -euo pipefail
kit=${KIT:-$(cd "$(dirname "$0")/../kit" && pwd)}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export SIL_HOME="$tmp/home" PATH="$tmp/bin:$PATH"
unset BO2_DIR OWN_BO2_DIR
plut="$SIL_HOME/prefix/drive_c/users/crossover/AppData/Local/Plutonium"
game="$tmp/Game Files"
mkdir -p "$tmp/bin" "$tmp/tools" "$plut/bin" "$plut/storage/t6/zone" "$SIL_HOME/logs" "$game/zone/english"
cp "$kit/prepare-shaders.sh" "$tmp/"
cp "$kit/tools/bo2-maps.txt" "$kit/tools/bo2-map-state.awk" "$tmp/tools/"
touch "$tmp/tools/migrate.sh" "$game/zone/english/mp_raid.ff" "$plut/storage/t6/zone/zm_nuked.ff"
printf 'OWN_BO2_DIR=%s\n' "$game" > "$SIL_HOME/settings.conf"
cat > "$tmp/bin/pgrep" <<'MOCK'
#!/bin/bash
[ "$CASE" = busy ]
MOCK
cat > "$tmp/bin/getconf" <<'MOCK'
#!/bin/bash
echo "$SIL_HOME/cache/"
MOCK
cat > "$tmp/bin/date" <<'MOCK'
#!/bin/bash
n=$(cat "$SIL_HOME/time" 2>/dev/null || echo 0)
echo $((n+20)) > "$SIL_HOME/time"
echo "$n"
MOCK
cat > "$tmp/bin/sleep" <<'MOCK'
#!/bin/bash
/bin/sleep 0.05
if [ "$1" = 12 ] && [ "$CASE" = writing ]; then
  echo wait >> "$SIL_HOME/checks"
  if [ "$(wc -l < "$SIL_HOME/checks")" -eq 1 ]; then
    touch -t 202001010000 "$SIL_HOME/cache/dxmt/plutonium-bootstrapper-win32.exe/shaders_test.db-wal"
  fi
fi
if [ "$1" = 12 ] && [ "$CASE" = finished ]; then
  printf 'SV_Shutdown: EXE_MATCHENDED\nDropping client num 0: EXE_DISCONNECTED\n' >> "$SIL_HOME/logs/bo2-zombies.log"
fi
if [ "$1" = 12 ] && [ "$CASE" = late ]; then
  echo EXE_DISCONNECTED >> "$SIL_HOME/logs/bo2-zombies.log"
fi
MOCK
cat > "$tmp/launch.sh" <<'MOCK'
#!/bin/bash
set -eu
echo "$* ${GAME_ARGS:-}" >> "$SIL_HOME/calls"
if [ "$1" = stop ]; then
  [ "$2" = bo2-prep ] || exit 1
  if [ -f "$SIL_HOME/player" ]; then
    kill "$(cat "$SIL_HOME/player")" 2>/dev/null || true
    rm -f "$SIL_HOME/player"
  fi
  exit 0
fi
[ "$CASE" = early ] && exit 1
[ "$BO2_ASYNC" = 0 ] || exit 1
[ -d "$BO2_DIR/zone" ] && [ "$4" = --lan ] || exit 1
echo $$ > "$SIL_HOME/player"
cache="$SIL_HOME/cache/dxmt/plutonium-bootstrapper-win32.exe"
mkdir -p "$cache/com.apple.metal"
if [ "$CASE" = writing ]; then echo wal > "$cache/shaders_test.db-wal"; fi
if [ "$CASE" = empty ]; then : > "$cache/shaders_test.db"
elif [ "$CASE" != missing ]; then echo cache > "$cache/shaders_test.db"; fi
{
  echo "Loading fastfile ${GAME_ARGS##* }"
  [ "$CASE" != fastfile ] && echo "client 'Player' connected"
  if [ "$CASE" = zero ]; then echo 'server lui checksum: 0x00000000'
  elif [ "$2" = zombies ]; then echo 'server lui checksum: 0xE1C89292'; fi
  if [ "$CASE" = mismatch ]; then echo EXE_CLIENT_FIELD_MISMATCH; fi
  if [ "$CASE" = immediate ]; then echo "SV_Shutdown: EXE_MATCHENDED"; fi
} > "$SIL_HOME/logs/bo2-$2.log"
exec /bin/sleep 15
MOCK
chmod +x "$tmp/bin/"* "$tmp/launch.sh"
run() {
  local expected=$1 result=0
  export CASE=$2
  shift 2
  : > "$SIL_HOME/calls"
  rm -rf "$SIL_HOME/cache"
  "$tmp/prepare-shaders.sh" bo2 "$@" > "$tmp/output" 2>&1 || result=$?
  if [ "$result" != "$expected" ]; then cat "$tmp/output"; echo "Unexpected result for $CASE"; exit 1; fi
  if grep '^stop ' "$SIL_HOME/calls" | grep -v '^stop bo2-prep '; then exit 1; fi
  if [ "$result" != 0 ] && grep ' ready' "$tmp/output"; then exit 1; fi
}
run 1 uninstalled mp_raid
[ ! -s "$SIL_HOME/calls" ]
touch "$plut/bin/plutonium-bootstrapper-win32.exe"
run 1 busy mp_raid
[ ! -s "$SIL_HOME/calls" ]
run 1 absent mp_slums
[ ! -s "$SIL_HOME/calls" ]
run 0 good zm_nuked
grep -q 'bo2 zombies Player --lan +set ui_zm_mapstartlocation nuked +set ui_zm_gamemodegroup zsurvival +set ui_gametype zstandard +set g_gametype zstandard +devmap zm_nuked' "$SIL_HOME/calls"
run 0 good all
grep -q 'bo2 mp Player --lan .*+devmap mp_raid' "$SIL_HOME/calls"
grep -q 'All 2 maps are ready' "$tmp/output"
touch "$game/zone/english/zm_transit.ff"
export BO2_ASYNC=1
for location in town farm transit; do
  run 0 good "zm_transit:$location:zstandard"
  grep -q "ui_zm_mapstartlocation $location +set ui_zm_gamemodegroup zsurvival .*+devmap zm_transit" "$SIL_HOME/calls"
done
run 0 good zm_transit
grep -q 'ui_zm_mapstartlocation transit +set ui_zm_gamemodegroup zclassic' "$SIL_HOME/calls"
run 1 invalid zm_transit:missing:zstandard
[ ! -s "$SIL_HOME/calls" ]
run 0 finished zm_transit:town:zstandard
run 0 writing zm_transit:town:zstandard
[ "$(wc -l < "$SIL_HOME/checks")" -eq 2 ]
[ "$BO2_ASYNC" = 1 ]
run 0 good zm
[ "$(grep -c 'devmap zm_transit' "$SIL_HOME/calls")" = 1 ]
for failure in early immediate fastfile mismatch late zero empty missing; do
  run 1 "$failure" zm_nuked mp_raid
  [ "$(grep -c '^bo2 ' "$SIL_HOME/calls")" = 1 ]
  grep -q '^stop bo2-prep ' "$SIL_HOME/calls"
done
echo "BO2 preparation tests passed"
