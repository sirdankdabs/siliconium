#!/bin/bash
# Exercise the real update dispatch and swap logic without a live engine.
set -euo pipefail
kit=${KIT:-$(cd "$(dirname "$0")/../kit" && pwd)}
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
export SIL_HOME="$temp/private folder"
live="$SIL_HOME/engine"
stage="$live.new"
make_engine() {
  mkdir -p "$1/lib/wine/x86_64-unix" "$1/bin"
  echo "$2" > "$1/siliconium.version"
  touch "$1/lib/wine/x86_64-unix/wine"
  chmod +x "$1/lib/wine/x86_64-unix/wine"
}
. "$kit/tools/engine-swap.sh"
make_engine "$live" old
make_engine "$stage" new
mv "$live" "$live.old"
sil_recover_engine "$live"
grep -qx old "$live/siliconium.version"
mv() {
  if [ "$1" = "$stage" ]; then return 1; fi
  command mv "$@"
}
if sil_replace_engine "$live" "$stage"; then exit 1; fi
grep -qx old "$live/siliconium.version"
unset -f mv
chmod -x "$stage/lib/wine/x86_64-unix/wine"
if sil_replace_engine "$live" "$stage"; then exit 1; fi
grep -qx old "$live/siliconium.version"
chmod +x "$stage/lib/wine/x86_64-unix/wine"
sil_replace_engine "$live" "$stage"
grep -qx new "$live/siliconium.version"
echo "PASS interrupted, failed, incomplete and successful engine swaps"

mkdir -p "$temp/bin" "$temp/kit/tools" "$temp/kit/payload/x87"
cp "$kit/install-engine.sh" "$temp/kit/"
cp "$kit/tools/"{migrate,moltenvk,engine-swap,digest}.sh "$temp/kit/tools/"
printf '#!/bin/bash\nexit 0\n' > "$temp/kit/payload/x87/x87sidecar"
echo v1.9.1.2 > "$temp/kit/payload/x87/VERSION"
printf '#!/bin/bash\necho "$RESPONSE"\n' > "$temp/bin/curl"
chmod +x "$temp/bin/curl" "$temp/kit/payload/x87/x87sidecar"
export PATH="$temp/bin:$PATH"
update() { bash "$temp/kit/install-engine.sh" --update-x87; }
echo v1.9.1 > "$live/x87sidecar.version"
echo x87sidecar=v1.9.1 >> "$live/siliconium.version"
echo old > "$live/bin/x87sidecar"
chmod +x "$live/bin/x87sidecar"
export RESPONSE='{"tag_name":"v2.0","assets":[{"name":"x87sidecar.tar.xz","digest":"sha256:bad"}]}'
if update > "$temp/out" 2>&1; then exit 1; fi
grep -q 'metadata' "$temp/out"
grep -qx old "$live/bin/x87sidecar"
export RESPONSE='{"tag_name":"v1.9.1","assets":[{"name":"x87sidecar.tar.xz","digest":"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}]}'
/usr/bin/shlock -p $$ -f "$SIL_HOME/.engine-install.pid"
if update > "$temp/out" 2>&1; then exit 1; fi
grep -q 'lock' "$temp/out"
rm "$SIL_HOME/.engine-install.pid"
update
grep -qx x87sidecar=v1.9.1.2 "$live/siliconium.version"
cmp "$live/bin/x87sidecar" "$temp/kit/payload/x87/x87sidecar"
echo v2.0 > "$live/x87sidecar.version"
echo newer > "$live/bin/x87sidecar"
update
grep -qx x87sidecar=v2.0 "$live/siliconium.version"
grep -qx newer "$live/bin/x87sidecar"
echo "PASS lock, metadata validation, bundled fixes, version tracking and downgrade prevention"
# Rebuild from the pinned kit with no network. A bad update must leave
# both the executable and version files in place.
(
  kit="$temp/kit"
  engine="$live"
  sed -n '/^x87_is_newer()/,/^# --- Only the x87/p' "$kit/install-engine.sh"> "$temp/x87.sh"
  . "$temp/x87.sh"
  step() { :; }
  die() { exit 1; }
  curl() { touch "$temp/network"; return 1; }
  mkdir "$stage"
  x87_install "$stage"
  cmp "$stage/bin/x87sidecar" "$live/bin/x87sidecar"
  echo v1.9.1 > "$live/x87sidecar.version"
  x87_install "$stage"
  cmp "$stage/bin/x87sidecar" "$kit/payload/x87/x87sidecar"
  [ ! -e "$temp/network" ]
)
printf '#!/bin/bash\nexit 1\n' > "$temp/kit/payload/x87/x87sidecar"
if update > "$temp/out" 2>&1; then exit 1; fi
grep -q 'failed its probe' "$temp/out"
grep -qx newer "$live/bin/x87sidecar"
grep -qx v1.9.1 "$live/x87sidecar.version"
[ -z "$(find "$live" -name '.x87.*' -print)" ]
echo "PASS offline repair, failed accelerator probe and cleanup"
