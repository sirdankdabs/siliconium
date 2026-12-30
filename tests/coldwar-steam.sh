#!/bin/bash
# End-to-end isolated test for Steam Library Call of Duty: Black Ops Cold War
# (AppID 1985810): verifies launch.sh steam coldwar-play dispatch, coldwar.sh --steam
# Steam handoff, isolated prefix-coldwar-steam-crossarch, SteamAppId=1985810 +
# SteamOverlayDisableDX12=1, full Own Files Cold War patch stack parity
# (libcoldwar-crossarch-arm64.dylib, Reflex Sleep, Direct scanout, Shader cache,
# Metal 4 opt), T9-Mod Manager suppression, optional Ricochet driver hosting
# (both present and absent), graceful Steam shutdown on exit & stop, and zero
# mutation of game files or prefix-steam.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
kit=${KIT:-"$root/kit"}
tmp=$(mktemp -d "${TMPDIR%/}/coldwar-steam.XXXXXX")
tmp=$(cd -P -- "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

bash -n "$kit/coldwar.sh" "$kit/tools/coldwar-steam.sh" "$kit/tools/coldwar-crossarch.sh" \
  "$kit/steam.sh" "$kit/launch.sh" "$kit/tools/steam-games.sh"

# 1. Verify launch.sh routes steam coldwar-play/sp -> coldwar.sh --steam
route_kit="$tmp/route-kit"
mkdir -p "$route_kit/tools"
cp "$kit/launch.sh" "$route_kit/launch.sh"
printf '' > "$route_kit/tools/migrate.sh"
cat > "$route_kit/coldwar.sh" <<'EOF'
#!/bin/bash
printf 'COLDWAR_CALL:%s\n' "$*"
EOF
chmod +x "$route_kit/coldwar.sh" "$route_kit/launch.sh"
test "$(SIL_HOME="$tmp/rhome" /bin/bash "$route_kit/launch.sh" steam coldwar-play)" = "COLDWAR_CALL:--steam"
test "$(SIL_HOME="$tmp/rhome" /bin/bash "$route_kit/launch.sh" steam coldwar-sp)" = "COLDWAR_CALL:--steam"
test "$(SIL_HOME="$tmp/rhome" /bin/bash "$route_kit/launch.sh" t9mod steam-play)" = "COLDWAR_CALL:--steam --t9"
test "$(SIL_HOME="$tmp/rhome" /bin/bash "$route_kit/launch.sh" t9mod play)" = "COLDWAR_CALL:--t9"
test "$(SIL_HOME="$tmp/rhome" /bin/bash "$route_kit/launch.sh" own coldwar-play)" = "COLDWAR_CALL:"
test "$(SIL_HOME="$tmp/rhome" /bin/bash "$route_kit/launch.sh" stop coldwar)" = "COLDWAR_CALL:stop"
echo "PASS launch.sh routes Steam/T9-Mod Cold War commands while keeping Own Files unchanged"

# 2. Verify coldwar_steam_handoff, coldwar_steam_start, and coldwar_steam_shutdown lifecycle
(
  home="$tmp/lifecycle-home"
  src_pfx="$home/prefix-steam"
  src_steam="$src_pfx/drive_c/Program Files (x86)/Steam"
  dst_pfx="$home/prefix-coldwar-steam-crossarch"
  fakebin="$tmp/fakebin"
  fakekit="$tmp/fakekit"
  mkdir -p "$home/logs/coldwar" "$home/cache" \
    "$src_steam/config" "$src_steam/logs" \
    "$dst_pfx/drive_c/Program Files (x86)" \
    "$fakebin" "$fakekit/tools"
  cp "$kit/tools/steam-session.sh" "$kit/tools/coldwar-steam.sh" "$fakekit/tools/"
  ln -s "$src_steam" "$dst_pfx/drive_c/Program Files (x86)/Steam"
  printf 'steam-exe\n' > "$src_steam/Steam.exe"

  cat > "$fakekit/steam.sh" <<'EOF'
#!/bin/bash
printf 'steam.sh:%s:%s\n' "$*" "${WINEPREFIX:-unset}" >> "$SIL_HOME/steam-sh.log"
if [ "${1:-}" = "quit" ]; then
  rm -f "$SIL_HOME/steam-alive"
fi
exit 0
EOF
  chmod +x "$fakekit/steam.sh"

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

  fake_wine="$tmp/fake-wine"
  cat > "$fake_wine" <<'EOF'
#!/bin/bash
printf 'wine:%s|dyld=%s|d3dm=%s|sbm=%s|cap=%s|eft=%s|ov=%s\n' \
  "$*" "${DYLD_INSERT_LIBRARIES:-}" "${D3DM_MTL4:-}" "${SIL_BC_STAGE_MASK:-}" "${SIL_CAP_FIX:-}" "${SIL_EFT_W3D_FIX:-}" "${WINEDLLOVERRIDES:-}" \
  >> "$SIL_HOME/wine.log"
case "$*" in
  *"-silent"*)
    touch "$SIL_HOME/steam-alive"
    printf '[2026-12-25 10:00:00] [Logged On, 1, 1] [U:1:12345]\n' >> "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam/logs/connection_log.txt"
    ;;
  *"-shutdown"*)
    rm -f "$SIL_HOME/steam-alive"
    ;;
