#!/bin/bash
# Verify kit/steam.sh open-console / console (missing engine, cold start,
# warm IPC readiness & startup/shutdown races, strict STEAM-1 current-session
# evidence, client restart refresh, Wine failure propagation, exact per-argument
# boundaries) and SteamLibraryView / AppState wiring without launching real Wine
# or Steam.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
kit=${KIT:-"$root/kit"}
steam_sh="$kit/steam.sh"

bash -n "$steam_sh"
bash -n "$kit/tools/steam-session.sh"

tmp=$(mktemp -d)
cleanup() {
  local pidfile="$home/cache/steam-relay.pid" pid=""
  if [ -f "$pidfile" ]; then
    pid=$(cat "$pidfile" 2>/dev/null || true)
    if [ -n "$pid" ] && ps -p "$pid" -o command= 2>/dev/null | grep -q 'steam-relay\.sh'; then
      kill "$pid" 2>/dev/null || true
    fi
  fi
  rm -rf "$tmp"
}
home="$tmp/Siliconium With Spaces"
trap cleanup EXIT

steamdir="$home/prefix-steam/drive_c/Program Files (x86)/Steam"
fakebin="$tmp/fakebin"
wine_bin="$home/engine/lib/wine/x86_64-unix/wine"
wineserver_bin="$home/engine/bin/wineserver"
req_log="$home/wine-requests.log"
ws_log="$home/wineserver.log"
conn_log="$steamdir/logs/connection_log.txt"

mkdir -p "$fakebin" "$(dirname -- "$wine_bin")" "$(dirname -- "$wineserver_bin")" "$steamdir/logs"

cat > "$fakebin/ps" <<'EOF'
#!/bin/bash
if [ -f "$SIL_HOME/steam-polls" ]; then
  n=$(cat "$SIL_HOME/steam-polls")
  n=$((n + 1))
  printf '%s\n' "$n" > "$SIL_HOME/steam-polls"
  if [ -f "$SIL_HOME/restart-on-poll" ] && [ "$n" -ge "$(cat "$SIL_HOME/restart-on-poll")" ]; then
    printf '5432\n' > "$SIL_HOME/steam-pid"
    printf '00:00\n' > "$SIL_HOME/steam-etime"
  elif [ -f "$SIL_HOME/login-on-poll" ] && [ "$n" -ge "$(cat "$SIL_HOME/login-on-poll")" ]; then
    ts=$(date '+%Y-%m-%d %H:%M:%S')
    if [ -f "$SIL_HOME/append-login" ]; then
      printf '[%s] [Logged On, current]\n' "$ts" >> "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam/logs/connection_log.txt"
    else
      printf '[%s] [Logged On, test]\n' "$ts" > "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam/logs/connection_log.txt"
    fi
  fi
  if [ -f "$SIL_HOME/exit-on-poll" ] && [ "$n" -ge "$(cat "$SIL_HOME/exit-on-poll")" ]; then
    rm -f "$SIL_HOME/steam-running"
  fi
fi
if [ -e "$SIL_HOME/steam-running" ]; then
  pid=4321
  [ -f "$SIL_HOME/steam-pid" ] && pid=$(cat "$SIL_HOME/steam-pid")
  if [ -f "$SIL_HOME/steam-etime" ]; then
    printf '  %s %s Steam.exe\n' "$pid" "$(cat "$SIL_HOME/steam-etime")"
  else
    printf '  %s Steam.exe\n' "$pid"
  fi
fi
EOF

cat > "$fakebin/lsof" <<'EOF'
#!/bin/bash
printf 'n%s\n' "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam"
EOF

cat > "$wineserver_bin" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$SIL_HOME/wineserver.log"
EOF

# Record exact per-argument boundaries (one arg per line, never flattened $*)
cat > "$wine_bin" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "reg" ]; then
  exit 0
fi
{
  printf 'PWD=%s\n' "$PWD"
  printf 'PREFIX=%s\n' "$WINEPREFIX"
  printf 'SERVER=%s\n' "$WINESERVER"
  printf 'ARGC=%s\n' "$#"
  i=1
  for a in "$@"; do
    printf 'ARG[%d]=%s\n' "$i" "$a"
    i=$((i + 1))
  done
} > "$SIL_HOME/wine-requests.log"
if [ -n "${SIL_MOCK_WINE_DELAY:-}" ]; then
  /bin/sleep "$SIL_MOCK_WINE_DELAY"
