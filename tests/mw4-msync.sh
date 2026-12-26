#!/bin/bash
# Verify libmw4-msync-vmmap.dylib KERN_NO_SPACE recovery, MW4 D3DMetal IR defaults,
# split cache isolation, stale cache pruning, Reflex/mic decoupling, and read-only psolib logging.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-$root/kit}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 1. Build and test the real ARM64 mach_vm_map interposer against macOS's kernel.
dylib="$tmp/libmw4-msync-vmmap.dylib"
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -install_name "@rpath/libmw4-msync-vmmap.dylib" \
  -o "$dylib" "$root/kit/tools/mw4-msync-vmmap.c"
codesign -fs - "$dylib" 2>/dev/null

cat > "$tmp/probe.c" <<'C'
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    int expect_recover = (argc > 1 && argv[1][0] == '1');
    int check_qos = (argc > 2 && argv[2][0] == '1');
    int print_qos = (argc > 2 && argv[2][0] == 'q');
    if (check_qos || print_qos) {
        qos_class_t q = QOS_CLASS_UNSPECIFIED;
        int rel = 0;
        pthread_get_qos_class_np(pthread_self(), &q, &rel);
        if (print_qos) {
            printf("%u\n", (unsigned)q);
        } else if (q != QOS_CLASS_USER_INTERACTIVE) {
            fprintf(stderr, "expected QOS_CLASS_USER_INTERACTIVE (%u), got %u\n",
                    (unsigned)QOS_CLASS_USER_INTERACTIVE, (unsigned)q);
            return 10;
        }
    }
    mach_vm_size_t sz = 16384;
    mach_vm_address_t src = 0;
    kern_return_t kr = mach_vm_allocate(mach_task_self(), &src, sz, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS) { fprintf(stderr, "alloc failed: %d\n", kr); return 2; }
    memory_object_size_t msz = sz;
    mach_port_t mem = MACH_PORT_NULL;
    kr = mach_make_memory_entry_64(mach_task_self(), &msz, src, VM_PROT_READ | VM_PROT_WRITE, &mem, MACH_PORT_NULL);
    if (kr != KERN_SUCCESS) { fprintf(stderr, "entry failed: %d\n", kr); return 3; }

    /* Case A: VM_FLAGS_ANYWHERE with uninitialized high stack garbage ("hid.") */
    mach_vm_address_t addr = 0x2e64696800000000ULL;
    kr = mach_vm_map(mach_task_self(), &addr, sz, 0, VM_FLAGS_ANYWHERE,
                     mem, 0, FALSE, VM_PROT_READ | VM_PROT_WRITE,
                     VM_PROT_READ | VM_PROT_WRITE, VM_INHERIT_NONE);
    if (expect_recover) {
        if (kr != KERN_SUCCESS || addr == 0) {
            fprintf(stderr, "expected recovery, got kr=%d addr=0x%llx\n", kr, (unsigned long long)addr);
            return 4;
        }
        mach_vm_deallocate(mach_task_self(), addr, sz);
    } else {
        if (kr != KERN_NO_SPACE) {
            fprintf(stderr, "expected KERN_NO_SPACE without interposer, got kr=%d\n", kr);
            return 5;
        }
    }

    /* Case A2: VM_FLAGS_ANYWHERE with wrap-around garbage hint (KERN_INVALID_ADDRESS / KERN_NO_SPACE) */
    mach_vm_address_t wrap = 0xfffffffffffff000ULL;
    kr = mach_vm_map(mach_task_self(), &wrap, sz, 0, VM_FLAGS_ANYWHERE,
                     mem, 0, FALSE, VM_PROT_READ | VM_PROT_WRITE,
                     VM_PROT_READ | VM_PROT_WRITE, VM_INHERIT_NONE);
    if (expect_recover) {
        if (kr != KERN_SUCCESS || wrap == 0) {
            fprintf(stderr, "expected wrap recovery, got kr=%d addr=0x%llx\n", kr, (unsigned long long)wrap);
            return 8;
        }
        mach_vm_deallocate(mach_task_self(), wrap, sz);
    } else if (kr == KERN_SUCCESS) {
        fprintf(stderr, "expected failure without interposer on wrap hint\n");
        return 9;
    }

    /* Case B: VM_FLAGS_FIXED must never be rewritten even with interposer loaded */
    mach_vm_address_t fixed = 0x2e64696800000000ULL;
    kr = mach_vm_map(mach_task_self(), &fixed, sz, 0, VM_FLAGS_FIXED,
                     mem, 0, FALSE, VM_PROT_READ | VM_PROT_WRITE,
                     VM_PROT_READ | VM_PROT_WRITE, VM_INHERIT_NONE);
    if (kr == KERN_SUCCESS) {
        fprintf(stderr, "VM_FLAGS_FIXED unexpectedly succeeded\n");
        return 6;
    }

    /* Case C: Normal zero-initialized VM_FLAGS_ANYWHERE always succeeds */
    mach_vm_address_t zero = 0;
    kr = mach_vm_map(mach_task_self(), &zero, sz, 0, VM_FLAGS_ANYWHERE,
                     mem, 0, FALSE, VM_PROT_READ | VM_PROT_WRITE,
                     VM_PROT_READ | VM_PROT_WRITE, VM_INHERIT_NONE);
    if (kr != KERN_SUCCESS || zero == 0) {
        fprintf(stderr, "zero-initialized call failed: kr=%d\n", kr);
        return 7;
    }
    mach_vm_deallocate(mach_task_self(), zero, sz);
    mach_port_deallocate(mach_task_self(), mem);
    mach_vm_deallocate(mach_task_self(), src, sz);
    return 0;
}
C
clang -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=15.0 -o "$tmp/probe" "$tmp/probe.c"
codesign -fs - "$tmp/probe" 2>/dev/null

