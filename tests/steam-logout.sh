#!/bin/bash
# Verify kit/steam.sh logout (H3 failure propagation & BOM/malformed VDF/registry/unlink checks,
# H4 positive prefix-scoped Steam + helper shutdown verification & probe-error fail-safe &
# bounded wineserver wait, M17 active Steam download guard, strict preservation of installed
# games / libraries / saves, and SteamLibraryView / AppState wiring) without launching real Wine.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
kit=${KIT:-"$root/kit"}
steam_sh="$kit/steam.sh"

bash -n "$steam_sh"
bash -n "$kit/tools/steam-session.sh"

tmp=$(mktemp -d)
cleanup() {
  # Restore permissions inside tmp before deleting so readonly test fixtures clean cleanly.
  chmod -R u+rwx "$tmp" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT

home="$tmp/Siliconium With Spaces"
prefix="$home/prefix-steam"
steamdir="$prefix/drive_c/Program Files (x86)/Steam"
other_dir="$tmp/other-prefix/Steam"
fakebin="$tmp/fakebin"
wine_bin="$home/engine/lib/wine/x86_64-unix/wine"
wineserver_bin="$home/engine/bin/wineserver"

mkdir -p "$fakebin" "$(dirname -- "$wine_bin")" "$(dirname -- "$wineserver_bin")" "$other_dir"

cat > "$fakebin/ps" <<'EOF'
#!/bin/bash
if [ -e "$SIL_HOME/fail-ps" ]; then
  exit 1
fi
if [ "${1:-}" = "-p" ] && [ "${3:-}" = "-o" ] && [ "${4:-}" = "stat=" ]; then
  pid=${2:-}
  if [ "$pid" = "4322" ] && [ -e "$SIL_HOME/helper-zombie" ]; then
    echo "Z+"
    exit 0
  fi
  if [ "$pid" = "4322" ] && [ -e "$SIL_HOME/helper-exiting" ]; then
    echo "SE"
    exit 0
  fi
  exit 0
fi
if [ -f "$SIL_HOME/helper-polls" ]; then
  n=$(cat "$SIL_HOME/helper-polls")
  n=$((n + 1))
  printf '%s\n' "$n" > "$SIL_HOME/helper-polls"
  if [ -f "$SIL_HOME/helper-exit-on-poll" ] && [ "$n" -ge "$(cat "$SIL_HOME/helper-exit-on-poll")" ]; then
    rm -f "$SIL_HOME/helper-running" "$SIL_HOME/helper-exiting"
  fi
fi
if [ -e "$SIL_HOME/steam-running" ]; then
  echo "  4321 00:10 C:\\Program Files (x86)\\Steam\\Steam.exe"
fi
if [ -e "$SIL_HOME/helper-running" ]; then
  echo "  4322 00:10 C:\\Program Files (x86)\\Steam\\bin\\cef\\cef.win7x64\\steamwebhelper.exe --type=renderer"
fi
if [ -e "$SIL_HOME/other-helper-running" ]; then
  echo "  9999 00:10 steamwebhelper.exe"
fi
if [ -e "$SIL_HOME/large-ps" ]; then
  awk 'BEGIN { for (i = 10000; i < 15000; i++) printf "  %d 00:10 /usr/libexec/dummy-process-entry-with-padding-to-exceed-pipe-buffer %d\n", i, i }'
fi
EOF

cat > "$fakebin/lsof" <<'EOF'
#!/bin/bash
if [ -e "$SIL_HOME/fail-lsof" ]; then
  exit 1
fi
pid=""
while [ "$#" -gt 0 ]; do
  if [ "$1" = "-p" ]; then pid=$2; shift 2; continue; fi
  shift
done
if [ "$pid" = "4322" ] && [ -e "$SIL_HOME/fail-lsof-once" ]; then
  rm -f "$SIL_HOME/fail-lsof-once"
  exit 1
fi
if [ "$pid" = "4322" ] && { [ -e "$SIL_HOME/helper-zombie" ] || [ -e "$SIL_HOME/helper-exiting" ]; }; then
  exit 1
fi
case "$pid" in
  4321) printf 'n%s\n' "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam" ;;
  4322) printf 'n%s\n' "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam/bin/cef" ;;
  9999) printf 'n%s\n' "$SIL_OTHER_DIR" ;;
  *) exit 1 ;;
esac
EOF

cat > "$wineserver_bin" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$SIL_HOME/wineserver.log"
ws_n=0
if [ -f "$SIL_HOME/ws-calls" ]; then
  ws_n=$(cat "$SIL_HOME/ws-calls")
fi
ws_n=$((ws_n + 1))
printf '%s\n' "$ws_n" > "$SIL_HOME/ws-calls"
if [ -e "$SIL_HOME/hang-wineserver-ignore-term" ] && [ "${1:-}" = "-w" ]; then
  trap '' TERM
  while true; do /bin/sleep 1; done
fi
if [ -e "$SIL_HOME/hang-wineserver" ] && [ "${1:-}" = "-w" ]; then
  exec /bin/sleep 30
fi
if [ -e "$SIL_HOME/hang-wineserver-second" ] && [ "${1:-}" = "-w" ] && [ "$ws_n" -ge 2 ]; then
  exec /bin/sleep 30
