/*
 * Siliconium: Generic DX12 Rosetta 2 HINT_NOP (SIGILL) and D3DMetal timestamp
 * DIV/IDIV (SIGFPE) runtime interposer for x86_64 Wine + Apple GPTK 4.
 *
 * Strictly scoped via SIL_ROSETTA_NOP_EXE (comma-separated executable leaf names,
 * e.g. "Vanguard.exe"). Never activates in wineserver, sc.exe, bootstrapper,
 * CrashHandler, or any process not matching SIL_ROSETTA_NOP_EXE. No game files
 * or Windows system DLLs are modified.
 *
 * Fixes:
 *   1. Rosetta 2 HINT_NOP SIGILL interposer:
 *      Arxan-obfuscated DX12 titles (such as Call of Duty: Vanguard) execute
 *      register-form HINT_NOP encodings (0F 18..1F, 0F 0D) that Apple Rosetta 2
 *      rejects with SIGILL -> STATUS_ILLEGAL_INSTRUCTION. Interposing POSIX
 *      sigaction(SIGILL) advances RIP past HINT_NOP before Wine converts it to
 *      a Windows exception, while forwarding intentional UD2 (0F 0B) and
 *      privileged debug-register reads (0F 21) untouched to Wine.
 *
 *   2. D3DMetal timestamp DIV/IDIV SIGFPE interposer:
 *      Safely handles FPE_INTDIV on F6/F7 DIV/IDIV instructions if a driver
 *      reports a zero timestamp frequency.
 */

#include <crt_externs.h>
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/mman.h>
#include <sys/ucontext.h>
#include <unistd.h>

#define DYLD_INTERPOSE(_replacement, _replacee) \
    __attribute__((used)) static struct { \
        const void *replacement; \
        const void *replacee; \
    } _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)(unsigned long)&_replacement, \
        (const void *)(unsigned long)&_replacee \
    };

static struct sigaction g_wine_sigill;
static int g_have_wine_sigill = 0;
static struct sigaction g_wine_sigfpe;
static int g_have_wine_sigfpe = 0;
static int g_is_target = -1;

/* Generic lock-free hot HINT_NOP canonicalization (opt-in via SIL_ROSETTA_HOT_NOP=1):
 * Register-form `0F 1F C0..FF` (3-byte) and `[66|40..4F] 0F 1F C0..FF` (4-byte)
 * fault under Rosetta 2 on every execution. Changing ONLY the trailing ModRM byte
 * from `0xC0..0xFF` to `0x00` atomically in private RX+maxW pages yields canonical
 * `[prefix] 0F 1F 00` (architectural multi-byte NOP, no memory access) that Rosetta 2
 * translates natively with zero SIGILL overhead. Cold sites and all other opcodes
 * keep using the single-instruction SIGILL handler safely. */
#define SIL_NOP_SLOTS 2048u
#define SIL_NOP_THRESHOLD 6u

struct sil_nop_site {
    _Atomic uint64_t pc;
    _Atomic uint32_t form;
    _Atomic uint32_t hits;
};

static struct sil_nop_site g_nop_sites[SIL_NOP_SLOTS];
static _Atomic uint32_t g_hot_nop_enabled = 0;
static _Atomic uint64_t g_total_sigill_nops = 0;
static _Atomic uint32_t g_nop_stats_enabled = 0;

/* Redundant 4 KB RWX mprotect elision (disable via SIL_ROSETTA_RWX_ELIDE=0):
 * Arxan/offline integrity layers repeatedly call VirtualProtect(page, 0x1000, RWX)
 * on pages that are ALREADY PROT_READ|PROT_WRITE|PROT_EXEC (~25,000+ times/sec),
 * triggering costly Rosetta 2 JIT cache flushes and vm_map write locks. Caching
 * pages known to hold RWX and invalidating on any non-RWX mprotect/mmap/munmap
 * elides 99%+ of redundant syscalls safely. */
#define SIL_RWX_SLOTS 16384u
static _Atomic uint64_t g_rwx_pages[SIL_RWX_SLOTS];
static _Atomic uint32_t g_rwx_elide_enabled = 1;
static _Atomic uint64_t g_rwx_elided_count = 0;

static int is_target_process(void);