esac
exit 0
EOF
  chmod +x "$fake_wine"

  die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
  export PATH="$fakebin:$PATH"
  export SIL_HOME="$home"
  kit="$fakekit"
  . "$kit/tools/coldwar-steam.sh"
  cw_steam_started=0

  # Missing loginusers.vdf must fail with a clear sign-in message.
  if (coldwar_steam_handoff) 2>"$tmp/no-login.err"; then exit 1; fi
  grep -Fq "Sign in to Steam" "$tmp/no-login.err"

  # Signed-in prefix-steam with running Steam.exe must trigger clean handoff via steam.sh quit
  # with Cold War Wine/Metal env variables stripped.
  printf '"users" { "76561198000000001" { "RememberPassword" "1" } }\n' > "$src_steam/config/loginusers.vdf"
  touch "$home/steam-alive"
  WINEPREFIX="$dst_pfx" DYLD_INSERT_LIBRARIES="/tmp/fake.dylib" D3DM_MTL4=1 coldwar_steam_handoff
  grep -Fxq "steam.sh:quit:unset" "$home/steam-sh.log"
  test ! -e "$home/steam-alive"

  # coldwar_steam_start (2-arg / direct mode) launches Steam.exe -silent without DYLD/D3DM/SIL bleed.
  export WINEPREFIX="$dst_pfx"
  DYLD_INSERT_LIBRARIES="/tmp/should-be-stripped.dylib" D3DM_MTL4=1 SIL_BC_STAGE_MASK=0x100 SIL_CAP_FIX=1 SIL_EFT_W3D_FIX=0 \
    COLDWAR_STEAM_LOGIN_TRIES=10 COLDWAR_STEAM_IPC_GRACE=0 \
    coldwar_steam_start "$fake_wine" "$home/logs/coldwar/steam.log"
  test "$cw_steam_started" = 1
  test -e "$home/steam-alive"
  grep -Fq "wine:Steam.exe -silent -cef-disable-gpu -cef-disable-gpu-compositing -cef-disable-sandbox|dyld=|d3dm=|sbm=|cap=|eft=|ov=mscoree,mshtml,winemenubuilder.exe=;d3d11=b;dxgi=b" "$home/wine.log"

  # coldwar_steam_start (3-arg applaunch mode) preserves Cold War D3DM/SIL/CAP/DLL override env on Steam.exe
  # (DYLD_INSERT_LIBRARIES preservation is verified via compiled non-SIP stub in Part 3 below).
  : > "$home/wine.log"
  cw_steam_started=0
  D3DM_MTL4=1 SIL_BC_STAGE_MASK=0x100 SIL_CAP_FIX=1 SIL_EFT_W3D_FIX=0 WINEDLLOVERRIDES="ci=n;steam_api64=n,b;ucrtbase=b" \
    COLDWAR_STEAM_LOGIN_TRIES=10 COLDWAR_STEAM_IPC_GRACE=0 \
    coldwar_steam_start "$fake_wine" "$home/logs/coldwar/steam.log" "$home/logs/coldwar/latest.log"
  test "$cw_steam_started" = 1
  grep -Fq "wine:Steam.exe -silent -cef-disable-gpu -cef-disable-gpu-compositing -cef-disable-sandbox|dyld=|d3dm=1|sbm=0x100|cap=1|eft=0|ov=mscoree,mshtml,winemenubuilder.exe=;ci=n;steam_api64=n,b;ucrtbase=b" "$home/wine.log"

  # coldwar_steam_shutdown sends Steam.exe -shutdown cleanly and clears session mark.
  DYLD_INSERT_LIBRARIES="/tmp/should-be-stripped.dylib" D3DM_MTL4=1 SIL_CAP_FIX=1 SIL_EFT_W3D_FIX=0 \
    COLDWAR_STEAM_SHUTDOWN_TRIES=5 \
    coldwar_steam_shutdown "$fake_wine" "$dst_pfx"
  test ! -e "$home/steam-alive"
  test ! -e "$home/cache/steam-session.mark"
  grep -Fq "wine:Steam.exe -shutdown|dyld=|d3dm=|sbm=|cap=|eft=|ov=mscoree,mshtml,winemenubuilder.exe=;d3d11=b;dxgi=b" "$home/wine.log"

  # COLDWAR_STEAM_CLIENT=0 skips both handoff and Steam.exe launch cleanly.
  : > "$home/wine.log"
  COLDWAR_STEAM_CLIENT=0 coldwar_steam_handoff
  COLDWAR_STEAM_CLIENT=0 coldwar_steam_start "$fake_wine" "$home/logs/coldwar/steam.log"
  test ! -s "$home/wine.log"
)
echo "PASS Cold War Steam handoff, clean Steam.exe startup, login wait, graceful shutdown, and opt-out"

# 3. Full end-to-end dry-run of unmodified kit/coldwar.sh --steam & stop:
#    Uses compiled arm64 stub launchers for wine/wineserver and a minimal PE32+ x86-64
#    BlackOpsColdWar.exe so /usr/bin/file checks run unmodified.
(
  home="$tmp/e2e-home"
  src_pfx="$home/prefix-steam"
  src_steam="$src_pfx/drive_c/Program Files (x86)/Steam"
  src_common_steam="$src_pfx/drive_c/Program Files (x86)/Common Files/Steam"
  game_dir="$src_steam/steamapps/common/Call of Duty Black Ops Cold War"
  ca_eng="$home/cache/coldwar-crossarch-engine"
  gptk="$home/cache/gptk4"
  fakebin="$tmp/e2e-bin"
  fakekit="$tmp/e2e-kit"
  mkdir -p "$home/logs" "$home/cache" "$fakebin" \
    "$src_steam/config" "$src_steam/logs" "$src_common_steam" \
    "$src_pfx/drive_c/users/crossover/AppData/Local/Steam" \
    "$game_dir" \
    "$ca_eng/bin" "$ca_eng/lib/wine/aarch64-windows" "$ca_eng/lib/wine/aarch64-unix/wine.app" \
    "$ca_eng/lib/wine/i386-windows" "$ca_eng/lib/external" \
    "$gptk/external" "$gptk/wine/aarch64-windows" "$gptk/wine/aarch64-unix" \
    "$gptk/D3DMetal.framework/Versions/A" "$gptk/CrossArchitecture.framework/Versions/A" \
    "$fakekit/payload/bo7" "$fakekit/payload/coldwar" "$fakekit/payload/dx12" "$fakekit/payload/mw4"

  # Stage isolated kit mirror using real coldwar.sh + real coldwar-*.sh tools (offline stub for t9-manager.py)
  cp "$kit/coldwar.sh" "$fakekit/coldwar.sh"
  mkdir -p "$fakekit/tools"
  for item in "$kit/tools"/*; do
    base=${item##*/}
    [ "$base" = "t9-manager.py" ] && continue
    ln -s "$item" "$fakekit/tools/$base"
  done
  cat > "$fakekit/tools/t9-manager.py" <<'EOF'