fi
if [ -e "$SIL_HOME/delay-wineserver" ] && [ "${1:-}" = "-w" ] && [ "$ws_n" -eq 1 ]; then
  /bin/sleep 0.6
fi
EOF

cat > "$wine_bin" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$SIL_HOME/wine-calls.log"
if [ "${1:-}" = "reg" ]; then
  if [ -e "$SIL_HOME/fail-reg" ]; then
    exit 1
  fi
  if [ -e "$SIL_HOME/noop-reg" ]; then
    exit 0
  fi
  # Realistically mutate $WINEPREFIX/user.reg on `wine reg add`
  if [ "${2:-}" = "add" ] && [ -f "$WINEPREFIX/user.reg" ] && [ ! -L "$WINEPREFIX/user.reg" ]; then
    /usr/bin/python3 -I - "$WINEPREFIX/user.reg" "$3" "$5" "$7" "$9" <<'PY'
import os, sys, tempfile

reg_path, key_path, val_name, val_type, val_data = sys.argv[1:6]
rel = key_path
if rel.upper().startswith("HKCU\\"):
    rel = rel[5:]
sec_target = "[" + rel.replace("\\", "\\\\") + "]"
sec_low = sec_target.lower()

if val_type == "REG_DWORD":
    formatted = f'"{val_name}"=dword:{int(val_data, 0):08x}\n'
else:
    formatted = f'"{val_name}"="{val_data}"\n'

with open(reg_path, "r", encoding="utf-8", errors="surrogateescape") as f:
    lines = f.readlines()

out = []
in_sec = False
sec_found = False
val_written = False
val_key_low = f'"{val_name}"'.lower()

for line in lines:
    stripped = line.strip()
    if stripped.startswith("["):
        if in_sec and not val_written:
            out.append(formatted)
            val_written = True
        low = stripped.lower()
        if low == sec_low or low.startswith(sec_low + " "):
            in_sec = True
            sec_found = True
        else:
            in_sec = False
        out.append(line)
        continue
    if in_sec and "=" in stripped:
        k = stripped.split("=", 1)[0].strip().lower()
        if k == val_key_low:
            out.append(formatted)
            val_written = True
            continue
    out.append(line)

if in_sec and not val_written:
    out.append(formatted)
    val_written = True
if not sec_found:
    if out and not out[-1].endswith("\n"):
        out.append("\n")
    out.append(f"\n{sec_target} 1700000001\n")
    out.append(formatted)

fd, tmp = tempfile.mkstemp(prefix=".mock-reg-", dir=os.path.dirname(reg_path))
with os.fdopen(fd, "w", encoding="utf-8", errors="surrogateescape") as f:
    f.writelines(out)
os.replace(tmp, reg_path)
PY
  fi
  exit 0
fi
if [ "${1:-}" = "Steam.exe" ] && [ "${2:-}" = "-shutdown" ]; then
  if [ ! -e "$SIL_HOME/refuse-quit" ]; then
    rm -f "$SIL_HOME/steam-running"
  fi
fi
exit 0
EOF

chmod 700 "$fakebin/ps" "$fakebin/lsof" "$wineserver_bin" "$wine_bin"

run_steam() {
  SIL_HOME="$home" SIL_OTHER_DIR="$other_dir" PATH="$fakebin:$PATH" \
    SIL_STEAM_SHUTDOWN_TRIES=5 SIL_STEAM_SHUTDOWN_STEP=0.02 \
    SIL_STEAM_WINESERVER_WAIT_TRIES=4 SIL_STEAM_WINESERVER_WAIT_STEP=0.05 \
    SIL_STEAM_WINESERVER_TERM_TRIES=3 SIL_STEAM_WINESERVER_TERM_STEP=0.05 \
    SIL_STEAM_WINESERVER_KILL_TRIES=5 SIL_STEAM_WINESERVER_KILL_STEP=0.05 \
    /bin/bash "$steam_sh" "$@"
}

