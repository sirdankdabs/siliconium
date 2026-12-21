#!/bin/bash
# Check IW8 folder detection, crash markers and shared profiles. No Wine launch.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-$root/kit}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/iw8mod.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
home="$tmp/test home"
. "$kit/tools/iw8mod.sh"
IW8MOD_ENGINE=auto IW8MOD_GPTK4=1 IW8MOD_FEX=1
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
check_paths() {
  test "$iw8_gptk4_prefix" = "$home/prefix-iw8$1"
  test "$iw8_ca_prefix" = "$home/prefix-iw8-crossarch$1"
  test "$iw8_fex_prefix" = "$home/prefix-iw8-fex$1"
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

# Exercise a damaged bundle without moving any files in the real kit.
bundled_client="$kit/payload/iw8mod/version.dll"
test -s "$bundled_client"
(
  incomplete="$tmp/incomplete kit"
  mkdir -p "$incomplete/tools" "$incomplete/payload/iw8mod/lua_addon/ui"
  cp "$kit/tools/iw8-defaults.py" "$incomplete/tools/"
  cp "$kit/payload/iw8mod/Bots.gsc" "$incomplete/payload/iw8mod/"
  cp "$kit/payload/iw8mod/lua_addon/ui/LUIRoot.lua" "$incomplete/payload/iw8mod/lua_addon/ui/"
  kit="$incomplete"
  reject sil_iw8_use "$v144"
  [[ "$iw8_error" == *version.dll* && ! -e "$v144/version.dll" ]]
  # A same-size copy with a changed byte must fail the checksum.
  cp "$bundled_client" "$kit/payload/iw8mod/version.dll"
  printf '\0' | dd of="$kit/payload/iw8mod/version.dll" bs=1 conv=notrunc 2>/dev/null
  reject sil_iw8_use "$v144"
  [[ "$iw8_error" == *version.dll* && ! -e "$v144/version.dll" ]]
)
for attempt in install restore; do
  sil_iw8_use "$v144"
  cmp "$bundled_client" "$v144/version.dll"
  [[ ! -L "$v144/version.dll" && ! "$bundled_client" -ef "$v144/version.dll" ]]
  rm "$v144/version.dll"
done
echo 'PASS IW8 installs and restores a standalone version.dll and rejects missing or damaged payloads'

# Only an absent client may be installed. Reject invalid entries in place,
# including dangling links, regardless of their capitalization.
client="$v144/Version.DLL"
touch "$client"
reject sil_iw8_use "$v144"
[[ -f "$client" && ! -s "$client" ]]
rm "$client"
mkdir "$client"
reject sil_iw8_use "$v144"
rmdir "$client"
printf fixture > "$tmp/client"
for target in "$tmp/client" "$tmp/absent"; do
  ln -s "$target" "$client"
  reject sil_iw8_use "$v144"
  [[ -L "$client" && "$(readlink "$client")" = "$target" ]]
  rm "$client"
done
test ! -e "$tmp/absent"
mv "$tmp/client" "$client"
echo 'PASS IW8 active manifest, BOM, size limit and invalid client guards'

# The bootstrap file alone does not make a driverless build require GPTK 4.
touch "$v144/bootstrap.data.bin"
printf '%s\r\n' 'start "" "ModernWarfare.exe" --test %*' > "$v144/_StartGame.bat"
sil_iw8_use "$v144"
test "$(find "$v144" -maxdepth 1 -iname version.dll)" = "$client"
test "$(cat "$client")" = fixture
check_paths -144 .144 1.44.0
[ -z "$iw8_driver_path" ] && [ "${iw8_args[*]}" = --test ] || exit 1
sil_iw8_use_fex
reject sil_iw8_use "$tmp/missing"
test -z "$iw8_dir"
check_paths '' '' 1.64.5
echo 'PASS IW8 1.44 driverless fallback and launch arguments'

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
  test "$(cat "$client")" = fixture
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
for d in "$v164" "$v167"; do
  if sil_iw8_use "$d"; then echo "Accepted missing GPTK 4 for $d" >&2; exit 1; fi
  [[ "$iw8_error" == *'GPTK 4'* ]]
  [[ ! -e "$d/.iw8-mod" && ! -e "$d/version.dll" ]]
done

mkdir -p "$iw8_gptk4_fw" "$iw8_gptk4_dir/external" "$iw8_gptk4_dir/wine/x86_64-windows"
touch "$iw8_gptk4_fw/D3DMetal" "$iw8_gptk4_dir/external/libd3dshared.dylib" \
  "$iw8_gptk4_dir/wine/x86_64-windows/d3d12.dll"
for d in "$v164" "$v167"; do
  sil_iw8_use "$d"
  cmp "$bundled_client" "$d/version.dll"
  cmp "$kit/payload/iw8mod/Bots.gsc" "$d/.iw8-mod/custom_scripts/Bots.gsc"
  cmp "$kit/payload/iw8mod/lua_addon/ui/LUIRoot.lua" "$d/.iw8-mod/assets/lua_addon/ui/LUIRoot.lua"
  check_paths '' '' 1.64.5
  [ -f "$iw8_driver_path" ]
  [ "$(sil_iw8_resolve_engine)" = rosetta ]
  if IW8MOD_ENGINE=fex sil_iw8_use "$d"; then echo 'Accepted FEX with driver' >&2; exit 1; fi
  if IW8MOD_ENGINE=legacy sil_iw8_use "$d"; then echo 'Accepted legacy with driver' >&2; exit 1; fi
done
[[ ! "$v164/version.dll" -ef "$v167/version.dll" ]]
test "$(cat "$client")" = fixture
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
echo 'PASS IW8 1.64 / 1.67 GPTK 4 requirement and service selection'

mkdir "$v164/drive_c"
for pfx in "$iw8_gptk4_prefix" "$iw8_ca_prefix" "$iw8_fex_prefix" "$iw8_fex_prefix.linuxhost-home"; do
  for link in "$pfx" "$pfx/drive_c"; do
    ln -s "$v164" "$link"
    reject sil_iw8_link_game "$pfx"
    (
      case "$pfx" in
        "$iw8_ca_prefix") sil_iw8_has_gptk4_crossarch() { return 0; }; IW8MOD_ENGINE=crossarch ;;
        "$iw8_fex_prefix"*) IW8MOD_ENGINE=fex ;;
        *) IW8MOD_ENGINE=rosetta ;;
      esac
      reject sil_iw8_use "$v144"
      [[ "$iw8_error" == *"linked Wine prefix"* ]]
      if [ "$IW8MOD_ENGINE" = rosetta ]; then IW8MOD_ENGINE=fex; else IW8MOD_ENGINE=rosetta; fi
      sil_iw8_use "$v144"
      [ "$iw8_fex_data" = "$iw8_fex_dir/verdansk" ]
    )
    rm "$link"
    mkdir "$link"
  done
