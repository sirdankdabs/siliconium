#!/bin/bash
# Run CB Play against a fake Wine process, with no network or live prefix.
set -euo pipefail
kit=${KIT:-$(cd "$(dirname "$0")/../kit" && pwd)}
tmp=$(mktemp -d /tmp/cb.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/preview" SIL_PICKER_DOWNLOADS="$tmp/Mac/Downloads" record="$tmp/seen" SIL_CBL_NO_FOCUS=1
home="$tmp/data" engine="$tmp/engine"
. "$kit/tools/steam-games.sh"
. "$kit/tools/iw7mod.sh"
. "$kit/tools/cblauncher.sh"
sil_cbl_is_running() { [ "$running" = 1 ]; }
sil_cbl_fetch() { echo "Unexpected download" >&2; exit 1; }
sil_iw7mod_fetch() { echo "Unexpected client download" >&2; exit 1; }
desk="$cbl_prefix/drive_c/users/crossover/Desktop"
mkdir -p "$desk" "$cbl_store" "$(dirname "$cbl_props")" "$cbl_prefix/dosdevices" \
  "$HOME" "$tmp/Mac"/{Downloads,Documents,Desktop} "$tmp/custom"
ln -s "$HOME" "$desk/Mac Home"
ln -s "$HOME" "$cbl_prefix/dosdevices/h:"
ln -s "$HOME/Downloads" "$desk/Downloads"
ln -s "$tmp/custom" "$desk/Documents"
touch "$desk/My Mac Desktop" "$cbl_exe"
cat > "$tmp/wine" <<'STUB'
#!/bin/bash
printf 'SIL_HWBP64=%s\n__CX_UNIX_SIL_HWBP64=%s\n' "${SIL_HWBP64-}" "${__CX_UNIX_SIL_HWBP64-}" > "$record.env.tmp"
mv "$record.env.tmp" "$record.env"
printf '%s\n' "$WINEPREFIX" "$PWD" "$@" > "$record.tmp"
mv "$record.tmp" "$record"
STUB
chmod +x "$tmp/wine"
function make_game() {
  mkdir -p "$1/main"
  touch "$1/iw7_ship.exe" "$1/common.ff"
  printf 'CBServers/updater' > "$1/iw7-mod.exe"
}
function verify_play() {
  local n
  rm -f "$record"
  sil_cbl_play_iw7 "$i7_dir" "$tmp/wine"
  for n in {1..100}; do [ -f "$record" ] && break; sleep 0.02; done
  printf '%s\n' "$cbl_prefix" "$cbl_store" "./cb-launcher.exe" "$@" | cmp - "$record"
  [ "$desk/Infinite Warfare" -ef "$i7_dir" ]
  /usr/bin/python3 -I - "$cbl_props" "$i7_dir" <<'PY'
from pathlib import Path
import sys, json
props, game = sys.argv[1:]
assert json.loads(Path(props).read_text()) == {
    "existing": {"value": "untouched"}, "iw-install": "Z:" + game.replace("/", "\\"),
    "iw-is-installed": "true"
}
PY
}
own="$tmp/My IW #1"
make_game "$own"
rm "$own/iw7-mod.exe"
running=0
printf '%s' '{"existing":{"value":"untouched"}}' > "$cbl_props"
sil_iw7mod_use "$own"
[ "$s_client:$s_exe:$i7_dir" = "iw7mod:iw7-mod.exe:$own" ]
verify_play -launch iw
[ ! -e "$own/iw7-mod.exe" ]
printf 'previous' > "$own/iw7-mod.exe"
sil_iw7mod_use "$own"
cmp "$own/iw7-mod.exe" "$own/iw7-mod.exe.auroramod"
[ "$desk/Mac Home" -ef "$tmp/Mac" ]
[ "$desk/Downloads" -ef "$tmp/Mac/Downloads" ]
[ "$desk/Documents" -ef "$tmp/custom" ]
[ -f "$desk/My Mac Desktop" ] && [ ! -L "$desk/My Mac Desktop" ] || exit 1
[ "$cbl_prefix/dosdevices/h:" -ef "$tmp/Mac" ]
steam="$tmp/steamapps/common/IW"
make_game "$steam"
copy=$(sil_copy_target_dir iw7mod "$steam")
# Opening CB before a ready copy exists must leave Steam alone.
sil_cbl_sync_iw7_path "$steam"
[ ! -d "$copy" ]
sil_iw7mod_clone() { cp -R "$1" "$2"; }
mkdir -p "$(dirname "$copy")"
sil_iw7mod_use "$steam"
[ "$i7_dir" = "$copy" ]
running=1
verify_play cbservers://play/iw
[ "$desk/Infinite Warfare" -ef "$copy" ]
rm -f "$record"
for invalid in '{' '[]' 'null'; do
  printf '%s' "$invalid" > "$cbl_props"
  if sil_cbl_play_iw7 "$own" "$tmp/wine" 2>"$tmp/err"; then exit 1; fi
  [ -n "$cbl_error" ]
  [ "$(cat "$cbl_props")" = "$invalid" ]
done
if sil_cbl_play_iw7 "$tmp/missing" "$tmp/wine"; then exit 1; fi
[ ! -e "$record" ]
grep -q 'CB Launcher sync failed:' "$cbl_log"

# Incomplete folder reports the exact missing file(s) and logs diagnostics.
incomplete="$tmp/Incomplete IW"
mkdir -p "$incomplete/main"
touch "$incomplete/iw7_ship.exe"
if sil_cbl_play_iw7 "$incomplete" "$tmp/wine"; then exit 1; fi
case "$cbl_error" in *"common.ff"*) ;; *) echo "Expected common.ff in cbl_error: $cbl_error" >&2; exit 1 ;; esac
grep -q 'missing=common.ff' "$cbl_log"

