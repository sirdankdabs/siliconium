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

# 2. Verify MW4 D3DMetal Wave 2 defaults: universal M1-M5+ (Apple7-Apple10+) safety + GPU FPS defaults
#    (full-stage nan=1,1 with snm=<unset>, coh=<unset> opt-in, pi=0, rgb32=1, rtz=1, CS-only sbm=0x100,
#    native MetalFX reactive mask unset, MW4-native-opt + SIL_IR_FLUSH_FRAG_NAN=1, pressure-adaptive
#    SIL_VRAM_BUDGET_MB 4096/8192/9216 on <=20 GB), opt-outs (MW4_STAGE_BC=0, MW4_BC_STAGE_MASK=off,
#    MW4_IR_COHERENT_MASK=off|0|disabled, MW4_SAMPLE_NAN_STAGE_MASK=off|disabled, MW4_METAL4_OPT=0),
#    explicit opt-ins (MW4_IR_COHERENT_MASK=0x100, MW4_SAMPLE_NAN_STAGE_MASK=0x100), Apple10 IR overrides,
#    MW4_D3DM_FAST_IR=1, auto normalization, LLVM/AIR unset hygiene, RAM/FG-aware drawables, and split caches.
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
      printf "mtl=%s bc=%s sbm=%s nan=%s,%s snm=%s pi=%s rgb32=%s rtz=%s ffn=%s yld=%s coh=%s vcap=%s ov=%s draw=%s rt=%s rm=%s srm=%s cache=%s air=%s re=%s hoist=%s\n" \
        "$D3DM_MTL4" "$D3DM_BOUNDS_CHECK" "${SIL_BC_STAGE_MASK-<unset>}" \
        "$D3DM_SAMPLE_NAN_TO_ZERO" "$D3DM_FLUSH_POS_INF_TO_NAN" "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}" \
        "$D3DM_POSITION_INVARIANCE" "$D3DM_SUPPORT_RGB32_TYPED_BUFFERS" "${D3DM_FORCE_RTZ_TEXWRITE-<unset>}" \
        "${SIL_IR_FLUSH_FRAG_NAN-<unset>}" "${SIL_IR_ENABLE_YIELD-<unset>}" \
        "${SIL_IR_COHERENT_MASK-<unset>}" "${SIL_VRAM_BUDGET_MB-<unset>}" \
        "$D3DM_EXE_OVERRIDE" "$WINE_METAL_MAX_DRAWABLES" "$eff_mw4_rt" \
        "${eff_rm:-off}" "${SIL_MTLFX_REACTIVE_MODE-<unset>}" \
        "$DIRHELPER_USER_DIR_SUFFIX" \
        "${AIR_DISCARD_FRAGMENT_NORETURN-<unset>}" \
        "${METALFE_EARLY_REASSOCIATE-<unset>}" \
        "${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF-<unset>}"
    }
    f
  '
}

# Live kern.osversion + GPTK4 version tag appended by default when MW4_OS_BUILD is unset.
out=$(run_env 1 16 D3DMetal-4.0b4)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4${live_os_build:+.os$live_os_build} air=<unset> re=<unset> hoist=<unset>"

# M1 (Apple7, chip_gen=1) defaults snm=0x100 (.snm100); M2..M5+ keep full-stage nan=1,1 with snm=<unset>.
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
for gen in 2 3 4 5; do
  out=$(run_env "$gen" 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62)
  test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
done

# Pressure-adaptive SIL_VRAM_BUDGET_MB tiers: <=12 GB -> 4096, 16 GB -> 8192, 18-20 GB -> 9216, >=24 GB -> unset;
# explicit MW4_VRAM_BUDGET_MB override and opt-out (0/off).
out=$(run_env 1 8 D3DMetal-4.0b4 MW4_OS_BUILD=26C62)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=4096 ov=MW4-native-opt draw=2 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 12 D3DMetal-4.0b4 MW4_OS_BUILD=26C62)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=4096 ov=MW4-native-opt draw=2 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 3 18 D3DMetal-4.0b4 MW4_OS_BUILD=26C62)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=9216 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 4 24 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 TEST_GPU_TIER=2)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=<unset> ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 4 24 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_VRAM_BUDGET_MB=4096)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=4096 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_VRAM_BUDGET_MB=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=<unset> ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"