done
dest="$iw8_gptk4_prefix/drive_c/iw8mod"
ln -s "$v164" "$dest"
sil_iw8_link_game "$iw8_gptk4_prefix"
[[ -L "$dest" && "$dest" -ef "$v144" ]]
rm "$dest"
mkdir "$dest"
reject sil_iw8_link_game "$iw8_gptk4_prefix"
test -z "$(ls -A "$dest")"
echo 'PASS IW8 prefix isolation and game links'

cache="$tmp/Metal cache"
id="$iw8_cache_id.rosetta.mtl1"
shaders="$cache/$id/d3dm/ModernWarfare.exe/shaders.cache"
pipeline="$shaders/local/pipeline_cache.bin"
mkdir -p "$shaders/local" "$tmp/other"
touch "$pipeline" "$shaders/local/keep" "$tmp/other/pipeline_cache.bin"
ln -s "$tmp/other" "$shaders/linked"
mkdir "$shaders/broken"
ln -s "$tmp/absent" "$shaders/broken/pipeline_cache.bin"
ln -s "$cache" "$tmp/alias"
sil_iw8_refresh_cache "$tmp/alias/" "$id"
(cd "$tmp"; sil_iw8_refresh_cache "Metal cache" "$id")
ln -s "$cache/$id" "$cache/$iw8_cache_id.rosetta.mtl0"
sil_iw8_refresh_cache "$cache" "$iw8_cache_id.rosetta.mtl0"
sil_iw8_paths
sil_iw8_refresh_cache "$cache" "$id"
sil_iw8_paths 144
ln -s "$tmp/absent" "$shaders/.sil-skip-tess-v1"
sil_iw8_refresh_cache "$cache" "$id"
test -f "$pipeline"
rm "$shaders/.sil-skip-tess-v1"
sil_iw8_refresh_cache "$cache" "$id"
[[ ! -e "$pipeline" && -f "$shaders/local/keep" && -f "$tmp/other/pipeline_cache.bin" ]]
test -L "$shaders/broken/pipeline_cache.bin"
touch "$pipeline"
sil_iw8_refresh_cache "$cache" "$id"
test -f "$pipeline"

# Metal creates the cache during the first game session. Cleanup marks it
# without purging the pipelines compiled with tessellation skipping enabled.
fresh="$iw8_cache_id.rosetta.mtl4"
tree="$cache/$fresh/d3dm/ModernWarfare.exe/shaders.cache"
stamp="$tree/.sil-skip-tess-v1"
bin="$tree/gpu/pipeline_cache.bin"
test -z "$(sil_iw8_refresh_cache "$cache" "$fresh" off)"
pending=$(sil_iw8_refresh_cache "$cache" "$fresh" on)
[[ "$pending" = "$fresh" && ! -e "$cache/$fresh" ]]
ln -s "$tmp/absent" "$cache/$fresh"
test -z "$(sil_iw8_refresh_cache "$cache" "$fresh" on)"
sil_iw8_refresh_cache "$cache" "$pending" mark
[[ -L "$cache/$fresh" && ! -e "$tmp/absent" ]]
rm "$cache/$fresh"
mkdir -p "$tree/gpu"
printf first > "$bin"
ln -s "$tmp/absent" "$stamp"
sil_iw8_refresh_cache "$cache" "$pending" mark
sil_iw8_refresh_cache "$cache" "$fresh" off
[[ -L "$stamp" && ! -e "$tmp/absent" ]]
rm "$stamp"
sil_iw8_refresh_cache "$cache" "$pending" mark
sil_iw8_refresh_cache "$cache" "$fresh" on
[[ -f "$stamp" && "$(cat "$bin")" = first ]]
sil_iw8_refresh_cache "$cache" "$fresh" off
[[ ! -e "$stamp" && "$(cat "$bin")" = first ]]
sil_iw8_refresh_cache "$cache" "$fresh" on
[[ -f "$stamp" && ! -e "$bin" ]]
printf rebuilt > "$bin"
sil_iw8_refresh_cache "$cache" "$fresh" on
[[ "$(cat "$bin")" = rebuilt && -f "$pipeline" ]]

# Guarded Rosetta suffixes (.bc[01].nan[01][01]) share the same refresh lifecycle
# while path traversal, malformed guard tags, and non-Rosetta suffixes are rejected.
guarded="$iw8_cache_id.rosetta.mtl1.bc1.nan11"
gtree="$cache/$guarded/d3dm/ModernWarfare.exe/shaders.cache"
gstamp="$gtree/.sil-skip-tess-v1"
gbin="$gtree/gpu/pipeline_cache.bin"
gpending=$(sil_iw8_refresh_cache "$cache" "$guarded" on)
[[ "$gpending" = "$guarded" && ! -e "$cache/$guarded" ]]
mkdir -p "$gtree/gpu"
printf guarded-first > "$gbin"
sil_iw8_refresh_cache "$cache" "$gpending" mark
[[ -f "$gstamp" && "$(cat "$gbin")" = guarded-first ]]
sil_iw8_refresh_cache "$cache" "$guarded" off
[[ ! -e "$gstamp" && "$(cat "$gbin")" = guarded-first ]]
sil_iw8_refresh_cache "$cache" "$guarded" on
[[ -f "$gstamp" && ! -e "$gbin" ]]
printf guarded-rebuilt > "$gbin"
sil_iw8_refresh_cache "$cache" "$guarded" on
[[ "$(cat "$gbin")" = guarded-rebuilt ]]

partial_guard="$iw8_cache_id.rosetta.mtl0.bc0.nan11"
ptree="$cache/$partial_guard/d3dm/ModernWarfare.exe/shaders.cache"
mkdir -p "$ptree/gpu"
touch "$ptree/gpu/pipeline_cache.bin"
sil_iw8_refresh_cache "$cache" "$partial_guard" on
[[ -f "$ptree/.sil-skip-tess-v1" && ! -e "$ptree/gpu/pipeline_cache.bin" ]]

os_guard="$iw8_cache_id.rosetta.mtl1.bc1.nan11.os26C62"
otree="$cache/$os_guard/d3dm/ModernWarfare.exe/shaders.cache"
opending=$(sil_iw8_refresh_cache "$cache" "$os_guard" on)
[[ "$opending" = "$os_guard" && ! -e "$cache/$os_guard" ]]
mkdir -p "$otree/gpu"
touch "$otree/gpu/pipeline_cache.bin"
sil_iw8_refresh_cache "$cache" "$os_guard" on
[[ -f "$otree/.sil-skip-tess-v1" && ! -e "$otree/gpu/pipeline_cache.bin" ]]

