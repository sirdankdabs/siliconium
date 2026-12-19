#!/bin/bash
# Run CB Play against a fake Wine process, with no network or live prefix.
set -euo pipefail
kit=${KIT:-$(cd "$(dirname "$0")/../kit" && pwd)}
tmp=$(mktemp -d /tmp/cb.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/preview" SIL_PICKER_DOWNLOADS="$tmp/Mac/Downloads" record="$tmp/seen"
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
sil_copy_make iw7mod "$ext_game" "$ext_target"
grep -qx 'seta test_saved "1"' "$ext_target/iw7-mod/players2/config_mp.cfg"
[ ! -e "$legacy_mig/iw7_ship.exe" ]
[ -f "$legacy_mig/iw7-mod/players2/config_mp.cfg" ]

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

echo 'CB Launcher cold start, handoff, Steam copy, Mac shortcuts and settings protection passed'
