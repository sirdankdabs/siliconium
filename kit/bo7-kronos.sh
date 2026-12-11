#!/bin/bash
# Siliconium: Call of Duty: Black Ops 7 (Kronos Depot Downloader + Kronos Launcher)
#
#   bo7-kronos.sh status                  key=value status (installed packs, folder, cached Steam user)
#   bo7-kronos.sh download <pack> <dir> [options...]
#                                         download a Kronos BO7 pack via native arm64 DepotDownloader
#   bo7-kronos.sh locate <dir>            link an existing Black Ops 7 / cod25 folder
#   bo7-kronos.sh clear-auth              clear saved DepotDownloader Steam login tokens
#   bo7-kronos.sh launch                  launch KronosLauncher.exe via Native Rosetta 2 + Wine 11.0 + Apple GPTK 4
#   bo7-kronos.sh stop                    stop Kronos Launcher / BO7 session
#   bo7-kronos.sh gptk-status             key=value status of user-imported Apple GPTK 4 (D3DMetal 4)
#   bo7-kronos.sh gptk-import <path>      import D3DMetal.framework from user's Apple GPTK 4 .dmg or .framework
#   bo7-kronos.sh gptk-remove             remove locally imported Apple GPTK 4 framework
#
# Isolated completely from MW2019, IW8-Mod, Steam, Battle.net, and Plutonium:
#   - DepotDownloader (arm64):  $home/cache/bo7-depotdownloader/
#   - Native Wine engine:       $home/cache/bo7-native-engine/
#   - Native Wine prefix:       $home/prefix-bo7-native/
#   - Native cache & logs:      $home/cache/bo7-native/, $home/logs/bo7-kronos/
set -uo pipefail
kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$kit/tools/migrate.sh"
if [ -f "$home/settings.conf" ]; then
  while IFS='=' read -r k v; do
    case "$k" in ''|\#*) continue ;; esac
    k=${k//[[:space:]]/}
    case "$k" in *_DIR) ;; *) v=${v%%#*}; v=${v%"${v##*[![:space:]]}"} ;; esac
    [[ "$k" =~ ^[A-Z_][A-Z0-9_]*$ ]] && [ -z "${!k+x}" ] && export "$k=$v"
  done < "$home/settings.conf"
fi
mkdir -p "$home/logs" "$home/cache"
. "$kit/tools/dl-progress.sh"

step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# On-demand DepotDownloader 3.4.0 (native Apple Silicon arm64)
bo7_dd_dir="$home/cache/bo7-depotdownloader"
bo7_dd_bin="$bo7_dd_dir/DepotDownloader"
bo7_dd_xdg="$bo7_dd_dir/xdg-data"
bo7_dd_url="https://github.com/SteamRE/DepotDownloader/releases/download/DepotDownloader_3.4.0/DepotDownloader-macos-arm64.zip"
bo7_dd_sha256="60e80c7c496f3f9a079cd3c62036b35d088c27bc0149baf38f009eb57a52f6a5"

# Isolated BO7 prefix, engine, caches, and logs (Native Rosetta 2 + Wine 11.0 + Apple GPTK 4)
bo7_native_engine="$home/cache/bo7-native-engine"
bo7_native_prefix="$home/prefix-bo7-native"
bo7_native_cache="$home/cache/bo7-native"
bo7_logs="$home/logs/bo7-kronos"

# User-imported Apple Game Porting Toolkit 4 (D3DMetal.framework, never bundled in Siliconium)
bo7_gptk4_dir="$home/cache/gptk4"
bo7_gptk4_fw="$bo7_gptk4_dir/D3DMetal.framework"

bo7_save_setting() {   # <KEY> <VALUE>
  local key=$1 val=$2 tmp
  mkdir -p "$home"
  tmp=$(mktemp "$home/.settings.XXXXXX") || return 1
  if [ -f "$home/settings.conf" ]; then
    awk -v k="$key" 'index($0, k "=") != 1' "$home/settings.conf" > "$tmp"
  fi
  printf '%s=%s\n' "$key" "$val" >> "$tmp"
  mv -f "$tmp" "$home/settings.conf"
}

bo7_default_install_dir() {
  local steam_common="$home/prefix-steam/drive_c/Program Files (x86)/Steam/steamapps/common"
  if [ -d "$home/prefix-steam/drive_c/Program Files (x86)/Steam" ]; then
    printf '%s/Call of Duty Black Ops 7\n' "$steam_common"
  else
    printf '%s/games/Call of Duty Black Ops 7\n' "$home"
  fi
}

bo7_resolve_dir() {
  local cand
  if [ -n "${BO7_DIR:-}" ] && [ -d "$BO7_DIR" ]; then
    printf '%s\n' "$BO7_DIR"
    return 0
  fi
  for cand in \
    "$home/prefix-steam/drive_c/Program Files (x86)/Steam/steamapps/common/Call of Duty Black Ops 7" \
    "$home/games/Call of Duty Black Ops 7"
  do
    if [ -d "$cand" ] && { [ -f "$cand/.siliconium-bo7-packs.json" ] || [ -d "$cand/cod25" ] || [ -f "$cand/cod25-cod.exe" ]; }; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

bo7_detect_steam_login_user() {
  local vdf="$home/prefix-steam/drive_c/Program Files (x86)/Steam/config/loginusers.vdf"
  [ -f "$vdf" ] || return 0
  /usr/bin/python3 -I -c '
import re, sys
txt = open(sys.argv[1], "r", errors="replace").read()
# Prefer the account with MostRecent "1", else first AccountName
blocks = re.findall(r"\"[0-9]+\"\s*\{([^}]*)\}", txt, re.S)
best = ""
for b in blocks:
    m_user = re.search(r"\"AccountName\"\s+\"([^\"]+)\"", b)
    if not m_user:
        continue
    if not best:
        best = m_user.group(1)
    if re.search(r"\"MostRecent\"\s+\"1\"", b):
        best = m_user.group(1)
        break
print(best)
' "$vdf" 2>/dev/null || true
}

bo7_ensure_depotdownloader() {
  local tmpzip stage got_sha
  if [ -x "$bo7_dd_bin" ]; then
    xattr -p com.apple.quarantine "$bo7_dd_bin" >/dev/null 2>&1 &&
      xattr -dr com.apple.quarantine "$bo7_dd_dir" 2>/dev/null || true
    return 0
  fi
  mkdir -p "$bo7_dd_dir" "$bo7_dd_xdg" || return 1
  chmod 700 "$bo7_dd_xdg" 2>/dev/null || true
  tmpzip="$bo7_dd_dir/DepotDownloader-macos-arm64.zip.part"
  stage="$bo7_dd_dir/.stage"
  rm -rf "$tmpzip" "$stage"
  step "Downloading Kronos Depot Downloader (Apple Silicon · 31 MB)"
  sil_curl_progress "Downloading Kronos Depot Downloader" 31 "$tmpzip" -fSL --retry 3 "$bo7_dd_url" || {
    rm -f "$tmpzip"
    return 1
  }
  step "Verifying Depot Downloader (SHA-256)"
  got_sha=$(/usr/bin/shasum -a 256 "$tmpzip" 2>/dev/null | awk '{print $1}')
  if [ "$got_sha" != "$bo7_dd_sha256" ]; then
    rm -f "$tmpzip"
    die "DepotDownloader failed SHA-256 verification (got ${got_sha:-none})."
  fi
  step "Extracting Depot Downloader"
  mkdir -p "$stage" || { rm -f "$tmpzip"; return 1; }
  /usr/bin/ditto -x -k "$tmpzip" "$stage" || { rm -rf "$tmpzip" "$stage"; return 1; }
  rm -f "$tmpzip"
  [ -f "$stage/DepotDownloader" ] || { rm -rf "$stage"; die "Downloaded archive did not contain DepotDownloader."; }
  chmod 755 "$stage/DepotDownloader"
  xattr -dr com.apple.quarantine "$stage" 2>/dev/null || true
  mv -f "$stage/DepotDownloader" "$bo7_dd_bin" || { rm -rf "$stage"; return 1; }
  rm -rf "$stage"
  return 0
}

bo7_stop() {
  pkill -TERM -f 'KronosLauncher\.exe' 2>/dev/null || true
  pkill -TERM -f 'cod25-cod\.exe' 2>/dev/null || true
  if [ -d "$bo7_native_prefix" ]; then
    if [ -x "$bo7_native_engine/bin/wineserver" ]; then
      WINEPREFIX="$bo7_native_prefix" "$bo7_native_engine/bin/wineserver" -k 2>/dev/null || true
    elif [ -x "$home/engine/bin/wineserver" ]; then
      WINEPREFIX="$bo7_native_prefix" "$home/engine/bin/wineserver" -k 2>/dev/null || true
    fi
  fi
  if [ -x "$kit/tools/displaymode" ]; then
    pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || true
    local _i
    for _i in $(seq 1 25); do
      pgrep -qf '/tools/displaymode [0-9]' 2>/dev/null || break
      sleep 0.15
    done
    env -u DYLD_INSERT_LIBRARIES "$kit/tools/displaymode" restore-gamma 2>/dev/null || true
    env -u DYLD_INSERT_LIBRARIES "$kit/tools/displaymode" restore >> "$home/logs/displaymode.log" 2>&1 || true
  fi
}

bo7_ensure_launcher_exe() {   # <dir>
  local d=$1
  [ -d "$d" ] || return 0
  if [ ! -f "$d/KronosLauncher.exe" ] && [ -f "$kit/payload/bo7/KronosLauncher.exe" ]; then
    cp -f "$kit/payload/bo7/KronosLauncher.exe" "$d/KronosLauncher.exe"
  fi
}

bo7_gptk4_bin() {
  local fw=${1:-$bo7_gptk4_fw}
  if [ -f "$fw/Versions/A/D3DMetal" ]; then
    printf '%s\n' "$fw/Versions/A/D3DMetal"
  elif [ -f "$fw/D3DMetal" ]; then
    printf '%s\n' "$fw/D3DMetal"
  fi
}

bo7_gptk4_detect_version() {
  local bin=$1 ver=""
  [ -f "$bin" ] || return 0
  ver=$(/usr/bin/strings "$bin" 2>/dev/null | awk '/PROJECT:D3DMetal-/ { sub(/.*PROJECT:/, ""); print; exit }')
  printf '%s\n' "$ver"
}

bo7_gptk4_installed_version() {
  local bin
  bin=$(bo7_gptk4_bin)
  [ -n "$bin" ] || return 0
  if [ -f "$bo7_gptk4_dir/VERSION" ]; then
    tr -d '\r\n' < "$bo7_gptk4_dir/VERSION"
    printf '\n'
    return 0
  fi
  bo7_gptk4_detect_version "$bin"
}

bo7_attach_dmg_ro() {   # <dmg> <mountpoint>
  local dmg=$1 mnt=$2
  # Apple's inner GPTK DMG contains a software license agreement prompt ("Agree Y/N?").
  # Use diskutil image attach on macOS 26+ (with hdiutil fallback for macOS 15), avoiding
  # SIGPIPE under pipefail when feeding 'Y' to the SLA prompt.
  if diskutil image attach --help >/dev/null 2>&1; then
    (set +o pipefail; printf 'Y\nY\nY\n' | diskutil image attach --readOnly --mountOptions nobrowse --mountPoint "$mnt" "$dmg" >/dev/null 2>&1) && return 0
  fi
  (set +o pipefail; printf 'Y\nY\nY\n' | PAGER=cat hdiutil attach -readonly -nobrowse -mountpoint "$mnt" "$dmg" >/dev/null 2>&1) && return 0
  return 1
}

bo7_detach_dmg() {   # <mountpoint>
  local mnt=$1
  [ -n "$mnt" ] && [ -d "$mnt" ] || return 0
  diskutil unmount force "$mnt" >/dev/null 2>&1 || hdiutil detach -force "$mnt" >/dev/null 2>&1 || true
}

bo7_import_gptk4() {   # <dmg-or-framework-path>
  local src=${1:-}
  [ -n "$src" ] && [ -e "$src" ] || die "Choose a valid Apple Game Porting Toolkit 4 .dmg or D3DMetal.framework."
  local mnt_outer="" mnt_inner="" fw_src="" inner_dmg="" bin="" ver="" stage=""
  cleanup_gptk_mounts() {
    [ -n "${mnt_inner:-}" ] && { bo7_detach_dmg "$mnt_inner"; rmdir "$mnt_inner" 2>/dev/null || true; }
    [ -n "${mnt_outer:-}" ] && { bo7_detach_dmg "$mnt_outer"; rmdir "$mnt_outer" 2>/dev/null || true; }
  }
  trap cleanup_gptk_mounts EXIT

  if [ -d "$src" ]; then
    if [ -n "$(bo7_gptk4_bin "$src")" ]; then
      fw_src="$src"
    else
      fw_src=$(find "$src" -maxdepth 4 -name "D3DMetal.framework" -type d -print -quit 2>/dev/null || true)
    fi
    [ -n "$fw_src" ] || die "Could not find D3DMetal.framework inside \"$src\"."
  else
    step "Mounting Apple Game Porting Toolkit disk image…"
    mnt_outer=$(mktemp -d "${TMPDIR:-/tmp}/sil-gptk-outer.XXXXXX") || die "Could not create temporary mount folder."
    bo7_attach_dmg_ro "$src" "$mnt_outer" || die "Could not mount \"$(basename "$src")\". Make sure the download completed and is a valid Apple GPTK .dmg."

    fw_src=$(find "$mnt_outer" -maxdepth 4 -name "D3DMetal.framework" -type d -print -quit 2>/dev/null || true)
    if [ -z "$fw_src" ]; then
      inner_dmg=$(find "$mnt_outer" -maxdepth 2 -name "*.dmg" -type f -print -quit 2>/dev/null || true)
      [ -n "$inner_dmg" ] || die "That .dmg does not contain Apple's Game Porting Toolkit (D3DMetal.framework or Evaluation environment .dmg not found)."
      step "Mounting $(basename "$inner_dmg")…"
      mnt_inner=$(mktemp -d "${TMPDIR:-/tmp}/sil-gptk-inner.XXXXXX") || die "Could not create inner temporary mount folder."
      bo7_attach_dmg_ro "$inner_dmg" "$mnt_inner" || die "Could not mount \"$(basename "$inner_dmg")\"."
      fw_src=$(find "$mnt_inner" -maxdepth 5 -name "D3DMetal.framework" -type d -print -quit 2>/dev/null || true)
    fi
    [ -n "$fw_src" ] || die "D3DMetal.framework was not found inside the disk image."
  fi

  bin=$(bo7_gptk4_bin "$fw_src")
  [ -n "$bin" ] && [ -f "$bin" ] || die "D3DMetal binary is missing inside D3DMetal.framework."
  if ! /usr/bin/lipo -archs "$bin" 2>/dev/null | grep -qw x86_64; then
    die "D3DMetal.framework does not contain an x86_64 binary."
  fi
  ver=$(bo7_gptk4_detect_version "$bin")
  case "$ver" in
    D3DMetal-4.*) ;;
    D3DMetal-*)
      die "Detected $ver, but Black Ops 7 requires Apple Game Porting Toolkit 4.0 (D3DMetal 4.x)."
      ;;
    *)
      die "Unrecognized D3DMetal.framework binary (missing D3DMetal version signature)."
      ;;
  esac

  step "Importing Apple $ver into Siliconium…"
  mkdir -p "$bo7_gptk4_dir" || die "Could not create $bo7_gptk4_dir."
  stage="$bo7_gptk4_dir/D3DMetal.framework.tmp.$$"
  rm -rf "$stage"
  /usr/bin/ditto "$fw_src" "$stage" || { rm -rf "$stage"; die "Failed to copy D3DMetal.framework."; }
  xattr -dr com.apple.quarantine "$stage" 2>/dev/null || true
  rm -rf "$bo7_gptk4_fw"
  mv -f "$stage" "$bo7_gptk4_fw" || { rm -rf "$stage"; die "Failed to finalize D3DMetal.framework install."; }

  # Also stage Apple's sibling libd3dshared.dylib and GPTK 4 Wine DLLs for Native Rosetta 2 BO7
  local fw_parent lib_root shared_src="" wine_src="" stage_ext="" stage_wine=""
  fw_parent=$(dirname "$fw_src")
  lib_root=$(dirname "$fw_parent")
  [ -f "$fw_parent/libd3dshared.dylib" ] && shared_src="$fw_parent/libd3dshared.dylib"
  if [ -z "$shared_src" ] && [ -n "${mnt_inner:-}" ]; then
    shared_src=$(find "$mnt_inner" -maxdepth 5 -name "libd3dshared.dylib" -type f -print -quit 2>/dev/null || true)
  fi
  if [ -z "$shared_src" ] && [ -n "${mnt_outer:-}" ]; then
    shared_src=$(find "$mnt_outer" -maxdepth 5 -name "libd3dshared.dylib" -type f -print -quit 2>/dev/null || true)
  fi
  if [ -n "$shared_src" ] && [ -f "$shared_src" ]; then
    stage_ext="$bo7_gptk4_dir/external.tmp.$$"
    rm -rf "$stage_ext" && mkdir -p "$stage_ext"
    if /usr/bin/ditto "$shared_src" "$stage_ext/libd3dshared.dylib"; then
      ln -sfn "../D3DMetal.framework" "$stage_ext/D3DMetal.framework"
      xattr -dr com.apple.quarantine "$stage_ext" 2>/dev/null || true
      rm -rf "$bo7_gptk4_dir/external"
      mv -f "$stage_ext" "$bo7_gptk4_dir/external" || rm -rf "$stage_ext"
    else
      rm -rf "$stage_ext"
    fi
  fi
  [ -d "$lib_root/wine/x86_64-windows" ] && wine_src="$lib_root/wine"
  if [ -z "$wine_src" ] && [ -n "${mnt_inner:-}" ]; then
    wine_src=$(find "$mnt_inner" -maxdepth 5 -path '*/wine/x86_64-windows' -type d -print -quit 2>/dev/null || true)
    [ -n "$wine_src" ] && wine_src=$(dirname "$wine_src")
  fi
  if [ -z "$wine_src" ] && [ -n "${mnt_outer:-}" ]; then
    wine_src=$(find "$mnt_outer" -maxdepth 5 -path '*/wine/x86_64-windows' -type d -print -quit 2>/dev/null || true)
    [ -n "$wine_src" ] && wine_src=$(dirname "$wine_src")
  fi
  if [ -n "$wine_src" ] && [ -d "$wine_src/x86_64-windows" ]; then
    stage_wine="$bo7_gptk4_dir/wine.tmp.$$"
    rm -rf "$stage_wine"
    if /usr/bin/ditto "$wine_src" "$stage_wine"; then
      xattr -dr com.apple.quarantine "$stage_wine" 2>/dev/null || true
      rm -rf "$bo7_gptk4_dir/wine"
      mv -f "$stage_wine" "$bo7_gptk4_dir/wine" || rm -rf "$stage_wine"
    else
      rm -rf "$stage_wine"
    fi
  fi

  printf '%s\n' "$ver" > "$bo7_gptk4_dir/VERSION"

  cleanup_gptk_mounts
  trap - EXIT
  step "Apple GPTK 4 ready ($ver)"
}

