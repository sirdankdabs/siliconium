# Siliconium: Call of Duty: Black Ops 6 Campaign (sp24-cod.exe)
# Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 (Metal 4) runtime helpers.
# Strictly isolated to BO6's private engine, prefix, cache, and Metal shader directory.
# Only reads shared downloads/GPTK4/overlay; never modifies any other title or game files.

if [ -n "${kit:-}" ]; then
  [ -f "$kit/tools/dx12-common.sh" ] && . "$kit/tools/dx12-common.sh"
  [ -f "$kit/tools/dx12-display.sh" ] && . "$kit/tools/dx12-display.sh"
  [ -f "$kit/tools/crossarch-engine.sh" ] && . "$kit/tools/crossarch-engine.sh"
fi

bo6_ca_wine_version="${SIL_CA_WINE_VERSION:-wine-macfixes-11.23-build8-macos-arm64}"
bo6_ca_wine_url="${SIL_CA_WINE_URL:-https://github.com/callumgare/wine-mac-builds/releases/download/${bo6_ca_wine_version}/${bo6_ca_wine_version}.tar.xz}"
bo6_ca_wine_sha256="${SIL_CA_WINE_SHA256:-8c201d6b3f7967790c528579186efd4633e526f759dd956a9ab04cc3514352f9}"

bo6_load_shared_tools() {
  if [ -n "${kit:-}" ]; then
    [ -f "$kit/tools/dx12-common.sh" ] && . "$kit/tools/dx12-common.sh"
    [ -f "$kit/tools/dx12-display.sh" ] && . "$kit/tools/dx12-display.sh"
    [ -f "$kit/tools/crossarch-engine.sh" ] && . "$kit/tools/crossarch-engine.sh"
    [ -f "$kit/tools/digest.sh" ] && . "$kit/tools/digest.sh"
  fi
  if ! declare -F sil_digest_file >/dev/null 2>&1; then
    sil_digest_file() {
      local out
      if out=$(/usr/bin/openssl dgst -sha256 -r "$1" 2>/dev/null) &&
         [[ "${out%% *}" =~ ^[0-9a-f]{64}$ ]]; then
        printf '%s\n' "${out%% *}"
      else
        out=$(/usr/bin/shasum -a 256 < "$1") || return 1
        printf '%s\n' "${out%% *}"
      fi
    }
  fi
  if ! declare -F sil_digest_files >/dev/null 2>&1; then
    sil_digest_files() {
      local out f
      for f in "$@"; do
        case "$f" in *\\*|*$'\n'*) /usr/bin/shasum -a 256 "$@"; return $? ;; esac
      done
      if out=$(/usr/bin/openssl dgst -sha256 -r "$@" 2>/dev/null) &&
         [[ "$out" =~ ^[0-9a-f]{64}\ \* ]]; then
        printf '%s\n' "$out" | LC_ALL=C /usr/bin/sed 's/ \*/  /'
      else
        /usr/bin/shasum -a 256 "$@"
      fi
    }
  fi
  if [ -n "${kit:-}" ] && [ -f "$kit/tools/engine-swap.sh" ]; then
    . "$kit/tools/engine-swap.sh"
  fi
  if [ -n "${kit:-}" ] && [ -f "$kit/tools/crossarch-controllers.sh" ]; then
    . "$kit/tools/crossarch-controllers.sh"
  fi
  if ! declare -F sil_recover_engine >/dev/null 2>&1; then
    sil_recover_engine() {
      local live=$1
      if [ ! -e "$live" ] && [ -d "$live.old" ]; then
        mv "$live.old" "$live" || return 1
      fi
    }
  fi
  if ! declare -F sil_replace_engine >/dev/null 2>&1; then
    sil_replace_engine() {
      local live=$1 staged=$2 marker=${3:-.sil-bo6-ca-sig} loader=${4:-bin/wine}
      [ -s "$staged/$marker" ] && [ -x "$staged/$loader" ] || return 1
      sil_recover_engine "$live" || return 1
      if [ -d "$live" ]; then
        rm -rf "$live.old" || return 1
        mv "$live" "$live.old" || return 1
      fi
      if ! mv "$staged" "$live"; then
        sil_recover_engine "$live" || return 1
        return 1
      fi
      rm -rf "$live.old"
    }
  fi
  if [ -n "${kit:-}" ] && [ -f "$kit/tools/crossarch-prefix.sh" ]; then
    . "$kit/tools/crossarch-prefix.sh"
  fi
}

bo6_macos_version() {
  if [ "${BO6_OS_VERSION+x}" = x ]; then
    printf '%s\n' "$BO6_OS_VERSION"
  else
    SYSTEM_VERSION_COMPAT=0 sw_vers -productVersion 2>/dev/null || echo "15.0"
  fi
}

bo6_macos_major() {
  local v
  v=$(bo6_macos_version)
  v=${v%%.*}
  case "$v" in ''|*[!0-9]*) v=15 ;; esac
  printf '%s\n' "$v"
}