populate_fixture() {
  chmod -R u+rwx "$prefix" 2>/dev/null || true
  chmod 700 "$wineserver_bin" "$wine_bin" 2>/dev/null || true
  rm -rf "$prefix" "$home/cache" "$home/wine-calls.log" "$home/wineserver.log" "$home/ws-calls" \
         "$home/steam-running" "$home/helper-running" "$home/other-helper-running" \
         "$home/helper-zombie" "$home/helper-exiting" "$home/fail-lsof-once" \
         "$home/helper-polls" "$home/helper-exit-on-poll" "$home/large-ps" \
         "$home/refuse-quit" "$home/fail-ps" "$home/fail-lsof" "$home/fail-reg" "$home/noop-reg" \
         "$home/hang-wineserver" "$home/hang-wineserver-ignore-term" "$home/hang-wineserver-second" \
         "$home/delay-wineserver" "$home/external-drives.conf" "$home/settings.conf"
  mkdir -p \
    "$steamdir/config" \
    "$steamdir/bin/cef" \
    "$steamdir/logs" \
    "$steamdir/appcache" \
    "$steamdir/steamapps/common/Call of Duty Modern Warfare 2" \
    "$steamdir/userdata/123456/config" \
    "$prefix/drive_c/users/crossover/AppData/Local/Steam/htmlcache/Default/Network" \
    "$prefix/drive_c/users/altuser/AppData/Local/Steam/htmlcache/Default" \
    "$prefix/dosdevices" \
    "$home/cache"

  touch "$steamdir/Steam.exe"
  printf 'fake-game\n' > "$steamdir/steamapps/common/Call of Duty Modern Warfare 2/iw4sp.exe"
  printf '"AppState" { "StateFlags" "4" "installdir" "Call of Duty Modern Warfare 2" }\n' > "$steamdir/steamapps/appmanifest_10180.acf"
  printf '"libraryfolders" { "0" { "path" "C:\\\\Program Files (x86)\\\\Steam" } }\n' > "$steamdir/config/libraryfolders.vdf"
  cp "$steamdir/config/libraryfolders.vdf" "$steamdir/steamapps/libraryfolders.vdf"
  printf 'save-data\n' > "$steamdir/userdata/123456/config/localconfig.vdf"
  printf 'd|/Volumes/SSD\n' > "$home/external-drives.conf"
  printf 'IW5_DIR=/tmp/iw5\n' > "$home/settings.conf"
  ln -sfn "../drive_c" "$prefix/dosdevices/c:"

  # Auth & session artifacts that MUST be cleared
  printf '"users" { "76561198000000001" { "AccountName" "testacct" "MostRecent" "1" } }\n' > "$steamdir/config/loginusers.vdf"
  printf '"MachineUserConfigStore" { "Software" { "Valve" { "Steam" { "ConnectCache" { "12341" "deadbeef" } } } } }\n' \
    > "$prefix/drive_c/users/crossover/AppData/Local/Steam/local.vdf"
  printf '"MachineUserConfigStore" { "Software" { "Valve" { "Steam" { "ConnectCache" { "56781" "cafebabe" } } } } }\n' \
    > "$prefix/drive_c/users/altuser/AppData/Local/Steam/local.vdf"
  printf 'cookie\n' > "$prefix/drive_c/users/crossover/AppData/Local/Steam/htmlcache/Default/Network/Cookies"
  printf 'cookie2\n' > "$prefix/drive_c/users/altuser/AppData/Local/Steam/htmlcache/Default/Cookies"
  printf 'sentry1\n' > "$steamdir/ssfn1234567890"
  printf 'sentry2\n' > "$steamdir/ssfn9876543210"
  printf '[2026-12-20 12:00:00] [Logged On, 5, 16]\n' > "$steamdir/logs/connection_log.txt"
  printf 'pkgdata' > "$steamdir/appcache/packageinfo.vdf"
  printf 'stamp123\n' > "$home/cache/steam-license.stamp"
  printf '1:40:1700000000:4321\n' > "$home/cache/steam-session.mark"

  cat > "$steamdir/config/config.vdf" <<'VDF'
"InstallConfigStore"
{
	"Software"
	{
		"Valve"
		{
			"Steam"
			{
				"AutoUpdateWindowEnabled"		"0"
				// Keep comments and values equal to Accounts intact
				"ExampleLabel"		"Accounts"
				"Accounts"
				{
					"testacct"
					{
						"SteamID"		"76561198000000001"
						"Nested"		"a \"quoted\" {brace}"
					}
				}
				"BaseInstallFolder_1"		"D:\\SteamLibrary"
				"ConnectCache"
				{
					"abcd12341"		"01000000abcdef"
				}
				"DownloadThrottleKbps"		"0"
			}
		}
	}
}
VDF
  chmod 600 "$steamdir/config/config.vdf"

  cat > "$prefix/user.reg" <<'REG'
WINE REGISTRY Version 2

[Software\\Valve\\Steam] 1700000000
"AutoLoginUser"="testacct"
"RememberPassword"=dword:00000001
"AlreadyRetriedOfflineMode"=dword:00000001
"Language"="english"

[Software\\Valve\\Steam\\ActiveProcess] 1700000000
"ActiveUser"=dword:00012345
"pid"=dword:000010e1
"Universe"="Public"
REG
}

# 1. Missing Steam.exe fails cleanly.
if out=$(run_steam logout 2>&1); then
  echo "ERROR: expected logout failure when Steam.exe is missing" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "Steam is not installed"

# 2. Offline logout with Wine present strips all auth/session state and preserves games/libraries/saves.
populate_fixture
st_before=$(run_steam status)
printf '%s\n' "$st_before" | grep -Fq "signedin=yes"

out=$(run_steam logout 2>&1)
printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"

[ ! -e "$steamdir/config/loginusers.vdf" ]
[ ! -e "$prefix/drive_c/users/crossover/AppData/Local/Steam/local.vdf" ]
[ ! -e "$prefix/drive_c/users/altuser/AppData/Local/Steam/local.vdf" ]
[ ! -e "$prefix/drive_c/users/crossover/AppData/Local/Steam/htmlcache" ]
[ ! -e "$prefix/drive_c/users/altuser/AppData/Local/Steam/htmlcache" ]
[ ! -e "$steamdir/ssfn1234567890" ]
[ ! -e "$steamdir/ssfn9876543210" ]
[ ! -e "$steamdir/appcache/packageinfo.vdf" ]
[ ! -e "$home/cache/steam-license.stamp" ]
[ ! -e "$home/cache/steam-session.mark" ]
[ ! -e "$steamdir/logs/connection_log.txt" ]

