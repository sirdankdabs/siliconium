#!/bin/bash
# Siliconium engine: assemble the Wine engine the games run on.
#
#   install-engine.sh [--update-x87]
#
# The base is our own Wine engine, built entirely from open source
# (engine/build-engine.sh: CodeWeavers' published CrossOver 26.3 source with
# our patches, Sikarugir's template libraries, Wine Mono), downloaded from the
# repository's releases. If it cannot be downloaded, CrossOver 26.3's runtime is
# used instead (installed, or CodeWeavers' download). Over it go:
#  - our ntdll.so (patches/wine-ntdll.patch): emulated execution breakpoints
#    under Rosetta (what Plutonium needs to start), execute-on-demand when a
#    program turns DEP off, and the x87sidecar handshake;
#  - our DXVK d3d9.dll (patches/dxvk-d3d9.patch) for Black Ops 1;
#  - DXMT (Direct3D 11 -> Metal) with background pipeline compilation, for
#    Black Ops II;
#  - our xinput1_3.dll: controller vibration without input delay;
#  - Khronos' MoltenVK (1.4.2 on macOS 26+, 1.4.1 before) behind our
#    persistent shader cache (mvkcache);
#  - athei's x87sidecar, bundled patched build or a newer installed release (fast x87 maths under Rosetta);
#  - Wine's loader declared a game, so macOS turns Game Mode on.
#
# Environment: SIL_HOME (default: ~/Library/Application Support/Siliconium),
# CROSSOVER_APP (default: /Applications/CrossOver.app).
# Progress lines start with "==> "; errors with "ERROR: ".
set -euo pipefail
kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/tools/migrate.sh"   # an install of the previous name
cx_app=${CROSSOVER_APP:-/Applications/CrossOver.app}
cx_zip_version=26.3.0
cx_zip_url="https://media.codeweavers.com/pub/crossover/cxmac/demo/crossover-$cx_zip_version.zip"
cx_zip_sha256=8688e0848c4e5f79f1cc351cb52d32447da00c6c00cfd3b4bb2d164d44589a26
engine="$home/engine"
downloads="$home/downloads"
mkdir -p "$home"
# Only one installer may own engine.new or the shared download staging area.
# shlock also recovers locks left by a process that no longer exists.
install_lock="$home/.engine-install.pid"
/usr/bin/shlock -p $$ -f "$install_lock" ||
  { echo "ERROR: Cannot lock the engine installer. Check for another install or a read-only data folder." >&2; exit 1; }
x87_tmp=
trap 'if [ -n "$x87_tmp" ]; then rm -rf "$x87_tmp"; fi; rm -f "$install_lock"; rmdir "$downloads" 2> /dev/null || true' EXIT
cx_version_wanted=26.3
engine_version=0.2.3
# published as an asset of the Siliconium 1.0.0 release; that release must stay
engine_url="https://github.com/sirdankdabs/siliconium/releases/download/v1.0.0/siliconium-engine-$engine_version.tar.xz"
engine_sha=347d849ab5cf7b2ce33fc1d8fcf51aee97e1ebbcfa1c3b0345e04d9b2640a0bb
# MoltenVK: 1.4.2 on macOS 26+, 1.4.1 before (kit/tools/moltenvk.sh says why)
. "$kit/tools/moltenvk.sh"
sil_moltenvk_pick
# Wine Gecko (WineHQ): draws Windows' HTML control (boiii's launcher)
gecko_version=2.47.4
gecko_sha_x86_64=fd88fc7e537d058d7a8abf0c1ebc90c574892a466de86706a26d254710a82814
gecko_sha_x86=2cfc8d5c948602e21eff8a78613e1826f2d033df9672cace87fed56e8310afb6
x87_fallback_tag=v1.9.1
x87_fallback_sha=e18d1c2443f1440ae5a8e137dd0c85ec33e53506b67604675826094122106615

step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
. "$kit/tools/digest.sh"
sha() { sil_digest_file "$1"; }
fetch() { # url file sha256
  if [ -f "$2" ] && [ "$(sha "$2")" = "$3" ]; then return 0; fi
  curl -fsSL --retry 3 -o "$2.part" "$1" || { rm -f "$2.part"; die "cannot download $1"; }
  if [ "$(sha "$2.part")" != "$3" ]; then
    rm -f "$2.part"
    die "$(basename "$2"): SHA-256 does not match"
  fi
  mv -f "$2.part" "$2"
}

