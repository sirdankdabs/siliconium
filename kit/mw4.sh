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
#   - Isolated Metal cache:    DIRHELPER_USER_DIR_SUFFIX=io.siliconium.mw4.crossarch.mtl{0,1}.bc{0,1}[.sbm<mask>].nan{0,1}{0,1}[.snm<mask>].pi{0,1}.rgb{0,1}[.rtz{0,1}][.ffn{0,1}][.yld{0,1}][.coh<hex>][.eft2][.fsan1][.ov<tag>][.air1][.reassoc1][.hoist1][.g<gptk>][.os<build>]
#   - Read-only reuse of kit/payload/bo7/crossarch-overlay.tar.xz, cached ARM64 Wine archive,
#     and user-imported Apple GPTK 4 ($home/cache/gptk4/{D3DMetal,CrossArchitecture}.framework).
#   - Launches directly from OWN_MW4_DIR via prefix symlink (C:\mw4) with zero file
#     duplication and zero modification of the player's game files.
set -uo pipefail

kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$kit/tools/migrate.sh"
[ -f "$kit/tools/dx12-common.sh" ] && . "$kit/tools/dx12-common.sh"
[ -f "$kit/tools/dx12-display.sh" ] && . "$kit/tools/dx12-display.sh"
[ -f "$kit/tools/crossarch-engine.sh" ] && . "$kit/tools/crossarch-engine.sh"
if declare -F sil_dx12_load_settings >/dev/null 2>&1; then
  sil_dx12_load_settings "$home/settings.conf"
fi
mkdir -p "$home/logs" "$home/cache"
. "$kit/tools/dl-progress.sh"
[ -f "$kit/tools/crossarch-controllers.sh" ] && . "$kit/tools/crossarch-controllers.sh"

step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

mw4_ca_engine="$home/cache/mw4-crossarch-engine"
mw4_ca_prefix="$home/prefix-mw4-crossarch"
mw4_ca_cache="$home/cache/mw4-crossarch"
mw4_logs="$home/logs/mw4"

# On-demand signed ARM64 Wine runtime (shared download cache with BO7; open source)
mw4_ca_wine_url="https://github.com/callumgare/wine-mac-builds/releases/download/wine-macfixes-11.23-build8-macos-arm64/wine-macfixes-11.23-build8-macos-arm64.tar.xz"
mw4_ca_wine_sha256="8c201d6b3f7967790c528579186efd4633e526f759dd956a9ab04cc3514352f9"
mw4_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"

# User-imported Apple Game Porting Toolkit 4 (never bundled in Siliconium)
mw4_gptk4_dir="$home/cache/gptk4"
mw4_gptk4_fw="$mw4_gptk4_dir/D3DMetal.framework"
mw4_gptk4_ca_fw="$mw4_gptk4_dir/CrossArchitecture.framework"

mw4_macos_version() {
  declare -F sil_ca_macos_version >/dev/null 2>&1 || . "$kit/tools/crossarch-engine.sh"
  sil_ca_macos_version MW4_OS_VERSION
}

mw4_macos_major() {
  declare -F sil_ca_macos_major >/dev/null 2>&1 || . "$kit/tools/crossarch-engine.sh"
  sil_ca_macos_major "$(mw4_macos_version)"
}

mw4_macos_is_27_3_plus() {
  declare -F sil_ca_macos_is_27_3_plus >/dev/null 2>&1 || . "$kit/tools/crossarch-engine.sh"
  sil_ca_macos_is_27_3_plus "${1:-$(mw4_macos_version)}"
}

mw4_gptk4_is_older_than_4_0b4() {
  declare -F sil_ca_gptk4_compare_4_0b4 >/dev/null 2>&1 || . "$kit/tools/crossarch-engine.sh"
  [ "$(sil_ca_gptk4_compare_4_0b4 "${1:-}")" = "older" ]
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
  declare -F sil_dx12_find_file_ci >/dev/null 2>&1 || . "$kit/tools/dx12-common.sh"
  sil_dx12_find_file_ci "$1" "$2"
}

mw4_gptk4_bin() {
  declare -F sil_ca_gptk4_bin >/dev/null 2>&1 || . "$kit/tools/crossarch-engine.sh"
  sil_ca_gptk4_bin "$mw4_gptk4_fw"
}

mw4_gptk4_ca_bin() {
  declare -F sil_ca_gptk4_ca_bin >/dev/null 2>&1 || . "$kit/tools/crossarch-engine.sh"
  sil_ca_gptk4_ca_bin "$mw4_gptk4_ca_fw"
}

mw4_has_metalfx_dll() {   # [gptk4_dir] [sys32_dir]
  declare -F sil_ca_has_metalfx_dll >/dev/null 2>&1 || . "$kit/tools/crossarch-engine.sh"
  sil_ca_has_metalfx_dll aarch64-windows "${1:-$mw4_gptk4_dir}" "${2:-$mw4_ca_prefix/drive_c/windows/system32}"
}

mw4_gptk4_version() {
  declare -F sil_ca_gptk4_version >/dev/null 2>&1 || . "$kit/tools/crossarch-engine.sh"
  sil_ca_gptk4_version "$mw4_gptk4_dir"
}

mw4_has_gptk4_crossarch() {
  declare -F sil_ca_has_gptk4_crossarch >/dev/null 2>&1 || . "$kit/tools/crossarch-engine.sh"
  sil_ca_has_gptk4_crossarch "$mw4_gptk4_dir" "$mw4_ca_overlay" "$(mw4_macos_version)" 1
}

mw4_check_platform() {
  local is_arm64 os_ver os_major
  is_arm64=$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)
  if [ "$is_arm64" != "1" ] && [ "$(uname -m 2>/dev/null || true)" != "arm64" ]; then
    die "Call of Duty: Modern Warfare 4 requires an Apple Silicon Mac (M1 or newer)."
  fi
  os_ver=$(mw4_macos_version)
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

mw4_find_dir_ci() {   # <dir> <dirname> -> prints matching path
  local d=${1:-} want=${2:-} found=""
  [ -n "$d" ] && [ -d "$d" ] && [ -n "$want" ] || return 1
  if [ -d "$d/$want" ]; then
    printf '%s\n' "$d/$want"
    return 0
  fi
  found=$(/usr/bin/find "$d" -mindepth 1 -maxdepth 1 -type d -iname "$want" -print -quit 2>/dev/null || true)
  if [ -n "$found" ]; then
    printf '%s\n' "$found"
    return 0
  fi
  return 1
}

mw4_check_runtime_symlinks() {
  local p
  for p in "$home/cache" "$mw4_ca_cache" "$mw4_ca_engine" "$mw4_ca_engine.old" \
           "$mw4_ca_prefix" "$home/logs" "$mw4_logs" \
           "$home/logs/mw4.log" "$home/logs/displaymode.log" \
           "$mw4_ca_cache/launch.pid" "$mw4_ca_cache/driver.name"; do
    [ ! -L "$p" ] || die "Modern Warfare 4 needs its own isolated runtime folders (symlink rejected: $p)."
  done
}

mw4_check_disk_space() {   # <target_dir> <min_kib> <purpose>
  local dir=${1:-"$home"} min_kib=${2:-524288} purpose=${3:-"run Modern Warfare 4"}
  [ "${MW4_SKIP_DISK_CHECK:-0}" = 1 ] && return 0
  local probe="$dir" avail_kib="" avail_mb=0 need_mb=0
  while [ ! -d "$probe" ] && [ "$probe" != "/" ] && [ -n "$probe" ]; do
    probe=$(dirname -- "$probe")
  done
  [ -d "$probe" ] || return 0
  avail_kib=$(/bin/df -Pk "$probe" 2>/dev/null | awk 'NR==2 { print $4 }' || true)
  case "$avail_kib" in
    ''|*[!0-9]*) return 0 ;;
  esac
  if [ "$avail_kib" -lt "$min_kib" ]; then
    avail_mb=$((avail_kib / 1024))
    need_mb=$(((min_kib + 1023) / 1024))
    die "Not enough free disk space to ${purpose} (${avail_mb} MB available, at least ${need_mb} MB required)."
  fi
}

# Resolve OWN_MW4_DIR, auto-step up from sp26/ when parent holds Randgrid.sys or
# cod26.txt, reject .MacPacker-* temporary extraction dirs, and verify PE32+ x86-64
# sp26/sp26-cod.exe + corroborating MW4 data files.
mw4_resolve_game_dir() {
  mw4_dir="${OWN_MW4_DIR:-}"
  [ -n "$mw4_dir" ] && [ -d "$mw4_dir" ] ||
    die "Choose your Call of Duty: Modern Warfare 4 folder in Your Own Game Files first."
  mw4_dir=$(cd -P -- "$mw4_dir" 2>/dev/null && pwd -P) ||
    die "Cannot open the Call of Duty: Modern Warfare 4 folder."
  case "$mw4_dir/" in
    */.MacPacker-*/*) die "Wait for extraction to finish and select the final Modern Warfare 4 folder." ;;
  esac

  sp26_dir=""
  sp26_sub=""
  mw4_exe_path=""
  exe_rel=""
  local found_sp26="" parent_dir="" base_lower=""

  found_sp26=$(mw4_find_dir_ci "$mw4_dir" "sp26" 2>/dev/null || true)
  if [ -n "$found_sp26" ] && [ -d "$found_sp26" ]; then
    sp26_dir="$found_sp26"
    sp26_sub="${found_sp26##*/}"
    mw4_exe_path=$(mw4_find_file_ci "$sp26_dir" "sp26-cod.exe" 2>/dev/null || true)
    [ -n "$mw4_exe_path" ] && exe_rel="${sp26_sub}\\${mw4_exe_path##*/}"
  else
    base_lower=$(basename -- "$mw4_dir" | tr '[:upper:]' '[:lower:]')
    parent_dir=$(dirname -- "$mw4_dir")
    if [ "$base_lower" = "sp26" ] && {
      mw4_find_file_ci "$parent_dir" "Randgrid.sys" >/dev/null 2>&1 ||
      mw4_find_file_ci "$parent_dir" "cod26.txt" >/dev/null 2>&1
    }; then
      sp26_sub="$(basename -- "$mw4_dir")"
      mw4_dir="$parent_dir"
      case "$mw4_dir/" in
        */.MacPacker-*/*) die "Wait for extraction to finish and select the final Modern Warfare 4 folder." ;;
      esac
      sp26_dir="$mw4_dir/$sp26_sub"
      mw4_exe_path=$(mw4_find_file_ci "$sp26_dir" "sp26-cod.exe" 2>/dev/null || true)
      [ -n "$mw4_exe_path" ] && exe_rel="${sp26_sub}\\${mw4_exe_path##*/}"
    else
      sp26_dir="$mw4_dir"
      mw4_exe_path=$(mw4_find_file_ci "$mw4_dir" "sp26-cod.exe" 2>/dev/null || true)
      [ -n "$mw4_exe_path" ] && exe_rel="${mw4_exe_path##*/}"
    fi
  fi

  [ -n "$mw4_exe_path" ] && [ -f "$mw4_exe_path" ] && [ -s "$mw4_exe_path" ] ||
    die "sp26/sp26-cod.exe was not found or is empty in \"$mw4_dir\"."
  /usr/bin/file -b "$mw4_exe_path" | grep -q 'PE32+.*x86-64' ||
    die "Expected a 64-bit Windows (PE32+ x86-64) Modern Warfare 4 executable (sp26-cod.exe)."

  # Require at least one corroborating MW4 asset/metadata marker.
  if ! mw4_find_file_ci "$sp26_dir" "cod26.txt" >/dev/null 2>&1 &&
     ! mw4_find_file_ci "$mw4_dir" "cod26.txt" >/dev/null 2>&1 &&
     ! mw4_find_file_ci "$sp26_dir" "boot.ff" >/dev/null 2>&1 &&
     ! mw4_find_file_ci "$sp26_dir" "boot.xpak" >/dev/null 2>&1 &&
     ! mw4_find_file_ci "$sp26_dir" "driverVersions.json" >/dev/null 2>&1 &&
     ! mw4_find_file_ci "$mw4_dir" "Randgrid.sys" >/dev/null 2>&1; then
    die "Selected folder is missing Modern Warfare 4 game data (expected sp26/cod26.txt, sp26/boot.ff, or Randgrid.sys)."
  fi
}

# Read-only count of pre-packaged sp26/shadercache/*.psolib files for diagnostics
# (never modifies user-owned game files).
mw4_count_psolibs() {   # <sp26_dir>
  local sdir="${1:-}/shadercache" cnt=0 f
  if [ -d "$sdir" ] && [ ! -L "$sdir" ]; then
    for f in "$sdir"/*.psolib; do
      [ -f "$f" ] && cnt=$((cnt + 1))
    done
  fi
  printf '%s\n' "$cnt"
}

# Prune stale older macOS-build or GPTK-version MW4 Metal shader cache dirs so
# OS/GPTK updates do not accumulate multi-GB orphaned caches on disk.
# Preserves active suffix and sibling caches on the same OS build & GPTK version.
mw4_prune_stale_metal_caches() {   # <active_suffix> <cur_os_build> <cur_gptk_tag>
  local active=${1:-} cur_os=${2:-} cur_g=${3:-} root p base entry_os entry_g stale
  [ -n "$active" ] || return 0
  root=$(env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || return 0
  root=${root%/}
  [[ "$root" = /* ]] && [ ! -L "$root" ] && [ -d "$root" ] || return 0
  case "$home" in
    "$HOME/Library/Application Support/Siliconium"|"/Users/Shared/Siliconium-$UID"|"$root/Siliconium") ;;
    *) [[ "$root" = "$home"/* ]] || return 0 ;;
  esac
  for p in "$root"/io.siliconium.mw4.crossarch.*; do
    [ ! -L "$p" ] && [ -d "$p" ] || continue
    base=${p##*/}
    [ "$base" = "$active" ] && continue
    stale=0
    entry_os=$(printf '%s\n' "$base" | sed -nE 's/.*\.os([A-Za-z0-9]+)(\.|$).*/\1/p')
    entry_g=$(printf '%s\n' "$base" | sed -nE 's/.*\.g([A-Za-z0-9]+)(\.|$).*/\1/p')
    if [ -n "$cur_os" ]; then
      if [ -z "$entry_os" ] || [ "$entry_os" != "$cur_os" ]; then
        stale=1
      fi
    fi
    if [ "$stale" = 0 ] && [ -n "$cur_g" ] && [ -n "$entry_g" ] && [ "$entry_g" != "$cur_g" ]; then
      stale=1
    fi
    if [ "$stale" = 1 ]; then
      /bin/rm -rf -- "$p" 2>/dev/null || true
    fi
  done
}

# Keep sp26/shadercache/ppsod.dat synchronized with the active Metal 4
# shaders.cache directory so OS/GPTK/IR-flag updates or cache clears never leave
# a stale ppsod.dat that skips Main Menu shader preloading and causes cold
# mid-mission shader compile hitches.
# CRITICAL: NEVER deletes or moves shipped sp26/shadercache/*.psolib files;
# rotates ONLY ppsod.dat -> ppsod.dat.sil-prev.
mw4_sync_shadercache() {   # [log_file]
  [ "${MW4_SYNC_SHADERCACHE:-${SIL_SYNC_SHADERCACHE:-1}}" != "0" ] || return 0
  local log_file=${1:-} sc_dir="" ppsod="" prev_ppsod="" marker="" prev_suffix=""
  local cache_root="" mtl_sc="" d stage_bin="" ver_bin="" stage_sz=0 ver_mt=0 ppsod_mt=0 reason=""
  [ -n "${sp26_dir:-}" ] && [ -d "$sp26_dir" ] && [ ! -L "$sp26_dir" ] || return 0
  [ -n "${DIRHELPER_USER_DIR_SUFFIX:-}" ] || return 0

  sc_dir="$sp26_dir/shadercache"
  ppsod="$sc_dir/ppsod.dat"
  prev_ppsod="$sc_dir/ppsod.dat.sil-prev"
  marker="$sc_dir/.sil-metal-cache-suffix"

  [ ! -L "$sc_dir" ] && [ ! -L "$ppsod" ] && [ ! -L "$prev_ppsod" ] && [ ! -L "$marker" ] || return 0
  [ -d "$sc_dir" ] || return 0

  if [ ! -f "$ppsod" ]; then
    if [ -w "$sc_dir" ]; then
      printf '%s\n' "$DIRHELPER_USER_DIR_SUFFIX" > "$marker" 2>/dev/null || true
    fi
    return 0
  fi

  if [ -n "${SIL_DARWIN_CACHE_DIR:-}" ]; then
    cache_root="$SIL_DARWIN_CACHE_DIR"
  else
    cache_root=$(env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || return 0
  fi
  cache_root=${cache_root%/}
  [[ "$cache_root" = /* ]] && [ ! -L "$cache_root" ] && [ -d "$cache_root" ] || return 0

  if [ -f "$marker" ]; then
    prev_suffix=$(tr -d '\r\n' < "$marker" 2>/dev/null || true)
  fi

  if [ "${D3DM_MTL4:-1}" = "1" ]; then
    mtl_sc="$cache_root/$DIRHELPER_USER_DIR_SUFFIX/d3dm/sp26-cod.exe/shaders.cache"
    if [ -d "$mtl_sc" ] && [ ! -L "$mtl_sc" ]; then
      for d in "$mtl_sc"/MTLGPUFamily* "$mtl_sc"; do
        [ -d "$d" ] && [ ! -L "$d" ] || continue
        if [ -z "$stage_bin" ] && [ -f "$d/stage_cache.bin" ] && [ ! -L "$d/stage_cache.bin" ]; then
          stage_bin="$d/stage_cache.bin"
        fi
        if [ -z "$ver_bin" ] && [ -f "$d/version.bin" ] && [ ! -L "$d/version.bin" ]; then
          ver_bin="$d/version.bin"
        fi
      done
    fi
  fi

  if [ -n "$prev_suffix" ] && [ "$prev_suffix" != "$DIRHELPER_USER_DIR_SUFFIX" ]; then
    reason="Metal cache profile changed"
  elif [ "${D3DM_MTL4:-1}" = "1" ]; then
    if [ -z "$stage_bin" ]; then
      reason="Metal 4 shader cache is empty"
    else
      stage_sz=$(/usr/bin/stat -f '%z' "$stage_bin" 2>/dev/null || echo 0)
      case "$stage_sz" in ''|*[!0-9]*) stage_sz=0 ;; esac
      if [ "$stage_sz" -lt 1048576 ]; then
        reason="Metal 4 shader cache is incomplete"
      elif [ -n "$ver_bin" ]; then
        ver_mt=$(/usr/bin/stat -f '%m' "$ver_bin" 2>/dev/null || echo 0)
        ppsod_mt=$(/usr/bin/stat -f '%m' "$ppsod" 2>/dev/null || echo 0)
        case "$ver_mt" in ''|*[!0-9]*) ver_mt=0 ;; esac
        case "$ppsod_mt" in ''|*[!0-9]*) ppsod_mt=0 ;; esac
        if [ "$ver_mt" -gt "$ppsod_mt" ] && [ "$ppsod_mt" -gt 0 ]; then
          reason="Metal 4 shader cache was recreated after ppsod.dat"
        fi
      fi
    fi
  fi

  if [ -z "$reason" ]; then
    if [ -w "$sc_dir" ] && [ "$prev_suffix" != "$DIRHELPER_USER_DIR_SUFFIX" ]; then
      printf '%s\n' "$DIRHELPER_USER_DIR_SUFFIX" > "$marker" 2>/dev/null || true
    fi
    return 0
  fi

  [ -w "$sc_dir" ] || return 0
  if [ -e "$prev_ppsod" ] && [ ! -f "$prev_ppsod" ]; then
    return 0
  fi
  if /bin/mv -f "$ppsod" "$prev_ppsod" 2>/dev/null; then
    printf '%s\n' "$DIRHELPER_USER_DIR_SUFFIX" > "$marker" 2>/dev/null || true
    step "Synced MW4 shader cache (${reason}) - allow Main Menu shader preloading to reach 100% for smooth zone transitions."
    if [ -n "$log_file" ] && [ ! -L "$log_file" ]; then
      printf '%s NOTE: Synced MW4 shadercache (%s -> %s); stashed stale ppsod.dat in ppsod.dat.sil-prev (preserved *.psolib)\n' \
        "$(date +%FT%T)" "$reason" "$DIRHELPER_USER_DIR_SUFFIX" >> "$log_file" 2>/dev/null || true
    fi
  fi
}

mw4_crossarch_engine_sig() {
  declare -F sil_ca_engine_sig >/dev/null 2>&1 || . "$kit/tools/crossarch-engine.sh" || return 1
  local ca_bin header
  ca_bin=$(mw4_gptk4_ca_bin)
  header=$(printf 'mw4-ca-v3\n%s\n' "$mw4_ca_wine_sha256"; cat "$mw4_gptk4_dir/VERSION" 2>/dev/null || true)
  sil_ca_engine_sig "${header}"$'\n' \
    "$mw4_ca_overlay" \
    "$mw4_gptk4_dir/external/libd3dshared.dylib" \
    "$mw4_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so" \
    "$mw4_gptk4_dir/wine/aarch64-windows/libcrossarchitecture.dll" \
    "$mw4_gptk4_dir/wine/aarch64-windows/d3d12.dll" \
    "$mw4_gptk4_dir/wine/aarch64-windows/d3d12core.dll" \
    "$mw4_gptk4_dir/wine/aarch64-windows/dxgi.dll" \
    "$ca_bin" \
    "$mw4_gptk4_dir/wine/aarch64-windows/nvapi64.dll" \
    "$mw4_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll"
}

mw4_ensure_crossarch_engine() (
  set -euo pipefail
  # Keep EXIT-trap variables non-local: Bash 3.2 unwinds locals before EXIT even in subshell functions.
  eng="$mw4_ca_engine"
  lock_file="${eng}.lock"
  stage=""
  lock_held=0
  local gdir="$mw4_gptk4_dir"
  local dl_cache="$home/cache/bo7-crossarch-downloads"
  local sig_expected tar_file top

  mw4_has_gptk4_crossarch || die "Native ARM64 CrossArchitecture requires macOS 27+ and Apple GPTK 4 (with CrossArchitecture.framework)."
  . "$kit/tools/digest.sh" || die "Missing file integrity helpers."
  declare -F sil_ca_winebus_has_sdl >/dev/null 2>&1 || . "$kit/tools/crossarch-controllers.sh"
  declare -F sil_ca_recover_engine >/dev/null 2>&1 || . "$kit/tools/crossarch-engine.sh"

  mkdir -p "$home/cache" "$mw4_ca_cache"
  trap '
    if [[ -n "${stage:-}" && "$stage" == "$eng".tmp.?????? ]]; then /bin/rm -rf "$stage"; fi
    if [ "${lock_held:-0}" = 1 ]; then sil_ca_release_lock "$lock_file"; fi
  ' EXIT
  sil_ca_acquire_lock "$lock_file" "Modern Warfare 4 engine setup is already in progress. Try again in a moment."
  lock_held=1

  sil_ca_recover_engine "$eng" || die "Could not recover previous Modern Warfare 4 CrossArchitecture engine."

  sig_expected=$(mw4_crossarch_engine_sig)
  [[ "$sig_expected" =~ ^[0-9a-f]{64}$ ]] || die "Could not compute Modern Warfare 4 engine integrity signature."

  if [ -x "$eng/bin/wine" ] &&
     [ -x "$eng/bin/wineserver" ] &&
     [ -f "$eng/.sil-mw4-ca-sig" ] &&
     [ "$(cat "$eng/.sil-mw4-ca-sig" 2>/dev/null || true)" = "$sig_expected" ] &&
     [ -d "$eng/lib/wine/aarch64-unix/wine.app" ] &&
     [ "$eng/lib/external/CrossArchitecture.framework" -ef "$gdir/CrossArchitecture.framework" ] &&
     [ "$eng/lib/external/D3DMetal.framework" -ef "$gdir/D3DMetal.framework" ] &&
     [ "$eng/lib/wine/aarch64-unix/d3d12.so" -ef "$gdir/external/libd3dshared.dylib" ] &&
     cmp -s "$eng/lib/wine/aarch64-unix/libcrossarchitecture.so" "$gdir/wine/aarch64-unix/libcrossarchitecture.so" &&
     cmp -s "$eng/lib/wine/aarch64-windows/libcrossarchitecture.dll" "$gdir/wine/aarch64-windows/libcrossarchitecture.dll" &&
     cmp -s "$eng/lib/wine/aarch64-windows/dxgi.dll" "$gdir/wine/aarch64-windows/dxgi.dll" &&
     cmp -s "$eng/lib/wine/aarch64-windows/d3d12core.dll" "$gdir/wine/aarch64-windows/d3d12core.dll" &&
     cmp -s "$eng/lib/wine/aarch64-windows/d3d12.dll" "$gdir/wine/aarch64-windows/d3d12.dll" &&
     { [ ! -f "$gdir/wine/aarch64-windows/nvapi64.dll" ] || cmp -s "$eng/lib/wine/aarch64-windows/nvapi64.dll" "$gdir/wine/aarch64-windows/nvapi64.dll"; } &&
     { [ ! -f "$gdir/wine/aarch64-windows/nvngx-on-metalfx.dll" ] || cmp -s "$eng/lib/wine/aarch64-windows/nvngx-on-metalfx.dll" "$gdir/wine/aarch64-windows/nvngx-on-metalfx.dll"; } &&
     { [ ! -f "$eng/lib/wine/aarch64-unix/winebus.so" ] || sil_ca_winebus_has_sdl "$eng"; } &&
     { ! declare -F sil_ca_engine_layout_ok >/dev/null 2>&1 ||
       sil_ca_engine_layout_ok "$eng" "$home" "${SIL_CA_WINE_VERSION:-wine-macfixes-11.23-build8-macos-arm64}" "$mw4_ca_wine_sha256" "$mw4_ca_overlay"; }; then
    return 0
  fi

  local need_kb=1536000
  if declare -F sil_ca_find_shared_base >/dev/null 2>&1 &&
     sil_ca_find_shared_base "$home" "${SIL_CA_WINE_VERSION:-wine-macfixes-11.23-build8-macos-arm64}" "$mw4_ca_wine_sha256" "$mw4_ca_overlay" >/dev/null 2>&1; then
    need_kb=102400
  fi
  mw4_check_disk_space "$home/cache" "$need_kb" "stage the Modern Warfare 4 CrossArchitecture engine"
  mkdir -p "$dl_cache"
  stage=$(mktemp -d "$home/cache/mw4-crossarch-engine.tmp.XXXXXX") || die "Could not create CrossArchitecture staging folder."

  if declare -F sil_ca_stage_shared_engine >/dev/null 2>&1; then
    step "Staging Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 engine for Modern Warfare 4"
    top=$(sil_ca_stage_shared_engine "$home" "$dl_cache/wine-macfixes-11.23-build8-macos-arm64.tar.xz" "" \
      "$mw4_ca_wine_url" "${SIL_CA_WINE_VERSION:-wine-macfixes-11.23-build8-macos-arm64}" "$mw4_ca_wine_sha256" \
      "$mw4_ca_overlay" "$stage" "Downloading Native ARM64 Wine Runtime") ||
      die "Failed to download or stage shared ARM64 Wine runtime for Modern Warfare 4."
  else
    tar_file=$(sil_ca_ensure_wine_archive "$dl_cache/wine-macfixes-11.23-build8-macos-arm64.tar.xz" "" \
      "$mw4_ca_wine_url" "$mw4_ca_wine_sha256" "Downloading Native ARM64 Wine Runtime" "$stage") ||
      die "Failed to download or verify signed ARM64 Wine runtime."

    step "Staging Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 engine for Modern Warfare 4"
    /usr/bin/tar -xJf "$tar_file" -C "$stage" || die "Failed to extract ARM64 Wine runtime."
    top=$(/usr/bin/find "$stage" -mindepth 1 -maxdepth 1 -type d -print -quit)
    [ -n "$top" ] && [ -d "$top/lib/wine/aarch64-unix/wine.app" ] || die "Extracted ARM64 Wine archive is missing wine.app."

    # Overlay Siliconium's optimized Wine 12 CrossArchitecture modules, preserving the
    # stock SDL2-enabled winebus.so when the overlay's winebus.so lacks SDL2 support.
    cp -f "$top/lib/wine/aarch64-unix/winebus.so" "$stage/winebus.so.stock" 2>/dev/null || true
    /bin/bash "$kit/tools/crossarch-overlay.sh" "$mw4_ca_overlay" "$top" || die "Failed to apply Siliconium CrossArchitecture overlay."
    sil_ca_restore_sdl_winebus "$top" "$stage/winebus.so.stock"
  fi

  sil_ca_link_gptk4_runtime "$top" "$gdir" || die "Could not stage GPTK 4 modules for Modern Warfare 4."
  [ -x "$top/bin/wine" ] && [ -x "$top/bin/wineserver" ] && [ -s "$top/lib/wine/aarch64-unix/d3d12.so" ] ||
    die "Incomplete Modern Warfare 4 ARM64 CrossArchitecture runtime."
  printf '%s\n' "$sig_expected" > "$top/.sil-mw4-ca-sig"
  sil_ca_swap_engine "$eng" "$top" .sil-mw4-ca-sig bin/wine ||
    die "Could not finalize CrossArchitecture engine for Modern Warfare 4."
)

# Dynamically detect the Ricochet kernel driver service name from !start_sp26.bat
# (preferred for offline builds like atvi-randgrid_sr_offline) or bootstrap.data.bin.
mw4_detect_driver_name() {   # <game_dir> [sp26_dir]
  local d=$1 sub=${2:-$1} name="" f=""
  f=$(mw4_find_file_ci "$d" "!start_sp26.bat" 2>/dev/null || true)
  [ -z "$f" ] && [ "$sub" != "$d" ] && f=$(mw4_find_file_ci "$sub" "!start_sp26.bat" 2>/dev/null || true)
  if [ -n "$f" ] && [ -f "$f" ]; then
    name=$(tr -d '\r' < "$f" 2>/dev/null |
      sed -nE 's/^[[:space:]]*[Ss][Ee][Tt][[:space:]]+"?DRIVERNAME=([A-Za-z0-9_-]+)"?.*/\1/p' |
      head -1 || true)
  fi
  if [ -z "$name" ]; then
    f=$(mw4_find_file_ci "$sub" "bootstrap.data.bin" 2>/dev/null || true)
    [ -z "$f" ] && [ "$sub" != "$d" ] && f=$(mw4_find_file_ci "$d" "bootstrap.data.bin" 2>/dev/null || true)
    if [ -n "$f" ] && [ -f "$f" ]; then
      name=$({ /usr/bin/strings "$f" 2>/dev/null || true; } |
        LC_ALL=C awk 'match($0, /atvi-randgrid[A-Za-z0-9_-]*/) && !found { print substr($0, RSTART, RLENGTH); found=1 }')
    fi
  fi
  printf '%s\n' "${name:-atvi-randgrid_sr_offline}"
}

mw4_detect_launch_args() {   # <game_dir> -> prints newline-separated args (zero python3/CLT dependency)
  local d=$1 bat="" parsed=""
  bat=$(mw4_find_file_ci "$d" "!start_sp26.bat" 2>/dev/null || true)
  if [ -n "$bat" ] && [ -f "$bat" ]; then
    parsed=$(LC_ALL=C /usr/bin/awk '
      {
        sub(/\r$/, "")
        s = $0
        sub(/^[ \t]+/, "", s)
        sub(/[ \t]+$/, "", s)
        if (s == "") next
        low = tolower(s)
        if (low ~ /^(rem |::|echo |set )/) next
        if (match(low, /(sp26-cod\.exe|%exename%)["\047]?[ \t]+/)) {
          rest = substr(s, RSTART + RLENGTH)
          n = split(rest, toks, /[ \t]+/)
          out = ""
          for (i = 1; i <= n; i++) {
            t = toks[i]
            gsub(/^["\047]+|["\047]+$/, "", t)
            if (t != "" && substr(t, 1, 1) != "%") {
              out = (out == "" ? t : out "\n" t)
            }
          }
          if (out != "") {
            print out
            exit
          }
        }
      }
    ' "$bat" 2>/dev/null || true)
  fi
  if [ -n "$parsed" ]; then
    printf '%s\n' "$parsed"
  else
    printf '%s\n' "hdeyguxs3zaumvlgvybm2vyc"
  fi
}

mw4_clear_locks() {
  local dir name marker
  for dir in "$@"; do
    [ -n "$dir" ] && [ ! -L "$dir" ] || continue
    for name in __sp26-cod __cod; do
      marker="$dir/$name"
      [ ! -L "$marker" ] && [ -f "$marker" ] &&
        [ "$(/usr/bin/stat -f '%z' "$marker" 2>/dev/null)" = 4 ] || continue
      rm -f -- "$marker" 2>/dev/null || true
    done
  done
}

# MW4_HD_TEXTURES_BEGIN
mw4_hd_mode() {
  local raw
  raw=$(printf '%s' "${MW4_HD_TEXTURES:-off}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')
  case "$raw" in
    live|cache|mirror) printf '%s\n' "$raw" ;;
    *) printf 'off\n' ;;
  esac
}

mw4_hd_cache_limit_gb() {
  local raw="${MW4_HD_CACHE_LIMIT_GB:-24}"
  case "$raw" in
    ''|*[!0-9]*) printf '24\n'; return 0 ;;
  esac
  if [ "$raw" -lt 8 ]; then
    printf '8\n'
  elif [ "$raw" -gt 128 ]; then
    printf '128\n'
  else
    printf '%s\n' "$raw"
  fi
}

mw4_hd_cache_dir() {
  local dir="${MW4_HD_CACHE_DIR:-$home/cache/mw4-hd-textures}"
  while [ "$dir" != "/" ] && [ "${dir%/}" != "$dir" ]; do
    dir=${dir%/}
  done
  [ -n "$dir" ] || dir="$home/cache/mw4-hd-textures"
  printf '%s\n' "$dir"
}

mw4_hd_fs_supports_symlinks() {   # <dir>
  local dir=${1:-}
  [ -n "$dir" ] && [ -d "$dir" ] && [ -w "$dir" ] || return 1
  if [ -n "${SIL_MW4_TEST_FS_TYPE:-}" ]; then
    case "$(printf '%s' "$SIL_MW4_TEST_FS_TYPE" | tr '[:upper:]' '[:lower:]')" in
      apfs|hfs) return 0 ;;
      *) return 1 ;;
    esac
  fi
  /bin/df -T apfs,hfs "$dir" >/dev/null 2>&1
}

mw4_hd_dir_is_ccs_mirror() {   # <dir>
  local dir=${1:-}
  [ -n "$dir" ] && [ -d "$dir" ] && [ -d "$dir/objects" ] && [ ! -L "$dir/objects" ]
}

mw4_hd_dir_is_xpak_cache() {   # <dir>
  local dir=${1:-} f
  [ -n "$dir" ] && [ -d "$dir" ] || return 1
  [ ! -d "$dir/objects" ] || return 1
  [ -f "$dir/xpak_settings.bin" ] && return 0
  for f in "$dir"/cache_*_2.xpak "$dir"/cache_*_2.xpakdata; do
    [ -f "$f" ] && return 0
  done
  return 1
}

mw4_hd_cleanup_xpak_links() {   # [marker_file]
  local marker="${1:-${mw4_ca_cache:-$home/cache/mw4-crossarch}/hd-xpak-links.tsv}"
  local link_path expected actual
  [ -f "$marker" ] && [ ! -L "$marker" ] || return 0
  while IFS=$'\t' read -r link_path expected; do
    [ -n "$link_path" ] && [ -n "$expected" ] || continue
    [ -L "$link_path" ] || continue
    actual=$(/usr/bin/readlink "$link_path" 2>/dev/null || true)
    if [ "$actual" = "$expected" ]; then
      rm -f -- "$link_path" 2>/dev/null || true
    fi
  done < "$marker"
  rm -f -- "$marker" 2>/dev/null || true
}

mw4_hd_is_tracked_link() {   # <marker_file> <link_path>
  local marker=$1 want=$2 lp exp actual
  [ -f "$marker" ] && [ ! -L "$marker" ] && [ -L "$want" ] || return 1
  actual=$(/usr/bin/readlink "$want" 2>/dev/null || true)
  while IFS=$'\t' read -r lp exp; do
    if [ "$lp" = "$want" ] && [ "$actual" = "$exp" ]; then
      return 0
    fi
  done < "$marker"
  return 1
}

mw4_hd_state_dir() {
  printf '%s/cache/mw4-hd-state\n' "$home"
}

mw4_hd_manage_xpak_links() {   # <game_dir> <sp26_dir> <hd_mode> <link_opt> <cache_dir> <mirror_dir> [log_file]
  local gdir=${1:-} sdir=${2:-} hd_mode=${3:-off} link_opt=${4:-0}
  local cache_dir=${5:-} mirror_dir=${6:-} logf=${7:-/dev/null}
  local state_dir
  state_dir=$(mw4_hd_state_dir)
  local marker="$state_dir/hd-xpak-links.tsv"
  local legacy_marker="${mw4_ca_cache:-$home/cache/mw4-crossarch}/hd-xpak-links.tsv"
  if [ ! -f "$marker" ] && [ -f "$legacy_marker" ] && [ ! -L "$legacy_marker" ]; then
    mkdir -p "$state_dir" 2>/dev/null || true
    cp -f "$legacy_marker" "$marker" 2>/dev/null && rm -f "$legacy_marker" 2>/dev/null || true
  fi

  if [ "$hd_mode" = "off" ] || [ "$link_opt" != "1" ]; then
    mw4_hd_cleanup_xpak_links "$marker"
    mw4_hd_cleanup_xpak_links "$legacy_marker"
    return 0
  fi

  [ -n "$gdir" ] && [ -d "$gdir" ] && [ -n "$sdir" ] && [ -d "$sdir" ] || return 0
  if ! mw4_hd_fs_supports_symlinks "$gdir" || { [ "$sdir" != "$gdir" ] && ! mw4_hd_fs_supports_symlinks "$sdir"; }; then
    step "Notice: Modern Warfare 4 folder is on a read-only or non-APFS/HFS+ volume (e.g., exFAT); skipping optional xpak_cache link."
    printf '%s Notice: skipping xpak_cache symlink (filesystem unsupported or read-only for %s)\n' "$(date +%FT%T)" "$gdir" >> "$logf" 2>/dev/null || true
    return 0
  fi

  local root_xc="$gdir/xpak_cache"
  local sp26_xc="$sdir/xpak_cache"
  local want_target=""
  if [ -n "$mirror_dir" ] && mw4_hd_dir_is_xpak_cache "$mirror_dir"; then
    want_target="$mirror_dir"
  elif [ -n "$cache_dir" ] && [ "$cache_dir" != "/" ] && [ ! -L "$cache_dir" ]; then
    local cache_was_new=0
    [ ! -e "$cache_dir" ] && cache_was_new=1
    mkdir -p "$cache_dir/xpak_cache" 2>/dev/null || {
      printf '%s Notice: could not create %s/xpak_cache; skipping xpak_cache symlink\n' "$(date +%FT%T)" "$cache_dir" >> "$logf" 2>/dev/null || true
      return 0
    }
    if [ "$cache_was_new" = 1 ] && [ ! -e "$cache_dir/.siliconium-mw4-texcache" ] && [ ! -L "$cache_dir/.siliconium-mw4-texcache" ]; then
      : > "$cache_dir/.siliconium-mw4-texcache" 2>/dev/null || true
    fi
    want_target="$cache_dir/xpak_cache"
  else
    return 0
  fi

  local new_entries=""
  local root_real=0 sp26_real=0
  [ -e "$root_xc" ] && [ ! -L "$root_xc" ] && root_real=1
  if [ "$sdir" != "$gdir" ] && [ -e "$sp26_xc" ] && [ ! -L "$sp26_xc" ]; then
    sp26_real=1
  fi

  if [ "$root_real" = 1 ]; then
    # Preserve existing real <root>/xpak_cache; only unify sp26/xpak_cache -> ../xpak_cache if absent or ours.
    if [ "$sdir" != "$gdir" ] && [ "$sp26_real" = 0 ]; then
      if [ ! -L "$sp26_xc" ] || mw4_hd_is_tracked_link "$marker" "$sp26_xc"; then
        ln -sfn "../xpak_cache" "$sp26_xc" 2>/dev/null &&
          new_entries="${sp26_xc}	../xpak_cache"
      fi
    fi
  elif [ "$sp26_real" = 1 ]; then
    # Preserve existing real sp26/xpak_cache; link <root>/xpak_cache to it if absent or ours.
    local sp26_base="${sdir##*/}"
    if [ ! -L "$root_xc" ] || mw4_hd_is_tracked_link "$marker" "$root_xc"; then
      ln -sfn "${sp26_base}/xpak_cache" "$root_xc" 2>/dev/null &&
        new_entries="${root_xc}	${sp26_base}/xpak_cache"
    fi
  else
    if [ ! -L "$root_xc" ] || mw4_hd_is_tracked_link "$marker" "$root_xc"; then
      if ln -sfn "$want_target" "$root_xc" 2>/dev/null; then
        new_entries="${root_xc}	${want_target}"
      fi
    fi
    if [ "$sdir" != "$gdir" ]; then
      if [ ! -L "$sp26_xc" ] || mw4_hd_is_tracked_link "$marker" "$sp26_xc"; then
        if ln -sfn "$want_target" "$sp26_xc" 2>/dev/null; then
          new_entries="${new_entries:+${new_entries}
}${sp26_xc}	${want_target}"
        fi
      fi
    fi
  fi

  # Remove any previously tracked link that is no longer part of new_entries.
  if [ -f "$marker" ] && [ ! -L "$marker" ]; then
    local old_lp old_exp n_lp n_exp actual keep
    while IFS=$'\t' read -r old_lp old_exp; do
      [ -n "$old_lp" ] && [ -n "$old_exp" ] || continue
      keep=0
      if [ -n "$new_entries" ]; then
        while IFS=$'\t' read -r n_lp n_exp; do
          [ "$n_lp" = "$old_lp" ] && keep=1 && break
        done <<< "$new_entries"
      fi
      if [ "$keep" = 0 ] && [ -L "$old_lp" ]; then
        actual=$(/usr/bin/readlink "$old_lp" 2>/dev/null || true)
        [ "$actual" = "$old_exp" ] && rm -f -- "$old_lp" 2>/dev/null || true
      fi
    done < "$marker"
  fi

  if [ -n "$new_entries" ]; then
    mkdir -p "$(dirname -- "$marker")" 2>/dev/null || true
    printf '%s\n' "$new_entries" > "$marker" 2>/dev/null || true
  else
    rm -f -- "$marker" 2>/dev/null || true
  fi
}

