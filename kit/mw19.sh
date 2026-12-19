#!/bin/bash
# Siliconium: Call of Duty: Modern Warfare (2019) under Your Own Game Files
#
#   mw19.sh launch    launch ModernWarfare.exe via Rosetta 2 + Wine 11.0 + Apple GPTK 4
#                     (Metal 4 on macOS 27+, Metal 3 on macOS 15–26).
#                     Experimental Wine 12 ARM64EC on macOS 27+ only when
#                     MW19_ENGINE=crossarch and the runtime is available.
#   mw19.sh stop      stop MW2019, Ricochet driver, wineserver, Game Mode, and restore HiDPI display
#   mw19.sh reset     reset MW2019's isolated Wine prefixes & staged engines (keeps game files)
#
# Strictly isolated from Black Ops 7, MW4, IW8-Mod (Warzone), Steam, Battle.net, and Plutonium:
#   - CrossArch (macOS 27+):   $home/cache/mw19-crossarch-engine/, $home/prefix-mw19-crossarch/,
#                              $home/cache/mw19-crossarch/, DIRHELPER io.siliconium.mw19.crossarch.mtl*
#   - Rosetta 2 (macOS 15+): $home/cache/mw19-native-engine/, $home/prefix-mw19-native/,
#                              $home/cache/mw19-native/, DIRHELPER io.siliconium.mw19.rosetta.mtl*
#   - Shared logs:             $home/logs/mw19/
#   - Launches directly from OWN_MW19_DIR via prefix symlink (C:\mw2019) with zero file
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
. "$kit/tools/iw8-profile.sh"

step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

mw19_engine="$home/cache/mw19-native-engine"
mw19_prefix="$home/prefix-mw19-native"
mw19_cache="$home/cache/mw19-native"
mw19_ca_engine="$home/cache/mw19-crossarch-engine"
mw19_ca_prefix="$home/prefix-mw19-crossarch"
mw19_ca_cache="$home/cache/mw19-crossarch"
mw19_logs="$home/logs/mw19"
mw19_gptk4_dir="$home/cache/gptk4"
mw19_gptk4_fw="$mw19_gptk4_dir/D3DMetal.framework"
mw19_gptk4_ca_fw="$mw19_gptk4_dir/CrossArchitecture.framework"
mw19_native_payload="$kit/payload/bo7/native-wine"
mw19_ca_wine_url="https://github.com/callumgare/wine-mac-builds/releases/download/wine-macfixes-11.23-build7-macos-arm64/wine-macfixes-11.23-build7-macos-arm64.tar.xz"
mw19_ca_wine_sha256="8e927ee9cb8aa65085f4e354042c2a52ac076a5380bafd7977c8e4ba314721c0"
mw19_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"
mw19_nop_dylib="$kit/payload/mw19/libmw19-rosetta-nop-x86_64.dylib"

mw19_macos_major() {
  local v
  v=$(SYSTEM_VERSION_COMPAT=0 sw_vers -productVersion 2>/dev/null || echo "15.0")
  v=${v%%.*}
  case "$v" in ''|*[!0-9]*) v=15 ;; esac
  printf '%s\n' "$v"
}

mw19_macos_version() {
  local v="${MW19_MACOS_VERSION:-}"
  if [ -z "${MW19_MACOS_VERSION+x}" ]; then
    v=$(SYSTEM_VERSION_COMPAT=0 sw_vers -productVersion 2>/dev/null || echo "15.0")
  fi
  printf '%s\n' "$v"
}

mw19_macos_is_at_least_27_3() {
  local v major minor rest
  v=$(mw19_macos_version)
  IFS='.' read -r major minor rest <<< "$v"
  case "$major" in ''|*[!0-9]*) major=0 ;; esac
  case "$minor" in ''|*[!0-9]*) minor=0 ;; esac
  [ "$major" -gt 27 ] || { [ "$major" -eq 27 ] && [ "$minor" -ge 3 ]; }
}