bo7_has_gptk4_native() {
  [ -n "$(bo7_gptk4_bin)" ] &&
    [ -f "$bo7_gptk4_dir/external/libd3dshared.dylib" ] &&
    [ -f "$bo7_gptk4_dir/wine/x86_64-windows/d3d12.dll" ] &&
    [ -f "$kit/payload/bo7/native-wine/x86_64-unix/ntdll.so" ]
}

bo7_ensure_native_engine() {
  local base="$home/engine"
  if [ ! -x "$base/lib/wine/x86_64-unix/wine" ] || [ ! -x "$base/bin/wineserver" ]; then
    step "Installing Siliconium Wine engine (one-time setup)"
    /bin/bash "$kit/install-engine.sh" || die "Could not install Siliconium Wine engine."
  fi

  local native_payload="$kit/payload/bo7/native-wine"
  local shared_lib="$bo7_gptk4_dir/external/libd3dshared.dylib"
  local sig
  sig=$({
    cat "$base/siliconium.version" 2>/dev/null || true
    cat "$bo7_gptk4_dir/VERSION" 2>/dev/null || true
    printf '%s\n%s\n' "$base" "$bo7_gptk4_dir"
    /usr/bin/shasum -a 256 \
      "$base/lib/wine/x86_64-unix/wine" \
      "$native_payload/x86_64-unix"/* \
      "$native_payload/x86_64-windows"/* \
      "$shared_lib" \
      "$bo7_gptk4_dir/wine/x86_64-windows"/*.dll 2>/dev/null || true
  } | /usr/bin/shasum -a 256 | awk '{print $1}')

  if [ -x "$bo7_native_engine/lib/wine/x86_64-unix/wine" ] &&
     [ "$(cat "$bo7_native_engine/.sil-native-sig" 2>/dev/null || true)" = "$sig" ]; then
    return 0
  fi

  step "Staging Native Rosetta 2 Wine 11.0 + Apple GPTK 4 engine for Black Ops 7"
  local stage="$bo7_native_engine.tmp.$$"
  rm -rf "$stage"
  mkdir -p "$stage/lib/wine/x86_64-unix" "$stage/lib/wine/x86_64-windows" ||
    die "Could not create BO7 native engine staging folder."

  ln -sfn "$base/bin" "$stage/bin"
  ln -sfn "$base/lib64" "$stage/lib64"
  [ -e "$base/licenses" ] && ln -sfn "$base/licenses" "$stage/licenses"
  [ -e "$base/share" ] && ln -sfn "$base/share" "$stage/share"
  [ -e "$base/lib/wine/i386-windows" ] && ln -sfn "$base/lib/wine/i386-windows" "$stage/lib/wine/i386-windows"

  local f bn
  for f in "$base/lib/wine/x86_64-unix"/*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    bn=$(basename "$f")
    ln -sfn "$f" "$stage/lib/wine/x86_64-unix/$bn"
  done
  for f in "$base/lib/wine/x86_64-windows"/*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    bn=$(basename "$f")
    ln -sfn "$f" "$stage/lib/wine/x86_64-windows/$bn"
  done

  # Copy the 14 KB wine loader itself so realpath(argv[0]) stays inside bo7-native-engine
  # and loads our patched ntdll.so / winecoreaudio.so instead of the base engine's copy.
  rm -f "$stage/lib/wine/x86_64-unix/wine"
  cp -f "$base/lib/wine/x86_64-unix/wine" "$stage/lib/wine/x86_64-unix/wine"
  chmod 755 "$stage/lib/wine/x86_64-unix/wine"

  # Overlay open-source BO7-patched Wine 11.0 modules (TASK_VM_INFO phys_footprint fix,
  # Randgrid/ci support, user32/ntoskrnl/winhttp/coreaudio patches).
  for f in "$native_payload/x86_64-unix"/*; do
    [ -f "$f" ] || continue
    bn=$(basename "$f")
    rm -f "$stage/lib/wine/x86_64-unix/$bn"
    cp -f "$f" "$stage/lib/wine/x86_64-unix/$bn"
    chmod 755 "$stage/lib/wine/x86_64-unix/$bn"
  done
  for f in "$native_payload/x86_64-windows"/*; do
    [ -f "$f" ] || continue
    bn=$(basename "$f")
    rm -f "$stage/lib/wine/x86_64-windows/$bn"
    cp -f "$f" "$stage/lib/wine/x86_64-windows/$bn"
  done

  # Overlay user's locally imported Apple GPTK 4 DLLs and libd3dshared.dylib symlinks.
  for f in "$bo7_gptk4_dir/wine/x86_64-windows"/*.dll; do
    [ -f "$f" ] || continue
    bn=$(basename "$f")
    rm -f "$stage/lib/wine/x86_64-windows/$bn"
    cp -f "$f" "$stage/lib/wine/x86_64-windows/$bn"
  done
  if [ -f "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" ]; then
    rm -f "$stage/lib/wine/x86_64-windows/nvngx.dll" "$stage/lib/wine/x86_64-windows/_nvngx.dll"
    cp -f "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$stage/lib/wine/x86_64-windows/nvngx.dll"
    cp -f "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$stage/lib/wine/x86_64-windows/_nvngx.dll"
  fi
  for bn in d3d10.so d3d11.so d3d12.so d3d12core.so dxgi.so nvapi64.so nvngx.so nvngx-on-metalfx.so; do
    ln -sfn "$shared_lib" "$stage/lib/wine/x86_64-unix/$bn"
  done

  xattr -dr com.apple.quarantine "$stage" 2>/dev/null || true
  printf '%s\n' "$sig" > "$stage/.sil-native-sig"
  rm -rf "$bo7_native_engine"
  mv -f "$stage" "$bo7_native_engine" || { rm -rf "$stage"; die "Could not finalize BO7 native engine."; }
  return 0
}

bo7_sync_shadercache_dir() {   # <cod25_root> <gfx_backend>
  local cod25_root=$1 gfx_backend=$2
  local bo7_sc="$cod25_root/shadercache"
  local bo7_sc_marker="$bo7_sc/.sil-backend"
  local bo7_sc_cur
  bo7_sc_cur=$(cat "$bo7_sc_marker" 2>/dev/null || true)
  if [ "$bo7_sc_cur" != "$gfx_backend" ]; then
    if [ -d "$bo7_sc" ]; then
      if [ -n "$bo7_sc_cur" ] && [ ! -e "${bo7_sc}.${bo7_sc_cur}" ]; then
        mv "$bo7_sc" "${bo7_sc}.${bo7_sc_cur}" 2>/dev/null || true
      elif [ -z "$bo7_sc_cur" ] && [ ! -e "${bo7_sc}.legacy" ]; then
        mv "$bo7_sc" "${bo7_sc}.legacy" 2>/dev/null || true
      else
        # Never delete BO7's own PSO cache (.psolib / ppsod.dat): set it aside.
        mv "$bo7_sc" "${bo7_sc}.preserved-$(date +%Y%m%d%H%M%S)" 2>/dev/null || true
      fi
    fi
    if [ -d "${bo7_sc}.${gfx_backend}" ] && [ ! -e "$bo7_sc" ]; then
      mv "${bo7_sc}.${gfx_backend}" "$bo7_sc" 2>/dev/null || true
    fi
    mkdir -p "$bo7_sc"
    printf '%s\n' "$gfx_backend" > "$bo7_sc_marker" 2>/dev/null || true
  fi
}

bo7_launch_native() {   # <bo7_dir> <cod25_root>
  local bo7_dir=$1 cod25_root=$2
  bo7_ensure_native_engine || die "Could not prepare Native Rosetta 2 + GPTK 4 engine."
  mkdir -p "$bo7_native_prefix" "$bo7_native_cache" "$bo7_logs"

  # Never leak Bridgeplay DYLD_INSERT_LIBRARIES or base engine CX_ROOT into BO7 native
  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN CX_ROOT

  export WINEPREFIX="$bo7_native_prefix"
  export WINELOADER="$bo7_native_engine/lib/wine/x86_64-unix/wine"
  export WINESERVER="$bo7_native_engine/bin/wineserver"
  export WINEDLLPATH="$bo7_native_engine/lib/wine"
  export WINEARCH=win64
  export WINEESYNC=1
  export WINEMSYNC=1
  export ROSETTA_ADVERTISE_AVX=1
  export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
  export GST_PLUGIN_SYSTEM_PATH_1_0="$bo7_native_engine/lib64/gstreamer-1.0"
  export GST_PLUGIN_PATH_1_0=""
  export GST_REGISTRY_1_0="$bo7_native_cache/gstreamer-registry.bin"
  export WINEDLLOVERRIDES="winemenubuilder.exe=d;dxdiag.exe=d;ci=n;xinput9_1_0=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,dxgi=b"
  export WINEDEBUG="${WINEDEBUG:--all}"

  # 1. Initialize isolated Native Rosetta 2 Wine 11.0 prefix (first launch only)
  if [ ! -f "$bo7_native_prefix/system.reg" ] || [ ! -d "$bo7_native_prefix/drive_c/windows/system32" ]; then
    step "Preparing isolated Native Rosetta 2 prefix for Black Ops 7 (one-time setup)"
    WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$WINELOADER" wineboot --init < /dev/null > "$home/logs/bo7-native-wineboot.log" 2>&1 ||
      die "Failed to initialize Black Ops 7 native Wine prefix (see logs/bo7-native-wineboot.log)."
    "$WINESERVER" -w 2>/dev/null || true
  fi

  # Keep Documents prefix-local so macOS TCC never blocks BO7 configs
  local udir
  for udir in "$bo7_native_prefix/drive_c/users"/*; do
    [ -d "$udir" ] || continue
    case "${udir##*/}" in Public) continue ;; esac
    if [ -L "$udir/Documents" ]; then
      rm -f "$udir/Documents" && mkdir -p "$udir/Documents/Call of Duty/players"
    elif [ ! -d "$udir/Documents" ]; then
      mkdir -p "$udir/Documents/Call of Duty/players"
    fi
  done

  # 2. Install ci.dll + GPTK 4 Windows DLLs into system32 (only when missing or changed)
  local sys32="$bo7_native_prefix/drive_c/windows/system32"
  mkdir -p "$sys32"
  local ci_src="$kit/payload/bo7/native-wine/x86_64-windows/ci.dll"
  if [ -f "$ci_src" ]; then
    cmp -s "$ci_src" "$sys32/ci.dll" 2>/dev/null || cp -f "$ci_src" "$sys32/ci.dll"
  fi
  local dll bn
  for dll in "$bo7_gptk4_dir/wine/x86_64-windows"/*.dll; do
    [ -f "$dll" ] || continue
    bn=$(basename "$dll")
    [ "$bn" = "nvngx-on-metalfx.dll" ] && continue
    cmp -s "$dll" "$sys32/$bn" 2>/dev/null || cp -f "$dll" "$sys32/$bn"
  done
  if [ -f "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" ]; then
    cmp -s "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/nvngx.dll" 2>/dev/null ||
      cp -f "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/nvngx.dll"
    cmp -s "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/_nvngx.dll" 2>/dev/null ||
      cp -f "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/_nvngx.dll"
  fi
  printf 'Echo is OFF\n' > "$bo7_native_prefix/drive_c/bo7-poke.on"

  # 3. Configure Wine Mac Driver (no RetinaMode / no CaptureDisplays / no gamma hijack),
  #    DllOverrides, Kronos GameDir, and 30 s TDR delay (cached by SHA-256).
  local win_cod25="Z:${cod25_root//\//\\}"
  local win_cod25_reg="${win_cod25//\\/\\\\}"
  local reg_file="$bo7_native_prefix/drive_c/bo7-native-setup.reg"
  cat > "$reg_file" <<REG
Windows Registry Editor Version 5.00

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

[HKEY_CURRENT_USER\Software\Kronos\Launcher]
"GameDir"="$win_cod25_reg"

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Control\GraphicsDrivers]
"HwSchMode"=dword:00000002
"TdrDelay"=dword:0000001e
"TdrDdiDelay"=dword:0000001e
REG
  local reg_sig
  reg_sig=$(/usr/bin/shasum -a 256 "$reg_file" | awk '{print $1}')
  if [ "$(cat "$bo7_native_prefix/.sil-bo7-native-reg-sig" 2>/dev/null || true)" != "$reg_sig" ]; then
    WINEDEBUG="-all,+err" "$WINELOADER" regedit 'C:\bo7-native-setup.reg' < /dev/null >> "$home/logs/bo7-native-wineboot.log" 2>&1 || true
    printf '%s\n' "$reg_sig" > "$bo7_native_prefix/.sil-bo7-native-reg-sig"
  fi
  rm -f "$reg_file"

  # 4. Hardware detection (Apple Silicon gen + GPU cores + RAM + P-cores) + display policy
  #    (NEVER 1280x720; ALWAYS auto-restore exact original display/HiDPI mode on exit!)
  local mem_gb gpu_cores pcores cpu_brand chip_gen gpu_weight gpu_score gpu_tier
  mem_gb=$(( $(sysctl -n hw.memsize 2>/dev/null || echo 17179869184) / 1073741824 ))
  case "$mem_gb" in ''|*[!0-9]*) mem_gb=16 ;; esac
  gpu_cores=$(ioreg -rd1 -c AGXAccelerator 2>/dev/null | awk -F= '/"gpu-core-count"/ {gsub(/[^0-9]/,"",$2); print $2; exit}')
  case "$gpu_cores" in ''|*[!0-9]*) gpu_cores=16 ;; esac
  pcores=$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || sysctl -n hw.physicalcpu 2>/dev/null || echo 8)
  case "$pcores" in ''|*[!0-9]*) pcores=8 ;; esac
  cpu_brand=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "Apple M1")
  chip_gen=$(printf '%s\n' "$cpu_brand" | sed -nE 's/.*Apple M([0-9]+).*/\1/p')
  case "$chip_gen" in ''|*[!0-9]*) chip_gen=1 ;; esac
  # Per-core GPU throughput weight (x10) across Apple Silicon generations:
  # M1=10, M2=12, M3=14 (Dynamic Caching), M4=16, M5+=19.
  if [ "$chip_gen" -ge 5 ]; then gpu_weight=19
  elif [ "$chip_gen" -eq 4 ]; then gpu_weight=16
  elif [ "$chip_gen" -eq 3 ]; then gpu_weight=14
  elif [ "$chip_gen" -eq 2 ]; then gpu_weight=12
  else gpu_weight=10; fi
  gpu_score=$(( gpu_cores * gpu_weight ))
  # Tier 1 (<240): M1/M2/M3/M4/M5 base, M1 Pro, M2 Pro -> 1080p, low latency, FG default OFF
  # Tier 2 (240..419): M1 Max, M2 Max 30c, M3 Pro 18c, M4 Pro, M5 Pro -> up to 1440p, Balanced/Medium
  # Tier 3 (>=420): M2 Max 38c, M3/M4/M5 Max & Ultra -> up to 1440p, Quality/High
  if [ "$gpu_score" -ge 420 ]; then gpu_tier=3
  elif [ "$gpu_score" -ge 240 ]; then gpu_tier=2
  else gpu_tier=1; fi

  local dm_bin="$kit/tools/displaymode"
  if [ -x "$dm_bin" ]; then
    # Clear any stale hold from an earlier crash before reading desktop size
    pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || true
    sleep 0.2
    env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
  fi
  local cur_w=1920 cur_h=1080 cur_hz=60
  if [ -x "$dm_bin" ]; then
    read -r cur_w cur_h cur_hz < <("$dm_bin" current 2>/dev/null || echo "1920 1080 60")
    case "$cur_w" in ''|*[!0-9]*) cur_w=1920 ;; esac
    case "$cur_h" in ''|*[!0-9]*) cur_h=1080 ;; esac
    case "$cur_hz" in ''|*[!0-9]*) cur_hz=60 ;; esac
  fi

  local target_res="" cfg_w="$cur_w" cfg_h="$cur_h"
  if [ -n "${BO7_RES:-}" ]; then
    target_res="$BO7_RES"
    if [ "$target_res" != "none" ]; then
      read -r cfg_w cfg_h <<< "$target_res"
    fi
  elif [ "${DISPLAY_MODE:-1}" = 0 ]; then
    target_res="none"
  else
    # Keep user's exact logical resolution at 1x (never downscale to 720p; cap >1080p logical
    # displays to 1920x1080 on Tier 1 Macs and 2560x1440 on Tier 2/3 Macs: M3/M4/M5 Pro, Max, Ultra).
    if [ "$gpu_tier" -lt 2 ] && [ "$cur_w" -gt 1920 ]; then
      cfg_w=1920; cfg_h=1080
    elif [ "$gpu_tier" -ge 2 ] && [ "$cur_w" -gt 2560 ]; then
      cfg_w=2560; cfg_h=1440
    fi
    target_res="$cfg_w $cfg_h"
  fi

  # 5. Apply one-time hardware-adaptive Gold visual/audio preset (preset-v3) and
  #    ALWAYS enforce critical stability/pacing/audio locks on every launch.
  /usr/bin/python3 -I - "$bo7_native_prefix" "$cfg_w" "$cfg_h" "$mem_gb" "$gpu_cores" "$pcores" "$gpu_tier" "$chip_gen" <<'PY' 2>/dev/null || true
