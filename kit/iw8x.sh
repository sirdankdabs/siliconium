#!/bin/bash
# Siliconium: Call of Duty: Modern Warfare (2019) via IW8x
#   kit/iw8x.sh install <msi_path>   Install WebView2 Runtime + IW8x.msi into isolated CrossArch prefix
#   kit/iw8x.sh launch|play          Launch IW8x via Native ARM64 CrossArchitecture + Wine 12 + Apple GPTK 4
#   kit/iw8x.sh stop                 Stop IW8x, WebView2 helpers, game processes, and restore display/Game Mode
#   kit/iw8x.sh status               Report key=value installation & runtime status
#
# Strictly isolated from IW8-Mod, MW2019, BO6, BO7, Cold War, MW4, Steam, Battle.net, and Plutonium:
#   - Isolated engine:  $home/cache/iw8x-crossarch-engine (deduplicated via cache/crossarch-base)
#   - Isolated prefix:  $home/prefix-iw8x-crossarch
#   - Isolated cache:   $home/cache/iw8x-crossarch, $home/cache/webview2
#   - Isolated logs:    $home/logs/iw8x/, $home/logs/iw8x.log, $home/logs/iw8x-install.log
#   - Isolated shaders: DIRHELPER_USER_DIR_SUFFIX=io.siliconium.iw8x.crossarch.*
#   - Never bundles IW8x.msi or IW8x.exe.
set -uo pipefail

kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
[ -f "$kit/tools/migrate.sh" ] && . "$kit/tools/migrate.sh"
[ -f "$kit/tools/dx12-common.sh" ] && . "$kit/tools/dx12-common.sh"
[ -f "$kit/tools/dx12-display.sh" ] && . "$kit/tools/dx12-display.sh"
[ -f "$kit/tools/crossarch-engine.sh" ] && . "$kit/tools/crossarch-engine.sh"
[ -f "$kit/tools/external-drives.sh" ] && . "$kit/tools/external-drives.sh"
[ -f "$kit/tools/wine-folders.sh" ] && . "$kit/tools/wine-folders.sh"
if declare -F sil_dx12_load_settings >/dev/null 2>&1; then
  sil_dx12_load_settings "$home/settings.conf"
fi
[ -f "$kit/tools/dl-progress.sh" ] && . "$kit/tools/dl-progress.sh"

step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

iw8x_gptk4_dir="$home/cache/gptk4"
iw8x_gptk4_fw="$iw8x_gptk4_dir/D3DMetal.framework"
iw8x_gptk4_ca_fw="$iw8x_gptk4_dir/CrossArchitecture.framework"
iw8x_ca_engine="$home/cache/iw8x-crossarch-engine"
iw8x_ca_prefix="$home/prefix-iw8x-crossarch"
iw8x_ca_cache="$home/cache/iw8x-crossarch"
iw8x_logs="$home/logs/iw8x"
iw8x_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"
iw8x_ca_wine_url="${SIL_CA_WINE_URL:-https://github.com/callumgare/wine-mac-builds/releases/download/wine-macfixes-11.23-build8-macos-arm64/wine-macfixes-11.23-build8-macos-arm64.tar.xz}"
iw8x_ca_wine_sha256="${SIL_CA_WINE_SHA256:-8c201d6b3f7967790c528579186efd4633e526f759dd956a9ab04cc3514352f9}"
iw8x_exe_rel="Program Files/IW8x/IW8x.exe"
iw8x_exe_path="$iw8x_ca_prefix/drive_c/$iw8x_exe_rel"
iw8x_wv2_dir="$home/cache/webview2"
iw8x_wv2_cache="$iw8x_wv2_dir/MicrosoftEdgeWebView2RuntimeInstallerX64.exe"
iw8x_wv2_url="${SIL_IW8X_WEBVIEW2_URL:-https://go.microsoft.com/fwlink/?linkid=2124701}"

iw8x_macos_version() {
  sil_ca_macos_version IW8X_MACOS_VERSION
}

iw8x_macos_is_at_least_27_3() {
  sil_ca_macos_is_27_3_plus "$(iw8x_macos_version)"
}

iw8x_os_build() {
  sil_dx12_os_build IW8X_OS_BUILD
}

iw8x_gptk4_version() {
  sil_ca_gptk4_version "$iw8x_gptk4_dir" "D3DMetal-4"
}

iw8x_has_gptk4_crossarch() {
  sil_ca_has_gptk4_crossarch "$iw8x_gptk4_dir" "$iw8x_ca_overlay" "$(iw8x_macos_version)" 1
}

iw8x_check_platform() {
  local arch="${IW8X_ARCH:-$(uname -m)}"
  local ver maj
  if [ "$arch" != "arm64" ]; then
    die "IW8x requires Apple Silicon (ARM64) and macOS 27+ with Apple GPTK 4 CrossArchitecture."
  fi
  ver=$(iw8x_macos_version)
  maj=$(sil_ca_macos_major "$ver")
  if [ "$maj" -lt 27 ]; then
    die "IW8x requires macOS 27 or later with Apple GPTK 4 CrossArchitecture (detected macOS ${ver})."
  fi
  if ! iw8x_has_gptk4_crossarch; then
    die "IW8x requires Apple Game Porting Toolkit 4 with CrossArchitecture.framework and ARM64 DX12 modules. Import your Apple Developer GPTK 4 .dmg in Settings."
  fi
}

iw8x_check_runtime_symlinks() {
  local p
  for p in "$home/cache" "$iw8x_ca_cache" "$iw8x_wv2_dir" "$iw8x_ca_engine" "$iw8x_ca_engine.old" \
           "$iw8x_ca_prefix" "$home/logs" "$iw8x_logs" \
           "$home/logs/iw8x.log" "$home/logs/iw8x-install.log" "$home/logs/displaymode.log" \
           "$iw8x_ca_cache/launch.pid"; do
    [ ! -L "$p" ] || die "IW8x needs its own isolated runtime folders (symlink rejected: $p)."
  done
}

iw8x_log_cap() {
  local f=${1:-}
  [ -n "$f" ] && [ -f "$f" ] || return 0
  if [ "$(/usr/bin/stat -f%z "$f" 2>/dev/null || echo 0)" -gt 2097152 ]; then
    tail -c 1048576 "$f" > "$f.tmp" && mv -f "$f.tmp" "$f" || true
  fi
}

iw8x_start_wineserver() {
  local mlog=0 mtarget="/dev/null"
  if [ "${IW8X_MSYNC_LOG:-0}" != 0 ]; then
    mlog=1
    mtarget="${1:-/dev/null}"
  fi
  sil_ca_start_wineserver "${WINESERVER:-}" -p60 "$kit/payload/mw4/libmw4-msync-vmmap.dylib" "${IW8X_MSYNC_FIX:-1}" "$mtarget" "$mlog" || true
}

