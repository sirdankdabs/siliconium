#!/bin/bash
# Verify kit/steam.sh open-console / console (missing engine, cold start,
# warm IPC readiness & startup/shutdown races, Wine failure propagation,
# exact per-argument boundaries) and SteamLibraryView / AppState wiring
# without launching real Wine or Steam.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
kit=${KIT:-"$root/kit"}
steam_sh="$kit/steam.sh"

bash -n "$steam_sh"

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
  if [ -f "$SIL_HOME/login-on-poll" ] && [ "$n" -ge "$(cat "$SIL_HOME/login-on-poll")" ]; then
    printf '[01] [Logged On, test]\n' > "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam/logs/connection_log.txt"
  fi
  if [ -f "$SIL_HOME/exit-on-poll" ] && [ "$n" -ge "$(cat "$SIL_HOME/exit-on-poll")" ]; then
    rm -f "$SIL_HOME/steam-running"
  fi
fi
if [ -e "$SIL_HOME/steam-running" ]; then
  echo "  4321 Steam.exe"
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
  rm -f "$req_log" "$ws_log" "$home/steam-running" "$conn_log" "$home/steam-polls" "$home/login-on-poll" "$home/exit-on-poll"
  run_steam "$subcmd"
  wait_for_request
  assert_wine_args "cold $subcmd" \
    "Steam.exe" "-cef-disable-gpu" "-cef-disable-gpu-compositing" "-cef-disable-sandbox" "-console" "steam://open/console"
  [ -L "$home/campaign/wineserver" ]
done

# 2b. Cold start immediate Wine failure propagates ERROR instead of succeeding silently.
rm -f "$req_log" "$home/steam-running"
if out=$(SIL_MOCK_WINE_RC=42 run_steam open-console 2>&1); then
  echo "ERROR: expected cold open-console failure when wine exits 42" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Could not start Steam for Windows (exit 42)"

# 3. Case B: Steam ALREADY running and signed in via open-console and console alias (exact 3 args).
for subcmd in open-console console; do
  rm -f "$req_log" "$ws_log" "$home/steam-polls" "$home/login-on-poll" "$home/exit-on-poll"
  touch "$home/steam-running"
  printf '[01] [Logged On, test]\n' > "$conn_log"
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
rm -f "$req_log" "$ws_log" "$conn_log" "$home/exit-on-poll"
touch "$home/steam-running"
printf '0\n' > "$home/steam-polls"
printf '2\n' > "$home/login-on-poll"
out=$(run_steam open-console 2>&1)
printf '%s\n' "$out" | grep -Fq "==> Waiting for Steam to finish starting..."
wait_for_request
assert_wine_args "warm delayed-login open-console" \
  "Steam.exe" "-console" "steam://open/console"

# 3c. Warm shutdown race: Steam was shutting down (not logged on) and exits on poll #2 -> falls through cleanly to cold start.
rm -f "$req_log" "$ws_log" "$conn_log" "$home/login-on-poll"
touch "$home/steam-running"
printf '0\n' > "$home/steam-polls"
printf '2\n' > "$home/exit-on-poll"
run_steam open-console >/dev/null
wait_for_request
assert_wine_args "warm-to-cold fallback open-console" \
  "Steam.exe" "-cef-disable-gpu" "-cef-disable-gpu-compositing" "-cef-disable-sandbox" "-console" "steam://open/console"

# 3d. Warm timeout: Steam stays running without logging on through bounded wait -> actionable ERROR, never silent drop.
rm -f "$req_log" "$ws_log" "$conn_log" "$home/steam-polls" "$home/login-on-poll" "$home/exit-on-poll"
touch "$home/steam-running"
if out=$(run_steam open-console 2>&1); then
  echo "ERROR: expected timeout error when running Steam never reaches logged-on readiness" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Steam is still starting up or waiting for you to sign in."
[ ! -e "$req_log" ]

# 3e. Warm IPC Wine failure propagates ERROR instead of succeeding silently.
rm -f "$req_log"
touch "$home/steam-running"
printf '[01] [Logged On, test]\n' > "$conn_log"
if out=$(SIL_MOCK_WINE_RC=17 run_steam open-console 2>&1); then
  echo "ERROR: expected warm open-console failure when wine exits 17" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Could not open Steam Console (exit 17)"

# 4. Regression check: steam.sh open still works in both cold and warm (including pre-login) states.
rm -f "$req_log" "$home/steam-running" "$conn_log" "$home/steam-polls" "$home/login-on-poll" "$home/exit-on-poll"
run_steam open
wait_for_request
assert_wine_args "cold open" \
  "Steam.exe" "-cef-disable-gpu" "-cef-disable-gpu-compositing" "-cef-disable-sandbox"

rm -f "$req_log" "$conn_log"
touch "$home/steam-running"
run_steam open
wait_for_request
assert_wine_args "warm pre-login open" \
  "Steam.exe" "steam://open/main"

# 5. SwiftUI and AppState wiring check (engine gating, re-entrancy guards, non-zero exit fallback, pre-login open preserved).
grep -Fq '@Published private(set) var openingSteam = false' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq '@Published private(set) var openingSteamConsole = false' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'var canOpenSteamConsole: Bool' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'engineInstalled && !openingSteam && !openingSteamConsole && progress == nil' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'guard canOpenSteamConsole else { return }' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'runScript("steam.sh", ["open-console"], title: "Opening Steam Console...")' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'Button { state.openSteamConsole() } label: {' "$root/app/Sources/Siliconium/Views.swift"
grep -Fq 'Label("Open Steam Console", systemImage: "terminal")' "$root/app/Sources/Siliconium/Views.swift"
grep -Fq 'Button("Open Steam Console") { state.openSteamConsole() }' "$root/app/Sources/Siliconium/Views.swift"
grep -Fq '.disabled(!steamInstalled || !state.canOpenSteamConsole)' "$root/app/Sources/Siliconium/Views.swift"
grep -Fq '.disabled(!state.canOpenSteamConsole)' "$root/app/Sources/Siliconium/Views.swift"

echo "PASS steam console engine check, cold/warm per-arg IPC, readiness/shutdown/timeout handling, open pre-login regression, and SwiftUI guards"