import glob, os, re, sys
pfx, cfg_w, cfg_h = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
mem_gb, gpu_cores, pcores = int(sys.argv[4]), int(sys.argv[5]), int(sys.argv[6])
gpu_tier, chip_gen = int(sys.argv[7]), int(sys.argv[8])
preset_stamp = os.path.join(pfx, ".sil-bo7-native-preset-v3")
had_v2 = os.path.isfile(os.path.join(pfx, ".sil-bo7-native-preset-v2"))
apply_preset = not os.path.isfile(preset_stamp)

# Hardware-adaptive defaults (decoupled RAM tier + GPU generation/core tier + P-core tier):
# - <=20 GB unified RAM (16-18 GB): TextureQuality=2, VideoMemoryScaleMP=0.38, WorldStreaming=Low (avoids 15+ GB swap cliff)
# - 21-36 GB unified RAM (24-36 GB, e.g. M4/M5 Pro, Max): TextureQuality=1 (Normal), scale 0.60, WorldStreaming=High
# - >36 GB unified RAM (48-128+ GB Max/Ultra): TextureQuality=0 (High), scale 0.75, WorldStreaming=High
if mem_gb > 36:
    tex_q, vram_scale, world_stream = "0", "0.750000", "High"
elif mem_gb > 20:
    tex_q, vram_scale, world_stream = "1", "0.600000", "High"
