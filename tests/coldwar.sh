#!/bin/bash
# No commercial executable required. COLDWAR_TEST_RUNTIME points at a home
# with GPTK 4 and the Wine archive. COLDWAR_TEST_MANAGER=1 also starts the
# official manager in the disposable prefix, with its own updates and settings.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-$root/kit}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export COLDWAR_T9=0
export SIL_HOME="$tmp/sil"
mkdir -p "$SIL_HOME/cache"
game="$tmp/Cold War #1"
mkdir -p "$game/Data/data" "$tmp/.MacPacker-test/Cold War"
run() { /bin/bash "$kit/launch.sh" own coldwar-play; }
reject() {
  if run > "$tmp/output" 2>&1; then exit 1; fi
  grep -F "$1" "$tmp/output"
}
unset OWN_COLDWAR_DIR
reject 'Choose the extracted'
printf 'OWN_COLDWAR_DIR=%s\n' "$tmp/.MacPacker-test/Cold War" > "$SIL_HOME/settings.conf"
reject 'Wait for extraction'
printf 'OWN_COLDWAR_DIR=%s\nSTEAM_COLDWAR_MAXFPS=60\n' "$game" > "$SIL_HOME/settings.conf"
reject 'missing or empty'
echo abc > "$game/BlackOpsColdWar.exe"
reject 'game data is incomplete'
echo abc > "$game/Data/data/data.000"
printf '%s\r\n' '; 4 20:19.11 2024-03-25 Data\data\data.000' '; 8 20:19.11 2024-03-25 Data\data\data.249' > "$game/files.md5"
reject 'missing or truncated'
echo abc > "$game/Data/data/data.249"
reject 'missing or truncated'
echo 1234567 > "$game/Data/data/data.249"
reject '64-bit Windows'
[ ! -e "$SIL_HOME/prefix-steam" ] && [ ! -e "$SIL_HOME/prefix-coldwar-native" ] || exit 1
if [ "${COLDWAR_TEST_MANAGER:-0}" = 1 ] && [ -z "${COLDWAR_TEST_RUNTIME:-}" ]; then
  echo "Set COLDWAR_TEST_RUNTIME to run the T9 integration test." >&2
  exit 1
fi
if [ -n "${COLDWAR_TEST_RUNTIME:-}" ]; then
  x86_64-w64-mingw32-gcc -Wall -Wextra -Werror -O2 "$root/tests/coldwar-d3d12.c" \
    -o "$game/BlackOpsColdWar.exe" -ld3d12 -ldxguid -luuid
  reject 'Import Apple GPTK'
  ln -s "$COLDWAR_TEST_RUNTIME/cache/bo7-crossarch-downloads" "$SIL_HOME/cache/bo7-crossarch-downloads"
  ln -s "$COLDWAR_TEST_RUNTIME/cache/gptk4" "$SIL_HOME/cache/gptk4"
  smoke() {
    local log="$SIL_HOME/logs/coldwar/latest.log"
    WINEDEBUG=-all,err+all,+loaddll run || { tail -15 "$log"; exit 1; }
    grep 'D3D12 queue and fence HRESULT=0x00000000' "$log"
    grep -im1 -F 'libcrossarchitecture.dll' "$log"
    if grep -iE 'libarm64ecfex[.]dll|could not start CrossArchitecture|Unhandled|assertion failed' "$log"; then exit 1; fi
    grep -F 'Cold War exit=0' "$log"
  }
  smoke
  grep 'FPS=60' "$SIL_HOME/logs/coldwar/latest.log"
  # Registry hives are persisted when the private Wine server exits.
  WINEPREFIX="$SIL_HOME/prefix-coldwar-crossarch" "$SIL_HOME/cache/coldwar-crossarch-engine/bin/wineserver" -w
  test -f "$SIL_HOME/prefix-coldwar-crossarch/system.reg"
  test ! -e "$SIL_HOME/prefix-coldwar-native"
  grep -F 'Wine ARM64 | GPTK 4 CrossArchitecture' "$SIL_HOME/logs/coldwar/latest.log"
  grep -F 'libcrossarchitecture.dll' "$SIL_HOME/prefix-coldwar-crossarch/system.reg"
  test ! -e "$SIL_HOME/cache/mw19-crossarch-engine"
  test ! -e "$SIL_HOME/prefix-mw19-crossarch"
  test ! -e "$SIL_HOME/engine"
  test ! -e "$SIL_HOME/prefix-steam"
  grep -F 'MTL4=1' "$SIL_HOME/logs/coldwar/latest.log"
  printf 'COLDWAR_CA_DRAWABLES=2\nCOLDWAR_METALFX=0\nCOLDWAR_D3DM_MTL4=0\n' >> "$SIL_HOME/settings.conf"
  smoke
  grep -F 'MTL4=0 | drawables=2 | MetalFX=0' "$SIL_HOME/logs/coldwar/latest.log"
  grep 'Cold War exit=0' "$SIL_HOME/logs/coldwar/previous.log"
  WINEPREFIX="$SIL_HOME/prefix-coldwar-crossarch" "$SIL_HOME/cache/coldwar-crossarch-engine/bin/wineserver" -w
  if [ "${COLDWAR_TEST_MANAGER:-0}" = 1 ]; then
    prefix="$SIL_HOME/prefix-coldwar-crossarch"
    server="$SIL_HOME/cache/coldwar-crossarch-engine/bin/wineserver"
    cleanup_manager() {
      /bin/bash "$kit/launch.sh" stop coldwar
      WINEPREFIX="$prefix" "$server" -w
      rm -rf "$tmp"
    }
    trap cleanup_manager EXIT
    first=$(cd -P "$game" && pwd -P)
    second="$tmp/Cold War #2"
    mkdir -p "$second/Data/data"
    cp "$game/BlackOpsColdWar.exe" "$second/"
    printf 'test\n' > "$second/Data/data/data.000"
    second=$(cd -P "$second" && pwd -P)
    COLDWAR_T9=1 smoke
    test "$(readlink "$prefix/drive_c/coldwar")" = "$first"
    test "$prefix/drive_c/T9Mod" -ef "$SIL_HOME/t9mod"
    export OWN_COLDWAR_DIR="$second"
    reject 'Quit T9 Mod Manager first'
    test "$(readlink "$prefix/drive_c/coldwar")" = "$first"
    COLDWAR_T9=1 smoke > "$tmp/reuse.log"
    grep -F 'Reusing T9 Mod Manager' "$tmp/reuse.log"
    test "$(readlink "$prefix/drive_c/coldwar")" = "$second"
    /bin/bash "$kit/launch.sh" stop coldwar
    WINEPREFIX="$prefix" "$server" -w
    trap 'rm -rf "$tmp"' EXIT
    smoke
    WINEPREFIX="$prefix" "$server" -w
    echo "T9 launch, opt-out guard, folder switch, Stop and game-only relaunch passed."
  fi
fi
echo "Cold War launcher checks passed."
