#!/bin/bash
# Offline unit tests for BO6 hardware-decoupled profile/config tuning and
# D3DMetal 4 graphics flags (bo6-profile.sh & bo6-crossarch.sh).
# Uses disposable temp directories and synthetic configs only.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
kit=${KIT:-$root/kit}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

for f in "$kit/tools/bo6-profile.sh" "$kit/tools/bo6-crossarch.sh" "$kit/bo6.sh" "$kit/tools/bo6-arm64.reg"; do
  [ -f "$f" ] || fail "missing file: $f"
done
/bin/bash -n "$kit/tools/bo6-profile.sh"
/bin/bash -n "$kit/tools/bo6-crossarch.sh"
/bin/bash -n "$kit/bo6.sh"

# 0. Forbidden non-existent cvars must NEVER appear in BO6 kit files
for bad in VideoMemoryScaleMP DLSSPerfModeMP FSR3FrameInterpolation ScreenSpaceReflections ShadingQuality TerrainQuality SpotCache OnDemandTextureStreaming; do
  if grep -rnE "\b${bad}\b" "$kit/bo6.sh" "$kit/tools/bo6-profile.sh" "$kit/tools/bo6-crossarch.sh" >/dev/null 2>&1; then
    fail "forbidden non-existent BO6 cvar '$bad' found in kit sources"
  fi
done
pass "zero forbidden non-existent cvars in BO6 kit sources"

export SIL_HOME="$tmp/sil"
home="$SIL_HOME"
mkdir -p "$home/logs"

. "$kit/tools/bo6-crossarch.sh"
. "$kit/tools/bo6-profile.sh"

# Mock displaymode helper
mock_dm="$tmp/mock-displaymode"
cat > "$mock_dm" <<'DM'
#!/bin/bash
case "${1:-}" in
  current) echo "${MOCK_CUR_RES:-2560 1440 120}" ;;
  plan)
    if [ "${MOCK_PLAN_NONE:-0}" = 1 ]; then
      echo "$2 $3 120 none $2 $3"
    else
      echo "$2 $3 120 1x $2 $3"
    fi
    ;;
esac
DM
chmod +x "$mock_dm"
export SIL_DISPLAYMODE_BIN="$mock_dm"

sw_vers() {
  echo "${MOCK_MACOS:-27.2.1}"
}
sysctl() {
  case "${2:-}" in
    machdep.cpu.brand_string) echo "${MOCK_CPU:-Apple M1 Pro}" ;;
    hw.memsize) echo "${MOCK_MEM:-17179869184}" ;;
    hw.perflevel0.physicalcpu) echo "${MOCK_PCORES:-8}" ;;
    *) return 1 ;;
  esac
}
ioreg() { printf '"gpu-core-count" = %s\n' "${MOCK_GPU:-16}"; }

unset DISPLAY_MODE STEAM_BO6_DISPLAY_MODE BO6_DISPLAY_MODE BO6_RES BO6_WORKERS BO6_VRAM_SCALE \
      BO6_D3DM_MTL4 BO6_METALFX BO6_DLSS_FG BO6_CA_DRAWABLES BO6_MAX_DRAWABLES \
      BO6_D3DM_FAST_IR BO6_D3DM_BOUNDS_CHECK BO6_D3DM_SAMPLE_NAN_TO_ZERO BO6_D3DM_FLUSH_POS_INF_TO_NAN \
      BO6_D3DM_RGB32_TYPED_BUFFERS D3DM_SUPPORT_RGB32_TYPED_BUFFERS \
      BO6_D3DM_FORCE_RTZ_TEXWRITE D3DM_FORCE_RTZ_TEXWRITE \
      BO6_SAMPLE_NAN_STAGE_MASK SIL_SAMPLE_NAN_STAGE_MASK \
      BO6_D3DM_POSITION_INVARIANCE BO6_D3DM_EXE_OVERRIDE BO6_FLUSH_FRAG_NAN BO6_SKIP_TESS \
      BO6_AIR_DISCARD_NORETURN BO6_METALFE_REASSOCIATE BO6_AGX3_HOIST BO6_CACHE_SUFFIX \
      BO6_PERF_TUNE BO6_REFLECTION_STAGES MOCK_CUR_RES MOCK_PLAN_NONE MOCK_MACOS

GB=1073741824

# 1. Hardware-decoupled RAM + GPU tiering & D3DMetal 4 defaults across M1/M2/M3/M4 & 8/16/32/64 GB

# 1a. M1 8GB (8GPU, 4P): low-RAM cap keeps 0.45 VRAM + Small VT + Medium Quality + aniso 8x + Maximum Performance
MOCK_CPU="Apple M1" MOCK_MEM=$((8*GB)) MOCK_PCORES=4 MOCK_GPU=8 bo6_plan_display
MOCK_CPU="Apple M1" bo6_graphics
[ "$gpu_tier/$gpu_score/$workers/$gpu_upload_heaps/$vram_scale/$vt_mem_mode/$tex_qual/$model_q/$shadow_q/$dlss_mode/$tex_filter/$ssr_q/$target_res" = "1/80/3/false/0.450000/Small/2/Medium Quality/Very_Low/Maximum Performance/aniso 8x/Off/1920 1080" ] || \
  fail "M1 8GB mismatch: $gpu_tier/$gpu_score/$workers/$gpu_upload_heaps/$vram_scale/$vt_mem_mode/$tex_qual/$model_q/$shadow_q/$dlss_mode/$tex_filter/$ssr_q/$target_res"
[ "$WINE_METAL_MAX_DRAWABLES/$D3DM_MTL4/$D3DM_ENABLE_METALFX/$D3DM_BOUNDS_CHECK/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/${D3DM_FORCE_RTZ_TEXWRITE-<unset>}" = "3/1/1/1/1/1/1/1" ] || \
  fail "M1 8GB graphics mismatch: $WINE_METAL_MAX_DRAWABLES/$D3DM_MTL4/$D3DM_ENABLE_METALFX/$D3DM_BOUNDS_CHECK/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/${D3DM_FORCE_RTZ_TEXWRITE-<unset>}"

# 1a2. M1 16GB (8GPU, 4P, gpu_score=80 < 140 -> Maximum Performance + Very_Low shadows, 0.48 VRAM + Medium VT + High Quality + aniso 16x)
MOCK_CPU="Apple M1" MOCK_MEM=$((16*GB)) MOCK_PCORES=4 MOCK_GPU=8 bo6_plan_display
[ "$gpu_tier/$gpu_score/$vram_scale/$vt_mem_mode/$tex_qual/$model_q/$shadow_q/$dlss_mode/$tex_filter/$ssr_q" = "1/80/0.480000/Medium/1/High Quality/Very_Low/Maximum Performance/aniso 16x/Off" ] || \
  fail "M1 16GB mismatch: $gpu_tier/$gpu_score/$vram_scale/$vt_mem_mode/$tex_qual/$model_q/$shadow_q/$dlss_mode/$tex_filter/$ssr_q"

# 1b. M1 Pro 16GB (16GPU, 8P, gpu_score=160 >= 140 -> 0.48 VRAM + Medium VT + Balanced + High Quality + Low shadows + aniso 16x)
MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((16*GB)) MOCK_PCORES=8 MOCK_GPU=16 bo6_plan_display
MOCK_CPU="Apple M1 Pro" bo6_graphics
[ "$gpu_tier/$gpu_score/$workers/$gpu_upload_heaps/$vram_scale/$vt_mem_mode/$tex_qual/$model_q/$shadow_q/$dlss_mode/$tex_filter/$ssr_q/$target_res" = "1/160/6/false/0.480000/Medium/1/High Quality/Low/Balanced/aniso 16x/Off/1920 1080" ] || \
  fail "M1 Pro 16GB mismatch: $gpu_tier/$gpu_score/$workers/$gpu_upload_heaps/$vram_scale/$vt_mem_mode/$tex_qual/$model_q/$shadow_q/$dlss_mode/$tex_filter/$ssr_q/$target_res"
[ "$WINE_METAL_MAX_DRAWABLES/$D3DM_MTL4/$D3DM_ENABLE_METALFX/$D3DM_BOUNDS_CHECK/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_EXE_OVERRIDE/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/${D3DM_FORCE_RTZ_TEXWRITE-<unset>}" = "3/1/1/1/1/1/gotg.exe/1/1" ] || \
  fail "M1 Pro 16GB graphics mismatch"
sbm_part=""
snm_part=""
if [ -f "$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib" ]; then
  sbm_part=".sbm100"
  [ "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}" = "<unset>" ] || fail "M1 Pro must leave SIL_SAMPLE_NAN_STAGE_MASK unset (full-stage Apple guard)"
fi
[ "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.bo6.crossarch.mtl1.bc1${sbm_part}.snan1.fnan1.rgb1.rtz1${snm_part}" ] || \
  fail "M1 Pro 16GB cache suffix mismatch: $DIRHELPER_USER_DIR_SUFFIX"
[ -z "${AIR_DISCARD_FRAGMENT_NORETURN:-}${METALFE_EARLY_REASSOCIATE:-}${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-}" ] || \
  fail "LLVM/AIR experimental vars should be unset by default"

# 1c. M2 Pro 16GB (19GPU, 8P, gpu_score=228 >= 140 -> 0.48 VRAM + Medium VT + Balanced + Low shadows + aniso 16x)
MOCK_CPU="Apple M2 Pro" MOCK_MEM=$((16*GB)) MOCK_PCORES=8 MOCK_GPU=19 bo6_plan_display
MOCK_CPU="Apple M2 Pro" bo6_graphics
[ "$gpu_tier/$workers/$vram_scale/$vt_mem_mode/$model_q/$shadow_q/$dlss_mode/$tex_filter/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/$D3DM_FORCE_RTZ_TEXWRITE" = "1/6/0.480000/Medium/High Quality/Low/Balanced/aniso 16x/1/1/1/1" ] || \
  fail "M2 Pro 16GB mismatch"

# 1d. M3 Pro 16GB (18GPU, 6P) - decoupled: Tier 2 GPU (1440p, Maximum Quality, Medium shadows, aniso 16x) + 16GB zero-swap cap + M3 nan=1,1 + rtz=1 + rgb32=1
MOCK_CPU="Apple M3 Pro" MOCK_MEM=$((16*GB)) MOCK_PCORES=6 MOCK_GPU=18 bo6_plan_display
MOCK_CPU="Apple M3 Pro" bo6_graphics
[ "$gpu_tier/$workers/$vram_scale/$vt_mem_mode/$model_q/$shadow_q/$dlss_mode/$tex_filter/$ssr_q/$vol_q/$target_res" = "2/4/0.480000/Medium/High Quality/Medium/Maximum Quality/aniso 16x/Off/QUALITY_LOW/2560 1440" ] || \
  fail "M3 Pro 16GB decoupled mismatch: $gpu_tier/$workers/$vram_scale/$vt_mem_mode/$model_q/$shadow_q/$dlss_mode/$tex_filter/$ssr_q/$vol_q/$target_res"
