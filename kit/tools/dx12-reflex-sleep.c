/*
 * Siliconium: Standalone DX12 / D3DMetal NvAPI Reflex Sleep + Post-Present1
 * Tail-Pacing interposer (ARM64 CrossArchitecture + x86_64 Rosetta 2).
 *
 * Apple GPTK 4.0b4 D3DMetal.framework stubs NvAPI_D3D_SetSleepMode (validates
 * version == 0x1002c and discards minimumIntervalUs), NvAPI_D3D_GetSleepStatus
 * (always zeroes bLowLatencyMode), and NvAPI_D3D_Sleep (returns NVAPI_OK
 * immediately). Games that rely on Reflex sleep for MaxFpsInGame / MaxFpsInMenu
 * / MaxFpsOutOfFocus therefore run uncapped (200-250+ FPS in menus and while
 * Cmd+Tab unfocused).
 *
 * Design:
 *   - Strictly process-scoped to an exact executable leaf allowlist
 *     (SIL_REFLEX_EXE if set, else sp24-cod.exe, BlackOpsColdWar.exe,
 *     ModernWarfare.exe, cod25-cod.exe, sp26-cod.exe), rejecting crash
 *     handlers, launchers, and Wine helpers.
 *   - Master kill switch: SIL_REFLEX_SLEEP=0 exits constructor immediately.
 *   - Per-title opt-out env vars: BO6_REFLEX_SLEEP=0, COLDWAR_REFLEX_SLEEP=0,
 *     MW19_REFLEX_SLEEP=0, IW8MOD_REFLEX_SLEEP=0, BO7_REFLEX_SLEEP=0,
 *     MW4_REFLEX_SLEEP=0.
 *   - Pure static W^X trampolines in dx12-reflex-sleep-{arm64,x86_64}.S
 *     (zero mmap, zero MAP_JIT). Exact opcode verification fails closed on
 *     non-stub / future GPTK builds and guards against double-patching.
 *   - Post-DXGISwapChain::Present1 tail pacing submits the rendered frame to
 *     Metal first (zero added input-to-photon latency, zero swapchain locks
 *     held during sleep), skips DXGI_PRESENT_TEST (flags & 1), wakes in
 *     <= 8 ms when minimumIntervalUs drops, yields for 500 ms whenever
 *     NvAPI_D3D_Sleep fires directly (zero double-sleep), and yields for
 *     500 ms whenever Metal 3/4 DLSS Frame Generation
 *     (ngx::FrameGenerator{,MPL}::Evaluate) is active so FG output is never
 *     half-capped.
 *   - Optional CoreAudio eCapture Direct Scanout guard (suppresses unused mic
 *     capture so macOS does not show the orange mic privacy dot that demotes
 *     fullscreen Metal 4 from Direct to Composited):
 *       * SP-only MW4 (sp26-cod.exe): suppressed by default; set
 *         MW4_MIC_CAPTURE=1 to restore microphone capture.
 *       * BO7 (cod25-cod.exe): microphone stays ON by default for multiplayer
 *         voice chat; opt-in suppression via BO7_MIC_CAPTURE=0.
 *       * Other titles (BO6, Cold War, MW19/IW8-Mod): untouched here (owned
 *         by their dedicated shims).
 *     Hooks winecoreaudio.so ___wine_unix_call_funcs (slot 4 on Wine 12 arm64,
 *     slot 3 on Wine 11 x86_64) after exact opcode verification, failing closed
 *     on any mismatch and leaving eRender playback completely untouched.
 */

#include <crt_externs.h>
#include <dlfcn.h>
#include <errno.h>
#include <libkern/OSCacheControl.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>

/* Exported sentinel so sibling shims can detect active standalone Reflex hook. */
int sil_dx12_reflex_sleep_active = 0;

typedef struct {
    uint32_t version;               /* +0x00: 0x1002c (MAKE_NVAPI_VERSION(44, 1)) */
    uint8_t  bLowLatencyMode;       /* +0x04 */
    uint8_t  bLowLatencyBoost;      /* +0x05 */
    uint8_t  pad0[2];               /* +0x06 */
    uint32_t minimumIntervalUs;     /* +0x08 */
    uint8_t  bUseMarkersToOptimize; /* +0x0c */
    uint8_t  rsvd[31];              /* +0x0d..0x2b */
} NvSetSleepModeParamsV1;

typedef struct {
    uint32_t version;               /* +0x00: 0x10088 (MAKE_NVAPI_VERSION(136, 1)) */
    uint8_t  bLowLatencyMode;       /* +0x04 */
    uint8_t  bFsVrr;                /* +0x05 */
    uint8_t  bCplVsyncOn;           /* +0x06 */
    uint8_t  pad0;                  /* +0x07 */
    uint32_t sleepIntervalUs;       /* +0x08 (zeroed by Apple's stub) */
    uint8_t  rsvd0;                 /* +0x0c (zeroed by Apple's stub) */
    uint8_t  rsvd[123];             /* +0x0d..0x87 */
} NvGetSleepStatusParamsV1;

_Static_assert(sizeof(NvSetSleepModeParamsV1) == 0x2c, "NV_SET_SLEEP_MODE_PARAMS_V1 size");
_Static_assert(__builtin_offsetof(NvSetSleepModeParamsV1, bLowLatencyMode) == 4, "bLowLatencyMode offset");
_Static_assert(__builtin_offsetof(NvSetSleepModeParamsV1, bLowLatencyBoost) == 5, "bLowLatencyBoost offset");
_Static_assert(__builtin_offsetof(NvSetSleepModeParamsV1, minimumIntervalUs) == 8, "minimumIntervalUs offset");

_Static_assert(sizeof(NvGetSleepStatusParamsV1) == 0x88, "NV_GET_SLEEP_STATUS_PARAMS_V1 size");
_Static_assert(__builtin_offsetof(NvGetSleepStatusParamsV1, bLowLatencyMode) == 4, "GetSleepStatus bLowLatencyMode offset");
_Static_assert(__builtin_offsetof(NvGetSleepStatusParamsV1, bFsVrr) == 5, "GetSleepStatus bFsVrr offset");
_Static_assert(__builtin_offsetof(NvGetSleepStatusParamsV1, bCplVsyncOn) == 6, "GetSleepStatus bCplVsyncOn offset");
_Static_assert(__builtin_offsetof(NvGetSleepStatusParamsV1, sleepIntervalUs) == 8, "GetSleepStatus +0x8 offset");
_Static_assert(__builtin_offsetof(NvGetSleepStatusParamsV1, rsvd0) == 12, "GetSleepStatus +0xc offset");

#define DX12_NV_SET_SLEEP_MODE_PARAMS_VER1   0x1002cU
#define DX12_NV_GET_SLEEP_STATUS_PARAMS_VER1 0x10088U
#define DX12_REFLEX_MAX_INTERVAL_US          1000000U     /* >= 1 FPS safety floor */
#define DX12_REFLEX_SLEEP_CHUNK_NS           8000000ULL   /* <= 8 ms instant Cmd+Tab wakeup */
#define DX12_REFLEX_YIELD_WINDOW_NS          500000000ULL /* 500 ms yield to Sleep or Metal FG */
#define DX12_FG_OOF_THRESH_US                50000U       /* <= 20 FPS out-of-focus cap */
#define DX12_FG_HIATUS_FALLBACK_NS           1000000000ULL /* >= 1000 ms fallback hiatus */
#define DX12_FG_DRAIN_COOLDOWN_NS            1000000000ULL /* >= 1000 ms drain cooldown */
#define DX12_FG_DRAIN_DURATION_NS            100000000ULL  /* 100 ms evalWorker pipeline drain */
#define DX12_FG_DRAIN_CHUNK_NS               10000000ULL   /* 10 ms interruptible chunks */

