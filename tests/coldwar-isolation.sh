#!/bin/bash
# Offline checks, all paths and the private server are fixtures.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-$root/kit}
. "$kit/tools/coldwar-crossarch.sh"
tmp=$(mktemp -d)
decoy_pids=()
cleanup_cw_test() {
  local p
  for p in ${decoy_pids[@]+"${decoy_pids[@]}"}; do
    kill -KILL "$p" 2>/dev/null || true
  done
  rm -rf "$tmp"
}
trap cleanup_cw_test EXIT
export HOME="$tmp/mac" SIL_HOME="$tmp/Siliconium"
home="$SIL_HOME"
export WINEPREFIX="$home/prefix-coldwar-crossarch"
die() { echo "$*" >&2; exit 1; }
users="$WINEPREFIX/drive_c/users"
sourceDir="$HOME/Documents/Call Of Duty Black Ops Cold War/player"
importDir="$users/test/Documents/Call Of Duty Black Ops Cold War/player"
mkdir -p "$users/"{test,Public,Default} "$sourceDir" "$tmp/unrelated"
ln -s "$tmp/unrelated" "$users/other"
ln -s "$HOME/Documents" "$users/test/Documents"
echo original > "$sourceDir/config.ini"
coldwar_documents
test ! -L "$users/test/Documents"
test ! -e "$importDir/config.ini"
test ! -e "$tmp/unrelated/Documents"
test ! -e "$users/Default/Documents"
test ! -e "$users/Public/Documents"
mkdir -p "$home/prefix-coldwar-native"
touch "$home/prefix-coldwar-native/system.reg"
coldwar_documents
cmp "$sourceDir/config.ini" "$importDir/config.ini"
echo local > "$importDir/config.ini"
coldwar_documents
test "$(cat "$sourceDir/config.ini")" = original
test "$(cat "$importDir/config.ini")" = local
mkdir -p "$users/redirected"
ln -s "$tmp/unrelated" "$users/redirected/Documents"
if (coldwar_documents) >/dev/null 2>&1; then exit 1; fi
test -L "$users/redirected/Documents"
test ! -e "$tmp/unrelated/Call Of Duty Black Ops Cold War"
echo "PASS isolated profile, migration and linked folder checks"

sysctl() {
  case "$2" in
    machdep.cpu.brand_string) echo 'Apple M1 Pro' ;;
    hw.memsize) echo "${MOCK_MEM:-17179869184}" ;;
    hw.perflevel0.physicalcpu) echo 8 ;;
    *) return 1 ;;
  esac
}
ioreg() { printf '"gpu-core-count" = %s\n' "$coresForTest"; }
unset COLDWAR_D3DM_MTL4 COLDWAR_METALFX COLDWAR_CA_DRAWABLES COLDWAR_D3DM_BOUNDS_CHECK \
      COLDWAR_D3DM_POSITION_INVARIANCE COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO CW_D3DM_SAMPLE_NAN_TO_ZERO \
      COLDWAR_D3DM_FLUSH_POS_INF_TO_NAN CW_D3DM_FLUSH_POS_INF_TO_NAN \
      COLDWAR_D3DM_EXE_OVERRIDE COLDWAR_FLUSH_FRAG_NAN COLDWAR_SKIP_TESS COLDWAR_D3DM_FAST_IR \
      COLDWAR_D3DM_RGB32_TYPED_BUFFERS CW_D3DM_RGB32_TYPED_BUFFERS D3DM_SUPPORT_RGB32_TYPED_BUFFERS \
      COLDWAR_D3DM_FORCE_RTZ_TEXWRITE CW_D3DM_FORCE_RTZ_TEXWRITE D3DM_FORCE_RTZ_TEXWRITE \
      COLDWAR_SAMPLE_NAN_STAGE_MASK CW_SAMPLE_NAN_STAGE_MASK SIL_SAMPLE_NAN_STAGE_MASK \
      COLDWAR_METAL4_OPT SIL_METAL4_OPT COLDWAR_STAGE_BC SIL_STAGE_BC \
      COLDWAR_BC_STAGE_MASK SIL_BC_STAGE_MASK COLDWAR_MTLFX_REACTIVE_MODE SIL_MTLFX_REACTIVE_MODE \
      COLDWAR_VRAM_BUDGET_MB CW_VRAM_BUDGET_MB SIL_VRAM_BUDGET_MB SIL_IR_COHERENT_MASK \
      COLDWAR_CAP_FIX CW_CAP_FIX SIL_CAP_FIX SIL_EFT_W3D_FIX
cw_sbm=""
cw_snm=""
if [ -f "$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib" ]; then
  cw_sbm=".sbm100"
