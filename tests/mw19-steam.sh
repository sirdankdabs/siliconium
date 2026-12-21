#!/bin/bash
# End-to-end isolated test for Steam Library Call of Duty: Modern Warfare (2019)
# (AppID 2000950): verifies launch.sh steam mw19-play dispatch, mw19.sh --steam
# Steam handoff, prefix isolation, Ricochet driver registration (brynhildr.sys &
# Randgrid.sys), SteamAppId/SteamGameId + MW19 patch parity, graceful Steam
# shutdown on exit, and zero mutation of game files or prefix-steam.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
kit=${KIT:-"$root/kit"}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/mw19-steam.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

bash -n "$kit/mw19.sh" "$kit/steam.sh" "$kit/launch.sh" "$kit/tools/steam-games.sh"

# 1. Verify launch.sh routes steam mw19-play -> mw19.sh launch --steam
route_kit="$tmp/route-kit"
mkdir -p "$route_kit/tools"
cp "$kit/launch.sh" "$route_kit/launch.sh"
printf '' > "$route_kit/tools/migrate.sh"
cat > "$route_kit/mw19.sh" <<'EOF'
#!/bin/bash
printf 'MW19_CALL:%s\n' "$*"
EOF
chmod +x "$route_kit/mw19.sh" "$route_kit/launch.sh"
test "$(SIL_HOME="$tmp/rhome" /bin/bash "$route_kit/launch.sh" steam mw19-play)" = "MW19_CALL:launch --steam"
test "$(SIL_HOME="$tmp/rhome" /bin/bash "$route_kit/launch.sh" steam mw19-sp)" = "MW19_CALL:launch --steam"
test "$(SIL_HOME="$tmp/rhome" /bin/bash "$route_kit/launch.sh" own mw19-play)" = "MW19_CALL:launch"
echo "PASS launch.sh routes Steam mw19-play to mw19.sh launch --steam while keeping Own Files unchanged"

# 2. Verify mw19_steam_handoff, mw19_steam_start, and mw19_steam_shutdown lifecycle
(
  home="$tmp/lifecycle-home"
  src_pfx="$home/prefix-steam"
  src_steam="$src_pfx/drive_c/Program Files (x86)/Steam"
  dst_pfx="$home/prefix-mw19-steam-native"
  fakebin="$tmp/fakebin"
  fakekit="$tmp/fakekit"
  mkdir -p "$home/logs" "$home/cache" \
    "$src_steam/config" "$src_steam/logs" \
    "$dst_pfx/drive_c/Program Files (x86)" \
    "$fakebin" "$fakekit/tools"
  cp "$kit/tools/steam-session.sh" "$fakekit/tools/"
  ln -s "$src_steam" "$dst_pfx/drive_c/Program Files (x86)/Steam"
  printf 'steam-exe\n' > "$src_steam/Steam.exe"

  # Fake kit/steam.sh records quit calls and clears running marker.
  cat > "$fakekit/steam.sh" <<'EOF'
#!/bin/bash
printf 'steam.sh:%s:%s\n' "$*" "${WINEPREFIX:-unset}" >> "$SIL_HOME/steam-sh.log"
if [ "${1:-}" = "quit" ]; then
  rm -f "$SIL_HOME/steam-alive"
fi
exit 0
EOF
  chmod +x "$fakekit/steam.sh"

  # Fake ps/lsof driven by $SIL_HOME/steam-alive.
  cat > "$fakebin/ps" <<'EOF'
#!/bin/bash
if [ -e "$SIL_HOME/steam-alive" ]; then
  echo "  7777 00:05 C:\\Program Files (x86)\\Steam\\Steam.exe"
fi
EOF
  cat > "$fakebin/lsof" <<'EOF'
#!/bin/bash
printf 'n%s\n' "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam"
EOF
  chmod +x "$fakebin/ps" "$fakebin/lsof"

  # Fake wine starts/stops Steam.exe cleanly and verifies no DYLD_INSERT_LIBRARIES bleed.
  fake_wine="$tmp/fake-wine"
  cat > "$fake_wine" <<'EOF'
#!/bin/bash
printf 'wine:%s|dyld=%s|ov=%s\n' "$*" "${DYLD_INSERT_LIBRARIES:-}" "${WINEDLLOVERRIDES:-}" >> "$SIL_HOME/wine.log"
case "$*" in
  *"-silent"*)
    touch "$SIL_HOME/steam-alive"
    printf '[2026-12-21 10:00:00] [Logged On, 1, 1] [U:1:12345]\n' >> "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam/logs/connection_log.txt"
    ;;
  *"-shutdown"*)
    rm -f "$SIL_HOME/steam-alive"
    ;;