opt_os_guard="$iw8_cache_id.rosetta.mtl1.bc0.nan00.opt1.os26C62"
ootree="$cache/$opt_os_guard/d3dm/ModernWarfare.exe/shaders.cache"
mkdir -p "$ootree/gpu"
touch "$ootree/gpu/pipeline_cache.bin"
sil_iw8_refresh_cache "$cache" "$opt_os_guard" on
[[ -f "$ootree/.sil-skip-tess-v1" && ! -e "$ootree/gpu/pipeline_cache.bin" ]]

hoist_os_guard="$iw8_cache_id.rosetta.mtl1.bc0.nan00.reassoc1.hoist1.os26C62"
hotree="$cache/$hoist_os_guard/d3dm/ModernWarfare.exe/shaders.cache"
mkdir -p "$hotree/gpu"
touch "$hotree/gpu/pipeline_cache.bin"
sil_iw8_refresh_cache "$cache" "$hoist_os_guard" on
[[ -f "$hotree/.sil-skip-tess-v1" && ! -e "$hotree/gpu/pipeline_cache.bin" ]]

pi_fnf_guard="$iw8_cache_id.rosetta.mtl1.bc1.nan11.pi0.fnf0.hoist1.os26C62"
pftree="$cache/$pi_fnf_guard/d3dm/ModernWarfare.exe/shaders.cache"
mkdir -p "$pftree/gpu"
touch "$pftree/gpu/pipeline_cache.bin"
sil_iw8_refresh_cache "$cache" "$pi_fnf_guard" on
[[ -f "$pftree/.sil-skip-tess-v1" && ! -e "$pftree/gpu/pipeline_cache.bin" ]]

for bad_suffix in \
  "$iw8_cache_id.rosetta.mtl1/.." \
  "$iw8_cache_id.rosetta.mtl1.bc1.nan11/.." \
  "$iw8_cache_id.rosetta.mtl1.bc2.nan11" \
  "$iw8_cache_id.rosetta.mtl1.bc1.nan1" \
  "$iw8_cache_id.rosetta.mtl1.bc1.nan11.pi2.fnf1" \
  "$iw8_cache_id.rosetta.mtl1.bc1.nan11.pi1.fnf2" \
  "$iw8_cache_id.rosetta.mtl1.bc1.nan11.extra" \
  "$iw8_cache_id.rosetta.mtl1.bc1.nan11.os" \
  "$iw8_cache_id.rosetta.mtl1.bc1.nan11.os26C62/.." \
  "$iw8_cache_id.rosetta.mtl1.bc1.nan11.opt2.os26C62" \
  "$iw8_cache_id.crossarch.mtl0" \
  "../escape.rosetta.mtl1"
do
  test -z "$(sil_iw8_refresh_cache "$cache" "$bad_suffix" on)"
done
ca_tree="$cache/$iw8_cache_id.crossarch.mtl0/d3dm/ModernWarfare.exe/shaders.cache"
mkdir -p "$ca_tree/gpu"
touch "$ca_tree/gpu/pipeline_cache.bin"
sil_iw8_refresh_cache "$cache" "$iw8_cache_id.crossarch.mtl0" on
[[ -f "$ca_tree/gpu/pipeline_cache.bin" && ! -e "$ca_tree/.sil-skip-tess-v1" ]]

sil_iw8_use "$v164"
check_paths '' '' 1.64.5
test -z "$(sil_iw8_refresh_cache "$cache" "$iw8_cache_id.rosetta.mtl4" on)"
rm -f "$gstamp"
sil_iw8_refresh_cache "$cache" "$guarded" on
[[ -f "$gbin" && ! -e "$gstamp" ]]
v164_guard="$iw8_cache_id.rosetta.mtl1.bc1.nan11"
v164_gtree="$cache/$v164_guard/d3dm/ModernWarfare.exe/shaders.cache"
test -z "$(sil_iw8_refresh_cache "$cache" "$v164_guard" on)"
mkdir -p "$v164_gtree/gpu"
touch "$v164_gtree/gpu/pipeline_cache.bin"
sil_iw8_refresh_cache "$cache" "$v164_guard" on
[[ -f "$v164_gtree/.sil-skip-tess-v1" && ! -e "$v164_gtree/gpu/pipeline_cache.bin" ]]
echo 'PASS IW8 cache refresh once per build, guarded Rosetta suffixes, traversal rejection and link safety'

# A partial import with only ARM64 modules must never silently select
# experimental ARM64EC, even with the overlay installed.
(
  sil_iw8_has_gptk4_rosetta() { return 1; }
  sil_iw8_has_gptk4_crossarch() { return 0; }
  if sil_iw8_use "$v164"; then echo 'Auto selected ARM64EC' >&2; exit 1; fi
  IW8MOD_ENGINE=crossarch
  sil_iw8_use "$v164"
  [ "$(sil_iw8_resolve_engine)" = crossarch ]
  sed -n '/^mw19_resolve_engine() {/,/^}/p' "$kit/mw19.sh" > "$tmp/engine.sh"
  . "$tmp/engine.sh"
  mw19_has_gptk4() { return 1; }
  mw19_has_gptk4_crossarch() { return 0; }
  [ "$(MW19_ENGINE=auto mw19_resolve_engine)" = rosetta ]
  [ "$(MW19_ENGINE=crossarch mw19_resolve_engine)" = crossarch ]
)
echo 'PASS CrossArchitecture requires explicit selection'