fi
export MW19_D3DM_MTL4=0 MW19_CA_DRAWABLES=2 MW19_METALFX=0 MW19_D3DM_FAST_IR=1
coresForTest=16
coldwar_graphics
test "$D3DM_MTL4/$D3DM_ENABLE_METALFX/$WINE_METAL_MAX_DRAWABLES/$D3DM_BOUNDS_CHECK/$D3DM_POSITION_INVARIANCE/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/$D3DM_FORCE_RTZ_TEXWRITE" = '1/1/3/1/0/1/1'
test "$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_EXE_OVERRIDE/${SIL_IR_COHERENT_MASK-<unset>}" = '1/1/gotg.exe/<unset>'
test "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.coldwar.crossarch.mtl1${cw_sbm}.snan1.fnan1.rgb1.rtz1${cw_snm}"
coresForTest=14
coldwar_graphics
test "$WINE_METAL_MAX_DRAWABLES" = 2
export COLDWAR_D3DM_MTL4=0 COLDWAR_CA_DRAWABLES=3 COLDWAR_METALFX=0
coldwar_graphics
test "$D3DM_MTL4/$D3DM_ENABLE_METALFX/$WINE_METAL_MAX_DRAWABLES" = '0/0/3'
test "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.coldwar.crossarch.mtl0${cw_sbm}.snan1.fnan1.rgb1.rtz1${cw_snm}"
export COLDWAR_D3DM_MTL4=bad COLDWAR_CA_DRAWABLES=4 COLDWAR_METALFX=bad
coldwar_graphics
test "$D3DM_MTL4/$D3DM_ENABLE_METALFX/$WINE_METAL_MAX_DRAWABLES" = '1/1/2'
test "$MW19_D3DM_MTL4/$MW19_CA_DRAWABLES/$MW19_METALFX/$MW19_D3DM_FAST_IR" = '0/2/0/1'
# Verify IR / override / tessellation toggles isolate Metal shader caches
unset COLDWAR_D3DM_MTL4 COLDWAR_CA_DRAWABLES COLDWAR_METALFX
COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO=1 COLDWAR_D3DM_FLUSH_POS_INF_TO_NAN=0 COLDWAR_D3DM_POSITION_INVARIANCE=1 COLDWAR_FLUSH_FRAG_NAN=0 COLDWAR_SKIP_TESS=1 coldwar_graphics
test "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.coldwar.crossarch.mtl1${cw_sbm}.snan1.pi1.ov1.nt1.rgb1.rtz1${cw_snm}"
COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO=0 COLDWAR_D3DM_FLUSH_POS_INF_TO_NAN=1 coldwar_graphics
test "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "<unset>/io.siliconium.coldwar.crossarch.mtl1${cw_sbm}.fnan1.rgb1.rtz1"
COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO=1 COLDWAR_D3DM_FLUSH_POS_INF_TO_NAN=1 coldwar_graphics
test "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.coldwar.crossarch.mtl1${cw_sbm}.snan1.fnan1.rgb1.rtz1${cw_snm}"
COLDWAR_AGX3_HOIST=1 coldwar_graphics
test "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.coldwar.crossarch.mtl1${cw_sbm}.snan1.fnan1.hoist1.rgb1.rtz1${cw_snm}"
COLDWAR_METALFE_REASSOCIATE=1 coldwar_graphics
test "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.coldwar.crossarch.mtl1${cw_sbm}.snan1.fnan1.reassoc1.rgb1.rtz1${cw_snm}"
COLDWAR_D3DM_FAST_IR=1 coldwar_graphics
test "${D3DM_BOUNDS_CHECK}/${D3DM_SAMPLE_NAN_TO_ZERO}/${D3DM_FLUSH_POS_INF_TO_NAN}/${D3DM_SUPPORT_RGB32_TYPED_BUFFERS}/${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}" = "0/0/0/0/<unset>/<unset>"
test "$DIRHELPER_USER_DIR_SUFFIX" = io.siliconium.coldwar.crossarch.mtl1.fast.rgb0
coldwar_graphics
test "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.coldwar.crossarch.mtl1${cw_sbm}.snan1.fnan1.rgb1.rtz1${cw_snm}"
# Verify Safety Triad defaults (RGB32=1, RTZ=1, full-stage nan=1,1 with snm=<unset>) + Metal 4 opt stage-BC/reactive/VRAM + opt-in/opt-out + fail-closed without dylib
cw_m4_kit="$tmp/cw-m4-kit"
mkdir -p "$cw_m4_kit/payload/dx12"
: > "$cw_m4_kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
(
  kit="$cw_m4_kit"
  coldwar_graphics
  test "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}/${D3DM_FORCE_RTZ_TEXWRITE:-}/${D3DM_SAMPLE_NAN_TO_ZERO:-}/${D3DM_FLUSH_POS_INF_TO_NAN:-}/${SIL_BC_STAGE_MASK:-}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/${SIL_MTLFX_REACTIVE_MODE:-}/${SIL_VRAM_BUDGET_MB-<unset>}/${SIL_IR_COHERENT_MASK-<unset>}/${D3DM_EXE_OVERRIDE:-}" = "1/1/1/1/0x100/<unset>/0/6144/<unset>/gotg.exe"
  test "$DIRHELPER_USER_DIR_SUFFIX" = io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1
  # Universal Hook 5 RAM scaling (8..64 GB) + repeated-call 16->32 GB non-bleed + overrides/precedence
  GB=1073741824
  for spec in "8:3584" "12:3584" "16:6144" "18:8192" "20:8192" "24:<unset>" "32:<unset>" "64:<unset>"; do
    IFS=: read -r ram want <<< "$spec"
    MOCK_MEM=$((ram*GB)) coldwar_graphics
    test "${SIL_VRAM_BUDGET_MB-<unset>}" = "$want"
    test "$DIRHELPER_USER_DIR_SUFFIX" = io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1
  done
  MOCK_MEM=$((16*GB)) COLDWAR_VRAM_BUDGET_MB=0 coldwar_graphics
  test "${SIL_VRAM_BUDGET_MB-<unset>}" = "<unset>"
  MOCK_MEM=$((16*GB)) CW_VRAM_BUDGET_MB=0 coldwar_graphics
  test "${SIL_VRAM_BUDGET_MB-<unset>}" = "<unset>"
  MOCK_MEM=$((16*GB)) SIL_VRAM_BUDGET_MB=0 coldwar_graphics
  test "${SIL_VRAM_BUDGET_MB-<unset>}" = "<unset>"
  MOCK_MEM=$((16*GB)) COLDWAR_VRAM_BUDGET_MB=1024 coldwar_graphics
  test "${SIL_VRAM_BUDGET_MB-<unset>}" = "<unset>"
  MOCK_MEM=$((16*GB)) COLDWAR_VRAM_BUDGET_MB=5120 CW_VRAM_BUDGET_MB=4096 coldwar_graphics
  test "${SIL_VRAM_BUDGET_MB-<unset>}" = "5120"
  unset SIL_VRAM_BUDGET_MB
  MOCK_MEM=$((32*GB)) CW_VRAM_BUDGET_MB=4096 coldwar_graphics
  test "${SIL_VRAM_BUDGET_MB-<unset>}" = "4096"
  unset SIL_VRAM_BUDGET_MB
  MOCK_MEM=$((16*GB)) SIL_VRAM_BUDGET_MB=4608 coldwar_graphics
  test "${SIL_VRAM_BUDGET_MB-<unset>}" = "4608"
  unset SIL_VRAM_BUDGET_MB
  # RTZ override precedence (COLDWAR_* > CW_* > D3DM_*) and off/unset/invalid handling
  (
    export COLDWAR_D3DM_FORCE_RTZ_TEXWRITE=0
    coldwar_graphics
    test "${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "0/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz0"
  )
  (
    export CW_D3DM_FORCE_RTZ_TEXWRITE=0 D3DM_FORCE_RTZ_TEXWRITE=1
    coldwar_graphics
    test "${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "0/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz0"
  )
  (
    export COLDWAR_D3DM_FORCE_RTZ_TEXWRITE=1 CW_D3DM_FORCE_RTZ_TEXWRITE=0
    coldwar_graphics
    test "${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "1/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1"
  )
  (
    export D3DM_FORCE_RTZ_TEXWRITE=0
    coldwar_graphics
    test "${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "0/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz0"
  )
  (
    export COLDWAR_D3DM_FORCE_RTZ_TEXWRITE=off D3DM_FORCE_RTZ_TEXWRITE=1
    coldwar_graphics
    test "${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "<unset>/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1"
  )
  (
    export CW_D3DM_FORCE_RTZ_TEXWRITE=unset D3DM_FORCE_RTZ_TEXWRITE=1
    coldwar_graphics
    test "${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "<unset>/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1"
  )
  (
    export COLDWAR_D3DM_FORCE_RTZ_TEXWRITE=bogus
    coldwar_graphics
    test "${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "1/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1"
  )
  # RGB32 override precedence (COLDWAR_* > CW_* > D3DM_*) and invalid fallback
  (
    export COLDWAR_D3DM_RGB32_TYPED_BUFFERS=0
    coldwar_graphics
    test "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}/$DIRHELPER_USER_DIR_SUFFIX" = "0/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb0.rtz1"
  )
  (
    export CW_D3DM_RGB32_TYPED_BUFFERS=0 D3DM_SUPPORT_RGB32_TYPED_BUFFERS=1
    coldwar_graphics
    test "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}/$DIRHELPER_USER_DIR_SUFFIX" = "0/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb0.rtz1"
  )
  (
    export COLDWAR_D3DM_RGB32_TYPED_BUFFERS=1 CW_D3DM_RGB32_TYPED_BUFFERS=0
    coldwar_graphics
    test "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}/$DIRHELPER_USER_DIR_SUFFIX" = "1/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1"
  )
  (
    export D3DM_SUPPORT_RGB32_TYPED_BUFFERS=0
    coldwar_graphics
    test "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}/$DIRHELPER_USER_DIR_SUFFIX" = "0/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb0.rtz1"
  )
  (
    export COLDWAR_D3DM_RGB32_TYPED_BUFFERS=bogus
    coldwar_graphics
    test "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}/$DIRHELPER_USER_DIR_SUFFIX" = "1/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1"
  )
  # Sample NaN stage mask overrides and clean opt-out (COLDWAR_* > CW_* > SIL_*)
  (
    export COLDWAR_SAMPLE_NAN_STAGE_MASK=compute,fragment
    coldwar_graphics
    test "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "compute,fragment/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1.snm104"
  )
  (
    export CW_SAMPLE_NAN_STAGE_MASK=0x004 SIL_SAMPLE_NAN_STAGE_MASK=0x100
    coldwar_graphics
    test "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "0x004/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1.snm004"
  )
  (
    export COLDWAR_SAMPLE_NAN_STAGE_MASK=off SIL_SAMPLE_NAN_STAGE_MASK=0x100
    coldwar_graphics
    test "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "<unset>/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1"
  )
  (
    export CW_SAMPLE_NAN_STAGE_MASK=unset SIL_SAMPLE_NAN_STAGE_MASK=0x100
    coldwar_graphics
    test "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "<unset>/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1"
  )
  # Stage-BC opt-out preserves explicit opt-in sample NaN mask independently (and leaves it unset by default)
  (
    export COLDWAR_STAGE_BC=0
    coldwar_graphics
    test "${SIL_BC_STAGE_MASK-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "<unset>/<unset>/io.siliconium.coldwar.crossarch.mtl1.snan1.fnan1.rgb1.rtz1"
  )
  (
    export COLDWAR_STAGE_BC=0 COLDWAR_SAMPLE_NAN_STAGE_MASK=0x100
    coldwar_graphics
    test "${SIL_BC_STAGE_MASK-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "<unset>/0x100/io.siliconium.coldwar.crossarch.mtl1.snan1.fnan1.rgb1.rtz1.snm100"
  )
  MOCK_MEM=$((16*GB)) COLDWAR_BC_STAGE_MASK="cs,fs" COLDWAR_MTLFX_REACTIVE_MODE=1 coldwar_graphics
  test "${SIL_BC_STAGE_MASK:-}/${SIL_MTLFX_REACTIVE_MODE:-}" = "cs,fs/1"
  test "$DIRHELPER_USER_DIR_SUFFIX" = io.siliconium.coldwar.crossarch.mtl1.sbm104.snan1.fnan1.rgb1.rtz1
  COLDWAR_STAGE_BC=0 COLDWAR_MTLFX_REACTIVE_MODE=off COLDWAR_D3DM_RGB32_TYPED_BUFFERS=0 COLDWAR_D3DM_FORCE_RTZ_TEXWRITE=0 COLDWAR_SAMPLE_NAN_STAGE_MASK=off coldwar_graphics
  test "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}/${D3DM_FORCE_RTZ_TEXWRITE:-}/${SIL_BC_STAGE_MASK-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/${SIL_MTLFX_REACTIVE_MODE-<unset>}" = "0/0/<unset>/<unset>/<unset>"
  test "$DIRHELPER_USER_DIR_SUFFIX" = io.siliconium.coldwar.crossarch.mtl1.snan1.fnan1.rgb0.rtz0
  unset D3DM_SUPPORT_RGB32_TYPED_BUFFERS D3DM_FORCE_RTZ_TEXWRITE SIL_IR_FLUSH_FRAG_NAN
  SIL_IR_FLUSH_FRAG_NAN=0 coldwar_graphics
  test "${SIL_IR_FLUSH_FRAG_NAN-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "0/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1.ffn0"
  unset SIL_IR_FLUSH_FRAG_NAN
  COLDWAR_IR_FLUSH_FRAG_NAN=1 SIL_IR_FLUSH_FRAG_NAN=0 coldwar_graphics
  test "${SIL_IR_FLUSH_FRAG_NAN-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "1/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1.ffn1"
  unset SIL_IR_FLUSH_FRAG_NAN
  COLDWAR_IR_FLUSH_FRAG_NAN=off SIL_IR_FLUSH_FRAG_NAN=1 coldwar_graphics
  test "${SIL_IR_FLUSH_FRAG_NAN-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "<unset>/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1"
  (
    export COLDWAR_METAL4_OPT=0 SIL_IR_FLUSH_FRAG_NAN=1 SIL_SAMPLE_NAN_STAGE_MASK=0x104
    coldwar_graphics
    test "${SIL_BC_STAGE_MASK-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/${SIL_MTLFX_REACTIVE_MODE-<unset>}/${SIL_VRAM_BUDGET_MB-<unset>}/${SIL_IR_FLUSH_FRAG_NAN-<unset>}" = "<unset>/<unset>/<unset>/<unset>/<unset>"
    test "${SIL_CAP_FIX-<unset>}/${SIL_EFT_W3D_FIX-<unset>}" = "1/0"
    test "$DIRHELPER_USER_DIR_SUFFIX" = io.siliconium.coldwar.crossarch.mtl1.snan1.fnan1.rgb1.rtz1
  )
  # Cold War Hook 7 (SIL_CAP_FIX=1) with ZERO .eft1 (0 eft_w3d shaders), opt-outs, precedence, and fail-closed without dylib
  (
    export SIL_EFT_W3D_FIX=1
    coldwar_graphics
    test "${SIL_CAP_FIX-<unset>}/${SIL_EFT_W3D_FIX-<unset>}" = "1/0"
    test "$DIRHELPER_USER_DIR_SUFFIX" = io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1
    COLDWAR_CAP_FIX=0 coldwar_graphics
    test "${SIL_CAP_FIX-<unset>}/${SIL_EFT_W3D_FIX-<unset>}" = "0/0"
    CW_CAP_FIX=0 coldwar_graphics
    test "${SIL_CAP_FIX-<unset>}/${SIL_EFT_W3D_FIX-<unset>}" = "0/0"
    SIL_CAP_FIX=0 coldwar_graphics
    test "${SIL_CAP_FIX-<unset>}/${SIL_EFT_W3D_FIX-<unset>}" = "0/0"
    COLDWAR_CAP_FIX=1 SIL_CAP_FIX=0 coldwar_graphics
    test "${SIL_CAP_FIX-<unset>}/${SIL_EFT_W3D_FIX-<unset>}" = "1/0"
    test "$DIRHELPER_USER_DIR_SUFFIX" = io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1
  )
  (
    kit="$tmp/empty-cw-kit"
    export SIL_IR_FLUSH_FRAG_NAN=1 SIL_SAMPLE_NAN_STAGE_MASK=0x104
    coldwar_graphics
    test "${SIL_BC_STAGE_MASK-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/${SIL_MTLFX_REACTIVE_MODE-<unset>}/${SIL_VRAM_BUDGET_MB-<unset>}/${SIL_IR_FLUSH_FRAG_NAN-<unset>}" = "<unset>/<unset>/<unset>/<unset>/<unset>"
    test "${SIL_CAP_FIX-<unset>}/${SIL_EFT_W3D_FIX-<unset>}" = "0/0"
    test "$DIRHELPER_USER_DIR_SUFFIX" = io.siliconium.coldwar.crossarch.mtl1.snan1.fnan1.rgb1.rtz1
  )
)
# Verify kit/coldwar.sh wires libdx12-metal4-opt-arm64.dylib strictly on game launch (including SIL_CAP_FIX=1) and isolates T9ModManager.exe
grep -Fq 'libdx12-metal4-opt-arm64.dylib' "$kit/coldwar.sh"
grep -Fq 'COLDWAR_METAL4_OPT' "$kit/coldwar.sh"
grep -Fq 'coldwar_eff_cap_fix' "$kit/coldwar.sh"
grep -Fq 'env -u DIRHELPER_USER_DIR_SUFFIX -u D3DM_FORCE_RTZ_TEXWRITE -u SIL_BC_STAGE_MASK -u SIL_SAMPLE_NAN_STAGE_MASK -u SIL_MTLFX_REACTIVE_MODE -u SIL_VRAM_BUDGET_MB -u SIL_CAP_FIX -u SIL_EFT_W3D_FIX "$wine" '\''C:\T9Mod\T9ModManager.exe'\''' "$kit/coldwar.sh"
grep -Fq 'rtz=%s' "$kit/coldwar.sh"
grep -Fq 'snm=%s' "$kit/coldwar.sh"
grep -Fq 'cap=%s' "$kit/coldwar.sh"
echo "PASS Cold War ARM64 graphics defaults, Metal 4 Safety Triad (.sbm100.snan1.fnan1.rgb1.rtz1, full-stage nan=1,1 with opt-in snm) + Hook 5 VRAM scaling (8..64GB), T9ModManager isolation, and opt-outs"

