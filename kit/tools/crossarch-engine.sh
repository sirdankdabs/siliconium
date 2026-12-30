# Siliconium: Shared Wine 12 ARM64 CrossArchitecture + Apple GPTK 4 engine helpers.
# Sourced by bo7-kronos.sh, mw4.sh, mw19.sh, iw8mod.sh, bo6-crossarch.sh,
# and coldwar-crossarch.sh. Compatible with Bash 3.2 and `set -euo pipefail`.

SIL_CA_WINE_VERSION="wine-macfixes-11.23-build8-macos-arm64"
SIL_CA_WINE_URL="https://github.com/callumgare/wine-mac-builds/releases/download/${SIL_CA_WINE_VERSION}/${SIL_CA_WINE_VERSION}.tar.xz"
SIL_CA_WINE_SHA256="8c201d6b3f7967790c528579186efd4633e526f759dd956a9ab04cc3514352f9"

sil_ca_macos_version() {   # [override_env_name]
  local ov_var=${1:-}
  if [ -n "$ov_var" ] && [ -n "${!ov_var+x}" ]; then
    printf '%s\n' "${!ov_var}"
  else
    SYSTEM_VERSION_COMPAT=0 sw_vers -productVersion 2>/dev/null || echo "15.0"
  fi
}

sil_ca_macos_major() {   # [os_ver]
  local v=${1:-}
  [ -n "$v" ] || v=$(sil_ca_macos_version)
  v=${v%%.*}
  case "$v" in ''|*[!0-9]*) v=15 ;; esac
  printf '%s\n' "$v"
}

