#!/bin/bash
# Synthetic Rosetta and ARM64 profiles only. No Wine, display or game.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-$root/kit}
. "$kit/tools/iw8-profile.sh"
. "$kit/tools/mw19-import-players.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/mw19-import.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
base="$tmp/test home"
native="$base/native"
arm="$base/arm64"
users="drive_c/users"
players="Documents/Call of Duty Modern Warfare/players"
src="$native/$users/crossover/$players"
dst="$arm/$users/local user/$players"
normal=.sil-mw19-ca-hw-sig
imported=.sil-mw19-ca-imported-hw-sig
sig=mw19-v5:test
import_profile() { sil_mw19_import_players "$native" "$arm" "$sig"; }
tune() {
  sil_iw8_tune_profiles "$arm" "$1" "$sig" 1 1 16 0.50 4 1920x1080 85 1 Low 'SMAA 1x'
}

mkdir -p "$src" "$dst"
for profile in Public Default; do
  mkdir -p "$native/$users/$profile/$players" "$arm/$users/$profile/$players"
  echo unrelated > "$native/$users/$profile/$players/config.cfg"
done
printf '%s\r\n' 'setcl 1659218611 "2"' 'setcl -1202901244 "95"' 'bind key custom' > "$src/config.cfg"
cp "$src/config.cfg" "$src/config-uuid.cfg"
printf 'save\000data\377' > "$src/savegame.svg"
echo settings > "$src/settings.56BA.iw8"
echo old > "$src/.sil-mw19-hw-sig"
echo progress > "$src/ppsod.dat"
echo 'RendererWorkerCount = 4' > "$src/adv_options.ini"
echo 'RendererWorkerCount = 6' > "$dst/adv_options.ini"
echo stale > "$dst/$normal"
echo stale-index > "$dst/$normal.profiles"
echo private > "$tmp/outside"
ln -s "$tmp/outside" "$src/linked.cfg"
ln "$tmp/outside" "$src/hardlinked.cfg"
mkfifo "$src/fifo"
ln -s "$tmp" "$src/link"
stamp=$(import_profile)
test "$stamp" = "$imported"
test "$(cat "$dst/$stamp")" = "$sig"
test "$(cat "$dst/$normal")" = stale
test "$(cat "$dst/$normal.profiles")" = stale-index
test "$(cat "$dst/adv_options.ini")" = 'RendererWorkerCount = 6'
for file in config.cfg config-uuid.cfg savegame.svg settings.56BA.iw8 ppsod.dat; do
  cmp "$src/$file" "$dst/$file"
  [[ ! "$src/$file" -ef "$dst/$file" ]]
done
for file in .sil-mw19-hw-sig linked.cfg hardlinked.cfg fifo link .sil-mw19-importing; do
  [[ ! -e "$dst/$file" && ! -L "$dst/$file" ]]
done
for profile in Public Default; do
  test -z "$(ls -A "$arm/$users/$profile/$players")"
done
echo 'PASS crossover to local user, independent saves, existing INI and stamps, links and special files'

tune "$stamp"
echo 'new progress' > "$dst/savegame.svg"
rm "$dst/ppsod.dat"
echo 'new on Rosetta' > "$src/new.cfg"
test "$(import_profile)" = "$stamp"
mv "$native" "$base/disconnected"
test "$(import_profile)" = "$stamp"
tune "$stamp"
mv "$base/disconnected" "$native"
test "$(cat "$dst/savegame.svg")" = 'new progress'
[[ ! -e "$dst/new.cfg" && ! -e "$dst/ppsod.dat" ]]
for file in config.cfg config-uuid.cfg; do
  grep -q '1659218611 "2"' "$dst/$file"
  grep -q -- '-1202901244 "95"' "$dst/$file"
  grep -q 'bind key custom' "$dst/$file"
  grep -q '895653276 "1920x1080"' "$dst/$file"
  if grep -q '895653276' "$src/$file"; then exit 1; fi
done
grep -qx 'RendererWorkerCount = 6' "$dst/adv_options.ini"
echo 'PASS first and second profile tuning preserve imported choices and local progress'

arm="$base/clean"
dst="$arm/$users/local user/$players"
mkdir -p "$dst"
skip() {
  test "$(import_profile)" = "$normal"
  test ! -e "$dst/$imported"
}
for file in config.cfg config-local.cfg savegame.svg settings.56BA.iw8 ppsod.dat; do
  echo keep > "$dst/$file"
  skip
  test "$(cat "$dst/$file")" = keep
  test "$(ls -A "$dst")" = "$file"
  rm "$dst/$file"
done
ln -s "$tmp/outside" "$dst/adv_options.ini"
skip
test "$(cat "$tmp/outside")" = private
rm "$dst/adv_options.ini"
for prefix in "$native" "$arm"; do
  mkdir "$prefix/$users/another"
  skip
  rmdir "$prefix/$users/another"
done
mv "$native/$users/crossover" "$native/$users/unrelated"
skip
mv "$native/$users/unrelated" "$native/$users/crossover"
mkdir "$dst/.sil-mw19-importing"
if import_profile 2>/dev/null; then exit 1; fi
rmdir "$dst/.sil-mw19-importing"
echo 'PASS existing profiles, ambiguous users and interrupted imports stay isolated'

for prefix in "$native" "$arm"; do
  user=crossover
  if [ "$prefix" = "$arm" ]; then user="local user"; fi
  userdir="$prefix/$users/$user"
  for path in "$base" "$prefix" "$prefix/drive_c" "$prefix/$users" "$userdir" \
              "$userdir/Documents" "$userdir/Documents/Call of Duty Modern Warfare" "$userdir/$players"; do
    mv "$path" "$tmp/redirect"
    ln -s "$tmp/redirect" "$path"
    skip
    rm "$path"
    mv "$tmp/redirect" "$path"
  done
done
mv "$src/config.cfg" "$tmp/redirect"
ln -s "$tmp/redirect" "$src/config.cfg"
skip
rm "$src/config.cfg"
mv "$tmp/redirect" "$src/config.cfg"
test -z "$(ls -A "$dst")"
echo 'PASS source and destination symlinks rejected at every path component'

mv "$arm/$users/local user" "$arm/$users/crossover"
test "$(sil_mw19_import_players "$native" "$arm")" = "$imported"
cmp "$src/adv_options.ini" "$arm/$users/crossover/$players/adv_options.ini"
cmp "$src/.sil-mw19-hw-sig" "$arm/$users/crossover/$players/$imported"
echo 'PASS same-name user, missing INI and inherited hardware signature'