import pathlib, sys
home = pathlib.Path(sys.argv[1])
t9 = home / "t9mod"
t9.mkdir(parents=True, exist_ok=True)
(t9 / "T9ModManager.exe").write_bytes(b"MZ")
EOF
  printf 'stub-overlay\n' > "$fakekit/payload/bo7/crossarch-overlay.tar.xz"
  for d in libcoldwar-crossarch-arm64.dylib; do
    if [ -f "$kit/payload/coldwar/$d" ]; then
      ln -s "$kit/payload/coldwar/$d" "$fakekit/payload/coldwar/$d"
    else
      : > "$fakekit/payload/coldwar/$d"
    fi
  done
  for d in libdx12-reflex-sleep-arm64.dylib libdx12-direct-scanout-arm64.dylib \
           libdx12-shader-cache-arm64.dylib libdx12-metal4-opt-arm64.dylib; do
    if [ -f "$kit/payload/dx12/$d" ]; then
      ln -s "$kit/payload/dx12/$d" "$fakekit/payload/dx12/$d"
    else
      : > "$fakekit/payload/dx12/$d"
    fi
  done
  if [ -f "$kit/payload/mw4/libmw4-msync-vmmap.dylib" ]; then
    ln -s "$kit/payload/mw4/libmw4-msync-vmmap.dylib" "$fakekit/payload/mw4/libmw4-msync-vmmap.dylib"
  fi

  # Stub steam.sh for gamedir 1985810 & quit
  cat > "$fakekit/steam.sh" <<EOF
#!/bin/bash
printf 'steam.sh:%s\n' "\$*" >> "\$SIL_HOME/e2e-events.log"
if [ "\${1:-}" = "gamedir" ] && [ "\${2:-}" = "1985810" ]; then
  printf '%s\n' "$game_dir"
fi
if [ "\${1:-}" = "quit" ]; then
  rm -f "\$SIL_HOME/e2e-steam-alive"
fi
exit 0
EOF
  chmod +x "$fakekit/steam.sh"

  # Minimal valid PE32+ x86-64 executable recognized by /usr/bin/file
  /usr/bin/python3 -I - "$game_dir/BlackOpsColdWar.exe" <<'PY'
import struct, sys
buf = bytearray(0x200)
buf[0:2] = b"MZ"
struct.pack_into("<I", buf, 0x3C, 0x80)
buf[0x80:0x84] = b"PE\x00\x00"
# COFF header: Machine=AMD64 (0x8664), NumberOfSections=0, SizeOfOptionalHeader=0xF0, Characteristics=0x0022
struct.pack_into("<HHIIIHH", buf, 0x84, 0x8664, 0, 0, 0, 0, 0xF0, 0x0022)
# Optional header PE32+ magic (0x020B), Subsystem=WINDOWS_GUI (2)
struct.pack_into("<H", buf, 0x98, 0x020B)
struct.pack_into("<H", buf, 0x98 + 68, 2)
with open(sys.argv[1], "wb") as f:
    f.write(buf)
PY
  file -b "$game_dir/BlackOpsColdWar.exe" | grep -q 'PE32+.*x86-64'
  printf 'steam-api\n' > "$game_dir/steam_api64.dll"
  printf 'bryn-sys\n' > "$game_dir/brynhildr.sys"
  printf '"InstallScript" { "Run Process" { "svc" "atvi-brynhildr_steam_t9" } }\n' > "$game_dir/installscript_1985810.vdf"
  : > "$game_dir/BlackOpsColdWar.start"

  # Populate prefix-steam fixture
  printf 'steam-exe\n' > "$src_steam/Steam.exe"
  printf 'steam-svc\n' > "$src_common_steam/steamservice.exe"
  printf '"users" { "76561198000000001" { "RememberPassword" "1" } }\n' > "$src_steam/config/loginusers.vdf"
  printf 'token-data\n' > "$src_pfx/drive_c/users/crossover/AppData/Local/Steam/local.vdf"
  cat > "$src_pfx/system.reg" <<'SYSREG'
WINE REGISTRY Version 2

[Software\\Microsoft\\Cryptography] 1700000000
"MachineGuid"="11111111-2222-3333-4444-555555555555"

[Software\\Wow6432Node\\Valve\\SteamService] 1700000000
"installpath_default"="C:\\Program Files (x86)\\Steam"