else:
    tex_q, vram_scale, world_stream = "2", "0.380000", "Low"

gpu_upload_heaps = "true"

if gpu_tier >= 3:
    dlss_mode = "Maximum Quality"
    model_q, terrain_q = "High Quality", "High"
    shader_q, shadow_q, vol_q = "Default", "Medium", "QUALITY_MEDIUM"
    ao_q, part_q = "Low", "medium"
elif gpu_tier == 2:
    dlss_mode = "Balanced"
    model_q, terrain_q = "Medium Quality", "Medium"
    shader_q, shadow_q, vol_q = "Medium", "Low", "QUALITY_LOW"
    ao_q, part_q = "Off", "low"
else:
    dlss_mode = "Maximum Performance"
    model_q, terrain_q = "Low Quality", "Low"
    shader_q, shadow_q, vol_q = "Low", "Very_Low", "QUALITY_LOW"
    ao_q, part_q = "Off", "very low"

workers = "8" if pcores >= 12 else ("6" if pcores >= 8 else "4")

preset_kv = [
    ("Resolution", f"{cfg_w}x{cfg_h}"),
    ("WindowWidth", str(cfg_w)),
    ("WindowHeight", str(cfg_h)),
    ("DisplayMode", "Fullscreen borderless window"),
    ("PreferredDisplayMode", "Fullscreen borderless window"),
    ("VSync", "disabled"),
    ("AATechniquePreferredMP", "DLSS"),
    ("DLSSModeMP", "DLSS"),
    ("DLSSPerfModeMP", dlss_mode),
    ("DLSSSharpnessMP", "0.700000"),
    ("NvidiaReflex", "Enabled"),
    ("TextureQuality", tex_q),
    ("TextureFilter", "aniso 16x"),
    ("ModelQuality", model_q),
    ("TerrainQuality", terrain_q),
    ("WorldStreamingQuality", world_stream),
    ("ShaderQuality", shader_q),
    ("ShadowQuality", shadow_q),
    ("VolumetricQuality", vol_q),
    ("SSRQuality", "Off"),
    ("ScreenSpaceShadowQuality", "Off"),
    ("AmbientLightingQuality", ao_q),
    ("WeatherGridVolumesQuality", "Off"),
    ("WaterCausticsMode", "Off"),
    ("ParticleQuality", part_q),
    ("DepthOfField@0", "false"),
    ("DepthOfField@1", "Off"),
    ("BloodLimit", "true"),
    ("ShowBrass", "false"),
    ("GPUUploadHeaps", gpu_upload_heaps),
    ("VideoMemoryScaleMP", vram_scale),
    ("RendererWorkerCount", workers),
]
# Always enforced on every launch to prevent known BO7/D3DMetal crashes,
# MetalFX allocation thrashing (DynamicSceneResolution), AGX variant overflow (VRS),
# and broken surround/spatial audio routing.
always_kv = [
    ("DLSSFrameGeneration", "false"),
    ("FSRFrameInterpolation", "false"),
    ("Tessellation", "0_Off"),
    ("VSyncInMenu", "100%"),
    ("DisableHWChangeDetection", "true"),
    ("DynamicSceneResolution", "false"),
    ("VRS", "false"),
    ("HDR", "Off"),
    ("WindowsSonicEnable", "false"),
    ("AudioWantedChannelsNumber", "2"),
]
# Profile audio preset (applied once on fresh installs so Treyarch Mix / flat_cer doesn't
# bury 3D Zombies/explosion cues, without clobbering existing user choices on v2->v3 upgrades).
profile_preset_kv = [
    ("AudioMixPreset", "headphones"),
    ("ImmerseSpatialAudio", "false"),
    ("MonoSound", "false"),
    ("EffectsVolume", "1.000000"),
    ("VoiceVolume", "1.000000"),
    ("Volume", "1.000000"),
]
profile_upgrade_kv = [
    ("ImmerseSpatialAudio", "false"),
    ("MonoSound", "false"),
]

