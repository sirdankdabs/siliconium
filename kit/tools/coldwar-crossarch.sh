# Cold War uses the same verified ARM64 Wine base and overlay as MW2019.
# Only read shared downloads. All updates, setup and recovery are title-local.
if [ -n "${kit:-}" ]; then
  [ -f "$kit/tools/dx12-common.sh" ] && . "$kit/tools/dx12-common.sh"
  [ -f "$kit/tools/dx12-display.sh" ] && . "$kit/tools/dx12-display.sh"
  [ -f "$kit/tools/crossarch-engine.sh" ] && . "$kit/tools/crossarch-engine.sh"
fi

coldwar_macos_version() {
  sil_ca_macos_version COLDWAR_OS_VERSION
}

coldwar_macos_is_27_3_plus() {
  sil_ca_macos_is_27_3_plus "${1:-$(coldwar_macos_version)}"
}

coldwar_os_build() {
  sil_dx12_os_build COLDWAR_OS_BUILD
}

coldwar_gptk4_bin() {
  sil_ca_gptk4_bin "${1:-${gptk:-${home:-}/cache/gptk4}}"
}

coldwar_gptk4_ca_bin() {
  sil_ca_gptk4_ca_bin "${1:-${gptk:-${home:-}/cache/gptk4}}"
}

coldwar_has_metalfx_dll() {
  sil_ca_has_metalfx_dll aarch64-windows "${1:-${gptk:-${home:-}/cache/gptk4}}"
}

coldwar_gptk4_version() {
  sil_ca_gptk4_version "${1:-${gptk:-${home:-}/cache/gptk4}}"
}

coldwar_gptk4_is_older_than_4_0b4() {
  [ "$(sil_ca_gptk4_compare_4_0b4 "${1:-}")" = "older" ]
}