# Verdansk must stay on the working engine until the CrossArch walkthroughs
# are validated. Explicit ARM64 still needs a complete CrossArch import.
(
  sil_iw8_has_gptk4_crossarch() { return 0; }
  sil_iw8_use "$v144"
  check_paths -144 .144 1.44.0
  [ "$(sil_iw8_resolve_engine)" = rosetta ]
  [ "$(IW8MOD_ENGINE=rosetta sil_iw8_resolve_engine)" = rosetta ]
  for IW8MOD_ENGINE in crossarch arm64; do
    sil_iw8_use "$v144"
    [ "$(sil_iw8_resolve_engine)" = crossarch ]
  done
  sil_iw8_has_gptk4_crossarch() { return 1; }
  sil_iw8_use "$v144"
  [ "$(sil_iw8_resolve_engine)" = rosetta ]
  sil_iw8_use_gptk4
)
echo 'PASS Verdansk explicit ARM64, stable auto and fallback to Rosetta'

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
sil_iw8_gptk4_tune_prefix "$pfx" .hw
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
sil_iw8_gptk4_tune_prefix "$pfx" .hw
grep -qx 'setcl 1659218611 "3"' "$players/config-a.cfg"
grep -qx 'setcl 1659218611 "1"' "$players/config-b.cfg"
grep -qx 'setcl 1847523626 "Enabled"' "$players/config-a.cfg"
grep -qx 'setcl 927356470 "Enabled"' "$players/config-a.cfg"
grep -qx 'setcl -653426476 "0_Off"' "$players/config-a.cfg"
grep -qx 'VideoMemoryScale = 0.50' "$players/adv_options.ini"
grep -qx 'RendererWorkerCount = 4' "$players/adv_options.ini"
# A v5 installation predating the per-profile index may have custom settings.
rm "$players/.hw.profiles"
sil_iw8_gptk4_tune_prefix "$pfx" .hw
grep -qx 'setcl 1659218611 "3"' "$players/config-a.cfg"
cp -R "$players" "$tmp/unchanged"
sil_iw8_gptk4_tune_prefix "$pfx" .hw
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
sil_iw8_gptk4_tune_prefix "$pfx" .hw
cmp "$tmp/wz-off" "$wzfile"
cmp "$tmp/wz" "$players/.sil-settings.F6066890.iw8.before-streaming"
cp "$tmp/standard" "$mwfile"
sil_iw8_gptk4_tune_prefix "$pfx" .hw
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
docs="$iw8_gptk4_prefix/drive_c/users/player/Documents"
plain="$docs/Call of Duty Modern Warfare/players"
players="$docs/Call of Duty Modern Warfare (1.44.0)/players"
mkdir -p "$plain" "$players"
touch "$plain/config.cfg"
cp "$tmp/high" "$plain/settings.known.iw8"
head -c 3000 "$tmp/high" > "$tmp/short"
cp "$tmp/short" "$players/settings.short.iw8"
sil_iw8_gptk4_tune_prefix "$iw8_gptk4_prefix" .hw
for d in "$players" "$plain"; do
  [[ -s "$d/config.cfg" && ! -e "$d/.hw" ]]
  reject grep -qxF config.cfg "$d/.hw.profiles"
  reject grep -q '^setcl 1847523626 ' "$d/config.cfg"
  grep -qx 'setcl -1956509584 "1"' "$d/config.cfg"
done
ln "$plain/config.cfg" "$tmp/placeholder"
printf '%s\n' 'setcl 1659218611 "0"' 'setcl 1847523626 "Disabled"' 'setcl -1956509584 "0"' > "$players/config-a.cfg"
sil_iw8_gptk4_tune_prefix "$iw8_gptk4_prefix" .hw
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
sil_iw8_gptk4_tune_prefix "$iw8_gptk4_prefix" .hw
for d in "$players" "$plain"; do
  grep -q '^iw8-v5:' "$d/.hw"
  grep -qxF config.cfg "$d/.hw.profiles"
  grep -qx 'setcl -1202901244 "85"' "$d/config.cfg"
  grep -qx 'setcl 1659218611 "1"' "$d/config.cfg"
  grep -qx 'VideoMemoryScale = 0.50' "$d/adv_options.ini"
  printf '%s\n' 'setcl -1202901244 "95"' 'setcl 1659218611 "2"' 'setcl 1847523626 "Enabled + Boost"' 'setcl -1956509584 "0"' > "$d/config.cfg"
done
sil_iw8_gptk4_tune_prefix "$iw8_gptk4_prefix" .hw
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

printf '%s\n' 'setcl 1847523626 "Disabled"' 'setcl -1956509584 "0"' > "$tmp/fex.cfg"
sil_iw8_fex_tune_config "$tmp/fex.cfg" 85 1 Low 1.44.0
grep -qx 'setcl 1847523626 "Disabled"' "$tmp/fex.cfg"
grep -qx 'setcl -1956509584 "1"' "$tmp/fex.cfg"
grep -qx 'setcl 927356470 "Enabled"' "$tmp/fex.cfg"
touch "$tmp/fex164.cfg"
sil_iw8_fex_tune_config "$tmp/fex164.cfg" 85 1 Low 1.64.5
grep -qx 'setcl 1847523626 "Enabled"' "$tmp/fex164.cfg"
reject grep -q '^setcl -1956509584 ' "$tmp/fex164.cfg"
ln -s "$tmp/fex.cfg" "$tmp/fex-link.cfg"
reject sil_iw8_fex_tune_config "$tmp/fex-link.cfg" 85 1 Low 1.64.5
echo 'PASS IW8 1.44 shadow caches are independent of NVIDIA Reflex in GPTK and FEX'

# Exercise the launcher arguments, including the separate borderless switch.
fex_profile() {
  sil_iw8_fex_tune_config "$1/config.cfg" 85 1 Low "$2" v3:fixture 0.50 6 "$3" "$4"
}
fex="$tmp/FEX/Documents/Call of Duty Modern Warfare (1.44.0)/players"
mkdir -p "$fex"
cfg="$fex/config.cfg"
ini="$fex/adv_options.ini"
mark="$fex/.sil-iw8-perf-v3"
printf '%s\n' 'Extra = keep' > "$ini"
reject fex_profile "$fex" 1.44.0 1 1
[[ ! -e "$mark" && "$(cat "$ini")" = 'Extra = keep' ]]
printf '%s\n' 'setcl -1492172900 "Fullscreen"' > "$cfg"
fex_profile "$fex" 1.44.0 0 1
[[ ! -e "$mark" && "$(cat "$ini")" = 'Extra = keep' ]]
test "$(cat "$cfg")" = 'setcl -1492172900 "Fullscreen borderless window"'
fex_profile "$fex" 1.44.0 1 0
grep -qx 'Extra = keep' "$ini"
grep -qx 'VideoMemoryScale = 0.50' "$ini"
grep -qx 'RendererWorkerCount = 6' "$ini"
grep -qx 'setcl -1956509584 "1"' "$cfg"
test "$(cat "$mark")" = v3:fixture

# Upgrade a stamped v3 profile without resetting preferences or line endings.
printf '%s\r\n' 'setcl 1659218611 "3"' 'setcl 1847523626 "Enabled + Boost"' \
  'setcl 927356470 "Disabled"' 'setcl -1492172900 "Fullscreen"' > "$cfg"
