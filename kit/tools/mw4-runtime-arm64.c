/*
 * Siliconium: Call of Duty: Modern Warfare 4 (sp26-cod.exe) Dedicated Native
 * ARM64 CrossArchitecture Runtime Interposer (Optimized Wine 12 + Apple GPTK 4).
 *
 * Strictly process-scoped to sp26-cod.exe (never activates in wineserver,
 * wineboot, services.exe, winedevice, regedit, sc.exe, conhost, CrashHandler,
 * WerFault, MW4DialogueKeys, or any other process). Zero game files on disk
 * are modified. Master kill switch: MW4_RUNTIME_GUARD=0 (or MW4_RUNTIME_ARM64=0)
 * exits immediately as a silent no-op.
 *
 * Pure static W^X ARM64 trampolines in mw4-runtime-arm64.S (zero mmap, zero
 * MAP_JIT, TEB x18 preserved). Every hook is independently fail-closed with
 * exact Mach-O symbol + ARM64 instruction self-verification:
 *
 *   1. Per-stage D3DM_BOUNDS_CHECK (D3DMetal D3DMStageCache::CompileAndLinkStage,
 *      opt-out MW4_STAGE_BC=0):
 *        Controls *(uint8_t*)(IRCompiler + 0x64) per IRShaderStage via
 *        SIL_BC_STAGE_MASK (default 0x100 = Compute-only bc=1, all Graphics
 *        stages VS/FS/HS/DS/MS/AS/GS bc=0 — eliminates IW9 Compute OOB UI
 *        keycap corruption while recovering full Graphics GPU throughput).
 *        Double fail-closed opcode verification checks both
 *        libmetalirconverter.dylib _IRCompilerSetCompatibilityFlags (+0x64)
 *        and D3DMetal D3DMStageCache::CompileAndLinkStage (4-word prologue).
 *        Optional env-only SIL_SAMPLE_NAN_STAGE_MASK (unset by default) can
 *        also control *(uint8_t*)(IRCompiler + 0x66) per stage once the full
 *        12-word _IRCompilerSetCompatibilityFlags shift sequence is verified.
 *        Optional opt-in IR A/B experiment knobs (all unset/untouched by default;
 *        each independently fail-closed against its 2-word ARM64 setter in
 *        libmetalirconverter.dylib):
 *          - SIL_IR_UNALIGNED_TYPED=0|1 -> *(uint8_t*)(IRCompiler + 0x9e)
 *          - SIL_IR_REDUCE_SINCOS=0|1   -> *(uint8_t*)(IRCompiler + 0x9c)
 *          - SIL_IR_FLOAT_TO_UNORM=0|1  -> *(uint8_t*)(IRCompiler + 0xa1)
 *          - SIL_IR_FLUSH_FRAG_NAN=0|1  -> IRCompilerFlushFragmentColorNanToZero(ir, bool)
 *          - SIL_IR_COHERENT_MASK=<m>   -> *(uint8_t*)(IRCompiler + 0x9d) per stage
 *          - SIL_IR_COMPAT_CLEAR_MASK=<hex> (+ optional SIL_IR_COMPAT_STAGE_MASK=<m>) ->
 *            clears selected CompatibilityFlags bits 7..10 (0x080=+0x6a, 0x100=+0x6b,
 *            0x200=+0x6c [restores nnan|ninf fast-math], 0x400=+0x6d [Apple7/8 compute
 *            barriers]) per stage once all 11 tail words of
 *            _IRCompilerSetCompatibilityFlags (+0x30..+0x58) are verified.
 *        Optional opt-in MetalFX reactive-mask override (unset/untouched by
 *        default; fail-closed against D3DMetal ngx::reactiveMaskMode()):
 *          - SIL_MTLFX_REACTIVE_MODE=0|1|2 -> overrides ngx::reactiveMaskMode()
 *            return (0=off, 1=TransparencyMask, 2=BiasCurrentColorMask).
 *
 *   2. winemac.so macdrv_surface_flush AB-BA deadlock guard
 *      (opt-out MW4_SURFACE_FLUSH_GUARD=0):
 *        Uses recursive pthread_mutex_trylock(win_data_mutex) to break the
 *        win32u user_lock <-> winemac win_data_mutex AB-BA deadlock on
 *        Cmd+Tab / resize / window-state transitions.
 *
 *   3. ntdll.so _restore_context SIGUSR1 guest-stack clobber guard
 *      (opt-out MW4_SIGUSR1_GUARD=0):
 *        Async-signal-safe guard preventing _restore_context from overwriting
 *        0x390 bytes below guest RSP when libcrossarchitecture.so parks an
 *        x86-64 thread on SIGUSR1.
 *
 *   4. win32u.so _NtUserShowWindow #32770 Safe Mode / Optimal Settings dialog
 *      auto-dismiss + sp26-cod.exe main-window auto-focus
 *      (opt-out MW4_DIALOG_GUARD=0 / MW4_PERF_TUNE=0 / MW4_AUTO_FOCUS=0):
 *        Pure static W^X post-call hook; auto-declines #32770 "Run in Safe
 *        Mode?" / "Set Optimal Settings?" dialogs (IDNO) and activates MW4's
 *        main game window (skipping rex_sp's ConsoleWindowClass).
 *
 *   5. Metal 4 Direct-to-Display scanout guard (mw4-direct-scanout-arm64.m,
 *      opt-out MW4_DIRECT_SCANOUT=0 / MW4_DIRECT_SCANOUT_BGRA8=0):
 *        Promotes non-HDR 10-bit CAMetalLayer formats (90/94) to BGRA8Unorm (80)
 *        while preserving _sRGB formats (81), clears full-display borderless backing
 *        superlayers, and applies HideDock|HideMenuBar while active (restoring cleanly
 *        on resign-active, miniaturize, close, and terminate).
 */

#include <crt_externs.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <libkern/OSCacheControl.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <netdb.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <unistd.h>

#if !defined(__aarch64__)
#error "mw4-runtime-arm64.c requires arm64"
#endif

#define IR_COMPILER_BOUNDS_CHECK_OFFSET    0x64ULL
#define IR_COMPILER_SAMPLE_NAN_OFFSET      0x66ULL
#define IR_COMPILER_COMPAT_BIT7_OFFSET     0x6aULL /* bit 7  (0x080) */
#define IR_COMPILER_COMPAT_BIT8_OFFSET     0x6bULL /* bit 8  (0x100, M4/M5 auto-OFF) */
#define IR_COMPILER_COMPAT_BIT9_OFFSET     0x6cULL /* bit 9  (0x200, strips nnan|ninf + setFast) */
#define IR_COMPILER_COMPAT_BIT10_OFFSET    0x6dULL /* bit 10 (0x400, Apple7/8 Compute barriers) */
#define IR_COMPILER_REDUCE_SINCOS_OFFSET   0x9cULL
#define IR_COMPILER_COHERENT_OFFSET        0x9dULL
#define IR_COMPILER_UNALIGNED_TYPED_OFFSET 0x9eULL
#define IR_COMPILER_FLOAT_TO_UNORM_OFFSET  0xa1ULL
#define SIL_IR_COMPAT_CLEAR_SUPPORTED      0x780U  /* bits 7..10 */
#define SIL_BC_STAGE_MASK_ALL              0x1FEU /* bits 1..8 */
#define SIL_BC_STAGE_MASK_GRAPHICS         0x0FEU /* bits 1..7 */
#define SIL_BC_STAGE_MASK_COMPUTE_ONLY     0x100U /* bit 8 (Compute) */
#define SIL_BC_MAX_STAGES                  10U

typedef struct {
    uint16_t Length;
    uint16_t MaximumLength;
    uint32_t pad;
    uint16_t *Buffer;
} WinUnicodeString;

static const char *const kStageNames[SIL_BC_MAX_STAGES] = {
    "Invalid",       /* 0 */
    "Vertex",        /* 1 (0x002) */
    "Fragment",      /* 2 (0x004) */
    "Hull",          /* 3 (0x008) */
    "Domain",        /* 4 (0x010) */
    "Mesh",          /* 5 (0x020) */
    "Amplification", /* 6 (0x040) */
    "Geometry",      /* 7 (0x080) */
    "Compute",       /* 8 (0x100) */
    "Other"          /* 9 */
};

static const char *kCompileAndLinkSym =
    "__ZN14D3DMStageCache19CompileAndLinkStageEP10IRCompilerRK18D3DMShaderBytecode"
    "RK17D3DMRootSignature13IRShaderStageNSt3__16vectorINS9_12basic_stringIcNS9_11"
    "char_traitsIcEENS9_9allocatorIcEEEENSE_ISG_EEEE";

static const uint32_t kExpectedCompilePrologue[4] = {
    0xd10283ffU, /* sub sp, sp, #0xa0 */
    0xa90567faU, /* stp x26, x25, [sp, #0x50] */
    0xa9065ff8U, /* stp x24, x23, [sp, #0x60] */
    0xa90757f6U  /* stp x22, x21, [sp, #0x70] */
};

static const uint32_t kExpectedIRCompatPrefix[4] = {
    0x12000028U, /* and  w8, w1, #0x1 */
    0x39019008U, /* strb w8, [x0, #0x64] */
    0x53061828U, /* ubfx w8, w1, #6, #1 */
    0x39028008U  /* strb w8, [x0, #0xa0] */
};

/* Exact 11-word tail of _IRCompilerSetCompatibilityFlags (+0x30..+0x58, zero PC-rel ops) */
static const uint32_t kExpectedIRCompatTail[11] = {
    0x53041028U, /* ubfx w8, w1, #4, #1  */
    0x3901a408U, /* strb w8, [x0, #0x69] */
    0x53071c28U, /* ubfx w8, w1, #7, #1  */
    0x3901a808U, /* strb w8, [x0, #0x6a] */
    0x53082028U, /* ubfx w8, w1, #8, #1  */
    0x3901ac08U, /* strb w8, [x0, #0x6b] */
    0x53092428U, /* ubfx w8, w1, #9, #1  */
    0x3901b008U, /* strb w8, [x0, #0x6c] */
    0x530a2828U, /* ubfx w8, w1, #10, #1 */
    0x3901b408U, /* strb w8, [x0, #0x6d] */
    0xd65f03c0U  /* ret                  */
};

static const uint32_t kExpectedIRReduceSinCos[2] = {
    0x39027001U, /* strb w1, [x0, #0x9c] */
    0xd65f03c0U  /* ret */
};