# Keep IW7-Mod's zero-space copy alive while CB Launcher stays open for invites.
case "$(sil_copy_exe iw7mod)" in *'cb-launcher\.exe'*) ;; *) echo "sil_copy_exe iw7mod missing cb-launcher.exe" >&2; exit 1 ;; esac

# Restore real sil_iw7mod_clone and exercise steam-copy.sh hardening end-to-end.
. "$kit/tools/iw7mod.sh"
printf '%s' '{"existing":{"value":"untouched"}}' > "$cbl_props"
running=1

# 1. External APFS steamapps/common path (fixes steamaps typo + nested paths):
# copy lands in <lib>/.siliconium/iw7mod/, never under steamapps/common/.
ext_lib="$tmp/ExtLib"
ext_game="$ext_lib/steamapps/common/IW Ext"
ext_nested="$ext_lib/steamapps/common/Sub/Nested/IW Nested"
make_game "$ext_game"
make_game "$ext_nested"
ext_target_dir() {
  (
    stat() {
      case "$*" in
        *"$home"*) echo 100 ;;
        *) echo 200 ;;
      esac
    }
    df() { return 0; }
    sil_copy_target_dir iw7mod "$1"
  )
}
ext_target=$(ext_target_dir "$ext_game")
[ "$ext_target" = "$ext_lib/.siliconium/iw7mod/IW Ext" ]
ext_nested_target=$(ext_target_dir "$ext_nested")
[ "$ext_nested_target" = "$ext_lib/.siliconium/iw7mod/IW Nested" ]

# 2. Prepared copy whose ancestor contains steamapps/common must not be
# double-rewritten by sil_cbl_sync_iw7_path.
legacy_copy="$ext_lib/steamapps/common/.siliconium/iw7mod/IW Legacy"
make_game "$legacy_copy"
i7_dir="$legacy_copy"
verify_play cbservers://play/iw

# 3. Migration from legacy steamapps/common/.siliconium/iw7mod/ carries saves
# into <lib>/.siliconium/iw7mod/ and releases Steam files from the legacy copy.
legacy_mig="$ext_lib/steamapps/common/.siliconium/iw7mod/IW Ext"
make_game "$legacy_mig"
mkdir -p "$legacy_mig/iw7-mod/players2"
printf 'seta test_saved "1"\n' > "$legacy_mig/iw7-mod/players2/config_mp.cfg"
printf 'f iw7_ship.exe\nf common.ff\nd main\n' > "$legacy_mig/.siliconium-steam-files"
sil_copy_busy() { return 1; }
sil_copy_make iw7mod "$ext_game" "$ext_target"
grep -qx 'seta test_saved "1"' "$ext_target/iw7-mod/players2/config_mp.cfg"
[ ! -e "$legacy_mig/iw7_ship.exe" ]
[ -f "$legacy_mig/iw7-mod/players2/config_mp.cfg" ]
. "$kit/tools/steam-copy.sh"

# 4. Symlinked Steam game folder: sil_copy_make clones real files (not a symlink)
# so sil_copy_release never deletes files in the original folder.
real_sym="$tmp/real_iw_target"
make_game "$real_sym"
mkdir -p "$tmp/steamapps/common"
ln -s "../../real_iw_target" "$tmp/steamapps/common/IW Sym"
sil_iw7mod_use "$tmp/steamapps/common/IW Sym"
[ ! -L "$i7_dir" ] && [ -d "$i7_dir" ]
verify_play cbservers://play/iw
rm -f "$i7_dir/.siliconium-in-use"
sil_copy_busy() { return 1; }
sil_copy_release iw7mod "$i7_dir"
[ -f "$real_sym/iw7_ship.exe" ] && [ -f "$real_sym/common.ff" ] && [ -d "$real_sym/main" ]
[ ! -e "$i7_dir/iw7_ship.exe" ]
. "$kit/tools/steam-copy.sh"

# 5. Relative symlink for iw7_ship.exe inside a Steam folder resolves cleanly.
rel_src="$tmp/steamapps/common/IW RelFile"
mkdir -p "$rel_src/main" "$tmp/bin_store"
touch "$tmp/bin_store/iw7_ship.exe" "$rel_src/common.ff"
ln -s "../../../bin_store/iw7_ship.exe" "$rel_src/iw7_ship.exe"
sil_iw7mod_use "$rel_src"
[ -f "$i7_dir/iw7_ship.exe" ]
verify_play cbservers://play/iw