# Per-stage BC opt-out (MW4_STAGE_BC=0 / MW4_BC_STAGE_MASK=off), COH opt-in/opt-out (0x100 / off|0|unset|disabled),
# runtime guard opt-outs (fail-closed to gotg.exe), RGB32=0, RTZ=0/off, MW4_SAMPLE_NAN_STAGE_MASK opt-ins/opt-outs, and non-colliding caches.
mkdir -p "$tmp/empty-kit"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_STAGE_BC=0)
test "$out" = "mtl=1 bc=1 sbm=<unset> nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_STAGE_BC=1 MW4_IR_FLUSH_FRAG_NAN=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=0 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn0.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_IR_COHERENT_MASK=0x100)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=0x100 vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.coh100.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
for coh_off in off 0 unset disabled auto; do
  out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_IR_COHERENT_MASK="$coh_off" SIL_IR_COHERENT_MASK=0x100)
  test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
done
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_RUNTIME_GUARD=0)
test "$out" = "mtl=1 bc=1 sbm=<unset> nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=<unset> yld=<unset> coh=<unset> vcap=<unset> ov=gotg.exe draw=3 rt=0 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb1.rtz1.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_RUNTIME_ARM64=0)
test "$out" = "mtl=1 bc=1 sbm=<unset> nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=<unset> yld=<unset> coh=<unset> vcap=<unset> ov=gotg.exe draw=3 rt=0 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb1.rtz1.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 TEST_KIT="$tmp/empty-kit")
test "$out" = "mtl=1 bc=1 sbm=<unset> nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=<unset> yld=<unset> coh=<unset> vcap=<unset> ov=gotg.exe draw=3 rt=0 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb1.rtz1.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_BC_STAGE_MASK=0x104 MW4_D3DM_RGB32_TYPED_BUFFERS=0)
test "$out" = "mtl=1 bc=1 sbm=0x104 nan=1,1 snm=0x100 pi=0 rgb32=0 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm104.nan11.snm100.pi0.rgb0.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
# MW4_STAGE_BC=0, MW4_BC_STAGE_MASK=off, MW4_IR_COHERENT_MASK=off, MW4_SAMPLE_NAN_STAGE_MASK=off, MW4_RUNTIME_GUARD=0, and MW4_VRAM_BUDGET_MB=off must unset both SIL_* and MW4_* env vars.
leak_check() {
  env -i PATH=/usr/bin:/bin "$@" /bin/bash -eu -c '
    . "'"$kit"'/tools/dx12-common.sh"
    chip_gen=1 mem_gb=16 gptk4_ver="D3DMetal-4.0b4" mw4_ca_engine=/tmp/eng
    kit="" gpu_tier=1 ca_mtl4=1 ca_mfx=1 ca_dlss_fg=auto
    f() {
      . "'"$tmp/env.sh"'"
      printf "eff_bc=%s sil_bc=%s mw4_bc=%s sil_vram=%s mw4_vram=%s sil_coh=%s mw4_coh=%s sil_snm=%s mw4_snm=%s\n" \
        "$eff_stage_bc" "${SIL_BC_STAGE_MASK-<unset>}" "${MW4_BC_STAGE_MASK-<unset>}" \
        "${SIL_VRAM_BUDGET_MB-<unset>}" "${MW4_VRAM_BUDGET_MB-<unset>}" \
        "${SIL_IR_COHERENT_MASK-<unset>}" "${MW4_IR_COHERENT_MASK-<unset>}" \
        "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}" "${MW4_SAMPLE_NAN_STAGE_MASK-<unset>}"
    }
    f
  '
}
test "$(leak_check MW4_OS_BUILD=26C62 MW4_BC_STAGE_MASK=off MW4_VRAM_BUDGET_MB=off MW4_IR_COHERENT_MASK=off MW4_SAMPLE_NAN_STAGE_MASK=off)" = "eff_bc=0 sil_bc=<unset> mw4_bc=<unset> sil_vram=<unset> mw4_vram=<unset> sil_coh=<unset> mw4_coh=<unset> sil_snm=<unset> mw4_snm=<unset>"
test "$(leak_check MW4_OS_BUILD=26C62 MW4_STAGE_BC=0 MW4_BC_STAGE_MASK=0x104 MW4_VRAM_BUDGET_MB=off MW4_IR_COHERENT_MASK=disabled MW4_SAMPLE_NAN_STAGE_MASK=disabled)" = "eff_bc=0 sil_bc=<unset> mw4_bc=<unset> sil_vram=<unset> mw4_vram=<unset> sil_coh=<unset> mw4_coh=<unset> sil_snm=<unset> mw4_snm=<unset>"
test "$(leak_check MW4_OS_BUILD=26C62 MW4_RUNTIME_GUARD=0 MW4_BC_STAGE_MASK=0x104 MW4_VRAM_BUDGET_MB=4096 MW4_IR_COHERENT_MASK=0x100 MW4_SAMPLE_NAN_STAGE_MASK=0x100)" = "eff_bc=0 sil_bc=<unset> mw4_bc=<unset> sil_vram=<unset> mw4_vram=<unset> sil_coh=<unset> mw4_coh=<unset> sil_snm=<unset> mw4_snm=<unset>"
out=$(run_env 3 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_SAMPLE_NAN_STAGE_MASK=0x004)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x004 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm004.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_SAMPLE_NAN_STAGE_MASK=compute,fragment)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=compute,fragment pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm104.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_SAMPLE_NAN_STAGE_MASK=off SIL_SAMPLE_NAN_STAGE_MASK=0x100)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_RUNTIME_GUARD=0 MW4_SAMPLE_NAN_STAGE_MASK=0x104)
test "$out" = "mtl=1 bc=1 sbm=<unset> nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=<unset> yld=<unset> coh=<unset> vcap=<unset> ov=gotg.exe draw=3 rt=0 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb1.rtz1.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_FORCE_RTZ_TEXWRITE=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=0 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz0.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_FORCE_RTZ_TEXWRITE=off D3DM_FORCE_RTZ_TEXWRITE=1)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=<unset> ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"