def apply_pairs(text, pairs):
    lines = text.splitlines()
    for k, v in pairs:
        pat = re.compile(rf'^({re.escape(k)}{"" if "@" in k else "@"}[^=]*=\s*)([^/]*?)(?=\s*(?://.*)?$)')
        out = []
        for l in lines:
            m = pat.match(l)
            if m:
                out.append(f"{m.group(1)}{v}{l[m.end():]}")
            else:
                out.append(l)
        lines = out
    return "\n".join(lines) + ("\n" if lines else "")

cfg_files = glob.glob(os.path.join(pfx, "drive_c/users/*/AppData/Local/Activision/Call of Duty/players/s.1.0.cod25.txt*"))
touched_any = False
for path in cfg_files:
    if path.endswith(".tmp"):
        continue
    try:
        orig = open(path, "r", encoding="utf-8", errors="replace").read()
    except OSError:
        continue
    txt = orig
    if apply_preset:
        txt = apply_pairs(txt, preset_kv)
    txt = apply_pairs(txt, always_kv)
    if txt != orig:
        tmp = path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(txt)
        os.replace(tmp, path)
    touched_any = True

if apply_preset:
    profile_files = glob.glob(os.path.join(pfx, "drive_c/users/*/AppData/Local/Activision/Call of Duty/players/*/g.cod25.1.0.l.txt*"))
    p_kv = profile_upgrade_kv if had_v2 else profile_preset_kv
    for path in profile_files:
        if path.endswith(".tmp"):
            continue
        try:
            orig = open(path, "r", encoding="utf-8", errors="replace").read()
        except OSError:
            continue
        txt = apply_pairs(orig, p_kv)
        if txt != orig:
            tmp = path + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                f.write(txt)
            os.replace(tmp, path)