static inline uint32_t rwx_slot(uint64_t pg)
{
    return (uint32_t)(((pg >> 12) * 2654435761ULL) & (SIL_RWX_SLOTS - 1));
}

static void rwx_invalidate_range(void *addr, size_t len)
{
    uint64_t start = (uint64_t)(uintptr_t)addr & ~0xFFFULL;
    uint64_t end = ((uint64_t)(uintptr_t)addr + (uint64_t)len + 0xFFFULL) & ~0xFFFULL;
    if (end <= start) return;
    if ((end - start) > (64ULL * 1024ULL * 1024ULL)) {
        for (uint32_t i = 0; i < SIL_RWX_SLOTS; ++i) {
            atomic_store_explicit(&g_rwx_pages[i], 0, memory_order_relaxed);
        }
        return;
    }
    for (uint64_t pg = start; pg < end; pg += 0x1000ULL) {
        uint32_t idx = rwx_slot(pg);
        if (atomic_load_explicit(&g_rwx_pages[idx], memory_order_relaxed) == pg) {
            atomic_store_explicit(&g_rwx_pages[idx], 0, memory_order_relaxed);
        }
    }
}

static int sil_rosetta_mprotect(void *addr, size_t len, int prot)
{
    if (is_target_process() && atomic_load_explicit(&g_rwx_elide_enabled, memory_order_relaxed)) {
        uint64_t a = (uint64_t)(uintptr_t)addr;
        if (len == 0x1000 && prot == (PROT_READ | PROT_WRITE | PROT_EXEC) && (a & 0xFFFULL) == 0) {
            uint32_t idx = rwx_slot(a);
            if (atomic_load_explicit(&g_rwx_pages[idx], memory_order_acquire) == a) {
                atomic_fetch_add_explicit(&g_rwx_elided_count, 1, memory_order_relaxed);
                return 0;
            }
            int rc = mprotect(addr, len, prot);
            if (rc == 0) {
                atomic_store_explicit(&g_rwx_pages[idx], a, memory_order_release);
            }
            return rc;
        }
        rwx_invalidate_range(addr, len);
    }
    return mprotect(addr, len, prot);
}

static int sil_rosetta_munmap(void *addr, size_t len)
{
    if (is_target_process()) rwx_invalidate_range(addr, len);
    return munmap(addr, len);
}

static void *sil_rosetta_mmap(void *addr, size_t len, int prot, int flags, int fd, off_t off)
{
    void *res = mmap(addr, len, prot, flags, fd, off);
    if (res != MAP_FAILED && is_target_process()) rwx_invalidate_range(res, len);
    return res;
}

DYLD_INTERPOSE(sil_rosetta_mprotect, mprotect)
DYLD_INTERPOSE(sil_rosetta_munmap, munmap)
DYLD_INTERPOSE(sil_rosetta_mmap, mmap)

static const char *path_leaf(const char *s)
{
    const char *leaf = s;
    for (const char *p = s; *p; p++) {
        if (*p == '/' || *p == '\\') leaf = p + 1;
    }
    return leaf;
}

static int leaf_matches_allowlist(const char *leaf, const char *allow)
{
    if (!leaf || !*leaf || !allow || !*allow) return 0;
    const char *p = allow;
    while (*p) {
        while (*p == ',' || *p == ' ' || *p == '\t') p++;
        const char *start = p;
        while (*p && *p != ',') p++;
        size_t len = (size_t)(p - start);
        while (len > 0 && (start[len - 1] == ' ' || start[len - 1] == '\t')) len--;
        if (len > 0 && strlen(leaf) == len && strncasecmp(leaf, start, len) == 0) {
            return 1;
        }
        if (*p == ',') p++;
    }
    return 0;
}

