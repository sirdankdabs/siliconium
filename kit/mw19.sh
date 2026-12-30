#!/bin/bash
# Siliconium: Call of Duty: Modern Warfare (2019) (Your Own Game Files & Steam Library)
#
#   mw19.sh launch [--steam]
#                     Own Files: Rosetta 2 + Wine 11.0 + Apple GPTK 4 by default,
#                     or Wine 12 ARM64 CrossArch when MW19_ENGINE=crossarch.
#                     With --steam: launches Steam AppID 2000950 from Steam Library
#                     in isolated Steam MW2019 prefixes bridged to prefix-steam,
#                     defaulting to Wine 12 ARM64 CrossArch + GPTK 4 + Direct scanout
#                     on macOS 27+ (falling back to Rosetta 2 on macOS 15–26).
#   mw19.sh stop      stop MW2019, Ricochet driver, Steam client, wineserver, Game Mode, and restore HiDPI display
#   mw19.sh reset     reset MW2019's isolated Wine prefixes & staged engines (keeps game files)
#
# Strictly isolated from Black Ops 7, MW4, IW8-Mod (Warzone), Steam's classic prefix, Battle.net, and Plutonium:
#   - CrossArch (macOS 27+):   $home/cache/mw19-crossarch-engine/,
#                              $home/prefix-mw19-crossarch/ (Own Files),
#                              $home/prefix-mw19-steam-crossarch/ (Steam Library),
#                              $home/cache/mw19-crossarch/, DIRHELPER io.siliconium.mw19.crossarch.mtl*
#   - Rosetta 2 (macOS 15+):   $home/cache/mw19-native-engine/,
#                              $home/prefix-mw19-native/ (Own Files),
#                              $home/prefix-mw19-steam-native/ (Steam Library),
#                              $home/cache/mw19-native/, DIRHELPER io.siliconium.mw19.rosetta.mtl*
#   - Shared logs:             $home/logs/mw19/
#   - Launches directly from OWN_MW19_DIR or Steam's AppID 2000950 folder via prefix
#     symlink (C:\mw2019) with zero file duplication and zero modification of game files.
set -uo pipefail

kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$kit/tools/migrate.sh"
. "$kit/tools/dx12-common.sh"
. "$kit/tools/dx12-display.sh"
. "$kit/tools/crossarch-engine.sh"
sil_dx12_load_settings "$home/settings.conf"
mkdir -p "$home/logs" "$home/cache"
. "$kit/tools/dl-progress.sh"
. "$kit/tools/iw8-profile.sh"
[ -f "$kit/tools/crossarch-controllers.sh" ] && . "$kit/tools/crossarch-controllers.sh"

step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

mw19_engine="$home/cache/mw19-native-engine"
mw19_prefix="$home/prefix-mw19-native"
mw19_steam_prefix="$home/prefix-mw19-steam-native"
mw19_cache="$home/cache/mw19-native"
mw19_ca_engine="$home/cache/mw19-crossarch-engine"
mw19_ca_prefix="$home/prefix-mw19-crossarch"
mw19_steam_ca_prefix="$home/prefix-mw19-steam-crossarch"
mw19_ca_cache="$home/cache/mw19-crossarch"
mw19_logs="$home/logs/mw19"
mw19_steam_mode=0
mw19_steam_started=0
mw19_gptk4_dir="$home/cache/gptk4"
mw19_gptk4_fw="$mw19_gptk4_dir/D3DMetal.framework"
mw19_gptk4_ca_fw="$mw19_gptk4_dir/CrossArchitecture.framework"
mw19_native_payload="$kit/payload/bo7/native-wine"
mw19_ca_wine_url="https://github.com/callumgare/wine-mac-builds/releases/download/wine-macfixes-11.23-build8-macos-arm64/wine-macfixes-11.23-build8-macos-arm64.tar.xz"
mw19_ca_wine_sha256="8c201d6b3f7967790c528579186efd4633e526f759dd956a9ab04cc3514352f9"
mw19_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"
mw19_nop_dylib="$kit/payload/mw19/libmw19-rosetta-nop-x86_64.dylib"

mw19_macos_major() {
  declare -F sil_ca_macos_major >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  sil_ca_macos_major "$(mw19_macos_version)"
}

mw19_macos_version() {
  declare -F sil_ca_macos_version >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  sil_ca_macos_version MW19_MACOS_VERSION
}

mw19_macos_is_at_least_27_3() {
  declare -F sil_ca_macos_is_27_3_plus >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  sil_ca_macos_is_27_3_plus "$(mw19_macos_version)"
}

mw19_os_build() {
  declare -F sil_dx12_os_build >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/dx12-common.sh" ] || . "$kit/tools/dx12-common.sh"
  sil_dx12_os_build MW19_OS_BUILD
}

mw19_gptk4_compare_4_0b4() {   # <version> -> older|exact|newer|unknown
  declare -F sil_ca_gptk4_compare_4_0b4 >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  sil_ca_gptk4_compare_4_0b4 "${1:-}"
}

mw19_warn_gptk4_compat() {   # <gptk4_ver> <log_file> [abi_checked] [ca_abi]
  local ver=$1 log_file=$2 abi_checked=${3:-0} ca_abi=${4:-} cmp_res
  cmp_res=$(mw19_gptk4_compare_4_0b4 "$ver")
  if [ "$cmp_res" = "older" ] && mw19_macos_is_at_least_27_3; then
    printf '%s WARNING: Imported GPTK 4 (%s) is older than D3DMetal-4.0b4 on macOS %s; re-import Apple GPTK 4.0b4+ to avoid macOS 27.3+ shader/CrossArch regressions.\n' \
      "$(date +%FT%T)" "$ver" "$(mw19_macos_version)" >> "$log_file"
  fi
  if [ "$abi_checked" = 1 ] && [ -z "$ca_abi" ]; then
    case "$cmp_res" in
      newer|older)
        printf '%s WARNING: ARM64EC ABI gate fell back to standard (GPTK 4=%s, expected D3DMetal-4.0b4); private CrossArchitecture hooks are disabled.\n' \
          "$(date +%FT%T)" "${ver:-unknown}" >> "$log_file"
        ;;
    esac
  fi
}

mw19_find_file_ci() {   # <dir> <filename> -> prints matching path (fast even with 50k+ .ff files)
  sil_dx12_find_file_ci "$1" "$2"
}

mw19_gptk4_bin() {
  sil_ca_gptk4_bin "$mw19_gptk4_fw"
}

mw19_gptk4_version() {
  [ -n "$(mw19_gptk4_bin)" ] || return 0
  sil_ca_gptk4_version "$mw19_gptk4_dir"
}

mw19_has_gptk4() {
  [ -n "$(mw19_gptk4_bin)" ] &&
    [ -f "$mw19_gptk4_dir/external/libd3dshared.dylib" ] &&
    [ -f "$mw19_gptk4_dir/wine/x86_64-windows/d3d12.dll" ] &&
    [ -f "$mw19_native_payload/x86_64-unix/ntdll.so" ]
}

mw19_has_gptk4_crossarch() {
  sil_ca_has_gptk4_crossarch "$mw19_gptk4_dir" "$mw19_ca_overlay" "$(mw19_macos_major).0" 0
}

mw19_resolve_engine() {
  local req="${MW19_ENGINE:-auto}"
  case "$req" in
    auto|crossarch|arm64|'') ;;
    *)
      if [ "${1:-}" != "--quiet" ]; then
        printf '==> Note: Ignoring deprecated MW19_ENGINE=%s (Modern Warfare is CrossArchitecture-only on macOS 27+).\n' "$req" >&2
      fi
      ;;
  esac
  printf 'crossarch\n'
}

mw19_check_platform() {
  local is_arm64 os_ver os_major
  is_arm64=$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)
  if [ "$is_arm64" != "1" ] && [ "$(uname -m 2>/dev/null || true)" != "arm64" ]; then
    die "Call of Duty: Modern Warfare (2019) requires an Apple Silicon Mac (M1 or newer)."
  fi
  os_ver=$(mw19_macos_version)
  os_major=${os_ver%%.*}
  case "$os_major" in ''|*[!0-9]*) os_major=0 ;; esac
  if [ "$os_major" -lt 27 ]; then
    die "Call of Duty: Modern Warfare (2019) requires macOS 27 or newer for Wine ARM64 CrossArchitecture (detected macOS ${os_ver})."
  fi
  if ! mw19_has_gptk4_crossarch; then
    die "Call of Duty: Modern Warfare (2019) requires macOS 27+ and Apple Game Porting Toolkit 4 (with CrossArchitecture). Click Import GPTK 4… on the Modern Warfare row or in its Settings panel to import the full Apple Developer GPTK 4 .dmg."
  fi
}