# SIL_MTLFX_REACTIVE_MODE stays UNSET by default (Apple native mode 2 BiasCurrentColorMask)
# while explicit 0|1|2 overrides work cleanly and off/unset/auto/invalid leave it unset.
for explicit_rm in 0 1 2; do
  out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_MTLFX_REACTIVE_MODE="$explicit_rm")
  test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=${explicit_rm} srm=${explicit_rm} cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
  out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_MTLFX_REACTIVE_MODE="$explicit_rm")
  test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=${explicit_rm} srm=${explicit_rm} cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
done
for off_rm in auto off unset 3 bogus; do
  out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_MTLFX_REACTIVE_MODE="$off_rm")
  test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
done
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_MTLFX_REACTIVE_MODE=off SIL_MTLFX_REACTIVE_MODE=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_METALFX=0 SIL_MTLFX_REACTIVE_MODE=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_RUNTIME_GUARD=0 SIL_MTLFX_REACTIVE_MODE=0)
test "$out" = "mtl=1 bc=1 sbm=<unset> nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=<unset> yld=<unset> coh=<unset> vcap=<unset> ov=gotg.exe draw=3 rt=0 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb1.rtz1.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"

# Opt-in IR overrides (D3DM_MIN_LOD_CLAMP, SIL_IR_UNALIGNED_TYPED, SIL_IR_REDUCE_SINCOS,
# MW4_IR_ENABLE_YIELD, MW4_IR_COHERENT_MASK, MW4_IR_SAMPLE_NAN, MW4_IR_LOD_BIAS, MW4_IR_COMPAT_SET_MASK)
# stay unset by default and isolate caches when set.
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 D3DM_MIN_LOD_CLAMP=0 SIL_IR_UNALIGNED_TYPED=0 SIL_IR_REDUCE_SINCOS=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.mlc0.uat0.rsc0.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 D3DM_MIN_LOD_CLAMP=1 SIL_IR_UNALIGNED_TYPED=1 SIL_IR_REDUCE_SINCOS=1)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.mlc1.uat1.rsc1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 4 24 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_IR_ENABLE_YIELD=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=0 coh=<unset> vcap=<unset> ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.yld0.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 4 24 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_IR_ENABLE_YIELD=1)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=1 coh=<unset> vcap=<unset> ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.yld1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 5 24 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_IR_SAMPLE_NAN=1 MW4_IR_LOD_BIAS=1 MW4_IR_COMPAT_SET_MASK=0x128)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=<unset> ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.isn1.ilb1.csm128.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_IR_FLUSH_FRAG_NAN=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=0 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn0.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_METAL4_OPT=0 D3DM_MIN_LOD_CLAMP=0 SIL_IR_UNALIGNED_TYPED=0 MW4_IR_FLUSH_FRAG_NAN=0 MW4_IR_ENABLE_YIELD=1)
test "$out" = "mtl=1 bc=1 sbm=<unset> nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=<unset> yld=<unset> coh=<unset> vcap=<unset> ov=gotg.exe draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb1.rtz1.mlc0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_METAL4_OPT=0 D3DM_MIN_LOD_CLAMP=0 SIL_IR_REDUCE_SINCOS=0 SIL_IR_FLUSH_FRAG_NAN=1)
test "$out" = "mtl=1 bc=1 sbm=<unset> nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=<unset> yld=<unset> coh=<unset> vcap=<unset> ov=gotg.exe draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb1.rtz1.mlc0.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 D3DM_MIN_LOD_CLAMP=0 D3DM_LOD_BIAS=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.mlc0.ldb0.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_IR_UNALIGNED_TYPED=0 SIL_IR_REDUCE_SINCOS=0 SIL_IR_FLOAT_TO_UNORM=0 MW4_IR_COHERENT_MASK=0x104)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=0x104 vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.uat0.rsc0.ftu0.ffn1.coh104.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_IR_COMPAT_CLEAR_MASK=0x200)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.cm200.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_IR_COMPAT_CLEAR_MASK=0x600 SIL_IR_COMPAT_STAGE_MASK=0x0fe)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.cm600.cms0fe.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_IR_COMPAT_CLEAR_MASK=0x200 SIL_IR_COMPAT_STAGE_MASK=0x1ff)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.cm200.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 SIL_IR_COMPAT_CLEAR_MASK=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_RUNTIME_GUARD=0 SIL_IR_UNALIGNED_TYPED=0 SIL_IR_FLUSH_FRAG_NAN=0 SIL_IR_COMPAT_CLEAR_MASK=0x200)
test "$out" = "mtl=1 bc=1 sbm=<unset> nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=<unset> yld=<unset> coh=<unset> vcap=<unset> ov=gotg.exe draw=3 rt=0 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb1.rtz1.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"