for title in coldwar mw19 bo7 mw4; do
  bin="$home/cache/$title-crossarch-engine/bin"
  mkdir -p "$bin" "$home/prefix-$title-crossarch"
  cat >"$bin/wineserver" <<'SERVER'
#!/bin/bash
printf '%s %s %s\n' "$0" "$WINEPREFIX" "$*" >> "$SIL_HOME/calls"
SERVER
  chmod +x "$bin/wineserver"
done
/bin/bash "$kit/launch.sh" stop coldwar
expected_stop=$(printf '%s %s -k\n%s %s -w' \
  "$home/cache/coldwar-crossarch-engine/bin/wineserver" "$WINEPREFIX" \
  "$home/cache/coldwar-crossarch-engine/bin/wineserver" "$WINEPREFIX")
test "$(cat "$home/calls")" = "$expected_stop"
mv "$WINEPREFIX" "$WINEPREFIX.real"
ln -s "$home/prefix-mw19-crossarch" "$WINEPREFIX"
if /bin/bash "$kit/launch.sh" stop coldwar; then exit 1; fi
test "$(wc -l < "$home/calls")" -eq 2
rm -f "$WINEPREFIX"
mv "$WINEPREFIX.real" "$WINEPREFIX"
echo "PASS only the Cold War server receives Stop"

# Verify universal M1-M6+ Safety Triad (full-stage nan=1,1 with snm unset by default + opt-in override, RTZ=1, RGB32=1), overrides, and sanitized .os<build> suffix
sysctl() {
  case "$2" in
    machdep.cpu.brand_string) echo "${MOCK_CPU:-Apple M1 Pro}" ;;
    hw.memsize) echo 17179869184 ;;
    hw.perflevel0.physicalcpu) echo 8 ;;
    kern.osversion) echo "${MOCK_OSBUILD:-26C62}" ;;
    *) return 1 ;;
  esac
}
unset COLDWAR_OS_BUILD COLDWAR_D3DM_MTL4 COLDWAR_METALFX COLDWAR_CA_DRAWABLES \
      COLDWAR_D3DM_BOUNDS_CHECK COLDWAR_D3DM_POSITION_INVARIANCE \
      COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO CW_D3DM_SAMPLE_NAN_TO_ZERO \
      COLDWAR_D3DM_FLUSH_POS_INF_TO_NAN CW_D3DM_FLUSH_POS_INF_TO_NAN \
      COLDWAR_D3DM_FORCE_RTZ_TEXWRITE CW_D3DM_FORCE_RTZ_TEXWRITE D3DM_FORCE_RTZ_TEXWRITE \
      COLDWAR_D3DM_RGB32_TYPED_BUFFERS CW_D3DM_RGB32_TYPED_BUFFERS D3DM_SUPPORT_RGB32_TYPED_BUFFERS \
      COLDWAR_SAMPLE_NAN_STAGE_MASK CW_SAMPLE_NAN_STAGE_MASK SIL_SAMPLE_NAN_STAGE_MASK \
      COLDWAR_D3DM_EXE_OVERRIDE COLDWAR_FLUSH_FRAG_NAN COLDWAR_SKIP_TESS COLDWAR_D3DM_FAST_IR
cw_optin_snm="<unset>"
cw_optin_tag=""
if [ -n "$cw_sbm" ]; then
  cw_optin_snm="0x100"
  cw_optin_tag=".snm100"
fi
MOCK_CPU="Apple M1 Pro" MOCK_OSBUILD="26C62" coldwar_graphics
test "$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$D3DM_FORCE_RTZ_TEXWRITE/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/$DIRHELPER_USER_DIR_SUFFIX" = "1/1/<unset>/1/1/io.siliconium.coldwar.crossarch.mtl1${cw_sbm}.snan1.fnan1.rgb1.rtz1.os26C62"
MOCK_CPU="Apple M2 Pro" MOCK_OSBUILD="26C62" coldwar_graphics
test "$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$D3DM_FORCE_RTZ_TEXWRITE/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/$DIRHELPER_USER_DIR_SUFFIX" = "1/1/<unset>/1/1/io.siliconium.coldwar.crossarch.mtl1${cw_sbm}.snan1.fnan1.rgb1.rtz1.os26C62"
MOCK_CPU="Apple M3 Max" COLDWAR_OS_BUILD="26C62-beta/1!" coldwar_graphics
test "$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$D3DM_FORCE_RTZ_TEXWRITE/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/$DIRHELPER_USER_DIR_SUFFIX" = "1/1/<unset>/1/1/io.siliconium.coldwar.crossarch.mtl1${cw_sbm}.snan1.fnan1.rgb1.rtz1.os26C62beta1"
MOCK_CPU="Apple M4 Max" MOCK_OSBUILD="26C62" coldwar_graphics
test "$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$D3DM_FORCE_RTZ_TEXWRITE/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/$DIRHELPER_USER_DIR_SUFFIX" = "1/1/<unset>/1/1/io.siliconium.coldwar.crossarch.mtl1${cw_sbm}.snan1.fnan1.rgb1.rtz1.os26C62"
MOCK_CPU="Apple M5 Max" MOCK_OSBUILD="26C62" coldwar_graphics
test "$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$D3DM_FORCE_RTZ_TEXWRITE/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/$DIRHELPER_USER_DIR_SUFFIX" = "1/1/<unset>/1/1/io.siliconium.coldwar.crossarch.mtl1${cw_sbm}.snan1.fnan1.rgb1.rtz1.os26C62"
MOCK_CPU="Apple M6 Ultra" MOCK_OSBUILD="26C62" coldwar_graphics
test "$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$D3DM_FORCE_RTZ_TEXWRITE/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/$DIRHELPER_USER_DIR_SUFFIX" = "1/1/<unset>/1/1/io.siliconium.coldwar.crossarch.mtl1${cw_sbm}.snan1.fnan1.rgb1.rtz1.os26C62"
MOCK_CPU="Apple M5 Max" COLDWAR_SAMPLE_NAN_STAGE_MASK=0x100 MOCK_OSBUILD="26C62" coldwar_graphics
test "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$DIRHELPER_USER_DIR_SUFFIX" = "${cw_optin_snm}/io.siliconium.coldwar.crossarch.mtl1${cw_sbm}.snan1.fnan1.rgb1.rtz1${cw_optin_tag}.os26C62"
unset SIL_SAMPLE_NAN_STAGE_MASK
MOCK_CPU="Apple M2 Pro" COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO=0 COLDWAR_D3DM_FLUSH_POS_INF_TO_NAN=0 MOCK_OSBUILD="26C62" coldwar_graphics
test "$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/$D3DM_FORCE_RTZ_TEXWRITE/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/$DIRHELPER_USER_DIR_SUFFIX" = "0/0/<unset>/1/1/io.siliconium.coldwar.crossarch.mtl1${cw_sbm}.rgb1.rtz1.os26C62"
MOCK_CPU="Apple M2 Pro" COLDWAR_D3DM_FAST_IR=1 MOCK_OSBUILD="26C62" coldwar_graphics
test "$D3DM_BOUNDS_CHECK/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}/${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/$DIRHELPER_USER_DIR_SUFFIX" = "0/0/0/<unset>/<unset>/0/io.siliconium.coldwar.crossarch.mtl1.fast.rgb0.os26C62"
echo "PASS Cold War universal M1-M6+ Safety Triad (full-stage nan=1,1 with opt-in snm, RTZ=1, RGB32=1), overrides, and .os<build> cache suffix"

# Verify MetalFX graceful degradation, GPTK 4 version/ABI warnings, engine sig, and *.so staging check
gptk="$home/cache/gptk4"
overlay="$tmp/stub-overlay.tar.xz"
printf 'stub-overlay' > "$overlay"
mkdir -p "$gptk/D3DMetal.framework/Versions/A" "$gptk/CrossArchitecture.framework/Versions/A" \
         "$gptk/external" "$gptk/wine/aarch64-unix" "$gptk/wine/aarch64-windows"
printf 'D3DMetal-4.0b4\n' > "$gptk/VERSION"
printf 'd3dmetal' > "$gptk/D3DMetal.framework/Versions/A/D3DMetal"
printf 'ca-fw' > "$gptk/CrossArchitecture.framework/Versions/A/CrossArchitecture"
printf 'd3dshared' > "$gptk/external/libd3dshared.dylib"
printf 'libca-so' > "$gptk/wine/aarch64-unix/libcrossarchitecture.so"
for dll in libcrossarchitecture.dll dxgi.dll d3d12core.dll d3d12.dll; do
  printf '%s' "$dll" > "$gptk/wine/aarch64-windows/$dll"
done
os="27.3"
coldwar_check_kit
# Without nvngx-on-metalfx.dll, coldwar_graphics degrades D3DM_ENABLE_METALFX=0 gracefully
mfx_out=$(MOCK_CPU="Apple M2 Pro" coldwar_graphics)
echo "$mfx_out" | grep -Fq "missing nvngx-on-metalfx.dll"
MOCK_CPU="Apple M2 Pro" coldwar_graphics >/dev/null
test "$D3DM_ENABLE_METALFX/$coldwar_metalfx_degraded" = "0/1"
# With nvngx-on-metalfx.dll present, MetalFX stays enabled and engine sig updates
sig1=$(coldwar_engine_sig)
printf 'mfx-dll' > "$gptk/wine/aarch64-windows/nvngx-on-metalfx.dll"
MOCK_CPU="Apple M2 Pro" coldwar_graphics >/dev/null
test "$D3DM_ENABLE_METALFX/$coldwar_metalfx_degraded" = "1/0"
sig2=$(coldwar_engine_sig)
test "$sig1" != "$sig2"
printf 'extra-so' > "$gptk/wine/aarch64-unix/libextra.so"
sig3=$(coldwar_engine_sig)
test "$sig2" != "$sig3"
rm -f "$gptk/wine/aarch64-unix/libextra.so"

cw_wlog="$tmp/cw-warn.log"
: > "$cw_wlog"
if coldwar_warn_gptk4_compat "D3DMetal-4.0b4" "" "$cw_wlog" "27.3" 1 >/dev/null; then exit 1; fi
test ! -s "$cw_wlog"
if coldwar_warn_gptk4_compat "D3DMetal-4.0b3" "" "$cw_wlog" "27.2.1" 1 >/dev/null; then exit 1; fi
coldwar_warn_gptk4_compat "D3DMetal-4.0b3" "" "$cw_wlog" "27.3" 1 >/dev/null
grep -Fq "older than 4.0b4 on macOS 27.3" "$cw_wlog"
: > "$cw_wlog"
coldwar_warn_gptk4_compat "D3DMetal-4.0b5" "" "$cw_wlog" "27.3" 1 >/dev/null
grep -Fq "coldwar-crossarch-abi.sh fell back to standard ABI on newer GPTK 4 (D3DMetal-4.0b5)" "$cw_wlog"
: > "$cw_wlog"
if coldwar_warn_gptk4_compat "D3DMetal-4.0b5" "gptk4b4" "$cw_wlog" "27.3" 1 >/dev/null; then exit 1; fi
if coldwar_warn_gptk4_compat "D3DMetal-4.0b5" "" "$cw_wlog" "27.3" 0 >/dev/null; then exit 1; fi
echo "PASS Cold War GPTK 4 kit/sig checks, MetalFX fallback, and version/ABI warnings"

