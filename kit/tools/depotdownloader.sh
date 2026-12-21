# Siliconium: shared SHA-256-verified DepotDownloader v3.4.0 helper.
# Sourced by kit/mw3-depot.sh (and reusable by other depot workflows).
# Never bundles DepotDownloader inside the repository or Siliconium.app;
# downloads official SteamRE/DepotDownloader v3.4.0 on demand into
# $SIL_HOME/cache/depotdownloader/ with pinned archive AND binary SHA-256
# verification on every download and every cached reuse.

SIL_DD_VERSION="3.4.0"
SIL_DD_ARM64_URL="https://github.com/SteamRE/DepotDownloader/releases/download/DepotDownloader_3.4.0/DepotDownloader-macos-arm64.zip"
SIL_DD_ARM64_SHA256="60e80c7c496f3f9a079cd3c62036b35d088c27bc0149baf38f009eb57a52f6a5"
SIL_DD_ARM64_BIN_SHA256="e5588dff802b7395b22b308ee796dd57bacbbbb2decddb12fd94101cb4f40fa5"
SIL_DD_X64_URL="https://github.com/SteamRE/DepotDownloader/releases/download/DepotDownloader_3.4.0/DepotDownloader-macos-x64.zip"
SIL_DD_X64_SHA256="3214b689564d73e9342a8a4aef693de6ad3d293801b0f300a4466f60ec75befb"
SIL_DD_X64_BIN_SHA256="8433ea659f93fffb3c0da3400c2fd71393238db35d7780cf5a449fe8b8b10dba"

SIL_DD_BIN=""
SIL_DD_PREP_PID=""

_sil_dd_canon_path() {
  local raw=${1:-} base="" dir=""
  [ -n "$raw" ] || return 1
  while [ "$raw" != "/" ] && [ "${raw%/}" != "$raw" ]; do
    raw=${raw%/}
  done
  if [ -d "$raw" ]; then
    (cd -P -- "$raw" 2>/dev/null && pwd -P) && return 0
  fi
  dir=$(dirname -- "$raw")
  base=$(basename -- "$raw")
  if [ -d "$dir" ]; then
    dir=$(cd -P -- "$dir" 2>/dev/null && pwd -P) || dir=$dir
    if [ "$dir" = "/" ]; then
      printf '/%s\n' "$base"
    else
      printf '%s/%s\n' "$dir" "$base"
    fi
    return 0
  fi
  printf '%s\n' "$raw"
}

_sil_dd_is_prod_home() {
  local cand_canon=$1 prod_raw=$2 prod_canon
  [ -n "$prod_raw" ] || return 1
  prod_canon=$(_sil_dd_canon_path "$prod_raw") || prod_canon=$prod_raw
  case "$cand_canon" in
    "$prod_canon"|"$prod_canon/"*) return 0 ;;
  esac
  return 1
}

_sil_dd_test_override_allowed() {
  # Test-only binary override is strictly isolated from production execution:
  # requires explicit SIL_TEST_MODE=1, a non-empty override path, and a
  # canonicalized home directory outside default and migrated production homes.
  [ "${SIL_TEST_MODE:-0}" = "1" ] || return 1
  [ -n "${SIL_DEPOTDOWNLOADER_TEST_BIN:-}" ] || return 1
  [ -n "${home:-}" ] || return 1
  local home_canon uid_val cache_dir
  home_canon=$(_sil_dd_canon_path "$home") || return 1
  if _sil_dd_is_prod_home "$home_canon" "$HOME/Library/Application Support/Siliconium"; then
    return 1
  fi
  uid_val=$(id -u 2>/dev/null || echo 501)
  if _sil_dd_is_prod_home "$home_canon" "/Users/Shared/Siliconium-$uid_val"; then
    return 1
  fi
  cache_dir=$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null || true)
  if [ -n "$cache_dir" ] && _sil_dd_is_prod_home "$home_canon" "${cache_dir%/}/Siliconium"; then
    return 1
  fi
  return 0
}

sil_dd_cleanup_prep() {
  local pid=${SIL_DD_PREP_PID:-} i=0 dd_dir
  SIL_DD_PREP_PID=""
  if declare -F sil_curl_progress_cleanup >/dev/null 2>&1; then
    sil_curl_progress_cleanup
  fi
  if [ -n "$pid" ]; then
    if kill -0 "$pid" 2>/dev/null; then
      kill -TERM "$pid" 2>/dev/null || true
      while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 20 ]; do
        sleep 0.05
        i=$((i + 1))
      done
      if kill -0 "$pid" 2>/dev/null; then
        kill -KILL "$pid" 2>/dev/null || true
        i=0
        while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 20 ]; do
          sleep 0.05
          i=$((i + 1))
        done
      fi
    fi
    wait "$pid" 2>/dev/null || true
  fi
  if [ -n "${home:-}" ]; then
    dd_dir=$(sil_dd_cache_dir)
    rm -rf "$dd_dir/DepotDownloader.zip.part.$$" "$dd_dir/.stage.$$" "$dd_dir/.DepotDownloader.copy.$$" 2>/dev/null || true
  fi
}