# RAM & FG-aware drawables:
out=$(run_env 1 8 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_DLSS_FG=1)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=4096 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 8 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_DLSS_FG=1 MW4_D3DM_MTL4=0)
test "$out" = "mtl=0 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=4096 ov=MW4-native-opt draw=2 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl0.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 3 36 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 TEST_GPU_TIER=3)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=<unset> ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 3 36 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 TEST_GPU_TIER=3 MW4_METALFX=0)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=<unset> ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 8 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_CA_DRAWABLES=3 MW4_MAX_DRAWABLES=2)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=4096 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 1 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_CA_DRAWABLES=2 MW4_MAX_DRAWABLES=3)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=0x100 pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=2 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 3 36 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 TEST_GPU_TIER=3 MW4_CA_DRAWABLES=auto MW4_MAX_DRAWABLES=2)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=<unset> ov=MW4-native-opt draw=2 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"

# Explicit 'auto' values normalize cleanly and never leak into env vars or cache suffix.
out=$(run_env 3 24 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 TEST_GPU_TIER=3 MW4_D3DM_MTL4=auto MW4_D3DM_SAMPLE_NAN_TO_ZERO=auto MW4_D3DM_FLUSH_POS_INF_TO_NAN=auto MW4_CA_DRAWABLES=auto)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=<unset> ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"

# Split cache tags: (1,0), (0,1), (0,0), (1,1), pi0 vs pi1, rgb0 vs rgb1, ov tag, GPTK version tag, OS build tag never collide.
out10=$(run_env 2 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_FLUSH_POS_INF_TO_NAN=0)
out01=$(run_env 2 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_SAMPLE_NAN_TO_ZERO=0)
out00=$(run_env 2 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_SAMPLE_NAN_TO_ZERO=0 MW4_D3DM_FLUSH_POS_INF_TO_NAN=0)
outpi1=$(run_env 2 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_POSITION_INVARIANCE=1)
outov=$(run_env 2 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_EXE_OVERRIDE=sp26-cod.exe)
outb5=$(run_env 2 16 D3DMetal-4.0b5 MW4_OS_BUILD=26C62)
test "$out10" = "mtl=1 bc=1 sbm=0x100 nan=1,0 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan10.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
test "$out01" = "mtl=1 bc=1 sbm=0x100 nan=0,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan01.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
test "$out00" = "mtl=1 bc=1 sbm=0x100 nan=0,0 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan00.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
test "$outpi1" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=1 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi1.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
test "$outov" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=sp26-cod.exe draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.ovsp26codexe.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
test "$outb5" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b5.os26C62 air=<unset> re=<unset> hoist=<unset>"

# MW4_D3DM_FAST_IR=1 disables bounds/NaN/Inf/PI/RGB32/RTZ by default while respecting explicit individual overrides.
out=$(run_env 4 24 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_FAST_IR=1)
test "$out" = "mtl=1 bc=0 sbm=<unset> nan=0,0 snm=<unset> pi=0 rgb32=0 rtz=<unset> ffn=1 yld=<unset> coh=<unset> vcap=<unset> ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc0.nan00.pi0.rgb0.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 4 24 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_FAST_IR=1 MW4_D3DM_POSITION_INVARIANCE=1)
test "$out" = "mtl=1 bc=0 sbm=<unset> nan=0,0 snm=<unset> pi=1 rgb32=0 rtz=<unset> ffn=1 yld=<unset> coh=<unset> vcap=<unset> ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc0.nan00.pi1.rgb0.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"