if grep -Fq "testacct" "$steamdir/config/config.vdf"; then
  echo "ERROR: Accounts block leaked in config.vdf" >&2
  exit 1
fi
if grep -Fq "ConnectCache" "$steamdir/config/config.vdf"; then
  echo "ERROR: ConnectCache block leaked in config.vdf" >&2
  exit 1
fi
grep -Fq '"AutoUpdateWindowEnabled"' "$steamdir/config/config.vdf"
grep -Fq '"ExampleLabel"		"Accounts"' "$steamdir/config/config.vdf"
grep -Fq '"BaseInstallFolder_1"' "$steamdir/config/config.vdf"
grep -Fq '"DownloadThrottleKbps"' "$steamdir/config/config.vdf"
[ "$(stat -f '%Lp' "$steamdir/config/config.vdf")" = "600" ]

grep -Fq 'reg add HKCU\Software\Valve\Steam /v AutoLoginUser /t REG_SZ /d  /f' "$home/wine-calls.log"
grep -Fq 'reg add HKCU\Software\Valve\Steam /v RememberPassword /t REG_DWORD /d 0 /f' "$home/wine-calls.log"
grep -Fq 'reg add HKCU\Software\Valve\Steam /v AlreadyRetriedOfflineMode /t REG_DWORD /d 0 /f' "$home/wine-calls.log"
grep -Fq 'reg add HKCU\Software\Valve\Steam\ActiveProcess /v ActiveUser /t REG_DWORD /d 0 /f' "$home/wine-calls.log"
grep -Fq 'reg add HKCU\Software\Valve\Steam\ActiveProcess /v pid /t REG_DWORD /d 0 /f' "$home/wine-calls.log"

# Verify final flushed user.reg values were actually updated (H3) and wineserver -w ran both pre-mutation and post-reg (H4)
grep -Fq '"AutoLoginUser"=""' "$prefix/user.reg"
grep -Fq '"RememberPassword"=dword:00000000' "$prefix/user.reg"
grep -Fq '"AlreadyRetriedOfflineMode"=dword:00000000' "$prefix/user.reg"
grep -Fq '"ActiveUser"=dword:00000000' "$prefix/user.reg"
grep -Fq '"pid"=dword:00000000' "$prefix/user.reg"
grep -Fq '"Language"="english"' "$prefix/user.reg"
grep -Fq '"Universe"="Public"' "$prefix/user.reg"
[ "$(cat "$home/ws-calls")" -eq 2 ]

# Games, libraries, external drives, dosdevices, userdata, settings.conf strictly preserved
[ -f "$steamdir/steamapps/common/Call of Duty Modern Warfare 2/iw4sp.exe" ]
[ -f "$steamdir/steamapps/appmanifest_10180.acf" ]
[ -f "$steamdir/config/libraryfolders.vdf" ]
[ -f "$steamdir/steamapps/libraryfolders.vdf" ]
[ -f "$steamdir/userdata/123456/config/localconfig.vdf" ]
[ -f "$home/external-drives.conf" ]
[ -L "$prefix/dosdevices/c:" ]
[ -f "$home/settings.conf" ]
[ -f "$steamdir/Steam.exe" ]

st_after=$(run_steam status)
printf '%s\n' "$st_after" | grep -Fq "signedin=no"

# 2b. Negative control (H3): silent no-op Wine reg add (exits 0 without modifying user.reg) MUST FAIL logout non-zero.
populate_fixture
touch "$home/noop-reg"
if out=$(run_steam logout 2>&1); then
  echo "ERROR: expected logout failure when wine reg add is a silent no-op leaving user.reg populated" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Steam logout was incomplete"
if printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"; then
  echo "ERROR: false success printed when wine reg add did not clear user.reg" >&2
  exit 1
fi

# 2c. Symlinked (valid & dangling) and non-directory htmlcache entries are unlinked cleanly without following symlink targets (H3).
populate_fixture
ext_target="$tmp/external-htmlcache-target"
mkdir -p "$ext_target"
printf 'keep-me\n' > "$ext_target/keep.txt"
rm -rf "$prefix/drive_c/users/crossover/AppData/Local/Steam/htmlcache"
ln -s "$ext_target" "$prefix/drive_c/users/crossover/AppData/Local/Steam/htmlcache"
rm -rf "$prefix/drive_c/users/altuser/AppData/Local/Steam/htmlcache"
printf 'not-a-dir\n' > "$prefix/drive_c/users/altuser/AppData/Local/Steam/htmlcache"
mkdir -p "$prefix/drive_c/users/danglinguser/AppData/Local/Steam"
ln -s "$tmp/nonexistent-cache-target" "$prefix/drive_c/users/danglinguser/AppData/Local/Steam/htmlcache"
out=$(run_steam logout 2>&1)
printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"
[ ! -e "$prefix/drive_c/users/crossover/AppData/Local/Steam/htmlcache" ]
[ ! -L "$prefix/drive_c/users/crossover/AppData/Local/Steam/htmlcache" ]
[ ! -e "$prefix/drive_c/users/altuser/AppData/Local/Steam/htmlcache" ]
[ ! -L "$prefix/drive_c/users/danglinguser/AppData/Local/Steam/htmlcache" ]
[ -f "$ext_target/keep.txt" ]