iw8x_is_default_home() {
  [ "${SIL_TEST_MODE:-0}" != "1" ] || return 1
  [ "$home" = "$HOME/Library/Application Support/Siliconium" ] || return 1
  case "$HOME" in
    /Users/*) return 0 ;;
    *) return 1 ;;
  esac
}

iw8x_reap_prefix_helpers() {   # <prefix>
  local pfx="${1:-${WINEPREFIX:-}}" pfx_real="" pid="" env_line="" cwd=""
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0
  pfx_real=$(cd -P -- "$pfx" 2>/dev/null && pwd -P) || pfx_real="$pfx"
  pfx_real=${pfx_real%/}
  [ -n "$pfx_real" ] && [ "$pfx_real" != "/" ] || return 0
  while IFS= read -r pid; do
    [ -n "$pid" ] && [ "$pid" != "$$" ] || continue
    env_line=$(/bin/ps eww -p "$pid" -o command= 2>/dev/null || true)
    case " $env_line " in
      *" WINEPREFIX=$pfx "*|*" WINEPREFIX=$pfx_real "*)
        kill -KILL "$pid" 2>/dev/null || true
        continue
        ;;
      *" WINEPREFIX="*)
        continue
        ;;
    esac
    cwd=$(/usr/sbin/lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | awk '/^n/ && !seen { print substr($0, 2); seen=1 }' || true)
    case "$cwd/" in
      "$pfx_real/"*) kill -KILL "$pid" 2>/dev/null || true ;;
    esac
  done < <(/bin/ps -axo pid=,command= 2>/dev/null | LC_ALL=C awk '
    {
      pid = $1
      low = tolower($0)
      if (low ~ /awk|iw8x\.sh/) next
      if (low ~ /(msedgewebview2|microsoftedgeupdate|webview2|winedevice(-ec)?|plugplay|explorer|services|svchost|rpcss|conhost)\.exe/) {
        print pid
      }
    }' || true)
}

iw8x_stop_wineserver() {
  sil_ca_stop_wineserver "${1:-${WINESERVER:-}}"
  iw8x_reap_prefix_helpers "${WINEPREFIX:-$iw8x_ca_prefix}"
}

iw8x_validate_msi() {   # <msi_path>
  local msi=${1:-}
  [ -n "$msi" ] || die "Specify the path to IW8x.msi (usage: iw8x.sh install <msi_path>)."
  /usr/bin/python3 -I - "$msi" <<'PY' || exit 1
import os, stat, sys

path = sys.argv[1]
try:
    st = os.lstat(path)
except FileNotFoundError:
    sys.exit(f"ERROR: IW8x installer was not found: {path}")
except OSError as exc:
    sys.exit(f"ERROR: Cannot inspect IW8x installer: {exc}")

if stat.S_ISLNK(st.st_mode):
    sys.exit("ERROR: IW8x.msi cannot be a symbolic link. Select the downloaded IW8x.msi file directly.")
if not stat.S_ISREG(st.st_mode) or st.st_size < 8:
    sys.exit("ERROR: Selected IW8x.msi must be a non-empty regular file.")

try:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as f:
        magic = f.read(8)
except OSError as exc:
    sys.exit(f"ERROR: Cannot read IW8x.msi: {exc}")

if magic != b"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1":
    sys.exit("ERROR: Selected file is not a valid Windows Installer (.msi) package.")
PY
}

iw8x_ensure_engine() (
  set -o pipefail
  iw8x_check_platform
  . "$kit/tools/digest.sh" || die "Missing file integrity helpers."

  local sig_expected dl_cache tar_file stage="" top ver_txt header ca_bin
  local sig_files=()
  ver_txt=$(cat "$iw8x_gptk4_dir/VERSION" 2>/dev/null || true)
  header="iw8x-ca-v1"$'\n'"${iw8x_ca_wine_sha256}"$'\n'"${ver_txt}"
  [ -f "$iw8x_gptk4_dir/VERSION" ] && header="${header}"$'\n'
  sig_files=(
    "$iw8x_ca_overlay"
    "$iw8x_gptk4_dir/external/libd3dshared.dylib"
    "$iw8x_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so"
    "$iw8x_gptk4_dir/wine/aarch64-windows/libcrossarchitecture.dll"
    "$iw8x_gptk4_dir/wine/aarch64-windows/d3d12.dll"
    "$iw8x_gptk4_dir/wine/aarch64-windows/d3d12core.dll"
    "$iw8x_gptk4_dir/wine/aarch64-windows/dxgi.dll"
  )
  [ -f "$iw8x_gptk4_dir/wine/aarch64-windows/nvapi64.dll" ] && sig_files+=("$iw8x_gptk4_dir/wine/aarch64-windows/nvapi64.dll")
  [ -f "$iw8x_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" ] && sig_files+=("$iw8x_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll")
  ca_bin=$(sil_ca_gptk4_ca_bin "$iw8x_gptk4_ca_fw" 2>/dev/null || true)
  [ -n "$ca_bin" ] && [ -f "$ca_bin" ] && sig_files+=("$ca_bin")
  sig_expected=$(sil_ca_engine_sig "$header" "${sig_files[@]}")

  if [ -x "$iw8x_ca_engine/bin/wine" ] &&
     [ -x "$iw8x_ca_engine/bin/wineserver" ] &&
     [ -f "$iw8x_ca_engine/.sil-iw8x-ca-sig" ] &&
     [ "$(cat "$iw8x_ca_engine/.sil-iw8x-ca-sig" 2>/dev/null || true)" = "$sig_expected" ] &&
     [ -d "$iw8x_ca_engine/lib/wine/aarch64-unix/wine.app" ] &&
     [ "$iw8x_ca_engine/lib/external/CrossArchitecture.framework" -ef "$iw8x_gptk4_ca_fw" ] &&
     [ "$iw8x_ca_engine/lib/external/D3DMetal.framework" -ef "$iw8x_gptk4_fw" ] &&
     [ "$iw8x_ca_engine/lib/wine/aarch64-unix/d3d12.so" -ef "$iw8x_gptk4_dir/external/libd3dshared.dylib" ] &&
     cmp -s "$iw8x_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so" "$iw8x_ca_engine/lib/wine/aarch64-unix/libcrossarchitecture.so" 2>/dev/null &&
     cmp -s "$iw8x_gptk4_dir/wine/aarch64-windows/libcrossarchitecture.dll" "$iw8x_ca_engine/lib/wine/aarch64-windows/libcrossarchitecture.dll" 2>/dev/null &&
     cmp -s "$iw8x_gptk4_dir/wine/aarch64-windows/d3d12.dll" "$iw8x_ca_engine/lib/wine/aarch64-windows/d3d12.dll" 2>/dev/null &&
     cmp -s "$iw8x_gptk4_dir/wine/aarch64-windows/d3d12core.dll" "$iw8x_ca_engine/lib/wine/aarch64-windows/d3d12core.dll" 2>/dev/null &&
     cmp -s "$iw8x_gptk4_dir/wine/aarch64-windows/dxgi.dll" "$iw8x_ca_engine/lib/wine/aarch64-windows/dxgi.dll" 2>/dev/null &&
     { [ ! -f "$iw8x_gptk4_dir/wine/aarch64-windows/nvapi64.dll" ] ||
       cmp -s "$iw8x_gptk4_dir/wine/aarch64-windows/nvapi64.dll" "$iw8x_ca_engine/lib/wine/aarch64-windows/nvapi64.dll" 2>/dev/null; } &&
     { [ ! -f "$iw8x_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" ] ||
       cmp -s "$iw8x_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$iw8x_ca_engine/lib/wine/aarch64-windows/nvngx-on-metalfx.dll" 2>/dev/null; } &&
     { [ ! -f "$iw8x_ca_engine/lib/wine/aarch64-unix/winebus.so" ] ||
       { [ -f "$kit/tools/crossarch-controllers.sh" ] && . "$kit/tools/crossarch-controllers.sh" && sil_ca_winebus_has_sdl "$iw8x_ca_engine"; }; } &&
     { ! declare -F sil_ca_engine_layout_ok >/dev/null 2>&1 ||
       sil_ca_engine_layout_ok "$iw8x_ca_engine" "$home" "${SIL_CA_WINE_VERSION:-wine-macfixes-11.23-build8-macos-arm64}" "$iw8x_ca_wine_sha256" "$iw8x_ca_overlay"; }; then
    return 0
  fi

  mkdir -p "$home/cache" || die "Could not create Siliconium cache directory."
  sil_ca_acquire_lock "$iw8x_ca_engine.pid" "Cannot lock the IW8x CrossArchitecture engine cache."
  trap 'if [ -n "$stage" ]; then rm -rf "$stage"; fi; sil_ca_release_lock "$iw8x_ca_engine.pid"' EXIT
  sil_ca_recover_engine "$iw8x_ca_engine" || die "Could not restore the previous IW8x ARM64 engine."

  dl_cache="$home/cache/bo7-crossarch-downloads"
  tar_file="$dl_cache/wine-macfixes-11.23-build8-macos-arm64.tar.xz"
  step "Staging Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 engine for IW8x"
  stage=$(mktemp -d "$home/cache/iw8x-crossarch-engine.tmp.XXXXXX") || die "Could not create CrossArchitecture staging folder."
  top=$(sil_ca_stage_shared_engine "$home" "$tar_file" "" "$iw8x_ca_wine_url" \
    "${SIL_CA_WINE_VERSION:-wine-macfixes-11.23-build8-macos-arm64}" "$iw8x_ca_wine_sha256" \
    "$iw8x_ca_overlay" "$stage" "Downloading Native ARM64 Wine Runtime") ||
    die "Failed to download or stage shared ARM64 Wine runtime for IW8x."

  sil_ca_link_gptk4_runtime "$top" "$iw8x_gptk4_dir" || die "Could not stage Apple GPTK 4 CrossArchitecture modules."
  printf '%s\n' "$sig_expected" > "$top/.sil-iw8x-ca-sig" || die "Could not save the IW8x engine signature."
  [[ -x "$top/bin/wineserver" && -d "$top/lib/external/CrossArchitecture.framework" &&
     -d "$top/lib/external/D3DMetal.framework" && -f "$top/lib/external/libd3dshared.dylib" ]] ||
    die "Incomplete IW8x CrossArchitecture runtime."
  sil_ca_swap_engine "$iw8x_ca_engine" "$top" .sil-iw8x-ca-sig bin/wine ||
    die "Could not finalize CrossArchitecture engine for IW8x."
)

iw8x_setup_prefix() {   # <prefix>
  local pfx=$1
  . "$kit/tools/digest.sh" || die "Missing file integrity helpers."
  [ -f "$kit/tools/crossarch-prefix.sh" ] && . "$kit/tools/crossarch-prefix.sh"
  mkdir -p "$pfx" "$home/logs"

  local prefix_fresh=0
  if [ ! -f "$pfx/system.reg" ] || [ ! -d "$pfx/drive_c/windows/system32" ]; then
    prefix_fresh=1
    step "Preparing isolated Native ARM64 CrossArchitecture prefix for IW8x"
    iw8x_stop_wineserver "$WINESERVER"
    WINEMSYNC=0 WINEESYNC=0 WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$wine_bin" wineboot --init </dev/null > "$home/logs/iw8x-crossarch-wineboot.log" 2>&1 ||
      die "Failed to initialize IW8x CrossArchitecture Wine prefix (see logs/iw8x-crossarch-wineboot.log)."
    "$WINESERVER" -w </dev/null >> "$home/logs/iw8x-crossarch-wineboot.log" 2>&1 || true
  fi

  # Keep Documents and Desktop prefix-local so macOS TCC never blocks configs
  # and Wine desktop shortcuts never pollute the user's real ~/Desktop.
  local udir ubase ulow docs_dir desk_dir
  for udir in "$pfx/drive_c/users"/*; do
    [ -d "$udir" ] && [ ! -L "$udir" ] || continue
    ubase="${udir##*/}"
    ulow=$(printf '%s' "$ubase" | tr '[:upper:]' '[:lower:]')
    case "$ulow" in
      .*|public|default|"default user"|"all users") continue ;;
    esac
    docs_dir="$udir/Documents"
    [ -L "$docs_dir" ] && rm -f "$docs_dir"
    mkdir -p "$docs_dir/Call of Duty Modern Warfare/players"
    desk_dir="$udir/Desktop"
    [ -L "$desk_dir" ] && rm -f "$desk_dir"
    mkdir -p "$desk_dir"
  done
  [ ! -L "$pfx/dosdevices" ] && mkdir -p "$pfx/dosdevices"

  local sys32="$pfx/drive_c/windows/system32"
  local syswow64="$pfx/drive_c/windows/syswow64"
  [ ! -L "$pfx/drive_c/windows" ] && [ ! -L "$sys32" ] && [ ! -L "$sys32/drivers" ] ||
    die "Unsafe IW8x Wine prefix layout."
  mkdir -p "$sys32" "$sys32/drivers"
  local mod_name mod_src
  for mod_name in ci.dll bcrypt.dll winedevice-ec.exe winedevice.exe services.exe ntoskrnl.exe ntdll.dll kernelbase.dll kernel32.dll win32u.dll winemac.drv; do
    mod_src="$iw8x_ca_engine/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    sil_dx12_sync_module "$mod_src" "$sys32/$mod_name" ".iw8x-module" ||
      die "Could not synchronize $mod_name in IW8x's ARM64 prefix."
  done
  for mod_name in winebus.sys winehid.sys hidclass.sys hidparse.sys; do
    mod_src="$iw8x_ca_engine/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    sil_dx12_sync_module "$mod_src" "$sys32/drivers/$mod_name" ".iw8x-module" ||
      die "Could not synchronize drivers/$mod_name in IW8x's ARM64 prefix."
  done
  if [ -d "$syswow64" ] && [ ! -L "$syswow64" ] && [ -f "$iw8x_ca_engine/lib/wine/i386-windows/bcrypt.dll" ]; then
    sil_dx12_sync_module "$iw8x_ca_engine/lib/wine/i386-windows/bcrypt.dll" "$syswow64/bcrypt.dll" ".iw8x-module" ||
      die "Could not synchronize 32-bit bcrypt.dll in IW8x's ARM64 prefix."
  fi
  local dll bn
  for dll in "$iw8x_gptk4_dir/wine/aarch64-windows"/*.dll; do
    [ -f "$dll" ] || continue
    bn=$(basename "$dll")
    [ "$bn" = "nvngx-on-metalfx.dll" ] && continue
    sil_dx12_sync_module "$dll" "$sys32/$bn" ".iw8x-module" ||
      die "Could not synchronize $bn in IW8x's ARM64 prefix."
  done
  if [ -f "$iw8x_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" ]; then
    for bn in nvngx.dll _nvngx.dll; do
      sil_dx12_sync_module "$iw8x_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$sys32/$bn" ".iw8x-module" ||
        die "Could not synchronize $bn in IW8x's ARM64 prefix."
    done
  fi

  local reg_file="$pfx/drive_c/iw8x-crossarch-setup.reg"
  cat > "$reg_file" <<'REG'
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\Software\Microsoft\Wow64\amd64]
@="libcrossarchitecture.dll"

[HKEY_CURRENT_USER\Software\Wine\Mac Driver]
"AllowSetGamma"=dword:00000000
"CaptureDisplaysForFullscreen"="n"
"RetinaMode"="n"

[HKEY_CURRENT_USER\Software\Wine\DllOverrides]
"ci"="native"
"d3d10"="builtin"
"d3d11"="builtin"
"d3d12"="builtin"
"d3d12core"="builtin"
"dxgi"="builtin"
"nvapi64"="builtin"
"nvngx"="builtin"
"_nvngx"="builtin"
"ucrtbase"="builtin"

[HKEY_LOCAL_MACHINE\Software\Microsoft\Windows NT\CurrentVersion]
"CurrentBuild"="19045"
"CurrentBuildNumber"="19045"

[HKEY_LOCAL_MACHINE\Software\Microsoft\Windows\CurrentVersion\Policies\System]
"EnableLUA"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Control\GraphicsDrivers]
"HwSchMode"=dword:00000002
"TdrDelay"=dword:0000001e
"TdrDdiDelay"=dword:0000001e

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus]
"DisableHidraw"=dword:00000001
"Enable SDL"=dword:00000001
"Map Controllers"=dword:00000001

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/05c4]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/09cc]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0ba0]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0ce6]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0df2]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2006]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2007]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2008]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2009]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/200e]
"Hidraw"=dword:00000000
REG
  local wv2_args="${IW8X_WV2_ARGS:---no-sandbox --disable-gpu-sandbox --disable-direct-composition --use-gl=angle --use-angle=swiftshader --enable-unsafe-swiftshader}"
  local wv2_args_reg
  wv2_args_reg=$(printf '%s' "$wv2_args" | /usr/bin/sed 's/\\/\\\\/g; s/"/\\"/g')
  cat >> "$reg_file" <<REG

[HKEY_LOCAL_MACHINE\Software\Policies\Microsoft\Edge\WebView2\AdditionalBrowserArguments]
"*"="${wv2_args_reg}"
"IW8x.exe"="${wv2_args_reg}"

[HKEY_CURRENT_USER\Software\Policies\Microsoft\Edge\WebView2\AdditionalBrowserArguments]
"*"="${wv2_args_reg}"
"IW8x.exe"="${wv2_args_reg}"
REG
  local ca_reg_sig ca_reg_stamp="$pfx/.sil-iw8x-ca-reg-sig" ca_reg_rc=1 ca_reg_try
  if [ "$prefix_fresh" = 0 ] && declare -F sil_ca_prefix_needs_service_repair >/dev/null 2>&1 &&
     sil_ca_prefix_needs_service_repair "$pfx"; then
    step "Repairing IW8x Wine controller services (keeps saves and settings)"
    sil_ca_repair_prefix_services "$pfx" "$wine_bin" "$WINESERVER" "$home/logs/iw8x-crossarch-wineboot.log" "$ca_reg_stamp" ||
      die "Failed to repair IW8x Wine controller services (see logs/iw8x-crossarch-wineboot.log)."
  fi
  ca_reg_sig=$(sil_digest_files "$reg_file" "$iw8x_ca_engine/lib/wine/aarch64-unix/ntdll.so") ||
    die "Could not verify CrossArchitecture Wine setup files."
  if [ "$(cat "$ca_reg_stamp" 2>/dev/null || true)" != "$ca_reg_sig" ]; then
    for ca_reg_try in 1 2 3; do
      ca_reg_rc=0
      iw8x_start_wineserver "$home/logs/iw8x-crossarch-wineboot.log"
      WINEDEBUG="-all,+err" "$wine_bin" regedit "C:\\${reg_file##*/}" </dev/null >>"$home/logs/iw8x-crossarch-wineboot.log" 2>&1 || ca_reg_rc=$?
      [ "$ca_reg_rc" -eq 0 ] && break
      iw8x_stop_wineserver "$WINESERVER"
      sleep 1
    done
    if [ "$ca_reg_rc" -ne 0 ]; then
      rm -f "$reg_file"
      die "CrossArchitecture Wine registry setup failed (exit $ca_reg_rc). See logs/iw8x-crossarch-wineboot.log."
    fi
    printf '%s\n' "$ca_reg_sig" > "$ca_reg_stamp" || die "Could not save CrossArchitecture Wine setup status."
    iw8x_stop_wineserver "$WINESERVER"
  fi
  rm -f "$reg_file"
}

