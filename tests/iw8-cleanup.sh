#!/bin/bash
# Isolate process control, user settings, display, Wine, Trash and Darwin cache.
set -euo pipefail
kit=${KIT:-$(cd "$(dirname "$0")/../kit" && pwd)}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/iw8-cleanup.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
home="$tmp/user/Library/Application Support/Siliconium"
cache="$home/cache"
metal="$home/test-cache"
app="$tmp/kit"
game="$tmp/game"
mkdir -p "$tmp/bin" "$game/sp26" "$app/tools" "$home/logs" "$home/engine/bin" "$cache" "$metal"
# Exercise the actual traps in a new shell without loading the launchers or
# touching Wine. Stopping during setup must not resume the launch afterwards.
for fn in cleanup_mw19 cleanup_mw19_crossarch cleanup_iw8_gptk4 cleanup_iw8_crossarch; do
  case "$fn" in
    cleanup_mw19*) launcher="$kit/mw19.sh" ;;
    *) launcher="$kit/tools/iw8mod.sh" ;;
  esac
  {
    echo "$fn() { echo restored; }"
    sed -n "/^  trap $fn EXIT$/,+2p" "$launcher"
    echo 'kill -TERM "$$"'
    echo 'echo continued'
  } > "$tmp/interrupted.sh"
  rc=0
  /bin/bash "$tmp/interrupted.sh" > "$tmp/result" || rc=$?
  test "$rc" = 143
  test "$(cat "$tmp/result")" = restored
done
echo "PASS interrupted GPTK launches clean up once and stop"
printf '#!/bin/bash\nexit 1\n' > "$tmp/bin/pgrep"
printf '#!/bin/bash\necho "$*" >> "$SIL_HOME/term-patterns"\nexit 1\n' > "$tmp/bin/pkill"
printf '#!/bin/bash\necho "$SIL_HOME/test-cache/"\n' > "$tmp/bin/getconf"
printf '#!/bin/bash\necho "$1" >> "$SIL_HOME/display"\n' > "$app/tools/displaymode"
printf '#!/bin/bash\necho "$0|$WINEPREFIX|$1" >> "$SIL_HOME/stops"\n' > "$home/engine/bin/wineserver"
chmod +x "$tmp/bin/"* "$app/tools/displaymode" "$home/engine/bin/wineserver"
for script in mw4 launch uninstall; do
  sed 's|/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl|"$kit"/unused-policy-stub|g' \
    "$kit/$script.sh" > "$app/$script.sh"
done
for script in migrate dx-redist dl-progress winpath configure-ds4; do touch "$app/tools/$script.sh"; done
echo 'use_wine() { :; }' > "$app/tools/game-bundle.sh"
run_fixture() {
  env -i PATH="$tmp/bin:/usr/bin:/bin" HOME="$tmp/user" SIL_HOME="$home" OWN_MW4_DIR="$game" \
    /bin/bash "$app/$1.sh" "${@:2}"
}

printf 12345 > "$game/__sp26-cod"
printf 1234 > "$game/sp26/__sp26-cod"
run_fixture mw4 stop
printf 'restore\nrestore-gamma\n' | cmp - "$home/display"
test ! -e "$game/sp26/__sp26-cod"
test "$(cat "$game/__sp26-cod")" = 12345
printf 1234 > "$game/untouched"
ln -s "$game/untouched" "$game/sp26/__sp26-cod"
run_fixture mw4 stop
test -L "$game/sp26/__sp26-cod"
echo 'PASS MW4 restore order and four-byte marker guard'

# Test the handoff from folder detection to legacy wineboot in isolation.
# Stop the fixture script immediately after its first-run setup block.
awk '/^\[ -d "\$WINEPREFIX\/drive_c"/ {found=1; exit} {print} END {if (!found) exit 1}' \
  "$app/launch.sh" > "$app/bootstrap.sh"
iw8="$tmp/Warzone #1"
bots="$iw8/.iw8-mod/custom_scripts/Bots.gsc"
bot_ui="$iw8/.iw8-mod/assets/lua_addon/ui/LUIRoot.lua"
mkdir -p "$iw8" "$app/payload" "$home/engine/lib/wine/x86_64-unix" "$home/prefix-iw8"
cp "$kit/tools/"{iw8mod.sh,iw8-profile.sh,iw8-defaults.py} "$app/tools/"
cp -R "$kit/payload/iw8mod" "$app/payload/"
touch "$home/prefix-iw8/system.reg" "$iw8/ModernWarfare.exe"
printf 'Active|Version\n1|1.44.0\n' > "$iw8/.build.info"
cat > "$tmp/iw" <<IW
IW8MOD_DIR=$iw8
IW8MOD_ENGINE=legacy
IW8MOD_D3DMETAL=0
 IW8MOD_D3DM_MTL4 =1
