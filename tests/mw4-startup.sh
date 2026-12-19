#!/bin/bash
# Only disposable sleep children and synthetic logs, no game or real prefix.
set -euo pipefail
kit=${KIT:-$(cd "$(dirname "$0")/../kit" && pwd)}
tmp=$(mktemp -d)
child=""
cleanup() {
  if [ -n "$child" ]; then
    kill -TERM "$child" 2>/dev/null || true
    wait "$child" 2>/dev/null || true
  fi
  rm -rf "$tmp"
}
trap cleanup EXIT
log="$tmp/session.log"
overflow="017c:err:virtual:virtual_setup_exception stack overflow 1520 bytes"
exception="118906.1:0180:err:seh:NtRaiseException Unhandled exception code c0000409 flags 1"
metal_line="[D3DMetal:LOG:717F] Starting Metal"
step() { echo "==> $*"; }
die() { echo "$*" >&2; exit 1; }
sed -n '/^mw4_startup_state() {/,/^mw4_launch() {/p' "$kit/mw4.sh" | sed '$d' > "$tmp/watch"
. "$tmp/watch"

printf '%s\n' "$overflow" "$metal_line" "$exception" > "$log"
test "$(mw4_startup_state "$log")" = metal
printf '%s\n' "$exception" 'Continuing' > "$log"
test -z "$(mw4_startup_state "$log")"
for line in "Loading D3DMetal.framework" "err:ole:unrelated error" "not a stack overflow" \
            "0180:err:seh:NtRaiseException Unhandled exception code c00004099"; do
  echo "$line" > "$log"
  test -z "$(mw4_startup_state "$log")"
done
echo 'PASS MW4 recognizes renderer output and ignores unrelated or superseded errors'

# Advance the launch clock without actually delaying the tests.
sleep() {
  if [ "$1" = 2 ]; then
    SECONDS=$((SECONDS+2))
    ticks=$((ticks+1))
    if [ "$mode" = logging ]; then echo "Loading $ticks" >> "$log"; fi
    if [ "$ticks" -gt 120 ]; then die 'watch did not finish'; fi
    if [ "$ticks" = "$ready" ]; then echo "$metal_line" >> "$log"; fi
  else
    command sleep 0.01
  fi
}
mw4_startup_window() {
  case "$mode" in
    game) echo game ;;
    window) return 1 ;;
    unavailable) return 2 ;;
    race) echo "$metal_line" >> "$log" ;;
    splash|triple|expanding|switching|otherload|logging|growing|second) echo "splash-42" ;;
    *) echo none ;;
  esac
}
mode=idle
for line in "$overflow" "$exception"; do
  echo "$line" > "$log"
  command sleep 30 &
  child=$!
  ticks=0 ready=0 rc=0
  mw4_wait_for_game "$child" "$log" 4 > "$tmp/progress" 2>"$tmp/err" || rc=$?
  test "$rc" = 75
  test "$ticks" -ge 7
  test "$ticks" -le 10
  ! kill -0 "$child" 2>/dev/null
  child=""
done
echo 'PASS MW4 confirms the exception and idle time before ending only its child'

ps() {
  case "$mode" in
    active) echo "$$ 0:00.$ticks" ;;
    unrelated) echo "1 0:00.00" ;;
    splash|second) echo "$$ 99.4 739352" ;;
    triple)
      # Recorded RSS at eight-second intervals during a stalled 1080p launch.
      local samples=(750272 750272 750316 750320 750320 750916 751268 752220)
      echo "$$ 297.8 ${samples[$(((ticks-75)/4))]:-752220}" ;;
    logging) echo "$$ 297.8 750320" ;;
    expanding) echo "$$ 297.8 $((750320+ticks*150))" ;;
    switching) echo "$$ $((99+200*(ticks/8%2))).4 739352" ;;
    otherload) echo "$$ 181.2 739352" ;;
    growing) echo "$$ 99.4 739$ticks" ;;
    *) command ps "$@" ;;
  esac
}
for mode in slow active unrelated recovered window unavailable race; do
  echo "$overflow" > "$log"
  ticks=0 ready=12
  if [ "$mode" = slow ]; then : > "$log"; ready=102; fi
  if [ "$mode" = recovered ]; then ready=4; fi
  command sleep 30 &
  child=$!
  mw4_watch_startup "$child" "$log" 4 > "$tmp/progress"
  kill -0 "$child"
  kill -TERM "$child"
  wait "$child" 2>/dev/null || true
  child=""
  case "$mode" in
    window|unavailable|race) grep -q 'If stuck' "$tmp/progress" ;;
    *) grep -q 'Initializing Direct3D 12 & Apple Metal 4' "$tmp/progress" ;;
  esac
  if [ "$mode" = slow ]; then grep -q 'Still waiting for MW4' "$tmp/progress"; fi
