/*
 * Siliconium Clean-Room Native ARM64 Oodle Kraken Decoder
 * Copyright (c) 2026 Siliconium contributors
 * SPDX-License-Identifier: MIT
 */

#include "kraken_arm64.h"

#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#if defined(__ARM_NEON) || defined(__aarch64__)
#include <arm_neon.h>
#define SIL_USE_NEON 1
#else
#define SIL_USE_NEON 0
#endif

#define SIL_LIKELY(x)   __builtin_expect(!!(x), 1)
#define SIL_UNLIKELY(x) __builtin_expect(!!(x), 0)

/* Unaligned little-endian loads & stores */
static inline uint16_t load_u16(const void *p) {
    uint16_t v;
    memcpy(&v, p, 2);
    return v;
}
static inline uint32_t load_u32(const void *p) {
    uint32_t v;
    memcpy(&v, p, 4);
    return v;
}
static inline void store_u32(void *p, uint32_t v) {
    memcpy(p, &v, 4);
}
static inline uint64_t load_u64(const void *p) {
    uint64_t v;
    memcpy(&v, p, 8);
    return v;
}
static inline void store_u64(void *p, uint64_t v) {
    memcpy(p, &v, 8);
}
static inline uint32_t load_be24(const uint8_t *p) {
    return ((uint32_t)p[0] << 16) | ((uint32_t)p[1] << 8) | (uint32_t)p[2];
}
static inline uint32_t load_le24(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16);
}
static inline uint64_t bitrev64(uint64_t v) {
#if defined(__clang__) && defined(__aarch64__)
    return __builtin_bitreverse64(v);
#else
    v = ((v & 0x5555555555555555ULL) << 1) | ((v >> 1) & 0x5555555555555555ULL);
    v = ((v & 0x3333333333333333ULL) << 2) | ((v >> 2) & 0x3333333333333333ULL);
    v = ((v & 0x0F0F0F0F0F0F0F0FULL) << 4) | ((v >> 4) & 0x0F0F0F0F0F0F0F0FULL);
    return __builtin_bswap64(v);
#endif
}

static inline int bsr32(uint32_t v) {
    return 31 - __builtin_clz(v);
}

/* =========================================================================
 * MSB-first forward/backward bitreader (used for headers, tables, offsets)
 * ========================================================================= */
typedef struct {
    const uint8_t *p;
    const uint8_t *end;
    uint64_t bits;
    int bitcount; /* valid bits in top of `bits`, 0..64 */
} MsbFwd;

static inline void msb_fwd_init(MsbFwd *r, const uint8_t *p, const uint8_t *end) {
    r->p = p;
    r->end = end;
    r->bits = 0;
    r->bitcount = 0;
}

static inline void msb_fwd_refill(MsbFwd *r) {
    if (r->bitcount < 57) {
        if (SIL_LIKELY(r->end - r->p >= 8)) {
            uint64_t w = __builtin_bswap64(load_u64(r->p));
            r->bits |= (w >> r->bitcount);
            int adv = (63 - r->bitcount) >> 3;
            r->p += adv;
            r->bitcount += adv * 8;
        } else {
            while (r->bitcount <= 56 && r->p < r->end) {
                r->bits |= (uint64_t)(*r->p++) << (56 - r->bitcount);
                r->bitcount += 8;
            }
        }
    }
}

static inline uint32_t msb_fwd_read(MsbFwd *r, int n) {
    if (n == 0) return 0;
    if (r->bitcount < n) msb_fwd_refill(r);
    uint32_t v = (uint32_t)(r->bits >> (64 - n));
    r->bits <<= n;
    r->bitcount -= n;
    return v;
}

static inline int msb_fwd_read_unary(MsbFwd *r) {
    int total = 0;
    for (;;) {
        if (r->bitcount < 24) msb_fwd_refill(r);
        if (r->bits != 0) {
            int z = __builtin_clzll(r->bits);
            if (z + 1 > r->bitcount) return -1;
            r->bits <<= (z + 1);
            r->bitcount -= (z + 1);
            return total + z;
        }
        if (r->bitcount == 0) return -1;
        total += r->bitcount;
        r->bitcount = 0;
        if (r->p >= r->end) return -1;
    }
}

/* Convert MsbFwd to exact (byte_ptr, bit_offset_in_byte 0..7) */
static inline void msb_fwd_get_pos(const MsbFwd *r, const uint8_t **out_p, int *out_bit) {
    int unread_bytes = r->bitcount >> 3;
    int rem_bits = r->bitcount & 7;
    if (rem_bits == 0) {
        *out_p = r->p - unread_bytes;
        *out_bit = 0;
    } else {
        *out_p = r->p - unread_bytes - 1;
        *out_bit = 8 - rem_bits;
    }
}

static inline void msb_fwd_set_pos(MsbFwd *r, const uint8_t *p, const uint8_t *end, int bit_off) {
    r->p = p;
    r->end = end;
    r->bits = 0;
    r->bitcount = 0;
    msb_fwd_refill(r);
    if (bit_off > 0) {
        r->bits <<= bit_off;
        r->bitcount -= bit_off;
    }
}

/* Returns byte-aligned pointer right after all consumed bits (ceil). */
static inline const uint8_t *msb_fwd_byte_end(const MsbFwd *r) {
    const uint8_t *p;
    int b;
    msb_fwd_get_pos(r, &p, &b);
    return p + (b != 0 ? 1 : 0);
}

typedef struct {
    const uint8_t *p;
    const uint8_t *beg;
    uint64_t bits;
    int bitcount;
} MsbBwd;

static inline void msb_bwd_init(MsbBwd *r, const uint8_t *beg, const uint8_t *end) {
    r->p = end;
    r->beg = beg;
    r->bits = 0;
    r->bitcount = 0;
}

static inline void msb_bwd_refill(MsbBwd *r) {
    if (r->bitcount < 57) {
        if (SIL_LIKELY(r->p - r->beg >= 8)) {
            uint64_t w = load_u64(r->p - 8);
            r->bits |= (w >> r->bitcount);
            int adv = (63 - r->bitcount) >> 3;
            r->p -= adv;
            r->bitcount += adv * 8;
        } else {
            while (r->bitcount <= 56 && r->p > r->beg) {
                r->bits |= (uint64_t)(*--r->p) << (56 - r->bitcount);
                r->bitcount += 8;
            }
        }
    }
}

static inline uint32_t msb_bwd_read(MsbBwd *r, int n) {
    if (n == 0) return 0;
    if (r->bitcount < n) msb_bwd_refill(r);
    uint32_t v = (uint32_t)(r->bits >> (64 - n));
    r->bits <<= n;
    r->bitcount -= n;
    return v;
}

static inline void msb_bwd_get_pos(const MsbBwd *r, const uint8_t **out_p, int *out_bit) {
    int unread_bytes = r->bitcount >> 3;
    int rem_bits = r->bitcount & 7;
    if (rem_bits == 0) {
        *out_p = r->p + unread_bytes;
        *out_bit = 0;
    } else {
        *out_p = r->p + unread_bytes + 1;
        *out_bit = 8 - rem_bits;
    }
}

/* =========================================================================
 * Shared symbol-range & unary-vector helpers (used by Huffman New & tANS)
 * ========================================================================= */
static int read_unary_array(uint8_t *out, int count, const uint8_t **pp,
                            const uint8_t *end, int *bit_off_io) {
    const uint8_t *p = *pp;
    int bit_off = *bit_off_io;
    if (count <= 0) return 0;
    if (p >= end) return -1;

    int out_i = 0;
    /* Fast 64-bit word scan while >= 8 bytes remain */
    if (end - p >= 8) {
        uint64_t w = __builtin_bswap64(load_u64(p)) << bit_off;
        int valid = 64 - bit_off;
        p += 8;
        int z = 0;
        while (out_i < count) {
            if (w != 0) {
                int lz = __builtin_clzll(w);
                if (lz < valid) {
                    int val = z + lz;
                    if (SIL_UNLIKELY(val > 255)) return -1;
                    out[out_i++] = (uint8_t)val;
                    int adv = lz + 1;
                    w = (adv < 64) ? (w << adv) : 0ULL;
                    valid -= adv;
                    z = 0;
                    continue;
                }
            }
            z += valid;
            if (SIL_UNLIKELY(z > 255)) return -1;
            if (end - p >= 8) {
                w = __builtin_bswap64(load_u64(p));
                p += 8;
                valid = 64;
            } else {
                /* Hand off remaining bytes to exact byte tail */
                valid = 0;
                break;
            }
        }
        if (out_i == count) {
            int unread_bytes = valid >> 3;
            int rem_bits = valid & 7;
            if (rem_bits == 0) {
                *pp = p - unread_bytes;
                *bit_off_io = 0;
            } else {
                *pp = p - unread_bytes - 1;
                *bit_off_io = 8 - rem_bits;
            }
            return count;
        }
        /* Continue byte-by-byte from p with accumulated z */
        if (p >= end) return -1;
        int cur_byte = *p++;
        while (out_i < count) {
            while (cur_byte == 0) {
                z += 8;
                if (p >= end || z > 255) return -1;
                cur_byte = *p++;
            }
            int lz = __builtin_clz((uint32_t)cur_byte) - 24;
            int val = z + lz;
            if (val > 255) return -1;
            out[out_i++] = (uint8_t)val;
            cur_byte &= (0x7f >> lz);
            z = -(lz + 1);
        }
        int used_in_byte = -z;
        if (used_in_byte >= 8) { *pp = p; *bit_off_io = 0; }
        else { *pp = p - 1; *bit_off_io = used_in_byte; }
        return count;
    }

    int cur_byte = (*p++) & (0xff >> bit_off);
    int z = -bit_off;

    while (out_i < count) {
        while (cur_byte == 0) {
            z += 8;
            if (p >= end || z > 255) return -1;
            cur_byte = *p++;
        }
        int lz = __builtin_clz((uint32_t)cur_byte) - 24;
        int val = z + lz;
        if (val > 255) return -1;
        out[out_i++] = (uint8_t)val;
        cur_byte &= (0x7f >> lz);
        z = -(lz + 1);
    }

    int used_in_byte = -z;
    if (used_in_byte >= 8) {
        *pp = p;
        *bit_off_io = 0;
    } else {
        *pp = p - 1;
        *bit_off_io = used_in_byte;
    }
    return count;
}

static int read_fixed_low_bits(uint8_t *vals, int count, int k,
                               const uint8_t **pp, const uint8_t *end, int *bit_off_io) {
    if (k < 0 || k > 3) return -1;
    if (k == 0 || count == 0) return count;
    MsbFwd br;
    msb_fwd_set_pos(&br, *pp, end, *bit_off_io);
    int64_t total_bits = (int64_t)count * k + *bit_off_io;
    if ((total_bits + 7) >> 3 > (end - *pp)) return -1;
    for (int i = 0; i < count; i++) {
        uint32_t lo = msb_fwd_read(&br, k);
        vals[i] = (uint8_t)((vals[i] << k) | lo);
    }
    msb_fwd_get_pos(&br, pp, bit_off_io);
    return count;
}

typedef struct {
    uint16_t start;
    uint16_t len;
} SymRange;

static int unpack_sym_ranges(SymRange *ranges, int num_syms, int num_gaps,
                             const uint8_t *gap_exp, MsbFwd *br) {
    int idx = 0;
    uint32_t sym = 0;
    if (num_gaps & 1) {
        uint32_t q = gap_exp[idx++];
        if (q > 7) return -1;
        uint32_t bits = msb_fwd_read(br, (int)q + 1);
        sym = ((1U << (q + 1)) - 1U) + bits;
    }

    int num_pairs = num_gaps >> 1;
    uint32_t sym_sum = 0;
    for (int i = 0; i < num_pairs; i++) {
        uint32_t q_run = gap_exp[idx++];
        uint32_t q_gap = gap_exp[idx++];
        if (q_run > 8 || q_gap > 7) return -1;
        uint32_t run_len = (1U << q_run) + msb_fwd_read(br, (int)q_run);
        uint32_t gap_len = ((1U << (q_gap + 1)) - 1U) + msb_fwd_read(br, (int)q_gap + 1);
        ranges[i].start = (uint16_t)sym;
        ranges[i].len   = (uint16_t)run_len;
        sym_sum += run_len;
        sym += run_len + gap_len;
    }

    if (sym >= 256U || sym_sum >= (uint32_t)num_syms) return -1;
    uint32_t last_len = (uint32_t)num_syms - sym_sum;
    if (sym + last_len > 256U) return -1;
    ranges[num_pairs].start = (uint16_t)sym;
    ranges[num_pairs].len   = (uint16_t)last_len;
    return num_pairs + 1;
}

/* =========================================================================
 * Huffman Decoder (Modes 2 = 3-stream and 4 = 6-stream, max 11-bit codes)
 * ========================================================================= */
#define HUFF_MAX_BITS 11
#define HUFF_LUT_SIZE (1 << HUFF_MAX_BITS)

static pthread_once_t g_tables_once = PTHREAD_ONCE_INIT;

/* Offset decoding tables (initialized once from closed-form formulas) */
static int32_t g_offs_std_base[256];
static uint8_t g_offs_std_nbits[256];
static int32_t g_offs_mod_base[256];