fi
exit "${SIL_MOCK_WINE_RC:-0}"
EOF

chmod 700 "$fakebin/ps" "$fakebin/lsof" "$wineserver_bin" "$wine_bin"

run_steam() {
  SIL_HOME="$home" PATH="$fakebin:$PATH" \
    SIL_STEAM_START_CHECK_TRIES=3 SIL_STEAM_START_CHECK_STEP=0.02 \
    SIL_STEAM_CMD_CHECK_TRIES=3 SIL_STEAM_CMD_CHECK_STEP=0.02 \
    SIL_STEAM_CONSOLE_WAIT_TRIES=4 SIL_STEAM_CONSOLE_WAIT_STEP=0.02 \
    SIL_STEAM_CONSOLE_IPC_GRACE=0 \
    /bin/bash "$steam_sh" "$@"
}

wait_for_request() {
  local i
  for ((i = 0; i < 40; i++)); do
    [ -s "$req_log" ] && return 0
    sleep 0.05
  done
  echo "ERROR: timed out waiting for fake wine invocation" >&2
  exit 1
}

assert_wine_args() {
  local label=$1
  shift
  local expected="" i=1 a
  expected=$(printf 'PWD=%s\nPREFIX=%s\nSERVER=%s\nARGC=%d\n' \
    "$steamdir" "$home/prefix-steam" "$home/campaign/wineserver" "$#")
  for a in "$@"; do
    expected="${expected}$(printf '\nARG[%d]=%s' "$i" "$a")"
    i=$((i + 1))
  done
  local got
  got=$(cat "$req_log")
  if [ "$got" != "$expected" ]; then
    echo "ERROR: $label exact per-arg mismatch" >&2
    printf '--- got ---\n%s\n--- want ---\n%s\n' "$got" "$expected" >&2
    exit 1
  fi
}

reset_state() {
  rm -f "$req_log" "$ws_log" "$home/steam-running" "$home/steam-etime" "$home/steam-pid" \
        "$conn_log" "$home/steam-polls" "$home/login-on-poll" "$home/exit-on-poll" \
        "$home/restart-on-poll" "$home/append-login" "$home/cache/steam-session.mark"
  rm -rf "$home/cache/steam-lifecycle.lock"
}

# 1. Missing Steam.exe fails cleanly before spawning Wine.
if out=$(run_steam open-console 2>&1); then
  echo "ERROR: expected failure when Steam.exe is missing" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "Steam is not installed"

touch "$steamdir/Steam.exe"

# 1b. Missing / non-executable engine (Wine binary) fails cleanly with actionable error (both open-console and open).
chmod 600 "$wine_bin"
for subcmd in open-console open; do
  rm -f "$req_log"
  if out=$(run_steam "$subcmd" 2>&1); then
    echo "ERROR: expected failure for $subcmd when engine wine binary is not executable" >&2
    exit 1
  fi
  printf '%s\n' "$out" | grep -Fq "Siliconium engine is not installed"
  [ ! -e "$req_log" ]
done
chmod 700 "$wine_bin"

# 2. Case A: Steam NOT running (cold start) via open-console and console alias (exact 6 args).
for subcmd in open-console console; do
  reset_state
  run_steam "$subcmd"
  wait_for_request
  assert_wine_args "cold $subcmd" \
    "Steam.exe" "-cef-disable-gpu" "-cef-disable-gpu-compositing" "-cef-disable-sandbox" "-console" "steam://open/console"
  [ -L "$home/campaign/wineserver" ]
done

# 2b. Cold start immediate Wine failure propagates ERROR instead of succeeding silently.
reset_state
if out=$(SIL_MOCK_WINE_RC=42 run_steam open-console 2>&1); then
  echo "ERROR: expected cold open-console failure when wine exits 42" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Could not start Steam for Windows (exit 42)"

# 2c. Cold start failure during the FINAL polling sleep is caught (STEAM-1).
reset_state
if out=$(SIL_STEAM_START_CHECK_TRIES=1 SIL_STEAM_START_CHECK_STEP=0.15 SIL_MOCK_WINE_DELAY=0.04 SIL_MOCK_WINE_RC=43 \
    SIL_HOME="$home" PATH="$fakebin:$PATH" /bin/bash "$steam_sh" open-console 2>&1); then
  echo "ERROR: expected cold open-console failure when wine exits 43 during final sleep" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Could not start Steam for Windows (exit 43)"