[System\\ControlSet001\\Services\\Steam Client Service] 1700000000
"DisplayName"="Steam Client Service"
"ImagePath"=str(2):"\"C:\\Program Files (x86)\\Common Files\\Steam\\steamservice.exe\" /RunAsService"
SYSREG
  printf 'WINE REGISTRY Version 2\n\n[Software\\\\Valve\\\\Steam] 1700000000\n"AutoLoginUser"="cwplayer"\n"RememberPassword"=dword:00000001\n' > "$src_pfx/user.reg"

  # Populate fake GPTK 4 + staged coldwar-crossarch-engine
  printf 'D3DMetal-4.0b4\n' > "$gptk/VERSION"
  printf 'd3dshared\n' > "$gptk/external/libd3dshared.dylib"
  printf 'd3dmetal\n' > "$gptk/D3DMetal.framework/Versions/A/D3DMetal"
  printf 'cafw\n' > "$gptk/CrossArchitecture.framework/Versions/A/CrossArchitecture"
  printf 'libca-so\n' > "$gptk/wine/aarch64-unix/libcrossarchitecture.so"
  for dll in libcrossarchitecture.dll dxgi.dll d3d12core.dll d3d12.dll nvngx-on-metalfx.dll; do
    printf '%s\n' "$dll" > "$gptk/wine/aarch64-windows/$dll"
    cp "$gptk/wine/aarch64-windows/$dll" "$ca_eng/lib/wine/aarch64-windows/$dll"
  done
  cp "$gptk/wine/aarch64-unix/libcrossarchitecture.so" "$ca_eng/lib/wine/aarch64-unix/libcrossarchitecture.so"
  ln -s "$gptk/external/libd3dshared.dylib" "$ca_eng/lib/wine/aarch64-unix/d3d12.so"
  ln -s "$gptk/CrossArchitecture.framework" "$ca_eng/lib/external/CrossArchitecture.framework"
  ln -s "$gptk/D3DMetal.framework" "$ca_eng/lib/external/D3DMetal.framework"
  printf 'ci-dll\n' > "$ca_eng/lib/wine/aarch64-windows/ci.dll"
  printf 'bcrypt64\n' > "$ca_eng/lib/wine/aarch64-windows/bcrypt.dll"
  printf 'bcrypt32\n' > "$ca_eng/lib/wine/i386-windows/bcrypt.dll"
  printf 'ntdll-so\n' > "$ca_eng/lib/wine/aarch64-unix/ntdll.so"

  # Compute exact engine signature so coldwar_prepare_engine reuses our staged engine cleanly.
  (
    export SIL_HOME="$home"
    kit="$fakekit"
    gptk="$home/cache/gptk4"
    overlay="$fakekit/payload/bo7/crossarch-overlay.tar.xz"
    . "$kit/tools/digest.sh"
    . "$kit/tools/coldwar-crossarch.sh"
    coldwar_engine_sig > "$ca_eng/.sil-coldwar-arm64"
  )

  # Compile tiny arm64 Mach-O wrappers that exec our shell stubs (so /usr/bin/file confirms arm64).
  cat > "$tmp/exec-stub.c" <<'C'
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
int main(int argc, char **argv) {
    const char *dyld = getenv("DYLD_INSERT_LIBRARIES");
    if (dyld && *dyld) setenv("SIL_TEST_SEEN_DYLD", dyld, 1);
    else unsetenv("SIL_TEST_SEEN_DYLD");
    char **nargv = calloc((size_t)argc + 2, sizeof(char *));
    nargv[0] = "/bin/bash";
    nargv[1] = STUB_SCRIPT;
    for (int i = 1; i < argc; i++) nargv[i + 1] = argv[i];
    execv("/bin/bash", nargv);
    return 127;
}
C
  cat > "$tmp/fake-cw-ws.sh" <<'EOF'
#!/bin/bash
printf 'ws:%s:%s\n' "${WINEPREFIX:-}" "$*" >> "$SIL_HOME/e2e-events.log"
exit 0
EOF
  cat > "$tmp/fake-cw-wine.sh" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "--version" ]; then
  echo "wine-11.23"
  exit 0
fi
printf 'wine:%s|user=%s|pfx=%s|appid=%s|gameid=%s|nodx12=%s|mtl4=%s|mfx=%s|sbm=%s|rm=%s|rexe=%s|dyld=%s|ov=%s\n' \
  "$*" "${USER:-}" "${WINEPREFIX:-}" "${SteamAppId:-}" "${SteamGameId:-}" "${SteamOverlayDisableDX12:-}" \
  "${D3DM_MTL4:-}" "${D3DM_ENABLE_METALFX:-}" "${SIL_BC_STAGE_MASK:-}" "${SIL_MTLFX_REACTIVE_MODE:-}" \
  "${SIL_REFLEX_EXE:-}" "${SIL_TEST_SEEN_DYLD:-}" "${WINEDLLOVERRIDES:-}" \
  >> "$SIL_HOME/e2e-events.log"
case "${1:-}" in
  wineboot)
    mkdir -p "$WINEPREFIX/drive_c/windows/system32" "$WINEPREFIX/drive_c/windows/syswow64" \
      "$WINEPREFIX/drive_c/users/${USER:-crossover}"
    printf 'WINE REGISTRY Version 2\n\n[System\\\\ControlSet001\\\\Services\\\\PlugPlay] 1700000000\n"ImagePath"=str(2):"C:\\\\windows\\\\system32\\\\svchost.exe"\n\n[System\\\\ControlSet001\\\\Services\\\\winebus] 1700000000\n"ImagePath"=str(2):"C:\\\\windows\\\\system32\\\\drivers\\\\winebus.sys"\n"Start"=dword:00000003\n' > "$WINEPREFIX/system.reg"
    printf 'WINE REGISTRY Version 2\n' > "$WINEPREFIX/user.reg"
    ;;
  regedit)
    if [ -f "$WINEPREFIX/drive_c/coldwar-arm64.reg" ]; then
      printf '\n[Software\\\\Microsoft\\\\Wow64\\\\amd64] 1700000000\n@="libcrossarchitecture.dll"\n' >> "$WINEPREFIX/system.reg"
    fi
    if [ -f "$WINEPREFIX/drive_c/coldwar-steam-sync.reg" ]; then
      cp "$WINEPREFIX/drive_c/coldwar-steam-sync.reg" "$SIL_HOME/cw-steam-sync.reg"
    fi
    ;;
  reg)
    printf '    (Default)    REG_SZ    libcrossarchitecture.dll\n'
    ;;
  sc)
    case "${2:-}" in
      query)
        if [ -f "$SIL_HOME/e2e-drv-running" ]; then
          printf 'SERVICE_NAME: %s\n        STATE              : 4  RUNNING\n' "${3:-}"
          exit 0
        else
          echo '012c:err:sc:query_service failed to open service 1060' >&2
          exit 36
        fi
        ;;
      create) touch "$SIL_HOME/e2e-drv-created" ;;
      start)
        touch "$SIL_HOME/e2e-drv-running"
        printf 'SERVICE_NAME: %s\n        STATE              : 4  RUNNING\n' "${3:-}"
        ;;
      stop) rm -f "$SIL_HOME/e2e-drv-running" ;;
    esac
    ;;
  tasklist)
    if [ -f "$SIL_HOME/e2e-t9-running" ]; then
      printf 'Image Name                     PID Session Name\r\nT9ModManager.exe               321 Console\r\n'
    else
      printf 'Image Name                     PID Session Name\r\nexplorer.exe                   100 Console\r\n'
    fi
    ;;
  'C:\T9Mod\T9ModManager.exe')
    touch "$SIL_HOME/e2e-t9-running"
    sleep 4
    ;;
  Steam.exe)
    case "$*" in
      *"-silent"*)
        touch "$SIL_HOME/e2e-steam-alive"
        printf '[2026-12-25 10:00:00] [Logged On, 1, 1] [U:1:12345]\n' >> "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam/logs/connection_log.txt"
        ;;
      *"-applaunch 1985810"*)
        touch "$SIL_HOME/e2e-cw-running"
        ( sleep 0.25; rm -f "$SIL_HOME/e2e-cw-running" ) &
        ;;
      *"-shutdown"*)
        rm -f "$SIL_HOME/e2e-steam-alive" "$SIL_HOME/e2e-cw-running"
        ;;
    esac
    ;;
