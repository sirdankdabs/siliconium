#!/bin/bash
# macOS, no installed game or Wine required. Use a throwaway cache only.
set -euo pipefail
kit=${KIT:-$(cd "$(dirname "$0")/../kit" && pwd)}
. "$kit/tools/bo2-cache.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
root="$tmp/Player's Library/dxmt"
shared="$root/plutonium-bootstrapper-win32.exe"
db=shaders_320.db
seed() {
  mkdir -p "$1/com.apple.metal"
  echo "$2" > "$1/com.apple.metal/probe"
  sqlite3 "$1/$db" "CREATE TABLE cache_18(key BLOB PRIMARY KEY, value BLOB NOT NULL);
    INSERT INTO cache_18 VALUES(1,'$2'),($3,'local');"
}
# New install and upgrade from a client that already has shaders.
bo2_share_cache "$tmp/new/dxmt" t6sp.exe
[ -d "$tmp/new/dxmt/t6sp.exe/com.apple.metal" ]
for exe in T6SP-Mod.exe T6MP.EXE t6Zm.exe; do
  bo2_share_cache "$tmp/variants/dxmt" "$exe"
  [ "$tmp/variants/dxmt/$exe/com.apple.metal" -ef "$tmp/variants/dxmt/plutonium-bootstrapper-win32.exe/com.apple.metal" ]
  bo2_restore_cache "$tmp/variants/dxmt" "$exe"
  [ ! -L "$tmp/variants/dxmt/$exe/com.apple.metal" ]
done
if bo2_share_cache "$root" boiii.exe; then exit 1; fi
seed "$root/t6mp.exe" mp 2
bo2_share_cache "$root" t6mp.exe
[ "$(cat "$shared/com.apple.metal/probe")" = mp ]
rm -rf "$shared"
bo2_share_cache "$root" t6mp.exe
[ "$(cat "$shared/com.apple.metal/probe")" = mp ]
[ "$(sqlite3 "$shared/$db" 'select count(*) from cache_18')" = 2 ]
seed "$root/t6zm.exe" zm 3
bo2_share_cache "$root" t6zm.exe
bo2_share_cache "$root" t6zm.exe
bo2_share_cache "$root" t6sp.exe
for exe in t6mp.exe t6zm.exe t6sp.exe; do
  [ "$root/$exe/com.apple.metal" -ef "$shared/com.apple.metal" ]
done
[ "$(sqlite3 "$shared/$db" 'select count(*) from cache_18')" = 3 ]
[ "$(sqlite3 "$shared/$db" 'select value from cache_18 where key=1')" = mp ]
bo2_restore_cache "$root" t6zm.exe
[ "$(cat "$root/t6zm.exe/com.apple.metal/probe")" = zm ]
[ "$(cat "$shared/com.apple.metal/probe")" = mp ]
bo2_restore_cache "$root" t6sp.exe
[ ! -L "$root/t6sp.exe/com.apple.metal" ]
ln -s "$tmp" "$root/t6sp.exe/com.apple.metal"
if bo2_share_cache "$root" t6sp.exe; then exit 1; fi
bo2_restore_cache "$root" t6sp.exe
[ "$(readlink "$root/t6sp.exe/com.apple.metal")" = "$tmp" ]
echo broken > "$root/t6zm.exe/shaders_999.db"
if bo2_share_cache "$root" t6zm.exe 2>/dev/null; then exit 1; fi
[ "$(cat "$root/t6zm.exe/com.apple.metal/probe")" = zm ]
if bo2_share_cache /dxmt t6mp.exe; then exit 1; fi
echo "BO2 cache tests passed"