coldwar_gptk4_is_newer_than_4_0b4() {
  [ "$(sil_ca_gptk4_compare_4_0b4 "${1:-}")" = "newer" ]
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

coldwar_norm_mask() {   # <raw_val> [mode: stage|stage3|sbm|compat]
  if ! declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
    if [ -f "${kit:-}/tools/dx12-common.sh" ]; then
      . "$kit/tools/dx12-common.sh"
    elif [ -f "${BASH_SOURCE[0]%/*}/dx12-common.sh" ]; then
      . "${BASH_SOURCE[0]%/*}/dx12-common.sh"
    fi
  fi
  sil_dx12_norm_mask "${1:-}" "${2:-stage}"
}

coldwar_graphics() {
  # Mirror MW2019's ARM64 defaults without reading or saving its preferences.
  local drawables=2 cores fast_ir=0 cpu_brand="" gen="" nan_def=1 rgb32_def=1 rtz_def=1 os_build="" suffix
  local gdir="${gptk:-${home:-}/cache/gptk4}"
  local m4_opt_dylib="" eff_stage_bc=0 eff_sbm_tag="" eff_snm_tag="" raw_rm="" raw_ffn="" raw_snm=""
  local raw_rgb32="" raw_rtz=""
  local mem_bytes="" gfx_mem_gb="" raw_vram_mb="" vram_is_auto=0
  if [ -n "${coldwar_auto_vram_mb:-}" ] && [ "${SIL_VRAM_BUDGET_MB:-}" = "$coldwar_auto_vram_mb" ]; then
    unset SIL_VRAM_BUDGET_MB
  fi
  if [ -n "${coldwar_auto_rtz:-}" ] && [ "${D3DM_FORCE_RTZ_TEXWRITE:-}" = "$coldwar_auto_rtz" ]; then
    unset D3DM_FORCE_RTZ_TEXWRITE
  fi
  if [ -n "${coldwar_auto_rgb32:-}" ] && [ "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}" = "$coldwar_auto_rgb32" ]; then
    unset D3DM_SUPPORT_RGB32_TYPED_BUFFERS
  fi
  if [ -n "${coldwar_auto_cap_fix:-}" ] && [ "${SIL_CAP_FIX:-}" = "$coldwar_auto_cap_fix" ]; then
    unset SIL_CAP_FIX
  fi
  coldwar_metalfx_degraded=0
  coldwar_eff_m4opt=0
  coldwar_eff_cap_fix=0
  coldwar_eff_rm=""
  coldwar_eff_vram_cap=""
  coldwar_auto_vram_mb=""
  coldwar_auto_rtz=""
  coldwar_auto_rgb32=""
  coldwar_auto_cap_fix=""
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
  if [ "${COLDWAR_D3DM_FAST_IR:-0}" = 1 ]; then
    fast_ir=1
    nan_def=0
    rgb32_def=0
    rtz_def=0
  fi
  if [ "$fast_ir" = 1 ]; then
    export D3DM_BOUNDS_CHECK="${COLDWAR_D3DM_BOUNDS_CHECK:-0}"
    export D3DM_SAMPLE_NAN_TO_ZERO="${COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO:-${CW_D3DM_SAMPLE_NAN_TO_ZERO:-0}}"
    export D3DM_FLUSH_POS_INF_TO_NAN="${COLDWAR_D3DM_FLUSH_POS_INF_TO_NAN:-${CW_D3DM_FLUSH_POS_INF_TO_NAN:-0}}"
    export D3DM_POSITION_INVARIANCE="${COLDWAR_D3DM_POSITION_INVARIANCE:-0}"
  else
    # Safe Metal 4 HDR/Water Safety Triad for Cold War across all Apple Silicon M1-M5+:
    # - Keep bounds checking ON for Metal heap safety (CS-only via SIL_BC_STAGE_MASK=0x100).
    # - Enable D3DM_SAMPLE_NAN_TO_ZERO=1 and D3DM_FLUSH_POS_INF_TO_NAN=1 on ALL M1-M5+,
    #   preserving Apple full-stage sample-NaN zeroing on M1-M4 and M5+ HW guard
    #   (SIL_SAMPLE_NAN_STAGE_MASK unset by default; opt-in via COLDWAR_SAMPLE_NAN_STAGE_MASK).
    # - Enable D3DM_FORCE_RTZ_TEXWRITE=1 across M1-M5+ to stop FP16/R11G11B10F +Inf -> NaN
    #   bloom/water/fire explosions (HW RTZ on Apple7/8).
    # - Enable D3DM_SUPPORT_RGB32_TYPED_BUFFERS=1 across M1-M5+.
    # - Keep D3DMetal's built-in gotg.exe profile for low-cost fragment-output NaN flushing.
    export D3DM_BOUNDS_CHECK="${COLDWAR_D3DM_BOUNDS_CHECK:-1}"
    export D3DM_SAMPLE_NAN_TO_ZERO="${COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO:-${CW_D3DM_SAMPLE_NAN_TO_ZERO:-$nan_def}}"
    export D3DM_FLUSH_POS_INF_TO_NAN="${COLDWAR_D3DM_FLUSH_POS_INF_TO_NAN:-${CW_D3DM_FLUSH_POS_INF_TO_NAN:-$nan_def}}"
    export D3DM_POSITION_INVARIANCE="${COLDWAR_D3DM_POSITION_INVARIANCE:-0}"
  fi
  raw_rgb32="${COLDWAR_D3DM_RGB32_TYPED_BUFFERS:-${CW_D3DM_RGB32_TYPED_BUFFERS:-${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}}}"
  case "$raw_rgb32" in
    0|1)
      export D3DM_SUPPORT_RGB32_TYPED_BUFFERS="$raw_rgb32"
      ;;
    *)
      export D3DM_SUPPORT_RGB32_TYPED_BUFFERS="$rgb32_def"
      coldwar_auto_rgb32="$rgb32_def"
      ;;
  esac
  raw_rtz="${COLDWAR_D3DM_FORCE_RTZ_TEXWRITE:-${CW_D3DM_FORCE_RTZ_TEXWRITE:-${D3DM_FORCE_RTZ_TEXWRITE:-}}}"
  case "$raw_rtz" in
    0|1)
      export D3DM_FORCE_RTZ_TEXWRITE="$raw_rtz"
      ;;
    off|OFF|unset|UNSET)
      unset D3DM_FORCE_RTZ_TEXWRITE
      ;;
    *)
      if [ "$rtz_def" = 1 ]; then
        export D3DM_FORCE_RTZ_TEXWRITE=1
        coldwar_auto_rtz=1
      else
        unset D3DM_FORCE_RTZ_TEXWRITE
      fi
      ;;
  esac
  # Shared Metal 4 optimizer interposer (libdx12-metal4-opt-arm64.dylib):
  #   - Per-stage D3DM_BOUNDS_CHECK (SIL_BC_STAGE_MASK=0x100 = Compute-only bc=1,
  #     Graphics bc=0; opt-out COLDWAR_STAGE_BC=0 / SIL_STAGE_BC=0 / COLDWAR_METAL4_OPT=0).
  #   - Per-stage sample NaN override (SIL_SAMPLE_NAN_STAGE_MASK unset by default to preserve
  #     Apple full-stage sample-NaN zeroing on M1-M4 and M5+ HW guard; opt-in via
  #     COLDWAR_SAMPLE_NAN_STAGE_MASK=<mask> / CW_SAMPLE_NAN_STAGE_MASK=<mask>).
  #   - MetalFX reactiveMaskMode=0 (opt-out COLDWAR_MTLFX_REACTIVE_MODE=2|off).
  m4_opt_dylib="${kit:+${kit}/payload/dx12/libdx12-metal4-opt-arm64.dylib}"
  if [ "${COLDWAR_METAL4_OPT:-1}" != 0 ] && [ "${SIL_METAL4_OPT:-1}" != 0 ] &&
     [ -n "$m4_opt_dylib" ] && [ -f "$m4_opt_dylib" ]; then
    coldwar_eff_m4opt=1
    raw_ffn="${COLDWAR_IR_FLUSH_FRAG_NAN:-${SIL_IR_FLUSH_FRAG_NAN:-}}"
    case "$raw_ffn" in
      0|1) export SIL_IR_FLUSH_FRAG_NAN="$raw_ffn" ;;
      *)   unset SIL_IR_FLUSH_FRAG_NAN ;;
    esac
    if [ "${D3DM_BOUNDS_CHECK:-1}" = 1 ] && [ "${COLDWAR_STAGE_BC:-${SIL_STAGE_BC:-1}}" != 0 ]; then
      eff_stage_bc=1
      export SIL_BC_STAGE_MASK="${COLDWAR_BC_STAGE_MASK:-${SIL_BC_STAGE_MASK:-0x100}}"
      eff_sbm_tag=$(coldwar_norm_mask "$SIL_BC_STAGE_MASK" sbm)
      [ -n "$eff_sbm_tag" ] || eff_sbm_tag="100"
    else
      unset SIL_BC_STAGE_MASK
    fi
    raw_snm="${COLDWAR_SAMPLE_NAN_STAGE_MASK:-${CW_SAMPLE_NAN_STAGE_MASK:-${SIL_SAMPLE_NAN_STAGE_MASK:-}}}"
    case "$raw_snm" in
      ""|off|OFF|unset|UNSET|auto|AUTO|disabled|DISABLED)
        unset SIL_SAMPLE_NAN_STAGE_MASK
        ;;
      *)
        export SIL_SAMPLE_NAN_STAGE_MASK="$raw_snm"
        eff_snm_tag=$(coldwar_norm_mask "$SIL_SAMPLE_NAN_STAGE_MASK" stage3)
        ;;
    esac
    if [ "${D3DM_ENABLE_METALFX:-0}" = 1 ]; then
      raw_rm="${COLDWAR_MTLFX_REACTIVE_MODE:-${SIL_MTLFX_REACTIVE_MODE:-0}}"
      case "$raw_rm" in
        0|1)
          coldwar_eff_rm="$raw_rm"
          export SIL_MTLFX_REACTIVE_MODE="$coldwar_eff_rm"
          ;;
        auto|AUTO)
          coldwar_eff_rm="0"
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
    if [ -n "${COLDWAR_VRAM_BUDGET_MB:-}" ]; then
      raw_vram_mb="$COLDWAR_VRAM_BUDGET_MB"
    elif [ -n "${CW_VRAM_BUDGET_MB:-}" ]; then
      raw_vram_mb="$CW_VRAM_BUDGET_MB"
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
          coldwar_eff_vram_cap="$raw_vram_mb"
          export SIL_VRAM_BUDGET_MB="$coldwar_eff_vram_cap"
          [ "$vram_is_auto" = 1 ] && coldwar_auto_vram_mb="$coldwar_eff_vram_cap"
        else
          unset SIL_VRAM_BUDGET_MB
        fi
        ;;
    esac
  else
    unset SIL_BC_STAGE_MASK SIL_SAMPLE_NAN_STAGE_MASK SIL_MTLFX_REACTIVE_MODE SIL_VRAM_BUDGET_MB SIL_IR_FLUSH_FRAG_NAN
  fi
  # Hook 7 (SIL_CAP_FIX=1): real MTLDevice feature caps (independent of COLDWAR_METAL4_OPT;
  # opt-out COLDWAR_CAP_FIX=0 / CW_CAP_FIX=0 / SIL_CAP_FIX=0; zero cache suffix churn).
  # Cold War has 0 eft_w3d shaders so SIL_EFT_W3D_FIX stays strictly disabled (0, no .eft1).
  local had_sil_cap=0
  [ -n "${SIL_CAP_FIX+x}" ] && had_sil_cap=1
  if [ -n "$m4_opt_dylib" ] && [ -f "$m4_opt_dylib" ]; then
    local raw_cap_fix="${COLDWAR_CAP_FIX:-${CW_CAP_FIX:-${SIL_CAP_FIX:-1}}}"
    case "$raw_cap_fix" in
      0|off|OFF|disabled|DISABLED) coldwar_eff_cap_fix=0 ;;
      *)                           coldwar_eff_cap_fix=1 ;;
    esac
    export SIL_CAP_FIX="$coldwar_eff_cap_fix"
    [ "$had_sil_cap" = 0 ] && coldwar_auto_cap_fix="$coldwar_eff_cap_fix"
  else
    coldwar_eff_cap_fix=0
    [ "$had_sil_cap" = 0 ] && coldwar_auto_cap_fix=0
    export SIL_CAP_FIX=0
  fi
  export SIL_EFT_W3D_FIX=0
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
  if [ "$eff_stage_bc" = 1 ]; then
    suffix="${suffix}.sbm${eff_sbm_tag}"
  fi
  if [ "${D3DM_SAMPLE_NAN_TO_ZERO:-0}" != 0 ]; then
    suffix="${suffix}.snan1"
  fi
  if [ "${D3DM_FLUSH_POS_INF_TO_NAN:-0}" != 0 ]; then
    suffix="${suffix}.fnan1"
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
  [ -n "${AIR_DISCARD_FRAGMENT_NORETURN:-}" ] && suffix="${suffix}.air1"
  [ -n "${METALFE_EARLY_REASSOCIATE:-}" ] && suffix="${suffix}.reassoc1"
  [ -n "${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-}" ] && suffix="${suffix}.hoist1"
  if [ -n "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}" ]; then
    suffix="${suffix}.rgb${D3DM_SUPPORT_RGB32_TYPED_BUFFERS}"
  fi
  case "${D3DM_FORCE_RTZ_TEXWRITE:-}" in 0|1) suffix="${suffix}.rtz${D3DM_FORCE_RTZ_TEXWRITE}" ;; esac
  case "${D3DM_MIN_LOD_CLAMP:-}" in 0|1) suffix="${suffix}.mlc${D3DM_MIN_LOD_CLAMP}" ;; esac
  case "${D3DM_LOD_BIAS:-}" in 0|1) suffix="${suffix}.ldb${D3DM_LOD_BIAS}" ;; esac
  if [ "$coldwar_eff_m4opt" = 1 ]; then
    if [ -n "$eff_snm_tag" ]; then
      suffix="${suffix}.snm${eff_snm_tag}"
    fi
    case "${SIL_IR_UNALIGNED_TYPED:-}" in 0|1) suffix="${suffix}.uat${SIL_IR_UNALIGNED_TYPED}" ;; esac
    case "${SIL_IR_REDUCE_SINCOS:-}" in 0|1) suffix="${suffix}.rsc${SIL_IR_REDUCE_SINCOS}" ;; esac
    case "${SIL_IR_FLOAT_TO_UNORM:-}" in 0|1) suffix="${suffix}.ftu${SIL_IR_FLOAT_TO_UNORM}" ;; esac
    case "${SIL_IR_FLUSH_FRAG_NAN:-}" in 0|1) suffix="${suffix}.ffn${SIL_IR_FLUSH_FRAG_NAN}" ;; esac
    if [ -n "${SIL_IR_COHERENT_MASK:-}" ]; then
      local eff_coh_tag=""
      eff_coh_tag=$(coldwar_norm_mask "$SIL_IR_COHERENT_MASK" stage)
      [ -n "$eff_coh_tag" ] && suffix="${suffix}.coh${eff_coh_tag}"
    fi
    if [ -n "${SIL_IR_COMPAT_CLEAR_MASK:-}" ]; then
      local eff_cm_tag=""
      eff_cm_tag=$(coldwar_norm_mask "$SIL_IR_COMPAT_CLEAR_MASK" compat)
      if [ -n "$eff_cm_tag" ] && [ "$eff_cm_tag" != "0" ]; then
        suffix="${suffix}.cm${eff_cm_tag}"
        if [ -n "${SIL_IR_COMPAT_STAGE_MASK:-}" ]; then
          local eff_cms_tag=""
          eff_cms_tag=$(coldwar_norm_mask "$SIL_IR_COMPAT_STAGE_MASK" stage3)
          case "$eff_cms_tag" in
            ""|1fe) ;;
            *) suffix="${suffix}.cms${eff_cms_tag}" ;;
          esac
        fi
      fi
    fi
  fi
  os_build=$(coldwar_os_build)
  if [ -n "$os_build" ]; then
    suffix="${suffix}.os${os_build}"
  fi
  export DIRHELPER_USER_DIR_SUFFIX="$suffix"
}

