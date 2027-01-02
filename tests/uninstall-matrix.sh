#!/bin/bash
# Comprehensive isolated temp-SIL_HOME regression matrix for kit/uninstall.sh.
# Stubs wineserver, displaymode, pkill, pgrep, getconf and osascript in a
# private temp PATH so zero host files, apps or running processes are touched.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
sourceKit=${KIT:-$root/kit}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/uninstall-matrix.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

bash -n "$sourceKit/uninstall.sh"

# Build an isolated kit copy and safe command stubs.
app="$tmp/kit"
bin="$tmp/bin"
mkdir -p "$app/tools" "$bin"

cp "$sourceKit/uninstall.sh" "$app/uninstall.sh"
cp "$sourceKit/tools/migrate.sh" "$app/tools/migrate.sh"
cp "$sourceKit/tools/steam-copy.sh" "$app/tools/steam-copy.sh"
if [ -f "$sourceKit/storage-cleanup.sh" ] && [ -f "$sourceKit/tools/storage-cleanup.py" ]; then
  cp "$sourceKit/storage-cleanup.sh" "$app/storage-cleanup.sh"
  cp "$sourceKit/tools/storage-cleanup.py" "$app/tools/storage-cleanup.py"
  chmod 755 "$app/storage-cleanup.sh"
fi
sed 's|/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl|"$kit"/unused-policy-stub|g' \
  "$sourceKit/launch.sh" > "$app/launch.sh"
chmod 755 "$app/uninstall.sh" "$app/launch.sh" "$app/tools/steam-copy.sh"

# Minimal tool stubs sourced at the top of launch.sh (never touching real host).
for stub_sh in dx-redist dl-progress winpath configure-ds4; do
  : > "$app/tools/$stub_sh.sh"
done
printf 'use_wine() { :; }\n' > "$app/tools/game-bundle.sh"

cat > "$bin/wineserver" <<'STUB'
#!/bin/bash
printf '%s|%s|%s\n' "$0" "${WINEPREFIX:-}" "$*" >> "${SIL_HOME:?}/wineserver.log"
exit 0
STUB

cat > "$bin/displaymode" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "${SIL_HOME:?}/displaymode.log"
exit 0
STUB
cp "$bin/displaymode" "$app/tools/displaymode"

cat > "$bin/pkill" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "${SIL_HOME:?}/pkill.log"
exit 1
STUB

cat > "$bin/pgrep" <<'STUB'
#!/bin/bash
exit 1
STUB

cat > "$bin/getconf" <<'STUB'
#!/bin/bash
if [ "${1:-}" = DARWIN_USER_CACHE_DIR ]; then
  printf '%s/darwin-cache/\n' "${SIL_HOME:?}"
  exit 0
fi
exec /usr/bin/getconf "$@"
STUB

cat > "$bin/osascript" <<'STUB'
#!/bin/bash
exit 0
STUB

chmod 755 "$bin/"* "$app/tools/displaymode"

install_fake_engine() {  # <engine_dir>
  mkdir -p "$1/bin"
  cp "$bin/wineserver" "$1/bin/wineserver"
  chmod 755 "$1/bin/wineserver"
}

run_uninstall() {  # <user_home> <sil_home> <arg>
  local uhome=$1 shome=$2 arg=$3
  env -i PATH="$bin:/usr/bin:/bin" HOME="$uhome" SIL_HOME="$shome" \
    SIL_TEST_MODE=1 SIL_STORAGE_TEST_ACTIVE_GAMES=none \
    /bin/bash "$app/uninstall.sh" "$arg" >/dev/null
}

assert_gone() {
  local p=$1
  if [ -e "$p" ] || [ -L "$p" ]; then
    printf 'FAIL: expected removed: %s\n' "$p" >&2
    exit 1
  fi
}

assert_exists() {
  local p=$1
  if [ ! -e "$p" ] && [ ! -L "$p" ]; then
    printf 'FAIL: expected preserved: %s\n' "$p" >&2
    exit 1
  fi
}

# ==============================================================================
# TEST 1: bo2c NEVER removes $home/campaign or $home/campaign/wineserver
# ==============================================================================
t1_user="$tmp/t1-user"
t1_home="$t1_user/Library/Application Support/Siliconium"
t1_game="$tmp/games/bo2c-game"
mkdir -p "$t1_home/campaign/legacy-dir" "$t1_home/prefix-bo2c/drive_c" \
         "$t1_home/prefix-steamless/drive_c" "$t1_home/logs" \
         "$t1_game/Plugins.campaign-off" "$t1_game/players"
install_fake_engine "$t1_home/engine"
ln -s "$t1_home/engine/bin/wineserver" "$t1_home/campaign/wineserver"
printf 'legacy-file\n' > "$t1_home/campaign/old-campaign.txt"
printf 'legacy-nested\n' > "$t1_home/campaign/legacy-dir/data"
printf 'patched-exe\n' > "$t1_game/t6sp.exe"
printf 'original-steam-exe\n' > "$t1_game/t6sp.exe.steam"
printf '202970\n' > "$t1_game/steam_appid.txt"
printf 'plugin-data\n' > "$t1_game/Plugins.campaign-off/mod.dll"
printf 'hw-defaults\n' > "$t1_game/players/hardware.chp"
: > "$t1_game/players/.sil-defaults-hardware"
printf 'player-save-slot1\n' > "$t1_game/players/save.dat"
cat > "$t1_home/settings.conf" <<EOF
BO2C_DIR=$t1_game
BO2_DIR=$tmp/games/bo2-other
EOF

run_uninstall "$t1_user" "$t1_home" bo2c

[ -d "$t1_home/campaign" ]
[ -L "$t1_home/campaign/wineserver" ]
[ "$(readlink "$t1_home/campaign/wineserver")" = "$t1_home/engine/bin/wineserver" ]
assert_gone "$t1_home/campaign/old-campaign.txt"
assert_gone "$t1_home/campaign/legacy-dir"
assert_gone "$t1_home/prefix-bo2c"
assert_gone "$t1_home/prefix-steamless"
[ "$(cat "$t1_game/t6sp.exe")" = "original-steam-exe" ]
assert_gone "$t1_game/t6sp.exe.steam"
assert_gone "$t1_game/steam_appid.txt"
[ -f "$t1_game/Plugins/mod.dll" ]
assert_gone "$t1_game/players/hardware.chp"
assert_gone "$t1_game/players/.sil-defaults-hardware"
[ "$(cat "$t1_game/players/save.dat")" = "player-save-slot1" ]
! grep -q '^BO2C_DIR=' "$t1_home/settings.conf"
grep -Fxq "BO2_DIR=$tmp/games/bo2-other" "$t1_home/settings.conf"
grep -Fq "|$t1_home/prefix-bo2c|-k" "$t1_home/wineserver.log"
echo "PASS 1: bo2c preserves shared campaign/ and campaign/wineserver while restoring original game files"

