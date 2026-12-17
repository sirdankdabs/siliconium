#!/bin/bash
# Exercise setup-prefix.sh with an isolated prefix, stub installer and no network.
set -euo pipefail
kit=${KIT:-$(cd "$(dirname "$0")/../kit" && pwd)}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export SIL_HOME="$tmp/testing space" PATH="$tmp/bin:/usr/bin:/bin:/usr/sbin:/sbin"
engine="$SIL_HOME/engine"
wine="$engine/lib/wine/x86_64-unix/wine"
plut="$SIL_HOME/prefix/drive_c/users/crossover/AppData/Local/Plutonium"
mkdir -p "$tmp/bin" "$engine/bin" "$(dirname "$wine")"
# Each half of a fresh install must observe the other before it can finish.
# The timeout only bounds failures, it is not a speed threshold.
cat > "$SIL_HOME/probe.sh" <<'MOCK'
wait_for_file() {
  local i
  for ((i=0; i<160; i++)); do
    [ ! -s "$1" ] || return 0
    /bin/sleep 0.015
  done
  echo "Timed out waiting for $1" >&2
  return 1
}
MOCK
. "$SIL_HOME/probe.sh"
cat > "$tmp/bin/curl" <<'MOCK'
#!/bin/bash
echo 'fetch' >> "$SIL_HOME/attempts"
if [ -e "$SIL_HOME/probe" ]; then
  . "$SIL_HOME/probe.sh"
  echo "$$" > "$SIL_HOME/curl.started"
  wait_for_file "$SIL_HOME/boot.started" || exit 3
  if [ -e "$SIL_HOME/stall" ]; then exec /bin/sleep 8; fi
fi
[ ! -f "$SIL_HOME/offline" ] || exit 1
while [ "$1" != -o ]; do shift; done
if [ -e "$SIL_HOME/corrupt" ]; then echo MZ > "$2"; exit 0; fi
printf MZ > "$2"
dd if=/dev/zero bs=1024 count=1000 >> "$2" 2>/dev/null
MOCK
cat > "$tmp/bin/pgrep" <<'MOCK'
#!/bin/bash
if [ "$1" = -if ] && [ -f "$SIL_HOME/simulate-updater" ]; then
  if [ -f "$SIL_HOME/launcher-running" ]; then
    echo running > "$SIL_HOME/launcher-seen"
    exit 0
  fi
  if [ -s "$SIL_HOME/launcher-polls" ]; then echo again > "$SIL_HOME/second-poll"; fi
  echo waiting >> "$SIL_HOME/launcher-polls"
fi
exit 1
MOCK
printf '#!/bin/bash\n/bin/sleep 0.015\n' > "$tmp/bin/sleep"
cat > "$engine/bin/wineserver" <<'MOCK'
#!/bin/bash
[ "$WINEPREFIX" = "$SIL_HOME/prefix" ] || exit 1
if [ "$1" = -w ]; then
  echo flush >> "$SIL_HOME/order"
  if [ -e "$SIL_HOME/delay-save" ]; then echo ready > "$WINEPREFIX/system.reg"; fi
fi
MOCK
cat > "$wine" <<'MOCK'
#!/bin/bash
plut="$WINEPREFIX/drive_c/users/crossover/AppData/Local/Plutonium"
case "$1" in
  wineboot)
    if [ -e "$SIL_HOME/probe" ]; then
      . "$SIL_HOME/probe.sh"
      echo "$$" > "$SIL_HOME/boot.started"
      wait_for_file "$SIL_HOME/curl.started" || exit 3
      [ ! -e "$SIL_HOME/boot.failed" ] || exit 4
    fi
    mkdir -p "$WINEPREFIX/drive_c"
    if [ ! -e "$SIL_HOME/delay-save" ]; then echo ready > "$WINEPREFIX/system.reg"; fi ;;
  reg)
    [ "$2" = add ] &&
      [ "$3" = 'HKCU\Software\Wine\AppDefaults\plutonium-launcher-win32.exe\Direct3D' ] &&
      [ "$4 $5 $6 $7 $8" = '/v renderer /d gl /f' ] || exit 8
    [ -s "$WINEPREFIX/system.reg" ] || exit 9
    echo gl > "$SIL_HOME/launcher-renderer" ;;
  plutonium.exe|*/plutonium-launcher-win32.exe)
    [ -s "$SIL_HOME/launcher-renderer" ] || exit 11
    rm "$SIL_HOME/launcher-renderer"
    if [ "$1" = plutonium.exe ]; then
      echo "$PWD" >> "$SIL_HOME/launched"
      [ -d "$WINEPREFIX/drive_c" ] || exit 5
      [ -s "$WINEPREFIX/system.reg" ] || exit 5
      echo installer >> "$SIL_HOME/order"
      [ "$(head -c 2 plutonium.exe)" = MZ ] || exit 6
      if [ -e "$SIL_HOME/offline" ]; then
        cmp -s plutonium.exe "$SIL_HOME/local copy/plutonium.exe" || exit 7
      fi
    fi
    [ ! -e "$SIL_HOME/failed" ] || exit 2
    mkdir -p "$plut/bin"
    touch "$plut/bin/plutonium-launcher-win32.exe" "$plut/bin/plutonium-bootstrapper-win32.exe"
    if [ -f "$SIL_HOME/simulate-updater" ]; then
      . "$SIL_HOME/probe.sh"
      dd if=/dev/zero of="$plut/asset" bs=1024 count=1024 2>/dev/null
      wait_for_file "$SIL_HOME/second-poll" || exit 9
      touch "$SIL_HOME/launcher-running"
      wait_for_file "$SIL_HOME/launcher-seen" || exit 10
    fi
    printf '{"token":"fixture"}' > "$plut/config.json" ;;
  *) exit 1 ;;