if apply_preset and touched_any:
    try:
        with open(preset_stamp, "w", encoding="utf-8") as f:
            f.write(f"res={cfg_w}x{cfg_h} mem_gb={mem_gb} gpu_cores={gpu_cores} pcores={pcores}\n")
    except OSError:
        pass
PY

  # 6. Switch display to 1x target resolution BEFORE wineserver boots, with TRIPLE-REDUNDANT
  #    HiDPI auto-restore on exit (normal quit, Cmd+Q, Stop, or crash).
  local randgrid_sys=""
  if [ -f "$bo7_dir/Randgrid.sys" ]; then
    randgrid_sys="$bo7_dir/Randgrid.sys"
  elif [ -f "$cod25_root/Randgrid.sys" ]; then
    randgrid_sys="$cod25_root/Randgrid.sys"
  fi

  local use_launcher=0
  if [ "${BO7_USE_LAUNCHER:-1}" = 1 ] || [ ! -f "$cod25_root/cod25-cod.exe" ] || [ ! -f "$cod25_root/XINPUT9_1_0.dll" ] || [ -z "$randgrid_sys" ]; then
    use_launcher=1
  fi

  find_cod25_pid() {
    ps -axo pid=,command= 2>/dev/null | awk '
      {
        low = tolower($0)
        if (low ~ /cod25-cod\.exe/ && low !~ /cmd\.exe|start\.exe|codcrashhandler|kronoslauncher|awk/) {
          print $1
          exit
        }
      }'
  }

  local dm_pid="" dm_watch_pid=""
  cleanup_native_display() {
    if [ -n "${dm_watch_pid:-}" ] && kill -0 "$dm_watch_pid" 2>/dev/null; then
      kill -TERM "$dm_watch_pid" 2>/dev/null || true
      wait "$dm_watch_pid" 2>/dev/null || true
    fi
    if [ -n "${dm_pid:-}" ] && kill -0 "$dm_pid" 2>/dev/null; then
      kill -TERM "$dm_pid" 2>/dev/null || true
      wait "$dm_pid" 2>/dev/null || true
    fi
    if [ -x "$dm_bin" ]; then
      pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || true
      local _ri
      for _ri in $(seq 1 25); do
        pgrep -qf '/tools/displaymode [0-9]' 2>/dev/null || break
        sleep 0.15
      done
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore-gamma 2>/dev/null || true
    fi
  }
  trap cleanup_native_display EXIT INT TERM

  if [ "$use_launcher" = 0 ] && [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" $target_res $$ >> "$home/logs/displaymode.log" 2>&1 &
    dm_pid=$!
    local _dm_i
    for _dm_i in $(seq 1 30); do
      if env -u DYLD_INSERT_LIBRARIES "$dm_bin" info 2>/dev/null | grep -q 'desktop_kind=1x'; then
        break
      fi
      sleep 0.1
    done
  elif [ "$use_launcher" = 1 ] && [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    # Keep desktop crisp HiDPI while Kronos Launcher UI is open, then switch to 1x target_res
    # once cod25-cod.exe appears and hold a SINGLE displaymode instance across any transient
    # bootstrapper/child cod25-cod.exe PIDs until ALL cod25-cod.exe processes have exited.
    (
      _dm_child=""
      _dm_sentinel=""
      _dm_stop_children() {
        [ -n "${_dm_sentinel:-}" ] && kill -TERM "$_dm_sentinel" 2>/dev/null || true
        [ -n "${_dm_child:-}" ] && kill -TERM "$_dm_child" 2>/dev/null || true
        [ -n "${_dm_child:-}" ] && wait "$_dm_child" 2>/dev/null || true
        [ -n "${_dm_sentinel:-}" ] && wait "$_dm_sentinel" 2>/dev/null || true
        exit 0
      }
      trap _dm_stop_children TERM INT
      while true; do
        _cod_pid=$(find_cod25_pid)
        if [ -n "$_cod_pid" ]; then
          # Sentinel stays alive while any cod25-cod.exe is running (5 consecutive empty polls = 1.5s grace
          # so bootstrapper -> game handoffs never trigger a premature restore/re-switch).
          (
            _gone=0
            while [ "$_gone" -lt 5 ]; do
              if [ -n "$(find_cod25_pid)" ]; then
                _gone=0
              else
                _gone=$((_gone + 1))
              fi
              sleep 0.3
            done
          ) &
          _dm_sentinel=$!
          env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" $target_res "$_dm_sentinel" >> "$home/logs/displaymode.log" 2>&1 &
          _dm_child=$!
          wait "$_dm_sentinel" 2>/dev/null || true
          _dm_sentinel=""
          wait "$_dm_child" 2>/dev/null || true
          _dm_child=""
          env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
        fi
        sleep 0.25
      done
    ) &
    dm_watch_pid=$!
  fi

  # 7. Start persistent wineserver & Randgrid kernel driver service (clean env, BEFORE FrameGen)
  "$WINESERVER" -p 60 2>/dev/null || true
  if [ -n "$randgrid_sys" ]; then
    local win_randgrid="Z:${randgrid_sys//\//\\}"
    if ! "$WINELOADER" sc query lumen_randgrid_sat >/dev/null 2>&1; then
      "$WINELOADER" sc create lumen_randgrid_sat type= kernel start= demand binPath= "$win_randgrid" >/dev/null 2>&1 || true
    else
      "$WINELOADER" sc config lumen_randgrid_sat binPath= "$win_randgrid" >/dev/null 2>&1 || true
    fi
    if ! "$WINELOADER" sc query lumen_randgrid_sat 2>/dev/null | grep -q "RUNNING"; then
      "$WINELOADER" sc start lumen_randgrid_sat >/dev/null 2>&1 || true
      sleep 1
    fi
  fi

  # 8. Export Apple GPTK 4 (Metal 3 + MetalFX Temporal) + D3DMetal IR compiler optimizations
  #    (disabling redundant software bounds/NaN/Inf/invariance passes cuts GPU register spills
  #    by ~44%, halves the heaviest fragment pass, and boosts GPU utilization + real FPS on
  #    Apple Silicon while preserving D3DM_LOD_BIAS=1 & D3DM_MIN_LOD_CLAMP=1 for textures).
  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$bo7_gptk4_dir/external/libd3dshared.dylib"
  export D3DM_EXE_OVERRIDE="KronosBO7-native-poc"
  export D3DM_MTL4="${BO7_D3DM_MTL4:-0}"
  export D3DM_SUPPORT_DXR="${D3DM_SUPPORT_DXR:-0}"
  export D3DM_ENABLE_METALFX="${BO7_METALFX:-1}"
  export D3DM_NVNGX_PATH="C:\\windows\\system32"
  export D3DM_BOUNDS_CHECK="${BO7_D3DM_BOUNDS_CHECK:-0}"
  export D3DM_SAMPLE_NAN_TO_ZERO="${BO7_D3DM_SAMPLE_NAN_TO_ZERO:-0}"
  export D3DM_FLUSH_POS_INF_TO_NAN="${BO7_D3DM_FLUSH_POS_INF_TO_NAN:-0}"
  export D3DM_POSITION_INVARIANCE="${BO7_D3DM_POSITION_INVARIANCE:-0}"
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${BO7_HUD:-0}}"

  # Default Bridgeplay 2x FrameGen OFF on Tier 1 Macs (M1/M2 base/Pro where sub-30 FPS
  # adds +50 ms latency & fast-motion skips); ON on Tier 2/3 Macs (M3/M4/M5 Pro, Max, Ultra).
  local fg_default="0"
  [ "$gpu_tier" -ge 2 ] && fg_default="2"
  local fg_mode="${BO7_FRAMEGEN:-$fg_default}"
  local fg_dylib="$kit/payload/bo7/libbo7-framegen-x86_64.dylib"
  local audio_dylib="$kit/payload/bo7/libbo7-rosetta-audio-x86_64.dylib"
  local audio_insert=""
  if [ "${BO7_ROSETTA_AUDIO_FIX:-1}" != "0" ] && [ -f "$audio_dylib" ]; then
    audio_insert="$audio_dylib"
  fi
  local fg_label="OFF"
  if [ "$fg_mode" != "0" ] && [ "$fg_mode" != "off" ] && [ -f "$fg_dylib" ]; then
    unset D3DM_MAX_FPS
    export DYLD_INSERT_LIBRARIES="${fg_dylib}${audio_insert:+:$audio_insert}"
    export NOTPROTON_FRAMEGEN="$fg_mode"
    export NOTPROTON_FRAMEGEN_EXE="cod25-cod.exe"
    export NOTPROTON_FRAMEGEN_ENGINE="${BO7_FG_ENGINE:-own}"
    local fg_default_quality="performance"
    [ "$gpu_tier" -ge 2 ] && fg_default_quality="balanced"
    export NOTPROTON_FRAMEGEN_QUALITY="${BO7_FG_QUALITY:-$fg_default_quality}"
    export NOTPROTON_FRAMEGEN_UI="${BO7_FG_UI:-1}"
    export NOTPROTON_FRAMEGEN_FALLBACK="${BO7_FG_FALLBACK:-1}"
    fg_label="${fg_mode}x/${NOTPROTON_FRAMEGEN_ENGINE}/${NOTPROTON_FRAMEGEN_QUALITY}"
  else
    if [ -n "$audio_insert" ]; then
      export DYLD_INSERT_LIBRARIES="$audio_insert"
    else
      unset DYLD_INSERT_LIBRARIES
    fi
    unset NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
    if [ -n "${BO7_MAX_FPS:-}" ]; then
      export D3DM_MAX_FPS="$BO7_MAX_FPS"
    else
      unset D3DM_MAX_FPS
    fi
  fi

  local session_log="$bo7_logs/$(date +%Y%m%dT%H%M%S)-native-$$.log"
  local bo7_log="$home/logs/bo7-kronos.log"
  local gptk4_ver
  gptk4_ver=$(bo7_gptk4_installed_version)
  printf '%s\n' "--- $(date) Black Ops 7 [Native Rosetta 2 + Wine 11.0 + Apple GPTK 4 (${gptk4_ver}) + Bridgeplay FG=${fg_label}] dir=$bo7_dir cod25=$cod25_root res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p metalfx=${D3DM_ENABLE_METALFX} launcher=${use_launcher}" >> "$bo7_log"
  printf 'session log: %s\n' "$session_log" >> "$bo7_log"

  local rc=0
  if [ "$use_launcher" = 1 ]; then
    step "Opening Kronos Launcher (Native Rosetta 2 + GPTK 4 + Bridgeplay ${fg_label})…"
    rm -f "$cod25_root/__cod25-cod" "$bo7_dir/__cod25-cod"
    cd "$bo7_dir" || exit 1
    "$WINELOADER" "Z:${bo7_dir//\//\\}\\KronosLauncher.exe" > "$session_log" 2>&1 || rc=$?
    # If Kronos Launcher exits while cod25-cod.exe is still launching or running, keep
    # Randgrid, wineserver, and the displaymode watcher alive until the game finishes.
    local _wait_i=0 _live_cod=""
    while true; do
      _live_cod=$(ps -axo pid=,command= 2>/dev/null | awk '
        {
          low = tolower($0)
          if (low ~ /cod25-cod\.exe/ && low !~ /codcrashhandler|kronoslauncher|awk/) {
            print $1
            exit
          }
        }')
      if [ -n "$_live_cod" ]; then
        _wait_i=1
        sleep 1
      elif [ "$_wait_i" = 0 ]; then
        _wait_i=1
        sleep 0.5
      else
        break
      fi
    done
  else
    step "Launching Black Ops 7 (Native Rosetta 2 + GPTK 4 + Bridgeplay ${fg_mode}x)…"
    rm -f "$cod25_root/__cod25-cod" "$bo7_dir/__cod25-cod"
    cd "$cod25_root" || exit 1
    "$WINELOADER" "Z:${cod25_root//\//\\}\\cod25-cod.exe" hdeyguxs3zaumvlgvybm2vyc > "$session_log" 2>&1 || rc=$?
  fi

  # 9. Cleanly stop Randgrid & persistent wineserver, then restore HiDPI display immediately
  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
  "$WINELOADER" sc stop lumen_randgrid_sat >/dev/null 2>&1 || true
  sleep 0.2
  "$WINESERVER" -k 2>/dev/null || true
  cleanup_native_display
  trap - EXIT INT TERM

  # Exit codes 0, 137 (Command-Q SIGKILL), and 143 (Siliconium Stop SIGTERM) are clean exits
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 137 ] && [ "$rc" -ne 143 ]; then
    die "Black Ops 7 exited unexpectedly (code $rc). See logs/bo7-kronos/$(basename "$session_log")."
  fi
  return 0
}