x87_is_newer() { # true if $1 > $2 numerically (ignoring leading 'v')
  /usr/bin/python3 -I - "$1" "$2" <<'PY'
import sys
def parts(s): return [int(p) for p in s.lstrip("v").split(".") if p.isdigit()]
a, b = parts(sys.argv[1]), parts(sys.argv[2])
n = max(len(a), len(b))
a += [0] * (n - len(a)); b += [0] * (n - len(b))
sys.exit(0 if a > b else 1)
PY
}

x87_install() { # into $1/bin; only an explicit update may select a new upstream binary
  local dest=$1 tag= sha= url tmp json bundled="$kit/payload/x87/x87sidecar" bundled_ver="" installed=
  [ -x "$bundled" ] && [ -f "$kit/payload/x87/VERSION" ] && bundled_ver=$(tr -d '\r\n' < "$kit/payload/x87/VERSION")
  if [ -x "$engine/bin/x87sidecar" ] && [ -f "$engine/x87sidecar.version" ]; then
    installed=$(cat "$engine/x87sidecar.version")
  fi
  if [ "${2:-}" = --update-x87 ]; then
    json=$(curl -fsSL --connect-timeout 5 --max-time 20 https://api.github.com/repos/athei/x87sidecar/releases/latest 2>/dev/null || true)
    read -r tag sha < <(printf '%s' "$json" | /usr/bin/python3 -I -c 'import json, re, sys
try:
    r = json.load(sys.stdin)
    tag = r["tag_name"]
    digest = next(a["digest"] for a in r["assets"] if a["name"] == "x87sidecar.tar.xz")
    if re.fullmatch(r"v[0-9]+(?:\.[0-9]+)+", tag) and re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
        print(tag, digest[7:])
except (ValueError, KeyError, TypeError, StopIteration):
    pass' 2>/dev/null) || die "could not verify the x87 release metadata; the installed version is unchanged"
  fi
  # Preserve a newer existing accelerator during repairs and when offline.
  if [ -n "$bundled_ver" ] && { [ -z "$tag" ] || ! x87_is_newer "$tag" "$bundled_ver"; }; then
    tag=$bundled_ver
  fi
  if [ -n "$installed" ] && { [ -z "$tag" ] || x87_is_newer "$installed" "$tag"; }; then
    tag=$installed
  fi
  if [ "$dest" = "$engine" ] && [ -n "$installed" ] && [ "$installed" = "$tag" ]; then
    step "x87sidecar $tag is already installed"
    return 0
  fi
  tmp=$(mktemp -d "$dest/.x87.XXXXXX")
  x87_tmp=$tmp
  if [ -n "$bundled_ver" ] && [ "$tag" = "$bundled_ver" ]; then
    cp -p "$bundled" "$tmp/x87sidecar"
  elif [ -n "$installed" ] && [ "$tag" = "$installed" ]; then
    cp -p "$engine/bin/x87sidecar" "$tmp/x87sidecar"
  else
    if [ -z "$tag" ]; then tag=$x87_fallback_tag sha=$x87_fallback_sha; fi
    url="https://github.com/athei/x87sidecar/releases/download/$tag/x87sidecar.tar.xz"
    fetch "$url" "$downloads/x87sidecar-$tag.tar.xz" "$sha"
    tar -xJf "$downloads/x87sidecar-$tag.tar.xz" -C "$tmp"
    rm -f "$downloads/x87sidecar-$tag.tar.xz"
  fi
  [ -x "$tmp/x87sidecar" ] && [ ! -L "$tmp/x87sidecar" ] || die "invalid x87 accelerator"
  xattr -d com.apple.quarantine "$tmp/x87sidecar" 2>/dev/null || true
  if ! "$tmp/x87sidecar" --probe > /dev/null 2>&1; then
    [ "${2:-}" != --update-x87 ] || die "x87sidecar $tag failed its probe. Keeping the installed version."
    echo "note: x87sidecar $tag does not support this Rosetta; the games will run without x87 acceleration" >&2
  fi
  mkdir -p "$dest/bin"
  mv -f "$tmp/x87sidecar" "$dest/bin/x87sidecar"
  if [ -x "$kit/payload/x87/x87-bundle" ]; then
    cp -p "$kit/payload/x87/x87-bundle" "$tmp/x87-bundle"
    xattr -d com.apple.quarantine "$tmp/x87-bundle" 2>/dev/null || true
    chmod 755 "$tmp/x87-bundle" 2>/dev/null || true
    mv -f "$tmp/x87-bundle" "$dest/bin/x87-bundle"
  fi
  rm -rf "$tmp"
  x87_tmp=
  echo "$tag" > "$dest/x87sidecar.version.new"
  mv -f "$dest/x87sidecar.version.new" "$dest/x87sidecar.version"
  step "x87sidecar $tag installed"
}

# --- Only the x87 accelerator ------------------------------------------------
if [ "${1:-}" = --update-x87 ]; then
  [ -d "$engine/lib/wine" ] || die "the engine is not installed yet"
  mkdir -p "$downloads"
  x87_install "$engine" --update-x87
  tag=$(cat "$engine/x87sidecar.version")
  if [ -f "$engine/siliconium.version" ]; then
    awk -v tag="$tag" '/^x87sidecar=/{found=1; print "x87sidecar=" tag; next} {print}
      END {if (!found) print "x87sidecar=" tag}' "$engine/siliconium.version" > "$engine/siliconium.version.new"
    mv -f "$engine/siliconium.version.new" "$engine/siliconium.version"
  fi
  exit 0
fi

# --- Checks ------------------------------------------------------------------
step "Checking this Mac"
[ "$(uname -m)" = arm64 ] || die "Siliconium is for Apple Silicon Macs"
/usr/bin/arch -x86_64 /usr/bin/true 2>/dev/null ||
  die "Rosetta 2 is missing. Install it with: softwareupdate --install-rosetta --agree-to-license"
mkdir -p "$home" "$downloads"
. "$kit/tools/engine-swap.sh"
sil_recover_engine "$engine" || die "cannot restore the previous engine"
new="$engine.new"
rm -rf "$new"

# --- Base: our engine ------------------------------------------------------------
. "$kit/tools/dl-progress.sh"
own=
managed_archive="$downloads/siliconium-engine-$engine_version.tar.xz"
archive=${SIL_ENGINE_ARCHIVE:-"$managed_archive"}
archive_ready=0
if [ -f "$archive" ] && [ "$(sha "$archive")" = "$engine_sha" ]; then
  archive_ready=1
else
  # Never overwrite a user-supplied SIL_ENGINE_ARCHIVE override; download into managed storage.
  archive="$managed_archive"
  if [ -f "$archive" ] && [ "$(sha "$archive")" = "$engine_sha" ]; then
    archive_ready=1
  else
    step "Downloading the Siliconium engine $engine_version (~130 MB)"
    if sil_curl_progress "Downloading Siliconium engine $engine_version" 130 "$archive.part" -fsSL --retry 3 "$engine_url" &&
       [ "$(sha "$archive.part")" = "$engine_sha" ]; then
      mv -f "$archive.part" "$archive"
      archive_ready=1
    fi
    rm -f "$archive.part"
  fi
  # (the archive is not kept after an install: an update downloads it again)
  # An update that cannot download it keeps the installed engine of this
  # version as it is, rather than switching it to CrossOver's runtime
  if [ "$archive_ready" = 0 ] &&
     grep -qx "base=own $engine_version" "$engine/siliconium.version" 2>/dev/null; then
    rm -rf "$new"
    die "could not download the Siliconium engine (check your internet connection and try again); the installed engine stays as it is"
  fi
fi
if [ "$archive_ready" = 1 ]; then
  step "Unpacking the engine"
  tmp=$(mktemp -d)
  if ! tar -xJf "$archive" -C "$tmp"; then
    rm -rf "$tmp" "$new"
    die "cannot unpack the engine"
  fi
  if [ ! -d "$tmp/engine" ]; then
    rm -rf "$tmp" "$new"
    die "engine archive did not contain an engine directory"
  fi
  mv "$tmp/engine" "$new"; rm -rf "$tmp"
  own=1
  base="own $engine_version"
else
  step "The engine download is not available; using CrossOver 26.3's runtime instead"
fi

if [ -z "$own" ]; then
# CrossOver's runtime: from an installed CrossOver 26.3 when there is one,
# otherwise from CodeWeavers' own download of it (checked against its
# SHA-256). Only the Wine runtime inside is used; CrossOver itself is never
# installed or opened.
cx_ok() {
  [ -d "$1/Contents/SharedSupport/CrossOver/lib/wine" ] || return 1
  case "$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$1/Contents/Info.plist" 2>/dev/null)" in
    "$cx_version_wanted"|"$cx_version_wanted".*) return 0 ;; *) return 1 ;;
  esac
}
if ! cx_ok "$cx_app"; then
  cx_app="$downloads/CrossOver-$cx_zip_version.app"
  if ! cx_ok "$cx_app"; then
    zip="$downloads/crossover-$cx_zip_version.zip"
    if [ ! -f "$zip" ] || [ "$(sha "$zip")" != "$cx_zip_sha256" ]; then
      step "Downloading CrossOver $cx_zip_version's runtime from CodeWeavers (~390 MB)"
      sil_curl_progress "Downloading CrossOver $cx_zip_version runtime" 390 "$zip.part" -fsSL -C - --retry 3 "$cx_zip_url" ||
        sil_curl_progress "Downloading CrossOver $cx_zip_version runtime" 390 "$zip.part" -fsSL --retry 3 "$cx_zip_url" || die "could not download CrossOver from codeweavers.com"
      [ "$(sha "$zip.part")" = "$cx_zip_sha256" ] || { rm -f "$zip.part"; die "the CrossOver download is damaged; try again"; }
      mv -f "$zip.part" "$zip"
    fi
    step "Unpacking the runtime"
    rm -rf "$downloads/cx.tmp"; mkdir -p "$downloads/cx.tmp"
    ditto -x -k "$zip" "$downloads/cx.tmp" || die "cannot unpack the CrossOver download"
    rm -rf "$cx_app"; mv "$downloads/cx.tmp/CrossOver.app" "$cx_app"; rm -rf "$downloads/cx.tmp" "$zip"
    cx_ok "$cx_app" || die "unexpected CrossOver download"
  fi