# ==============================================================================
# TEST 2: Classic per-game resets (waw, bo1, iw4, iw5, iw6)
# ==============================================================================
t2_user="$tmp/t2-user"
t2_home="$t2_user/Library/Application Support/Siliconium"
mkdir -p "$t2_home/logs" "$t2_home/prefix/drive_c" "$t2_home/prefix-iw6/drive_c" \
         "$t2_home/engine/lib64" \
         "$t2_home/cache/t4" "$t2_home/cache/bo1" "$t2_home/cache/bo1-mp" \
         "$t2_home/cache/iw4" "$t2_home/cache/iw5" "$t2_home/cache/keep-other"
install_fake_engine "$t2_home/engine"
printf 'dxvk\n' > "$t2_home/cache/plutonium-bootstrapper-win32.dxvk-cache"
printf 's0\n' > "$t2_home/engine/lib64/mvkcache.bin.0"
printf 's1\n' > "$t2_home/engine/lib64/mvkcache.bin.1"
printf 'keep\n' > "$t2_home/cache/keep-other/sentinel"

for g in waw bo1 iw4 iw5 iw6; do
  mkdir -p "$tmp/games/$g/saves"
  printf 'save-%s\n' "$g" > "$tmp/games/$g/saves/profile.sav"
done

cat > "$t2_home/settings.conf" <<EOF
WAW_DIR=$tmp/games/waw
BO1_DIR=$tmp/games/bo1
IW4_DIR=$tmp/games/iw4
IW5_DIR=$tmp/games/iw5
IW6_DIR=$tmp/games/iw6
IW6_ASYNC=1
IW6_FRAME_PACING=1
IW6_MAXFPS=120
IW6_TUNE=1
IW6_GPU_ID=0
KEEP_SETTING=yes
EOF

# waw
run_uninstall "$t2_user" "$t2_home" waw
assert_gone "$t2_home/cache/t4"
! grep -q '^WAW_DIR=' "$t2_home/settings.conf"
assert_exists "$t2_home/cache/bo1"
assert_exists "$t2_home/cache/bo1-mp"
assert_exists "$t2_home/cache/iw4"
assert_exists "$t2_home/cache/iw5"
assert_exists "$t2_home/prefix-iw6"
[ "$(cat "$tmp/games/waw/saves/profile.sav")" = "save-waw" ]

# bo1
run_uninstall "$t2_user" "$t2_home" bo1
assert_gone "$t2_home/cache/bo1"
assert_gone "$t2_home/cache/bo1-mp"
assert_gone "$t2_home/cache/plutonium-bootstrapper-win32.dxvk-cache"
assert_gone "$t2_home/engine/lib64/mvkcache.bin.0"
assert_gone "$t2_home/engine/lib64/mvkcache.bin.1"
! grep -q '^BO1_DIR=' "$t2_home/settings.conf"
assert_exists "$t2_home/cache/iw4"
assert_exists "$t2_home/cache/iw5"
[ "$(cat "$tmp/games/bo1/saves/profile.sav")" = "save-bo1" ]

# iw4
run_uninstall "$t2_user" "$t2_home" iw4
assert_gone "$t2_home/cache/iw4"
! grep -q '^IW4_DIR=' "$t2_home/settings.conf"
assert_exists "$t2_home/cache/iw5"
[ "$(cat "$tmp/games/iw4/saves/profile.sav")" = "save-iw4" ]

# iw5
run_uninstall "$t2_user" "$t2_home" iw5
assert_gone "$t2_home/cache/iw5"
! grep -q '^IW5_DIR=' "$t2_home/settings.conf"
assert_exists "$t2_home/prefix-iw6"
[ "$(cat "$tmp/games/iw5/saves/profile.sav")" = "save-iw5" ]

# iw6
: > "$t2_home/wineserver.log"
run_uninstall "$t2_user" "$t2_home" iw6
assert_gone "$t2_home/prefix-iw6"
for k in IW6_DIR IW6_ASYNC IW6_FRAME_PACING IW6_MAXFPS IW6_TUNE IW6_GPU_ID; do
  ! grep -q "^$k=" "$t2_home/settings.conf"
done
grep -Fxq 'KEEP_SETTING=yes' "$t2_home/settings.conf"
grep -Fq "|$t2_home/prefix-iw6|-k" "$t2_home/wineserver.log"
grep -Fq "|$t2_home/prefix-iw6|-w" "$t2_home/wineserver.log"
[ "$(cat "$t2_home/cache/keep-other/sentinel")" = "keep" ]
[ "$(cat "$tmp/games/iw6/saves/profile.sav")" = "save-iw6" ]
echo "PASS 2: classic per-game resets (waw, bo1, iw4, iw5, iw6) clear only target caches/prefixes and preserve game folders"

# ==============================================================================
# TEST 3: DX12 per-game resets (bo6, bo7, mw4, mw19, coldwar, iw8mod)
# ==============================================================================
t3_user="$tmp/t3-user"
t3_home="$t3_user/Library/Application Support/Siliconium"
t3_metal="$t3_home/darwin-cache"
mkdir -p "$t3_home/logs" "$t3_home/cache/gptk4" "$t3_home/cache/bo7-crossarch-downloads" \
         "$t3_home/cache/crossarch-base/wine-macfixes-test" "$t3_metal"
install_fake_engine "$t3_home/engine"
printf 'gptk4-user-import\n' > "$t3_home/cache/gptk4/D3DMetal.framework"
printf 'shared-wine12-archive\n' > "$t3_home/cache/bo7-crossarch-downloads/wine12.tar.xz"
printf 'shared-base-sig\n' > "$t3_home/cache/crossarch-base/wine-macfixes-test/.sil-base-sig"

for g in bo6 bo7 mw4 mw19 coldwar iw8mod iw8x; do
  mkdir -p "$tmp/games/dx12-$g/players"
  printf 'dx12-save-%s\n' "$g" > "$tmp/games/dx12-$g/players/savegame.svg"
done

# Populate bo6 artifacts
mkdir -p "$t3_home/prefix-bo6-crossarch/drive_c" "$t3_home/prefix-bo6-steam-crossarch/drive_c" \
         "$t3_home/cache/bo6-crossarch" "$t3_home/cache/bo6-crossarch-engine.old" \
         "$t3_home/logs/bo6" "$t3_metal/io.siliconium.bo6.crossarch.mtl4.os27"
install_fake_engine "$t3_home/cache/bo6-crossarch-engine"
printf '99999\n' > "$t3_home/cache/bo6-crossarch-engine.pid"
touch "$t3_home/logs/bo6.log" "$t3_home/logs/bo6-wineboot.log" "$t3_home/logs/bo6-crossarch-wineboot.log"