static const uint32_t kExpectedIRCoherent[2] = {
    0x39027401U, /* strb w1, [x0, #0x9d] */
    0xd65f03c0U  /* ret */
};

static const uint32_t kExpectedIRUnalignedTyped[2] = {
    0x39027801U, /* strb w1, [x0, #0x9e] */
    0xd65f03c0U  /* ret */
};

static const uint32_t kExpectedIRFloatToUnorm[2] = {
    0x39028401U, /* strb w1, [x0, #0xa1] */
    0xd65f03c0U  /* ret */
};

static const uint32_t kExpectedShowWindowPrologue[4] = {
    0xa9bc5ff8U, /* stp x24, x23, [sp, #-0x40]! */
    0xa90157f6U, /* stp x22, x21, [sp, #0x10] */
    0xa9024ff4U, /* stp x20, x19, [sp, #0x20] */
    0xa9037bfdU  /* stp x29, x30, [sp, #0x30] */
};

/* Assembly trampoline entry points (mw4-runtime-arm64.S) */
extern void mw4_rt_stage_bc_tramp(void);
extern void mw4_rt_restore_context_check_tramp(void);
extern void mw4_rt_show_window_tramp(void);

/* Direct-to-Display scanout guard (mw4-direct-scanout-arm64.m) */
extern void mw4_direct_scanout_install(void);

typedef void (*mw4_ir_set_bool_fn)(void *, bool);

/* C helpers called from mw4-runtime-arm64.S */
void mw4_rt_stage_bc_apply_c(void *ir_compiler, uint32_t stage);
void mw4_rt_post_show_window_c(void *hwnd, int cmd);

/* Shared globals referenced by mw4-runtime-arm64.S and offline verification harness */
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_orig_compile_resume = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_usr1_restore_ret    = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_libca_3558_ret      = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_is_emulated_code    = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_restore_ctx_direct  = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_restore_ctx_emul    = 0;
__attribute__((visibility("default"))) uint32_t   g_mw4_rt_usr1_stack_fix_hits = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_orig_show_win_resume = 0;

__attribute__((visibility("default"))) atomic_int g_mw4_rt_ir_verified           = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_ir_nan_verified       = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_ir_compat_tail_verified = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_ir_unaligned_verified = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_ir_sincos_verified    = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_ir_ftu_verified       = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_ir_coherent_verified  = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_ir_ffn_verified       = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_reactive_patched      = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_stage_bc_patched      = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_wm_flush_patched      = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_ntdll_rc_patched      = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_show_win_patched      = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_direct_scanout_armed  = 0;

__attribute__((visibility("default"))) uint32_t   g_mw4_rt_stage_bc_mask         = SIL_BC_STAGE_MASK_COMPUTE_ONLY;
__attribute__((visibility("default"))) int        g_mw4_rt_sample_nan_active     = 0;
__attribute__((visibility("default"))) uint32_t   g_mw4_rt_sample_nan_mask       = SIL_BC_STAGE_MASK_ALL;
__attribute__((visibility("default"))) uint32_t   g_mw4_rt_compat_clear_mask     = 0U;
__attribute__((visibility("default"))) uint32_t   g_mw4_rt_compat_stage_mask     = SIL_BC_STAGE_MASK_ALL;
__attribute__((visibility("default"))) int        g_mw4_rt_ir_unaligned_typed    = -1;
__attribute__((visibility("default"))) int        g_mw4_rt_ir_reduce_sincos      = -1;
__attribute__((visibility("default"))) int        g_mw4_rt_ir_float_to_unorm     = -1;
__attribute__((visibility("default"))) int        g_mw4_rt_ir_flush_frag_nan     = -1;
__attribute__((visibility("default"))) int        g_mw4_rt_ir_coherent_active    = 0;
__attribute__((visibility("default"))) uint32_t   g_mw4_rt_ir_coherent_mask      = SIL_BC_STAGE_MASK_ALL;
__attribute__((visibility("default"))) int        g_mw4_rt_reactive_mode         = -1;

/* Per-hook enable flags */
static int g_bc_mask_enabled      = 1;
static int g_stage_bc_enabled     = 1;
static int g_wm_flush_enabled     = 1;
static int g_sigusr1_enabled      = 1;
static int g_dialog_guard_enabled = 1;
static int g_auto_focus_enabled   = 1;
static int g_verbose              = 0;

/* Stage BC telemetry */
static atomic_uint_least64_t g_stage_bc1[SIL_BC_MAX_STAGES];
static atomic_uint_least64_t g_stage_bc0[SIL_BC_MAX_STAGES];
static atomic_uint_least64_t g_stage_first_logged = 0;

/* Pending image headers for cross-image load-order independence */
static _Atomic(mw4_ir_set_bool_fn)  g_mw4_rt_ir_ffn_fn   = NULL;
static const struct mach_header_64 *g_pending_d3dm_mh    = NULL;
static intptr_t                     g_pending_d3dm_slide = 0;
static const struct mach_header_64 *g_ntdll_mh           = NULL;
static intptr_t                     g_ntdll_slide        = 0;
static const struct mach_header_64 *g_libca_mh           = NULL;
static intptr_t                     g_libca_slide        = 0;

/* Hook 2 (winemac.so) resolved pointers */
static void *(*g_wm_get_win_data)(void *hwnd)                = NULL;
static void  (*g_wm_release_win_data)(void *data)            = NULL;
static void  (*g_wm_set_view_hidden)(void *view, int hidden) = NULL;
static pthread_mutex_t *g_wm_win_data_mutex                  = NULL;

/* Hook 4 (win32u.so) resolved pointers */
static int (*g_w32_get_text)(void *hwnd, uint16_t *buf, int maxc)            = NULL;
static int (*g_w32_get_class)(void *hwnd, int real, WinUnicodeString *name)  = NULL;
static int (*g_w32_post_msg)(void *hwnd, uint32_t msg, uintptr_t wp, intptr_t lp) = NULL;
static int (*g_w32_set_fg)(void *hwnd)                                       = NULL;
static _Atomic(void *) g_last_dismissed_dialog = NULL;
static _Atomic(void *) g_last_focused_hwnd     = NULL;
static atomic_uint     g_show_win_log_cnt      = 0;

/* --- Utilities --- */

static int env_is_zero(const char *name)
{
    const char *v = getenv(name);
    return (v && v[0] == '0' && v[1] == '\0');
}

static int env_is_one(const char *name)
{
    const char *v = getenv(name);
    return (v && v[0] == '1' && v[1] == '\0');
}

/* Returns -1 if unset or not strictly "0"/"1" (fail-closed no-op). */
static int parse_opt_bool_env(const char *name)
{
    const char *v = getenv(name);
    if (!v || !v[0] || v[1] != '\0') return -1;
    if (v[0] == '0') return 0;
    if (v[0] == '1') return 1;
    return -1;
}

/* Returns -1 if unset or not strictly "0"/"1"/"2" (fail-closed no-op). */
static int parse_opt_reactive_mode_env(const char *name)
{
    const char *v = getenv(name);
    if (!v || !v[0] || v[1] != '\0') return -1;
    if (v[0] >= '0' && v[0] <= '2') return (int)(v[0] - '0');
    return -1;
}

/* Returns 0 if unset/empty/invalid; masks to supported bits 7..10 (0x780). */
static uint32_t parse_opt_compat_clear_env(const char *name)
{
    const char *v = getenv(name);
    if (!v || !v[0]) return 0U;
    if (v[0] == '-' || v[0] == '+') return 0U;
    char *end = NULL;
    unsigned long num = strtoul(v, &end, 0);
    if (end == v || !end || *end != '\0') return 0U;
    return (uint32_t)(num & (unsigned long)SIL_IR_COMPAT_CLEAR_SUPPORTED);
}

static const char *path_leaf(const char *s)
{
    const char *leaf = s;
    for (const char *p = s; *p; p++) {
        if (*p == '/' || *p == '\\') leaf = p + 1;
    }
    return leaf;
}

static int is_target_process(void)
{
    if (env_is_one("SIL_MW4_RT_ALLOW_ANY")) return 1;

    int *argcp = _NSGetArgc();
    char ***argvp = _NSGetArgv();
    if (!argcp || !argvp || !*argvp) return 0;
    int argc = *argcp;
    char **argv = *argvp;
    int matched = 0;

    for (int i = 0; i < argc && i < 16; i++) {
        if (!argv[i]) continue;
        const char *leaf = path_leaf(argv[i]);
        if (strcasestr(leaf, "codCrashHandler") ||
            strcasestr(leaf, "bootstrapperCrashHandler") ||
            strcasestr(leaf, "CrashHandler") ||
            strcasestr(leaf, "ReportCodBug") ||
            strcasestr(leaf, "bootstrapper") ||
            strcasestr(leaf, "MW4DialogueKeys") ||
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
            strcasestr(leaf, "msiexec") ||
            strcasestr(leaf, "winecfg") ||
            strcasestr(leaf, "winepath") ||
            strcasestr(leaf, "winemenubuilder") ||
            strcasestr(leaf, "plugplay") ||
            strcasestr(leaf, "rpcss") ||
            strcasestr(leaf, "svchost") ||
            strcasestr(leaf, "tabtip") ||
            strcasecmp(leaf, "cmd") == 0 ||
            strcasecmp(leaf, "start") == 0 ||
            strcasecmp(leaf, "rundll32") == 0) {
            return 0;
        }
        if (strcasecmp(leaf, "sp26-cod.exe") == 0 ||
            strcasecmp(leaf, "mw4-runtime-test") == 0) {
            matched = 1;
        }
    }
    return matched;
}

static int safe_read(uint64_t addr, void *dst, size_t sz)
{
    mach_vm_size_t out = 0;
    return mach_vm_read_overwrite(mach_task_self(),
                                  (mach_vm_address_t)addr,
                                  (mach_vm_size_t)sz,
                                  (mach_vm_address_t)(uintptr_t)dst,
                                  &out) == KERN_SUCCESS && out == sz;
}