base_qos=$("$tmp/probe" 0 q)
MW4_MSYNC_LOG=1 DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe" 1 1 2>"$tmp/msync.err"
grep -q 'recovered mach_vm_map KERN_NO_SPACE (hint 0x2e64696800000000 ->' "$tmp/msync.err"
DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe" 1 1 2>"$tmp/msync-quiet.err"
test ! -s "$tmp/msync-quiet.err"
optout_qos=$(MW4_WINESERVER_QOS=0 DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe" 1 q 2>"$tmp/msync-noqos.err")
test ! -s "$tmp/msync-noqos.err"
test "$optout_qos" = "$base_qos"
sil_optout_qos=$(SIL_WINESERVER_QOS=0 DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe" 1 q 2>"$tmp/msync-nosilqos.err")
test ! -s "$tmp/msync-nosilqos.err"
test "$sil_optout_qos" = "$base_qos"
echo 'PASS libmw4-msync-vmmap.dylib recovers VM_FLAGS_ANYWHERE KERN_NO_SPACE, preserves VM_FLAGS_FIXED, and elevates wineserver QoS (MW4_WINESERVER_QOS=0 & SIL_WINESERVER_QOS=0 opt-outs verified)'

# Verify all seven CrossArch Wine 12 launchers wire the msync interposer onto wineserver,
# NEVER pre-start wineserver -p* ahead of wineboot --init (which causes services.exe error 267),
# and wire non-destructive controller service self-heal for previously broken prefixes.
for launcher in "$kit/mw4.sh" "$kit/tools/iw8mod.sh" "$kit/mw19.sh" "$kit/bo7-kronos.sh" \
                "$kit/tools/bo6-crossarch.sh" "$kit/tools/coldwar-crossarch.sh" "$kit/iw-dx12.sh"; do
  grep -q 'libmw4-msync-vmmap\.dylib' "$launcher" || { echo "FAIL: missing msync shim in $launcher" >&2; exit 1; }
  grep -q 'sil_ca_repair_prefix_services' "$launcher" || { echo "FAIL: missing service self-heal in $launcher" >&2; exit 1; }
  awk '
    /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
    /"\$(wine_bin|wbin|wine)" wineboot --init/ {
      if (prev ~ /(start_.*wineserver|coldwar_server)/ || prev2 ~ /(start_.*wineserver|coldwar_server)/) { bad = 1 }
      if (prev !~ /WINEMSYNC=0 WINEESYNC=0/ && $0 !~ /WINEMSYNC=0 WINEESYNC=0/) { bad = 1 }
      found = 1
    }
    { prev2 = prev; prev = $0 }
    END { exit !(found && !bad) }
  ' "$launcher" || { echo "FAIL: $launcher pre-starts wineserver or omits WINEMSYNC=0 before wineboot --init" >&2; exit 1; }
done
. "$kit/tools/crossarch-prefix.sh"
mkdir -p "$tmp/pfx-ok" "$tmp/pfx-bad1" "$tmp/pfx-bad2"
cat > "$tmp/pfx-ok/system.reg" <<'REG'
[System\\ControlSet001\\Services\\PlugPlay] 1797391106
[System\\ControlSet001\\Services\\winebus] 1797391108
"ImagePath"=str(2):"C:\\windows\\system32\\drivers\\winebus.sys"
REG
cat > "$tmp/pfx-bad1/system.reg" <<'REG'
[System\\ControlSet001\\Services\\winebus] 1797622899
"DisableHidraw"=dword:00000001
"Enable SDL"=dword:00000001
REG
cat > "$tmp/pfx-bad2/system.reg" <<'REG'
[System\\ControlSet001\\Services\\PlugPlay] 1797391106
[System\\ControlSet001\\Services\\winebus] 1797622899
"DisableHidraw"=dword:00000001
REG
if sil_ca_prefix_needs_service_repair "$tmp/pfx-ok"; then echo "FAIL: healthy prefix flagged for repair" >&2; exit 1; fi
sil_ca_prefix_needs_service_repair "$tmp/pfx-bad1" || { echo "FAIL: missing PlugPlay/ImagePath not flagged" >&2; exit 1; }
sil_ca_prefix_needs_service_repair "$tmp/pfx-bad2" || { echo "FAIL: hollow winebus not flagged" >&2; exit 1; }
echo 'PASS all 7 CrossArch Wine 12 launchers wire msync shim safely without breaking wineboot --init and include service self-heal'

# 2. Verify MW4 D3DMetal defaults: universal M1-M5+ NaN/Inf guards (nan=1,1 on all chips;
#    M1 pi=0 vs M2-M5+ pi=1), opt-in MW4_D3DM_FORCE_RTZ_TEXWRITE (.rtz0/.rtz1), MW4_SAMPLE_NAN_STAGE_MASK (.snm<mask>),
#    per-stage bounds check (SIL_BC_STAGE_MASK=0x100), RGB32=0, MW4_D3DM_FAST_IR=1, auto normalization,
#    LLVM/AIR unset hygiene, RAM/FG-aware drawables (3 on >=16 GB; 2 on <=12 GB without FG), and
#    non-colliding split shader cache tags.
sed -n '/^  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal$/,/^  \[ -x "\$gpctl" \]/p' "$kit/mw4.sh" |
  sed '$d' > "$tmp/env.sh"
test -s "$tmp/env.sh"

live_os_build=$(/usr/sbin/sysctl -n kern.osversion 2>/dev/null | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9' || true)

run_env() {
  local chip=$1 ram=${2:-16} gver=${3-D3DMetal-4.0b4}
  shift 3 2>/dev/null || shift $#
  env -i PATH=/usr/bin:/bin "$@" /bin/bash -eu -c '
    . "'"$kit"'/tools/dx12-common.sh"
    chip_gen='"$chip"' mem_gb='"$ram"' gptk4_ver="'"$gver"'" mw4_ca_engine=/tmp/eng
    kit="${TEST_KIT:-}"
    gpu_tier="${TEST_GPU_TIER:-1}"
    case "${MW4_D3DM_MTL4:-auto}" in 0) ca_mtl4=0 ;; *) ca_mtl4=1 ;; esac
    ca_mfx="${MW4_METALFX:-1}"
    ca_dlss_fg="${MW4_DLSS_FG:-auto}"
    f() {
      . "'"$tmp/env.sh"'"
      printf "mtl=%s bc=%s sbm=%s nan=%s,%s pi=%s rgb32=%s ov=%s draw=%s rt=%s rm=%s srm=%s cache=%s air=%s re=%s hoist=%s\n" \
        "$D3DM_MTL4" "$D3DM_BOUNDS_CHECK" "${SIL_BC_STAGE_MASK-<unset>}" \
        "$D3DM_SAMPLE_NAN_TO_ZERO" "$D3DM_FLUSH_POS_INF_TO_NAN" "$D3DM_POSITION_INVARIANCE" \
        "$D3DM_SUPPORT_RGB32_TYPED_BUFFERS" "$D3DM_EXE_OVERRIDE" "$WINE_METAL_MAX_DRAWABLES" "$eff_mw4_rt" \
        "${eff_rm:-off}" "${SIL_MTLFX_REACTIVE_MODE-<unset>}" \
        "$DIRHELPER_USER_DIR_SUFFIX" \
        "${AIR_DISCARD_FRAGMENT_NORETURN-<unset>}" \
        "${METALFE_EARLY_REASSOCIATE-<unset>}" \
        "${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF-<unset>}"
    }
    f
  '
}

# Live kern.osversion + GPTK4 version tag appended by default when MW4_OS_BUILD is unset (M1 16 GB -> nan=1,1, pi=0, draw=3, rm=0; Wave A2 reverted to Apple defaults).
out=$(run_env 1 16 D3DMetal-4.0b4)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4${live_os_build:+.os$live_os_build} air=<unset> re=<unset> hoist=<unset>"

# Chip-aware M1 vs M2/M3/M4/M5+ defaults:
# - M1 (chip_gen=1): bc=1, sbm=0x100, nan=1,1 (Apple7 requires software SAMPLE_NAN_TO_ZERO + FLUSH_POS_INF_TO_NAN), pi=0, rgb32=0, rtz/mlc/uat/rsc/ffn=<unset>, gotg.exe, draw=3 on >=16 GB, rm=0
# - M2-M5+ (chip_gen>=2): bc=1, sbm=0x100, nan=1,1, pi=1, rgb32=0, rtz/mlc/uat/rsc/ffn=<unset>, gotg.exe, draw=3 on >=16 GB, rm=0
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
for gen in 2 3 4 5; do
  out=$(run_env "$gen" 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62)
  test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi1.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
done

# Per-stage BC, runtime guard, RGB32, MW4_SAMPLE_NAN_STAGE_MASK, MW4_D3DM_FORCE_RTZ_TEXWRITE, and missing-dylib opt-outs & non-colliding cache tags.
mkdir -p "$tmp/empty-kit"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_STAGE_BC=0)
test "$out" = "mtl=1 bc=1 sbm=<unset> nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_STAGE_BC=0 MW4_IR_FLUSH_FRAG_NAN=0)
test "$out" = "mtl=1 bc=1 sbm=<unset> nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb0.ffn0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_RUNTIME_GUARD=0)
test "$out" = "mtl=1 bc=1 sbm=<unset> nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=0 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_RUNTIME_ARM64=0)
test "$out" = "mtl=1 bc=1 sbm=<unset> nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=0 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 TEST_KIT="$tmp/empty-kit")
test "$out" = "mtl=1 bc=1 sbm=<unset> nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=0 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_BC_STAGE_MASK=0x104 MW4_D3DM_RGB32_TYPED_BUFFERS=1)
test "$out" = "mtl=1 bc=1 sbm=0x104 nan=1,1 pi=0 rgb32=1 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm104.nan11.pi0.rgb1.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 3 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_SAMPLE_NAN_STAGE_MASK=0x004)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm004.pi1.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_SAMPLE_NAN_STAGE_MASK=compute,fragment)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm104.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_SAMPLE_NAN_STAGE_MASK=off SIL_SAMPLE_NAN_STAGE_MASK=0x100)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_RUNTIME_GUARD=0 MW4_SAMPLE_NAN_STAGE_MASK=0x104)
test "$out" = "mtl=1 bc=1 sbm=<unset> nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=0 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_FORCE_RTZ_TEXWRITE=1)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.rtz1.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 D3DM_FORCE_RTZ_TEXWRITE=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.rtz0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_FORCE_RTZ_TEXWRITE=off D3DM_FORCE_RTZ_TEXWRITE=1)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"