static void init_static_tables(void) {
    for (int b = 0; b < 256; b++) {
        int nb = b >> 3;
        g_offs_mod_base[b] = -((int32_t)((((uint32_t)(b & 7) + 8U) << nb) - 8U));
        if (b < 0xf0) {
            int hi = b >> 4;
            int lo = b & 15;
            g_offs_std_nbits[b] = (uint8_t)(hi + 4);
            g_offs_std_base[b] = -((int32_t)((1U << (hi + 8)) - 256U) + 8 + lo);
        } else if (b <= 0xfd) {
            int k = b - 0xf0;
            g_offs_std_nbits[b] = (uint8_t)(k + 16);
            g_offs_std_base[b] = -(int32_t)(0x7fff00U + (((1U << k) - 1U) << 16));
        } else {
            g_offs_std_nbits[b] = 0;
            g_offs_std_base[b] = -0x40000000;
        }
    }
}

static int huff_read_lengths_new(MsbFwd *br, uint8_t *syms_by_len, uint32_t len_offs[12]) {
    uint32_t rice_k = msb_fwd_read(br, 2);
    uint32_t n_m1   = msb_fwd_read(br, 8);
    int num_syms = (int)n_m1 + 1;
    if (num_syms < 2) return -1;

    uint32_t num_gaps = 0;
    if (num_syms < 256) {
        int lim = (num_syms < (257 - num_syms)) ? num_syms : (257 - num_syms);
        uint32_t range = (uint32_t)(lim * 2);
        int bits = bsr32(range - 1U) + 1;
        uint32_t cutoff = (1U << bits) - range;
        msb_fwd_refill(br);
        uint32_t peek = (uint32_t)(br->bits >> (64 - bits));
        uint32_t half = peek >> 1;
        if (half < cutoff) {
            num_gaps = half;
            br->bits <<= (bits - 1);
            br->bitcount -= (bits - 1);
        } else {
            num_gaps = peek - cutoff;
            br->bits <<= bits;
            br->bitcount -= bits;
        }
    }

    const uint8_t *p;
    int bit_off;
    msb_fwd_get_pos(br, &p, &bit_off);

    uint8_t raw[544];
    int total_unary = num_syms + (int)num_gaps;
    if (total_unary > 512) return -1;
    if (read_unary_array(raw, total_unary, &p, br->end, &bit_off) != total_unary) return -1;
    if (read_fixed_low_bits(raw, num_syms, (int)rice_k, &p, br->end, &bit_off) != num_syms) return -1;

    msb_fwd_set_pos(br, p, br->end, bit_off);

    /* Delta-decode symbol code lengths using running average (init = 30 -> avg 7.5) */
    uint8_t lengths[256];
    uint8_t avg_x4 = 30;
    for (int i = 0; i < num_syms; i++) {
        uint8_t q = raw[i];
        int8_t delta = (int8_t)((q >> 1) ^ (uint8_t)(-(int)(q & 1)));
        int len = (int)(avg_x4 >> 2) + (int)delta + 1;
        if (len < 1 || len > HUFF_MAX_BITS) return -1;
        lengths[i] = (uint8_t)len;
        avg_x4 = (uint8_t)(avg_x4 + (uint8_t)delta);
    }

    SymRange ranges[130];
    int nranges = unpack_sym_ranges(ranges, num_syms, (int)num_gaps, raw + num_syms, br);
    if (nranges < 0) return -1;

    int li = 0;
    for (int r = 0; r < nranges; r++) {
        uint32_t s = ranges[r].start;
        uint32_t cnt = ranges[r].len;
        for (uint32_t k = 0; k < cnt; k++) {
            uint8_t len = lengths[li++];
            syms_by_len[len_offs[len]++] = (uint8_t)(s + k);
        }
    }
    return num_syms;
}

static int huff_read_lengths_old(MsbFwd *br, uint8_t *syms_by_len, uint32_t len_offs[12]) {
    uint32_t mode_bit = msb_fwd_read(br, 1);
    if (mode_bit == 0) {
        /* Explicit symbol + bitlen list */
        int n = (int)msb_fwd_read(br, 8);
        if (n == 0) return -1;
        if (n == 1) {
            syms_by_len[0] = (uint8_t)msb_fwd_read(br, 8);
            return 1;
        }
        int len_bits = (int)msb_fwd_read(br, 3);
        if (len_bits > 4) return -1;
        for (int i = 0; i < n; i++) {
            msb_fwd_refill(br);
            uint8_t sym = (uint8_t)msb_fwd_read(br, 8);
            uint32_t l  = msb_fwd_read(br, len_bits) + 1U;
            if (l > HUFF_MAX_BITS) return -1;
            syms_by_len[len_offs[l]++] = sym;
        }
        return n;
    } else {
        /* Bitmask + Rice-coded lengths across 256 symbols */
        int rice_k = (int)msb_fwd_read(br, 2);
        int sym_present = (int)msb_fwd_read(br, 1);
        int num_syms = 0;
        int cur_len = 8;
        int sym = 0;

        if (sym_present == 0) {
            /* Bitmask of 256 symbols (in 8-symbol groups, or 32-bit chunks) */
            /* Rare old-format path; fall back safely if encountered */
            return -1;
        }
        /* Dense 256-symbol old Rice coding */
        int cur = 0;
        uint8_t mask_bytes[32];
        for (int g = 0; g < 32; g++) {
            msb_fwd_refill(br);
            mask_bytes[g] = (uint8_t)msb_fwd_read(br, 8);
        }
        for (int g = 0; g < 32; g++) {
            uint8_t m = mask_bytes[g];
            for (int b = 0; b < 8; b++) {
                if (m & (1U << b)) {
                    int z = msb_fwd_read_unary(br);
                    if (z < 0 || z > 20) return -1;
                    uint32_t lo = msb_fwd_read(br, rice_k);
                    uint32_t raw = ((uint32_t)z << rice_k) | lo;
                    int delta = (int)((raw >> 1) ^ (uint32_t)(-(int)(raw & 1)));
                    cur_len += delta;
                    if (cur_len < 1 || cur_len > HUFF_MAX_BITS) return -1;
                    syms_by_len[len_offs[cur_len]++] = (uint8_t)(sym + b);
                    num_syms++;
                }
            }
            sym += 8;
        }
        (void)cur;
        return num_syms;
    }
}

/* Packed 16-bit LUT entry: low byte = code length (1..11), high byte = symbol.
 * MSB-first table: contiguous fills (NEON-accelerated) + RBIT/LSR decoding on ARM64! */
static int huff_build_msb_lut(uint16_t *lut, const uint32_t start_offs[12],
                              const uint32_t end_offs[12], const uint8_t *syms_by_len) {
    uint32_t code = 0;
    for (int len = 1; len <= HUFF_MAX_BITS; len++) {
        uint32_t cnt = end_offs[len] - start_offs[len];
        if (cnt == 0) continue;
        uint32_t shift = (uint32_t)(HUFF_MAX_BITS - len);
        uint32_t span  = 1U << shift;
        if (code + (cnt << shift) > HUFF_LUT_SIZE) return 0;
        const uint8_t *sp = syms_by_len + start_offs[len];
        if (span >= 8U) {
            for (uint32_t i = 0; i < cnt; i++) {
                uint16_t entry = (uint16_t)((uint32_t)len | ((uint32_t)sp[i] << 8));
                uint16_t *dst = lut + code;
#if SIL_USE_NEON
                uint16x8_t v = vdupq_n_u16(entry);
                for (uint32_t k = 0; k < span; k += 8U) {
                    vst1q_u16(dst + k, v);
                }
#else
                for (uint32_t k = 0; k < span; k++) dst[k] = entry;
#endif
                code += span;
            }
        } else if (span == 4U) {
            for (uint32_t i = 0; i < cnt; i++) {
                uint64_t e = (uint64_t)((uint32_t)len | ((uint32_t)sp[i] << 8));
                uint64_t q = e | (e << 16) | (e << 32) | (e << 48);
                store_u64(lut + code, q);
                code += 4U;
            }
        } else if (span == 2U) {
            for (uint32_t i = 0; i < cnt; i++) {
                uint32_t e = (uint32_t)len | ((uint32_t)sp[i] << 8);
                store_u32(lut + code, e | (e << 16));
                code += 2U;
            }
        } else {
            for (uint32_t i = 0; i < cnt; i++) {
                lut[code++] = (uint16_t)((uint32_t)len | ((uint32_t)sp[i] << 8));
            }
        }
    }
    return code == HUFF_LUT_SIZE;
}

/* High-speed ARM64 MSB-first (RBIT) 3-stream Huffman decoder:
 * Stateless bit_pos (0..7) + deferred bit-length sum -> zero register spills! */
static __attribute__((noinline)) int huff_decode_3stream(
        const uint8_t * restrict s0, const uint8_t *s0_end,
        const uint8_t * restrict s2, const uint8_t *s1_end,
        uint8_t * restrict dst, size_t dst_len,
        const uint16_t * restrict lut) {
    if (s0 > s0_end || s2 > s1_end) return 0;

    const uint8_t *p0 = s0;
    const uint8_t *p2 = s2;
    const uint8_t *p1 = s1_end;
    uint32_t bp0 = 0, bp1 = 0, bp2 = 0; /* consumed bits in current byte: 0..7 */
    uint8_t * restrict out = dst;
    uint8_t *out_end = dst + dst_len;

    size_t rem_iters = dst_len / 15U;
    while (rem_iters > 0 && p0 + 8 <= s0_end && p1 - p2 >= 16) {
        size_t m0 = (size_t)(s0_end - p0 - 8) / 7U + 1U;
        size_t m1 = (size_t)(p1 - p2 - 16) / 14U + 1U;
        size_t batch = (m0 < m1) ? m0 : m1;
        if (batch > rem_iters) batch = rem_iters;
        rem_iters -= batch;

        do {
            uint64_t b0 = bitrev64(load_u64(p0)) << bp0;
            uint64_t b1 = bitrev64(__builtin_bswap64(load_u64(p1 - 8))) << bp1;
            uint64_t b2 = bitrev64(load_u64(p2)) << bp2;

            uint32_t e0, e1, e2;
            uint32_t u0 = bp0, u1 = bp1, u2 = bp2;

            #define STEP3(OFF) do { \
                e0 = lut[b0 >> 53]; b0 <<= e0; u0 += e0; \
                e1 = lut[b1 >> 53]; b1 <<= e1; u1 += e1; \
                e2 = lut[b2 >> 53]; b2 <<= e2; u2 += e2; \
                out[(OFF) + 0] = (uint8_t)(e0 >> 8); \
                out[(OFF) + 1] = (uint8_t)(e1 >> 8); \
                out[(OFF) + 2] = (uint8_t)(e2 >> 8); \
            } while (0)

            STEP3(0); STEP3(3); STEP3(6); STEP3(9); STEP3(12);
            #undef STEP3

            u0 &= 0xffU; p0 += u0 >> 3; bp0 = u0 & 7U;
            u1 &= 0xffU; p1 -= u1 >> 3; bp1 = u1 & 7U;
            u2 &= 0xffU; p2 += u2 >> 3; bp2 = u2 & 7U;
            out += 15;
        } while (--batch);
    }

    /* Exact safe tail decode */
    uint64_t b0 = 0, b1 = 0, b2 = 0;
    int c0 = 0, c1 = 0, c2 = 0;
    if (bp0) { if (p0 >= s0_end) return 0; b0 = bitrev64((uint64_t)(*p0++)) << bp0; c0 = 8 - (int)bp0; }
    if (bp1) { if (p1 <= s2)     return 0; b1 = bitrev64((uint64_t)(*--p1)) << bp1; c1 = 8 - (int)bp1; }
    if (bp2) { if (p2 >= s1_end) return 0; b2 = bitrev64((uint64_t)(*p2++)) << bp2; c2 = 8 - (int)bp2; }

    while (out < out_end) {
        while (c0 < 16 && p0 < s0_end) { b0 |= bitrev64((uint64_t)(*p0++)) >> c0; c0 += 8; }
        uint16_t e0 = lut[b0 >> 53];
        int l0 = e0 & 0xff;
        if (l0 > c0) return 0;
        b0 <<= l0; c0 -= l0;
        *out++ = (uint8_t)(e0 >> 8);
        if (out >= out_end) break;

        while (c1 < 16 && p1 > s2) { b1 |= bitrev64((uint64_t)(*--p1)) >> c1; c1 += 8; }
        uint16_t e1 = lut[b1 >> 53];
        int l1 = e1 & 0xff;
        if (l1 > c1) return 0;
        b1 <<= l1; c1 -= l1;
        *out++ = (uint8_t)(e1 >> 8);
        if (out >= out_end) break;

        while (c2 < 16 && p2 < s1_end) { b2 |= bitrev64((uint64_t)(*p2++)) >> c2; c2 += 8; }
        uint16_t e2 = lut[b2 >> 53];
        int l2 = e2 & 0xff;
        if (l2 > c2) return 0;
        b2 <<= l2; c2 -= l2;
        *out++ = (uint8_t)(e2 >> 8);
    }

    p0 -= (c0 >> 3); c0 &= 7;
    p1 += (c1 >> 3); c1 &= 7;
    p2 -= (c2 >> 3); c2 &= 7;
    if (p0 != s0_end || p2 != p1) return 0;
    if (c0 && (b0 >> (64 - c0)) != 0) return 0;
    if (c1 && (b1 >> (64 - c1)) != 0) return 0;
    if (c2 && (b2 >> (64 - c2)) != 0) return 0;
    return 1;
}

/* True 6-stream parallel ARM64 MSB-first (RBIT) Huffman decoder:
 * Stateless bit_pos (6 regs) + 6 ptrs + 2 out + 1 lut = 15 live regs across loop!
 * Deferred length sum eliminates 60 ALU ops per 30 bytes and ZERO register spills! */
#if defined(__aarch64__)
typedef struct {
    const uint8_t *p[6];
    uint64_t       b[6];
    uint32_t       c[6];
} SilHuff6State;