iw8x_sync_storage() {   # <prefix> [wine_bin]
  local pfx=$1 wbin=${2:-}
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0
  [ ! -L "$pfx/dosdevices" ] && mkdir -p "$pfx/dosdevices"
  if declare -F sil_ext_sync_prefix >/dev/null 2>&1; then
    sil_ext_home="$home"
    sil_ext_sync_prefix "$pfx" "$wbin" || true
  fi
  if declare -F sil_picker_folders >/dev/null 2>&1; then
    sil_picker_folders "$pfx"
  fi
  if [ -n "${IW8X_DIR:-}" ] && [ -d "$IW8X_DIR" ] && [ -d "$pfx/drive_c/users" ] && [ ! -L "$pfx/drive_c/users" ]; then
    local udir ubase ulow desk
    for udir in "$pfx/drive_c/users"/*; do
      [ -d "$udir" ] && [ ! -L "$udir" ] || continue
      ubase="${udir##*/}"
      ulow=$(printf '%s' "$ubase" | tr '[:upper:]' '[:lower:]')
      case "$ulow" in
        .*|public|default|"default user"|"all users") continue ;;
      esac
      desk="$udir/Desktop"
      if [ -d "$desk" ] && [ ! -L "$desk" ]; then
        if [ ! -e "$desk/Linked Game Folder" ] || [ -L "$desk/Linked Game Folder" ]; then
          ln -sfn "$IW8X_DIR" "$desk/Linked Game Folder"
        fi
      fi
    done
  fi
}