IW8MOD_METALFX=1
IW8MOD_FEX=1
IW
cp "$tmp/iw" "$home/settings.conf"
cat > "$home/engine/lib/wine/x86_64-unix/wine" <<'STUB'
#!/bin/bash
test -s "$IW8MOD_DIR/version.dll" || exit 1
test -s "$IW8MOD_DIR/.iw8-mod/custom_scripts/Bots.gsc" || exit 1
test -s "$IW8MOD_DIR/.iw8-mod/assets/lua_addon/ui/LUIRoot.lua" || exit 1
echo "$WINEPREFIX|$*" >> "$SIL_HOME/boots"
STUB
chmod +x "$home/engine/lib/wine/x86_64-unix/wine"
run_fixture bootstrap iw8mod warzone
test "$(cat "$home/boots")" = "$home/prefix-iw8-144|wineboot --init"
test ! -L "$bots"
test ! -L "$bot_ui"
cmp "$kit/payload/iw8mod/Bots.gsc" "$bots"
cmp "$kit/payload/iw8mod/lua_addon/ui/LUIRoot.lua" "$bot_ui"
cmp "$kit/payload/iw8mod/version.dll" "$iw8/version.dll"
echo 'PASS 1.44 legacy setup installs version.dll, Bots.gsc and Bot Manager addon before wineboot'

for g in mw19 iw8; do
  mkdir -p "$home/prefix-$g-crossarch/drive_c" "$cache/$g-crossarch-engine/bin" "$cache/$g-crossarch"
  cp "$home/engine/bin/wineserver" "$cache/$g-crossarch-engine/bin/"
  ln -s "$game" "$home/prefix-$g-crossarch/drive_c/game"
done
prefixes_144=(prefix-iw8-144 prefix-iw8-crossarch-144 prefix-iw8-fex-144 prefix-iw8-fex-144.linuxhost-home prefix-iw8-138 prefix-iw8-crossarch-138 prefix-iw8-fex-138 prefix-iw8-fex-138.linuxhost-home)
for pfx in "${prefixes_144[@]}"; do
  mkdir -p "$home/$pfx/drive_c"
  ln -s "$iw8" "$home/$pfx/drive_c/iw8mod"
done
check_iw8_stops() {
  # Rosetta uses the shared server and all ARM64 prefixes use the same
  # CrossArchitecture engine. The FEX host has no macOS wineserver.
  for suffix in '' -144 -138; do
    grep -Fxq "$home/engine/bin/wineserver|$home/prefix-iw8$suffix|-k" "$home/stops"
    grep -Fxq "$cache/iw8-crossarch-engine/bin/wineserver|$home/prefix-iw8-crossarch$suffix|-k" "$home/stops"
  done
  test "$(grep -Fc "|$home/prefix-iw8" "$home/stops")" -eq 6
  grep -Fxq -- '-TERM -f iw8-fex-engine/MetalSharp-Wine\.app' "$home/term-patterns"
}
: > "$home/display"
: > "$home/stops"
: > "$home/term-patterns"
run_fixture launch stop
cmp "$kit/payload/iw8mod/version.dll" "$iw8/version.dll"
cmp "$kit/payload/iw8mod/Bots.gsc" "$bots"
cmp "$kit/payload/iw8mod/lua_addon/ui/LUIRoot.lua" "$bot_ui"
printf 'restore\nrestore-gamma\n' | cmp - "$home/display"
grep -Fxq "$cache/mw19-crossarch-engine/bin/wineserver|$home/prefix-mw19-crossarch|-k" "$home/stops"
check_iw8_stops
echo 'PASS shared stop uses matching 1.44, 1.64 and MW19 servers'

mkdir -p "$home"/prefix-{mw19-native,iw8,iw8-fex,iw8-fex.linuxhost-home} \
  "$cache"/{mw19-native,iw8-gptk4,iw8-engine,iw8-fex-engine,bo7-crossarch-downloads,gptk4} \
  "$home/logs"/{mw19,iw8-gptk4,iw8-linuxhost}
for engine in mw19-native iw8-gptk4; do
  mkdir "$cache/$engine-engine"
  ln -s "$home/engine/bin" "$cache/$engine-engine/bin"
