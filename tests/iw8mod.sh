#!/bin/bash
# Check IW8 folder detection, crash markers and shared profiles. No Wine launch.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-$root/kit}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/iw8mod.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
home="$tmp/test home"
. "$kit/tools/iw8mod.sh"
# Stage a complete strict CrossArch GPTK 4 fixture so sil_iw8_use validates platform + folder.
export IW8MOD_ARCH=arm64 IW8MOD_MACOS_VERSION=27.3
mkdir -p "$iw8_gptk4_fw/Versions/A" "$iw8_gptk4_ca_fw/Versions/A" \
  "$iw8_gptk4_dir/external" "$iw8_gptk4_dir/wine/aarch64-unix" "$iw8_gptk4_dir/wine/aarch64-windows"
printf 'stub\n' > "$iw8_gptk4_fw/Versions/A/D3DMetal"
printf 'stub\n' > "$iw8_gptk4_ca_fw/Versions/A/CrossArchitecture"
printf 'stub\n' > "$iw8_gptk4_dir/external/libd3dshared.dylib"
printf 'stub\n' > "$iw8_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so"
printf 'stub\n' > "$iw8_gptk4_dir/wine/aarch64-windows/libcrossarchitecture.dll"
printf 'stub\n' > "$iw8_gptk4_dir/wine/aarch64-windows/d3d12.dll"
printf 'stub\n' > "$iw8_gptk4_dir/wine/aarch64-windows/d3d12core.dll"
printf 'stub\n' > "$iw8_gptk4_dir/wine/aarch64-windows/dxgi.dll"
v144="$tmp/driverless"
v164="$tmp/WZ Only"
v167="$tmp/Steam"
for d in "$v144" "$v164" "$v167"; do
  mkdir "$d"
  touch "$d/ModernWarfare.exe"
done

reject() {
  if "$@"; then echo "Unexpected success: $*" >&2; exit 1; fi
}
write_pe_exe() {
  /usr/bin/python3 -I - "$1" <<'PY'
import struct, sys
buf = bytearray(0x100)
buf[0:2] = b"MZ"
struct.pack_into("<I", buf, 0x3C, 0x80)
buf[0x80:0x84] = b"PE\0\0"
struct.pack_into("<H", buf, 0x80 + 4, 0x8664)
struct.pack_into("<H", buf, 0x80 + 22, 0x0022)  # EXECUTABLE_IMAGE | LARGE_ADDRESS_AWARE
open(sys.argv[1], "wb").write(buf)
PY
}
write_pe_dll() {
  /usr/bin/python3 -I - "$1" <<'PY'
import struct, sys
buf = bytearray(0x100)
buf[0:2] = b"MZ"
struct.pack_into("<I", buf, 0x3C, 0x80)
buf[0x80:0x84] = b"PE\0\0"
struct.pack_into("<H", buf, 0x80 + 4, 0x8664)
struct.pack_into("<H", buf, 0x80 + 22, 0x2022)  # IMAGE_FILE_DLL | EXECUTABLE_IMAGE
open(sys.argv[1], "wb").write(buf)
PY
}
check_paths() {
  test "$iw8_ca_prefix" = "$home/prefix-iw8-crossarch$1"
  test "$iw8_cache_id" = "io.siliconium.iw8mod$2"
  test "$iw8_profile_version" = "$3"
}

info="$v144/.build.info"
for row in '0|1.44' '1|1.444' '1|1.44.' '1|1.44..2' '1|1.44.x' '1' \
           '1|1.44\n1|1.64' '0|1.44\n1|1.64' '1|1.44\n\0377'; do
  printf 'Active|Version\n%b\n' "$row" > "$info"
  reject sil_iw8_is_verdansk "$v144"
done
printf 'Active|Version|Version\n1|1.44|1.44\n' > "$info"
reject sil_iw8_is_verdansk "$v144"
printf 'Active|Version\n1|1.44\n' > "$info"
sil_iw8_is_verdansk "$v144"
dd if=/dev/zero bs=1048576 count=1 >> "$info" 2>/dev/null
reject sil_iw8_is_verdansk "$v144"
rm "$info"
printf '\357\273\277Version!STRING:0|Active!DEC:1\r\n1.64.5|0\r\n1.44.0.12|1\r\n' > "$tmp/build"
ln -s "$tmp/build" "$info"
reject sil_iw8_is_verdansk "$v144"
rm "$info"
mv "$tmp/build" "$info"
sil_iw8_is_verdansk "$v144"

# Siliconium never bundles iw8-mod.exe or version.dll: users download iw8-mod.exe
# themselves and place it in the Modern Warfare (2019) folder or in $SIL_HOME/iw8mod/iw8-mod.exe.
test ! -e "$kit/payload/iw8mod/version.dll"
test ! -L "$kit/payload/iw8mod/version.dll"
test ! -e "$kit/payload/iw8mod/iw8-mod.exe"
test ! -L "$kit/payload/iw8mod/iw8-mod.exe"
reject sil_iw8_use "$v144"
[[ "$iw8_error" == *"Download iw8-mod.exe"* && "$iw8_error" == *"Nebula Discord server"* && "$iw8_error" == *"https://discord.gg/4hpEXFqvNR"* && "$iw8_error" == *"iw8mod/iw8-mod.exe"* && ! -e "$v144/iw8-mod.exe" && ! -e "$v144/.iw8-mod" ]]

# Reject invalid shared drop-ins (symlinked dir, symlinked file, empty file, DLL masquerading as .exe) without mutating game dir.
ln -s "$tmp" "$home/iw8mod"
reject sil_iw8_use "$v144"
[[ "$iw8_error" == *iw8mod* && ! -e "$v144/iw8-mod.exe" && ! -e "$v144/.iw8-mod" ]]
rm "$home/iw8mod"
mkdir -p "$home/iw8mod"
touch "$home/iw8mod/iw8-mod.exe"
reject sil_iw8_use "$v144"
[[ "$iw8_error" == *iw8-mod.exe* && ! -e "$v144/iw8-mod.exe" && ! -e "$v144/.iw8-mod" ]]
rm "$home/iw8mod/iw8-mod.exe"
write_pe_dll "$home/iw8mod/iw8-mod.exe"
reject sil_iw8_use "$v144"
[[ "$iw8_error" == *iw8-mod.exe* && ! -e "$v144/iw8-mod.exe" && ! -e "$v144/.iw8-mod" ]]
rm "$home/iw8mod/iw8-mod.exe"
write_pe_exe "$tmp/dropin-src"
ln -s "$tmp/dropin-src" "$home/iw8mod/iw8-mod.exe"
reject sil_iw8_use "$v144"
[[ "$iw8_error" == *iw8-mod.exe* && ! -e "$v144/iw8-mod.exe" && ! -e "$v144/.iw8-mod" ]]
rm "$home/iw8mod/iw8-mod.exe"

# Valid shared user drop-in in $SIL_HOME/iw8mod/iw8-mod.exe stages a standalone copy into game dir.
user_dropin="$home/iw8mod/iw8-mod.exe"
mv "$tmp/dropin-src" "$user_dropin"
for attempt in install restore; do
  sil_iw8_use "$v144"
  cmp "$user_dropin" "$v144/iw8-mod.exe"
  [[ ! -L "$v144/iw8-mod.exe" && ! "$user_dropin" -ef "$v144/iw8-mod.exe" ]]
  rm "$v144/iw8-mod.exe"
done
rm "$user_dropin"
echo 'PASS IW8 requires user-supplied PE exe iw8-mod.exe, rejects missing/invalid/DLL drop-ins, and stages standalone copies'

# Only an absent client may be installed. Reject invalid entries in place,
# including dangling links, non-PE files, and DLLs, regardless of capitalization.
client="$v144/IW8-Mod.EXE"
touch "$client"
reject sil_iw8_use "$v144"
[[ -f "$client" && ! -s "$client" ]]
rm "$client"
printf 'not-a-pe' > "$client"
reject sil_iw8_use "$v144"
rm "$client"
write_pe_dll "$client"
reject sil_iw8_use "$v144"
rm "$client"
mkdir "$client"
reject sil_iw8_use "$v144"
rmdir "$client"
write_pe_exe "$tmp/client"
for target in "$tmp/client" "$tmp/absent"; do
  ln -s "$target" "$client"
  reject sil_iw8_use "$v144"
  [[ -L "$client" && "$(readlink "$client")" = "$target" ]]
  rm "$client"
done
test ! -e "$tmp/absent"
mv "$tmp/client" "$client"
echo 'PASS IW8 active manifest, BOM, size limit and invalid iw8-mod.exe guards'

# Driverless 1.44 launches on CrossArch via iw8-mod.exe with no Battle.net token args,
# and replay-only folders accept game_dx12_ship_replay.exe with -replay.
touch "$v144/bootstrap.data.bin"
sil_iw8_use "$v144"
test "$(find "$v144" -maxdepth 1 -iname iw8-mod.exe)" = "$client"
check_paths -144 .144 1.44.0
[ -z "$iw8_driver_path" ] && [ "${#iw8_args[@]}" -eq 0 ] && [ "$iw8_is_replay" = 0 ] || exit 1
v_replay="$tmp/replay-only"
mkdir -p "$v_replay"
touch "$v_replay/game_dx12_ship_replay.exe"
write_pe_exe "$v_replay/iw8-mod.exe"
sil_iw8_use "$v_replay"
[ "$iw8_exe_name" = "game_dx12_ship_replay.exe" ] && [ "$iw8_is_replay" = 1 ] && [ "${iw8_args[*]}" = "-replay" ] || exit 1
reject sil_iw8_use "$tmp/missing"
test -z "$iw8_dir"
check_paths '' '' 1.64.5
echo 'PASS IW8 1.44 CrossArch iw8-mod.exe selection, game_dx12_ship_replay.exe -replay support, and missing-folder reset'