static int patch_exec_bytes(uint64_t addr, const uint8_t *bytes, size_t len)
{
    if (len == 0) return 0;
    mach_vm_size_t page_sz = (mach_vm_size_t)vm_page_size;
    if (page_sz < 0x1000ULL) page_sz = 0x4000ULL;
    mach_vm_address_t mask = page_sz - 1ULL;
    mach_vm_address_t pg = addr & ~mask;
    mach_vm_size_t pgsz = (((addr + len - 1ULL) & ~mask) - pg) + page_sz;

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
    (void)mach_vm_protect(mach_task_self(), pg, pgsz, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
    sys_icache_invalidate((void *)(uintptr_t)addr, len);
    return 1;
}

static uint64_t find_macho_sym(const struct mach_header_64 *mh, intptr_t slide, const char *target)
{
    if (!mh || mh->magic != MH_MAGIC_64) return 0;
    const uint8_t *p = (const uint8_t *)(mh + 1);
    const struct symtab_command *symtab = NULL;
    uint64_t le_vm = 0, le_off = 0;
    int have_le = 0;

    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)p;
        if (lc->cmdsize < sizeof(*lc)) break;
        if (lc->cmd == LC_SYMTAB) {
            symtab = (const struct symtab_command *)p;
        } else if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)p;
            if (strcmp(seg->segname, "__LINKEDIT") == 0) {
                le_vm = seg->vmaddr;
                le_off = seg->fileoff;
                have_le = 1;
            }
        }
        p += lc->cmdsize;
    }
    if (!symtab || !have_le) return 0;

    uintptr_t le_base = (uintptr_t)(le_vm + (uint64_t)slide - le_off);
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

/* Exported for offline fail-closed unit testing */
__attribute__((visibility("default")))
int mw4_rt_verify_words4(const uint32_t got[4], const uint32_t expected[4])
{
    return (memcmp(got, expected, 16) == 0) ? 1 : 0;
}

__attribute__((visibility("default")))
int mw4_rt_verify_words2(const uint32_t got[2], const uint32_t expected[2])
{
    return (memcmp(got, expected, 8) == 0) ? 1 : 0;
}

/* Verify _IRCompilerSetCompatibilityFlags 11-word tail (+0x30..+0x58, fail-closed). */
__attribute__((visibility("default")))
int mw4_rt_verify_compat_tail(const uint32_t got[11])
{
    return (memcmp(got, kExpectedIRCompatTail, sizeof(kExpectedIRCompatTail)) == 0) ? 1 : 0;
}

/* Verify D3DMetal ngx::reactiveMaskMode() ARM64 body (20 words, fail-closed). */
__attribute__((visibility("default")))
int mw4_rt_verify_reactive_mode_body(const uint32_t got[20])
{
    if (got[0]  != 0xa9be4ff4U) return 0; /* stp    x20, x19, [sp, #-0x20]! */
    if (got[1]  != 0xa9017bfdU) return 0; /* stp    x29, x30, [sp, #0x10] */
    if ((got[2] & 0x9F00001FU) != 0x90000008U) return 0; /* adrp x8, page */
    if ((got[3] & 0xFFC003FFU) != 0x91000108U) return 0; /* add  x8, x8, #off */
    if (got[4]  != 0x38bfc108U) return 0; /* ldaprb w8, [x8] */
    if ((got[5] & 0x9F00001FU) != 0x90000013U) return 0; /* adrp x19, page */
    if (got[6]  != 0x360000a8U) return 0; /* tbz    w8, #0, +0x14 */
    if ((got[7] & 0xFFC003FFU) != 0xB9400260U) return 0; /* ldr  w0, [x19, #off] */
    if (got[8]  != 0xa9417bfdU) return 0; /* ldp    x29, x30, [sp, #0x10] */
    if (got[9]  != 0xa8c24ff4U) return 0; /* ldp    x20, x19, [sp], #0x20 */
    if (got[10] != 0xd65f03c0U) return 0; /* ret */
    if (got[15] != 0x52834020U) return 0; /* mov    w0, #0x1a01 (macOS 26.1) */
    if (got[17] != 0x52800048U) return 0; /* mov    w8, #0x2 */
    if (got[18] != 0x7100001fU) return 0; /* cmp    w0, #0x0 */
    if (got[19] != 0x1a9f1108U) return 0; /* csel   w8, w8, wzr, ne */
    return 1;
}

static uint32_t parse_stage_mask(const char *s, uint32_t default_mask, uint32_t fallback_mask)
{
    if (!s || !s[0]) return default_mask;
    char *end = NULL;
    unsigned long num = strtoul(s, &end, 0);
    if (end != s && end && *end == '\0') {
        return (uint32_t)(num & SIL_BC_STAGE_MASK_ALL);
    }
    if (strcasecmp(s, "all") == 0)      return SIL_BC_STAGE_MASK_ALL;
    if (strcasecmp(s, "none") == 0)     return 0U;
    if (strcasecmp(s, "graphics") == 0) return SIL_BC_STAGE_MASK_GRAPHICS;

    uint32_t mask = 0U;
    const char *p = s;
    while (*p) {
        while (*p == ' ' || *p == ',' || *p == '|' || *p == '+') p++;
        if (!*p) break;
        const char *st = p;
        while (*p && *p != ',' && *p != '|' && *p != '+' && *p != ' ') p++;
        size_t len = (size_t)(p - st);
        if (len == 0) continue;
        if ((len == 2 && strncasecmp(st, "vs", 2) == 0) ||
            (len == 6 && strncasecmp(st, "vertex", 6) == 0)) {
            mask |= (1U << 1);
        } else if ((len == 2 && (strncasecmp(st, "fs", 2) == 0 || strncasecmp(st, "ps", 2) == 0)) ||
                   (len == 8 && strncasecmp(st, "fragment", 8) == 0) ||
                   (len == 5 && strncasecmp(st, "pixel", 5) == 0)) {
            mask |= (1U << 2);
        } else if ((len == 2 && strncasecmp(st, "hs", 2) == 0) ||
                   (len == 4 && strncasecmp(st, "hull", 4) == 0)) {
            mask |= (1U << 3);
        } else if ((len == 2 && strncasecmp(st, "ds", 2) == 0) ||
                   (len == 6 && strncasecmp(st, "domain", 6) == 0)) {
            mask |= (1U << 4);
        } else if ((len == 2 && strncasecmp(st, "ms", 2) == 0) ||
                   (len == 4 && strncasecmp(st, "mesh", 4) == 0)) {
            mask |= (1U << 5);
        } else if ((len == 2 && strncasecmp(st, "as", 2) == 0) ||
                   (len == 13 && strncasecmp(st, "amplification", 13) == 0)) {
            mask |= (1U << 6);
        } else if ((len == 2 && strncasecmp(st, "gs", 2) == 0) ||
                   (len == 8 && strncasecmp(st, "geometry", 8) == 0)) {
            mask |= (1U << 7);
        } else if ((len == 2 && strncasecmp(st, "cs", 2) == 0) ||
                   (len == 7 && strncasecmp(st, "compute", 7) == 0)) {
            mask |= (1U << 8);
        } else if (len == 8 && strncasecmp(st, "graphics", 8) == 0) {
            mask |= SIL_BC_STAGE_MASK_GRAPHICS;
        } else {
            fprintf(stderr, "[mw4-rt] unrecognized stage mask '%s'; falling back to 0x%03x\n",
                    s, fallback_mask);
            fflush(stderr);
            return fallback_mask;
        }
    }
    return mask & SIL_BC_STAGE_MASK_ALL;
}

/* =========================================================================
 * Hook 1: Per-Stage D3DM_BOUNDS_CHECK (D3DMStageCache::CompileAndLinkStage)
 * ========================================================================= */

__attribute__((visibility("default")))
void mw4_rt_stage_bc_apply_c(void *ir_compiler, uint32_t stage)
{
    uint32_t idx = (stage < SIL_BC_MAX_STAGES - 1U) ? stage : (SIL_BC_MAX_STAGES - 1U);
    uint8_t want_bc = 1U;
    if (stage >= 1U && stage <= 8U) {
        want_bc = ((g_mw4_rt_stage_bc_mask & (1U << stage)) != 0U) ? 1U : 0U;
    }

    if (ir_compiler != NULL) {
        if (g_bc_mask_enabled &&
            atomic_load_explicit(&g_mw4_rt_ir_verified, memory_order_relaxed)) {
            uint8_t *bc_byte = (uint8_t *)ir_compiler + IR_COMPILER_BOUNDS_CHECK_OFFSET;
            if (*bc_byte != want_bc) {
                *bc_byte = want_bc;
            }
        }
        if (g_mw4_rt_ir_flush_frag_nan >= 0) {
            mw4_ir_set_bool_fn fn_ffn =
                atomic_load_explicit(&g_mw4_rt_ir_ffn_fn, memory_order_acquire);
            if (fn_ffn != NULL) {
                fn_ffn(ir_compiler, g_mw4_rt_ir_flush_frag_nan != 0);
            }
        }
        if (g_mw4_rt_sample_nan_active &&
            atomic_load_explicit(&g_mw4_rt_ir_nan_verified, memory_order_relaxed)) {
            uint8_t want_nan = 1U;
            if (stage >= 1U && stage <= 8U) {
                want_nan = ((g_mw4_rt_sample_nan_mask & (1U << stage)) != 0U) ? 1U : 0U;
            }
            uint8_t *nan_byte = (uint8_t *)ir_compiler + IR_COMPILER_SAMPLE_NAN_OFFSET;
            if (*nan_byte != want_nan) {
                *nan_byte = want_nan;
            }
        }
        if (g_mw4_rt_ir_unaligned_typed >= 0 &&
            atomic_load_explicit(&g_mw4_rt_ir_unaligned_verified, memory_order_relaxed)) {
            uint8_t want = (uint8_t)g_mw4_rt_ir_unaligned_typed;
            uint8_t *p = (uint8_t *)ir_compiler + IR_COMPILER_UNALIGNED_TYPED_OFFSET;
            if (*p != want) {
                *p = want;
            }
        }
        if (g_mw4_rt_ir_reduce_sincos >= 0 &&
            atomic_load_explicit(&g_mw4_rt_ir_sincos_verified, memory_order_relaxed)) {
            uint8_t want = (uint8_t)g_mw4_rt_ir_reduce_sincos;
            uint8_t *p = (uint8_t *)ir_compiler + IR_COMPILER_REDUCE_SINCOS_OFFSET;
            if (*p != want) {
                *p = want;
            }
        }
        if (g_mw4_rt_ir_float_to_unorm >= 0 &&
            atomic_load_explicit(&g_mw4_rt_ir_ftu_verified, memory_order_relaxed)) {
            uint8_t want = (uint8_t)g_mw4_rt_ir_float_to_unorm;
            uint8_t *p = (uint8_t *)ir_compiler + IR_COMPILER_FLOAT_TO_UNORM_OFFSET;
            if (*p != want) {
                *p = want;
            }
        }
        if (g_mw4_rt_ir_coherent_active &&
            atomic_load_explicit(&g_mw4_rt_ir_coherent_verified, memory_order_relaxed)) {
            uint8_t want_coh = 1U;
            if (stage >= 1U && stage <= 8U) {
                want_coh = ((g_mw4_rt_ir_coherent_mask & (1U << stage)) != 0U) ? 1U : 0U;
            }
            uint8_t *p = (uint8_t *)ir_compiler + IR_COMPILER_COHERENT_OFFSET;
            if (*p != want_coh) {
                *p = want_coh;
            }
        }
        if (g_mw4_rt_compat_clear_mask != 0U &&
            atomic_load_explicit(&g_mw4_rt_ir_compat_tail_verified, memory_order_relaxed) &&
            stage >= 1U && stage <= 8U &&
            ((g_mw4_rt_compat_stage_mask & (1U << stage)) != 0U)) {
            if (g_mw4_rt_compat_clear_mask & 0x080U) {
                *((uint8_t *)ir_compiler + IR_COMPILER_COMPAT_BIT7_OFFSET) = 0U;
            }
            if (g_mw4_rt_compat_clear_mask & 0x100U) {
                *((uint8_t *)ir_compiler + IR_COMPILER_COMPAT_BIT8_OFFSET) = 0U;
            }
            if (g_mw4_rt_compat_clear_mask & 0x200U) {
                *((uint8_t *)ir_compiler + IR_COMPILER_COMPAT_BIT9_OFFSET) = 0U;
            }
            if (g_mw4_rt_compat_clear_mask & 0x400U) {
                *((uint8_t *)ir_compiler + IR_COMPILER_COMPAT_BIT10_OFFSET) = 0U;
            }
        }
    }

    if (want_bc) {
        atomic_fetch_add_explicit(&g_stage_bc1[idx], 1ULL, memory_order_relaxed);
    } else {
        atomic_fetch_add_explicit(&g_stage_bc0[idx], 1ULL, memory_order_relaxed);
    }

    if (g_verbose) {
        uint64_t bit = 1ULL << idx;
        uint64_t seen = atomic_fetch_or_explicit(&g_stage_first_logged, bit, memory_order_relaxed);
        if ((seen & bit) == 0ULL) {
            fprintf(stderr, "[mw4-rt] stage=%u (%s) -> boundsCheck=%u (mask=0x%03x)\n",
                    stage, kStageNames[idx], (unsigned)want_bc, g_mw4_rt_stage_bc_mask);
            fflush(stderr);
        }
    }
}