printf '%s\r\n' 'VideoMemoryScale = 0.72' > "$ini"
cp "$cfg" "$tmp/fex.expected"
cp "$ini" "$tmp/ini.expected"
fex_profile "$fex" 1.44.0 0 0
fex_profile "$fex" 1.64.5 1 0
cmp "$tmp/fex.expected" "$cfg"
printf '%s\r\n' 'setcl -1956509584 "1"' >> "$tmp/fex.expected"
fex_profile "$fex" 1.44.0 1 0
fex_profile "$fex" 1.44.0 1 0
cmp "$tmp/fex.expected" "$cfg"
cmp "$tmp/ini.expected" "$ini"
printf 'setcl\t-1956509584 "0"' > "$cfg"
cp "$cfg" "$tmp/fex.expected"
fex_profile "$fex" 1.44.0 1 1
cmp "$tmp/fex.expected" "$cfg"
echo 'PASS FEX stamped Verdansk only fills a missing sun shadow flag'

# Reject all linked targets before the first write, even in borderless mode.
printf '%s\n' 'setcl -1492172900 "Fullscreen"' > "$cfg"
printf 'old\n' > "$mark"
cp -R "$fex" "$tmp/fex.pristine"
for name in config.cfg adv_options.ini .sil-iw8-perf-v3; do
  mv "$fex/$name" "$tmp/external"
  ln -s "$tmp/external" "$fex/$name"
  reject fex_profile "$fex" 1.44.0 1 1
  if [ "$name" = config.cfg ]; then reject fex_profile "$fex" 1.44.0 0 1; fi
  test -L "$fex/$name"
  rm "$fex/$name"
  mv "$tmp/external" "$fex/$name"
  diff -r "$tmp/fex.pristine" "$fex"
done
ln -s "$tmp/FEX/Documents" "$tmp/linked-docs"
reject fex_profile "$tmp/linked-docs/Call of Duty Modern Warfare (1.44.0)/players" 1.44.0 1 1
ln "$cfg" "$tmp/fex.hardlink"
reject fex_profile "$fex" 1.44.0 1 1
diff -r "$tmp/fex.pristine" "$fex"
echo 'PASS FEX skips linked directories, configs, INIs and stamps without partial writes'

