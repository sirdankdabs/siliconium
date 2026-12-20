#!/bin/bash
# Offline audit & smoke tests for BO6 ARM64 CrossArchitecture shim
# (bo6-crossarch-nop.c, bo6-crossarch-tramp.S, bo6-crossarch-abi.sh,
#  and libbo6-crossarch-arm64.dylib). Strictly read-only on repo/host caches.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
kit=${KIT:-$root/kit}

src_c="$kit/tools/bo6-crossarch-nop.c"
src_s="$kit/tools/bo6-crossarch-tramp.S"
abi_sh="$kit/tools/bo6-crossarch-abi.sh"
dylib="$kit/payload/bo6/libbo6-crossarch-arm64.dylib"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

# 1. Presence & shell syntax
for f in "$src_c" "$src_s" "$abi_sh" "$dylib"; do
  [ -f "$f" ] || fail "missing artifact: $f"
done
/bin/bash -n "$abi_sh" || fail "bash -n failed on $abi_sh"
pass "all shim artifacts exist and bo6-crossarch-abi.sh parses cleanly"

# 2. Binary verification on staged libbo6-crossarch-arm64.dylib
lipo -verify_arch arm64 "$dylib" || fail "dylib is not arm64"
archs=$(lipo -archs "$dylib")
[ "$archs" = "arm64" ] || fail "expected pure arm64 dylib, got: $archs"

install_name=$(otool -D "$dylib" | tail -n +2 | tr -d '[:space:]')
[ "$install_name" = "@rpath/libbo6-crossarch-arm64.dylib" ] || \
  fail "unexpected install_name: $install_name"

minos=$(otool -l "$dylib" | awk '/LC_BUILD_VERSION/{f=1} f && /minos /{print $2; exit}')
[ "$minos" = "15.0" ] || fail "expected minos 15.0, got: ${minos:-<missing>}"

codesign --verify --strict "$dylib" || fail "codesign --verify --strict failed"

bad_path_re='(/U''sers/|/private/var/|/private/tmp/)'
if strings -a "$dylib" | grep -E "$bad_path_re"; then
  fail "leaked host path string in $dylib"
fi
pass "dylib binary gates (arm64, minos 15.0, @rpath install_name, strict codesign, zero leaked paths)"

# 3. Clean recompile verification with exact build-app.sh flags
rebuilt="$tmp/libbo6-crossarch-arm64.dylib"
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 \
  -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." \
  -fdebug-prefix-map="$root=." \
  -install_name "@rpath/libbo6-crossarch-arm64.dylib" \
  -o "$rebuilt" "$src_c" "$src_s"
codesign -fs - "$rebuilt" >/dev/null 2>&1
lipo -verify_arch arm64 "$rebuilt" || fail "rebuilt dylib not arm64"
codesign --verify --strict "$rebuilt" || fail "rebuilt dylib codesign failed"
if strings -a "$rebuilt" | grep -E "$bad_path_re"; then
  fail "rebuilt dylib leaked host path string"
fi
pass "source compiles cleanly with -Wall -Wextra -Werror and exact build-app.sh flags"

# 4. Static source code audit
# 4a. Strictly scoped to sp24-cod.exe and no Cold War / MW4 exe targets
grep -q 'sp24-cod\.exe' "$src_c" || fail "missing sp24-cod.exe process scoping"
if grep -E '"BlackOpsColdWar\.exe"|"sp26-cod\.exe"|"ModernWarfare\.exe"' "$src_c"; then
  fail "foreign game executable found in $src_c"
fi

# 4b. Zero Cold War game-specific RVAs or functions
for forbidden in \
  '0x095d3780' '0x95d3780' \
  '0x0c5d0bd5' '0xc5d0bd5' '0x0c5d0bda' '0xc5d0bda' '0x0c5d0f90' '0xc5d0f90' \
  '0x4b75' '0x4530' \
  'setup_decode_lock_fix' 'try_patch_discord_veh_bridge' \
  'BinkGetGPUDataBuffersInfo'; do
  if grep -iE "$forbidden" "$src_c" "$src_s" >/dev/null 2>&1; then
    fail "forbidden Cold War RVA/hook/Bink stub '$forbidden' found in shim sources"
  fi
done

# 4c. Master kill switch & Tier A / Tier B / Tier C controls
for sym in \
  'BO6_CROSSARCH_NOP' \
  'BO6_MIC_CAPTURE' \
  'SIL_MIC_CAPTURE' \
  'BO6_WINEMAC_FIX' \
  'BO6_CA_SIGUSR1_STACK_FIX' \
  'BO6_AUTO_FOCUS' \
  'BO6_DISMISS_OPTIMAL' \
  'BO6_PERF_TUNE' \
  'BO6_CA_SHADOW_FF25' \
  'BO6_CA_NTCTX_GUARD' \
  'BO6_CA_UNWIND_FIX' \
  'BO6_REFLEX_SLEEP' \
  'SIL_BO6_CA_ABI' \
  'gptk4b4' \
  'BO6_CA_SP_ALIGN' \
  'BO6_CA_FS_PROMOTE' \
  'BO6_CA_SINGLE_STEP' \
  'BO6_SKIP_TESS'; do
  grep -q "$sym" "$src_c" || fail "missing required control/gate '$sym' in $src_c"
done

# 4d. Helper/non-target process exclusions
for reject_proc in codCrashHandler bootstrapper winedevice wineboot services regedit sc.exe conhost WerFault; do
  grep -qi "$reject_proc" "$src_c" || fail "expected explicit process exclusion or strict sp24-cod.exe check for $reject_proc"
done
pass "static source audit (scoping, zero CW RVAs, zero Bink stub, all Tier A/B/C controls)"