# Populate mwii / mwiii / vanguard artifacts
for iw_g in mwii mwiii vanguard; do
  mkdir -p "$tmp/games/dx12-$iw_g/players" \
           "$t3_home/prefix-$iw_g-crossarch/drive_c" "$t3_home/prefix-$iw_g-native/drive_c" \
           "$t3_home/cache/$iw_g-crossarch" "$t3_home/cache/$iw_g-native" \
           "$t3_home/logs/$iw_g" "$t3_metal/io.siliconium.$iw_g.crossarch.mtl1.os27"
  printf 'dx12-save-%s\n' "$iw_g" > "$tmp/games/dx12-$iw_g/players/savegame.svg"
  install_fake_engine "$t3_home/cache/$iw_g-crossarch-engine"
  install_fake_engine "$t3_home/cache/$iw_g-native-engine"
  touch "$t3_home/logs/$iw_g.log" "$t3_home/logs/$iw_g-wineboot.log" "$t3_home/logs/$iw_g-crossarch-wineboot.log"
done

# Populate bo7 artifacts (including all wineboot log patterns)
mkdir -p "$t3_home/prefix-bo7-native/drive_c" "$t3_home/prefix-bo7-crossarch/drive_c" \
         "$t3_home/prefix-bo7-fex" "$t3_home/prefix-bo7-fex.linuxhost-home" \
         "$t3_home/cache/bo7-native" "$t3_home/cache/bo7-crossarch" \
         "$t3_home/cache/bo7-kronos-wine" "$t3_home/logs/bo7-kronos" \
         "$t3_metal/io.siliconium.bo7.crossarch.mtl4.os27" "$t3_metal/io.siliconium.bo7.rosetta.mtl3"
install_fake_engine "$t3_home/cache/bo7-native-engine"
install_fake_engine "$t3_home/cache/bo7-crossarch-engine"
touch "$t3_home/logs/bo7-kronos.log" "$t3_home/logs/bo7-kronos-wineboot.log" \
      "$t3_home/logs/bo7-kronos-crossarch-wineboot.log" \
      "$t3_home/logs/bo7-wineboot.log" "$t3_home/logs/bo7-crossarch-wineboot.log"

# Populate mw4 artifacts
mkdir -p "$t3_home/prefix-mw4-crossarch/drive_c" "$t3_home/cache/mw4-crossarch" \
         "$t3_home/logs/mw4" "$t3_metal/io.siliconium.mw4.crossarch.mtl4.os27"
install_fake_engine "$t3_home/cache/mw4-crossarch-engine"
touch "$t3_home/logs/mw4.log" "$t3_home/logs/mw4-wineboot.log" "$t3_home/logs/mw4-crossarch-wineboot.log"

# Populate mw19 artifacts
mkdir -p "$t3_home/prefix-mw19-native/drive_c" "$t3_home/prefix-mw19-crossarch/drive_c" \
         "$t3_home/cache/mw19-native" "$t3_home/cache/mw19-crossarch" \
         "$t3_home/logs/mw19" \
         "$t3_metal/io.siliconium.mw19.rosetta.mtl3" "$t3_metal/io.siliconium.mw19.crossarch.mtl4"
install_fake_engine "$t3_home/cache/mw19-native-engine"
install_fake_engine "$t3_home/cache/mw19-crossarch-engine"
touch "$t3_home/logs/mw19.log" "$t3_home/logs/mw19-wineboot.log" "$t3_home/logs/mw19-crossarch-wineboot.log"

# Populate coldwar artifacts (including Steam prefix, .t9-previous and .t9-recovered-*)
mkdir -p "$t3_home/prefix-coldwar-crossarch/drive_c" "$t3_home/prefix-coldwar-native/drive_c" \
         "$t3_home/prefix-coldwar-steam-crossarch/drive_c/Program Files (x86)" \
         "$t3_home/prefix-coldwar-steam-crossarch/drive_c/users/crossover/AppData/Local" \
         "$t3_home/prefix-steam/drive_c/Program Files (x86)/Steam" \
         "$t3_home/prefix-steam/drive_c/users/crossover/AppData/Local/Steam" \
         "$t3_home/cache/coldwar-crossarch" "$t3_home/t9mod" "$t3_home/cache/t9mod" \
         "$t3_home/.t9-previous" "$t3_home/.t9-recovered-20261218-120000" \
         "$t3_home/.t9-recovered-20261218-130000" "$t3_home/logs/coldwar" \
         "$t3_metal/io.siliconium.coldwar.crossarch.mtl4.os27"
ln -s "$t3_home/prefix-steam/drive_c/Program Files (x86)/Steam" \
      "$t3_home/prefix-coldwar-steam-crossarch/drive_c/Program Files (x86)/Steam"
ln -s "$t3_home/prefix-steam/drive_c/users/crossover/AppData/Local/Steam" \
      "$t3_home/prefix-coldwar-steam-crossarch/drive_c/users/crossover/AppData/Local/Steam"
printf 'keep-steam\n' > "$t3_home/prefix-steam/drive_c/Program Files (x86)/Steam/Steam.exe"
install_fake_engine "$t3_home/cache/coldwar-crossarch-engine"
touch "$t3_home/logs/coldwar.log" "$t3_home/logs/coldwar-wineboot.log" "$t3_home/logs/coldwar-crossarch-wineboot.log" "$t3_home/logs/coldwar-steam-crossarch.log"

# Populate iw8mod artifacts
mkdir -p "$t3_home/prefix-iw8/drive_c" "$t3_home/prefix-iw8-144/drive_c" \
         "$t3_home/prefix-iw8-crossarch/drive_c" "$t3_home/prefix-iw8-crossarch-144/drive_c" \
         "$t3_home/prefix-iw8-fex" "$t3_home/prefix-iw8-fex.linuxhost-home" \
         "$t3_home/prefix-iw8-fex-144" "$t3_home/prefix-iw8-fex-144.linuxhost-home" \
         "$t3_home/cache/iw8-gptk4" "$t3_home/cache/iw8-crossarch" \
         "$t3_home/cache/iw8-engine" "$t3_home/cache/iw8-fex-engine" \
         "$t3_home/logs/iw8-linuxhost" "$t3_home/logs/iw8-gptk4" \
         "$t3_metal/io.siliconium.iw8mod.crossarch.mtl4" \
         "$t3_metal/io.siliconium.iw8mod.144.crossarch.mtl4" \
         "$t3_metal/io.siliconium.iw8.legacy.mtl3"
install_fake_engine "$t3_home/cache/iw8-gptk4-engine"
install_fake_engine "$t3_home/cache/iw8-crossarch-engine"
touch "$t3_home/logs/iw8mod.log" "$t3_home/logs/iw8mod-wineboot.log" "$t3_home/logs/iw8mod-crossarch-wineboot.log"

# Populate iw8x artifacts
mkdir -p "$t3_home/prefix-iw8x-crossarch/drive_c" "$t3_home/cache/iw8x-crossarch" \
         "$t3_home/iw8x" "$t3_home/logs/iw8x" \
         "$t3_metal/io.siliconium.iw8x.crossarch.mtl0.os27"