# SIL_MTLFX_REACTIVE_MODE defaults to 0 when MetalFX & mw4-runtime are active;
# explicit 0|1|2|off|unset|auto overrides work cleanly (2/off/unset/invalid leave Apple's default untouched),
# MetalFX=0 and runtime-off unset it, and cache suffix is untouched (runtime-only knob).
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_MTLFX_REACTIVE_MODE=1)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=1 srm=1 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_MTLFX_REACTIVE_MODE=auto)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
for off_rm in 2 off unset 3 bogus; do
  out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_MTLFX_REACTIVE_MODE="$off_rm")
  test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
  out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_MTLFX_REACTIVE_MODE="$off_rm")
  test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
done
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_MTLFX_REACTIVE_MODE=1)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=1 srm=1 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_MTLFX_REACTIVE_MODE=off SIL_MTLFX_REACTIVE_MODE=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_METALFX=0 SIL_MTLFX_REACTIVE_MODE=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_RUNTIME_GUARD=0 SIL_MTLFX_REACTIVE_MODE=0)
test "$out" = "mtl=1 bc=1 sbm=<unset> nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=0 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"

# Opt-in IR overrides (D3DM_FORCE_RTZ_TEXWRITE, D3DM_MIN_LOD_CLAMP, SIL_IR_UNALIGNED_TYPED, SIL_IR_REDUCE_SINCOS, MW4_IR_FLUSH_FRAG_NAN) stay unset by default and isolate caches when set.
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 D3DM_MIN_LOD_CLAMP=0 SIL_IR_UNALIGNED_TYPED=0 SIL_IR_REDUCE_SINCOS=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.mlc0.uat0.rsc0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 D3DM_MIN_LOD_CLAMP=1 SIL_IR_UNALIGNED_TYPED=1 SIL_IR_REDUCE_SINCOS=1)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.mlc1.uat1.rsc1.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_IR_FLUSH_FRAG_NAN=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.ffn0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_IR_FLUSH_FRAG_NAN=1)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.ffn1.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_METAL4_OPT=0 D3DM_MIN_LOD_CLAMP=0 SIL_IR_UNALIGNED_TYPED=0 MW4_IR_FLUSH_FRAG_NAN=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.mlc0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_METAL4_OPT=0 D3DM_MIN_LOD_CLAMP=0 SIL_IR_REDUCE_SINCOS=0 SIL_IR_FLUSH_FRAG_NAN=1)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.mlc0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 D3DM_MIN_LOD_CLAMP=0 D3DM_LOD_BIAS=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.mlc0.ldb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_IR_UNALIGNED_TYPED=0 SIL_IR_REDUCE_SINCOS=0 SIL_IR_FLOAT_TO_UNORM=0 SIL_IR_COHERENT_MASK=0x100)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.uat0.rsc0.ftu0.coh100.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_IR_COMPAT_CLEAR_MASK=0x200)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.cm200.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_IR_COMPAT_CLEAR_MASK=0x600 SIL_IR_COMPAT_STAGE_MASK=0x0fe)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.cm600.cms0fe.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_IR_COMPAT_CLEAR_MASK=0x200 SIL_IR_COMPAT_STAGE_MASK=0x1ff)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.cm200.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_IR_COMPAT_CLEAR_MASK=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_RUNTIME_GUARD=0 SIL_IR_UNALIGNED_TYPED=0 SIL_IR_FLUSH_FRAG_NAN=0 SIL_IR_COMPAT_CLEAR_MASK=0x200)
test "$out" = "mtl=1 bc=1 sbm=<unset> nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=0 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"