mw19_ensure_crossarch_engine() (  # <game exe>
  set -o pipefail
  mw19_has_gptk4_crossarch || die "Native ARM64 CrossArchitecture requires macOS 27+ and Apple GPTK 4 (with CrossArchitecture.framework)."
  . "$kit/tools/digest.sh" || die "Missing file integrity helpers."
  . "$kit/tools/iw8-crossarch-abi.sh" || die "Missing IW8 version check."
  . "$kit/tools/mw19-wine-context.sh" || die "Missing MW2019 Wine module checks."
  [ -f "$kit/tools/crossarch-engine.sh" ] && . "$kit/tools/crossarch-engine.sh"

  local sig_expected dl_cache tar_file stage="" top got_sha f bn
  local kernel_sha delta="$kit/payload/mw19/wine-arm64ec-guest-context.bsdiff"
  kernel_sha=$(sil_mw19_wine_kernel "$1") || die "Could not select the MW2019 Wine module."
  sig_expected=$({
    printf 'mw19-ca-v3\n%s\n' "$kernel_sha"
    printf '%s\n' "$mw19_ca_wine_sha256"
    cat "$mw19_gptk4_dir/VERSION" 2>/dev/null || true
    sil_digest_files "$mw19_ca_overlay" \
      "$mw19_gptk4_dir/external/libd3dshared.dylib" \
      "$mw19_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so" \
      "$mw19_gptk4_dir/wine/aarch64-windows/libcrossarchitecture.dll" \
      "$mw19_gptk4_dir/wine/aarch64-windows/d3d12.dll"
  } | /usr/bin/openssl dgst -sha256 -r | awk '{print $1}') ||
    die "Could not verify the MW2019 ARM64 runtime files."
  [[ $sig_expected =~ ^[0-9a-f]{64}$ ]] || die "Missing MW2019 ARM64 engine signature."

  if [ -x "$mw19_ca_engine/bin/wine" ] &&
     [ -x "$mw19_ca_engine/bin/wineserver" ] &&
     [ -f "$mw19_ca_engine/.sil-mw19-ca-sig" ] &&
     [ "$(cat "$mw19_ca_engine/.sil-mw19-ca-sig" 2>/dev/null || true)" = "$sig_expected" ] &&
     sil_mw19_kernel_matches "$mw19_ca_engine" "$kernel_sha" &&
     [ -d "$mw19_ca_engine/lib/wine/aarch64-unix/wine.app" ] &&
     [ -e "$mw19_ca_engine/lib/external/CrossArchitecture.framework" ] &&
     [ -e "$mw19_ca_engine/lib/external/D3DMetal.framework" ] &&
     { [ ! -f "$mw19_ca_engine/lib/wine/aarch64-unix/winebus.so" ] ||
       { [ -f "$kit/tools/crossarch-controllers.sh" ] && . "$kit/tools/crossarch-controllers.sh" && sil_ca_winebus_has_sdl "$mw19_ca_engine"; }; } &&
     { ! declare -F sil_ca_engine_layout_ok >/dev/null 2>&1 ||
       sil_ca_engine_layout_ok "$mw19_ca_engine" "$home" "${SIL_CA_WINE_VERSION:-wine-macfixes-11.23-build8-macos-arm64}" "$mw19_ca_wine_sha256" "$mw19_ca_overlay"; }; then
    return 0
  fi

  mkdir -p "$home/cache" || die "Could not create Siliconium cache directory."
  /usr/bin/shlock -p $$ -f "$mw19_ca_engine.pid" || die "Cannot lock the Modern Warfare CrossArchitecture engine cache."
  trap 'if [ -n "$stage" ]; then rm -rf "$stage"; fi; rm -f "$mw19_ca_engine.pid"' EXIT
  . "$kit/tools/engine-swap.sh" || die "Missing engine staging helpers."
  sil_recover_engine "$mw19_ca_engine" || die "Could not restore the previous MW2019 ARM64 engine."

  dl_cache="$home/cache/bo7-crossarch-downloads"
  tar_file="$dl_cache/wine-macfixes-11.23-build8-macos-arm64.tar.xz"
  mkdir -p "$dl_cache"
  stage=$(mktemp -d "$home/cache/mw19-crossarch-engine.tmp.XXXXXX") || die "Could not create CrossArchitecture staging folder."
  if declare -F sil_ca_stage_shared_engine >/dev/null 2>&1; then
    step "Staging Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 engine for Modern Warfare"
    # Materialize ntoskrnl.exe as a private per-game copy so MW2019's bspatch & digest checks never touch the shared base.
    top=$(sil_ca_stage_shared_engine "$home" "$tar_file" "" "$mw19_ca_wine_url" \
      "${SIL_CA_WINE_VERSION:-wine-macfixes-11.23-build8-macos-arm64}" "$mw19_ca_wine_sha256" \
      "$mw19_ca_overlay" "$stage" "Downloading Native ARM64 Wine Runtime" \
      "lib/wine/aarch64-windows/ntoskrnl.exe") ||
      die "Failed to download or stage shared ARM64 Wine runtime for Modern Warfare."
  else
    if [ ! -f "$tar_file" ] || [ "$(/usr/bin/shasum -a 256 "$tar_file" 2>/dev/null | awk '{print $1}')" != "$mw19_ca_wine_sha256" ]; then
      rm -f "$tar_file.part"
      step "Downloading Signed ARM64 Wine Runtime for CrossArchitecture (one-time · 172 MB)"
      sil_curl_progress "Downloading Native ARM64 Wine Runtime" 172 "$tar_file.part" -fSL --retry 3 "$mw19_ca_wine_url" || {
        rm -f "$tar_file.part"
        die "Failed to download signed ARM64 Wine runtime."
      }
      got_sha=$(/usr/bin/shasum -a 256 "$tar_file.part" 2>/dev/null | awk '{print $1}')
      [ "$got_sha" = "$mw19_ca_wine_sha256" ] || { rm -f "$tar_file.part"; die "ARM64 Wine runtime failed SHA-256 verification."; }
      mv -f "$tar_file.part" "$tar_file"
    fi

    step "Staging Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 engine for Modern Warfare"
    /usr/bin/tar -xJf "$tar_file" -C "$stage" || die "Failed to extract ARM64 Wine runtime."
    top=$(find "$stage" -mindepth 1 -maxdepth 1 -type d | head -n 1)
    [ -n "$top" ] && [ -d "$top/lib/wine/aarch64-unix/wine.app" ] || die "Extracted ARM64 Wine archive is missing wine.app."

    # Overlay Siliconium's optimized Wine 12 CrossArchitecture modules while
    # preserving stock SDL2-enabled winebus.so if the overlay lacks SDL support
    # (required for DualShock 4, DualSense, Xbox, and Switch Pro XInput routing).
    cp -f "$top/lib/wine/aarch64-unix/winebus.so" "$top/lib/wine/aarch64-unix/winebus.so.stock" 2>/dev/null || true
    /bin/bash "$kit/tools/crossarch-overlay.sh" "$mw19_ca_overlay" "$top" || die "Failed to apply Siliconium CrossArchitecture overlay."
    if [ -f "$top/lib/wine/aarch64-unix/winebus.so.stock" ]; then
      if [ -f "$kit/tools/crossarch-controllers.sh" ]; then
        . "$kit/tools/crossarch-controllers.sh"
        if ! sil_ca_winebus_has_sdl "$top"; then
          mv -f "$top/lib/wine/aarch64-unix/winebus.so.stock" "$top/lib/wine/aarch64-unix/winebus.so"
        else
          rm -f "$top/lib/wine/aarch64-unix/winebus.so.stock"
        fi
      elif ! { /usr/bin/strings "$top/lib/wine/aarch64-unix/winebus.so" 2>/dev/null || true; } | grep -Fq 'SDL_Init'; then
        mv -f "$top/lib/wine/aarch64-unix/winebus.so.stock" "$top/lib/wine/aarch64-unix/winebus.so"
      else
        rm -f "$top/lib/wine/aarch64-unix/winebus.so.stock"
      fi
    fi
  fi
  if [ "$kernel_sha" = "$sil_mw19_context_kernel" ]; then
    sil_mw19_stage_wine_context "$top" "$delta" || die "Could not verify or apply the MW2019 ARM64 Wine update."
  fi
  sil_mw19_kernel_matches "$top" "$kernel_sha" || die "MW2019 ARM64 Wine module verification failed."

  # Link user-imported Apple GPTK 4 frameworks & ARM64 Wine modules (never bundled in Siliconium)
  mkdir -p "$top/lib/external"
  ln -sfn "$mw19_gptk4_fw" "$top/lib/external/D3DMetal.framework"
  ln -sfn "$mw19_gptk4_ca_fw" "$top/lib/external/CrossArchitecture.framework"
  ln -sfn "$mw19_gptk4_dir/external/libd3dshared.dylib" "$top/lib/external/libd3dshared.dylib"
  for f in "$mw19_gptk4_dir/wine/aarch64-unix"/*.so; do
    [ -f "$f" ] || continue
    bn=$(basename "$f")
    case "$bn" in
      d3d10.so|d3d11.so|d3d12.so|d3d12core.so|dxgi.so|nvapi64.so|nvngx-on-metalfx.so|nvngx.so|_nvngx.so) continue ;;
    esac
    rm -f "$top/lib/wine/aarch64-unix/$bn"
    cp -f "$f" "$top/lib/wine/aarch64-unix/$bn" || die "Could not stage $bn."
  done
  # libd3dshared.dylib resolves D3DMetal.framework via @loader_path, so D3D/DXGI/NVNGX unixlibs
  # MUST remain symlinks into lib/external/libd3dshared.dylib.
  for bn in d3d10.so d3d11.so d3d12.so d3d12core.so dxgi.so nvapi64.so nvngx-on-metalfx.so; do
    ln -sfn "../../external/libd3dshared.dylib" "$top/lib/wine/aarch64-unix/$bn" || die "Could not link $bn."
  done
  ln -sfn "nvngx-on-metalfx.so" "$top/lib/wine/aarch64-unix/nvngx.so"
  ln -sfn "nvngx-on-metalfx.so" "$top/lib/wine/aarch64-unix/_nvngx.so"
  for f in "$mw19_gptk4_dir/wine/aarch64-windows"/*.dll; do
    [ -f "$f" ] || continue
    bn=$(basename "$f")
    rm -f "$top/lib/wine/aarch64-windows/$bn"
    cp -f "$f" "$top/lib/wine/aarch64-windows/$bn" || die "Could not stage $bn."
  done
  if [ -f "$mw19_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" ]; then
    rm -f "$top/lib/wine/aarch64-windows/nvngx.dll" "$top/lib/wine/aarch64-windows/_nvngx.dll"
    cp -f "$mw19_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$top/lib/wine/aarch64-windows/nvngx.dll"
    cp -f "$mw19_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$top/lib/wine/aarch64-windows/_nvngx.dll"
  fi
  xattr -drs com.apple.quarantine "$top" 2>/dev/null || true
  printf '%s\n' "$sig_expected" > "$top/.sil-mw19-ca-sig" || die "Could not save the MW2019 engine signature."
  [[ -x "$top/bin/wineserver" && -d "$top/lib/external/CrossArchitecture.framework" &&
     -d "$top/lib/external/D3DMetal.framework" && -f "$top/lib/external/libd3dshared.dylib" ]] ||
    die "Incomplete MW2019 CrossArchitecture runtime."
  sil_replace_engine "$mw19_ca_engine" "$top" .sil-mw19-ca-sig bin/wine ||
    die "Could not finalize CrossArchitecture engine for Modern Warfare."
)

mw19_sync_own_engine_module() {   # <base_engine> <module_name>
  local base=$1 mod=$2
  local driver="$base/lib/wine/x86_64-unix/$mod"
  local patched="$kit/payload/x86_64-unix/$mod" allow digest staged
  [ -f "$kit/launch.sh" ] && [ -f "$patched" ] && [ -f "$driver" ] &&
    grep -Fxq 'base=own 0.2.3' "$base/siliconium.version" 2>/dev/null || return 0
  cmp -s "$driver" "$patched" && return 0
  allow=$(awk -v m="$mod" '
    $1 == "install_own_engine_module" && $2 == m { in_blk = 1 }
    in_blk {
      for (i = 1; i <= NF; i++) {
        if (length($i) == 64 && $i ~ /^[0-9a-f]+$/) printf "%s ", $i
      }
      if ($0 ~ /\|\|/) exit
    }
  ' "$kit/launch.sh" 2>/dev/null)
  [ -n "$allow" ] || return 0
  digest=$(/usr/bin/shasum -a 256 < "$driver" 2>/dev/null) || return 1
  case " $allow " in
    *" ${digest%% *} "*) ;;
    *) return 0 ;;
  esac
  staged=$(mktemp "$driver.XXXXXX") || return 1
  if ! cp -p "$patched" "$staged" ||
     { ! codesign -v "$staged" 2>/dev/null && ! codesign -fs - "$staged" 2>/dev/null; } ||
     { [ ! -e "$driver.sil-original" ] && ! ln "$driver" "$driver.sil-original"; } ||
     ! mv -f "$staged" "$driver"; then
    rm -f "$staged"
    return 1
  fi
}

mw19_ensure_engine() {
  local base="$home/engine"
  if [ ! -x "$base/lib/wine/x86_64-unix/wine" ] || [ ! -x "$base/bin/wineserver" ]; then
    step "Installing Siliconium Wine engine (one-time setup)"
    /bin/bash "$kit/install-engine.sh" || die "Could not install Siliconium Wine engine."
  fi
  mw19_sync_own_engine_module "$base" winemac.so || true
  mw19_sync_own_engine_module "$base" ntdll.so || true

  . "$kit/tools/native-wine.sh" || die "Missing native Wine helpers."
  sil_native_prepare "$base" "$mw19_native_payload" "$mw19_gptk4_dir" "$mw19_engine" \
    ".sil-mw19-sig" "Modern Warfare" || die "Could not prepare the Modern Warfare engine."
}

# Dynamically detect the Ricochet kernel driver service name from the game folder
# (bootstrap.data.bin, start_game_.py, !start_cod.bat, or installscript_*.vdf) so
# Steam, Battle.net, 1.64 WZ, and custom offline builds all work without hardcoding.
mw19_detect_driver_name_explicit() {   # <game_dir>
  local d=$1 name="" f=""
  f=$(mw19_find_file_ci "$d" "bootstrap.data.bin" 2>/dev/null || true)
  if [ -n "$f" ] && [ -f "$f" ]; then
    name=$(/usr/bin/strings "$f" 2>/dev/null | LC_ALL=C awk '
      !found && match($0, /atvi-(brynhildr|randgrid)[A-Za-z0-9_-]*/) {
        print substr($0, RSTART, RLENGTH); found = 1
      }' || true)
  fi
  if [ -z "$name" ]; then
    f=$(mw19_find_file_ci "$d" "start_game_.py" 2>/dev/null || true)
    if [ -n "$f" ] && [ -f "$f" ]; then
      name=$(LC_ALL=C awk '
        !found && /^[[:space:]]*driver_name[[:space:]]*=[[:space:]]*[\x27"][A-Za-z0-9_-]+[\x27"]/ {
          line = $0
          sub(/^[[:space:]]*driver_name[[:space:]]*=[[:space:]]*[\x27"]/, "", line)
          sub(/[\x27"].*$/, "", line)
          print line; found = 1
        }' "$f" 2>/dev/null || true)
    fi
  fi
  if [ -z "$name" ]; then
    f=$(mw19_find_file_ci "$d" "!start_cod.bat" 2>/dev/null || true)
    if [ -n "$f" ] && [ -f "$f" ]; then
      name=$(LC_ALL=C awk '
        !found && /^[[:space:]]*[Ss][Ee][Tt][[:space:]]+DRIVERNAME=[A-Za-z0-9_-]+/ {
          line = $0
          sub(/^[[:space:]]*[Ss][Ee][Tt][[:space:]]+DRIVERNAME=/, "", line)
          sub(/[^A-Za-z0-9_-].*$/, "", line)
          print line; found = 1
        }' "$f" 2>/dev/null || true)
    fi
  fi
  if [ -z "$name" ]; then
    while IFS= read -r f; do
      [ -n "$f" ] && [ -f "$f" ] || continue
      name=$(LC_ALL=C awk '
        !found && match($0, /atvi-(brynhildr|randgrid)[A-Za-z0-9_-]*/) {
          print substr($0, RSTART, RLENGTH); found = 1
        }' "$f" 2>/dev/null || true)
      [ -n "$name" ] && break
    done < <(find "$d" -maxdepth 1 -type f -iname 'installscript_*.vdf' 2>/dev/null | LC_ALL=C sort)
  fi
  printf '%s\n' "$name"
}

mw19_select_driver() {   # <game_dir> -> prints path to matching brynhildr.sys or Randgrid.sys
  local d=$1 bryn="" rand="" explicit=""
  bryn=$(mw19_find_file_ci "$d" "brynhildr.sys" 2>/dev/null || true)
  rand=$(mw19_find_file_ci "$d" "Randgrid.sys" 2>/dev/null || true)
  if [ -n "$bryn" ] && [ -n "$rand" ]; then
    explicit=$(mw19_detect_driver_name_explicit "$d")
    case "$explicit" in
      *[Rr][Aa][Nn][Dd][Gg][Rr][Ii][Dd]*) printf '%s\n' "$rand"; return 0 ;;
      *) printf '%s\n' "$bryn"; return 0 ;;
    esac
  fi
  if [ -n "$bryn" ]; then
    printf '%s\n' "$bryn"
  elif [ -n "$rand" ]; then
    printf '%s\n' "$rand"
  fi
}

mw19_detect_driver_name() {   # <game_dir> [driver_filename]
  local d=$1 drv_file=${2:-} name=""
  name=$(mw19_detect_driver_name_explicit "$d")
  if [ -z "$name" ]; then
    case "$drv_file" in
      [Rr]andgrid.[Ss][Yy][Ss]) name="atvi-randgrid_sr" ;;
      *)
        if mw19_find_file_ci "$d" "steam_api64.dll" >/dev/null 2>&1; then
          name="atvi-brynhildr_steam_iw8"
        else
          name="atvi-brynhildr"
        fi
        ;;
    esac
  fi
  printf '%s\n' "$name"
}

mw19_detect_launch_args() {   # <game_dir> -> prints newline-separated args
  local d=$1 bat="" parsed=""
  bat=$(mw19_find_file_ci "$d" "_startgame.bat" 2>/dev/null || true)
  if [ -n "$bat" ] && [ -f "$bat" ]; then
    parsed=$(/usr/bin/python3 -I -c 'import re, sys
txt = open(sys.argv[1], "r", errors="replace").read()
for line in txt.splitlines():
    s = line.strip()
    if not s or s.lower().startswith(("rem ", "::", "echo ")):
        continue
    m = re.search(r"ModernWarfare\.exe[\"\x27]?\s+(.*)$", s, re.I)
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

mw19_start_ca_wineserver() {
  local shim="$kit/payload/mw4/libmw4-msync-vmmap.dylib"
  local mlog=0 mtarget="/dev/null"
  if [ "${MW19_MSYNC_LOG:-0}" != 0 ]; then
    mlog=1
    mtarget="${1:-/dev/null}"
  fi
  declare -F sil_ca_start_wineserver >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  if declare -F sil_ca_start_wineserver >/dev/null 2>&1; then
    sil_ca_start_wineserver "${WINESERVER:-}" -p60 "$shim" "${MW19_MSYNC_FIX:-1}" "$mtarget" "$mlog" || true
  elif [ "${MW19_MSYNC_FIX:-1}" != 0 ] && [ -f "$shim" ]; then
    if [ "$mlog" = 1 ]; then
      MW4_MSYNC_LOG=1 DYLD_INSERT_LIBRARIES="$shim" "$WINESERVER" -p60 >> "$mtarget" 2>&1 || true
    else
      DYLD_INSERT_LIBRARIES="$shim" "$WINESERVER" -p60 >> "$mtarget" 2>&1 || true
    fi
  else
    "$WINESERVER" -p60 2>/dev/null || true
  fi
}

mw19_stop_wineserver() {
  local ws="${1:-${WINESERVER:-}}" wait_pid="" i=0
  declare -F sil_ca_stop_wineserver >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  if declare -F sil_ca_stop_wineserver >/dev/null 2>&1; then
    sil_ca_stop_wineserver "$ws"
    return $?
  fi
  [ -n "$ws" ] && [ -x "$ws" ] || return 0
  "$ws" -k 2>/dev/null || true
  "$ws" -w 2>/dev/null &
  wait_pid=$!
  while [ "$i" -lt 25 ] && kill -0 "$wait_pid" 2>/dev/null; do sleep 0.1; i=$((i + 1)); done
  if kill -0 "$wait_pid" 2>/dev/null; then "$ws" -k9 2>/dev/null || true; kill -TERM "$wait_pid" 2>/dev/null || true; fi
  wait "$wait_pid" 2>/dev/null || true
}

mw19_has_metalfx_dll() {   # <arch_subdir> [gptk4_dir] [sys32_dir]
  declare -F sil_ca_has_metalfx_dll >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  sil_ca_has_metalfx_dll "$1" "${2:-$mw19_gptk4_dir}" "${3:-}"
}

mw19_pre_metal_ca_abort() {   # <session_log>
  declare -F sil_dx12_pre_metal_ca_abort >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/dx12-common.sh" ] || . "$kit/tools/dx12-common.sh"
  sil_dx12_pre_metal_ca_abort "$1"
}

mw19_stop() {
  local dm_bin gpctl steam_ca_pfx steam_pfx
  steam_ca_pfx="${mw19_steam_ca_prefix:-${home:-}/prefix-mw19-steam-crossarch}"
  steam_pfx="${mw19_steam_prefix:-${home:-}/prefix-mw19-steam-native}"
  declare -F sil_dx12_display_restore >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/dx12-display.sh" ] || . "$kit/tools/dx12-display.sh"
  if [ "${home:-}" = "$HOME/Library/Application Support/Siliconium" ]; then
    pkill -TERM -if 'C:\\mw2019\\ModernWarfare\.exe' 2>/dev/null || true
  fi
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  if sil_dx12_display_should_restore_on_stop "${home:-}"; then
    sil_dx12_display_restore "$dm_bin" "$gpctl" "${home:-}" "$kit" "" 1
  fi
  if [ -n "${home:-}" ] && [ ! -L "$steam_ca_pfx" ] && [ -d "$steam_ca_pfx" ] && [ -x "$mw19_ca_engine/bin/wineserver" ]; then
    if declare -F mw19_steam_shutdown >/dev/null 2>&1 && [ -x "$mw19_ca_engine/bin/wine" ]; then
      mw19_steam_shutdown "$mw19_ca_engine/bin/wine" "$steam_ca_pfx" || true
    fi
    WINEPREFIX="$steam_ca_pfx" mw19_stop_wineserver "$mw19_ca_engine/bin/wineserver"
  fi
  if [ -n "${home:-}" ] && [ ! -L "$steam_pfx" ] && [ -d "$steam_pfx" ]; then
    if declare -F mw19_steam_shutdown >/dev/null 2>&1 && [ -x "$mw19_engine/lib/wine/x86_64-unix/wine" ]; then
      mw19_steam_shutdown "$mw19_engine/lib/wine/x86_64-unix/wine" "$steam_pfx" || true
    fi
    if [ -x "$mw19_engine/bin/wineserver" ]; then
      WINEPREFIX="$steam_pfx" mw19_stop_wineserver "$mw19_engine/bin/wineserver"
    elif [ -x "$home/engine/bin/wineserver" ]; then
      WINEPREFIX="$steam_pfx" mw19_stop_wineserver "$home/engine/bin/wineserver"
    fi
  fi
  if [ -d "$mw19_ca_prefix" ] && [ -x "$mw19_ca_engine/bin/wineserver" ]; then
    WINEPREFIX="$mw19_ca_prefix" mw19_stop_wineserver "$mw19_ca_engine/bin/wineserver"
  fi
  if [ -d "$mw19_prefix" ] && [ -x "$mw19_engine/bin/wineserver" ]; then
    WINEPREFIX="$mw19_prefix" mw19_stop_wineserver "$mw19_engine/bin/wineserver"
  elif [ -d "$mw19_prefix" ] && [ -x "$home/engine/bin/wineserver" ]; then
    WINEPREFIX="$mw19_prefix" mw19_stop_wineserver "$home/engine/bin/wineserver"
  fi
}

# Keep both engines' saves and cleanup inside real Wine user directories.
# Wine may initially link Documents to macOS. Replace only that link.
mw19_profile_dirs() {   # <prefix> prepare|cleanup
  /usr/bin/python3 -I - "$1" "$2" <<'PY'
import os
import shutil
import stat
import sys
from contextlib import ExitStack

prefix, action = sys.argv[1:]
if action not in ("prepare", "cleanup") or not os.path.isabs(prefix) or ".." in prefix.split("/"):
    raise SystemExit("Invalid Modern Warfare profile location or operation.")
if sys.platform == "darwin" and prefix.startswith(("/tmp/", "/var/")):
    prefix = "/private" + prefix

def directory(stack, parent, *parts, create=False):
    for name in parts:
        if create:
            try:
                os.mkdir(name, 0o700, dir_fd=parent)
            except FileExistsError:
                pass
        parent = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
        stack.callback(os.close, parent)
    return parent

game = "Call of Duty Modern Warfare"
with ExitStack() as root:
    parts = [s for s in prefix.split("/") if s and s != "."]
    users = directory(root, None, "/", *parts, "drive_c", "users")
    prepared = False
    for name in os.listdir(users):
        if name.startswith(".") or name.casefold() in ("public", "default", "all users", "default user"):
            continue
        if not stat.S_ISDIR(os.stat(name, dir_fd=users, follow_symlinks=False).st_mode):
            continue
        with ExitStack() as stack:
            user = directory(stack, users, name)
            if action == "prepare":
                try:
                    if stat.S_ISLNK(os.stat("Documents", dir_fd=user, follow_symlinks=False).st_mode):
                        os.unlink("Documents", dir_fd=user)
                except FileNotFoundError:
                    pass
                directory(stack, user, "Documents", game, "players", create=True)
                prepared = True
            try:
                report = directory(stack, user, "Documents", game, "report")
                if stat.S_ISREG(os.stat("~crash", dir_fd=report, follow_symlinks=False).st_mode):
                    os.unlink("~crash", dir_fd=report)
            except OSError:
                pass
            if action == "cleanup" and shutil.rmtree.avoids_symlink_attacks:
                try:
                    roaming = directory(stack, user, "AppData", "Roaming")
                    # macOS Python 3.9 lacks rmtree(dir_fd=). The cwd change
                    # stays in this helper and all other lookups use open FDs.
                    os.fchdir(roaming)
                    shutil.rmtree("r4v3n_steam_files")
                except OSError:
                    pass
    if action == "prepare" and not prepared:
        raise SystemExit("No local Wine user profile found for Modern Warfare.")
PY
}

# Shared Apple Silicon M1-M6+ hardware detection, display target resolution,
# one-time hardware-matched graphics/memory preset (omitting monitor size from
# hw_sig so plugging/unplugging a display never resets user graphics tweaks),
# and always-enforced IW8 stability guards.
mw19_tune_prefix() {   # <prefix> <stamp_name>
  local pfx=$1 stamp_name=$2
  local ram_gb cpu_brand gpu_weight gpu_score hw_detected cur_w=1920 cur_h=1080 cur_hz=60 eff_display_mode hw_sig
  declare -F sil_dx12_detect_hw >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/dx12-common.sh" ] || . "$kit/tools/dx12-common.sh"
  declare -F sil_dx12_display_current >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/dx12-display.sh" ] || . "$kit/tools/dx12-display.sh"

  sil_dx12_detect_hw 650

  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  sil_dx12_display_clear_stale "$dm_bin" "${home:-}" "$kit" always
  sil_dx12_display_current "$dm_bin"

  eff_display_mode="${STEAM_MW19_DISPLAY_MODE:-${DISPLAY_MODE:-1}}"
  target_res="" cfg_w="$cur_w" cfg_h="$cur_h"
  if [ -n "${MW19_RES:-}" ]; then
    target_res="$MW19_RES"
    if [ "$target_res" != "none" ]; then
      read -r cfg_w cfg_h <<< "$target_res"
    fi
  elif [ "$eff_display_mode" = 0 ]; then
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
    local plan_rc=0
    sil_dx12_display_plan "$dm_bin" "$cfg_w" "$cfg_h" "${home:-}/logs/displaymode.log" "Modern Warfare" "$cur_w" "$cur_h" || plan_rc=$?
    if [ "$plan_rc" -eq 2 ]; then
      target_res="none"
      cfg_w="$cur_w"; cfg_h="$cur_h"
    elif [ "$plan_rc" -eq 0 ]; then
      case "${sil_plan_w:-}" in [1-9]*) cfg_w="$sil_plan_w" ;; esac
      case "${sil_plan_h:-}" in [1-9]*) cfg_h="$sil_plan_h" ;; esac
      target_res="$cfg_w $cfg_h"
    fi
  fi

  if [ "$pcores" -ge 12 ]; then workers=8
  elif [ "$pcores" -ge 8 ]; then workers=6
  elif [ "$pcores" -ge 6 ]; then workers=4
  elif [ "$pcores" -ge 4 ]; then workers=3
  else workers=2; fi
  # On the 16 GB M1 Pro both playable 1.67 scenes used four workers.
  # Keep the existing tiers on other Macs and the explicit override below.
  if [ "$cpu_brand" = "Apple M1 Pro" ] && [ "$mem_gb" -eq 16 ] &&
     [ "$pcores" -eq 8 ] && [ "$gpu_cores" -eq 16 ]; then
    workers=4
  fi
  [ -n "${MW19_WORKERS:-}" ] && workers="$MW19_WORKERS"

  if [ "$mem_gb" -le 12 ]; then
    vram_scale="0.50"; tex_res="3"; shadow_res="Low"; render_res="80"; aa_mode="SMAA 1x"
  elif [ "$mem_gb" -le 20 ]; then
    # In the 1.67 Quality menu, 1659218611=2 is High and 1 is Normal.
    # Reduce streaming pressure. D3DMetal can still log unsupported
    # MakeResident/Evict during level changes on 16 GB machines.
    vram_scale="0.50"; tex_res="1"; shadow_res="Low"; render_res="85"; aa_mode="SMAA 1x"
  elif [ "$mem_gb" -le 36 ]; then
    render_res="100"; aa_mode="SMAA T2x"
    if [ "$mem_gb" -ge 32 ] && [ "$gpu_tier" -ge 2 ]; then
      vram_scale="0.75"; tex_res="0"; shadow_res="High"
    elif [ "$gpu_tier" -ge 2 ]; then
      vram_scale="0.65"; tex_res="1"; shadow_res="Normal"
    else
      vram_scale="0.60"; tex_res="1"; shadow_res="Low"
    fi
  else
    vram_scale="0.85"; tex_res="0"; shadow_res="High"; render_res="100"; aa_mode="SMAA T2x"
  fi
  [ -n "${MW19_VRAM_SCALE:-}" ] && vram_scale="$MW19_VRAM_SCALE"

  # Omit monitor resolution from hw_sig so plugging/unplugging an external
  # display never resets the player's customized in-game graphics settings.
  hw_sig="mw19-v5:M${chip_gen}:${mem_gb}g:${gpu_cores}g:t${gpu_tier}:${pcores}p:w${workers}:${tex_res}:${shadow_res}:${render_res}:${vram_scale}"

  if [ "$stamp_name" = .sil-mw19-ca-hw-sig ]; then
    stamp_name=$(sil_mw19_import_players "$mw19_prefix" "$pfx" "$hw_sig") ||
      die "Could not safely import the Modern Warfare profile."
  fi
  sil_iw8_tune_profiles "$pfx" "$stamp_name" "$hw_sig" \
    "${MW19_PERF_TUNE:-1}" "${MW19_BORDERLESS:-1}" "$mem_gb" "$vram_scale" "$workers" \
    "${cfg_w}x${cfg_h}" "$render_res" "$tex_res" "$shadow_res" "$aa_mode" ||
    die "Could not safely update the IW8 settings in the Wine prefix."
}

# Separate Metal caches and conservative shader settings for ARM64EC.
# Sets caller-visible mw19_eff_stage_bc, mw19_eff_rm, mw19_eff_vram_cap, flush_frag_nan.
# The verified Rosetta defaults and in-game quality profile are independent.
mw19_crossarch_metal() {
  local precise=1 drawables=2
  local fast_ir="${MW19_D3DM_FAST_IR:-${MW19_FAST_IR:-0}}"
  local raw_stage_bc="" raw_coh="" raw_uat="" raw_rsc="" raw_ftu="" raw_ffn="" raw_rm="" raw_vram_mb=""
  [ "$fast_ir" = 0 ] || precise=0
  # Match IW8-Mod/BO7/BO6/Cold War/MW4 triple-buffering default across all
  # Apple Silicon generations (M1-M6+): 3 drawables on >=16 GB, 2 on <=12 GB.
  if [ "${mem_gb:-16}" -ge 16 ]; then
    drawables=3
  else
    drawables=2
  fi
  # Only MW2019 CrossArch reads this preference. Keep the launch override below.
  case "${MW19_CA_DRAWABLES:-}" in
    2|3) drawables="$MW19_CA_DRAWABLES" ;;
  esac
  export D3DM_MTL4="${MW19_D3DM_MTL4:-0}"
  export D3DM_BOUNDS_CHECK="${MW19_D3DM_BOUNDS_CHECK:-$precise}"
  export D3DM_SAMPLE_NAN_TO_ZERO="${MW19_D3DM_SAMPLE_NAN_TO_ZERO:-$precise}"
  export D3DM_FLUSH_POS_INF_TO_NAN="${MW19_D3DM_FLUSH_POS_INF_TO_NAN:-$precise}"
  export D3DM_POSITION_INVARIANCE="${MW19_D3DM_POSITION_INVARIANCE:-$precise}"
  flush_frag_nan="${MW19_FLUSH_FRAG_NAN:-$precise}"
  if [ -n "${MW19_D3DM_EXE_OVERRIDE:-}" ]; then
    export D3DM_EXE_OVERRIDE="$MW19_D3DM_EXE_OVERRIDE"
  elif [ "$flush_frag_nan" != "0" ]; then
    # D3DMetal 4's built-in gotg.exe profile is identical to the default profile
    # except profile+0x26=1 (IRCompilerFlushFragmentColorNanToZero=true), enabling
    # fragment NaN-to-zero flush natively in CrossArch without DYLD_INSERT_LIBRARIES.
    export D3DM_EXE_OVERRIDE="gotg.exe"
  else
    export D3DM_EXE_OVERRIDE="MW19-Siliconium-CA"
  fi
  # Keep BO7's LLVM/AIR overrides unset by default on IW8 (2019 DX12 shaders)
  # to prevent terrain/lighting corruption; opt-in via MW19_*=1 for experiments.
  if [ "${MW19_AIR_DISCARD_NORETURN:-0}" != 0 ]; then export AIR_DISCARD_FRAGMENT_NORETURN="$MW19_AIR_DISCARD_NORETURN"; else unset AIR_DISCARD_FRAGMENT_NORETURN; fi
  if [ "${MW19_METALFE_REASSOCIATE:-0}" != 0 ]; then export METALFE_EARLY_REASSOCIATE="$MW19_METALFE_REASSOCIATE"; else unset METALFE_EARLY_REASSOCIATE; fi
  if [ "${MW19_AGX3_HOIST:-0}" != 0 ]; then export LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF="$MW19_AGX3_HOIST"; else unset LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF; fi

  # Shared Metal 4 optimizer interposer (libdx12-metal4-opt-arm64.dylib):
  # - Per-stage D3DM_BOUNDS_CHECK (MW19_STAGE_BC=1 default, SIL_BC_STAGE_MASK=0x100
  #   Compute-only / Graphics bc=0): eliminates AGX compiled-variants footprint
  #   overflow on Metal 3/4 across M1-M5+ while preserving Compute OOB safety.
  # - Dynamic DXGI/NVAPI VRAM budget cap on <=20 GB unified-memory Macs
  #   (3584 / 6144 / 8192 MiB; unset on >=24 GB or when overridden to 0/off).
  # - MetalFX reactiveMaskMode=0 when MetalFX & metal4-opt are active.
  # - Keep SIL_IR_COHERENT_MASK and Wave A2 IR knobs opt-in on MW2019 1.67.
  # - Explicitly export SIL_STAGE_BC=0 whenever per-stage BC is inactive so
  #   attaching libdx12-metal4-opt-arm64.dylib for VRAM cap never falls back
  #   to its internal Hook 1 default.
  mw19_eff_stage_bc=0
  mw19_eff_rm=""
  mw19_eff_vram_cap=""
  if [ -n "${mw19_auto_cap_fix:-}" ] && [ "${SIL_CAP_FIX:-}" = "$mw19_auto_cap_fix" ]; then
    unset SIL_CAP_FIX
  fi
  if [ -n "${mw19_auto_eft_w3d:-}" ] && [ "${SIL_EFT_W3D_FIX:-}" = "$mw19_auto_eft_w3d" ]; then
    unset SIL_EFT_W3D_FIX
  fi
  mw19_eff_cap_fix=0
  mw19_eff_eft_w3d=0
  mw19_auto_cap_fix=""
  mw19_auto_eft_w3d=""
  local had_sil_cap=0 had_sil_eft=0
  [ -n "${SIL_CAP_FIX+x}" ] && had_sil_cap=1
  [ -n "${SIL_EFT_W3D_FIX+x}" ] && had_sil_eft=1
  local m4_opt_dylib="${kit:+${kit}/payload/dx12/libdx12-metal4-opt-arm64.dylib}"
  if [ -z "${kit:-}" ] || [ -f "$m4_opt_dylib" ]; then
    local raw_cap_fix="${MW19_CAP_FIX:-${SIL_CAP_FIX:-1}}" raw_eft_w3d="" ir_root="${mw19_ca_engine:-}"
    case "$raw_cap_fix" in
      0|off|OFF|disabled|DISABLED) mw19_eff_cap_fix=0 ;;
      *)                           mw19_eff_cap_fix=1 ;;
    esac
    export SIL_CAP_FIX="$mw19_eff_cap_fix"
    [ "$had_sil_cap" = 0 ] && mw19_auto_cap_fix="$mw19_eff_cap_fix"

    declare -F sil_dx12_ir_converter_uuid_matches >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/dx12-common.sh" ] || . "$kit/tools/dx12-common.sh"
    if { [ -z "$ir_root" ] || [ ! -e "$ir_root/lib/external/D3DMetal.framework" ]; } &&
       [ -n "${mw19_gptk4_dir:-}" ] && [ -e "${mw19_gptk4_dir}/D3DMetal.framework" ]; then
      ir_root="$mw19_gptk4_dir"
    fi
    if declare -F sil_dx12_ir_converter_uuid_matches >/dev/null 2>&1 &&
       sil_dx12_ir_converter_uuid_matches "$ir_root"; then
      raw_eft_w3d="${MW19_EFT_W3D_FIX:-${SIL_EFT_W3D_FIX:-1}}"
      case "$raw_eft_w3d" in
        0|off|OFF|disabled|DISABLED) mw19_eff_eft_w3d=0 ;;
        *)                           mw19_eff_eft_w3d=1 ;;
      esac
      export SIL_EFT_W3D_FIX="$mw19_eff_eft_w3d"
      [ "$had_sil_eft" = 0 ] && mw19_auto_eft_w3d="$mw19_eff_eft_w3d"
    else
      mw19_eff_eft_w3d=0
      [ "$had_sil_eft" = 0 ] && mw19_auto_eft_w3d=0
      export SIL_EFT_W3D_FIX=0
    fi
  else
    [ "$had_sil_cap" = 0 ] && mw19_auto_cap_fix=0
    [ "$had_sil_eft" = 0 ] && mw19_auto_eft_w3d=0
    export SIL_CAP_FIX=0
    export SIL_EFT_W3D_FIX=0
  fi
  if [ "${MW19_METAL4_OPT:-1}" != 0 ] && [ "${SIL_METAL4_OPT:-1}" != 0 ]; then
    declare -F sil_dx12_norm_mask >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/dx12-common.sh" ] || . "$kit/tools/dx12-common.sh"
    raw_uat="${MW19_IR_UNALIGNED_TYPED:-${SIL_IR_UNALIGNED_TYPED:-}}"
    case "$raw_uat" in
      0|1) export SIL_IR_UNALIGNED_TYPED="$raw_uat" ;;
      off|OFF|default|DEFAULT) unset SIL_IR_UNALIGNED_TYPED ;;
    esac
    raw_rsc="${MW19_IR_REDUCE_SINCOS:-${SIL_IR_REDUCE_SINCOS:-}}"
    case "$raw_rsc" in
      0|1) export SIL_IR_REDUCE_SINCOS="$raw_rsc" ;;
      off|OFF|default|DEFAULT) unset SIL_IR_REDUCE_SINCOS ;;
    esac
    raw_ftu="${MW19_IR_FLOAT_TO_UNORM:-${SIL_IR_FLOAT_TO_UNORM:-}}"
    case "$raw_ftu" in
      0|1) export SIL_IR_FLOAT_TO_UNORM="$raw_ftu" ;;
      off|OFF|default|DEFAULT) unset SIL_IR_FLOAT_TO_UNORM ;;
    esac
    raw_ffn="${MW19_IR_FLUSH_FRAG_NAN:-${SIL_IR_FLUSH_FRAG_NAN:-}}"
    case "$raw_ffn" in
      0|1) export SIL_IR_FLUSH_FRAG_NAN="$raw_ffn" ;;
      *)   unset SIL_IR_FLUSH_FRAG_NAN ;;
    esac

    raw_stage_bc="${MW19_STAGE_BC:-${SIL_STAGE_BC:-1}}"
    if [ "$D3DM_BOUNDS_CHECK" != 0 ] && [ "$raw_stage_bc" != 0 ]; then
      mw19_eff_stage_bc=1
      export SIL_STAGE_BC=1
      export SIL_BC_STAGE_MASK="${MW19_BC_STAGE_MASK:-${SIL_BC_STAGE_MASK:-0x100}}"
    else
      export SIL_STAGE_BC=0
      unset SIL_BC_STAGE_MASK
    fi

    raw_coh="${MW19_IR_COHERENT_MASK:-${SIL_IR_COHERENT_MASK:-}}"
    case "$raw_coh" in
      ''|off|OFF|default|DEFAULT|all|ALL)
        unset SIL_IR_COHERENT_MASK
        ;;
      *)
        export SIL_IR_COHERENT_MASK="$raw_coh"
        ;;
    esac

    if [ "${D3DM_ENABLE_METALFX:-1}" != 0 ]; then
      raw_rm="${MW19_MTLFX_REACTIVE_MODE:-${SIL_MTLFX_REACTIVE_MODE:-0}}"
      case "$raw_rm" in
        0|1|2)
          mw19_eff_rm="$raw_rm"
          export SIL_MTLFX_REACTIVE_MODE="$mw19_eff_rm"
          ;;
        auto|AUTO)
          mw19_eff_rm="0"
          export SIL_MTLFX_REACTIVE_MODE="0"
          ;;
        *)
          unset SIL_MTLFX_REACTIVE_MODE
          ;;
      esac
    else
      unset SIL_MTLFX_REACTIVE_MODE
    fi

    if [ -n "${MW19_VRAM_BUDGET_MB:-}" ]; then
      raw_vram_mb="$MW19_VRAM_BUDGET_MB"
    elif [ -n "${SIL_VRAM_BUDGET_MB:-}" ]; then
      raw_vram_mb="$SIL_VRAM_BUDGET_MB"
    elif [ -n "${mem_gb:-}" ]; then
      if [ "$mem_gb" -le 12 ]; then
        raw_vram_mb="3584"
      elif [ "$mem_gb" -le 16 ]; then
        raw_vram_mb="6144"
      elif [ "$mem_gb" -le 20 ]; then
        raw_vram_mb="8192"
      fi
    fi
    case "$raw_vram_mb" in
      ''|0|off|OFF|*[!0-9]*)
        unset SIL_VRAM_BUDGET_MB
        ;;
      *)
        if [ "$raw_vram_mb" -ge 2048 ] && [ "$raw_vram_mb" -le 131072 ]; then
          mw19_eff_vram_cap="$raw_vram_mb"
          export SIL_VRAM_BUDGET_MB="$mw19_eff_vram_cap"
        else
          unset SIL_VRAM_BUDGET_MB
        fi
        ;;
    esac
  else
    unset SIL_STAGE_BC SIL_BC_STAGE_MASK SIL_IR_COHERENT_MASK SIL_MTLFX_REACTIVE_MODE SIL_VRAM_BUDGET_MB \
          SIL_IR_UNALIGNED_TYPED SIL_IR_REDUCE_SINCOS SIL_IR_FLOAT_TO_UNORM SIL_IR_FLUSH_FRAG_NAN
  fi

  local bc_tag=0 sn_tag=0 fi_tag=0 pi_tag=0 ov_tag="" ov_hash="" cache_suffix os_build
  [ "$D3DM_BOUNDS_CHECK" != 0 ] && bc_tag=1
  [ "$D3DM_SAMPLE_NAN_TO_ZERO" != 0 ] && sn_tag=1
  [ "$D3DM_FLUSH_POS_INF_TO_NAN" != 0 ] && fi_tag=1
  [ "$D3DM_POSITION_INVARIANCE" != 0 ] && pi_tag=1
  cache_suffix="io.siliconium.mw19.crossarch.mtl${D3DM_MTL4}.bc${bc_tag}.nan${sn_tag}${fi_tag}.pi${pi_tag}"
  if [ "$D3DM_EXE_OVERRIDE" = "gotg.exe" ]; then
    cache_suffix="${cache_suffix}.fnf1"
  elif [ "$D3DM_EXE_OVERRIDE" = "MW19-Siliconium-CA" ]; then
    cache_suffix="${cache_suffix}.fnf0"
  else
    ov_tag=$(printf '%s' "$D3DM_EXE_OVERRIDE" | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9' | /usr/bin/cut -c1-24)
    ov_hash=$(printf '%s' "$D3DM_EXE_OVERRIDE" | /usr/bin/shasum -a 256 | /usr/bin/awk '{print substr($1, 1, 6)}')
    cache_suffix="${cache_suffix}.ov${ov_tag:-custom}_${ov_hash}"
  fi
  [ -n "${AIR_DISCARD_FRAGMENT_NORETURN:-}" ] && cache_suffix="${cache_suffix}.air1"
  [ -n "${METALFE_EARLY_REASSOCIATE:-}" ] && cache_suffix="${cache_suffix}.reassoc1"
  [ -n "${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-}" ] && cache_suffix="${cache_suffix}.hoist1"
  case "${D3DM_MIN_LOD_CLAMP:-}" in 0|1) cache_suffix="${cache_suffix}.mlc${D3DM_MIN_LOD_CLAMP}" ;; esac
  case "${D3DM_LOD_BIAS:-}" in 0|1) cache_suffix="${cache_suffix}.ldb${D3DM_LOD_BIAS}" ;; esac
  if [ "${MW19_METAL4_OPT:-1}" != 0 ] && [ "${SIL_METAL4_OPT:-1}" != 0 ]; then
    if [ "$mw19_eff_stage_bc" = 1 ]; then
      local eff_sbm_tag="100"
      if [ -n "${SIL_BC_STAGE_MASK:-}" ] && declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
        eff_sbm_tag=$(sil_dx12_norm_mask "$SIL_BC_STAGE_MASK" sbm)
        [ -n "$eff_sbm_tag" ] || eff_sbm_tag="100"
      fi
      cache_suffix="${cache_suffix}.sbm${eff_sbm_tag}"
    fi
    if [ -n "${SIL_SAMPLE_NAN_STAGE_MASK:-}" ]; then
      local eff_snm_tag=""
      if declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
        eff_snm_tag=$(sil_dx12_norm_mask "$SIL_SAMPLE_NAN_STAGE_MASK" stage3)
      fi
      [ -n "$eff_snm_tag" ] && cache_suffix="${cache_suffix}.snm${eff_snm_tag}"
    fi
    case "${SIL_IR_UNALIGNED_TYPED:-}" in 0|1) cache_suffix="${cache_suffix}.uat${SIL_IR_UNALIGNED_TYPED}" ;; esac
    case "${SIL_IR_REDUCE_SINCOS:-}" in 0|1) cache_suffix="${cache_suffix}.rsc${SIL_IR_REDUCE_SINCOS}" ;; esac
    case "${SIL_IR_FLOAT_TO_UNORM:-}" in 0|1) cache_suffix="${cache_suffix}.ftu${SIL_IR_FLOAT_TO_UNORM}" ;; esac
    case "${SIL_IR_FLUSH_FRAG_NAN:-}" in 0|1) cache_suffix="${cache_suffix}.ffn${SIL_IR_FLUSH_FRAG_NAN}" ;; esac
    if [ -n "${SIL_IR_COHERENT_MASK:-}" ]; then
      local eff_coh_tag=""
      if declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
        eff_coh_tag=$(sil_dx12_norm_mask "$SIL_IR_COHERENT_MASK" stage)
      else
        eff_coh_tag=$(printf '%s' "${SIL_IR_COHERENT_MASK#0[xX]}" | LC_ALL=C /usr/bin/tr 'A-Z' 'a-z' | LC_ALL=C /usr/bin/tr -cd 'a-z0-9' | /usr/bin/cut -c1-16)
      fi
      [ -n "$eff_coh_tag" ] && cache_suffix="${cache_suffix}.coh${eff_coh_tag}"
    fi
    if [ -n "${SIL_IR_COMPAT_CLEAR_MASK:-}" ]; then
      local eff_cm_tag=""
      if declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
        eff_cm_tag=$(sil_dx12_norm_mask "$SIL_IR_COMPAT_CLEAR_MASK" compat)
      else
        eff_cm_tag=$(printf '%s' "${SIL_IR_COMPAT_CLEAR_MASK#0[xX]}" | LC_ALL=C /usr/bin/tr 'A-Z' 'a-z' | LC_ALL=C /usr/bin/tr -cd 'a-z0-9' | /usr/bin/cut -c1-16)
      fi
      if [ -n "$eff_cm_tag" ] && [ "$eff_cm_tag" != "0" ]; then
        cache_suffix="${cache_suffix}.cm${eff_cm_tag}"
        if [ -n "${SIL_IR_COMPAT_STAGE_MASK:-}" ]; then
          local eff_cms_tag=""
          if declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
            eff_cms_tag=$(sil_dx12_norm_mask "$SIL_IR_COMPAT_STAGE_MASK" stage3)
          else
            eff_cms_tag=$(printf '%s' "${SIL_IR_COMPAT_STAGE_MASK#0[xX]}" | LC_ALL=C /usr/bin/tr 'A-Z' 'a-z' | LC_ALL=C /usr/bin/tr -cd 'a-z0-9' | /usr/bin/cut -c1-16)
          fi
          case "$eff_cms_tag" in
            ""|all|1fe|1ff|01fe|01ff) ;;
            *) cache_suffix="${cache_suffix}.cms${eff_cms_tag}" ;;
          esac
        fi
      fi
    fi
  fi
  if [ "${mw19_eff_eft_w3d:-0}" = 1 ]; then
    cache_suffix="${cache_suffix}.eft1"
  fi
  os_build="${MW19_OS_BUILD:-}"
  [ -z "${MW19_OS_BUILD+x}" ] && os_build=$(sysctl -n kern.osversion 2>/dev/null || true)
  os_build=${os_build//[^A-Za-z0-9]/}
  [ -n "$os_build" ] && cache_suffix="${cache_suffix}.os${os_build}"
  export DIRHELPER_USER_DIR_SUFFIX="$cache_suffix"
  export WINE_METAL_MAX_DRAWABLES="${MW19_MAX_DRAWABLES:-$drawables}"
}