bo6_macos_is_27_3_plus() {
  local v=${1:-} re='^([0-9]+)\.([0-9]+)'
  [ -n "$v" ] || v=$(bo6_macos_version)
  v=${v#v}
  if [[ "$v" =~ $re ]]; then
    local maj=$((10#${BASH_REMATCH[1]})) min=$((10#${BASH_REMATCH[2]}))
    [ "$maj" -gt 27 ] || { [ "$maj" -eq 27 ] && [ "$min" -ge 3 ]; }
    return $?
  fi
  return 1
}

bo6_os_build() {
  local raw="" clean=""
  if [ "${BO6_OS_BUILD+x}" = x ]; then
    raw="$BO6_OS_BUILD"
  elif type sysctl >/dev/null 2>&1; then
    raw=$(sysctl -n kern.osversion 2>/dev/null || true)
  elif [ -x /usr/sbin/sysctl ]; then
    raw=$(/usr/sbin/sysctl -n kern.osversion 2>/dev/null || true)
  fi
  clean=$(printf '%s' "$raw" | LC_ALL=C tr -cd 'A-Za-z0-9')
  [ -n "$clean" ] && printf '%s\n' "$clean"
  return 0
}

bo6_gptk4_bin() {
  local gdir="${bo6_gptk4_dir:-${gptk:-${home:-}/cache/gptk4}}"
  local fw="$gdir/D3DMetal.framework"
  if [ -f "$fw/Versions/A/D3DMetal" ]; then
    printf '%s\n' "$fw/Versions/A/D3DMetal"
  elif [ -f "$fw/D3DMetal" ]; then
    printf '%s\n' "$fw/D3DMetal"
  fi
}

bo6_gptk4_ca_bin() {
  local gdir="${bo6_gptk4_dir:-${gptk:-${home:-}/cache/gptk4}}"
  local fw="$gdir/CrossArchitecture.framework"
  if [ -s "$fw/Versions/A/CrossArchitecture" ]; then
    printf '%s\n' "$fw/Versions/A/CrossArchitecture"
  elif [ -s "$fw/CrossArchitecture" ]; then
    printf '%s\n' "$fw/CrossArchitecture"
  fi
}

bo6_has_metalfx_dll() {
  local gdir="${1:-${bo6_gptk4_dir:-${gptk:-${home:-}/cache/gptk4}}}"
  [ -s "$gdir/wine/aarch64-windows/nvngx-on-metalfx.dll" ]
}

bo6_gptk4_version() {
  local gdir="${bo6_gptk4_dir:-${gptk:-${home:-}/cache/gptk4}}"
  local bin
  bin=$(bo6_gptk4_bin)
  [ -n "$bin" ] || return 0
  if [ -f "$gdir/VERSION" ]; then
    tr -d '\r\n' < "$gdir/VERSION"
    printf '\n'
    return 0
  fi
  /usr/bin/strings "$bin" 2>/dev/null | awk '/PROJECT:D3DMetal-/ && !found { sub(/.*PROJECT:/, ""); print; found=1 }'
}

bo6_gptk4_compare_4_0b4() {
  if declare -F sil_ca_gptk4_compare_4_0b4 >/dev/null 2>&1; then
    sil_ca_gptk4_compare_4_0b4 "${1:-}"
    return 0
  fi
  local v="${1:-}" re='^([0-9]+)\.([0-9]+)(\.([0-9]+))?(([ab]|rc)([0-9]+))?($|[^0-9])'
  v=${v#D3DMetal-}
  local maj min patch=0 tag="" pre=0
  [[ "$v" =~ $re ]] || { printf 'unknown\n'; return 0; }
  maj=$((10#${BASH_REMATCH[1]})); min=$((10#${BASH_REMATCH[2]}))
  [ -n "${BASH_REMATCH[4]:-}" ] && patch=$((10#${BASH_REMATCH[4]}))
  tag="${BASH_REMATCH[6]:-}"; [ -n "${BASH_REMATCH[7]:-}" ] && pre=$((10#${BASH_REMATCH[7]}))
  if [ "$maj" -lt 4 ]; then printf 'older\n'; return 0; fi
  if [ "$maj" -gt 4 ] || [ "$min" -gt 0 ] || [ "$patch" -gt 0 ]; then printf 'newer\n'; return 0; fi
  case "$tag" in
    a) printf 'older\n' ;;
    b) if [ "$pre" -lt 4 ]; then printf 'older\n'; elif [ "$pre" -eq 4 ]; then printf 'exact\n'; else printf 'newer\n'; fi ;;
    rc|"") printf 'newer\n' ;;
    *) printf 'unknown\n' ;;
  esac
}

bo6_gptk4_is_older_than_4_0b4() {
  [ "$(bo6_gptk4_compare_4_0b4 "${1:-}")" = "older" ]
}

bo6_gptk4_is_newer_than_4_0b4() {
  [ "$(bo6_gptk4_compare_4_0b4 "${1:-}")" = "newer" ]
}

bo6_warn_gptk4_compat() {   # <gptk4_ver> <ca_abi> [log_file] [os_ver] [use_ca_nop]
  local ver=${1:-} abi=${2:-} logf=${3:-} os_ver=${4:-} use_nop=${5:-1}
  local warned=1
  [ -n "$os_ver" ] || os_ver=$(bo6_macos_version)
  if bo6_macos_is_27_3_plus "$os_ver" && bo6_gptk4_is_older_than_4_0b4 "$ver"; then
    if declare -F step >/dev/null 2>&1; then
      step "Warning: Imported Apple GPTK 4 (${ver}) is older than 4.0b4 on macOS ${os_ver}. Re-import GPTK 4.0b4+ to avoid macOS 27.3+ Metal 4 and CrossArchitecture crashes."
    fi
    if [ -n "$logf" ] && [ ! -L "$logf" ]; then
      printf '%s WARNING: imported Apple GPTK 4 (%s) is older than 4.0b4 on macOS %s; re-import GPTK 4.0b4+.\n' \
        "$(date +%FT%T)" "$ver" "$os_ver" >> "$logf" 2>/dev/null || true
    fi
    warned=0
  fi
  if [ "$use_nop" = "1" ] && { [ -z "$abi" ] || [ "$abi" = "standard" ]; } && bo6_gptk4_is_newer_than_4_0b4 "$ver"; then
    if declare -F step >/dev/null 2>&1; then
      step "Warning: Apple GPTK 4 (${ver}) did not match bo6-crossarch-abi.sh (pinned to 4.0b4); falling back to standard ABI (Tier B CrossArchitecture hooks disabled)."
    fi
    if [ -n "$logf" ] && [ ! -L "$logf" ]; then
      printf '%s WARNING: bo6-crossarch-abi.sh fell back to standard ABI on newer GPTK 4 (%s); Tier B CrossArchitecture translator hooks are disabled until hashes are updated.\n' \
        "$(date +%FT%T)" "$ver" >> "$logf" 2>/dev/null || true
    fi
    warned=0
  fi
  return "$warned"
}

bo6_has_gptk4_crossarch() {
  local gdir="${bo6_gptk4_dir:-${gptk:-${home:-}/cache/gptk4}}"
  local ov="${bo6_ca_overlay:-${overlay:-${kit:-}/payload/bo7/crossarch-overlay.tar.xz}}"
  [ "$(bo6_macos_major)" -ge 27 ] &&
    [ -n "$(bo6_gptk4_bin)" ] &&
    [ -d "$gdir/CrossArchitecture.framework" ] &&
    [ -n "$(bo6_gptk4_ca_bin)" ] &&
    [ -f "$gdir/external/libd3dshared.dylib" ] &&
    [ -f "$gdir/wine/aarch64-unix/libcrossarchitecture.so" ] &&
    [ -f "$gdir/wine/aarch64-windows/libcrossarchitecture.dll" ] &&
    [ -f "$gdir/wine/aarch64-windows/dxgi.dll" ] &&
    [ -f "$gdir/wine/aarch64-windows/d3d12core.dll" ] &&
    [ -f "$gdir/wine/aarch64-windows/d3d12.dll" ] &&
    [ -f "$ov" ]
}

bo6_check_platform() {
  local is_arm64 os_ver os_major
  is_arm64=$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)
  if [ "$is_arm64" != "1" ] && [ "$(uname -m 2>/dev/null || true)" != "arm64" ]; then
    die "Call of Duty: Black Ops 6 Campaign requires an Apple Silicon Mac (M1 or newer)."
  fi
  os_ver=$(bo6_macos_version)
  os_major=${os_ver%%.*}
  case "$os_major" in ''|*[!0-9]*) os_major=0 ;; esac
  if [ "$os_major" -lt 27 ]; then
    die "Call of Duty: Black Ops 6 Campaign requires macOS 27+ with Apple Game Porting Toolkit 4 CrossArchitecture (detected macOS ${os_ver}). Its Ricochet kernel driver (Randgrid.sys) relies on Wine 12 CrossArchitecture kernel routines."
  fi
  if [ -z "$(bo6_gptk4_bin)" ]; then
    die "Apple Game Porting Toolkit 4 (D3DMetal 4 + CrossArchitecture) is required for Call of Duty: Black Ops 6 Campaign. Click Import GPTK 4… in Black Ops 6 Settings to import your Apple Developer GPTK 4 .dmg."
  fi
  if ! bo6_has_gptk4_crossarch; then
    die "Apple GPTK 4 CrossArchitecture.framework is missing or incomplete. Re-import your Apple Developer GPTK 4 .dmg in Black Ops 6 Settings so CrossArchitecture.framework and ARM64 D3DMetal modules are staged."
  fi
}

bo6_prefix_dirs() {   # <private prefix> (may not exist on first launch)
  local dir
  for dir in "$1" "$1/drive_c" "$1/drive_c/users" "$1/drive_c/windows" \
             "$1/drive_c/windows/system32" "$1/drive_c/windows/system32/drivers" \
             "$1/drive_c/windows/syswow64"; do
    [[ ! -L "$dir" && ( ! -e "$dir" || -d "$dir" ) ]] || return 1
  done
}

# Atomic symlink-safe module copy: never follows a symlink or overwrites hard-linked files.
bo6_sync_module() (   # <source> <destination>
  if declare -F sil_dx12_sync_module >/dev/null 2>&1; then
    sil_dx12_sync_module "$1" "$2" ".bo6-module"
    return $?
  fi
  local temp=""
  [[ -f "$1" && ! -L "$2" && ( ! -e "$2" || -f "$2" ) ]] || return 1
  cmp -s "$1" "$2" 2>/dev/null && return 0
  temp=$(mktemp "${2%/*}/.bo6-module.XXXXXX") || return 1
  trap 'rm -f "${temp:-}"' EXIT
  cp -p "$1" "$temp" && cmp -s "$1" "$temp" && mv -f "$temp" "$2"
)

# Export D3DMetal 4 + MetalFX Temporal + chip-aware IR safety flags + isolated shader cache.
# Safe to call standalone in unit tests (reads sysctl/sw_vers directly so mocks take effect).
bo6_norm_mask() {   # <raw_val> [mode: stage|stage3|sbm|compat]
  if ! declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
    if [ -f "${kit:-}/tools/dx12-common.sh" ]; then
      . "$kit/tools/dx12-common.sh"
    elif [ -f "${BASH_SOURCE[0]%/*}/dx12-common.sh" ]; then
      . "${BASH_SOURCE[0]%/*}/dx12-common.sh"
    fi
  fi
  sil_dx12_norm_mask "${1:-}" "${2:-stage}"
}

bo6_graphics() {
  local os_major cpu_brand gen fast_ir=0 bc_def=1 nan_def=1 rgb32_def=1 rtz_def=1 drawables=3 cache_tag os_build=""
  local rgb32="" rtz="" m4_opt_dylib="" eff_stage_bc=0 eff_sbm_tag="" raw_rm="" raw_ffn="" raw_snm=""
  local mem_bytes="" gfx_mem_gb="" raw_vram_mb="" vram_is_auto=0 rgb32_is_auto=0
  local eng="${bo6_ca_engine:-${engine:-${home:-}/cache/bo6-crossarch-engine}}"
  local gdir="${bo6_gptk4_dir:-${gptk:-${home:-}/cache/gptk4}}"
  if [ -n "${bo6_auto_vram_mb:-}" ] && [ "${SIL_VRAM_BUDGET_MB:-}" = "$bo6_auto_vram_mb" ]; then
    unset SIL_VRAM_BUDGET_MB
  fi
  if [ -n "${bo6_auto_rgb32:-}" ] && [ "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}" = "$bo6_auto_rgb32" ]; then
    unset D3DM_SUPPORT_RGB32_TYPED_BUFFERS
  fi
  if [ -n "${bo6_auto_rtz:-}" ] && [ "${D3DM_FORCE_RTZ_TEXWRITE:-}" = "$bo6_auto_rtz" ]; then
    unset D3DM_FORCE_RTZ_TEXWRITE
  fi
  if [ -n "${bo6_auto_cap_fix:-}" ] && [ "${SIL_CAP_FIX:-}" = "$bo6_auto_cap_fix" ]; then
    unset SIL_CAP_FIX
  fi
  if [ -n "${bo6_auto_eft_w3d:-}" ] && [ "${SIL_EFT_W3D_FIX:-}" = "$bo6_auto_eft_w3d" ]; then
    unset SIL_EFT_W3D_FIX
  fi
  bo6_eff_m4opt=0
  bo6_eff_cap_fix=0
  bo6_eff_eft_w3d=0
  bo6_eff_rm=""
  bo6_eff_vram_cap=""
  bo6_auto_vram_mb=""
  bo6_auto_rgb32=""
  bo6_auto_rtz=""
  bo6_auto_cap_fix=""
  bo6_auto_eft_w3d=""

  os_major=$(bo6_macos_major)
  if [ "$os_major" -lt 27 ]; then
    export D3DM_MTL4=0
  elif [ "${BO6_D3DM_MTL4:-}" = "0" ]; then
    export D3DM_MTL4=0
  else
    export D3DM_MTL4=1
  fi

  if [ "${BO6_METALFX:-}" = "0" ]; then
    export D3DM_ENABLE_METALFX=0
  else
    export D3DM_ENABLE_METALFX=1
  fi
  if [ "$D3DM_ENABLE_METALFX" = "1" ] && [ -d "$gdir/wine/aarch64-windows" ] && ! bo6_has_metalfx_dll "$gdir"; then
    export D3DM_ENABLE_METALFX=0
    if declare -F step >/dev/null 2>&1; then
      step "Warning: Apple GPTK 4 is missing nvngx-on-metalfx.dll; disabling MetalFX (DLSS) for this session."
    fi
    if [ -n "${home:-}" ] && [ -d "$home/logs" ] && [ ! -L "$home/logs" ] && [ ! -L "$home/logs/bo6.log" ]; then
      printf '%s WARNING: Apple GPTK 4 is missing nvngx-on-metalfx.dll; disabling D3DM_ENABLE_METALFX=0 to prevent startup crash.\n' \
        "$(date +%FT%T)" >> "$home/logs/bo6.log" 2>/dev/null || true
    fi
  fi
  export D3DM_SUPPORT_DXR=0
  export D3DM_NVNGX_PATH='C:\windows\system32'

  cpu_brand=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "")
  gen=$(printf '%s\n' "$cpu_brand" | sed -nE 's/.*Apple M([0-9]+).*/\1/p')
  case "$gen" in ''|*[!0-9]*) gen="${chip_gen:-1}" ;; esac
  case "$gen" in ''|*[!0-9]*) gen=1 ;; esac

  if [ "${BO6_D3DM_FAST_IR:-0}" = "1" ]; then
    fast_ir=1
    bc_def=0
    nan_def=0
    rgb32_def=0
    rtz_def=0
  else
    bc_def=1
    nan_def=1
    rgb32_def=1
    rtz_def=1
  fi

  case "${BO6_D3DM_BOUNDS_CHECK:-}" in
    0|1) export D3DM_BOUNDS_CHECK="$BO6_D3DM_BOUNDS_CHECK" ;;
    *)   export D3DM_BOUNDS_CHECK="$bc_def" ;;
  esac
  case "${BO6_D3DM_SAMPLE_NAN_TO_ZERO:-}" in
    0|1) export D3DM_SAMPLE_NAN_TO_ZERO="$BO6_D3DM_SAMPLE_NAN_TO_ZERO" ;;
    *)   export D3DM_SAMPLE_NAN_TO_ZERO="$nan_def" ;;
  esac
  case "${BO6_D3DM_FLUSH_POS_INF_TO_NAN:-}" in
    0|1) export D3DM_FLUSH_POS_INF_TO_NAN="$BO6_D3DM_FLUSH_POS_INF_TO_NAN" ;;
    *)   export D3DM_FLUSH_POS_INF_TO_NAN="$nan_def" ;;
  esac
  case "${BO6_D3DM_POSITION_INVARIANCE:-}" in
    0|1) export D3DM_POSITION_INVARIANCE="$BO6_D3DM_POSITION_INVARIANCE" ;;
    *)   export D3DM_POSITION_INVARIANCE=0 ;;
  esac
  # Default D3DM_SUPPORT_RGB32_TYPED_BUFFERS=1 across M1-M5+ (avoids silent
  # 1/3-stride RGB32 typed-buffer corruption; override via BO6_D3DM_RGB32_TYPED_BUFFERS=0|1).
  if [ -n "${BO6_D3DM_RGB32_TYPED_BUFFERS:-}" ]; then
    rgb32="$BO6_D3DM_RGB32_TYPED_BUFFERS"
  elif [ -n "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}" ]; then
    rgb32="$D3DM_SUPPORT_RGB32_TYPED_BUFFERS"
  else
    rgb32="$rgb32_def"
    rgb32_is_auto=1
  fi
  case "$rgb32" in
    0|1)
      export D3DM_SUPPORT_RGB32_TYPED_BUFFERS="$rgb32"
      [ "$rgb32_is_auto" = "1" ] && bo6_auto_rgb32="$rgb32"
      ;;
    *)
      export D3DM_SUPPORT_RGB32_TYPED_BUFFERS="$rgb32_def"
      bo6_auto_rgb32="$rgb32_def"
      ;;
  esac
  # Default D3DM_FORCE_RTZ_TEXWRITE=1 across all Apple Silicon chips (M1-M5+;
  # HW RTZ on Apple7/8 M1-M2, SW F16 clamp on Apple9/10 M3-M5) to stop HDR
  # FP16/R11G11B10F +Inf -> NaN bloom/water/fire explosions; opt-out via
  # BO6_D3DM_FORCE_RTZ_TEXWRITE=0|off (or BO6_D3DM_FAST_IR=1) with .rtz0/.rtz1 cache isolation.
  if [ -n "${BO6_D3DM_FORCE_RTZ_TEXWRITE:-}" ]; then
    rtz="$BO6_D3DM_FORCE_RTZ_TEXWRITE"
  elif [ -n "${D3DM_FORCE_RTZ_TEXWRITE:-}" ]; then
    rtz="$D3DM_FORCE_RTZ_TEXWRITE"
  else
    rtz=""
  fi
  case "$rtz" in
    0|1)
      export D3DM_FORCE_RTZ_TEXWRITE="$rtz"
      ;;
    off|OFF|unset|UNSET)
      unset D3DM_FORCE_RTZ_TEXWRITE
      ;;
    *)
      if [ "$rtz_def" = "1" ]; then
        export D3DM_FORCE_RTZ_TEXWRITE=1
        bo6_auto_rtz=1
      else
        unset D3DM_FORCE_RTZ_TEXWRITE
      fi
      ;;
  esac

  # Shared Metal 4 optimizer interposer (libdx12-metal4-opt-arm64.dylib):
  #   - Per-stage D3DM_BOUNDS_CHECK (SIL_BC_STAGE_MASK=0x100 = Compute-only bc=1,
  #     Graphics bc=0; opt-out BO6_STAGE_BC=0 / SIL_STAGE_BC=0 / BO6_METAL4_OPT=0).
  #   - Per-stage D3DM_SAMPLE_NAN_TO_ZERO override (SIL_SAMPLE_NAN_STAGE_MASK unset by default
  #     to preserve Apple full-stage sample-NaN zeroing on M1-M4 and M5+ HW guard; opt-in via
  #     BO6_SAMPLE_NAN_STAGE_MASK=<mask> with .snm<hex> cache isolation).
  #   - MetalFX reactiveMaskMode=0 (opt-out BO6_MTLFX_REACTIVE_MODE=2|off).
  m4_opt_dylib="${kit:+${kit}/payload/dx12/libdx12-metal4-opt-arm64.dylib}"
  if [ "${BO6_METAL4_OPT:-1}" != "0" ] && [ "${SIL_METAL4_OPT:-1}" != "0" ] &&
     [ -n "$m4_opt_dylib" ] && [ -f "$m4_opt_dylib" ]; then
    bo6_eff_m4opt=1
    raw_ffn="${BO6_IR_FLUSH_FRAG_NAN:-${SIL_IR_FLUSH_FRAG_NAN:-}}"
    case "$raw_ffn" in
      0|1) export SIL_IR_FLUSH_FRAG_NAN="$raw_ffn" ;;
      *)   unset SIL_IR_FLUSH_FRAG_NAN ;;
    esac
    if [ "$D3DM_BOUNDS_CHECK" = "1" ] && [ "${BO6_STAGE_BC:-${SIL_STAGE_BC:-1}}" != "0" ]; then
      eff_stage_bc=1
      export SIL_BC_STAGE_MASK="${BO6_BC_STAGE_MASK:-${SIL_BC_STAGE_MASK:-0x100}}"
      eff_sbm_tag=$(bo6_norm_mask "$SIL_BC_STAGE_MASK" sbm)
      [ -n "$eff_sbm_tag" ] || eff_sbm_tag="100"
    else
      unset SIL_BC_STAGE_MASK
    fi
    raw_snm="${BO6_SAMPLE_NAN_STAGE_MASK:-${SIL_SAMPLE_NAN_STAGE_MASK:-}}"
    case "$raw_snm" in
      ""|off|OFF|unset|UNSET|auto|AUTO|disabled|DISABLED)
        unset SIL_SAMPLE_NAN_STAGE_MASK
        ;;
      *)
        export SIL_SAMPLE_NAN_STAGE_MASK="$raw_snm"
        ;;
    esac
    if [ "$D3DM_ENABLE_METALFX" = "1" ]; then
      raw_rm="${BO6_MTLFX_REACTIVE_MODE:-${SIL_MTLFX_REACTIVE_MODE:-0}}"
      case "$raw_rm" in
        0|1)
          bo6_eff_rm="$raw_rm"
          export SIL_MTLFX_REACTIVE_MODE="$bo6_eff_rm"
          ;;
        auto|AUTO)
          bo6_eff_rm="0"
          export SIL_MTLFX_REACTIVE_MODE="0"
          ;;
        *)
          unset SIL_MTLFX_REACTIVE_MODE
          ;;
      esac
    else
      unset SIL_MTLFX_REACTIVE_MODE
    fi
    mem_bytes=$(sysctl -n hw.memsize 2>/dev/null || echo "")
    case "$mem_bytes" in
      ''|*[!0-9]*) gfx_mem_gb="${mem_gb:-16}" ;;
      *)           gfx_mem_gb=$(( (mem_bytes + 536870912) / 1073741824 )) ;;
    esac
    case "$gfx_mem_gb" in ''|*[!0-9]*) gfx_mem_gb=16 ;; esac
    if [ -n "${BO6_VRAM_BUDGET_MB:-}" ]; then
      raw_vram_mb="$BO6_VRAM_BUDGET_MB"
    elif [ -n "${SIL_VRAM_BUDGET_MB:-}" ]; then
      raw_vram_mb="$SIL_VRAM_BUDGET_MB"
    else
      vram_is_auto=1
      if [ "$gfx_mem_gb" -le 12 ]; then
        raw_vram_mb="3584"
      elif [ "$gfx_mem_gb" -le 16 ]; then
        raw_vram_mb="6144"
      elif [ "$gfx_mem_gb" -le 20 ]; then
        raw_vram_mb="8192"
      fi
    fi
    case "$raw_vram_mb" in
      ''|0|off|OFF|*[!0-9]*)
        unset SIL_VRAM_BUDGET_MB
        ;;
      *)
        if [ "$raw_vram_mb" -ge 2048 ] && [ "$raw_vram_mb" -le 131072 ]; then
          bo6_eff_vram_cap="$raw_vram_mb"
          export SIL_VRAM_BUDGET_MB="$bo6_eff_vram_cap"
          [ "$vram_is_auto" = "1" ] && bo6_auto_vram_mb="$bo6_eff_vram_cap"
        else
          unset SIL_VRAM_BUDGET_MB
        fi
        ;;
    esac
  else
    unset SIL_BC_STAGE_MASK SIL_SAMPLE_NAN_STAGE_MASK SIL_MTLFX_REACTIVE_MODE SIL_VRAM_BUDGET_MB SIL_IR_FLUSH_FRAG_NAN
  fi

  # Zero-risk DX12 correctness hooks (independent of BO6_METAL4_OPT):
  #   - Hook 7 (SIL_CAP_FIX=1): real MTLDevice feature caps (opt-out BO6_CAP_FIX=0 / SIL_CAP_FIX=0, zero cache churn).
  #   - Fix A (SIL_EFT_W3D_FIX=1 + .eft1): gated on verified GPTK 4.0b4 libmetalirconverter.dylib arm64 LC_UUID.
  local had_sil_cap=0 had_sil_eft=0
  [ -n "${SIL_CAP_FIX+x}" ] && had_sil_cap=1
  [ -n "${SIL_EFT_W3D_FIX+x}" ] && had_sil_eft=1
  if [ -n "$m4_opt_dylib" ] && [ -f "$m4_opt_dylib" ]; then
    local raw_cap_fix="${BO6_CAP_FIX:-${SIL_CAP_FIX:-1}}" raw_eft_w3d="" ir_root="$eng"
    case "$raw_cap_fix" in
      0|off|OFF|disabled|DISABLED) bo6_eff_cap_fix=0 ;;
      *)                           bo6_eff_cap_fix=1 ;;
    esac
    export SIL_CAP_FIX="$bo6_eff_cap_fix"
    [ "$had_sil_cap" = "0" ] && bo6_auto_cap_fix="$bo6_eff_cap_fix"

    if ! declare -F sil_dx12_ir_converter_uuid_matches >/dev/null 2>&1; then
      if [ -f "${kit:-}/tools/dx12-common.sh" ]; then
        . "$kit/tools/dx12-common.sh"
      elif [ -f "${BASH_SOURCE[0]%/*}/dx12-common.sh" ]; then
        . "${BASH_SOURCE[0]%/*}/dx12-common.sh"
      fi
    fi
    if { [ -z "$ir_root" ] || [ ! -e "$ir_root/lib/external/D3DMetal.framework" ]; } &&
       [ -n "$gdir" ] && [ -e "$gdir/D3DMetal.framework" ]; then
      ir_root="$gdir"
    fi
    if declare -F sil_dx12_ir_converter_uuid_matches >/dev/null 2>&1 &&
       sil_dx12_ir_converter_uuid_matches "$ir_root"; then
      raw_eft_w3d="${BO6_EFT_W3D_FIX:-${SIL_EFT_W3D_FIX:-1}}"
      case "$raw_eft_w3d" in
        0|off|OFF|disabled|DISABLED) bo6_eff_eft_w3d=0 ;;
        *)                           bo6_eff_eft_w3d=1 ;;
      esac
      export SIL_EFT_W3D_FIX="$bo6_eff_eft_w3d"
      [ "$had_sil_eft" = "0" ] && bo6_auto_eft_w3d="$bo6_eff_eft_w3d"
    else
      bo6_eff_eft_w3d=0
      [ "$had_sil_eft" = "0" ] && bo6_auto_eft_w3d="0"
      export SIL_EFT_W3D_FIX=0
    fi
  else
    bo6_eff_cap_fix=0
    bo6_eff_eft_w3d=0
    [ "$had_sil_cap" = "0" ] && bo6_auto_cap_fix="0"
    [ "$had_sil_eft" = "0" ] && bo6_auto_eft_w3d="0"
    export SIL_CAP_FIX=0
    export SIL_EFT_W3D_FIX=0
  fi

  if [ -n "${BO6_D3DM_EXE_OVERRIDE:-}" ]; then
    export D3DM_EXE_OVERRIDE="$BO6_D3DM_EXE_OVERRIDE"
  elif [ "${BO6_FLUSH_FRAG_NAN:-1}" = "0" ]; then
    export D3DM_EXE_OVERRIDE="BO6-Siliconium-CA"
  else
    export D3DM_EXE_OVERRIDE="gotg.exe"
  fi

  # Keep experimental LLVM/AIR overrides unset by default (opt-in via BO6_*=1).
  if [ "${BO6_AIR_DISCARD_NORETURN:-0}" != "0" ]; then
    export AIR_DISCARD_FRAGMENT_NORETURN="$BO6_AIR_DISCARD_NORETURN"
  else
    unset AIR_DISCARD_FRAGMENT_NORETURN
  fi
  if [ "${BO6_METALFE_REASSOCIATE:-0}" != "0" ]; then
    export METALFE_EARLY_REASSOCIATE="$BO6_METALFE_REASSOCIATE"
  else
    unset METALFE_EARLY_REASSOCIATE
  fi
  if [ "${BO6_AGX3_HOIST:-0}" != "0" ]; then
    export LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF="$BO6_AGX3_HOIST"
  else
    unset LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF
  fi

  # Triple-buffering default (3) smooths 1% lows and MetalFX / DLSS-FG pacing; configurable 2|3.
  # Honor BO6_CA_DRAWABLES (written by SwiftUI settings) first, falling back to BO6_MAX_DRAWABLES.
  case "${BO6_CA_DRAWABLES:-}" in
    2|3) drawables="$BO6_CA_DRAWABLES" ;;
    *)
      case "${BO6_MAX_DRAWABLES:-}" in
        2|3) drawables="$BO6_MAX_DRAWABLES" ;;
      esac
      ;;
  esac
  export WINE_METAL_MAX_DRAWABLES="$drawables"

  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$eng/lib/external/libd3dshared.dylib"
  export MVK_CONFIG_LOG_LEVEL="${MVK_CONFIG_LOG_LEVEL:-0}"

  cache_tag="mtl${D3DM_MTL4}.bc${D3DM_BOUNDS_CHECK}"
  if [ "$eff_stage_bc" = "1" ]; then
    cache_tag="${cache_tag}.sbm${eff_sbm_tag}"
  fi
  if [ "${D3DM_SAMPLE_NAN_TO_ZERO:-0}" != "0" ]; then
    cache_tag="${cache_tag}.snan1"
  fi
  if [ "${D3DM_FLUSH_POS_INF_TO_NAN:-0}" != "0" ]; then
    cache_tag="${cache_tag}.fnan1"
  fi
  if [ "${D3DM_POSITION_INVARIANCE:-0}" != "0" ]; then
    cache_tag="${cache_tag}.pi1"
  fi
  if [ "${D3DM_EXE_OVERRIDE:-gotg.exe}" != "gotg.exe" ]; then
    cache_tag="${cache_tag}.ov1"
  fi
  if [ "${BO6_SKIP_TESS:-0}" = "1" ]; then
    cache_tag="${cache_tag}.nt1"
  fi
  [ -n "${AIR_DISCARD_FRAGMENT_NORETURN:-}" ] && cache_tag="${cache_tag}.air1"
  [ -n "${METALFE_EARLY_REASSOCIATE:-}" ] && cache_tag="${cache_tag}.reassoc1"
  [ -n "${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-}" ] && cache_tag="${cache_tag}.hoist1"
  if [ -n "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}" ]; then
    cache_tag="${cache_tag}.rgb${D3DM_SUPPORT_RGB32_TYPED_BUFFERS}"
  fi
  case "${D3DM_FORCE_RTZ_TEXWRITE:-}" in 0|1) cache_tag="${cache_tag}.rtz${D3DM_FORCE_RTZ_TEXWRITE}" ;; esac
  case "${D3DM_MIN_LOD_CLAMP:-}" in 0|1) cache_tag="${cache_tag}.mlc${D3DM_MIN_LOD_CLAMP}" ;; esac
  case "${D3DM_LOD_BIAS:-}" in 0|1) cache_tag="${cache_tag}.ldb${D3DM_LOD_BIAS}" ;; esac
  if [ "$bo6_eff_m4opt" = "1" ]; then
    if [ -n "${SIL_SAMPLE_NAN_STAGE_MASK:-}" ]; then
      local eff_snm_tag=""
      eff_snm_tag=$(bo6_norm_mask "$SIL_SAMPLE_NAN_STAGE_MASK" stage3)
      [ -n "$eff_snm_tag" ] && cache_tag="${cache_tag}.snm${eff_snm_tag}"
    fi
    case "${SIL_IR_UNALIGNED_TYPED:-}" in 0|1) cache_tag="${cache_tag}.uat${SIL_IR_UNALIGNED_TYPED}" ;; esac
    case "${SIL_IR_REDUCE_SINCOS:-}" in 0|1) cache_tag="${cache_tag}.rsc${SIL_IR_REDUCE_SINCOS}" ;; esac
    case "${SIL_IR_FLOAT_TO_UNORM:-}" in 0|1) cache_tag="${cache_tag}.ftu${SIL_IR_FLOAT_TO_UNORM}" ;; esac
    case "${SIL_IR_FLUSH_FRAG_NAN:-}" in 0|1) cache_tag="${cache_tag}.ffn${SIL_IR_FLUSH_FRAG_NAN}" ;; esac
    if [ -n "${SIL_IR_COHERENT_MASK:-}" ]; then
      local eff_coh_tag=""
      eff_coh_tag=$(bo6_norm_mask "$SIL_IR_COHERENT_MASK" stage)
      [ -n "$eff_coh_tag" ] && cache_tag="${cache_tag}.coh${eff_coh_tag}"
    fi
    if [ -n "${SIL_IR_COMPAT_CLEAR_MASK:-}" ]; then
      local eff_cm_tag=""
      eff_cm_tag=$(bo6_norm_mask "$SIL_IR_COMPAT_CLEAR_MASK" compat)
      if [ -n "$eff_cm_tag" ] && [ "$eff_cm_tag" != "0" ]; then
        cache_tag="${cache_tag}.cm${eff_cm_tag}"
        if [ -n "${SIL_IR_COMPAT_STAGE_MASK:-}" ]; then
          local eff_cms_tag=""
          eff_cms_tag=$(bo6_norm_mask "$SIL_IR_COMPAT_STAGE_MASK" stage3)
          case "$eff_cms_tag" in
            ""|1fe) ;;
            *) cache_tag="${cache_tag}.cms${eff_cms_tag}" ;;
          esac
        fi
      fi
    fi
  fi
  if [ "$bo6_eff_eft_w3d" = "1" ]; then
    cache_tag="${cache_tag}.eft1"
  fi
  os_build=$(bo6_os_build)
  if [ -n "$os_build" ]; then
    cache_tag="${cache_tag}.os${os_build}"
  fi
  export DIRHELPER_USER_DIR_SUFFIX="${BO6_CACHE_SUFFIX:-io.siliconium.bo6.crossarch.${cache_tag}}"
}

