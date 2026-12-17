#!/bin/bash
# Pass the cached Wine tar.xz as $1 to also test staging on macOS 27+.
# This test never downloads, launches or installs a runtime.
set -euo pipefail
kit=$(cd "$(dirname "$0")/../kit" && pwd)
overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"
helper="$kit/tools/crossarch-overlay.sh"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/sil-overlay.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/overlay"
/usr/bin/tar -xJf "$overlay" -C "$scratch/overlay"
patches="$scratch/overlay/patches"
unix=lib/wine/aarch64-unix

(cd "$scratch/overlay" && /usr/bin/shasum -a 256 --quiet --strict -c patches/deltas.sha256)
for name in dnsapi mountmgr nsiproxy ntdll opengl32 winebus winecoreaudio winevulkan ws2_32; do
  [ ! -e "$scratch/overlay/$unix/$name.so" ]
  [ "$(head -c 8 "$patches/$name.so.bsdiff")" = BSDIFF40 ]
  grep -Fq "  $unix/$name.so" "$patches/base.sha256"
  grep -Fq "  $unix/$name.so" "$patches/output.sha256"
done
/usr/bin/codesign --verify --strict "$scratch/overlay/bin/wineserver" "$scratch/overlay/$unix/"*.so

sha=8e927ee9cb8aa65085f4e354042c2a52ac076a5380bafd7977c8e4ba314721c0
for script in bo7-kronos mw4 mw19 tools/iw8mod; do
  source="$kit/$script.sh"
  grep -Fq "_ca_wine_sha256=\"$sha\"" "$source"
  grep -Fq -- '-crossarch-engine.tmp.XXXXXX' "$source"
  grep -Fq '/bin/bash "$kit/tools/crossarch-overlay.sh"' "$source"
done
echo "PASS  Wine delta payload and four launcher references"
[ "$#" -gt 0 ] || exit 0

[ "$(/usr/bin/shasum -a 256 < "$1" | awk '{print $1}')" = "$sha" ]
mkdir "$scratch/base"
/usr/bin/tar -xJf "$1" -C "$scratch/base"
stock=$(find "$scratch/base" -mindepth 1 -maxdepth 1 -type d)
for game in bo7 mw4 mw19 iw8; do
  stage=$(mktemp -d "$scratch/$game-crossarch-engine.tmp.XXXXXX")
  top="$stage/${stock##*/}"
  mkdir -p "$top/bin" "$top/$unix" "$top/lib/wine/"{aarch64,i386}-windows
  cp "$stock/$unix/"*.so "$top/$unix/"
  cp "$top/$unix/winebus.so" "$top/$unix/winebus.so.stock"
  if [ "$game" = bo7 ]; then
    printf '\n' >> "$top/$unix/ntdll.so"
    if /bin/bash "$helper" "$overlay" "$top" >"$scratch/error" 2>&1; then
      echo "Unexpected success on modified input" >&2
      exit 1
    fi
    grep -Fq 'SHA-256 mismatch in base' "$scratch/error"
    [ ! -e "$top/bin/wineserver" ]
    cp "$stock/$unix/ntdll.so" "$top/$unix/ntdll.so"
  fi
  /bin/bash "$helper" "$overlay" "$top"
  (cd "$top" && /usr/bin/shasum -a 256 --quiet --strict -c "$patches/output.sha256")
  cmp "$stock/$unix/winebus.so" "$top/$unix/winebus.so.stock"
  [ -x "$top/bin/wineserver" ] && [ -x "$top/$unix/ntdll.so" ] || exit 1
  echo "PASS  $game Wine stage"
done