static int is_target_process(void)
{
    if (g_is_target >= 0) return g_is_target;
    const char *allow = getenv("SIL_ROSETTA_NOP_EXE");
    if (!allow || !*allow) {
        g_is_target = 0;
        return 0;
    }
    int *argcp = _NSGetArgc();
    char ***argvp = _NSGetArgv();
    if (!argcp || !argvp || !*argvp) {
        g_is_target = 0;
        return 0;
    }
    int argc = *argcp;
    char **argv = *argvp;
    int matched = 0;
    for (int i = 0; i < argc && i < 12; i++) {
        if (!argv[i]) continue;
        const char *leaf = path_leaf(argv[i]);
        if (strcasestr(leaf, "CrashHandler") || strcasestr(leaf, "bootstrapper") ||
            strcasestr(leaf, "CrashLogsGenerator")) {
            g_is_target = 0;
            return 0;
        }
        if (leaf_matches_allowlist(leaf, allow)) {
            matched = 1;
        }
    }
    g_is_target = matched;
    return matched;
}

/* Decode x86-64 ModRM + optional SIB + displacement starting at p[i] within max_len. */
static int decode_modrm(const uint8_t *p, int i, int max_len)
{
    if (i >= max_len) return 0;
    uint8_t modrm = p[i++];
    uint8_t mod = (modrm >> 6) & 3;
    uint8_t rm  = modrm & 7;
    if (mod == 3) return i;
    if (rm == 4) {
        if (i >= max_len) return 0;
        uint8_t sib = p[i++];
        if (mod == 0 && (sib & 7) == 5) i += 4;
    } else if (mod == 0 && rm == 5) {
        i += 4;
    }
    if (mod == 1) i += 1;
    else if (mod == 2) i += 4;
    return (i <= max_len) ? i : 0;
}

static int safe_read(uint64_t addr, void *dst, size_t sz)
{
    mach_vm_size_t got = 0;
    return mach_vm_read_overwrite(mach_task_self(), addr, sz,
                                  (mach_vm_address_t)dst, &got) == KERN_SUCCESS && got == sz;
}

static int safe_read_insn(uint64_t rip, uint8_t buf[16])
{
    if (safe_read(rip, buf, 16)) return 16;
    size_t to_page_end = (size_t)(0x1000ULL - (rip & 0xFFFULL));
    if (to_page_end > 16) to_page_end = 16;
    if (to_page_end > 0 && safe_read(rip, buf, to_page_end)) return (int)to_page_end;
    return 0;
}

static int hint_nop_len(const uint8_t *p, int max_len)
{
    int i = 0;
    while (i < 6 && i < max_len) {
        uint8_t b = p[i];
        if (b == 0x66 || b == 0x67 || b == 0x2E || b == 0x3E ||
            b == 0x26 || b == 0x36 || b == 0x64 || b == 0x65 ||
            b == 0xF2 || b == 0xF3 || b == 0xF0) {
            i++;
            continue;
        }
        break;
    }
    if (i < max_len && (p[i] & 0xF0) == 0x40) i++;
    if (i + 2 >= max_len) return 0;
    if (p[i] != 0x0F) return 0;
    uint8_t op = p[i + 1];
    if ((op >= 0x18 && op <= 0x1F) || op == 0x0D) {
        return decode_modrm(p, i + 2, max_len);
    }
    return 0;
}

static int div_idiv_len(const uint8_t *p, int max_len, int *op_kind)
{
    int i = 0, has_66 = 0, has_rex_w = 0;
    while (i < 4 && i < max_len) {
        uint8_t b = p[i];
        if (b == 0x66) {
            has_66 = 1;
            i++;
        } else if (b == 0x67 || b == 0x2E || b == 0x3E ||
                   b == 0x26 || b == 0x36 || b == 0x64 || b == 0x65) {
            i++;
        } else {
            break;
        }
    }
    if (i < max_len && (p[i] & 0xF0) == 0x40) {
        if (p[i] & 0x08) has_rex_w = 1;
        i++;
    }
    if (i + 1 >= max_len) return 0;
    uint8_t op = p[i];
    if (op != 0xF6 && op != 0xF7) return 0;
    uint8_t modrm = p[i + 1];
    uint8_t reg = (modrm >> 3) & 7;
    if (reg != 6 && reg != 7) return 0;
    if (op == 0xF6) *op_kind = 1;
    else if (has_66 && !has_rex_w) *op_kind = 2;
    else *op_kind = 3;
    return decode_modrm(p, i + 1, max_len);
}