iw8x_has_webview2() {   # <prefix>
  local pfx=$1 app_root="" ver_dir="" has_dll=0 has_exe=0
  app_root="$pfx/drive_c/Program Files (x86)/Microsoft/EdgeWebView/Application"
  [ -d "$app_root" ] && [ ! -L "$app_root" ] || return 1
  for ver_dir in "$app_root"/*; do
    [ -d "$ver_dir" ] && [ ! -L "$ver_dir" ] || continue
    if [ -f "$ver_dir/EBWebView/x64/EmbeddedBrowserWebView.dll" ] &&
       [ -s "$ver_dir/EBWebView/x64/EmbeddedBrowserWebView.dll" ] &&
       [ ! -L "$ver_dir/EBWebView/x64/EmbeddedBrowserWebView.dll" ] &&
       [ -f "$ver_dir/msedgewebview2.exe" ] &&
       [ -s "$ver_dir/msedgewebview2.exe" ] &&
       [ ! -L "$ver_dir/msedgewebview2.exe" ]; then
      has_dll=1
      has_exe=1
      break
    fi
  done
  [ "$has_dll" = 1 ] && [ "$has_exe" = 1 ]
}

iw8x_webview2_reg_present() {   # <prefix>
  local sysreg="$1/system.reg"
  [ -f "$sysreg" ] && [ ! -L "$sysreg" ] || return 1
  LC_ALL=C awk '
    BEGIN { in_key = 0; found = 0 }
    /^\[/ {
      low = tolower($0)
      in_key = (index(low, "edgeupdate\\\\clients\\\\{f3017226-fe2a-4295-8bdf-00c3a9a7e4c5}") > 0)
      next
    }
    in_key && /^"pv"=/ { found = 1 }
    END { exit !found }
  ' "$sysreg" 2>/dev/null
}

iw8x_ensure_webview2() {   # <prefix> <log_file>
  local pfx=$1 log_file=$2
  if iw8x_has_webview2 "$pfx"; then
    return 0
  fi

  local installer_src=""
  if [ -n "${SIL_IW8X_WEBVIEW2_INSTALLER:-}" ]; then
    [ -f "$SIL_IW8X_WEBVIEW2_INSTALLER" ] && [ ! -L "$SIL_IW8X_WEBVIEW2_INSTALLER" ] && [ -s "$SIL_IW8X_WEBVIEW2_INSTALLER" ] ||
      die "WebView2 installer override is invalid: $SIL_IW8X_WEBVIEW2_INSTALLER"
    installer_src="$SIL_IW8X_WEBVIEW2_INSTALLER"
  else
    mkdir -p "$iw8x_wv2_dir" || die "Could not create WebView2 cache directory."
    if [ ! -f "$iw8x_wv2_cache" ] || [ ! -s "$iw8x_wv2_cache" ]; then
      step "Downloading Microsoft Edge WebView2 Runtime (one-time)…"
      local wv2_part="$iw8x_wv2_cache.part.$$"
      rm -f "$wv2_part"
      if declare -F sil_curl_progress >/dev/null 2>&1; then
        sil_curl_progress "Downloading Microsoft Edge WebView2 Runtime" 295 "$wv2_part" \
          --proto '=https' --proto-redir '=https' -fsSL --retry 3 "$iw8x_wv2_url" || {
          rm -f "$wv2_part"
          die "Failed to download Microsoft Edge WebView2 Runtime."
        }
      else
        /usr/bin/curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 \
          -o "$wv2_part" "$iw8x_wv2_url" || {
          rm -f "$wv2_part"
          die "Failed to download Microsoft Edge WebView2 Runtime."
        }
      fi
      if [ ! -s "$wv2_part" ] || [ "$(head -c 2 "$wv2_part" 2>/dev/null || true)" != "MZ" ]; then
        rm -f "$wv2_part"
        die "Downloaded Microsoft Edge WebView2 installer is invalid or truncated."
      fi
      mv -f "$wv2_part" "$iw8x_wv2_cache" || { rm -f "$wv2_part"; die "Could not cache WebView2 installer."; }
    fi
    installer_src="$iw8x_wv2_cache"
  fi

  local dl_dir="$pfx/drive_c/users/Public/Downloads"
  mkdir -p "$dl_dir" || die "Could not create prefix staging directory."
  iw8x_staged_wv2="$dl_dir/wv2-setup.exe"
  rm -f "$iw8x_staged_wv2"
  cp -f "$installer_src" "$iw8x_staged_wv2" || die "Could not stage WebView2 installer."

  step "Installing Microsoft Edge WebView2 Runtime…"
  iw8x_stop_wineserver "$WINESERVER"
  iw8x_start_wineserver "$log_file"
  WINEDEBUG="-all,+err" "$wine_bin" 'C:\users\Public\Downloads\wv2-setup.exe' /silent /install \
    </dev/null >> "$log_file" 2>&1 &
  iw8x_wv2_pid=$!

  local poll_sec="${SIL_IW8X_WV2_POLL_SEC:-2}"
  local max_wait="${SIL_IW8X_WV2_TIMEOUT_SEC:-600}"
  local settle_ticks=0 elapsed=0
  if [ "${SIL_TEST_MODE:-0}" = "1" ]; then
    poll_sec="${SIL_IW8X_WV2_POLL_SEC:-0.05}"
    max_wait="${SIL_IW8X_WV2_TIMEOUT_SEC:-10}"
  fi
  local started=$SECONDS
  while :; do
    sleep "$poll_sec"
    if iw8x_has_webview2 "$pfx"; then
      if iw8x_webview2_reg_present "$pfx"; then
        break
      fi
      settle_ticks=$((settle_ticks + 1))
      if [ "$settle_ticks" -ge 2 ]; then
        break
      fi
    else
      settle_ticks=0
    fi
    elapsed=$((SECONDS - started))
    if [ "$elapsed" -ge "$max_wait" ]; then
      break
    fi
  done

  # Terminate lingering MicrosoftEdgeUpdate.exe /ping helper cleanly.
  if [ -n "${iw8x_wv2_pid:-}" ] && kill -0 "$iw8x_wv2_pid" 2>/dev/null; then
    kill -TERM "$iw8x_wv2_pid" 2>/dev/null || true
  fi
  iw8x_stop_wineserver "$WINESERVER"
  if [ -n "${iw8x_wv2_pid:-}" ]; then
    wait "$iw8x_wv2_pid" 2>/dev/null || true
    iw8x_wv2_pid=""
  fi
  rm -f "$iw8x_staged_wv2" 2>/dev/null || true
  iw8x_staged_wv2=""

  if ! iw8x_has_webview2 "$pfx"; then
    die "Microsoft Edge WebView2 Runtime installation did not complete. See logs/$(basename "$log_file")."
  fi
}

iw8x_pid_belongs_to_prefix() {   # <pid> <pfx> <pfx_real> <default_home> <cmd>
  local pid=$1 pfx=$2 pfx_real=$3 default_home=$4 cmd=$5
  local env_line="" cwd=""
  env_line=$(/bin/ps eww -p "$pid" -o command= 2>/dev/null || true)
  case " $env_line " in
    *" WINEPREFIX=$pfx "*|*" WINEPREFIX=$pfx_real "*) return 0 ;;
    *" WINEPREFIX="*) return 1 ;;
  esac
  cwd=$(/usr/sbin/lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | awk '/^n/ && !seen { print substr($0, 2); seen=1 }' || true)
  case "$cwd/" in
    "$pfx_real/"*) return 0 ;;
  esac
  if [ "$default_home" = 1 ]; then
    if printf '%s' "$cmd" | grep -iqE '(^|[[:space:]"])(C:\\Program Files\\IW8x\\IW8x|[A-Za-z]:\\[^"]*game_dx12_ship_replay|game_dx12_ship_replay|C:\\iw8x-game\\ModernWarfare)\.exe([[:space:]"]|$)'; then
      return 0
    fi
  fi
  return 1
}

iw8x_game_pids() {   # <prefix>
  local pfx=${1:-} pfx_real="" default_home=0
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0
  iw8x_is_default_home && default_home=1
  pfx_real=$(cd -P -- "$pfx" 2>/dev/null && pwd -P) || pfx_real="$pfx"
  pfx_real=${pfx_real%/}
  local pid cmd
  while IFS= read -r pid; do
    [ -n "$pid" ] && [ "$pid" != "$$" ] || continue
    cmd=$(/bin/ps -p "$pid" -o command= 2>/dev/null || true)
    [ -n "$cmd" ] || continue
    if iw8x_pid_belongs_to_prefix "$pid" "$pfx" "$pfx_real" "$default_home" "$cmd"; then
      printf '%s\n' "$pid"
    fi
  done < <(/bin/ps -axo pid=,command= 2>/dev/null | LC_ALL=C awk '
    {
      pid = $1
      low = tolower($0)
      if (low ~ /awk|iw8x\.sh/) next
      if (low ~ /(^|[[:space:]"\\\/])(game_dx12_ship_replay|modernwarfare)\.exe([[:space:]"]|$)/) {
        print pid
      }
    }' || true)
}

iw8x_active_pids() {   # <prefix>
  local pfx=${1:-} pfx_real="" default_home=0
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0
  iw8x_is_default_home && default_home=1
  pfx_real=$(cd -P -- "$pfx" 2>/dev/null && pwd -P) || pfx_real="$pfx"
  pfx_real=${pfx_real%/}
  local pid cmd
  while IFS= read -r pid; do
    [ -n "$pid" ] && [ "$pid" != "$$" ] || continue
    cmd=$(/bin/ps -p "$pid" -o command= 2>/dev/null || true)
    [ -n "$cmd" ] || continue
    if iw8x_pid_belongs_to_prefix "$pid" "$pfx" "$pfx_real" "$default_home" "$cmd"; then
      printf '%s\n' "$pid"
    fi
  done < <(/bin/ps -axo pid=,command= 2>/dev/null | LC_ALL=C awk '
    {
      pid = $1
      low = tolower($0)
      if (low ~ /awk|iw8x\.sh/) next
      if (low ~ /(^|[[:space:]"\\\/])(iw8x|game_dx12_ship_replay|modernwarfare|msiexec)\.exe([[:space:]"]|$)/) {
        print pid
      }
    }' || true)
}

iw8x_launcher_pids() {   # <prefix>
  local pfx=${1:-} pfx_real="" default_home=0
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0
  iw8x_is_default_home && default_home=1
  pfx_real=$(cd -P -- "$pfx" 2>/dev/null && pwd -P) || pfx_real="$pfx"
  pfx_real=${pfx_real%/}
  local pid cmd
  while IFS= read -r pid; do
    [ -n "$pid" ] && [ "$pid" != "$$" ] || continue
    cmd=$(/bin/ps -p "$pid" -o command= 2>/dev/null || true)
    [ -n "$cmd" ] || continue
    if iw8x_pid_belongs_to_prefix "$pid" "$pfx" "$pfx_real" "$default_home" "$cmd"; then
      printf '%s\n' "$pid"
    fi
  done < <(/bin/ps -axo pid=,command= 2>/dev/null | LC_ALL=C awk '
    {
      pid = $1
      low = tolower($0)
      if (low ~ /awk|iw8x\.sh/) next
      if (low ~ /(^|[[:space:]"\\\/])iw8x\.exe([[:space:]"]|$)/) {
        print pid
      }
    }' || true)
}

iw8x_focus_handoff() {   # <hide|restore> <launcher_pid> [game_pid] [game_log]
  [ "${SIL_TEST_MODE:-0}" = "1" ] && return 0
  local action=$1 lpid=${2:-0} gpid=${3:-0} glog=${4:-}
  [ -x /usr/bin/osascript ] || return 0
  /usr/bin/osascript -l JavaScript - "$action" "$lpid" "$gpid" "$glog" >/dev/null 2>&1 <<'JXA' || true
ObjC.import("AppKit");
ObjC.import("CoreGraphics");
ObjC.import("Foundation");
function run(argv) {
  var action = String(argv[0] || "");
  var lpid = parseInt(argv[1] || "0", 10);
  var gpid = parseInt(argv[2] || "0", 10);
  var glog = String(argv[3] || "");
  var ws = $.NSWorkspace.sharedWorkspace;
  var fm = $.NSFileManager.defaultManager;
  if (action === "restore") {
    if (lpid > 0) {
      var lapp = $.NSRunningApplication.runningApplicationWithProcessIdentifier(lpid);
      if (lapp && !lapp.isNil()) lapp.unhide;
    }
    return;
  }
  function hideLauncherAndFocusGame() {
    var front = ws.frontmostApplication;
    var fpid = (front && !front.isNil()) ? front.processIdentifier : 0;
    var fname = (front && !front.isNil() && front.localizedName) ? ObjC.unwrap(front.localizedName).toLowerCase() : "";
    if (lpid > 0) {
      var lapp2 = $.NSRunningApplication.runningApplicationWithProcessIdentifier(lpid);
      if (lapp2 && !lapp2.isNil()) lapp2.hide;
    }
    if (fpid === 0 || fpid === lpid || fpid === gpid || fname === "wine" || fname.indexOf("siliconium") !== -1) {
      var gapp2 = $.NSRunningApplication.runningApplicationWithProcessIdentifier(gpid);
      if (gapp2 && !gapp2.isNil()) {
        gapp2.activateWithOptions(3);
      }
    }
  }
  if (action === "hide" && gpid > 0) {
    // Wait up to 180s for the game's >=640x480 window before handing off focus
    // so IW8x stays visible during early auth and hides cleanly once the game opens.
    var startEpoch = (new Date().getTime() / 1000.0) - 5.0;
    var ready = false;
    for (var tick = 0; tick < 360; tick++) {
      var gapp = $.NSRunningApplication.runningApplicationWithProcessIdentifier(gpid);
      if (!gapp || gapp.isNil() || gapp.terminated) return;
      var raw = $.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly, $.kCGNullWindowID);
      var wins = raw ? (ObjC.deepUnwrap(ObjC.castRefToObject(raw)) || []) : [];
      for (var i = 0; i < wins.length; i++) {
        var w = wins[i];
        if (w.kCGWindowOwnerPID === gpid && w.kCGWindowBounds) {
          if (w.kCGWindowBounds.Width >= 640 && w.kCGWindowBounds.Height >= 480) {
            ready = true;
            break;
          }
        }
      }
      if (ready) break;
      $.NSThread.sleepForTimeInterval(0.5);
    }
    if (!ready) return;
    hideLauncherAndFocusGame();
    // Keep watching IW8x.log until group=MainMenu appears (cold shader compile can
    // take 2-3 minutes), then focus the game once more if Wine/Siliconium is frontmost.
    if (glog.length > 0) {
      for (var mtick = 0; mtick < 360; mtick++) {
        $.NSThread.sleepForTimeInterval(1.0);
        var gapp3 = $.NSRunningApplication.runningApplicationWithProcessIdentifier(gpid);
        if (!gapp3 || gapp3.isNil() || gapp3.terminated) return;
        var attrs = fm.attributesOfItemAtPathError(glog, null);
        if (!attrs || attrs.isNil()) continue;
        var mdate = attrs.objectForKey($.NSFileModificationDate);
        if (!mdate || mdate.isNil() || mdate.timeIntervalSince1970 < startEpoch) continue;
        var nsText = $.NSString.stringWithContentsOfFileEncodingError(glog, $.NSUTF8StringEncoding, null);
        if (nsText && !nsText.isNil()) {
          var txt = ObjC.unwrap(nsText);
          if (txt.indexOf("group=MainMenu") !== -1) {
            hideLauncherAndFocusGame();
            return;
          }
        }
      }
    }
  }
}
JXA
}

iw8x_on_game_start() {   # [prefix]
  local pfx="${1:-$iw8x_ca_prefix}" gpid="" lpid="" gdir="" glog=""
  if [ "${IW8X_DISPLAY_MODE:-${DISPLAY_MODE:-1}}" != 0 ] &&
     [ -x "${dm_bin:-}" ] && [ "${target_res:-none}" != "none" ]; then
    sil_dx12_display_hold "$dm_bin" "$cfg_w" "$cfg_h" "$home/logs/displaymode.log" "IW8x" $$ wh
  fi
  sil_dx12_gamemode on "${gpctl:-}"
  local guard_exe="$kit/payload/mw19/mw19-settings-guard.exe"
  if [ "${IW8X_PERF_TUNE:-1}" != 0 ] && [ -s "$guard_exe" ] && [ -x "${wine_bin:-}" ] && [ -n "${WINEPREFIX:-}" ]; then
    WINEDEBUG=-all MTL_HUD_ENABLED=0 MTL_HUD_LOG_ENABLED=0 \
      "$wine_bin" "$guard_exe" iw8x </dev/null >> "${iw8x_log:-/dev/null}" 2>&1 &
    iw8x_guard_pid=$!
  fi
  if [ "${SIL_TEST_MODE:-0}" != "1" ]; then
    gpid=$(iw8x_game_pids "$pfx" | head -n 1)
    lpid=$(iw8x_launcher_pids "$pfx" | head -n 1)
    iw8x_hidden_launcher_pid="$lpid"
    gdir=$(iw8x_detect_installed_game_path 2>/dev/null || true)
    [ -n "$gdir" ] && glog="$gdir/IW8x.log"
    if [ -n "$gpid" ]; then
      iw8x_focus_handoff hide "${lpid:-0}" "$gpid" "$glog" &
      iw8x_focus_pid=$!
    fi
  fi
}

iw8x_on_game_stop() {
  if [ -n "${iw8x_focus_pid:-}" ] && kill -0 "$iw8x_focus_pid" 2>/dev/null; then
    kill -TERM "$iw8x_focus_pid" 2>/dev/null || true
    wait "$iw8x_focus_pid" 2>/dev/null || true
  fi
  iw8x_focus_pid=""
  if [ -n "${iw8x_hidden_launcher_pid:-}" ] && kill -0 "$iw8x_hidden_launcher_pid" 2>/dev/null; then
    iw8x_focus_handoff restore "$iw8x_hidden_launcher_pid" 0
  fi
  iw8x_hidden_launcher_pid=""
  if [ -n "${iw8x_guard_pid:-}" ] && kill -0 "$iw8x_guard_pid" 2>/dev/null; then
    kill -TERM "$iw8x_guard_pid" 2>/dev/null || true
    wait "$iw8x_guard_pid" 2>/dev/null || true
  fi
  iw8x_guard_pid=""
  sil_dx12_display_restore "${dm_bin:-}" "${gpctl:-}" "$home" "$kit" "${dm_pid:-}" "${dm_switched:-0}"
  dm_pid=""
  dm_switched=0
}

iw8x_wait_for_game() {   # <wine_pid> <prefix>
  local pid=$1 pfx=${2:-$iw8x_ca_prefix} rc=0
  local launcher_alive=1 settled=0 game_active=0
  local settle_delay="0.5" poll_delay="1"
  if [ "${SIL_TEST_MODE:-0}" = "1" ]; then
    settle_delay="0.05"
    poll_delay="0.05"
  fi
  while :; do
    if [ "$launcher_alive" = 1 ] && ! kill -0 "$pid" 2>/dev/null; then
      wait "$pid" || rc=$?
      launcher_alive=0
      sleep "$settle_delay"
      settled=1
    fi
    if [ -n "$(iw8x_game_pids "$pfx")" ]; then
      if [ "$game_active" = 0 ]; then
        game_active=1
        iw8x_on_game_start "$pfx"
      fi
    else
      if [ "$game_active" = 1 ]; then
        game_active=0
        iw8x_on_game_stop
      fi
    fi
    if [ "$launcher_alive" = 0 ] && [ "$settled" = 1 ]; then
      [ -n "$(iw8x_active_pids "$pfx")" ] || break
    fi
    sleep "$poll_delay"
  done
  if [ "$game_active" = 1 ]; then
    game_active=0
    iw8x_on_game_stop
  fi
  return "$rc"
}

iw8x_clear_locks() {   # <game_dir>
  local dir=${1:-} name marker
  [ -n "$dir" ] && [ ! -L "$dir" ] && [ -d "$dir" ] || return 0
  for name in __ModernWarfare __game_dx12_ship_replay; do
    marker="$dir/$name"
    [ ! -L "$marker" ] && [ -f "$marker" ] &&
      [ "$(/usr/bin/stat -f '%z' "$marker" 2>/dev/null || true)" = "4" ] || continue
    rm -f -- "$marker" 2>/dev/null || true
  done
}

iw8x_tune_seta_profiles() {
  /usr/bin/python3 -I - "$@" <<'PY'
import hashlib
import os
import stat
import sys
from fnmatch import fnmatchcase

(prefix, stamp, signature, tune, borderless, scale, workers,
 size, hz, ingame_fps, render, texture, shadow, aa) = sys.argv[1:]
tune = tune != "0"
index = stamp + ".profiles"

# Mandatory stability & cutscene guards enforced on EVERY launch for IW8x build 1.20.4.7623265.
guards = {
    "r_allowHDR": "0",
    "r_tessellation": "0_Off",
    "r_dxrEnabledMenuOption": "0",
    "r_vrsEnabled": "0",
    "r_ssrMode": "Off",
    "com_cinematicGPUDecoding": "0",
    "cl_framerate_limit_enabled": "1",
    "cl_menu_framerate_limit": "60",
    "cl_out_of_focus_framerate_limit": "5",
}

# Hardware-adaptive first-run defaults (written on fresh/signature-managed profile,
# preserving player edits afterwards).
defaults = {
    "r_mode": size,
    "r_refreshRate": f"{hz}.000",
    "r_vsync": "0",
    "cl_ingame_framerate_limit": ingame_fps,
    "r_sceneResolutionMultiplier": render,
    "r_sceneResolutionMultiplierTarget": render,
    "r_shadowTileResolution": shadow,
    "r_picmip": texture,
    "r_picmip_bump": texture,
    "r_picmip_spec": texture,
    "r_texFilter": "TEXTURE_FILTER_ANISO16X",
    "r_postAA": aa,
    "cg_autoSkipSplashScreen": "1",
    "cg_viewedSplashScreen": "1",
    "intro": "0",
    "com_hasHardwareSurveyRun": "1",
    "com_recommendedSet": "1",
    "com_targetWidescreenHorzFov": "95",
}
if borderless != "0":
    defaults["r_fullscreen"] = "Fullscreen borderless window"
    defaults["r_fullscreenPreference"] = "2"

def regular_or_missing(folder, name):
    try:
        return stat.S_ISREG(os.stat(name, dir_fd=folder, follow_symlinks=False).st_mode)
    except FileNotFoundError:
        return True

def read_file(folder, name):
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=folder)
    except FileNotFoundError:
        return ""
    with os.fdopen(fd, encoding="utf-8", errors="surrogateescape", newline="") as f:
        return f.read()

def save_file(folder, name, old, new):
    if old == new:
        return
    tmp = ".sil-iw8x-%d.tmp" % os.getpid()
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=folder)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(new.encode("utf-8", "surrogateescape") if isinstance(new, str) else new)
        os.replace(tmp, name, src_dir_fd=folder, dst_dir_fd=folder)
    except Exception:
        os.unlink(tmp, dir_fd=folder)
        raise

def update_lines(folder, name, old, lines):
    newline = "\r\n" if "\r\n" in old else "\n"
    if lines == old.splitlines():
        return old
    new = newline.join(lines) + newline
    save_file(folder, name, old, new)
    return new

def apply(folder, files):
    safe_stamp = regular_or_missing(folder, stamp) and regular_or_missing(folder, index)
    previous = read_file(folder, stamp) if safe_stamp else ""
    tracked = read_file(folder, index) if safe_stamp else ""
    reset = tune and safe_stamp and previous.strip() != signature
    known = set(tracked.splitlines())
    user_graphics = set()
    if regular_or_missing(folder, ".sil-iw8-user-graphics"):
        user_graphics = set(read_file(folder, ".sil-iw8-user-graphics").splitlines())

    profiles = {f for f in files if fnmatchcase(f, "config-*.cfg")}
    if tune or "config.cfg" in files:
        profiles.add("config.cfg")
    profiles = {f for f in profiles if regular_or_missing(folder, f)}

    # Enforce adv_options.ini VRAM scale, worker count, and cloud sync off on every launch,
    # deduplicating repeated blocks written by the game on first boot.
    ini = "adv_options.ini"
    if tune and regular_or_missing(folder, ini):
        old_ini = read_file(folder, ini)
        options = {
            "version": "1",
            "VideoMemoryScale": scale,
            "RendererWorkerCount": workers,
            "ConfigCloudStorageEnabled": "0",
        }
        out_ini = []
        seen_ini = set()
        seen_header = False
        for line in old_ini.splitlines():
            stripped = line.strip()
            if stripped == "// generated by Infinity Ward":
                if seen_header:
                    continue
                seen_header = True
                out_ini.append(line)
                continue
            key = line.partition("=")[0].strip()
            if key in options:
                if key in seen_ini:
                    continue
                seen_ini.add(key)
                out_ini.append(f"{key} = {options[key]}")
            else:
                out_ini.append(line)
        if not out_ini:
            out_ini = ["// generated by Infinity Ward"]
        for k, v in options.items():
            if k not in seen_ini:
                out_ini.append(f"{k} = {v}")
        update_lines(folder, ini, old_ini, out_ini)

    indexed = set()
    for name in sorted(profiles):
        old = read_file(folder, name)
        old_digest = hashlib.sha256(old.encode("utf-8", "surrogateescape")).hexdigest() if old else ""
        user_edited = bool(old_digest) and f"{old_digest} {name}" in user_graphics
        fresh = (not user_edited) and (reset or (tune and (not old.strip() or (bool(known) and name not in known))))
        values = {**defaults, **guards} if tune else guards

        out_lines = []
        seen = set()
        seen_header = False
        for line in old.splitlines():
            stripped = line.strip()
            if stripped.startswith("setcl "):
                # Strip legacy MW19 1.38+ hashed setcl lines ignored by IW8x 1.20.4.
                continue
            if stripped == "// generated by Infinity Ward, do not modify":
                if seen_header:
                    continue
                seen_header = True
                out_lines.append(line)
                continue
            parts = line.split(None, 2)
            if len(parts) != 3 or parts[0] != "seta":
                out_lines.append(line)
                continue
            key, value = parts[1], parts[2]
            if key in seen and key in values:
                continue
            seen.add(key)
            force_fullscreen = (borderless != "0" and key == "r_fullscreen" and
                                value in ('"Fullscreen"', '"Fullscreen Borderless"'))
            if force_fullscreen:
                out_lines.append(f'seta {key} "{defaults[key]}"')
            elif key in values and (fresh or key in guards):
                out_lines.append(f'seta {key} "{values[key]}"')
            else:
                out_lines.append(line)
        if not out_lines and tune:
            out_lines = ["// generated by Infinity Ward, do not modify"]
        for k, v in values.items():
            if k not in seen and (tune or k in guards):
                out_lines.append(f'seta {k} "{v}"')
        update_lines(folder, name, old, out_lines)
        indexed.add(name)

    if tune and safe_stamp and profiles:
        save_file(folder, index, tracked, "\n".join(sorted(indexed)) + "\n")
        if indexed & profiles:
            save_file(folder, stamp, previous, signature + "\n")

levels = ("drive_c", "users", "*", "Documents", "Call of Duty Modern Warfare", "players")
for path, dirs, files, folder in os.fwalk(prefix, follow_symlinks=False):
    relative = os.path.relpath(path, prefix)
    depth = 0 if relative == "." else len(relative.split(os.sep))
    if depth < len(levels):
        dirs[:] = [d for d in dirs if fnmatchcase(d, levels[depth])]
        if depth == 2:
            dirs[:] = [d for d in dirs if not d.startswith(".") and
                       d.casefold() not in ("public", "default", "all users", "default user")]
    else:
        dirs.clear()
        apply(folder, files)
PY
}

iw8x_tune_prefix() {   # <prefix> <stamp_name>
  local pfx=$1 stamp_name=$2
  local ram_gb cpu_brand gpu_weight gpu_score hw_detected cur_w=1920 cur_h=1080 cur_hz=60 hw_sig
  local sil_plan_w="" sil_plan_h="" sil_plan_hz="" sil_plan_kind="" plan_rc=0
  local res_pattern='^[[:blank:]]*([1-9][0-9]{0,4})[[:blank:]]*([[:blank:]xX]|×)[[:blank:]]*([1-9][0-9]{0,4})[[:blank:]]*$'
  local raw_drawables="" cfg_hz=60 ingame_fps=120
  sil_dx12_detect_hw 650 strict

  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  sil_dx12_display_clear_stale "$dm_bin" "$home" "$kit" always
  sil_dx12_display_current "$dm_bin"
  cfg_hz="$cur_hz"

  target_res="" cfg_w="$cur_w" cfg_h="$cur_h"
  if [[ ${IW8X_RES:-} =~ $res_pattern ]] && [ "${BASH_REMATCH[1]}" -le 32767 ] && [ "${BASH_REMATCH[3]}" -le 32767 ]; then
    cfg_w="${BASH_REMATCH[1]}"; cfg_h="${BASH_REMATCH[3]}"
    target_res="$cfg_w $cfg_h"
  elif [ "${IW8X_RES:-}" = "none" ] || [ "${IW8X_DISPLAY_MODE:-${DISPLAY_MODE:-1}}" = 0 ]; then
    target_res="none"
  else
    if [ "$gpu_tier" -lt 2 ] && [ "$cur_w" -gt 1920 ]; then
      cfg_w=1920; cfg_h=1080
    elif [ "$gpu_tier" -lt 4 ] && [ "$cur_w" -gt 2560 ]; then
      cfg_w=2560; cfg_h=1440
    elif [ "$cur_w" -gt 3840 ]; then
      cfg_w=3840; cfg_h=2160
    fi
    target_res="$cfg_w $cfg_h"
  fi

  if [ "$target_res" != "none" ] && [ -x "$dm_bin" ]; then
    plan_rc=0
    sil_dx12_display_plan "$dm_bin" "$cfg_w" "$cfg_h" "$home/logs/displaymode.log" "IW8x" "$cur_w" "$cur_h" || plan_rc=$?
    if [ "$plan_rc" -eq 2 ]; then
      target_res="none"
      cfg_w="$cur_w"; cfg_h="$cur_h"
    elif [ "$plan_rc" -eq 0 ]; then
      case "${sil_plan_w:-}" in [1-9]*) cfg_w="$sil_plan_w" ;; esac
      case "${sil_plan_h:-}" in [1-9]*) cfg_h="$sil_plan_h" ;; esac
      case "${sil_plan_hz:-}" in [1-9]*[!0-9]*) ;; [1-9]*) cfg_hz="$sil_plan_hz" ;; esac
      target_res="$cfg_w $cfg_h"
    fi
  fi
  case "$cfg_hz" in ''|*[!0-9]*|0) cfg_hz=60 ;; esac

  case "${IW8X_INGAME_FPS:-}" in
    ''|*[!0-9]*) ingame_fps=120 ;;
    *)
      if [ "$IW8X_INGAME_FPS" -ge 30 ] && [ "$IW8X_INGAME_FPS" -le 500 ]; then
        ingame_fps="$IW8X_INGAME_FPS"
      else
        ingame_fps=120
      fi
      ;;
  esac

  if [ "$pcores" -ge 12 ]; then workers=8
  elif [ "$pcores" -ge 8 ] && [ "$mem_gb" -le 20 ]; then workers=5
  elif [ "$pcores" -ge 8 ]; then workers=6
  elif [ "$pcores" -ge 6 ]; then workers=4
  elif [ "$pcores" -ge 4 ]; then workers=3
  else workers=2; fi
  [ -n "${IW8X_WORKERS:-}" ] && workers="$IW8X_WORKERS"

  if [ "$mem_gb" -le 12 ]; then
    vram_scale="0.50"; tex_res="3"; shadow_res="Low"; render_res="80"; aa_mode="SMAA 1x"
  elif [ "$mem_gb" -le 16 ]; then
    vram_scale="0.50"; tex_res="1"; shadow_res="Low"; render_res="85"; aa_mode="SMAA 1x"
  elif [ "$mem_gb" -le 20 ]; then
    vram_scale="0.55"; tex_res="1"; shadow_res="Low"; render_res="90"; aa_mode="SMAA 1x"
  elif [ "$mem_gb" -le 36 ]; then
    vram_scale="0.75"; render_res="100"; aa_mode="SMAA T2x"
    if [ "$mem_gb" -ge 32 ] && [ "$gpu_tier" -ge 2 ]; then
      tex_res="0"; shadow_res="High"
    elif [ "$gpu_tier" -ge 2 ]; then
      tex_res="1"; shadow_res="Normal"
    else
      tex_res="1"; shadow_res="Low"
    fi
  else
    vram_scale="0.85"; tex_res="0"; shadow_res="High"; render_res="100"; aa_mode="SMAA T2x"
  fi
  [ -n "${IW8X_VRAM_SCALE:-}" ] && vram_scale="$IW8X_VRAM_SCALE"

  hw_sig="iw8x-v2-seta:M${chip_gen}:${mem_gb}g:${gpu_cores}g:t${gpu_tier}:${pcores}p:w${workers}:${tex_res}:${shadow_res}:${render_res}:${vram_scale}"
  if [ "$mem_gb" -ge 16 ]; then
    iw8x_drawables=3
  else
    iw8x_drawables=2
  fi
  raw_drawables="${IW8X_CA_DRAWABLES:-${IW8X_MAX_DRAWABLES:-}}"
  case "$raw_drawables" in
    2|3) iw8x_drawables="$raw_drawables" ;;
  esac

  iw8x_tune_seta_profiles "$pfx" "$stamp_name" "$hw_sig" \
    "${IW8X_PERF_TUNE:-1}" "${IW8X_BORDERLESS:-1}" "$vram_scale" "$workers" \
    "${cfg_w}x${cfg_h}" "$cfg_hz" "$ingame_fps" "$render_res" "$tex_res" "$shadow_res" "$aa_mode" ||
    die "Could not safely update the IW8x settings in the Wine prefix."
}

iw8x_crossarch_metal() {
  # IW8 1.20.4 (game_dx12_ship_replay.exe) pixel-clean D3DMetal defaults:
  # - Full all-stage D3DM_BOUNDS_CHECK=1 (VS=1 FS=1 HS=1 DS=1 GS=1 CS=1;
  #   IW8X_STAGE_BC defaults to 0): prevents IW8 1.20 MP (e.g. Hackney Yard)
  #   VS out-of-bounds exploded sky polygons and FS black flickering walls/cars
  #   seen when Graphics bounds checking is stripped via sbm=0x100.
  # - Apple7 (M1 family, gen <= 1) uses nan=0,0 + pi=0 with gotg.exe
  #   fragment-NaN flush (matching iw8mod.sh 1.44 and the clean M1 baseline,
  #   cutting Metal RAM & AGX variant footprint), while Apple8+ (M2+) keeps
  #   nan=1,1 + pi=1 for M2+ NaN/Inf speckle & Z-invariance protection.
  # - Keep D3DM_FORCE_RTZ_TEXWRITE, D3DM_SUPPORT_RGB32_TYPED_BUFFERS, and
  #   SIL_IR_COHERENT_MASK unset by default (opt-in via IW8X_*).
  local mtl4_default=0 bc_default=1 nan_default=0 precise=0 fnf_default=1 gen="${chip_gen:-1}"
  [[ "$gen" =~ ^[0-9]+$ ]] || gen=1
  if [ "$gen" -ge 2 ]; then
    nan_default=1
    precise=1
  fi
  local fast_ir="${IW8X_D3DM_FAST_IR:-${IW8X_FAST_IR:-0}}"
  local raw_mtl4="${IW8X_D3DM_MTL4:-}" raw_rtz="${IW8X_D3DM_FORCE_RTZ_TEXWRITE:-}" raw_rgb32="${IW8X_D3DM_RGB32_TYPED_BUFFERS:-}"
  local raw_stage_bc="" raw_coh="" raw_rm="" raw_vram_mb=""
  if [ "$fast_ir" != 0 ]; then
    bc_default=0
    nan_default=0
    precise=0
    fnf_default=0
  fi
  case "$raw_mtl4" in
    0|1) export D3DM_MTL4="$raw_mtl4" ;;
    *)   export D3DM_MTL4="$mtl4_default" ;;
  esac
  export D3DM_BOUNDS_CHECK="${IW8X_D3DM_BOUNDS_CHECK:-$bc_default}"
  export D3DM_SAMPLE_NAN_TO_ZERO="${IW8X_D3DM_SAMPLE_NAN_TO_ZERO:-$nan_default}"
  export D3DM_FLUSH_POS_INF_TO_NAN="${IW8X_D3DM_FLUSH_POS_INF_TO_NAN:-$nan_default}"
  export D3DM_POSITION_INVARIANCE="${IW8X_D3DM_POSITION_INVARIANCE:-$precise}"
  case "$raw_rtz" in
    0|1) export D3DM_FORCE_RTZ_TEXWRITE="$raw_rtz" ;;
    *)   unset D3DM_FORCE_RTZ_TEXWRITE ;;
  esac
  case "$raw_rgb32" in
    0|1) export D3DM_SUPPORT_RGB32_TYPED_BUFFERS="$raw_rgb32" ;;
    *)   unset D3DM_SUPPORT_RGB32_TYPED_BUFFERS ;;
  esac
  flush_frag_nan="${IW8X_FLUSH_FRAG_NAN:-$fnf_default}"
  if [ -n "${IW8X_D3DM_EXE_OVERRIDE:-}" ]; then
    export D3DM_EXE_OVERRIDE="$IW8X_D3DM_EXE_OVERRIDE"
  elif [ "$flush_frag_nan" != 0 ]; then
    export D3DM_EXE_OVERRIDE="gotg.exe"
  else
    export D3DM_EXE_OVERRIDE="IW8x-Siliconium-CA"
  fi
  unset AIR_DISCARD_FRAGMENT_NORETURN METALFE_EARLY_REASSOCIATE LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF

  iw8x_eff_stage_bc=0
  iw8x_eff_rm=""
  iw8x_eff_vram_cap=""
  iw8x_eff_cap_fix=0
  iw8x_eff_eft_w3d=0
  local m4_opt_dylib="$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
  if [ -f "$m4_opt_dylib" ]; then
    local raw_cap_fix="${IW8X_CAP_FIX:-${SIL_CAP_FIX:-1}}" raw_eft_w3d="" ir_root="${iw8x_ca_engine:-}"
    case "$raw_cap_fix" in
      0|off|OFF|disabled|DISABLED) iw8x_eff_cap_fix=0 ;;
      *)                           iw8x_eff_cap_fix=1 ;;
    esac
    export SIL_CAP_FIX="$iw8x_eff_cap_fix"
    if { [ -z "$ir_root" ] || [ ! -e "$ir_root/lib/external/D3DMetal.framework" ]; } &&
       [ -e "$iw8x_gptk4_dir/D3DMetal.framework" ]; then
      ir_root="$iw8x_gptk4_dir"
    fi
    if declare -F sil_dx12_ir_converter_uuid_matches >/dev/null 2>&1 &&
       sil_dx12_ir_converter_uuid_matches "$ir_root"; then
      raw_eft_w3d="${IW8X_EFT_W3D_FIX:-${SIL_EFT_W3D_FIX:-1}}"
      case "$raw_eft_w3d" in
        0|off|OFF|disabled|DISABLED) iw8x_eff_eft_w3d=0 ;;
        *)                           iw8x_eff_eft_w3d=1 ;;
      esac
      export SIL_EFT_W3D_FIX="$iw8x_eff_eft_w3d"
    else
      export SIL_EFT_W3D_FIX=0
    fi
  else
    export SIL_CAP_FIX=0
    export SIL_EFT_W3D_FIX=0
  fi

  if [ "${IW8X_METAL4_OPT:-1}" != 0 ] && [ "${SIL_METAL4_OPT:-1}" != 0 ]; then
    raw_stage_bc="${IW8X_STAGE_BC:-${SIL_STAGE_BC:-0}}"
    if [ "$D3DM_BOUNDS_CHECK" != 0 ] && [ "$raw_stage_bc" != 0 ]; then
      iw8x_eff_stage_bc=1
      export SIL_STAGE_BC=1
      export SIL_BC_STAGE_MASK="${IW8X_BC_STAGE_MASK:-${SIL_BC_STAGE_MASK:-0x100}}"
    else
      export SIL_STAGE_BC=0
      unset SIL_BC_STAGE_MASK
    fi
    raw_coh="${IW8X_IR_COHERENT_MASK:-${SIL_IR_COHERENT_MASK:-}}"
    case "$raw_coh" in
      ''|off|OFF|default|DEFAULT|all|ALL) unset SIL_IR_COHERENT_MASK ;;
      *) export SIL_IR_COHERENT_MASK="$raw_coh" ;;
    esac
    if [ "${D3DM_ENABLE_METALFX:-1}" != 0 ]; then
      raw_rm="${IW8X_MTLFX_REACTIVE_MODE:-${SIL_MTLFX_REACTIVE_MODE:-0}}"
      case "$raw_rm" in
        0|1|2) iw8x_eff_rm="$raw_rm"; export SIL_MTLFX_REACTIVE_MODE="$iw8x_eff_rm" ;;
        auto|AUTO) iw8x_eff_rm="0"; export SIL_MTLFX_REACTIVE_MODE="0" ;;
        *) unset SIL_MTLFX_REACTIVE_MODE ;;
      esac
    else
      unset SIL_MTLFX_REACTIVE_MODE
    fi
    if [ -n "${IW8X_VRAM_BUDGET_MB:-}" ]; then
      raw_vram_mb="$IW8X_VRAM_BUDGET_MB"
    elif [ -n "${SIL_VRAM_BUDGET_MB:-}" ]; then
      raw_vram_mb="$SIL_VRAM_BUDGET_MB"
    elif [ -n "${mem_gb:-}" ]; then
      if [ "$mem_gb" -le 12 ]; then raw_vram_mb="3584"
      elif [ "$mem_gb" -le 16 ]; then raw_vram_mb="6144"
      elif [ "$mem_gb" -le 20 ]; then raw_vram_mb="8192"
      fi
    fi
    case "$raw_vram_mb" in
      ''|0|off|OFF|*[!0-9]*) unset SIL_VRAM_BUDGET_MB ;;
      *)
        if [ "$raw_vram_mb" -ge 2048 ] && [ "$raw_vram_mb" -le 131072 ]; then
          iw8x_eff_vram_cap="$raw_vram_mb"
          export SIL_VRAM_BUDGET_MB="$iw8x_eff_vram_cap"
        else
          unset SIL_VRAM_BUDGET_MB
        fi
        ;;
    esac
  else
    unset SIL_STAGE_BC SIL_BC_STAGE_MASK SIL_IR_COHERENT_MASK SIL_MTLFX_REACTIVE_MODE SIL_VRAM_BUDGET_MB
  fi

  local bc_tag=0 sn_tag=0 fi_tag=0 pi_tag=0 rtz_tag=0 rgb_tag=0 cache_suffix os_build
  [ "$D3DM_BOUNDS_CHECK" != 0 ] && bc_tag=1
  [ "$D3DM_SAMPLE_NAN_TO_ZERO" != 0 ] && sn_tag=1
  [ "$D3DM_FLUSH_POS_INF_TO_NAN" != 0 ] && fi_tag=1
  [ "$D3DM_POSITION_INVARIANCE" != 0 ] && pi_tag=1
  [ "${D3DM_FORCE_RTZ_TEXWRITE:-0}" != 0 ] && rtz_tag=1
  [ "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-0}" != 0 ] && rgb_tag=1
  iw8x_eff_rtz=$rtz_tag
  iw8x_eff_rgb32=$rgb_tag
  cache_suffix="io.siliconium.iw8x.crossarch.mtl${D3DM_MTL4}.bc${bc_tag}.nan${sn_tag}${fi_tag}.pi${pi_tag}.rtz${rtz_tag}.rgb${rgb_tag}"
  if [ "$D3DM_EXE_OVERRIDE" = "gotg.exe" ]; then
    cache_suffix="${cache_suffix}.fnf1"
  elif [ "$D3DM_EXE_OVERRIDE" = "IW8x-Siliconium-CA" ]; then
    cache_suffix="${cache_suffix}.fnf0"
  else
    local ov_tag ov_hash
    ov_tag=$(printf '%s' "$D3DM_EXE_OVERRIDE" | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9' | /usr/bin/cut -c1-24)
    ov_hash=$(printf '%s' "$D3DM_EXE_OVERRIDE" | /usr/bin/shasum -a 256 | /usr/bin/awk '{print substr($1, 1, 6)}')
    cache_suffix="${cache_suffix}.ov${ov_tag:-custom}_${ov_hash}"
  fi
  if [ "${IW8X_METAL4_OPT:-1}" != 0 ] && [ "${SIL_METAL4_OPT:-1}" != 0 ]; then
    if [ "$iw8x_eff_stage_bc" = 1 ]; then
      local eff_sbm_tag="100"
      if [ -n "${SIL_BC_STAGE_MASK:-}" ] && declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
        eff_sbm_tag=$(sil_dx12_norm_mask "$SIL_BC_STAGE_MASK" sbm)
        [ -n "$eff_sbm_tag" ] || eff_sbm_tag="100"
      fi
      cache_suffix="${cache_suffix}.sbm${eff_sbm_tag}"
    fi
    if [ -n "${SIL_IR_COHERENT_MASK:-}" ] && declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
      local eff_coh_tag=""
      eff_coh_tag=$(sil_dx12_norm_mask "$SIL_IR_COHERENT_MASK" stage)
      [ -n "$eff_coh_tag" ] && cache_suffix="${cache_suffix}.coh${eff_coh_tag}"
    fi
  fi
  [ "${iw8x_eff_eft_w3d:-0}" = 1 ] && cache_suffix="${cache_suffix}.eft1"
  os_build=$(iw8x_os_build)
  [ -n "$os_build" ] && cache_suffix="${cache_suffix}.os${os_build}"
  export DIRHELPER_USER_DIR_SUFFIX="$cache_suffix"
  export WINE_METAL_MAX_DRAWABLES="${iw8x_drawables:-3}"
}

iw8x_cmd_install() {
  local msi_path=${1:-}
  iw8x_check_runtime_symlinks
  iw8x_check_platform
  iw8x_validate_msi "$msi_path"

  mkdir -p "$home/cache" "$iw8x_ca_cache" "$iw8x_logs" "$home/logs"
  iw8x_lock_held=0
  iw8x_cleaned=0
  iw8x_staged_msi=""
  iw8x_staged_wv2=""
  iw8x_wv2_pid=""
  wine_bin=""

  sil_ca_acquire_lock "$iw8x_ca_cache/launch.pid" "IW8x is already installing or running."
  iw8x_lock_held=1

  cleanup_iw8x_install() {
    [ "${iw8x_cleaned:-0}" = 1 ] && return 0
    iw8x_cleaned=1
    trap - EXIT INT TERM
    if [ -n "${iw8x_wv2_pid:-}" ] && kill -0 "$iw8x_wv2_pid" 2>/dev/null; then
      kill -TERM "$iw8x_wv2_pid" 2>/dev/null || true
    fi
    if [ -n "${WINESERVER:-}" ] && [ -x "$WINESERVER" ]; then
      iw8x_stop_wineserver "$WINESERVER"
    fi
    [ -n "${iw8x_staged_msi:-}" ] && rm -f "$iw8x_staged_msi" 2>/dev/null || true
    [ -n "${iw8x_staged_wv2:-}" ] && rm -f "$iw8x_staged_wv2" 2>/dev/null || true
    if [ "${iw8x_lock_held:-0}" = 1 ]; then
      sil_ca_release_lock "$iw8x_ca_cache/launch.pid"
      iw8x_lock_held=0
    fi
  }
  trap cleanup_iw8x_install EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  iw8x_ensure_engine || die "Could not prepare Native ARM64 CrossArchitecture + Apple GPTK 4 engine for IW8x."
  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT WINELOADER ROSETTA_ADVERTISE_AVX D3DM_MAX_FPS

  wine_bin="$iw8x_ca_engine/bin/wine"
  export PATH="$iw8x_ca_engine/bin:$PATH"
  export WINEPREFIX="$iw8x_ca_prefix"
  export WINESERVER="$iw8x_ca_engine/bin/wineserver"
  export WINEDLLPATH="$iw8x_ca_engine/lib/wine"
  export WINEARCH=win64
  export WINEESYNC=1
  export WINEMSYNC=1
  export GST_REGISTRY_1_0="$iw8x_ca_cache/gstreamer-registry.bin"
  export WINEDEBUG="${WINEDEBUG:--all}"
  export WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi,ucrtbase=b"

  iw8x_setup_prefix "$iw8x_ca_prefix"
  iw8x_sync_storage "$iw8x_ca_prefix" "$wine_bin"

  local install_log="$home/logs/iw8x-install.log"
  iw8x_log_cap "$install_log"
  printf '\n--- %s IW8x install (%s) ---\n' "$(date)" "$msi_path" >> "$install_log"

  iw8x_ensure_webview2 "$iw8x_ca_prefix" "$install_log"

  step "Installing IW8x…"
  local dl_dir="$iw8x_ca_prefix/drive_c/users/Public/Downloads"
  mkdir -p "$dl_dir" || die "Could not create IW8x installer staging directory."
  iw8x_staged_msi="$dl_dir/IW8x-install.msi"
  rm -f "$iw8x_staged_msi"
  cp -f "$msi_path" "$iw8x_staged_msi" || die "Could not stage IW8x.msi into Wine prefix."

  iw8x_stop_wineserver "$WINESERVER"
  iw8x_start_wineserver "$install_log"
  local msi_rc=0
  WINEDEBUG="-all,+err" "$wine_bin" msiexec /i 'C:\users\Public\Downloads\IW8x-install.msi' /qn INSTALLED_WEBVIEW2_VERSION=1 \
    </dev/null >> "$install_log" 2>&1 || msi_rc=$?
  iw8x_stop_wineserver "$WINESERVER"
  rm -f "$iw8x_staged_msi" 2>/dev/null || true
  iw8x_staged_msi=""

  if [ ! -f "$iw8x_exe_path" ] || [ ! -s "$iw8x_exe_path" ] || [ -L "$iw8x_exe_path" ]; then
    die "IW8x installation failed (exit $msi_rc; IW8x.exe was not found). See logs/iw8x-install.log."
  fi

  cleanup_iw8x_install
  trap - EXIT INT TERM
  step "IW8x installed."
}

iw8x_cmd_launch() {
  iw8x_check_runtime_symlinks
  iw8x_check_platform
  if [ ! -f "$iw8x_exe_path" ] || [ ! -s "$iw8x_exe_path" ] || [ -L "$iw8x_exe_path" ]; then
    die "IW8x is not installed yet. Download IW8x.msi from Discord and install it from the IW8x tab in Siliconium."
  fi

  mkdir -p "$home/cache" "$iw8x_ca_cache" "$iw8x_logs" "$home/logs"
  iw8x_lock_held=0
  iw8x_cleaned=0
  iw8x_staged_wv2=""
  iw8x_wv2_pid=""
  iw8x_wine_pid=""
  iw8x_guard_pid=""
  iw8x_focus_pid=""
  iw8x_hidden_launcher_pid=""
  iw8x_log="$home/logs/iw8x.log"
  dm_pid="" dm_switched=0 dm_bin=""
  wine_bin=""
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"

  sil_ca_acquire_lock "$iw8x_ca_cache/launch.pid" "IW8x is already starting or running."
  iw8x_lock_held=1

  cleanup_iw8x_launch() {
    [ "${iw8x_cleaned:-0}" = 1 ] && return 0
    iw8x_cleaned=1
    trap - EXIT INT TERM
    unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
    if [ -n "${iw8x_focus_pid:-}" ] && kill -0 "$iw8x_focus_pid" 2>/dev/null; then
      kill -TERM "$iw8x_focus_pid" 2>/dev/null || true
    fi
    if [ -n "${iw8x_guard_pid:-}" ] && kill -0 "$iw8x_guard_pid" 2>/dev/null; then
      kill -TERM "$iw8x_guard_pid" 2>/dev/null || true
    fi
    if [ -n "${iw8x_wine_pid:-}" ] && kill -0 "$iw8x_wine_pid" 2>/dev/null; then
      kill -TERM "$iw8x_wine_pid" 2>/dev/null || true
    fi
    if [ -n "${iw8x_wv2_pid:-}" ] && kill -0 "$iw8x_wv2_pid" 2>/dev/null; then
      kill -TERM "$iw8x_wv2_pid" 2>/dev/null || true
    fi
    sil_dx12_display_restore "${dm_bin:-}" "${gpctl:-}" "$home" "$kit" "${dm_pid:-}" "${dm_switched:-0}"
    dm_pid=""
    dm_switched=0
    if [ -n "${WINESERVER:-}" ] && [ -x "$WINESERVER" ]; then
      iw8x_stop_wineserver "$WINESERVER"
    fi
    [ -n "${IW8X_DIR:-}" ] && iw8x_clear_locks "$IW8X_DIR"
    rm -f -- "$iw8x_ca_prefix"/drive_c/users/*/Documents/"Call of Duty Modern Warfare"*/report/~crash 2>/dev/null || true
    rm -f "$iw8x_ca_cache/wv2-ready" 2>/dev/null || true
    [ -n "${iw8x_staged_wv2:-}" ] && rm -f "$iw8x_staged_wv2" 2>/dev/null || true
    if [ "${iw8x_lock_held:-0}" = 1 ]; then
      sil_ca_release_lock "$iw8x_ca_cache/launch.pid"
      iw8x_lock_held=0
    fi
  }
  trap cleanup_iw8x_launch EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  iw8x_ensure_engine || die "Could not prepare Native ARM64 CrossArchitecture + Apple GPTK 4 engine for IW8x."
  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT WINELOADER ROSETTA_ADVERTISE_AVX D3DM_MAX_FPS

  wine_bin="$iw8x_ca_engine/bin/wine"
  export PATH="$iw8x_ca_engine/bin:$PATH"
  export WINEPREFIX="$iw8x_ca_prefix"
  export WINESERVER="$iw8x_ca_engine/bin/wineserver"
  export WINEDLLPATH="$iw8x_ca_engine/lib/wine"
  export WINEARCH=win64
  export WINEESYNC=1
  export WINEMSYNC=1
  export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
  export GST_REGISTRY_1_0="$iw8x_ca_cache/gstreamer-registry.bin"
  export WINEDEBUG="${WINEDEBUG:--all}"
  export WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi,ucrtbase=b"

  iw8x_setup_prefix "$iw8x_ca_prefix"

  if ! iw8x_has_webview2 "$iw8x_ca_prefix"; then
    iw8x_ensure_webview2 "$iw8x_ca_prefix" "$home/logs/iw8x-install.log"
  fi

  iw8x_sync_storage "$iw8x_ca_prefix" "$wine_bin"

  # Optional game folder shortcut at C:\iw8x-game so IW8x can select it cleanly.
  if [ -n "${IW8X_DIR:-}" ] && [ -d "$IW8X_DIR" ] && [ ! -L "$iw8x_ca_prefix/drive_c" ]; then
    local game_link="$iw8x_ca_prefix/drive_c/iw8x-game"
    if [ ! -e "$game_link" ] || [ -L "$game_link" ]; then
      ln -sfn "$IW8X_DIR" "$game_link"
    fi
    iw8x_clear_locks "$IW8X_DIR"
  fi

  local mem_gb gpu_cores pcores chip_gen gpu_tier workers vram_scale tex_res shadow_res render_res aa_mode
  local iw8x_drawables=3
  cfg_w=1920 cfg_h=1080 target_res="none"
  iw8x_tune_prefix "$iw8x_ca_prefix" ".sil-iw8x-ca-hw"

  rm -f -- "$iw8x_ca_prefix"/drive_c/users/*/Documents/"Call of Duty Modern Warfare"*/report/~crash 2>/dev/null || true

  declare -F sil_ca_setup_controller_env >/dev/null 2>&1 || . "$kit/tools/crossarch-controllers.sh"
  sil_ca_setup_controller_env

  iw8x_log_cap "$iw8x_log"
  iw8x_stop_wineserver "$WINESERVER"
  iw8x_start_wineserver "$iw8x_log"

  local sys32="$iw8x_ca_prefix/drive_c/windows/system32"
  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$iw8x_ca_engine/lib/external/libd3dshared.dylib"
  export D3DM_SUPPORT_DXR="${D3DM_SUPPORT_DXR:-0}"
  export D3DM_ENABLE_METALFX="${IW8X_METALFX:-1}"
  if [ "$D3DM_ENABLE_METALFX" != "0" ] && ! sil_ca_has_metalfx_dll "aarch64-windows" "$iw8x_gptk4_dir" "$sys32"; then
    export D3DM_ENABLE_METALFX=0
    step "Warning: Apple GPTK 4 is missing nvngx-on-metalfx.dll; disabling MetalFX (D3DM_ENABLE_METALFX=0) for this session."
  fi
  export D3DM_NVNGX_PATH="C:\\windows\\system32"
  local flush_frag_nan=1 iw8x_eff_stage_bc=0 iw8x_eff_rm="" iw8x_eff_vram_cap="" iw8x_eff_cap_fix=0 iw8x_eff_eft_w3d=0 iw8x_eff_rtz=1 iw8x_eff_rgb32=1
  iw8x_crossarch_metal
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${IW8X_HUD:-0}}"
  sil_dx12_apply_maxfps "${IW8X_MAX_FPS:-${MAXFPS:-}}"

  export WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS="${IW8X_WV2_ARGS:---no-sandbox --disable-gpu-sandbox --disable-direct-composition --use-gl=angle --use-angle=swiftshader --enable-unsafe-swiftshader}"
  export MVK_CONFIG_LOG_LEVEL=0
  export WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n;xinput9_1_0=n,b;version=n,b;powrprof=n,b;discord_game_sdk=n,b;steam_api64=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi,ucrtbase=b;vulkan-1=n;winevulkan=;dcomp=;libxess="

  local iw8x_ready_file="$iw8x_ca_cache/wv2-ready"
  rm -f "$iw8x_ready_file" 2>/dev/null || true
  export SIL_IW8X_READY_FILE="$iw8x_ready_file"

  local iw8x_game_exes="game_dx12_ship_replay.exe,ModernWarfare.exe"
  local ca_nop_dylib="$kit/payload/mw19/libmw19-crossarch-arm64.dylib"
  local wv2_present_dylib="$kit/payload/iw8x/libiw8x-wv2-present-arm64.dylib"
  local ds_dylib="$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib"
  local m4_opt_dylib="$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
  local reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
  local sc_dylib="$kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
  local eff_sc_cap="${IW8X_MTL_CACHE_CAP_GB:-${SIL_MTL_CACHE_CAP_GB:-4}}"
  local eff_bink_fix="${IW8X_BINK_FIX:-${MW19_BINK_FIX:-1}}"
  local eff_bink_sync_only="${IW8X_BINK_SYNC_ONLY:-${MW19_BINK_SYNC_ONLY:-1}}"
  local eff_mic="${IW8X_MIC_CAPTURE:-0}"
  [ "${SIL_MIC_CAPTURE:-}" = "0" ] && eff_mic=0
  local eff_ds=0 eff_sc=0 eff_m4opt=0 eff_reflex=0 eff_wv2_present=0
  local iw8x_dyld=""

  if [ "${IW8X_CROSSARCH_NOP:-1}" != 0 ] && [ -f "$ca_nop_dylib" ]; then
    iw8x_dyld="$ca_nop_dylib"
  fi
  if [ "${IW8X_WV2_PRESENT:-1}" != 0 ] && [ -f "$wv2_present_dylib" ]; then
    eff_wv2_present=1
    iw8x_dyld="${iw8x_dyld:+${iw8x_dyld}:}$wv2_present_dylib"
  fi
  if [ "${IW8X_DIRECT_SCANOUT:-1}" != 0 ] && [ "${SIL_DIRECT_SCANOUT:-1}" != 0 ] && [ -f "$ds_dylib" ]; then
    eff_ds=1
    iw8x_dyld="${iw8x_dyld:+${iw8x_dyld}:}$ds_dylib"
  fi
  if [ -f "$m4_opt_dylib" ] && {
       { [ "${IW8X_METAL4_OPT:-1}" != 0 ] && [ "${SIL_METAL4_OPT:-1}" != 0 ] &&
         { [ "$iw8x_eff_stage_bc" = 1 ] || [ -n "$iw8x_eff_vram_cap" ] || [ -n "$iw8x_eff_rm" ] || [ -n "${SIL_IR_COHERENT_MASK:-}" ]; }; } ||
       [ "${iw8x_eff_cap_fix:-0}" = 1 ] || [ "${iw8x_eff_eft_w3d:-0}" = 1 ];
     }; then
    eff_m4opt=1
    iw8x_dyld="${iw8x_dyld:+${iw8x_dyld}:}$m4_opt_dylib"
  fi
  if [ "${IW8X_REFLEX_SLEEP:-1}" != 0 ] && [ "${SIL_REFLEX_SLEEP:-1}" != 0 ] && [ -f "$reflex_dylib" ]; then
    eff_reflex=1
    iw8x_dyld="${iw8x_dyld:+${iw8x_dyld}:}$reflex_dylib"
  fi
  if [ "$eff_sc_cap" != 0 ] && [ "${SIL_MTL_CACHE_CAP_GB:-4}" != 0 ] && [ -f "$sc_dylib" ]; then
    eff_sc=1
    iw8x_dyld="${iw8x_dyld:+${iw8x_dyld}:}$sc_dylib"
  fi

  local ca_abi="" detected_game_dir="" detected_game_exe=""
  local eff_ntqit="${IW8X_NTQIT_FAST:-${SIL_NTQIT_FAST:-1}}"
  local eff_akey="${IW8X_ASYNC_KEY_GUARD:-${SIL_ASYNC_KEY_GUARD:-1}}"
  detected_game_dir=$(iw8x_detect_installed_game_path)
  if [ -n "$detected_game_dir" ] && [ -f "$detected_game_dir/game_dx12_ship_replay.exe" ]; then
    detected_game_exe="$detected_game_dir/game_dx12_ship_replay.exe"
  fi
  if [ -n "$detected_game_exe" ] && [ -f "$kit/tools/iw8-crossarch-abi.sh" ] && [ -f "$kit/tools/digest.sh" ]; then
    . "$kit/tools/digest.sh"
    . "$kit/tools/iw8-crossarch-abi.sh"
    ca_abi=$(sil_iw8_crossarch_abi iw8x "$detected_game_exe" "$iw8x_ca_engine" 2>/dev/null || true)
  fi

  local session_log="$iw8x_logs/$(date +%Y%m%dT%H%M%S)-crossarch-$$.log"
  local gptk4_ver mtl_ver=3 ctrl_summary
  gptk4_ver=$(iw8x_gptk4_version)
  [ "$D3DM_MTL4" = 1 ] && mtl_ver=4
  ctrl_summary=$(sil_ca_controller_log_summary "$iw8x_ca_engine")
  printf '%s\n' "--- $(date) IW8x [Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 (${gptk4_ver}) + Metal ${mtl_ver}] dir=${IW8X_DIR:-unset} res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p workers=${workers} vram=${vram_scale} abi=${ca_abi:-standard} ntqit=${eff_ntqit} akey=${eff_akey} metalfx=${D3DM_ENABLE_METALFX} mtl4=${D3DM_MTL4} bounds=${D3DM_BOUNDS_CHECK} rtz=${iw8x_eff_rtz} rgb32=${iw8x_eff_rgb32} sbm=${SIL_BC_STAGE_MASK:-off} coh=${SIL_IR_COHERENT_MASK:-off} drawables=${WINE_METAL_MAX_DRAWABLES} ds=${eff_ds} sc=${eff_sc} m4opt=${eff_m4opt} reflex=${eff_reflex} wv2_present=${eff_wv2_present} rm=${iw8x_eff_rm:-off} vram_cap=${iw8x_eff_vram_cap:-off} mic=${eff_mic} binkfix=${eff_bink_fix} bink_sync_only=${eff_bink_sync_only} cap=${iw8x_eff_cap_fix:-0} eft=${iw8x_eff_eft_w3d:-0} ${ctrl_summary} cache=${DIRHELPER_USER_DIR_SUFFIX}" >> "$iw8x_log"
  printf 'session log: %s\n' "$session_log" >> "$iw8x_log"

  step "Launching IW8x (Native ARM64 CrossArchitecture + Apple GPTK 4 Metal ${mtl_ver})…"
  cd "$iw8x_ca_prefix/drive_c/Program Files/IW8x" || die "Could not enter IW8x installation folder."

  local rc=0 game_debug="$WINEDEBUG" iw8x_attempt=1
  [ "$game_debug" = "-all" ] && game_debug="-all,err+virtual,err+seh"
  : > "$session_log"
  while :; do
    rc=0
    rm -f "$iw8x_ready_file" 2>/dev/null || true
    if [ -n "$iw8x_dyld" ]; then
      WINEDEBUG="$game_debug" \
        SIL_REFLEX_APP="iw8x" \
        SIL_IW8_CA_ABI="$ca_abi" \
        SIL_NTQIT_FAST="$eff_ntqit" \
        SIL_ASYNC_KEY_GUARD="$eff_akey" \
        SIL_IW8X_READY_FILE="$iw8x_ready_file" \
        SIL_METAL4_OPT_EXE="${SIL_METAL4_OPT_EXE:-$iw8x_game_exes}" \
        SIL_DIRECT_SCANOUT_EXE="${SIL_DIRECT_SCANOUT_EXE:-$iw8x_game_exes}" \
        SIL_REFLEX_EXE="${SIL_REFLEX_EXE:-$iw8x_game_exes}" \
        SIL_MTL_CACHE_EXE="${SIL_MTL_CACHE_EXE:-$iw8x_game_exes}" \
        SIL_REFLEX_BOOST_ON_LL="${IW8X_REFLEX_BOOST_ON_LL:-${SIL_REFLEX_BOOST_ON_LL:-1}}" \
        SIL_MTL_CACHE_CAP_GB="$eff_sc_cap" \
        IW8X_MIC_CAPTURE="$eff_mic" \
        IW8X_WV2_PRESENT="$eff_wv2_present" \
        MW19_SKIP_TESS="${IW8X_SKIP_TESS:-${MW19_SKIP_TESS:-1}}" \
        MW19_BINK_FIX="$eff_bink_fix" \
        MW19_BINK_SYNC_ONLY="$eff_bink_sync_only" \
        DYLD_INSERT_LIBRARIES="$iw8x_dyld" \
        "$wine_bin" 'C:\Program Files\IW8x\IW8x.exe' </dev/null >> "$session_log" 2>&1 &
    else
      WINEDEBUG="$game_debug" \
        SIL_IW8X_READY_FILE="$iw8x_ready_file" \
        "$wine_bin" 'C:\Program Files\IW8x\IW8x.exe' </dev/null >> "$session_log" 2>&1 &
    fi
    iw8x_wine_pid=$!
    iw8x_wait_for_game "$iw8x_wine_pid" "$iw8x_ca_prefix" || rc=$?
    iw8x_wine_pid=""
    if [ "$iw8x_attempt" = 1 ] && {
         { [ "$rc" = 134 ] && sil_dx12_pre_metal_ca_abort "$session_log"; } ||
         { [ "$rc" = 5 ] && ! grep -qE '\[D3DMetal:|\[sil-mtl-cache\]' "$session_log" 2>/dev/null && grep -q 'Unhandled page fault' "$session_log" 2>/dev/null; };
       }; then
      step "IW8x hit an early startup fault (exit $rc). Retrying once…"
      printf 'early startup fault (exit %s); retrying once\n' "$rc" >> "$iw8x_log"
      printf '\n--- retry attempt 2 ---\n' >> "$session_log"
      iw8x_attempt=2
      sleep 1
      iw8x_stop_wineserver "$WINESERVER"
      iw8x_start_wineserver "$iw8x_log"
      continue
    fi
    break
  done

  printf 'exit rc=%s at %s\n' "$rc" "$(date)" >> "$iw8x_log"
  cleanup_iw8x_launch
  trap - EXIT INT TERM

  if [ "$rc" -ne 0 ] && [ "$rc" -ne 130 ] && [ "$rc" -ne 137 ] && [ "$rc" -ne 143 ]; then
    die "IW8x exited unexpectedly (code $rc). See logs/iw8x/$(basename "$session_log")."
  fi
  return 0
}