# 6. Stuck read-only .part staging directory is cleared instead of nesting files.
ro_src="$tmp/steamapps/common/IW StuckPart"
make_game "$ro_src"
ro_copy=$(sil_copy_target_dir iw7mod "$ro_src")
mkdir -p "$ro_copy.part/locked"
touch "$ro_copy.part/locked/stale"
chmod 555 "$ro_copy.part/locked" "$ro_copy.part"
sil_iw7mod_use "$ro_src"
[ "$i7_dir" = "$ro_copy" ]
[ -f "$ro_copy/iw7_ship.exe" ] && [ ! -d "$ro_copy/IW StuckPart" ]
verify_play cbservers://play/iw

# 7. Non-APFS external drive falls straight to zero-space symlink staging
# instead of letting macOS cp -c silently fall back to a full copyfile(2).
exfat_src="$tmp/steamapps/common/IW ExFAT"
make_game "$exfat_src"
exfat_copy=$(sil_copy_target_dir iw7mod "$exfat_src")
(
  df() { return 1; }
  sil_copy_make iw7mod "$exfat_src" "$exfat_copy"
)
[ -L "$exfat_copy/iw7_ship.exe" ] && [ -f "$exfat_copy/iw7_ship.exe" ] && [ -d "$exfat_copy/main" ]
i7_dir="$exfat_copy"
verify_play cbservers://play/iw

# ==============================================================================
# 8. Ghosts (IW6X) and Advanced Warfare (S1X Client): standalone folders only,
#    Steam Library rejection, CB Launcher cold/warm + mode args, properties.json
#    multi-game sync, Ghosts/AW config writers, and CLI settings.conf loading.
# ==============================================================================
. "$kit/tools/iw6x.sh"
. "$kit/tools/s1x.sh"
on() { [ "${!1:-1}" != 0 ]; }

verify_game_play() {   # <gkey> <dir> <desk_name> <mode> <expected args...>
  local gkey=$1 gdir=$2 dname=$3 mode=$4 n
  shift 4
  rm -f "$record" "$record.env"
  sil_cbl_play_game "$gkey" "$gdir" "$tmp/wine" "$mode"
  for n in {1..100}; do [ -f "$record" ] && break; sleep 0.02; done
  printf '%s\n' "$cbl_prefix" "$cbl_store" "./cb-launcher.exe" "$@" | cmp - "$record"
  [ "$desk/$dname" -ef "$gdir" ]
  /usr/bin/python3 -I - "$cbl_props" "$gkey" "$gdir" <<'PY'
from pathlib import Path
import json, sys
props, gkey, game = sys.argv[1:]
data = json.loads(Path(props).read_text())
assert data["existing"] == {"value": "untouched"}, data
assert data[f"{gkey}-install"] == "Z:" + game.replace("/", "\\"), data
assert data[f"{gkey}-is-installed"] == "true", data
PY
}

# 8a. Ghosts (IW6X): MP-only and SP-only standalone folders, switches, cold/warm/mode launch
ghosts_mp="$tmp/Standalone Ghosts MP"
ghosts_sp="$tmp/Standalone Ghosts SP"
mkdir -p "$ghosts_mp" "$ghosts_sp"
: > "$ghosts_mp/iw6mp64_ship.exe"
: > "$ghosts_sp/iw6sp64_ship.exe"

printf '%s' '{"existing":{"value":"untouched"}}' > "$cbl_props"
running=0
sil_iw6x_use "$ghosts_mp"
[ "$s_id:$s_part:$s_own:$s_client:$s_name:$s_exe:$iw6x_dir" = "ghosts:mp:0:iw6x:IW6X:iw6x.exe:$ghosts_mp" ]
[ "$IW6_TUNE:$IW6_GPU_ID:$IW6_SCREEN:$DISPLAY_MODE:$IW6_ASYNC:$IW6_FRAME_PACING:$IW6_HWBP64" = "1:1:1:1:1:1:1" ]
verify_game_play ghosts "$ghosts_mp" "Ghosts" "" -launch ghosts
grep -Fxq 'SIL_HWBP64=1' "$record.env"
grep -Fxq '__CX_UNIX_SIL_HWBP64=1' "$record.env"
verify_game_play ghosts "$ghosts_mp" "Ghosts" "mp" -launch ghosts -mode mp
grep -Fxq 'SIL_HWBP64=1' "$record.env"

running=1
sil_iw6x_use "$ghosts_sp"
[ "$iw6x_dir" = "$ghosts_sp" ]
verify_game_play ghosts "$ghosts_sp" "Ghosts" "" cbservers://play/ghosts
grep -Fxq 'SIL_HWBP64=1' "$record.env"
verify_game_play ghosts "$ghosts_sp" "Ghosts" "sp" cbservers://play/ghosts/sp
grep -Fxq 'SIL_HWBP64=1' "$record.env"