static uint32_t canonicalizable_nop_form(const uint8_t *p, int len)
{
    if (len != 3 && len != 4) return 0;
    uint32_t prefix = 0;
    if (len == 4) {
        if (*p != 0x66 && (*p & 0xF0) != 0x40) return 0;
        prefix = *p++;
    }
    if (p[0] != 0x0F || p[1] != 0x1F || (p[2] & 0xC0) != 0xC0) return 0;
    return (prefix << 24) | 0x000F1F00u | p[2];
}

static void record_hot_nop(uint64_t pc, const uint8_t *insn, int len)
{
    atomic_fetch_add_explicit(&g_total_sigill_nops, 1, memory_order_relaxed);
    if (!atomic_load_explicit(&g_hot_nop_enabled, memory_order_relaxed)) return;
    uint32_t form = canonicalizable_nop_form(insn, len);
    if (!form) return;
    unsigned first = (unsigned)((pc * 2654435761ULL) >> 21);
    for (unsigned j = 0; j < 4; ++j) {
        struct sil_nop_site *site = &g_nop_sites[(first + j) & (SIL_NOP_SLOTS - 1)];
        uint64_t old = atomic_load_explicit(&site->pc, memory_order_relaxed);
        if (!old) {
            if (atomic_compare_exchange_strong_explicit(&site->pc, &old, pc,
                                                        memory_order_relaxed,
                                                        memory_order_relaxed)) {
                atomic_store_explicit(&site->form, form, memory_order_release);
                old = pc;
            }
        }
        if (old != pc) continue;
        atomic_fetch_add_explicit(&site->hits, 1, memory_order_release);
        break;
    }
}

static int private_rx_page(mach_vm_address_t page, vm_region_basic_info_data_64_t *info)
{
    mach_vm_address_t start = page;
    mach_vm_size_t size = 0;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t obj = MACH_PORT_NULL;
    kern_return_t kr = mach_vm_region(mach_task_self(), &start, &size, VM_REGION_BASIC_INFO_64,
                                      (vm_region_info_t)info, &count, &obj);
    if (obj) mach_port_deallocate(mach_task_self(), obj);
    return kr == KERN_SUCCESS && start <= page && start + size >= page + vm_page_size && !info->shared;
}

static int restore_page_prot(mach_vm_address_t page, vm_prot_t prot)
{
    for (unsigned i = 0; i < 3; ++i) {
        if (mach_vm_protect(mach_task_self(), page, vm_page_size, FALSE, prot) == KERN_SUCCESS)
            return 1;
        vm_region_basic_info_data_64_t cur;
        if (!private_rx_page(page, &cur)) break;
        if (cur.protection == prot) return 1;
        if (cur.protection != (prot | VM_PROT_WRITE)) break;
    }
    return 0;
}

static int normalize_hot_nop(uint64_t pc, uint32_t form)
{
    /* Strictly 3-byte `0F 1F C0..C7` -> `0F 1F 00` single-byte atomic CAS on private RX
     * pages only (opt-in via SIL_ROSETTA_HOT_NOP=1; disabled by default to avoid
     * interfering with Arxan .text integrity checks such as Vanguard exit code 9). */
    if ((form >> 24) != 0) return 0;
    const int len = 3;
    const mach_vm_size_t psz = vm_page_size;
    const mach_vm_address_t page = pc & ~(psz - 1);
    if (pc + (uint64_t)len > page + psz) return 0;
    vm_region_basic_info_data_64_t info;
    if (!private_rx_page(page, &info) ||
        info.protection != (VM_PROT_READ | VM_PROT_EXECUTE) ||
        !(info.max_protection & VM_PROT_WRITE)) {
        return 0;
    }
    uint8_t bytes[4];
    if (!safe_read(pc, bytes, (size_t)len) || canonicalizable_nop_form(bytes, len) != form) {
        return 0;
    }
    if (mach_vm_protect(mach_task_self(), page, psz, FALSE,
                        info.protection | VM_PROT_COPY | VM_PROT_WRITE) != KERN_SUCCESS) {
        return 0;
    }
    uint8_t expected = (uint8_t)(form & 0xFFu);
    int changed = safe_read(pc, bytes, (size_t)len) &&
                  canonicalizable_nop_form(bytes, len) == form &&
                  __atomic_compare_exchange_n((uint8_t *)(uintptr_t)(pc + 2),
                                              &expected, 0x00u, 0,
                                              __ATOMIC_SEQ_CST, __ATOMIC_RELAXED);
    if (changed) {
        sys_icache_invalidate((void *)(uintptr_t)pc, (size_t)len);
    }
    if (!restore_page_prot(page, info.protection)) return -1;
    return changed;
}