static void log_stage_summary_atexit(void)
{
    if (!g_verbose || !atomic_load_explicit(&g_mw4_rt_stage_bc_patched, memory_order_acquire)) return;
    uint64_t total = 0;
    for (uint32_t i = 0; i < SIL_BC_MAX_STAGES; i++) {
        total += atomic_load_explicit(&g_stage_bc1[i], memory_order_relaxed);
        total += atomic_load_explicit(&g_stage_bc0[i], memory_order_relaxed);
    }
    fprintf(stderr, "[mw4-rt] stage-bc summary mask=0x%03x total=%llu",
            g_mw4_rt_stage_bc_mask, (unsigned long long)total);
    for (uint32_t i = 1; i <= 8; i++) {
        uint64_t c1 = atomic_load_explicit(&g_stage_bc1[i], memory_order_relaxed);
        uint64_t c0 = atomic_load_explicit(&g_stage_bc0[i], memory_order_relaxed);
        if (c1 || c0) {
            fprintf(stderr, " %s(bc1=%llu,bc0=%llu)", kStageNames[i],
                    (unsigned long long)c1, (unsigned long long)c0);
        }
    }
    fprintf(stderr, "\n");
    fflush(stderr);
}

static int verify_ir_setter2(const struct mach_header_64 *mh, intptr_t slide,
                             const char *sym, const uint32_t expected[2])
{
    uint64_t addr = find_macho_sym(mh, slide, sym);
    if (!addr) return 0;
    uint32_t got[2] = {0};
    return safe_read(addr, got, sizeof(got)) && mw4_rt_verify_words2(got, expected);
}

static int ir_hook_ready(void)
{
    if (atomic_load_explicit(&g_mw4_rt_ir_verified, memory_order_acquire)) return 1;
    if (g_mw4_rt_ir_flush_frag_nan >= 0 &&
        atomic_load_explicit(&g_mw4_rt_ir_ffn_verified, memory_order_acquire)) {
        return 1;
    }
    return 0;
}

static void verify_metalirconverter(const struct mach_header_64 *mh, intptr_t slide)
{
    if (!atomic_load_explicit(&g_mw4_rt_ir_ffn_verified, memory_order_acquire)) {
        uint64_t p_ffn = find_macho_sym(mh, slide,
                "__Z37IRCompilerFlushFragmentColorNanToZeroP10IRCompilerb");
        if (p_ffn) {
            atomic_store_explicit(&g_mw4_rt_ir_ffn_fn,
                                  (mw4_ir_set_bool_fn)(uintptr_t)p_ffn,
                                  memory_order_release);
            atomic_store_explicit(&g_mw4_rt_ir_ffn_verified, 1, memory_order_release);
        } else if (g_mw4_rt_ir_flush_frag_nan >= 0) {
            fprintf(stderr, "[mw4-rt] fail-closed: libmetalirconverter IRCompilerFlushFragmentColorNanToZero missing\n");
            fflush(stderr);
        }
    }

    if (atomic_load_explicit(&g_mw4_rt_ir_verified, memory_order_acquire)) return;
    uint64_t p_compat = find_macho_sym(mh, slide, "_IRCompilerSetCompatibilityFlags");
    if (!p_compat) return;

    uint32_t got[23] = {0};
    if (!safe_read(p_compat, got, 16) || !mw4_rt_verify_words4(got, kExpectedIRCompatPrefix)) {
        fprintf(stderr, "[mw4-rt] fail-closed: libmetalirconverter IRCompilerSetCompatibilityFlags mismatch\n");
        fflush(stderr);
        return;
    }

    /* Optionally verify +0x66 (D3DM_SAMPLE_NAN_TO_ZERO, compat bit 5 -> lane 1 of stur s0, [x0, #0x65]) */
    if (safe_read(p_compat, got, 12 * sizeof(uint32_t)) &&
        got[4] == 0x0e020c20U && /* dup.4h v0, w1 */
        got[5] == 0x2f07b7e0U && /* bic.4h v0, #0xff, lsl #8 */
        (got[6] & 0x9F00001FU) == 0x90000008U && /* adrp x8, page */
        (got[7] & 0xFFC003FFU) == 0xFD400101U && /* ldr d1, [x8, #off] */
        got[8] == 0x2e614400U && /* ushl.4h v0, v0, v1 */
        got[9] == 0x2f0797c0U && /* bic.4h v0, #0xfe */
        got[10] == 0x0e001800U && /* uzp1.8b v0, v0, v0 */
        got[11] == 0xbc065000U) { /* stur s0, [x0, #0x65] */
        uint32_t adrp = got[6], ldr = got[7];
        int64_t immlo = (int64_t)((adrp >> 29) & 3U);
        int64_t immhi = (int64_t)((adrp >> 5) & 0x7FFFFU);
        int64_t imm = (immhi << 2) | immlo;
        if (imm & (1LL << 20)) imm -= (1LL << 21);
        uint64_t page = ((p_compat + 24ULL) & ~0xFFFULL) + (uint64_t)(imm << 12);
        uint64_t off12 = (uint64_t)((ldr >> 10) & 0xFFFU) * 8ULL;
        int16_t shifts[4] = {0};
        if (safe_read(page + off12, shifts, sizeof(shifts)) &&
            shifts[0] == -1 && shifts[1] == -5 && shifts[2] == -2 && shifts[3] == -3) {
            atomic_store_explicit(&g_mw4_rt_ir_nan_verified, 1, memory_order_release);
        }
    }

    /* Independently fail-closed verify +0x6a..+0x6d (compat bits 7..10) 11-word tail */
    if (safe_read(p_compat, got, sizeof(got)) && mw4_rt_verify_compat_tail(&got[12])) {
        atomic_store_explicit(&g_mw4_rt_ir_compat_tail_verified, 1, memory_order_release);
    }

    /* Independently fail-closed verify each opt-in IRCompiler 2-word setter */
    if (verify_ir_setter2(mh, slide,
            "__Z38IRCompilerSupportUnAlignedTypedBuffersP10IRCompilerb",
            kExpectedIRUnalignedTyped)) {
        atomic_store_explicit(&g_mw4_rt_ir_unaligned_verified, 1, memory_order_release);
    }
    if (verify_ir_setter2(mh, slide,
            "__Z36IRCompilerReduceLargeSinCosArgumentsP10IRCompilerb",
            kExpectedIRReduceSinCos)) {
        atomic_store_explicit(&g_mw4_rt_ir_sincos_verified, 1, memory_order_release);
    }
    if (verify_ir_setter2(mh, slide,
            "__Z27IRCompilerPatchFloatToUnormP10IRCompilerb",
            kExpectedIRFloatToUnorm)) {
        atomic_store_explicit(&g_mw4_rt_ir_ftu_verified, 1, memory_order_release);
    }
    if (verify_ir_setter2(mh, slide,
            "__Z33IRCompilerSupportGloballyCoherentP10IRCompilerb",
            kExpectedIRCoherent)) {
        atomic_store_explicit(&g_mw4_rt_ir_coherent_verified, 1, memory_order_release);
    }

    atomic_store_explicit(&g_mw4_rt_ir_verified, 1, memory_order_release);
}