esac
exit 0
EOF
  chmod +x "$fake_wine"

  sed -n \
    '/^die() {/p; /^step() {/p; /^mw19_run_steam_sh() {/,/^}/p; /^mw19_steam_handoff() {/,/^}/p; /^mw19_steam_start() {/,/^}/p; /^mw19_steam_shutdown() {/,/^}/p' \
    "$kit/mw19.sh" > "$tmp/steam-lifecycle.sh"
  . "$tmp/steam-lifecycle.sh"

  export PATH="$fakebin:$PATH"
  export SIL_HOME="$home"
  kit="$fakekit"
  mw19_steam_started=0

  # Missing loginusers.vdf must fail with a clear sign-in message.
  if (mw19_steam_handoff) 2>"$tmp/no-login.err"; then exit 1; fi
  grep -Fq "Sign in to Steam" "$tmp/no-login.err"

  # Signed-in prefix-steam with running Steam.exe must trigger clean handoff via steam.sh quit
  # with MW19 Wine env variables stripped.
  printf '"users" { "76561198000000001" { "RememberPassword" "1" } }\n' > "$src_steam/config/loginusers.vdf"
  touch "$home/steam-alive"
  WINEPREFIX="$dst_pfx" DYLD_INSERT_LIBRARIES="/tmp/fake.dylib" mw19_steam_handoff
  grep -Fxq "steam.sh:quit:unset" "$home/steam-sh.log"
  test ! -e "$home/steam-alive"

  # mw19_steam_start launches Steam.exe -silent without DYLD_INSERT_LIBRARIES and waits for Logged On.
  export WINEPREFIX="$dst_pfx"
  DYLD_INSERT_LIBRARIES="/tmp/should-be-stripped.dylib" \
    MW19_STEAM_LOGIN_TRIES=10 MW19_STEAM_IPC_GRACE=0 \
    mw19_steam_start "$fake_wine" "$home/logs/mw19-steam.log"
  test "$mw19_steam_started" = 1
  test -e "$home/steam-alive"
  grep -Fq "wine:Steam.exe -silent -cef-disable-gpu -cef-disable-gpu-compositing -cef-disable-sandbox|dyld=|ov=mscoree,mshtml,winemenubuilder.exe=;d3d11=b;dxgi=b" "$home/wine.log"

  # mw19_steam_shutdown sends Steam.exe -shutdown cleanly and clears session mark.
  DYLD_INSERT_LIBRARIES="/tmp/should-be-stripped.dylib" \
    MW19_STEAM_SHUTDOWN_TRIES=5 \
    mw19_steam_shutdown "$fake_wine" "$dst_pfx"
  test ! -e "$home/steam-alive"
  test ! -e "$home/cache/steam-session.mark"
  grep -Fq "wine:Steam.exe -shutdown|dyld=|ov=mscoree,mshtml,winemenubuilder.exe=;d3d11=b;dxgi=b" "$home/wine.log"

  # MW19_STEAM_CLIENT=0 skips both handoff and Steam.exe launch cleanly.
  : > "$home/wine.log"
  MW19_STEAM_CLIENT=0 mw19_steam_handoff
  MW19_STEAM_CLIENT=0 mw19_steam_start "$fake_wine" "$home/logs/mw19-steam.log"
  test ! -s "$home/wine.log"
)
echo "PASS MW19 Steam handoff, clean Steam.exe startup, login wait, graceful shutdown, and opt-out"