# RAM & FG-aware drawables:
# - 3 on ALL >=16 GB Macs (prevents PresentMTL4 nextDrawable half-FPS stall if FG is toggled ON in-game);
# - 2 on <=12 GB (8 GB / 12 GB) Macs when FG is off (3 if MW4_DLSS_FG=1 with Metal 4 + MetalFX);
# - Explicit MW4_CA_DRAWABLES=2|3 wins over MW4_MAX_DRAWABLES=2|3.
out=$(run_env 1 8 D3DMetal-4.0b4 MW4_OS_BUILD=26C62)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=2 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 12 D3DMetal-4.0b4 MW4_OS_BUILD=26C62)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=2 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 8 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_DLSS_FG=1)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 8 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_DLSS_FG=1 MW4_D3DM_MTL4=0)
test "$out" = "mtl=0 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=2 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl0.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 4 24 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 TEST_GPU_TIER=2)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi1.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 3 36 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 TEST_GPU_TIER=3)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi1.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 3 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 TEST_GPU_TIER=3)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi1.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 3 36 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 TEST_GPU_TIER=3 MW4_DLSS_FG=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi1.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 3 36 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 TEST_GPU_TIER=3 MW4_D3DM_MTL4=0)
test "$out" = "mtl=0 bc=1 sbm=0x100 nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl0.bc1.sbm100.nan11.pi1.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 3 36 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 TEST_GPU_TIER=3 MW4_METALFX=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi1.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_DLSS_FG=1)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_DLSS_FG=1 MW4_D3DM_MTL4=0)
test "$out" = "mtl=0 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl0.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 8 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_CA_DRAWABLES=3 MW4_MAX_DRAWABLES=2)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_CA_DRAWABLES=2 MW4_MAX_DRAWABLES=3)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=2 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 3 36 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 TEST_GPU_TIER=3 MW4_CA_DRAWABLES=auto MW4_MAX_DRAWABLES=2)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=2 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi1.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 8 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_CA_DRAWABLES=auto MW4_MAX_DRAWABLES=3)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"

