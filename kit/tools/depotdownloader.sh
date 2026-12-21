# Siliconium: shared SHA-256-verified DepotDownloader v3.4.0 helper.
# Sourced by kit/mw3-depot.sh (and reusable by other depot workflows).
# Never bundles DepotDownloader inside the repository or Siliconium.app;
# downloads official SteamRE/DepotDownloader v3.4.0 on demand into
# $SIL_HOME/cache/depotdownloader/ with pinned SHA-256 verification.

SIL_DD_VERSION="3.4.0"
SIL_DD_ARM64_URL="https://github.com/SteamRE/DepotDownloader/releases/download/DepotDownloader_3.4.0/DepotDownloader-macos-arm64.zip"
SIL_DD_ARM64_SHA256="60e80c7c496f3f9a079cd3c62036b35d088c27bc0149baf38f009eb57a52f6a5"
SIL_DD_X64_URL="https://github.com/SteamRE/DepotDownloader/releases/download/DepotDownloader_3.4.0/DepotDownloader-macos-x64.zip"
SIL_DD_X64_SHA256="3214b689564d73e9342a8a4aef693de6ad3d293801b0f300a4466f60ec75befb"

SIL_DD_BIN=""

sil_dd_cache_dir() {
  printf '%s\n' "${SIL_DEPOTDOWNLOADER_DIR:-$home/cache/depotdownloader}"
}

sil_dd_bin_path() {
  if [ -n "${SIL_DEPOTDOWNLOADER_BIN:-}" ]; then
    printf '%s\n' "$SIL_DEPOTDOWNLOADER_BIN"
    return 0
  fi
  printf '%s/DepotDownloader\n' "$(sil_dd_cache_dir)"
}

sil_dd_is_installed() {
  local bin arch bo7_bin
  bin=$(sil_dd_bin_path)
  if [ -x "$bin" ]; then
    return 0
  fi
  arch=${SIL_DD_ARCH:-$(uname -m)}
  if [ "$arch" = "arm64" ]; then
    bo7_bin="$home/cache/bo7-depotdownloader/DepotDownloader"
    if [ -x "$bo7_bin" ]; then
      return 0
    fi
  fi
  return 1
}

sil_ensure_depotdownloader() {
  local dd_dir dd_bin arch url sha label exp_mb bo7_bin tmpcopy tmpzip stage got_sha
  if [ -n "${SIL_DEPOTDOWNLOADER_BIN:-}" ] && [ -x "$SIL_DEPOTDOWNLOADER_BIN" ]; then
    SIL_DD_BIN="$SIL_DEPOTDOWNLOADER_BIN"
    return 0
  fi

  dd_dir=$(sil_dd_cache_dir)
  dd_bin="$dd_dir/DepotDownloader"

  if [ -x "$dd_bin" ]; then
    xattr -p com.apple.quarantine "$dd_bin" >/dev/null 2>&1 &&
      xattr -dr com.apple.quarantine "$dd_dir" 2>/dev/null || true
    SIL_DD_BIN="$dd_bin"
    return 0
  fi

  arch=${SIL_DD_ARCH:-$(uname -m)}
  case "$arch" in
    arm64)
      url=$SIL_DD_ARM64_URL
      sha=$SIL_DD_ARM64_SHA256
      label="Apple Silicon"
      exp_mb=31
      bo7_bin="$home/cache/bo7-depotdownloader/DepotDownloader"
      if [ -x "$bo7_bin" ]; then
        mkdir -p "$dd_dir" || return 1
        tmpcopy="$dd_dir/.DepotDownloader.copy.$$"
        if cp -f "$bo7_bin" "$tmpcopy" 2>/dev/null; then
          chmod 755 "$tmpcopy"
          xattr -d com.apple.quarantine "$tmpcopy" 2>/dev/null || true
          if mv -f "$tmpcopy" "$dd_bin"; then
            SIL_DD_BIN="$dd_bin"
            return 0
          fi
        fi
        rm -f "$tmpcopy" 2>/dev/null || true
      fi
      ;;
    x86_64)
      url=$SIL_DD_X64_URL
      sha=$SIL_DD_X64_SHA256
      label="Intel"
      exp_mb=32
      ;;
    *)
      die "Unsupported Mac architecture for DepotDownloader: $arch"
      ;;
  esac

  mkdir -p "$dd_dir" || return 1
  tmpzip="$dd_dir/DepotDownloader.zip.part.$$"
  stage="$dd_dir/.stage.$$"
  rm -rf "$tmpzip" "$stage"

  step "Downloading DepotDownloader v${SIL_DD_VERSION} (${label}, ~${exp_mb} MB)"
  if declare -F sil_curl_progress >/dev/null 2>&1; then
    sil_curl_progress "Downloading DepotDownloader" "$exp_mb" "$tmpzip" -fSL --retry 3 "$url" || {
      rm -f "$tmpzip"
      die "Could not download DepotDownloader from GitHub. Check your internet connection and try again."
    }
  else
    curl -fSL --retry 3 -o "$tmpzip" "$url" || {
      rm -f "$tmpzip"
      die "Could not download DepotDownloader from GitHub. Check your internet connection and try again."
    }
  fi

  step "Verifying DepotDownloader (SHA-256)"
  got_sha=$(/usr/bin/shasum -a 256 "$tmpzip" 2>/dev/null | awk '{print $1}')
  if [ "$got_sha" != "$sha" ]; then
    rm -f "$tmpzip"
    die "DepotDownloader failed SHA-256 verification (got ${got_sha:-none})."
  fi

  step "Extracting DepotDownloader"
  mkdir -p "$stage" || { rm -f "$tmpzip"; return 1; }
  /usr/bin/ditto -x -k "$tmpzip" "$stage" || { rm -rf "$tmpzip" "$stage"; die "Could not extract DepotDownloader archive."; }
  rm -f "$tmpzip"

  [ -f "$stage/DepotDownloader" ] || { rm -rf "$stage"; die "Downloaded archive did not contain DepotDownloader."; }
  chmod 755 "$stage/DepotDownloader"
  xattr -dr com.apple.quarantine "$stage" 2>/dev/null || true
  mv -f "$stage/DepotDownloader" "$dd_bin" || { rm -rf "$stage"; die "Could not install DepotDownloader into cache."; }
  rm -rf "$stage"

  SIL_DD_BIN="$dd_bin"
  return 0
}