# Keep IW9 game-side shadercache/ppsod.dat synchronized with the active Metal 4
# shaders.cache directory so OS/GPTK/IR-flag updates or cache clears never leave
# a stale ppsod.dat that makes BO6 skip Main Menu shader preloading and suffer
# on-the-fly cold shader compilation stutters. Never deletes or moves shipped
# *.psolib files: rotates ONLY ppsod.dat -> ppsod.dat.sil-prev.
bo6_sync_shadercache() {   # [log_file]
  [ "${BO6_SYNC_SHADERCACHE:-${SIL_SYNC_SHADERCACHE:-1}}" != "0" ] || return 0
  local log_file=${1:-} cache_root="" mtl_sc="" d="" exe="" stage_bin="" ver_bin=""
  local best_sz=-1 cur_sz=0 ver_mt=0 ppsod_mt=0 reason=""
  local cand_root="" sc_dir="" ppsod="" prev_ppsod="" marker="" prev_suffix=""
  local seen_dirs="|" dir_real="" t10_sub1="" t10_sub2="" extra_exe=""

  [ -n "${DIRHELPER_USER_DIR_SUFFIX:-}" ] || return 0

  if [ "${bo6_use_t10:-0}" = "1" ] && [ -n "${bo6_dir:-}" ] && [ -d "$bo6_dir" ] && [ ! -L "$bo6_dir" ]; then
    t10_sub1="$bo6_dir/cod24"
    t10_sub2="$bo6_dir/mp24"
  fi

  if [ -n "${SIL_DARWIN_CACHE_DIR:-}" ]; then
    cache_root="$SIL_DARWIN_CACHE_DIR"
  else
    cache_root=$(env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || return 0
  fi
  cache_root=${cache_root%/}
  [[ "$cache_root" = /* ]] && [ ! -L "$cache_root" ] && [ -d "$cache_root" ] || return 0

  if [ "${D3DM_MTL4:-1}" = "1" ]; then
    if [ "${bo6_use_t10:-0}" != "1" ] && [ -n "${bo6_exe_path:-}" ] && [ "${bo6_exe_path##*/}" != "sp24-cod.exe" ]; then
      extra_exe="${bo6_exe_path##*/}"
    fi
    for exe in \
      "$extra_exe" \
      "sp24-cod.exe" \
      $([ "${bo6_use_t10:-0}" = "1" ] && printf '%s\n' cod.exe cod-cod24.exe cod24-cod.exe mp24-cod.exe); do
      [ -n "$exe" ] || continue
      mtl_sc="$cache_root/$DIRHELPER_USER_DIR_SUFFIX/d3dm/$exe/shaders.cache"
      [ -d "$mtl_sc" ] && [ ! -L "$mtl_sc" ] || continue
      for d in "$mtl_sc"/MTLGPUFamily* "$mtl_sc"; do
        [ -d "$d" ] && [ ! -L "$d" ] || continue
        if [ -f "$d/stage_cache.bin" ] && [ ! -L "$d/stage_cache.bin" ]; then
          cur_sz=$(/usr/bin/stat -f '%z' "$d/stage_cache.bin" 2>/dev/null || echo 0)
          case "$cur_sz" in ''|*[!0-9]*) cur_sz=0 ;; esac
          if [ "$cur_sz" -gt "$best_sz" ]; then
            best_sz="$cur_sz"
            stage_bin="$d/stage_cache.bin"
            if [ -f "$d/version.bin" ] && [ ! -L "$d/version.bin" ]; then
              ver_bin="$d/version.bin"
            else
              ver_bin=""
            fi
          fi
        elif [ -z "$ver_bin" ] && [ -f "$d/version.bin" ] && [ ! -L "$d/version.bin" ]; then
          ver_bin="$d/version.bin"
        fi
      done
    done
  fi

  for cand_root in "${sp24_dir:-}" "${bo6_dir:-}" "$t10_sub1" "$t10_sub2"; do
    [ -n "$cand_root" ] && [ -d "$cand_root" ] && [ ! -L "$cand_root" ] || continue
    sc_dir="$cand_root/shadercache"
    [ -d "$sc_dir" ] && [ ! -L "$sc_dir" ] || continue
    dir_real=$(cd -P -- "$sc_dir" 2>/dev/null && pwd -P) || continue
    case "$seen_dirs" in
      *"|${dir_real}|"*) continue ;;
    esac
    seen_dirs="${seen_dirs}${dir_real}|"

    ppsod="$sc_dir/ppsod.dat"
    prev_ppsod="$sc_dir/ppsod.dat.sil-prev"
    marker="$sc_dir/.sil-metal-cache-suffix"

    [ ! -L "$ppsod" ] && [ ! -L "$prev_ppsod" ] && [ ! -L "$marker" ] || continue

    if [ ! -f "$ppsod" ]; then
      if [ -w "$sc_dir" ]; then
        printf '%s\n' "$DIRHELPER_USER_DIR_SUFFIX" > "$marker" 2>/dev/null || true
      fi
      continue
    fi

    prev_suffix=""
    if [ -f "$marker" ]; then
      prev_suffix=$(tr -d '\r\n' < "$marker" 2>/dev/null || true)
    fi

    reason=""
    if [ -n "$prev_suffix" ] && [ "$prev_suffix" != "$DIRHELPER_USER_DIR_SUFFIX" ]; then
      reason="Metal cache profile changed"
    elif [ "${D3DM_MTL4:-1}" = "1" ]; then
      if [ -z "$stage_bin" ]; then
        reason="Metal 4 shader cache is empty"
      elif [ "$best_sz" -lt 1048576 ]; then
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

    if [ -z "$reason" ]; then
      if [ -w "$sc_dir" ] && [ "$prev_suffix" != "$DIRHELPER_USER_DIR_SUFFIX" ]; then
        printf '%s\n' "$DIRHELPER_USER_DIR_SUFFIX" > "$marker" 2>/dev/null || true
      fi
      continue
    fi

    [ -w "$sc_dir" ] || continue
    if [ -e "$prev_ppsod" ] && [ ! -f "$prev_ppsod" ]; then
      continue
    fi
    if /bin/mv -f "$ppsod" "$prev_ppsod" 2>/dev/null; then
      printf '%s\n' "$DIRHELPER_USER_DIR_SUFFIX" > "$marker" 2>/dev/null || true
      if declare -F step >/dev/null 2>&1; then
        step "Synced Black Ops 6 shader cache (${reason}) - allow Main Menu shader preloading to reach 100% for smooth transitions."
      fi
      if [ -n "$log_file" ] && [ ! -L "$log_file" ]; then
        printf '%s NOTE: Synced Black Ops 6 shadercache (%s -> %s); stashed stale ppsod.dat in ppsod.dat.sil-prev (preserved *.psolib)\n' \
          "$(date +%FT%T)" "$reason" "$DIRHELPER_USER_DIR_SUFFIX" >> "$log_file" 2>/dev/null || true
      fi
    fi
  done
}