done
echo 'PASS MW4 protects slow launches, CPU activity, other processes, windows and races'

# A stack-overflow deadlock where helper threads keep ticking CPU must still
# recover on attempt 1 after 32 s of stagnant log, never on attempt 2 or game.
for fcase in stagnant_none stagnant_splash stagnant_second stagnant_game; do
  echo "$overflow" > "$log"
  ticks=0 ready=0 rc=0 attempt=1
  case "$fcase" in
    stagnant_none) mode=active ;;
    stagnant_splash) mode=active ;;
    stagnant_second) mode=active; attempt=2; ready=25 ;;
    stagnant_game) mode=active; ready=25 ;;
  esac
  command sleep 30 &
  child=$!
  if [ "$fcase" = stagnant_splash ]; then
    mw4_startup_window() { echo "splash-42"; }
  elif [ "$fcase" = stagnant_game ]; then
    mw4_startup_window() { echo "game"; }
  else
    mw4_startup_window() { echo "none"; }
  fi
  mw4_watch_startup "$child" "$log" 4 "$attempt" > "$tmp/progress" || rc=$?
  if [ "$fcase" = stagnant_none ] || [ "$fcase" = stagnant_splash ]; then
    test "$rc" = 75
    test "$ticks" -ge 17
    test "$ticks" -le 20
  else
    test "$rc" = 0
    kill -0 "$child"
    kill -TERM "$child"
  fi
  wait "$child" 2>/dev/null || true
  child=""
done
# Restore shared mw4_startup_window mock for subsequent tests.
mw4_startup_window() {
  case "$mode" in
    game) echo game ;;
    window) return 1 ;;
    unavailable) return 2 ;;
    race) echo "$metal_line" >> "$log" ;;
    splash|triple|expanding|switching|otherload|logging|growing|second) echo "splash-42" ;;
    *) echo none ;;
  esac
}
echo 'PASS MW4 recovers stagnant stack-overflow deadlocks with ticking helper threads on attempt 1 only'

# A disabled or unavailable overlay still leaves a usable keyboard hint.
(
  mode=slow
  for labels in disabled unavailable running; do
    : > "$log"
    ticks=0 ready=14
    MW4_DIALOGUE_KEYS=1 prompts_pid=""
    case "$labels" in
      disabled) MW4_DIALOGUE_KEYS=0 ;;
      running) prompts_pid=$$ ;;
    esac
    mw4_watch_startup "$$" "$log" 4 > "$tmp/progress"
    case "$labels" in
      disabled) grep -q 'MAYHEM dialogue keys are 3, 4, 5' "$tmp/progress" ;;
      unavailable) grep -q 'Labels unavailable.*3, 4, 5' "$tmp/progress" ;;
      running) ! grep -q 'MAYHEM' "$tmp/progress" ;;
    esac
    grep -q 'Initializing Direct3D' "$tmp/progress"
  done
)
echo 'PASS MW4 fallback key hint for disabled and unavailable dialogue labels'

# Quiet Wine with a visible game window should go to wait(), not keep
# scanning the log for the rest of the play session.
mode=game ticks=0 ready=0 rc=0
: > "$log"
command sleep 30 &
child=$!
# The very first Wine log entry can also be a crash long after the game
# opened. Simulate it at wait() and preserve the exit code without a retry.
wait() { echo "$exception" >> "$log"; return 42; }
mw4_wait_for_game "$child" "$log" 4 > "$tmp/progress" || rc=$?
unset -f wait
test "$rc" = 42
test "$ticks" -le 83
kill -0 "$child"
kill -TERM "$child"
wait "$child" 2>/dev/null || true
child=""
echo 'PASS MW4 stops polling a visible game without a Metal banner and never retries a later crash'

for mode in splash triple expanding switching otherload logging growing second; do
  : > "$log"
  ticks=0 ready=112 rc=0 attempt=1
  if [ "$mode" = second ]; then attempt=2; fi
  command sleep 30 &
  child=$!
  mw4_watch_startup "$child" "$log" 4 "$attempt" > "$tmp/progress" || rc=$?
  if [ "$mode" = splash ] || [ "$mode" = triple ]; then
    test "$rc" = 75
    test "$ticks" -ge 94
    if [ "$mode" = triple ]; then test "$ticks" -ge 102; fi
    grep -q 'stalled on the loading screen' "$tmp/progress"
  else
    test "$rc" = 0
    grep -q 'Initializing Direct3D' "$tmp/progress"
    kill -0 "$child"
    kill -TERM "$child"
  fi
  wait "$child" 2>/dev/null || true
  child=""