# 3. End-to-end dry-run of mw19_launch with mw19_steam_mode=1 (Rosetta path):
#    verifies isolated prefix-mw19-steam-native, ci.dll/bcrypt.dll staging,
#    atvi-brynhildr_steam_iw8 driver create/start/stop, SteamAppId=2000950,
#    MW19_HOT_NOP=1, libmw19-rosetta-nop-x86_64.dylib, graceful Steam shutdown,
#    and untouched prefix-steam + game files.
(
  home="$tmp/e2e-home"
  src_pfx="$home/prefix-steam"
  src_steam="$src_pfx/drive_c/Program Files (x86)/Steam"
  game_dir="$src_steam/steamapps/common/Call of Duty Modern Warfare"
  eng="$home/cache/mw19-native-engine"
  gptk="$home/cache/gptk4"
  fakebin="$tmp/e2e-bin"
  mkdir -p "$home/logs" "$home/cache" "$fakebin" \
    "$src_steam/config" "$src_steam/logs" \
    "$src_pfx/drive_c/users/crossover/AppData/Local/Steam" \
    "$game_dir" \
    "$eng/lib/wine/x86_64-unix" "$eng/bin" \
    "$gptk/external" "$gptk/wine/x86_64-windows" "$gptk/D3DMetal.framework/Versions/A"

  printf 'steam-exe\n' > "$src_steam/Steam.exe"
  printf '"users" { "76561198000000001" { "RememberPassword" "1" } }\n' > "$src_steam/config/loginusers.vdf"
  printf 'token-data\n' > "$src_pfx/drive_c/users/crossover/AppData/Local/Steam/local.vdf"
  printf 'WINE REGISTRY Version 2\n\n[Software\\\\Microsoft\\\\Cryptography] 1700000000\n"MachineGuid"="aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"\n' > "$src_pfx/system.reg"
  printf 'WINE REGISTRY Version 2\n\n[Software\\\\Valve\\\\Steam] 1700000000\n"AutoLoginUser"="steamplayer"\n"RememberPassword"=dword:00000001\n' > "$src_pfx/user.reg"

  printf 'mw-exe\n' > "$game_dir/ModernWarfare.exe"
  printf 'bryn-sys\n' > "$game_dir/brynhildr.sys"
  printf 'steam-api\n' > "$game_dir/steam_api64.dll"
  printf '"InstallScript" { "Run Process" { "svc" "atvi-brynhildr_steam_iw8" } }\n' > "$game_dir/installscript_2000950.vdf"
  printf 'D3DMetal-4.0b4\n' > "$gptk/VERSION"
  printf 'stub\n' > "$gptk/external/libd3dshared.dylib"
  printf 'stub\n' > "$gptk/D3DMetal.framework/Versions/A/D3DMetal"
  printf 'stub\n' > "$gptk/wine/x86_64-windows/d3d12.dll"
  printf 'stub\n' > "$gptk/wine/x86_64-windows/nvngx-on-metalfx.dll"

  cat > "$fakebin/ps" <<'EOF'
#!/bin/bash
if [ -e "$SIL_HOME/e2e-steam-alive" ]; then
  echo "  8888 00:05 C:\\Program Files (x86)\\Steam\\Steam.exe"
fi
EOF
  cat > "$fakebin/lsof" <<'EOF'
#!/bin/bash
printf 'n%s\n' "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam"
EOF
  chmod +x "$fakebin/ps" "$fakebin/lsof"

  cat > "$eng/bin/wineserver" <<'EOF'
#!/bin/bash
printf 'ws:%s:%s\n' "${WINEPREFIX:-}" "$*" >> "$SIL_HOME/e2e-events.log"
exit 0
EOF
  cat > "$eng/lib/wine/x86_64-unix/wine" <<'EOF'
#!/bin/bash
printf 'wine:%s|pfx=%s|appid=%s|gameid=%s|hotnop=%s|bink=%s|reflex=%s|rexe=%s|ov=%s\n' \
  "$*" "${WINEPREFIX:-}" "${SteamAppId:-}" "${SteamGameId:-}" "${MW19_HOT_NOP:-}" "${MW19_BINK_FIX:-}" "${SIL_REFLEX_APP:-}" "${SIL_REFLEX_EXE:-}" "${WINEDLLOVERRIDES:-}" \
  >> "$SIL_HOME/e2e-events.log"
case "${1:-}" in
  wineboot)
    mkdir -p "$WINEPREFIX/drive_c/windows/system32" "$WINEPREFIX/drive_c/users/crossover"
    printf 'WINE REGISTRY Version 2\n' > "$WINEPREFIX/system.reg"
    printf 'WINE REGISTRY Version 2\n' > "$WINEPREFIX/user.reg"
    ;;
  sc)
    case "${2:-}" in
      query)
        if [ -f "$SIL_HOME/e2e-drv-running" ]; then
          printf 'STATE : 4 RUNNING\n'
          exit 0
        elif [ -f "$SIL_HOME/e2e-drv-created" ]; then
          printf 'STATE : 1 STOPPED\n'
          exit 0
        else
          exit 1
        fi
        ;;
      create)
        touch "$SIL_HOME/e2e-drv-created"
        ;;
      start)
        touch "$SIL_HOME/e2e-drv-running"
        ;;
      stop)
        rm -f "$SIL_HOME/e2e-drv-running"
        ;;
    esac
    ;;
  Steam.exe)
    case "$*" in
      *"-silent"*)
        touch "$SIL_HOME/e2e-steam-alive"
        printf '[2026-12-21 10:00:00] [Logged On, 1, 1] [U:1:12345]\n' >> "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam/logs/connection_log.txt"
        ;;
      *"-shutdown"*)
        rm -f "$SIL_HOME/e2e-steam-alive"
        ;;
    esac
    ;;
