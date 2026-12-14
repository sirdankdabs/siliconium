#!/bin/bash
# Base CrossOver Wine only. The BO7 capture ring belongs to the separate
# native overlay. The earlier SDL_REPORT_MS experiment and the current
# SIL_BATCH_SDL_STICKS implementation are mutually exclusive.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
series=(
  coreaudio-bo1-period coreaudio-bo1-steam coreaudio-all-period
  dsound-sse2-mixer
  ntdll ntdll-hide-wine-exports ntdll-steamwebhelper ntdll-pipe2
  windowscodecs-64bpprgba winebus-sdl-sticks winebus-vibration winegstreamer-nv12
  winemac-mouselook winemac-transparent-cursor winemac-game-presentation
  winemac-mouselook-position winemac-reapply-gamma winemac-hide-on-deactivate
  winemac-mouselook-input winemac-mouselook-hid xinput-async-vibration
)
if [ "${1:-}" = --digest ]; then
  cd "$root"
  {
    shasum -a 256 engine/{build-engine,wine-patches}.sh
    for name in "${series[@]}"; do shasum -a 256 "kit/patches/wine-$name.patch"; done
  } | shasum -a 256 | cut -d' ' -f1
  exit
fi
cd "${1:?supply a clean CrossOver Wine source tree}"
for name in "${series[@]}"; do
  patch -f -F 0 -p1 < "$root/kit/patches/wine-$name.patch" ||
    { echo "Failed to apply wine-$name.patch" >&2; exit 1; }
done