extern void sil_huff6_msb_arm64(const uint16_t *lut, uint8_t *oa, uint8_t *ob,
                                SilHuff6State *st, size_t iters);
#endif

/* True 6-stream parallel ARM64 MSB-first (RBIT) Huffman decoder.
 * On aarch64 uses zero-spill assembly hot kernel (sil_huff6_msb_arm64) with
 * branchless overlapped refills (5 syms/stream = 30 B/iter). */
static __attribute__((noinline)) int huff_decode_6stream(
        const uint8_t * restrict ha_s0, const uint8_t *ha_s0_end,
        const uint8_t * restrict ha_s2, const uint8_t *ha_end,
        uint8_t * restrict dst_a, size_t len_a,
        const uint8_t * restrict hb_s0, const uint8_t *hb_s0_end,
        const uint8_t * restrict hb_s2, const uint8_t *hb_end,
        uint8_t * restrict dst_b, size_t len_b,
        const uint16_t * restrict lut) {
    uint8_t * restrict oa = dst_a;
    uint8_t * restrict ob = dst_b;
    uint8_t *oa_end = dst_a + len_a;
    uint8_t *ob_end = dst_b + len_b;

#if defined(__aarch64__)
    SilHuff6State st;
    st.p[0] = ha_s0; st.p[1] = ha_end; st.p[2] = ha_s2;
    st.p[3] = hb_s0; st.p[4] = hb_end; st.p[5] = hb_s2;
    st.b[0] = st.b[1] = st.b[2] = st.b[3] = st.b[4] = st.b[5] = 0;
    st.c[0] = st.c[1] = st.c[2] = st.c[3] = st.c[4] = st.c[5] = 0;

    size_t rem_iters = ((len_a < len_b) ? len_a : len_b) / 15U;
    while (rem_iters > 0 &&
           st.p[0] + 8 <= ha_s0_end && st.p[1] - st.p[2] >= 16 &&
           st.p[3] + 8 <= hb_s0_end && st.p[4] - st.p[5] >= 16) {
        size_t ma0 = (size_t)(ha_s0_end - st.p[0] - 8) / 7U + 1U;
        size_t ma1 = (size_t)(st.p[1] - st.p[2] - 16) / 14U + 1U;
        size_t mb0 = (size_t)(hb_s0_end - st.p[3] - 8) / 7U + 1U;
        size_t mb1 = (size_t)(st.p[4] - st.p[5] - 16) / 14U + 1U;
        size_t batch = (ma0 < ma1) ? ma0 : ma1;
        if (mb0 < batch) batch = mb0;
        if (mb1 < batch) batch = mb1;
        if (batch > rem_iters) batch = rem_iters;
        rem_iters -= batch;

        sil_huff6_msb_arm64(lut, oa, ob, &st, batch);
        oa += batch * 15U;
        ob += batch * 15U;
    }

    #define FINISH_HALF_STATE(P0, S0E, P2, S2B, P1, S1E, B0, C0, B1, C1, B2, C2, OUT, OUTE) do { \
        const uint8_t *_p0 = (P0), *_p1 = (P1), *_p2 = (P2); \
        uint64_t _b0 = (B0), _b1 = (B1), _b2 = (B2); \
        int _c0 = (int)(C0), _c1 = (int)(C1), _c2 = (int)(C2); \
        _p0 -= (_c0 >> 3); _c0 &= 7; _b0 &= _c0 ? (~0ULL << (64 - _c0)) : 0ULL; \
        _p1 += (_c1 >> 3); _c1 &= 7; _b1 &= _c1 ? (~0ULL << (64 - _c1)) : 0ULL; \
        _p2 -= (_c2 >> 3); _c2 &= 7; _b2 &= _c2 ? (~0ULL << (64 - _c2)) : 0ULL; \
        while ((OUT) < (OUTE)) { \
            while (_c0 < 16 && _p0 < (S0E)) { _b0 |= bitrev64((uint64_t)(*_p0++)) >> _c0; _c0 += 8; } \
            uint16_t e0 = lut[_b0 >> 53]; int l0 = e0 & 0xff; if (l0 > _c0) return 0; \
            _b0 <<= l0; _c0 -= l0; *(OUT)++ = (uint8_t)(e0 >> 8); if ((OUT) >= (OUTE)) break; \
            while (_c1 < 16 && _p1 > (S2B)) { _b1 |= bitrev64((uint64_t)(*--_p1)) >> _c1; _c1 += 8; } \
            uint16_t e1 = lut[_b1 >> 53]; int l1 = e1 & 0xff; if (l1 > _c1) return 0; \
            _b1 <<= l1; _c1 -= l1; *(OUT)++ = (uint8_t)(e1 >> 8); if ((OUT) >= (OUTE)) break; \
            while (_c2 < 16 && _p2 < (S1E)) { _b2 |= bitrev64((uint64_t)(*_p2++)) >> _c2; _c2 += 8; } \
            uint16_t e2 = lut[_b2 >> 53]; int l2 = e2 & 0xff; if (l2 > _c2) return 0; \
            _b2 <<= l2; _c2 -= l2; *(OUT)++ = (uint8_t)(e2 >> 8); \
        } \
        _p0 -= (_c0 >> 3); _c0 &= 7; \
        _p1 += (_c1 >> 3); _c1 &= 7; \
        _p2 -= (_c2 >> 3); _c2 &= 7; \
        if (_p0 != (S0E) || _p2 != _p1) return 0; \
        if (_c0 && (_b0 >> (64 - _c0)) != 0) return 0; \
        if (_c1 && (_b1 >> (64 - _c1)) != 0) return 0; \
        if (_c2 && (_b2 >> (64 - _c2)) != 0) return 0; \
    } while (0)

    FINISH_HALF_STATE(st.p[0], ha_s0_end, st.p[2], ha_s2, st.p[1], ha_end,
                      st.b[0], st.c[0], st.b[1], st.c[1], st.b[2], st.c[2], oa, oa_end);
    FINISH_HALF_STATE(st.p[3], hb_s0_end, st.p[5], hb_s2, st.p[4], hb_end,
                      st.b[3], st.c[3], st.b[4], st.c[4], st.b[5], st.c[5], ob, ob_end);
    #undef FINISH_HALF_STATE
    return 1;
#else
    return huff_decode_3stream(ha_s0, ha_s0_end, ha_s2, ha_end, dst_a, len_a, lut) &&
           huff_decode_3stream(hb_s0, hb_s0_end, hb_s2, hb_end, dst_b, len_b, lut);
#endif
}

static int64_t decode_huff(const uint8_t *src, size_t src_len,
                           uint8_t *dst, size_t dst_len, int is_6stream) {
    if (src_len == 0 || dst_len == 0) return -1;
    const uint8_t *src_end = src + src_len;
    MsbFwd br;
    msb_fwd_init(&br, src, src_end);
    msb_fwd_refill(&br);

    uint32_t start_offs[12] = {0, 0, 2, 6, 14, 30, 62, 126, 254, 510, 766, 1022};
    uint32_t end_offs[12]   = {0, 0, 2, 6, 14, 30, 62, 126, 254, 510, 766, 1022};
    uint8_t syms_by_len[1280];

    uint32_t fmt_bit = msb_fwd_read(&br, 1);
    int num_syms;
    if (fmt_bit == 0) {
        num_syms = huff_read_lengths_old(&br, syms_by_len, end_offs);
    } else {
        if (msb_fwd_read(&br, 1) != 0) return -1; /* reserved */
        num_syms = huff_read_lengths_new(&br, syms_by_len, end_offs);
    }
    if (num_syms < 1) return -1;

    const uint8_t *p = msb_fwd_byte_end(&br);
    if (p > src_end) return -1;

    if (num_syms == 1) {
        memset(dst, syms_by_len[0], dst_len);
        return (int64_t)(p - src) == (int64_t)src_len ? (int64_t)src_len : -1;
    }

    uint16_t lut[HUFF_LUT_SIZE];
    if (!huff_build_msb_lut(lut, start_offs, end_offs, syms_by_len)) return -1;

    if (!is_6stream) {
        if (src_end - p < 3) return -1;
        uint32_t s0_len = load_u16(p);
        p += 2;
        if ((size_t)(src_end - p) < (size_t)s0_len + 2U) return -1;
        const uint8_t *s0 = p;
        const uint8_t *s2 = p + s0_len;
        if (!huff_decode_3stream(s0, s2, s2, src_end, dst, dst_len, lut)) return -1;
        return (int64_t)src_len;
    } else {
        if (src_end - p < 6) return -1;
        uint32_t half0_len = load_le24(p);
        p += 3;
        if ((size_t)(src_end - p) < (size_t)half0_len + 3U) return -1;
        const uint8_t *ha_end = p + half0_len;
        if (ha_end - p < 3) return -1;
        uint32_t a_s0_len = load_u16(p);
        const uint8_t *ha_s0 = p + 2;
        if ((size_t)(ha_end - ha_s0) < (size_t)a_s0_len + 2U) return -1;
        const uint8_t *ha_s2 = ha_s0 + a_s0_len;

        const uint8_t *hb_p = ha_end;
        if (src_end - hb_p < 3) return -1;
        uint32_t b_s0_len = load_u16(hb_p);
        const uint8_t *hb_s0 = hb_p + 2;
        if ((size_t)(src_end - hb_s0) < (size_t)b_s0_len + 2U) return -1;
        const uint8_t *hb_s2 = hb_s0 + b_s0_len;

        size_t len_a = (dst_len + 1U) >> 1;
        size_t len_b = dst_len - len_a;
        if (!huff_decode_6stream(ha_s0, ha_s2, ha_s2, ha_end, dst, len_a,
                                 hb_s0, hb_s2, hb_s2, src_end, dst + len_a, len_b,
                                 lut)) {
            return -1;
        }
        return (int64_t)src_len;
    }
}

/* =========================================================================
 * tANS Decoder (Mode 1, L in 256..2048, 5 interleaved states)
 * ========================================================================= */
typedef struct {
    uint16_t mask;
    uint16_t next;
    uint8_t  nbits;
    uint8_t  sym;
} TansEntry;

typedef struct {
    uint32_t n_singles;
    uint32_t n_packed;
    uint8_t  singles[256];
    uint32_t packed[256]; /* (sym << 16) | freq */
} TansCounts;

static int tans_unpack_counts(MsbFwd *br, int L_bits, TansCounts *tc) {
    uint32_t L = 1U << L_bits;
    tc->n_singles = 0;
    tc->n_packed = 0;
    msb_fwd_refill(br);
    uint32_t is_dense = msb_fwd_read(br, 1);

    if (is_dense) {
        uint32_t rice_k = msb_fwd_read(br, 3);
        uint32_t rice_base = 1U << rice_k;
        int num_syms = (int)msb_fwd_read(br, 8) + 1;
        if (num_syms < 2) return 0;

        uint32_t num_gaps = 0;
        if (num_syms < 256) {
            int lim = (num_syms < (257 - num_syms)) ? num_syms : (257 - num_syms);
            uint32_t range = (uint32_t)(lim * 2);
            int bits = bsr32(range - 1U) + 1;
            uint32_t cutoff = (1U << bits) - range;
            msb_fwd_refill(br);
            uint32_t peek = (uint32_t)(br->bits >> (64 - bits));
            uint32_t half = peek >> 1;
            if (half < cutoff) {
                num_gaps = half;
                br->bits <<= (bits - 1);
                br->bitcount -= (bits - 1);
            } else {
                num_gaps = peek - cutoff;
                br->bits <<= bits;
                br->bitcount -= bits;
            }
        }

        const uint8_t *p;
        int bit_off;
        msb_fwd_get_pos(br, &p, &bit_off);
        uint8_t q[544];
        int total_u = num_syms + (int)num_gaps;
        if (total_u > 512) return 0;
        if (read_unary_array(q, total_u, &p, br->end, &bit_off) != total_u) return 0;
        msb_fwd_set_pos(br, p, br->end, bit_off);

        SymRange ranges[130];
        int nranges = unpack_sym_ranges(ranges, num_syms, (int)num_gaps, q + num_syms, br);
        if (nranges < 0) return 0;

        uint32_t sum = 0;
        int32_t avg_x4 = 6;
        int qi = 0;
        for (int r = 0; r < nranges; r++) {
            uint32_t s = ranges[r].start;
            uint32_t cnt = ranges[r].len;
            for (uint32_t k = 0; k < cnt; k++) {
                uint32_t nextra = (uint32_t)q[qi++] + rice_k;
                if (nextra > 15U) return 0;
                msb_fwd_refill(br);
                uint32_t bits = msb_fwd_read(br, (int)nextra);
                uint32_t raw = (1U << nextra) - rice_base + bits;
                uint32_t pred = (uint32_t)(avg_x4 >> 2);
                uint32_t v;
                if (raw <= pred * 2U) {
                    v = ((raw >> 1) ^ (uint32_t)(-(int)(raw & 1U))) + pred;
                } else {
                    v = raw;
                }
                uint32_t clamped = (v < pred * 2U) ? v : (pred * 2U);
                avg_x4 += (int32_t)clamped - (int32_t)pred;
                uint32_t freq = v + 1U;
                sum += freq;
                uint32_t sym = s + k;
                if (freq == 1U) {
                    tc->singles[tc->n_singles++] = (uint8_t)sym;
                } else {
                    tc->packed[tc->n_packed++] = (sym << 16) | freq;
                }
            }
        }
        return sum == L;
    } else {
        /* Sparse tANS counts (1..8 symbols, sorted by ascending frequency) */
        uint32_t n = msb_fwd_read(br, 3) + 1U;
        int db_bits = bsr32((uint32_t)L_bits) + 1;
        uint32_t max_delta_bits = msb_fwd_read(br, db_bits);
        if (max_delta_bits == 0 || max_delta_bits > (uint32_t)L_bits) return 0;

        uint8_t seen[256];
        memset(seen, 0, sizeof(seen));
        uint32_t cur = 0, sum = 0;
        for (uint32_t i = 0; i < n; i++) {
            msb_fwd_refill(br);
            uint32_t sym = msb_fwd_read(br, 8);
            if (seen[sym]) return 0;
            seen[sym] = 1;
            uint32_t delta = msb_fwd_read(br, (int)max_delta_bits);
            cur += delta;
            if (cur == 0) return 0;
            sum += cur;
            if (sum >= L) return 0;
            if (cur == 1U) {
                tc->singles[tc->n_singles++] = (uint8_t)sym;
            } else {
                tc->packed[tc->n_packed++] = (sym << 16) | cur;
            }
        }
        /* Final symbol takes remaining frequency L - sum */
        msb_fwd_refill(br);
        uint32_t last_sym = msb_fwd_read(br, 8);
        if (seen[last_sym]) return 0;
        uint32_t rem = L - sum;
        if (rem == 1U) {
            tc->singles[tc->n_singles++] = (uint8_t)last_sym;
        } else {
            tc->packed[tc->n_packed++] = (last_sym << 16) | rem;
        }
        /* Sort singles[] and packed[] ascending by symbol */
        for (uint32_t i = 1; i < tc->n_singles; i++) {
            uint8_t key = tc->singles[i];
            int j = (int)i - 1;
            while (j >= 0 && tc->singles[j] > key) {
                tc->singles[j + 1] = tc->singles[j];
                j--;
            }
            tc->singles[j + 1] = key;
        }
        for (uint32_t i = 1; i < tc->n_packed; i++) {
            uint32_t key = tc->packed[i];
            int j = (int)i - 1;
            while (j >= 0 && tc->packed[j] > key) {
                tc->packed[j + 1] = tc->packed[j];
                j--;
            }
            tc->packed[j + 1] = key;
        }
        return 1;
    }
}