case "${1:-}" in
status)
  dir=$(bo7_resolve_dir 2>/dev/null || true)
  def_dir=$(bo7_default_install_dir)
  cached_user=$(/usr/bin/python3 -I -c '
import sys
sys.path.insert(0, sys.argv[1])
import importlib.util
spec = importlib.util.spec_from_file_location("bo7depot", sys.argv[2])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
print(mod.detect_cached_username(sys.argv[3]))
' "$kit/tools" "$kit/tools/bo7-depot.py" "$bo7_dd_xdg" 2>/dev/null || true)
  has_token=no
  [ -n "$cached_user" ] && has_token=yes
  if [ -z "$cached_user" ]; then
    cached_user=$(bo7_detect_steam_login_user)
  fi

  gptk4_state=missing
  gptk4_ver=""
  if [ -n "$(bo7_gptk4_bin)" ]; then
    gptk4_state=installed
    gptk4_ver=$(bo7_gptk4_installed_version)
  fi

  /usr/bin/python3 -I - "$dir" "$def_dir" "$cached_user" "$has_token" "$bo7_dd_bin" "$gptk4_state" "$gptk4_ver" <<'PY'
import json, os, sys

install_dir, def_dir, cached_user, has_token, dd_bin, gptk4_state, gptk4_ver = sys.argv[1:8]

packs_done = set()
langs_done = []
installed = False
gamedir = ""

if install_dir and os.path.isdir(install_dir):
    pack_file = os.path.join(install_dir, ".siliconium-bo7-packs.json")
    if os.path.isfile(pack_file):
        try:
            st = json.load(open(pack_file, "r", encoding="utf-8"))
            packs_done = set(st.get("packs", []))
            langs_done = list(st.get("languages", []))
            if packs_done or st.get("depots"):
                installed = True
        except Exception:
            pass
    cod25 = os.path.join(install_dir, "cod25")
    if os.path.isdir(cod25):
        gamedir = cod25
        # Consider installed if cod25 has game files (e.g. user located an existing BO7 folder)
        try:
            entries = [e for e in os.listdir(cod25) if not e.startswith(".")]
            if entries:
                installed = True
        except OSError:
            pass
    elif os.path.isfile(os.path.join(install_dir, "cod25-cod.exe")):
        gamedir = install_dir
        installed = True
    elif os.path.isdir(os.path.join(install_dir, "main")) and os.path.isdir(os.path.join(install_dir, "Data")):
        gamedir = install_dir
        installed = True

core_order = [("Campaign", "campaign"), ("Multiplayer", "multiplayer"), ("Zombies", "zombies"), ("Warzone", "warzone")]
everything = ("everything" in packs_done) or all(k in packs_done for _, k in core_order)
# If user located an existing folder without .siliconium-bo7-packs.json, don't fake individual pack flags
parts_str = ",".join(f"{label}:{'installed' if k in packs_done else 'missing'}" for label, k in core_order)

print(f"state={'installed' if installed else 'missing'}")
print(f"folder={install_dir}")
print(f"gamedir={gamedir}")
print(f"everything={'yes' if everything else 'no'}")
print(f"packs={parts_str}")
print(f"langs={','.join(langs_done)}")
print(f"cached_user={cached_user}")
print(f"has_saved_token={has_token}")
print(f"depot_downloader={'installed' if os.path.isfile(dd_bin) else 'missing'}")
print(f"kronos_wine=missing")
print(f"gptk4={gptk4_state}")
print(f"gptk4_version={gptk4_ver}")
print(f"graphics=d3dmetal")
print(f"default_dir={def_dir}")
PY
  ;;

gptk-status)
  if [ -n "$(bo7_gptk4_bin)" ]; then
    printf 'gptk4=installed\n'
    printf 'gptk4_version=%s\n' "$(bo7_gptk4_installed_version)"
    printf 'gptk4_path=%s\n' "$bo7_gptk4_fw"
  else
    printf 'gptk4=missing\n'
    printf 'gptk4_version=\n'
    printf 'gptk4_path=%s\n' "$bo7_gptk4_fw"
  fi
  ;;