static void try_hook_d3dmetal(const struct mach_header_64 *mh, intptr_t slide)
{
    if (!g_stage_bc_enabled || atomic_load_explicit(&g_mw4_rt_stage_bc_patched, memory_order_acquire)) return;
    if (!ir_hook_ready()) {
        g_pending_d3dm_mh = mh;
        g_pending_d3dm_slide = slide;
        return;
    }

    uint64_t p_fn = find_macho_sym(mh, slide, kCompileAndLinkSym);
    if (!p_fn) return;

    uint32_t got[4] = {0};
    if (!safe_read(p_fn, got, sizeof(got)) || !mw4_rt_verify_words4(got, kExpectedCompilePrologue)) {
        fprintf(stderr, "[mw4-rt] fail-closed: D3DMetal CompileAndLinkStage prologue mismatch\n");
        fflush(stderr);
        return;
    }

    g_mw4_rt_orig_compile_resume = p_fn + 16ULL;
    atomic_thread_fence(memory_order_release);

    uint32_t detour[4];
    uint64_t target = (uint64_t)(uintptr_t)&mw4_rt_stage_bc_tramp;
    detour[0] = 0x58000050U; /* ldr x16, .+8 */
    detour[1] = 0xD61F0200U; /* br  x16 */
    memcpy(&detour[2], &target, sizeof(target));

    if (!patch_exec_bytes(p_fn, (const uint8_t *)detour, sizeof(detour))) {
        g_mw4_rt_orig_compile_resume = 0;
        return;
    }

    atomic_store_explicit(&g_mw4_rt_stage_bc_patched, 1, memory_order_release);
    char extra[224];
    size_t pos = 0;
    extra[0] = '\0';
    if (g_mw4_rt_sample_nan_active &&
        atomic_load_explicit(&g_mw4_rt_ir_nan_verified, memory_order_relaxed)) {
        pos += (size_t)snprintf(extra + pos, sizeof(extra) - pos, " +snm=0x%03x", g_mw4_rt_sample_nan_mask);
    }
    if (g_mw4_rt_ir_unaligned_typed >= 0 &&
        atomic_load_explicit(&g_mw4_rt_ir_unaligned_verified, memory_order_relaxed)) {
        pos += (size_t)snprintf(extra + pos, sizeof(extra) - pos, " +uat=%d", g_mw4_rt_ir_unaligned_typed);
    }
    if (g_mw4_rt_ir_reduce_sincos >= 0 &&
        atomic_load_explicit(&g_mw4_rt_ir_sincos_verified, memory_order_relaxed)) {
        pos += (size_t)snprintf(extra + pos, sizeof(extra) - pos, " +rsc=%d", g_mw4_rt_ir_reduce_sincos);
    }
    if (g_mw4_rt_ir_float_to_unorm >= 0 &&
        atomic_load_explicit(&g_mw4_rt_ir_ftu_verified, memory_order_relaxed) &&
        pos < sizeof(extra)) {
        int n = snprintf(extra + pos, sizeof(extra) - pos, " +ftu=%d", g_mw4_rt_ir_float_to_unorm);
        if (n > 0) pos += (size_t)n < (sizeof(extra) - pos) ? (size_t)n : (sizeof(extra) - pos - 1);
    }
    if (g_mw4_rt_ir_flush_frag_nan >= 0 &&
        atomic_load_explicit(&g_mw4_rt_ir_ffn_verified, memory_order_relaxed) &&
        pos < sizeof(extra)) {
        int n = snprintf(extra + pos, sizeof(extra) - pos, " +ffn=%d", g_mw4_rt_ir_flush_frag_nan);
        if (n > 0) pos += (size_t)n < (sizeof(extra) - pos) ? (size_t)n : (sizeof(extra) - pos - 1);
    }
    if (g_mw4_rt_ir_coherent_active &&
        atomic_load_explicit(&g_mw4_rt_ir_coherent_verified, memory_order_relaxed) &&
        pos < sizeof(extra)) {
        int n = snprintf(extra + pos, sizeof(extra) - pos, " +coh=0x%03x", g_mw4_rt_ir_coherent_mask);
        if (n > 0) pos += (size_t)n < (sizeof(extra) - pos) ? (size_t)n : (sizeof(extra) - pos - 1);
    }
    if (g_mw4_rt_compat_clear_mask != 0U &&
        atomic_load_explicit(&g_mw4_rt_ir_compat_tail_verified, memory_order_relaxed) &&
        pos < sizeof(extra)) {
        if (g_mw4_rt_compat_stage_mask != SIL_BC_STAGE_MASK_ALL) {
            (void)snprintf(extra + pos, sizeof(extra) - pos, " +cm=0x%x@0x%03x",
                           g_mw4_rt_compat_clear_mask, g_mw4_rt_compat_stage_mask);
        } else {
            (void)snprintf(extra + pos, sizeof(extra) - pos, " +cm=0x%x", g_mw4_rt_compat_clear_mask);
        }
    }
    if (g_bc_mask_enabled &&
        atomic_load_explicit(&g_mw4_rt_ir_verified, memory_order_relaxed)) {
        fprintf(stderr, "[mw4-rt] enabled per-stage D3DM_BOUNDS_CHECK (mask=0x%03x VS=%u FS=%u HS=%u DS=%u MS=%u AS=%u GS=%u CS=%u%s)\n",
                g_mw4_rt_stage_bc_mask,
                (g_mw4_rt_stage_bc_mask >> 1) & 1U, (g_mw4_rt_stage_bc_mask >> 2) & 1U,
                (g_mw4_rt_stage_bc_mask >> 3) & 1U, (g_mw4_rt_stage_bc_mask >> 4) & 1U,
                (g_mw4_rt_stage_bc_mask >> 5) & 1U, (g_mw4_rt_stage_bc_mask >> 6) & 1U,
                (g_mw4_rt_stage_bc_mask >> 7) & 1U, (g_mw4_rt_stage_bc_mask >> 8) & 1U,
                extra);
    } else {
        fprintf(stderr, "[mw4-rt] enabled opt-in IR overrides (%s)\n", extra[0] ? extra + 1 : "none");
    }
    fflush(stderr);
}

static void try_hook_d3dmetal_reactive_mode(const struct mach_header_64 *mh, intptr_t slide)
{
    if (g_mw4_rt_reactive_mode < 0 || g_mw4_rt_reactive_mode > 2 ||
        atomic_load_explicit(&g_mw4_rt_reactive_patched, memory_order_acquire)) {
        return;
    }

    uint64_t p_fn = find_macho_sym(mh, slide, "__ZN3ngx16reactiveMaskModeEv");
    if (!p_fn) return;

    uint32_t got[20] = {0};
    if (!safe_read(p_fn, got, sizeof(got)) || !mw4_rt_verify_reactive_mode_body(got)) {
        fprintf(stderr, "[mw4-rt] fail-closed: D3DMetal ngx::reactiveMaskMode() mismatch\n");
        fflush(stderr);
        return;
    }

    uint32_t patch[2];
    patch[0] = 0x52800000U | ((uint32_t)g_mw4_rt_reactive_mode << 5); /* mov w0, #<0|1|2> */
    patch[1] = 0xd65f03c0U;                                           /* ret */
    if (!patch_exec_bytes(p_fn, (const uint8_t *)patch, sizeof(patch))) {
        return;
    }

    atomic_store_explicit(&g_mw4_rt_reactive_patched, 1, memory_order_release);
    fprintf(stderr, "[mw4-rt] overrode D3DMetal ngx::reactiveMaskMode() -> %d (SIL_MTLFX_REACTIVE_MODE=%d)\n",
            g_mw4_rt_reactive_mode, g_mw4_rt_reactive_mode);
    fflush(stderr);
}

/* =========================================================================
 * Hook 2: winemac.so macdrv_surface_flush AB-BA Deadlock Guard
 * ========================================================================= */

static void mw4_rt_macdrv_flush_hide_view(void *hwnd)
{
    if (!hwnd || !g_wm_win_data_mutex || !g_wm_get_win_data ||
        !g_wm_release_win_data || !g_wm_set_view_hidden) {
        return;
    }
    /* Break AB-BA deadlock (win32u user_lock -> macdrv_surface_flush -> win_data_mutex vs
       macdrv_WindowPosChanged win_data_mutex -> NtUserCallHwndParam -> user_lock).
       win_data_mutex is PTHREAD_MUTEX_RECURSIVE in Wine's winemac.so. */
    if (pthread_mutex_trylock(g_wm_win_data_mutex) == 0) {
        void *data = g_wm_get_win_data(hwnd);
        if (data) {
            void *view = *(void **)((uint8_t *)data + 0x10);
            if (view) {
                g_wm_set_view_hidden(view, 1);
                *(void **)((uint8_t *)data + 0x10) = NULL;
            }
            g_wm_release_win_data(data);
        }
        pthread_mutex_unlock(g_wm_win_data_mutex);
    }
}

static int check_winemac_flush_site(uint64_t site, uint64_t p_get, uint64_t p_hid, uint64_t p_rel)
{
    uint32_t insns[11];
    if (!safe_read(site, insns, sizeof(insns))) return 0;
    if ((insns[0] & 0xFC000000U) != 0x94000000U ||
        insns[1] != 0xb4000140U ||
        insns[2] != 0xf9400808U ||
        insns[3] != 0xb40000e8U ||
        (insns[7] & 0xFC000000U) != 0x94000000U ||
        (insns[10] & 0xFC000000U) != 0x94000000U) {
        return 0;
    }
    int32_t imm0  = ((int32_t)(insns[0]  << 6)) >> 6;
    int32_t imm7  = ((int32_t)(insns[7]  << 6)) >> 6;
    int32_t imm10 = ((int32_t)(insns[10] << 6)) >> 6;
    if (site + (int64_t)imm0 * 4LL != p_get) return 0;
    if (site + 28ULL + (int64_t)imm7 * 4LL != p_hid) return 0;
    if (site + 40ULL + (int64_t)imm10 * 4LL != p_rel) return 0;
    return 1;
}

