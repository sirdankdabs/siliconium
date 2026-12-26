.text

// External globals from C (bo6-crossarch-nop.c):
//   _g_bo6_orig_boundary       (void*)
//   _g_bo6_orig_boundary_live  (void*)
//   _g_bo6_sp_pad_page         (void*, 16x16-byte x86-64 `lea rsp,[rsp+r]; ret` stubs)
//   _g_bo6_sp_align_enabled    (int)
//   _g_bo6_rtl_unwind_tramp    (uint64_t)
//   _g_bo6_unwind_ctx_idx      (uint32_t)
//   _g_bo6_unwind_ctx_ring     (uint8_t[64 * 0x500])
//   _g_bo6_orig_x86_resume     (void*)
//   _g_bo6_ss_cache_hdr        (void*)
//   _g_bo6_norm_cache_hdr      (void*)
//   _g_bo6_ss_ready            (volatile int)
//   _g_bo6_usr1_restore_ret    (uint64_t)
//   _g_bo6_libca_3558_ret      (uint64_t)
//   _g_bo6_is_emulated_code    (uint64_t)
//   _g_bo6_restore_ctx_direct  (uint64_t)
//   _g_bo6_restore_ctx_emul    (uint64_t)
//   _g_bo6_usr1_stack_fix_hits (uint32_t)
//   _g_bo6_orig_present1_resume (uint64_t)
//   _g_bo6_orig_fg_mpl_resume  (uint64_t)
//   _g_bo6_orig_fg_mtl_resume  (uint64_t)
//   _g_bo6_orig_syscall_handler (void*)
//   _g_bo6_fast_ssn_ntqit      (uint32_t)
//   _g_bo6_fast_ssn_asynckey   (uint32_t)