sil_dd_cache_dir() {
  printf '%s\n' "${SIL_DEPOTDOWNLOADER_DIR:-$home/cache/depotdownloader}"
}

sil_dd_arch() {
  printf '%s\n' "${SIL_DD_ARCH:-$(uname -m)}"
}

sil_dd_expected_bin_sha256() {
  local arch=${1:-$(sil_dd_arch)}
  case "$arch" in
    arm64) printf '%s\n' "$SIL_DD_ARM64_BIN_SHA256" ;;
    x86_64) printf '%s\n' "$SIL_DD_X64_BIN_SHA256" ;;
    *) return 1 ;;
  esac
}

# Verify that <path> is a regular executable file (not a symlink) matching the
# exact pinned SHA-256 of the official DepotDownloader v3.4.0 binary for <arch>.
sil_dd_verify_binary() {
  local path=$1 arch=${2:-$(sil_dd_arch)} exp_sha got_sha
  [ -f "$path" ] && [ ! -L "$path" ] && [ -x "$path" ] || return 1
  exp_sha=$(sil_dd_expected_bin_sha256 "$arch") || return 1
  got_sha=$(/usr/bin/shasum -a 256 "$path" 2>/dev/null | awk '{print $1}')
  [ -n "$got_sha" ] && [ "$got_sha" = "$exp_sha" ]
}

sil_dd_bin_path() {
  if _sil_dd_test_override_allowed; then
    printf '%s\n' "$SIL_DEPOTDOWNLOADER_TEST_BIN"
    return 0
  fi
  printf '%s/DepotDownloader\n' "$(sil_dd_cache_dir)"
}

sil_dd_is_installed() {
  local bin arch bo7_bin
  if _sil_dd_test_override_allowed; then
    [ -f "$SIL_DEPOTDOWNLOADER_TEST_BIN" ] && [ ! -L "$SIL_DEPOTDOWNLOADER_TEST_BIN" ] && [ -x "$SIL_DEPOTDOWNLOADER_TEST_BIN" ]
    return $?
  fi
  arch=$(sil_dd_arch)
  bin=$(sil_dd_bin_path)
  if sil_dd_verify_binary "$bin" "$arch"; then
    return 0
  fi
  if [ "$arch" = "arm64" ]; then
    bo7_bin="$home/cache/bo7-depotdownloader/DepotDownloader"
    if sil_dd_verify_binary "$bo7_bin" "$arch"; then
      return 0
    fi
  fi
  return 1
}