# 2d. Non-regular user.reg (directory or symlink) MUST fail logout non-zero instead of silently skipping (H3).
populate_fixture
rm -f "$prefix/user.reg"
mkdir "$prefix/user.reg"
if out=$(run_steam logout 2>&1); then
  echo "ERROR: expected logout failure when user.reg is a directory" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Steam logout was incomplete"
populate_fixture
mv "$prefix/user.reg" "$tmp/user.reg.real"
ln -s "$tmp/user.reg.real" "$prefix/user.reg"
if out=$(run_steam logout 2>&1); then
  echo "ERROR: expected logout failure when user.reg is a symlink" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Steam logout was incomplete"

# 2e. Inaccessible config directory (chmod 000) is distinguished from absent and fails logout non-zero (H3).
populate_fixture
chmod 000 "$steamdir/config"
if out=$(run_steam logout 2>&1); then
  chmod 700 "$steamdir/config"
  echo "ERROR: expected logout failure when config directory is chmod 000" >&2
  exit 1
fi
chmod 700 "$steamdir/config"
printf '%s\n' "$out" | grep -Fq "ERROR: Steam logout was incomplete"

# 3. Running Steam + helper logout shuts down gracefully and waits for helper before clearing auth, never kills wineserver (H4).
populate_fixture
touch "$home/steam-running" "$home/helper-running"
printf '0\n' > "$home/helper-polls"
printf '3\n' > "$home/helper-exit-on-poll"
out=$(run_steam logout 2>&1)
printf '%s\n' "$out" | grep -Fq "==> Closing Steam for Windows..."
printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"
grep -Fq "Steam.exe -shutdown" "$home/wine-calls.log"
if grep -Fq -- "-k" "$home/wineserver.log" 2>/dev/null; then
  echo "ERROR: logout must never kill wineserver" >&2
  exit 1
fi
[ ! -e "$home/steam-running" ]
[ ! -e "$home/helper-running" ]
[ ! -e "$steamdir/config/loginusers.vdf" ]

# 4. If Steam refuses to close, logout fails cleanly WITHOUT wiping auth files (H4).
populate_fixture
touch "$home/steam-running" "$home/refuse-quit"
if out=$(run_steam logout 2>&1); then
  echo "ERROR: expected logout failure when Steam refuses to close" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "still running"
[ -f "$steamdir/config/loginusers.vdf" ]
[ -f "$prefix/drive_c/users/crossover/AppData/Local/Steam/local.vdf" ]

# 4b. If Steam.exe exited but prefix steamwebhelper.exe stays alive, logout MUST fail without touching files (H4).
populate_fixture
touch "$home/helper-running"
if out=$(run_steam logout 2>&1); then
  echo "ERROR: expected logout failure when prefix steamwebhelper.exe stays alive" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "still running"
[ -f "$steamdir/config/loginusers.vdf" ]
[ -f "$prefix/drive_c/users/crossover/AppData/Local/Steam/local.vdf" ]

# 4c. ps probe failure MUST fail safely without touching auth files (H4).
populate_fixture
touch "$home/fail-ps"
if out=$(run_steam logout 2>&1); then
  echo "ERROR: expected logout failure when ps fails" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "process inspection failed"
[ -f "$steamdir/config/loginusers.vdf" ]
[ -f "$prefix/drive_c/users/crossover/AppData/Local/Steam/local.vdf" ]

# 4d. lsof probe failure on a live candidate PID MUST fail safely without touching auth files (H4).
populate_fixture
touch "$home/helper-running" "$home/fail-lsof"
if out=$(run_steam logout 2>&1); then
  echo "ERROR: expected logout failure when lsof fails on live candidate" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "process inspection failed"
[ -f "$steamdir/config/loginusers.vdf" ]

# 4d2. Large process table (>250KB) + lsof failure on live helper MUST NOT SIGPIPE/misclassify helper as absent (H4).
populate_fixture
touch "$home/helper-running" "$home/large-ps" "$home/fail-lsof"
if out=$(run_steam logout 2>&1); then
  echo "ERROR: expected logout failure on large ps table when lsof fails on live helper" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "process inspection failed"
[ -f "$steamdir/config/loginusers.vdf" ]
[ -f "$prefix/drive_c/users/crossover/AppData/Local/Steam/local.vdf" ]

# 4e. Unrelated steamwebhelper.exe in another prefix/dir is ignored (strict prefix scoping) (H4).
populate_fixture
touch "$home/other-helper-running"
out=$(run_steam logout 2>&1)
printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"
[ ! -e "$steamdir/config/loginusers.vdf" ]

# 4e2. Dead zombie (Z) helper whose lsof fails is treated as already exited.
populate_fixture
touch "$home/steam-running" "$home/helper-running" "$home/helper-zombie"
out=$(run_steam quit 2>&1)
[ ! -e "$home/steam-running" ]