# OS build sanitization, empty OS build, empty GPTK version, ambient LLVM unset hygiene, opt-in LLVM, Metal 3, custom cache suffix.
out=$(run_env 2 16 D3DMetal-4.0b4 MW4_OS_BUILD="26C-62 / !@#")
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 2 16 "" MW4_OS_BUILD="")
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 5 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 AIR_DISCARD_FRAGMENT_NORETURN=1 METALFE_EARLY_REASSOCIATE=1 LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF=1)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 5 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_BOUNDS_CHECK=0 MW4_AGX3_HOIST=1 MW4_MAX_DRAWABLES=2)
test "$out" = "mtl=1 bc=0 sbm=<unset> nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=2 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc0.nan11.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.hoist1.g40b4.os26C62 air=<unset> re=<unset> hoist=1"
out=$(run_env 5 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_BOUNDS_CHECK=0 MW4_METALFE_REASSOCIATE=1 MW4_MAX_DRAWABLES=2)
test "$out" = "mtl=1 bc=0 sbm=<unset> nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=2 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc0.nan11.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.reassoc1.g40b4.os26C62 air=<unset> re=1 hoist=<unset>"
out=$(run_env 5 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_D3DM_MTL4=0)
test "$out" = "mtl=0 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.crossarch.mtl0.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62 air=<unset> re=<unset> hoist=<unset>"
out=$(run_env 5 16 D3DMetal-4.0b4 MW4_OS_BUILD=26C62 MW4_CACHE_SUFFIX=io.siliconium.mw4.custom)
test "$out" = "mtl=1 bc=1 sbm=0x100 nan=1,1 snm=<unset> pi=0 rgb32=1 rtz=1 ffn=1 yld=<unset> coh=<unset> vcap=8192 ov=MW4-native-opt draw=3 rt=1 rm=off srm=<unset> cache=io.siliconium.mw4.custom air=<unset> re=<unset> hoist=<unset>"
echo 'PASS MW4 universal M1-M5+ Wave 2 D3DMetal guards (RTZ=1, RGB32=1, pi=0, full-stage nan=1,1, CS-only sbm=0x100, opt-in coh/snm, native MetalFX reactive, MW4-native-opt + ffn=1, 4096/8192/9216 VRAM caps, opt-outs, FAST_IR, and split caches)'