# IW6X switch opt-outs map cleanly (including IW6X_HWBP64=0 / IW6_HWBP64=0 / SIL_HWBP64=0)
(
  IW6X_TUNE=0 IW6X_GPU_ID=0 IW6X_SCREEN=0 IW6X_DISPLAY_MODE=0 IW6X_ASYNC=0 IW6X_FRAME_PACING=0 IW6X_HWBP64=0
  sil_iw6x_use "$ghosts_sp"
  [ "$IW6_TUNE:$IW6_GPU_ID:$IW6_SCREEN:$STEAM_SCREEN:$DISPLAY_MODE:$IW6_ASYNC:$IW6_FRAME_PACING:$IW6_HWBP64" = "0:0:0:0:0:0:0:0" ]
  export SIL_HWBP64=1
  running=0
  verify_game_play ghosts "$ghosts_sp" "Ghosts" "" -launch ghosts
  grep -Fxq 'SIL_HWBP64=' "$record.env"
  grep -Fxq '__CX_UNIX_SIL_HWBP64=' "$record.env"
  running=1
  verify_game_play ghosts "$ghosts_sp" "Ghosts" "" cbservers://play/ghosts
  grep -Fxq 'SIL_HWBP64=' "$record.env"
)
(
  unset IW6X_HWBP64
  IW6_HWBP64=0 running=0
  verify_game_play ghosts "$ghosts_sp" "Ghosts" "" -launch ghosts
  grep -Fxq 'SIL_HWBP64=' "$record.env"
)
(
  SIL_HWBP64=0 running=0
  verify_game_play ghosts "$ghosts_sp" "Ghosts" "" -launch ghosts
  grep -Fxq 'SIL_HWBP64=' "$record.env"
)

# 8b. Advanced Warfare (S1X Client): MP-only and SP-only standalone folders, switches, cold/warm/mode launch
aw_mp="$tmp/Standalone AW MP"
aw_sp="$tmp/Standalone AW SP"
mkdir -p "$aw_mp" "$aw_sp"
: > "$aw_mp/s1_mp64_ship.exe"
: > "$aw_sp/s1_sp64_ship.exe"

running=0
sil_s1x_use "$aw_mp"
[ "$s_id:$s_part:$s_own:$s_client:$s_name:$s_exe:$s1x_dir" = "aw:mp:0:s1x:S1X Client:s1x.exe:$aw_mp" ]
[ "$AW_DXMT_FIX:$AW_NETSTATE:$STEAM_SCREEN:$DISPLAY_MODE:$AW_ASYNC:$AW_FRAME_PACING:$AW_PRELOAD:$AW_MP_MAXFPS:$AW_HWBP64" = "1:1:1:1:1:1:0:1:1" ]
verify_game_play aw "$aw_mp" "Advanced Warfare" "" -launch aw
grep -Fxq 'SIL_HWBP64=1' "$record.env"
grep -Fxq '__CX_UNIX_SIL_HWBP64=1' "$record.env"
verify_game_play aw "$aw_mp" "Advanced Warfare" "zm" -launch aw -mode zm
grep -Fxq 'SIL_HWBP64=1' "$record.env"

running=1
sil_s1x_use "$aw_sp"
[ "$s1x_dir" = "$aw_sp" ]
verify_game_play aw "$aw_sp" "Advanced Warfare" "" cbservers://play/aw
grep -Fxq 'SIL_HWBP64=1' "$record.env"
verify_game_play aw "$aw_sp" "Advanced Warfare" "sv" cbservers://play/aw/sv
grep -Fxq 'SIL_HWBP64=1' "$record.env"

# Both ghosts-install and aw-install now coexist cleanly in properties.json
/usr/bin/python3 -I - "$cbl_props" "$ghosts_sp" "$aw_sp" <<'PY'
from pathlib import Path
import json, sys
props, gdir, adir = sys.argv[1:]
data = json.loads(Path(props).read_text())
assert data["ghosts-install"] == "Z:" + gdir.replace("/", "\\")
assert data["ghosts-is-installed"] == "true"
assert data["aw-install"] == "Z:" + adir.replace("/", "\\")
assert data["aw-is-installed"] == "true"
PY