iw8x_cmd_stop() {
  local p dm_bin gpctl lock_pid="" child_pid default_home=0
  for p in "$iw8x_ca_prefix" "$home/cache" "$iw8x_ca_cache" "$iw8x_ca_engine" \
           "$iw8x_ca_engine/bin" "$iw8x_ca_engine/bin/wineserver"; do
    [ ! -L "$p" ] || exit 1
  done
  iw8x_is_default_home && default_home=1

  if [ -f "$iw8x_ca_cache/launch.pid" ] && [ ! -L "$iw8x_ca_cache/launch.pid" ]; then
    lock_pid=$({ tr -dc '0-9' < "$iw8x_ca_cache/launch.pid"; } 2>/dev/null || true)
    if [ -n "$lock_pid" ] && [ "$lock_pid" != "$$" ] && kill -0 "$lock_pid" 2>/dev/null; then
      for child_pid in $(/bin/ps -axo pid=,ppid= 2>/dev/null | LC_ALL=C awk -v root="$lock_pid" '
        { kids[$2] = kids[$2] " " $1 }
        END {
          q[1] = root; head = 1; tail = 1
          while (head <= tail) {
            cur = q[head++]
            n = split(kids[cur], arr, " ")
            for (i = 1; i <= n; i++) if (arr[i] != "") { print arr[i]; q[++tail] = arr[i] }
          }
        }' || true); do
        [ -n "$child_pid" ] && [ "$child_pid" != "$$" ] && kill -TERM "$child_pid" 2>/dev/null || true
      done
      kill -TERM "$lock_pid" 2>/dev/null || true
    fi
  fi

  local active_pid=""
  while IFS= read -r active_pid; do
    [ -n "$active_pid" ] && [ "$active_pid" != "$$" ] && kill -TERM "$active_pid" 2>/dev/null || true
  done < <(iw8x_active_pids "$iw8x_ca_prefix")

  if [ "$default_home" = 1 ]; then
    pkill -TERM -if '(^|[[:space:]"])(C:\\Program Files\\IW8x\\IW8x|[A-Za-z]:\\[^"]*game_dx12_ship_replay|game_dx12_ship_replay|C:\\iw8x-game\\ModernWarfare)\.exe([[:space:]"]|$)' 2>/dev/null || true
  fi

  # Restore display & Game Mode BEFORE wineserver teardown.
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  if sil_dx12_display_should_restore_on_stop "$home"; then
    sil_dx12_display_restore "$dm_bin" "$gpctl" "$home" "$kit" "" 1 1
  fi

  if [ -d "$iw8x_ca_prefix" ]; then
    if [ -x "$iw8x_ca_engine/bin/wineserver" ]; then
      WINEPREFIX="$iw8x_ca_prefix" sil_ca_stop_wineserver "$iw8x_ca_engine/bin/wineserver"
    fi
    iw8x_reap_prefix_helpers "$iw8x_ca_prefix"
  fi
  [ -n "${IW8X_DIR:-}" ] && iw8x_clear_locks "$IW8X_DIR"
  rm -f "$iw8x_ca_cache/wv2-ready" 2>/dev/null || true

  if [ -f "$iw8x_ca_cache/launch.pid" ] && [ ! -L "$iw8x_ca_cache/launch.pid" ]; then
    lock_pid=$({ tr -dc '0-9' < "$iw8x_ca_cache/launch.pid"; } 2>/dev/null || true)
    if [ -z "$lock_pid" ] || ! kill -0 "$lock_pid" 2>/dev/null; then
      rm -f "$iw8x_ca_cache/launch.pid" 2>/dev/null || true
    fi
  fi
}

iw8x_detect_installed_game_path() {
  /usr/bin/python3 -I - "$iw8x_ca_prefix" "${IW8X_DIR:-}" "$home/external-drives.conf" <<'PY' 2>/dev/null || true
import glob
import json
import os
import re
import sys

prefix, iw8x_dir, ext_conf = sys.argv[1:4]

def has_game_exe(d):
    if not d or not os.path.isdir(d):
        return False
    try:
        names = {n.lower() for n in os.listdir(d)}
    except OSError:
        return False
    return "game_dx12_ship_replay.exe" in names or "modernwarfare.exe" in names

def win_to_mac(raw):
    if not raw:
        return ""
    p = raw.replace("\\\\", "/").replace("\\", "/")
    m = re.match(r"^([A-Za-z]):(.*)$", p)
    if not m:
        return ""
    drive = m.group(1).lower()
    rest = m.group(2).rstrip("/")
    if drive == "z":
        return rest or "/"
    if drive == "c":
        return prefix.rstrip("/") + "/drive_c" + rest
    dd = os.path.join(prefix, "dosdevices", f"{drive}:")
    if os.path.islink(dd):
        target = os.readlink(dd)
        if os.path.isabs(target):
            return target.rstrip("/") + rest
        return os.path.normpath(os.path.join(os.path.dirname(dd), target)).rstrip("/") + rest
    if os.path.isdir(dd):
        return os.path.realpath(dd).rstrip("/") + rest
    if os.path.isfile(ext_conf):
        try:
            with open(ext_conf, "r", encoding="utf-8", errors="ignore") as f:
                for line in f:
                    parts = line.rstrip("\r\n").split("\t")
                    if len(parts) >= 2 and parts[0].lower() == drive and parts[1]:
                        return parts[1].rstrip("/") + rest
        except OSError:
            pass
    return ""

# 1. Auto-detect from IW8x LevelDB profilePaths (newest record first).
if os.path.isdir(prefix) and not os.path.islink(prefix):
    ldb_files = []
    for pat in (
        os.path.join(prefix, "drive_c", "users", "*", "AppData", "Local", "com.IW8x.launcher", "EBWebView", "Default", "Local Storage", "leveldb", "*.log"),
        os.path.join(prefix, "drive_c", "users", "*", "AppData", "Local", "com.IW8x.launcher", "EBWebView", "Default", "Local Storage", "leveldb", "*.ldb"),
    ):
        for p in glob.glob(pat):
            if os.path.isfile(p) and not os.path.islink(p):
                try:
                    ldb_files.append((os.path.getmtime(p), p))
                except OSError:
                    pass
    ldb_files.sort(reverse=True)
    for _, fpath in ldb_files:
        try:
            data = open(fpath, "rb").read()
        except OSError:
            continue
        matches = list(re.finditer(rb'"profilePaths"\s*:\s*\{([^}]{0,2048})\}', data))
        for m in reversed(matches):
            snippet = b"{" + m.group(1) + b"}"
            try:
                obj = json.loads(snippet.decode("utf-8", errors="ignore"))
            except Exception:
                obj = None
            candidates = []
            if isinstance(obj, dict):
                for v in obj.values():
                    if isinstance(v, str) and v.strip():
                        candidates.append(v.strip())
            else:
                for pm in re.finditer(rb'"([A-Za-z]:[^"\x00-\x1f]{1,512})"', m.group(1)):
                    try:
                        candidates.append(json.loads(b'"' + pm.group(1) + b'"'))
                    except Exception:
                        candidates.append(pm.group(1).decode("utf-8", errors="ignore"))
            for win_path in candidates:
                win_dir = re.sub(r"[\\/]+(game_dx12_ship_replay|modernwarfare)\.exe$", "", win_path, flags=re.I)
                mac_dir = win_to_mac(win_dir)
                if has_game_exe(mac_dir):
                    print(mac_dir)
                    sys.exit(0)

# 2. Default IW8x download location inside prefix.
default_dir = os.path.join(prefix, "drive_c", "Games", "production-client")
if has_game_exe(default_dir):
    print(default_dir)
    sys.exit(0)

# 3. Linked IW8X_DIR fallback.
if iw8x_dir and has_game_exe(iw8x_dir):
    print(iw8x_dir.rstrip("/") or "/")
    sys.exit(0)
PY
}

iw8x_detect_shaders_warm() {
  local cache_root="${SIL_DARWIN_USER_CACHE_DIR:-$(/usr/bin/getconf DARWIN_USER_CACHE_DIR 2>/dev/null || true)}"
  local d="" f="" sz=0
  cache_root=${cache_root%/}
  [ -n "$cache_root" ] && [ -d "$cache_root" ] || { printf '0\n'; return 0; }
  for d in "$cache_root"/io.siliconium.iw8x.crossarch.*; do
    [ -d "$d" ] && [ ! -L "$d" ] || continue
    while IFS= read -r f; do
      [ -f "$f" ] && [ ! -L "$f" ] || continue
      sz=$(/usr/bin/stat -f%z "$f" 2>/dev/null || echo 0)
      if [ "${sz:-0}" -ge 10485760 ]; then
        printf '1\n'
        return 0
      fi
    done < <(/usr/bin/find "$d" -maxdepth 4 -type f -name 'functions1.data' 2>/dev/null || true)
  done
  printf '0\n'
}

iw8x_cmd_status() {
  local installed=0 wv2=0 gptk4=0 shaders_warm=0 game_path=""
  [ -f "$iw8x_exe_path" ] && [ -s "$iw8x_exe_path" ] && [ ! -L "$iw8x_exe_path" ] && installed=1
  iw8x_has_webview2 "$iw8x_ca_prefix" && wv2=1
  iw8x_has_gptk4_crossarch && gptk4=1
  game_path=$(iw8x_detect_installed_game_path)
  shaders_warm=$(iw8x_detect_shaders_warm)
  printf 'installed=%d\nwebview2=%d\ngptk4=%d\nprefix=%s\nexe=%s\ninstalled_game_path=%s\nshaders_warm=%d\n' \
    "$installed" "$wv2" "$gptk4" "$iw8x_ca_prefix" "$iw8x_exe_path" "$game_path" "$shaders_warm"
}

case "${1:-}" in
  install)
    iw8x_cmd_install "${2:-}"
    ;;
  launch|play)
    iw8x_cmd_launch
    ;;
  stop)
    iw8x_cmd_stop
    ;;
  status)
    iw8x_cmd_status
    ;;
  *)
    die "usage: iw8x.sh install <msi_path> | launch | play | stop | status"
    ;;
esac