static void tans_build_table(TansEntry *tbl, int L_bits, const TansCounts *tc) {
    uint32_t L = 1U << L_bits;
    uint32_t n_packed_slots = L - tc->n_singles;

    /* 4 stripes partition [0 .. n_packed_slots) */
    uint32_t q = n_packed_slots >> 2;
    uint32_t rem = n_packed_slots & 3U;
    TansEntry *stripe[4];
    stripe[0] = tbl;
    stripe[1] = stripe[0] + q + (rem > 0 ? 1U : 0U);
    stripe[2] = stripe[1] + q + (rem > 1 ? 1U : 0U);
    stripe[3] = stripe[2] + q + (rem > 2 ? 1U : 0U);

    /* Singles occupy [n_packed_slots .. L) */
    uint16_t full_mask = (uint16_t)(L - 1U);
    for (uint32_t i = 0; i < tc->n_singles; i++) {
        TansEntry *e = &tbl[n_packed_slots + i];
        e->mask  = full_mask;
        e->next  = 0;
        e->nbits = (uint8_t)L_bits;
        e->sym   = tc->singles[i];
    }

    /* Packed symbols spread across the 4 stripes */
    uint32_t pos = 0;
    for (uint32_t i = 0; i < tc->n_packed; i++) {
        uint32_t freq = tc->packed[i] & 0xffffU;
        uint8_t  sym  = (uint8_t)(tc->packed[i] >> 16);
        if (freq <= 4U) {
            uint32_t bitmask = ((1U << freq) - 1U) << (pos & 3U);
            bitmask = (bitmask | (bitmask >> 4)) & 0xfU;
            uint32_t x = freq;
            while (bitmask) {
                int s = __builtin_ctz(bitmask);
                bitmask &= bitmask - 1U;
                int nb = L_bits - bsr32(x);
                TansEntry *e = stripe[s]++;
                e->mask  = (uint16_t)((1U << nb) - 1U);
                e->next  = (uint16_t)((x << nb) & (L - 1U));
                e->nbits = (uint8_t)nb;
                e->sym   = sym;
                x++;
            }
        } else {
            int hb = bsr32(freq);
            int nb_hi = L_bits - hb;
            uint32_t split = (1U << (hb + 1)) - freq; /* count with nb_hi bits */
            uint32_t x = freq;
            for (int s = 0; s < 4; s++) {
                uint32_t cnt = (((pos - (uint32_t)s - 1U) & 3U) + freq) >> 2;
                for (uint32_t k = 0; k < cnt; k++) {
                    int nb = (x < freq + split) ? nb_hi : (nb_hi - 1);
                    TansEntry *e = stripe[s]++;
                    e->mask  = (uint16_t)((1U << nb) - 1U);
                    e->next  = (uint16_t)((x << nb) & (L - 1U));
                    e->nbits = (uint8_t)nb;
                    e->sym   = sym;
                    x++;
                }
            }
        }
        pos += freq;
    }
}

static int64_t decode_tans(const uint8_t *src, size_t src_len,
                           uint8_t *dst, size_t dst_len) {
    if (src_len < 2 || dst_len == 0) return -1;
    const uint8_t *src_end = src + src_len;
    MsbFwd br;
    msb_fwd_init(&br, src, src_end);
    msb_fwd_refill(&br);

    if (msb_fwd_read(&br, 1) != 0) return -1; /* top bit must be 0 */
    int L_bits = (int)msb_fwd_read(&br, 2) + 8; /* 8..11 */
    uint32_t L = 1U << L_bits;

    TansCounts tc;
    if (!tans_unpack_counts(&br, L_bits, &tc)) return -1;

    const uint8_t *comp = msb_fwd_byte_end(&br);
    if (comp >= src_end) return -1;

    /* Pad tiny streams (< 8 bytes) into a local zero-padded buffer */
    uint8_t pad_buf[24];
    const uint8_t *in0 = comp;
    const uint8_t *in1 = src_end;
    if (in1 - in0 < 8) {
        size_t rem = (size_t)(in1 - in0);
        memset(pad_buf, 0, sizeof(pad_buf));
        memcpy(pad_buf + 8, in0, rem);
        in0 = pad_buf + 8;
        in1 = pad_buf + 8 + rem;
    }

    TansEntry tbl[2048];
    tans_build_table(tbl, L_bits, &tc);

    uint32_t mask = L - 1U;
    uint64_t w0 = load_u64(in0);
    uint64_t w1 = __builtin_bswap64(load_u64(in1 - 8));

    uint32_t st0 = (uint32_t)(w0 & mask); w0 >>= L_bits;
    uint32_t st2 = (uint32_t)(w0 & mask); w0 >>= L_bits;
    uint32_t st4 = (uint32_t)(w0 & mask); w0 >>= L_bits;
    uint32_t st1 = (uint32_t)(w1 & mask); w1 >>= L_bits;
    uint32_t st3 = (uint32_t)(w1 & mask); w1 >>= L_bits;

    int c0 = 64 - 3 * L_bits;
    int c1 = 64 - 2 * L_bits;
    const uint8_t *p0 = in0 + 8;
    const uint8_t *p1 = in1 - 8;

    /* Rewind unread whole bytes so p0/p1 track exact consumed position */
    p0 -= (c0 >> 3); c0 &= 7; w0 &= (1ULL << c0) - 1ULL;
    p1 += (c1 >> 3); c1 &= 7; w1 &= (1ULL << c1) - 1ULL;

    if (p0 > p1) return -1;

    /* Reserve last 5 output bytes for final state flush (no bits read!) */
    uint8_t *out = dst;
    uint8_t *out_end = dst + dst_len;
    uint8_t *out_loop_end = (dst_len > 5) ? (out_end - 5) : dst;

    #define TANS_STEP(ST, BITS, CNT) do { \
        const TansEntry *e = &tbl[(ST)]; \
        *out++ = e->sym; \
        (ST) = ((uint32_t)(BITS) & e->mask) + e->next; \
        (BITS) >>= e->nbits; \
        (CNT) -= e->nbits; \
    } while (0)

    /* Fast 10-byte/iter loop when streams have >= 16 bytes margin */
    if (out_loop_end >= out + 10) {
        uint8_t *fast_end = out_loop_end - 10;
        while (out <= fast_end && p1 - p0 >= 16) {
            /* 5 symbols from forward stream (max 5*11 = 55 bits <= 56 bits!) */
            w0 |= load_u64(p0) << c0; p0 += (63 - c0) >> 3; c0 |= 56;
            TANS_STEP(st0, w0, c0);
            TANS_STEP(st1, w0, c0);
            TANS_STEP(st2, w0, c0);
            TANS_STEP(st3, w0, c0);
            TANS_STEP(st4, w0, c0);

            /* 5 symbols from backward stream */
            w1 |= __builtin_bswap64(load_u64(p1 - 8)) << c1; p1 -= (63 - c1) >> 3; c1 |= 56;
            TANS_STEP(st0, w1, c1);
            TANS_STEP(st1, w1, c1);
            TANS_STEP(st2, w1, c1);
            TANS_STEP(st3, w1, c1);
            TANS_STEP(st4, w1, c1);
        }
    }

    /* Rewind whole bytes for exact safe tail */
    p0 -= (c0 >> 3); c0 &= 7; w0 &= (1ULL << c0) - 1ULL;
    p1 += (c1 >> 3); c1 &= 7; w1 &= (1ULL << c1) - 1ULL;

    while (out < out_loop_end) {
        /* 5 from forward */
        uint32_t *sts[5] = { &st0, &st1, &st2, &st3, &st4 };
        for (int k = 0; k < 5 && out < out_loop_end; k++) {
            while (c0 < 16 && p0 < in1) { w0 |= (uint64_t)(*p0++) << c0; c0 += 8; }
            const TansEntry *e = &tbl[*sts[k]];
            if (e->nbits > c0) return -1;
            *out++ = e->sym;
            *sts[k] = ((uint32_t)w0 & e->mask) + e->next;
            w0 >>= e->nbits; c0 -= e->nbits;
        }
        if (out >= out_loop_end) break;
        /* 5 from backward */
        for (int k = 0; k < 5 && out < out_loop_end; k++) {
            while (c1 < 16 && p1 > in0) { w1 |= (uint64_t)(*--p1) << c1; c1 += 8; }
            const TansEntry *e = &tbl[*sts[k]];
            if (e->nbits > c1) return -1;
            *out++ = e->sym;
            *sts[k] = ((uint32_t)w1 & e->mask) + e->next;
            w1 >>= e->nbits; c1 -= e->nbits;
        }
    }
    #undef TANS_STEP

    /* Flush final 5 states directly as literal output bytes (must all be <= 255) */
    if (dst_len < 5) return -1;
    if ((st0 | st1 | st2 | st3 | st4) > 0xffU) return -1;
    out[0] = (uint8_t)st0;
    out[1] = (uint8_t)st1;
    out[2] = (uint8_t)st2;
    out[3] = (uint8_t)st3;
    out[4] = (uint8_t)st4;
    out += 5;

    p0 -= (c0 >> 3); c0 &= 7;
    p1 += (c1 >> 3); c1 &= 7;
    if (p0 != p1) return -1;
    return (int64_t)src_len;
}

/* Forward declaration for recursive DecodeBytes (used by RLE and MultiArray) */
static int64_t decode_bytes(const uint8_t **out_ptr, const uint8_t *src, const uint8_t *src_end,
                            size_t *out_len, size_t max_out, int force_copy,
                            uint8_t *scratch, uint8_t *scratch_end);

/* =========================================================================
 * RLE Decoder (Mode 3)
 * ========================================================================= */