# Isolate Rosetta Metal shader caches by backend, shader guards, LLVM/AIR
# overrides, and macOS build. On Apple8+ (M2/M3/M4/M5+), D3DMetal enables
# IRCompilerEnableShaderDetection, so keep Apple's bounds/NaN/Inf defaults on
# while preserving M1 (Apple7) verified fast-IR defaults. Default <=16 GB Macs
# to Metal 3 (mtl4_def=0) under Rosetta 2 to prevent macOS jetsam Killed: 9 OOM.
mw19_rosetta_metal() {
  local mtl4_def="${1:-}" guard_default=0 precise=1 gen="${chip_gen:-1}" ram="${mem_gb:-16}"
  local fast_ir="${MW19_D3DM_FAST_IR:-${MW19_FAST_IR:-0}}"
  [[ "$ram" =~ ^[0-9]+$ ]] || ram=16
  if [ -z "$mtl4_def" ]; then
    mtl4_def=0
    [ "$(mw19_macos_major)" -ge 27 ] && [ "$ram" -gt 16 ] && mtl4_def=1
  fi
  [[ "$gen" =~ ^[0-9]+$ ]] || gen=1
  if [ "$gen" -ge 2 ]; then
    guard_default=1
  fi
  if [ "$fast_ir" != 0 ]; then
    guard_default=0
    precise=0
  fi
  export D3DM_MTL4="${MW19_D3DM_MTL4:-$mtl4_def}"
  export D3DM_BOUNDS_CHECK="${MW19_D3DM_BOUNDS_CHECK:-$guard_default}"
  export D3DM_SAMPLE_NAN_TO_ZERO="${MW19_D3DM_SAMPLE_NAN_TO_ZERO:-$guard_default}"
  export D3DM_FLUSH_POS_INF_TO_NAN="${MW19_D3DM_FLUSH_POS_INF_TO_NAN:-$guard_default}"
  export D3DM_POSITION_INVARIANCE="${MW19_D3DM_POSITION_INVARIANCE:-$precise}"
  export MW19_FLUSH_FRAG_NAN="${MW19_FLUSH_FRAG_NAN:-$precise}"
  # Keep BO7's LLVM/AIR overrides unset by default on IW8 (2019 DX12 shaders)
  # to prevent terrain/lighting corruption; opt-in via MW19_*=1 for experiments.
  if [ "${MW19_AIR_DISCARD_NORETURN:-0}" != 0 ]; then export AIR_DISCARD_FRAGMENT_NORETURN="$MW19_AIR_DISCARD_NORETURN"; else unset AIR_DISCARD_FRAGMENT_NORETURN; fi
  if [ "${MW19_METALFE_REASSOCIATE:-0}" != 0 ]; then export METALFE_EARLY_REASSOCIATE="$MW19_METALFE_REASSOCIATE"; else unset METALFE_EARLY_REASSOCIATE; fi
  if [ "${MW19_AGX3_HOIST:-0}" != 0 ]; then export LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF="$MW19_AGX3_HOIST"; else unset LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF; fi
  local bc_tag=0 sn_tag=0 fi_tag=0 pi_tag=0 fnf_tag=0 cache_suffix os_build
  [ "$D3DM_BOUNDS_CHECK" != 0 ] && bc_tag=1
  [ "$D3DM_SAMPLE_NAN_TO_ZERO" != 0 ] && sn_tag=1
  [ "$D3DM_FLUSH_POS_INF_TO_NAN" != 0 ] && fi_tag=1
  [ "$D3DM_POSITION_INVARIANCE" != 0 ] && pi_tag=1
  [ "$MW19_FLUSH_FRAG_NAN" != 0 ] && fnf_tag=1
  cache_suffix="io.siliconium.mw19.rosetta.mtl${D3DM_MTL4}.bc${bc_tag}.nan${sn_tag}${fi_tag}.pi${pi_tag}.fnf${fnf_tag}"
  [ -n "${AIR_DISCARD_FRAGMENT_NORETURN:-}" ] && cache_suffix="${cache_suffix}.air1"
  [ -n "${METALFE_EARLY_REASSOCIATE:-}" ] && cache_suffix="${cache_suffix}.reassoc1"
  [ -n "${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-}" ] && cache_suffix="${cache_suffix}.hoist1"
  case "${D3DM_MIN_LOD_CLAMP:-}" in 0|1) cache_suffix="${cache_suffix}.mlc${D3DM_MIN_LOD_CLAMP}" ;; esac
  case "${D3DM_LOD_BIAS:-}" in 0|1) cache_suffix="${cache_suffix}.ldb${D3DM_LOD_BIAS}" ;; esac
  os_build="${MW19_OS_BUILD:-}"
  [ -z "${MW19_OS_BUILD+x}" ] && os_build=$(sysctl -n kern.osversion 2>/dev/null || true)
  os_build=${os_build//[^A-Za-z0-9]/}
  [ -n "$os_build" ] && cache_suffix="${cache_suffix}.os${os_build}"
  export DIRHELPER_USER_DIR_SUFFIX="$cache_suffix"
  export WINE_METAL_MAX_DRAWABLES="${MW19_MAX_DRAWABLES:-2}"
  unset D3DM_EXE_OVERRIDE
}

