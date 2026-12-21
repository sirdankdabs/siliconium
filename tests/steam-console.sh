#!/bin/bash
# Verify kit/steam.sh open-console / console (cold start and already running)
# and SteamLibraryView / AppState wiring without launching real Wine or Steam.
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

mkdir -p "$fakebin" "$(dirname -- "$wine_bin")" "$(dirname -- "$wineserver_bin")" "$steamdir"

cat > "$fakebin/ps" <<'EOF'
#!/bin/bash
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

cat > "$wine_bin" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "reg" ]; then
  exit 0
fi
printf 'PWD=%s|PREFIX=%s|SERVER=%s|ARGS=%s\n' "$PWD" "$WINEPREFIX" "$WINESERVER" "$*" >> "$SIL_HOME/wine-requests.log"
EOF

chmod 700 "$fakebin/ps" "$fakebin/lsof" "$wineserver_bin" "$wine_bin"

run_steam() {
  SIL_HOME="$home" PATH="$fakebin:$PATH" /bin/bash "$steam_sh" "$@"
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

# 1. Missing Steam.exe fails cleanly before spawning Wine.
if out=$(run_steam open-console 2>&1); then
  echo "ERROR: expected failure when Steam.exe is missing" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "Steam is not installed"

touch "$steamdir/Steam.exe"

# 2. Case A: Steam NOT running (cold start) via open-console and console alias.
for subcmd in open-console console; do
  rm -f "$req_log" "$ws_log" "$home/steam-running"
  run_steam "$subcmd"
  wait_for_request
  line=$(cat "$req_log")
  expected="PWD=$steamdir|PREFIX=$home/prefix-steam|SERVER=$home/campaign/wineserver|ARGS=Steam.exe -cef-disable-gpu -cef-disable-gpu-compositing -cef-disable-sandbox -console steam://open/console"
  if [ "$line" != "$expected" ]; then
    echo "ERROR: cold $subcmd mismatch" >&2
    echo "  got:  $line" >&2
    echo "  want: $expected" >&2
    exit 1
  fi
  [ -L "$home/campaign/wineserver" ]
done

# 3. Case B: Steam ALREADY running via open-console and console alias.
for subcmd in open-console console; do
  rm -f "$req_log" "$ws_log"
  touch "$home/steam-running"
  run_steam "$subcmd"
  wait_for_request
  line=$(cat "$req_log")
  expected="PWD=$steamdir|PREFIX=$home/prefix-steam|SERVER=$home/campaign/wineserver|ARGS=Steam.exe -console steam://open/console"
  if [ "$line" != "$expected" ]; then
    echo "ERROR: running $subcmd mismatch" >&2
    echo "  got:  $line" >&2
    echo "  want: $expected" >&2
    exit 1
  fi
  if [ -s "$ws_log" ]; then
    echo "ERROR: wineserver should not be killed when opening console on running Steam" >&2
    exit 1
  fi
done

# 4. Regression check: steam.sh open still works in both cold and running states.
rm -f "$req_log" "$home/steam-running"
run_steam open
wait_for_request
line=$(cat "$req_log")
expected="PWD=$steamdir|PREFIX=$home/prefix-steam|SERVER=$home/campaign/wineserver|ARGS=Steam.exe -cef-disable-gpu -cef-disable-gpu-compositing -cef-disable-sandbox"
[ "$line" = "$expected" ] || { echo "ERROR: cold open mismatch: $line" >&2; exit 1; }

rm -f "$req_log"
touch "$home/steam-running"
run_steam open
wait_for_request
line=$(cat "$req_log")
expected="PWD=$steamdir|PREFIX=$home/prefix-steam|SERVER=$home/campaign/wineserver|ARGS=Steam.exe steam://open/main"
[ "$line" = "$expected" ] || { echo "ERROR: running open mismatch: $line" >&2; exit 1; }

# 5. SwiftUI and AppState wiring check.
grep -Fq 'func openSteamConsole() { runScript("steam.sh", ["open-console"], title: nil)' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'Button { state.openSteamConsole() } label: {' "$root/app/Sources/Siliconium/Views.swift"
grep -Fq 'Label("Open Steam Console", systemImage: "terminal")' "$root/app/Sources/Siliconium/Views.swift"
grep -Fq 'Button("Open Steam Console") { state.openSteamConsole() }' "$root/app/Sources/Siliconium/Views.swift"

echo "PASS steam console cold start, running IPC forwarding, open regression, and SwiftUI wiring"