esac
exit 0
EOF
  chmod +x "$tmp/fake-cw-ws.sh" "$tmp/fake-cw-wine.sh"
  clang -arch arm64 -O2 -DSTUB_SCRIPT="\"$tmp/fake-cw-ws.sh\"" -o "$ca_eng/bin/wineserver" "$tmp/exec-stub.c"
  clang -arch arm64 -O2 -DSTUB_SCRIPT="\"$tmp/fake-cw-wine.sh\"" -o "$ca_eng/bin/wine" "$tmp/exec-stub.c"
  codesign -fs - "$ca_eng/bin/wineserver" "$ca_eng/bin/wine" >/dev/null 2>&1

  cat > "$fakebin/ps" <<'EOF'
#!/bin/bash
if [ "$1" = "-axo" ] && [ "$2" = "comm=" ]; then
  if [ -e "$SIL_HOME/e2e-cw-running" ]; then
    echo 'C:\Program Files (x86)\Steam\steamapps\common\Call of Duty Black Ops Cold War\BlackOpsColdWar.exe'
  fi
  exit 0
fi
if [ -e "$SIL_HOME/e2e-steam-alive" ]; then
  echo "  8888 00:05 C:\\Program Files (x86)\\Steam\\Steam.exe"
fi
EOF
  cat > "$fakebin/lsof" <<'EOF'
#!/bin/bash
printf 'n%s\n' "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam"
EOF
  chmod +x "$fakebin/ps" "$fakebin/lsof"

  # 3a. Launch with brynhildr.sys present and COLDWAR_T9=1 set (must force T9 OFF in Steam mode!).
  SIL_HOME="$home" PATH="$fakebin:$PATH" \
    SIL_CA_WINE_URL="file:///nonexistent" \
    COLDWAR_OS_VERSION="27.3" COLDWAR_T9=1 COLDWAR_MSYNC_FIX=0 \
    COLDWAR_STEAM_LOGIN_TRIES=10 COLDWAR_STEAM_IPC_GRACE=0 \
    COLDWAR_PS_BIN="$fakebin/ps" COLDWAR_STEAM_POLL_SEC=0.05 COLDWAR_STEAM_WAIT_SEC=0.05 \
    DISPLAY_MODE=0 SIL_DISPLAYMODE_BIN=/nonexistent SIL_GAMEPOLICYCTL_BIN=/nonexistent \
    /bin/bash "$fakekit/coldwar.sh" --steam

  # Verify isolated Steam Cold War prefix used; Own Files prefix untouched.
  test -d "$home/prefix-coldwar-steam-crossarch"
  test ! -e "$home/prefix-coldwar-crossarch"
  test -f "$home/prefix-coldwar-steam-crossarch/drive_c/windows/system32/ci.dll"
  test -f "$home/prefix-coldwar-steam-crossarch/drive_c/windows/syswow64/bcrypt.dll"
  test -L "$home/prefix-coldwar-steam-crossarch/drive_c/coldwar"
  test "$(readlink "$home/prefix-coldwar-steam-crossarch/drive_c/coldwar")" = "$(cd -P "$game_dir" && pwd -P)"
  test -L "$home/prefix-coldwar-steam-crossarch/drive_c/Program Files (x86)/Steam"
  test -L "$home/prefix-coldwar-steam-crossarch/drive_c/Program Files (x86)/Common Files/Steam"
  test -L "$home/prefix-coldwar-steam-crossarch/drive_c/users/crossover/AppData/Local/Steam"
  test ! -e "$home/prefix-coldwar-steam-crossarch/drive_c/T9Mod"
  test ! -e "$game_dir/BlackOpsColdWar.start"

  # Verify Steam registry sync (UTF-16LE BOM + hex(2) conversion + ci=native + ucrtbase=builtin).
  /usr/bin/python3 -I - "$home/cw-steam-sync.reg" <<'PY'