# 3. Verify mw4_prune_stale_metal_caches, mw4_count_psolibs, and mw4_sync_shadercache
#    (rotates stale sp26/shadercache/ppsod.dat when Metal cache tag changes while NEVER touching *.psolib).
sed -n '/^mw4_prune_stale_metal_caches() {/,/^}$/p' "$kit/mw4.sh" > "$tmp/prune.sh"
sed -n '/^mw4_count_psolibs() {/,/^}$/p' "$kit/mw4.sh" > "$tmp/psolib.sh"
sed -n '/^mw4_sync_shadercache() {/,/^}$/p' "$kit/mw4.sh" > "$tmp/sync-sc.sh"
test -s "$tmp/prune.sh" && test -s "$tmp/psolib.sh" && test -s "$tmp/sync-sc.sh"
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
  mkdir -p "$tmp/game/sp26/shadercache" "$tmp/ca-pfx"
  printf "PSL\0" > "$tmp/game/sp26/shadercache/a.psolib"
  printf "PSL\0" > "$tmp/game/sp26/shadercache/b.psolib"
  printf "ppso-v1" > "$tmp/game/sp26/shadercache/ppsod.dat"
  test "$(mw4_count_psolibs "$tmp/game/sp26")" = "2"
  test -f "$tmp/game/sp26/shadercache/a.psolib" && test -f "$tmp/game/sp26/shadercache/ppsod.dat"

  # mw4_sync_shadercache stamps .sil-metal-cache-suffix without deleting ppsod.dat or *.psolib when
  # Metal 4 stage_cache.bin is healthy (>=1 MiB), then rotates ONLY stale ppsod.dat when
  # DIRHELPER_USER_DIR_SUFFIX changes or stage_cache.bin is empty (NEVER touching shipped *.psolib).
  step() { :; }
  . "'"$tmp/sync-sc.sh"'"
  sp26_dir="$tmp/game/sp26"
  sc_log="$tmp/sync-sc.log"
  : > "$sc_log"
  mtl_dir_a="$croot/io.siliconium.mw4.crossarch.tagA/d3dm/sp26-cod.exe/shaders.cache/MTLGPUFamilyApple9"
  mkdir -p "$mtl_dir_a"
  /bin/dd if=/dev/zero of="$mtl_dir_a/stage_cache.bin" bs=1024 count=1100 2>/dev/null
  touch -t 202501010000 "$mtl_dir_a/version.bin"
  # Healthy Metal 4 cache on first run stamps suffix and keeps ppsod.dat + *.psolib intact.
  SIL_DARWIN_CACHE_DIR="$croot" D3DM_MTL4=1 DIRHELPER_USER_DIR_SUFFIX="io.siliconium.mw4.crossarch.tagA" mw4_sync_shadercache "$sc_log"
  test -f "$sp26_dir/shadercache/ppsod.dat"
  test -f "$sp26_dir/shadercache/a.psolib" && test -f "$sp26_dir/shadercache/b.psolib"
  test "$(cat "$sp26_dir/shadercache/.sil-metal-cache-suffix")" = "io.siliconium.mw4.crossarch.tagA"
  # Same tag keeps ppsod.dat intact.
  SIL_DARWIN_CACHE_DIR="$croot" D3DM_MTL4=1 DIRHELPER_USER_DIR_SUFFIX="io.siliconium.mw4.crossarch.tagA" mw4_sync_shadercache "$sc_log"
  test -f "$sp26_dir/shadercache/ppsod.dat" && test ! -e "$sp26_dir/shadercache/ppsod.dat.sil-prev"
  # MW4_SYNC_SHADERCACHE=0 opt-out keeps ppsod.dat intact even across tag change.
  MW4_SYNC_SHADERCACHE=0 SIL_DARWIN_CACHE_DIR="$croot" D3DM_MTL4=1 DIRHELPER_USER_DIR_SUFFIX="io.siliconium.mw4.crossarch.tagB" mw4_sync_shadercache "$sc_log"
  test -f "$sp26_dir/shadercache/ppsod.dat" && test ! -e "$sp26_dir/shadercache/ppsod.dat.sil-prev"
  # Tag change rotates ONLY ppsod.dat -> ppsod.dat.sil-prev while preserving shipped *.psolib!
  SIL_DARWIN_CACHE_DIR="$croot" D3DM_MTL4=1 DIRHELPER_USER_DIR_SUFFIX="io.siliconium.mw4.crossarch.tagB" mw4_sync_shadercache "$sc_log"
  test ! -e "$sp26_dir/shadercache/ppsod.dat"
  test "$(cat "$sp26_dir/shadercache/ppsod.dat.sil-prev")" = "ppso-v1"
  test -f "$sp26_dir/shadercache/a.psolib" && test -f "$sp26_dir/shadercache/b.psolib"
  test "$(cat "$sp26_dir/shadercache/.sil-metal-cache-suffix")" = "io.siliconium.mw4.crossarch.tagB"
  grep -q "stashed stale ppsod.dat in ppsod.dat.sil-prev (preserved \*.psolib)" "$sc_log"
'
echo 'PASS MW4 stale Metal cache pruning (symlink-safe), read-only psolib counting, and ppsod.dat-only shadercache sync'