#if defined(__aarch64__)
extern void dx12_nvapi_set_sleep_mode_tramp(void);
extern void dx12_nvapi_get_sleep_status_tramp(void);
extern void dx12_nvapi_sleep_tramp(void);
extern void dx12_present1_tramp(void);
extern void dx12_fg_mpl_tramp(void);
extern void dx12_fg_mtl_tramp(void);
#elif defined(__x86_64__)
extern void dx12_nvapi_qi_tramp(void);
extern void dx12_present1_tramp(void);
extern void dx12_fg_mpl_tramp(void);
extern void dx12_fg_mtl_tramp(void);
__attribute__((visibility("hidden"))) uint64_t g_dx12_orig_qi_resume = 0;
#else
#error "Unsupported architecture for dx12-reflex-sleep"
#endif

__attribute__((visibility("hidden"))) uint64_t g_dx12_orig_present1_resume = 0;
__attribute__((visibility("hidden"))) uint64_t g_dx12_orig_fg_mpl_resume = 0;
__attribute__((visibility("hidden"))) uint64_t g_dx12_orig_fg_mtl_resume = 0;

typedef unsigned int (*wine_unix_call_fn)(void *args);

typedef struct {
    uint32_t flow;        /* 0 = eRender, 1 = eCapture */
    uint32_t pad;
    void    *endpoints;
    uint32_t size;
    uint32_t result;      /* HRESULT */
    uint32_t num;
    uint32_t default_idx;
} WineCaEndpointIdsParams;

static int                   g_debug_enabled = 0;
static int                   g_fg_recovery_enabled = 1;
static atomic_int            g_patched = 0;
static int                   g_mic_suppress = 0;
static int                   g_mic_is_bo7 = 0;
static int                   g_mic_forced_off = 0;
static atomic_int            g_ca_mic_patched = 0;
static wine_unix_call_fn     g_orig_ca_get_endpoint_ids = NULL;
static atomic_uint           g_reflex_min_interval_us = 0;
static atomic_uint           g_reflex_low_latency = 0;
static atomic_uint_least64_t g_reflex_next_wake_ns = 0;
static atomic_uint_least64_t g_reflex_last_sleep_ns = 0;
static atomic_uint_least64_t g_reflex_last_fg_ns = 0;
static atomic_int            g_reflex_get_status_last = -1;
static atomic_uint           g_reflex_sleep_logged = 0;
static atomic_uint           g_reflex_sleep_paced_logged = 0;
static atomic_uint           g_reflex_present_paced_logged = 0;
static atomic_uint           g_reflex_fg_logged = 0;

/* Automatic FG focus-return pipeline drain state */
static atomic_uintptr_t      g_ds_focus_gen_ptr = 0;
static atomic_int            g_ds_focus_gen_probed = 0;
static atomic_uint_least64_t g_fg_last_seen_focus_gen = 0;
static atomic_uint           g_fg_focus_drain_pending = 0;
static atomic_uint_least64_t g_fg_last_drain_ns = 0;

/* Diagnostic telemetry (locked & active ONLY when g_debug_enabled != 0) */
static os_unfair_lock        g_dbg_lock = OS_UNFAIR_LOCK_INIT;
static uint64_t              g_dbg_last_present_ns = 0;
static uint64_t              g_dbg_last_eval_ns = 0;
static uint64_t              g_dbg_window_start_ns = 0;
static uint32_t              g_dbg_present_cnt = 0;
static uint32_t              g_dbg_present_short_cnt = 0;
static uint64_t              g_dbg_present_sum_us = 0;
static uint64_t              g_dbg_present_min_us = UINT64_MAX;
static uint64_t              g_dbg_present_max_us = 0;
static uint32_t              g_dbg_eval_cnt = 0;
static uint64_t              g_dbg_eval_sum_us = 0;
static uint64_t              g_dbg_eval_max_us = 0;
static uint32_t              g_dbg_trace_presents = 0;
static uint32_t              g_dbg_trace_evals = 0;

int32_t dx12_nvapi_set_sleep_mode_c(void *dev, const void *params_ptr);
int32_t dx12_nvapi_get_sleep_status_c(void *dev, void *params_ptr);
int32_t dx12_nvapi_sleep_c(void *dev);
void    dx12_reflex_present_tail_c(void);
void    dx12_reflex_note_fg_c(void);

/* --- Strict executable leaf scoping & per-title opt-outs --- */
static const char *path_leaf(const char *s)
{
    const char *leaf = s;
    for (const char *p = s; *p; p++) {
        if (*p == '/' || *p == '\\') leaf = p + 1;
    }
    return leaf;
}

static int env_is_zero(const char *name)
{
    const char *v = getenv(name);
    return (v && v[0] == '0' && v[1] == '\0');
}

static int match_csv_leaf(const char *csv, const char *leaf)
{
    if (!csv || !csv[0] || !leaf || !leaf[0]) return 0;
    const char *p = csv;
    while (*p) {
        while (*p == ' ' || *p == ',') p++;
        if (!*p) break;
        const char *start = p;
        while (*p && *p != ',') p++;
        const char *end = p;
        while (end > start && end[-1] == ' ') end--;
        size_t len = (size_t)(end - start);
        if (len > 0 && strlen(leaf) == len && strncasecmp(start, leaf, len) == 0) {
            return 1;
        }
    }
    return 0;
}

static int is_disallowed_helper(const char *arg)
{
    const char *leaf = path_leaf(arg);
    return (strcasestr(leaf, "codCrashHandler") ||
            strcasestr(leaf, "bootstrapperCrashHandler") ||
            strcasestr(leaf, "CrashHandler") ||
            strcasestr(leaf, "ReportCodBug") ||
            strcasestr(leaf, "bootstrapper") ||
            strcasestr(leaf, "KronosLauncher") ||
            strcasestr(leaf, "MW4DialogueKeys") ||
            strcasestr(leaf, "T9ModManager") ||
            strcasestr(leaf, "mw19-settings-guard") ||
            strcasestr(leaf, "winedevice") ||
            strcasestr(leaf, "wineboot") ||
            strcasestr(leaf, "services.exe") ||
            strcasestr(leaf, "regedit") ||
            strcasestr(leaf, "sc.exe") ||
            strcasestr(leaf, "conhost") ||
            strcasestr(leaf, "WerFault") ||
            strcasestr(leaf, "explorer.exe") ||
            strcasestr(leaf, "tasklist") ||
            strcasestr(leaf, "winedbg") ||
            strcasestr(leaf, "wineserver") ||
            strcasestr(leaf, "cmd.exe") ||
            strcasestr(leaf, "start.exe") ||
            strcasestr(leaf, "rundll32.exe") ||
            strcasecmp(leaf, "cmd") == 0 ||
            strcasecmp(leaf, "start") == 0 ||
            strcasecmp(leaf, "rundll32") == 0 ||
            strcasestr(leaf, "msiexec") ||
            strcasestr(leaf, "winecfg") ||
            strcasestr(leaf, "winepath") ||
            strcasestr(leaf, "winemenubuilder") ||
            strcasestr(leaf, "plugplay") ||
            strcasestr(leaf, "rpcss") ||
            strcasestr(leaf, "svchost") ||
            strcasestr(leaf, "tabtip")) ? 1 : 0;
}

static int is_title_opted_out(const char *leaf)
{
    if (strcasecmp(leaf, "sp24-cod.exe") == 0) {
        return env_is_zero("BO6_REFLEX_SLEEP");
    }
    if (strcasecmp(leaf, "BlackOpsColdWar.exe") == 0) {
        return env_is_zero("COLDWAR_REFLEX_SLEEP");
    }
    if (strcasecmp(leaf, "ModernWarfare.exe") == 0) {
        const char *app = getenv("SIL_REFLEX_APP");
        if (app && strcasecmp(app, "mw19") == 0) {
            return env_is_zero("MW19_REFLEX_SLEEP");
        }
        if (app && strcasecmp(app, "iw8mod") == 0) {
            return env_is_zero("IW8MOD_REFLEX_SLEEP");
        }
        return env_is_zero("MW19_REFLEX_SLEEP") || env_is_zero("IW8MOD_REFLEX_SLEEP");
    }
    if (strcasecmp(leaf, "cod25-cod.exe") == 0) {
        return env_is_zero("BO7_REFLEX_SLEEP");
    }
    if (strcasecmp(leaf, "sp26-cod.exe") == 0) {
        return env_is_zero("MW4_REFLEX_SLEEP");
    }
    return 0;
}

