#!/bin/bash
# Siliconium: Call of Duty: Modern Warfare 4 (2026) under Your Own Game Files
#
#   mw4.sh launch    launch sp26-cod.exe via Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 (Metal 4)
#   mw4.sh stop      stop MW4, Randgrid driver, wineserver, and restore HiDPI display & Game Mode
#   mw4.sh reset     reset MW4's isolated Wine prefix & staged engine (keeps game files)
#
# Strictly isolated from Black Ops 7, MW2019, IW8-Mod (Warzone), Steam, Battle.net, and Plutonium:
#   - Isolated engine staging: $home/cache/mw4-crossarch-engine/
#   - Isolated Wine prefix:    $home/prefix-mw4-crossarch/
#   - Isolated cache & logs:   $home/cache/mw4-crossarch/, $home/logs/mw4/
#   - Isolated Metal cache:    DIRHELPER_USER_DIR_SUFFIX=io.siliconium.mw4.crossarch.mtl{0,1}.bc{0,1}[.nan1][.opt1][.os<build>]
#   - Read-only reuse of kit/payload/bo7/crossarch-overlay.tar.xz, cached ARM64 Wine archive,
#     and user-imported Apple GPTK 4 ($home/cache/gptk4/{D3DMetal,CrossArchitecture}.framework).
#   - Launches directly from OWN_MW4_DIR via prefix symlink (C:\mw4) with zero file
#     duplication and zero modification of the player's game files.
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

mw4_ca_engine="$home/cache/mw4-crossarch-engine"
mw4_ca_prefix="$home/prefix-mw4-crossarch"
mw4_ca_cache="$home/cache/mw4-crossarch"
mw4_logs="$home/logs/mw4"

# On-demand signed ARM64 Wine runtime (shared download cache with BO7; open source)
mw4_ca_wine_url="https://github.com/callumgare/wine-mac-builds/releases/download/wine-macfixes-11.23-build7-macos-arm64/wine-macfixes-11.23-build7-macos-arm64.tar.xz"
mw4_ca_wine_sha256="8e927ee9cb8aa65085f4e354042c2a52ac076a5380bafd7977c8e4ba314721c0"
mw4_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"

# User-imported Apple Game Porting Toolkit 4 (never bundled in Siliconium)
mw4_gptk4_dir="$home/cache/gptk4"
mw4_gptk4_fw="$mw4_gptk4_dir/D3DMetal.framework"
mw4_gptk4_ca_fw="$mw4_gptk4_dir/CrossArchitecture.framework"

mw4_macos_version() {
  if [ "${MW4_OS_VERSION+x}" = x ]; then
    printf '%s\n' "$MW4_OS_VERSION"
  else
    SYSTEM_VERSION_COMPAT=0 sw_vers -productVersion 2>/dev/null || echo "15.0"
  fi
}

mw4_macos_major() {
  local v
  v=$(mw4_macos_version)
  v=${v%%.*}
  case "$v" in ''|*[!0-9]*) v=15 ;; esac
  printf '%s\n' "$v"
}