bo6_controllers() {
  declare -F sil_ca_setup_controller_env >/dev/null 2>&1 || . "$kit/tools/crossarch-controllers.sh"
  sil_ca_setup_controller_env
}

bo6_crossarch_engine_sig() {
  local gdir="${bo6_gptk4_dir:-${gptk:-${home:-}/cache/gptk4}}"
  local ov="${bo6_ca_overlay:-${overlay:-${kit:-}/payload/bo7/crossarch-overlay.tar.xz}}"
  local ca_bin opt_dll sig_files=()
  bo6_load_shared_tools
  ca_bin=$(bo6_gptk4_ca_bin)
  sig_files=(
    "$ov"
    "$gdir/external/libd3dshared.dylib"
    "$gdir/wine/aarch64-unix/libcrossarchitecture.so"
    "$gdir/wine/aarch64-windows/libcrossarchitecture.dll"
    "$gdir/wine/aarch64-windows/dxgi.dll"
    "$gdir/wine/aarch64-windows/d3d12core.dll"
    "$gdir/wine/aarch64-windows/d3d12.dll"
  )
  [ -n "$ca_bin" ] && sig_files+=("$ca_bin")
  for opt_dll in nvapi64.dll nvngx-on-metalfx.dll; do
    if [ -f "$gdir/wine/aarch64-windows/$opt_dll" ]; then
      sig_files+=("$gdir/wine/aarch64-windows/$opt_dll")
    fi
  done
  {
    printf 'bo6-ca-v2\n%s\n' "$bo6_ca_wine_sha256"
    cat "$gdir/VERSION" 2>/dev/null || true
    sil_digest_files "${sig_files[@]}"
  } | /usr/bin/openssl dgst -sha256 -r | awk '{print $1}'
}

