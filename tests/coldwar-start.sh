#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
. "${KIT:-$root/kit}/tools/coldwar-start.sh"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
marker="$dir/BlackOpsColdWar.start"
echo original > "$dir/config.ini"
coldwar_keep_settings "$dir"
: > "$marker"
COLDWAR_KEEP_SETTINGS=0 coldwar_keep_settings "$dir"
test -f "$marker"
exec 9< "$marker"
coldwar_keep_settings "$dir"
test -f "$marker"
exec 9<&-
coldwar_keep_settings "$dir"
test ! -e "$marker"
echo preserve > "$marker"
coldwar_keep_settings "$dir"
test "$(cat "$marker")" = preserve
mv "$marker" "$dir/data"
: > "$dir/empty"
ln -s "$dir/empty" "$marker"
coldwar_keep_settings "$dir"
test -L "$marker"
test "$(cat "$dir/config.ini")" = original
for cmd in 'C:\coldwar\BlackOpsColdWar.exe ' 'BlackOpsColdWar.exe' '/tmp/Other Folder/BLACKOPSCOLDWAR.EXE'; do
  printf '%s\n' "$cmd" | coldwar_process_list
done
if printf '%s\n' 'C:\coldwar\BlackOpsColdWarCrashHandler.exe' 'otherBlackOpsColdWar.exe' 'T9ModManager.exe' | coldwar_process_list; then exit 1; fi
printf 'Image Name     PID\r\n  T9MODMANAGER.EXE\t 222 Console\r\n' | coldwar_t9_list
if printf '%s\n' 'OtherT9ModManager.exe 10' 'T9ModManager.exe.old 12' | coldwar_t9_list; then exit 1; fi
echo "Cold War exit=29" > "$dir/latest.log"
coldwar_exit_reason 29 "$dir/latest.log" | grep -q 'code 29'
echo "wine: Unhandled illegal instruction at address 1" >> "$dir/latest.log"
coldwar_exit_reason 29 "$dir/latest.log" | grep -q '0xC000001D'
coldwar_exit_reason 99 "$dir/latest.log" | grep -q 'code 99'
echo "could not start CrossArchitecture" > "$dir/latest.log"
coldwar_exit_reason 1 "$dir/latest.log" | grep -q 'GPTK 4 import'
echo "2026-12-26T21:19:42 Cold War Steam applaunch timed out waiting for BlackOpsColdWar.exe" > "$dir/latest.log"
coldwar_exit_reason 67 "$dir/latest.log" | grep -q 'Steam did not start BlackOpsColdWar.exe'
echo "2026-12-26T21:19:42 Cold War Steam applaunch timed out waiting for user confirmation in Steam (EULA/ShowInterstitials)" > "$dir/latest.log"
coldwar_exit_reason 67 "$dir/latest.log" | grep -q 'EULA'
echo "2026-12-26T21:19:42 Cold War Steam applaunch failed: LaunchApp failed with AppError_29" > "$dir/latest.log"
coldwar_exit_reason 67 "$dir/latest.log" | grep -q 'free disk space'
echo "Cold War recovery and process checks passed."
