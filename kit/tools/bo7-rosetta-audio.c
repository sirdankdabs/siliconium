/*
 * Siliconium: Rosetta 2 AVX translation workaround for 3D audio in
 * Call of Duty: Black Ops 7 (cod25-cod.exe, Kronos v1.43).
 *
 * Root cause (reproduced standalone on macOS 27.3 / Rosetta 2):
 *   Inside SND_SetListener (0x1457935f0), the engine validates listener
 *   coordinates for NaN/Inf using AVX `(x - x) != 0.0f`. At 0x145793888:
 *       vcmpneqss xmm0, xmm0, xmm2
 *       vorps     xmm1, xmm1, xmm0
 *       vmovups   xmm0, [rsp+0xb0]   ; origin.z
 *       vsubss    xmm0, xmm0, xmm0   ; Rosetta 2 leaves xmm0 == origin.z!
 *       vcmpneqss xmm15, xmm15, xmm0 ; false-positive NaN whenever origin.z != 0
 *
 *   When that false-positive triggers, SND_SetListener checks the engine's
 *   listener-validation dvar (hash 0x03811d48755aad26, min=0, max=1, def=1)
 *   at 0x1457938be and aborts before activating the listener buffer (act=1).
 *   With listener.act stuck at 0, 2D sounds play while 100% of 3D world
 *   sounds are dropped in SND_PlaySoundInternal.
 *
 * Workaround (zero .text modification, zero game files modified):
 *   1. Runs only in cod25-cod.exe (never KronosLauncher / crash handler / tools).
 *   2. Self-tests the exact 3-instruction Rosetta 2 bug at runtime; becomes a
 *      complete no-op automatically if Apple fixes Rosetta 2 in a future OS.
 *   3. Verifies the exact unpacked instruction signature at 0x14579389a and
 *      0x1457938be, resolves the dvar global pointer, verifies the dvar hash
 *      and [min=0, max=1] bounds, and keeps current/latched/reset at 0 across
 *      mode switches (where the engine re-registers the dvar at a new address).
 */

#include <cpuid.h>
#include <crt_externs.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

#define BO7_VSUB_VA       0x14579389aULL
#define BO7_DVAR_GATE_VA  0x1457938beULL
#define BO7_DVAR_HASH     0x03811d48755aad26ULL

static int is_cod25_process(void) {
    int *argcp = _NSGetArgc();
    char ***argvp = _NSGetArgv();
    if (!argcp || !argvp || !*argvp) return 0;
    int argc = *argcp;
    char **argv = *argvp;
    int matched = 0;
    for (int i = 0; i < argc && i < 8; i++) {
        if (!argv[i]) continue;
        if (strcasestr(argv[i], "codCrashHandler")) return 0;
        if (strcasestr(argv[i], "KronosLauncher")) return 0;
        if (strcasestr(argv[i], "cod25-cod.exe")) matched = 1;
    }
    return matched;
}

static int cpu_has_avx(void) {
    unsigned int eax = 0, ebx = 0, ecx = 0, edx = 0;
    if (!__get_cpuid(1, &eax, &ebx, &ecx, &edx)) return 0;
    /* OSXSAVE (bit 27) and AVX (bit 28) */
    if ((ecx & ((1u << 27) | (1u << 28))) != ((1u << 27) | (1u << 28))) return 0;
    uint32_t xcr0_lo = 0, xcr0_hi = 0;
    __asm__ volatile("xgetbv" : "=a"(xcr0_lo), "=d"(xcr0_hi) : "c"(0));
    return (xcr0_lo & 0x6u) == 0x6u;
}

static int rosetta_has_vsubss_bug(void) {
    if (!cpu_has_avx()) return 0;
    float buf[4] = { 623.3f, 0.0f, 0.0f, 0.0f };
    uint32_t out[4] = { 0, 0, 0, 0 };
    __asm__ volatile(
        "vxorps %%xmm2, %%xmm2, %%xmm2\n\t"
        "vxorps %%xmm0, %%xmm0, %%xmm0\n\t"
        "vcmpneqss %%xmm2, %%xmm0, %%xmm0\n\t"
        "vmovups (%1), %%xmm0\n\t"
        "vsubss %%xmm0, %%xmm0, %%xmm0\n\t"
        "vmovups %%xmm0, %0\n\t"
        : "=m"(out)
        : "r"(buf)
        : "xmm0", "xmm2"
    );
    return out[0] != 0u;
}

static int rmem(uint64_t addr, void *dst, size_t sz) {
    if (addr < 0x10000ULL || addr > 0x7fffffffffffULL) return 0;
    mach_vm_size_t got = 0;
    if (mach_vm_read_overwrite(mach_task_self(), addr, sz,
                               (mach_vm_address_t)dst, &got) != KERN_SUCCESS) {
        return 0;
    }
    return got == sz;
}