# 3. Case B: Steam ALREADY running and signed in with trustworthy current-session evidence (exact 3 args).
for subcmd in open-console console; do
  reset_state
  touch "$home/steam-running"
  printf '00:30\n' > "$home/steam-etime"
  printf '[%s] [Logged On, 5, 16]\n' "$(date '+%Y-%m-%d %H:%M:%S')" > "$conn_log"
  run_steam "$subcmd"
  wait_for_request
  assert_wine_args "warm signed-in $subcmd" \
    "Steam.exe" "-console" "steam://open/console"
  if [ -s "$ws_log" ]; then
    echo "ERROR: wineserver should not be killed when opening console on running Steam" >&2
    exit 1
  fi
done

# 3b. Warm IPC readiness race: Steam process exists, not yet logged on, becomes Logged On on poll #2 -> waits & delivers IPC.
reset_state
touch "$home/steam-running"
printf '00:05\n' > "$home/steam-etime"
printf '0\n' > "$home/steam-polls"
printf '2\n' > "$home/login-on-poll"
out=$(run_steam open-console 2>&1)
printf '%s\n' "$out" | grep -Fq "==> Waiting for Steam to finish starting..."
wait_for_request
assert_wine_args "warm delayed-login open-console" \
  "Steam.exe" "-console" "steam://open/console"

# 3c. Warm shutdown race: Steam was shutting down (not logged on) and exits on poll #2 -> falls through cleanly to cold start.
reset_state
touch "$home/steam-running"
printf '00:05\n' > "$home/steam-etime"
printf '0\n' > "$home/steam-polls"
printf '2\n' > "$home/exit-on-poll"
run_steam open-console >/dev/null
wait_for_request
assert_wine_args "warm-to-cold fallback open-console" \
  "Steam.exe" "-cef-disable-gpu" "-cef-disable-gpu-compositing" "-cef-disable-sandbox" "-console" "steam://open/console"

# 3d. Warm timeout: Steam stays running without logging on through bounded wait -> actionable ERROR, never silent drop.
reset_state
touch "$home/steam-running"
printf '00:05\n' > "$home/steam-etime"
if out=$(run_steam open-console 2>&1); then
  echo "ERROR: expected timeout error when running Steam never reaches logged-on readiness" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Steam is still starting up or waiting for you to sign in."
[ ! -e "$req_log" ]

# 3e. Warm IPC Wine failure propagates ERROR instead of succeeding silently.
reset_state
touch "$home/steam-running"
printf '00:30\n' > "$home/steam-etime"
printf '[%s] [Logged On, 5, 16]\n' "$(date '+%Y-%m-%d %H:%M:%S')" > "$conn_log"
if out=$(SIL_MOCK_WINE_RC=17 run_steam open-console 2>&1); then
  echo "ERROR: expected warm open-console failure when wine exits 17" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Could not open Steam Console (exit 17)"

# 3f. Warm IPC failure during the FINAL polling sleep is caught (STEAM-1).
reset_state
touch "$home/steam-running"
printf '00:30\n' > "$home/steam-etime"
printf '[%s] [Logged On, 5, 16]\n' "$(date '+%Y-%m-%d %H:%M:%S')" > "$conn_log"
if out=$(SIL_STEAM_CMD_CHECK_TRIES=1 SIL_STEAM_CMD_CHECK_STEP=0.15 SIL_MOCK_WINE_DELAY=0.04 SIL_MOCK_WINE_RC=19 \
    SIL_HOME="$home" PATH="$fakebin:$PATH" /bin/bash "$steam_sh" open-console 2>&1); then
  echo "ERROR: expected warm open-console failure when wine exits 19 during final sleep" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Could not open Steam Console (exit 19)"

# 3g. Stale historical Logged On followed by a new Startup message MUST NOT bypass readiness polling (STEAM-1).
reset_state
touch "$home/steam-running" "$home/append-login"
printf '00:30\n' > "$home/steam-etime"
printf '[2026-12-20 10:00:00] [Logged On, 5, 16]\n[2026-12-20 11:00:00] Startup - updater built Dec 10 2026\n' > "$conn_log"
printf '0\n' > "$home/steam-polls"
printf '2\n' > "$home/login-on-poll"
out=$(run_steam open-console 2>&1)
printf '%s\n' "$out" | grep -Fq "==> Waiting for Steam to finish starting..."
wait_for_request
assert_wine_args "stale-history-with-startup open-console" \
  "Steam.exe" "-console" "steam://open/console"