# 4e3. Mid-exit (E / P_WEXIT) helper whose lsof fails during teardown waits cleanly instead of failing inspection.
populate_fixture
touch "$home/steam-running" "$home/helper-running" "$home/helper-exiting"
printf '0\n' > "$home/helper-polls"
printf '4\n' > "$home/helper-exit-on-poll"
out=$(run_steam quit 2>&1)
[ ! -e "$home/steam-running" ]
[ ! -e "$home/helper-running" ]

# 4e4. Transient single-poll lsof failure during shutdown retries cleanly instead of aborting handoff.
populate_fixture
touch "$home/steam-running" "$home/helper-running" "$home/fail-lsof-once"
printf '0\n' > "$home/helper-polls"
printf '3\n' > "$home/helper-exit-on-poll"
out=$(run_steam quit 2>&1)
[ ! -e "$home/steam-running" ]
[ ! -e "$home/helper-running" ]

# Helper: assert 100% of auth fixtures remain untouched when pre-mutation quiescence fails (H4).
assert_auth_fixtures_untouched() {
  [ -f "$steamdir/config/loginusers.vdf" ]
  [ -f "$prefix/drive_c/users/crossover/AppData/Local/Steam/local.vdf" ]
  [ -f "$prefix/drive_c/users/altuser/AppData/Local/Steam/local.vdf" ]
  [ -f "$prefix/drive_c/users/crossover/AppData/Local/Steam/htmlcache/Default/Network/Cookies" ]
  [ -f "$prefix/drive_c/users/altuser/AppData/Local/Steam/htmlcache/Default/Cookies" ]
  [ -f "$steamdir/ssfn1234567890" ]
  [ -f "$steamdir/ssfn9876543210" ]
  [ -f "$steamdir/appcache/packageinfo.vdf" ]
  [ -f "$home/cache/steam-license.stamp" ]
  [ -f "$home/cache/steam-session.mark" ]
  [ -f "$steamdir/logs/connection_log.txt" ]
  grep -Fq '"testacct"' "$steamdir/config/config.vdf"
  grep -Fq '"ConnectCache"' "$steamdir/config/config.vdf"
  grep -Fq '"AutoLoginUser"="testacct"' "$prefix/user.reg"
  grep -Fq '"RememberPassword"=dword:00000001' "$prefix/user.reg"
}

# 4f. Initial wineserver -w timeout occurs BEFORE any auth mutation, never calls -k, leaves ALL auth fixtures 100% untouched (H4).
populate_fixture
touch "$home/hang-wineserver"
if out=$(run_steam logout 2>&1); then
  echo "ERROR: expected logout failure when initial wineserver -w exceeds bounded wait" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "timed out waiting for Wine server"
if printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"; then
  echo "ERROR: false success printed on initial wineserver timeout" >&2
  exit 1
fi
if grep -Fq -- "-k" "$home/wineserver.log" 2>/dev/null; then
  echo "ERROR: logout must never kill wineserver on timeout" >&2
  exit 1
fi
assert_auth_fixtures_untouched

# 4g. SIGTERM-ignoring wineserver -w waiter escalates to SIGKILL and exits cleanly in bounded time (no unbounded wait) (H4).
populate_fixture
touch "$home/hang-wineserver-ignore-term"
t0=$(date +%s)
if out=$(run_steam logout 2>&1); then
  echo "ERROR: expected logout failure when SIGTERM-ignoring wineserver -w times out" >&2
  exit 1
fi
t1=$(date +%s)
[ $((t1 - t0)) -lt 8 ]
printf '%s\n' "$out" | grep -Fq "timed out waiting for Wine server"
assert_auth_fixtures_untouched

# 4h. Missing / non-executable wineserver MUST fail safely non-zero BEFORE mutating any auth fixture (H4).
populate_fixture
chmod 600 "$wineserver_bin"
if out=$(run_steam logout 2>&1); then
  chmod 700 "$wineserver_bin"
  echo "ERROR: expected logout failure when wineserver executable is unavailable" >&2
  exit 1
fi
chmod 700 "$wineserver_bin"
printf '%s\n' "$out" | grep -Fq "Wine server is unavailable"
assert_auth_fixtures_untouched

# 4i. Post-registry wineserver -w timeout (2nd call after wine reg add) MUST fail logout non-zero (H4).
populate_fixture
touch "$home/hang-wineserver-second"
if out=$(run_steam logout 2>&1); then
  echo "ERROR: expected logout failure when post-registry wineserver -w times out" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "timed out waiting for Steam Wine server to flush registry changes"
if printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"; then
  echo "ERROR: false success printed on post-registry wineserver timeout" >&2
  exit 1
fi

# 5. Offline logout when Wine binary is absent still resets user.reg keys directly.
populate_fixture
chmod 600 "$wine_bin"
out=$(run_steam logout 2>&1)
chmod 700 "$wine_bin"
printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"
grep -Fq '"AutoLoginUser"=""' "$prefix/user.reg"
grep -Fq '"RememberPassword"=dword:00000000' "$prefix/user.reg"
grep -Fq '"AlreadyRetriedOfflineMode"=dword:00000000' "$prefix/user.reg"
grep -Fq '"ActiveUser"=dword:00000000' "$prefix/user.reg"
grep -Fq '"pid"=dword:00000000' "$prefix/user.reg"
grep -Fq '"Language"="english"' "$prefix/user.reg"
grep -Fq '"Universe"="Public"' "$prefix/user.reg"