done
for g in mw19 iw8mod; do
  mkdir "$metal/io.siliconium.$g."{rosetta,crossarch}.mtl{0,1,3,4}
  touch "$home/logs/$g.log" "$home/logs/$g-crossarch-wineboot.log"
done
mkdir "$metal/io.siliconium.iw8mod.144."{rosetta,crossarch}.mtl{0,1}
mkdir "$metal/io.siliconium.iw8mod.138."{rosetta,crossarch}.mtl{0,1}
mkdir "$metal/io.siliconium.mw4.crossarch.mtl1"
ln -s "$game" "$cache/iw8-crossarch-engine.old"
cat > "$tmp/keep" <<'KEEP'
# MW19_HUD=1
OWN_MW19_DIR=/path/keep #1
OWN_MW4_DIR=/path/keep #2
BO7_ENGINE=keep
KEEP
cat "$tmp/keep" "$tmp/iw" > "$home/settings.conf"
printf 'MW19_ENGINE=rosetta\nMW19_D3DM_MTL4=1\nMW19_METALFX=1\nMW19_HOT_NOP=0\nSTEAM_MW19_DISPLAY_MODE=1\n' >> "$home/settings.conf"
: > "$home/stops"
: > "$home/term-patterns"
run_fixture uninstall mw19
cat "$tmp/keep" "$tmp/iw" | cmp - "$home/settings.conf"
test "$(wc -l < "$home/stops")" -eq 2
grep -Fxq "$cache/mw19-crossarch-engine/bin/wineserver|$home/prefix-mw19-crossarch|-k" "$home/stops"
test ! -s "$home/term-patterns"
test -d "$home/prefix-iw8-crossarch"
for pfx in "${prefixes_144[@]}"; do
  test -L "$home/$pfx/drive_c/iw8mod"
done
test -d "$metal/io.siliconium.iw8mod.rosetta.mtl1"
test -d "$metal/io.siliconium.iw8mod.144.crossarch.mtl1"
test -d "$metal/io.siliconium.iw8mod.138.crossarch.mtl0"
test -f "$home/logs/iw8mod.log"
: > "$home/stops"
run_fixture uninstall iw8mod
cmp "$kit/payload/iw8mod/Bots.gsc" "$bots"
cmp "$kit/payload/iw8mod/lua_addon/ui/LUIRoot.lua" "$bot_ui"
cmp "$kit/payload/iw8mod/version.dll" "$iw8/version.dll"
cmp "$tmp/keep" "$home/settings.conf"
test "$(wc -l < "$home/stops")" -eq 6
check_iw8_stops
for p in "$home"/prefix-* "$cache"/{iw8,mw19}* "$metal/io.siliconium."{mw19,iw8mod}.* "$home/logs"/{iw8,mw19}*; do
  [ ! -e "$p" ] && [ ! -L "$p" ] || { echo "Reset left $p" >&2; exit 1; }
done
test -d "$cache/gptk4"
test -d "$cache/bo7-crossarch-downloads"
test -d "$metal/io.siliconium.mw4.crossarch.mtl1"
test -x "$home/engine/bin/wineserver"
test "$(cat "$game/untouched")" = 1234
test -n "$(ls -A "$tmp/user/.Trash")"
echo 'PASS IW8 and MW19 reset cleans only private Wine, Metal, logs and settings'

# A redirected prefix must never be used for wineboot or server shutdown.
for pfx in "${prefixes_144[@]}"; do ln -s "$game" "$home/$pfx"; done
mkdir -p "$cache/iw8-crossarch-engine/bin"
cp "$home/engine/bin/wineserver" "$cache/iw8-crossarch-engine/bin/"
: > "$home/stops"
: > "$home/boots"
cp "$tmp/iw" "$home/settings.conf"
if run_fixture bootstrap iw8mod play 2>"$tmp/legacy-error"; then exit 1; fi
grep -Fq 'linked Wine prefix' "$tmp/legacy-error"
test ! -s "$home/boots"
run_fixture launch stop
run_fixture uninstall iw8mod
if grep -Fq "|$home/prefix-iw8" "$home/stops"; then exit 1; fi
for pfx in "${prefixes_144[@]}"; do test ! -L "$home/$pfx"; done
test "$(cat "$game/untouched")" = 1234
echo 'PASS linked 1.44 prefixes are never followed'