static uint64_t find_winemac_flush_site(const struct mach_header_64 *mh, intptr_t slide,
                                        uint64_t p_get, uint64_t p_hid, uint64_t p_rel)
{
    /* Fast-path check for current CrossArch winemac.so offsets */
    uint64_t fast1 = (uint64_t)(uintptr_t)mh + 0x2c620ULL;
    if (check_winemac_flush_site(fast1, p_get, p_hid, p_rel)) return fast1;
    uint64_t fast2 = (uint64_t)(uintptr_t)mh + 0x2c258ULL;
    if (check_winemac_flush_site(fast2, p_get, p_hid, p_rel)) return fast2;

    const uint8_t *lc_ptr = (const uint8_t *)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)lc_ptr;
        if (lc->cmdsize < sizeof(*lc)) break;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            const struct section_64 *sects = (const struct section_64 *)(seg + 1);
            for (uint32_t j = 0; j < seg->nsects; j++) {
                if (strncmp(sects[j].sectname, "__text", 16) != 0) continue;
                uint64_t base = (uint64_t)((intptr_t)sects[j].addr + slide);
                uint64_t sz = sects[j].size;
                for (uint64_t off = 0; off + 44ULL <= sz; off += 4ULL) {
                    uint32_t w = 0;
                    if (!safe_read(base + off, &w, 4)) break;
                    if ((w & 0xFC000000U) == 0x94000000U) {
                        int32_t imm = ((int32_t)(w << 6)) >> 6;
                        if (base + off + (int64_t)imm * 4LL == p_get &&
                            check_winemac_flush_site(base + off, p_get, p_hid, p_rel)) {
                            return base + off;
                        }
                    }
                }
            }
        }
        lc_ptr += lc->cmdsize;
    }
    return 0;
}

static void try_patch_winemac_deadlock(const struct mach_header_64 *mh, intptr_t slide)
{
    if (!g_wm_flush_enabled || atomic_load_explicit(&g_mw4_rt_wm_flush_patched, memory_order_acquire)) return;
    uint64_t p_get = find_macho_sym(mh, slide, "_get_win_data");
    uint64_t p_rel = find_macho_sym(mh, slide, "_release_win_data");
    uint64_t p_hid = find_macho_sym(mh, slide, "_macdrv_set_view_hidden");
    if (!p_get || !p_rel || !p_hid) return;

    /* Decode win_data_mutex address from _release_win_data:
       +0: cbz x0, +0x10; +4: adrp x0, page; +8: add x0, x0, #off */
    uint32_t rel_insns[3];
    if (!safe_read(p_rel, rel_insns, sizeof(rel_insns))) return;
    uint32_t adrp = rel_insns[1], addi = rel_insns[2];
    if ((adrp & 0x9F00001FU) != 0x90000000U || (addi & 0xFFC003FFU) != 0x91000000U) return;
    int64_t immlo = (int64_t)((adrp >> 29) & 3U);
    int64_t immhi = (int64_t)((adrp >> 5) & 0x7FFFFU);
    int64_t imm = (immhi << 2) | immlo;
    if (imm & (1LL << 20)) imm -= (1LL << 21);
    uint64_t page = ((p_rel + 4ULL) & ~0xFFFULL) + (uint64_t)(imm << 12);
    uint64_t off12 = (uint64_t)((addi >> 10) & 0xFFFU);
    uint64_t mutex_addr = page + off12;

    uint64_t site = find_winemac_flush_site(mh, slide, p_get, p_hid, p_rel);
    if (!site) return;

    g_wm_get_win_data = (void *(*)(void *))(uintptr_t)p_get;
    g_wm_release_win_data = (void (*)(void *))(uintptr_t)p_rel;
    g_wm_set_view_hidden = (void (*)(void *, int))(uintptr_t)p_hid;
    g_wm_win_data_mutex = (pthread_mutex_t *)(uintptr_t)mutex_addr;
    atomic_thread_fence(memory_order_release);

    uint32_t patch[6];
    patch[0] = 0x58000090U; /* ldr x16, .+16 */
    patch[1] = 0xD63F0200U; /* blr x16 */
    patch[2] = 0x14000009U; /* b +0x24 (-> site + 0x2c) */
    patch[3] = 0xD503201FU; /* nop */
    uint64_t fn_va = (uint64_t)(uintptr_t)&mw4_rt_macdrv_flush_hide_view;
    memcpy(&patch[4], &fn_va, 8);
    if (patch_exec_bytes(site, (const uint8_t *)patch, sizeof(patch))) {
        atomic_store_explicit(&g_mw4_rt_wm_flush_patched, 1, memory_order_release);
        fprintf(stderr, "[mw4-rt] guarded winemac.so macdrv_surface_flush against AB-BA deadlock\n");
        fflush(stderr);
    }
}

/* =========================================================================
 * Hook 3: ntdll.so _restore_context SIGUSR1 Guest-Stack Clobber Guard
 * ========================================================================= */

static uint64_t find_libca_3558_ret(const struct mach_header_64 *mh, intptr_t slide)
{
    if (!mh || mh->magic != MH_MAGIC_64) return 0;
    const uint8_t *lc_ptr = (const uint8_t *)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)lc_ptr;
        if (lc->cmdsize < sizeof(*lc)) break;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            const struct section_64 *sects = (const struct section_64 *)(seg + 1);
            for (uint32_t j = 0; j < seg->nsects; j++) {
                if (strncmp(sects[j].sectname, "__text", 16) != 0) continue;
                uint64_t base = (uint64_t)((intptr_t)sects[j].addr + slide);
                uint64_t sz = sects[j].size;
                for (uint64_t off = 0; off + 16ULL <= sz; off += 4ULL) {
                    uint32_t w[4];
                    if (!safe_read(base + off, w, sizeof(w))) break;
                    /* blr x8; ldr x8, [x21, #0x1788]; cbz x8, ...; strb w24, [x8] */
                    if (w[0] == 0xd63f0100U && w[1] == 0xf94bc6a8U &&
                        (w[2] & 0xff00001fU) == 0xb4000008U && w[3] == 0x39000118U) {
                        return base + off + 4ULL;
                    }
                }
            }
        }
        lc_ptr += lc->cmdsize;
    }
    return 0;
}

static void try_patch_ntdll_restore_context(void)
{
    if (!g_sigusr1_enabled ||
        atomic_load_explicit(&g_mw4_rt_ntdll_rc_patched, memory_order_acquire) ||
        !g_ntdll_mh || !g_libca_mh) {
        return;
    }

    uint64_t p_usr1 = find_macho_sym(g_ntdll_mh, g_ntdll_slide, "_usr1_handler");
    uint64_t p_rc   = find_macho_sym(g_ntdll_mh, g_ntdll_slide, "_restore_context");
    if (!p_usr1 || !p_rc) return;

    /* Verify _usr1_handler saves x20 at [x29 - 0x10] so trampoline can check amd64_ctx != NULL */
    uint32_t u_pro[7];
    if (!safe_read(p_usr1, u_pro, sizeof(u_pro))) return;
    if (u_pro[4] != 0xa9044ff4U || u_pro[5] != 0xa9057bfdU || u_pro[6] != 0x910143fdU) {
        return;
    }

    uint64_t usr1_ret = 0;
    for (uint64_t off = 0; off < 0x800ULL; off += 4ULL) {
        uint32_t insn = 0;
        if (!safe_read(p_usr1 + off, &insn, 4)) break;
        if ((insn & 0xFC000000U) == 0x94000000U) {
            int32_t imm26 = ((int32_t)(insn << 6)) >> 6;
            if (p_usr1 + off + (int64_t)imm26 * 4LL == p_rc) {
                usr1_ret = p_usr1 + off + 4ULL;
                break;
            }
        }
    }
    if (!usr1_ret) return;

    uint64_t libca_ret = find_libca_3558_ret(g_libca_mh, g_libca_slide);
    if (!libca_ret) return;

    /* Verify _restore_context + 0x1c..+0x28:
       ldr x0, [x1, #0x108]; bl _is_emulated_code; ldr x8, [x21, #0x100]; cbz w0, direct */
    uint64_t site = p_rc + 0x1cULL;
    uint32_t orig[4];
    if (!safe_read(site, orig, sizeof(orig))) return;
    if (orig[0] != 0xf9408420U || (orig[1] & 0xFC000000U) != 0x94000000U ||
        orig[2] != 0xf94082a8U || (orig[3] & 0xFF00001FU) != 0x34000000U) {
        return;
    }
    int32_t bl_imm26 = ((int32_t)(orig[1] << 6)) >> 6;
    uint64_t is_emul_va = (site + 4ULL) + (int64_t)bl_imm26 * 4LL;
    int32_t cbz_imm19 = ((int32_t)(orig[3] << 8)) >> 13;
    uint64_t direct_va = (site + 12ULL) + (int64_t)cbz_imm19 * 4LL;
    uint64_t emul_va = site + 16ULL;

    g_mw4_rt_usr1_restore_ret   = usr1_ret & 0x0000FFFFFFFFFFFFULL;
    g_mw4_rt_libca_3558_ret     = libca_ret & 0x0000FFFFFFFFFFFFULL;
    g_mw4_rt_is_emulated_code   = is_emul_va;
    g_mw4_rt_restore_ctx_direct = direct_va;
    g_mw4_rt_restore_ctx_emul   = emul_va;
    atomic_thread_fence(memory_order_release);

    uint32_t detour[4];
    detour[0] = 0x58000050U; /* ldr x16, .+8 */
    detour[1] = 0xD61F0200U; /* br x16 */
    uint64_t tramp_va = (uint64_t)(uintptr_t)&mw4_rt_restore_context_check_tramp;
    memcpy(&detour[2], &tramp_va, 8);
    if (patch_exec_bytes(site, (const uint8_t *)detour, sizeof(detour))) {
        atomic_store_explicit(&g_mw4_rt_ntdll_rc_patched, 1, memory_order_release);
        fprintf(stderr, "[mw4-rt] guarded ntdll.so _restore_context against SIGUSR1 guest-stack clobber\n");
        fflush(stderr);
    }
}

/* =========================================================================
 * Hook 4: win32u.so _NtUserShowWindow #32770 Dialog Dismiss & Auto-Focus
 * ========================================================================= */

static void activate_cocoa_app_main(void *ctx)
{
    (void)ctx;
    void *(*fn_get_class)(const char *) = (void *(*)(const char *))dlsym(RTLD_DEFAULT, "objc_getClass");
    void *(*fn_sel)(const char *)       = (void *(*)(const char *))dlsym(RTLD_DEFAULT, "sel_registerName");
    void *fn_msg                        = dlsym(RTLD_DEFAULT, "objc_msgSend");
    if (!fn_get_class || !fn_sel || !fn_msg) return;
    void *cls = fn_get_class("NSRunningApplication");
    if (!cls) return;
    void *(*msg0)(void *, void *) = (void *(*)(void *, void *))fn_msg;
    void *app = msg0(cls, fn_sel("currentApplication"));
    if (!app) return;
    void (*msg1)(void *, void *, unsigned long) = (void (*)(void *, void *, unsigned long))fn_msg;
    /* NSApplicationActivateAllWindows | NSApplicationActivateIgnoringOtherApps = 3 */
    msg1(app, fn_sel("activateWithOptions:"), 3UL);
}