static void *hot_nop_worker(void *unused)
{
    (void)unused;
    unsigned char tried[SIL_NOP_SLOTS] = {0};
    unsigned attempts = 0, normalized = 0, ticks = 0;
    uint64_t prev_total = 0;
    while (1) {
        usleep(250000);
        ticks++;
        if (atomic_load_explicit(&g_hot_nop_enabled, memory_order_relaxed) && attempts < 512) {
            unsigned before = normalized;
            for (unsigned i = 0; i < SIL_NOP_SLOTS && attempts < 512; ++i) {
                struct sil_nop_site *site = &g_nop_sites[i];
                if (tried[i] || !atomic_load_explicit(&site->hits, memory_order_relaxed)) continue;
                uint32_t hits = atomic_exchange_explicit(&site->hits, 0, memory_order_acquire);
                if (hits < SIL_NOP_THRESHOLD) continue;
                uint64_t pc = atomic_load_explicit(&site->pc, memory_order_relaxed);
                uint32_t form = atomic_load_explicit(&site->form, memory_order_acquire);
                if (!pc || !form) continue;
                ++attempts;
                tried[i] = 1;
                int res = normalize_hot_nop(pc, form);
                if (res < 0) {
                    fprintf(stderr, "[dx12-rosetta-nop] failed to restore RX page prot; reverting to SIGILL fallback\n");
                    atomic_store_explicit(&g_hot_nop_enabled, 0, memory_order_relaxed);
                    break;
                }
                normalized += (unsigned)res;
            }
            if (normalized > before) {
                fprintf(stderr, "[dx12-rosetta-nop] canonicalized %u hot HINT_NOPs (%u total)\n",
                        normalized - before, normalized);
                fflush(stderr);
            }
        }
        if (atomic_load_explicit(&g_nop_stats_enabled, memory_order_relaxed) && (ticks % 8) == 0) {
            uint64_t cur = atomic_load_explicit(&g_total_sigill_nops, memory_order_relaxed);
            if (cur != prev_total) {
                fprintf(stderr, "[dx12-rosetta-nop] stats: +%llu SIGILL HINT_NOPs in 2s (total=%llu, normalized=%u)\n",
                        (unsigned long long)(cur - prev_total), (unsigned long long)cur, normalized);
                fflush(stderr);
                prev_total = cur;
            }
        }
        if (!atomic_load_explicit(&g_hot_nop_enabled, memory_order_relaxed) &&
            !atomic_load_explicit(&g_nop_stats_enabled, memory_order_relaxed)) {
            break;
        }
    }
    return NULL;
}