# 3h. Stale historical Logged On with NO startup line after cold start_steam MUST NOT bypass readiness polling (STEAM-1).
reset_state
printf '[2026-12-20 10:00:00] [Logged On, 5, 16]\n' > "$conn_log"
# Cold steam.sh open records steam-session.mark at the historical log offset.
run_steam open
wait_for_request
rm -f "$req_log"
touch "$home/steam-running"
# Without a new login written after launch, open-console must NOT immediately forward.
if out=$(run_steam open-console 2>&1); then
  echo "ERROR: expected timeout error when only stale pre-launch Logged On exists" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "==> Waiting for Steam to finish starting..."
printf '%s\n' "$out" | grep -Fq "ERROR: Steam is still starting up or waiting for you to sign in."
[ ! -e "$req_log" ]
# Once the new session appends its own Logged On entry, open-console waits and succeeds.
touch "$home/append-login"
printf '0\n' > "$home/steam-polls"
printf '2\n' > "$home/login-on-poll"
out=$(run_steam open-console 2>&1)
printf '%s\n' "$out" | grep -Fq "==> Waiting for Steam to finish starting..."
wait_for_request
assert_wine_args "stale-history-session-mark open-console" \
  "Steam.exe" "-console" "steam://open/console"

# 3i. Stale historical Logged On without session mark is rejected when log mtime predates Steam process start (STEAM-1).
reset_state
touch "$home/steam-running"
printf '[2026-12-20 10:00:00] [Logged On, 5, 16]\n' > "$conn_log"
/usr/bin/python3 -c 'import os, sys, time; t = time.time() - 120; os.utime(sys.argv[1], (t, t))' "$conn_log"
printf '00:01\n' > "$home/steam-etime"
if out=$(run_steam open-console 2>&1); then
  echo "ERROR: expected timeout error when connection_log.txt mtime predates Steam process start" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "==> Waiting for Steam to finish starting..."
printf '%s\n' "$out" | grep -Fq "ERROR: Steam is still starting up or waiting for you to sign in."
[ ! -e "$req_log" ]

# 3j. Stale historical Logged On timestamp followed by an unrecognized new-mtime line is rejected when timestamp predates Steam start (STEAM-1).
reset_state
touch "$home/steam-running"
printf '[2020-01-01 10:00:00] [Logged On, 5, 16]\n[2026-12-20 11:00:01] [0,0] InitConnection\n' > "$conn_log"
printf '00:01\n' > "$home/steam-etime"
if out=$(run_steam open-console 2>&1); then
  echo "ERROR: expected timeout error when Logged On timestamp predates Steam process start" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "==> Waiting for Steam to finish starting..."
printf '%s\n' "$out" | grep -Fq "ERROR: Steam is still starting up or waiting for you to sign in."
[ ! -e "$req_log" ]

# 3k. Login ONE SECOND before estimated process start followed by unrecognized startup activity MUST BE REJECTED (no -2s tolerance!) (STEAM-1).
reset_state
touch "$home/steam-running"
printf '00:01\n' > "$home/steam-etime"
now_s=$(date +%s)
pre_start_ts=$(date -r $((now_s - 2)) '+%Y-%m-%d %H:%M:%S')
cur_ts=$(date -r "$now_s" '+%Y-%m-%d %H:%M:%S')
printf '[%s] [Logged On, 5, 16]\n[%s] [0,0] InitConnection\n' "$pre_start_ts" "$cur_ts" > "$conn_log"
if out=$(run_steam open-console 2>&1); then
  echo "ERROR: expected rejection for login 1 second before estimated process start" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "==> Waiting for Steam to finish starting..."
printf '%s\n' "$out" | grep -Fq "ERROR: Steam is still starting up or waiting for you to sign in."
[ ! -e "$req_log" ]