mw19_os_build() {
  local raw="${MW19_OS_BUILD:-}"
  if [ -z "${MW19_OS_BUILD+x}" ]; then
    raw=$(sysctl -n kern.osversion 2>/dev/null || true)
  fi
  raw=${raw//[^A-Za-z0-9]/}
  printf '%s\n' "$raw"
}

mw19_gptk4_compare_4_0b4() {   # <version> -> older|exact|newer|unknown
  local v="${1#D3DMetal-}" ver_re maj min patch pre pre_num
  ver_re='^([0-9]+)\.([0-9]+)(\.([0-9]+))?([a-zA-Z]+([0-9]+))?([-._].*)?$'
  [[ "$v" =~ $ver_re ]] || { printf 'unknown\n'; return 0; }
  maj=$((10#${BASH_REMATCH[1]}))
  min=$((10#${BASH_REMATCH[2]}))
  patch=$((10#${BASH_REMATCH[4]:-0}))
  pre="${BASH_REMATCH[5]:-}"
  pre_num=$((10#${BASH_REMATCH[6]:-0}))
  if [ "$maj" -lt 4 ]; then printf 'older\n'; return 0; fi
  if [ "$maj" -gt 4 ] || [ "$min" -gt 0 ] || [ "$patch" -gt 0 ]; then printf 'newer\n'; return 0; fi
  if [ -z "$pre" ]; then printf 'newer\n'; return 0; fi
  case "$pre" in
    [bB][0-9]*)
      if [ "$pre_num" -lt 4 ]; then printf 'older\n'
      elif [ "$pre_num" -eq 4 ]; then printf 'exact\n'
      else printf 'newer\n'
      fi
      ;;
    [aA]*) printf 'older\n' ;;
    [rR][cC]*) printf 'newer\n' ;;
    *) printf 'unknown\n' ;;
  esac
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
  local d=$1 want=$2 found=""
  [ -d "$d" ] || return 1
  if [ -f "$d/$want" ]; then
    # On case-insensitive APFS, resolve exact on-disk casing only via fast direct lookup;
    # exact-cased $want already matches cleanly.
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

mw19_gptk4_bin() {
  if [ -f "$mw19_gptk4_fw/Versions/A/D3DMetal" ]; then
    printf '%s\n' "$mw19_gptk4_fw/Versions/A/D3DMetal"
  elif [ -f "$mw19_gptk4_fw/D3DMetal" ]; then
    printf '%s\n' "$mw19_gptk4_fw/D3DMetal"
  fi
}

mw19_gptk4_version() {
  local bin
  bin=$(mw19_gptk4_bin)
  [ -n "$bin" ] || return 0
  if [ -f "$mw19_gptk4_dir/VERSION" ]; then
    tr -d '\r\n' < "$mw19_gptk4_dir/VERSION"
    printf '\n'
    return 0
  fi
  /usr/bin/strings "$bin" 2>/dev/null | awk '/PROJECT:D3DMetal-/ && !found { sub(/.*PROJECT:/, ""); print; found=1 }'
}

mw19_has_gptk4() {
  [ -n "$(mw19_gptk4_bin)" ] &&
    [ -f "$mw19_gptk4_dir/external/libd3dshared.dylib" ] &&
    [ -f "$mw19_gptk4_dir/wine/x86_64-windows/d3d12.dll" ] &&
    [ -f "$mw19_native_payload/x86_64-unix/ntdll.so" ]
}

mw19_has_gptk4_crossarch() {
  [ "$(mw19_macos_major)" -ge 27 ] &&
    [ -n "$(mw19_gptk4_bin)" ] &&
    [ -d "$mw19_gptk4_ca_fw" ] &&
    [ -f "$mw19_gptk4_dir/external/libd3dshared.dylib" ] &&
    [ -f "$mw19_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so" ] &&
    [ -f "$mw19_gptk4_dir/wine/aarch64-windows/libcrossarchitecture.dll" ] &&
    [ -f "$mw19_gptk4_dir/wine/aarch64-windows/d3d12.dll" ] &&
    [ -f "$mw19_ca_overlay" ]
}

mw19_resolve_engine() {
  local req="${MW19_ENGINE:-auto}"
  case "$req" in
    crossarch|arm64)
      if mw19_has_gptk4_crossarch; then printf 'crossarch\n'; else printf 'rosetta\n'; fi
      ;;
    rosetta|native|*)
      # Keep the verified campaign and multiplayer engine until both modes
      # also pass real gameplay tests under ARM64EC.
      printf 'rosetta\n'
      ;;
  esac
}

mw19_check_platform() {
  local is_arm64 os_ver os_major engine_mode
  is_arm64=$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)
  if [ "$is_arm64" != "1" ] && [ "$(uname -m 2>/dev/null || true)" != "arm64" ]; then
    die "Call of Duty: Modern Warfare (2019) requires an Apple Silicon Mac (M1 or newer)."
  fi
  os_ver=$(SYSTEM_VERSION_COMPAT=0 sw_vers -productVersion 2>/dev/null || echo "0")
  os_major=${os_ver%%.*}
  case "$os_major" in ''|*[!0-9]*) os_major=0 ;; esac
  if [ "$os_major" -lt 15 ]; then
    die "Call of Duty: Modern Warfare (2019) requires macOS 15 Sequoia or newer (detected macOS ${os_ver})."
  fi
  engine_mode=$(mw19_resolve_engine)
  if [ "$engine_mode" = "crossarch" ]; then
    return 0
  fi
  if [ ! -f "/Library/Apple/usr/libexec/oah/libRosettaRuntime" ]; then
    die "Rosetta 2 is required for the default engine. Install it in Terminal with: softwareupdate --install-rosetta --agree-to-license"
  fi
  if ! mw19_has_gptk4; then
    die "Apple Game Porting Toolkit 4 (D3DMetal 4) is required for Call of Duty: Modern Warfare (2019). Click Import GPTK 4… on the Modern Warfare row or in its Settings panel to import your Apple Developer GPTK 4 .dmg."
  fi
}

mw19_ensure_crossarch_engine() (  # <game exe>
  set -o pipefail
  mw19_has_gptk4_crossarch || die "Native ARM64 CrossArchitecture requires macOS 27+ and Apple GPTK 4 (with CrossArchitecture.framework)."
  . "$kit/tools/digest.sh" || die "Missing file integrity helpers."
  . "$kit/tools/iw8-crossarch-abi.sh" || die "Missing IW8 version check."
  . "$kit/tools/mw19-wine-context.sh" || die "Missing MW2019 Wine module checks."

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
     [ -e "$mw19_ca_engine/lib/external/D3DMetal.framework" ]; then
    return 0
  fi

  mkdir -p "$home/cache" || die "Could not create Siliconium cache directory."
  /usr/bin/shlock -p $$ -f "$mw19_ca_engine.pid" || die "Cannot lock the Modern Warfare CrossArchitecture engine cache."
  trap 'if [ -n "$stage" ]; then rm -rf "$stage"; fi; rm -f "$mw19_ca_engine.pid"' EXIT
  . "$kit/tools/engine-swap.sh" || die "Missing engine staging helpers."
  sil_recover_engine "$mw19_ca_engine" || die "Could not restore the previous MW2019 ARM64 engine."

  dl_cache="$home/cache/bo7-crossarch-downloads"
  tar_file="$dl_cache/wine-macfixes-11.23-build7-macos-arm64.tar.xz"
  mkdir -p "$dl_cache"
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
  stage=$(mktemp -d "$home/cache/mw19-crossarch-engine.tmp.XXXXXX") || die "Could not create CrossArchitecture staging folder."
  /usr/bin/tar -xJf "$tar_file" -C "$stage" || die "Failed to extract ARM64 Wine runtime."
  top=$(find "$stage" -mindepth 1 -maxdepth 1 -type d | head -n 1)
  [ -n "$top" ] && [ -d "$top/lib/wine/aarch64-unix/wine.app" ] || die "Extracted ARM64 Wine archive is missing wine.app."

  # Overlay Siliconium's optimized Wine 12 CrossArchitecture modules while
  # preserving stock SDL2-enabled winebus.so if the overlay lacks SDL support
  # (required for DualShock 4, DualSense, Xbox, and Switch Pro XInput routing).
  cp -f "$top/lib/wine/aarch64-unix/winebus.so" "$top/lib/wine/aarch64-unix/winebus.so.stock" 2>/dev/null || true
  /bin/bash "$kit/tools/crossarch-overlay.sh" "$mw19_ca_overlay" "$top" || die "Failed to apply Siliconium CrossArchitecture overlay."
  if [ "$kernel_sha" = "$sil_mw19_context_kernel" ]; then
    sil_mw19_stage_wine_context "$top" "$delta" || die "Could not verify or apply the MW2019 ARM64 Wine update. Choose Automatic (Rosetta 2)."
  fi
  sil_mw19_kernel_matches "$top" "$kernel_sha" || die "MW2019 ARM64 Wine module verification failed."
  if [ -f "$top/lib/wine/aarch64-unix/winebus.so.stock" ]; then
    if ! /usr/bin/strings "$top/lib/wine/aarch64-unix/winebus.so" 2>/dev/null | grep -F 'SDL_Init' >/dev/null; then
      mv -f "$top/lib/wine/aarch64-unix/winebus.so.stock" "$top/lib/wine/aarch64-unix/winebus.so"
    else
      rm -f "$top/lib/wine/aarch64-unix/winebus.so.stock"
    fi
  fi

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

mw19_ensure_engine() {
  local base="$home/engine"
  if [ ! -x "$base/lib/wine/x86_64-unix/wine" ] || [ ! -x "$base/bin/wineserver" ]; then
    step "Installing Siliconium Wine engine (one-time setup)"
    /bin/bash "$kit/install-engine.sh" || die "Could not install Siliconium Wine engine."
  fi

  . "$kit/tools/native-wine.sh" || die "Missing native Wine helpers."
  sil_native_prepare "$base" "$mw19_native_payload" "$mw19_gptk4_dir" "$mw19_engine" \
    ".sil-mw19-sig" "Modern Warfare" || die "Could not prepare the Modern Warfare engine."
}

# Dynamically detect the Ricochet kernel driver service name from the game folder
# (bootstrap.data.bin, start_game_.py, !start_cod.bat, or installscript_*.vdf) so
# Steam, Battle.net, 1.64 WZ, and custom offline builds all work without hardcoding.
mw19_detect_driver_name() {   # <game_dir> [driver_filename]
  local d=$1 drv_file=${2:-} name="" f=""
  f=$(mw19_find_file_ci "$d" "bootstrap.data.bin" 2>/dev/null || true)
  if [ -n "$f" ] && [ -f "$f" ]; then
    name=$(/usr/bin/strings "$f" 2>/dev/null | grep -oE 'atvi-(brynhildr|randgrid)[A-Za-z0-9_-]*' | head -1 || true)
  fi
  if [ -z "$name" ]; then
    f=$(mw19_find_file_ci "$d" "start_game_.py" 2>/dev/null || true)
    if [ -n "$f" ] && [ -f "$f" ]; then
      name=$(sed -nE "s/^[[:space:]]*driver_name[[:space:]]*=[[:space:]]*['\"]([A-Za-z0-9_-]+)['\"].*/\1/p" "$f" | head -1 || true)
    fi
  fi
  if [ -z "$name" ]; then
    f=$(mw19_find_file_ci "$d" "!start_cod.bat" 2>/dev/null || true)
    if [ -n "$f" ] && [ -f "$f" ]; then
      name=$(sed -nE 's/^[[:space:]]*[Ss][Ee][Tt][[:space:]]+DRIVERNAME=([A-Za-z0-9_-]+).*/\1/p' "$f" | head -1 || true)
    fi
  fi
  if [ -z "$name" ]; then
    for f in "$d"/installscript_*.vdf; do
      [ -f "$f" ] || continue
      name=$(grep -oE 'atvi-(brynhildr|randgrid)[A-Za-z0-9_-]*' "$f" 2>/dev/null | head -1 || true)
      [ -n "$name" ] && break
    done
  fi
  if [ -z "$name" ]; then
    case "$drv_file" in
      [Rr]andgrid.sys) name="atvi-randgrid_sr" ;;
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
  local log_target="${1:-/dev/null}"
  if [ "${MW19_MSYNC_FIX:-1}" != 0 ] && [ -f "$shim" ]; then
    MW4_MSYNC_LOG=1 DYLD_INSERT_LIBRARIES="$shim" "$WINESERVER" -p60 >> "$log_target" 2>&1 || true
  else
    "$WINESERVER" -p60 2>/dev/null || true
  fi
}

mw19_stop_wineserver() {
  local ws="${1:-${WINESERVER:-}}" wait_pid="" i=0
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

mw19_has_metalfx_dll() {   # <arch_subdir> [gptk4_dir] [sys32_dir]
  local arch=$1 gdir=${2:-$mw19_gptk4_dir} s32=${3:-}
  [ -s "$gdir/wine/$arch/nvngx-on-metalfx.dll" ] &&
    { [ -z "$s32" ] || { [ -s "$s32/nvngx.dll" ] && [ -s "$s32/_nvngx.dll" ]; }; }
}

mw19_pre_metal_ca_abort() {   # <session_log>
  LC_ALL=C awk '
    /\[D3DMetal:|\[libMTLHud\]|metal-HUD: [0-9]+,/ { metal = 1; exit }
    /assertion failed:.*emulated forward to an arm pc|ThreadContextRegisterState\.cpp:[0-9]+|move_to_instruction_boundary/ { ca_abort = 1 }
    END { exit !(ca_abort && !metal) }
  ' "$1" 2>/dev/null
}

mw19_stop() {
  local default_home=0 dm_bin gpctl
  [ "${home:-}" = "$HOME/Library/Application Support/Siliconium" ] && default_home=1
  if [ "$default_home" = 1 ]; then
    pkill -TERM -if 'C:\\mw2019\\ModernWarfare\.exe' 2>/dev/null || true
  fi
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
  local cpu_brand gpu_weight gpu_score cur_w=1920 cur_h=1080 cur_hz=60 eff_display_mode hw_sig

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
  # M1=10, M2=12, M3=14 (Dynamic Caching), M4=16, M5=19, M6+=22
  if [ "$chip_gen" -ge 6 ]; then gpu_weight=22
  elif [ "$chip_gen" -eq 5 ]; then gpu_weight=19
  elif [ "$chip_gen" -eq 4 ]; then gpu_weight=16
  elif [ "$chip_gen" -eq 3 ]; then gpu_weight=14
  elif [ "$chip_gen" -eq 2 ]; then gpu_weight=12
  else gpu_weight=10; fi
  gpu_score=$(( gpu_cores * gpu_weight ))

  # Tier 1 (<240): M1/M2/M3/M4/M5 base, M1 Pro, M2 Pro -> up to 1080p 1x
  # Tier 2 (240..419): M1 Max, M2 Max 30c, M3 Pro 18c, M4 Pro, M5 Pro -> up to 1440p 1x
  # Tier 3 (420..649): M2 Max 38c, M3/M4/M5 Max -> up to 1440p 1x, High quality
  # Tier 4 (>=650): M3/M4/M5/M6+ Max 40c+ & Ultra -> up to native 4K 1x, High quality
  if [ "$gpu_score" -ge 650 ]; then gpu_tier=4
  elif [ "$gpu_score" -ge 420 ]; then gpu_tier=3
  elif [ "$gpu_score" -ge 240 ]; then gpu_tier=2
  else gpu_tier=1; fi

  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  if [ "${home:-}" = "$HOME/Library/Application Support/Siliconium" ] &&
     [ -x "$dm_bin" ] && [ "$dm_bin" = "$kit/tools/displaymode" ]; then
    if pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null; then sleep 0.2; fi
    env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
  fi
  if [ -x "$dm_bin" ]; then
    read -r cur_w cur_h cur_hz < <("$dm_bin" current 2>/dev/null || echo "1920 1080 60")
    case "$cur_w" in ''|*[!0-9]*) cur_w=1920 ;; esac
    case "$cur_h" in ''|*[!0-9]*) cur_h=1080 ;; esac
    case "$cur_hz" in ''|*[!0-9]*) cur_hz=60 ;; esac
  fi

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
# The verified Rosetta defaults and in-game quality profile are independent.
mw19_crossarch_metal() {
  local precise=1 drawables=2
  local fast_ir="${MW19_D3DM_FAST_IR:-${MW19_FAST_IR:-0}}"
  [ "$fast_ir" = 0 ] || precise=0
  if [ "$chip_gen" = 1 ] && [ "$mem_gb" = 16 ] &&
     [ "$gpu_cores" = 16 ] && [ "$pcores" = 8 ]; then
    drawables=3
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
  # Keep BO7's LLVM/AIR overrides unset by default on IW8 (2019 DX12 shaders)
  # to prevent terrain/lighting corruption; opt-in via MW19_*=1 for experiments.
  if [ "${MW19_AIR_DISCARD_NORETURN:-0}" != 0 ]; then export AIR_DISCARD_FRAGMENT_NORETURN="$MW19_AIR_DISCARD_NORETURN"; else unset AIR_DISCARD_FRAGMENT_NORETURN; fi
  if [ "${MW19_METALFE_REASSOCIATE:-0}" != 0 ]; then export METALFE_EARLY_REASSOCIATE="$MW19_METALFE_REASSOCIATE"; else unset METALFE_EARLY_REASSOCIATE; fi
  if [ "${MW19_AGX3_HOIST:-0}" != 0 ]; then export LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF="$MW19_AGX3_HOIST"; else unset LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF; fi
  local bc_tag=0 sn_tag=0 fi_tag=0 cache_suffix os_build
  [ "$D3DM_BOUNDS_CHECK" != 0 ] && bc_tag=1
  [ "$D3DM_SAMPLE_NAN_TO_ZERO" != 0 ] && sn_tag=1
  [ "$D3DM_FLUSH_POS_INF_TO_NAN" != 0 ] && fi_tag=1
  cache_suffix="io.siliconium.mw19.crossarch.mtl${D3DM_MTL4}.bc${bc_tag}.nan${sn_tag}${fi_tag}"
  if [ -n "${AIR_DISCARD_FRAGMENT_NORETURN:-}${METALFE_EARLY_REASSOCIATE:-}${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-}" ]; then
    cache_suffix="${cache_suffix}.opt1"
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
# while preserving M1 (Apple7) verified fast-IR defaults.
mw19_rosetta_metal() {
  local mtl4_def="${1:-}" guard_default=0 precise=1 gen="${chip_gen:-1}"
  local fast_ir="${MW19_D3DM_FAST_IR:-${MW19_FAST_IR:-0}}"
  if [ -z "$mtl4_def" ]; then
    mtl4_def=0
    [ "$(mw19_macos_major)" -ge 27 ] && mtl4_def=1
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
  local bc_tag=0 sn_tag=0 fi_tag=0 cache_suffix os_build
  [ "$D3DM_BOUNDS_CHECK" != 0 ] && bc_tag=1
  [ "$D3DM_SAMPLE_NAN_TO_ZERO" != 0 ] && sn_tag=1
  [ "$D3DM_FLUSH_POS_INF_TO_NAN" != 0 ] && fi_tag=1
  cache_suffix="io.siliconium.mw19.rosetta.mtl${D3DM_MTL4}.bc${bc_tag}.nan${sn_tag}${fi_tag}"
  if [ -n "${AIR_DISCARD_FRAGMENT_NORETURN:-}${METALFE_EARLY_REASSOCIATE:-}${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-}" ]; then
    cache_suffix="${cache_suffix}.opt1"
  fi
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

mw19_launch_crossarch() {   # <mw19_dir> <mw19_exe_name>
  local mw19_dir=$1 mw19_exe_name=$2
  mw19_ensure_crossarch_engine "$mw19_dir/$mw19_exe_name" || die "Could not prepare Native ARM64 CrossArchitecture + Apple GPTK 4 engine."
  . "$kit/tools/digest.sh" || die "Missing file integrity helpers."
  . "$kit/tools/mw19-wine-context.sh" || die "Missing MW2019 Wine module checks."
  sil_mw19_prefix_dirs "$mw19_ca_prefix" || die "The MW2019 ARM64 prefix contains an invalid Windows folder."
  mkdir -p "$mw19_ca_prefix" "$mw19_ca_cache" "$mw19_logs"

  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT WINELOADER ROSETTA_ADVERTISE_AVX

  local wine_bin="$mw19_ca_engine/bin/wine"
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

  export WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n;discord_game_sdk=n,b;steam_api64=n,b;version=n,b;powrprof=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b"

  # 1. Initialize isolated Native ARM64 CrossArchitecture prefix (one-time).
  #    Never pre-start wineserver -p* ahead of wineboot --init on an empty prefix:
  #    doing so causes services.exe to fail with ERROR_DIRECTORY (267) and drop
  #    PlugPlay/winebus/winehid. Run with WINEMSYNC=0 WINEESYNC=0 + wineserver -w.
  [ -f "$kit/tools/crossarch-prefix.sh" ] && . "$kit/tools/crossarch-prefix.sh"
  local prefix_fresh=0
  if [ ! -f "$mw19_ca_prefix/system.reg" ] || [ ! -d "$mw19_ca_prefix/drive_c/windows/system32" ]; then
    prefix_fresh=1
    step "Preparing isolated Native ARM64 CrossArchitecture prefix for Call of Duty: Modern Warfare (one-time setup)"
    : > "$home/logs/mw19-crossarch-wineboot.log"
    mw19_stop_wineserver "$WINESERVER"
    WINEMSYNC=0 WINEESYNC=0 WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$wine_bin" wineboot --init < /dev/null >> "$home/logs/mw19-crossarch-wineboot.log" 2>&1 ||
      die "Failed to initialize Modern Warfare CrossArchitecture Wine prefix (see logs/mw19-crossarch-wineboot.log)."
    "$WINESERVER" -w < /dev/null >> "$home/logs/mw19-crossarch-wineboot.log" 2>&1 || true
  fi

  # Keep Documents prefix-local and migrate existing players/ configs from prefix-mw19-native once
  sil_mw19_prefix_dirs "$mw19_ca_prefix" || die "The MW2019 ARM64 prefix contains an invalid Windows folder."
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
    sil_ca_repair_prefix_services "$mw19_ca_prefix" "$wine_bin" "$WINESERVER" "$home/logs/mw19-crossarch-wineboot.log" "$ca_reg_stamp" ||
      die "Failed to repair Modern Warfare Wine controller services (see logs/mw19-crossarch-wineboot.log)."
  fi
  ca_reg_sig=$(sil_digest_files "$reg_file" "$mw19_ca_engine/lib/wine/aarch64-unix/ntdll.so") ||
    die "Could not verify CrossArchitecture Wine setup files."
  if [ "$(cat "$ca_reg_stamp" 2>/dev/null || true)" != "$ca_reg_sig" ]; then
    for ca_reg_try in 1 2 3; do
      ca_reg_rc=0
      mw19_start_ca_wineserver "$home/logs/mw19-crossarch-wineboot.log"
      WINEDEBUG="-all,+err" "$wine_bin" regedit "C:\\${reg_file##*/}" </dev/null >>"$home/logs/mw19-crossarch-wineboot.log" 2>&1 || ca_reg_rc=$?
      [ "$ca_reg_rc" -eq 0 ] && break
      mw19_stop_wineserver "$WINESERVER"
      sleep 1
    done
    if [ "$ca_reg_rc" -ne 0 ]; then
      rm -f "$reg_file"
      die "CrossArchitecture Wine registry setup failed (exit $ca_reg_rc). See logs/mw19-crossarch-wineboot.log."
    fi
    printf '%s\n' "$ca_reg_sig" > "$ca_reg_stamp" || die "Could not save CrossArchitecture Wine setup status."
    # Restart wineserver so winebus.sys re-reads WineBus\Devices\054c/* on clean startup
    mw19_stop_wineserver "$WINESERVER"
  fi
  rm -f "$reg_file"

  # 4-5. Hardware detection, display policy, and M1-M6+ preset + safety locks
  local mem_gb gpu_cores pcores chip_gen gpu_tier workers vram_scale tex_res shadow_res render_res aa_mode cfg_w cfg_h target_res dm_bin
  mw19_tune_prefix "$mw19_ca_prefix" ".sil-mw19-ca-hw-sig"

  sil_iw8_clear_lock "$mw19_dir"

  # 6. Switch display to 1x target resolution BEFORE wineserver boots, with TRIPLE-REDUNDANT
  #    HiDPI + Game Mode auto-restore on normal quit, Cmd+Q, Stop, or crash.
  local dm_pid="" drv_name="" has_drv=0 _mw19_ca_cleaned=0
  local gpctl="/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl"
  cleanup_mw19_crossarch() {
    [ "$_mw19_ca_cleaned" = 1 ] && return 0
    _mw19_ca_cleaned=1
    trap - EXIT INT TERM
    unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
    [ -x "$gpctl" ] && "$gpctl" game-mode set auto >/dev/null 2>&1 || true
    # Restore HiDPI desktop & gamma BEFORE stopping driver service / wineserver.
    if [ -n "${dm_pid:-}" ] && kill -0 "$dm_pid" 2>/dev/null; then
      kill -TERM "$dm_pid" 2>/dev/null || true
      wait "$dm_pid" 2>/dev/null || true
    fi
    if [ -x "$dm_bin" ]; then
      if [ "${home:-}" = "$HOME/Library/Application Support/Siliconium" ] && [ "$dm_bin" = "$kit/tools/displaymode" ]; then
        pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || true
        local _ri
        for _ri in $(seq 1 25); do
          pgrep -qf '/tools/displaymode [0-9]' 2>/dev/null || break
          sleep 0.15
        done
      fi
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore-gamma 2>/dev/null || true
    fi
    if [ "$has_drv" = 1 ] && [ -n "$drv_name" ]; then
      WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
        "$wine_bin" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
      sleep 0.2
    fi
    mw19_stop_wineserver "$WINESERVER"
    mw19_profile_dirs "$mw19_ca_prefix" cleanup 2>/dev/null || true
    sil_iw8_clear_lock "$mw19_dir"
  }
  trap cleanup_mw19_crossarch EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  if [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" $target_res $$ >> "$home/logs/displaymode.log" 2>&1 &
    dm_pid=$!
    local _dm_i _dm_info
    for _dm_i in $(seq 1 30); do
      _dm_info=$(env -u DYLD_INSERT_LIBRARIES "$dm_bin" info 2>/dev/null || true)
      if printf '%s\n' "$_dm_info" | grep -q 'desktop_kind=1x' &&
         printf '%s\n' "$_dm_info" | grep -q "desktop_width=${cfg_w}"; then
        break
      fi
      sleep 0.1
    done
  fi

  # 7. Export SDL2 HIDAPI controller hints BEFORE wineserver/winebus.sys boots
  #    so DualShock 4, DualSense, Switch Pro/Joy-Con, 8BitDo, and Xbox controllers enumerate via XInput.
  export SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS="${SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS:-1}"
  if [ -z "${SDL_JOYSTICK_HIDAPI+x}" ]; then
    if /usr/bin/python3 -I -c 'import ctypes, sys; cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"); cg.CGPreflightListenEventAccess.restype = ctypes.c_bool; sys.exit(0 if cg.CGPreflightListenEventAccess() else 1)' 2>/dev/null; then
      [ -z "${SDL_JOYSTICK_HIDAPI_PS4+x}" ] && export SDL_JOYSTICK_HIDAPI_PS4=1
      [ -z "${SDL_JOYSTICK_HIDAPI_PS4_RUMBLE+x}" ] && export SDL_JOYSTICK_HIDAPI_PS4_RUMBLE=1
      [ -z "${SDL_JOYSTICK_HIDAPI_PS5+x}" ] && export SDL_JOYSTICK_HIDAPI_PS5=1
      [ -z "${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE+x}" ] && export SDL_JOYSTICK_HIDAPI_PS5_RUMBLE=1
      [ -z "${SDL_JOYSTICK_HIDAPI_SWITCH+x}" ] && export SDL_JOYSTICK_HIDAPI_SWITCH=1
    else
      export SDL_JOYSTICK_HIDAPI=0
    fi
  fi

  # Start persistent ARM64 wineserver (-p60 with no space) with the msync
  # mach_vm_map recovery shim so uninitialized stack hints never kill wineserver.
  mw19_stop_wineserver "$WINESERVER"
  mw19_start_ca_wineserver "$home/logs/mw19.log"
  local drv_path=""
  drv_path=$(mw19_find_file_ci "$mw19_dir" "brynhildr.sys" 2>/dev/null || true)
  [ -z "$drv_path" ] && drv_path=$(mw19_find_file_ci "$mw19_dir" "Randgrid.sys" 2>/dev/null || true)
  if [ -n "$drv_path" ] && [ -f "$drv_path" ]; then
    has_drv=1
    drv_name=$(mw19_detect_driver_name "$mw19_dir" "${drv_path##*/}")
    local win_drv="C:\\mw2019\\${drv_path##*/}"
    mw19_crossarch_service_ready "$wine_bin" "$drv_name" "$win_drv" ||
      die "Could not confirm the Modern Warfare game service is running under Wine ARM64. See logs/mw19.log. Choose Automatic (Rosetta 2) in Settings and launch again."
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
  local flush_frag_nan
  mw19_crossarch_metal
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
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${MW19_HUD:-0}}"
  [ -x "$gpctl" ] && "$gpctl" game-mode set on >/dev/null 2>&1 || true

  # Bind game-dir x86_64 MSVC CRT DLLs for ModernWarfare.exe/mods after wineboot/regedit/sc,
  # keeping vcruntime140_1, msvcp140_atomic_wait, and ucrtbase as Wine builtins.
  local crt_ov="C:\\mw2019\\vcruntime140,C:\\mw2019\\msvcp140,C:\\mw2019\\concrt140=n,b"
  export WINEDLLOVERRIDES="${WINEDLLOVERRIDES};${crt_ov}"

  local eff_maxfps="${STEAM_MW19_MAXFPS:-${MW19_MAX_FPS:-${MAXFPS:-}}}"
  if [ -n "$eff_maxfps" ] && [ "$eff_maxfps" != "0" ] && [ "$eff_maxfps" != "auto" ]; then
    export D3DM_MAX_FPS="$eff_maxfps"
  else
    unset D3DM_MAX_FPS
  fi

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
  local gptk4_ver mtl_ver=3
  gptk4_ver=$(mw19_gptk4_version)
  [ "$D3DM_MTL4" = 1 ] && mtl_ver=4
  printf '%s\n' "--- $(date) Call of Duty: Modern Warfare (2019) [Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 (${gptk4_ver}) + Metal ${mtl_ver}] dir=$mw19_dir res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p workers=${workers} vram=${vram_scale} driver=${drv_name:-none} metalfx=${D3DM_ENABLE_METALFX} mtl4=${D3DM_MTL4} bounds=${D3DM_BOUNDS_CHECK} sample_nan=${D3DM_SAMPLE_NAN_TO_ZERO} flush_inf=${D3DM_FLUSH_POS_INF_TO_NAN} fastir=${MW19_D3DM_FAST_IR:-${MW19_FAST_IR:-0}} fragnan=${flush_frag_nan} exe_ov=${D3DM_EXE_OVERRIDE} drawables=${WINE_METAL_MAX_DRAWABLES} cache=${DIRHELPER_USER_DIR_SUFFIX} args=${launch_args[*]:-}" >> "$mw19_log"
  printf 'session log: %s\n' "$session_log" >> "$mw19_log"

  step "Offline multiplayer: let shaders finish, then press X (Create Local Game) before opening Weapons."
  step "Launching Call of Duty: Modern Warfare (Native ARM64 CrossArchitecture + Apple GPTK 4 Metal ${mtl_ver})…"
  sil_iw8_watch_settings mw19 "$wine_bin" "$mw19_log"
  cd "$mw19_ca_prefix/drive_c/mw2019" || die "Could not enter Modern Warfare game folder."

  local rc=0 ca_nop_dylib="$kit/payload/mw19/libmw19-crossarch-arm64.dylib"
  local reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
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
  local mw19_attempt=1
  while :; do
    rc=0
    if [ -n "$mw19_dyld" ]; then
      SIL_IW8_CA_ABI="$ca_abi" SIL_REFLEX_EXE="ModernWarfare.exe" DYLD_INSERT_LIBRARIES="$mw19_dyld" \
        MW19_SKIP_TESS="${MW19_SKIP_TESS:-1}" \
        MW19_BINK_FIX="${MW19_BINK_FIX:-1}" \
        "$wine_bin" "C:\\mw2019\\${mw19_exe_name}" ${launch_args[@]+"${launch_args[@]}"} > "$session_log" 2>&1 || rc=$?
    else
      "$wine_bin" "C:\\mw2019\\${mw19_exe_name}" ${launch_args[@]+"${launch_args[@]}"} > "$session_log" 2>&1 || rc=$?
    fi
    if [ "$mw19_attempt" = 1 ] && [ "$rc" = 134 ] && mw19_pre_metal_ca_abort "$session_log"; then
      step "Modern Warfare hit a pre-Metal CrossArchitecture abort (exit 134). Retrying once…"
      printf 'pre-Metal CrossArchitecture abort (exit 134); retrying once\n' >> "$mw19_log"
      mw19_attempt=2
      sleep 1
      sil_iw8_clear_lock "$mw19_dir"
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
    die "Modern Warfare exited under Wine ARM64 (code 66). If discord_game_sdk.dll showed a warning, choose Automatic (Rosetta 2) in Settings and launch again. See logs/mw19/$(basename "$session_log")."
  fi
  die "Call of Duty: Modern Warfare exited unexpectedly (code $rc). See logs/mw19/$(basename "$session_log")."
}

mw19_launch() {
  mw19_check_platform

  local mw19_dir="${OWN_MW19_DIR:-}"
  [ -n "$mw19_dir" ] && [ -d "$mw19_dir" ] ||
    die "Choose your Call of Duty: Modern Warfare (2019) folder in Your Own Game Files first."
  local mw19_exe_path
  mw19_exe_path=$(mw19_find_file_ci "$mw19_dir" "ModernWarfare.exe" 2>/dev/null || true)
  [ -n "$mw19_exe_path" ] && [ -f "$mw19_exe_path" ] ||
    die "ModernWarfare.exe was not found in \"$mw19_dir\"."
  local mw19_exe_name=${mw19_exe_path##*/}

  if [ "$(mw19_resolve_engine)" = "crossarch" ]; then
    mw19_launch_crossarch "$mw19_dir" "$mw19_exe_name"
    return $?
  fi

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
  if [ ! -f "$mw19_prefix/system.reg" ] || [ ! -d "$mw19_prefix/drive_c/windows/system32" ]; then
    step "Preparing isolated Wine prefix for Call of Duty: Modern Warfare (one-time setup)"
    WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$WINELOADER" wineboot --init < /dev/null > "$home/logs/mw19-wineboot.log" 2>&1 ||
      die "Failed to initialize Modern Warfare Wine prefix (see logs/mw19-wineboot.log)."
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
  sil_native_registry "$reg_file" "$mw19_prefix/.sil-mw19-reg-sig" "mw19-wineboot.log"
  if [ "$(cat "$mw19_prefix/.sil-mw19-reg-sig" 2>/dev/null || true)" != "$pre_reg_sig" ]; then
    "$WINESERVER" -k 2>/dev/null || true
    "$WINESERVER" -w 2>/dev/null || true
  fi

  # 4-5. Hardware detection, display policy, and M1-M6+ preset + safety locks
  local mem_gb gpu_cores pcores chip_gen gpu_tier workers vram_scale tex_res shadow_res render_res aa_mode cfg_w cfg_h target_res dm_bin
  mw19_tune_prefix "$mw19_prefix" ".sil-mw19-hw-sig"

  # Clear stale Safe Mode crash markers so "Run in Safe Mode?" never blocks launch
  sil_iw8_clear_lock "$mw19_dir"

  # 6. Switch display to 1x target resolution BEFORE wineserver boots, with TRIPLE-REDUNDANT
  #    HiDPI + Game Mode auto-restore on normal quit, Cmd+Q, Stop, or crash.
  local dm_pid="" drv_name="" has_brynhildr=0 _mw19_ros_cleaned=0
  local gpctl="/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl"
  cleanup_mw19() {
    [ "$_mw19_ros_cleaned" = 1 ] && return 0
    _mw19_ros_cleaned=1
    trap - EXIT INT TERM
    unset DYLD_INSERT_LIBRARIES
    [ -x "$gpctl" ] && "$gpctl" game-mode set auto >/dev/null 2>&1 || true
    # Restore HiDPI desktop & gamma BEFORE stopping driver service / wineserver.
    if [ -n "${dm_pid:-}" ] && kill -0 "$dm_pid" 2>/dev/null; then
      kill -TERM "$dm_pid" 2>/dev/null || true
      wait "$dm_pid" 2>/dev/null || true
    fi
    if [ -x "$dm_bin" ]; then
      if [ "${home:-}" = "$HOME/Library/Application Support/Siliconium" ] && [ "$dm_bin" = "$kit/tools/displaymode" ]; then
        pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || true
        local _ri
        for _ri in $(seq 1 25); do
          pgrep -qf '/tools/displaymode [0-9]' 2>/dev/null || break
          sleep 0.15
        done
      fi
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore-gamma 2>/dev/null || true
    fi
    if [ "$has_brynhildr" = 1 ] && [ -n "$drv_name" ]; then
      WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe=d;dxdiag.exe=d;ci=n" \
        "$WINELOADER" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
      sleep 0.2
    fi
    "$WINESERVER" -k 2>/dev/null || true
    mw19_profile_dirs "$mw19_prefix" cleanup 2>/dev/null || true
    sil_iw8_clear_lock "$mw19_dir"
  }
  trap cleanup_mw19 EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  if [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" $target_res $$ >> "$home/logs/displaymode.log" 2>&1 &
    dm_pid=$!
    local _dm_i _dm_info
    for _dm_i in $(seq 1 30); do
      _dm_info=$(env -u DYLD_INSERT_LIBRARIES "$dm_bin" info 2>/dev/null || true)
      if printf '%s\n' "$_dm_info" | grep -q 'desktop_kind=1x' &&
         printf '%s\n' "$_dm_info" | grep -q "desktop_width=${cfg_w}"; then
        break
      fi
      sleep 0.1
    done
  fi

  # 7. Export SDL2 HIDAPI controller hints BEFORE wineserver/winebus.sys boots
  #    so DualShock 4, DualSense, Switch Pro/Joy-Con, 8BitDo, and Xbox controllers enumerate via XInput.
  export SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS="${SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS:-1}"
  if [ -z "${SDL_JOYSTICK_HIDAPI+x}" ]; then
    if /usr/bin/python3 -I -c 'import ctypes, sys; cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"); cg.CGPreflightListenEventAccess.restype = ctypes.c_bool; sys.exit(0 if cg.CGPreflightListenEventAccess() else 1)' 2>/dev/null; then
      [ -z "${SDL_JOYSTICK_HIDAPI_PS4+x}" ] && export SDL_JOYSTICK_HIDAPI_PS4=1
      [ -z "${SDL_JOYSTICK_HIDAPI_PS4_RUMBLE+x}" ] && export SDL_JOYSTICK_HIDAPI_PS4_RUMBLE=1
      [ -z "${SDL_JOYSTICK_HIDAPI_PS5+x}" ] && export SDL_JOYSTICK_HIDAPI_PS5=1
      [ -z "${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE+x}" ] && export SDL_JOYSTICK_HIDAPI_PS5_RUMBLE=1
      [ -z "${SDL_JOYSTICK_HIDAPI_SWITCH+x}" ] && export SDL_JOYSTICK_HIDAPI_SWITCH=1
    else
      export SDL_JOYSTICK_HIDAPI=0
    fi
  fi
  [ "${SDL_STICKS:-1}" != 0 ] && export SIL_BATCH_SDL_STICKS=1

  # Start persistent wineserver (-p60 with no space) and (if present) Ricochet driver
  "$WINESERVER" -p60 2>/dev/null || true
  local bryn_path=""
  bryn_path=$(mw19_find_file_ci "$mw19_dir" "brynhildr.sys" 2>/dev/null || true)
  [ -z "$bryn_path" ] && bryn_path=$(mw19_find_file_ci "$mw19_dir" "Randgrid.sys" 2>/dev/null || true)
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
      sleep 1
    fi
  fi

  # 8. Export Apple GPTK 4 (Metal 4 on macOS 27+, Metal 3 on macOS 15-26 + MetalFX Temporal)
  #    + verified LLVM/AIR compiler optimizations + isolated Metal shader cache + Game Mode.
  local mtl4_default="0"
  [ "$(mw19_macos_major)" -ge 27 ] && mtl4_default="1"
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
  export MW19_BINK_FIX="${MW19_BINK_FIX:-1}"
  export MW19_SKIP_TESS="${MW19_SKIP_TESS:-1}"
  [ -x "$gpctl" ] && "$gpctl" game-mode set on >/dev/null 2>&1 || true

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

  local eff_maxfps="${STEAM_MW19_MAXFPS:-${MW19_MAX_FPS:-${MAXFPS:-}}}"
  if [ -n "$eff_maxfps" ] && [ "$eff_maxfps" != "0" ] && [ "$eff_maxfps" != "auto" ]; then
    export D3DM_MAX_FPS="$eff_maxfps"
  else
    unset D3DM_MAX_FPS
  fi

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
  printf '%s\n' "--- $(date) Call of Duty: Modern Warfare (2019) [Native Rosetta 2 + Wine 11.0 + Apple GPTK 4 (${gptk4_ver}) + Metal ${mtl_ver}] dir=$mw19_dir res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p workers=${workers} vram=${vram_scale} driver=${drv_name:-none} metalfx=${D3DM_ENABLE_METALFX} mtl4=${D3DM_MTL4} bounds=${D3DM_BOUNDS_CHECK} sample_nan=${D3DM_SAMPLE_NAN_TO_ZERO} flush_inf=${D3DM_FLUSH_POS_INF_TO_NAN} binkfix=${MW19_BINK_FIX} fastir=${MW19_D3DM_FAST_IR:-${MW19_FAST_IR:-0}} fragnan=${MW19_FLUSH_FRAG_NAN:-1} cache=${DIRHELPER_USER_DIR_SUFFIX} args=${launch_args[*]:-}" >> "$mw19_log"
  printf 'session log: %s\n' "$session_log" >> "$mw19_log"
  mw19_warn_gptk4_compat "$gptk4_ver" "$mw19_log" 0 ""

  step "Offline multiplayer: let shaders finish, then press X (Create Local Game) before opening Weapons."
  step "Launching Call of Duty: Modern Warfare (Native Rosetta 2 + Apple GPTK 4 Metal ${mtl_ver})…"
  sil_iw8_watch_settings mw19 "$WINELOADER" "$mw19_log"
  cd "$mw19_prefix/drive_c/mw2019" || die "Could not enter Modern Warfare game folder."

  local rc=0 hot_nop=0 reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-x86_64.dylib" mw19_dyld=""
  if [ -f "$mw19_nop_dylib" ]; then
    # The runtime also checks the offline 1.67 PE metadata and each NOP.
    if [ "$drv_name" = atvi-brynhildr_steam_iw8 ] && [ "${MW19_HOT_NOP:-1}" = 1 ]; then
      hot_nop=1
    fi
    mw19_dyld="$mw19_nop_dylib"
  fi
  if [ "${MW19_REFLEX_SLEEP:-1}" != 0 ] && [ "${SIL_REFLEX_SLEEP:-1}" != 0 ] && [ -f "$reflex_dylib" ]; then
    mw19_dyld="${mw19_dyld:+${mw19_dyld}:}$reflex_dylib"
  fi
  if [ -n "$mw19_dyld" ]; then
    MW19_HOT_NOP="$hot_nop" SIL_REFLEX_EXE="ModernWarfare.exe" DYLD_INSERT_LIBRARIES="$mw19_dyld" \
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
launch) mw19_launch ;;
stop)   mw19_stop ;;
reset)
  mw19_stop
  exec /bin/bash "$kit/uninstall.sh" mw19
  ;;
*)
  die "usage: mw19.sh launch | stop | reset"
  ;;
esac