# 5b. UTF-8 BOM-prefixed config.vdf is stripped cleanly while preserving BOM and other keys (H3).
populate_fixture
/usr/bin/python3 - "$steamdir/config/config.vdf" <<'PY'
import sys
p = sys.argv[1]
raw = open(p, "rb").read()
open(p, "wb").write(b"\xef\xbb\xbf" + raw)
PY
out=$(run_steam logout 2>&1)
printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"
/usr/bin/python3 - "$steamdir/config/config.vdf" <<'PY'
import sys
raw = open(sys.argv[1], "rb").read()
assert raw.startswith(b"\xef\xbb\xbf"), "UTF-8 BOM should be preserved"
txt = raw.decode("utf-8-sig")
assert "testacct" not in txt, "Accounts block leaked in BOM config.vdf"
assert "ConnectCache" not in txt, "ConnectCache block leaked in BOM config.vdf"
assert '"AutoUpdateWindowEnabled"' in txt, "Non-auth setting lost in BOM config.vdf"
PY

# 5c. Malformed config.vdf causes logout to fail non-zero and preserves the file untouched (H3).
populate_fixture
printf '"InstallConfigStore" { "Accounts" { "unterminated"\n' > "$steamdir/config/config.vdf"
before_malformed=$(cat "$steamdir/config/config.vdf")
if out=$(run_steam logout 2>&1); then
  echo "ERROR: expected logout failure on malformed config.vdf" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Steam logout was incomplete"
if printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"; then
  echo "ERROR: false success printed on malformed config.vdf" >&2
  exit 1
fi
[ "$(cat "$steamdir/config/config.vdf")" = "$before_malformed" ]

# 5d. Unreadable config.vdf causes logout to fail non-zero (H3).
populate_fixture
chmod 000 "$steamdir/config/config.vdf"
if out=$(run_steam logout 2>&1); then
  chmod 600 "$steamdir/config/config.vdf"
  echo "ERROR: expected logout failure on unreadable config.vdf" >&2
  exit 1
fi
chmod 600 "$steamdir/config/config.vdf"
printf '%s\n' "$out" | grep -Fq "ERROR: Steam logout was incomplete"
if printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"; then
  echo "ERROR: false success printed on unreadable config.vdf" >&2
  exit 1
fi

# 5e. Wine reg failure MUST fail logout non-zero (no || true swallowing!) (H3).
populate_fixture
touch "$home/fail-reg"
if out=$(run_steam logout 2>&1); then
  echo "ERROR: expected logout failure when wine reg fails" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Steam logout was incomplete"
if printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"; then
  echo "ERROR: false success printed when wine reg failed" >&2
  exit 1
fi

# 5f. Unreadable user.reg in offline mode MUST fail logout non-zero (H3).
populate_fixture
chmod 600 "$wine_bin"
chmod 000 "$prefix/user.reg"
if out=$(run_steam logout 2>&1); then
  chmod 600 "$prefix/user.reg"
  chmod 700 "$wine_bin"
  echo "ERROR: expected logout failure on unreadable offline user.reg" >&2
  exit 1
fi
chmod 600 "$prefix/user.reg"
chmod 700 "$wine_bin"
printf '%s\n' "$out" | grep -Fq "ERROR: Steam logout was incomplete"
if printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"; then
  echo "ERROR: false success printed on unreadable offline user.reg" >&2
  exit 1
fi

# 5g. Unremovable auth artifact (read-only config dir preventing unlink) MUST fail logout non-zero (H3).
populate_fixture
chmod 500 "$steamdir/config"
if out=$(run_steam logout 2>&1); then
  chmod 700 "$steamdir/config"
  echo "ERROR: expected logout failure when loginusers.vdf cannot be unlinked" >&2
  exit 1
fi
chmod 700 "$steamdir/config"
printf '%s\n' "$out" | grep -Fq "ERROR: Steam logout was incomplete"
if printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"; then
  echo "ERROR: false success printed when loginusers.vdf remained" >&2
  exit 1
fi

# 6. Prefix-scoped lifecycle lock blocks competing Store/Workshop/Open commands mid-logout and reclaims stale dead-PID locks (M17).
populate_fixture
touch "$home/delay-wineserver"
SIL_HOME="$home" SIL_OTHER_DIR="$other_dir" PATH="$fakebin:$PATH" \
  SIL_STEAM_SHUTDOWN_TRIES=5 SIL_STEAM_SHUTDOWN_STEP=0.02 \
  SIL_STEAM_WINESERVER_WAIT_TRIES=40 SIL_STEAM_WINESERVER_WAIT_STEP=0.05 \
  /bin/bash "$steam_sh" logout > "$tmp/bg-logout.out" 2>&1 &
bg_pid=$!
for _ in $(seq 1 40); do
  [ -f "$home/cache/steam-lifecycle.lock/owner" ] && break
  /bin/sleep 0.02