# Verify bounded wineserver stop escalates to -k9 on hanging -w
hang_ws="$tmp/hang-wineserver"
hang_log="$tmp/hang-ws.log"
cat > "$hang_ws" <<'HANGWS'
#!/bin/bash
printf '%s\n' "$*" >> "$HANG_LOG"
if [ "${1:-}" = "-w" ]; then
  sleep 30
fi
exit 0
HANGWS
chmod +x "$hang_ws"
: > "$hang_log"
HANG_LOG="$hang_log" COLDWAR_WS_STOP_TICKS=2 coldwar_stop_wineserver "$hang_ws"
grep -Fxq -- "-k" "$hang_log"
grep -Fxq -- "-w" "$hang_log"
grep -Fxq -- "-k9" "$hang_log"
echo "PASS Cold War bounded wineserver stop escalates to -k9 on hang"

# Verify cleanup_coldwar stops wineserver when COLDWAR_T9=0 (and preserves it when T9 is open)
cw_clean_calls="$tmp/cw-clean-calls.log"
cat > "$tmp/cw-clean-ws" <<'CWS'
#!/bin/bash
printf '%s\n' "$*" >> "$CW_CLEAN_LOG"
exit 0
CWS
chmod +x "$tmp/cw-clean-ws"
(
  # Extract and exercise cleanup_coldwar logic directly with stubbed WINESERVER
  CW_CLEAN_LOG="$cw_clean_calls"
  export CW_CLEAN_LOG
  WINESERVER="$tmp/cw-clean-ws"
  gpctl=/nonexistent
  dm_bin=/nonexistent
  dm_pid=""
  dm_switched=0
  game_started=0
  cache="$tmp/cw-cache"
  mkdir -p "$cache"
  eval "$(sed -n '/^cleanup_coldwar() {/,/^}/p' "$kit/coldwar.sh")"

  # Case 1: COLDWAR_T9=0, t9_open=0, cw_server_started=1, cw_stop_server_on_exit=1 -> stops wineserver
  : > "$cw_clean_calls"
  COLDWAR_T9=0 t9_open=0 cw_server_started=1 cw_stop_server_on_exit=1 _cw_cleaned=0
  cleanup_coldwar
  grep -Fxq -- "-k" "$cw_clean_calls"
  grep -Fxq -- "-w" "$cw_clean_calls"

  # Case 2: COLDWAR_T9=0, t9_open=1 -> does NOT kill running T9 session's wineserver
  : > "$cw_clean_calls"
  COLDWAR_T9=0 t9_open=1 cw_server_started=1 cw_stop_server_on_exit=1 _cw_cleaned=0
  cleanup_coldwar
  test ! -s "$cw_clean_calls"

  # Case 3: COLDWAR_T9=1, t9_open=0 -> keeps wineserver alive for T9 Mod Manager
  : > "$cw_clean_calls"
  COLDWAR_T9=1 t9_open=0 cw_server_started=1 cw_stop_server_on_exit=1 _cw_cleaned=0
  cleanup_coldwar
  test ! -s "$cw_clean_calls"

  # Case 4: COLDWAR_T9=0 before T9 probe completes (cw_stop_server_on_exit=0) -> does NOT kill wineserver
  : > "$cw_clean_calls"
  COLDWAR_T9=0 t9_open=0 cw_server_started=1 cw_stop_server_on_exit=0 _cw_cleaned=0
  cleanup_coldwar
  test ! -s "$cw_clean_calls"
)
echo "PASS cleanup_coldwar stops wineserver when COLDWAR_T9=0 without disrupting T9 sessions"

# Regression: coldwar_gptk4_version on a >2 MB D3DMetal binary without VERSION must not SIGPIPE under set -euo pipefail
cw_big_gptk="$tmp/gptk4-no-version"
mkdir -p "$cw_big_gptk/D3DMetal.framework/Versions/A"
cw_big_bin="$cw_big_gptk/D3DMetal.framework/Versions/A/D3DMetal"
/usr/bin/python3 -I - "$cw_big_bin" <<'PY'
import sys
with open(sys.argv[1], "wb") as f:
    f.write(b"\x00@(#)PROGRAM:D3DMetal  PROJECT:D3DMetal-4.0b4\x00")
    # >3 MB of printable ASCII tokens so /usr/bin/strings far exceeds the pipe buffer
    chunk = b"D3DMETAL_PAYLOAD_FILLER_0123456789\x00" * 64
    for _ in range(1536):
        f.write(chunk)
    f.write(b"\x00@(#)PROGRAM:D3DMetal  PROJECT:D3DMetal-9.9b9\x00")
PY
test ! -e "$cw_big_gptk/VERSION"
test "$(stat -f '%z' "$cw_big_bin")" -gt 2097152
(
  set -euo pipefail
  got_ver=$(coldwar_gptk4_version "$cw_big_gptk")
  test "$got_ver" = "D3DMetal-4.0b4"
)
echo "PASS coldwar_gptk4_version drains multi-MB D3DMetal binary without SIGPIPE under set -euo pipefail"

# Verify coldwar.sh stop restores displaymode BEFORE stopping wineserver
cw_ord_log="$tmp/cw-stop-order.log"
cw_ord_dm="$tmp/cw-ord-dm"
cat > "$cw_ord_dm" <<'ORDDM'
#!/bin/bash
printf 'dm:%s\n' "$*" >> "$CW_ORD_LOG"
ORDDM
chmod +x "$cw_ord_dm"
cat > "$home/cache/coldwar-crossarch-engine/bin/wineserver" <<'ORDWS'
#!/bin/bash
printf 'ws:%s\n' "$*" >> "$CW_ORD_LOG"
ORDWS
chmod +x "$home/cache/coldwar-crossarch-engine/bin/wineserver"
: > "$cw_ord_log"
CW_ORD_LOG="$cw_ord_log" SIL_DISPLAYMODE_BIN="$cw_ord_dm" /bin/bash "$kit/coldwar.sh" stop
first_dm=$(grep -n '^dm:restore$' "$cw_ord_log" | head -n1 | cut -d: -f1)
first_ws=$(grep -n '^ws:-k$' "$cw_ord_log" | head -n1 | cut -d: -f1)
test -n "$first_dm" && test -n "$first_ws" && test "$first_dm" -lt "$first_ws"
echo "PASS coldwar.sh stop restores displaymode before stopping wineserver"

# Verify coldwar_pre_metal_ca_abort detects pre-Metal CrossArch abort and ignores post-Metal aborts
(
  eval "$(sed -n '/^coldwar_pre_metal_ca_abort() {/,/^}/p' "$kit/coldwar.sh")"
  f1="$tmp/cw-pre.log"
  printf 'header\nassertion failed: ThreadContextRegisterState.cpp:395\n' > "$f1"
  coldwar_pre_metal_ca_abort "$f1" 1
  if coldwar_pre_metal_ca_abort "$f1" 2; then exit 1; fi
  f2="$tmp/cw-post.log"
  printf 'header\n[D3DMetal: init]\nThreadContextRegisterState.cpp:395\n' > "$f2"
  if coldwar_pre_metal_ca_abort "$f2" 1; then exit 1; fi
)
echo "PASS coldwar_pre_metal_ca_abort detects pre-Metal CrossArch aborts accurately"

# Verify coldwar_prefix does NOT pre-start wineserver ahead of wineboot --init,
# starts coldwar_server before regedit, and self-heals broken 0-service prefixes safely.
cw_pfx_body=$(sed -n '/^coldwar_prefix() {/,/^}/p' "$kit/tools/coldwar-crossarch.sh")
printf '%s\n' "$cw_pfx_body" | awk '
  /coldwar_server/ { seen_srv = 1 }
  /wineboot --init/ { if (seen_srv) exit 1; ok_boot = 1 }
  /regedit/ { if (!seen_srv) exit 1; ok_reg = 1 }
  END { exit !(ok_boot && ok_reg) }
'
printf '%s\n' "$cw_pfx_body" | grep -Fq 'WINEMSYNC=0 WINEESYNC=0'
printf '%s\n' "$cw_pfx_body" | grep -Fq 'sil_ca_repair_prefix_services'

. "$kit/tools/crossarch-prefix.sh"
cw_hlth="$tmp/cw-pfx-health"
mkdir -p "$cw_hlth/drive_c/users/player/Documents/Call Of Duty Black Ops Cold War/player"
printf 'cw-user-config\n' > "$cw_hlth/drive_c/users/player/Documents/Call Of Duty Black Ops Cold War/player/config.ini"
printf 'stamp\n' > "$cw_hlth/.sil-coldwar-ca-reg"
printf '999\n' > "$cw_hlth/.update-timestamp"

# Healthy system.reg -> must NOT trigger repair
cat > "$cw_hlth/system.reg" <<'REG'
WINE REGISTRY Version 2

[System\\ControlSet001\\Services\\PlugPlay] 1797391106
"ImagePath"=str(2):"C:\\windows\\system32\\svchost.exe"

[System\\ControlSet001\\Services\\winebus] 1797391108
"DisableHidraw"=dword:00000001
"ImagePath"=str(2):"C:\\windows\\system32\\drivers\\winebus.sys"
"Start"=dword:00000003
REG
if sil_ca_prefix_needs_service_repair "$cw_hlth"; then exit 1; fi

# Broken system.reg (hollow winebus, missing PlugPlay) -> MUST trigger repair
cat > "$cw_hlth/system.reg" <<'REG'
WINE REGISTRY Version 2

[System\\ControlSet001\\Services\\winebus] 1797585276
"DisableHidraw"=dword:00000001
"Enable SDL"=dword:00000001
"Map Controllers"=dword:00000001
REG
sil_ca_prefix_needs_service_repair "$cw_hlth"

# Symlinked prefix must NEVER be touched
ln -s "$cw_hlth" "$tmp/cw-pfx-link"
if sil_ca_prefix_needs_service_repair "$tmp/cw-pfx-link"; then exit 1; fi

# Exercise sil_ca_repair_prefix_services with stubbed wine/wineserver
cw_rep_ev="$tmp/cw-repair-events.log"
: > "$cw_rep_ev"
cat > "$tmp/cw-rep-ws" <<'WS'
#!/bin/bash
printf 'WS|dyld=%s|args=%s\n' "${DYLD_INSERT_LIBRARIES:-}" "$*" >> "$CW_REP_EV"
exit 0
WS
cat > "$tmp/cw-rep-wine" <<'WINE'
#!/bin/bash
printf 'WINE|msync=%s|esync=%s|dyld=%s|args=%s\n' "${WINEMSYNC:-}" "${WINEESYNC:-}" "${DYLD_INSERT_LIBRARIES:-}" "$*" >> "$CW_REP_EV"
if [ "${1:-}" = "wineboot" ] && [ "${2:-}" = "-u" ]; then
  cat > "$WINEPREFIX/system.reg" <<'FIXED'
WINE REGISTRY Version 2

[System\\ControlSet001\\Services\\PlugPlay] 1797637700
"ImagePath"=str(2):"C:\\windows\\system32\\svchost.exe"

[System\\ControlSet001\\Services\\winebus] 1797637702
"ImagePath"=str(2):"C:\\windows\\system32\\drivers\\winebus.sys"
"Start"=dword:00000003
FIXED
fi
exit 0
WINE
chmod +x "$tmp/cw-rep-ws" "$tmp/cw-rep-wine"
CW_REP_EV="$cw_rep_ev" DYLD_INSERT_LIBRARIES="/tmp/ambient.dylib" \
  sil_ca_repair_prefix_services "$cw_hlth" "$tmp/cw-rep-wine" "$tmp/cw-rep-ws" "$tmp/cw-rep.log" "$cw_hlth/.sil-coldwar-ca-reg"
