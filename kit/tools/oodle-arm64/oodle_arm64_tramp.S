/*
 * Siliconium Native ARM64EC Entry Trampoline for oo2core_8_win64.dll!OodleLZ_Decompress
 * Copyright (c) 2026 Siliconium contributors
 * SPDX-License-Identifier: MIT
 *
 * Pure static W^X signed Mach-O page (16 KB aligned so its 4 KB EC bitmap bit
 * isolates cleanly from all surrounding code). Zero dynamic ARM64 mmap/MAP_JIT.
 *
 * CrossArch _host_boundary_enter_live invokes EC-marked addresses by reading:
 *   int32_t rel = *(int32_t *)(entry_va - 4) & ~3;
 *   br (entry_va + rel);
 * with Win64 args mapped to:
 *   x0 = RCX (compBuf)
 *   x1 = RDX (compBufSize)
 *   x2 = R8  (rawBuf)
 *   x3 = R9  (rawLen)
 *   x4 = guest RSP after popping return address (16B aligned)
 *   x18 = Windows TEB
 *   x30 = guest x86-64 return address
 *
 * Return back to x86-64 places RAX in x8 and branches to ntdll.dll's
 * __os_arm64x_dispatch_ret (resolved dynamically from CHPE metadata chpe[6]).
 */

#if defined(__aarch64__) && defined(__APPLE__)

.text

/* Dedicated 16 KB-aligned page for the ARM64EC entry stub */
.p2align 14
.globl _sil_oodle_ec_stub_page
_sil_oodle_ec_stub_page:
    .space 60
    .long _sil_oodle_ec_entry - _sil_oodle_ec_entry_va

.globl _sil_oodle_ec_entry_va
_sil_oodle_ec_entry_va:
    nop

.p2align 4
.globl _sil_oodle_ec_entry
_sil_oodle_ec_entry:
    /* Preserve full 128-bit XMM6..XMM15 (q6..q15), frame/link (x29, x30),
     * and Windows TEB (x18). Darwin C ABI already preserves x19..x28. */
    stp q6,  q7,  [sp, #-0xc0]!
    stp q8,  q9,  [sp, #0x20]
    stp q10, q11, [sp, #0x40]
    stp q12, q13, [sp, #0x60]
    stp q14, q15, [sp, #0x80]
    stp x29, x30, [sp, #0xa0]
    str x18,      [sp, #0xb0]
    add x29, sp,  #0xa0

    /* x0=compBuf, x1=compBufSize, x2=rawBuf, x3=rawLen, x4=guest_rsp */
    bl  _sil_oodle_arm64_dispatch

    /* CrossArch ARM64EC return value goes in x8 (mapped back to x86 RAX) */
    mov x8, x0

    /* Load live __os_arm64x_dispatch_ret code pointer from ntdll chpe[6] slot */
    adrp x1, _g_sil_arm64x_dispatch_ret_slot@PAGE
    ldr  x1, [x1, _g_sil_arm64x_dispatch_ret_slot@PAGEOFF]
    ldr  x1, [x1]

    ldr x18,      [sp, #0xb0]
    ldp x29, x30, [sp, #0xa0]
    ldp q14, q15, [sp, #0x80]
    ldp q12, q13, [sp, #0x60]
    ldp q10, q11, [sp, #0x40]
    ldp q8,  q9,  [sp, #0x20]
    ldp q6,  q7,  [sp], #0xc0
    br  x1

/* Pad to end of 4 KB page so nothing else shares this EC bitmap bit */
.p2align 12
_sil_oodle_ec_stub_page_end:

#endif /* __aarch64__ && __APPLE__ */