static int64_t decode_rle(const uint8_t *src, size_t src_len,
                          uint8_t *dst, size_t dst_len,
                          uint8_t *scratch, uint8_t *scratch_end) {
    if (src_len == 0 || dst_len == 0) return -1;
    if (src_len == 1) {
        memset(dst, src[0], dst_len);
        return 1;
    }

    const uint8_t *lit, *cmd_end;
    if (src[0] == 0) {
        lit = src + 1;
        cmd_end = src + src_len;
    } else {
        const uint8_t *dec_ptr = scratch;
        size_t dec_len = 0;
        int64_t consumed = decode_bytes(&dec_ptr, src, src + src_len, &dec_len,
                                        (size_t)(scratch_end - scratch), 1,
                                        scratch, scratch_end);
        if (consumed <= 0 || (size_t)consumed > src_len) return -1;
        size_t tail_len = src_len - (size_t)consumed;
        if (dec_len + tail_len > (size_t)(scratch_end - scratch)) return -1;
        memcpy(scratch + dec_len, src + consumed, tail_len);
        lit = scratch;
        cmd_end = scratch + dec_len + tail_len;
    }

    uint8_t *out = dst;
    uint8_t *out_end = dst + dst_len;
    uint8_t *out_safe = (dst_len > 32U) ? (out_end - 32U) : out;
    uint8_t rle_val = 0;
    const uint8_t *cmd = cmd_end;

    while (out < out_end) {
        if (SIL_UNLIKELY(cmd <= lit)) return -1;
        uint8_t c = *--cmd;
        if (SIL_LIKELY(c == 0 || c >= 0x30)) {
            size_t lit_n = (size_t)((~c) & 0xfU);
            size_t rle_n = (size_t)(c >> 4);
            if (SIL_LIKELY(out < out_safe && (size_t)(cmd - lit) >= 16U)) {
#if SIL_USE_NEON
                vst1q_u8(out, vld1q_u8(lit));
                lit += lit_n;
                out += lit_n;
                vst1q_u8(out, vdupq_n_u8(rle_val));
                out += rle_n;
#else
                if (lit_n) { memcpy(out, lit, lit_n); lit += lit_n; out += lit_n; }
                if (rle_n) { memset(out, rle_val, rle_n); out += rle_n; }
#endif
                continue;
            }
            if ((size_t)(cmd - lit) < lit_n || (size_t)(out_end - out) < lit_n + rle_n) return -1;
            if (lit_n) {
                memcpy(out, lit, lit_n);
                lit += lit_n;
                out += lit_n;
            }
            if (rle_n) {
                memset(out, rle_val, rle_n);
                out += rle_n;
            }
        } else if (c >= 0x10) {
            if (cmd <= lit) return -1;
            cmd--;
            uint32_t v = (uint32_t)load_u16(cmd) - 0x1000U;
            size_t lit_n = (size_t)(v & 0x3fU);
            size_t rle_n = (size_t)(v >> 6);
            if ((size_t)(cmd - lit) < lit_n || (size_t)(out_end - out) < lit_n + rle_n) return -1;
            if (lit_n) {
                memcpy(out, lit, lit_n);
                lit += lit_n;
                out += lit_n;
            }
            if (rle_n) {
                memset(out, rle_val, rle_n);
                out += rle_n;
            }
        } else if (c == 1) {
            if (lit >= cmd) return -1;
            rle_val = *lit++;
        } else if (c < 9) {
            if (cmd <= lit) return -1;
            cmd--;
            size_t lit_n = (size_t)((uint32_t)load_u16(cmd) - 0x1ffU) << 6;
            if ((size_t)(cmd - lit) < lit_n || (size_t)(out_end - out) < lit_n) return -1;
            memcpy(out, lit, lit_n);
            lit += lit_n;
            out += lit_n;
        } else { /* 9..15 */
            if (cmd <= lit) return -1;
            cmd--;
            size_t rle_n = (size_t)((uint32_t)load_u16(cmd) - 0x8ffU) << 7;
            if ((size_t)(out_end - out) < rle_n) return -1;
            memset(out, rle_val, rle_n);
            out += rle_n;
        }
    }

    if (lit != cmd) return -1;
    return (int64_t)src_len;
}

/* =========================================================================
 * Multi-Array Decoder (Mode 5)
 * ========================================================================= */
static int64_t decode_multiarray(const uint8_t *src, size_t src_len,
                                 uint8_t *dst, size_t dst_len,
                                 uint8_t *scratch, uint8_t *scratch_end) {
    if (src_len < 6) return -1;
    uint8_t b0 = src[0];
    if ((b0 & 0x80U) != 0) return -1; /* indexed multiarray: rare, safe fallback */
    int count = b0 & 0x7f;
    if (count < 2) return -1;

    const uint8_t *p = src + 1;
    const uint8_t *end = src + src_len;
    uint8_t *out = dst;
    uint8_t *out_end = dst + dst_len;

    for (int i = 0; i < count; i++) {
        const uint8_t *sub_dst = out;
        size_t sub_len = 0;
        int64_t c = decode_bytes(&sub_dst, p, end, &sub_len, (size_t)(out_end - out),
                                 1, scratch, scratch_end);
        if (c < 0) return -1;
        p += c;
        out += sub_len;
    }
    if (out != out_end || p != end) return -1;
    return (int64_t)src_len;
}

/* =========================================================================
 * Unified Entropy Array Dispatcher (Modes 0..5)
 * ========================================================================= */
static int64_t decode_bytes(const uint8_t **out_ptr, const uint8_t *src, const uint8_t *src_end,
                            size_t *out_len, size_t max_out, int force_copy,
                            uint8_t *scratch, uint8_t *scratch_end) {
    if (src + 2 > src_end) return -1;
    uint8_t b0 = src[0];
    int is_short = (b0 >> 7) & 1;
    int mode = (b0 >> 4) & 7;

    if (mode == 0) {
        size_t len;
        const uint8_t *payload;
        if (is_short) {
            len = (((size_t)b0 & 0xfU) << 8) | (size_t)src[1];
            payload = src + 2;
        } else {
            if (src + 3 > src_end) return -1;
            len = (((size_t)b0 & 0xfU) << 16) | ((size_t)src[1] << 8) | (size_t)src[2];
            if (len >= 0x40000U) return -1;
            payload = src + 3;
            if (len == 0 && payload == src_end) {
                *out_ptr = NULL;
                *out_len = 0;
                return 3;
            }
        }
        if (len > max_out || payload + len > src_end) return -1;
        if (force_copy) {
            memmove((void *)*out_ptr, payload, len);
        } else {
            *out_ptr = payload;
        }
        *out_len = len;
        return (int64_t)((payload + len) - src);
    }

    if (mode > 5) return -1;
    size_t comp_len, dec_len;
    const uint8_t *payload;
    if (is_short) {
        if (src + 4 > src_end) return -1;
        uint32_t v = (((uint32_t)b0 & 0xfU) << 16) | ((uint32_t)src[1] << 8) | (uint32_t)src[2];
        comp_len = v & 0x3ffU;
        dec_len  = comp_len + 1U + (v >> 10);
        payload  = src + 3;
    } else {
        if (src + 5 > src_end) return -1;
        dec_len  = ((((size_t)b0 & 0xfU) << 14) | ((size_t)src[1] << 6) | ((size_t)src[2] >> 2)) + 1U;
        comp_len = (((size_t)src[2] & 3U) << 16) | ((size_t)src[3] << 8) | (size_t)src[4];
        payload  = src + 5;
        if (comp_len >= dec_len) return -1;
    }
    if (dec_len > max_out || payload + comp_len > src_end) return -1;

    uint8_t *dst = (uint8_t *)*out_ptr;
    uint8_t *sub_scratch = scratch;
    if (dst == scratch) {
        if ((size_t)(scratch_end - scratch) < dec_len) return -1;
        sub_scratch = scratch + dec_len;
    }

    int64_t r;
    switch (mode) {
        case 1: r = decode_tans(payload, comp_len, dst, dec_len); break;
        case 2: r = decode_huff(payload, comp_len, dst, dec_len, 0); break;
        case 3: r = decode_rle(payload, comp_len, dst, dec_len, sub_scratch, scratch_end); break;
        case 4: r = decode_huff(payload, comp_len, dst, dec_len, 1); break;
        case 5: r = decode_multiarray(payload, comp_len, dst, dec_len, sub_scratch, scratch_end); break;
        default: return -1;
    }
    if (r != (int64_t)comp_len) return -1;
    *out_len = dec_len;
    return (int64_t)((payload + comp_len) - src);
}

/* =========================================================================
 * Phase 1: Unpack Offsets & Excess Lengths from Dual Bitstreams
 * ========================================================================= */