bo6_ensure_crossarch_engine() (
  set -euo pipefail
  local eng="${bo6_ca_engine:-${engine:-$home/cache/bo6-crossarch-engine}}"
  local cdir="${bo6_ca_cache:-${cache:-$home/cache/bo6-crossarch}}"
  local gdir="${bo6_gptk4_dir:-${gptk:-$home/cache/gptk4}}"
  local ov="${bo6_ca_overlay:-${overlay:-$kit/payload/bo7/crossarch-overlay.tar.xz}}"
  local archive="${bo6_ca_wine_version}.tar.xz"
  local dl_cache="$home/cache/bo7-crossarch-downloads"
  local tar_file="$dl_cache/$archive"
  local sig_expected stage="" top unix windows f bn got_sha

  bo6_has_gptk4_crossarch || die "Native ARM64 CrossArchitecture requires macOS 27+ and Apple GPTK 4 (with CrossArchitecture.framework)."
  bo6_load_shared_tools
  sil_recover_engine "$eng" || die "Could not recover previous Black Ops 6 CrossArchitecture engine."

  sig_expected=$(bo6_crossarch_engine_sig)
  [[ "$sig_expected" =~ ^[0-9a-f]{64}$ ]] || die "Could not compute Black Ops 6 engine integrity signature."

  if [ -x "$eng/bin/wine" ] &&
     [ -x "$eng/bin/wineserver" ] &&
     [ -f "$eng/.sil-bo6-ca-sig" ] &&
     [ "$(cat "$eng/.sil-bo6-ca-sig" 2>/dev/null || true)" = "$sig_expected" ] &&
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
       sil_ca_engine_layout_ok "$eng" "$home" "$bo6_ca_wine_version" "$bo6_ca_wine_sha256" "$ov"; }; then
    return 0
  fi

  mkdir -p "$home/cache" "$cdir"
  stage=$(mktemp -d "$eng.tmp.XXXXXX") || die "Could not create CrossArchitecture staging folder."
  trap 'if [[ -n "${stage:-}" && "$stage" == "$eng".tmp.?????? ]]; then /bin/rm -rf "$stage"; fi' EXIT

  if declare -F sil_ca_stage_shared_engine >/dev/null 2>&1; then
    if declare -F step >/dev/null 2>&1; then
      step "Staging Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 engine for Black Ops 6"
    fi
    top=$(sil_ca_stage_shared_engine "$home" "$dl_cache/$archive" "$cdir/$archive" \
      "$bo6_ca_wine_url" "$bo6_ca_wine_version" "$bo6_ca_wine_sha256" "$ov" "$stage" \
      "Downloading Native ARM64 Wine Runtime") ||
      die "Failed to download or stage shared ARM64 Wine runtime for Black Ops 6."
    unix="$top/lib/wine/aarch64-unix"
  else
    tar_file=$(sil_ca_ensure_wine_archive "$dl_cache/$archive" "$cdir/$archive" \
      "$bo6_ca_wine_url" "$bo6_ca_wine_sha256" "Downloading Native ARM64 Wine Runtime" "$stage") ||
      die "Failed to download or verify signed ARM64 Wine runtime."

    if declare -F step >/dev/null 2>&1; then
      step "Staging Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 engine for Black Ops 6"
    fi
    /usr/bin/tar -xJf "$tar_file" -C "$stage" || die "Failed to extract ARM64 Wine runtime."
    top=$(find "$stage" -mindepth 1 -maxdepth 1 -type d -print -quit)
    [ -n "$top" ] && [ -d "$top/lib/wine/aarch64-unix/wine.app" ] || die "Extracted ARM64 Wine archive is missing wine.app."

    unix="$top/lib/wine/aarch64-unix"

    # Apply Siliconium's Wine 12 CrossArchitecture overlay, preserving stock SDL2 winebus.so
    # when the overlay's winebus.so lacks SDL2 support (required for controller XInput routing).
    cp -f "$unix/winebus.so" "$stage/winebus.so.stock" 2>/dev/null || true
    /bin/bash "$kit/tools/crossarch-overlay.sh" "$ov" "$top" || die "Failed to apply Siliconium CrossArchitecture overlay."
    sil_ca_restore_sdl_winebus "$top" "$stage/winebus.so.stock"
  fi

  sil_ca_link_gptk4_runtime "$top" "$gdir" || die "Could not stage GPTK 4 modules for Black Ops 6."
  [ -x "$top/bin/wine" ] && [ -x "$top/bin/wineserver" ] && [ -s "$unix/d3d12.so" ] ||
    die "Incomplete Black Ops 6 ARM64 CrossArchitecture runtime."
  printf '%s\n' "$sig_expected" > "$top/.sil-bo6-ca-sig"
  sil_ca_swap_engine "$eng" "$top" .sil-bo6-ca-sig bin/wine ||
    die "Could not finalize CrossArchitecture engine for Black Ops 6."
)