# Use a real script copy, independent of the kit, the prefix and the tuning
# toggles. Recreate missing and empty files, auto-upgrade unmodified legacy
# stock Bots.gsc copies, and preserve player edits.
(
  bundled="$kit/payload/iw8mod/Bots.gsc"
  bundled_lua="$kit/payload/iw8mod/lua_addon/ui/LUIRoot.lua"
  mod="$v144/.iw8-mod"
  scripts="$mod/custom_scripts"
  bots="$scripts/Bots.gsc"
  assets="$mod/assets"
  lua_addon="$assets/lua_addon"
  ui_dir="$lua_addon/ui"
  lua_file="$ui_dir/LUIRoot.lua"
  cmp "$bundled" "$bots"
  cmp "$bundled_lua" "$lua_file"
  [[ ! -L "$bots" && ! "$bundled" -ef "$bots" ]]
  [[ ! -L "$lua_file" && ! "$bundled_lua" -ef "$lua_file" ]]
  printf keep > "$scripts/other.gsc"
  rm "$bots" "$lua_file"
  IW8MOD_PERF_TUNE=0 sil_iw8_use "$v144"
  cmp "$bundled" "$bots"
  cmp "$bundled_lua" "$lua_file"
  rm "$bots" "$lua_file"
  bots="$scripts/bots.gsc"
  lua_file="$ui_dir/luiroot.lua"
  touch "$bots" "$lua_file"
  sil_iw8_use "$v144"
  cmp "$bundled" "$bots"
  cmp "$bundled_lua" "$lua_file"
  # Verify an unmodified legacy stock Bots.gsc upgrades automatically while
  # custom edits are preserved.
  /usr/bin/python3 -c '
import hashlib, pathlib, sys
legacy = (
"init()\r\n{\r\n    setdvarifuninitialized( \"removebot\", 0);\r\n    setdvarifuninitialized( \"addbot\", 0 );\r\n"
"    setdvarifuninitialized( \"botdifficulty\", 0 );\r\n\r\n    level thread monitoraddbot();\r\n\r\n"
"    level thread monitorremovebot();\r\n}\r\n\r\nmonitoraddbot()\r\n{\r\n    level endon( \"game_ended\" );\r\n"
"    for (;;)\r\n    {\r\n        wait 1;\r\n        var_0 = getdvarint( \"addbot\", 0 );\r\n"
"        if ( var_0 > 0 )\r\n        {\r\n            var_1 = getdvarint( \"botdifficulty\", 0 );\r\n"
"            var_2 = \"Recruit\";\r\n            var_3 = \"^5\";\r\n            switch ( var_1 )\r\n"
"            {\r\n                case 0:\r\n                    var_2 = \"Recruit\";\r\n"
"                    var_3 = \"^5\";\r\n                    break;\r\n                case 1:\r\n"
"                    var_2 = \"Regular\";\r\n                    var_3 = \"^2\";\r\n                    break;\r\n"
"                case 2:\r\n                    var_2 = \"Hardened\";\r\n                    var_3 = \"^3\";\r\n"
"                    break;\r\n                case 3:\r\n                    var_2 = \"Veteran\";\r\n"
"                    var_3 = \"^1\";\r\n                    break;\r\n                default:\r\n"
"                    var_2 = \"Recruit\";\r\n                    var_3 = \"^5\";\r\n                    break;\r\n"
"            }\r\n            level thread scripts\\mp\\bots\\bots::spawn_bots( var_0, \"autoassign\", undefined, undefined, undefined, var_2 );\r\n"
"            var_4 = \"bots\";\r\n            if ( var_0 == 1 )\r\n                var_4 = \"bot\";\r\n"
"            iprintlnbold( \"^\x27added ^*\" + var_0 + \" \" + var_3 + var_2 + \" ^\x27\" + var_4 );\r\n"
"            setdvar( \"addbot\", 0 );\r\n        }\r\n    }\r\n}\r\n\r\nmonitorremovebot()\r\n{\r\n"
"    level endon( \"game_ended\" );\r\n   \r\n    for( ;; )\r\n    {\r\n        wait 1;\r\n       \r\n"
"        var_0 = getdvarint( \"removebot\", 0 );\r\n       \r\n        if( var_0 > 0 )\r\n        {\r\n"
"            var_1 = [];\r\n           \r\n            foreach( var_2 in level.players )\r\n            {\r\n"
"                if( isdefined( var_2 ) && isbot( var_2 ) && var_2.connected )\r\n                {\r\n"
"                    var_1[ var_1.size ] = var_2;\r\n                }\r\n            }\r\n           \r\n"
"            var_3 = var_0;\r\n            var_4 = 0;\r\n           \r\n"
"            for( i = var_1.size - 1; i >= 0; i-- )\r\n            {\r\n                wait 0.1;\r\n"
"                if( var_3 <= 0 )\r\n                    break;\r\n               \r\n"
"                if( isdefined( var_1[i] ) )\r\n                {\r\n                    var_1[i] thread bot_drop();\r\n"
"                    var_4++;\r\n                    var_3--;\r\n                }\r\n            }\r\n           \r\n"
"            var_5 = \"bots\";\r\n            if( var_4 == 1 )\r\n                var_5 = \"bot\";\r\n           \r\n"
"            iprintlnbold( \"^1removed ^*\" + var_4 + \" ^1\" + var_5 );\r\n           \r\n"
"            setdvar( \"removebot\", 0 );\r\n        }\r\n    }\r\n}\r\n\r\nbot_drop()\r\n{\r\n"
"    level endon( \"game_ended\" );\r\n    if( !isdefined( self ) || !isbot( self ) )\r\n        return;\r\n   \r\n"
"    kick( self.entity_number, \"EXE/PLAYERKICKED\" );\r\n    wait 1;\r\n}"
).encode()
assert hashlib.sha256(legacy).hexdigest() == "229c4551bfd79a31b98d39e247910ad7b40b57e7ff48c4cb0e5891c4af2a6218"
pathlib.Path(sys.argv[1]).write_bytes(legacy)
' "$bots"
  sil_iw8_use "$v144"
  cmp "$bundled" "$bots"
  # Verify v1.5.7/v1.5.8 stock Bots.gsc and LUIRoot.lua digests are registered
  # as upgradeable and replace cleanly in place while custom digests stay intact.
  /usr/bin/python3 -I - "$kit/tools/iw8-defaults.py" "$bundled" "$bundled_lua" "$tmp" <<'PY'
import hashlib, importlib.util, os, pathlib, sys
script, bundled_bots, bundled_lua, tmp = sys.argv[1:5]
spec = importlib.util.spec_from_file_location("iw8_defaults", script)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
v158_bots = "e0d7f6363e8a60e7df0246a930509f398de00b6ebe0d77a5ed54cfbc070f1e78"
v158_lua = "139e574e07486e8d667a3f790074cc1e6a529aad052b559fe18cbec335d9a408"
assert v158_bots in mod.UPGRADEABLE_SHA256["Bots.gsc"]
assert v158_lua in mod.UPGRADEABLE_SHA256["LUIRoot.lua"]
bots_bytes = pathlib.Path(bundled_bots).read_bytes()
lua_bytes = pathlib.Path(bundled_lua).read_bytes()
assert hashlib.sha256(bots_bytes).hexdigest() != v158_bots
assert hashlib.sha256(lua_bytes).hexdigest() != v158_lua
upg_dir = pathlib.Path(tmp) / "v158-upgrade"
upg_dir.mkdir()
(upg_dir / "Bots.gsc").write_bytes(b"old-v158-bots")
(upg_dir / "LUIRoot.lua").write_bytes(b"old-v158-lua")
fake_digests = {"Bots.gsc": v158_bots, "LUIRoot.lua": v158_lua}
orig_read = mod.read_regular_sha256
mod.read_regular_sha256 = lambda folder, name: fake_digests[name]
try:
    fd = os.open(upg_dir, os.O_RDONLY | os.O_DIRECTORY)
    try:
        mod.install_default(fd, "Bots.gsc", repair_empty=True)
        mod.install_default(fd, "LUIRoot.lua", payload_rel=pathlib.Path("lua_addon") / "ui" / "LUIRoot.lua", repair_empty=True)
    finally:
        os.close(fd)
finally:
    mod.read_regular_sha256 = orig_read
assert (upg_dir / "Bots.gsc").read_bytes() == bots_bytes
assert (upg_dir / "LUIRoot.lua").read_bytes() == lua_bytes
PY
  printf custom > "$bots"
  printf custom-lua > "$lua_file"
  sil_iw8_use "$v144"
  test "$(cat "$bots")" = custom
  test "$(cat "$lua_file")" = custom-lua
  test "$(cat "$scripts/other.gsc")" = keep
  test "$(find "$scripts" -iname 'bots.gsc' | wc -l)" -eq 1
  test "$(find "$ui_dir" -iname 'luiroot.lua' | wc -l)" -eq 1
  test -s "$client"
  echo 'PASS IW8 restores/upgrades Bots.gsc and LUIRoot.lua and preserves custom edits and casing'

  # Redirections must not let the helper write outside the game folder.
  mkdir "$tmp/elsewhere"
  for path in "$mod" "$scripts" "$bots" "$assets" "$lua_addon" "$ui_dir" "$lua_file"; do
    mv "$path" "$tmp/original"
    ln -s "$tmp/elsewhere" "$path"
    reject sil_iw8_use "$v144"
    test -L "$path"
    test -z "$(ls -A "$tmp/elsewhere")"
    rm "$path"
    mv "$tmp/original" "$path"
  done
  test "$(cat "$bots")" = custom
  test "$(cat "$lua_file")" = custom-lua
  echo 'PASS IW8 refuses linked script and Lua addon directories and files'
)

touch "$v164/brynhildr.sys" "$v167/Brynhildr.sys"
printf '\0atvi-brynhildr\0' > "$v164/bootstrap.data.bin"
printf '\0atvi-brynhildr_steam_iw8\0' > "$v167/bootstrap.data.bin"
# Platform & strict CrossArch GPTK 4 hard gate: reject Intel, macOS < 27, or missing CrossArch DLLs before modifying game folder.
write_pe_exe "$user_dropin"
(
  mv "$iw8_gptk4_dir/wine/aarch64-windows/d3d12core.dll" "$tmp/d3d12core.bak"
  for d in "$v164" "$v167"; do
    reject sil_iw8_use "$d"
    [[ "$iw8_error" == *'CrossArchitecture'* ]]
    [[ ! -e "$d/.iw8-mod" && ! -e "$d/iw8-mod.exe" ]]
  done
  mv "$tmp/d3d12core.bak" "$iw8_gptk4_dir/wine/aarch64-windows/d3d12core.dll"
  IW8MOD_MACOS_VERSION=26.9 reject sil_iw8_use "$v164"
  [[ "$iw8_error" == *'macOS 27'* && ! -e "$v164/iw8-mod.exe" ]]
  IW8MOD_ARCH=x86_64 reject sil_iw8_use "$v164"
  [[ "$iw8_error" == *'Apple Silicon'* && ! -e "$v164/iw8-mod.exe" ]]
)
# With complete CrossArch GPTK 4 on macOS 27+, stale IW8MOD_ENGINE=rosetta|fex|legacy is ignored cleanly.
for d in "$v164" "$v167"; do
  IW8MOD_ENGINE=rosetta IW8MOD_FEX=1 IW8MOD_GPTK4=0 sil_iw8_use "$d"
  cmp "$user_dropin" "$d/iw8-mod.exe"
  cmp "$kit/payload/iw8mod/Bots.gsc" "$d/.iw8-mod/custom_scripts/Bots.gsc"
  cmp "$kit/payload/iw8mod/lua_addon/ui/LUIRoot.lua" "$d/.iw8-mod/assets/lua_addon/ui/LUIRoot.lua"
  check_paths '' '' 1.64.5
  [ -f "$iw8_driver_path" ]
done
rm -f "$user_dropin"
[[ ! "$v164/iw8-mod.exe" -ef "$v167/iw8-mod.exe" ]]
test -s "$client"
[ "$(sil_iw8_detect_driver_name "$v164" brynhildr.sys)" = atvi-brynhildr ]
[ "$(sil_iw8_detect_driver_name "$v167" brynhildr.sys)" = atvi-brynhildr_steam_iw8 ]
rm "$v164/bootstrap.data.bin" "$v167/bootstrap.data.bin"
printf '%s\r\n' '@set "DRIVERNAME=atvi-brynhildr_steam_iw8"' > "$v167/!start_cod.bat"
[ "$(sil_iw8_detect_driver_name "$v167" brynhildr.sys)" = atvi-brynhildr_steam_iw8 ]
touch "$v164/steam_api64.dll"
printf '%s\n' 'driver_name = "atvi-brynhildr"' > "$v164/start_game_.py"
[ "$(sil_iw8_detect_driver_name "$v164" brynhildr.sys)" = atvi-brynhildr ]
sil_iw8_use "$v144"
[ -z "$iw8_driver_path" ]
check_paths -144 .144 1.44.0
echo 'PASS IW8 macOS 27+ strict CrossArch gate, stale Rosetta/FEX ignore, and 1.64/1.67 driver selection'

mkdir "$v164/drive_c"
for link in "$iw8_ca_prefix" "$iw8_ca_prefix/drive_c"; do
  ln -s "$v164" "$link"
  reject sil_iw8_link_game "$iw8_ca_prefix"
  reject sil_iw8_use "$v144"
  [[ "$iw8_error" == *"linked Wine prefix"* ]]
  rm "$link"
  mkdir "$link"
done
sil_iw8_use "$v144"
dest="$iw8_ca_prefix/drive_c/iw8mod"
ln -s "$v164" "$dest"
sil_iw8_link_game "$iw8_ca_prefix"
[[ -L "$dest" && "$dest" -ef "$v144" ]]
rm "$dest"
mkdir "$dest"
reject sil_iw8_link_game "$iw8_ca_prefix"
test -z "$(ls -A "$dest")"
echo 'PASS IW8 CrossArch prefix isolation and game links'

# Confirm both IW8-Mod and MW2019 (kit/mw19.sh Own Files & Steam) are strictly CrossArch-only.
(
  sed -n '/^mw19_resolve_engine() {/,/^}/p' "$kit/mw19.sh" > "$tmp/engine.sh"
  . "$tmp/engine.sh"
  mw19_has_gptk4() { return 1; }
  mw19_has_gptk4_crossarch() { return 0; }
  mw19_steam_mode=0
  [ "$(MW19_ENGINE=auto mw19_resolve_engine)" = crossarch ]
  [ "$(MW19_ENGINE=crossarch mw19_resolve_engine)" = crossarch ]
  [ "$(MW19_ENGINE=rosetta mw19_resolve_engine 2>"$tmp/mw19-dep.err")" = crossarch ]
  grep -Fq 'Ignoring deprecated MW19_ENGINE=rosetta' "$tmp/mw19-dep.err"
  mw19_steam_mode=1
  [ "$(MW19_ENGINE=auto mw19_resolve_engine)" = crossarch ]
  [ "$(MW19_ENGINE=rosetta mw19_resolve_engine --quiet)" = crossarch ]
  # Verify removed Rosetta/FEX functions are completely absent from iw8mod.sh.
  for removed in sil_iw8_gptk4_play sil_iw8_gptk4_ensure_engine sil_iw8_rosetta_metal sil_iw8_rosetta_wz144 sil_iw8_refresh_cache sil_iw8_fex_play sil_iw8_play sil_iw8_resolve_engine; do
    if declare -F "$removed" >/dev/null 2>&1; then
      echo "FAIL: removed legacy function still present: $removed" >&2; exit 1
    fi
  done
)
echo 'PASS IW8-Mod and MW2019 (Own Files & Steam) are strictly CrossArch-only'

