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
if [ -f "$SIL_HOME/helper-polls" ]; then
  n=$(cat "$SIL_HOME/helper-polls")
  n=$((n + 1))
  printf '%s\n' "$n" > "$SIL_HOME/helper-polls"
  if [ -f "$SIL_HOME/helper-exit-on-poll" ] && [ "$n" -ge "$(cat "$SIL_HOME/helper-exit-on-poll")" ]; then
    rm -f "$SIL_HOME/helper-running"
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
if [ -e "$SIL_HOME/hang-wineserver" ] && [ "${1:-}" = "-w" ]; then
  /bin/sleep 30
fi
EOF

cat > "$wine_bin" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$SIL_HOME/wine-calls.log"
if [ "${1:-}" = "reg" ] && [ -e "$SIL_HOME/fail-reg" ]; then
  exit 1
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
    /bin/bash "$steam_sh" "$@"
}

populate_fixture() {
  chmod -R u+rwx "$prefix" 2>/dev/null || true
  rm -rf "$prefix" "$home/cache" "$home/wine-calls.log" "$home/wineserver.log" \
         "$home/steam-running" "$home/helper-running" "$home/other-helper-running" \
         "$home/helper-polls" "$home/helper-exit-on-poll" \
         "$home/refuse-quit" "$home/fail-ps" "$home/fail-lsof" "$home/fail-reg" \
         "$home/hang-wineserver" "$home/external-drives.conf" "$home/settings.conf"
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

# 4e. Unrelated steamwebhelper.exe in another prefix/dir is ignored (strict prefix scoping) (H4).
populate_fixture
touch "$home/other-helper-running"
out=$(run_steam logout 2>&1)
printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"
[ ! -e "$steamdir/config/loginusers.vdf" ]

# 4f. Bounded wineserver -w wait times out safely (never hangs unbounded, never calls -k, never reports success) (H4).
populate_fixture
touch "$home/hang-wineserver"
if out=$(run_steam logout 2>&1); then
  echo "ERROR: expected logout failure when wineserver -w exceeds bounded wait" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "ERROR: Steam logout was incomplete"
if printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"; then
  echo "ERROR: false success printed on wineserver timeout" >&2
  exit 1
fi
if grep -Fq -- "-k" "$home/wineserver.log" 2>/dev/null; then
  echo "ERROR: logout must never kill wineserver on timeout" >&2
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

# 6. SwiftUI & AppState wiring checks (H3 + M17).
grep -Fq '@Published private(set) var loggingOutSteam = false' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'var hasActiveSteamDownload: Bool' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'entry.state == "downloading" || entry.tools.values.contains("downloading")' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'var canLogOutSteam: Bool' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq '!hasActiveSteamDownload && !mw3DownloadActive' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'func logOutSteam()' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'runScript("steam.sh", ["logout"], title: "Logging out of Steam...")' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'Label("Log Out", systemImage: "rectangle.portrait.and.arrow.right")' "$root/app/Sources/Siliconium/Views.swift"
grep -Fq '.confirmationDialog("Log out of Steam?", isPresented: $confirmLogOutSteam)' "$root/app/Sources/Siliconium/Views.swift"

echo "PASS steam logout H3 failure propagation/BOM/VDF/reg/unlink, H4 prefix+helper+probe+bounded wait, M17 active-download guard, preservation, and SwiftUI wiring"