static int utf16_stripped_contains(const uint16_t *u16, int len, const char *needle)
{
    char buf[128];
    int k = 0;
    for (int i = 0; i < len && k < 127; i++) {
        if (u16[i] >= 0x20 && u16[i] < 0x7f) buf[k++] = (char)u16[i];
    }
    buf[k] = '\0';
    return strcasestr(buf, needle) != NULL;
}

static int utf16_equals_ascii(const uint16_t *u16, int len, const char *ascii)
{
    int i = 0;
    for (; ascii[i] != '\0'; i++) {
        if (i >= len || u16[i] != (uint16_t)(unsigned char)ascii[i]) return 0;
    }
    return i == len;
}

static int ascii_tolower_u16(uint16_t c)
{
    return (c >= 'A' && c <= 'Z') ? (int)(c + ('a' - 'A')) : (int)c;
}

static int utf16_equals_ascii_ci(const uint16_t *u16, int len, const char *ascii)
{
    int i = 0;
    for (; ascii[i] != '\0'; i++) {
        if (i >= len) return 0;
        if (ascii_tolower_u16(u16[i]) != ascii_tolower_u16((uint16_t)(unsigned char)ascii[i])) {
            return 0;
        }
    }
    return i == len;
}

static void utf16_to_ascii_preview(const uint16_t *u16, int len, char *out, int max_out)
{
    if (max_out <= 0) return;
    int k = (len > 0 && len < max_out - 1) ? len : (len > 0 ? max_out - 1 : 0);
    for (int i = 0; i < k; i++) {
        out[i] = (u16[i] >= 0x20 && u16[i] < 0x7f) ? (char)u16[i] : '?';
    }
    out[k] = '\0';
}

__attribute__((visibility("default")))
void mw4_rt_post_show_window_c(void *hwnd, int cmd)
{
    if (cmd == 0 || !hwnd || !g_w32_get_text) return;

    uint16_t title[128];
    int n = g_w32_get_text(hwnd, title, 128);
    uint16_t cls_buf[64];
    int clen = 0;
    if (g_w32_get_class) {
        WinUnicodeString us;
        us.Length = 0;
        us.MaximumLength = (uint16_t)sizeof(cls_buf);
        us.pad = 0;
        us.Buffer = cls_buf;
        clen = g_w32_get_class(hwnd, 0, &us);
    }

    if (g_verbose && (n > 0 || clen > 0) && atomic_fetch_add(&g_show_win_log_cnt, 1) < 24) {
        char ascii_title[65], ascii_cls[65];
        utf16_to_ascii_preview(title, n, ascii_title, sizeof(ascii_title));
        utf16_to_ascii_preview(cls_buf, clen, ascii_cls, sizeof(ascii_cls));
        fprintf(stderr, "[mw4-rt] ShowWindow hwnd=%p cmd=%d class=\"%s\" title=\"%s\"\n",
                hwnd, cmd, ascii_cls, ascii_title);
        fflush(stderr);
    }

    if (clen <= 0) return;
    int is_dialog = utf16_equals_ascii(cls_buf, clen, "#32770");

    if (g_dialog_guard_enabled && g_w32_post_msg && is_dialog && n > 0) {
        int is_optimal = utf16_equals_ascii_ci(title, n, "Set Optimal Settings?") ||
                         utf16_stripped_contains(title, n, "Set Optimal Settings");
        int is_safe    = utf16_equals_ascii_ci(title, n, "Run in Safe Mode?") ||
                         utf16_stripped_contains(title, n, "Run in Safe Mode");
        if (is_optimal || is_safe) {
            void *prev = atomic_exchange_explicit(&g_last_dismissed_dialog, hwnd, memory_order_acq_rel);
            if (prev != hwnd) {
                g_w32_post_msg(hwnd, 0x0111U /* WM_COMMAND */, 7 /* IDNO */, 0);
                fprintf(stderr, "[mw4-rt] auto-dismissed \"%s\" dialog (IDNO)\n",
                        is_safe ? "Run in Safe Mode?" : "Set Optimal Settings?");
                fflush(stderr);
            }
        }
    }

    if (g_auto_focus_enabled && !is_dialog &&
        !utf16_equals_ascii_ci(cls_buf, clen, "ConsoleWindowClass")) {
        int match_focus =
            utf16_equals_ascii_ci(cls_buf, clen, "CoD") ||
            utf16_equals_ascii_ci(cls_buf, clen, "IW9") ||
            utf16_equals_ascii_ci(cls_buf, clen, "IW10") ||
            utf16_equals_ascii_ci(cls_buf, clen, "SP26") ||
            utf16_stripped_contains(cls_buf, clen, "CoD Splash Screen") ||
            utf16_stripped_contains(cls_buf, clen, "Call of Duty") ||
            (n > 0 && (utf16_stripped_contains(title, n, "Call of Duty") ||
                       utf16_stripped_contains(title, n, "Modern Warfare")));
        if (match_focus) {
            void *prev_fg = atomic_exchange_explicit(&g_last_focused_hwnd, hwnd, memory_order_acq_rel);
            if (prev_fg != hwnd) {
                if (g_w32_set_fg) g_w32_set_fg(hwnd);
                dispatch_async_f(dispatch_get_main_queue(), NULL, activate_cocoa_app_main);
                fprintf(stderr, "[mw4-rt] activated Modern Warfare 4 window (hwnd=%p)\n", hwnd);
                fflush(stderr);
            }
        }
    }
}

static void try_hook_win32u_show_window(const struct mach_header_64 *mh, intptr_t slide)
{
    if ((!g_dialog_guard_enabled && !g_auto_focus_enabled) ||
        atomic_load_explicit(&g_mw4_rt_show_win_patched, memory_order_acquire)) {
        return;
    }

    uint64_t p_sw  = find_macho_sym(mh, slide, "_NtUserShowWindow");
    uint64_t p_txt = find_macho_sym(mh, slide, "_NtUserInternalGetWindowText");
    uint64_t p_cls = find_macho_sym(mh, slide, "_NtUserGetClassName");
    uint64_t p_pm  = find_macho_sym(mh, slide, "_NtUserPostMessage");
    uint64_t p_fg  = find_macho_sym(mh, slide, "_NtUserSetForegroundWindow");
    if (!p_sw || !p_txt || !p_cls || !p_pm) return;

    uint32_t orig[4] = {0};
    if (!safe_read(p_sw, orig, sizeof(orig)) ||
        !mw4_rt_verify_words4(orig, kExpectedShowWindowPrologue)) {
        return;
    }

    g_w32_get_text  = (int (*)(void *, uint16_t *, int))(uintptr_t)p_txt;
    g_w32_get_class = (int (*)(void *, int, WinUnicodeString *))(uintptr_t)p_cls;
    g_w32_post_msg  = (int (*)(void *, uint32_t, uintptr_t, intptr_t))(uintptr_t)p_pm;
    if (p_fg) g_w32_set_fg = (int (*)(void *))(uintptr_t)p_fg;
    g_mw4_rt_orig_show_win_resume = p_sw + 16ULL;
    atomic_thread_fence(memory_order_release);

    uint32_t detour[4];
    uint64_t hook_va = (uint64_t)(uintptr_t)&mw4_rt_show_window_tramp;
    detour[0] = 0x58000050U; /* ldr x16, .+8 */
    detour[1] = 0xD61F0200U; /* br  x16 */
    memcpy(&detour[2], &hook_va, 8);
    if (patch_exec_bytes(p_sw, (const uint8_t *)detour, sizeof(detour))) {
        atomic_store_explicit(&g_mw4_rt_show_win_patched, 1, memory_order_release);
        fprintf(stderr, "[mw4-rt] guarded win32u.so _NtUserShowWindow (dialog=%d focus=%d)\n",
                g_dialog_guard_enabled, g_auto_focus_enabled);
        fflush(stderr);
    } else {
        g_mw4_rt_orig_show_win_resume = 0;
    }
}

/* =========================================================================
 * dyld Image Callback & Constructor
 * ========================================================================= */

static void on_image_added(const struct mach_header *mh, intptr_t slide)
{
    if (!mh || mh->magic != MH_MAGIC_64) return;

    Dl_info dli;
    if (!dladdr(mh, &dli) || !dli.dli_fname) return;
    const char *fname = dli.dli_fname;
    const struct mach_header_64 *mh64 = (const struct mach_header_64 *)mh;

    /* Hook 1: libmetalirconverter.dylib + D3DMetal.framework/D3DMetal */
    if (g_stage_bc_enabled && !atomic_load_explicit(&g_mw4_rt_stage_bc_patched, memory_order_acquire)) {
        if ((!atomic_load_explicit(&g_mw4_rt_ir_verified, memory_order_acquire) ||
             !atomic_load_explicit(&g_mw4_rt_ir_ffn_verified, memory_order_acquire)) &&
            strcasestr(fname, "libmetalirconverter.dylib")) {
            verify_metalirconverter(mh64, slide);
            if (ir_hook_ready() && g_pending_d3dm_mh) {
                try_hook_d3dmetal(g_pending_d3dm_mh, g_pending_d3dm_slide);
            }
        }
        if (strcasestr(fname, "D3DMetal.framework") &&
            !strcasestr(fname, "libmetalirconverter") &&
            !strcasestr(fname, "libdxcompiler") &&
            !strcasestr(fname, "libdxilconv") &&
            !strcasestr(fname, "libdxccontainer")) {
            try_hook_d3dmetal(mh64, slide);
        }
    }

    /* Hook 1b: opt-in D3DMetal ngx::reactiveMaskMode() override */
    if (g_mw4_rt_reactive_mode >= 0 &&
        !atomic_load_explicit(&g_mw4_rt_reactive_patched, memory_order_acquire) &&
        strcasestr(fname, "D3DMetal.framework") &&
        !strcasestr(fname, "libmetalirconverter") &&
        !strcasestr(fname, "libdxcompiler") &&
        !strcasestr(fname, "libdxilconv") &&
        !strcasestr(fname, "libdxccontainer")) {
        try_hook_d3dmetal_reactive_mode(mh64, slide);
    }

    /* Hook 2: winemac.so */
    if (g_wm_flush_enabled &&
        !atomic_load_explicit(&g_mw4_rt_wm_flush_patched, memory_order_acquire) &&
        strcasestr(fname, "winemac.so")) {
        try_patch_winemac_deadlock(mh64, slide);
    }

    /* Hook 3: ntdll.so + libcrossarchitecture.so */
    if (g_sigusr1_enabled &&
        !atomic_load_explicit(&g_mw4_rt_ntdll_rc_patched, memory_order_acquire)) {
        if (!g_ntdll_mh && strcasestr(fname, "ntdll.so")) {
            g_ntdll_mh = mh64;
            g_ntdll_slide = slide;
            try_patch_ntdll_restore_context();
        }
        if (!g_libca_mh && strcasestr(fname, "libcrossarchitecture.so")) {
            g_libca_mh = mh64;
            g_libca_slide = slide;
            try_patch_ntdll_restore_context();
        }
    }

    /* Hook 4: win32u.so */
    if ((g_dialog_guard_enabled || g_auto_focus_enabled) &&
        !atomic_load_explicit(&g_mw4_rt_show_win_patched, memory_order_acquire) &&
        strcasestr(fname, "win32u.so")) {
        try_hook_win32u_show_window(mh64, slide);
    }
}