# S1X switch opt-outs map cleanly (including S1X_HWBP64=0 / AW_HWBP64=0 / SIL_HWBP64=0)
(
  S1X_DXMT_FIX=0 S1X_NETSTATE=0 S1X_SCREEN=0 S1X_DISPLAY_MODE=0 S1X_ASYNC=0 S1X_FRAME_PACING=0 S1X_PRELOAD=1 S1X_MP_MAXFPS=0 S1X_HWBP64=0
  sil_s1x_use "$aw_mp"
  [ "$AW_DXMT_FIX:$AW_NETSTATE:$STEAM_SCREEN:$DISPLAY_MODE:$AW_ASYNC:$AW_FRAME_PACING:$AW_PRELOAD:$AW_MP_MAXFPS:$AW_HWBP64" = "0:0:0:0:0:0:1:0:0" ]
  export SIL_HWBP64=1
  running=0
  verify_game_play aw "$aw_mp" "Advanced Warfare" "" -launch aw
  grep -Fxq 'SIL_HWBP64=' "$record.env"
  grep -Fxq '__CX_UNIX_SIL_HWBP64=' "$record.env"
  running=1
  verify_game_play aw "$aw_mp" "Advanced Warfare" "" cbservers://play/aw
  grep -Fxq 'SIL_HWBP64=' "$record.env"
)
(
  unset S1X_HWBP64
  AW_HWBP64=0 running=0
  verify_game_play aw "$aw_mp" "Advanced Warfare" "" -launch aw
  grep -Fxq 'SIL_HWBP64=' "$record.env"
)
(
  SIL_HWBP64=0 running=0
  verify_game_play aw "$aw_mp" "Advanced Warfare" "" -launch aw
  grep -Fxq 'SIL_HWBP64=' "$record.env"
)
# IW7-Mod (iw) does NOT set SIL_HWBP64=1 on play
(
  export SIL_HWBP64=1
  running=0
  rm -f "$record" "$record.env"
  sil_cbl_play_game iw "$own" "$tmp/wine" ""
  for n in {1..100}; do [ -f "$record" ] && break; sleep 0.02; done
  grep -Fxq 'SIL_HWBP64=' "$record.env"
)

# 8c. CRITICAL: Reject steamapps/common/ paths (direct, mixed-case, and symlinked) for IW6X and S1X!
steam_ghosts="$tmp/SteamApps/Common/Call of Duty Ghosts"
steam_aw="$tmp/steamapps/common/Call of Duty Advanced Warfare"
mkdir -p "$steam_ghosts" "$steam_aw"
: > "$steam_ghosts/iw6mp64_ship.exe"
: > "$steam_aw/s1_mp64_ship.exe"
ln -s "$steam_ghosts" "$tmp/LinkToSteamGhosts"
ln -s "$steam_aw" "$tmp/LinkToSteamAW"

printf '%s' '{"existing":{"value":"untouched"}}' > "$cbl_props"
for bad_g in "$steam_ghosts" "$tmp/LinkToSteamGhosts"; do
  if sil_iw6x_use "$bad_g"; then echo "FAIL: sil_iw6x_use accepted Steam path $bad_g" >&2; exit 1; fi
  case "$iw6x_error" in *"Steam Library"*) ;; *) echo "Unexpected iw6x_error: $iw6x_error" >&2; exit 1 ;; esac
  if sil_cbl_play_game ghosts "$bad_g" "$tmp/wine"; then echo "FAIL: sil_cbl_play_game ghosts accepted Steam path $bad_g" >&2; exit 1; fi
  case "$cbl_error" in *"Steam Library"*) ;; *) echo "Unexpected cbl_error (ghosts): $cbl_error" >&2; exit 1 ;; esac
done
for bad_a in "$steam_aw" "$tmp/LinkToSteamAW"; do
  if sil_s1x_use "$bad_a"; then echo "FAIL: sil_s1x_use accepted Steam path $bad_a" >&2; exit 1; fi
  case "$s1x_error" in *"Steam Library"*) ;; *) echo "Unexpected s1x_error: $s1x_error" >&2; exit 1 ;; esac
  if sil_cbl_play_game aw "$bad_a" "$tmp/wine"; then echo "FAIL: sil_cbl_play_game aw accepted Steam path $bad_a" >&2; exit 1; fi
  case "$cbl_error" in *"Steam Library"*) ;; *) echo "Unexpected cbl_error (aw): $cbl_error" >&2; exit 1 ;; esac
done
# Verify no Steam copies were created and properties.json stayed untouched
[ ! -e "$home/iw6x" ] && [ ! -e "$home/s1x" ]
[ "$(cat "$cbl_props")" = '{"existing":{"value":"untouched"}}' ]

# 8d. sil_cbl_sync_all_paths preserves existing iw-install when IW7MOD_DIR is unset
#     and skips steamapps/common/ for ghosts/aw without error.
printf '%s' '{"iw-install":"C:\\ExistingIW","iw-is-installed":"true"}' > "$cbl_props"
(
  unset IW7MOD_DIR
  IW6X_DIR="$ghosts_mp" S1X_DIR="$aw_mp"
  sil_cbl_sync_all_paths
)
/usr/bin/python3 -I - "$cbl_props" "$ghosts_mp" "$aw_mp" <<'PY'
from pathlib import Path
import json, sys
props, gdir, adir = sys.argv[1:]
data = json.loads(Path(props).read_text())
assert data["iw-install"] == "C:\\ExistingIW"
assert data["iw-is-installed"] == "true"
assert data["ghosts-install"] == "Z:" + gdir.replace("/", "\\")
assert data["ghosts-is-installed"] == "true"
assert data["aw-install"] == "Z:" + adir.replace("/", "\\")
assert data["aw-is-installed"] == "true"
PY