# Record the settings guard invocation without starting Wine or a game.
(
  kit="$tmp/guard kit"
  loader="$tmp/fake wine"
  helper="$kit/payload/mw19/mw19-settings-guard.exe"
  log="$tmp/guard log"
  mkdir -p "$kit/payload/mw19"
  printf 'fixture' > "$helper"
  cat > "$loader" <<'STUB'
#!/bin/bash
printf '%s\n' "$#" "$@" "$WINEPREFIX" "$WINEDEBUG" "$MTL_HUD_ENABLED" "$MTL_HUD_LOG_ENABLED" >&2
STUB
  chmod +x "$loader"
  export WINEDEBUG=+err MTL_HUD_ENABLED=1 MTL_HUD_LOG_ENABLED=1
  check_guard_launch() {
    sil_iw8_watch_settings "$1" "$loader" "$log" "${2:-}"
    wait
    printf '%s\n' 2 "$helper" "${3:-$1}" "$WINEPREFIX" -all 0 0 > "$tmp/expected"
    diff -u "$tmp/expected" "$log"
    rm "$log"
  }
  for mode in mw19 iw8mod; do
    export WINEPREFIX="$tmp/prefix $mode"
    mkdir "$WINEPREFIX"
    unset MW19_PERF_TUNE IW8MOD_PERF_TUNE
    check_guard_launch "$mode"
    if [ "$mode" = iw8mod ]; then
      check_guard_launch "$mode" 1.44.0 iw8mod144
      check_guard_launch "$mode" 1.64.5
    fi
    if [ "$mode" = mw19 ]; then
      MW19_PERF_TUNE=1 IW8MOD_PERF_TUNE=0 check_guard_launch "$mode"
      MW19_PERF_TUNE=0 IW8MOD_PERF_TUNE=1
    else
      MW19_PERF_TUNE=0 IW8MOD_PERF_TUNE=1 check_guard_launch "$mode"
      MW19_PERF_TUNE=1 IW8MOD_PERF_TUNE=0
    fi
    sil_iw8_watch_settings "$mode" "$loader" "$log"
    wait
    test ! -e "$log"
    test "$WINEDEBUG/$MTL_HUD_ENABLED/$MTL_HUD_LOG_ENABLED" = '+err/1/1'
  done
  if sil_iw8_watch_settings other "$loader" "$log"; then exit 1; fi
  wait
  test ! -e "$log"
)
echo 'PASS settings guard per-game defaults, opt-outs, loader arguments and HUD isolation'

marker="$v167/__ModernWarfare"
printf '12345' > "$marker"
sil_iw8_clear_lock "$v167"
[ "$(cat "$marker")" = 12345 ]
printf '1234' > "$marker"
sil_iw8_clear_lock "$v167"
[ ! -e "$marker" ]
printf '1234' > "$tmp/target"
ln -s "$tmp/target" "$marker"
sil_iw8_clear_lock "$v167"
[ -L "$marker" ]
[ "$(cat "$tmp/target")" = 1234 ]
echo 'PASS only regular four-byte IW8 markers removed'

# Exercise both callers without starting a display holder or Wine.
sed -n '/^mw19_tune_prefix() {/,/^}/p' "$kit/mw19.sh" > "$tmp/tune.sh"
. "$tmp/tune.sh"
SIL_DISPLAYMODE_BIN="$tmp/missing-displaymode"
sysctl() {
  case "$2" in
    hw.memsize) echo "$((fixture_memory * 1073741824))" ;;
    hw.perflevel0.physicalcpu) echo 8 ;;
    machdep.cpu.brand_string) echo 'Apple M1 Pro' ;;
    *) return 1 ;;
  esac
}
ioreg() { echo '"gpu-core-count" = 16'; }
fixture_memory=16
sil_iw8_paths 164
IW8MOD_RES='1920 1080' MW19_RES='1920 1080'
IW8MOD_PERF_TUNE=1 MW19_PERF_TUNE=1
IW8MOD_BORDERLESS=1 MW19_BORDERLESS=1
unset IW8MOD_WORKERS MW19_WORKERS IW8MOD_VRAM_SCALE MW19_VRAM_SCALE
pfx="$tmp/prefix"
users="$pfx/drive_c/users"
docs="$users/crossover/Documents"
players="$docs/Call of Duty Modern Warfare (1.64.5)/players"
plain="$docs/Call of Duty Modern Warfare/players"
mkdir -p "$players" "$plain" "$users/link" "$tmp/outside/Call of Duty Modern Warfare/players"
ln -s "$tmp/outside" "$users/link/Documents"
ln -s "$tmp/outside/Call of Duty Modern Warfare" "$docs/Call of Duty Modern Warfare (linked)"
printf 'setcl 1659218611 "9"\n' > "$tmp/outside/config.cfg"
ln -s "$tmp/outside/config.cfg" "$players/config-linked.cfg"

# No config.cfg yet. A UUID profile already exists and the INI has custom data.
printf '%s\r\n' 'setcl 1659218611 "0"' 'setcl 927356470 "Disabled"' 'setcl 123 "other"' > "$players/config-a.cfg"
printf '%s\n' 'VideoMemoryScale = 0.85' 'Extra = keep' > "$players/adv_options.ini"
sil_iw8_tune_prefix "$pfx" .hw
test -f "$players/config.cfg"
grep -qx 'setcl 1659218611 "1"' "$players/config.cfg"
grep -q 'setcl 1659218611 "1"' "$players/config-a.cfg"
grep -q 'setcl 123 "other"' "$players/config-a.cfg"
grep -qx 'VideoMemoryScale = 0.50' "$players/adv_options.ini"
grep -qx 'Extra = keep' "$players/adv_options.ini"
grep -qx 'RendererWorkerCount = 6' "$players/adv_options.ini"
grep -q '^iw8-v5:' "$players/.hw"
test -L "$players/config-linked.cfg"
grep -qx 'setcl 1659218611 "9"' "$tmp/outside/config.cfg"
test -z "$(ls -A "$tmp/outside/Call of Duty Modern Warfare/players")"
echo 'PASS IW8 v5 missing config.cfg, existing UUID and symlink isolation'

# On the same machine preserve quality edits, apply guards after the game
# rewrites files and tune a new UUID even though the folder has a v5 stamp.
printf '%s\n' 'setcl 1659218611 "3"' 'setcl 1847523626 "Disabled"' 'setcl -653426476 "On"' > "$players/config-a.cfg"
printf '%s\n' 'setcl 1659218611 "0"' > "$players/config-b.cfg"
printf '%s\n' 'VideoMemoryScale = 0.75' 'RendererWorkerCount = 4' > "$players/adv_options.ini"
sil_iw8_tune_prefix "$pfx" .hw
grep -qx 'setcl 1659218611 "3"' "$players/config-a.cfg"
grep -qx 'setcl 1659218611 "1"' "$players/config-b.cfg"
grep -qx 'setcl 1847523626 "Enabled"' "$players/config-a.cfg"
grep -qx 'setcl 927356470 "Enabled"' "$players/config-a.cfg"
grep -qx 'setcl -653426476 "0_Off"' "$players/config-a.cfg"
grep -qx 'VideoMemoryScale = 0.50' "$players/adv_options.ini"
grep -qx 'RendererWorkerCount = 4' "$players/adv_options.ini"
# A v5 installation predating the per-profile index may have custom settings.
rm "$players/.hw.profiles"
sil_iw8_tune_prefix "$pfx" .hw
grep -qx 'setcl 1659218611 "3"' "$players/config-a.cfg"
cp -R "$players" "$tmp/unchanged"
sil_iw8_tune_prefix "$pfx" .hw
diff -r "$tmp/unchanged" "$players"
echo 'PASS IW8 v5 repeat launch, new UUID, memory guards and user settings'

MW19_PERF_TUNE=0 MW19_BORDERLESS=0
printf '%s\n' 'setcl -1492172900 "Fullscreen"' 'setcl 927356470 "Disabled"' > "$plain/config.cfg"
printf 'VideoMemoryScale = 0.65\n' > "$plain/adv_options.ini"
mw19_tune_prefix "$pfx" .mw19
test ! -e "$plain/.mw19"
grep -qx 'setcl -1492172900 "Fullscreen"' "$plain/config.cfg"
grep -qx 'setcl 927356470 "Disabled"' "$plain/config.cfg"
grep -qx 'VideoMemoryScale = 0.65' "$plain/adv_options.ini"
MW19_PERF_TUNE=1 MW19_VRAM_SCALE=0.45
mw19_tune_prefix "$pfx" .mw19
grep -qx 'setcl -1492172900 "Fullscreen"' "$plain/config.cfg"
grep -qx 'VideoMemoryScale = 0.45' "$plain/adv_options.ini"
grep -qx 'RendererWorkerCount = 4' "$plain/adv_options.ini"
grep -qx 'setcl 1659218611 "1"' "$plain/config.cfg"
grep -q '^mw19-v5:' "$plain/.mw19"
MW19_WORKERS=5 mw19_tune_prefix "$pfx" .mw19
grep -qx 'RendererWorkerCount = 5' "$plain/adv_options.ini"
fixture_memory=128
unset MW19_VRAM_SCALE
mw19_tune_prefix "$pfx" .mw19
grep -qx 'VideoMemoryScale = 0.85' "$plain/adv_options.ini"
grep -qx 'RendererWorkerCount = 6' "$plain/adv_options.ini"
printf '%s\n' 'VideoMemoryScale = 0.78' > "$plain/adv_options.ini"
printf '%s\n' 'setcl 927356470 "Disabled"' > "$plain/config.cfg"
mw19_tune_prefix "$pfx" .mw19
grep -qx 'VideoMemoryScale = 0.78' "$plain/adv_options.ini"
grep -qx 'setcl 927356470 "Disabled"' "$plain/config.cfg"
echo 'PASS MW19 v5 tune and borderless opt-outs, VRAM override and high-memory settings'

# Synthetic SEMV records. Match the measured 1.67 and 1.64 AB04 fields
# and vary all other data to catch accidental writes outside the two flags.
python3 -I - "$plain" "$players" "$tmp" <<'PY'
import sys
from pathlib import Path
plain, wz, tmp = map(Path, sys.argv[1:])
buf = bytearray(i % 251 for i in range(3201))
buf[:12] = bytes.fromhex("53454d56 28000000 0b000000")
for offset, tag in [(2853, "a904"), (2859, "aa04"), (2865, "ab04"),
                    (2871, "ac05"), (2877, "ad05"), (3195, "fd04")]:
    buf[offset:offset+2] = bytes.fromhex(tag)
for dest, field in [("high", "00 60 00 02"), ("standard", "00 60 00 00"),
                    ("off", "00 20 00 00"), ("wz", "80 60 04 0a"), ("wz-off", "80 20 04 08")]:
    buf[2867:2871] = bytes.fromhex(field)
    (tmp / dest).write_bytes(buf)
# Unknown version, wrong tag, malformed length, already disabled and links.
high = (tmp / "high").read_bytes()
for pos in (0, 4, 2859, 2865, 2872, 2877, 3195):
    invalid = bytearray(high)
    invalid[pos] ^= 1
    (plain / f"settings.{pos}.iw8").write_bytes(invalid)
(plain / "settings.short.iw8").write_bytes(high[:-1])
(plain / "settings.long.iw8").write_bytes(high + b"x")
(plain / "settings.off.iw8").write_bytes((tmp / "off").read_bytes())
(plain / "settings.link.iw8").symlink_to(tmp / "high")
(plain / "settings.blocked.iw8").write_bytes(high)
(plain / ".sil-settings.blocked.iw8.before-streaming").symlink_to(tmp / "high")
(wz / "settings.F6066890.iw8").write_bytes((tmp / "wz").read_bytes())
PY
mkdir "$tmp/skipped"
cp -P "$plain"/settings.*.iw8 "$tmp/skipped"
mwfile="$plain/settings.56BA.iw8"
wzfile="$players/settings.F6066890.iw8"
backup="$plain/.sil-settings.56BA.iw8.before-streaming"
cp "$tmp/high" "$mwfile"
fixture_memory=24
mw19_tune_prefix "$pfx" .mw19
cmp "$tmp/high" "$mwfile"
test ! -e "$backup"
fixture_memory=20
MW19_PERF_TUNE=0 mw19_tune_prefix "$pfx" .mw19
cmp "$tmp/high" "$mwfile"
test ! -e "$backup"
mw19_tune_prefix "$pfx" .mw19
cmp "$tmp/off" "$mwfile"
cmp "$tmp/high" "$backup"
# MW2019 must leave the versioned Caldera profile to IW8-Mod, even
# when both profiles are present in the same synthetic prefix.
cmp "$tmp/wz" "$wzfile"
test ! -e "$players/.sil-settings.F6066890.iw8.before-streaming"
sil_iw8_tune_prefix "$pfx" .hw
cmp "$tmp/wz-off" "$wzfile"
cmp "$tmp/wz" "$players/.sil-settings.F6066890.iw8.before-streaming"
cp "$tmp/standard" "$mwfile"
sil_iw8_tune_prefix "$pfx" .hw
cmp "$tmp/off" "$mwfile"
cmp "$tmp/high" "$backup"
for original in "$tmp/skipped"/settings.*.iw8; do
  cmp "$original" "$plain/${original##*/}"