[ "$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$DIRHELPER_USER_DIR_SUFFIX" = "1/1/io.siliconium.bo6.crossarch.mtl1.bc1${sbm_part}.snan1.fnan1.rgb1.rtz1${snm_part}" ] || \
  fail "M3 Pro nan/cache mismatch: $D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$DIRHELPER_USER_DIR_SUFFIX"

# 1d2. M4 Pro 24GB (20GPU, 10P) - 24GB unlocks Large VT + TextureQuality=0 + 0.60 VRAM
MOCK_CPU="Apple M4 Pro" MOCK_MEM=$((24*GB)) MOCK_PCORES=10 MOCK_GPU=20 bo6_plan_display
[ "$gpu_tier/$workers/$vram_scale/$vt_mem_mode/$tex_qual/$dlss_mode/$ssr_q/$target_res" = "2/7/0.600000/Large/0/Maximum Quality/Off/2560 1440" ] || \
  fail "M4 Pro 24GB mismatch: $gpu_tier/$workers/$vram_scale/$vt_mem_mode/$tex_qual/$dlss_mode/$ssr_q/$target_res"

# 1e. M1 Pro 32GB (16GPU, 8P) - decoupled: extra RAM raises VRAM/VT/Tex0 while T1 GPU keeps 1080p, Balanced, and universal M1 nan=1,1 + rtz=1 + rgb32=1
MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((32*GB)) MOCK_PCORES=8 MOCK_GPU=16 bo6_plan_display
MOCK_CPU="Apple M1 Pro" bo6_graphics
[ "$gpu_tier/$vram_scale/$vt_mem_mode/$tex_qual/$model_q/$shadow_q/$dlss_mode/$tex_filter/$ssr_q/$target_res/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN" = "1/0.680000/Large/0/High Quality/Low/Balanced/aniso 16x/Off/1920 1080/1/1" ] || \
  fail "M1 Pro 32GB decoupled mismatch"

# 1f. M3 Max 32GB (30GPU, 10P) - Tier 3 + High/Ultra textures + Medium shadows + SSR Off + Maximum Quality + aniso 16x
MOCK_CPU="Apple M3 Max" MOCK_MEM=$((32*GB)) MOCK_PCORES=10 MOCK_GPU=30 bo6_plan_display
MOCK_CPU="Apple M3 Max" bo6_graphics
[ "$gpu_tier/$workers/$vram_scale/$vt_mem_mode/$tex_qual/$model_q/$shadow_q/$dlss_mode/$tex_filter/$ssr_q/$target_res/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN" = "3/7/0.680000/Large/0/High Quality/Medium/Maximum Quality/aniso 16x/Off/2560 1440/1/1" ] || \
  fail "M3 Max 32GB mismatch"

# 1g. M4 Max 64GB (40GPU, 12P) on 4K display - Tier 4 4K 1x + High shadows + SSR Off + Maximum Quality + aniso 16x
MOCK_CUR_RES="3840 2160 120" MOCK_CPU="Apple M4 Max" MOCK_MEM=$((64*GB)) MOCK_PCORES=12 MOCK_GPU=40 bo6_plan_display
MOCK_CPU="Apple M4 Max" bo6_graphics
[ "$gpu_tier/$workers/$vram_scale/$vt_mem_mode/$tex_qual/$model_q/$shadow_q/$dlss_mode/$tex_filter/$ssr_q/$target_res/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN" = "4/8/0.800000/Large/0/High Quality/High/Maximum Quality/aniso 16x/Off/3840 2160/1/1" ] || \
  fail "M4 Max 64GB mismatch"