grep -Fq 'WINE|msync=0|esync=0|dyld=|args=reg delete HKLM\System\CurrentControlSet\Enum\ROOT\WINE /f' "$cw_rep_ev"
grep -Fq 'WINE|msync=0|esync=0|dyld=|args=reg delete HKLM\System\CurrentControlSet\Services\winebus /f' "$cw_rep_ev"
grep -Fq 'WINE|msync=0|esync=0|dyld=|args=wineboot -u' "$cw_rep_ev"
test ! -e "$cw_hlth/.update-timestamp"
test ! -e "$cw_hlth/.sil-coldwar-ca-reg"
test "$(cat "$cw_hlth/drive_c/users/player/Documents/Call Of Duty Black Ops Cold War/player/config.ini")" = "cw-user-config"
if sil_ca_prefix_needs_service_repair "$cw_hlth"; then exit 1; fi
echo "PASS Cold War fresh wineboot avoids pre-started wineserver and non-destructive controller service self-heal works"

# Verify libcoldwar-crossarch-arm64.dylib CoreAudio eCapture guard + SIL_MIC_CAPTURE=0 force-suppress
cw_dylib="$kit/payload/coldwar/libcoldwar-crossarch-arm64.dylib"
if [ -f "$cw_dylib" ]; then
  mkdir -p "$tmp/cw_ca_ok"
  cat > "$tmp/fake_cw_ca.S" <<'EOF'