fi
cx_version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$cx_app/Contents/Info.plist" 2>/dev/null || echo "?")
step "Copying CrossOver $cx_version's runtime"
cp -cR "$cx_app/Contents/SharedSupport/CrossOver" "$new" 2>/dev/null || cp -R "$cx_app/Contents/SharedSupport/CrossOver" "$new"
base="CrossOver $cx_version"
fi
L="$new/lib/wine"

# --- Our modules ---------------------------------------------------------------
step "Installing the Siliconium modules"
# ntdll.so: our patches (Rosetta, x87 hand-off, Steam's web helper drawing
# in process: patches/wine-ntdll*.patch), newer than the engine archive's
cp "$kit/payload/x86_64-unix/ntdll.so" "$L/x86_64-unix/ntdll.so"
codesign -fs - "$L/x86_64-unix/ntdll.so" 2>/dev/null
# winemac.so (patches/wine-winemac-mouselook.patch): mouse look without
# warping the cursor every frame; built with our engine, so ours only
if [ -n "$own" ]; then
  cp "$kit/payload/x86_64-unix/winemac.so" "$L/x86_64-unix/winemac.so"
  codesign -fs - "$L/x86_64-unix/winemac.so" 2>/dev/null
  if [ -f "$kit/payload/x86_64-unix/winecoreaudio.so" ]; then
    cp "$kit/payload/x86_64-unix/winecoreaudio.so" "$L/x86_64-unix/winecoreaudio.so"
    codesign -fs - "$L/x86_64-unix/winecoreaudio.so" 2>/dev/null
  fi
  if [ -f "$kit/payload/x86_64-unix/winebus.so" ]; then
    cp "$kit/payload/x86_64-unix/winebus.so" "$L/x86_64-unix/winebus.so"
    codesign -fs - "$L/x86_64-unix/winebus.so" 2>/dev/null
  fi
