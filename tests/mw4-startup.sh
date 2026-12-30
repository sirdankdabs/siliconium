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
sed -n '/^mw4_clear_locks() {/,/^}$/p' "$kit/mw4.sh" > "$tmp/locks.sh"
sed -n '/^mw4_startup_state() {/,/^mw4_launch() {/p' "$kit/mw4.sh" | sed '$d' > "$tmp/watch"
. "$tmp/locks.sh"
. "$tmp/watch"

# Verify mw4_clear_locks clears 4-byte __sp26-cod and __cod while ignoring symlinks and non-4-byte files.
mkdir -p "$tmp/lockdir"
printf '1234' > "$tmp/lockdir/__sp26-cod"
printf '1234' > "$tmp/lockdir/__cod"
printf '12345' > "$tmp/lockdir/keep-5b"
mkdir -p "$tmp/lockdir-keep"
printf '1234' > "$tmp/lockdir-keep/outside"
ln -s "$tmp/lockdir-keep/outside" "$tmp/lockdir-keep/__sp26-cod"
mw4_clear_locks "$tmp/lockdir" "$tmp/lockdir-keep"
test ! -e "$tmp/lockdir/__sp26-cod"
test ! -e "$tmp/lockdir/__cod"
test -f "$tmp/lockdir/keep-5b"
test -L "$tmp/lockdir-keep/__sp26-cod"
test -f "$tmp/lockdir-keep/outside"
echo 'PASS MW4 lock cleanup removes 4-byte __sp26-cod and __cod while preserving symlinks'

# Verify mw4_startup_window strips DYLD_INSERT_LIBRARIES and Metal HUD env before spawning helper.
cat > "$tmp/fake-win-helper" <<'SH'
#!/bin/sh
printf 'dyld=%s cache=%s hud=%s\n' "${DYLD_INSERT_LIBRARIES-<unset>}" "${DIRHELPER_USER_DIR_SUFFIX-<unset>}" "${MTL_HUD_ENABLED-<unset>}"
SH
chmod +x "$tmp/fake-win-helper"
win_env=$(DYLD_INSERT_LIBRARIES=/tmp/bad.dylib DIRHELPER_USER_DIR_SUFFIX=x MTL_HUD_ENABLED=1 \
  SIL_STARTUP_WINDOW_BIN="$tmp/fake-win-helper" mw4_startup_window 1234)