# 3l. Historical Logged On WITHOUT usable process age AND WITHOUT launch marker MUST NOT be accepted (no 0:0 fallback!) (STEAM-1).
reset_state
touch "$home/steam-running"
printf '[%s] [Logged On, 5, 16]\n' "$(date '+%Y-%m-%d %H:%M:%S')" > "$conn_log"
# No steam-etime and no steam-session.mark -> ambiguous evidence -> treated as pending -> bounded timeout!
if out=$(run_steam open-console 2>&1); then
  echo "ERROR: expected timeout when both process age and launch marker are unavailable" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "==> Waiting for Steam to finish starting..."
printf '%s\n' "$out" | grep -Fq "ERROR: Steam is still starting up or waiting for you to sign in."
[ ! -e "$req_log" ]
# Once a fresh current-session login IS appended during the wait, open-console observes it and forwards!
touch "$home/append-login"
printf '0\n' > "$home/steam-polls"
printf '2\n' > "$home/login-on-poll"
out=$(run_steam open-console 2>&1)
printf '%s\n' "$out" | grep -Fq "==> Waiting for Steam to finish starting..."
wait_for_request
assert_wine_args "markerless-observed-login open-console" \
  "Steam.exe" "-console" "steam://open/console"

# 3m. Client restart attribution refresh: Steam PID changes from 4321 to 5432 -> stale pre-restart mark invalidated (STEAM-1).
reset_state
printf '[2026-12-20 10:00:00] [Logged On, 5, 16]\n' > "$conn_log"
run_steam open
wait_for_request
rm -f "$req_log"
touch "$home/steam-running"
printf '4321\n' > "$home/steam-pid"
printf '00:10\n' > "$home/steam-etime"
# First session (PID 4321) logs on -> binds steam-session.mark to PID 4321
printf '[%s] [Logged On, 5, 16]\n' "$(date '+%Y-%m-%d %H:%M:%S')" >> "$conn_log"
run_steam open-console
wait_for_request
rm -f "$req_log"
# Wait 2s so the previous login timestamp strictly predates the restarted PID's start time.
/bin/sleep 2
# Now simulate Steam self-updater restarting Steam.exe as a brand new PID 5432 (started 0s ago)
# with ONLY the pre-restart login in connection_log.txt.
printf '5432\n' > "$home/steam-pid"
printf '00:00\n' > "$home/steam-etime"
if out=$(run_steam open-console 2>&1); then
  echo "ERROR: expected rejection after Steam.exe restarted with new PID before post-restart login" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Steam is still starting up or waiting for you to sign in."
[ ! -e "$req_log" ]
# Once the restarted PID 5432 writes a new post-restart login, open-console succeeds!
printf '[%s] [Logged On, 5, 16]\n' "$(date '+%Y-%m-%d %H:%M:%S')" >> "$conn_log"
run_steam open-console
wait_for_request
assert_wine_args "post-restart open-console" \
  "Steam.exe" "-console" "steam://open/console"

# 3n. Epoch-only PID-bound marker + unparseable/invalid timestamp + recent mtime MUST BE REJECTED (STEAM-1).
reset_state
mkdir -p "$home/cache"
touch "$home/steam-running"
printf '4321\n' > "$home/steam-pid"
now_s=$(date +%s)
printf '0:0:%s:4321\n' "$now_s" > "$home/cache/steam-session.mark"
printf '[not-a-valid-timestamp] [Logged On, 5, 16]\n' > "$conn_log"
if out=$(run_steam open-console 2>&1); then
  echo "ERROR: expected rejection for invalid timestamp with epoch-only PID-bound marker and recent mtime" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Steam is still starting up or waiting for you to sign in."
[ ! -e "$req_log" ]
# Once a valid timestamp >= marker epoch is written, readiness succeeds.
printf '[%s] [Logged On, 5, 16]\n' "$(date -r "$now_s" '+%Y-%m-%d %H:%M:%S')" >> "$conn_log"
run_steam open-console
wait_for_request
assert_wine_args "epoch-only-valid-ts open-console" \
  "Steam.exe" "-console" "steam://open/console"

# 3o. Legacy 2-field marker without process age MUST BE REJECTED and never bound blindly to current PID (STEAM-1).
reset_state
mkdir -p "$home/cache"
touch "$home/steam-running"
printf '4321\n' > "$home/steam-pid"
printf '[%s] [Logged On, 5, 16]\n' "$(date '+%Y-%m-%d %H:%M:%S')" > "$conn_log"
conn_inode=$(stat -f '%i' "$conn_log")
printf '%s:0\n' "$conn_inode" > "$home/cache/steam-session.mark"
if out=$(run_steam open-console 2>&1); then
  echo "ERROR: expected rejection for unassociated legacy 2-field marker without process age" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Steam is still starting up or waiting for you to sign in."
