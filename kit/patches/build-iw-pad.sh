#!/bin/bash
# Rebuild Siliconium's GPL-3.0 IW-Pad adapter with MinGW-w64 GCC 16 (#embed).
# Optional offline build: IWPAD_ARCHIVE=/path/to/IW-Pad-0.1.3.tar.gz
set -euo pipefail
patches=$(cd "$(dirname "$0")" && pwd)
output=${1:-"$patches/../payload/steam/iw-pad32-auto.dll"}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
archive=${IWPAD_ARCHIVE:-"$tmp/iw-pad.tar.gz"}
if [ -z "${IWPAD_ARCHIVE:-}" ]; then
  curl -fsSL https://codeload.github.com/GalvarinoDev/IW-Pad/tar.gz/refs/tags/v0.1.3 -o "$archive"
fi
sha=41b69edaea652233ffce3d2e5090add77b58648d2140c7b827163f8c09cb335f
[ "$(shasum -a 256 < "$archive" | awk '{print $1}')" = "$sha" ] ||
  { echo "Unexpected IW-Pad v0.1.3 source archive" >&2; exit 1; }
tar -xzf "$archive" -C "$tmp"
(
  cd "$tmp/IW-Pad-0.1.3"
  for change in mw3-autoscan waw-autoscan waw-glyphs cod1-input waw-buttons waw-universal; do
    patch -p1 -F 0 < "$patches/iw-pad-$change-v0.1.3.patch"
  done
  cp "$patches/iw-pad-cod1-input.hpp" "$patches/iw-pad-cod1-look.h" "$patches/iw-pad-waw-buttons.hpp" "$patches/iw-pad-waw-input.hpp" src/
  i686-w64-mingw32-g++ -std=c++20 -O2 -Wall -static -s -shared -o iw-pad32-auto.dll \
    src/iw-pad.cpp -lwinmm -Wl,--no-insert-timestamp -Wl,--image-base,0x67b40000
)
install -m 755 "$tmp/IW-Pad-0.1.3/iw-pad32-auto.dll" "$output"