# Direct CLI invocation of cblauncher.sh sync reads IW6X_DIR / S1X_DIR from settings.conf
cat > "$home/settings.conf" <<EOF
IW6X_DIR=$ghosts_sp
S1X_DIR=$aw_sp
EOF
printf '{}' > "$cbl_props"
SIL_HOME="$home" bash "$kit/tools/cblauncher.sh" sync
/usr/bin/python3 -I - "$cbl_props" "$ghosts_sp" "$aw_sp" <<'PY'
from pathlib import Path
import json, sys
props, gdir, adir = sys.argv[1:]
data = json.loads(Path(props).read_text())
assert data["ghosts-install"] == "Z:" + gdir.replace("/", "\\")
assert data["aw-install"] == "Z:" + adir.replace("/", "\\")
assert "iw-install" not in data
PY

# 8e. steam_config writes BOTH config.cfg and config_mp.cfg for iw6x and s1x
marks_g="$tmp/marks-iw6x"
sil_iw6x_use "$ghosts_mp"
steam_config "$ghosts_mp" 1920 1080 120 "$marks_g"
[ -f "$marks_g/.defaults-iw6x" ]
for cfg in "$ghosts_mp/players2/config.cfg" "$ghosts_mp/players2/config_mp.cfg"; do
  [ -f "$cfg" ]
  grep -Fq 'seta r_displayMode "windowed (no border)"' "$cfg"
  grep -Fq 'seta r_mode "1920x1080"' "$cfg"
  grep -Fq 'seta r_displayRefresh "120 Hz"' "$cfg"
  grep -Fq 'seta cl_loadHBAODLL "0"' "$cfg"
  grep -Fq 'seta cl_loadTXAADLL "0"' "$cfg"
  grep -Fq 'seta r_apex_turbulence "0"' "$cfg"
  grep -Fq 'seta r_ssao "0_Off"' "$cfg"
  grep -Fq 'seta r_tessellation "0_Off"' "$cfg"
  grep -Fq 'seta r_subdivLimit "0"' "$cfg"
  grep -Fq 'seta r_subdiv "0"' "$cfg"
  grep -Fq 'seta r_adaptiveSubdiv "0"' "$cfg"
  grep -Fq 'seta r_vsync "0"' "$cfg"
  grep -Fq 'seta r_picmip_manual "1"' "$cfg"
done
# Second run preserves player's r_vsync "1" while re-enforcing GPU-fault guards
sed -i '' 's/seta r_vsync "0"/seta r_vsync "1"/' "$ghosts_mp/players2/config_mp.cfg"
sed -i '' 's/seta r_ssao "0_Off"/seta r_ssao "2_High"/' "$ghosts_mp/players2/config_mp.cfg"
steam_config "$ghosts_mp" 1920 1080 120 "$marks_g"
grep -Fq 'seta r_vsync "1"' "$ghosts_mp/players2/config_mp.cfg"
grep -Fq 'seta r_ssao "0_Off"' "$ghosts_mp/players2/config_mp.cfg"
# IW6X_SCREEN=0 preserves player's own display mode
ghosts_noscr="$tmp/Ghosts NoScreen"
mkdir -p "$ghosts_noscr/players2"
: > "$ghosts_noscr/iw6mp64_ship.exe"
printf 'seta r_displayMode "fullscreen"\r\n' > "$ghosts_noscr/players2/config_mp.cfg"
(
  IW6X_SCREEN=0
  sil_iw6x_use "$ghosts_noscr"
  steam_config "$ghosts_noscr" 1920 1080 120 "$tmp/marks-iw6x-noscr"
)
grep -Fq 'seta r_displayMode "fullscreen"' "$ghosts_noscr/players2/config_mp.cfg"

# S1X config writes both SP config.cfg and MP config_mp.cfg
marks_a="$tmp/marks-s1x"
sil_s1x_use "$aw_mp"
maxfps=144 steam_config "$aw_mp" 2560 1440 144 "$marks_a"
[ -f "$marks_a/.defaults-s1x" ]
for cfg in "$aw_mp/players2/config.cfg" "$aw_mp/players2/config_mp.cfg"; do
  [ -f "$cfg" ]
  grep -Fq 'seta r_mode "2560x1440"' "$cfg"
  grep -Fq 'seta r_refreshRate "144.00 Hz"' "$cfg"
  grep -Fq 'seta r_fullscreen "1"' "$cfg"
  grep -Fq 'seta r_fullscreenWindow "0"' "$cfg"
  grep -Fq 'seta r_texFilterAnisoMax "16"' "$cfg"
  grep -Fq 'seta r_vsync "0"' "$cfg"
  grep -Fq 'seta r_ssaoLimit "1"' "$cfg"
  grep -Fq 'seta r_mdaoLimit "0"' "$cfg"
  grep -Fq 'seta r_sssLimit "0"' "$cfg"
  grep -Fq 'seta r_mbLimit "0"' "$cfg"
done
grep -Fq 'seta r_preloadShaders "0"' "$aw_mp/players2/config.cfg"
! grep -Fq 'seta com_maxfps ' "$aw_mp/players2/config.cfg"
grep -Fq 'seta com_maxfps "144"' "$aw_mp/players2/config_mp.cfg"
! grep -Fq 'seta r_preloadShaders ' "$aw_mp/players2/config_mp.cfg"

