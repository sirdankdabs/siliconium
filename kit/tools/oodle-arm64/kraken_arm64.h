/*
 * Siliconium Clean-Room Native ARM64 Oodle Kraken Decoder
 * Copyright (c) 2026 Siliconium contributors
 * SPDX-License-Identifier: MIT
 *
 * Self-contained, zero-dependency, Apple Silicon ARM64/NEON clean-room
 * implementation of the Oodle Kraken decompression wire format for Call of
 * Duty: Modern Warfare III (.ff / .xsub / .xpakdata) offload under CrossArch.
 *
 * Returns exact uncompressed byte count on success, or -1 on any unsupported
 * codec, flag, checksum, dictionary mode, or bounds violation so callers can
 * safely fall back to the original x86-64 oo2core_8_win64.dll.
 */

#ifndef SILICONIUM_KRAKEN_ARM64_H
#define SILICONIUM_KRAKEN_ARM64_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Recommended reusable scratch buffer size per thread (bytes). */
#define SIL_KRAKEN_SCRATCH_SIZE (512U * 1024U)

/* Fast header check: returns 1 if the leading block header is a supported
 * standalone Kraken stream (0x8c/0xcc + 0x06), 0 otherwise. */
static inline int sil_kraken_header_supported(const uint8_t *src, size_t src_len)
{
    if (!src || src_len < 2U) return 0;
    uint8_t b0 = src[0];
    uint8_t b1 = src[1];
    /* Require Kraken (0x06), modern header nibble (0x0c), no checksums (bit 5)
     * or reserved bit 4; allow restart (bit 7) and uncompressed (bit 6). */
    return ((b0 & 0x3fU) == 0x0cU) && (b1 == 0x06U);
}

/* Decompress a Kraken stream using a caller-provided scratch buffer
 * (>= SIL_KRAKEN_SCRATCH_SIZE bytes, 16-byte aligned).
 * Returns (int64_t)dst_len on success, or -1 to trigger safe x86-64 fallback. */
int64_t sil_kraken_decompress_scratch(const uint8_t *src, size_t src_len,
                                      uint8_t *dst, size_t dst_len,
                                      void *scratch, size_t scratch_size);

/* Thread-safe convenience entry point using a reusable per-thread scratch
 * arena (zero per-call heap allocations after thread warmup). */
int64_t sil_kraken_decompress(const uint8_t *src, size_t src_len,
                              uint8_t *dst, size_t dst_len);

#ifdef __cplusplus
}
#endif

#endif /* SILICONIUM_KRAKEN_ARM64_H */
