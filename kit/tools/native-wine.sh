# Shared by the three native GPTK 4 launchers only.
sil_native_ntdll() {
  local payload=$1 os
  os=$(SYSTEM_VERSION_COMPAT=0 sw_vers -productVersion 2>/dev/null || true)
  os=${os%%.*}
  case "$os" in ''|*[!0-9]*) os=0 ;; esac
  # An unknown host must also work without macOS 27's pipe2.
  if [ "$os" -ge 27 ]; then
    printf '%s\n' "$payload/x86_64-unix/ntdll.so"
  else
    printf '%s\n' "$payload/pre27/ntdll.so"
  fi
}

sil_native_overlay() {
  local payload=$1 dest="$2/lib/wine/x86_64-unix" selected=$3 f bn
  for f in "$payload/x86_64-unix"/*; do
    [ -f "$f" ] || continue
    bn=${f##*/}
    [ "$bn" != ntdll.so ] || f=$selected
    # The initial stage links back to the base engine. Never write through it.
    rm -f "$dest/$bn" && cp "$f" "$dest/$bn" && chmod 755 "$dest/$bn" || return 1
    if [ "$bn" = winecoreaudio.so ]; then
      /usr/bin/codesign --verify --strict "$dest/$bn" >/dev/null 2>&1 ||
        /usr/bin/codesign -fs - "$dest/$bn" >/dev/null 2>&1 || return 1
    fi
  done
  [ ! -L "$dest/ntdll.so" ] && cmp -s "$selected" "$dest/ntdll.so"
}

. "$kit/tools/digest.sh" || die "Missing file integrity helpers."
. "$kit/tools/engine-swap.sh" || die "Missing engine swap helpers."