// NEON-safe wrapper for CrossArchitecture permission_tracker_query (Tier B, gptk4b4)
.p2align 4
.globl _bo6_perm_query_neon_save
_bo6_perm_query_neon_save:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    sub sp, sp, #0x200
    stp q0,  q1,  [sp, #0x000]
    stp q2,  q3,  [sp, #0x020]
    stp q4,  q5,  [sp, #0x040]
    stp q6,  q7,  [sp, #0x060]
    stp q8,  q9,  [sp, #0x080]
    stp q10, q11, [sp, #0x0a0]
    stp q12, q13, [sp, #0x0c0]
    stp q14, q15, [sp, #0x0e0]
    stp q16, q17, [sp, #0x100]
    stp q18, q19, [sp, #0x120]
    stp q20, q21, [sp, #0x140]
    stp q22, q23, [sp, #0x160]
    stp q24, q25, [sp, #0x180]
    stp q26, q27, [sp, #0x1a0]
    stp q28, q29, [sp, #0x1c0]
    stp q30, q31, [sp, #0x1e0]
    mov x1, x8
    bl _bo6_perm_query_c
    ldp q0,  q1,  [sp, #0x000]
    ldp q2,  q3,  [sp, #0x020]
    ldp q4,  q5,  [sp, #0x040]
    ldp q6,  q7,  [sp, #0x060]
    ldp q8,  q9,  [sp, #0x080]
    ldp q10, q11, [sp, #0x0a0]
    ldp q12, q13, [sp, #0x0c0]
    ldp q14, q15, [sp, #0x0e0]
    ldp q16, q17, [sp, #0x100]
    ldp q18, q19, [sp, #0x120]
    ldp q20, q21, [sp, #0x140]
    ldp q22, q23, [sp, #0x160]
    ldp q24, q25, [sp, #0x180]
    ldp q26, q27, [sp, #0x1a0]
    ldp q28, q29, [sp, #0x1c0]
    ldp q30, q31, [sp, #0x1e0]
    add sp, sp, #0x200
    ldp x29, x30, [sp], #16
    ret

// NEON-safe wrapper for CrossArchitecture permission_tracker_mprotect (Tier B, gptk4b4)
.p2align 4
.globl _bo6_perm_mprotect_neon_save
_bo6_perm_mprotect_neon_save:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    sub sp, sp, #0x200
    stp q0,  q1,  [sp, #0x000]
    stp q2,  q3,  [sp, #0x020]
    stp q4,  q5,  [sp, #0x040]
    stp q6,  q7,  [sp, #0x060]
    stp q8,  q9,  [sp, #0x080]
    stp q10, q11, [sp, #0x0a0]
    stp q12, q13, [sp, #0x0c0]
    stp q14, q15, [sp, #0x0e0]
    stp q16, q17, [sp, #0x100]
    stp q18, q19, [sp, #0x120]
    stp q20, q21, [sp, #0x140]
    stp q22, q23, [sp, #0x160]
    stp q24, q25, [sp, #0x180]
    stp q26, q27, [sp, #0x1a0]
    stp q28, q29, [sp, #0x1c0]
    stp q30, q31, [sp, #0x1e0]
    bl _bo6_perm_mprotect_c
    ldp q0,  q1,  [sp, #0x000]
    ldp q2,  q3,  [sp, #0x020]
    ldp q4,  q5,  [sp, #0x040]
    ldp q6,  q7,  [sp, #0x060]
    ldp q8,  q9,  [sp, #0x080]
    ldp q10, q11, [sp, #0x0a0]
    ldp q12, q13, [sp, #0x0c0]
    ldp q14, q15, [sp, #0x0e0]
    ldp q16, q17, [sp, #0x100]
    ldp q18, q19, [sp, #0x120]
    ldp q20, q21, [sp, #0x140]
    ldp q22, q23, [sp, #0x160]
    ldp q24, q25, [sp, #0x180]
    ldp q26, q27, [sp, #0x1a0]
    ldp q28, q29, [sp, #0x1c0]
    ldp q30, q31, [sp, #0x1e0]
    add sp, sp, #0x200
    ldp x29, x30, [sp], #16
    ret

// Invoke original permission_tracker_query with indirect struct return in x8
.p2align 4
.globl _bo6_call_orig_perm_query
_bo6_call_orig_perm_query:
    mov x9, x0
    mov x0, x1
    mov x1, x2
    mov x8, x3
    br x9

// Universal SP-alignment wrapper for _host_boundary_enter_live (Tier B, gptk4b4)
.p2align 4
.globl _bo6_host_boundary_enter_live
_bo6_host_boundary_enter_live:
    tst x4, #7
    b.ne .Lbo6_live_unaligned
.Lbo6_live_orig:
    adrp x17, _g_bo6_orig_boundary_live@PAGE
    ldr  x17, [x17, _g_bo6_orig_boundary_live@PAGEOFF]
    br   x17

.Lbo6_live_unaligned:
    adrp x17, _g_bo6_sp_align_enabled@PAGE
    ldr  w17, [x17, _g_bo6_sp_align_enabled@PAGEOFF]
    cbz  w17, .Lbo6_live_orig

    ldr  x23, [x18, #0x1788]
    strb wzr, [x23]
    ldr  x24, [x23, #0x30]
    mrs  x28, FPCR
    ldr  w17, [x24, #0x128]
    cmp  w28, w17
    csetm w17, ne
    str  w28, [x24, #0x12c]
    str  w28, [x24, #0x140]
    str  w17, [x24, #0x124]
    ldr  w17, [x23, #0x580]
    cbnz w17, .Lbo6_live_slow
    mov  x24, #-0xfe00
    movk x24, #0xd63f, lsl #16
    ldursw x17, [x16, #-4]
    cmp  x17, x24
    b.eq .Lbo6_live_slow
    and  x17, x17, #0xfffffffffffffffc
    add  x17, x16, x17
    mov  x19, x12
    mov  x20, x13
    mov  x21, x14
    mov  x22, x15
    mov  x27, x3
    mov  x29, x5
    mov  x25, x6
    mov  x26, x7
    mov  x3,  x9
    mov  x5,  x11
    mov  x24, x8
    mov  x8,  x0
    mov  x0,  x1
    mov  x1,  x2
    mov  x2,  x24
    mov  x9,  x16
    and  x24, x4, #0xf
    bic  x28, x4, #0xf
    mov  sp,  x28
    add  x4,  x4, #8
    adrp x30, _g_bo6_sp_pad_page@PAGE
    ldr  x30, [x30, _g_bo6_sp_pad_page@PAGEOFF]
    add  x30, x30, x24, lsl #4
    br   x17

.Lbo6_live_slow:
    ldr  x24, [x23, #0x40]
    stp  x0,  x1,  [x24, #0x00]
    stp  x2,  x3,  [x24, #0x10]
    stp  x4,  x5,  [x24, #0x20]
    stp  x6,  x7,  [x24, #0x30]
    stp  x8,  x9,  [x24, #0x40]
    stp  x10, x11, [x24, #0x50]
    stp  x12, x13, [x24, #0x60]
    stp  x14, x15, [x24, #0x70]
    ldr  x24, [x23, #0x48]
    stp  q0,  q1,  [x24, #0x00]
    stp  q2,  q3,  [x24, #0x20]
    mov  x0,  x16
    mov  x1,  #0
    mov  x2,  #0
    b    _bo6_host_boundary_enter

// Universal SP-alignment wrapper for _host_boundary_enter (Tier B, gptk4b4)
.p2align 4
.globl _bo6_host_boundary_enter
_bo6_host_boundary_enter:
    adrp x16, _g_bo6_sp_align_enabled@PAGE
    ldr  w16, [x16, _g_bo6_sp_align_enabled@PAGEOFF]
    cbz  w16, .Lbo6_enter_orig
    ldr  x9,  [x18, #0x1788]
    ldr  x10, [x9,  #0x40]
    ldr  x11, [x10, #0x20]
    tst  x11, #7
    b.eq .Lbo6_enter_orig
    mov  x12, #-0xfe00
    movk x12, #0xd63f, lsl #16
    ldursw x13, [x0, #-4]
    cmp  x13, x12
    b.eq .Lbo6_enter_orig
    ldr  w14, [x9, #0x580]
    cbnz w14, .Lbo6_enter_orig
    mov  x16, x13
    and  x16, x16, #0xfffffffffffffffc
    add  x16, x0, x16
    mov  x9,  x0
    mov  x10, x1
    mov  x11, x2
    ldr  x23, [x18, #0x1788]
    strb wzr, [x23]
    ldr  x12, [x23, #0x30]
    mrs  x13, FPCR
    str  w13, [x12, #0x12c]
    str  w13, [x12, #0x140]
    ldr  w14, [x12, #0x128]
    cmp  w13, w14
    csetm w14, ne
    str  w14, [x12, #0x124]
    ldr  x17, [x23, #0x48]
    ldr  q0,  [x17, #0x00]
    ldr  q1,  [x17, #0x10]
    ldr  q2,  [x17, #0x20]
    ldr  q3,  [x17, #0x30]
    ldr  x17, [x23, #0x40]
    ldr  x8,  [x17, #0x00]
    ldr  x0,  [x17, #0x08]
    ldr  x1,  [x17, #0x10]
    ldr  x27, [x17, #0x18]
    ldr  x29, [x17, #0x28]
    ldr  x23, [x17, #0x20]
    ldr  x25, [x17, #0x30]
    ldr  x26, [x17, #0x38]
    ldr  x2,  [x17, #0x40]
    ldr  x3,  [x17, #0x48]
    ldr  x4,  [x17, #0x50]
    ldr  x5,  [x17, #0x58]
    ldr  x19, [x17, #0x60]
    ldr  x20, [x17, #0x68]
    ldr  x21, [x17, #0x70]
    ldr  x22, [x17, #0x78]
    cbz  x10, .Lbo6_enter_no_push
    sub  x23, x23, #8
    str  x11, [x23]
.Lbo6_enter_no_push:
    and  x12, x23, #0xf
    bic  x13, x23, #0xf
    mov  sp,  x13
    add  x4,  x23, #8
    adrp x30, _g_bo6_sp_pad_page@PAGE
    ldr  x30, [x30, _g_bo6_sp_pad_page@PAGEOFF]
    add  x30, x30, x12, lsl #4
    br   x16

.Lbo6_enter_orig:
    adrp x16, _g_bo6_orig_boundary@PAGE
    ldr  x16, [x16, _g_bo6_orig_boundary@PAGEOFF]
    br   x16

// RtlUnwindEx OriginalContext stack-aliasing guard for Wine 12 ARM64EC (Tier A)
.p2align 4
.globl _bo6_rtl_unwind_ex_tramp
_bo6_rtl_unwind_ex_tramp:
    mov  x16, sp
    cmp  x4, x16
    b.lo .Lbo6_ue_run_orig
    sub  x17, x4, x16
    cmp  x17, #0x40, lsl #12
    b.hs .Lbo6_ue_run_orig
    adrp x16, _g_bo6_unwind_ctx_idx@PAGE
    add  x16, x16, _g_bo6_unwind_ctx_idx@PAGEOFF
.Lbo6_ue_cas:
    ldaxr w17, [x16]
    add   w9, w17, #1
    stlxr w10, w9, [x16]
    cbnz  w10, .Lbo6_ue_cas
    and   x17, x17, #63
    mov   x9, #0x500
    mul   x17, x17, x9
    adrp  x16, _g_bo6_unwind_ctx_ring@PAGE
    add   x16, x16, _g_bo6_unwind_ctx_ring@PAGEOFF
    add   x4, x16, x17
.Lbo6_ue_run_orig:
    adrp  x16, _g_bo6_rtl_unwind_tramp@PAGE
    ldr   x16, [x16, _g_bo6_rtl_unwind_tramp@PAGEOFF]
    br    x16

// Sync CrossArchitecture single-step mode on _x86_resume when RFLAGS.TF (x17 bit 4)
// differs from ca_ctx->single_step (+0x15c) (Tier B, gptk4b4, opt-in).
.p2align 4
.globl _bo6_x86_resume_tramp
_bo6_x86_resume_tramp:
    adrp x23, _g_bo6_ss_ready@PAGE
    ldr  w23, [x23, _g_bo6_ss_ready@PAGEOFF]
    cbz  w23, .Lbo6_ss_resume_orig
    ldr  x23, [x17, #0x98]
    ubfx w23, w23, #4, #1
    ldrb w24, [x17, #0x15c]
    cmp  w23, w24
    b.eq .Lbo6_ss_resume_orig
    strb w23, [x17, #0x15c]
    cbnz w23, .Lbo6_ss_hdr_ss
    adrp x24, _g_bo6_norm_cache_hdr@PAGE
    ldr  x24, [x24, _g_bo6_norm_cache_hdr@PAGEOFF]
    b    .Lbo6_ss_hdr_store
.Lbo6_ss_hdr_ss:
    adrp x24, _g_bo6_ss_cache_hdr@PAGE
    ldr  x24, [x24, _g_bo6_ss_cache_hdr@PAGEOFF]
.Lbo6_ss_hdr_store:
    cbz  x24, .Lbo6_ss_hdr_skip
    str  x24, [x17, #0x128]
.Lbo6_ss_hdr_skip:
    str  xzr, [x17, #0x180]
.Lbo6_ss_resume_orig:
    adrp x23, _g_bo6_orig_x86_resume@PAGE
    ldr  x23, [x23, _g_bo6_orig_x86_resume@PAGEOFF]
    br   x23

// Async-signal-safe guard for ntdll.so _restore_context (+0x1c) (Tier A).
// When SIGUSR1 interrupts an x86-64 thread via libcrossarchitecture.so's park
// helper (amd64_ctx != NULL), libcrossarchitecture always restores x86 state
// directly from ucontext/amd64_ctx and never runs KiRestoreEmulatedContext.
// Skipping _restore_context's 0x390-byte memcpy onto (ctx->Sp & ~0xf) - 0x390
// prevents corrupting live guest Windows stack frames below ctx->Sp.
.p2align 4
.globl _bo6_restore_context_check_tramp
_bo6_restore_context_check_tramp:
    ldr  x9, [x29, #8]
    and  x9, x9, #0xffffffffffff
    adrp x10, _g_bo6_usr1_restore_ret@PAGE
    ldr  x10, [x10, _g_bo6_usr1_restore_ret@PAGEOFF]
    cmp  x9, x10
    b.ne .Lbo6_rc_normal

    ldr  x9, [x29]
    cbz  x9, .Lbo6_rc_normal
    ldr  x10, [x9, #8]
    and  x10, x10, #0xffffffffffff
    adrp x11, _g_bo6_libca_3558_ret@PAGE
    ldr  x11, [x11, _g_bo6_libca_3558_ret@PAGEOFF]
    cmp  x10, x11
    b.ne .Lbo6_rc_normal

    ldur x10, [x9, #-0x10]
    cbz  x10, .Lbo6_rc_normal

    adrp x10, _g_bo6_usr1_stack_fix_hits@PAGE
    add  x10, x10, _g_bo6_usr1_stack_fix_hits@PAGEOFF
.Lbo6_rc_inc:
    ldxr  w11, [x10]
    add   w11, w11, #1
    stxr  w12, w11, [x10]
    cbnz  w12, .Lbo6_rc_inc

    ldr  x8, [x21, #0x100]
    adrp x16, _g_bo6_restore_ctx_direct@PAGE
    ldr  x16, [x16, _g_bo6_restore_ctx_direct@PAGEOFF]
    br   x16

.Lbo6_rc_normal:
    ldr  x0, [x21, #0x108]
    adrp x16, _g_bo6_is_emulated_code@PAGE
    ldr  x16, [x16, _g_bo6_is_emulated_code@PAGEOFF]
    blr  x16
    ldr  x8, [x21, #0x100]
    cbz  w0, .Lbo6_rc_go_direct
    adrp x16, _g_bo6_restore_ctx_emul@PAGE
    ldr  x16, [x16, _g_bo6_restore_ctx_emul@PAGEOFF]
    br   x16
.Lbo6_rc_go_direct:
    adrp x16, _g_bo6_restore_ctx_direct@PAGE
    ldr  x16, [x16, _g_bo6_restore_ctx_direct@PAGEOFF]
    br   x16

// Windows TEB (x18)-preserving wrapper for D3DMetal NvAPI_D3D_SetSleepMode (Tier A).
// nvapi64.dll invokes D3DMetal directly via CallNative1 without Wine's Unix-call
// dispatcher, so x18 holds the Windows TEB across the call.
.p2align 4
.globl _bo6_nvapi_set_sleep_mode_tramp
_bo6_nvapi_set_sleep_mode_tramp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x18, [sp, #16]
    bl  _bo6_nvapi_set_sleep_mode_c
    ldr x18, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// Windows TEB (x18)-preserving wrapper for D3DMetal NvAPI_D3D_GetSleepStatus (Tier A).
.p2align 4
.globl _bo6_nvapi_get_sleep_status_tramp
_bo6_nvapi_get_sleep_status_tramp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x18, [sp, #16]
    bl  _bo6_nvapi_get_sleep_status_c
    ldr x18, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// Windows TEB (x18)-preserving wrapper for D3DMetal NvAPI_D3D_Sleep (Tier A).
.p2align 4
.globl _bo6_nvapi_sleep_tramp
_bo6_nvapi_sleep_tramp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x18, [sp, #16]
    bl  _bo6_nvapi_sleep_c
    ldr x18, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// Windows TEB (x18)-preserving wrapper for D3DMetal NvAPI_D3D_GetLatency (Tier A).
.p2align 4
.globl _bo6_nvapi_get_latency_tramp
_bo6_nvapi_get_latency_tramp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x18, [sp, #16]
    bl  _bo6_nvapi_get_latency_c
    ldr x18, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// Pure static W^X relay for D3DMetal DXGISwapChain::Present1 (Tier A).
// Executes the exact 4 verified prologue instructions (0xd10403ff, 0xf90053f2,
// 0x6d0b23e9, 0xa90c5ff8) then branches to orig+16 via x16. Zero mmap/MAP_JIT.
.p2align 4
.globl _bo6_present1_orig_relay
_bo6_present1_orig_relay:
    sub sp, sp, #0x100
    str x18, [sp, #0xa0]
    stp d9, d8, [sp, #0xb0]
    stp x24, x23, [sp, #0xc0]
    adrp x16, _g_bo6_orig_present1_resume@PAGE
    ldr  x16, [x16, _g_bo6_orig_present1_resume@PAGEOFF]
    br   x16

// Pre-Present1 telemetry + Post-Present1 tail pacing trampoline (Tier A, BO6_REFLEX_SLEEP=1).
// Records Present1 entry timestamp (cpu_prep_ns + NVAPI presentStartTime)
// before calling original Present1 (zero sleep before submission, zero
// DXGISwapChain locks held during sleep), preserves exact HRESULT (x0) and
// Windows TEB (x18), and skips DXGI_PRESENT_TEST (flags & 1).
.p2align 4
.globl _bo6_present1_tramp
_bo6_present1_tramp:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x18, x19, [sp, #16]
    mov w19, w2
    str xzr, [sp, #72]
    tbnz w19, #0, .Lbo6_present1_skip_head
    stp x0, x1, [sp, #32]
    stp x2, x3, [sp, #48]
    str x8, [sp, #64]
    bl  _bo6_reflex_present_head_c
    str x0, [sp, #72]
    ldr x8, [sp, #64]
    ldp x2, x3, [sp, #48]
    ldp x0, x1, [sp, #32]
    ldr x18, [sp, #16]
.Lbo6_present1_skip_head:
    bl  _bo6_present1_orig_relay
    tbnz w19, #0, .Lbo6_present1_skip_pace
    str x0, [sp, #32]
    mov w1, w0
    ldr x0, [sp, #72]
    bl  _bo6_reflex_present_tail_c
    ldr x0, [sp, #32]
.Lbo6_present1_skip_pace:
    ldp x18, x19, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// Metal 4 FG yield hook: ngx::FrameGeneratorMPL::Evaluate (D3D12 Metal 4).
// Records FG timestamp then tail-jumps into exact 4 verified prologue words
// (0x6db733ed, 0x6d012beb, 0x6d0223e9, 0xa9036ffc) + orig+16.
.p2align 4
.globl _bo6_fg_mpl_tramp
_bo6_fg_mpl_tramp:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    stp x2, x3, [sp, #32]
    stp x18, x8, [sp, #48]
    bl  _bo6_reflex_note_fg_c
    ldp x18, x8, [sp, #48]
    ldp x2, x3, [sp, #32]
    ldp x0, x1, [sp, #16]
    ldp x29, x30, [sp], #64
.globl _bo6_fg_mpl_orig_relay
_bo6_fg_mpl_orig_relay:
    stp d13, d12, [sp, #-0x90]!
    stp d11, d10, [sp, #0x10]
    stp d9, d8, [sp, #0x20]
    stp x28, x27, [sp, #0x30]
    adrp x16, _g_bo6_orig_fg_mpl_resume@PAGE
    ldr  x16, [x16, _g_bo6_orig_fg_mpl_resume@PAGEOFF]
    br   x16

// Metal 3 FG yield hook: ngx::FrameGenerator::Evaluate (D3D12 Metal 3).
// Records FG timestamp then tail-jumps into exact 4 verified prologue words
// (0x6db63bef, 0x6d0133ed, 0x6d022beb, 0x6d0323e9) + orig+16.
.p2align 4
.globl _bo6_fg_mtl_tramp
_bo6_fg_mtl_tramp:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    stp x2, x3, [sp, #32]
    stp x18, x8, [sp, #48]
    bl  _bo6_reflex_note_fg_c
    ldp x18, x8, [sp, #48]
    ldp x2, x3, [sp, #32]
    ldp x0, x1, [sp, #16]
    ldp x29, x30, [sp], #64
.globl _bo6_fg_mtl_orig_relay
_bo6_fg_mtl_orig_relay:
    stp d15, d14, [sp, #-0xa0]!
    stp d13, d12, [sp, #0x10]
    stp d11, d10, [sp, #0x20]
    stp d9, d8, [sp, #0x30]
    adrp x16, _g_bo6_orig_fg_mtl_resume@PAGE
    ldr  x16, [x16, _g_bo6_orig_fg_mtl_resume@PAGEOFF]
    br   x16

// Fast-path wrapper for CrossArchitecture slots[1] (_syscall_handler, Tier B, gptk4b4).
// Entry ABI from CrossArchitecture.framework:_runtime_syscall_boundary (0x6284c):
//   x0  = guest next RIP (instruction immediately after `syscall`)
//   x1  = ca_ctx | (1ULL << 63)
//   x18 = Wine Windows TEB (custom-x18 ABI active)
//   sp  = host stack ([ca_ctx + 0x160])
//   q4..q15 = live guest XMM4..XMM15 (q0..q3 saved at [ca_ctx + 0x190..0x1c0])
//   [ca_ctx + 0x10..0x88] = saved guest x86-64 GPRs x0..x15 (RAX..R15)
// Non-hot SSNs execute a few register instructions with zero stack/NEON traffic
// and tail-branch untouched to _g_bo6_orig_syscall_handler.
.p2align 4
.globl _bo6_syscall_handler_tramp
_bo6_syscall_handler_tramp:
    and  x10, x1, #0x7fffffffffffffff
    ldr  x11, [x10, #0x10]
    adrp x12, _g_bo6_fast_ssn_ntqit@PAGE
    ldr  w12, [x12, _g_bo6_fast_ssn_ntqit@PAGEOFF]
    cbz  w12, .Lbo6_sysc_chk_ak
    cmp  x11, x12
    b.eq .Lbo6_sysc_try_fast
.Lbo6_sysc_chk_ak:
    adrp x12, _g_bo6_fast_ssn_asynckey@PAGE
    ldr  w12, [x12, _g_bo6_fast_ssn_asynckey@PAGEOFF]
    cbz  w12, .Lbo6_sysc_orig
    cmp  x11, x12
    b.eq .Lbo6_sysc_try_fast
.Lbo6_sysc_orig:
    adrp x16, _g_bo6_orig_syscall_handler@PAGE
    ldr  x16, [x16, _g_bo6_orig_syscall_handler@PAGEOFF]
    br   x16

.Lbo6_sysc_try_fast:
    sub  sp, sp, #0x100
    stp  x29, x30, [sp, #0x00]
    mov  x29, sp
    stp  x0,  x1,  [sp, #0x10]
    stp  x18, x19, [sp, #0x20]
    stp  q4,  q5,  [sp, #0x40]
    stp  q6,  q7,  [sp, #0x60]
    stp  q8,  q9,  [sp, #0x80]
    stp  q10, q11, [sp, #0xa0]
    stp  q12, q13, [sp, #0xc0]
    stp  q14, q15, [sp, #0xe0]

    mov  x2, x18
    bl   _bo6_syscall_fast_c
    mov  w16, w0

    ldp  q4,  q5,  [sp, #0x40]
    ldp  q6,  q7,  [sp, #0x60]
    ldp  q8,  q9,  [sp, #0x80]
    ldp  q10, q11, [sp, #0xa0]
    ldp  q12, q13, [sp, #0xc0]
    ldp  q14, q15, [sp, #0xe0]
    ldp  x18, x19, [sp, #0x20]
    ldp  x0,  x1,  [sp, #0x10]
    ldp  x29, x30, [sp, #0x00]
    add  sp, sp, #0x100

    cbz  w16, .Lbo6_sysc_orig

    mov  x16, x0
    and  x17, x1, #0x7fffffffffffffff
    str  xzr, [x17, #0x180]
    ldp  q0,  q1,  [x17, #0x190]
    ldp  q2,  q3,  [x17, #0x1b0]
    ldp  x0,  x1,  [x17, #0x10]
    ldp  x2,  x3,  [x17, #0x20]
    ldp  x4,  x5,  [x17, #0x30]
    ldp  x6,  x7,  [x17, #0x40]
    ldp  x8,  x9,  [x17, #0x50]
    ldp  x10, x11, [x17, #0x60]
    ldp  x12, x13, [x17, #0x70]
    ldp  x14, x15, [x17, #0x80]
    adrp x23, _g_bo6_syscall_x86_resume@PAGE
    ldr  x23, [x23, _g_bo6_syscall_x86_resume@PAGEOFF]
    br   x23

// Pure static W^X VM lifecycle syscall wrappers for ntdll.so:_syscalls.
// Preserves x0..x7, x18 (Wine TEB), and (when copy_stack=1) 32 bytes of incoming
// stack arguments bit-for-bit (handling _wrap_NtMapViewOfSection's [sp,#0x8] and
// NtMapViewOfSectionEx's [sp,#0x0]), bumping _g_bo6_align_rw_cache_gen and
// _g_bo6_rwx_vm_gen BEFORE and AFTER the original syscall so neither cache can
// ever retain stale mappings across free/alloc/map/unmap/PAGE_GUARD transitions.
.macro BO6_INC_ATOMIC sym
    adrp x14, \sym@PAGE
    add  x14, x14, \sym@PAGEOFF
1:  ldaxr x15, [x14]
    add  x15, x15, #1
    stlxr w13, x15, [x14]
    cbnz w13, 1b
.endm

.macro BO6_VM_GEN_WRAPPER name, orig_sym, copy_stack
.p2align 4
.private_extern _\name
_\name:
.if \copy_stack
    ldp  x9,  x10, [sp, #0]
    ldp  x11, x12, [sp, #16]
    sub  sp, sp, #64
    stp  x9,  x10, [sp, #0]
    stp  x11, x12, [sp, #16]
    stp  x29, x30, [sp, #32]
    str  x18,      [sp, #48]
    add  x29, sp, #32
.else
    stp  x29, x30, [sp, #-32]!
    mov  x29, sp
    str  x18,      [sp, #16]
.endif

    BO6_INC_ATOMIC _g_bo6_align_rw_cache_gen
    BO6_INC_ATOMIC _g_bo6_rwx_vm_gen

    adrp x16, _\orig_sym@PAGE
    ldr  x16, [x16, _\orig_sym@PAGEOFF]
    blr  x16

    BO6_INC_ATOMIC _g_bo6_align_rw_cache_gen
    BO6_INC_ATOMIC _g_bo6_rwx_vm_gen

.if \copy_stack
    ldr  x18,      [sp, #48]
    ldp  x29, x30, [sp, #32]
    add  sp, sp, #64
.else
    ldr  x18,      [sp, #16]
    ldp  x29, x30, [sp], #32
.endif
    ret
.endm

// Range-scoped NtAllocateVirtualMemory wrapper: preserves TEB (x18), clears only
// the affected [base, base+size) pages (<= 16 MB) instead of wiping the entire
// 65,536-slot RWX elide & false-sharing caches on every heap/zone-streaming alloc,
// and notifies C on PAGE_EXECUTE_READWRITE allocations for missing-import shims.
.p2align 4
.private_extern _bo6_vm_wrap_alloc
_bo6_vm_wrap_alloc:
    stp  x29, x30, [sp, #-32]!
    mov  x29, sp
    str  x18, [sp, #16]
    bl   _bo6_nt_alloc_vm_unix_c
    ldr  x18, [sp, #16]
    ldp  x29, x30, [sp], #32
    ret

.p2align 4
.private_extern _bo6_vm_wrap_free
_bo6_vm_wrap_free:
    stp  x29, x30, [sp, #-32]!
    mov  x29, sp
    str  x18, [sp, #16]
    bl   _bo6_nt_free_vm_unix_c
    ldr  x18, [sp, #16]
    ldp  x29, x30, [sp], #32
    ret

.p2align 4
.private_extern _bo6_vm_wrap_protect
_bo6_vm_wrap_protect:
    stp  x29, x30, [sp, #-32]!
    mov  x29, sp
    str  x18, [sp, #16]
    bl   _bo6_nt_protect_vm_unix_c
    ldr  x18, [sp, #16]
    ldp  x29, x30, [sp], #32
    ret

BO6_VM_GEN_WRAPPER bo6_vm_wrap_alloc_ex, g_bo6_orig_nt_alloc_vm_ex, 0
BO6_VM_GEN_WRAPPER bo6_vm_wrap_unmap,    g_bo6_orig_nt_unmap_view,  0
BO6_VM_GEN_WRAPPER bo6_vm_wrap_unmap_ex, g_bo6_orig_nt_unmap_ex,    0
BO6_VM_GEN_WRAPPER bo6_vm_wrap_map,      g_bo6_orig_nt_map_view,    1
BO6_VM_GEN_WRAPPER bo6_vm_wrap_map_ex,   g_bo6_orig_nt_map_view_ex, 1

// Pure static W^X CrossArchitecture.framework decode_insn (+0x5af8) trampoline
// for zero-guest-write Bink2 & Native ARM64 Oodle Kraken JIT rewriting
// (SIL_BINK_JIT=1 / SIL_OODLE_JIT=1). Fast path avoids NEON spill when pc is
// outside bink2w64.dll and oo2core_8_win64.dll.
.p2align 4
.private_extern _bo6_decode_insn_tramp
_bo6_decode_insn_tramp:
    adrp x11, _g_bo6_bink_jit_base@PAGE
    ldr  x11, [x11, _g_bo6_bink_jit_base@PAGEOFF]
    cbz  x11, .Lbo6_dec_chk_oodle
    ldr  x9,  [x0, #0x08]
    add  x10, x9, w1, uxtw
    sub  x10, x10, x11
    adrp x11, _g_bo6_bink_jit_size@PAGE
    ldr  x11, [x11, _g_bo6_bink_jit_size@PAGEOFF]
    cmp  x10, x11
    b.lo .Lbo6_dec_slow
.Lbo6_dec_chk_oodle:
    adrp x11, _g_bo6_oodle_jit_base@PAGE
    ldr  x11, [x11, _g_bo6_oodle_jit_base@PAGEOFF]
    cbz  x11, _bo6_orig_decode_insn_tramp
    ldr  x9,  [x0, #0x08]
    add  x10, x9, w1, uxtw
    sub  x10, x10, x11
    adrp x11, _g_bo6_oodle_jit_size@PAGE
    ldr  x11, [x11, _g_bo6_oodle_jit_size@PAGEOFF]
    cmp  x10, x11
    b.lo .Lbo6_dec_slow
.p2align 4
.private_extern _bo6_orig_decode_insn_tramp
_bo6_orig_decode_insn_tramp:
    .long 0xd503237f            // pacibsp
    sub  sp, sp, #0x90
    stp  x28, x27, [sp, #0x30]
    stp  x26, x25, [sp, #0x40]
    adrp x16, _g_bo6_decode_insn_resume@PAGE
    ldr  x16, [x16, _g_bo6_decode_insn_resume@PAGEOFF]
    br   x16

.Lbo6_dec_slow:
    stp  x29, x30, [sp, #-16]!
    mov  x29, sp
    sub  sp, sp, #0x200
    stp  q0,  q1,  [sp, #0x000]
    stp  q2,  q3,  [sp, #0x020]
    stp  q4,  q5,  [sp, #0x040]
    stp  q6,  q7,  [sp, #0x060]
    stp  q8,  q9,  [sp, #0x080]
    stp  q10, q11, [sp, #0x0a0]
    stp  q12, q13, [sp, #0x0c0]
    stp  q14, q15, [sp, #0x0e0]
    stp  q16, q17, [sp, #0x100]
    stp  q18, q19, [sp, #0x120]
    stp  q20, q21, [sp, #0x140]
    stp  q22, q23, [sp, #0x160]
    stp  q24, q25, [sp, #0x180]
    stp  q26, q27, [sp, #0x1a0]
    stp  q28, q29, [sp, #0x1c0]
    stp  q30, q31, [sp, #0x1e0]
    bl   _bo6_decode_insn_slow_c
    ldp  q0,  q1,  [sp, #0x000]
    ldp  q2,  q3,  [sp, #0x020]
    ldp  q4,  q5,  [sp, #0x040]
    ldp  q6,  q7,  [sp, #0x060]
    ldp  q8,  q9,  [sp, #0x080]
    ldp  q10, q11, [sp, #0x0a0]
    ldp  q12, q13, [sp, #0x0c0]
    ldp  q14, q15, [sp, #0x0e0]
    ldp  q16, q17, [sp, #0x100]
    ldp  q18, q19, [sp, #0x120]
    ldp  q20, q21, [sp, #0x140]
    ldp  q22, q23, [sp, #0x160]
    ldp  q24, q25, [sp, #0x180]
    ldp  q26, q27, [sp, #0x1a0]
    ldp  q28, q29, [sp, #0x1c0]
    ldp  q30, q31, [sp, #0x1e0]
    add  sp, sp, #0x200
    ldp  x29, x30, [sp], #16
    ret