done
test -L "$plain/settings.link.iw8"
test -L "$plain/.sil-settings.blocked.iw8.before-streaming"
test ! -e "$plain/.sil-settings.off.iw8.before-streaming"
echo 'PASS IW8 SEMV 40 streaming masks, opt-outs, byte preservation and one-time backup'

# Verdansk writes the real config after the first launch. Both Documents
# layouts may still contain our placeholder when a UUID profile appears.
sil_iw8_paths 144
fixture_memory=16
docs="$iw8_ca_prefix/drive_c/users/player/Documents"
plain="$docs/Call of Duty Modern Warfare/players"
players="$docs/Call of Duty Modern Warfare (1.44.0)/players"
mkdir -p "$plain" "$players"
touch "$plain/config.cfg"
cp "$tmp/high" "$plain/settings.known.iw8"
head -c 3000 "$tmp/high" > "$tmp/short"
cp "$tmp/short" "$players/settings.short.iw8"
sil_iw8_tune_prefix "$iw8_ca_prefix" .hw
for d in "$players" "$plain"; do
  [[ -s "$d/config.cfg" && ! -e "$d/.hw" ]]
  reject grep -qxF config.cfg "$d/.hw.profiles"
  reject grep -q '^setcl 1847523626 ' "$d/config.cfg"
  grep -qx 'setcl -1956509584 "1"' "$d/config.cfg"
done
ln "$plain/config.cfg" "$tmp/placeholder"
printf '%s\n' 'setcl 1659218611 "0"' 'setcl 1847523626 "Disabled"' 'setcl -1956509584 "0"' > "$players/config-a.cfg"
sil_iw8_tune_prefix "$iw8_ca_prefix" .hw
[[ "$tmp/placeholder" -ef "$plain/config.cfg" && ! -e "$plain/.hw" ]]
rm "$tmp/placeholder"
grep -qx 'setcl 1659218611 "1"' "$players/config-a.cfg"
grep -qx 'setcl 1847523626 "Disabled"' "$players/config-a.cfg"
grep -qx 'setcl -1956509584 "1"' "$players/config-a.cfg"
grep -q '^iw8-v5:' "$players/.hw"
printf '%s\n' 'setcl 1659218611 "3"' > "$players/config-a.cfg"
for d in "$players" "$plain"; do
  printf '%s\n' 'setcl -1202901244 "66"' 'setcl 1659218611 "0"' > "$d/config.cfg"
  printf '%s\n' 'VideoMemoryScale = 0.85' > "$d/adv_options.ini"
done
sil_iw8_tune_prefix "$iw8_ca_prefix" .hw
for d in "$players" "$plain"; do
  grep -q '^iw8-v5:' "$d/.hw"
  grep -qxF config.cfg "$d/.hw.profiles"
  grep -qx 'setcl -1202901244 "85"' "$d/config.cfg"
  grep -qx 'setcl 1659218611 "1"' "$d/config.cfg"
  grep -qx 'VideoMemoryScale = 0.50' "$d/adv_options.ini"
  printf '%s\n' 'setcl -1202901244 "95"' 'setcl 1659218611 "2"' 'setcl 1847523626 "Enabled + Boost"' 'setcl -1956509584 "0"' > "$d/config.cfg"
done
sil_iw8_tune_prefix "$iw8_ca_prefix" .hw
for d in "$players" "$plain"; do
  grep -qx 'setcl -1202901244 "95"' "$d/config.cfg"
  grep -qx 'setcl 1659218611 "2"' "$d/config.cfg"
  grep -qx 'setcl 1847523626 "Enabled + Boost"' "$d/config.cfg"
  grep -qx 'setcl -1956509584 "1"' "$d/config.cfg"
  grep -qx 'setcl 927356470 "Enabled"' "$d/config.cfg"
done
grep -qx 'setcl 1659218611 "3"' "$players/config-a.cfg"
cmp "$tmp/short" "$players/settings.short.iw8"
cmp "$tmp/high" "$plain/settings.known.iw8"
test ! -e "$plain/.sil-settings.known.iw8.before-streaming"
echo 'PASS IW8 1.44 first real config, retained customizations and untouched binaries'

# Select the preset with synthetic hardware. No real mode changes, process
# shutdown or Wine launches are allowed in these fixtures.
(
  sil_iw8_paths 144
  unset IW8MOD_WORKERS IW8MOD_VRAM_SCALE IW8MOD_CA_DRAWABLES IW8MOD_MAX_DRAWABLES IW8MOD_RES
  IW8MOD_PERF_TUNE=1 IW8MOD_DISPLAY_MODE=1
  SIL_DISPLAYMODE_BIN="$tmp/mock-display"
  mkdir -p "$home/logs"
  cat > "$SIL_DISPLAYMODE_BIN" <<'DISPLAY'
#!/bin/bash
case "$1" in
  current) echo '5120 2880 60' ;;
  restore) exit 0 ;;
  plan) echo "$2 $3 ${MOCK_HZ:-120} 1x $2 $3" ;;
  *) exit 2 ;;
