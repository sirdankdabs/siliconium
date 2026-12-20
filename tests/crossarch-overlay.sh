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

# Wave A3 hygiene & invariant gates (Inv #1, #14, #15):
# - Zero Apple GPTK / AppleDouble files in overlay tarball
if /usr/bin/tar -tJf "$overlay" | grep -Eq '(^\._|/\.|\.DS_Store|D3DMetal|CrossArchitecture|libd3dshared|d3d12|dxgi|nvngx|nvapi)'; then
  echo "Forbidden GPTK or AppleDouble entry in $overlay" >&2
  exit 1
fi
# - All raw Mach-O binaries inside overlay must have minos <= 15.0
for macho in "$scratch/overlay/bin/wineserver" "$scratch/overlay/$unix/"*.so; do
  minos=$(/usr/bin/otool -arch all -l "$macho" | awk '/minos /{print $2; exit}')
  awk -v m="$minos" 'BEGIN { exit !(m + 0 <= 15.0) }' || {
    echo "Mach-O minos > 15.0 on $macho ($minos)" >&2
    exit 1
  }
done
# - Zero $HOME/ build path leaks inside unpacked overlay
home_slug=$(printf '%s' "$HOME" | tr / -)-
if grep -rlaF -e "$HOME/" -e "$home_slug" "$scratch/overlay" >/dev/null 2>&1; then
  echo "Build path leak detected in $overlay" >&2
  exit 1
fi
# - Wave A3 direct binary markers (CrossArch protect-lock, GCMouse queue+coalesce, orderout/1x, msync dedup, MW19 ntoskrnl.exe)
grep -aFq 'libcrossarchitecture.dll' "$scratch/overlay/lib/wine/aarch64-windows/ntdll.dll"
grep -aFq 'NotifyMemoryProtect' "$scratch/overlay/lib/wine/aarch64-windows/ntdll.dll"
grep -aFq 'setHandlerQueue:' "$scratch/overlay/$unix/winemac.so"
grep -aFq 'org.winehq.winemac.gcmouse' "$scratch/overlay/$unix/winemac.so"
grep -aFq 'SIL_GCMOUSE_QUEUE' "$scratch/overlay/$unix/winemac.so"
grep -aFq 'SIL_GCMOUSE_COALESCE' "$scratch/overlay/$unix/winemac.so"
grep -aFq 'clearBackingForDirectDisplay' "$scratch/overlay/$unix/winemac.so"
grep -aFq 'node memory pool exhausted' "$scratch/overlay/bin/wineserver"
[ "$(/usr/bin/shasum -a 256 "$scratch/overlay/lib/wine/aarch64-windows/ntoskrnl.exe" | awk '{print $1}')" = \
  "e591d3f18699e1bb2b5bc0e8d810eac4d3c3eade6f34fa1f238195c8a7bc49f4" ]

sha=8c201d6b3f7967790c528579186efd4633e526f759dd956a9ab04cc3514352f9
for script in bo7-kronos mw4 mw19 tools/iw8mod; do
  source="$kit/$script.sh"
  grep -Fq "_ca_wine_sha256=\"$sha\"" "$source"
  grep -Fq -- '-crossarch-engine.tmp.XXXXXX' "$source"
  grep -Fq '/bin/bash "$kit/tools/crossarch-overlay.sh"' "$source"
done
grep -Fq "SIL_CA_WINE_SHA256=\"$sha\"" "$kit/tools/crossarch-engine.sh"
grep -Fq "$sha" "$kit/tools/bo6-crossarch.sh"
echo "PASS  Wine delta payload (v3), invariants, and launcher references"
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
  if [ "$game" = bo7 ]; then
    # Wave A3 patched Unix .so verification (SDL2 retained per Inv #14, minos <= 15.0, feature markers)
    grep -aFq 'SDL_Init' "$top/$unix/winebus.so"
    grep -aFq 'libSDL2-2.0.0.dylib' "$top/$unix/winebus.so"
    grep -aFq 'SIL_SDL_REPORT_MS' "$top/$unix/winebus.so"
    grep -aFq 'SIL_SOCK_SYNC_SEND' "$top/$unix/ntdll.so"
    grep -aFq 'SIL_COREAUDIO_DEV_PERIOD' "$top/$unix/winecoreaudio.so"
    for mod in ntdll winebus winecoreaudio; do
      minos=$(/usr/bin/otool -arch all -l "$top/$unix/$mod.so" | awk '/minos /{print $2; exit}')
      awk -v m="$minos" 'BEGIN { exit !(m + 0 <= 15.0) }' || {
        echo "Patched $mod.so minos > 15.0 ($minos)" >&2
        exit 1
      }
    done
    (
      . "$kit/tools/crossarch-engine.sh"
      sil_ca_verify_winebus_sdl "$top"
      cp "$top/$unix/winebus.so.stock" "$scratch/winebus.so.stock.copy"
      sil_ca_restore_sdl_winebus "$top" "$scratch/winebus.so.stock.copy"
      [ ! -e "$scratch/winebus.so.stock.copy" ]
      grep -aFq 'SIL_SDL_REPORT_MS' "$top/$unix/winebus.so"
      grep -aFq 'SDL_Init' "$top/$unix/winebus.so"
    )
  fi
  echo "PASS  $game Wine stage"
done