# 5. Dynamic injection smoke tests via disposable arm64 probe + fake D3DMetal.framework
# Using BO6_SKIP_TESS=1 with a synthetic D3DMetal.framework exporting CompileHull proves
# ACTUAL constructor activation vs no-op (non-target processes & kill switch keep 0x1234;
# active sp24-cod.exe with BO6_SKIP_TESS=1 patches CompileHull -> 0, and BO6_SKIP_TESS=0 keeps 0x1234).
cat > "$tmp/fake_d3dmetal.S" <<'EOF'
.text
.globl __ZN14D3DMStageCache11CompileHullERK18D3DMShaderBytecodeRK17D3DMRootSignatureb15IRStripCutIndex
.p2align 2
__ZN14D3DMStageCache11CompileHullERK18D3DMShaderBytecodeRK17D3DMRootSignatureb15IRStripCutIndex:
    /* Exact GPTK 4.0b4 arm64 CompileHull opening prologue (16 bytes) */
    sub sp, sp, #0xd0
    stp x26, x25, [sp, #0x80]
    stp x24, x23, [sp, #0x90]
    stp x22, x21, [sp, #0xa0]
    add sp, sp, #0xd0
    mov x0, #0x1234
    ret
EOF
clang -arch arm64 -O2 -dynamiclib -mmacosx-version-min=15.0 \
  -install_name "@rpath/D3DMetal.framework" \
  -o "$tmp/D3DMetal.framework" "$tmp/fake_d3dmetal.S"
codesign -fs - "$tmp/D3DMetal.framework" >/dev/null 2>&1

mkdir -p "$tmp/hull_mismatch"
cat > "$tmp/fake_d3dmetal_mismatch.c" <<'EOF'
#include <stdint.h>
uint64_t _ZN14D3DMStageCache11CompileHullERK18D3DMShaderBytecodeRK17D3DMRootSignatureb15IRStripCutIndex(void) {
    return 0x1234ULL;
}
EOF
clang -arch arm64 -O2 -dynamiclib -mmacosx-version-min=15.0 \
  -install_name "@rpath/D3DMetal.framework" \
  -o "$tmp/hull_mismatch/D3DMetal.framework" "$tmp/fake_d3dmetal_mismatch.c"
codesign -fs - "$tmp/hull_mismatch/D3DMetal.framework" >/dev/null 2>&1

cat > "$tmp/fake_cafw.c" <<'EOF'
#include <stdint.h>
int determine_action(uint32_t t, void *c, void *e) { (void)t; (void)c; (void)e; return 0; }
void convert_to_x86_context(uint32_t t, void *c, void *e, void *x) { (void)t; (void)c; (void)e; (void)x; }
void convert_to_arm_context(uint32_t t, void *c, void *x, void *e) { (void)t; (void)c; (void)x; (void)e; }
void invalidate_region(uint32_t t, uint64_t a, uint64_t s) { (void)t; (void)a; (void)s; }
int framework_init(uint32_t t, void *p) { (void)t; (void)p; return 0; }
void set_context_gpr_state(void *c, const void *g) { (void)c; (void)g; }
void x86_resume(void) {}
EOF
clang -arch arm64 -O2 -dynamiclib -mmacosx-version-min=15.0 \
  -install_name "@rpath/CrossArchitecture.framework" \
  -o "$tmp/CrossArchitecture.framework" "$tmp/fake_cafw.c"
codesign -fs - "$tmp/CrossArchitecture.framework" >/dev/null 2>&1

cat > "$tmp/probe.c" <<'EOF'
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
typedef uint64_t (*hull_fn)(void);
int main(int argc, char **argv) {
    (void)argv;
    const char *fw = getenv("FAKE_D3DM_PATH");
    uint64_t rv = 0xdeadULL;
    if (fw) {
        void *h = dlopen(fw, RTLD_NOW);
        if (!h) { fprintf(stderr, "dlopen failed: %s\n", dlerror()); return 2; }
        hull_fn fn = (hull_fn)dlsym(h, "_ZN14D3DMStageCache11CompileHullERK18D3DMShaderBytecodeRK17D3DMRootSignatureb15IRStripCutIndex");
        if (!fn) { fprintf(stderr, "dlsym failed\n"); return 3; }
        rv = fn();
    }
    int ss_hook = -1;
    const char *cafw = getenv("FAKE_CAFW_PATH");
    if (cafw) {
        void *h = dlopen(cafw, RTLD_NOW);
        if (!h) { fprintf(stderr, "dlopen cafw failed: %s\n", dlerror()); return 4; }
        void **sym = (void **)dlsym(RTLD_DEFAULT, "g_bo6_orig_x86_resume");
        if (!sym) { fprintf(stderr, "dlsym g_bo6_orig_x86_resume failed\n"); return 5; }
        ss_hook = (*sym != NULL) ? 1 : 0;
    }
    printf("PROBE_OK argc=%d hull=0x%llx ss_hook=%d\n", argc, (unsigned long long)rv, ss_hook);
    return 0;
}
EOF
clang -arch arm64 -O2 -mmacosx-version-min=15.0 -o "$tmp/probe" "$tmp/probe.c"
codesign -fs - "$tmp/probe" >/dev/null 2>&1

# 5a. Kill switch BO6_CROSSARCH_NOP=0 on sp24-cod.exe must be an immediate no-op (hull stays 0x1234)
out=$(FAKE_D3DM_PATH="$tmp/D3DMetal.framework" DYLD_INSERT_LIBRARIES="$dylib" \
  BO6_CROSSARCH_NOP=0 BO6_SKIP_TESS=1 BO6_CA_DEBUG=1 \
  "$tmp/probe" 'C:\bo6\sp24\sp24-cod.exe' 2>&1)
echo "$out" | grep -q 'PROBE_OK .* hull=0x1234' || fail "kill switch BO6_CROSSARCH_NOP=0 did not prevent activation: $out"

# 5b. Default BO6_SKIP_TESS=0 on sp24-cod.exe must NOT patch CompileHull (opt-in only!)
out=$(FAKE_D3DM_PATH="$tmp/D3DMetal.framework" DYLD_INSERT_LIBRARIES="$dylib" \
  BO6_CROSSARCH_NOP=1 \
  "$tmp/probe" 'C:\bo6\sp24\sp24-cod.exe' 2>&1)
echo "$out" | grep -q 'PROBE_OK .* hull=0x1234' || fail "CompileHull patched despite BO6_SKIP_TESS unset: $out"

# 5c. Non-target executables (including substring lookalikes & cmd/start wrappers) must NEVER activate
for other in \
  'C:\bo6\sp24\codCrashHandler.exe' \
  'C:\bo6\bootstrapper.exe' \
  'C:\bo6\bootstrapperCrashHandler.exe' \
  'C:\windows\system32\winedevice.exe' \
  'C:\windows\system32\wineboot.exe' \
  'C:\windows\system32\services.exe' \
  'C:\windows\system32\regedit.exe' \
  'C:\windows\system32\sc.exe' \
  'C:\windows\system32\conhost.exe' \
  'C:\windows\system32\WerFault.exe' \
  'C:\coldwar\BlackOpsColdWar.exe' \
  'C:\mw4\sp26\sp26-cod.exe' \
  'C:\bo6\sp24\not-sp24-cod.exe' \
  'C:\bo6\sp24\sp24-cod.exe.bak'; do
  out=$(FAKE_D3DM_PATH="$tmp/D3DMetal.framework" DYLD_INSERT_LIBRARIES="$dylib" \
    BO6_CROSSARCH_NOP=1 BO6_SKIP_TESS=1 \
    "$tmp/probe" "$other" 2>&1)
  echo "$out" | grep -q 'PROBE_OK .* hull=0x1234' || fail "shim falsely activated on non-target '$other': $out"
done
# Also verify cmd.exe /c sp24-cod.exe does not activate
out=$(FAKE_D3DM_PATH="$tmp/D3DMetal.framework" DYLD_INSERT_LIBRARIES="$dylib" \
  BO6_CROSSARCH_NOP=1 BO6_SKIP_TESS=1 \
  "$tmp/probe" 'C:\windows\system32\cmd.exe' '/c' 'sp24-cod.exe' 2>&1)
echo "$out" | grep -q 'PROBE_OK .* hull=0x1234' || fail "shim falsely activated on cmd.exe wrapper: $out"

# 5d. Target sp24-cod.exe with BO6_SKIP_TESS=1 MUST activate and patch matching CompileHull -> 0x0
for abi in "" "wrong-abi" "gptk4b4"; do
  out=$(FAKE_D3DM_PATH="$tmp/D3DMetal.framework" DYLD_INSERT_LIBRARIES="$dylib" \
    BO6_CROSSARCH_NOP=1 BO6_SKIP_TESS=1 SIL_BO6_CA_ABI="$abi" \
    "$tmp/probe" 'C:\bo6\sp24\sp24-cod.exe' 'hdeyguxs3zaumvlgvybm2vyc' 2>&1)
  echo "$out" | grep -q 'PROBE_OK .* hull=0x0' || fail "shim failed to activate on sp24-cod.exe (ABI=$abi): $out"
done

# 5d-neg. Mismatched CompileHull prologue MUST fail closed (never overwrite unknown future D3DMetal code)
out=$(FAKE_D3DM_PATH="$tmp/hull_mismatch/D3DMetal.framework" DYLD_INSERT_LIBRARIES="$dylib" \
  BO6_CROSSARCH_NOP=1 BO6_SKIP_TESS=1 SIL_BO6_CA_ABI="gptk4b4" \
  "$tmp/probe" 'C:\bo6\sp24\sp24-cod.exe' 2>&1)
echo "$out" | grep -q 'PROBE_OK .* hull=0x1234' || fail "mismatched CompileHull prologue was patched instead of failing closed: $out"

# 5e. BO6_CA_SINGLE_STEP defaults ON under gptk4b4, respects =0 opt-out, and stays OFF without gptk4b4
out=$(FAKE_CAFW_PATH="$tmp/CrossArchitecture.framework" DYLD_INSERT_LIBRARIES="$dylib" \
  BO6_CROSSARCH_NOP=1 SIL_BO6_CA_ABI="gptk4b4" \
  "$tmp/probe" 'C:\bo6\sp24\sp24-cod.exe' 2>&1)
echo "$out" | grep -q 'PROBE_OK .* ss_hook=1' || fail "BO6_CA_SINGLE_STEP did not default ON under gptk4b4: $out"

out=$(FAKE_CAFW_PATH="$tmp/CrossArchitecture.framework" DYLD_INSERT_LIBRARIES="$dylib" \
  BO6_CROSSARCH_NOP=1 SIL_BO6_CA_ABI="gptk4b4" BO6_CA_SINGLE_STEP=1 \
  "$tmp/probe" 'C:\bo6\sp24\sp24-cod.exe' 2>&1)
echo "$out" | grep -q 'PROBE_OK .* ss_hook=1' || fail "BO6_CA_SINGLE_STEP=1 failed under gptk4b4: $out"

out=$(FAKE_CAFW_PATH="$tmp/CrossArchitecture.framework" DYLD_INSERT_LIBRARIES="$dylib" \
  BO6_CROSSARCH_NOP=1 SIL_BO6_CA_ABI="gptk4b4" BO6_CA_SINGLE_STEP=0 \
  "$tmp/probe" 'C:\bo6\sp24\sp24-cod.exe' 2>&1)
echo "$out" | grep -q 'PROBE_OK .* ss_hook=0' || fail "BO6_CA_SINGLE_STEP=0 opt-out did not disable single-step: $out"

for abi in "" "wrong-abi"; do
  out=$(FAKE_CAFW_PATH="$tmp/CrossArchitecture.framework" DYLD_INSERT_LIBRARIES="$dylib" \
    BO6_CROSSARCH_NOP=1 SIL_BO6_CA_ABI="$abi" \
    "$tmp/probe" 'C:\bo6\sp24\sp24-cod.exe' 2>&1)
  echo "$out" | grep -q 'PROBE_OK .* ss_hook=0' || fail "single-step enabled without gptk4b4 (ABI=$abi, unset): $out"

  out=$(FAKE_CAFW_PATH="$tmp/CrossArchitecture.framework" DYLD_INSERT_LIBRARIES="$dylib" \
    BO6_CROSSARCH_NOP=1 SIL_BO6_CA_ABI="$abi" BO6_CA_SINGLE_STEP=1 \
    "$tmp/probe" 'C:\bo6\sp24\sp24-cod.exe' 2>&1)
  echo "$out" | grep -q 'PROBE_OK .* ss_hook=0' || fail "single-step enabled without gptk4b4 (ABI=$abi, =1): $out"
done

out=$(FAKE_CAFW_PATH="$tmp/CrossArchitecture.framework" DYLD_INSERT_LIBRARIES="$dylib" \
  BO6_CROSSARCH_NOP=0 SIL_BO6_CA_ABI="gptk4b4" \
  "$tmp/probe" 'C:\bo6\sp24\sp24-cod.exe' 2>&1)
echo "$out" | grep -q 'PROBE_OK .* ss_hook=0' || fail "kill switch BO6_CROSSARCH_NOP=0 did not disable single-step: $out"

pass "dynamic injection smoke tests (CompileHull, strict basename scoping, single-step default-ON under gptk4b4 + =0 opt-out + non-gptk4b4 OFF)"

# 5f. Synthetic D3DMetal.framework NvAPI Reflex sleep pacing + Present1 tail fallback tests (Tier A)
mkdir -p "$tmp/reflex_stub" "$tmp/reflex_nonstub" "$tmp/reflex_pres1_mismatch"
cat > "$tmp/fake_reflex_stub.S" <<'EOF'
.text
// Exact GPTK 4.0b4 D3DMetal.framework stub instructions (28 + 56 + 16 bytes)
.p2align 4
.globl __ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS
__ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS:
    .long 0xf81f0ff2 // str   x18, [sp, #-0x10]!
    .long 0xb9400028 // ldr   w8, [x1]
    .long 0x51404108 // sub   w8, w8, #0x10, lsl #12
    .long 0x7100b11f // cmp   w8, #0x2c
    .long 0x5a9f03e0 // csetm w0, ne
    .long 0xf84107f2 // ldr   x18, [sp], #0x10
    .long 0xd65f03c0 // ret

.p2align 4
.globl __ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS
__ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS:
    .long 0xf81f0ff2 // str   x18, [sp, #-0x10]!
    .long 0xb9400028 // ldr   w8, [x1]
    .long 0x51404108 // sub   w8, w8, #0x10, lsl #12
    .long 0x7102211f // cmp   w8, #0x88
    .long 0x540000e1 // b.ne  +0x1c
    .long 0x52800000 // mov   w0, #0x0
    .long 0x7900083f // strh  wzr, [x1, #0x4]
    .long 0x3900183f // strb  wzr, [x1, #0x6]
    .long 0xb900083f // str   wzr, [x1, #0x8]
    .long 0x3900303f // strb  wzr, [x1, #0xc]
    .long 0x14000002 // b     +0x8
    .long 0x12800000 // mov   w0, #-0x1
    .long 0xf84107f2 // ldr   x18, [sp], #0x10
    .long 0xd65f03c0 // ret

.p2align 4
.globl __ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown
__ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown:
    .long 0xf81f0ff2 // str   x18, [sp, #-0x10]!
    .long 0x52800000 // mov   w0, #0x0
    .long 0xf84107f2 // ldr   x18, [sp], #0x10
    .long 0xd65f03c0 // ret
// Sentinel immediately following the 16-byte NvAPI_D3D_Sleep stub (must remain intact)
.globl _fake_reflex_after_sleep
_fake_reflex_after_sleep:
    mov w0, #0x42
    ret

// Exact GPTK 4.0b4 DXGISwapChain::Present1 4-word prologue + synthetic body.
// Records call count, args (w1, w2, x3), and cntvct_el0 timestamp into *x0
// (when x0 != NULL) before returning HRESULT (0x087a0001 if w1==7 else 0).
.p2align 4
.globl __ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS
__ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS:
    .long 0xd10403ff // sub sp, sp, #0x100
    .long 0xf90053f2 // str x18, [sp, #0xa0]
    .long 0x6d0b23e9 // stp d9, d8, [sp, #0xb0]
    .long 0xa90c5ff8 // stp x24, x23, [sp, #0xc0]
    stp x29, x30, [sp, #0xf0]
    cbz x0, .Lfake_p1_noctx
    ldr x8, [x0, #0]
    add x8, x8, #1
    str x8, [x0, #0]
    str w1, [x0, #8]
    str w2, [x0, #12]
    str x3, [x0, #16]
    mrs x9, cntvct_el0
    str x9, [x0, #24]
.Lfake_p1_noctx:
    cmp w1, #7
    b.ne .Lfake_p1_ok
    mov w0, #0x0001
    movk w0, #0x087a, lsl #16 // DXGI_STATUS_OCCLUDED (0x087a0001)
    b .Lfake_p1_ret
.Lfake_p1_ok:
    mov w0, #0
.Lfake_p1_ret:
    ldp x29, x30, [sp, #0xf0]
    ldp x24, x23, [sp, #0xc0]
    ldp d9, d8, [sp, #0xb0]
    ldr x18, [sp, #0xa0]
    add sp, sp, #0x100
    ret

// Exact GPTK 4.0b4 ngx::FrameGeneratorMPL::Evaluate 4-word prologue + synthetic body
.p2align 4
.globl __ZNK3ngx17FrameGeneratorMPL8EvaluateER27D3D12GraphicsCommandListMPLRK19NVSDK_NGX_ParameterPv
__ZNK3ngx17FrameGeneratorMPL8EvaluateER27D3D12GraphicsCommandListMPLRK19NVSDK_NGX_ParameterPv:
    .long 0x6db733ed // stp d13, d12, [sp, #-0x90]!
    .long 0x6d012beb // stp d11, d10, [sp, #0x10]
    .long 0x6d0223e9 // stp d9, d8, [sp, #0x20]
    .long 0xa9036ffc // stp x28, x27, [sp, #0x30]
    add x0, x0, x1
    add x0, x0, x2
    add x0, x0, x3
    ldp x28, x27, [sp, #0x30]
    ldp d9, d8, [sp, #0x20]
    ldp d11, d10, [sp, #0x10]
    ldp d13, d12, [sp], #0x90
    ret
EOF
clang -arch arm64 -dynamiclib -mmacosx-version-min=15.0 \
  -install_name "@rpath/D3DMetal.framework" \
  -o "$tmp/reflex_stub/D3DMetal.framework" "$tmp/fake_reflex_stub.S"
codesign -fs - "$tmp/reflex_stub/D3DMetal.framework" >/dev/null 2>&1

cat > "$tmp/fake_reflex_pres1_mismatch.S" <<'EOF'
.text
.p2align 4
.globl __ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS
__ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS:
    .long 0xf81f0ff2
    .long 0xb9400028
    .long 0x51404108
    .long 0x7100b11f
    .long 0x5a9f03e0
    .long 0xf84107f2
    .long 0xd65f03c0

.p2align 4
.globl __ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS
__ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS:
    .long 0xf81f0ff2
    .long 0xb9400028
    .long 0x51404108
    .long 0x7102211f
    .long 0x540000e1
    .long 0x52800000
    .long 0x7900083f
    .long 0x3900183f
    .long 0xb900083f
    .long 0x3900303f
    .long 0x14000002
    .long 0x12800000
    .long 0xf84107f2
    .long 0xd65f03c0

.p2align 4
.globl __ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown
__ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown:
    .long 0xf81f0ff2
    .long 0x52800000
    .long 0xf84107f2
    .long 0xd65f03c0

// Non-matching Present1 prologue: must be skipped cleanly while NVAPI hooks stay active
.p2align 4
.globl __ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS
__ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS:
    mov w0, #0x1234
    ret
EOF
clang -arch arm64 -dynamiclib -mmacosx-version-min=15.0 \
  -install_name "@rpath/D3DMetal.framework" \
  -o "$tmp/reflex_pres1_mismatch/D3DMetal.framework" "$tmp/fake_reflex_pres1_mismatch.S"
codesign -fs - "$tmp/reflex_pres1_mismatch/D3DMetal.framework" >/dev/null 2>&1

cat > "$tmp/fake_reflex_nonstub.c" <<'EOF'
#include <stdint.h>
int32_t _ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS(void *d, const void *p) {
    (void)d; (void)p; return 0x55;
}
int32_t _ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS(void *d, void *p) {
    (void)d; (void)p; return 0x55;
}
int32_t _ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown(void *d) {
    (void)d; return 0x55;
}
int32_t _ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS(void *sc, uint32_t si, uint32_t fl, const void *pp) {
    (void)sc; (void)si; (void)fl; (void)pp; return 0x55;
}
EOF
clang -arch arm64 -O2 -dynamiclib -mmacosx-version-min=15.0 \
  -install_name "@rpath/D3DMetal.framework" \
  -o "$tmp/reflex_nonstub/D3DMetal.framework" "$tmp/fake_reflex_nonstub.c"
codesign -fs - "$tmp/reflex_nonstub/D3DMetal.framework" >/dev/null 2>&1

cat > "$tmp/reflex_probe.c" <<'EOF'
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct {
    uint32_t version;
    uint8_t  bLowLatencyMode;
    uint8_t  bLowLatencyBoost;
    uint8_t  pad0[2];
    uint32_t minimumIntervalUs;
    uint8_t  bUseMarkersToOptimize;
    uint8_t  rsvd[31];
} NvSetSleepModeParamsV1;

typedef struct {
    uint32_t version;
    uint8_t  bLowLatencyMode;
    uint8_t  bFsVrr;
    uint8_t  bCplVsyncOn;
    uint8_t  pad0;
    uint32_t sleepIntervalUs;
    uint8_t  rsvd0;
    uint8_t  rsvd[123];
} NvGetSleepStatusParamsV1;

typedef struct {
    uint64_t calls;
    uint32_t last_sync;
    uint32_t last_flags;
    uint64_t last_params;
    uint64_t inside_cntvct;
} PresentCtx;

typedef int32_t (*set_sleep_fn)(void *, const void *);
typedef int32_t (*get_status_fn)(void *, void *);
typedef int32_t (*sleep_fn)(void *);
typedef int32_t (*present1_fn)(void *, uint32_t, uint32_t, const void *);
typedef uint64_t (*fg_eval_fn)(uint64_t, uint64_t, uint64_t, uint64_t);
typedef int32_t (*guard_fn)(void);

static inline uint64_t read_cntvct(void) {
    uint64_t v = 0;
    __asm__ volatile("mrs %0, cntvct_el0" : "=r"(v));
    return v;
}

static inline uint64_t read_cntfrq(void) {
    uint64_t v = 0;
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(v));
    return v;
}

static int32_t call_set_with_x18(set_sleep_fn fn, void *dev, const void *params,
                                 uint64_t sentinel, uint64_t *x18_after) {
    register uint64_t r0 __asm__("x0") = (uint64_t)(uintptr_t)dev;
    register uint64_t r1 __asm__("x1") = (uint64_t)(uintptr_t)params;
    uint64_t saved = 0, got = 0;
    __asm__ volatile(
        "mov %[saved], x18\n"
        "mov x18, %[sent]\n"
        "blr %[fn]\n"
        "mov %[got], x18\n"
        "mov x18, %[saved]\n"
        : "+r"(r0), "+r"(r1), [saved] "=&r"(saved), [got] "=&r"(got)
        : [fn] "r"(fn), [sent] "r"(sentinel)
        : "x2", "x3", "x4", "x5", "x6", "x7", "x8", "x9", "x10", "x11",
          "x12", "x13", "x14", "x15", "x16", "x17", "x30", "memory", "cc"
    );
    *x18_after = got;
    return (int32_t)r0;
}

static int32_t call_get_with_x18(get_status_fn fn, void *dev, void *params,
                                 uint64_t sentinel, uint64_t *x18_after) {
    register uint64_t r0 __asm__("x0") = (uint64_t)(uintptr_t)dev;
    register uint64_t r1 __asm__("x1") = (uint64_t)(uintptr_t)params;
    uint64_t saved = 0, got = 0;
    __asm__ volatile(
        "mov %[saved], x18\n"
        "mov x18, %[sent]\n"
        "blr %[fn]\n"
        "mov %[got], x18\n"
        "mov x18, %[saved]\n"
        : "+r"(r0), "+r"(r1), [saved] "=&r"(saved), [got] "=&r"(got)
        : [fn] "r"(fn), [sent] "r"(sentinel)
        : "x2", "x3", "x4", "x5", "x6", "x7", "x8", "x9", "x10", "x11",
          "x12", "x13", "x14", "x15", "x16", "x17", "x30", "memory", "cc"
    );
    *x18_after = got;
    return (int32_t)r0;
}

static int32_t call_sleep_with_x18(sleep_fn fn, void *dev,
                                   uint64_t sentinel, uint64_t *x18_after) {
    register uint64_t r0 __asm__("x0") = (uint64_t)(uintptr_t)dev;
    uint64_t saved = 0, got = 0;
    __asm__ volatile(
        "mov %[saved], x18\n"
        "mov x18, %[sent]\n"
        "blr %[fn]\n"
        "mov %[got], x18\n"
        "mov x18, %[saved]\n"
        : "+r"(r0), [saved] "=&r"(saved), [got] "=&r"(got)
        : [fn] "r"(fn), [sent] "r"(sentinel)
        : "x1", "x2", "x3", "x4", "x5", "x6", "x7", "x8", "x9", "x10", "x11",
          "x12", "x13", "x14", "x15", "x16", "x17", "x30", "memory", "cc"
    );
    *x18_after = got;
    return (int32_t)r0;
}

static int32_t call_present1_with_x18(present1_fn fn, void *sc, uint32_t sync,
                                      uint32_t flags, const void *params,
                                      uint64_t sentinel, uint64_t *x18_after) {
    register uint64_t r0 __asm__("x0") = (uint64_t)(uintptr_t)sc;
    register uint64_t r1 __asm__("x1") = (uint64_t)sync;
    register uint64_t r2 __asm__("x2") = (uint64_t)flags;
    register uint64_t r3 __asm__("x3") = (uint64_t)(uintptr_t)params;
    uint64_t saved = 0, got = 0;
    __asm__ volatile(
        "mov %[saved], x18\n"
        "mov x18, %[sent]\n"
        "blr %[fn]\n"
        "mov %[got], x18\n"
        "mov x18, %[saved]\n"
        : "+r"(r0), "+r"(r1), "+r"(r2), "+r"(r3), [saved] "=&r"(saved), [got] "=&r"(got)
        : [fn] "r"(fn), [sent] "r"(sentinel)
        : "x4", "x5", "x6", "x7", "x8", "x9", "x10", "x11",
          "x12", "x13", "x14", "x15", "x16", "x17", "x30", "memory", "cc"
    );
    *x18_after = got;
    return (int32_t)r0;
}

static int check_get_status(get_status_fn fn_get, uint64_t sentinel, uint8_t want_ll) {
    NvGetSleepStatusParamsV1 st;
    memset(&st, 0xaa, sizeof(st));
    st.version = 0x10088U;
    uint64_t x18_got = 0;
    if (call_get_with_x18(fn_get, NULL, &st, sentinel, &x18_got) != 0 || x18_got != sentinel) {
        fprintf(stderr, "GetSleepStatus rc/x18 failed (x18=0x%llx)\n", (unsigned long long)x18_got);
        return 0;
    }
    if (st.bLowLatencyMode != want_ll || st.bFsVrr != 0 || st.bCplVsyncOn != 0 ||
        st.sleepIntervalUs != 0 || st.rsvd0 != 0) {
        fprintf(stderr, "GetSleepStatus mismatch: ll=%u (want %u) vrr=%u vsync=%u us=%u rsvd0=%u\n",
                (unsigned)st.bLowLatencyMode, (unsigned)want_ll, (unsigned)st.bFsVrr,
                (unsigned)st.bCplVsyncOn, (unsigned)st.sleepIntervalUs, (unsigned)st.rsvd0);
        return 0;
    }
    return 1;
}

typedef struct {
    set_sleep_fn fn_set;
    atomic_uint_least64_t drop_ns;
} DropArg;

static void *drop_thread(void *arg) {
    DropArg *d = (DropArg *)arg;
    struct timespec ts = { 0, 30000000L }; /* 30 ms */
    nanosleep(&ts, NULL);
    NvSetSleepModeParamsV1 p;
    memset(&p, 0, sizeof(p));
    p.version = 0x1002cU;
    p.bLowLatencyMode = 1;
    p.minimumIntervalUs = 0;
    atomic_store(&d->drop_ns, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
    (void)d->fn_set(NULL, &p);
    return NULL;
}

int main(int argc, char **argv) {
    (void)argc; (void)argv;
    const char *fw = getenv("FAKE_REFLEX_FW");
    const char *mode = getenv("REFLEX_MODE");
    if (!fw || !mode) return 10;
    void *h = dlopen(fw, RTLD_NOW);
    if (!h) { fprintf(stderr, "dlopen failed: %s\n", dlerror()); return 11; }
    set_sleep_fn fn_set = (set_sleep_fn)dlsym(h, "_ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS");
    get_status_fn fn_get = (get_status_fn)dlsym(h, "_ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS");
    sleep_fn fn_slp = (sleep_fn)dlsym(h, "_ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown");
    present1_fn fn_pres1 = (present1_fn)dlsym(h, "_ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS");
    fg_eval_fn fn_fg_mpl = (fg_eval_fn)dlsym(h, "_ZNK3ngx17FrameGeneratorMPL8EvaluateER27D3D12GraphicsCommandListMPLRK19NVSDK_NGX_ParameterPv");
    if (!fn_set || !fn_get || !fn_slp || !fn_pres1) { fprintf(stderr, "dlsym reflex/present1 failed\n"); return 12; }

    NvSetSleepModeParamsV1 p;
    memset(&p, 0, sizeof(p));
    p.version = 0x1002cU;
    NvGetSleepStatusParamsV1 st;
    memset(&st, 0xaa, sizeof(st));
    st.version = 0x10088U;
    const uint64_t sentinel = 0x1122334455667788ULL;
    uint64_t x18_got = 0;

    if (strcmp(mode, "nonstub") == 0) {
        int32_t r1 = fn_set(NULL, &p);
        int32_t r2 = fn_get(NULL, &st);
        int32_t r3 = fn_slp(NULL);
        int32_t r4 = fn_pres1(NULL, 0, 0, NULL);
        printf("NONSTUB r1=0x%x r2=0x%x r3=0x%x r4=0x%x\n",
               (unsigned)r1, (unsigned)r2, (unsigned)r3, (unsigned)r4);
        return (r1 == 0x55 && r2 == 0x55 && r3 == 0x55 && r4 == 0x55) ? 0 : 20;
    }

    if (strcmp(mode, "pres1_mismatch") == 0) {
        p.bLowLatencyMode = 1;
        p.minimumIntervalUs = 25000U;
        if (fn_set(NULL, &p) != 0) return 26;
        if (!check_get_status(fn_get, sentinel, 1)) return 27;
        uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        int32_t r4a = fn_pres1(NULL, 0, 0, NULL);
        int32_t r4b = fn_pres1(NULL, 0, 0, NULL);
        double ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;
        printf("PRES1_MISMATCH r4a=0x%x r4b=0x%x ms=%.2f\n", (unsigned)r4a, (unsigned)r4b, ms);
        return (r4a == 0x1234 && r4b == 0x1234 && ms < 10.0) ? 0 : 28;
    }

    if (strcmp(mode, "disabled") == 0) {
        p.bLowLatencyMode = 1;
        p.minimumIntervalUs = 25000U;
        if (fn_set(NULL, &p) != 0) return 21;
        if (fn_get(NULL, &st) != 0 || st.bLowLatencyMode != 0) return 25;
        PresentCtx ctx;
        memset(&ctx, 0, sizeof(ctx));
        uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (fn_slp(NULL) != 0) return 22;
        if (fn_slp(NULL) != 0) return 23;
        if (fn_pres1(&ctx, 0, 0, NULL) != 0) return 29;
        if (fn_pres1(&ctx, 0, 0, NULL) != 0) return 29;
        double ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;
        printf("DISABLED ms=%.2f get_ll=%u p1_calls=%llu\n",
               ms, (unsigned)st.bLowLatencyMode, (unsigned long long)ctx.calls);
        return (ms < 10.0 && ctx.calls == 2) ? 0 : 24;
    }

    if (strcmp(mode, "present1") == 0) {
        /* Fresh process with zero NvAPI_D3D_Sleep calls -> Present1 tail pacing active.
         * Fault in the patched D3DMetal & trampoline pages first (plain macOS processes
         * without Wine's x18 thread mode have XNU zero x18 on cold page faults). */
        guard_fn fn_guard = (guard_fn)dlsym(h, "fake_reflex_after_sleep");
        if (!fn_guard || fn_guard() != 0x42) return 69;
        if (fn_set(NULL, NULL) != -1 || fn_get(NULL, NULL) != -1 || fn_pres1(NULL, 0, 1, NULL) != 0) return 69;

        PresentCtx ctx;
        memset(&ctx, 0, sizeof(ctx));
        const void *tag = (const void *)(uintptr_t)0xdeadbeefULL;
        uint64_t frq = read_cntfrq();

        p.bLowLatencyMode = 1;
        p.minimumIntervalUs = 25000U;
        if (call_set_with_x18(fn_set, NULL, &p, sentinel, &x18_got) != 0 || x18_got != sentinel) return 70;
        /* Anchor frame */
        int32_t hr = call_present1_with_x18(fn_pres1, &ctx, 7, 0, tag, sentinel, &x18_got);
        if (hr != 0x087a0001 || x18_got != sentinel || ctx.calls != 1 ||
            ctx.last_sync != 7 || ctx.last_flags != 0 || ctx.last_params != 0xdeadbeefULL) {
            fprintf(stderr, "Present1 anchor failed: hr=0x%x x18=0x%llx calls=%llu\n",
                    (unsigned)hr, (unsigned long long)x18_got, (unsigned long long)ctx.calls);
            return 71;
        }
        /* Paced frame: original Present1 MUST execute BEFORE the 25 ms tail sleep */
        uint64_t c_before = read_cntvct();
        uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        hr = call_present1_with_x18(fn_pres1, &ctx, 7, 0, tag, sentinel, &x18_got);
        uint64_t t1 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (hr != 0x087a0001 || x18_got != sentinel || ctx.calls != 2) return 72;
        double pace_ms = (double)(t1 - t0) / 1e6;
        double before_body_ms = (ctx.inside_cntvct > c_before && frq > 0)
                                    ? ((double)(ctx.inside_cntvct - c_before) * 1000.0 / (double)frq)
                                    : 0.0;

        /* DXGI_PRESENT_TEST (flags & 1) must NOT pace */
        t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        for (int i = 0; i < 5; i++) {
            hr = call_present1_with_x18(fn_pres1, &ctx, 7, 1, tag, sentinel, &x18_got);
            if (hr != 0x087a0001 || x18_got != sentinel) return 73;
        }
        double test_flag_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

        /* Mid-sleep drop 200000 -> 0 during Present1 tail must wake in < 15 ms */
        p.bLowLatencyMode = 1;
        p.minimumIntervalUs = 200000U;
        if (fn_set(NULL, &p) != 0) return 74;
        if (call_present1_with_x18(fn_pres1, &ctx, 0, 0, NULL, sentinel, &x18_got) != 0) return 75; /* anchor */
        DropArg da;
        da.fn_set = fn_set;
        atomic_init(&da.drop_ns, 0ULL);
        pthread_t th;
        if (pthread_create(&th, NULL, drop_thread, &da) != 0) return 76;
        uint64_t sleep_start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (call_present1_with_x18(fn_pres1, &ctx, 0, 0, NULL, sentinel, &x18_got) != 0 || x18_got != sentinel) return 77;
        uint64_t wake_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        pthread_join(th, NULL);
        uint64_t drop_ns = atomic_load(&da.drop_ns);
        double wake_after_drop_ms = (wake_ns > drop_ns) ? ((double)(wake_ns - drop_ns) / 1e6) : 0.0;
        double total_drop_ms = (double)(wake_ns - sleep_start) / 1e6;

        /* Metal 4 FG 500 ms yield guard + recovery */
        double fg_yield_ms = 0.0, fg_recover_ms = 0.0;
        if (fn_fg_mpl) {
            p.bLowLatencyMode = 1;
            p.minimumIntervalUs = 50000U;
            if (fn_set(NULL, &p) != 0) return 86;
            if (fn_fg_mpl(10, 20, 30, 40) != 100ULL) return 87; /* args & return preserved */
            t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            for (int i = 0; i < 3; i++) {
                if (call_present1_with_x18(fn_pres1, &ctx, 0, 0, NULL, sentinel, &x18_got) != 0 || x18_got != sentinel) return 88;
            }
            fg_yield_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;
            /* Wait > 500 ms for FG yield window to expire -> Present1 pacing must recover */
            struct timespec wait_fg = { 0, 550000000L };
            nanosleep(&wait_fg, NULL);
            p.minimumIntervalUs = 25000U;
            if (fn_set(NULL, &p) != 0) return 89;
            if (fn_pres1(&ctx, 0, 0, NULL) != 0) return 90; /* anchor */
            t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            if (fn_pres1(&ctx, 0, 0, NULL) != 0) return 91;
            fg_recover_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;
        }

        /* Yield when NvAPI_D3D_Sleep fired within last 500 ms (zero double-sleep) */
        p.bLowLatencyMode = 1;
        p.minimumIntervalUs = 50000U;
        if (fn_set(NULL, &p) != 0) return 78;
        if (fn_slp(NULL) != 0) return 79; /* stamps g_reflex_last_sleep_ns */
        t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        for (int i = 0; i < 3; i++) {
            if (call_present1_with_x18(fn_pres1, &ctx, 0, 0, NULL, sentinel, &x18_got) != 0 || x18_got != sentinel) return 80;
        }
        double yield_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

        printf("PRESENT1 pace_ms=%.2f body_ms=%.2f test_flag_ms=%.2f wake_after_drop_ms=%.2f total_drop_ms=%.2f fg_yield_ms=%.2f fg_recover_ms=%.2f yield_ms=%.2f hr=0x087a0001 x18=ok\n",
               pace_ms, before_body_ms, test_flag_ms, wake_after_drop_ms, total_drop_ms, fg_yield_ms, fg_recover_ms, yield_ms);
        if (pace_ms < 20.0 || pace_ms > 45.0) return 81;
        if (before_body_ms >= 5.0) return 82;
        if (test_flag_ms >= 10.0) return 83;
        if (wake_after_drop_ms >= 15.0 || total_drop_ms >= 100.0) return 84;
        if (fn_fg_mpl && (fg_yield_ms >= 10.0 || fg_recover_ms < 20.0 || fg_recover_ms > 45.0)) return 92;
        if (yield_ms >= 10.0) return 85;
        return 0;
    }

    /* Full active NVAPI verification */
    guard_fn fn_guard = (guard_fn)dlsym(h, "fake_reflex_after_sleep");
    if (!fn_guard || fn_guard() != 0x42) {
        fprintf(stderr, "sentinel after NvAPI_D3D_Sleep corrupted!\n");
        return 30;
    }
    /* Fault in trampoline .text page(s) before x18 sentinel checks (plain macOS
     * processes have XNU zero x18 on cold page faults before str x18 executes). */
    if (fn_set(NULL, NULL) != -1 || fn_get(NULL, NULL) != -1 || fn_pres1(NULL, 0, 1, NULL) != 0) return 30;

    /* Version validation & NULL guard on SetSleepMode and GetSleepStatus */
    if (call_set_with_x18(fn_set, NULL, NULL, sentinel, &x18_got) != -1 || x18_got != sentinel) {
        fprintf(stderr, "NULL SetSleepMode params or x18 check failed (x18=0x%llx)\n", (unsigned long long)x18_got);
        return 31;
    }
    NvSetSleepModeParamsV1 bad = p;
    bad.version = 0x2002cU;
    if (call_set_with_x18(fn_set, NULL, &bad, sentinel, &x18_got) != -1 || x18_got != sentinel) {
        fprintf(stderr, "bad SetSleepMode version or x18 check failed\n");
        return 32;
    }
    if (call_get_with_x18(fn_get, NULL, NULL, sentinel, &x18_got) != -1 || x18_got != sentinel) {
        fprintf(stderr, "NULL GetSleepStatus params or x18 check failed\n");
        return 60;
    }
    NvGetSleepStatusParamsV1 bad_st;
    memset(&bad_st, 0, sizeof(bad_st));
    bad_st.version = 0x20088U;
    if (call_get_with_x18(fn_get, NULL, &bad_st, sentinel, &x18_got) != -1 || x18_got != sentinel) {
        fprintf(stderr, "bad GetSleepStatus version or x18 check failed\n");
        return 61;
    }

    /* Initial GetSleepStatus must report bLowLatencyMode=0 before SetSleepMode enables it */
    if (!check_get_status(fn_get, sentinel, 0)) return 62;

    /* Immediate return when minimumIntervalUs=0 or bLowLatencyMode=0 */
    p.bLowLatencyMode = 1;
    p.minimumIntervalUs = 0;
    if (call_set_with_x18(fn_set, NULL, &p, sentinel, &x18_got) != 0 || x18_got != sentinel) return 33;
    if (!check_get_status(fn_get, sentinel, 1)) return 63;
    uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (int i = 0; i < 5; i++) {
        if (call_sleep_with_x18(fn_slp, NULL, sentinel, &x18_got) != 0 || x18_got != sentinel) return 34;
    }
    double zero_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

    p.bLowLatencyMode = 0;
    p.minimumIntervalUs = 50000U;
    if (call_set_with_x18(fn_set, NULL, &p, sentinel, &x18_got) != 0 || x18_got != sentinel) return 35;
    if (!check_get_status(fn_get, sentinel, 0)) return 64;
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (int i = 0; i < 5; i++) {
        if (call_sleep_with_x18(fn_slp, NULL, sentinel, &x18_got) != 0 || x18_got != sentinel) return 36;
    }
    double ll0_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

    /* Accurate 25 ms pacing + GetSleepStatus=1 + x18 preserved across sleeping call */
    p.bLowLatencyMode = 1;
    p.minimumIntervalUs = 25000U;
    if (call_set_with_x18(fn_set, NULL, &p, sentinel, &x18_got) != 0 || x18_got != sentinel) return 37;
    if (!check_get_status(fn_get, sentinel, 1)) return 65;
    if (call_sleep_with_x18(fn_slp, NULL, sentinel, &x18_got) != 0 || x18_got != sentinel) return 38; /* anchor */
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (call_sleep_with_x18(fn_slp, NULL, sentinel, &x18_got) != 0 || x18_got != sentinel) return 39;
    double pace_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

    /* Mid-sleep drop 200000 -> 0 must wake within < 15 ms of drop */
    p.bLowLatencyMode = 1;
    p.minimumIntervalUs = 200000U;
    if (fn_set(NULL, &p) != 0) return 40;
    if (fn_slp(NULL) != 0) return 41; /* anchor fresh deadline */
    DropArg da;
    da.fn_set = fn_set;
    atomic_init(&da.drop_ns, 0ULL);
    pthread_t th;
    if (pthread_create(&th, NULL, drop_thread, &da) != 0) return 42;
    uint64_t sleep_start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (call_sleep_with_x18(fn_slp, NULL, sentinel, &x18_got) != 0 || x18_got != sentinel) return 43;
    uint64_t wake_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    pthread_join(th, NULL);
    uint64_t drop_ns = atomic_load(&da.drop_ns);
    double wake_after_drop_ms = (wake_ns > drop_ns) ? ((double)(wake_ns - drop_ns) / 1e6) : 0.0;
    double total_drop_sleep_ms = (double)(wake_ns - sleep_start) / 1e6;

    printf("ACTIVE zero_ms=%.2f ll0_ms=%.2f pace_ms=%.2f wake_after_drop_ms=%.2f total_drop_ms=%.2f get_ll=0->1->0->1 x18=ok guard=0x42\n",
           zero_ms, ll0_ms, pace_ms, wake_after_drop_ms, total_drop_sleep_ms);
    if (zero_ms >= 10.0) return 50;
    if (ll0_ms >= 10.0) return 51;
    if (pace_ms < 20.0 || pace_ms > 45.0) return 52;
    if (wake_after_drop_ms >= 15.0 || total_drop_sleep_ms >= 100.0) return 53;
    return 0;
}
EOF
clang -arch arm64 -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0 \
  -o "$tmp/reflex_probe" "$tmp/reflex_probe.c"
codesign -fs - "$tmp/reflex_probe" >/dev/null 2>&1

# Active Reflex sleep pacing (default BO6_REFLEX_SLEEP=1, ABI-independent Tier A)
out=$(FAKE_REFLEX_FW="$tmp/reflex_stub/D3DMetal.framework" REFLEX_MODE="active" \
  DYLD_INSERT_LIBRARIES="$dylib" BO6_CROSSARCH_NOP=1 BO6_CA_DEBUG=1 \
  "$tmp/reflex_probe" 'C:\bo6\sp24\sp24-cod.exe' 2>&1) || fail "Reflex sleep active test failed: $out"
echo "$out" | grep -q 'hooked D3DMetal NvAPI Reflex sleep pacing (SetSleepMode/GetSleepStatus/Sleep+Present1, BO6_REFLEX_SLEEP=1)' || fail "missing Reflex+Present1 hook log: $out"
echo "$out" | grep -q 'Reflex GetSleepStatus first hit (lowLatency=0)' || fail "missing Reflex GetSleepStatus first hit log: $out"
echo "$out" | grep -q 'Reflex GetSleepStatus lowLatency=1' || fail "missing Reflex GetSleepStatus transition log: $out"
echo "$out" | grep -q 'Reflex Sleep first hit (minIntervalUs=0)' || fail "missing Reflex Sleep first hit log: $out"
echo "$out" | grep -q 'Reflex Sleep active pacing (minIntervalUs=25000)' || fail "missing Reflex Sleep active pacing log: $out"
echo "$out" | grep -q 'Reflex SetSleepMode lowLatency=1 boost=0 minIntervalUs=25000' || fail "missing Reflex debug transition log: $out"
echo "$out" | grep -q 'ACTIVE .* get_ll=0->1->0->1 x18=ok guard=0x42' || fail "unexpected Reflex probe output: $out"

# Post-Present1 tail-paced fallback (runs original Present1 before sleep, preserves HRESULT+x18,
# skips DXGI_PRESENT_TEST, wakes <15ms on 200000->0 drop, yields to direct NvAPI_D3D_Sleep)
out=$(FAKE_REFLEX_FW="$tmp/reflex_stub/D3DMetal.framework" REFLEX_MODE="present1" \
  DYLD_INSERT_LIBRARIES="$dylib" BO6_CROSSARCH_NOP=1 BO6_CA_DEBUG=1 \
  "$tmp/reflex_probe" 'C:\bo6\sp24\sp24-cod.exe' 2>&1) || fail "Reflex Present1 tail pacing test failed: $out"
echo "$out" | grep -q 'Reflex Present1 tail pacing active (minIntervalUs=25000)' || fail "missing Present1 tail pacing debug log: $out"
echo "$out" | grep -q 'PRESENT1 .* hr=0x087a0001 x18=ok' || fail "unexpected Present1 probe output: $out"

# Present1 prologue mismatch must skip Present1 cleanly while keeping NVAPI Reflex hooks active
out=$(FAKE_REFLEX_FW="$tmp/reflex_pres1_mismatch/D3DMetal.framework" REFLEX_MODE="pres1_mismatch" \
  DYLD_INSERT_LIBRARIES="$dylib" BO6_CROSSARCH_NOP=1 \
  "$tmp/reflex_probe" 'C:\bo6\sp24\sp24-cod.exe' 2>&1) || fail "Reflex Present1 mismatch safety test failed: $out"
echo "$out" | grep -q 'hooked D3DMetal NvAPI Reflex sleep pacing (SetSleepMode/GetSleepStatus/Sleep, BO6_REFLEX_SLEEP=1)' || fail "mismatch should keep NVAPI hooks without +Present1: $out"
echo "$out" | grep -q 'PRES1_MISMATCH r4a=0x1234 r4b=0x1234' || fail "Present1 mismatch altered return value: $out"

# Non-stub D3DMetal must NOT be patched (future GPTK forward safety)
out=$(FAKE_REFLEX_FW="$tmp/reflex_nonstub/D3DMetal.framework" REFLEX_MODE="nonstub" \
  DYLD_INSERT_LIBRARIES="$dylib" BO6_CROSSARCH_NOP=1 \
  "$tmp/reflex_probe" 'C:\bo6\sp24\sp24-cod.exe' 2>&1) || fail "Reflex non-stub safety test failed: $out"
if echo "$out" | grep -q 'hooked D3DMetal NvAPI Reflex'; then
  fail "shim patched non-stub Reflex functions: $out"
fi
echo "$out" | grep -q 'NONSTUB r1=0x55 r2=0x55 r3=0x55 r4=0x55' || fail "non-stub return value altered: $out"

# Opt-out BO6_REFLEX_SLEEP=0 must leave stubs & Present1 untouched
out=$(FAKE_REFLEX_FW="$tmp/reflex_stub/D3DMetal.framework" REFLEX_MODE="disabled" \
  DYLD_INSERT_LIBRARIES="$dylib" BO6_CROSSARCH_NOP=1 BO6_REFLEX_SLEEP=0 \
  "$tmp/reflex_probe" 'C:\bo6\sp24\sp24-cod.exe' 2>&1) || fail "BO6_REFLEX_SLEEP=0 opt-out failed: $out"
if echo "$out" | grep -q 'hooked D3DMetal NvAPI Reflex'; then
  fail "BO6_REFLEX_SLEEP=0 still hooked Reflex: $out"
fi
echo "$out" | grep -q 'DISABLED ms=.* get_ll=0 p1_calls=2' || fail "unexpected disabled Reflex output: $out"

# Master kill switch BO6_CROSSARCH_NOP=0 must leave stubs & Present1 untouched
out=$(FAKE_REFLEX_FW="$tmp/reflex_stub/D3DMetal.framework" REFLEX_MODE="disabled" \
  DYLD_INSERT_LIBRARIES="$dylib" BO6_CROSSARCH_NOP=0 BO6_REFLEX_SLEEP=1 \
  "$tmp/reflex_probe" 'C:\bo6\sp24\sp24-cod.exe' 2>&1) || fail "BO6_CROSSARCH_NOP=0 Reflex opt-out failed: $out"
if echo "$out" | grep -q 'hooked D3DMetal NvAPI Reflex'; then
  fail "BO6_CROSSARCH_NOP=0 still hooked Reflex: $out"
fi

pass "D3DMetal NvAPI Reflex + Present1 tail pacing tests (exact stubs/prologue, mismatch skip, HRESULT+x18 preserved, body-before-sleep, DXGI_PRESENT_TEST skip, <15ms mid-sleep wakeup, Sleep yield, opt-outs)"

# 5g. CoreAudio eCapture guard + SIL_MIC_CAPTURE=0 force-suppress test
mkdir -p "$tmp/ca_ok"
cat > "$tmp/fake_ca_arm.S" <<'EOF'
.text
.p2align 4
.globl _fake_arm_get_ep
_fake_arm_get_ep:
    .rept 15
        nop
    .endr
    ldr w8, [x0]
    cbz w8, .Lbo6_ca_ren
    cmp w8, #1
    b.ne .Lbo6_ca_err
    mov w9, #2
    str w9, [x0, #0x18]
    str wzr, [x0, #0x14]
    mov w0, #0
    ret
.Lbo6_ca_ren:
    mov w9, #3
    str w9, [x0, #0x18]
    str wzr, [x0, #0x14]
    mov w0, #0
    ret
.Lbo6_ca_err:
    mov w9, #1
    str w9, [x0, #0x14]
    mov w0, #0
    ret
.section __DATA_CONST,__const
.p2align 3
.globl ___wine_unix_call_funcs
___wine_unix_call_funcs:
    .quad 0, 0, 0, 0, _fake_arm_get_ep, 0
EOF
clang -arch arm64 -dynamiclib -mmacosx-version-min=15.0 -install_name "@rpath/winecoreaudio.so" \
  -o "$tmp/ca_ok/winecoreaudio.so" "$tmp/fake_ca_arm.S"
codesign -fs - "$tmp/ca_ok/winecoreaudio.so" >/dev/null 2>&1

cat > "$tmp/ca_probe.c" <<'EOF'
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
clang -arch arm64 -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0 -o "$tmp/ca_probe" "$tmp/ca_probe.c"
codesign -fs - "$tmp/ca_probe" >/dev/null 2>&1

bo6_ca_check() {
  local want_cap="$1"; shift
  local out
  out=$(env "$@" FAKE_CA="$tmp/ca_ok/winecoreaudio.so" DYLD_INSERT_LIBRARIES="$dylib" BO6_CROSSARCH_NOP=1 \
    "$tmp/ca_probe" 'C:\bo6\sp24\sp24-cod.exe' 2>&1) || fail "bo6 ca check failed ($*): $out"
  echo "$out" | grep -q "CA cap_rc=0 cap_hr=0x0 cap_num=$want_cap ren_rc=0 ren_hr=0x0 ren_num=3" \
    || fail "bo6 ca expected cap=$want_cap ($*), got: $out"
}
bo6_ca_check 0
bo6_ca_check 2 BO6_MIC_CAPTURE=1
bo6_ca_check 2 BO6_MIC_CAPTURE=1 SIL_MIC_CAPTURE=1
bo6_ca_check 0 BO6_MIC_CAPTURE=1 SIL_MIC_CAPTURE=0
bo6_ca_check 0 SIL_MIC_CAPTURE=0
pass "BO6 CoreAudio eCapture guard (default off, BO6_MIC_CAPTURE=1 opt-in, SIL_MIC_CAPTURE=0 force-suppress)"

# 5h. BO6 FG focus-return pipeline drain parity (Invariant #13 — built into libbo6-crossarch-arm64.dylib)
cat > "$tmp/probe_bo6_fg_rec.c" <<'EOF'
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

__attribute__((visibility("default"))) _Atomic uint64_t sil_ds_focus_return_gen = 0;

typedef struct {
    uint32_t version;
    uint8_t  bLowLatencyMode;
    uint8_t  bLowLatencyBoost;
    uint8_t  pad0[2];
    uint32_t minimumIntervalUs;
    uint8_t  bUseMarkersToOptimize;
    uint8_t  rsvd[31];
} NvSetSleepModeParamsV1;

typedef int32_t (*fn_set_sleep)(void *, const void *);
typedef int32_t (*fn_sleep)(void *);
typedef uint64_t (*fn_fg_eval)(uint64_t, uint64_t, uint64_t, uint64_t);

static double elapsed_ms(uint64_t t0, uint64_t t1) { return (double)(t1 - t0) / 1e6; }
static void sleep_ms(uint64_t ms) {
    struct timespec ts = { (time_t)(ms / 1000ULL), (long)((ms % 1000ULL) * 1000000ULL) };
    nanosleep(&ts, NULL);
}

struct WakeDropArgs { fn_set_sleep set_fn; };
static void *wake_drop_thread(void *arg) {
    struct WakeDropArgs *a = (struct WakeDropArgs *)arg;
    sleep_ms(30);
    NvSetSleepModeParamsV1 p;
    memset(&p, 0, sizeof(p));
    p.version = 0x1002cU; p.bLowLatencyMode = 1; p.minimumIntervalUs = 4000U;
    a->set_fn((void *)0x1, &p);
    return NULL;
}

int main(void) {
    void *h = dlopen(getenv("FAKE_FW"), RTLD_NOW);
    if (!h) return 2;
    fn_set_sleep set_fn = (fn_set_sleep)dlsym(h, "_ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS");
    fn_sleep slp_fn = (fn_sleep)dlsym(h, "_ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown");
    fn_fg_eval eval_fn = (fn_fg_eval)dlsym(h, "_ZNK3ngx17FrameGeneratorMPL8EvaluateER27D3D12GraphicsCommandListMPLRK19NVSDK_NGX_ParameterPv");
    if (!set_fn || !slp_fn || !eval_fn) return 3;

    NvSetSleepModeParamsV1 p;
    memset(&p, 0, sizeof(p));
    p.version = 0x1002cU; p.bLowLatencyMode = 1; p.minimumIntervalUs = 200000U;
    set_fn((void *)0x1, &p);
    slp_fn((void *)0x1);
    struct WakeDropArgs wda = { set_fn };
    pthread_t tid;
    pthread_create(&tid, NULL, wake_drop_thread, &wda);
    uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    slp_fn((void *)0x1);
    double wake_ms = elapsed_ms(t0, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
    pthread_join(tid, NULL);

    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (eval_fn(1, 2, 3, 4) != 10) return 4;
    double startup_ms = elapsed_ms(t0, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));

    sleep_ms(400);
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    eval_fn(1, 2, 3, 4);
    double hitch_ms = elapsed_ms(t0, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));

    atomic_fetch_add(&sil_ds_focus_return_gen, 1ULL);
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    eval_fn(1, 2, 3, 4);
    double focus_ms = elapsed_ms(t0, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));

    atomic_fetch_add(&sil_ds_focus_return_gen, 1ULL);
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    eval_fn(1, 2, 3, 4);
    double cool_ms = elapsed_ms(t0, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));

    for (int i = 0; i < 5; i++) {
        sleep_ms(220);
        eval_fn(1, 2, 3, 4);
    }
    p.minimumIntervalUs = 200000U; set_fn((void *)0x1, &p);
    p.minimumIntervalUs = 4000U;   set_fn((void *)0x1, &p);
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    eval_fn(1, 2, 3, 4);
    double oof_ms = elapsed_ms(t0, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));

    printf("BO6_FG wake=%.1f startup=%.1f hitch=%.1f focus=%.1f cool=%.1f oof=%.1f\n",
           wake_ms, startup_ms, hitch_ms, focus_ms, cool_ms, oof_ms);
    return 0;
}
EOF
clang -arch arm64 -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0 \
  -Wl,-export_dynamic -o "$tmp/probe_bo6_fg_rec" "$tmp/probe_bo6_fg_rec.c"
codesign -fs - "$tmp/probe_bo6_fg_rec" >/dev/null 2>&1

bo6_fg_out=$(FAKE_FW="$tmp/reflex_stub/D3DMetal.framework" DYLD_INSERT_LIBRARIES="$dylib" \
  BO6_CROSSARCH_NOP=1 SIL_DX12_REFLEX_DEBUG=1 "$tmp/probe_bo6_fg_rec" 'C:\bo6\sp24\sp24-cod.exe' 2>"$tmp/bo6_fg.err")
echo "$bo6_fg_out" | awk '
  /^BO6_FG / {
    for (i=2; i<=NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] + 0 }
    if (v["wake"] >= 90 || v["startup"] >= 25 || v["hitch"] >= 25 || v["cool"] >= 25) exit 1
    if (v["focus"] < 80 || v["focus"] > 250 || v["oof"] < 80 || v["oof"] > 250) exit 1
    ok = 1
  }
  END { exit !ok }
' || fail "BO6 FG focus-return recovery bounds failed: $bo6_fg_out (err=$(cat "$tmp/bo6_fg.err"))"
grep -Fq 'FG focus-return pipeline drain (focus-gen,' "$tmp/bo6_fg.err" || fail "missing BO6 focus-gen debug telemetry"
grep -Fq 'FG focus-return pipeline drain (oof-cap-drop,' "$tmp/bo6_fg.err" || fail "missing BO6 oof-cap-drop debug telemetry"

bo6_fg_off=$(FAKE_FW="$tmp/reflex_stub/D3DMetal.framework" DYLD_INSERT_LIBRARIES="$dylib" \
  BO6_CROSSARCH_NOP=1 SIL_DX12_FG_FOCUS_RECOVERY=0 "$tmp/probe_bo6_fg_rec" 'C:\bo6\sp24\sp24-cod.exe' 2>/dev/null)
echo "$bo6_fg_off" | awk '
  /^BO6_FG / {
    for (i=2; i<=NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] + 0 }
    if (v["focus"] >= 25 || v["oof"] >= 25) exit 1
    ok = 1
  }
  END { exit !ok }
' || fail "BO6 SIL_DX12_FG_FOCUS_RECOVERY=0 did not disable drain: $bo6_fg_off"
pass "BO6 FG focus-return pipeline drain parity (200000->4000 wake, 400ms hitch non-trigger, focus-gen/oof-cap-drop ~100ms drain, 1s cooldown, SIL_DX12_FG_FOCUS_RECOVERY=0 & debug telemetry)"

# 6. ABI hash script verification (synthetic negative + real host positive read-only)
digest_sh="$kit/tools/digest.sh"
if [ ! -f "$digest_sh" ]; then
  digest_sh="$root/kit/tools/digest.sh"
fi
[ -f "$digest_sh" ] || fail "cannot find digest.sh"
. "$digest_sh"
. "$abi_sh"

abi_fn=$(grep -Eo 'sil_bo6_crossarch_abi' "$abi_sh" | head -n 1 || true)
[ -n "$abi_fn" ] || fail "expected sil_bo6_crossarch_abi function in $abi_sh"

# 6a. Empty engine dir -> empty ABI (safe no-op)
empty_eng="$tmp/empty-engine"
mkdir -p "$empty_eng"
got=$("$abi_fn" "$empty_eng")
[ -z "$got" ] || fail "empty engine should return empty ABI, got: $got"

# 6b. Tampered engine dir -> empty ABI
fake_eng="$tmp/fake-engine"
mkdir -p "$fake_eng/lib/wine/aarch64-unix" \
         "$fake_eng/lib/wine/aarch64-windows" \
         "$fake_eng/lib/external/CrossArchitecture.framework"
printf 'x' > "$fake_eng/lib/wine/aarch64-windows/ntdll.dll"
printf 'x' > "$fake_eng/lib/wine/aarch64-windows/libcrossarchitecture.dll"
printf 'x' > "$fake_eng/lib/wine/aarch64-unix/libcrossarchitecture.so"
printf 'x' > "$fake_eng/lib/external/CrossArchitecture.framework/CrossArchitecture"
got=$("$abi_fn" "$fake_eng")
[ -z "$got" ] || fail "tampered engine should return empty ABI, got: $got"

# 6c. Read-only check against real host staged CrossArch engine (or cache/gptk4)
host_base="$HOME/Library/Application Support/Siliconium/cache"
host_eng=""
for cand in "$host_base/mw4-crossarch-engine" "$host_base/bo7-crossarch-engine" "$host_base/coldwar-crossarch-engine"; do
  if [ -d "$cand" ]; then
    host_eng="$cand"
    break
  fi
done
if [ -n "$host_eng" ]; then
  got=$("$abi_fn" "$host_eng")
  [ "$got" = "gptk4b4" ] || fail "real host engine $host_eng returned ABI='${got}', expected 'gptk4b4'"
  pass "bo6-crossarch-abi.sh matched real host engine ($host_eng -> gptk4b4)"

  # 6d. Single-file tamper check: symlinking 3 real files + 1 dummy must fail each of the 4 checks
  for idx in 1 2 3 4; do
    teng="$tmp/tamper-$idx"
    mkdir -p "$teng/lib/wine/aarch64-unix" \
             "$teng/lib/wine/aarch64-windows" \
             "$teng/lib/external/CrossArchitecture.framework"
    ln -s "$host_eng/lib/wine/aarch64-windows/ntdll.dll" "$teng/lib/wine/aarch64-windows/ntdll.dll"
    ln -s "$host_eng/lib/wine/aarch64-windows/libcrossarchitecture.dll" "$teng/lib/wine/aarch64-windows/libcrossarchitecture.dll"
    ln -s "$host_eng/lib/wine/aarch64-unix/libcrossarchitecture.so" "$teng/lib/wine/aarch64-unix/libcrossarchitecture.so"
    ln -s "$host_eng/lib/external/CrossArchitecture.framework/CrossArchitecture" "$teng/lib/external/CrossArchitecture.framework/CrossArchitecture"
    case "$idx" in
      1) rm -f "$teng/lib/wine/aarch64-windows/ntdll.dll"; printf 'bad' > "$teng/lib/wine/aarch64-windows/ntdll.dll" ;;
      2) rm -f "$teng/lib/wine/aarch64-windows/libcrossarchitecture.dll"; printf 'bad' > "$teng/lib/wine/aarch64-windows/libcrossarchitecture.dll" ;;
      3) rm -f "$teng/lib/wine/aarch64-unix/libcrossarchitecture.so"; printf 'bad' > "$teng/lib/wine/aarch64-unix/libcrossarchitecture.so" ;;
      4) rm -f "$teng/lib/external/CrossArchitecture.framework/CrossArchitecture"; printf 'bad' > "$teng/lib/external/CrossArchitecture.framework/CrossArchitecture" ;;
    esac
    got=$("$abi_fn" "$teng")
    [ -z "$got" ] || fail "tampering file #$idx still returned ABI='$got'"
  done
  pass "bo6-crossarch-abi.sh rejects every single-file mismatch across all 4 ABI binaries"
else
  echo "SKIP: no staged host crossarch engine found under $host_base"
fi

echo "ALL BO6 SHIM VERIFICATION CHECKS PASSED"