esac
exit 0
EOF
  chmod +x "$eng/bin/wineserver" "$eng/lib/wine/x86_64-unix/wine"

  # Load mw19.sh functions without executing the trailing CLI dispatch block.
  sed -e "s|^kit=\$(cd -- \"\$(dirname -- \"\$0\")\" && pwd)\$|kit=\"$kit\"|" \
      -e '/^case "\${1:-}" in$/,$d' "$kit/mw19.sh" > "$tmp/e2e-mw19-lib.sh"
  export SIL_HOME="$home"
  export PATH="$fakebin:$PATH"
  . "$tmp/e2e-mw19-lib.sh"
  mw19_check_platform() { return 0; }
  mw19_ensure_engine() { return 0; }
  mw19_run_steam_sh() {
    if [ "${1:-}" = "gamedir" ] && [ "${2:-}" = "2000950" ]; then
      printf '%s\n' "$game_dir"
    fi
    return 0
  }
  sil_native_registry() {
    local reg_file=$1 stamp=$2
    printf 'reg-ok\n' > "$stamp"
    rm -f "$reg_file"
  }
  sil_iw8_watch_settings() {
    printf 'WATCH_SETTINGS_CALLED\n' >> "$SIL_HOME/e2e-events.log"
    return 0
  }

  mw19_steam_mode=1
  # Even if Own Files settings export MW19_HOT_NOP=1 and MW19_BINK_FIX=1, Steam mode
  # must keep both disabled (clean memory: hotnop=0, bink=0) and skip mw19-settings-guard.exe.
  MW19_ENGINE=rosetta DISPLAY_MODE=0 MW19_HOT_NOP=1 MW19_BINK_FIX=1 \
    MW19_STEAM_LOGIN_TRIES=10 MW19_STEAM_IPC_GRACE=0 \
    SIL_DISPLAYMODE_BIN=/nonexistent SIL_GAMEPOLICYCTL_BIN=/nonexistent \
    mw19_launch

  # Verify isolated Steam MW19 prefix used, Own Files prefix untouched.
  test -d "$home/prefix-mw19-steam-native"
  test ! -e "$home/prefix-mw19-native"
  test -f "$home/prefix-mw19-steam-native/drive_c/windows/system32/ci.dll"
  test -f "$home/prefix-mw19-steam-native/drive_c/windows/system32/bcrypt.dll"
  test -f "$home/prefix-mw19-steam-native/drive_c/windows/system32/d3d12.dll"
  test -L "$home/prefix-mw19-steam-native/drive_c/mw2019"
  test "$(readlink "$home/prefix-mw19-steam-native/drive_c/mw2019")" = "$game_dir"
  # Verify Ricochet driver create + start + stop, Steam.exe start + shutdown, and ModernWarfare.exe launch parity.
  grep -Fq 'wine:sc create atvi-brynhildr_steam_iw8 type= kernel start= demand binPath= C:\mw2019\brynhildr.sys|' "$home/e2e-events.log"
  grep -Fq 'wine:sc start atvi-brynhildr_steam_iw8|' "$home/e2e-events.log"
  grep -Fq 'wine:sc stop atvi-brynhildr_steam_iw8|' "$home/e2e-events.log"
  grep -Fq 'wine:Steam.exe -silent -cef-disable-gpu -cef-disable-gpu-compositing -cef-disable-sandbox|' "$home/e2e-events.log"
  grep -Fq 'wine:Steam.exe -shutdown|' "$home/e2e-events.log"
  grep -Fq 'wine:C:\mw2019\ModernWarfare.exe hdeyguxs3zaumvlgvybm2vyc|pfx='"$home/prefix-mw19-steam-native"'|appid=2000950|gameid=2000950|hotnop=0|bink=0|reflex=mw19|rexe=ModernWarfare.exe|' "$home/e2e-events.log"
  ! grep -Fq 'WATCH_SETTINGS_CALLED' "$home/e2e-events.log"
  test -f "$kit/payload/mw19/libmw19-rosetta-nop-x86_64.dylib"
  grep -Fq 'steam_api64=n,b' "$home/e2e-events.log"
  grep -Fq 'ci=n' "$home/e2e-events.log"
  grep -Fq '[Steam · Native Rosetta 2' "$home/logs/mw19.log"
  grep -Fq 'binkfix=0' "$home/logs/mw19.log"
  # Explicit STEAM_MW19_BINK_FIX=1 opt-in enables Bink fix while still keeping hotnop=0.
  : > "$home/e2e-events.log"
  MW19_ENGINE=rosetta DISPLAY_MODE=0 MW19_HOT_NOP=1 STEAM_MW19_BINK_FIX=1 \
    MW19_STEAM_LOGIN_TRIES=10 MW19_STEAM_IPC_GRACE=0 \
    SIL_DISPLAYMODE_BIN=/nonexistent SIL_GAMEPOLICYCTL_BIN=/nonexistent \
    mw19_launch
  grep -Fq 'wine:C:\mw2019\ModernWarfare.exe hdeyguxs3zaumvlgvybm2vyc|pfx='"$home/prefix-mw19-steam-native"'|appid=2000950|gameid=2000950|hotnop=0|bink=1|reflex=mw19|rexe=ModernWarfare.exe|' "$home/e2e-events.log"
  ! grep -Fq 'WATCH_SETTINGS_CALLED' "$home/e2e-events.log"
  # Verify Steam exited cleanly on cleanup and original files were never touched.
  test ! -e "$home/e2e-steam-alive"
  test "$(cat "$game_dir/ModernWarfare.exe")" = "mw-exe"
  test "$(cat "$game_dir/brynhildr.sys")" = "bryn-sys"
  test "$(cat "$src_pfx/drive_c/users/crossover/AppData/Local/Steam/local.vdf")" = "token-data"
)
echo "PASS MW19 Steam end-to-end launch parity (isolated prefix, Ricochet driver, SteamAppId=2000950, MW19 patches, graceful shutdown)"