import sys
raw = open(sys.argv[1], "rb").read()
assert raw.startswith(b"\xff\xfe"), "cw-steam-sync.reg must start with UTF-16LE BOM"
txt = raw.decode("utf-16")
assert "[HKEY_LOCAL_MACHINE\\System\\CurrentControlSet\\Services\\Steam Client Service]" in txt
assert '"ImagePath"=hex(2):22,00,43,00,3a,00,5c,00' in txt
assert "str(2):" not in txt
assert '"ci"="native"' in txt
assert '"ucrtbase"="builtin"' in txt
PY

  # Verify Ricochet driver create/start/stop, Steam.exe -silent inheriting ALL 5 Cold War patch dylibs
  # + Metal 4 env, Steam.exe -applaunch 1985810 (so steam.exe is parent), Steam -shutdown, and T9 suppression!
  grep -Fq 'wine:sc create atvi-brynhildr_steam_t9 type= kernel start= demand binPath= C:\coldwar\brynhildr.sys|' "$home/e2e-events.log"
  grep -Fq 'wine:sc start atvi-brynhildr_steam_t9|' "$home/e2e-events.log"
  grep -Fq 'wine:sc stop atvi-brynhildr_steam_t9|' "$home/e2e-events.log"
  steam_line=$(grep -F 'wine:Steam.exe -silent -cef-disable-gpu -cef-disable-gpu-compositing -cef-disable-sandbox|' "$home/e2e-events.log")
  printf '%s\n' "$steam_line" | grep -Fq '|user=crossover|pfx='"$home/prefix-coldwar-steam-crossarch"'|appid=|gameid=|nodx12=1|mtl4=1|mfx=1|sbm=0x100|rm=0|rexe=BlackOpsColdWar.exe|'
  printf '%s\n' "$steam_line" | grep -Fq 'libcoldwar-crossarch-arm64.dylib'
  printf '%s\n' "$steam_line" | grep -Fq 'libdx12-reflex-sleep-arm64.dylib'
  printf '%s\n' "$steam_line" | grep -Fq 'libdx12-direct-scanout-arm64.dylib'
  printf '%s\n' "$steam_line" | grep -Fq 'libdx12-shader-cache-arm64.dylib'
  printf '%s\n' "$steam_line" | grep -Fq 'libdx12-metal4-opt-arm64.dylib'
  printf '%s\n' "$steam_line" | grep -Fq 'steam_api64=n,b'
  printf '%s\n' "$steam_line" | grep -Fq 'ucrtbase=b'
  printf '%s\n' "$steam_line" | grep -Fq 'vcruntime140,msvcp140,concrt140=n,b'
  grep -Fq 'wine:Steam.exe -applaunch 1985810|user=crossover|' "$home/e2e-events.log"
  grep -Fq 'wine:Steam.exe -shutdown|' "$home/e2e-events.log"
  ! grep -Fq 'T9ModManager' "$home/e2e-events.log"
  grep -Fq 'Cold War [Steam] | macOS 27.3 | Wine ARM64 | GPTK 4 CrossArchitecture | MTL4=1' "$home/logs/coldwar/latest.log"
  test ! -e "$home/e2e-steam-alive"
  test "$(cat "$src_pfx/drive_c/users/crossover/AppData/Local/Steam/local.vdf")" = "token-data"

  # 3b. Launch again WITHOUT brynhildr.sys (must skip sc cleanly and still launch via -applaunch 1985810).
  rm -f "$game_dir/brynhildr.sys" "$game_dir/installscript_1985810.vdf"
  : > "$home/e2e-events.log"
  SIL_HOME="$home" PATH="$fakebin:$PATH" \
    SIL_CA_WINE_URL="file:///nonexistent" \
    COLDWAR_OS_VERSION="27.3" COLDWAR_MSYNC_FIX=0 \
    COLDWAR_STEAM_LOGIN_TRIES=10 COLDWAR_STEAM_IPC_GRACE=0 \
    COLDWAR_PS_BIN="$fakebin/ps" COLDWAR_STEAM_POLL_SEC=0.05 COLDWAR_STEAM_WAIT_SEC=0.05 \
    DISPLAY_MODE=0 SIL_DISPLAYMODE_BIN=/nonexistent SIL_GAMEPOLICYCTL_BIN=/nonexistent \
    /bin/bash "$fakekit/coldwar.sh" --steam
  ! grep -Fq 'wine:sc ' "$home/e2e-events.log"
  grep -Fq 'wine:Steam.exe -applaunch 1985810|' "$home/e2e-events.log"
  test ! -e "$home/e2e-steam-alive"

  # 3b2. Direct fallback (COLDWAR_STEAM_APPLAUNCH=0) still supports direct C:\coldwar\BlackOpsColdWar.exe.
  : > "$home/e2e-events.log"
  SIL_HOME="$home" PATH="$fakebin:$PATH" \
    SIL_CA_WINE_URL="file:///nonexistent" \
    COLDWAR_OS_VERSION="27.3" COLDWAR_MSYNC_FIX=0 \
    COLDWAR_STEAM_LOGIN_TRIES=10 COLDWAR_STEAM_IPC_GRACE=0 \
    COLDWAR_STEAM_APPLAUNCH=0 \
    DISPLAY_MODE=0 SIL_DISPLAYMODE_BIN=/nonexistent SIL_GAMEPOLICYCTL_BIN=/nonexistent \
    /bin/bash "$fakekit/coldwar.sh" --steam
  game_line=$(grep -F 'wine:C:\coldwar\BlackOpsColdWar.exe|' "$home/e2e-events.log")
  printf '%s\n' "$game_line" | grep -Fq '|appid=1985810|gameid=1985810|nodx12=1|mtl4=1|mfx=1|sbm=0x100|rm=0|rexe=BlackOpsColdWar.exe|'
  printf '%s\n' "$game_line" | grep -Fq 'libcoldwar-crossarch-arm64.dylib'
  test ! -e "$home/e2e-steam-alive"

  # 3c. Launch Steam Cold War via T9-Mod (--steam --t9): must link C:\T9Mod, launch T9ModManager.exe
  # with stripped Metal/BC env alongside Steam -applaunch 1985810 + all 5 patch dylibs, and keep wineserver alive.
  : > "$home/e2e-events.log"
  SIL_HOME="$home" PATH="$fakebin:$PATH" \
    SIL_CA_WINE_URL="file:///nonexistent" \
    COLDWAR_OS_VERSION="27.3" COLDWAR_MSYNC_FIX=0 \
    COLDWAR_STEAM_LOGIN_TRIES=10 COLDWAR_STEAM_IPC_GRACE=0 \
    COLDWAR_PS_BIN="$fakebin/ps" COLDWAR_STEAM_POLL_SEC=0.05 COLDWAR_STEAM_WAIT_SEC=0.05 \
    DISPLAY_MODE=0 SIL_DISPLAYMODE_BIN=/nonexistent SIL_GAMEPOLICYCTL_BIN=/nonexistent \
    /bin/bash "$fakekit/coldwar.sh" --steam --t9
  test -L "$home/prefix-coldwar-steam-crossarch/drive_c/T9Mod"
  test "$(readlink "$home/prefix-coldwar-steam-crossarch/drive_c/T9Mod")" = "$home/t9mod"
  t9_line=$(grep -F 'wine:C:\T9Mod\T9ModManager.exe|' "$home/e2e-events.log")
  printf '%s\n' "$t9_line" | grep -Fq '|sbm=|rm=|'
  grep -Fq 'wine:Steam.exe -silent -cef-disable-gpu -cef-disable-gpu-compositing -cef-disable-sandbox|' "$home/e2e-events.log"
  grep -Fq 'wine:Steam.exe -applaunch 1985810|' "$home/e2e-events.log"
  grep -Fq '| T9=1 |' "$home/logs/coldwar/latest.log"
  ! grep -Fq "ws:$home/prefix-coldwar-steam-crossarch:-k" "$home/e2e-events.log"
  test ! -e "$home/e2e-steam-alive"

  # 3d. Plain --steam while T9ModManager.exe is still open must refuse cleanly.
  t9_err=$(SIL_HOME="$home" PATH="$fakebin:$PATH" \
    SIL_CA_WINE_URL="file:///nonexistent" \
    COLDWAR_OS_VERSION="27.3" COLDWAR_MSYNC_FIX=0 \
    COLDWAR_STEAM_LOGIN_TRIES=10 COLDWAR_STEAM_IPC_GRACE=0 \
    COLDWAR_PS_BIN="$fakebin/ps" COLDWAR_STEAM_POLL_SEC=0.05 COLDWAR_STEAM_WAIT_SEC=0.05 \
    DISPLAY_MODE=0 SIL_DISPLAYMODE_BIN=/nonexistent SIL_GAMEPOLICYCTL_BIN=/nonexistent \
    /bin/bash "$fakekit/coldwar.sh" --steam 2>&1 || true)
  printf '%s\n' "$t9_err" | grep -Fq 'Quit T9 Mod Manager first'

  # 3e. Once T9ModManager.exe closes, plain --steam removes the C:\T9Mod link and runs clean T9=0.
  rm -f "$home/e2e-t9-running"
  : > "$home/e2e-events.log"
  SIL_HOME="$home" PATH="$fakebin:$PATH" \
    SIL_CA_WINE_URL="file:///nonexistent" \
    COLDWAR_OS_VERSION="27.3" COLDWAR_MSYNC_FIX=0 \
    COLDWAR_STEAM_LOGIN_TRIES=10 COLDWAR_STEAM_IPC_GRACE=0 \
    COLDWAR_PS_BIN="$fakebin/ps" COLDWAR_STEAM_POLL_SEC=0.05 COLDWAR_STEAM_WAIT_SEC=0.05 \
    DISPLAY_MODE=0 SIL_DISPLAYMODE_BIN=/nonexistent SIL_GAMEPOLICYCTL_BIN=/nonexistent \
    /bin/bash "$fakekit/coldwar.sh" --steam
  test ! -e "$home/prefix-coldwar-steam-crossarch/drive_c/T9Mod"
  ! grep -Fq 'T9ModManager' "$home/e2e-events.log"
  grep -Fq '| T9=0 |' "$home/logs/coldwar/latest.log"

  # 3f. Verify coldwar.sh stop shuts down running Steam in prefix-coldwar-steam-crossarch and stops wineserver.
  : > "$home/e2e-events.log"
  touch "$home/e2e-steam-alive"
  SIL_HOME="$home" PATH="$fakebin:$PATH" \
    SIL_DISPLAYMODE_BIN=/nonexistent SIL_GAMEPOLICYCTL_BIN=/nonexistent \
    /bin/bash "$fakekit/coldwar.sh" stop
  grep -Fq 'wine:Steam.exe -shutdown|' "$home/e2e-events.log"
  grep -Fq "ws:$home/prefix-coldwar-steam-crossarch:-k" "$home/e2e-events.log"
  test ! -e "$home/e2e-steam-alive"
)
echo "PASS Cold War Steam end-to-end launch parity (isolated prefix, Own Files Cold War patches, Steam -applaunch 1985810, optional driver, graceful stop)"

