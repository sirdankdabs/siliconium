#!/bin/bash
set -euo pipefail
kit=${KIT:-$(cd "$(dirname "$0")/../kit" && pwd)}
for file in launch.sh prepare-shaders.sh tools/bo2-cache.sh; do bash -n "$kit/$file"; done
for file in tools/bo2-maps.txt tools/bo2-map-state.awk tools/bo2-wine-load.awk payload/dxmt/i386-windows/{d3d11,dxgi,winemetal}.dll payload/dxmt/x86_64-unix/winemetal.so; do
  [ -s "$kit/$file" ] || { echo "Missing $file"; exit 1; }
done
LC_ALL=C grep -aFq 'd3d11.deferPipelineBinds' "$kit/payload/dxmt/i386-windows/d3d11.dll"
LC_ALL=C grep -aFq 'BO2 pipeline profile' "$kit/payload/dxmt/i386-windows/d3d11.dll"
check_load() { LC_ALL=C awk -f "$kit/tools/bo2-wine-load.awk"; }
[ -z "$(check_load <<'DATA'
99.9 0:30.00 winedevice.exe winedevice.exe
0.4 300:23.00 winedevice.exe winedevice.exe
100.0 230:10.00 unrelated something --log winedevice.exe
DATA
)" ]
report=$(check_load <<'DATA'
98.0 720:30.25 wine64-preloader C:\windows\system32\winedevice.exe
100.1 710:01.00 winedevice.exe winedevice.exe
DATA
)
[[ $report = *"2 Wine"*"198%"* ]]
echo "BO2 launch resource and CPU warning tests passed"

# Use the real stop dispatch, with no real Wine, process control or display access.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/engine/bin" "$tmp/tools" "$tmp/bin"
cp "$kit/launch.sh" "$tmp/"
cp "$kit/tools/configure-ds4.sh" "$tmp/tools/"
mkdir -p "$tmp/prefix"
echo 2 > "$tmp/prefix/.sil-ds4-xinput"
for script in migrate dx-redist dl-progress winpath; do touch "$tmp/tools/$script.sh"; done
echo 'use_wine() { :; }' > "$tmp/tools/game-bundle.sh"
printf '#!/bin/bash\nexit 1\n' > "$tmp/bin/pgrep"
printf '#!/bin/bash\necho unexpected >> "$SIL_HOME/stops"\n' > "$tmp/bin/pkill"
printf '#!/bin/bash\necho "$WINEPREFIX $1" >> "$SIL_HOME/stops"\n' > "$tmp/engine/bin/wineserver"
printf '#!/bin/bash\nexit 0\n' > "$tmp/tools/displaymode"
chmod +x "$tmp/bin/"* "$tmp/engine/bin/wineserver" "$tmp/tools/displaymode"
PATH="$tmp/bin:$PATH" SIL_HOME="$tmp" "$tmp/launch.sh" stop bo2-prep
printf '%s -k\n%s -w\n' "$tmp/prefix" "$tmp/prefix" | cmp - "$tmp/stops"
echo "Scoped BO2 stop test passed"

# An idle prewarm should trim only oversized, visible logs in the top directory.
mkdir -p "$tmp/logs/subdir"
dd if=/dev/zero bs=1048576 count=2 2>/dev/null > "$tmp/logs/exact.log"
large="$tmp/logs/over size.log"
cp "$tmp/logs/exact.log" "$large"
printf '\nlatest entry\n' >> "$large"
for file in subdir/nested.log .hidden.log unrelated.txt; do cp "$large" "$tmp/logs/$file"; done
inode=$(stat -f %i "$large")
env -i PATH="/usr/bin:/bin" HOME="$tmp" SIL_HOME="$tmp" "$tmp/launch.sh" prewarm
[[ $(stat -f %z "$tmp/logs/exact.log") = 2097152 ]]
[[ $(stat -f %i "$large") = "$inode" && $(stat -f %z "$large") -lt 2097152 ]]
grep -aq 'latest entry' "$large"
for file in subdir/nested.log .hidden.log unrelated.txt; do
  [[ $(stat -f %z "$tmp/logs/$file") -gt 2097152 ]]
done
echo "Idle log trimming tests passed"

# Exercise the Plutonium launcher's separate configuration path without Wine.
wine_dir="$tmp/engine/lib/wine/x86_64-unix"
pl_bin="$tmp/prefix/drive_c/users/crossover/AppData/Local/Plutonium/bin"
mkdir -p "$wine_dir" "$pl_bin"
touch "$pl_bin/plutonium-launcher-win32.exe"
printf '#!/bin/bash\necho "1920 1080 $TEST_HZ"\n' > "$tmp/tools/displaymode"
printf '#!/bin/bash\necho "$CX_GRAPHICS_BACKEND $DXMT_CONFIG"\n' > "$wine_dir/wine"
chmod +x "$wine_dir/wine"
simulate_launcher() {
  env -i PATH="/usr/bin:/bin" HOME="$tmp" SIL_HOME="$tmp" BO1_XAUDIO=0 BO2_XAUDIO=0 CURSOR_FIX=0 \
    "$@" "$tmp/launch.sh" plutonium online
  cat "$tmp/logs/plutonium-online.log"
}
for hz in 60 120 144 160; do
  output=$(simulate_launcher TEST_HZ="$hz")
  [[ $output = "dxmt d3d11.preferredMaxFrameRate=$hz;d3d11.asyncPipelineCompile=True;"*"maxFrameLatency=1;"* ]]
done
output=$(simulate_launcher TEST_HZ=120 MAXFPS=0 BO2_ASYNC=0 BO2_MAX_LATENCY=2)
[[ $output != *preferredMaxFrameRate* && $output = *'asyncPipelineCompile=False;'*'maxFrameLatency=2;'* ]]
output=$(simulate_launcher TEST_HZ=144 BO2_FRAME_PACING=0 DXMT_MAX_LATENCY=3 BO2_MAX_LATENCY=2)
[[ $output != *preferredMaxFrameRate* && $output = *'maxFrameLatency=3;'* ]]
output=$(simulate_launcher TEST_HZ=160 BO2_DEFER_BINDS=0)
[[ $output = *'asyncPipelineCompile=True;'*'deferPipelineBinds=False;'* ]]
echo "Plutonium DXMT defaults and override tests passed"

# Exercise the real updater against a disposable copy of a recognized engine.
mkdir -p "$tmp/payload"
ln -s "$kit/payload/dxmt" "$tmp/payload/dxmt"
for rel in x86_64-unix/winemetal.so x86_64-windows/{d3d11,winemetal}.dll i386-windows/{d3d11,winemetal}.dll; do
  mkdir -p "$tmp/engine/lib/wine/${rel%/*}"
  cp "$kit/payload/dxmt/$rel" "$tmp/engine/lib/wine/$rel"
done
dll="$tmp/engine/lib/wine/i386-windows/d3d11.dll"
printf 'previous fixture' > "$dll"
simulate_launcher TEST_HZ=160 >/dev/null
cmp "$dll" "$kit/payload/dxmt/i386-windows/d3d11.dll"
[ "$(cat "$dll.sil-original")" = 'previous fixture' ]
simulate_launcher TEST_HZ=160 DXMT_LATENCY_FIX=0 >/dev/null
[ "$(cat "$dll")" = 'previous fixture' ]
printf 'unrecognized engine' > "$tmp/engine/lib/wine/x86_64-windows/winemetal.dll"
simulate_launcher TEST_HZ=160 >/dev/null
[ "$(cat "$dll")" = 'previous fixture' ]
echo "Plutonium engine upgrade, restore and unknown-engine checks passed"