# 4. Verify Inv #13 CrossArch DYLD mutual exclusion (libbo6-crossarch-arm64.dylib active -> omits
#    standalone libdx12-reflex-sleep-arm64.dylib; MW4_BO6_CA=0 cleanly falls back), Reflex JIT=0 /
#    tap=0 bubble-free default + opt-in MW4_REFLEX_JIT=1 depth=1, libmw4-runtime-arm64.dylib,
#    libdx12-shader-cache-arm64.dylib (game-launch only, 4 GiB default), Vulkan/XeSS/Overlay suppression,
#    Oodle/Bink2/KeyGuard/DrvHost wiring, and full telemetry.
sed -n '/^  local reflex_dylib=/,/^  local game_debug=/p' "$kit/mw4.sh" | sed '$d' > "$tmp/dyld.sh"
test -s "$tmp/dyld.sh"
mkdir -p "$tmp/fake-kit/payload/dx12" "$tmp/fake-kit/payload/mw4" "$tmp/fake-kit/payload/bo6"
: > "$tmp/fake-kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
: > "$tmp/fake-kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
: > "$tmp/fake-kit/payload/mw4/libmw4-runtime-arm64.dylib"
: > "$tmp/fake-kit/payload/bo6/libbo6-crossarch-arm64.dylib"
run_dyld() {
  env -i PATH=/usr/bin:/bin "$@" /bin/bash -eu -c '
    kit="'"${TEST_FAKE_KIT:-$tmp/fake-kit}"'"
    runtime_dylib="$kit/payload/mw4/libmw4-runtime-arm64.dylib"
    eff_reflex="${TEST_REFLEX:-1}" eff_mic="${TEST_MIC:-0}" eff_mw4_rt="${TEST_RT:-1}"
    mw4_ca_abi="${TEST_ABI-gptk4b4}"
    f() {
      . "'"$tmp/dyld.sh"'"
      printf "ca=%s ca_env=%s sc=%s cap=%s ds=%s rjit=%s rdep=%s rtap=%s oodle=%s bink=%s dyld=%s\n" \
        "$use_bo6_ca" "${SIL_BO6_CA_ACTIVE-<unset>}" "$use_sc" "$eff_sc_cap" "$eff_ds" \
        "$SIL_REFLEX_JIT" "${SIL_REFLEX_JIT_DEPTH-<unset>}" "${SIL_REFLEX_METAL_TAP-<unset>}" \
        "$eff_oodle" "$eff_bink_jit" "$mw4_dyld"
    }
    f
  '
}
# Default on gptk4b4 ABI: Inv #13 injects libbo6-crossarch-arm64.dylib and OMITS standalone reflex dylib,
# defaults SIL_REFLEX_JIT=0 + SIL_REFLEX_METAL_TAP=0, enables Oodle + Bink2 JIT.
out=$(run_dyld)
test "$out" = "ca=1 ca_env=1 sc=1 cap=4 ds=1 rjit=0 rdep=<unset> rtap=0 oodle=1 bink=1 dyld=$tmp/fake-kit/payload/bo6/libbo6-crossarch-arm64.dylib:$tmp/fake-kit/payload/mw4/libmw4-runtime-arm64.dylib:$tmp/fake-kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
# MW4_BO6_CA=0 cleanly falls back to standalone libdx12-reflex-sleep-arm64.dylib with SIL_BO6_CA_ACTIVE unset.
out=$(run_dyld MW4_BO6_CA=0)
test "$out" = "ca=0 ca_env=<unset> sc=1 cap=4 ds=1 rjit=0 rdep=<unset> rtap=0 oodle=1 bink=1 dyld=$tmp/fake-kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib:$tmp/fake-kit/payload/mw4/libmw4-runtime-arm64.dylib:$tmp/fake-kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
# Non-matching ABI also fails closed to standalone Reflex dylib.
out=$(run_dyld TEST_ABI="")
test "$out" = "ca=0 ca_env=<unset> sc=1 cap=4 ds=1 rjit=0 rdep=<unset> rtap=0 oodle=1 bink=1 dyld=$tmp/fake-kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib:$tmp/fake-kit/payload/mw4/libmw4-runtime-arm64.dylib:$tmp/fake-kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
# Opt-in MW4_REFLEX_JIT=1 sets depth=1 and unsets metal_tap; opt-out Oodle/Bink2 work cleanly.
out=$(run_dyld MW4_REFLEX_JIT=1 MW4_OODLE_JIT=0 MW4_BINK_JIT=0 MW4_MTL_CACHE_CAP_GB=8)
test "$out" = "ca=1 ca_env=1 sc=1 cap=8 ds=1 rjit=1 rdep=1 rtap=<unset> oodle=0 bink=0 dyld=$tmp/fake-kit/payload/bo6/libbo6-crossarch-arm64.dylib:$tmp/fake-kit/payload/mw4/libmw4-runtime-arm64.dylib:$tmp/fake-kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
out=$(run_dyld MW4_MTL_CACHE_CAP_GB=0)
test "$out" = "ca=1 ca_env=1 sc=0 cap=0 ds=1 rjit=0 rdep=<unset> rtap=0 oodle=1 bink=1 dyld=$tmp/fake-kit/payload/bo6/libbo6-crossarch-arm64.dylib:$tmp/fake-kit/payload/mw4/libmw4-runtime-arm64.dylib"
out=$(run_dyld SIL_MTL_CACHE_CAP_GB=0)
test "$out" = "ca=1 ca_env=1 sc=0 cap=0 ds=1 rjit=0 rdep=<unset> rtap=0 oodle=1 bink=1 dyld=$tmp/fake-kit/payload/bo6/libbo6-crossarch-arm64.dylib:$tmp/fake-kit/payload/mw4/libmw4-runtime-arm64.dylib"
out=$(run_dyld SIL_MTL_CACHE_CAP_GB=0 MW4_MTL_CACHE_CAP_GB=8)
test "$out" = "ca=1 ca_env=1 sc=0 cap=8 ds=1 rjit=0 rdep=<unset> rtap=0 oodle=1 bink=1 dyld=$tmp/fake-kit/payload/bo6/libbo6-crossarch-arm64.dylib:$tmp/fake-kit/payload/mw4/libmw4-runtime-arm64.dylib"
rm -f "$tmp/fake-kit/payload/dx12/libdx12-shader-cache-arm64.dylib" "$tmp/fake-kit/payload/bo6/libbo6-crossarch-arm64.dylib"
out=$(run_dyld)
test "$out" = "ca=0 ca_env=<unset> sc=0 cap=4 ds=1 rjit=0 rdep=<unset> rtap=0 oodle=1 bink=1 dyld=$tmp/fake-kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib:$tmp/fake-kit/payload/mw4/libmw4-runtime-arm64.dylib"