# 4. Regression tests for SteamUI readiness wait, dropped -applaunch retry,
#    EULA/ShowInterstitials prompt surfacing, and explicit LaunchApp failure fast-fail.
(
  home="$tmp/applaunch-home"
  src_pfx="$home/prefix-steam"
  src_steam="$src_pfx/drive_c/Program Files (x86)/Steam"
  dst_pfx="$home/prefix-coldwar-steam-crossarch"
  fakebin="$tmp/applaunch-bin"
  fakekit="$tmp/applaunch-kit"
  mkdir -p "$home/logs/coldwar" "$home/cache" \
    "$src_steam/config" "$src_steam/logs" \
    "$dst_pfx/drive_c/Program Files (x86)" \
    "$fakebin" "$fakekit/tools"
  cp "$kit/tools/steam-session.sh" "$kit/tools/coldwar-steam.sh" "$kit/tools/coldwar-start.sh" "$fakekit/tools/"
  ln -s "$src_steam" "$dst_pfx/drive_c/Program Files (x86)/Steam"
  printf 'steam-exe\n' > "$src_steam/Steam.exe"

  cat > "$fakebin/ps" <<'EOF'
#!/bin/bash
if [ "$1" = "-axo" ] && [ "$2" = "comm=" ]; then
  if [ -e "$SIL_HOME/cw-running" ]; then
    echo 'C:\Program Files (x86)\Steam\steamapps\common\Call of Duty Black Ops Cold War\BlackOpsColdWar.exe'
  fi
  exit 0
fi
if [ -e "$SIL_HOME/steam-alive" ]; then
  echo "  8899 00:05 C:\\Program Files (x86)\\Steam\\Steam.exe"
fi
EOF
  cat > "$fakebin/lsof" <<'EOF'
#!/bin/bash
printf 'n%s\n' "$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam"
EOF
  chmod +x "$fakebin/ps" "$fakebin/lsof"

  fake_wine="$tmp/applaunch-wine"
  cat > "$fake_wine" <<'EOF'
#!/bin/bash
printf 'wine:%s\n' "$*" >> "$SIL_HOME/calls.log"
logs="$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam/logs"
case "$*" in
  *"-silent"*)
    touch "$SIL_HOME/steam-alive"
    printf '[2026-12-26 21:17:55] [Logged On, 4, 3] [U:1:12345]\n' >> "$logs/connection_log.txt"
    printf '[2026-12-26 21:17:55] [ WaitingForServerResponse ] SetLoginState: WaitingForLibraryReady - OK\n' >> "$logs/steamui_login.txt"
    ( sleep 0.15; printf '[2026-12-26 21:17:58] [ WaitingForLibraryReady ] SetLoginState: Success - OK\n' >> "$logs/steamui_login.txt" ) &
    ;;
  *"-applaunch 1985810"*)
    cnt=0
    [ -f "$SIL_HOME/applaunch-count" ] && cnt=$(cat "$SIL_HOME/applaunch-count")
    cnt=$((cnt + 1))
    printf '%s\n' "$cnt" > "$SIL_HOME/applaunch-count"
    case "${SIL_TEST_SCENARIO:-}" in
      retry)
        if [ "$cnt" -ge 2 ]; then
          printf '[2026-12-26 21:18:06] GameAction [AppID 1985810, ActionID 1] : LaunchApp changed task to CreatingProcess with ""\n' >> "$logs/console_log.txt"
          touch "$SIL_HOME/cw-running"
          ( sleep 0.15; rm -f "$SIL_HOME/cw-running" ) &
        fi
        ;;
      eula)
        printf '[2026-12-26 21:18:01] GameAction [AppID 1985810, ActionID 1] : LaunchApp changed task to ShowInterstitials with ""\n' >> "$logs/console_log.txt"
        printf '[2026-12-26 21:18:01] GameAction [AppID 1985810, ActionID 1] : LaunchApp waiting for user response to ShowInterstitials ""\n' >> "$logs/console_log.txt"
        ;;
      fail)
        printf '[2026-12-26 21:18:01] GameAction [AppID 1985810, ActionID 1] : LaunchApp failed with AppError_29\n' >> "$logs/console_log.txt"
        ;;
    esac
    ;;
  *"steam://open/main"*)
    touch "$SIL_HOME/opened-main"
    ;;
  *"-shutdown"*)
    rm -f "$SIL_HOME/steam-alive" "$SIL_HOME/cw-running"
    ;;