static int wmem(uint64_t addr, const void *src, size_t sz) {
    if (addr < 0x10000ULL || addr > 0x7fffffffffffULL) return 0;
    return mach_vm_write(mach_task_self(), addr, (vm_offset_t)src,
                         (mach_msg_type_number_t)sz) == KERN_SUCCESS;
}

static void *bo7_rosetta_audio_thread(void *arg) {
    (void)arg;
    int debug = 0;
    const char *dbg_env = getenv("BO7_AUDIO_DEBUG");
    if (dbg_env && dbg_env[0] == '1') debug = 1;

    /*
     * Wait up to 120s for cod25-cod.exe to finish unpacking .text, then
     * verify the exact instructions at SND_SetListener:
     *   0x14579389a: c5 fa 5c c0           vsubss xmm0, xmm0, xmm0
     *   0x1457938be: 48 8b 05 <disp32>     mov rax, [rip+disp32]
     *   0x1457938c5: 83 78 28 01           cmp dword ptr [rax+0x28], 1
     *   0x1457938c9: 0f 84                 je  <epilogue>
     */
    static const uint8_t sig_vsub[4] = { 0xc5, 0xfa, 0x5c, 0xc0 };
    static const uint8_t sig_mov[3]  = { 0x48, 0x8b, 0x05 };
    static const uint8_t sig_cmp[6]  = { 0x83, 0x78, 0x28, 0x01, 0x0f, 0x84 };

    uint8_t p_vsub[4];
    uint8_t p_gate[13];
    uint64_t dvar_global_va = 0;

    for (int t = 0; t < 480; t++) {
        usleep(250000);
        if (rmem(BO7_VSUB_VA, p_vsub, sizeof(p_vsub)) &&
            rmem(BO7_DVAR_GATE_VA, p_gate, sizeof(p_gate)) &&
            memcmp(p_vsub, sig_vsub, sizeof(sig_vsub)) == 0 &&
            memcmp(p_gate, sig_mov, sizeof(sig_mov)) == 0 &&
            memcmp(p_gate + 7, sig_cmp, sizeof(sig_cmp)) == 0) {
            int32_t disp32 = 0;
            memcpy(&disp32, p_gate + 3, 4);
            dvar_global_va = BO7_DVAR_GATE_VA + 7ULL + (int64_t)disp32;
            break;
        }
    }

    if (dvar_global_va == 0) return NULL;

    if (debug) {
        fprintf(stderr, "[bo7-rosetta-audio] Rosetta vsubss bug detected; guarding dvar global 0x%llx\n",
                (unsigned long long)dvar_global_va);
        fflush(stderr);
    }

    /*
     * Poll the dvar global pointer every 250 ms. Mode transitions (frontend ->
     * Zombies/MP/Campaign -> match) deregister and re-register this dvar at a
     * new pool address with default=1; keep current/latched/reset at 0 once
     * the exact hash and [min=0, max=1] invariants match.
     */
    for (;;) {
        uint64_t dv = 0;
        if (rmem(dvar_global_va, &dv, sizeof(dv)) &&
            dv > 0x100000000ULL && dv < 0x7fffffffffffULL) {
            uint32_t w[22];
            if (rmem(dv, w, sizeof(w))) {
                uint64_t hash = ((uint64_t)w[1] << 32) | (uint64_t)w[0];
                if (hash == BO7_DVAR_HASH && w[6] == 0u && w[7] == 1u) {
                    if (w[10] != 0u || w[14] != 0u || w[18] != 0u) {
                        uint32_t zero = 0u;
                        (void)wmem(dv + 0x28ULL, &zero, sizeof(zero));
                        (void)wmem(dv + 0x38ULL, &zero, sizeof(zero));
                        (void)wmem(dv + 0x48ULL, &zero, sizeof(zero));
                        if (debug) {
                            fprintf(stderr, "[bo7-rosetta-audio] cleared listener NaN-abort dvar 0x%llx\n",
                                    (unsigned long long)dv);
                            fflush(stderr);
                        }
                    }
                }
            }
        }
        usleep(250000);
    }
    return NULL;
}

__attribute__((constructor))
static void bo7_rosetta_audio_init(void) {
    if (!is_cod25_process()) return;
    if (!rosetta_has_vsubss_bug()) return;

    pthread_t th;
    if (pthread_create(&th, NULL, bo7_rosetta_audio_thread, NULL) == 0) {
        pthread_detach(th);
    }
}
