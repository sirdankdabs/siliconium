#!/bin/bash
# Verify kit/steam.sh logout (auth/token/session cleanup, atomic config.vdf
# stripping, Wine registry + offline user.reg reset, graceful shutdown of
# running Steam, strict preservation of installed games / libraries / saves,
# and SteamLibraryView / AppState wiring) without launching real Wine or Steam.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
kit=${KIT:-"$root/kit"}
steam_sh="$kit/steam.sh"

bash -n "$steam_sh"

tmp=$(mktemp -d)
cleanup() {
  rm -rf "$tmp"
}
trap cleanup EXIT

home="$tmp/Siliconium With Spaces"
prefix="$home/prefix-steam"
steamdir="$prefix/drive_c/Program Files (x86)/Steam"
fakebin="$tmp/fakebin"
wine_bin="$home/engine/lib/wine/x86_64-unix/wine"
wineserver_bin="$home/engine/bin/wineserver"

mkdir -p "$fakebin" "$(dirname -- "$wine_bin")" "$(dirname -- "$wineserver_bin")"

cat > "$fakebin/ps" <<'EOF'
#!/bin/bash
if [ -e "$SIL_HOME/steam-running" ]; then
  echo "  4321 00:10 Steam.exe"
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
printf '%s\n' "$*" >> "$SIL_HOME/wine-calls.log"
if [ "${1:-}" = "Steam.exe" ] && [ "${2:-}" = "-shutdown" ]; then
  if [ ! -e "$SIL_HOME/refuse-quit" ]; then
    rm -f "$SIL_HOME/steam-running"
  fi
fi
exit 0
EOF

chmod 700 "$fakebin/ps" "$fakebin/lsof" "$wineserver_bin" "$wine_bin"

run_steam() {
  SIL_HOME="$home" PATH="$fakebin:$PATH" /bin/bash "$steam_sh" "$@"
}

populate_fixture() {
  rm -rf "$prefix" "$home/cache" "$home/wine-calls.log" "$home/wineserver.log" \
         "$home/steam-running" "$home/refuse-quit" "$home/external-drives.conf" "$home/settings.conf"
  mkdir -p \
    "$steamdir/config" \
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
  printf '1:40\n' > "$home/cache/steam-session.mark"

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

# Auth & session artifacts removed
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

# config.vdf stripped ONLY Accounts and ConnectCache blocks, preserving all other keys and 0600 permissions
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

# Registry keys reset via Wine reg add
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

# Status immediately reports signedin=no
st_after=$(run_steam status)
printf '%s\n' "$st_after" | grep -Fq "signedin=no"

# 3. Running Steam logout shuts down gracefully before clearing auth, never kills wineserver.
populate_fixture
touch "$home/steam-running"
out=$(run_steam logout 2>&1)
printf '%s\n' "$out" | grep -Fq "==> Closing Steam for Windows..."
printf '%s\n' "$out" | grep -Fq "==> Logged out of Steam"
grep -Fq "Steam.exe -shutdown" "$home/wine-calls.log"
if grep -Fq -- "-k" "$home/wineserver.log" 2>/dev/null; then
  echo "ERROR: logout must never kill wineserver" >&2
  exit 1
fi
[ ! -e "$home/steam-running" ]
[ ! -e "$steamdir/config/loginusers.vdf" ]

# 4. If Steam refuses to close, logout fails cleanly WITHOUT wiping auth files.
populate_fixture
touch "$home/steam-running" "$home/refuse-quit"
# Speed up shutdown poll in test by overriding sleep only for this refusal check
cat > "$fakebin/sleep" <<'EOF'
#!/bin/bash
exit 0
EOF
chmod 700 "$fakebin/sleep"
if out=$(run_steam logout 2>&1); then
  echo "ERROR: expected logout failure when Steam refuses to close" >&2
  exit 1
fi
rm -f "$fakebin/sleep"
printf '%s\n' "$out" | grep -Fq "still running"
[ -f "$steamdir/config/loginusers.vdf" ]
[ -f "$prefix/drive_c/users/crossover/AppData/Local/Steam/local.vdf" ]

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

# 6. SwiftUI & AppState wiring checks.
grep -Fq '@Published private(set) var loggingOutSteam = false' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'var canLogOutSteam: Bool' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'func logOutSteam()' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'runScript("steam.sh", ["logout"], title: "Logging out of Steam...")' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'Label("Log Out", systemImage: "rectangle.portrait.and.arrow.right")' "$root/app/Sources/Siliconium/Views.swift"
grep -Fq '.confirmationDialog("Log out of Steam?", isPresented: $confirmLogOutSteam)' "$root/app/Sources/Siliconium/Views.swift"

echo "PASS steam logout auth cleanup, config.vdf stripping, registry reset, preservation, shutdown safety, and SwiftUI wiring"
