.text

// External globals from C:
//   _g_orig_boundary       (void*)
//   _g_orig_boundary_live  (void*)
//   _g_sp_pad_page         (void*, 16x16-byte x86-64 `lea rsp,[rsp+r]; ret` stubs)
//   _g_sp_align_enabled    (int)

.p2align 4
.globl _my_perm_query_neon_save
_my_perm_query_neon_save:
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
    bl _my_perm_query_c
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

.p2align 4
.globl _my_perm_mprotect_neon_save
_my_perm_mprotect_neon_save:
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
    bl _my_perm_mprotect_c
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

.p2align 4
.globl _call_orig_perm_query
_call_orig_perm_query:
    mov x9, x0
    mov x0, x1
    mov x1, x2
    mov x8, x3
    br x9

// Universal SP-alignment wrapper for _host_boundary_enter_live:
//   Fast path ((x4 & 7) == 0): 4 instructions straight to g_orig_boundary_live!
//   Cold path ((x4 & 7) != 0, e.g. x64_RSP % 16 == 14 from Arxan/version.dll):
//     mirrors libcrossarchitecture.so _host_boundary_enter_live, sets
//     SP = x64_RSP & ~0xf (16-byte aligned), x4 = x64_RSP + 8 (exact stack-args
//     pointer for 5+-arg functions!), and x30 = &g_sp_pad_page[(x64_RSP & 15)*16]
//     which executes x86-64 `lea rsp, [rsp + r]; retq` on return!
.p2align 4
.globl _my_host_boundary_enter_live
_my_host_boundary_enter_live:
    tst x4, #7
    b.ne .Llive_unaligned
.Llive_orig:
    adrp x17, _g_orig_boundary_live@PAGE
    ldr  x17, [x17, _g_orig_boundary_live@PAGEOFF]
    br   x17