static const char *find_matched_leaf(void)
{
    int *argcp = _NSGetArgc();
    char ***argvp = _NSGetArgv();
    if (!argcp || !argvp || !*argvp) return NULL;

    int argc = *argcp;
    char **argv = *argvp;
    const char *custom_exe = getenv("SIL_REFLEX_EXE");
    const char *matched_leaf = NULL;

    for (int i = 0; i < argc && i < 16; i++) {
        if (!argv[i]) continue;
        if (is_disallowed_helper(argv[i])) return NULL;

        const char *leaf = path_leaf(argv[i]);
        if (custom_exe && custom_exe[0]) {
            if (match_csv_leaf(custom_exe, leaf)) {
                matched_leaf = leaf;
            }
        } else {
            if (strcasecmp(leaf, "sp24-cod.exe") == 0 ||
                strcasecmp(leaf, "BlackOpsColdWar.exe") == 0 ||
                strcasecmp(leaf, "ModernWarfare.exe") == 0 ||
                strcasecmp(leaf, "cod25-cod.exe") == 0 ||
                strcasecmp(leaf, "sp26-cod.exe") == 0) {
                matched_leaf = leaf;
            }
        }
    }

    return matched_leaf;
}

static int should_suppress_mic(const char *leaf)
{
    if (!leaf) return 0;
    /* Global macOS Microphone TCC / user-skip gate: when Siliconium exports
     * SIL_MIC_CAPTURE=0 (Microphone not authorized or explicitly kept off),
     * unconditionally suppress CoreAudio eCapture across every matched title so
     * Wine never triggers a freezing mid-game TCC sheet behind fullscreen. */
    if (env_is_zero("SIL_MIC_CAPTURE")) {
        return 1;
    }
    if (strcasecmp(leaf, "sp26-cod.exe") == 0) {
        /* SP-only MW4: suppress unused mic capture by default unless MW4_MIC_CAPTURE=1 */
        const char *mc = getenv("MW4_MIC_CAPTURE");
        return (mc && mc[0] == '1') ? 0 : 1;
    }
    if (strcasecmp(leaf, "cod25-cod.exe") == 0) {
        /* BO7 multiplayer: keep voice chat ON by default unless BO7_MIC_CAPTURE=0 */
        return env_is_zero("BO7_MIC_CAPTURE") ? 1 : 0;
    }
    return 0;
}

/* --- Mach-O symbol lookup & safe memory patching --- */
static int safe_read(uint64_t addr, void *dst, size_t sz)
{
    mach_vm_size_t out = 0;
    return mach_vm_read_overwrite(mach_task_self(),
                                  (mach_vm_address_t)addr,
                                  (mach_vm_size_t)sz,
                                  (mach_vm_address_t)(uintptr_t)dst,
                                  &out) == KERN_SUCCESS && out == sz;
}

static int patch_bytes(uint64_t addr, const uint8_t *bytes, size_t len, int is_exec)
{
    if (len == 0) return 0;
    mach_vm_size_t page_sz = (mach_vm_size_t)vm_page_size;
    if (page_sz < 0x1000ULL) page_sz = 0x1000ULL;
    mach_vm_address_t page_mask = page_sz - 1ULL;
    mach_vm_address_t pg = addr & ~page_mask;
    mach_vm_size_t pgsz = ((addr + len + page_mask) & ~page_mask) - pg;
    kern_return_t kr = mach_vm_protect(mach_task_self(), pg, pgsz, FALSE,
                                       VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) {
        kr = mach_vm_protect(mach_task_self(), pg, pgsz, FALSE,
                             VM_PROT_READ | VM_PROT_WRITE);
        if (kr != KERN_SUCCESS) return 0;
    }
    if (mach_vm_write(mach_task_self(), (mach_vm_address_t)addr, (vm_offset_t)bytes,
                      (mach_msg_type_number_t)len) != KERN_SUCCESS) {
        return 0;
    }
    vm_prot_t final_prot = is_exec ? (VM_PROT_READ | VM_PROT_EXECUTE) : VM_PROT_READ;
    (void)mach_vm_protect(mach_task_self(), pg, pgsz, FALSE, final_prot);
    if (is_exec) {
        sys_icache_invalidate((void *)(uintptr_t)addr, len);
    }
    return 1;
}

static uint64_t find_macho_sym(const struct mach_header_64 *mh, intptr_t slide, const char *target)
{
    const uint8_t *p = (const uint8_t *)(mh + 1);
    const struct symtab_command *symtab = NULL;
    uint64_t linkedit_vm = 0, linkedit_off = 0;
    int have_le = 0;

    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)p;
        if (lc->cmd == LC_SYMTAB) {
            symtab = (const struct symtab_command *)p;
        } else if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)p;
            if (strcmp(seg->segname, "__LINKEDIT") == 0) {
                linkedit_vm = seg->vmaddr;
                linkedit_off = seg->fileoff;
                have_le = 1;
            }
        }
        p += lc->cmdsize;
    }
    if (!symtab || !have_le) return 0;

    uintptr_t le_base = (uintptr_t)(linkedit_vm + (uint64_t)slide - linkedit_off);
    const struct nlist_64 *syms = (const struct nlist_64 *)(le_base + symtab->symoff);
    const char *strs = (const char *)(le_base + symtab->stroff);

    for (uint32_t i = 0; i < symtab->nsyms; i++) {
        if ((syms[i].n_type & N_STAB) != 0) continue;
        if ((syms[i].n_type & N_TYPE) != N_SECT) continue;
        uint32_t off = syms[i].n_un.n_strx;
        if (off < symtab->strsize && strcmp(strs + off, target) == 0) {
            return syms[i].n_value + (uint64_t)slide;
        }
    }
    return 0;
}

/* --- Shared Reflex sleep pacing & FG focus-return drain core --- */
static const _Atomic uint64_t *dx12_get_ds_focus_gen_ptr(void)
{
    uintptr_t p = atomic_load_explicit(&g_ds_focus_gen_ptr, memory_order_acquire);
    if (p != 0U) return (const _Atomic uint64_t *)p;
    if (atomic_exchange_explicit(&g_ds_focus_gen_probed, 1, memory_order_acq_rel) == 0) {
        void *sym = dlsym(RTLD_DEFAULT, "sil_ds_focus_return_gen");
        if (sym) {
            atomic_store_explicit(&g_ds_focus_gen_ptr, (uintptr_t)sym, memory_order_release);
            return (const _Atomic uint64_t *)sym;
        }
    }
    return NULL;
}

static void dx12_dbg_maybe_flush_locked(uint64_t now)
{
    if (g_dbg_window_start_ns == 0ULL) {
        g_dbg_window_start_ns = now;
        return;
    }
    if (now < g_dbg_window_start_ns || (now - g_dbg_window_start_ns) < 2000000000ULL) {
        return;
    }
    if (g_dbg_present_cnt > 0U || g_dbg_eval_cnt > 0U) {
        double p_min = (g_dbg_present_cnt > 0U && g_dbg_present_min_us != UINT64_MAX)
                           ? ((double)g_dbg_present_min_us / 1000.0) : 0.0;
        double p_avg = (g_dbg_present_cnt > 0U)
                           ? ((double)g_dbg_present_sum_us / (1000.0 * (double)g_dbg_present_cnt)) : 0.0;
        double p_max = (g_dbg_present_cnt > 0U)
                           ? ((double)g_dbg_present_max_us / 1000.0) : 0.0;
        double e_avg = (g_dbg_eval_cnt > 0U)
                           ? ((double)g_dbg_eval_sum_us / (1000.0 * (double)g_dbg_eval_cnt)) : 0.0;
        double e_max = (g_dbg_eval_cnt > 0U)
                           ? ((double)g_dbg_eval_max_us / 1000.0) : 0.0;
        uint32_t cur_us = atomic_load_explicit(&g_reflex_min_interval_us, memory_order_relaxed);
        fprintf(stderr,
                "[dx12-reflex] cadence 2s: presents=%u (short<4ms=%u min=%.1fms avg=%.1fms max=%.1fms) "
                "evals=%u (avg=%.1fms max=%.1fms) minIntervalUs=%u\n",
                (unsigned)g_dbg_present_cnt, (unsigned)g_dbg_present_short_cnt,
                p_min, p_avg, p_max,
                (unsigned)g_dbg_eval_cnt, e_avg, e_max, (unsigned)cur_us);
        fflush(stderr);
    }
    g_dbg_window_start_ns = now;
    g_dbg_present_cnt = 0U;
    g_dbg_present_short_cnt = 0U;
    g_dbg_present_sum_us = 0ULL;
    g_dbg_present_min_us = UINT64_MAX;
    g_dbg_present_max_us = 0ULL;
    g_dbg_eval_cnt = 0U;
    g_dbg_eval_sum_us = 0ULL;
    g_dbg_eval_max_us = 0ULL;
}