# Explicit 'auto' values normalize cleanly and never leak into env vars or cache suffix.
out=$(run_env 3 24 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 TEST_GPU_TIER=3 MW4_D3DM_MTL4=auto MW4_D3DM_SAMPLE_NAN_TO_ZERO=auto MW4_D3DM_FLUSH_POS_INF_TO_NAN=auto MW4_CA_DRAWABLES=auto)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi1.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"

# Split cache tags: (1,0), (0,1), (0,0), (1,1), pi0 vs pi1, rgb0 vs rgb1, ov tag, GPTK version tag, OS build tag never collide.
out10=$(run_env 2 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_FLUSH_POS_INF_TO_NAN=0)
out01=$(run_env 2 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_SAMPLE_NAN_TO_ZERO=0)
out00=$(run_env 2 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_SAMPLE_NAN_TO_ZERO=0 MW4_D3DM_FLUSH_POS_INF_TO_NAN=0)
outpi0=$(run_env 2 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_POSITION_INVARIANCE=0)
outov=$(run_env 2 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_EXE_OVERRIDE=sp26-cod.exe)
outb5=$(run_env 2 16 D3DMetal-4.0b5 MW4_OS_BUILD=26C62)
test "$out10" = "mtl=1 bc=1 sbm=0x100 nan=1,0 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan10.pi1.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
test "$out01" = "mtl=1 bc=1 sbm=0x100 nan=0,1 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan01.pi1.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
test "$out00" = "mtl=1 bc=1 sbm=0x100 nan=0,0 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan00.pi1.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
test "$outpi0" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
test "$outov" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=1 rgb32=0 ov=sp26-cod.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi1.rgb0.ovsp26codexe.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
test "$outb5" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi1.rgb0.g40b5.os26C62 air=<unset> re=<unset> hoist=<unset>"

