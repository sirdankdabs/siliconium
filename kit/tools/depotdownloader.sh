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
  if [ -n "${SIL_DEPOTDOWNLOADER_TEST_BIN:-}" ]; then
    printf '%s\n' "$SIL_DEPOTDOWNLOADER_TEST_BIN"
    return 0
  fi
  printf '%s/DepotDownloader\n' "$(sil_dd_cache_dir)"
}

sil_dd_is_installed() {
  local bin arch bo7_bin
  if [ -n "${SIL_DEPOTDOWNLOADER_TEST_BIN:-}" ]; then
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
  local dd_dir dd_bin arch url sha bin_sha label exp_mb bo7_bin tmpcopy tmpzip stage got_sha
  if [ -n "${SIL_DEPOTDOWNLOADER_TEST_BIN:-}" ]; then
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
    curl -fSL --proto '=https' --proto-redir '=https' --retry 3 -o "$tmpzip" "$url" || {
      rm -f "$tmpzip"
      die "Could not download DepotDownloader from GitHub. Check your internet connection and try again."
    }
  fi

  step "Verifying DepotDownloader (SHA-256)"
  got_sha=$(/usr/bin/shasum -a 256 "$tmpzip" 2>/dev/null | awk '{print $1}')
  if [ "$got_sha" != "$sha" ]; then
    rm -f "$tmpzip"
    die "DepotDownloader archive failed SHA-256 verification (got ${got_sha:-none})."
  fi

  step "Extracting DepotDownloader"
  mkdir -p "$stage" || { rm -f "$tmpzip"; return 1; }
  /usr/bin/ditto -x -k "$tmpzip" "$stage" || { rm -rf "$tmpzip" "$stage"; die "Could not extract DepotDownloader archive."; }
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