static void dx12_dbg_record_eval(uint64_t now)
{
    os_unfair_lock_lock(&g_dbg_lock);
    uint64_t dt_us = 0ULL;
    if (g_dbg_last_eval_ns != 0ULL && now >= g_dbg_last_eval_ns) {
        dt_us = (now - g_dbg_last_eval_ns) / 1000ULL;
        g_dbg_eval_cnt++;
        g_dbg_eval_sum_us += dt_us;
        if (dt_us > g_dbg_eval_max_us) g_dbg_eval_max_us = dt_us;
        if (g_dbg_trace_evals > 0U) {
            g_dbg_trace_evals--;
            fprintf(stderr, "[dx12-reflex] post-drain Evaluate dt=%.1fms\n", (double)dt_us / 1000.0);
            fflush(stderr);
        }
    }
    g_dbg_last_eval_ns = now;
    dx12_dbg_maybe_flush_locked(now);
    os_unfair_lock_unlock(&g_dbg_lock);
}

static void dx12_dbg_record_present(uint64_t now)
{
    os_unfair_lock_lock(&g_dbg_lock);
    if (g_dbg_last_present_ns != 0ULL && now >= g_dbg_last_present_ns) {
        uint64_t dt_us = (now - g_dbg_last_present_ns) / 1000ULL;
        g_dbg_present_cnt++;
        if (dt_us < 4000ULL) g_dbg_present_short_cnt++;
        g_dbg_present_sum_us += dt_us;
        if (dt_us < g_dbg_present_min_us) g_dbg_present_min_us = dt_us;
        if (dt_us > g_dbg_present_max_us) g_dbg_present_max_us = dt_us;
        if (g_dbg_trace_presents > 0U) {
            g_dbg_trace_presents--;
            fprintf(stderr, "[dx12-reflex] post-drain Present1 dt=%.1fms\n", (double)dt_us / 1000.0);
            fflush(stderr);
        }
    }
    g_dbg_last_present_ns = now;
    dx12_dbg_maybe_flush_locked(now);
    os_unfair_lock_unlock(&g_dbg_lock);
}

static void dx12_reflex_pace_now(uint32_t min_us)
{
    if (min_us == 0U) {
        atomic_store_explicit(&g_reflex_next_wake_ns, 0ULL, memory_order_relaxed);
        return;
    }

    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t base_ns = atomic_load_explicit(&g_reflex_next_wake_ns, memory_order_relaxed);
    uint64_t interval_ns = (uint64_t)min_us * 1000ULL;

    if (base_ns == 0ULL || base_ns > now || now >= base_ns + interval_ns) {
        atomic_store_explicit(&g_reflex_next_wake_ns, now, memory_order_relaxed);
        return;
    }

    uint64_t deadline = base_ns + interval_ns;
    uint64_t cur_interval_ns = interval_ns;
    uint32_t cur_us = min_us;
    for (;;) {
        cur_us = atomic_load_explicit(&g_reflex_min_interval_us, memory_order_acquire);
        if (cur_us == 0U || cur_us < min_us) {
            atomic_store_explicit(&g_reflex_next_wake_ns, 0ULL, memory_order_relaxed);
            return;
        }
        cur_interval_ns = (uint64_t)cur_us * 1000ULL;
        deadline = base_ns + cur_interval_ns;
        now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (now >= deadline) break;

        uint64_t rem = deadline - now;
        uint64_t step = (rem > DX12_REFLEX_SLEEP_CHUNK_NS) ? DX12_REFLEX_SLEEP_CHUNK_NS : rem;
        struct timespec ts;
        ts.tv_sec  = (time_t)(step / 1000000000ULL);
        ts.tv_nsec = (long)(step % 1000000000ULL);
        if (nanosleep(&ts, NULL) != 0 && errno != EINTR) {
            now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            break;
        }
    }

    /* Phase-lock to deadline for drift-free pacing, clamping large overshoots so a
     * stall or background->foreground drop never triggers an uncapped catch-up burst. */
    uint64_t next_base = (now >= deadline && (now - deadline) <= (cur_interval_ns / 2ULL))
                             ? deadline
                             : now;
    atomic_store_explicit(&g_reflex_next_wake_ns, next_base, memory_order_relaxed);
}

int32_t dx12_nvapi_set_sleep_mode_c(void *dev, const void *params_ptr)
{
    (void)dev;
    if (!params_ptr) return -1;
    uint32_t ver = 0;
    memcpy(&ver, params_ptr, sizeof(ver));
    if (ver != DX12_NV_SET_SLEEP_MODE_PARAMS_VER1) return -1;

    NvSetSleepModeParamsV1 p;
    memcpy(&p, params_ptr, sizeof(p));

    uint32_t raw_us = p.minimumIntervalUs;
    if (raw_us > DX12_REFLEX_MAX_INTERVAL_US) raw_us = DX12_REFLEX_MAX_INTERVAL_US;
    uint32_t ll = p.bLowLatencyMode ? 1U : 0U;
    uint32_t eff_us = ll ? raw_us : 0U;

    uint32_t prev_us = atomic_exchange_explicit(&g_reflex_min_interval_us, eff_us, memory_order_acq_rel);
    uint32_t prev_ll = atomic_exchange_explicit(&g_reflex_low_latency, ll, memory_order_acq_rel);
    if (eff_us == 0U || eff_us < prev_us) {
        atomic_store_explicit(&g_reflex_next_wake_ns, 0ULL, memory_order_relaxed);
    }

    /* Zero-false-positive focus-return trigger: cap dropped out of >=50 ms
     * (<=20 FPS MaxFpsOutOfFocus) after FG was already active in this session. */
    if (g_fg_recovery_enabled &&
        prev_us >= DX12_FG_OOF_THRESH_US &&
        eff_us < DX12_FG_OOF_THRESH_US &&
        atomic_load_explicit(&g_reflex_last_fg_ns, memory_order_acquire) != 0ULL) {
        atomic_store_explicit(&g_fg_focus_drain_pending, 1U, memory_order_release);
    }

    if (g_debug_enabled && (eff_us != prev_us || ll != prev_ll)) {
        fprintf(stderr, "[dx12-reflex] Reflex SetSleepMode lowLatency=%u boost=%u minIntervalUs=%u->%u\n",
                (unsigned)p.bLowLatencyMode, (unsigned)p.bLowLatencyBoost,
                (unsigned)prev_us, (unsigned)eff_us);
        fflush(stderr);
    }
    return 0;
}