fi
# ntdll.dll: WINE_HIDE_WINE_EXPORTS (boiii's Workshop downloads), same build as ntdll.so
cp "$kit/payload/x86_64-windows/ntdll.dll" "$L/x86_64-windows/ntdll.dll"
cp "$kit/payload/i386-windows/ntdll.dll" "$L/i386-windows/ntdll.dll"
cp "$kit/payload/i386-windows/d3d9.dll" "$L/i386-windows/d3d9.dll"
# dsound.dll (32-bit): SSE2 + SIMD FIR resampler (patches/wine-dsound-sse2-mixer.patch);
# keep stock copy as .sil-original so DSOUND_SSE=0 can fall back cleanly.
if [ -f "$kit/payload/i386-windows/dsound.dll" ]; then
  [ -f "$L/i386-windows/dsound.dll" ] && [ ! -e "$L/i386-windows/dsound.dll.sil-original" ] &&
    cp -p "$L/i386-windows/dsound.dll" "$L/i386-windows/dsound.dll.sil-original"
  cp "$kit/payload/i386-windows/dsound.dll" "$L/i386-windows/dsound.dll"
fi
# xinput: ours and CrossOver's side by side, launch.sh picks one (RUMBLE_FIX)
cp "$kit/payload/orig/xinput1_3.dll" "$L/i386-windows/xinput1_3.cx.dll"
cp "$kit/payload/i386-windows/xinput1_3.dll" "$L/i386-windows/xinput1_3.sil.dll"
cp "$kit/payload/i386-windows/xinput1_3.dll" "$L/i386-windows/xinput1_3.dll"
# winebus.sys: vibration written without holding back the controller's input
cp "$kit/payload/orig/winebus.sys" "$L/x86_64-windows/winebus.cx.sys"
cp "$kit/payload/x86_64-windows/winebus.sys" "$L/x86_64-windows/winebus.sil.sys"
cp "$kit/payload/x86_64-windows/winebus.sys" "$L/x86_64-windows/winebus.sys"
for a in i386-windows x86_64-windows; do
  for d in d3d11 dxgi d3d10core winemetal; do
    [ -f "$L/$a/$d.dll" ] && [ ! -e "$L/$a/$d.dll.sil-original" ] &&
      cp -p "$L/$a/$d.dll" "$L/$a/$d.dll.sil-original"
    cp "$kit/payload/dxmt/$a/$d.dll" "$L/$a/$d.dll"
  done