static __attribute__((noinline)) int unpack_offsets_and_lengths(
        const uint8_t * restrict bit_beg, const uint8_t *bit_end,
        const uint8_t * restrict offs_hi, const uint8_t * restrict offs_lo,
        size_t offs_count, uint32_t offs_mod,
        const uint8_t * restrict len_bytes, size_t len_count,
        int32_t * restrict offs_out, uint32_t * restrict len_out,
        int has_excess_prefix, uint32_t excess_bytes) {
    if (bit_beg >= bit_end && !has_excess_prefix) return 0;
    if ((size_t)excess_bytes > (size_t)(bit_end - bit_beg)) return 0;

    const uint8_t *offs_bit_end = bit_end - excess_bytes;
    MsbFwd fwd;
    MsbBwd bwd;
    msb_fwd_init(&fwd, bit_beg, offs_bit_end);
    msb_bwd_init(&bwd, bit_beg, offs_bit_end);
    msb_fwd_refill(&fwd);
    msb_bwd_refill(&bwd);

    uint32_t expected_excess_u32 = 0;
    if (!has_excess_prefix) {
        /* Read Elias-gamma-minus-1 count from backward stream */
        if (bwd.bits < (1ULL << 45)) return 0;
        int z = __builtin_clzll(bwd.bits);
        int total_b = z * 2 + 1;
        if (total_b > bwd.bitcount) return 0;
        expected_excess_u32 = (uint32_t)(bwd.bits >> (64 - total_b)) - 1U;
        bwd.bits <<= total_b;
        bwd.bitcount -= total_b;
    }

    /* Decode offsets alternating forward (even i) and backward (odd i)
     * with a branchless 64-bit fast loop while fwd/bwd have >= 16 bytes margin. */
    if (offs_mod == 0) {
        size_t i = 0;
        const uint8_t *f_p = fwd.p;
        uint64_t f_bits = fwd.bits;
        int f_cnt = fwd.bitcount;
        const uint8_t *b_p = bwd.p;
        uint64_t b_bits = bwd.bits;
        int b_cnt = bwd.bitcount;

        while (i + 3U < offs_count && (b_p - f_p) >= 16) {
            f_bits |= __builtin_bswap64(load_u64(f_p)) >> f_cnt;
            f_p += (63 - f_cnt) >> 3;
            f_cnt |= 56;

            b_bits |= load_u64(b_p - 8) >> b_cnt;
            b_p -= (63 - b_cnt) >> 3;
            b_cnt |= 56;

            uint8_t b0 = offs_hi[i];
            uint8_t b1 = offs_hi[i + 1U];
            uint8_t b2 = offs_hi[i + 2U];
            uint8_t b3 = offs_hi[i + 3U];
            if (SIL_LIKELY((b0 | b1 | b2 | b3) < 0xf0U)) {
                int nb0 = (b0 >> 4) + 4;
                int nb1 = (b1 >> 4) + 4;
                int nb2 = (b2 >> 4) + 4;
                int nb3 = (b3 >> 4) + 4;
                uint32_t v0 = (uint32_t)(f_bits >> (64 - nb0)); f_bits <<= nb0; f_cnt -= nb0;
                uint32_t v1 = (uint32_t)(b_bits >> (64 - nb1)); b_bits <<= nb1; b_cnt -= nb1;
                uint32_t v2 = (uint32_t)(f_bits >> (64 - nb2)); f_bits <<= nb2; f_cnt -= nb2;
                uint32_t v3 = (uint32_t)(b_bits >> (64 - nb3)); b_bits <<= nb3; b_cnt -= nb3;
                offs_out[i]      = g_offs_std_base[b0] - (int32_t)(v0 << 4);
                offs_out[i + 1U] = g_offs_std_base[b1] - (int32_t)(v1 << 4);
                offs_out[i + 2U] = g_offs_std_base[b2] - (int32_t)(v2 << 4);
                offs_out[i + 3U] = g_offs_std_base[b3] - (int32_t)(v3 << 4);
                i += 4U;
            } else {
                if (b0 >= 0xfeU || b1 >= 0xfeU) return 0;
                int nb0 = g_offs_std_nbits[b0];
                int nb1 = g_offs_std_nbits[b1];
                uint32_t v0 = (uint32_t)(f_bits >> (64 - nb0));
                uint32_t v1 = (uint32_t)(b_bits >> (64 - nb1));
                f_bits <<= nb0; f_cnt -= nb0;
                b_bits <<= nb1; b_cnt -= nb1;
                offs_out[i]      = g_offs_std_base[b0] - (int32_t)(b0 >= 0xf0U ? v0 : (v0 << 4));
                offs_out[i + 1U] = g_offs_std_base[b1] - (int32_t)(b1 >= 0xf0U ? v1 : (v1 << 4));
                i += 2U;
            }
        }
        fwd.p = f_p; fwd.bits = f_bits; fwd.bitcount = f_cnt;
        bwd.p = b_p; bwd.bits = b_bits; bwd.bitcount = b_cnt;

        for (; i + 1U < offs_count; i += 2U) {
            uint8_t b0 = offs_hi[i];
            uint8_t b1 = offs_hi[i + 1U];
            if (b0 >= 0xfeU || b1 >= 0xfeU) return 0;
            int nb0 = g_offs_std_nbits[b0];
            int nb1 = g_offs_std_nbits[b1];
            uint32_t v0 = msb_fwd_read(&fwd, nb0);
            uint32_t v1 = msb_bwd_read(&bwd, nb1);
            offs_out[i]      = g_offs_std_base[b0] - (int32_t)(b0 >= 0xf0U ? v0 : (v0 << 4));
            offs_out[i + 1U] = g_offs_std_base[b1] - (int32_t)(b1 >= 0xf0U ? v1 : (v1 << 4));
        }
        if (i < offs_count) {
            uint8_t b0 = offs_hi[i];
            if (b0 >= 0xfeU) return 0;
            int nb0 = g_offs_std_nbits[b0];
            uint32_t v0 = msb_fwd_read(&fwd, nb0);
            offs_out[i] = g_offs_std_base[b0] - (int32_t)(b0 >= 0xf0U ? v0 : (v0 << 4));
        }
    } else {
        size_t i = 0;
        const uint8_t *f_p = fwd.p;
        uint64_t f_bits = fwd.bits;
        int f_cnt = fwd.bitcount;
        const uint8_t *b_p = bwd.p;
        uint64_t b_bits = bwd.bits;
        int b_cnt = bwd.bitcount;

        while (i + 3U < offs_count && (b_p - f_p) >= 16) {
            f_bits |= __builtin_bswap64(load_u64(f_p)) >> f_cnt;
            f_p += (63 - f_cnt) >> 3;
            f_cnt |= 56;

            b_bits |= load_u64(b_p - 8) >> b_cnt;
            b_p -= (63 - b_cnt) >> 3;
            b_cnt |= 56;

            uint8_t b0 = offs_hi[i];
            uint8_t b1 = offs_hi[i + 1U];
            uint8_t b2 = offs_hi[i + 2U];
            uint8_t b3 = offs_hi[i + 3U];
            int nb0 = b0 >> 3;
            int nb1 = b1 >> 3;
            int nb2 = b2 >> 3;
            int nb3 = b3 >> 3;
            if (SIL_UNLIKELY((nb0 | nb1 | nb2 | nb3) > 26)) return 0;
            uint32_t v0 = nb0 ? (uint32_t)(f_bits >> (64 - nb0)) : 0U; f_bits <<= nb0; f_cnt -= nb0;
            uint32_t v1 = nb1 ? (uint32_t)(b_bits >> (64 - nb1)) : 0U; b_bits <<= nb1; b_cnt -= nb1;
            uint32_t v2 = nb2 ? (uint32_t)(f_bits >> (64 - nb2)) : 0U; f_bits <<= nb2; f_cnt -= nb2;
            uint32_t v3 = nb3 ? (uint32_t)(b_bits >> (64 - nb3)) : 0U; b_bits <<= nb3; b_cnt -= nb3;
            offs_out[i]      = g_offs_mod_base[b0] - (int32_t)v0;
            offs_out[i + 1U] = g_offs_mod_base[b1] - (int32_t)v1;
            offs_out[i + 2U] = g_offs_mod_base[b2] - (int32_t)v2;
            offs_out[i + 3U] = g_offs_mod_base[b3] - (int32_t)v3;
            i += 4U;
        }
        fwd.p = f_p; fwd.bits = f_bits; fwd.bitcount = f_cnt;
        bwd.p = b_p; bwd.bits = b_bits; bwd.bitcount = b_cnt;

        for (; i + 1U < offs_count; i += 2U) {
            uint8_t b0 = offs_hi[i];
            uint8_t b1 = offs_hi[i + 1U];
            int nb0 = b0 >> 3;
            int nb1 = b1 >> 3;
            if (nb0 > 26 || nb1 > 26) return 0;
            uint32_t v0 = msb_fwd_read(&fwd, nb0);
            uint32_t v1 = msb_bwd_read(&bwd, nb1);
            offs_out[i]      = g_offs_mod_base[b0] - (int32_t)v0;
            offs_out[i + 1U] = g_offs_mod_base[b1] - (int32_t)v1;
        }
        if (i < offs_count) {
            uint8_t b0 = offs_hi[i];
            int nb0 = b0 >> 3;
            if (nb0 > 26) return 0;
            uint32_t v0 = msb_fwd_read(&fwd, nb0);
            offs_out[i] = g_offs_mod_base[b0] - (int32_t)v0;
        }
        if (offs_mod > 1U) {
            size_t j = 0;
#if SIL_USE_NEON
            int32x4_t vmod = vdupq_n_s32((int32_t)offs_mod);
            for (; j + 4 <= offs_count; j += 4) {
                int32x4_t vo = vld1q_s32(offs_out + j);
                uint32_t lo4 = load_u32(offs_lo + j);
                uint8x8_t v8 = vreinterpret_u8_u32(vdup_n_u32(lo4));
                uint16x8_t v16 = vmovl_u8(v8);
                int32x4_t vlo = vreinterpretq_s32_u32(vmovl_u16(vget_low_u16(v16)));
                vst1q_s32(offs_out + j, vsubq_s32(vmulq_s32(vo, vmod), vlo));
            }
#endif
            for (; j < offs_count; j++) {
                offs_out[j] = offs_out[j] * (int32_t)offs_mod - (int32_t)offs_lo[j];
            }
        }
    }

    /* Check convergence / switch to separate excess stream if prefixed */
    const uint8_t *fp, *bp;
    int fb, bb;
    msb_fwd_get_pos(&fwd, &fp, &fb);
    msb_bwd_get_pos(&bwd, &bp, &bb);
    int64_t rem_bits = (bp - fp) * 8 - fb - bb;
    if (rem_bits < 0) return 0;

    if (has_excess_prefix) {
        const uint8_t *fp_ceil  = fp + (fb != 0 ? 1 : 0);
        const uint8_t *bp_floor = bp - (bb != 0 ? 1 : 0);
        if (fp_ceil != bp_floor && !(fp + 1 == bp && fb + bb <= 8)) return 0;
        if (excess_bytes > 0) {
            msb_fwd_init(&fwd, offs_bit_end, bit_end);
            msb_bwd_init(&bwd, offs_bit_end, bit_end);
            msb_fwd_refill(&fwd);
            msb_bwd_refill(&bwd);
        }
    }

    /* Decode excess u32 values (if any) */
    uint32_t excess_u32[512];
    size_t excess_u32_cnt = 0;

    if (expected_excess_u32 > 0) {
        if (expected_excess_u32 > 512U) return 0;
        uint32_t i = 0;
        for (; i + 1U < expected_excess_u32; i += 2U) {
            msb_fwd_refill(&fwd);
            if (fwd.bits < (1ULL << 45)) return 0;
            int zf = __builtin_clzll(fwd.bits);
            int bf = zf * 2 + 7;
            if (bf > fwd.bitcount) return 0;
            excess_u32[i] = (uint32_t)(fwd.bits >> (64 - bf)) - 64U;
            fwd.bits <<= bf;
            fwd.bitcount -= bf;

            msb_bwd_refill(&bwd);
            if (bwd.bits < (1ULL << 45)) return 0;
            int zb = __builtin_clzll(bwd.bits);
            int bbits = zb * 2 + 7;
            if (bbits > bwd.bitcount) return 0;
            excess_u32[i + 1U] = (uint32_t)(bwd.bits >> (64 - bbits)) - 64U;
            bwd.bits <<= bbits;
            bwd.bitcount -= bbits;
        }
        if (i < expected_excess_u32) {
            msb_fwd_refill(&fwd);
            if (fwd.bits < (1ULL << 45)) return 0;
            int zf = __builtin_clzll(fwd.bits);
            int bf = zf * 2 + 7;
            if (bf > fwd.bitcount) return 0;
            excess_u32[i] = (uint32_t)(fwd.bits >> (64 - bf)) - 64U;
            fwd.bits <<= bf;
            fwd.bitcount -= bf;
        }
        excess_u32_cnt = expected_excess_u32;
        msb_fwd_get_pos(&fwd, &fp, &fb);
        msb_bwd_get_pos(&bwd, &bp, &bb);
        rem_bits = (bp - fp) * 8 - fb - bb;
        const uint8_t *fp_ceil  = fp + (fb != 0 ? 1 : 0);
        const uint8_t *bp_floor = bp - (bb != 0 ? 1 : 0);
        if (rem_bits < 0 || (fp_ceil != bp_floor && !(fp + 1 == bp && fb + bb <= 8))) return 0;
    } else if (has_excess_prefix && excess_bytes > 0) {
        for (;;) {
            if (excess_u32_cnt >= 512) return 0;
            msb_fwd_refill(&fwd);
            msb_fwd_get_pos(&fwd, &fp, &fb);
            msb_bwd_get_pos(&bwd, &bp, &bb);
            rem_bits = (bp - fp) * 8 - fb - bb;
            if (rem_bits < 7) break;
            if (fwd.bits < (1ULL << 51)) {
                if (rem_bits > 15) return 0;
                break;
            }
            int zf = __builtin_clzll(fwd.bits);
            int bf = zf * 2 + 7;
            if (bf > rem_bits || bf > fwd.bitcount) break;
            excess_u32[excess_u32_cnt++] = (uint32_t)(fwd.bits >> (64 - bf)) - 64U;
            fwd.bits <<= bf;
            fwd.bitcount -= bf;

            if (excess_u32_cnt >= 512) return 0;
            msb_bwd_refill(&bwd);
            msb_fwd_get_pos(&fwd, &fp, &fb);
            msb_bwd_get_pos(&bwd, &bp, &bb);
            rem_bits = (bp - fp) * 8 - fb - bb;
            if (rem_bits < 7) break;
            if (bwd.bits < (1ULL << 51)) {
                if (rem_bits > 15) return 0;
                break;
            }
            int zb = __builtin_clzll(bwd.bits);
            int bbits = zb * 2 + 7;
            if (bbits > rem_bits || bbits > bwd.bitcount) break;
            excess_u32[excess_u32_cnt++] = (uint32_t)(bwd.bits >> (64 - bbits)) - 64U;
            bwd.bits <<= bbits;
            bwd.bitcount -= bbits;
        }
    } else {
        const uint8_t *fp_ceil  = fp + (fb != 0 ? 1 : 0);
        const uint8_t *bp_floor = bp - (bb != 0 ? 1 : 0);
        if (fp_ceil != bp_floor && !(fp + 1 == bp && fb + bb <= 8)) return 0;
    }

    /* Expand len_bytes -> len_out[] (+3 bias; 0xff pops from excess_u32) */
    if (SIL_LIKELY(excess_u32_cnt == 0)) {
        size_t i = 0;
#if SIL_USE_NEON
        uint8x16_t vff = vdupq_n_u8(0xff);
        uint32x4_t v3  = vdupq_n_u32(3U);
        for (; i + 16U <= len_count; i += 16U) {
            uint8x16_t vb = vld1q_u8(len_bytes + i);
            if (SIL_UNLIKELY(vmaxvq_u8(vceqq_u8(vb, vff)) != 0)) return 0;
            uint16x8_t lo16 = vmovl_u8(vget_low_u8(vb));
            uint16x8_t hi16 = vmovl_u8(vget_high_u8(vb));
            vst1q_u32(len_out + i + 0,  vaddq_u32(vmovl_u16(vget_low_u16(lo16)),  v3));
            vst1q_u32(len_out + i + 4,  vaddq_u32(vmovl_u16(vget_high_u16(lo16)), v3));
            vst1q_u32(len_out + i + 8,  vaddq_u32(vmovl_u16(vget_low_u16(hi16)),  v3));
            vst1q_u32(len_out + i + 12, vaddq_u32(vmovl_u16(vget_high_u16(hi16)), v3));
        }
#endif
        for (; i < len_count; i++) {
            uint32_t b = len_bytes[i];
            if (SIL_UNLIKELY(b == 0xffU)) return 0;
            len_out[i] = b + 3U;
        }
        return 1;
    }
    size_t ei = 0;
    for (size_t i = 0; i < len_count; i++) {
        uint32_t b = len_bytes[i];
        if (SIL_UNLIKELY(b == 0xffU)) {
            if (ei >= excess_u32_cnt) return 0;
            b = excess_u32[ei++] + 0xffU;
        }
        len_out[i] = b + 3U;
    }
    if (ei != excess_u32_cnt) return 0;
    return 1;
}

/* =========================================================================
 * Phase 2: High-Speed ARM64 NEON LZ77 Execution (Type 0 = sub, Type 1 = raw)
 * ========================================================================= */
#if SIL_USE_NEON
static const uint8_t kSmallOverlapPerm[8][16] = {
    {0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,0},
    {0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,0},
    {0,1,0,1, 0,1,0,1, 0,1,0,1, 0,1,0,1},
    {0,1,2,0, 1,2,0,1, 2,0,1,2, 0,1,2,0},
    {0,1,2,3, 0,1,2,3, 0,1,2,3, 0,1,2,3},
    {0,1,2,3, 4,0,1,2, 3,4,0,1, 2,3,4,0},
    {0,1,2,3, 4,5,0,1, 2,3,4,5, 0,1,2,3},
    {0,1,2,3, 4,5,6,0, 1,2,3,4, 5,6,0,1},
};
static const uint8_t kSmallOverlapStep[8] = { 16, 16, 16, 15, 16, 15, 12, 14 };
#endif

/* Inline non-overlapping copy (barrier prevents clang loop-idiom bl _memcpy!) */
static inline void copy_nonoverlap_inline(uint8_t * restrict dst, const uint8_t * restrict src, size_t len) {
    size_t i = 0;
#if SIL_USE_NEON
    for (; i + 16U <= len; i += 16U) vst1q_u8(dst + i, vld1q_u8(src + i));
#endif
    for (; i + 8U <= len; i += 8U) store_u64(dst + i, load_u64(src + i));
    for (; i < len; i++) {
        dst[i] = src[i];
        __asm__ volatile("" ::: "memory");
    }
}

/* Exact tail-safe match copy (handles arbitrary dist & exact dst_end boundary, leaf-safe!) */
static inline void copy_match_exact(uint8_t *dst, const uint8_t *src, size_t len, int32_t neg_off) {
    if (SIL_LIKELY(neg_off <= -16)) {
        size_t i = 0;
#if SIL_USE_NEON
        for (; i + 16U <= len; i += 16U) vst1q_u8(dst + i, vld1q_u8(src + i));
#endif
        for (; i + 8U <= len; i += 8U) store_u64(dst + i, load_u64(src + i));
        for (; i < len; i++) dst[i] = src[i];
    } else if (SIL_LIKELY(neg_off <= -8)) {
        size_t i = 0;
        for (; i + 8U <= len; i += 8U) store_u64(dst + i, load_u64(src + i));
        for (; i < len; i++) dst[i] = src[i];
    } else {
        for (size_t i = 0; i < len; i++) dst[i] = src[i];
    }
}

/* Wild match copy when caller guarantees dst + 16 <= dst_end (and dst + ml <= dst_end).
 * In Kraken, neg_off <= -8 is 100.0% true on real assets -> ZERO branch mispredictions! */