# 1h. M5 Max 64GB (40GPU, 12P) - Apple10+ keeps nan=1,1 + rtz=1 + rgb32=1 + SSR Off while leaving SIL_SAMPLE_NAN_STAGE_MASK unset
MOCK_CUR_RES="3840 2160 120" MOCK_CPU="Apple M5 Max" MOCK_MEM=$((64*GB)) MOCK_PCORES=12 MOCK_GPU=40 bo6_plan_display
MOCK_CPU="Apple M5 Max" bo6_graphics
[ "$gpu_tier/$ssr_q/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/$D3DM_FORCE_RTZ_TEXWRITE/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "4/Off/1/1/1/1/<unset>/io.siliconium.bo6.crossarch.mtl1.bc1${sbm_part}.snan1.fnan1.rgb1.rtz1" ] || \
  fail "M5 Max 64GB mismatch: $gpu_tier/$ssr_q/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/$D3DM_FORCE_RTZ_TEXWRITE/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX"
pass "hardware-decoupled RAM + GPU tiering across 8/16/32/64 GB and M1/M2/M3/M4/M5 (SSR=Off all tiers, M1-M5 full-stage nan=1,1 with snm unset)"

# 2. Graphics env toggles, drawables precedence, fast-IR, macOS <27, cache isolation
MOCK_CPU="Apple M1 Pro" BO6_CA_DRAWABLES=2 bo6_graphics
[ "$WINE_METAL_MAX_DRAWABLES" = "2" ] || fail "BO6_CA_DRAWABLES=2 not honored"
MOCK_CPU="Apple M1 Pro" BO6_MAX_DRAWABLES=2 bo6_graphics
[ "$WINE_METAL_MAX_DRAWABLES" = "2" ] || fail "BO6_MAX_DRAWABLES=2 fallback not honored"
MOCK_CPU="Apple M1 Pro" BO6_CA_DRAWABLES=3 BO6_MAX_DRAWABLES=2 bo6_graphics
[ "$WINE_METAL_MAX_DRAWABLES" = "3" ] || fail "BO6_CA_DRAWABLES should take precedence over BO6_MAX_DRAWABLES"
MOCK_CPU="Apple M3 Max" BO6_D3DM_FAST_IR=1 bo6_graphics
[ "$D3DM_BOUNDS_CHECK/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "0/0/0/<unset>/<unset>/io.siliconium.bo6.crossarch.mtl1.bc0.rgb0" ] || \
  fail "BO6_D3DM_FAST_IR=1 mismatch: $D3DM_BOUNDS_CHECK/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX"
MOCK_CPU="Apple M1 Pro" MOCK_MACOS="26.5" bo6_graphics
[ "$D3DM_MTL4/$DIRHELPER_USER_DIR_SUFFIX" = "0/io.siliconium.bo6.crossarch.mtl0.bc1${sbm_part}.snan1.fnan1.rgb1.rtz1${snm_part}" ] || \
  fail "macOS <27 did not force D3DM_MTL4=0: $D3DM_MTL4/$DIRHELPER_USER_DIR_SUFFIX"
MOCK_CPU="Apple M1 Pro" BO6_AIR_DISCARD_NORETURN=1 BO6_SKIP_TESS=1 BO6_FLUSH_FRAG_NAN=0 bo6_graphics
[ "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.bo6.crossarch.mtl1.bc1${sbm_part}.snan1.fnan1.ov1.nt1.air1.rgb1.rtz1${snm_part}" ] || \
  fail "cache suffix flags mismatch: $DIRHELPER_USER_DIR_SUFFIX"
MOCK_CPU="Apple M1 Pro" BO6_METALFE_REASSOCIATE=1 bo6_graphics
[ "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.bo6.crossarch.mtl1.bc1${sbm_part}.snan1.fnan1.reassoc1.rgb1.rtz1${snm_part}" ] || \
  fail "BO6 MetalFE reassociate cache suffix mismatch: $DIRHELPER_USER_DIR_SUFFIX"
MOCK_CPU="Apple M1 Pro" BO6_AGX3_HOIST=1 bo6_graphics
[ "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.bo6.crossarch.mtl1.bc1${sbm_part}.snan1.fnan1.hoist1.rgb1.rtz1${snm_part}" ] || \
  fail "BO6 AGX3 hoist cache suffix mismatch: $DIRHELPER_USER_DIR_SUFFIX"
MOCK_CPU="Apple M1 Pro" BO6_D3DM_SAMPLE_NAN_TO_ZERO=1 BO6_D3DM_FLUSH_POS_INF_TO_NAN=0 bo6_graphics
[ "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.bo6.crossarch.mtl1.bc1${sbm_part}.snan1.rgb1.rtz1${snm_part}" ] || \
  fail "BO6 sample-NaN-only cache suffix mismatch: $DIRHELPER_USER_DIR_SUFFIX"
MOCK_CPU="Apple M1 Pro" BO6_D3DM_SAMPLE_NAN_TO_ZERO=0 BO6_D3DM_FLUSH_POS_INF_TO_NAN=1 bo6_graphics
[ "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "<unset>/io.siliconium.bo6.crossarch.mtl1.bc1${sbm_part}.fnan1.rgb1.rtz1" ] || \
  fail "BO6 flush-Inf-only cache suffix mismatch: ${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX"
# Explicit Metal 4 optimizer interposer presence / opt-out / sanitization / RTZ / SNM / RGB32 checks
bo6_m4_kit="$tmp/bo6-m4-kit"
mkdir -p "$bo6_m4_kit/payload/dx12"
: > "$bo6_m4_kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
(
  kit="$bo6_m4_kit"
  MOCK_CPU="Apple M1 Pro" bo6_graphics
  [ "$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/${D3DM_FORCE_RTZ_TEXWRITE:-}/${SIL_BC_STAGE_MASK:-}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/${SIL_MTLFX_REACTIVE_MODE:-}/$DIRHELPER_USER_DIR_SUFFIX" = "1/1/0x100/<unset>/0/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1" ] || \
    fail "BO6 m4opt M1 default mismatch: ${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX"
  MOCK_CPU="Apple M5 Pro" bo6_graphics
  [ "$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/${D3DM_FORCE_RTZ_TEXWRITE:-}/${SIL_BC_STAGE_MASK:-}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/${SIL_MTLFX_REACTIVE_MODE:-}/$DIRHELPER_USER_DIR_SUFFIX" = "1/1/0x100/<unset>/0/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1" ] || \
    fail "BO6 m4opt M5 default mismatch: ${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX"
  MOCK_CPU="Apple M1 Pro" BO6_BC_STAGE_MASK="cs,fs" BO6_SAMPLE_NAN_STAGE_MASK="cs,fs" BO6_MTLFX_REACTIVE_MODE=1 bo6_graphics
  [ "${SIL_BC_STAGE_MASK:-}/${SIL_SAMPLE_NAN_STAGE_MASK:-}/${SIL_MTLFX_REACTIVE_MODE:-}/$DIRHELPER_USER_DIR_SUFFIX" = "cs,fs/cs,fs/1/io.siliconium.bo6.crossarch.mtl1.bc1.sbm104.snan1.fnan1.rgb1.rtz1.snm104" ] || \
    fail "BO6 custom stage mask mismatch: $DIRHELPER_USER_DIR_SUFFIX"
  unset SIL_BC_STAGE_MASK SIL_SAMPLE_NAN_STAGE_MASK
  MOCK_CPU="Apple M1 Pro" BO6_STAGE_BC=0 BO6_SAMPLE_NAN_STAGE_MASK=off SIL_SAMPLE_NAN_STAGE_MASK=0x100 BO6_MTLFX_REACTIVE_MODE=off BO6_D3DM_RGB32_TYPED_BUFFERS=0 BO6_D3DM_FORCE_RTZ_TEXWRITE=0 bo6_graphics
  [ "$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/${D3DM_FORCE_RTZ_TEXWRITE:-}/${SIL_BC_STAGE_MASK-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/${SIL_MTLFX_REACTIVE_MODE-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "0/0/<unset>/<unset>/<unset>/io.siliconium.bo6.crossarch.mtl1.bc1.snan1.fnan1.rgb0.rtz0" ] || \
    fail "BO6 m4opt opt-outs mismatch: $DIRHELPER_USER_DIR_SUFFIX"
  unset D3DM_SUPPORT_RGB32_TYPED_BUFFERS D3DM_FORCE_RTZ_TEXWRITE
  kit="$tmp/empty-kit"
  MOCK_CPU="Apple M1 Pro" bo6_graphics
  [ "${SIL_BC_STAGE_MASK-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/${SIL_MTLFX_REACTIVE_MODE-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "<unset>/<unset>/<unset>/io.siliconium.bo6.crossarch.mtl1.bc1.snan1.fnan1.rgb1.rtz1" ] || \
    fail "BO6 fail-closed without dylib mismatch: $DIRHELPER_USER_DIR_SUFFIX"
)
pass "bo6_graphics toggles, Metal 4 opt stage-BC/SNM/RTZ/reactive/RGB32 cache isolation, BO6_CA_DRAWABLES precedence, fast-IR, macOS<27, and cache suffixes"

# 3. Display planning & BO6_RES validation
MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((16*GB)) MOCK_PCORES=8 MOCK_GPU=16 STEAM_BO6_DISPLAY_MODE=0 bo6_plan_display
[ "$target_res/$cfg_w/$cfg_h" = "none/2560/1440" ] || fail "STEAM_BO6_DISPLAY_MODE=0 should keep desktop"
for res in "1600x900" "1600 900" " 1600 × 900 "; do
  MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((16*GB)) MOCK_PCORES=8 MOCK_GPU=16 BO6_RES="$res" DISPLAY_MODE=0 bo6_plan_display
  [ "$target_res" = "1600 900" ] || fail "BO6_RES='$res' gave '$target_res'"
done
for bad_res in auto nonsense "1600" "0x900" "40000x1080"; do
  MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((16*GB)) MOCK_PCORES=8 MOCK_GPU=16 BO6_RES="$bad_res" bo6_plan_display
  [ "$target_res" = "1920 1080" ] || fail "invalid BO6_RES='$bad_res' did not fall back to auto"
done
MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((16*GB)) MOCK_PCORES=8 MOCK_GPU=16 MOCK_PLAN_NONE=1 bo6_plan_display
[ "$target_res" = "none" ] && grep -q '1920x1080 at 1x unavailable' "$home/logs/displaymode.log" || \
  fail "unsupported 1x mode should fall back to none and log"
pass "displaymode planning, BO6_RES normalization, and fallback logging"

# 4. Self-validating enum/range config tuning across AppData/Local + Documents,
#    unsplit s.1.0.cod24.txt + split s.1.0.cod24.txt0/.txt1 + */g.1.0.l.txt* + */g.cod24.1.0.l.txt
MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((16*GB)) MOCK_PCORES=8 MOCK_GPU=16 bo6_plan_display
MOCK_CPU="Apple M1 Pro" bo6_graphics

pfx="$tmp/prefix-m1pro"
appdata_players="$pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
docs_players="$pfx/drive_c/users/player/Documents/Call of Duty/players"
mkdir -p "$appdata_players/123456" "$docs_players/789012"

# 4a. Unsplit AppData s.1.0.cod24.txt with UTF-8 BOM + CRLF + // one of [...] + ranges + unknown enum trap
#     plus live-layout Documents/players/789012/g.1.0.l.txt{,1} + g.cod24.1.0.l.txt
/usr/bin/python3 -I - \
  "$appdata_players/s.1.0.cod24.txt" \
  "$docs_players/s.1.0.cod24.txt0" \
  "$docs_players/s.1.0.cod24.txt1" \
  "$appdata_players/123456/g.cod24.1.0.l.txt" \
  "$docs_players/789012/g.1.0.l.txt" \
  "$docs_players/789012/g.1.0.l.txt1" \
  "$docs_players/789012/g.cod24.1.0.l.txt" <<'PY'
import sys
from pathlib import Path

appdata_gfx = "\r\n".join([
    "\ufeff// Black Ops 6 synthetic config",
    "ShaderQuality@0;19450 = Default // one of [Default, Medium, Low]",
    "Tessellation@0;27349 = 2_All // one of [0_Off, 1_Near, 2_All]",
    "DxrMode@0;47066 = On // one of [Off, On]",
    "DisableHWChangeDetection@0 = false // false or true",
    "DynamicSceneResolution@0 = true // one of [0, 1]",
    "VRS@0 = true // one of [Off, On]",
    "HDR@0;3781 = Automatic // one of [Off, Automatic, On]",
    "DisplayMode@0;22564;11445 = Fullscreen // one of Windowed, Fullscreen, Fullscreen borderless window, Fullscreen borderless extended window",
    "PreferredDisplayMode@0;15994;7764 = Fullscreen // one of Fullscreen, Fullscreen borderless window, Fullscreen borderless extended window",
    "WindowWidth@0;64387;12850 = 640 // 0 to 32767",
    "WindowHeight@0;64387;17138 = 400 // 0 to 32767",
    "WindowMaximized@0;57752;48403 = true",
    "CapFps@0;57752;20945 = false // false or true",
    "MaxFpsInGame@0;13305;58861 = 250 // 30 to 300",
    "MaxFpsInMenu@0;13305;27917 = 120 // 30 to 300",
    "MaxFpsOutOfFocus@0;35936;15032 = 30 // 5 to 300",
    "ResolutionMultiplier@0;64786;30730 = 44 // 0 to 200",
    "SustainabilityMenuSceneResolution@0;15538;11445 = min // one of off, min, full",
    "GPUUploadHeaps@0 = true // false or true",
    "VideoMemoryScale@0;59710 = 0.850000 // 0.000000 to 2.000000",
    "VirtualTexturingMemoryMode@0;992;58629 = Large // one of Extra Small, Small, Medium, Large, Extra Large",
    "ReflectionProbeRelighting@0;42543;9045 = 1 // 1 to 4",
    "EnableVelocityBasedBlur@0;57752;20945 = true",
    "DepthOfField@0;57752;20945 = true",
    "WaterCausticsMode@0;41499;11445 = High Quality // one of Off, Low Quality, High Quality",
    "PersistentDamageLayer@0;57752;20945 = true",
    "CorpseLimit@0;18638;7094 = 28 // 0 to 28",
    "RendererWorkerCount@0;51989 = 8 // 2 to 16",
    "TextureQuality@0;61129 = 0 // 0 to 3",
    "TextureFilter@0;63279;8284 = aniso 2x // one of aniso 2x, aniso 4x, aniso 8x, aniso 16x",
    "ShadowQuality@0;3981 = High // one of [VeryLow, Low, Normal, High]",
    "VolumetricQuality@0;25292 = High // one of [Low, Medium, High]",
    "SSRQuality@0;58437 = High // one of [Off, Low, Normal, High]",
    "AATechniquePreferred@0;4725 = \"SMAA\" // one of [\"Off\", \"SMAA\", \"DLSS\", \"Filmic SMAA T2x\"]",
    "DLSSPerfMode@0;27441;8284 = \"Maximum Performance\" // one of [\"Ultra Performance\", \"Maximum Performance\", \"Balanced\", \"Maximum Quality\"]",
    "DLSSSharpness@0;14317;40397 = 0.500000 // 0.000000 to 1.000000",
    "NvidiaReflex@0;33761;11445 = Disabled // one of Disabled, Enabled, Enabled + boost",
    "DLSSFrameGeneration@0 = true // false or true",
    "FSRFrameInterpolation@0 = true // false or true",
    "AudioMixPreset@0;5555;35888 = ",
    "ImmerseSpatialAudio@0;5111 = true // false or true",
    "WindowsSonicEnable@0;57752;48403 = true // false or true",
    "AudioWantedChannelsNumber@0;59395;43096 = 8 // 0 to 16",
    "ModelQuality@0;15002 = WeirdAlpha // one of [WeirdAlpha, WeirdBeta]",
    "CustomKeepMe@0;999 = untouched_val // user note",
]) + "\r\n"

split0 = "\r\n".join([
    "\ufeffShaderQuality@0;19450 = High // one of Low, Medium, High",
    "VideoMemoryScale@0;59710 = 0.900000 // 0.000000 to 2.000000",
    "GPUUploadHeaps@0 = true // false or true",
]) + "\r\n"

split1 = "\r\n".join([
    "RendererWorkerCount@0;51989 = 10 // 1 to 16",
    "WorldStreamingQuality@0;6770 = Normal // one of [Low, Normal, High]",
    "HTTPStreamUsageLimit@0 = false // false or true",
    "HTTPStreamLimitMBytes@0;29045 = 32768 // 512 to 65536",
    "AmbientLightingQuality@0;20439 = High // one of [Off, Low, Medium, High]",
]) + "\r\n"

audio_appdata = "\r\n".join([
    "\ufeffAudioMixPreset@0;5555 = treyarchMix // one of [treyarchMix, Headphones, Home Theater]",
    "ImmerseSpatialAudio@0 = true // false or true",
    "WindowsSonicEnable@0 = true // false or true",
    "AudioWantedChannelsNumber@0;59395 = 8 // one of [0, 2, 4, 6, 8, 16]",
    "MasterVolume@0;111 = 0.420000 // 0.0 to 1.0",
]) + "\r\n"

profile_docs_g10 = "\r\n".join([
    "\ufeffAudioMixPreset@0;5555 = speakers // one of [speakers, headphones]",
    "ImmerseSpatialAudio@0 = true // false or true",
    "WindowsSonicEnable@0 = true // false or true",
    "AudioWantedChannelsNumber@0;59395 = 6 // 0 to 16",
    "HTTPStreamUsageLimit@0 = false // false or true",
    "HTTPStreamLimitMBytes@0;29045 = 32768 // 512 to 65536",
    "EnableGamepad@0;1234 = true // false or true",
]) + "\r\n"

cod24_docs_fov = "\r\n".join([
    "Fov@1 = 90.000000 // 60.000000 to 120.000000",
]) + "\r\n"

Path(sys.argv[1]).write_bytes(appdata_gfx.encode("utf-8"))
Path(sys.argv[2]).write_bytes(split0.encode("utf-8"))
Path(sys.argv[3]).write_bytes(split1.encode("utf-8"))
Path(sys.argv[4]).write_bytes(audio_appdata.encode("utf-8"))
Path(sys.argv[5]).write_bytes(profile_docs_g10.encode("utf-8"))
Path(sys.argv[6]).write_bytes(profile_docs_g10.encode("utf-8"))
Path(sys.argv[7]).write_bytes(cod24_docs_fov.encode("utf-8"))
PY

bo6_tune_prefix "$pfx"

/usr/bin/python3 -I - \
  "$appdata_players/s.1.0.cod24.txt" \
  "$docs_players/s.1.0.cod24.txt0" \
  "$docs_players/s.1.0.cod24.txt1" \
  "$appdata_players/123456/g.cod24.1.0.l.txt" \
  "$docs_players/789012/g.1.0.l.txt" \
  "$docs_players/789012/g.1.0.l.txt1" \
  "$docs_players/789012/g.cod24.1.0.l.txt" <<'PY'
import sys
from pathlib import Path

bad_cvars = [
    "VideoMemoryScaleMP", "DLSSPerfModeMP", "FSR3FrameInterpolation",
    "ScreenSpaceReflections", "ShadingQuality", "TerrainQuality", "SpotCache"
]

raw1 = Path(sys.argv[1]).read_bytes()
assert raw1.startswith(b"\xef\xbb\xbf"), "UTF-8 BOM lost in AppData s.1.0.cod24.txt"
assert b"\r\n" in raw1 and b"\n" not in raw1.replace(b"\r\n", b""), "CRLF not preserved"
t1 = raw1.decode("utf-8")
for bad in bad_cvars:
    assert bad not in t1, f"forbidden cvar {bad} emitted"
assert "ShaderQuality@0;19450 = Low // one of [Default, Medium, Low]" in t1, t1
assert "Tessellation@0;27349 = 0_Off // one of [0_Off, 1_Near, 2_All]" in t1, t1
assert "DxrMode@0;47066 = Off // one of [Off, On]" in t1, t1
assert "DisableHWChangeDetection@0 = true // false or true" in t1, t1
assert "DynamicSceneResolution@0 = 0 // one of [0, 1]" in t1, f"boolean [0, 1] failed:\n{t1}"
assert "VRS@0 = Off // one of [Off, On]" in t1, f"boolean [Off, On] failed:\n{t1}"
assert "HDR@0;3781 = Off // one of [Off, Automatic, On]" in t1, t1
assert "DisplayMode@0;22564;11445 = Fullscreen borderless window // one of Windowed, Fullscreen, Fullscreen borderless window, Fullscreen borderless extended window" in t1, t1
assert "PreferredDisplayMode@0;15994;7764 = Fullscreen borderless window // one of Fullscreen, Fullscreen borderless window, Fullscreen borderless extended window" in t1, t1
assert "WindowWidth@0;64387;12850 = 1920 // 0 to 32767" in t1, t1
assert "WindowHeight@0;64387;17138 = 1080 // 0 to 32767" in t1, t1
assert "WindowMaximized@0;57752;48403 = false\r\n" in t1, t1
assert "CapFps@0;57752;20945 = true // false or true" in t1, t1
assert "MaxFpsInGame@0;13305;58861 = 120 // 30 to 300" in t1, t1
assert "MaxFpsInMenu@0;13305;27917 = 60 // 30 to 300" in t1, t1
assert "MaxFpsOutOfFocus@0;35936;15032 = 5 // 5 to 300" in t1, t1
assert "ResolutionMultiplier@0;64786;30730 = 100 // 0 to 200" in t1, t1
assert "SustainabilityMenuSceneResolution@0;15538;11445 = full // one of off, min, full" in t1, t1
assert "GPUUploadHeaps@0 = false // false or true" in t1, t1
assert "VideoMemoryScale@0;59710 = 0.480000 // 0.000000 to 2.000000" in t1, t1
assert "VirtualTexturingMemoryMode@0;992;58629 = Medium // one of Extra Small, Small, Medium, Large, Extra Large" in t1, t1
assert "ReflectionProbeRelighting@0;42543;9045 = 2 // 1 to 4" in t1, t1
assert "EnableVelocityBasedBlur@0;57752;20945 = false\r\n" in t1, t1
assert "DepthOfField@0;57752;20945 = false\r\n" in t1, t1
assert "WaterCausticsMode@0;41499;11445 = Off // one of Off, Low Quality, High Quality" in t1, t1
assert "PersistentDamageLayer@0;57752;20945 = false\r\n" in t1, t1
assert "CorpseLimit@0;18638;7094 = 8 // 0 to 28" in t1, t1
assert "RendererWorkerCount@0;51989 = 6 // 2 to 16" in t1, t1
assert "TextureQuality@0;61129 = 1 // 0 to 3" in t1, t1
assert "TextureFilter@0;63279;8284 = aniso 16x // one of aniso 2x, aniso 4x, aniso 8x, aniso 16x" in t1, t1
assert "ShadowQuality@0;3981 = Low // one of [VeryLow, Low, Normal, High]" in t1, t1
assert "VolumetricQuality@0;25292 = Low // one of [Low, Medium, High]" in t1, t1
assert "SSRQuality@0;58437 = Off // one of [Off, Low, Normal, High]" in t1, t1
assert 'AATechniquePreferred@0;4725 = "DLSS" // one of ["Off", "SMAA", "DLSS", "Filmic SMAA T2x"]' in t1, t1
assert 'DLSSPerfMode@0;27441;8284 = "Balanced" // one of ["Ultra Performance", "Maximum Performance", "Balanced", "Maximum Quality"]' in t1, t1
assert "DLSSSharpness@0;14317;40397 = 0.000000 // 0.000000 to 1.000000" in t1, t1
assert "NvidiaReflex@0;33761;11445 = Enabled // one of Disabled, Enabled, Enabled + boost" in t1, t1
assert "DLSSFrameGeneration@0 = false // false or true" in t1, t1
assert "FSRFrameInterpolation@0 = false // false or true" in t1, t1
assert "AudioMixPreset@0;5555;35888 = headphones\r\n" in t1, t1
assert "ImmerseSpatialAudio@0;5111 = false // false or true" in t1, t1
assert "WindowsSonicEnable@0;57752;48403 = false // false or true" in t1, t1
assert "AudioWantedChannelsNumber@0;59395;43096 = 2 // 0 to 16" in t1, t1
# Unknown enum list MUST NOT be overwritten with an unvalidated token!
assert "ModelQuality@0;15002 = WeirdAlpha // one of [WeirdAlpha, WeirdBeta]" in t1, "corrupted unvalidated enum!"
assert "CustomKeepMe@0;999 = untouched_val // user note" in t1, "unrelated cvar altered"

# Split Documents s.1.0.cod24.txt0 & .txt1
raw2 = Path(sys.argv[2]).read_bytes()
assert raw2.startswith(b"\xef\xbb\xbf") and b"\r\n" in raw2
t2 = raw2.decode("utf-8")
assert "ShaderQuality@0;19450 = Low // one of Low, Medium, High" in t2, t2
assert "VideoMemoryScale@0;59710 = 0.480000 // 0.000000 to 2.000000" in t2, t2
assert "GPUUploadHeaps@0 = false // false or true" in t2, t2

t3 = Path(sys.argv[3]).read_text("utf-8")
assert "RendererWorkerCount@0;51989 = 6 // 1 to 16" in t3, t3
assert "WorldStreamingQuality@0;6770 = High // one of [Low, Normal, High]" in t3, t3
assert "HTTPStreamUsageLimit@0 = true // false or true" in t3, t3
assert "HTTPStreamLimitMBytes@0;29045 = 2048 // 512 to 65536" in t3, t3
assert "AmbientLightingQuality@0;20439 = Off // one of [Off, Low, Medium, High]" in t3, t3

# Audio/profile files across BOTH AppData g.cod24.1.0.l.txt AND Documents g.1.0.l.txt{,1}
raw4 = Path(sys.argv[4]).read_bytes()
assert raw4.startswith(b"\xef\xbb\xbf") and b"\r\n" in raw4
t4 = raw4.decode("utf-8")
assert "AudioMixPreset@0;5555 = Headphones // one of [treyarchMix, Headphones, Home Theater]" in t4, t4
assert "ImmerseSpatialAudio@0 = false // false or true" in t4, t4
assert "WindowsSonicEnable@0 = false // false or true" in t4, f"WindowsSonicEnable missed in g.cod24.1.0.l.txt:\n{t4}"
assert "AudioWantedChannelsNumber@0;59395 = 2 // one of [0, 2, 4, 6, 8, 16]" in t4, f"AudioWantedChannelsNumber missed in g.cod24.1.0.l.txt:\n{t4}"
assert "MasterVolume@0;111 = 0.420000 // 0.0 to 1.0" in t4, t4

for idx in (5, 6):
    raw_g = Path(sys.argv[idx]).read_bytes()
    assert raw_g.startswith(b"\xef\xbb\xbf") and b"\r\n" in raw_g
    tg = raw_g.decode("utf-8")
    assert "AudioMixPreset@0;5555 = headphones // one of [speakers, headphones]" in tg, tg
    assert "ImmerseSpatialAudio@0 = false // false or true" in tg, tg
    assert "WindowsSonicEnable@0 = false // false or true" in tg, tg
    assert "AudioWantedChannelsNumber@0;59395 = 2 // 0 to 16" in tg, tg
    assert "HTTPStreamUsageLimit@0 = true // false or true" in tg, tg
    assert "HTTPStreamLimitMBytes@0;29045 = 2048 // 512 to 65536" in tg, tg
    assert "EnableGamepad@0;1234 = true // false or true" in tg, tg

t7 = Path(sys.argv[7]).read_text("utf-8")
assert "Fov@1 = 90.000000 // 60.000000 to 120.000000" in t7, t7
PY
pass "enum-validated parsing, BOM/CRLF/comment preservation across AppData+Documents, split gfx, and g.1.0.l.txt*/g.cod24.1.0.l.txt"

# 4b. Tier-differentiated config writes (M1 8GB vs M1 Pro 16GB vs Tier 2 M3 Pro 16GB vs Tier 3 M3 Max 32GB vs Tier 4 M4 Max 64GB)
for case_spec in \
  "m1_8g:Apple M1:8:4:8:0.450000:Small:Maximum Performance:aniso 8x:Medium Quality:Very_Low:false:8:1024:false" \
  "m1pro_16g:Apple M1 Pro:16:8:16:0.480000:Medium:Balanced:aniso 16x:High Quality:Low:false:8:2048:false" \
  "m3pro_16g:Apple M3 Pro:16:6:18:0.480000:Medium:Maximum Quality:aniso 16x:High Quality:Medium:true:28:2048:true" \
  "m3max_32g:Apple M3 Max:32:10:30:0.680000:Large:Maximum Quality:aniso 16x:High Quality:Medium:true:28:4096:true" \
  "m4max_64g:Apple M4 Max:64:12:40:0.800000:Large:Maximum Quality:aniso 16x:High Quality:High:true:28:4096:true"; do
  IFS=: read -r cname ccpu cmem cpc cgpu want_vram want_vt want_dlss want_tf want_mq want_sq want_pdl want_corpse want_http want_fg <<< "$case_spec"
  MOCK_CPU="$ccpu" MOCK_MEM=$((cmem*GB)) MOCK_PCORES=$cpc MOCK_GPU=$cgpu bo6_plan_display
  MOCK_CPU="$ccpu" bo6_graphics
  cpfx="$tmp/prefix-$cname"
  cdir="$cpfx/drive_c/users/player/Documents/Call of Duty/players"
  mkdir -p "$cdir/42"
  cat > "$cdir/s.1.0.cod24.txt" <<'TXT'
VideoMemoryScale@0;59710 = 0.850000 // 0.000000 to 2.000000
VirtualTexturingMemoryMode@0;992;58629 = Large // one of Extra Small, Small, Medium, Large, Extra Large
TextureFilter@0;63279;8284 = aniso 2x // one of aniso 2x, aniso 4x, aniso 8x, aniso 16x
ModelQuality@0;15002;43096 = Low Quality // one of Low Quality, Medium Quality, High Quality
ShadowQuality@0;3981;58629 = High // one of Very_Low, Low, Medium, High, Very_High
SSRQuality@0;58437;11445 = High // one of Off, Low, High
WaterCausticsMode@0;41499;11445 = High Quality // one of Off, Low Quality, High Quality
DepthOfField@0;57752;20945 = true
PersistentDamageLayer@0;57752;20945 = true
CorpseLimit@0;18638;7094 = 28 // 0 to 28
DLSSPerfMode@0;27441;8284 = Ultra Performance // one of Ultra Performance, Maximum Performance, Balanced, Maximum Quality
DLSSFrameGeneration@0 = false // false or true
TXT
  cat > "$cdir/42/g.1.0.l.txt" <<'TXT'
HTTPStreamUsageLimit@0 = false // false or true
HTTPStreamLimitMBytes@0;29045 = 32768 // 512 to 65536
TXT
  bo6_tune_prefix "$cpfx"
  grep -Fq "VideoMemoryScale@0;59710 = $want_vram " "$cdir/s.1.0.cod24.txt" || fail "$cname VideoMemoryScale != $want_vram"
  grep -Fq "VirtualTexturingMemoryMode@0;992;58629 = $want_vt " "$cdir/s.1.0.cod24.txt" || fail "$cname VirtualTexturingMemoryMode != $want_vt"
  grep -Fq "TextureFilter@0;63279;8284 = $want_tf " "$cdir/s.1.0.cod24.txt" || fail "$cname TextureFilter != $want_tf"
  grep -Fq "ModelQuality@0;15002;43096 = $want_mq " "$cdir/s.1.0.cod24.txt" || fail "$cname ModelQuality != $want_mq"
  grep -Fq "ShadowQuality@0;3981;58629 = $want_sq " "$cdir/s.1.0.cod24.txt" || fail "$cname ShadowQuality != $want_sq"
  grep -Fq "SSRQuality@0;58437;11445 = Off " "$cdir/s.1.0.cod24.txt" || fail "$cname SSRQuality != Off"
  grep -Fq "WaterCausticsMode@0;41499;11445 = Off " "$cdir/s.1.0.cod24.txt" || fail "$cname WaterCausticsMode != Off"
  grep -Fxq "DepthOfField@0;57752;20945 = false" "$cdir/s.1.0.cod24.txt" || fail "$cname DepthOfField != false"
  grep -Fq "PersistentDamageLayer@0;57752;20945 = $want_pdl" "$cdir/s.1.0.cod24.txt" || fail "$cname PersistentDamageLayer != $want_pdl"
  grep -Fq "CorpseLimit@0;18638;7094 = $want_corpse " "$cdir/s.1.0.cod24.txt" || fail "$cname CorpseLimit != $want_corpse"
  grep -Fq "DLSSPerfMode@0;27441;8284 = $want_dlss " "$cdir/s.1.0.cod24.txt" || fail "$cname DLSSPerfMode != $want_dlss"
  grep -Fq "DLSSFrameGeneration@0 = $want_fg " "$cdir/s.1.0.cod24.txt" || fail "$cname DLSSFrameGeneration != $want_fg"
  grep -Fq "HTTPStreamLimitMBytes@0;29045 = $want_http " "$cdir/42/g.1.0.l.txt" || fail "$cname HTTPStreamLimitMBytes != $want_http"
done
# Restore M1 Pro 16GB context for sections 5..8
MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((16*GB)) MOCK_PCORES=8 MOCK_GPU=16 bo6_plan_display
MOCK_CPU="Apple M1 Pro" bo6_graphics
pass "tier-differentiated VRAM, VirtualTexturing, TextureFilter, ModelQuality, ShadowQuality, SSR=Off/WaterCaustics=Off/DepthOfField=false across T1-T4, CorpseLimit, DLSSPerfMode, FG, and g.1.0.l.txt"

# 5. User-edit preservation on re-launch + mandatory Metal/audio stability enforcement + no redundant writes
/usr/bin/python3 -I - "$appdata_players/s.1.0.cod24.txt" "$appdata_players/123456/g.cod24.1.0.l.txt" "$docs_players/789012/g.1.0.l.txt" <<'PY'
import sys
from pathlib import Path
p1 = Path(sys.argv[1])
t = p1.read_text("utf-8")
t = t.replace("TextureQuality@0;61129 = 1", "TextureQuality@0;61129 = 2")
t = t.replace("VideoMemoryScale@0;59710 = 0.480000", "VideoMemoryScale@0;59710 = 0.650000")
t = t.replace("ResolutionMultiplier@0;64786;30730 = 100", "ResolutionMultiplier@0;64786;30730 = 90")
t = t.replace("SustainabilityMenuSceneResolution@0;15538;11445 = full", "SustainabilityMenuSceneResolution@0;15538;11445 = off")
t = t.replace("MaxFpsInGame@0;13305;58861 = 120", "MaxFpsInGame@0;13305;58861 = 144")
t = t.replace("MaxFpsInMenu@0;13305;27917 = 60", "MaxFpsInMenu@0;13305;27917 = 90")
t = t.replace("MaxFpsOutOfFocus@0;35936;15032 = 5", "MaxFpsOutOfFocus@0;35936;15032 = 15")
t = t.replace("ShaderQuality@0;19450 = Low", "ShaderQuality@0;19450 = Default")
t = t.replace("Tessellation@0;27349 = 0_Off", "Tessellation@0;27349 = 2_All")
t = t.replace("DxrMode@0;47066 = Off", "DxrMode@0;47066 = On")
t = t.replace("WindowsSonicEnable@0;57752;48403 = false", "WindowsSonicEnable@0;57752;48403 = true")
t = t.replace("AudioWantedChannelsNumber@0;59395;43096 = 2", "AudioWantedChannelsNumber@0;59395;43096 = 6")
p1.write_bytes(t.encode("utf-8"))

p2 = Path(sys.argv[2])
ta = p2.read_text("utf-8")
ta = ta.replace("AudioMixPreset@0;5555 = Headphones", "AudioMixPreset@0;5555 = Home Theater")
ta = ta.replace("WindowsSonicEnable@0 = false", "WindowsSonicEnable@0 = true")
ta = ta.replace("AudioWantedChannelsNumber@0;59395 = 2", "AudioWantedChannelsNumber@0;59395 = 8")
p2.write_bytes(ta.encode("utf-8"))

p3 = Path(sys.argv[3])
tg = p3.read_text("utf-8")
tg = tg.replace("AudioMixPreset@0;5555 = headphones", "AudioMixPreset@0;5555 = speakers")
tg = tg.replace("HTTPStreamLimitMBytes@0;29045 = 2048", "HTTPStreamLimitMBytes@0;29045 = 8192")
tg = tg.replace("WindowsSonicEnable@0 = false", "WindowsSonicEnable@0 = true")
tg = tg.replace("AudioWantedChannelsNumber@0;59395 = 2", "AudioWantedChannelsNumber@0;59395 = 8")
p3.write_bytes(tg.encode("utf-8"))
PY

# Even with BO6_PERF_TUNE=0, mandatory Metal & audio stability keys MUST be repaired while user edits survive
BO6_PERF_TUNE=0 bo6_tune_prefix "$pfx"
/usr/bin/python3 -I - "$appdata_players/s.1.0.cod24.txt" "$appdata_players/123456/g.cod24.1.0.l.txt" "$docs_players/789012/g.1.0.l.txt" <<'PY'
import sys
from pathlib import Path
t = Path(sys.argv[1]).read_text("utf-8")
assert "TextureQuality@0;61129 = 2" in t, "user TextureQuality edit clobbered"
assert "VideoMemoryScale@0;59710 = 0.650000" in t, "user VideoMemoryScale edit clobbered"
assert "ResolutionMultiplier@0;64786;30730 = 90" in t, "user ResolutionMultiplier edit clobbered"
assert "SustainabilityMenuSceneResolution@0;15538;11445 = off" in t, "user SustainabilityMenuSceneResolution edit clobbered"
assert "MaxFpsInGame@0;13305;58861 = 144" in t, "user MaxFpsInGame edit clobbered"
assert "MaxFpsInMenu@0;13305;27917 = 90" in t, "user MaxFpsInMenu edit clobbered"
assert "MaxFpsOutOfFocus@0;35936;15032 = 15" in t, "user MaxFpsOutOfFocus edit clobbered"
assert "ShaderQuality@0;19450 = Low" in t, "ShaderQuality not enforced"
assert "Tessellation@0;27349 = 0_Off" in t, "Tessellation not enforced"
assert "DxrMode@0;47066 = Off" in t, "DxrMode not enforced"
assert "WindowsSonicEnable@0;57752;48403 = false" in t, "WindowsSonicEnable not enforced in s.1.0.cod24.txt"
assert "AudioWantedChannelsNumber@0;59395;43096 = 2" in t, "AudioWantedChannelsNumber not enforced in s.1.0.cod24.txt"

ta = Path(sys.argv[2]).read_text("utf-8")
assert "AudioMixPreset@0;5555 = Home Theater" in ta, "user AudioMixPreset clobbered"
assert "WindowsSonicEnable@0 = false" in ta, "WindowsSonicEnable not enforced on relaunch when BO6_PERF_TUNE=0"
assert "AudioWantedChannelsNumber@0;59395 = 2" in ta, "AudioWantedChannelsNumber not enforced on relaunch when BO6_PERF_TUNE=0"

tg = Path(sys.argv[3]).read_text("utf-8")
assert "AudioMixPreset@0;5555 = speakers" in tg, "user g.1.0.l.txt AudioMixPreset clobbered"
assert "HTTPStreamLimitMBytes@0;29045 = 8192" in tg, "user g.1.0.l.txt HTTPStreamLimitMBytes clobbered"
assert "WindowsSonicEnable@0 = false" in tg, "WindowsSonicEnable not enforced in g.1.0.l.txt when BO6_PERF_TUNE=0"
assert "AudioWantedChannelsNumber@0;59395 = 2" in tg, "AudioWantedChannelsNumber not enforced in g.1.0.l.txt when BO6_PERF_TUNE=0"
PY

# No redundant writes on clean relaunch
touch -t 202001010000 "$appdata_players/s.1.0.cod24.txt"
before_stat=$(/usr/bin/stat -f '%i:%m' "$appdata_players/s.1.0.cod24.txt")
bo6_tune_prefix "$pfx"
after_stat=$(/usr/bin/stat -f '%i:%m' "$appdata_players/s.1.0.cod24.txt")
[ "$before_stat" = "$after_stat" ] || fail "redundant write occurred ($before_stat vs $after_stat)"

# MetalFX off -> on round-trip restores DLSS without clobbering user tweaks
D3DM_ENABLE_METALFX=0 bo6_tune_prefix "$pfx"
grep -Fq 'AATechniquePreferred@0;4725 = "Filmic SMAA T2x"' "$appdata_players/s.1.0.cod24.txt" || \
  fail "MetalFX=0 did not switch AATechniquePreferred to SMAA"
D3DM_ENABLE_METALFX=1 bo6_tune_prefix "$pfx"
grep -Fq 'AATechniquePreferred@0;4725 = "DLSS"' "$appdata_players/s.1.0.cod24.txt" || \
  fail "MetalFX=1 did not restore AATechniquePreferred to DLSS after MetalFX=0 fallback"
grep -Fq 'TextureQuality@0;61129 = 2' "$appdata_players/s.1.0.cod24.txt" || \
  fail "user TextureQuality edit lost during MetalFX round-trip"
pass "user-edit preservation, mandatory Metal+audio stability enforcement (incl. BO6_PERF_TUNE=0), MetalFX round-trip, and zero redundant writes"

# 6. First-boot snapshot preservation (Session 1 user edit survives Launch 2 first-time tune,
#    while ResolutionMultiplier resets 44->50->100 on initial transition, and untouched defaults
#    including DisplayMode, MaxFpsInMenu/OutOfFocus, ModelQuality, ShadowQuality, aniso 16x,
#    min SustainabilityMenuSceneResolution, DLSSSharpness, NvidiaReflex, and late g.1.0.l.txt upgrade cleanly)
pfx_snap="$tmp/prefix-snap"
sp="$pfx_snap/drive_c/users/player/Documents/Call of Duty/players"
mkdir -p "$sp/999"
cat > "$sp/s.1.0.cod24.txt" <<'TXT'
ShaderQuality@0;19450 = Default // one of [Default, Medium, Low]
DisplayMode@0;22564;11445 = Fullscreen // one of Windowed, Fullscreen, Fullscreen borderless window, Fullscreen borderless extended window
PreferredDisplayMode@0;15994;7764 = Fullscreen // one of Fullscreen, Fullscreen borderless window, Fullscreen borderless extended window
CapFps@0;57752;20945 = false // false or true
MaxFpsInMenu@0;13305;27917 = 120 // 30 to 300
MaxFpsOutOfFocus@0;35936;15032 = 30 // 5 to 300
ResolutionMultiplier@0;64786;30730 = 44 // 0 to 200
SustainabilityMenuSceneResolution@0;15538;11445 = min // one of off, min, full
TextureQuality@0;61129 = 0 // 0 to 3
TextureFilter@0;63279;8284 = aniso 2x // one of aniso 2x, aniso 4x, aniso 8x, aniso 16x
ModelQuality@0;15002;43096 = Low Quality // one of Low Quality, Medium Quality, High Quality
ShadowQuality@0;3981;58629 = Very_Low // one of Very_Low, Low, Medium, High, Very_High
DLSSSharpness@0;14317;40397 = 0.500000 // 0.000000 to 1.000000
NvidiaReflex@0;33761;11445 = Disabled // one of Disabled, Enabled, Enabled + boost
DLSSPerfMode@0;27441;8284 = Maximum Performance // one of Ultra Performance, Maximum Performance, Balanced, Maximum Quality
GPUUploadHeaps@0 = true // false or true
VideoMemoryScale@0;59710 = 0.850000 // 0.000000 to 2.000000
VirtualTexturingMemoryMode@0;992;58629 = Large // one of Extra Small, Small, Medium, Large, Extra Large
TXT
# Only g.cod24.1.0.l.txt (FOV only) exists at snapshot time, matching live Session 1 capture
cat > "$sp/999/g.cod24.1.0.l.txt" <<'TXT'
Fov@1 = 90.000000 // 60.000000 to 120.000000
TXT
bo6_snapshot_fresh_defaults "$pfx_snap" 1
[ -f "$pfx_snap/.sil-bo6-initial-v1.json" ] || fail "snapshot not created"
# Later in Session 1, game creates 999/g.1.0.l.txt, user nudges ResolutionMultiplier 44->50
# trying to fix pre-DLSS blurriness, AND explicitly edits TextureQuality 0->2
cat > "$sp/999/g.1.0.l.txt" <<'TXT'
AudioMixPreset@0;5555 = treyarchMix // one of [treyarchMix, headphones]
ImmerseSpatialAudio@0 = true // false or true
HTTPStreamUsageLimit@0 = false // false or true
HTTPStreamLimitMBytes@0;29045 = 32768 // 512 to 65536
WindowsSonicEnable@0 = true // false or true
AudioWantedChannelsNumber@0;59395 = 6 // 0 to 16
TXT
sed -i '' 's/TextureQuality@0;61129 = 0/TextureQuality@0;61129 = 2/' "$sp/s.1.0.cod24.txt"
sed -i '' 's/ResolutionMultiplier@0;64786;30730 = 44/ResolutionMultiplier@0;64786;30730 = 50/' "$sp/s.1.0.cod24.txt"
bo6_tune_prefix "$pfx_snap"
grep -q 'TextureQuality@0;61129 = 2' "$sp/s.1.0.cod24.txt" || fail "Session 1 TextureQuality edit clobbered"
grep -q 'DisplayMode@0;22564;11445 = Fullscreen borderless window ' "$sp/s.1.0.cod24.txt" || fail "DisplayMode not upgraded to borderless"
grep -q 'PreferredDisplayMode@0;15994;7764 = Fullscreen borderless window ' "$sp/s.1.0.cod24.txt" || fail "PreferredDisplayMode not upgraded to borderless"
grep -q 'CapFps@0;57752;20945 = true' "$sp/s.1.0.cod24.txt" || fail "CapFps not enabled"
grep -q 'MaxFpsInMenu@0;13305;27917 = 60 ' "$sp/s.1.0.cod24.txt" || fail "MaxFpsInMenu not upgraded to 60"
grep -q 'MaxFpsOutOfFocus@0;35936;15032 = 5 ' "$sp/s.1.0.cod24.txt" || fail "MaxFpsOutOfFocus not upgraded to 5"
grep -q 'ResolutionMultiplier@0;64786;30730 = 100' "$sp/s.1.0.cod24.txt" || fail "Session 1 nudged ResolutionMultiplier=50 not reset to 100 on Launch 2"
grep -q 'SustainabilityMenuSceneResolution@0;15538;11445 = full' "$sp/s.1.0.cod24.txt" || fail "untouched SustainabilityMenuSceneResolution=min not upgraded to full"
grep -q 'TextureFilter@0;63279;8284 = aniso 16x' "$sp/s.1.0.cod24.txt" || fail "untouched TextureFilter not upgraded to aniso 16x"
grep -q 'ModelQuality@0;15002;43096 = High Quality' "$sp/s.1.0.cod24.txt" || fail "untouched ModelQuality not upgraded to High Quality"
grep -q 'ShadowQuality@0;3981;58629 = Low' "$sp/s.1.0.cod24.txt" || fail "untouched ShadowQuality not upgraded to Low"
grep -q 'DLSSSharpness@0;14317;40397 = 0.000000' "$sp/s.1.0.cod24.txt" || fail "untouched DLSSSharpness not upgraded to 0.000000"
grep -q 'NvidiaReflex@0;33761;11445 = Enabled' "$sp/s.1.0.cod24.txt" || fail "untouched NvidiaReflex not upgraded to Enabled"
grep -q 'DLSSPerfMode@0;27441;8284 = Balanced' "$sp/s.1.0.cod24.txt" || fail "untouched DLSSPerfMode not upgraded to Balanced"
grep -q 'GPUUploadHeaps@0 = false' "$sp/s.1.0.cod24.txt" || fail "untouched GPUUploadHeaps not tuned"
grep -q 'VideoMemoryScale@0;59710 = 0.480000' "$sp/s.1.0.cod24.txt" || fail "untouched VideoMemoryScale not tuned"
grep -q 'VirtualTexturingMemoryMode@0;992;58629 = Medium' "$sp/s.1.0.cod24.txt" || fail "untouched VirtualTexturingMemoryMode not tuned"
grep -q 'ShaderQuality@0;19450 = Low' "$sp/s.1.0.cod24.txt" || fail "ShaderQuality not enforced"
grep -q 'AudioMixPreset@0;5555 = headphones' "$sp/999/g.1.0.l.txt" || fail "late-created g.1.0.l.txt AudioMixPreset not tuned"
grep -q 'ImmerseSpatialAudio@0 = false' "$sp/999/g.1.0.l.txt" || fail "late-created g.1.0.l.txt ImmerseSpatialAudio not tuned"
grep -q 'HTTPStreamUsageLimit@0 = true' "$sp/999/g.1.0.l.txt" || fail "late-created g.1.0.l.txt HTTPStreamUsageLimit not tuned"
grep -q 'HTTPStreamLimitMBytes@0;29045 = 2048' "$sp/999/g.1.0.l.txt" || fail "late-created g.1.0.l.txt HTTPStreamLimitMBytes not tuned"
grep -q 'WindowsSonicEnable@0 = false' "$sp/999/g.1.0.l.txt" || fail "late-created g.1.0.l.txt WindowsSonicEnable not tuned"
grep -q 'AudioWantedChannelsNumber@0;59395 = 2' "$sp/999/g.1.0.l.txt" || fail "late-created g.1.0.l.txt AudioWantedChannelsNumber not tuned"
[ ! -e "$pfx_snap/.sil-bo6-initial-v1.json" ] || fail "snapshot should be cleaned up once both stamps exist"
# Subsequent user edits to ResolutionMultiplier & SustainabilityMenuSceneResolution survive Launch #3!
sed -i '' 's/ResolutionMultiplier@0;64786;30730 = 100/ResolutionMultiplier@0;64786;30730 = 85/' "$sp/s.1.0.cod24.txt"
sed -i '' 's/SustainabilityMenuSceneResolution@0;15538;11445 = full/SustainabilityMenuSceneResolution@0;15538;11445 = min/' "$sp/s.1.0.cod24.txt"
bo6_tune_prefix "$pfx_snap"
grep -q 'ResolutionMultiplier@0;64786;30730 = 85' "$sp/s.1.0.cod24.txt" || fail "Launch 3 clobbered user ResolutionMultiplier edit"
grep -q 'SustainabilityMenuSceneResolution@0;15538;11445 = min' "$sp/s.1.0.cod24.txt" || fail "Launch 3 clobbered user SustainabilityMenuSceneResolution edit"
pass "first-boot snapshot upgrades ResolutionMultiplier (44->50->100), borderless, FPS caps, High Quality/Low/aniso 16x, and late g.1.0.l.txt while preserving user edits"

# 7. Non-destructive .sil-bo6-preset-v1 -> .sil-bo6-preset-v2 migration:
#    untouched v1/stock defaults upgrade cleanly to v2 while manual user edits survive!
pfx_v1="$tmp/prefix-v1-mig"
sp_v1="$pfx_v1/drive_c/users/player/Documents/Call of Duty/players"
mkdir -p "$sp_v1"
printf 'bo6-v1:M1:16g:16g:s160:t1:8p:w6:v0.550000\n' > "$pfx_v1/.sil-bo6-preset-v1"
cat > "$sp_v1/s.1.0.cod24.txt" <<'TXT'
ShaderQuality@0;19450 = Low // one of [Default, Medium, Low]
DisplayMode@0;22564;11445 = Fullscreen borderless window // one of Windowed, Fullscreen, Fullscreen borderless window, Fullscreen borderless extended window
WindowWidth@0;64387;12850 = 640 // 0 to 32767
WindowHeight@0;64387;17138 = 400 // 0 to 32767
WindowMaximized@0;57752;48403 = true
MaxFpsInGame@0;13305;58861 = 250 // 30 to 300
MaxFpsInMenu@0;13305;27917 = 90 // 30 to 300
VideoMemoryScale@0;59710;7707 = 0.550000 // 0.000000 to 2.000000
VirtualTexturingMemoryMode@0;992;58629 = Large // one of Extra Small, Small, Medium, Large, Extra Large
ReflectionProbeRelighting@0;42543;9045 = 1 // 1 to 4
EnableVelocityBasedBlur@0;57752;20945 = true
PersistentDamageLayer@0;57752;20945 = true
CorpseLimit@0;18638;7094 = 28 // 0 to 28
TextureQuality@0;61129;7764 = 0 // 0 to 3
ModelQuality@0;15002;43096 = Medium Quality // one of Low Quality, Medium Quality, High Quality
TXT
bo6_tune_prefix "$pfx_v1"
# Untouched v1/stock defaults MUST migrate cleanly to v2
grep -Fq 'VideoMemoryScale@0;59710;7707 = 0.480000 ' "$sp_v1/s.1.0.cod24.txt" || fail "v1->v2 did not migrate VideoMemoryScale to 0.480000"
grep -Fq 'VirtualTexturingMemoryMode@0;992;58629 = Medium ' "$sp_v1/s.1.0.cod24.txt" || fail "v1->v2 did not migrate VirtualTexturingMemoryMode to Medium"
grep -Fq 'MaxFpsInGame@0;13305;58861 = 120 ' "$sp_v1/s.1.0.cod24.txt" || fail "v1->v2 did not migrate MaxFpsInGame to 120"
grep -Fq 'WindowWidth@0;64387;12850 = 1920 ' "$sp_v1/s.1.0.cod24.txt" || fail "v1->v2 did not migrate WindowWidth to 1920"
grep -Fq 'WindowHeight@0;64387;17138 = 1080 ' "$sp_v1/s.1.0.cod24.txt" || fail "v1->v2 did not migrate WindowHeight to 1080"
grep -Fxq 'WindowMaximized@0;57752;48403 = false' "$sp_v1/s.1.0.cod24.txt" || fail "v1->v2 did not migrate WindowMaximized to false"
grep -Fq 'ReflectionProbeRelighting@0;42543;9045 = 2 ' "$sp_v1/s.1.0.cod24.txt" || fail "v1->v2 did not migrate ReflectionProbeRelighting to 2"
grep -Fxq 'EnableVelocityBasedBlur@0;57752;20945 = false' "$sp_v1/s.1.0.cod24.txt" || fail "v1->v2 did not migrate EnableVelocityBasedBlur to false"
grep -Fxq 'PersistentDamageLayer@0;57752;20945 = false' "$sp_v1/s.1.0.cod24.txt" || fail "v1->v2 did not migrate PersistentDamageLayer to false"
grep -Fq 'CorpseLimit@0;18638;7094 = 8 ' "$sp_v1/s.1.0.cod24.txt" || fail "v1->v2 did not migrate CorpseLimit to 8"
# Manual user edits in v1 MUST survive v1->v2 migration untouched!
grep -Fq 'TextureQuality@0;61129;7764 = 0 ' "$sp_v1/s.1.0.cod24.txt" || fail "v1->v2 clobbered user TextureQuality=0 edit"
grep -Fq 'ModelQuality@0;15002;43096 = Medium Quality ' "$sp_v1/s.1.0.cod24.txt" || fail "v1->v2 clobbered user ModelQuality edit"
grep -Fq 'MaxFpsInMenu@0;13305;27917 = 90 ' "$sp_v1/s.1.0.cod24.txt" || fail "v1->v2 clobbered user MaxFpsInMenu edit"
grep -Fq 'DisplayMode@0;22564;11445 = Fullscreen borderless window ' "$sp_v1/s.1.0.cod24.txt" || fail "v1->v2 altered DisplayMode"
[ -f "$pfx_v1/.sil-bo6-preset-v4" ] && grep -qx 'bo6-v4:M1:16g:16g:s160:t1:8p:w6:v0.480000' "$pfx_v1/.sil-bo6-preset-v4" || \
  fail "v1->v4 did not stamp .sil-bo6-preset-v4"
[ ! -e "$pfx_v1/.sil-bo6-preset-v1" ] || fail "v1->v4 did not remove legacy .sil-bo6-preset-v1"
# Ensure bo6_snapshot_fresh_defaults respects .sil-bo6-preset-v4 and does not create a fresh snapshot
bo6_snapshot_fresh_defaults "$pfx_v1" 1
[ ! -e "$pfx_v1/.sil-bo6-initial-v1.json" ] || fail "bo6_snapshot_fresh_defaults ignored .sil-bo6-preset-v4"

# 7b. Non-destructive .sil-bo6-preset-v2 -> .sil-bo6-preset-v4 migration:
#     exact old DLSSSharpness 0.800000 -> 0.000000 while custom user sharpness (0.350000) survives untouched!
pfx_v2a="$tmp/prefix-v2-default"
sp_v2a="$pfx_v2a/drive_c/users/player/Documents/Call of Duty/players"
mkdir -p "$sp_v2a"
printf 'bo6-v2:M1:16g:16g:s160:t1:8p:w6:v0.480000\n' > "$pfx_v2a/.sil-bo6-preset-v2"
cat > "$sp_v2a/s.1.0.cod24.txt" <<'TXT'
ShaderQuality@0;19450 = Low // one of [Default, Medium, Low]
DLSSSharpness@0;14317;40397 = 0.800000 // 0.000000 to 1.000000
TextureQuality@0;61129;7764 = 0 // 0 to 3
TXT
bo6_tune_prefix "$pfx_v2a"
grep -Fq 'DLSSSharpness@0;14317;40397 = 0.000000 ' "$sp_v2a/s.1.0.cod24.txt" || fail "v2->v4 did not migrate untouched DLSSSharpness 0.800000 -> 0.000000"
grep -Fq 'TextureQuality@0;61129;7764 = 0 ' "$sp_v2a/s.1.0.cod24.txt" || fail "v2->v4 clobbered user TextureQuality=0"
[ -f "$pfx_v2a/.sil-bo6-preset-v4" ] && [ ! -e "$pfx_v2a/.sil-bo6-preset-v2" ] || fail "v2->v4 stamp transition failed"

pfx_v2b="$tmp/prefix-v2-custom"
sp_v2b="$pfx_v2b/drive_c/users/player/Documents/Call of Duty/players"
mkdir -p "$sp_v2b"
printf 'bo6-v2:M1:16g:16g:s160:t1:8p:w6:v0.480000\n' > "$pfx_v2b/.sil-bo6-preset-v2"
cat > "$sp_v2b/s.1.0.cod24.txt" <<'TXT'
ShaderQuality@0;19450 = Low // one of [Default, Medium, Low]
DLSSSharpness@0;14317;40397 = 0.350000 // 0.000000 to 1.000000
TXT
bo6_tune_prefix "$pfx_v2b"
grep -Fq 'DLSSSharpness@0;14317;40397 = 0.350000 ' "$sp_v2b/s.1.0.cod24.txt" || fail "v2->v4 clobbered custom DLSSSharpness=0.350000"
[ -f "$pfx_v2b/.sil-bo6-preset-v4" ] && [ ! -e "$pfx_v2b/.sil-bo6-preset-v2" ] || fail "v2->v4 custom stamp transition failed"

# 7c. Non-destructive .sil-bo6-preset-v3 -> .sil-bo6-preset-v4 migration:
#     hardens untouched T3/T4 (>16 GB) SSRQuality (Low/Normal/High -> Off), WaterCausticsMode -> Off,
#     and DepthOfField -> false/Off ONCE while preserving custom user edits (both pre-existing and post-v4).
MOCK_CPU="Apple M3 Max" MOCK_MEM=$((32*GB)) MOCK_PCORES=10 MOCK_GPU=30 bo6_plan_display
MOCK_CPU="Apple M3 Max" bo6_graphics
pfx_v3_t3="$tmp/prefix-v3-t3"
sp_v3_t3="$pfx_v3_t3/drive_c/users/player/Documents/Call of Duty/players"
mkdir -p "$sp_v3_t3"
printf 'bo6-v3:M3:32g:30g:s420:t3:10p:w7:v0.680000\n' > "$pfx_v3_t3/.sil-bo6-preset-v3"
cat > "$sp_v3_t3/s.1.0.cod24.txt" <<'TXT'
ShaderQuality@0;19450 = Low // one of Default, Medium, Low
SSRQuality@0;58437;11445 = Low // one of Off, Low, High
WaterCausticsMode@0;41499;11445 = High Quality // one of Off, Low Quality, High Quality
DepthOfField@0;57752;20945 = true
TextureQuality@0;61129;7764 = 2 // 0 to 3
TXT
bo6_tune_prefix "$pfx_v3_t3"
grep -Fq 'SSRQuality@0;58437;11445 = Off ' "$sp_v3_t3/s.1.0.cod24.txt" || fail "v3->v4 T3 did not harden SSRQuality Low -> Off"
grep -Fq 'WaterCausticsMode@0;41499;11445 = Off ' "$sp_v3_t3/s.1.0.cod24.txt" || fail "v3->v4 T3 did not harden WaterCausticsMode -> Off"
grep -Fxq 'DepthOfField@0;57752;20945 = false' "$sp_v3_t3/s.1.0.cod24.txt" || fail "v3->v4 T3 did not harden DepthOfField -> false"
grep -Fq 'TextureQuality@0;61129;7764 = 2 ' "$sp_v3_t3/s.1.0.cod24.txt" || fail "v3->v4 T3 clobbered custom TextureQuality=2"
[ -f "$pfx_v3_t3/.sil-bo6-preset-v4" ] && [ ! -e "$pfx_v3_t3/.sil-bo6-preset-v3" ] || fail "v3->v4 T3 stamp transition failed"

# Post-v4 user edits to SSRQuality, WaterCausticsMode, and DepthOfField survive subsequent launches!
sed -i '' 's/SSRQuality@0;58437;11445 = Off /SSRQuality@0;58437;11445 = Low /' "$sp_v3_t3/s.1.0.cod24.txt"
sed -i '' 's/WaterCausticsMode@0;41499;11445 = Off /WaterCausticsMode@0;41499;11445 = Low Quality /' "$sp_v3_t3/s.1.0.cod24.txt"
sed -i '' 's/DepthOfField@0;57752;20945 = false/DepthOfField@0;57752;20945 = true/' "$sp_v3_t3/s.1.0.cod24.txt"
bo6_tune_prefix "$pfx_v3_t3"
grep -Fq 'SSRQuality@0;58437;11445 = Low ' "$sp_v3_t3/s.1.0.cod24.txt" || fail "post-v4 user SSRQuality edit clobbered"
grep -Fq 'WaterCausticsMode@0;41499;11445 = Low Quality ' "$sp_v3_t3/s.1.0.cod24.txt" || fail "post-v4 user WaterCausticsMode edit clobbered"
grep -Fxq 'DepthOfField@0;57752;20945 = true' "$sp_v3_t3/s.1.0.cod24.txt" || fail "post-v4 user DepthOfField edit clobbered"

# Tier 4 (M4 Max 64GB) v3 -> v4 hardens untouched SSRQuality High (real cod24 enum Off, Low, High) & Low Quality caustics & @1 DoF enum
MOCK_CUR_RES="3840 2160 120" MOCK_CPU="Apple M4 Max" MOCK_MEM=$((64*GB)) MOCK_PCORES=12 MOCK_GPU=40 bo6_plan_display
MOCK_CPU="Apple M4 Max" bo6_graphics
pfx_v3_t4="$tmp/prefix-v3-t4"
sp_v3_t4="$pfx_v3_t4/drive_c/users/player/Documents/Call of Duty/players"
mkdir -p "$sp_v3_t4"
printf 'bo6-v3:M4:64g:40g:s640:t4:12p:w8:v0.800000\n' > "$pfx_v3_t4/.sil-bo6-preset-v3"
cat > "$sp_v3_t4/s.1.0.cod24.txt" <<'TXT'
ShaderQuality@0;19450 = Low // one of Default, Medium, Low
SSRQuality@0;58437;11445 = High // one of Off, Low, High
WaterCausticsMode@0;41499;11445 = Low Quality // one of Off, Low Quality, High Quality
DepthOfField@1;57752;20945 = On // one of [Off, On]
TXT
bo6_tune_prefix "$pfx_v3_t4"
grep -Fq 'SSRQuality@0;58437;11445 = Off ' "$sp_v3_t4/s.1.0.cod24.txt" || fail "v3->v4 T4 did not harden SSRQuality High -> Off"
grep -Fq 'WaterCausticsMode@0;41499;11445 = Off ' "$sp_v3_t4/s.1.0.cod24.txt" || fail "v3->v4 T4 did not harden WaterCausticsMode Low Quality -> Off"
grep -Fq 'DepthOfField@1;57752;20945 = Off ' "$sp_v3_t4/s.1.0.cod24.txt" || fail "v3->v4 T4 did not harden DepthOfField@1 On -> Off"
[ -f "$pfx_v3_t4/.sil-bo6-preset-v4" ] && [ ! -e "$pfx_v3_t4/.sil-bo6-preset-v3" ] || fail "v3->v4 T4 stamp transition failed"

# Custom SSRQuality=High on T3 v3 prefix (diverged from v3 default Low) survives v3->v4 untouched!
MOCK_CUR_RES="2560 1440 120" MOCK_CPU="Apple M3 Max" MOCK_MEM=$((32*GB)) MOCK_PCORES=10 MOCK_GPU=30 bo6_plan_display
MOCK_CPU="Apple M3 Max" bo6_graphics
pfx_v3_custom="$tmp/prefix-v3-custom-ssr"
sp_v3_custom="$pfx_v3_custom/drive_c/users/player/Documents/Call of Duty/players"
mkdir -p "$sp_v3_custom"
printf 'bo6-v3:M3:32g:30g:s420:t3:10p:w7:v0.680000\n' > "$pfx_v3_custom/.sil-bo6-preset-v3"
cat > "$sp_v3_custom/s.1.0.cod24.txt" <<'TXT'
ShaderQuality@0;19450 = Low // one of Default, Medium, Low
SSRQuality@0;58437;11445 = High // one of Off, Low, High
WaterCausticsMode@0;41499;11445 = High Quality // one of Off, Low Quality, High Quality
DepthOfField@0;57752;20945 = true
TXT
bo6_tune_prefix "$pfx_v3_custom"
grep -Fq 'SSRQuality@0;58437;11445 = High ' "$sp_v3_custom/s.1.0.cod24.txt" || fail "v3->v4 clobbered custom T3 SSRQuality=High"
grep -Fq 'WaterCausticsMode@0;41499;11445 = Off ' "$sp_v3_custom/s.1.0.cod24.txt" || fail "v3->v4 did not harden WaterCausticsMode on custom SSR prefix"
grep -Fxq 'DepthOfField@0;57752;20945 = false' "$sp_v3_custom/s.1.0.cod24.txt" || fail "v3->v4 did not harden DepthOfField on custom SSR prefix"

# Restore M1 Pro 16GB context for sections 8..9
MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((16*GB)) MOCK_PCORES=8 MOCK_GPU=16 bo6_plan_display
MOCK_CPU="Apple M1 Pro" bo6_graphics
pass "non-destructive bo6-v1/v2/v3 -> bo6-v4 migration (incl. T3/T4 SSR=Off, WaterCaustics=Off, DepthOfField=false, DLSSSharpness 0.8->0.0, preserving custom edits)"

# 8. Symlink safety: never modify symlinked config, Documents, or prefix
outside="$tmp/outside.txt"
printf 'ShaderQuality@0;19450 = Default // one of [Default, Low]\n' > "$outside"
pfx_sym="$tmp/prefix-sym"
mkdir -p "$pfx_sym/drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
ln -s "$outside" "$pfx_sym/drive_c/users/player/AppData/Local/Activision/Call of Duty/players/s.1.0.cod24.txt"
bo6_tune_prefix "$pfx_sym"
grep -q 'ShaderQuality@0;19450 = Default' "$outside" || fail "symlinked config outside prefix was modified!"

pfx_link="$tmp/prefix-link"
ln -s "$pfx_sym" "$pfx_link"
bo6_tune_prefix "$pfx_link"
grep -q 'ShaderQuality@0;19450 = Default' "$outside" || fail "symlinked prefix traversed!"
pass "symlink safety guards protect files outside prefix"

# 9. Zero Xcode CLT / python3 dependency check (static audit + shadowed failing python3 in PATH)
for src in "$kit/bo6.sh" "$kit/tools/bo6-profile.sh" "$kit/tools/bo6-crossarch.sh" "$kit/tools/bo6-crossarch-abi.sh"; do
  [ -f "$src" ] || continue
  if grep -nE 'python3?' "$src" >/dev/null 2>&1; then
    fail "forbidden python3 reference found in $src: $(grep -nE 'python3?' "$src")"
  fi
done
nopy_bin="$tmp/no-python-bin"
mkdir -p "$nopy_bin"
cat > "$nopy_bin/python3" <<'STUB'
#!/bin/sh
echo "FAIL: python3 stub invoked" >&2
exit 99
STUB
cp "$nopy_bin/python3" "$nopy_bin/python"
chmod +x "$nopy_bin/python3" "$nopy_bin/python"
pfx_nopy="$tmp/prefix-nopy"
nopy_dir="$pfx_nopy/drive_c/users/player/Documents/Call of Duty/players"
mkdir -p "$nopy_dir/77"
printf 'VideoMemoryScale@0;59710 = 0.850000 // 0.000000 to 2.000000\r\nGPUUploadHeaps@0 = true // false or true\r\n' > "$nopy_dir/s.1.0.cod24.txt"
printf 'WindowsSonicEnable@0 = true // false or true\r\n' > "$nopy_dir/77/g.1.0.l.txt"
(
  PATH="$nopy_bin:$PATH"
  MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((16*GB)) MOCK_PCORES=8 MOCK_GPU=16 bo6_plan_display
  MOCK_CPU="Apple M1 Pro" bo6_graphics
  bo6_snapshot_fresh_defaults "$pfx_nopy" 1
  [ -f "$pfx_nopy/.sil-bo6-initial-v1.json" ] || fail "bo6_snapshot_fresh_defaults failed under shadowed python3"
  bo6_tune_prefix "$pfx_nopy"
)
grep -Fq 'VideoMemoryScale@0;59710 = 0.480000 ' "$nopy_dir/s.1.0.cod24.txt" || fail "bo6_tune_prefix failed under shadowed python3"
grep -Fq 'GPUUploadHeaps@0 = false ' "$nopy_dir/s.1.0.cod24.txt" || fail "bo6_tune_prefix GPUUploadHeaps failed under shadowed python3"
grep -Fq 'WindowsSonicEnable@0 = false ' "$nopy_dir/77/g.1.0.l.txt" || fail "bo6_tune_prefix audio failed under shadowed python3"
pass "zero Xcode CLT / python3 dependency verified statically and under shadowed failing python3"

echo "ALL BO6 PROFILE & CONFIG TUNER CHECKS PASSED"
