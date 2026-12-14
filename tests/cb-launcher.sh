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
echo 'CB Launcher cold start, handoff, Steam copy, Mac shortcuts and settings protection passed'