esac
DISPLAY
  chmod +x "$SIL_DISPLAYMODE_BIN"
  pkill() { return 0; }
  sleep() { return 0; }
  sysctl() {
    case "$2" in
      hw.memsize) echo "$((ram * 1073741824))" ;;
      hw.perflevel0.physicalcpu) echo "$pc" ;;
      machdep.cpu.brand_string) echo "$brand" ;;
      kern.osversion) [ -n "${mock_os_build:-}" ] && echo "$mock_os_build" || return 1 ;;
      *) return 1 ;;
    esac
  }
  ioreg() { echo "\"gpu-core-count\" = $gc"; }
  check_mac() {
    brand="$1"; ram=$2; gc=$3; pc=$4
    local p="$tmp/matrix/$brand-$ram-$gc-$pc"
    mkdir -p "$p"
    sil_iw8_tune_prefix "$p" .hw 1
    local got="$gpu_tier/$cfg_w/$workers/$render_res/$vram_scale/$tex_res/$iw8_drawables"
    if [[ "$got" != "$5" ]]; then echo "$brand $ram/$gc/$pc got $got expected $5" >&2; exit 1; fi
  }
  # Tier / display width / workers / scale% / video memory / texture / drawables (3 on >=16 GB, 2 on <=12 GB).
  check_mac 'Apple M1'         8  7  4  1/1920/3/80/0.50/3/2
  check_mac 'Apple M1 Pro'    16 16  8  1/1920/6/85/0.50/0/3
  check_mac 'Apple M1 Pro'    16 14  6  1/1920/4/85/0.50/0/3
  check_mac 'Apple M1 Pro'    32 16  8  1/1920/6/100/0.60/0/3
  check_mac 'Apple M1 Max'    32 32  8  2/2560/6/100/0.75/0/3
  check_mac 'Apple M1 Ultra'  64 64 16  3/2560/8/100/0.85/0/3
  check_mac 'Apple M2 Pro'    16 16  8  1/1920/6/85/0.50/1/3
  check_mac 'Apple M3 Pro'    18 18  6  2/2560/4/85/0.50/1/3
  check_mac 'Apple M4 Max'    48 40 12  3/2560/8/100/0.85/0/3
  check_mac 'Apple M5'        24 10  4  1/1920/3/100/0.60/1/3
  check_mac 'Apple M9 Future' 64 40 12  4/3840/8/100/0.85/0/3
  check_mac 'Apple M1 Pro'    16 0x10 unknown 1/1920/3/85/0.50/1/3
  check_mac 'Apple M1 Pro'    16 12.3 8 1/1920/6/85/0.50/1/3
  brand='Apple M1 Pro'; ram=16; gc=16; pc=8
  p="$tmp/verdansk-pro"
  d="$p/drive_c/users/crossover/Documents/Call of Duty Modern Warfare (1.44.0)/players"
  mkdir -p "$d"
  printf '%s\n' 'setcl 1659218611 "1"' 'setcl 1650431234 "50.000"' 'setcl -1202901244 "96"' 'setcl 1847523626 "Disabled"' > "$d/config.cfg"
  printf '%s\n' 'iw8-v5:M1:16g:16g:t1:8p:w6:1:Low:85:0.50' > "$d/.hw"
  echo 'config.cfg' > "$d/.hw.profiles"
  sil_iw8_tune_prefix "$p" .hw 1
  grep -qx 'setcl 1659218611 "0"' "$d/config.cfg"
  grep -qx 'setcl 1650431234 "120.000"' "$d/config.cfg"
  grep -qx 'setcl -1202901244 "96"' "$d/config.cfg"
  grep -qx 'setcl 1847523626 "Disabled"' "$d/config.cfg"
  printf '%s\n' 'setcl 1659218611 "1"' 'setcl 1650431234 "90.000"' > "$d/config.cfg"
  MOCK_HZ=160 sil_iw8_tune_prefix "$p" .hw 1
  grep -qx 'setcl 1659218611 "1"' "$d/config.cfg"
  grep -qx 'setcl 1650431234 "90.000"' "$d/config.cfg"
  IW8MOD_PERF_TUNE=0 sil_iw8_tune_prefix "$p" .hw 1
  [[ "$iw8_drawables" == 3 ]]
  sil_iw8_tune_prefix "$tmp/matrix" .hw 0
  [[ "$iw8_drawables" == 3 && "$tex_res" == 1 ]]
  IW8MOD_CA_DRAWABLES=2 IW8MOD_WORKERS=5 IW8MOD_VRAM_SCALE=0.45 IW8MOD_RES='2048 1152' sil_iw8_tune_prefix "$tmp/matrix" .hw 1
  [[ "$iw8_drawables/$workers/$vram_scale/$target_res" == '2/5/0.45/2048 1152' ]]
  IW8MOD_MAX_DRAWABLES=2 sil_iw8_tune_prefix "$tmp/matrix" .hw 1
  [[ "$iw8_drawables" == 2 ]]
  IW8MOD_CA_DRAWABLES=3 IW8MOD_MAX_DRAWABLES=2 sil_iw8_tune_prefix "$tmp/matrix" .hw 1
  [[ "$iw8_drawables" == 3 ]]

  # Resolve the CrossArch graphics environment on a simulated M1 Pro, then
  # switch builds and Apple Silicon generations in the same shell to detect
  # any leaked defaults and verify M2+ Apple8+ shader guards & .os<build> isolation.
  unset IW8MOD_D3DM_MTL4 IW8MOD_D3DM_FAST_IR IW8MOD_FAST_IR IW8MOD_D3DM_BOUNDS_CHECK
  unset IW8MOD_D3DM_SAMPLE_NAN_TO_ZERO IW8MOD_D3DM_FLUSH_POS_INF_TO_NAN
  unset IW8MOD_D3DM_POSITION_INVARIANCE IW8MOD_D3DM_EXE_OVERRIDE
  unset IW8MOD_FLUSH_FRAG_NAN MW19_FLUSH_FRAG_NAN IW8MOD_OS_BUILD
  unset IW8MOD_AIR_DISCARD_NORETURN IW8MOD_METALFE_REASSOCIATE IW8MOD_AGX3_HOIST
  unset IW8MOD_D3DM_RGB32_TYPED_BUFFERS D3DM_SUPPORT_RGB32_TYPED_BUFFERS IW8MOD_STAGE_BC SIL_STAGE_BC IW8MOD_BC_STAGE_MASK SIL_BC_STAGE_MASK IW8MOD_IR_COHERENT_MASK SIL_IR_COHERENT_MASK IW8MOD_MTLFX_REACTIVE_MODE SIL_MTLFX_REACTIVE_MODE
  mock_os_build=26C62
  custom_hash=$(printf 'custom.exe' | /usr/bin/shasum -a 256 | /usr/bin/awk '{print substr($1, 1, 6)}')
  check_crossarch_metal() {
    local want=$1 want_ov=$2 want_suffix=$3
    (
      local flush_frag_nan iw8_eff_stage_bc=0 iw8_eff_rm="" iw8_eff_vram_cap=""
      sil_iw8_crossarch_metal
      local got="$D3DM_MTL4/$WINE_METAL_MAX_DRAWABLES/$D3DM_BOUNDS_CHECK/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_POSITION_INVARIANCE/$flush_frag_nan"
      if [[ "$got" != "$want" ]]; then echo "CrossArch got $got expected $want" >&2; exit 1; fi
      if [[ "$D3DM_EXE_OVERRIDE" != "$want_ov" ]]; then echo "CrossArch exe_ov got $D3DM_EXE_OVERRIDE expected $want_ov" >&2; exit 1; fi
      if [[ "$DIRHELPER_USER_DIR_SUFFIX" != "$want_suffix" ]]; then
        echo "CrossArch suffix got $DIRHELPER_USER_DIR_SUFFIX expected $want_suffix" >&2; exit 1
      fi
    )
  }
  sil_iw8_tune_prefix "$iw8_ca_prefix" .sil-iw8-ca-hw 1
  [[ "$tex_res/$render_res/$aa_mode" == '0/85/SMAA 1x' ]]
  # M1 (Apple7) Verdansk 1.44 defaults: Metal 3, sbm=0x100, coh=0x100, nan=0,0, pi=0, gotg.exe (fnf1), rm=0
  check_crossarch_metal 0/3/1/0/0/0/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.sbm100.coh100.os26C62
  (
    flush_frag_nan= iw8_eff_stage_bc=0 iw8_eff_rm="" iw8_eff_vram_cap=""
    sil_iw8_crossarch_metal
    test "$iw8_eff_stage_bc" = 1 && test "$SIL_STAGE_BC" = 1 && test "$SIL_BC_STAGE_MASK" = 0x100
    test "$SIL_IR_COHERENT_MASK" = 0x100 && test "$iw8_eff_rm" = 0 && test "$SIL_MTLFX_REACTIVE_MODE" = 0
  )
  (
    flush_frag_nan= iw8_eff_stage_bc=0 iw8_eff_rm="" iw8_eff_vram_cap=""
    IW8MOD_STAGE_BC=0 IW8MOD_IR_COHERENT_MASK=off IW8MOD_MTLFX_REACTIVE_MODE=off sil_iw8_crossarch_metal
    test "$iw8_eff_stage_bc" = 0 && test "$SIL_STAGE_BC" = 0 && test -z "${SIL_BC_STAGE_MASK+x}"
    test -z "${SIL_IR_COHERENT_MASK+x}" && test -z "${SIL_MTLFX_REACTIVE_MODE+x}" && test -z "$iw8_eff_rm"
    test "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.os26C62"
  )
  # M2+ (Apple8+) Verdansk 1.44 keeps nan=1,1 + pi=1 alongside sbm=0x100 + coh=0x100 + gotg.exe
  (
    chip_gen=2
    check_crossarch_metal 0/3/1/1/1/1/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.coh100.os26C62
  )
  IW8MOD_D3DM_FAST_IR=1 check_crossarch_metal 0/3/0/0/0/0/0 IW8Mod-Siliconium-CA io.siliconium.iw8mod.144.crossarch.mtl0.bc0.nan00.pi0.fnf0.coh100.os26C62
  IW8MOD_FAST_IR=1 check_crossarch_metal 0/3/0/0/0/0/0 IW8Mod-Siliconium-CA io.siliconium.iw8mod.144.crossarch.mtl0.bc0.nan00.pi0.fnf0.coh100.os26C62
  IW8MOD_CA_DRAWABLES=2 sil_iw8_tune_prefix "$iw8_ca_prefix" .sil-iw8-ca-hw 1
  IW8MOD_D3DM_MTL4=1 IW8MOD_D3DM_BOUNDS_CHECK=0 IW8MOD_D3DM_EXE_OVERRIDE=custom.exe \
    check_crossarch_metal 1/2/0/0/0/0/1 custom.exe "io.siliconium.iw8mod.144.crossarch.mtl1.bc0.nan00.pi0.ovcustomexe_${custom_hash}.coh100.os26C62"
  IW8MOD_D3DM_SAMPLE_NAN_TO_ZERO=1 IW8MOD_D3DM_FLUSH_POS_INF_TO_NAN=1 IW8MOD_D3DM_POSITION_INVARIANCE=1 \
    check_crossarch_metal 0/2/1/1/1/1/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.coh100.os26C62
  AIR_DISCARD_FRAGMENT_NORETURN=1 METALFE_EARLY_REASSOCIATE=1 LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF=1 \
    check_crossarch_metal 0/2/1/0/0/0/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.sbm100.coh100.os26C62
  IW8MOD_AGX3_HOIST=1 \
    check_crossarch_metal 0/2/1/0/0/0/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.hoist1.sbm100.coh100.os26C62
  IW8MOD_METALFE_REASSOCIATE=1 \
    check_crossarch_metal 0/2/1/0/0/0/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.reassoc1.sbm100.coh100.os26C62
  IW8MOD_AIR_DISCARD_NORETURN=1 \
    check_crossarch_metal 0/2/1/0/0/0/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.air1.sbm100.coh100.os26C62
  IW8MOD_D3DM_RGB32_TYPED_BUFFERS=0 \
    check_crossarch_metal 0/2/1/0/0/0/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.rgb0.sbm100.coh100.os26C62
  IW8MOD_STAGE_BC=0 \
    check_crossarch_metal 0/2/1/0/0/0/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.coh100.os26C62
  IW8MOD_BC_STAGE_MASK=0x140 \
    check_crossarch_metal 0/2/1/0/0/0/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.sbm140.coh100.os26C62
  # SIL_IR_FLUSH_FRAG_NAN cache isolation (.ffn0/.ffn1), precedence, off/default, and IW8MOD_METAL4_OPT=0 opt-out
  SIL_IR_FLUSH_FRAG_NAN=0 \
    check_crossarch_metal 0/2/1/0/0/0/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.sbm100.ffn0.coh100.os26C62
  IW8MOD_IR_FLUSH_FRAG_NAN=1 SIL_IR_FLUSH_FRAG_NAN=0 \
    check_crossarch_metal 0/2/1/0/0/0/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.sbm100.ffn1.coh100.os26C62
  SIL_IR_FLOAT_TO_UNORM=1 IW8MOD_IR_FLUSH_FRAG_NAN=0 \
    check_crossarch_metal 0/2/1/0/0/0/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.sbm100.ftu1.ffn0.coh100.os26C62
  (
    flush_frag_nan= iw8_eff_stage_bc=0 iw8_eff_rm="" iw8_eff_vram_cap=""
    SIL_IR_FLUSH_FRAG_NAN=1 IW8MOD_IR_FLUSH_FRAG_NAN=off sil_iw8_crossarch_metal
    test "${SIL_IR_FLUSH_FRAG_NAN-<unset>}" = "<unset>"
    test "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.sbm100.coh100.os26C62"
  )
  (
    flush_frag_nan= iw8_eff_stage_bc=0 iw8_eff_rm="" iw8_eff_vram_cap=""
    SIL_IR_FLUSH_FRAG_NAN=1 IW8MOD_METAL4_OPT=0 sil_iw8_crossarch_metal
    test "${SIL_IR_FLUSH_FRAG_NAN-<unset>}" = "<unset>"
    test "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.os26C62"
  )
  IW8MOD_OS_BUILD='../26C62-beta' \
    check_crossarch_metal 0/2/1/0/0/0/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.sbm100.coh100.os26C62beta
  IW8MOD_OS_BUILD='' \
    check_crossarch_metal 0/2/1/0/0/0/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.sbm100.coh100
  sil_iw8_paths 164
  check_mac 'Apple M1 Pro' 16 16 8 1/1920/6/85/0.50/1/3
  check_crossarch_metal 1/3/0/0/0/1/1 gotg.exe io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi1.fnf1.os26C62
  # M10: position invariance and fragment-NaN/profile selection produce distinct suffixes
  IW8MOD_D3DM_POSITION_INVARIANCE=0 \
    check_crossarch_metal 1/3/0/0/0/0/1 gotg.exe io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi0.fnf1.os26C62
  IW8MOD_FLUSH_FRAG_NAN=0 \
    check_crossarch_metal 1/3/0/0/0/1/0 IW8Mod-Siliconium-CA io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi1.fnf0.os26C62
  IW8MOD_D3DM_POSITION_INVARIANCE=0 IW8MOD_FLUSH_FRAG_NAN=0 \
    check_crossarch_metal 1/3/0/0/0/0/0 IW8Mod-Siliconium-CA io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi0.fnf0.os26C62
  IW8MOD_D3DM_EXE_OVERRIDE=custom.exe \
    check_crossarch_metal 1/3/0/0/0/1/1 custom.exe "io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi1.ovcustomexe_${custom_hash}.os26C62"
  check_mac 'Apple M2 Pro' 16 16 8 1/1920/6/85/0.50/1/3
  check_crossarch_metal 1/3/1/1/1/1/1 gotg.exe io.siliconium.iw8mod.crossarch.mtl1.bc1.nan11.pi1.fnf1.sbm100.os26C62
  check_mac 'Apple M3 Pro' 18 18 6 2/2560/4/85/0.50/1/3
  check_crossarch_metal 1/3/1/1/1/1/1 gotg.exe io.siliconium.iw8mod.crossarch.mtl1.bc1.nan11.pi1.fnf1.sbm100.os26C62
  check_mac 'Apple M5 Pro' 64 20 12 2/2560/8/100/0.85/0/3
  check_crossarch_metal 1/3/1/1/1/1/1 gotg.exe io.siliconium.iw8mod.crossarch.mtl1.bc1.nan11.pi1.fnf1.sbm100.os26C62
  IW8MOD_D3DM_FAST_IR=1 check_crossarch_metal 1/3/0/0/0/0/0 IW8Mod-Siliconium-CA io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi0.fnf0.os26C62
  echo 'PASS CrossArch Verdansk/Caldera M1 preservation, M2+/M3+/M5+ shader guards, .pi/.fnf/.ov/.rgb/.sbm/.air1/.reassoc1/.hoist1/.os<build> cache isolation and overrides'

  # Verify GPTK 4 version/ABI mismatch warnings on macOS 27.3+.
  warn_log="$tmp/gptk4-warn.log"
  [[ "$(sil_iw8_gptk4_compare_4_0b4 D3DMetal-4.0b3)" == older ]]
  [[ "$(sil_iw8_gptk4_compare_4_0b4 D3DMetal-4.0b4)" == exact ]]
  [[ "$(sil_iw8_gptk4_compare_4_0b4 D3DMetal-4.0b5)" == newer ]]
  [[ "$(sil_iw8_gptk4_compare_4_0b4 D3DMetal-4.0)" == newer ]]
  [[ "$(sil_iw8_gptk4_compare_4_0b4 D3DMetal-4.1)" == newer ]]
  [[ "$(sil_iw8_gptk4_compare_4_0b4 D3DMetal-4)" == unknown ]]
  : > "$warn_log"
  IW8MOD_MACOS_VERSION=27.2.1 sil_iw8_warn_gptk4_compat D3DMetal-4.0b3 "$warn_log" 0 ""
  test ! -s "$warn_log"
  IW8MOD_MACOS_VERSION=27.3 sil_iw8_warn_gptk4_compat D3DMetal-4.0b3 "$warn_log" 0 ""
  grep -Fq 'older than D3DMetal-4.0b4 on macOS 27.3' "$warn_log"
  : > "$warn_log"
  IW8MOD_MACOS_VERSION=27.3 sil_iw8_warn_gptk4_compat D3DMetal-4.0b4 "$warn_log" 1 ""
  test ! -s "$warn_log"
  IW8MOD_MACOS_VERSION=27.3 sil_iw8_warn_gptk4_compat D3DMetal-4.0b5 "$warn_log" 1 ""
  grep -Fq 'ARM64EC ABI gate fell back to standard (GPTK 4=D3DMetal-4.0b5' "$warn_log"
  : > "$warn_log"
  IW8MOD_MACOS_VERSION=27.3 sil_iw8_warn_gptk4_compat D3DMetal-4.0 "$warn_log" 1 ""
  grep -Fq 'ARM64EC ABI gate fell back to standard (GPTK 4=D3DMetal-4.0' "$warn_log"
  : > "$warn_log"
  IW8MOD_MACOS_VERSION=27.3 sil_iw8_warn_gptk4_compat D3DMetal-4.0b5 "$warn_log" 1 "wz144"
  test ! -s "$warn_log"
  echo 'PASS IW8 GPTK 4 version and ARM64EC ABI mismatch warnings on macOS 27.3+'

  # Verify non-silent CrossArch sc logging captures native Win32 errors cleanly.
  sc_log="$tmp/sc.log"
  : > "$sc_log"
  fake_sc_wine() {
    case "$2" in
      query) echo '012c:err:sc:query_service failed to open service 1060' >&2; return 36 ;;
      start) echo '012c:err:sc:wmain failed to start service 1053' >&2; return 29 ;;
    esac
  }
  sc_state=$(sil_iw8_crossarch_sc fake_sc_wine "$sc_log" query atvi-brynhildr) || true
  [[ "$sc_state" == MISSING ]]
  sil_iw8_crossarch_sc fake_sc_wine "$sc_log" start atvi-brynhildr >/dev/null || true
  grep -Fq 'sc query atvi-brynhildr rc=36 state=MISSING' "$sc_log"
  grep -Fq 'sc start atvi-brynhildr rc=29' "$sc_log"
  grep -Fq 'failed to start service 1053' "$sc_log"
  ! compgen -G "$home/logs/.iw8-sc.*" >/dev/null
  echo 'PASS IW8 CrossArch sc logging captures Win32 errors and cleans temp files'
)
echo 'PASS IW8 Apple silicon tiers, Verdansk M1 Pro migration, per-display refresh and overrides'