int32_t dx12_nvapi_get_sleep_status_c(void *dev, void *params_ptr)
{
    (void)dev;
    if (!params_ptr) return -1;
    uint32_t ver = 0;
    memcpy(&ver, params_ptr, sizeof(ver));
    if (ver != DX12_NV_GET_SLEEP_STATUS_PARAMS_VER1) return -1;

    uint32_t ll = atomic_load_explicit(&g_reflex_low_latency, memory_order_acquire) ? 1U : 0U;
    uint8_t *out = (uint8_t *)params_ptr;
    out[4] = (uint8_t)ll; /* bLowLatencyMode */
    out[5] = 0U;          /* bFsVrr */
    out[6] = 0U;          /* bCplVsyncOn */
    uint32_t zero32 = 0U;
    memcpy(out + 8, &zero32, sizeof(zero32));
    out[12] = 0U;

    if (g_debug_enabled) {
        int prev = atomic_exchange_explicit(&g_reflex_get_status_last, (int)ll, memory_order_relaxed);
        if (prev < 0) {
            fprintf(stderr, "[dx12-reflex] Reflex GetSleepStatus first hit (lowLatency=%u)\n",
                    (unsigned)ll);
            fflush(stderr);
        } else if (prev != (int)ll) {
            fprintf(stderr, "[dx12-reflex] Reflex GetSleepStatus lowLatency=%u\n",
                    (unsigned)ll);
            fflush(stderr);
        }
    }
    return 0;
}

int32_t dx12_nvapi_sleep_c(void *dev)
{
    (void)dev;
    atomic_store_explicit(&g_reflex_last_sleep_ns,
                          clock_gettime_nsec_np(CLOCK_UPTIME_RAW),
                          memory_order_release);
    uint32_t min_us = atomic_load_explicit(&g_reflex_min_interval_us, memory_order_acquire);
    if (g_debug_enabled) {
        if (atomic_exchange_explicit(&g_reflex_sleep_logged, 1U, memory_order_relaxed) == 0U) {
            if (min_us > 0U) {
                atomic_store_explicit(&g_reflex_sleep_paced_logged, 1U, memory_order_relaxed);
            }
            fprintf(stderr, "[dx12-reflex] Reflex Sleep first hit (minIntervalUs=%u)\n",
                    (unsigned)min_us);
            fflush(stderr);
        } else if (min_us > 0U &&
                   atomic_exchange_explicit(&g_reflex_sleep_paced_logged, 1U, memory_order_relaxed) == 0U) {
            fprintf(stderr, "[dx12-reflex] Reflex Sleep active pacing (minIntervalUs=%u)\n",
                    (unsigned)min_us);
            fflush(stderr);
        }
    }
    dx12_reflex_pace_now(min_us);
    atomic_store_explicit(&g_reflex_last_sleep_ns,
                          clock_gettime_nsec_np(CLOCK_UPTIME_RAW),
                          memory_order_release);
    return 0;
}

void dx12_reflex_note_fg_c(void)
{
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t prev_fg = atomic_exchange_explicit(&g_reflex_last_fg_ns, now, memory_order_acq_rel);

    if (g_fg_recovery_enabled) {
        const _Atomic uint64_t *gen_ptr = dx12_get_ds_focus_gen_ptr();
        const char *drain_reason = NULL;

        if (prev_fg == 0ULL) {
            /* First FG frame of the session: sync focus counter without stalling startup. */
            if (gen_ptr) {
                uint64_t cur_gen = atomic_load_explicit(gen_ptr, memory_order_acquire);
                atomic_store_explicit(&g_fg_last_seen_focus_gen, cur_gen, memory_order_release);
            }
            atomic_store_explicit(&g_fg_focus_drain_pending, 0U, memory_order_release);
        } else {
            /* Primary trigger 1: AppKit focus-return bump from dx12-direct-scanout */
            if (gen_ptr) {
                uint64_t cur_gen = atomic_load_explicit(gen_ptr, memory_order_acquire);
                uint64_t seen_gen = atomic_load_explicit(&g_fg_last_seen_focus_gen, memory_order_acquire);
                if (cur_gen != seen_gen &&
                    atomic_compare_exchange_strong_explicit(
                        &g_fg_last_seen_focus_gen, &seen_gen, cur_gen,
                        memory_order_acq_rel, memory_order_relaxed)) {
                    drain_reason = "focus-gen";
                }
            }
            /* Primary trigger 2: Reflex cap dropped out of >=50 ms out-of-focus limit */
            if (atomic_exchange_explicit(&g_fg_focus_drain_pending, 0U, memory_order_acq_rel) != 0U) {
                if (!drain_reason) drain_reason = "oof-cap-drop";
            }
            /* Fallback trigger 3: FG Evaluate hiatus >= 1000 ms (never < 1000 ms) */
            if (!drain_reason && now > prev_fg && (now - prev_fg) >= DX12_FG_HIATUS_FALLBACK_NS) {
                drain_reason = "fg-hiatus";
            }

            if (drain_reason) {
                uint64_t last_drain = atomic_load_explicit(&g_fg_last_drain_ns, memory_order_acquire);
                if (last_drain == 0ULL ||
                    (now >= last_drain && (now - last_drain) >= DX12_FG_DRAIN_COOLDOWN_NS)) {
                    if (atomic_compare_exchange_strong_explicit(
                            &g_fg_last_drain_ns, &last_drain, now,
                            memory_order_acq_rel, memory_order_relaxed)) {
                        atomic_store_explicit(&g_reflex_next_wake_ns, 0ULL, memory_order_relaxed);
                        if (g_debug_enabled) {
                            double gap_ms = (now >= prev_fg) ? ((double)(now - prev_fg) / 1e6) : 0.0;
                            fprintf(stderr,
                                    "[dx12-reflex] FG focus-return pipeline drain (%s, gap_ms=%.1f, drain_ms=%u)\n",
                                    drain_reason, gap_ms,
                                    (unsigned)(DX12_FG_DRAIN_DURATION_NS / 1000000ULL));
                            fflush(stderr);
                            os_unfair_lock_lock(&g_dbg_lock);
                            g_dbg_trace_presents = 16U;
                            g_dbg_trace_evals = 8U;
                            os_unfair_lock_unlock(&g_dbg_lock);
                        }
                        /* Drain in short 10 ms chunks BEFORE original FrameGeneratorMPL::Evaluate
                         * (NSLock is NOT held). Keeping g_reflex_last_fg_ns fresh guarantees
                         * Present1 tail pacing yields while pacerWorker + GPU drain to 0 in-flight. */
                        uint64_t end_ns = now + DX12_FG_DRAIN_DURATION_NS;
                        for (;;) {
                            uint64_t cur = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                            if (cur >= end_ns) break;
                            atomic_store_explicit(&g_reflex_last_fg_ns, cur, memory_order_release);
                            uint64_t rem = end_ns - cur;
                            uint64_t step = (rem > DX12_FG_DRAIN_CHUNK_NS) ? DX12_FG_DRAIN_CHUNK_NS : rem;
                            struct timespec ts;
                            ts.tv_sec  = (time_t)(step / 1000000000ULL);
                            ts.tv_nsec = (long)(step % 1000000000ULL);
                            if (nanosleep(&ts, NULL) != 0 && errno != EINTR) break;
                        }
                        now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                        atomic_store_explicit(&g_reflex_last_fg_ns, now, memory_order_release);
                        atomic_store_explicit(&g_fg_last_drain_ns, now, memory_order_release);
                    }
                }
            }
        }
    }

    if (g_debug_enabled) {
        if (atomic_exchange_explicit(&g_reflex_fg_logged, 1U, memory_order_relaxed) == 0U) {
            fprintf(stderr, "[dx12-reflex] Metal FG Evaluate detected (Present1 tail pacing yielding 500ms)\n");
            fflush(stderr);
        }
        dx12_dbg_record_eval(now);
    }
}