install_fake_engine "$t3_home/cache/iw8x-crossarch-engine"
touch "$t3_home/logs/iw8x.log" "$t3_home/logs/iw8x-install.log" "$t3_home/logs/iw8x-crossarch-wineboot.log"

cat > "$t3_home/settings.conf" <<EOF
OWN_BO6_DIR=$tmp/games/dx12-bo6
BO6_STEAM_DIR=$tmp/games/steam-bo6
BO6_METALFX=1
STEAM_BO6_DISPLAY_MODE=1
OWN_MWII_DIR=$tmp/games/dx12-mwii
MWII_ENGINE=crossarch
STEAM_MWII_MAXFPS=120
OWN_MWIII_DIR=$tmp/games/dx12-mwiii
MWIII_ENGINE=crossarch
STEAM_MWIII_MAXFPS=120
OWN_VANGUARD_DIR=$tmp/games/dx12-vanguard
VANGUARD_ENGINE=crossarch
STEAM_VANGUARD_MAXFPS=120
BO7_ENGINE=crossarch
BO7_FRAMEGEN=2
STEAM_BO7_MAXFPS=120
OWN_MW4_DIR=$tmp/games/dx12-mw4
MW4_METALFX=1
STEAM_MW4_DISPLAY_MODE=1
OWN_MW19_DIR=$tmp/games/dx12-mw19
MW19_ENGINE=crossarch
STEAM_MW19_HUD=1
OWN_COLDWAR_DIR=$tmp/games/dx12-coldwar
COLDWAR_METALFX=1
STEAM_COLDWAR_HUD=1
IW8MOD_DIR=$tmp/games/dx12-iw8mod
IW8MOD_ENGINE=crossarch
IW8X_DIR=$tmp/games/dx12-iw8x
IW8X_HUD=1
KEEP_GLOBAL=1
EOF

# 3A: bo6 (clears both Own + Steam prefixes, preserves OWN_BO6_DIR and BO6_STEAM_DIR)
run_uninstall "$t3_user" "$t3_home" bo6
for p in "$t3_home/prefix-bo6-crossarch" "$t3_home/prefix-bo6-steam-crossarch" "$t3_home/cache/bo6-crossarch" \
         "$t3_home/cache/bo6-crossarch-engine" "$t3_home/cache/bo6-crossarch-engine.old" \
         "$t3_home/cache/bo6-crossarch-engine.pid" "$t3_home/logs/bo6" \
         "$t3_home/logs/bo6.log" "$t3_home/logs/bo6-wineboot.log" \
         "$t3_home/logs/bo6-crossarch-wineboot.log" \
         "$t3_metal/io.siliconium.bo6.crossarch.mtl4.os27"; do
  assert_gone "$p"
done
! grep -q '^BO6_METALFX=' "$t3_home/settings.conf"
! grep -q '^STEAM_BO6_' "$t3_home/settings.conf"
grep -Fxq "OWN_BO6_DIR=$tmp/games/dx12-bo6" "$t3_home/settings.conf"
grep -Fxq "BO6_STEAM_DIR=$tmp/games/steam-bo6" "$t3_home/settings.conf"
assert_exists "$t3_home/prefix-bo7-crossarch"
assert_exists "$t3_home/cache/bo7-crossarch-downloads/wine12.tar.xz"
assert_exists "$t3_home/cache/crossarch-base/wine-macfixes-test/.sil-base-sig"
assert_exists "$t3_home/cache/gptk4/D3DMetal.framework"