# S1X_SCREEN=0 / S1X_PRELOAD=1 / S1X_MP_MAXFPS=0 opt-outs
aw_opt="$tmp/AW OptOut"
mkdir -p "$aw_opt/players2"
: > "$aw_opt/s1_mp64_ship.exe"
printf 'seta r_fullscreen "0"\r\nseta com_maxfps "90"\r\n' > "$aw_opt/players2/config_mp.cfg"
(
  S1X_SCREEN=0 S1X_PRELOAD=1 S1X_MP_MAXFPS=0
  sil_s1x_use "$aw_opt"
  steam_config "$aw_opt" 2560 1440 144 "$tmp/marks-s1x-opt"
)
grep -Fq 'seta r_fullscreen "0"' "$aw_opt/players2/config_mp.cfg"
grep -Fq 'seta com_maxfps "90"' "$aw_opt/players2/config_mp.cfg"
grep -Fq 'seta r_preloadShaders "1"' "$aw_opt/players2/config.cfg"

# 8e2. Bash 3.2 set -u regression checks: empty ghosts_pairs / aw_pairs and 0-arg calls.
(
  IW6X_TUNE=0 IW6X_SCREEN=0
  sil_iw6x_use "$ghosts_noscr"
  steam_config "$ghosts_noscr" 1920 1080 120 "$tmp/marks-iw6x-empty"
)
grep -Fq 'seta r_displayMode "fullscreen"' "$ghosts_noscr/players2/config_mp.cfg"
(
  S1X_SCREEN=0 S1X_MP_MAXFPS=0
  sil_s1x_use "$aw_opt"
  steam_config "$aw_opt" 2560 1440 144 "$tmp/marks-s1x-opt"
)
grep -Fq 'seta r_fullscreen "0"' "$aw_opt/players2/config_mp.cfg"
! sil_iw6x_is_steam
! sil_s1x_is_steam
! sil_cbl_is_steam_path
! sil_iw6x_use
! sil_s1x_use

# 8f. launch.sh wiring assertions for iw6x and s1x (prefix, stop, prewarm,
#     need_stop, cursor_fix, DXMT/netstate overrides, HWBP64, ntdll sync, and dialog-guard.exe).
grep -Fq '[ "${1:-}" = iw6x ] || [ "${1:-}" = s1x ]' "$kit/launch.sh"
grep -Fq '[ "$game:$mode" = stop:iw6x ]' "$kit/launch.sh"
grep -Fq '[ "$game:$mode" = stop:s1x ]' "$kit/launch.sh"
grep -Fq 'iw6x\.exe|s1_sp64_ship\.exe|s1_mp64_ship\.exe|s1x\.exe' "$kit/launch.sh"
grep -Fq 'case "${s_client:-}" in iw7mod|iw6x|s1x) need_stop=0 ;; esac' "$kit/launch.sh"
grep -Fq 'case "${s_client:-}" in iw7mod|iw6x|s1x) cursor_fix=0 ;; esac' "$kit/launch.sh"
grep -Fq '[ "${s_client:-}" = s1x ] && netstate_switch=AW_NETSTATE' "$kit/launch.sh"
grep -Fq 'sil_cbl_play_game "${cbl_game_key:-iw}"' "$kit/launch.sh"
grep -Fq 'set_env SIL_HWBP64 1' "$kit/launch.sh"
grep -Fq 'set_env __CX_UNIX_SIL_HWBP64 1' "$kit/launch.sh"
grep -Fq 'clear_env __CX_UNIX_SIL_HWBP64' "$kit/launch.sh"
[ "$(grep -Fc 'sync_own_engine_module_from_allowlist ntdll.so' "$kit/launch.sh")" -ge 4 ]
grep -Fq 'IW6X_HWBP64' "$kit/uninstall.sh"
grep -Fq 'S1X_HWBP64' "$kit/uninstall.sh"
grep -Fq 'L"s1x"' "$kit/tools/dialog-guard.c"

# 8g. sil_cbl_open exports SIL_HWBP64=1 by default (zero-overhead no-op unless DR0-DR3 armed)
#     and respects SIL_HWBP64=0 opt-out.
mkdir -p "$engine/bin" "$engine/lib/wine/x86_64-unix" "$cbl_appdata/data/cef/release"
cp "$tmp/wine" "$engine/lib/wine/x86_64-unix/wine"
printf '#!/bin/sh\nexit 0\n' > "$engine/bin/wineserver"
chmod +x "$engine/lib/wine/x86_64-unix/wine" "$engine/bin/wineserver"
: > "$cbl_prefix/system.reg"
: > "$cbl_appdata/data/cef/release/libcef.dll"
(
  open_calls=0
  sil_cbl_is_running() { open_calls=$((open_calls + 1)); [ "$open_calls" -gt 1 ]; }
  sleep() { :; }
  rm -f "$record" "$record.env"
  sil_cbl_open aw "$aw_mp" >/dev/null
  for n in {1..100}; do [ -f "$record.env" ] && break; /bin/sleep 0.02; done
  grep -Fxq 'SIL_HWBP64=1' "$record.env"
  grep -Fxq '__CX_UNIX_SIL_HWBP64=1' "$record.env"
)
(
  open_calls=0
  sil_cbl_is_running() { open_calls=$((open_calls + 1)); [ "$open_calls" -gt 1 ]; }
  sleep() { :; }
  rm -f "$record" "$record.env"
  SIL_HWBP64=0 sil_cbl_open aw "$aw_mp" >/dev/null
  for n in {1..100}; do [ -f "$record.env" ] && break; /bin/sleep 0.02; done
  grep -Fxq 'SIL_HWBP64=' "$record.env"
  grep -Fxq '__CX_UNIX_SIL_HWBP64=' "$record.env"
)