test "$win_env" = "dyld=<unset> cache=<unset> hud=<unset>"
echo 'PASS MW4 startup window helper strips DYLD_INSERT_LIBRARIES and Metal env'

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
# Fast startup ticks (0.2s x 10) advance fast_ticks_seen; 2s ticks advance SECONDS & ticks.
fast_ticks_seen=0
sleep() {
  if [ "$1" = 2 ]; then
    SECONDS=$((SECONDS+2))
    ticks=$((ticks+1))
    if [ "$mode" = logging ]; then echo "Loading $ticks" >> "$log"; fi
    if [ "$ticks" -gt 120 ]; then die 'watch did not finish'; fi
    if [ "$ticks" = "$ready" ]; then echo "$metal_line" >> "$log"; fi
  else
    fast_ticks_seen=$((fast_ticks_seen+1))
    command sleep 0.005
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
  ticks=0 fast_ticks_seen=0 ready=0 rc=0
  mw4_wait_for_game "$child" "$log" 4 > "$tmp/progress" 2>"$tmp/err" || rc=$?
  test "$rc" = 75
  test "$fast_ticks_seen" -ge 10
  test "$ticks" -ge 6
  test "$ticks" -le 10
  ! kill -0 "$child" 2>/dev/null
  child=""
done
echo 'PASS MW4 uses fast 0.2s initial ticks and confirms exception + idle time before ending only its child'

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
  ticks=0 fast_ticks_seen=0 ready=12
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
  ticks=0 fast_ticks_seen=0 ready=0 rc=0 attempt=1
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
    test "$ticks" -ge 16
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
    ticks=0 fast_ticks_seen=0 ready=14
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
mode=game ticks=0 fast_ticks_seen=0 ready=0 rc=0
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
  ticks=0 fast_ticks_seen=0 ready=112 rc=0 attempt=1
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
  ticks=0 fast_ticks_seen=0 ready=0 rc=0
  mw4_wait_for_game "$child" "$log" 4 > "$tmp/progress" || rc=$?
  child=""
  test "$rc" = "$expected"
done
echo 'PASS MW4 never retries normal quit, Stop or post-render crashes'

# Run the real in-loop retry and error handling block with inert mocks to verify:
# - retries at most once (attempt 1 -> attempt 2)
# - keeps displaymode held across retry (cleanup_mw4 runs ONLY ONCE at the end — zero double-flicker)
# - restarts wineserver and Randgrid with clean WINEDLLOVERRIDES on retry
{
  cat <<'HDR'
set -uo pipefail
step() { echo "==> $*"; }
die() { echo "ERROR: $*" >&2; exit 1; }
sleep() { :; }
mw4_reap_crash_handlers() { echo "reap"; }
mw4_stop_wineserver() { echo "stop_ws"; }
mw4_clear_locks() { echo "clear_locks"; }
mw4_start_wineserver() { echo "start_ws"; }
mw4_start_randgrid() { echo "start_rg:$WINEDLLOVERRIDES"; }
mw4_summarize_crash() { :; }
cleanup_mw4() { echo "cleanup_once"; }
mw4_wait_for_game() {
  echo "wait attempt=$4"
  if [ "$4" = 2 ] && [ "$recover" = yes ]; then return 0; fi
  return 75
}
mw4_launch() {
  local mw4_logs="$TMPDIR_TEST/logs" mw4_log="$TMPDIR_TEST/mw4.log"
  mkdir -p "$mw4_logs"
  local gptk4_ver="D3DMetal-4.0b4" mtl_ver=4 mw4_dir="/game" sp26_dir="/game/sp26"
  local target_res="1920 1080" chip_gen=1 mem_gb=16 gpu_cores=16 gpu_score=160 gpu_tier=1 pcores=8
  local drv_name="atvi-randgrid_sr_offline" win_rg='C:\mw4\Randgrid.sys' has_randgrid=1
  local D3DM_ENABLE_METALFX=1 D3DM_MTL4=1 D3DM_BOUNDS_CHECK=1 D3DM_SAMPLE_NAN_TO_ZERO=1 D3DM_FLUSH_POS_INF_TO_NAN=1
  local D3DM_POSITION_INVARIANCE=0 D3DM_EXE_OVERRIDE=MW4-native-opt ca_dlss_fg=auto
  local eff_reflex=1 eff_mic=0 WINE_METAL_MAX_DRAWABLES=3 mw4_psolib_count=18
  local ctrl_summary="ctrl=ok" DIRHELPER_USER_DIR_SUFFIX="io.siliconium.mw4.test"
  local launch_args=("tok") mw4_dyld="" game_debug="-all" exe_rel='sp26\sp26-cod.exe'
  local wine_bin="/usr/bin/true" WINESERVER="/usr/bin/true" prompts_bin="/nonexistent"
  local mw4_ca_prefix="$TMPDIR_TEST/pfx"
  local chip_family="Apple7" mw4_retina_mode=0 use_bo6_ca=0 mw4_ca_abi="" eff_oodle=1 eff_bink_jit=1 eff_vram_cap=6144
  local eff_reflex_jit=0 eff_reflex_metal_tap=0 mw4_sc_drv_host=0
  mw4_cancelled=0 wine_pid="" prompts_pid=""
HDR
  sed -n '/^  local attempt=1 rc=0 launch_epoch=0 session_log=""$/,/^}$/p' "$kit/mw4.sh"
  sed -n '/^case "\${1:-}" in$/,$p' "$kit/mw4.sh"
} > "$tmp/dispatch"
for recover in yes no; do
  rc=0
  TMPDIR_TEST="$tmp/disp-$recover" recover="$recover" /bin/bash "$tmp/dispatch" launch > "$tmp/result" 2>&1 || rc=$?
  test "$(grep -c '^wait attempt=' "$tmp/result")" = 2
  test "$(grep -c 'Retrying once' "$tmp/result")" = 1
  test "$(grep -c '^cleanup_once$' "$tmp/result")" = 1
  grep -q '^start_rg:winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n$' "$tmp/result"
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
echo 'PASS MW4 retries once in-loop without display teardown flicker and cleans up once on Stop'

# Bash 3.2 drops locals on EXIT. Use the launcher's actual cleanup code, with
# dummy paths and an inert server, to catch lost state and verify dm_switched + lock release.
{
  echo 'set -u'
  echo 'mw4_clear_locks() { echo cleared_locks; }'
  echo 'sil_ca_release_lock() { echo "released_lock:$1"; }'
  echo 'sil_dx12_display_restore() { echo "display_restore:switched=$6"; }'
  echo 'WINESERVER=/usr/bin/true'
  echo 'home="'"$tmp"'/clhome"; kit="'"$kit"'"; mw4_ca_cache="'"$tmp"'/clcache"'
  echo 'mkdir -p "$home" "$mw4_ca_cache"'
  echo 'fixture() {'
  sed -n '/^  mw4_dir="" sp26_dir=/,/^  mw4_lock_held=0 /p' "$kit/mw4.sh" |
    sed 's|^  gpctl=.*|  gpctl=/nonexistent|' |
    sed 's|^  dm_bin=.*|  dm_bin=/nonexistent|'
  sed -n '/^  cleanup_mw4() {$/,/^  trap .* TERM$/p' "$kit/mw4.sh"
  echo '  mw4_dir=/nonexistent; sp26_dir=/nonexistent'
  echo '  dm_switched="$2"; mw4_lock_held=1'
  echo '  if [ "$1" = stop ]; then kill -TERM "$$"; else exit 7; fi'
  echo '  echo continued'
  echo '}'
  echo 'fixture "$1" "$2"'
} > "$tmp/cleanup"
for reason in stop error; do
  for sw in 0 1; do
    rc=0
    /bin/bash "$tmp/cleanup" "$reason" "$sw" > "$tmp/result" || rc=$?
    if [ "$reason" = stop ]; then test "$rc" = 143; else test "$rc" = 7; fi
    grep -qx "display_restore:switched=$sw" "$tmp/result"
    grep -qx 'cleared_locks' "$tmp/result"
    grep -qx "released_lock:$tmp/clcache/launch.pid" "$tmp/result"
  done
done
echo 'PASS MW4 cleanup retains launcher state, gates display restore on dm_switched, and releases launch.pid'

# Trailing blank lines must not hide a fault, and CrossArch ThreadContextRegisterState
# rc=134 aborts before Metal must trigger a single retry (never after Metal).
printf '%s\n\n   \n' "$exception" > "$log"
[[ "$(mw4_startup_state "$log")" == fault:1 ]]
printf 'assertion failed: ThreadContextRegisterState.cpp:395\n\n' > "$log"
[[ "$(mw4_startup_state "$log")" == abort:1 ]]
(exit 134) &
child=$!
command sleep 0.05
ticks=0 fast_ticks_seen=0 ready=0 rc=0
mw4_wait_for_game "$child" "$log" 4 > "$tmp/progress" || rc=$?
child=""
test "$rc" = 75
printf '%s\nassertion failed: ThreadContextRegisterState.cpp:395\n' "$metal_line" > "$log"
test "$(mw4_startup_state "$log")" = metal
(exit 134) &
child=$!
command sleep 0.05
ticks=0 fast_ticks_seen=0 ready=0 rc=0
mw4_wait_for_game "$child" "$log" 4 > "$tmp/progress" || rc=$?
child=""
test "$rc" = 134
echo 'PASS MW4 sticky blank-line fault and pre-Metal CrossArch rc=134 retry'

# Verify mw4_stop_wineserver + sil_ca_reap_orphan_winedevices reap orphaned
# C:\windows\system32\explorer.exe /desktop (plus services/svchost/rpcss/conhost)
# strictly scoped to the target prefix (including the no-wineserver fast-path),
# while preserving identical sibling-prefix processes and rejecting symlinks and "/".
(
  unset -f sleep ps wait 2>/dev/null || true
  mw4_reap_pids=()
  cleanup_mw4_reap() {
    local p
    for p in ${mw4_reap_pids[@]+"${mw4_reap_pids[@]}"}; do
      kill -KILL "$p" 2>/dev/null || true
    done
  }
  trap cleanup_mw4_reap EXIT
  . "$kit/tools/crossarch-engine.sh"
  sed -n '/^mw4_stop_wineserver() {/,/^}$/p' "$kit/mw4.sh" > "$tmp/mw4-stop-ws.sh"
  test -s "$tmp/mw4-stop-ws.sh"
  . "$tmp/mw4-stop-ws.sh"

  pfx_a="$tmp/mw4-reap-a"
  pfx_b="$tmp/mw4-reap-b"
  ws_eng="$tmp/mw4-eng/bin"
  ws_log="$tmp/mw4-ws-calls.log"
  mkdir -p "$pfx_a/drive_c/windows/system32" "$pfx_b/drive_c/windows/system32" "$ws_eng"
  ln -s "$pfx_b" "$tmp/mw4-reap-link"
  cat > "$ws_eng/wineserver" <<'WS'
#!/bin/bash
printf '%s\n' "$*" >> "$MW4_TEST_WS_LOG"
exit 0
WS
  chmod +x "$ws_eng/wineserver"
  : > "$ws_log"
  export MW4_TEST_WS_LOG="$ws_log"

  (cd "$pfx_a/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\explorer.exe' '/desktop') &
  mw4_exp_a=$!; mw4_reap_pids+=("$mw4_exp_a")
  (cd "$pfx_a/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\services.exe') &
  mw4_svc_a=$!; mw4_reap_pids+=("$mw4_svc_a")
  (cd "$pfx_a/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\svchost.exe') &
  mw4_svh_a=$!; mw4_reap_pids+=("$mw4_svh_a")
  (cd "$pfx_a/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\rpcss.exe') &
  mw4_rpc_a=$!; mw4_reap_pids+=("$mw4_rpc_a")
  (cd "$pfx_a/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\conhost.exe') &
  mw4_con_a=$!; mw4_reap_pids+=("$mw4_con_a")
  (cd "$pfx_b/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\explorer.exe' '/desktop') &
  mw4_exp_b=$!; mw4_reap_pids+=("$mw4_exp_b")
  sleep 0.25

  # Case 1: Deterministic no-wineserver fast-path (immune to any unrelated host wineserver):
  # reaps target prefix explorer.exe /desktop and Wine daemons directly without spawning
  # wineserver -k/-w, while sparing sibling prefix, symlink, and "/".
  (
    sed "s#/usr/bin/pgrep -ix 'wineserver'#false#g" "$tmp/mw4-stop-ws.sh" > "$tmp/mw4-stop-ws-nows.sh"
    grep -Fq 'if ! false >/dev/null 2>&1; then' "$tmp/mw4-stop-ws-nows.sh"
    . "$tmp/mw4-stop-ws-nows.sh"
    WINEPREFIX="$pfx_a" mw4_stop_wineserver "$ws_eng/wineserver"
    WINEPREFIX="$tmp/mw4-reap-link" mw4_stop_wineserver "$ws_eng/wineserver"
    WINEPREFIX="/" mw4_stop_wineserver "$ws_eng/wineserver"
  )
  sleep 0.15
  for p in "$mw4_exp_a" "$mw4_svc_a" "$mw4_svh_a" "$mw4_rpc_a" "$mw4_con_a"; do
    if kill -0 "$p" 2>/dev/null; then die "mw4_stop_wineserver no-wineserver fast-path failed to reap target orphan pid=$p"; fi
  done
  kill -0 "$mw4_exp_b" 2>/dev/null || die "mw4_stop_wineserver killed sibling prefix explorer.exe /desktop!"
  test ! -s "$ws_log" || die "mw4_stop_wineserver unnecessarily invoked wineserver when none was running: $(cat "$ws_log")"

  # Case 2: Cold-start fast-path when neither wineserver nor any Wine daemon exists:
  # skips both wineserver and sil_ca_reap_orphan_winedevices.
  (
    sed "s#/usr/bin/pgrep -ix 'wineserver'#false#g; s#/usr/bin/pgrep -if '[^']*'#false#g" "$tmp/mw4-stop-ws.sh" > "$tmp/mw4-stop-ws-cold.sh"
    grep -Fq 'if ! false >/dev/null 2>&1; then' "$tmp/mw4-stop-ws-cold.sh"
    grep -Fq 'if false >/dev/null 2>&1; then' "$tmp/mw4-stop-ws-cold.sh"
    . "$tmp/mw4-stop-ws-cold.sh"
    reap_called=0
    sil_ca_reap_orphan_winedevices() { reap_called=1; }
    WINEPREFIX="$pfx_a" mw4_stop_wineserver "$ws_eng/wineserver"
    test "$reap_called" -eq 0
  )
  test ! -s "$ws_log"

  # Case 3: Unmodified real mw4_stop_wineserver end-to-end against real pgrep + lsof.
  (cd "$pfx_a/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\explorer.exe' '/desktop') &
  mw4_exp_a2=$!; mw4_reap_pids+=("$mw4_exp_a2")
  sleep 0.25
  WINEPREFIX="$pfx_a" mw4_stop_wineserver "$ws_eng/wineserver"
  WINEPREFIX="$tmp/mw4-reap-link" mw4_stop_wineserver "$ws_eng/wineserver"
  WINEPREFIX="/" mw4_stop_wineserver "$ws_eng/wineserver"
  sleep 0.15
  if kill -0 "$mw4_exp_a2" 2>/dev/null; then die "mw4_stop_wineserver failed to reap target explorer.exe /desktop"; fi
  kill -0 "$mw4_exp_b" 2>/dev/null || die "mw4_stop_wineserver killed sibling prefix explorer.exe /desktop!"

  kill -KILL "$mw4_exp_b" 2>/dev/null || true
  wait "$mw4_exp_a" "$mw4_svc_a" "$mw4_svh_a" "$mw4_rpc_a" "$mw4_con_a" "$mw4_exp_a2" "$mw4_exp_b" 2>/dev/null || true
)
echo 'PASS MW4 mw4_stop_wineserver reaps orphaned explorer.exe /desktop and Wine daemons (including no-wineserver fast-path) strictly scoped to target prefix'