# Wine's shell status truncates Win32 errors (e.g. 1053 becomes 29).
# Keep one summary per request, including the original sc error if present.
mw19_crossarch_sc() {   # <wine> <verb> <service> [arguments...]
  local wine=$1 verb=$2 service=$3 output summary rc=0
  shift 3
  # Wine background services can inherit stderr and keep a pipe open after
  # sc exits. Use a private regular file so only sc controls this wait.
  output=$(mktemp "$home/logs/.mw19-sc.XXXXXX") || return 1
  WINEDEBUG=-all,err+sc "$wine" sc "$verb" "$service" "$@" > "$output" 2>&1 || rc=$?
  summary=$(LC_ALL=C awk -v target="$service" -v rc="$rc" -v verb="$verb" '
    { sub(/\r$/, "") }
    /err:sc:/ { error=substr($0,1,180); next }
    /^[[:space:]]*(SERVICE_NAME|STATE|WIN32_EXIT_CODE|SERVICE_EXIT_CODE|WAIT_HINT)[[:space:]]*:/ {
      sub(/[[:space:]]*:[[:space:]]*/, " ")
      if ($1=="SERVICE_NAME") { names++; match_name=(NF==2 && $2==target) }
      else if ($1=="STATE") { states++; if (NF==3) state=$2 " " $3 }
      else if ($2 ~ /^(0x)?[0-9a-fA-F]+$/) details=details " " $1 "=" $2
    }
    END {
      result="UNKNOWN"
      if (!rc && verb=="create") result="CREATED"
      else if (rc && !names && !states && error ~ /failed to open service 1060$/) result="MISSING"
      else if (!rc && names==1 && match_name && states==1) {
        if (state=="4 RUNNING") result="RUNNING"
        if (state=="2 START_PENDING") result="START_PENDING"
        if (state=="1 STOPPED") result="STOPPED"
      }
      print result details (error ? " " error : "")
    }' "$output") || { rm -f "$output"; return 1; }
  rm -f "$output"
  printf '%s MW2019 CrossArch: sc %s %s rc=%s state=%s\n' "$(date +%FT%T)" "$verb" "$service" "$rc" "$summary" >> "$home/logs/mw19.log"
  printf '%s\n' "${summary%% *}"
  return "$rc"
}

mw19_crossarch_service_ready() {   # <wine> <service> <driver path>
  local state attempt
  state=$(mw19_crossarch_sc "$1" query "$2") || {
    [ "$state" = MISSING ] || return 1
    # The game link is stable across launches. Wine sc has no config verb.
    mw19_crossarch_sc "$1" create "$2" type= kernel start= demand binPath= "$3" >/dev/null || return 1
    state=STOPPED
  }
  case "$state" in
    RUNNING) return 0 ;;
    START_PENDING) ;;
    STOPPED) mw19_crossarch_sc "$1" start "$2" >/dev/null || true ;;
    *) return 1 ;;
  esac
  # Even after a successful start, require a fresh query of this service.
  for attempt in {1..10}; do
    sleep 1
    state=$(mw19_crossarch_sc "$1" query "$2") || return 1
    case "$state" in
      RUNNING) return 0 ;;
      START_PENDING) ;;
      STOPPED) [ "$attempt" -lt 3 ] || return 1 ;;
      *) return 1 ;;
    esac
  done
  return 1
}

# --- Steam Library bridge (AppID 2000950) ------------------------------------
# Runs genuine Steam MW2019 in isolated GPTK 4 prefixes (prefix-mw19-steam-*)
# linked to prefix-steam's Steam installation and saved sign-in so steam_api64.dll
# authenticates cleanly without putting GPTK 4 or Ricochet DLLs into prefix-steam.

mw19_run_steam_sh() {
  local host_user="${mw19_host_user:-${USER:-}}"
  env -u WINEPREFIX -u WINESERVER -u WINELOADER -u WINEDLLPATH -u WINEDLLOVERRIDES \
      -u WINEARCH -u WINEESYNC -u WINEMSYNC -u DYLD_INSERT_LIBRARIES -u CX_ROOT \
      -u D3DM_MTL4 -u D3DM_EXE_OVERRIDE -u D3DM_ENABLE_METALFX -u DIRHELPER_USER_DIR_SUFFIX \
      -u SIL_CAP_FIX -u SIL_EFT_W3D_FIX \
      ${host_user:+"USER=$host_user"} \
      /bin/bash "$kit/steam.sh" "$@"
}