[ ! -e "$req_log" ]
# Confirm the legacy 2-field marker was NOT silently rewritten to bind PID 4321.
[ "$(cat "$home/cache/steam-session.mark")" = "${conn_inode}:0" ]

# 3o2. Legacy 2-field marker WITH process age still enforces strict >= proc_start timestamp (never trusts legacy offset 0) (STEAM-1).
reset_state
mkdir -p "$home/cache"
touch "$home/steam-running"
printf '4321\n' > "$home/steam-pid"
printf '00:01\n' > "$home/steam-etime"
now_s=$(date +%s)
old_ts=$(date -r $((now_s - 5)) '+%Y-%m-%d %H:%M:%S')
printf '[%s] [Logged On, 5, 16]\n' "$old_ts" > "$conn_log"
conn_inode=$(stat -f '%i' "$conn_log")
printf '%s:0\n' "$conn_inode" > "$home/cache/steam-session.mark"
if out=$(run_steam open-console 2>&1); then
  echo "ERROR: expected rejection for legacy 2-field marker when login predates process start" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Steam is still starting up or waiting for you to sign in."
[ ! -e "$req_log" ]

# 3p. PID restart during IPC grace interval MUST revalidate new PID and reject unready restarted instance (STEAM-1).
reset_state
touch "$home/steam-running"
printf '4321\n' > "$home/steam-pid"
printf '00:05\n' > "$home/steam-etime"
printf '0\n' > "$home/steam-polls"
printf '2\n' > "$home/login-on-poll"
printf '3\n' > "$home/restart-on-poll"
if out=$(SIL_HOME="$home" PATH="$fakebin:$PATH" \
    SIL_STEAM_START_CHECK_TRIES=3 SIL_STEAM_START_CHECK_STEP=0.02 \
    SIL_STEAM_CMD_CHECK_TRIES=3 SIL_STEAM_CMD_CHECK_STEP=0.02 \
    SIL_STEAM_CONSOLE_WAIT_TRIES=3 SIL_STEAM_CONSOLE_WAIT_STEP=0.02 \
    SIL_STEAM_CONSOLE_IPC_GRACE=2 \
    /bin/bash "$steam_sh" open-console 2>&1); then
  echo "ERROR: expected rejection when Steam.exe restarts with a new unready PID during IPC grace interval" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Steam restarted while opening Steam Console"
[ ! -e "$req_log" ]

# 4. Regression check: steam.sh open still works in both cold and warm (including pre-login) states.
reset_state
run_steam open
wait_for_request
assert_wine_args "cold open" \
  "Steam.exe" "-cef-disable-gpu" "-cef-disable-gpu-compositing" "-cef-disable-sandbox"

reset_state
touch "$home/steam-running"
run_steam open
wait_for_request
assert_wine_args "warm pre-login open" \
  "Steam.exe" "steam://open/main"

# 5. SwiftUI and AppState wiring check (engine gating, re-entrancy guards, non-zero exit fallback, pre-login open preserved).
grep -Fq '@Published private(set) var openingSteam = false' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq '@Published private(set) var openingSteamConsole = false' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'var canOpenSteamConsole: Bool' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'engineInstalled && !openingSteam && !openingSteamConsole && !loggingOutSteam && progress == nil' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'guard canOpenSteamConsole else { return }' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'runScript("steam.sh", ["open-console"], title: "Opening Steam Console...")' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'Button { state.openSteamConsole() } label: {' "$root/app/Sources/Siliconium/Views.swift"
grep -Fq 'Label("Open Steam Console", systemImage: "terminal")' "$root/app/Sources/Siliconium/Views.swift"
grep -Fq 'Button("Open Steam Console") { state.openSteamConsole() }' "$root/app/Sources/Siliconium/Views.swift"
grep -Fq '.disabled(!steamInstalled || !state.canOpenSteamConsole)' "$root/app/Sources/Siliconium/Views.swift"
grep -Fq '.disabled(!state.canOpenSteamConsole)' "$root/app/Sources/Siliconium/Views.swift"

echo "PASS steam console engine check, cold/warm per-arg IPC, strict STEAM-1 readiness/restart/timeout handling, open pre-login regression, and SwiftUI guards"