# The three overlays share file layout only. The caller supplies a separate
# cache root, marker and label. No registry, game or renderer settings live here.
sil_native_signature() {
  local base=$1 payload=$2 gptk=$3 digest
  digest=$({
    cat "$base/siliconium.version" 2>/dev/null || true
    cat "$gptk/VERSION" 2>/dev/null || true
    printf '%s\n%s\n' "$base" "$gptk"
    sil_digest_files "$base/lib/wine/x86_64-unix/wine" \
      "$payload/x86_64-unix"/* "$payload/x86_64-windows"/* \
      "$gptk/external/libd3dshared.dylib" "$gptk/wine/x86_64-windows"/*.dll
  } | /usr/bin/openssl dgst -sha256 -r) || return 1
  [[ "${digest%% *}" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s\n' "${digest%% *}"
}

sil_native_link_modules() {
  # Each destination is initially empty. Batch absolute symlinks to avoid a
  # basename process and a separate ln process for every Wine module.
  local source=$1 dest=$2 f
  local -a batch=()
  for f in "$source"/*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    batch+=("$f")
    if [ "${#batch[@]}" -eq 128 ]; then
      ln -s "${batch[@]}" "$dest/" || return 1
      batch=()
    fi
  done
  if [ "${#batch[@]}" -gt 0 ]; then ln -s "${batch[@]}" "$dest/" || return 1; fi
}

sil_native_populate() {
  local base=$1 payload=$2 gptk=$3 selected=$4 stage=$5 f bn
  local unix="$5/lib/wine/x86_64-unix" windows="$5/lib/wine/x86_64-windows"
  mkdir -p "$unix" "$windows" || return 1
  for f in bin lib64 licenses share lib/wine/i386-windows; do
    case "$f" in bin|lib64) ;; *) [ -e "$base/$f" ] || continue ;; esac
    ln -s "$base/$f" "$stage/$f" || return 1
  done
  sil_native_link_modules "$base/lib/wine/x86_64-unix" "$unix" || return 1
  sil_native_link_modules "$base/lib/wine/x86_64-windows" "$windows" || return 1
  # realpath(argv[0]) must resolve inside the staged engine. Never copy through
  # a link into the shared engine, including failed retries and GPTK overlays.
  rm -f "$unix/wine" && cp "$base/lib/wine/x86_64-unix/wine" "$unix/wine" &&
    chmod 755 "$unix/wine" || return 1
  sil_native_overlay "$payload" "$stage" "$selected" || return 1
  for f in "$payload/x86_64-windows"/* "$gptk/wine/x86_64-windows"/*.dll; do
    [ -f "$f" ] || continue
    bn=${f##*/}
    rm -f "$windows/$bn" && cp "$f" "$windows/$bn" || return 1
  done
  f="$gptk/wine/x86_64-windows/nvngx-on-metalfx.dll"
  if [ -f "$f" ]; then
    for bn in nvngx.dll _nvngx.dll; do
      rm -f "$windows/$bn" && cp "$f" "$windows/$bn" || return 1
    done
  fi
  for bn in d3d10.so d3d11.so d3d12.so d3d12core.so dxgi.so nvapi64.so nvngx.so _nvngx.so nvngx-on-metalfx.so; do
    ln -sfn "$gptk/external/libd3dshared.dylib" "$unix/$bn" || return 1
  done
  xattr -drs com.apple.quarantine "$stage" 2>/dev/null || true
}

sil_native_prepare() (
  set -o pipefail
  local base=$1 payload=$2 gptk=$3 dest=$4 marker=$5 label=$6 sig selected stage=
  selected=$(sil_native_ntdll "$payload")
  [ -s "$selected" ] || die "Missing compatible native Wine module. Reinstall Siliconium."
  [ -f "$gptk/wine/x86_64-windows/d3d12.dll" ] || die "Missing GPTK 4 d3d12.dll."
  sig=$(sil_native_signature "$base" "$payload" "$gptk") || die "Could not verify native Wine or GPTK 4 files."
  if [ -x "$dest/lib/wine/x86_64-unix/wine" ] &&
     [ -f "$dest/lib/wine/x86_64-windows/d3d12.dll" ] &&
     cmp -s "$selected" "$dest/lib/wine/x86_64-unix/ntdll.so" &&
     [ "$(cat "$dest/$marker" 2>/dev/null || true)" = "$sig" ]; then
    return 0
  fi
  printf '==> Staging Native Rosetta 2 Wine 11.0 + Apple GPTK 4 engine for %s\n' "$label"
  mkdir -p "${dest%/*}" || die "Could not create engine cache."
  /usr/bin/shlock -p $$ -f "$dest.pid" || die "Cannot lock the $label engine cache."
  trap 'if [ -n "$stage" ]; then rm -rf "$stage"; fi; rm -f "$dest.pid"' EXIT
  sil_recover_engine "$dest" || die "Could not recover the $label engine."
  stage=$(mktemp -d "$dest.tmp.XXXXXX") || die "Could not stage the $label engine."
  sil_native_populate "$base" "$payload" "$gptk" "$selected" "$stage" ||
    die "Could not stage $label modules."
  printf '%s\n' "$sig" > "$stage/$marker" || die "Could not save engine signature."
  sil_replace_engine "$dest" "$stage" "$marker" || die "Could not finalize the $label engine."
)

sil_native_registry() {
  local reg=$1 stamp=$2 log=$3 sig rc
  # Older launchers recorded success even if Wine crashed. Retry once on
  # migration and whenever the selected native module or registry changes.
  sig=$(sil_digest_files "$reg" "${WINELOADER%/*}/ntdll.so") ||
    die "Could not verify native Wine setup files."
  if [ "$(cat "$stamp" 2>/dev/null || true)" != "$sig" ]; then
    WINEDEBUG="-all,+err" "$WINELOADER" regedit "C:\\${reg##*/}" </dev/null >>"$home/logs/$log" 2>&1 || {
      rc=$?
      rm -f "$reg"
      die "Native Wine registry setup failed (exit $rc). See logs/$log."
    }
    printf '%s\n' "$sig" > "$stamp" || die "Could not save native Wine setup status."
  fi
  rm -f "$reg"
}