# MW4_D3DM_FAST_IR=1 disables bounds/sbm/NaN/Inf/PI/RGB32 by default while respecting explicit individual overrides.
out=$(run_env 4 24 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_FAST_IR=1)
test "$out" = "mtl=1 bc=0 sbm=<unset> nan=0,0 pi=0 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc0.nan00.pi0.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 4 24 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_FAST_IR=1 MW4_D3DM_POSITION_INVARIANCE=1)
test "$out" = "mtl=1 bc=0 sbm=<unset> nan=0,0 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc0.nan00.pi1.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"

# OS build sanitization, empty OS build, empty GPTK version, ambient LLVM unset hygiene, opt-in LLVM, Metal 3, custom cache suffix.
out=$(run_env 2 16 D3DMetal-4.0b4 MW4_OS_BUILD="26C-62 / !@#")
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi1.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 2 16 "" MW4_OS_BUILD="")
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi1.rgb0 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 5 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 AIR_DISCARD_FRAGMENT_NORETURN=1 METALFE_EARLY_REASSOCIATE=1 LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF=1)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi1.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 5 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_BOUNDS_CHECK=0 MW4_AGX3_HOIST=1 MW4_MAX_DRAWABLES=2)
test "$out" = "mtl=1 bc=0 sbm=<unset> nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=2 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc0.nan11.pi1.rgb0.hoist1.g40b4.os26C62 air=<unset> re=<unset> hoist=1"
out=$(run_env 5 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_BOUNDS_CHECK=0 MW4_METALFE_REASSOCIATE=1 MW4_MAX_DRAWABLES=2)
test "$out" = "mtl=1 bc=0 sbm=<unset> nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=2 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl1.bc0.nan11.pi1.rgb0.reassoc1.g40b4.os26C62 air=<unset> re=1 hoist=<unset>"
out=$(run_env 5 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_MTL4=0)
test "$out" = "mtl=0 bc=1 sbm=0x100 nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.crossarch.mtl0.bc1.sbm100.nan11.pi1.rgb0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 5 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_CACHE_SUFFIX=io.siliconium.mw4.custom)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 pi=1 rgb32=0 ov=gotg.exe draw=3 rt=1 rm=0 srm=0 cache=io.siliconium.mw4.custom air=<unset> re=<unset> hoist=<unset>"
echo 'PASS MW4 chip-aware M1/M2-M5+ D3DMetal guards, per-stage BC (0x100), default SIL_MTLFX_REACTIVE_MODE=0, RGB32=0, >=16 GB drawables=3, opt-in IR tags, FAST_IR, and split caches'