mw4_hd_manage_goldberg_ini() {   # <sp26_dir> <hd_mode> <goldberg_opt> [log_file]
  local sdir=${1:-} hd_mode=${2:-off} goldberg_opt=${3:-0} logf=${4:-/dev/null}
  [ -n "$sdir" ] && [ -d "$sdir" ] || return 0
  local ss_dir="$sdir/steam_settings"
  local ini="$ss_dir/configs.main.ini"
  local bak="${ini}.siliconium-bak"
  local state_dir
  state_dir=$(mw4_hd_state_dir)
  local track="$state_dir/hd-goldberg-ini.path"
  local legacy_track="${mw4_ca_cache:-$home/cache/mw4-crossarch}/hd-goldberg-ini.path"
  if [ ! -f "$track" ] && [ -f "$legacy_track" ] && [ ! -L "$legacy_track" ]; then
    mkdir -p "$state_dir" 2>/dev/null || true
    cp -f "$legacy_track" "$track" 2>/dev/null && rm -f "$legacy_track" 2>/dev/null || true
  fi

  if [ -L "$ss_dir" ] || [ -L "$ini" ] || [ -L "$bak" ]; then
    return 0
  fi

  local ini_canon="$ini"
  if [ -d "$ss_dir" ]; then
    local ss_canon
    ss_canon=$(cd -P -- "$ss_dir" 2>/dev/null && pwd -P) || ss_canon="$ss_dir"
    ini_canon="$ss_canon/configs.main.ini"
  fi

  if [ "$hd_mode" = "off" ] || [ "$goldberg_opt" != "1" ]; then
    if [ -f "$bak" ] && [ ! -L "$bak" ] && [ ! -L "$ini" ] && [ -f "$track" ] && [ ! -L "$track" ]; then
      local tracked_path="" tracked_sha="" cur_sha=""
      tracked_path=$(sed -n '1p' "$track" 2>/dev/null | tr -d '\r\n')
      tracked_sha=$(sed -n 's/^sha256=//p' "$track" 2>/dev/null | head -n 1 | tr -d '\r\n')
      if [ "$tracked_path" = "$ini" ] || [ "$tracked_path" = "$ini_canon" ]; then
        if [ -f "$ini" ]; then
          cur_sha=$(/usr/bin/shasum -a 256 "$ini" 2>/dev/null | awk '{print $1}') || cur_sha=""
        fi
        if [ -z "$tracked_sha" ] || [ "$cur_sha" = "$tracked_sha" ] || [ ! -f "$ini" ]; then
          if mv -f "$bak" "$ini" 2>/dev/null; then
            printf '%s Restored Goldberg configs.main.ini from .siliconium-bak\n' "$(date +%FT%T)" >> "$logf" 2>/dev/null || true
          fi
        else
          # User edited unrelated keys after Siliconium enabled connectivity:
          # revert ONLY offline and disable_lan_only back to backup values.
          if /usr/bin/perl - "$ini" "$bak" <<'MW4_GB_REVERT_PERL' 2>/dev/null
use strict;
use warnings;
use File::Basename qw(dirname);
use File::Temp qw(tempfile);

my ($ini, $bak) = @ARGV;
exit 1 if -l $ini || !-f $ini || -l $bak || !-f $bak;

sub read_raw {
  open(my $fh, '<:raw', $_[0]) or die "open: $!";
  local $/;
  my $d = <$fh>;
  close($fh);
  return $d;
}

my $bak_raw = read_raw($bak);
my $cur_raw = read_raw($ini);
my $eol = ($cur_raw =~ /\r\n/) ? "\r\n" : "\n";
my $had_nl = ($cur_raw =~ /\r?\n\z/) ? 1 : 0;

my ($bak_had_conn, $bak_offline, $bak_lan) = (0, undef, undef);
my $in_c = 0;
for my $l (split /\r?\n/, $bak_raw) {
  if ($l =~ /^\s*\[([^\]]+)\]\s*$/) {
    my $s = lc($1); $s =~ s/^\s+|\s+$//g;
    $in_c = ($s eq 'main::connectivity') ? 1 : 0;
    $bak_had_conn = 1 if $in_c;
    next;
  }
  if ($in_c) {
    $bak_offline = $1 if !defined($bak_offline) && $l =~ /^\s*offline\s*=\s*(.*)$/i;
    $bak_lan = $1 if !defined($bak_lan) && $l =~ /^\s*disable_lan_only\s*=\s*(.*)$/i;
  }
}

my @lines = split /\r?\n/, $cur_raw, -1;
pop @lines if $had_nl;
my @out;
$in_c = 0;
for my $l (@lines) {
  if ($l =~ /^\s*\[([^\]]+)\]\s*$/) {
    my $s = lc($1); $s =~ s/^\s+|\s+$//g;
    $in_c = ($s eq 'main::connectivity') ? 1 : 0;
    push @out, $l;
    next;
  }
  if ($in_c) {
    if ($l =~ /^(\s*)offline(\s*=\s*).*$/i) {
      push @out, "${1}offline${2}${bak_offline}" if defined $bak_offline;
      next;
    }
    if ($l =~ /^(\s*)disable_lan_only(\s*=\s*).*$/i) {
      push @out, "${1}disable_lan_only${2}${bak_lan}" if defined $bak_lan;
      next;
    }
  }
  push @out, $l;
}

my $reverted = join($eol, @out) . ($had_nl ? $eol : '');
my @st = stat($ini);
my $mode = @st ? ($st[2] & 07777) : 0644;
my $dir = dirname($ini);
my ($tfh, $tmp) = tempfile('.sil-mw4-gb-rev-XXXXXX', DIR => $dir, UNLINK => 0);
binmode($tfh, ':raw');
chmod($mode, $tfh);
print {$tfh} $reverted or die "write: $!";
close($tfh) or die "close: $!";
rename($tmp, $ini) or die "rename: $!";
MW4_GB_REVERT_PERL
          then
            rm -f -- "$bak" 2>/dev/null || true
            printf '%s Surgically reverted Goldberg connectivity keys while preserving user edits in configs.main.ini\n' "$(date +%FT%T)" >> "$logf" 2>/dev/null || true
          fi
        fi
        rm -f -- "$track" "$legacy_track" 2>/dev/null || true
      fi
    else
      rm -f -- "$track" "$legacy_track" 2>/dev/null || true
    fi
    return 0
  fi

  [ -f "$ini" ] || return 0
  local gb_rc=0
  /usr/bin/perl - "$ini" "$bak" <<'MW4_GB_PERL' 2>/dev/null || gb_rc=$?
  use strict;
  use warnings;
  use File::Basename qw(dirname);
  use File::Temp qw(tempfile);

  my ($ini, $bak) = @ARGV;
  exit 0 if -l $ini || !-f $ini || -l $bak;
  open(my $fh, '<:raw', $ini) or die "open: $!";
  local $/;
  my $orig = <$fh>;
  close($fh);
  exit 0 unless defined $orig;

  my $eol = ($orig =~ /\r\n/) ? "\r\n" : "\n";
  my @lines = split /\r?\n/, $orig, -1;
  my $had_trailing_nl = ($orig =~ /\r?\n\z/) ? 1 : 0;
  pop @lines if $had_trailing_nl;

  my $in_conn = 0;
  my $saw_conn = 0;
  my $set_offline = 0;
  my $set_lan = 0;
  my @out;

  my $flush_missing = sub {
    push @out, "offline=0" unless $set_offline;
    push @out, "disable_lan_only=1" unless $set_lan;
    $set_offline = 1;
    $set_lan = 1;
  };

  for my $line (@lines) {
    if ($line =~ /^\s*\[([^\]]+)\]\s*$/) {
      my $sec = lc($1);
      $sec =~ s/^\s+|\s+$//g;
      if ($in_conn) {
        $flush_missing->();
        $in_conn = 0;
      }
      if ($sec eq 'main::connectivity') {
        $in_conn = 1;
        $saw_conn = 1;
      }
      push @out, $line;
      next;
    }
    if ($in_conn) {
      if ($line =~ /^(\s*)offline(\s*=\s*).*$/i) {
        push @out, "${1}offline${2}0";
        $set_offline = 1;
        next;
      }
      if ($line =~ /^(\s*)disable_lan_only(\s*=\s*).*$/i) {
        push @out, "${1}disable_lan_only${2}1";
        $set_lan = 1;
        next;
      }
    }
    push @out, $line;
  }

  if ($in_conn) {
    $flush_missing->();
  } elsif (!$saw_conn) {
    push @out, '' if @out && $out[-1] ne '';
    push @out, '[main::connectivity]', 'offline=0', 'disable_lan_only=1';
  }

  my $updated = join($eol, @out) . ($had_trailing_nl ? $eol : '');
  exit 10 if $updated eq $orig;

  my @st = stat($ini);
  my $mode = @st ? ($st[2] & 07777) : 0644;
  my $dir = dirname($ini);

  sub atomic_write_raw {
    my ($path, $data, $perm, $d) = @_;
    my ($tfh, $tmp) = tempfile('.sil-mw4-gb-XXXXXX', DIR => $d, UNLINK => 0);
    my $ok = eval {
      binmode($tfh, ':raw');
      chmod($perm, $tfh);
      print {$tfh} $data or die "write: $!";
      close($tfh) or die "close: $!";
      $tfh = undef;
      rename($tmp, $path) or die "rename: $!";
      1;
    };
    if (!$ok) {
      close($tfh) if defined $tfh;
      unlink($tmp) if defined $tmp && -e $tmp;
      die $@;
    }
  }

  if (!-e $bak && !-l $bak) {
    atomic_write_raw($bak, $orig, $mode, $dir);
  }
  atomic_write_raw($ini, $updated, $mode, $dir);
MW4_GB_PERL
  if [ "$gb_rc" -ne 0 ] && [ "$gb_rc" -ne 10 ]; then
    printf '%s Notice: could not update Goldberg configs.main.ini (read-only or unwritable)\n' "$(date +%FT%T)" >> "$logf" 2>/dev/null || true
    return 0
  fi
  if [ -f "$bak" ] && [ ! -L "$bak" ]; then
    local existing_path="" existing_sha=""
    if [ -f "$track" ] && [ ! -L "$track" ]; then
      existing_path=$(sed -n '1p' "$track" 2>/dev/null || true)
      existing_sha=$(sed -n 's/^sha256=//p' "$track" 2>/dev/null | head -n 1 || true)
    fi
    # Only record the managed digest when no digest is tracked yet for this INI path.
    # Preserving the original managed digest ensures that any subsequent user edits
    # (whether or not connectivity keys were re-applied) trigger selective restoration
    # on disable/uninstall rather than overwriting user edits with the original backup.
    if [ "$existing_path" != "$ini_canon" ] || [ -z "$existing_sha" ]; then
      local patched_sha="" track_dir="" track_tmp=""
      patched_sha=$(/usr/bin/shasum -a 256 "$ini" 2>/dev/null | awk '{print $1}') || patched_sha=""
      track_dir=$(dirname -- "$track")
      if [ ! -L "$track_dir" ]; then
        mkdir -p "$track_dir" 2>/dev/null || true
        if [ ! -L "$track" ]; then
          track_tmp=$(mktemp "$track_dir/.hd-gb-track.XXXXXX" 2>/dev/null || true)
          if [ -n "$track_tmp" ]; then
            if [ -n "$patched_sha" ]; then
              printf '%s\nsha256=%s\n' "$ini_canon" "$patched_sha" > "$track_tmp" 2>/dev/null || true
            else
              printf '%s\n' "$ini_canon" > "$track_tmp" 2>/dev/null || true
            fi
            mv -f "$track_tmp" "$track" 2>/dev/null || rm -f "$track_tmp" 2>/dev/null || true
          fi
        fi
      fi
    fi
    rm -f -- "$legacy_track" 2>/dev/null || true
    if [ "$gb_rc" -eq 0 ]; then
      printf '%s Enabled Goldberg configs.main.ini connectivity (backup: .siliconium-bak)\n' "$(date +%FT%T)" >> "$logf" 2>/dev/null || true
    fi
  fi
}

mw4_stop_hd_textures() {
  local cache_root="${mw4_ca_cache:-$home/cache/mw4-crossarch}"
  local pid_file="$cache_root/hd-proxy.pid"
  local port_file="$cache_root/hd-proxy.port"
  local pid="${mw4_hd_proxy_pid:-}"
  if [ -z "$pid" ] && [ -f "$pid_file" ] && [ ! -L "$pid_file" ]; then
    local fpid
    fpid=$(tr -dc '0-9' < "$pid_file" 2>/dev/null || true)
    if [ -n "$fpid" ] && kill -0 "$fpid" 2>/dev/null; then
      case "$(/bin/ps -p "$fpid" -o command= 2>/dev/null || true)" in
        *MW4Textures*) pid="$fpid" ;;
      esac
    fi
  fi
  if [ -n "$pid" ] && [ "$pid" != "$$" ]; then
    if kill -0 "$pid" 2>/dev/null; then
      kill -TERM "$pid" 2>/dev/null || true
      local _i
      for ((_i=0; _i<20; _i++)); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
      done
      kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null || true
    fi
    if [ -n "${mw4_hd_proxy_pid:-}" ] && [ "$pid" = "$mw4_hd_proxy_pid" ]; then
      wait "$pid" 2>/dev/null || true
    fi
  fi
  mw4_hd_proxy_pid=""
  unset MW4_CDN_PROXY_PORT
  rm -f -- "$pid_file" "$port_file" 2>/dev/null || true
}

mw4_prepare_hd_textures() {   # [game_dir] [sp26_dir] [log_file]
  local gdir=${1:-${mw4_dir:-}}
  local sdir=${2:-${sp26_dir:-$gdir}}
  local logf=${3:-${mw4_log:-/dev/null}}
  local hd_mode cache_dir limit_gb mirror_dir link_opt goldberg_opt
  hd_mode=$(mw4_hd_mode)
  cache_dir=$(mw4_hd_cache_dir)
  limit_gb=$(mw4_hd_cache_limit_gb)
  mirror_dir="${MW4_HD_MIRROR_DIR:-}"
  link_opt="${MW4_HD_LINK_XPAK_CACHE:-0}"
  goldberg_opt="${MW4_HD_GOLDBERG_NET:-0}"

  unset MW4_CDN_PROXY_PORT
  mw4_hd_proxy_pid=""

  # Always reconcile reversible opt-in helpers (no-op if untouched and default off).
  mw4_hd_manage_goldberg_ini "$sdir" "$hd_mode" "$goldberg_opt" "$logf"
  mw4_hd_manage_xpak_links "$gdir" "$sdir" "$hd_mode" "$link_opt" "$cache_dir" "$mirror_dir" "$logf"

  if [ "$hd_mode" = "off" ] || [ "$hd_mode" = "live" ]; then
    return 0
  fi

  # For mirror mode pointing to an existing engine xpak_cache folder (no objects/),
  # no local HTTP chunk proxy is needed.
  if [ "$hd_mode" = "mirror" ]; then
    if [ -z "$mirror_dir" ] || [ ! -d "$mirror_dir" ]; then
      step "Warning: MW4 High-Res Textures mirror folder is missing; launching with base textures."
      printf '%s Warning: MW4_HD_TEXTURES=mirror but MW4_HD_MIRROR_DIR is missing (%s)\n' "$(date +%FT%T)" "$mirror_dir" >> "$logf" 2>/dev/null || true
      return 0
    fi
    if mw4_hd_dir_is_xpak_cache "$mirror_dir"; then
      printf '%s High-Res Textures mirror mode using existing xpak_cache directly (%s)\n' "$(date +%FT%T)" "$mirror_dir" >> "$logf" 2>/dev/null || true
      return 0
    fi
    if ! mw4_hd_dir_is_ccs_mirror "$mirror_dir"; then
      step "Warning: MW4 High-Res Textures folder does not look like a local mirror or xpak_cache; launching with base textures."
      printf '%s Warning: invalid MW4_HD_MIRROR_DIR (%s)\n' "$(date +%FT%T)" "$mirror_dir" >> "$logf" 2>/dev/null || true
      return 0
    fi
  fi

  local tex_bin="${MW4_TEXTURES_BIN:-$kit/../../Helpers/MW4Textures}"
  if [ ! -x "$tex_bin" ]; then
    step "Warning: MW4 High-Res Textures helper not found; launching without local texture cache proxy."
    printf '%s Warning: MW4Textures helper missing at %s; continuing without proxy\n' "$(date +%FT%T)" "$tex_bin" >> "$logf" 2>/dev/null || true
    return 0
  fi

  local cache_root="${mw4_ca_cache:-$home/cache/mw4-crossarch}"
  local log_root="${mw4_logs:-$home/logs/mw4}"
  mkdir -p "$cache_root" "$log_root" 2>/dev/null || true
  local port_file="$cache_root/hd-proxy.port"
  local pid_file="$cache_root/hd-proxy.pid"
  local proxy_log="$log_root/hd-textures-proxy.log"
  rm -f -- "$port_file" "$pid_file" 2>/dev/null || true

  local proxy_args=(proxy --cache-dir "$cache_dir" --limit-gb "$limit_gb" --port-file "$port_file" --pid-file "$pid_file")
  if [ -n "$mirror_dir" ] && mw4_hd_dir_is_ccs_mirror "$mirror_dir"; then
    proxy_args+=(--mirror-dir "$mirror_dir")
  fi
  if [ "$hd_mode" = "mirror" ]; then
    proxy_args+=(--offline-only)
  fi

  env -u DYLD_INSERT_LIBRARIES -u DIRHELPER_USER_DIR_SUFFIX -u MTL_HUD_ENABLED -u MTL_HUD_LOG_ENABLED \
    "$tex_bin" "${proxy_args[@]}" </dev/null >> "$proxy_log" 2>&1 &
  mw4_hd_proxy_pid=$!

  local _i=0 port=""
  for ((_i=0; _i<50; _i++)); do
    if [ -f "$port_file" ] && [ ! -L "$port_file" ]; then
      port=$(tr -dc '0-9' < "$port_file" 2>/dev/null || true)
      if [ -n "$port" ] && [ "$port" -ge 1 ] && [ "$port" -le 65535 ]; then
        break
      fi
      port=""
    fi
    kill -0 "$mw4_hd_proxy_pid" 2>/dev/null || break
    sleep 0.1
  done

  if [ -n "$port" ] && kill -0 "$mw4_hd_proxy_pid" 2>/dev/null; then
    export MW4_CDN_PROXY_PORT="$port"
    printf '%s MW4 High-Res Textures proxy active (mode=%s port=%s limit=%sGB cache=%s)\n' \
      "$(date +%FT%T)" "$hd_mode" "$port" "$limit_gb" "$cache_dir" >> "$logf" 2>/dev/null || true
  else
    step "Warning: MW4 High-Res Textures proxy failed to start (mode=${hd_mode}); high-resolution CDN texture streaming will be unavailable this session. Check logs/mw4/hd-textures-proxy.log."
    printf '%s Warning: MW4Textures proxy failed to bind within 5s (mode=%s, see %s)\n' "$(date +%FT%T)" "$hd_mode" "$proxy_log" >> "$logf" 2>/dev/null || true
    mw4_stop_hd_textures
  fi
  return 0
}
# MW4_HD_TEXTURES_END

mw4_start_wineserver() {
  local msync_shim="$kit/payload/mw4/libmw4-msync-vmmap.dylib"
  local net_shim="$kit/payload/mw4/libmw4-wineserver-net-arm64.dylib"
  local ws_shims="" hd_mode="off" ws_net_fix="" ws_proxy_port=""
  if [ "${MW4_MSYNC_FIX:-1}" != "0" ] && [ -f "$msync_shim" ]; then
    ws_shims="$msync_shim"
  fi
  if declare -F mw4_hd_mode >/dev/null 2>&1; then
    hd_mode=$(mw4_hd_mode)
  fi
  if [ "$hd_mode" != "off" ] && [ -f "$net_shim" ]; then
    ws_shims="${ws_shims:+${ws_shims}:}$net_shim"
    ws_net_fix="1"
    ws_proxy_port="${MW4_CDN_PROXY_PORT:-}"
  fi
  if [ -n "$ws_shims" ]; then
    if [ -n "$ws_net_fix" ]; then
      MW4_WS_NET_FIX="$ws_net_fix" MW4_CDN_PROXY_PORT="$ws_proxy_port" \
        sil_ca_start_wineserver "$WINESERVER" -p60 "$ws_shims" 1 /dev/null || true
    else
      sil_ca_start_wineserver "$WINESERVER" -p60 "$ws_shims" 1 /dev/null || true
    fi
  else
    sil_ca_start_wineserver "$WINESERVER" -p60 "" 0 /dev/null || true
  fi
}

mw4_stop_wineserver() {
  local ws=${1:-"${WINESERVER:-}"}
  [ -n "$ws" ] || return 0
  # Fast-path on cold start: when stopping a real Wine wineserver binary and no
  # wineserver is alive, skip spawning -k/-w and reap any orphaned Wine
  # background/desktop daemons scoped strictly to this prefix.
  if [ "${MW4_FORCE_WINESERVER_STOP:-0}" != "1" ] && ! declare -F "$ws" >/dev/null 2>&1; then
    case "$ws" in
      */bin/wineserver)
        if ! /usr/bin/pgrep -ix 'wineserver' >/dev/null 2>&1; then
          if /usr/bin/pgrep -if 'winedevice(-ec)?\.exe|plugplay\.exe|explorer\.exe|services\.exe|svchost\.exe|rpcss\.exe|conhost\.exe' >/dev/null 2>&1; then
            if declare -F sil_ca_reap_orphan_winedevices >/dev/null 2>&1; then
              sil_ca_reap_orphan_winedevices "${WINEPREFIX:-}"
              return 0
            fi
          else
            return 0
          fi
        fi
        ;;
    esac
  fi
  if declare -F sil_ca_stop_wineserver >/dev/null 2>&1; then
    sil_ca_stop_wineserver "$ws" 25
    return 0
  fi
  [ -x "$ws" ] || return 0
  "$ws" -k 2>/dev/null || true
  "$ws" -w 2>/dev/null || true
}