static inline void copy_match_wild(uint8_t *dst, uint8_t *dst_end, const uint8_t *src,
                                   size_t ml, int32_t neg_off) {
    if (SIL_LIKELY(neg_off <= -8)) {
        /* 2x 8-byte loads/stores handle ALL ml <= 16 and ALL dist >= 8 with zero overlap bug! */
        store_u64(dst,     load_u64(src));
        store_u64(dst + 8, load_u64(src + 8));
        if (SIL_UNLIKELY(ml > 16U)) {
            uint8_t *d = dst + 16;
            const uint8_t *s = src + 16;
            uint8_t *stop = dst + ml;
            if (SIL_LIKELY(neg_off <= -16 && stop + 16 <= dst_end)) {
#if SIL_USE_NEON
                do {
                    vst1q_u8(d, vld1q_u8(s));
                    d += 16; s += 16;
                } while (d < stop);
#else
                do {
                    store_u64(d, load_u64(s));
                    store_u64(d + 8, load_u64(s + 8));
                    d += 16; s += 16;
                } while (d < stop);
#endif
            } else if (SIL_LIKELY(stop + 8 <= dst_end)) {
                do {
                    store_u64(d, load_u64(s));
                    d += 8; s += 8;
                } while (d < stop);
            } else {
                for (; d < stop; d++, s++) *d = *s;
            }
        }
    } else {
        size_t dist = (size_t)(-neg_off);
#if SIL_USE_NEON
        uint8x16_t pat = vqtbl1q_u8(vld1q_u8(src), vld1q_u8(kSmallOverlapPerm[dist]));
        vst1q_u8(dst, pat);
        if (SIL_UNLIKELY(ml > 16U)) {
            size_t step = kSmallOverlapStep[dist];
            uint8_t *d = dst + step;
            uint8_t *stop = dst + ml;
            if (SIL_LIKELY(stop + 16 <= dst_end)) {
                while (d < stop) {
                    vst1q_u8(d, pat);
                    d += step;
                }
            } else {
                for (size_t i = 16; i < ml; i++) dst[i] = src[i];
            }
        }
#else
        copy_match_exact(dst, src, ml, neg_off);
#endif
    }
}

static inline void copy_sub_lits_exact(uint8_t * restrict dst, const uint8_t * restrict lit,
                                       size_t len, int32_t neg_off) {
    const uint8_t *ref = dst + neg_off;
    size_t i = 0;
    if (SIL_LIKELY(neg_off <= -16)) {
#if SIL_USE_NEON
        for (; i + 16U <= len; i += 16U) {
            vst1q_u8(dst + i, vaddq_u8(vld1q_u8(ref + i), vld1q_u8(lit + i)));
        }
#endif
    }
    if (SIL_LIKELY(neg_off <= -8)) {
#if SIL_USE_NEON
        for (; i + 8U <= len; i += 8U) {
            vst1_u8(dst + i, vadd_u8(vld1_u8(ref + i), vld1_u8(lit + i)));
        }
#endif
    }
    for (; i < len; i++) {
        dst[i] = (uint8_t)(ref[i] + lit[i]);
    }
}

static __attribute__((noinline)) int execute_lz_chunk_raw(
        uint8_t * restrict dst, uint8_t *dst_end, const uint8_t *window_start,
        const uint8_t * restrict lit, size_t lit_len,
        const uint8_t * restrict cmd, size_t cmd_len,
        const int32_t * restrict offs, size_t offs_len,
        const uint32_t * restrict lens, size_t lens_len) {
    const uint8_t *lit_end = lit + lit_len;
    const uint8_t *cmd_end = cmd + cmd_len;
    const int32_t *offs_end = offs + offs_len;
    const uint32_t *lens_end = lens + lens_len;

    uint8_t *dst_safe = (dst_end - dst > 64) ? (dst_end - 64) : dst;
    const uint8_t *lit_safe = (lit_len > 32U) ? (lit_end - 32U) : lit;
    if (SIL_UNLIKELY(dst <= window_start)) return 0;

    int32_t r0 = -8, r1 = -8, r2 = -8;
    int32_t last_off = -8;

    /* Pure leaf batched safe-margin loop: outer computes safe `batch` count so inner
     * loop eliminates cmd_end/dst_safe/lit_safe checks on every command! */
    while (cmd < cmd_end && dst < dst_safe && lit < lit_safe) {
        size_t b_cmd  = (size_t)(cmd_end - cmd);
        size_t b_dst  = (size_t)(dst_safe - dst) >> 5; /* max 32B/cmd (16 lit + 16 match) */
        size_t b_lit  = (size_t)(lit_safe - lit) >> 4; /* max 16B/cmd */
        size_t batch  = b_cmd;
        if (b_dst < batch) batch = b_dst;
        if (b_lit < batch) batch = b_lit;
        if (batch == 0) break;

        do {
            uint8_t c = *cmd++;
            uint32_t lrl = c & 3U;
            uint32_t len0 = lens[0];
            uint32_t len1 = lens[1];
            int is_ex_lrl = (lrl == 3U);
            lrl = is_ex_lrl ? len0 : lrl;

            uint32_t ml_raw = (c >> 2) & 0xfU;
            int is_ex_ml = (ml_raw == 15U);
            uint32_t ex_ml = (is_ex_lrl ? len1 : len0) + 14U;
            uint32_t ml = is_ex_ml ? ex_ml : (ml_raw + 2U);
            lens += is_ex_lrl + is_ex_ml;

            int32_t r3 = *offs;
            offs += (c >= 0xc0U);
            int32_t t01 = (c & 0x40U) ? r1 : r0;
            int32_t t23 = (c & 0x40U) ? r3 : r2;
            last_off    = (c & 0x80U) ? t23 : t01;
            r2 = (c & 0x80U) ? r1 : r2;
            r1 = (c >= 0x40U) ? r0 : r1;
            r0 = last_off;

#if SIL_USE_NEON
            vst1q_u8(dst, vld1q_u8(lit));
#else
            store_u64(dst, load_u64(lit));
            store_u64(dst + 8, load_u64(lit + 8));
#endif
            if (SIL_UNLIKELY(lrl > 16U)) {
                if (SIL_UNLIKELY(lens > lens_end || offs > offs_end ||
                                 lit + lrl > lit_end || dst + lrl > dst_end)) return 0;
                copy_nonoverlap_inline(dst + 16, lit + 16, lrl - 16U);
                dst += lrl;
                lit += lrl;
                if (SIL_UNLIKELY((uint64_t)(int64_t)last_off < (uint64_t)(window_start - dst) ||
                                 dst + ml > dst_end)) return 0;
                if (SIL_LIKELY(dst + 16 <= dst_end)) {
                    copy_match_wild(dst, dst_end, dst + last_off, ml, last_off);
                } else {
                    copy_match_exact(dst, dst + last_off, ml, last_off);
                }
                dst += ml;
                break; /* recompute batch after >16B literal */
            }
            dst += lrl;
            lit += lrl;

            if (SIL_UNLIKELY(offs > offs_end || lens > lens_end ||
                             (uint64_t)(int64_t)last_off < (uint64_t)(window_start - dst))) return 0;

            if (SIL_LIKELY(ml <= 16U)) {
                if (SIL_LIKELY(last_off <= -16)) {
#if SIL_USE_NEON
                    vst1q_u8(dst, vld1q_u8(dst + last_off));
#else
                    store_u64(dst, load_u64(dst + last_off));
                    store_u64(dst + 8, load_u64(dst + last_off + 8));
#endif
                } else {
                    copy_match_wild(dst, dst_end, dst + last_off, ml, last_off);
                }
                dst += ml;
            } else {
                if (SIL_UNLIKELY(dst + ml > dst_end)) return 0;
                copy_match_wild(dst, dst_end, dst + last_off, ml, last_off);
                dst += ml;
                break; /* recompute batch after >16B match */
            }
        } while (--batch);
    }

    if (SIL_UNLIKELY(lens > lens_end || offs > offs_end)) return 0;

    /* Exact tail for Type 1 */
    while (cmd < cmd_end) {
        uint8_t c = *cmd++;
        uint32_t lrl = c & 3U;
        if (lrl == 3U) {
            if (lens >= lens_end) return 0;
            lrl = *lens++;
        }
        if (lrl) {
            if (lit + lrl > lit_end || dst + lrl > dst_end) return 0;
            copy_nonoverlap_inline(dst, lit, lrl);
            dst += lrl;
            lit += lrl;
        }
        uint32_t off_idx = c >> 6;
        int32_t r3 = *offs;
        offs += (off_idx == 3U);
        if (offs > offs_end) return 0;
        last_off = (off_idx == 0U) ? r0 : (off_idx == 1U) ? r1 : (off_idx == 2U) ? r2 : r3;
        r2 = (off_idx >= 2U) ? r1 : r2;
        r1 = (off_idx >= 1U) ? r0 : r1;
        r0 = last_off;
        if ((uint64_t)(int64_t)last_off < (uint64_t)(window_start - dst)) return 0;
        uint32_t ml_raw = (c >> 2) & 0xfU;
        uint32_t ml = ml_raw + 2U;
        if (ml_raw == 15U) {
            if (lens >= lens_end) return 0;
            ml = *lens++ + 14U;
        }
        if (dst + ml > dst_end) return 0;
        copy_match_exact(dst, dst + last_off, ml, last_off);
        dst += ml;
    }
    size_t rem = (size_t)(dst_end - dst);
    if (lit + rem != lit_end) return 0;
    if (rem) copy_nonoverlap_inline(dst, lit, rem);
    return (offs == offs_end && lens == lens_end);
}

static __attribute__((noinline)) int execute_lz_chunk_sub(
        uint8_t * restrict dst, uint8_t *dst_end, const uint8_t *window_start,
        const uint8_t * restrict lit, size_t lit_len,
        const uint8_t * restrict cmd, size_t cmd_len,
        const int32_t * restrict offs, size_t offs_len,
        const uint32_t * restrict lens, size_t lens_len) {
    const uint8_t *lit_end = lit + lit_len;
    const uint8_t *cmd_end = cmd + cmd_len;
    const int32_t *offs_end = offs + offs_len;
    const uint32_t *lens_end = lens + lens_len;

    uint8_t *dst_safe = (dst_end - dst > 64) ? (dst_end - 64) : dst;
    const uint8_t *lit_safe = (lit_len > 32U) ? (lit_end - 32U) : lit;
    if (SIL_UNLIKELY(dst < window_start + 8)) return 0;

    int32_t r0 = -8, r1 = -8, r2 = -8;
    int32_t last_off = -8;

    /* Pure leaf batched safe-margin loop for Type 0 (subtracted literals) */
    while (cmd < cmd_end && dst < dst_safe && lit < lit_safe) {
        size_t b_cmd  = (size_t)(cmd_end - cmd);
        size_t b_dst  = (size_t)(dst_safe - dst) >> 5;
        size_t b_lit  = (size_t)(lit_safe - lit) >> 4;
        size_t batch  = b_cmd;
        if (b_dst < batch) batch = b_dst;
        if (b_lit < batch) batch = b_lit;
        if (batch == 0) break;

        do {
            uint8_t c = *cmd++;
            uint32_t lrl = c & 3U;
            uint32_t len0 = lens[0];
            uint32_t len1 = lens[1];
            int is_ex_lrl = (lrl == 3U);
            lrl = is_ex_lrl ? len0 : lrl;

            uint32_t ml_raw = (c >> 2) & 0xfU;
            int is_ex_ml = (ml_raw == 15U);
            uint32_t ex_ml = (is_ex_lrl ? len1 : len0) + 14U;
            uint32_t ml = is_ex_ml ? ex_ml : (ml_raw + 2U);
            lens += is_ex_lrl + is_ex_ml;

#if SIL_USE_NEON
            if (SIL_LIKELY(lrl <= 16U && last_off <= -8)) {
                const uint8_t *ref = dst + last_off;
                vst1_u8(dst,     vadd_u8(vld1_u8(ref),     vld1_u8(lit)));
                vst1_u8(dst + 8, vadd_u8(vld1_u8(ref + 8), vld1_u8(lit + 8)));
                dst += lrl;
                lit += lrl;
            } else
#endif
            {
                if (lrl) {
                    if (SIL_UNLIKELY(lens > lens_end || lit + lrl > lit_end || dst + lrl > dst_end)) return 0;
                    copy_sub_lits_exact(dst, lit, lrl, last_off);
                    dst += lrl;
                    lit += lrl;
                }
                int32_t r3 = *offs;
                offs += (c >= 0xc0U);
                int32_t t01 = (c & 0x40U) ? r1 : r0;
                int32_t t23 = (c & 0x40U) ? r3 : r2;
                last_off    = (c & 0x80U) ? t23 : t01;
                r2 = (c & 0x80U) ? r1 : r2;
                r1 = (c >= 0x40U) ? r0 : r1;
                r0 = last_off;
                if (SIL_UNLIKELY(offs > offs_end || lens > lens_end ||
                                 (uint64_t)(int64_t)last_off < (uint64_t)(window_start - dst) ||
                                 dst + ml > dst_end)) return 0;
                if (SIL_LIKELY(dst + 16 <= dst_end)) {
                    copy_match_wild(dst, dst_end, dst + last_off, ml, last_off);
                } else {
                    copy_match_exact(dst, dst + last_off, ml, last_off);
                }
                dst += ml;
                break;
            }

            int32_t r3 = *offs;
            offs += (c >= 0xc0U);
            int32_t t01 = (c & 0x40U) ? r1 : r0;
            int32_t t23 = (c & 0x40U) ? r3 : r2;
            last_off    = (c & 0x80U) ? t23 : t01;
            r2 = (c & 0x80U) ? r1 : r2;
            r1 = (c >= 0x40U) ? r0 : r1;
            r0 = last_off;

            if (SIL_UNLIKELY(offs > offs_end || lens > lens_end ||
                             (uint64_t)(int64_t)last_off < (uint64_t)(window_start - dst))) return 0;

            if (SIL_LIKELY(ml <= 16U && last_off <= -8)) {
                const uint8_t *msrc = dst + last_off;
                store_u64(dst,     load_u64(msrc));
                store_u64(dst + 8, load_u64(msrc + 8));
                dst += ml;
            } else {
                if (SIL_UNLIKELY(dst + ml > dst_end)) return 0;
                copy_match_wild(dst, dst_end, dst + last_off, ml, last_off);
                dst += ml;
                break;
            }
        } while (--batch);
    }

    if (SIL_UNLIKELY(lens > lens_end || offs > offs_end)) return 0;

    /* Exact tail for Type 0 */
    while (cmd < cmd_end) {
        uint8_t c = *cmd++;
        uint32_t lrl = c & 3U;
        if (lrl == 3U) {
            if (lens >= lens_end) return 0;
            lrl = *lens++;
        }
        if (lrl) {
            if (lit + lrl > lit_end || dst + lrl > dst_end) return 0;
            if ((dst + last_off) < window_start) return 0;
            copy_sub_lits_exact(dst, lit, lrl, last_off);
            dst += lrl;
            lit += lrl;
        }
        uint32_t off_idx = c >> 6;
        int32_t r3 = *offs;
        offs += (off_idx == 3U);
        if (offs > offs_end) return 0;
        last_off = (off_idx == 0U) ? r0 : (off_idx == 1U) ? r1 : (off_idx == 2U) ? r2 : r3;
        r2 = (off_idx >= 2U) ? r1 : r2;
        r1 = (off_idx >= 1U) ? r0 : r1;
        r0 = last_off;
        if ((uint64_t)(int64_t)last_off < (uint64_t)(window_start - dst)) return 0;
        uint32_t ml_raw = (c >> 2) & 0xfU;
        uint32_t ml = ml_raw + 2U;
        if (ml_raw == 15U) {
            if (lens >= lens_end) return 0;
            ml = *lens++ + 14U;
        }
        if (dst + ml > dst_end) return 0;
        copy_match_exact(dst, dst + last_off, ml, last_off);
        dst += ml;
    }
    size_t rem = (size_t)(dst_end - dst);
    if (lit + rem != lit_end) return 0;
    if (rem) {
        if ((dst + last_off) < window_start) return 0;
        copy_sub_lits_exact(dst, lit, rem, last_off);
    }
    return (offs == offs_end && lens == lens_end);
}