# Detect the Wine username inside prefix-steam (typically "crossover") so Wine 12
# CrossArch uses the same GetUserNameA() DPAPI key to decrypt local.vdf tokens.
mw19_steam_detect_user() {
  local src_pfx="$home/prefix-steam"
  [ ! -L "$src_pfx" ] && [ -d "$src_pfx/drive_c/users" ] && [ ! -L "$src_pfx/drive_c/users" ] || return 1
  /usr/bin/python3 -I - "$src_pfx" <<'PY'
import os, re, stat, sys

src_pfx = sys.argv[1]
users = os.path.join(src_pfx, "drive_c", "users")
if not os.path.isdir(users) or os.path.islink(users):
    sys.exit(1)

skip = {"public", "default", "all users", "default user"}
candidates = []
for name in sorted(os.listdir(users)):
    if name.startswith(".") or name.casefold() in skip:
        continue
    if not re.match(r"^[A-Za-z0-9._-]+$", name):
        continue
    u = os.path.join(users, name)
    try:
        st = os.lstat(u)
    except OSError:
        continue
    if stat.S_ISDIR(st.st_mode):
        candidates.append((name, u))

def score_user(name, u):
    cur = u
    for part in ("AppData", "Local", "Steam"):
        cur = os.path.join(cur, part)
        try:
            st = os.lstat(cur)
        except FileNotFoundError:
            return 1 if name.casefold() == "crossover" else 0
        except OSError:
            return -1
        if not stat.S_ISDIR(st.st_mode):
            return -1
    lv = os.path.join(cur, "local.vdf")
    try:
        if stat.S_ISREG(os.lstat(lv).st_mode):
            return 3
    except OSError:
        pass
    return 2

best = None
best_score = -1
for name, u in candidates:
    sc = score_user(name, u)
    if sc > best_score:
        best_score = sc
        best = name

if best is None or best_score < 0:
    sys.exit(1)
print(best)
PY
}

mw19_steam_handoff() {
  [ "${MW19_STEAM_CLIENT:-1}" != 0 ] || return 0
  local src_pfx="$home/prefix-steam"
  local steamdir="$src_pfx/drive_c/Program Files (x86)/Steam"
  [ ! -L "$src_pfx" ] && [ -f "$steamdir/Steam.exe" ] ||
    die "Install Steam for Windows in Siliconium's Steam Library first."
  [ -s "$steamdir/config/loginusers.vdf" ] ||
    die "Sign in to Steam in Siliconium's Steam Library first (tick Remember me), then launch Call of Duty: Modern Warfare again."
  . "$kit/tools/steam-session.sh"
  local st=0
  steam_client_running || st=$?
  if [ "$st" -eq 0 ]; then
    step "Handing off Steam session to Modern Warfare…"
    mw19_run_steam_sh quit ||
      die "Close Steam or finish any active Steam download before launching Call of Duty: Modern Warfare."
  fi
}