sil_ensure_depotdownloader() {
  local dd_dir dd_bin arch url sha bin_sha label exp_mb bo7_bin tmpcopy tmpzip stage got_sha dl_rc=0 ext_rc=0
  if _sil_dd_test_override_allowed; then
    if [ -f "$SIL_DEPOTDOWNLOADER_TEST_BIN" ] && [ ! -L "$SIL_DEPOTDOWNLOADER_TEST_BIN" ] && [ -x "$SIL_DEPOTDOWNLOADER_TEST_BIN" ]; then
      SIL_DD_BIN="$SIL_DEPOTDOWNLOADER_TEST_BIN"
      return 0
    fi
    die "Test DepotDownloader binary is missing or not executable."
  fi

  arch=$(sil_dd_arch)
  case "$arch" in
    arm64)
      url=$SIL_DD_ARM64_URL
      sha=$SIL_DD_ARM64_SHA256
      bin_sha=$SIL_DD_ARM64_BIN_SHA256
      label="Apple Silicon"
      exp_mb=31
      ;;
    x86_64)
      url=$SIL_DD_X64_URL
      sha=$SIL_DD_X64_SHA256
      bin_sha=$SIL_DD_X64_BIN_SHA256
      label="Intel"
      exp_mb=32
      ;;
    *)
      die "Unsupported Mac architecture for DepotDownloader: $arch"
      ;;
  esac

  dd_dir=$(sil_dd_cache_dir)
  dd_bin="$dd_dir/DepotDownloader"

  # Verify pinned binary SHA-256 on EVERY cached reuse before removing quarantine or executing.
  if [ -e "$dd_bin" ] || [ -L "$dd_bin" ]; then
    if sil_dd_verify_binary "$dd_bin" "$arch"; then
      xattr -p com.apple.quarantine "$dd_bin" >/dev/null 2>&1 &&
        xattr -d com.apple.quarantine "$dd_bin" 2>/dev/null || true
      SIL_DD_BIN="$dd_bin"
      return 0
    fi
    step "Cached DepotDownloader failed SHA-256 verification; replacing..."
    rm -f "$dd_bin" 2>/dev/null || true
  fi

  # Reuse BO7 arm64 cache ONLY after copying and verifying exact pinned binary SHA-256.
  if [ "$arch" = "arm64" ]; then
    bo7_bin="$home/cache/bo7-depotdownloader/DepotDownloader"
    if [ -f "$bo7_bin" ] && [ ! -L "$bo7_bin" ] && [ -x "$bo7_bin" ]; then
      mkdir -p "$dd_dir" || return 1
      tmpcopy="$dd_dir/.DepotDownloader.copy.$$"
      rm -f "$tmpcopy" 2>/dev/null || true
      if cp -f "$bo7_bin" "$tmpcopy" 2>/dev/null; then
        chmod 755 "$tmpcopy" 2>/dev/null || true
        if sil_dd_verify_binary "$tmpcopy" "$arch"; then
          xattr -d com.apple.quarantine "$tmpcopy" 2>/dev/null || true
          if mv -f "$tmpcopy" "$dd_bin"; then
            SIL_DD_BIN="$dd_bin"
            return 0
          fi
        fi
      fi
      rm -f "$tmpcopy" 2>/dev/null || true
    fi
  fi

  mkdir -p "$dd_dir" || return 1
  tmpzip="$dd_dir/DepotDownloader.zip.part.$$"
  stage="$dd_dir/.stage.$$"
  rm -rf "$tmpzip" "$stage"

  step "Downloading DepotDownloader v${SIL_DD_VERSION} (${label}, ~${exp_mb} MB)"
  if declare -F sil_curl_progress >/dev/null 2>&1; then
    sil_curl_progress "Downloading DepotDownloader" "$exp_mb" "$tmpzip" -fSL --proto '=https' --proto-redir '=https' --retry 3 "$url" || {
      rm -f "$tmpzip"
      die "Could not download DepotDownloader from GitHub. Check your internet connection and try again."
    }
  else
    curl -fSL --proto '=https' --proto-redir '=https' --retry 3 -o "$tmpzip" "$url" &
    SIL_DD_PREP_PID=$!
    dl_rc=0
    wait "$SIL_DD_PREP_PID" || dl_rc=$?
    SIL_DD_PREP_PID=""
    if [ "$dl_rc" -ne 0 ]; then
      rm -f "$tmpzip"
      die "Could not download DepotDownloader from GitHub. Check your internet connection and try again."
    fi
  fi

  step "Verifying DepotDownloader (SHA-256)"
  got_sha=$(/usr/bin/shasum -a 256 "$tmpzip" 2>/dev/null | awk '{print $1}')
  if [ "$got_sha" != "$sha" ]; then
    rm -f "$tmpzip"
    die "DepotDownloader archive failed SHA-256 verification (got ${got_sha:-none})."
  fi

  step "Extracting DepotDownloader"
  mkdir -p "$stage" || { rm -f "$tmpzip"; return 1; }
  /usr/bin/ditto -x -k "$tmpzip" "$stage" &
  SIL_DD_PREP_PID=$!
  ext_rc=0
  wait "$SIL_DD_PREP_PID" || ext_rc=$?
  SIL_DD_PREP_PID=""
  if [ "$ext_rc" -ne 0 ]; then
    rm -rf "$tmpzip" "$stage"
    die "Could not extract DepotDownloader archive."
  fi
  rm -f "$tmpzip"

  if [ ! -f "$stage/DepotDownloader" ] || [ -L "$stage/DepotDownloader" ]; then
    rm -rf "$stage"
    die "Downloaded archive did not contain a valid DepotDownloader binary."
  fi
  chmod 755 "$stage/DepotDownloader"
  if ! sil_dd_verify_binary "$stage/DepotDownloader" "$arch"; then
    rm -rf "$stage"
    die "Extracted DepotDownloader binary failed SHA-256 verification (expected ${bin_sha})."
  fi
  xattr -d com.apple.quarantine "$stage/DepotDownloader" 2>/dev/null || true
  mv -f "$stage/DepotDownloader" "$dd_bin" || { rm -rf "$stage"; die "Could not install DepotDownloader into cache."; }
  rm -rf "$stage"

  SIL_DD_BIN="$dd_bin"
  return 0
}