done
[ -f "$L/x86_64-unix/winemetal.so" ] && [ ! -e "$L/x86_64-unix/winemetal.so.sil-original" ] &&
  cp -p "$L/x86_64-unix/winemetal.so" "$L/x86_64-unix/winemetal.so.sil-original"
cp -p "$kit/payload/dxmt/x86_64-unix/winemetal.so" "$L/x86_64-unix/winemetal.so"
codesign -v "$L/x86_64-unix/winemetal.so" 2>/dev/null || codesign -fs - "$L/x86_64-unix/winemetal.so" 2>/dev/null
# Media Foundation's video decoders (Black Ops III asks for them, "Windows
# Media Feature Pack"): winegstreamer with GStreamer 1.24 (LGPL) and its
# plugins, VideoToolbox's hardware decoder among them. CrossOver has its own.
if [ -n "$own" ]; then
  cp "$kit/payload/x86_64-unix/winegstreamer.so" "$L/x86_64-unix/winegstreamer.so"
  cp "$kit/payload/x86_64-windows/winegstreamer.dll" "$L/x86_64-windows/winegstreamer.dll"
  cp "$kit/payload/i386-windows/winegstreamer.dll" "$L/i386-windows/winegstreamer.dll"
  mkdir -p "$new/lib64/gstreamer-1.0"
  cp "$kit/payload/gstreamer/lib64/"*.dylib "$new/lib64/"
  cp "$kit/payload/gstreamer/lib64/gstreamer-1.0/"*.dylib "$new/lib64/gstreamer-1.0/"
  for f in "$L/x86_64-unix/winegstreamer.so" "$new/lib64/"libg*.dylib "$new/lib64/libpcre2-8.0.dylib" "$new/lib64/gstreamer-1.0/"*.dylib; do
    codesign -fs - "$f" 2>/dev/null
  done
fi