bo6_prepare_engine() {
  bo6_ensure_crossarch_engine "$@"
}

# Start persistent ARM64 wineserver with libmw4-msync-vmmap.dylib injected strictly
# on wineserver only (never exported or inherited by wine or the game).
bo6_start_wineserver() {
  local ws=${1:-"${WINESERVER:-}"}
  local shim="$kit/payload/mw4/libmw4-msync-vmmap.dylib"
  if declare -F sil_ca_start_wineserver >/dev/null 2>&1; then
    sil_ca_start_wineserver "$ws" -p60 "$shim" "${BO6_MSYNC_FIX:-1}" /dev/null || true
    return 0
  fi
  [ -n "$ws" ] && [ -x "$ws" ] || return 0
  if [ "${BO6_MSYNC_FIX:-1}" != "0" ] && [ -f "$shim" ]; then
    DYLD_INSERT_LIBRARIES="$shim" "$ws" -p60 </dev/null >/dev/null 2>&1 || true
  else
    "$ws" -p60 </dev/null >/dev/null 2>&1 || true
  fi
}

bo6_stop_wineserver() {
  local ws=${1:-"${WINESERVER:-}"} wait_pid="" i=0 pfx="${WINEPREFIX:-${bo6_ca_prefix:-}}" pfx_real="" pid="" cwd=""
  if declare -F sil_ca_stop_wineserver >/dev/null 2>&1; then
    sil_ca_stop_wineserver "$ws" 25
    return 0
  fi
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
  if [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ]; then
    pfx_real=$(cd -P -- "$pfx" 2>/dev/null && pwd -P) || pfx_real="$pfx"
    pfx_real=${pfx_real%/}
    if [ -n "$pfx_real" ] && [ "$pfx_real" != "/" ]; then
      for pid in $(/usr/bin/pgrep -if 'winedevice(-ec)?\.exe|plugplay\.exe|explorer\.exe|services\.exe|svchost\.exe|rpcss\.exe|conhost\.exe' 2>/dev/null || true); do
        cwd=$(/usr/sbin/lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1 || true)
        case "$cwd/" in "$pfx_real/"*) kill -KILL "$pid" 2>/dev/null || true ;; esac
      done
    fi
  fi
}