# Verify IW8-Mod controller env (delegates to shared crossarch-controllers.sh, never forces SDL_JOYSTICK_HIDAPI=0),
# MetalFX DLL guard, pre-Metal rc=134 abort detector, drivers/*.sys sync, and stop displaymode restore order.
(
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  . "$kit/tools/iw8mod.sh"
  unset SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS SDL_JOYSTICK_HIDAPI \
        SDL_JOYSTICK_HIDAPI_PS4 SDL_JOYSTICK_HIDAPI_PS4_RUMBLE \
        SDL_JOYSTICK_HIDAPI_PS5 SDL_JOYSTICK_HIDAPI_PS5_RUMBLE \
        SDL_JOYSTICK_HIDAPI_SWITCH SIL_INPUT_MONITORING SIL_PS4_BT_RUMBLE SIL_PS5_BT_RUMBLE SIL_PS_BT_RUMBLE
  SIL_INPUT_MONITORING=0 sil_iw8_controllers
  test "$SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS" = "1"
  test -z "${SDL_JOYSTICK_HIDAPI+x}"
  test "$SDL_JOYSTICK_HIDAPI_PS4" = "1"
  test "$SDL_JOYSTICK_HIDAPI_PS4_RUMBLE" = "1"
  test "$SDL_JOYSTICK_HIDAPI_PS5_RUMBLE" = "1"
  unset SDL_JOYSTICK_HIDAPI_PS4_RUMBLE SDL_JOYSTICK_HIDAPI_PS5_RUMBLE
  SIL_INPUT_MONITORING=0 SIL_PS_BT_RUMBLE=0 sil_iw8_controllers
  test -z "${SDL_JOYSTICK_HIDAPI_PS4_RUMBLE+x}"
  test -z "${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE+x}"
  grep -q 'sil_ca_setup_controller_env' "$kit/tools/iw8mod.sh"
  grep -q 'CGPreflightListenEventAccess' "$kit/tools/crossarch-controllers.sh"
  grep -q 'winebus\.sys winehid\.sys hidclass\.sys hidparse\.sys' "$kit/tools/iw8mod.sh"

  gdir="$tmp/g4" s32="$tmp/s32"
  mkdir -p "$gdir/wine/aarch64-windows" "$s32"
  if sil_iw8_has_metalfx_dll aarch64-windows "$gdir" "$s32"; then exit 1; fi
  printf 'x' > "$gdir/wine/aarch64-windows/nvngx-on-metalfx.dll"
  printf 'x' > "$s32/nvngx.dll"
  printf 'x' > "$s32/_nvngx.dll"
  sil_iw8_has_metalfx_dll aarch64-windows "$gdir" "$s32"

  printf 'assertion failed: ThreadContextRegisterState.cpp:395\n' > "$tmp/pre.log"
  sil_iw8_pre_metal_ca_abort "$tmp/pre.log"
  printf '[D3DMetal: init]\nThreadContextRegisterState.cpp:395\n' > "$tmp/post.log"
  if sil_iw8_pre_metal_ca_abort "$tmp/post.log"; then exit 1; fi

  home="$tmp/iw8-home"
  iw8_ca_prefix="$home/prefix-iw8-crossarch"
  iw8_ca_engine="$home/cache/iw8-crossarch-engine"
  mkdir -p "$home/logs" "$iw8_ca_prefix" "$iw8_ca_engine/bin"
  ord="$tmp/iw8-stop-order"
  : > "$ord"
  cat > "$tmp/dm" <<SH
#!/bin/bash
printf 'dm:%s\n' "\$*" >> "$ord"
SH
  cat > "$iw8_ca_engine/bin/wineserver" <<SH
#!/bin/bash
printf 'ws:%s\n' "\$*" >> "$ord"
SH
  chmod +x "$tmp/dm" "$iw8_ca_engine/bin/wineserver"
  SIL_DISPLAYMODE_BIN="$tmp/dm" sil_iw8_crossarch_stop
  dm_ln=$(grep -n '^dm:restore$' "$ord" | head -n1 | cut -d: -f1)
  ws_ln=$(grep -n '^ws:-k$' "$ord" | head -n1 | cut -d: -f1)
  test -n "$dm_ln" && test -n "$ws_ln" && test "$dm_ln" -lt "$ws_ln"
)
echo 'PASS IW8-Mod controllers, MetalFX guard, pre-Metal abort check, driver sync, and stop restore order'

# Verify MW2019 / Warzone 1.38.3.9489393 support:
# - undotted build.info detection, safe exclusive repair, conflict/symlink/read-only guards, idempotence
# - isolated -138 prefixes/caches/profile, Option A Automatic -> CrossArch (Metal 3) on macOS 27+ & Rosetta fallback
# - Rosetta wz144 stays strictly 0 on 1.38.3, 1847523626 untouched, .sil-iw8-user-graphics preserved across launches
# - non-executing discord_game_sdk.dll PE inspection
(
  v138="$tmp/mw19-138-mp-wz"
  mkdir -p "$v138/Data/config/99/f6"
  touch "$v138/ModernWarfare.exe"
  printf 'x' > "$v138/Data/config/99/f6/99f6826060befc85f6ae6d73934040c2"
  printf '\357\273\277Branch!STRING:0|Active!DEC:1|Build Key!HEX:16|Version!STRING:0\r\nretail|0||1.37.0.9000000\r\nretail|1|99f6826060befc85f6ae6d73934040c2|1.38.3.9489393\r\n' > "$v138/build.info"

  # Read-only discovery recognizes 1.38.3 undotted manifest without activating Verdansk 1.44.
  reject sil_iw8_is_verdansk "$v138"
  sil_iw8_select "$v138"
  test "$iw8_build_family" = 138
  test "$iw8_build_version" = 1.38.3.9489393
  test "$iw8_manifest_state" = undotted
  test "$iw8_build_key" = 99f6826060befc85f6ae6d73934040c2
  test "$iw8_build_config_ok" = 1
  check_paths -138 .138 1.38.3
  test ! -e "$v138/.build.info"

  # CrossArch Metal 3 + shader guards default on 1.38.3 with isolated .138 cache suffix.
  (
    unset IW8MOD_D3DM_MTL4 IW8MOD_D3DM_BOUNDS_CHECK IW8MOD_D3DM_SAMPLE_NAN_TO_ZERO IW8MOD_D3DM_FLUSH_POS_INF_TO_NAN
    chip_gen=5 IW8MOD_OS_BUILD=26A434 sil_iw8_crossarch_metal
    test "$D3DM_MTL4:$D3DM_BOUNDS_CHECK:$D3DM_SAMPLE_NAN_TO_ZERO:$D3DM_FLUSH_POS_INF_TO_NAN:$D3DM_EXE_OVERRIDE" = "0:1:1:1:gotg.exe"
    test "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.iw8mod.138.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.coh100.os26A434"
  )

  # Without explicit approval, sil_iw8_use blocks undotted build.info cleanly (zero writes).
  write_pe_exe "$v138/iw8-mod.exe"
  reject sil_iw8_use "$v138"
  [[ "$iw8_error" == *6036* && ! -e "$v138/.build.info" ]]

  # With approval, sil_iw8_use atomically creates byte-identical .build.info and stays idempotent.
  IW8MOD_REPAIR_BUILD_INFO=1 sil_iw8_use "$v138"
  cmp "$v138/build.info" "$v138/.build.info"
  test "$iw8_manifest_state" = dotted
  sil_iw8_repair_build_info "$v138"
  cmp "$v138/build.info" "$v138/.build.info"

  # Conflict preserves both files and fails cleanly.
  printf ' ' >> "$v138/.build.info"
  reject sil_iw8_select "$v138"
  [[ "$iw8_error" == *"different contents"* ]]
  reject sil_iw8_repair_build_info "$v138"
  test -s "$v138/build.info" && test -s "$v138/.build.info"

  # Symlink manifest rejected without following.
  rm -f "$v138/.build.info"
  ln -s "$v138/build.info" "$v138/.build.info"
  reject sil_iw8_select "$v138"
  [[ "$iw8_error" == *"regular file"* ]]
  rm -f "$v138/.build.info"

  # Read-only directory reports actionable error without creating partial files.
  ro138="$tmp/ro-138"
  mkdir "$ro138"
  cp "$v138/build.info" "$ro138/build.info"
  chmod 555 "$ro138"
  ro_err=$(sil_iw8_repair_build_info "$ro138" 2>&1 || true)
  chmod 755 "$ro138"
  [[ "$ro_err" == *read-only* && ! -e "$ro138/.build.info" ]]

  # Discord DLL PE64 non-executing inspection (absent, Themida section, clean unknown, invalid).
  sil_iw8_inspect_discord_dll "$v138"
  test "$iw8_discord_state" = absent
  /usr/bin/python3 - "$v138/discord_game_sdk.dll" <<'PY'
import struct, sys
buf = bytearray(0x400)
buf[0:2] = b"MZ"
struct.pack_into("<I", buf, 0x3C, 0x80)
buf[0x80:0x84] = b"PE\0\0"
struct.pack_into("<HH", buf, 0x84, 0x8664, 1)
struct.pack_into("<H", buf, 0x94, 0xF0)
struct.pack_into("<H", buf, 0x98, 0x20B)
sec_off = 0x80 + 24 + 0xF0
buf[sec_off:sec_off + 8] = b".themida"
open(sys.argv[1], "wb").write(buf)
PY
  sil_iw8_inspect_discord_dll "$v138"
  test "$iw8_discord_state" = themida
  /usr/bin/python3 - "$v138/discord_game_sdk.dll" <<'PY'
import struct, sys
buf = bytearray(0x400)
buf[0:2] = b"MZ"
struct.pack_into("<I", buf, 0x3C, 0x80)
buf[0x80:0x84] = b"PE\0\0"
struct.pack_into("<HH", buf, 0x84, 0x8664, 1)
struct.pack_into("<H", buf, 0x94, 0xF0)
struct.pack_into("<H", buf, 0x98, 0x20B)
sec_off = 0x80 + 24 + 0xF0
buf[sec_off:sec_off + 8] = b".text\0\0\0"
open(sys.argv[1], "wb").write(buf)
PY
  sil_iw8_inspect_discord_dll "$v138"
  test "$iw8_discord_state" = unknown

  # 1.38.3 profile safety: omits unverified 1847523626, skips SEMV 40, and preserves
  # explicit Graphics Config Editor saves stamped in .sil-iw8-user-graphics (GPTK & FEX).
  p138="$tmp/pfx-138"
  players138="$p138/drive_c/users/crossover/Documents/Call of Duty Modern Warfare (1.38.3)/players"
  mkdir -p "$players138"
  sil_iw8_tune_profiles "$p138" ".sil-iw8-ca-hw" "sig-138" 1 1 64 0.85 8 "1920x1080" 100 0 High "SMAA T2x" 1.38.3 60
  test -f "$players138/config.cfg"
  ! grep -Fq '1847523626' "$players138/config.cfg"
  grep -Fq 'pending ' "$players138/.sil-iw8-ca-hw.profiles"
  # Simulate user saving custom Balanced settings via Siliconium's Graphics Config Editor.
  printf 'setcl 1950622058 "85"\nsetcl -1202901244 "85"\nsetcl 1659218611 "1"\nsetcl -1457215672 "Low"\nsetcl 834974127 "SMAA 1x"\nsetcl -2074405569 "SMAA 1x"\nsetcl -2010075995 "TEXTURE_FILTER_ANISO16X"\n' > "$players138/config.cfg"
  user_sha=$(/usr/bin/shasum -a 256 "$players138/config.cfg" | awk '{print $1}')
  printf '%s config.cfg\n' "$user_sha" > "$players138/.sil-iw8-user-graphics"
  sil_iw8_tune_profiles "$p138" ".sil-iw8-ca-hw" "sig-138" 1 1 64 0.85 8 "1920x1080" 100 0 High "SMAA T2x" 1.38.3 60
  grep -Fq 'setcl 1950622058 "85"' "$players138/config.cfg"
  grep -Fq 'setcl -1457215672 "Low"' "$players138/config.cfg"
)
echo 'PASS IW8-Mod 1.38.3 discovery, safe .build.info repair, CrossArch Metal 3 default, Discord DLL check, and Graphics Config preservation'