static inline int execute_lz_chunk(int chunk_type, uint8_t *dst_start, uint8_t *dst,
                                   uint8_t *dst_end, const uint8_t *window_start,
                                   const uint8_t *lit, size_t lit_len,
                                   const uint8_t *cmd, size_t cmd_len,
                                   const int32_t *offs, size_t offs_len,
                                   const uint32_t *lens, size_t lens_len) {
    (void)dst_start;
    if (chunk_type == 1) {
        return execute_lz_chunk_raw(dst, dst_end, window_start,
                                    lit, lit_len, cmd, cmd_len,
                                    offs, offs_len, lens, lens_len);
    }
    return execute_lz_chunk_sub(dst, dst_end, window_start,
                                lit, lit_len, cmd, cmd_len,
                                offs, offs_len, lens, lens_len);
}

/* =========================================================================
 * Kraken Quantum Decoder (1 or 2 chunks of <= 128 KB each)
 * ========================================================================= */
static int decode_kraken_quantum(const uint8_t *src, size_t src_len,
                                 uint8_t *dst, size_t dst_len,
                                 const uint8_t *window_start,
                                 uint8_t *scratch, size_t scratch_size) {
    const uint8_t *p = src;
    const uint8_t *qend = src + src_len;
    uint8_t *out = dst;
    size_t rem_dst = dst_len;
    uint8_t *scratch_end = scratch + scratch_size;

    while (rem_dst > 0) {
        if (p >= qend) return 0;
        size_t ch_dst_len = (rem_dst > 0x20000U) ? 0x20000U : rem_dst;
        size_t dst_offset_from_window = (size_t)(out - window_start);

        if ((*p & 0x80U) == 0) {
            /* Pure entropy chunk (no LZ77) */
            const uint8_t *out_ptr = out;
            size_t dec_len = 0;
            int64_t consumed = decode_bytes(&out_ptr, p, qend, &dec_len, ch_dst_len,
                                            1, scratch, scratch_end);
            if (consumed < 0 || dec_len != ch_dst_len) return 0;
            p += consumed;
        } else {
            /* LZ77 chunk (3-byte header) */
            if (p + 3 > qend) return 0;
            int chunk_type = (p[0] >> 3) & 0xf;
            size_t ch_comp_len = (((size_t)p[0] & 7U) << 16) | ((size_t)p[1] << 8) | (size_t)p[2];
            p += 3;
            if (p + ch_comp_len > qend) return 0;
            const uint8_t *ch_end = p + ch_comp_len;

            if (chunk_type == 0 && ch_comp_len == ch_dst_len) {
                memcpy(out, p, ch_dst_len);
                p = ch_end;
                out += ch_dst_len;
                rem_dst -= ch_dst_len;
                continue;
            }
            if (chunk_type > 1 || ch_dst_len < 16U || ch_comp_len < 13U) return 0;

            const uint8_t *sp = p;
            uint8_t *lz_out = out;
            if (dst_offset_from_window == 0) {
                memcpy(out, sp, 8);
                sp += 8;
                lz_out += 8;
            }

            /* Optional excess-bytes prefix before lit_stream */
            int has_excess_prefix = 0;
            uint32_t excess_bytes = 0;
            if (sp < ch_end && (*sp >= 0x80U)) {
                uint8_t eb = *sp++;
                if ((eb & 0xc0U) != 0x80U) return 0;
                has_excess_prefix = 1;
                excess_bytes = eb & 0x3fU;
                if (excess_bytes >= 0x20U) {
                    if (sp >= ch_end) return 0;
                    excess_bytes += (uint32_t)(*sp++) << 5;
                }
            }

            uint8_t *sc = scratch;
            /* 1. lit_stream */
            const uint8_t *lit_ptr = sc;
            size_t lit_len = 0;
            int64_t c = decode_bytes(&lit_ptr, sp, ch_end, &lit_len, ch_dst_len, 0, sc, scratch_end);
            if (c < 0) return 0;
            sp += c;
            if (lit_ptr == sc) sc += lit_len;

            /* 2. cmd_stream */
            const uint8_t *cmd_ptr = sc;
            size_t cmd_len = 0;
            c = decode_bytes(&cmd_ptr, sp, ch_end, &cmd_len, ch_dst_len, 0, sc, scratch_end);
            if (c < 0) return 0;
            sp += c;
            if (cmd_ptr == sc) sc += cmd_len;

            /* 3. offs_stream (+ optional modulo offs_lo stream) */
            if (sp + 3 > ch_end) return 0;
            uint32_t offs_mod = 0;
            if (*sp >= 0x80U) {
                offs_mod = (uint32_t)(*sp++) - 0x7fU;
            }
            const uint8_t *offs_hi_ptr = sc;
            size_t offs_count = 0;
            c = decode_bytes(&offs_hi_ptr, sp, ch_end, &offs_count, cmd_len, 0, sc, scratch_end);
            if (c < 0) return 0;
            sp += c;
            if (offs_hi_ptr == sc) sc += offs_count;

            const uint8_t *offs_lo_ptr = NULL;
            if (offs_mod > 1U) {
                offs_lo_ptr = sc;
                size_t offs_lo_cnt = 0;
                c = decode_bytes(&offs_lo_ptr, sp, ch_end, &offs_lo_cnt, offs_count, 0, sc, scratch_end);
                if (c < 0 || offs_lo_cnt != offs_count) return 0;
                sp += c;
                if (offs_lo_ptr == sc) sc += offs_lo_cnt;
            }

            /* 4. len_stream (excess length bytes) */
            const uint8_t *len_bytes_ptr = sc;
            size_t len_count = 0;
            c = decode_bytes(&len_bytes_ptr, sp, ch_end, &len_count, ch_dst_len >> 2, 0, sc, scratch_end);
            if (c < 0) return 0;
            sp += c;
            if (len_bytes_ptr == sc) sc += len_count;

            /* Align scratch to 16 bytes for int32 offsets & uint32 lengths arrays */
            uintptr_t sc_aligned = ((uintptr_t)sc + 15U) & ~(uintptr_t)15U;
            size_t need_arr = (offs_count + 4U) * sizeof(int32_t) + (len_count + 4U) * sizeof(uint32_t);
            if ((uint8_t *)sc_aligned + need_arr > scratch_end) return 0;

            int32_t  *offs_u32 = (int32_t *)sc_aligned;
            uint32_t *lens_u32 = (uint32_t *)(offs_u32 + offs_count + 4U);

            if (!unpack_offsets_and_lengths(sp, ch_end, offs_hi_ptr, offs_lo_ptr,
                                            offs_count, offs_mod,
                                            len_bytes_ptr, len_count,
                                            offs_u32, lens_u32,
                                            has_excess_prefix, excess_bytes)) {
                return 0;
            }
            offs_u32[offs_count] = -8;
            offs_u32[offs_count + 1U] = -8;
            lens_u32[len_count]  = 0;
            lens_u32[len_count + 1U] = 0;
            lens_u32[len_count + 2U] = 0;

            if (!execute_lz_chunk(chunk_type, out, lz_out, out + ch_dst_len, window_start,
                                  lit_ptr, lit_len, cmd_ptr, cmd_len,
                                  offs_u32, offs_count, lens_u32, len_count)) {
                return 0;
            }
            p = ch_end;
        }
        out += ch_dst_len;
        rem_dst -= ch_dst_len;
    }

    return p == qend;
}

/* =========================================================================
 * Top-Level Kraken Block Loop (256 KB blocks)
 * ========================================================================= */
int64_t sil_kraken_decompress_scratch(const uint8_t *src, size_t src_len,
                                      uint8_t *dst, size_t dst_len,
                                      void *scratch, size_t scratch_size) {
    pthread_once(&g_tables_once, init_static_tables);

    if (!src || !dst || !scratch || scratch_size < SIL_KRAKEN_SCRATCH_SIZE) return -1;
    if (dst_len == 0) return 0;

    const uint8_t *p = src;
    const uint8_t *src_end = src + src_len;
    uint8_t *out = dst;
    uint8_t *dst_end = dst + dst_len;
    const uint8_t *window_start = dst;

    while (out < dst_end) {
        if (p + 2 > src_end) return -1;
        uint8_t b0 = p[0];
        uint8_t b1 = p[1];
        /* Strict Kraken check: modern header (0x0c), Kraken (0x06), no checksums */
        if ((b0 & 0x3fU) != 0x0cU || b1 != 0x06U) return -1;
        int restart = (b0 >> 7) & 1;
        int uncompressed = (b0 >> 6) & 1;
        p += 2;

        if (restart) {
            window_start = out;
        }
        size_t block_len = (size_t)(dst_end - out);
        if (block_len > 0x40000U) block_len = 0x40000U;

        if (uncompressed) {
            if (p + block_len > src_end) return -1;
            memcpy(out, p, block_len);
            p += block_len;
            out += block_len;
            continue;
        }

        /* 3-byte big-endian Kraken quantum header */
        if (p + 3 > src_end) return -1;
        uint32_t qhdr = load_be24(p);
        p += 3;
        uint32_t qcomp_m1 = qhdr & 0x3ffffU;
        uint32_t qflags   = qhdr >> 18;

        if (qcomp_m1 == 0x3ffffU) {
            if (qflags == 1U) {
                /* Memset quantum */
                if (p >= src_end) return -1;
                memset(out, *p++, block_len);
                out += block_len;
                continue;
            }
            /* Wholematch (qflags == 0) or unknown special: fall back to x86-64 */
            return -1;
        }

        if (qflags != 0U) return -1; /* checksum or unknown quantum flags: safe fallback */
        size_t qcomp = (size_t)qcomp_m1 + 1U;
        if (p + qcomp > src_end || qcomp > block_len) return -1;

        if (qcomp == block_len) {
            memcpy(out, p, block_len);
            p += block_len;
            out += block_len;
            continue;
        }

        if (!decode_kraken_quantum(p, qcomp, out, block_len, window_start,
                                   (uint8_t *)scratch, scratch_size)) {
            return -1;
        }
        p += qcomp;
        out += block_len;
    }

    return (int64_t)dst_len;
}

/* =========================================================================
 * Zero-Allocation Per-Thread Scratch Arena
 * ========================================================================= */
static pthread_key_t g_tls_scratch_key;
static pthread_once_t g_tls_key_once = PTHREAD_ONCE_INIT;

static void free_tls_scratch(void *ptr) {
    free(ptr);
}

static void init_tls_key(void) {
    pthread_key_create(&g_tls_scratch_key, free_tls_scratch);
}

int64_t sil_kraken_decompress(const uint8_t *src, size_t src_len,
                              uint8_t *dst, size_t dst_len) {
    if (!sil_kraken_header_supported(src, src_len)) return -1;
    pthread_once(&g_tls_key_once, init_tls_key);
    void *scratch = pthread_getspecific(g_tls_scratch_key);
    if (SIL_UNLIKELY(!scratch)) {
        if (posix_memalign(&scratch, 64, SIL_KRAKEN_SCRATCH_SIZE) != 0 || !scratch) {
            return -1;
        }
        pthread_setspecific(g_tls_scratch_key, scratch);
    }
    return sil_kraken_decompress_scratch(src, src_len, dst, dst_len,
                                         scratch, SIL_KRAKEN_SCRATCH_SIZE);
}