.Llive_unaligned:
    adrp x17, _g_sp_align_enabled@PAGE
    ldr  w17, [x17, _g_sp_align_enabled@PAGEOFF]
    cbz  w17, .Llive_orig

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
    cbnz w17, .Llive_slow
    mov  x24, #-0xfe00
    movk x24, #0xd63f, lsl #16
    ldursw x17, [x16, #-4]
    cmp  x17, x24
    b.eq .Llive_slow
    and  x17, x17, #0xfffffffffffffffc
    add  x17, x16, x17
    // Register shuffle identical to libcrossarchitecture.so 0x5e2c..0x5e68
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
    // Align SP down to 16-byte boundary, keep x4 = x64_RSP + 8, set LR = pad stub
    and  x24, x4, #0xf
    bic  x28, x4, #0xf
    mov  sp,  x28
    add  x4,  x4, #8
    adrp x30, _g_sp_pad_page@PAGE
    ldr  x30, [x30, _g_sp_pad_page@PAGEOFF]
    add  x30, x30, x24, lsl #4
    br   x17

.Llive_slow:
    // Spill live regs to PerThreadState exactly like libcrossarchitecture.so 0x5f40..0x5f7c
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
    b    _my_host_boundary_enter

// Universal SP-alignment wrapper for _host_boundary_enter(x0=target, x1=push_flag, x2=ret_addr):
.p2align 4
.globl _my_host_boundary_enter
_my_host_boundary_enter:
    adrp x16, _g_sp_align_enabled@PAGE
    ldr  w16, [x16, _g_sp_align_enabled@PAGEOFF]
    cbz  w16, .Lenter_orig
    ldr  x9,  [x18, #0x1788]
    ldr  x10, [x9,  #0x40]
    ldr  x11, [x10, #0x20]      // guest x64 RSP
    tst  x11, #7
    b.eq .Lenter_orig
    // Check if target has an entry thunk ([x0 - 4] != 0xffffffffd63f0200)
    mov  x12, #-0xfe00
    movk x12, #0xd63f, lsl #16
    ldursw x13, [x0, #-4]
    cmp  x13, x12
    b.eq .Lenter_orig
    // Check FPCR & x23[0x580]: if normal fast-entry applies, handle inline!
    ldr  w14, [x9, #0x580]
    cbnz w14, .Lenter_orig      // rare debug/trap path -> fallback
    mov  x16, x13
    and  x16, x16, #0xfffffffffffffffc
    add  x16, x0, x16           // x16 = $ientry_thunk
    mov  x9,  x0                // x9 = target ARM64EC entry
    mov  x10, x1                // x10 = push_flag
    mov  x11, x2                // x11 = ret_addr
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
    cbz  x10, .Lenter_no_push
    sub  x23, x23, #8
    str  x11, [x23]
.Lenter_no_push:
    and  x12, x23, #0xf
    bic  x13, x23, #0xf
    mov  sp,  x13
    add  x4,  x23, #8
    adrp x30, _g_sp_pad_page@PAGE
    ldr  x30, [x30, _g_sp_pad_page@PAGEOFF]
    add  x30, x30, x12, lsl #4
    br   x16

.Lenter_orig:
    adrp x16, _g_orig_boundary@PAGE
    ldr  x16, [x16, _g_orig_boundary@PAGEOFF]
    br   x16

// RtlUnwindEx OriginalContext stack-aliasing fix for Wine 12 ARM64EC:
//   When __C_specific_handler / LuaJIT passes DispatcherContext->ContextRecord
//   (pointing to dispatch_ec_exception's saved x64 CONTEXT on the stack above sp)
//   as x4 (ContextRecord), Wine 12's RtlUnwindEx immediately overwrites it via
//   RtlCaptureContext(x4), destroying dispatch_ec_exception's saved context before
//   unwind op 0xEB reads it -> infinite loop at ntdll!dispatch_ec_exception+0x20.
//   Redirects stack-aliasing x4 to a lock-free 64-slot off-stack BSS CONTEXT ring
//   with ZERO SP shift and ZERO LR/callee-saved register changes.
.p2align 4
.globl _my_rtl_unwind_ex_tramp
_my_rtl_unwind_ex_tramp:
    mov  x16, sp
    cmp  x4, x16
    b.lo .Lue_run_orig
    sub  x17, x4, x16
    cmp  x17, #0x40, lsl #12
    b.hs .Lue_run_orig
    adrp x16, _g_unwind_ctx_idx@PAGE
    add  x16, x16, _g_unwind_ctx_idx@PAGEOFF
.Lue_cas:
    ldaxr w17, [x16]
    add   w9, w17, #1
    stlxr w10, w9, [x16]
    cbnz  w10, .Lue_cas
    and   x17, x17, #63
    mov   x9, #0x500
    mul   x17, x17, x9
    adrp  x16, _g_unwind_ctx_ring@PAGE
    add   x16, x16, _g_unwind_ctx_ring@PAGEOFF
    add   x4, x16, x17
.Lue_run_orig:
    adrp  x16, _g_rtl_unwind_tramp@PAGE
    ldr   x16, [x16, _g_rtl_unwind_tramp@PAGEOFF]
    br    x16

// Sync CrossArchitecture single-step mode on _x86_resume when RFLAGS.TF (x17 bit 4)
// differs from ca_ctx->single_step (+0x15c). Keep the existing cache when unchanged.
.p2align 4
.globl _my_x86_resume_tramp
_my_x86_resume_tramp:
    adrp x23, _g_ss_ready@PAGE
    ldr  w23, [x23, _g_ss_ready@PAGEOFF]
    cbz  w23, .Lss_resume_orig
    ldr  x23, [x17, #0x98]
    ubfx w23, w23, #4, #1
    ldrb w24, [x17, #0x15c]
    cmp  w23, w24
    b.eq .Lss_resume_orig
    strb w23, [x17, #0x15c]
    cbnz w23, .Lss_hdr_ss
    adrp x24, _g_norm_cache_hdr@PAGE
    ldr  x24, [x24, _g_norm_cache_hdr@PAGEOFF]
    b    .Lss_hdr_store
.Lss_hdr_ss:
    adrp x24, _g_ss_cache_hdr@PAGE
    ldr  x24, [x24, _g_ss_cache_hdr@PAGEOFF]
.Lss_hdr_store:
    cbz  x24, .Lss_hdr_skip
    str  x24, [x17, #0x128]
.Lss_hdr_skip:
    str  xzr, [x17, #0x180]
.Lss_resume_orig:
    adrp x23, _g_orig_x86_resume@PAGE
    ldr  x23, [x23, _g_orig_x86_resume@PAGEOFF]
    br   x23

// Async-signal-safe guard for ntdll.so _restore_context (+0x1c).
// When SIGUSR1 interrupts an x86-64 thread via libcrossarchitecture.so's park
// helper (amd64_ctx != NULL), libcrossarchitecture always restores x86 state
// directly from ucontext/amd64_ctx and never runs KiRestoreEmulatedContext.
// Skipping _restore_context's 0x390-byte memcpy onto (ctx->Sp & ~0xf) - 0x390
// prevents corrupting live guest Windows stack frames below ctx->Sp.
.p2align 4
.globl _mw19_restore_context_check_tramp
_mw19_restore_context_check_tramp:
    ldr  x9, [x29, #8]
    and  x9, x9, #0xffffffffffff
    adrp x10, _g_mw19_usr1_restore_ret@PAGE
    ldr  x10, [x10, _g_mw19_usr1_restore_ret@PAGEOFF]
    cmp  x9, x10
    b.ne .Lmw19_rc_normal

    ldr  x9, [x29]
    cbz  x9, .Lmw19_rc_normal
    ldr  x10, [x9, #8]
    and  x10, x10, #0xffffffffffff
    adrp x11, _g_mw19_libca_3558_ret@PAGE
    ldr  x11, [x11, _g_mw19_libca_3558_ret@PAGEOFF]
    cmp  x10, x11
    b.ne .Lmw19_rc_normal

    ldur x10, [x9, #-0x10]
    cbz  x10, .Lmw19_rc_normal

    adrp x10, _g_mw19_usr1_stack_fix_hits@PAGE
    add  x10, x10, _g_mw19_usr1_stack_fix_hits@PAGEOFF
.Lmw19_rc_inc:
    ldxr  w11, [x10]
    add   w11, w11, #1
    stxr  w12, w11, [x10]
    cbnz  w12, .Lmw19_rc_inc

    ldr  x8, [x21, #0x100]
    adrp x16, _g_mw19_restore_ctx_direct@PAGE
    ldr  x16, [x16, _g_mw19_restore_ctx_direct@PAGEOFF]
    br   x16

.Lmw19_rc_normal:
    ldr  x0, [x21, #0x108]
    adrp x16, _g_mw19_is_emulated_code@PAGE
    ldr  x16, [x16, _g_mw19_is_emulated_code@PAGEOFF]
    blr  x16
    ldr  x8, [x21, #0x100]
    cbz  w0, .Lmw19_rc_go_direct
    adrp x16, _g_mw19_restore_ctx_emul@PAGE
    ldr  x16, [x16, _g_mw19_restore_ctx_emul@PAGEOFF]
    br   x16
.Lmw19_rc_go_direct:
    adrp x16, _g_mw19_restore_ctx_direct@PAGE
    ldr  x16, [x16, _g_mw19_restore_ctx_direct@PAGEOFF]
    br   x16

// Pure static W^X CrossArchitecture.framework decode_insn (+0x5af8) trampoline
// for zero-guest-write GfeSDK!NVGSDK_Create JIT rewriting (MW19_GFESDK_JIT=1).
// Fast path uses acquire load on base and avoids NEON spill outside GfeSDK.dll.
.p2align 4
.private_extern _mw19_decode_insn_tramp
_mw19_decode_insn_tramp:
    adrp x11, _g_mw19_gfesdk_jit_base@PAGE
    add  x11, x11, _g_mw19_gfesdk_jit_base@PAGEOFF
    ldar x11, [x11]
    cbz  x11, _mw19_orig_decode_insn_tramp
    ldr  x9,  [x0, #0x08]
    add  x10, x9, w1, uxtw
    sub  x10, x10, x11
    adrp x11, _g_mw19_gfesdk_jit_size@PAGE
    ldr  x11, [x11, _g_mw19_gfesdk_jit_size@PAGEOFF]
    cmp  x10, x11
    b.lo .Lmw19_dec_slow
.p2align 4
.private_extern _mw19_orig_decode_insn_tramp
_mw19_orig_decode_insn_tramp:
    .long 0xd503237f            // pacibsp
    sub  sp, sp, #0x90
    stp  x28, x27, [sp, #0x30]
    stp  x26, x25, [sp, #0x40]
    adrp x16, _g_mw19_decode_insn_resume@PAGE
    ldr  x16, [x16, _g_mw19_decode_insn_resume@PAGEOFF]
    br   x16

.Lmw19_dec_slow:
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
    bl   _mw19_decode_insn_slow_c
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

// Guard Wine 12 ARM64EC ole32.dll!RevokeDragDrop against dereferencing a
// cross-process IDropTarget* (e.g. msedgewebview2.exe's child HWND property
// read inside IW8x.exe). Strictly installed in IW8x.exe only.
.p2align 4
.private_extern _mw19_iw8x_revoke_dd_tramp
_mw19_iw8x_revoke_dd_tramp:
    cbz  x0, .Liw8x_dd_skip
    sub  sp, sp, #0xb0
    stp  x0,  x1,  [sp, #0x00]
    stp  x2,  x3,  [sp, #0x10]
    stp  x4,  x5,  [sp, #0x20]
    stp  x6,  x7,  [sp, #0x30]
    stp  x9,  x10, [sp, #0x40]
    stp  x11, x12, [sp, #0x50]
    stp  x13, x14, [sp, #0x60]
    stp  x15, x16, [sp, #0x70]
    stp  x17, x18, [sp, #0x80]
    stp  x29, x30, [sp, #0x90]
    bl   _mw19_iw8x_check_droptarget_c
    mov  x8, x0
    ldp  x0,  x1,  [sp, #0x00]
    ldp  x2,  x3,  [sp, #0x10]
    ldp  x4,  x5,  [sp, #0x20]
    ldp  x6,  x7,  [sp, #0x30]
    ldp  x9,  x10, [sp, #0x40]
    ldp  x11, x12, [sp, #0x50]
    ldp  x13, x14, [sp, #0x60]
    ldp  x15, x16, [sp, #0x70]
    ldp  x17, x18, [sp, #0x80]
    ldp  x29, x30, [sp, #0x90]
    add  sp, sp, #0xb0
    cbz  x8, .Liw8x_dd_skip
    adrp x10, _g_ole32_release_thunk@PAGE
    ldr  x10, [x10, _g_ole32_release_thunk@PAGEOFF]
    adrp x16, _g_ole32_revoke_ok@PAGE
    ldr  x16, [x16, _g_ole32_revoke_ok@PAGEOFF]
    br   x16
.Liw8x_dd_skip:
    adrp x16, _g_ole32_revoke_skip@PAGE
    ldr  x16, [x16, _g_ole32_revoke_skip@PAGEOFF]
    br   x16
