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
cat > "$tmp/bin/curl" <<'MOCK'
#!/bin/bash
echo 'fetch' >> "$SIL_HOME/attempts"
[ ! -f "$SIL_HOME/offline" ] || exit 1
while [ "$1" != -o ]; do shift; done
printf MZ > "$2"
dd if=/dev/zero bs=1024 count=1000 >> "$2" 2>/dev/null
MOCK
printf '#!/bin/bash\nexit 1\n' > "$tmp/bin/pgrep"
printf '#!/bin/bash\n/bin/sleep 0.015\n' > "$tmp/bin/sleep"
printf '#!/bin/bash\n[ "$WINEPREFIX" = "$SIL_HOME/prefix" ] || exit 1\n' > "$engine/bin/wineserver"
cat > "$wine" <<'MOCK'
#!/bin/bash
plut="$WINEPREFIX/drive_c/users/crossover/AppData/Local/Plutonium"
case "$1" in
  wineboot) mkdir -p "$WINEPREFIX/drive_c"; touch "$WINEPREFIX/system.reg" ;;
  reg) exit 0 ;;
  plutonium.exe|*/plutonium-launcher-win32.exe)
    [ ! -e "$SIL_HOME/failed" ] || exit 2
    mkdir -p "$plut/bin"
    touch "$plut/bin/plutonium-launcher-win32.exe" "$plut/bin/plutonium-bootstrapper-win32.exe"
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