void dx12_reflex_present_tail_c(void)
{
    uint64_t now = 0ULL;
    if (g_debug_enabled) {
        now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        dx12_dbg_record_present(now);
    }

    uint32_t min_us = atomic_load_explicit(&g_reflex_min_interval_us, memory_order_acquire);
    if (min_us == 0U) return;

    /* Yield while NvAPI_D3D_Sleep fired within last 500 ms (zero double-sleep). */
    uint64_t last_slp = atomic_load_explicit(&g_reflex_last_sleep_ns, memory_order_acquire);
    if (last_slp != 0ULL) {
        if (now == 0ULL) now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (now >= last_slp && (now - last_slp) < DX12_REFLEX_YIELD_WINDOW_NS) {
            return;
        }
    }

    /* Yield while Metal 3/4 DLSS Frame Generation (sl.dlss_g.dll) is active
     * (within last 500 ms) so 2x Present1 calls never half-cap FG output. */
    uint64_t last_fg = atomic_load_explicit(&g_reflex_last_fg_ns, memory_order_acquire);
    if (last_fg != 0ULL) {
        if (now == 0ULL) now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (now >= last_fg && (now - last_fg) < DX12_REFLEX_YIELD_WINDOW_NS) {
            atomic_store_explicit(&g_reflex_next_wake_ns, 0ULL, memory_order_relaxed);
            return;
        }
    }

    if (g_debug_enabled &&
        atomic_exchange_explicit(&g_reflex_present_paced_logged, 1U, memory_order_relaxed) == 0U) {
        fprintf(stderr, "[dx12-reflex] Reflex Present1 tail pacing active (minIntervalUs=%u)\n",
                (unsigned)min_us);
        fflush(stderr);
    }
    dx12_reflex_pace_now(min_us);
}

/* --- Architecture-specific D3DMetal hook installers --- */
#if defined(__aarch64__)
static void make_arm64_detour(uint32_t out[4], uint64_t target)
{
    out[0] = 0x58000050U; /* ldr x16, .+8 */
    out[1] = 0xD61F0200U; /* br  x16 */
    memcpy(&out[2], &target, 8);
}

static void try_hook_d3dmetal(const struct mach_header_64 *mh, intptr_t slide)
{
    if (atomic_load_explicit(&g_patched, memory_order_acquire)) return;

    uint64_t p_set = find_macho_sym(
        mh, slide, "__ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS");
    uint64_t p_get = find_macho_sym(
        mh, slide, "__ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS");
    uint64_t p_slp = find_macho_sym(
        mh, slide, "__ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown");
    if (!p_set || !p_get || !p_slp) return;

    static const uint32_t expected_set[7] = {
        0xf81f0ff2U, /* str   x18, [sp, #-0x10]! */
        0xb9400028U, /* ldr   w8, [x1] */
        0x51404108U, /* sub   w8, w8, #0x10, lsl #12 */
        0x7100b11fU, /* cmp   w8, #0x2c */
        0x5a9f03e0U, /* csetm w0, ne */
        0xf84107f2U, /* ldr   x18, [sp], #0x10 */
        0xd65f03c0U  /* ret */
    };
    static const uint32_t expected_get[14] = {
        0xf81f0ff2U, /* str   x18, [sp, #-0x10]! */
        0xb9400028U, /* ldr   w8, [x1] */
        0x51404108U, /* sub   w8, w8, #0x10, lsl #12 */
        0x7102211fU, /* cmp   w8, #0x88 */
        0x540000e1U, /* b.ne  +0x1c */
        0x52800000U, /* mov   w0, #0x0 */
        0x7900083fU, /* strh  wzr, [x1, #0x4] */
        0x3900183fU, /* strb  wzr, [x1, #0x6] */
        0xb900083fU, /* str   wzr, [x1, #0x8] */
        0x3900303fU, /* strb  wzr, [x1, #0xc] */
        0x14000002U, /* b     +0x8 */
        0x12800000U, /* mov   w0, #-0x1 */
        0xf84107f2U, /* ldr   x18, [sp], #0x10 */
        0xd65f03c0U  /* ret */
    };
    static const uint32_t expected_slp[4] = {
        0xf81f0ff2U, /* str   x18, [sp, #-0x10]! */
        0x52800000U, /* mov   w0, #0x0 */
        0xf84107f2U, /* ldr   x18, [sp], #0x10 */
        0xd65f03c0U  /* ret */
    };

    uint32_t got_set[7], got_get[14], got_slp[4];
    if (!safe_read(p_set, got_set, sizeof(got_set))) return;
    if (!safe_read(p_get, got_get, sizeof(got_get))) return;
    if (!safe_read(p_slp, got_slp, sizeof(got_slp))) return;
    if (memcmp(got_set, expected_set, sizeof(expected_set)) != 0) return;
    if (memcmp(got_get, expected_get, sizeof(expected_get)) != 0) return;
    if (memcmp(got_slp, expected_slp, sizeof(expected_slp)) != 0) return;

    uint32_t patch_set[4], patch_get[4], patch_slp[4];
    make_arm64_detour(patch_set, (uint64_t)(uintptr_t)&dx12_nvapi_set_sleep_mode_tramp);
    make_arm64_detour(patch_get, (uint64_t)(uintptr_t)&dx12_nvapi_get_sleep_status_tramp);
    make_arm64_detour(patch_slp, (uint64_t)(uintptr_t)&dx12_nvapi_sleep_tramp);

    if (!patch_bytes(p_set, (const uint8_t *)patch_set, sizeof(patch_set), 1)) return;
    if (!patch_bytes(p_get, (const uint8_t *)patch_get, sizeof(patch_get), 1)) {
        (void)patch_bytes(p_set, (const uint8_t *)expected_set, sizeof(patch_set), 1);
        return;
    }
    if (!patch_bytes(p_slp, (const uint8_t *)patch_slp, sizeof(patch_slp), 1)) {
        (void)patch_bytes(p_get, (const uint8_t *)expected_get, sizeof(patch_get), 1);
        (void)patch_bytes(p_set, (const uint8_t *)expected_set, sizeof(patch_set), 1);
        return;
    }

    int fg_hooked = 0;
    uint64_t p_fg_mpl = find_macho_sym(
        mh, slide, "__ZNK3ngx17FrameGeneratorMPL8EvaluateER27D3D12GraphicsCommandListMPLRK19NVSDK_NGX_ParameterPv");
    if (p_fg_mpl) {
        static const uint32_t expected_fg_mpl[4] = {
            0x6db733edU, /* stp d13, d12, [sp, #-0x90]! */
            0x6d012bebU, /* stp d11, d10, [sp, #0x10] */
            0x6d0223e9U, /* stp d9, d8, [sp, #0x20] */
            0xa9036ffcU  /* stp x28, x27, [sp, #0x30] */
        };
        uint32_t got[4];
        if (safe_read(p_fg_mpl, got, sizeof(got)) &&
            memcmp(got, expected_fg_mpl, sizeof(expected_fg_mpl)) == 0) {
            g_dx12_orig_fg_mpl_resume = p_fg_mpl + 16ULL;
            atomic_thread_fence(memory_order_release);
            uint32_t patch[4];
            make_arm64_detour(patch, (uint64_t)(uintptr_t)&dx12_fg_mpl_tramp);
            if (patch_bytes(p_fg_mpl, (const uint8_t *)patch, sizeof(patch), 1)) {
                fg_hooked++;
            } else {
                g_dx12_orig_fg_mpl_resume = 0;
            }
        }
    }

    uint64_t p_fg_mtl = find_macho_sym(
        mh, slide, "__ZNK3ngx14FrameGenerator8EvaluateER27D3D12GraphicsCommandListMTLRK19NVSDK_NGX_ParameterPv");
    if (p_fg_mtl) {
        static const uint32_t expected_fg_mtl[4] = {
            0x6db63befU, /* stp d15, d14, [sp, #-0xa0]! */
            0x6d0133edU, /* stp d13, d12, [sp, #0x10] */
            0x6d022bebU, /* stp d11, d10, [sp, #0x20] */
            0x6d0323e9U  /* stp d9, d8, [sp, #0x30] */
        };
        uint32_t got[4];
        if (safe_read(p_fg_mtl, got, sizeof(got)) &&
            memcmp(got, expected_fg_mtl, sizeof(expected_fg_mtl)) == 0) {
            g_dx12_orig_fg_mtl_resume = p_fg_mtl + 16ULL;
            atomic_thread_fence(memory_order_release);
            uint32_t patch[4];
            make_arm64_detour(patch, (uint64_t)(uintptr_t)&dx12_fg_mtl_tramp);
            if (patch_bytes(p_fg_mtl, (const uint8_t *)patch, sizeof(patch), 1)) {
                fg_hooked++;
            } else {
                g_dx12_orig_fg_mtl_resume = 0;
            }
        }
    }

    int present1_hooked = 0;
    uint64_t p_pres1 = find_macho_sym(
        mh, slide, "__ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS");
    if (p_pres1) {
        static const uint32_t expected_pres1[4] = {
            0xd10403ffU, /* sub sp, sp, #0x100 */
            0xf90053f2U, /* str x18, [sp, #0xa0] */
            0x6d0b23e9U, /* stp d9, d8, [sp, #0xb0] */
            0xa90c5ff8U  /* stp x24, x23, [sp, #0xc0] */
        };
        uint32_t got[4];
        if (safe_read(p_pres1, got, sizeof(got)) &&
            memcmp(got, expected_pres1, sizeof(expected_pres1)) == 0) {
            g_dx12_orig_present1_resume = p_pres1 + 16ULL;
            atomic_thread_fence(memory_order_release);
            uint32_t patch[4];
            make_arm64_detour(patch, (uint64_t)(uintptr_t)&dx12_present1_tramp);
            if (patch_bytes(p_pres1, (const uint8_t *)patch, sizeof(patch), 1)) {
                present1_hooked = 1;
            } else {
                g_dx12_orig_present1_resume = 0;
            }
        }
    }

    sil_dx12_reflex_sleep_active = 1;
    atomic_store_explicit(&g_patched, 1, memory_order_release);
    fprintf(stderr,
            "[dx12-reflex] hooked D3DMetal arm64 Reflex sleep pacing (%s, fg=%d)\n",
            present1_hooked
                ? "SetSleepMode/GetSleepStatus/Sleep+Present1"
                : "SetSleepMode/GetSleepStatus/Sleep",
            fg_hooked);
    fflush(stderr);
}