mw4_snapshot_fresh_defaults() {
  local pfx=$1 tune=${2:-1} gpid=${3:-}
  [ "$tune" != 0 ] || return 0
  [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0
  [ ! -e "$pfx/.sil-mw4-preset-v9" ] && [ ! -e "$pfx/.sil-mw4-preset-v8" ] &&
    [ ! -e "$pfx/.sil-mw4-preset-v7" ] &&
    [ ! -e "$pfx/.sil-mw4-preset-v6" ] && [ ! -e "$pfx/.sil-mw4-preset-v5" ] &&
    [ ! -e "$pfx/.sil-mw4-preset-v4" ] &&
    [ ! -e "$pfx/.sil-mw4-preset-v3" ] && [ ! -e "$pfx/.sil-mw4-preset-v2" ] &&
    [ ! -e "$pfx/.sil-mw4-preset-v1" ] &&
    [ ! -e "$pfx/.sil-mw4-initial-v1.json" ] || return 0
  /usr/bin/perl - "$pfx" "$gpid" <<'MW4_SNAP_PERL' 2>/dev/null || true
  use strict;
  use warnings;
  use Cwd qw(abs_path);
  use File::Temp qw(tempfile);
  use JSON::PP qw(encode_json);

  my $prefix = abs_path($ARGV[0] // '');
  exit 0 unless defined $prefix && -d $prefix;
  my $gpid = (defined $ARGV[1] && $ARGV[1] =~ /^\d+$/) ? int($ARGV[1]) : 0;
  my $snap_path = "$prefix/.sil-mw4-initial-v1.json";
  exit 0 if -e $snap_path || -l $snap_path;

  sub under_prefix {
    my ($p) = @_;
    return 0 unless defined $p && !-l $p;
    my $r = abs_path($p);
    return defined $r && ($r eq $prefix || index($r, "$prefix/") == 0);
  }

  sub player_dirs {
    my @dirs;
    my $users = "$prefix/drive_c/users";
    return @dirs unless under_prefix($users) && -d $users;
    opendir(my $udh, $users) or return @dirs;
    my @ulist = sort grep { $_ ne '.' && $_ ne '..' } readdir($udh);
    closedir($udh);
    for my $u (@ulist) {
      my $up = "$users/$u";
      next unless under_prefix($up) && -d $up;
      for my $rel ('AppData/Local/Activision/Call of Duty/players', 'Documents/Call of Duty/players') {
        my $cur = $up;
        my $ok = 1;
        for my $seg (split m{/}, $rel) {
          $cur .= "/$seg";
          if (-l $cur || !-d $cur) { $ok = 0; last; }
        }
        push @dirs, $cur if $ok && under_prefix($cur);
      }
    }
    return @dirs;
  }

  sub read_kv {
    my ($mode) = @_;
    my %out;
    my @files;
    for my $pdir (player_dirs()) {
      opendir(my $dh, $pdir) or next;
      my @entries = sort grep { $_ ne '.' && $_ ne '..' } readdir($dh);
      closedir($dh);
      if ($mode eq 'gfx') {
        for my $e (@entries) {
          next unless $e =~ /^s\.1\.0\.cod26\.txt\d*$/;
          my $fp = "$pdir/$e";
          push @files, $fp if -f $fp && under_prefix($fp);
        }
      } else {
        for my $e (@entries) {
          my $sub = "$pdir/$e";
          next unless -d $sub && under_prefix($sub);
          opendir(my $sdh, $sub) or next;
          for my $f (sort readdir($sdh)) {
            next unless $f =~ /^g\.cod26\.1\.0\.l\.txt\d*$/;
            my $fp = "$sub/$f";
            push @files, $fp if -f $fp && under_prefix($fp);
          }
          closedir($sdh);
        }
      }
    }
    for my $fp (@files) {
      open(my $fh, '<:raw', $fp) or next;
      local $/;
      my $text = <$fh>;
      close($fh);
      next unless defined $text;
      while ($text =~ /^(?:\xEF\xBB\xBF)?[ \t]*(\w+)\@(\d+)(?:;[^=\r\n]*)?[ \t]*=[ \t]*((?:(?!\/\/)[^\r\n])*?)(?=[ \t]*(?:\/\/[^\r\n]*)?\r?$)/mg) {
        my ($name, $slot, $val) = ($1, $2, $3);
        $out{"$name\@$slot"} = $val;
        $out{$name} = $val unless exists $out{$name};
      }
    }
    return \%out;
  }

  my ($gfx, $audio) = ({}, {});
  for (1..12) {
    $gfx = read_kv('gfx');
    $audio = read_kv('audio');
    last if %$gfx;
    if ($gpid > 0 && !kill(0, $gpid)) { last; }
    sleep 1;
  }
  exit 0 unless %$gfx || %$audio;

  my $payload = JSON::PP->new->canonical(1)->encode({ graphics => $gfx, audio => $audio });
  my ($tfh, $tmp) = tempfile('.mw4-snap.XXXXXX', DIR => $prefix, UNLINK => 0);
  eval {
    binmode($tfh, ':raw');
    chmod 0600, $tmp;
    print {$tfh} $payload or die $!;
    close($tfh) or die $!;
    rename($tmp, $snap_path) or die $!;
  };
  if ($@) {
    unlink($tmp) if defined $tmp && -e $tmp;
    exit 1;
  }
MW4_SNAP_PERL
}

# Run Wine sc.exe writing output to a private regular file (not a pipe) so
# background Wine services inheriting stderr can never hang command substitution.
mw4_sc_run() {   # <wine_bin> <log_file> <verb> <service> [args...]
  local wbin=$1 logf=$2 verb=$3 svc=$4 out summary rc=0
  shift 4
  out=$(mktemp "${mw4_logs:-$home/logs}/.mw4-sc.XXXXXX") || return 1
  if [ "${mw4_sc_drv_host:-0}" = 1 ] && [ -n "${mw4_sc_ca_dylib:-}" ] && [ -f "${mw4_sc_ca_dylib:-}" ]; then
    WINEDEBUG="-all,err+sc" \
    BO6_CROSSARCH_NOP=1 \
    SIL_CROSSARCH_DRV_HOST=1 \
    SIL_CROSSARCH_ABI="${mw4_sc_ca_abi:-}" \
    SIL_BO6_CA_ABI="${mw4_sc_ca_abi:-}" \
    DYLD_INSERT_LIBRARIES="$mw4_sc_ca_dylib" \
      "$wbin" sc "$verb" "$svc" "$@" </dev/null >"$out" 2>&1 || rc=$?
  else
    WINEDEBUG="-all,err+sc" "$wbin" sc "$verb" "$svc" "$@" </dev/null >"$out" 2>&1 || rc=$?
  fi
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
  local wbin=$1 logf=$2 svc=$3 win_path=$4 i=0 poll_delay="${MW4_SC_POLL_DELAY:-0.05}"
  mw4_last_sc_out=""
  if ! mw4_sc_run "$wbin" "$logf" query "$svc"; then
    mw4_sc_run "$wbin" "$logf" create "$svc" type= kernel start= demand binPath= "$win_path" || true
  elif printf '%s\n' "$mw4_last_sc_out" | grep -q 'RUNNING'; then
    return 0
  fi
  if mw4_sc_run "$wbin" "$logf" start "$svc" && printf '%s\n' "$mw4_last_sc_out" | grep -q 'RUNNING'; then
    return 0
  fi
  while [ "$i" -lt 20 ]; do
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
# (read-only, symlink-safe, bounded read, zero python3/CLT dependency) so non-zero exits surface a cause.
mw4_summarize_crash() {   # <prefix_dir> [since_epoch]
  local pfx=${1:-} since=${2:-0}
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0
  /usr/bin/perl - "$pfx" "$since" <<'MW4_CRASH_PERL' 2>/dev/null || true
  use strict;
  use warnings;
  use Cwd qw(abs_path);
  use JSON::PP qw(decode_json);

  my $prefix = abs_path($ARGV[0] // '');
  exit 0 unless defined $prefix && -d $prefix;
  my $since = (defined $ARGV[1] && $ARGV[1] =~ /^\d+(?:\.\d+)?$/) ? $ARGV[1] + 0 : 0;
  my $cutoff = $since > 2 ? $since - 2 : 0;

  sub under_prefix {
    my ($p) = @_;
    return 0 unless defined $p && !-l $p;
    my $r = abs_path($p);
    return defined $r && ($r eq $prefix || index($r, "$prefix/") == 0);
  }

  sub safe_read {
    my ($path, $limit) = @_;
    $limit //= 524288;
    return undef unless defined $path && !-l $path && -f $path && under_prefix($path);
    open(my $fh, '<:raw', $path) or return undef;
    my $buf = '';
    read($fh, $buf, $limit);
    close($fh);
    return $buf;
  }

  my %candidates;
  my $users = "$prefix/drive_c/users";
  if (under_prefix($users) && -d $users) {
    if (opendir(my $udh, $users)) {
      for my $u (sort grep { $_ ne '.' && $_ ne '..' } readdir($udh)) {
        my $cur = "$users/$u";
        next unless under_prefix($cur) && -d $cur;
        my $ok = 1;
        for my $seg ('AppData', 'Local', 'Temp', 'Activision', 'Call of Duty') {
          $cur .= "/$seg";
          if (-l $cur || !-d $cur) { $ok = 0; last; }
        }
        next unless $ok && under_prefix($cur);
        opendir(my $cdh, $cur) or next;
        for my $sub (sort grep { $_ ne '.' && $_ ne '..' } readdir($cdh)) {
          my $base = "$cur/$sub";
          next unless -d $base && under_prefix($base);
          my $newest = 0;
          for my $fname ('datafile.json', 'crashhandler.log') {
            my $p = "$base/$fname";
            next unless !-l $p && -f $p;
            my @st = stat($p);
            next unless @st;
            my $mt = $st[9];
            $newest = $mt if $mt >= $cutoff && $mt > $newest;
          }
          $candidates{$base} = $newest if $newest > 0;
        }
        closedir($cdh);
      }
      closedir($udh);
    }
  }

  exit 0 unless %candidates;
  my ($crash_dir) = sort { $candidates{$b} <=> $candidates{$a} || $a cmp $b } keys %candidates;
  my @parts;

  my $df_raw = safe_read("$crash_dir/datafile.json");
  if (defined $df_raw && length($df_raw)) {
    my $df = eval { decode_json($df_raw) };
    if (ref($df) eq 'HASH') {
      my $sys_err = $df->{sys_error};
      if (defined $sys_err && !ref($sys_err) && "$sys_err" ne '' && "$sys_err" ne '0') {
        push @parts, "sys_error=$sys_err";
      }
      my $exc = exists $df->{exception_code} ? $df->{exception_code} : $df->{ExceptionCode};
      if (defined $exc && !ref($exc)) {
        if ($exc =~ /^-?\d+$/ && $exc != 0) {
          push @parts, sprintf("ExceptionCode=0x%08X", $exc & 0xffffffff);
        } else {
          (my $es = "$exc") =~ s/^\s+|\s+$//g;
          if ($es ne '' && $es ne '0' && lc($es) ne '0x0' && lc($es) ne '0x00000000') {
            push @parts, "ExceptionCode=$es";
          }
        }
      }
      my $sig = $df->{crash_signature};
      if (!@parts && defined $sig && !ref($sig)) {
        (my $ss = "$sig") =~ s/^\s+|\s+$//g;
        push @parts, "signature=$ss" if $ss ne '';
      }
      my $msg_raw = '';
      for my $k ('popup_exception_message', 'error_message', 'sys_error_msg', 'message') {
        if (defined $df->{$k} && !ref($df->{$k}) && $df->{$k} =~ /\S/) {
          $msg_raw = $df->{$k};
          last;
        }
      }
      if ($msg_raw ne '') {
        $msg_raw =~ s/\r//g;
        my @lines;
        for my $ln (split /\n/, $msg_raw) {
          $ln =~ s/\s+/ /g;
          $ln =~ s/^\s+|\s+$//g;
          push @lines, $ln if $ln ne '';
        }
        my @useful = grep {
          my $low = lc($_);
          index($low, 'allow steam to verify') != 0 &&
          index($low, 'this process will take a few minutes') != 0 &&
          index($low, 'to contact customer service support') != 0
        } @lines;
        @useful = @lines unless @useful;
        my $msg = substr(join('; ', @useful), 0, 220);
        push @parts, $msg if $msg ne '';
      }
    }
  }

  if (!@parts) {
    my $log_raw = safe_read("$crash_dir/crashhandler.log");
    if (defined $log_raw && length($log_raw)) {
      $log_raw =~ s/\r//g;
      my @hits;
      for my $raw_line (split /\n/, $log_raw) {
        $raw_line =~ s/\s+/ /g;
        $raw_line =~ s/^\s+|\s+$//g;
        next if $raw_line eq '' || index($raw_line, '[ CMDLINE]') >= 0 || index($raw_line, 'CMDLINE]:') >= 0;
        if ($raw_line =~ /(\[\s*(?:ERROR|FATAL)\]|sys_error|ExceptionCode|exception_code|Error Code:|DEV ERROR|Fatal|DirectX)/i) {
          push @hits, $raw_line;
          last if @hits >= 2;
        }
      }
      if (@hits) {
        push @parts, substr(join(' | ', @hits), 0, 220);
      } else {
        (my $cname = $crash_dir) =~ s{.*/}{};
        push @parts, "codCrashHandler log present ($cname, no error lines)";
      }
    }
  }

  print join(' | ', @parts), "\n" if @parts;
MW4_CRASH_PERL
}

# Tune MW4 s.1.0.cod26.txt* and */g.cod26.1.0.l.txt* across M1-M6+ / 8-128+ GB Macs
# using stock macOS /usr/bin/perl (zero Xcode CLT / python3 dependency).
# Args: <prefix> <cfg_w> <cfg_h> <mem_gb> <gpu_cores> <pcores> <gpu_tier> <chip_gen>
#       <ca_mtl4> <ca_mfx> <ca_dlss_fg> <perf_tune> [gpu_score]
mw4_tune_profiles() {
  /usr/bin/perl - "$@" <<'MW4_TUNE_PERL'
# MW4_TUNE_PERL_BEGIN
  use strict;
  use warnings;
  use Cwd qw(abs_path);
  use File::Basename qw(dirname);
  use File::Path qw(make_path);
  use File::Temp qw(tempfile);
  use JSON::PP qw(decode_json);

  die "mw4_tune_profiles requires 12-13 arguments\n" unless @ARGV >= 12;
  my ($pfx, $cfg_w, $cfg_h, $mem_gb, $gpu_cores, $pcores, $gpu_tier, $chip_gen,
      $ca_mtl4, $ca_mfx, $ca_dlss_fg, $perf_tune, $gpu_score_arg) = @ARGV;

  $cfg_w     = int($cfg_w);
  $cfg_h     = int($cfg_h);
  $mem_gb    = int($mem_gb);
  $gpu_cores = int($gpu_cores);
  $pcores    = int($pcores);
  $gpu_tier  = int($gpu_tier);
  $chip_gen  = int($chip_gen);

  $ca_mtl4 = ($ca_mtl4 eq '0') ? '0' : '1';
  $ca_mfx  = ($ca_mfx  eq '0') ? '0' : '1';
  $ca_dlss_fg = 'auto' unless defined $ca_dlss_fg && $ca_dlss_fg =~ /^(?:0|1|auto)$/;
  $perf_tune  = ($perf_tune eq '0') ? '0' : '1';

  sub chip_gpu_weight {
    my ($gen) = @_;
    return 22 if $gen >= 6;
    return 19 if $gen == 5;
    return 16 if $gen == 4;
    return 14 if $gen == 3;
    return 12 if $gen == 2;
    return 10;
  }

  my $gpu_score = (defined $gpu_score_arg && $gpu_score_arg =~ /^\d+$/ && $gpu_score_arg > 0)
    ? int($gpu_score_arg)
    : $gpu_cores * chip_gpu_weight($chip_gen);

  my $lighting_guard = (($ENV{MW4_LIGHTING_GUARD} // '1') eq '0') ? '0' : '1';
  my $reflection_stages = $ENV{MW4_REFLECTION_STAGES} // '';
  my $aim_input = lc($ENV{MW4_AIM_INPUT} // 'auto');
  $aim_input = 'auto' unless $aim_input =~ /^(?:auto|controller|mouse)$/;
  my $ctrl_connected = (($ENV{SIL_CONTROLLER_CONNECTED} // '0') eq '1') ? 1 : 0;

  my $explicit_workers = '';
  if (defined $ENV{MW4_WORKERS} && $ENV{MW4_WORKERS} =~ /^([2-9]|1[0-2])$/) {
    $explicit_workers = $1;
  }
  my $explicit_vram = '';
  if (defined $ENV{MW4_VRAM_SCALE} && $ENV{MW4_VRAM_SCALE} =~ /^(?:0\.[4-9][0-9]*|1(?:\.0+)?)$/) {
    $explicit_vram = sprintf('%.6f', $ENV{MW4_VRAM_SCALE} + 0);
  }

  my $explicit_res = '';
  my $res_stamp_val = '';
  if (defined $ENV{MW4_RES} && $ENV{MW4_RES} =~ /^\s*native\s*$/i) {
    if ($cfg_w > 0 && $cfg_h > 0) {
      $explicit_res = "${cfg_w}x${cfg_h}";
      $res_stamp_val = "native:${cfg_w}x${cfg_h}";
    }
  } elsif (defined $ENV{MW4_RES} && $ENV{MW4_RES} =~ /^\s*([1-9][0-9]{0,4})\s*(?:[\sxX]|\xC3\x97)\s*([1-9][0-9]{0,4})\s*$/) {
    if ($1 <= 32767 && $2 <= 32767) {
      $explicit_res = "${1}x${2}";
      $res_stamp_val = $explicit_res;
    }
  }

  my $explicit_upscaling = '';
  if (defined $ENV{MW4_UPSCALING_QUALITY}) {
    (my $u = $ENV{MW4_UPSCALING_QUALITY}) =~ s/^\s+|\s+$//g;
    my %valid_upscaling = (
      'ultra performance'   => 'Ultra Performance',
      'maximum performance' => 'Maximum Performance',
      'balanced'            => 'Balanced',
      'maximum quality'     => 'Maximum Quality',
      'native resolution'   => 'Native Resolution',
    );
    $explicit_upscaling = $valid_upscaling{lc($u)} // '';
  }
  my $explicit_tex_q = '';
  if (defined $ENV{MW4_TEXTURE_QUALITY} && $ENV{MW4_TEXTURE_QUALITY} =~ /^\s*([0-3])\s*$/) {
    $explicit_tex_q = $1;
  }
  my $explicit_shader_q = '';
  if (defined $ENV{MW4_SHADER_QUALITY}) {
    (my $sq = $ENV{MW4_SHADER_QUALITY}) =~ s/^\s+|\s+$//g;
    my %valid_shader_q = (
      'default' => 'Default',
      'medium'  => 'Medium',
      'low'     => 'Low',
    );
    $explicit_shader_q = $valid_shader_q{lc($sq)} // '';
  }
  my $hd_mode = lc($ENV{MW4_HD_TEXTURES} // 'off');
  $hd_mode =~ s/^\s+|\s+$//g;
  $hd_mode = 'off' unless $hd_mode =~ /^(?:live|cache|mirror)$/;
  my $hd_stream_mb = '32768';
  if (defined $ENV{MW4_HD_STREAM_LIMIT_MB} && $ENV{MW4_HD_STREAM_LIMIT_MB} =~ /^\s*(\d+)\s*$/) {
    my $n = int($1);
    $hd_stream_mb = "$n" if $n >= 512 && $n <= 65536;
  }

  my $native_dlss_fg_avail = ($ca_mtl4 eq '1' && $ca_mfx eq '1') ? 1 : 0;

  # Reserve >=2 P-cores on 4P-8P chips (and >=3 on 10P+) for MainThrd + D3DMetal + wineserver + CoreAudio:
  # 4P->2, 5P->3, 6P->4, 8P->5, 10P->7, 12P->8, 16P+->10.
  sub compute_workers {
    my ($pc, $ov) = @_;
    return $ov if defined $ov && $ov ne '';
    return '10' if $pc >= 16;
    return '8'  if $pc >= 12;
    return '7'  if $pc >= 10;
    return '5'  if $pc >= 8;
    return '4'  if $pc >= 6;
    return '3'  if $pc >= 5;
    return '2';
  }

  sub legacy_v7_compute_workers {
    my ($pc, $ov) = @_;
    return $ov if defined $ov && $ov ne '';
    return '10' if $pc >= 16;
    return '8'  if $pc >= 12;
    return '7'  if $pc >= 10;
    return '6'  if $pc >= 8;
    return '4'  if $pc >= 5;
    return '3'  if $pc >= 4;
    return '2';
  }

  sub compute_http_stream_mb {
    my ($m_gb) = @_;
    return '1024' if $m_gb <= 12;
    return '2048' if $m_gb <= 28;
    return '4096';
  }

  sub hardware_defaults {
    my ($m_gb, $g_tier, $g_score, $pc, $ov_w, $ov_vram) = @_;
    my ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $bullet_imp);
    if ($m_gb <= 12) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $bullet_imp) =
        ('2', '0.550000', 'Low', '1', 'aniso 8x', 'Off', 'Off', 'false');
    } elsif ($m_gb <= 16) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $bullet_imp) =
        ('1', '0.650000', 'High', '0', 'aniso 16x', 'Low', 'Low', 'true');
    } elsif ($m_gb <= 20) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $bullet_imp) =
        ('1', '0.680000', 'High', '0', 'aniso 16x', 'Low', 'Low', 'true');
    } elsif ($m_gb <= 28) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $bullet_imp) =
        ('0', '0.700000', 'High', '0', 'aniso 16x', 'Low', 'Low', 'true');
    } elsif ($m_gb <= 40) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $bullet_imp) =
        ('0', '0.750000', 'High', '0', 'aniso 16x', 'Low', 'Low', 'true');
    } else {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $bullet_imp) =
        ('0', '0.800000', 'High', '0', 'aniso 16x', 'Low', 'Low', 'true');
    }
    $vram_scale = $ov_vram if defined $ov_vram && $ov_vram ne '';

    my ($dlss_mode, $model_q, $terrain_q, $shadow_q, $shadow_filt, $sun_res,
        $vol_q, $part_q, $def_phys, $refl_half, $persist_dmg, $corpse_lim,
        $water_wet, $marks_player, $subdiv_lvl, $tess_q);
    if ($g_tier >= 4) {
      $dlss_mode = 'Maximum Quality'; $model_q = 'High Quality'; $terrain_q = 'High';
      $shadow_q = 'High'; $shadow_filt = 'Medium'; $sun_res = '1024';
      $vol_q = 'QUALITY_HIGH'; $part_q = 'medium'; $def_phys = 'High Quality';
      $refl_half = 'false'; $persist_dmg = 'true'; $corpse_lim = '28';
      $water_wet = 'true'; $marks_player = 'false';
      $subdiv_lvl = '3'; $tess_q = '1_Near';
    } elsif ($g_tier == 3) {
      $dlss_mode = 'Maximum Quality'; $model_q = 'High Quality'; $terrain_q = 'High';
      $shadow_q = 'Medium'; $shadow_filt = 'Medium'; $sun_res = '1024';
      $vol_q = 'QUALITY_MEDIUM'; $part_q = 'medium'; $def_phys = 'Medium Quality';
      $refl_half = 'false'; $persist_dmg = 'true'; $corpse_lim = '28';
      $water_wet = 'true'; $marks_player = 'false';
      $subdiv_lvl = '3'; $tess_q = '1_Near';
    } elsif ($g_tier == 2) {
      $dlss_mode = 'Maximum Quality'; $model_q = 'High Quality';
      $terrain_q = ($m_gb >= 24) ? 'High' : 'Medium';
      $shadow_q = ($m_gb >= 24) ? 'Medium' : 'Low';
      $shadow_filt = ($m_gb >= 24) ? 'Medium' : 'Low';
      $sun_res = '512';
      $vol_q = ($m_gb >= 24) ? 'QUALITY_MEDIUM' : 'QUALITY_LOW';
      $part_q = 'low'; $def_phys = 'Low Quality';
      $refl_half = 'false'; $persist_dmg = 'true'; $corpse_lim = '20';
      $water_wet = 'false'; $marks_player = 'false';
      $subdiv_lvl = ($m_gb >= 24) ? '3' : '2';
      $tess_q = ($m_gb >= 24) ? '1_Near' : '0_Off';
    } elsif ($g_score >= 140) {
      $dlss_mode = 'Balanced'; $model_q = 'Medium Quality'; $terrain_q = 'Very Low';
      $shadow_q = 'Very_Low'; $shadow_filt = 'Low'; $sun_res = '256';
      $vol_q = 'QUALITY_LOW'; $part_q = 'very low'; $def_phys = 'Low Quality';
      $refl_half = 'true'; $persist_dmg = 'false'; $corpse_lim = '12';
      $water_wet = 'false'; $marks_player = 'true';
      $subdiv_lvl = '2'; $tess_q = '0_Off';
    } else {
      $dlss_mode = 'Maximum Performance'; $model_q = 'Medium Quality'; $terrain_q = 'Very Low';
      $shadow_q = 'Very_Low'; $shadow_filt = 'Low'; $sun_res = '256';
      $vol_q = 'QUALITY_LOW'; $part_q = 'very low'; $def_phys = 'Low Quality';
      $refl_half = 'true'; $persist_dmg = 'false'; $corpse_lim = '8';
      $water_wet = 'false'; $marks_player = 'true';
      $subdiv_lvl = ($g_score >= 96 && $m_gb >= 16) ? '2' : '1';
      $tess_q = '0_Off';
    }

    # Low-RAM safety caps (protect 8-12 GB from OOM and keep 16-20 GB clear of swap cliffs).
    if ($m_gb <= 12) {
      $dlss_mode = 'Maximum Performance'; $model_q = 'Medium Quality'; $terrain_q = 'Very Low';
      $shadow_q = 'Very_Low'; $shadow_filt = 'Low'; $sun_res = '256';
      $vol_q = 'QUALITY_LOW'; $part_q = 'very low'; $def_phys = 'Low Quality';
      $refl_half = 'true'; $persist_dmg = 'false'; $corpse_lim = '8';
      $water_wet = 'false'; $marks_player = 'true';
      $subdiv_lvl = '1'; $tess_q = '0_Off';
    } elsif ($m_gb <= 20) {
      $vol_q = 'QUALITY_LOW'; $refl_half = 'true';
      $subdiv_lvl = '2' if $subdiv_lvl > 2;
      $tess_q = '0_Off';
    }

    # Re-harden WeatherGridVolumesQuality=Off and SSRQuality@0/@1=Off across ALL tiers
    # (matching BO7; prevents volumetric fog and screen-space reflection NaN horizon/water artifacts).
    # Tier 0-1 (g_tier <= 1) disable AmbientLightingQuality and ScreenSpaceShadowQuality (live-proven
    # +7.7%..+14.2% FPS on M1 Pro fire/smoke scenes while keeping textures, faces, and lighting crisp);
    # Tier 2+ (>=24 GB Macs) unlock AmbientLightingQuality=Medium while keeping ShadingQuality=Low
    # across ALL tiers (live Probe A vs B proved ShadingQuality=High halves FPS via qualityTable
    # with zero visual gain; kept in one-time @preset_list so manual in-game tweaks persist).
    # ShaderQuality defaults to Low across all tiers (unlocked from @always_core; explicit
    # MW4_SHADER_QUALITY=default|medium|low supported), protecting M1/Apple7 from tiled ground-grid
    # artifacts and +21..28 ms GPU cost and M2-M5+/Apple8+ from black operator skin while
    # SubdivisionLevel=2/3 restores smooth Catmull-Clark character faces.
    my $weather_q = 'Off';
    my $ssr_q     = 'Off';
    my $shading_q = 'Low';
    if ($g_tier <= 1) {
      $ao_q  = 'Off';
      $sss_q = 'Off';
    } elsif ($g_tier >= 2 && $m_gb >= 24) {
      $ao_q = 'Medium';
    }

    # Never enable Frame Generation automatically on Tier 1/2 Macs (interpolating from low real FPS
    # causes severe camera blur/latency); auto-enable only on high-FPS Tier 3/4 (>=24 GB) Metal 4 Macs.
    my $dlss_fg_on = ($native_dlss_fg_avail && ($ca_dlss_fg eq '1' || ($ca_dlss_fg eq 'auto' && $g_tier >= 3 && $m_gb >= 24))) ? 'true' : 'false';
    my $workers = compute_workers($pc, $ov_w);

    return {
      'ShaderQuality'                     => 'Low',
      'SubdivisionLevel'                  => $subdiv_lvl,
      'Tessellation'                      => $tess_q,
      'DLSSPerfModeMP'                    => $dlss_mode,
      'DLSSSharpnessMP'                   => '0.300000',
      'DLSSFrameGeneration'               => $dlss_fg_on,
      'IntelXeLL@1'                       => 'false',
      'OfflineGameUpdaterUsage'           => 'minimum',
      'SustainabilityReduceQualityIdle@0' => 'off',
      'SustainabilityReduceQualityIdle@1' => 'off',
      'DofEnable'                         => 'Off',
      'DofWeaponDisable'                  => 'true',
      'DofWorldDisable'                   => 'true',
      'DepthOfFieldQuality'               => 'Low',
      'WaterWaveWetness'                  => $water_wet,
      'MarksEntsPlayerOnly'               => $marks_player,
      'BulletImpacts'                     => $bullet_imp,
      'TextureQuality'                    => $tex_q,
      'TextureFilter'                     => $tex_filter,
      'ModelQuality'                      => $model_q,
      'TerrainQuality'                    => $terrain_q,
      'WorldStreamingQuality'             => $world_stream,
      'STLodSkip'                         => $st_lod_skip,
      'DeferredPhysics'                   => $def_phys,
      'ShadowQuality'                     => $shadow_q,
      'ShadowFilteringQuality'            => $shadow_filt,
      'StaticSunshadowClipmapResolution'  => $sun_res,
      'ReflectionProbeHalfResolution'     => $refl_half,
      'ReflectionProbeRelighting'         => '4',
      'VolumetricQuality@0'               => $vol_q,
      'VolumetricQuality@1'               => $vol_q,
      'ShadingQuality'                    => $shading_q,
      'WeatherGridVolumesQuality'         => $weather_q,
      'SSRQuality@0'                      => $ssr_q,
      'SSRQuality@1'                      => $ssr_q,
      'AmbientLightingQuality'            => $ao_q,
      'ScreenSpaceShadowQuality'          => $sss_q,
      'ParticleQuality'                   => $part_q,
      'PersistentDamageLayer'             => $persist_dmg,
      'CorpseLimit'                       => $corpse_lim,
      'VideoMemoryScaleMP'                => $vram_scale,
      'RendererWorkerCount'               => $workers,
    };
  }

  sub legacy_v8_hardware_defaults {
    my ($m_gb, $g_tier, $g_score, $pc, $ov_w, $ov_vram) = @_;
    my ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $bullet_imp);
    if ($m_gb <= 12) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $bullet_imp) =
        ('2', '0.500000', 'Low', '1', 'aniso 8x', 'Off', 'Off', 'false');
    } elsif ($m_gb <= 16) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $bullet_imp) =
        ('1', '0.600000', 'High', '0', 'aniso 16x', 'Low', 'Low', 'true');
    } elsif ($m_gb <= 20) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $bullet_imp) =
        ('1', '0.620000', 'High', '0', 'aniso 16x', 'Low', 'Low', 'true');
    } elsif ($m_gb <= 28) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $bullet_imp) =
        ('0', '0.680000', 'High', '0', 'aniso 16x', 'Low', 'Low', 'true');
    } elsif ($m_gb <= 40) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $bullet_imp) =
        ('0', '0.720000', 'High', '0', 'aniso 16x', 'Low', 'Low', 'true');
    } else {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $bullet_imp) =
        ('0', '0.780000', 'High', '0', 'aniso 16x', 'Low', 'Low', 'true');
    }
    $vram_scale = $ov_vram if defined $ov_vram && $ov_vram ne '';

    my ($dlss_mode, $model_q, $terrain_q, $shadow_q, $shadow_filt, $sun_res,
        $vol_q, $part_q, $def_phys, $refl_half, $persist_dmg, $corpse_lim,
        $water_wet, $marks_player);
    if ($g_tier >= 4) {
      $dlss_mode = 'Maximum Quality'; $model_q = 'High Quality'; $terrain_q = 'High';
      $shadow_q = 'High'; $shadow_filt = 'Medium'; $sun_res = '1024';
      $vol_q = 'QUALITY_HIGH'; $part_q = 'medium'; $def_phys = 'High Quality';
      $refl_half = 'false'; $persist_dmg = 'true'; $corpse_lim = '28';
      $water_wet = 'true'; $marks_player = 'false';
    } elsif ($g_tier == 3) {
      $dlss_mode = 'Maximum Quality'; $model_q = 'High Quality'; $terrain_q = 'High';
      $shadow_q = 'Medium'; $shadow_filt = 'Medium'; $sun_res = '1024';
      $vol_q = 'QUALITY_MEDIUM'; $part_q = 'medium'; $def_phys = 'Medium Quality';
      $refl_half = 'false'; $persist_dmg = 'true'; $corpse_lim = '28';
      $water_wet = 'true'; $marks_player = 'false';
    } elsif ($g_tier == 2) {
      $dlss_mode = 'Maximum Quality'; $model_q = 'High Quality';
      $terrain_q = ($m_gb >= 24) ? 'High' : 'Medium';
      $shadow_q = ($m_gb >= 24) ? 'Medium' : 'Low';
      $shadow_filt = 'Low'; $sun_res = '1024';
      $vol_q = 'QUALITY_LOW'; $part_q = 'low'; $def_phys = 'Low Quality';
      $refl_half = 'false'; $persist_dmg = 'true'; $corpse_lim = '20';
      $water_wet = 'false'; $marks_player = 'false';
    } elsif ($g_score >= 140) {
      $dlss_mode = 'Balanced'; $model_q = 'Medium Quality'; $terrain_q = 'Very Low';
      $shadow_q = 'Very_Low'; $shadow_filt = 'Low'; $sun_res = '512';
      $vol_q = 'QUALITY_LOW'; $part_q = 'very low'; $def_phys = 'Low Quality';
      $refl_half = 'true'; $persist_dmg = 'false'; $corpse_lim = '12';
      $water_wet = 'false'; $marks_player = 'true';
    } else {
      $dlss_mode = 'Maximum Performance'; $model_q = 'Medium Quality'; $terrain_q = 'Very Low';
      $shadow_q = 'Very_Low'; $shadow_filt = 'Low'; $sun_res = '512';
      $vol_q = 'QUALITY_LOW'; $part_q = 'very low'; $def_phys = 'Low Quality';
      $refl_half = 'true'; $persist_dmg = 'false'; $corpse_lim = '8';
      $water_wet = 'false'; $marks_player = 'true';
    }
    if ($m_gb <= 12) {
      $dlss_mode = 'Maximum Performance'; $model_q = 'Medium Quality'; $terrain_q = 'Very Low';
      $shadow_q = 'Very_Low'; $shadow_filt = 'Low'; $sun_res = '512';
      $vol_q = 'QUALITY_LOW'; $part_q = 'very low'; $def_phys = 'Low Quality';
      $refl_half = 'true'; $persist_dmg = 'false'; $corpse_lim = '8';
      $water_wet = 'false'; $marks_player = 'true';
    } elsif ($m_gb <= 20) {
      $vol_q = 'QUALITY_LOW'; $refl_half = 'true';
    }
    my $weather_q = 'Off';
    my $ssr_q     = 'Off';
    my $shading_q = 'Low';
    if ($g_tier >= 2 && $m_gb >= 24) {
      $ao_q      = 'Medium';
      $shading_q = 'High';
    }
    my $dlss_fg_on = ($native_dlss_fg_avail && ($ca_dlss_fg eq '1' || ($ca_dlss_fg eq 'auto' && $g_tier >= 3 && $m_gb >= 24))) ? 'true' : 'false';
    my $workers = compute_workers($pc, $ov_w);
    return {
      'ShaderQuality'                     => 'Low',
      'SubdivisionLevel'                  => '0',
      'Tessellation'                      => '0_Off',
      'DLSSPerfModeMP'                    => $dlss_mode,
      'DLSSSharpnessMP'                   => '0.300000',
      'DLSSFrameGeneration'               => $dlss_fg_on,
      'IntelXeLL@1'                       => 'false',
      'OfflineGameUpdaterUsage'           => 'minimum',
      'SustainabilityReduceQualityIdle@0' => 'full',
      'SustainabilityReduceQualityIdle@1' => '30 seconds',
      'DofEnable'                         => 'Off',
      'DofWeaponDisable'                  => 'true',
      'DofWorldDisable'                   => 'true',
      'DepthOfFieldQuality'               => 'Low',
      'WaterWaveWetness'                  => $water_wet,
      'MarksEntsPlayerOnly'               => $marks_player,
      'BulletImpacts'                     => $bullet_imp,
      'TextureQuality'                    => $tex_q,
      'TextureFilter'                     => $tex_filter,
      'ModelQuality'                      => $model_q,
      'TerrainQuality'                    => $terrain_q,
      'WorldStreamingQuality'             => $world_stream,
      'STLodSkip'                         => $st_lod_skip,
      'DeferredPhysics'                   => $def_phys,
      'ShadowQuality'                     => $shadow_q,
      'ShadowFilteringQuality'            => $shadow_filt,
      'StaticSunshadowClipmapResolution'  => $sun_res,
      'ReflectionProbeHalfResolution'     => $refl_half,
      'ReflectionProbeRelighting'         => '2',
      'VolumetricQuality@0'               => $vol_q,
      'VolumetricQuality@1'               => $vol_q,
      'ShadingQuality'                    => $shading_q,
      'WeatherGridVolumesQuality'         => $weather_q,
      'SSRQuality@0'                      => $ssr_q,
      'SSRQuality@1'                      => $ssr_q,
      'AmbientLightingQuality'            => $ao_q,
      'ScreenSpaceShadowQuality'          => $sss_q,
      'ParticleQuality'                   => $part_q,
      'PersistentDamageLayer'             => $persist_dmg,
      'CorpseLimit'                       => $corpse_lim,
      'VideoMemoryScaleMP'                => $vram_scale,
      'RendererWorkerCount'               => $workers,
    };
  }

  sub apply_v9_legacy_repairs {
    my ($old_hw, $cur_hw) = @_;
    $old_hw->{'WeatherGridVolumesQuality'}         = ['Off', 'Low'];
    $old_hw->{'SSRQuality@0'}                      = ['Off', 'Low'];
    $old_hw->{'SSRQuality@1'}                      = ['Off', 'Low'];
    $old_hw->{'DofEnable'}                         = ['Off', 'On', 'Script'];
    $old_hw->{'DofWorldDisable'}                   = ['false', 'true'];
    $old_hw->{'SustainabilityReduceQualityIdle@0'} = ['off', 'min', 'full'];
    $old_hw->{'SustainabilityReduceQualityIdle@1'} = ['off', '30 seconds'];
    $old_hw->{'ShaderQuality'}                     = ['Default', 'Medium'];
    $old_hw->{'SubdivisionLevel'}                  = '0';
    $old_hw->{'Tessellation'}                      = '0_Off';
    if ($cur_hw->{'ReflectionProbeHalfResolution'} eq 'true') {
      $old_hw->{'ReflectionProbeHalfResolution'} = ['true', 'false'];
    }
    if ($cur_hw->{'ShadowFilteringQuality'} eq 'Low') {
      $old_hw->{'ShadowFilteringQuality'} = ['Low', 'Medium'];
    }
    if ($cur_hw->{'VideoMemoryScaleMP'} eq '0.650000') {
      $old_hw->{'VideoMemoryScaleMP'} = ['0.550000', '0.600000'];
    }
    return $old_hw;
  }

  sub legacy_v7_hardware_defaults {
    my ($m_gb, $g_tier, $g_score, $pc, $ov_w, $ov_vram) = @_;
    my ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $weather_q, $bullet_imp);
    if ($m_gb <= 12) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $weather_q, $bullet_imp) =
        ('2', '0.450000', 'Low', '1', 'aniso 8x', 'Off', 'Off', 'Off', 'false');
    } elsif ($m_gb <= 16) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $weather_q, $bullet_imp) =
        ('1', '0.550000', 'High', '0', 'aniso 16x', 'Low', 'Low', 'Low', 'true');
    } elsif ($m_gb <= 20) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $weather_q, $bullet_imp) =
        ('1', '0.550000', 'High', '0', 'aniso 16x', 'Low', 'Low', 'Low', 'true');
    } elsif ($m_gb <= 28) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $weather_q, $bullet_imp) =
        ('0', '0.620000', 'High', '0', 'aniso 16x', 'Low', 'Low', 'Low', 'true');
    } elsif ($m_gb <= 40) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $weather_q, $bullet_imp) =
        ('0', '0.680000', 'High', '0', 'aniso 16x', 'Low', 'Low', 'Low', 'true');
    } elsif ($m_gb <= 56) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $weather_q, $bullet_imp) =
        ('0', '0.750000', 'High', '0', 'aniso 16x', 'Low', 'Low', 'Low', 'true');
    } else {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q, $weather_q, $bullet_imp) =
        ('0', '0.800000', 'High', '0', 'aniso 16x', 'Low', 'Low', 'Low', 'true');
    }
    $vram_scale = $ov_vram if defined $ov_vram && $ov_vram ne '';

    my ($dlss_mode, $model_q, $terrain_q, $shadow_q, $shadow_filt, $sun_res,
        $vol_q, $part_q, $def_phys, $refl_half, $persist_dmg, $corpse_lim,
        $water_wet, $marks_player);
    if ($g_tier >= 4) {
      $dlss_mode = 'Maximum Quality'; $model_q = 'High Quality'; $terrain_q = 'High';
      $shadow_q = 'High'; $shadow_filt = 'Medium'; $sun_res = '1024';
      $vol_q = 'QUALITY_HIGH'; $part_q = 'medium'; $def_phys = 'High Quality';
      $refl_half = 'false'; $persist_dmg = 'true'; $corpse_lim = '28';
      $water_wet = 'true'; $marks_player = 'false';
    } elsif ($g_tier == 3) {
      $dlss_mode = 'Maximum Quality'; $model_q = 'High Quality'; $terrain_q = 'High';
      $shadow_q = 'Medium'; $shadow_filt = 'Medium'; $sun_res = '1024';
      $vol_q = 'QUALITY_MEDIUM'; $part_q = 'medium'; $def_phys = 'Medium Quality';
      $refl_half = 'false'; $persist_dmg = 'true'; $corpse_lim = '28';
      $water_wet = 'true'; $marks_player = 'false';
    } elsif ($g_tier == 2) {
      $dlss_mode = 'Balanced'; $model_q = 'High Quality'; $terrain_q = 'Medium';
      $shadow_q = 'Low'; $shadow_filt = 'Low'; $sun_res = '1024';
      $vol_q = 'QUALITY_LOW'; $part_q = 'low'; $def_phys = 'Low Quality';
      $refl_half = 'false'; $persist_dmg = 'true'; $corpse_lim = '20';
      $water_wet = 'false'; $marks_player = 'false';
    } elsif ($g_score >= 140) {
      $dlss_mode = 'Maximum Performance'; $model_q = 'Medium Quality'; $terrain_q = 'Very Low';
      $shadow_q = 'Very_Low'; $shadow_filt = 'Low'; $sun_res = '512';
      $vol_q = 'QUALITY_LOW'; $part_q = 'very low'; $def_phys = 'Low Quality';
      $refl_half = 'true'; $persist_dmg = 'false'; $corpse_lim = '12';
      $water_wet = 'false'; $marks_player = 'true';
    } else {
      $dlss_mode = 'Maximum Performance'; $model_q = 'Medium Quality'; $terrain_q = 'Very Low';
      $shadow_q = 'Very_Low'; $shadow_filt = 'Low'; $sun_res = '512';
      $vol_q = 'QUALITY_LOW'; $part_q = 'very low'; $def_phys = 'Low Quality';
      $refl_half = 'true'; $persist_dmg = 'false'; $corpse_lim = '8';
      $water_wet = 'false'; $marks_player = 'true';
    }
    if ($m_gb <= 12) {
      $dlss_mode = 'Maximum Performance'; $model_q = 'Medium Quality'; $terrain_q = 'Very Low';
      $shadow_q = 'Very_Low'; $shadow_filt = 'Low'; $sun_res = '512';
      $vol_q = 'QUALITY_LOW'; $part_q = 'very low'; $def_phys = 'Low Quality';
      $refl_half = 'true'; $persist_dmg = 'false'; $corpse_lim = '8';
      $water_wet = 'false'; $marks_player = 'true';
    } elsif ($m_gb <= 20) {
      $vol_q = 'QUALITY_LOW'; $refl_half = 'true';
    }
    my $ssr_q = 'Off';
    if ($g_tier >= 3 && $m_gb >= 24) {
      $ao_q  = 'Medium';
      $ssr_q = 'Low';
    }
    my $dlss_fg_on = ($native_dlss_fg_avail && ($ca_dlss_fg eq '1' || ($ca_dlss_fg eq 'auto' && $g_tier >= 3 && $m_gb >= 24))) ? 'true' : 'false';
    my $workers = legacy_v7_compute_workers($pc, $ov_w);

    return {
      'DLSSPerfModeMP'                  => $dlss_mode,
      'DLSSSharpnessMP'                 => '0.000000',
      'DLSSFrameGeneration'             => $dlss_fg_on,
      'IntelXeLL@1'                     => 'false',
      'OfflineGameUpdaterUsage'         => 'minimum',
      'DofWeaponDisable'                => 'true',
      'DofWorldDisable'                 => 'true',
      'DepthOfFieldQuality'             => 'Low',
      'WaterWaveWetness'                => $water_wet,
      'MarksEntsPlayerOnly'             => $marks_player,
      'BulletImpacts'                   => $bullet_imp,
      'TextureQuality'                  => $tex_q,
      'TextureFilter'                   => $tex_filter,
      'ModelQuality'                    => $model_q,
      'TerrainQuality'                  => $terrain_q,
      'WorldStreamingQuality'           => $world_stream,
      'STLodSkip'                       => $st_lod_skip,
      'DeferredPhysics'                 => $def_phys,
      'ShadowQuality'                   => $shadow_q,
      'ShadowFilteringQuality'          => $shadow_filt,
      'StaticSunshadowClipmapResolution'=> $sun_res,
      'ReflectionProbeHalfResolution'   => $refl_half,
      'ReflectionProbeRelighting'       => '2',
      'VolumetricQuality@0'             => $vol_q,
      'VolumetricQuality@1'             => $vol_q,
      'ShadingQuality'                  => 'Low',
      'WeatherGridVolumesQuality'       => $weather_q,
      'SSRQuality@0'                    => $ssr_q,
      'SSRQuality@1'                    => $ssr_q,
      'AmbientLightingQuality'          => $ao_q,
      'ScreenSpaceShadowQuality'        => $sss_q,
      'ParticleQuality'                 => $part_q,
      'PersistentDamageLayer'           => $persist_dmg,
      'CorpseLimit'                     => $corpse_lim,
      'VideoMemoryScaleMP'              => $vram_scale,
      'RendererWorkerCount'             => $workers,
    };
  }

  sub legacy_v6_hardware_defaults {
    my ($m_gb, $g_tier, $g_score, $pc, $ov_w, $ov_vram) = @_;
    my $d = legacy_v7_hardware_defaults($m_gb, $g_tier, $g_score, $pc, $ov_w, $ov_vram);
    $d->{'WeatherGridVolumesQuality'} = 'Off';
    $d->{'SSRQuality@0'}              = 'Off';
    $d->{'SSRQuality@1'}              = 'Off';
    $d->{'AmbientLightingQuality'}    = ($m_gb <= 12) ? 'Off' : 'Low';
    return $d;
  }

  sub legacy_v4_hardware_defaults {
    my ($m_gb, $g_tier, $g_score, $pc, $ov_w, $ov_vram) = @_;
    my ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q);
    if ($m_gb <= 12) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q) =
        ('2', '0.450000', 'Low', '1', 'aniso 8x', 'Off', 'Off');
    } elsif ($m_gb <= 16) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q) =
        ('1', '0.550000', 'Low', '1', 'aniso 8x', 'Low', 'Low');
    } elsif ($m_gb <= 20) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q) =
        ('1', '0.550000', 'High', '0', 'aniso 16x', 'Low', 'Low');
    } elsif ($m_gb <= 28) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q) =
        ('0', '0.620000', 'High', '0', 'aniso 16x', 'Low', 'Low');
    } elsif ($m_gb <= 40) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q) =
        ('0', '0.680000', 'High', '0', 'aniso 16x', 'Low', 'Low');
    } elsif ($m_gb <= 56) {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q) =
        ('0', '0.750000', 'High', '0', 'aniso 16x', 'Low', 'Low');
    } else {
      ($tex_q, $vram_scale, $world_stream, $st_lod_skip, $tex_filter, $ao_q, $sss_q) =
        ('0', '0.800000', 'High', '0', 'aniso 16x', 'Low', 'Low');
    }
    $vram_scale = $ov_vram if defined $ov_vram && $ov_vram ne '';

    my ($dlss_mode, $model_q, $terrain_q, $shadow_q, $shadow_filt, $sun_res,
        $vol_q, $part_q, $def_phys, $refl_half, $persist_dmg, $corpse_lim);
    if ($g_tier >= 4) {
      $dlss_mode = 'Maximum Quality'; $model_q = 'High Quality'; $terrain_q = 'High';
      $shadow_q = 'High'; $shadow_filt = 'Medium'; $sun_res = '1024';
      $vol_q = 'QUALITY_HIGH'; $part_q = 'medium'; $def_phys = 'High Quality';
      $refl_half = 'false'; $persist_dmg = 'true'; $corpse_lim = '28';
    } elsif ($g_tier == 3) {
      $dlss_mode = 'Maximum Quality'; $model_q = 'High Quality'; $terrain_q = 'High';
      $shadow_q = 'Medium'; $shadow_filt = 'Medium'; $sun_res = '1024';
      $vol_q = 'QUALITY_MEDIUM'; $part_q = 'medium'; $def_phys = 'Medium Quality';
      $refl_half = 'false'; $persist_dmg = 'true'; $corpse_lim = '28';
    } elsif ($g_tier == 2) {
      $dlss_mode = 'Balanced'; $model_q = 'High Quality'; $terrain_q = 'Medium';
      $shadow_q = 'Low'; $shadow_filt = 'Low'; $sun_res = '1024';
      $vol_q = 'QUALITY_LOW'; $part_q = 'low'; $def_phys = 'Low Quality';
      $refl_half = 'false'; $persist_dmg = 'true'; $corpse_lim = '20';
    } elsif ($g_score >= 140) {
      $dlss_mode = 'Maximum Performance'; $model_q = 'Medium Quality'; $terrain_q = 'Very Low';
      $shadow_q = 'Very_Low'; $shadow_filt = 'Low'; $sun_res = '512';
      $vol_q = 'QUALITY_LOW'; $part_q = 'very low'; $def_phys = 'Low Quality';
      $refl_half = 'true'; $persist_dmg = 'false'; $corpse_lim = '12';
    } else {
      $dlss_mode = 'Maximum Performance'; $model_q = 'Medium Quality'; $terrain_q = 'Very Low';
      $shadow_q = 'Very_Low'; $shadow_filt = 'Low'; $sun_res = '512';
      $vol_q = 'QUALITY_LOW'; $part_q = 'very low'; $def_phys = 'Low Quality';
      $refl_half = 'true'; $persist_dmg = 'false'; $corpse_lim = '8';
    }
    if ($m_gb <= 12) {
      $dlss_mode = 'Maximum Performance'; $model_q = 'Medium Quality'; $terrain_q = 'Very Low';
      $shadow_q = 'Very_Low'; $shadow_filt = 'Low'; $sun_res = '512';
      $vol_q = 'QUALITY_LOW'; $part_q = 'very low'; $def_phys = 'Low Quality';
      $refl_half = 'true'; $persist_dmg = 'false'; $corpse_lim = '8';
    } elsif ($m_gb <= 20) {
      $vol_q = 'QUALITY_LOW'; $refl_half = 'true';
    }
    my $dlss_fg_on = ($native_dlss_fg_avail && ($ca_dlss_fg eq '1' || ($ca_dlss_fg eq 'auto' && $m_gb >= 16))) ? 'true' : 'false';
    my $workers = legacy_v7_compute_workers($pc, $ov_w);
    return {
      'DLSSPerfModeMP'                  => $dlss_mode,
      'DLSSSharpnessMP'                 => '0.800000',
      'DLSSFrameGeneration'             => $dlss_fg_on,
      'IntelXeLL@1'                     => 'true',
      'OfflineGameUpdaterUsage'         => 'efficient',
      'DofWeaponDisable'                => 'false',
      'DofWorldDisable'                 => 'false',
      'DepthOfFieldQuality'             => 'High',
      'WaterWaveWetness'                => 'true',
      'MarksEntsPlayerOnly'             => 'false',
      'BulletImpacts'                   => 'true',
      'TextureQuality'                  => $tex_q,
      'TextureFilter'                   => $tex_filter,
      'ModelQuality'                    => $model_q,
      'TerrainQuality'                  => $terrain_q,
      'WorldStreamingQuality'           => $world_stream,
      'STLodSkip'                       => $st_lod_skip,
      'DeferredPhysics'                 => $def_phys,
      'ShadowQuality'                   => $shadow_q,
      'ShadowFilteringQuality'          => $shadow_filt,
      'StaticSunshadowClipmapResolution'=> $sun_res,
      'ReflectionProbeHalfResolution'   => $refl_half,
      'ReflectionProbeRelighting'       => '2',
      'VolumetricQuality@0'             => $vol_q,
      'VolumetricQuality@1'             => $vol_q,
      'ShadingQuality'                  => 'Low',
      'WeatherGridVolumesQuality'       => 'Off',
      'SSRQuality@0'                    => 'Off',
      'SSRQuality@1'                    => 'Off',
      'AmbientLightingQuality'          => $ao_q,
      'ScreenSpaceShadowQuality'        => $sss_q,
      'ParticleQuality'                 => $part_q,
      'PersistentDamageLayer'           => $persist_dmg,
      'CorpseLimit'                     => $corpse_lim,
      'VideoMemoryScaleMP'              => $vram_scale,
      'RendererWorkerCount'             => $workers,
    };
  }

  sub legacy_v3_hardware_defaults {
    my ($m_gb, $g_tier, $g_score, $pc, $ov_w, $ov_vram) = @_;
    my ($tex_q, $vram_scale, $world_stream);
    if ($m_gb <= 12) {
      ($tex_q, $vram_scale, $world_stream) = ('2', '0.450000', 'Low');
    } elsif ($m_gb <= 16) {
      ($tex_q, $vram_scale, $world_stream) = ('1', '0.550000', 'High');
    } elsif ($m_gb <= 20) {
      ($tex_q, $vram_scale, $world_stream) = ('1', '0.550000', 'High');
    } elsif ($m_gb <= 28) {
      ($tex_q, $vram_scale, $world_stream) = ('0', '0.620000', 'High');
    } elsif ($m_gb <= 40) {
      ($tex_q, $vram_scale, $world_stream) = ('0', '0.680000', 'High');
    } elsif ($m_gb <= 56) {
      ($tex_q, $vram_scale, $world_stream) = ('0', '0.750000', 'High');
    } else {
      ($tex_q, $vram_scale, $world_stream) = ('0', '0.800000', 'High');
    }
    $vram_scale = $ov_vram if defined $ov_vram && $ov_vram ne '';

    my ($dlss_mode, $model_q, $terrain_q, $shadow_q, $shadow_filt, $sun_res,
        $vol_q, $part_q, $refl_half, $persist_dmg, $corpse_lim, $tex_filter);
    if ($g_tier >= 4) {
      $dlss_mode = 'Maximum Quality'; $model_q = 'High Quality'; $terrain_q = 'High';
      $shadow_q = 'High'; $shadow_filt = 'Medium'; $sun_res = '1024';
      $vol_q = 'QUALITY_HIGH'; $part_q = 'medium';
      $refl_half = 'false'; $persist_dmg = 'true'; $corpse_lim = '28'; $tex_filter = 'aniso 16x';
    } elsif ($g_tier == 3) {
      $dlss_mode = 'Maximum Quality'; $model_q = 'High Quality'; $terrain_q = 'High';
      $shadow_q = 'Medium'; $shadow_filt = 'Medium'; $sun_res = '1024';
      $vol_q = 'QUALITY_MEDIUM'; $part_q = 'medium';
      $refl_half = 'false'; $persist_dmg = 'true'; $corpse_lim = '28'; $tex_filter = 'aniso 16x';
    } elsif ($g_tier == 2) {
      $dlss_mode = 'Maximum Quality'; $model_q = 'High Quality'; $terrain_q = 'Medium';
      $shadow_q = 'Medium'; $shadow_filt = 'Low'; $sun_res = '1024';
      $vol_q = 'QUALITY_LOW'; $part_q = 'low';
      $refl_half = 'false'; $persist_dmg = 'true'; $corpse_lim = '20'; $tex_filter = 'aniso 16x';
    } elsif ($g_score >= 140) {
      $dlss_mode = 'Balanced'; $model_q = 'High Quality'; $terrain_q = 'Low';
      $shadow_q = 'Low'; $shadow_filt = 'Low'; $sun_res = '512';
      $vol_q = 'QUALITY_LOW'; $part_q = 'low';
      $refl_half = 'true'; $persist_dmg = 'false'; $corpse_lim = '12'; $tex_filter = 'aniso 16x';
    } else {
      $dlss_mode = 'Maximum Performance'; $model_q = 'Medium Quality'; $terrain_q = 'Very Low';
      $shadow_q = 'Very_Low'; $shadow_filt = 'Low'; $sun_res = '512';
      $vol_q = 'QUALITY_LOW'; $part_q = 'very low';
      $refl_half = 'true'; $persist_dmg = 'false'; $corpse_lim = '8'; $tex_filter = 'aniso 16x';
    }
    if ($m_gb <= 12) {
      $dlss_mode = 'Maximum Performance'; $model_q = 'Medium Quality'; $terrain_q = 'Very Low';
      $shadow_q = 'Very_Low'; $shadow_filt = 'Low'; $sun_res = '512';
      $vol_q = 'QUALITY_LOW'; $part_q = 'very low';
      $refl_half = 'true'; $persist_dmg = 'false'; $corpse_lim = '8'; $tex_filter = 'aniso 8x';
    } elsif ($m_gb <= 20) {
      $vol_q = 'QUALITY_LOW'; $refl_half = 'true';
    }
    my $dlss_fg_on = ($native_dlss_fg_avail && ($ca_dlss_fg eq '1' || ($ca_dlss_fg eq 'auto' && $g_tier >= 2 && $m_gb >= 24))) ? 'true' : 'false';
    my $workers = legacy_v7_compute_workers($pc, $ov_w);
    return {
      'DLSSPerfModeMP'                  => $dlss_mode,
      'DLSSSharpnessMP'                 => '0.800000',
      'DLSSFrameGeneration'             => $dlss_fg_on,
      'IntelXeLL@1'                     => 'true',
      'OfflineGameUpdaterUsage'         => 'efficient',
      'DofWeaponDisable'                => 'false',
      'DofWorldDisable'                 => 'false',
      'DepthOfFieldQuality'             => 'High',
      'WaterWaveWetness'                => 'true',
      'MarksEntsPlayerOnly'             => 'false',
      'BulletImpacts'                   => 'true',
      'TextureQuality'                  => $tex_q,
      'TextureFilter'                   => $tex_filter,
      'ModelQuality'                    => $model_q,
      'TerrainQuality'                  => $terrain_q,
      'WorldStreamingQuality'           => $world_stream,
      'STLodSkip'                       => '0',
      'DeferredPhysics'                 => 'Low Quality',
      'ShadowQuality'                   => $shadow_q,
      'ShadowFilteringQuality'          => $shadow_filt,
      'StaticSunshadowClipmapResolution'=> $sun_res,
      'ReflectionProbeHalfResolution'   => $refl_half,
      'ReflectionProbeRelighting'       => '1',
      'VolumetricQuality@0'             => $vol_q,
      'VolumetricQuality@1'             => $vol_q,
      'ShadingQuality'                  => 'Low',
      'WeatherGridVolumesQuality'       => 'Off',
      'SSRQuality@0'                    => 'Off',
      'SSRQuality@1'                    => 'Off',
      'AmbientLightingQuality'          => 'Off',
      'ScreenSpaceShadowQuality'        => 'Off',
      'ParticleQuality'                 => $part_q,
      'PersistentDamageLayer'           => $persist_dmg,
      'CorpseLimit'                     => $corpse_lim,
      'VideoMemoryScaleMP'              => $vram_scale,
      'RendererWorkerCount'             => $workers,
    };
  }

  sub legacy_v2_hardware_defaults {
    my ($m_gb, $g_tier, $pc) = @_;
    my ($tex_q, $vram_scale, $world_stream);
    if ($m_gb > 36) {
      ($tex_q, $vram_scale, $world_stream) = ('0', '0.720000', 'High');
    } elsif ($m_gb > 20) {
      ($tex_q, $vram_scale, $world_stream) = ('1', '0.600000', 'High');
    } elsif ($m_gb <= 12) {
      ($tex_q, $vram_scale, $world_stream) = ('2', '0.450000', 'Low');
    } else {
      ($tex_q, $vram_scale, $world_stream) = ('1', '0.550000', 'High');
    }

    my ($dlss_mode, $model_q, $terrain_q, $shadow_q, $shadow_filt, $vol_q, $ao_q, $part_q);
    if ($g_tier >= 3) {
      $dlss_mode = 'Maximum Quality'; $model_q = 'High Quality'; $terrain_q = 'High';
      $shadow_q = 'Medium'; $shadow_filt = 'Medium'; $vol_q = 'QUALITY_MEDIUM';
      $ao_q = 'Low'; $part_q = 'medium';
    } elsif ($g_tier == 2) {
      $dlss_mode = 'Balanced'; $model_q = 'High Quality'; $terrain_q = 'Medium';
      $shadow_q = 'Low'; $shadow_filt = 'Low'; $vol_q = 'QUALITY_LOW';
      $ao_q = 'Off'; $part_q = 'low';
    } else {
      $dlss_mode = 'Maximum Performance'; $model_q = 'Medium Quality'; $terrain_q = 'Very Low';
      $shadow_q = 'Very_Low'; $shadow_filt = 'Low'; $vol_q = 'QUALITY_LOW';
      $ao_q = 'Off'; $part_q = 'very low';
    }

    my $workers = ($pc >= 12) ? '8' : (($pc >= 8) ? '6' : '4');
    my $fg_def  = ($native_dlss_fg_avail && ($ca_dlss_fg eq '1' || ($ca_dlss_fg eq 'auto' && $g_tier >= 2))) ? 'true' : 'false';
    return {
      'DLSSPerfModeMP'                  => $dlss_mode,
      'DLSSSharpnessMP'                 => '0.800000',
      'DLSSFrameGeneration'             => $fg_def,
      'IntelXeLL@1'                     => 'true',
      'OfflineGameUpdaterUsage'         => 'efficient',
      'DofWeaponDisable'                => 'false',
      'DofWorldDisable'                 => 'false',
      'DepthOfFieldQuality'             => 'High',
      'WaterWaveWetness'                => 'true',
      'MarksEntsPlayerOnly'             => 'false',
      'BulletImpacts'                   => 'true',
      'TextureQuality'                  => $tex_q,
      'TextureFilter'                   => 'aniso 16x',
      'ModelQuality'                    => $model_q,
      'TerrainQuality'                  => $terrain_q,
      'WorldStreamingQuality'           => $world_stream,
      'STLodSkip'                       => '0',
      'DeferredPhysics'                 => 'Low Quality',
      'ShadowQuality'                   => $shadow_q,
      'ShadowFilteringQuality'          => $shadow_filt,
      'StaticSunshadowClipmapResolution'=> ($g_tier < 2 ? '512' : '1024'),
      'ReflectionProbeHalfResolution'   => ($g_tier < 2 ? 'true' : 'false'),
      'ReflectionProbeRelighting'       => '1',
      'VolumetricQuality@0'             => $vol_q,
      'VolumetricQuality@1'             => $vol_q,
      'ShadingQuality'                  => 'Low',
      'WeatherGridVolumesQuality'       => 'Off',
      'SSRQuality@0'                    => 'Off',
      'SSRQuality@1'                    => 'Off',
      'AmbientLightingQuality'          => $ao_q,
      'ScreenSpaceShadowQuality'        => 'Off',
      'ParticleQuality'                 => $part_q,
      'PersistentDamageLayer'           => ($g_tier < 2 ? 'false' : 'true'),
      'CorpseLimit'                     => ($g_tier < 2 ? '8' : '28'),
      'VideoMemoryScaleMP'              => $vram_scale,
      'RendererWorkerCount'             => $workers,
    };
  }

  my $prefix = abs_path($pfx);
  die "Cannot resolve prefix path: $pfx\n" unless defined $prefix && -d $prefix;

  sub under_prefix {
    my ($p) = @_;
    return 0 unless defined $p && !-l $p;
    my $r = abs_path($p);
    return defined $r && ($r eq $prefix || index($r, "$prefix/") == 0);
  }

  sub atomic_write {
    my ($path, $data) = @_;
    die "Refusing to write through symlink: $path\n" if -l $path;
    my $mode = 0600;
    if (-e $path) {
      my @st = stat($path);
      $mode = ($st[2] & 07777) if @st;
    }
    my $dir = dirname($path);
    my ($fh, $tmp) = tempfile('.mw4-cfg.XXXXXX', DIR => $dir, UNLINK => 0);
    eval {
      binmode($fh, ':raw');
      chmod $mode, $tmp;
      print {$fh} $data or die $!;
      close($fh) or die $!;
      rename($tmp, $path) or die $!;
    };
    if ($@) {
      my $err = $@;
      unlink($tmp) if defined $tmp && -e $tmp;
      die $err;
    }
  }

  sub read_small_text {
    my ($path) = @_;
    return '' unless -f $path && !-l $path;
    open(my $fh, '<:raw', $path) or return '';
    local $/;
    my $s = <$fh>;
    close($fh);
    return '' unless defined $s;
    $s =~ s/^\s+|\s+$//g;
    return $s;
  }

  sub validate_value {
    my ($val, $comment) = @_;
    return $val unless defined $comment && $comment ne '';
    if ($comment =~ /\/\/\s*one of\s+(.+?)\s*$/i) {
      my $list = $1;
      $list =~ s/^\[|\]$//g;
      my @allowed = grep { $_ ne '' } map { (my $t = $_) =~ s/^\s+|\s+$//g; $t } split /,/, $list;
      if (@allowed) {
        for my $a (@allowed) { return $a if $a eq $val; }
        my $lval = lc($val);
        for my $a (@allowed) { return $a if lc($a) eq $lval; }
        return undef;
      }
    } elsif ($comment =~ /\/\/\s*(-?\d+(?:\.\d+)?)\s+to\s+(-?\d+(?:\.\d+)?)\s*$/i) {
      my ($lo, $hi) = ($1 + 0, $2 + 0);
      return undef unless $val =~ /^-?\d+(?:\.\d+)?$/;
      my $nv = $val + 0;
      return undef if $nv < $lo || $nv > $hi;
    }
    return $val;
  }

  sub collect_player_dirs {
    my @dirs;
    my $users = "$prefix/drive_c/users";
    return @dirs unless under_prefix($users) && -d $users;
    opendir(my $udh, $users) or return @dirs;
    my @ulist = sort grep { $_ ne '.' && $_ ne '..' } readdir($udh);
    closedir($udh);
    for my $u (@ulist) {
      my $up = "$users/$u";
      next unless under_prefix($up) && -d $up;
      for my $rel ('AppData/Local/Activision/Call of Duty/players', 'Documents/Call of Duty/players') {
        my $cur = $up;
        my $ok = 1;
        for my $seg (split m{/}, $rel) {
          $cur .= "/$seg";
          if (-l $cur || !-d $cur) { $ok = 0; last; }
        }
        push @dirs, $cur if $ok && under_prefix($cur);
      }
    }
    return @dirs;
  }

  sub find_profile_dirs {
    my @pdirs;
    for my $pdir (collect_player_dirs()) {
      opendir(my $dh, $pdir) or next;
      my @entries = sort grep { $_ ne '.' && $_ ne '..' } readdir($dh);
      closedir($dh);
      for my $e (@entries) {
        my $sub = "$pdir/$e";
        push @pdirs, $sub if -d $sub && under_prefix($sub);
      }
    }
    return @pdirs;
  }

  sub find_config_files {
    my ($kind) = @_;
    my @files;
    for my $pdir (collect_player_dirs()) {
      opendir(my $dh, $pdir) or next;
      my @entries = sort grep { $_ ne '.' && $_ ne '..' } readdir($dh);
      closedir($dh);
      if ($kind eq 'gfx') {
        for my $e (@entries) {
          next unless $e =~ /^s\.1\.0\.cod26\.txt\d*$/;
          my $fp = "$pdir/$e";
          push @files, $fp if -f $fp && under_prefix($fp);
        }
      } else {
        for my $e (@entries) {
          my $sub = "$pdir/$e";
          next unless -d $sub && under_prefix($sub);
          opendir(my $sdh, $sub) or next;
          for my $f (sort readdir($sdh)) {
            next unless $f =~ /^g\.cod26\.1\.0\.l\.txt\d*$/;
            my $fp = "$sub/$f";
            push @files, $fp if -f $fp && under_prefix($fp);
          }
          closedir($sdh);
        }
      }
    }
    return @files;
  }

  my $cur_hw = hardware_defaults($mem_gb, $gpu_tier, $gpu_score, $pcores, $explicit_workers, $explicit_vram);
  my $hw_sig = sprintf('mw4-v9:M%d:%dg:%dg:s%d:t%d:%dp:w%s:v%s',
    $chip_gen, $mem_gb, $gpu_cores, $gpu_score, $gpu_tier, $pcores,
    $cur_hw->{RendererWorkerCount}, $cur_hw->{VideoMemoryScaleMP});
  my $profile_sig = sprintf('mw4-profile-v1:M%d:%dg:%dg:t%d:%dp',
    $chip_gen, $mem_gb, $gpu_cores, $gpu_tier, $pcores);

  my $preset_v9 = "$prefix/.sil-mw4-preset-v9";
  my $preset_v8 = "$prefix/.sil-mw4-preset-v8";
  my $preset_v7 = "$prefix/.sil-mw4-preset-v7";
  my $preset_v6 = "$prefix/.sil-mw4-preset-v6";
  my $preset_v5 = "$prefix/.sil-mw4-preset-v5";
  my $preset_v4 = "$prefix/.sil-mw4-preset-v4";
  my $preset_v3 = "$prefix/.sil-mw4-preset-v3";
  my $preset_v2 = "$prefix/.sil-mw4-preset-v2";
  my $preset_v1 = "$prefix/.sil-mw4-preset-v1";
  my $previous  = (-f $preset_v9 && !-l $preset_v9) ? $preset_v9
                : (-f $preset_v8 && !-l $preset_v8) ? $preset_v8
                : (-f $preset_v7 && !-l $preset_v7) ? $preset_v7
                : (-f $preset_v6 && !-l $preset_v6) ? $preset_v6
                : (-f $preset_v5 && !-l $preset_v5) ? $preset_v5
                : (-f $preset_v4 && !-l $preset_v4) ? $preset_v4
                : (-f $preset_v3 && !-l $preset_v3) ? $preset_v3
                : (-f $preset_v2 && !-l $preset_v2) ? $preset_v2
                : (-f $preset_v1 && !-l $preset_v1) ? $preset_v1
                : '';
  my $cur_sig = $previous ne '' ? read_small_text($previous) : '';
  my $apply_preset = ($perf_tune ne '0' && $cur_sig ne $hw_sig) ? 1 : 0;

  my $aa_pref = ($ca_mfx eq '1') ? 'DLSS' : 'SMAA';

  # Core always-enforced safety keys (run even when MW4_PERF_TUNE=0 or MW4_LIGHTING_GUARD=0).
  # ShaderQuality (default Low), SubdivisionLevel (1/2/3 by tier), and Tessellation live in one-time
  # hardware_defaults/preset_list (with explicit MW4_SHADER_QUALITY=default|medium|low override).
  my @always_core = (
    ['DxrMode@0',                'Off'],
    ['DxrMode@1',                'Off'],
    ['DisableHWChangeDetection', 'true'],
    ['DynamicSceneResolution',   'false'],
    ['VRS',                      'false'],
    ['HDR',                      'Off'],
    ['WindowsSonicEnable',       'false'],
    ['AudioWantedChannelsNumber','2'],
  );

  # Stability, UMA, and reset guards (always_kv when MW4_LIGHTING_GUARD!=0; initial preset when 0).
  # ShaderQuality, SubdivisionLevel, Tessellation, ShadingQuality, WeatherGridVolumesQuality,
  # SSRQuality@0/@1, WaterCausticsMode, and DofEnable live in one-time @preset_list/hardware_defaults
  # so tier defaults and user in-game tweaks persist.
  my @lighting_guards = (
    ['GPUUploadHeaps',            'false'],
    ['DxrDenoiser',               'Default'],
    ['DLSSModelUI',               'CNN'],
    ['RecommendedSet',            'true'],
  );

  my %always_kv = map { $_->[0] => $_->[1] } @always_core;
  if ($lighting_guard ne '0') {
    for my $pair (@lighting_guards) {
      $always_kv{$pair->[0]} = $pair->[1];
    }
  }
  if ($reflection_stages =~ /^[1-4]$/) {
    $always_kv{'ReflectionProbeRelighting'} = $reflection_stages;
  }
  if ($explicit_upscaling ne '' && $ca_mfx ne '0') {
    $always_kv{'DLSSPerfModeMP'} = $explicit_upscaling;
  }
  if ($explicit_tex_q ne '') {
    $always_kv{'TextureQuality'} = $explicit_tex_q;
  }
  if ($explicit_shader_q ne '') {
    $always_kv{'ShaderQuality'} = $explicit_shader_q;
  }

  my @preset_list = (
    ['Resolution',                       "${cfg_w}x${cfg_h}"],
    ['WindowWidth',                      "$cfg_w"],
    ['WindowHeight',                     "$cfg_h"],
    ['WindowMaximized',                  'false'],
    ['ResolutionMultiplier',             '100'],
    ['DisplayMode',                      'Fullscreen borderless window'],
    ['PreferredDisplayMode',             'Fullscreen borderless window'],
    ['VSync',                            'disabled'],
    ['VSyncInMenu',                      'disabled'],
    ['AATechniquePreferredMP',           $aa_pref],
    ['DLSSModeMP@0',                     'DLSS'],
    ['DLSSModeMP@1',                     'DLSS'],
    ['DLSSSharpnessMP',                  $cur_hw->{DLSSSharpnessMP}],
    ['DLSSModelUI',                      'CNN'],
    ['DLSSFrameGeneration',              $cur_hw->{DLSSFrameGeneration}],
    ['DLSSFrameGenerationmulti@0',       '1'],
    ['DLSSFrameGenerationmulti@1',       '1'],
    ['DLSSFrameGenerationmultiType',     'Fixed'],
    ['FSRFrameInterpolation',            'false'],
    ['IntelXeFG',                        'false'],
    ['NvidiaReflex',                     'Enabled + boost'],
    ['IntelXeLL@1',                      'false'],
    ['OfflineGameUpdaterUsage',          'minimum'],
    ['CapFps',                           'true'],
    ['MaxFpsInMenu',                     '60'],
    ['MaxFpsOutOfFocus',                 '5'],
    ['SustainabilityMenuSceneResolution','full'],
    ['SustainabilityReduceQualityIdle@0',$cur_hw->{'SustainabilityReduceQualityIdle@0'}],
    ['SustainabilityReduceQualityIdle@1',$cur_hw->{'SustainabilityReduceQualityIdle@1'}],
    ['ShaderQuality',                    $cur_hw->{ShaderQuality}],
    ['ShadingQuality',                   $cur_hw->{ShadingQuality}],
    ['Tessellation',                     $cur_hw->{Tessellation}],
    ['SSRQuality@0',                     $cur_hw->{'SSRQuality@0'}],
    ['SSRQuality@1',                     $cur_hw->{'SSRQuality@1'}],
    ['ScreenSpaceShadowQuality',         $cur_hw->{ScreenSpaceShadowQuality}],
    ['AmbientLightingQuality',           $cur_hw->{AmbientLightingQuality}],
    ['ReflectionProbeRelighting',        $cur_hw->{ReflectionProbeRelighting}],
    ['DeferredPhysics',                  $cur_hw->{DeferredPhysics}],
    ['STLodSkip',                        $cur_hw->{STLodSkip}],
    ['WeatherGridVolumesQuality',        $cur_hw->{WeatherGridVolumesQuality}],
    ['WaterCausticsMode',                'Off'],
    ['WaterWaveWetness',                 $cur_hw->{WaterWaveWetness}],
    ['MarksEntsPlayerOnly',              $cur_hw->{MarksEntsPlayerOnly}],
    ['BulletImpacts',                    $cur_hw->{BulletImpacts}],
    ['EnableVelocityBasedBlur',          'false'],
    ['MotionBlur',                       'Off'],
    ['WeaponMotionBlur',                 'false'],
    ['DofEnable',                        $cur_hw->{DofEnable}],
    ['DofWeaponDisable',                 $cur_hw->{DofWeaponDisable}],
    ['DofWorldDisable',                  $cur_hw->{DofWorldDisable}],
    ['DepthOfFieldQuality',              'Low'],
    ['SubdivisionLevel',                 $cur_hw->{SubdivisionLevel}],
    ['DxrDenoiser',                      'Default'],
    ['BloodLimit',                       'true'],
    ['ShowBrass',                        'false'],
    ['GPUUploadHeaps',                   'false'],
    ['RecommendedSet',                   'true'],
    ['SkipIntro@1',                      'true'],
  );
  my %preset_kv = map { $_->[0] => $_->[1] } @preset_list;

  # Exact sp26-cod.exe Pass-1 verified @slot;hash1;hash2 pre-seed schema
  my @preseed_schema = (
    ['ShaderQuality',                    'ShaderQuality@0;19450;7764'],
    ['ShadingQuality',                   'ShadingQuality@0;14472;11445'],
    ['Tessellation',                     'Tessellation@0;27349;11445'],
    ['DxrMode@0',                        'DxrMode@0;37334;7764'],
    ['DxrMode@1',                        'DxrMode@1;8707;7764'],
    ['DisableHWChangeDetection',         'DisableHWChangeDetection@0;57752;48403'],
    ['DynamicSceneResolution',           'DynamicSceneResolution@0;57752;48403'],
    ['VRS',                              'VRS@0;57752;20945'],
    ['HDR',                              'HDR@0;3781;43096'],
    ['WindowsSonicEnable',               'WindowsSonicEnable@0;57752;48403'],
    ['AudioWantedChannelsNumber',        'AudioWantedChannelsNumber@0;59395;43096'],
    ['SSRQuality@0',                     'SSRQuality@0;63075;11445'],
    ['SSRQuality@1',                     'SSRQuality@1;63075;43096'],
    ['ScreenSpaceShadowQuality',         'ScreenSpaceShadowQuality@0;42742;43096'],
    ['AmbientLightingQuality',           'AmbientLightingQuality@0;20439;58629'],
    ['GPUUploadHeaps',                   'GPUUploadHeaps@0;57752;20945'],
    ['DofEnable',                        'DofEnable@0;29449;43096'],
    ['DofWeaponDisable',                 'DofWeaponDisable@0;57752;48403'],
    ['DofWorldDisable',                  'DofWorldDisable@0;57752;48403'],
    ['DepthOfFieldQuality',              'DepthOfFieldQuality@0;11629;11445'],
    ['SubdivisionLevel',                 'SubdivisionLevel@0;36080;58629'],
    ['WeatherGridVolumesQuality',        'WeatherGridVolumesQuality@0;38459;58629'],
    ['WaterCausticsMode',                'WaterCausticsMode@0;41499;11445'],
    ['WaterWaveWetness',                 'WaterWaveWetness@0;57752;20945'],
    ['DxrDenoiser',                      'DxrDenoiser@0;6377;7764'],
    ['DLSSModelUI',                      'DLSSModelUI@0;51058;48403'],
    ['RecommendedSet',                   'RecommendedSet@0;57752;48403'],
    ['Resolution',                       'Resolution@0;56178;35888'],
    ['WindowWidth',                      'WindowWidth@0;64387;12850'],
    ['WindowHeight',                     'WindowHeight@0;64387;17138'],
    ['WindowMaximized',                  'WindowMaximized@0;57752;48403'],
    ['ResolutionMultiplier',             'ResolutionMultiplier@0;64786;30730'],
    ['DisplayMode',                      'DisplayMode@0;22564;43096'],
    ['PreferredDisplayMode',             'PreferredDisplayMode@0;15994;11445'],
    ['VSync',                            'VSync@0;55075;7764'],
    ['VSyncInMenu',                      'VSyncInMenu@0;55075;11445'],
    ['AATechniquePreferredMP',           'AATechniquePreferredMP@0;47961;48403'],
    ['DLSSModeMP@0',                     'DLSSModeMP@0;21065;20945'],
    ['DLSSModeMP@1',                     'DLSSModeMP@1;51430;20945'],
    ['DLSSPerfModeMP',                   'DLSSPerfModeMP@0;27441;8284'],
    ['DLSSSharpnessMP',                  'DLSSSharpnessMP@0;14317;40397'],
    ['DLSSFrameGeneration',              'DLSSFrameGeneration@0;57752;48403'],
    ['DLSSFrameGenerationmulti@0',       'DLSSFrameGenerationmulti@0;61843;11445'],
    ['DLSSFrameGenerationmulti@1',       'DLSSFrameGenerationmulti@1;21286;11445'],
    ['DLSSFrameGenerationmultiType',     'DLSSFrameGenerationmultiType@0;23977;20945'],
    ['FSRFrameInterpolation',            'FSRFrameInterpolation@0;57752;48403'],
    ['IntelXeFG',                        'IntelXeFG@0;57752;48403'],
    ['NvidiaReflex',                     'NvidiaReflex@0;33761;11445'],
    ['IntelXeLL@1',                      'IntelXeLL@1;57752;20945'],
    ['OfflineGameUpdaterUsage',          'OfflineGameUpdaterUsage@0;40218;11445'],
    ['CapFps',                           'CapFps@0;57752;20945'],
    ['MaxFpsInMenu',                     'MaxFpsInMenu@0;13305;27917'],
    ['MaxFpsOutOfFocus',                 'MaxFpsOutOfFocus@0;35936;15032'],
    ['SustainabilityMenuSceneResolution','SustainabilityMenuSceneResolution@0;16519;11445'],
    ['SustainabilityReduceQualityIdle@0','SustainabilityReduceQualityIdle@0;44449;11445'],
    ['SustainabilityReduceQualityIdle@1','SustainabilityReduceQualityIdle@1;51018;9045'],
    ['TextureQuality',                   'TextureQuality@0;61129;7764'],
    ['TextureFilter',                    'TextureFilter@0;63279;8284'],
    ['ModelQuality',                     'ModelQuality@0;15002;43096'],
    ['TerrainQuality',                   'TerrainQuality@0;36295;58629'],
    ['WorldStreamingQuality',            'WorldStreamingQuality@0;6770;11445'],
    ['STLodSkip',                        'STLodSkip@0;52787;7764'],
    ['DeferredPhysics',                  'DeferredPhysics@0;6619;43096'],
    ['ShadowQuality',                    'ShadowQuality@0;3981;58629'],
    ['ShadowFilteringQuality',           'ShadowFilteringQuality@0;43900;43096'],
    ['StaticSunshadowClipmapResolution', 'StaticSunshadowClipmapResolution@0;21851;46253'],
    ['ReflectionProbeHalfResolution',    'ReflectionProbeHalfResolution@0;57752;48403'],
    ['ReflectionProbeRelighting',        'ReflectionProbeRelighting@0;42543;9045'],
    ['VolumetricQuality@0',              'VolumetricQuality@0;4276;43096'],
    ['VolumetricQuality@1',              'VolumetricQuality@1;4276;58629'],
    ['ParticleQuality',                  'ParticleQuality@0;60198;58629'],
    ['PersistentDamageLayer',            'PersistentDamageLayer@0;57752;20945'],
    ['CorpseLimit',                      'CorpseLimit@0;18638;7094'],
    ['VideoMemoryScaleMP',               'VideoMemoryScaleMP@0;59710;7707'],
    ['RendererWorkerCount',              'RendererWorkerCount@0;51989;59387'],
    ['EnableVelocityBasedBlur',          'EnableVelocityBasedBlur@0;57752;20945'],
    ['MotionBlur',                       'MotionBlur@0;37391;43096'],
    ['WeaponMotionBlur',                 'WeaponMotionBlur@0;57752;20945'],
    ['BloodLimit',                       'BloodLimit@0;57752;48403'],
    ['ShowBrass',                        'ShowBrass@0;57752;20945'],
    ['BulletImpacts',                    'BulletImpacts@0;57752;20945'],
    ['MarksEntsPlayerOnly',              'MarksEntsPlayerOnly@0;57752;48403'],
    ['SkipIntro@1',                      'SkipIntro@1;17649;20945'],
  );

  my $thermal_stamp = "$prefix/.sil-mw4-thermal-v1";
  my %thermal_done;
  if (-f $thermal_stamp && !-l $thermal_stamp) {
    for my $tok (split /\s+/, read_small_text($thermal_stamp)) {
      $thermal_done{$tok} = 1 if $tok ne '';
    }
  }
  my %orig_thermal_done = %thermal_done;

  my $res_stamp = "$prefix/.sil-mw4-res-v1";
  my $mfx_fallback = "$prefix/.sil-mw4-mfx-fallback";
  my @existing_gfx = find_config_files('gfx');

  # Pre-seed Launch-1 s.1.0.cod26.txt ONLY when no s.1.0.cod26.txt* exists yet.
  if (!@existing_gfx) {
    my $users = "$prefix/drive_c/users";
    if (under_prefix($users) && -d $users) {
      my $active_user = '';
      if (opendir(my $udh, $users)) {
        for my $u (sort grep { $_ ne '.' && $_ ne '..' } readdir($udh)) {
          next if $u eq 'Public' || $u eq 'Default' || $u eq 'All Users' || $u eq 'Default User';
          my $up = "$users/$u";
          if (under_prefix($up) && -d $up) {
            $active_user = $u;
            last;
          }
        }
        closedir($udh);
      }
      if ($active_user ne '') {
        my $cur = "$users/$active_user";
        my $path_safe = 1;
        for my $seg ('AppData', 'Local', 'Activision', 'Call of Duty', 'players') {
          $cur .= "/$seg";
          if (-l $cur) { $path_safe = 0; last; }
          if (!-d $cur) {
            make_path($cur) or do { $path_safe = 0; last; };
          }
        }
        my $target = "$cur/s.1.0.cod26.txt";
        if ($path_safe && under_prefix($cur) && !-e $target && !-l $target) {
          my %seed;
          if ($perf_tune ne '0') {
            %seed = (%preset_kv, %$cur_hw, %always_kv);
            if ($ca_mfx eq '0') {
              $seed{'AATechniquePreferredMP'} = 'SMAA';
            }
            if (!$native_dlss_fg_avail || $ca_dlss_fg eq '0') {
              $seed{'DLSSFrameGeneration'} = 'false';
            } elsif ($ca_dlss_fg eq '1') {
              $seed{'DLSSFrameGeneration'} = 'true';
              $seed{'DLSSFrameGenerationmulti@0'} = '1';
              $seed{'DLSSFrameGenerationmulti@1'} = '1';
              $seed{'DLSSFrameGenerationmultiType'} = 'Fixed';
              $seed{'FSRFrameInterpolation'} = 'false';
              $seed{'IntelXeFG'} = 'false';
            }
            if ($mem_gb <= 12 && ($seed{'VideoMemoryScaleMP'} + 0) > 0.55 + 1e-6) {
              $seed{'VideoMemoryScaleMP'} = '0.550000';
            } elsif ($mem_gb <= 16 && ($seed{'VideoMemoryScaleMP'} + 0) > 0.65 + 1e-6) {
              $seed{'VideoMemoryScaleMP'} = '0.650000';
            } elsif ($mem_gb <= 20 && ($seed{'VideoMemoryScaleMP'} + 0) > 0.68 + 1e-6) {
              $seed{'VideoMemoryScaleMP'} = '0.680000';
            }
          } else {
            %seed = %always_kv;
            $seed{'AATechniquePreferredMP'} = 'SMAA' if $ca_mfx eq '0';
            if (!$native_dlss_fg_avail || $ca_dlss_fg eq '0') {
              $seed{'DLSSFrameGeneration'} = 'false';
            } elsif ($ca_dlss_fg eq '1') {
              $seed{'DLSSFrameGeneration'} = 'true';
              $seed{'DLSSFrameGenerationmulti@0'} = '1';
              $seed{'DLSSFrameGenerationmulti@1'} = '1';
              $seed{'DLSSFrameGenerationmultiType'} = 'Fixed';
              $seed{'FSRFrameInterpolation'} = 'false';
              $seed{'IntelXeFG'} = 'false';
            }
          }
          my $body = "1\n\n";
          for my $entry (@preseed_schema) {
            my ($k, $tok) = @$entry;
            next unless exists $seed{$k};
            $body .= "$tok = $seed{$k}\n";
          }
          atomic_write($target, $body);
          if ($perf_tune ne '0') {
            atomic_write($preset_v9, "$hw_sig\n");
            $thermal_done{gfx} = 1;
            if ($explicit_res ne '') {
              atomic_write($res_stamp, "$res_stamp_val\n");
            }
          }
          @existing_gfx = ($target);
          $apply_preset = 0;
        }
      }
    }
  }

  # Read existing graphics state for round-trip MetalFX fallback & active FG checks.
  my $existing_aa = '';
  my $existing_fg_true = 0;
  for my $fp (@existing_gfx) {
    open(my $fh, '<:raw', $fp) or next;
    local $/;
    my $raw = <$fh>;
    close($fh);
    next unless defined $raw;
    if ($existing_aa eq '' && $raw =~ /^(?:\xEF\xBB\xBF)?[ \t]*AATechniquePreferredMP\@0(?:;[^=\r\n]*)?[ \t]*=[ \t]*((?:(?!\/\/)[^\r\n])*?)(?=[ \t]*(?:\/\/[^\r\n]*)?\r?$)/m) {
      $existing_aa = $1;
    }
    if ($raw =~ /^(?:\xEF\xBB\xBF)?[ \t]*DLSSFrameGeneration\@0(?:;[^=\r\n]*)?[ \t]*=[ \t]*true(?=[ \t]*(?:\/\/[^\r\n]*)?\r?$)/mi) {
      $existing_fg_true = 1;
    }
  }

  # MetalFX off -> on round-trip restoration (.sil-mw4-mfx-fallback).
  my (%old_defaults, %new_defaults, %initial);
  if ($ca_mfx eq '0') {
    if ($existing_aa eq 'DLSS' && !-e $mfx_fallback && !-l $mfx_fallback) {
      atomic_write($mfx_fallback, "DLSS\n");
    }
    $always_kv{'AATechniquePreferredMP'} = 'SMAA';
  } elsif (-f $mfx_fallback && !-l $mfx_fallback) {
    my $saved_aa = read_small_text($mfx_fallback);
    if ($saved_aa eq 'DLSS') {
      $old_defaults{'AATechniquePreferredMP'} = 'SMAA';
      $new_defaults{'AATechniquePreferredMP'} = 'DLSS';
    }
    unlink($mfx_fallback);
  }

  # Frame Generation guards (lock multi-FG to 1 / Fixed whenever FG is active).
  if (!$native_dlss_fg_avail || $ca_dlss_fg eq '0') {
    $always_kv{'DLSSFrameGeneration'} = 'false';
  } elsif ($ca_dlss_fg eq '1') {
    $always_kv{'DLSSFrameGeneration'} = 'true';
    $always_kv{'DLSSFrameGenerationmulti@0'} = '1';
    $always_kv{'DLSSFrameGenerationmulti@1'} = '1';
    $always_kv{'DLSSFrameGenerationmultiType'} = 'Fixed';
    $always_kv{'FSRFrameInterpolation'} = 'false';
    $always_kv{'IntelXeFG'} = 'false';
  } elsif ($cur_hw->{DLSSFrameGeneration} eq 'true' || $existing_fg_true) {
    $always_kv{'DLSSFrameGenerationmulti@0'} = '1';
    $always_kv{'DLSSFrameGenerationmulti@1'} = '1';
    $always_kv{'DLSSFrameGenerationmultiType'} = 'Fixed';
  }

  my $initial_snap = "$prefix/.sil-mw4-initial-v1.json";
  my $snap_data = {};
  if (-f $initial_snap && !-l $initial_snap) {
    open(my $sfh, '<:raw', $initial_snap);
    if ($sfh) {
      local $/;
      my $sraw = <$sfh>;
      close($sfh);
      my $dec = eval { decode_json($sraw) };
      $snap_data = $dec if ref($dec) eq 'HASH';
    }
  }

  if ($apply_preset) {
    if ($previous eq '') {
      my %first_preset = (%preset_kv, %$cur_hw);
      my $snap_gfx = (ref($snap_data->{graphics}) eq 'HASH') ? $snap_data->{graphics} : undef;
      if ($snap_gfx && %$snap_gfx) {
        for my $k (keys %first_preset) {
          if (exists $snap_gfx->{$k}) {
            $old_defaults{$k} = $snap_gfx->{$k};
            $new_defaults{$k} = $first_preset{$k};
          }
        }
      } else {
        %initial = %first_preset;
      }
    } elsif ($cur_sig =~ /^mw4-v9:M\d+:(\d+)g:(\d+)g:s(\d+):t(\d+):(\d+)p:w(\d+):v([0-9.]+)$/) {
      my $old_hw = hardware_defaults(int($1), int($4), int($3), int($5), $6, $7);
      for my $k (keys %$cur_hw) {
        $old_defaults{$k} = $old_hw->{$k} if exists $old_hw->{$k} && !exists $old_defaults{$k};
        $new_defaults{$k} = $cur_hw->{$k} if !exists $new_defaults{$k};
      }
    } elsif ($cur_sig =~ /^mw4-v8:M\d+:(\d+)g:(\d+)g:s(\d+):t(\d+):(\d+)p:w(\d+):v([0-9.]+)$/) {
      my $old_hw = apply_v9_legacy_repairs(legacy_v8_hardware_defaults(int($1), int($4), int($3), int($5), $6, $7), $cur_hw);
      for my $k (keys %$cur_hw) {
        $old_defaults{$k} = $old_hw->{$k} if exists $old_hw->{$k} && !exists $old_defaults{$k};
        $new_defaults{$k} = $cur_hw->{$k} if !exists $new_defaults{$k};
      }
    } elsif ($cur_sig =~ /^mw4-v7:M\d+:(\d+)g:(\d+)g:s(\d+):t(\d+):(\d+)p:w(\d+):v([0-9.]+)$/) {
      my $old_hw = apply_v9_legacy_repairs(legacy_v7_hardware_defaults(int($1), int($4), int($3), int($5), $6, $7), $cur_hw);
      for my $k (keys %$cur_hw) {
        $old_defaults{$k} = $old_hw->{$k} if exists $old_hw->{$k} && !exists $old_defaults{$k};
        $new_defaults{$k} = $cur_hw->{$k} if !exists $new_defaults{$k};
      }
    } elsif ($cur_sig =~ /^mw4-v6:M\d+:(\d+)g:(\d+)g:s(\d+):t(\d+):(\d+)p:w(\d+):v([0-9.]+)$/) {
      my $old_hw = apply_v9_legacy_repairs(legacy_v6_hardware_defaults(int($1), int($4), int($3), int($5), $6, $7), $cur_hw);
      for my $k (keys %$cur_hw) {
        $old_defaults{$k} = $old_hw->{$k} if exists $old_hw->{$k} && !exists $old_defaults{$k};
        $new_defaults{$k} = $cur_hw->{$k} if !exists $new_defaults{$k};
      }
    } elsif ($cur_sig =~ /^mw4-v5:M\d+:(\d+)g:(\d+)g:s(\d+):t(\d+):(\d+)p:w(\d+):v([0-9.]+)$/) {
      my $old_hw = apply_v9_legacy_repairs(legacy_v6_hardware_defaults(int($1), int($4), int($3), int($5), $6, $7), $cur_hw);
      $old_hw->{'DLSSSharpnessMP'} = '0.800000';
      for my $k (keys %$cur_hw) {
        $old_defaults{$k} = $old_hw->{$k} if exists $old_hw->{$k} && !exists $old_defaults{$k};
        $new_defaults{$k} = $cur_hw->{$k} if !exists $new_defaults{$k};
      }
    } elsif ($cur_sig =~ /^mw4-v4:M\d+:(\d+)g:(\d+)g:s(\d+):t(\d+):(\d+)p:w(\d+):v([0-9.]+)$/) {
      my $old_hw = apply_v9_legacy_repairs(legacy_v4_hardware_defaults(int($1), int($4), int($3), int($5), $6, $7), $cur_hw);
      for my $k (keys %$cur_hw) {
        $old_defaults{$k} = $old_hw->{$k} if exists $old_hw->{$k} && !exists $old_defaults{$k};
        $new_defaults{$k} = $cur_hw->{$k} if !exists $new_defaults{$k};
      }
    } elsif ($cur_sig =~ /^mw4-v3:M\d+:(\d+)g:(\d+)g:s(\d+):t(\d+):(\d+)p:w(\d+):v([0-9.]+)$/) {
      my $old_hw = apply_v9_legacy_repairs(legacy_v3_hardware_defaults(int($1), int($4), int($3), int($5), $6, $7), $cur_hw);
      for my $k (keys %$cur_hw) {
        $old_defaults{$k} = $old_hw->{$k} if exists $old_hw->{$k} && !exists $old_defaults{$k};
        $new_defaults{$k} = $cur_hw->{$k} if !exists $new_defaults{$k};
      }
    } elsif ($cur_sig =~ /^mw4-v[12]:M\d+:(\d+)g:\d+g:t(\d+):(\d+)p$/) {
      my $old_hw = apply_v9_legacy_repairs(legacy_v2_hardware_defaults(int($1), int($2), int($3)), $cur_hw);
      for my $k (keys %$cur_hw) {
        $old_defaults{$k} = $old_hw->{$k} if exists $old_hw->{$k} && !exists $old_defaults{$k};
        $new_defaults{$k} = $cur_hw->{$k} if !exists $new_defaults{$k};
      }
    }
  }

  # One-time non-destructive HD Texture Quality repair when High-Res Textures is enabled
  # with MW4_TEXTURE_QUALITY=auto on >=16 GB Macs: lifts stale TextureQuality=2|3,
  # WorldStreamingQuality=Low, and TextureFilter=aniso 4x/8x to the hardware target so
  # streamed high-res textures render at full resolution (never overwrites subsequent edits).
  my $hd_tex_repair_stamp = "$prefix/.sil-mw4-hd-tex-repair-v1";
  my $do_hd_tex_repair = 0;
  if ($hd_mode ne 'off' && $explicit_tex_q eq '' && $mem_gb >= 16 && $perf_tune ne '0' &&
      @existing_gfx && !-e $hd_tex_repair_stamp && !-l $hd_tex_repair_stamp) {
    $do_hd_tex_repair = 1;
    my @repair_rules = (
      ['TextureQuality',        ['2', '3'],               $cur_hw->{TextureQuality}],
      ['WorldStreamingQuality', ['Low'],                  'High'],
      ['TextureFilter',         ['aniso 4x', 'aniso 8x'], 'aniso 16x'],
    );
    for my $rr (@repair_rules) {
      my ($rk, $rold_arr, $rnew) = @$rr;
      my @merged = @$rold_arr;
      if (exists $old_defaults{$rk}) {
        my $ex = $old_defaults{$rk};
        push @merged, (ref($ex) eq 'ARRAY' ? @$ex : $ex);
      }
      my %seen;
      $old_defaults{$rk} = [ grep { !$seen{$_}++ } @merged ];
      $new_defaults{$rk} = $rnew;
    }
  }

  # Explicit MW4_RES change sync (only updates when user explicitly changes MW4_RES,
  # or re-syncs back to planned Automatic size when reverting from explicit MW4_RES to Automatic).
  my %res_sync;
  my $res_reverted = 0;
  if ($perf_tune ne '0') {
    if ($explicit_res ne '') {
      my $prev_res = read_small_text($res_stamp);
      if ($prev_res ne $res_stamp_val) {
        my ($rw, $rh) = split /x/, $explicit_res;
        %res_sync = (
          'Resolution'      => $explicit_res,
          'WindowWidth'     => $rw,
          'WindowHeight'    => $rh,
          'WindowMaximized' => 'false',
        );
      }
    } elsif (-f $res_stamp && !-l $res_stamp) {
      $res_reverted = 1;
      if ($cfg_w > 0 && $cfg_h > 0) {
        %res_sync = (
          'Resolution'      => "${cfg_w}x${cfg_h}",
          'WindowWidth'     => "$cfg_w",
          'WindowHeight'    => "$cfg_h",
          'WindowMaximized' => 'false',
        );
      }
    }
  }

  # One-time non-destructive thermal upgrade on existing prefixes (never touches MaxFpsInGame).
  if ($perf_tune ne '0' && !$thermal_done{gfx} && !%initial) {
    for my $t (['CapFps', 'false', 'true'], ['MaxFpsInMenu', '120', '60'], ['MaxFpsOutOfFocus', '30', '5']) {
      my ($tk, $told, $tnew) = @$t;
      if (!exists $old_defaults{$tk}) {
        $old_defaults{$tk} = $told;
        $new_defaults{$tk} = $tnew;
      }
    }
  }

  sub update_files {
    my ($files_ref, $values_ref, $migrate, $old_ref, $new_ref, $vram_cap) = @_;
    my $vram_cap_num = defined $vram_cap ? ($vram_cap + 0) : undef;
    my $found = 0;
    for my $fp (@$files_ref) {
      next unless -f $fp && under_prefix($fp);
      open(my $fh, '<:raw', $fp) or next;
      local $/;
      my $orig = <$fh>;
      close($fh);
      next unless defined $orig;
      my $updated = $orig;
      $updated =~ s{^((?:\xEF\xBB\xBF)?[ \t]*(\w+)\@(\d+)(?:;[^=\r\n]*)?[ \t]*=[ \t]*)((?:(?!\/\/)[^\r\n])*?)([ \t]*(?:\/\/[^\r\n]*)?)(\r?)$}{
        my ($head, $name, $slot, $cur, $tail, $cr) = ($1, $2, $3, $4, $5, $6);
        my $key = "$name\@$slot";
        if (!exists $values_ref->{$key} && !exists $old_ref->{$key}) {
          $key = $name;
        }
        my $rep = undef;
        if (exists $values_ref->{$key}) {
          $found = 1;
          $rep = validate_value($values_ref->{$key}, $tail);
        } elsif ($migrate && exists $old_ref->{$key}) {
          $found = 1;
          my $old_v = $old_ref->{$key};
          my $matches_old = (ref($old_v) eq 'ARRAY')
            ? (scalar(grep { $_ eq $cur } @$old_v) > 0)
            : ($old_v eq $cur);
          if ($matches_old && exists $new_ref->{$key}) {
            $rep = validate_value($new_ref->{$key}, $tail);
          }
        }
        if (defined $vram_cap_num && ($name eq 'VideoMemoryScaleMP' || $name eq 'VideoMemoryScale')) {
          $found = 1;
          my $check = defined $rep ? $rep : $cur;
          (my $trimmed = $check) =~ s/^\s+|\s+$//g;
          if ($trimmed =~ /^-?\d+(?:\.\d+)?$/ && ($trimmed + 0) > $vram_cap_num + 1e-6) {
            $rep = validate_value($vram_cap, $tail);
          }
        }
        defined $rep ? ($head . $rep . $tail . $cr) : ($head . $cur . $tail . $cr);
      }mge;
      if ($updated ne $orig) {
        atomic_write($fp, $updated);
      }
    }
    return $found;
  }

  my $low_mem_vram_cap = undef;
  if ($perf_tune ne '0') {
    if ($mem_gb <= 12) {
      $low_mem_vram_cap = '0.550000';
    } elsif ($mem_gb <= 16) {
      $low_mem_vram_cap = '0.650000';
    } elsif ($mem_gb <= 20) {
      $low_mem_vram_cap = '0.680000';
    }
  }

  my %graphics = (%initial, %res_sync, %always_kv);
  my $found_gfx = update_files(\@existing_gfx, \%graphics, 1, \%old_defaults, \%new_defaults, $low_mem_vram_cap);
  if ($found_gfx && $apply_preset) {
    atomic_write($preset_v9, "$hw_sig\n");
  }
  if ($found_gfx && $do_hd_tex_repair) {
    atomic_write($hd_tex_repair_stamp, "1\n");
  }
  if ($found_gfx && $perf_tune ne '0') {
    $thermal_done{gfx} = 1;
    if (%res_sync && $explicit_res ne '') {
      atomic_write($res_stamp, "$res_stamp_val\n");
    }
  }
  if ($res_reverted && -f $res_stamp && !-l $res_stamp) {
    unlink($res_stamp);
  }

  # Tune */g.cod26.1.0.l.txt* (audio, HTTP texture streaming, and MW4_AIM_INPUT).
  my $http_stream_mb = compute_http_stream_mb($mem_gb);
  my %profile_preset_kv = (
    'AudioMixPreset'        => 'headphones',
    'ImmerseSpatialAudio'   => 'false',
    'ThxLssEnabled'         => 'false',
    'MonoSound'             => 'false',
    'EffectsVolume'         => '1.000000',
    'VoiceVolume'           => '1.000000',
    'Volume'                => '1.000000',
    'HTTPStreamUsageLimit'  => ($hd_mode ne 'off') ? 'false' : 'true',
    'HTTPStreamLimitMBytes' => ($hd_mode ne 'off') ? $hd_stream_mb : $http_stream_mb,
  );

  my %g_always = (
    'WindowsSonicEnable'        => 'false',
    'AudioWantedChannelsNumber' => '2',
  );
  if ($hd_mode ne 'off') {
    $g_always{'HTTPStreamUsageLimit'}  = 'false';
    $g_always{'HTTPStreamLimitMBytes'} = $hd_stream_mb;
  }
  if ($aim_input eq 'controller') {
    $g_always{'EnableGamepad@0'} = 'true';
  } elsif ($aim_input eq 'mouse') {
    $g_always{'EnableGamepad@0'} = 'false';
  }

  my @existing_audio = find_config_files('audio');
  my $profile_stamp = "$prefix/.sil-mw4-profile-preset-v1";
  my $hd_stream_stamp = "$prefix/.sil-mw4-hd-stream-v1";
  my $aim_per_profile_marker = "$prefix/.sil-mw4-aim-per-profile-v1";
  my $had_per_profile_marker = (-e $aim_per_profile_marker || -l $aim_per_profile_marker) ? 1 : 0;
  if ($perf_tune ne '0' && !-e $preset_v1 && !-e $profile_stamp && !-l $profile_stamp) {
    my $snap_audio = (ref($snap_data->{audio}) eq 'HASH') ? $snap_data->{audio} : undef;
    my (%old_audio, %new_audio, %direct_audio);
    if ($snap_audio && %$snap_audio) {
      for my $k (keys %profile_preset_kv) {
        if (exists $snap_audio->{$k}) {
          $old_audio{$k} = $snap_audio->{$k};
          $new_audio{$k} = $profile_preset_kv{$k};
        }
      }
    } else {
      %direct_audio = %profile_preset_kv;
    }
    my %audio_vals = (%direct_audio, %g_always);
    my $audio_updated = update_files(\@existing_audio, \%audio_vals, 1, \%old_audio, \%new_audio, undef);
    if ($audio_updated) {
      atomic_write($profile_stamp, "$profile_sig\n");
      $thermal_done{http} = 1;
    }
  } else {
    if ($hd_mode eq 'off' && $perf_tune ne '0' && -f $hd_stream_stamp && !-l $hd_stream_stamp) {
      my $prev_hd_mb = read_small_text($hd_stream_stamp);
      my %restore_old = ('HTTPStreamUsageLimit' => 'false');
      my %restore_new = ('HTTPStreamUsageLimit' => 'true');
      if ($prev_hd_mb =~ /^\d+$/) {
        $restore_old{'HTTPStreamLimitMBytes'} = $prev_hd_mb;
        $restore_new{'HTTPStreamLimitMBytes'} = $http_stream_mb;
      }
      update_files(\@existing_audio, \%g_always, 1, \%restore_old, \%restore_new, undef);
      unlink($hd_stream_stamp);
    } elsif ($hd_mode eq 'off' && $perf_tune ne '0' && !$thermal_done{http}) {
      my %http_old = ('HTTPStreamUsageLimit' => 'false', 'HTTPStreamLimitMBytes' => '0');
      my %http_new = ('HTTPStreamUsageLimit' => 'true',  'HTTPStreamLimitMBytes' => $http_stream_mb);
      if (update_files(\@existing_audio, \%g_always, 1, \%http_old, \%http_new, undef)) {
        $thermal_done{http} = 1;
      }
    } else {
      update_files(\@existing_audio, \%g_always, 0, {}, {}, undef);
    }
  }
  if ($hd_mode ne 'off' && @existing_audio) {
    # Ensure HTTPStreamUsageLimit/HTTPStreamLimitMBytes exist even on newly seeded/minimal
    # Launch-1 profile configs that omitted those lines (eliminates the Launch-1 limit gap).
    for my $fp (@existing_audio) {
      next unless -f $fp && under_prefix($fp);
      open(my $fh, '<:raw', $fp) or next;
      local $/;
      my $orig = <$fh>;
      close($fh);
      next unless defined $orig && length($orig) > 0;
      my $nl = ($orig =~ /\r\n/) ? "\r\n" : "\n";
      my $add = '';
      if ($orig !~ /^(?:\xEF\xBB\xBF)?[ \t]*HTTPStreamUsageLimit\@0(?:;[^=\r\n]*)?[ \t]*=/m) {
        $add .= "HTTPStreamUsageLimit\@0;57752;48403 = false$nl";
      }
      if ($orig !~ /^(?:\xEF\xBB\xBF)?[ \t]*HTTPStreamLimitMBytes\@0(?:;[^=\r\n]*)?[ \t]*=/m) {
        $add .= "HTTPStreamLimitMBytes\@0;29045;7764 = $hd_stream_mb$nl";
      }
      if ($add ne '') {
        my $body = $orig;
        $body .= $nl unless $body =~ /\n\z/;
        $body .= $add;
        atomic_write($fp, $body);
      }
    }
    if (!-l $hd_stream_stamp) {
      atomic_write($hd_stream_stamp, "$hd_stream_mb\n");
    }
  }

  # User-intent-aware MW4_AIM_INPUT=auto tracking per profile directory ($profile_dir/.sil-mw4-aim-state-v2).
  # Replaces the permanent .sil-mw4-aim-auto-v1 (preserved/0) lockout:
  # - When MW4_AIM_INPUT=auto and SIL_CONTROLLER_CONNECTED=1: automatically enables EnableGamepad@0=true
  #   UNLESS Siliconium previously auto-enabled true and the user manually switched it back to false
  #   in-game (recorded as user_mouse), or explicitly chose MW4_AIM_INPUT=mouse.
  # - Upgrades cleanly from stale .sil-mw4-aim-auto-v1 = preserved|0 (unblocking existing prefixes) while
  #   honoring legacy .sil-mw4-aim-auto-v1 = 1 when the user already flipped EnableGamepad@0 back to false.
  # - When MW4_AIM_INPUT=auto and SIL_CONTROLLER_CONNECTED=0: NEVER stamps a permanent lockout, staying
  #   ready to auto-enable whenever a controller is later connected.
  my %audio_by_dir;
  for my $fp (@existing_audio) {
    (my $pdir = $fp) =~ s{/[^/]+$}{};
    push @{$audio_by_dir{$pdir}}, $fp if $pdir ne '' && under_prefix($pdir) && -d $pdir;
  }
  for my $pdir (sort keys %audio_by_dir) {
    my $files = $audio_by_dir{$pdir};
    my $v2_stamp = "$pdir/.sil-mw4-aim-state-v2";
    my $v1_stamp = "$pdir/.sil-mw4-aim-auto-v1";
    next if -l $v2_stamp;

    my $cur_gp = '';
    for my $fp (@$files) {
      open(my $fh, '<:raw', $fp) or next;
      local $/;
      my $txt = <$fh>;
      close($fh);
      if (defined $txt && $txt =~ /^(?:\xEF\xBB\xBF)?[ \t]*EnableGamepad\@0(?:;[^=\r\n]*)?[ \t]*=[ \t]*(true|false)(?=[ \t]*(?:\/\/[^\r\n]*)?\r?$)/mi) {
        $cur_gp = lc($1);
        last;
      }
    }
    next unless $cur_gp ne '';

    my $v2_state = (-f $v2_stamp) ? read_small_text($v2_stamp) : '';
    my $v1_state = (-f $v1_stamp && !-l $v1_stamp) ? read_small_text($v1_stamp) : '';

    if ($aim_input eq 'controller') {
      atomic_write($v2_stamp, "auto_enabled\n") if $v2_state eq 'user_mouse';
    } elsif ($aim_input eq 'mouse') {
      # Explicit mouse override enforced via %g_always; never stamps permanent user_mouse lockout.
    } elsif ($ctrl_connected) {
      # Upgrade legacy .sil-mw4-aim-auto-v1 = 1 when user already switched back to false in-game.
      if ($v2_state eq '' && $v1_state eq '1' && $cur_gp eq 'false') {
        atomic_write($v2_stamp, "user_mouse\n");
      } elsif ($v2_state eq 'user_mouse') {
        if ($cur_gp eq 'true') {
          atomic_write($v2_stamp, "auto_enabled\n");
        }
      } elsif ($v2_state eq 'auto_enabled') {
        if ($cur_gp eq 'false') {
          atomic_write($v2_stamp, "user_mouse\n");
        }
      } else {
        # Unlocked (brand-new profile or upgraded from stale preserved/0): enable gamepad automatically.
        if ($cur_gp eq 'false') {
          my %aim_old = ('EnableGamepad@0' => 'false');
          my %aim_new = ('EnableGamepad@0' => 'true');
          if (update_files($files, {}, 1, \%aim_old, \%aim_new, undef)) {
            atomic_write($v2_stamp, "auto_enabled\n");
          }
        } else {
          atomic_write($v2_stamp, "auto_enabled\n");
        }
      }
    } else {
      # No controller connected: never stamp a permanent lockout. If a previously auto-enabled
      # profile was switched to M&K while unplugged, clear auto_enabled so plugging a controller
      # back in later auto-enables cleanly again.
      if ($v2_state eq 'auto_enabled' && $cur_gp eq 'false') {
        unlink($v2_stamp);
      }
    }
  }
  if (!$had_per_profile_marker && -d $prefix && !-l $prefix && !-l $aim_per_profile_marker) {
    atomic_write($aim_per_profile_marker, "1\n");
  }

  my $thermal_changed = join(',', sort keys %thermal_done) ne join(',', sort keys %orig_thermal_done);
  if ($perf_tune ne '0' && $thermal_changed && !-l $thermal_stamp) {
    atomic_write($thermal_stamp, join("\n", sort keys %thermal_done) . "\n");
  }

  if (-f $initial_snap && !-l $initial_snap && (-e $preset_v9 || -e $preset_v8 || -e $preset_v7 || -e $preset_v6 || -e $preset_v5 || -e $preset_v4 || -e $preset_v3 || -e $preset_v2) && (-e $preset_v1 || -e $profile_stamp || -l $profile_stamp)) {
    unlink($initial_snap);
  }
# MW4_TUNE_PERL_END
MW4_TUNE_PERL
}

