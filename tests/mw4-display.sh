#!/bin/bash
# Exercise only the MW4 mode choice and wait loop with a private fake helper.
set -euo pipefail
kit=${KIT:-$(cd "$(dirname "$0")/../kit" && pwd)}
home=$(mktemp -d)
trap 'rm -rf "$home"' EXIT
mkdir "$home/logs"
log="$home/logs/displaymode.log"
dm_bin="$home/displaymode"
unset DISPLAY_MODE STEAM_MW4_DISPLAY_MODE MW4_RES
sed -n '/^  local eff_display_mode=/,/^  # 5\./p
        /^  if \[ "\$target_res" != "none" \]; then$/,/^  # 7\./p' "$kit/mw4.sh" > "$home/display"
grep -q 'dm_pid=\$!' "$home/display"
if grep -Eq 'pkill|WINESERVER|python3|restore' "$home/display"; then exit 1; fi

cat > "$dm_bin" <<'SH'
#!/bin/bash
set -eu
cd "$(dirname "$0")"
if [ "$1" = plan ]; then
  test "$SIL_KEEP_UNSCALED" = 0
  echo "$2 $3" > planned
  case "$scenario" in
    unsupported) echo '1920 1080 60 none 3840 2160' ;;
    failed) echo '1920 1080 60 none 3840 2160'; exit 1 ;;
    *) echo "$2 $3 60 1x $2 $3" ;;
  esac
  exit 0
fi
if [ "$1" != info ]; then
  test "$SIL_KEEP_UNSCALED" = 0
  echo "$1 $2" > requested
  if [ "$scenario" = exited ]; then exit 0; fi
  for ((i=0; i<500; i++)); do
    if [ -f done ]; then exit 0; fi
    sleep 0.01
  done
  exit 1
fi
n=$(( $(<count) + 1 ))
echo "$n" > count
w=1920 h=1080 kind=1x rc=0
case "$scenario:$n" in
  switching:1) w=2560 h=1440 ;;
  switching:2) h=1440 ;;
  switching:3) w=2560 ;;
  switching:4) kind=hidpi ;;
  switching:5) rc=1 ;;
  custom:*) w=1600 h=900 ;;
  unavailable:*) w=19200 ;;
  exited:*) sleep 0.1 ;;
esac
printf 'game_width=1920\ngame_height=1080\ndesktop_kind=%s\ndesktop_width=%s\ndesktop_height=%s\n' "$kind" "$w" "$h"
exit "$rc"
SH
chmod +x "$dm_bin"

sleep() { command sleep 0.01; }
launch() {
  local cur_w=2560 cur_h=1440 gpu_tier=1 dm_pid=""
  local saved_res="${MW4_RES:-}"
  export scenario="$1"
  if [ "$scenario" = unsupported ]; then cur_w=1920; cur_h=1080; fi
  echo 0 > "$home/count"
  rm -f "$home/requested" "$home/done" "$home/planned"
  : > "$log"
  . "$home/display"
  : > "$home/done"
  if [ -n "$dm_pid" ]; then wait "$dm_pid"; fi
  test "$cfg_w $cfg_h" = "$2"
  test "${MW4_RES:-}" = "$saved_res"
  # A helper that exits immediately can disappear before the very first query.
  if [ "$scenario" = exited ]; then
    test "$(<"$home/count")" -le "$3"
  else
    test "$(<"$home/count")" -eq "$3"
  fi
  if [ "$scenario" = disabled ]; then
    test ! -f "$home/requested"
    test ! -f "$home/planned"
    test ! -s "$log"
  elif [ "$scenario" = unsupported ]; then
    test "$target_res" = none
    test "$(<"$home/planned")" = '2560 1440'
    test ! -f "$home/requested"
    grep -q '2560x1440 at 1x unavailable' "$log"
  elif [ -x "$dm_bin" ]; then
    test "$target_res" = "$2"
    test "$(<"$home/planned")" = "$2"
    test "$(<"$home/requested")" = "$2"
  fi
}

launch switching '1920 1080' 6
test ! -s "$log"
for res in '1600 900' '1600x900' '1600X900' ' 1600 × 900 '; do
  MW4_RES="$res" launch custom '1600 900' 1
done
test ! -s "$log"
echo 'PASS MW4 waits for matching dimensions and 1x from one successful desktop query'

for res in auto nonsense '1600' '1600 900 extra' '1600xx900' '0x900' '1600x0' '-1 900' '1600x32768' '999999999999999999999x900'; do
  MW4_RES="$res" launch automatic '1920 1080' 1
done
MW4_RES=auto STEAM_MW4_DISPLAY_MODE=0 launch disabled '2560 1440' 0
MW4_RES=bad DISPLAY_MODE=0 launch disabled '2560 1440' 0
MW4_RES=1600x900 DISPLAY_MODE=0 launch custom '1600 900' 1
echo 'PASS MW4 normalizes custom sizes and treats invalid overrides as Automatic'

MW4_RES=2560x1440 launch unsupported '1920 1080' 0
launch failed '1920 1080' 1
echo 'PASS MW4 skips unsupported sizes before preset creation and tolerates failed planning'

MW4_RES=none launch disabled '2560 1440' 0
DISPLAY_MODE=0 launch disabled '2560 1440' 0
STEAM_MW4_DISPLAY_MODE=0 launch disabled '2560 1440' 0
echo 'PASS MW4 skips display mode changes when disabled'

launch unavailable '1920 1080' 30
test "$(grep -c 'could not confirm 1920x1080 at 1x' "$log")" = 1
launch exited '1920 1080' 1
grep -q 'could not confirm' "$log"
dm_bin="$home/missing" launch missing '1920 1080' 0
grep -q 'could not confirm' "$log"
echo 'PASS MW4 logs unavailable display modes and stops polling for a missing or exited helper'