coldwar_controllers() {
  declare -F sil_ca_setup_controller_env >/dev/null 2>&1 || . "$kit/tools/crossarch-controllers.sh"
  sil_ca_setup_controller_env
}

coldwar_engine_sig() {
  local digest="${1:-$SIL_CA_WINE_SHA256}"
  local gdir="${gptk:-${home:-}/cache/gptk4}"
  local ov="${overlay:-${kit:-}/payload/bo7/crossarch-overlay.tar.xz}"
  local ca_bin="" f header sig_files=()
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
  header=$(printf 'coldwar-arm64-v2\n%s\n' "$digest"; cat "$gdir/VERSION" 2>/dev/null || true)
  sil_ca_engine_sig "${header}"$'\n' "${sig_files[@]}"
}

coldwar_prepare_engine() (
  set -euo pipefail
  local version="$SIL_CA_WINE_VERSION" digest="$SIL_CA_WINE_SHA256" url="$SIL_CA_WINE_URL"
  local archive="$version.tar.xz" stage="" top unix name f signature extra_ok=1
  local source=""
  . "$kit/tools/crossarch-controllers.sh"
  sil_ca_recover_engine "$engine"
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
     cmp -s "$engine/lib/wine/aarch64-windows/d3d12.dll" "$gptk/wine/aarch64-windows/d3d12.dll" &&
     { [ ! -f "$engine/lib/wine/aarch64-unix/winebus.so" ] || sil_ca_winebus_has_sdl "$engine"; } &&
     { ! declare -F sil_ca_engine_layout_ok >/dev/null 2>&1 ||
       sil_ca_engine_layout_ok "$engine" "$home" "$version" "$digest" "$overlay"; }; then
    return 0
  fi
  stage=$(mktemp -d "$engine.tmp.XXXXXX")
  trap 'if [[ -n $stage && $stage == "$engine".tmp.?????? ]]; then /bin/rm -rf "$stage"; fi' EXIT
  if declare -F sil_ca_stage_shared_engine >/dev/null 2>&1; then
    echo "==> Preparing Wine ARM64 and Apple GPTK 4 for Cold War"
    top=$(sil_ca_stage_shared_engine "$home" "$home/cache/bo7-crossarch-downloads/$archive" "$cache/$archive" \
      "$url" "$version" "$digest" "$overlay" "$stage" "Downloading Wine ARM64 for Cold War") ||
      die "Cannot download or stage Wine ARM64."
    unix="$top/lib/wine/aarch64-unix"
  else
    source=$(sil_ca_ensure_wine_archive "$home/cache/bo7-crossarch-downloads/$archive" "$cache/$archive" \
      "$url" "$digest" "Downloading Wine ARM64 for Cold War" "$stage") ||
      die "Cannot download or verify Wine ARM64."
    echo "==> Preparing Wine ARM64 and Apple GPTK 4 for Cold War"
    /usr/bin/tar -xJf "$source" -C "$stage"
    top=$(find "$stage" -mindepth 1 -maxdepth 1 -type d -print -quit)
    [ -n "$top" ] && [ -d "$top/lib/wine/aarch64-unix/wine.app" ] || die "Invalid Wine ARM64 package."
    unix="$top/lib/wine/aarch64-unix"
    cp "$unix/winebus.so" "$stage/winebus.stock"
    /bin/bash "$kit/tools/crossarch-overlay.sh" "$overlay" "$top"
    sil_ca_restore_sdl_winebus "$top" "$stage/winebus.stock"
  fi
  sil_ca_link_gptk4_runtime "$top" "$gptk" || die "Could not stage GPTK 4 modules for Cold War."
  [ -x "$top/bin/wineserver" ] && [ -s "$unix/d3d12.so" ] || die "Incomplete Cold War ARM64 runtime."
  printf '%s\n' "$signature" > "$top/.sil-coldwar-arm64"
  sil_ca_swap_engine "$engine" "$top" .sil-coldwar-arm64 bin/wine
)