sil_ca_macos_is_27_3_plus() {   # [os_ver]
  local v=${1:-} re='^([0-9]+)\.([0-9]+)'
  [ -n "$v" ] || v=$(sil_ca_macos_version)
  v=${v#v}
  if [[ "$v" =~ $re ]]; then
    local maj=$((10#${BASH_REMATCH[1]})) min=$((10#${BASH_REMATCH[2]}))
    [ "$maj" -gt 27 ] || { [ "$maj" -eq 27 ] && [ "$min" -ge 3 ]; }
    return $?
  fi
  return 1
}

# Locate D3DMetal Mach-O binary inside either <gptk4_dir> or <D3DMetal.framework>.
sil_ca_gptk4_bin() {   # <gptk4_dir_or_fw>
  local p=${1:-} fw=""
  [ -n "$p" ] || return 0
  if [ -d "$p/D3DMetal.framework" ]; then
    fw="$p/D3DMetal.framework"
  else
    fw="$p"
  fi
  if [ -f "$fw/Versions/A/D3DMetal" ]; then
    printf '%s\n' "$fw/Versions/A/D3DMetal"
  elif [ -f "$fw/D3DMetal" ]; then
    printf '%s\n' "$fw/D3DMetal"
  fi
}

# Locate CrossArchitecture Mach-O binary inside either <gptk4_dir> or <CrossArchitecture.framework>.
sil_ca_gptk4_ca_bin() {   # <gptk4_dir_or_fw>
  local p=${1:-} fw=""
  [ -n "$p" ] || return 0
  if [ -d "$p/CrossArchitecture.framework" ]; then
    fw="$p/CrossArchitecture.framework"
  else
    fw="$p"
  fi
  if [ -s "$fw/Versions/A/CrossArchitecture" ]; then
    printf '%s\n' "$fw/Versions/A/CrossArchitecture"
  elif [ -s "$fw/CrossArchitecture" ]; then
    printf '%s\n' "$fw/CrossArchitecture"
  fi
}

# Read D3DMetal version string from VERSION file or binary PROJECT stamp.
# Drains strings output via awk (no early exit) so multi-MB binaries never SIGPIPE.
sil_ca_gptk4_version() {   # <gptk4_dir> [fallback]
  local gdir=${1:-} fallback=${2:-} bin="" detected=""
  if [ -f "$gdir/VERSION" ]; then
    tr -d '\r\n' < "$gdir/VERSION"
    printf '\n'
    return 0
  fi
  bin=$(sil_ca_gptk4_bin "$gdir")
  if [ -n "$bin" ] && [ -f "$bin" ]; then
    detected=$({ /usr/bin/strings "$bin" 2>/dev/null || true; } |
      awk '/PROJECT:D3DMetal-/ && !found { sub(/.*PROJECT:/, ""); print; found=1 }')
    if [ -n "$detected" ]; then
      printf '%s\n' "$detected"
      return 0
    fi
  fi
  if [ -n "$fallback" ]; then
    printf '%s\n' "$fallback"
  fi
  return 0
}

# Compare a D3DMetal version string against 4.0b4 -> prints older|exact|newer|unknown.
sil_ca_gptk4_compare_4_0b4() {   # <version>
  local v="${1:-}" ver_re='^([0-9]+)\.([0-9]+)(\.([0-9]+))?(([a-zA-Z]+)([0-9]+))?([-._].*)?$'
  local maj min patch pre tag pre_num
  v=${v#D3DMetal-}
  if ! [[ "$v" =~ $ver_re ]]; then
    printf 'unknown\n'
    return 0
  fi
  maj=$((10#${BASH_REMATCH[1]}))
  min=$((10#${BASH_REMATCH[2]}))
  patch=$((10#${BASH_REMATCH[4]:-0}))
  pre="${BASH_REMATCH[5]:-}"
  tag="${BASH_REMATCH[6]:-}"
  pre_num=$((10#${BASH_REMATCH[7]:-0}))
  if [ "$maj" -lt 4 ]; then printf 'older\n'; return 0; fi
  if [ "$maj" -gt 4 ] || [ "$min" -gt 0 ] || [ "$patch" -gt 0 ]; then printf 'newer\n'; return 0; fi
  if [ -z "$pre" ]; then printf 'newer\n'; return 0; fi
  case "$tag" in
    [bB])
      if [ "$pre_num" -lt 4 ]; then printf 'older\n'
      elif [ "$pre_num" -eq 4 ]; then printf 'exact\n'
      else printf 'newer\n'
      fi
      ;;
    [aA]) printf 'older\n' ;;
    [rR][cC]) printf 'newer\n' ;;
    *) printf 'unknown\n' ;;
  esac
}

# Verify macOS 27+ and imported Apple GPTK 4 CrossArchitecture runtime files.
# strict_dlls=1 (default): also requires CrossArchitecture binary, dxgi.dll, d3d12core.dll.
sil_ca_has_gptk4_crossarch() {   # <gptk4_dir> <overlay_path> [os_ver] [strict_dlls]
  local gdir=${1:-} ov=${2:-} os_ver=${3:-} strict=${4:-1}
  [ "$(sil_ca_macos_major "$os_ver")" -ge 27 ] &&
    [ -n "$(sil_ca_gptk4_bin "$gdir")" ] &&
    [ -d "$gdir/CrossArchitecture.framework" ] &&
    [ -f "$gdir/external/libd3dshared.dylib" ] &&
    [ -f "$gdir/wine/aarch64-unix/libcrossarchitecture.so" ] &&
    [ -f "$gdir/wine/aarch64-windows/libcrossarchitecture.dll" ] &&
    [ -f "$gdir/wine/aarch64-windows/d3d12.dll" ] &&
    [ -f "$ov" ] || return 1
  if [ "$strict" = 1 ]; then
    [ -n "$(sil_ca_gptk4_ca_bin "$gdir")" ] &&
      [ -f "$gdir/wine/aarch64-windows/dxgi.dll" ] &&
      [ -f "$gdir/wine/aarch64-windows/d3d12core.dll" ] || return 1
  fi
  return 0
}

# Verify nvngx-on-metalfx.dll in GPTK 4 (and optionally nvngx.dll + _nvngx.dll in sys32).
sil_ca_has_metalfx_dll() {   # <arch_subdir> <gptk4_dir> [sys32_dir]
  local arch=${1:-aarch64-windows} gdir=${2:-} s32=${3:-}
  [ -n "$gdir" ] && [ -s "$gdir/wine/$arch/nvngx-on-metalfx.dll" ] || return 1
  if [ -n "$s32" ]; then
    [ -s "$s32/nvngx.dll" ] && [ -s "$s32/_nvngx.dll" ] || return 1
  fi
  return 0
}

# Compute SHA-256 CrossArchitecture engine integrity signature from a header string
# plus one or more existing files hashed via sil_digest_files.
sil_ca_engine_sig() {   # <header_text> <file1> [file2 ...]
  local header=$1
  shift
  local f files=()
  if ! declare -F sil_digest_files >/dev/null 2>&1; then
    if [ -n "${kit:-}" ] && [ -f "$kit/tools/digest.sh" ]; then
      . "$kit/tools/digest.sh" || return 1
    else
      return 1
    fi
  fi
  for f in "$@"; do
    [ -n "$f" ] && [ -f "$f" ] && files+=("$f")
  done
  [ "${#files[@]}" -gt 0 ] || return 1
  {
    printf '%s' "$header"
    sil_digest_files "${files[@]}"
  } | /usr/bin/openssl dgst -sha256 -r | awk '{print $1}'
}

# Exclusive PID lock acquisition via macOS /usr/bin/shlock.
sil_ca_acquire_lock() {   # <lock_file> [err_msg]
  local lock=${1:-} msg=${2:-}
  [ -n "$lock" ] || return 1
  case "$lock" in */*) mkdir -p "${lock%/*}" || return 1 ;; esac
  if ! /usr/bin/shlock -p $$ -f "$lock"; then
    if [ -n "$msg" ] && declare -F die >/dev/null 2>&1; then
      die "$msg"
    fi
    return 1
  fi
  return 0
}

sil_ca_release_lock() {   # <lock_file>
  local lock=${1:-}
  [ -n "$lock" ] && [ ! -L "$lock" ] && rm -f "$lock" 2>/dev/null || true
}

# Atomic engine swap delegating to kit/tools/engine-swap.sh.
sil_ca_recover_engine() {   # <live_dir>
  local live=${1:-}
  if ! declare -F sil_recover_engine >/dev/null 2>&1; then
    [ -n "${kit:-}" ] && [ -f "$kit/tools/engine-swap.sh" ] && . "$kit/tools/engine-swap.sh"
  fi
  if declare -F sil_recover_engine >/dev/null 2>&1; then
    sil_recover_engine "$live"
  elif [ ! -e "$live" ] && [ -d "$live.old" ]; then
    mv "$live.old" "$live"
  fi
}

sil_ca_swap_engine() {   # <live_dir> <staged_dir> <marker_file> [loader_rel]
  local live=${1:-} staged=${2:-} marker=${3:-.sil-ca-sig} loader=${4:-bin/wine}
  if ! declare -F sil_replace_engine >/dev/null 2>&1; then
    [ -n "${kit:-}" ] && [ -f "$kit/tools/engine-swap.sh" ] && . "$kit/tools/engine-swap.sh"
  fi
  if declare -F sil_replace_engine >/dev/null 2>&1; then
    sil_replace_engine "$live" "$staged" "$marker" "$loader"
    return $?
  fi
  [ -s "$staged/$marker" ] && [ -x "$staged/$loader" ] || return 1
  sil_ca_recover_engine "$live" || return 1
  if [ -d "$live" ]; then
    rm -rf "$live.old" || return 1
    mv "$live" "$live.old" || return 1
  fi
  if ! mv "$staged" "$live"; then
    sil_ca_recover_engine "$live" || return 1
    return 1
  fi
  rm -rf "$live.old"
}

# Verify that an ARM64 CrossArchitecture engine's winebus.so was built with SDL2.
sil_ca_verify_winebus_sdl() {   # <engine_dir>
  local eng=${1:-}
  if ! declare -F sil_ca_winebus_has_sdl >/dev/null 2>&1; then
    if [ -n "${kit:-}" ] && [ -f "$kit/tools/crossarch-controllers.sh" ]; then
      . "$kit/tools/crossarch-controllers.sh"
    fi
  fi
  if declare -F sil_ca_winebus_has_sdl >/dev/null 2>&1; then
    sil_ca_winebus_has_sdl "$eng"
    return $?
  fi
  local wb="$eng/lib/wine/aarch64-unix/winebus.so"
  [ -f "$wb" ] || return 1
  { /usr/bin/strings "$wb" 2>/dev/null || true; } | grep -Fq 'SDL_Init'
}

# After applying crossarch-overlay.sh, restore stock SDL2 winebus.so if the
# overlay's winebus.so lacks SDL2 support.
sil_ca_restore_sdl_winebus() {   # <top_dir> <stock_backup_path>
  local top=${1:-} backup=${2:-}
  local wb="$top/lib/wine/aarch64-unix/winebus.so"
  [ -f "$backup" ] || return 0
  if ! sil_ca_verify_winebus_sdl "$top"; then
    rm -f "$wb"
    mv -f "$backup" "$wb"
  else
    rm -f "$backup"
  fi
}

# Compute a file's SHA-256 hex digest without assuming digest.sh is already sourced.
_sil_ca_sha256_file() {   # <file>
  local f=${1:-} out=""
  [ -n "$f" ] && [ -f "$f" ] || return 1
  if ! declare -F sil_digest_file >/dev/null 2>&1; then
    [ -n "${kit:-}" ] && [ -f "$kit/tools/digest.sh" ] && . "$kit/tools/digest.sh"
  fi
  if declare -F sil_digest_file >/dev/null 2>&1; then
    sil_digest_file "$f" 2>/dev/null || return 1
  elif out=$(/usr/bin/openssl dgst -sha256 -r "$f" 2>/dev/null) &&
       [[ "${out%% *}" =~ ^[0-9a-f]{64}$ ]]; then
    printf '%s\n' "${out%% *}"
  else
    out=$(/usr/bin/shasum -a 256 < "$f" 2>/dev/null) || return 1
    printf '%s\n' "${out%% *}"
  fi
}

# Shared CrossArchitecture Wine 12 base key: <wine_version>-<overlay_sha12>.
sil_ca_shared_base_key() {   # <wine_version> <overlay_path>
  local ver=${1:-$SIL_CA_WINE_VERSION} ov=${2:-} ov_sha="" clean_ver=""
  [ -n "$ver" ] || ver="$SIL_CA_WINE_VERSION"
  [ -n "$ov" ] && [ -f "$ov" ] || return 1
  clean_ver=$(printf '%s' "$ver" | LC_ALL=C tr -cd 'A-Za-z0-9._-')
  [ -n "$clean_ver" ] && [ "$clean_ver" != "." ] && [ "$clean_ver" != ".." ] || return 1
  ov_sha=$(_sil_ca_sha256_file "$ov") || return 1
  [[ "$ov_sha" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s-%s\n' "$clean_ver" "${ov_sha:0:12}"
}

# Shared base integrity signature: SHA-256 of crossarch-base-v1 + wine_sha256 + overlay_sha256.
sil_ca_shared_base_sig() {   # <wine_sha256> <overlay_path>
  local wine_sha=${1:-$SIL_CA_WINE_SHA256} ov=${2:-} ov_sha=""
  [ -n "$wine_sha" ] && [ -n "$ov" ] && [ -f "$ov" ] || return 1
  ov_sha=$(_sil_ca_sha256_file "$ov") || return 1
  [[ "$ov_sha" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf 'crossarch-base-v1\n%s\n%s\n' "$wine_sha" "$ov_sha" |
    /usr/bin/openssl dgst -sha256 -r | awk '{print $1}'
}

# Verify an immutable shared CrossArchitecture base directory is complete,
# non-symlinked, signature-verified, and preserves SDL2 winebus support.
sil_ca_shared_base_valid() {   # <base_dir> <expected_sig>
  local base_dir=${1:-} expected=${2:-}
  [ -n "$base_dir" ] && [ -n "$expected" ] || return 1
  [ ! -L "$base_dir" ] && [ -d "$base_dir" ] || return 1
  [ ! -L "$base_dir/.sil-base-sig" ] && [ -f "$base_dir/.sil-base-sig" ] || return 1
  [ "$(cat "$base_dir/.sil-base-sig" 2>/dev/null || true)" = "$expected" ] || return 1
  [ ! -L "$base_dir/bin" ] && [ ! -L "$base_dir/bin/wine" ] && [ -f "$base_dir/bin/wine" ] && [ -x "$base_dir/bin/wine" ] && [ ! -L "$base_dir/bin/wineserver" ] && [ -f "$base_dir/bin/wineserver" ] && [ -x "$base_dir/bin/wineserver" ] || return 1
  [ ! -L "$base_dir/lib" ] && [ ! -L "$base_dir/lib/wine" ] || return 1
  [ ! -L "$base_dir/lib/wine/aarch64-unix" ] && [ -d "$base_dir/lib/wine/aarch64-unix/wine.app" ] || return 1
  [ ! -L "$base_dir/lib/wine/aarch64-unix/ntdll.so" ] && [ -f "$base_dir/lib/wine/aarch64-unix/ntdll.so" ] || return 1
  [ ! -L "$base_dir/lib/wine/aarch64-unix/winebus.so" ] && [ -f "$base_dir/lib/wine/aarch64-unix/winebus.so" ] || return 1
  [ ! -L "$base_dir/lib/wine/aarch64-windows" ] && [ -d "$base_dir/lib/wine/aarch64-windows" ] || return 1
  [ ! -L "$base_dir/lib/wine/aarch64-windows/ntdll.dll" ] && [ -f "$base_dir/lib/wine/aarch64-windows/ntdll.dll" ] || return 1
  [ ! -L "$base_dir/lib/wine/aarch64-windows/kernel32.dll" ] && [ -f "$base_dir/lib/wine/aarch64-windows/kernel32.dll" ] || return 1
  if [ -e "$base_dir/lib/wine/i386-windows" ] || [ -L "$base_dir/lib/wine/i386-windows" ]; then
    [ ! -L "$base_dir/lib/wine/i386-windows" ] && [ -d "$base_dir/lib/wine/i386-windows" ] || return 1
  fi
  if [ -e "$base_dir/share" ] || [ -L "$base_dir/share" ]; then
    [ ! -L "$base_dir/share" ] && [ -d "$base_dir/share" ] || return 1
  fi
  sil_ca_verify_winebus_sdl "$base_dir" || return 1
  return 0
}

# Lock-free lookup of an existing verified shared base directory.
# Prints the canonical base path on stdout when valid; returns 1 otherwise.
sil_ca_find_shared_base() {   # <home_dir> <wine_version> <wine_sha256> <overlay_path>
  local h=${1:-} ver=${2:-$SIL_CA_WINE_VERSION} wsha=${3:-$SIL_CA_WINE_SHA256} ov=${4:-}
  local base_root="" key="" base_dir="" expected=""
  [ -n "$h" ] && [ ! -L "$h" ] && [ ! -L "$h/cache" ] || return 1
  base_root="$h/cache/crossarch-base"
  [ ! -L "$base_root" ] && [ -d "$base_root" ] || return 1
  key=$(sil_ca_shared_base_key "$ver" "$ov") || return 1
  expected=$(sil_ca_shared_base_sig "$wsha" "$ov") || return 1
  base_dir="$base_root/$key"
  sil_ca_shared_base_valid "$base_dir" "$expected" || return 1
  (cd -P -- "$base_dir" && pwd -P)
}

# Validate a per-game CrossArchitecture engine's deduplicated layout:
# - Rejects legacy full ~1.5 GB extractions (real non-symlink share/, GStreamer.framework, dxmt/)
#   so they automatically migrate to the shared base on next launch.
# - Rejects top-level symlinked engines, dangling symlinks, or invalid/missing shared base.
# - Accepts minimal stub engines created by offline unit tests (no share/GStreamer/dxmt
#   and no .sil-ca-base marker).
sil_ca_engine_layout_ok() {   # <engine_dir> <home_dir> <wine_version> <wine_sha256> <overlay_path>
  local eng=${1:-} h=${2:-} ver=${3:-$SIL_CA_WINE_VERSION} wsha=${4:-$SIL_CA_WINE_SHA256} ov=${5:-}
  local cur_key="" exp_key="" exp_sig="" base_dir="" p=""
  [ -n "$eng" ] && [ -d "$eng" ] && [ ! -L "$eng" ] || return 1
  for p in "$eng/share" "$eng/lib/GStreamer.framework" "$eng/lib/dxmt"; do
    if [ -d "$p" ] && [ ! -L "$p" ]; then
      return 1
    fi
    if [ -L "$p" ] && [ ! -d "$p" ]; then
      return 1
    fi
  done
  for _mod in ntdll.dll kernel32.dll; do
    if [ -L "$eng/lib/wine/aarch64-windows/$_mod" ] && [ ! -f "$eng/lib/wine/aarch64-windows/$_mod" ]; then
      return 1
    fi
  done
  if [ -f "$eng/.sil-ca-base" ] || [ -L "$eng/.sil-ca-base" ]; then
    [ ! -L "$eng/.sil-ca-base" ] || return 1
    [ -n "$h" ] && [ ! -L "$h" ] && [ ! -L "$h/cache" ] && [ ! -L "$h/cache/crossarch-base" ] && [ -d "$h/cache/crossarch-base" ] && [ -n "$ov" ] && [ -f "$ov" ] || return 1
    cur_key=$(cat "$eng/.sil-ca-base" 2>/dev/null || true)
    exp_key=$(sil_ca_shared_base_key "$ver" "$ov") || return 1
    [ -n "$cur_key" ] && [ "$cur_key" = "$exp_key" ] || return 1
    exp_sig=$(sil_ca_shared_base_sig "$wsha" "$ov") || return 1
    base_dir="$h/cache/crossarch-base/$cur_key"
    sil_ca_shared_base_valid "$base_dir" "$exp_sig" || return 1
  fi
  return 0
}

# Ensure the verified, pre-overlaid shared CrossArchitecture Wine 12 base exists under
# $home/cache/crossarch-base/<base_key>/ with shlock concurrency serialization, atomic
# swap, and stale recovery. Prints canonical base path on stdout; logs to stderr.
sil_ca_ensure_shared_base() (   # <home_dir> <tar_file> <wine_version> <wine_sha256> <overlay_path>
  set -euo pipefail
  local h=${1:-} tar_file=${2:-} ver=${3:-$SIL_CA_WINE_VERSION}
  local wsha=${4:-$SIL_CA_WINE_SHA256} ov=${5:-}
  local key="" expected="" top="" my_pid=""
  local ticks=0 max_ticks="${SIL_CA_BASE_LOCK_TICKS:-480}"

  [ -n "$h" ] && [ ! -L "$h" ] || return 1
  [ ! -L "$h/cache" ] || return 1
  [ -n "$ov" ] && [ -f "$ov" ] || return 1

  # Keep EXIT-trap variables non-local: Bash 3.2 unwinds locals before EXIT even in subshells.
  base_root="$h/cache/crossarch-base"
  key=$(sil_ca_shared_base_key "$ver" "$ov") || return 1
  expected=$(sil_ca_shared_base_sig "$wsha" "$ov") || return 1
  base_dir="$base_root/$key"
  lock_file="$base_root/.${key}.lock"
  stage=""
  lock_held=0

  # Lock-free fast path when shared base is already staged and verified.
  if [ ! -L "$base_root" ] && sil_ca_shared_base_valid "$base_dir" "$expected"; then
    (cd -P -- "$base_dir" && pwd -P)
    return 0
  fi

  mkdir -p "$h/cache" || return 1
  [ ! -L "$h/cache" ] && [ ! -L "$base_root" ] || return 1
  mkdir -p "$base_root" || return 1
  [ ! -L "$base_root" ] || return 1

  trap '
    if [ -n "${stage:-}" ] && [[ "$stage" == "$base_root"/crossarch-base-*.tmp.?????? ]]; then
      /bin/rm -rf "$stage"
    fi
    if [ "${lock_held:-0}" = 1 ] && [ -n "${lock_pid:-}" ] &&
       [ "$(/bin/cat "$lock_file" 2>/dev/null || true)" = "$lock_pid" ]; then
      sil_ca_release_lock "$lock_file"
    fi
  ' EXIT

  # Obtain the real enclosing subshell PID in Bash 3.2 (where $$ stays the root
  # shell PID): exec replaces the command-substitution shell with /bin/sh so
  # $PPID is this live subshell rather than a short-lived intermediate process.
  lock_pid=$(exec /bin/sh -c 'echo "$PPID"' 2>/dev/null) || return 1
  [[ "$lock_pid" =~ ^[0-9]+$ ]] && [ "$lock_pid" -gt 1 ] || return 1
  while ! /usr/bin/shlock -p "$lock_pid" -f "$lock_file"; do
    if [ "$ticks" -ge "$max_ticks" ]; then
      printf 'ERROR: Timed out waiting for shared CrossArchitecture Wine base lock.\n' >&2
      return 1
    fi
    sleep 0.25
    ticks=$((ticks + 1))
  done
  lock_held=1

  # Recover any interrupted prior swap, then re-verify in case a concurrent launch just finished.
  sil_ca_recover_engine "$base_dir" || return 1
  if sil_ca_shared_base_valid "$base_dir" "$expected"; then
    (cd -P -- "$base_dir" && pwd -P)
    return 0
  fi

  [ -n "$tar_file" ] && [ -f "$tar_file" ] || {
    printf 'ERROR: Missing ARM64 Wine archive for shared CrossArchitecture base.\n' >&2
    return 1
  }

  printf '==> %s\n' "Preparing shared Native ARM64 Wine 12 CrossArchitecture base (one-time)" >&2
  stage=$(mktemp -d "$base_root/crossarch-base-${key}.tmp.XXXXXX") || return 1
  /usr/bin/tar -xJf "$tar_file" -C "$stage" >&2 || return 1
  top=$(/usr/bin/find "$stage" -mindepth 1 -maxdepth 1 -type d -print -quit)
  [ -n "$top" ] && [ -d "$top/lib/wine/aarch64-unix/wine.app" ] || {
    printf 'ERROR: Extracted ARM64 Wine archive is missing wine.app.\n' >&2
    return 1
  }

  # Apply Siliconium's verified CrossArchitecture overlay once on the shared base,
  # preserving stock SDL2 winebus.so when the overlay lacks SDL2 support.
  cp -f "$top/lib/wine/aarch64-unix/winebus.so" "$stage/winebus.so.stock" 2>/dev/null || true
  /bin/bash "$kit/tools/crossarch-overlay.sh" "$ov" "$top" >&2 || return 1
  sil_ca_restore_sdl_winebus "$top" "$stage/winebus.so.stock"

  [ -x "$top/bin/wine" ] && [ -x "$top/bin/wineserver" ] || {
    printf 'ERROR: Shared CrossArchitecture base is missing Wine executables.\n' >&2
    return 1
  }
  /usr/bin/xattr -drs com.apple.quarantine "$top" 2>/dev/null || true
  printf '%s\n' "$expected" > "$top/.sil-base-sig" || return 1

  sil_ca_swap_engine "$base_dir" "$top" ".sil-base-sig" "bin/wine" >&2 || return 1
  /bin/rm -rf "$stage"
  stage=""
  (cd -P -- "$base_dir" && pwd -P)
)

# Materialize a lightweight per-game CrossArchitecture engine (~14-17 MB after GPTK 4)
# inside <stage_dir>/wine from an immutable shared base directory:
#   - Real per-game copies: bin/ (~740 KB) and lib/wine/aarch64-unix/ (~7.4 MB),
#     plus any caller-specified private_rel_paths (e.g. MW19's ntoskrnl.exe).
#   - Real directories with per-file symlinks: lib/wine/aarch64-windows/ and
#     lib/wine/i386-windows/ so GPTK 4 DLLs and game patches stay strictly per-game.
#   - Symlinks to canonical base paths: share/, lib/GStreamer.framework, lib/dxmt,
#     lib/*.dylib, LICENSES, BUILD-INFO.json, etc. (~1.47 GB deduplicated).
# Prints <stage_dir>/wine on stdout.
sil_ca_materialize_from_base() {   # <base_dir> <base_key> <stage_dir> [private_rel_paths...]
  local base_dir=${1:-} base_key=${2:-} stage_dir=${3:-}
  shift 3 || return 1
  local base_real="" top="" entry="" bn="" arch="" rel=""

  [ -n "$base_dir" ] && [ -d "$base_dir" ] && [ ! -L "$base_dir" ] || return 1
  [ -n "$base_key" ] && [ -n "$stage_dir" ] && [ -d "$stage_dir" ] && [ ! -L "$stage_dir" ] || return 1
  base_real=$(cd -P -- "$base_dir" && pwd -P) || return 1
  top="$stage_dir/wine"
  rm -rf "$top"
  mkdir -p "$top/bin" "$top/lib/external" "$top/lib/wine/aarch64-unix" "$top/lib/wine/aarch64-windows" || return 1
  if [ -d "$base_real/lib/wine/i386-windows" ]; then
    mkdir -p "$top/lib/wine/i386-windows" || return 1
  fi

  cp -Rp "$base_real/bin/." "$top/bin/" || return 1
  cp -Rp "$base_real/lib/wine/aarch64-unix/." "$top/lib/wine/aarch64-unix/" || return 1

  for entry in "$base_real"/*; do
    [ -e "$entry" ] || [ -L "$entry" ] || continue
    bn=${entry##*/}
    case "$bn" in
      bin|lib) continue ;;
    esac
    ln -s "$base_real/$bn" "$top/$bn" || return 1
  done

  for entry in "$base_real/lib"/*; do
    [ -e "$entry" ] || [ -L "$entry" ] || continue
    bn=${entry##*/}
    case "$bn" in
      external|wine) continue ;;
    esac
    ln -s "$base_real/lib/$bn" "$top/lib/$bn" || return 1
  done

  for entry in "$base_real/lib/wine"/*; do
    [ -e "$entry" ] || [ -L "$entry" ] || continue
    bn=${entry##*/}
    case "$bn" in
      aarch64-unix|aarch64-windows|i386-windows) continue ;;
    esac
    ln -s "$base_real/lib/wine/$bn" "$top/lib/wine/$bn" || return 1
  done

  for arch in aarch64-windows i386-windows; do
    [ -d "$base_real/lib/wine/$arch" ] || continue
    /usr/bin/find "$base_real/lib/wine/$arch" -mindepth 1 -maxdepth 1 -print0 |
      /usr/bin/xargs -0 -J {} /bin/ln -s {} "$top/lib/wine/$arch/" || return 1
  done

  for rel in "$@"; do
    [ -n "$rel" ] || continue
    if [ -f "$base_real/$rel" ]; then
      rm -f "$top/$rel"
      mkdir -p "${top}/${rel%/*}" || return 1
      cp -p "$base_real/$rel" "$top/$rel" || return 1
    fi
  done

  printf '%s\n' "$base_key" > "$top/.sil-ca-base" || return 1
  printf '%s\n' "$top"
}

# Ensure shared base (downloading/extracting wine tar.xz only if base is missing/invalid)
# and materialize a lightweight per-game CrossArchitecture engine into <stage_dir>/wine.
sil_ca_stage_shared_engine() {   # <home_dir> <primary_tar> <fallback_tar> <url> <wine_ver> <wine_sha> <overlay> <stage_dir> <dl_label> [private_rel_paths...]
  local h=${1:-} primary_tar=${2:-} fallback_tar=${3:-} url=${4:-}
  local ver=${5:-$SIL_CA_WINE_VERSION} wsha=${6:-$SIL_CA_WINE_SHA256}
  local ov=${7:-} stage_dir=${8:-} dl_label=${9:-"Downloading Native ARM64 Wine Runtime"}
  shift 9 || return 1
  local key="" base_dir="" tar_file=""

  key=$(sil_ca_shared_base_key "$ver" "$ov") || return 1
  if ! base_dir=$(sil_ca_find_shared_base "$h" "$ver" "$wsha" "$ov"); then
    tar_file=$(sil_ca_ensure_wine_archive "$primary_tar" "$fallback_tar" "$url" "$wsha" "$dl_label" "$stage_dir") || return $?
    base_dir=$(sil_ca_ensure_shared_base "$h" "$tar_file" "$ver" "$wsha" "$ov") || return 1
  fi
  sil_ca_materialize_from_base "$base_dir" "$key" "$stage_dir" "$@"
}

# Ensure the SHA-256 verified ARM64 Wine archive is cached locally and print its path.
# Checks primary_path first, optional fallback_path second, and downloads to target_path.
sil_ca_ensure_wine_archive() {   # <primary_path> <fallback_path> <url> <sha256> [progress_label] [stage_dir]
  local primary=${1:-} fallback=${2:-} url=${3:-} sha=${4:-}
  local label=${5:-"Downloading Native ARM64 Wine Runtime"} stage_dir=${6:-}
  local dest="" part="" got_sha=""
  if ! declare -F sil_digest_file >/dev/null 2>&1; then
    [ -n "${kit:-}" ] && [ -f "$kit/tools/digest.sh" ] && . "$kit/tools/digest.sh"
  fi
  _sil_ca_sha() {
    if declare -F sil_digest_file >/dev/null 2>&1; then
      sil_digest_file "$1" 2>/dev/null || true
    else
      /usr/bin/shasum -a 256 "$1" 2>/dev/null | awk '{print $1}'
    fi
  }
  if [ -n "$primary" ] && [ -f "$primary" ] && [ "$(_sil_ca_sha "$primary")" = "$sha" ]; then
    printf '%s\n' "$primary"
    return 0
  fi
  if [ -n "$fallback" ] && [ -f "$fallback" ] && [ "$(_sil_ca_sha "$fallback")" = "$sha" ]; then
    printf '%s\n' "$fallback"
    return 0
  fi
  dest="${fallback:-$primary}"
  mkdir -p "${dest%/*}" || return 1
  if [ -n "$stage_dir" ] && [ -d "$stage_dir" ]; then
    part="$stage_dir/package"
  else
    part="$dest.part"
  fi
  rm -f "$part"
  if declare -F step >/dev/null 2>&1; then
    step "Downloading Signed ARM64 Wine Runtime for CrossArchitecture (one-time · 172 MB)" >&2
  else
    printf '==> %s\n' "Downloading Signed ARM64 Wine Runtime for CrossArchitecture (one-time · 172 MB)" >&2
  fi
  if ! declare -F sil_curl_progress >/dev/null 2>&1; then
    [ -n "${kit:-}" ] && [ -f "$kit/tools/dl-progress.sh" ] && . "$kit/tools/dl-progress.sh"
  fi
  if declare -F sil_curl_progress >/dev/null 2>&1; then
    sil_curl_progress "$label" 172 "$part" --proto '=https' -fsSL --retry 3 "$url" >&2 || {
      rm -f "$part"
      return 1
    }
  else
    /usr/bin/curl --proto '=https' -fsSL --retry 3 -o "$part" "$url" >&2 || {
      rm -f "$part"
      return 1
    }
  fi
  got_sha=$(_sil_ca_sha "$part")
  if [ "$got_sha" != "$sha" ]; then
    rm -f "$part"
    return 2
  fi
  mv -f "$part" "$dest" || { rm -f "$part"; return 1; }
  printf '%s\n' "$dest"
  return 0
}

# Stage user-imported Apple GPTK 4 frameworks & ARM64 Wine modules into a staged
# CrossArchitecture engine tree (never bundled inside Siliconium).
sil_ca_link_gptk4_runtime() {   # <top_dir> <gptk4_dir>
  local top=${1:-} gdir=${2:-}
  local unix="$top/lib/wine/aarch64-unix"
  local windows="$top/lib/wine/aarch64-windows"
  local f bn

  mkdir -p "$top/lib/external" || return 1
  ln -sfn "$gdir/D3DMetal.framework" "$top/lib/external/D3DMetal.framework" || return 1
  ln -sfn "$gdir/CrossArchitecture.framework" "$top/lib/external/CrossArchitecture.framework" || return 1
  ln -sfn "$gdir/external/libd3dshared.dylib" "$top/lib/external/libd3dshared.dylib" || return 1

  for f in "$gdir/wine/aarch64-unix"/*.so; do
    [ -f "$f" ] || continue
    bn=${f##*/}
    case "$bn" in
      d3d10.so|d3d11.so|d3d12.so|d3d12core.so|dxgi.so|nvapi64.so|nvngx-on-metalfx.so|nvngx.so|_nvngx.so) continue ;;
    esac
    rm -f "$unix/$bn"
    cp -f "$f" "$unix/$bn" || return 1
  done

  # libd3dshared.dylib resolves D3DMetal.framework via @loader_path, so D3D/DXGI/NVNGX
  # unixlibs MUST remain symlinks into ../../external/libd3dshared.dylib.
  for bn in d3d10.so d3d11.so d3d12.so d3d12core.so dxgi.so nvapi64.so nvngx-on-metalfx.so; do
    ln -sfn "../../external/libd3dshared.dylib" "$unix/$bn" || return 1
  done
  ln -sfn "nvngx-on-metalfx.so" "$unix/nvngx.so" || return 1
  ln -sfn "nvngx-on-metalfx.so" "$unix/_nvngx.so" || return 1

  for f in "$gdir/wine/aarch64-windows"/*.dll; do
    [ -f "$f" ] || continue
    bn=${f##*/}
    rm -f "$windows/$bn"
    cp -f "$f" "$windows/$bn" || return 1
  done
  if [ -s "$gdir/wine/aarch64-windows/nvngx-on-metalfx.dll" ]; then
    rm -f "$windows/nvngx.dll" "$windows/_nvngx.dll"
    cp -f "$gdir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$windows/nvngx.dll" || return 1
    cp -f "$gdir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$windows/_nvngx.dll" || return 1
  fi
  xattr -drs com.apple.quarantine "$top" 2>/dev/null || true
  return 0
}

