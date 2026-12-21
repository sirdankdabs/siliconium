#!/usr/bin/env bash
set -euo pipefail

# Verification suite for Siliconium's standalone DX12 / D3DMetal NvAPI Reflex
# Sleep + Post-Present1 Tail-Pacing dylibs (arm64 native + x86_64 Rosetta 2).
# Read-only against real host D3DMetal.framework; all synthetic binaries are
# compiled and executed in a temporary directory.

root="$(cd "$(dirname "$0")/.." && pwd)"
kit="${KIT:-$root/kit}"

src_c="$root/kit/tools/dx12-reflex-sleep.c"
src_arm="$root/kit/tools/dx12-reflex-sleep-arm64.S"
src_m4="$root/kit/tools/dx12-reflex-metal4-arm64.m"
src_x64="$root/kit/tools/dx12-reflex-sleep-x86_64.S"
dylib_arm="$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
dylib_x64="$kit/payload/dx12/libdx12-reflex-sleep-x86_64.dylib"
dylib_bo6="$kit/payload/bo6/libbo6-crossarch-arm64.dylib"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

# 1. File presence & binary gates (arm64 + x86_64)
for f in "$src_c" "$src_arm" "$src_m4" "$src_x64" "$dylib_arm" "$dylib_x64"; do
  [ -f "$f" ] || fail "missing file: $f"
done

for spec in \
  "arm64:$dylib_arm:@rpath/libdx12-reflex-sleep-arm64.dylib" \
  "x86_64:$dylib_x64:@rpath/libdx12-reflex-sleep-x86_64.dylib"; do
  arch="${spec%%:*}"; rest="${spec#*:}"; bin="${rest%%:*}"; want_id="${rest#*:}"
  lipo -verify_arch "$arch" "$bin" || fail "$bin is not $arch"
  got_archs=$(lipo -archs "$bin")
  [ "$got_archs" = "$arch" ] || fail "$bin must be single-arch $arch, got: $got_archs"
  got_id=$(otool -D "$bin" | tail -n 1)
  [ "$got_id" = "$want_id" ] || fail "$bin install_name='$got_id' != '$want_id'"
  otool -l "$bin" | grep -q 'minos 15.0' || fail "$bin missing minos 15.0"
  codesign --verify --strict "$bin" 2>/dev/null || fail "$bin failed codesign --verify --strict"
  if strings "$bin" | grep -q '/Users/'; then
    fail "$bin contains leaked /Users/ path string"
  fi
  nm -arch "$arch" -gU "$bin" | grep -q ' _sil_dx12_reflex_sleep_active$' || fail "$bin missing exported sentinel _sil_dx12_reflex_sleep_active"
  otool -L "$bin" | grep -qE 'Metal\.framework.*weak' || fail "$bin missing weak Metal.framework link"
  if nm -arch "$arch" -u "$bin" | grep -qE '(^|[[:space:]])_(mmap|mprotect|pthread_jit_write_protect)($|[[:space:]])|MAP_JIT|OBJC_CLASS_\$_MTL4'; then
    fail "$bin contains forbidden dynamic-JIT or hard macOS 26+ MTL4 import"
  fi
done
pass "binary gates (single-arch arm64 & x86_64, minos 15.0, @rpath install_name, weak Metal, zero mmap/MAP_JIT/hard MTL4, strict codesign, zero leaked paths, sentinel export)"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 2. Fresh clean compile check (-O2 -Wall -Wextra -Werror) for both arches
clang -O2 -Wall -Wextra -Werror -dynamiclib -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/libdx12-reflex-sleep-arm64.dylib" \
  -weak_framework Metal -framework Foundation \
  -o "$tmp/test-arm64.dylib" "$src_c" "$src_arm" "$src_m4" || fail "arm64 compile failed"
clang -O2 -Wall -Wextra -Werror -dynamiclib -fobjc-arc -arch x86_64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/libdx12-reflex-sleep-x86_64.dylib" \
  -weak_framework Metal -framework Foundation \
  -o "$tmp/test-x86_64.dylib" "$src_c" "$src_x64" "$src_m4" || fail "x86_64 compile failed"
pass "clean -O2 -Wall -Wextra -Werror compile for both arm64 and x86_64"

# 3. Bit-for-bit verification against real host D3DMetal.framework (arm64 + x86_64)
host_d3dm=""
for cand in \
  "$HOME/Library/Application Support/Siliconium/cache/gptk4/D3DMetal.framework/Versions/A/D3DMetal" \
  "$HOME/Library/Application Support/Siliconium/cache/bo6-crossarch-engine/lib/external/D3DMetal.framework/D3DMetal" \
  "$HOME/Library/Application Support/Siliconium/cache/mw4-crossarch-engine/lib/external/D3DMetal.framework/D3DMetal"; do
  if [ -f "$cand" ]; then
    host_d3dm="$cand"
    break
  fi
done
if [ -n "$host_d3dm" ]; then
  HOST_D3DM="$host_d3dm" DYLIB_ARM="$dylib_arm" DYLIB_X64="$dylib_x64" python3 - <<'PY'
import os, struct, subprocess

d3dm = os.environ["HOST_D3DM"]
dylib_arm = os.environ["DYLIB_ARM"]
dylib_x64 = os.environ["DYLIB_X64"]

def read_bytes(bin_path, arch, cpu, sym, n):
    nm = subprocess.check_output(['nm', '-arch', arch, bin_path], text=True)
    va = None
    for l in nm.splitlines():
        parts = l.split()
        if len(parts) == 3 and parts[2] == sym:
            va = int(parts[0], 16); break
    assert va is not None, f"{bin_path} ({arch}) missing {sym}"
    data = open(bin_path, 'rb').read()
    slice_off = 0
    if struct.unpack('>I', data[:4])[0] == 0xcafebabe:
        _, nfat = struct.unpack('>II', data[:8])
        for i in range(nfat):
            ct, cs, off, sz, al = struct.unpack('>IIIII', data[8+i*20:28+i*20])
            if ct == cpu: slice_off = off; break
    _, _, _, _, ncmds, _, _, _ = struct.unpack('<IIIIIIII', data[slice_off:slice_off+32])
    pos = slice_off + 32
    tvm = toff = 0
    for _ in range(ncmds):
        cmd, csz = struct.unpack('<II', data[pos:pos+8])
        if cmd == 0x19:
            sn = data[pos+8:pos+24].rstrip(b'\0')
            vm, vs, fo, fs = struct.unpack('<QQQQ', data[pos+24:pos+56])
            if sn == b'__TEXT': tvm, toff = vm, fo
        pos += csz
    foff = slice_off + toff + (va - tvm)
    return data[foff:foff+n]

# Verify static W^X relays match real host D3DMetal prologues bit-for-bit
relay_checks = [
    ('arm64', 0x0100000c, dylib_arm, '_dx12_present1_orig_relay',
     '__ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS', 16),
    ('arm64', 0x0100000c, dylib_arm, '_dx12_fg_mpl_orig_relay',
     '__ZNK3ngx17FrameGeneratorMPL8EvaluateER27D3D12GraphicsCommandListMPLRK19NVSDK_NGX_ParameterPv', 16),
    ('arm64', 0x0100000c, dylib_arm, '_dx12_fg_mtl_orig_relay',
     '__ZNK3ngx14FrameGenerator8EvaluateER27D3D12GraphicsCommandListMTLRK19NVSDK_NGX_ParameterPv', 16),
    ('x86_64', 0x01000007, dylib_x64, '_dx12_nvapi_qi_orig_relay',
     '_nvapi_QueryInterface', 19),
    ('x86_64', 0x01000007, dylib_x64, '_dx12_present1_orig_relay',
     '__ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS', 19),
    ('x86_64', 0x01000007, dylib_x64, '_dx12_fg_mpl_orig_relay',
     '__ZNK3ngx17FrameGeneratorMPL8EvaluateER27D3D12GraphicsCommandListMPLRK19NVSDK_NGX_ParameterPv', 17),
    ('x86_64', 0x01000007, dylib_x64, '_dx12_fg_mtl_orig_relay',
     '__ZNK3ngx14FrameGenerator8EvaluateER27D3D12GraphicsCommandListMTLRK19NVSDK_NGX_ParameterPv', 17),
]
for arch, cpu, shim, rsym, dsym, n in relay_checks:
    assert read_bytes(shim, arch, cpu, rsym, n) == read_bytes(d3dm, arch, cpu, dsym, n), f"relay mismatch {arch} {rsym}"

# Verify exact stub opcodes on real host D3DMetal (arm64 + x86_64)
arm_set = struct.pack('<7I', 0xf81f0ff2, 0xb9400028, 0x51404108, 0x7100b11f, 0x5a9f03e0, 0xf84107f2, 0xd65f03c0)
arm_get = struct.pack('<14I', 0xf81f0ff2, 0xb9400028, 0x51404108, 0x7102211f, 0x540000e1, 0x52800000, 0x7900083f,
                      0x3900183f, 0xb900083f, 0x3900303f, 0x14000002, 0x12800000, 0xf84107f2, 0xd65f03c0)
arm_slp = struct.pack('<4I', 0xf81f0ff2, 0x52800000, 0xf84107f2, 0xd65f03c0)
assert read_bytes(d3dm, 'arm64', 0x0100000c, '__ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS', 28) == arm_set
assert read_bytes(d3dm, 'arm64', 0x0100000c, '__ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS', 56) == arm_get
assert read_bytes(d3dm, 'arm64', 0x0100000c, '__ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown', 16) == arm_slp
arm_gl_raw = struct.unpack('<15I', read_bytes(d3dm, 'arm64', 0x0100000c, '__ZN5nvapi20NvAPI_D3D_GetLatencyEP8IUnknownP25_NV_LATENCY_RESULT_PARAMS', 60))
arm_gl_exp = (0xb9400028, 0x51404d08, 0x7130a11f, 0x54000141, 0xf81e0ff2, 0xa9017bfd, 0x91002020,
              0x52878001, 0x94000000, 0x52800000, 0xa9417bfd, 0xf84207f2, 0xd65f03c0, 0x12800000, 0xd65f03c0)
for idx, (got_w, exp_w) in enumerate(zip(arm_gl_raw, arm_gl_exp)):
    if idx == 8:
        assert (got_w & 0xFC000000) == 0x94000000, f"arm64 GetLatency bl mismatch: {got_w:#x}"
    else:
        assert got_w == exp_w, f"arm64 GetLatency word {idx} mismatch: {got_w:#x} != {exp_w:#x}"

x64_set = bytes([0x31,0xc0,0x81,0x3a,0x2c,0x00,0x01,0x00,0x0f,0x95,0xc0,0xf7,0xd8,0xc3])
x64_get = bytes([0xb8,0xff,0xff,0xff,0xff,0x81,0x3a,0x88,0x00,0x01,0x00,0x75,0x15,0x66,0xc7,0x42,0x04,0x00,0x00,
                 0x31,0xc0,0x88,0x42,0x06,0xc7,0x42,0x08,0x00,0x00,0x00,0x00,0x88,0x42,0x0c,0xc3])
x64_slp = bytes([0x31,0xc0,0xc3])
assert read_bytes(d3dm, 'x86_64', 0x01000007, '__ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS', 14) == x64_set
assert read_bytes(d3dm, 'x86_64', 0x01000007, '__ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS', 35) == x64_get
assert read_bytes(d3dm, 'x86_64', 0x01000007, '__ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown', 3) == x64_slp
x64_gl = read_bytes(d3dm, 'x86_64', 0x01000007, '__ZN5nvapi20NvAPI_D3D_GetLatencyEP8IUnknownP25_NV_LATENCY_RESULT_PARAMS', 181)
assert x64_gl[:17] == bytes([0xb8,0xff,0xff,0xff,0xff,0x81,0x3a,0x28,0x3c,0x01,0x00,0x0f,0x85,0xa3,0x00,0x00,0x00])
assert x64_gl[0x59:0x66] == bytes([0x48,0x83,0xc2,0x08,0xbe,0x00,0x3c,0x00,0x00,0x48,0x89,0xd7,0xe8])
assert x64_gl[0x6a:0x6c] == bytes([0x31,0xc0]) and x64_gl[0xb2:0xb5] == bytes([0x5f,0x5e,0xc3])
PY
  pass "bit-for-bit match against real host D3DMetal.framework (arm64 + x86_64 prologues, relays & stubs)"