esac
exit 0
EOF
  chmod +x "$fake_wine"

  die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
  export PATH="$fakebin:$PATH"
  export SIL_HOME="$home"
  export WINEPREFIX="$dst_pfx"
  kit="$fakekit"
  . "$kit/tools/coldwar-start.sh"
  . "$kit/tools/coldwar-steam.sh"

  # 4a. coldwar_steam_start waits for SteamUI SetLoginState: Success (not just connection_log Logged On).
  : > "$src_steam/logs/console_log.txt"
  COLDWAR_STEAM_LOGIN_TRIES=20 COLDWAR_STEAM_IPC_GRACE=1 \
    COLDWAR_STEAM_READY_TRIES=30 COLDWAR_STEAM_READY_POLL_SEC=0.05 COLDWAR_STEAM_READY_SETTLE_SEC=0 \
    coldwar_steam_start "$fake_wine" "$home/logs/coldwar/steam.log" "$home/logs/coldwar/latest.log"
  grep -Fq 'SetLoginState: Success' "$src_steam/logs/steamui_login.txt"

  # 4b. Dropped initial -applaunch 1985810 is automatically retried when console_log shows no LaunchApp activity.
  rm -f "$home/applaunch-count" "$home/cw-running"
  : > "$home/logs/coldwar/latest.log"
  SIL_TEST_SCENARIO=retry COLDWAR_PS_BIN="$fakebin/ps" \
    COLDWAR_STEAM_LAUNCH_TRIES=20 COLDWAR_STEAM_POLL_SEC=0.02 COLDWAR_STEAM_WAIT_SEC=0.02 \
    COLDWAR_STEAM_INSPECT_EVERY=2 COLDWAR_STEAM_RELAUNCH_T1=4 COLDWAR_STEAM_RELAUNCH_T2=10 \
    coldwar_steam_applaunch "$fake_wine" "$home/logs/coldwar/steam.log" "$home/logs/coldwar/latest.log" 0
  test "$(cat "$home/applaunch-count")" -eq 2
  grep -Fq 'retrying -applaunch 1985810' "$home/logs/coldwar/latest.log"

  # 4c. Pending EULA/ShowInterstitials surfaces Steam via steam://open/main and reports clear prompt guidance.
  rm -f "$home/applaunch-count" "$home/cw-running" "$home/opened-main"
  : > "$home/logs/coldwar/latest.log"
  eula_rc=0
  eula_out=$(SIL_TEST_SCENARIO=eula COLDWAR_PS_BIN="$fakebin/ps" \
    COLDWAR_STEAM_LAUNCH_TRIES=10 COLDWAR_STEAM_POLL_SEC=0.02 COLDWAR_STEAM_WAIT_SEC=0.02 \
    COLDWAR_STEAM_INSPECT_EVERY=2 COLDWAR_STEAM_PROMPT_EXTEND=0 \
    coldwar_steam_applaunch "$fake_wine" "$home/logs/coldwar/steam.log" "$home/logs/coldwar/latest.log" 0 2>&1) || eula_rc=$?
  test "$eula_rc" -eq 67
  test -f "$home/opened-main"
  printf '%s\n' "$eula_out" | grep -Fq 'accept the Cold War EULA or prompt'
  grep -Fq 'waiting for user confirmation in Steam' "$home/logs/coldwar/latest.log"
  coldwar_exit_reason 67 "$home/logs/coldwar/latest.log" | grep -Fq 'EULA'

  # 4d. Explicit LaunchApp failure fast-fails with diagnostics written into latest.log.
  rm -f "$home/applaunch-count" "$home/cw-running"
  : > "$home/logs/coldwar/latest.log"
  fail_rc=0
  SIL_TEST_SCENARIO=fail COLDWAR_PS_BIN="$fakebin/ps" \
    COLDWAR_STEAM_LAUNCH_TRIES=40 COLDWAR_STEAM_POLL_SEC=0.02 COLDWAR_STEAM_WAIT_SEC=0.02 \
    COLDWAR_STEAM_INSPECT_EVERY=2 \
    coldwar_steam_applaunch "$fake_wine" "$home/logs/coldwar/steam.log" "$home/logs/coldwar/latest.log" 0 >/dev/null || fail_rc=$?
  test "$fail_rc" -eq 67
  grep -Fq 'LaunchApp failed with AppError_29' "$home/logs/coldwar/latest.log"
  coldwar_exit_reason 67 "$home/logs/coldwar/latest.log" | grep -Fq 'free disk space'
)
echo "PASS Cold War SteamUI readiness wait, dropped-applaunch retry, EULA prompt surfacing, and LaunchApp failure diagnostics"