# 3. Verify mw4_prune_stale_metal_caches prunes stale OS/GPTK/untagged dirs while keeping active,
#    same-OS/same-GPTK sibling caches, unrelated dirs, and symlinks untouched.
sed -n '/^mw4_prune_stale_metal_caches() {/,/^}$/p' "$kit/mw4.sh" > "$tmp/prune.sh"
sed -n '/^mw4_count_psolibs() {/,/^}$/p' "$kit/mw4.sh" > "$tmp/psolib.sh"
test -s "$tmp/prune.sh" && test -s "$tmp/psolib.sh"
/bin/bash -eu -c '
  tmp="'"$tmp"'"
  home="$tmp/sil-home"
  croot="$home/darwin-cache"
  outside="$tmp/outside-cache"
  mkdir -p "$croot" "$outside"
  mkdir -p \
    "$croot/io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi1.g40b4.os26C62" \
    "$croot/io.siliconium.mw4.crossarch.mtl0.bc1.nan11.pi1.g40b4.os26C62" \
    "$croot/io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi1.g40b3.os26C62" \
    "$croot/io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi1.g40b4.os26B50" \
    "$croot/io.siliconium.mw4.crossarch.mtl1.bc1" \
    "$croot/io.siliconium.bo6.crossarch.mtl1.bc1.os26B50"
  ln -s "$outside" "$croot/io.siliconium.mw4.crossarch.mtl1.bc1.os26B00"
  printf "keep\n" > "$outside/sentinel"

  mkdir -p "$tmp/fakebin"
  cat > "$tmp/fakebin/getconf" <<SH
#!/bin/sh
echo "$croot"
SH
  chmod +x "$tmp/fakebin/getconf"
  . "'"$tmp/prune.sh"'"
  PATH="$tmp/fakebin:/usr/bin:/bin" mw4_prune_stale_metal_caches \
    "io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi1.g40b4.os26C62" "26C62" "40b4"

  test -d "$croot/io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi1.g40b4.os26C62"
  test -d "$croot/io.siliconium.mw4.crossarch.mtl0.bc1.nan11.pi1.g40b4.os26C62"
  test ! -e "$croot/io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi1.g40b3.os26C62"
  test ! -e "$croot/io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi1.g40b4.os26B50"
  test ! -e "$croot/io.siliconium.mw4.crossarch.mtl1.bc1"
  test -d "$croot/io.siliconium.bo6.crossarch.mtl1.bc1.os26B50"
  test -L "$croot/io.siliconium.mw4.crossarch.mtl1.bc1.os26B00"
  test -f "$outside/sentinel"

  # Read-only mw4_count_psolibs counts *.psolib without mutating files.
  . "'"$tmp/psolib.sh"'"
  test "$(mw4_count_psolibs "$tmp/no-sp26")" = "0"
  mkdir -p "$tmp/game/sp26/shadercache"
  printf "PSL\0" > "$tmp/game/sp26/shadercache/a.psolib"
  printf "PSL\0" > "$tmp/game/sp26/shadercache/b.psolib"
  printf "ppso"  > "$tmp/game/sp26/shadercache/ppsod.dat"
  test "$(mw4_count_psolibs "$tmp/game/sp26")" = "2"
  test -f "$tmp/game/sp26/shadercache/a.psolib" && test -f "$tmp/game/sp26/shadercache/ppsod.dat"
'
echo 'PASS MW4 stale Metal cache pruning (symlink-safe) and read-only psolib counting'

