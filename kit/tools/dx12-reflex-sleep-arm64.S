.text

// Pure static W^X ARM64 trampolines for libdx12-reflex-sleep-arm64.dylib.
// Zero mmap / zero MAP_JIT. Preserves Windows TEB (x18) across all calls.
//
// External hidden globals from dx12-reflex-sleep.c:
//   _g_dx12_orig_present1_resume (uint64_t)
//   _g_dx12_orig_fg_mpl_resume   (uint64_t)
//   _g_dx12_orig_fg_mtl_resume   (uint64_t)

// Windows TEB (x18)-preserving wrapper for D3DMetal NvAPI_D3D_SetSleepMode.
.p2align 4
.globl _dx12_nvapi_set_sleep_mode_tramp
_dx12_nvapi_set_sleep_mode_tramp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x18, [sp, #16]
    bl  _dx12_nvapi_set_sleep_mode_c
    ldr x18, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// Windows TEB (x18)-preserving wrapper for D3DMetal NvAPI_D3D_GetSleepStatus.
.p2align 4
.globl _dx12_nvapi_get_sleep_status_tramp
_dx12_nvapi_get_sleep_status_tramp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x18, [sp, #16]
    bl  _dx12_nvapi_get_sleep_status_c
    ldr x18, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// Windows TEB (x18)-preserving wrapper for D3DMetal NvAPI_D3D_Sleep.
.p2align 4
.globl _dx12_nvapi_sleep_tramp
_dx12_nvapi_sleep_tramp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x18, [sp, #16]
    bl  _dx12_nvapi_sleep_c
    ldr x18, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// Windows TEB (x18)-preserving wrapper for D3DMetal NvAPI_D3D_GetLatency.
.p2align 4
.globl _dx12_nvapi_get_latency_tramp
_dx12_nvapi_get_latency_tramp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x18, [sp, #16]
    bl  _dx12_nvapi_get_latency_c
    ldr x18, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// Pure static W^X relay for D3DMetal DXGISwapChain::Present1.
// Executes exact 4 verified prologue words (0xd10403ff, 0xf90053f2,
// 0x6d0b23e9, 0xa90c5ff8) then branches via x16 to orig+16.
.p2align 4
.globl _dx12_present1_orig_relay
_dx12_present1_orig_relay:
    sub sp, sp, #0x100
    str x18, [sp, #0xa0]
    stp d9, d8, [sp, #0xb0]
    stp x24, x23, [sp, #0xc0]
    adrp x16, _g_dx12_orig_present1_resume@PAGE
    ldr  x16, [x16, _g_dx12_orig_present1_resume@PAGEOFF]
    br   x16

// Pre-Present1 telemetry + Post-Present1 tail pacing trampoline.
// Records Present1 entry timestamp (cpu_prep_ns + NVAPI presentStartTime)
// before calling original Present1 (zero sleep before submission), preserves
// exact HRESULT (x0) and Windows TEB (x18), and skips DXGI_PRESENT_TEST (flags & 1).
.p2align 4
.globl _dx12_present1_tramp
_dx12_present1_tramp:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x18, x19, [sp, #16]
    mov w19, w2
    str xzr, [sp, #72]
    tbnz w19, #0, .Ldx12_present1_skip_head
    stp x0, x1, [sp, #32]
    stp x2, x3, [sp, #48]
    str x8, [sp, #64]
    bl  _dx12_reflex_present_head_c
    str x0, [sp, #72]
    ldr x8, [sp, #64]
    ldp x2, x3, [sp, #48]
    ldp x0, x1, [sp, #32]
    ldr x18, [sp, #16]
.Ldx12_present1_skip_head:
    bl  _dx12_present1_orig_relay
    tbnz w19, #0, .Ldx12_present1_skip_pace
    str x0, [sp, #32]
    mov w1, w0
    ldr x0, [sp, #72]
    bl  _dx12_reflex_present_tail_c
    ldr x0, [sp, #32]
.Ldx12_present1_skip_pace:
    ldp x18, x19, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// Metal 4 FG yield hook: ngx::FrameGeneratorMPL::Evaluate (D3D12 Metal 4).
// Records FG timestamp then tail-jumps into exact 4 verified prologue words
// (0x6db733ed, 0x6d012beb, 0x6d0223e9, 0xa9036ffc) + orig+16.
.p2align 4
.globl _dx12_fg_mpl_tramp
_dx12_fg_mpl_tramp:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    stp x2, x3, [sp, #32]
    stp x18, x8, [sp, #48]
    bl  _dx12_reflex_note_fg_c
    ldp x18, x8, [sp, #48]
    ldp x2, x3, [sp, #32]
    ldp x0, x1, [sp, #16]
    ldp x29, x30, [sp], #64
.globl _dx12_fg_mpl_orig_relay
_dx12_fg_mpl_orig_relay:
    stp d13, d12, [sp, #-0x90]!
    stp d11, d10, [sp, #0x10]
    stp d9, d8, [sp, #0x20]
    stp x28, x27, [sp, #0x30]
    adrp x16, _g_dx12_orig_fg_mpl_resume@PAGE
    ldr  x16, [x16, _g_dx12_orig_fg_mpl_resume@PAGEOFF]
    br   x16

// Metal 3 FG yield hook: ngx::FrameGenerator::Evaluate (D3D12 Metal 3).
// Records FG timestamp then tail-jumps into exact 4 verified prologue words
// (0x6db63bef, 0x6d0133ed, 0x6d022beb, 0x6d0323e9) + orig+16.
.p2align 4
.globl _dx12_fg_mtl_tramp
_dx12_fg_mtl_tramp:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    stp x2, x3, [sp, #32]
    stp x18, x8, [sp, #48]
    bl  _dx12_reflex_note_fg_c
    ldp x18, x8, [sp, #48]
    ldp x2, x3, [sp, #32]
    ldp x0, x1, [sp, #16]
    ldp x29, x30, [sp], #64
.globl _dx12_fg_mtl_orig_relay
_dx12_fg_mtl_orig_relay:
    stp d15, d14, [sp, #-0xa0]!
    stp d13, d12, [sp, #0x10]
    stp d11, d10, [sp, #0x20]
    stp d9, d8, [sp, #0x30]
    adrp x16, _g_dx12_orig_fg_mtl_resume@PAGE
    ldr  x16, [x16, _g_dx12_orig_fg_mtl_resume@PAGEOFF]
    br   x16