# Verify MW2019 Steam prefixes stop cleanly and uninstall unlinks Steam symlinks
# without touching prefix-steam's installation or login data.
mkdir -p "$home/prefix-steam/drive_c/Program Files (x86)/Steam" \
  "$home/prefix-steam/drive_c/Program Files (x86)/Common Files/Steam" \
  "$home/prefix-steam/drive_c/users/crossover/AppData/Local/Steam" \
  "$home/prefix-mw19-steam-native/drive_c/Program Files (x86)/Common Files" \
  "$home/prefix-mw19-steam-native/drive_c/users/crossover/AppData/Local" \
  "$home/prefix-mw19-steam-crossarch/drive_c/Program Files (x86)/Common Files" \
  "$home/prefix-mw19-steam-crossarch/drive_c/users/tester/AppData/Local" \
  "$cache/mw19-crossarch-engine/bin"
cp "$home/engine/bin/wineserver" "$cache/mw19-crossarch-engine/bin/"
printf 'steam-keep\n' > "$home/prefix-steam/drive_c/Program Files (x86)/Steam/Steam.exe"
printf 'svc-keep\n' > "$home/prefix-steam/drive_c/Program Files (x86)/Common Files/Steam/steamservice.exe"
printf 'token-keep\n' > "$home/prefix-steam/drive_c/users/crossover/AppData/Local/Steam/local.vdf"
ln -s "$home/prefix-steam/drive_c/Program Files (x86)/Steam" \
  "$home/prefix-mw19-steam-native/drive_c/Program Files (x86)/Steam"
ln -s "$home/prefix-steam/drive_c/Program Files (x86)/Common Files/Steam" \
  "$home/prefix-mw19-steam-native/drive_c/Program Files (x86)/Common Files/Steam"
ln -s "$home/prefix-steam/drive_c/users/crossover/AppData/Local/Steam" \
  "$home/prefix-mw19-steam-native/drive_c/users/crossover/AppData/Local/Steam"
ln -s "$home/prefix-steam/drive_c/Program Files (x86)/Steam" \
  "$home/prefix-mw19-steam-crossarch/drive_c/Program Files (x86)/Steam"
ln -s "$home/prefix-steam/drive_c/Program Files (x86)/Common Files/Steam" \
  "$home/prefix-mw19-steam-crossarch/drive_c/Program Files (x86)/Common Files/Steam"
ln -s "$home/prefix-steam/drive_c/users/crossover/AppData/Local/Steam" \
  "$home/prefix-mw19-steam-crossarch/drive_c/users/tester/AppData/Local/Steam"
touch "$home/logs/mw19-steam.log" "$home/logs/mw19-steam-wineboot.log"
: > "$home/stops"
run_fixture launch stop
grep -Fxq "$home/engine/bin/wineserver|$home/prefix-mw19-steam-native|-k" "$home/stops"
grep -Fxq "$cache/mw19-crossarch-engine/bin/wineserver|$home/prefix-mw19-steam-crossarch|-k" "$home/stops"
: > "$home/stops"
run_fixture uninstall mw19
grep -Fxq "$home/engine/bin/wineserver|$home/prefix-mw19-steam-native|-k" "$home/stops"
grep -Fxq "$cache/mw19-crossarch-engine/bin/wineserver|$home/prefix-mw19-steam-crossarch|-k" "$home/stops"
test ! -e "$home/prefix-mw19-steam-native"
test ! -e "$home/prefix-mw19-steam-crossarch"
test ! -e "$home/logs/mw19-steam.log"
test ! -e "$home/logs/mw19-steam-wineboot.log"
test "$(cat "$home/prefix-steam/drive_c/Program Files (x86)/Steam/Steam.exe")" = "steam-keep"
test "$(cat "$home/prefix-steam/drive_c/Program Files (x86)/Common Files/Steam/steamservice.exe")" = "svc-keep"
test "$(cat "$home/prefix-steam/drive_c/users/crossover/AppData/Local/Steam/local.vdf")" = "token-keep"
# Ensure trashed MW19 Steam prefixes no longer hold live symlinks into prefix-steam.
for trashed in "$tmp/user/.Trash"/prefix-mw19-steam-*; do
  [ -d "$trashed" ] || continue
  test ! -L "$trashed/drive_c/Program Files (x86)/Steam"
  test ! -L "$trashed/drive_c/Program Files (x86)/Common Files/Steam"
  for u in "$trashed"/drive_c/users/*; do
    [ -d "$u" ] || continue
    test ! -L "$u/AppData/Local/Steam"
  done
done
echo 'PASS MW19 Steam prefixes stop, unlink symlinks before Trash, and preserve prefix-steam'