# 8h. sil_cbl_play_game invokes sil_cbl_focus hook on BOTH warm handoff and cold start.
focus_log="$tmp/focus.log"
(
  unset SIL_CBL_NO_FOCUS
  sleep() { :; }
  pgrep() { return 1; }
  sil_cbl_focus() {
    printf 'focus:%s\n' "${1:-default}" >> "$focus_log"
    return 0
  }
  : > "$focus_log"
  running=1
  rm -f "$record" "$record.env"
  sil_cbl_play_game aw "$aw_mp" "$tmp/wine" "" >/dev/null
  for n in {1..100}; do [ -f "$record" ] && [ "$(wc -l < "$focus_log" | tr -d ' ')" -ge 2 ] && break; /bin/sleep 0.02; done
  grep -Fxq 'focus:default' "$focus_log"

  : > "$focus_log"
  running=0
  rm -f "$record" "$record.env"
  sil_cbl_play_game ghosts "$ghosts_mp" "$tmp/wine" "" >/dev/null
  for n in {1..100}; do [ -f "$record" ] && [ "$(wc -l < "$focus_log" | tr -d ' ')" -ge 2 ] && break; /bin/sleep 0.02; done
  grep -Fxq 'focus:--on-screen-only' "$focus_log"
)

# 8i. CB Launcher syncs connected external Mac drives (dosdevices + Desktop/External Drives)
#     BEFORE sil_picker_folders in sil_cbl_open, sil_cbl_play_game, and sil_cbl_sync_all_paths,
#     prunes stale external-drive links without touching non-symlinks, and falls back h: -> u:.
ext_order="$tmp/cbl-ext-order.log"
cbl_ext_v1="$tmp/MockVolumes/CB_SSD"
cbl_ext_stale="$tmp/MockVolumes/CB_Old"
mkdir -p "$cbl_ext_v1" "$desk/External Drives"
ln -s "$cbl_ext_stale" "$desk/External Drives/CB_Old"
printf 'user-file\n' > "$desk/External Drives/readme.txt"
(
  : > "$ext_order"
  . "$kit/tools/external-drives.sh"
  . "$kit/tools/wine-folders.sh"
  sil_ext_list_mounted_external() { printf '%s\tapfs\n' "$cbl_ext_v1"; }
  sil_ext_sync_prefix() {
    printf 'ext:%s:%s\n' "$1" "${2:-none}" >> "$ext_order"
    ln -sfn "$cbl_ext_v1" "$1/dosdevices/d:"
    ln -sfn "$cbl_ext_v1" "$1/dosdevices/h:"
  }
  sil_cbl_sync_all_paths
  grep -Fq "ext:$cbl_prefix:none" "$ext_order"
  [ "$cbl_prefix/dosdevices/d:" -ef "$cbl_ext_v1" ]
  [ "$cbl_prefix/dosdevices/h:" -ef "$cbl_ext_v1" ]
  [ "$cbl_prefix/dosdevices/u:" -ef "$tmp/Mac" ]
  [ "$desk/External Drives/CB_SSD" -ef "$cbl_ext_v1" ]
  [ ! -L "$desk/External Drives/CB_Old" ]
  [ -f "$desk/External Drives/readme.txt" ]

  : > "$ext_order"
  running=1
  sil_cbl_play_game ghosts "$ghosts_mp" "$tmp/wine" "" >/dev/null
  grep -Fq "ext:$cbl_prefix:$tmp/wine" "$ext_order"

  : > "$ext_order"
  open_calls=0
  sil_cbl_is_running() { open_calls=$((open_calls + 1)); [ "$open_calls" -gt 1 ]; }
  sleep() { :; }
  sil_cbl_open aw "$aw_mp" >/dev/null
  grep -Fq "ext:$cbl_prefix:$engine/lib/wine/x86_64-unix/wine" "$ext_order"

  # Prune when no external volumes are mounted and remove empty External Drives dir
  rm -f "$desk/External Drives/readme.txt"
  sil_ext_list_mounted_external() { return 0; }
  sil_picker_folders "$cbl_prefix"
  [ ! -e "$desk/External Drives" ]
)

echo 'CB Launcher cold start, handoff, Steam copy, IW6X/S1X standalone, HWBP64, focus, external drives & config tests passed'
