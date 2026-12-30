.text

// External globals from C (coldwar-crossarch-nop.c):
//   _g_cw_orig_boundary       (void*)
//   _g_cw_orig_boundary_live  (void*)
//   _g_cw_sp_pad_page         (void*, 16x16-byte x86-64 `lea rsp,[rsp+r]; ret` stubs)
//   _g_cw_sp_align_enabled    (int)

.p2align 4
.globl _cw_perm_query_neon_save
_cw_perm_query_neon_save:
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
    bl _cw_perm_query_c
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
.globl _cw_perm_mprotect_neon_save
_cw_perm_mprotect_neon_save:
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
    bl _cw_perm_mprotect_c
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
.globl _cw_call_orig_perm_query
_cw_call_orig_perm_query:
    mov x9, x0
    mov x0, x1
    mov x1, x2
    mov x8, x3
    br x9

// Universal SP-alignment wrapper for _host_boundary_enter_live
.p2align 4
.globl _cw_host_boundary_enter_live
_cw_host_boundary_enter_live:
    tst x4, #7
    b.ne .Lcw_live_unaligned
.Lcw_live_orig:
    adrp x17, _g_cw_orig_boundary_live@PAGE
    ldr  x17, [x17, _g_cw_orig_boundary_live@PAGEOFF]
    br   x17