# End-to-end dry-run of sil_iw8_crossarch_play for Verdansk 1.44:
# verifies Direct Scanout default, IW8MOD_MIC_CAPTURE=0 default, MW19_BINK_FIX=1,
# WINEDEBUG=-all,err+virtual,err+seh, libdx12-metal4-opt-arm64.dylib dynamic VRAM cap
# with SIL_STAGE_BC=0, quiet wineserver msync log, pre-Metal rc=5 single retry,
# and complete iw8mod.log telemetry.
(
  e2e_home="$tmp/ca-e2e-home"
  e2e_kit="$tmp/ca-e2e-kit"
  e2e_game="$tmp/ca-e2e-wz144"
  e2e_eng="$e2e_home/cache/iw8-crossarch-engine"
  e2e_gptk="$e2e_home/cache/gptk4"
  mkdir -p "$e2e_home/logs" "$e2e_home/cache" "$e2e_game" \
    "$e2e_kit/tools" "$e2e_kit/payload/bo7" "$e2e_kit/payload/dx12" "$e2e_kit/payload/mw19" "$e2e_kit/payload/iw8mod/lua_addon/ui" \
    "$e2e_eng/bin" "$e2e_eng/lib/wine/aarch64-windows" "$e2e_eng/lib/wine/aarch64-unix" \
    "$e2e_eng/lib/external/CrossArchitecture.framework" \
    "$e2e_gptk/D3DMetal.framework/Versions/A" "$e2e_gptk/CrossArchitecture.framework/Versions/A" \
    "$e2e_gptk/external" "$e2e_gptk/wine/aarch64-unix" "$e2e_gptk/wine/aarch64-windows"
  cp "$kit/tools/"{iw8mod.sh,iw8-profile.sh,iw8-defaults.py,iw8-crossarch-abi.sh,dx12-common.sh,dx12-display.sh,crossarch-engine.sh,crossarch-controllers.sh,digest.sh} "$e2e_kit/tools/"
  cp "$kit/payload/iw8mod/Bots.gsc" "$e2e_kit/payload/iw8mod/"
  cp "$kit/payload/iw8mod/lua_addon/ui/LUIRoot.lua" "$e2e_kit/payload/iw8mod/lua_addon/ui/"
  printf 'ov\n' > "$e2e_kit/payload/bo7/crossarch-overlay.tar.xz"
  cp "$kit/payload/mw19/libmw19-crossarch-arm64.dylib" "$e2e_kit/payload/mw19/"
  cp "$kit/payload/dx12/"{libdx12-reflex-sleep-arm64.dylib,libdx12-direct-scanout-arm64.dylib} \
    "$e2e_kit/payload/dx12/"
  clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
    -install_name "@rpath/libdx12-shader-cache-arm64.dylib" \
    -Wl,-weak_library,"$kit/tools/libCoreFSCache.tbd" \
    -o "$e2e_kit/payload/dx12/libdx12-shader-cache-arm64.dylib" "$kit/tools/dx12-shader-cache-arm64.c"
  clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
    -install_name "@rpath/libdx12-metal4-opt-arm64.dylib" \
    -o "$e2e_kit/payload/dx12/libdx12-metal4-opt-arm64.dylib" \
    "$kit/tools/dx12-metal4-opt-arm64.c" "$kit/tools/dx12-metal4-opt-arm64.S"
  codesign -fs - "$e2e_kit/payload/dx12/libdx12-shader-cache-arm64.dylib" \
    "$e2e_kit/payload/dx12/libdx12-metal4-opt-arm64.dylib" >/dev/null 2>&1
  printf 'D3DMetal-4.0b4\n' > "$e2e_gptk/VERSION"
  printf 'stub\n' > "$e2e_gptk/D3DMetal.framework/Versions/A/D3DMetal"
  printf 'stub\n' > "$e2e_gptk/CrossArchitecture.framework/Versions/A/CrossArchitecture"
  printf 'stub\n' > "$e2e_gptk/external/libd3dshared.dylib"
  printf 'stub\n' > "$e2e_gptk/wine/aarch64-unix/libcrossarchitecture.so"
  printf 'stub\n' > "$e2e_gptk/wine/aarch64-windows/libcrossarchitecture.dll"
  printf 'stub\n' > "$e2e_gptk/wine/aarch64-windows/d3d12.dll"
  printf 'stub\n' > "$e2e_gptk/wine/aarch64-windows/d3d12core.dll"
  printf 'stub\n' > "$e2e_gptk/wine/aarch64-windows/dxgi.dll"
  printf 'stub\n' > "$e2e_gptk/wine/aarch64-windows/nvngx-on-metalfx.dll"
  touch "$e2e_eng/lib/wine/aarch64-unix/ntdll.so" "$e2e_eng/lib/wine/aarch64-windows/ntdll.dll" \
    "$e2e_eng/lib/wine/aarch64-windows/libcrossarchitecture.dll" "$e2e_eng/lib/wine/aarch64-unix/libcrossarchitecture.so" \
    "$e2e_eng/lib/external/CrossArchitecture.framework/CrossArchitecture"
  printf 'Active|Version\n1|1.44.0.10435696\n' > "$e2e_game/.build.info"
  printf 'exe\n' > "$e2e_game/ModernWarfare.exe"
  write_pe_exe "$e2e_game/iw8-mod.exe"
  printf 'drv\n' > "$e2e_game/brynhildr.sys"

  cat > "$e2e_eng/bin/wineserver" <<'EOF'
#!/bin/bash
printf 'ws:%s|mlog=%s\n' "$*" "${MW4_MSYNC_LOG:-unset}" >> "$SIL_E2E_LOG"
exit 0
EOF
  # Compile a tiny non-SIP arm64 fake wine executable so macOS preserves
  # DYLD_INSERT_LIBRARIES AND verifies all 5 real arm64 dylibs load & coexist cleanly.
  cat > "$tmp/e2e_wine.c" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static const char *ge(const char *k) { const char *v = getenv(k); return v ? v : ""; }

int main(int argc, char **argv) {
    const char *logp = ge("SIL_E2E_LOG");
    FILE *f = fopen(logp, "a");
    if (f) {
        fprintf(f, "wine:");
        for (int i = 1; i < argc; i++) fprintf(f, "%s%s", i > 1 ? " " : "", argv[i]);
        fprintf(f, "|dbg=%s|mic=%s|bink=%s|bsync=%s|sbc=%s|sbm=%s|coh=%s|rm=%s|bll=%s|vram=%s|m4exe=%s|dsexe=%s|rfexe=%s|scexe=%s|draw=%s|ov=%s|cap=%s|eft=%s|dyld=%s\n",
                ge("WINEDEBUG"), ge("IW8MOD_MIC_CAPTURE"), ge("MW19_BINK_FIX"),
                ge("MW19_BINK_SYNC_ONLY"), ge("SIL_STAGE_BC"), ge("SIL_BC_STAGE_MASK"),
                ge("SIL_IR_COHERENT_MASK"), ge("SIL_MTLFX_REACTIVE_MODE"),
                ge("SIL_REFLEX_BOOST_ON_LL"), ge("SIL_VRAM_BUDGET_MB"),
                ge("SIL_METAL4_OPT_EXE"), ge("SIL_DIRECT_SCANOUT_EXE"),
                ge("SIL_REFLEX_EXE"), ge("SIL_MTL_CACHE_EXE"),
                ge("WINE_METAL_MAX_DRAWABLES"),
                ge("WINEDLLOVERRIDES"), ge("SIL_CAP_FIX"), ge("SIL_EFT_W3D_FIX"),
                ge("DYLD_INSERT_LIBRARIES"));
        fclose(f);
    }
    if (argc > 1 && strcmp(argv[1], "wineboot") == 0) {
        const char *pfx = ge("WINEPREFIX");
        char p[1024];
        snprintf(p, sizeof(p), "%s/drive_c", pfx); mkdir(p, 0755);
        snprintf(p, sizeof(p), "%s/drive_c/windows", pfx); mkdir(p, 0755);
        snprintf(p, sizeof(p), "%s/drive_c/windows/system32", pfx); mkdir(p, 0755);
        snprintf(p, sizeof(p), "%s/drive_c/users", pfx); mkdir(p, 0755);
        snprintf(p, sizeof(p), "%s/drive_c/users/crossover", pfx); mkdir(p, 0755);
        snprintf(p, sizeof(p), "%s/system.reg", pfx);
        FILE *r = fopen(p, "w"); if (r) { fputs("WINE REGISTRY Version 2\n", r); fclose(r); }
        snprintf(p, sizeof(p), "%s/user.reg", pfx);
        r = fopen(p, "w"); if (r) { fputs("WINE REGISTRY Version 2\n", r); fclose(r); }
    } else if (argc > 1 && strcmp(argv[1], "regedit") == 0) {
        const char *pfx = ge("WINEPREFIX");
        const char *cap = ge("SIL_E2E_REG_CAP");
        if (cap[0]) {
            char src[1024];
            snprintf(src, sizeof(src), "%s/drive_c/iw8-crossarch-setup.reg", pfx);
            FILE *in = fopen(src, "rb"), *out = fopen(cap, "wb");
            if (in && out) {
                char buf[4096]; size_t n;
                while ((n = fread(buf, 1, sizeof(buf), in)) > 0) fwrite(buf, 1, n, out);
            }
            if (in) fclose(in);
            if (out) fclose(out);
        }
    } else if (argc > 1 && strcmp(argv[1], "C:\\iw8mod\\iw8-mod.exe") == 0) {
        const char *flag = ge("SIL_E2E_FIRST_DONE");
        if (access(flag, F_OK) != 0) {
            FILE *ff = fopen(flag, "w"); if (ff) fclose(ff);
            fprintf(stderr, "wine: Unhandled page fault on read access to 0000000000000000\n");
            return 5;
        }
    }
    return 0;
}
EOF
  clang -arch arm64 -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0 \
    -o "$e2e_eng/bin/wine" "$tmp/e2e_wine.c"
  codesign -fs - "$e2e_eng/bin/wine" >/dev/null 2>&1
  chmod +x "$e2e_eng/bin/wineserver"

  export SIL_E2E_LOG="$e2e_home/e2e.log"
  export SIL_E2E_FIRST_DONE="$e2e_home/first-done"
  export SIL_E2E_REG_CAP="$e2e_home/captured.reg"
  export SIL_TEST_MODE=1
  kit="$e2e_kit" home="$e2e_home"
  . "$kit/tools/iw8mod.sh"
  sil_iw8_crossarch_ensure_engine() { return 0; }
  sil_iw8_watch_settings() { return 0; }
  sil_dx12_detect_hw() {
    mem_gb=16; ram_gb=16; gpu_cores=16; pcores=8; cpu_brand="Apple M1 Pro"
    chip_gen=1; gpu_weight=16; gpu_score=256; gpu_tier=1; hw_detected=1
  }
  unset IW8MOD_MIC_CAPTURE IW8MOD_BINK_FIX IW8MOD_STAGE_BC IW8MOD_VRAM_BUDGET_MB IW8MOD_CA_DRAWABLES IW8MOD_MAX_DRAWABLES IW8MOD_MSYNC_LOG
  IW8MOD_ARCH=arm64 IW8MOD_MACOS_VERSION=27.3 IW8MOD_ENGINE=rosetta IW8MOD_FEX=1 \
    IW8MOD_DISPLAY_MODE=0 SIL_DISPLAYMODE_BIN=/nonexistent SIL_GAMEPOLICYCTL_BIN=/nonexistent \
    sil_iw8_use "$e2e_game"
  IW8MOD_ARCH=arm64 IW8MOD_MACOS_VERSION=27.3 IW8MOD_ENGINE=rosetta IW8MOD_FEX=1 \
    IW8MOD_DISPLAY_MODE=0 SIL_DISPLAYMODE_BIN=/nonexistent SIL_GAMEPOLICYCTL_BIN=/nonexistent \
    sil_iw8_crossarch_play

  # Verify EnableLUA=0 was written to iw8-crossarch-setup.reg.
  grep -Fq '[HKEY_LOCAL_MACHINE\Software\Microsoft\Windows\CurrentVersion\Policies\System]' "$SIL_E2E_REG_CAP"
  grep -Fq '"EnableLUA"=dword:00000000' "$SIL_E2E_REG_CAP"
  # Verify brynhildr.sys did NOT pre-register atvi-brynhildr and stopped zprx-brynhildr on teardown.
  ! grep -Fq 'sc create atvi-brynhildr' "$SIL_E2E_LOG"
  ! grep -Fq 'sc start atvi-brynhildr' "$SIL_E2E_LOG"
  grep -Fq 'wine:sc stop zprx-brynhildr|' "$SIL_E2E_LOG"
  # Verify pre-Metal rc=5 triggered exactly one retry (2 iw8-mod.exe invocations total, no Battle.net token args).
  test "$(grep -Fc 'wine:C:\iw8mod\iw8-mod.exe|' "$SIL_E2E_LOG")" -eq 2
  # Verify Direct Scanout + Metal4 Opt (VRAM cap 6144 + sbm=0x100 + coh=0x100 + rm=0) + Reflex boost-on-LL + mic=0 + bink=1 + drawables=3 + WINEDEBUG + ucrtbase=b + version=n,b + SIL_*_EXE.
  game_line=$(grep -F 'wine:C:\iw8mod\iw8-mod.exe|' "$SIL_E2E_LOG" | head -n1)
  echo "$game_line" | grep -Fq '|dbg=-all,err+virtual,err+seh|mic=0|bink=1|bsync=0|sbc=1|sbm=0x100|coh=0x100|rm=0|bll=1|vram=6144|m4exe=ModernWarfare.exe,game_dx12_ship_replay.exe|dsexe=ModernWarfare.exe,game_dx12_ship_replay.exe|rfexe=ModernWarfare.exe,game_dx12_ship_replay.exe|scexe=ModernWarfare.exe,game_dx12_ship_replay.exe|draw=3|'
  echo "$game_line" | grep -Fq 'version=n,b;'
  echo "$game_line" | grep -Fq 'd3d12,d3d12core,d3d11,d3d10,dxgi,ucrtbase=b'
  echo "$game_line" | grep -Fq 'C:\iw8mod\vcruntime140,C:\iw8mod\msvcp140,C:\iw8mod\concrt140=n,b'
  echo "$game_line" | grep -Fq 'libmw19-crossarch-arm64.dylib'
  echo "$game_line" | grep -Fq 'libdx12-reflex-sleep-arm64.dylib'
  echo "$game_line" | grep -Fq 'libdx12-direct-scanout-arm64.dylib'
  echo "$game_line" | grep -Fq 'libdx12-shader-cache-arm64.dylib'
  echo "$game_line" | grep -Fq 'libdx12-metal4-opt-arm64.dylib'
  # Verify wineserver msync logging is quiet by default.
  grep -Fq 'ws:-p60|mlog=unset' "$SIL_E2E_LOG"
  # Verify telemetry & deprecated engine note logged cleanly in iw8mod.log.
  grep -Fq 'sbm=0x100 coh=0x100' "$e2e_home/logs/iw8mod.log"
  grep -Fq 'ds=1 sc=1 m4opt=1 rm=0 vram_cap=6144 mic=0 binkfix=1' "$e2e_home/logs/iw8mod.log"
  grep -Fq 'Ignoring deprecated IW8MOD_ENGINE=rosetta' "$e2e_home/logs/iw8mod.log"
  grep -Fq 'pre-Metal CrossArchitecture startup fault (exit 5); retrying once' "$e2e_home/logs/iw8mod.log"
  test ! -e "$e2e_home/cache/iw8-crossarch/launch.pid"

  # Verify launcher.log / launcher-2.log / conhost [ERROR] extraction
  ll_dir="$e2e_home/prefix-iw8-crossarch-144/drive_c/users/crossover/AppData/Local/iw8-mod"
  mkdir -p "$ll_dir"
  now_ep=$(date +%s)
  printf '[INFO] Starting\r\n[ERROR] Unsupported game version 1.99\r\n' > "$ll_dir/launcher.log"
  ext_err=$(sil_iw8_extract_launcher_error "$tmp/no-sess.log" "$e2e_home/prefix-iw8-crossarch-144" "$((now_ep - 5))")
  [[ "$ext_err" == *"[ERROR] Unsupported game version 1.99"* ]]
  printf '[INFO] The game closed.\r\n' > "$ll_dir/launcher.log"
  printf '[ERROR] Failed to verify client hash\r\n' > "$ll_dir/launcher-2.log"
  ext_err2=$(sil_iw8_extract_launcher_error "$tmp/no-sess.log" "$e2e_home/prefix-iw8-crossarch-144" "$((now_ep - 5))")
  [[ "$ext_err2" == *"[ERROR] Failed to verify client hash"* ]]
  rm -f "$ll_dir/launcher.log" "$ll_dir/launcher-2.log"
  printf '[2027-01-01] [ERROR] Wrapped line part 1\r\n part 2\r\n[INFO] done\r\n' > "$tmp/conhost-sess.log"
  ext_err3=$(sil_iw8_extract_launcher_error "$tmp/conhost-sess.log" "$e2e_home/prefix-iw8-crossarch-144" "$now_ep")
  [[ "$ext_err3" == *"[ERROR] Wrapped line part 1 part 2"* ]]

  # Verify SIL_IR_FLUSH_FRAG_NAN=1 alone attaches libdx12-metal4-opt-arm64.dylib + tags .ffn1 even when sbm/coh/rm/vram are all off
  : > "$SIL_E2E_LOG"
  : > "$e2e_home/logs/iw8mod.log"
  IW8MOD_ARCH=arm64 IW8MOD_MACOS_VERSION=27.3 IW8MOD_OS_BUILD=26C62 IW8MOD_STAGE_BC=0 IW8MOD_IR_COHERENT_MASK=off \
    IW8MOD_MTLFX_REACTIVE_MODE=off IW8MOD_VRAM_BUDGET_MB=0 IW8MOD_IR_FLUSH_FRAG_NAN=1 \
    IW8MOD_DISPLAY_MODE=0 SIL_DISPLAYMODE_BIN=/nonexistent SIL_GAMEPOLICYCTL_BIN=/nonexistent \
    sil_iw8_crossarch_play
  ffn_line=$(grep -F 'wine:C:\iw8mod\iw8-mod.exe|' "$SIL_E2E_LOG" | head -n1)
  echo "$ffn_line" | grep -Fq '|sbc=0|sbm=|coh=|rm=|bll=1|vram=|m4exe=ModernWarfare.exe,game_dx12_ship_replay.exe|'
  echo "$ffn_line" | grep -Fq 'libdx12-metal4-opt-arm64.dylib'
  grep -Fq 'm4opt=1 ' "$e2e_home/logs/iw8mod.log"
  grep -Fq 'cache=io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.ffn1.os26C62' "$e2e_home/logs/iw8mod.log"

  # Verify Hook 7 (SIL_CAP_FIX) + Fix A (SIL_EFT_W3D_FIX + .eft1) with matching GPTK 4.0b4 UUID,
  # IW8MOD_METAL4_OPT=0 independence, mismatched UUID fail-closed, and all-off omission of m4opt dylib.
  /usr/bin/perl -e '
    use File::Path qw(make_path);
    my ($p, $x86, $arm) = @ARGV;
    (my $d = $p) =~ s{/[^/]+$}{};
    make_path($d);
    open my $fh, ">", $p or die $!;
    binmode $fh;
    print $fh pack("NN", 0xCAFEBABE, 2);
    print $fh pack("NNNNN", 0x01000007, 3, 64, 56, 3);
    print $fh pack("NNNNN", 0x0100000C, 0, 128, 56, 3);
    print $fh ("\0" x 16);
    print $fh pack("VVVVVVVV VV H32", 0xFEEDFACF, 0x01000007, 3, 6, 1, 24, 0, 0, 0x1B, 24, $x86);
    print $fh ("\0" x 8);
    print $fh pack("VVVVVVVV VV H32", 0xFEEDFACF, 0x0100000C, 0, 6, 1, 24, 0, 0, 0x1B, 24, $arm);
    close $fh;
  ' "$e2e_gptk/D3DMetal.framework/Versions/A/Resources/libmetalirconverter.dylib" \
    "FB83BFE5000000000000000000000000" "2C8A7377716C33F79B43A553F437692A"
  ln -sfn Versions/A/Resources "$e2e_gptk/D3DMetal.framework/Resources"
  ln -sfn "$e2e_gptk/D3DMetal.framework" "$e2e_eng/lib/external/D3DMetal.framework"
  : > "$SIL_E2E_LOG"
  : > "$e2e_home/logs/iw8mod.log"
  IW8MOD_ARCH=arm64 IW8MOD_MACOS_VERSION=27.3 IW8MOD_OS_BUILD=26C62 IW8MOD_METAL4_OPT=0 \
    IW8MOD_DISPLAY_MODE=0 SIL_DISPLAYMODE_BIN=/nonexistent SIL_GAMEPOLICYCTL_BIN=/nonexistent \
    sil_iw8_crossarch_play
  eft_line=$(grep -F 'wine:C:\iw8mod\iw8-mod.exe|' "$SIL_E2E_LOG" | head -n1)
  echo "$eft_line" | grep -Fq '|cap=1|eft=1|'
  echo "$eft_line" | grep -Fq 'libdx12-metal4-opt-arm64.dylib'
  grep -Fq 'cap=1 eft=1 ' "$e2e_home/logs/iw8mod.log"
  grep -Fq 'cache=io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.eft1.os26C62' "$e2e_home/logs/iw8mod.log"

  # All-off omits libdx12-metal4-opt-arm64.dylib completely
  : > "$SIL_E2E_LOG"
  : > "$e2e_home/logs/iw8mod.log"
  IW8MOD_ARCH=arm64 IW8MOD_MACOS_VERSION=27.3 IW8MOD_OS_BUILD=26C62 \
    IW8MOD_METAL4_OPT=0 IW8MOD_CAP_FIX=0 IW8MOD_EFT_W3D_FIX=0 \
    IW8MOD_DISPLAY_MODE=0 SIL_DISPLAYMODE_BIN=/nonexistent SIL_GAMEPOLICYCTL_BIN=/nonexistent \
    sil_iw8_crossarch_play
  alloff_line=$(grep -F 'wine:C:\iw8mod\iw8-mod.exe|' "$SIL_E2E_LOG" | head -n1)
  echo "$alloff_line" | grep -Fq '|cap=0|eft=0|'
  ! echo "$alloff_line" | grep -Fq 'libdx12-metal4-opt-arm64.dylib'
  grep -Fq 'cache=io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.os26C62' "$e2e_home/logs/iw8mod.log"

  # Mismatched UUID fails closed to eft=0 and omits .eft1 even with IW8MOD_EFT_W3D_FIX=1
  /usr/bin/perl -e '
    my ($p, $x86, $arm) = @ARGV;
    open my $fh, ">", $p or die $!;
    binmode $fh;
    print $fh pack("NN", 0xCAFEBABE, 2);
    print $fh pack("NNNNN", 0x01000007, 3, 64, 56, 3);
    print $fh pack("NNNNN", 0x0100000C, 0, 128, 56, 3);
    print $fh ("\0" x 16);
    print $fh pack("VVVVVVVV VV H32", 0xFEEDFACF, 0x01000007, 3, 6, 1, 24, 0, 0, 0x1B, 24, $x86);
    print $fh ("\0" x 8);
    print $fh pack("VVVVVVVV VV H32", 0xFEEDFACF, 0x0100000C, 0, 6, 1, 24, 0, 0, 0x1B, 24, $arm);
    close $fh;
  ' "$e2e_gptk/D3DMetal.framework/Versions/A/Resources/libmetalirconverter.dylib" \
    "2C8A7377716C33F79B43A553F437692A" "DEADBEEF000040008000000000000001"
  : > "$SIL_E2E_LOG"
  : > "$e2e_home/logs/iw8mod.log"
  IW8MOD_ARCH=arm64 IW8MOD_MACOS_VERSION=27.3 IW8MOD_OS_BUILD=26C62 IW8MOD_EFT_W3D_FIX=1 \
    IW8MOD_DISPLAY_MODE=0 SIL_DISPLAYMODE_BIN=/nonexistent SIL_GAMEPOLICYCTL_BIN=/nonexistent \
    sil_iw8_crossarch_play
  bad_line=$(grep -F 'wine:C:\iw8mod\iw8-mod.exe|' "$SIL_E2E_LOG" | head -n1)
  echo "$bad_line" | grep -Fq '|cap=1|eft=0|'
  grep -Fq 'cache=io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi0.fnf1.sbm100.coh100.os26C62' "$e2e_home/logs/iw8mod.log"
)
echo 'PASS IW8-Mod 1.44 end-to-end CrossArch iw8-mod.exe launch (EnableLUA=0, zprx-brynhildr, launcher.log errors, Direct scanout, SIL_*_EXE, rc=5 retry, lock cleanup)'