# Sync primary display name (from displaymode name / CGMainDisplayID) into MW4's
# Monitor@0;2059;35888 setting (unquoted in s.1.0.cod26.txt) so fullscreen borderless
# opens on the active primary display. Stock /usr/bin/perl, zero python3, symlink-safe.
# Opt-out via SIL_SYNC_PRIMARY_MONITOR=0 or MW4_SYNC_PRIMARY_MONITOR=0.
mw4_sync_primary_monitor() {   # <prefix>
  [ "${SIL_SYNC_PRIMARY_MONITOR:-1}" != "0" ] || return 0
  [ "${MW4_SYNC_PRIMARY_MONITOR:-1}" != "0" ] || return 0
  local pfx="${1:-}" dm_bin mon_name
  [ -n "$pfx" ] && [ ! -L "$pfx" ] && [ -d "$pfx/drive_c/users" ] && [ ! -L "$pfx/drive_c/users" ] || return 0
  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  [ -x "$dm_bin" ] || return 0
  mon_name=$(env -u DYLD_INSERT_LIBRARIES "$dm_bin" name 2>/dev/null | tr -d '\r\n') || return 0
  case "$mon_name" in
    ''|*\"*|*\\*) return 0 ;;
  esac
  /usr/bin/perl - "$pfx" "$mon_name" <<'MW4_MON_PERL' 2>/dev/null || true
  use strict;
  use warnings;
  use Cwd qw(abs_path);
  use File::Basename qw(dirname);
  use File::Temp qw(tempfile);

  my ($pfx, $mon) = @ARGV;
  my $prefix = abs_path($pfx // '');
  exit 0 unless defined $prefix && -d $prefix && !-l $pfx && defined $mon && $mon ne '';

  sub under_prefix {
    my ($p) = @_;
    return 0 unless defined $p && !-l $p;
    my $r = abs_path($p);
    return defined $r && ($r eq $prefix || index($r, "$prefix/") == 0);
  }

  my $users = "$prefix/drive_c/users";
  exit 0 unless under_prefix($users) && -d $users;
  opendir(my $udh, $users) or exit 0;
  my @ulist = sort grep { $_ ne '.' && $_ ne '..' } readdir($udh);
  closedir($udh);

  for my $u (@ulist) {
    next if $u eq 'Public' || $u eq 'Default' || $u eq 'All Users' || $u eq 'Default User';
    my $up = "$users/$u";
    next unless under_prefix($up) && -d $up;
    for my $chain (
      ['AppData', 'Local', 'Activision', 'Call of Duty', 'players'],
      ['Documents', 'Call of Duty', 'players'],
    ) {
      my $cur = $up;
      my $ok = 1;
      for my $seg (@$chain) {
        $cur .= "/$seg";
        if (-l $cur || !-d $cur) { $ok = 0; last; }
      }
      next unless $ok && under_prefix($cur);
      opendir(my $pdh, $cur) or next;
      my @files = sort grep { /^s\.1\.0\.cod26\.txt(?:\d+)?$/ } readdir($pdh);
      closedir($pdh);
      for my $f (@files) {
        my $fp = "$cur/$f";
        next unless -f $fp && under_prefix($fp);
        open(my $fh, '<:raw', $fp) or next;
        local $/;
        my $orig = <$fh>;
        close($fh);
        next unless defined $orig;
        my $updated = $orig;
        $updated =~ s{^((?:\xEF\xBB\xBF)?[ \t]*Monitor\@0(?:;[^=\r\n]*)?[ \t]*=[ \t]*)((?:(?!\/\/)[^\r\n])*?)([ \t]*(?:\/\/[^\r\n]*)?)(\r?)$}{
          my ($head, $cur_val, $tail, $cr) = ($1, $2, $3, $4);
          (my $trimmed = $cur_val) =~ s/^\s+|\s+$//g;
          ($trimmed ne $mon) ? ($head . $mon . $tail . $cr) : ($head . $cur_val . $tail . $cr);
        }mge;
        if ($updated ne $orig) {
          my @st = stat($fp);
          my $mode = @st ? ($st[2] & 07777) : 0644;
          my ($tfh, $tmp) = tempfile('.sil-mw4-mon-XXXXXX', DIR => dirname($fp), UNLINK => 0);
          my $wrote = eval {
            binmode($tfh, ':raw');
            chmod($mode, $tfh);
            print {$tfh} $updated or die "write: $!";
            close($tfh) or die "close: $!";
            $tfh = undef;
            rename($tmp, $fp) or die "rename: $!";
            1;
          };
          if (!$wrote) {
            close($tfh) if defined $tfh;
            unlink($tmp) if defined $tmp && -e $tmp;
          }
        }
      }
    }
  }
MW4_MON_PERL
}

# Inspect effective EnableGamepad@0 state across MW4 profile configs without modifying files.
# Prints one of: true, false, mixed, none.
mw4_inspect_aim_cfg() {   # <prefix>
  local pfx="${1:-}"
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || { printf 'none\n'; return 0; }
  local base_real users="$pfx/drive_c/users"
  base_real=$(cd -P -- "$pfx" 2>/dev/null && pwd -P) || { printf 'none\n'; return 0; }
  [ -d "$users" ] && [ ! -L "$users" ] || { printf 'none\n'; return 0; }
  local has_true=0 has_false=0 u pdir pdir_real sub f bn suf val
  for u in "$users"/*; do
    [ -d "$u" ] && [ ! -L "$u" ] || continue
    for pdir in \
      "$u/AppData/Local/Activision/Call of Duty/players" \
      "$u/Documents/Call of Duty/players"; do
      [ -d "$pdir" ] && [ ! -L "$pdir" ] || continue
      pdir_real=$(cd -P -- "$pdir" 2>/dev/null && pwd -P) || continue
      case "$pdir_real" in
        "$base_real"/*) ;;
        *) continue ;;
      esac
      for sub in "$pdir"/*; do
        [ -d "$sub" ] && [ ! -L "$sub" ] || continue
        for f in "$sub"/g.cod26.1.0.l.txt*; do
          [ -f "$f" ] && [ ! -L "$f" ] || continue
          bn="${f##*/}"
          suf="${bn#g.cod26.1.0.l.txt}"
          case "$suf" in
            "") ;;
            *[!0-9]*) continue ;;
          esac
          val=$(LC_ALL=C /usr/bin/awk '
            {
              sub(/\r$/, "")
              if (NR == 1) sub(/^\357\273\277/, "")
              if ($0 ~ /^[ \t]*EnableGamepad@0(;[^=]*)?[ \t]*=/) {
                v = $0
                sub(/^[^=]*=[ \t]*/, "", v)
                sub(/[ \t]*(\/\/.*)?$/, "", v)
                v = tolower(v)
                if (v == "true" || v == "false") res = v
              }
            }
            END { if (res != "") print res }
          ' "$f" 2>/dev/null || true)
          case "$val" in
            true) has_true=1 ;;
            false) has_false=1 ;;
          esac
        done
      done
    done
  done
  if [ "$has_true" = 1 ] && [ "$has_false" = 1 ]; then
    printf 'mixed\n'
  elif [ "$has_true" = 1 ]; then
    printf 'true\n'
  elif [ "$has_false" = 1 ]; then
    printf 'false\n'
  else
    printf 'none\n'
  fi
}

