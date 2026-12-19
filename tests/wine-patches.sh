#!/bin/bash
# Verify a local source archive and patch only affected files, without building
# or installing Wine. Check the opt-in experiment in a separate second step.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
archive=${1:?supply crossover-sources-26.3.0.tar.gz}
sha=$(sed -n 's/^cx_src_sha=//p' "$root/engine/build-engine.sh")
[ "$(shasum -a 256 < "$archive" | cut -d' ' -f1)" = "$sha" ] || exit 1
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
awk '/^--- a\// {sub(/^a\//,"",$2); print "sources/wine/" $2}' "$root"/kit/patches/wine-*.patch "$root"/kit/patches/battlenet/wine-*.patch "$root"/engine/experimental/wine-winemac-steam-minimize.patch |
  sort -u > "$tmp/files"
tar -xzf "$archive" -C "$tmp" -T "$tmp/files"
src="$tmp/sources/wine"
bash "$root/engine/wine-patches.sh" "$src"
[ "$(grep -c 'virtual_set_exec_on_demand( TRUE )' "$src/dlls/ntdll/unix/process.c")" = 1 ]
grep -Fq SIL_BATCH_SDL_STICKS "$src/dlls/winebus.sys/bus_sdl.c"
grep -Fq SIL_COREAUDIO_HAL_PERIOD "$src/dlls/winecoreaudio.drv/coreaudio.c"
driver="$src/dlls/winemac.drv/cocoa_window.m"
if grep -q SIL_STEAM_MINIMIZE_FIX "$driver"; then exit 1; fi
(cd "$src" && patch -f -F 0 -p1 < "$root/engine/experimental/wine-winemac-steam-minimize.patch")
grep -q SIL_STEAM_MINIMIZE_FIX "$driver"
echo "PASS base Wine patch order and separate macdrv trial"