mw19_steam_prepare_prefix() {   # <target_prefix> <engine_mode: rosetta|crossarch> <wine_bin> <wineserver_bin> <log_file>
  local pfx=$1 mode=$2 wbin=$3 wsbin=$4 log_file=$5
  local src_pfx="$home/prefix-steam"
  local src_steam="$src_pfx/drive_c/Program Files (x86)/Steam"
  [ ! -L "$src_pfx" ] && [ -d "$src_pfx" ] || die "Install Steam for Windows in Siliconium's Steam Library first."
  [ ! -L "$src_steam" ] && [ -d "$src_steam" ] && [ -f "$src_steam/Steam.exe" ] ||
    die "Install Steam for Windows in Siliconium's Steam Library first."
  [ ! -L "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx/drive_c" ] && [ -d "$pfx/drive_c" ] ||
    die "Invalid Modern Warfare Steam prefix layout."
  [ ! -L "$pfx/drive_c/users" ] && [ -d "$pfx/drive_c/users" ] ||
    die "Invalid Modern Warfare Steam prefix users folder."

  # 1. Link Steam installation directory (and Common Files\Steam for Steam Client Service)
  #    into the isolated MW2019 Steam prefix.
  local pfx_pf86="$pfx/drive_c/Program Files (x86)"
  [ ! -L "$pfx_pf86" ] || die "Invalid Program Files (x86) link in Modern Warfare Steam prefix."
  mkdir -p "$pfx_pf86"
  local pfx_steam="$pfx_pf86/Steam"
  if [ -d "$pfx_steam" ] && [ ! -L "$pfx_steam" ]; then
    rmdir "$pfx_steam" 2>/dev/null ||
      die "Unexpected Steam folder in Modern Warfare's Steam prefix. Reset MW2019 runtimes in Settings and try again."
  fi
  ln -sfn "$src_steam" "$pfx_steam" || die "Could not link Steam into Modern Warfare's Steam prefix."

  local src_common="$src_pfx/drive_c/Program Files (x86)/Common Files"
  local src_common_steam="$src_common/Steam"
  if [ ! -L "$src_common" ] && [ ! -L "$src_common_steam" ] && [ -d "$src_common_steam" ]; then
    local pfx_common="$pfx_pf86/Common Files"
    [ ! -L "$pfx_common" ] || die "Invalid Common Files link in Modern Warfare Steam prefix."
    mkdir -p "$pfx_common"
    local pfx_common_steam="$pfx_common/Steam"
    if [ -d "$pfx_common_steam" ] && [ ! -L "$pfx_common_steam" ]; then
      rmdir "$pfx_common_steam" 2>/dev/null ||
        die "Unexpected Common Files/Steam folder in Modern Warfare's Steam prefix. Reset MW2019 runtimes in Settings and try again."
    fi
    ln -sfn "$src_common_steam" "$pfx_common_steam" ||
      die "Could not link Steam Service files into Modern Warfare's Steam prefix."
  fi

  # 2. Link AppData/Local/Steam (local.vdf refresh token & htmlcache) from prefix-steam.
  local src_steam_local=""
  src_steam_local=$(/usr/bin/python3 -I - "$src_pfx" <<'PY'
import os, stat, sys

src_pfx = sys.argv[1]
users = os.path.join(src_pfx, "drive_c", "users")
if not os.path.isdir(users) or os.path.islink(users):
    sys.exit(1)

skip = {"public", "default", "all users", "default user"}
candidates = []
for name in sorted(os.listdir(users)):
    if name.startswith(".") or name.casefold() in skip:
        continue
    u = os.path.join(users, name)
    try:
        st = os.lstat(u)
    except OSError:
        continue
    if stat.S_ISDIR(st.st_mode):
        candidates.append((name, u))

def safe_steam_local(u):
    cur = u
    for part in ("AppData", "Local", "Steam"):
        cur = os.path.join(cur, part)
        try:
            st = os.lstat(cur)
        except FileNotFoundError:
            return cur, False, False
        except OSError:
            return None, False, False
        if not stat.S_ISDIR(st.st_mode):
            return None, False, False
    has_local = False
    lv = os.path.join(cur, "local.vdf")
    try:
        has_local = stat.S_ISREG(os.lstat(lv).st_mode)
    except OSError:
        has_local = False
    return cur, True, has_local

picked = None
for score_target in (3, 2, 1, 0):
    for name, u in candidates:
        path, exists, has_local = safe_steam_local(u)
        if path is None:
            continue
        score = 3 if has_local else (2 if exists else (1 if name.casefold() == "crossover" else 0))
        if score == score_target:
            picked = path
            break
    if picked is not None:
        break

if picked is None:
    sys.exit(1)

# Create AppData/Local/Steam only if every existing parent is a real directory.
cur = os.path.dirname(os.path.dirname(os.path.dirname(picked)))
for part in ("AppData", "Local", "Steam"):
    cur = os.path.join(cur, part)
    try:
        st = os.lstat(cur)
        if not stat.S_ISDIR(st.st_mode):
            sys.exit(1)
    except FileNotFoundError:
        os.mkdir(cur, 0o755)
print(picked)
PY
  ) || die "Could not locate Steam user data in Steam's prefix."

  local src_steam_user=""
  src_steam_user=$(basename -- "$(dirname -- "$(dirname -- "$(dirname -- "$src_steam_local")")")")
  if [[ "$src_steam_user" =~ ^[A-Za-z0-9._-]+$ ]] && [ "$src_steam_user" != "." ] && [ "$src_steam_user" != ".." ]; then
    [ ! -L "$pfx/drive_c/users/$src_steam_user" ] || die "Invalid Steam user link in Modern Warfare Steam prefix."
    mkdir -p "$pfx/drive_c/users/$src_steam_user"
  fi

  local udir ubase
  for udir in "$pfx"/drive_c/users/*; do
    [ ! -L "$udir" ] && [ -d "$udir" ] || continue
    ubase=$(basename -- "$udir")
    case "$(printf '%s' "$ubase" | tr 'A-Z' 'a-z')" in
      .*|public|default|"all users"|"default user") continue ;;
    esac
    [ ! -L "$udir/AppData" ] && [ ! -L "$udir/AppData/Local" ] ||
      die "Invalid AppData link in Modern Warfare Steam prefix."
    mkdir -p "$udir/AppData/Local"
    if [ -d "$udir/AppData/Local/Steam" ] && [ ! -L "$udir/AppData/Local/Steam" ]; then
      rmdir "$udir/AppData/Local/Steam" 2>/dev/null ||
        die "Unexpected AppData/Local/Steam folder in Modern Warfare's Steam prefix. Reset MW2019 runtimes in Settings and try again."
    fi
    ln -sfn "$src_steam_local" "$udir/AppData/Local/Steam" ||
      die "Could not link Steam user data into Modern Warfare's Steam prefix."
  done

  # 3. Mirror external drive letters from prefix-steam and external-drives.conf.
  mkdir -p "$pfx/dosdevices"
  if [ ! -L "$src_pfx/dosdevices" ] && [ -d "$src_pfx/dosdevices" ]; then
    local dlink dname dtarget
    for dlink in "$src_pfx/dosdevices"/[d-y]:; do
      [ -L "$dlink" ] || continue
      dname=$(basename -- "$dlink")
      dtarget=$(readlink "$dlink" 2>/dev/null || true)
      [ -n "$dtarget" ] && ln -sfn "$dtarget" "$pfx/dosdevices/$dname" 2>/dev/null || true
    done
  fi
  if [ -f "$kit/tools/external-drives.sh" ]; then
    . "$kit/tools/external-drives.sh"
    sil_ext_sync_prefix "$pfx" "" || true
  fi

  # 4. Sync MachineGuid (Wine DPAPI local.vdf key), Steam install paths, drive types,
  #    and HKCU\Software\Valve\Steam login settings from prefix-steam (SHA-256 cached).
  local reg_file="$pfx/drive_c/mw19-steam-sync.reg"
  local reg_stamp="$pfx/.sil-mw19-steam-reg-sig"
  local reg_sig=""
  umask 077
  /usr/bin/python3 -I - "$src_pfx" "$pfx" "$reg_file" <<'PY' || die "Could not prepare Steam registry sync for Modern Warfare."
import os, re, stat, sys

src_pfx, dst_pfx, out_path = sys.argv[1:4]

def read_reg_sections(path, wanted):
    results = {w: [] for w in wanted}
    try:
        st = os.lstat(path)
        if not stat.S_ISREG(st.st_mode):
            return results
        with open(path, "r", encoding="utf-8", errors="surrogateescape") as f:
            lines = f.readlines()
    except OSError:
        return results

    cur_sec = None
    buf = []
    def flush_entry():
        nonlocal buf
        if cur_sec is not None and buf:
            results[cur_sec].append("".join(buf))
        buf = []

    for idx, line in enumerate(lines):
        if idx == 0 and line.startswith("\ufeff"):
            line = line[1:]
        s = line.strip()
        if s.startswith("["):
            flush_entry()
            cur_sec = None
            m = re.match(r"^\[([^\]]+)\]", s)
            if m:
                key = m.group(1).lower()
                if key in results:
                    cur_sec = key
            continue
        if cur_sec is None:
            continue
        if buf:
            buf.append(line)
            if not s.endswith("\\"):
                flush_entry()
            continue
        if not s or s.startswith("#") or s.startswith(";"):
            continue
        if "=" in s:
            buf = [line]
            if not s.endswith("\\"):
                flush_entry()
    flush_entry()
    return results

sys_secs = read_reg_sections(os.path.join(src_pfx, "system.reg"), [
    r"software\\microsoft\\cryptography",
    r"software\\valve\\steam",
    r"software\\wow6432node\\valve\\steam",
    r"software\\wow6432node\\valve\\steamservice",
    r"system\\controlset001\\services\\steam client service",
    r"software\\wine\\drives",
])
usr_secs = read_reg_sections(os.path.join(src_pfx, "user.reg"), [
    r"software\\valve\\steam",
])

def convert_wine_reg_entry(entry):
    # Convert Wine's internal str(2):"..." (REG_EXPAND_SZ) syntax into standard
    # Windows Registry Editor Version 5.00 hex(2): UTF-16LE bytes so regedit
    # imports service ImagePath values cleanly without syntax errors.
    stripped = entry.rstrip("\r\n")
    m = re.match(r'^((?:"(?:\\.|[^"\\])*"|@)\s*)=str\(2\):"(.*)"$', stripped)
    if not m:
        return entry if entry.endswith("\n") else entry + "\n"
    lhs, raw = m.group(1), m.group(2)
    unescaped = []
    i = 0
    n = len(raw)
    while i < n:
        ch = raw[i]
        if ch == "\\" and i + 1 < n:
            nxt = raw[i + 1]
            if nxt in ("\\", '"'):
                unescaped.append(nxt)
                i += 2
                continue
        unescaped.append(ch)
        i += 1
    data = ("".join(unescaped) + "\0").encode("utf-16le")
    hex_bytes = ",".join(f"{b:02x}" for b in data)
    return f"{lhs}=hex(2):{hex_bytes}\n"

def extract_named(entries, keep_names=None, drop_names=None):
    out = []
    for entry in entries:
        first = entry.splitlines()[0].strip()
        k = first.split("=", 1)[0].strip().lower()
        if keep_names is not None and k not in keep_names:
            continue
        if drop_names is not None and k in drop_names:
            continue
        out.append(convert_wine_reg_entry(entry))
    return out

out = ["Windows Registry Editor Version 5.00\n\n"]

mguid = extract_named(sys_secs[r"software\\microsoft\\cryptography"], keep_names={'"machineguid"'})
if mguid:
    out.append("[HKEY_LOCAL_MACHINE\\Software\\Microsoft\\Cryptography]\n")
    out.extend(mguid)
    out.append("\n")

for sec_key, hklm_path in (
    (r"software\\valve\\steam", r"HKEY_LOCAL_MACHINE\Software\Valve\Steam"),
    (r"software\\wow6432node\\valve\\steam", r"HKEY_LOCAL_MACHINE\Software\Wow6432Node\Valve\Steam"),
):
    vals = extract_named(sys_secs[sec_key], drop_names={'"steampid"', '"activeuser"'})
    out.append(f"[{hklm_path}]\n")
    if not any(v.strip().lower().startswith('"installpath"=') for v in vals):
        out.append('"InstallPath"="C:\\\\Program Files (x86)\\\\Steam"\n')
    out.extend(vals)
    out.append("\n")

for sec_key, hklm_path in (
    (r"software\\wow6432node\\valve\\steamservice", r"HKEY_LOCAL_MACHINE\Software\Wow6432Node\Valve\SteamService"),
    (r"system\\controlset001\\services\\steam client service", r"HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\Steam Client Service"),
):
    vals = extract_named(sys_secs[sec_key])
    if vals:
        out.append(f"[{hklm_path}]\n")
        out.extend(vals)
        out.append("\n")

drives = {}
for entry in sys_secs[r"software\\wine\\drives"]:
    first = entry.strip()
    m = re.match(r'^"([a-zA-Z]:)"=(.+)$', first)
    if m:
        drives[m.group(1).lower()] = m.group(2)
dd_dir = os.path.join(dst_pfx, "dosdevices")
if os.path.isdir(dd_dir) and not os.path.islink(dd_dir):
    for name in sorted(os.listdir(dd_dir)):
        if len(name) == 2 and name[1] == ":" and "d" <= name[0].lower() <= "y":
            drives.setdefault(name.lower(), '"hd"')
if drives:
    out.append("[HKEY_LOCAL_MACHINE\\Software\\Wine\\Drives]\n")
    for k in sorted(drives):
        out.append(f'"{k}"={drives[k]}\n')
    out.append("\n")

out.append("[HKEY_CURRENT_USER\\Software\\Valve\\Steam]\n")
out.append('"AutoLoginUser"=""\n')
out.append('"RememberPassword"=dword:00000000\n')
out.append('"AlreadyRetriedOfflineMode"=dword:00000000\n')
out.append('"SteamPath"="c:/program files (x86)/steam"\n')
out.append('"SteamExe"="c:/program files (x86)/steam/steam.exe"\n')
steam_usr_vals = extract_named(
    usr_secs[r"software\\valve\\steam"],
    drop_names={'"runningappid"', '"startupmodetmp"', '"steambeta"'},
)
out.extend(steam_usr_vals)
out.append("\n")

out.append("[HKEY_CURRENT_USER\\Software\\Valve\\Steam\\ActiveProcess]\n")
out.append('"ActiveUser"=dword:00000000\n')
out.append('"pid"=dword:00000000\n')

# Write Windows Registry Editor Version 5.00 files as UTF-16LE with BOM so
# Wine 12 regedit decodes UTF-16LE hex(2): (REG_EXPAND_SZ) values such as
# Steam Client Service ImagePath cleanly without embedding NUL bytes.
payload = "".join(out).replace("\r\n", "\n").replace("\n", "\r\n")
with open(out_path, "wb") as f:
    f.write(b"\xff\xfe" + payload.encode("utf-16le", errors="replace"))
os.chmod(out_path, 0o600)
PY
  umask 022

  reg_sig=$(/usr/bin/shasum -a 256 "$reg_file" 2>/dev/null | awk '{print $1}') || true
  if [ -n "$reg_sig" ] && [ "$(cat "$reg_stamp" 2>/dev/null || true)" != "$reg_sig" ]; then
    local rc=0
    if [ "$mode" = "crossarch" ]; then
      mw19_start_ca_wineserver "$log_file"
      WINEPREFIX="$pfx" WINESERVER="$wsbin" WINEDEBUG="-all,+err" \
        "$wbin" regedit "C:\\mw19-steam-sync.reg" </dev/null >> "$log_file" 2>&1 || rc=$?
      mw19_stop_wineserver "$wsbin"
    else
      WINEPREFIX="$pfx" WINESERVER="$wsbin" WINEDEBUG="-all,+err" \
        WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
        "$wbin" regedit "C:\\mw19-steam-sync.reg" </dev/null >> "$log_file" 2>&1 || rc=$?
      WINEPREFIX="$pfx" "$wsbin" -k 2>/dev/null || true
      WINEPREFIX="$pfx" "$wsbin" -w 2>/dev/null || true
    fi
    rm -f "$reg_file"
    [ "$rc" -eq 0 ] || die "Could not sync Steam settings into Modern Warfare's Steam prefix (exit $rc)."
    printf '%s\n' "$reg_sig" > "$reg_stamp" || true
  else
    rm -f "$reg_file"
  fi
}

mw19_steam_start() {   # <wine_bin> <steam_log>
  [ "${MW19_STEAM_CLIENT:-1}" != 0 ] || return 0
  local wbin=$1 steam_log=$2
  local steamdir="$home/prefix-steam/drive_c/Program Files (x86)/Steam"
  local target_steam="$WINEPREFIX/drive_c/Program Files (x86)/Steam"
  [ -f "$target_steam/Steam.exe" ] || die "Steam.exe was not found in Modern Warfare's Steam prefix."
  . "$kit/tools/steam-session.sh"
  local mark
  mark=$(steam_connection_mark)
  steam_record_session_mark
  step "Signing in to Steam for Call of Duty: Modern Warfare…"
  (
    cd "$target_steam" || exit 1
    unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT \
          CX_ACTIVE_GRAPHICS_BACKEND CX_APPLEGPTK_LIBD3DSHARED_PATH \
          D3DM_MTL4 D3DM_EXE_OVERRIDE D3DM_ENABLE_METALFX D3DM_SUPPORT_DXR \
          D3DM_BOUNDS_CHECK D3DM_SAMPLE_NAN_TO_ZERO D3DM_FLUSH_POS_INF_TO_NAN \
          D3DM_POSITION_INVARIANCE DIRHELPER_USER_DIR_SUFFIX SIL_CAP_FIX SIL_EFT_W3D_FIX
    export WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=;d3d11=b;dxgi=b"
    export WINEDEBUG="-all,+err"
    trap '' HUP
    exec "$wbin" Steam.exe -silent -cef-disable-gpu -cef-disable-gpu-compositing -cef-disable-sandbox
  ) < /dev/null > "$steam_log" 2>&1 &
  if ! steam_wait_login "$mark" "${MW19_STEAM_LOGIN_TRIES:-240}"; then
    die "Steam did not finish signing in for Call of Duty: Modern Warfare. Open Steam in Steam Library, sign in with Remember me enabled, and try again. See logs/$(basename -- "$steam_log")."
  fi
  mw19_steam_started=1
  if [ "${MW19_STEAM_IPC_GRACE:-1}" != 0 ]; then
    sleep "${MW19_STEAM_IPC_GRACE:-1}"
  fi
}

mw19_steam_shutdown() {   # <wine_bin> <target_prefix>
  local wbin=$1 pfx=$2
  local steamdir="$home/prefix-steam/drive_c/Program Files (x86)/Steam"
  local target_steam="$pfx/drive_c/Program Files (x86)/Steam"
  [ -x "$wbin" ] && [ -f "$target_steam/Steam.exe" ] || return 0
  [ -f "$kit/tools/steam-session.sh" ] || return 0
  . "$kit/tools/steam-session.sh"
  if ! steam_client_running; then
    return 0
  fi
  (
    cd "$target_steam" || exit 0
    unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT \
          CX_ACTIVE_GRAPHICS_BACKEND CX_APPLEGPTK_LIBD3DSHARED_PATH \
          D3DM_MTL4 D3DM_EXE_OVERRIDE D3DM_ENABLE_METALFX D3DM_SUPPORT_DXR \
          DIRHELPER_USER_DIR_SUFFIX SIL_CAP_FIX SIL_EFT_W3D_FIX
    local suser=""
    if declare -F mw19_steam_detect_user >/dev/null 2>&1; then
      suser=$(mw19_steam_detect_user 2>/dev/null || true)
    fi
    if [[ "$suser" =~ ^[A-Za-z0-9._-]+$ ]] && [ "$suser" != "." ] && [ "$suser" != ".." ]; then
      export USER="$suser"
    fi
    export WINEPREFIX="$pfx"
    export WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=;d3d11=b;dxgi=b"
    export WINEDEBUG="-all"
    "$wbin" Steam.exe -shutdown < /dev/null > /dev/null 2>&1
  ) || true
  local i tries="${MW19_STEAM_SHUTDOWN_TRIES:-16}"
  for ((i = 0; i < tries; i++)); do
    steam_client_running || break
    sleep 0.5
  done
  steam_clear_session_mark
  return 0
}

mw19_launch_crossarch() {   # <mw19_dir> <mw19_exe_name>
  # Script-scoped mw19_dir/wine_bin so Bash 3.2 EXIT traps still see them after die() unwinds locals.
  mw19_dir=$1
  local mw19_exe_name=$2
  mw19_ensure_crossarch_engine "$mw19_dir/$mw19_exe_name" || die "Could not prepare Native ARM64 CrossArchitecture + Apple GPTK 4 engine."
  . "$kit/tools/digest.sh" || die "Missing file integrity helpers."
  . "$kit/tools/mw19-wine-context.sh" || die "Missing MW2019 Wine module checks."
  sil_mw19_prefix_dirs "$mw19_ca_prefix" || die "The MW2019 ARM64 prefix contains an invalid Windows folder."
  mkdir -p "$mw19_ca_prefix" "$mw19_ca_cache" "$mw19_logs"

  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT WINELOADER ROSETTA_ADVERTISE_AVX

  mw19_host_user="${USER:-}"
  local mw19_steam_user=""
  if [ "$mw19_steam_mode" = 1 ]; then
    mw19_steam_user=$(mw19_steam_detect_user 2>/dev/null || true)
    if [[ "$mw19_steam_user" =~ ^[A-Za-z0-9._-]+$ ]] && [ "$mw19_steam_user" != "." ] && [ "$mw19_steam_user" != ".." ]; then
      # Match prefix-steam's Wine username (e.g. crossover) so Wine 12 crypt32
      # DPAPI decrypts Steam's local.vdf saved login token seamlessly.
      export USER="$mw19_steam_user"
    else
      mw19_steam_user=""
    fi
  fi

  wine_bin="$mw19_ca_engine/bin/wine"
  export PATH="$mw19_ca_engine/bin:$PATH"
  export WINEPREFIX="$mw19_ca_prefix"
  export WINESERVER="$mw19_ca_engine/bin/wineserver"
  export WINEDLLPATH="$mw19_ca_engine/lib/wine"
  export WINEARCH=win64
  export WINEESYNC=1
  export WINEMSYNC=1
  export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
  export GST_REGISTRY_1_0="$mw19_ca_cache/gstreamer-registry.bin"
  export WINEDEBUG="${WINEDEBUG:--all}"

  export WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n;discord_game_sdk=n,b;steam_api64=n,b;version=n,b;powrprof=n,b;ucrtbase=b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b"

  # 1. Initialize isolated Native ARM64 CrossArchitecture prefix (one-time).
  #    Never pre-start wineserver -p* ahead of wineboot --init on an empty prefix:
  #    doing so causes services.exe to fail with ERROR_DIRECTORY (267) and drop
  #    PlugPlay/winebus/winehid. Run with WINEMSYNC=0 WINEESYNC=0 + wineserver -w.
  [ -f "$kit/tools/crossarch-prefix.sh" ] && . "$kit/tools/crossarch-prefix.sh"
  local ca_boot_log="$home/logs/mw19-crossarch-wineboot.log"
  [ "$mw19_steam_mode" = 1 ] && ca_boot_log="$home/logs/mw19-steam-crossarch-wineboot.log"
  local prefix_fresh=0
  if [ ! -f "$mw19_ca_prefix/system.reg" ] || [ ! -d "$mw19_ca_prefix/drive_c/windows/system32" ]; then
    prefix_fresh=1
    step "Preparing isolated Native ARM64 CrossArchitecture prefix for Call of Duty: Modern Warfare (one-time setup)"
    : > "$ca_boot_log"
    mw19_stop_wineserver "$WINESERVER"
    WINEMSYNC=0 WINEESYNC=0 WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$wine_bin" wineboot --init < /dev/null >> "$ca_boot_log" 2>&1 ||
      die "Failed to initialize Modern Warfare CrossArchitecture Wine prefix (see logs/$(basename -- "$ca_boot_log"))."
    "$WINESERVER" -w < /dev/null >> "$ca_boot_log" 2>&1 || true
  fi

  # Keep Documents prefix-local and migrate existing players/ configs from prefix-mw19-native once
  sil_mw19_prefix_dirs "$mw19_ca_prefix" || die "The MW2019 ARM64 prefix contains an invalid Windows folder."
  if [ -n "${mw19_steam_user:-}" ] && [ -d "$mw19_ca_prefix/drive_c/users" ] && [ ! -L "$mw19_ca_prefix/drive_c/users" ]; then
    [ ! -L "$mw19_ca_prefix/drive_c/users/$mw19_steam_user" ] || die "Invalid Steam user link in Modern Warfare ARM64 prefix."
    mkdir -p "$mw19_ca_prefix/drive_c/users/$mw19_steam_user"
  fi
  . "$kit/tools/mw19-import-players.sh" || die "Missing profile import helper."
  mw19_profile_dirs "$mw19_ca_prefix" prepare || die "Cannot isolate the Modern Warfare profile."

  ln -sfn "$mw19_dir" "$mw19_ca_prefix/drive_c/mw2019"

  # 2. Keep patched ARM64EC Wine modules, controller drivers, and GPTK 4 ARM64 Windows DLLs synchronized in system32
  local sys32="$mw19_ca_prefix/drive_c/windows/system32"
  local syswow64="$mw19_ca_prefix/drive_c/windows/syswow64"
  [ ! -L "$sys32" ] && [ ! -L "$sys32/drivers" ] || die "The MW2019 ARM64 prefix contains an invalid system32 folder."
  mkdir -p "$sys32" "$sys32/drivers"
  local mod_name mod_src
  for mod_name in ci.dll bcrypt.dll winedevice-ec.exe winedevice.exe services.exe ntoskrnl.exe ntdll.dll kernelbase.dll kernel32.dll win32u.dll winemac.drv; do
    mod_src="$mw19_ca_engine/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    sil_mw19_sync_module "$mod_src" "$sys32/$mod_name" || die "Could not synchronize $mod_name in the MW2019 ARM64 prefix."
  done
  for mod_name in winebus.sys winehid.sys hidclass.sys hidparse.sys; do
    mod_src="$mw19_ca_engine/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    sil_mw19_sync_module "$mod_src" "$sys32/drivers/$mod_name" || die "Could not synchronize drivers/$mod_name in the MW2019 ARM64 prefix."
  done
  if [ -d "$syswow64" ] && [ -f "$mw19_ca_engine/lib/wine/i386-windows/bcrypt.dll" ]; then
    sil_mw19_sync_module "$mw19_ca_engine/lib/wine/i386-windows/bcrypt.dll" "$syswow64/bcrypt.dll" ||
      die "Could not synchronize the 32-bit bcrypt module."
  fi
  local dll bn
  for dll in "$mw19_gptk4_dir/wine/aarch64-windows"/*.dll; do
    [ -f "$dll" ] || continue
    bn=$(basename "$dll")
    [ "$bn" = "nvngx-on-metalfx.dll" ] && continue
    sil_mw19_sync_module "$dll" "$sys32/$bn" || die "Could not synchronize $bn in the MW2019 ARM64 prefix."
  done
  if [ -f "$mw19_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" ]; then
    for bn in nvngx.dll _nvngx.dll; do
      sil_mw19_sync_module "$mw19_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$sys32/$bn" ||
        die "Could not synchronize $bn in the MW2019 ARM64 prefix."
    done
  fi

  # 3. Configure CrossArchitecture translator registration, Mac Driver, DllOverrides,
  #    Windows 10 22H2 version, HAGS, and 30 s TDR delay (SHA-256 cached).
  local reg_file="$mw19_ca_prefix/drive_c/mw19-crossarch-setup.reg"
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
  local ca_reg_sig ca_reg_stamp="$mw19_ca_prefix/.sil-mw19-ca-reg-sig" ca_reg_rc=1 ca_reg_try
  if [ "$prefix_fresh" = 0 ] && declare -F sil_ca_prefix_needs_service_repair >/dev/null 2>&1 &&
     sil_ca_prefix_needs_service_repair "$mw19_ca_prefix"; then
    step "Repairing Modern Warfare Wine controller services (keeps saves and settings)"
    sil_ca_repair_prefix_services "$mw19_ca_prefix" "$wine_bin" "$WINESERVER" "$ca_boot_log" "$ca_reg_stamp" ||
      die "Failed to repair Modern Warfare Wine controller services (see logs/$(basename -- "$ca_boot_log"))."
  fi
  ca_reg_sig=$(sil_digest_files "$reg_file" "$mw19_ca_engine/lib/wine/aarch64-unix/ntdll.so") ||
    die "Could not verify CrossArchitecture Wine setup files."
  if [ "$(cat "$ca_reg_stamp" 2>/dev/null || true)" != "$ca_reg_sig" ]; then
    for ca_reg_try in 1 2 3; do
      ca_reg_rc=0
      mw19_start_ca_wineserver "$ca_boot_log"
      WINEDEBUG="-all,+err" "$wine_bin" regedit "C:\\${reg_file##*/}" </dev/null >>"$ca_boot_log" 2>&1 || ca_reg_rc=$?
      [ "$ca_reg_rc" -eq 0 ] && break
      mw19_stop_wineserver "$WINESERVER"
      sleep 1
    done
    if [ "$ca_reg_rc" -ne 0 ]; then
      rm -f "$reg_file"
      die "CrossArchitecture Wine registry setup failed (exit $ca_reg_rc). See logs/$(basename -- "$ca_boot_log")."
    fi
    printf '%s\n' "$ca_reg_sig" > "$ca_reg_stamp" || die "Could not save CrossArchitecture Wine setup status."
    # Restart wineserver so winebus.sys re-reads WineBus\Devices\054c/* on clean startup
    mw19_stop_wineserver "$WINESERVER"
  fi
  rm -f "$reg_file"

  if [ "$mw19_steam_mode" = 1 ]; then
    mw19_steam_handoff
    mw19_steam_prepare_prefix "$mw19_ca_prefix" crossarch "$wine_bin" "$WINESERVER" "$ca_boot_log"
  fi

  # 4-5. Hardware detection, display policy, and M1-M6+ preset + safety locks
  local mem_gb gpu_cores pcores chip_gen gpu_tier workers vram_scale tex_res shadow_res render_res aa_mode cfg_w cfg_h target_res
  dm_bin=""
  mw19_tune_prefix "$mw19_ca_prefix" ".sil-mw19-ca-hw-sig"

  sil_iw8_clear_lock "$mw19_dir"

  # 6. Switch display to 1x target resolution BEFORE wineserver boots, with TRIPLE-REDUNDANT
  #    HiDPI + Game Mode auto-restore on normal quit, Cmd+Q, Stop, or crash.
  #    Script-scoped so Bash 3.2 EXIT traps still see them after die() or signals unwind locals.
  dm_pid="" dm_switched=0 drv_name="" has_drv=0 _mw19_ca_cleaned=0
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  cleanup_mw19_crossarch() {
    [ "${_mw19_ca_cleaned:-0}" = 1 ] && return 0
    _mw19_ca_cleaned=1
    trap - EXIT INT TERM
    unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
    # Restore HiDPI desktop & gamma BEFORE stopping driver service / wineserver.
    sil_dx12_display_restore "${dm_bin:-}" "${gpctl:-}" "${home:-}" "$kit" "${dm_pid:-}" 1
    if [ "${has_drv:-0}" = 1 ] && [ -n "${drv_name:-}" ] && [ -x "${wine_bin:-}" ]; then
      WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
        "$wine_bin" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
      sleep 0.2
    fi
    if [ "${mw19_steam_mode:-0}" = 1 ] && [ "${mw19_steam_started:-0}" = 1 ] && [ -x "${wine_bin:-}" ]; then
      mw19_steam_shutdown "$wine_bin" "$mw19_ca_prefix" || true
    fi
    mw19_stop_wineserver "$WINESERVER"
    mw19_profile_dirs "$mw19_ca_prefix" cleanup 2>/dev/null || true
    sil_iw8_clear_lock "${mw19_dir:-}"
  }
  trap cleanup_mw19_crossarch EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  if [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    sil_dx12_display_hold "$dm_bin" "$cfg_w" "$cfg_h" "$home/logs/displaymode.log" "" $$ w
  fi

  # 7. Export SDL2 HIDAPI controller hints BEFORE wineserver/winebus.sys boots
  #    so DualShock 4, DualSense, Switch Pro/Joy-Con, 8BitDo, and Xbox controllers enumerate via XInput.
  sil_ca_setup_controller_env

  # Start persistent ARM64 wineserver (-p60 with no space) with the msync
  # mach_vm_map recovery shim so uninitialized stack hints never kill wineserver.
  mw19_stop_wineserver "$WINESERVER"
  mw19_start_ca_wineserver "$home/logs/mw19.log"
  local drv_path="" win_drv=""
  drv_path=$(mw19_select_driver "$mw19_dir")
  if [ -n "$drv_path" ] && [ -f "$drv_path" ]; then
    has_drv=1
    drv_name=$(mw19_detect_driver_name "$mw19_dir" "${drv_path##*/}")
    win_drv="C:\\mw2019\\${drv_path##*/}"
    mw19_crossarch_service_ready "$wine_bin" "$drv_name" "$win_drv" ||
      die "Could not confirm the Modern Warfare game service is running under Wine ARM64. See logs/mw19.log."
  fi
  if [ "$mw19_steam_mode" = 1 ]; then
    mw19_steam_start "$wine_bin" "$home/logs/mw19-steam-crossarch.log"
    export SteamAppId=2000950 SteamGameId=2000950
  else
    unset SteamAppId SteamGameId
  fi

  # 8. Export Apple GPTK 4 (Metal 3/4 + MetalFX Temporal) + verified LLVM/AIR flags +
  #    isolated Metal shader cache + direct-scanout drawables + macOS Game Mode.
  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$mw19_ca_engine/lib/external/libd3dshared.dylib"
  export D3DM_SUPPORT_DXR="${D3DM_SUPPORT_DXR:-0}"
  export D3DM_ENABLE_METALFX="${MW19_METALFX:-1}"
  if [ "$D3DM_ENABLE_METALFX" != "0" ] && ! mw19_has_metalfx_dll "aarch64-windows" "$mw19_gptk4_dir" "$sys32"; then
    export D3DM_ENABLE_METALFX=0
    step "Warning: Apple GPTK 4 is missing nvngx-on-metalfx.dll; disabling MetalFX (D3DM_ENABLE_METALFX=0) for this session."
    printf '%s WARNING: Apple GPTK 4 is missing nvngx-on-metalfx.dll (aarch64); degrading D3DM_ENABLE_METALFX=0.\n' \
      "$(date +%FT%T)" >> "$home/logs/mw19.log" 2>/dev/null || true
  fi
  export D3DM_NVNGX_PATH="C:\\windows\\system32"
  local flush_frag_nan mw19_eff_stage_bc=0 mw19_eff_rm="" mw19_eff_vram_cap=""
  mw19_crossarch_metal
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${MW19_HUD:-0}}"
  sil_dx12_gamemode on "$gpctl"

  # One-time purge of stale tessellation entries in the active CrossArch
  # D3DMetal pipeline_cache.bin (keeps bytecode_cache.bin, stage_cache.bin, and
  # functions.data intact) so pre-existing cached HS+DS PSOs cannot bypass
  # D3DMStageCache::CompileHull. Scoped strictly to this prefix + active suffix.
  if [ "${MW19_SKIP_TESS:-1}" != "0" ] && [ -n "${DIRHELPER_USER_DIR_SUFFIX:-}" ]; then
    local tess_stamp="$mw19_ca_prefix/.sil-mw19-ca-tess-cache-purged-v1"
    if [ ! -L "$tess_stamp" ] && [ ! -f "$tess_stamp" ]; then
      local _base_cache ca_d3dm_cache
      _base_cache="$(/usr/bin/env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null || true)"
      ca_d3dm_cache="${_base_cache}${DIRHELPER_USER_DIR_SUFFIX}/d3dm/ModernWarfare.exe/shaders.cache"
      if [ -n "$_base_cache" ] && [ ! -L "$ca_d3dm_cache" ] && [ -d "$ca_d3dm_cache" ]; then
        rm -f "$ca_d3dm_cache"/*/pipeline_cache.bin 2>/dev/null || true
      fi
      : > "$tess_stamp" 2>/dev/null || true
    fi
  fi

  # Bind game-dir x86_64 MSVC CRT DLLs for ModernWarfare.exe/mods after wineboot/regedit/sc,
  # keeping vcruntime140_1, msvcp140_atomic_wait, and ucrtbase as Wine builtins.
  local crt_ov="C:\\mw2019\\vcruntime140,C:\\mw2019\\msvcp140,C:\\mw2019\\concrt140=n,b"
  export WINEDLLOVERRIDES="${WINEDLLOVERRIDES};${crt_ov}"

  sil_dx12_apply_maxfps "${STEAM_MW19_MAXFPS:-${MW19_MAX_FPS:-${MAXFPS:-}}}"

  local launch_args=() arg_line
  while IFS= read -r arg_line; do
    [ -n "$arg_line" ] && launch_args+=("$arg_line")
  done < <(mw19_detect_launch_args "$mw19_dir")
  if [ -n "${GAME_ARGS:-}" ]; then
    # shellcheck disable=SC2206
    launch_args+=($GAME_ARGS)
  fi

  local session_log="$mw19_logs/$(date +%Y%m%dT%H%M%S)-crossarch-$$.log"
  local mw19_log="$home/logs/mw19.log"
  local gptk4_ver ctrl_summary mtl_ver=3
  gptk4_ver=$(mw19_gptk4_version)
  ctrl_summary=$(sil_ca_controller_log_summary "$mw19_ca_engine")
  [ "$D3DM_MTL4" = 1 ] && mtl_ver=4
  local mode_tag="" eff_bink_fix="${MW19_BINK_FIX:-1}" eff_mic="${MW19_MIC_CAPTURE:-0}"
  if [ "$mw19_steam_mode" = 1 ]; then
    mode_tag="Steam · "
    eff_bink_fix="${STEAM_MW19_BINK_FIX:-0}"
  fi
  export MW19_BINK_FIX="$eff_bink_fix"
  printf '%s\n' "--- $(date) Call of Duty: Modern Warfare (2019) [${mode_tag}Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 (${gptk4_ver}) + Metal ${mtl_ver}] dir=$mw19_dir res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p workers=${workers} vram=${vram_scale} driver=${drv_name:-none} metalfx=${D3DM_ENABLE_METALFX} mtl4=${D3DM_MTL4} bounds=${D3DM_BOUNDS_CHECK} stage_bc=${mw19_eff_stage_bc} bc_mask=${SIL_BC_STAGE_MASK:-all} vram_cap=${mw19_eff_vram_cap:-off} rm=${mw19_eff_rm:-auto} cap=${mw19_eff_cap_fix:-0} eft=${mw19_eff_eft_w3d:-0} sample_nan=${D3DM_SAMPLE_NAN_TO_ZERO} flush_inf=${D3DM_FLUSH_POS_INF_TO_NAN} binkfix=${eff_bink_fix} mic=${eff_mic} fastir=${MW19_D3DM_FAST_IR:-${MW19_FAST_IR:-0}} fragnan=${flush_frag_nan} exe_ov=${D3DM_EXE_OVERRIDE} drawables=${WINE_METAL_MAX_DRAWABLES} ${ctrl_summary} cache=${DIRHELPER_USER_DIR_SUFFIX} args=${launch_args[*]:-}" >> "$mw19_log"
  printf 'session log: %s\n' "$session_log" >> "$mw19_log"
  case "${MW19_ENGINE:-auto}" in
    auto|crossarch|arm64|'') ;;
    *) printf '%s NOTE: Ignoring deprecated MW19_ENGINE=%s (Modern Warfare is CrossArchitecture-only on macOS 27+).\n' "$(date +%FT%T)" "$MW19_ENGINE" >> "$mw19_log" ;;
  esac

  if [ "$mw19_steam_mode" = 1 ]; then
    step "Steam Library: let shaders finish installing on the menu; choose No if asked for optimal settings."
  else
    step "Offline multiplayer: let shaders finish, then press X (Create Local Game) before opening Weapons."
  fi
  step "Launching Call of Duty: Modern Warfare (Native ARM64 CrossArchitecture + Apple GPTK 4 Metal ${mtl_ver})…"
  if [ "$mw19_steam_mode" != 1 ]; then
    sil_iw8_watch_settings mw19 "$wine_bin" "$mw19_log"
  fi
  cd "$mw19_ca_prefix/drive_c/mw2019" || die "Could not enter Modern Warfare game folder."

  local rc=0 ca_nop_dylib="$kit/payload/mw19/libmw19-crossarch-arm64.dylib"
  local reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
  local ds_dylib="$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib"
  local sc_dylib="$kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
  local eff_sc_cap="${MW19_MTL_CACHE_CAP_GB:-${SIL_MTL_CACHE_CAP_GB:-4}}"
  local mw19_dyld="" ca_abi=""
  if [ "${MW19_CROSSARCH_NOP:-1}" != 0 ] && [ -f "$ca_nop_dylib" ]; then
    . "$kit/tools/iw8-crossarch-abi.sh" || die "Missing ARM64EC compatibility check."
    ca_abi=$(sil_iw8_crossarch_abi mw167 "$mw19_exe_name" "$mw19_ca_engine")
    printf 'ARM64EC profile=%s bounds=%s sample_nan=%s flush_inf=%s\n' "${ca_abi:-standard}" "$D3DM_BOUNDS_CHECK" "$D3DM_SAMPLE_NAN_TO_ZERO" "$D3DM_FLUSH_POS_INF_TO_NAN" >> "$mw19_log"
    mw19_warn_gptk4_compat "$gptk4_ver" "$mw19_log" 1 "$ca_abi"
    mw19_dyld="$ca_nop_dylib"
  else
    mw19_warn_gptk4_compat "$gptk4_ver" "$mw19_log" 0 ""
  fi
  if [ "${MW19_REFLEX_SLEEP:-1}" != 0 ] && [ "${SIL_REFLEX_SLEEP:-1}" != 0 ] && [ -f "$reflex_dylib" ]; then
    mw19_dyld="${mw19_dyld:+${mw19_dyld}:}$reflex_dylib"
  fi
  if [ "${MW19_DIRECT_SCANOUT:-1}" != 0 ] && [ "${SIL_DIRECT_SCANOUT:-1}" != 0 ] && [ -f "$ds_dylib" ]; then
    mw19_dyld="${mw19_dyld:+${mw19_dyld}:}$ds_dylib"
  fi
  if [ "$eff_sc_cap" != 0 ] && [ "${SIL_MTL_CACHE_CAP_GB:-4}" != 0 ] && [ -f "$sc_dylib" ]; then
    mw19_dyld="${mw19_dyld:+${mw19_dyld}:}$sc_dylib"
  fi
  local m4_opt_dylib="$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
  if [ -f "$m4_opt_dylib" ] && {
       { [ "${MW19_METAL4_OPT:-1}" != 0 ] && [ "${SIL_METAL4_OPT:-1}" != 0 ] &&
         { [ "$mw19_eff_stage_bc" = 1 ] || [ -n "$mw19_eff_rm" ] || [ -n "$mw19_eff_vram_cap" ] ||
           [ -n "${SIL_SAMPLE_NAN_STAGE_MASK:-}${SIL_IR_UNALIGNED_TYPED:-}${SIL_IR_REDUCE_SINCOS:-}${SIL_IR_FLOAT_TO_UNORM:-}${SIL_IR_FLUSH_FRAG_NAN:-}${SIL_IR_COHERENT_MASK:-}${SIL_IR_COMPAT_CLEAR_MASK:-}" ]; }; } ||
       [ "${mw19_eff_cap_fix:-0}" = 1 ] || [ "${mw19_eff_eft_w3d:-0}" = 1 ];
     }; then
    mw19_dyld="${mw19_dyld:+${mw19_dyld}:}$m4_opt_dylib"
    export SIL_METAL4_OPT_EXE="${SIL_METAL4_OPT_EXE:-ModernWarfare.exe}"
  fi
  local mw19_attempt=1 game_debug="$WINEDEBUG"
  if [ "$game_debug" = "-all" ]; then
    game_debug="-all,err+virtual,err+seh"
  fi
  : > "$session_log"
  while :; do
    rc=0
    if [ -n "$mw19_dyld" ]; then
      WINEDEBUG="$game_debug" SIL_REFLEX_APP=mw19 SIL_IW8_CA_ABI="$ca_abi" SIL_REFLEX_EXE="ModernWarfare.exe" \
        SIL_REFLEX_BOOST_ON_LL="${MW19_REFLEX_BOOST_ON_LL:-${SIL_REFLEX_BOOST_ON_LL:-1}}" \
        SIL_MTL_CACHE_CAP_GB="$eff_sc_cap" DYLD_INSERT_LIBRARIES="$mw19_dyld" \
        MW19_SKIP_TESS="${MW19_SKIP_TESS:-1}" \
        MW19_BINK_FIX="$eff_bink_fix" \
        MW19_MIC_CAPTURE="$eff_mic" \
        "$wine_bin" "C:\\mw2019\\${mw19_exe_name}" ${launch_args[@]+"${launch_args[@]}"} >> "$session_log" 2>&1 || rc=$?
    else
      WINEDEBUG="$game_debug" "$wine_bin" "C:\\mw2019\\${mw19_exe_name}" ${launch_args[@]+"${launch_args[@]}"} >> "$session_log" 2>&1 || rc=$?
    fi
    if [ "$mw19_attempt" = 1 ] && {
         { [ "$rc" = 134 ] && mw19_pre_metal_ca_abort "$session_log"; } ||
         { [ "$rc" = 5 ] && ! grep -qE '\[D3DMetal:|\[sil-mtl-cache\]' "$session_log" 2>/dev/null && grep -q 'Unhandled page fault' "$session_log" 2>/dev/null; };
       }; then
      step "Modern Warfare hit a pre-Metal CrossArchitecture startup fault (exit $rc). Retrying once…"
      printf 'pre-Metal CrossArchitecture startup fault (exit %s); retrying once\n' "$rc" >> "$mw19_log"
      printf '\n--- retry attempt 2 ---\n' >> "$session_log"
      mw19_attempt=2
      sleep 1
      sil_iw8_clear_lock "$mw19_dir"
      if [ "$mw19_steam_mode" = 1 ] && [ "${mw19_steam_started:-0}" = 1 ]; then
        mw19_steam_shutdown "$wine_bin" "$mw19_ca_prefix" || true
        mw19_steam_started=0
      fi
      mw19_stop_wineserver "$WINESERVER"
      mw19_start_ca_wineserver "$home/logs/mw19.log"
      if [ "${has_drv:-0}" = 1 ] && [ -n "${drv_name:-}" ] && [ -n "${win_drv:-}" ]; then
        WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
          mw19_crossarch_service_ready "$wine_bin" "$drv_name" "$win_drv" || true
      fi
      if [ "$mw19_steam_mode" = 1 ]; then
        mw19_steam_start "$wine_bin" "$home/logs/mw19-steam-crossarch.log"
      else
        sil_iw8_watch_settings mw19 "$wine_bin" "$mw19_log"
      fi
      continue
    fi
    break
  done

  printf 'exit rc=%s at %s\n' "$rc" "$(date)" >> "$mw19_log"
  cleanup_mw19_crossarch
  trap - EXIT INT TERM

  mw19_crossarch_result "$rc" "$session_log" "$gptk4_ver" "$mtl_ver" "$has_drv"
}

mw19_crossarch_result() {
  local rc=$1 session_log=$2 gptk4_ver=$3 mtl_ver=$4 has_drv=$5
  case "$rc" in
    0|137|143) return 0 ;;
  esac
  # Wine can leave an empty session log. The pre-launch query is the only
  # confirmed service state. No service check runs for a game without a driver.
  local service_at_launch=unchecked
  [ "$has_drv" = 1 ] && service_at_launch=RUNNING
  printf '\n[MW2019] Wine ARM64 CrossArch · %s · Metal %s · service at launch=%s · exit=%s\n' \
    "$gptk4_ver" "$mtl_ver" "$service_at_launch" "$rc" >> "$session_log" || true
  if [ "$rc" -eq 66 ]; then
    die "Modern Warfare exited under Wine ARM64 (code 66). See logs/mw19/$(basename "$session_log")."
  fi
  die "Call of Duty: Modern Warfare exited unexpectedly (code $rc). See logs/mw19/$(basename "$session_log")."
}

mw19_launch() {
  mw19_check_platform

  # Script-scoped mw19_dir so Bash 3.2 EXIT traps still see it after die() unwinds locals.
  if [ "$mw19_steam_mode" = 1 ]; then
    mw19_prefix="$mw19_steam_prefix"
    mw19_ca_prefix="$mw19_steam_ca_prefix"
    if [ -n "${MW19_STEAM_DIR:-}" ]; then
      mw19_dir="$MW19_STEAM_DIR"
    else
      mw19_dir=$(mw19_run_steam_sh gamedir 2000950 2>/dev/null || true)
    fi
    [ -n "$mw19_dir" ] && [ -d "$mw19_dir" ] ||
      die "Call of Duty: Modern Warfare (2019) is not downloaded in Steam yet."
  else
    mw19_dir="${OWN_MW19_DIR:-}"
    [ -n "$mw19_dir" ] && [ -d "$mw19_dir" ] ||
      die "Choose your Call of Duty: Modern Warfare (2019) folder in Your Own Game Files first."
  fi
  local mw19_exe_path
  mw19_exe_path=$(mw19_find_file_ci "$mw19_dir" "ModernWarfare.exe" 2>/dev/null || true)
  [ -n "$mw19_exe_path" ] && [ -f "$mw19_exe_path" ] ||
    die "ModernWarfare.exe was not found in \"$mw19_dir\"."
  local mw19_exe_name=${mw19_exe_path##*/}

  mw19_resolve_engine >/dev/null
  mw19_launch_crossarch "$mw19_dir" "$mw19_exe_name"
  return $?

  mw19_ensure_engine || die "Could not prepare Native Rosetta 2 + Apple GPTK 4 engine."
  mkdir -p "$mw19_prefix" "$mw19_cache" "$mw19_logs"

  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT

  export WINEPREFIX="$mw19_prefix"
  export WINELOADER="$mw19_engine/lib/wine/x86_64-unix/wine"
  export WINESERVER="$mw19_engine/bin/wineserver"
  export WINEDLLPATH="$mw19_engine/lib/wine"
  export WINEARCH=win64
  export WINEESYNC=1
  export WINEMSYNC=1
  export ROSETTA_ADVERTISE_AVX=1
  export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
  export GST_PLUGIN_SYSTEM_PATH_1_0="$mw19_engine/lib64/gstreamer-1.0"
  export GST_PLUGIN_PATH_1_0=""
  export GST_REGISTRY_1_0="$mw19_cache/gstreamer-registry.bin"
  export WINEDLLOVERRIDES="winemenubuilder.exe=d;dxdiag.exe=d;ci=n;discord_game_sdk=n,b;steam_api64=n,b;version=n,b;powrprof=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b"
  export WINEDEBUG="${WINEDEBUG:--all}"

  # 1. Initialize isolated Native Rosetta 2 Wine 11.0 prefix (one-time)
  local ros_boot_log_name="mw19-wineboot.log"
  [ "$mw19_steam_mode" = 1 ] && ros_boot_log_name="mw19-steam-wineboot.log"
  if [ ! -f "$mw19_prefix/system.reg" ] || [ ! -d "$mw19_prefix/drive_c/windows/system32" ]; then
    step "Preparing isolated Wine prefix for Call of Duty: Modern Warfare (one-time setup)"
    WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$WINELOADER" wineboot --init < /dev/null > "$home/logs/$ros_boot_log_name" 2>&1 ||
      die "Failed to initialize Modern Warfare Wine prefix (see logs/$ros_boot_log_name)."
    "$WINESERVER" -w 2>/dev/null || true
  fi

  # Keep Documents prefix-local so macOS TCC never blocks MW2019 configs/saves
  mw19_profile_dirs "$mw19_prefix" prepare || die "Cannot isolate the Modern Warfare profile."

  # Symlink user's game folder to C:\mw2019 inside the isolated prefix:
  # zero duplication, zero modification of user files, and guarantees a short
  # valid ASCII Win32 path even if macOS folders contain spaces, trailing spaces,
  # Unicode characters, or reside on external volumes.
  ln -sfn "$mw19_dir" "$mw19_prefix/drive_c/mw2019"

  # 2. Install ci.dll + bcrypt.dll (SymCrypt NIST P-224/ECC curves) + GPTK 4 Windows DLLs into system32
  local sys32="$mw19_prefix/drive_c/windows/system32"
  mkdir -p "$sys32"
  local mod_name mod_src
  for mod_name in ci.dll bcrypt.dll; do
    mod_src="$mw19_native_payload/x86_64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    cmp -s "$mod_src" "$sys32/$mod_name" 2>/dev/null || cp -f "$mod_src" "$sys32/$mod_name"
  done
  local dll bn
  for dll in "$mw19_gptk4_dir/wine/x86_64-windows"/*.dll; do
    [ -f "$dll" ] || continue
    bn=$(basename "$dll")
    [ "$bn" = "nvngx-on-metalfx.dll" ] && continue
    cmp -s "$dll" "$sys32/$bn" 2>/dev/null || cp -f "$dll" "$sys32/$bn"
  done
  if [ -f "$mw19_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" ]; then
    cmp -s "$mw19_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/nvngx.dll" 2>/dev/null ||
      cp -f "$mw19_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/nvngx.dll"
    cmp -s "$mw19_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/_nvngx.dll" 2>/dev/null ||
      cp -f "$mw19_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/_nvngx.dll"
  fi

  # 3. Configure Wine Mac Driver (no RetinaMode / no CaptureDisplays / no gamma hijack),
  #    DllOverrides, Windows 10 22H2 version, and 30 s TDR delay (SHA-256 cached).
  local reg_file="$mw19_prefix/drive_c/mw19-setup.reg"
  cat > "$reg_file" <<'REG'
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

[HKEY_LOCAL_MACHINE\Software\Microsoft\Windows NT\CurrentVersion]
"CurrentBuild"="19045"
"CurrentBuildNumber"="19045"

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
  local pre_reg_sig
  pre_reg_sig=$(cat "$mw19_prefix/.sil-mw19-reg-sig" 2>/dev/null || true)
  sil_native_registry "$reg_file" "$mw19_prefix/.sil-mw19-reg-sig" "$ros_boot_log_name"
  if [ "$(cat "$mw19_prefix/.sil-mw19-reg-sig" 2>/dev/null || true)" != "$pre_reg_sig" ]; then
    "$WINESERVER" -k 2>/dev/null || true
    "$WINESERVER" -w 2>/dev/null || true
  fi

  if [ "$mw19_steam_mode" = 1 ]; then
    mw19_steam_handoff
    mw19_steam_prepare_prefix "$mw19_prefix" rosetta "$WINELOADER" "$WINESERVER" "$home/logs/$ros_boot_log_name"
  fi

  # 4-5. Hardware detection, display policy, and M1-M6+ preset + safety locks
  local mem_gb gpu_cores pcores chip_gen gpu_tier workers vram_scale tex_res shadow_res render_res aa_mode cfg_w cfg_h target_res
  dm_bin=""
  mw19_tune_prefix "$mw19_prefix" ".sil-mw19-hw-sig"

  # Clear stale Safe Mode crash markers so "Run in Safe Mode?" never blocks launch
  sil_iw8_clear_lock "$mw19_dir"

  # 6. Switch display to 1x target resolution BEFORE wineserver boots, with TRIPLE-REDUNDANT
  #    HiDPI + Game Mode auto-restore on normal quit, Cmd+Q, Stop, or crash.
  #    Script-scoped so Bash 3.2 EXIT traps still see them after die() or signals unwind locals.
  dm_pid="" dm_switched=0 drv_name="" has_brynhildr=0 _mw19_ros_cleaned=0
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  cleanup_mw19() {
    [ "${_mw19_ros_cleaned:-0}" = 1 ] && return 0
    _mw19_ros_cleaned=1
    trap - EXIT INT TERM
    unset DYLD_INSERT_LIBRARIES
    # Restore HiDPI desktop & gamma BEFORE stopping driver service / wineserver.
    sil_dx12_display_restore "${dm_bin:-}" "${gpctl:-}" "${home:-}" "$kit" "${dm_pid:-}" 1
    if [ "${has_brynhildr:-0}" = 1 ] && [ -n "${drv_name:-}" ] && [ -x "${WINELOADER:-}" ]; then
      WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe=d;dxdiag.exe=d;ci=n" \
        "$WINELOADER" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
      sleep 0.2
    fi
    if [ "${mw19_steam_mode:-0}" = 1 ] && [ "${mw19_steam_started:-0}" = 1 ] && [ -x "${WINELOADER:-}" ]; then
      mw19_steam_shutdown "$WINELOADER" "$mw19_prefix" || true
    fi
    [ -n "${WINESERVER:-}" ] && "$WINESERVER" -k 2>/dev/null || true
    mw19_profile_dirs "$mw19_prefix" cleanup 2>/dev/null || true
    sil_iw8_clear_lock "${mw19_dir:-}"
  }
  trap cleanup_mw19 EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  if [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    sil_dx12_display_hold "$dm_bin" "$cfg_w" "$cfg_h" "$home/logs/displaymode.log" "" $$ w
  fi

  # 7. Export SDL2 HIDAPI controller hints BEFORE wineserver/winebus.sys boots
  #    so DualShock 4, DualSense, Switch Pro/Joy-Con, 8BitDo, and Xbox controllers enumerate via XInput.
  sil_ca_setup_controller_env
  [ "${SDL_STICKS:-1}" != 0 ] && export SIL_BATCH_SDL_STICKS=1

  # Start persistent wineserver (-p60 with no space) and (if present) Ricochet driver
  "$WINESERVER" -p60 2>/dev/null || true
  local bryn_path=""
  bryn_path=$(mw19_select_driver "$mw19_dir")
  if [ -n "$bryn_path" ] && [ -f "$bryn_path" ]; then
    has_brynhildr=1
    local bryn_name=${bryn_path##*/}
    drv_name=$(mw19_detect_driver_name "$mw19_dir" "$bryn_name")
    local win_bryn="C:\\mw2019\\${bryn_name}"
    if ! "$WINELOADER" sc query "$drv_name" >/dev/null 2>&1; then
      "$WINELOADER" sc create "$drv_name" type= kernel start= demand binPath= "$win_bryn" >/dev/null 2>&1 || true
    else
      "$WINELOADER" sc config "$drv_name" binPath= "$win_bryn" >/dev/null 2>&1 || true
    fi
    if ! "$WINELOADER" sc query "$drv_name" 2>/dev/null | grep -q "RUNNING"; then
      "$WINELOADER" sc start "$drv_name" >/dev/null 2>&1 || true
      local drv_try
      for drv_try in 1 2 3 4 5 6; do
        sleep 1
        "$WINELOADER" sc query "$drv_name" 2>/dev/null | grep -q "RUNNING" && break
      done
    fi
  fi
  if [ "$mw19_steam_mode" = 1 ]; then
    mw19_steam_start "$WINELOADER" "$home/logs/mw19-steam.log"
    export SteamAppId=2000950 SteamGameId=2000950
  else
    unset SteamAppId SteamGameId
  fi

  # 8. Export Apple GPTK 4 (Metal 4 on macOS 27+ with >16 GB RAM, Metal 3 on
  #    macOS 15-26 or <=16 GB Macs to prevent Rosetta jetsam OOM, + MetalFX Temporal)
  #    + verified LLVM/AIR compiler optimizations + isolated Metal shader cache + Game Mode.
  local mtl4_default="0"
  [ "$(mw19_macos_major)" -ge 27 ] && [ "${mem_gb:-16}" -gt 16 ] && mtl4_default="1"
  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$mw19_gptk4_dir/external/libd3dshared.dylib"
  export D3DM_SUPPORT_DXR="${D3DM_SUPPORT_DXR:-0}"
  export D3DM_ENABLE_METALFX="${MW19_METALFX:-1}"
  if [ "$D3DM_ENABLE_METALFX" != "0" ] && ! mw19_has_metalfx_dll "x86_64-windows" "$mw19_gptk4_dir" "$sys32"; then
    export D3DM_ENABLE_METALFX=0
    step "Warning: Apple GPTK 4 is missing nvngx-on-metalfx.dll; disabling MetalFX (D3DM_ENABLE_METALFX=0) for this session."
    printf '%s WARNING: Apple GPTK 4 is missing nvngx-on-metalfx.dll (x86_64); degrading D3DM_ENABLE_METALFX=0.\n' \
      "$(date +%FT%T)" >> "$home/logs/mw19.log" 2>/dev/null || true
  fi
  export D3DM_NVNGX_PATH="C:\\windows\\system32"
  mw19_rosetta_metal "$mtl4_default"
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${MW19_HUD:-0}}"
  if [ "$mw19_steam_mode" = 1 ]; then
    export MW19_BINK_FIX="${STEAM_MW19_BINK_FIX:-0}"
  else
    export MW19_BINK_FIX="${MW19_BINK_FIX:-1}"
  fi
  export MW19_SKIP_TESS="${MW19_SKIP_TESS:-1}"
  sil_dx12_gamemode on "$gpctl"

  # One-time purge of stale tessellation entries in D3DMetal's pipeline_cache.bin
  # (keeps bytecode_cache.bin, stage_cache.bin, and functions.data intact) so
  # pre-existing cached HS+DS PSOs cannot bypass D3DMStageCache::CompileHull
  # and crash MTLCompilerService.
  if [ "$MW19_SKIP_TESS" != "0" ]; then
    local _base_cache d3dm_cache_root
    _base_cache="$(/usr/bin/env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null || true)"
    for d3dm_cache_root in \
      "${_base_cache}d3dm/ModernWarfare.exe/shaders.cache" \
      "${_base_cache}${DIRHELPER_USER_DIR_SUFFIX}/d3dm/ModernWarfare.exe/shaders.cache"
    do
      if [ -d "$d3dm_cache_root" ] && [ ! -f "$d3dm_cache_root/.sil-skip-tess-v1" ]; then
        rm -f "$d3dm_cache_root"/*/pipeline_cache.bin 2>/dev/null || true
        : > "$d3dm_cache_root/.sil-skip-tess-v1" 2>/dev/null || true
      fi
    done
  fi

  sil_dx12_apply_maxfps "${STEAM_MW19_MAXFPS:-${MW19_MAX_FPS:-${MAXFPS:-}}}"

  # Collect launch args dynamically
  local launch_args=() arg_line
  while IFS= read -r arg_line; do
    [ -n "$arg_line" ] && launch_args+=("$arg_line")
  done < <(mw19_detect_launch_args "$mw19_dir")
  if [ -n "${GAME_ARGS:-}" ]; then
    # shellcheck disable=SC2206
    launch_args+=($GAME_ARGS)
  fi

  local session_log="$mw19_logs/$(date +%Y%m%dT%H%M%S)-$$.log"
  local mw19_log="$home/logs/mw19.log"
  local gptk4_ver mtl_ver=3
  gptk4_ver=$(mw19_gptk4_version)
  [ "$D3DM_MTL4" = 1 ] && mtl_ver=4
  local ctrl_summary
  ctrl_summary=$(sil_ca_controller_log_summary "$mw19_engine")
  local mode_tag=""
  [ "$mw19_steam_mode" = 1 ] && mode_tag="Steam · "
  printf '%s\n' "--- $(date) Call of Duty: Modern Warfare (2019) [${mode_tag}Native Rosetta 2 + Wine 11.0 + Apple GPTK 4 (${gptk4_ver}) + Metal ${mtl_ver}] dir=$mw19_dir res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p workers=${workers} vram=${vram_scale} driver=${drv_name:-none} metalfx=${D3DM_ENABLE_METALFX} mtl4=${D3DM_MTL4} bounds=${D3DM_BOUNDS_CHECK} sample_nan=${D3DM_SAMPLE_NAN_TO_ZERO} flush_inf=${D3DM_FLUSH_POS_INF_TO_NAN} binkfix=${MW19_BINK_FIX} fastir=${MW19_D3DM_FAST_IR:-${MW19_FAST_IR:-0}} fragnan=${MW19_FLUSH_FRAG_NAN:-1} ${ctrl_summary} cache=${DIRHELPER_USER_DIR_SUFFIX} args=${launch_args[*]:-}" >> "$mw19_log"
  printf 'session log: %s\n' "$session_log" >> "$mw19_log"
  case "${MW19_ENGINE:-auto}" in
    auto|crossarch|arm64|'') ;;
    *) printf '%s NOTE: Ignoring deprecated MW19_ENGINE=%s (Modern Warfare is CrossArchitecture-only on macOS 27+).\n' "$(date +%FT%T)" "$MW19_ENGINE" >> "$mw19_log" ;;
  esac
  mw19_warn_gptk4_compat "$gptk4_ver" "$mw19_log" 0 ""

  if [ "$mw19_steam_mode" = 1 ]; then
    step "Steam Library: let shaders finish installing on the menu; choose No if asked for optimal settings."
  else
    step "Offline multiplayer: let shaders finish, then press X (Create Local Game) before opening Weapons."
  fi
  step "Launching Call of Duty: Modern Warfare (Native Rosetta 2 + Apple GPTK 4 Metal ${mtl_ver})…"
  if [ "$mw19_steam_mode" != 1 ]; then
    sil_iw8_watch_settings mw19 "$WINELOADER" "$mw19_log"
  fi
  cd "$mw19_prefix/drive_c/mw2019" || die "Could not enter Modern Warfare game folder."

  local rc=0 hot_nop=0 reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-x86_64.dylib" mw19_dyld=""
  if [ -f "$mw19_nop_dylib" ]; then
    # Never patch ModernWarfare.exe .text in memory in Steam mode (anti-cheat safety);
    # rely strictly on the macOS POSIX SIGILL handler instead.
    if [ "$mw19_steam_mode" != 1 ] && [ "$drv_name" = atvi-brynhildr_steam_iw8 ] && [ "${MW19_HOT_NOP:-1}" = 1 ]; then
      hot_nop=1
    fi
    mw19_dyld="$mw19_nop_dylib"
  fi
  if [ "${MW19_REFLEX_SLEEP:-1}" != 0 ] && [ "${SIL_REFLEX_SLEEP:-1}" != 0 ] && [ -f "$reflex_dylib" ]; then
    mw19_dyld="${mw19_dyld:+${mw19_dyld}:}$reflex_dylib"
  fi
  if [ -n "$mw19_dyld" ]; then
    SIL_REFLEX_APP=mw19 MW19_HOT_NOP="$hot_nop" SIL_REFLEX_EXE="ModernWarfare.exe" DYLD_INSERT_LIBRARIES="$mw19_dyld" \
      "$WINELOADER" "C:\\mw2019\\${mw19_exe_name}" ${launch_args[@]+"${launch_args[@]}"} > "$session_log" 2>&1 || rc=$?
  else
    "$WINELOADER" "C:\\mw2019\\${mw19_exe_name}" ${launch_args[@]+"${launch_args[@]}"} > "$session_log" 2>&1 || rc=$?
  fi

  printf 'exit rc=%s at %s\n' "$rc" "$(date)" >> "$mw19_log"
  cleanup_mw19
  trap - EXIT INT TERM

  # Exit codes 0, 137 (Cmd+Q SIGKILL), and 143 (Siliconium Stop SIGTERM) are clean exits
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 137 ] && [ "$rc" -ne 143 ]; then
    die "Call of Duty: Modern Warfare exited unexpectedly (code $rc). See logs/mw19/$(basename "$session_log")."
  fi
  return 0
}

case "${1:-}" in
launch)
  shift
  case "${1:-}" in
    --steam) mw19_steam_mode=1 ;;
    "") ;;
    *) die "usage: mw19.sh launch [--steam] | stop | reset" ;;
  esac
  mw19_launch
  ;;
stop)   mw19_stop ;;
reset)
  mw19_stop
  exec /bin/bash "$kit/uninstall.sh" mw19
  ;;
*)
  die "usage: mw19.sh launch [--steam] | stop | reset"
  ;;
esac