done
[ -f "$home/cache/steam-lifecycle.lock/owner" ]
for competing in "store mw2" "workshop bo3" "open"; do
  if comp_out=$(run_steam $competing 2>&1); then
    wait "$bg_pid" || true
    echo "ERROR: expected '$competing' to be rejected while logout holds lifecycle lock" >&2
    exit 1
  fi
  printf '%s\n' "$comp_out" | grep -Fq "already in progress"
done
wait "$bg_pid"
grep -Fq "==> Logged out of Steam" "$tmp/bg-logout.out"
[ ! -e "$home/cache/steam-lifecycle.lock" ]
# Stale dead-PID lock is reclaimed cleanly.
populate_fixture
mkdir -p "$home/prefix-mw19-steam-native" "$home/prefix-coldwar-steam-crossarch"
cat > "$home/prefix-mw19-steam-native/user.reg" <<'MW19REG'
WINE REGISTRY Version 2

[Software\\Valve\\Steam] 1700000000
"AutoLoginUser"="mw19user"
"RememberPassword"=dword:00000001

[Software\\Valve\\Steam\\ActiveProcess] 1700000000
"ActiveUser"=dword:00001234
"pid"=dword:00005678
MW19REG
cp "$home/prefix-mw19-steam-native/user.reg" "$home/prefix-coldwar-steam-crossarch/user.reg"
/bin/bash -c 'exit 0' &
dead_pid=$!
wait "$dead_pid"
mkdir -p "$home/cache/steam-lifecycle.lock"
printf '%s:logout\n' "$dead_pid" > "$home/cache/steam-lifecycle.lock/owner"
out=$(run_steam logout 2>&1)
printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"
[ ! -e "$home/cache/steam-lifecycle.lock" ]
grep -Fq '"AutoLoginUser"=""' "$home/prefix-mw19-steam-native/user.reg"
grep -Fq '"RememberPassword"=dword:00000000' "$home/prefix-mw19-steam-native/user.reg"
grep -Fq '"ActiveUser"=dword:00000000' "$home/prefix-mw19-steam-native/user.reg"
grep -Fq '"pid"=dword:00000000' "$home/prefix-mw19-steam-native/user.reg"
grep -Fq '"AutoLoginUser"=""' "$home/prefix-coldwar-steam-crossarch/user.reg"
grep -Fq '"RememberPassword"=dword:00000000' "$home/prefix-coldwar-steam-crossarch/user.reg"
grep -Fq '"ActiveUser"=dword:00000000' "$home/prefix-coldwar-steam-crossarch/user.reg"
grep -Fq '"pid"=dword:00000000' "$home/prefix-coldwar-steam-crossarch/user.reg"

# 7. SwiftUI & AppState wiring checks (H3 + M17 + M15 + M12).
grep -Fq '@Published private(set) var loggingOutSteam = false' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'var hasActiveSteamDownload: Bool' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'entry.state == "downloading" || entry.tools.values.contains("downloading")' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'var canLogOutSteam: Bool' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq '!hasActiveSteamDownload && !mw3DownloadActive' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'var canOpenSteamStoreOrWorkshop: Bool' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'guard canOpenSteamStoreOrWorkshop else { return }' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'steamLibraryRefreshFailed = true' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'mw3RetiredOpIDs' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'func logOutSteam()' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'runScript("steam.sh", ["logout"], title: "Logging out of Steam...")' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'Label("Log Out", systemImage: "rectangle.portrait.and.arrow.right")' "$root/app/Sources/Siliconium/Views.swift"
grep -Fq '.confirmationDialog("Log out of Steam?", isPresented: $confirmLogOutSteam)' "$root/app/Sources/Siliconium/Views.swift"
grep -Fq '.disabled(!steamReady || !state.canOpenSteamStoreOrWorkshop)' "$root/app/Sources/Siliconium/Views.swift"

# 8. Executable Swift lifecycle, settings, PE32/ZIP parity, and M17 unit tests (M12, H7, M14, M15, M17).
swift_test_dir="$tmp/swift-lifecycle"
mkdir -p "$swift_test_dir"
sed 's/^@main$/\/\/ @main stripped for test harness/' "$root/app/Sources/Siliconium/Views.swift" > "$swift_test_dir/Views.swift"
swift_srcs=("$swift_test_dir/Views.swift" "$root/tests/steam-mw3-lifecycle.swift")
for sf in "$root/app/Sources/Siliconium/"*.swift; do
  [ "$(basename -- "$sf")" = "Views.swift" ] && continue
  swift_srcs+=("$sf")
done
swiftc_args=(-parse-as-library -target arm64-apple-macosx15.0)
if [ -d "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins" ]; then
  swiftc_args+=(-plugin-path "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins")
fi
swiftc "${swiftc_args[@]}" "${swift_srcs[@]}" -o "$swift_test_dir/steam-mw3-lifecycle"
SIL_HOME="$tmp/swift-sil-home" "$swift_test_dir/steam-mw3-lifecycle"

echo "PASS steam logout H3 post-verify/noop-reg/htmlcache/user.reg, H4 pre-mutation quiesce/SIGPIPE/bounded-wait, M17 lock+guards, and Swift M12/M14/M15/M17/H7 lifecycle tests"