.Lcw_live_unaligned:
    adrp x17, _g_cw_sp_align_enabled@PAGE
    ldr  w17, [x17, _g_cw_sp_align_enabled@PAGEOFF]
    cbz  w17, .Lcw_live_orig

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
    cbnz w17, .Lcw_live_slow
    mov  x24, #-0xfe00
    movk x24, #0xd63f, lsl #16
    ldursw x17, [x16, #-4]
    cmp  x17, x24
    b.eq .Lcw_live_slow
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
    adrp x30, _g_cw_sp_pad_page@PAGE
    ldr  x30, [x30, _g_cw_sp_pad_page@PAGEOFF]
    add  x30, x30, x24, lsl #4
    br   x17

.Lcw_live_slow:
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
    b    _cw_host_boundary_enter

// Universal SP-alignment wrapper for _host_boundary_enter
.p2align 4
.globl _cw_host_boundary_enter
_cw_host_boundary_enter:
    adrp x16, _g_cw_sp_align_enabled@PAGE
    ldr  w16, [x16, _g_cw_sp_align_enabled@PAGEOFF]
    cbz  w16, .Lcw_enter_orig
    ldr  x9,  [x18, #0x1788]
    ldr  x10, [x9,  #0x40]
    ldr  x11, [x10, #0x20]
    tst  x11, #7
    b.eq .Lcw_enter_orig
    mov  x12, #-0xfe00
    movk x12, #0xd63f, lsl #16
    ldursw x13, [x0, #-4]
    cmp  x13, x12
    b.eq .Lcw_enter_orig
    ldr  w14, [x9, #0x580]
    cbnz w14, .Lcw_enter_orig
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
    cbz  x10, .Lcw_enter_no_push
    sub  x23, x23, #8
    str  x11, [x23]
.Lcw_enter_no_push:
    and  x12, x23, #0xf
    bic  x13, x23, #0xf
    mov  sp,  x13
    add  x4,  x23, #8
    adrp x30, _g_cw_sp_pad_page@PAGE
    ldr  x30, [x30, _g_cw_sp_pad_page@PAGEOFF]
    add  x30, x30, x12, lsl #4
    br   x16

.Lcw_enter_orig:
    adrp x16, _g_cw_orig_boundary@PAGE
    ldr  x16, [x16, _g_cw_orig_boundary@PAGEOFF]
    br   x16

// RtlUnwindEx OriginalContext stack-aliasing guard for Wine 12 ARM64EC
.p2align 4
.globl _cw_rtl_unwind_ex_tramp
_cw_rtl_unwind_ex_tramp:
    mov  x16, sp
    cmp  x4, x16
    b.lo .Lcw_ue_run_orig
    sub  x17, x4, x16
    cmp  x17, #0x40, lsl #12
    b.hs .Lcw_ue_run_orig
    adrp x16, _g_cw_unwind_ctx_idx@PAGE
    add  x16, x16, _g_cw_unwind_ctx_idx@PAGEOFF
.Lcw_ue_cas:
    ldaxr w17, [x16]
    add   w9, w17, #1
    stlxr w10, w9, [x16]
    cbnz  w10, .Lcw_ue_cas
    and   x17, x17, #63
    mov   x9, #0x500
    mul   x17, x17, x9
    adrp  x16, _g_cw_unwind_ctx_ring@PAGE
    add   x16, x16, _g_cw_unwind_ctx_ring@PAGEOFF
    add   x4, x16, x17
.Lcw_ue_run_orig:
    adrp  x16, _g_cw_rtl_unwind_tramp@PAGE
    ldr   x16, [x16, _g_cw_rtl_unwind_tramp@PAGEOFF]
    br    x16

// Sync CrossArchitecture single-step mode on _x86_resume when RFLAGS.TF (x17 bit 4)
// differs from ca_ctx->single_step (+0x15c).
.p2align 4
.globl _cw_x86_resume_tramp
_cw_x86_resume_tramp:
    adrp x23, _g_cw_ss_ready@PAGE
    ldr  w23, [x23, _g_cw_ss_ready@PAGEOFF]
    cbz  w23, .Lcw_ss_resume_orig
    ldr  x23, [x17, #0x98]
    ubfx w23, w23, #4, #1
    ldrb w24, [x17, #0x15c]
    cmp  w23, w24
    b.eq .Lcw_ss_resume_orig
    strb w23, [x17, #0x15c]
    cbnz w23, .Lcw_ss_hdr_ss
    adrp x24, _g_cw_norm_cache_hdr@PAGE
    ldr  x24, [x24, _g_cw_norm_cache_hdr@PAGEOFF]
    b    .Lcw_ss_hdr_store
.Lcw_ss_hdr_ss:
    adrp x24, _g_cw_ss_cache_hdr@PAGE
    ldr  x24, [x24, _g_cw_ss_cache_hdr@PAGEOFF]
.Lcw_ss_hdr_store:
    cbz  x24, .Lcw_ss_hdr_skip
    str  x24, [x17, #0x128]
.Lcw_ss_hdr_skip:
    str  xzr, [x17, #0x180]
.Lcw_ss_resume_orig:
    adrp x23, _g_cw_orig_x86_resume@PAGE
    ldr  x23, [x23, _g_cw_orig_x86_resume@PAGEOFF]
    br   x23

// NEON-safe fast-path wrapper for CrossArchitecture x86 decoder (gptk4b4 +0x5af8).
// Strictly scoped to BlackOpsColdWar.exe ([g_cw_main_exe_base, +size)) and 64-bit
// mode (dec[0] == 0). Rewrites Cold War's unaligned 64-bit reader-lock acquire
// (build-agnostic across Own Files, Steam, and alternate Cold War builds -> 32-bit
// atomics) and verified Bink prefetch StreamClose call sites (Own Files RVA
// 0x0c5d0bda..be8 and Steam RVA 0x0c58abaa..bb8 -> blocking WaitForPrefetchSlot
// +0x3a3) at JIT decode time without modifying BlackOpsColdWar.exe .text.
.p2align 4
.globl _cw_decode_insn_tramp
_cw_decode_insn_tramp:
    ldrb w9,  [x0, #0x00]           // mode: only 64-bit x86-64 (0)
    cbnz w9,  .Lcw_dec_orig
    ldr  x9,  [x0, #0x08]           // base
    add  x10, x9, w1, uxtw          // pc = base + (uint64_t)off
    cmp  x10, x9
    b.lo .Lcw_dec_orig

    // Fast reject all non-BlackOpsColdWar.exe modules once main EXE range is known.
    // Acquire load pairs with release store of _g_cw_main_exe_base after size.
    adrp x11, _g_cw_main_exe_base@PAGE
    add  x11, x11, _g_cw_main_exe_base@PAGEOFF
    ldar x11, [x11]
    cbz  x11, .Lcw_dec_bounds
    sub  x15, x10, x11
    adrp x12, _g_cw_main_exe_size@PAGE
    ldr  x12, [x12, _g_cw_main_exe_size@PAGEOFF]
    cmp  x15, x12
    b.hs .Lcw_dec_orig

.Lcw_dec_bounds:
    cmp  x10, #0x10000
    b.lo .Lcw_dec_orig
    ldr  x13, [x0, #0x10]           // end
    cmp  x10, x13
    b.hs .Lcw_dec_orig
    sub  x12, x13, x10              // avail = end - pc
    cmp  x12, #4
    b.lo .Lcw_dec_orig
    and  w14, w10, #0xfff           // pgo = pc & 0xfff
    cmp  w14, #0xffc
    b.hi .Lcw_dec_page_tail         // never 4-byte-load across a 4KB page boundary
    ldr  w11, [x10]

    // Build-agnostic unaligned 64-bit reader-lock acquire (BlackOpsColdWar.exe):
    //   +0x00: 48 8b be [disp32] ((disp32 & 7) == 4)
    //   +0x0e: 4c 8d 77 01
    //   +0x31: f0 4c 0f b1 b6 [disp32]
    mov  w12, #0x8d4c
    movk w12, #0x0177, lsl #16      // 0x01778d4c
    cmp  w11, w12
    b.eq .Lcw_dec_slow
    mov  w12, #0x4cf0
    movk w12, #0xb10f, lsl #16      // 0xb10f4cf0
    cmp  w11, w12
    b.eq .Lcw_dec_slow
    and  w15, w11, #0x07ffffff
    mov  w12, #0x8b48
    movk w12, #0x04be, lsl #16      // 0x04be8b48
    cmp  w15, w12
    b.eq .Lcw_dec_slow

    // Verified Bink prefetch StreamClose sites (Own Files 0xbda..be8 & Steam 0xbaa..bb8):
    // Gate all StreamClose opcode checks on pgo in [0xbaa..0xbe8] so common LEAs
    // (48 8d 4a 48 / 48 8d 53 a0) outside these 8 page offsets never spill NEON.
    sub  w15, w14, #0xbaa
    cmp  w15, #(0xbe8 - 0xbaa)
    b.hi .Lcw_dec_orig
    cmp  w14, #0xbda
    b.eq .Lcw_dec_sc_bda
    cmp  w14, #0xbaa
    b.eq .Lcw_dec_sc_bda
    cmp  w14, #0xbde
    b.eq .Lcw_dec_sc_bde
    cmp  w14, #0xbae
    b.eq .Lcw_dec_sc_bde
    cmp  w14, #0xbe4
    b.eq .Lcw_dec_sc_be4
    cmp  w14, #0xbb4
    b.eq .Lcw_dec_sc_be4
    cmp  w14, #0xbe8
    b.eq .Lcw_dec_sc_be8
    cmp  w14, #0xbb8
    b.ne .Lcw_dec_orig
.Lcw_dec_sc_be8:
    mov  w12, #0x33e8
    movk w12, #0x26c7, lsl #16      // 0x26c733e8 (Own Files)
    cmp  w11, w12
    b.eq .Lcw_dec_slow
    mov  w12, #0xd3e8
    movk w12, #0x26cd, lsl #16      // 0x26cdd3e8 (Steam)
    cmp  w11, w12
    b.eq .Lcw_dec_slow
    b    .Lcw_dec_orig
.Lcw_dec_sc_bda:
    mov  w12, #0x8d48
    movk w12, #0xa053, lsl #16      // 0xa0538d48
    cmp  w11, w12
    b.eq .Lcw_dec_slow
    b    .Lcw_dec_orig
.Lcw_dec_sc_bde:
    mov  w12, #0xb841
    movk w12, #0x0001, lsl #16      // 0x0001b841
    cmp  w11, w12
    b.eq .Lcw_dec_slow
    b    .Lcw_dec_orig
.Lcw_dec_sc_be4:
    mov  w12, #0x8d48
    movk w12, #0x484a, lsl #16      // 0x484a8d48
    cmp  w11, w12
    b.eq .Lcw_dec_slow
    b    .Lcw_dec_orig

.Lcw_dec_page_tail:
    // Last 3 bytes of a 4KB page (0xffd..0xfff): load only 1 byte on the
    // current page and route candidate lead opcodes to C safe_read().
    ldrb w11, [x10]
    cmp  w11, #0x48
    b.eq .Lcw_dec_slow
    cmp  w11, #0x4c
    b.eq .Lcw_dec_slow
    cmp  w11, #0xf0
    b.eq .Lcw_dec_slow
.Lcw_dec_orig:
    adrp x16, _g_cw_orig_decode_insn@PAGE
    ldr  x16, [x16, _g_cw_orig_decode_insn@PAGEOFF]
    br   x16
.Lcw_dec_slow:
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
    bl   _cw_decode_insn_slow_c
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

// Async-signal-safe guard for ntdll.so _restore_context (+0x1c).
// When SIGUSR1 interrupts an x86-64 thread via libcrossarchitecture.so's park
// helper (amd64_ctx != NULL), libcrossarchitecture always restores x86 state
// directly from ucontext/amd64_ctx and never runs KiRestoreEmulatedContext.
// Skipping _restore_context's 0x390-byte memcpy onto (ctx->Sp & ~0xf) - 0x390
// prevents corrupting live guest Windows stack frames below ctx->Sp.
.p2align 4
.globl _cw_restore_context_check_tramp
_cw_restore_context_check_tramp:
    ldr  x9, [x29, #8]
    and  x9, x9, #0xffffffffffff
    adrp x10, _g_cw_usr1_restore_ret@PAGE
    ldr  x10, [x10, _g_cw_usr1_restore_ret@PAGEOFF]
    cmp  x9, x10
    b.ne .Lcw_rc_normal

    ldr  x9, [x29]
    cbz  x9, .Lcw_rc_normal
    ldr  x10, [x9, #8]
    and  x10, x10, #0xffffffffffff
    adrp x11, _g_cw_libca_3558_ret@PAGE
    ldr  x11, [x11, _g_cw_libca_3558_ret@PAGEOFF]
    cmp  x10, x11
    b.ne .Lcw_rc_normal

    ldur x10, [x9, #-0x10]
    cbz  x10, .Lcw_rc_normal

    adrp x10, _g_cw_usr1_stack_fix_hits@PAGE
    add  x10, x10, _g_cw_usr1_stack_fix_hits@PAGEOFF
.Lcw_rc_inc:
    ldxr  w11, [x10]
    add   w11, w11, #1
    stxr  w12, w11, [x10]
    cbnz  w12, .Lcw_rc_inc

    ldr  x8, [x21, #0x100]
    adrp x16, _g_cw_restore_ctx_direct@PAGE
    ldr  x16, [x16, _g_cw_restore_ctx_direct@PAGEOFF]
    br   x16

.Lcw_rc_normal:
    ldr  x0, [x21, #0x108]
    adrp x16, _g_cw_is_emulated_code@PAGE
    ldr  x16, [x16, _g_cw_is_emulated_code@PAGEOFF]
    blr  x16
    ldr  x8, [x21, #0x100]
    cbz  w0, .Lcw_rc_go_direct
    adrp x16, _g_cw_restore_ctx_emul@PAGE
    ldr  x16, [x16, _g_cw_restore_ctx_emul@PAGEOFF]
    br   x16
.Lcw_rc_go_direct:
    adrp x16, _g_cw_restore_ctx_direct@PAGE
    ldr  x16, [x16, _g_cw_restore_ctx_direct@PAGEOFF]
    br   x16
