/*
 * Siliconium Clean-Room Native ARM64 6-Stream Huffman Kernel for Oodle Kraken
 * Copyright (c) 2026 Siliconium contributors
 * SPDX-License-Identifier: MIT
 *
 * Zero-spill ARM64 assembly hot loop decoding 6 independent MSB-first (RBIT)
 * 11-bit Huffman streams simultaneously (5 symbols/stream = 30 bytes/iter).
 *
 * State struct layout (SilHuff6State):
 *   offset  0: const uint8_t *p[6]   (pa0, pa1, pa2, pb0, pb1, pb2)
 *   offset 48: uint64_t       b[6]   (a0,  a1,  a2,  b0,  b1,  b2)
 *   offset 96: uint32_t       c[6]   (ca0, ca1, ca2, cb0, cb1, cb2)
 */

#if defined(__aarch64__)

.text
.align 4

#if defined(__APPLE__)
.globl _sil_huff6_msb_arm64
_sil_huff6_msb_arm64:
#else
.globl sil_huff6_msb_arm64
sil_huff6_msb_arm64:
#endif
    /* Args:
     *   x0 = const uint16_t *lut  (2048 entries: (sym << 8) | len)
     *   x1 = uint8_t        *oa   (half A output pointer)
     *   x2 = uint8_t        *ob   (half B output pointer)
     *   x3 = SilHuff6State  *st   (6 ptrs, 6 bitbufs, 6 bitcounts)
     *   x4 = size_t          iters (number of 30-byte iterations, > 0)
     *
     * Live registers inside loop (ZERO stack spills!):
     *   x0       = lut
     *   x1, x2   = oa, ob
     *   x3       = st (untouched until epilogue)
     *   x4       = iters
     *   x6..x11  = pa0, pa1, pa2, pb0, pb1, pb2
     *   x12..x17 = a0,  a1,  a2,  b0,  b1,  b2
     *   w19..w24 = ca0, ca1, ca2, cb0, cb1, cb2 (bits 0..5 exact; bits 6..31 ignored)
     *   x25..x30 = scratch (refill words / LUT entries)
     */
    stp x19, x20, [sp, #-96]!
    stp x21, x22, [sp, #16]
    stp x23, x24, [sp, #32]
    stp x25, x26, [sp, #48]
    stp x27, x28, [sp, #64]
    stp x29, x30, [sp, #80]

    ldp x6,  x7,  [x3, #0]
    ldp x8,  x9,  [x3, #16]
    ldp x10, x11, [x3, #32]

    ldp x12, x13, [x3, #48]
    ldp x14, x15, [x3, #64]
    ldp x16, x17, [x3, #80]

    ldp w19, w20, [x3, #96]
    ldp w21, w22, [x3, #104]
    ldp w23, w24, [x3, #112]

    .p2align 4
1:
    /* Branchless refill all 6 streams to 56..63 bits in parallel */
    ldr  x25, [x6]
    ldur x26, [x7, #-8]
    ldr  x27, [x8]
    ldr  x28, [x9]
    ldur x29, [x10, #-8]
    ldr  x30, [x11]
    rev  x26, x26
    rev  x29, x29
    rbit x25, x25
    rbit x26, x26
    rbit x27, x27
    rbit x28, x28
    rbit x29, x29
    rbit x30, x30
    lsr  x25, x25, x19
    lsr  x26, x26, x20
    lsr  x27, x27, x21
    lsr  x28, x28, x22
    lsr  x29, x29, x23
    lsr  x30, x30, x24
    orr  x12, x12, x25
    orr  x13, x13, x26
    orr  x14, x14, x27
    orr  x15, x15, x28
    orr  x16, x16, x29
    orr  x17, x17, x30

    /* Advance pointers BEFORE decoding 5 symbols so next-iter loads overlap!
     * adv = (63 - (c & 63)) >> 3 == ((~c) >> 3) & 7 */
    mvn  w25, w19
    mvn  w26, w20
    mvn  w27, w21
    mvn  w28, w22
    mvn  w29, w23
    mvn  w30, w24
    ubfx w25, w25, #3, #3
    ubfx w26, w26, #3, #3
    ubfx w27, w27, #3, #3
    ubfx w28, w28, #3, #3
    ubfx w29, w29, #3, #3
    ubfx w30, w30, #3, #3
    add  x6,  x6,  x25
    sub  x7,  x7,  x26
    add  x8,  x8,  x27
    add  x9,  x9,  x28
    sub  x10, x10, x29
    add  x11, x11, x30
    orr  w19, w19, #56
    orr  w20, w20, #56
    orr  w21, w21, #56
    orr  w22, w22, #56
    orr  w23, w23, #56
    orr  w24, w24, #56

.macro SIL_STEP6 off
    lsr  x25, x12, #53
    lsr  x26, x13, #53
    lsr  x27, x14, #53
    lsr  x28, x15, #53
    lsr  x29, x16, #53
    lsr  x30, x17, #53
    ldrh w25, [x0, x25, lsl #1]
    ldrh w26, [x0, x26, lsl #1]
    ldrh w27, [x0, x27, lsl #1]
    ldrh w28, [x0, x28, lsl #1]
    ldrh w29, [x0, x29, lsl #1]
    ldrh w30, [x0, x30, lsl #1]
    lsl  x12, x12, x25
    lsl  x13, x13, x26
    lsl  x14, x14, x27
    lsl  x15, x15, x28
    lsl  x16, x16, x29
    lsl  x17, x17, x30
    /* Bits 0..5 of w19..w24 stay exact (56 - 5*11 >= 1, never borrows bit 6!) */
    sub  w19, w19, w25
    sub  w20, w20, w26
    sub  w21, w21, w27
    sub  w22, w22, w28
    sub  w23, w23, w29
    sub  w24, w24, w30
    lsr  w25, w25, #8
    lsr  w26, w26, #8
    lsr  w27, w27, #8
    lsr  w28, w28, #8
    lsr  w29, w29, #8
    lsr  w30, w30, #8
    strb w25, [x1, #\off]
    strb w26, [x1, #\off+1]
    strb w27, [x1, #\off+2]
    strb w28, [x2, #\off]
    strb w29, [x2, #\off+1]
    strb w30, [x2, #\off+2]
.endm

    SIL_STEP6 0
    SIL_STEP6 3
    SIL_STEP6 6
    SIL_STEP6 9
    SIL_STEP6 12

    add  x1,  x1,  #15
    add  x2,  x2,  #15
    subs x4,  x4,  #1
    b.ne 1b

    /* Clean high bits of bitcounts before returning to C */
    and  w19, w19, #63
    and  w20, w20, #63
    and  w21, w21, #63
    and  w22, w22, #63
    and  w23, w23, #63
    and  w24, w24, #63

    stp x6,  x7,  [x3, #0]
    stp x8,  x9,  [x3, #16]
    stp x10, x11, [x3, #32]

    stp x12, x13, [x3, #48]
    stp x14, x15, [x3, #64]
    stp x16, x17, [x3, #80]

    stp w19, w20, [x3, #96]
    stp w21, w22, [x3, #104]
    stp w23, w24, [x3, #112]

    ldp x29, x30, [sp, #80]
    ldp x27, x28, [sp, #64]
    ldp x25, x26, [sp, #48]
    ldp x23, x24, [sp, #32]
    ldp x21, x22, [sp, #16]
    ldp x19, x20, [sp], #96
    ret

#endif /* __aarch64__ */
