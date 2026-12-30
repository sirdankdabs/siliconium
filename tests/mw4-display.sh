#!/bin/bash
# Exercise only the MW4 mode choice, 4-tier caps, notched Retina planning, and wait loop with a private fake helper.
set -euo pipefail
kit=${KIT:-$(cd "$(dirname "$0")/../kit" && pwd)}
home=$(mktemp -d)
trap 'rm -rf "$home"' EXIT
mkdir "$home/logs"
log="$home/logs/displaymode.log"
dm_bin="$home/displaymode"
unset DISPLAY_MODE MW4_DISPLAY_MODE STEAM_MW4_DISPLAY_MODE MW4_RES
sed -n '/^  local eff_display_mode=/,/^  # 5\./p
        /^  if \[ "\$target_res" != "none" \]; then$/,/^  # 7\./p' "$kit/mw4.sh" > "$home/display"
grep -q 'dm_pid=\$!' "$home/display"
grep -q 'dm_switched=1' "$home/display"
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
    notched_none) echo '1512 982 120 none 3024 1964' ;;
    notched_1x) echo '1512 982 120 1x 1512 982' ;;
    mbp16_hidpi)
      case "$2x$3" in
        1920x1200|2560x1600|3456x2234) echo "$2 $3 120 1x $2 $3" ;;
        *) echo '1728 1117 120 none 3456 2234' ;;
      esac
      ;;
    mbp16_t1_1728)
      case "$2x$3" in
        1728x1117|1496x967|3456x2234) echo "$2 $3 120 1x $2 $3" ;;
        *) echo '1496 967 120 none 2992 1934' ;;
      esac
      ;;
    mbp14_hidpi)
      case "$2x$3" in
        1800x1169|2048x1330|3024x1964) echo "$2 $3 120 1x $2 $3" ;;
        *) echo '1512 982 120 none 3024 1964' ;;
      esac
      ;;
    mbp14_stock)
      case "$2x$3" in
        1800x1169|1512x982|3024x1964) echo "$2 $3 120 1x $2 $3" ;;
        *) echo '1512 982 120 none 3024 1964' ;;
      esac
      ;;
    studio5k_no4k)
      case "$2x$3" in
        2560x1440) echo "$2 $3 60 1x $2 $3" ;;
        *) echo '2560 1440 60 none 5120 2880' ;;
      esac
      ;;
    ultrawide21_9)
      case "$2x$3" in
        1920x804|1920x1200|2560x1072|2560x1600|3440x1440) echo "$2 $3 120 1x $2 $3" ;;
        *) echo '3440 1440 120 none 3440 1440' ;;
      esac
      ;;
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
  tier2:*) w=2560 h=1440 ;;
  tier4:*) w=3840 h=2160 ;;
  mbp16_hidpi:*) w="${TEST_EXPECT_W:-2560}" h="${TEST_EXPECT_H:-1600}" ;;
  mbp16_t1_1728:*) w="${TEST_EXPECT_W:-1728}" h="${TEST_EXPECT_H:-1117}" ;;
  mbp14_hidpi:*) w="${TEST_EXPECT_W:-2048}" h="${TEST_EXPECT_H:-1330}" ;;
  mbp14_stock:*) w="${TEST_EXPECT_W:-1800}" h="${TEST_EXPECT_H:-1169}" ;;
  studio5k_no4k:*) w="${TEST_EXPECT_W:-2560}" h="${TEST_EXPECT_H:-1440}" ;;
  ultrawide21_9:*) w="${TEST_EXPECT_W:-1920}" h="${TEST_EXPECT_H:-804}" ;;
  notched_1x:*) w=1512 h=982 ;;
  unavailable:*) w=19200 ;;
  exited:*) sleep 0.1 ;;
esac
printf 'game_width=1920\ngame_height=1080\ndesktop_kind=%s\ndesktop_width=%s\ndesktop_height=%s\n' "$kind" "$w" "$h"
exit "$rc"
SH
chmod +x "$dm_bin"