#elif defined(__x86_64__)
static void make_x64_detour(uint8_t *out, size_t total_len, uint64_t target)
{
    /* jmpq *0(%rip); .quad target; pad remainder with 0x90 NOP */
    out[0] = 0xff;
    out[1] = 0x25;
    out[2] = 0x00;
    out[3] = 0x00;
    out[4] = 0x00;
    out[5] = 0x00;
    memcpy(out + 6, &target, 8);
    for (size_t i = 14; i < total_len; i++) out[i] = 0x90;
}

static void try_hook_d3dmetal(const struct mach_header_64 *mh, intptr_t slide)
{
    if (atomic_load_explicit(&g_patched, memory_order_acquire)) return;

    uint64_t p_qi  = find_macho_sym(mh, slide, "_nvapi_QueryInterface");
    uint64_t p_set = find_macho_sym(
        mh, slide, "__ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS");
    uint64_t p_get = find_macho_sym(
        mh, slide, "__ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS");
    uint64_t p_slp = find_macho_sym(
        mh, slide, "__ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown");
    if (!p_qi || !p_set || !p_get || !p_slp) return;

    /* Verify exact GPTK 4.0b4 x86_64 stubs (14B SetSleepMode, 35B GetSleepStatus,
     * 3B Sleep) and 19B _nvapi_QueryInterface prologue before patching _nvapi_QueryInterface.
     * Never inline-patch the 3-byte NvAPI_D3D_Sleep stub (adjacent to __GLOBAL__sub_I). */
    static const uint8_t expected_qi[19] = {
        0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54,
        0x56, 0x57, 0x55, 0x53,
        0x48, 0x81, 0xec, 0xd8, 0x00, 0x00, 0x00
    };
    static const uint8_t expected_set[14] = {
        0x31, 0xc0, 0x81, 0x3a, 0x2c, 0x00, 0x01, 0x00,
        0x0f, 0x95, 0xc0, 0xf7, 0xd8, 0xc3
    };
    static const uint8_t expected_get[35] = {
        0xb8, 0xff, 0xff, 0xff, 0xff,
        0x81, 0x3a, 0x88, 0x00, 0x01, 0x00,
        0x75, 0x15,
        0x66, 0xc7, 0x42, 0x04, 0x00, 0x00,
        0x31, 0xc0,
        0x88, 0x42, 0x06,
        0xc7, 0x42, 0x08, 0x00, 0x00, 0x00, 0x00,
        0x88, 0x42, 0x0c,
        0xc3
    };
    static const uint8_t expected_slp[3] = {
        0x31, 0xc0, 0xc3
    };

    uint8_t got_qi[19], got_set[14], got_get[35], got_slp[3];
    if (!safe_read(p_qi,  got_qi,  sizeof(got_qi)))  return;
    if (!safe_read(p_set, got_set, sizeof(got_set))) return;
    if (!safe_read(p_get, got_get, sizeof(got_get))) return;
    if (!safe_read(p_slp, got_slp, sizeof(got_slp))) return;
    if (memcmp(got_qi,  expected_qi,  sizeof(expected_qi))  != 0) return;
    if (memcmp(got_set, expected_set, sizeof(expected_set)) != 0) return;
    if (memcmp(got_get, expected_get, sizeof(expected_get)) != 0) return;
    if (memcmp(got_slp, expected_slp, sizeof(expected_slp)) != 0) return;

    g_dx12_orig_qi_resume = p_qi + sizeof(expected_qi);
    atomic_thread_fence(memory_order_release);
    uint8_t patch_qi[19];
    make_x64_detour(patch_qi, sizeof(patch_qi), (uint64_t)(uintptr_t)&dx12_nvapi_qi_tramp);
    if (!patch_bytes(p_qi, patch_qi, sizeof(patch_qi), 1)) {
        g_dx12_orig_qi_resume = 0;
        return;
    }

    int fg_hooked = 0;
    uint64_t p_fg_mpl = find_macho_sym(
        mh, slide, "__ZNK3ngx17FrameGeneratorMPL8EvaluateER27D3D12GraphicsCommandListMPLRK19NVSDK_NGX_ParameterPv");
    if (p_fg_mpl) {
        static const uint8_t expected_fg_mpl[17] = {
            0x55, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x53,
            0x48, 0x81, 0xec, 0xd8, 0x02, 0x00, 0x00
        };
        uint8_t got[17];
        if (safe_read(p_fg_mpl, got, sizeof(got)) &&
            memcmp(got, expected_fg_mpl, sizeof(expected_fg_mpl)) == 0) {
            g_dx12_orig_fg_mpl_resume = p_fg_mpl + sizeof(expected_fg_mpl);
            atomic_thread_fence(memory_order_release);
            uint8_t patch[17];
            make_x64_detour(patch, sizeof(patch), (uint64_t)(uintptr_t)&dx12_fg_mpl_tramp);
            if (patch_bytes(p_fg_mpl, patch, sizeof(patch), 1)) {
                fg_hooked++;
            } else {
                g_dx12_orig_fg_mpl_resume = 0;
            }
        }
    }

    uint64_t p_fg_mtl = find_macho_sym(
        mh, slide, "__ZNK3ngx14FrameGenerator8EvaluateER27D3D12GraphicsCommandListMTLRK19NVSDK_NGX_ParameterPv");
    if (p_fg_mtl) {
        static const uint8_t expected_fg_mtl[17] = {
            0x55, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x53,
            0x48, 0x81, 0xec, 0x88, 0x03, 0x00, 0x00
        };
        uint8_t got[17];
        if (safe_read(p_fg_mtl, got, sizeof(got)) &&
            memcmp(got, expected_fg_mtl, sizeof(expected_fg_mtl)) == 0) {
            g_dx12_orig_fg_mtl_resume = p_fg_mtl + sizeof(expected_fg_mtl);
            atomic_thread_fence(memory_order_release);
            uint8_t patch[17];
            make_x64_detour(patch, sizeof(patch), (uint64_t)(uintptr_t)&dx12_fg_mtl_tramp);
            if (patch_bytes(p_fg_mtl, patch, sizeof(patch), 1)) {
                fg_hooked++;
            } else {
                g_dx12_orig_fg_mtl_resume = 0;
            }
        }
    }

    int present1_hooked = 0;
    uint64_t p_pres1 = find_macho_sym(
        mh, slide, "__ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS");
    if (p_pres1) {
        static const uint8_t expected_pres1[19] = {
            0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54,
            0x56, 0x57, 0x55, 0x53,
            0x48, 0x81, 0xec, 0x88, 0x01, 0x00, 0x00
        };
        uint8_t got[19];
        if (safe_read(p_pres1, got, sizeof(got)) &&
            memcmp(got, expected_pres1, sizeof(expected_pres1)) == 0) {
            g_dx12_orig_present1_resume = p_pres1 + sizeof(expected_pres1);
            atomic_thread_fence(memory_order_release);
            uint8_t patch[19];
            make_x64_detour(patch, sizeof(patch), (uint64_t)(uintptr_t)&dx12_present1_tramp);
            if (patch_bytes(p_pres1, patch, sizeof(patch), 1)) {
                present1_hooked = 1;
            } else {
                g_dx12_orig_present1_resume = 0;
            }
        }
    }

    sil_dx12_reflex_sleep_active = 1;
    atomic_store_explicit(&g_patched, 1, memory_order_release);
    fprintf(stderr,
            "[dx12-reflex] hooked D3DMetal x86_64 Reflex sleep pacing (%s, fg=%d)\n",
            present1_hooked
                ? "QueryInterface/SetSleepMode/GetSleepStatus/Sleep+Present1"
                : "QueryInterface/SetSleepMode/GetSleepStatus/Sleep",
            fg_hooked);
    fflush(stderr);
}
#endif

