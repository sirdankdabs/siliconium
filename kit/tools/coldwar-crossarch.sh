# Cold War uses the same verified ARM64 Wine base and overlay as MW2019.
# Only read shared downloads. All updates, setup and recovery are title-local.
coldwar_macos_version() {
  if [ "${COLDWAR_OS_VERSION+x}" = x ]; then
    printf '%s\n' "$COLDWAR_OS_VERSION"
  else
    SYSTEM_VERSION_COMPAT=0 sw_vers -productVersion 2>/dev/null || echo "15.0"
  fi
}

coldwar_macos_is_27_3_plus() {
  local v=${1:-} re='^([0-9]+)\.([0-9]+)'
  [ -n "$v" ] || v=$(coldwar_macos_version)
  v=${v#v}
  if [[ "$v" =~ $re ]]; then
    local maj=$((10#${BASH_REMATCH[1]})) min=$((10#${BASH_REMATCH[2]}))
    [ "$maj" -gt 27 ] || { [ "$maj" -eq 27 ] && [ "$min" -ge 3 ]; }
    return $?
  fi
  return 1
}

coldwar_os_build() {
  local raw="" clean=""
  if [ "${COLDWAR_OS_BUILD+x}" = x ]; then
    raw="$COLDWAR_OS_BUILD"
  elif type sysctl >/dev/null 2>&1; then
    raw=$(sysctl -n kern.osversion 2>/dev/null || true)
  elif [ -x /usr/sbin/sysctl ]; then
    raw=$(/usr/sbin/sysctl -n kern.osversion 2>/dev/null || true)
  fi
  clean=$(printf '%s' "$raw" | LC_ALL=C tr -cd 'A-Za-z0-9')
  if [ -n "$clean" ]; then
    printf '%s\n' "$clean"
  fi
  return 0
}

coldwar_gptk4_bin() {
  local gdir="${1:-${gptk:-${home:-}/cache/gptk4}}"
  local fw="$gdir/D3DMetal.framework"
  if [ -f "$fw/Versions/A/D3DMetal" ]; then
    printf '%s\n' "$fw/Versions/A/D3DMetal"
  elif [ -f "$fw/D3DMetal" ]; then
    printf '%s\n' "$fw/D3DMetal"
  fi
}

coldwar_gptk4_ca_bin() {
  local gdir="${1:-${gptk:-${home:-}/cache/gptk4}}"
  local fw="$gdir/CrossArchitecture.framework"
  if [ -s "$fw/Versions/A/CrossArchitecture" ]; then
    printf '%s\n' "$fw/Versions/A/CrossArchitecture"
  elif [ -s "$fw/CrossArchitecture" ]; then
    printf '%s\n' "$fw/CrossArchitecture"
  fi
}

coldwar_has_metalfx_dll() {
  local gdir="${1:-${gptk:-${home:-}/cache/gptk4}}"
  [ -s "$gdir/wine/aarch64-windows/nvngx-on-metalfx.dll" ]
}

coldwar_gptk4_version() {
  local gdir="${1:-${gptk:-${home:-}/cache/gptk4}}"
  local bin=""
  if [ -f "$gdir/VERSION" ]; then
    tr -d '\r\n' < "$gdir/VERSION"
    printf '\n'
    return 0
  fi
  bin=$(coldwar_gptk4_bin "$gdir")
  [ -n "$bin" ] || return 0
  /usr/bin/strings "$bin" 2>/dev/null | awk '/PROJECT:D3DMetal-/ && !found { sub(/.*PROJECT:/, ""); print; found=1 }'
}

coldwar_gptk4_is_older_than_4_0b4() {
  local v=${1:-} re='^([0-9]+)\.([0-9]+)(\.([0-9]+))?(([ab]|rc)([0-9]+))?($|[^0-9])'
  v=${v#D3DMetal-}
  local maj min patch=0 tag="" pre=0
  if [[ "$v" =~ $re ]]; then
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
      rc|"") return 1 ;;
    esac
  fi
  return 1
}

coldwar_gptk4_is_newer_than_4_0b4() {
  local v=${1:-} re='^([0-9]+)\.([0-9]+)(\.([0-9]+))?(([ab]|rc)([0-9]+))?($|[^0-9])'
  v=${v#D3DMetal-}
  local maj min patch=0 tag="" pre=0
  if [[ "$v" =~ $re ]]; then
    maj=$((10#${BASH_REMATCH[1]}))
    min=$((10#${BASH_REMATCH[2]}))
    [ -n "${BASH_REMATCH[4]:-}" ] && patch=$((10#${BASH_REMATCH[4]}))
    tag="${BASH_REMATCH[6]:-}"
    [ -n "${BASH_REMATCH[7]:-}" ] && pre=$((10#${BASH_REMATCH[7]}))
    [ "$maj" -gt 4 ] && return 0
    [ "$maj" -lt 4 ] && return 1
    [ "$min" -gt 0 ] && return 0
    [ "$patch" -gt 0 ] && return 0
    case "$tag" in
      a) return 1 ;;
      b) [ "$pre" -gt 4 ] && return 0 || return 1 ;;
      rc|"") return 0 ;;
    esac
  fi
  return 1
}

coldwar_warn_gptk4_compat() {   # <gptk4_ver> <ca_abi> [log_file] [os_ver] [use_ca_nop]
  local ver=${1:-} abi=${2:-} logf=${3:-} os_ver=${4:-} use_nop=${5:-1}
  local warned=1
  [ -n "$os_ver" ] || os_ver=$(coldwar_macos_version)
  if coldwar_macos_is_27_3_plus "$os_ver" && coldwar_gptk4_is_older_than_4_0b4 "$ver"; then
    echo "==> Warning: Imported Apple GPTK 4 (${ver}) is older than 4.0b4 on macOS ${os_ver}. Re-import GPTK 4.0b4+ to avoid macOS 27.3+ Metal 4 and CrossArchitecture crashes."
    if [ -n "$logf" ] && [ ! -L "$logf" ]; then
      printf '%s WARNING: imported Apple GPTK 4 (%s) is older than 4.0b4 on macOS %s; re-import GPTK 4.0b4+.\n' \
        "$(date +%FT%T)" "$ver" "$os_ver" >> "$logf" 2>/dev/null || true
    fi
    warned=0
  fi
  if [ "$use_nop" = "1" ] && { [ -z "$abi" ] || [ "$abi" = "standard" ]; } && coldwar_gptk4_is_newer_than_4_0b4 "$ver"; then
    echo "==> Warning: Apple GPTK 4 (${ver}) did not match coldwar-crossarch-abi.sh (pinned to 4.0b4); falling back to standard ABI (private CrossArchitecture translator hooks disabled)."
    if [ -n "$logf" ] && [ ! -L "$logf" ]; then
      printf '%s WARNING: coldwar-crossarch-abi.sh fell back to standard ABI on newer GPTK 4 (%s); private CrossArchitecture translator hooks are disabled until hashes are updated.\n' \
        "$(date +%FT%T)" "$ver" >> "$logf" 2>/dev/null || true
    fi
    warned=0
  fi
  return "$warned"
}

coldwar_check_kit() {
  [[ ${os%%.*} =~ ^[0-9]+$ ]] && [ "${os%%.*}" -ge 27 ] ||
    die "Cold War needs macOS 27 or newer for Wine ARM64."
  [ -n "$(coldwar_gptk4_bin "$gptk")" ] ||
    die "Import Apple GPTK 4 with CrossArchitecture in Cold War settings."
  [ -n "$(coldwar_gptk4_ca_bin "$gptk")" ] && [ -s "$gptk/external/libd3dshared.dylib" ] &&
    [ -s "$gptk/wine/aarch64-unix/libcrossarchitecture.so" ] &&
    [ -s "$gptk/wine/aarch64-windows/libcrossarchitecture.dll" ] &&
    [ -s "$gptk/wine/aarch64-windows/dxgi.dll" ] &&
    [ -s "$gptk/wine/aarch64-windows/d3d12core.dll" ] &&
    [ -s "$gptk/wine/aarch64-windows/d3d12.dll" ] && [ -s "$overlay" ] ||
    die "Import Apple GPTK 4 with CrossArchitecture in Cold War settings."
}

coldwar_graphics() {
  # Mirror MW2019's ARM64 defaults without reading or saving its preferences.
  local drawables=2 cores fast_ir=0 cpu_brand="" gen="" nan_def=0 os_build="" suffix
  local gdir="${gptk:-${home:-}/cache/gptk4}"
  coldwar_metalfx_degraded=0
  cpu_brand=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || true)
  if [ "$cpu_brand" = "Apple M1 Pro" ] &&
     [ "$(sysctl -n hw.memsize 2>/dev/null || true)" = 17179869184 ] &&
     [ "$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || true)" = 8 ]; then
    cores=$(ioreg -rd1 -c AGXAccelerator 2>/dev/null |
      awk -F= '/"gpu-core-count"/ && !found {gsub(/[^0-9]/,"",$2); print $2; found=1}' || true)
    [ "${cores:-16}" != 16 ] || drawables=3
  fi
  case "${COLDWAR_CA_DRAWABLES:-}" in 2|3) drawables=$COLDWAR_CA_DRAWABLES ;; esac
  export WINE_METAL_MAX_DRAWABLES="$drawables"
  # Default to D3DMetal 4 (macOS 27+, matching MW4 & BO7): fixes the Metal 3
  # 512px Die Maschine terrain corruption box, lowers memory & shader cache size,
  # and pairs cleanly with MetalFX Temporal (DLSS). Opt back into Metal 3 with
  # COLDWAR_D3DM_MTL4=0.
  export D3DM_MTL4=1 D3DM_SUPPORT_DXR=0 D3DM_ENABLE_METALFX=1 D3DM_NVNGX_PATH='C:\windows\system32'
  if [ "${COLDWAR_D3DM_MTL4:-}" = 0 ]; then export D3DM_MTL4=0; fi
  if [ "${COLDWAR_METALFX:-}" = 0 ]; then export D3DM_ENABLE_METALFX=0; fi
  if [ "$D3DM_ENABLE_METALFX" = 1 ] && [ -d "$gdir/wine/aarch64-windows" ] && ! coldwar_has_metalfx_dll "$gdir"; then
    export D3DM_ENABLE_METALFX=0
    coldwar_metalfx_degraded=1
    echo "==> Warning: Apple GPTK 4 is missing nvngx-on-metalfx.dll; disabling MetalFX (DLSS) for this session."
  fi
  gen=$(printf '%s\n' "$cpu_brand" | sed -nE 's/.*Apple M([0-9]+).*/\1/p')
  case "$gen" in ''|*[!0-9]*) gen="${chip_gen:-1}" ;; esac
  case "$gen" in ''|*[!0-9]*) gen=1 ;; esac
  if [ "$gen" -ge 2 ]; then nan_def=1; else nan_def=0; fi
  if [ "${COLDWAR_D3DM_FAST_IR:-0}" = 1 ]; then fast_ir=1; fi
  if [ "$fast_ir" = 1 ]; then
    export D3DM_BOUNDS_CHECK="${COLDWAR_D3DM_BOUNDS_CHECK:-0}"
    export D3DM_SAMPLE_NAN_TO_ZERO="${COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO:-0}"
    export D3DM_FLUSH_POS_INF_TO_NAN="${COLDWAR_D3DM_FLUSH_POS_INF_TO_NAN:-0}"
    export D3DM_POSITION_INVARIANCE="${COLDWAR_D3DM_POSITION_INVARIANCE:-0}"
  else
    # Balanced fast + visually clean D3DMetal 4 IR for Cold War (matching MW4/BO6/BO7):
    # - Keep bounds checking ON for Metal heap safety (>5 GB allocations).
    # - Enable per-sample NaN/Inf guards on Apple M2+ (Apple8+, matching D3DMCompiler's
    #   0x3f0 threshold) while keeping M1 at 0 for lower AGX variant footprint.
    # - Use D3DMetal's built-in gotg.exe profile for low-cost fragment-output
    #   NaN-to-zero flushing.
    export D3DM_BOUNDS_CHECK="${COLDWAR_D3DM_BOUNDS_CHECK:-1}"
    export D3DM_SAMPLE_NAN_TO_ZERO="${COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO:-$nan_def}"
    export D3DM_FLUSH_POS_INF_TO_NAN="${COLDWAR_D3DM_FLUSH_POS_INF_TO_NAN:-$nan_def}"
    export D3DM_POSITION_INVARIANCE="${COLDWAR_D3DM_POSITION_INVARIANCE:-0}"
  fi
  if [ -n "${COLDWAR_D3DM_EXE_OVERRIDE:-}" ]; then
    export D3DM_EXE_OVERRIDE="$COLDWAR_D3DM_EXE_OVERRIDE"
  elif [ "${COLDWAR_FLUSH_FRAG_NAN:-1}" != 0 ]; then
    export D3DM_EXE_OVERRIDE="gotg.exe"
  else
    export D3DM_EXE_OVERRIDE="ColdWar-Siliconium-CA"
  fi
  if [ "${COLDWAR_AIR_DISCARD_NORETURN:-0}" != 0 ]; then export AIR_DISCARD_FRAGMENT_NORETURN="$COLDWAR_AIR_DISCARD_NORETURN"; else unset AIR_DISCARD_FRAGMENT_NORETURN; fi
  if [ "${COLDWAR_METALFE_REASSOCIATE:-0}" != 0 ]; then export METALFE_EARLY_REASSOCIATE="$COLDWAR_METALFE_REASSOCIATE"; else unset METALFE_EARLY_REASSOCIATE; fi
  if [ "${COLDWAR_AGX3_HOIST:-0}" != 0 ]; then export LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF="$COLDWAR_AGX3_HOIST"; else unset LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF; fi
  export MVK_CONFIG_LOG_LEVEL="${MVK_CONFIG_LOG_LEVEL:-0}"
  suffix="io.siliconium.coldwar.crossarch.mtl${D3DM_MTL4}"
  if [ "$fast_ir" = 1 ]; then suffix="${suffix}.fast"
  elif [ "${D3DM_BOUNDS_CHECK:-1}" = 0 ]; then suffix="${suffix}.bc0"; fi
  if [ "${D3DM_SAMPLE_NAN_TO_ZERO:-0}" != 0 ] || [ "${D3DM_FLUSH_POS_INF_TO_NAN:-0}" != 0 ]; then
    suffix="${suffix}.nan1"
  fi
  if [ "${D3DM_POSITION_INVARIANCE:-0}" != 0 ]; then
    suffix="${suffix}.pi1"
  fi
  if [ "${D3DM_EXE_OVERRIDE:-gotg.exe}" != "gotg.exe" ]; then
    suffix="${suffix}.ov1"
  fi
  if [ "${COLDWAR_SKIP_TESS:-0}" = 1 ]; then
    suffix="${suffix}.nt1"
  fi
  if [ -n "${AIR_DISCARD_FRAGMENT_NORETURN:-}${METALFE_EARLY_REASSOCIATE:-}${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-}" ]; then
    suffix="${suffix}.opt1"
  fi
  os_build=$(coldwar_os_build)
  if [ -n "$os_build" ]; then
    suffix="${suffix}.os${os_build}"
  fi
  export DIRHELPER_USER_DIR_SUFFIX="$suffix"
}

coldwar_controllers() {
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
}

coldwar_engine_sig() {
  local digest="${1:-8e927ee9cb8aa65085f4e354042c2a52ac076a5380bafd7977c8e4ba314721c0}"
  local gdir="${gptk:-${home:-}/cache/gptk4}"
  local ov="${overlay:-${kit:-}/payload/bo7/crossarch-overlay.tar.xz}"
  local ca_bin="" f sig_files=()
  type sil_digest_files >/dev/null 2>&1 || . "$kit/tools/digest.sh"
  ca_bin=$(coldwar_gptk4_ca_bin "$gdir")
  sig_files=("$ov" "$gdir/external/libd3dshared.dylib")
  [ -n "$ca_bin" ] && sig_files+=("$ca_bin")
  for f in "$gdir/wine/aarch64-unix/"*.so; do
    [ -f "$f" ] || continue
    case "${f##*/}" in
      d3d10.so|d3d11.so|d3d12.so|d3d12core.so|dxgi.so|nvapi64.so|nvngx-on-metalfx.so|nvngx.so|_nvngx.so) continue ;;
    esac
    sig_files+=("$f")
  done
  for f in "$gdir/wine/aarch64-windows/"*.dll; do
    [ -f "$f" ] || continue
    sig_files+=("$f")
  done
  {
    printf 'coldwar-arm64-v2\n%s\n' "$digest"
    cat "$gdir/VERSION" 2>/dev/null || true
    sil_digest_files "${sig_files[@]}"
  } | /usr/bin/openssl dgst -sha256 -r | awk '{print $1}'
}

coldwar_prepare_engine() (
  set -euo pipefail
  local version=wine-macfixes-11.23-build7-macos-arm64
  local digest=8e927ee9cb8aa65085f4e354042c2a52ac076a5380bafd7977c8e4ba314721c0
  local archive="$version.tar.xz" stage="" top unix windows name f signature extra_ok=1
  local source="$home/cache/bo7-crossarch-downloads/$archive"
  local url="https://github.com/callumgare/wine-mac-builds/releases/download/$version/$archive"
  . "$kit/tools/engine-swap.sh"
  sil_recover_engine "$engine"
  signature=$(coldwar_engine_sig "$digest")
  [[ $signature =~ ^[0-9a-f]{64}$ ]] || die "Cannot verify the Cold War runtime."
  if [ -d "$engine/lib/wine/aarch64-unix" ] && [ -d "$engine/lib/wine/aarch64-windows" ]; then
    for f in "$gptk/wine/aarch64-unix/"*.so; do
      [ -f "$f" ] || continue
      name=${f##*/}
      case "$name" in
        d3d10.so|d3d11.so|d3d12.so|d3d12core.so|dxgi.so|nvapi64.so|nvngx-on-metalfx.so|nvngx.so|_nvngx.so) continue ;;
      esac
      cmp -s "$engine/lib/wine/aarch64-unix/$name" "$f" || { extra_ok=0; break; }
    done
    if [ "$extra_ok" = 1 ]; then
      for name in nvapi64.dll nvngx-on-metalfx.dll; do
        if [ -f "$gptk/wine/aarch64-windows/$name" ]; then
          cmp -s "$engine/lib/wine/aarch64-windows/$name" "$gptk/wine/aarch64-windows/$name" || { extra_ok=0; break; }
        fi
      done
    fi
  else
    extra_ok=0
  fi
  if [ "$(cat "$engine/.sil-coldwar-arm64" 2>/dev/null || true)" = "$signature" ] &&
     [ "$extra_ok" = 1 ] &&
     [ -x "$engine/bin/wine" ] && [ -x "$engine/bin/wineserver" ] &&
     [ -d "$engine/lib/wine/aarch64-unix/wine.app" ] &&
     [ -f "$engine/lib/wine/aarch64-unix/d3d12.so" ] &&
     [ "$engine/lib/external/CrossArchitecture.framework" -ef "$gptk/CrossArchitecture.framework" ] &&
     [ "$engine/lib/external/D3DMetal.framework" -ef "$gptk/D3DMetal.framework" ] &&
     [ "$engine/lib/wine/aarch64-unix/d3d12.so" -ef "$gptk/external/libd3dshared.dylib" ] &&
     cmp -s "$engine/lib/wine/aarch64-windows/d3d12core.dll" "$gptk/wine/aarch64-windows/d3d12core.dll" &&
     cmp -s "$engine/lib/wine/aarch64-windows/dxgi.dll" "$gptk/wine/aarch64-windows/dxgi.dll" &&
     cmp -s "$engine/lib/wine/aarch64-unix/libcrossarchitecture.so" "$gptk/wine/aarch64-unix/libcrossarchitecture.so" &&
     cmp -s "$engine/lib/wine/aarch64-windows/libcrossarchitecture.dll" "$gptk/wine/aarch64-windows/libcrossarchitecture.dll" &&
     cmp -s "$engine/lib/wine/aarch64-windows/d3d12.dll" "$gptk/wine/aarch64-windows/d3d12.dll"; then
    return 0
  fi
  stage=$(mktemp -d "$engine.tmp.XXXXXX")
  trap 'if [[ -n $stage && $stage == "$engine".tmp.?????? ]]; then /bin/rm -rf "$stage"; fi' EXIT
  if [ ! -f "$source" ] || [ "$(sil_digest_file "$source")" != "$digest" ]; then
    source="$cache/$archive"
    if [ ! -f "$source" ] || [ "$(sil_digest_file "$source")" != "$digest" ]; then
      . "$kit/tools/dl-progress.sh"
      sil_curl_progress "Downloading Wine ARM64 for Cold War" 172 "$stage/package" \
        --proto '=https' -fsSL --retry 3 "$url" || die "Cannot download Wine ARM64."
      [ "$(sil_digest_file "$stage/package")" = "$digest" ] || die "Wine ARM64 did not pass SHA-256 verification."
      mv "$stage/package" "$source"
    fi
  fi
  echo "==> Preparing Wine ARM64 and Apple GPTK 4 for Cold War"
  /usr/bin/tar -xJf "$source" -C "$stage"
  top=$(find "$stage" -mindepth 1 -maxdepth 1 -type d -print -quit)
  [ -n "$top" ] && [ -d "$top/lib/wine/aarch64-unix/wine.app" ] || die "Invalid Wine ARM64 package."
  unix="$top/lib/wine/aarch64-unix"
  windows="$top/lib/wine/aarch64-windows"
  cp "$unix/winebus.so" "$stage/winebus.stock"
  /bin/bash "$kit/tools/crossarch-overlay.sh" "$overlay" "$top"
  if ! /usr/bin/strings "$unix/winebus.so" | grep -F SDL_Init >/dev/null; then
    mv "$stage/winebus.stock" "$unix/winebus.so"
  fi
  mkdir -p "$top/lib/external"
  for name in CrossArchitecture.framework D3DMetal.framework; do
    ln -sfn "$gptk/$name" "$top/lib/external/$name"
  done
  ln -sfn "$gptk/external/libd3dshared.dylib" "$top/lib/external/libd3dshared.dylib"
  for f in "$gptk/wine/aarch64-unix/"*.so; do
    [ -f "$f" ] || continue
    name=${f##*/}
    case "$name" in
      d3d10.so|d3d11.so|d3d12.so|d3d12core.so|dxgi.so|nvapi64.so|nvngx-on-metalfx.so|nvngx.so|_nvngx.so) continue ;;
    esac
    rm -f "$unix/$name"
    cp -f "$f" "$unix/$name"
  done
  for name in d3d10 d3d11 d3d12 d3d12core dxgi nvapi64 nvngx-on-metalfx; do
    ln -sfn ../../external/libd3dshared.dylib "$unix/$name.so"
  done
  for f in "$gptk/wine/aarch64-windows/"*.dll; do
    [ -f "$f" ] || continue
    cp -f "$f" "$windows/${f##*/}"
  done
  if [ -s "$windows/nvngx-on-metalfx.dll" ]; then
    for name in nvngx _nvngx; do
      ln -sfn nvngx-on-metalfx.so "$unix/$name.so"
      cp "$windows/nvngx-on-metalfx.dll" "$windows/$name.dll"
    done
  fi
  [ -x "$top/bin/wineserver" ] && [ -s "$unix/d3d12.so" ] || die "Incomplete Cold War ARM64 runtime."
  printf '%s\n' "$signature" > "$top/.sil-coldwar-arm64"
  sil_replace_engine "$engine" "$top" .sil-coldwar-arm64 bin/wine
)

coldwar_server() {
  # Same Wine 12 msync recovery as MW19/MW4. Only the private wineserver
  # receives the recovery library. It is never inherited by game or manager.
  local recovery="$kit/payload/mw4/libmw4-msync-vmmap.dylib"
  [ -f "$recovery" ] || die "Missing ARM64 server support. Reinstall Siliconium."
  local rc=0
  DYLD_INSERT_LIBRARIES="$recovery" "$WINESERVER" -p5 </dev/null >>"$log" 2>&1 || rc=$?
  # The per-prefix server already running for T9 returns 2.
  case "$rc" in 0|2) cw_server_started=1 ;; *) die "Could not start Cold War's Wine server." ;; esac
}

coldwar_stop_wineserver() {
  local ws=${1:-"${WINESERVER:-}"} wait_pid="" i=0 max_ticks="${COLDWAR_WS_STOP_TICKS:-25}"
  [ -n "$ws" ] && [ -x "$ws" ] || return 0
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
}

coldwar_documents() {
  local user docs source dest
  for user in "$WINEPREFIX/drive_c/users/"*; do
    [ -d "$user" ] && [ ! -L "$user" ] || continue
    case "${user##*/}" in Public|Default|"All Users"|"Default User") continue ;; esac
    docs="$user/Documents"
    # Wine may create an empty folder or a link to the Mac Documents folder.
    # On migration only, seed an absent profile with the old configuration.
    if [ -L "$docs" ]; then
      [ "$docs" -ef "$HOME/Documents" ] || die "Cold War Documents points at another profile. Check the private prefix."
      unlink "$docs"
    fi
    mkdir -p "$docs"
    source="$HOME/Documents/Call Of Duty Black Ops Cold War/player/config.ini"
    dest="$docs/Call Of Duty Black Ops Cold War"
    if [ ! -L "$home/prefix-coldwar-native" ] && [ -f "$home/prefix-coldwar-native/system.reg" ] &&
       [ ! -L "$HOME/Documents/Call Of Duty Black Ops Cold War" ] && [ ! -L "${source%/*}" ] && [ ! -e "$dest" ] &&
       [ ! -L "$dest" ] && [ -s "$source" ] && [ -f "$source" ] && [ ! -L "$source" ]; then
      mkdir "$dest"
      mkdir "$dest/player"
      cp -n "$source" "$dest/player/config.ini" || echo "==> Cold War will create a new local configuration."
    fi
  done
}

coldwar_prefix() {
  local drive="$WINEPREFIX/drive_c" sys="$WINEPREFIX/drive_c/windows/system32"
  local windows="$engine/lib/wine/aarch64-windows" f name sig reg stamp prefix_fresh=0
  . "$kit/tools/mw19-wine-context.sh"
  [ -f "$kit/tools/crossarch-prefix.sh" ] && . "$kit/tools/crossarch-prefix.sh"
  sil_mw19_prefix_dirs "$WINEPREFIX" && [ ! -L "$drive/users" ] || die "Invalid Cold War prefix."
  mkdir -p "$WINEPREFIX"
  if [ ! -s "$WINEPREFIX/system.reg" ] || [ ! -d "$sys" ]; then
    prefix_fresh=1
    echo "==> Preparing a private Wine ARM64 prefix"
    # Never pre-start wineserver -p* ahead of wineboot --init on an empty prefix:
    # doing so causes services.exe to fail with ERROR_DIRECTORY (267) and drop
    # PlugPlay/winebus/winehid. Use WINEMSYNC=0 WINEESYNC=0 + wineserver -w.
    coldwar_stop_wineserver "$WINESERVER"
    WINEMSYNC=0 WINEESYNC=0 WINEDEBUG=-all,err+all WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$wine" wineboot --init </dev/null >>"$log" 2>&1 || die "Cold War Wine setup failed. See logs/coldwar/latest.log."
    "$WINESERVER" -w </dev/null >>"$log" 2>&1 || true
  fi
  sil_mw19_prefix_dirs "$WINEPREFIX" && [ ! -L "$drive/users" ] || die "Unsafe Cold War prefix layout."
  coldwar_documents
  for name in bcrypt.dll ntdll.dll kernelbase.dll kernel32.dll win32u.dll winemac.drv \
      winedevice-ec.exe winedevice.exe services.exe ntoskrnl.exe nvngx.dll _nvngx.dll; do
    [ -f "$windows/$name" ] || continue
    sil_mw19_sync_module "$windows/$name" "$sys/$name" || die "Cannot update Cold War's $name."
  done
  [ ! -L "$sys/drivers" ] && { [ ! -e "$sys/drivers" ] || [ -d "$sys/drivers" ]; } || die "Unsafe Cold War prefix layout."
  mkdir -p "$sys/drivers"
  for name in winebus.sys winehid.sys hidclass.sys hidparse.sys; do
    [ -f "$windows/$name" ] || continue
    sil_mw19_sync_module "$windows/$name" "$sys/drivers/$name" || die "Cannot update Cold War's drivers/$name."
  done
  for f in "$gptk/wine/aarch64-windows/"*.dll; do
    name=${f##*/}
    [ "$name" != nvngx-on-metalfx.dll ] || continue
    sil_mw19_sync_module "$f" "$sys/$name" || die "Cannot update Cold War's $name."
  done
  stamp="$WINEPREFIX/.sil-coldwar-ca-reg"
  if [ "$prefix_fresh" = 0 ] && declare -F sil_ca_prefix_needs_service_repair >/dev/null 2>&1 &&
     sil_ca_prefix_needs_service_repair "$WINEPREFIX"; then
    echo "==> Repairing Cold War Wine controller services (keeps saves and settings)"
    sil_ca_repair_prefix_services "$WINEPREFIX" "$wine" "$WINESERVER" "$log" "$stamp" ||
      die "Could not repair Cold War Wine controller services. See logs/coldwar/latest.log."
  fi
  reg="$drive/coldwar-arm64.reg"
  sig=$(sil_digest_files "$kit/tools/coldwar-arm64.reg" "$engine/lib/wine/aarch64-unix/ntdll.so")
  if [ "$(cat "$stamp" 2>/dev/null || true)" != "$sig" ] ||
     ! grep -Fq '@="libcrossarchitecture.dll"' "$WINEPREFIX/system.reg"; then
    [ ! -L "$stamp" ] && [ ! -L "$reg" ] || die "Invalid registry setup paths."
    sil_mw19_sync_module "$kit/tools/coldwar-arm64.reg" "$reg"
    coldwar_server
    WINEDEBUG=-all,err+all "$wine" regedit 'C:\coldwar-arm64.reg' </dev/null >>"$log" 2>&1 ||
      die "Could not register Apple CrossArchitecture. See logs/coldwar/latest.log."
    WINEDEBUG=-all "$wine" reg query 'HKLM\Software\Microsoft\Wow64\amd64' /ve 2>>"$log" |
      tr -d '\r' | grep -iE 'REG_SZ[[:space:]]+libcrossarchitecture[.]dll$' >/dev/null ||
      die "Could not verify the Wine ARM64 translator."
    printf '%s\n' "$sig" > "$stamp"
    unlink "$reg"
    # Restart wineserver after importing coldwar-arm64.reg so winedevice.exe/winebus.sys
    # reloads updated controller registry keys (DisableHidraw/SDL/Hidraw=0) on first boot.
    coldwar_stop_wineserver "$WINESERVER"
  fi
}