sleep() { command sleep 0.01; }
launch() {
  local cur_w="${TEST_CUR_W:-2560}" cur_h="${TEST_CUR_H:-1440}" cur_hz="${TEST_CUR_HZ:-60}"
  local cur_pix_w="${TEST_CUR_PIX_W:-$cur_w}" cur_pix_h="${TEST_CUR_PIX_H:-$cur_h}" cur_kind="${TEST_CUR_KIND:-1x}"
  local gpu_tier="${TEST_GPU_TIER:-1}" dm_pid="" dm_switched=0
  local saved_res="${MW4_RES:-}"
  export scenario="$1"
  if [ "$scenario" = unsupported ]; then cur_w=1920; cur_h=1080; cur_pix_w=1920; cur_pix_h=1080; fi
  if [ "$scenario" = notched_none ] || [ "$scenario" = notched_1x ]; then cur_w=1512; cur_h=982; cur_pix_w=3024; cur_pix_h=1964; cur_kind=hidpi; cur_hz=120; fi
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
  if [ "$scenario" = disabled ] || [ "$scenario" = native ]; then
    test "$dm_switched" = 0
    test "$target_res" = none
    test ! -f "$home/requested"
    test ! -f "$home/planned"
    test ! -s "$log"
  elif [ "$scenario" = unsupported ]; then
    test "$dm_switched" = 0
    test "$target_res" = none
    test "$(<"$home/planned")" = '2560 1440'
    test ! -f "$home/requested"
    grep -q '2560x1440 at 1x unavailable' "$log"
  elif [ "$scenario" = notched_none ]; then
    test "$dm_switched" = 0
    test "$target_res" = none
    test "$cfg_hz" = 120
    test ! -f "$home/requested"
    grep -q 'unavailable\. Keeping the 1512x982 desktop' "$log"
  elif [ "$scenario" = notched_1x ]; then
    test "$dm_switched" = 1
    test "$target_res" = '1512 982'
    test "$cfg_hz" = 120
    test "$(<"$home/requested")" = '1512 982'
  elif [ -x "$dm_bin" ]; then
    test "$dm_switched" = 1
    test "$target_res" = "$2"
    test "$(<"$home/planned")" = "$2"
    test "$(<"$home/requested")" = "$2"
  else
    test "$dm_switched" = 0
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
MW4_RES=auto MW4_DISPLAY_MODE=0 launch disabled '2560 1440' 0
MW4_RES=bad DISPLAY_MODE=0 launch disabled '2560 1440' 0
MW4_RES=1600x900 DISPLAY_MODE=0 launch custom '1600 900' 1
echo 'PASS MW4 normalizes custom sizes, honors MW4_DISPLAY_MODE, and treats invalid overrides as Automatic'

# 4-tier GPU resolution caps on a 5K desktop (T1->1080p, T2->1440p, T3/T4->4K 3840x2160).
TEST_CUR_W=5120 TEST_CUR_H=2880 TEST_GPU_TIER=1 launch automatic '1920 1080' 1
TEST_CUR_W=5120 TEST_CUR_H=2880 TEST_GPU_TIER=2 launch tier2 '2560 1440' 1
TEST_CUR_W=5120 TEST_CUR_H=2880 TEST_GPU_TIER=3 launch tier4 '3840 2160' 1
TEST_CUR_W=5120 TEST_CUR_H=2880 TEST_GPU_TIER=4 launch tier4 '3840 2160' 1
echo 'PASS MW4 4-tier automatic resolution caps (T1 1080p, T2 1440p, T3/T4 4K)'

# HiDPI physical-pixel planning: 4K monitor at "Looks like 1080p" (cur=1920x1080, pix=3840x2160, hidpi)
# must NOT collapse Tier 2 (M4/M5 Pro) to 1080p or Tier 3-4 (Max/Ultra) to 1080p!
TEST_CUR_W=1920 TEST_CUR_H=1080 TEST_CUR_PIX_W=3840 TEST_CUR_PIX_H=2160 TEST_CUR_KIND=hidpi TEST_GPU_TIER=1 launch automatic '1920 1080' 1
TEST_CUR_W=1920 TEST_CUR_H=1080 TEST_CUR_PIX_W=3840 TEST_CUR_PIX_H=2160 TEST_CUR_KIND=hidpi TEST_GPU_TIER=2 launch tier2 '2560 1440' 1
TEST_CUR_W=1920 TEST_CUR_H=1080 TEST_CUR_PIX_W=3840 TEST_CUR_PIX_H=2160 TEST_CUR_KIND=hidpi TEST_GPU_TIER=3 launch tier4 '3840 2160' 1
TEST_CUR_W=1920 TEST_CUR_H=1080 TEST_CUR_PIX_W=3840 TEST_CUR_PIX_H=2160 TEST_CUR_KIND=hidpi TEST_GPU_TIER=4 launch tier4 '3840 2160' 1
# 16" Retina MBP (cur=1728x1117, pix=3456x2234, hidpi): T1->1920x1200, T2->2560x1600, T3->3456x2234.
TEST_CUR_W=1728 TEST_CUR_H=1117 TEST_CUR_PIX_W=3456 TEST_CUR_PIX_H=2234 TEST_CUR_KIND=hidpi TEST_GPU_TIER=1 TEST_EXPECT_W=1920 TEST_EXPECT_H=1200 launch mbp16_hidpi '1920 1200' 1
TEST_CUR_W=1728 TEST_CUR_H=1117 TEST_CUR_PIX_W=3456 TEST_CUR_PIX_H=2234 TEST_CUR_KIND=hidpi TEST_GPU_TIER=2 TEST_EXPECT_W=2560 TEST_EXPECT_H=1600 launch mbp16_hidpi '2560 1600' 1
TEST_CUR_W=1728 TEST_CUR_H=1117 TEST_CUR_PIX_W=3456 TEST_CUR_PIX_H=2234 TEST_CUR_KIND=hidpi TEST_GPU_TIER=3 TEST_EXPECT_W=3456 TEST_EXPECT_H=2234 launch mbp16_hidpi '3456 2234' 1
# 14" Retina MBP (cur=1512x982, pix=3024x1964, hidpi): T2 probes crisp 2048x1330 instead of collapsing to 1x 1512x982!
TEST_CUR_W=1512 TEST_CUR_H=982 TEST_CUR_PIX_W=3024 TEST_CUR_PIX_H=1964 TEST_CUR_KIND=hidpi TEST_GPU_TIER=2 TEST_EXPECT_W=2048 TEST_EXPECT_H=1330 launch mbp14_hidpi '2048 1330' 1
# Explicit MW4_RES="3840 2160" is NEVER clamped even on Tier 1 or Tier 2.
MW4_RES="3840 2160" TEST_CUR_W=1920 TEST_CUR_H=1080 TEST_CUR_PIX_W=3840 TEST_CUR_PIX_H=2160 TEST_CUR_KIND=hidpi TEST_GPU_TIER=1 launch tier4 '3840 2160' 1
MW4_RES="3840 2160" TEST_CUR_W=1920 TEST_CUR_H=1080 TEST_CUR_PIX_W=3840 TEST_CUR_PIX_H=2160 TEST_CUR_KIND=hidpi TEST_GPU_TIER=2 launch tier4 '3840 2160' 1
# Native Retina / HiDPI (MW4_RES=native and MW4_RETINA_MODE=1): skips 1x downswitch and uses full physical pixels.
MW4_RES=native TEST_CUR_W=1512 TEST_CUR_H=982 TEST_CUR_PIX_W=3024 TEST_CUR_PIX_H=1964 TEST_CUR_KIND=hidpi TEST_GPU_TIER=2 launch native '3024 1964' 0
MW4_RETINA_MODE=1 TEST_CUR_W=1920 TEST_CUR_H=1080 TEST_CUR_PIX_W=3840 TEST_CUR_PIX_H=2160 TEST_CUR_KIND=hidpi TEST_GPU_TIER=2 launch native '3840 2160' 0
# Wave 2 MW4_RES=auto & native edge cases:
# 1) 21:9 ultrawide (3440x1440): exact aspect ${cap_w}x${scaled_h} tried BEFORE 1920x1200 / 2560x1600 (zero distortion).
TEST_CUR_W=3440 TEST_CUR_H=1440 TEST_CUR_PIX_W=3440 TEST_CUR_PIX_H=1440 TEST_CUR_KIND=1x TEST_GPU_TIER=1 TEST_EXPECT_W=1920 TEST_EXPECT_H=804 launch ultrawide21_9 '1920 804' 1
TEST_CUR_W=3440 TEST_CUR_H=1440 TEST_CUR_PIX_W=3440 TEST_CUR_PIX_H=1440 TEST_CUR_KIND=1x TEST_GPU_TIER=2 TEST_EXPECT_W=2560 TEST_EXPECT_H=1072 launch ultrawide21_9 '2560 1072' 1
# 2) Stock 14" Retina MBP on Tier 2 without 2048..2560 1x modes: selects 1800x1169 instead of overshooting to 3024x1964.
TEST_CUR_W=1512 TEST_CUR_H=982 TEST_CUR_PIX_W=3024 TEST_CUR_PIX_H=1964 TEST_CUR_KIND=hidpi TEST_GPU_TIER=2 TEST_EXPECT_W=1800 TEST_EXPECT_H=1169 launch mbp14_stock '1800 1169' 1
# 3) 16" Retina MBP scaled 1496x967 (2992x1934) on Tier 1: hits native half-res 1728x1117 instead of dropping to 1496x967.
TEST_CUR_W=1496 TEST_CUR_H=967 TEST_CUR_PIX_W=2992 TEST_CUR_PIX_H=1934 TEST_CUR_KIND=hidpi-scaled TEST_GPU_TIER=1 TEST_EXPECT_W=1728 TEST_EXPECT_H=1117 launch mbp16_t1_1728 '1728 1117' 1
# 4) 5K Studio Display (5120x2880) lacking 1x 3840x2160 on Tier 3: falls back to 1x 2560x1440 instead of stalling in 5K HiDPI.
TEST_CUR_W=2560 TEST_CUR_H=1440 TEST_CUR_PIX_W=5120 TEST_CUR_PIX_H=2880 TEST_CUR_KIND=hidpi TEST_GPU_TIER=3 TEST_EXPECT_W=2560 TEST_EXPECT_H=1440 launch studio5k_no4k '2560 1440' 1
# 5) Scaled HiDPI desktops where base_w <= cap_w: populate real 1x fallbacks instead of failing plan on virtual backing size.
TEST_CUR_W=1496 TEST_CUR_H=967 TEST_CUR_PIX_W=2992 TEST_CUR_PIX_H=1934 TEST_CUR_KIND=hidpi-scaled TEST_GPU_TIER=3 TEST_EXPECT_W=3456 TEST_EXPECT_H=2234 launch mbp16_t1_1728 '3456 2234' 1
TEST_CUR_W=1147 TEST_CUR_H=745 TEST_CUR_PIX_W=2294 TEST_CUR_PIX_H=1490 TEST_CUR_KIND=hidpi-scaled TEST_GPU_TIER=2 TEST_EXPECT_W=1800 TEST_EXPECT_H=1169 launch mbp14_stock '1800 1169' 1
# 6) MW4_RES=native on hidpi-scaled desktop exceeding 4K (4608x2592 -> 3840x2160 cap; true 2x 5K hidpi stays 5120x2880).
MW4_RES=native TEST_CUR_W=2304 TEST_CUR_H=1296 TEST_CUR_PIX_W=4608 TEST_CUR_PIX_H=2592 TEST_CUR_KIND=hidpi-scaled TEST_GPU_TIER=3 launch native '3840 2160' 0
MW4_RES=native TEST_CUR_W=2560 TEST_CUR_H=1440 TEST_CUR_PIX_W=5120 TEST_CUR_PIX_H=2880 TEST_CUR_KIND=hidpi TEST_GPU_TIER=4 launch native '5120 2880' 0
echo 'PASS MW4 HiDPI physical-pixel planning (4K/5K/21:9/14"/16" MBP, scaled base_w<=cap_w fallbacks), unclamped explicit 4K, and MW4_RES=native / MW4_RETINA_MODE=1'

# Notched Retina MacBook Pro displaymode plan adoption (1x adopted vs none keeps native desktop).
MW4_RES=1920x1080 launch notched_1x '1512 982' 1
MW4_RES=1920x1080 launch notched_none '1512 982' 0
echo 'PASS MW4 adopts notched Retina displaymode plan_w/plan_h/plan_hz and keeps native desktop when 1x unavailable'

MW4_RES=2560x1440 launch unsupported '1920 1080' 0
launch failed '1920 1080' 1
echo 'PASS MW4 skips unsupported sizes before preset creation and tolerates failed planning'

MW4_RES=none launch disabled '2560 1440' 0
DISPLAY_MODE=0 launch disabled '2560 1440' 0
MW4_DISPLAY_MODE=0 launch disabled '2560 1440' 0
STEAM_MW4_DISPLAY_MODE=0 launch disabled '2560 1440' 0
echo 'PASS MW4 skips display mode changes when disabled and keeps dm_switched=0'

launch unavailable '1920 1080' 30
test "$(grep -c 'could not confirm 1920x1080 at 1x' "$log")" = 1
launch exited '1920 1080' 1
grep -q 'could not confirm' "$log"
dm_bin="$home/missing" launch missing '1920 1080' 0
grep -q 'could not confirm' "$log"
echo 'PASS MW4 logs unavailable display modes and stops polling for a missing or exited helper'

# Verify MW4_RES Auto re-sync (explicit -> Automatic re-syncs planned size & unlinks .sil-mw4-res-v1;
# subsequent Automatic launches preserve in-game edits) and primary Monitor@0;2059;35888 sync.
sed -n '/^# MW4_TUNE_PERL_BEGIN$/,/^# MW4_TUNE_PERL_END$/p' "$kit/mw4.sh" > "$home/tune.pl"
test -s "$home/tune.pl"
pfx="$home/res-sync-pfx"
players="$pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
mkdir -p "$players"
MW4_RES="2560 1440" /usr/bin/perl "$home/tune.pl" "$pfx" 2560 1440 16 16 8 1 1 1 1 auto 1 160
cfg="$players/s.1.0.cod26.txt"
grep -q '^Resolution@0;56178;35888 = 2560x1440$' "$cfg"
grep -q '^WindowWidth@0;64387;12850 = 2560$' "$cfg"
grep -q '^WindowHeight@0;64387;17138 = 1440$' "$cfg"
test -f "$pfx/.sil-mw4-res-v1"
# Revert MW4_RES to Automatic ("") with planned 1920x1080 -> must re-sync back to 1920x1080 and remove stamp.
MW4_RES="" /usr/bin/perl "$home/tune.pl" "$pfx" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -q '^Resolution@0;56178;35888 = 1920x1080$' "$cfg"
grep -q '^WindowWidth@0;64387;12850 = 1920$' "$cfg"
grep -q '^WindowHeight@0;64387;17138 = 1080$' "$cfg"
grep -q '^WindowMaximized@0;57752;48403 = false$' "$cfg"
test ! -e "$pfx/.sil-mw4-res-v1"
# Subsequent Automatic launch must preserve player's manual in-game Resolution edit.
sed -i '' 's/^Resolution@0;56178;35888 = 1920x1080$/Resolution@0;56178;35888 = 1600x900/' "$cfg"
MW4_RES="" /usr/bin/perl "$home/tune.pl" "$pfx" 1920 1080 16 16 8 1 1 1 1 auto 1 160
grep -q '^Resolution@0;56178;35888 = 1600x900$' "$cfg"
# Switching to MW4_RES=native syncs physical Retina dimensions and stamps native:WxH; reverting restores Automatic.
MW4_RES=native /usr/bin/perl "$home/tune.pl" "$pfx" 3024 1964 24 20 10 2 4 1 1 auto 1 320
grep -q '^Resolution@0;56178;35888 = 3024x1964$' "$cfg"
grep -q '^WindowWidth@0;64387;12850 = 3024$' "$cfg"
grep -q '^WindowHeight@0;64387;17138 = 1964$' "$cfg"
grep -qx 'native:3024x1964' "$pfx/.sil-mw4-res-v1"
MW4_RES="" /usr/bin/perl "$home/tune.pl" "$pfx" 2560 1600 24 20 10 2 4 1 1 auto 1 320
grep -q '^Resolution@0;56178;35888 = 2560x1600$' "$cfg"
test ! -e "$pfx/.sil-mw4-res-v1"
echo 'PASS MW4_RES Automatic/native re-sync restores planned resolution once on revert and preserves later in-game edits'

sed -n '/^mw4_sync_primary_monitor() {/,/^}$/p' "$kit/mw4.sh" > "$home/mon.sh"
test -s "$home/mon.sh"
. "$home/mon.sh"
mon_dm="$home/mon-dm"
cat > "$mon_dm" <<'SH'
#!/bin/sh
if [ "$1" = name ]; then
  printf '%s\n' "${TEST_MON_NAME:-}"
fi
SH
chmod +x "$mon_dm"
printf '1\r\n\r\nMonitor@0;2059;35888 = Built-in Retina Display // Monitor name\r\nResolution@0;56178;35888 = 1920x1080\r\n' > "$cfg"
# Opt-outs leave Monitor untouched
SIL_SYNC_PRIMARY_MONITOR=0 SIL_DISPLAYMODE_BIN="$mon_dm" TEST_MON_NAME="XB273K V6" mw4_sync_primary_monitor "$pfx"
grep -q 'Monitor@0;2059;35888 = Built-in Retina Display // Monitor name' "$cfg"
MW4_SYNC_PRIMARY_MONITOR=0 SIL_DISPLAYMODE_BIN="$mon_dm" TEST_MON_NAME="XB273K V6" mw4_sync_primary_monitor "$pfx"
grep -q 'Monitor@0;2059;35888 = Built-in Retina Display // Monitor name' "$cfg"
# Empty or unsafe names leave Monitor untouched
SIL_DISPLAYMODE_BIN="$mon_dm" TEST_MON_NAME="" mw4_sync_primary_monitor "$pfx"
SIL_DISPLAYMODE_BIN="$mon_dm" TEST_MON_NAME='Bad"Name' mw4_sync_primary_monitor "$pfx"
grep -q 'Monitor@0;2059;35888 = Built-in Retina Display // Monitor name' "$cfg"
# Valid primary display name syncs unquoted Monitor@0;2059;35888 while preserving CRLF & comment
SIL_DISPLAYMODE_BIN="$mon_dm" TEST_MON_NAME="XB273K V6" mw4_sync_primary_monitor "$pfx"
/usr/bin/perl -e '
  open my $fh, "<:raw", $ARGV[0] or die $!;
  local $/; my $s = <$fh>;
  die "Monitor mismatch: $s" unless $s eq "1\r\n\r\nMonitor\@0;2059;35888 = XB273K V6 // Monitor name\r\nResolution\@0;56178;35888 = 1920x1080\r\n";
' "$cfg"
# Symlink safety: never writes through symlinked config
outside_mon="$home/outside-mon.txt"
printf 'Monitor@0;2059;35888 = KeepMe\n' > "$outside_mon"
ln -sf "$outside_mon" "$players/s.1.0.cod26.txt0"
SIL_DISPLAYMODE_BIN="$mon_dm" TEST_MON_NAME="XB273K V6" mw4_sync_primary_monitor "$pfx"
grep -qx 'Monitor@0;2059;35888 = KeepMe' "$outside_mon"
echo 'PASS MW4 primary Monitor@0;2059;35888 sync updates unquoted display name safely with CRLF, opt-out, and symlink guards'