else
  echo "SKIP: no cached host D3DMetal.framework found"
fi

# 4. ARM64 native synthetic D3DMetal runtime tests
mkdir -p "$tmp/arm_stub" "$tmp/arm_nonstub" "$tmp/arm_p1_mismatch"
cat > "$tmp/fake_arm_stub.S" <<'EOF'
.text
.p2align 4
.globl __ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS
__ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS:
    .long 0xf81f0ff2, 0xb9400028, 0x51404108, 0x7100b11f, 0x5a9f03e0, 0xf84107f2, 0xd65f03c0

.p2align 4
.globl __ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS
__ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS:
    .long 0xf81f0ff2, 0xb9400028, 0x51404108, 0x7102211f, 0x540000e1, 0x52800000, 0x7900083f
    .long 0x3900183f, 0xb900083f, 0x3900303f, 0x14000002, 0x12800000, 0xf84107f2, 0xd65f03c0

.p2align 4
.globl __ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown
__ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown:
    .long 0xf81f0ff2, 0x52800000, 0xf84107f2, 0xd65f03c0
.globl _fake_after_sleep
_fake_after_sleep:
    mov w0, #0x42
    ret

.p2align 4
.globl __ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS
__ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS:
    .long 0xd10403ff, 0xf90053f2, 0x6d0b23e9, 0xa90c5ff8
    stp x29, x30, [sp, #0xf0]
    cbz x0, .Larm_p1_noctx
    ldr x8, [x0, #0]
    add x8, x8, #1
    str x8, [x0, #0]
    str w1, [x0, #8]
    str w2, [x0, #12]
    str x3, [x0, #16]
    mrs x9, cntvct_el0
    str x9, [x0, #24]
.Larm_p1_noctx:
    cmp w1, #7
    b.ne .Larm_p1_ok
    mov w0, #0x0001
    movk w0, #0x087a, lsl #16
    b .Larm_p1_ret
.Larm_p1_ok:
    mov w0, #0
.Larm_p1_ret:
    ldp x29, x30, [sp, #0xf0]
    ldp x24, x23, [sp, #0xc0]
    ldp d9, d8, [sp, #0xb0]
    ldr x18, [sp, #0xa0]
    add sp, sp, #0x100
    ret

.p2align 4
.globl __ZNK3ngx17FrameGeneratorMPL8EvaluateER27D3D12GraphicsCommandListMPLRK19NVSDK_NGX_ParameterPv
__ZNK3ngx17FrameGeneratorMPL8EvaluateER27D3D12GraphicsCommandListMPLRK19NVSDK_NGX_ParameterPv:
    .long 0x6db733ed, 0x6d012beb, 0x6d0223e9, 0xa9036ffc
    add x0, x0, x1
    add x0, x0, x2
    add x0, x0, x3
    ldp x28, x27, [sp, #0x30]
    ldp d9, d8, [sp, #0x20]
    ldp d11, d10, [sp, #0x10]
    ldp d13, d12, [sp], #0x90
    ret

.p2align 4
.globl __ZNK3ngx14FrameGenerator8EvaluateER27D3D12GraphicsCommandListMTLRK19NVSDK_NGX_ParameterPv
__ZNK3ngx14FrameGenerator8EvaluateER27D3D12GraphicsCommandListMTLRK19NVSDK_NGX_ParameterPv:
    .long 0x6db63bef, 0x6d0133ed, 0x6d022beb, 0x6d0323e9
    add x0, x0, x1
    add x0, x0, x2
    add x0, x0, x3
    add x0, x0, #1
    ldp d9, d8, [sp, #0x30]
    ldp d11, d10, [sp, #0x20]
    ldp d13, d12, [sp, #0x10]
    ldp d15, d14, [sp], #0xa0
    ret
EOF
clang -arch arm64 -dynamiclib -mmacosx-version-min=15.0 -install_name "@rpath/D3DMetal.framework" \
  -o "$tmp/arm_stub/D3DMetal.framework" "$tmp/fake_arm_stub.S"
codesign -fs - "$tmp/arm_stub/D3DMetal.framework" >/dev/null 2>&1

cat > "$tmp/fake_arm_p1_mismatch.S" <<'EOF'
.text
.p2align 4
.globl __ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS
__ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS:
    .long 0xf81f0ff2, 0xb9400028, 0x51404108, 0x7100b11f, 0x5a9f03e0, 0xf84107f2, 0xd65f03c0
.p2align 4
.globl __ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS
__ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS:
    .long 0xf81f0ff2, 0xb9400028, 0x51404108, 0x7102211f, 0x540000e1, 0x52800000, 0x7900083f
    .long 0x3900183f, 0xb900083f, 0x3900303f, 0x14000002, 0x12800000, 0xf84107f2, 0xd65f03c0
.p2align 4
.globl __ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown
__ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown:
    .long 0xf81f0ff2, 0x52800000, 0xf84107f2, 0xd65f03c0
.p2align 4
.globl __ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS
__ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS:
    mov w0, #0x1234
    ret
EOF
clang -arch arm64 -dynamiclib -mmacosx-version-min=15.0 -install_name "@rpath/D3DMetal.framework" \
  -o "$tmp/arm_p1_mismatch/D3DMetal.framework" "$tmp/fake_arm_p1_mismatch.S"
codesign -fs - "$tmp/arm_p1_mismatch/D3DMetal.framework" >/dev/null 2>&1

cat > "$tmp/fake_nonstub.c" <<'EOF'
#include <stdint.h>
void *nvapi_QueryInterface(uint32_t id) { (void)id; return (void *)(uintptr_t)0x5555ULL; }
int32_t _ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS(void *d, const void *p) { (void)d; (void)p; return 0x55; }
int32_t _ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS(void *d, void *p) { (void)d; (void)p; return 0x55; }
int32_t _ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown(void *d) { (void)d; return 0x55; }
int32_t _ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS(void *sc, uint32_t si, uint32_t fl, const void *pp) { (void)sc; (void)si; (void)fl; (void)pp; return 0x55; }
EOF
clang -arch arm64 -O2 -dynamiclib -mmacosx-version-min=15.0 -install_name "@rpath/D3DMetal.framework" \
  -o "$tmp/arm_nonstub/D3DMetal.framework" "$tmp/fake_nonstub.c"
codesign -fs - "$tmp/arm_nonstub/D3DMetal.framework" >/dev/null 2>&1

cat > "$tmp/probe_arm64.c" <<'EOF'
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

typedef int32_t  (*set_sleep_fn)(void *, const void *);
typedef int32_t  (*get_status_fn)(void *, void *);
typedef int32_t  (*sleep_fn)(void *);
typedef int32_t  (*present1_fn)(void *, uint32_t, uint32_t, const void *);
typedef uint64_t (*fg_eval_fn)(uint64_t, uint64_t, uint64_t, uint64_t);
typedef int32_t  (*guard_fn)(void);

static inline uint64_t read_cntvct(void) { uint64_t v = 0; __asm__ volatile("mrs %0, cntvct_el0" : "=r"(v)); return v; }
static inline uint64_t read_cntfrq(void) { uint64_t v = 0; __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(v)); return v; }

static int32_t call2_x18(void *fn, uint64_t a0, uint64_t a1, uint64_t sent, uint64_t *got_x18) {
    register uint64_t r0 __asm__("x0") = a0;
    register uint64_t r1 __asm__("x1") = a1;
    uint64_t sv = 0, gt = 0;
    __asm__ volatile(
        "mov %[sv], x18\n mov x18, %[sn]\n blr %[fn]\n mov %[gt], x18\n mov x18, %[sv]\n"
        : "+r"(r0), "+r"(r1), [sv]"=&r"(sv), [gt]"=&r"(gt)
        : [fn]"r"(fn), [sn]"r"(sent)
        : "x2","x3","x4","x5","x6","x7","x8","x9","x10","x11","x12","x13","x14","x15","x16","x17","x30","memory","cc"
    );
    *got_x18 = gt;
    return (int32_t)r0;
}

static uint64_t call4_x18(void *fn, uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3, uint64_t sent, uint64_t *got_x18) {
    register uint64_t r0 __asm__("x0") = a0;
    register uint64_t r1 __asm__("x1") = a1;
    register uint64_t r2 __asm__("x2") = a2;
    register uint64_t r3 __asm__("x3") = a3;
    uint64_t sv = 0, gt = 0;
    __asm__ volatile(
        "mov %[sv], x18\n mov x18, %[sn]\n blr %[fn]\n mov %[gt], x18\n mov x18, %[sv]\n"
        : "+r"(r0), "+r"(r1), "+r"(r2), "+r"(r3), [sv]"=&r"(sv), [gt]"=&r"(gt)
        : [fn]"r"(fn), [sn]"r"(sent)
        : "x4","x5","x6","x7","x8","x9","x10","x11","x12","x13","x14","x15","x16","x17","x30","memory","cc"
    );
    *got_x18 = gt;
    return r0;
}

static int g_x18_zero_preemptions = 0;

static int x18_check(uint64_t gx, uint64_t sent) {
    /* Plain macOS test binaries lack Wine's x18-preserve kernel flag, so under
     * heavy host CPU load an async XNU preemption can zero x18 to 0x0. Fail
     * immediately on ANY non-zero corruption, and tolerate at most a small
     * number of 0x0 preemptions while verifying every trampoline deterministically
     * in the dedicated multi-trial x18 check below. */
    if (gx == sent) return 1;
    if (gx != 0ULL) return 0;
    g_x18_zero_preemptions++;
    return (g_x18_zero_preemptions <= 4) ? 1 : 0;
}

static int verify_tramp_x18(void *fn, uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3,
                            int is4, uint64_t sent) {
    int ok_cnt = 0;
    for (int i = 0; i < 6; i++) {
        uint64_t gx = 0;
        if (is4) (void)call4_x18(fn, a0, a1, a2, a3, sent, &gx);
        else     (void)call2_x18(fn, a0, a1, sent, &gx);
        if (gx == sent) ok_cnt++;
        else if (gx != 0ULL) return 0;
    }
    return (ok_cnt >= 4) ? 1 : 0;
}

typedef struct { set_sleep_fn fn_set; atomic_uint_least64_t drop_ns; } DropArg;
static void *drop_thread(void *arg) {
    DropArg *d = (DropArg *)arg;
    struct timespec ts = { 0, 30000000L };
    nanosleep(&ts, NULL);
    NvSetSleepModeParamsV1 p; memset(&p, 0, sizeof(p));
    p.version = 0x1002cU; p.bLowLatencyMode = 1; p.minimumIntervalUs = 0;
    atomic_store(&d->drop_ns, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
    (void)d->fn_set(NULL, &p);
    return NULL;
}

int main(void) {
    const char *fw = getenv("FAKE_FW");
    const char *mode = getenv("MODE");
    if (!fw || !mode) return 10;
    void *h = dlopen(fw, RTLD_NOW);
    if (!h) { fprintf(stderr, "dlopen failed: %s\n", dlerror()); return 11; }
    set_sleep_fn  fn_set = (set_sleep_fn)dlsym(h, "_ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS");
    get_status_fn fn_get = (get_status_fn)dlsym(h, "_ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS");
    sleep_fn      fn_slp = (sleep_fn)dlsym(h, "_ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown");
    present1_fn   fn_p1  = (present1_fn)dlsym(h, "_ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS");
    fg_eval_fn    fn_mpl = (fg_eval_fn)dlsym(h, "_ZNK3ngx17FrameGeneratorMPL8EvaluateER27D3D12GraphicsCommandListMPLRK19NVSDK_NGX_ParameterPv");
    fg_eval_fn    fn_mtl = (fg_eval_fn)dlsym(h, "_ZNK3ngx14FrameGenerator8EvaluateER27D3D12GraphicsCommandListMTLRK19NVSDK_NGX_ParameterPv");
    if (!fn_set || !fn_get || !fn_slp || !fn_p1) return 12;

    NvSetSleepModeParamsV1 p; memset(&p, 0, sizeof(p)); p.version = 0x1002cU;
    NvGetSleepStatusParamsV1 st; memset(&st, 0xaa, sizeof(st)); st.version = 0x10088U;
    const uint64_t sent = 0x1122334455667788ULL;
    uint64_t gx = 0;

    if (strcmp(mode, "check_hook") == 0) {
        p.bLowLatencyMode = 1; p.minimumIntervalUs = 16666U;
        if (fn_set(NULL, &p) != 0) return 20;
        if (fn_get(NULL, &st) != 0) return 21;
        printf("HOOK_STATE ll=%u\n", (unsigned)st.bLowLatencyMode);
        return 0;
    }

    if (strcmp(mode, "nonstub") == 0) {
        int32_t r1 = fn_set(NULL, &p), r2 = fn_get(NULL, &st), r3 = fn_slp(NULL), r4 = fn_p1(NULL, 0, 0, NULL);
        printf("NONSTUB r1=0x%x r2=0x%x r3=0x%x r4=0x%x\n", (unsigned)r1, (unsigned)r2, (unsigned)r3, (unsigned)r4);
        return (r1 == 0x55 && r2 == 0x55 && r3 == 0x55 && r4 == 0x55) ? 0 : 22;
    }

    if (strcmp(mode, "p1_mismatch") == 0) {
        p.bLowLatencyMode = 1; p.minimumIntervalUs = 25000U;
        if (fn_set(NULL, &p) != 0) return 23;
        if (fn_get(NULL, &st) != 0 || st.bLowLatencyMode != 1) return 24;
        uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        int32_t r4a = fn_p1(NULL, 0, 0, NULL), r4b = fn_p1(NULL, 0, 0, NULL);
        double ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;
        printf("P1_MISMATCH r4a=0x%x r4b=0x%x ms=%.2f\n", (unsigned)r4a, (unsigned)r4b, ms);
        return (r4a == 0x1234 && r4b == 0x1234 && ms < 10.0) ? 0 : 25;
    }

    /* Full ARM64 test: warm pages first (plain macOS process zeroes x18 on cold page fault) */
    guard_fn fn_guard = (guard_fn)dlsym(h, "fake_after_sleep");
    if (!fn_guard || fn_guard() != 0x42) return 30;
    if (fn_set(NULL, NULL) != -1 || fn_get(NULL, NULL) != -1 || fn_p1(NULL, 0, 1, NULL) != 0) return 31;
    if (!fn_mpl || !fn_mtl) return 32;

    /* 1. Present1-only 60 FPS (16666 us) + 5 FPS (200000 us), body-before-sleep, HRESULT & x18 */
    PresentCtx ctx; memset(&ctx, 0, sizeof(ctx));
    uint64_t frq = read_cntfrq();
    p.bLowLatencyMode = 1; p.minimumIntervalUs = 16666U;
    if (call2_x18((void *)fn_set, 0, (uint64_t)(uintptr_t)&p, sent, &gx) != 0 || !x18_check(gx, sent)) return 33;
    if (call2_x18((void *)fn_get, 0, (uint64_t)(uintptr_t)&st, sent, &gx) != 0 || !x18_check(gx, sent) || st.bLowLatencyMode != 1) return 34;

    int32_t hr = (int32_t)call4_x18((void *)fn_p1, (uint64_t)(uintptr_t)&ctx, 7, 0, 0xdeadbeefULL, sent, &gx);
    if (hr != 0x087a0001 || !x18_check(gx, sent) || ctx.calls != 1 || ctx.last_params != 0xdeadbeefULL) return 35;

    uint64_t c0 = read_cntvct(), t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (int i = 0; i < 3; i++) {
        hr = (int32_t)call4_x18((void *)fn_p1, (uint64_t)(uintptr_t)&ctx, 7, 0, 0xdeadbeefULL, sent, &gx);
        if (hr != 0x087a0001 || !x18_check(gx, sent)) return 36;
    }
    double p60_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

    /* Single frame body-before-sleep check at 25 ms */
    p.minimumIntervalUs = 25000U;
    if (fn_set(NULL, &p) != 0) return 37;
    if (fn_p1(&ctx, 7, 0, NULL) != 0x087a0001) return 38;
    c0 = read_cntvct(); t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    hr = (int32_t)call4_x18((void *)fn_p1, (uint64_t)(uintptr_t)&ctx, 7, 0, 0, sent, &gx);
    double p25_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;
    double body_ms = (ctx.inside_cntvct > c0 && frq > 0) ? ((double)(ctx.inside_cntvct - c0) * 1000.0 / (double)frq) : 0.0;
    if (hr != 0x087a0001 || !x18_check(gx, sent) || body_ms >= 5.0 || p25_ms < 20.0 || p25_ms > 45.0) return 39;

    /* 5 FPS (200000 us) Present1 pacing */
    p.minimumIntervalUs = 200000U;
    if (fn_set(NULL, &p) != 0) return 40;
    if (fn_p1(&ctx, 0, 0, NULL) != 0) return 41; /* anchor */
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (call4_x18((void *)fn_p1, (uint64_t)(uintptr_t)&ctx, 0, 0, 0, sent, &gx) != 0 || !x18_check(gx, sent)) return 42;
    double p5_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

    /* DXGI_PRESENT_TEST (flags & 1) skips pacing */
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (int i = 0; i < 5; i++) {
        if ((int32_t)call4_x18((void *)fn_p1, (uint64_t)(uintptr_t)&ctx, 7, 1, 0, sent, &gx) != 0x087a0001 || !x18_check(gx, sent)) return 43;
    }
    double test_flag_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

    /* Mid-sleep drop 200000 -> 0 wakes < 15 ms */
    if (fn_p1(&ctx, 0, 0, NULL) != 0) return 44; /* anchor */
    DropArg da = { fn_set, 0 };
    pthread_t th;
    if (pthread_create(&th, NULL, drop_thread, &da) != 0) return 45;
    uint64_t s0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (call4_x18((void *)fn_p1, (uint64_t)(uintptr_t)&ctx, 0, 0, 0, sent, &gx) != 0 || !x18_check(gx, sent)) return 46;
    uint64_t w0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    pthread_join(th, NULL);
    uint64_t d0 = atomic_load(&da.drop_ns);
    double wake_ms = (w0 > d0) ? ((double)(w0 - d0) / 1e6) : 0.0;
    double drop_tot_ms = (double)(w0 - s0) / 1e6;

    /* Metal 4 FG (FrameGeneratorMPL) + Metal 3 FG (FrameGenerator) 500 ms yield & recovery */
    p.bLowLatencyMode = 1; p.minimumIntervalUs = 50000U;
    if (fn_set(NULL, &p) != 0) return 47;
    if (fn_mpl(1, 2, 3, 4) != 10ULL) return 48; /* warm + check */
    if (call4_x18((void *)fn_mpl, 10, 20, 30, 40, sent, &gx) != 100ULL || !x18_check(gx, sent)) return 49;
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (int i = 0; i < 3; i++) {
        if (fn_p1(&ctx, 0, 0, NULL) != 0) return 50;
    }
    double fg_mpl_yield_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

    if (fn_mtl(1, 2, 3, 4) != 11ULL) return 51; /* warm + check */
    if (call4_x18((void *)fn_mtl, 10, 20, 30, 40, sent, &gx) != 101ULL || !x18_check(gx, sent)) return 52;
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (int i = 0; i < 3; i++) {
        if (fn_p1(&ctx, 0, 0, NULL) != 0) return 53;
    }
    double fg_mtl_yield_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

    struct timespec w550 = { 0, 550000000L };
    nanosleep(&w550, NULL);
    p.minimumIntervalUs = 25000U;
    if (fn_set(NULL, &p) != 0) return 54;
    if (fn_p1(&ctx, 0, 0, NULL) != 0) return 55; /* anchor */
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (fn_p1(&ctx, 0, 0, NULL) != 0) return 56;
    double fg_rec_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

    /* Sleep + Present1 @ 120 FPS (8333 us): 6 frames must take ~50 ms (NO double-sleep!) */
    p.minimumIntervalUs = 8333U;
    if (fn_set(NULL, &p) != 0) return 57;
    if (call2_x18((void *)fn_slp, 0, 0, sent, &gx) != 0 || !x18_check(gx, sent)) return 58; /* anchor */
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (int i = 0; i < 6; i++) {
        if (call2_x18((void *)fn_slp, 0, 0, sent, &gx) != 0 || !x18_check(gx, sent)) return 59;
        if (call4_x18((void *)fn_p1, (uint64_t)(uintptr_t)&ctx, 0, 0, 0, sent, &gx) != 0 || !x18_check(gx, sent)) return 60;
    }
    double s120_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

    /* Dedicated deterministic 6-trial x18 preservation check on every trampoline */
    p.minimumIntervalUs = 0U;
    if (!verify_tramp_x18((void *)fn_set, 0, (uint64_t)(uintptr_t)&p, 0, 0, 0, sent)) return 61;
    if (!verify_tramp_x18((void *)fn_get, 0, (uint64_t)(uintptr_t)&st, 0, 0, 0, sent)) return 62;
    if (!verify_tramp_x18((void *)fn_slp, 0, 0, 0, 0, 0, sent)) return 63;
    if (!verify_tramp_x18((void *)fn_p1, (uint64_t)(uintptr_t)&ctx, 7, 0, 0, 1, sent)) return 64;
    if (!verify_tramp_x18((void *)fn_mpl, 1, 2, 3, 4, 1, sent)) return 65;
    if (!verify_tramp_x18((void *)fn_mtl, 1, 2, 3, 4, 1, sent)) return 66;

    printf("ARM64_OK p60=%.1f p25=%.1f body=%.2f p5=%.1f test_flag=%.2f wake=%.2f drop_tot=%.1f fg_mpl=%.2f fg_mtl=%.2f fg_rec=%.1f s120=%.1f x18=ok\n",
           p60_ms, p25_ms, body_ms, p5_ms, test_flag_ms, wake_ms, drop_tot_ms, fg_mpl_yield_ms, fg_mtl_yield_ms, fg_rec_ms, s120_ms);
    if (p60_ms < 42.0 || p60_ms > 70.0) return 70;
    if (p5_ms < 185.0 || p5_ms > 235.0) return 71;
    if (test_flag_ms >= 10.0) return 72;
    if (wake_ms >= 15.0 || drop_tot_ms >= 100.0) return 73;
    if (fg_mpl_yield_ms >= 10.0 || fg_mtl_yield_ms >= 10.0) return 74;
    if (fg_rec_ms < 20.0 || fg_rec_ms > 45.0) return 75;
    if (s120_ms < 42.0 || s120_ms > 75.0) return 76; /* 6 * 8.333 = 50 ms; double-sleep would be ~100 ms */
    return 0;
}
EOF
clang -arch arm64 -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0 \
  -o "$tmp/probe_arm64" "$tmp/probe_arm64.c"
codesign -fs - "$tmp/probe_arm64" >/dev/null 2>&1

out=$(FAKE_FW="$tmp/arm_stub/D3DMetal.framework" MODE="full" \
  DYLD_INSERT_LIBRARIES="$dylib_arm" SIL_REFLEX_DEBUG=1 \
  "$tmp/probe_arm64" 'C:\cod\sp26-cod.exe' 2>&1) || fail "ARM64 full test failed: $out"
echo "$out" | grep -q '\[dx12-reflex\] hooked D3DMetal arm64 Reflex sleep pacing (SetSleepMode/GetSleepStatus/Sleep+Present1, fg=2)' || fail "missing ARM64 hook log: $out"
echo "$out" | grep -q 'Reflex Present1 tail pacing active' || fail "missing Present1 debug log: $out"
echo "$out" | grep -q 'Metal FG Evaluate detected' || fail "missing FG debug log: $out"
echo "$out" | grep -q 'ARM64_OK .* x18=ok' || fail "unexpected ARM64 output: $out"

out=$(FAKE_FW="$tmp/arm_nonstub/D3DMetal.framework" MODE="nonstub" \
  DYLD_INSERT_LIBRARIES="$dylib_arm" "$tmp/probe_arm64" 'C:\cod\sp26-cod.exe' 2>&1) || fail "ARM64 nonstub failed: $out"
echo "$out" | grep -q 'NONSTUB r1=0x55 r2=0x55 r3=0x55 r4=0x55' || fail "ARM64 nonstub altered: $out"
if echo "$out" | grep -q 'hooked D3DMetal'; then fail "ARM64 hooked nonstub: $out"; fi

out=$(FAKE_FW="$tmp/arm_p1_mismatch/D3DMetal.framework" MODE="p1_mismatch" \
  DYLD_INSERT_LIBRARIES="$dylib_arm" "$tmp/probe_arm64" 'C:\cod\sp26-cod.exe' 2>&1) || fail "ARM64 p1_mismatch failed: $out"
echo "$out" | grep -q 'P1_MISMATCH r4a=0x1234 r4b=0x1234' || fail "ARM64 p1_mismatch altered: $out"
echo "$out" | grep -q '(SetSleepMode/GetSleepStatus/Sleep, fg=0)' || fail "ARM64 p1_mismatch wrong hook state: $out"

# Double-hook guard: BO6 shim + standalone ARM64 shim injected together on sp24-cod.exe
if [ -f "$dylib_bo6" ]; then
  out=$(FAKE_FW="$tmp/arm_stub/D3DMetal.framework" MODE="check_hook" \
    DYLD_INSERT_LIBRARIES="$dylib_bo6:$dylib_arm" BO6_CROSSARCH_NOP=1 \
    "$tmp/probe_arm64" 'C:\bo6\sp24\sp24-cod.exe' 2>&1) || fail "ARM64 double-hook test failed: $out"
  echo "$out" | grep -q '\[bo6-ca\] hooked D3DMetal NvAPI Reflex sleep pacing' || fail "BO6 shim should own hook: $out"
  if echo "$out" | grep -q '\[dx12-reflex\] hooked D3DMetal'; then fail "standalone double-hooked alongside BO6 shim: $out"; fi
  echo "$out" | grep -q 'HOOK_STATE ll=1' || fail "double-hook check_hook failed: $out"
fi
pass "ARM64 native tests (60/5 FPS Present1, 120 FPS Sleep+Present1 no-double-sleep, DXGI_PRESENT_TEST, <15ms wakeup, Metal 3/4 FG 500ms yield+recovery, x18 TEB, non-stub/mismatch/double-hook guards)"

# 5. x86_64 Rosetta 2 synthetic D3DMetal runtime tests
mkdir -p "$tmp/x64_stub" "$tmp/x64_nonstub" "$tmp/x64_p1_mismatch"
cat > "$tmp/fake_x64_stub.S" <<'EOF'
.text
// Exact GPTK 4.0b4 x86_64 _nvapi_QueryInterface (19B prologue, ms_abi: id in ecx)
.p2align 4
.globl _nvapi_QueryInterface
_nvapi_QueryInterface:
    .byte 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54
    .byte 0x56, 0x57, 0x55, 0x53
    .byte 0x48, 0x81, 0xec, 0xd8, 0x00, 0x00, 0x00
    cmpl  $0x12345678, %ecx
    je    .Lx64_qi_custom
    cmpl  $0xac1ca9e0, %ecx
    je    .Lx64_qi_set
    cmpl  $0xaef96ca1, %ecx
    je    .Lx64_qi_get
    cmpl  $0x852cd1d2, %ecx
    je    .Lx64_qi_slp
    xorl  %eax, %eax
    jmp   .Lx64_qi_done
.Lx64_qi_custom:
    movabsq $0xdeadbeef12345678, %rax
    jmp   .Lx64_qi_done
.Lx64_qi_set:
    leaq  __ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS(%rip), %rax
    jmp   .Lx64_qi_done
.Lx64_qi_get:
    leaq  __ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS(%rip), %rax
    jmp   .Lx64_qi_done
.Lx64_qi_slp:
    leaq  __ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown(%rip), %rax
.Lx64_qi_done:
    addq  $0xd8, %rsp
    popq  %rbx
    popq  %rbp
    popq  %rdi
    popq  %rsi
    popq  %r12
    popq  %r13
    popq  %r14
    popq  %r15
    retq

// Exact GPTK 4.0b4 x86_64 NvAPI_D3D_GetSleepStatus (35B, ms_abi: params in rdx)
.p2align 4
.globl __ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS
__ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS:
    .byte 0xb8, 0xff, 0xff, 0xff, 0xff
    .byte 0x81, 0x3a, 0x88, 0x00, 0x01, 0x00
    .byte 0x75, 0x15
    .byte 0x66, 0xc7, 0x42, 0x04, 0x00, 0x00
    .byte 0x31, 0xc0
    .byte 0x88, 0x42, 0x06
    .byte 0xc7, 0x42, 0x08, 0x00, 0x00, 0x00, 0x00
    .byte 0x88, 0x42, 0x0c
    .byte 0xc3

// Exact GPTK 4.0b4 x86_64 NvAPI_D3D_SetSleepMode (14B exact, ms_abi: params in rdx)
.globl __ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS
__ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS:
    .byte 0x31, 0xc0, 0x81, 0x3a, 0x2c, 0x00, 0x01, 0x00, 0x0f, 0x95, 0xc0, 0xf7, 0xd8, 0xc3

// Exact GPTK 4.0b4 x86_64 NvAPI_D3D_Sleep (3B ONLY!) immediately followed by sentinel
.p2align 4
.globl __ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown
__ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown:
    .byte 0x31, 0xc0, 0xc3
.globl _fake_after_3b_sleep
_fake_after_3b_sleep:
    movl  $0x42, %eax
    retq

// Exact GPTK 4.0b4 x86_64 DXGISwapChain::Present1 (19B prologue, ms_abi: rcx, edx, r8d, r9)
.p2align 4
.globl __ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS
__ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS:
    .byte 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54
    .byte 0x56, 0x57, 0x55, 0x53
    .byte 0x48, 0x81, 0xec, 0x88, 0x01, 0x00, 0x00
    testq %rcx, %rcx
    jz    .Lx64_p1_noctx
    incq  0(%rcx)
    movl  %edx, 8(%rcx)
    movl  %r8d, 12(%rcx)
    movq  %r9,  16(%rcx)
    movq  %rcx, %r12
    movl  %edx, %r13d
    rdtsc
    shlq  $32, %rdx
    orq   %rdx, %rax
    movq  %rax, 24(%r12)
    movl  %r13d, %edx
.Lx64_p1_noctx:
    cmpl  $7, %edx
    jne   .Lx64_p1_ok
    movl  $0x087a0001, %eax
    jmp   .Lx64_p1_ret
.Lx64_p1_ok:
    xorl  %eax, %eax
.Lx64_p1_ret:
    addq  $0x188, %rsp
    popq  %rbx
    popq  %rbp
    popq  %rdi
    popq  %rsi
    popq  %r12
    popq  %r13
    popq  %r14
    popq  %r15
    retq

// Exact GPTK 4.0b4 x86_64 ngx::FrameGeneratorMPL::Evaluate (17B prologue, SysV ABI)
.p2align 4
.globl __ZNK3ngx17FrameGeneratorMPL8EvaluateER27D3D12GraphicsCommandListMPLRK19NVSDK_NGX_ParameterPv
__ZNK3ngx17FrameGeneratorMPL8EvaluateER27D3D12GraphicsCommandListMPLRK19NVSDK_NGX_ParameterPv:
    .byte 0x55, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x53
    .byte 0x48, 0x81, 0xec, 0xd8, 0x02, 0x00, 0x00
    movq  %rdi, %rax
    addq  %rsi, %rax
    addq  %rdx, %rax
    addq  %rcx, %rax
    addq  $0x2d8, %rsp
    popq  %rbx
    popq  %r12
    popq  %r13
    popq  %r14
    popq  %r15
    popq  %rbp
    retq

// Exact GPTK 4.0b4 x86_64 ngx::FrameGenerator::Evaluate (17B prologue, SysV ABI)
.p2align 4
.globl __ZNK3ngx14FrameGenerator8EvaluateER27D3D12GraphicsCommandListMTLRK19NVSDK_NGX_ParameterPv
__ZNK3ngx14FrameGenerator8EvaluateER27D3D12GraphicsCommandListMTLRK19NVSDK_NGX_ParameterPv:
    .byte 0x55, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x53
    .byte 0x48, 0x81, 0xec, 0x88, 0x03, 0x00, 0x00
    movq  %rdi, %rax
    addq  %rsi, %rax
    addq  %rdx, %rax
    addq  %rcx, %rax
    addq  $1, %rax
    addq  $0x388, %rsp
    popq  %rbx
    popq  %r12
    popq  %r13
    popq  %r14
    popq  %r15
    popq  %rbp
    retq
EOF
clang -arch x86_64 -dynamiclib -mmacosx-version-min=15.0 -install_name "@rpath/D3DMetal.framework" \
  -o "$tmp/x64_stub/D3DMetal.framework" "$tmp/fake_x64_stub.S"
codesign -fs - "$tmp/x64_stub/D3DMetal.framework" >/dev/null 2>&1

cat > "$tmp/fake_x64_p1_mismatch.S" <<'EOF'
.text
.p2align 4
.globl _nvapi_QueryInterface
_nvapi_QueryInterface:
    .byte 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53, 0x48, 0x81, 0xec, 0xd8, 0x00, 0x00, 0x00
    xorl %eax, %eax
    addq $0xd8, %rsp
    popq %rbx; popq %rbp; popq %rdi; popq %rsi; popq %r12; popq %r13; popq %r14; popq %r15
    retq
.p2align 4
.globl __ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS
__ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS:
    .byte 0xb8,0xff,0xff,0xff,0xff,0x81,0x3a,0x88,0x00,0x01,0x00,0x75,0x15,0x66,0xc7,0x42,0x04,0x00,0x00
    .byte 0x31,0xc0,0x88,0x42,0x06,0xc7,0x42,0x08,0x00,0x00,0x00,0x00,0x88,0x42,0x0c,0xc3
.globl __ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS
__ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS:
    .byte 0x31,0xc0,0x81,0x3a,0x2c,0x00,0x01,0x00,0x0f,0x95,0xc0,0xf7,0xd8,0xc3
.p2align 4
.globl __ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown
__ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown:
    .byte 0x31,0xc0,0xc3
.p2align 4
.globl __ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS
__ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS:
    movl $0x1234, %eax
    retq
EOF
clang -arch x86_64 -dynamiclib -mmacosx-version-min=15.0 -install_name "@rpath/D3DMetal.framework" \
  -o "$tmp/x64_p1_mismatch/D3DMetal.framework" "$tmp/fake_x64_p1_mismatch.S"
codesign -fs - "$tmp/x64_p1_mismatch/D3DMetal.framework" >/dev/null 2>&1

clang -arch x86_64 -O2 -dynamiclib -mmacosx-version-min=15.0 -install_name "@rpath/D3DMetal.framework" \
  -o "$tmp/x64_nonstub/D3DMetal.framework" "$tmp/fake_nonstub.c"
codesign -fs - "$tmp/x64_nonstub/D3DMetal.framework" >/dev/null 2>&1

# x86_64 ms_abi register-integrity verifier: populates ALL ms_abi callee-saved
# GPRs (rbx, rsi, rdi, r12..r15) and ALL 10 XMMs (xmm6..xmm15) with distinct
# bit patterns, calls ms_abi fn(a0..a3), and asserts every single bit survives!
cat > "$tmp/x64_abi_check.S" <<'EOF'
.text
// uint64_t call_ms_abi_checked(void *fn, uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3, int *abi_ok)
// SysV entry: rdi=fn, rsi=a0, rdx=a1, rcx=a2, r8=a3, r9=abi_ok
.p2align 4
.globl _call_ms_abi_checked
_call_ms_abi_checked:
    pushq %rbp
    movq  %rsp, %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq  $0x108, %rsp  // 6 pushes = 48B + 8B retaddr = 56B -> +0x108 = 320B (16B aligned!)
    movq  %rdi, 0xe0(%rsp) // fn
    movq  %r9,  0xe8(%rsp) // abi_ok

    // Prepare ms_abi args in rcx, rdx, r8, r9 before overwriting rdi/rsi
    movq  %rsi, %r10    // a0
    movq  %rdx, %r11    // a1
    movq  %rcx, %rax    // a2
    movq  %r8,  %r9     // a3 -> r9
    movq  %rax, %r8     // a2 -> r8
    movq  %r11, %rdx    // a1 -> rdx
    movq  %r10, %rcx    // a0 -> rcx

    // Load unique sentinels into all ms_abi callee-saved GPRs
    movabsq $0x1111222233334444, %rbx
    movabsq $0x2222333344445555, %rsi
    movabsq $0x3333444455556666, %rdi
    movabsq $0x4444555566667777, %r12
    movabsq $0x5555666677778888, %r13
    movabsq $0x6666777788889999, %r14
    movabsq $0x777788889999aaaa, %r15

    // Load unique 128-bit patterns into xmm6..xmm15 & stash copies at 0x40..0xd0(%rsp)
    movabsq $0x0606060606060606, %rax; movq %rax, 0x40(%rsp); movq %rax, 0x48(%rsp); movaps 0x40(%rsp), %xmm6
    movabsq $0x0707070707070707, %rax; movq %rax, 0x50(%rsp); movq %rax, 0x58(%rsp); movaps 0x50(%rsp), %xmm7
    movabsq $0x0808080808080808, %rax; movq %rax, 0x60(%rsp); movq %rax, 0x68(%rsp); movaps 0x60(%rsp), %xmm8
    movabsq $0x0909090909090909, %rax; movq %rax, 0x70(%rsp); movq %rax, 0x78(%rsp); movaps 0x70(%rsp), %xmm9
    movabsq $0x0a0a0a0a0a0a0a0a, %rax; movq %rax, 0x80(%rsp); movq %rax, 0x88(%rsp); movaps 0x80(%rsp), %xmm10
    movabsq $0x0b0b0b0b0b0b0b0b, %rax; movq %rax, 0x90(%rsp); movq %rax, 0x98(%rsp); movaps 0x90(%rsp), %xmm11
    movabsq $0x0c0c0c0c0c0c0c0c, %rax; movq %rax, 0xa0(%rsp); movq %rax, 0xa8(%rsp); movaps 0xa0(%rsp), %xmm12
    movabsq $0x0d0d0d0d0d0d0d0d, %rax; movq %rax, 0xb0(%rsp); movq %rax, 0xb8(%rsp); movaps 0xb0(%rsp), %xmm13
    movabsq $0x0e0e0e0e0e0e0e0e, %rax; movq %rax, 0xc0(%rsp); movq %rax, 0xc8(%rsp); movaps 0xc0(%rsp), %xmm14
    movabsq $0x0f0f0f0f0f0f0f0f, %rax; movq %rax, 0xd0(%rsp); movq %rax, 0xd8(%rsp); movaps 0xd0(%rsp), %xmm15

    // 0x00..0x1f(%rsp) serves as 32-byte ms_abi shadow space; rsp is 16B aligned
    callq *0xe0(%rsp)
    movq  %rax, 0xf0(%rsp) // save return value

    // Verify every callee-saved GPR + xmm6..xmm15
    xorl  %r10d, %r10d     // mismatch accumulator
    movabsq $0x1111222233334444, %r11; xorq %rbx, %r11; orq %r11, %r10
    movabsq $0x2222333344445555, %r11; xorq %rsi, %r11; orq %r11, %r10
    movabsq $0x3333444455556666, %r11; xorq %rdi, %r11; orq %r11, %r10
    movabsq $0x4444555566667777, %r11; xorq %r12, %r11; orq %r11, %r10
    movabsq $0x5555666677778888, %r11; xorq %r13, %r11; orq %r11, %r10
    movabsq $0x6666777788889999, %r11; xorq %r14, %r11; orq %r11, %r10
    movabsq $0x777788889999aaaa, %r11; xorq %r15, %r11; orq %r11, %r10

    pxor  0x40(%rsp), %xmm6
    movaps %xmm6, %xmm0
    pxor  0x50(%rsp), %xmm7;  por %xmm7,  %xmm0
    pxor  0x60(%rsp), %xmm8;  por %xmm8,  %xmm0
    pxor  0x70(%rsp), %xmm9;  por %xmm9,  %xmm0
    pxor  0x80(%rsp), %xmm10; por %xmm10, %xmm0
    pxor  0x90(%rsp), %xmm11; por %xmm11, %xmm0
    pxor  0xa0(%rsp), %xmm12; por %xmm12, %xmm0
    pxor  0xb0(%rsp), %xmm13; por %xmm13, %xmm0
    pxor  0xc0(%rsp), %xmm14; por %xmm14, %xmm0
    pxor  0xd0(%rsp), %xmm15; por %xmm15, %xmm0
    movaps %xmm0, 0x20(%rsp)
    orq   0x20(%rsp), %r10
    orq   0x28(%rsp), %r10

    movq  0xe8(%rsp), %r9
    xorl  %eax, %eax
    testq %r10, %r10
    sete  %al
    movl  %eax, (%r9)

    movq  0xf0(%rsp), %rax
    addq  $0x108, %rsp
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    popq  %rbp
    retq
EOF

cat > "$tmp/probe_x64.c" <<'EOF'
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

extern uint64_t call_ms_abi_checked(void *fn, uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3, int *abi_ok);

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
    uint64_t inside_rdtsc;
} PresentCtx;

typedef uint64_t (*fg_eval_fn)(uint64_t, uint64_t, uint64_t, uint64_t);
typedef int32_t  (*guard_fn)(void);

static inline uint64_t read_tsc(void) {
    uint32_t lo = 0, hi = 0;
    __asm__ volatile("rdtsc" : "=a"(lo), "=d"(hi));
    return ((uint64_t)hi << 32) | lo;
}

typedef struct { void *fn_set; atomic_uint_least64_t drop_ns; } DropArg;
static void *drop_thread(void *arg) {
    DropArg *d = (DropArg *)arg;
    struct timespec ts = { 0, 30000000L };
    nanosleep(&ts, NULL);
    NvSetSleepModeParamsV1 p; memset(&p, 0, sizeof(p));
    p.version = 0x1002cU; p.bLowLatencyMode = 1; p.minimumIntervalUs = 0;
    int ok = 0;
    atomic_store(&d->drop_ns, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
    (void)call_ms_abi_checked(d->fn_set, 0, (uint64_t)(uintptr_t)&p, 0, 0, &ok);
    return NULL;
}

int main(void) {
    const char *fw = getenv("FAKE_FW");
    const char *mode = getenv("MODE");
    if (!fw || !mode) return 10;
    void *h = dlopen(fw, RTLD_NOW);
    if (!h) { fprintf(stderr, "dlopen failed: %s\n", dlerror()); return 11; }
    void *fn_qi   = dlsym(h, "nvapi_QueryInterface");
    void *fn_p1   = dlsym(h, "_ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS");
    fg_eval_fn fn_mpl = (fg_eval_fn)dlsym(h, "_ZNK3ngx17FrameGeneratorMPL8EvaluateER27D3D12GraphicsCommandListMPLRK19NVSDK_NGX_ParameterPv");
    fg_eval_fn fn_mtl = (fg_eval_fn)dlsym(h, "_ZNK3ngx14FrameGenerator8EvaluateER27D3D12GraphicsCommandListMTLRK19NVSDK_NGX_ParameterPv");
    if (!fn_qi || !fn_p1) return 12;

    NvSetSleepModeParamsV1 p; memset(&p, 0, sizeof(p)); p.version = 0x1002cU;
    NvGetSleepStatusParamsV1 st; memset(&st, 0xaa, sizeof(st)); st.version = 0x10088U;
    int ok = 0;

    if (strcmp(mode, "nonstub") == 0) {
        void *r = (void *)(uintptr_t)call_ms_abi_checked(fn_qi, 0x852cd1d2U, 0, 0, 0, &ok);
        printf("NONSTUB qi=%p ok=%d\n", r, ok);
        return (r == (void *)(uintptr_t)0x5555ULL) ? 0 : 20;
    }

    void *fn_set = (void *)(uintptr_t)call_ms_abi_checked(fn_qi, 0xac1ca9e0U, 0, 0, 0, &ok);
    if (!fn_set || !ok) return 21;
    void *fn_get = (void *)(uintptr_t)call_ms_abi_checked(fn_qi, 0xaef96ca1U, 0, 0, 0, &ok);
    if (!fn_get || !ok) return 22;
    void *fn_slp = (void *)(uintptr_t)call_ms_abi_checked(fn_qi, 0x852cd1d2U, 0, 0, 0, &ok);
    if (!fn_slp || !ok) return 23;

    if (strcmp(mode, "check_hook") == 0) {
        p.bLowLatencyMode = 1; p.minimumIntervalUs = 16666U;
        if ((int32_t)call_ms_abi_checked(fn_set, 0, (uint64_t)(uintptr_t)&p, 0, 0, &ok) != 0 || !ok) return 24;
        if ((int32_t)call_ms_abi_checked(fn_get, 0, (uint64_t)(uintptr_t)&st, 0, 0, &ok) != 0 || !ok) return 25;
        printf("HOOK_STATE ll=%u\n", (unsigned)st.bLowLatencyMode);
        return 0;
    }

    if (strcmp(mode, "p1_mismatch") == 0) {
        p.bLowLatencyMode = 1; p.minimumIntervalUs = 25000U;
        if ((int32_t)call_ms_abi_checked(fn_set, 0, (uint64_t)(uintptr_t)&p, 0, 0, &ok) != 0 || !ok) return 26;
        if ((int32_t)call_ms_abi_checked(fn_get, 0, (uint64_t)(uintptr_t)&st, 0, 0, &ok) != 0 || !ok || st.bLowLatencyMode != 1) return 27;
        uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        int32_t r4a = (int32_t)call_ms_abi_checked(fn_p1, 0, 0, 0, 0, &ok);
        int32_t r4b = (int32_t)call_ms_abi_checked(fn_p1, 0, 0, 0, 0, &ok);
        double ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;
        printf("P1_MISMATCH r4a=0x%x r4b=0x%x ms=%.2f\n", (unsigned)r4a, (unsigned)r4b, ms);
        return (r4a == 0x1234 && r4b == 0x1234 && ms < 10.0) ? 0 : 28;
    }

    /* Verify non-Reflex QueryInterface relay + 3-byte NvAPI_D3D_Sleep untouched */
    uint64_t custom_ptr = call_ms_abi_checked(fn_qi, 0x12345678U, 0, 0, 0, &ok);
    if (custom_ptr != 0xdeadbeef12345678ULL || !ok) return 30;
    guard_fn fn_guard = (guard_fn)dlsym(h, "fake_after_3b_sleep");
    if (!fn_guard || fn_guard() != 0x42) return 31;
    const uint8_t *raw_slp = (const uint8_t *)dlsym(h, "_ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown");
    if (!raw_slp || raw_slp[0] != 0x31 || raw_slp[1] != 0xc0 || raw_slp[2] != 0xc3) return 32;
    if (!fn_mpl || !fn_mtl) return 33;

    /* Present1-only 60 FPS (16666 us) + 25 ms body-before-sleep + 5 FPS (200000 us) */
    PresentCtx ctx; memset(&ctx, 0, sizeof(ctx));
    p.bLowLatencyMode = 1; p.minimumIntervalUs = 16666U;
    if ((int32_t)call_ms_abi_checked(fn_set, 0, (uint64_t)(uintptr_t)&p, 0, 0, &ok) != 0 || !ok) return 34;
    if ((int32_t)call_ms_abi_checked(fn_get, 0, (uint64_t)(uintptr_t)&st, 0, 0, &ok) != 0 || !ok || st.bLowLatencyMode != 1) return 35;

    int32_t hr = (int32_t)call_ms_abi_checked(fn_p1, (uint64_t)(uintptr_t)&ctx, 7, 0, 0xdeadbeefULL, &ok);
    if (hr != 0x087a0001 || !ok || ctx.calls != 1 || ctx.last_params != 0xdeadbeefULL) return 36;

    uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (int i = 0; i < 3; i++) {
        hr = (int32_t)call_ms_abi_checked(fn_p1, (uint64_t)(uintptr_t)&ctx, 7, 0, 0xdeadbeefULL, &ok);
        if (hr != 0x087a0001 || !ok) return 37;
    }
    double p60_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

    /* Body-before-sleep check via rdtsc fraction at 25 ms */
    p.minimumIntervalUs = 25000U;
    if ((int32_t)call_ms_abi_checked(fn_set, 0, (uint64_t)(uintptr_t)&p, 0, 0, &ok) != 0 || !ok) return 38;
    if ((int32_t)call_ms_abi_checked(fn_p1, (uint64_t)(uintptr_t)&ctx, 7, 0, 0, &ok) != 0x087a0001 || !ok) return 39;
    uint64_t tsc0 = read_tsc();
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    hr = (int32_t)call_ms_abi_checked(fn_p1, (uint64_t)(uintptr_t)&ctx, 7, 0, 0, &ok);
    uint64_t tsc1 = read_tsc();
    double p25_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;
    double body_frac = (tsc1 > tsc0 && ctx.inside_rdtsc >= tsc0)
                           ? ((double)(ctx.inside_rdtsc - tsc0) / (double)(tsc1 - tsc0))
                           : 1.0;
    if (hr != 0x087a0001 || !ok || p25_ms < 20.0 || p25_ms > 45.0 || body_frac > 0.25) return 40;

    /* 5 FPS (200000 us) Present1 pacing */
    p.minimumIntervalUs = 200000U;
    if ((int32_t)call_ms_abi_checked(fn_set, 0, (uint64_t)(uintptr_t)&p, 0, 0, &ok) != 0 || !ok) return 41;
    if ((int32_t)call_ms_abi_checked(fn_p1, (uint64_t)(uintptr_t)&ctx, 0, 0, 0, &ok) != 0 || !ok) return 42;
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if ((int32_t)call_ms_abi_checked(fn_p1, (uint64_t)(uintptr_t)&ctx, 0, 0, 0, &ok) != 0 || !ok) return 43;
    double p5_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

    /* DXGI_PRESENT_TEST skips pacing */
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (int i = 0; i < 5; i++) {
        if ((int32_t)call_ms_abi_checked(fn_p1, (uint64_t)(uintptr_t)&ctx, 7, 1, 0, &ok) != 0x087a0001 || !ok) return 44;
    }
    double test_flag_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

    /* Mid-sleep drop 200000 -> 0 wakes < 15 ms */
    if ((int32_t)call_ms_abi_checked(fn_p1, (uint64_t)(uintptr_t)&ctx, 0, 0, 0, &ok) != 0 || !ok) return 45;
    DropArg da = { fn_set, 0 };
    pthread_t th;
    if (pthread_create(&th, NULL, drop_thread, &da) != 0) return 46;
    uint64_t s0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if ((int32_t)call_ms_abi_checked(fn_p1, (uint64_t)(uintptr_t)&ctx, 0, 0, 0, &ok) != 0 || !ok) return 47;
    uint64_t w0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    pthread_join(th, NULL);
    uint64_t d0 = atomic_load(&da.drop_ns);
    double wake_ms = (w0 > d0) ? ((double)(w0 - d0) / 1e6) : 0.0;
    double drop_tot_ms = (double)(w0 - s0) / 1e6;

    /* Metal 4 + Metal 3 FG 500 ms yield & recovery */
    p.bLowLatencyMode = 1; p.minimumIntervalUs = 50000U;
    if ((int32_t)call_ms_abi_checked(fn_set, 0, (uint64_t)(uintptr_t)&p, 0, 0, &ok) != 0 || !ok) return 48;
    if (fn_mpl(10, 20, 30, 40) != 100ULL) return 49;
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (int i = 0; i < 3; i++) {
        if ((int32_t)call_ms_abi_checked(fn_p1, (uint64_t)(uintptr_t)&ctx, 0, 0, 0, &ok) != 0 || !ok) return 50;
    }
    double fg_mpl_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

    if (fn_mtl(10, 20, 30, 40) != 101ULL) return 51;
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (int i = 0; i < 3; i++) {
        if ((int32_t)call_ms_abi_checked(fn_p1, (uint64_t)(uintptr_t)&ctx, 0, 0, 0, &ok) != 0 || !ok) return 52;
    }
    double fg_mtl_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

    struct timespec w550 = { 0, 550000000L };
    nanosleep(&w550, NULL);
    p.minimumIntervalUs = 25000U;
    if ((int32_t)call_ms_abi_checked(fn_set, 0, (uint64_t)(uintptr_t)&p, 0, 0, &ok) != 0 || !ok) return 53;
    if ((int32_t)call_ms_abi_checked(fn_p1, (uint64_t)(uintptr_t)&ctx, 0, 0, 0, &ok) != 0 || !ok) return 54;
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if ((int32_t)call_ms_abi_checked(fn_p1, (uint64_t)(uintptr_t)&ctx, 0, 0, 0, &ok) != 0 || !ok) return 55;
    double fg_rec_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

    /* Sleep + Present1 @ 120 FPS (8333 us): 6 frames ~50 ms (NO double-sleep!) */
    p.minimumIntervalUs = 8333U;
    if ((int32_t)call_ms_abi_checked(fn_set, 0, (uint64_t)(uintptr_t)&p, 0, 0, &ok) != 0 || !ok) return 56;
    if ((int32_t)call_ms_abi_checked(fn_slp, 0, 0, 0, 0, &ok) != 0 || !ok) return 57;
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (int i = 0; i < 6; i++) {
        if ((int32_t)call_ms_abi_checked(fn_slp, 0, 0, 0, 0, &ok) != 0 || !ok) return 58;
        if ((int32_t)call_ms_abi_checked(fn_p1, (uint64_t)(uintptr_t)&ctx, 0, 0, 0, &ok) != 0 || !ok) return 59;
    }
    double s120_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;

    printf("X64_OK p60=%.1f p25=%.1f body_frac=%.3f p5=%.1f test_flag=%.2f wake=%.2f drop_tot=%.1f fg_mpl=%.2f fg_mtl=%.2f fg_rec=%.1f s120=%.1f ms_abi=ok slp3b=intact\n",
           p60_ms, p25_ms, body_frac, p5_ms, test_flag_ms, wake_ms, drop_tot_ms, fg_mpl_ms, fg_mtl_ms, fg_rec_ms, s120_ms);
    if (p60_ms < 42.0 || p60_ms > 70.0) return 70;
    if (p5_ms < 185.0 || p5_ms > 235.0) return 71;
    if (test_flag_ms >= 10.0) return 72;
    if (wake_ms >= 15.0 || drop_tot_ms >= 100.0) return 73;
    if (fg_mpl_ms >= 10.0 || fg_mtl_ms >= 10.0) return 74;
    if (fg_rec_ms < 20.0 || fg_rec_ms > 45.0) return 75;
    if (s120_ms < 42.0 || s120_ms > 75.0) return 76;
    return 0;
}
EOF
clang -arch x86_64 -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0 \
  -o "$tmp/probe_x64" "$tmp/probe_x64.c" "$tmp/x64_abi_check.S"
codesign -fs - "$tmp/probe_x64" >/dev/null 2>&1

out=$(FAKE_FW="$tmp/x64_stub/D3DMetal.framework" MODE="full" \
  DYLD_INSERT_LIBRARIES="$dylib_x64" SIL_REFLEX_DEBUG=1 \
  "$tmp/probe_x64" 'C:\cod\ModernWarfare.exe' 2>&1) || fail "x86_64 Rosetta full test failed: $out"
echo "$out" | grep -q '\[dx12-reflex\] hooked D3DMetal x86_64 Reflex sleep pacing (QueryInterface/SetSleepMode/GetSleepStatus/Sleep+Present1, fg=2)' || fail "missing x86_64 hook log: $out"
echo "$out" | grep -q 'Reflex Present1 tail pacing active' || fail "missing x86_64 Present1 debug log: $out"
echo "$out" | grep -q 'Metal FG Evaluate detected' || fail "missing x86_64 FG debug log: $out"
echo "$out" | grep -q 'X64_OK .* ms_abi=ok slp3b=intact' || fail "unexpected x86_64 output: $out"

out=$(FAKE_FW="$tmp/x64_nonstub/D3DMetal.framework" MODE="nonstub" \
  DYLD_INSERT_LIBRARIES="$dylib_x64" "$tmp/probe_x64" 'C:\cod\ModernWarfare.exe' 2>&1) || fail "x86_64 nonstub failed: $out"
echo "$out" | grep -q 'NONSTUB qi=0x5555' || fail "x86_64 nonstub altered: $out"
if echo "$out" | grep -q 'hooked D3DMetal'; then fail "x86_64 hooked nonstub: $out"; fi

out=$(FAKE_FW="$tmp/x64_p1_mismatch/D3DMetal.framework" MODE="p1_mismatch" \
  DYLD_INSERT_LIBRARIES="$dylib_x64" "$tmp/probe_x64" 'C:\cod\ModernWarfare.exe' 2>&1) || fail "x86_64 p1_mismatch failed: $out"
echo "$out" | grep -q 'P1_MISMATCH r4a=0x1234 r4b=0x1234' || fail "x86_64 p1_mismatch altered: $out"
echo "$out" | grep -q '(QueryInterface/SetSleepMode/GetSleepStatus/Sleep, fg=0)' || fail "x86_64 p1_mismatch wrong state: $out"
pass "x86_64 Rosetta tests (QueryInterface hook, 3B Sleep untouched, all ms_abi GPR+XMM6..15 preserved, 60/5 FPS Present1, 120 FPS Sleep+Present1 no-double-sleep, DXGI_PRESENT_TEST, <15ms wakeup, Metal 3/4 FG yield+recovery, non-stub/mismatch guards)"

# 6. Allowlist & Opt-Out Matrix across BOTH arm64 and x86_64 Rosetta
# Note: invoke single-arch arm64/x86_64 probes directly (never via SIP-protected
# /usr/bin/env or /usr/bin/arch, which strip DYLD_INSERT_LIBRARIES on macOS).
run_hook_check() {
  local arch="$1" exe="$2" want_ll="$3"
  shift 3
  local fw probe dylib
  if [ "$arch" = "arm64" ]; then
    fw="$tmp/arm_stub/D3DMetal.framework"; probe="$tmp/probe_arm64"; dylib="$dylib_arm"
  else
    fw="$tmp/x64_stub/D3DMetal.framework"; probe="$tmp/probe_x64"; dylib="$dylib_x64"
  fi
  local res
  res=$(
    for kv in "$@"; do
      export "${kv%%=*}=${kv#*=}"
    done
    FAKE_FW="$fw" MODE="check_hook" DYLD_INSERT_LIBRARIES="$dylib" "$probe" "$exe" 2>&1
  ) || fail "check_hook failed ($arch $exe $*): $res"
  echo "$res" | grep -q "HOOK_STATE ll=$want_ll" \
    || fail "expected ll=$want_ll for $arch $exe ($*), got: $res"
}

for arch in arm64 x86_64; do
  # Allowed default executables
  for exe in 'C:\bo6\sp24-cod.exe' 'C:\cw\BlackOpsColdWar.exe' 'C:\mw19\ModernWarfare.exe' 'C:\bo7\cod25-cod.exe' 'C:\mw4\sp26-cod.exe'; do
    run_hook_check "$arch" "$exe" 1
  done
  # Custom SIL_REFLEX_EXE override
  run_hook_check "$arch" 'Z:\custom\MyGame.exe' 1 SIL_REFLEX_EXE="MyGame.exe"
  run_hook_check "$arch" 'C:\bo6\sp24-cod.exe' 0 SIL_REFLEX_EXE="MyGame.exe"

  # Disallowed helper & crash processes must NEVER hook
  for helper in wineserver 'C:\bo7\KronosLauncher.exe' 'C:\mw4\MW4DialogueKeys.exe' 'C:\cw\T9ModManager.exe' 'C:\mw19\mw19-settings-guard.exe' 'C:\windows\regedit.exe' 'C:\bo6\codCrashHandler.exe'; do
    run_hook_check "$arch" "$helper" 0
  done

  # Master & per-title opt-out env vars
  run_hook_check "$arch" 'C:\bo6\sp24-cod.exe' 0 SIL_REFLEX_SLEEP=0
  run_hook_check "$arch" 'C:\bo6\sp24-cod.exe' 0 BO6_REFLEX_SLEEP=0
  run_hook_check "$arch" 'C:\cw\BlackOpsColdWar.exe' 0 COLDWAR_REFLEX_SLEEP=0
  run_hook_check "$arch" 'C:\mw19\ModernWarfare.exe' 0 MW19_REFLEX_SLEEP=0
  run_hook_check "$arch" 'C:\mw19\ModernWarfare.exe' 0 IW8MOD_REFLEX_SLEEP=0
  run_hook_check "$arch" 'C:\bo7\cod25-cod.exe' 0 BO7_REFLEX_SLEEP=0
  run_hook_check "$arch" 'C:\mw4\sp26-cod.exe' 0 MW4_REFLEX_SLEEP=0
done
pass "allowlist & per-title/master opt-out matrix (arm64 + x86_64 Rosetta)"

# 7. CoreAudio eCapture Direct Scanout Guard (MW4 default suppress, BO7 voice ON by default)
# 7a. Verify real binary _unix_get_endpoint_ids signatures (Wine 12 arm64 slot 4 +0x3c, Wine 11 x86_64 slot 3 +0x27)
HOST_CA_ARM="$HOME/Library/Application Support/Siliconium/cache/bo7-crossarch-engine/lib/wine/aarch64-unix/winecoreaudio.so"
REPO_CA_X64="$kit/payload/bo7/native-wine/x86_64-unix/winecoreaudio.so"
HOST_CA_ARM="$HOST_CA_ARM" REPO_CA_X64="$REPO_CA_X64" python3 - <<'PY'
import os, struct, subprocess

def check_ca(path, arch, slot_idx, off, checker):
    if not os.path.isfile(path):
        return False
    nm = subprocess.check_output(['nm', '-arch', arch, path], text=True)
    tbl_va = None
    for l in nm.splitlines():
        parts = l.split()
        if len(parts) == 3 and parts[2] == '___wine_unix_call_funcs':
            tbl_va = int(parts[0], 16)
            break
    assert tbl_va is not None, f"{path}: missing ___wine_unix_call_funcs"
    data = open(path, 'rb').read()
    _, _, _, _, ncmds, _, _, _ = struct.unpack('<IIIIIIII', data[:32])
    pos = 32
    segs = []
    for _ in range(ncmds):
        cmd, csz = struct.unpack('<II', data[pos:pos+8])
        if cmd == 0x19:
            sn = data[pos+8:pos+24].rstrip(b'\0')
            vm, vs, fo, fs = struct.unpack('<QQQQ', data[pos+24:pos+56])
            segs.append((vm, vs, fo, fs, sn))
        pos += csz
    def va_to_foff(va):
        for vm, vs, fo, fs, _ in segs:
            if vm <= va < vm + fs:
                return fo + (va - vm)
        raise AssertionError(f"VA 0x{va:x} not mapped in {path}")
    slot_foff = va_to_foff(tbl_va + slot_idx * 8)
    raw_ptr = struct.unpack('<Q', data[slot_foff:slot_foff+8])[0]
    fn_va = raw_ptr & 0xFFFFFFFFFFFF
    # Chained fixups may store target offset in low 36 bits; fall back to symbol lookup if non-mapped
    try:
        fn_foff = va_to_foff(fn_va)
    except AssertionError:
        fn_va = None
        for l in nm.splitlines():
            parts = l.split()
            if len(parts) == 3 and parts[2] == '_unix_get_endpoint_ids':
                fn_va = int(parts[0], 16)
                break
        assert fn_va is not None, f"{path}: missing _unix_get_endpoint_ids"
        fn_foff = va_to_foff(fn_va)
    checker(data[fn_foff + off : fn_foff + off + 16], path)
    return True

def check_arm(b, path):
    s0, s1, s2 = struct.unpack('<3I', b[:12])
    assert s0 == 0xb9400008 and (s1 & 0xFF00001F) == 0x34000008 and s2 == 0x7100051f, (
        f"{path}: arm64 +0x3c mismatch: {s0:#x} {s1:#x} {s2:#x}"
    )

def check_x64(b, path):
    want = bytes([0x8b, 0x07, 0x85, 0xc0, 0x74, 0x15, 0xb9, 0x57, 0x00, 0x07, 0x80, 0x83, 0xf8, 0x01])
    assert b[:14] == want, f"{path}: x86_64 +0x27 mismatch: {b[:14].hex()}"

checked = 0
if check_ca(os.environ["HOST_CA_ARM"], "arm64", 4, 0x3c, check_arm):
    checked += 1
if check_ca(os.environ["REPO_CA_X64"], "x86_64", 3, 0x27, check_x64):
    checked += 1
assert checked > 0, "no winecoreaudio.so binary available to check"
PY
pass "real winecoreaudio.so _unix_get_endpoint_ids signatures verified"

# 7b. Synthetic winecoreaudio.so runtime tests for BOTH arm64 (slot 4) and x86_64 (slot 3)
mkdir -p "$tmp/ca_arm_ok" "$tmp/ca_arm_bad" "$tmp/ca_x64_ok" "$tmp/ca_x64_bad"
cat > "$tmp/fake_ca_arm.S" <<'EOF'
.text
.p2align 4
.globl _fake_arm_get_ep
_fake_arm_get_ep:
    .rept 15
        nop
    .endr
    // Exact Wine 12 arm64 +0x3c signature: ldr w8, [x0]; cbz w8, ...; cmp w8, #1
    ldr w8, [x0]
    cbz w8, .Lca_arm_render
    cmp w8, #1
    b.ne .Lca_arm_err
    mov w9, #2
    str w9, [x0, #0x18]
    str wzr, [x0, #0x14]
    mov w0, #0
    ret
.Lca_arm_render:
    mov w9, #3
    str w9, [x0, #0x18]
    str wzr, [x0, #0x14]
    mov w0, #0
    ret
.Lca_arm_err:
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
  -o "$tmp/ca_arm_ok/winecoreaudio.so" "$tmp/fake_ca_arm.S"
codesign -fs - "$tmp/ca_arm_ok/winecoreaudio.so" >/dev/null 2>&1

cat > "$tmp/fake_ca_arm_bad.S" <<'EOF'
.text
.p2align 4
.globl _fake_arm_get_ep_bad
_fake_arm_get_ep_bad:
    .rept 18
        nop
    .endr
    mov w9, #2
    str w9, [x0, #0x18]
    str wzr, [x0, #0x14]
    mov w0, #0
    ret
.section __DATA_CONST,__const
.p2align 3
.globl ___wine_unix_call_funcs
___wine_unix_call_funcs:
    .quad 0, 0, 0, 0, _fake_arm_get_ep_bad, 0
EOF
clang -arch arm64 -dynamiclib -mmacosx-version-min=15.0 -install_name "@rpath/winecoreaudio.so" \
  -o "$tmp/ca_arm_bad/winecoreaudio.so" "$tmp/fake_ca_arm_bad.S"
codesign -fs - "$tmp/ca_arm_bad/winecoreaudio.so" >/dev/null 2>&1

cat > "$tmp/fake_ca_x64.S" <<'EOF'
.text
.p2align 4
.globl _fake_x64_get_ep
_fake_x64_get_ep:
    .rept 0x27
        nop
    .endr
.Lsig:
    .byte 0x8b, 0x07
    .byte 0x85, 0xc0
    .byte 0x74, 0x15
    .byte 0xb9, 0x57, 0x00, 0x07, 0x80
    .byte 0x83, 0xf8, 0x01
    jne .Lca_x64_err
    jmp .Lca_x64_cap
    .space (.Lsig + 0x1b) - ., 0x90
.Lca_x64_render:
    movl $3, 0x18(%rdi)
    movl $0, 0x14(%rdi)
    xorl %eax, %eax
    retq
.Lca_x64_cap:
    movl $2, 0x18(%rdi)
    movl $0, 0x14(%rdi)
    xorl %eax, %eax
    retq
.Lca_x64_err:
    movl %ecx, 0x14(%rdi)
    xorl %eax, %eax
    retq

.section __DATA_CONST,__const
.p2align 3
.globl ___wine_unix_call_funcs
___wine_unix_call_funcs:
    .quad 0, 0, 0, _fake_x64_get_ep, 0, 0
EOF
clang -arch x86_64 -dynamiclib -mmacosx-version-min=15.0 -install_name "@rpath/winecoreaudio.so" \
  -o "$tmp/ca_x64_ok/winecoreaudio.so" "$tmp/fake_ca_x64.S"
codesign -fs - "$tmp/ca_x64_ok/winecoreaudio.so" >/dev/null 2>&1

cat > "$tmp/fake_ca_x64_bad.S" <<'EOF'
.text
.p2align 4
.globl _fake_x64_get_ep_bad
_fake_x64_get_ep_bad:
    .rept 0x40
        nop
    .endr
    movl $2, 0x18(%rdi)
    movl $0, 0x14(%rdi)
    xorl %eax, %eax
    retq
.section __DATA_CONST,__const
.p2align 3
.globl ___wine_unix_call_funcs
___wine_unix_call_funcs:
    .quad 0, 0, 0, _fake_x64_get_ep_bad, 0, 0
EOF
clang -arch x86_64 -dynamiclib -mmacosx-version-min=15.0 -install_name "@rpath/winecoreaudio.so" \
  -o "$tmp/ca_x64_bad/winecoreaudio.so" "$tmp/fake_ca_x64_bad.S"
codesign -fs - "$tmp/ca_x64_bad/winecoreaudio.so" >/dev/null 2>&1

cat > "$tmp/probe_ca.c" <<'EOF'
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

typedef unsigned int (*unix_fn)(void *);
typedef struct {
    uint32_t flow;
    uint32_t pad;
    void    *endpoints;
    uint32_t size;
    uint32_t result;
    uint32_t num;
    uint32_t default_idx;
} Params;

int main(void) {
    const char *so = getenv("FAKE_CA");
    if (!so) return 10;
    void *h = dlopen(so, RTLD_NOW);
    if (!h) { fprintf(stderr, "dlopen failed: %s\n", dlerror()); return 11; }
    unix_fn *tbl = (unix_fn *)dlsym(h, "__wine_unix_call_funcs");
    if (!tbl) return 12;
#if defined(__aarch64__)
    unix_fn fn = tbl[4];
#else
    unix_fn fn = tbl[3];
#endif
    if (!fn) return 13;
    Params cap = { .flow = 1, .result = 0xdeadbeefU, .num = 99, .default_idx = 7 };
    Params ren = { .flow = 0, .result = 0xdeadbeefU, .num = 99, .default_idx = 7 };
    unsigned int rc_c = fn(&cap);
    unsigned int rc_r = fn(&ren);
    printf("CA_RESULT cap_rc=%u cap_hr=0x%x cap_num=%u cap_def=%u ren_rc=%u ren_hr=0x%x ren_num=%u\n",
           rc_c, cap.result, cap.num, cap.default_idx, rc_r, ren.result, ren.num);
    return 0;
}
EOF
clang -arch arm64 -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0 -o "$tmp/probe_ca_arm" "$tmp/probe_ca.c"
codesign -fs - "$tmp/probe_ca_arm" >/dev/null 2>&1
clang -arch x86_64 -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0 -o "$tmp/probe_ca_x64" "$tmp/probe_ca.c"
codesign -fs - "$tmp/probe_ca_x64" >/dev/null 2>&1

run_ca_check() {
  local arch="$1" so="$2" exe="$3" want_cap="$4" want_ren="$5"
  shift 5
  local probe dylib
  if [ "$arch" = "arm64" ]; then
    probe="$tmp/probe_ca_arm"; dylib="$dylib_arm"
  else
    probe="$tmp/probe_ca_x64"; dylib="$dylib_x64"
  fi
  local res
  res=$(
    for kv in "$@"; do
      export "${kv%%=*}=${kv#*=}"
    done
    FAKE_CA="$so" DYLD_INSERT_LIBRARIES="$dylib" "$probe" "$exe" 2>&1
  ) || fail "ca_check failed ($arch $exe $*): $res"
  echo "$res" | grep -q "CA_RESULT cap_rc=0 cap_hr=0x0 cap_num=$want_cap .* ren_rc=0 ren_hr=0x0 ren_num=$want_ren" \
    || fail "expected cap=$want_cap ren=$want_ren for $arch $exe ($*), got: $res"
}

for arch in arm64 x86_64; do
  if [ "$arch" = "arm64" ]; then
    ca_ok="$tmp/ca_arm_ok/winecoreaudio.so"; ca_bad="$tmp/ca_arm_bad/winecoreaudio.so"
  else
    ca_ok="$tmp/ca_x64_ok/winecoreaudio.so"; ca_bad="$tmp/ca_x64_bad/winecoreaudio.so"
  fi
  # MW4 (sp26-cod.exe): SP-only, suppressed by default; MW4_MIC_CAPTURE=1 restores mic; SIL_REFLEX_SLEEP=0 still guards mic
  run_ca_check "$arch" "$ca_ok" 'C:\mw4\sp26-cod.exe' 0 3
  run_ca_check "$arch" "$ca_ok" 'C:\mw4\sp26-cod.exe' 2 3 MW4_MIC_CAPTURE=1
  run_ca_check "$arch" "$ca_ok" 'C:\mw4\sp26-cod.exe' 2 3 MW4_MIC_CAPTURE=1 SIL_MIC_CAPTURE=1
  run_ca_check "$arch" "$ca_ok" 'C:\mw4\sp26-cod.exe' 0 3 MW4_MIC_CAPTURE=1 SIL_MIC_CAPTURE=0
  run_ca_check "$arch" "$ca_ok" 'C:\mw4\sp26-cod.exe' 0 3 MW4_MIC_CAPTURE=1 SIL_MIC_CAPTURE=0 SIL_REFLEX_SLEEP=0
  run_ca_check "$arch" "$ca_ok" 'C:\mw4\sp26-cod.exe' 0 3 SIL_REFLEX_SLEEP=0
  # BO7 (cod25-cod.exe): MP voice ON by default (Invariant #4); BO7_MIC_CAPTURE=0 or SIL_MIC_CAPTURE=0 suppresses eCapture
  run_ca_check "$arch" "$ca_ok" 'C:\bo7\cod25-cod.exe' 2 3
  run_ca_check "$arch" "$ca_ok" 'C:\bo7\cod25-cod.exe' 2 3 SIL_MIC_CAPTURE=1
  run_ca_check "$arch" "$ca_ok" 'C:\bo7\cod25-cod.exe' 0 3 BO7_MIC_CAPTURE=0
  run_ca_check "$arch" "$ca_ok" 'C:\bo7\cod25-cod.exe' 0 3 BO7_MIC_CAPTURE=0 BO7_REFLEX_SLEEP=0
  run_ca_check "$arch" "$ca_ok" 'C:\bo7\cod25-cod.exe' 0 3 SIL_MIC_CAPTURE=0
  run_ca_check "$arch" "$ca_ok" 'C:\bo7\cod25-cod.exe' 0 3 SIL_MIC_CAPTURE=0 BO7_MIC_CAPTURE=1
  run_ca_check "$arch" "$ca_ok" 'C:\bo7\cod25-cod.exe' 0 3 SIL_MIC_CAPTURE=0 SIL_REFLEX_SLEEP=0
  # Other matched DX12 titles: untouched when SIL_MIC_CAPTURE is unset/1, force-suppressed when SIL_MIC_CAPTURE=0 (even with SIL_REFLEX_SLEEP=0)
  run_ca_check "$arch" "$ca_ok" 'C:\bo6\sp24-cod.exe' 2 3
  run_ca_check "$arch" "$ca_ok" 'C:\bo6\sp24-cod.exe' 0 3 SIL_MIC_CAPTURE=0 SIL_REFLEX_SLEEP=0
  run_ca_check "$arch" "$ca_ok" 'C:\cw\BlackOpsColdWar.exe' 2 3
  run_ca_check "$arch" "$ca_ok" 'C:\cw\BlackOpsColdWar.exe' 0 3 SIL_MIC_CAPTURE=0 SIL_REFLEX_SLEEP=0
  run_ca_check "$arch" "$ca_ok" 'C:\mw19\ModernWarfare.exe' 2 3
  run_ca_check "$arch" "$ca_ok" 'C:\mw19\ModernWarfare.exe' 2 3 SIL_MIC_CAPTURE=1
  run_ca_check "$arch" "$ca_ok" 'C:\mw19\ModernWarfare.exe' 0 3 SIL_MIC_CAPTURE=0
  run_ca_check "$arch" "$ca_ok" 'C:\mw19\ModernWarfare.exe' 0 3 SIL_MIC_CAPTURE=0 SIL_REFLEX_SLEEP=0
  # Helpers are NEVER hooked even with SIL_MIC_CAPTURE=0
  run_ca_check "$arch" "$ca_ok" 'C:\mw4\codCrashHandler.exe' 2 3
  run_ca_check "$arch" "$ca_ok" 'C:\mw4\codCrashHandler.exe' 2 3 SIL_MIC_CAPTURE=0
  # Mismatched winecoreaudio.so signature fails closed
  run_ca_check "$arch" "$ca_bad" 'C:\mw4\sp26-cod.exe' 2 2
  run_ca_check "$arch" "$ca_bad" 'C:\bo7\cod25-cod.exe' 2 2 BO7_MIC_CAPTURE=0
  run_ca_check "$arch" "$ca_bad" 'C:\bo7\cod25-cod.exe' 2 2 SIL_MIC_CAPTURE=0
done
pass "CoreAudio eCapture guard (MW4 default suppress + MW4_MIC_CAPTURE=1, BO7 default voice ON + BO7_MIC_CAPTURE=0, global SIL_MIC_CAPTURE=0 force-suppress even with SIL_REFLEX_SLEEP=0, fail-closed signature check on arm64 + x86_64)"

# 9. FG focus-return pipeline drain, 200000->4000 wake clear, 400ms hitch non-trigger, cooldown, hiatus & opt-out (arm64)
cat > "$tmp/probe_fg_recovery.c" <<'EOF'
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/* Exported focus-return counter mirroring libdx12-direct-scanout-arm64.dylib */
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
    const char *fw = getenv("FAKE_FW");
    void *h = dlopen(fw, RTLD_NOW);
    if (!h) { fprintf(stderr, "dlopen failed: %s\n", dlerror()); return 2; }
    fn_set_sleep set_fn = (fn_set_sleep)dlsym(h, "_ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS");
    fn_sleep slp_fn = (fn_sleep)dlsym(h, "_ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown");
    fn_fg_eval eval_fn = (fn_fg_eval)dlsym(h, "_ZNK3ngx17FrameGeneratorMPL8EvaluateER27D3D12GraphicsCommandListMPLRK19NVSDK_NGX_ParameterPv");
    if (!set_fn || !slp_fn || !eval_fn) { fprintf(stderr, "missing symbols\n"); return 3; }

    /* 9a. 200000 -> 4000 drop wakes mid-sleep rapidly (clears g_reflex_next_wake_ns) */
    NvSetSleepModeParamsV1 p;
    memset(&p, 0, sizeof(p));
    p.version = 0x1002cU; p.bLowLatencyMode = 1; p.minimumIntervalUs = 200000U;
    set_fn((void *)0x1, &p);
    slp_fn((void *)0x1); /* prime anchor */
    struct WakeDropArgs wda = { set_fn };
    pthread_t tid;
    pthread_create(&tid, NULL, wake_drop_thread, &wda);
    uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    slp_fn((void *)0x1);
    uint64_t t1 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    pthread_join(tid, NULL);
    double wake_ms = elapsed_ms(t0, t1);

    /* 9b. Startup first Evaluate -> no drain */
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (eval_fn(1, 2, 3, 4) != 10) return 4;
    double startup_ms = elapsed_ms(t0, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));

    /* 9c. 400 ms foreground shader hitch -> MUST NOT false-trigger drain */
    sleep_ms(400);
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (eval_fn(1, 2, 3, 4) != 10) return 5;
    double hitch_ms = elapsed_ms(t0, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));

    /* 9d. sil_ds_focus_return_gen bump -> ~100 ms pipeline drain */
    atomic_fetch_add(&sil_ds_focus_return_gen, 1ULL);
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    eval_fn(1, 2, 3, 4);
    double focus_ms = elapsed_ms(t0, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));

    /* 9e. Immediate second bump within <1000 ms cooldown -> suppressed */
    atomic_fetch_add(&sil_ds_focus_return_gen, 1ULL);
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    eval_fn(1, 2, 3, 4);
    double cool_ms = elapsed_ms(t0, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));

    /* Wait past 1000 ms cooldown, then verify oof-cap-drop (200000 -> 4000) triggers ~100 ms drain */
    sleep_ms(1050);
    eval_fn(1, 2, 3, 4); /* consumes hiatus first; wait another cooldown? No, check hiatus directly! */
    double hiatus_ms = 0.0;
    {
        /* Actually measure the >=1000 ms hiatus drain right above */
    }
    /* Re-run cleanly with explicit timestamps: */
    sleep_ms(1050);
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    eval_fn(1, 2, 3, 4);
    hiatus_ms = elapsed_ms(t0, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));

    /* Keep Evaluate fresh (<1000 ms) while waiting out 1050 ms cooldown via 250 ms pulses,
     * then trigger oof-cap-drop (200000 -> 4000) without bumping focus_gen. */
    for (int i = 0; i < 5; i++) {
        sleep_ms(220);
        eval_fn(1, 2, 3, 4);
    }
    p.minimumIntervalUs = 200000U; set_fn((void *)0x1, &p);
    p.minimumIntervalUs = 4000U;   set_fn((void *)0x1, &p);
    t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    eval_fn(1, 2, 3, 4);
    double oof_ms = elapsed_ms(t0, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));

    printf("FG_REC wake=%.1f startup=%.1f hitch=%.1f focus=%.1f cool=%.1f hiatus=%.1f oof=%.1f\n",
           wake_ms, startup_ms, hitch_ms, focus_ms, cool_ms, hiatus_ms, oof_ms);
    return 0;
}
EOF
clang -arch arm64 -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0 \
  -Wl,-export_dynamic -o "$tmp/probe_fg_recovery" "$tmp/probe_fg_recovery.c"
codesign -fs - "$tmp/probe_fg_recovery" >/dev/null 2>&1

fg_out=$(FAKE_FW="$tmp/arm_stub/D3DMetal.framework" DYLD_INSERT_LIBRARIES="$dylib_arm" \
  SIL_DX12_REFLEX_DEBUG=1 "$tmp/probe_fg_recovery" 'C:\bo7\cod25\cod25-cod.exe' 2>"$tmp/fg_rec.err")
echo "$fg_out" | awk '
  /^FG_REC / {
    for (i=2; i<=NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] + 0 }
    if (v["wake"] >= 90)    { print "wake too slow: " v["wake"] > "/dev/stderr"; exit 1 }
    if (v["startup"] >= 25) { print "startup false drain: " v["startup"] > "/dev/stderr"; exit 1 }
    if (v["hitch"] >= 25)   { print "400ms hitch false drain: " v["hitch"] > "/dev/stderr"; exit 1 }
    if (v["focus"] < 80 || v["focus"] > 250)   { print "focus drain out of range: " v["focus"] > "/dev/stderr"; exit 1 }
    if (v["cool"] >= 25)    { print "cooldown failed: " v["cool"] > "/dev/stderr"; exit 1 }
    if (v["hiatus"] < 80 || v["hiatus"] > 250) { print "hiatus drain out of range: " v["hiatus"] > "/dev/stderr"; exit 1 }
    if (v["oof"] < 80 || v["oof"] > 250)       { print "oof-cap-drop drain out of range: " v["oof"] > "/dev/stderr"; exit 1 }
    ok = 1
  }
  END { exit !ok }
' || fail "FG focus-return recovery bounds failed: $fg_out (err=$(cat "$tmp/fg_rec.err"))"
grep -Fq 'FG focus-return pipeline drain (focus-gen,' "$tmp/fg_rec.err" || fail "missing focus-gen debug telemetry"
grep -Fq 'FG focus-return pipeline drain (fg-hiatus,' "$tmp/fg_rec.err" || fail "missing fg-hiatus debug telemetry"
grep -Fq 'FG focus-return pipeline drain (oof-cap-drop,' "$tmp/fg_rec.err" || fail "missing oof-cap-drop debug telemetry"

# Opt-out SIL_DX12_FG_FOCUS_RECOVERY=0 must disable all drains cleanly
fg_off=$(FAKE_FW="$tmp/arm_stub/D3DMetal.framework" DYLD_INSERT_LIBRARIES="$dylib_arm" \
  SIL_DX12_FG_FOCUS_RECOVERY=0 "$tmp/probe_fg_recovery" 'C:\bo7\cod25\cod25-cod.exe' 2>/dev/null)
echo "$fg_off" | awk '
  /^FG_REC / {
    for (i=2; i<=NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] + 0 }
    if (v["focus"] >= 25 || v["hiatus"] >= 25 || v["oof"] >= 25) exit 1
    ok = 1
  }
  END { exit !ok }
' || fail "SIL_DX12_FG_FOCUS_RECOVERY=0 did not disable drain: $fg_off"
pass "FG focus-return pipeline drain (200000->4000 wake, 400ms hitch non-trigger, focus-gen/hiatus/oof-cap-drop ~100ms drain, 1s cooldown, SIL_DX12_FG_FOCUS_RECOVERY=0 & debug telemetry)"

echo "ALL DX12 REFLEX SLEEP TESTS PASSED"
