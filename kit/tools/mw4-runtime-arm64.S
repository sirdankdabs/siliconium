.text

// External globals from mw4-runtime-arm64.c:
//   _g_mw4_rt_orig_compile_resume   (uint64_t)
//   _g_mw4_rt_usr1_restore_ret      (uint64_t)
//   _g_mw4_rt_libca_3558_ret        (uint64_t)
//   _g_mw4_rt_is_emulated_code      (uint64_t)
//   _g_mw4_rt_restore_ctx_direct    (uint64_t)
//   _g_mw4_rt_restore_ctx_emul      (uint64_t)
//   _g_mw4_rt_usr1_stack_fix_hits   (uint32_t)
//   _g_mw4_rt_orig_show_win_resume  (uint64_t)

// Hook 1: Pure static W^X trampoline for D3DMetal D3DMStageCache::CompileAndLinkStage.
// Preserves x0..x8, x18 (Windows TEB), x29, x30 across _mw4_rt_stage_bc_apply_c(IRCompiler*, stage),
// then replays the exact 4 verified prologue words (0xd10283ff, 0xa90567fa, 0xa9065ff8, 0xa90757f6)
// and branches to orig+16 via x16. Zero mmap / zero MAP_JIT.
.p2align 4
.globl _mw4_rt_stage_bc_tramp
_mw4_rt_stage_bc_tramp:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x0,  x1,  [sp, #16]
    stp x2,  x3,  [sp, #32]
    stp x4,  x5,  [sp, #48]
    stp x6,  x7,  [sp, #64]
    stp x8,  x18, [sp, #80]
    mov x0,  x1
    mov w1,  w4
    bl  _mw4_rt_stage_bc_apply_c
    ldp x8,  x18, [sp, #80]
    ldp x6,  x7,  [sp, #64]
    ldp x4,  x5,  [sp, #48]
    ldp x2,  x3,  [sp, #32]
    ldp x0,  x1,  [sp, #16]
    ldp x29, x30, [sp], #112
    sub sp,  sp,  #0xa0
    stp x26, x25, [sp, #0x50]
    stp x24, x23, [sp, #0x60]
    stp x22, x21, [sp, #0x70]
    adrp x16, _g_mw4_rt_orig_compile_resume@PAGE
    ldr  x16, [x16, _g_mw4_rt_orig_compile_resume@PAGEOFF]
    br   x16

// Hook 3: Async-signal-safe guard for ntdll.so _restore_context (+0x1c).
// When SIGUSR1 parks an x86-64 thread via libcrossarchitecture.so (amd64_ctx != NULL),
// libcrossarchitecture restores x86 state directly from ucontext/amd64_ctx and never
// runs KiRestoreEmulatedContext. Skipping _restore_context's 0x390-byte copy onto
// (ctx->Sp & ~0xf) - 0x390 prevents corrupting live guest Windows stack frames.
.p2align 4
.globl _mw4_rt_restore_context_check_tramp
_mw4_rt_restore_context_check_tramp:
    ldr  x9, [x29, #8]
    and  x9, x9, #0xffffffffffff
    adrp x10, _g_mw4_rt_usr1_restore_ret@PAGE
    ldr  x10, [x10, _g_mw4_rt_usr1_restore_ret@PAGEOFF]
    cmp  x9, x10
    b.ne Lmw4_rc_normal

    ldr  x9, [x29]
    cbz  x9, Lmw4_rc_normal
    ldr  x10, [x9, #8]
    and  x10, x10, #0xffffffffffff
    adrp x11, _g_mw4_rt_libca_3558_ret@PAGE
    ldr  x11, [x11, _g_mw4_rt_libca_3558_ret@PAGEOFF]
    cmp  x10, x11
    b.ne Lmw4_rc_normal

    ldur x10, [x9, #-0x10]
    cbz  x10, Lmw4_rc_normal

    adrp x10, _g_mw4_rt_usr1_stack_fix_hits@PAGE
    add  x10, x10, _g_mw4_rt_usr1_stack_fix_hits@PAGEOFF
Lmw4_rc_inc:
    ldxr  w11, [x10]
    add   w11, w11, #1
    stxr  w12, w11, [x10]
    cbnz  w12, Lmw4_rc_inc

    ldr  x8, [x21, #0x100]
    adrp x16, _g_mw4_rt_restore_ctx_direct@PAGE
    ldr  x16, [x16, _g_mw4_rt_restore_ctx_direct@PAGEOFF]
    br   x16

Lmw4_rc_normal:
    ldr  x0, [x21, #0x108]
    adrp x16, _g_mw4_rt_is_emulated_code@PAGE
    ldr  x16, [x16, _g_mw4_rt_is_emulated_code@PAGEOFF]
    blr  x16
    ldr  x8, [x21, #0x100]
    cbz  w0, Lmw4_rc_go_direct
    adrp x16, _g_mw4_rt_restore_ctx_emul@PAGE
    ldr  x16, [x16, _g_mw4_rt_restore_ctx_emul@PAGEOFF]
    br   x16
Lmw4_rc_go_direct:
    adrp x16, _g_mw4_rt_restore_ctx_direct@PAGE
    ldr  x16, [x16, _g_mw4_rt_restore_ctx_direct@PAGEOFF]
    br   x16

// Hook 4: Pure static W^X relay + post-call trampoline for win32u.so _NtUserShowWindow.
// Replays the exact 4 verified Wine 12 arm64 prologue words (0xa9bc5ff8, 0xa90157f6,
// 0xa9024ff4, 0xa9037bfd) then resumes at orig+16. Zero mmap / zero MAP_JIT.
.p2align 4
.globl _mw4_rt_show_window_orig_relay
_mw4_rt_show_window_orig_relay:
    stp x24, x23, [sp, #-0x40]!
    stp x22, x21, [sp, #0x10]
    stp x20, x19, [sp, #0x20]
    stp x29, x30, [sp, #0x30]
    adrp x16, _g_mw4_rt_orig_show_win_resume@PAGE
    ldr  x16, [x16, _g_mw4_rt_orig_show_win_resume@PAGEOFF]
    br   x16

.p2align 4
.globl _mw4_rt_show_window_tramp
_mw4_rt_show_window_tramp:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x0,  x1,  [sp, #16]
    str x18, [sp, #32]
    bl  _mw4_rt_show_window_orig_relay
    str x0,  [sp, #40]
    ldp x0,  x1,  [sp, #16]
    bl  _mw4_rt_post_show_window_c
    ldr x0,  [sp, #40]
    ldr x18, [sp, #32]
    ldp x29, x30, [sp], #48
    ret