# Start persistent ARM64 wineserver with optional DYLD_INSERT_LIBRARIES interposer(s)
# (single path or colon-separated list, e.g. libmw4-msync-vmmap.dylib[:libmw4-wineserver-net-arm64.dylib]).
# Injects DYLD_INSERT_LIBRARIES strictly on wineserver only (never exported to wine/game).
# Accepts both executable file paths and mocked shell functions for <wineserver_bin>.
# Args:
#   $1 = wineserver_bin
#   $2 = persist_arg    (e.g. "-p60" for BO7/MW4/MW19/BO6/IW8, "-p5" for Cold War)
#   $3 = shim_path      (single path or colon-separated paths)
#   $4 = opt_out_val    ("0" disables shim; anything else enables existing paths)
#   $5 = log_file       (default "/dev/null")
#   $6 = msync_log      ("1" sets MW4_MSYNC_LOG=1 when shim active; default "")
# Returns wineserver's exact exit code (0 on start, 2 if already running).
sil_ca_start_wineserver() {   # <ws_bin> <persist_arg> <shim_path> <opt_out_val> [log_file] [msync_log]
  local ws=${1:-} persist=${2:--p60} shim=${3:-} enabled=${4:-1}
  local logf=${5:-/dev/null} mlog=${6:-}
  [ -n "$ws" ] && { [ -x "$ws" ] || declare -F "$ws" >/dev/null 2>&1; } || return 0
  local resolved="" rem="" part=""
  if [ "$enabled" != "0" ] && [ -n "$shim" ]; then
    rem="${shim}:"
    while [ -n "$rem" ]; do
      part=${rem%%:*}
      rem=${rem#*:}
      if [ -n "$part" ] && [ -f "$part" ]; then
        resolved="${resolved:+${resolved}:}$part"
      fi
    done
  fi
  if [ -n "$resolved" ]; then
    if [ "$mlog" = "1" ]; then
      MW4_MSYNC_LOG=1 DYLD_INSERT_LIBRARIES="$resolved" "$ws" "$persist" </dev/null >>"$logf" 2>&1
    else
      DYLD_INSERT_LIBRARIES="$resolved" "$ws" "$persist" </dev/null >>"$logf" 2>&1
    fi
  else
    "$ws" "$persist" </dev/null >>"$logf" 2>&1
  fi
}

# Reap orphaned Wine background/desktop daemons (winedevice(-ec).exe, plugplay.exe,
# explorer.exe, services.exe, svchost.exe, rpcss.exe, conhost.exe) strictly scoped
# to one Wine prefix. Canonicalizes prefix via pwd -P and matches "$pfx_real/"* so
# sibling prefixes are untouched.
sil_ca_reap_orphan_winedevices() {   # [prefix]
  local pfx="${1:-${WINEPREFIX:-}}" pfx_real="" pid="" cwd=""
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0
  pfx_real=$(cd -P -- "$pfx" 2>/dev/null && pwd -P) || pfx_real="$pfx"
  pfx_real=${pfx_real%/}
  [ -n "$pfx_real" ] && [ "$pfx_real" != "/" ] || return 0
  for pid in $(/usr/bin/pgrep -if 'winedevice(-ec)?\.exe|plugplay\.exe|explorer\.exe|services\.exe|svchost\.exe|rpcss\.exe|conhost\.exe' 2>/dev/null || true); do
    cwd=$(/usr/sbin/lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1 || true)
    case "$cwd/" in
      "$pfx_real/"*) kill -KILL "$pid" 2>/dev/null || true ;;
    esac
  done
}

# Bounded wineserver shutdown: -k, wait up to max_ticks*0.1s on -w, escalate to -k9,
# then reap any orphaned Wine background/desktop daemons belonging to this prefix.
sil_ca_stop_wineserver() {   # <ws_bin> [max_ticks]
  local ws=${1:-"${WINESERVER:-}"} max_ticks=${2:-25} wait_pid="" i=0
  [ -n "$ws" ] && { [ -x "$ws" ] || declare -F "$ws" >/dev/null 2>&1; } || return 0
  "$ws" -k 2>/dev/null || true
  "$ws" -w 2>/dev/null &
  wait_pid=$!
  while [ "$i" -lt "$max_ticks" ] && kill -0 "$wait_pid" 2>/dev/null; do
    sleep 0.1
    i=$((i + 1))
  done
  if kill -0 "$wait_pid" 2>/dev/null; then
    "$ws" -k9 2>/dev/null || true
    kill -TERM "$wait_pid" 2>/dev/null || true
  fi
  wait "$wait_pid" 2>/dev/null || true
  sil_ca_reap_orphan_winedevices "${WINEPREFIX:-}"
}