# 3A2: mwii, mwiii, vanguard
for iw_spec in "mwii:MWII" "mwiii:MWIII" "vanguard:VANGUARD"; do
  iw_g=${iw_spec%%:*}
  iw_P=${iw_spec##*:}
  run_uninstall "$t3_user" "$t3_home" "$iw_g"
  for p in "$t3_home/prefix-$iw_g-crossarch" "$t3_home/prefix-$iw_g-native" \
           "$t3_home/cache/$iw_g-crossarch" "$t3_home/cache/$iw_g-native" \
           "$t3_home/cache/$iw_g-crossarch-engine" "$t3_home/cache/$iw_g-native-engine" \
           "$t3_home/logs/$iw_g" "$t3_home/logs/$iw_g.log" \
           "$t3_home/logs/$iw_g-wineboot.log" "$t3_home/logs/$iw_g-crossarch-wineboot.log" \
           "$t3_metal/io.siliconium.$iw_g.crossarch.mtl1.os27"; do
    assert_gone "$p"
  done
  ! grep -q "^${iw_P}_" "$t3_home/settings.conf"
  ! grep -q "^STEAM_${iw_P}_" "$t3_home/settings.conf"
  grep -Fxq "OWN_${iw_P}_DIR=$tmp/games/dx12-$iw_g" "$t3_home/settings.conf"
  [ "$(cat "$tmp/games/dx12-$iw_g/players/savegame.svg")" = "dx12-save-$iw_g" ]
done

# 3B: bo7 (MUST preserve cache/bo7-crossarch-downloads AND remove all BO7 wineboot logs)
run_uninstall "$t3_user" "$t3_home" bo7
for p in "$t3_home/prefix-bo7-native" "$t3_home/prefix-bo7-crossarch" \
         "$t3_home/prefix-bo7-fex" "$t3_home/prefix-bo7-fex.linuxhost-home" \
         "$t3_home/cache/bo7-native" "$t3_home/cache/bo7-native-engine" \
         "$t3_home/cache/bo7-crossarch" "$t3_home/cache/bo7-crossarch-engine" \
         "$t3_home/cache/bo7-kronos-wine" "$t3_home/logs/bo7-kronos" \
         "$t3_home/logs/bo7-kronos.log" "$t3_home/logs/bo7-kronos-wineboot.log" \
         "$t3_home/logs/bo7-kronos-crossarch-wineboot.log" \
         "$t3_home/logs/bo7-wineboot.log" "$t3_home/logs/bo7-crossarch-wineboot.log" \
         "$t3_metal/io.siliconium.bo7.crossarch.mtl4.os27" \
         "$t3_metal/io.siliconium.bo7.rosetta.mtl3"; do
  assert_gone "$p"
done
! grep -q '^BO7_' "$t3_home/settings.conf"
! grep -q '^STEAM_BO7_' "$t3_home/settings.conf"
[ "$(cat "$t3_home/cache/bo7-crossarch-downloads/wine12.tar.xz")" = "shared-wine12-archive" ]
[ "$(cat "$t3_home/cache/gptk4/D3DMetal.framework")" = "gptk4-user-import" ]
assert_exists "$t3_home/cache/crossarch-base/wine-macfixes-test/.sil-base-sig"
assert_exists "$t3_home/prefix-mw4-crossarch"

# 3C: mw4
run_uninstall "$t3_user" "$t3_home" mw4
for p in "$t3_home/prefix-mw4-crossarch" "$t3_home/cache/mw4-crossarch" \
         "$t3_home/cache/mw4-crossarch-engine" "$t3_home/logs/mw4" \
         "$t3_home/logs/mw4.log" "$t3_home/logs/mw4-wineboot.log" \
         "$t3_home/logs/mw4-crossarch-wineboot.log" \
         "$t3_metal/io.siliconium.mw4.crossarch.mtl4.os27"; do
  assert_gone "$p"
done
! grep -q '^MW4_' "$t3_home/settings.conf"
! grep -q '^STEAM_MW4_' "$t3_home/settings.conf"
grep -Fxq "OWN_MW4_DIR=$tmp/games/dx12-mw4" "$t3_home/settings.conf"
assert_exists "$t3_home/prefix-mw19-crossarch"

# 3D: mw19
run_uninstall "$t3_user" "$t3_home" mw19
for p in "$t3_home/prefix-mw19-native" "$t3_home/prefix-mw19-crossarch" \
         "$t3_home/cache/mw19-native" "$t3_home/cache/mw19-native-engine" \
         "$t3_home/cache/mw19-crossarch" "$t3_home/cache/mw19-crossarch-engine" \
         "$t3_home/logs/mw19" "$t3_home/logs/mw19.log" \
         "$t3_home/logs/mw19-wineboot.log" "$t3_home/logs/mw19-crossarch-wineboot.log" \
         "$t3_metal/io.siliconium.mw19.rosetta.mtl3" \
         "$t3_metal/io.siliconium.mw19.crossarch.mtl4"; do
  assert_gone "$p"
done
! grep -q '^MW19_' "$t3_home/settings.conf"
! grep -q '^STEAM_MW19_' "$t3_home/settings.conf"
grep -Fxq "OWN_MW19_DIR=$tmp/games/dx12-mw19" "$t3_home/settings.conf"
assert_exists "$t3_home/prefix-coldwar-crossarch"

# 3E: coldwar (MUST remove Steam prefix without touching prefix-steam, plus .t9-previous and all .t9-recovered-* directories)
run_uninstall "$t3_user" "$t3_home" coldwar
for p in "$t3_home/prefix-coldwar-crossarch" "$t3_home/prefix-coldwar-steam-crossarch" "$t3_home/prefix-coldwar-native" \
         "$t3_home/cache/coldwar-crossarch" "$t3_home/cache/coldwar-crossarch-engine" \
         "$t3_home/t9mod" "$t3_home/cache/t9mod" \
         "$t3_home/.t9-previous" \
         "$t3_home/.t9-recovered-20261218-120000" \
         "$t3_home/.t9-recovered-20261218-130000" \
         "$t3_home/logs/coldwar" "$t3_home/logs/coldwar.log" \
         "$t3_home/logs/coldwar-wineboot.log" "$t3_home/logs/coldwar-crossarch-wineboot.log" \
         "$t3_home/logs/coldwar-steam-crossarch.log" \
         "$t3_metal/io.siliconium.coldwar.crossarch.mtl4.os27"; do
  assert_gone "$p"
done
assert_exists "$t3_home/prefix-steam/drive_c/Program Files (x86)/Steam/Steam.exe"
! grep -q '^COLDWAR_' "$t3_home/settings.conf"
! grep -q '^STEAM_COLDWAR_' "$t3_home/settings.conf"
grep -Fxq "OWN_COLDWAR_DIR=$tmp/games/dx12-coldwar" "$t3_home/settings.conf"
assert_exists "$t3_home/cache/crossarch-base/wine-macfixes-test/.sil-base-sig"
assert_exists "$t3_home/prefix-iw8-crossarch"

# 3F: iw8mod
run_uninstall "$t3_user" "$t3_home" iw8mod
for p in "$t3_home/prefix-iw8" "$t3_home/prefix-iw8-144" \
         "$t3_home/prefix-iw8-crossarch" "$t3_home/prefix-iw8-crossarch-144" \
         "$t3_home/prefix-iw8-fex" "$t3_home/prefix-iw8-fex.linuxhost-home" \
         "$t3_home/prefix-iw8-fex-144" "$t3_home/prefix-iw8-fex-144.linuxhost-home" \
         "$t3_home/cache/iw8-gptk4" "$t3_home/cache/iw8-gptk4-engine" \
         "$t3_home/cache/iw8-crossarch" "$t3_home/cache/iw8-crossarch-engine" \
         "$t3_home/cache/iw8-engine" "$t3_home/cache/iw8-fex-engine" \
         "$t3_home/logs/iw8-linuxhost" "$t3_home/logs/iw8-gptk4" \
         "$t3_home/logs/iw8mod.log" "$t3_home/logs/iw8mod-wineboot.log" \
         "$t3_home/logs/iw8mod-crossarch-wineboot.log" \
         "$t3_metal/io.siliconium.iw8mod.crossarch.mtl4" \
         "$t3_metal/io.siliconium.iw8mod.144.crossarch.mtl4" \
         "$t3_metal/io.siliconium.iw8.legacy.mtl3"; do
  assert_gone "$p"
done
! grep -q '^IW8MOD_' "$t3_home/settings.conf"
assert_exists "$t3_home/cache/crossarch-base/wine-macfixes-test/.sil-base-sig"
assert_exists "$t3_home/prefix-iw8x-crossarch"
assert_exists "$t3_metal/io.siliconium.iw8x.crossarch.mtl0.os27"
! grep -Fq "|$t3_home/prefix-iw8x-crossarch|-k" "$t3_home/wineserver.log"

# 3G: iw8x
run_uninstall "$t3_user" "$t3_home" iw8x
for p in "$t3_home/prefix-iw8x-crossarch" "$t3_home/cache/iw8x-crossarch" \
         "$t3_home/cache/iw8x-crossarch-engine" "$t3_home/iw8x" \
         "$t3_home/logs/iw8x" "$t3_home/logs/iw8x.log" "$t3_home/logs/iw8x-install.log" \
         "$t3_home/logs/iw8x-crossarch-wineboot.log" \
         "$t3_metal/io.siliconium.iw8x.crossarch.mtl0.os27"; do
  assert_gone "$p"
done
! grep -q '^IW8X_' "$t3_home/settings.conf"
grep -Fxq 'KEEP_GLOBAL=1' "$t3_home/settings.conf"

# Every user game folder, save file, shared wine12 download cache, and GPTK4 import stayed intact.
# After the last CrossArch game (iw8x) is removed, unused cache/crossarch-base is cleaned up.
assert_gone "$t3_home/cache/crossarch-base"
[ "$(cat "$t3_home/cache/bo7-crossarch-downloads/wine12.tar.xz")" = "shared-wine12-archive" ]
[ "$(cat "$t3_home/cache/gptk4/D3DMetal.framework")" = "gptk4-user-import" ]
[ -s "$t3_home/pkill.log" ]
[ -n "$(ls -A "$t3_user/.Trash")" ]
for g in bo6 bo7 mw4 mw19 coldwar iw8mod iw8x; do
  [ "$(cat "$tmp/games/dx12-$g/players/savegame.svg")" = "dx12-save-$g" ]
done
echo "PASS 3: DX12 per-game resets (bo6, bo7, mw4, mw19, coldwar, iw8mod, iw8x) clear expected state and preserve bo7-crossarch-downloads, gptk4 and saves"

# ==============================================================================
# TEST 4: uninstall.sh all removes prefix-iw6 & battlenet while preserving
#         user-imported cache/gptk4, BO3 settings, Steam/Battle.net prefixes & game folders
# ==============================================================================
t4_user="$tmp/t4-user"
t4_home="$t4_user/Library/Application Support/Siliconium"
t4_metal="$t4_home/darwin-cache"
mkdir -p "$t4_home/prefix/drive_c" "$t4_home/prefix-iw6/drive_c" \
         "$t4_home/battlenet/engine" "$t4_home/prefix-steam/drive_c" \
         "$t4_home/prefix-battlenet/drive_c" \
         "$t4_home/prefix-bo6-crossarch/drive_c" "$t4_home/prefix-bo6-steam-crossarch/drive_c" \
         "$t4_home/prefix-bo7-crossarch/drive_c" \
         "$t4_home/prefix-mwii-crossarch/drive_c" "$t4_home/prefix-mwii-native/drive_c" \
         "$t4_home/prefix-mwiii-crossarch/drive_c" "$t4_home/prefix-vanguard-crossarch/drive_c" \
         "$t4_home/prefix-mw4-crossarch/drive_c" "$t4_home/prefix-coldwar-crossarch/drive_c" \
         "$t4_home/prefix-mw19-native/drive_c" "$t4_home/prefix-iw8/drive_c" \
         "$t4_home/prefix-iw8x-crossarch/drive_c" \
         "$t4_home/t9mod" "$t4_home/logs" "$t4_home/downloads" \
         "$t4_home/cache/gptk4" "$t4_home/cache/bo7-crossarch-downloads" \
         "$t4_home/cache/crossarch-base/wine-macfixes-test" \
         "$t4_home/cache/t4" "$t4_home/cache/.hidden-cache" \
         "$t4_metal/io.siliconium.bo6.crossarch.mtl4" \
         "$t4_metal/io.siliconium.bo7.crossarch.mtl4" \
         "$t4_metal/io.siliconium.mwii.crossarch.mtl1" \
         "$t4_metal/io.siliconium.mwiii.crossarch.mtl1" \
         "$t4_metal/io.siliconium.vanguard.crossarch.mtl1" \
         "$t4_metal/io.siliconium.mw4.crossarch.mtl4" \
         "$t4_metal/io.siliconium.coldwar.crossarch.mtl4" \
         "$t4_metal/io.siliconium.mw19.rosetta.mtl3" \
         "$t4_metal/io.siliconium.iw8mod.crossarch.mtl4" \
         "$t4_metal/io.siliconium.iw8mod.144.crossarch.mtl4" \
         "$t4_metal/io.siliconium.iw8x.crossarch.mtl0"
install_fake_engine "$t4_home/engine"
mkdir -p "$t4_home/cod3/native/SLUS-21426_5E843024" "$t4_home/cod3/memcards"
echo native > "$t4_home/cod3/native/SLUS-21426_5E843024/campaign.ps2"
echo fallback > "$t4_home/cod3/memcards/Mcd001.ps2"
printf 'imported-gptk4\n' > "$t4_home/cache/gptk4/D3DMetal.framework"
printf 'keep-steam-lib\n' > "$t4_home/prefix-steam/drive_c/steam-marker"
printf 'keep-bnet-lib\n' > "$t4_home/prefix-battlenet/drive_c/bnet-marker"
cat > "$t4_home/settings.conf" <<EOF
BO3_CLIENT=mac
COD3_RUNTIME=pcsx2
COD3_SEARCH_ISO=0
OWN_COD3_ISO=$tmp/games/cod3.iso
BO1_DIR=$tmp/games/bo1
MW4_METALFX=1
EOF

run_uninstall "$t4_user" "$t4_home" all

for p in "$t4_home/engine" "$t4_home/prefix" "$t4_home/prefix-iw6" "$t4_home/battlenet" \
         "$t4_home/prefix-bo6-crossarch" "$t4_home/prefix-bo6-steam-crossarch" "$t4_home/prefix-bo7-crossarch" \
         "$t4_home/prefix-mwii-crossarch" "$t4_home/prefix-mwii-native" \
         "$t4_home/prefix-mwiii-crossarch" "$t4_home/prefix-vanguard-crossarch" \
         "$t4_home/prefix-mw4-crossarch" "$t4_home/prefix-coldwar-crossarch" \
         "$t4_home/prefix-mw19-native" "$t4_home/prefix-iw8" "$t4_home/prefix-iw8x-crossarch" \
         "$t4_home/t9mod" "$t4_home/logs" "$t4_home/downloads" \
         "$t4_home/cache/bo7-crossarch-downloads" "$t4_home/cache/crossarch-base" "$t4_home/cache/t4" \
         "$t4_home/cache/.hidden-cache" \
         "$t4_metal/io.siliconium.bo6.crossarch.mtl4" \
         "$t4_metal/io.siliconium.bo7.crossarch.mtl4" \
         "$t4_metal/io.siliconium.mwii.crossarch.mtl1" \
         "$t4_metal/io.siliconium.mwiii.crossarch.mtl1" \
         "$t4_metal/io.siliconium.vanguard.crossarch.mtl1" \
         "$t4_metal/io.siliconium.mw4.crossarch.mtl4" \
         "$t4_metal/io.siliconium.coldwar.crossarch.mtl4" \
         "$t4_metal/io.siliconium.mw19.rosetta.mtl3" \
         "$t4_metal/io.siliconium.iw8mod.crossarch.mtl4" \
         "$t4_metal/io.siliconium.iw8mod.144.crossarch.mtl4" \
         "$t4_metal/io.siliconium.iw8x.crossarch.mtl0"; do
  assert_gone "$p"
done

# Preserved across full reset:
[ "$(cat "$t4_home/cache/gptk4/D3DMetal.framework")" = "imported-gptk4" ]
[ "$(cat "$t4_home/prefix-steam/drive_c/steam-marker")" = "keep-steam-lib" ]
[ "$(cat "$t4_home/prefix-battlenet/drive_c/bnet-marker")" = "keep-bnet-lib" ]
grep -Fxq 'BO3_CLIENT=mac' "$t4_home/settings.conf"
grep -Fxq 'COD3_RUNTIME=pcsx2' "$t4_home/settings.conf"
grep -Fxq 'COD3_SEARCH_ISO=0' "$t4_home/settings.conf"
grep -Fxq "OWN_COD3_ISO=$tmp/games/cod3.iso" "$t4_home/settings.conf"
grep -Fxq native "$t4_home/cod3/native/SLUS-21426_5E843024/campaign.ps2"
grep -Fxq fallback "$t4_home/cod3/memcards/Mcd001.ps2"
! grep -q '^BO1_DIR=' "$t4_home/settings.conf"
! grep -q '^MW4_METALFX=' "$t4_home/settings.conf"
grep -Fq "|$t4_home/prefix-iw6|-k" "$t4_home/wineserver.log"
grep -Fq "|$t4_home/prefix-battlenet|-k" "$t4_home/wineserver.log"
grep -Fxq 'restore' "$t4_home/displaymode.log"
for g in bo6 bo7 mw4 mw19 coldwar iw8mod; do
  [ "$(cat "$tmp/games/dx12-$g/players/savegame.svg")" = "dx12-save-$g" ]
done
echo "PASS 4: uninstall.sh all removes prefix-iw6 and battlenet while preserving cache/gptk4, BO3 settings and user games"

# ==============================================================================
# TEST 5: Symlink safety guards & non-default SIL_HOME process/cache isolation
# ==============================================================================
t5_user="$tmp/t5-user"
t5_custom="$tmp/t5-custom-sil-home"
t5_external_metal="$tmp/t5-other-darwin-cache"
mkdir -p "$t5_custom/logs" "$t5_custom/cache" "$t5_external_metal/io.siliconium.bo6.crossarch.mtl4" \
         "$t5_custom/prefix-bo6-crossarch/drive_c"

# Override getconf to return a path outside SIL_HOME for this isolation check.
bin5="$tmp/bin5"
cp -R "$bin" "$bin5"
cat > "$bin5/getconf" <<STUB
#!/bin/bash
[ "\${1:-}" = DARWIN_USER_CACHE_DIR ] && { printf '%s/\n' "$t5_external_metal"; exit 0; }
exec /usr/bin/getconf "\$@"
STUB
chmod 755 "$bin5/getconf"

env -i PATH="$bin5:/usr/bin:/bin" HOME="$t5_user" SIL_HOME="$t5_custom" \
  /bin/bash "$app/uninstall.sh" bo6 >/dev/null
assert_gone "$t5_custom/prefix-bo6-crossarch"
assert_exists "$t5_external_metal/io.siliconium.bo6.crossarch.mtl4"
assert_gone "$t5_custom/pkill.log"

# Redirected cache symlink must be refused by all DX12 resets.
t5_sym="$tmp/t5-sym-home"
t5_real_cache="$tmp/t5-real-cache"
mkdir -p "$t5_sym/logs" "$t5_real_cache"
ln -s "$t5_real_cache" "$t5_sym/cache"
for target in bo6 bo7 mw4 mw19 mwii mwiii vanguard coldwar iw8mod iw8x; do
  if env -i PATH="$bin:/usr/bin:/bin" HOME="$t5_user" SIL_HOME="$t5_sym" \
     /bin/bash "$app/uninstall.sh" "$target" >/dev/null 2>"$tmp/sym.err"; then
    printf 'FAIL: %s accepted symlinked cache\n' "$target" >&2
    exit 1
  fi
  grep -Fq 'symbolic link' "$tmp/sym.err"
done
echo "PASS 5: symlink guards and non-default SIL_HOME process/cache isolation verified"

# ==============================================================================
# TEST 6: Remaining targets (bo2, boiii, bo2s, cod4x, iw6x, s1x, iw7mod, horizonmw, usage)
# ==============================================================================
t6_user="$tmp/t6-user"
t6_home="$t6_user/Library/Application Support/Siliconium"
mkdir -p "$t6_home/logs" "$t6_home/prefix-steam/drive_c" \
         "$t6_home/cod4x/Call of Duty 4" \
         "$t6_home/mods/iw7mod" "$t6_home/iw7mod/IW/iw7-mod" \
         "$t6_home/mods/horizonmw" "$t6_home/horizonmw/MWR/players2" \
         "$tmp/games/iw6x/players2" "$tmp/games/s1x/players2"
install_fake_engine "$t6_home/engine"
printf 'iw7-save\n' > "$t6_home/iw7mod/IW/iw7-mod/profile.dat"
printf 'hmw-cfg\n' > "$t6_home/horizonmw/MWR/players2/config_mp.cfg"
printf 'iw6x-cfg\n' > "$tmp/games/iw6x/players2/config_mp.cfg"
printf 's1x-cfg\n' > "$tmp/games/s1x/players2/config_mp.cfg"
cat > "$t6_home/settings.conf" <<EOF
BO2_DIR=$tmp/games/bo2
BO2_MODS=1
BOIII_DIR=$tmp/games/boiii
COD4X_DIR=$tmp/games/cod4x
IW6_DIR=$tmp/games/legacy-iw6
IW6X_DIR=$tmp/games/iw6x
IW6X_TUNE=0
IW6X_GPU_ID=0
IW6X_SCREEN=0
IW6X_DISPLAY_MODE=0
IW6X_ASYNC=0
IW6X_FRAME_PACING=0
S1X_DIR=$tmp/games/s1x
S1X_DXMT_FIX=0
S1X_NETSTATE=0
S1X_SCREEN=0
S1X_DISPLAY_MODE=0
S1X_ASYNC=0
S1X_FRAME_PACING=0
S1X_PRELOAD=1
S1X_MP_MAXFPS=0
IW7MOD_DIR=$tmp/games/iw7
STEAM_MOD_IW=iw7mod
HMW_DIR=$tmp/games/hmw
HMW_ASYNC=0
KEEP_T6=yes
EOF

run_uninstall "$t6_user" "$t6_home" bo2
! grep -q '^BO2_DIR=' "$t6_home/settings.conf"
! grep -q '^BO2_MODS=' "$t6_home/settings.conf"

run_uninstall "$t6_user" "$t6_home" boiii
! grep -q '^BOIII_DIR=' "$t6_home/settings.conf"

run_uninstall "$t6_user" "$t6_home" bo2s
assert_gone "$t6_home/prefix-steam"

run_uninstall "$t6_user" "$t6_home" cod4x
! grep -q '^COD4X_DIR=' "$t6_home/settings.conf"
assert_gone "$t6_home/cod4x"

run_uninstall "$t6_user" "$t6_home" iw6x
for k in IW6X_DIR IW6X_TUNE IW6X_GPU_ID IW6X_SCREEN IW6X_DISPLAY_MODE IW6X_ASYNC IW6X_FRAME_PACING; do
  ! grep -q "^$k=" "$t6_home/settings.conf"
done
grep -Fxq "IW6_DIR=$tmp/games/legacy-iw6" "$t6_home/settings.conf"
[ "$(cat "$tmp/games/iw6x/players2/config_mp.cfg")" = "iw6x-cfg" ]

run_uninstall "$t6_user" "$t6_home" s1x
for k in S1X_DIR S1X_DXMT_FIX S1X_NETSTATE S1X_SCREEN S1X_DISPLAY_MODE S1X_ASYNC S1X_FRAME_PACING S1X_PRELOAD S1X_MP_MAXFPS; do
  ! grep -q "^$k=" "$t6_home/settings.conf"
done
[ "$(cat "$tmp/games/s1x/players2/config_mp.cfg")" = "s1x-cfg" ]

run_uninstall "$t6_user" "$t6_home" iw7mod
! grep -q '^IW7MOD_DIR=' "$t6_home/settings.conf"
! grep -q '^STEAM_MOD_IW=' "$t6_home/settings.conf"
assert_gone "$t6_home/mods/iw7mod"
assert_gone "$t6_home/iw7mod/IW"
[ "$(cat "$t6_home/iw7mod/kept/IW/iw7-mod/profile.dat")" = "iw7-save" ]

run_uninstall "$t6_user" "$t6_home" horizonmw
! grep -q '^HMW_DIR=' "$t6_home/settings.conf"
! grep -q '^HMW_ASYNC=' "$t6_home/settings.conf"
assert_gone "$t6_home/mods/horizonmw"
assert_gone "$t6_home/horizonmw/MWR"
[ "$(cat "$t6_home/horizonmw/kept/MWR/players2/config_mp.cfg")" = "hmw-cfg" ]
grep -Fxq 'KEEP_T6=yes' "$t6_home/settings.conf"
[ -n "$(ls -A "$t6_user/.Trash")" ]

# Unknown subcommand must fail cleanly with usage message
if env -i PATH="$bin:/usr/bin:/bin" HOME="$t6_user" SIL_HOME="$t6_home" \
   /bin/bash "$app/uninstall.sh" invalid-target >/dev/null 2>"$tmp/usage.err"; then
  echo "FAIL: unknown uninstall target should fail" >&2
  exit 1
fi
grep -Fq 'usage: uninstall.sh' "$tmp/usage.err"
echo "PASS 6: bo2, boiii, bo2s, cod4x, iw6x, s1x, iw7mod/horizonmw kept-profile preservation and usage error verified"

# ==============================================================================
# TEST 7: STORAGE_AUTO_CLEAN_UNINSTALL hook (default ON sweeps DXMT/D3DM/Metal;
#         STORAGE_AUTO_CLEAN_UNINSTALL=0 preserves shader caches on game reset)
# ==============================================================================
t7_user="$tmp/t7-user"
t7_home="$t7_user/Library/Application Support/Siliconium"
t7_metal="$t7_home/darwin-cache"
mkdir -p "$t7_home/prefix-bo6-crossarch/drive_c" "$t7_home/logs" "$t7_home/cache" \
         "$t7_metal/io.siliconium.bo6.crossarch.mtl1.os27" \
         "$t7_metal/d3dm/sp24-cod.exe" \
         "$t7_metal/dxmt/iw6sp64_ship.exe" \
         "$t7_home/prefix-iw6/drive_c"
printf 'shader-bo6\n' > "$t7_metal/io.siliconium.bo6.crossarch.mtl1.os27/cache.bin"
printf 'd3dm-bo6\n' > "$t7_metal/d3dm/sp24-cod.exe/cache.bin"
printf 'dxmt-iw6\n' > "$t7_metal/dxmt/iw6sp64_ship.exe/cache.bin"

# 7A: Opt-out STORAGE_AUTO_CLEAN_UNINSTALL=0 preserves shaders while resetting prefix
cat > "$t7_home/settings.conf" <<EOF
STORAGE_AUTO_CLEAN_UNINSTALL=0
OWN_BO6_DIR=$tmp/games/dx12-bo6
EOF
run_uninstall "$t7_user" "$t7_home" bo6
assert_gone "$t7_home/prefix-bo6-crossarch"
assert_exists "$t7_metal/io.siliconium.bo6.crossarch.mtl1.os27/cache.bin"
assert_exists "$t7_metal/d3dm/sp24-cod.exe/cache.bin"

# 7B: Default (STORAGE_AUTO_CLEAN_UNINSTALL=1) sweeps both Metal & D3DM/DXMT game shaders
mkdir -p "$t7_home/prefix-bo6-crossarch/drive_c"
cat > "$t7_home/settings.conf" <<EOF
STORAGE_AUTO_CLEAN_UNINSTALL=1
OWN_BO6_DIR=$tmp/games/dx12-bo6
EOF
run_uninstall "$t7_user" "$t7_home" bo6
assert_gone "$t7_home/prefix-bo6-crossarch"
assert_gone "$t7_metal/io.siliconium.bo6.crossarch.mtl1.os27"
assert_gone "$t7_metal/d3dm/sp24-cod.exe"
# Unrelated game shader cache stayed intact
assert_exists "$t7_metal/dxmt/iw6sp64_ship.exe/cache.bin"

run_uninstall "$t7_user" "$t7_home" iw6
assert_gone "$t7_home/prefix-iw6"
assert_gone "$t7_metal/dxmt/iw6sp64_ship.exe"

# 7C: IW6X and S1X uninstall sweep their DXMT shader caches and respect STORAGE_AUTO_CLEAN_UNINSTALL
mkdir -p "$t7_metal/dxmt/iw6x.exe" "$t7_metal/dxmt/s1x.exe/airconv-aw5" "$t7_metal/dxmt/cb-launcher.exe"
printf 'dxmt-iw6x\n' > "$t7_metal/dxmt/iw6x.exe/shaders.db"
printf 'dxmt-s1x\n' > "$t7_metal/dxmt/s1x.exe/airconv-aw5/shaders.db"
printf 'dxmt-cbl\n' > "$t7_metal/dxmt/cb-launcher.exe/shaders.db"
cat > "$t7_home/settings.conf" <<EOF
STORAGE_AUTO_CLEAN_UNINSTALL=0
IW6X_DIR=$tmp/games/iw6x
S1X_DIR=$tmp/games/s1x
EOF
run_uninstall "$t7_user" "$t7_home" iw6x
assert_exists "$t7_metal/dxmt/iw6x.exe/shaders.db"
cat > "$t7_home/settings.conf" <<EOF
STORAGE_AUTO_CLEAN_UNINSTALL=1
IW6X_DIR=$tmp/games/iw6x
S1X_DIR=$tmp/games/s1x
EOF
run_uninstall "$t7_user" "$t7_home" iw6x
assert_gone "$t7_metal/dxmt/iw6x.exe"
assert_exists "$t7_metal/dxmt/s1x.exe/airconv-aw5/shaders.db"
assert_exists "$t7_metal/dxmt/cb-launcher.exe/shaders.db"
run_uninstall "$t7_user" "$t7_home" s1x
assert_gone "$t7_metal/dxmt/s1x.exe"
assert_exists "$t7_metal/dxmt/cb-launcher.exe/shaders.db"
echo "PASS 7: STORAGE_AUTO_CLEAN_UNINSTALL=0 preserves shaders and default=1 sweeps per-game Metal/D3DM/DXMT shaders via storage-cleanup.sh"

echo "All uninstall-matrix tests passed"
