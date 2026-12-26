/*
 * Offline bit-exact verification & throughput benchmark harness for
 * Siliconium's Native ARM64 Kraken decoder against real MWIII blocks
 * and oo2core_8_win64.dll reference hashes.
 * Copyright (c) 2026 Siliconium contributors
 * SPDX-License-Identifier: MIT
 */

#include "kraken_arm64.h"

#include <mach/mach_time.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint64_t fnv1a64(const uint8_t *p, size_t n) {
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < n; i++) {
        h ^= p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static double now_ms(void) {
    static mach_timebase_info_data_t tb;
    if (tb.denom == 0) mach_timebase_info(&tb);
    return (double)mach_absolute_time() * (double)tb.numer / ((double)tb.denom * 1e6);
}

typedef struct {
    uint32_t src_type;
    uint32_t csize;
    uint32_t usize;
    uint32_t offset;
} BlockDesc;

typedef struct {
    const uint8_t *buf;
    const BlockDesc *descs;
    uint32_t count;
    uint32_t tid;
    uint32_t nthreads;
    uint32_t max_u;
    int iters;
    uint64_t bytes_done;
} MtArg;

static void *mt_worker(void *vp) {
    MtArg *a = (MtArg *)vp;
    uint8_t *out = NULL;
    void *scratch = NULL;
    if (posix_memalign((void **)&out, 64, a->max_u + 64) != 0) return NULL;
    if (posix_memalign(&scratch, 64, SIL_KRAKEN_SCRATCH_SIZE) != 0) { free(out); return NULL; }
    uint64_t done = 0;
    for (int it = 0; it < a->iters; it++) {
        for (uint32_t i = a->tid; i < a->count; i += a->nthreads) {
            int64_t r = sil_kraken_decompress_scratch(
                a->buf + a->descs[i].offset, a->descs[i].csize,
                out, a->descs[i].usize, scratch, SIL_KRAKEN_SCRATCH_SIZE);
            if (r > 0) done += (uint64_t)r;
        }
    }
    a->bytes_done = done;
    free(scratch);
    free(out);
    return NULL;
}

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: test_kraken <corpus.bin> <hashes.bin> [iters]\n");
        return 2;
    }
    const char *corpus_path = argv[1];
    const char *hash_path = argv[2];
    int iters = (argc >= 4) ? atoi(argv[3]) : 10;
    if (iters < 1) iters = 1;

    FILE *fp = fopen(corpus_path, "rb");
    if (!fp) { perror("corpus"); return 1; }
    fseek(fp, 0, SEEK_END);
    long fsz = ftell(fp);
    fseek(fp, 0, SEEK_SET);
    uint8_t *buf = (uint8_t *)malloc((size_t)fsz + 64);
    if (!buf || fread(buf, 1, (size_t)fsz, fp) != (size_t)fsz) {
        fprintf(stderr, "read corpus failed\n"); return 1;
    }
    fclose(fp);
    if (memcmp(buf, "OODC", 4) != 0) { fprintf(stderr, "bad magic\n"); return 1; }
    uint32_t count = 0;
    memcpy(&count, buf + 4, 4);

    FILE *hf = fopen(hash_path, "rb");
    if (!hf) { perror("hashes"); return 1; }
    uint32_t hcount = 0;
    if (fread(&hcount, 4, 1, hf) != 1 || hcount != count) {
        fprintf(stderr, "hash count mismatch (%u vs %u)\n", hcount, count); return 1;
    }
    int64_t *ref_rets = (int64_t *)malloc(count * sizeof(int64_t));
    uint64_t *ref_hashes = (uint64_t *)malloc(count * sizeof(uint64_t));
    if (fread(ref_rets, sizeof(int64_t), count, hf) != count ||
        fread(ref_hashes, sizeof(uint64_t), count, hf) != count) {
        fprintf(stderr, "read hashes failed\n"); return 1;
    }
    fclose(hf);

    BlockDesc *descs = (BlockDesc *)malloc(count * sizeof(BlockDesc));
    uint32_t max_u = 0;
    uint64_t total_c = 0, total_u = 0;
    (void)total_c;
    size_t pos = 8;
    for (uint32_t i = 0; i < count; i++) {
        memcpy(&descs[i].src_type, buf + pos, 4);
        memcpy(&descs[i].csize,    buf + pos + 4, 4);
        memcpy(&descs[i].usize,    buf + pos + 8, 4);
        descs[i].offset = (uint32_t)(pos + 12);
        pos += 12 + descs[i].csize;
        if (descs[i].usize > max_u) max_u = descs[i].usize;
        total_c += descs[i].csize;
        total_u += descs[i].usize;
    }

    uint8_t *out = NULL;
    void *scratch = NULL;
    if (posix_memalign((void **)&out, 64, max_u + 64) != 0 ||
        posix_memalign(&scratch, 64, SIL_KRAKEN_SCRATCH_SIZE) != 0) {
        fprintf(stderr, "alloc failed\n"); return 1;
    }

    uint32_t pass_cnt = 0, fallback_cnt = 0, mismatch_cnt = 0;
    for (uint32_t i = 0; i < count; i++) {
        memset(out, 0xA5, descs[i].usize);
        int64_t r = sil_kraken_decompress_scratch(
            buf + descs[i].offset, descs[i].csize,
            out, descs[i].usize, scratch, SIL_KRAKEN_SCRATCH_SIZE);
        if (r < 0) {
            fallback_cnt++;
            if (fallback_cnt <= 20) {
                const uint8_t *d = buf + descs[i].offset;
                fprintf(stderr, "  FALLBACK blk#%u src=%u csize=%u usize=%u hdr=%02x %02x %02x %02x %02x %02x\n",
                        i, descs[i].src_type, descs[i].csize, descs[i].usize,
                        d[0], d[1], descs[i].csize > 2 ? d[2] : 0, descs[i].csize > 3 ? d[3] : 0,
                        descs[i].csize > 4 ? d[4] : 0, descs[i].csize > 5 ? d[5] : 0);
            }
        } else if (r != ref_rets[i]) {
            mismatch_cnt++;
            if (mismatch_cnt <= 20) {
                fprintf(stderr, "  RET_MISMATCH blk#%u got=%lld want=%lld\n",
                        i, (long long)r, (long long)ref_rets[i]);
            }
        } else {
            uint64_t h = fnv1a64(out, descs[i].usize);
            if (h != ref_hashes[i]) {
                mismatch_cnt++;
                if (mismatch_cnt <= 20) {
                    const uint8_t *d = buf + descs[i].offset;
                    fprintf(stderr, "  HASH_MISMATCH blk#%u src=%u csize=%u usize=%u got=%016llx want=%016llx hdr=%02x %02x %02x %02x %02x %02x\n",
                            i, descs[i].src_type, descs[i].csize, descs[i].usize,
                            (unsigned long long)h, (unsigned long long)ref_hashes[i],
                            d[0], d[1], descs[i].csize > 2 ? d[2] : 0, descs[i].csize > 3 ? d[3] : 0,
                            descs[i].csize > 4 ? d[4] : 0, descs[i].csize > 5 ? d[5] : 0);
                }
            } else {
                pass_cnt++;
            }
        }
    }

    printf("VERIFY blocks=%u pass=%u fallback=%u mismatch=%u (exact=%.3f%%, coverage=%.2f%%)\n",
           count, pass_cnt, fallback_cnt, mismatch_cnt,
           (pass_cnt + mismatch_cnt) ? (100.0 * pass_cnt / (pass_cnt + mismatch_cnt)) : 0.0,
           100.0 * pass_cnt / count);

    /* Fuzz / truncation safety test on first 50 blocks */
    uint32_t fuzz_ok = 0, fuzz_total = 0;
    for (uint32_t i = 0; i < 50 && i < count; i++) {
        uint32_t cs = descs[i].csize;
        uint32_t us = descs[i].usize;
        if (cs <= 8) continue;
        for (uint32_t cut = 1; cut < cs; cut = (cut < 16) ? cut + 3 : cut * 2) {
            fuzz_total++;
            int64_t r = sil_kraken_decompress_scratch(
                buf + descs[i].offset, cut, out, us, scratch, SIL_KRAKEN_SCRATCH_SIZE);
            if (r < 0) fuzz_ok++;
        }
    }
    printf("FUZZ_TRUNC tested=%u safely_rejected=%u\n", fuzz_total, fuzz_ok);

    if (mismatch_cnt == 0 && pass_cnt > 0) {
        /* Single-thread benchmark */
        double best_ms = 1e30, sum_ms = 0.0;
        for (int it = 0; it < iters; it++) {
            double t0 = now_ms();
            uint64_t acc = 0;
            for (uint32_t i = 0; i < count; i++) {
                int64_t r = sil_kraken_decompress_scratch(
                    buf + descs[i].offset, descs[i].csize,
                    out, descs[i].usize, scratch, SIL_KRAKEN_SCRATCH_SIZE);
                if (r > 0) acc += (uint64_t)r;
            }
            double dt = now_ms() - t0;
            if (dt < best_ms) best_ms = dt;
            sum_ms += dt;
            (void)acc;
        }
        double avg_ms = sum_ms / iters;
        printf("BENCH_1T uncomp_bytes=%llu best_ms=%.2f avg_ms=%.2f best_mbps=%.1f avg_mbps=%.1f\n",
               (unsigned long long)total_u, best_ms, avg_ms,
               (double)total_u / (best_ms * 1e3),
               (double)total_u / (avg_ms * 1e3));

        /* 6-thread parallel benchmark (matching MWIII's 6 streaming/worker threads on 8P M1 Pro) */
        const uint32_t nth = 6;
        pthread_t ths[6];
        MtArg args[6];
        double t0 = now_ms();
        for (uint32_t t = 0; t < nth; t++) {
            args[t] = (MtArg){ buf, descs, count, t, nth, max_u, iters, 0 };
            pthread_create(&ths[t], NULL, mt_worker, &args[t]);
        }
        uint64_t tot_mt = 0;
        for (uint32_t t = 0; t < nth; t++) {
            pthread_join(ths[t], NULL);
            tot_mt += args[t].bytes_done;
        }
        double dt_mt = now_ms() - t0;
        printf("BENCH_6T total_bytes=%llu elapsed_ms=%.2f agg_mbps=%.1f\n",
               (unsigned long long)tot_mt, dt_mt, (double)tot_mt / (dt_mt * 1e3));
    }

    free(scratch);
    free(out);
    free(descs);
    free(ref_rets);
    free(ref_hashes);
    free(buf);
    return (mismatch_cnt == 0 && fallback_cnt == 0) ? 0 : 1;
}