coldwar_server() {
  # Same Wine 12 msync recovery as MW19/MW4. Only the private wineserver
  # receives the recovery library. It is never inherited by game or manager.
  # Redirect wineserver stderr to /dev/null by default (matching MW4/BO6/BO7)
  # so repeated msync pool warnings cannot spam multi-GB logs; opt-in via
  # COLDWAR_MSYNC_LOG=1 to log to $log.
  local recovery="$kit/payload/mw4/libmw4-msync-vmmap.dylib"
  local ws_log="/dev/null" mlog=""
  if [ "${COLDWAR_MSYNC_LOG:-0}" = 1 ]; then
    ws_log="${log:-/dev/null}"
    mlog="1"
  fi
  local rc=0
  sil_ca_start_wineserver "$WINESERVER" -p5 "$recovery" "${COLDWAR_MSYNC_FIX:-1}" "$ws_log" "$mlog" || rc=$?
  # The per-prefix server already running for T9 returns 2.
  case "$rc" in 0|2) cw_server_started=1 ;; *) die "Could not start Cold War's Wine server." ;; esac
}

coldwar_stop_wineserver() {
  sil_ca_stop_wineserver "${1:-${WINESERVER:-}}" "${COLDWAR_WS_STOP_TICKS:-25}"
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
    if [ "${cw_steam_mode:-0}" != 1 ]; then
      source="$HOME/Documents/Call Of Duty Black Ops Cold War/player/config.ini"
      dest="$docs/Call Of Duty Black Ops Cold War"
      if [ ! -L "$home/prefix-coldwar-native" ] && [ -f "$home/prefix-coldwar-native/system.reg" ] &&
         [ ! -L "$HOME/Documents/Call Of Duty Black Ops Cold War" ] && [ ! -L "${source%/*}" ] && [ ! -e "$dest" ] &&
         [ ! -L "$dest" ] && [ -s "$source" ] && [ -f "$source" ] && [ ! -L "$source" ]; then
        mkdir "$dest"
        mkdir "$dest/player"
        cp -n "$source" "$dest/player/config.ini" || echo "==> Cold War will create a new local configuration."
      fi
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
  if [ "${cw_steam_mode:-0}" = 1 ] && [ -n "${cw_steam_user:-}" ] && [ -d "$drive/users" ] && [ ! -L "$drive/users" ]; then
    [ ! -L "$drive/users/$cw_steam_user" ] || die "Invalid Steam user link in Cold War Steam prefix."
    mkdir -p "$drive/users/$cw_steam_user"
  fi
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
