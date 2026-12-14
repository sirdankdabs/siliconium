#!/bin/bash
# Exercise real engine staging with a tiny base engine and no live Wine prefix.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
bundle=${KIT:-$root/kit}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/native-wine.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
kit="$tmp/test kit"
home="$tmp/test home"
base="$home/engine"
gptk="$home/cache/gptk4"
mkdir -p "$kit/tools" "$kit/payload/bo7" "$home/logs" "$base/bin" "$base/lib/wine"/x86_64-{unix,windows} \
  "$gptk/external" "$gptk/wine/x86_64-windows"
cp "$bundle/tools/"{native-wine,engine-swap,digest}.sh "$kit/tools"
cp -R "$bundle/payload/bo7/native-wine" "$kit/payload/bo7"
test -x "$bundle/payload/bo7/party-check"
printf 'original\n' > "$base/lib/wine/x86_64-unix/ntdll.so"
touch "$base/bin/wineserver" "$base/lib/wine/x86_64-unix/wine" "$base/siliconium.version" \
  "$gptk/external/libd3dshared.dylib" "$gptk/wine/x86_64-windows/d3d12.dll" "$gptk/VERSION"
chmod +x "$base/bin/wineserver" "$base/lib/wine/x86_64-unix/wine"
step() { :; }
die() { echo "$*" >&2; exit 1; }
sw_vers() { echo "$simulated"; }
mw19_native_payload="$kit/payload/bo7/native-wine"
mw19_engine="$home/cache/mw19-native-engine"
bo7_native_engine="$home/cache/bo7-native-engine"
iw8_gptk4_engine="$home/cache/iw8-gptk4-engine"
mw19_gptk4_dir=$gptk
bo7_gptk4_dir=$gptk
iw8_gptk4_dir=$gptk
sed -n '/^mw19_ensure_engine() {/,/^}/p' "$bundle/mw19.sh" > "$tmp/stage.sh"
sed -n '/^bo7_ensure_native_engine() {/,/^}/p' "$bundle/bo7-kronos.sh" >> "$tmp/stage.sh"
sed -n '/^sil_iw8_gptk4_ensure_engine() {/,/^}/p' "$bundle/tools/iw8mod.sh" >> "$tmp/stage.sh"
. "$tmp/stage.sh"

check_engine() {
  local prepare=$1 dest="$2/lib/wine/x86_64-unix" simulated
  local legacy="$mw19_native_payload/pre27/ntdll.so"
  local modern="$mw19_native_payload/x86_64-unix/ntdll.so"
  simulated=15.8.3
  "$prepare"
  cmp "$legacy" "$dest/ntdll.so"
  cmp "$mw19_native_payload/x86_64-unix/winecoreaudio.so" "$dest/winecoreaudio.so"
  [ ! -L "$dest/ntdll.so" ]
  touch "$dest/keep"
  for simulated in 26.5 unknown ''; do
    "$prepare"
    test -f "$dest/keep"
    cmp "$legacy" "$dest/ntdll.so"
  done
  simulated=27.2.1
  "$prepare"
  cmp "$modern" "$dest/ntdll.so"
  test ! -e "$dest/keep"
  simulated=15.8.3
  "$prepare"
  cmp "$legacy" "$dest/ntdll.so"
  cp "$modern" "$dest/ntdll.so"
  "$prepare"
  cmp "$legacy" "$dest/ntdll.so"
  mv "$legacy" "$tmp/hidden"
  if ( "$prepare" ) 2>"$tmp/error"; then die "Accepted missing legacy module"; fi
  grep -q 'Missing compatible native Wine' "$tmp/error"
  mv "$tmp/hidden" "$legacy"
  cmp "$legacy" "$dest/ntdll.so"
  touch "$dest/keep" "$gptk/wine/x86_64-windows/other.dll"
  mv "$gptk/wine/x86_64-windows/d3d12.dll" "$tmp/d3d12.dll"
  if ( "$prepare" ) 2>"$tmp/error"; then die "Accepted incomplete GPTK"; fi
  grep -q 'Missing GPTK 4' "$tmp/error"
  mv "$tmp/d3d12.dll" "$gptk/wine/x86_64-windows/"
  if ( ln() { return 1; }; "$prepare" ) 2>"$tmp/error"; then die "Accepted failed staging"; fi
  test -f "$dest/keep"
  rm "$gptk/wine/x86_64-windows/other.dll"
  grep -qx original "$base/lib/wine/x86_64-unix/ntdll.so"
  echo "PASS $prepare"
}
check_engine mw19_ensure_engine "$mw19_engine"
check_engine bo7_ensure_native_engine "$bo7_native_engine"
check_engine sil_iw8_gptk4_ensure_engine "$iw8_gptk4_engine"

WINELOADER="$mw19_engine/lib/wine/x86_64-unix/wine"
cat > "$WINELOADER" <<'STUB'
#!/bin/bash
[ "$1" = regedit ] && [ "$2" = 'C:\test.reg' ] || exit 99
echo attempted
exit "$STUB_STATUS"
STUB
reg="$tmp/test.reg"
stamp="$tmp/stamp"
export STUB_STATUS=139
echo test > "$reg"
files=("$reg" "$base/lib/wine/x86_64-unix/ntdll.so")
test "$(sil_digest_files "${files[@]}")" = "$(/usr/bin/shasum -a 256 "${files[@]}")"
shasum -a 256 "$reg" | awk '{print $1}' > "$stamp"
cp "$stamp" "$tmp/old"
if ( sil_native_registry "$reg" "$stamp" setup.log ) 2>"$tmp/error"; then die "Accepted failed setup"; fi
grep -q 'exit 139' "$tmp/error"
cmp "$stamp" "$tmp/old"
export STUB_STATUS=0
for attempt in 1 2; do
  echo test > "$reg"
  sil_native_registry "$reg" "$stamp" setup.log
  test ! -f "$reg"
done
[ "$(grep -c attempted "$home/logs/setup.log")" = 2 ]
echo 'PASS registry failure, retry and cache'