# Select the preset with synthetic hardware. No real mode changes, process
# shutdown or Wine launches are allowed in these fixtures.
(
  sil_iw8_paths 144
  unset IW8MOD_WORKERS IW8MOD_VRAM_SCALE IW8MOD_MAX_DRAWABLES IW8MOD_RES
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
    sil_iw8_gptk4_tune_prefix "$p" .hw 1
    local got="$gpu_tier/$cfg_w/$workers/$render_res/$vram_scale/$tex_res/$iw8_drawables"
    if [[ "$got" != "$5" ]]; then echo "$brand $ram/$gc/$pc got $got expected $5" >&2; exit 1; fi
  }
  # Tier / display width / workers / scale% / video memory / texture / drawables.
  check_mac 'Apple M1'         8  7  4  1/1920/3/80/0.50/3/2
  check_mac 'Apple M1 Pro'    16 16  8  1/1920/6/85/0.50/0/3
  check_mac 'Apple M1 Pro'    16 14  6  1/1920/4/85/0.50/0/3
  check_mac 'Apple M1 Pro'    32 16  8  1/1920/6/100/0.60/0/3
  check_mac 'Apple M1 Max'    32 32  8  2/2560/6/100/0.75/0/2
  check_mac 'Apple M1 Ultra'  64 64 16  3/2560/8/100/0.85/0/2
  check_mac 'Apple M2 Pro'    16 16  8  1/1920/6/85/0.50/1/2
  check_mac 'Apple M3 Pro'    18 18  6  2/2560/4/85/0.50/1/2
  check_mac 'Apple M4 Max'    48 40 12  3/2560/8/100/0.85/0/2
  check_mac 'Apple M5'        24 10  4  1/1920/3/100/0.60/1/2
  check_mac 'Apple M9 Future' 64 40 12  4/3840/8/100/0.85/0/2
  check_mac 'Apple M1 Pro'    16 0x10 unknown 1/1920/3/85/0.50/1/2
  check_mac 'Apple M1 Pro'    16 12.3 8 1/1920/6/85/0.50/1/2
  brand='Apple M1 Pro'; ram=16; gc=16; pc=8
  p="$tmp/verdansk-pro"
  d="$p/drive_c/users/crossover/Documents/Call of Duty Modern Warfare (1.44.0)/players"
  mkdir -p "$d"
  printf '%s\n' 'setcl 1659218611 "1"' 'setcl 1650431234 "50.000"' 'setcl -1202901244 "96"' 'setcl 1847523626 "Disabled"' > "$d/config.cfg"
  printf '%s\n' 'iw8-v5:M1:16g:16g:t1:8p:w6:1:Low:85:0.50' > "$d/.hw"
  echo 'config.cfg' > "$d/.hw.profiles"
  sil_iw8_gptk4_tune_prefix "$p" .hw 1
  grep -qx 'setcl 1659218611 "0"' "$d/config.cfg"
  grep -qx 'setcl 1650431234 "120.000"' "$d/config.cfg"
  grep -qx 'setcl -1202901244 "96"' "$d/config.cfg"
  grep -qx 'setcl 1847523626 "Disabled"' "$d/config.cfg"
  printf '%s\n' 'setcl 1659218611 "1"' 'setcl 1650431234 "90.000"' > "$d/config.cfg"
  MOCK_HZ=160 sil_iw8_gptk4_tune_prefix "$p" .hw 1
  grep -qx 'setcl 1659218611 "1"' "$d/config.cfg"
  grep -qx 'setcl 1650431234 "90.000"' "$d/config.cfg"
  IW8MOD_PERF_TUNE=0 sil_iw8_gptk4_tune_prefix "$p" .hw 1
  [[ "$iw8_drawables" == 2 ]]
  sil_iw8_gptk4_tune_prefix "$tmp/matrix" .hw 0
  [[ "$iw8_drawables" == 2 && "$tex_res" == 1 ]]
  IW8MOD_MAX_DRAWABLES=2 IW8MOD_WORKERS=5 IW8MOD_VRAM_SCALE=0.45 IW8MOD_RES='2048 1152' sil_iw8_gptk4_tune_prefix "$tmp/matrix" .hw 1
  [[ "$iw8_drawables/$workers/$vram_scale/$target_res" == '2/5/0.45/2048 1152' ]]

  # Resolve the CrossArch graphics environment on a simulated M1 Pro, then
  # switch builds and Apple Silicon generations in the same shell to detect
  # any leaked defaults and verify M2+ Apple8+ shader guards & .os<build> isolation.
  unset IW8MOD_D3DM_MTL4 IW8MOD_D3DM_FAST_IR IW8MOD_FAST_IR IW8MOD_D3DM_BOUNDS_CHECK
  unset IW8MOD_D3DM_SAMPLE_NAN_TO_ZERO IW8MOD_D3DM_FLUSH_POS_INF_TO_NAN
  unset IW8MOD_D3DM_POSITION_INVARIANCE IW8MOD_D3DM_EXE_OVERRIDE
  unset IW8MOD_FLUSH_FRAG_NAN MW19_FLUSH_FRAG_NAN IW8MOD_OS_BUILD
  unset IW8MOD_AIR_DISCARD_NORETURN IW8MOD_METALFE_REASSOCIATE IW8MOD_AGX3_HOIST
  mock_os_build=26C62
  check_crossarch_metal() {
    local want=$1 want_ov=$2 want_suffix=$3
    (
      local flush_frag_nan
      sil_iw8_crossarch_metal
      local got="$D3DM_MTL4/$WINE_METAL_MAX_DRAWABLES/$D3DM_BOUNDS_CHECK/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_POSITION_INVARIANCE/$flush_frag_nan"
      if [[ "$got" != "$want" ]]; then echo "CrossArch got $got expected $want" >&2; exit 1; fi
      if [[ "$D3DM_EXE_OVERRIDE" != "$want_ov" ]]; then echo "CrossArch exe_ov got $D3DM_EXE_OVERRIDE expected $want_ov" >&2; exit 1; fi
      if [[ "$DIRHELPER_USER_DIR_SUFFIX" != "$want_suffix" ]]; then
        echo "CrossArch suffix got $DIRHELPER_USER_DIR_SUFFIX expected $want_suffix" >&2; exit 1
      fi
    )
  }
  sil_iw8_gptk4_tune_prefix "$iw8_ca_prefix" .sil-iw8-ca-hw 1
  [[ "$tex_res/$render_res/$aa_mode" == '0/85/SMAA 1x' ]]
  check_crossarch_metal 0/3/1/1/1/1/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan11.pi1.fnf1.os26C62
  IW8MOD_D3DM_FAST_IR=1 check_crossarch_metal 0/3/0/0/0/0/0 IW8Mod-Siliconium-CA io.siliconium.iw8mod.144.crossarch.mtl0.bc0.nan00.pi0.fnf0.os26C62
  IW8MOD_FAST_IR=1 check_crossarch_metal 0/3/0/0/0/0/0 IW8Mod-Siliconium-CA io.siliconium.iw8mod.144.crossarch.mtl0.bc0.nan00.pi0.fnf0.os26C62
  IW8MOD_MAX_DRAWABLES=2 sil_iw8_gptk4_tune_prefix "$iw8_ca_prefix" .sil-iw8-ca-hw 1
  IW8MOD_D3DM_MTL4=1 IW8MOD_D3DM_BOUNDS_CHECK=0 IW8MOD_D3DM_EXE_OVERRIDE=custom.exe \
    check_crossarch_metal 1/2/0/1/1/1/1 custom.exe io.siliconium.iw8mod.144.crossarch.mtl1.bc0.nan11.pi1.ovcustomexe.os26C62
  IW8MOD_D3DM_SAMPLE_NAN_TO_ZERO=0 IW8MOD_D3DM_FLUSH_POS_INF_TO_NAN=0 \
    check_crossarch_metal 0/2/1/0/0/1/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan00.pi1.fnf1.os26C62
  AIR_DISCARD_FRAGMENT_NORETURN=1 METALFE_EARLY_REASSOCIATE=1 LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF=1 \
    check_crossarch_metal 0/2/1/1/1/1/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan11.pi1.fnf1.os26C62
  IW8MOD_AGX3_HOIST=1 \
    check_crossarch_metal 0/2/1/1/1/1/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan11.pi1.fnf1.hoist1.os26C62
  IW8MOD_METALFE_REASSOCIATE=1 \
    check_crossarch_metal 0/2/1/1/1/1/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan11.pi1.fnf1.reassoc1.os26C62
  IW8MOD_AIR_DISCARD_NORETURN=1 \
    check_crossarch_metal 0/2/1/1/1/1/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan11.pi1.fnf1.air1.os26C62
  IW8MOD_OS_BUILD='../26C62-beta' \
    check_crossarch_metal 0/2/1/1/1/1/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan11.pi1.fnf1.os26C62beta
  IW8MOD_OS_BUILD='' \
    check_crossarch_metal 0/2/1/1/1/1/1 gotg.exe io.siliconium.iw8mod.144.crossarch.mtl0.bc1.nan11.pi1.fnf1
  sil_iw8_paths 164
  check_mac 'Apple M1 Pro' 16 16 8 1/1920/6/85/0.50/1/2
  check_crossarch_metal 1/2/0/0/0/1/1 gotg.exe io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi1.fnf1.os26C62
  # M10: position invariance and fragment-NaN/profile selection produce distinct suffixes
  IW8MOD_D3DM_POSITION_INVARIANCE=0 \
    check_crossarch_metal 1/2/0/0/0/0/1 gotg.exe io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi0.fnf1.os26C62
  IW8MOD_FLUSH_FRAG_NAN=0 \
    check_crossarch_metal 1/2/0/0/0/1/0 IW8Mod-Siliconium-CA io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi1.fnf0.os26C62
  IW8MOD_D3DM_POSITION_INVARIANCE=0 IW8MOD_FLUSH_FRAG_NAN=0 \
    check_crossarch_metal 1/2/0/0/0/0/0 IW8Mod-Siliconium-CA io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi0.fnf0.os26C62
  IW8MOD_D3DM_EXE_OVERRIDE=custom.exe \
    check_crossarch_metal 1/2/0/0/0/1/1 custom.exe io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi1.ovcustomexe.os26C62
  check_mac 'Apple M2 Pro' 16 16 8 1/1920/6/85/0.50/1/2
  check_crossarch_metal 1/2/1/1/1/1/1 gotg.exe io.siliconium.iw8mod.crossarch.mtl1.bc1.nan11.pi1.fnf1.os26C62
  check_mac 'Apple M3 Pro' 18 18 6 2/2560/4/85/0.50/1/2
  check_crossarch_metal 1/2/1/1/1/1/1 gotg.exe io.siliconium.iw8mod.crossarch.mtl1.bc1.nan11.pi1.fnf1.os26C62
  check_mac 'Apple M5 Pro' 64 20 12 2/2560/8/100/0.85/0/2
  check_crossarch_metal 1/2/1/1/1/1/1 gotg.exe io.siliconium.iw8mod.crossarch.mtl1.bc1.nan11.pi1.fnf1.os26C62
  IW8MOD_D3DM_FAST_IR=1 check_crossarch_metal 1/2/0/0/0/0/0 IW8Mod-Siliconium-CA io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi0.fnf0.os26C62
  echo 'PASS CrossArch Verdansk/Caldera M1 preservation, M2+/M3+/M5+ shader guards, .pi/.fnf/.ov/.air1/.reassoc1/.hoist1/.os<build> cache isolation and overrides'

  # Verify Rosetta 2 Metal / shader-guard defaults, cache suffix isolation,
  # overrides, fast-IR opt-out, and M2+/M3+/M5+ vs M1 Caldera preservation.
  check_rosetta_metal() {
    local macos=$1 want=$2 want_suffix=$3
    (
      sil_iw8_macos_major() { echo "$macos"; }
      export D3DM_EXE_OVERRIDE=stale.exe
      sil_iw8_rosetta_metal
      local got="$D3DM_MTL4/$WINE_METAL_MAX_DRAWABLES/$D3DM_BOUNDS_CHECK/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_POSITION_INVARIANCE/$MW19_FLUSH_FRAG_NAN"
      if [[ "$got" != "$want" ]]; then echo "Rosetta got $got expected $want" >&2; exit 1; fi
      if [[ -n "${D3DM_EXE_OVERRIDE+x}" ]]; then echo "Rosetta leaked D3DM_EXE_OVERRIDE=$D3DM_EXE_OVERRIDE" >&2; exit 1; fi
      if [[ "$DIRHELPER_USER_DIR_SUFFIX" != "$want_suffix" ]]; then
        echo "Rosetta suffix got $DIRHELPER_USER_DIR_SUFFIX expected $want_suffix" >&2; exit 1
      fi
    )
  }
  sil_iw8_paths 144
  check_mac 'Apple M1 Pro' 16 16 8 1/1920/6/85/0.50/0/3
  check_rosetta_metal 27 1/3/1/1/1/1/1 io.siliconium.iw8mod.144.rosetta.mtl1.bc1.nan11.pi1.fnf1.os26C62
  IW8MOD_D3DM_FAST_IR=1 check_rosetta_metal 27 1/3/0/0/0/0/0 io.siliconium.iw8mod.144.rosetta.mtl1.bc0.nan00.pi0.fnf0.os26C62
  IW8MOD_D3DM_MTL4=0 IW8MOD_D3DM_BOUNDS_CHECK=0 IW8MOD_FLUSH_FRAG_NAN=0 \
    check_rosetta_metal 27 0/3/0/1/1/1/0 io.siliconium.iw8mod.144.rosetta.mtl0.bc0.nan11.pi1.fnf0.os26C62
  MW19_FLUSH_FRAG_NAN=0 \
    check_rosetta_metal 27 1/3/1/1/1/1/0 io.siliconium.iw8mod.144.rosetta.mtl1.bc1.nan11.pi1.fnf0.os26C62
  IW8MOD_D3DM_POSITION_INVARIANCE=0 \
    check_rosetta_metal 27 1/3/1/1/1/0/1 io.siliconium.iw8mod.144.rosetta.mtl1.bc1.nan11.pi0.fnf1.os26C62
  IW8MOD_D3DM_POSITION_INVARIANCE=0 IW8MOD_FLUSH_FRAG_NAN=0 \
    check_rosetta_metal 27 1/3/1/1/1/0/0 io.siliconium.iw8mod.144.rosetta.mtl1.bc1.nan11.pi0.fnf0.os26C62
  IW8MOD_D3DM_BOUNDS_CHECK=0 IW8MOD_D3DM_SAMPLE_NAN_TO_ZERO=0 IW8MOD_D3DM_FLUSH_POS_INF_TO_NAN=0 \
    check_rosetta_metal 27 1/3/0/0/0/1/1 io.siliconium.iw8mod.144.rosetta.mtl1.bc0.nan00.pi1.fnf1.os26C62
  AIR_DISCARD_FRAGMENT_NORETURN=1 METALFE_EARLY_REASSOCIATE=1 LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF=1 \
    check_rosetta_metal 27 1/3/1/1/1/1/1 io.siliconium.iw8mod.144.rosetta.mtl1.bc1.nan11.pi1.fnf1.os26C62
  IW8MOD_METALFE_REASSOCIATE=1 \
    check_rosetta_metal 27 1/3/1/1/1/1/1 io.siliconium.iw8mod.144.rosetta.mtl1.bc1.nan11.pi1.fnf1.reassoc1.os26C62
  IW8MOD_AGX3_HOIST=1 \
    check_rosetta_metal 27 1/3/1/1/1/1/1 io.siliconium.iw8mod.144.rosetta.mtl1.bc1.nan11.pi1.fnf1.hoist1.os26C62
  (
    sil_iw8_gptk4_tune_prefix "$tmp/matrix" .hw 0
    check_rosetta_metal 26 0/2/1/1/1/1/1 io.siliconium.iw8mod.144.rosetta.mtl0.bc1.nan11.pi1.fnf1.os26C62
  )
  check_mac 'Apple M5 Pro' 64 20 12 2/2560/8/100/0.85/0/2
  check_rosetta_metal 27 1/2/1/1/1/1/1 io.siliconium.iw8mod.144.rosetta.mtl1.bc1.nan11.pi1.fnf1.os26C62
  check_rosetta_metal 26 0/2/1/1/1/1/1 io.siliconium.iw8mod.144.rosetta.mtl0.bc1.nan11.pi1.fnf1.os26C62
  IW8MOD_D3DM_FAST_IR=1 check_rosetta_metal 27 1/2/0/0/0/0/0 io.siliconium.iw8mod.144.rosetta.mtl1.bc0.nan00.pi0.fnf0.os26C62
  sil_iw8_paths 164
  check_mac 'Apple M1 Pro' 16 16 8 1/1920/6/85/0.50/1/2
  check_rosetta_metal 27 1/2/0/0/0/1/1 io.siliconium.iw8mod.rosetta.mtl1.bc0.nan00.pi1.fnf1.os26C62
  check_mac 'Apple M2 Pro' 16 16 8 1/1920/6/85/0.50/1/2
  check_rosetta_metal 27 1/2/1/1/1/1/1 io.siliconium.iw8mod.rosetta.mtl1.bc1.nan11.pi1.fnf1.os26C62
  check_mac 'Apple M3 Pro' 18 18 6 2/2560/4/85/0.50/1/2
  check_rosetta_metal 27 1/2/1/1/1/1/1 io.siliconium.iw8mod.rosetta.mtl1.bc1.nan11.pi1.fnf1.os26C62
  check_mac 'Apple M5 Pro' 64 20 12 2/2560/8/100/0.85/0/2
  check_rosetta_metal 27 1/2/1/1/1/1/1 io.siliconium.iw8mod.rosetta.mtl1.bc1.nan11.pi1.fnf1.os26C62
  IW8MOD_D3DM_FAST_IR=1 check_rosetta_metal 27 1/2/0/0/0/0/0 io.siliconium.iw8mod.rosetta.mtl1.bc0.nan00.pi0.fnf0.os26C62
  IW8MOD_OS_BUILD='' check_rosetta_metal 27 1/2/1/1/1/1/1 io.siliconium.iw8mod.rosetta.mtl1.bc1.nan11.pi1.fnf1
  echo 'PASS Rosetta 1.44 & M2+/M3+/M5+ shader guards, .pi/.fnf/.air1/.reassoc1/.hoist1/.os<build> cache suffixes, fast-IR opt-out and Caldera M1 preservation'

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

  # Verify Rosetta wz144 SHA-256 gating (exact digest + 1.44.0 profile only).
  sil_iw8_paths 144
  iw8_dir="$v144"
  iw8_exe_name="ModernWarfare.exe"
  [[ "$(sil_iw8_rosetta_wz144)" == 0 ]]
  [[ "$(sil_iw8_rosetta_wz144 "$tmp/nonexistent.exe")" == 0 ]]
  (
    sil_digest_file() { echo '742af29b060f94c3ff22b8c638455f927721836aee4c6b80f3525c2e633db997'; }
    [[ "$(sil_iw8_rosetta_wz144)" == 1 ]]
    sil_iw8_paths 164
    [[ "$(sil_iw8_rosetta_wz144)" == 0 ]]
  )
  echo 'PASS Rosetta wz144 SHA-256 gate accepts only verified 1.44.0 executable'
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
        SDL_JOYSTICK_HIDAPI_SWITCH SIL_INPUT_MONITORING SIL_PS4_BT_RUMBLE
  SIL_INPUT_MONITORING=0 sil_iw8_controllers
  test "$SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS" = "1"
  test -z "${SDL_JOYSTICK_HIDAPI+x}"
  test "$SDL_JOYSTICK_HIDAPI_PS4" = "1"
  test -z "${SDL_JOYSTICK_HIDAPI_PS4_RUMBLE+x}"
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

  sil_iw8_has_gptk4_rosetta() { return 0; }
  sil_iw8_has_gptk4_crossarch() { return 0; }

  # Read-only discovery recognizes 1.38.3 undotted manifest without activating Verdansk 1.44.
  reject sil_iw8_is_verdansk "$v138"
  sil_iw8_select "$v138"
  test "$iw8_build_family" = 138
  test "$iw8_build_version" = 1.38.3.9489393
  test "$iw8_manifest_state" = undotted
  test "$iw8_build_key" = 99f6826060befc85f6ae6d73934040c2
  test "$iw8_build_config_ok" = 1
  check_paths -138 .138 1.38.3
  test "$iw8_fex_data" = "$iw8_fex_dir/138"
  test ! -e "$v138/.build.info"

  # Option A: Automatic resolves to CrossArch on macOS 27+ for 1.38.3, falls back to Rosetta when CrossArch absent.
  test "$(IW8MOD_ENGINE=auto sil_iw8_resolve_engine)" = crossarch
  test "$(IW8MOD_ENGINE=rosetta sil_iw8_resolve_engine)" = rosetta
  (
    sil_iw8_has_gptk4_crossarch() { return 1; }
    test "$(IW8MOD_ENGINE=auto sil_iw8_resolve_engine)" = rosetta
  )
  (
    sil_iw8_has_gptk4_rosetta() { return 1; }
    sil_iw8_has_gptk4_crossarch() { return 0; }
    IW8MOD_ENGINE=auto sil_iw8_has_gptk4
  )

  # CrossArch Metal 3 + shader guards default on 1.38.3 with isolated .138 cache suffix.
  (
    unset IW8MOD_D3DM_MTL4 IW8MOD_D3DM_BOUNDS_CHECK IW8MOD_D3DM_SAMPLE_NAN_TO_ZERO IW8MOD_D3DM_FLUSH_POS_INF_TO_NAN
    chip_gen=5 IW8MOD_OS_BUILD=26A434 sil_iw8_crossarch_metal
    test "$D3DM_MTL4:$D3DM_BOUNDS_CHECK:$D3DM_SAMPLE_NAN_TO_ZERO:$D3DM_FLUSH_POS_INF_TO_NAN:$D3DM_EXE_OVERRIDE" = "0:1:1:1:gotg.exe"
    test "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.iw8mod.138.crossarch.mtl0.bc1.nan11.pi1.fnf1.os26A434"
  )

  # Rosetta wz144 gate must stay strictly 0 on 1.38.3 even if digest mocked.
  (
    sil_digest_file() { echo 'da42a3b63632a3cfb1a111044e800c1c436a581bdac1cc2ca2e2885d4711a3e8'; }
    test "$(sil_iw8_rosetta_wz144)" = 0
  )

  # Without explicit approval, sil_iw8_use blocks undotted build.info cleanly (zero writes).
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
  # FEX tune also omits 1847523626 on 1.38.3 and respects .sil-iw8-user-graphics.
  fex138="$tmp/fex-138/config.cfg"
  mkdir -p "${fex138%/*}"
  printf 'setcl 1950622058 "85"\nsetcl -1202901244 "85"\nsetcl 1659218611 "1"\nsetcl -1457215672 "Low"\nsetcl 834974127 "SMAA 1x"\nsetcl -2074405569 "SMAA 1x"\nsetcl -2010075995 "TEXTURE_FILTER_ANISO16X"\n' > "$fex138"
  fex_sha=$(/usr/bin/shasum -a 256 "$fex138" | awk '{print $1}')
  printf '%s config.cfg\n' "$fex_sha" > "${fex138%/*}/.sil-iw8-user-graphics"
  sil_iw8_fex_tune_config "$fex138" 100 0 High 1.38.3 "fex-sig" 0.85 6 1 1
  ! grep -Fq '1847523626' "$fex138"
  grep -Fq 'setcl 1950622058 "85"' "$fex138"
  test -f "${fex138%/*}/.sil-iw8-perf-v3"
)
echo 'PASS IW8-Mod 1.38.3 discovery, safe .build.info repair, CrossArch Metal 3 default, Discord DLL check, and Graphics Config preservation'