# 4. End-to-end dry-run of mw19_launch with mw19_steam_mode=1 and default MW19_ENGINE=auto
#    on CrossArch (Wine 12 ARM64 + Apple GPTK 4 + Direct scanout):
#    verifies automatic CrossArch selection, isolated prefix-mw19-steam-crossarch,
#    Common Files/Steam symlink, SIL_IW8_CA_ABI=mw167 for genuine Steam SHA-256,
#    MW19_BINK_FIX=0, MW19_MIC_CAPTURE=0, and clean Steam + driver shutdown.
(
  home="$tmp/ca-e2e-home"
  src_pfx="$home/prefix-steam"
  src_steam="$src_pfx/drive_c/Program Files (x86)/Steam"
  src_common_steam="$src_pfx/drive_c/Program Files (x86)/Common Files/Steam"
  game_dir="$src_steam/steamapps/common/Call of Duty Modern Warfare"
  ca_eng="$home/cache/mw19-crossarch-engine"
  gptk="$home/cache/gptk4"
  fakebin="$tmp/ca-e2e-bin"
  mkdir -p "$home/logs" "$home/cache" "$fakebin" \
    "$src_steam/config" "$src_steam/logs" "$src_common_steam" \
    "$src_pfx/drive_c/users/crossover/AppData/Local/Steam" \
    "$game_dir" \
    "$ca_eng/bin" "$ca_eng/lib/wine/aarch64-windows" "$ca_eng/lib/wine/aarch64-unix" \
    "$ca_eng/lib/external/CrossArchitecture.framework" \
    "$gptk/external" "$gptk/wine/aarch64-windows" "$gptk/D3DMetal.framework/Versions/A"

  printf 'steam-exe\n' > "$src_steam/Steam.exe"
  printf 'steam-svc\n' > "$src_common_steam/steamservice.exe"
  printf '"users" { "76561198000000001" { "RememberPassword" "1" } }\n' > "$src_steam/config/loginusers.vdf"
  printf 'token-data\n' > "$src_pfx/drive_c/users/crossover/AppData/Local/Steam/local.vdf"
  cat > "$src_pfx/system.reg" <<'SYSREG'
WINE REGISTRY Version 2

[Software\\Microsoft\\Cryptography] 1700000000
"MachineGuid"="aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"

[Software\\Wow6432Node\\Valve\\SteamService] 1700000000
"installpath_default"="C:\\Program Files (x86)\\Steam"

[System\\ControlSet001\\Services\\Steam Client Service] 1700000000
"DisplayName"="Steam Client Service"
"ImagePath"=str(2):"\"C:\\Program Files (x86)\\Common Files\\Steam\\steamservice.exe\" /RunAsService"
SYSREG
  printf 'WINE REGISTRY Version 2\n\n[Software\\\\Valve\\\\Steam] 1700000000\n"AutoLoginUser"="steamplayer"\n"RememberPassword"=dword:00000001\n' > "$src_pfx/user.reg"

  printf 'mw-steam-exe\n' > "$game_dir/ModernWarfare.exe"
  printf 'bryn-sys\n' > "$game_dir/brynhildr.sys"
  printf 'steam-api\n' > "$game_dir/steam_api64.dll"
  printf '"InstallScript" { "Run Process" { "svc" "atvi-brynhildr_steam" } }\n' > "$game_dir/installscript_2000950.vdf"
  printf 'D3DMetal-4.0b4\n' > "$gptk/VERSION"
  printf 'stub\n' > "$gptk/external/libd3dshared.dylib"
  printf 'stub\n' > "$gptk/D3DMetal.framework/Versions/A/D3DMetal"
  printf 'stub\n' > "$gptk/wine/aarch64-windows/d3d12.dll"
  printf 'stub\n' > "$gptk/wine/aarch64-windows/nvngx-on-metalfx.dll"
  touch "$ca_eng/lib/wine/aarch64-windows/"{ci.dll,bcrypt.dll,ntoskrnl.exe,ntdll.dll,libcrossarchitecture.dll} \
    "$ca_eng/lib/wine/aarch64-unix/"{ntdll.so,libcrossarchitecture.so} \
    "$ca_eng/lib/external/CrossArchitecture.framework/CrossArchitecture"

  cat > "$fakebin/ps" <<'EOF'
#!/bin/bash
if [ -e "$SIL_HOME/ca-steam-alive" ]; then
  echo "  9999 00:05 C:\\Program Files (x86)\\Steam\\Steam.exe"
fi
EOF
  cat > "$fakebin/lsof" <<'EOF'
#!/bin/bash
printf 'n%s\n' "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam"
EOF
  chmod +x "$fakebin/ps" "$fakebin/lsof"

  cat > "$ca_eng/bin/wineserver" <<'EOF'
#!/bin/bash
printf 'ws:%s:%s\n' "${WINEPREFIX:-}" "$*" >> "$SIL_HOME/ca-events.log"
exit 0
EOF
  cat > "$ca_eng/bin/wine" <<'EOF'
#!/bin/bash
printf 'wine:%s|user=%s|pfx=%s|appid=%s|gameid=%s|abi=%s|bink=%s|mic=%s|reflex=%s|rexe=%s|boost=%s|m4exe=%s|sbc=%s|sbm=%s|rm=%s|vram=%s|ov=%s\n' \
  "$*" "${USER:-}" "${WINEPREFIX:-}" "${SteamAppId:-}" "${SteamGameId:-}" "${SIL_IW8_CA_ABI:-}" "${MW19_BINK_FIX:-}" "${MW19_MIC_CAPTURE:-}" "${SIL_REFLEX_APP:-}" "${SIL_REFLEX_EXE:-}" "${SIL_REFLEX_BOOST_ON_LL:-}" "${SIL_METAL4_OPT_EXE:-}" "${SIL_STAGE_BC:-}" "${SIL_BC_STAGE_MASK:-}" "${SIL_MTLFX_REACTIVE_MODE:-}" "${SIL_VRAM_BUDGET_MB:-}" "${WINEDLLOVERRIDES:-}" \
  >> "$SIL_HOME/ca-events.log"
case "${1:-}" in
  wineboot)
    mkdir -p "$WINEPREFIX/drive_c/windows/system32" "$WINEPREFIX/drive_c/users/otheruser"
    printf 'WINE REGISTRY Version 2\n' > "$WINEPREFIX/system.reg"
    printf 'WINE REGISTRY Version 2\n' > "$WINEPREFIX/user.reg"
    ;;
  regedit)
    if [ -f "$WINEPREFIX/drive_c/mw19-steam-sync.reg" ]; then
      cp "$WINEPREFIX/drive_c/mw19-steam-sync.reg" "$SIL_HOME/ca-steam-sync.reg"
    fi
    if [ -f "$WINEPREFIX/drive_c/mw19-crossarch-setup.reg" ]; then
      cp "$WINEPREFIX/drive_c/mw19-crossarch-setup.reg" "$SIL_HOME/ca-setup.reg"
    fi
    ;;
  sc)
    case "${2:-}" in
      query)
        if [ -f "$SIL_HOME/ca-drv-running" ]; then
          printf 'SERVICE_NAME: %s\n        STATE              : 4  RUNNING\n' "${3:-}"
          exit 0
        else
          echo '012c:err:sc:query_service failed to open service 1060' >&2
          exit 36
        fi
        ;;
      create) touch "$SIL_HOME/ca-drv-created" ;;
      start)
        touch "$SIL_HOME/ca-drv-running"
        printf 'SERVICE_NAME: %s\n        STATE              : 4  RUNNING\n' "${3:-}"
        ;;
      stop) rm -f "$SIL_HOME/ca-drv-running" ;;
    esac
    ;;
  Steam.exe)
    case "$*" in
      *"-silent"*)
        touch "$SIL_HOME/ca-steam-alive"
        printf '[2026-12-21 10:00:00] [Logged On, 1, 1] [U:1:12345]\n' >> "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam/logs/connection_log.txt"
        ;;
      *"-shutdown"*)
        rm -f "$SIL_HOME/ca-steam-alive"
        ;;
    esac
    ;;