# 4. Verify decoupled Reflex/mic suppression, libmw4-runtime-arm64.dylib, libdx12-shader-cache-arm64.dylib
#    (game-launch only, 4 GiB default, opt-out via MW4_MTL_CACHE_CAP_GB=0 / SIL_MTL_CACHE_CAP_GB=0), & telemetry wiring.
sed -n '/^  local reflex_dylib=/,/^  local game_debug=/p' "$kit/mw4.sh" | sed '$d' > "$tmp/dyld.sh"
test -s "$tmp/dyld.sh"
mkdir -p "$tmp/fake-kit/payload/dx12" "$tmp/fake-kit/payload/mw4"
: > "$tmp/fake-kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
: > "$tmp/fake-kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
: > "$tmp/fake-kit/payload/mw4/libmw4-runtime-arm64.dylib"
run_dyld() {
  env -i PATH=/usr/bin:/bin "$@" /bin/bash -eu -c '
    kit="'"${TEST_FAKE_KIT:-$tmp/fake-kit}"'"
    runtime_dylib="$kit/payload/mw4/libmw4-runtime-arm64.dylib"
    eff_reflex="${TEST_REFLEX:-1}" eff_mic="${TEST_MIC:-0}" eff_mw4_rt="${TEST_RT:-1}"
    f() {
      . "'"$tmp/dyld.sh"'"
      printf "sc=%s cap=%s ds=%s dyld=%s\n" "$use_sc" "$eff_sc_cap" "$eff_ds" "$mw4_dyld"
    }
    f
  '
}
out=$(run_dyld)
test "$out" = "sc=1 cap=4 ds=1 dyld=$tmp/fake-kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib:$tmp/fake-kit/payload/mw4/libmw4-runtime-arm64.dylib:$tmp/fake-kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
out=$(run_dyld MW4_MTL_CACHE_CAP_GB=8)
test "$out" = "sc=1 cap=8 ds=1 dyld=$tmp/fake-kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib:$tmp/fake-kit/payload/mw4/libmw4-runtime-arm64.dylib:$tmp/fake-kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
out=$(run_dyld MW4_MTL_CACHE_CAP_GB=0)
test "$out" = "sc=0 cap=0 ds=1 dyld=$tmp/fake-kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib:$tmp/fake-kit/payload/mw4/libmw4-runtime-arm64.dylib"
out=$(run_dyld SIL_MTL_CACHE_CAP_GB=0)
test "$out" = "sc=0 cap=0 ds=1 dyld=$tmp/fake-kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib:$tmp/fake-kit/payload/mw4/libmw4-runtime-arm64.dylib"
out=$(run_dyld SIL_MTL_CACHE_CAP_GB=0 MW4_MTL_CACHE_CAP_GB=8)
test "$out" = "sc=0 cap=8 ds=1 dyld=$tmp/fake-kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib:$tmp/fake-kit/payload/mw4/libmw4-runtime-arm64.dylib"
rm -f "$tmp/fake-kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
out=$(run_dyld)
test "$out" = "sc=0 cap=4 ds=1 dyld=$tmp/fake-kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib:$tmp/fake-kit/payload/mw4/libmw4-runtime-arm64.dylib"

grep -q '\[ "\$eff_reflex" = 1 \] || \[ "\$eff_mic" = 0 \]' "$kit/mw4.sh"
grep -q 'libmw4-runtime-arm64\.dylib' "$kit/mw4.sh"
grep -q 'libdx12-shader-cache-arm64\.dylib' "$kit/mw4.sh"
grep -q '\[ "\$eff_mw4_rt" = 1 \] && \[ -n "\$runtime_dylib" \] && \[ -f "\$runtime_dylib" \]' "$kit/mw4.sh"
grep -q 'SIL_MTL_CACHE_CAP_GB="\$eff_sc_cap"' "$kit/mw4.sh"
grep -q 'MW4_REFLEX_SLEEP="\$eff_reflex" SIL_REFLEX_SLEEP="\$eff_reflex"' "$kit/mw4.sh"
grep -q 'MW4_MIC_CAPTURE="\$eff_mic"' "$kit/mw4.sh"
grep -q 'MW4_PERF_TUNE="\${perf_tune:-\${MW4_PERF_TUNE:-1}}"' "$kit/mw4.sh"
grep -q 'sbm=\${SIL_BC_STAGE_MASK:-off} nan=\${D3DM_SAMPLE_NAN_TO_ZERO},\${D3DM_FLUSH_POS_INF_TO_NAN} pi=\${D3DM_POSITION_INVARIANCE} rgb32=\${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-0} rtz=\${D3DM_FORCE_RTZ_TEXWRITE:-def} snm=\${SIL_SAMPLE_NAN_STAGE_MASK:-off}' "$kit/mw4.sh"
grep -q 'rt=\${eff_mw4_rt:-0} ds=\${eff_ds:-0} rm=\${eff_rm:-off} sc=\${use_sc:-0}' "$kit/mw4.sh"
grep -q 'psolib=\${mw4_psolib_count}' "$kit/mw4.sh"
# Confirm libdx12-shader-cache-arm64.dylib is never referenced before the game-launch section (never wineserver/wineboot/regedit/sc).
test "$(grep -c 'libdx12-shader-cache-arm64\.dylib' "$kit/mw4.sh")" -le 2
echo 'PASS MW4 wires libmw4-runtime-arm64.dylib + libdx12-shader-cache-arm64.dylib (game-launch only), decouples Reflex/mic suppression, and logs full telemetry'