step "Installing MoltenVK $moltenvk_version with the shader cache"
# the installed engine's build when it is this version (the same file this
# step makes from Khronos' download, already prepared), else the download
if [ -f "$engine/lib64/libMoltenVK.real.dylib" ] &&
   [ "$(cat "$engine/lib64/libMoltenVK.real.version" 2>/dev/null)" = "$moltenvk_version" ]; then
  cp -p "$engine/lib64/libMoltenVK.real.dylib" "$new/lib64/libMoltenVK.real.dylib" &&
    printf '%s\n' "$moltenvk_version" > "$new/lib64/libMoltenVK.real.version" ||
    die "could not install MoltenVK $moltenvk_version"
else
  sil_moltenvk_install "$new" "$downloads" || die "could not install MoltenVK $moltenvk_version"
fi
cp "$kit/payload/lib64/libMoltenVK.dylib" "$new/lib64/libMoltenVK.dylib"
codesign -fs - "$new/lib64/libMoltenVK.dylib" 2>/dev/null
# our engine's Vulkan (winevulkan) is MoltenVK, through the shader cache
[ -n "$own" ] && ln -sf libMoltenVK.dylib "$new/lib64/libvulkan.1.dylib"

step "Installing Wine Gecko $gecko_version (HTML for boiii's launcher)"
mkdir -p "$new/share/wine/gecko"
for a in x86_64 x86; do
  sha_var="gecko_sha_$a"
  f="wine-gecko-$gecko_version-$a.tar.xz"
  # the installed engine's copy when it is this version (what this archive
  # unpacks to), else WineHQ's download, which is not kept
  if [ -d "$engine/share/wine/gecko/wine-gecko-$gecko_version-$a" ] &&
     [ ! -e "$new/share/wine/gecko/wine-gecko-$gecko_version-$a" ] &&
     cp -cRp "$engine/share/wine/gecko/wine-gecko-$gecko_version-$a" "$new/share/wine/gecko/" 2>/dev/null; then
    continue
  fi
  rm -rf "$new/share/wine/gecko/wine-gecko-$gecko_version-$a"
  fetch "https://dl.winehq.org/wine/wine-gecko/$gecko_version/$f" "$downloads/$f" "${!sha_var}"
  tar -xJf "$downloads/$f" -C "$new/share/wine/gecko"
  rm -f "$downloads/$f"
done

step "Installing the x87 accelerator"
x87_install "$new"

step "Declaring Wine a game (macOS Game Mode)"
/usr/bin/python3 -I "$kit/tools/gamemode-plist.py" "$L/x86_64-unix/wine" > /dev/null ||
  die "could not embed the macOS Game Mode Info.plist into Wine"
codesign -fs - "$L/x86_64-unix/wine" 2>/dev/null ||
  die "could not sign the prepared Wine binary"

# keep the shader cache of the previous engine
for c in "$engine"/lib64/mvkcache.bin.*; do [ -f "$c" ] && cp -p "$c" "$new/lib64/"; done
cat > "$new/siliconium.version" <<EOF
base=$base
kit=$(cat "$kit/VERSION" 2>/dev/null || echo dev)
x87sidecar=$(cat "$new/x87sidecar.version")
EOF
# An app downloaded with a browser is quarantined, and so is every file it
# writes: Gatekeeper then stops Wine from loading the engine's libraries
# ("winemetal.so Not Opened"). The engine is Siliconium's own: clear the flag.
xattr -dr com.apple.quarantine "$new" 2>/dev/null || true
sil_replace_engine "$engine" "$new" || die "could not switch to the new engine; the previous installation was preserved"
# Nothing the install downloaded is kept (an update takes Wine Gecko, MoltenVK
# and the x87 accelerator from this engine and downloads the engine again),
# nor what earlier builds kept there (Steam's installer). A CrossOver the
# player installed is never touched: only Siliconium's own download of it.
rm -f "$downloads"/siliconium-engine-*.tar.xz "$downloads"/wine-gecko-*.tar.xz \
  "$downloads"/MoltenVK-macos-*.tar "$downloads"/x87sidecar-*.tar.xz \
  "$downloads"/SteamSetup.exe
rm -rf "$downloads"/CrossOver-*.app "$downloads/cx.tmp"
rmdir "$downloads" 2>/dev/null || true
step "Engine ready"