.text
.p2align 4
.globl _fake_cw_get_ep
_fake_cw_get_ep:
    .rept 15
        nop
    .endr
    ldr w8, [x0]
    cbz w8, .Lcw_ca_ren
    cmp w8, #1
    b.ne .Lcw_ca_err
    mov w9, #2
    str w9, [x0, #0x18]
    str wzr, [x0, #0x14]
    mov w0, #0
    ret
.Lcw_ca_ren:
    mov w9, #3
    str w9, [x0, #0x18]
    str wzr, [x0, #0x14]
    mov w0, #0
    ret
.Lcw_ca_err:
    mov w9, #1
    str w9, [x0, #0x14]
    mov w0, #0
    ret
.section __DATA_CONST,__const
.p2align 3
.globl ___wine_unix_call_funcs
___wine_unix_call_funcs:
    .quad 0, 0, 0, 0, _fake_cw_get_ep, 0
EOF
  clang -arch arm64 -dynamiclib -mmacosx-version-min=15.0 -install_name "@rpath/winecoreaudio.so" \
    -o "$tmp/cw_ca_ok/winecoreaudio.so" "$tmp/fake_cw_ca.S"
  codesign -fs - "$tmp/cw_ca_ok/winecoreaudio.so" >/dev/null 2>&1
  cat > "$tmp/cw_ca_probe.c" <<'EOF'
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
typedef unsigned int (*unix_fn)(void *);
typedef struct { uint32_t flow, pad; void *endpoints; uint32_t size, result, num, default_idx; } Params;
int main(void) {
    void *h = dlopen(getenv("FAKE_CA"), RTLD_NOW);
    if (!h) return 11;
    unix_fn *tbl = (unix_fn *)dlsym(h, "__wine_unix_call_funcs");
    if (!tbl || !tbl[4]) return 12;
    Params cap = { .flow = 1, .result = 0xdeadbeefU, .num = 99 };
    Params ren = { .flow = 0, .result = 0xdeadbeefU, .num = 99 };
    unsigned int rc_c = tbl[4](&cap), rc_r = tbl[4](&ren);
    printf("CA cap_rc=%u cap_hr=0x%x cap_num=%u ren_rc=%u ren_hr=0x%x ren_num=%u\n",
           rc_c, cap.result, cap.num, rc_r, ren.result, ren.num);
    return 0;
}
EOF
  clang -arch arm64 -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0 -o "$tmp/cw_ca_probe" "$tmp/cw_ca_probe.c"
  codesign -fs - "$tmp/cw_ca_probe" >/dev/null 2>&1
  cw_ca_check() {
    local want_cap="$1"; shift
    local out
    out=$(env "$@" FAKE_CA="$tmp/cw_ca_ok/winecoreaudio.so" DYLD_INSERT_LIBRARIES="$cw_dylib" \
      "$tmp/cw_ca_probe" 'C:\cw\BlackOpsColdWar.exe' 2>&1)
    echo "$out" | grep -q "CA cap_rc=0 cap_hr=0x0 cap_num=$want_cap ren_rc=0 ren_hr=0x0 ren_num=3" \
      || die "Cold War CA check expected cap=$want_cap ($*), got: $out"
  }
  cw_ca_check 0
  cw_ca_check 2 COLDWAR_MIC_CAPTURE=1
  cw_ca_check 2 COLDWAR_MIC_CAPTURE=1 SIL_MIC_CAPTURE=1
  cw_ca_check 0 COLDWAR_MIC_CAPTURE=1 SIL_MIC_CAPTURE=0
  cw_ca_check 0 SIL_MIC_CAPTURE=0
  echo "PASS Cold War CoreAudio eCapture guard (default off, COLDWAR_MIC_CAPTURE=1 opt-in, SIL_MIC_CAPTURE=0 force-suppress)"
fi

# Verify Cold War wineserver log suppression (prevents multi-GB msync log spam) and default WINEDEBUG=-all
grep -Fq 'WINEDEBUG="${WINEDEBUG:--all}"' "$kit/coldwar.sh" || die "coldwar.sh should default WINEDEBUG to -all"
cw_ws_log="$tmp/cw-ws-test.log"
: > "$cw_ws_log"
(
  log="$cw_ws_log"
  WINESERVER=fake_cw_ws
  fake_cw_ws() { echo "msync: warn: node memory pool exhausted" >&2; return 0; }
  unset COLDWAR_MSYNC_LOG COLDWAR_MSYNC_FIX
  coldwar_server
)
test ! -s "$cw_ws_log" || die "coldwar_server leaked wineserver stderr into log by default: $(cat "$cw_ws_log")"
(
  log="$cw_ws_log"
  WINESERVER=fake_cw_ws
  fake_cw_ws() { echo "msync: warn: node memory pool exhausted" >&2; return 0; }
  COLDWAR_MSYNC_LOG=1 coldwar_server
)
grep -Fq 'msync: warn: node memory pool exhausted' "$cw_ws_log" || die "COLDWAR_MSYNC_LOG=1 did not log wineserver stderr"
echo "PASS Cold War wineserver stderr silence by default (prevents multi-GB msync log spam), COLDWAR_MSYNC_LOG=1 opt-in, and WINEDEBUG=-all default"

# Fix B: Prefix-scoped orphan Wine daemon reaping (winedevice(-ec).exe, plugplay.exe,
# explorer.exe, services.exe, svchost.exe, rpcss.exe, conhost.exe) in
# crossarch-engine.sh (sil_ca_reap_orphan_winedevices / sil_ca_stop_wineserver),
# launch.sh (prefix_wineserver_alive / reap_orphan_winedevices), and battlenet.sh stop.
. "$kit/tools/crossarch-engine.sh"
reap_a="$tmp/reap-ca-a"
reap_b="$tmp/reap-ca-b"
mkdir -p "$reap_a/drive_c/windows/system32" "$reap_b/drive_c/windows/system32"
ln -s "$reap_b" "$tmp/reap-ca-link"

# Test 1: sil_ca_stop_wineserver + sil_ca_reap_orphan_winedevices
(cd "$reap_a/drive_c" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\winedevice.exe') &
ca_wd_a=$!; decoy_pids+=("$ca_wd_a")
(cd "$reap_a/drive_c/windows" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\plugplay.exe') &
ca_pp_a=$!; decoy_pids+=("$ca_pp_a")
(cd "$reap_a/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\explorer.exe' '/desktop') &
ca_exp_a=$!; decoy_pids+=("$ca_exp_a")
(cd "$reap_a/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\services.exe') &
ca_svc_a=$!; decoy_pids+=("$ca_svc_a")
(cd "$reap_a/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\svchost.exe') &
ca_svh_a=$!; decoy_pids+=("$ca_svh_a")
(cd "$reap_a/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\rpcss.exe') &
ca_rpc_a=$!; decoy_pids+=("$ca_rpc_a")
(cd "$reap_a/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\conhost.exe') &
ca_con_a=$!; decoy_pids+=("$ca_con_a")
(cd "$reap_b/drive_c" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\winedevice-ec.exe') &
ca_wd_b=$!; decoy_pids+=("$ca_wd_b")
(cd "$reap_b/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\explorer.exe' '/desktop') &
ca_exp_b=$!; decoy_pids+=("$ca_exp_b")
sleep 0.25

fake_noop_ws() { return 0; }
WINEPREFIX="$reap_a" sil_ca_stop_wineserver fake_noop_ws 2
# Symlinked prefix and "/" MUST be rejected safely without killing sibling decoys
sil_ca_reap_orphan_winedevices "$tmp/reap-ca-link"
sil_ca_reap_orphan_winedevices "/"
sleep 0.15
if kill -0 "$ca_wd_a" 2>/dev/null; then die "sil_ca_stop_wineserver failed to reap target winedevice.exe"; fi
if kill -0 "$ca_pp_a" 2>/dev/null; then die "sil_ca_stop_wineserver failed to reap target plugplay.exe"; fi
if kill -0 "$ca_exp_a" 2>/dev/null; then die "sil_ca_stop_wineserver failed to reap target explorer.exe /desktop"; fi
if kill -0 "$ca_svc_a" 2>/dev/null; then die "sil_ca_stop_wineserver failed to reap target services.exe"; fi
if kill -0 "$ca_svh_a" 2>/dev/null; then die "sil_ca_stop_wineserver failed to reap target svchost.exe"; fi
if kill -0 "$ca_rpc_a" 2>/dev/null; then die "sil_ca_stop_wineserver failed to reap target rpcss.exe"; fi
if kill -0 "$ca_con_a" 2>/dev/null; then die "sil_ca_stop_wineserver failed to reap target conhost.exe"; fi
kill -0 "$ca_wd_b" 2>/dev/null || die "sil_ca_reap_orphan_winedevices killed sibling prefix winedevice-ec.exe!"
kill -0 "$ca_exp_b" 2>/dev/null || die "sil_ca_reap_orphan_winedevices killed sibling prefix explorer.exe /desktop!"

# Test 2: launch.sh prefix_wineserver_alive + reap_orphan_winedevices
eval "$(sed -n '/^prefix_wineserver_alive() {/,/^}/p' "$kit/launch.sh")"
eval "$(sed -n '/^reap_orphan_winedevices() {/,/^}/p' "$kit/launch.sh")"
if prefix_wineserver_alive "$reap_b"; then die "prefix_wineserver_alive reported alive on idle temp prefix"; fi
if prefix_wineserver_alive "$tmp/reap-ca-link"; then die "prefix_wineserver_alive accepted symlinked prefix"; fi
(cd "$reap_a/drive_c" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\winedevice.exe') &
ln_wd_a=$!; decoy_pids+=("$ln_wd_a")
(cd "$reap_a/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\explorer.exe' '/desktop') &
ln_exp_a=$!; decoy_pids+=("$ln_exp_a")
sleep 0.25
reap_orphan_winedevices "$reap_a"
reap_orphan_winedevices "$tmp/reap-ca-link"
reap_orphan_winedevices "/"
sleep 0.15
if kill -0 "$ln_wd_a" 2>/dev/null; then die "launch.sh reap_orphan_winedevices failed to reap target winedevice.exe"; fi
if kill -0 "$ln_exp_a" 2>/dev/null; then die "launch.sh reap_orphan_winedevices failed to reap target explorer.exe /desktop"; fi
kill -0 "$ca_wd_b" 2>/dev/null || die "launch.sh reap_orphan_winedevices killed sibling prefix winedevice-ec.exe!"
kill -0 "$ca_exp_b" 2>/dev/null || die "launch.sh reap_orphan_winedevices killed sibling prefix explorer.exe /desktop!"

# Test 3: battlenet.sh stop reaps target prefix explorer.exe /desktop and rejects symlinks
bnet_home="$tmp/bnet-reap-home"
mkdir -p "$bnet_home/engine/bin" "$bnet_home/prefix-battlenet/drive_c/windows/system32"
printf '#!/bin/sh\nexit 0\n' > "$bnet_home/engine/bin/wineserver"
chmod +x "$bnet_home/engine/bin/wineserver"
(cd "$bnet_home/prefix-battlenet/drive_c/windows/system32" && exec /usr/bin/python3 -I -c 'import time; time.sleep(30)' 'C:\windows\system32\explorer.exe' '/desktop') &
bn_exp_a=$!; decoy_pids+=("$bn_exp_a")
sleep 0.25
SIL_HOME="$bnet_home" /bin/bash "$kit/battlenet.sh" stop
sleep 0.15
if kill -0 "$bn_exp_a" 2>/dev/null; then die "battlenet.sh stop failed to reap target prefix explorer.exe /desktop"; fi
kill -0 "$ca_wd_b" 2>/dev/null || die "battlenet.sh stop killed sibling prefix winedevice-ec.exe!"
kill -0 "$ca_exp_b" 2>/dev/null || die "battlenet.sh stop killed sibling prefix explorer.exe /desktop!"
bnet_link_home="$tmp/bnet-link-home"
mkdir -p "$bnet_link_home/engine/bin"
cp "$bnet_home/engine/bin/wineserver" "$bnet_link_home/engine/bin/wineserver"
ln -s "$reap_b" "$bnet_link_home/prefix-battlenet"
SIL_HOME="$bnet_link_home" /bin/bash "$kit/battlenet.sh" stop
sleep 0.15
kill -0 "$ca_exp_b" 2>/dev/null || die "battlenet.sh stop followed symlinked prefix-battlenet and killed sibling explorer.exe!"

kill -KILL "$ca_wd_b" "$ca_exp_b" 2>/dev/null || true
wait "$ca_wd_a" "$ca_pp_a" "$ca_exp_a" "$ca_svc_a" "$ca_svh_a" "$ca_rpc_a" "$ca_con_a" "$ca_wd_b" "$ca_exp_b" "$ln_wd_a" "$ln_exp_a" "$bn_exp_a" 2>/dev/null || true
echo "PASS Fix B prefix-scoped orphan Wine daemon reaping (crossarch-engine.sh + launch.sh + battlenet.sh, explorer.exe/services/svchost/rpcss/conhost, sibling/symlink/root safe)"

# Permanent ABI allowlist guard: coldwar-crossarch-abi.sh must recognize the real
# aarch64-windows/ntdll.dll shipped inside kit/payload/bo7/crossarch-overlay.tar.xz.
(
  cw_abi_eng="$tmp/cw-abi-eng"
  mkdir -p "$cw_abi_eng/lib/wine/aarch64-windows" "$cw_abi_eng/lib/wine/aarch64-unix" \
           "$cw_abi_eng/lib/external/CrossArchitecture.framework"
  /usr/bin/tar -xJf "$kit/payload/bo7/crossarch-overlay.tar.xz" -C "$cw_abi_eng" lib/wine/aarch64-windows/ntdll.dll
  : > "$cw_abi_eng/lib/wine/aarch64-windows/libcrossarchitecture.dll"
  : > "$cw_abi_eng/lib/wine/aarch64-unix/libcrossarchitecture.so"
  : > "$cw_abi_eng/lib/external/CrossArchitecture.framework/CrossArchitecture"
  . "$kit/tools/coldwar-crossarch-abi.sh"
  sil_digest_file() {
    case "${1##*/}" in
      ntdll.dll) echo "${ntdll_ov:-$(/usr/bin/shasum -a 256 < "$1" | awk '{print $1}')}" ;;
      libcrossarchitecture.dll) echo ac9f3084ebac6506b8712608d78b3bb4afe198edd393106d74df9a09ba3d8144 ;;
      libcrossarchitecture.so)  echo 66bbc0c74a120be7dd4b15f42e73508127dfedfd0dd72deb0d104e817f9d1a33 ;;
      CrossArchitecture)        echo 124d02333d0f2dc4c282f6791e7dd0561fd3bd3101ebbdd2863866ba86efe0c9 ;;
    esac
  }
  test "$(sil_coldwar_crossarch_abi "$cw_abi_eng")" = "gptk4b4"
  test "$(ntdll_ov=4b8ce816a6bd1d9845366104b3f49fbc7749d019a1976876cbdc24dbec1fe8ac sil_coldwar_crossarch_abi "$cw_abi_eng")" = "gptk4b4"
  test -z "$(ntdll_ov=changed sil_coldwar_crossarch_abi "$cw_abi_eng")"
)
echo "PASS Cold War ABI allowlist matches bundled CrossArch overlay v3 ntdll.dll (plus v2 compat, fail-closed on unknown)"

# White-box ARM64 unit test for coldwar-crossarch-nop.c + coldwar-crossarch-tramp.S:
# verifies main-EXE PE32+ scoping (TEB->PEB->ImageBase discovery, zero DLL false
# positives), build-agnostic unaligned 64-bit reader-lock JIT rewriting (Own Files,
# Steam, shifted alternate/repack builds, alternate disp32, 4KB page-boundary
# straddles, PROT_NONE guard-page safety, negative/out-of-EXE/mode32/truncation
# fail-closed filters, zero fast-path LEA spills, dec pointer restoration),
# verified Bink StreamClose rewrites (Own Files & Steam only), and pre-mutation
# alignment-abort debug logging with x86 RIP/RVA/bytes.
cat > "$tmp/test_cw_decode_jit.c" <<'EOF'
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

static uint32_t g_slow_calls = 0;

#define coldwar_ca_init coldwar_ca_init_disabled
#define cw_decode_insn_slow_c cw_decode_insn_slow_c_impl
#include "coldwar-crossarch-nop.c"
#undef cw_decode_insn_slow_c
#undef coldwar_ca_init

uint32_t cw_decode_insn_slow_c(void *dec, uint32_t off, void *out)
{
    g_slow_calls++;
    return cw_decode_insn_slow_c_impl(dec, off, out);
}

typedef struct {
    uint64_t mode;
    uint64_t base;
    uint64_t end;
    uint64_t cur_start;
    uint64_t cur_ptr;
} FakeDec;

typedef struct {
    uint8_t bytes[16];
    uint64_t avail;
} DecOut;

extern uint32_t cw_decode_insn_tramp_call(void *dec, uint32_t off, void *out)
    __asm__("_cw_decode_insn_tramp");

static uint32_t g_orig_calls = 0;

static uint32_t fake_orig_decode_insn(void *dec, uint32_t off, void *out)
{
    g_orig_calls++;
    FakeDec *d = (FakeDec *)dec;
    DecOut *o = (DecOut *)out;
    uint64_t pc = d->base + (uint64_t)off;
    d->cur_start = pc;
    d->cur_ptr = pc + 1;
    memset(o, 0, sizeof(*o));
    if (d->end > pc) {
        uint64_t avail = d->end - pc;
        o->avail = avail;
        uint64_t n = avail < sizeof(o->bytes) ? avail : sizeof(o->bytes);
        memcpy(o->bytes, (const void *)(uintptr_t)pc, (size_t)n);
    }
    return 0U;
}

static void write_minimal_pe64(uint8_t *base, uint32_t img_sz, uint16_t chars, const char *sec_name)
{
    memset(base, 0, 0x400);
    base[0] = 'M'; base[1] = 'Z';
    uint32_t pe = 0x80U;
    memcpy(base + 0x3c, &pe, 4);
    base[pe] = 'P'; base[pe + 1] = 'E';
    uint16_t nsec = 1U, opt_sz = 0xf0U, magic = 0x20bU;
    memcpy(base + pe + 6,  &nsec,   2);
    memcpy(base + pe + 20, &opt_sz, 2);
    memcpy(base + pe + 22, &chars,  2);
    memcpy(base + pe + 24, &magic,  2);
    memcpy(base + pe + 24 + 56, &img_sz, 4);
    memcpy(base + pe + 24 + opt_sz, sec_name, 8);
}

static void fill_reader_lock(uint8_t dst[58], uint32_t disp, int32_t rip1, int32_t call1, int32_t call2)
{
    static const uint8_t tmpl[58] = {
        0x48, 0x8b, 0xbe, 0x4c, 0x2c, 0x00, 0x00,
        0xff, 0xc5, 0x8b, 0xdf, 0xc1, 0xeb, 0x1f,
        0x4c, 0x8d, 0x77, 0x01,
        0x83, 0xfd, 0x01, 0x7e, 0x13,
        0x48, 0x8d, 0x15, 0x96, 0x48, 0x19, 0x04,
        0x33, 0xc9,
        0xe8, 0x2b, 0x48, 0xb6, 0x02,
        0xe8, 0x46, 0x45, 0xb6, 0x02,
        0x84, 0xdb, 0x75, 0xd2,
        0x48, 0x8b, 0xc7,
        0xf0, 0x4c, 0x0f, 0xb1, 0xb6, 0x4c, 0x2c, 0x00, 0x00
    };
    memcpy(dst, tmpl, sizeof(tmpl));
    memcpy(dst + 0x03, &disp, 4);
    memcpy(dst + 0x36, &disp, 4);
    memcpy(dst + 0x1a, &rip1, 4);
    memcpy(dst + 0x21, &call1, 4);
    memcpy(dst + 0x26, &call2, 4);
}

static void check_reader_lock_rewritten(uint8_t *buf, uint32_t start_off, uint32_t total_len,
                                        uint32_t disp, int expect_rewrite)
{
    FakeDec dec = { 0, (uint64_t)(uintptr_t)buf, (uint64_t)(uintptr_t)(buf + total_len), 0x1111ULL, 0x2222ULL };
    uint8_t saved[58];
    memcpy(saved, buf + start_off, sizeof(saved));

    DecOut o0, o1, o2, omid;
    assert(cw_decode_insn_tramp_call(&dec, start_off + 0x00U, &o0) == 0U);
    assert(dec.base == (uint64_t)(uintptr_t)buf && dec.end == (uint64_t)(uintptr_t)(buf + total_len));
    if (expect_rewrite) {
        assert(dec.cur_start == 0x1111ULL && dec.cur_ptr == 0x2222ULL);
    }
    assert(cw_decode_insn_tramp_call(&dec, start_off + 0x0eU, &o1) == 0U);
    assert(dec.base == (uint64_t)(uintptr_t)buf && dec.end == (uint64_t)(uintptr_t)(buf + total_len));
    if (expect_rewrite) {
        assert(dec.cur_start == 0x1111ULL && dec.cur_ptr == 0x2222ULL);
    }
    assert(cw_decode_insn_tramp_call(&dec, start_off + 0x31U, &o2) == 0U);
    assert(dec.base == (uint64_t)(uintptr_t)buf && dec.end == (uint64_t)(uintptr_t)(buf + total_len));
    if (expect_rewrite) {
        assert(dec.cur_start == 0x1111ULL && dec.cur_ptr == 0x2222ULL);
    }
    assert(cw_decode_insn_tramp_call(&dec, start_off + 0x07U, &omid) == 0U);
    assert(omid.bytes[0] == 0xff && omid.bytes[1] == 0xc5);

    uint8_t exp0[7] = { (uint8_t)(expect_rewrite ? 0x40 : 0x48), 0x8b, 0xbe, 0, 0, 0, 0 };
    uint8_t exp1[4] = { (uint8_t)(expect_rewrite ? 0x44 : 0x4c), 0x8d, 0x77, 0x01 };
    uint8_t exp2[9] = { 0xf0, (uint8_t)(expect_rewrite ? 0x44 : 0x4c), 0x0f, 0xb1, 0xb6, 0, 0, 0, 0 };
    memcpy(exp0 + 3, &disp, 4);
    memcpy(exp2 + 5, &disp, 4);
    assert(memcmp(o0.bytes, exp0, sizeof(exp0)) == 0);
    assert(memcmp(o1.bytes, exp1, sizeof(exp1)) == 0);
    assert(memcmp(o2.bytes, exp2, sizeof(exp2)) == 0);
    /* Guest bytes must remain 100% untouched. */
    assert(memcmp(buf + start_off, saved, sizeof(saved)) == 0);
}

static uint32_t fake_orig_decode_1byte(void *dec, uint32_t off, void *out)
{
    g_orig_calls++;
    FakeDec *d = (FakeDec *)dec;
    DecOut *o = (DecOut *)out;
    uint64_t pc = d->base + (uint64_t)off;
    memset(o, 0, sizeof(*o));
    if (d->end > pc) {
        o->avail = 1;
        o->bytes[0] = *(const uint8_t *)(uintptr_t)pc;
    }
    return 0U;
}

static uint64_t g_mock_x86_rip = 0;

static int mock_orig_det_action(uint32_t mach_thread, void *ca_ctx, void *exc_info)
{
    (void)mach_thread; (void)ca_ctx;
    /* Simulate determine_action rewinding/modifying ss[32] after entry. */
    uint64_t *ss = *(uint64_t **)((uint8_t *)exc_info + 0x18);
    ss[32] = 0xdeadbeef0000ULL;
    return 3;
}

static void mock_convert_to_x86(uint32_t mach_thread, void *ca_ctx, void *exc_info, void *x86_ctx)
{
    (void)mach_thread; (void)ca_ctx; (void)exc_info;
    memcpy((uint8_t *)x86_ctx + 0x98, &g_mock_x86_rip, 8);
}

int main(void)
{
    g_cw_orig_decode_insn = fake_orig_decode_insn;

    const size_t pgsz = (size_t)sysconf(_SC_PAGESIZE);
    assert(pgsz >= 0x1000 && (pgsz & 0xfff) == 0);

    /* Allocate enough pages to obtain a 64KB-aligned main EXE image (4*pgsz:
       3 readable code/header pages + 1 PROT_NONE guard) and a separate 64KB-aligned DLL. */
    const size_t exe_span = pgsz * 4;
    const size_t raw_span = 0x20000 + exe_span + 0x20000 + pgsz * 2;
    uint8_t *raw = mmap(NULL, raw_span, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    assert(raw != MAP_FAILED);
    uint64_t exe_va = ((uint64_t)(uintptr_t)raw + 0xFFFFULL) & ~0xFFFFULL;
    uint8_t *mem = (uint8_t *)(uintptr_t)exe_va;
    uint64_t dll_va = (exe_va + exe_span + 0xFFFFULL) & ~0xFFFFULL;
    uint8_t *dll_mem = (uint8_t *)(uintptr_t)dll_va;
    assert(dll_va + pgsz * 2 <= (uint64_t)(uintptr_t)raw + raw_span);

    memset(mem, 0x90, pgsz * 3);
    memset(dll_mem, 0x90, pgsz * 2);

    /* Verify cw_record_main_exe_at rejects IMAGE_FILE_DLL and ARM64EC .hexpthk images. */
    write_minimal_pe64(dll_mem, (uint32_t)(pgsz * 2), 0x2022U /* IMAGE_FILE_DLL */, ".text\0\0\0");
    assert(cw_record_main_exe_at(dll_va) == 0);
    write_minimal_pe64(mem, (uint32_t)(pgsz * 3), 0x0022U, ".hexpthk");
    assert(cw_record_main_exe_at(exe_va) == 0);

    /* Populate valid PE32+ main EXE header and discover via TEB->PEB->ImageBaseAddress. */
    write_minimal_pe64(mem, (uint32_t)(pgsz * 3), 0x0022U, ".text\0\0\0");
    uint8_t fake_teb[0x80], fake_peb[0x20];
    memset(fake_teb, 0, sizeof(fake_teb));
    memset(fake_peb, 0, sizeof(fake_peb));
    uint64_t teb_va = (uint64_t)(uintptr_t)fake_teb;
    uint64_t peb_va = (uint64_t)(uintptr_t)fake_peb;
    memcpy(fake_teb + 0x30, &teb_va, 8);
    memcpy(fake_teb + 0x60, &peb_va, 8);
    memcpy(fake_peb + 0x10, &exe_va, 8);
    assert(cw_discover_main_exe_from_teb(teb_va) == 1);
    assert(atomic_load(&g_cw_main_exe_base) == exe_va);
    assert(atomic_load(&g_cw_main_exe_size) == (uint64_t)(pgsz * 3));

    /* Protect guard page immediately after the 3-page EXE. */
    assert(mprotect(mem + pgsz * 3, pgsz, PROT_NONE) == 0);

    /* 1. Own Files layout inside EXE (pgo=0x780, disp=0x2c4c, in-EXE RIP targets) */
    fill_reader_lock(mem + 0x780, 0x2c4cU, 0x0200, 0x0400, 0x0600);
    /* 2. Steam layout inside EXE (pgo=0x090, disp=0x2c4c, in-EXE RIP targets) */
    fill_reader_lock(mem + 0x1090, 0x2c4cU, 0x0180, -0x0200, -0x0100);
    /* 3. Shifted alternate/repack build (pgo=0x345, disp=0x2c54, in-EXE RIP targets) */
    fill_reader_lock(mem + 0x2345, 0x2c54U, 0x0120, 0x0300, 0x0340);
    /* 4a. 4KB boundary straddle on +0x00 (starts at 0x0ffe) */
    fill_reader_lock(mem + 0x0ffe, 0x2c4cU, 0x0240, 0x0320, 0x0360);
    /* 4b. 4KB boundary straddle on +0x31 (lock cmpxchg starts at 0x1ffd -> fn at 0x1fcc) */
    fill_reader_lock(mem + 0x1fcc, 0x2c4cU, 0x0100, 0x0200, 0x0240);

    /* 5. Negative cases inside main EXE */
    /* 5a. 8-byte aligned disp (0x2c48) -> must NOT rewrite */
    fill_reader_lock(mem + 0x2600, 0x2c48U, 0x0100, 0x0200, 0x0240);
    /* 5b. Mismatched disp between +0x03 and +0x36 -> must NOT rewrite */
    fill_reader_lock(mem + 0x2700, 0x2c4cU, 0x0100, 0x0200, 0x0240);
    mem[0x2700 + 0x36] = 0x54;
    /* 5c. Single flipped byte in mid1 (+0x12) -> must NOT rewrite */
    fill_reader_lock(mem + 0x2800, 0x2c4cU, 0x0100, 0x0200, 0x0240);
    mem[0x2800 + 0x12] ^= 0x01;
    /* 5d. Negative disp32 (-4 = 0xfffffffc) -> must NOT rewrite */
    fill_reader_lock(mem + 0x2900, 0xfffffffcU, 0x0100, 0x0200, 0x0240);
    /* 5e. Out-of-EXE RIP/call target -> must NOT rewrite */
    fill_reader_lock(mem + 0x2a00, 0x2c4cU, 0x1000000, 0x0200, 0x0240);
    /* 5f. Identical fn1 == fn2 target -> must NOT rewrite */
    fill_reader_lock(mem + 0x2b00, 0x2c4cU, 0x0100, 0x0205, 0x0200);
    /* 5g. Common LEA instructions (48 8d 4a 48 / 48 8d 53 a0) at non-StreamClose pgo */
    static const uint8_t lea1[4] = { 0x48, 0x8d, 0x4a, 0x48 };
    static const uint8_t lea2[4] = { 0x48, 0x8d, 0x53, 0xa0 };
    memcpy(mem + 0x2c00, lea1, 4);
    memcpy(mem + 0x2c10, lea2, 4);

    /* 5h. Identical valid reader-lock inside a SEPARATE DLL -> must NEVER rewrite (0 slow calls) */
    fill_reader_lock(dll_mem + 0x780, 0x2c4cU, 0x0100, 0x0200, 0x0240);

    /* 6. Bink StreamClose sites: Own Files (0xbd5), Steam (0xba5), and unverified pgo (0x444) */
    static const uint8_t sc_bnet[26] = {
        0x80, 0x3b, 0x00, 0x74, 0x1a, 0x48, 0x8d, 0x53, 0xa0, 0x41, 0xb8, 0x01, 0x00,
        0x00, 0x00, 0x48, 0x8d, 0x4a, 0x48, 0xe8, 0x33, 0xc7, 0x26, 0x00, 0x84, 0xc0
    };
    static const uint8_t sc_steam[26] = {
        0x80, 0x3b, 0x00, 0x74, 0x1a, 0x48, 0x8d, 0x53, 0xa0, 0x41, 0xb8, 0x01, 0x00,
        0x00, 0x00, 0x48, 0x8d, 0x4a, 0x48, 0xe8, 0xd3, 0xcd, 0x26, 0x00, 0x84, 0xc0
    };
    memcpy(mem + 0x0bd5, sc_bnet, sizeof(sc_bnet));
    memcpy(mem + 0x1ba5, sc_steam, sizeof(sc_steam));
    memcpy(mem + 0x2444, sc_bnet, sizeof(sc_bnet));

    /* 7. Guard-page tail safety: candidate lead bytes & 1-byte ret right before PROT_NONE */
    mem[pgsz * 3 - 1] = 0xc3;
    mem[pgsz * 3 - 2] = 0x48;
    mem[pgsz * 3 - 3] = 0xf0;

    /* Make code pages read-only to prove zero guest writes. */
    assert(mprotect(mem, pgsz * 3, PROT_READ) == 0);
    assert(mprotect(dll_mem, pgsz * 2, PROT_READ) == 0);

    check_reader_lock_rewritten(mem, 0x0780U, (uint32_t)(pgsz * 3), 0x2c4cU, 1);
    check_reader_lock_rewritten(mem, 0x1090U, (uint32_t)(pgsz * 3), 0x2c4cU, 1);
    atomic_store(&g_unaligned_fix_hits, 0U);
    check_reader_lock_rewritten(mem, 0x2345U, (uint32_t)(pgsz * 3), 0x2c54U, 1);
    check_reader_lock_rewritten(mem, 0x0ffeU, (uint32_t)(pgsz * 3), 0x2c4cU, 1);
    check_reader_lock_rewritten(mem, 0x1fccU, (uint32_t)(pgsz * 3), 0x2c4cU, 1);

    /* Negative cases inside EXE */
    check_reader_lock_rewritten(mem, 0x2600U, (uint32_t)(pgsz * 3), 0x2c48U, 0);
    {
        FakeDec dec = { 0, exe_va, exe_va + pgsz * 3, 0, 0 };
        DecOut o;
        assert(cw_decode_insn_tramp_call(&dec, 0x2700U, &o) == 0U && o.bytes[0] == 0x48);
        assert(cw_decode_insn_tramp_call(&dec, 0x270eU, &o) == 0U && o.bytes[0] == 0x4c);
        assert(cw_decode_insn_tramp_call(&dec, 0x2731U, &o) == 0U && o.bytes[1] == 0x4c);
    }
    check_reader_lock_rewritten(mem, 0x2800U, (uint32_t)(pgsz * 3), 0x2c4cU, 0);
    check_reader_lock_rewritten(mem, 0x2900U, (uint32_t)(pgsz * 3), 0xfffffffcU, 0);
    check_reader_lock_rewritten(mem, 0x2a00U, (uint32_t)(pgsz * 3), 0x2c4cU, 0);
    check_reader_lock_rewritten(mem, 0x2b00U, (uint32_t)(pgsz * 3), 0x2c4cU, 0);

    /* 5g: Common LEAs outside StreamClose pgo must NOT enter slow path */
    {
        FakeDec dec = { 0, exe_va, exe_va + pgsz * 3, 0, 0 };
        DecOut o;
        uint32_t before = g_slow_calls;
        assert(cw_decode_insn_tramp_call(&dec, 0x2c00U, &o) == 0U && memcmp(o.bytes, lea1, 4) == 0);
        assert(cw_decode_insn_tramp_call(&dec, 0x2c10U, &o) == 0U && memcmp(o.bytes, lea2, 4) == 0);
        assert(g_slow_calls == before);
    }

    /* 5h: Separate DLL with identical 58-byte lock must NOT rewrite and must take fast reject (0 slow calls) */
    {
        uint32_t before = g_slow_calls;
        check_reader_lock_rewritten(dll_mem, 0x0780U, (uint32_t)(pgsz * 2), 0x2c4cU, 0);
        assert(g_slow_calls == before);
    }

    /* 5i: 32-bit compatibility mode (dec.mode = 1) must NOT rewrite and must take fast reject */
    {
        FakeDec dec32 = { 1, exe_va, exe_va + pgsz * 3, 0, 0 };
        DecOut o;
        uint32_t before = g_slow_calls;
        assert(cw_decode_insn_tramp_call(&dec32, 0x0780U, &o) == 0U && o.bytes[0] == 0x48);
        assert(cw_decode_insn_tramp_call(&dec32, 0x078eU, &o) == 0U && o.bytes[0] == 0x4c);
        assert(cw_decode_insn_tramp_call(&dec32, 0x07b1U, &o) == 0U && o.bytes[1] == 0x4c);
        assert(g_slow_calls == before);
    }

    /* 5j. Truncated end (end - pc < insn_len) must not rewrite */
    {
        FakeDec dec0 = { 0, exe_va, exe_va + 0x2345 + 6, 0, 0 };
        DecOut o;
        assert(cw_decode_insn_tramp_call(&dec0, 0x2345U, &o) == 0U && o.bytes[0] == 0x48 && o.avail == 6);
        FakeDec dec2 = { 0, exe_va, exe_va + 0x2345 + 0x31 + 8, 0, 0 };
        assert(cw_decode_insn_tramp_call(&dec2, 0x2345U + 0x31U, &o) == 0U && o.bytes[1] == 0x4c && o.avail == 8);
    }

    /* 5k. Exact real Battle.net (RVA 0x095d3780) & Steam (RVA 0x0959f090) byte fixtures */
    {
        uint8_t bnet_58[58], steam_58[58];
        uint32_t d = 0;
        fill_reader_lock(bnet_58,  0x2c4cU, 0x04194896, 0x02b6482b, 0x02b64546);
        fill_reader_lock(steam_58, 0x2c4cU, 0x03e55297, 0x02b527ab, 0x02b524c6);
        assert(match_unaligned_reader_lock_58(bnet_58,  0x140000000ULL + 0x095d3780ULL, 0x140000000ULL, 0x14e000000ULL, &d) == 1 && d == 0x2c4cU);
        assert(match_unaligned_reader_lock_58(steam_58, 0x7ff64b6a0000ULL + 0x0959f090ULL, 0x7ff64b6a0000ULL, 0x7ff6596a0000ULL, &d) == 1 && d == 0x2c4cU);
    }

    /* 6. Verify StreamClose rewrites on Own Files & Steam, and fail-closed on unverified pgo */
    {
        FakeDec dec = { 0, exe_va, exe_va + pgsz * 3, 0x3333ULL, 0x4444ULL };
        DecOut o;
        static const uint8_t e0[4] = { 0x48, 0x8d, 0x4b, 0x98 };
        static const uint8_t e1[6] = { 0x40, 0xba, 0x01, 0x00, 0x00, 0x00 };
        static const uint8_t e2[4] = { 0x48, 0x8d, 0x49, 0x00 };
        static const uint8_t e3[5] = { 0xe8, 0xa3, 0x03, 0x00, 0x00 };

        uint32_t sc_bases[2] = { 0x0bd5U, 0x1ba5U };
        for (int k = 0; k < 2; k++) {
            uint32_t b = sc_bases[k];
            assert(cw_decode_insn_tramp_call(&dec, b + 0x05U, &o) == 0U && memcmp(o.bytes, e0, 4) == 0);
            assert(dec.cur_start == 0x3333ULL && dec.cur_ptr == 0x4444ULL);
            assert(cw_decode_insn_tramp_call(&dec, b + 0x09U, &o) == 0U && memcmp(o.bytes, e1, 6) == 0);
            assert(cw_decode_insn_tramp_call(&dec, b + 0x0fU, &o) == 0U && memcmp(o.bytes, e2, 4) == 0);
            assert(cw_decode_insn_tramp_call(&dec, b + 0x13U, &o) == 0U && memcmp(o.bytes, e3, 5) == 0);
        }
        /* Unverified pgo (0x444) must NOT rewrite and must NOT enter slow path */
        uint32_t before = g_slow_calls;
        assert(cw_decode_insn_tramp_call(&dec, 0x2444U + 0x05U, &o) == 0U && o.bytes[2] == 0x53 && o.bytes[3] == 0xa0);
        assert(cw_decode_insn_tramp_call(&dec, 0x2444U + 0x13U, &o) == 0U && o.bytes[1] == 0x33 && o.bytes[2] == 0xc7);
        assert(g_slow_calls == before);
    }

    /* 7. Guard-page tail safety: over-extended end reaching into PROT_NONE must never fault */
    {
        uint32_t orig_seen = g_orig_calls;
        g_cw_orig_decode_insn = fake_orig_decode_1byte;
        FakeDec dec_over = { 0, exe_va, exe_va + pgsz * 3 + 0x40, 0, 0 };
        DecOut o;
        assert(cw_decode_insn_tramp_call(&dec_over, (uint32_t)(pgsz * 3 - 1), &o) == 0U && o.bytes[0] == 0xc3);
        assert(cw_decode_insn_tramp_call(&dec_over, (uint32_t)(pgsz * 3 - 2), &o) == 0U && o.bytes[0] == 0x48);
        assert(cw_decode_insn_tramp_call(&dec_over, (uint32_t)(pgsz * 3 - 3), &o) == 0U && o.bytes[0] == 0xf0);
        assert(g_orig_calls == orig_seen + 3);
        g_cw_orig_decode_insn = fake_orig_decode_insn;
    }

    /* 7b. Verify NEON callee/caller registers survive .Lcw_dec_slow intact */
    {
        FakeDec dec = { 0, exe_va, exe_va + pgsz * 3, 0, 0 };
        DecOut o;
        uint64_t lo_in = 0x0123456789abcdefULL, hi_in = 0xfedcba9876543210ULL;
        uint64_t lo_out = 0, hi_out = 0;
        __asm__ volatile(
            "fmov d0, %[lo]\n"
            "ins  v0.d[1], %[hi]\n"
            "mov  x0, %[dec]\n"
            "mov  w1, %w[off]\n"
            "mov  x2, %[out]\n"
            "bl   _cw_decode_insn_tramp\n"
            "umov %[lo_o], v0.d[0]\n"
            "umov %[hi_o], v0.d[1]\n"
            : [lo_o] "=r"(lo_out), [hi_o] "=r"(hi_out)
            : [lo] "r"(lo_in), [hi] "r"(hi_in), [dec] "r"(&dec), [off] "r"(0x2345U), [out] "r"(&o)
            : "x0", "x1", "x2", "x3", "x4", "x5", "x6", "x7", "x8", "x9", "x10",
              "x11", "x12", "x13", "x14", "x15", "x16", "x17", "x30", "v0", "cc", "memory");
        assert(lo_out == lo_in && hi_out == hi_in);
        assert(o.bytes[0] == 0x40 && o.bytes[1] == 0x8b && o.bytes[2] == 0xbe && o.bytes[3] == 0x54);
    }

    /* 8. Verify passive alignment-abort debug logging captures pre-call arm_pc/insn + x86 rip/rva/bytes */
    {
        struct { uint64_t esr_pad; uint32_t esr; uint32_t pad2; uint64_t regs[33]; } ss_box;
        memset(&ss_box, 0, sizeof(ss_box));
        ss_box.esr = 0x92000021U; /* alignment data abort */
        ss_box.regs[32] = exe_va + 0x2345U;
        struct { uint32_t kind; uint32_t pad; uint64_t acc; uint64_t far; uint64_t *ss; } exc;
        exc.kind = 1; exc.pad = 0; exc.acc = 2; exc.far = 0x123456782c4cULL; exc.ss = ss_box.regs;
        int dummy_ctx = 1;
        g_mock_x86_rip = exe_va + 0x2376U; /* lock cmpxchg at +0x31 */
        g_orig_determine_action = mock_orig_det_action;
        g_orig_convert_to_x86 = mock_convert_to_x86;
        g_fs_promote_enabled = 0;
        g_debug_enabled = 1;
        assert(my_determine_action(1, &dummy_ctx, &exc) == 3);
        assert(atomic_load(&g_align_diag_hits) == 1U);
    }

    munmap(raw, raw_span);
    printf("CW_DECODE_JIT_OK\n");
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=15.0 \
  -I"$kit/tools" -o "$tmp/test_cw_decode_jit" \
  "$tmp/test_cw_decode_jit.c" "$kit/tools/coldwar-crossarch-tramp.S"
codesign -fs - "$tmp/test_cw_decode_jit" >/dev/null 2>&1
cw_jit_out=$("$tmp/test_cw_decode_jit" 2>&1)
printf '%s\n' "$cw_jit_out" | grep -Fxq 'CW_DECODE_JIT_OK'
printf '%s\n' "$cw_jit_out" | grep -Fq 'rva=0x2345 pgo=0x345 disp=0x2c54 -> 32b atomic'
printf '%s\n' "$cw_jit_out" | grep -Fq '[cw-ca] JIT-rewrote Bink StreamClose insn'
printf '%s\n' "$cw_jit_out" | grep -Fq '[cw-ca] align-abort action=3'
printf '%s\n' "$cw_jit_out" | grep -Fq 'rva=0x0000000000002376 bytes=f0 4c 0f b1 b6 54 2c 00 00'
! printf '%s\n' "$cw_jit_out" | grep -Fq 'deadbeef0000'
echo "PASS Cold War main-EXE-scoped build-agnostic unaligned reader-lock JIT rewrite, DLL isolation, page-tail guard, StreamClose, and debug align-abort unit tests"