esac
MOCK
chmod 700 "$wine" "$tmp/bin/"* "$engine/bin/wineserver"
run_plutonium() { /bin/bash "$kit/setup-prefix.sh" "$@" > "$tmp/out" 2>&1; }
touch "$SIL_HOME/offline"
if run_plutonium plutonium; then exit 1; fi
grep -q '^ERROR: could not download Plutonium' "$tmp/out"
rm "$SIL_HOME/offline"
touch "$SIL_HOME/failed"
if run_plutonium plutonium; then exit 1; fi
grep -q '^ERROR: Plutonium did not finish installing' "$tmp/out"
rm "$SIL_HOME/failed"
run_plutonium plutonium
grep -q '^==> Downloading Plutonium' "$tmp/out"
grep -q '^==> Plutonium installed and signed in' "$tmp/out"
rm "$plut/config.json"
run_plutonium plutonium
grep -q '^==> Signed in to Plutonium' "$tmp/out"
[ "$(wc -l < "$SIL_HOME/attempts")" -eq 3 ]
echo 'Plutonium download failure, installer failure, install and sign-in passed'

fresh_prefix() {
  rm -rf "$SIL_HOME/prefix"
  rm -f "$SIL_HOME/"{curl.started,boot.started,launched,order}
  touch "$SIL_HOME/probe"
}
check_cancelled() {
  [ -s "$SIL_HOME/curl.started" ] && [ ! -e "$SIL_HOME/launched" ] || return 1
  if kill -0 "$(cat "$SIL_HOME/curl.started")" 2>/dev/null; then return 1; fi
  if compgen -G "$SIL_HOME/cache/plutonium-installer.*" >/dev/null; then return 1; fi
}
fresh_prefix
run_plutonium plutonium
grep -q '^==> Plutonium installed and signed in' "$tmp/out"
fresh_prefix
mkdir -p "$tmp/game folder/zone"
run_plutonium setup t6 "$tmp/game folder"
grep -q '^==> Game folder linked to Plutonium' "$tmp/out"
[ "$(wc -l < "$SIL_HOME/attempts")" -eq 5 ]
rm "$SIL_HOME/probe" "$SIL_HOME/prefix/system.reg" "$plut/config.json"
run_plutonium setup t6 "$tmp/game folder"
grep -q '^==> Creating the Wine prefix' "$tmp/out"
grep -q '^==> Signed in to Plutonium' "$tmp/out"
[ "$(wc -l < "$SIL_HOME/attempts")" -eq 5 ]
echo 'Plutonium first install overlaps Wine for both entry points and repairs without a download'

fresh_prefix
touch "$SIL_HOME/boot.failed" "$SIL_HOME/stall"
if run_plutonium plutonium; then exit 1; fi
grep -q '^ERROR: Wine could not create the prefix' "$tmp/out"
check_cancelled
rm "$SIL_HOME/boot.failed"
fresh_prefix
/bin/bash "$kit/setup-prefix.sh" plutonium > "$tmp/out" 2>&1 &
task=$!
wait_for_file "$SIL_HOME/prefix/system.reg"
kill -TERM "$task"
status=0
wait "$task" || status=$?
[ "$status" = 143 ]
check_cancelled
rm "$SIL_HOME/stall"
echo 'Wine failure and cancellation stop the download and remove its staging directory'

fresh_prefix
touch "$SIL_HOME/corrupt"
if run_plutonium plutonium; then exit 1; fi
grep -q '^ERROR: could not download Plutonium' "$tmp/out"
check_cancelled
rm "$SIL_HOME/corrupt"
fresh_prefix
mkdir -p "$SIL_HOME/local copy"
printf MZlocal > "$SIL_HOME/local copy/plutonium.exe"
touch "$SIL_HOME/offline"
run_plutonium setup t6 "$tmp/game folder" "$SIL_HOME/local copy"
grep -q 'using the plutonium.exe in the game folder' "$tmp/out"
grep -q '^==> Game folder linked to Plutonium' "$tmp/out"
[ ! -e "$(cat "$SIL_HOME/launched")" ]
echo 'Corrupt download rejected and offline installation from a separate local folder passed'

# The GUI updater requires a fully settled prefix, even if the installer
# has already downloaded and the live registry is accessible.
rm "$SIL_HOME/offline"
fresh_prefix
touch "$SIL_HOME/delay-save"
run_plutonium plutonium
printf 'flush\ninstaller\nflush\n' | cmp - "$SIL_HOME/order"
[ -s "$SIL_HOME/prefix/system.reg" ]
echo 'The installer waits for Wine to finish writing the registry'

# Having the executable on disk during an update is not a sign-in prompt.
fresh_prefix
touch "$SIL_HOME/simulate-updater"
run_plutonium plutonium
[ "$(wc -l < "$SIL_HOME/launcher-polls")" -gt 1 ]
grep -q '^==> Installing Plutonium' "$tmp/out"
[ "$(grep -c '^==> Sign in to Plutonium to finish setup' "$tmp/out")" = 1 ]
if grep -Eq 'left\)|Plutonium is ready' "$tmp/out"; then exit 1; fi
echo 'Installer shows progress until the launcher actually starts'