# Keep Documents prefix-local so macOS TCC never blocks configs or saves,
# and reject any Documents symlink pointing outside $HOME/Documents.
bo6_documents() {
  local pfx="${1:-${WINEPREFIX:-${bo6_ca_prefix:-}}}"
  local user docs target
  [ -d "$pfx/drive_c/users" ] && [ ! -L "$pfx/drive_c/users" ] || return 0
  for user in "$pfx/drive_c/users/"*; do
    [ -d "$user" ] && [ ! -L "$user" ] || continue
    case "${user##*/}" in Public|Default|"All Users"|"Default User") continue ;; esac
    docs="$user/Documents"
    if [ -L "$docs" ]; then
      target=$(readlink "$docs" 2>/dev/null || true)
      if [ "$docs" -ef "$HOME/Documents" ] || [ "$target" = "$HOME/Documents" ] || [ "$target" = "$HOME/Documents/" ]; then
        unlink "$docs"
      else
        die "Black Ops 6 Documents symlink points outside the private prefix ($docs)."
      fi
    fi
    mkdir -p "$docs/Call of Duty/players"
    mkdir -p "$user/AppData/Local/Activision/Call of Duty/players"
  done
}

bo6_sync_prefix_modules() {
  local pfx="${1:-${WINEPREFIX:-${bo6_ca_prefix:-}}}"
  local eng="${bo6_ca_engine:-${engine:-$home/cache/bo6-crossarch-engine}}"
  local gdir="${bo6_gptk4_dir:-${gptk:-$home/cache/gptk4}}"
  local sys32="$pfx/drive_c/windows/system32"
  local syswow64="$pfx/drive_c/windows/syswow64"
  local mod_name mod_src dll bn

  bo6_prefix_dirs "$pfx" || die "Unsafe Black Ops 6 Wine prefix layout."
  mkdir -p "$sys32" "$sys32/drivers"

  for mod_name in ci.dll bcrypt.dll winedevice-ec.exe winedevice.exe services.exe \
                  ntoskrnl.exe ntdll.dll kernelbase.dll kernel32.dll win32u.dll winemac.drv; do
    mod_src="$eng/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    bo6_sync_module "$mod_src" "$sys32/$mod_name" ||
      die "Could not synchronize $mod_name in Black Ops 6's ARM64 prefix."
  done
  for mod_name in winebus.sys winehid.sys hidclass.sys hidparse.sys; do
    mod_src="$eng/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    bo6_sync_module "$mod_src" "$sys32/drivers/$mod_name" ||
      die "Could not synchronize drivers/$mod_name in Black Ops 6's ARM64 prefix."
  done
  if [ -d "$syswow64" ] && [ -f "$eng/lib/wine/i386-windows/bcrypt.dll" ]; then
    bo6_sync_module "$eng/lib/wine/i386-windows/bcrypt.dll" "$syswow64/bcrypt.dll" ||
      die "Could not synchronize 32-bit bcrypt.dll in Black Ops 6's ARM64 prefix."
  fi
  for dll in "$gdir/wine/aarch64-windows"/*.dll; do
    [ -f "$dll" ] || continue
    bn=$(basename "$dll")
    [ "$bn" = "nvngx-on-metalfx.dll" ] && continue
    bo6_sync_module "$dll" "$sys32/$bn" ||
      die "Could not synchronize $bn in Black Ops 6's ARM64 prefix."
  done
  if [ -f "$gdir/wine/aarch64-windows/nvngx-on-metalfx.dll" ]; then
    for bn in nvngx.dll _nvngx.dll; do
      bo6_sync_module "$gdir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$sys32/$bn" ||
        die "Could not synchronize $bn in Black Ops 6's ARM64 prefix."
    done
  fi
  if [ -n "${kit:-}" ] && [ -f "$kit/payload/bo6/tar.exe" ]; then
    bo6_sync_module "$kit/payload/bo6/tar.exe" "$sys32/tar.exe" ||
      die "Could not synchronize tar.exe in Black Ops 6's ARM64 prefix."
  fi
}

bo6_setup_prefix() {
  local pfx="${1:-${WINEPREFIX:-${bo6_ca_prefix:-}}}"
  local eng="${bo6_ca_engine:-${engine:-$home/cache/bo6-crossarch-engine}}"
  local wbin="$eng/bin/wine"
  local reg_src="$kit/tools/bo6-arm64.reg"
  local reg_dst="$pfx/drive_c/bo6-arm64.reg"
  local reg_stamp="$pfx/.sil-bo6-ca-reg-sig"
  local reg_sig reg_rc=1 reg_try prefix_fresh=0

  bo6_load_shared_tools
  [ -f "$reg_src" ] && [ ! -L "$reg_src" ] || die "Missing kit/tools/bo6-arm64.reg."
  bo6_prefix_dirs "$pfx" || die "Invalid Black Ops 6 Wine prefix."
  mkdir -p "$pfx" "$home/logs"

  # 1. One-time Wine prefix initialization.
  #    Never pre-start wineserver -p* ahead of wineboot --init on an empty prefix:
  #    doing so causes services.exe to fail with ERROR_DIRECTORY (267) and skip all
  #    22 Wine Windows services (PlugPlay, MountMgr, winebus, winehid). Run with
  #    WINEMSYNC=0 WINEESYNC=0 so the short-lived auto-spawned wineserver avoids
  #    msync's _get_shm() path, then wait cleanly with wineserver -w.
  if [ ! -f "$pfx/system.reg" ] || [ ! -d "$pfx/drive_c/windows/system32" ]; then
    prefix_fresh=1
    if declare -F step >/dev/null 2>&1; then
      step "Preparing isolated Native ARM64 CrossArchitecture prefix for Black Ops 6 (one-time setup)"
    fi
    bo6_stop_wineserver "$WINESERVER"
    WINEMSYNC=0 WINEESYNC=0 WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$wbin" wineboot --init </dev/null > "$home/logs/bo6-crossarch-wineboot.log" 2>&1 ||
      die "Failed to initialize Black Ops 6 CrossArchitecture Wine prefix (see logs/bo6-crossarch-wineboot.log)."
    "$WINESERVER" -w </dev/null >> "$home/logs/bo6-crossarch-wineboot.log" 2>&1 || true
  fi

  bo6_prefix_dirs "$pfx" || die "Unsafe Black Ops 6 Wine prefix layout."
  bo6_documents "$pfx"
  bo6_sync_prefix_modules "$pfx"

  # 1b. Non-destructively self-heal existing prefixes whose services were dropped by
  #     an earlier pre-started wineserver init (healthy prefixes are untouched).
  if [ "$prefix_fresh" = 0 ] && declare -F sil_ca_prefix_needs_service_repair >/dev/null 2>&1 &&
     sil_ca_prefix_needs_service_repair "$pfx"; then
    if declare -F step >/dev/null 2>&1; then
      step "Repairing Black Ops 6 Wine controller services (keeps saves and settings)"
    fi
    sil_ca_repair_prefix_services "$pfx" "$wbin" "$WINESERVER" "$home/logs/bo6-crossarch-wineboot.log" "$reg_stamp" ||
      die "Failed to repair Black Ops 6 Wine controller services (see logs/bo6-crossarch-wineboot.log)."
  fi

  # 2. Import SHA-256 cached CrossArchitecture + Mac Driver + DllOverrides + winebus registry
  if [ -f "$eng/lib/wine/aarch64-unix/ntdll.so" ]; then
    reg_sig=$(sil_digest_files "$reg_src" "$eng/lib/wine/aarch64-unix/ntdll.so") ||
      die "Could not verify Black Ops 6 CrossArchitecture registry files."
  else
    reg_sig=$(sil_digest_files "$reg_src") ||
      die "Could not verify Black Ops 6 CrossArchitecture registry file."
  fi

  if [ "$(cat "$reg_stamp" 2>/dev/null || true)" != "$reg_sig" ]; then
    [ ! -L "$reg_stamp" ] && [ ! -L "$reg_dst" ] || die "Invalid Black Ops 6 registry setup paths."
    bo6_sync_module "$reg_src" "$reg_dst" || die "Could not stage bo6-arm64.reg into prefix."
    bo6_start_wineserver "$WINESERVER"
    for reg_try in 1 2 3; do
      reg_rc=0
      WINEDEBUG="-all,+err" "$wbin" regedit 'C:\bo6-arm64.reg' </dev/null >> "$home/logs/bo6-crossarch-wineboot.log" 2>&1 || reg_rc=$?
      [ "$reg_rc" -eq 0 ] && break
      bo6_stop_wineserver "$WINESERVER"
      sleep 0.5
      bo6_start_wineserver "$WINESERVER"
    done
    rm -f "$reg_dst"
    if [ "$reg_rc" -ne 0 ]; then
      die "Black Ops 6 CrossArchitecture registry setup failed (exit $reg_rc). See logs/bo6-crossarch-wineboot.log."
    fi
    printf '%s\n' "$reg_sig" > "$reg_stamp" || die "Could not save Black Ops 6 registry setup stamp."
    # Restart wineserver cleanly so winebus.sys picks up updated HID/SDL settings
    bo6_stop_wineserver "$WINESERVER"
  fi
  rm -f "$reg_dst"
}
