#!/bin/bash
# Offline unit & fail-closed verification for shared DX12 Metal 4 Optimizer
# interposer (libdx12-metal4-opt-arm64.dylib).
# Never launches any game or modifies user profiles / /Applications.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-$root/kit}
src_c="$root/kit/tools/dx12-metal4-opt-arm64.c"
src_s="$root/kit/tools/dx12-metal4-opt-arm64.S"

[ -f "$src_c" ] && [ -f "$src_s" ] || { echo "FAIL: missing dx12-metal4-opt sources" >&2; exit 1; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/sil-dx12-m4opt.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# 1. Build (or test staged dist) dylib with exact build-app.sh flags & static release gates
dylib="$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
if [ ! -f "$dylib" ]; then
  dylib="$tmp/libdx12-metal4-opt-arm64.dylib"
  clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
    -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
    -install_name "@rpath/libdx12-metal4-opt-arm64.dylib" \
    -o "$dylib" "$src_c" "$src_s"
  codesign -fs - "$dylib" >/dev/null 2>&1
fi

test "$(/usr/bin/lipo -archs "$dylib")" = "arm64"
install_name=$(/usr/bin/otool -D "$dylib" | tail -n +2 | tr -d '[:space:]')
test "$install_name" = "@rpath/libdx12-metal4-opt-arm64.dylib"
minos=$(/usr/bin/otool -l "$dylib" | awk '/LC_BUILD_VERSION/{f=1} f && /minos /{print $2; exit}')
test "$minos" = "15.0"
/usr/bin/codesign --verify --strict "$dylib"

# Pure static W^X check: zero mmap / mprotect / MAP_JIT imports
if /usr/bin/nm -u "$dylib" | grep -qE '_(mmap|mprotect|pthread_jit_write_protect_np)\b'; then
  echo "FAIL: forbidden dynamic JIT/mmap/mprotect import in $dylib" >&2
  exit 1
fi
if /usr/bin/strings -a "$dylib" | grep -Fq "$HOME/"; then
  echo "FAIL: leaked host HOME path in $dylib" >&2
  exit 1
fi
echo "PASS  libdx12-metal4-opt-arm64.dylib binary gates (arm64, minos 15.0, @rpath, strict codesign, pure static W^X, zero HOME leak)"

# 2. Build synthetic mock libmetalirconverter.dylib (exact 23-word compat + 4 2-word setters)
mkdir -p "$tmp/good" "$tmp/bad_ir" "$tmp/bad_d3dm" "$tmp/good/D3DMetal.framework" "$tmp/bad_d3dm/D3DMetal.framework"

cat > "$tmp/mock_ir.S" <<'EOF'
.section __DATA,__const
.p2align 3
_ir_shifts:
    .short -1, -5, -2, -3

.text
.p2align 4
.globl _IRCompilerSetCompatibilityFlags
_IRCompilerSetCompatibilityFlags:
    .long 0x12000028 // and  w8, w1, #0x1
    .long 0x39019008 // strb w8, [x0, #0x64]
    .long 0x53061828 // ubfx w8, w1, #6, #1
    .long 0x39028008 // strb w8, [x0, #0xa0]
    .long 0x0e020c20 // dup.4h v0, w1
    .long 0x2f07b7e0 // bic.4h v0, #0xff, lsl #8
    adrp x8, _ir_shifts@PAGE
    ldr  d1, [x8, _ir_shifts@PAGEOFF]
    .long 0x2e614400 // ushl.4h v0, v0, v1
    .long 0x2f0797c0 // bic.4h v0, #0xfe
    .long 0x0e001800 // uzp1.8b v0, v0, v0
    .long 0xbc065000 // stur s0, [x0, #0x65]
    .long 0x53041028 // ubfx w8, w1, #4, #1
    .long 0x3901a408 // strb w8, [x0, #0x69]
    .long 0x53071c28 // ubfx w8, w1, #7, #1
    .long 0x3901a808 // strb w8, [x0, #0x6a]
    .long 0x53082028 // ubfx w8, w1, #8, #1
    .long 0x3901ac08 // strb w8, [x0, #0x6b]
    .long 0x53092428 // ubfx w8, w1, #9, #1
    .long 0x3901b008 // strb w8, [x0, #0x6c]
    .long 0x530a2828 // ubfx w8, w1, #10, #1
    .long 0x3901b408 // strb w8, [x0, #0x6d]
    .long 0xd65f03c0 // ret

.p2align 2
.globl __Z37IRCompilerFlushFragmentColorNanToZeroP10IRCompilerb
__Z37IRCompilerFlushFragmentColorNanToZeroP10IRCompilerb:
    .long 0x39026c01 // strb w1, [x0, #0x9b]
    .long 0xd65f03c0 // ret

.p2align 2
.globl __Z36IRCompilerReduceLargeSinCosArgumentsP10IRCompilerb
__Z36IRCompilerReduceLargeSinCosArgumentsP10IRCompilerb:
    .long 0x39027001 // strb w1, [x0, #0x9c]
    .long 0xd65f03c0 // ret

.p2align 2
.globl __Z33IRCompilerSupportGloballyCoherentP10IRCompilerb
__Z33IRCompilerSupportGloballyCoherentP10IRCompilerb:
    .long 0x39027401 // strb w1, [x0, #0x9d]
    .long 0xd65f03c0 // ret

.p2align 2
.globl __Z38IRCompilerSupportUnAlignedTypedBuffersP10IRCompilerb
__Z38IRCompilerSupportUnAlignedTypedBuffersP10IRCompilerb:
    .long 0x39027801 // strb w1, [x0, #0x9e]
    .long 0xd65f03c0 // ret

.p2align 2
.globl __Z27IRCompilerPatchFloatToUnormP10IRCompilerb
__Z27IRCompilerPatchFloatToUnormP10IRCompilerb:
    .long 0x39028401 // strb w1, [x0, #0xa1]
    .long 0xd65f03c0 // ret
EOF
clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -install_name "@rpath/libmetalirconverter.dylib" \
  -o "$tmp/good/libmetalirconverter.dylib" "$tmp/mock_ir.S"
codesign -fs - "$tmp/good/libmetalirconverter.dylib" >/dev/null 2>&1

cat > "$tmp/mock_ir_bad.S" <<'EOF'
.text
.p2align 2
.globl _IRCompilerSetCompatibilityFlags
_IRCompilerSetCompatibilityFlags:
    nop
    nop
    nop
    ret
EOF
clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -install_name "@rpath/libmetalirconverter.dylib" \
  -o "$tmp/bad_ir/libmetalirconverter.dylib" "$tmp/mock_ir_bad.S"
codesign -fs - "$tmp/bad_ir/libmetalirconverter.dylib" >/dev/null 2>&1

# 3. Synthetic D3DMetal.framework (exact CompileAndLinkStage 4-word prologue + ngx::reactiveMaskMode 20-word body)
cat > "$tmp/mock_d3dm.S" <<'EOF'
.section __DATA,__data
.p2align 3
_mock_rm_once:
    .byte 1
    .space 7
_mock_rm_val:
    .long 2

.text
.p2align 4
.globl __ZN14D3DMStageCache19CompileAndLinkStageEP10IRCompilerRK18D3DMShaderBytecodeRK17D3DMRootSignature13IRShaderStageNSt3__16vectorINS9_12basic_stringIcNS9_11char_traitsIcEENS9_9allocatorIcEEEENSE_ISG_EEEE
__ZN14D3DMStageCache19CompileAndLinkStageEP10IRCompilerRK18D3DMShaderBytecodeRK17D3DMRootSignature13IRShaderStageNSt3__16vectorINS9_12basic_stringIcNS9_11char_traitsIcEENS9_9allocatorIcEEEENSE_ISG_EEEE:
    .long 0xd10283ff // sub sp, sp, #0xa0
    .long 0xa90567fa // stp x26, x25, [sp, #0x50]
    .long 0xa9065ff8 // stp x24, x23, [sp, #0x60]
    .long 0xa90757f6 // stp x22, x21, [sp, #0x70]
    /* Return packed bytes from IRCompiler (x1): bc(+0x64) | (nan<<8) | (uat<<16) | (rsc<<24) */
    ldrb w0, [x1, #0x64]
    ldrb w9, [x1, #0x66]
    orr  w0, w0, w9, lsl #8
    ldrb w9, [x1, #0x9e]
    orr  w0, w0, w9, lsl #16
    ldrb w9, [x1, #0x9c]
    orr  w0, w0, w9, lsl #24
    ldp  x22, x21, [sp, #0x70]
    ldp  x24, x23, [sp, #0x60]
    ldp  x26, x25, [sp, #0x50]
    add  sp, sp, #0xa0
    ret

.p2align 4
.globl __ZN3ngx16reactiveMaskModeEv
__ZN3ngx16reactiveMaskModeEv:
    .long 0xa9be4ff4 // stp    x20, x19, [sp, #-0x20]!
    .long 0xa9017bfd // stp    x29, x30, [sp, #0x10]
    adrp x8, _mock_rm_once@PAGE
    add  x8, x8, _mock_rm_once@PAGEOFF
    .long 0x38bfc108 // ldaprb w8, [x8]
    adrp x19, _mock_rm_val@PAGE
    .long 0x360000a8 // tbz    w8, #0, +0x14
    ldr  w0, [x19, _mock_rm_val@PAGEOFF]
    .long 0xa9417bfd // ldp    x29, x30, [sp, #0x10]
    .long 0xa8c24ff4 // ldp    x20, x19, [sp], #0x20
    .long 0xd65f03c0 // ret
    .long 0x90001320
    .long 0x911f2000
    .long 0x94039ed5
    .long 0x34ffff20
    .long 0x52834020 // mov w0, #0x1a01
    .long 0x97f92183
    .long 0x52800048 // mov w8, #0x2
    .long 0x7100001f // cmp w0, #0x0
    .long 0x1a9f1108 // csel w8, w8, wzr, ne
    mov  w0, #2
    ldp  x29, x30, [sp, #0x10]
    ldp  x20, x19, [sp], #0x20
    ret

// Hook 5 synthetic D3DMetal targets (exact GPTK 4.0b4 prologues & +0x44 layout)
.p2align 4
.globl __ZN11DXGIAdapterC1EP11DXGIFactoryPU19objcproto9MTLDevice11objc_object
__ZN11DXGIAdapterC1EP11DXGIFactoryPU19objcproto9MTLDevice11objc_object:
    .long 0xd10203ff // sub sp, sp, #0x80
    .long 0xa9026ffc // stp x28, x27, [sp, #0x20]
    .long 0xa90367fa // stp x26, x25, [sp, #0x30]
    .long 0xa9045ff8 // stp x24, x23, [sp, #0x40]
    .long 0xa90557f6 // stp x22, x21, [sp, #0x50]
    .long 0xa9064ff4 // stp x20, x19, [sp, #0x60]
    movz x8, #0x3, lsl #32   // 12 GiB default
    cbz  x1, 1f
    mov  x8, x1
1:  str  x8, [x0, #0x1c0]
    str  x8, [x0, #0x1d0]
    ldp  x20, x19, [sp, #0x60]
    ldp  x22, x21, [sp, #0x50]
    ldp  x24, x23, [sp, #0x40]
    ldp  x26, x25, [sp, #0x30]
    ldp  x28, x27, [sp, #0x20]
    add  sp, sp, #0x80
    ret

.p2align 4
.globl __ZN11DXGIAdapterC2EP11DXGIFactoryPU19objcproto9MTLDevice11objc_object
__ZN11DXGIAdapterC2EP11DXGIFactoryPU19objcproto9MTLDevice11objc_object:
    .long 0xd101c3ff // sub sp, sp, #0x70
    .long 0xa90267fa // stp x26, x25, [sp, #0x20]
    .long 0xa9035ff8 // stp x24, x23, [sp, #0x30]
    .long 0xa90457f6 // stp x22, x21, [sp, #0x40]
    .long 0xa9054ff4 // stp x20, x19, [sp, #0x50]
    .long 0xa9067bfd // stp x29, x30, [sp, #0x60]
    movz x8, #0x3, lsl #32   // 12 GiB default
    cbz  x1, 1f
    mov  x8, x1
1:  str  x8, [x0, #0x1c0]
    str  x8, [x0, #0x1d0]
    ldp  x29, x30, [sp, #0x60]
    ldp  x20, x19, [sp, #0x50]
    ldp  x22, x21, [sp, #0x40]
    ldp  x24, x23, [sp, #0x30]
    ldp  x26, x25, [sp, #0x20]
    add  sp, sp, #0x70
    ret

.p2align 4
.globl __ZN11DXGIAdapter20QueryVideoMemoryInfoEj25DXGI_MEMORY_SEGMENT_GROUPP28DXGI_QUERY_VIDEO_MEMORY_INFO
__ZN11DXGIAdapter20QueryVideoMemoryInfoEj25DXGI_MEMORY_SEGMENT_GROUPP28DXGI_QUERY_VIDEO_MEMORY_INFO:
    .long 0xf81c0ff2 // 0x00: str x18, [sp, #-0x40]!
    .long 0xa90157f6 // 0x04: stp x22, x21, [sp, #0x10]
    .long 0xa9024ff4 // 0x08: stp x20, x19, [sp, #0x20]
    .long 0xa9037bfd // 0x0c: stp x29, x30, [sp, #0x30]
    .long 0xaa0003f5 // 0x10: mov x21, x0
    .long 0x52800ae0 // 0x14: mov w0, #0x57
    .rept 11
        nop
    .endr
    .long 0x7100005f // 0x44: cmp w2, #0x0
    .long 0x52803a08 // 0x48: mov w8, #0x1d0
    .long 0x52803809 // 0x4c: mov w9, #0x1c0
    .long 0x9a880128 // 0x50: csel x8, x9, x8, eq
    .long 0xf8686ab6 // 0x54: ldr x22, [x21, x8]
    str  x22, [x3]
    movz x8, #0x8000, lsl #16 // 2 GiB current usage
    str  x8, [x3, #0x8]
    lsr  x9, x22, #1
    str  x9, [x3, #0x10]
    movz x8, #0x1000, lsl #16 // 256 MiB current reservation
    str  x8, [x3, #0x18]
    mov  w0, #0
    ldp  x29, x30, [sp, #0x30]
    ldp  x20, x19, [sp, #0x20]
    ldp  x22, x21, [sp, #0x10]
    ldr  x18, [sp], #0x40
    ret

.p2align 4
.globl __ZN5nvapi33NvAPI_D3D12_QueryCpuVisibleVidmemEP12ID3D12DevicePyS2_
__ZN5nvapi33NvAPI_D3D12_QueryCpuVisibleVidmemEP12ID3D12DevicePyS2_:
    .long 0xd10143ff // 0x00: sub sp, sp, #0x50
    .long 0xf9000bf2 // 0x04: str x18, [sp, #0x10]
    .long 0xa90257f6 // 0x08: stp x22, x21, [sp, #0x20]
    .long 0xa9034ff4 // 0x0c: stp x20, x19, [sp, #0x30]
    .long 0xa9047bfd // 0x10: stp x29, x30, [sp, #0x40]
    .long 0xb4000260 // 0x14: cbz x0, +0x4c (0x60)
    movz x8, #0x3, lsl #32    // 0x18: 12 GiB total
    cbz  x1, 1f               // 0x1c
    str  x8, [x1]             // 0x20
1:  movz x9, #0x2, lsl #32    // 0x24
    movk x9, #0x8000, lsl #16 // 0x28: 10 GiB free (2 GiB used)
    cbz  x2, 2f               // 0x2c
    str  x9, [x2]             // 0x30
2:  mov  w0, #0               // 0x34
    b    3f                   // 0x38
    .rept 9
        nop
    .endr
    mov  w0, #-1              // 0x60
3:  ldp  x29, x30, [sp, #0x40]
    ldp  x20, x19, [sp, #0x30]
    ldp  x22, x21, [sp, #0x20]
    ldr  x18, [sp, #0x10]
    add  sp, sp, #0x50
    ret
EOF
clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -install_name "@rpath/D3DMetal.framework/D3DMetal" \
  -o "$tmp/good/D3DMetal.framework/D3DMetal" "$tmp/mock_d3dm.S"
codesign -fs - "$tmp/good/D3DMetal.framework/D3DMetal" >/dev/null 2>&1

cat > "$tmp/mock_d3dm_bad.S" <<'EOF'
.text
.p2align 4
.globl __ZN14D3DMStageCache19CompileAndLinkStageEP10IRCompilerRK18D3DMShaderBytecodeRK17D3DMRootSignature13IRShaderStageNSt3__16vectorINS9_12basic_stringIcNS9_11char_traitsIcEENS9_9allocatorIcEEEENSE_ISG_EEEE
__ZN14D3DMStageCache19CompileAndLinkStageEP10IRCompilerRK18D3DMShaderBytecodeRK17D3DMRootSignature13IRShaderStageNSt3__16vectorINS9_12basic_stringIcNS9_11char_traitsIcEENS9_9allocatorIcEEEENSE_ISG_EEEE:
    nop
    nop
    nop
    mov w0, #0x55
    ret

.p2align 4
.globl __ZN3ngx16reactiveMaskModeEv
__ZN3ngx16reactiveMaskModeEv:
    mov w0, #7
    ret

.p2align 4
.globl __ZN11DXGIAdapter20QueryVideoMemoryInfoEj25DXGI_MEMORY_SEGMENT_GROUPP28DXGI_QUERY_VIDEO_MEMORY_INFO
__ZN11DXGIAdapter20QueryVideoMemoryInfoEj25DXGI_MEMORY_SEGMENT_GROUPP28DXGI_QUERY_VIDEO_MEMORY_INFO:
    mov w0, #-1
    ret

.p2align 4
.globl __ZN5nvapi33NvAPI_D3D12_QueryCpuVisibleVidmemEP12ID3D12DevicePyS2_
__ZN5nvapi33NvAPI_D3D12_QueryCpuVisibleVidmemEP12ID3D12DevicePyS2_:
    mov w0, #-1
    ret
EOF
clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -install_name "@rpath/D3DMetal.framework/D3DMetal" \
  -o "$tmp/bad_d3dm/D3DMetal.framework/D3DMetal" "$tmp/mock_d3dm_bad.S"
codesign -fs - "$tmp/bad_d3dm/D3DMetal.framework/D3DMetal" >/dev/null 2>&1

# 4. Mock winemac.so, ntdll.so, libcrossarchitecture.so, and MW4 yield sentinel dylib
cat > "$tmp/mock_winemac.c" <<'EOF'
#include <pthread.h>
#include <stdint.h>
pthread_mutex_t g_mock_win_data_mutex;
void *g_mock_win_data_buf[8];
int g_mock_hide_calls = 0;

__attribute__((constructor))
static void init_mock_wm_mutex(void) {
    pthread_mutexattr_t attr;
    pthread_mutexattr_init(&attr);
    pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(&g_mock_win_data_mutex, &attr);
    pthread_mutexattr_destroy(&attr);
}
void *get_win_data(void *hwnd) {
    (void)hwnd;
    pthread_mutex_lock(&g_mock_win_data_mutex);
    return (void *)g_mock_win_data_buf;
}
void macdrv_set_view_hidden(void *view, int hidden) {
    if (view && hidden == 1) g_mock_hide_calls++;
}
__asm__(
    ".text\n"
    ".p2align 4\n"
    ".globl _release_win_data\n"
    "_release_win_data:\n"
    "    cbz x0, 1f\n"
    "    adrp x0, _g_mock_win_data_mutex@PAGE\n"
    "    add  x0, x0, _g_mock_win_data_mutex@PAGEOFF\n"
    "    b    _pthread_mutex_unlock\n"
    "1:  ret\n"
    ".p2align 4\n"
    ".globl _mock_macdrv_surface_flush\n"
    "_mock_macdrv_surface_flush:\n"
    "    stp x29, x30, [sp, #-32]!\n"
    "    mov x29, sp\n"
    "    str x19, [sp, #16]\n"
    "    bl  _get_win_data\n"
    "    cbz x0, Ldone\n"
    "    ldr x8, [x0, #0x10]\n"
    "    cbz x8, Lrel\n"
    "    mov x19, x0\n"
    "    mov x0, x8\n"
    "    mov w1, #1\n"
    "    bl  _macdrv_set_view_hidden\n"
    "    mov x0, x19\n"
    "    str xzr, [x19, #0x10]\n"
    "Lrel:\n"
    "    bl  _release_win_data\n"
    "Ldone:\n"
    "    mov w0, #1\n"
    "    ldr x19, [sp, #16]\n"
    "    ldp x29, x30, [sp], #32\n"
    "    ret\n"
);
EOF
clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 -o "$tmp/winemac.so" "$tmp/mock_winemac.c"
codesign -fs - "$tmp/winemac.so" >/dev/null 2>&1

cat > "$tmp/mock_ntdll.S" <<'EOF'
.text
.p2align 4
.globl _is_emulated_code
_is_emulated_code:
    mov w0, #1
    ret
.p2align 4
.globl _usr1_handler
_usr1_handler:
    sub sp, sp, #0x60
    nop
    nop
    nop
    stp x20, x19, [sp, #0x40]
    stp x29, x30, [sp, #0x50]
    add x29, sp, #0x50
    bl  _restore_context
    ldp x29, x30, [sp, #0x50]
    ldp x20, x19, [sp, #0x40]
    add sp, sp, #0x60
    ret
.p2align 4
.globl _restore_context
_restore_context:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    nop
    nop
    nop
    nop
    nop
    ldr x0, [x1, #0x108]
    bl  _is_emulated_code
    ldr x8, [x21, #0x100]
    cbz w0, Ldirect
    mov w0, #0xEE
    ldp x29, x30, [sp], #32
    ret
Ldirect:
    mov w0, #0xDD
    ldp x29, x30, [sp], #32
    ret
EOF
clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 -o "$tmp/ntdll.so" "$tmp/mock_ntdll.S"
codesign -fs - "$tmp/ntdll.so" >/dev/null 2>&1

cat > "$tmp/mock_libca.S" <<'EOF'
.text
.p2align 4
.globl _mock_libca_park
_mock_libca_park:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    blr x8
    ldr x8, [x21, #0x1788]
    cbz x8, 1f
    strb w24, [x8]
1:
    ldp x29, x30, [sp], #32
    ret
EOF
clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 -o "$tmp/libcrossarchitecture.so" "$tmp/mock_libca.S"
codesign -fs - "$tmp/libcrossarchitecture.so" >/dev/null 2>&1

cat > "$tmp/mock_mw4_sentinel.c" <<'EOF'
#include <stdatomic.h>
__attribute__((visibility("default"))) atomic_int g_mw4_rt_stage_bc_patched = 1;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_reactive_patched = 1;
EOF
clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 -o "$tmp/libmw4-sentinel.dylib" "$tmp/mock_mw4_sentinel.c"
codesign -fs - "$tmp/libmw4-sentinel.dylib" >/dev/null 2>&1

# 5. Build generic probe executable (neutral basename `m4opt_probe`, so argv controls targeting)
cat > "$tmp/m4opt_probe.c" <<'EOF'
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef uint32_t (*fn_compile)(void *, void *, void *, void *, uint32_t, void *);
typedef int      (*fn_reactive)(void);
typedef int      (*fn_flush)(void *);
typedef int      (*fn_verify4)(const uint32_t[4], const uint32_t[4]);
typedef int      (*fn_verify2)(const uint32_t[2], const uint32_t[2]);
typedef int      (*fn_verify_ct)(const uint32_t[11]);
typedef int      (*fn_verify_rm)(const uint32_t[20]);
typedef struct {
    uint64_t budget;
    uint64_t current_usage;
    uint64_t available_for_reservation;
    uint64_t current_reservation;
} test_vram_info_t;
typedef void    *(*fn_dxgi_ctor)(void *, uint64_t, void *);
typedef int32_t  (*fn_dxgi_qvmi)(void *, uint32_t, uint32_t, test_vram_info_t *);
typedef int32_t  (*fn_nvapi_vm)(void *, uint64_t *, uint64_t *);
typedef void    *(*fn_clamp_adapter)(void *);
typedef int32_t  (*fn_post_qvmi)(void *, uint32_t, test_vram_info_t *, int32_t);
typedef int32_t  (*fn_post_nvapi)(uint64_t *, uint64_t *, int32_t);

struct HolderArgs {
    pthread_mutex_t *mtx;
    atomic_int locked;
    atomic_int release;
};

static void *holder_thread(void *arg) {
    struct HolderArgs *a = (struct HolderArgs *)arg;
    pthread_mutex_lock(a->mtx);
    atomic_store(&a->locked, 1);
    while (!atomic_load(&a->release)) {
        struct timespec ts = { 0, 1000000 };
        nanosleep(&ts, NULL);
    }
    pthread_mutex_unlock(a->mtx);
    return NULL;
}

int main(int argc, char **argv) {
    (void)argc; (void)argv;
    const char *ir_path   = getenv("TEST_IR_PATH");
    const char *d3dm_path = getenv("TEST_D3DM_PATH");
    const char *wine_dir  = getenv("TEST_WINE_DIR");
    const char *mode      = getenv("TEST_MODE");
    if (!mode) mode = "inspect";

    void *hir = NULL, *hd3 = NULL, *hwm = NULL, *hnt = NULL, *hca = NULL;
    if (ir_path && ir_path[0]) {
        hir = dlopen(ir_path, RTLD_NOW | RTLD_GLOBAL);
        if (!hir) { fprintf(stderr, "dlopen ir failed: %s\n", dlerror()); return 2; }
    }
    if (d3dm_path && d3dm_path[0]) {
        hd3 = dlopen(d3dm_path, RTLD_NOW | RTLD_GLOBAL);
        if (!hd3) { fprintf(stderr, "dlopen d3dm failed: %s\n", dlerror()); return 3; }
    }
    if (wine_dir && wine_dir[0]) {
        char buf[1024];
        snprintf(buf, sizeof(buf), "%s/winemac.so", wine_dir);
        hwm = dlopen(buf, RTLD_NOW | RTLD_GLOBAL);
        snprintf(buf, sizeof(buf), "%s/ntdll.so", wine_dir);
        hnt = dlopen(buf, RTLD_NOW | RTLD_GLOBAL);
        snprintf(buf, sizeof(buf), "%s/libcrossarchitecture.so", wine_dir);
        hca = dlopen(buf, RTLD_NOW | RTLD_GLOBAL);
        if (!hwm || !hnt || !hca) { fprintf(stderr, "dlopen wine mocks failed\n"); return 4; }
    }

    atomic_int *p_bc  = (atomic_int *)dlsym(RTLD_DEFAULT, "g_sil_m4_stage_bc_patched");
    atomic_int *p_ffv = (atomic_int *)dlsym(RTLD_DEFAULT, "g_sil_m4_ir_ffn_verified");
    atomic_int *p_rmp = (atomic_int *)dlsym(RTLD_DEFAULT, "g_sil_m4_reactive_patched");
    atomic_int *p_wm  = (atomic_int *)dlsym(RTLD_DEFAULT, "g_sil_m4_wm_flush_patched");
    atomic_int *p_rc  = (atomic_int *)dlsym(RTLD_DEFAULT, "g_sil_m4_ntdll_rc_patched");
    atomic_int *p_vc  = (atomic_int *)dlsym(RTLD_DEFAULT, "g_sil_m4_vram_cap_patched");
    atomic_int *p_nv  = (atomic_int *)dlsym(RTLD_DEFAULT, "g_sil_m4_nvapi_vidmem_patched");
    atomic_int *p_po  = (atomic_int *)dlsym(RTLD_DEFAULT, "g_sil_m4_vram_pressure_override");
    uint64_t *p_vb    = (uint64_t *)dlsym(RTLD_DEFAULT, "g_sil_m4_vram_budget_bytes");
    uint64_t *p_vs    = (uint64_t *)dlsym(RTLD_DEFAULT, "g_sil_m4_vram_shared_bytes");
    int *p_wm_en      = (int *)dlsym(RTLD_DEFAULT, "g_sil_m4_wm_flush_enabled");
    int *p_sig_en     = (int *)dlsym(RTLD_DEFAULT, "g_sil_m4_sigusr1_enabled");
    uint32_t *p_mask  = (uint32_t *)dlsym(RTLD_DEFAULT, "g_sil_m4_stage_bc_mask");
    int *p_rm_val     = (int *)dlsym(RTLD_DEFAULT, "g_sil_m4_reactive_mode");
    int *p_ffn_val    = (int *)dlsym(RTLD_DEFAULT, "g_sil_m4_ir_flush_frag_nan");
    if (!p_bc || !p_ffv || !p_rmp || !p_wm || !p_rc || !p_vc || !p_nv || !p_po || !p_vb || !p_vs ||
        !p_wm_en || !p_sig_en || !p_mask || !p_rm_val || !p_ffn_val) {
        fprintf(stderr, "missing exported symbols\n");
        return 5;
    }

    int rm_ret = -99;
    if (hd3) {
        fn_reactive fn_rm = (fn_reactive)dlsym(hd3, "_ZN3ngx16reactiveMaskModeEv");
        if (fn_rm) rm_ret = fn_rm();
    }

    if (strcmp(mode, "full") == 0 || strcmp(mode, "ir_only") == 0) {
        fn_compile fn_c = (fn_compile)dlsym(
            hd3,
            "_ZN14D3DMStageCache19CompileAndLinkStageEP10IRCompilerRK18D3DMShaderBytecode"
            "RK17D3DMRootSignature13IRShaderStageNSt3__16vectorINS9_12basic_stringIcNS9_11"
            "char_traitsIcEENS9_9allocatorIcEEEENSE_ISG_EEEE");
        if (!fn_c) { fprintf(stderr, "missing CompileAndLinkStage\n"); return 6; }

        int bc_untouched = (strcmp(mode, "ir_only") == 0);
        uint8_t comp[0x100];
        uint32_t want_mask = *p_mask;
        for (uint32_t st = 1; st <= 8; st++) {
            memset(comp, 0xaa, sizeof(comp));
            uint8_t init_bc = bc_untouched ? (uint8_t)(st & 1U) : ((want_mask & (1U << st)) ? 0U : 1U);
            uint8_t init_ffn = (*p_ffn_val >= 0) ? (uint8_t)(!*p_ffn_val) : (uint8_t)((st + 1U) & 1U);
            comp[0x64] = init_bc;
            comp[0x66] = 0U;
            comp[0x9b] = init_ffn;
            comp[0x9c] = 0U;
            comp[0x9d] = 1U;
            comp[0x9e] = 1U;
            comp[0xa1] = 1U;
            comp[0x6a] = comp[0x6b] = comp[0x6c] = comp[0x6d] = 1U;

            uint32_t packed = fn_c(NULL, comp, NULL, NULL, st, NULL);
            uint8_t got_bc = (uint8_t)(packed & 0xffU);
            uint8_t exp_bc = bc_untouched ? init_bc : ((want_mask & (1U << st)) ? 1U : 0U);
            if (got_bc != exp_bc) {
                fprintf(stderr, "stage=%u bc=%u want=%u\n", st, got_bc, exp_bc);
                return 7;
            }
            uint8_t exp_ffn = (*p_ffn_val >= 0) ? (uint8_t)(*p_ffn_val) : init_ffn;
            if (comp[0x9b] != exp_ffn) {
                fprintf(stderr, "stage=%u ffn=%u want=%u\n", st, comp[0x9b], exp_ffn);
                return 17;
            }
            if (getenv("SIL_IR_UNALIGNED_TYPED") && comp[0x9e] != (uint8_t)atoi(getenv("SIL_IR_UNALIGNED_TYPED"))) {
                fprintf(stderr, "unaligned mismatch\n"); return 8;
            }
            if (getenv("SIL_IR_REDUCE_SINCOS") && comp[0x9c] != (uint8_t)atoi(getenv("SIL_IR_REDUCE_SINCOS"))) {
                fprintf(stderr, "sincos mismatch\n"); return 9;
            }
            if (getenv("SIL_IR_FLOAT_TO_UNORM") && comp[0xa1] != (uint8_t)atoi(getenv("SIL_IR_FLOAT_TO_UNORM"))) {
                fprintf(stderr, "ftu mismatch\n"); return 10;
            }
            if (getenv("SIL_IR_COMPAT_CLEAR_MASK")) {
                if (comp[0x6c] != 0U || comp[0x6d] != 0U || comp[0x6a] != 1U) {
                    fprintf(stderr, "compat clear mismatch\n"); return 11;
                }
            }
        }

        /* Verify Hook 3 winemac.so trylock avoids cross-thread AB-BA deadlock */
        if (atomic_load(p_wm) == 1 && hwm) {
            fn_flush do_flush = (fn_flush)dlsym(hwm, "mock_macdrv_surface_flush");
            void **wbuf = (void **)dlsym(hwm, "g_mock_win_data_buf");
            int *hide_calls = (int *)dlsym(hwm, "g_mock_hide_calls");
            pthread_mutex_t *wm_mtx = (pthread_mutex_t *)dlsym(hwm, "g_mock_win_data_mutex");
            wbuf[2] = (void *)0xBEEF;
            *hide_calls = 0;
            if (do_flush((void *)0x1) != 1 || *hide_calls != 1 || wbuf[2] != NULL) {
                fprintf(stderr, "winemac unlocked path failed\n"); return 12;
            }
            struct HolderArgs ha = { wm_mtx, 0, 0 };
            pthread_t tid;
            pthread_create(&tid, NULL, holder_thread, &ha);
            while (!atomic_load(&ha.locked)) {
                struct timespec ts = { 0, 1000000 };
                nanosleep(&ts, NULL);
            }
            wbuf[2] = (void *)0xCAFE;
            int rc_busy = do_flush((void *)0x1);
            atomic_store(&ha.release, 1);
            pthread_join(tid, NULL);
            if (rc_busy != 1 || *hide_calls != 1 || wbuf[2] != (void *)0xCAFE) {
                fprintf(stderr, "winemac contended trylock failed\n"); return 13;
            }
        }

        /* Fail-closed 1-bit flip verifier checks */
        fn_verify4 ver4 = (fn_verify4)dlsym(RTLD_DEFAULT, "sil_m4_verify_words4");
        fn_verify2 ver2 = (fn_verify2)dlsym(RTLD_DEFAULT, "sil_m4_verify_words2");
        fn_verify_ct ver_ct = (fn_verify_ct)dlsym(RTLD_DEFAULT, "sil_m4_verify_compat_tail");
        fn_verify_rm ver_rm = (fn_verify_rm)dlsym(RTLD_DEFAULT, "sil_m4_verify_reactive_mode_body");
        if (!ver4 || !ver2 || !ver_ct || !ver_rm) { fprintf(stderr, "missing verifiers\n"); return 14; }
        const uint32_t exp4[4] = { 0xd10283ffU, 0xa90567faU, 0xa9065ff8U, 0xa90757f6U };
        uint32_t bad4[4]; memcpy(bad4, exp4, sizeof(bad4)); bad4[2] ^= 1U;
        if (ver4(exp4, exp4) != 1 || ver4(bad4, exp4) != 0) { fprintf(stderr, "ver4 failed\n"); return 15; }
        const uint32_t exp2[2] = { 0x39027801U, 0xd65f03c0U };
        uint32_t bad2[2]; memcpy(bad2, exp2, sizeof(bad2)); bad2[0] ^= 1U;
        if (ver2(exp2, exp2) != 1 || ver2(bad2, exp2) != 0) { fprintf(stderr, "ver2 failed\n"); return 16; }
    }

    if (strcmp(mode, "vram") == 0) {
        fn_clamp_adapter fn_ca = (fn_clamp_adapter)dlsym(RTLD_DEFAULT, "sil_m4_clamp_dxgi_adapter");
        fn_post_qvmi fn_pq     = (fn_post_qvmi)dlsym(RTLD_DEFAULT, "sil_m4_post_query_vram");
        fn_post_nvapi fn_pn    = (fn_post_nvapi)dlsym(RTLD_DEFAULT, "sil_m4_post_nvapi_vidmem");
        if (!fn_ca || !fn_pq || !fn_pn) { fprintf(stderr, "missing Hook 5 helpers\n"); return 20; }

        const uint64_t MiB = 1ULL << 20;
        const uint64_t GiB = 1ULL << 30;
        const uint64_t base_cap = *p_vb;
        const uint64_t shr_cap  = *p_vs;

        /* 1. Direct C helper unit checks: adapter clamp, pressure-adaptive QVMI, coherent NVAPI */
        uint8_t fake_ad[0x200];
        memset(fake_ad, 0, sizeof(fake_ad));
        uint64_t *p_ded = (uint64_t *)(fake_ad + 0x1c0);
        uint64_t *p_shr = (uint64_t *)(fake_ad + 0x1d0);
        *p_ded = 12ULL * GiB;
        *p_shr = 12ULL * GiB;
        if (fn_ca(fake_ad) != fake_ad || *p_ded != base_cap || *p_shr != shr_cap) {
            fprintf(stderr, "clamp_dxgi_adapter failed: ded=%llu shr=%llu\n",
                    (unsigned long long)*p_ded, (unsigned long long)*p_shr);
            return 21;
        }
        /* No-inflate when adapter values are already below cap */
        *p_ded = 3072ULL * MiB;
        *p_shr = 1024ULL * MiB;
        fn_ca(fake_ad);
        if (*p_ded != 3072ULL * MiB || *p_shr != 1024ULL * MiB) {
            fprintf(stderr, "clamp_dxgi_adapter inflated below-cap values\n");
            return 22;
        }
        /* Sanity-bounds guard: <256 MiB values untouched */
        *p_ded = 0x1234ULL;
        *p_shr = 0x5678ULL;
        fn_ca(fake_ad);
        if (*p_ded != 0x1234ULL || *p_shr != 0x5678ULL) {
            fprintf(stderr, "clamp_dxgi_adapter clobbered out-of-range fields\n");
            return 23;
        }

        /* Pressure-adaptive QueryVideoMemoryInfo: NORMAL(1), WARN(2=-15%), CRITICAL(4=-25%), NON_LOCAL */
        test_vram_info_t info;
        atomic_store(p_po, 1);
        info = (test_vram_info_t){ 12ULL * GiB, 2ULL * GiB, 6ULL * GiB, 256ULL * MiB };
        if (fn_pq(NULL, 0, &info, 0) != 0 || info.budget != base_cap ||
            info.current_usage != 2ULL * GiB || info.available_for_reservation != (base_cap >> 1) ||
            info.current_reservation != 256ULL * MiB) {
            fprintf(stderr, "post_query_vram NORMAL failed\n"); return 24;
        }
        atomic_store(p_po, 2);
        uint64_t warn_cap = (base_cap * 17ULL) / 20ULL;
        info = (test_vram_info_t){ 12ULL * GiB, 2ULL * GiB, 6ULL * GiB, 0 };
        if (fn_pq(NULL, 0, &info, 0) != 0 || info.budget != warn_cap ||
            info.available_for_reservation != (warn_cap >> 1)) {
            fprintf(stderr, "post_query_vram WARN failed\n"); return 25;
        }
        atomic_store(p_po, 4);
        uint64_t crit_cap = (base_cap * 3ULL) / 4ULL;
        info = (test_vram_info_t){ 12ULL * GiB, 2ULL * GiB, 6ULL * GiB, 0 };
        if (fn_pq(NULL, 0, &info, 0) != 0 || info.budget != crit_cap ||
            info.available_for_reservation != (crit_cap >> 1)) {
            fprintf(stderr, "post_query_vram CRITICAL failed\n"); return 26;
        }
        /* NON_LOCAL (group=1) uses shared cap regardless of pressure */
        info = (test_vram_info_t){ 12ULL * GiB, 1ULL * GiB, 6ULL * GiB, 0 };
        if (fn_pq(NULL, 1, &info, 0) != 0 || info.budget != shr_cap ||
            info.available_for_reservation != (shr_cap >> 1)) {
            fprintf(stderr, "post_query_vram NON_LOCAL failed\n"); return 27;
        }
        /* No-inflate + non-zero HRESULT passthrough */
        info = (test_vram_info_t){ 1536ULL * MiB, 512ULL * MiB, 512ULL * MiB, 0 };
        if (fn_pq(NULL, 0, &info, 0) != 0 || info.budget != 1536ULL * MiB ||
            info.available_for_reservation != 512ULL * MiB) {
            fprintf(stderr, "post_query_vram inflated below-cap budget\n"); return 28;
        }
        info = (test_vram_info_t){ 12ULL * GiB, 0, 6ULL * GiB, 0 };
        if (fn_pq(NULL, 0, &info, -1) != -1 || info.budget != 12ULL * GiB) {
            fprintf(stderr, "post_query_vram modified output on error hr\n"); return 29;
        }

        /* NVAPI coherent total + free clamping under NORMAL, CRITICAL, underflow, no-inflate, error rc */
        uint64_t tot = 12ULL * GiB, fre = 10ULL * GiB; /* used = 2 GiB */
        atomic_store(p_po, 1);
        if (fn_pn(&tot, &fre, 0) != 0 || tot != base_cap || fre != (base_cap - 2ULL * GiB)) {
            fprintf(stderr, "post_nvapi NORMAL failed: tot=%llu fre=%llu\n",
                    (unsigned long long)tot, (unsigned long long)fre);
            return 30;
        }
        tot = 12ULL * GiB; fre = 10ULL * GiB;
        atomic_store(p_po, 4);
        if (fn_pn(&tot, &fre, 0) != 0 || tot != crit_cap || fre != (crit_cap - 2ULL * GiB)) {
            fprintf(stderr, "post_nvapi CRITICAL failed\n"); return 31;
        }
        /* used (11 GiB) > crit_cap -> free clamps cleanly to 0 (no unsigned underflow) */
        tot = 12ULL * GiB; fre = 1ULL * GiB;
        if (fn_pn(&tot, &fre, 0) != 0 || tot != crit_cap || fre != 0ULL) {
            fprintf(stderr, "post_nvapi underflow guard failed\n"); return 32;
        }
        tot = 3072ULL * MiB; fre = 2048ULL * MiB;
        atomic_store(p_po, 1);
        if (fn_pn(&tot, &fre, 0) != 0 || tot != 3072ULL * MiB || fre != 2048ULL * MiB) {
            fprintf(stderr, "post_nvapi inflated below-cap values\n"); return 33;
        }
        tot = 12ULL * GiB; fre = 10ULL * GiB;
        if (fn_pn(&tot, &fre, -1) != -1 || tot != 12ULL * GiB || fre != 10ULL * GiB) {
            fprintf(stderr, "post_nvapi modified output on error rc\n"); return 34;
        }

        /* 2. Live ARM64 assembly trampoline execution through patched mock D3DMetal.framework */
        if (hd3 && atomic_load(p_vc) == 1) {
            fn_dxgi_ctor fn_c1 = (fn_dxgi_ctor)dlsym(hd3, "_ZN11DXGIAdapterC1EP11DXGIFactoryPU19objcproto9MTLDevice11objc_object");
            fn_dxgi_ctor fn_c2 = (fn_dxgi_ctor)dlsym(hd3, "_ZN11DXGIAdapterC2EP11DXGIFactoryPU19objcproto9MTLDevice11objc_object");
            fn_dxgi_qvmi fn_q  = (fn_dxgi_qvmi)dlsym(hd3, "_ZN11DXGIAdapter20QueryVideoMemoryInfoEj25DXGI_MEMORY_SEGMENT_GROUPP28DXGI_QUERY_VIDEO_MEMORY_INFO");
            fn_nvapi_vm  fn_nv = (fn_nvapi_vm)dlsym(hd3, "_ZN5nvapi33NvAPI_D3D12_QueryCpuVisibleVidmemEP12ID3D12DevicePyS2_");
            if (!fn_c1 || !fn_c2 || !fn_q || !fn_nv) { fprintf(stderr, "missing mock Hook 5 symbols\n"); return 35; }

            memset(fake_ad, 0, sizeof(fake_ad));
            if (fn_c1(fake_ad, 0, NULL) != fake_ad || *p_ded != base_cap || *p_shr != shr_cap) {
                fprintf(stderr, "Hook 5a C1 trampoline clamp failed\n"); return 36;
            }
            memset(fake_ad, 0, sizeof(fake_ad));
            if (fn_c2(fake_ad, 0, NULL) != fake_ad || *p_ded != base_cap || *p_shr != shr_cap) {
                fprintf(stderr, "Hook 5b C2 trampoline clamp failed\n"); return 37;
            }
            /* Restore un-clamped 12 GiB on adapter to prove Hook 5c QVMI trampoline dynamically clamps under CRITICAL */
            *p_ded = 12ULL * GiB;
            *p_shr = 12ULL * GiB;
            atomic_store(p_po, 4);
            memset(&info, 0, sizeof(info));
            if (fn_q(fake_ad, 0, 0, &info) != 0 || info.budget != crit_cap ||
                info.available_for_reservation != (crit_cap >> 1) || info.current_usage != 2ULL * GiB) {
                fprintf(stderr, "Hook 5c QVMI LOCAL trampoline failed\n"); return 38;
            }
            memset(&info, 0, sizeof(info));
            if (fn_q(fake_ad, 0, 1, &info) != 0 || info.budget != shr_cap ||
                info.available_for_reservation != (shr_cap >> 1)) {
                fprintf(stderr, "Hook 5c QVMI NON_LOCAL trampoline failed\n"); return 39;
            }
            /* Hook 5d NVAPI trampoline under WARN (-15%) and error NULL-device passthrough */
            atomic_store(p_po, 2);
            tot = 0; fre = 0;
            if (fn_nv((void *)0x1, &tot, &fre) != 0 || tot != warn_cap || fre != (warn_cap - 2ULL * GiB)) {
                fprintf(stderr, "Hook 5d NVAPI trampoline failed: tot=%llu fre=%llu\n",
                        (unsigned long long)tot, (unsigned long long)fre);
                return 40;
            }
            tot = 777; fre = 888;
            if (fn_nv(NULL, &tot, &fre) != -1 || tot != 777 || fre != 888) {
                fprintf(stderr, "Hook 5d NVAPI NULL-device error path failed\n"); return 41;
            }
        }
        atomic_store(p_po, -1);
    }

    printf("STAT bc=%d rmp=%d rm_ret=%d rm_cfg=%d wm=%d rc=%d wm_en=%d sig_en=%d mask=0x%x vram_b=%llu vram_s=%llu vc=%d nv=%d ffn_v=%d ffn_c=%d\n",
           atomic_load(p_bc), atomic_load(p_rmp), rm_ret, *p_rm_val,
           atomic_load(p_wm), atomic_load(p_rc), *p_wm_en, *p_sig_en, *p_mask,
           (unsigned long long)(*p_vb >> 20), (unsigned long long)(*p_vs >> 20),
           atomic_load(p_vc), atomic_load(p_nv),
           atomic_load(p_ffv), *p_ffn_val);
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=15.0 -o "$tmp/m4opt_probe" "$tmp/m4opt_probe.c"
codesign -fs - "$tmp/m4opt_probe" >/dev/null 2>&1

run_probe() {
  local errf="$tmp/probe.err"
  local out
  out=$(env "$@" DYLD_INSERT_LIBRARIES="$dylib" \
    TEST_IR_PATH="$tmp/good/libmetalirconverter.dylib" \
    TEST_D3DM_PATH="$tmp/good/D3DMetal.framework/D3DMetal" \
    TEST_WINE_DIR="$tmp" \
    "$tmp/m4opt_probe" "${PROBE_ARGS[@]}" 2>"$errf")
  LAST_OUT="$out"
  LAST_ERR=$(cat "$errf")
}

# 6. Deny-first process scoping: 0-byte stderr + all hooks inactive on every helper, launcher & MW4
for helper in \
  wineserver \
  'C:\bo7\KronosLauncher.exe' \
  'C:\T9Mod\T9ModManager.exe' \
  'C:\windows\system32\start.exe' \
  start \
  'C:\windows\system32\cmd.exe' \
  cmd \
  'C:\windows\system32\rundll32.exe' \
  rundll32 \
  'C:\bo7\codCrashHandler.exe' \
  'C:\bo6\bootstrapper.exe' \
  'C:\windows\system32\wineboot.exe' \
  'C:\windows\system32\services.exe' \
  'C:\windows\system32\sc.exe' \
  'C:\mw4\sp26\sp26-cod.exe' \
  'C:\mw19\ModernWarfare.exe'; do
  PROBE_ARGS=("$helper")
  run_probe SIL_MTLFX_REACTIVE_MODE=0
  test -z "$LAST_ERR" || { echo "FAIL: non-empty stderr for $helper: $LAST_ERR" >&2; exit 1; }
  echo "$LAST_OUT" | grep -Fq "STAT bc=0 rmp=0 rm_ret=2 rm_cfg=-1 wm=0 rc=0 wm_en=0 sig_en=0" || {
    echo "FAIL: unexpected activation on $helper: $LAST_OUT" >&2; exit 1
  }
done

# Wrapper argv: wine start.exe cod25-cod.exe MUST be denied with 0-byte stderr even with SIL_VRAM_BUDGET_MB set!
PROBE_ARGS=('C:\windows\system32\start.exe' 'C:\bo7\cod25\cod25-cod.exe')
run_probe SIL_MTLFX_REACTIVE_MODE=0 SIL_VRAM_BUDGET_MB=6144
test -z "$LAST_ERR"
echo "$LAST_OUT" | grep -Fq "STAT bc=0 rmp=0 rm_ret=2 rm_cfg=-1 wm=0 rc=0 wm_en=0 sig_en=0 mask=0x100 vram_b=0 vram_s=0 vc=0 nv=0"

# Master & per-title kill switches -> 0-byte stderr + all hooks inactive
PROBE_ARGS=('C:\bo7\cod25\cod25-cod.exe')
run_probe SIL_METAL4_OPT=0 SIL_MTLFX_REACTIVE_MODE=0
test -z "$LAST_ERR"
echo "$LAST_OUT" | grep -Fq "STAT bc=0 rmp=0 rm_ret=2 rm_cfg=-1 wm=0 rc=0"

run_probe BO7_METAL4_OPT=0 SIL_MTLFX_REACTIVE_MODE=0
test -z "$LAST_ERR"
echo "$LAST_OUT" | grep -Fq "STAT bc=0 rmp=0 rm_ret=2 rm_cfg=-1 wm=0 rc=0"

PROBE_ARGS=('C:\bo6\sp24\sp24-cod.exe')
run_probe BO6_METAL4_OPT=0 SIL_MTLFX_REACTIVE_MODE=0
test -z "$LAST_ERR"
echo "$LAST_OUT" | grep -Fq "STAT bc=0 rmp=0 rm_ret=2 rm_cfg=-1 wm=0 rc=0"

PROBE_ARGS=('C:\cw\BlackOpsColdWar.exe')
run_probe COLDWAR_METAL4_OPT=0 SIL_MTLFX_REACTIVE_MODE=0
test -z "$LAST_ERR"
echo "$LAST_OUT" | grep -Fq "STAT bc=0 rmp=0 rm_ret=2 rm_cfg=-1 wm=0 rc=0"
echo "PASS  deny-first process scoping (0-byte stderr on start.exe/helpers/KronosLauncher/T9ModManager/MW4) and kill switches"

# 7. BO7 (cod25-cod.exe): all 4 hooks ON, full trampoline + IR knobs + SIL_IR_FLUSH_FRAG_NAN + winemac AB-BA trylock + reactiveMaskMode
PROBE_ARGS=('C:\bo7\cod25\cod25-cod.exe')
run_probe TEST_MODE=full SIL_MTLFX_REACTIVE_MODE=0 SIL_IR_FLUSH_FRAG_NAN=1 \
  SIL_IR_UNALIGNED_TYPED=0 SIL_IR_REDUCE_SINCOS=1 SIL_IR_FLOAT_TO_UNORM=0 SIL_IR_COMPAT_CLEAR_MASK=0x600
echo "$LAST_OUT" | grep -Fq "STAT bc=1 rmp=1 rm_ret=0 rm_cfg=0 wm=1 rc=1 wm_en=1 sig_en=1 mask=0x100" || {
  echo "FAIL: BO7 full activation mismatch: $LAST_OUT (err=$LAST_ERR)" >&2; exit 1
}
echo "$LAST_OUT" | grep -Fq "ffn_v=1 ffn_c=1" || {
  echo "FAIL: SIL_IR_FLUSH_FRAG_NAN=1 state mismatch: $LAST_OUT" >&2; exit 1
}
printf '%s\n' "$LAST_ERR" | grep -Fq "+ffn=1" || {
  echo "FAIL: SIL_IR_FLUSH_FRAG_NAN=1 log missing +ffn=1: $LAST_ERR" >&2; exit 1
}

# SIL_IR_FLUSH_FRAG_NAN=0|1 must STILL arm CompileAndLinkStage when SIL_STAGE_BC=0, BO7_STAGE_BC=0, or D3DM_BOUNDS_CHECK=0 (without touching +0x64!)
for disable_bc in SIL_STAGE_BC=0 BO7_STAGE_BC=0 D3DM_BOUNDS_CHECK=0; do
  run_probe TEST_MODE=ir_only "$disable_bc" SIL_IR_FLUSH_FRAG_NAN=1
  echo "$LAST_OUT" | grep -Fq "STAT bc=1 rmp=0 rm_ret=2 rm_cfg=-1" || {
    echo "FAIL: $disable_bc disarmed SIL_IR_FLUSH_FRAG_NAN=1: $LAST_OUT (err=$LAST_ERR)" >&2; exit 1
  }
  echo "$LAST_OUT" | grep -Fq "ffn_v=1 ffn_c=1" || {
    echo "FAIL: $disable_bc ffn_v/ffn_c mismatch: $LAST_OUT" >&2; exit 1
  }
  printf '%s\n' "$LAST_ERR" | grep -Fq "[dx12-m4opt] enabled IR compiler overrides (+ffn=1)" || {
    echo "FAIL: $disable_bc expected IR overrides log: $LAST_ERR" >&2; exit 1
  }
done
run_probe TEST_MODE=ir_only SIL_STAGE_BC=0 SIL_IR_FLUSH_FRAG_NAN=0
echo "$LAST_OUT" | grep -Fq "STAT bc=1" && echo "$LAST_OUT" | grep -Fq "ffn_v=1 ffn_c=0"
printf '%s\n' "$LAST_ERR" | grep -Fq "[dx12-m4opt] enabled IR compiler overrides (+ffn=0)"

# Invalid SIL_IR_FLUSH_FRAG_NAN fails closed to -1 (does not arm CompileAndLinkStage when SIL_STAGE_BC=0)
run_probe SIL_STAGE_BC=0 SIL_IR_FLUSH_FRAG_NAN=bogus
echo "$LAST_OUT" | grep -Fq "STAT bc=0" && echo "$LAST_OUT" | grep -Fq "ffn_c=-1"

# Custom stage mask (cs,fs -> 0x104) & reactive mode=1 & unset reactive mode (untouched=2)
run_probe TEST_MODE=full SIL_BC_STAGE_MASK=cs,fs SIL_MTLFX_REACTIVE_MODE=1
echo "$LAST_OUT" | grep -Fq "STAT bc=1 rmp=1 rm_ret=1 rm_cfg=1 wm=1 rc=1 wm_en=1 sig_en=1 mask=0x104"

run_probe TEST_MODE=full
echo "$LAST_OUT" | grep -Fq "STAT bc=1 rmp=0 rm_ret=2 rm_cfg=-1 wm=1 rc=1 wm_en=1 sig_en=1 mask=0x100"

# Individual hook opt-outs on BO7
run_probe BO7_STAGE_BC=0 SIL_SURFACE_FLUSH_GUARD=0 SIL_SIGUSR1_GUARD=0
echo "$LAST_OUT" | grep -Fq "STAT bc=0 rmp=0 rm_ret=2 rm_cfg=-1 wm=0 rc=0 wm_en=0 sig_en=0"

run_probe D3DM_BOUNDS_CHECK=0 SIL_MTLFX_REACTIVE_MODE=0
echo "$LAST_OUT" | grep -Fq "STAT bc=0 rmp=1 rm_ret=0 rm_cfg=0 wm=1 rc=1"
echo "PASS  BO7 (cod25-cod.exe) all 4 hooks, per-stage BC/IR knobs, reactiveMaskMode, winemac AB-BA trylock, and opt-outs"

# 8. BO6 (sp24-cod.exe) & Cold War (BlackOpsColdWar.exe) & opt-in MW19: Hooks 1-2 ON, Hooks 3-4 AUTO-DISABLED!
for title_exe in 'C:\bo6\sp24\sp24-cod.exe' 'C:\cw\BlackOpsColdWar.exe'; do
  PROBE_ARGS=("$title_exe")
  run_probe TEST_MODE=full SIL_MTLFX_REACTIVE_MODE=0
  echo "$LAST_OUT" | grep -Fq "STAT bc=1 rmp=1 rm_ret=0 rm_cfg=0 wm=0 rc=0 wm_en=0 sig_en=0 mask=0x100" || {
    echo "FAIL: $title_exe should enable Hooks 1-2 and auto-disable Hooks 3-4: $LAST_OUT" >&2; exit 1
  }
done

PROBE_ARGS=('C:\mw19\ModernWarfare.exe')
run_probe SIL_METAL4_OPT_EXE=ModernWarfare.exe SIL_MTLFX_REACTIVE_MODE=0
echo "$LAST_OUT" | grep -Fq "STAT bc=1 rmp=1 rm_ret=0 rm_cfg=0 wm=0 rc=0 wm_en=0 sig_en=0 mask=0x100"
run_probe TEST_MODE=vram SIL_METAL4_OPT_EXE=ModernWarfare.exe SIL_REFLEX_APP=iw8mod IW8MOD_STAGE_BC=0 IW8MOD_VRAM_BUDGET_MB=6144
echo "$LAST_OUT" | grep -Fq "STAT bc=0 rmp=0 rm_ret=2 rm_cfg=-1 wm=0 rc=0 wm_en=0 sig_en=0 mask=0x100"
echo "$LAST_OUT" | grep -Fq "vram_b=6144 vram_s=2048 vc=1 nv=1"
run_probe SIL_METAL4_OPT_EXE=ModernWarfare.exe SIL_REFLEX_APP=iw8mod IW8MOD_METAL4_OPT=0 IW8MOD_VRAM_BUDGET_MB=6144
echo "$LAST_OUT" | grep -Fq "STAT bc=0 rmp=0 rm_ret=2 rm_cfg=-1 wm=0 rc=0"
echo "$LAST_OUT" | grep -Fq "vram_b=0 vram_s=0 vc=0 nv=0"

PROBE_ARGS=('C:\custom\CustomGame.exe')
run_probe SIL_METAL4_OPT_EXE=CustomGame.exe SIL_MTLFX_REACTIVE_MODE=0
echo "$LAST_OUT" | grep -Fq "STAT bc=1 rmp=1 rm_ret=0 rm_cfg=0 wm=1 rc=1 wm_en=1 sig_en=1 mask=0x100"
echo "PASS  BO6 & Cold War Hooks 1-2 active with Hooks 3-4 auto-disabled (zero load-order conflict) + SIL_METAL4_OPT_EXE"

# 8b. MWII (sp22-cod.exe / cod22-cod.exe / cod.exe) first-class target, cod.exe mwii-vs-mwiii non-collision,
#     and single-owner Hook 3/4 auto-disable when co-loaded with libbo6-crossarch-arm64.dylib in BOTH load orders
for mwii_exe in 'C:\mwii\sp22\sp22-cod.exe' 'C:\mwii\cod22-cod.exe'; do
  PROBE_ARGS=("$mwii_exe")
  run_probe TEST_MODE=full SIL_MTLFX_REACTIVE_MODE=0
  echo "$LAST_OUT" | grep -Fq "STAT bc=1 rmp=1 rm_ret=0 rm_cfg=0 wm=1 rc=1 wm_en=1 sig_en=1 mask=0x100" || {
    echo "FAIL: standalone $mwii_exe should enable all 4 hooks: $LAST_OUT" >&2; exit 1
  }
  run_probe MWII_METAL4_OPT=0 SIL_MTLFX_REACTIVE_MODE=0
  echo "$LAST_OUT" | grep -Fq "STAT bc=0 rmp=0 rm_ret=2 rm_cfg=-1 wm=0 rc=0" || {
    echo "FAIL: $mwii_exe MWII_METAL4_OPT=0 failed: $LAST_OUT" >&2; exit 1
  }
  run_probe TEST_MODE=vram MWII_STAGE_BC=0 MWII_VRAM_BUDGET_MB=6144
  echo "$LAST_OUT" | grep -Fq "STAT bc=0 rmp=0 rm_ret=2 rm_cfg=-1 wm=1 rc=1 wm_en=1 sig_en=1 mask=0x100" || {
    echo "FAIL: $mwii_exe MWII_STAGE_BC=0 failed: $LAST_OUT" >&2; exit 1
  }
  echo "$LAST_OUT" | grep -Fq "vram_b=6144 vram_s=2048 vc=1 nv=1" || {
    echo "FAIL: $mwii_exe MWII_VRAM_BUDGET_MB=6144 failed: $LAST_OUT" >&2; exit 1
  }
  run_probe MWII_BC_STAGE_MASK=0x104
  echo "$LAST_OUT" | grep -Fq "mask=0x104" || {
    echo "FAIL: $mwii_exe MWII_BC_STAGE_MASK=0x104 failed: $LAST_OUT" >&2; exit 1
  }
done

# cod.exe non-collision: SIL_REFLEX_APP=mwii must honor MWII_* & ignore MWIII_*; mwiii must honor MWIII_* & ignore MWII_*
PROBE_ARGS=('C:\mwii\cod.exe')
run_probe SIL_METAL4_OPT_EXE=cod.exe SIL_REFLEX_APP=mwii MWII_METAL4_OPT=0
echo "$LAST_OUT" | grep -Fq "STAT bc=0 rmp=0 rm_ret=2 rm_cfg=-1 wm=0 rc=0"
run_probe SIL_METAL4_OPT_EXE=cod.exe SIL_REFLEX_APP=mwii MWIII_METAL4_OPT=0 MWII_BC_STAGE_MASK=0x104
echo "$LAST_OUT" | grep -Fq "STAT bc=1 rmp=0 rm_ret=2 rm_cfg=-1 wm=1 rc=1 wm_en=1 sig_en=1 mask=0x104"
run_probe SIL_METAL4_OPT_EXE=cod.exe SIL_REFLEX_APP=mwiii MWIII_METAL4_OPT=0
echo "$LAST_OUT" | grep -Fq "STAT bc=0 rmp=0 rm_ret=2 rm_cfg=-1 wm=0 rc=0"
run_probe SIL_METAL4_OPT_EXE=cod.exe SIL_REFLEX_APP=mwiii MWII_METAL4_OPT=0 MWIII_BC_STAGE_MASK=0x102
echo "$LAST_OUT" | grep -Fq "STAT bc=1 rmp=0 rm_ret=2 rm_cfg=-1 wm=1 rc=1 wm_en=1 sig_en=1 mask=0x102"

# Single-owner Hook 3/4 isolation when co-loaded with libbo6-crossarch-arm64.dylib in BOTH DYLD load orders
bo6_ca_dylib="$root/kit/payload/bo6/libbo6-crossarch-arm64.dylib"
if [ -f "$bo6_ca_dylib" ]; then
  PROBE_ARGS=('C:\mwii\cod22-cod.exe')
  for order in "$dylib:$bo6_ca_dylib" "$bo6_ca_dylib:$dylib"; do
    out_co=$(DYLD_INSERT_LIBRARIES="$order" \
      SIL_CROSSARCH_EXE=cod22-cod.exe \
      TEST_IR_PATH="$tmp/good/libmetalirconverter.dylib" \
      TEST_D3DM_PATH="$tmp/good/D3DMetal.framework/D3DMetal" \
      TEST_WM_PATH="$tmp/good/winemac.so" \
      TEST_NT_PATH="$tmp/good/ntdll.so" \
      TEST_CA_PATH="$tmp/good/libcrossarchitecture.so" \
      "$tmp/m4opt_probe" "${PROBE_ARGS[@]}" 2>/dev/null)
    echo "$out_co" | grep -Fq "STAT bc=1 rmp=0 rm_ret=2 rm_cfg=-1 wm=0 rc=0 wm_en=0 sig_en=0 mask=0x100" || {
      echo "FAIL: MWII co-loaded single-owner Hook 3/4 auto-disable failed ($order): $out_co" >&2; exit 1
    }
  done
  out_ovr=$(DYLD_INSERT_LIBRARIES="$bo6_ca_dylib:$dylib" \
    SIL_CROSSARCH_EXE=cod22-cod.exe SIL_SURFACE_FLUSH_GUARD=1 SIL_SIGUSR1_GUARD=1 \
    TEST_IR_PATH="$tmp/good/libmetalirconverter.dylib" \
    TEST_D3DM_PATH="$tmp/good/D3DMetal.framework/D3DMetal" \
    TEST_WM_PATH="$tmp/good/winemac.so" \
    TEST_NT_PATH="$tmp/good/ntdll.so" \
    TEST_CA_PATH="$tmp/good/libcrossarchitecture.so" \
    "$tmp/m4opt_probe" "${PROBE_ARGS[@]}" 2>/dev/null)
  echo "$out_ovr" | grep -Fq "wm_en=1 sig_en=1" || {
    echo "FAIL: MWII explicit SIL_SURFACE_FLUSH_GUARD=1/SIL_SIGUSR1_GUARD=1 override failed: $out_ovr" >&2; exit 1
  }
fi
echo "PASS  MWII (sp22-cod.exe/cod22-cod.exe/cod.exe) first-class target, mwii/mwiii non-collision, and single-owner Hook 3/4 isolation in both load orders"

# 9. Fail-closed opcode mismatch tests (mismatched libmetalirconverter & mismatched D3DMetal)
PROBE_ARGS=('C:\bo7\cod25\cod25-cod.exe')
out_bad_ir=$(DYLD_INSERT_LIBRARIES="$dylib" \
  TEST_IR_PATH="$tmp/bad_ir/libmetalirconverter.dylib" \
  TEST_D3DM_PATH="$tmp/good/D3DMetal.framework/D3DMetal" \
  SIL_MTLFX_REACTIVE_MODE=0 SIL_IR_FLUSH_FRAG_NAN=1 \
  "$tmp/m4opt_probe" "${PROBE_ARGS[@]}" 2>/dev/null)
echo "$out_bad_ir" | grep -Fq "STAT bc=0 rmp=1 rm_ret=0 rm_cfg=0" || {
  echo "FAIL: bad libmetalirconverter did not fail closed on Hook 1: $out_bad_ir" >&2; exit 1
}
echo "$out_bad_ir" | grep -Fq "ffn_v=0 ffn_c=1" || {
  echo "FAIL: missing FlushFragmentColorNanToZero did not fail closed: $out_bad_ir" >&2; exit 1
}

out_bad_d3dm=$(DYLD_INSERT_LIBRARIES="$dylib" \
  TEST_IR_PATH="$tmp/good/libmetalirconverter.dylib" \
  TEST_D3DM_PATH="$tmp/bad_d3dm/D3DMetal.framework/D3DMetal" \
  SIL_MTLFX_REACTIVE_MODE=0 SIL_VRAM_BUDGET_MB=6144 \
  "$tmp/m4opt_probe" "${PROBE_ARGS[@]}" 2>/dev/null)
echo "$out_bad_d3dm" | grep -Fq "STAT bc=0 rmp=0 rm_ret=7 rm_cfg=0" || {
  echo "FAIL: bad D3DMetal did not fail closed on Hooks 1-2: $out_bad_d3dm" >&2; exit 1
}
echo "$out_bad_d3dm" | grep -Fq "vram_b=6144 vram_s=2048 vc=0 nv=0" || {
  echo "FAIL: bad D3DMetal did not fail closed on Hook 5: $out_bad_d3dm" >&2; exit 1
}

# MW4 yield check: if g_mw4_rt_stage_bc_patched / g_mw4_rt_reactive_patched are set, yield cleanly!
out_yield=$(DYLD_INSERT_LIBRARIES="$tmp/libmw4-sentinel.dylib:$dylib" \
  TEST_IR_PATH="$tmp/good/libmetalirconverter.dylib" \
  TEST_D3DM_PATH="$tmp/good/D3DMetal.framework/D3DMetal" \
  SIL_MTLFX_REACTIVE_MODE=0 \
  "$tmp/m4opt_probe" 'C:\bo7\cod25\cod25-cod.exe' 2>/dev/null)
echo "$out_yield" | grep -Fq "STAT bc=0 rmp=0 rm_ret=2 rm_cfg=0" || {
  echo "FAIL: did not yield when g_mw4_rt_*_patched sentinels were set: $out_yield" >&2; exit 1
}
echo "PASS  fail-closed opcode mismatch guards (Hooks 1, 2 & 5) and MW4 sentinel yield"

# 9b. Hook 5 dynamic DXGI/NVAPI VRAM budget cap: unarmed when unset/0/invalid, full C helper + ARM64 trampoline checks when armed
PROBE_ARGS=('C:\bo7\cod25\cod25-cod.exe')
run_probe
echo "$LAST_OUT" | grep -Fq "vram_b=0 vram_s=0 vc=0 nv=0" || {
  echo "FAIL: Hook 5 armed when SIL_VRAM_BUDGET_MB unset: $LAST_OUT" >&2; exit 1
}
if printf '%s\n' "$LAST_ERR" | grep -Fq "capped DXGI VRAM budget"; then
  echo "FAIL: Hook 5 logged when SIL_VRAM_BUDGET_MB unset: $LAST_ERR" >&2; exit 1
fi
for off_val in 0 1024 999999 off abc; do
  run_probe SIL_VRAM_BUDGET_MB="$off_val"
  echo "$LAST_OUT" | grep -Fq "vram_b=0 vram_s=0 vc=0 nv=0" || {
    echo "FAIL: Hook 5 armed for invalid/off SIL_VRAM_BUDGET_MB=$off_val: $LAST_OUT" >&2; exit 1
  }
done

run_probe TEST_MODE=vram SIL_VRAM_BUDGET_MB=6144
echo "$LAST_OUT" | grep -Fq "vram_b=6144 vram_s=2048 vc=1 nv=1" || {
  echo "FAIL: Hook 5 BO7 6144 MiB activation/unit/trampoline failed: $LAST_OUT (err=$LAST_ERR)" >&2; exit 1
}
printf '%s\n' "$LAST_ERR" | grep -Fq "[dx12-m4opt] capped DXGI VRAM budget -> 6144 MiB dedicated / 2048 MiB shared (pressure-adaptive, desc, nvapi)" || {
  echo "FAIL: Hook 5 expected log line missing: $LAST_ERR" >&2; exit 1
}

# Custom SIL_VRAM_SHARED_MB + title-specific fallback vars (BO6 & Cold War)
run_probe TEST_MODE=vram SIL_VRAM_BUDGET_MB=3584 SIL_VRAM_SHARED_MB=1024
echo "$LAST_OUT" | grep -Fq "vram_b=3584 vram_s=1024 vc=1 nv=1" || {
  echo "FAIL: Hook 5 3584/1024 MiB failed: $LAST_OUT" >&2; exit 1
}
PROBE_ARGS=('C:\bo6\sp24\sp24-cod.exe')
run_probe TEST_MODE=vram BO6_VRAM_BUDGET_MB=6144
echo "$LAST_OUT" | grep -Fq "vram_b=6144 vram_s=2048 vc=1 nv=1" || {
  echo "FAIL: Hook 5 BO6_VRAM_BUDGET_MB fallback failed: $LAST_OUT" >&2; exit 1
}
PROBE_ARGS=('C:\cw\BlackOpsColdWar.exe')
run_probe TEST_MODE=vram CW_VRAM_BUDGET_MB=6144
echo "$LAST_OUT" | grep -Fq "vram_b=6144 vram_s=2048 vc=1 nv=1" || {
  echo "FAIL: Hook 5 CW_VRAM_BUDGET_MB fallback failed: $LAST_OUT" >&2; exit 1
}
echo "PASS  Hook 5 dynamic DXGI/NVAPI VRAM budget cap (unarmed default/0/invalid, C helpers, pressure NORMAL/WARN/CRITICAL, C1/C2/QVMI/NVAPI ARM64 trampolines)"

# 10. Optional live host GPTK 4 D3DMetal.framework opcode self-verification (read-only)
host_d3dm="$HOME/Library/Application Support/Siliconium/cache/gptk4/D3DMetal.framework/D3DMetal"
if [ -f "$host_d3dm" ]; then
  live_err="$tmp/live-d3dm.err"
  out_live=$(DYLD_INSERT_LIBRARIES="$dylib" \
    TEST_D3DM_PATH="$host_d3dm" \
    SIL_MTLFX_REACTIVE_MODE=0 \
    "$tmp/m4opt_probe" 'C:\bo7\cod25\cod25-cod.exe' 2>"$live_err")
  echo "$out_live" | grep -Fq "STAT bc=1 rmp=1 rm_ret=0 rm_cfg=0" || {
    echo "FAIL: live host GPTK 4 D3DMetal Hook 1/2 verification failed: $out_live" >&2; exit 1
  }
  echo "$out_live" | grep -Fq "vram_b=0 vram_s=0 vc=0 nv=0" || {
    echo "FAIL: live host Hook 5 armed when SIL_VRAM_BUDGET_MB unset: $out_live" >&2; exit 1
  }
  if grep -Fq "capped DXGI VRAM budget" "$live_err"; then
    echo "FAIL: live host Hook 5 logged when SIL_VRAM_BUDGET_MB unset" >&2; exit 1
  fi

  out_live_vram=$(DYLD_INSERT_LIBRARIES="$dylib" \
    TEST_D3DM_PATH="$host_d3dm" \
    SIL_MTLFX_REACTIVE_MODE=0 SIL_VRAM_BUDGET_MB=6144 SIL_IR_FLUSH_FRAG_NAN=1 \
    "$tmp/m4opt_probe" 'C:\bo7\cod25\cod25-cod.exe' 2>"$live_err")
  echo "$out_live_vram" | grep -Fq "STAT bc=1 rmp=1 rm_ret=0 rm_cfg=0" || {
    echo "FAIL: live host Hook 1+2 regressed with Hook 5 armed: $out_live_vram" >&2; exit 1
  }
  echo "$out_live_vram" | grep -Fq "vram_b=6144 vram_s=2048 vc=1 nv=1 ffn_v=1 ffn_c=1" || {
    echo "FAIL: live host GPTK 4 D3DMetal Hook 5 / FFN verification failed: $out_live_vram (err=$(cat "$live_err"))" >&2; exit 1
  }
  grep -Fq "+ffn=1" "$live_err" || {
    echo "FAIL: live host Hook 1 log missing +ffn=1: $(cat "$live_err")" >&2; exit 1
  }
  grep -Fq "[dx12-m4opt] capped DXGI VRAM budget -> 6144 MiB dedicated / 2048 MiB shared (pressure-adaptive, desc, nvapi)" "$live_err" || {
    echo "FAIL: live host Hook 5 log line mismatch: $(cat "$live_err")" >&2; exit 1
  }
  out_live_ffn_only=$(DYLD_INSERT_LIBRARIES="$dylib" \
    TEST_D3DM_PATH="$host_d3dm" \
    SIL_STAGE_BC=0 SIL_IR_FLUSH_FRAG_NAN=1 \
    "$tmp/m4opt_probe" 'C:\bo7\cod25\cod25-cod.exe' 2>"$live_err")
  echo "$out_live_ffn_only" | grep -Fq "STAT bc=1" && echo "$out_live_ffn_only" | grep -Fq "ffn_v=1 ffn_c=1" || {
    echo "FAIL: live host SIL_STAGE_BC=0 + SIL_IR_FLUSH_FRAG_NAN=1 failed: $out_live_ffn_only (err=$(cat "$live_err"))" >&2; exit 1
  }
  grep -Fq "[dx12-m4opt] enabled IR compiler overrides (+ffn=1)" "$live_err" || {
    echo "FAIL: live host SIL_STAGE_BC=0 FFN log mismatch: $(cat "$live_err")" >&2; exit 1
  }
  echo "PASS  live host GPTK 4 D3DMetal.framework Hook 1 (+FFN & SIL_STAGE_BC=0) + Hook 2 + Hook 5 opcode verification"
fi

# 11. Wave A2 IR defaults (BO7) & universal DX12 CrossArch cache-tag isolation (BO7/CW/BO6/MW19/IW8-Mod)
a2_bin="$tmp/a2-bin"
a2_kit="$tmp/a2-kit"
mkdir -p "$a2_bin" "$a2_kit/payload/dx12"
ln -s "$kit/tools" "$a2_kit/tools"
: > "$a2_kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
cat > "$a2_bin/sysctl" <<'EOF'
#!/bin/bash
case "${2:-}" in
  machdep.cpu.brand_string) echo "Apple M1 Pro" ;;
  hw.memsize) echo "17179869184" ;;
  hw.perflevel0.physicalcpu) echo "8" ;;
  kern.osversion) echo "26C62" ;;
  *) echo "" ;;
esac
EOF
cat > "$a2_bin/ioreg" <<'EOF'
#!/bin/bash
echo '    "gpu-core-count" = 16'
EOF
cat > "$a2_bin/sw_vers" <<'EOF'
#!/bin/bash
echo "27.3"
EOF
chmod +x "$a2_bin/sysctl" "$a2_bin/ioreg" "$a2_bin/sw_vers"

# BO7 CrossArch: Metal 4 safety triad (rtz=1, rgb=1, full-stage nan=1,1, snm=<unset>) + SIL_IR_FLUSH_FRAG_NAN=1 default (.ffn1); opt-in overrides isolated
sed -n '/^bo7_launch_crossarch() {/,/^}/p' "$kit/bo7-kronos.sh" |
  sed -n '/^  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal$/,/^  if \[ "\$fg_mode" != "0" \]/p' |
  sed '$d' > "$tmp/bo7-a2-env.sh"
test -s "$tmp/bo7-a2-env.sh"

run_bo7_a2() {
  env -i PATH="$a2_bin:/usr/bin:/bin" "$@" /bin/bash -eu -c '
    chip_gen=1 mem_gb=16 gpu_tier=1 ca_mtl4=1 ca_mfx=1 ca_dlss_fg=auto
    bo7_crossarch_engine=/tmp/eng win_cod25="Z:\\bo7" WINEDLLOVERRIDES="ci=n" gpctl=/nonexistent
    kit="'"$a2_kit"'"
    f() {
      . "'"$tmp/bo7-a2-env.sh"'"
      printf "%s/%s/%s/%s/%s\n" "${D3DM_MIN_LOD_CLAMP-<unset>}" "${SIL_IR_UNALIGNED_TYPED-<unset>}" \
        "${SIL_IR_REDUCE_SINCOS-<unset>}" "${SIL_IR_FLUSH_FRAG_NAN-<unset>}" "$DIRHELPER_USER_DIR_SUFFIX"
    }
    f
  '
}
test "$(run_bo7_a2 BO7_OS_BUILD=26C62)" = \
  "<unset>/<unset>/<unset>/1/io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ffn1.os26C62"
test "$(run_bo7_a2 BO7_OS_BUILD=26C62 D3DM_MIN_LOD_CLAMP=0 SIL_IR_UNALIGNED_TYPED=0 SIL_IR_REDUCE_SINCOS=0)" = \
  "0/0/0/1/io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.mlc0.uat0.rsc0.ffn1.os26C62"
test "$(run_bo7_a2 BO7_OS_BUILD=26C62 BO7_IR_FLUSH_FRAG_NAN=0 D3DM_LOD_BIAS=0 SIL_IR_FLOAT_TO_UNORM=0 SIL_IR_COMPAT_CLEAR_MASK=0x200)" = \
  "<unset>/<unset>/<unset>/0/io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ldb0.ftu0.ffn0.cm200.os26C62"
test "$(run_bo7_a2 BO7_OS_BUILD=26C62 BO7_IR_FLUSH_FRAG_NAN=off)" = \
  "<unset>/<unset>/<unset>/<unset>/io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.os26C62"

# Cold War: default untouched (no mlc/uat/rsc/snm), isolated when env-overridden, SIL_IR_* gated on COLDWAR_METAL4_OPT!=0
run_cw_a2() {
  env -i PATH="$a2_bin:/usr/bin:/bin" "$@" /bin/bash -eu -c '
    kit="'"$a2_kit"'" home="'"$tmp"'" gptk="'"$tmp/no-gptk"'"
    . "'"$kit/tools/coldwar-crossarch.sh"'"
    coldwar_graphics
    printf "%s/%s/%s/%s\n" "${D3DM_MIN_LOD_CLAMP-<unset>}" "${SIL_IR_UNALIGNED_TYPED-<unset>}" \
      "${SIL_IR_REDUCE_SINCOS-<unset>}" "$DIRHELPER_USER_DIR_SUFFIX"
  '
}
test "$(run_cw_a2)" = "<unset>/<unset>/<unset>/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1.os26C62"
test "$(run_cw_a2 D3DM_MIN_LOD_CLAMP=0 SIL_IR_UNALIGNED_TYPED=0 SIL_IR_REDUCE_SINCOS=0)" = \
  "0/0/0/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1.mlc0.uat0.rsc0.os26C62"
test "$(run_cw_a2 D3DM_LOD_BIAS=0 SIL_IR_FLOAT_TO_UNORM=0 SIL_IR_COMPAT_CLEAR_MASK=0x200)" = \
  "<unset>/<unset>/<unset>/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1.ldb0.ftu0.cm200.os26C62"
test "$(run_cw_a2 SIL_IR_FLUSH_FRAG_NAN=0)" = \
  "<unset>/<unset>/<unset>/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1.ffn0.os26C62"
test "$(run_cw_a2 SIL_IR_FLOAT_TO_UNORM=0 COLDWAR_IR_FLUSH_FRAG_NAN=1)" = \
  "<unset>/<unset>/<unset>/io.siliconium.coldwar.crossarch.mtl1.sbm100.snan1.fnan1.rgb1.rtz1.ftu0.ffn1.os26C62"
test "$(run_cw_a2 COLDWAR_METAL4_OPT=0 D3DM_MIN_LOD_CLAMP=0 SIL_IR_UNALIGNED_TYPED=0 SIL_IR_FLUSH_FRAG_NAN=1)" = \
  "0/0/<unset>/io.siliconium.coldwar.crossarch.mtl1.snan1.fnan1.rgb1.rtz1.mlc0.os26C62"

# BO6: default untouched (no mlc/uat/rsc/snm), isolated when env-overridden
run_bo6_a2() {
  env -i PATH="$a2_bin:/usr/bin:/bin" "$@" /bin/bash -eu -c '
    kit="'"$a2_kit"'" home="'"$tmp"'" bo6_gptk4_dir="'"$tmp/no-gptk"'"
    . "'"$kit/tools/bo6-crossarch.sh"'"
    bo6_graphics
    printf "%s/%s/%s/%s\n" "${D3DM_MIN_LOD_CLAMP-<unset>}" "${SIL_IR_UNALIGNED_TYPED-<unset>}" \
      "${SIL_IR_REDUCE_SINCOS-<unset>}" "$DIRHELPER_USER_DIR_SUFFIX"
  '
}
test "$(run_bo6_a2)" = "<unset>/<unset>/<unset>/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.os26C62"
test "$(run_bo6_a2 D3DM_MIN_LOD_CLAMP=0 SIL_IR_UNALIGNED_TYPED=0 SIL_IR_REDUCE_SINCOS=0)" = \
  "0/0/0/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.mlc0.uat0.rsc0.os26C62"
test "$(run_bo6_a2 SIL_IR_FLUSH_FRAG_NAN=0)" = \
  "<unset>/<unset>/<unset>/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ffn0.os26C62"
test "$(run_bo6_a2 SIL_IR_FLOAT_TO_UNORM=0 BO6_IR_FLUSH_FRAG_NAN=1)" = \
  "<unset>/<unset>/<unset>/io.siliconium.bo6.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ftu0.ffn1.os26C62"
test "$(run_bo6_a2 BO6_METAL4_OPT=0 D3DM_MIN_LOD_CLAMP=0 SIL_IR_UNALIGNED_TYPED=0 SIL_IR_FLUSH_FRAG_NAN=1)" = \
  "0/0/<unset>/io.siliconium.bo6.crossarch.mtl1.bc1.snan1.fnan1.rgb1.rtz1.mlc0.os26C62"

# MW19 & IW8-Mod CrossArch: MW19 defaults sbm=0x100 + VRAM cap + rm=0 (Wave A2 IR knobs opt-in)
sed -n '/^mw19_crossarch_metal() {/,/^}/p' "$kit/mw19.sh" > "$tmp/mw19-a2.sh"
test -s "$tmp/mw19-a2.sh"
run_mw19_a2() {
  env -i PATH="$a2_bin:/usr/bin:/bin" "$@" /bin/bash -eu -c '
    kit="'"$a2_kit"'" chip_gen=1 mem_gb=16 gpu_cores=16 pcores=8 flush_frag_nan=1
    . "'"$tmp/mw19-a2.sh"'"
    mw19_crossarch_metal
    printf "%s\n" "$DIRHELPER_USER_DIR_SUFFIX"
  '
}
test "$(run_mw19_a2 MW19_OS_BUILD=26C62)" = "io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.os26C62"
test "$(run_mw19_a2 MW19_OS_BUILD=26C62 D3DM_MIN_LOD_CLAMP=0 SIL_IR_UNALIGNED_TYPED=0 SIL_IR_REDUCE_SINCOS=0)" = \
  "io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.mlc0.sbm100.uat0.rsc0.os26C62"
test "$(run_mw19_a2 MW19_OS_BUILD=26C62 D3DM_LOD_BIAS=0 SIL_IR_FLOAT_TO_UNORM=0 SIL_IR_COMPAT_CLEAR_MASK=0x200)" = \
  "io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.ldb0.sbm100.ftu0.cm200.os26C62"
test "$(run_mw19_a2 MW19_OS_BUILD=26C62 SIL_IR_FLUSH_FRAG_NAN=0)" = \
  "io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.ffn0.os26C62"
test "$(run_mw19_a2 MW19_OS_BUILD=26C62 SIL_IR_FLOAT_TO_UNORM=0 MW19_IR_FLUSH_FRAG_NAN=1)" = \
  "io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.sbm100.ftu0.ffn1.os26C62"
test "$(run_mw19_a2 MW19_OS_BUILD=26C62 MW19_METAL4_OPT=0 SIL_IR_FLUSH_FRAG_NAN=1)" = \
  "io.siliconium.mw19.crossarch.mtl0.bc1.nan11.pi1.fnf1.os26C62"
mw19_vram_check() {
  env -i PATH="$a2_bin:/usr/bin:/bin" "$@" /bin/bash -eu -c '
    kit="'"$a2_kit"'" chip_gen=5 gpu_cores=10 pcores=4 flush_frag_nan=1
    . "'"$tmp/mw19-a2.sh"'"
    mw19_crossarch_metal
    printf "sbc=%s vram=%s mask=%s coh=%s rm=%s drw=%s\n" "${SIL_STAGE_BC-<unset>}" "${SIL_VRAM_BUDGET_MB-<unset>}" "${SIL_BC_STAGE_MASK-<unset>}" "${SIL_IR_COHERENT_MASK-<unset>}" "${SIL_MTLFX_REACTIVE_MODE-<unset>}" "${WINE_METAL_MAX_DRAWABLES-<unset>}"
  '
}
test "$(mw19_vram_check mem_gb=12)" = "sbc=1 vram=3584 mask=0x100 coh=<unset> rm=0 drw=2"
test "$(mw19_vram_check mem_gb=16)" = "sbc=1 vram=6144 mask=0x100 coh=<unset> rm=0 drw=3"
test "$(mw19_vram_check mem_gb=20)" = "sbc=1 vram=8192 mask=0x100 coh=<unset> rm=0 drw=3"
test "$(mw19_vram_check mem_gb=24)" = "sbc=1 vram=<unset> mask=0x100 coh=<unset> rm=0 drw=3"
test "$(mw19_vram_check mem_gb=16 MW19_STAGE_BC=0 MW19_MTLFX_REACTIVE_MODE=off)" = "sbc=0 vram=6144 mask=<unset> coh=<unset> rm=<unset> drw=3"
test "$(mw19_vram_check mem_gb=16 MW19_METAL4_OPT=0)" = "sbc=<unset> vram=<unset> mask=<unset> coh=<unset> rm=<unset> drw=3"

sed -n '/^sil_iw8_os_build() {/,/^}/p; /^sil_iw8_crossarch_metal() {/,/^}/p' "$kit/tools/iw8mod.sh" > "$tmp/iw8-a2.sh"
test -s "$tmp/iw8-a2.sh"
run_iw8_a2() {
  env -i PATH="$a2_bin:/usr/bin:/bin" "$@" /bin/bash -eu -c '
    chip_gen=1 iw8_cache_id=io.siliconium.iw8mod iw8_profile_version=1.64.0 iw8_drawables=3 flush_frag_nan=1
    . "'"$kit/tools/dx12-common.sh"'"
    . "'"$tmp/iw8-a2.sh"'"
    sil_iw8_crossarch_metal
    printf "%s\n" "$DIRHELPER_USER_DIR_SUFFIX"
  '
}
test "$(run_iw8_a2 IW8MOD_OS_BUILD=26C62)" = "io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi1.fnf1.os26C62"
test "$(run_iw8_a2 IW8MOD_OS_BUILD=26C62 D3DM_MIN_LOD_CLAMP=0 SIL_IR_UNALIGNED_TYPED=0 SIL_IR_REDUCE_SINCOS=0)" = \
  "io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi1.fnf1.mlc0.uat0.rsc0.os26C62"
test "$(run_iw8_a2 IW8MOD_OS_BUILD=26C62 IW8MOD_D3DM_RGB32_TYPED_BUFFERS=0)" = \
  "io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi1.fnf1.rgb0.os26C62"
test "$(run_iw8_a2 IW8MOD_OS_BUILD=26C62 IW8MOD_D3DM_BOUNDS_CHECK=1 IW8MOD_STAGE_BC=1)" = \
  "io.siliconium.iw8mod.crossarch.mtl1.bc1.nan00.pi1.fnf1.sbm100.os26C62"
test "$(run_iw8_a2 IW8MOD_OS_BUILD=26C62 SIL_IR_FLUSH_FRAG_NAN=0)" = \
  "io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi1.fnf1.ffn0.os26C62"
test "$(run_iw8_a2 IW8MOD_OS_BUILD=26C62 SIL_IR_FLOAT_TO_UNORM=0 IW8MOD_IR_FLUSH_FRAG_NAN=1)" = \
  "io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi1.fnf1.ftu0.ffn1.os26C62"
test "$(run_iw8_a2 IW8MOD_OS_BUILD=26C62 IW8MOD_METAL4_OPT=0 SIL_IR_FLUSH_FRAG_NAN=1)" = \
  "io.siliconium.iw8mod.crossarch.mtl1.bc0.nan00.pi1.fnf1.os26C62"
# Verify IW8-Mod dynamic VRAM budget tiers, default sbm=0x100 + coh=0x100 + rm=0, and clean opt-outs
iw8_vram_check() {
  env -i PATH="$a2_bin:/usr/bin:/bin" "$@" /bin/bash -eu -c '
    chip_gen=1 iw8_cache_id=io.siliconium.iw8mod.144 iw8_profile_version=1.44.0 iw8_drawables=3 flush_frag_nan=1
    . "'"$kit/tools/dx12-common.sh"'"
    . "'"$tmp/iw8-a2.sh"'"
    sil_iw8_crossarch_metal
    printf "sbc=%s vram=%s mask=%s coh=%s rm=%s\n" "${SIL_STAGE_BC-<unset>}" "${SIL_VRAM_BUDGET_MB-<unset>}" "${SIL_BC_STAGE_MASK-<unset>}" "${SIL_IR_COHERENT_MASK-<unset>}" "${SIL_MTLFX_REACTIVE_MODE-<unset>}"
  '
}
test "$(iw8_vram_check mem_gb=8)"  = "sbc=1 vram=3584 mask=0x100 coh=0x100 rm=0"
test "$(iw8_vram_check mem_gb=16)" = "sbc=1 vram=6144 mask=0x100 coh=0x100 rm=0"
test "$(iw8_vram_check mem_gb=20)" = "sbc=1 vram=8192 mask=0x100 coh=0x100 rm=0"
test "$(iw8_vram_check mem_gb=24)" = "sbc=1 vram=<unset> mask=0x100 coh=0x100 rm=0"
test "$(iw8_vram_check mem_gb=16 IW8MOD_VRAM_BUDGET_MB=0)" = "sbc=1 vram=<unset> mask=0x100 coh=0x100 rm=0"
test "$(iw8_vram_check mem_gb=16 IW8MOD_STAGE_BC=0 IW8MOD_IR_COHERENT_MASK=off IW8MOD_MTLFX_REACTIVE_MODE=off)" = "sbc=0 vram=6144 mask=<unset> coh=<unset> rm=<unset>"
test "$(iw8_vram_check mem_gb=16 IW8MOD_METAL4_OPT=0)" = "sbc=<unset> vram=<unset> mask=<unset> coh=<unset> rm=<unset>"

# MW4 CrossArch: M1-M4 (chip_gen=1..4) default to SIL_SAMPLE_NAN_STAGE_MASK=0x100 (.snm100) while
# M5+ and chip_gen=0 leave snm unset; all M1-M5 keep free HW RTZ rtz=1; Hook 8/9 (.eft2/.fsan1)
# stay armed even when MW4_METAL4_OPT=0 fails closed to gotg.exe, and fail closed on bad IR UUID.
sed -n '/^  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal$/,/^  export DIRHELPER_USER_DIR_SUFFIX=/p' "$kit/mw4.sh" > "$tmp/mw4-a2-env.sh"
test -s "$tmp/mw4-a2-env.sh"
mkdir -p "$a2_kit/payload/mw4" \
  "$tmp/mw4-a2-eng-ok/lib/external/D3DMetal.framework/Resources" \
  "$tmp/mw4-a2-eng-bad/lib/external/D3DMetal.framework/Resources"
: > "$a2_kit/payload/mw4/libmw4-runtime-arm64.dylib"
/usr/bin/perl -e '
  sub mkfat {
    my ($p, $x86, $arm) = @_;
    open my $fh, ">", $p or die $!;
    binmode $fh;
    print $fh pack("NN", 0xCAFEBABE, 2);
    print $fh pack("NNNNN", 0x01000007, 3, 64, 56, 3);
    print $fh pack("NNNNN", 0x0100000C, 0, 128, 56, 3);
    print $fh ("\0" x 16);
    print $fh pack("VVVVVVVV VV H32", 0xFEEDFACF, 0x01000007, 3, 6, 1, 24, 0, 0, 0x1B, 24, $x86);
    print $fh ("\0" x 8);
    print $fh pack("VVVVVVVV VV H32", 0xFEEDFACF, 0x0100000C, 0, 6, 1, 24, 0, 0, 0x1B, 24, $arm);
    close $fh;
  }
  mkfat("$ARGV[0]/mw4-a2-eng-ok/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib",
        "FB83BFE5000000000000000000000000", "2C8A7377716C33F79B43A553F437692A");
  mkfat("$ARGV[0]/mw4-a2-eng-bad/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib",
        "2C8A7377716C33F79B43A553F437692A", "DEADBEEF000040008000000000000001");
' "$tmp"
run_mw4_a2() {
  env -i PATH="$a2_bin:/usr/bin:/bin" "$@" /bin/bash -eu -c '
    . "'"$kit/tools/dx12-common.sh"'"
    chip_gen="${TEST_CHIP_GEN:-1}" mem_gb="${TEST_MEM_GB:-16}" gpu_tier=1 ca_mtl4=1 ca_mfx=1 ca_dlss_fg=auto gptk4_ver=D3DMetal-4.0b4
    mw4_ca_engine="${TEST_ENG:-'"$tmp/mw4-a2-eng-ok"'}" kit="'"$a2_kit"'"
    f() {
      . "'"$tmp/mw4-a2-env.sh"'"
      printf "%s/%s/%s/%s/%s/%s/%s/%s/%s/%s\n" "${D3DM_MIN_LOD_CLAMP-<unset>}" "${SIL_IR_UNALIGNED_TYPED-<unset>}" \
        "${SIL_IR_REDUCE_SINCOS-<unset>}" "${SIL_IR_FLUSH_FRAG_NAN-<unset>}" \
        "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}" "${SIL_CAP_FIX-<unset>}" \
        "${SIL_EFT_W3D_FIX-<unset>}" "${SIL_FOG_SAN_FIX-<unset>}" "${MW4_WATER_UNALIAS-<unset>}" \
        "$DIRHELPER_USER_DIR_SUFFIX"
    }
    f
  '
}
test "$(run_mw4_a2 MW4_OS_BUILD=26C62)" = \
  "<unset>/<unset>/<unset>/1/0x100/<unset>/1/1/msaa/io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
for m_gen in 2 3 4; do
  test "$(run_mw4_a2 TEST_CHIP_GEN="$m_gen" MW4_OS_BUILD=26C62)" = \
    "<unset>/<unset>/<unset>/1/0x100/<unset>/1/1/msaa/io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
done
test "$(run_mw4_a2 TEST_CHIP_GEN=5 TEST_MEM_GB=24 MW4_OS_BUILD=26C62)" = \
  "<unset>/<unset>/<unset>/1/<unset>/<unset>/1/1/1/io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$(run_mw4_a2 TEST_CHIP_GEN=0 MW4_OS_BUILD=26C62)" = \
  "<unset>/<unset>/<unset>/1/<unset>/<unset>/1/1/msaa/io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$(run_mw4_a2 TEST_CHIP_GEN=4 MW4_OS_BUILD=26C62 MW4_FOG_SAN_FIX=0)" = \
  "<unset>/<unset>/<unset>/1/0x100/<unset>/1/0/msaa/io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.eft2.ovMW4nativeopt.g40b4.os26C62"
test "$(run_mw4_a2 TEST_CHIP_GEN=4 TEST_ENG="$tmp/mw4-a2-eng-bad" MW4_OS_BUILD=26C62)" = \
  "<unset>/<unset>/<unset>/1/0x100/<unset>/0/0/msaa/io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62"
test "$(run_mw4_a2 MW4_OS_BUILD=26C62 MW4_SAMPLE_NAN_STAGE_MASK=off)" = \
  "<unset>/<unset>/<unset>/1/<unset>/<unset>/1/1/msaa/io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$(run_mw4_a2 MW4_OS_BUILD=26C62 MW4_SAMPLE_NAN_STAGE_MASK=auto)" = \
  "<unset>/<unset>/<unset>/1/0x100/<unset>/1/1/msaa/io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$(run_mw4_a2 TEST_CHIP_GEN=2 MW4_OS_BUILD=26C62 MW4_SAMPLE_NAN_STAGE_MASK=auto)" = \
  "<unset>/<unset>/<unset>/1/0x100/<unset>/1/1/msaa/io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$(run_mw4_a2 MW4_OS_BUILD=26C62 MW4_CAP_FIX=0)" = \
  "<unset>/<unset>/<unset>/1/0x100/0/1/1/msaa/io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$(run_mw4_a2 MW4_OS_BUILD=26C62 MW4_CAP_FIX=1)" = \
  "<unset>/<unset>/<unset>/1/0x100/1/1/1/msaa/io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$(run_mw4_a2 MW4_OS_BUILD=26C62 MW4_RUNTIME_GUARD=0 MW4_CAP_FIX=0 SIL_CAP_FIX=0)" = \
  "<unset>/<unset>/<unset>/<unset>/<unset>/<unset>/<unset>/<unset>/<unset>/io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb1.rtz1.g40b4.os26C62"
test "$(run_mw4_a2 MW4_OS_BUILD=26C62 D3DM_MIN_LOD_CLAMP=0 SIL_IR_UNALIGNED_TYPED=0 SIL_IR_REDUCE_SINCOS=0)" = \
  "0/0/0/1/0x100/<unset>/1/1/msaa/io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.mlc0.uat0.rsc0.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$(run_mw4_a2 MW4_OS_BUILD=26C62 MW4_IR_FLUSH_FRAG_NAN=0)" = \
  "<unset>/<unset>/<unset>/0/0x100/<unset>/1/1/msaa/io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn0.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$(run_mw4_a2 MW4_OS_BUILD=26C62 MW4_METAL4_OPT=0 D3DM_MIN_LOD_CLAMP=0 SIL_IR_UNALIGNED_TYPED=0 SIL_IR_FLUSH_FRAG_NAN=0)" = \
  "0/<unset>/<unset>/<unset>/<unset>/<unset>/1/1/msaa/io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb1.rtz1.mlc0.eft2.fsan1.g40b4.os26C62"
test "$(run_mw4_a2 MW4_OS_BUILD=26C62 MW4_D3DM_FORCE_RTZ_TEXWRITE=0)" = \
  "<unset>/<unset>/<unset>/1/0x100/<unset>/1/1/msaa/io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz0.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$(run_mw4_a2 MW4_OS_BUILD=26C62 MW4_IR_COMPAT_SET_MASK=0x100 SIL_IR_COMPAT_STAGE_MASK=fs)" = \
  "<unset>/<unset>/<unset>/1/0x100/<unset>/1/1/msaa/io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.csm100.cms004.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$(run_mw4_a2 TEST_CHIP_GEN=2 MW4_OS_BUILD=26C62 MW4_IR_COHERENT_MASK=0x100 MW4_SAMPLE_NAN_STAGE_MASK=0x100)" = \
  "<unset>/<unset>/<unset>/1/0x100/<unset>/1/1/msaa/io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.coh100.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"

echo "PASS  Wave A2 defaults on BO7+MW4, BO7/MW4 FFN=1 defaults (.ffn1), MW4 M1-M4 snm=0x100 / M1-M5 HW RTZ=1 / Hook 8+9 eft2+fsan1 / MW4_CAP_FIX / MW4_WATER_UNALIAS / sbm100/rgb1/MW4-native-opt, opt-in overrides, and universal DX12 cache-tag isolation (BO7/MW4/CW/BO6/MW19/IW8-Mod)"

# 12. M10 differential verification: compile the ACTUAL native C parse_stage_mask() and
#     parse_opt_compat_clear_env() directly from dx12-metal4-opt-arm64.c and assert
#     100% agreement with sil_dx12_norm_mask() across decimal, hex, octal, 19/20-digit
#     ULONG_MAX & overflow boundaries, signed inputs, whitespace/tabs, and multi-token
#     symbolic lists, plus SIL_SAMPLE_NAN_STAGE_MASK / SIL_BC_STAGE_MASK across all 6 launchers.
cat > "$tmp/m10_diff.c" <<'EOF'
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

#define SIL_BC_STAGE_MASK_ALL          0x1FEU
#define SIL_BC_STAGE_MASK_GRAPHICS     0x0FEU
#define SIL_BC_STAGE_MASK_COMPUTE_ONLY 0x100U
#define SIL_IR_COMPAT_CLEAR_SUPPORTED  0x780U
EOF
sed -n '/^static uint32_t parse_opt_compat_clear_env/,/^}/p' "$src_c" >> "$tmp/m10_diff.c"
sed -n '/^static uint32_t parse_stage_mask/,/^}/p' "$src_c" >> "$tmp/m10_diff.c"
cat >> "$tmp/m10_diff.c" <<'EOF'

int main(int argc, char **argv) {
    if (argc != 3) return 2;
    const char *mode = argv[1];
    const char *val  = argv[2];
    if (strcmp(mode, "compat") == 0) {
        setenv("TEST_COMPAT_VAR", val, 1);
        uint32_t m = parse_opt_compat_clear_env("TEST_COMPAT_VAR");
        printf("%x\n", m);
    } else if (strcmp(mode, "stage3") == 0) {
        uint32_t m = parse_stage_mask(val, SIL_BC_STAGE_MASK_ALL, SIL_BC_STAGE_MASK_ALL);
        printf("%03x\n", m);
    } else if (strcmp(mode, "sbm") == 0) {
        uint32_t m = parse_stage_mask(val, SIL_BC_STAGE_MASK_COMPUTE_ONLY, SIL_BC_STAGE_MASK_ALL);
        printf("%x\n", m);
    } else {
        uint32_t m = parse_stage_mask(val, SIL_BC_STAGE_MASK_ALL, SIL_BC_STAGE_MASK_ALL);
        printf("%x\n", m);
    }
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=15.0 -o "$tmp/m10_diff" "$tmp/m10_diff.c"
codesign -fs - "$tmp/m10_diff" >/dev/null 2>&1

# Confirm mw4-runtime-arm64.c uses the exact same parse_stage_mask & compat-mask parsing logic
mw4_c="$root/kit/tools/mw4-runtime-arm64.c"
diff -u \
  <(sed -n '/^static uint32_t parse_stage_mask/,/^}/p' "$src_c" | sed 's/\[dx12-m4opt\]/[LOG]/') \
  <(sed -n '/^static uint32_t parse_stage_mask/,/^}/p' "$mw4_c" | sed 's/\[mw4-rt\]/[LOG]/')
diff -u \
  <(sed -n '/^static uint32_t parse_opt_compat_clear_env/,/^}/p' "$src_c" | sed -e 's/parse_opt_compat_clear_env(const char \*name)/parse_opt_compat_mask_env(const char *name, uint32_t supported_bits)/' -e 's/SIL_IR_COMPAT_CLEAR_SUPPORTED/supported_bits/') \
  <(sed -n '/^static uint32_t parse_opt_compat_mask_env/,/^}/p' "$mw4_c")

(
  . "$kit/tools/dx12-common.sh"
  m10_cases=(
    "0" "2" "4" "100" "200" "256" "510" "511" "512" "1920"
    "1000000000000000000" "1000000000000000002" "1000000000000000256"
    "9223372036854775807" "9223372036854775808"
    "18446744073709551614" "18446744073709551615" "18446744073709551616"
    "99999999999999999999999"
    "-0" "+0" "-1" "-100" "+100" "-0x100" "+0x100" "-0x200" " -0x200" " +0x200"
    "-18446744073709551615" "-18446744073709551614" "-18446744073709551616"
    "-" "+"
    "0x0" "0x004" "0x100" "0X100" "0x1ff" "0x0fe" "0x200" "0x780"
    "0x00000000000000000000100" "0xffffffffffffffff" "0x10000000000000000"
    "0x" "0x10g"
    "00" "0100" "0777" "000000000000000000000000100"
    "01777777777777777777777" "02000000000000000000000" "010000000000000000000000"
    "08" "0128"
    "  0x100" $'\t0x100' $'\t100' "0x100 " "100 " "   " $'\t' $'cs\tfs'
    "  cs  " " all " " none " " graphics "
    "all" "ALL" "none" "NONE" "graphics" "GRAPHICS"
    "vs" "vertex" "fs" "ps" "fragment" "pixel" "hs" "hull" "ds" "domain"
    "ms" "mesh" "as" "amplification" "gs" "geometry" "cs" "compute"
    "cs,fs" "vertex,fragment,compute" "vertex,fragment,geometry"
    "vertex|pixel+hull domain,mesh|amplification+geometry,compute"
    "graphics,cs" ",,,|+++" "all,cs" "none,cs" "bogus" "cs,bogus" "vs,*"
  )
  for mode in stage stage3 sbm compat; do
    for raw in "${m10_cases[@]}"; do
      got_sh=$(sil_dx12_norm_mask "$raw" "$mode")
      got_c=$("$tmp/m10_diff" "$mode" "$raw" 2>/dev/null)
      if [ "$got_sh" != "$got_c" ]; then
        printf 'FAIL: M10 differential mismatch mode=%s input=[%q] sh=[%s] c=[%s]\n' \
          "$mode" "$raw" "$got_sh" "$got_c" >&2
        exit 1
      fi
    done
  done
  # Explicit spot-checks for the Codex Round 2 reported collision classes
  test "$(sil_dx12_norm_mask "vertex,fragment,compute" sbm)" = "106"
  test "$(sil_dx12_norm_mask "vertex,fragment,geometry" sbm)" = "86"
  test "$(sil_dx12_norm_mask "1000000000000000000" stage)" = "0"
  test "$(sil_dx12_norm_mask "1000000000000000000" stage3)" = "000"
  test "$(sil_dx12_norm_mask "1000000000000000000" compat)" = "0"
  test "$(sil_dx12_norm_mask "100" stage3)" = "064"
  test "$(sil_dx12_norm_mask "0x100" stage3)" = "100"
)

# Verify SIL_SAMPLE_NAN_STAGE_MASK (.snm064 vs .snm100 vs .snm106 vs .snm086) across all 6 DX12 launchers
# and symbolic SIL_BC_STAGE_MASK (.sbm106 vs .sbm86) across the 4 sbm launchers.
for runner in \
  "bo7:run_bo7_a2:BO7_OS_BUILD=26C62" \
  "mw4:run_mw4_a2:MW4_OS_BUILD=26C62" \
  "cw:run_cw_a2:" \
  "bo6:run_bo6_a2:" \
  "mw19:run_mw19_a2:MW19_OS_BUILD=26C62" \
  "iw8:run_iw8_a2:IW8MOD_OS_BUILD=26C62"; do
  IFS=: read -r lbl fn extra <<< "$runner"
  if [ -n "$extra" ]; then
    o_dec=$("$fn" "$extra" SIL_SAMPLE_NAN_STAGE_MASK=100)
    o_hex=$("$fn" "$extra" SIL_SAMPLE_NAN_STAGE_MASK=0x100)
    o_vfc=$("$fn" "$extra" SIL_SAMPLE_NAN_STAGE_MASK=vertex,fragment,compute)
    o_vfg=$("$fn" "$extra" SIL_SAMPLE_NAN_STAGE_MASK=vertex,fragment,geometry)
  else
    o_dec=$("$fn" SIL_SAMPLE_NAN_STAGE_MASK=100)
    o_hex=$("$fn" SIL_SAMPLE_NAN_STAGE_MASK=0x100)
    o_vfc=$("$fn" SIL_SAMPLE_NAN_STAGE_MASK=vertex,fragment,compute)
    o_vfg=$("$fn" SIL_SAMPLE_NAN_STAGE_MASK=vertex,fragment,geometry)
  fi
  printf '%s\n' "$o_dec" | grep -Fq '.snm064.' || { echo "FAIL: $lbl snm(100) missing .snm064.: $o_dec" >&2; exit 1; }
  printf '%s\n' "$o_hex" | grep -Fq '.snm100.' || { echo "FAIL: $lbl snm(0x100) missing .snm100.: $o_hex" >&2; exit 1; }
  printf '%s\n' "$o_vfc" | grep -Fq '.snm106.' || { echo "FAIL: $lbl snm(v,f,c) missing .snm106.: $o_vfc" >&2; exit 1; }
  printf '%s\n' "$o_vfg" | grep -Fq '.snm086.' || { echo "FAIL: $lbl snm(v,f,g) missing .snm086.: $o_vfg" >&2; exit 1; }
  [ "$o_dec" != "$o_hex" ] && [ "$o_vfc" != "$o_vfg" ]
done

for sbm_runner in \
  "bo7:run_bo7_a2:BO7_OS_BUILD=26C62" \
  "mw4:run_mw4_a2:MW4_OS_BUILD=26C62" \
  "cw:run_cw_a2:" \
  "bo6:run_bo6_a2:" \
  "mw19:run_mw19_a2:MW19_OS_BUILD=26C62 SIL_STAGE_BC=1" \
  "iw8:run_iw8_a2:IW8MOD_OS_BUILD=26C62 IW8MOD_D3DM_BOUNDS_CHECK=1 SIL_STAGE_BC=1"; do
  IFS=: read -r lbl fn extra <<< "$sbm_runner"
  if [ -n "$extra" ]; then
    # shellcheck disable=SC2086
    b_vfc=$("$fn" $extra SIL_BC_STAGE_MASK=vertex,fragment,compute)
    # shellcheck disable=SC2086
    b_vfg=$("$fn" $extra SIL_BC_STAGE_MASK=vertex,fragment,geometry)
    # shellcheck disable=SC2086
    b_vs=$("$fn" $extra SIL_SAMPLE_NAN_STAGE_MASK=100 SIL_BC_STAGE_MASK=vertex)
    # shellcheck disable=SC2086
    b_cs=$("$fn" $extra SIL_SAMPLE_NAN_STAGE_MASK=100 SIL_BC_STAGE_MASK=compute)
  else
    b_vfc=$("$fn" SIL_BC_STAGE_MASK=vertex,fragment,compute)
    b_vfg=$("$fn" SIL_BC_STAGE_MASK=vertex,fragment,geometry)
    b_vs=$("$fn" SIL_SAMPLE_NAN_STAGE_MASK=100 SIL_BC_STAGE_MASK=vertex)
    b_cs=$("$fn" SIL_SAMPLE_NAN_STAGE_MASK=100 SIL_BC_STAGE_MASK=compute)
  fi
  printf '%s\n' "$b_vfc" | grep -Fq '.sbm106.' || { echo "FAIL: $lbl sbm(v,f,c) missing .sbm106.: $b_vfc" >&2; exit 1; }
  printf '%s\n' "$b_vfg" | grep -Fq '.sbm86.'  || { echo "FAIL: $lbl sbm(v,f,g) missing .sbm86.: $b_vfg" >&2; exit 1; }
  printf '%s\n' "$b_vs"  | grep -Fq '.sbm2.'   || { echo "FAIL: $lbl sbm(vertex) missing .sbm2.: $b_vs" >&2; exit 1; }
  printf '%s\n' "$b_cs"  | grep -Fq '.sbm100.' || { echo "FAIL: $lbl sbm(compute) missing .sbm100.: $b_cs" >&2; exit 1; }
  [ "$b_vfc" != "$b_vfg" ] && [ "$b_vs" != "$b_cs" ]
done
# Verify MW19 / IW8-Mod omit .sbm when SIL_STAGE_BC=0 or D3DM_BOUNDS_CHECK=0
case "$(run_mw19_a2 MW19_OS_BUILD=26C62 SIL_STAGE_BC=0 SIL_BC_STAGE_MASK=vertex)" in *.sbm*) echo "FAIL: mw19 SIL_STAGE_BC=0 leaked .sbm" >&2; exit 1 ;; esac
case "$(run_mw19_a2 MW19_OS_BUILD=26C62 MW19_D3DM_BOUNDS_CHECK=0 SIL_STAGE_BC=1 SIL_BC_STAGE_MASK=vertex)" in *.sbm*) echo "FAIL: mw19 bc=0 leaked .sbm" >&2; exit 1 ;; esac
case "$(run_iw8_a2 IW8MOD_OS_BUILD=26C62 IW8MOD_D3DM_BOUNDS_CHECK=0 SIL_STAGE_BC=1 SIL_BC_STAGE_MASK=vertex)" in *.sbm*) echo "FAIL: iw8 bc=0 leaked .sbm" >&2; exit 1 ;; esac
# Verify BO7, BO6, Cold War distinguish D3DM_SAMPLE_NAN_TO_ZERO vs D3DM_FLUSH_POS_INF_TO_NAN
# AND never reuse historical ambiguous .nan1 when both are enabled (.snan1.fnan1 instead).
bo7_sn=$(run_bo7_a2 BO7_OS_BUILD=26C62 BO7_D3DM_SAMPLE_NAN_TO_ZERO=1 BO7_D3DM_FLUSH_POS_INF_TO_NAN=0)
bo7_fi=$(run_bo7_a2 BO7_OS_BUILD=26C62 BO7_D3DM_SAMPLE_NAN_TO_ZERO=0 BO7_D3DM_FLUSH_POS_INF_TO_NAN=1)
bo7_both=$(run_bo7_a2 BO7_OS_BUILD=26C62 BO7_D3DM_SAMPLE_NAN_TO_ZERO=1 BO7_D3DM_FLUSH_POS_INF_TO_NAN=1)
printf '%s\n' "$bo7_sn"   | grep -Fq '.snan1.'        || { echo "FAIL: bo7 snan1 missing: $bo7_sn" >&2; exit 1; }
printf '%s\n' "$bo7_fi"   | grep -Fq '.fnan1.'        || { echo "FAIL: bo7 fnan1 missing: $bo7_fi" >&2; exit 1; }
printf '%s\n' "$bo7_both" | grep -Fq '.snan1.fnan1.'  || { echo "FAIL: bo7 snan1.fnan1 missing: $bo7_both" >&2; exit 1; }
case "$bo7_both" in *.nan1.*) echo "FAIL: bo7 reused ambiguous .nan1.: $bo7_both" >&2; exit 1 ;; esac
[ "$bo7_sn" != "$bo7_fi" ] && [ "$bo7_sn" != "$bo7_both" ] && [ "$bo7_fi" != "$bo7_both" ]
bo6_sn=$(run_bo6_a2 BO6_D3DM_SAMPLE_NAN_TO_ZERO=1 BO6_D3DM_FLUSH_POS_INF_TO_NAN=0)
bo6_fi=$(run_bo6_a2 BO6_D3DM_SAMPLE_NAN_TO_ZERO=0 BO6_D3DM_FLUSH_POS_INF_TO_NAN=1)
bo6_both=$(run_bo6_a2 BO6_D3DM_SAMPLE_NAN_TO_ZERO=1 BO6_D3DM_FLUSH_POS_INF_TO_NAN=1)
printf '%s\n' "$bo6_sn"   | grep -Fq '.snan1.'        || { echo "FAIL: bo6 snan1 missing: $bo6_sn" >&2; exit 1; }
printf '%s\n' "$bo6_fi"   | grep -Fq '.fnan1.'        || { echo "FAIL: bo6 fnan1 missing: $bo6_fi" >&2; exit 1; }
printf '%s\n' "$bo6_both" | grep -Fq '.snan1.fnan1.'  || { echo "FAIL: bo6 snan1.fnan1 missing: $bo6_both" >&2; exit 1; }
case "$bo6_both" in *.nan1.*) echo "FAIL: bo6 reused ambiguous .nan1.: $bo6_both" >&2; exit 1 ;; esac
cw_sn=$(run_cw_a2 COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO=1 COLDWAR_D3DM_FLUSH_POS_INF_TO_NAN=0)
cw_fi=$(run_cw_a2 COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO=0 COLDWAR_D3DM_FLUSH_POS_INF_TO_NAN=1)
cw_both=$(run_cw_a2 COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO=1 COLDWAR_D3DM_FLUSH_POS_INF_TO_NAN=1)
printf '%s\n' "$cw_sn"   | grep -Fq '.snan1.'        || { echo "FAIL: cw snan1 missing: $cw_sn" >&2; exit 1; }
printf '%s\n' "$cw_fi"   | grep -Fq '.fnan1.'        || { echo "FAIL: cw fnan1 missing: $cw_fi" >&2; exit 1; }
printf '%s\n' "$cw_both" | grep -Fq '.snan1.fnan1.'  || { echo "FAIL: cw snan1.fnan1 missing: $cw_both" >&2; exit 1; }
case "$cw_both" in *.nan1.*) echo "FAIL: cw reused ambiguous .nan1.: $cw_both" >&2; exit 1 ;; esac
# Verify ALL 6 DX12 launchers encode AIR discard / MetalFE reassociate / AGX3 hoist separately
# (.air1 / .reassoc1 / .hoist1) instead of collapsing them into .opt1!
for opt_spec in \
  "bo7:run_bo7_a2:BO7:BO7_OS_BUILD=26C62" \
  "mw4:run_mw4_a2:MW4:MW4_OS_BUILD=26C62" \
  "cw:run_cw_a2:COLDWAR:" \
  "bo6:run_bo6_a2:BO6:" \
  "mw19:run_mw19_a2:MW19:MW19_OS_BUILD=26C62" \
  "iw8:run_iw8_a2:IW8MOD:IW8MOD_OS_BUILD=26C62"; do
  IFS=: read -r lbl fn pfx extra <<< "$opt_spec"
  if [ -n "$extra" ]; then
    o_air=$("$fn" "$extra" "${pfx}_AIR_DISCARD_NORETURN=1")
    o_re=$("$fn" "$extra" "${pfx}_METALFE_REASSOCIATE=1")
    o_ho=$("$fn" "$extra" "${pfx}_AGX3_HOIST=1")
    o_all=$("$fn" "$extra" "${pfx}_AIR_DISCARD_NORETURN=1" "${pfx}_METALFE_REASSOCIATE=1" "${pfx}_AGX3_HOIST=1")
  else
    o_air=$("$fn" "${pfx}_AIR_DISCARD_NORETURN=1")
    o_re=$("$fn" "${pfx}_METALFE_REASSOCIATE=1")
    o_ho=$("$fn" "${pfx}_AGX3_HOIST=1")
    o_all=$("$fn" "${pfx}_AIR_DISCARD_NORETURN=1" "${pfx}_METALFE_REASSOCIATE=1" "${pfx}_AGX3_HOIST=1")
  fi
  printf '%s\n' "$o_air" | grep -Fq '.air1'     || { echo "FAIL: $lbl air1 missing: $o_air" >&2; exit 1; }
  printf '%s\n' "$o_re"  | grep -Fq '.reassoc1' || { echo "FAIL: $lbl reassoc1 missing: $o_re" >&2; exit 1; }
  printf '%s\n' "$o_ho"  | grep -Fq '.hoist1'   || { echo "FAIL: $lbl hoist1 missing: $o_ho" >&2; exit 1; }
  printf '%s\n' "$o_all" | grep -Fq '.air1.reassoc1.hoist1' || { echo "FAIL: $lbl combined opt tags missing: $o_all" >&2; exit 1; }
  case "$o_air|$o_re|$o_ho|$o_all" in *.opt1*) echo "FAIL: $lbl still emitted collapsed .opt1" >&2; exit 1 ;; esac
  [ "$o_air" != "$o_re" ] && [ "$o_air" != "$o_ho" ] && [ "$o_re" != "$o_ho" ] && [ "$o_re" != "$o_all" ]
done
# Verify M10 position invariance + fragment-NaN/profile isolation across MW19, IW8-Mod, and BO7
mw19_11=$(run_mw19_a2 MW19_OS_BUILD=26C62 MW19_D3DM_POSITION_INVARIANCE=1 MW19_FLUSH_FRAG_NAN=1)
mw19_01=$(run_mw19_a2 MW19_OS_BUILD=26C62 MW19_D3DM_POSITION_INVARIANCE=0 MW19_FLUSH_FRAG_NAN=1)
mw19_10=$(run_mw19_a2 MW19_OS_BUILD=26C62 MW19_D3DM_POSITION_INVARIANCE=1 MW19_FLUSH_FRAG_NAN=0)
mw19_00=$(run_mw19_a2 MW19_OS_BUILD=26C62 MW19_D3DM_POSITION_INVARIANCE=0 MW19_FLUSH_FRAG_NAN=0)
mw19_ov=$(run_mw19_a2 MW19_OS_BUILD=26C62 MW19_D3DM_EXE_OVERRIDE=custom.exe)
test "$(printf '%s\n' "$mw19_11" "$mw19_01" "$mw19_10" "$mw19_00" "$mw19_ov" | sort -u | wc -l | tr -d ' ')" -eq 5

iw8_11=$(run_iw8_a2 IW8MOD_OS_BUILD=26C62 IW8MOD_D3DM_POSITION_INVARIANCE=1 IW8MOD_FLUSH_FRAG_NAN=1)
iw8_01=$(run_iw8_a2 IW8MOD_OS_BUILD=26C62 IW8MOD_D3DM_POSITION_INVARIANCE=0 IW8MOD_FLUSH_FRAG_NAN=1)
iw8_10=$(run_iw8_a2 IW8MOD_OS_BUILD=26C62 IW8MOD_D3DM_POSITION_INVARIANCE=1 IW8MOD_FLUSH_FRAG_NAN=0)
iw8_00=$(run_iw8_a2 IW8MOD_OS_BUILD=26C62 IW8MOD_D3DM_POSITION_INVARIANCE=0 IW8MOD_FLUSH_FRAG_NAN=0)
iw8_ov=$(run_iw8_a2 IW8MOD_OS_BUILD=26C62 IW8MOD_D3DM_EXE_OVERRIDE=custom.exe)
test "$(printf '%s\n' "$iw8_11" "$iw8_01" "$iw8_10" "$iw8_00" "$iw8_ov" | sort -u | wc -l | tr -d ' ')" -eq 5

bo7_0d=$(run_bo7_a2 BO7_OS_BUILD=26C62 BO7_D3DM_POSITION_INVARIANCE=0)
bo7_1d=$(run_bo7_a2 BO7_OS_BUILD=26C62 BO7_D3DM_POSITION_INVARIANCE=1)
bo7_0g=$(run_bo7_a2 BO7_OS_BUILD=26C62 BO7_D3DM_POSITION_INVARIANCE=0 BO7_D3DM_EXE_OVERRIDE=gotg.exe)
bo7_1g=$(run_bo7_a2 BO7_OS_BUILD=26C62 BO7_D3DM_POSITION_INVARIANCE=1 BO7_D3DM_EXE_OVERRIDE=gotg.exe)
bo7_0c=$(run_bo7_a2 BO7_OS_BUILD=26C62 BO7_D3DM_POSITION_INVARIANCE=0 BO7_D3DM_EXE_OVERRIDE=custom.exe)
test "$(printf '%s\n' "$bo7_0d" "$bo7_1d" "$bo7_0g" "$bo7_1g" "$bo7_0c" | sort -u | wc -l | tr -d ' ')" -eq 5
echo "PASS  M10 differential C-vs-shell mask parity (all modes, ULONG_MAX/overflow, tabs/spaces, symbolic lists) + 6-launcher .snm/.sbm, .snan1/.fnan1, .air1/.reassoc1/.hoist1, and .pi/.fnf/.ov isolation"
echo "ALL DX12 METAL 4 OPT INTERPOSER CHECKS PASSED"