gptk-import)
  bo7_import_gptk4 "${2:-}"
  ;;

gptk-remove)
  rm -rf "$bo7_gptk4_dir"
  step "Removed locally imported Apple GPTK 4 framework"
  ;;

download)
  pack=${2:-}
  target_dir=${3:-}
  [ -n "$pack" ] || die "missing pack name (everything|campaign|multiplayer|zombies|warzone|lang:<key>)"
  [ -n "$target_dir" ] || target_dir=$(bo7_default_install_dir)
  shift 3 || shift $#

  mkdir -p "$target_dir" || die "Cannot create folder \"$target_dir\". Check permissions and try again."
  bo7_ensure_depotdownloader || die "Could not prepare Kronos Depot Downloader."
  bo7_save_setting "BO7_DIR" "$target_dir"
  bo7_ensure_launcher_exe "$target_dir"

  exec /usr/bin/python3 -I "$kit/tools/bo7-depot.py" \
    --dd "$bo7_dd_bin" \
    --pack "$pack" \
    --dir "$target_dir" \
    --work-dir "$bo7_dd_dir" \
    --xdg-data "$bo7_dd_xdg" \
    "$@"
  ;;

locate)
  target_dir=${2:-}
  [ -n "$target_dir" ] && [ -d "$target_dir" ] || die "Choose an existing Black Ops 7 folder."
  target_dir=$(cd -P -- "$target_dir" 2>/dev/null && pwd -P) || target_dir=${target_dir%/}
  # If the user selected the inner cod25/ folder directly and its parent looks like the BO7 root, link parent
  if [ "$(basename -- "$target_dir")" = "cod25" ] && [ -f "$(dirname -- "$target_dir")/KronosLauncher.exe" ]; then
    target_dir=$(dirname -- "$target_dir")
  fi
  if [ ! -d "$target_dir/cod25" ] && [ ! -f "$target_dir/cod25-cod.exe" ] && [ ! -f "$target_dir/KronosLauncher.exe" ] && [ ! -f "$target_dir/.siliconium-bo7-packs.json" ]; then
    die "That folder does not look like a Black Ops 7 installation (expected a cod25/ subfolder or cod25-cod.exe)."
  fi
  bo7_save_setting "BO7_DIR" "$target_dir"
  bo7_ensure_launcher_exe "$target_dir"
  step "Linked Black Ops 7 folder: $target_dir"
  ;;

clear-auth)
  rm -rf "$bo7_dd_xdg"
  mkdir -p "$bo7_dd_xdg" && chmod 700 "$bo7_dd_xdg"
  step "Cleared saved Depot Downloader Steam login"
  ;;

stop)
  bo7_stop
  ;;

launch)
  bo7_dir=$(bo7_resolve_dir 2>/dev/null || true)
  [ -n "$bo7_dir" ] && [ -d "$bo7_dir" ] ||
    die "Black Ops 7 is not downloaded yet. Click Download on Black Ops 7 in Steam Library first."

  bo7_ensure_launcher_exe "$bo7_dir"
  [ -f "$bo7_dir/KronosLauncher.exe" ] || die "KronosLauncher.exe is missing from $bo7_dir."

  # Shared pre-launch checks (sparse cleanup, Carry-Forward guard, shader cache)
  /usr/bin/python3 -I "$kit/tools/bo7-depot.py" --dir "$bo7_dir" --cleanup-sparse 2>/dev/null || true
  # If Warzone (wz25.xpak) is not installed, KronosLauncher greys out the Carry-Forward
  # toggle in its UI but leaves stale "carryForward": true in cod25/kronos/settings.json,
  # causing XINPUT9_1_0.dll to force-load global_stream_cfwd_mp and crash Zombies with
  # DEV ERROR 0x4456CDC6. Only touch it when wz25.xpak is absent; Warzone/Everything
  # installs keep full user control of Carry-Forward.
  /usr/bin/python3 -I - "$bo7_dir" <<'PY' 2>/dev/null || true
import json, os, sys
bo7_dir = sys.argv[1]
cod25 = os.path.join(bo7_dir, "cod25")
if not os.path.isdir(cod25):
    cod25 = bo7_dir
wz_xpak = os.path.join(cod25, "wz25.xpak")
has_wz = False
try:
    st = os.stat(wz_xpak)
    has_wz = (st.st_size > 0 and st.st_blocks > 0)
except OSError:
    has_wz = False
cfg_path = os.path.join(cod25, "kronos", "settings.json")
if not has_wz and os.path.isfile(cfg_path):
    with open(cfg_path, "r", encoding="utf-8") as f:
        data = json.load(f)
    game = data.setdefault("game", {})
    changed = False
    if game.get("carryForward") is not False:
        game["carryForward"] = False
        changed = True
    if game.get("bo6Operators") is True:
        game["bo6Operators"] = False
        changed = True
    if changed:
        tmp = cfg_path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=4)
            f.write("\n")
        os.replace(tmp, cfg_path)
PY

  cod25_root="$bo7_dir"
  [ -d "$bo7_dir/cod25" ] && cod25_root="$bo7_dir/cod25"

  # Apple Game Porting Toolkit 4 (D3DMetal 4) + Native Rosetta 2 + Wine 11.0 + Bridgeplay 2x FG
  bo7_has_gptk4_native ||
    die "Apple Game Porting Toolkit 4 (D3DMetal 4) is required for Call of Duty: Black Ops 7. Click Setup GPTK 4 on the Black Ops 7 row or in Settings to import your Apple Developer GPTK 4 .dmg."

  bo7_sync_shadercache_dir "$cod25_root" "d3dmetal"
  bo7_launch_native "$bo7_dir" "$cod25_root"
  exit $?
  ;;

*)
  die "usage: bo7-kronos.sh status | download <pack> <dir> [...] | locate <dir> | clear-auth | gptk-status | gptk-import <path> | gptk-remove | launch | stop"
  ;;
esac