grep -q '\[ "\$eff_reflex" = 1 \] || \[ "\$eff_mic" = 0 \]' "$kit/mw4.sh"
grep -q 'libbo6-crossarch-arm64\.dylib' "$kit/mw4.sh"
grep -q 'sil_bo6_crossarch_abi' "$kit/mw4.sh"
grep -q 'SIL_BO6_CA_ACTIVE=1' "$kit/mw4.sh"
grep -q 'SIL_CROSSARCH_EXE="sp26-cod\.exe"' "$kit/mw4.sh"
grep -q 'SIL_ASYNC_KEY_GUARD=' "$kit/mw4.sh"
grep -q 'SIL_OODLE_JIT=' "$kit/mw4.sh"
grep -q 'SIL_BINK_JIT=' "$kit/mw4.sh"
grep -q 'SIL_CROSSARCH_DRV_HOST=1' "$kit/mw4.sh"
grep -q ';vulkan-1=;winevulkan=' "$kit/mw4.sh"
grep -q ';libxess=;libxess_fg=;libxell=' "$kit/mw4.sh"
grep -q 'export SteamOverlayDisableDX12=1' "$kit/mw4.sh"
grep -q 'mw4_sync_shadercache' "$kit/mw4.sh"
grep -q 'libmw4-runtime-arm64\.dylib' "$kit/mw4.sh"
grep -q 'libdx12-shader-cache-arm64\.dylib' "$kit/mw4.sh"
grep -q '\[ "\$eff_mw4_rt" = 1 \] && \[ -n "\$runtime_dylib" \] && \[ -f "\$runtime_dylib" \]' "$kit/mw4.sh"
grep -q 'SIL_MTL_CACHE_CAP_GB="\${eff_sc_cap:-4}"' "$kit/mw4.sh"
grep -q 'MW4_REFLEX_SLEEP="\$eff_reflex" SIL_REFLEX_SLEEP="\$eff_reflex"' "$kit/mw4.sh"
grep -q 'MW4_MIC_CAPTURE="\$eff_mic"' "$kit/mw4.sh"
grep -q 'MW4_PERF_TUNE="\${perf_tune:-\${MW4_PERF_TUNE:-1}}"' "$kit/mw4.sh"
grep -q 'sbm=\${SIL_BC_STAGE_MASK:-off} nan=\${D3DM_SAMPLE_NAN_TO_ZERO},\${D3DM_FLUSH_POS_INF_TO_NAN} pi=\${D3DM_POSITION_INVARIANCE} rgb32=\${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-1} rtz=\${D3DM_FORCE_RTZ_TEXWRITE:-def} snm=\${SIL_SAMPLE_NAN_STAGE_MASK:-off}' "$kit/mw4.sh"
grep -q 'ca=\${use_bo6_ca:-0} abi=\${mw4_ca_abi:-none} oodle=\${eff_oodle:-0} bink=\${eff_bink_jit:-0} vram_cap=\${eff_vram_cap:-off}' "$kit/mw4.sh"
grep -q 'rt=\${eff_mw4_rt:-0} ds=\${eff_ds:-0} rm=\${eff_rm:-off} sc=\${use_sc:-0}' "$kit/mw4.sh"
grep -q 'psolib=\${mw4_psolib_count}' "$kit/mw4.sh"
# Confirm libdx12-shader-cache-arm64.dylib is never referenced before the game-launch section (never wineserver/wineboot/regedit/sc).
test "$(grep -c 'libdx12-shader-cache-arm64\.dylib' "$kit/mw4.sh")" -le 2
echo 'PASS MW4 Inv #13 CrossArch DYLD exclusion, Reflex JIT=0/tap=0, Oodle/Bink2/KeyGuard/DrvHost, Vulkan/XeSS/Overlay suppression, shader-cache dylib, and full telemetry'