# Log non-intrusive MW4 controller diagnostics (effective aim_cfg state + actionable notices
# when a connected controller is blocked by preserved EnableGamepad@0=false or missing macOS
# Input Monitoring permission for Bluetooth). Never modifies user profile configs.
mw4_log_controller_diagnostics() {   # <prefix> <mw4_log> [ctrl_summary]
  local pfx="${1:-}" logf="${2:-}" summary="${3:-}"
  local aim_cfg aim_mode ctrls
  aim_cfg=$(mw4_inspect_aim_cfg "$pfx")
  aim_mode="${MW4_AIM_INPUT:-auto}"
  ctrls="${SIL_CONTROLLERS:-}"
  if [ -n "$logf" ]; then
    case " $summary " in
      *" input_mon="*)
        printf '%s controller diagnostics: aim_mode=%s aim_cfg=%s ctrl_connected=%s %s\n' \
          "$(date +%FT%T)" "$aim_mode" "$aim_cfg" "${SIL_CONTROLLER_CONNECTED:-0}" "$summary" >> "$logf"
        ;;
      *)
        printf '%s controller diagnostics: aim_mode=%s aim_cfg=%s ctrl_connected=%s input_mon=%s%s\n' \
          "$(date +%FT%T)" "$aim_mode" "$aim_cfg" "${SIL_CONTROLLER_CONNECTED:-0}" "${SIL_INPUT_MONITORING:-unknown}" \
          "${summary:+ ${summary}}" >> "$logf"
        ;;
    esac
  fi
  if [ "${SIL_CONTROLLER_CONNECTED:-0}" = 1 ] && [ "$aim_mode" = auto ] &&
     { [ "$aim_cfg" = false ] || [ "$aim_cfg" = mixed ]; }; then
    step "Notice: Controller connected, but MW4's existing profile has Aiming Input Device set to Mouse (EnableGamepad@0=false) and is preserved in Automatic mode. To aim with controller, choose MW4 Settings -> Aiming input device -> Controller (or change it in-game under Settings -> Controller)."
    if [ -n "$logf" ]; then
      printf '%s Notice: SIL_CONTROLLER_CONNECTED=1 with MW4_AIM_INPUT=auto and aim_cfg=%s (preserved M&K profile); switch MW4 Settings -> Aiming input device -> Controller or in-game Settings -> Controller\n' \
        "$(date +%FT%T)" "$aim_cfg" >> "$logf"
    fi
  fi
  if [ "${SIL_INPUT_MONITORING:-}" = 0 ] && [ -n "$ctrls" ]; then
    case "$ctrls" in
      *,BT,*|*,BT\)*|*"(BT"*|*"Bluetooth"*)
        step "Warning: Bluetooth controller detected, but macOS Input Monitoring permission is off. Enable Siliconium in System Settings -> Privacy & Security -> Input Monitoring and relaunch if Bluetooth controller input does not respond."
        if [ -n "$logf" ]; then
          printf '%s Warning: Bluetooth controller detected in SIL_CONTROLLERS with SIL_INPUT_MONITORING=0; enable Input Monitoring for Siliconium in System Settings\n' \
            "$(date +%FT%T)" >> "$logf"
        fi
        ;;
    esac
  fi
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
  local p default_home=0 dm_bin gpctl drv_name="" lock_pid="" child_pid
  for p in "$mw4_ca_prefix" "$home/cache" "$mw4_ca_cache" "$mw4_ca_engine" \
           "$mw4_ca_engine/bin" "$mw4_ca_engine/bin/wineserver"; do
    [ ! -L "$p" ] || exit 1
  done
  [ "${home:-}" = "$HOME/Library/Application Support/Siliconium" ] && default_home=1

  # Always scope teardown to this SIL_HOME's launch.pid + descendants first.
  if [ -f "$mw4_ca_cache/launch.pid" ] && [ ! -L "$mw4_ca_cache/launch.pid" ]; then
    lock_pid=$(tr -dc '0-9' < "$mw4_ca_cache/launch.pid" 2>/dev/null || true)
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

  if [ "$default_home" = 1 ]; then
    pkill -TERM -if '(^|[[:space:]"])C:\\mw4\\(sp26\\)?sp26-cod\.exe([[:space:]"]|$)' 2>/dev/null || true
  fi
  mw4_reap_crash_handlers
  if declare -F mw4_stop_hd_textures >/dev/null 2>&1; then
    mw4_stop_hd_textures
  fi
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  if declare -F sil_dx12_display_restore >/dev/null 2>&1; then
    if sil_dx12_display_should_restore_on_stop "$home"; then
      sil_dx12_display_restore "$dm_bin" "$gpctl" "$home" "$kit" "" 1 1
    fi
  elif [ "$default_home" = 1 ] || [ -n "${SIL_DISPLAYMODE_BIN:-}" ] || [ -f "$home/logs/displaymode.log" ]; then
    [ -x "$gpctl" ] && "$gpctl" game-mode set auto >/dev/null 2>&1 || true
    if [ -x "$dm_bin" ]; then
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >/dev/null 2>&1 || true
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore-gamma 2>/dev/null || true
    fi
  fi
  if [ -d "$mw4_ca_prefix" ] && [ -x "$mw4_ca_engine/bin/wineserver" ]; then
    if [ -f "$mw4_ca_cache/driver.name" ] && [ ! -L "$mw4_ca_cache/driver.name" ]; then
      drv_name=$(tr -d '\r\n' < "$mw4_ca_cache/driver.name" 2>/dev/null || true)
    elif [ -n "${OWN_MW4_DIR:-}" ] && [ -d "$OWN_MW4_DIR" ]; then
      drv_name=$(mw4_detect_driver_name "$OWN_MW4_DIR" "$OWN_MW4_DIR/sp26" 2>/dev/null || true)
    fi
    if [ -n "$drv_name" ] && [ -x "$mw4_ca_engine/bin/wine" ] &&
       { [ -f "$mw4_ca_cache/driver.name" ] || pgrep -qf "$mw4_ca_engine/bin/wineserver" 2>/dev/null; }; then
      WINEPREFIX="$mw4_ca_prefix" WINESERVER="$mw4_ca_engine/bin/wineserver" \
        WINEDLLPATH="$mw4_ca_engine/lib/wine" WINEDEBUG=-all \
        WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
        "$mw4_ca_engine/bin/wine" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
      sleep 0.2
    fi
    rm -f "$mw4_ca_cache/driver.name" 2>/dev/null || true
    WINEPREFIX="$mw4_ca_prefix" mw4_stop_wineserver "$mw4_ca_engine/bin/wineserver"
  fi
  if [ -n "${OWN_MW4_DIR:-}" ] && [ ! -L "$OWN_MW4_DIR" ] && [ -d "$OWN_MW4_DIR" ]; then
    mw4_clear_locks "$OWN_MW4_DIR" "$OWN_MW4_DIR/sp26"
  fi
  if [ -f "$mw4_ca_cache/launch.pid" ] && [ ! -L "$mw4_ca_cache/launch.pid" ]; then
    lock_pid=$(tr -dc '0-9' < "$mw4_ca_cache/launch.pid" 2>/dev/null || true)
    if [ -z "$lock_pid" ] || ! kill -0 "$lock_pid" 2>/dev/null; then
      rm -f "$mw4_ca_cache/launch.pid" 2>/dev/null || true
    fi
  fi
}