static void sil_rosetta_sig_handler(int sig, siginfo_t *info, void *uctx)
{
    ucontext_t *uc = (ucontext_t *)uctx;
    if (uc && uc->uc_mcontext) {
        uint64_t rip = uc->uc_mcontext->__ss.__rip;
        if (sig == SIGILL && rip >= 0x10000ULL && rip < 0x7fffffffffffULL) {
            uint8_t insn[16];
            int avail = safe_read_insn(rip, insn);
            int len = avail > 0 ? hint_nop_len(insn, avail) : 0;
            if (len > 0) {
                record_hot_nop(rip, insn, len);
                uc->uc_mcontext->__ss.__rip = rip + (uint64_t)len;
                return;
            }
        } else if (sig == SIGFPE && info && info->si_code == FPE_INTDIV &&
                   rip >= 0x10000ULL && rip < 0x7fffffffffffULL) {
            uint8_t insn[16];
            int avail = safe_read_insn(rip, insn);
            int op_kind = 0;
            int len = avail > 0 ? div_idiv_len(insn, avail, &op_kind) : 0;
            if (len > 0) {
                if (op_kind == 1) {
                    uc->uc_mcontext->__ss.__rax &= ~0xFFFFULL;
                } else if (op_kind == 2) {
                    uc->uc_mcontext->__ss.__rax &= ~0xFFFFULL;
                    uc->uc_mcontext->__ss.__rdx &= ~0xFFFFULL;
                } else {
                    uc->uc_mcontext->__ss.__rax = 0;
                    uc->uc_mcontext->__ss.__rdx = 0;
                }
                uc->uc_mcontext->__ss.__rip = rip + (uint64_t)len;
                return;
            }
        }
    }

    struct sigaction *prev = (sig == SIGILL)
        ? (g_have_wine_sigill ? &g_wine_sigill : NULL)
        : (g_have_wine_sigfpe ? &g_wine_sigfpe : NULL);
    if (prev) {
        if ((prev->sa_flags & SA_SIGINFO) && prev->sa_sigaction) {
            prev->sa_sigaction(sig, info, uctx);
            return;
        }
        if (!(prev->sa_flags & SA_SIGINFO)) {
            if (prev->sa_handler == SIG_IGN) {
                return;
            }
            if (prev->sa_handler != SIG_DFL) {
                prev->sa_handler(sig);
                return;
            }
        }
    }
    struct sigaction dfl;
    memset(&dfl, 0, sizeof(dfl));
    dfl.sa_handler = SIG_DFL;
    sigaction(sig, &dfl, NULL);
    sigset_t unblock;
    sigemptyset(&unblock);
    sigaddset(&unblock, sig);
    pthread_sigmask(SIG_UNBLOCK, &unblock, NULL);
    raise(sig);
}

static int sil_rosetta_sigaction(int sig, const struct sigaction *act, struct sigaction *oact)
{
    if ((sig == SIGILL || sig == SIGFPE) && is_target_process()) {
        struct sigaction *slot = (sig == SIGILL) ? &g_wine_sigill : &g_wine_sigfpe;
        int *have = (sig == SIGILL) ? &g_have_wine_sigill : &g_have_wine_sigfpe;
        if (!act) {
            if (oact && *have) {
                *oact = *slot;
                return 0;
            }
            return sigaction(sig, NULL, oact);
        }
        if (act->sa_sigaction != sil_rosetta_sig_handler) {
            struct sigaction prev_saved = *slot;
            int had_prev = *have;
            *slot = *act;
            *have = 1;
            struct sigaction ours = *act;
            ours.sa_sigaction = sil_rosetta_sig_handler;
            ours.sa_flags |= SA_SIGINFO;
            int rc = sigaction(sig, &ours, oact);
            if (rc != 0) {
                *slot = prev_saved;
                *have = had_prev;
                return rc;
            }
            if (oact && had_prev) {
                *oact = prev_saved;
            }
            return 0;
        }
    }
    return sigaction(sig, act, oact);
}

DYLD_INTERPOSE(sil_rosetta_sigaction, sigaction)

__attribute__((constructor))
static void sil_rosetta_nop_init(void)
{
    if (!is_target_process()) return;
    const char *hot = getenv("SIL_ROSETTA_HOT_NOP");
    const char *stats = getenv("SIL_ROSETTA_NOP_STATS");
    const char *elide = getenv("SIL_ROSETTA_RWX_ELIDE");
    int want_hot = (hot && hot[0] == '1' && hot[1] == '\0');
    int want_stats = (stats && stats[0] == '1' && stats[1] == '\0');
    int want_elide = !(elide && elide[0] == '0' && elide[1] == '\0');
    atomic_store_explicit(&g_rwx_elide_enabled, (uint32_t)want_elide, memory_order_relaxed);
    if (want_hot) atomic_store_explicit(&g_hot_nop_enabled, 1, memory_order_relaxed);
    if (want_stats) atomic_store_explicit(&g_nop_stats_enabled, 1, memory_order_relaxed);
    if (want_hot || want_stats) {
        pthread_t th;
        if (pthread_create(&th, NULL, hot_nop_worker, NULL) == 0) {
            pthread_detach(th);
        }
    }
    fprintf(stderr, "[dx12-rosetta-nop] armed HINT_NOP/SIGFPE interposer (SIL_ROSETTA_NOP_EXE=%s hot=%d rwx_elide=%d)\n",
            getenv("SIL_ROSETTA_NOP_EXE") ? getenv("SIL_ROSETTA_NOP_EXE") : "", want_hot, want_elide);
}