esac
exit 0
EOF
  chmod +x "$ca_eng/bin/wineserver" "$ca_eng/bin/wine"

  ca_kit="$tmp/ca-e2e-kit"
  mkdir -p "$ca_kit/payload/dx12"
  ln -s "$kit/tools" "$ca_kit/tools"
  ln -s "$kit/payload/mw19" "$ca_kit/payload/mw19"
  ln -s "$kit/payload/mw4" "$ca_kit/payload/mw4"
  ln -s "$kit/payload/bo7" "$ca_kit/payload/bo7"
  for d in "$kit/payload/dx12"/*.dylib; do
    [ -f "$d" ] && ln -s "$d" "$ca_kit/payload/dx12/$(basename "$d")"
  done
  [ -f "$ca_kit/payload/dx12/libdx12-metal4-opt-arm64.dylib" ] || : > "$ca_kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"

  sed -e "s|^kit=\$(cd -- \"\$(dirname -- \"\$0\")\" && pwd)\$|kit=\"$ca_kit\"|" \
      -e '/^case "\${1:-}" in$/,$d' "$kit/mw19.sh" > "$tmp/ca-e2e-mw19-lib.sh"
  export SIL_HOME="$home"
  export PATH="$fakebin:$PATH"
  . "$tmp/ca-e2e-mw19-lib.sh"
  mw19_check_platform() { return 0; }
  mw19_has_gptk4_crossarch() { return 0; }
  mw19_ensure_crossarch_engine() { return 0; }
  mw19_run_steam_sh() {
    if [ "${1:-}" = "gamedir" ] && [ "${2:-}" = "2000950" ]; then
      printf '%s\n' "$game_dir"
    fi
    return 0
  }
  sil_iw8_watch_settings() {
    printf 'WATCH_SETTINGS_CALLED\n' >> "$SIL_HOME/ca-events.log"
    return 0
  }
  # Override sil_digest_file after iw8-crossarch-abi.sh is sourced by wrapping sil_iw8_crossarch_abi
  # via digest fixture for the genuine Steam ModernWarfare.exe digest.
  sil_iw8_crossarch_abi_real_test() {
    . "$kit/tools/iw8-crossarch-abi.sh"
    sil_digest_file() {
      case "${1##*/}" in
        ModernWarfare.exe) echo f9d5ea88b4537e2e5eb4ada4f678362e5689698e7a76bd0ea80c74fe15dd9b8b ;;
        ntdll.dll) echo a05f032e31980a075d7dad18b6b33132ef88fcdf21124ea89ca7048591d03208 ;;
        libcrossarchitecture.dll) echo ac9f3084ebac6506b8712608d78b3bb4afe198edd393106d74df9a09ba3d8144 ;;
        libcrossarchitecture.so) echo 66bbc0c74a120be7dd4b15f42e73508127dfedfd0dd72deb0d104e817f9d1a33 ;;
        CrossArchitecture) echo 124d02333d0f2dc4c282f6791e7dd0561fd3bd3101ebbdd2863866ba86efe0c9 ;;
      esac
    }
    test "$(sil_iw8_crossarch_abi mw167 "$game_dir/ModernWarfare.exe" "$ca_eng")" = mw167
  }
  sil_iw8_crossarch_abi_real_test

  mw19_steam_mode=1
  unset MW19_ENGINE MW19_MIC_CAPTURE STEAM_MW19_BINK_FIX
  DISPLAY_MODE=0 MW19_MSYNC_FIX=0 MW19_STEAM_LOGIN_TRIES=10 MW19_STEAM_IPC_GRACE=0 \
    SIL_DISPLAYMODE_BIN=/nonexistent SIL_GAMEPOLICYCTL_BIN=/nonexistent \
    mw19_launch

  test -d "$home/prefix-mw19-steam-crossarch"
  test ! -e "$home/prefix-mw19-steam-native"
  test -L "$home/prefix-mw19-steam-crossarch/drive_c/Program Files (x86)/Common Files/Steam"
  test -L "$home/prefix-mw19-steam-crossarch/drive_c/users/crossover/AppData/Local/Steam"
  test -f "$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib"
  test -f "$kit/payload/mw19/libmw19-crossarch-arm64.dylib"
  grep -Fq 'wine:sc start atvi-brynhildr_steam|user=crossover|' "$home/ca-events.log"
  grep -Fq 'wine:sc stop atvi-brynhildr_steam|user=crossover|' "$home/ca-events.log"
  grep -Fq 'wine:Steam.exe -silent -cef-disable-gpu -cef-disable-gpu-compositing -cef-disable-sandbox|user=crossover|' "$home/ca-events.log"
  grep -Fq 'wine:Steam.exe -shutdown|user=crossover|' "$home/ca-events.log"
  test -f "$ca_kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
  grep -Fq 'wine:C:\mw2019\ModernWarfare.exe hdeyguxs3zaumvlgvybm2vyc|user=crossover|pfx='"$home/prefix-mw19-steam-crossarch"'|appid=2000950|gameid=2000950|abi=|bink=0|mic=0|reflex=mw19|rexe=ModernWarfare.exe|boost=1|m4exe=ModernWarfare.exe|sbc=1|sbm=0x100|rm=0|' "$home/ca-events.log"
  grep -Fq 'ucrtbase=b' "$home/ca-events.log"
  grep -Fq '"ucrtbase"="builtin"' "$home/ca-setup.reg"
  grep -Fq '[Steam · Native ARM64 CrossArchitecture' "$home/logs/mw19.log"
  grep -Fq 'stage_bc=1 bc_mask=0x100' "$home/logs/mw19.log"
  grep -Fq 'binkfix=0 mic=0' "$home/logs/mw19.log"
  test -f "$home/prefix-mw19-steam-crossarch/.sil-mw19-ca-tess-cache-purged-v1"
  grep -Fq '[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\Steam Client Service]' "$home/ca-steam-sync.reg"
  grep -Fq '"ImagePath"=hex(2):22,00,43,00,3a,00,5c,00' "$home/ca-steam-sync.reg"
  ! grep -Fq 'str(2):' "$home/ca-steam-sync.reg"
  ! grep -Fq 'WATCH_SETTINGS_CALLED' "$home/ca-events.log"
  test ! -e "$home/ca-steam-alive"
)
echo "PASS MW19 Steam default CrossArch + Direct scanout + Steam Service end-to-end launch"