mw4_macos_is_27_3_plus() {
  local v=${1:-}
  [ -n "$v" ] || v=$(mw4_macos_version)
  v=${v#v}
  if [[ "$v" =~ ^([0-9]+)\.([0-9]+) ]]; then
    local maj=$((10#${BASH_REMATCH[1]})) min=$((10#${BASH_REMATCH[2]}))
    [ "$maj" -gt 27 ] || { [ "$maj" -eq 27 ] && [ "$min" -ge 3 ]; }
    return $?
  fi
  return 1
}

mw4_gptk4_is_older_than_4_0b4() {
  local v=${1:-}
  v=${v#D3DMetal-}
  local maj min patch=0 tag="" pre=0
  if [[ "$v" =~ ^([0-9]+)\.([0-9]+)(\.([0-9]+))?(([ab])([0-9]+))?($|[^0-9]) ]]; then
    maj=$((10#${BASH_REMATCH[1]}))
    min=$((10#${BASH_REMATCH[2]}))
    [ -n "${BASH_REMATCH[4]:-}" ] && patch=$((10#${BASH_REMATCH[4]}))
    tag="${BASH_REMATCH[6]:-}"
    [ -n "${BASH_REMATCH[7]:-}" ] && pre=$((10#${BASH_REMATCH[7]}))
    [ "$maj" -lt 4 ] && return 0
    [ "$maj" -gt 4 ] && return 1
    [ "$min" -gt 0 ] && return 1
    [ "$patch" -gt 0 ] && return 1
    case "$tag" in
      a) return 0 ;;
      b) [ "$pre" -lt 4 ] && return 0 || return 1 ;;
      "") return 1 ;;
    esac
  fi
  return 1
}

mw4_gptk4_warn_if_old() {   # <gptk4_ver> [log_file] [os_ver]
  local ver=${1:-} logf=${2:-} os_ver=${3:-}
  [ -n "$os_ver" ] || os_ver=$(mw4_macos_version)
  if mw4_macos_is_27_3_plus "$os_ver" && mw4_gptk4_is_older_than_4_0b4 "$ver"; then
    step "Warning: Imported Apple GPTK 4 (${ver}) is older than 4.0b4 on macOS ${os_ver}. Re-import GPTK 4.0b4+ to avoid macOS 27.3+ Metal 4 and CrossArchitecture crashes."
    [ -n "$logf" ] && printf '%s Warning: imported Apple GPTK 4 (%s) is older than 4.0b4 on macOS %s; re-import GPTK 4.0b4+\n' \
      "$(date +%FT%T)" "$ver" "$os_ver" >> "$logf"
    return 0
  fi
  return 1
}

mw4_find_file_ci() {   # <dir> <filename> -> prints matching path
  local d=$1 want=$2 found=""
  [ -d "$d" ] || return 1
  if [ -f "$d/$want" ]; then
    printf '%s\n' "$d/$want"
    return 0
  fi
  found=$(/usr/bin/find "$d" -maxdepth 1 -type f -iname "$want" -print -quit 2>/dev/null || true)
  if [ -n "$found" ]; then
    printf '%s\n' "$found"
    return 0
  fi
  return 1
}

mw4_gptk4_bin() {
  if [ -f "$mw4_gptk4_fw/Versions/A/D3DMetal" ]; then
    printf '%s\n' "$mw4_gptk4_fw/Versions/A/D3DMetal"
  elif [ -f "$mw4_gptk4_fw/D3DMetal" ]; then
    printf '%s\n' "$mw4_gptk4_fw/D3DMetal"
  fi
}

mw4_gptk4_ca_bin() {
  if [ -f "$mw4_gptk4_ca_fw/Versions/A/CrossArchitecture" ]; then
    printf '%s\n' "$mw4_gptk4_ca_fw/Versions/A/CrossArchitecture"
  elif [ -f "$mw4_gptk4_ca_fw/CrossArchitecture" ]; then
    printf '%s\n' "$mw4_gptk4_ca_fw/CrossArchitecture"
  fi
}

mw4_has_metalfx_dll() {   # [gptk4_dir] [sys32_dir]
  local gdir=${1:-$mw4_gptk4_dir} s32=${2:-$mw4_ca_prefix/drive_c/windows/system32}
  [ -f "$gdir/wine/aarch64-windows/nvngx-on-metalfx.dll" ] &&
    [ -f "$s32/nvngx.dll" ] && [ -f "$s32/_nvngx.dll" ]
}

mw4_gptk4_version() {
  local bin
  bin=$(mw4_gptk4_bin)
  [ -n "$bin" ] || return 0
  if [ -f "$mw4_gptk4_dir/VERSION" ]; then
    tr -d '\r\n' < "$mw4_gptk4_dir/VERSION"
    printf '\n'
    return 0
  fi
  /usr/bin/strings "$bin" 2>/dev/null | awk '/PROJECT:D3DMetal-/ && !found { sub(/.*PROJECT:/, ""); print; found=1 }'
}

mw4_has_gptk4_crossarch() {
  [ "$(mw4_macos_major)" -ge 27 ] &&
    [ -n "$(mw4_gptk4_bin)" ] &&
    [ -d "$mw4_gptk4_ca_fw" ] &&
    [ -n "$(mw4_gptk4_ca_bin)" ] &&
    [ -f "$mw4_gptk4_dir/external/libd3dshared.dylib" ] &&
    [ -f "$mw4_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so" ] &&
    [ -f "$mw4_gptk4_dir/wine/aarch64-windows/libcrossarchitecture.dll" ] &&
    [ -f "$mw4_gptk4_dir/wine/aarch64-windows/d3d12.dll" ] &&
    [ -f "$mw4_gptk4_dir/wine/aarch64-windows/d3d12core.dll" ] &&
    [ -f "$mw4_gptk4_dir/wine/aarch64-windows/dxgi.dll" ] &&
    [ -f "$mw4_ca_overlay" ]
}

mw4_check_platform() {
  local is_arm64 os_ver os_major
  is_arm64=$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)
  if [ "$is_arm64" != "1" ] && [ "$(uname -m 2>/dev/null || true)" != "arm64" ]; then
    die "Call of Duty: Modern Warfare 4 requires an Apple Silicon Mac (M1 or newer)."
  fi
  os_ver=$(SYSTEM_VERSION_COMPAT=0 sw_vers -productVersion 2>/dev/null || echo "0")
  os_major=${os_ver%%.*}
  case "$os_major" in ''|*[!0-9]*) os_major=0 ;; esac
  if [ "$os_major" -lt 27 ]; then
    die "Call of Duty: Modern Warfare 4 requires macOS 27+ with Apple Game Porting Toolkit 4 CrossArchitecture (detected macOS ${os_ver}). Its Ricochet kernel driver (Randgrid.sys) relies on Wine 12 CrossArchitecture kernel routines."
  fi
  if [ -z "$(mw4_gptk4_bin)" ]; then
    die "Apple Game Porting Toolkit 4 (D3DMetal 4 + CrossArchitecture) is required for Call of Duty: Modern Warfare 4. Click Import GPTK 4… on the Modern Warfare 4 row or in Settings to import your Apple Developer GPTK 4 .dmg."
  fi
  if ! mw4_has_gptk4_crossarch; then
    die "Apple GPTK 4 CrossArchitecture.framework is missing. Re-import your Apple Developer GPTK 4 .dmg in Modern Warfare 4 Settings so CrossArchitecture.framework and ARM64 D3DMetal modules are staged."
  fi
}

mw4_crossarch_engine_sig() {
  type sil_digest_files >/dev/null 2>&1 || . "$kit/tools/digest.sh" || return 1
  local ca_bin opt_dll sig_files=()
  ca_bin=$(mw4_gptk4_ca_bin)
  sig_files=(
    "$mw4_ca_overlay"
    "$mw4_gptk4_dir/external/libd3dshared.dylib"
    "$mw4_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so"
    "$mw4_gptk4_dir/wine/aarch64-windows/libcrossarchitecture.dll"
    "$mw4_gptk4_dir/wine/aarch64-windows/d3d12.dll"
    "$mw4_gptk4_dir/wine/aarch64-windows/d3d12core.dll"
    "$mw4_gptk4_dir/wine/aarch64-windows/dxgi.dll"
  )
  [ -n "$ca_bin" ] && sig_files+=("$ca_bin")
  for opt_dll in nvapi64.dll nvngx-on-metalfx.dll; do
    if [ -f "$mw4_gptk4_dir/wine/aarch64-windows/$opt_dll" ]; then
      sig_files+=("$mw4_gptk4_dir/wine/aarch64-windows/$opt_dll")
    fi
  done
  {
    printf 'mw4-ca-v3\n'
    printf '%s\n' "$mw4_ca_wine_sha256"
    cat "$mw4_gptk4_dir/VERSION" 2>/dev/null || true
    sil_digest_files "${sig_files[@]}"
  } | /usr/bin/openssl dgst -sha256 -r | awk '{print $1}'
}

mw4_ensure_crossarch_engine() {
  mw4_has_gptk4_crossarch || die "Native ARM64 CrossArchitecture requires macOS 27+ and Apple GPTK 4 (with CrossArchitecture.framework)."
  . "$kit/tools/digest.sh" || die "Missing file integrity helpers."

  local sig_expected dl_cache tar_file stage top backup=""
  sig_expected=$(mw4_crossarch_engine_sig)

  if [ -x "$mw4_ca_engine/bin/wine" ] &&
     [ -x "$mw4_ca_engine/bin/wineserver" ] &&
     [ -f "$mw4_ca_engine/.sil-mw4-ca-sig" ] &&
     [ "$(cat "$mw4_ca_engine/.sil-mw4-ca-sig" 2>/dev/null || true)" = "$sig_expected" ] &&
     [ -d "$mw4_ca_engine/lib/wine/aarch64-unix/wine.app" ] &&
     [ -e "$mw4_ca_engine/lib/external/CrossArchitecture.framework" ] &&
     [ -e "$mw4_ca_engine/lib/external/D3DMetal.framework" ] &&
     [ -f "$mw4_ca_engine/lib/wine/aarch64-windows/dxgi.dll" ] &&
     [ -f "$mw4_ca_engine/lib/wine/aarch64-windows/d3d12core.dll" ]; then
    return 0
  fi

  dl_cache="$home/cache/bo7-crossarch-downloads"
  tar_file="$dl_cache/wine-macfixes-11.23-build7-macos-arm64.tar.xz"
  mkdir -p "$dl_cache" "$home/cache"
  if [ ! -f "$tar_file" ] || [ "$(/usr/bin/shasum -a 256 "$tar_file" 2>/dev/null | awk '{print $1}')" != "$mw4_ca_wine_sha256" ]; then
    rm -f "$tar_file.part"
    step "Downloading Signed ARM64 Wine Runtime for CrossArchitecture (one-time · 172 MB)"
    sil_curl_progress "Downloading Native ARM64 Wine Runtime" 172 "$tar_file.part" -fSL --retry 3 "$mw4_ca_wine_url" || {
      rm -f "$tar_file.part"
      die "Failed to download signed ARM64 Wine runtime."
    }
    local got_sha
    got_sha=$(/usr/bin/shasum -a 256 "$tar_file.part" 2>/dev/null | awk '{print $1}')
    [ "$got_sha" = "$mw4_ca_wine_sha256" ] || { rm -f "$tar_file.part"; die "ARM64 Wine runtime failed SHA-256 verification."; }
    mv -f "$tar_file.part" "$tar_file"
  fi

  step "Staging Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 engine for Modern Warfare 4"
  stage=$(mktemp -d "$home/cache/mw4-crossarch-engine.tmp.XXXXXX") || die "Could not create CrossArchitecture staging folder."
  trap 'rm -rf "${stage:-}"' RETURN
  /usr/bin/tar -xJf "$tar_file" -C "$stage" || die "Failed to extract ARM64 Wine runtime."
  top=$(find "$stage" -mindepth 1 -maxdepth 1 -type d | head -n 1)
  [ -n "$top" ] && [ -d "$top/lib/wine/aarch64-unix/wine.app" ] || die "Extracted ARM64 Wine archive is missing wine.app."

  # Overlay Siliconium's optimized Wine 12 CrossArchitecture modules, preserving the
  # stock SDL2-enabled winebus.so when the overlay's winebus.so lacks SDL2 support.
  cp -f "$top/lib/wine/aarch64-unix/winebus.so" "$top/lib/wine/aarch64-unix/winebus.so.stock" 2>/dev/null || true
  /bin/bash "$kit/tools/crossarch-overlay.sh" "$mw4_ca_overlay" "$top" || die "Failed to apply Siliconium CrossArchitecture overlay."
  if [ -f "$top/lib/wine/aarch64-unix/winebus.so.stock" ]; then
    if ! /usr/bin/strings "$top/lib/wine/aarch64-unix/winebus.so" 2>/dev/null | grep -F 'SDL_Init' >/dev/null; then
      mv -f "$top/lib/wine/aarch64-unix/winebus.so.stock" "$top/lib/wine/aarch64-unix/winebus.so"
    else
      rm -f "$top/lib/wine/aarch64-unix/winebus.so.stock"
    fi
  fi

  # Link user-imported Apple GPTK 4 frameworks & ARM64 Wine modules (never bundled in Siliconium)
  mkdir -p "$top/lib/external"
  ln -sfn "$mw4_gptk4_fw" "$top/lib/external/D3DMetal.framework"
  ln -sfn "$mw4_gptk4_ca_fw" "$top/lib/external/CrossArchitecture.framework"
  ln -sfn "$mw4_gptk4_dir/external/libd3dshared.dylib" "$top/lib/external/libd3dshared.dylib"
  local f bn
  for f in "$mw4_gptk4_dir/wine/aarch64-unix"/*.so; do
    [ -f "$f" ] || continue
    bn=$(basename "$f")
    case "$bn" in
      d3d10.so|d3d11.so|d3d12.so|d3d12core.so|dxgi.so|nvapi64.so|nvngx-on-metalfx.so|nvngx.so|_nvngx.so) continue ;;
    esac
    rm -f "$top/lib/wine/aarch64-unix/$bn"
    cp -f "$f" "$top/lib/wine/aarch64-unix/$bn"
  done
  # libd3dshared.dylib resolves D3DMetal.framework via @loader_path, so D3D/DXGI/NVNGX unixlibs
  # MUST remain symlinks into lib/external/libd3dshared.dylib.
  for bn in d3d10.so d3d11.so d3d12.so d3d12core.so dxgi.so nvapi64.so nvngx-on-metalfx.so; do
    ln -sfn "../../external/libd3dshared.dylib" "$top/lib/wine/aarch64-unix/$bn" || die "Could not link $bn."
  done
  ln -sfn "nvngx-on-metalfx.so" "$top/lib/wine/aarch64-unix/nvngx.so"
  ln -sfn "nvngx-on-metalfx.so" "$top/lib/wine/aarch64-unix/_nvngx.so"
  for f in "$mw4_gptk4_dir/wine/aarch64-windows"/*.dll; do
    [ -f "$f" ] || continue
    bn=$(basename "$f")
    rm -f "$top/lib/wine/aarch64-windows/$bn"
    cp -f "$f" "$top/lib/wine/aarch64-windows/$bn"
  done
  if [ -f "$mw4_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" ]; then
    cp -f "$mw4_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$top/lib/wine/aarch64-windows/nvngx.dll"
    cp -f "$mw4_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$top/lib/wine/aarch64-windows/_nvngx.dll"
  fi
  xattr -drs com.apple.quarantine "$top" 2>/dev/null || true
  printf '%s\n' "$sig_expected" > "$top/.sil-mw4-ca-sig"
  if [ -e "$mw4_ca_engine" ]; then
    backup="${mw4_ca_engine}.old.$$"
    rm -rf "$backup"
    mv "$mw4_ca_engine" "$backup" || die "Could not replace previous CrossArchitecture engine for Modern Warfare 4."
  fi
  if ! mv "$top" "$mw4_ca_engine"; then
    if [ -n "$backup" ] && [ -e "$backup" ] && [ ! -e "$mw4_ca_engine" ]; then
      mv "$backup" "$mw4_ca_engine" 2>/dev/null || true
    fi
    rm -rf "$stage"
    die "Could not finalize CrossArchitecture engine for Modern Warfare 4."
  fi
  [ -n "$backup" ] && rm -rf "$backup" 2>/dev/null || true
  rm -rf "$stage"
  trap - RETURN
}

# Dynamically detect the Ricochet kernel driver service name from !start_sp26.bat
# (preferred for offline builds like atvi-randgrid_sr_offline) or bootstrap.data.bin.
mw4_detect_driver_name() {   # <game_dir>
  local d=$1 name="" f=""
  f=$(mw4_find_file_ci "$d" "!start_sp26.bat" 2>/dev/null || true)
  if [ -n "$f" ] && [ -f "$f" ]; then
    name=$(sed -nE 's/^[[:space:]]*[Ss][Ee][Tt][[:space:]]+DRIVERNAME=([A-Za-z0-9_-]+).*/\1/p' "$f" | head -1 || true)
  fi
  if [ -z "$name" ]; then
    f=$(mw4_find_file_ci "$d" "bootstrap.data.bin" 2>/dev/null || true)
    if [ -n "$f" ] && [ -f "$f" ]; then
      name=$(/usr/bin/strings "$f" 2>/dev/null | grep -oE 'atvi-randgrid[A-Za-z0-9_-]*' | head -1 || true)
    fi
  fi
  printf '%s\n' "${name:-atvi-randgrid_sr_offline}"
}

mw4_detect_launch_args() {   # <game_dir> -> prints newline-separated args
  local d=$1 bat="" parsed=""
  bat=$(mw4_find_file_ci "$d" "!start_sp26.bat" 2>/dev/null || true)
  if [ -n "$bat" ] && [ -f "$bat" ]; then
    parsed=$(/usr/bin/python3 -I -c 'import re, sys
txt = open(sys.argv[1], "r", errors="replace").read()
for line in txt.splitlines():
    s = line.strip()
    if not s or s.lower().startswith(("rem ", "::", "echo ", "set ")):
        continue
    m = re.search(r"(?:sp26-cod\.exe|%EXENAME%)[\"\x27]?\s+(.*)$", s, re.I)
    if m:
        tokens = [tok.strip("\"\x27") for tok in m.group(1).split()
                  if tok.strip("\"\x27") and not tok.strip("\"\x27").startswith("%")]
        if tokens:
            print("\n".join(tokens))
            break' "$bat" 2>/dev/null || true)
  fi
  if [ -n "$parsed" ]; then
    printf '%s\n' "$parsed"
  else
    printf '%s\n' "hdeyguxs3zaumvlgvybm2vyc"
  fi
}

mw4_clear_locks() {
  local dir marker
  for dir in "$@"; do
    [ -n "$dir" ] && [ ! -L "$dir" ] || continue
    marker="$dir/__sp26-cod"
    [ ! -L "$marker" ] && [ -f "$marker" ] &&
      [ "$(/usr/bin/stat -f '%z' "$marker" 2>/dev/null)" = 4 ] || continue
    rm -f -- "$marker" 2>/dev/null || true
  done
}

mw4_start_wineserver() {
  local shim="$kit/payload/mw4/libmw4-msync-vmmap.dylib"
  if [ "${MW4_MSYNC_FIX:-1}" != 0 ] && [ -f "$shim" ]; then
    DYLD_INSERT_LIBRARIES="$shim" "$WINESERVER" -p60 2>/dev/null || true
  else
    "$WINESERVER" -p60 2>/dev/null || true
  fi
}

mw4_stop_wineserver() {
  local ws=${1:-"${WINESERVER:-}"} wait_pid="" i=0
  [ -n "$ws" ] && [ -x "$ws" ] || return 0
  "$ws" -k 2>/dev/null || true
  "$ws" -w 2>/dev/null &
  wait_pid=$!
  while [ "$i" -lt 25 ] && kill -0 "$wait_pid" 2>/dev/null; do
    sleep 0.1
    i=$((i + 1))
  done
  if kill -0 "$wait_pid" 2>/dev/null; then
    "$ws" -k9 2>/dev/null || true
    kill -TERM "$wait_pid" 2>/dev/null || true
  fi
  wait "$wait_pid" 2>/dev/null || true
}

mw4_snapshot_fresh_defaults() {
  local pfx=$1 tune=${2:-1} gpid=${3:-}
  [ "$tune" != 0 ] || return 0
  [ -d "$pfx" ] || return 0
  [ ! -e "$pfx/.sil-mw4-preset-v2" ] && [ ! -e "$pfx/.sil-mw4-preset-v1" ] &&
    [ ! -e "$pfx/.sil-mw4-initial-v1.json" ] || return 0
  /usr/bin/python3 -I - "$pfx" "$gpid" <<'PY' 2>/dev/null || true
import json, os, re, sys, tempfile, time
from pathlib import Path

prefix = Path(sys.argv[1]).resolve()
gpid = int(sys.argv[2]) if len(sys.argv) > 2 and sys.argv[2].isdigit() else 0
snap_path = prefix / ".sil-mw4-initial-v1.json"
if snap_path.exists():
    sys.exit(0)
setting = re.compile(
    r"^\ufeff?[ \t]*(\w+)@(\d+)(?:;[^=\r\n]*)?[ \t]*=[ \t]*"
    r"([^\r\n]*?)(?=[ \t]*(?://[^\r\n]*)?\r?$)", re.MULTILINE)
players_glob = "drive_c/users/*/AppData/Local/Activision/Call of Duty/players"

def read_kv(pattern):
    out = {}
    for path in sorted(prefix.glob(players_glob + "/" + pattern)):
        if path.is_symlink() or not path.is_file() or not re.search(r"\.txt\d*$", path.name) or prefix not in path.resolve().parents:
            continue
        text = path.read_bytes().decode("utf-8", "surrogateescape")
        for name, slot, val in setting.findall(text):
            out[f"{name}@{slot}"] = val
            out.setdefault(name, val)
    return out

gfx, audio = {}, {}
for _ in range(12):
    gfx = read_kv("s.1.0.cod26.txt*")
    audio = read_kv("*/g.cod26.1.0.l.txt*")
    if gfx:
        break
    if gpid:
        try:
            os.kill(gpid, 0)
        except OSError:
            break
    time.sleep(1)

if not gfx and not audio:
    sys.exit(0)
payload = json.dumps({"graphics": gfx, "audio": audio}, sort_keys=True).encode()
fd, tmp = tempfile.mkstemp(dir=prefix)
try:
    with os.fdopen(fd, "wb") as f:
        os.fchmod(fd, 0o600)
        f.write(payload)
    os.replace(tmp, snap_path)
finally:
    if os.path.exists(tmp):
        os.unlink(tmp)
PY
}

# Run Wine sc.exe writing output to a private regular file (not a pipe) so
# background Wine services inheriting stderr can never hang command substitution.
mw4_sc_run() {   # <wine_bin> <log_file> <verb> <service> [args...]
  local wbin=$1 logf=$2 verb=$3 svc=$4 out summary rc=0
  shift 4
  out=$(mktemp "${mw4_logs:-$home/logs}/.mw4-sc.XXXXXX") || return 1
  WINEDEBUG="-all,err+sc" "$wbin" sc "$verb" "$svc" "$@" </dev/null >"$out" 2>&1 || rc=$?
  mw4_last_sc_out=$(tr -d '\r' < "$out" 2>/dev/null || true)
  rm -f "$out"
  summary=$(printf '%s\n' "$mw4_last_sc_out" | LC_ALL=C awk '
    /err:sc:/ { err = substr($0, 1, 180) }
    /^[[:space:]]*(STATE|WIN32_EXIT_CODE|SERVICE_EXIT_CODE)[[:space:]]*:/ {
      gsub(/^[[:space:]]+|[[:space:]]+$/, "")
      gsub(/[[:space:]]*:[[:space:]]*/, "=")
      gsub(/[[:space:]]+/, " ")
      fields = (fields ? fields " " : "") $0
    }
    END {
      if (fields && err) print fields " | " err
      else if (fields) print fields
      else if (err) print err
    }')
  if [ -z "$summary" ] && [ "$rc" -ne 0 ]; then
    summary=$(printf '%s\n' "$mw4_last_sc_out" | awk 'NF { gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print substr($0, 1, 180); exit }')
  fi
  [ -n "$logf" ] && printf '%s MW4: sc %s %s rc=%s%s\n' \
    "$(date +%FT%T)" "$verb" "$svc" "$rc" "${summary:+ ($summary)}" >> "$logf"
  return "$rc"
}

mw4_start_randgrid() {   # <wine_bin> <log_file> <service> <win_driver_path>
  local wbin=$1 logf=$2 svc=$3 win_path=$4 i=0 poll_delay="${MW4_SC_POLL_DELAY:-0.25}"
  mw4_last_sc_out=""
  if ! mw4_sc_run "$wbin" "$logf" query "$svc"; then
    mw4_sc_run "$wbin" "$logf" create "$svc" type= kernel start= demand binPath= "$win_path" || true
  else
    mw4_sc_run "$wbin" "$logf" config "$svc" binPath= "$win_path" || true
  fi
  if printf '%s\n' "$mw4_last_sc_out" | grep -q 'RUNNING'; then
    return 0
  fi
  mw4_sc_run "$wbin" "$logf" start "$svc" || true
  while [ "$i" -lt 5 ]; do
    sleep "$poll_delay"
    if mw4_sc_run "$wbin" "$logf" query "$svc" && printf '%s\n' "$mw4_last_sc_out" | grep -q 'RUNNING'; then
      return 0
    fi
    i=$((i + 1))
  done
  [ -n "$logf" ] && printf '%s Warning: Randgrid service %s did not report RUNNING before launch\n' \
    "$(date +%FT%T)" "$svc" >> "$logf"
  return 1
}

# Safely inspect the newest Activision crash report modified during this session
# (read-only, symlink-safe, bounded read) so non-zero / rc=255 exits surface a cause.
mw4_summarize_crash() {   # <prefix_dir> [since_epoch]
  local pfx=${1:-} since=${2:-0}
  [ -n "$pfx" ] && [ -d "$pfx" ] || return 0
  /usr/bin/python3 -I - "$pfx" "$since" <<'PY' 2>/dev/null || true
import json, os, re, sys
from pathlib import Path

prefix = Path(sys.argv[1]).resolve()
try:
    since = float(sys.argv[2])
except (IndexError, ValueError):
    since = 0.0
cutoff = max(0.0, since - 2.0)

def safe_read(path, limit=524288):
    if path.is_symlink() or not path.is_file():
        return None
    try:
        resolved = path.resolve()
        if prefix not in resolved.parents:
            return None
        with open(resolved, "rb") as f:
            return f.read(limit)
    except OSError:
        return None

candidates = {}
for base in prefix.glob("drive_c/users/*/AppData/Local/Temp/Activision/Call of Duty/*"):
    if base.is_symlink() or not base.is_dir():
        continue
    try:
        rbase = base.resolve()
        if prefix not in rbase.parents:
            continue
    except OSError:
        continue
    newest = 0.0
    for fname in ("datafile.json", "crashhandler.log"):
        p = base / fname
        if p.is_symlink() or not p.is_file():
            continue
        try:
            mt = p.stat().st_mtime
        except OSError:
            continue
        if mt >= cutoff and mt > newest:
            newest = mt
    if newest > 0.0:
        candidates[base] = newest

if not candidates:
    sys.exit(0)

crash_dir = max(candidates, key=candidates.get)
parts = []

df_raw = safe_read(crash_dir / "datafile.json")
if df_raw:
    try:
        df = json.loads(df_raw.decode("utf-8", "replace"))
    except ValueError:
        df = None
    if isinstance(df, dict):
        sys_err = df.get("sys_error")
        if sys_err not in (None, "", 0, "0"):
            parts.append(f"sys_error={sys_err}")
        exc = df.get("exception_code")
        if exc is None:
            exc = df.get("ExceptionCode")
        if isinstance(exc, int) and exc != 0:
            parts.append(f"ExceptionCode=0x{exc & 0xffffffff:08X}")
        elif isinstance(exc, str) and exc.strip() and exc.strip() not in ("0", "0x0", "0x00000000"):
            parts.append(f"ExceptionCode={exc.strip()}")
        sig = df.get("crash_signature")
        if isinstance(sig, str) and sig.strip() and not parts:
            parts.append(f"signature={sig.strip()}")
        msg_raw = (
            df.get("popup_exception_message")
            or df.get("error_message")
            or df.get("sys_error_msg")
            or df.get("message")
            or ""
        )
        if isinstance(msg_raw, str) and msg_raw.strip():
            lines = [re.sub(r"\s+", " ", ln).strip() for ln in msg_raw.replace("\r", "").splitlines()]
            boilerplate = (
                "allow steam to verify",
                "this process will take a few minutes",
                "to contact customer service support",
            )
            useful = [ln for ln in lines if ln and not any(ln.lower().startswith(b) for b in boilerplate)]
            if not useful:
                useful = [ln for ln in lines if ln]
            msg = "; ".join(useful)[:220]
            if msg:
                parts.append(msg)

if not parts:
    log_raw = safe_read(crash_dir / "crashhandler.log")
    if log_raw:
        text = log_raw.decode("utf-8", "replace").replace("\r", "")
        hits = []
        for raw_line in text.splitlines():
            line = re.sub(r"\s+", " ", raw_line).strip()
            if not line or "[ CMDLINE]" in line or "CMDLINE]:" in line:
                continue
            if re.search(r"(\[\s*(ERROR|FATAL)\]|sys_error|ExceptionCode|exception_code|Error Code:|DEV ERROR|Fatal|DirectX)", line, re.I):
                hits.append(line)
                if len(hits) >= 2:
                    break
        if hits:
            parts.append(" | ".join(hits)[:220])
        else:
            parts.append(f"codCrashHandler log present ({crash_dir.name}, no error lines)")

if parts:
    print(" | ".join(parts))
PY
}

# Reap MW4 crash handlers without touching unrelated Siliconium titles or
# live sessions when invoked under a custom sandbox SIL_HOME.
mw4_reap_crash_handlers() {
  local pids="" pid default_home=0
  [ "${home:-}" = "$HOME/Library/Application Support/Siliconium" ] && default_home=1
  pids=$(/bin/ps -axo pid=,command= 2>/dev/null | LC_ALL=C awk -v pfx="${mw4_ca_prefix:-}" -v def="$default_home" '
    {
      pid = $1
      low = tolower($0)
      if (low ~ /awk|mw4\.sh/) next
      if (low !~ /(codcrashhandler|bootstrappercrashhandler|werfault)\.exe/) next
      if ((pfx != "" && index(low, tolower(pfx)) > 0) ||
          (def == 1 && (low ~ /c:\\mw4\\/ || low ~ /prefix-mw4-crossarch/ || low ~ /sp26-cod\.exe/))) {
        print pid
      }
    }' || true)
  for pid in $pids; do
    [ -n "$pid" ] && [ "$pid" != "$$" ] && kill -TERM "$pid" 2>/dev/null || true
  done
}

mw4_stop() {
  local default_home=0 dm_bin gpctl
  [ "${home:-}" = "$HOME/Library/Application Support/Siliconium" ] && default_home=1
  if [ "$default_home" = 1 ]; then
    pkill -TERM -if '(^|[[:space:]"])C:\\mw4\\(sp26\\)?sp26-cod\.exe([[:space:]"]|$)' 2>/dev/null || true
  fi
  mw4_reap_crash_handlers
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  if [ "$default_home" = 1 ] || [ -n "${SIL_DISPLAYMODE_BIN:-}" ] || [ -f "$home/logs/displaymode.log" ]; then
    [ -x "$gpctl" ] && "$gpctl" game-mode set auto >/dev/null 2>&1 || true
    if [ -x "$dm_bin" ]; then
      if [ "$default_home" = 1 ] && [ "$dm_bin" = "$kit/tools/displaymode" ]; then
        pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || true
        local _i
        for _i in $(seq 1 25); do
          pgrep -qf '/tools/displaymode [0-9]' 2>/dev/null || break
          sleep 0.15
        done
      fi
      if [ -d "$home/logs" ] && [ ! -L "$home/logs" ] && [ ! -L "$home/logs/displaymode.log" ]; then
        env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
      else
        env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >/dev/null 2>&1 || true
      fi
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore-gamma 2>/dev/null || true
    fi
  fi
  if [ -d "$mw4_ca_prefix" ] && [ -x "$mw4_ca_engine/bin/wineserver" ]; then
    WINEPREFIX="$mw4_ca_prefix" mw4_stop_wineserver "$mw4_ca_engine/bin/wineserver"
  fi
  if [ -n "${OWN_MW4_DIR:-}" ] && [ ! -L "$OWN_MW4_DIR" ] && [ -d "$OWN_MW4_DIR" ]; then
    mw4_clear_locks "$OWN_MW4_DIR" "$OWN_MW4_DIR/sp26"
  fi
}

mw4_sync_module() {   # <src> <dst>
  local temp
  [[ -f "$1" && ! -L "$2" && ( ! -e "$2" || -f "$2" ) ]] || return 1
  cmp -s "$1" "$2" 2>/dev/null && return 0
  temp=$(mktemp "${2%/*}/.mw4-module.XXXXXX") || return 1
  trap 'rm -f "$temp"' EXIT
  cp -p "$1" "$temp" && cmp -s "$1" "$temp" && mv -f "$temp" "$2"
}

# Only consider errors from this Wine invocation, before its first renderer
# marker. A generic Wine warning or a reference to a DLL is not a failure.
mw4_startup_state() {
  LC_ALL=C awk '
    /\[D3DMetal:|\[libMTLHud\]|metal-HUD: [0-9]+,/ { metal = 1; exit }
    /assertion failed:.*emulated forward to an arm pc|ThreadContextRegisterState\.cpp:[0-9]+|move_to_instruction_boundary/ { ca_abort = NR }
    /^[[:space:]]*$/ { next }
    {
      if (/:err:virtual:virtual_setup_exception stack overflow / ||
          /:err:seh:NtRaiseException Unhandled exception code c0000409([[:space:]]|$)/) {
        fault = NR
      } else {
        fault = 0
      }
    }
    END {
      if (metal) print "metal"
      else if (ca_abort) print "abort:" ca_abort
      else if (fault) print "fault:" fault
    }
  ' "$1" 2>/dev/null
}

# Only measure our own child. An unreadable process or window list is never
# evidence of a hang. The helper reads window metadata without screen capture.
mw4_child_cpu() {
  local parent cpu
  read -r parent cpu < <(ps -p "$1" -o ppid=,time= 2>/dev/null) || return 1
  [ "$parent" = "$$" ] && [ -n "$cpu" ] || return 1
  printf '%s' "$cpu"
}

mw4_startup_window() {
  local helper="$kit/../../Helpers/MW4DialogueKeys"
  [ -x "$helper" ] && env -u DIRHELPER_USER_DIR_SUFFIX -u MTL_HUD_ENABLED -u MTL_HUD_LOG_ENABLED \
    "$helper" --startup-window "$1" 2>/dev/null
}

# Observed stalls spin on one or three cores at the loading splash.
# Keep the CPU band, window ID and log metadata separate from the working set.
mw4_splash_stamp() {
  local parent cpu rss size window band
  read -r parent cpu rss < <(LC_ALL=C ps -p "$1" -o ppid=,pcpu=,rss= 2>/dev/null) || return 1
  [ "$parent" = "$$" ] && [[ "$rss" =~ ^[1-9][0-9]*$ ]] || return 1
  if [[ "$cpu" =~ ^(9[0-9]|10[0-9])([.][0-9]+)?$ ]]; then
    band=1
  elif [[ "$cpu" =~ ^(29[0-9]|30[0-9])([.][0-9]+)?$ ]]; then
    band=3
  else
    return 1
  fi
  size=$(stat -f '%z-%m' "$2" 2>/dev/null) || return 1
  window=$(mw4_startup_window "$1") || return 1
  [[ "$window" == splash-* ]] || return 1
  printf '%s' "$window-$size-$band $rss"
}

# Run in the parent so Stop can cancel setup, monitoring and any pending retry
# with the same trap. Never time out a slow but otherwise healthy launch.
mw4_watch_startup() {
  local pid=$1 log=$2 metal=$3 started=$SECONDS elapsed last_tick=0
  local state cpu stamp idle_since=0 last_stamp=""
  local fault_stamp="" fault_since=0 fsize="" fwin=""
  local attempt=${4:-1} splash="" splash_since=0 last_sample=0
  local identity rss initial_rss=0 tolerance delay
  step "Unpacking Modern Warfare 4…"
  while kill -0 "$pid" 2>/dev/null; do
    sleep 2
    kill -0 "$pid" 2>/dev/null || break
    elapsed=$((SECONDS - started))
    state=$(mw4_startup_state "$log") || state=""
    if [ "$state" = metal ]; then
      step "Initializing Direct3D 12 & Apple Metal ${metal}…"
      if type mw4_snapshot_fresh_defaults >/dev/null 2>&1; then
        mw4_snapshot_fresh_defaults "${mw4_ca_prefix:-}" "${perf_tune:-1}" "$pid" &
      fi
      return 0
    fi
    if [[ "$state" == fault:* ]] && cpu=$(mw4_child_cpu "$pid"); then
      # A failed Wine thread can leave the process asleep indefinitely, or leave
      # helper threads ticking CPU while the faulting thread stays deadlocked.
      # Fast path: frozen CPU and no window for 12 seconds.
      # Stagnant-fault path (attempt 1 only): identical fault line and log size
      # for 32 seconds with no game window (none or splash-* only).
      stamp="$state-$cpu"
      if [ "$last_stamp" != "$stamp" ]; then
        last_stamp=$stamp
        idle_since=$elapsed
      elif [ $((elapsed - idle_since)) -ge 12 ]; then
        if [ "$(mw4_startup_window "$pid")" = none ] &&
           [ "$(mw4_startup_state "$log")" = "$state" ] &&
           [ "$(mw4_child_cpu "$pid")" = "$cpu" ] &&
           kill -TERM "$pid" 2>/dev/null; then
          return 75
        fi
        step "MW4 reported a startup error. If stuck, select Stop and try again."
        return 0
      fi
      if [ "$attempt" = 1 ] && fsize=$(stat -f '%z' "$log" 2>/dev/null); then
        if [ "$fault_stamp" != "$state-$fsize" ]; then
          fault_stamp="$state-$fsize"
          fault_since=$elapsed
        elif [ $((elapsed - fault_since)) -ge 32 ]; then
          fwin=$(mw4_startup_window "$pid") || fwin=""
          if { [ "$fwin" = none ] || [[ "$fwin" == splash-* ]]; } &&
             [ "$(mw4_startup_state "$log")" = "$state" ] &&
             [ "$(stat -f '%z' "$log" 2>/dev/null || true)" = "$fsize" ] &&
             mw4_child_cpu "$pid" >/dev/null &&
             kill -TERM "$pid" 2>/dev/null; then
            return 75
          fi
          step "MW4 reported a startup error. If stuck, select Stop and try again."
          return 0
        fi
      fi
    else
      last_stamp=""
      fault_stamp=""
    fi
    # The splash can also stall with no Wine exception. Only the first
    # attempt is eligible. The three-core stall drifts by a few pages, so
    # require a longer quiet period and compare against the first sample.
    if [ "$attempt" = 1 ] && [ "$elapsed" -ge 150 ] && [ "$elapsed" -lt 300 ] &&
       [ $((elapsed - last_sample)) -ge 8 ]; then
      # Do not count sleep or a suspended launcher as continuous observation.
      if [ $((elapsed - last_sample)) -gt 15 ]; then splash=""; fi
      last_sample=$elapsed
      if ! stamp=$(mw4_splash_stamp "$pid" "$log"); then
        splash=""
      else
        read -r identity rss <<< "$stamp"
        tolerance=0; delay=40
        if [[ "$identity" == *-3 ]]; then tolerance=2048; delay=56; fi
        if [ "$identity" != "$splash" ] || (( rss < initial_rss - tolerance || rss > initial_rss + tolerance )); then
          splash=$identity
          initial_rss=$rss
          splash_since=$elapsed
        elif [ $((elapsed - splash_since)) -ge "$delay" ] &&
             [ "$(mw4_splash_stamp "$pid" "$log")" = "$stamp" ] &&
             state=$(mw4_startup_state "$log") && [ "$state" != metal ] &&
             kill -TERM "$pid" 2>/dev/null; then
          step "MW4 stalled on the loading screen. Restarting the game…"
          return 75
        fi
      fi
    fi
    if [ $((elapsed - last_tick)) -ge 15 ]; then
      local previous_tick=$last_tick
      last_tick=$elapsed
      # Some sessions have no Metal banner. Once the main window exists,
      # stop reading the log and wait for the game without polling.
      if [ "$elapsed" -ge 150 ] && [ "$(mw4_startup_window "$pid")" = game ]; then
        return 0
      fi
      if [ "$previous_tick" = 0 ] && [ "${MW4_DIALOGUE_KEYS:-0}" = 1 ] &&
         { [ -z "${prompts_pid:-}" ] || ! kill -0 "$prompts_pid" 2>/dev/null; }; then
        step "Unpacking MW4… Labels unavailable. MAYHEM uses 3, 4, 5 from top to bottom by default."
      elif [ "$previous_tick" = 0 ] && [ "${MW4_DIALOGUE_KEYS:-0}" != 1 ]; then
        step "Unpacking MW4… MAYHEM dialogue keys are 3, 4, 5 from top to bottom by default."
      elif [ "$elapsed" -ge 180 ]; then
        step "$(printf 'Still waiting for MW4 (%d:%02d). If stuck, select Stop and try again.' "$((elapsed/60))" "$((elapsed%60))")"
      else
        step "$(printf 'Unpacking Modern Warfare 4 (%d:%02d)…' "$((elapsed/60))" "$((elapsed%60))")"
      fi
    fi
  done
  return 1  # Child exited before we observed a renderer.
}

# Retry only a confirmed pre-render failure. A voluntary quit, Stop, or
# exception after Metal has initialized must never reopen the game.
mw4_wait_for_game() {
  local pid=$1 log=$2 metal=$3 status=0 rc=0 i
  mw4_watch_startup "$pid" "$log" "$metal" "${4:-1}" || status=$?
  if [ "$status" = 75 ]; then
    for ((i=0; i<25; i++)); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.2
    done
    if kill -0 "$pid" 2>/dev/null; then
      die "MW4 stopped responding during startup. Close the game before trying again."
    fi
    wait "$pid" 2>/dev/null || rc=$?
    case "$rc" in 0|130|137) return "$rc" ;; esac
    return 75
  fi
  wait "$pid" || rc=$?
  case "$rc" in
    0|130|137|143) return "$rc" ;;
  esac
  local state=""
  if [ "$status" = 1 ]; then
    state=$(mw4_startup_state "$log") || state=""
    if [[ "$state" == fault:* ]] || { [ "$rc" = 134 ] && [[ "$state" == abort:* ]]; }; then
      return 75
    fi
  fi
  # Keep the internal retry status distinct from an arbitrary game exit.
  [ "$rc" -ne 75 ] || rc=1
  return "$rc"
}

mw4_launch() {
  mw4_check_platform

  # Bash 3.2 unwinds function locals before running EXIT. Keep the paths and
  # child IDs used by cleanup alive for the lifetime of this launcher.
  mw4_dir="${OWN_MW4_DIR:-}"
  [ -n "$mw4_dir" ] && [ -d "$mw4_dir" ] ||
    die "Choose your Call of Duty: Modern Warfare 4 folder in Your Own Game Files first."
  mw4_dir=$(cd -P -- "$mw4_dir" 2>/dev/null && pwd -P) || mw4_dir=${mw4_dir%/}

  # If the user selected the inner sp26/ subfolder directly and its parent holds Randgrid.sys,
  # step up to the root folder cleanly so working directory and Randgrid.sys both resolve.
  sp26_dir=""
  local sp26_sub="" mw4_exe_path="" exe_rel=""
  local found_sp26=""
  if [ -d "$mw4_dir/sp26" ]; then
    found_sp26="$mw4_dir/sp26"
  else
    found_sp26=$(/usr/bin/find "$mw4_dir" -maxdepth 1 -type d -iname "sp26" -print -quit 2>/dev/null || true)
  fi
  if [ -n "$found_sp26" ] && [ -d "$found_sp26" ]; then
    sp26_dir="$found_sp26"
    sp26_sub="${found_sp26##*/}"
    mw4_exe_path=$(mw4_find_file_ci "$sp26_dir" "sp26-cod.exe" 2>/dev/null || true)
    [ -n "$mw4_exe_path" ] && exe_rel="${sp26_sub}\\${mw4_exe_path##*/}"
  elif [ "$(basename -- "$mw4_dir" | tr '[:upper:]' '[:lower:]')" = "sp26" ] && mw4_find_file_ci "$(dirname -- "$mw4_dir")" "Randgrid.sys" >/dev/null 2>&1; then
    sp26_sub="$(basename -- "$mw4_dir")"
    mw4_dir=$(dirname -- "$mw4_dir")
    sp26_dir="$mw4_dir/$sp26_sub"
    mw4_exe_path=$(mw4_find_file_ci "$sp26_dir" "sp26-cod.exe" 2>/dev/null || true)
    [ -n "$mw4_exe_path" ] && exe_rel="${sp26_sub}\\${mw4_exe_path##*/}"
  else
    sp26_dir="$mw4_dir"
    mw4_exe_path=$(mw4_find_file_ci "$mw4_dir" "sp26-cod.exe" 2>/dev/null || true)
    [ -n "$mw4_exe_path" ] && exe_rel="${mw4_exe_path##*/}"
  fi
  [ -n "$mw4_exe_path" ] && [ -f "$mw4_exe_path" ] ||
    die "sp26/sp26-cod.exe was not found in \"$mw4_dir\"."

  mw4_ensure_crossarch_engine || die "Could not prepare Native ARM64 CrossArchitecture + Apple GPTK 4 engine."
  . "$kit/tools/digest.sh" || die "Missing file integrity helpers."
  mkdir -p "$mw4_ca_prefix" "$mw4_ca_cache" "$mw4_logs"
  local mw4_log="$home/logs/mw4.log"
  local gptk4_ver
  gptk4_ver=$(mw4_gptk4_version)
  mw4_gptk4_warn_if_old "$gptk4_ver" "$mw4_log" || true

  # Never leak Rosetta FrameGen, Rosetta audio shim, or base engine CX_ROOT into ARM64 CrossArch
  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT WINELOADER ROSETTA_ADVERTISE_AVX

  wine_bin="$mw4_ca_engine/bin/wine"
  export PATH="$mw4_ca_engine/bin:$PATH"
  export WINEPREFIX="$mw4_ca_prefix"
  export WINESERVER="$mw4_ca_engine/bin/wineserver"
  export WINEDLLPATH="$mw4_ca_engine/lib/wine"
  export WINEARCH=win64
  export WINEESYNC=1
  export WINEMSYNC=1
  export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
  export GST_REGISTRY_1_0="$mw4_ca_cache/gstreamer-registry.bin"
  export WINEDEBUG="${WINEDEBUG:--all}"
  # winedevice.exe is a background LSUIElement service: enable GCController
  # background event delivery so SDL2's MFI driver works without foreground focus.
  export SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS="${SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS:-1}"
  if [ -z "${SDL_JOYSTICK_HIDAPI+x}" ]; then
    # Without macOS Input Monitoring, SDL2's HIDAPI driver claims PS4/PS5/Switch
    # away from GCController (MFI) and then fails to open Bluetooth HID with
    # kIOReturnNotPermitted. Fall back to MFI + IOKit when not granted.
    if /usr/bin/python3 -I -c 'import ctypes, sys; cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"); cg.CGPreflightListenEventAccess.restype = ctypes.c_bool; sys.exit(0 if cg.CGPreflightListenEventAccess() else 1)' 2>/dev/null; then
      export SDL_JOYSTICK_HIDAPI_PS4="${SDL_JOYSTICK_HIDAPI_PS4:-1}"
      export SDL_JOYSTICK_HIDAPI_PS4_RUMBLE="${SDL_JOYSTICK_HIDAPI_PS4_RUMBLE:-1}"
      export SDL_JOYSTICK_HIDAPI_PS5="${SDL_JOYSTICK_HIDAPI_PS5:-1}"
      export SDL_JOYSTICK_HIDAPI_PS5_RUMBLE="${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE:-1}"
      export SDL_JOYSTICK_HIDAPI_SWITCH="${SDL_JOYSTICK_HIDAPI_SWITCH:-1}"
    else
      export SDL_JOYSTICK_HIDAPI=0
    fi
  fi

  # Keep game-dir x86_64 CRT/crack overrides off during wineboot, regedit, and sc
  # (appended immediately before game launch).
  local crt_prefix="C:\\mw4"
  [ -n "$sp26_sub" ] && crt_prefix="C:\\mw4\\${sp26_sub}"
  export WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b"

  # 1. Initialize isolated Native ARM64 CrossArchitecture prefix (one-time).
  #    Never pre-start wineserver -p* ahead of wineboot --init on an empty prefix:
  #    doing so causes services.exe to fail with ERROR_DIRECTORY (267) and drop
  #    PlugPlay/winebus/winehid. Run with WINEMSYNC=0 WINEESYNC=0 + wineserver -w.
  [ -f "$kit/tools/crossarch-prefix.sh" ] && . "$kit/tools/crossarch-prefix.sh"
  local prefix_fresh=0
  if [ ! -f "$mw4_ca_prefix/system.reg" ] || [ ! -d "$mw4_ca_prefix/drive_c/windows/system32" ]; then
    prefix_fresh=1
    step "Preparing isolated Native ARM64 CrossArchitecture prefix for Modern Warfare 4 (one-time setup)"
    mw4_stop_wineserver "$WINESERVER"
    WINEMSYNC=0 WINEESYNC=0 WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$wine_bin" wineboot --init < /dev/null > "$home/logs/mw4-crossarch-wineboot.log" 2>&1 ||
      die "Failed to initialize Modern Warfare 4 CrossArchitecture Wine prefix (see logs/mw4-crossarch-wineboot.log)."
    "$WINESERVER" -w < /dev/null >> "$home/logs/mw4-crossarch-wineboot.log" 2>&1 || true
  fi

  # Keep Documents prefix-local so macOS TCC never blocks configs or saves
  local udir
  for udir in "$mw4_ca_prefix/drive_c/users"/*; do
    [ -d "$udir" ] || continue
    case "${udir##*/}" in Public) continue ;; esac
    if [ -L "$udir/Documents" ]; then
      rm -f "$udir/Documents" && mkdir -p "$udir/Documents/Call of Duty/players"
    elif [ ! -d "$udir/Documents" ]; then
      mkdir -p "$udir/Documents/Call of Duty/players"
    fi
  done

  # Symlink user's game folder to C:\mw4 inside the isolated prefix:
  # zero duplication, zero modification of user files, and clean ASCII Win32 path even with
  # spaces, parentheses, Unicode, or external volumes.
  ln -sfn "$mw4_dir" "$mw4_ca_prefix/drive_c/mw4"

  # 2. Keep patched ARM64EC Wine modules, controller drivers, and GPTK 4 ARM64 Windows DLLs
  #    synchronized atomically in system32 (symlink-safe).
  local sys32="$mw4_ca_prefix/drive_c/windows/system32"
  local syswow64="$mw4_ca_prefix/drive_c/windows/syswow64"
  [ ! -L "$mw4_ca_prefix/drive_c/windows" ] && [ ! -L "$sys32" ] && [ ! -L "$sys32/drivers" ] ||
    die "Unsafe Modern Warfare 4 Wine prefix layout."
  mkdir -p "$sys32" "$sys32/drivers"
  local mod_name mod_src
  for mod_name in ci.dll bcrypt.dll winedevice-ec.exe winedevice.exe services.exe ntoskrnl.exe ntdll.dll kernelbase.dll kernel32.dll win32u.dll winemac.drv; do
    mod_src="$mw4_ca_engine/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    (mw4_sync_module "$mod_src" "$sys32/$mod_name") ||
      die "Could not synchronize $mod_name in Modern Warfare 4's ARM64 prefix."
  done
  for mod_name in winebus.sys winehid.sys hidclass.sys hidparse.sys; do
    mod_src="$mw4_ca_engine/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    (mw4_sync_module "$mod_src" "$sys32/drivers/$mod_name") ||
      die "Could not synchronize drivers/$mod_name in Modern Warfare 4's ARM64 prefix."
  done
  if [ -d "$syswow64" ] && [ ! -L "$syswow64" ] && [ -f "$mw4_ca_engine/lib/wine/i386-windows/bcrypt.dll" ]; then
    (mw4_sync_module "$mw4_ca_engine/lib/wine/i386-windows/bcrypt.dll" "$syswow64/bcrypt.dll") ||
      die "Could not synchronize 32-bit bcrypt.dll in Modern Warfare 4's ARM64 prefix."
  fi
  local dll bn
  for dll in "$mw4_gptk4_dir/wine/aarch64-windows"/*.dll; do
    [ -f "$dll" ] || continue
    bn=$(basename "$dll")
    [ "$bn" = "nvngx-on-metalfx.dll" ] && continue
    (mw4_sync_module "$dll" "$sys32/$bn") ||
      die "Could not synchronize $bn in Modern Warfare 4's ARM64 prefix."
  done
  if [ -f "$mw4_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" ]; then
    for bn in nvngx.dll _nvngx.dll; do
      (mw4_sync_module "$mw4_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$sys32/$bn") ||
        die "Could not synchronize $bn in Modern Warfare 4's ARM64 prefix."
    done
  fi

  # 3. Configure CrossArchitecture translator registration, Wine Mac Driver,
  #    DllOverrides, Windows 10 22H2 build, HAGS (for Metal 4 DLSS FG), and 30 s TDR delay (cached by SHA-256).
  local reg_file="$mw4_ca_prefix/drive_c/mw4-crossarch-setup.reg"
  cat > "$reg_file" <<'REG'
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\Software\Microsoft\Wow64\amd64]
@="libcrossarchitecture.dll"

[HKEY_LOCAL_MACHINE\Software\Microsoft\Windows NT\CurrentVersion]
"CurrentBuild"="19045"
"CurrentBuildNumber"="19045"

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
  local ca_reg_sig ca_reg_stamp="$mw4_ca_prefix/.sil-mw4-ca-reg-sig" ca_reg_rc
  if [ "$prefix_fresh" = 0 ] && declare -F sil_ca_prefix_needs_service_repair >/dev/null 2>&1 &&
     sil_ca_prefix_needs_service_repair "$mw4_ca_prefix"; then
    step "Repairing Modern Warfare 4 Wine controller services (keeps saves and settings)"
    sil_ca_repair_prefix_services "$mw4_ca_prefix" "$wine_bin" "$WINESERVER" "$home/logs/mw4-crossarch-wineboot.log" "$ca_reg_stamp" ||
      die "Failed to repair Modern Warfare 4 Wine controller services (see logs/mw4-crossarch-wineboot.log)."
  fi
  ca_reg_sig=$(sil_digest_files "$reg_file" "$mw4_ca_engine/lib/wine/aarch64-unix/ntdll.so") ||
    die "Could not verify CrossArchitecture Wine setup files."
  if [ "$(cat "$ca_reg_stamp" 2>/dev/null || true)" != "$ca_reg_sig" ]; then
    mw4_start_wineserver
    WINEDEBUG="-all,+err" "$wine_bin" regedit "C:\\${reg_file##*/}" </dev/null >>"$home/logs/mw4-crossarch-wineboot.log" 2>&1 || {
      ca_reg_rc=$?
      rm -f "$reg_file"
      die "CrossArchitecture Wine registry setup failed (exit $ca_reg_rc). See logs/mw4-crossarch-wineboot.log."
    }
    printf '%s\n' "$ca_reg_sig" > "$ca_reg_stamp" || die "Could not save CrossArchitecture Wine setup status."
    mw4_stop_wineserver "$WINESERVER"
  fi
  rm -f "$reg_file"

  # 4. Universal Apple Silicon hardware detection (M1-M6+, Base/Pro/Max/Ultra, RAM, P-cores)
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

  # Generation-weighted per-core GPU throughput factor (x10):
  # M1=10, M2=12, M3=14, M4=16, M5=19, M6+=22
  if [ "$chip_gen" -ge 6 ]; then gpu_weight=22
  elif [ "$chip_gen" -eq 5 ]; then gpu_weight=19
  elif [ "$chip_gen" -eq 4 ]; then gpu_weight=16
  elif [ "$chip_gen" -eq 3 ]; then gpu_weight=14
  elif [ "$chip_gen" -eq 2 ]; then gpu_weight=12
  else gpu_weight=10; fi
  gpu_score=$(( gpu_cores * gpu_weight ))

  # Tier 1 (<240): M1/M2/M3/M4 base, M1 Pro, M2 Pro -> 1080p 1x
  # Tier 2 (240..419): M1 Max, M2 Max 30c, M3 Pro 18c, M4/M5 Pro -> 1440p 1x
  # Tier 3 (>=420): M2 Max 38c, M3/M4/M5/M6+ Max & Ultra -> 1440p 1x High/Quality
  if [ "$gpu_score" -ge 420 ]; then gpu_tier=3
  elif [ "$gpu_score" -ge 240 ]; then gpu_tier=2
  else gpu_tier=1; fi

  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  if [ "$home" = "$HOME/Library/Application Support/Siliconium" ] &&
     [ -x "$dm_bin" ] && [ "$dm_bin" = "$kit/tools/displaymode" ]; then
    if pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null; then sleep 0.2; fi
    env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
  fi
  local cur_w=1920 cur_h=1080 cur_hz=60
  if [ -x "$dm_bin" ]; then
    read -r cur_w cur_h cur_hz < <("$dm_bin" current 2>/dev/null || echo "1920 1080 60")
    case "$cur_w" in ''|*[!0-9]*) cur_w=1920 ;; esac
    case "$cur_h" in ''|*[!0-9]*) cur_h=1080 ;; esac
    case "$cur_hz" in ''|*[!0-9]*) cur_hz=60 ;; esac
  fi

  local eff_display_mode="${STEAM_MW4_DISPLAY_MODE:-${DISPLAY_MODE:-1}}"
  local target_res="" cfg_w="$cur_w" cfg_h="$cur_h"
  # Accept positive dimensions within MW4's window limits. Invalid overrides
  # follow Automatic without rewriting the saved preference.
  local res_pattern='^[[:blank:]]*([1-9][0-9]{0,4})[[:blank:]]*([[:blank:]xX]|×)[[:blank:]]*([1-9][0-9]{0,4})[[:blank:]]*$'
  if [[ ${MW4_RES:-} =~ $res_pattern ]] && [ "${BASH_REMATCH[1]}" -le 32767 ] && [ "${BASH_REMATCH[3]}" -le 32767 ]; then
    cfg_w="${BASH_REMATCH[1]}"; cfg_h="${BASH_REMATCH[3]}"
    target_res="$cfg_w $cfg_h"
  elif [ "${MW4_RES:-}" = none ] || [ "$eff_display_mode" = 0 ]; then
    target_res="none"
  else
    if [ "$gpu_tier" -lt 2 ] && [ "$cur_w" -gt 1920 ]; then
      cfg_w=1920; cfg_h=1080
    elif [ "$gpu_tier" -ge 2 ] && [ "$cur_w" -gt 2560 ]; then
      cfg_w=2560; cfg_h=1440
    fi
    target_res="$cfg_w $cfg_h"
  fi

  # A known unsupported mode leaves the desktop unchanged. Use its dimensions
  # for the first preset and skip the hold. A failed query can still be retried.
  local mode_plan plan_kind
  if [ "$target_res" != none ] && [ -x "$dm_bin" ] &&
     mode_plan=$(env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" plan "$cfg_w" "$cfg_h" 2>/dev/null); then
    read -r _ _ _ plan_kind _ <<< "$mode_plan"
    if [ "$plan_kind" = none ]; then
      printf 'MW4: %sx%s at 1x unavailable. Keeping the %sx%s desktop.\n' \
        "$cfg_w" "$cfg_h" "$cur_w" "$cur_h" >> "$home/logs/displaymode.log" || true
      target_res=none
      cfg_w="$cur_w"; cfg_h="$cur_h"
    fi
  fi

  # 5. Apply the initial preset once. Repair Metal lighting and stability on every launch.
  local ca_mtl4="${MW4_D3DM_MTL4:-1}" ca_mfx="${MW4_METALFX:-1}" ca_dlss_fg="${MW4_DLSS_FG:-auto}"
  if [ "$ca_mfx" != "0" ] && ! mw4_has_metalfx_dll "$mw4_gptk4_dir" "$sys32"; then
    step "Warning: nvngx-on-metalfx.dll is missing from Apple GPTK 4 / system32; disabling MetalFX (D3DM_ENABLE_METALFX=0) to avoid startup crash. Re-import GPTK 4.0b4+ to restore MetalFX."
    printf '%s Warning: nvngx-on-metalfx.dll missing from GPTK 4 / system32; degrading D3DM_ENABLE_METALFX=0\n' \
      "$(date +%FT%T)" >> "$mw4_log"
    ca_mfx="0"
  fi
  local perf_tune="${MW4_PERF_TUNE:-1}"
  /usr/bin/python3 -I - "$mw4_ca_prefix" "$cfg_w" "$cfg_h" "$mem_gb" "$gpu_cores" "$pcores" "$gpu_tier" "$chip_gen" "$ca_mtl4" "$ca_mfx" "$ca_dlss_fg" "$perf_tune" <<'PY' 2>/dev/null || die "Could not update the MW4 settings. Check that the game is closed and the profile is writable."
import glob, os, re, sys
import json, stat, tempfile
from pathlib import Path
pfx, cfg_w, cfg_h = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
mem_gb, gpu_cores, pcores = int(sys.argv[4]), int(sys.argv[5]), int(sys.argv[6])
gpu_tier, chip_gen = int(sys.argv[7]), int(sys.argv[8])
ca_mtl4, ca_mfx, ca_dlss_fg, perf_tune = sys.argv[9], sys.argv[10], sys.argv[11], sys.argv[12]

native_dlss_fg_avail = (ca_mtl4 == "1" and ca_mfx == "1")
hw_sig = f"mw4-v2:M{chip_gen}:{mem_gb}g:{gpu_cores}g:t{gpu_tier}:{pcores}p"
profile_sig = f"mw4-profile-v1:M{chip_gen}:{mem_gb}g:{gpu_cores}g:t{gpu_tier}:{pcores}p"
prefix = Path(pfx).resolve()
preset_stamp = prefix / ".sil-mw4-preset-v2"
legacy_stamp = prefix / ".sil-mw4-preset-v1"
previous = preset_stamp if preset_stamp.exists() else legacy_stamp
cur_sig = previous.read_text().strip() if previous.exists() else ""
apply_preset = perf_tune != "0" and cur_sig != hw_sig

def hardware_defaults(mem_gb, gpu_tier, pcores):
    if mem_gb > 36:
        tex_q, vram_scale, world_stream = "0", "0.720000", "High"
    elif mem_gb > 20:
        tex_q, vram_scale, world_stream = "1", "0.600000", "High"
    elif mem_gb <= 12:
        # 8-12 GB unified RAM safety tier: protect low-RAM Macs from swap/OOM cliffs.
        tex_q, vram_scale, world_stream = "2", "0.450000", "Low"
    else:
        # 16-18 GB unified RAM: live-verified on M1 Pro 16 GB with TextureQuality=1 + WorldStreamingQuality=High
        # + VideoMemoryScaleMP=0.55 + GPUUploadHeaps=false -> crisp textures, 34-37 FPS, zero swap cliff.
        tex_q, vram_scale, world_stream = "1", "0.550000", "High"

    if gpu_tier >= 3:
        dlss_mode = "Maximum Quality"
        model_q, terrain_q = "High Quality", "High"
        shadow_q, shadow_filt, vol_q = "Medium", "Medium", "QUALITY_MEDIUM"
        ao_q, part_q = "Low", "medium"
    elif gpu_tier == 2:
        dlss_mode = "Balanced"
        model_q, terrain_q = "High Quality", "Medium"
        shadow_q, shadow_filt, vol_q = "Low", "Low", "QUALITY_LOW"
        ao_q, part_q = "Off", "low"
    else:
        dlss_mode = "Maximum Performance"
        model_q, terrain_q = "Medium Quality", "Very Low"
        shadow_q, shadow_filt, vol_q = "Very_Low", "Low", "QUALITY_LOW"
        ao_q, part_q = "Off", "very low"

    workers = "8" if pcores >= 12 else ("6" if pcores >= 8 else "4")
    return {
        "DLSSPerfModeMP": dlss_mode,
        "TextureQuality": tex_q,
        "ModelQuality": model_q,
        "TerrainQuality": terrain_q,
        "WorldStreamingQuality": world_stream,
        "ShadowQuality": shadow_q,
        "ShadowFilteringQuality": shadow_filt,
        "StaticSunshadowClipmapResolution": "512" if gpu_tier < 2 else "1024",
        "ReflectionProbeHalfResolution": "true" if gpu_tier < 2 else "false",
        "VolumetricQuality@0": vol_q,
        "VolumetricQuality@1": vol_q,
        "AmbientLightingQuality": ao_q,
        "ParticleQuality": part_q,
        "PersistentDamageLayer": "false" if gpu_tier < 2 else "true",
        "CorpseLimit": "8" if gpu_tier < 2 else "28",
        "VideoMemoryScaleMP": vram_scale,
        "RendererWorkerCount": workers,
    }

dlss_fg_default = (native_dlss_fg_avail and (ca_dlss_fg == "1" or (ca_dlss_fg == "auto" and gpu_tier >= 2)))
aa_pref = "DLSS" if ca_mfx == "1" else "SMAA"

preset_kv = [
    ("Resolution", f"{cfg_w}x{cfg_h}"),
    ("WindowWidth", str(cfg_w)),
    ("WindowHeight", str(cfg_h)),
    ("ResolutionMultiplier", "100"),
    ("DisplayMode", "Fullscreen borderless window"),
    ("PreferredDisplayMode", "Fullscreen borderless window"),
    ("VSync", "disabled"),
    ("VSyncInMenu", "disabled"),
    ("AATechniquePreferredMP", aa_pref),
    ("DLSSModeMP@0", "DLSS"),
    ("DLSSModeMP@1", "DLSS"),
    ("DLSSSharpnessMP", "0.800000"),
    ("DLSSModelUI", "CNN"),
    ("DLSSFrameGeneration", "true" if dlss_fg_default else "false"),
    ("DLSSFrameGenerationmulti@0", "1"),
    ("DLSSFrameGenerationmulti@1", "1"),
    ("FSRFrameInterpolation", "false"),
    ("IntelXeFG", "false"),
    ("NvidiaReflex", "Enabled + boost"),
    ("CapFps", "true"),
    ("MaxFpsInMenu", "60"),
    ("MaxFpsOutOfFocus", "5"),
    ("SustainabilityMenuSceneResolution", "full"),
    ("TextureFilter", "aniso 16x"),
    ("SSRQuality@0", "Off"),
    ("SSRQuality@1", "Off"),
    ("ScreenSpaceShadowQuality", "Off"),
    ("WeatherGridVolumesQuality", "Off"),
    ("WaterCausticsMode", "Off"),
    ("EnableVelocityBasedBlur", "false"),
    ("MotionBlur", "Off"),
    ("WeaponMotionBlur", "false"),
    ("DofEnable", "Off"),
    ("BloodLimit", "true"),
    ("ShowBrass", "false"),
    ("GPUUploadHeaps", "false"),
    ("SkipIntro@1", "true"),
]

# A hardware change or first-boot snapshot may retune untouched defaults but
# must not overwrite custom resolution, graphics, frame generation or audio
# preferences chosen by the player during their first session.
initial = {}
old_defaults = {}
new_defaults = {}
initial_snap = prefix / ".sil-mw4-initial-v1.json"
snap_data = {}
if initial_snap.is_file() and not initial_snap.is_symlink():
    try:
        snap_data = json.loads(initial_snap.read_text())
    except (OSError, ValueError):
        snap_data = {}
if apply_preset:
    if not previous.exists():
        first_preset = dict(preset_kv)
        first_preset.update(hardware_defaults(mem_gb, gpu_tier, pcores))
        snap_gfx = snap_data.get("graphics") if isinstance(snap_data, dict) else None
        if isinstance(snap_gfx, dict) and snap_gfx:
            old_defaults = {k: v for k, v in snap_gfx.items() if k in first_preset}
            new_defaults = first_preset
        else:
            initial = first_preset
    else:
        old = re.fullmatch(r"mw4-v[12]:M\d+:(\d+)g:\d+g:t(\d+):(\d+)p", cur_sig)
        if old:
            old_defaults = hardware_defaults(*map(int, old.groups()))
            new_defaults = hardware_defaults(mem_gb, gpu_tier, pcores)

# The gotg.exe guard needs both values on Low even with the preset off.
always_kv = [
    ("ShaderQuality", "Low"),
    ("ShadingQuality", "Low"),
    ("Tessellation", "0_Off"),
    ("DxrMode@0", "Off"),
    ("DxrMode@1", "Off"),
    ("DisableHWChangeDetection", "true"),
    ("DynamicSceneResolution", "false"),
    ("VRS", "false"),
    ("HDR", "Off"),
    ("WindowsSonicEnable", "false"),
    ("AudioWantedChannelsNumber", "2"),
]
if ca_mfx == "0":
    always_kv.append(("AATechniquePreferredMP", "SMAA"))
if not native_dlss_fg_avail or ca_dlss_fg == "0":
    always_kv.append(("DLSSFrameGeneration", "false"))
elif ca_dlss_fg == "1":
    always_kv.append(("DLSSFrameGeneration", "true"))
    always_kv.append(("DLSSFrameGenerationmulti@0", "1"))
    always_kv.append(("DLSSFrameGenerationmulti@1", "1"))
    always_kv.append(("FSRFrameInterpolation", "false"))
    always_kv.append(("IntelXeFG", "false"))

http_stream_mb = "1024" if mem_gb <= 12 else ("2048" if mem_gb <= 20 else "4096")
profile_preset_kv = [
    ("AudioMixPreset", "headphones"),
    ("ImmerseSpatialAudio", "false"),
    ("ThxLssEnabled", "false"),
    ("MonoSound", "false"),
    ("EffectsVolume", "1.000000"),
    ("VoiceVolume", "1.000000"),
    ("Volume", "1.000000"),
    ("HTTPStreamUsageLimit", "true"),
    ("HTTPStreamLimitMBytes", http_stream_mb),
]

# Match the key and slot exactly. Preserve all other bytes, including CRLF,
# the BOM, comments, indentation, and the absence of a final newline.
setting = re.compile(
    r"^(\ufeff?[ \t]*(\w+)@(\d+)(?:;[^=\r\n]*)?[ \t]*=[ \t]*)"
    r"([^\r\n]*?)(?=[ \t]*(?://[^\r\n]*)?\r?$)", re.MULTILINE)

def atomic_write(path, data):
    mode = stat.S_IMODE(path.stat().st_mode) if path.exists() else 0o600
    fd, tmp = tempfile.mkstemp(dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as f:
            os.fchmod(fd, mode)
            f.write(data)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)

def update_profiles(pattern, values, migrate=False, old_map=None, new_map=None):
    players = "drive_c/users/*/AppData/Local/Activision/Call of Duty/players"
    if old_map is None:
        old_map = old_defaults
    if new_map is None:
        new_map = new_defaults
    found = False
    for path in sorted(prefix.glob(players + "/" + pattern)):
        if path.is_symlink() or not path.is_file() or not re.search(r"\.txt\d*$", path.name) or prefix not in path.resolve().parents:
            continue
        original = path.read_bytes().decode("utf-8", "surrogateescape")
        def replace(m):
            nonlocal found
            head, name, slot, current = m.groups()
            key = f"{name}@{slot}"
            if key not in values and key not in old_map:
                key = name
            if key in values:
                found = True
                return head + values[key]
            if migrate and key in old_map:
                found = True
                if old_map[key] == current:
                    return head + new_map[key]
            return m.group()
        updated = setting.sub(replace, original)
        if updated != original:
            atomic_write(path, updated.encode("utf-8", "surrogateescape"))
    return found

reflection_stages = os.environ.get("MW4_REFLECTION_STAGES")
if reflection_stages in ("1", "2"):
    always_kv.append(("ReflectionProbeRelighting", reflection_stages))

# One-time non-destructive thermal & HTTP stream cap upgrade on existing prefixes
# ONLY when keys are still at exact raw IW9 stock defaults (never touches MaxFpsInGame
# or customized user caps).
thermal_stamp = prefix / ".sil-mw4-thermal-v1"
thermal_done = set()
if thermal_stamp.is_file() and not thermal_stamp.is_symlink():
    try:
        thermal_done = set(thermal_stamp.read_text().split())
    except OSError:
        thermal_done = set()
orig_thermal_done = set(thermal_done)

if perf_tune != "0" and "gfx" not in thermal_done and not initial:
    for tk, (t_old, t_new) in (
        ("CapFps", ("false", "true")),
        ("MaxFpsInMenu", ("120", "60")),
        ("MaxFpsOutOfFocus", ("30", "5")),
    ):
        if tk not in old_defaults:
            old_defaults[tk] = t_old
            new_defaults[tk] = t_new

graphics = {**initial, **dict(always_kv)}
found_gfx = update_profiles("s.1.0.cod26.txt*", graphics, migrate=True)
if found_gfx and apply_preset:
    atomic_write(preset_stamp, (hw_sig + "\n").encode())
if found_gfx and perf_tune != "0":
    thermal_done.add("gfx")

profile_stamp = prefix / ".sil-mw4-profile-preset-v1"
# Legacy prefixes may have a customized audio profile without an audio stamp.
if perf_tune != "0" and not legacy_stamp.exists() and not os.path.lexists(profile_stamp):
    snap_audio = snap_data.get("audio") if isinstance(snap_data, dict) else None
    audio_map = dict(profile_preset_kv)
    if isinstance(snap_audio, dict) and snap_audio:
        old_audio = {k: v for k, v in snap_audio.items() if k in audio_map}
        audio_updated = update_profiles("*/g.cod26.1.0.l.txt*", {}, migrate=True, old_map=old_audio, new_map=audio_map)
    else:
        audio_updated = update_profiles("*/g.cod26.1.0.l.txt*", audio_map)
    if audio_updated:
        atomic_write(profile_stamp, (profile_sig + "\n").encode())
        thermal_done.add("http")
elif perf_tune != "0" and "http" not in thermal_done:
    http_old = {"HTTPStreamUsageLimit": "false", "HTTPStreamLimitMBytes": "0"}
    http_new = {"HTTPStreamUsageLimit": "true", "HTTPStreamLimitMBytes": http_stream_mb}
    if update_profiles("*/g.cod26.1.0.l.txt*", {}, migrate=True, old_map=http_old, new_map=http_new):
        thermal_done.add("http")

if perf_tune != "0" and thermal_done != orig_thermal_done and not thermal_stamp.is_symlink():
    atomic_write(thermal_stamp, ("\n".join(sorted(thermal_done)) + "\n").encode())

if initial_snap.is_file() and preset_stamp.exists() and (legacy_stamp.exists() or os.path.lexists(profile_stamp)):
    try:
        initial_snap.unlink()
    except OSError:
        pass
PY

  # Clear stale Safe Mode crash marker so "Run in Safe Mode?" never blocks launch
  mw4_clear_locks "$mw4_dir" "$sp26_dir"

  # 6. Switch display to 1x target resolution BEFORE wineserver boots, with TRIPLE-REDUNDANT
  #    HiDPI + Game Mode auto-restore on normal quit, Cmd+Q, Stop, or crash.
  dm_pid="" wine_pid="" prompts_pid="" drv_name="" has_randgrid=0 mw4_cleaned=0 mw4_cancelled=0
  gpctl="/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl"
  cleanup_mw4() {
    [ "$mw4_cleaned" = 1 ] && return 0
    mw4_cleaned=1
    trap - EXIT
    trap 'mw4_cancelled=1' INT TERM
    unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
    if [ -n "${prompts_pid:-}" ]; then
      kill -TERM "$prompts_pid" 2>/dev/null || true
      wait "$prompts_pid" 2>/dev/null || true
      prompts_pid=""
    fi
    if [ -n "${wine_pid:-}" ] && kill -0 "$wine_pid" 2>/dev/null; then
      kill -TERM "$wine_pid" 2>/dev/null || true
    fi
    if type mw4_reap_crash_handlers >/dev/null 2>&1; then
      mw4_reap_crash_handlers
    fi
    [ -x "$gpctl" ] && "$gpctl" game-mode set auto >/dev/null 2>&1 || true
    # Return the desktop as soon as the game exits. Wine service shutdown
    # can take several seconds. Only signal this launch's display helper.
    if [ -n "${dm_pid:-}" ] && kill -0 "$dm_pid" 2>/dev/null; then
      kill -TERM "$dm_pid" 2>/dev/null || true
      wait "$dm_pid" 2>/dev/null || true
    fi
    if [ -x "$dm_bin" ]; then
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore-gamma 2>/dev/null || true
    fi
    if [ "$has_randgrid" = 1 ] && [ -n "$drv_name" ]; then
      WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
        "$wine_bin" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
      sleep 0.2
    fi
    "$WINESERVER" -k 2>/dev/null || true
    local _ws_wait="" _ws_i=0
    "$WINESERVER" -w 2>/dev/null &
    _ws_wait=$!
    while [ "$_ws_i" -lt 25 ] && kill -0 "$_ws_wait" 2>/dev/null; do
      sleep 0.1
      _ws_i=$((_ws_i + 1))
    done
    if kill -0 "$_ws_wait" 2>/dev/null; then
      "$WINESERVER" -k9 2>/dev/null || true
      kill -TERM "$_ws_wait" 2>/dev/null || true
    fi
    wait "$_ws_wait" 2>/dev/null || true
    mw4_clear_locks "$mw4_dir" "$sp26_dir"
  }
  trap cleanup_mw4 EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  if [ "$target_res" != "none" ]; then
    local _dm_i _dm_ready=0
    if [ -x "$dm_bin" ]; then
      env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" "$cfg_w" "$cfg_h" $$ >> "$home/logs/displaymode.log" 2>&1 &
      dm_pid=$!
      for ((_dm_i=0; _dm_i<30; _dm_i++)); do
        kill -0 "$dm_pid" 2>/dev/null || break
        # The previous desktop can already be 1x. Check the actual dimensions
        # and scale together, never the helper's proposed game mode.
        if env -u DYLD_INSERT_LIBRARIES "$dm_bin" info 2>/dev/null |
           awk -v w="$cfg_w" -v h="$cfg_h" '
             $0 == "desktop_width=" w  { width = 1 }
             $0 == "desktop_height=" h { height = 1 }
             $0 == "desktop_kind=1x"   { unscaled = 1 }
             END { exit !(width && height && unscaled) }
           ' && kill -0 "$dm_pid" 2>/dev/null; then
          _dm_ready=1
          break
        fi
        sleep 0.1
      done
    fi
    if [ "$_dm_ready" = 0 ]; then
      printf 'MW4 could not confirm %sx%s at 1x. Continuing with the current display mode.\n' \
        "$cfg_w" "$cfg_h" >> "$home/logs/displaymode.log" || true
    fi
  fi

  # 7. Start persistent ARM64 wineserver (with msync mach_vm_map KERN_NO_SPACE guard)
  #    & Ricochet Randgrid.sys kernel driver (hosted via winedevice-ec.exe)
  mw4_start_wineserver
  local rg_path
  rg_path=$(mw4_find_file_ci "$mw4_dir" "Randgrid.sys" 2>/dev/null || true)
  if [ -z "$rg_path" ] && [ "$sp26_dir" != "$mw4_dir" ]; then
    rg_path=$(mw4_find_file_ci "$sp26_dir" "Randgrid.sys" 2>/dev/null || true)
  fi
  if [ -n "$rg_path" ] && [ -f "$rg_path" ]; then
    has_randgrid=1
    drv_name=$(mw4_detect_driver_name "$mw4_dir")
    local win_rg="C:\\mw4\\${rg_path##*/}"
    [ "${rg_path%/*}" = "$sp26_dir" ] && [ -n "$sp26_sub" ] && win_rg="C:\\mw4\\${sp26_sub}\\${rg_path##*/}"
    mw4_start_randgrid "$wine_bin" "$mw4_log" "$drv_name" "$win_rg" || true
  fi

  # Append MW4's bundled x86_64 crack/CRT overrides AFTER wineboot, regedit, and sc
  # (keeps ARM64EC ucrtbase as Wine builtin).
  export WINEDLLOVERRIDES="${WINEDLLOVERRIDES};steam_api64=n,b;rex_sp=n,b;${crt_prefix}\\vcruntime140,${crt_prefix}\\vcruntime140_1,${crt_prefix}\\msvcp140,${crt_prefix}\\concrt140=n,b"

  # 8. Export Apple GPTK 4 (Metal 4 + MetalFX Temporal) + D3DMetal IR settings
  #    + persistent per-backend/bounds/NaN Metal shader cache + macOS Game Mode.
  #    - D3DM_EXE_OVERRIDE=gotg.exe enables D3DMetal's low-cost fragment-output
  #      NaN-to-zero guard (paired with ShaderQuality=Low + ShadingQuality=Low
  #      for clean faces and eyes).
  #    - D3DM_BOUNDS_CHECK=1 prevents out-of-bounds GPU writes from corrupting
  #      native UI keycap textures once Metal heap allocations grow past ~5 GB.
  #    - On M2+ (Apple8+, matching D3DMCompiler's 0x3f0 IRCompilerEnableShaderDetection=1
  #      threshold), keep Apple's NaN/Inf guards on by default so unsanitized NaN texture
  #      samples cannot collapse shaded lighting or trigger shader faults under gotg.exe;
  #      M1 (Apple7) keeps spill defaults (0).
  #    - Keep the three LLVM/AIR compiler overrides unset by default so AGX
  #      register spills under bounds checking stay low (opt-in via MW4_*=1).
  #    - Triple buffering (WINE_METAL_MAX_DRAWABLES=3) smooths 1% lows and
  #      eliminates >100 ms hitches in GPU-bound stadium firefights.
  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$mw4_ca_engine/lib/external/libd3dshared.dylib"
  export D3DM_EXE_OVERRIDE="${MW4_D3DM_EXE_OVERRIDE:-gotg.exe}"
  export D3DM_MTL4="$ca_mtl4"
  export D3DM_SUPPORT_DXR="${D3DM_SUPPORT_DXR:-0}"
  export D3DM_ENABLE_METALFX="$ca_mfx"
  export D3DM_NVNGX_PATH="C:\\windows\\system32"
  local nan_default="0"
  if [ "${chip_gen:-1}" -ge 2 ]; then nan_default="1"; fi
  export D3DM_BOUNDS_CHECK="${MW4_D3DM_BOUNDS_CHECK:-1}"
  export D3DM_SAMPLE_NAN_TO_ZERO="${MW4_D3DM_SAMPLE_NAN_TO_ZERO:-$nan_default}"
  export D3DM_FLUSH_POS_INF_TO_NAN="${MW4_D3DM_FLUSH_POS_INF_TO_NAN:-$nan_default}"
  export D3DM_POSITION_INVARIANCE="${MW4_D3DM_POSITION_INVARIANCE:-0}"
  if [ "${MW4_AIR_DISCARD_NORETURN:-0}" != 0 ]; then export AIR_DISCARD_FRAGMENT_NORETURN="$MW4_AIR_DISCARD_NORETURN"; else unset AIR_DISCARD_FRAGMENT_NORETURN; fi
  if [ "${MW4_METALFE_REASSOCIATE:-0}" != 0 ]; then export METALFE_EARLY_REASSOCIATE="$MW4_METALFE_REASSOCIATE"; else unset METALFE_EARLY_REASSOCIATE; fi
  if [ "${MW4_AGX3_HOIST:-0}" != 0 ]; then export LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF="$MW4_AGX3_HOIST"; else unset LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF; fi
  local ca_cache_tag="mtl${D3DM_MTL4}.bc${D3DM_BOUNDS_CHECK}"
  if [ "$D3DM_SAMPLE_NAN_TO_ZERO" != "0" ] || [ "$D3DM_FLUSH_POS_INF_TO_NAN" != "0" ]; then
    ca_cache_tag="${ca_cache_tag}.nan1"
  fi
  if [ -n "${AIR_DISCARD_FRAGMENT_NORETURN:-}${METALFE_EARLY_REASSOCIATE:-}${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-}" ]; then
    ca_cache_tag="${ca_cache_tag}.opt1"
  fi
  local mw4_os_build=""
  if [ "${MW4_OS_BUILD+x}" = x ]; then
    mw4_os_build="$MW4_OS_BUILD"
  else
    mw4_os_build=$(/usr/sbin/sysctl -n kern.osversion 2>/dev/null || true)
  fi
  mw4_os_build=$(printf '%s' "$mw4_os_build" | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9')
  if [ -n "$mw4_os_build" ]; then
    ca_cache_tag="${ca_cache_tag}.os${mw4_os_build}"
  fi
  export DIRHELPER_USER_DIR_SUFFIX="${MW4_CACHE_SUFFIX:-io.siliconium.mw4.crossarch.${ca_cache_tag}}"
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${MW4_HUD:-0}}"
  export WINE_METAL_MAX_DRAWABLES="${MW4_MAX_DRAWABLES:-3}"
  [ -x "$gpctl" ] && "$gpctl" game-mode set on >/dev/null 2>&1 || true

  local eff_maxfps="${STEAM_MW4_MAXFPS:-${MW4_MAX_FPS:-${MAXFPS:-}}}"
  if [ -n "$eff_maxfps" ] && [ "$eff_maxfps" != "0" ] && [ "$eff_maxfps" != "auto" ]; then
    export D3DM_MAX_FPS="$eff_maxfps"
  else
    unset D3DM_MAX_FPS
  fi

  # Collect launch args dynamically from !start_sp26.bat
  local launch_args=() arg_line
  while IFS= read -r arg_line; do
    [ -n "$arg_line" ] && launch_args+=("$arg_line")
  done < <(mw4_detect_launch_args "$mw4_dir")
  if [ -n "${GAME_ARGS:-}" ]; then
    # shellcheck disable=SC2206
    launch_args+=($GAME_ARGS)
  fi

  local session_log="$mw4_logs/$(date +%Y%m%dT%H%M%S)-crossarch-$$.log"
  local mtl_ver=3
  [ "$D3DM_MTL4" = 1 ] && mtl_ver=4
  printf '%s\n' "--- $(date) Call of Duty: Modern Warfare 4 [Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 (${gptk4_ver}) + Metal ${mtl_ver}] dir=$mw4_dir res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p driver=${drv_name:-none} metalfx=${D3DM_ENABLE_METALFX} mtl4=${D3DM_MTL4} bounds=${D3DM_BOUNDS_CHECK} nan=${D3DM_SAMPLE_NAN_TO_ZERO},${D3DM_FLUSH_POS_INF_TO_NAN} llvm=${AIR_DISCARD_FRAGMENT_NORETURN:-0},${METALFE_EARLY_REASSOCIATE:-0},${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-0} dlss_fg=${ca_dlss_fg} refl=${MW4_REFLECTION_STAGES:-keep} drawables=${WINE_METAL_MAX_DRAWABLES} cache=${DIRHELPER_USER_DIR_SUFFIX} args=${launch_args[*]}" >> "$mw4_log"
  printf 'session log: %s\n' "$session_log" >> "$mw4_log"

  step "Launching Call of Duty: Modern Warfare 4 (Native ARM64 CrossArchitecture + Apple GPTK 4 Metal ${mtl_ver})…"
  cd "$mw4_ca_prefix/drive_c/mw4" || die "Could not enter Modern Warfare 4 game folder."

  local rc=0 launch_epoch game_debug="$WINEDEBUG"
  local reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
  local mw4_dyld="${DYLD_INSERT_LIBRARIES:-}"
  if [ "${MW4_REFLEX_SLEEP:-1}" != 0 ] && [ "${SIL_REFLEX_SLEEP:-1}" != 0 ] && [ -f "$reflex_dylib" ]; then
    mw4_dyld="${mw4_dyld:+${mw4_dyld}:}$reflex_dylib"
  fi
  launch_epoch=$(date +%s)
  if [ "$game_debug" = -all ]; then game_debug="-all,err+virtual,err+seh"; fi
  if [ -n "$mw4_dyld" ]; then
    SIL_REFLEX_EXE="sp26-cod.exe" DYLD_INSERT_LIBRARIES="$mw4_dyld" \
      WINEDEBUG="$game_debug" "$wine_bin" "C:\\mw4\\${exe_rel}" "${launch_args[@]}" > "$session_log" 2>&1 &
  else
    WINEDEBUG="$game_debug" "$wine_bin" "C:\\mw4\\${exe_rel}" "${launch_args[@]}" > "$session_log" 2>&1 &
  fi
  wine_pid=$!

  # The optional key labels run outside Wine and never receive input.
  local prompts_bin="$kit/../../Helpers/MW4DialogueKeys"
  if [ "${MW4_DIALOGUE_KEYS:-0}" = 1 ] && [ -x "$prompts_bin" ]; then
    env -u DIRHELPER_USER_DIR_SUFFIX -u MTL_HUD_ENABLED -u MTL_HUD_LOG_ENABLED \
      "$prompts_bin" --pid "$wine_pid" >> "$mw4_log" 2>&1 &
    prompts_pid=$!
  fi

  mw4_wait_for_game "$wine_pid" "$session_log" "$mtl_ver" "$1" || rc=$?
  wine_pid=""
  printf 'exit rc=%s at %s\n' "$rc" "$(date)" >> "$mw4_log"
  cleanup_mw4
  trap - EXIT INT TERM
  [ "$mw4_cancelled" = 0 ] || exit 143

  local crash_summary=""
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 75 ] && [ "$rc" -ne 130 ] && [ "$rc" -ne 137 ] && [ "$rc" -ne 143 ]; then
    crash_summary=$(mw4_summarize_crash "$mw4_ca_prefix" "$launch_epoch" 2>/dev/null || true)
    if [ -n "$crash_summary" ]; then
      printf 'crash summary: %s\n' "$crash_summary" >> "$mw4_log"
      printf 'MW4 crash summary: %s\n' "$crash_summary" >&2
    fi
  fi

  if [ "$rc" = 75 ]; then
    if [ "$1" = 1 ]; then
      step "MW4 could not finish starting. Retrying once…"
      return 75
    fi
    die "MW4 could not start after two attempts. See logs/mw4/$(basename "$session_log")."
  fi
  # Exit codes 0, 137 (Cmd+Q SIGKILL), and 143 (Siliconium Stop SIGTERM) are clean exits
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 130 ] && [ "$rc" -ne 137 ] && [ "$rc" -ne 143 ]; then
    die "Call of Duty: Modern Warfare 4 exited unexpectedly (code $rc).${crash_summary:+ $crash_summary.} See logs/mw4/$(basename "$session_log")."
  fi
  return 0
}

case "${1:-}" in
launch)
  mw4_launch 1 || { [ "$?" = 75 ] && mw4_launch 2; }
  ;;
stop)   mw4_stop ;;
reset)
  mw4_stop
  /bin/bash "$kit/uninstall.sh" mw4
  ;;
*)
  die "usage: mw4.sh launch | stop | reset"
  ;;
esac