mw4_sync_module() (   # <src> <dst>
  if declare -F sil_dx12_sync_module >/dev/null 2>&1; then
    sil_dx12_sync_module "$1" "$2" ".mw4-module"
    return $?
  fi
  # Keep EXIT-trap temp non-local: Bash 3.2 unwinds locals before EXIT even in subshell functions.
  temp=""
  [[ -f "$1" && ! -L "$2" && ( ! -e "$2" || -f "$2" ) ]] || return 1
  cmp -s "$1" "$2" 2>/dev/null && return 0
  temp=$(mktemp "${2%/*}/.mw4-module.XXXXXX") || return 1
  trap 'rm -f "${temp:-}"' EXIT
  cp -p "$1" "$temp" && cmp -s "$1" "$temp" && mv -f "$temp" "$2"
)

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
  local helper="${SIL_STARTUP_WINDOW_BIN:-$kit/../../Helpers/MW4DialogueKeys}"
  [ -x "$helper" ] && env -u DYLD_INSERT_LIBRARIES -u DIRHELPER_USER_DIR_SUFFIX -u MTL_HUD_ENABLED -u MTL_HUD_LOG_ENABLED \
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
  local identity rss initial_rss=0 tolerance delay fast_ticks=0
  step "Unpacking Modern Warfare 4…"
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$fast_ticks" -lt 10 ]; then
      sleep 0.2
      fast_ticks=$((fast_ticks + 1))
    else
      sleep 2
    fi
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

# Keep Documents prefix-local so macOS TCC never blocks configs or saves,
# reject any Documents symlink pointing outside $HOME/Documents, and pre-create
# both Activision players paths so Launch-1 pre-seeding is always ready.
mw4_documents() {
  local pfx="${1:-$mw4_ca_prefix}"
  local udir docs target
  [ -d "$pfx/drive_c/users" ] && [ ! -L "$pfx/drive_c/users" ] || return 0
  for udir in "$pfx/drive_c/users/"*; do
    [ -d "$udir" ] && [ ! -L "$udir" ] || continue
    case "${udir##*/}" in Public|Default|"All Users"|"Default User") continue ;; esac
    docs="$udir/Documents"
    if [ -L "$docs" ]; then
      target=$(readlink "$docs" 2>/dev/null || true)
      if [ "$docs" -ef "$HOME/Documents" ] || [ "$target" = "$HOME/Documents" ] || [ "$target" = "$HOME/Documents/" ]; then
        unlink "$docs"
      else
        die "Modern Warfare 4 Documents symlink points outside the private prefix ($docs)."
      fi
    fi
    mkdir -p "$docs/Call of Duty/players"
    mkdir -p "$udir/AppData/Local/Activision/Call of Duty/players"
  done
}

mw4_launch() {
  # Bash 3.2 unwinds function locals before running EXIT. Keep the paths and
  # child IDs used by cleanup alive for the lifetime of this launcher.
  mw4_dir="" sp26_dir="" sp26_sub="" mw4_exe_path="" exe_rel=""
  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  dm_pid="" dm_switched=0 wine_pid="" prompts_pid="" mw4_hd_proxy_pid="" drv_name="" has_randgrid=0
  mw4_lock_held=0 mw4_cleaned=0 mw4_cancelled=0 wine_bin=""

  mw4_check_runtime_symlinks
  mw4_resolve_game_dir
  mw4_check_platform
  mw4_check_disk_space "$home/cache" 524288 "run Modern Warfare 4"

  mkdir -p "$home/logs" "$home/cache" "$mw4_ca_cache" "$mw4_logs"
  sil_ca_acquire_lock "$mw4_ca_cache/launch.pid" "Call of Duty: Modern Warfare 4 is already starting or running."
  mw4_lock_held=1

  mw4_ensure_crossarch_engine || die "Could not prepare Native ARM64 CrossArchitecture + Apple GPTK 4 engine."
  . "$kit/tools/digest.sh" || die "Missing file integrity helpers."
  mkdir -p "$mw4_ca_prefix" "$mw4_ca_cache" "$mw4_logs"
  local mw4_log="$home/logs/mw4.log"
  local gptk4_ver mw4_psolib_count
  gptk4_ver=$(mw4_gptk4_version)
  mw4_gptk4_warn_if_old "$gptk4_ver" "$mw4_log" || true
  mw4_psolib_count=$(mw4_count_psolibs "$sp26_dir")

  # Never leak Rosetta FrameGen, Rosetta audio shim, D3DM_MAX_FPS, or base engine CX_ROOT into ARM64 CrossArch
  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT WINELOADER ROSETTA_ADVERTISE_AVX D3DM_MAX_FPS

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
  sil_ca_setup_controller_env

  # Keep game-dir x86_64 CRT/crack overrides off during wineboot, regedit, and sc
  # (appended immediately before game launch).
  # Disable Microsoft GameInputRedist.dll / gameinput.dll by default (opt-out
  # MW4_DISABLE_GAMEINPUT=0) so MW4 falls back cleanly to Direct XInput
  # (XINPUT9_1_0.dll) identical to BO6/BO7, unblocking PlayStation controllers
  # (VID 0x054C rejected by sp26-cod.exe's GameInput callback) and avoiding
  # GameInputRedist's Wine zero-containerId and polling-thread-exit bugs.
  local crt_prefix="C:\\mw4" mw4_gameinput_ov="" mw4_base_ov="" mw4_user_ov="${WINEDLLOVERRIDES:-}"
  [ -n "$sp26_sub" ] && crt_prefix="C:\\mw4\\${sp26_sub}"
  if [ "${MW4_DISABLE_GAMEINPUT:-1}" != 0 ]; then
    mw4_gameinput_ov="*gameinputredist=d;gameinputredist=d;gameinput=d;*gameinput=d;"
    if [ -n "$mw4_user_ov" ]; then
      local _ov_rem="${mw4_user_ov};" _ov_ent="" _ov_lhs="" _ov_rhs="" _ov_mrem="" _ov_mod="" _ov_base="" _ov_kept="" _ov_out=""
      local _ov_tab=$'\t' _ov_sep=""
      _ov_sep=", ${_ov_tab}"
      while [ -n "$_ov_rem" ]; do
        _ov_ent=${_ov_rem%%;*}
        _ov_rem=${_ov_rem#*;}
        [ -n "$_ov_ent" ] || continue
        case "$_ov_ent" in
          *=*)
            _ov_lhs=${_ov_ent%%=*}
            _ov_rhs=${_ov_ent#*=}
            _ov_mrem=$_ov_lhs
            _ov_kept=""
            # Match Wine ntdll loadorder.c module-separator grammar: commas, spaces, and tabs.
            while :; do
              while :; do
                case "$_ov_mrem" in
                  ,*|" "*|"${_ov_tab}"*) _ov_mrem=${_ov_mrem#?} ;;
                  *) break ;;
                esac
              done
              [ -n "$_ov_mrem" ] || break
              _ov_mod=${_ov_mrem%%[${_ov_sep}]*}
              _ov_mrem=${_ov_mrem#"$_ov_mod"}
              _ov_base=$_ov_mod
              _ov_base=${_ov_base##*\\}
              _ov_base=${_ov_base##*/}
              _ov_base=${_ov_base##*:}
              while [ "${_ov_base#\*}" != "$_ov_base" ]; do _ov_base=${_ov_base#\*}; done
              case "$_ov_base" in
                *.[dD][lL][lL]) _ov_base=${_ov_base%.[dD][lL][lL]} ;;
              esac
              case "$_ov_base" in
                [gG][aA][mM][eE][iI][nN][pP][uU][tT]|[gG][aA][mM][eE][iI][nN][pP][uU][tT][rR][eE][dD][iI][sS][tT])
                  continue
                  ;;
              esac
              _ov_kept="${_ov_kept:+${_ov_kept},}${_ov_mod}"
            done
            [ -n "$_ov_kept" ] && _ov_out="${_ov_out:+${_ov_out};}${_ov_kept}=${_ov_rhs}"
            ;;
          *)
            _ov_out="${_ov_out:+${_ov_out};}${_ov_ent}"
            ;;
        esac
      done
      mw4_user_ov="$_ov_out"
    fi
  fi
  mw4_base_ov="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n;${mw4_gameinput_ov}nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b"
  while [ "${mw4_user_ov#;}" != "$mw4_user_ov" ]; do mw4_user_ov=${mw4_user_ov#;}; done
  while [ "${mw4_user_ov%;}" != "$mw4_user_ov" ]; do mw4_user_ov=${mw4_user_ov%;}; done
  # Preserve unrelated incoming WINEDLLOVERRIDES entries while keeping
  # Siliconium's required runtime overrides last (Wine loadorder is last-entry-wins;
  # path-qualified and wildcard GameInput entries are stripped when MW4_DISABLE_GAMEINPUT!=0).
  export WINEDLLOVERRIDES="${mw4_user_ov:+${mw4_user_ov};}${mw4_base_ov}"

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
  mw4_documents "$mw4_ca_prefix"

  # Symlink user's game folder to C:\mw4 inside the isolated prefix:
  # zero duplication, zero modification of user files, and clean ASCII Win32 path even with
  # spaces, parentheses, Unicode, or external volumes.
  if [ -e "$mw4_ca_prefix/drive_c/mw4" ] && [ ! -L "$mw4_ca_prefix/drive_c/mw4" ]; then
    die "Unexpected directory at C:\\mw4 inside the Modern Warfare 4 prefix. Reset Modern Warfare 4 in Settings to repair."
  fi
  ln -sfn "$mw4_dir" "$mw4_ca_prefix/drive_c/mw4"

  # 2. Keep patched ARM64EC Wine modules, controller drivers, and GPTK 4 ARM64 Windows DLLs
  #    synchronized atomically in system32 (symlink-safe).
  local sys32="$mw4_ca_prefix/drive_c/windows/system32"
  local syswow64="$mw4_ca_prefix/drive_c/windows/syswow64"
  [ ! -L "$mw4_ca_prefix/drive_c/windows" ] && [ ! -L "$sys32" ] && [ ! -L "$sys32/drivers" ] ||
    die "Unsafe Modern Warfare 4 Wine prefix layout."
  mkdir -p "$sys32" "$sys32/drivers"
  local mod_name mod_src
  for mod_name in ci.dll bcrypt.dll winedevice-ec.exe winedevice.exe services.exe ntoskrnl.exe ntdll.dll kernelbase.dll kernel32.dll win32u.dll winemac.drv xinput1_4.dll xinput9_1_0.dll xinput1_3.dll hid.dll dinput8.dll setupapi.dll; do
    mod_src="$mw4_ca_engine/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    (mw4_sync_module "$mod_src" "$sys32/$mod_name") ||
      die "Could not synchronize $mod_name in Modern Warfare 4's ARM64 prefix."
  done
  for mod_name in winebus.sys winehid.sys hidclass.sys hidparse.sys winexinput.sys; do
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
  local mw4_retina_reg="n"
  case "${MW4_RES:-}" in
    [nN][aA][tT][iI][vV][eE]) mw4_retina_reg="y" ;;
  esac
  [ "${MW4_RETINA_MODE:-0}" = "1" ] && mw4_retina_reg="y"
  cat > "$reg_file" <<REG
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\\Software\\Microsoft\\Wow64\\amd64]
@="libcrossarchitecture.dll"

[HKEY_LOCAL_MACHINE\\Software\\Microsoft\\Windows NT\\CurrentVersion]
"CurrentBuild"="19045"
"CurrentBuildNumber"="19045"

[HKEY_CURRENT_USER\\Software\\Wine\\Mac Driver]
"AllowSetGamma"=dword:00000000
"CaptureDisplaysForFullscreen"="n"
"RetinaMode"="${mw4_retina_reg}"
REG
  cat >> "$reg_file" <<'REG'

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

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/05c5]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0268]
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

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/0337]
"Hidraw"=dword:00000000
REG
  if [ "${MW4_DISABLE_GAMEINPUT:-1}" != 0 ]; then
    cat >> "$reg_file" <<'REG'

[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\GameInputRedist\Exe\sp26-cod.exe]
"DisableGameInput"=dword:00000001

[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\GameInputRedist\Exe\cod.exe]
"DisableGameInput"=dword:00000001
REG
  else
    cat >> "$reg_file" <<'REG'

[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\GameInputRedist\Exe\sp26-cod.exe]
"DisableGameInput"=dword:00000000