__attribute__((constructor))
static void mw4_runtime_init(void)
{
    if (env_is_zero("MW4_RUNTIME_GUARD") || env_is_zero("MW4_RUNTIME_ARM64")) return;
    if (!is_target_process()) return;

    g_bc_mask_enabled      = !env_is_zero("SIL_STAGE_BC") && !env_is_zero("MW4_STAGE_BC") && !env_is_zero("D3DM_BOUNDS_CHECK");
    g_wm_flush_enabled     = !env_is_zero("MW4_SURFACE_FLUSH_GUARD");
    g_sigusr1_enabled      = !env_is_zero("MW4_SIGUSR1_GUARD");
    g_dialog_guard_enabled = !env_is_zero("MW4_DIALOG_GUARD") && !env_is_zero("MW4_PERF_TUNE");
    g_auto_focus_enabled   = !env_is_zero("MW4_AUTO_FOCUS");
    int ds_enabled         = !env_is_zero("MW4_DIRECT_SCANOUT");
    g_verbose              = env_is_one("MW4_RUNTIME_VERBOSE") || env_is_one("SIL_BC_STAGE_VERBOSE");

    const char *nan_env = getenv("SIL_SAMPLE_NAN_STAGE_MASK");
    if (nan_env && nan_env[0]) {
        g_mw4_rt_sample_nan_mask = parse_stage_mask(nan_env,
                                                    SIL_BC_STAGE_MASK_ALL,
                                                    SIL_BC_STAGE_MASK_ALL);
        g_mw4_rt_sample_nan_active = 1;
    }

    g_mw4_rt_ir_unaligned_typed = parse_opt_bool_env("SIL_IR_UNALIGNED_TYPED");
    g_mw4_rt_ir_reduce_sincos   = parse_opt_bool_env("SIL_IR_REDUCE_SINCOS");
    g_mw4_rt_ir_float_to_unorm  = parse_opt_bool_env("SIL_IR_FLOAT_TO_UNORM");
    g_mw4_rt_ir_flush_frag_nan  = parse_opt_bool_env("SIL_IR_FLUSH_FRAG_NAN");
    const char *coh_env = getenv("SIL_IR_COHERENT_MASK");
    if (coh_env && coh_env[0]) {
        g_mw4_rt_ir_coherent_mask = parse_stage_mask(coh_env,
                                                     SIL_BC_STAGE_MASK_ALL,
                                                     SIL_BC_STAGE_MASK_ALL);
        g_mw4_rt_ir_coherent_active = 1;
    }

    g_mw4_rt_compat_clear_mask = parse_opt_compat_clear_env("SIL_IR_COMPAT_CLEAR_MASK");
    if (g_mw4_rt_compat_clear_mask != 0U) {
        const char *cms_env = getenv("SIL_IR_COMPAT_STAGE_MASK");
        g_mw4_rt_compat_stage_mask = parse_stage_mask(cms_env,
                                                      SIL_BC_STAGE_MASK_ALL,
                                                      SIL_BC_STAGE_MASK_ALL);
    }

    g_mw4_rt_reactive_mode = parse_opt_reactive_mode_env("SIL_MTLFX_REACTIVE_MODE");

    int any_extra_ir = g_mw4_rt_sample_nan_active ||
                       (g_mw4_rt_ir_unaligned_typed >= 0) ||
                       (g_mw4_rt_ir_reduce_sincos >= 0) ||
                       (g_mw4_rt_ir_float_to_unorm >= 0) ||
                       (g_mw4_rt_ir_flush_frag_nan >= 0) ||
                       g_mw4_rt_ir_coherent_active ||
                       (g_mw4_rt_compat_clear_mask != 0U);
    g_stage_bc_enabled = g_bc_mask_enabled || any_extra_ir;

    int any_c_hook = g_stage_bc_enabled || (g_mw4_rt_reactive_mode >= 0) ||
                     g_wm_flush_enabled || g_sigusr1_enabled ||
                     g_dialog_guard_enabled || g_auto_focus_enabled;
    if (!any_c_hook && !ds_enabled) {
        return;
    }

    if (ds_enabled) {
        mw4_direct_scanout_install();
        atomic_store_explicit(&g_mw4_rt_direct_scanout_armed, 1, memory_order_release);
    }

    if (!any_c_hook) {
        return;
    }

    const char *bc_env = getenv("SIL_BC_STAGE_MASK");
    if (!bc_env || !bc_env[0]) bc_env = getenv("MW4_BC_STAGE_MASK");
    g_mw4_rt_stage_bc_mask = parse_stage_mask(bc_env,
                                              SIL_BC_STAGE_MASK_COMPUTE_ONLY,
                                              SIL_BC_STAGE_MASK_ALL);

    if (g_stage_bc_enabled) {
        atexit(log_stage_summary_atexit);
    }
    _dyld_register_func_for_add_image(on_image_added);
}

/* =========================================================================
 * Hook 6: Opt-in CDN Sentinel DNS Interposer (DYLD_INTERPOSE getaddrinfo)
 * =========================================================================
 * Strictly gated on MW4_CDN_PROXY_PORT=1..65535 (instant pass-through when
 * unset). Redirects ONLY cod-assets.cdn.callofduty.com and
 * cod-assets.cdn.blizzard.com to loopback sentinel 127.0.26.1 (or
 * ::ffff:127.0.26.1 for AF_INET6) via libc's own numeric getaddrinfo() so
 * freeaddrinfo() remains 100% libc-owned.
 */

#define MW4_RT_DYLD_INTERPOSE(_replacement, _replacee) \
    __attribute__((used)) static struct { \
        const void *replacement; \
        const void *replacee; \
    } _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)(unsigned long)&_replacement, \
        (const void *)(unsigned long)&_replacee \
    };

static pthread_once_t g_mw4_rt_cdn_once   = PTHREAD_ONCE_INIT;
static int            g_mw4_rt_cdn_active = 0;

static void mw4_rt_init_cdn_proxy_once(void)
{
    const char *s = getenv("MW4_CDN_PROXY_PORT");
    if (!s || s[0] < '1' || s[0] > '9') {
        return;
    }
    unsigned long val = 0;
    for (const char *p = s; *p != '\0'; p++) {
        if (*p < '0' || *p > '9') {
            return;
        }
        val = val * 10UL + (unsigned long)(*p - '0');
        if (val > 65535UL) {
            return;
        }
    }
    if (val >= 1UL && val <= 65535UL) {
        g_mw4_rt_cdn_active = 1;
    }
}

static int mw4_rt_is_cdn_host(const char *node)
{
    if (!node || !node[0]) return 0;
    size_t len = strlen(node);
    if (len > 0 && node[len - 1] == '.') {
        len--;
    }
    static const char kHostCoD[] = "cod-assets.cdn.callofduty.com";
    static const char kHostBnet[] = "cod-assets.cdn.blizzard.com";
    if (len == sizeof(kHostCoD) - 1 && strncasecmp(node, kHostCoD, sizeof(kHostCoD) - 1) == 0) {
        return 1;
    }
    if (len == sizeof(kHostBnet) - 1 && strncasecmp(node, kHostBnet, sizeof(kHostBnet) - 1) == 0) {
        return 1;
    }
    return 0;
}

static int mw4_rt_is_http_or_unspecified_service(const char *service)
{
    if (service == NULL || service[0] == '\0') {
        return 1;
    }
    if (strcmp(service, "80") == 0 || strcasecmp(service, "http") == 0) {
        return 1;
    }
    return 0;
}

static int mw4_rt_getaddrinfo(const char *node,
                              const char *service,
                              const struct addrinfo *hints,
                              struct addrinfo **res)
{
    pthread_once(&g_mw4_rt_cdn_once, mw4_rt_init_cdn_proxy_once);

    if (!g_mw4_rt_cdn_active || node == NULL || !mw4_rt_is_cdn_host(node) ||
        !mw4_rt_is_http_or_unspecified_service(service)) {
        return getaddrinfo(node, service, hints, res);
    }

    struct addrinfo local_hints;
    if (hints != NULL) {
        local_hints = *hints;
    } else {
        memset(&local_hints, 0, sizeof(local_hints));
        local_hints.ai_family = AF_INET;
    }

    int strip_flags = AI_CANONNAME;
#ifdef AI_V4MAPPED
    strip_flags |= AI_V4MAPPED;
#endif
#ifdef AI_ALL
    strip_flags |= AI_ALL;
#endif
#ifdef AI_ADDRCONFIG
    strip_flags |= AI_ADDRCONFIG;
#endif
#ifdef AI_V4MAPPED_CFG
    strip_flags |= AI_V4MAPPED_CFG;
#endif
    local_hints.ai_flags = (local_hints.ai_flags & ~strip_flags) | AI_NUMERICHOST;

    if (hints != NULL && hints->ai_family == AF_INET6) {
        return getaddrinfo("::ffff:127.0.26.1", service, &local_hints, res);
    }

    if (local_hints.ai_family == AF_UNSPEC) {
        local_hints.ai_family = AF_INET;
    }
    return getaddrinfo("127.0.26.1", service, &local_hints, res);
}

MW4_RT_DYLD_INTERPOSE(mw4_rt_getaddrinfo, getaddrinfo)