/* --- CoreAudio eCapture Direct Scanout guard (MW4 default, BO7 opt-in) --- */
static unsigned int dx12_coreaudio_get_endpoint_ids(void *args)
{
    WineCaEndpointIdsParams *p = (WineCaEndpointIdsParams *)args;
    if (p && p->flow == 1U /* eCapture */) {
        p->result = 0U; /* S_OK */
        p->num = 0U;
        p->default_idx = 0U;
        return 0U; /* STATUS_SUCCESS */
    }
    return g_orig_ca_get_endpoint_ids ? g_orig_ca_get_endpoint_ids(args) : 0U;
}

static void try_guard_coreaudio_capture(const struct mach_header_64 *mh, intptr_t slide)
{
    if (!g_mic_suppress || atomic_load_explicit(&g_ca_mic_patched, memory_order_acquire)) return;
    uint64_t tbl = find_macho_sym(mh, slide, "___wine_unix_call_funcs");
    if (!tbl) return;
#if defined(__aarch64__)
    uint64_t slot_va = tbl + 4ULL * sizeof(uint64_t); /* Wine 12 arm64: unix_get_endpoint_ids */
#elif defined(__x86_64__)
    uint64_t slot_va = tbl + 3ULL * sizeof(uint64_t); /* Wine 11 x86_64: unix_get_endpoint_ids */
#endif
    uint64_t orig_fn = 0;
    if (!safe_read(slot_va, &orig_fn, sizeof(orig_fn)) || !orig_fn) return;
    uint64_t fn_addr = orig_fn & 0x0000FFFFFFFFFFFFULL;
    if (fn_addr == (uint64_t)(uintptr_t)&dx12_coreaudio_get_endpoint_ids) {
        atomic_store_explicit(&g_ca_mic_patched, 1, memory_order_release);
        return;
    }
#if defined(__aarch64__)
    /* Verify Wine 12 arm64 winecoreaudio.so _unix_get_endpoint_ids signature at +0x3c:
       ldr w8, [x0] ; cbz w8, ... ; cmp w8, #1 */
    uint32_t sig[3];
    if (!safe_read(fn_addr + 0x3cULL, sig, sizeof(sig))) return;
    if (sig[0] != 0xb9400008U || (sig[1] & 0xFF00001FU) != 0x34000008U || sig[2] != 0x7100051fU) {
        return;
    }
#elif defined(__x86_64__)
    /* Verify Wine 11 x86_64 winecoreaudio.so _unix_get_endpoint_ids signature at +0x27:
       movl (%rdi), %eax ; testl %eax, %eax ; je +0x15 ; movl $0x80070057, %ecx ; cmpl $1, %eax */
    static const uint8_t expected_sig[14] = {
        0x8b, 0x07,
        0x85, 0xc0,
        0x74, 0x15,
        0xb9, 0x57, 0x00, 0x07, 0x80,
        0x83, 0xf8, 0x01
    };
    uint8_t sig[14];
    if (!safe_read(fn_addr + 0x27ULL, sig, sizeof(sig))) return;
    if (memcmp(sig, expected_sig, sizeof(expected_sig)) != 0) {
        return;
    }
#endif
    g_orig_ca_get_endpoint_ids = (wine_unix_call_fn)(uintptr_t)fn_addr;
    atomic_thread_fence(memory_order_release);
    uint64_t repl = (uint64_t)(uintptr_t)&dx12_coreaudio_get_endpoint_ids;
    if (patch_bytes(slot_va, (const uint8_t *)&repl, sizeof(repl), 0)) {
        atomic_store_explicit(&g_ca_mic_patched, 1, memory_order_release);
        if (g_mic_forced_off) {
            fprintf(stderr, "[dx12-reflex] disabled CoreAudio mic capture (SIL_MIC_CAPTURE=0)\n");
        } else if (g_mic_is_bo7) {
            fprintf(stderr, "[dx12-reflex] disabled CoreAudio mic capture for BO7 (BO7_MIC_CAPTURE=0)\n");
        } else {
            fprintf(stderr, "[dx12-reflex] disabled unused CoreAudio mic capture for MW4 (set MW4_MIC_CAPTURE=1 to enable)\n");
        }
        fflush(stderr);
    }
}

static void on_dyld_image_added(const struct mach_header *mh, intptr_t slide)
{
    if (!mh || mh->magic != MH_MAGIC_64) return;
    int reflex_done = atomic_load_explicit(&g_patched, memory_order_acquire);
    int mic_done = !g_mic_suppress || atomic_load_explicit(&g_ca_mic_patched, memory_order_acquire);
    if (reflex_done && mic_done) return;

    Dl_info dli;
    if (!dladdr(mh, &dli) || !dli.dli_fname) return;

    if (!mic_done && strcasestr(dli.dli_fname, "winecoreaudio.so")) {
        try_guard_coreaudio_capture((const struct mach_header_64 *)mh, slide);
    }
    if (!reflex_done && strcasestr(dli.dli_fname, "D3DMetal.framework")) {
        try_hook_d3dmetal((const struct mach_header_64 *)mh, slide);
    }
}

__attribute__((constructor))
static void dx12_reflex_sleep_init(void)
{
    const char *matched_leaf = find_matched_leaf();
    if (!matched_leaf) return;

    int reflex_on = !env_is_zero("SIL_REFLEX_SLEEP") && !is_title_opted_out(matched_leaf);
    /* Double-hook guard: if BO6's built-in CrossArch shim is already loaded in
     * this process, let it own D3DMetal Reflex hooks (exact opcode verification
     * also prevents double-patching). */
    if (reflex_on && dlsym(RTLD_DEFAULT, "bo6_nvapi_set_sleep_mode_c") != NULL) {
        reflex_on = 0;
    }

    g_mic_forced_off = env_is_zero("SIL_MIC_CAPTURE");
    g_mic_suppress = should_suppress_mic(matched_leaf);
    g_mic_is_bo7 = (strcasecmp(matched_leaf, "cod25-cod.exe") == 0) ? 1 : 0;

    if (!reflex_on && !g_mic_suppress) return;
    if (!reflex_on) {
        atomic_store_explicit(&g_patched, 1, memory_order_relaxed);
    }

    g_fg_recovery_enabled = !env_is_zero("SIL_DX12_FG_FOCUS_RECOVERY");

    const char *ddbg = getenv("SIL_DX12_REFLEX_DEBUG");
    const char *dbg = getenv("SIL_REFLEX_DEBUG");
    const char *bdbg = getenv("BO6_CA_DEBUG");
    if ((ddbg && ddbg[0] && ddbg[0] != '0') ||
        (dbg && dbg[0] && dbg[0] != '0') ||
        (bdbg && bdbg[0] && bdbg[0] != '0')) {
        g_debug_enabled = 1;
    }

    _dyld_register_func_for_add_image(on_dyld_image_added);
}