[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\GameInputRedist\Exe\cod.exe]
"DisableGameInput"=dword:00000000
REG
  fi
  local ca_reg_sig ca_reg_stamp="$mw4_ca_prefix/.sil-mw4-ca-reg-sig" ca_reg_rc=1 ca_reg_try
  if [ "$prefix_fresh" = 0 ] && declare -F sil_ca_prefix_needs_service_repair >/dev/null 2>&1 &&
     sil_ca_prefix_needs_service_repair "$mw4_ca_prefix"; then
    step "Repairing Modern Warfare 4 Wine controller services (keeps saves and settings)"
    sil_ca_repair_prefix_services "$mw4_ca_prefix" "$wine_bin" "$WINESERVER" "$home/logs/mw4-crossarch-wineboot.log" "$ca_reg_stamp" ||
      die "Failed to repair Modern Warfare 4 Wine controller services (see logs/mw4-crossarch-wineboot.log)."
  fi
  ca_reg_sig=$(sil_digest_files "$reg_file" "$mw4_ca_engine/lib/wine/aarch64-unix/ntdll.so") ||
    die "Could not verify CrossArchitecture Wine setup files."
  if [ "$(cat "$ca_reg_stamp" 2>/dev/null || true)" != "$ca_reg_sig" ]; then
    mw4_stop_wineserver "$WINESERVER"
    for ca_reg_try in 1 2 3; do
      ca_reg_rc=0
      mw4_start_wineserver
      WINEDEBUG="-all,+err" "$wine_bin" regedit "C:\\${reg_file##*/}" </dev/null >>"$home/logs/mw4-crossarch-wineboot.log" 2>&1 || ca_reg_rc=$?
      [ "$ca_reg_rc" -eq 0 ] && break
      mw4_stop_wineserver "$WINESERVER"
      sleep 1
    done
    if [ "$ca_reg_rc" -ne 0 ]; then
      rm -f "$reg_file"
      die "CrossArchitecture Wine registry setup failed (exit $ca_reg_rc). See logs/mw4-crossarch-wineboot.log."
    fi
    printf '%s\n' "$ca_reg_sig" > "$ca_reg_stamp" || die "Could not save CrossArchitecture Wine setup status."
    mw4_stop_wineserver "$WINESERVER"
  fi
  rm -f "$reg_file"

  # 4. Universal Apple Silicon hardware detection (M1-M6+, Base/Pro/Max/Ultra, RAM, P-cores, 4 GPU tiers)
  local mem_gb ram_gb gpu_cores pcores cpu_brand chip_gen chip_family has_dynamic_caching gpu_weight gpu_score gpu_tier hw_detected
  sil_dx12_detect_hw 640

  sil_dx12_display_clear_stale "$dm_bin" "$home" "$kit" always
  local cur_w=1920 cur_h=1080 cur_hz=60 cur_pix_w=0 cur_pix_h=0 cur_kind=""
  sil_dx12_display_current "$dm_bin"
  cur_pix_w="$cur_w"; cur_pix_h="$cur_h"
  if [ -x "$dm_bin" ]; then
    local _dm_line="" _dm_k="" _dm_v=""
    while IFS='=' read -r _dm_k _dm_v; do
      case "$_dm_k" in
        desktop_pixel_width)  case "$_dm_v" in [1-9]*) cur_pix_w="$_dm_v" ;; esac ;;
        desktop_pixel_height) case "$_dm_v" in [1-9]*) cur_pix_h="$_dm_v" ;; esac ;;
        desktop_kind)         cur_kind="$_dm_v" ;;
      esac
    done < <(env -u DYLD_INSERT_LIBRARIES "$dm_bin" info 2>/dev/null || true)
  fi

  local eff_display_mode="${STEAM_MW4_DISPLAY_MODE:-${MW4_DISPLAY_MODE:-${DISPLAY_MODE:-1}}}"
  local mw4_retina_mode=0
  case "${MW4_RES:-}" in
    [nN][aA][tT][iI][vV][eE]) mw4_retina_mode=1 ;;
  esac
  [ "${MW4_RETINA_MODE:-0}" = "1" ] && mw4_retina_mode=1
  local base_w="$cur_w" base_h="$cur_h" is_hidpi=0
  case "${cur_kind:-}" in
    hidpi|hidpi-scaled|HiDPI|HiDPI-scaled)
      if [ "${cur_pix_w:-0}" -gt 0 ] 2>/dev/null && [ "${cur_pix_h:-0}" -gt 0 ] 2>/dev/null; then
        base_w="$cur_pix_w"; base_h="$cur_pix_h"; is_hidpi=1
      fi
      ;;
    *)
      if [ "${cur_pix_w:-0}" -gt "$cur_w" ] 2>/dev/null && [ "${cur_pix_h:-0}" -gt "$cur_h" ] 2>/dev/null; then
        base_w="$cur_pix_w"; base_h="$cur_pix_h"; is_hidpi=1
      fi
      ;;
  esac
  local target_res="" cfg_w="$cur_w" cfg_h="$cur_h" cfg_hz="$cur_hz"
  local auto_cands=""
  # Accept positive dimensions within MW4's window limits, plus native Retina/HiDPI.
  # Invalid overrides follow Automatic without rewriting the saved preference.
  local res_pattern='^[[:blank:]]*([1-9][0-9]{0,4})[[:blank:]]*([[:blank:]xX]|×)[[:blank:]]*([1-9][0-9]{0,4})[[:blank:]]*$'
  if [ "$mw4_retina_mode" = 1 ]; then
    cfg_w="$base_w"; cfg_h="$base_h"
    case "${cur_kind:-}" in
      hidpi-scaled|HiDPI-scaled)
        # Scaled HiDPI desktops (e.g. 4K monitor "Looks like 2304x1296" -> 4608x2592 virtual
        # backing) exceed 4K; cap cleanly to 3840w preserving aspect instead of overscanning.
        if [ "$base_w" -gt 3840 ] && [ "$base_h" -gt 0 ]; then
          cfg_w=3840
          cfg_h=$(( (3840 * base_h + base_w / 2) / base_w ))
          cfg_h=$(( (cfg_h / 2) * 2 ))
          [ "$cfg_h" -lt 2 ] && cfg_h=2160
        fi
        ;;
    esac
    target_res="none"
  elif [[ ${MW4_RES:-} =~ $res_pattern ]] && [ "${BASH_REMATCH[1]}" -le 32767 ] && [ "${BASH_REMATCH[3]}" -le 32767 ]; then
    # Explicit WxH (including 3840 2160) is NEVER clamped by GPU tier.
    cfg_w="${BASH_REMATCH[1]}"; cfg_h="${BASH_REMATCH[3]}"
    target_res="$cfg_w $cfg_h"
  elif [ "${MW4_RES:-}" = none ] || [ "$eff_display_mode" = 0 ]; then
    target_res="none"
  else
    # Automatic: compute sharp physical-pixel targets per tier on HiDPI displays
    # instead of collapsing to 1x macOS logical points (e.g. 1512x982 on 14" MBP).
    #   Tier 0-1: <= 1920w (1080p / 1920x1200)
    #   Tier 2:   <= 2560w (1440p / 2560x1600 / crisp Retina MBP 1x mode)
    #   Tier 3-4: <= 3840w (4K / Native Retina)
    local cap_w=3840 cap_h=2160
    if [ "$gpu_tier" -lt 2 ]; then
      cap_w=1920; cap_h=1080
    elif [ "$gpu_tier" -eq 2 ]; then
      cap_w=2560; cap_h=1440
    fi
    local is_16_9=0 _ar_diff=$(( base_w * 9 - base_h * 16 ))
    [ "$_ar_diff" -lt 0 ] && _ar_diff=$(( -_ar_diff ))
    if [ $(( _ar_diff * 50 )) -le $(( base_w * 9 )) ]; then
      is_16_9=1
    fi
    if [ "$base_w" -gt "$cap_w" ]; then
      if [ "$is_16_9" = 1 ]; then
        cfg_w="$cap_w"; cfg_h="$cap_h"
        auto_cands="${cap_w}x${cap_h} 2560x1440 ${cur_w}x${cur_h}"
      else
        local scaled_h=$(( (cap_w * base_h + base_w / 2) / base_w ))
        scaled_h=$(( (scaled_h / 2) * 2 ))
        [ "$scaled_h" -lt 2 ] && scaled_h="$cap_h"
        if [ "$cap_w" -eq 1920 ]; then
          cfg_w=1920; cfg_h="$scaled_h"
          auto_cands="1920x${scaled_h} 1920x1200 1920x1080 1800x1169 1728x1117 ${cur_w}x${cur_h}"
        elif [ "$cap_w" -eq 2560 ]; then
          cfg_w=2560; cfg_h="$scaled_h"
          auto_cands="2560x${scaled_h} 2560x1600 2560x1440 2336x1510 2336x1460 2056x1329 2048x1330 1800x1169 1728x1117 ${cur_w}x${cur_h} ${base_w}x${base_h}"
        else
          cfg_w="$cap_w"; cfg_h="$scaled_h"
          auto_cands="${cap_w}x${scaled_h} 3840x2160 3456x2234 3456x2160 3024x1964 3024x1890 1800x1169 1728x1117 ${cur_w}x${cur_h} ${base_w}x${base_h}"
        fi
      fi
    else
      cfg_w="$base_w"; cfg_h="$base_h"
      if [ "$is_hidpi" = 1 ]; then
        if [ "$is_16_9" = 1 ]; then
          if [ "$cap_w" -ge 3840 ]; then
            auto_cands="${base_w}x${base_h} 3840x2160 2560x1440 1920x1080 ${cur_w}x${cur_h}"
          elif [ "$cap_w" -eq 2560 ]; then
            auto_cands="${base_w}x${base_h} 2560x1440 1920x1080 ${cur_w}x${cur_h}"
          else
            auto_cands="${base_w}x${base_h} 1920x1080 ${cur_w}x${cur_h}"
          fi
        else
          if [ "$cap_w" -ge 3840 ]; then
            auto_cands="${base_w}x${base_h} 3456x2234 3024x1964 2560x1600 2048x1330 1800x1169 1728x1117 ${cur_w}x${cur_h}"
          elif [ "$cap_w" -eq 2560 ]; then
            auto_cands="${base_w}x${base_h} 2560x1600 2336x1510 2056x1329 2048x1330 1800x1169 1728x1117 ${cur_w}x${cur_h}"
          else
            auto_cands="${base_w}x${base_h} 1920x1200 1920x1080 1800x1169 1728x1117 ${cur_w}x${cur_h}"
          fi
        fi
      else
        auto_cands="${base_w}x${base_h}"
      fi
    fi
    target_res="$cfg_w $cfg_h"
  fi

  # A known unsupported mode leaves the desktop unchanged. Use its dimensions
  # for the first preset and skip the hold. A failed query can still be retried.
  local mode_plan plan_w plan_h plan_hz plan_kind
  if [ "$target_res" != none ] && [ -x "$dm_bin" ]; then
    local _plan_list="${auto_cands:-${cfg_w}x${cfg_h}}"
    local _cand="" _cw="" _ch="" _matched=0 _plan_failed=0 _tried=""
    for _cand in $_plan_list; do
      case " $_tried " in *" $_cand "*) continue ;; esac
      _tried="$_tried $_cand"
      _cw=${_cand%x*}
      _ch=${_cand#*x}
      if mode_plan=$(env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" plan "$_cw" "$_ch" 2>/dev/null); then
        read -r plan_w plan_h plan_hz plan_kind _ <<< "$mode_plan"
        if [ "${plan_kind:-none}" != none ]; then
          case "${plan_w:-}" in [1-9]*) cfg_w="$plan_w" ;; *) cfg_w="$_cw" ;; esac
          case "${plan_h:-}" in [1-9]*) cfg_h="$plan_h" ;; *) cfg_h="$_ch" ;; esac
          case "${plan_hz:-}" in [1-9]*) cfg_hz="$plan_hz" ;; esac
          target_res="$cfg_w $cfg_h"
          _matched=1
          break
        fi
      else
        _plan_failed=1
        break
      fi
    done
    if [ "$_matched" = 0 ] && [ "$_plan_failed" = 0 ]; then
      printf 'MW4: %sx%s at 1x unavailable. Keeping the %sx%s desktop.\n' \
        "$cfg_w" "$cfg_h" "$cur_w" "$cur_h" >> "$home/logs/displaymode.log" || true
      target_res=none
      cfg_w="$cur_w"; cfg_h="$cur_h"; cfg_hz="$cur_hz"
    fi
  fi

  # 5. Apply the initial preset once. Repair Metal lighting and stability on every launch.
  local ca_mtl4="1" ca_mfx="${MW4_METALFX:-1}" ca_dlss_fg="${MW4_DLSS_FG:-auto}"
  case "${MW4_D3DM_MTL4:-auto}" in
    0) ca_mtl4="0" ;;
    *) ca_mtl4="1" ;;
  esac
  if [ "$ca_mfx" != "0" ] && ! mw4_has_metalfx_dll "$mw4_gptk4_dir" "$sys32"; then
    step "Warning: nvngx-on-metalfx.dll is missing from Apple GPTK 4 / system32; disabling MetalFX (D3DM_ENABLE_METALFX=0) to avoid startup crash. Re-import GPTK 4.0b4+ to restore MetalFX."
    printf '%s Warning: nvngx-on-metalfx.dll missing from GPTK 4 / system32; degrading D3DM_ENABLE_METALFX=0\n' \
      "$(date +%FT%T)" >> "$mw4_log"
    ca_mfx="0"
  fi
  local perf_tune="${MW4_PERF_TUNE:-1}"
  mw4_tune_profiles "$mw4_ca_prefix" "$cfg_w" "$cfg_h" "$mem_gb" "$gpu_cores" "$pcores" "$gpu_tier" "$chip_gen" "$ca_mtl4" "$ca_mfx" "$ca_dlss_fg" "$perf_tune" "$gpu_score" 2>/dev/null ||
    die "Could not update the MW4 settings. Check that the game is closed and the profile is writable."
  mw4_sync_primary_monitor "$mw4_ca_prefix"

  # Clear stale Safe Mode crash marker so "Run in Safe Mode?" never blocks launch
  mw4_clear_locks "$mw4_dir" "$sp26_dir"

  # 6. Switch display to 1x target resolution BEFORE wineserver boots, with TRIPLE-REDUNDANT
  #    HiDPI + Game Mode auto-restore on normal quit, Cmd+Q, Stop, or crash.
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
    if declare -F mw4_stop_hd_textures >/dev/null 2>&1; then
      mw4_stop_hd_textures
    elif [ -n "${mw4_hd_proxy_pid:-}" ]; then
      kill -TERM "$mw4_hd_proxy_pid" 2>/dev/null || true
      wait "$mw4_hd_proxy_pid" 2>/dev/null || true
      mw4_hd_proxy_pid=""
    fi
    if [ -n "${wine_pid:-}" ] && kill -0 "$wine_pid" 2>/dev/null; then
      kill -TERM "$wine_pid" 2>/dev/null || true
    fi
    if type mw4_reap_crash_handlers >/dev/null 2>&1; then
      mw4_reap_crash_handlers
    fi
    # Return the desktop as soon as the game exits. Wine service shutdown
    # can take several seconds. Only signal this launch's display helper.
    if declare -F sil_dx12_display_restore >/dev/null 2>&1; then
      sil_dx12_display_restore "$dm_bin" "$gpctl" "${home:-}" "${kit:-}" "${dm_pid:-}" "$dm_switched" 0
    else
      [ -x "$gpctl" ] && "$gpctl" game-mode set auto >/dev/null 2>&1 || true
      if [ -n "${dm_pid:-}" ] && kill -0 "$dm_pid" 2>/dev/null; then
        kill -TERM "$dm_pid" 2>/dev/null || true
        wait "$dm_pid" 2>/dev/null || true
      fi
      if [ "$dm_switched" = 1 ] && [ -x "$dm_bin" ]; then
        env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >/dev/null 2>&1 || true
        env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore-gamma 2>/dev/null || true
      fi
    fi
    if [ "$has_randgrid" = 1 ] && [ -n "$drv_name" ] && [ -n "${wine_bin:-}" ] && [ -x "$wine_bin" ]; then
      WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
        "$wine_bin" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
      sleep 0.2
    fi
    rm -f "$mw4_ca_cache/driver.name" 2>/dev/null || true
    if [ -n "${WINESERVER:-}" ] && [ -x "$WINESERVER" ]; then
      if declare -F sil_ca_stop_wineserver >/dev/null 2>&1; then
        sil_ca_stop_wineserver "$WINESERVER" 25
      else
        "$WINESERVER" -k 2>/dev/null || true
        "$WINESERVER" -w 2>/dev/null || true
      fi
    fi
    mw4_clear_locks "$mw4_dir" "$sp26_dir"
    if [ "$mw4_lock_held" = 1 ]; then
      sil_ca_release_lock "$mw4_ca_cache/launch.pid"
      mw4_lock_held=0
    fi
  }
  trap cleanup_mw4 EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  if [ "$target_res" != "none" ]; then
    local _dm_i _dm_ready=0
    if [ -x "$dm_bin" ]; then
      env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" "$cfg_w" "$cfg_h" $$ >> "$home/logs/displaymode.log" 2>&1 &
      dm_pid=$!
      dm_switched=1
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

  # 7. Stop any lingering wineserver from an earlier session so winedevice/winebus
  #    re-reads fresh controller env, prepare optional High-Res Textures helpers
  #    (default off = strict no-op), then start persistent ARM64 wineserver
  #    (with msync mach_vm_map KERN_NO_SPACE guard) & Ricochet Randgrid.sys driver.
  mw4_stop_wineserver "$WINESERVER"
  mw4_prepare_hd_textures "$mw4_dir" "$sp26_dir" "$mw4_log"
  mw4_start_wineserver

  # Verify CrossArchitecture ABI (gptk4b4) BEFORE starting Randgrid.sys so
  # winedevice-ec.exe inherits SIL_CROSSARCH_DRV_HOST=1 when libbo6-crossarch-arm64.dylib
  # is active, and sp26-cod.exe receives the proven CrossArch CPU/IPC/JIT/Oodle/Bink2 stack.
  local ca_nop_dylib="$kit/payload/bo6/libbo6-crossarch-arm64.dylib"
  local mw4_ca_abi="" mw4_sc_drv_host=0 mw4_sc_ca_dylib="" mw4_sc_ca_abi=""
  if [ "${MW4_BO6_CA:-1}" != "0" ] && [ "${MW4_CROSSARCH_NOP:-1}" != "0" ] && [ -f "$ca_nop_dylib" ]; then
    if [ -f "$kit/tools/bo6-crossarch-abi.sh" ]; then
      . "$kit/tools/bo6-crossarch-abi.sh"
      if declare -F sil_bo6_crossarch_abi >/dev/null 2>&1; then
        mw4_ca_abi=$(sil_bo6_crossarch_abi "$mw4_ca_engine" 2>/dev/null || true)
      fi
    fi
    if [ "$mw4_ca_abi" = "gptk4b4" ] && [ "${MW4_CROSSARCH_DRV_HOST:-${SIL_CROSSARCH_DRV_HOST:-1}}" != "0" ]; then
      mw4_sc_drv_host=1
      mw4_sc_ca_dylib="$ca_nop_dylib"
      mw4_sc_ca_abi="$mw4_ca_abi"
    fi
  fi

  local rg_path win_rg=""
  rg_path=$(mw4_find_file_ci "$mw4_dir" "Randgrid.sys" 2>/dev/null || true)
  if [ -z "$rg_path" ] && [ "$sp26_dir" != "$mw4_dir" ]; then
    rg_path=$(mw4_find_file_ci "$sp26_dir" "Randgrid.sys" 2>/dev/null || true)
  fi
  if [ -n "$rg_path" ] && [ -f "$rg_path" ]; then
    has_randgrid=1
    drv_name=$(mw4_detect_driver_name "$mw4_dir" "$sp26_dir")
    printf '%s\n' "$drv_name" > "$mw4_ca_cache/driver.name" 2>/dev/null || true
    win_rg="C:\\mw4\\${rg_path##*/}"
    [ "${rg_path%/*}" = "$sp26_dir" ] && [ -n "$sp26_sub" ] && win_rg="C:\\mw4\\${sp26_sub}\\${rg_path##*/}"
    mw4_start_randgrid "$wine_bin" "$mw4_log" "$drv_name" "$win_rg" || true
  fi

  # Append MW4's bundled x86_64 crack/CRT overrides AFTER wineboot, regedit, and sc
  # (keeps ARM64EC ucrtbase as Wine builtin). Suppress redundant MoltenVK probes
  # (2-3x init from steam_api64/sl.interposer), unused Intel XeSS DLLs (~96 MB when
  # MetalFX is active), and Steam DX12 overlay detours.
  local mw4_extra_ov=""
  if [ "${MW4_SKIP_VULKAN:-1}" != "0" ]; then
    mw4_extra_ov="${mw4_extra_ov};vulkan-1=;winevulkan="
    export MVK_CONFIG_LOG_LEVEL=0
  else
    unset MVK_CONFIG_LOG_LEVEL
  fi
  if [ "${ca_mfx:-1}" != "0" ] && [ "${MW4_SKIP_XESS:-1}" != "0" ]; then
    mw4_extra_ov="${mw4_extra_ov};libxess=;libxess_fg=;libxell="
  fi
  if [ "${MW4_STEAM_OVERLAY_DISABLE_DX12:-1}" != "0" ]; then
    export SteamOverlayDisableDX12=1
  else
    unset SteamOverlayDisableDX12
  fi
  export WINEDLLOVERRIDES="${WINEDLLOVERRIDES};steam_api64=n,b;rex_sp=n,b;${crt_prefix}\\vcruntime140,${crt_prefix}\\vcruntime140_1,${crt_prefix}\\msvcp140,${crt_prefix}\\concrt140=n,b${mw4_extra_ov}"

  # 8. Export Apple GPTK 4 (Metal 3/4 + MetalFX Temporal) + D3DMetal IR settings
  #    + persistent per-backend/bounds/stage-mask/NaN/invariance/rgb32/rtz/ffn/yield/coh/eft/fsan/override/GPTK/OS Metal shader cache + Game Mode.
  #    - Universal M1-M5+ (Apple7/8/9/10/11) graphics safety + GPU performance defaults:
  #      * Runtime correctness hooks (resolved BEFORE D3DM_FORCE_RTZ_TEXWRITE and gated
  #        under eff_mw4_rt=1, NOT eff_m4_opt=1, so MW4_METAL4_OPT=0 keeps them armed):
  #        - Hook 7 D3D12Device::CheckFeatureSupport Apple7-Apple9 capability guard
  #          (MW4_CAP_FIX, default 1, opt-out 0 -> SIL_CAP_FIX=0).
  #        - Hook 8 early_fragment_tests strip on write_texture_3d (e059_lightvol) and
  #          0-RT air.atomic.global.* frustum-cluster light-culling fragment shaders
  #          (MW4_EFT_W3D_FIX, default 1 -> SIL_EFT_W3D_FIX=1, .eft2; fixes Apple9/10
  #          M4/M5 pitch-black NVG/flashlights/light volumes; preflight-gated on
  #          allowlisted libmetalirconverter.dylib arm64 Mach-O LC_UUID).
  #        - Hook 9 5-class fog/volumetric/scatter/deferred-effect NaN/Inf sanitizer
  #          (MW4_FOG_SAN_FIX, default 1 -> SIL_FOG_SAN_FIX=1, .fsan1; fixes Apple9/10
  #          jet-black ocean-horizon and fire/smoke NaN/Inf blocks; preflight-gated on
  #          allowlisted libmetalirconverter.dylib arm64 Mach-O LC_UUID so unsupported
  #          future GPTK builds fail closed cleanly without .eft2/.fsan1).
  #        - Runtime MTLHeap water/MSAA unaliasing (MW4_WATER_UNALIAS, default msaa on
  #          <=16 GB / <24 GB Macs and 1 on >=24 GB Macs, overridable via 0|msaa|1;
  #          runtime-only, NOT part of DIRHELPER_USER_DIR_SUFFIX).
  #      * D3DM_FORCE_RTZ_TEXWRITE=1 across ALL Apple Silicon chips (M1-M5+; verified
  #        in AGXCompilerCore field_7d8=1 across G13/G14/G15/G16/G17 so getTextureWriteRTZMode
  #        returns mode 1 free HW RTZ with zero SW F16 clamp on all M1-M5; eliminates HDR
  #        +Inf -> NaN artifacts outside Hook 9's 5 classes; opt-out via
  #        MW4_D3DM_FORCE_RTZ_TEXWRITE=0|off or MW4_D3DM_FAST_IR=1 with .rtz0/.rtz1).
  #      * D3DM_BOUNDS_CHECK=1 with default CS-only SIL_BC_STAGE_MASK=0x100 (MW4_STAGE_BC=1,
  #        .sbm100; strips VS/FS bounds checks while RTZ+RGB32+FFN+Fix B protect outputs;
  #        opt-out via MW4_STAGE_BC=0 or MW4_BC_STAGE_MASK=off for full VS+FS+CS bounds).
  #      * D3DM_SUPPORT_RGB32_TYPED_BUFFERS=1 (prevents 1/3-stride corruption on M1-M5).
  #      * Native MetalFX reactive mask (SIL_MTLFX_REACTIVE_MODE unset -> Apple native mode 2
  #        BiasCurrentColorMask; fixes horizon black/white diagonal zebra stripes; explicit 0|1|2 supported).
  #      * D3DM_POSITION_INVARIANCE=0 across ALL Apple Silicon chips (M1-M5+, matching BO6/BO7/MWII/MWIII).
  #      * D3DM_SAMPLE_NAN_TO_ZERO=1 + D3DM_FLUSH_POS_INF_TO_NAN=1 across ALL M1-M5+,
  #        with Compute-only SIL_SAMPLE_NAN_STAGE_MASK=0x100 (.snm100) by default on
  #        M1-M4 (chip_gen 1..4, Apple7-Apple9) when D3DM_SAMPLE_NAN_TO_ZERO=1 and
  #        eff_m4_opt=1 (exact M1 VS/FS sample-NaN parity + live-proven +9-13% GPU FPS
  #        while keeping CS sample-NaN guards ON and leaving M5+ chip_gen >= 5 and
  #        unknown chip_gen == 0 unset; opt-out via MW4_SAMPLE_NAN_STAGE_MASK=off|unset|disabled).
  #      * Keep D3DM_SUPPORT_UNALIGNED_TYPED_BUFFERS at Apple default 1 (required by
  #        D3DMBuffer::GetView).
  #      * D3DM_EXE_OVERRIDE=MW4-native-opt + SIL_IR_FLUSH_FRAG_NAN=1 when
  #        libmw4-runtime-arm64.dylib is active (fails closed to gotg.exe when runtime/opt
  #        is disabled); SIL_IR_COHERENT_MASK stays unset by default (verified no-op on
  #        AIR >= 2.7 / macOS 27.3; explicit opt-in MW4_IR_COHERENT_MASK=<mask> supported
  #        with .coh<hex> cache isolation).
  #      * Opt-in MW4_IR_ENABLE_YIELD=0|1 -> SIL_IR_ENABLE_YIELD (.yld0/.yld1).
  #      * Pressure-adaptive DXGI/NVAPI VRAM budget cap (SIL_VRAM_BUDGET_MB) on <=20 GB Macs
  #        (4096 MB on 8-12 GB, 8192 MB on 16 GB, 9216 MB on 18-20 GB; unset on >=24 GB).
  #    - Keep the three LLVM/AIR compiler overrides unset by default (opt-in via MW4_*=1).
  #    - Default drawables: 3 on all >=16 GB Macs (+8.3 MB at 1080p BGRA8; prevents
  #      the PresentMTL4 nextDrawable half-FPS deadlock whenever a player toggles
  #      native Metal 4 Frame Generation ON in-game); 2 on <=12 GB (8 GB) Macs when
  #      Frame Generation is off (3 if FG is explicitly active).
  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$mw4_ca_engine/lib/external/libd3dshared.dylib"
  case "${ca_mtl4:-${MW4_D3DM_MTL4:-1}}" in
    0) export D3DM_MTL4=0 ;;
    *) export D3DM_MTL4=1 ;;
  esac
  export D3DM_SUPPORT_DXR="${D3DM_SUPPORT_DXR:-0}"
  export D3DM_ENABLE_METALFX="${ca_mfx:-${MW4_METALFX:-1}}"
  export D3DM_NVNGX_PATH="C:\\windows\\system32"
  local bc_def=1 nan_def=1 pi_def=0 rgb32_def=1 rtz_def=1
  if [ "${MW4_D3DM_FAST_IR:-0}" = "1" ]; then
    bc_def=0; nan_def=0; pi_def=0; rgb32_def=0; rtz_def=0
  fi
  case "${MW4_D3DM_BOUNDS_CHECK:-}" in
    0|1) export D3DM_BOUNDS_CHECK="$MW4_D3DM_BOUNDS_CHECK" ;;
    *)   export D3DM_BOUNDS_CHECK="$bc_def" ;;
  esac
  case "${MW4_D3DM_SAMPLE_NAN_TO_ZERO:-}" in
    0|1) export D3DM_SAMPLE_NAN_TO_ZERO="$MW4_D3DM_SAMPLE_NAN_TO_ZERO" ;;
    *)   export D3DM_SAMPLE_NAN_TO_ZERO="$nan_def" ;;
  esac
  case "${MW4_D3DM_FLUSH_POS_INF_TO_NAN:-}" in
    0|1) export D3DM_FLUSH_POS_INF_TO_NAN="$MW4_D3DM_FLUSH_POS_INF_TO_NAN" ;;
    *)   export D3DM_FLUSH_POS_INF_TO_NAN="$nan_def" ;;
  esac
  case "${MW4_D3DM_POSITION_INVARIANCE:-}" in
    0|1) export D3DM_POSITION_INVARIANCE="$MW4_D3DM_POSITION_INVARIANCE" ;;
    *)   export D3DM_POSITION_INVARIANCE="$pi_def" ;;
  esac
  case "${MW4_D3DM_RGB32_TYPED_BUFFERS:-}" in
    0|1) export D3DM_SUPPORT_RGB32_TYPED_BUFFERS="$MW4_D3DM_RGB32_TYPED_BUFFERS" ;;
    *)   export D3DM_SUPPORT_RGB32_TYPED_BUFFERS="$rgb32_def" ;;
  esac
  local mw4_mlc="${MW4_D3DM_MIN_LOD_CLAMP:-${D3DM_MIN_LOD_CLAMP:-}}"
  case "$mw4_mlc" in
    0|1) export D3DM_MIN_LOD_CLAMP="$mw4_mlc" ;;
    *)   unset D3DM_MIN_LOD_CLAMP ;;
  esac
  # Resolve MW4 runtime correctness hooks under eff_mw4_rt=1 (NOT eff_m4_opt=1)
  # so MW4_METAL4_OPT=0 keeps Fix A/B/C armed on verified GPTK builds while
  # missing/mismatched libmetalirconverter.dylib arm64 LC_UUID fails closed cleanly.
  local runtime_dylib="${kit:+${kit}/payload/mw4/libmw4-runtime-arm64.dylib}"
  local mw4_ir_conv="" mw4_ir_uuid="" mw4_ir_hooks_ok=0 _ir_cand=""
  for _ir_cand in \
    "${mw4_ca_engine:-}/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib" \
    "${mw4_ca_engine:-}/lib/external/D3DMetal.framework/Versions/Current/Resources/libmetalirconverter.dylib" \
    "${mw4_ca_engine:-}/lib/external/D3DMetal.framework/Versions/A/Resources/libmetalirconverter.dylib"; do
    if [ -n "${mw4_ca_engine:-}" ] && [ -f "$_ir_cand" ]; then
      mw4_ir_conv="$_ir_cand"
      break
    fi
  done
  if [ -n "$mw4_ir_conv" ] && [ -x /usr/bin/perl ]; then
    mw4_ir_uuid=$(PERL5LIB= PERL5OPT= /usr/bin/perl -e '
      use strict; use warnings;
      my $p = $ARGV[0] // exit 0;
      open my $fh, "<", $p or exit 0;
      binmode $fh;
      my $fsz = (stat($fh))[7];
      exit 0 unless defined $fsz && $fsz >= 32;
      my $hdr; read($fh, $hdr, 8) == 8 or exit 0;
      my ($be_m, $be_n) = unpack("NN", $hdr);
      my $off = 0;
      my $slice_sz = $fsz;
      if ($be_m == 0xCAFEBABE || $be_m == 0xCAFEBABF) {
        exit 0 if $be_n == 0 || $be_n > 32;
        my $esz = ($be_m == 0xCAFEBABF) ? 32 : 20;
        my $hdr_end = 8 + $be_n * $esz;
        exit 0 if $hdr_end > $fsz;
        my $found = 0;
        for (1 .. $be_n) {
          my $e; read($fh, $e, $esz) == $esz or exit 0;
          my ($cpu, $sub, $so, $ssz) = ($be_m == 0xCAFEBABF)
            ? (unpack("NNQ>Q>", $e))[0, 1, 2, 3]
            : (unpack("NNNN", $e))[0, 1, 2, 3];
          if ($cpu == 0x0100000C && (($sub & 0x00FFFFFF) != 2)) {
            exit 0 if $so < $hdr_end || $so > $fsz;
            exit 0 if $ssz < 32 || $ssz > $fsz - $so;
            $off = $so;
            $slice_sz = $ssz;
            $found = 1;
            last;
          }
        }
        exit 0 unless $found;
      }
      seek($fh, $off, 0) or exit 0;
      my $mh; read($fh, $mh, 32) == 32 or exit 0;
      my ($magic, $cpu, $sub, undef, $ncmds, $szcmds) = unpack("VVVVVV", $mh);
      exit 0 unless $magic == 0xFEEDFACF && $cpu == 0x0100000C && (($sub & 0x00FFFFFF) != 2);
      exit 0 unless $szcmds > 0 && $szcmds <= 1048576 && $szcmds <= $slice_sz - 32;
      my $cmds; read($fh, $cmds, $szcmds) == $szcmds or exit 0;
      my $pos = 0;
      for (1 .. $ncmds) {
        last if $pos + 8 > $szcmds;
        my ($cmd, $csz) = unpack("VV", substr($cmds, $pos, 8));
        last if $csz < 8 || $pos + $csz > $szcmds;
        if ($cmd == 0x1B && $csz == 24) {
          printf "%02X%02X%02X%02X-%02X%02X-%02X%02X-%02X%02X-%02X%02X%02X%02X%02X%02X\n", unpack("C16", substr($cmds, $pos + 8, 16));
          exit 0;
        }
        $pos += $csz;
      }
    ' "$mw4_ir_conv" 2>/dev/null || true)
    case "$mw4_ir_uuid" in
      # Verified Apple GPTK 4.0b4 libmetalirconverter.dylib arm64 LC_UUID
      # (must match allowlist in kit/tools/mw4-runtime-arm64.c Hooks 8 & 9).
      2C8A7377-716C-33F7-9B43-A553F437692A) mw4_ir_hooks_ok=1 ;;
    esac
  fi
  local eff_mw4_rt=0 eff_m4_opt=0 eff_stage_bc=0 eff_sbm_tag="" eff_snm_tag="" eff_rm="" eff_vram_cap="" eff_cap_fix=0 eff_eft_w3d=0 eff_fog_san=0 eff_water_unalias=0
  if [ "${MW4_RUNTIME_GUARD:-1}" != 0 ] && [ "${MW4_RUNTIME_ARM64:-1}" != 0 ] &&
     { [ -z "${kit:-}" ] || [ -f "$runtime_dylib" ]; }; then
    eff_mw4_rt=1
    eff_cap_fix=1
    local raw_cap_fix="${MW4_CAP_FIX:-${SIL_CAP_FIX:-}}"
    case "$raw_cap_fix" in
      0)
        eff_cap_fix=0
        export SIL_CAP_FIX=0
        ;;
      1)
        eff_cap_fix=1
        export SIL_CAP_FIX=1
        ;;
      *)
        unset SIL_CAP_FIX
        ;;
    esac
    if [ "$mw4_ir_hooks_ok" = 1 ]; then
      local raw_eft_w3d="${MW4_EFT_W3D_FIX:-${SIL_EFT_W3D_FIX:-1}}"
      case "$raw_eft_w3d" in
        0|off|OFF|disabled|DISABLED) eff_eft_w3d=0 ;;
        *)                           eff_eft_w3d=1 ;;
      esac
      local raw_fog_san="${MW4_FOG_SAN_FIX:-${SIL_FOG_SAN_FIX:-1}}"
      case "$raw_fog_san" in
        0|off|OFF|disabled|DISABLED) eff_fog_san=0 ;;
        *)                           eff_fog_san=1 ;;
      esac
    else
      eff_eft_w3d=0
      eff_fog_san=0
      if [ -n "${mw4_log:-}" ] && [ ! -L "$mw4_log" ]; then
        printf '%s WARNING: libmetalirconverter.dylib arm64 LC_UUID (%s) did not match verified GPTK 4.0b4 allowlist (2C8A7377-716C-33F7-9B43-A553F437692A); Hook 8 (eft) and Hook 9 (fsan) disabled and .eft2/.fsan1 omitted\n' \
          "$(date +%FT%T)" "${mw4_ir_uuid:-missing}" >> "$mw4_log" 2>/dev/null || true
      fi
    fi
    export SIL_EFT_W3D_FIX="$eff_eft_w3d"
    export SIL_FOG_SAN_FIX="$eff_fog_san"
    local raw_water_unalias="${MW4_WATER_UNALIAS:-${SIL_WATER_UNALIAS:-auto}}"
    case "$raw_water_unalias" in
      0|off|OFF|disabled|DISABLED)
        eff_water_unalias="0"
        ;;
      msaa|MSAA)
        eff_water_unalias="msaa"
        ;;
      1|on|ON|all|ALL|full|FULL)
        eff_water_unalias="1"
        ;;
      *)
        if [ "${mem_gb:-16}" -ge 24 ] 2>/dev/null; then
          eff_water_unalias="1"
        else
          eff_water_unalias="msaa"
        fi
        ;;
    esac
    export MW4_WATER_UNALIAS="$eff_water_unalias"
    if [ "${MW4_METAL4_OPT:-1}" != 0 ] && [ "${SIL_METAL4_OPT:-1}" != 0 ]; then
      eff_m4_opt=1
      local mw4_uat="${MW4_IR_UNALIGNED_TYPED:-${SIL_IR_UNALIGNED_TYPED:-}}"
      case "$mw4_uat" in
        0|1) export SIL_IR_UNALIGNED_TYPED="$mw4_uat" ;;
        *)   unset SIL_IR_UNALIGNED_TYPED ;;
      esac
      local mw4_rsc="${MW4_IR_REDUCE_SINCOS:-${SIL_IR_REDUCE_SINCOS:-}}"
      case "$mw4_rsc" in
        0|1) export SIL_IR_REDUCE_SINCOS="$mw4_rsc" ;;
        *)   unset SIL_IR_REDUCE_SINCOS ;;
      esac
      local mw4_ffn="${MW4_IR_FLUSH_FRAG_NAN:-${SIL_IR_FLUSH_FRAG_NAN:-1}}"
      case "$mw4_ffn" in
        0|1) export SIL_IR_FLUSH_FRAG_NAN="$mw4_ffn" ;;
        *)   unset SIL_IR_FLUSH_FRAG_NAN ;;
      esac
      local mw4_yld="${MW4_IR_ENABLE_YIELD:-${SIL_IR_ENABLE_YIELD:-}}"
      case "$mw4_yld" in
        0|1) export SIL_IR_ENABLE_YIELD="$mw4_yld" ;;
        *)   unset SIL_IR_ENABLE_YIELD ;;
      esac
      declare -F sil_dx12_norm_mask >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/dx12-common.sh" ] || . "$kit/tools/dx12-common.sh"
      local raw_coh="${MW4_IR_COHERENT_MASK:-${SIL_IR_COHERENT_MASK:-}}"
      case "$raw_coh" in
        ""|off|OFF|0|unset|UNSET|auto|AUTO|disabled|DISABLED)
          unset SIL_IR_COHERENT_MASK MW4_IR_COHERENT_MASK
          ;;
        *)
          export SIL_IR_COHERENT_MASK="$raw_coh"
          ;;
      esac
      local mw4_isn="${MW4_IR_SAMPLE_NAN:-${SIL_IR_SAMPLE_NAN:-}}"
      case "$mw4_isn" in
        0|1) export SIL_IR_SAMPLE_NAN="$mw4_isn" ;;
        *)   unset SIL_IR_SAMPLE_NAN ;;
      esac
      local mw4_ilb="${MW4_IR_LOD_BIAS:-${SIL_IR_LOD_BIAS:-}}"
      case "$mw4_ilb" in
        0|1) export SIL_IR_LOD_BIAS="$mw4_ilb" ;;
        *)   unset SIL_IR_LOD_BIAS ;;
      esac
      local raw_csm="${MW4_IR_COMPAT_SET_MASK:-${SIL_IR_COMPAT_SET_MASK:-}}"
      case "$raw_csm" in
        ""|off|OFF|unset|UNSET|auto|AUTO) unset SIL_IR_COMPAT_SET_MASK ;;
        *) export SIL_IR_COMPAT_SET_MASK="$raw_csm" ;;
      esac
      local raw_vram_mb=""
      if [ -n "${MW4_VRAM_BUDGET_MB:-}" ]; then
        raw_vram_mb="$MW4_VRAM_BUDGET_MB"
      elif [ -n "${SIL_VRAM_BUDGET_MB:-}" ]; then
        raw_vram_mb="$SIL_VRAM_BUDGET_MB"
      elif [ "${mem_gb:-16}" -le 12 ] 2>/dev/null; then
        raw_vram_mb="4096"
      elif [ "${mem_gb:-16}" -le 16 ] 2>/dev/null; then
        raw_vram_mb="8192"
      elif [ "${mem_gb:-16}" -le 20 ] 2>/dev/null; then
        raw_vram_mb="9216"
      fi
      case "$raw_vram_mb" in
        ""|0|off|OFF|none|NONE|*[!0-9]*)
          eff_vram_cap=""
          unset SIL_VRAM_BUDGET_MB MW4_VRAM_BUDGET_MB
          ;;
        *)
          if [ "$raw_vram_mb" -ge 2048 ] && [ "$raw_vram_mb" -le 131072 ]; then
            eff_vram_cap="$raw_vram_mb"
            export SIL_VRAM_BUDGET_MB="$eff_vram_cap"
          else
            eff_vram_cap=""
            unset SIL_VRAM_BUDGET_MB MW4_VRAM_BUDGET_MB
          fi
          ;;
      esac
      local raw_stage_bc="${MW4_STAGE_BC:-${SIL_STAGE_BC:-1}}"
      local raw_bc_mask="${MW4_BC_STAGE_MASK:-${SIL_BC_STAGE_MASK:-}}"
      case "$raw_bc_mask" in
        off|OFF|unset|UNSET) raw_stage_bc=0; raw_bc_mask="" ;;
        auto|AUTO)           raw_bc_mask="" ;;
      esac
      if [ "$D3DM_BOUNDS_CHECK" = 1 ] && [ "$raw_stage_bc" != 0 ]; then
        eff_stage_bc=1
        export SIL_BC_STAGE_MASK="${raw_bc_mask:-0x100}"
        eff_sbm_tag=$(sil_dx12_norm_mask "$SIL_BC_STAGE_MASK" sbm)
        [ -n "$eff_sbm_tag" ] || eff_sbm_tag="100"
      else
        unset SIL_BC_STAGE_MASK MW4_BC_STAGE_MASK
      fi
      local raw_snm="${MW4_SAMPLE_NAN_STAGE_MASK:-${SIL_SAMPLE_NAN_STAGE_MASK:-}}"
      case "$raw_snm" in
        off|OFF|unset|UNSET|disabled|DISABLED)
          unset SIL_SAMPLE_NAN_STAGE_MASK MW4_SAMPLE_NAN_STAGE_MASK
          ;;
        ""|auto|AUTO)
          if [ "$D3DM_SAMPLE_NAN_TO_ZERO" = 1 ] && [ "${chip_gen:-0}" -ge 1 ] 2>/dev/null && [ "${chip_gen:-0}" -le 4 ] 2>/dev/null; then
            export SIL_SAMPLE_NAN_STAGE_MASK="0x100"
            eff_snm_tag=$(sil_dx12_norm_mask "$SIL_SAMPLE_NAN_STAGE_MASK" stage3)
            [ -n "$eff_snm_tag" ] || eff_snm_tag="100"
          else
            unset SIL_SAMPLE_NAN_STAGE_MASK MW4_SAMPLE_NAN_STAGE_MASK
          fi
          ;;
        *)
          export SIL_SAMPLE_NAN_STAGE_MASK="$raw_snm"
          eff_snm_tag=$(sil_dx12_norm_mask "$SIL_SAMPLE_NAN_STAGE_MASK" stage3)
          ;;
      esac
    else
      unset SIL_BC_STAGE_MASK MW4_BC_STAGE_MASK SIL_SAMPLE_NAN_STAGE_MASK MW4_SAMPLE_NAN_STAGE_MASK SIL_IR_UNALIGNED_TYPED SIL_IR_REDUCE_SINCOS SIL_IR_FLUSH_FRAG_NAN SIL_IR_ENABLE_YIELD SIL_IR_COHERENT_MASK MW4_IR_COHERENT_MASK SIL_IR_SAMPLE_NAN SIL_IR_LOD_BIAS SIL_IR_COMPAT_SET_MASK SIL_VRAM_BUDGET_MB MW4_VRAM_BUDGET_MB
    fi
    # Leave SIL_MTLFX_REACTIVE_MODE unset by default so Apple's native mode 2
    # (BiasCurrentColorMask) stays active (stops horizon black/white diagonal zebra
    # stripes). Honor explicit MW4_MTLFX_REACTIVE_MODE / SIL_MTLFX_REACTIVE_MODE (0|1|2).
    if [ "$D3DM_ENABLE_METALFX" = 1 ]; then
      local raw_rm="${MW4_MTLFX_REACTIVE_MODE:-${SIL_MTLFX_REACTIVE_MODE:-}}"
      case "$raw_rm" in
        0|1|2)
          eff_rm="$raw_rm"
          export SIL_MTLFX_REACTIVE_MODE="$eff_rm"
          ;;
        *)
          eff_rm=""
          unset SIL_MTLFX_REACTIVE_MODE
          ;;
      esac
    else
      eff_rm=""
      unset SIL_MTLFX_REACTIVE_MODE
    fi
  else
    eff_eft_w3d=0
    eff_fog_san=0
    eff_water_unalias=0
    unset SIL_BC_STAGE_MASK MW4_BC_STAGE_MASK SIL_SAMPLE_NAN_STAGE_MASK MW4_SAMPLE_NAN_STAGE_MASK SIL_MTLFX_REACTIVE_MODE SIL_CAP_FIX SIL_EFT_W3D_FIX SIL_FOG_SAN_FIX MW4_WATER_UNALIAS SIL_IR_UNALIGNED_TYPED SIL_IR_REDUCE_SINCOS SIL_IR_FLUSH_FRAG_NAN SIL_IR_ENABLE_YIELD SIL_IR_COHERENT_MASK MW4_IR_COHERENT_MASK SIL_IR_SAMPLE_NAN SIL_IR_LOD_BIAS SIL_IR_COMPAT_SET_MASK SIL_VRAM_BUDGET_MB MW4_VRAM_BUDGET_MB
  fi
  # Default D3DM_FORCE_RTZ_TEXWRITE=1 across ALL Apple Silicon chips (M1-M5+; verified
  # in AGXCompilerCore field_7d8=1 across G13/G14/Gen6(G15)/HAL200(G16)/HAL300(G17),
  # so getTextureWriteRTZMode returns mode 1 free HW RTZ with zero SW F16 clamp on all
  # M1-M5). Explicit MW4_D3DM_FORCE_RTZ_TEXWRITE=1|0|off (or MW4_D3DM_FAST_IR=1) always
  # overrides with .rtz0/.rtz1 cache isolation.
  local mw4_rtz="${MW4_D3DM_FORCE_RTZ_TEXWRITE:-${D3DM_FORCE_RTZ_TEXWRITE:-}}"
  case "$mw4_rtz" in
    0|1) export D3DM_FORCE_RTZ_TEXWRITE="$mw4_rtz" ;;
    off|OFF|unset|UNSET) unset D3DM_FORCE_RTZ_TEXWRITE ;;
    *)
      if [ "$rtz_def" = "1" ]; then
        export D3DM_FORCE_RTZ_TEXWRITE=1
      else
        unset D3DM_FORCE_RTZ_TEXWRITE
      fi
      ;;
  esac
  if [ -n "${MW4_D3DM_EXE_OVERRIDE:-}" ]; then
    export D3DM_EXE_OVERRIDE="$MW4_D3DM_EXE_OVERRIDE"
  elif [ "$eff_m4_opt" = 1 ]; then
    export D3DM_EXE_OVERRIDE="MW4-native-opt"
  else
    export D3DM_EXE_OVERRIDE="gotg.exe"
  fi
  if [ "${MW4_AIR_DISCARD_NORETURN:-0}" != 0 ]; then export AIR_DISCARD_FRAGMENT_NORETURN="$MW4_AIR_DISCARD_NORETURN"; else unset AIR_DISCARD_FRAGMENT_NORETURN; fi
  if [ "${MW4_METALFE_REASSOCIATE:-0}" != 0 ]; then export METALFE_EARLY_REASSOCIATE="$MW4_METALFE_REASSOCIATE"; else unset METALFE_EARLY_REASSOCIATE; fi
  if [ "${MW4_AGX3_HOIST:-0}" != 0 ]; then export LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF="$MW4_AGX3_HOIST"; else unset LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF; fi
  local ca_cache_tag="mtl${D3DM_MTL4}.bc${D3DM_BOUNDS_CHECK}"
  if [ "$eff_stage_bc" = 1 ]; then
    ca_cache_tag="${ca_cache_tag}.sbm${eff_sbm_tag}"
  fi
  ca_cache_tag="${ca_cache_tag}.nan${D3DM_SAMPLE_NAN_TO_ZERO}${D3DM_FLUSH_POS_INF_TO_NAN}"
  if [ -n "$eff_snm_tag" ]; then
    ca_cache_tag="${ca_cache_tag}.snm${eff_snm_tag}"
  fi
  ca_cache_tag="${ca_cache_tag}.pi${D3DM_POSITION_INVARIANCE}.rgb${D3DM_SUPPORT_RGB32_TYPED_BUFFERS}"
  case "${D3DM_FORCE_RTZ_TEXWRITE:-}" in 0|1) ca_cache_tag="${ca_cache_tag}.rtz${D3DM_FORCE_RTZ_TEXWRITE}" ;; esac
  case "${D3DM_MIN_LOD_CLAMP:-}" in 0|1) ca_cache_tag="${ca_cache_tag}.mlc${D3DM_MIN_LOD_CLAMP}" ;; esac
  case "${D3DM_LOD_BIAS:-}" in 0|1) ca_cache_tag="${ca_cache_tag}.ldb${D3DM_LOD_BIAS}" ;; esac
  if [ "$eff_mw4_rt" = 1 ]; then
    case "${SIL_IR_UNALIGNED_TYPED:-}" in 0|1) ca_cache_tag="${ca_cache_tag}.uat${SIL_IR_UNALIGNED_TYPED}" ;; esac
    case "${SIL_IR_REDUCE_SINCOS:-}" in 0|1) ca_cache_tag="${ca_cache_tag}.rsc${SIL_IR_REDUCE_SINCOS}" ;; esac
    case "${SIL_IR_FLOAT_TO_UNORM:-}" in 0|1) ca_cache_tag="${ca_cache_tag}.ftu${SIL_IR_FLOAT_TO_UNORM}" ;; esac
    case "${SIL_IR_FLUSH_FRAG_NAN:-}" in 0|1) ca_cache_tag="${ca_cache_tag}.ffn${SIL_IR_FLUSH_FRAG_NAN}" ;; esac
    case "${SIL_IR_ENABLE_YIELD:-}" in 0|1) ca_cache_tag="${ca_cache_tag}.yld${SIL_IR_ENABLE_YIELD}" ;; esac
    case "${SIL_IR_SAMPLE_NAN:-}" in 0|1) ca_cache_tag="${ca_cache_tag}.isn${SIL_IR_SAMPLE_NAN}" ;; esac
    case "${SIL_IR_LOD_BIAS:-}" in 0|1) ca_cache_tag="${ca_cache_tag}.ilb${SIL_IR_LOD_BIAS}" ;; esac
    local eff_compat_stage_active=0
    if [ -n "${SIL_IR_COMPAT_SET_MASK:-}" ]; then
      local eff_csm_tag=""
      eff_csm_tag=$(sil_dx12_norm_mask "$SIL_IR_COMPAT_SET_MASK" compat_set)
      if [ -n "$eff_csm_tag" ] && [ "$eff_csm_tag" != "0" ]; then
        ca_cache_tag="${ca_cache_tag}.csm${eff_csm_tag}"
        eff_compat_stage_active=1
      fi
    fi
    if [ -n "${SIL_IR_COHERENT_MASK:-}" ]; then
      local eff_coh_tag=""
      eff_coh_tag=$(sil_dx12_norm_mask "$SIL_IR_COHERENT_MASK" stage)
      [ -n "$eff_coh_tag" ] && ca_cache_tag="${ca_cache_tag}.coh${eff_coh_tag}"
    fi
    if [ -n "${SIL_IR_COMPAT_CLEAR_MASK:-}" ]; then
      local eff_cm_tag=""
      eff_cm_tag=$(sil_dx12_norm_mask "$SIL_IR_COMPAT_CLEAR_MASK" compat)
      if [ -n "$eff_cm_tag" ] && [ "$eff_cm_tag" != "0" ]; then
        ca_cache_tag="${ca_cache_tag}.cm${eff_cm_tag}"
        eff_compat_stage_active=1
      fi
    fi
    if [ "$eff_compat_stage_active" = 1 ] && [ -n "${SIL_IR_COMPAT_STAGE_MASK:-}" ]; then
      local eff_cms_tag=""
      eff_cms_tag=$(sil_dx12_norm_mask "$SIL_IR_COMPAT_STAGE_MASK" stage3)
      case "$eff_cms_tag" in
        ""|1fe) ;;
        *) ca_cache_tag="${ca_cache_tag}.cms${eff_cms_tag}" ;;
      esac
    fi
    if [ "$eff_eft_w3d" = 1 ]; then
      ca_cache_tag="${ca_cache_tag}.eft2"
    fi
    if [ "$eff_fog_san" = 1 ]; then
      ca_cache_tag="${ca_cache_tag}.fsan1"
    fi
  fi
  if [ "${D3DM_EXE_OVERRIDE:-gotg.exe}" != "gotg.exe" ]; then
    local mw4_ov_tag=""
    mw4_ov_tag=$(printf '%s' "${D3DM_EXE_OVERRIDE:-}" | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9' | /usr/bin/cut -c1-24)
    ca_cache_tag="${ca_cache_tag}.ov${mw4_ov_tag:-none}"
  fi
  [ -n "${AIR_DISCARD_FRAGMENT_NORETURN:-}" ] && ca_cache_tag="${ca_cache_tag}.air1"
  [ -n "${METALFE_EARLY_REASSOCIATE:-}" ] && ca_cache_tag="${ca_cache_tag}.reassoc1"
  [ -n "${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-}" ] && ca_cache_tag="${ca_cache_tag}.hoist1"
  local mw4_gptk_tag=""
  if [ -n "${gptk4_ver:-}" ]; then
    mw4_gptk_tag=$(printf '%s' "${gptk4_ver#D3DMetal-}" | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9' | /usr/bin/cut -c1-16)
  fi
  if [ -n "$mw4_gptk_tag" ]; then
    ca_cache_tag="${ca_cache_tag}.g${mw4_gptk_tag}"
  fi
  local mw4_os_build=""
  if declare -F sil_dx12_os_build >/dev/null 2>&1; then
    mw4_os_build=$(sil_dx12_os_build MW4_OS_BUILD)
  else
    if [ "${MW4_OS_BUILD+x}" = x ]; then
      mw4_os_build="$MW4_OS_BUILD"
    else
      mw4_os_build=$(/usr/sbin/sysctl -n kern.osversion 2>/dev/null || true)
    fi
    mw4_os_build=$(printf '%s' "$mw4_os_build" | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9')
  fi
  if [ -n "$mw4_os_build" ]; then
    ca_cache_tag="${ca_cache_tag}.os${mw4_os_build}"
  fi
  export DIRHELPER_USER_DIR_SUFFIX="${MW4_CACHE_SUFFIX:-io.siliconium.mw4.crossarch.${ca_cache_tag}}"
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${MW4_HUD:-0}}"
  local mw4_eff_fg=0
  if [ "$D3DM_MTL4" = 1 ] && [ "$D3DM_ENABLE_METALFX" = 1 ]; then
    case "${ca_dlss_fg:-${MW4_DLSS_FG:-auto}}" in
      1) mw4_eff_fg=1 ;;
      0) mw4_eff_fg=0 ;;
      *)
        if [ "${gpu_tier:-1}" -ge 3 ] && [ "${mem_gb:-16}" -ge 24 ]; then
          mw4_eff_fg=1
        fi
        ;;
    esac
  fi
  local mw4_drawables=2
  if [ "${mem_gb:-16}" -ge 16 ] 2>/dev/null || [ "$mw4_eff_fg" = 1 ]; then
    mw4_drawables=3
  fi
  case "${MW4_CA_DRAWABLES:-}" in
    2|3) mw4_drawables="$MW4_CA_DRAWABLES" ;;
    *)
      case "${MW4_MAX_DRAWABLES:-}" in
        2|3) mw4_drawables="$MW4_MAX_DRAWABLES" ;;
      esac
      ;;
  esac
  export WINE_METAL_MAX_DRAWABLES="$mw4_drawables"
  [ -x "$gpctl" ] && "$gpctl" game-mode set on >/dev/null 2>&1 || true

  mw4_prune_stale_metal_caches "$DIRHELPER_USER_DIR_SUFFIX" "$mw4_os_build" "$mw4_gptk_tag"
  mw4_sync_shadercache "$mw4_log"

  local eff_maxfps="${STEAM_MW4_MAXFPS:-${MW4_MAX_FPS:-${MAXFPS:-}}}"
  sil_dx12_apply_maxfps "$eff_maxfps"

  # Collect launch args dynamically from !start_sp26.bat
  local launch_args=() arg_line
  while IFS= read -r arg_line; do
    [ -n "$arg_line" ] && launch_args+=("$arg_line")
  done < <(mw4_detect_launch_args "$mw4_dir")
  if [ -n "${GAME_ARGS:-}" ]; then
    # shellcheck disable=SC2206
    launch_args+=($GAME_ARGS)
  fi

  local mtl_ver=3
  [ "$D3DM_MTL4" = 1 ] && mtl_ver=4
  local ctrl_summary
  ctrl_summary=$(sil_ca_controller_log_summary "$mw4_ca_engine")
  local eff_reflex=1 eff_mic=0
  if [ "${MW4_REFLEX_SLEEP:-1}" = 0 ] || [ "${SIL_REFLEX_SLEEP:-1}" = 0 ]; then eff_reflex=0; fi
  if [ "${MW4_MIC_CAPTURE:-0}" = 1 ]; then eff_mic=1; fi

  local reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
  local sc_dylib="$kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
  local ca_nop_dylib="$kit/payload/bo6/libbo6-crossarch-arm64.dylib"
  local eff_sc_cap="${MW4_MTL_CACHE_CAP_GB:-${SIL_MTL_CACHE_CAP_GB:-4}}"
  local eff_oodle="${MW4_OODLE_JIT:-${SIL_OODLE_JIT:-1}}"
  local eff_bink_jit="${MW4_BINK_JIT:-${SIL_BINK_JIT:-1}}"
  local eff_reflex_jit="${MW4_REFLEX_JIT:-${SIL_REFLEX_JIT:-0}}"
  local eff_reflex_jit_depth="${MW4_REFLEX_JIT_DEPTH:-${SIL_REFLEX_JIT_DEPTH:-}}"
  local eff_reflex_metal_tap=""
  if [ "$eff_reflex_jit" = "0" ]; then
    eff_reflex_metal_tap="${MW4_REFLEX_METAL_TAP:-${SIL_REFLEX_METAL_TAP:-0}}"
  else
    eff_reflex_metal_tap="${MW4_REFLEX_METAL_TAP:-${SIL_REFLEX_METAL_TAP:-}}"
    [ -n "$eff_reflex_jit_depth" ] || eff_reflex_jit_depth="1"
  fi
  export SIL_REFLEX_JIT="$eff_reflex_jit"
  if [ -n "$eff_reflex_jit_depth" ]; then
    export SIL_REFLEX_JIT_DEPTH="$eff_reflex_jit_depth"
  else
    unset SIL_REFLEX_JIT_DEPTH
  fi
  if [ -n "$eff_reflex_metal_tap" ]; then
    export SIL_REFLEX_METAL_TAP="$eff_reflex_metal_tap"
  else
    unset SIL_REFLEX_METAL_TAP
  fi
  local use_sc=0 use_bo6_ca=0
  local mw4_dyld="${DYLD_INSERT_LIBRARIES:-}"
  # Invariant #13: when libbo6-crossarch-arm64.dylib is active on gptk4b4 ABI
  # (SIL_BO6_CA_ACTIVE=1), OMIT standalone libdx12-reflex-sleep-arm64.dylib because
  # libbo6-crossarch-arm64.dylib embeds Reflex sleep + CoreAudio mic suppression.
  # Opt-out MW4_BO6_CA=0 cleanly falls back to standalone libdx12-reflex-sleep-arm64.dylib.
  if [ "${MW4_BO6_CA:-1}" != "0" ] && [ "${MW4_CROSSARCH_NOP:-1}" != "0" ] &&
     [ -f "$ca_nop_dylib" ] && [ "${mw4_ca_abi:-}" = "gptk4b4" ]; then
    use_bo6_ca=1
    export SIL_BO6_CA_ACTIVE=1
    mw4_dyld="${mw4_dyld:+${mw4_dyld}:}$ca_nop_dylib"
  else
    unset SIL_BO6_CA_ACTIVE
    if [ -f "$reflex_dylib" ] && { [ "$eff_reflex" = 1 ] || [ "$eff_mic" = 0 ]; }; then
      mw4_dyld="${mw4_dyld:+${mw4_dyld}:}$reflex_dylib"
    fi
  fi
  # Inject libmw4-runtime-arm64.dylib on sp26-cod.exe ONLY (D3DMetal IR hooks,
  # VRAM budget cap Hook 5, MetalFX reactive mask, Direct Scanout; disables
  # overlapping Wine hooks automatically when SIL_BO6_CA_ACTIVE=1 per Inv #13).
  local eff_ds=0
  if [ "$eff_mw4_rt" = 1 ] && [ -n "$runtime_dylib" ] && [ -f "$runtime_dylib" ]; then
    mw4_dyld="${mw4_dyld:+${mw4_dyld}:}$runtime_dylib"
    if [ "${MW4_DIRECT_SCANOUT:-1}" != 0 ]; then eff_ds=1; fi
  fi
  # Inject libdx12-shader-cache-arm64.dylib on sp26-cod.exe ONLY (raises Apple's 1 GiB
  # Metal shader cache cap to 4 GiB default with >=10 GiB free-disk guard; opt-out via
  # MW4_MTL_CACHE_CAP_GB=0 or SIL_MTL_CACHE_CAP_GB=0).
  if [ "$eff_sc_cap" != "0" ] && [ "${SIL_MTL_CACHE_CAP_GB:-4}" != "0" ] && [ -f "$sc_dylib" ]; then
    use_sc=1
    mw4_dyld="${mw4_dyld:+${mw4_dyld}:}$sc_dylib"
  fi

  local game_debug="$WINEDEBUG"
  if [ "$game_debug" = -all ]; then game_debug="-all,err+virtual,err+seh"; fi
  if [ "${MW4_CONTROLLER_DEBUG:-0}" = "1" ]; then
    game_debug="${game_debug},+hid,+xinput"
  fi
  local prompts_bin="$kit/../../Helpers/MW4DialogueKeys"
  cd "$mw4_ca_prefix/drive_c/mw4" || die "Could not enter Modern Warfare 4 game folder."

  mw4_log_controller_diagnostics "$mw4_ca_prefix" "$mw4_log" "$ctrl_summary"

  if [ "$mem_gb" -le 12 ]; then
    step "Notice: ${mem_gb} GB unified memory detected; using low-RAM preset (VideoMemoryScale=0.55, drawables=${WINE_METAL_MAX_DRAWABLES}). Close browsers/heavy apps for best stability."
  fi

  local attempt=1 rc=0 launch_epoch=0 session_log=""
  while :; do
    session_log="$mw4_logs/$(date +%Y%m%dT%H%M%S)-crossarch-$$-a${attempt}.log"
    printf '%s\n' "--- $(date) Call of Duty: Modern Warfare 4 [Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 (${gptk4_ver}) + Metal ${mtl_ver} attempt=${attempt}] dir=$mw4_dir res=${target_res} retina=${mw4_retina_mode:-0} hw=M${chip_gen}/${chip_family:-Apple7}/${mem_gb}GB/${gpu_cores}gpu(s${gpu_score}/T${gpu_tier})/${pcores}p driver=${drv_name:-none} drv_host=${mw4_sc_drv_host:-0} metalfx=${D3DM_ENABLE_METALFX} mtl4=${D3DM_MTL4} bounds=${D3DM_BOUNDS_CHECK} sbm=${SIL_BC_STAGE_MASK:-off} nan=${D3DM_SAMPLE_NAN_TO_ZERO},${D3DM_FLUSH_POS_INF_TO_NAN} pi=${D3DM_POSITION_INVARIANCE} rgb32=${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-1} rtz=${D3DM_FORCE_RTZ_TEXWRITE:-def} snm=${SIL_SAMPLE_NAN_STAGE_MASK:-off} mlc=${D3DM_MIN_LOD_CLAMP:-def} ir=${SIL_IR_UNALIGNED_TYPED:-def},${SIL_IR_REDUCE_SINCOS:-def} ffn=${SIL_IR_FLUSH_FRAG_NAN:-def} yld=${SIL_IR_ENABLE_YIELD:-def} coh=${SIL_IR_COHERENT_MASK:-off} fastir=${MW4_D3DM_FAST_IR:-0} ov=${D3DM_EXE_OVERRIDE} llvm=${AIR_DISCARD_FRAGMENT_NORETURN:-0},${METALFE_EARLY_REASSOCIATE:-0},${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-0} dlss_fg=${ca_dlss_fg} refl=${MW4_REFLECTION_STAGES:-keep} lg=${MW4_LIGHTING_GUARD:-1} aim=${MW4_AIM_INPUT:-auto} ca=${use_bo6_ca:-0} abi=${mw4_ca_abi:-none} oodle=${eff_oodle:-0} bink=${eff_bink_jit:-0} vram_cap=${eff_vram_cap:-off} reflex=${eff_reflex} rjit=${eff_reflex_jit:-0} rtap=${eff_reflex_metal_tap:-def} mic=${eff_mic} rt=${eff_mw4_rt:-0} ds=${eff_ds:-0} rm=${eff_rm:-off} sc=${use_sc:-0} cap=${eff_cap_fix:-0} eft=${eff_eft_w3d:-0} fsan=${eff_fog_san:-0} wu=${eff_water_unalias:-0} drawables=${WINE_METAL_MAX_DRAWABLES} psolib=${mw4_psolib_count} hd=${MW4_HD_TEXTURES:-off} ${ctrl_summary} cache=${DIRHELPER_USER_DIR_SUFFIX} args=${launch_args[*]}" >> "$mw4_log"
    printf 'session log: %s\n' "$session_log" >> "$mw4_log"

    if [ "$attempt" = 1 ]; then
      step "Launching Call of Duty: Modern Warfare 4 (Native ARM64 CrossArchitecture + Apple GPTK 4 Metal ${mtl_ver})…"
    else
      step "Retrying Call of Duty: Modern Warfare 4 (attempt 2)…"
    fi

    rc=0
    launch_epoch=$(date +%s)
    if [ "${use_bo6_ca:-0}" = 1 ] && [ -n "$mw4_dyld" ]; then
      SIL_BO6_CA_ACTIVE=1 \
      BO6_CROSSARCH_NOP=1 \
      SIL_CROSSARCH_EXE="sp26-cod.exe" \
      SIL_CROSSARCH_ABI="${mw4_ca_abi:-}" \
      SIL_BO6_CA_ABI="${mw4_ca_abi:-}" \
      SIL_ASYNC_KEY_GUARD="${MW4_ASYNC_KEY_GUARD:-${SIL_ASYNC_KEY_GUARD:-1}}" \
      SIL_NTQIT_FAST="${MW4_NTQIT_FAST:-${SIL_NTQIT_FAST:-1}}" \
      SIL_CROSSARCH_SYSCALL_FAST="${MW4_SYSCALL_FAST:-${SIL_CROSSARCH_SYSCALL_FAST:-1}}" \
      SIL_CROSSARCH_RWX_ELIDE="${MW4_RWX_ELIDE:-${SIL_CROSSARCH_RWX_ELIDE:-1}}" \
      SIL_CROSSARCH_ALIGN_FAST="${MW4_ALIGN_FAST:-${SIL_CROSSARCH_ALIGN_FAST:-1}}" \
      SIL_CROSSARCH_ALIGN_JIT="${MW4_ALIGN_JIT:-${SIL_CROSSARCH_ALIGN_JIT:-1}}" \
      BO6_CA_FS_PROMOTE="${MW4_CA_FS_PROMOTE:-${BO6_CA_FS_PROMOTE:-1}}" \
      SIL_OODLE_JIT="${eff_oodle:-1}" \
      SIL_BINK_JIT="${eff_bink_jit:-1}" \
      BO6_BINK_FIX="${eff_bink_jit:-1}" \
      BO6_REFLEX_SLEEP="$eff_reflex" \
      MW4_REFLEX_SLEEP="$eff_reflex" SIL_REFLEX_SLEEP="$eff_reflex" \
      SIL_REFLEX_APP="mw4" \
      SIL_REFLEX_BOOST_ON_LL="${MW4_REFLEX_BOOST_ON_LL:-${SIL_REFLEX_BOOST_ON_LL:-1}}" \
      BO6_MIC_CAPTURE="$eff_mic" \
      SIL_MIC_CAPTURE="$eff_mic" \
      MW4_MIC_CAPTURE="$eff_mic" \
      BO6_PERF_TUNE="${perf_tune:-${MW4_PERF_TUNE:-1}}" \
      MW4_PERF_TUNE="${perf_tune:-${MW4_PERF_TUNE:-1}}" \
      SIL_MTL_CACHE_CAP_GB="${eff_sc_cap:-4}" \
      DYLD_INSERT_LIBRARIES="$mw4_dyld" \
      WINEDEBUG="$game_debug" "$wine_bin" "C:\\mw4\\${exe_rel}" "${launch_args[@]}" </dev/null > "$session_log" 2>&1 &
    elif [ -n "$mw4_dyld" ]; then
      SIL_REFLEX_EXE="sp26-cod.exe" SIL_REFLEX_APP="mw4" \
        MW4_REFLEX_SLEEP="$eff_reflex" SIL_REFLEX_SLEEP="$eff_reflex" \
        SIL_MTL_CACHE_CAP_GB="${eff_sc_cap:-4}" \
        MW4_MIC_CAPTURE="$eff_mic" SIL_MIC_CAPTURE="$eff_mic" \
        MW4_PERF_TUNE="${perf_tune:-${MW4_PERF_TUNE:-1}}" \
        DYLD_INSERT_LIBRARIES="$mw4_dyld" \
        WINEDEBUG="$game_debug" "$wine_bin" "C:\\mw4\\${exe_rel}" "${launch_args[@]}" </dev/null > "$session_log" 2>&1 &
    else
      WINEDEBUG="$game_debug" "$wine_bin" "C:\\mw4\\${exe_rel}" "${launch_args[@]}" </dev/null > "$session_log" 2>&1 &
    fi
    wine_pid=$!

    # The optional key labels run outside Wine and never receive input.
    if [ "${MW4_DIALOGUE_KEYS:-0}" = 1 ] && [ -x "$prompts_bin" ]; then
      env -u DYLD_INSERT_LIBRARIES -u DIRHELPER_USER_DIR_SUFFIX -u MTL_HUD_ENABLED -u MTL_HUD_LOG_ENABLED \
        "$prompts_bin" --pid "$wine_pid" >> "$mw4_log" 2>&1 &
      prompts_pid=$!
    fi

    mw4_wait_for_game "$wine_pid" "$session_log" "$mtl_ver" "$attempt" || rc=$?
    wine_pid=""
    if [ -n "${prompts_pid:-}" ]; then
      kill -TERM "$prompts_pid" 2>/dev/null || true
      wait "$prompts_pid" 2>/dev/null || true
      prompts_pid=""
    fi
    printf 'exit rc=%s at %s (attempt=%s)\n' "$rc" "$(date)" "$attempt" >> "$mw4_log"

    if [ "$rc" = 75 ] && [ "$attempt" = 1 ] && [ "$mw4_cancelled" = 0 ]; then
      step "MW4 could not finish starting. Retrying once…"
      mw4_reap_crash_handlers
      if [ "$has_randgrid" = 1 ] && [ -n "$drv_name" ]; then
        WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
          "$wine_bin" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
        sleep 0.2
      fi
      mw4_stop_wineserver "$WINESERVER"
      mw4_clear_locks "$mw4_dir" "$sp26_dir"
      sleep 1
      mw4_start_wineserver
      if [ "$has_randgrid" = 1 ] && [ -n "$drv_name" ] && [ -n "$win_rg" ]; then
        WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
          mw4_start_randgrid "$wine_bin" "$mw4_log" "$drv_name" "$win_rg" || true
      fi
      attempt=2
      continue
    fi
    break
  done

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
  mw4_launch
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