done
echo 'PASS MW4 splash recovery requires a sustained stall and never repeats'
mode=idle

for expected in 0 130 137 143 75 42; do
  echo "$exception" > "$log"
  code=$expected
  if [ "$expected" = 75 ]; then code=42; fi
  if [ "$expected" = 42 ]; then echo "$metal_line" >> "$log"; fi
  (exit "$code") &
  child=$!
  command sleep 0.05
  ticks=0 ready=0 rc=0
  mw4_wait_for_game "$child" "$log" 4 > "$tmp/progress" || rc=$?
  child=""
  test "$rc" = "$expected"
done
echo 'PASS MW4 never retries normal quit, Stop or post-render crashes'

# Run the real dispatch and error handling with the game replaced by a stub.
{
  echo 'step() { echo "$*"; }'
  echo 'die() { echo "$*"; exit 1; }'
  echo 'mw4_launch() {'
  echo '  echo "attempt $1"; local session_log=fixture.log rc=75'
  echo '  if [ "$1" = 2 ] && [ "$recover" = yes ]; then rc=0; fi'
  sed -n '/^  if \[ "\$rc" = 75 \]; then$/,/^}/p' "$kit/mw4.sh"
  sed -n '/^case "\${1:-}" in$/,$p' "$kit/mw4.sh"
} > "$tmp/dispatch"
for recover in yes no; do
  rc=0
  recover="$recover" /bin/bash "$tmp/dispatch" launch > "$tmp/result" || rc=$?
  test "$(grep -c '^attempt ' "$tmp/result")" = 2
  test "$(grep -c 'Retrying once' "$tmp/result")" = 1
  if [ "$recover" = yes ]; then test "$rc" = 0; else test "$rc" = 1; fi
done
{
  echo 'cleanup_mw4() { echo restored; }'
  sed -n '/^  trap cleanup_mw4 EXIT$/,+2p' "$kit/mw4.sh"
  echo 'kill -TERM "$$"'
  echo 'echo continued'
} > "$tmp/stop"
rc=0
/bin/bash "$tmp/stop" > "$tmp/result" || rc=$?
test "$rc" = 143
test "$(cat "$tmp/result")" = restored
echo 'PASS MW4 retries once at most and cleans up once on Stop'

# Bash 3.2 drops locals on EXIT. Use the launcher's actual cleanup code, with
# dummy paths and an inert server, to catch lost state after a signal or error.
{
  echo 'set -u'
  echo 'mw4_clear_locks() { echo restored; }'
  echo 'WINESERVER=/usr/bin/true'
  echo 'fixture() {'
  sed -n '/^  dm_pid="" wine_pid=/,/^  trap .* TERM$/p' "$kit/mw4.sh" |
    sed 's|^  gpctl=.*|  gpctl=/nonexistent|'
  echo '  dm_bin=/nonexistent; mw4_dir=/nonexistent; sp26_dir=/nonexistent'
  echo '  if [ "$1" = stop ]; then kill -TERM "$$"; else exit 7; fi'
  echo '  echo continued'
  echo '}'
  echo 'fixture "$1"'
} > "$tmp/cleanup"
for reason in stop error; do
  rc=0
  /bin/bash "$tmp/cleanup" "$reason" > "$tmp/result" || rc=$?
  if [ "$reason" = stop ]; then test "$rc" = 143; else test "$rc" = 7; fi
  test "$(cat "$tmp/result")" = restored
done
echo 'PASS MW4 cleanup retains launcher state after EXIT on Stop or errors'

# Trailing blank lines must not hide a fault, and CrossArch ThreadContextRegisterState
# rc=134 aborts before Metal must trigger a single retry (never after Metal).
printf '%s\n\n   \n' "$exception" > "$log"
[[ "$(mw4_startup_state "$log")" == fault:1 ]]
printf 'assertion failed: ThreadContextRegisterState.cpp:395\n\n' > "$log"
[[ "$(mw4_startup_state "$log")" == abort:1 ]]
(exit 134) &
child=$!
command sleep 0.05
ticks=0 ready=0 rc=0
mw4_wait_for_game "$child" "$log" 4 > "$tmp/progress" || rc=$?
child=""
test "$rc" = 75
printf '%s\nassertion failed: ThreadContextRegisterState.cpp:395\n' "$metal_line" > "$log"
test "$(mw4_startup_state "$log")" = metal
(exit 134) &
child=$!
command sleep 0.05
ticks=0 ready=0 rc=0
mw4_wait_for_game "$child" "$log" 4 > "$tmp/progress" || rc=$?
child=""
test "$rc" = 134
echo 'PASS MW4 sticky blank-line fault and pre-Metal CrossArch rc=134 retry'
