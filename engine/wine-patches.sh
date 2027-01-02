#!/bin/bash
# Base CrossOver Wine patches. The earlier SDL_REPORT_MS experiment and the
# current SIL_BATCH_SDL_STICKS implementation are mutually exclusive.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
series=(
  coreaudio-bo1-period coreaudio-bo1-steam coreaudio-all-period
  coreaudio-bo7-capture-ring coreaudio-external-output
  dsound-sse2-mixer
  ntdll ntdll-hide-wine-exports ntdll-steamwebhelper ntdll-pipe2 ntdll-rosetta-hot-pages ntdll-hwbp64
  battlenet/wine-win32u-memory-size
  windowscodecs-64bpprgba winebus-sdl-sticks winebus-vibration winegstreamer-nv12
  winemac-mouselook winemac-transparent-cursor winemac-game-presentation
  winemac-mouselook-position winemac-reapply-gamma winemac-hide-on-deactivate
  winemac-mouselook-input winemac-mouselook-hid winemac-borderless-direct-display
  winemac-displays-changed-dedup winemac-cmdtab-focus-preserve
  winemac-steam-minimize winemac-no-mode-capture
  xinput-async-vibration
)
patch_file() {
  case "$1" in
    */*) printf 'kit/patches/%s.patch' "$1" ;;
    *)   printf 'kit/patches/wine-%s.patch' "$1" ;;
  esac
}
if [ "${1:-}" = --digest ]; then
  cd "$root"
  {
    shasum -a 256 engine/{build-engine,wine-patches}.sh
    for name in "${series[@]}"; do shasum -a 256 "$(patch_file "$name")"; done
  } | shasum -a 256 | cut -d' ' -f1
  exit
fi
cd "${1:?supply a clean CrossOver Wine source tree}"
for name in "${series[@]}"; do
  p=$(patch_file "$name")
  patch -f -F 0 -p1 < "$root/$p" ||
    { echo "Failed to apply $p" >&2; exit 1; }
done
