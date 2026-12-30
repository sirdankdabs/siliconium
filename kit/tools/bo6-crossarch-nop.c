/*
 * Siliconium: Call of Duty: Black Ops 6 Campaign (T10 / sp24-cod.exe) Native
 * ARM64 CrossArchitecture runtime interposer for Optimized Wine 12 + Apple
 * GPTK 4 (Metal 3 or 4).
 *
 * Strictly process-scoped to sp24-cod.exe by default (or an explicit
 * comma-separated executable leaf list via SIL_CROSSARCH_EXE, e.g. for
 * IW9/VMProtect titles sharing the same RVA-free CrossArchitecture runtime
 * guards; always rejects codCrashHandler, CrashLogsGenerator, bootstrapper,
 * bootstrapperCrashHandler, winedevice, wineboot, services.exe, regedit,
 * sc.exe, conhost, WerFault, wineserver, and all other helper processes).
 * Master kill switch: BO6_CROSSARCH_NOP=0 exits the constructor immediately
 * as a pure no-op. Zero game files on disk are modified.
 *
 * Modular Architecture:
 *   Tier A (default ON, Mach-O symbol + exact ARM64 instruction self-verified,
 *           ABI-independent):
 *     1. CoreAudio eCapture Direct Scanout unlock (BO6_MIC_CAPTURE=0 default;
 *        set BO6_MIC_CAPTURE=1 to restore mic capture): hooks winecoreaudio.so
 *        unix_get_endpoint_ids to return S_OK / num=0 for flow==1 (eCapture),
 *        removing macOS's persistent orange mic indicator dot so WindowServer
 *        promotes fullscreen 1x Metal presentation to Direct scanout.
 *     2. winemac.so macdrv_surface_flush AB-BA deadlock guard
 *        (BO6_WINEMAC_FIX=1 default).
 *     3. ntdll.so _restore_context SIGUSR1 guest-stack clobber guard
 *        (BO6_CA_SIGUSR1_STACK_FIX=1 default): prevents clobbering 0x390 bytes
 *        below guest RSP when libcrossarchitecture.so parks an x86-64 thread
 *        on SIGUSR1.
 *     4. win32u.so _NtUserShowWindow auto-focus (BO6_AUTO_FOCUS=1 default) and
 *        in-process #32770 "Set Optimal Settings?" / "Run in Safe Mode?"
 *        dialog auto-dismiss (BO6_DISMISS_OPTIMAL=1 default; respects
 *        BO6_PERF_TUNE=0), plus optional BO6_CA_DEBUG=1 window logging.
 *     5. Passive determine_action() GOT hook for HINT_NOP (0F 18..1F, 0F 0D),
 *        timestamp DIV/IDIV by zero, and fault-time shadow ARM64X PE
 *        .hexpthk / .text FF 25 redirect (BO6_CA_SHADOW_FF25=1 default).
 *     6. ntdll.dll ARM64EC Nt{Get,Set}ContextThread NULL-context guard
 *        (BO6_CA_NTCTX_GUARD=1 default) and RtlUnwindEx stack-aliasing guard
 *        (BO6_CA_UNWIND_FIX=1 default) for VMProtect exception & thread-context
 *        operations, plus missing Wine IPHLPAPI.DLL connectivity-hint import
 *        shims (GetNetworkConnectivityHint / NotifyNetworkConnectivityHintChange,
 *        SIL_IPHLPAPI_STUB_FIX=1 default; zero guest-executable writes).
 *     7. D3DMetal Siliconium Metal Reflex JIT v2 (BO6_REFLEX_SLEEP=1 default;
 *        opt-out via BO6_REFLEX_SLEEP=0 / SIL_REFLEX_SLEEP=0): shares the
 *        clean-room dx12-reflex-sleep.c (-DSIL_BO6_EMBEDDED_REFLEX=1) +
 *        dx12-reflex-metal4-arm64.m engine directly inside this unified dylib
 *        (preserving Inv #13; never chained with libdx12-reflex-sleep-arm64),
 *        hooking D3DMetal.framework's verified NvAPI_D3D_SetSleepMode /
 *        GetSleepStatus / Sleep / GetLatency (0x13c28) stubs plus pure static
 *        W^X Present1 (head+tail) & Metal 3/4 FrameGenerator::Evaluate relays
 *        preserving Windows TEB x18. Provides true GPU-backpressure JIT sleep
 *        (depth=0 default, gpu_cad_ms EWMA, split-queue Metal 4/3 feedback tap,
 *        bubble-safe slack loop, halved mach_wait_until + yield spin), Mach
 *        Tier-0 QoS Boost with resign-active/QOS_CLASS_UNSPECIFIED restore,
 *        500 FPS <2500us splash clamp, optional SIL_THERMAL_CAP=0, and Metal FG
 *        focus-return 100ms pipeline drain + 500ms yield (independent kill
 *        switches: SIL_REFLEX_JIT=0, SIL_REFLEX_BOOST=0,
 *        SIL_REFLEX_SPLASH_CLAMP=0, SIL_THERMAL_CAP=0, BO6_REFLEX_SLEEP=0).
 *
 *   Tier B (strict SHA-256 ABI gate via bo6-crossarch-abi.sh setting
 *           SIL_BO6_CA_ABI=gptk4b4; safe no-op otherwise):
 *     8. Universal ARM64EC unaligned guest RSP alignment (BO6_CA_SP_ALIGN=1).
 *     9. Sustained 16 KB false-sharing page promotion + pre-JIT shadow PE
 *        redirect (BO6_CA_FS_PROMOTE=1).
 *    10. Genuine x86-64 RFLAGS.TF single-step exception delivery
 *        (BO6_CA_SINGLE_STEP=1 default under gptk4b4, required for VMProtect;
 *        opt-out via BO6_CA_SINGLE_STEP=0).
 *
 *   Tier C (strictly opt-in, default OFF; zero game-specific hardcoded RVAs):
 *    11. D3DMetal D3DMStageCache::CompileHull short-circuit -> NULL
 *        (BO6_SKIP_TESS=0 default, opt-in via BO6_SKIP_TESS=1).
 *    12. Optional Bink2 synchronous decode redirect for BinkDoFrameAsyncMulti
 *        (BO6_BINK_FIX=0 default, opt-in via BO6_BINK_FIX=1; never stubs
 *        D3D12 BinkGPU texture buffer queries).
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
#include <os/lock.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#ifdef SIL_BO6_EMBEDDED_OODLE
#include "kraken_arm64.h"
#endif

typedef int      (*determine_action_fn)(uint32_t mach_thread, void *ca_ctx, void *exc_info);
typedef void     (*convert_to_x86_fn)(uint32_t mach_thread, void *ca_ctx, void *exc_info, void *x86_ctx);
typedef void     (*convert_to_arm_fn)(uint32_t mach_thread, void *ca_ctx, void *x86_ctx, void *exc_info);
typedef void     (*invalidate_region_fn)(uint32_t mach_thread, uint64_t addr, uint64_t size);
typedef int      (*is_ec_bitmap_fn)(uint64_t addr);
typedef void     (*set_gpr_state_fn)(void *ca_ctx, const void *gpr_state);
typedef void     (*init_ss_cache_fn)(void);
typedef uint64_t (*translate_or_lookup_fn)(uint32_t mach_thread, uint64_t x86_rip, uint8_t single_step);
typedef int      (*framework_init_fn)(uint32_t mach_thread, void *params);
typedef void     (*perm_mprotect_fn)(uint64_t addr, uint64_t len, int prot);
typedef void     (*perm_add_fn)(uint64_t addr, uint64_t size, uint32_t win_prot);
typedef int      (*ntuser_show_window_fn)(void *hwnd, int cmd);
typedef unsigned int (*wine_unix_call_fn)(void *args);

typedef struct {
    uint16_t Length;
    uint16_t MaximumLength;
    uint32_t pad;
    uint16_t *Buffer;
} WinUnicodeString;

typedef struct {
    uint32_t valid;
    uint32_t prot;
    uint64_t start;
    uint64_t end;
} PermResult;

extern void bo6_perm_query_neon_save(void);
extern void bo6_perm_mprotect_neon_save(void);
extern void bo6_call_orig_perm_query(void *fn, uint64_t addr, uint32_t check_host, PermResult *out);
extern void bo6_host_boundary_enter(void);
extern void bo6_host_boundary_enter_live(void);
extern void bo6_rtl_unwind_ex_tramp(void);
extern void bo6_x86_resume_tramp(void);
extern void bo6_restore_context_check_tramp(void);
extern void bo6_syscall_handler_tramp(void);

/* Shared Siliconium Metal Reflex JIT v2 engine (dx12-reflex-sleep.c compiled
 * with -DSIL_BO6_EMBEDDED_REFLEX=1 + dx12-reflex-metal4-arm64.m). */
__attribute__((visibility("hidden"))) extern void bo6_reflex_engine_init(int debug_enabled);
__attribute__((visibility("hidden"))) extern int  bo6_reflex_hook_d3dmetal(const struct mach_header_64 *mh, intptr_t slide);

/* Exported active sentinel for sibling shims (e.g. libdx12-metal4-opt-arm64.dylib
 * single-owner isolation of winemac.so / ntdll.so guards). */
atomic_int g_bo6_ca_active = 0;

uint64_t g_bo6_usr1_restore_ret = 0;
uint64_t g_bo6_libca_3558_ret = 0;
uint64_t g_bo6_is_emulated_code = 0;
uint64_t g_bo6_restore_ctx_direct = 0;
uint64_t g_bo6_restore_ctx_emul = 0;
uint32_t g_bo6_usr1_stack_fix_hits = 0;

uint64_t g_bo6_rtl_unwind_tramp = 0;
uint32_t g_bo6_unwind_ctx_idx = 0;
uint8_t  g_bo6_unwind_ctx_ring[64 * 0x500] __attribute__((aligned(64)));

int               g_bo6_is_drv_host = 0;
_Atomic uint64_t  g_bo6_dr_emul_hits = 0;
_Atomic uint64_t  g_bo6_ring0_emul_hits = 0;
_Atomic uint64_t  g_bo6_rwx_elided_total = 0;
_Atomic uint64_t  g_bo6_rwx_pass_total = 0;
_Atomic uint64_t  g_bo6_align_fast_hits = 0;
void             *g_bo6_nt_protect_vm_orig = NULL;

static int              g_align_fast_enabled = 1;
static int              g_align_jit_enabled = 0;
static int              g_align_jit_patched = 0;
typedef void (*ca_emit_u32_fn)(void *asm_buf, uint32_t insn);
static ca_emit_u32_fn   g_ca_emit_u32 = NULL;
static _Atomic uint64_t g_align_jit_emitted = 0;
static os_unfair_lock   g_align_fallback_lock = OS_UNFAIR_LOCK_INIT;
static os_unfair_lock  *g_libca_unaligned_lock = NULL;
static _Atomic uint32_t g_align_miss_logged = 0;
static _Atomic uint64_t g_align_last_log_ns = 0;
static _Atomic uint64_t g_align_prev_logged = 0;

void *g_bo6_orig_boundary = NULL;
void *g_bo6_orig_boundary_live = NULL;
void *g_bo6_sp_pad_page = NULL;
int   g_bo6_sp_align_enabled = 0;

void        *g_bo6_orig_x86_resume = NULL;
void        *g_bo6_ss_cache_hdr = NULL;
void        *g_bo6_norm_cache_hdr = NULL;
volatile int g_bo6_ss_ready = 0;

void        *g_bo6_orig_syscall_handler = NULL;
void        *g_bo6_syscall_x86_resume = NULL;
uint32_t     g_bo6_fast_ssn_ntqit = 0;
uint32_t     g_bo6_fast_ssn_asynckey = 0;

_Atomic uint64_t g_bo6_ntqit_self_hits = 0;
_Atomic uint64_t g_bo6_ntqit_remote_hits = 0;
_Atomic uint64_t g_bo6_ntqit_misses = 0;
_Atomic uint64_t g_bo6_ntqit_sysc_hits = 0;
_Atomic uint64_t g_bo6_asynckey_throttles = 0;

static determine_action_fn    g_orig_determine_action = NULL;
static convert_to_x86_fn      g_orig_convert_to_x86   = NULL;
static convert_to_arm_fn      g_orig_convert_to_arm   = NULL;
static invalidate_region_fn   g_orig_invalidate_region = NULL;
static is_ec_bitmap_fn        g_is_ec_bitmap          = NULL;
static set_gpr_state_fn       g_orig_set_gpr_state    = NULL;
static init_ss_cache_fn       g_init_ss_cache         = NULL;
static translate_or_lookup_fn g_translate_or_lookup   = NULL;
static framework_init_fn      g_orig_framework_init   = NULL;
static void                  *g_orig_perm_query       = NULL;
static perm_mprotect_fn       g_orig_perm_mprotect    = NULL;
static perm_add_fn            g_perm_tracker_add      = NULL;

static const struct mach_header_64 *g_libca_mh = NULL;
static intptr_t g_libca_slide = 0;
static const struct mach_header_64 *g_ntdll_mh = NULL;
static intptr_t g_ntdll_slide = 0;
static uint64_t g_cafw_base = 0;

static int          g_is_bo6 = -1;
static int          g_is_sp22_proc = 0;
static int          g_sp22_splash_gate_enabled = 0;
static atomic_ullong g_sp22_splash_ns = 0;
static atomic_ullong g_sp22_main_win_ns = 0;
static atomic_ullong g_sp22_splash_tid = 0;
static atomic_int    g_sp22_gate_done = 0;
static atomic_ullong g_sp22_gate_yields = 0;
static atomic_ullong g_sp22_delay_paced = 0;
static atomic_ullong g_sp22_fg_spoofs = 0;
static _Atomic(void *) g_sp22_splash_hwnd = NULL;
static _Atomic(void *) g_sp22_main_hwnd = NULL;
static __thread uint32_t g_tls_sp22_gate_calls = 0;
static int          g_w32_fg_patched = 0;
static int          g_ntdll_delay_patched = 0;
static int          g_teb_16k_enabled = 0;
static int          g_ntdll_teb16k_patched = 0;
static int          g_is_gptk4b4 = 0;
static int          g_debug_enabled = 0;
static int          g_reflex_debug_enabled = 0;
static int          g_ss_enabled = 0;
static int          g_fs_promote_enabled = 0;
static int          g_shadow_ff25_enabled = 1;
static int          g_ntctx_guard_enabled = 1;
static int          g_unwind_fix_enabled = 1;
static int          g_dismiss_optimal_enabled = 1;
static int          g_auto_focus_enabled = 1;
static int          g_mic_capture_enabled = 0;
static int          g_mic_forced_off = 0;
static int          g_reflex_sleep_enabled = 1;
static int          g_skip_tess_enabled = 0;
static int          g_dr_emul_enabled = 0;
static int          g_ring0_emul_enabled = 0;
static int          g_rwx_elide_enabled = 0;
static int          g_rwx_stats_enabled = 1;
static int          g_ntqit_fast_enabled = 1;
static int          g_ntqit_debug_enabled = 0;
static int          g_syscall_fast_enabled = 0;
static int          g_async_key_guard_enabled = 1;

static __thread uint64_t g_tls_x86_dr[8];
static __thread uint8_t  g_tls_x86_dr_init = 0;

static int          g_tess_patched = 0;
static int          g_reflex_sleep_patched = 0;
static volatile int g_ca_hooked = 0;
static volatile int g_fi_hooked = 0;
static volatile int g_ss_got_hooked = 0;
static int          g_ntctx_patched = 0;
static int          g_wm_flush_patched = 0;
static int          g_ntdll_rc_patched = 0;
static int          g_ntqit_patched = 0;
static uint32_t     g_ntqit_unix_ssn = UINT32_MAX;
static uint32_t     g_ntqit_pe_ssn = UINT32_MAX;
static int          g_ntqit_pe_ssn_verified = 0;
static atomic_int      g_syscall_fast_armed = 0;
static int             g_w32_show_patched = 0;
static int             g_w32_asynckey_patched = 0;
static _Atomic uint32_t g_w32_asynckey_ssn = 0;
static int          g_ca_mic_patched = 0;
static int          g_bink_done = 0;
static int          g_bink_jit_enabled = 0;
static int          g_decode_insn_patched = 0;

uint64_t            g_bo6_decode_insn_resume = 0;
_Atomic uint64_t    g_bo6_bink_jit_base = 0;
uint64_t            g_bo6_bink_jit_size = 0;
static uint64_t     g_bink_va_doframe = 0;
static uint64_t     g_bink_va_asyncmulti = 0;
static uint64_t     g_bink_va_skip = 0;
static int32_t      g_bink_async_rel32 = 0;
static _Atomic uint32_t g_bink_jit_hits = 0;

/* Zero-guest-write Native ARM64 Oodle Kraken JIT state (SIL_OODLE_JIT=1) */
_Atomic uint64_t    g_bo6_oodle_jit_base = 0;
uint64_t            g_bo6_oodle_jit_size = 0;
static int          g_oodle_jit_enabled = 0;
static uint64_t     g_oodle_va_decomp = 0;
static uint64_t     g_oodle_stub_va = 0;
static _Atomic uint32_t g_oodle_jit_hits = 0;
#ifdef SIL_BO6_EMBEDDED_OODLE
static int          g_oodle_debug_enabled = 0;
extern uint8_t sil_oodle_ec_stub_page[];
extern uint8_t sil_oodle_ec_entry_va[];
uint64_t *g_sil_arm64x_dispatch_ret_slot = NULL;
static uint64_t *g_bo6_ec_bitmap = NULL;
static atomic_int g_oodle_ec_armed = 0;
static atomic_int g_oodle_done = 0;
static _Atomic uint64_t g_oodle_stat_native_hits  = 0;
static _Atomic uint64_t g_oodle_stat_native_bytes = 0;
static _Atomic uint64_t g_oodle_stat_fb_args      = 0;
static _Atomic uint64_t g_oodle_stat_fb_header    = 0;
static _Atomic uint64_t g_oodle_stat_fb_decode    = 0;
#endif

extern uint32_t bo6_decode_insn_tramp(void *dec, uint32_t off, void *out);
extern uint32_t bo6_orig_decode_insn_tramp(void *dec, uint32_t off, void *out);
uint32_t bo6_decode_insn_slow_c(void *dec, uint32_t off, void *out);

static wine_unix_call_fn g_orig_ca_get_endpoint_ids = NULL;

static void *(*g_wm_get_win_data)(void *hwnd) = NULL;
static void  (*g_wm_release_win_data)(void *data) = NULL;
static void  (*g_wm_set_view_hidden)(void *view, int hidden) = NULL;
static pthread_mutex_t *g_wm_win_data_mutex = NULL;

static ntuser_show_window_fn g_orig_ntuser_show_window = NULL;
static int (*g_w32_get_text)(void *hwnd, uint16_t *buf, int maxc) = NULL;
static int (*g_w32_get_class)(void *hwnd, int real, WinUnicodeString *name) = NULL;
static int (*g_w32_post_msg)(void *hwnd, uint32_t msg, uintptr_t wp, intptr_t lp) = NULL;
static int (*g_w32_set_fg)(void *hwnd) = NULL;
static _Atomic(void *) g_last_dismissed_dialog = NULL;
static _Atomic(void *) g_last_focused_hwnd = NULL;
static atomic_uint g_show_win_log_cnt = 0;

static atomic_uint g_hint_nop_hits = 0;
static atomic_uint g_div_zero_hits = 0;
static atomic_uint g_diag_hits = 0;
static atomic_uint g_shadow_pe_hits = 0;
static atomic_uint g_ss_hits = 0;

/* GPTK 4.0b4 CrossArchitecture.framework verified single-step & JIT LSE2 offsets (Tier B) */
#define CAFW_OFF_EMIT_LSE_ATOMIC    0x03d7cULL
#define CAFW_OFF_EMIT_U32           0x04c64ULL
#define CAFW_OFF_DECODE_INSN        0x05af8ULL
#define CAFW_OFF_XCHG_SWP_BL        0x2a200ULL
#define CAFW_OFF_XCHG_SWP_RET       0x2a204ULL
#define CAFW_OFF_TOGGLE_SS          0x60370ULL
#define CAFW_OFF_INIT_SS_CACHE      0x0bbc8ULL
#define CAFW_OFF_TRANSLATE_LOOKUP   0x0c3f0ULL
#define CAFW_OFF_JIT_DEC_MODE       0x0e0dcULL
#define CAFW_OFF_JIT_GEN_MODE       0x0e170ULL
#define CAFW_OFF_DEC_IS32_CSET      0x0fce8ULL
#define CAFW_OFF_SS_CACHE_HDR_PTR   0x7cdf0ULL
#define CAFW_OFF_NORM_CACHE_HDR_PTR 0x7d010ULL

#define ARM64_INSN_RET              0xd65f03c0U
#define ARM64_INSN_BRK_TOGGLE_SS    0xd4200aa0U /* brk #0x55 */
#define ARM64_INSN_BRK_SS           0xd4200120U /* brk #9  */
#define ARM64_INSN_BRK_SS_REP       0xd42001a0U /* brk #13 */
#define ESR_ELx_EC_SOFTSTP_CUR      (0x33U << 26)

#define BO6_PATCH_MAX_BYTES 32U

typedef enum {
    BO6_PATCH_ERR_DIRTY = -1, /* target modified and rollback/protection restore failed */
    BO6_PATCH_ERR_CLEAN = 0,  /* target untouched or cleanly rolled back with restored prot */
    BO6_PATCH_OK        = 1   /* target patched and final protection restored */
} Bo6PatchStatus;

typedef kern_return_t (*bo6_vm_read_fn)(vm_map_t, mach_vm_address_t, mach_vm_size_t,
                                        mach_vm_address_t, mach_vm_size_t *);
typedef kern_return_t (*bo6_vm_protect_fn)(vm_map_t, mach_vm_address_t, mach_vm_size_t,
                                           boolean_t, vm_prot_t);
typedef kern_return_t (*bo6_vm_write_fn)(vm_map_t, mach_vm_address_t, vm_offset_t,
                                         mach_msg_type_number_t);
typedef void (*bo6_icache_inval_fn)(void *, size_t);
typedef void (*bo6_patch_fatal_fn)(const char *reason, uint64_t addr, kern_return_t kr);

static int safe_read(uint64_t addr, void *dst, size_t sz);
static void bo6_patch_fatal_abort(const char *reason, uint64_t addr, kern_return_t kr);
static Bo6PatchStatus patch_bytes_with_ops(uint64_t addr, const uint8_t *bytes, size_t len,
                                           int is_exec,
                                           bo6_vm_read_fn fn_read,
                                           bo6_vm_protect_fn fn_protect,
                                           bo6_vm_write_fn fn_write,
                                           bo6_icache_inval_fn fn_icache,
                                           bo6_patch_fatal_fn fn_fatal);
static Bo6PatchStatus patch_bytes(uint64_t addr, const uint8_t *bytes, size_t len, int is_exec);
static int read_pe_export_name_and_size(uint64_t base, char *out_name, size_t out_sz, uint32_t *out_img_sz);
static uint64_t find_macho_sym(const struct mach_header_64 *mh, intptr_t slide, const char *target);
static int is_arm64_relocatable(uint32_t insn);
static uint64_t redirect_shadow_pe_to_real(uint64_t fault_rip, uint64_t rdi, uint32_t mach_thread);
static void try_redirect_shadow_pe_prejit(uint64_t pc);
#ifdef SIL_BO6_EMBEDDED_OODLE
static void oodle_jit_arm_ec_and_scan(void);
#endif

/* --- Process scoping: strictly sp24-cod.exe (or explicit SIL_CROSSARCH_EXE) --- */
static const char *path_leaf(const char *s)
{
    const char *leaf = s;
    for (const char *p = s; *p; p++) {
        if (*p == '/' || *p == '\\') leaf = p + 1;
    }
    return leaf;
}

static int leaf_matches_csv(const char *leaf, const char *csv)
{
    if (!leaf || !leaf[0] || !csv || !csv[0]) return 0;
    size_t leaf_len = strlen(leaf);
    const char *p = csv;
    while (*p) {
        while (*p == ',' || *p == ' ' || *p == '\t') p++;
        if (!*p) break;
        const char *start = p;
        while (*p && *p != ',') p++;
        const char *end = p;
        while (end > start && (end[-1] == ' ' || end[-1] == '\t')) end--;
        size_t tok_len = (size_t)(end - start);
        if (tok_len > 0 && tok_len == leaf_len) {
            int has_sep = 0;
            for (size_t k = 0; k < tok_len; k++) {
                if (start[k] == '/' || start[k] == '\\') { has_sep = 1; break; }
            }
            if (!has_sep && strncasecmp(leaf, start, tok_len) == 0) {
                return 1;
            }
        }
    }
    return 0;
}

static int is_bo6_process(void)
{
    if (g_is_bo6 >= 0) return g_is_bo6;
    int *argcp = _NSGetArgc();
    char ***argvp = _NSGetArgv();
    if (!argcp || !argvp || !*argvp) {
        g_is_bo6 = 0;
        return 0;
    }
    const char *custom_exes = getenv("SIL_CROSSARCH_EXE");
    int use_custom = (custom_exes && custom_exes[0] != '\0');
    const char *drv_env = getenv("SIL_CROSSARCH_DRV_HOST");
    int allow_drv_host = (drv_env && drv_env[0] == '1' && drv_env[1] == '\0');
    int argc = *argcp;
    char **argv = *argvp;
    int matched = 0;
    int matched_drv = 0;
    for (int i = 0; i < argc && i < 16; i++) {
        if (!argv[i]) continue;
        const char *leaf = path_leaf(argv[i]);
        if (strcasestr(leaf, "winedevice")) {
            if (allow_drv_host &&
                (strcasecmp(leaf, "winedevice-ec.exe") == 0 ||
                 strcasecmp(leaf, "winedevice.exe") == 0)) {
                matched_drv = 1;
                continue;
            }
            g_bo6_is_drv_host = 0;
            g_is_bo6 = 0;
            return 0;
        }
        if (strcasestr(leaf, "codCrashHandler") ||
            strcasestr(leaf, "bootstrapperCrashHandler") ||
            strcasestr(leaf, "CrashHandler") ||
            strcasestr(leaf, "CrashLogsGenerator") ||
            strcasestr(leaf, "ReportCodBug") ||
            strcasestr(leaf, "bootstrapper") ||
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
            strcasecmp(leaf, "cmd") == 0 ||
            strcasecmp(leaf, "start") == 0 ||
            strcasecmp(leaf, "rundll32") == 0) {
            g_bo6_is_drv_host = 0;
            g_is_bo6 = 0;
            return 0;
        }
        if (use_custom ? leaf_matches_csv(leaf, custom_exes)
                       : (strcasecmp(leaf, "sp24-cod.exe") == 0)) {
            matched = 1;
            if (strcasecmp(leaf, "sp22-cod.exe") == 0) {
                g_is_sp22_proc = 1;
            }
        }
    }
    if (matched) {
        g_bo6_is_drv_host = 0;
        g_is_bo6 = 1;
        return 1;
    }
    if (matched_drv) {
        g_bo6_is_drv_host = 1;
        g_is_bo6 = 1;
        return 1;
    }
    g_bo6_is_drv_host = 0;
    g_is_bo6 = 0;
    return 0;
}

static int safe_read(uint64_t addr, void *dst, size_t sz)
{
    mach_vm_size_t got = 0;
    return mach_vm_read_overwrite(mach_task_self(), addr, sz,
                                  (mach_vm_address_t)dst, &got) == KERN_SUCCESS && got == sz;
}

static int safe_write(uint64_t addr, const void *src, size_t sz)
{
    return mach_vm_write(mach_task_self(), (mach_vm_address_t)addr,
                         (vm_offset_t)(uintptr_t)src,
                         (mach_msg_type_number_t)sz) == KERN_SUCCESS;
}

static void bo6_patch_fatal_abort(const char *reason, uint64_t addr, kern_return_t kr)
{
    char buf[256];
    int n = snprintf(buf, sizeof(buf),
                     "[bo6-ca] FATAL: %s (addr=0x%llx kr=%d)\n",
                     reason ? reason : "failed to restore RX protection after patch",
                     (unsigned long long)addr, (int)kr);
    if (n > 0) {
        size_t wn = ((size_t)n < sizeof(buf)) ? (size_t)n : (sizeof(buf) - 1U);
        (void)write(STDERR_FILENO, buf, wn);
    }
    _exit(70);
}

static Bo6PatchStatus patch_bytes_with_ops(uint64_t addr, const uint8_t *bytes, size_t len,
                                           int is_exec,
                                           bo6_vm_read_fn fn_read,
                                           bo6_vm_protect_fn fn_protect,
                                           bo6_vm_write_fn fn_write,
                                           bo6_icache_inval_fn fn_icache,
                                           bo6_patch_fatal_fn fn_fatal)
{
    if (len == 0 || len > BO6_PATCH_MAX_BYTES || !bytes ||
        !fn_read || !fn_protect || !fn_write) {
        return BO6_PATCH_ERR_CLEAN;
    }
    uint64_t pgsz = (uint64_t)vm_page_size;
    if (pgsz < 0x1000ULL) pgsz = 0x4000ULL;
    uint64_t pg = addr & ~(pgsz - 1ULL);
    size_t span = (size_t)((((addr + len - 1ULL) & ~(pgsz - 1ULL)) - pg) + pgsz);
    mach_port_t self_task = mach_task_self();

    /* Save original bytes BEFORE altering protection or writing so any failed RX/R
     * restoration can immediately roll back to the exact original instructions. */
    uint8_t saved[BO6_PATCH_MAX_BYTES];
    mach_vm_size_t got = 0;
    if (fn_read(self_task, (mach_vm_address_t)addr, (mach_vm_size_t)len,
                (mach_vm_address_t)(uintptr_t)saved, &got) != KERN_SUCCESS ||
        got != (mach_vm_size_t)len) {
        return BO6_PATCH_ERR_CLEAN;
    }

    kern_return_t kr = fn_protect(self_task, (mach_vm_address_t)pg, (mach_vm_size_t)span, FALSE,
                                  VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) {
        kr = fn_protect(self_task, (mach_vm_address_t)pg, (mach_vm_size_t)span, FALSE,
                        VM_PROT_READ | VM_PROT_WRITE);
    }
    if (kr != KERN_SUCCESS) return BO6_PATCH_ERR_CLEAN;

    vm_prot_t final_prot = is_exec ? (VM_PROT_READ | VM_PROT_EXECUTE) : VM_PROT_READ;
    kern_return_t wkr = fn_write(self_task, (mach_vm_address_t)addr, (vm_offset_t)bytes,
                                 (mach_msg_type_number_t)len);
    if (wkr != KERN_SUCCESS) {
        kern_return_t rkr = fn_protect(self_task, (mach_vm_address_t)pg, (mach_vm_size_t)span,
                                       FALSE, final_prot);
        if (rkr == KERN_SUCCESS) {
            if (is_exec && fn_icache) {
                fn_icache((void *)(uintptr_t)addr, len);
            }
            return BO6_PATCH_ERR_CLEAN;
        }
        if (is_exec && fn_fatal) {
            fn_fatal("failed to restore RX protection after patch", addr, rkr);
        }
        return BO6_PATCH_ERR_DIRTY;
    }

    kern_return_t rkr = fn_protect(self_task, (mach_vm_address_t)pg, (mach_vm_size_t)span,
                                   FALSE, final_prot);
    if (rkr == KERN_SUCCESS) {
        if (is_exec && fn_icache) {
            fn_icache((void *)(uintptr_t)addr, len);
        }
        return BO6_PATCH_OK;
    }

    /* Write succeeded but initial RX/R restore failed: immediately restore original
     * saved bytes while still writable, retry RX/R protection, and flush icache so
     * execution never enters half-patched or non-executable code. */
    kern_return_t rb_wkr = fn_write(self_task, (mach_vm_address_t)addr, (vm_offset_t)saved,
                                    (mach_msg_type_number_t)len);
    kern_return_t rb_rkr = fn_protect(self_task, (mach_vm_address_t)pg, (mach_vm_size_t)span,
                                      FALSE, final_prot);
    if (is_exec && fn_icache) {
        fn_icache((void *)(uintptr_t)addr, len);
    }
    if (rb_wkr == KERN_SUCCESS && rb_rkr == KERN_SUCCESS) {
        return BO6_PATCH_ERR_CLEAN;
    }
    if (is_exec && fn_fatal) {
        if (rb_rkr != KERN_SUCCESS) {
            fn_fatal("failed to restore RX protection after patch", addr, rb_rkr);
        } else {
            fn_fatal("failed to roll back executable patch after RX restore failure", addr, rb_wkr);
        }
    }
    return BO6_PATCH_ERR_DIRTY;
}

static Bo6PatchStatus patch_bytes(uint64_t addr, const uint8_t *bytes, size_t len, int is_exec)
{
    return patch_bytes_with_ops(addr, bytes, len, is_exec,
                                mach_vm_read_overwrite, mach_vm_protect,
                                mach_vm_write, sys_icache_invalidate,
                                bo6_patch_fatal_abort);
}

/* Patch an 8-byte pointer slot in either writable __DATA or read-only __DATA_CONST
 * without stripping VM_PROT_WRITE from writable __DATA pages (e.g. win32u.so:_syscalls). */
static Bo6PatchStatus patch_data_slot(uint64_t addr, uint64_t val)
{
    if ((addr & 7ULL) != 0ULL) {
        return patch_bytes(addr, (const uint8_t *)&val, sizeof(val), 0);
    }
    mach_vm_address_t raddr = (mach_vm_address_t)addr;
    mach_vm_size_t rsize = 0;
    vm_region_basic_info_data_64_t rinfo;
    mach_msg_type_number_t rcnt = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t obj = MACH_PORT_NULL;
    kern_return_t kr = mach_vm_region(mach_task_self(), &raddr, &rsize,
                                      VM_REGION_BASIC_INFO_64,
                                      (vm_region_info_t)&rinfo, &rcnt, &obj);
    if (obj != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), obj);
    if (kr == KERN_SUCCESS && raddr <= addr && addr + sizeof(val) <= raddr + rsize &&
        (rinfo.protection & VM_PROT_WRITE) != 0) {
        __atomic_store_n((uint64_t *)(uintptr_t)addr, val, __ATOMIC_RELEASE);
        return BO6_PATCH_OK;
    }
    return patch_bytes(addr, (const uint8_t *)&val, sizeof(val), 0);
}

/* --- Tier A.1: CoreAudio eCapture Direct Scanout unlock --- */
typedef struct {
    uint32_t flow;        /* 0 = eRender, 1 = eCapture */
    uint32_t pad;
    void    *endpoints;
    uint32_t size;
    uint32_t result;      /* HRESULT */
    uint32_t num;
    uint32_t default_idx;
} WineCaEndpointIdsParams;

static unsigned int my_coreaudio_get_endpoint_ids(void *args)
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
    if (g_ca_mic_patched || g_mic_capture_enabled) return;
    uint64_t tbl = find_macho_sym(mh, slide, "___wine_unix_call_funcs");
    if (!tbl) return;
    uint64_t slot_va = tbl + 4ULL * sizeof(uint64_t); /* unix_get_endpoint_ids */
    uint64_t orig_fn = 0;
    if (!safe_read(slot_va, &orig_fn, sizeof(orig_fn)) || !orig_fn) return;
    uint64_t fn_addr = orig_fn & 0x0000FFFFFFFFFFFFULL;
    /* Verify Wine 12 winecoreaudio.so _unix_get_endpoint_ids signature at +0x3c:
       ldr w8, [x0] ; cbz w8, ... ; cmp w8, #1 */
    uint32_t sig[3];
    if (!safe_read(fn_addr + 0x3cULL, sig, sizeof(sig))) return;
    if (sig[0] != 0xb9400008U || (sig[1] & 0xFF00001FU) != 0x34000008U || sig[2] != 0x7100051fU) {
        return;
    }
    g_orig_ca_get_endpoint_ids = (wine_unix_call_fn)(uintptr_t)fn_addr;
    uint64_t repl = (uint64_t)(uintptr_t)&my_coreaudio_get_endpoint_ids;
    if (patch_bytes(slot_va, (const uint8_t *)&repl, sizeof(repl), 0) == BO6_PATCH_OK) {
        g_ca_mic_patched = 1;
        if (g_mic_forced_off) {
            fprintf(stderr, "[bo6-ca] disabled CoreAudio mic capture (SIL_MIC_CAPTURE=0)\n");
        } else {
            fprintf(stderr, "[bo6-ca] disabled unused CoreAudio mic capture (set BO6_MIC_CAPTURE=1 to enable)\n");
        }
        fflush(stderr);
    }
}

/* --- Tier A.2: winemac.so macdrv_surface_flush AB-BA deadlock guard --- */
static void bo6_macdrv_flush_hide_view(void *hwnd)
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
    uint64_t fast = (uint64_t)(uintptr_t)mh + 0x2c258ULL;
    if (check_winemac_flush_site(fast, p_get, p_hid, p_rel)) return fast;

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
    if (g_wm_flush_patched) return;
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

    uint32_t patch[6];
    patch[0] = 0x58000090U; /* ldr x16, .+16 */
    patch[1] = 0xD63F0200U; /* blr x16 */
    patch[2] = 0x14000009U; /* b +0x24 (-> site + 0x2c) */
    patch[3] = 0xD503201FU; /* nop */
    uint64_t fn_va = (uint64_t)(uintptr_t)&bo6_macdrv_flush_hide_view;
    memcpy(&patch[4], &fn_va, 8);
    if (patch_bytes(site, (const uint8_t *)patch, sizeof(patch), 1) == BO6_PATCH_OK) {
        g_wm_flush_patched = 1;
        fprintf(stderr, "[bo6-ca] guarded winemac.so macdrv_surface_flush against AB-BA deadlock\n");
        fflush(stderr);
    }
}

/* --- Tier A.3: ntdll.so _restore_context SIGUSR1 guest-stack clobber guard --- */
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
    if (g_ntdll_rc_patched || !g_ntdll_mh || !g_libca_mh) return;

    uint64_t p_usr1 = find_macho_sym(g_ntdll_mh, g_ntdll_slide, "_usr1_handler");
    uint64_t p_rc   = find_macho_sym(g_ntdll_mh, g_ntdll_slide, "_restore_context");
    if (!p_usr1 || !p_rc) return;

    /* Verify _usr1_handler saves x20 at [x29 - 0x10] so the trampoline can safely
       check libcrossarchitecture's amd64_ctx (x20 != NULL). */
    uint32_t u_pro[7];
    if (!safe_read(p_usr1, u_pro, sizeof(u_pro))) return;
    if (u_pro[4] != 0xa9044ff4U || u_pro[5] != 0xa9057bfdU || u_pro[6] != 0x910143fdU) {
        return;
    }

    /* Locate the exact `bl _restore_context` inside _usr1_handler. */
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

    g_bo6_usr1_restore_ret   = usr1_ret & 0x0000FFFFFFFFFFFFULL;
    g_bo6_libca_3558_ret     = libca_ret & 0x0000FFFFFFFFFFFFULL;
    g_bo6_is_emulated_code   = is_emul_va;
    g_bo6_restore_ctx_direct = direct_va;
    g_bo6_restore_ctx_emul   = emul_va;

    uint32_t detour[4];
    detour[0] = 0x58000050U; /* ldr x16, .+8 */
    detour[1] = 0xD61F0200U; /* br x16 */
    uint64_t tramp_va = (uint64_t)(uintptr_t)&bo6_restore_context_check_tramp;
    memcpy(&detour[2], &tramp_va, 8);
    if (patch_bytes(site, (const uint8_t *)detour, sizeof(detour), 1) == BO6_PATCH_OK) {
        g_ntdll_rc_patched = 1;
        fprintf(stderr, "[bo6-ca] guarded ntdll.so _restore_context against SIGUSR1 guest-stack clobber\n");
        fflush(stderr);
    }
}

/* --- Tier A.3b: 16KB TEB/PEB stride alignment in ntdll.so:_virtual_alloc_first_teb ---
 * Wine's ARM64EC/x86-64 _virtual_alloc_first_teb sets teb_block_size = 0x3000 (12 KB) for
 * 64-bit processes (vs 0x4000 for WoW64) and places PEB at slot 15 of the 64KB-aligned
 * block: base + 15 * 0x3000 = base + 0x2d000 -> (PEB >> 12) & 0xF == 13 on 100% of runs.
 * On MWII (sp22-cod.exe), PEB-keyed pointer decryption dispatches case 13 through a stub
 * at sp22+0x053c3a85 that is later overwritten in-place by SV_Main_SpawnServer (+0x053c3a80,
 * sz=0x89e) before splash, causing Thread [2] to jump into SV_Main_SpawnServer + 5 with
 * invalid RCX/RDI during startup or shader preloading in the Main Menu (0x02d82675 /
 * 0x03277e45 / 0x03149e52 / 0x05a3aaa0 / rc=9). Raising teb_block_size to 0x4000 (16 KB,
 * Apple Silicon's native hardware page size and Wine's own WoW64 stride, read dynamically
 * from _teb_block_size by _virtual_alloc_teb) places each TEB and the PEB on dedicated
 * 16 KB pages with PEB at base + 0x3c000 ((PEB >> 12) & 0xF == 12), avoiding the collision. */
static void try_patch_ntdll_teb_16k(const struct mach_header_64 *mh, intptr_t slide)
{
    if (g_ntdll_teb16k_patched || !g_teb_16k_enabled || !mh) return;
    uint64_t p_vaf = find_macho_sym(mh, slide, "_virtual_alloc_first_teb");
    if (!p_vaf) return;

    uint32_t insns[0x140];
    if (!safe_read(p_vaf, insns, sizeof(insns))) return;

    for (size_t i = 0; i + 2 < (sizeof(insns) / sizeof(insns[0])); i++) {
        uint32_t w0 = insns[i];
        if (w0 == ARM64_INSN_RET) break;
        uint32_t w1 = insns[i + 1];
        uint32_t w2 = insns[i + 2];
        int ord_4_3 = ((w0 & 0xFFFFFFE0U) == 0x52880000U && (w1 & 0xFFFFFFE0U) == 0x52860000U);
        int ord_3_4 = ((w0 & 0xFFFFFFE0U) == 0x52860000U && (w1 & 0xFFFFFFE0U) == 0x52880000U);
        if (!ord_4_3 && !ord_3_4) continue;
        if ((w2 & 0xFFE00C00U) != 0x9A800000U) continue;
        uint32_t regA = w0 & 0x1FU;
        uint32_t regB = w1 & 0x1FU;
        uint32_t rn   = (w2 >> 5) & 0x1FU;
        uint32_t rm   = (w2 >> 16) & 0x1FU;
        if (regA == regB) continue;
        if (!((rn == regA && rm == regB) || (rn == regB && rm == regA))) continue;

        uint64_t site = p_vaf + (uint64_t)(ord_4_3 ? (i + 1U) : i) * 4ULL;
        uint32_t reg_3000 = ord_4_3 ? regB : regA;
        uint32_t new_insn = 0x52880000U | reg_3000; /* mov w<reg>, #0x4000 */
        if (patch_bytes(site, (const uint8_t *)&new_insn, 4, 1) == BO6_PATCH_OK) {
            g_ntdll_teb16k_patched = 1;
            fprintf(stderr, "[bo6-ca] aligned ntdll.so _virtual_alloc_first_teb TEB/PEB stride 0x3000->0x4000\n");
            fflush(stderr);
        }
        return;
    }
}

/* --- Tier A.4: NtUserShowWindow auto-focus & #32770 startup dialog guard --- */
static void activate_cocoa_app_main(void *ctx)
{
    (void)ctx;
    void *(*fn_get_class)(const char *) = (void *(*)(const char *))dlsym(RTLD_DEFAULT, "objc_getClass");
    void *(*fn_sel)(const char *)       = (void *(*)(const char *))dlsym(RTLD_DEFAULT, "sel_registerName");
    void *fn_msg                        = dlsym(RTLD_DEFAULT, "objc_msgSend");
    if (!fn_get_class || !fn_sel || !fn_msg) return;
    void *(*msg0)(void *, void *)                    = (void *(*)(void *, void *))fn_msg;
    void (*msg_void)(void *, void *)                 = (void (*)(void *, void *))fn_msg;
    void (*msg_ulong)(void *, void *, unsigned long) = (void (*)(void *, void *, unsigned long))fn_msg;
    void (*msg_bool)(void *, void *, signed char)    = (void (*)(void *, void *, signed char))fn_msg;
    signed char (*msg_resp)(void *, void *, void *)  = (signed char (*)(void *, void *, void *))fn_msg;

    void *nsapp_cls = fn_get_class("NSApplication");
    if (nsapp_cls) {
        void *nsapp = msg0(nsapp_cls, fn_sel("sharedApplication"));
        if (nsapp) {
            void *sel_act = fn_sel("activate");
            if (msg_resp(nsapp, fn_sel("respondsToSelector:"), sel_act)) {
                msg_void(nsapp, sel_act);
            } else {
                msg_bool(nsapp, fn_sel("activateIgnoringOtherApps:"), (signed char)1);
            }
        }
    }

    void *cls = fn_get_class("NSRunningApplication");
    if (!cls) return;
    void *app = msg0(cls, fn_sel("currentApplication"));
    if (!app) return;
    /* NSApplicationActivateAllWindows | NSApplicationActivateIgnoringOtherApps = 3 */
    msg_ulong(app, fn_sel("activateWithOptions:"), 3UL);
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

static int my_ntuser_show_window(void *hwnd, int cmd)
{
    int ret = g_orig_ntuser_show_window(hwnd, cmd);
    if (cmd != 0 && hwnd && g_w32_get_text) {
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
        if (g_debug_enabled && (n > 0 || clen > 0) && atomic_fetch_add(&g_show_win_log_cnt, 1) < 24) {
            char ascii_title[65], ascii_cls[65];
            utf16_to_ascii_preview(title, n, ascii_title, sizeof(ascii_title));
            utf16_to_ascii_preview(cls_buf, clen, ascii_cls, sizeof(ascii_cls));
            fprintf(stderr, "[bo6-ca] ShowWindow hwnd=%p cmd=%d class=\"%s\" title=\"%s\"\n",
                    hwnd, cmd, ascii_cls, ascii_title);
            fflush(stderr);
        }
        if (clen > 0) {
            int is_dialog = utf16_equals_ascii(cls_buf, clen, "#32770");
            if (g_sp22_splash_gate_enabled && !atomic_load_explicit(&g_sp22_gate_done, memory_order_relaxed)) {
                int is_splash = utf16_stripped_contains(cls_buf, clen, "CoD Splash Screen");
                if (is_splash) {
                    atomic_store_explicit(&g_sp22_splash_hwnd, hwnd, memory_order_release);
                    uint64_t tid = 0;
                    pthread_threadid_np(NULL, &tid);
                    if (tid) atomic_store_explicit(&g_sp22_splash_tid, tid, memory_order_release);
                    uint64_t zero = 0;
                    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                    (void)atomic_compare_exchange_strong_explicit(
                        &g_sp22_splash_ns, &zero, now ? now : 1ULL,
                        memory_order_acq_rel, memory_order_relaxed);
                } else if (!is_dialog && !utf16_equals_ascii_ci(cls_buf, clen, "ConsoleWindowClass")) {
                    void *shwnd = atomic_load_explicit(&g_sp22_splash_hwnd, memory_order_acquire);
                    int is_sp22_main = utf16_stripped_contains(cls_buf, clen, "SP22") ||
                                       (n > 0 && shwnd != NULL && hwnd != shwnd &&
                                        utf16_stripped_contains(title, n, "Modern Warfare"));
                    if (is_sp22_main) {
                        atomic_store_explicit(&g_sp22_main_hwnd, hwnd, memory_order_release);
                        uint64_t zero = 0;
                        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                        (void)atomic_compare_exchange_strong_explicit(
                            &g_sp22_main_win_ns, &zero, now ? now : 1ULL,
                            memory_order_acq_rel, memory_order_relaxed);
                    }
                }
            }
            if (g_dismiss_optimal_enabled && g_w32_post_msg && is_dialog && n > 0) {
                int is_optimal = utf16_equals_ascii_ci(title, n, "Set Optimal Settings?") ||
                                 utf16_stripped_contains(title, n, "Set Optimal Settings");
                int is_safe    = utf16_equals_ascii_ci(title, n, "Run in Safe Mode?") ||
                                 utf16_stripped_contains(title, n, "Run in Safe Mode");
                if (is_optimal || is_safe) {
                    void *prev = atomic_exchange_explicit(&g_last_dismissed_dialog, hwnd, memory_order_acq_rel);
                    if (prev != hwnd) {
                        g_w32_post_msg(hwnd, 0x0111U /* WM_COMMAND */, 7 /* IDNO */, 0);
                        fprintf(stderr, "[bo6-ca] auto-dismissed \"%s\" dialog (IDNO)\n",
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
                    utf16_equals_ascii_ci(cls_buf, clen, "T10") ||
                    utf16_stripped_contains(cls_buf, clen, "CoDBlackOps") ||
                    utf16_stripped_contains(cls_buf, clen, "CoD Splash Screen") ||
                    utf16_stripped_contains(cls_buf, clen, "Call of Duty") ||
                    (n > 0 && (utf16_stripped_contains(title, n, "Call of Duty") ||
                               utf16_stripped_contains(title, n, "Black Ops 6") ||
                               utf16_stripped_contains(title, n, "Modern Warfare")));
                if (match_focus) {
                    void *prev_fg = atomic_exchange_explicit(&g_last_focused_hwnd, hwnd, memory_order_acq_rel);
                    if (prev_fg != hwnd) {
                        if (g_w32_set_fg) g_w32_set_fg(hwnd);
                        dispatch_async_f(dispatch_get_main_queue(), NULL, activate_cocoa_app_main);
                        char ascii_title[65];
                        utf16_to_ascii_preview(title, n, ascii_title, sizeof(ascii_title));
                        const char *label = ascii_title[0] ? ascii_title : "Call of Duty";
                        fprintf(stderr, "[bo6-ca] activated %s window (hwnd=%p)\n", label, hwnd);
                        fflush(stderr);
                    }
                }
            }
        }
    }
    return ret;
}

static void try_hook_win32u_show_window(const struct mach_header_64 *mh, intptr_t slide)
{
    if (g_w32_show_patched) return;
    uint64_t p_sw  = find_macho_sym(mh, slide, "_NtUserShowWindow");
    uint64_t p_txt = find_macho_sym(mh, slide, "_NtUserInternalGetWindowText");
    uint64_t p_cls = find_macho_sym(mh, slide, "_NtUserGetClassName");
    uint64_t p_pm  = find_macho_sym(mh, slide, "_NtUserPostMessage");
    uint64_t p_fg  = find_macho_sym(mh, slide, "_NtUserSetForegroundWindow");
    if (!p_sw || !p_txt || !p_cls || !p_pm) return;

    uint32_t orig[4];
    if (!safe_read(p_sw, orig, sizeof(orig))) return;
    for (int i = 0; i < 4; i++) {
        if (!is_arm64_relocatable(orig[i])) return;
    }
    void *tpg = mmap(NULL, 0x4000, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (tpg == MAP_FAILED) return;
    uint32_t tramp[8];
    tramp[0] = orig[0];
    tramp[1] = orig[1];
    tramp[2] = orig[2];
    tramp[3] = orig[3];
    tramp[4] = 0x58000050U; /* ldr x16, .+8 */
    tramp[5] = 0xD61F0200U; /* br x16 */
    uint64_t ret_va = p_sw + 16ULL;
    memcpy(&tramp[6], &ret_va, 8);
    memcpy(tpg, tramp, sizeof(tramp));
    if (mprotect(tpg, 0x4000, PROT_READ | PROT_EXEC) != 0) {
        munmap(tpg, 0x4000);
        return;
    }
    sys_icache_invalidate(tpg, 0x4000);

    g_orig_ntuser_show_window = (ntuser_show_window_fn)(uintptr_t)tpg;
    g_w32_get_text  = (int (*)(void *, uint16_t *, int))(uintptr_t)p_txt;
    g_w32_get_class = (int (*)(void *, int, WinUnicodeString *))(uintptr_t)p_cls;
    g_w32_post_msg  = (int (*)(void *, uint32_t, uintptr_t, intptr_t))(uintptr_t)p_pm;
    if (p_fg) g_w32_set_fg = (int (*)(void *))(uintptr_t)p_fg;

    uint32_t detour[4];
    detour[0] = 0x58000050U;
    detour[1] = 0xD61F0200U;
    uint64_t hook_va = (uint64_t)(uintptr_t)&my_ntuser_show_window;
    memcpy(&detour[2], &hook_va, 8);
    Bo6PatchStatus st = patch_bytes(p_sw, (const uint8_t *)detour, sizeof(detour), 1);
    if (st == BO6_PATCH_OK) {
        g_w32_show_patched = 1;
    } else if (st == BO6_PATCH_ERR_CLEAN) {
        g_orig_ntuser_show_window = NULL;
        munmap(tpg, 0x4000);
    }
}

/* --- Tier A.4b: Adaptive runaway-poller guard for win32u.so _NtUserGetAsyncKeyState ---
 * Zero-sleep hotkey polling threads (e.g. background overlay/launcher pollers) spin
 * at 100% of a P-core calling NtUserGetAsyncKeyState (+ raw syscall emulation traps).
 * Strictly per-thread TLS rate tracking: Cocoa main thread and normal per-frame game
 * polling (including full 256-key single-frame scans) are never touched; ONLY a non-main
 * thread sustaining >128 calls/ms for 4 consecutive 1 ms windows yields 1000 us per
 * 16-call burst (<0.5% CPU, <=1 ms hotkey latency, zero binary modification). */
typedef int16_t (*ntuser_get_async_key_fn)(int vkey);
static ntuser_get_async_key_fn g_orig_ntuser_get_async_key = NULL;
typedef void *(*ntdll_current_teb_fn)(void);
static ntdll_current_teb_fn g_ntdll_current_teb = NULL;

typedef struct {
    uint64_t win_start_ns;
    uint32_t win_calls;
    uint32_t hot_streak;
    uint32_t throttled_calls;
    uint8_t  throttled;
    uint8_t  logged;
    uint8_t  skip_next_unix;
    int8_t   is_main; /* -1=unknown, 0=worker, 1=main */
} AsyncKeyGuardTls;
static __thread AsyncKeyGuardTls g_tls_ak_guard = { 0, 0, 0, 0, 0, 0, 0, -1 };

static void bo6_async_key_guard_check(uint64_t teb_hint)
{
    if (!g_async_key_guard_enabled) return;
    AsyncKeyGuardTls *st = &g_tls_ak_guard;
    if (st->is_main < 0) {
        st->is_main = pthread_main_np() ? 1 : 0;
    }
    if (st->is_main) return;

    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (st->win_start_ns == 0ULL) {
        st->win_start_ns = now;
        st->win_calls = 1U;
        return;
    }

    uint64_t elapsed = (now >= st->win_start_ns) ? (now - st->win_start_ns) : 0ULL;
    if (st->throttled) {
        if (elapsed >= 8000000ULL) {
            st->throttled = 0U;
            st->hot_streak = 0U;
            st->throttled_calls = 0U;
            st->win_start_ns = now;
            st->win_calls = 1U;
            return;
        }
        st->throttled_calls++;
        if (st->throttled_calls >= 16U) {
            st->throttled_calls = 0U;
            struct timespec ts = { 0, 1000000L };
            nanosleep(&ts, NULL);
            st->win_start_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            atomic_fetch_add_explicit(&g_bo6_asynckey_throttles, 1ULL, memory_order_relaxed);
        }
        return;
    }

    if (elapsed < 1000000ULL) {
        st->win_calls++;
        if (st->win_calls >= 128U) {
            st->hot_streak++;
            st->win_calls = 0U;
            st->win_start_ns = now;
            if (st->hot_streak >= 4U) {
                st->throttled = 1U;
                st->throttled_calls = 0U;
                if (!st->logged) {
                    st->logged = 1U;
                    uint64_t tid = 0ULL;
                    if (teb_hint >= 0x10000ULL && teb_hint < 0x7ffffffff000ULL) {
                        (void)safe_read(teb_hint + 0x48ULL, &tid, sizeof(tid));
                    }
                    char buf[160];
                    int l = snprintf(buf, sizeof(buf),
                        "[bo6-ca] throttled runaway NtUserGetAsyncKeyState poller (tid=0x%llx, >128/ms -> 1ms yield)\n",
                        (unsigned long long)tid);
                    if (l > 0 && (size_t)l < sizeof(buf)) {
                        (void)write(STDERR_FILENO, buf, (size_t)l);
                    }
                }
                struct timespec ts = { 0, 1000000L };
                nanosleep(&ts, NULL);
                st->win_start_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                atomic_fetch_add_explicit(&g_bo6_asynckey_throttles, 1ULL, memory_order_relaxed);
            }
        }
    } else {
        if (elapsed >= 2000000ULL) {
            st->hot_streak = 0U;
        }
        st->win_start_ns = now;
        st->win_calls = 1U;
    }
}

static int16_t my_ntuser_get_async_key_state(int vkey)
{
    if (g_tls_ak_guard.skip_next_unix) {
        g_tls_ak_guard.skip_next_unix = 0U;
    } else {
        uint64_t teb = g_ntdll_current_teb ? (uint64_t)(uintptr_t)g_ntdll_current_teb() : 0ULL;
        bo6_async_key_guard_check(teb);
    }
    return g_orig_ntuser_get_async_key ? g_orig_ntuser_get_async_key(vkey) : 0;
}

static void try_hook_win32u_async_key(const struct mach_header_64 *mh, intptr_t slide)
{
    if (g_w32_asynckey_patched || !g_async_key_guard_enabled) return;
    uint64_t p_tbl = find_macho_sym(mh, slide, "_syscalls");
    uint64_t p_ak  = find_macho_sym(mh, slide, "_NtUserGetAsyncKeyState");
    if (!p_tbl || !p_ak) return;

    uint64_t want = p_ak & 0x0000FFFFFFFFFFFFULL;
    uint32_t found_idx = UINT32_MAX;
    for (uint32_t idx = 0; idx < 2048U; idx++) {
        uint64_t v = 0;
        if (!safe_read(p_tbl + (uint64_t)idx * 8ULL, &v, sizeof(v))) break;
        if ((v & 0x0000FFFFFFFFFFFFULL) == want) {
            found_idx = idx;
            break;
        }
    }
    if (found_idx == UINT32_MAX) return;

    g_orig_ntuser_get_async_key = (ntuser_get_async_key_fn)(uintptr_t)p_ak;
    atomic_thread_fence(memory_order_release);
    uint64_t repl = (uint64_t)(uintptr_t)&my_ntuser_get_async_key_state;
    if (patch_data_slot(p_tbl + (uint64_t)found_idx * 8ULL, repl) == BO6_PATCH_OK) {
        g_w32_asynckey_patched = 1;
        uint32_t ak_ssn = 0x1000U + found_idx;
        atomic_store_explicit(&g_w32_asynckey_ssn, ak_ssn, memory_order_seq_cst);
        int fast_wired = 0;
        if (atomic_load_explicit(&g_syscall_fast_armed, memory_order_seq_cst)) {
            __atomic_store_n(&g_bo6_fast_ssn_asynckey, ak_ssn, __ATOMIC_RELEASE);
            fast_wired = 1;
        }
        fprintf(stderr, "[bo6-ca] armed win32u.so NtUserGetAsyncKeyState runaway-poller guard (ssn=0x%x%s)\n",
                ak_ssn, fast_wired ? ", fast-path wired" : "");
        fflush(stderr);
    } else {
        g_orig_ntuser_get_async_key = NULL;
    }
}

/* --- Tier A.4b2: SP22 startup NtUserGetForegroundWindow fallback (SIL_SP22_SPLASH_GATE=1) ---
 * On macOS 14-27.3, WindowServer may block background Wine cooperative activation during
 * sp22-cod.exe's ~23s Arxan boot, leaving NtUserGetForegroundWindow() == NULL and causing
 * sp22-cod.exe [0x053C3B6E -> 0x03277E45] to dereference [NULL+0x30] when OutOfFocus.
 * Strictly scoped to sp22-cod.exe during startup (disarms at main_window+2s or 8s ceiling). */
typedef void *(*ntuser_get_fg_fn)(void);
static ntuser_get_fg_fn g_orig_ntuser_get_fg = NULL;

static void *my_ntuser_get_foreground_window(void)
{
    void *fg = g_orig_ntuser_get_fg();
    if (fg != NULL || !g_sp22_splash_gate_enabled) return fg;
    uint64_t splash_ns = atomic_load_explicit(&g_sp22_splash_ns, memory_order_acquire);
    if (!splash_ns) return NULL;
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t main_ns = atomic_load_explicit(&g_sp22_main_win_ns, memory_order_acquire);
    if ((main_ns != 0ULL && now >= main_ns && (now - main_ns) >= 2000000000ULL) ||
        (now >= splash_ns && (now - splash_ns) >= 8000000000ULL)) {
        return NULL;
    }
    void *mh = atomic_load_explicit(&g_sp22_main_hwnd, memory_order_acquire);
    void *sh = atomic_load_explicit(&g_sp22_splash_hwnd, memory_order_acquire);
    void *spoof = mh ? mh : sh;
    if (spoof) {
        atomic_fetch_add_explicit(&g_sp22_fg_spoofs, 1ULL, memory_order_relaxed);
    }
    return spoof;
}

static void try_hook_win32u_get_fg(const struct mach_header_64 *mh, intptr_t slide)
{
    if (g_w32_fg_patched || !g_sp22_splash_gate_enabled) return;
    uint64_t p_tbl = find_macho_sym(mh, slide, "_syscalls");
    uint64_t p_fg  = find_macho_sym(mh, slide, "_NtUserGetForegroundWindow");
    if (!p_tbl || !p_fg) return;
    uint64_t want = p_fg & 0x0000FFFFFFFFFFFFULL;
    uint32_t found_idx = UINT32_MAX;
    for (uint32_t idx = 0; idx < 2048U; idx++) {
        uint64_t v = 0;
        if (!safe_read(p_tbl + (uint64_t)idx * 8ULL, &v, sizeof(v))) break;
        if ((v & 0x0000FFFFFFFFFFFFULL) == want) {
            found_idx = idx;
            break;
        }
    }
    if (found_idx == UINT32_MAX) return;
    g_orig_ntuser_get_fg = (ntuser_get_fg_fn)(uintptr_t)p_fg;
    atomic_thread_fence(memory_order_release);
    if (patch_data_slot(p_tbl + (uint64_t)found_idx * 8ULL,
                        (uint64_t)(uintptr_t)&my_ntuser_get_foreground_window) == BO6_PATCH_OK) {
        g_w32_fg_patched = 1;
        fprintf(stderr, "[bo6-ca] armed sp22 startup NtUserGetForegroundWindow guard (ssn=0x%x)\n",
                0x1000U + found_idx);
        fflush(stderr);
    } else {
        g_orig_ntuser_get_fg = NULL;
    }
}

/* --- Tier A.4c: Zero-IPC NtQueryInformationThread (Class 0 & Class 20) fast-path ---
 * Wine's ntdll.so:_NtQueryInformationThread issues a synchronous wineserver pipe RPC
 * (REQ_GET_THREAD_INFO) on every Class 0 (ThreadBasicInformation) and Class 20
 * (ThreadIsTerminated) query, even for NtCurrentThread() (-2). On MWIII this drives
 * ~83.6% of all wineserver IPC across MainThrd + all 6 RendererWorkers.
 * - Self (-2): Class 0 serves ExitStatus=STATUS_PENDING, TebBaseAddress, ClientId
 *   directly from ARM64EC TEB + per-thread TLS cache of Affinity/Priority/BasePriority
 *   populated via 1 real call and invalidated on NtSetInformationThread; Class 20 -> 0.
 * - Remote handles: 256-slot lock-free seqlock cache with 2 ms TTL and immediate
 *   invalidation on NtClose, NtTerminateThread, and NtSetInformationThread (plus
 *   per-slot close-generation check preventing stale in-flight insertions). */
typedef uint32_t (*nt_query_info_thread_fn)(void *handle, uint32_t cls, void *info, uint32_t len, uint32_t *ret_len);
typedef uint32_t (*nt_set_info_thread_fn)(void *handle, uint32_t cls, void *info, uint32_t len);
typedef uint32_t (*nt_close_fn)(void *handle);
typedef uint32_t (*nt_terminate_thread_fn)(void *handle, uint32_t exit_code);

static nt_query_info_thread_fn g_orig_ntqit = NULL;
static nt_set_info_thread_fn   g_orig_ntsit = NULL;
static nt_close_fn             g_orig_ntclose = NULL;
static nt_terminate_thread_fn  g_orig_ntterm = NULL;

typedef struct {
    uint32_t ExitStatus;
    uint32_t pad0;
    uint64_t TebBaseAddress;
    uint64_t UniqueProcess;
    uint64_t UniqueThread;
    uint64_t AffinityMask;
    int32_t  Priority;
    int32_t  BasePriority;
} WinThreadBasicInfo;
_Static_assert(sizeof(WinThreadBasicInfo) == 48U, "THREAD_BASIC_INFORMATION must be 48 bytes");

#define WIN_STATUS_PENDING         0x00000103U
#define NTQIT_CLASS_BASIC          0U
#define NTQIT_CLASS_IS_TERMINATED  20U
#define NTQIT_REMOTE_SLOTS         256U
#define NTQIT_REMOTE_TTL_NS        2000000ULL /* 2 ms */

typedef struct {
    uint64_t gen;
    uint64_t teb;
    uint64_t affinity;
    int32_t  priority;
    int32_t  base_priority;
    uint8_t  valid;
} NtqitSelfTls;
static __thread NtqitSelfTls g_tls_ntqit_self = { 0, 0, 0, 0, 0, 0 };

typedef struct {
    atomic_uint          seq;        /* even = stable, odd = writer active */
    atomic_uint_least64_t close_gen; /* bumped on every invalidation of this slot */
    uint64_t             handle;
    uint64_t             expires_ns;
    uint64_t             setinfo_gen;
    WinThreadBasicInfo   tbi;
    uint8_t              has_tbi;
    uint8_t              has_term0;
} NtqitRemoteSlot;

static NtqitRemoteSlot       g_ntqit_remote[NTQIT_REMOTE_SLOTS];
static atomic_uint_least64_t g_ntqit_setinfo_gen = 1ULL;
static atomic_uint_least64_t g_ntqit_last_log_ns = 0ULL;

static inline uint32_t ntqit_remote_slot_idx(void *handle)
{
    uintptr_t h = (uintptr_t)handle;
    return (uint32_t)(((h >> 2) ^ (h >> 10)) & (NTQIT_REMOTE_SLOTS - 1U));
}

static inline int ntqit_user_ptr_ok(const void *ptr, uint32_t len)
{
    uintptr_t a = (uintptr_t)ptr;
    return (a >= 0x10000ULL && a < 0x7ffffffff000ULL &&
            (uint64_t)len <= 0x7ffffffff000ULL - (uint64_t)a);
}

static void ntqit_remote_invalidate_slot(uint32_t idx, void *handle, int force_all)
{
    NtqitRemoteSlot *sl = &g_ntqit_remote[idx];
    atomic_fetch_add_explicit(&sl->close_gen, 1ULL, memory_order_acq_rel);
    for (int spin = 0; spin < 64; spin++) {
        uint32_t s = atomic_load_explicit(&sl->seq, memory_order_acquire);
        if (s & 1U) continue;
        if (!force_all) {
            uint64_t sh = sl->handle;
            atomic_thread_fence(memory_order_acquire);
            if (atomic_load_explicit(&sl->seq, memory_order_relaxed) != s) continue;
            if (sh != (uint64_t)(uintptr_t)handle) {
                return;
            }
        }
        if (atomic_compare_exchange_weak_explicit(&sl->seq, &s, s + 1U,
                                                  memory_order_acq_rel, memory_order_relaxed)) {
            sl->handle = 0ULL;
            sl->expires_ns = 0ULL;
            sl->has_tbi = 0U;
            sl->has_term0 = 0U;
            atomic_store_explicit(&sl->seq, s + 2U, memory_order_release);
            return;
        }
    }
    /* Worst-case contention fallback: global gen bump invalidates all slots immediately. */
    atomic_fetch_add_explicit(&g_ntqit_setinfo_gen, 1ULL, memory_order_acq_rel);
}

static void ntqit_remote_invalidate(void *handle)
{
    if (!handle || (intptr_t)handle < 0) return;
    ntqit_remote_invalidate_slot(ntqit_remote_slot_idx(handle), handle, 0);
}

static void ntqit_remote_store(void *handle, uint64_t set_gen, uint64_t close_gen_before,
                               const WinThreadBasicInfo *tbi_or_null, int set_term0)
{
    if (!handle || (intptr_t)handle < 0) return;
    uint32_t idx = ntqit_remote_slot_idx(handle);
    NtqitRemoteSlot *sl = &g_ntqit_remote[idx];
    if (atomic_load_explicit(&g_ntqit_setinfo_gen, memory_order_acquire) != set_gen ||
        atomic_load_explicit(&sl->close_gen, memory_order_acquire) != close_gen_before) {
        return;
    }
    uint32_t s = atomic_load_explicit(&sl->seq, memory_order_acquire);
    if (s & 1U) return;
    if (!atomic_compare_exchange_strong_explicit(&sl->seq, &s, s + 1U,
                                                 memory_order_acq_rel, memory_order_relaxed)) {
        return;
    }
    if (atomic_load_explicit(&g_ntqit_setinfo_gen, memory_order_acquire) == set_gen &&
        atomic_load_explicit(&sl->close_gen, memory_order_acquire) == close_gen_before) {
        uint64_t h = (uint64_t)(uintptr_t)handle;
        if (sl->handle != h) {
            sl->handle = h;
            sl->has_tbi = 0U;
            sl->has_term0 = 0U;
        }
        sl->setinfo_gen = set_gen;
        sl->expires_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + NTQIT_REMOTE_TTL_NS;
        if (tbi_or_null) {
            sl->tbi = *tbi_or_null;
            sl->has_tbi = 1U;
        }
        if (set_term0) {
            sl->has_term0 = 1U;
        }
    }
    atomic_store_explicit(&sl->seq, s + 2U, memory_order_release);
}

static void ntqit_maybe_log_debug(uint64_t total_hits)
{
    if (!g_ntqit_debug_enabled || (total_hits & 0xFFFULL) != 0ULL) return;
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t prev = atomic_load_explicit(&g_ntqit_last_log_ns, memory_order_relaxed);
    if (prev != 0ULL && (now <= prev || (now - prev) < 2000000000ULL)) return;
    if (!atomic_compare_exchange_weak_explicit(&g_ntqit_last_log_ns, &prev, now,
                                               memory_order_relaxed, memory_order_relaxed)) {
        return;
    }
    char buf[224];
    int l = snprintf(buf, sizeof(buf),
        "[bo6-ca] NtQueryInformationThread stats: self_hits=%llu remote_hits=%llu sysc_fast=%llu misses=%llu\n",
        (unsigned long long)atomic_load_explicit(&g_bo6_ntqit_self_hits, memory_order_relaxed),
        (unsigned long long)atomic_load_explicit(&g_bo6_ntqit_remote_hits, memory_order_relaxed),
        (unsigned long long)atomic_load_explicit(&g_bo6_ntqit_sysc_hits, memory_order_relaxed),
        (unsigned long long)atomic_load_explicit(&g_bo6_ntqit_misses, memory_order_relaxed));
    if (l > 0 && (size_t)l < sizeof(buf)) {
        (void)write(STDERR_FILENO, buf, (size_t)l);
    }
}

static inline int ntqit_write_guest(void *dst, const void *src, size_t len, int from_syscall_fast)
{
    if (len == 0U) return 1;
    if (from_syscall_fast) {
        /* Inside CrossArch slots[1], Wine's syscall_frame is NULL so a raw write to an
         * unmapped, PROT_NONE, PAGE_GUARD, or PROT_READ guest address would raise an
         * unhandled ARM64 SIGSEGV. Use non-faulting mach_vm_write and fall through on error. */
        return safe_write((uint64_t)(uintptr_t)dst, src, len);
    }
    memcpy(dst, src, len);
    return 1;
}

static int ntqit_try_serve_cached(void *handle, uint32_t cls, void *info, uint32_t info_len,
                                  uint32_t *ret_len, uint64_t teb, uint32_t *out_status,
                                  int from_syscall_fast)
{
    if (cls != NTQIT_CLASS_BASIC && cls != NTQIT_CLASS_IS_TERMINATED) return 0;
    if (ret_len != NULL && !ntqit_user_ptr_ok(ret_len, 4U)) return 0;

    int is_self = ((uintptr_t)handle == ~(uintptr_t)1ULL); /* (HANDLE)-2 = NtCurrentThread() */
    if (cls == NTQIT_CLASS_IS_TERMINATED) {
        if (info_len != 4U || info == NULL || !ntqit_user_ptr_ok(info, 4U)) return 0;
        if (is_self) {
            uint32_t zero = 0U;
            uint32_t out_rl = 4U;
            if (!ntqit_write_guest(info, &zero, 4U, from_syscall_fast)) return 0;
            if (ret_len && !ntqit_write_guest(ret_len, &out_rl, 4U, from_syscall_fast)) return 0;
            *out_status = 0U;
            uint64_t h = atomic_fetch_add_explicit(&g_bo6_ntqit_self_hits, 1ULL, memory_order_relaxed) + 1ULL;
            if (from_syscall_fast) {
                atomic_fetch_add_explicit(&g_bo6_ntqit_sysc_hits, 1ULL, memory_order_relaxed);
            }
            ntqit_maybe_log_debug(h);
            return 1;
        }
        if (handle == NULL || (intptr_t)handle < 0) return 0;
        uint32_t idx = ntqit_remote_slot_idx(handle);
        NtqitRemoteSlot *sl = &g_ntqit_remote[idx];
        uint32_t s1 = atomic_load_explicit(&sl->seq, memory_order_acquire);
        if (s1 & 1U) return 0;
        uint64_t sh = sl->handle;
        uint64_t sexp = sl->expires_ns;
        uint64_t sgen = sl->setinfo_gen;
        uint8_t  sterm0 = sl->has_term0;
        atomic_thread_fence(memory_order_acquire);
        if (atomic_load_explicit(&sl->seq, memory_order_relaxed) != s1) return 0;
        uint64_t cur_gen = atomic_load_explicit(&g_ntqit_setinfo_gen, memory_order_acquire);
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (sh == (uint64_t)(uintptr_t)handle && sterm0 && sgen == cur_gen && now < sexp) {
            uint32_t zero = 0U;
            uint32_t out_rl = 4U;
            if (!ntqit_write_guest(info, &zero, 4U, from_syscall_fast)) return 0;
            if (ret_len && !ntqit_write_guest(ret_len, &out_rl, 4U, from_syscall_fast)) return 0;
            *out_status = 0U;
            uint64_t h = atomic_fetch_add_explicit(&g_bo6_ntqit_remote_hits, 1ULL, memory_order_relaxed) + 1ULL;
            if (from_syscall_fast) {
                atomic_fetch_add_explicit(&g_bo6_ntqit_sysc_hits, 1ULL, memory_order_relaxed);
            }
            ntqit_maybe_log_debug(h);
            return 1;
        }
        return 0;
    }

    /* cls == NTQIT_CLASS_BASIC (0) */
    uint32_t copy_len = (info_len < (uint32_t)sizeof(WinThreadBasicInfo))
                        ? info_len : (uint32_t)sizeof(WinThreadBasicInfo);
    if (info == NULL || (copy_len > 0U && !ntqit_user_ptr_ok(info, copy_len))) return 0;

    uint64_t cur_gen = atomic_load_explicit(&g_ntqit_setinfo_gen, memory_order_acquire);
    if (is_self) {
        if (!ntqit_user_ptr_ok((const void *)(uintptr_t)teb, 0x50U)) return 0;
        if (!g_tls_ntqit_self.valid || g_tls_ntqit_self.gen != cur_gen || g_tls_ntqit_self.teb != teb) {
            return 0;
        }
        uint64_t self_ptr = 0ULL, pid = 0ULL, tid = 0ULL;
        if (from_syscall_fast) {
            if (!safe_read(teb + 0x30ULL, &self_ptr, sizeof(self_ptr)) ||
                !safe_read(teb + 0x40ULL, &pid, sizeof(pid)) ||
                !safe_read(teb + 0x48ULL, &tid, sizeof(tid))) {
                return 0;
            }
        } else {
            self_ptr = *(const uint64_t *)(uintptr_t)(teb + 0x30ULL);
            pid      = *(const uint64_t *)(uintptr_t)(teb + 0x40ULL);
            tid      = *(const uint64_t *)(uintptr_t)(teb + 0x48ULL);
        }
        if (self_ptr != teb || pid == 0ULL || tid == 0ULL) return 0;
        WinThreadBasicInfo tbi;
        tbi.ExitStatus     = WIN_STATUS_PENDING;
        tbi.pad0           = 0U;
        tbi.TebBaseAddress = self_ptr;
        tbi.UniqueProcess  = pid;
        tbi.UniqueThread   = tid;
        tbi.AffinityMask   = g_tls_ntqit_self.affinity;
        tbi.Priority       = g_tls_ntqit_self.priority;
        tbi.BasePriority   = g_tls_ntqit_self.base_priority;
        if (copy_len > 0U && !ntqit_write_guest(info, &tbi, copy_len, from_syscall_fast)) return 0;
        if (ret_len && !ntqit_write_guest(ret_len, &copy_len, 4U, from_syscall_fast)) return 0;
        *out_status = 0U;
        uint64_t h = atomic_fetch_add_explicit(&g_bo6_ntqit_self_hits, 1ULL, memory_order_relaxed) + 1ULL;
        if (from_syscall_fast) {
            atomic_fetch_add_explicit(&g_bo6_ntqit_sysc_hits, 1ULL, memory_order_relaxed);
        }
        ntqit_maybe_log_debug(h);
        return 1;
    }

    if (handle == NULL || (intptr_t)handle < 0) return 0;
    uint32_t idx = ntqit_remote_slot_idx(handle);
    NtqitRemoteSlot *sl = &g_ntqit_remote[idx];
    uint32_t s1 = atomic_load_explicit(&sl->seq, memory_order_acquire);
    if (s1 & 1U) return 0;
    uint64_t sh = sl->handle;
    uint64_t sexp = sl->expires_ns;
    uint64_t sgen = sl->setinfo_gen;
    uint8_t  stbi = sl->has_tbi;
    WinThreadBasicInfo tbi = sl->tbi;
    atomic_thread_fence(memory_order_acquire);
    if (atomic_load_explicit(&sl->seq, memory_order_relaxed) != s1) return 0;
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (sh == (uint64_t)(uintptr_t)handle && stbi && sgen == cur_gen && now < sexp) {
        if (copy_len > 0U && !ntqit_write_guest(info, &tbi, copy_len, from_syscall_fast)) return 0;
        if (ret_len && !ntqit_write_guest(ret_len, &copy_len, 4U, from_syscall_fast)) return 0;
        *out_status = 0U;
        uint64_t h = atomic_fetch_add_explicit(&g_bo6_ntqit_remote_hits, 1ULL, memory_order_relaxed) + 1ULL;
        if (from_syscall_fast) {
            atomic_fetch_add_explicit(&g_bo6_ntqit_sysc_hits, 1ULL, memory_order_relaxed);
        }
        ntqit_maybe_log_debug(h);
        return 1;
    }
    return 0;
}

static void sp22_splash_gate_log_disarm(int main_ready, uint64_t now, uint64_t splash_ns)
{
    if (atomic_exchange_explicit(&g_sp22_gate_done, 1, memory_order_acq_rel) == 0) {
        uint64_t elapsed_ns = (now >= splash_ns) ? (now - splash_ns) : 0ULL;
        fprintf(stderr,
                "[bo6-ca] sp22 splash gate disarmed (%s, elapsed=%.2fs, paced=%llu, fg_spoof=%llu, ntqit_yields=%llu)\n",
                main_ready ? "main_window+800ms" : "6s_ceiling",
                (double)elapsed_ns / 1e9,
                (unsigned long long)atomic_load_explicit(&g_sp22_delay_paced, memory_order_relaxed),
                (unsigned long long)atomic_load_explicit(&g_sp22_fg_spoofs, memory_order_relaxed),
                (unsigned long long)atomic_load_explicit(&g_sp22_gate_yields, memory_order_relaxed));
        fflush(stderr);
    }
}

static __thread int g_tls_sp22_exempt = -1;

static int sp22_thread_exempt_from_gate(void)
{
    if (g_tls_sp22_exempt == 1) return 1;
    if (pthread_main_np()) {
        g_tls_sp22_exempt = 1;
        return 1;
    }
    uint64_t tid = 0;
    pthread_threadid_np(NULL, &tid);
    uint64_t splash_tid = atomic_load_explicit(&g_sp22_splash_tid, memory_order_relaxed);
    if (tid != 0ULL && splash_tid != 0ULL && tid == splash_tid) {
        g_tls_sp22_exempt = 1;
        return 1;
    }
    if (g_tls_sp22_exempt == 0) return 0;
    char name[64];
    name[0] = '\0';
    if (pthread_getname_np(pthread_self(), name, sizeof(name)) == 0 && name[0] != '\0') {
        if (strncmp(name, "MainThrd", 8) == 0 ||
            strncmp(name, "D3DM", 4) == 0 ||
            strncmp(name, "MPL", 3) == 0 ||
            strncmp(name, "wine_", 5) == 0 ||
            strncmp(name, "DB", 2) == 0 ||
            strncmp(name, "File", 4) == 0) {
            g_tls_sp22_exempt = 1;
            return 1;
        }
        g_tls_sp22_exempt = 0;
    }
    return 0;
}

typedef uint32_t (*nt_delay_exec_fn)(uint8_t alertable, const int64_t *timeout);
static nt_delay_exec_fn g_orig_nt_delay_exec = NULL;

static uint32_t my_nt_delay_execution(uint8_t alertable, const int64_t *timeout)
{
    int64_t tval = 0;
    int is_rel_sleep = 0;
    if (g_sp22_splash_gate_enabled &&
        !atomic_load_explicit(&g_sp22_gate_done, memory_order_relaxed) &&
        timeout != NULL && (uintptr_t)timeout >= 0x10000ULL &&
        (uintptr_t)timeout < 0x7ffffffff000ULL &&
        safe_read((uint64_t)(uintptr_t)timeout, &tval, sizeof(tval)) && tval <= -100000LL) {
        is_rel_sleep = 1;
    }
    uint32_t st = g_orig_nt_delay_exec(alertable, timeout);
    if (!is_rel_sleep || !g_sp22_splash_gate_enabled ||
        atomic_load_explicit(&g_sp22_gate_done, memory_order_relaxed)) {
        return st;
    }
    uint64_t splash_ns = atomic_load_explicit(&g_sp22_splash_ns, memory_order_acquire);
    if (!splash_ns) return st;
    if (sp22_thread_exempt_from_gate()) return st;

    int paced_here = 0;
    for (;;) {
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        uint64_t main_ns = atomic_load_explicit(&g_sp22_main_win_ns, memory_order_acquire);
        int main_ready = (main_ns != 0ULL && now >= main_ns && (now - main_ns) >= 800000000ULL);
        int timed_out  = (now >= splash_ns && (now - splash_ns) >= 6000000000ULL);
        if (main_ready || timed_out ||
            atomic_load_explicit(&g_sp22_gate_done, memory_order_relaxed)) {
            if (main_ready || timed_out) sp22_splash_gate_log_disarm(main_ready, now, splash_ns);
            break;
        }
        if (!paced_here) {
            paced_here = 1;
            atomic_fetch_add_explicit(&g_sp22_delay_paced, 1ULL, memory_order_relaxed);
        }
        usleep(50000);
    }
    return st;
}

static void try_hook_ntdll_delay_exec(const struct mach_header_64 *mh, intptr_t slide)
{
    if (g_ntdll_delay_patched || !g_sp22_splash_gate_enabled) return;
    uint64_t p_tbl = find_macho_sym(mh, slide, "_syscalls");
    uint64_t p_de  = find_macho_sym(mh, slide, "_wrap_NtDelayExecution");
    if (!p_de) p_de = find_macho_sym(mh, slide, "_NtDelayExecution");
    if (!p_tbl || !p_de) return;
    uint64_t want = p_de & 0x0000FFFFFFFFFFFFULL;
    uint32_t found_idx = UINT32_MAX;
    for (uint32_t idx = 0; idx < 1024U; idx++) {
        uint64_t v = 0;
        if (!safe_read(p_tbl + (uint64_t)idx * 8ULL, &v, sizeof(v))) break;
        if ((v & 0x0000FFFFFFFFFFFFULL) == want) {
            found_idx = idx;
            break;
        }
    }
    if (found_idx == UINT32_MAX) return;
    g_orig_nt_delay_exec = (nt_delay_exec_fn)(uintptr_t)p_de;
    atomic_thread_fence(memory_order_release);
    if (patch_data_slot(p_tbl + (uint64_t)found_idx * 8ULL,
                        (uint64_t)(uintptr_t)&my_nt_delay_execution) == BO6_PATCH_OK) {
        g_ntdll_delay_patched = 1;
        fprintf(stderr, "[bo6-ca] armed sp22 splash NtDelayExecution pacing gate (ssn=0x%x)\n", found_idx);
        fflush(stderr);
    } else {
        g_orig_nt_delay_exec = NULL;
    }
}

static void sp22_splash_gate_maybe_pace(void)
{
    if (!g_sp22_splash_gate_enabled ||
        atomic_load_explicit(&g_sp22_gate_done, memory_order_relaxed)) {
        return;
    }
    uint64_t splash_ns = atomic_load_explicit(&g_sp22_splash_ns, memory_order_acquire);
    if (!splash_ns) return;

    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t main_ns = atomic_load_explicit(&g_sp22_main_win_ns, memory_order_acquire);
    int main_ready = (main_ns != 0ULL && now >= main_ns && (now - main_ns) >= 800000000ULL);
    int timed_out  = (now >= splash_ns && (now - splash_ns) >= 6000000000ULL);
    if (main_ready || timed_out) {
        sp22_splash_gate_log_disarm(main_ready, now, splash_ns);
        return;
    }

    if (sp22_thread_exempt_from_gate()) return;

    if (++g_tls_sp22_gate_calls <= 16U) return;

    atomic_fetch_add_explicit(&g_sp22_gate_yields, 1ULL, memory_order_relaxed);
    usleep(1500);
}

static uint32_t my_nt_query_information_thread(void *handle, uint32_t cls, void *info,
                                               uint32_t info_len, uint32_t *ret_len)
{
    sp22_splash_gate_maybe_pace();

    if (!g_ntqit_fast_enabled || (cls != NTQIT_CLASS_BASIC && cls != NTQIT_CLASS_IS_TERMINATED)) {
        return g_orig_ntqit(handle, cls, info, info_len, ret_len);
    }

    uint64_t teb = g_ntdll_current_teb ? (uint64_t)(uintptr_t)g_ntdll_current_teb() : 0ULL;
    uint32_t cached_st = 0U;
    if (ntqit_try_serve_cached(handle, cls, info, info_len, ret_len, teb, &cached_st, 0)) {
        return cached_st;
    }

    atomic_fetch_add_explicit(&g_bo6_ntqit_misses, 1ULL, memory_order_relaxed);
    uint64_t set_gen_before = atomic_load_explicit(&g_ntqit_setinfo_gen, memory_order_acquire);
    int is_self = ((uintptr_t)handle == ~(uintptr_t)1ULL);

    if (cls == NTQIT_CLASS_BASIC && info != NULL &&
        ntqit_user_ptr_ok(info, (info_len < 48U) ? info_len : 48U) &&
        (ret_len == NULL || ntqit_user_ptr_ok(ret_len, 4U))) {
        uint64_t close_gen_before = 0ULL;
        if (!is_self && handle != NULL && (intptr_t)handle > 0) {
            close_gen_before = atomic_load_explicit(
                &g_ntqit_remote[ntqit_remote_slot_idx(handle)].close_gen, memory_order_acquire);
        }
        WinThreadBasicInfo full_tbi;
        memset(&full_tbi, 0, sizeof(full_tbi));
        uint32_t full_ret = 0U;
        uint32_t st = g_orig_ntqit(handle, NTQIT_CLASS_BASIC, &full_tbi,
                                   (uint32_t)sizeof(full_tbi), &full_ret);
        if (st == 0U) {
            uint32_t copy_len = (info_len < (uint32_t)sizeof(full_tbi))
                                ? info_len : (uint32_t)sizeof(full_tbi);
            if (copy_len > 0U) memcpy(info, &full_tbi, copy_len);
            if (ret_len) *ret_len = copy_len;
            if (is_self) {
                if (ntqit_user_ptr_ok((const void *)(uintptr_t)teb, 0x50U) &&
                    full_tbi.TebBaseAddress == teb &&
                    atomic_load_explicit(&g_ntqit_setinfo_gen, memory_order_acquire) == set_gen_before) {
                    g_tls_ntqit_self.teb           = teb;
                    g_tls_ntqit_self.gen           = set_gen_before;
                    g_tls_ntqit_self.affinity      = full_tbi.AffinityMask;
                    g_tls_ntqit_self.priority      = full_tbi.Priority;
                    g_tls_ntqit_self.base_priority = full_tbi.BasePriority;
                    g_tls_ntqit_self.valid         = 1U;
                }
            } else if (handle != NULL && (intptr_t)handle > 0) {
                if (full_tbi.ExitStatus == WIN_STATUS_PENDING) {
                    ntqit_remote_store(handle, set_gen_before, close_gen_before, &full_tbi, 0);
                } else {
                    ntqit_remote_invalidate(handle);
                }
            }
        }
        return st;
    }

    if (cls == NTQIT_CLASS_IS_TERMINATED && !is_self && handle != NULL && (intptr_t)handle > 0 &&
        info != NULL && info_len == 4U && ntqit_user_ptr_ok(info, 4U)) {
        uint64_t close_gen_before = atomic_load_explicit(
            &g_ntqit_remote[ntqit_remote_slot_idx(handle)].close_gen, memory_order_acquire);
        uint32_t st = g_orig_ntqit(handle, cls, info, info_len, ret_len);
        if (st == 0U) {
            uint32_t term_val = 0U;
            memcpy(&term_val, info, 4U);
            if (term_val == 0U) {
                ntqit_remote_store(handle, set_gen_before, close_gen_before, NULL, 1);
            } else {
                ntqit_remote_invalidate(handle);
            }
        }
        return st;
    }

    return g_orig_ntqit(handle, cls, info, info_len, ret_len);
}

static uint32_t my_nt_set_information_thread(void *handle, uint32_t cls, void *info, uint32_t len)
{
    atomic_fetch_add_explicit(&g_ntqit_setinfo_gen, 1ULL, memory_order_acq_rel);
    uint32_t st = g_orig_ntsit(handle, cls, info, len);
    atomic_fetch_add_explicit(&g_ntqit_setinfo_gen, 1ULL, memory_order_acq_rel);
    return st;
}

static uint32_t my_nt_close(void *handle)
{
    ntqit_remote_invalidate(handle);
    uint32_t st = g_orig_ntclose(handle);
    ntqit_remote_invalidate(handle);
    return st;
}

static uint32_t my_nt_terminate_thread(void *handle, uint32_t exit_code)
{
    if (!handle || (uintptr_t)handle == ~(uintptr_t)1ULL) {
        g_tls_ntqit_self.valid = 0U;
    } else {
        ntqit_remote_invalidate(handle);
    }
    /* Bump global gen for remote handles too so duplicated handles to the same thread
     * can never observe stale STATUS_PENDING / Terminated=0. */
    atomic_fetch_add_explicit(&g_ntqit_setinfo_gen, 1ULL, memory_order_acq_rel);
    uint32_t st = g_orig_ntterm(handle, exit_code);
    if (!handle || (uintptr_t)handle == ~(uintptr_t)1ULL) {
        g_tls_ntqit_self.valid = 0U;
    } else {
        ntqit_remote_invalidate(handle);
    }
    atomic_fetch_add_explicit(&g_ntqit_setinfo_gen, 1ULL, memory_order_acq_rel);
    return st;
}

static void ntqit_log_summary_atexit(void)
{
    if (!g_ntqit_debug_enabled || !g_ntqit_patched) return;
    fprintf(stderr,
        "[bo6-ca] NtQueryInformationThread summary: self_hits=%llu remote_hits=%llu sysc_fast=%llu misses=%llu\n",
        (unsigned long long)atomic_load_explicit(&g_bo6_ntqit_self_hits, memory_order_relaxed),
        (unsigned long long)atomic_load_explicit(&g_bo6_ntqit_remote_hits, memory_order_relaxed),
        (unsigned long long)atomic_load_explicit(&g_bo6_ntqit_sysc_hits, memory_order_relaxed),
        (unsigned long long)atomic_load_explicit(&g_bo6_ntqit_misses, memory_order_relaxed));
    fflush(stderr);
}

static void try_hook_ntdll_ntqit(const struct mach_header_64 *mh, intptr_t slide)
{
    if (g_ntqit_patched || (!g_ntqit_fast_enabled && !g_async_key_guard_enabled && !g_sp22_splash_gate_enabled)) return;
    uint64_t p_teb = find_macho_sym(mh, slide, "_NtCurrentTeb");
    if (p_teb) {
        g_ntdll_current_teb = (ntdll_current_teb_fn)(uintptr_t)p_teb;
    }
    if ((!g_ntqit_fast_enabled && !g_sp22_splash_gate_enabled) || !p_teb) return;

    uint64_t p_tbl   = find_macho_sym(mh, slide, "_syscalls");
    uint64_t p_ntqit = find_macho_sym(mh, slide, "_NtQueryInformationThread");
    uint64_t p_ntsit = find_macho_sym(mh, slide, "_NtSetInformationThread");
    uint64_t p_close = find_macho_sym(mh, slide, "_NtClose");
    uint64_t p_term  = find_macho_sym(mh, slide, "_NtTerminateThread");
    if (!p_tbl || !p_ntqit || !p_ntsit || !p_close || !p_term) return;

    uint64_t w_qit = p_ntqit & 0x0000FFFFFFFFFFFFULL;
    uint64_t w_sit = p_ntsit & 0x0000FFFFFFFFFFFFULL;
    uint64_t w_cls = p_close & 0x0000FFFFFFFFFFFFULL;
    uint64_t w_trm = p_term  & 0x0000FFFFFFFFFFFFULL;
    uint32_t ssn_qit = UINT32_MAX, ssn_sit = UINT32_MAX;
    uint32_t ssn_cls = UINT32_MAX, ssn_trm = UINT32_MAX;

    for (uint32_t idx = 0; idx < 1024U; idx++) {
        uint64_t v = 0;
        if (!safe_read(p_tbl + (uint64_t)idx * 8ULL, &v, sizeof(v))) break;
        uint64_t stripped = v & 0x0000FFFFFFFFFFFFULL;
        if (stripped == w_qit) ssn_qit = idx;
        else if (stripped == w_sit) ssn_sit = idx;
        else if (stripped == w_cls) ssn_cls = idx;
        else if (stripped == w_trm) ssn_trm = idx;
    }
    if (ssn_qit == UINT32_MAX || ssn_sit == UINT32_MAX ||
        ssn_cls == UINT32_MAX || ssn_trm == UINT32_MAX) {
        return;
    }

    g_orig_ntqit   = (nt_query_info_thread_fn)(uintptr_t)p_ntqit;
    g_orig_ntsit   = (nt_set_info_thread_fn)(uintptr_t)p_ntsit;
    g_orig_ntclose = (nt_close_fn)(uintptr_t)p_close;
    g_orig_ntterm  = (nt_terminate_thread_fn)(uintptr_t)p_term;
    atomic_thread_fence(memory_order_release);

    uint64_t r_sit = (uint64_t)(uintptr_t)&my_nt_set_information_thread;
    uint64_t r_cls = (uint64_t)(uintptr_t)&my_nt_close;
    uint64_t r_trm = (uint64_t)(uintptr_t)&my_nt_terminate_thread;
    uint64_t r_qit = (uint64_t)(uintptr_t)&my_nt_query_information_thread;

    /* Install invalidation hooks BEFORE NtQueryInformationThread so cache can never go stale. */
    if (patch_data_slot(p_tbl + (uint64_t)ssn_sit * 8ULL, r_sit) != BO6_PATCH_OK) return;
    if (patch_data_slot(p_tbl + (uint64_t)ssn_cls * 8ULL, r_cls) != BO6_PATCH_OK) {
        (void)patch_data_slot(p_tbl + (uint64_t)ssn_sit * 8ULL, p_ntsit);
        return;
    }
    if (patch_data_slot(p_tbl + (uint64_t)ssn_trm * 8ULL, r_trm) != BO6_PATCH_OK) {
        (void)patch_data_slot(p_tbl + (uint64_t)ssn_cls * 8ULL, p_close);
        (void)patch_data_slot(p_tbl + (uint64_t)ssn_sit * 8ULL, p_ntsit);
        return;
    }
    if (patch_data_slot(p_tbl + (uint64_t)ssn_qit * 8ULL, r_qit) != BO6_PATCH_OK) {
        (void)patch_data_slot(p_tbl + (uint64_t)ssn_trm * 8ULL, p_term);
        (void)patch_data_slot(p_tbl + (uint64_t)ssn_cls * 8ULL, p_close);
        (void)patch_data_slot(p_tbl + (uint64_t)ssn_sit * 8ULL, p_ntsit);
        return;
    }

    g_ntqit_unix_ssn = ssn_qit;
    g_ntqit_patched = 1;
    if (g_ntqit_pe_ssn != UINT32_MAX && g_ntqit_pe_ssn == ssn_qit) {
        g_ntqit_pe_ssn_verified = 1;
        if (atomic_load_explicit(&g_syscall_fast_armed, memory_order_seq_cst)) {
            __atomic_store_n(&g_bo6_fast_ssn_ntqit, ssn_qit, __ATOMIC_RELEASE);
        }
    }
    fprintf(stderr, "[bo6-ca] armed ntdll.so NtQueryInformationThread zero-IPC fast-path (ssn=0x%x)\n", ssn_qit);
    fflush(stderr);
}

/* Tier B fast-path invoked from bo6_syscall_handler_tramp (slots[1]) before
 * libcrossarchitecture.so:_syscall_raise_emulation_exception runs bzero(0x930) + 0x40000039.
 * Returns 1 if satisfied inline (guest RAX written in [ca_ctx+0x10]); 0 to fall through. */
__attribute__((used))
int bo6_syscall_fast_c(uint64_t next_rip, uint64_t ca_ctx_tagged, uint64_t teb_x18)
{
    (void)next_rip;
    uint64_t ca_ctx = ca_ctx_tagged & 0x7FFFFFFFFFFFFFFFULL;
    if (ca_ctx < 0x10000ULL || ca_ctx >= 0x7ffffffff000ULL ||
        teb_x18 < 0x10000ULL || teb_x18 >= 0x7ffffffff000ULL) {
        return 0;
    }
    /* Never bypass single-step or pending deferred exceptions. */
    if (*(const uint8_t *)(uintptr_t)(ca_ctx + 0x15cULL) != 0U) return 0;
    if ((*(const uint64_t *)(uintptr_t)(ca_ctx + 0x98ULL) & 0x10ULL) != 0ULL) return 0;
    if (*(const uint32_t *)(uintptr_t)(ca_ctx + 0x178ULL) != 0U) return 0;

    /* Runtime ABI self-verification against libcrossarchitecture.so TEB extension pointers. */
    uint64_t teb_ext = *(const uint64_t *)(uintptr_t)(teb_x18 + 0x1788ULL);
    if (teb_ext < 0x10000ULL || teb_ext >= 0x7ffffffff000ULL) return 0;
    if (*(const uint64_t *)(uintptr_t)(teb_ext + 0x40ULL) != ca_ctx + 0x10ULL ||
        *(const uint64_t *)(uintptr_t)(teb_ext + 0x48ULL) != ca_ctx + 0x190ULL) {
        return 0;
    }

    uint64_t *gprs = (uint64_t *)(uintptr_t)(ca_ctx + 0x10ULL);
    uint64_t ssn = gprs[0];

    uint32_t ak_ssn = __atomic_load_n(&g_bo6_fast_ssn_asynckey, __ATOMIC_ACQUIRE);
    if (ak_ssn != 0U && ssn == (uint64_t)ak_ssn) {
        bo6_async_key_guard_check(teb_x18);
        g_tls_ak_guard.skip_next_unix = 1U;
        return 0; /* Fall through to return authentic live key state at <=1 kHz */
    }

    uint32_t qit_ssn = __atomic_load_n(&g_bo6_fast_ssn_ntqit, __ATOMIC_ACQUIRE);
    if (qit_ssn != 0U && ssn == (uint64_t)qit_ssn &&
        g_ntqit_fast_enabled && g_bo6_syscall_x86_resume != NULL) {
        uint32_t cls = (uint32_t)gprs[2]; /* RDX */
        if (cls != NTQIT_CLASS_BASIC && cls != NTQIT_CLASS_IS_TERMINATED) return 0;
        void *handle     = (void *)(uintptr_t)gprs[10]; /* R10 (Win64 syscall arg1) */
        void *info       = (void *)(uintptr_t)gprs[8];  /* R8 */
        uint32_t infolen = (uint32_t)gprs[9];           /* R9 */
        uint64_t grsp    = gprs[4];                     /* RSP */
        if (grsp < 0x10000ULL || grsp >= 0x7ffffffff000ULL - 0x30ULL) return 0;
        uint64_t retlen_raw = 0ULL;
        if (!safe_read(grsp + 0x28ULL, &retlen_raw, sizeof(retlen_raw))) return 0;
        uint32_t *retlen = (uint32_t *)(uintptr_t)retlen_raw;
        uint32_t st = 0U;
        if (ntqit_try_serve_cached(handle, cls, info, infolen, retlen, teb_x18, &st, 1)) {
            gprs[0] = (uint64_t)st;
            return 1;
        }
    }
    return 0;
}

/* --- Diagnostics & x86-64 decoders --- */
static void log_hex64(char *dst, uint64_t v)
{
    static const char hx[] = "0123456789abcdef";
    for (int i = 15; i >= 0; i--) {
        dst[i] = hx[v & 0xF];
        v >>= 4;
    }
}

static void log_unhandled_exc(uint32_t kind, uint32_t x86_exc, uint64_t rip, uint64_t rsp, const uint8_t *code)
{
    if (!g_debug_enabled) return;
    if (atomic_fetch_add(&g_diag_hits, 1) >= 24) return;
    static const char hx[] = "0123456789abcdef";
    char buf[340];
    int n = 0;
    const char *p1 = "[bo6-ca] exc kind=";
    while (*p1) buf[n++] = *p1++;
    buf[n++] = hx[kind & 0xF];
    const char *p2 = " code=0x";
    while (*p2) buf[n++] = *p2++;
    for (int i = 7; i >= 0; i--) buf[n++] = hx[(x86_exc >> (i * 4)) & 0xF];
    const char *p3 = " rip=0x";
    while (*p3) buf[n++] = *p3++;
    log_hex64(buf + n, rip);
    n += 16;
    const char *pe = " ec=";
    while (*pe) buf[n++] = *pe++;
    int ec = g_is_ec_bitmap ? g_is_ec_bitmap(rip) : 9;
    buf[n++] = hx[ec & 0xF];
    const char *ps = " rsp=0x";
    while (*ps) buf[n++] = *ps++;
    log_hex64(buf + n, rsp);
    n += 16;
    uint64_t stk[4] = {0, 0, 0, 0};
    if (rsp >= 0x10000ULL && rsp < 0x7fffffffffffULL) {
        (void)safe_read(rsp, stk, sizeof(stk));
    }
    const char *pt = " stk=";
    while (*pt) buf[n++] = *pt++;
    for (int i = 0; i < 4; i++) {
        log_hex64(buf + n, stk[i]);
        n += 16;
        buf[n++] = ' ';
    }
    const char *p4 = "bytes=";
    while (*p4) buf[n++] = *p4++;
    for (int i = 0; i < 8; i++) {
        buf[n++] = hx[(code[i] >> 4) & 0xF];
        buf[n++] = hx[code[i] & 0xF];
        buf[n++] = ' ';
    }
    buf[n++] = '\n';
    (void)write(STDERR_FILENO, buf, (size_t)n);
}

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

static int decode_hint_nop(const uint8_t *p, int max_len)
{
    int i = 0;
    while (i < 10 && i < max_len) {
        uint8_t b = p[i];
        if (b == 0x66 || b == 0x67 || b == 0xF0 || b == 0xF2 || b == 0xF3 ||
            b == 0x26 || b == 0x2E || b == 0x36 || b == 0x3E || b == 0x64 || b == 0x65) {
            i++;
        } else {
            break;
        }
    }
    if (i < max_len && (p[i] & 0xF0) == 0x40) i++;
    if (i + 2 >= max_len) return 0;
    if (p[i] != 0x0F) return 0;
    uint8_t op2 = p[i + 1];
    if (!((op2 >= 0x18 && op2 <= 0x1F) || op2 == 0x0D)) return 0;
    i += 2;
    return decode_modrm(p, i, max_len);
}

static int decode_div_idiv(const uint8_t *p, int max_len, int *op_kind)
{
    int i = 0, has_66 = 0, has_rex_w = 0;
    while (i < 10 && i < max_len) {
        uint8_t b = p[i];
        if (b == 0x66) {
            has_66 = 1;
            i++;
        } else if (b == 0x67 || b == 0xF0 || b == 0xF2 || b == 0xF3 ||
                   b == 0x26 || b == 0x2E || b == 0x36 || b == 0x3E || b == 0x64 || b == 0x65) {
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
    uint8_t reg = (p[i + 1] >> 3) & 7;
    if (reg != 6 && reg != 7) return 0;
    i++;
    if (op == 0xF6) *op_kind = 1;
    else if (has_66 && !has_rex_w) *op_kind = 2;
    else *op_kind = 3;
    return decode_modrm(p, i, max_len);
}

/* Exact CrossArchitecture _convert_to_arm_context (0x2aa0) x86_ctx GPR byte offsets
 * indexed by architectural x86-64 ModR/M + REX.B register index (0=RAX .. 15=R15). */
static const uint16_t k_x86_ctx_gpr_off[16] = {
    0x18, /* 0: RAX */
    0x28, /* 1: RCX */
    0x30, /* 2: RDX */
    0x20, /* 3: RBX */
    0x50, /* 4: RSP */
    0x48, /* 5: RBP */
    0x40, /* 6: RSI */
    0x38, /* 7: RDI */
    0x58, /* 8: R8  */
    0x60, /* 9: R9  */
    0x68, /* 10: R10 */
    0x70, /* 11: R11 */
    0x78, /* 12: R12 */
    0x80, /* 13: R13 */
    0x88, /* 14: R14 */
    0x90  /* 15: R15 */
};

/* Fast-path (<200 ns, action=4) emulation for kernel-driver ring-0 instructions inside
 * winedevice-ec.exe (SIL_CROSSARCH_DRV_HOST=1):
 *   - 0F 23 /r (MOV DR0..DR7, reg64) & 0F 21 /r (MOV reg64, DR0..DR7), incl. REX.B R8..R15:
 *     CrossArchitecture lacks DR0..DR7 in x86_ctx and zeroes AMD64_CONTEXT on action=1,
 *     which broke Arxan CFF dispatchers using DR0..DR7 as virtual scratch registers in
 *     geirdriful.sys (~18,769 writes / ~53 hub reads + DR7 & 0xAA == 0 checks).
 *   - FA (CLI), FB (STI), 0F 20 /r (MOV reg64, CR0/2/3/4/8), 0F 22 /r (MOV CRn, reg64). */
static int emulate_dr_or_ring0_insn(const uint8_t *p, int max_len, uint8_t *x86_ctx,
                                    int allow_dr, int allow_ring0, int *out_is_ring0)
{
    if ((!allow_dr && !allow_ring0) || !p || !x86_ctx || max_len < 1) return 0;
    int i = 0;
    while (i < 10 && i < max_len) {
        uint8_t b = p[i];
        if (b == 0x66 || b == 0x67 || b == 0xF0 || b == 0xF2 || b == 0xF3 ||
            b == 0x26 || b == 0x2E || b == 0x36 || b == 0x3E || b == 0x64 || b == 0x65) {
            i++;
        } else {
            break;
        }
    }
    uint8_t rex = 0;
    if (i < max_len && (p[i] & 0xF0U) == 0x40U) {
        rex = p[i++];
    }
    if (i >= max_len) return 0;

    if (allow_ring0 && (p[i] == 0xFAU || p[i] == 0xFBU)) {
        if (out_is_ring0) *out_is_ring0 = 1;
        return i + 1;
    }

    if (i + 2 >= max_len || p[i] != 0x0FU) return 0;
    uint8_t op2 = p[i + 1];
    uint8_t modrm = p[i + 2];
    if ((modrm & 0xC0U) != 0xC0U) return 0;

    uint32_t reg_idx = ((uint32_t)(modrm >> 3) & 7U) | ((rex & 4U) ? 8U : 0U);
    uint32_t rm_gpr  = ((uint32_t)modrm & 7U) | ((rex & 1U) ? 8U : 0U);

    if (allow_dr && (op2 == 0x21U || op2 == 0x23U)) {
        if (reg_idx >= 8U) return 0; /* DR8..DR15 do not exist on x86-64 (#UD) */
        if (!g_tls_x86_dr_init) {
            g_tls_x86_dr[0] = 0ULL;
            g_tls_x86_dr[1] = 0ULL;
            g_tls_x86_dr[2] = 0ULL;
            g_tls_x86_dr[3] = 0ULL;
            g_tls_x86_dr[4] = 0xFFFF0FF0ULL;
            g_tls_x86_dr[5] = 0x00000400ULL;
            g_tls_x86_dr[6] = 0xFFFF0FF0ULL;
            g_tls_x86_dr[7] = 0x00000400ULL;
            g_tls_x86_dr_init = 1;
        }
        if (op2 == 0x23U) {
            uint64_t val = 0;
            memcpy(&val, x86_ctx + k_x86_ctx_gpr_off[rm_gpr], 8);
            if (reg_idx == 4U || reg_idx == 6U) {
                g_tls_x86_dr[4] = val;
                g_tls_x86_dr[6] = val;
            } else if (reg_idx == 5U || reg_idx == 7U) {
                g_tls_x86_dr[5] = val;
                g_tls_x86_dr[7] = val;
            } else {
                g_tls_x86_dr[reg_idx] = val;
            }
        } else {
            uint64_t val = g_tls_x86_dr[reg_idx];
            memcpy(x86_ctx + k_x86_ctx_gpr_off[rm_gpr], &val, 8);
        }
        if (out_is_ring0) *out_is_ring0 = 0;
        return i + 3;
    }

    if (allow_ring0 && (op2 == 0x20U || op2 == 0x22U)) {
        if (reg_idx != 0U && reg_idx != 2U && reg_idx != 3U && reg_idx != 4U && reg_idx != 8U) {
            return 0;
        }
        if (op2 == 0x20U) {
            uint64_t cr_val = 0ULL;
            if (reg_idx == 0U) cr_val = 0x80050033ULL;
            else if (reg_idx == 3U) cr_val = 0x001AD000ULL;
            else if (reg_idx == 4U) cr_val = 0x001506F8ULL;
            memcpy(x86_ctx + k_x86_ctx_gpr_off[rm_gpr], &cr_val, 8);
        }
        if (out_is_ring0) *out_is_ring0 = 1;
        return i + 3;
    }
    return 0;
}

/* --- Tier B.1 & B.2: SP-alignment pad page & 16 KB false-sharing promotion --- */
static void init_sp_pad_page(void)
{
    if (g_bo6_sp_pad_page) return;
    void *pg = mmap(NULL, 0x4000, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (pg == MAP_FAILED) return;
    uint8_t *b = (uint8_t *)pg;
    memset(b, 0xCC, 0x4000);
    b[0] = 0xC3;
    for (int r = 1; r < 16; r++) {
        uint8_t *s = b + r * 16;
        s[0] = 0x48; s[1] = 0x8D; s[2] = 0x64; s[3] = 0x24; s[4] = (uint8_t)r;
        s[5] = 0xC3;
    }
    if (mprotect(pg, 0x4000, PROT_READ | PROT_EXEC) != 0) {
        munmap(pg, 0x4000);
        return;
    }
    sys_icache_invalidate(pg, 0x4000);
    g_bo6_sp_pad_page = pg;
}

__attribute__((visibility("hidden"))) extern atomic_ullong g_bo6_rwx_vm_gen;

/* Main game executable range [g_main_exe_base, g_main_exe_end), discovered once safely
 * via Wine ARM64EC TEB->PEB->ImageBaseAddress (or PE32+ IMAGE_FILE_DLL==0 fallback).
 * Main EXE pages stay on strict single-cache-line <=64B monotonic [far_min..far_max] +
 * >=128 hits so Arxan .text decrypt/re-encrypt pages never execute stale JIT blocks, while
 * DLLs (e.g. Themida discord_game_sdk.dll at 0x180000000+) use the full 64-bit per-256B
 * dirty_mask + code_mask promotion fast-path. */
static atomic_ullong g_main_exe_base = 0ULL;
static atomic_ullong g_main_exe_end  = 0ULL;
static atomic_ullong g_main_exe_probe_gen = 0ULL;
static atomic_uint   g_main_exe_lock = 0U;

static int try_record_main_exe_at(uint64_t cand)
{
    if (cand < 0x10000ULL || cand >= 0x7ffffffff000ULL || (cand & 0xFFFFULL) != 0ULL) return 0;
    if (atomic_load_explicit(&g_main_exe_base, memory_order_acquire) != 0ULL) return 1;
    uint8_t hdr[0x400];
    if (!safe_read(cand, hdr, sizeof(hdr))) return 0;
    if (hdr[0] != 'M' || hdr[1] != 'Z') return 0;
    uint32_t pe = 0;
    memcpy(&pe, hdr + 0x3c, 4);
    if (pe > 0x200U) return 0;
    if (hdr[pe] != 'P' || hdr[pe + 1] != 'E' || hdr[pe + 2] != 0 || hdr[pe + 3] != 0) return 0;
    uint16_t nsec = 0, chars = 0, magic = 0;
    uint32_t img_sz = 0;
    memcpy(&nsec,   hdr + pe + 6, 2);
    memcpy(&chars,  hdr + pe + 22, 2);
    memcpy(&magic,  hdr + pe + 24, 2);
    memcpy(&img_sz, hdr + pe + 24 + 56, 4);
    if (magic != 0x20bU || nsec == 0U || nsec > 32U ||
        (chars & 0x2000U) != 0U /* IMAGE_FILE_DLL */ ||
        img_sz < 0x2000U || img_sz > 0x80000000U) {
        return 0;
    }
    /* Non-blocking trylock (async-signal-safe when called from write-fault handler). */
    if (atomic_exchange_explicit(&g_main_exe_lock, 1U, memory_order_acquire) == 0U) {
        if (atomic_load_explicit(&g_main_exe_base, memory_order_relaxed) == 0ULL) {
            atomic_store_explicit(&g_main_exe_end, cand + (uint64_t)img_sz, memory_order_relaxed);
            atomic_store_explicit(&g_main_exe_base, cand, memory_order_release);
        }
        atomic_store_explicit(&g_main_exe_lock, 0U, memory_order_release);
        return 1;
    }
    return atomic_load_explicit(&g_main_exe_base, memory_order_acquire) != 0ULL;
}

static int try_discover_main_exe_from_teb(uint64_t teb)
{
    if (teb < 0x10000ULL || teb >= 0x7ffffffff000ULL || (teb & 7ULL) != 0ULL) return 0;
    uint64_t self_ptr = 0ULL, peb = 0ULL, img_base = 0ULL;
    if (!safe_read(teb + 0x30ULL, &self_ptr, sizeof(self_ptr)) || self_ptr != teb) return 0;
    if (!safe_read(teb + 0x60ULL, &peb, sizeof(peb))) return 0;
    if (peb < 0x10000ULL || peb >= 0x7ffffffff000ULL || (peb & 7ULL) != 0ULL) return 0;
    if (!safe_read(peb + 0x10ULL, &img_base, sizeof(img_base))) return 0;
    return try_record_main_exe_at(img_base);
}

static void discover_main_exe_range(void)
{
    if (atomic_load_explicit(&g_main_exe_base, memory_order_acquire) != 0ULL) return;

    /* 1. Fast async-signal-safe read of Wine ARM64EC TEB (x18) -> PEB (+0x60) -> ImageBase (+0x10). */
    uint64_t x18_val = 0ULL;
    __asm__ volatile("mov %0, x18" : "=r"(x18_val));
    if (try_discover_main_exe_from_teb(x18_val)) return;

    /* 2. Fallback via ntdll.so:_NtCurrentTeb if resolved. */
    if (g_ntdll_current_teb) {
        uint64_t teb = (uint64_t)(uintptr_t)g_ntdll_current_teb();
        if (teb != x18_val && try_discover_main_exe_from_teb(teb)) return;
    }

    /* 3. One-time per-VM-epoch fallback probe of standard Win64 non-ASLR EXE base 0x140000000. */
    uint64_t cur_vm_gen = atomic_load_explicit(&g_bo6_rwx_vm_gen, memory_order_acquire);
    if (atomic_load_explicit(&g_main_exe_probe_gen, memory_order_acquire) != cur_vm_gen) {
        atomic_store_explicit(&g_main_exe_probe_gen, cur_vm_gen, memory_order_release);
        (void)try_record_main_exe_at(0x140000000ULL);
    }
}

static inline int fs_addr_is_main_exe(uint64_t addr)
{
    uint64_t b = atomic_load_explicit(&g_main_exe_base, memory_order_acquire);
    if (b == 0ULL) {
        discover_main_exe_range();
        b = atomic_load_explicit(&g_main_exe_base, memory_order_acquire);
    }
    if (b != 0ULL) {
        uint64_t e = atomic_load_explicit(&g_main_exe_end, memory_order_relaxed);
        if (addr >= b && addr < e) return 1;
    }
    /* Conservative fallback before main EXE base is discovered: Win64 ASLR main EXEs live in
     * 0x7ff600000000..0x7ff800000000 (never DLLs like 0x180000000+ or Wine 0x6f*). */
    if (b == 0ULL && addr >= 0x7ff600000000ULL && addr < 0x7ff800000000ULL) {
        return 1;
    }
    return 0;
}

#define FS_SLOTS            512U /* power of 2 */
#define FS_PROBE_LEN        16U
#define FS_PROMOTE_HITS     16U  /* DLLs (e.g. Themida .themida) */
#define FS_EXE_PROMOTE_HITS 128U /* Main EXE strict single-cache-line <=64B mode */
#define FS_MAX_DIRTY_GRANS  32   /* <= 8 KB (32 x 256 B) for DLL mode */
typedef struct {
    atomic_uint   seq;        /* even = stable, odd = writer active */
    atomic_uint   promoted;   /* 1 = promoted false-sharing 16KB page */
    atomic_uint   logged;     /* 1 = promotion logged once */
    atomic_uint   win_hits;   /* repeat hits (DLL) or monotonic hits (main EXE) */
    atomic_uint   is_exe;     /* 1 = main EXE strict <=64B mode, 0 = DLL dirty_mask mode */
    atomic_ullong pg16k;      /* 16KB-aligned page base, 0 = empty */
    atomic_ullong dirty_mask; /* DLL mode: 64-bit per-256B granule dirty bitmap */
    atomic_ullong code_mask;  /* DLL mode: 64-bit per-256B granule executed/queried code bitmap */
    atomic_ullong far_min;    /* Main EXE mode: monotonic min FAR (never resets on spread) */
    atomic_ullong far_max;    /* Main EXE mode: monotonic max FAR (never resets on spread) */
    atomic_ullong vm_gen;     /* g_bo6_rwx_vm_gen epoch when slot was populated */
} FsSlot;
static FsSlot g_fs[FS_SLOTS];

static inline uint32_t fs_hash_pg(uint64_t pg16k)
{
    uint64_t h = pg16k >> 14;
    h ^= h >> 9;
    return (uint32_t)(h & (FS_SLOTS - 1U));
}

static _Atomic uint32_t g_fs_ever_used = 0;

static FsSlot *fs_find(uint64_t pg16k)
{
    if (!pg16k) return NULL;
    uint32_t base = fs_hash_pg(pg16k);
    for (uint32_t p = 0; p < FS_PROBE_LEN; p++) {
        FsSlot *sl = &g_fs[(base + p) & (FS_SLOTS - 1U)];
        if (atomic_load_explicit(&sl->pg16k, memory_order_acquire) == pg16k) {
            return sl;
        }
    }
    return NULL;
}

static FsSlot *fs_find_or_alloc(uint64_t pg16k, uint64_t cur_vm_gen, uint32_t is_exe)
{
    if (!pg16k) return NULL;
    uint32_t base = fs_hash_pg(pg16k);
    FsSlot *empty_sl = NULL;
    FsSlot *victim_sl = NULL;
    uint32_t victim_hits = UINT32_MAX;
    int victim_stale = 0;

    for (uint32_t p = 0; p < FS_PROBE_LEN; p++) {
        FsSlot *sl = &g_fs[(base + p) & (FS_SLOTS - 1U)];
        uint64_t cur = atomic_load_explicit(&sl->pg16k, memory_order_acquire);
        if (cur == pg16k) return sl;
        if (cur == 0ULL) {
            if (!empty_sl) empty_sl = sl;
            continue;
        }
        uint64_t sgen = atomic_load_explicit(&sl->vm_gen, memory_order_acquire);
        if (sgen != cur_vm_gen) {
            /* Stale VM-epoch slot (unmapped/remapped): immediately recyclable even if old promoted=1. */
            if (!victim_stale) {
                victim_stale = 1;
                victim_hits = 0U;
                victim_sl = sl;
            }
            continue;
        }
        if (!victim_stale && atomic_load_explicit(&sl->promoted, memory_order_acquire) == 0U) {
            uint32_t h = atomic_load_explicit(&sl->win_hits, memory_order_relaxed);
            if (atomic_load_explicit(&sl->is_exe, memory_order_relaxed) != 0U) {
                uint64_t mn = atomic_load_explicit(&sl->far_min, memory_order_relaxed);
                uint64_t mx = atomic_load_explicit(&sl->far_max, memory_order_relaxed);
                if (mx >= mn && (mx - mn) > 64ULL) h = 0U; /* permanently disqualified main-EXE page */
            }
            if (h < victim_hits) {
                victim_hits = h;
                victim_sl = sl;
            }
        }
    }

    if (empty_sl) {
        for (int spin = 0; spin < 16; spin++) {
            uint32_t s = atomic_load_explicit(&empty_sl->seq, memory_order_acquire);
            if (s & 1U) continue;
            if (atomic_compare_exchange_weak_explicit(&empty_sl->seq, &s, s + 1U,
                    memory_order_acq_rel, memory_order_relaxed)) {
                uint64_t cur = atomic_load_explicit(&empty_sl->pg16k, memory_order_relaxed);
                if (cur == 0ULL) {
                    atomic_store_explicit(&empty_sl->promoted, 0U, memory_order_relaxed);
                    atomic_store_explicit(&empty_sl->logged, 0U, memory_order_relaxed);
                    atomic_store_explicit(&empty_sl->win_hits, 0U, memory_order_relaxed);
                    atomic_store_explicit(&empty_sl->is_exe, is_exe, memory_order_relaxed);
                    atomic_store_explicit(&empty_sl->dirty_mask, 0ULL, memory_order_relaxed);
                    atomic_store_explicit(&empty_sl->code_mask, 0ULL, memory_order_relaxed);
                    atomic_store_explicit(&empty_sl->far_min, 0ULL, memory_order_relaxed);
                    atomic_store_explicit(&empty_sl->far_max, 0ULL, memory_order_relaxed);
                    atomic_store_explicit(&empty_sl->vm_gen, cur_vm_gen, memory_order_relaxed);
                    atomic_store_explicit(&empty_sl->pg16k, pg16k, memory_order_release);
                    atomic_store_explicit(&g_fs_ever_used, 1U, memory_order_release);
                    atomic_store_explicit(&empty_sl->seq, s + 2U, memory_order_release);
                    return empty_sl;
                }
                atomic_store_explicit(&empty_sl->seq, s + 2U, memory_order_release);
                if (cur == pg16k) return empty_sl;
                break;
            }
        }
    }

    /* Bucket full: safely recycle stale-epoch or lowest-hit unpromoted slot (never evict a live promoted page). */
    if (victim_sl) {
        for (int spin = 0; spin < 16; spin++) {
            uint32_t s = atomic_load_explicit(&victim_sl->seq, memory_order_acquire);
            if (s & 1U) continue;
            if (atomic_compare_exchange_weak_explicit(&victim_sl->seq, &s, s + 1U,
                    memory_order_acq_rel, memory_order_relaxed)) {
                uint64_t sgen = atomic_load_explicit(&victim_sl->vm_gen, memory_order_relaxed);
                if (sgen != cur_vm_gen ||
                    atomic_load_explicit(&victim_sl->promoted, memory_order_acquire) == 0U) {
                    atomic_store_explicit(&victim_sl->promoted, 0U, memory_order_relaxed);
                    atomic_store_explicit(&victim_sl->logged, 0U, memory_order_relaxed);
                    atomic_store_explicit(&victim_sl->win_hits, 0U, memory_order_relaxed);
                    atomic_store_explicit(&victim_sl->is_exe, is_exe, memory_order_relaxed);
                    atomic_store_explicit(&victim_sl->dirty_mask, 0ULL, memory_order_relaxed);
                    atomic_store_explicit(&victim_sl->code_mask, 0ULL, memory_order_relaxed);
                    atomic_store_explicit(&victim_sl->far_min, 0ULL, memory_order_relaxed);
                    atomic_store_explicit(&victim_sl->far_max, 0ULL, memory_order_relaxed);
                    atomic_store_explicit(&victim_sl->vm_gen, cur_vm_gen, memory_order_relaxed);
                    atomic_store_explicit(&victim_sl->pg16k, pg16k, memory_order_release);
                    atomic_store_explicit(&victim_sl->seq, s + 2U, memory_order_release);
                    return victim_sl;
                }
                atomic_store_explicit(&victim_sl->seq, s + 2U, memory_order_release);
                break;
            }
        }
    }
    return fs_find(pg16k);
}

static void fs_invalidate_range(uint64_t base4k, uint64_t end4k)
{
    if (!g_fs_promote_enabled || end4k <= base4k) return;
    if (!atomic_load_explicit(&g_fs_ever_used, memory_order_acquire)) return;
    uint64_t pg_start = base4k & ~0x3FFFULL;
    uint64_t pg_end   = (end4k + 0x3FFFULL) & ~0x3FFFULL;
    if (pg_end < pg_start) return;
    for (uint64_t pg16k = pg_start; pg16k < pg_end; pg16k += 0x4000ULL) {
        FsSlot *sl = fs_find(pg16k);
        if (!sl) continue;
        int cleared = 0;
        for (int spin = 0; spin < 16; spin++) {
            uint32_t s = atomic_load_explicit(&sl->seq, memory_order_acquire);
            if (s & 1U) continue;
            if (atomic_compare_exchange_weak_explicit(&sl->seq, &s, s + 1U,
                    memory_order_acq_rel, memory_order_relaxed)) {
                if (atomic_load_explicit(&sl->pg16k, memory_order_relaxed) == pg16k) {
                    atomic_store_explicit(&sl->promoted, 0U, memory_order_release);
                    atomic_store_explicit(&sl->logged, 0U, memory_order_relaxed);
                    atomic_store_explicit(&sl->win_hits, 0U, memory_order_relaxed);
                    atomic_store_explicit(&sl->dirty_mask, 0ULL, memory_order_relaxed);
                    atomic_store_explicit(&sl->code_mask, 0ULL, memory_order_relaxed);
                    atomic_store_explicit(&sl->pg16k, 0ULL, memory_order_release);
                }
                atomic_store_explicit(&sl->seq, s + 2U, memory_order_release);
                cleared = 1;
                break;
            }
        }
        if (!cleared) {
            atomic_fetch_add_explicit(&g_bo6_rwx_vm_gen, 1ULL, memory_order_acq_rel);
        }
    }
}

static void fs_record_write_fault(uint64_t far)
{
    if (!g_fs_promote_enabled) return;
    uint64_t cur_vm_gen = atomic_load_explicit(&g_bo6_rwx_vm_gen, memory_order_acquire);
    uint64_t pg16k = far & ~0x3FFFULL;
    uint32_t is_exe = (uint32_t)fs_addr_is_main_exe(pg16k);
    FsSlot *sl = fs_find_or_alloc(pg16k, cur_vm_gen, is_exe);
    if (!sl) return;
    uint64_t wbit = 1ULL << ((far & 0x3FFFULL) >> 8);
    for (int spin = 0; spin < 32; spin++) {
        uint32_t s = atomic_load_explicit(&sl->seq, memory_order_acquire);
        if (s & 1U) continue;
        if (atomic_compare_exchange_weak_explicit(&sl->seq, &s, s + 1U,
                memory_order_acq_rel, memory_order_relaxed)) {
            if (atomic_load_explicit(&sl->pg16k, memory_order_relaxed) == pg16k) {
                uint64_t sgen = atomic_load_explicit(&sl->vm_gen, memory_order_relaxed);
                uint32_t sl_exe = atomic_load_explicit(&sl->is_exe, memory_order_relaxed);
                if (sgen != cur_vm_gen || sl_exe != is_exe) {
                    /* VM epoch changed or main-EXE classification updated: reset slot cleanly. */
                    atomic_store_explicit(&sl->promoted, 0U, memory_order_release);
                    atomic_store_explicit(&sl->logged, 0U, memory_order_relaxed);
                    atomic_store_explicit(&sl->is_exe, is_exe, memory_order_relaxed);
                    atomic_store_explicit(&sl->code_mask, 0ULL, memory_order_relaxed);
                    atomic_store_explicit(&sl->vm_gen, cur_vm_gen, memory_order_relaxed);
                    if (is_exe) {
                        atomic_store_explicit(&sl->dirty_mask, 0ULL, memory_order_relaxed);
                        atomic_store_explicit(&sl->far_min, far, memory_order_relaxed);
                        atomic_store_explicit(&sl->far_max, far, memory_order_relaxed);
                        atomic_store_explicit(&sl->win_hits, 1U, memory_order_relaxed);
                    } else {
                        atomic_store_explicit(&sl->dirty_mask, wbit, memory_order_relaxed);
                        atomic_store_explicit(&sl->far_min, 0ULL, memory_order_relaxed);
                        atomic_store_explicit(&sl->far_max, 0ULL, memory_order_relaxed);
                        atomic_store_explicit(&sl->win_hits, 0U, memory_order_relaxed);
                    }
                } else if (is_exe) {
                    /* Main EXE strict single-cache-line <=64B monotonic [far_min..far_max] mode:
                     * never resets on spread, so Arxan .text decrypt/re-encrypt pages never promote. */
                    uint32_t hits = atomic_load_explicit(&sl->win_hits, memory_order_relaxed);
                    uint64_t mn   = atomic_load_explicit(&sl->far_min, memory_order_relaxed);
                    uint64_t mx   = atomic_load_explicit(&sl->far_max, memory_order_relaxed);
                    uint64_t new_mn = (hits == 0U || far < mn) ? far : mn;
                    uint64_t new_mx = (hits == 0U || far > mx) ? far : mx;
                    atomic_store_explicit(&sl->far_min, new_mn, memory_order_relaxed);
                    atomic_store_explicit(&sl->far_max, new_mx, memory_order_relaxed);
                    atomic_store_explicit(&sl->win_hits, hits + 1U, memory_order_relaxed);
                    if (new_mx - new_mn > 64ULL) {
                        atomic_store_explicit(&sl->promoted, 0U, memory_order_release);
                    }
                } else {
                    uint64_t cm = atomic_load_explicit(&sl->code_mask, memory_order_relaxed);
                    if ((cm & wbit) != 0ULL) {
                        /* TRUE SMC writing into an executed code granule: immediately demote! */
                        atomic_store_explicit(&sl->promoted, 0U, memory_order_release);
                        atomic_store_explicit(&sl->code_mask, cm & ~wbit, memory_order_relaxed);
                        atomic_store_explicit(&sl->dirty_mask, wbit, memory_order_relaxed);
                        atomic_store_explicit(&sl->win_hits, 0U, memory_order_relaxed);
                    } else {
                        uint64_t dm = atomic_load_explicit(&sl->dirty_mask, memory_order_relaxed);
                        if ((dm & wbit) != 0ULL) {
                            /* Repeat write to an already-dirty granule: true hot false-sharing signal. */
                            uint32_t hits = atomic_load_explicit(&sl->win_hits, memory_order_relaxed);
                            atomic_store_explicit(&sl->win_hits, hits + 1U, memory_order_relaxed);
                        } else {
                            uint64_t new_dirty = dm | wbit;
                            if (__builtin_popcountll(new_dirty) > FS_MAX_DIRTY_GRANS) {
                                /* Linear unpack sweeping >8 KB of the 16 KB page: demote & restart. */
                                atomic_store_explicit(&sl->promoted, 0U, memory_order_release);
                                atomic_store_explicit(&sl->dirty_mask, wbit, memory_order_relaxed);
                                atomic_store_explicit(&sl->win_hits, 0U, memory_order_relaxed);
                            } else {
                                atomic_store_explicit(&sl->dirty_mask, new_dirty, memory_order_relaxed);
                            }
                        }
                    }
                }
            }
            atomic_store_explicit(&sl->seq, s + 2U, memory_order_release);
            return;
        }
    }
}

void bo6_perm_query_c(uint64_t addr, PermResult *out)
{
    if (g_bo6_sp_pad_page) {
        uint64_t sb = (uint64_t)(uintptr_t)g_bo6_sp_pad_page;
        if (addr >= sb && addr < sb + 0x1000ULL) {
            out->valid = 1;
            out->prot = 5;
            out->start = sb;
            out->end = sb + 0x1000ULL;
            return;
        }
    }
    bo6_call_orig_perm_query(g_orig_perm_query, addr, 1, out);

    if (!g_fs_promote_enabled) return;

    if (g_shadow_ff25_enabled && addr >= 0x10000ULL && addr < 0x600000000000ULL &&
        out->valid && (out->prot & 4U)) {
        try_redirect_shadow_pe_prejit(addr);
    }

    uint64_t pg16k = addr & ~0x3FFFULL;
    FsSlot *sl = fs_find(pg16k);
    if (!sl) return;
    uint64_t cur_vm_gen = atomic_load_explicit(&g_bo6_rwx_vm_gen, memory_order_acquire);

    if (!out->valid || !(out->prot & 4U)) {
        if (atomic_load_explicit(&sl->promoted, memory_order_acquire) != 0U) {
            for (int spin = 0; spin < 16; spin++) {
                uint32_t s = atomic_load_explicit(&sl->seq, memory_order_acquire);
                if (s & 1U) continue;
                if (atomic_compare_exchange_weak_explicit(&sl->seq, &s, s + 1U,
                        memory_order_acq_rel, memory_order_relaxed)) {
                    if (atomic_load_explicit(&sl->pg16k, memory_order_relaxed) == pg16k &&
                        atomic_load_explicit(&sl->vm_gen, memory_order_relaxed) == cur_vm_gen) {
                        atomic_store_explicit(&sl->promoted, 0U, memory_order_release);
                    }
                    atomic_store_explicit(&sl->seq, s + 2U, memory_order_release);
                    break;
                }
            }
        }
        return;
    }

    uint32_t s1 = atomic_load_explicit(&sl->seq, memory_order_acquire);
    if (s1 & 1U) return;
    uint64_t spg    = atomic_load_explicit(&sl->pg16k, memory_order_relaxed);
    uint64_t sgen   = atomic_load_explicit(&sl->vm_gen, memory_order_relaxed);
    uint32_t hits   = atomic_load_explicit(&sl->win_hits, memory_order_relaxed);
    uint32_t sl_exe = atomic_load_explicit(&sl->is_exe, memory_order_relaxed);
    uint64_t dirty  = atomic_load_explicit(&sl->dirty_mask, memory_order_relaxed);
    uint64_t cm     = atomic_load_explicit(&sl->code_mask, memory_order_relaxed);
    uint64_t mn     = atomic_load_explicit(&sl->far_min, memory_order_relaxed);
    uint64_t mx     = atomic_load_explicit(&sl->far_max, memory_order_relaxed);
    uint32_t prom   = atomic_load_explicit(&sl->promoted, memory_order_relaxed);
    atomic_thread_fence(memory_order_acquire);
    if (atomic_load_explicit(&sl->seq, memory_order_relaxed) != s1 ||
        spg != pg16k || sgen != cur_vm_gen) {
        return;
    }

    uint32_t cur_is_exe = (uint32_t)fs_addr_is_main_exe(pg16k);
    if (cur_is_exe && !sl_exe) {
        /* Main EXE range discovered after slot creation: never allow DLL dirty_mask promotion. */
        if (prom) {
            for (int spin = 0; spin < 16; spin++) {
                uint32_t s = atomic_load_explicit(&sl->seq, memory_order_acquire);
                if (s & 1U) continue;
                if (atomic_compare_exchange_weak_explicit(&sl->seq, &s, s + 1U,
                        memory_order_acq_rel, memory_order_relaxed)) {
                    if (atomic_load_explicit(&sl->pg16k, memory_order_relaxed) == pg16k &&
                        atomic_load_explicit(&sl->vm_gen, memory_order_relaxed) == cur_vm_gen) {
                        atomic_store_explicit(&sl->promoted, 0U, memory_order_release);
                    }
                    atomic_store_explicit(&sl->seq, s + 2U, memory_order_release);
                    break;
                }
            }
        }
        return;
    }

    if (sl_exe) {
        /* Main EXE strict single-cache-line <=64B monotonic [far_min..far_max] + >=128 hits mode. */
        if (hits < FS_EXE_PROMOTE_HITS || mx < mn || (mx - mn) > 64ULL) {
            if (prom) {
                for (int spin = 0; spin < 16; spin++) {
                    uint32_t s = atomic_load_explicit(&sl->seq, memory_order_acquire);
                    if (s & 1U) continue;
                    if (atomic_compare_exchange_weak_explicit(&sl->seq, &s, s + 1U,
                            memory_order_acq_rel, memory_order_relaxed)) {
                        if (atomic_load_explicit(&sl->pg16k, memory_order_relaxed) == pg16k &&
                            atomic_load_explicit(&sl->vm_gen, memory_order_relaxed) == cur_vm_gen) {
                            atomic_store_explicit(&sl->promoted, 0U, memory_order_release);
                        }
                        atomic_store_explicit(&sl->seq, s + 2U, memory_order_release);
                        break;
                    }
                }
            }
            return;
        }
        if (addr + 128ULL <= mn || addr >= mx + 64ULL) {
            if (!prom) {
                int ok = 0;
                for (int spin = 0; spin < 16; spin++) {
                    uint32_t s = atomic_load_explicit(&sl->seq, memory_order_acquire);
                    if (s & 1U) continue;
                    if (atomic_compare_exchange_weak_explicit(&sl->seq, &s, s + 1U,
                            memory_order_acq_rel, memory_order_relaxed)) {
                        uint64_t r_pg   = atomic_load_explicit(&sl->pg16k, memory_order_relaxed);
                        uint64_t r_gen  = atomic_load_explicit(&sl->vm_gen, memory_order_relaxed);
                        uint32_t r_exe  = atomic_load_explicit(&sl->is_exe, memory_order_relaxed);
                        uint32_t r_hits = atomic_load_explicit(&sl->win_hits, memory_order_relaxed);
                        uint64_t r_mn   = atomic_load_explicit(&sl->far_min, memory_order_relaxed);
                        uint64_t r_mx   = atomic_load_explicit(&sl->far_max, memory_order_relaxed);
                        if (r_pg == pg16k && r_gen == cur_vm_gen && r_exe != 0U &&
                            r_hits >= FS_EXE_PROMOTE_HITS && r_mx >= r_mn && (r_mx - r_mn) <= 64ULL &&
                            (addr + 128ULL <= r_mn || addr >= r_mx + 64ULL)) {
                            atomic_store_explicit(&sl->promoted, 1U, memory_order_release);
                            mn = r_mn;
                            mx = r_mx;
                            hits = r_hits;
                            ok = 1;
                        }
                        atomic_store_explicit(&sl->seq, s + 2U, memory_order_release);
                        break;
                    }
                }
                if (!ok) return;
            }
            if (atomic_exchange_explicit(&sl->logged, 1U, memory_order_acq_rel) == 0U) {
                char buf[220];
                int l = snprintf(buf, sizeof(buf),
                    "[bo6-ca] promoted false-sharing 16KB page 0x%llx (pc=0x%llx, data=[0x%llx..0x%llx], hits=%u)\n",
                    (unsigned long long)pg16k, (unsigned long long)addr,
                    (unsigned long long)mn, (unsigned long long)mx, hits);
                if (l > 0 && (size_t)l < sizeof(buf)) (void)write(STDERR_FILENO, buf, (size_t)l);
            }
            if (out->prot & 2U) out->prot &= ~2U;
        }
        return;
    }

    /* DLL mode: full 64-bit per-256B dirty_mask + code_mask promotion (e.g. Themida .themida). */
    if (hits < FS_PROMOTE_HITS || dirty == 0ULL ||
        __builtin_popcountll(dirty) > FS_MAX_DIRTY_GRANS) {
        return;
    }

    /* 64-bit per-256B granule check (include adjacent granule if near 256B boundary >= 0xC0). */
    uint32_t cb = (uint32_t)((addr & 0x3FFFULL) >> 8);
    uint64_t cmask = (1ULL << cb) |
                     ((cb < 63U && (addr & 0xFFULL) >= 0xC0ULL) ? (1ULL << (cb + 1U)) : 0ULL);

    /* If this address overlaps a dirty data granule, keep PROT_WRITE intact (and preserve
     * sl->promoted so data-address queries on a promoted page never trigger mprotect thrashing). */
    if ((dirty & cmask) != 0ULL) {
        return;
    }

    /* Fast path: granule already recorded in code_mask and slot already promoted -> lock-free! */
    if (!prom || (cm & cmask) != cmask) {
        int ok = 0;
        for (int spin = 0; spin < 16; spin++) {
            uint32_t s = atomic_load_explicit(&sl->seq, memory_order_acquire);
            if (s & 1U) continue;
            if (atomic_compare_exchange_weak_explicit(&sl->seq, &s, s + 1U,
                    memory_order_acq_rel, memory_order_relaxed)) {
                uint64_t r_pg    = atomic_load_explicit(&sl->pg16k, memory_order_relaxed);
                uint64_t r_gen   = atomic_load_explicit(&sl->vm_gen, memory_order_relaxed);
                uint32_t r_exe   = atomic_load_explicit(&sl->is_exe, memory_order_relaxed);
                uint32_t r_hits  = atomic_load_explicit(&sl->win_hits, memory_order_relaxed);
                uint64_t r_dirty = atomic_load_explicit(&sl->dirty_mask, memory_order_relaxed);
                uint64_t r_cm    = atomic_load_explicit(&sl->code_mask, memory_order_relaxed);
                if (r_pg == pg16k && r_gen == cur_vm_gen && r_exe == 0U &&
                    r_hits >= FS_PROMOTE_HITS && r_dirty != 0ULL &&
                    __builtin_popcountll(r_dirty) <= FS_MAX_DIRTY_GRANS &&
                    (r_dirty & cmask) == 0ULL) {
                    atomic_store_explicit(&sl->code_mask, r_cm | cmask, memory_order_relaxed);
                    atomic_store_explicit(&sl->promoted, 1U, memory_order_release);
                    dirty = r_dirty;
                    hits = r_hits;
                    ok = 1;
                }
                atomic_store_explicit(&sl->seq, s + 2U, memory_order_release);
                break;
            }
        }
        if (!ok) return;
    }

    if (atomic_exchange_explicit(&sl->logged, 1U, memory_order_acq_rel) == 0U) {
        char buf[220];
        int grans = __builtin_popcountll(dirty);
        int l = snprintf(buf, sizeof(buf),
            "[bo6-ca] promoted false-sharing 16KB page 0x%llx (pc=0x%llx, dirty=0x%llx, grans=%d, hits=%u)\n",
            (unsigned long long)pg16k, (unsigned long long)addr,
            (unsigned long long)dirty, grans, hits);
        if (l > 0 && (size_t)l < sizeof(buf)) (void)write(STDERR_FILENO, buf, (size_t)l);
    }
    if (out->prot & 2U) out->prot &= ~2U;
}

/* Lock-free verified-RW page cache generation for align_page_is_safe() and
 * VM lifecycle epoch for bo6_nt_protect_vm_c() (shared with bo6-crossarch-tramp.S). */
#define ALIGN_RW_CACHE_SLOTS  256U
#define ALIGN_RW_CACHE_TTL_NS 500000000ULL /* 500 ms */
typedef struct {
    atomic_ullong page_flag;   /* 4KB page | 1ULL when verified RW & !X, 0 = invalid */
    atomic_ullong gen;
    atomic_ullong expires_ns;
} AlignRwCacheEntry;
static AlignRwCacheEntry g_align_rw_cache[ALIGN_RW_CACHE_SLOTS];
__attribute__((visibility("hidden"))) atomic_ullong g_bo6_align_rw_cache_gen = 1ULL;
__attribute__((visibility("hidden"))) atomic_ullong g_bo6_rwx_vm_gen = 1ULL;

__attribute__((visibility("hidden"))) void *g_bo6_orig_nt_alloc_vm    = NULL;
__attribute__((visibility("hidden"))) void *g_bo6_orig_nt_alloc_vm_ex = NULL;
__attribute__((visibility("hidden"))) void *g_bo6_orig_nt_free_vm     = NULL;
__attribute__((visibility("hidden"))) void *g_bo6_orig_nt_unmap_view  = NULL;
__attribute__((visibility("hidden"))) void *g_bo6_orig_nt_unmap_ex    = NULL;
__attribute__((visibility("hidden"))) void *g_bo6_orig_nt_map_view    = NULL;
__attribute__((visibility("hidden"))) void *g_bo6_orig_nt_map_view_ex = NULL;

__attribute__((visibility("hidden"))) extern void bo6_vm_wrap_alloc(void);
__attribute__((visibility("hidden"))) extern void bo6_vm_wrap_protect(void);
__attribute__((visibility("hidden"))) extern void bo6_vm_wrap_alloc_ex(void);
__attribute__((visibility("hidden"))) extern void bo6_vm_wrap_free(void);
__attribute__((visibility("hidden"))) extern void bo6_vm_wrap_unmap(void);
__attribute__((visibility("hidden"))) extern void bo6_vm_wrap_unmap_ex(void);
__attribute__((visibility("hidden"))) extern void bo6_vm_wrap_map(void);
__attribute__((visibility("hidden"))) extern void bo6_vm_wrap_map_ex(void);

static void rwx_invalidate_range_ex(uint64_t base4k, uint64_t end4k, uint64_t span4k, int count_as_own);

void bo6_perm_mprotect_c(uint64_t addr, uint64_t len, int prot)
{
    atomic_fetch_add_explicit(&g_bo6_align_rw_cache_gen, 1ULL, memory_order_acq_rel);
    if (len && addr < 0x7ffffffff000ULL && len <= 0x7ffffffff000ULL - addr) {
        uint64_t b4k = addr & ~0xFFFULL;
        uint64_t e4k = (addr + len + 0xFFFULL) & ~0xFFFULL;
        rwx_invalidate_range_ex(b4k, e4k, e4k - b4k, 0);
    } else {
        atomic_fetch_add_explicit(&g_bo6_rwx_vm_gen, 1ULL, memory_order_acq_rel);
    }
    if (g_fs_promote_enabled && len && len <= 0x4000ULL - (addr & 0x3fffULL) &&
        (prot == 5 || prot == 1)) {
        uint64_t pg16k = addr & ~0x3FFFULL;
        FsSlot *sl = fs_find(pg16k);
        if (sl) {
            uint32_t s1 = atomic_load_explicit(&sl->seq, memory_order_acquire);
            if (!(s1 & 1U)) {
                uint64_t spg  = atomic_load_explicit(&sl->pg16k, memory_order_relaxed);
                uint64_t sgen = atomic_load_explicit(&sl->vm_gen, memory_order_relaxed);
                uint32_t prom = atomic_load_explicit(&sl->promoted, memory_order_relaxed);
                atomic_thread_fence(memory_order_acquire);
                uint64_t cur_vm_gen = atomic_load_explicit(&g_bo6_rwx_vm_gen, memory_order_acquire);
                if (atomic_load_explicit(&sl->seq, memory_order_relaxed) == s1 &&
                    spg == pg16k && sgen == cur_vm_gen && prom != 0U) {
                    return;
                }
            }
        }
    }
    g_orig_perm_mprotect(addr, len, prot);
}

/* --- Tier A.6: ntdll.dll ARM64EC Nt{Get,Set}ContextThread & RtlUnwindEx guards --- */
static uint64_t g_ntdll_pe_base = 0;
static uint32_t g_ntdll_pe_size = 0;

static uint64_t find_ntdll_base(void)
{
    mach_vm_address_t addr = 0x600000000000ULL;
    while (addr < 0x700000000000ULL) {
        mach_vm_size_t sz = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t obj = MACH_PORT_NULL;
        if (mach_vm_region(mach_task_self(), &addr, &sz, VM_REGION_BASIC_INFO_64,
                           (vm_region_info_t)&info, &cnt, &obj) != KERN_SUCCESS) break;
        if ((info.protection & VM_PROT_READ) && sz >= 0x1000 && (addr & 0xFFFFULL) == 0) {
            uint8_t mz[2];
            if (safe_read(addr, mz, 2) && mz[0] == 'M' && mz[1] == 'Z') {
                char nm[64];
                uint32_t img_sz = 0;
                if (read_pe_export_name_and_size(addr, nm, sizeof(nm), &img_sz) &&
                    strcasecmp(nm, "ntdll.dll") == 0) {
                    g_ntdll_pe_base = (uint64_t)addr;
                    g_ntdll_pe_size = img_sz;
                    return (uint64_t)addr;
                }
            }
        }
        if (sz == 0) break;
        addr += sz;
    }
    return 0;
}

static uint64_t resolve_arm64ec_target(uint64_t base, uint32_t exp_rva,
                                       uint32_t redir_rva, uint32_t redir_cnt)
{
    if (redir_rva && redir_cnt > 0 && redir_cnt <= 16384) {
        uint32_t lo = 0, hi = redir_cnt;
        while (lo < hi) {
            uint32_t mid = lo + (hi - lo) / 2;
            uint32_t pair[2] = {0, 0};
            if (!safe_read(base + redir_rva + (uint64_t)mid * 8ULL, pair, 8)) break;
            if (pair[0] == exp_rva) {
                return base + pair[1];
            } else if (pair[0] < exp_rva) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
    }
    uint64_t va = base + exp_rva;
    uint8_t b[16];
    if (!safe_read(va, b, sizeof(b))) return 0;
    if ((b[0] == 0x48 || b[0] == 0x47) && b[1] == 0x8B && b[2] == 0xC4 && b[9] == 0xE9) {
        int32_t rel = 0;
        memcpy(&rel, b + 10, 4);
        va = va + 14ULL + (int64_t)rel;
        if (!safe_read(va, b, sizeof(b))) return 0;
    }
    uint32_t insn0 = 0;
    memcpy(&insn0, b, 4);
    if ((insn0 & 0xFC000000U) == 0x14000000U) {
        int32_t imm26 = ((int32_t)(insn0 << 6)) >> 6;
        va = va + (int64_t)imm26 * 4LL;
        if (!safe_read(va, b, sizeof(b))) return 0;
        memcpy(&insn0, b, 4);
    }
    if ((insn0 & 0xFC000000U) == 0x14000000U) {
        int32_t imm26 = ((int32_t)(insn0 << 6)) >> 6;
        va = va + (int64_t)imm26 * 4LL;
    }
    /* Unwrap Wine 12 ARM64EC $hybpatch_thunk -> $hp_target (e.g. #NtProtectVirtualMemory$hp_target):
     *   +0x00: f81f0ffe  str  x30, [sp, #-16]!
     *   ...
     *   +0x1c: x0xxxxc9  adrp x9, page
     *   +0x20: 91xxxx29  add  x9, x9, #off12
     *   +0x24: d63f0100  blr  x8 */
    uint32_t hp[10];
    if (safe_read(va, hp, sizeof(hp)) &&
        hp[0] == 0xf81f0ffeU &&
        (hp[7] & 0x9F00001FU) == 0x90000009U &&
        (hp[8] & 0xFFC003FFU) == 0x91000129U &&
        hp[9] == 0xd63f0100U) {
        int64_t immlo = (int64_t)((hp[7] >> 29) & 3U);
        int64_t immhi = (int64_t)((hp[7] >> 5) & 0x7FFFFU);
        int64_t imm = (immhi << 2) | immlo;
        if (imm & (1LL << 20)) imm -= (1LL << 21);
        uint64_t page = ((va + 0x1cULL) & ~0xFFFULL) + (uint64_t)(imm << 12);
        uint64_t off12 = (uint64_t)((hp[8] >> 10) & 0xFFFU);
        va = page + off12;
    }
    return va;
}

/* --- Tier B.4: Lock-free ~8 ns ARM64EC NtProtectVirtualMemory 4 KB RWX storm elision ---
 * Elides redundant single-4KB PAGE_EXECUTE_READWRITE (0x40) transitions BEFORE
 * signal_arm64ec.c calls libcrossarchitecture.dll!NotifyMemoryProtect (which otherwise
 * acquires CrossArch's global revoke spinlock and calls invalidate_region, wiping all
 * translated ARM64 JIT blocks 26,625 times/sec) and syscall_NtProtectVirtualMemory.
 * True self-modifying byte writes remain 100% protected by CrossArch's hardware W^X
 * page write-trap (_permission_tracker_mprotect + determine_action action=3). */
#define RWX_CACHE_SLOTS          65536U /* 256 MB direct-mapped 4 KB coverage (1 MB static BSS) */
#define RWX_INVAL_LOOP_MAX_PAGES 4096U  /* <=16 MB per-page clear; >16 MB O(1) vm_gen bump */
#define WIN_PAGE_READWRITE         0x04U
#define WIN_PAGE_EXECUTE_READ      0x20U
#define WIN_PAGE_EXECUTE_READWRITE 0x40U
/* Low 3 bits of each 4 KB-aligned entry tag the verified protection:
 *   1 = PAGE_READWRITE (ca_prot=3), 2 = PAGE_EXECUTE_READ (ca_prot=5),
 *   3 = PAGE_EXECUTE_READWRITE (ca_prot=7). */
static atomic_ullong g_rwx_pages[RWX_CACHE_SLOTS];
static atomic_ullong g_rwx_page_gen[RWX_CACHE_SLOTS];
/* Monotonic invalidation counter bumped on every rwx_invalidate_range_ex() call
 * (including <=16 MB per-page clears that intentionally preserve g_bo6_rwx_vm_gen).
 * Prevents a returning bo6_nt_protect_vm_c() call from publishing stale tags after
 * a concurrent NtProtectVirtualMemory or permission_tracker_mprotect on another thread. */
static atomic_ullong g_rwx_mut_gen = 1ULL;
static __thread int g_tls_in_rwx_orig_call = 0;
static __thread uint64_t g_tls_rwx_own_mut_inc = 0ULL;
static atomic_ullong g_rwx_last_log_ns = 0;
static atomic_ullong g_rwx_prev_logged = 0;

static void rwx_invalidate_range_ex(uint64_t base4k, uint64_t end4k, uint64_t span4k, int count_as_own)
{
    atomic_fetch_add_explicit(&g_rwx_mut_gen, 1ULL, memory_order_acq_rel);
    if (count_as_own && g_tls_in_rwx_orig_call) {
        g_tls_rwx_own_mut_inc++;
    }
    if (span4k >= 0x1000ULL && span4k <= (uint64_t)RWX_INVAL_LOOP_MAX_PAGES * 0x1000ULL) {
        if (!g_rwx_elide_enabled) return;
        for (uint64_t pg = base4k; pg < end4k; pg += 0x1000ULL) {
            uint32_t sl = (uint32_t)((pg >> 12) & (RWX_CACHE_SLOTS - 1U));
            uint64_t cur = atomic_load_explicit(&g_rwx_pages[sl], memory_order_acquire);
            if ((cur & ~0xFFFULL) == pg) {
                (void)atomic_compare_exchange_strong_explicit(
                    &g_rwx_pages[sl], &cur, 0ULL,
                    memory_order_acq_rel, memory_order_relaxed);
            }
        }
    } else {
        atomic_fetch_add_explicit(&g_bo6_rwx_vm_gen, 1ULL, memory_order_acq_rel);
    }
}

typedef uint32_t (*nt_protect_vm_unix_fn)(void *, void **, size_t *, uint32_t, uint32_t *);
typedef uint32_t (*nt_alloc_vm_unix_fn)(void *, void **, uintptr_t, size_t *, uint32_t, uint32_t);
typedef uint32_t (*nt_free_vm_unix_fn)(void *, void **, size_t *, uint32_t);
static nt_protect_vm_unix_fn g_orig_nt_protect_vm_unix = NULL;
static int g_ntdll_vm_lifecycle_patched = 0;

/* --- Tier A.6b: Missing Wine IPHLPAPI.DLL connectivity-hint import shims ---
 * Wine 11.23's iphlpapi.dll does not export Windows 10 2004+ netioapi functions
 * GetNetworkConnectivityHint and NotifyNetworkConnectivityHintChange, which newer
 * BO6 TU22 / T10-Mod builds (cod.exe) statically import. Wine's ntdll!fixup_imports
 * allocates a 36-byte x86-64 thunk per missing import inside a Wine-owned 64 KB RWX
 * stub page (allocate_stub.stubs) and writes that thunk into the caller's IAT.
 * Here we track candidate RWX stub pages and rewrite ONLY verified 36-byte Wine
 * missing-import thunks for IPHLPAPI.DLL!{GetNetworkConnectivityHint,
 * NotifyNetworkConnectivityHintChange} to jump into a pure W^X x86-64 helper page.
 * Zero guest-executable writes, zero hardcoded RVAs, opt-out SIL_IPHLPAPI_STUB_FIX=0. */
#define BO6_WINE_STUB_SIZE      36U
#define BO6_WINE_STUB_MAX_PAGES 16U

typedef struct {
    uint64_t base;
    uint64_t size;
    uint32_t next_idx;
    uint32_t empty_scans;
    int      confirmed;
    int      active;
} Bo6WineStubPage;

static int              g_iphlpapi_stub_fix_enabled = 1;
static os_unfair_lock   g_wine_stub_lock = OS_UNFAIR_LOCK_INIT;
static Bo6WineStubPage  g_wine_stub_pages[BO6_WINE_STUB_MAX_PAGES];
static _Atomic uint32_t g_wine_stub_active_cnt = 0;
static uint64_t         g_iphlpapi_shim_page = 0;
static uint64_t         g_iphlpapi_get_hint_va = 0;
static uint64_t         g_iphlpapi_notify_va = 0;

/* Windows x64 ABI:
 * NETIO_STATUS GetNetworkConnectivityHint(NL_NETWORK_CONNECTIVITY_HINT *hint)
 *   ConnectivityLevel    = 3 (NetworkConnectivityLevelHintInternetAccess)
 *   ConnectivityCost     = 1 (NetworkConnectivityCostHintUnrestricted)
 *   Approaching/Over/Roaming = 0,0,0 (leaves byte +11 padding untouched) */
static const uint8_t k_x64_get_net_hint[] = {
    0x48, 0x85, 0xC9,                         /* test rcx, rcx                  */
    0x75, 0x06,                               /* jnz  +6                        */
    0xB8, 0x57, 0x00, 0x00, 0x00,             /* mov  eax, 87 (INVALID_PARAM)   */
    0xC3,                                     /* ret                            */
    0xC7, 0x01, 0x03, 0x00, 0x00, 0x00,       /* mov  dword ptr [rcx], 3        */
    0xC7, 0x41, 0x04, 0x01, 0x00, 0x00, 0x00, /* mov  dword ptr [rcx+4], 1      */
    0x66, 0xC7, 0x41, 0x08, 0x00, 0x00,       /* mov  word  ptr [rcx+8], 0      */
    0xC6, 0x41, 0x0A, 0x00,                   /* mov  byte  ptr [rcx+10], 0     */
    0x31, 0xC0,                               /* xor  eax, eax (NO_ERROR)       */
    0xC3                                      /* ret                            */
};

/* Windows x64 ABI:
 * NETIO_STATUS NotifyNetworkConnectivityHintChange(
 *     Callback [rcx], CallerContext [rdx], InitialNotification [r8b],
 *     PHANDLE NotificationHandle [r9])
 * Sets *NotificationHandle = (HANDLE)1 (Wine CancelMibChangeNotify2 ignores
 * handle and returns NO_ERROR). If InitialNotification != 0, synchronously
 * calls Callback(CallerContext, hint) passing 12-byte NL_NETWORK_CONNECTIVITY_HINT
 * by hidden pointer in rdx per Microsoft x64 ABI with 32-byte shadow space. */
static const uint8_t k_x64_notify_net_hint_change[] = {
    0x48, 0x85, 0xC9,                               /* 00: test rcx, rcx               */
    0x74, 0x41,                                     /* 03: jz   0x46 (.invalid)        */
    0x4D, 0x85, 0xC9,                               /* 05: test r9, r9                 */
    0x74, 0x3C,                                     /* 08: jz   0x46 (.invalid)        */
    0x49, 0xC7, 0x01, 0x01, 0x00, 0x00, 0x00,       /* 0A: mov  qword ptr [r9], 1      */
    0x45, 0x84, 0xC0,                               /* 11: test r8b, r8b               */
    0x74, 0x2D,                                     /* 14: jz   0x43 (.ok)             */
    0x48, 0x83, 0xEC, 0x38,                         /* 16: sub  rsp, 0x38              */
    0x48, 0x89, 0xC8,                               /* 1A: mov  rax, rcx               */
    0x48, 0x89, 0xD1,                               /* 1D: mov  rcx, rdx               */
    0x48, 0x8D, 0x54, 0x24, 0x20,                   /* 20: lea  rdx, [rsp+0x20]        */
    0xC7, 0x44, 0x24, 0x20, 0x03, 0x00, 0x00, 0x00, /* 25: mov  dword [rsp+0x20], 3    */
    0xC7, 0x44, 0x24, 0x24, 0x01, 0x00, 0x00, 0x00, /* 2D: mov  dword [rsp+0x24], 1    */
    0xC7, 0x44, 0x24, 0x28, 0x00, 0x00, 0x00, 0x00, /* 35: mov  dword [rsp+0x28], 0    */
    0xFF, 0xD0,                                     /* 3D: call rax                    */
    0x48, 0x83, 0xC4, 0x38,                         /* 3F: add  rsp, 0x38              */
    0x31, 0xC0,                                     /* 43: xor  eax, eax (NO_ERROR)    */
    0xC3,                                           /* 45: ret                         */
    0xB8, 0x57, 0x00, 0x00, 0x00,                   /* 46: mov  eax, 87 (INVALID_PARAM)*/
    0xC3                                            /* 4B: ret                         */
};

static int safe_read_cstr(uint64_t addr, char *dst, size_t max_len)
{
    if (!dst || max_len < 2 || addr < 0x10000ULL) return 0;
    size_t pos = 0;
    while (pos + 1 < max_len) {
        uint64_t cur = addr + (uint64_t)pos;
        size_t rem_page = (size_t)(0x1000ULL - (cur & 0xFFFULL));
        size_t want = max_len - 1 - pos;
        if (want > rem_page) want = rem_page;
        if (want > 32) want = 32;
        if (!safe_read(cur, dst + pos, want)) {
            if (pos == 0) return 0;
            break;
        }
        for (size_t i = 0; i < want; i++) {
            if (dst[pos + i] == '\0') return 1;
        }
        pos += want;
    }
    dst[pos] = '\0';
    return pos > 0;
}

static int bo6_ensure_iphlpapi_shim_page_locked(void)
{
    if (g_iphlpapi_shim_page != 0) return 1;
    void *pg = NULL;
    int via_wine = 0;
    if (g_bo6_orig_nt_alloc_vm && g_orig_nt_protect_vm_unix) {
        nt_alloc_vm_unix_fn orig_alloc = (nt_alloc_vm_unix_fn)g_bo6_orig_nt_alloc_vm;
        size_t sz = 0x4000;
        uint32_t st = orig_alloc((void *)(intptr_t)-1, &pg, 0, &sz,
                                 0x3000U /* MEM_COMMIT|MEM_RESERVE */,
                                 WIN_PAGE_READWRITE);
        if (st == 0U && pg != NULL && sz >= 0x4000) {
            via_wine = 1;
        } else {
            pg = NULL;
        }
    }
    if (!pg) {
        void *m = mmap(NULL, 0x4000, PROT_READ | PROT_WRITE,
                       MAP_PRIVATE | MAP_ANON, -1, 0);
        if (m == MAP_FAILED) return 0;
        pg = m;
    }

    uint8_t *b = (uint8_t *)pg;
    memset(b, 0xCC, 0x4000);
    memcpy(b + 0x00, k_x64_get_net_hint, sizeof(k_x64_get_net_hint));
    memcpy(b + 0x40, k_x64_notify_net_hint_change, sizeof(k_x64_notify_net_hint_change));

    if (via_wine) {
        void *p = pg;
        size_t sz = 0x4000;
        uint32_t old_prot = 0;
        if (g_orig_nt_protect_vm_unix((void *)(intptr_t)-1, &p, &sz,
                                      WIN_PAGE_EXECUTE_READ, &old_prot) != 0U) {
            return 0;
        }
    } else {
        if (mprotect(pg, 0x4000, PROT_READ | PROT_EXEC) != 0) {
            munmap(pg, 0x4000);
            return 0;
        }
    }
    sys_icache_invalidate(pg, 0x4000);
    if (g_perm_tracker_add) {
        g_perm_tracker_add((uint64_t)(uintptr_t)pg, 0x4000ULL, WIN_PAGE_EXECUTE_READ);
    }
    g_iphlpapi_shim_page   = (uint64_t)(uintptr_t)pg;
    g_iphlpapi_get_hint_va = g_iphlpapi_shim_page + 0x00ULL;
    g_iphlpapi_notify_va   = g_iphlpapi_shim_page + 0x40ULL;
    return 1;
}

__attribute__((visibility("hidden")))
void bo6_on_rwx_alloc_c(void **base_ptr, size_t *size_ptr, uint32_t alloc_type)
{
    if (!g_iphlpapi_stub_fix_enabled) return;
    if (!(alloc_type & 0x1000U)) return; /* MEM_COMMIT */
    if (!base_ptr || !size_ptr) return;

    uint64_t base = 0ULL, sz = 0ULL;
    if (!safe_read((uint64_t)(uintptr_t)base_ptr, &base, sizeof(base)) ||
        !safe_read((uint64_t)(uintptr_t)size_ptr, &sz, sizeof(sz))) {
        return;
    }
    if (base < 0x10000ULL || base >= 0x7ffffffff000ULL || (base & 0xFFFULL) != 0ULL) return;
    if (sz < 0x1000ULL || sz > 0x40000ULL) return;

    os_unfair_lock_lock(&g_wine_stub_lock);
    int free_idx = -1;
    int evict_idx = -1;
    for (uint32_t i = 0; i < BO6_WINE_STUB_MAX_PAGES; i++) {
        if (g_wine_stub_pages[i].active && g_wine_stub_pages[i].base == base) {
            g_wine_stub_pages[i].size = sz;
            g_wine_stub_pages[i].next_idx = 0;
            g_wine_stub_pages[i].empty_scans = 0;
            g_wine_stub_pages[i].confirmed = 0;
            os_unfair_lock_unlock(&g_wine_stub_lock);
            return;
        }
        if (!g_wine_stub_pages[i].active && free_idx < 0) {
            free_idx = (int)i;
        } else if (g_wine_stub_pages[i].active && !g_wine_stub_pages[i].confirmed && evict_idx < 0) {
            evict_idx = (int)i;
        }
    }
    int slot = (free_idx >= 0) ? free_idx : evict_idx;
    if (slot >= 0) {
        int was_active = g_wine_stub_pages[slot].active;
        g_wine_stub_pages[slot].base = base;
        g_wine_stub_pages[slot].size = sz;
        g_wine_stub_pages[slot].next_idx = 0;
        g_wine_stub_pages[slot].empty_scans = 0;
        g_wine_stub_pages[slot].confirmed = 0;
        g_wine_stub_pages[slot].active = 1;
        if (!was_active) {
            atomic_fetch_add_explicit(&g_wine_stub_active_cnt, 1U, memory_order_release);
        }
    }
    os_unfair_lock_unlock(&g_wine_stub_lock);
}

static void bo6_scan_wine_stub_pages(void)
{
    static __thread int t_scanning = 0;
    if (t_scanning || !g_iphlpapi_stub_fix_enabled) return;
    if (atomic_load_explicit(&g_wine_stub_active_cnt, memory_order_acquire) == 0U) return;

    t_scanning = 1;
    if (g_ntdll_pe_base == 0ULL) {
        (void)find_ntdll_base();
    }
    uint64_t ntdll_base = g_ntdll_pe_base;
    uint64_t ntdll_end  = ntdll_base + (uint64_t)g_ntdll_pe_size;

    os_unfair_lock_lock(&g_wine_stub_lock);
    for (uint32_t i = 0; i < BO6_WINE_STUB_MAX_PAGES; i++) {
        Bo6WineStubPage *ent = &g_wine_stub_pages[i];
        if (!ent->active) continue;

        while (((uint64_t)ent->next_idx + 1ULL) * (uint64_t)BO6_WINE_STUB_SIZE <= ent->size) {
            uint64_t slot_va = ent->base + (uint64_t)ent->next_idx * (uint64_t)BO6_WINE_STUB_SIZE;
            uint8_t slot[BO6_WINE_STUB_SIZE];
            if (!safe_read(slot_va, slot, sizeof(slot))) {
                ent->active = 0;
                atomic_fetch_sub_explicit(&g_wine_stub_active_cnt, 1U, memory_order_acq_rel);
                break;
            }
            if (slot[0] == 0x00U) {
                if (!ent->confirmed) {
                    ent->empty_scans++;
                    if (ent->empty_scans >= 64U) {
                        ent->active = 0;
                        atomic_fetch_sub_explicit(&g_wine_stub_active_cnt, 1U, memory_order_acq_rel);
                    }
                }
                break;
            }

            /* Exact Wine ntdll!allocate_stub 36-byte x86-64 thunk signature:
             *   +0x00: 48 B9 <dll_ptr>
             *   +0x0A: 48 BA <func_ptr>
             *   +0x14: 4C 8B 04 24
             *   +0x18: 48 B8 <ntdll!#stub_entry_point>
             *   +0x22: FF E0 */
            int is_wine_stub =
                slot[0] == 0x48U && slot[1] == 0xB9U &&
                slot[10] == 0x48U && slot[11] == 0xBAU &&
                slot[20] == 0x4CU && slot[21] == 0x8BU && slot[22] == 0x04U && slot[23] == 0x24U &&
                slot[24] == 0x48U && slot[25] == 0xB8U &&
                slot[34] == 0xFFU && slot[35] == 0xE0U;

            uint64_t entry_va = 0ULL;
            if (is_wine_stub) {
                memcpy(&entry_va, slot + 26, sizeof(entry_va));
                if (ntdll_base == 0ULL || ntdll_end <= ntdll_base ||
                    entry_va < ntdll_base || entry_va >= ntdll_end) {
                    is_wine_stub = 0;
                }
            }

            if (!is_wine_stub) {
                if (!ent->confirmed) {
                    ent->active = 0;
                    atomic_fetch_sub_explicit(&g_wine_stub_active_cnt, 1U, memory_order_acq_rel);
                }
                break;
            }

            ent->confirmed = 1;
            ent->next_idx++;

            uint64_t dll_ptr = 0ULL, func_ptr = 0ULL;
            memcpy(&dll_ptr, slot + 2, sizeof(dll_ptr));
            memcpy(&func_ptr, slot + 12, sizeof(func_ptr));
            if (dll_ptr < 0x10000ULL || func_ptr < 0x10000ULL) continue;

            char dll_name[64], func_name[96];
            if (!safe_read_cstr(dll_ptr, dll_name, sizeof(dll_name)) ||
                !safe_read_cstr(func_ptr, func_name, sizeof(func_name))) {
                continue;
            }

            if (strcasecmp(dll_name, "iphlpapi.dll") != 0 &&
                strcasecmp(dll_name, "iphlpapi") != 0) {
                continue;
            }

            int want_kind = 0;
            if (strcmp(func_name, "GetNetworkConnectivityHint") == 0) {
                want_kind = 1;
            } else if (strcmp(func_name, "NotifyNetworkConnectivityHintChange") == 0) {
                want_kind = 2;
            }
            if (!want_kind) continue;

            if (!bo6_ensure_iphlpapi_shim_page_locked()) continue;
            uint64_t target_va = (want_kind == 1) ? g_iphlpapi_get_hint_va : g_iphlpapi_notify_va;

            uint8_t detour[BO6_WINE_STUB_SIZE];
            memset(detour, 0xCC, sizeof(detour));
            detour[0] = 0x48U;
            detour[1] = 0xB8U;
            memcpy(detour + 2, &target_va, sizeof(target_va));
            detour[10] = 0xFFU;
            detour[11] = 0xE0U;

            if (safe_write(slot_va, detour, sizeof(detour))) {
                sys_icache_invalidate((void *)(uintptr_t)slot_va, sizeof(detour));
                if (g_orig_invalidate_region) {
                    uint64_t inv_pg  = slot_va & ~0xFFFULL;
                    uint64_t inv_end = (slot_va + sizeof(detour) + 0xFFFULL) & ~0xFFFULL;
                    g_orig_invalidate_region(pthread_mach_thread_np(pthread_self()),
                                             inv_pg, inv_end - inv_pg);
                }
                fprintf(stderr,
                        "[bo6-ca] shimmed missing Wine import %s!%s (stub=0x%llx -> 0x%llx)\n",
                        dll_name, func_name,
                        (unsigned long long)slot_va, (unsigned long long)target_va);
                fflush(stderr);
            }
        }
    }
    os_unfair_lock_unlock(&g_wine_stub_lock);
    t_scanning = 0;
}

static void vm_inval_range_and_fs(uint64_t raw_addr, uint64_t raw_size)
{
    if (raw_size > 0ULL && raw_addr >= 0x10000ULL && raw_addr < 0x7ffffffff000ULL &&
        raw_size <= 0x7ffffffff000ULL - raw_addr) {
        uint64_t b4k = raw_addr & ~0xFFFULL;
        uint64_t e4k = (raw_addr + raw_size + 0xFFFULL) & ~0xFFFULL;
        uint64_t span = e4k - b4k;
        if (span >= 0x1000ULL && span <= (uint64_t)RWX_INVAL_LOOP_MAX_PAGES * 0x1000ULL) {
            rwx_invalidate_range_ex(b4k, e4k, span, 0);
            fs_invalidate_range(b4k, e4k);
            return;
        }
    }
    atomic_fetch_add_explicit(&g_rwx_mut_gen, 1ULL, memory_order_acq_rel);
    atomic_fetch_add_explicit(&g_bo6_rwx_vm_gen, 1ULL, memory_order_acq_rel);
}

__attribute__((visibility("hidden")))
uint32_t bo6_nt_alloc_vm_unix_c(void *process, void **addr_ptr, uintptr_t zero_bits,
                                size_t *size_ptr, uint32_t alloc_type, uint32_t protect)
{
    nt_alloc_vm_unix_fn orig = (nt_alloc_vm_unix_fn)g_bo6_orig_nt_alloc_vm;
    if (!orig) return 0xC0000001U;

    int is_cur = ((uintptr_t)process == ~(uintptr_t)0);
    int need_range = g_rwx_elide_enabled ||
                     (g_fs_promote_enabled && atomic_load_explicit(&g_fs_ever_used, memory_order_acquire));
    if (is_cur) {
        if (!need_range) {
            atomic_fetch_add_explicit(&g_bo6_align_rw_cache_gen, 1ULL, memory_order_acq_rel);
            atomic_fetch_add_explicit(&g_rwx_mut_gen, 1ULL, memory_order_acq_rel);
        } else {
            uint64_t in_addr = 0ULL, in_size = 0ULL;
            int ok_a = addr_ptr && safe_read((uint64_t)(uintptr_t)addr_ptr, &in_addr, sizeof(in_addr));
            int ok_s = size_ptr && safe_read((uint64_t)(uintptr_t)size_ptr, &in_size, sizeof(in_size));
            if (ok_a && in_addr == 0ULL) {
                /* Brand-new OS-chosen VA: cannot alter any existing cached page, so
                 * bump g_rwx_mut_gen without wiping the 65,536-slot RWX / FsSlot caches. */
                atomic_fetch_add_explicit(&g_rwx_mut_gen, 1ULL, memory_order_acq_rel);
            } else if (ok_a && ok_s && in_addr >= 0x10000ULL && in_size > 0ULL) {
                atomic_fetch_add_explicit(&g_bo6_align_rw_cache_gen, 1ULL, memory_order_acq_rel);
                vm_inval_range_and_fs(in_addr, in_size);
            } else {
                atomic_fetch_add_explicit(&g_bo6_align_rw_cache_gen, 1ULL, memory_order_acq_rel);
                atomic_fetch_add_explicit(&g_rwx_mut_gen, 1ULL, memory_order_acq_rel);
                atomic_fetch_add_explicit(&g_bo6_rwx_vm_gen, 1ULL, memory_order_acq_rel);
            }
        }
    }

    uint32_t st = orig(process, addr_ptr, zero_bits, size_ptr, alloc_type, protect);

    if (is_cur && st == 0U) {
        if (!need_range && !atomic_load_explicit(&g_fs_ever_used, memory_order_acquire)) {
            atomic_fetch_add_explicit(&g_rwx_mut_gen, 1ULL, memory_order_acq_rel);
        } else {
            uint64_t out_addr = 0ULL, out_size = 0ULL;
            if (addr_ptr && size_ptr &&
                safe_read((uint64_t)(uintptr_t)addr_ptr, &out_addr, sizeof(out_addr)) &&
                safe_read((uint64_t)(uintptr_t)size_ptr, &out_size, sizeof(out_size))) {
                vm_inval_range_and_fs(out_addr, out_size);
            } else {
                atomic_fetch_add_explicit(&g_rwx_mut_gen, 1ULL, memory_order_acq_rel);
                atomic_fetch_add_explicit(&g_bo6_rwx_vm_gen, 1ULL, memory_order_acq_rel);
            }
        }
        if (protect == WIN_PAGE_EXECUTE_READWRITE) {
            bo6_on_rwx_alloc_c(addr_ptr, size_ptr, alloc_type);
        }
    }
    return st;
}

__attribute__((visibility("hidden")))
uint32_t bo6_nt_free_vm_unix_c(void *process, void **addr_ptr, size_t *size_ptr, uint32_t free_type)
{
    nt_free_vm_unix_fn orig = (nt_free_vm_unix_fn)g_bo6_orig_nt_free_vm;
    if (!orig) return 0xC0000001U;

    int is_cur = ((uintptr_t)process == ~(uintptr_t)0);
    int need_range = g_rwx_elide_enabled ||
                     (g_fs_promote_enabled && atomic_load_explicit(&g_fs_ever_used, memory_order_acquire));
    if (is_cur) {
        atomic_fetch_add_explicit(&g_bo6_align_rw_cache_gen, 1ULL, memory_order_acq_rel);
        if (!need_range) {
            atomic_fetch_add_explicit(&g_rwx_mut_gen, 1ULL, memory_order_acq_rel);
        } else {
            uint64_t in_addr = 0ULL, in_size = 0ULL;
            if (addr_ptr && size_ptr &&
                safe_read((uint64_t)(uintptr_t)addr_ptr, &in_addr, sizeof(in_addr)) &&
                safe_read((uint64_t)(uintptr_t)size_ptr, &in_size, sizeof(in_size)) &&
                in_addr >= 0x10000ULL && in_size > 0ULL) {
                vm_inval_range_and_fs(in_addr, in_size);
            } else {
                /* MEM_RELEASE with *size == 0 frees an entire reservation of unknown span. */
                atomic_fetch_add_explicit(&g_rwx_mut_gen, 1ULL, memory_order_acq_rel);
                atomic_fetch_add_explicit(&g_bo6_rwx_vm_gen, 1ULL, memory_order_acq_rel);
            }
        }
    }

    uint32_t st = orig(process, addr_ptr, size_ptr, free_type);

    if (is_cur && st == 0U) {
        atomic_fetch_add_explicit(&g_bo6_align_rw_cache_gen, 1ULL, memory_order_acq_rel);
        if (!need_range && !atomic_load_explicit(&g_fs_ever_used, memory_order_acquire)) {
            atomic_fetch_add_explicit(&g_rwx_mut_gen, 1ULL, memory_order_acq_rel);
        } else {
            uint64_t out_addr = 0ULL, out_size = 0ULL;
            if (addr_ptr && size_ptr &&
                safe_read((uint64_t)(uintptr_t)addr_ptr, &out_addr, sizeof(out_addr)) &&
                safe_read((uint64_t)(uintptr_t)size_ptr, &out_size, sizeof(out_size)) &&
                out_addr >= 0x10000ULL && out_size > 0ULL) {
                vm_inval_range_and_fs(out_addr, out_size);
            } else {
                atomic_fetch_add_explicit(&g_rwx_mut_gen, 1ULL, memory_order_acq_rel);
                atomic_fetch_add_explicit(&g_bo6_rwx_vm_gen, 1ULL, memory_order_acq_rel);
            }
        }
    }
    return st;
}

static void vm_inval_protect_args(void *process, void **addr_ptr, size_t *size_ptr)
{
    atomic_fetch_add_explicit(&g_bo6_align_rw_cache_gen, 1ULL, memory_order_acq_rel);
    if ((uintptr_t)process == ~(uintptr_t)0 && addr_ptr && size_ptr) {
        uint64_t raw_addr = 0ULL, raw_size = 0ULL;
        if (safe_read((uint64_t)(uintptr_t)addr_ptr, &raw_addr, sizeof(raw_addr)) &&
            safe_read((uint64_t)(uintptr_t)size_ptr, &raw_size, sizeof(raw_size)) &&
            raw_size > 0ULL && raw_addr >= 0x10000ULL && raw_addr < 0x7ffffffff000ULL &&
            raw_size <= 0x7ffffffff000ULL - raw_addr) {
            uint64_t b4k = raw_addr & ~0xFFFULL;
            uint64_t e4k = (raw_addr + raw_size + 0xFFFULL) & ~0xFFFULL;
            rwx_invalidate_range_ex(b4k, e4k, e4k - b4k, 1);
            return;
        }
    }
    atomic_fetch_add_explicit(&g_rwx_mut_gen, 1ULL, memory_order_acq_rel);
    atomic_fetch_add_explicit(&g_bo6_rwx_vm_gen, 1ULL, memory_order_acq_rel);
}

__attribute__((visibility("hidden")))
uint32_t bo6_nt_protect_vm_unix_c(void *process, void **addr_ptr, size_t *size_ptr,
                                  uint32_t new_prot, uint32_t *old_prot)
{
    vm_inval_protect_args(process, addr_ptr, size_ptr);
    uint32_t st = g_orig_nt_protect_vm_unix(process, addr_ptr, size_ptr, new_prot, old_prot);
    vm_inval_protect_args(process, addr_ptr, size_ptr);
    if (g_iphlpapi_stub_fix_enabled &&
        atomic_load_explicit(&g_wine_stub_active_cnt, memory_order_acquire) > 0U) {
        bo6_scan_wine_stub_pages();
    }
    return st;
}

static void try_hook_ntdll_vm_lifecycle(const struct mach_header_64 *mh, intptr_t slide)
{
    if (g_ntdll_vm_lifecycle_patched) return;
    uint64_t p_tbl = find_macho_sym(mh, slide, "_syscalls");
    if (!p_tbl) return;

    struct {
        const char *sym;
        const char *alt_sym;
        void      **orig_slot;
        void       *wrapper;
        uint64_t    addr;
        uint32_t    ssn;
    } entries[] = {
        { "_NtProtectVirtualMemory",   NULL,                  (void **)&g_orig_nt_protect_vm_unix, (void *)&bo6_vm_wrap_protect,   0, UINT32_MAX },
        { "_NtAllocateVirtualMemory",  NULL,                  &g_bo6_orig_nt_alloc_vm,             (void *)&bo6_vm_wrap_alloc,     0, UINT32_MAX },
        { "_NtAllocateVirtualMemoryEx",NULL,                  &g_bo6_orig_nt_alloc_vm_ex,          (void *)&bo6_vm_wrap_alloc_ex,  0, UINT32_MAX },
        { "_NtFreeVirtualMemory",      NULL,                  &g_bo6_orig_nt_free_vm,              (void *)&bo6_vm_wrap_free,      0, UINT32_MAX },
        { "_NtUnmapViewOfSection",     NULL,                  &g_bo6_orig_nt_unmap_view,           (void *)&bo6_vm_wrap_unmap,     0, UINT32_MAX },
        { "_NtUnmapViewOfSectionEx",   NULL,                  &g_bo6_orig_nt_unmap_ex,             (void *)&bo6_vm_wrap_unmap_ex,  0, UINT32_MAX },
        { "_wrap_NtMapViewOfSection",  "_NtMapViewOfSection", &g_bo6_orig_nt_map_view,             (void *)&bo6_vm_wrap_map,       0, UINT32_MAX },
        { "_NtMapViewOfSectionEx",     NULL,                  &g_bo6_orig_nt_map_view_ex,          (void *)&bo6_vm_wrap_map_ex,    0, UINT32_MAX },
    };
    const size_t nent = sizeof(entries) / sizeof(entries[0]);
    size_t found_syms = 0;
    for (size_t k = 0; k < nent; k++) {
        uint64_t a = find_macho_sym(mh, slide, entries[k].sym);
        if (!a && entries[k].alt_sym) a = find_macho_sym(mh, slide, entries[k].alt_sym);
        entries[k].addr = a;
        if (a) found_syms++;
    }
    if (!found_syms) return;

    for (uint32_t idx = 0; idx < 1024U; idx++) {
        uint64_t v = 0;
        if (!safe_read(p_tbl + (uint64_t)idx * 8ULL, &v, sizeof(v))) break;
        uint64_t stripped = v & 0x0000FFFFFFFFFFFFULL;
        if (!stripped) continue;
        for (size_t k = 0; k < nent; k++) {
            if (entries[k].addr && entries[k].ssn == UINT32_MAX &&
                stripped == (entries[k].addr & 0x0000FFFFFFFFFFFFULL)) {
                entries[k].ssn = idx;
                break;
            }
        }
    }

    int patched = 0;
    for (size_t k = 0; k < nent; k++) {
        if (entries[k].ssn == UINT32_MAX) continue;
        *entries[k].orig_slot = (void *)(uintptr_t)entries[k].addr;
        atomic_thread_fence(memory_order_release);
        if (patch_data_slot(p_tbl + (uint64_t)entries[k].ssn * 8ULL,
                            (uint64_t)(uintptr_t)entries[k].wrapper) == BO6_PATCH_OK) {
            patched++;
        } else {
            *entries[k].orig_slot = NULL;
        }
    }
    if (patched > 0) {
        g_ntdll_vm_lifecycle_patched = 1;
    }
}

static inline uint64_t win_prot_to_elide_tag(uint32_t win_prot, uint32_t *out_ca_prot)
{
    if (win_prot == WIN_PAGE_EXECUTE_READWRITE) {
        if (out_ca_prot) *out_ca_prot = 7U;
        return 3ULL;
    }
    if (win_prot == WIN_PAGE_EXECUTE_READ) {
        if (out_ca_prot) *out_ca_prot = 5U;
        return 2ULL;
    }
    if (win_prot == WIN_PAGE_READWRITE) {
        if (out_ca_prot) *out_ca_prot = 3U;
        return 1ULL;
    }
    return 0ULL;
}

extern void bo6_nt_protect_vm_tramp(void);
__asm__(
    ".text\n"
    ".p2align 4\n"
    ".private_extern _bo6_nt_protect_vm_tramp\n"
    "_bo6_nt_protect_vm_tramp:\n"
    "    stp x29, x30, [sp, #-32]!\n"
    "    mov x29, sp\n"
    "    str x18, [sp, #16]\n"
    "    mov x5, x18\n"
    "    bl  _bo6_nt_protect_vm_c\n"
    "    ldr x18, [sp, #16]\n"
    "    ldp x29, x30, [sp], #32\n"
    "    ret\n"
);

static inline uint32_t call_orig_nt_protect_vm(void *orig_fn, void *process, void **addr_ptr,
                                               size_t *size_ptr, uint32_t new_prot,
                                               uint32_t *old_prot, uint64_t saved_x18)
{
    register uint64_t r0 __asm__("x0") = (uint64_t)(uintptr_t)process;
    register uint64_t r1 __asm__("x1") = (uint64_t)(uintptr_t)addr_ptr;
    register uint64_t r2 __asm__("x2") = (uint64_t)(uintptr_t)size_ptr;
    register uint64_t r3 __asm__("x3") = (uint64_t)new_prot;
    register uint64_t r4 __asm__("x4") = (uint64_t)(uintptr_t)old_prot;
    register uint64_t r16 __asm__("x16") = (uint64_t)(uintptr_t)orig_fn;
    uint64_t host_x18 = 0;
    __asm__ volatile(
        "mov %[hx18], x18\n"
        "mov x18, %[sx18]\n"
        "blr %[fn]\n"
        "mov x18, %[hx18]\n"
        : "+r"(r0), "+r"(r1), "+r"(r2), "+r"(r3), "+r"(r4), [hx18] "=&r"(host_x18)
        : [fn] "r"(r16), [sx18] "r"(saved_x18)
        : "x5", "x6", "x7", "x8", "x9", "x10", "x11", "x12", "x13", "x14", "x15",
          "x17", "x30", "v0", "v1", "v2", "v3", "v4", "v5", "v6", "v7",
          "v16", "v17", "v18", "v19", "v20", "v21", "v22", "v23",
          "v24", "v25", "v26", "v27", "v28", "v29", "v30", "v31",
          "memory", "cc"
    );
    return (uint32_t)r0;
}

__attribute__((visibility("hidden"), used))
uint32_t bo6_nt_protect_vm_c(void *process, void **addr_ptr, size_t *size_ptr,
                             uint32_t new_prot, uint32_t *old_prot, uint64_t saved_x18)
{
    void *orig = g_bo6_nt_protect_vm_orig;
    if (!orig) return 0xC0000001U; /* STATUS_UNSUCCESSFUL */

    int is_cur = ((uintptr_t)process == ~(uintptr_t)0);
    int ptrs_ok = is_cur &&
                  (uintptr_t)addr_ptr >= 0x10000ULL && (uintptr_t)addr_ptr < 0x7ffffffff000ULL &&
                  (uintptr_t)size_ptr >= 0x10000ULL && (uintptr_t)size_ptr < 0x7ffffffff000ULL &&
                  (uintptr_t)old_prot >= 0x10000ULL && (uintptr_t)old_prot < 0x7ffffffff000ULL;
    uint64_t base4k = 0, end4k = 0, span4k = 0;
    int range_ok = 0;

    if (ptrs_ok && g_rwx_elide_enabled && g_orig_perm_query) {
        uint64_t raw_addr = (uint64_t)(uintptr_t)*addr_ptr;
        uint64_t raw_size = (uint64_t)*size_ptr;
        if (raw_size > 0ULL && raw_addr >= 0x10000ULL && raw_addr < 0x7ffffffff000ULL &&
            raw_size <= 0x7ffffffff000ULL - raw_addr) {
            base4k = raw_addr & ~0xFFFULL;
            end4k  = (raw_addr + raw_size + 0xFFFULL) & ~0xFFFULL;
            span4k = end4k - base4k;
            range_ok = (span4k >= 0x1000ULL);
        }

        uint32_t want_ca_prot = 0U;
        uint64_t want_tag = win_prot_to_elide_tag(new_prot, &want_ca_prot);

        if (range_ok && want_tag != 0ULL &&
            span4k >= 0x1000ULL && span4k <= 64ULL * 0x1000ULL) {
            uint64_t vm_gen = atomic_load_explicit(&g_bo6_rwx_vm_gen, memory_order_acquire);
            int all_match = 1;
            for (uint64_t pg = base4k; pg < end4k; pg += 0x1000ULL) {
                uint32_t slot = (uint32_t)((pg >> 12) & (RWX_CACHE_SLOTS - 1U));
                uint64_t e1 = atomic_load_explicit(&g_rwx_pages[slot], memory_order_acquire);
                if (e1 != (pg | want_tag)) {
                    all_match = 0;
                    break;
                }
                uint64_t egen = atomic_load_explicit(&g_rwx_page_gen[slot], memory_order_relaxed);
                atomic_thread_fence(memory_order_acquire);
                uint64_t e2 = atomic_load_explicit(&g_rwx_pages[slot], memory_order_relaxed);
                if (e2 != e1 || egen != vm_gen) {
                    all_match = 0;
                    break;
                }
                PermResult perm = {0, 0, 0, 0};
                bo6_call_orig_perm_query(g_orig_perm_query, pg, 0U, &perm);
                if (!perm.valid || perm.prot != want_ca_prot) {
                    all_match = 0;
                    break;
                }
            }
            if (all_match &&
                atomic_load_explicit(&g_bo6_rwx_vm_gen, memory_order_acquire) == vm_gen) {
                *addr_ptr = (void *)(uintptr_t)base4k;
                *size_ptr = (size_t)span4k;
                *old_prot = new_prot;
                uint64_t elided = atomic_fetch_add_explicit(
                    &g_bo6_rwx_elided_total, 1ULL, memory_order_relaxed) + 1ULL;
                if (elided == 1ULL) {
                    atomic_store_explicit(&g_rwx_last_log_ns,
                        clock_gettime_nsec_np(CLOCK_UPTIME_RAW), memory_order_relaxed);
                    atomic_store_explicit(&g_rwx_prev_logged, 1ULL, memory_order_relaxed);
                    char buf[160];
                    int l = snprintf(buf, sizeof(buf),
                        "[bo6-ca] elided redundant 4KB RWX/RX/RW NtProtectVirtualMemory (first page=0x%llx, prot=0x%x)\n",
                        (unsigned long long)base4k, new_prot);
                    if (l > 0 && (size_t)l < sizeof(buf)) (void)write(STDERR_FILENO, buf, (size_t)l);
                } else if ((g_rwx_stats_enabled || g_debug_enabled) && (elided & 0xFFFULL) == 0ULL) {
                    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                    uint64_t prev_ns = atomic_load_explicit(&g_rwx_last_log_ns, memory_order_relaxed);
                    if (now > prev_ns && (now - prev_ns) >= 2000000000ULL &&
                        atomic_compare_exchange_weak_explicit(
                            &g_rwx_last_log_ns, &prev_ns, now,
                            memory_order_relaxed, memory_order_relaxed)) {
                        uint64_t prev_cnt = atomic_exchange_explicit(
                            &g_rwx_prev_logged, elided, memory_order_relaxed);
                        uint64_t passed = atomic_load_explicit(
                            &g_bo6_rwx_pass_total, memory_order_relaxed);
                        char buf[192];
                        int l = snprintf(buf, sizeof(buf),
                            "[bo6-ca] RWX protect elide stats: +%llu elided (total_elided=%llu, total_passed=%llu)\n",
                            (unsigned long long)(elided - prev_cnt),
                            (unsigned long long)elided,
                            (unsigned long long)passed);
                        if (l > 0 && (size_t)l < sizeof(buf)) (void)write(STDERR_FILENO, buf, (size_t)l);
                    }
                }
                return 0U; /* STATUS_SUCCESS */
            }
        }

        if (range_ok) {
            rwx_invalidate_range_ex(base4k, end4k, span4k, 0);
        }
    }

    uint64_t vm_gen_before = atomic_load_explicit(&g_bo6_rwx_vm_gen, memory_order_acquire);
    uint64_t mut_gen_before = atomic_load_explicit(&g_rwx_mut_gen, memory_order_acquire);
    uint64_t own_mut_before = g_tls_rwx_own_mut_inc;
    atomic_fetch_add_explicit(&g_bo6_align_rw_cache_gen, 1ULL, memory_order_acq_rel);
    uint64_t pass_idx = atomic_fetch_add_explicit(&g_bo6_rwx_pass_total, 1ULL, memory_order_relaxed);
    g_tls_in_rwx_orig_call++;
    uint32_t st = call_orig_nt_protect_vm(orig, process, addr_ptr, size_ptr,
                                          new_prot, old_prot, saved_x18);
    g_tls_in_rwx_orig_call--;
    uint64_t own_mut_delta = g_tls_rwx_own_mut_inc - own_mut_before;
    if (g_debug_enabled && st == 0U && ptrs_ok && pass_idx < 24ULL) {
        char buf[192];
        int l = snprintf(buf, sizeof(buf),
            "[bo6-ca] RWX pass #%llu: base=0x%llx span=0x%llx new=0x%x old=0x%x\n",
            (unsigned long long)pass_idx,
            (unsigned long long)base4k, (unsigned long long)span4k,
            new_prot, *old_prot);
        if (l > 0 && (size_t)l < sizeof(buf)) (void)write(STDERR_FILENO, buf, (size_t)l);
    }

    if (st == 0U && ptrs_ok && g_rwx_elide_enabled &&
        atomic_load_explicit(&g_bo6_rwx_vm_gen, memory_order_acquire) == vm_gen_before &&
        atomic_load_explicit(&g_rwx_mut_gen, memory_order_acquire) == mut_gen_before + own_mut_delta) {
        uint64_t store_tag = win_prot_to_elide_tag(new_prot, NULL);
        if (store_tag != 0ULL) {
            uint64_t out_base = ((uint64_t)(uintptr_t)*addr_ptr) & ~0xFFFULL;
            uint64_t out_size = (uint64_t)*size_ptr;
            if (out_base >= 0x10000ULL && out_size >= 0x1000ULL &&
                (out_size & 0xFFFULL) == 0ULL && out_size <= 64ULL * 0x1000ULL) {
                for (uint64_t pg = out_base; pg < out_base + out_size; pg += 0x1000ULL) {
                    uint32_t sl = (uint32_t)((pg >> 12) & (RWX_CACHE_SLOTS - 1U));
                    atomic_store_explicit(&g_rwx_pages[sl], 0ULL, memory_order_release);
                    atomic_store_explicit(&g_rwx_page_gen[sl], vm_gen_before, memory_order_relaxed);
                    atomic_store_explicit(&g_rwx_pages[sl], pg | store_tag, memory_order_release);
                }
                if (atomic_load_explicit(&g_bo6_rwx_vm_gen, memory_order_acquire) != vm_gen_before ||
                    atomic_load_explicit(&g_rwx_mut_gen, memory_order_acquire) != mut_gen_before + own_mut_delta) {
                    rwx_invalidate_range_ex(out_base, out_base + out_size, out_size, 0);
                }
            }
        }
    }
    return st;
}

static int is_arm64_relocatable(uint32_t insn)
{
    uint32_t op = insn >> 24;
    if ((op & 0x1F) == 0x10) return 0;
    if ((op & 0x3B) == 0x18) return 0;
    if ((op & 0x7C) == 0x14) return 0;
    if ((op & 0x7E) == 0x34) return 0;
    if (op == 0x54) return 0;
    return 1;
}

static int prepare_null_ctx_tramp(uint64_t target_va, uint8_t *tramp_slot, uint64_t tramp_va, uint32_t detour_out[4])
{
    uint32_t orig[4];
    if (!safe_read(target_va, orig, sizeof(orig))) return 0;
    for (int i = 0; i < 4; i++) {
        if (!is_arm64_relocatable(orig[i])) return 0;
    }
    uint32_t code[13];
    code[0]  = 0xF140403FU; /* cmp x1, #0x10000 */
    code[1]  = 0x54000082U; /* b.hs +16 */
    code[2]  = 0x528000A0U; /* mov w0, #0x5 */
    code[3]  = 0x72B80000U; /* movk w0, #0xc000, lsl #16 */
    code[4]  = 0xD65F03C0U; /* ret */
    code[5]  = orig[0];
    code[6]  = orig[1];
    code[7]  = orig[2];
    code[8]  = orig[3];
    code[9]  = 0x58000050U; /* ldr x16, .+8 */
    code[10] = 0xD61F0200U; /* br x16 */
    uint64_t ret_va = target_va + 16ULL;
    memcpy(&code[11], &ret_va, 8);
    memcpy(tramp_slot, code, sizeof(code));

    detour_out[0] = 0x58000050U;
    detour_out[1] = 0xD61F0200U;
    memcpy(&detour_out[2], &tramp_va, 8);
    return 1;
}

/* Extract dynamic syscall SSN from ntdll.dll export stub, handling both:
 *  - Native ARM64 stub:  mov x8, #<ssn>; mov x9, x30  (0xD2800008 + 0xAA1E03E9)
 *  - ARM64X CHPE V2 / x64 stub: mov r10, rcx; mov eax, <ssn>; ...; syscall (4c 8b d1 b8 <le32> ... 0f 05)
 *    plus CHPE redirection table target (resolve_arm64ec_target -> mov x8, #<ssn>; mov x9, x30).
 * Fails closed (returns 0) if unrecognized or if x64 and CHPE ARM64EC targets disagree. */
static int extract_pe_syscall_ssn(uint64_t base, uint32_t exp_rva,
                                  uint32_t redir_rva, uint32_t redir_cnt,
                                  uint32_t *out_ssn)
{
    uint8_t raw[24];
    memset(raw, 0, sizeof(raw));
    if (!safe_read(base + exp_rva, raw, sizeof(raw))) return 0;

    int have_arm = 0, have_x64 = 0, have_ec = 0;
    uint32_t arm_ssn = 0U, x64_ssn = 0U, ec_ssn = 0U;

    uint32_t w0 = 0U, w1 = 0U;
    memcpy(&w0, raw, 4);
    memcpy(&w1, raw + 4, 4);
    if ((w0 & 0xFFE0001FU) == 0xD2800008U && w1 == 0xAA1E03E9U) {
        arm_ssn = (w0 >> 5) & 0xFFFFU;
        have_arm = 1;
    }

    if (raw[0] == 0x4cU && raw[1] == 0x8bU && raw[2] == 0xd1U && raw[3] == 0xb8U) {
        int has_syscall = 0;
        for (size_t j = 8; j + 1 < sizeof(raw); j++) {
            if (raw[j] == 0x0fU && raw[j + 1] == 0x05U) {
                has_syscall = 1;
                break;
            }
        }
        if (has_syscall) {
            uint32_t imm = 0U;
            memcpy(&imm, raw + 4, 4);
            if (imm < 0x10000U) {
                x64_ssn = imm;
                have_x64 = 1;
            }
        }
    }

    if (!have_arm) {
        uint64_t ec_va = resolve_arm64ec_target(base, exp_rva, redir_rva, redir_cnt);
        if (ec_va != 0ULL && ec_va != base + exp_rva) {
            uint32_t qstub[2] = {0, 0};
            if (safe_read(ec_va, qstub, sizeof(qstub)) &&
                (qstub[0] & 0xFFE0001FU) == 0xD2800008U &&
                qstub[1] == 0xAA1E03E9U) {
                ec_ssn = (qstub[0] >> 5) & 0xFFFFU;
                have_ec = 1;
            }
        }
    }

    if (have_x64 && have_ec) {
        if (x64_ssn != ec_ssn) return 0; /* Fail-closed on x64 vs ARM64EC SSN mismatch */
        *out_ssn = x64_ssn;
        return 1;
    }
    if (have_x64) {
        *out_ssn = x64_ssn;
        return 1;
    }
    if (have_ec) {
        *out_ssn = ec_ssn;
        return 1;
    }
    if (have_arm) {
        *out_ssn = arm_ssn;
        return 1;
    }
    return 0;
}

static void try_patch_ntdll_null_ctx(void)
{
    if (g_ntctx_patched) return;
    if (!g_ntctx_guard_enabled && !g_unwind_fix_enabled && !g_rwx_elide_enabled && !g_syscall_fast_enabled) {
        g_ntctx_patched = 1;
        return;
    }

    uint64_t base = find_ntdll_base();
    if (!base) return;
    uint8_t hdr[0x400];
    if (!safe_read(base, hdr, sizeof(hdr))) return;
    uint32_t pe = 0;
    memcpy(&pe, hdr + 0x3c, 4);
    if (pe > 0x200) return;
    uint32_t exp_rva = 0, exp_sz = 0;
    memcpy(&exp_rva, hdr + pe + 24 + 112, 4);
    memcpy(&exp_sz,  hdr + pe + 24 + 116, 4);
    if (!exp_rva || exp_sz < 40) return;
    uint32_t exp_dir[10];
    if (!safe_read(base + exp_rva, exp_dir, sizeof(exp_dir))) return;
    uint32_t nnames = exp_dir[6];
    uint32_t funcs_rva = exp_dir[7], names_rva = exp_dir[8], ords_rva = exp_dir[9];
    if (nnames == 0 || nnames > 8192) return;

    uint32_t redir_rva = 0, redir_cnt = 0;
    uint32_t lc_rva = 0, lc_sz = 0;
    memcpy(&lc_rva, hdr + pe + 24 + 112 + 10 * 8, 4);
    memcpy(&lc_sz,  hdr + pe + 24 + 112 + 10 * 8 + 4, 4);
    if (lc_rva && lc_sz >= 0xd0) {
        uint64_t chpe_va = 0;
        if (safe_read(base + lc_rva + 0xc8, &chpe_va, 8) && chpe_va >= base) {
            uint32_t chpe[16];
            if (safe_read(chpe_va, chpe, sizeof(chpe))) {
                redir_rva = chpe[4];
                redir_cnt = chpe[13];
            }
        }
    }

    uint32_t rva_get = 0, rva_set = 0, rva_unwind = 0, rva_pvm = 0, rva_ntqit = 0;
    for (uint32_t i = 0; i < nnames; i++) {
        uint32_t nrva = 0;
        if (!safe_read(base + names_rva + i * 4, &nrva, 4)) continue;
        char fn[40];
        memset(fn, 0, sizeof(fn));
        if (!safe_read(base + nrva, fn, sizeof(fn) - 1)) continue;
        if ((g_ntctx_guard_enabled &&
             (strcmp(fn, "NtGetContextThread") == 0 || strcmp(fn, "NtSetContextThread") == 0)) ||
            (g_unwind_fix_enabled && strcmp(fn, "RtlUnwindEx") == 0) ||
            (g_rwx_elide_enabled && strcmp(fn, "NtProtectVirtualMemory") == 0) ||
            (g_syscall_fast_enabled && strcmp(fn, "NtQueryInformationThread") == 0)) {
            uint16_t ord = 0;
            uint32_t frva = 0;
            if (safe_read(base + ords_rva + i * 2, &ord, 2) &&
                safe_read(base + funcs_rva + (uint32_t)ord * 4, &frva, 4)) {
                if (fn[0] == 'R') rva_unwind = frva;
                else if (fn[2] == 'P') rva_pvm = frva;
                else if (fn[2] == 'Q') rva_ntqit = frva;
                else if (fn[2] == 'G') rva_get = frva;
                else if (fn[2] == 'S') rva_set = frva;
            }
            if ((!g_ntctx_guard_enabled || (rva_get && rva_set)) &&
                (!g_unwind_fix_enabled || rva_unwind) &&
                (!g_rwx_elide_enabled || rva_pvm) &&
                (!g_syscall_fast_enabled || rva_ntqit)) {
                break;
            }
        }
    }
    if (rva_ntqit) {
        uint32_t pe_ssn = 0U;
        if (extract_pe_syscall_ssn(base, rva_ntqit, redir_rva, redir_cnt, &pe_ssn)) {
            g_ntqit_pe_ssn = pe_ssn;
            if (g_ntqit_patched && pe_ssn == g_ntqit_unix_ssn) {
                g_ntqit_pe_ssn_verified = 1;
                if (atomic_load_explicit(&g_syscall_fast_armed, memory_order_seq_cst) && g_ntqit_fast_enabled) {
                    __atomic_store_n(&g_bo6_fast_ssn_ntqit, g_ntqit_unix_ssn, __ATOMIC_RELEASE);
                }
            }
        }
    }
    if (!rva_get && !rva_set && !rva_unwind && !rva_pvm) {
        if (g_ntqit_pe_ssn_verified) g_ntctx_patched = 1;
        return;
    }

    void *tpg = mmap(NULL, 0x4000, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (tpg == MAP_FAILED) return;

    uint64_t tgt_get = rva_get    ? resolve_arm64ec_target(base, rva_get, redir_rva, redir_cnt)    : 0;
    uint64_t tgt_set = rva_set    ? resolve_arm64ec_target(base, rva_set, redir_rva, redir_cnt)    : 0;
    uint64_t tgt_ue  = rva_unwind ? resolve_arm64ec_target(base, rva_unwind, redir_rva, redir_cnt) : 0;
    uint64_t tgt_pvm = (rva_pvm && g_orig_perm_query) ? resolve_arm64ec_target(base, rva_pvm, redir_rva, redir_cnt) : 0;
    uint32_t det_get[4], det_set[4], det_ue[4], det_pvm[4];
    int ok_get = tgt_get ? prepare_null_ctx_tramp(tgt_get, (uint8_t *)tpg, (uint64_t)(uintptr_t)tpg, det_get) : 0;
    int ok_set = tgt_set ? prepare_null_ctx_tramp(tgt_set, (uint8_t *)tpg + 128, (uint64_t)(uintptr_t)tpg + 128, det_set) : 0;
    int ok_ue = 0;
    if (tgt_ue) {
        uint32_t orig_ue[4];
        if (safe_read(tgt_ue, orig_ue, sizeof(orig_ue)) &&
            is_arm64_relocatable(orig_ue[0]) && is_arm64_relocatable(orig_ue[1]) &&
            is_arm64_relocatable(orig_ue[2]) && is_arm64_relocatable(orig_ue[3])) {
            uint32_t ue_tramp[8];
            ue_tramp[0] = orig_ue[0];
            ue_tramp[1] = orig_ue[1];
            ue_tramp[2] = orig_ue[2];
            ue_tramp[3] = orig_ue[3];
            ue_tramp[4] = 0x58000050U;
            ue_tramp[5] = 0xD61F0200U;
            uint64_t ret_ue = tgt_ue + 16ULL;
            memcpy(&ue_tramp[6], &ret_ue, 8);
            memcpy((uint8_t *)tpg + 256, ue_tramp, sizeof(ue_tramp));
            g_bo6_rtl_unwind_tramp = (uint64_t)(uintptr_t)((uint8_t *)tpg + 256);
            uint64_t wrap_va = (uint64_t)(uintptr_t)&bo6_rtl_unwind_ex_tramp;
            det_ue[0] = 0x58000050U;
            det_ue[1] = 0xD61F0200U;
            memcpy(&det_ue[2], &wrap_va, 8);
            ok_ue = 1;
        }
    }
    int ok_pvm = 0;
    if (tgt_pvm) {
        uint32_t orig_pvm[6];
        if (safe_read(tgt_pvm, orig_pvm, sizeof(orig_pvm))) {
            if (is_arm64_relocatable(orig_pvm[0]) && is_arm64_relocatable(orig_pvm[1]) &&
                is_arm64_relocatable(orig_pvm[2]) && is_arm64_relocatable(orig_pvm[3])) {
                uint32_t pvm_tramp[8];
                pvm_tramp[0] = orig_pvm[0];
                pvm_tramp[1] = orig_pvm[1];
                pvm_tramp[2] = orig_pvm[2];
                pvm_tramp[3] = orig_pvm[3];
                pvm_tramp[4] = 0x58000050U; /* ldr x16, .+8 */
                pvm_tramp[5] = 0xD61F0200U; /* br x16 */
                uint64_t ret_pvm = tgt_pvm + 16ULL;
                memcpy(&pvm_tramp[6], &ret_pvm, 8);
                memcpy((uint8_t *)tpg + 384, pvm_tramp, sizeof(pvm_tramp));
                g_bo6_nt_protect_vm_orig = (void *)((uint8_t *)tpg + 384);
                ok_pvm = 1;
            } else if (is_arm64_relocatable(orig_pvm[0]) && is_arm64_relocatable(orig_pvm[1]) &&
                       orig_pvm[2] == 0x58000090U && orig_pvm[3] == 0xf9400210U &&
                       orig_pvm[4] == 0xd63f0200U && orig_pvm[5] == 0xd65f03c0U) {
                uint64_t disp_slot_va = 0;
                if (safe_read(tgt_pvm + 0x18ULL, &disp_slot_va, 8) && disp_slot_va) {
                    uint32_t pvm_tramp[8];
                    pvm_tramp[0] = orig_pvm[0];
                    pvm_tramp[1] = orig_pvm[1];
                    pvm_tramp[2] = 0x58000090U; /* ldr x16, .+16 */
                    pvm_tramp[3] = 0xf9400210U; /* ldr x16, [x16] */
                    pvm_tramp[4] = 0xd63f0200U; /* blr x16 */
                    pvm_tramp[5] = 0xd65f03c0U; /* ret */
                    memcpy(&pvm_tramp[6], &disp_slot_va, 8);
                    memcpy((uint8_t *)tpg + 384, pvm_tramp, sizeof(pvm_tramp));
                    g_bo6_nt_protect_vm_orig = (void *)((uint8_t *)tpg + 384);
                    ok_pvm = 1;
                }
            }
            if (ok_pvm) {
                uint64_t pvm_wrap = (uint64_t)(uintptr_t)&bo6_nt_protect_vm_tramp;
                det_pvm[0] = 0x58000050U;
                det_pvm[1] = 0xD61F0200U;
                memcpy(&det_pvm[2], &pvm_wrap, 8);
            }
        }
    }
    if (!ok_get && !ok_set && !ok_ue && !ok_pvm) {
        munmap(tpg, 0x4000);
        return;
    }
    if (mprotect(tpg, 0x4000, PROT_READ | PROT_EXEC) != 0) {
        g_bo6_rtl_unwind_tramp = 0;
        g_bo6_nt_protect_vm_orig = NULL;
        munmap(tpg, 0x4000);
        return;
    }
    sys_icache_invalidate(tpg, 0x4000);

    int cnt = 0;
    int any_dirty = 0;
    if (ok_get) {
        Bo6PatchStatus st = patch_bytes(tgt_get, (const uint8_t *)det_get, sizeof(det_get), 1);
        if (st == BO6_PATCH_OK) cnt++;
        else if (st == BO6_PATCH_ERR_DIRTY) any_dirty = 1;
    }
    if (ok_set) {
        Bo6PatchStatus st = patch_bytes(tgt_set, (const uint8_t *)det_set, sizeof(det_set), 1);
        if (st == BO6_PATCH_OK) cnt++;
        else if (st == BO6_PATCH_ERR_DIRTY) any_dirty = 1;
    }
    int installed_ue = 0;
    if (ok_ue) {
        Bo6PatchStatus st = patch_bytes(tgt_ue, (const uint8_t *)det_ue, sizeof(det_ue), 1);
        if (st == BO6_PATCH_OK) {
            installed_ue = 1;
            fprintf(stderr, "[bo6-ca] guarded ntdll RtlUnwindEx (+0x%llx)\n",
                    (unsigned long long)(tgt_ue - base));
            fflush(stderr);
        } else if (st == BO6_PATCH_ERR_DIRTY) {
            any_dirty = 1;
        } else {
            g_bo6_rtl_unwind_tramp = 0;
        }
    }
    int installed_pvm = 0;
    if (ok_pvm) {
        Bo6PatchStatus st = patch_bytes(tgt_pvm, (const uint8_t *)det_pvm, sizeof(det_pvm), 1);
        if (st == BO6_PATCH_OK) {
            installed_pvm = 1;
            fprintf(stderr, "[bo6-ca] armed ntdll NtProtectVirtualMemory 4KB RWX storm elision (+0x%llx)\n",
                    (unsigned long long)(tgt_pvm - base));
            fflush(stderr);
        } else if (st == BO6_PATCH_ERR_DIRTY) {
            any_dirty = 1;
        } else {
            g_bo6_nt_protect_vm_orig = NULL;
        }
    }
    if (cnt > 0) {
        fprintf(stderr, "[bo6-ca] guarded ntdll Nt{Get,Set}ContextThread (%d patched)\n", cnt);
        fflush(stderr);
    }
    if (cnt > 0 || installed_ue || installed_pvm) {
        g_ntctx_patched = 1;
    } else if (!any_dirty) {
        munmap(tpg, 0x4000);
    }
}

/* --- Tier B.3: Genuine x86-64 RFLAGS.TF single-step support (gptk4b4) --- */
static void sync_ca_single_step_mode(void *ca_ctx, uint64_t *ss_regs, uint8_t want_ss)
{
    if (!g_bo6_ss_ready || !ca_ctx || !g_cafw_base) return;
    uint8_t *ctx = (uint8_t *)ca_ctx;
    uint64_t hdr_ptr_addr = g_cafw_base + (want_ss ? CAFW_OFF_SS_CACHE_HDR_PTR : CAFW_OFF_NORM_CACHE_HDR_PTR);
    void *hdr = *(void * const *)(uintptr_t)hdr_ptr_addr;
    if (!hdr) return;
    ctx[0x15c] = want_ss;
    *(void **)(ctx + 0x128) = hdr;
    if (ss_regs) {
        const uint64_t *tbl = (const uint64_t *)hdr;
        ss_regs[19] = tbl[0];
        ss_regs[20] = (1ULL << (uint32_t)(tbl[1] & 63ULL)) - 1ULL;
    }
}

static uint64_t get_exc_arm_pc(const void *exc_info, uint64_t **out_ss)
{
    if (!exc_info) return 0;
    uint64_t *ss = *(uint64_t * const *)((const uint8_t *)exc_info + 0x18);
    if (out_ss) *out_ss = ss;
    if (!ss) return 0;
    return ss[32] & 0x0000FFFFFFFFFFFFULL;
}

static void my_convert_to_x86(uint32_t mach_thread, void *ca_ctx, void *exc_info, void *x86_ctx)
{
    if (g_bo6_ss_ready && exc_info && ca_ctx) {
        uint32_t kind = *(const uint32_t *)exc_info;
        if (kind == 6) {
            uint64_t *ss = NULL;
            uint64_t arm_pc = get_exc_arm_pc(exc_info, &ss);
            uint32_t insn = 0;
            if (arm_pc && ss && safe_read(arm_pc, &insn, 4) &&
                (insn == ARM64_INSN_BRK_SS || insn == ARM64_INSN_BRK_SS_REP)) {
                uint8_t exc_copy[0x30];
                memcpy(exc_copy, exc_info, sizeof(exc_copy));
                const uint32_t context_kind = 5;
                memcpy(exc_copy, &context_kind, 4);
                g_orig_convert_to_x86(mach_thread, ca_ctx, exc_copy, x86_ctx);

                uint64_t block_rip = 0;
                memcpy(&block_rip, (uint8_t *)x86_ctx + 0x98, 8);
                uint64_t x22 = ss[22], rip = block_rip;
                if (x22 < 0x100000000ULL && block_rip >= 0x100000000ULL) {
                    int32_t delta = (int32_t)((uint32_t)x22 - (uint32_t)block_rip);
                    rip = (uint64_t)((int64_t)block_rip + (int64_t)delta);
                } else if (x22 >= 0x10000ULL && x22 < 0x7fffffffffffULL) {
                    rip = x22;
                }
                memcpy((uint8_t *)x86_ctx + 0x98, &rip, 8);

                uint64_t eflags = 0;
                memcpy(&eflags, (uint8_t *)x86_ctx + 0xa0, 8);
                eflags &= ~0x100ULL;
                memcpy((uint8_t *)x86_ctx + 0xa0, &eflags, 8);
                sync_ca_single_step_mode(ca_ctx, NULL, 0);

                uint32_t *esr_ptr = (uint32_t *)((uint8_t *)ss - 0x10 + 0x08);
                *esr_ptr = ESR_ELx_EC_SOFTSTP_CUR;

                if (atomic_fetch_add(&g_ss_hits, 1) == 0) {
                    static const char msg[] = "[bo6-ca] delivered x86-64 RFLAGS.TF EXCEPTION_SINGLE_STEP\n";
                    (void)write(STDERR_FILENO, msg, sizeof(msg) - 1);
                }
                return;
            }
        }
    }
    g_orig_convert_to_x86(mach_thread, ca_ctx, exc_info, x86_ctx);
}

static void my_convert_to_arm(uint32_t mach_thread, void *ca_ctx, void *x86_ctx, void *exc_info)
{
    if (g_bo6_ss_ready && ca_ctx && x86_ctx && exc_info) {
        uint64_t eflags = 0;
        memcpy(&eflags, (const uint8_t *)x86_ctx + 0xa0, 8);
        uint8_t want_ss = (eflags & 0x100ULL) ? 1 : 0;
        uint64_t *ss = *(uint64_t * const *)((const uint8_t *)exc_info + 0x18);
        sync_ca_single_step_mode(ca_ctx, ss, want_ss);
    }
    g_orig_convert_to_arm(mach_thread, ca_ctx, x86_ctx, exc_info);
}

static void my_set_gpr_state(void *ca_ctx, const void *gpr_state)
{
    g_orig_set_gpr_state(ca_ctx, gpr_state);
    if (g_bo6_ss_ready && ca_ctx && gpr_state) {
        uint64_t eflags = 0;
        memcpy(&eflags, (const uint8_t *)gpr_state + 0x80, 8);
        uint8_t want_ss = (eflags & 0x100ULL) ? 1 : 0;
        sync_ca_single_step_mode(ca_ctx, NULL, want_ss);
        if (want_ss) {
            *(uint64_t *)((uint8_t *)ca_ctx + 0x180) = 0;
        }
    }
}

static void bo6_emit_lse_atomic_impl(void *asm_buf, uint32_t size,
                                     uint32_t rs, uint32_t is_swp,
                                     uint32_t opc, uint32_t rn, uint32_t rt,
                                     uint64_t caller_ret_va)
{
    uint32_t orig_insn = ((size & 3U) << 30) | 0x38e00000U |
                         ((rs & 31U) << 16) | (is_swp ? 0x8000U : 0U) |
                         ((opc & 7U) << 12) | ((rn & 31U) << 5) | (rt & 31U);
    if (!g_ca_emit_u32) return;

    /* For x86 XCHG [RSP] / XCHG [RSP+disp], reg (SWPAL on thread-private guest stack),
     * Arxan/VMProtect obfuscation stubs frequently straddle a 16-byte FEAT_LSE2 granule
     * (e.g. Vanguard Rn=X4 at +14 mod 16; MWIII sp23/cod23 Rn=X22 at X4+2..+15), raising
     * tens to hundreds of thousands of SIGBUS traps. Emit an inline NZCV-preserving
     * 16-byte boundary check: aligned accesses execute hardware SWPAL; unaligned stack
     * accesses execute Acquire-Release ordered dmb ish/ldr/str/mov/dmb ish in ~3 ns with
     * zero kernel traps; non-stack unaligned accesses (when Rn != X4) fall through to
     * hardware SWPAL -> mutex-serialized SIGBUS handler preserving full cross-thread safety. */
    if (is_swp && opc == 0U && (size == 1U || size == 2U || size == 3U) &&
        rn < 31U && asm_buf != NULL && g_cafw_base != 0ULL) {
        if ((caller_ret_va & 0x0000FFFFFFFFFFFFULL) == g_cafw_base + CAFW_OFF_XCHG_SWP_RET) {
            /* Strictly restrict scratch pool to X22..X28 (never clobber X29 FP or rn/rs/rt). */
            uint32_t free_mask = *(const uint32_t *)((const uint8_t *)asm_buf + 0x200) & 0x1fc00000U;
            if (rs < 32U) free_mask &= ~(1U << rs);
            if (rt < 32U) free_mask &= ~(1U << rt);
            free_mask &= ~(1U << rn);
            if (free_mask != 0U) {
                uint32_t tmp  = (uint32_t)__builtin_ctz(free_mask);
                uint32_t b_m1 = (1U << size) - 1U;
                if (rn == 4U) {
                    g_ca_emit_u32(asm_buf, 0x91000000U | (b_m1 << 10) | (rn << 5) | tmp); /* add Xtmp, X4, #(sz-1) */
                    g_ca_emit_u32(asm_buf, 0xca000000U | (rn << 16) | (tmp << 5) | tmp);  /* eor Xtmp, Xtmp, X4    */
                    g_ca_emit_u32(asm_buf, 0x37000000U | (4U << 19) | (3U << 5) | tmp);   /* tbnz Wtmp, #4, +12    */
                    g_ca_emit_u32(asm_buf, orig_insn);                                     /* swpal{h} Rs, Rt, [X4] */
                    g_ca_emit_u32(asm_buf, 0x14000006U);                                   /* b +24                 */
                    g_ca_emit_u32(asm_buf, 0xd5033bbfU);                                   /* dmb ish (Release)     */
                    g_ca_emit_u32(asm_buf, ((size & 3U) << 30) | 0x39400000U | (rn << 5) | tmp); /* ldr{h} tmp, [X4] */
                    g_ca_emit_u32(asm_buf, ((size & 3U) << 30) | 0x39000000U | (rn << 5) | rs);  /* str{h} Rs,  [X4] */
                    g_ca_emit_u32(asm_buf, ((size == 3U) ? 0xaa0003e0U : 0x2a0003e0U) | (tmp << 16) | rt); /* mov Rt, tmp */
                    g_ca_emit_u32(asm_buf, 0xd5033bbfU);                                   /* dmb ish (Acquire)     */
                } else {
                    g_ca_emit_u32(asm_buf, 0x91000000U | (b_m1 << 10) | (rn << 5) | tmp); /* add Xtmp, Xrn, #(sz-1) */
                    g_ca_emit_u32(asm_buf, 0xca000000U | (rn << 16) | (tmp << 5) | tmp);  /* eor Xtmp, Xtmp, Xrn    */
                    g_ca_emit_u32(asm_buf, 0x36000000U | (4U << 19) | (10U << 5) | tmp);  /* tbz Wtmp, #4, +40 (hw) */
                    g_ca_emit_u32(asm_buf, 0xcb040000U | (rn << 5) | tmp);                 /* sub Xtmp, Xrn, X4      */
                    g_ca_emit_u32(asm_buf, 0xd350fc00U | (tmp << 5) | tmp);                /* lsr Xtmp, Xtmp, #16    */
                    g_ca_emit_u32(asm_buf, 0xb5000000U | (7U << 5) | tmp);                 /* cbnz Xtmp, +28 (hw)    */
                    g_ca_emit_u32(asm_buf, 0xd5033bbfU);                                   /* dmb ish (Release)      */
                    g_ca_emit_u32(asm_buf, ((size & 3U) << 30) | 0x39400000U | (rn << 5) | tmp); /* ldr{h} tmp, [Xrn] */
                    g_ca_emit_u32(asm_buf, ((size & 3U) << 30) | 0x39000000U | (rn << 5) | rs);  /* str{h} Rs,  [Xrn] */
                    g_ca_emit_u32(asm_buf, ((size == 3U) ? 0xaa0003e0U : 0x2a0003e0U) | (tmp << 16) | rt); /* mov Rt, tmp */
                    g_ca_emit_u32(asm_buf, 0xd5033bbfU);                                   /* dmb ish (Acquire)      */
                    g_ca_emit_u32(asm_buf, 0x14000002U);                                   /* b +8 (skip hw swpal)   */
                    g_ca_emit_u32(asm_buf, orig_insn);                                     /* swpal{h} Rs, Rt, [Xrn] */
                }
                atomic_fetch_add_explicit(&g_align_jit_emitted, 1ULL, memory_order_relaxed);
                return;
            }
        }
    }

    g_ca_emit_u32(asm_buf, orig_insn);
}

static void bo6_emit_lse_atomic_hook(void *asm_buf, uint32_t size,
                                     uint32_t rs, uint32_t is_swp,
                                     uint32_t opc, uint32_t rn, uint32_t rt)
{
    uint64_t ret_va = (uint64_t)(uintptr_t)__builtin_return_address(0);
    bo6_emit_lse_atomic_impl(asm_buf, size, rs, is_swp, opc, rn, rt, ret_va);
}

static int my_framework_init(uint32_t mach_thread, void *params)
{
    /* Tier A (ABI-independent): Wine ARM64EC ntdll.dll is already mapped
       before CrossArchitecture framework_init executes. */
    try_patch_ntdll_null_ctx();

    if (!g_is_gptk4b4 || !params) {
        return g_orig_framework_init(mach_thread, params);
    }

    /* Tier B (strictly gated on SIL_BO6_CA_ABI=gptk4b4) */
    void **slots = (void **)params;
#ifdef SIL_BO6_EMBEDDED_OODLE
    if (slots[7] && !g_bo6_ec_bitmap) {
        g_bo6_ec_bitmap = (uint64_t *)slots[7];
    }
#endif
    if ((g_bo6_sp_align_enabled || g_fs_promote_enabled) &&
        g_orig_perm_query && g_orig_perm_mprotect) {
        slots[4] = (void *)&bo6_perm_query_neon_save;
        slots[5] = (void *)&bo6_perm_mprotect_neon_save;
    }
    if (g_bo6_sp_align_enabled && slots[4] == (void *)&bo6_perm_query_neon_save) {
        init_sp_pad_page();
        if (g_bo6_sp_pad_page && slots[0] && slots[8]) {
            g_bo6_orig_boundary = slots[0];
            g_bo6_orig_boundary_live = slots[8];
            slots[0] = (void *)&bo6_host_boundary_enter;
            slots[8] = (void *)&bo6_host_boundary_enter_live;
            if (g_perm_tracker_add) {
                g_perm_tracker_add((uint64_t)(uintptr_t)g_bo6_sp_pad_page, 0x1000ULL, 0x20U);
            }
            fprintf(stderr, "[bo6-ca] enabled universal ARM64EC SP-alignment boundary (pad=%p, fs_promote=%d)\n",
                    g_bo6_sp_pad_page, g_fs_promote_enabled);
            fflush(stderr);
        }
    } else if (g_fs_promote_enabled && slots[4] == (void *)&bo6_perm_query_neon_save) {
        fprintf(stderr, "[bo6-ca] enabled 16KB false-sharing promotion & pre-JIT shadow PE redirect\n");
        fflush(stderr);
    }

    /* Tier B.5: CrossArch slots[1] (_syscall_handler) direct fast-path (SIL_CROSSARCH_SYSCALL_FAST=1).
     * Verifies exact libcrossarchitecture.so:_syscall_handler 4-word prologue:
     *   0xaa0103e3: mov x3, x1
     *   0xf94bc657: ldr x23, [x18, #0x1788]
     *   0xf94026f1: ldr x17, [x23, #0x48]
     *   0x3dc00220: ldr q0,  [x17] */
    if (g_syscall_fast_enabled && !atomic_load_explicit(&g_syscall_fast_armed, memory_order_acquire) &&
        slots[1] != NULL && g_bo6_syscall_x86_resume != NULL &&
        ((g_ntqit_fast_enabled && g_ntqit_pe_ssn_verified) || g_async_key_guard_enabled)) {
        uint32_t sh_pro[4] = {0, 0, 0, 0};
        if (safe_read((uint64_t)(uintptr_t)slots[1], sh_pro, sizeof(sh_pro)) &&
            sh_pro[0] == 0xaa0103e3U && sh_pro[1] == 0xf94bc657U &&
            sh_pro[2] == 0xf94026f1U && sh_pro[3] == 0x3dc00220U) {
            g_bo6_orig_syscall_handler = slots[1];
            uint32_t qit_ssn = (g_ntqit_fast_enabled && g_ntqit_pe_ssn_verified) ? g_ntqit_unix_ssn : 0U;
            uint32_t ak_ssn  = g_async_key_guard_enabled
                ? atomic_load_explicit(&g_w32_asynckey_ssn, memory_order_seq_cst) : 0U;
            __atomic_store_n(&g_bo6_fast_ssn_ntqit, qit_ssn, __ATOMIC_RELEASE);
            __atomic_store_n(&g_bo6_fast_ssn_asynckey, ak_ssn, __ATOMIC_RELEASE);
            atomic_thread_fence(memory_order_release);
            slots[1] = (void *)&bo6_syscall_handler_tramp;
            atomic_store_explicit(&g_syscall_fast_armed, 1, memory_order_seq_cst);
            if (g_async_key_guard_enabled) {
                uint32_t ak_late = atomic_load_explicit(&g_w32_asynckey_ssn, memory_order_seq_cst);
                if (ak_late != 0U && ak_late != ak_ssn) {
                    ak_ssn = ak_late;
                    __atomic_store_n(&g_bo6_fast_ssn_asynckey, ak_ssn, __ATOMIC_RELEASE);
                }
            }
            fprintf(stderr, "[bo6-ca] enabled CrossArch direct syscall fast-path (ntqit_ssn=0x%x, asynckey_ssn=0x%x)\n",
                    qit_ssn, ak_ssn);
            fflush(stderr);
        }
    }

    int ss_patched = 0;
    if (g_align_jit_enabled && g_cafw_base && !g_align_jit_patched) {
        uint32_t lse_orig[4] = {0};
        uint32_t u32_orig[3] = {0};
        uint32_t bl_orig = 0;
        if (safe_read(g_cafw_base + CAFW_OFF_EMIT_LSE_ATOMIC, lse_orig, sizeof(lse_orig)) &&
            safe_read(g_cafw_base + CAFW_OFF_EMIT_U32, u32_orig, sizeof(u32_orig)) &&
            safe_read(g_cafw_base + CAFW_OFF_XCHG_SWP_BL, &bl_orig, sizeof(bl_orig)) &&
            lse_orig[0] == 0xd503237fU && lse_orig[1] == 0xa9bf7bfdU &&
            lse_orig[2] == 0x910003fdU && lse_orig[3] == 0x7100fc5fU &&
            u32_orig[0] == 0xd503237fU && u32_orig[1] == 0xa9be4ff4U &&
            u32_orig[2] == 0xa9017bfdU && bl_orig == 0x97ff66dfU) {
            g_ca_emit_u32 = (ca_emit_u32_fn)(uintptr_t)(g_cafw_base + CAFW_OFF_EMIT_U32);
            uint32_t detour[4];
            detour[0] = 0x58000050U; /* ldr x16, .+8 */
            detour[1] = 0xD61F0200U; /* br x16 */
            uint64_t hook_va = (uint64_t)(uintptr_t)&bo6_emit_lse_atomic_hook;
            memcpy(&detour[2], &hook_va, 8);
            if (patch_bytes(g_cafw_base + CAFW_OFF_EMIT_LSE_ATOMIC,
                            (const uint8_t *)detour, sizeof(detour), 1) == BO6_PATCH_OK) {
                g_align_jit_patched = 1;
                fprintf(stderr, "[bo6-ca] enabled JIT LSE2 unaligned-stack SWPAL fast-path (XCHG [RSP])\n");
                fflush(stderr);
            } else {
                g_ca_emit_u32 = NULL;
            }
        }
    }
    if ((g_bink_jit_enabled || g_oodle_jit_enabled) && g_cafw_base && !g_decode_insn_patched) {
        uint32_t dec_orig[4] = {0};
        if (safe_read(g_cafw_base + CAFW_OFF_DECODE_INSN, dec_orig, sizeof(dec_orig)) &&
            dec_orig[0] == 0xd503237fU && dec_orig[1] == 0xd10243ffU &&
            dec_orig[2] == 0xa9036ffcU && dec_orig[3] == 0xa90467faU) {
            g_bo6_decode_insn_resume = g_cafw_base + CAFW_OFF_DECODE_INSN + 16ULL;
            atomic_thread_fence(memory_order_release);
            uint32_t detour[4];
            detour[0] = 0x58000050U; /* ldr x16, .+8 */
            detour[1] = 0xD61F0200U; /* br x16 */
            uint64_t hook_va = (uint64_t)(uintptr_t)&bo6_decode_insn_tramp;
            memcpy(&detour[2], &hook_va, 8);
            if (patch_bytes(g_cafw_base + CAFW_OFF_DECODE_INSN,
                            (const uint8_t *)detour, sizeof(detour), 1) == BO6_PATCH_OK) {
                g_decode_insn_patched = 1;
                fprintf(stderr, "[bo6-ca] hooked CrossArch decode_insn for zero-write JIT (%s%s%s)\n",
                        g_bink_jit_enabled ? "Bink2" : "",
                        (g_bink_jit_enabled && g_oodle_jit_enabled) ? "+" : "",
                        g_oodle_jit_enabled ? "Oodle-ARM64" : "");
                fflush(stderr);
            } else {
                g_bo6_decode_insn_resume = 0;
            }
        }
    }
    if (g_ss_enabled && g_cafw_base && g_ss_got_hooked && !g_bo6_ss_ready) {
        uint32_t orig_toggle = 0, sig_init = 0, sig_xlate = 0, dec_orig = 0, is32_orig = 0;
        uint32_t gen_orig[4] = {0};
        if (safe_read(g_cafw_base + CAFW_OFF_TOGGLE_SS, &orig_toggle, 4) &&
            safe_read(g_cafw_base + CAFW_OFF_INIT_SS_CACHE, &sig_init, 4) &&
            safe_read(g_cafw_base + CAFW_OFF_TRANSLATE_LOOKUP, &sig_xlate, 4) &&
            safe_read(g_cafw_base + CAFW_OFF_JIT_DEC_MODE, &dec_orig, 4) &&
            safe_read(g_cafw_base + CAFW_OFF_DEC_IS32_CSET, &is32_orig, 4) &&
            safe_read(g_cafw_base + CAFW_OFF_JIT_GEN_MODE, gen_orig, 16) &&
            orig_toggle == ARM64_INSN_RET &&
            sig_init == 0xb0000388U &&
            sig_xlate == 0xb4000501U &&
            dec_orig == 0x12001ee5U &&
            is32_orig == 0x1a9f17e8U &&
            gen_orig[0] == 0xf90127e8U && gen_orig[1] == 0xf9012be8U &&
            gen_orig[2] == 0x390963f7U && gen_orig[3] == 0x390967ffU) {
            uint32_t brk_insn = ARM64_INSN_BRK_TOGGLE_SS;
            uint32_t dec_new  = 0x0b0602e5U;
            uint32_t is32_new = 0x52800008U;
            uint32_t gen_new[4] = {
                0xa90022c8U,
                0xb9404be8U,
                0x0b0802f7U,
                0x790022d7U
            };
            if (patch_bytes(g_cafw_base + CAFW_OFF_TOGGLE_SS, (const uint8_t *)&brk_insn, 4, 1) == BO6_PATCH_OK) {
                if (patch_bytes(g_cafw_base + CAFW_OFF_JIT_DEC_MODE, (const uint8_t *)&dec_new, 4, 1) == BO6_PATCH_OK) {
                    if (patch_bytes(g_cafw_base + CAFW_OFF_DEC_IS32_CSET, (const uint8_t *)&is32_new, 4, 1) == BO6_PATCH_OK) {
                        if (patch_bytes(g_cafw_base + CAFW_OFF_JIT_GEN_MODE, (const uint8_t *)gen_new, 16, 1) == BO6_PATCH_OK) {
                            g_init_ss_cache = (init_ss_cache_fn)(uintptr_t)(g_cafw_base + CAFW_OFF_INIT_SS_CACHE);
                            g_translate_or_lookup = (translate_or_lookup_fn)(uintptr_t)(g_cafw_base + CAFW_OFF_TRANSLATE_LOOKUP);
                            ss_patched = 1;
                        } else {
                            if (patch_bytes(g_cafw_base + CAFW_OFF_DEC_IS32_CSET, (const uint8_t *)&is32_orig, 4, 1) != BO6_PATCH_OK ||
                                patch_bytes(g_cafw_base + CAFW_OFF_JIT_DEC_MODE, (const uint8_t *)&dec_orig, 4, 1) != BO6_PATCH_OK ||
                                patch_bytes(g_cafw_base + CAFW_OFF_TOGGLE_SS, (const uint8_t *)&orig_toggle, 4, 1) != BO6_PATCH_OK) {
                                bo6_patch_fatal_abort("failed to roll back single-step patches after JIT_GEN_MODE failure",
                                                      g_cafw_base + CAFW_OFF_JIT_GEN_MODE, KERN_FAILURE);
                            }
                        }
                    } else {
                        if (patch_bytes(g_cafw_base + CAFW_OFF_JIT_DEC_MODE, (const uint8_t *)&dec_orig, 4, 1) != BO6_PATCH_OK ||
                            patch_bytes(g_cafw_base + CAFW_OFF_TOGGLE_SS, (const uint8_t *)&orig_toggle, 4, 1) != BO6_PATCH_OK) {
                            bo6_patch_fatal_abort("failed to roll back single-step patches after DEC_IS32_CSET failure",
                                                  g_cafw_base + CAFW_OFF_DEC_IS32_CSET, KERN_FAILURE);
                        }
                    }
                } else {
                    if (patch_bytes(g_cafw_base + CAFW_OFF_TOGGLE_SS, (const uint8_t *)&orig_toggle, 4, 1) != BO6_PATCH_OK) {
                        bo6_patch_fatal_abort("failed to roll back TOGGLE_SS patch after JIT_DEC_MODE failure",
                                              g_cafw_base + CAFW_OFF_JIT_DEC_MODE, KERN_FAILURE);
                    }
                }
            }
        }
    }

    int rc = g_orig_framework_init(mach_thread, params);

    if (ss_patched && g_init_ss_cache && g_translate_or_lookup) {
        g_init_ss_cache();
        void *ss_hdr = *(void * const *)(uintptr_t)(g_cafw_base + CAFW_OFF_SS_CACHE_HDR_PTR);
        void *nm_hdr = *(void * const *)(uintptr_t)(g_cafw_base + CAFW_OFF_NORM_CACHE_HDR_PTR);
        if (ss_hdr && nm_hdr) {
            g_bo6_ss_cache_hdr = ss_hdr;
            g_bo6_norm_cache_hdr = nm_hdr;
            g_bo6_ss_ready = 1;
            fprintf(stderr, "[bo6-ca] enabled genuine x86-64 RFLAGS.TF single-step support\n");
            fflush(stderr);
        }
    }
#ifdef SIL_BO6_EMBEDDED_OODLE
    if (g_oodle_jit_enabled && g_decode_insn_patched) {
        oodle_jit_arm_ec_and_scan();
    }
#endif
    return rc;
}

/* --- Tier A.5b: Lock-free ARM64 unaligned atomic fast-path (SIL_CROSSARCH_ALIGN_FAST=1) ---
 * On Apple Silicon (ARMv8.4 FEAT_LSE2), x86-64 LOCK atomics or acquire/release accesses that
 * straddle a 16-byte boundary raise SIGBUS alignment data abort (ESR & 0xF800003F == 0x90000021).
 * Stock libcrossarchitecture.so routes every hit through determine_action() + mach_vm_region +
 * convert_to_x86_context() + try_emulate_unaligned_x86_atomic() + mach_vm_region +
 * convert_to_arm_context() (~50-60 us each, throttling IW8.5/Vanguard Zombies to ~9 FPS).
 * Directly emulating single-instruction ARM64 LSE/LDAR/STLR/LDAPR atomics in my_determine_action()
 * under libcrossarchitecture.so's own unaligned unfair lock and returning action=4 (immediate
 * sigreturn) cuts per-fault latency by >10x with zero Mach traps on warm heap pages. */
static int align_page_is_safe(uint64_t pg, int need_write)
{
    /* Always consult CrossArch's lock-free userspace permission_tracker first so we
     * never bypass W^X on executable pages. Only consult the verified-RW page cache
     * when CrossArch's live permission_tracker confirms the page is currently RW & !X
     * (pr.prot == 3), guaranteeing 100% crash-safety against raw mprotect/munmap/VirtualFree
     * while eliminating per-fault mach_vm_region() Mach traps on hot RW pages. */
    int perm_verified_rw = 0;
    if (g_orig_perm_query) {
        PermResult pr;
        memset(&pr, 0, sizeof(pr));
        bo6_call_orig_perm_query(g_orig_perm_query, pg, 0, &pr);
        if (pr.valid && (pr.prot & 4U)) {
            return 0; /* Never bypass W^X on executable pages */
        }
        perm_verified_rw = (pr.valid && pr.prot == 3U) ? 1 : 0;
    }

    uint64_t cur_gen = atomic_load_explicit(&g_bo6_align_rw_cache_gen, memory_order_acquire);
    uint32_t slot = (uint32_t)((pg >> 12) & (ALIGN_RW_CACHE_SLOTS - 1U));
    AlignRwCacheEntry *ent = &g_align_rw_cache[slot];
    if (perm_verified_rw) {
        uint64_t pf1 = atomic_load_explicit(&ent->page_flag, memory_order_acquire);
        if (pf1 == (pg | 1ULL)) {
            uint64_t egen = atomic_load_explicit(&ent->gen, memory_order_relaxed);
            uint64_t eexp = atomic_load_explicit(&ent->expires_ns, memory_order_relaxed);
            atomic_thread_fence(memory_order_acquire);
            uint64_t pf2 = atomic_load_explicit(&ent->page_flag, memory_order_relaxed);
            if (pf2 == pf1 && egen == cur_gen && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < eexp) {
                return 1;
            }
        }
    }

    mach_vm_address_t qaddr = pg;
    mach_vm_size_t qsz = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t obj = MACH_PORT_NULL;
    kern_return_t rkr = mach_vm_region(mach_task_self(), &qaddr, &qsz, VM_REGION_BASIC_INFO_64,
                                       (vm_region_info_t)&info, &cnt, &obj);
    if (obj != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), obj);
    if (rkr != KERN_SUCCESS) {
        return 0;
    }
    if (qaddr > pg || pg >= qaddr + qsz) return 0;
    if ((info.protection & VM_PROT_EXECUTE) != 0) return 0;
    if ((info.protection & VM_PROT_READ) == 0) return 0;
    if (need_write && (info.protection & VM_PROT_WRITE) == 0) return 0;

    if (perm_verified_rw && (info.protection & VM_PROT_WRITE) != 0 &&
        atomic_load_explicit(&g_bo6_align_rw_cache_gen, memory_order_acquire) == cur_gen) {
        atomic_store_explicit(&ent->page_flag, 0ULL, memory_order_release);
        atomic_store_explicit(&ent->gen, cur_gen, memory_order_relaxed);
        atomic_store_explicit(&ent->expires_ns,
                              clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + ALIGN_RW_CACHE_TTL_NS,
                              memory_order_relaxed);
        atomic_store_explicit(&ent->page_flag, pg | 1ULL, memory_order_release);
    }
    return 1;
}

static inline uint64_t arm64_read_gpr(const uint64_t *ss, uint32_t reg)
{
    return (reg == 31U) ? 0ULL : ss[reg];
}

static inline void arm64_write_gpr(uint64_t *ss, uint32_t reg, uint64_t val)
{
    if (reg < 31U) ss[reg] = val;
}

static int bo6_try_fast_unaligned_atomic(uint64_t *ss, uint64_t far, uint32_t esr)
{
    if ((esr & 0xF800003FU) != 0x90000021U) return 0;
    uint64_t raw_pc = ss[32];
    uint64_t arm_pc = raw_pc & 0x0000FFFFFFFFFFFFULL;
    if (arm_pc < 0x10000ULL || arm_pc >= 0x7FFFFFFFFFFFULL || (arm_pc & 3ULL) != 0ULL) {
        return 0;
    }
    uint32_t insn = 0;
    if (!safe_read(arm_pc, &insn, sizeof(insn))) {
        return 0;
    }

    enum {
        AF_NONE = 0,
        AF_CAS,
        AF_CASP,
        AF_LDOP,
        AF_LDAR,
        AF_STLR
    } kind = AF_NONE;

    uint32_t size = 0;
    uint32_t rn = (insn >> 5) & 31U;
    uint32_t rt = insn & 31U;
    uint32_t rs = (insn >> 16) & 31U;
    uint32_t op4 = 0;
    int need_write = 1;

    if ((insn & 0x3FA07C00U) == 0x08A07C00U) {
        /* CAS / CASA / CASL / CASAL */
        size = 1U << (insn >> 30);
        kind = AF_CAS;
    } else if ((insn & 0xBFA07C00U) == 0x08207C00U) {
        /* CASP / CASPA / CASPL / CASPAL (2x32=8B or 2x64=16B) */
        if ((rs & 1U) != 0U || (rt & 1U) != 0U || rs >= 30U || rt >= 30U) return 0;
        size = ((insn >> 30) & 1U) ? 16U : 8U;
        kind = AF_CASP;
    } else if ((insn & 0x3FFFFC00U) == 0x08DFFC00U || (insn & 0x3FFFFC00U) == 0x38BFC000U) {
        /* LDAR / LDAPR (must precede AF_LDOP: LDAPR bits [29:24,21,11:10] match 0x38200000 with op4=0xC!) */
        size = 1U << (insn >> 30);
        kind = AF_LDAR;
        need_write = 0;
    } else if ((insn & 0x3FFFFC00U) == 0x089FFC00U) {
        /* STLR */
        size = 1U << (insn >> 30);
        kind = AF_STLR;
    } else if ((insn & 0x3F200C00U) == 0x38200000U && ((insn >> 12) & 0xFU) <= 8U) {
        /* LDADD / LDCLR / LDEOR / LDSET / LDSMAX / LDSMIN / LDUMAX / LDUMIN / SWP */
        op4 = (insn >> 12) & 0xFU;
        size = 1U << (insn >> 30);
        kind = AF_LDOP;
    } else {
        if (g_debug_enabled && atomic_fetch_add_explicit(&g_align_miss_logged, 1U, memory_order_relaxed) < 12U) {
            char buf[160];
            int l = snprintf(buf, sizeof(buf),
                "[bo6-ca] unaligned align-abort fallback pc=0x%llx insn=0x%08x far=0x%llx esr=0x%08x\n",
                (unsigned long long)arm_pc, insn, (unsigned long long)far, esr);
            if (l > 0 && (size_t)l < sizeof(buf)) (void)write(STDERR_FILENO, buf, (size_t)l);
        }
        return 0;
    }

    if (size < 2U) return 0;
    uint64_t addr = (rn == 31U) ? ss[31] : ss[rn];
    if (addr < 0x10000ULL || addr + (uint64_t)size < addr || addr + (uint64_t)size > 0x7FFFFFFFFFFFULL) {
        return 0;
    }
    if (far < addr || far >= addr + (uint64_t)size) {
        return 0;
    }
    uint64_t pg0 = addr & ~0xFFFULL;
    uint64_t pg1 = (addr + (uint64_t)size - 1ULL) & ~0xFFFULL;
    if (!align_page_is_safe(pg0, need_write)) return 0;
    if (pg1 != pg0 && !align_page_is_safe(pg1, need_write)) return 0;

    uint64_t mask = (size >= 8U) ? ~0ULL : ((1ULL << (size * 8U)) - 1ULL);
    os_unfair_lock *lk = g_libca_unaligned_lock ? g_libca_unaligned_lock : &g_align_fallback_lock;
    os_unfair_lock_lock(lk);

    if (kind == AF_CAS) {
        uint64_t oldv = 0;
        memcpy(&oldv, (const void *)(uintptr_t)addr, size);
        oldv &= mask;
        uint64_t cmpv = arm64_read_gpr(ss, rs) & mask;
        if (oldv == cmpv) {
            uint64_t newv = arm64_read_gpr(ss, rt) & mask;
            memcpy((void *)(uintptr_t)addr, &newv, size);
        }
        __atomic_thread_fence(__ATOMIC_SEQ_CST);
        os_unfair_lock_unlock(lk);
        arm64_write_gpr(ss, rs, oldv);
    } else if (kind == AF_CASP) {
        if (size == 8U) {
            uint32_t mem_pair[2] = {0, 0};
            memcpy(mem_pair, (const void *)(uintptr_t)addr, 8);
            uint32_t cmp0 = (uint32_t)arm64_read_gpr(ss, rs);
            uint32_t cmp1 = (uint32_t)arm64_read_gpr(ss, rs + 1U);
            if (mem_pair[0] == cmp0 && mem_pair[1] == cmp1) {
                uint32_t new_pair[2] = {
                    (uint32_t)arm64_read_gpr(ss, rt),
                    (uint32_t)arm64_read_gpr(ss, rt + 1U)
                };
                memcpy((void *)(uintptr_t)addr, new_pair, 8);
            }
            __atomic_thread_fence(__ATOMIC_SEQ_CST);
            os_unfair_lock_unlock(lk);
            arm64_write_gpr(ss, rs, (uint64_t)mem_pair[0]);
            arm64_write_gpr(ss, rs + 1U, (uint64_t)mem_pair[1]);
        } else {
            uint64_t mem_pair[2] = {0, 0};
            memcpy(mem_pair, (const void *)(uintptr_t)addr, 16);
            uint64_t cmp0 = arm64_read_gpr(ss, rs);
            uint64_t cmp1 = arm64_read_gpr(ss, rs + 1U);
            if (mem_pair[0] == cmp0 && mem_pair[1] == cmp1) {
                uint64_t new_pair[2] = {
                    arm64_read_gpr(ss, rt),
                    arm64_read_gpr(ss, rt + 1U)
                };
                memcpy((void *)(uintptr_t)addr, new_pair, 16);
            }
            __atomic_thread_fence(__ATOMIC_SEQ_CST);
            os_unfair_lock_unlock(lk);
            arm64_write_gpr(ss, rs, mem_pair[0]);
            arm64_write_gpr(ss, rs + 1U, mem_pair[1]);
        }
    } else if (kind == AF_LDOP) {
        uint64_t oldv = 0;
        memcpy(&oldv, (const void *)(uintptr_t)addr, size);
        oldv &= mask;
        uint64_t srcv = arm64_read_gpr(ss, rs) & mask;
        uint64_t res = oldv;
        switch (op4) {
            case 0U: res = (oldv + srcv) & mask; break;               /* LDADD */
            case 1U: res = (oldv & ~srcv) & mask; break;              /* LDCLR */
            case 2U: res = (oldv ^ srcv) & mask; break;               /* LDEOR */
            case 3U: res = (oldv | srcv) & mask; break;               /* LDSET */
            case 4U: {                                                 /* LDSMAX */
                int64_t a = (size == 2U) ? (int64_t)(int16_t)oldv : (size == 4U) ? (int64_t)(int32_t)oldv : (int64_t)oldv;
                int64_t b = (size == 2U) ? (int64_t)(int16_t)srcv : (size == 4U) ? (int64_t)(int32_t)srcv : (int64_t)srcv;
                res = ((a >= b) ? oldv : srcv) & mask;
                break;
            }
            case 5U: {                                                 /* LDSMIN */
                int64_t a = (size == 2U) ? (int64_t)(int16_t)oldv : (size == 4U) ? (int64_t)(int32_t)oldv : (int64_t)oldv;
                int64_t b = (size == 2U) ? (int64_t)(int16_t)srcv : (size == 4U) ? (int64_t)(int32_t)srcv : (int64_t)srcv;
                res = ((a <= b) ? oldv : srcv) & mask;
                break;
            }
            case 6U: res = ((oldv >= srcv) ? oldv : srcv) & mask; break; /* LDUMAX */
            case 7U: res = ((oldv <= srcv) ? oldv : srcv) & mask; break; /* LDUMIN */
            case 8U: res = srcv; break;                                /* SWP */
            default: break;
        }
        memcpy((void *)(uintptr_t)addr, &res, size);
        __atomic_thread_fence(__ATOMIC_SEQ_CST);
        os_unfair_lock_unlock(lk);
        arm64_write_gpr(ss, rt, oldv);
    } else if (kind == AF_LDAR) {
        uint64_t oldv = 0;
        memcpy(&oldv, (const void *)(uintptr_t)addr, size);
        oldv &= mask;
        __atomic_thread_fence(__ATOMIC_SEQ_CST);
        os_unfair_lock_unlock(lk);
        arm64_write_gpr(ss, rt, oldv);
    } else { /* AF_STLR */
        uint64_t val = arm64_read_gpr(ss, rt) & mask;
        memcpy((void *)(uintptr_t)addr, &val, size);
        __atomic_thread_fence(__ATOMIC_SEQ_CST);
        os_unfair_lock_unlock(lk);
    }

    ss[32] = (raw_pc & 0xFFFF000000000000ULL) | ((arm_pc + 4ULL) & 0x0000FFFFFFFFFFFFULL);
    uint64_t hits = atomic_fetch_add_explicit(&g_bo6_align_fast_hits, 1ULL, memory_order_relaxed) + 1ULL;
    if (g_debug_enabled) {
        static _Atomic uint64_t seen_pcs[12];
        int found = 0;
        for (int s = 0; s < 12; s++) {
            uint64_t v = atomic_load_explicit(&seen_pcs[s], memory_order_relaxed);
            if (v == arm_pc) { found = 1; break; }
            if (v == 0ULL) {
                if (atomic_compare_exchange_strong_explicit(&seen_pcs[s], &v, arm_pc,
                        memory_order_acq_rel, memory_order_relaxed)) {
                    char buf[220];
                    int l = snprintf(buf, sizeof(buf),
                        "[bo6-ca] align-site #%d pc=0x%llx insn=0x%08x sz=%u far=0x%llx(+%u) x4=0x%llx sp=0x%llx\n",
                        s, (unsigned long long)arm_pc, insn, size,
                        (unsigned long long)far, (unsigned)(far & 15ULL),
                        (unsigned long long)ss[4], (unsigned long long)ss[31]);
                    if (l > 0 && (size_t)l < sizeof(buf)) (void)write(STDERR_FILENO, buf, (size_t)l);
                }
                found = 1;
                break;
            }
        }
        (void)found;
    }
    if (hits == 1ULL) {
        char buf[160];
        int l = snprintf(buf, sizeof(buf),
            "[bo6-ca] accelerated unaligned ARM64 atomic fast-path (first insn=0x%08x size=%u lock=%s)\n",
            insn, size, g_libca_unaligned_lock ? "libca" : "local");
        if (l > 0 && (size_t)l < sizeof(buf)) (void)write(STDERR_FILENO, buf, (size_t)l);
    } else if (g_debug_enabled && (hits & 0xFFFULL) == 0ULL) {
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        uint64_t prev_ns = atomic_load_explicit(&g_align_last_log_ns, memory_order_relaxed);
        if (now > prev_ns && (now - prev_ns) >= 2000000000ULL &&
            atomic_compare_exchange_weak_explicit(&g_align_last_log_ns, &prev_ns, now,
                                                  memory_order_relaxed, memory_order_relaxed)) {
            uint64_t prev_cnt = atomic_exchange_explicit(&g_align_prev_logged, hits, memory_order_relaxed);
            char buf[160];
            int l = snprintf(buf, sizeof(buf),
                "[bo6-ca] unaligned atomic fast-path stats: +%llu hits (total=%llu)\n",
                (unsigned long long)(hits - prev_cnt), (unsigned long long)hits);
            if (l > 0 && (size_t)l < sizeof(buf)) (void)write(STDERR_FILENO, buf, (size_t)l);
        }
    }
    return 1;
}

/* --- Tier A.5: Passive determine_action() GOT hook --- */
static int my_determine_action(uint32_t mach_thread, void *ca_ctx, void *exc_info)
{
    uint32_t pre_kind = exc_info ? *(const uint32_t *)exc_info : 0;
    if (g_align_fast_enabled && pre_kind == 1 && exc_info) {
        uint64_t *ss = *(uint64_t * const *)((const uint8_t *)exc_info + 0x18);
        if (ss) {
            uint32_t esr = *(const uint32_t *)((const uint8_t *)ss - 0x08);
            if ((esr & 0xF800003FU) == 0x90000021U) {
                uint64_t pre_far_a = *(const uint64_t *)((const uint8_t *)exc_info + 16);
                if (bo6_try_fast_unaligned_atomic(ss, pre_far_a, esr)) {
                    return 4;
                }
            }
        }
    }
    if (g_bo6_ss_ready && pre_kind == 6 && ca_ctx && exc_info) {
        uint64_t *ss = NULL;
        uint64_t arm_pc = get_exc_arm_pc(exc_info, &ss);
        uint32_t insn = 0;
        if (arm_pc && ss && safe_read(arm_pc, &insn, 4) &&
            insn == ARM64_INSN_BRK_TOGGLE_SS && (arm_pc & 0x3fffULL) == (CAFW_OFF_TOGGLE_SS & 0x3fffULL)) {
            uint8_t new_ss = (ss[17] & 0x10ULL) ? 1 : 0;
            uint64_t next_x86_rip = ss[28];
            sync_ca_single_step_mode(ca_ctx, ss, new_ss);
            if (new_ss) {
                uint64_t next_arm = g_translate_or_lookup(mach_thread, next_x86_rip, 1);
                if (next_arm) {
                    ss[32] = next_arm;
                    return 4;
                }
            } else {
                ss[32] = ss[30] & 0x0000FFFFFFFFFFFFULL;
                return 4;
            }
        }
    }
    uint64_t pre_acc = exc_info ? *(const uint64_t *)((const uint8_t *)exc_info + 8) : 0;
    uint64_t pre_far = exc_info ? *(const uint64_t *)((const uint8_t *)exc_info + 16) : 0;
    int action = g_orig_determine_action(mach_thread, ca_ctx, exc_info);
    if (g_fs_promote_enabled && action == 3 && pre_kind == 1 && pre_acc == 2) {
        fs_record_write_fault(pre_far);
    }
    if (action != 1 || !exc_info || !g_orig_convert_to_x86 || !g_orig_convert_to_arm) {
        return action;
    }

    uint32_t kind = *(const uint32_t *)exc_info;
    if (kind != 2 && kind != 3 && kind != 6) {
        return action;
    }
    if (g_bo6_ss_ready && kind == 6) {
        uint64_t arm_pc = get_exc_arm_pc(exc_info, NULL);
        uint32_t insn = 0;
        if (arm_pc && safe_read(arm_pc, &insn, 4) &&
            (insn == ARM64_INSN_BRK_SS || insn == ARM64_INSN_BRK_SS_REP)) {
            return action;
        }
    }

    uint8_t x86_ctx[0x480] __attribute__((aligned(16)));
    memset(x86_ctx, 0, sizeof(x86_ctx));
    g_orig_convert_to_x86(mach_thread, ca_ctx, exc_info, x86_ctx);

    uint32_t x86_exc = 0;
    uint64_t rip = 0;
    memcpy(&x86_exc, x86_ctx + 0x00, 4);
    memcpy(&rip, x86_ctx + 0x98, 8);
    if (rip < 0x10000ULL || rip >= 0x7fffffffffffULL) {
        return action;
    }

    uint8_t code[16];
    if (!safe_read(rip, code, sizeof(code))) {
        return action;
    }

    if (kind == 2 || kind == 6) {
        int is_ring0 = 0;
        int dr_len = emulate_dr_or_ring0_insn(code, (int)sizeof(code), x86_ctx,
                                              g_dr_emul_enabled, g_ring0_emul_enabled, &is_ring0);
        if (dr_len > 0) {
            rip += (uint64_t)dr_len;
            memcpy(x86_ctx + 0x98, &rip, 8);
            g_orig_convert_to_arm(mach_thread, ca_ctx, x86_ctx, exc_info);
            if (is_ring0) {
                if (atomic_fetch_add(&g_bo6_ring0_emul_hits, 1ULL) == 0ULL) {
                    static const char msg[] = "[bo6-ca] handled CrossArch ring-0 CR/CLI/STI fast-path cleanly\n";
                    (void)write(STDERR_FILENO, msg, sizeof(msg) - 1);
                }
            } else {
                if (atomic_fetch_add(&g_bo6_dr_emul_hits, 1ULL) == 0ULL) {
                    static const char msg[] = "[bo6-ca] handled CrossArch MOV DR0..DR7 fast-path cleanly\n";
                    (void)write(STDERR_FILENO, msg, sizeof(msg) - 1);
                }
            }
            return 4;
        }

        int len = decode_hint_nop(code, (int)sizeof(code));
        if (len > 0) {
            rip += (uint64_t)len;
            memcpy(x86_ctx + 0x98, &rip, 8);
            g_orig_convert_to_arm(mach_thread, ca_ctx, x86_ctx, exc_info);
            if (atomic_fetch_add(&g_hint_nop_hits, 1) == 0) {
                static const char msg[] = "[bo6-ca] handled CrossArch HINT_NOP cleanly\n";
                (void)write(STDERR_FILENO, msg, sizeof(msg) - 1);
            }
            return 4;
        }

        if (x86_exc == 2U && rip < 0x600000000000ULL) {
            uint64_t rdi = 0;
            memcpy(&rdi, x86_ctx + 0x38, 8);
            uint64_t real_target = redirect_shadow_pe_to_real(rip, rdi, mach_thread);
            if (real_target) {
                memcpy(x86_ctx + 0x98, &real_target, 8);
                g_orig_convert_to_arm(mach_thread, ca_ctx, x86_ctx, exc_info);
                return 4;
            }
        }
    }
    if (kind == 3 || kind == 6) {
        int op_kind = 0;
        int len = decode_div_idiv(code, (int)sizeof(code), &op_kind);
        if (len > 0) {
            uint64_t rax = 0, rdx = 0;
            memcpy(&rax, x86_ctx + 0x18, 8);
            memcpy(&rdx, x86_ctx + 0x30, 8);
            if (op_kind == 1) {
                rax &= ~0xFFFFULL;
            } else if (op_kind == 2) {
                rax &= ~0xFFFFULL;
                rdx &= ~0xFFFFULL;
            } else {
                rax = 0;
                rdx = 0;
            }
            rip += (uint64_t)len;
            memcpy(x86_ctx + 0x18, &rax, 8);
            memcpy(x86_ctx + 0x30, &rdx, 8);
            memcpy(x86_ctx + 0x98, &rip, 8);
            g_orig_convert_to_arm(mach_thread, ca_ctx, x86_ctx, exc_info);
            if (atomic_fetch_add(&g_div_zero_hits, 1) == 0) {
                static const char msg[] = "[bo6-ca] handled CrossArch DIV/IDIV cleanly\n";
                (void)write(STDERR_FILENO, msg, sizeof(msg) - 1);
            }
            return 4;
        }
    }

    uint64_t rsp = 0;
    memcpy(&rsp, x86_ctx + 0x50, 8);
    log_unhandled_exc(kind, x86_exc, rip, rsp, code);
    return action;
}

/* --- Mach-O symbol lookup & GOT patching --- */
static uint64_t find_macho_sym(const struct mach_header_64 *mh, intptr_t slide, const char *target)
{
    if (!mh || mh->magic != MH_MAGIC_64) return 0;
    const uint8_t *lc_ptr = (const uint8_t *)(mh + 1);
    const struct symtab_command *symtab = NULL;
    uint64_t linkedit_vmaddr = 0, linkedit_fileoff = 0;
    int have_linkedit = 0;

    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)lc_ptr;
        if (lc->cmdsize < sizeof(*lc)) break;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, SEG_LINKEDIT) == 0) {
                linkedit_vmaddr = seg->vmaddr;
                linkedit_fileoff = seg->fileoff;
                have_linkedit = 1;
            }
        } else if (lc->cmd == LC_SYMTAB) {
            symtab = (const struct symtab_command *)lc;
        }
        lc_ptr += lc->cmdsize;
    }
    if (!symtab || !have_linkedit || !symtab->nsyms) return 0;

    uintptr_t linkedit_base = (uintptr_t)((intptr_t)linkedit_vmaddr + slide - (intptr_t)linkedit_fileoff);
    const struct nlist_64 *syms = (const struct nlist_64 *)(linkedit_base + symtab->symoff);
    const char *strs = (const char *)(linkedit_base + symtab->stroff);

    for (uint32_t i = 0; i < symtab->nsyms; i++) {
        uint32_t strx = syms[i].n_un.n_strx;
        if (!strx || strx >= symtab->strsize) continue;
        if ((syms[i].n_type & N_TYPE) != N_SECT) continue;
        if (strcmp(strs + strx, target) == 0) {
            return (uint64_t)((intptr_t)syms[i].n_value + slide);
        }
    }
    return 0;
}

static void try_hook_libca_got(void)
{
    if ((g_ca_hooked && g_fi_hooked && (!g_ss_enabled || g_ss_got_hooked)) || !g_libca_mh ||
        (!g_orig_determine_action && !g_orig_framework_init)) {
        return;
    }

    uint64_t target_addr = g_orig_determine_action ? ((uint64_t)(uintptr_t)g_orig_determine_action & 0x0000FFFFFFFFFFFFULL) : 0;
    uint64_t fi_addr  = g_orig_framework_init ? ((uint64_t)(uintptr_t)g_orig_framework_init & 0x0000FFFFFFFFFFFFULL) : 0;
    uint64_t x86_addr = g_orig_convert_to_x86 ? ((uint64_t)(uintptr_t)g_orig_convert_to_x86 & 0x0000FFFFFFFFFFFFULL) : 0;
    uint64_t arm_addr = g_orig_convert_to_arm ? ((uint64_t)(uintptr_t)g_orig_convert_to_arm & 0x0000FFFFFFFFFFFFULL) : 0;
    uint64_t gpr_addr = g_orig_set_gpr_state  ? ((uint64_t)(uintptr_t)g_orig_set_gpr_state  & 0x0000FFFFFFFFFFFFULL) : 0;
    uint64_t res_addr = g_bo6_orig_x86_resume ? ((uint64_t)(uintptr_t)g_bo6_orig_x86_resume & 0x0000FFFFFFFFFFFFULL) : 0;
    unsigned ss_slots = 0;
    const uint8_t *lc_ptr = (const uint8_t *)(g_libca_mh + 1);

    for (uint32_t i = 0; i < g_libca_mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)lc_ptr;
        if (lc->cmdsize < sizeof(*lc)) break;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            const struct section_64 *sects = (const struct section_64 *)(seg + 1);
            for (uint32_t j = 0; j < seg->nsects; j++) {
                if (strncmp(sects[j].sectname, "__got", 16) != 0 &&
                    strncmp(sects[j].sectname, "__la_symbol_ptr", 16) != 0) {
                    continue;
                }
                uint64_t base = (uint64_t)((intptr_t)sects[j].addr + g_libca_slide);
                uint64_t count = sects[j].size / sizeof(uint64_t);
                for (uint64_t k = 0; k < count; k++) {
                    uint64_t slot_addr = base + k * sizeof(uint64_t);
                    uint64_t val = 0;
                    if (!safe_read(slot_addr, &val, sizeof(val))) continue;
                    uint64_t stripped = val & 0x0000FFFFFFFFFFFFULL;
                    if (!g_ca_hooked && target_addr && stripped == target_addr) {
                        uint64_t repl = (uint64_t)(uintptr_t)&my_determine_action;
                        if (patch_bytes(slot_addr, (const uint8_t *)&repl, sizeof(repl), 0) == BO6_PATCH_OK) {
                            fprintf(stderr, "[bo6-ca] hooked libcrossarchitecture.so determine_action GOT slot\n");
                            fflush(stderr);
                            g_ca_hooked = 1;
                        }
                    } else if (!g_fi_hooked && fi_addr && stripped == fi_addr) {
                        uint64_t repl = (uint64_t)(uintptr_t)&my_framework_init;
                        if (patch_bytes(slot_addr, (const uint8_t *)&repl, sizeof(repl), 0) == BO6_PATCH_OK) {
                            fprintf(stderr, "[bo6-ca] hooked libcrossarchitecture.so framework_init GOT slot\n");
                            fflush(stderr);
                            g_fi_hooked = 1;
                        }
                    } else if (g_ss_enabled && !g_ss_got_hooked && x86_addr && stripped == x86_addr) {
                        uint64_t repl = (uint64_t)(uintptr_t)&my_convert_to_x86;
                        if (patch_bytes(slot_addr, (const uint8_t *)&repl, sizeof(repl), 0) == BO6_PATCH_OK) ss_slots |= 1u;
                    } else if (g_ss_enabled && !g_ss_got_hooked && arm_addr && stripped == arm_addr) {
                        uint64_t repl = (uint64_t)(uintptr_t)&my_convert_to_arm;
                        if (patch_bytes(slot_addr, (const uint8_t *)&repl, sizeof(repl), 0) == BO6_PATCH_OK) ss_slots |= 2u;
                    } else if (g_ss_enabled && !g_ss_got_hooked && gpr_addr && stripped == gpr_addr) {
                        uint64_t repl = (uint64_t)(uintptr_t)&my_set_gpr_state;
                        if (patch_bytes(slot_addr, (const uint8_t *)&repl, sizeof(repl), 0) == BO6_PATCH_OK) ss_slots |= 4u;
                    } else if (g_ss_enabled && !g_ss_got_hooked && res_addr && stripped == res_addr) {
                        uint64_t repl = (uint64_t)(uintptr_t)&bo6_x86_resume_tramp;
                        if (patch_bytes(slot_addr, (const uint8_t *)&repl, sizeof(repl), 0) == BO6_PATCH_OK) ss_slots |= 8u;
                    }
                }
            }
        }
        lc_ptr += lc->cmdsize;
    }
    if (ss_slots == 15u) {
        g_ss_got_hooked = 1;
    }
}

/* --- Tier A.7: D3DMetal Siliconium Metal Reflex JIT v2 ---
 * Implemented by shared clean-room dx12-reflex-sleep.c (-DSIL_BO6_EMBEDDED_REFLEX=1)
 * + dx12-reflex-metal4-arm64.m + bo6-crossarch-tramp.S, linked directly into
 * libbo6-crossarch-arm64.dylib so BO6 preserves Inv #13 (single unified dylib,
 * zero double-hooking) while inheriting full Metal Reflex JIT v2 parity. */

static int is_addr_in_writable_macho_data(const struct mach_header_64 *mh, intptr_t slide,
                                          uint64_t addr, size_t len)
{
    if (!mh || mh->magic != MH_MAGIC_64 || len == 0U || addr + len < addr) return 0;
    const uint8_t *lc_ptr = (const uint8_t *)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)lc_ptr;
        if (lc->cmdsize < sizeof(*lc)) break;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if ((seg->initprot & VM_PROT_WRITE) != 0 && (seg->initprot & VM_PROT_EXECUTE) == 0) {
                uint64_t lo = (uint64_t)((intptr_t)seg->vmaddr + slide);
                uint64_t hi = lo + seg->vmsize;
                if (hi >= lo && addr >= lo && addr + len <= hi) {
                    return 1;
                }
            }
        }
        lc_ptr += lc->cmdsize;
    }
    return 0;
}

static int bl_targets_func(uint64_t bl_pc, uint32_t bl_insn, uint64_t want_target)
{
    if ((bl_insn & 0xFC000000U) != 0x94000000U || !want_target) return 0;
    int32_t imm26 = ((int32_t)(bl_insn << 6)) >> 6;
    uint64_t dst = bl_pc + (uint64_t)((int64_t)imm26 * 4LL);
    uint64_t want = want_target & 0x0000FFFFFFFFFFFFULL;
    if ((dst & 0x0000FFFFFFFFFFFFULL) == want) return 1;
    /* ARM64 Mach-O __stubs: adrp x16, pg; ldr x16, [x16, #off]; br x16 */
    uint32_t st[3];
    if (!safe_read(dst, st, sizeof(st))) return 0;
    if ((st[0] & 0x9F00001FU) != 0x90000010U ||
        (st[1] & 0xFFC003FFU) != 0xF9400210U ||
        st[2] != 0xD61F0200U) {
        return 0;
    }
    int64_t immlo = (int64_t)((st[0] >> 29) & 3U);
    int64_t immhi = (int64_t)((st[0] >> 5) & 0x7FFFFU);
    int64_t imm = (immhi << 2) | immlo;
    if (imm & (1LL << 20)) imm -= (1LL << 21);
    uint64_t page = (dst & ~0xFFFULL) + (uint64_t)(imm << 12);
    uint64_t off  = (uint64_t)((st[1] >> 10) & 0xFFFU) * 8ULL;
    uint64_t got_val = 0;
    if (!safe_read(page + off, &got_val, sizeof(got_val))) return 0;
    return (got_val & 0x0000FFFFFFFFFFFFULL) == want;
}

static void on_dyld_image_added(const struct mach_header *mh, intptr_t slide)
{
    if (!mh || mh->magic != MH_MAGIC_64) return;
    if (g_ca_hooked && g_fi_hooked && (!g_ss_enabled || g_ss_got_hooked) &&
        g_tess_patched && g_reflex_sleep_patched && g_orig_invalidate_region &&
        g_wm_flush_patched && g_ntdll_rc_patched && g_w32_show_patched &&
        (g_ntqit_patched || !g_ntqit_fast_enabled) &&
        (g_ntdll_delay_patched || !g_sp22_splash_gate_enabled) &&
        (g_ntdll_teb16k_patched || !g_teb_16k_enabled) &&
        (g_w32_asynckey_patched || !g_async_key_guard_enabled) &&
        (g_w32_fg_patched || !g_sp22_splash_gate_enabled) &&
        (g_ca_mic_patched || g_mic_capture_enabled)) {
        return;
    }

    Dl_info dli;
    if (!dladdr(mh, &dli) || !dli.dli_fname) return;

    if (!g_wm_flush_patched && strcasestr(dli.dli_fname, "winemac.so")) {
        try_patch_winemac_deadlock((const struct mach_header_64 *)mh, slide);
    }

    if (!g_ca_mic_patched && !g_mic_capture_enabled && strcasestr(dli.dli_fname, "winecoreaudio.so")) {
        try_guard_coreaudio_capture((const struct mach_header_64 *)mh, slide);
    }

    if (!g_ntdll_mh && strcasestr(dli.dli_fname, "ntdll.so")) {
        g_ntdll_mh = (const struct mach_header_64 *)mh;
        g_ntdll_slide = slide;
        try_patch_ntdll_restore_context();
        try_patch_ntdll_teb_16k((const struct mach_header_64 *)mh, slide);
        try_hook_ntdll_ntqit((const struct mach_header_64 *)mh, slide);
        try_hook_ntdll_delay_exec((const struct mach_header_64 *)mh, slide);
        try_hook_ntdll_vm_lifecycle((const struct mach_header_64 *)mh, slide);
    }

    if ((!g_w32_show_patched || !g_w32_asynckey_patched ||
         (g_sp22_splash_gate_enabled && !g_w32_fg_patched)) &&
        strcasestr(dli.dli_fname, "win32u.so")) {
        if (!g_w32_show_patched) {
            try_hook_win32u_show_window((const struct mach_header_64 *)mh, slide);
        }
        if (!g_w32_asynckey_patched && g_async_key_guard_enabled) {
            try_hook_win32u_async_key((const struct mach_header_64 *)mh, slide);
        }
        if (!g_w32_fg_patched && g_sp22_splash_gate_enabled) {
            try_hook_win32u_get_fg((const struct mach_header_64 *)mh, slide);
        }
    }

    if (!g_cafw_base && strcasestr(dli.dli_fname, "CrossArchitecture.framework")) {
        const struct mach_header_64 *mh64 = (const struct mach_header_64 *)mh;
        uint64_t p_det = find_macho_sym(mh64, slide, "_determine_action");
        uint64_t p_x86 = find_macho_sym(mh64, slide, "_convert_to_x86_context");
        uint64_t p_arm = find_macho_sym(mh64, slide, "_convert_to_arm_context");
        uint64_t p_inv = find_macho_sym(mh64, slide, "_invalidate_region");
        if (p_det) g_orig_determine_action  = (determine_action_fn)(uintptr_t)p_det;
        if (p_x86) g_orig_convert_to_x86    = (convert_to_x86_fn)(uintptr_t)p_x86;
        if (p_arm) g_orig_convert_to_arm    = (convert_to_arm_fn)(uintptr_t)p_arm;
        if (p_inv) g_orig_invalidate_region = (invalidate_region_fn)(uintptr_t)p_inv;
        g_cafw_base = (uint64_t)(uintptr_t)mh;
        uint64_t p_fi  = find_macho_sym(mh64, slide, "_framework_init");
        if (p_fi) g_orig_framework_init = (framework_init_fn)(uintptr_t)p_fi;
        if (g_syscall_fast_enabled) {
            uint64_t p_res = find_macho_sym(mh64, slide, "_x86_resume");
            if (p_res) g_bo6_syscall_x86_resume = (void *)(uintptr_t)p_res;
        }
        if (g_ss_enabled) {
            uint64_t p_gpr = find_macho_sym(mh64, slide, "_set_context_gpr_state");
            uint64_t p_res = find_macho_sym(mh64, slide, "_x86_resume");
            if (p_gpr) g_orig_set_gpr_state  = (set_gpr_state_fn)(uintptr_t)p_gpr;
            if (p_res) g_bo6_orig_x86_resume = (void *)(uintptr_t)p_res;
        }
        try_hook_libca_got();
    }

    if ((!g_ca_hooked || !g_fi_hooked || (g_ss_enabled && !g_ss_got_hooked) || !g_ntdll_rc_patched) &&
        strcasestr(dli.dli_fname, "libcrossarchitecture.so")) {
        g_libca_mh = (const struct mach_header_64 *)mh;
        g_libca_slide = slide;
        if (g_is_gptk4b4 && !g_orig_perm_query) {
            uint64_t pq = find_macho_sym(g_libca_mh, slide, "_permission_tracker_query");
            uint64_t pm = find_macho_sym(g_libca_mh, slide, "_permission_tracker_mprotect");
            uint64_t pa = find_macho_sym(g_libca_mh, slide, "__Z22permission_tracker_addyyj");
            if (pq) g_orig_perm_query = (void *)(uintptr_t)pq;
            if (pm) g_orig_perm_mprotect = (perm_mprotect_fn)(uintptr_t)pm;
            if (pa) g_perm_tracker_add = (perm_add_fn)(uintptr_t)pa;
        }
        if (!g_perm_tracker_add) {
            uint64_t pa = find_macho_sym(g_libca_mh, slide, "__Z22permission_tracker_addyyj");
            if (pa) g_perm_tracker_add = (perm_add_fn)(uintptr_t)pa;
        }
        if (!g_is_ec_bitmap) {
            uint64_t p_ec = find_macho_sym(g_libca_mh, slide, "__Z24is_host_region_ec_bitmapy");
            if (p_ec) g_is_ec_bitmap = (is_ec_bitmap_fn)(uintptr_t)p_ec;
        }
        if (g_align_fast_enabled && !g_libca_unaligned_lock) {
            uint64_t p_ue = find_macho_sym(
                g_libca_mh, slide,
                "__Z31try_emulate_unaligned_exclusiveP17__darwin_ucontextPN4RXTA14PerThreadStateE");
            uint64_t want_lock_fn = (uint64_t)(uintptr_t)&os_unfair_lock_lock;
            if (p_ue) {
                /* Self-verify: locate `adrp x0, pg; add x0, x0, #off; bl <os_unfair_lock_lock>`
                 * where cand lies in a writable non-exec __DATA segment AND bl resolves to
                 * os_unfair_lock_lock (direct or via ARM64 __stubs GOT slot). */
                for (uint64_t off = 0x80ULL; off < 0x180ULL; off += 4ULL) {
                    uint32_t w[3];
                    if (!safe_read(p_ue + off, w, sizeof(w))) break;
                    if ((w[0] & 0x9F00001FU) == 0x90000000U &&
                        (w[1] & 0xFFC003FFU) == 0x91000000U &&
                        (w[2] & 0xFC000000U) == 0x94000000U) {
                        int64_t immlo = (int64_t)((w[0] >> 29) & 3U);
                        int64_t immhi = (int64_t)((w[0] >> 5) & 0x7FFFFU);
                        int64_t imm = (immhi << 2) | immlo;
                        if (imm & (1LL << 20)) imm -= (1LL << 21);
                        uint64_t page = ((p_ue + off) & ~0xFFFULL) + (uint64_t)(imm << 12);
                        uint64_t lo12 = (uint64_t)((w[1] >> 10) & 0xFFFU);
                        uint64_t cand = page + lo12;
                        uint32_t probe = 0;
                        if (cand >= 0x10000ULL && (cand & 3ULL) == 0ULL &&
                            is_addr_in_writable_macho_data(g_libca_mh, slide, cand, sizeof(os_unfair_lock)) &&
                            bl_targets_func(p_ue + off + 8ULL, w[2], want_lock_fn) &&
                            safe_read(cand, &probe, 4)) {
                            g_libca_unaligned_lock = (os_unfair_lock *)(uintptr_t)cand;
                            break;
                        }
                    }
                }
            }
        }
        if (!g_orig_determine_action) {
            g_orig_determine_action  = (determine_action_fn)dlsym(RTLD_DEFAULT, "determine_action");
            g_orig_convert_to_x86    = (convert_to_x86_fn)dlsym(RTLD_DEFAULT, "convert_to_x86_context");
            g_orig_convert_to_arm    = (convert_to_arm_fn)dlsym(RTLD_DEFAULT, "convert_to_arm_context");
            g_orig_invalidate_region = (invalidate_region_fn)dlsym(RTLD_DEFAULT, "invalidate_region");
            if (!g_orig_framework_init) g_orig_framework_init = (framework_init_fn)dlsym(RTLD_DEFAULT, "framework_init");
            if (g_syscall_fast_enabled) {
                if (!g_bo6_syscall_x86_resume) g_bo6_syscall_x86_resume = dlsym(RTLD_DEFAULT, "x86_resume");
            }
            if (g_ss_enabled) {
                if (!g_orig_set_gpr_state)  g_orig_set_gpr_state  = (set_gpr_state_fn)dlsym(RTLD_DEFAULT, "set_context_gpr_state");
                if (!g_bo6_orig_x86_resume) g_bo6_orig_x86_resume = dlsym(RTLD_DEFAULT, "x86_resume");
            }
        }
        try_patch_ntdll_restore_context();
        try_hook_libca_got();
    }

    /* D3DMetal.framework: Tier A Siliconium Metal Reflex JIT v2 (BO6_REFLEX_SLEEP=1) +
     * Tier C opt-in D3DMStageCache::CompileHull short-circuit (BO6_SKIP_TESS=1) */
    if ((!g_reflex_sleep_patched || !g_tess_patched) && strcasestr(dli.dli_fname, "D3DMetal.framework")) {
        if (!g_reflex_sleep_patched && g_reflex_sleep_enabled) {
            if (bo6_reflex_hook_d3dmetal((const struct mach_header_64 *)mh, slide)) {
                g_reflex_sleep_patched = 1;
            }
        }
        if (!g_tess_patched && g_skip_tess_enabled) {
            uint64_t sym = find_macho_sym(
                (const struct mach_header_64 *)mh, slide,
                "__ZN14D3DMStageCache11CompileHullERK18D3DMShaderBytecodeRK17D3DMRootSignatureb15IRStripCutIndex");
            if (sym) {
                /* Verify exact GPTK 4.0b4 arm64 CompileHull prologue before patching */
                static const uint32_t expected_hull[4] = {
                    0xd10343ffU, /* sub sp, sp, #0xd0 */
                    0xa90867faU, /* stp x26, x25, [sp, #0x80] */
                    0xa9095ff8U, /* stp x24, x23, [sp, #0x90] */
                    0xa90a57f6U  /* stp x22, x21, [sp, #0xa0] */
                };
                uint32_t got_hull[4];
                static const uint8_t ret_null[8] = {
                    0x00, 0x00, 0x80, 0xD2, /* mov x0, #0 */
                    0xC0, 0x03, 0x5F, 0xD6  /* ret */
                };
                if (safe_read(sym, got_hull, sizeof(got_hull)) &&
                    memcmp(got_hull, expected_hull, sizeof(expected_hull)) == 0 &&
                    patch_bytes(sym, ret_null, sizeof(ret_null), 1) == BO6_PATCH_OK) {
                    fprintf(stderr, "[bo6-ca] skipped D3DMStageCache::CompileHull (arm64)\n");
                    fflush(stderr);
                    g_tess_patched = 1;
                }
            }
        }
    }
}

static void invalidate_guest_code(uint64_t addr, size_t len)
{
    if (!g_orig_invalidate_region) return;
    uint64_t pg = addr & ~0xFFFULL;
    uint64_t end = (addr + len + 0xFFFULL) & ~0xFFFULL;
    g_orig_invalidate_region(pthread_mach_thread_np(pthread_self()), pg, end - pg);
}

/* --- Tier C (opt-in, BO6_BINK_FIX=1): Bink2 sync decode ---
 * Note: BO6/IW9 use the D3D12 BinkGPU texture path, so GPU buffer queries are
 * never stubbed. When SIL_BINK_JIT=1 (default on sp22-cod.exe under gptk4b4),
 * rewrites BinkDoFrameAsyncMulti -> sync BinkDoFrame + 1 and BinkShouldSkip -> 0
 * purely inside CrossArch's decode_insn JIT translator with ZERO writes or
 * mprotect calls on bink2w64.dll guest memory (preventing Arxan rc=9). */
uint32_t bo6_decode_insn_slow_c(void *dec, uint32_t off, void *out)
{
    uint8_t *d = (uint8_t *)dec;
    uint64_t base = *(uint64_t *)(d + 0x08);
    uint64_t end  = *(uint64_t *)(d + 0x10);
    uint64_t pc   = base + (uint64_t)off;
    if (end <= pc) {
        return bo6_orig_decode_insn_tramp(dec, off, out);
    }

    uint8_t fake[32];
    int match = 0;
    const char *tag = NULL;

    uint64_t va_am = g_bink_va_asyncmulti;
    uint64_t va_sk = g_bink_va_skip;
    if (va_am != 0ULL && pc >= va_am && pc <= va_am + 18ULL) {
        uint64_t dlt = pc - va_am;
        memset(fake, 0x90, sizeof(fake));
        if (dlt == 0ULL) {
            static const uint8_t p[4] = { 0x48, 0x83, 0xEC, 0x28 }; /* sub rsp, 0x28 */
            memcpy(fake, p, sizeof(p));
            match = 1;
            tag = "BinkDoFrameAsyncMulti";
        } else if (dlt == 4ULL) {
            fake[0] = 0xE8; /* call BinkDoFrame */
            memcpy(fake + 1, &g_bink_async_rel32, 4);
            match = 1;
        } else if (dlt == 9ULL) {
            static const uint8_t p[4] = { 0x48, 0x83, 0xC4, 0x28 }; /* add rsp, 0x28 */
            memcpy(fake, p, sizeof(p));
            match = 1;
        } else if (dlt == 13ULL) {
            static const uint8_t p[5] = { 0xB8, 0x01, 0x00, 0x00, 0x00 }; /* mov eax, 1 */
            memcpy(fake, p, sizeof(p));
            match = 1;
        } else if (dlt == 18ULL) {
            fake[0] = 0xC3; /* ret */
            match = 1;
        }
    } else if (va_sk != 0ULL && (pc == va_sk || pc == va_sk + 2ULL)) {
        memset(fake, 0x90, sizeof(fake));
        if (pc == va_sk) {
            fake[0] = 0x31; fake[1] = 0xC0; /* xor eax, eax */
            tag = "BinkShouldSkip";
        } else {
            fake[0] = 0xC3; /* ret */
        }
        match = 1;
    } else if (g_oodle_va_decomp != 0ULL && g_oodle_stub_va != 0ULL &&
               (pc == g_oodle_va_decomp || pc == g_oodle_va_decomp + 10ULL)) {
        memset(fake, 0x90, sizeof(fake));
        if (pc == g_oodle_va_decomp) {
            fake[0] = 0x48; fake[1] = 0xB8; /* mov rax, g_oodle_stub_va (10B) */
            memcpy(fake + 2, &g_oodle_stub_va, 8);
            tag = "OodleLZ_Decompress";
        } else {
            fake[0] = 0xFF; fake[1] = 0xE0; /* jmp rax (2B) */
        }
        match = 1;
    }

    if (match) {
        *(uint64_t *)(d + 0x08) = (uint64_t)(uintptr_t)fake - (uint64_t)off;
        *(uint64_t *)(d + 0x10) = (uint64_t)(uintptr_t)fake + sizeof(fake);
        uint32_t ret = bo6_orig_decode_insn_tramp(dec, off, out);
        *(uint64_t *)(d + 0x08) = base;
        *(uint64_t *)(d + 0x10) = end;
        if (tag) {
            if (tag[0] == 'O') {
                if (atomic_fetch_add(&g_oodle_jit_hits, 1) < 2) {
                    fprintf(stderr, "[bo6-ca] JIT-rewrote %s at 0x%llx -> Native ARM64 Kraken (zero guest writes)\n",
                            tag, (unsigned long long)pc);
                    fflush(stderr);
                }
            } else if (atomic_fetch_add(&g_bink_jit_hits, 1) < 6) {
                fprintf(stderr, "[bo6-ca] JIT-rewrote Bink2 %s at 0x%llx (zero guest writes)\n",
                        tag, (unsigned long long)pc);
                fflush(stderr);
            }
        }
        return ret;
    }
    return bo6_orig_decode_insn_tramp(dec, off, out);
}

#ifdef SIL_BO6_EMBEDDED_OODLE
static const uint8_t kBo6OodleProloguePrefix[16] = {
    0x40, 0x55,                         /* push rbp          */
    0x53,                               /* push rbx          */
    0x56,                               /* push rsi          */
    0x57,                               /* push rdi          */
    0x41, 0x54,                         /* push r12          */
    0x41, 0x55,                         /* push r13          */
    0x41, 0x56,                         /* push r14          */
    0x41, 0x57,                         /* push r15          */
    0x48, 0x81, 0xec                    /* sub rsp, imm32    */
};
static const uint8_t kBo6OodleSetRbp[5] = {
    0x48, 0x8d, 0x6c, 0x24, 0x60        /* lea rbp, [rsp+0x60] */
};

static os_unfair_lock g_oodle_checked_lock = OS_UNFAIR_LOCK_INIT;
static uint64_t       g_oodle_checked_exes[8] = {0};
static uint32_t       g_oodle_checked_exe_cnt = 0;

static int oodle_exe_was_checked(uint64_t base)
{
    int found = 0;
    os_unfair_lock_lock(&g_oodle_checked_lock);
    for (uint32_t i = 0; i < g_oodle_checked_exe_cnt; i++) {
        if (g_oodle_checked_exes[i] == base) {
            found = 1;
            break;
        }
    }
    os_unfair_lock_unlock(&g_oodle_checked_lock);
    return found;
}

static void oodle_mark_exe_checked(uint64_t base)
{
    os_unfair_lock_lock(&g_oodle_checked_lock);
    for (uint32_t i = 0; i < g_oodle_checked_exe_cnt; i++) {
        if (g_oodle_checked_exes[i] == base) {
            os_unfair_lock_unlock(&g_oodle_checked_lock);
            return;
        }
    }
    if (g_oodle_checked_exe_cnt < 8U) {
        g_oodle_checked_exes[g_oodle_checked_exe_cnt++] = base;
    }
    os_unfair_lock_unlock(&g_oodle_checked_lock);
}

static int oodle_verify_prologue_25(const uint8_t pro[25], uint32_t *out_sub_rsp)
{
    if (memcmp(pro, kBo6OodleProloguePrefix, sizeof(kBo6OodleProloguePrefix)) != 0) return 0;
    uint32_t sub_rsp = 0;
    memcpy(&sub_rsp, pro + 16, 4);
    if (sub_rsp < 0x80U || sub_rsp > 0x400U || (sub_rsp & 0xfU) != 8U) return 0;
    if (memcmp(pro + 20, kBo6OodleSetRbp, sizeof(kBo6OodleSetRbp)) != 0) return 0;
    if (out_sub_rsp) *out_sub_rsp = sub_rsp;
    return 1;
}

int64_t sil_oodle_arm64_dispatch(const uint8_t *compBuf, int64_t compBufSize,
                                 uint8_t *rawBuf, int64_t rawLen,
                                 const uint64_t *guest_rsp)
{
    if (!compBuf || !rawBuf || compBufSize < 2 || rawLen <= 0 ||
        rawLen > (64LL << 20) || !guest_rsp) {
        atomic_fetch_add_explicit(&g_oodle_stat_fb_args, 1ULL, memory_order_relaxed);
        return -1;
    }

    /* Reject overlapping src/dst buffers before touching rawBuf. */
    uintptr_t c0 = (uintptr_t)compBuf;
    uintptr_t c1 = c0 + (uintptr_t)compBufSize;
    uintptr_t r0 = (uintptr_t)rawBuf;
    uintptr_t r1 = r0 + (uintptr_t)rawLen;
    if (c1 < c0 || r1 < r0 || (c0 < r1 && r0 < c1)) {
        atomic_fetch_add_explicit(&g_oodle_stat_fb_args, 1ULL, memory_order_relaxed);
        return -1;
    }

    int32_t  checkCRC    = (int32_t)guest_rsp[11];
    uint64_t decBufBase  = guest_rsp[13];
    uint64_t fpCallback  = guest_rsp[15];
    int32_t  threadPhase = (int32_t)guest_rsp[19];

    if (checkCRC != 0 || decBufBase != 0 || fpCallback != 0 ||
        (threadPhase != 3 && threadPhase != 0)) {
        atomic_fetch_add_explicit(&g_oodle_stat_fb_args, 1ULL, memory_order_relaxed);
        return -1;
    }

    if (!sil_kraken_header_supported(compBuf, (size_t)compBufSize)) {
        atomic_fetch_add_explicit(&g_oodle_stat_fb_header, 1ULL, memory_order_relaxed);
        return -1;
    }

    int64_t res = sil_kraken_decompress(compBuf, (size_t)compBufSize,
                                        rawBuf, (size_t)rawLen);
    if (res == rawLen) {
        atomic_fetch_add_explicit(&g_oodle_stat_native_hits, 1ULL, memory_order_relaxed);
        atomic_fetch_add_explicit(&g_oodle_stat_native_bytes, (uint64_t)rawLen, memory_order_relaxed);
        return res;
    }

    atomic_fetch_add_explicit(&g_oodle_stat_fb_decode, 1ULL, memory_order_relaxed);
    return -1;
}

static uint64_t *oodle_find_ntdll_dispatch_ret_slot(void)
{
    uint64_t base = find_ntdll_base();
    if (!base) return NULL;
    uint8_t hdr[0x400];
    if (!safe_read(base, hdr, sizeof(hdr)) || hdr[0] != 'M' || hdr[1] != 'Z') return NULL;
    uint32_t pe = 0;
    memcpy(&pe, hdr + 0x3c, 4);
    if (pe > 0x200) return NULL;
    uint32_t lc_rva = 0, lc_sz = 0;
    memcpy(&lc_rva, hdr + pe + 24 + 192, 4);
    memcpy(&lc_sz,  hdr + pe + 24 + 196, 4);
    if (!lc_rva || lc_sz < 0xd0) return NULL;
    uint64_t chpe_va = 0;
    if (!safe_read(base + lc_rva + 0xc8, &chpe_va, 8) || chpe_va <= base) return NULL;
    uint32_t chpe[8] = {0};
    if (!safe_read(chpe_va, chpe, sizeof(chpe)) || chpe[6] == 0) return NULL;
    return (uint64_t *)(uintptr_t)(base + chpe[6]);
}

static int oodle_arm_ec_entry_page(void)
{
    if (atomic_load_explicit(&g_oodle_ec_armed, memory_order_acquire)) return 1;
    if (!g_bo6_ec_bitmap) return 0;

    uint64_t entry_va = (uint64_t)(uintptr_t)&sil_oodle_ec_entry_va[0];
    uint64_t entry_page = entry_va & ~0xfffULL;
    if (entry_va > 0x7ffffffe0000ULL) return 0;

    uint64_t *slot = oodle_find_ntdll_dispatch_ret_slot();
    if (!slot) return 0;
    g_sil_arm64x_dispatch_ret_slot = slot;

    uint64_t word_idx = entry_va >> 18;
    uint64_t bit_mask = 1ULL << ((entry_va >> 12) & 63U);
    uint64_t *word_ptr = &g_bo6_ec_bitmap[word_idx];
    uint64_t cur = 0;
    if (!safe_read((uint64_t)(uintptr_t)word_ptr, &cur, sizeof(cur))) return 0;

    mach_vm_address_t bm_page = ((uint64_t)(uintptr_t)word_ptr) & ~0xfffULL;
    (void)mach_vm_protect(mach_task_self(), bm_page, 0x1000, FALSE, VM_PROT_READ | VM_PROT_WRITE);
    __atomic_fetch_or(word_ptr, bit_mask, __ATOMIC_SEQ_CST);

    if (g_perm_tracker_add) {
        g_perm_tracker_add(entry_page, 0x1000ULL, 0x20U);
    }
    if (g_is_ec_bitmap && !g_is_ec_bitmap(entry_va)) return 0;

    atomic_store_explicit(&g_oodle_ec_armed, 1, memory_order_release);
    return 1;
}

static int oodle_find_rdata_strings(uint64_t base, uint32_t rdata_rva, uint32_t rdata_sz,
                                    uint32_t *out_str_rva, uint32_t *out_err_rva)
{
    static const char kOodleName[] = "oo2::OodleLZ_Decompress";
    static const char kOodleErr[]  = "OODLE ERROR : OodleLZ_Decompress: asked for invalid decompressed size (<=0)";
    const size_t name_len = sizeof(kOodleName);     /* includes NUL */
    const size_t err_len  = sizeof(kOodleErr) - 1U; /* allow trailing "\n\0" or "\0" */

    if (rdata_sz < err_len + 2U || rdata_sz > 0x04000000U) return 0;

    uint8_t buf[0x10000U + 128U];
    uint32_t found_str = 0, found_err = 0;

    /* Pass 1: single-needle scan for "oo2::OodleLZ_Decompress\0" (checks kOodleErr
     * immediately in the same 64 KB window once found, avoiding 2x memmem traffic). */
    for (uint32_t off = 0; off < rdata_sz; ) {
        uint32_t rem = rdata_sz - off;
        uint32_t want = rem < sizeof(buf) ? rem : (uint32_t)sizeof(buf);
        if (!safe_read(base + (uint64_t)rdata_rva + (uint64_t)off, buf, want)) {
            if (rem <= 0x1000U) break;
            off += 0x1000U;
            continue;
        }
        if (want >= name_len) {
            size_t pos = 0;
            while (pos + name_len <= want) {
                const uint8_t *m = (const uint8_t *)memmem(buf + pos, want - pos, kOodleName, name_len);
                if (!m) break;
                size_t idx = (size_t)(m - buf);
                if (idx == 0 || buf[idx - 1] == '\0') {
                    found_str = rdata_rva + off + (uint32_t)idx;
                    break;
                }
                pos = idx + 1;
            }
        }
        if (found_str) {
            if (want >= err_len + 1U) {
                size_t pos = 0;
                while (pos + err_len + 1U <= want) {
                    const uint8_t *m = (const uint8_t *)memmem(buf + pos, want - pos, kOodleErr, err_len);
                    if (!m) break;
                    size_t idx = (size_t)(m - buf);
                    size_t end_i = idx + err_len;
                    int term_ok = (end_i < want && buf[end_i] == '\0') ||
                                  (end_i + 1U < want && buf[end_i] == '\n' && buf[end_i + 1U] == '\0');
                    if ((idx == 0 || buf[idx - 1] == '\0') && term_ok) {
                        found_err = rdata_rva + off + (uint32_t)idx;
                        break;
                    }
                    pos = idx + 1;
                }
            }
            break;
        }
        if (rem <= 0x10000U) break;
        off += 0x10000U;
    }

    if (!found_str) return 0;

    /* Fallback pass only if kOodleErr was not in the same 64 KB chunk as kOodleName. */
    if (!found_err) {
        for (uint32_t off = 0; off < rdata_sz; ) {
            uint32_t rem = rdata_sz - off;
            uint32_t want = rem < sizeof(buf) ? rem : (uint32_t)sizeof(buf);
            if (!safe_read(base + (uint64_t)rdata_rva + (uint64_t)off, buf, want)) {
                if (rem <= 0x1000U) break;
                off += 0x1000U;
                continue;
            }
            if (want >= err_len + 1U) {
                size_t pos = 0;
                while (pos + err_len + 1U <= want) {
                    const uint8_t *m = (const uint8_t *)memmem(buf + pos, want - pos, kOodleErr, err_len);
                    if (!m) break;
                    size_t idx = (size_t)(m - buf);
                    size_t end_i = idx + err_len;
                    int term_ok = (end_i < want && buf[end_i] == '\0') ||
                                  (end_i + 1U < want && buf[end_i] == '\n' && buf[end_i + 1U] == '\0');
                    if ((idx == 0 || buf[idx - 1] == '\0') && term_ok) {
                        found_err = rdata_rva + off + (uint32_t)idx;
                        break;
                    }
                    pos = idx + 1;
                }
            }
            if (found_err) break;
            if (rem <= 0x10000U) break;
            off += 0x10000U;
        }
    }

    if (!found_err) return 0;
    *out_str_rva = found_str;
    *out_err_rva = found_err;
    return 1;
}

static int oodle_verify_unwind_info(const uint8_t uw[64])
{
    uint8_t ver = uw[0] & 7U;
    uint8_t ncodes = uw[2];
    uint8_t freg = uw[3];
    if ((ver != 1U && ver != 2U) || ncodes < 10U || ncodes > 24U || freg != 0x65U) {
        return 0;
    }
    uint32_t pushed = 0;
    int has_alloc_large = 0;
    int has_set_fpreg = 0;
    uint32_t j = 0;
    while (j < (uint32_t)ncodes) {
        uint8_t oi = uw[4U + j * 2U + 1U];
        uint8_t op = oi & 0xfU;
        uint8_t info = oi >> 4;
        if (op == 0U) { /* UWOP_PUSH_NONVOL */
            pushed |= (1U << info);
            j += 1U;
        } else if (op == 1U) { /* UWOP_ALLOC_LARGE */
            has_alloc_large = 1;
            j += (info == 1U) ? 3U : 2U;
        } else if (op == 2U) { /* UWOP_ALLOC_SMALL */
            j += 1U;
        } else if (op == 3U) { /* UWOP_SET_FPREG */
            has_set_fpreg = 1;
            j += 1U;
        } else if (op == 4U || op == 8U) {
            j += 2U;
        } else if (op == 5U || op == 9U) {
            j += 3U;
        } else {
            j += 1U;
        }
    }
    /* Require all 8 Win64 callee-saved GPRs: rbx(3), rbp(5), rsi(6), rdi(7), r12..r15(12..15). */
    return ((pushed & 0xf0e8U) == 0xf0e8U) && has_alloc_large && has_set_fpreg;
}

static int oodle_verify_static_candidate(uint64_t base, uint32_t begin_rva,
                                         uint32_t str_rva, uint32_t err_rva,
                                         uint8_t out_pro[20])
{
    uint8_t code[0x200];
    if (!safe_read(base + (uint64_t)begin_rva, code, sizeof(code))) return 0;

    uint32_t sub_rsp = 0;
    if (!oodle_verify_prologue_25(code, &sub_rsp)) return 0;

    /* Verify lea rcx, [rip+disp32] -> "oo2::OodleLZ_Decompress" in [+0x40..+0xd0]. */
    int has_str_xref = 0;
    for (uint32_t i = 0x40U; i + 7U <= 0xd8U; i++) {
        if (code[i] == 0x48U && code[i + 1] == 0x8dU && code[i + 2] == 0x0dU) {
            int32_t disp = 0;
            memcpy(&disp, code + i + 3, 4);
            if ((uint32_t)(begin_rva + i + 7U + (uint32_t)disp) == str_rva) {
                has_str_xref = 1;
                break;
            }
        }
    }
    if (!has_str_xref) return 0;

    /* Verify lea r9, [rip+disp32] -> invalid decompressed size error in [+0x100..+0x200). */
    int has_err_xref = 0;
    for (uint32_t i = 0x100U; i + 7U <= (uint32_t)sizeof(code); i++) {
        if (code[i] == 0x4cU && code[i + 1] == 0x8dU && code[i + 2] == 0x0dU) {
            int32_t disp = 0;
            memcpy(&disp, code + i + 3, 4);
            if ((uint32_t)(begin_rva + i + 7U + (uint32_t)disp) == err_rva) {
                has_err_xref = 1;
                break;
            }
        }
    }
    if (!has_err_xref) return 0;

    /* Verify Win64 14-arg ABI stack loads (decBufBase, fpCallback, decoderMemorySize)
     * relative to rbp = rsp_caller - (0x48 + sub_rsp - 0x60) in [+0x20..+0x80]. */
    uint32_t rbp_delta    = 0x48U + sub_rsp - 0x60U;
    uint32_t want_decbuf  = rbp_delta + 0x38U;
    uint32_t want_fp      = rbp_delta + 0x48U;
    uint32_t want_decmems = rbp_delta + 0x60U;
    int has_decbuf = 0, has_fp = 0, has_decmems = 0;
    for (uint32_t i = 0x20U; i + 7U <= 0x90U; i++) {
        if ((code[i] == 0x48U || code[i] == 0x4cU) &&
            code[i + 1] == 0x8bU && (code[i + 2] & 0xc7U) == 0x85U) {
            uint32_t disp = 0;
            memcpy(&disp, code + i + 3, 4);
            if (disp == want_decbuf)  has_decbuf  = 1;
            if (disp == want_fp)      has_fp      = 1;
            if (disp == want_decmems) has_decmems = 1;
        }
    }
    if (!has_decbuf || !has_fp || !has_decmems) return 0;

    memcpy(out_pro, code, 20);
    return 1;
}

typedef struct {
    uint32_t rva;
    uint32_t size;
} OodleRxRange;

static int oodle_rva_in_rx(uint32_t begin_rva, uint32_t end_rva,
                           const OodleRxRange *rx, uint32_t rx_cnt)
{
    for (uint32_t i = 0; i < rx_cnt; i++) {
        uint32_t lo = rx[i].rva;
        uint32_t hi = lo + rx[i].size;
        if (hi > lo && begin_rva >= lo && end_rva <= hi) {
            return 1;
        }
    }
    return 0;
}

static int oodle_find_static_exe_decomp(uint64_t base, const uint8_t hdr[0x400], uint32_t pe,
                                        uint64_t *out_va_decomp, uint8_t out_pro[20])
{
    uint16_t nsec = 0, opt_sz = 0, coff_chars = 0;
    memcpy(&nsec,       hdr + pe + 6,  2);
    memcpy(&opt_sz,     hdr + pe + 20, 2);
    memcpy(&coff_chars, hdr + pe + 22, 2);
    if ((coff_chars & 0x2000U) != 0U) return 0; /* IMAGE_FILE_DLL: skip static-EXE scan */
    if (nsec < 2U || nsec > 64U || opt_sz < 0xf0U || opt_sz > 0x200U) return 0;

    uint32_t num_rva = 0, exc_rva = 0, exc_sz = 0;
    memcpy(&num_rva, hdr + pe + 24 + 108, 4);
    if (num_rva < 4U) return 0;
    memcpy(&exc_rva, hdr + pe + 24 + 112 + 3 * 8, 4);
    memcpy(&exc_sz,  hdr + pe + 24 + 112 + 3 * 8 + 4, 4);
    if (!exc_rva || exc_sz < 12U || exc_sz > 0x02000000U) return 0;

    uint8_t secs[64 * 40];
    uint32_t sec_off = pe + 24U + (uint32_t)opt_sz;
    if (!safe_read(base + (uint64_t)sec_off, secs, (size_t)nsec * 40U)) return 0;

    OodleRxRange rx[8];
    uint32_t rx_cnt = 0;
    uint32_t rdata_rva = 0, rdata_vsz = 0, rdata_scan_sz = 0;
    for (uint16_t i = 0; i < nsec; i++) {
        const uint8_t *s = secs + (size_t)i * 40U;
        uint32_t vsz = 0, va = 0, rsz = 0, ch = 0;
        memcpy(&vsz, s + 8,  4);
        memcpy(&va,  s + 12, 4);
        memcpy(&rsz, s + 16, 4);
        memcpy(&ch,  s + 36, 4);
        uint32_t span = (rsz > 0U && rsz < vsz) ? rsz : vsz;
        if (span == 0U) continue;
        /* Clean RX-only executable sections strictly excluding RWX sections. */
        if ((ch & 0xA0000000U) == 0x20000000U) {
            if (rx_cnt < 8U) {
                rx[rx_cnt].rva  = va;
                rx[rx_cnt].size = span;
                rx_cnt++;
            }
        }
        if (!rdata_rva && memcmp(s, ".rdata\0", 7) == 0 &&
            (ch & 0x40000000U) != 0U && (ch & 0x80000000U) == 0U) {
            rdata_rva = va;
            rdata_vsz = vsz > rsz ? vsz : rsz;
            rdata_scan_sz = span;
        }
    }
    if (rx_cnt == 0U || !rdata_rva || rdata_scan_sz < 128U) return 0;

    uint32_t str_rva = 0, err_rva = 0;
    if (!oodle_find_rdata_strings(base, rdata_rva, rdata_scan_sz, &str_rva, &err_rva)) {
        return 0;
    }

    uint32_t rdata_end = rdata_rva + rdata_vsz;
    if (rdata_end <= rdata_rva) return 0;

    uint8_t pbuf[32760]; /* 2730 * 12B RUNTIME_FUNCTION entries per read */
    /* 4-way direct-mapped 16 KB page cache (native Apple Silicon page size) +
     * 128-slot negative unwind-RVA cache to absorb MSVC COMDAT-folded UNWIND_INFO
     * jumps with minimal Mach traps and zero cold .text faults. */
    uint8_t  uw_pg[4][0x4000U];
    uint32_t uw_tag[4];
    uint32_t bad_uw[128];
    memset(uw_tag, 0, sizeof(uw_tag));
    memset(bad_uw, 0, sizeof(bad_uw));

    uint64_t match_va = 0;
    uint8_t  match_pro[20];
    uint32_t match_cnt = 0;
    int done_pdata = 0;

    for (uint32_t off = 0; off + 12U <= exc_sz && !done_pdata; ) {
        uint32_t rem = exc_sz - off;
        uint32_t want = rem < (uint32_t)sizeof(pbuf) ? rem : (uint32_t)sizeof(pbuf);
        want -= (want % 12U);
        if (want < 12U) break;
        if (!safe_read(base + (uint64_t)exc_rva + (uint64_t)off, pbuf, want)) break;

        for (uint32_t k = 0; k + 12U <= want; k += 12U) {
            uint32_t begin_rva = 0, end_rva = 0, unwind_rva = 0;
            memcpy(&begin_rva,  pbuf + k,     4);
            memcpy(&end_rva,    pbuf + k + 4, 4);
            memcpy(&unwind_rva, pbuf + k + 8, 4);
            if (begin_rva == 0U && end_rva == 0U) {
                done_pdata = 1;
                break;
            }
            if (end_rva <= begin_rva) continue;
            uint32_t fn_sz = end_rva - begin_rva;
            if (fn_sz < 0x380U || fn_sz > 0x1200U) continue;
            if (!oodle_rva_in_rx(begin_rva, end_rva, rx, rx_cnt)) continue;
            if (unwind_rva < rdata_rva || unwind_rva + 64U > rdata_end) continue;

            uint32_t bslot = (unwind_rva >> 2) & 127U;
            if (bad_uw[bslot] == unwind_rva) continue;

            uint8_t uw_tmp[64];
            const uint8_t *uw_ptr = NULL;
            uint32_t pg_rva = unwind_rva & ~0x3fffU;
            uint32_t pg_off = unwind_rva & 0x3fffU;
            if (pg_off + 64U <= 0x4000U && pg_rva >= rdata_rva && pg_rva + 0x4000U <= rdata_end) {
                uint32_t slot = (pg_rva >> 14) & 3U;
                if (uw_tag[slot] != pg_rva) {
                    if (!safe_read(base + (uint64_t)pg_rva, uw_pg[slot], 0x4000U)) continue;
                    uw_tag[slot] = pg_rva;
                }
                uw_ptr = uw_pg[slot] + pg_off;
            } else {
                if (!safe_read(base + (uint64_t)unwind_rva, uw_tmp, sizeof(uw_tmp))) continue;
                uw_ptr = uw_tmp;
            }

            if (!oodle_verify_unwind_info(uw_ptr)) {
                bad_uw[bslot] = unwind_rva;
                continue;
            }

            uint8_t cand_pro[20];
            if (oodle_verify_static_candidate(base, begin_rva, str_rva, err_rva, cand_pro)) {
                match_cnt++;
                if (match_cnt == 1U) {
                    match_va = base + (uint64_t)begin_rva;
                    memcpy(match_pro, cand_pro, sizeof(match_pro));
                } else {
                    return 0; /* Ambiguous: fail closed */
                }
            }
        }
        off += want;
    }

    if (match_cnt != 1U) return 0;
    *out_va_decomp = match_va;
    memcpy(out_pro, match_pro, 20);
    return 1;
}

static int oodle_arm_verified_target(uint64_t base, uint32_t img_sz, uint64_t va_decomp,
                                     const uint8_t pro[20], int is_static_exe)
{
    if (!g_sil_arm64x_dispatch_ret_slot || !*g_sil_arm64x_dispatch_ret_slot) return 0;

    /* Allocate 4 KB read-only x86-64 wrapper stub page (never executed as ARM64;
     * CrossArch JIT reads x86 bytes from it and transitions to _sil_oodle_ec_entry_va). */
    uint8_t *stub = (uint8_t *)mmap(NULL, 0x1000, PROT_READ | PROT_WRITE,
                                    MAP_PRIVATE | MAP_ANON, -1, 0);
    if (stub == MAP_FAILED) return 0;

    uint64_t ec_entry = (uint64_t)(uintptr_t)&sil_oodle_ec_entry_va[0];
    uint64_t orig_resume = va_decomp + 20ULL;
    size_t p = 0;
    const uint8_t save_regs[] = {
        0x48, 0x89, 0x4c, 0x24, 0x08,
        0x48, 0x89, 0x54, 0x24, 0x10,
        0x4c, 0x89, 0x44, 0x24, 0x18,
        0x4c, 0x89, 0x4c, 0x24, 0x20,
        0x48, 0x83, 0xec, 0x28,
        0x48, 0xb8
    };
    memcpy(stub + p, save_regs, sizeof(save_regs)); p += sizeof(save_regs);
    memcpy(stub + p, &ec_entry, 8); p += 8;
    const uint8_t call_and_check[] = {
        0xff, 0xd0,
        0x48, 0x83, 0xc4, 0x28,
        0x48, 0x85, 0xc0,
        0x78, 0x01,
        0xc3,
        0x48, 0x8b, 0x4c, 0x24, 0x08,
        0x48, 0x8b, 0x54, 0x24, 0x10,
        0x4c, 0x8b, 0x44, 0x24, 0x18,
        0x4c, 0x8b, 0x4c, 0x24, 0x20
    };
    memcpy(stub + p, call_and_check, sizeof(call_and_check)); p += sizeof(call_and_check);
    memcpy(stub + p, pro, 20); p += 20;
    stub[p++] = 0x48; stub[p++] = 0xb8;
    memcpy(stub + p, &orig_resume, 8); p += 8;
    stub[p++] = 0xff; stub[p++] = 0xe0;

    (void)mprotect(stub, 0x1000, PROT_READ);
    if (g_perm_tracker_add) {
        g_perm_tracker_add((uint64_t)(uintptr_t)stub, 0x1000ULL, 0x20U);
    }

    /* Narrow decode_insn fast-path window to [va_decomp, va_decomp + 16) covering
     * both rewrite sites (+0 and +10) with zero NEON-spill overhead on orig_resume
     * (+20) or any surrounding code in a 212 MB executable or DLL. */
    g_oodle_va_decomp    = va_decomp;
    g_oodle_stub_va      = (uint64_t)(uintptr_t)stub;
    g_bo6_oodle_jit_size = 16ULL;
    atomic_thread_fence(memory_order_release);
    atomic_store_explicit(&g_bo6_oodle_jit_base, va_decomp, memory_order_release);
    invalidate_guest_code(va_decomp, 20);
    atomic_store_explicit(&g_oodle_done, 1, memory_order_release);
    if (is_static_exe) {
        fprintf(stderr, "[bo6-ca] armed zero-write JIT Native ARM64 Oodle Kraken (static exe, base=0x%llx, decomp=0x%llx)\n",
                (unsigned long long)base, (unsigned long long)va_decomp);
    } else {
        fprintf(stderr, "[bo6-ca] armed zero-write JIT Native ARM64 Oodle Kraken (base=0x%llx, size=0x%x, decomp=0x%llx)\n",
                (unsigned long long)base, img_sz, (unsigned long long)va_decomp);
    }
    fflush(stderr);
    return 1;
}

static int try_arm_oodle_jit_at(uint64_t base)
{
    if (atomic_load_explicit(&g_oodle_done, memory_order_acquire)) return 1;
    uint8_t hdr[0x400];
    if (!safe_read(base, hdr, sizeof(hdr))) return 0;
    if (hdr[0] != 'M' || hdr[1] != 'Z') return 0;
    uint32_t pe = 0;
    memcpy(&pe, hdr + 0x3c, 4);
    if (pe < 0x40U || pe > 0x200U) return 0;
    if (hdr[pe] != 'P' || hdr[pe + 1] != 'E' || hdr[pe + 2] != 0 || hdr[pe + 3] != 0) return 0;
    uint16_t magic = 0;
    memcpy(&magic, hdr + pe + 24, 2);
    if (magic != 0x20b) return 0;

    uint32_t img_sz = 0;
    memcpy(&img_sz, hdr + pe + 24 + 56, 4);
    if (img_sz < 0x10000U || img_sz > 0x20000000U) img_sz = 0x200000U;

    uint32_t exp_rva = 0, exp_sz = 0;
    memcpy(&exp_rva, hdr + pe + 24 + 112, 4);
    memcpy(&exp_sz,  hdr + pe + 24 + 116, 4);
    if (exp_rva && exp_sz >= 40) {
        uint32_t exp_dir[10];
        if (safe_read(base + exp_rva, exp_dir, sizeof(exp_dir))) {
            char dll_name[64];
            memset(dll_name, 0, sizeof(dll_name));
            if (safe_read(base + exp_dir[3], dll_name, sizeof(dll_name) - 1) &&
                strncasecmp(dll_name, "oo2core_8_win64", 15) == 0) {
                uint32_t nnames = exp_dir[6];
                uint32_t funcs_rva = exp_dir[7], names_rva = exp_dir[8], ords_rva = exp_dir[9];
                if (nnames == 0 || nnames > 1024) return 0;

                uint64_t va_decomp = 0;
                for (uint32_t i = 0; i < nnames; i++) {
                    uint32_t nrva = 0;
                    if (!safe_read(base + names_rva + i * 4, &nrva, 4)) continue;
                    char fname[64];
                    memset(fname, 0, sizeof(fname));
                    if (!safe_read(base + nrva, fname, sizeof(fname) - 1)) continue;
                    if (strcmp(fname, "OodleLZ_Decompress") == 0) {
                        uint16_t ord = 0;
                        uint32_t frva = 0;
                        if (safe_read(base + ords_rva + i * 2, &ord, 2) &&
                            safe_read(base + funcs_rva + (uint32_t)ord * 4, &frva, 4)) {
                            va_decomp = base + frva;
                        }
                        break;
                    }
                }
                if (!va_decomp) return 0;

                uint8_t pro[25];
                if (!safe_read(va_decomp, pro, sizeof(pro))) return 0;
                if (!oodle_verify_prologue_25(pro, NULL)) return 0;
                return oodle_arm_verified_target(base, img_sz, va_decomp, pro, 0);
            }
        }
    }

    /* Static-EXE fail-closed discovery for titles linking Oodle statically (e.g. sp26-cod.exe). */
    uint16_t coff_chars = 0;
    memcpy(&coff_chars, hdr + pe + 22, 2);
    if ((coff_chars & 0x2000U) == 0U && !oodle_exe_was_checked(base)) {
        if (!g_sil_arm64x_dispatch_ret_slot || !*g_sil_arm64x_dispatch_ret_slot) return 0;
        uint64_t va_decomp = 0;
        uint8_t pro[20];
        if (oodle_find_static_exe_decomp(base, hdr, pe, &va_decomp, pro)) {
            return oodle_arm_verified_target(base, img_sz, va_decomp, pro, 1);
        }
        oodle_mark_exe_checked(base);
    }
    return 0;
}

static void oodle_scan_guest_vm(void)
{
    mach_vm_address_t addr = 0x100000000ULL;
    while (addr < 0x700000000000ULL && !atomic_load_explicit(&g_oodle_done, memory_order_acquire)) {
        mach_vm_size_t sz = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t obj = MACH_PORT_NULL;
        if (mach_vm_region(mach_task_self(), &addr, &sz, VM_REGION_BASIC_INFO_64,
                           (vm_region_info_t)&info, &cnt, &obj) != KERN_SUCCESS) {
            break;
        }
        if ((info.protection & VM_PROT_READ) && sz >= 0x1000 && addr >= 0x100000000ULL) {
            try_arm_oodle_jit_at(addr);
        }
        if (sz == 0) break;
        addr += sz;
    }
}

static void *oodle_watcher_thread(void *arg)
{
    (void)arg;
    for (int attempt = 0; attempt < 240 && !atomic_load_explicit(&g_oodle_done, memory_order_acquire); attempt++) {
        if (!atomic_load_explicit(&g_oodle_ec_armed, memory_order_acquire)) {
            oodle_arm_ec_entry_page();
        }
        if (atomic_load_explicit(&g_oodle_ec_armed, memory_order_acquire)) {
            oodle_scan_guest_vm();
        }
        if (!atomic_load_explicit(&g_oodle_done, memory_order_acquire)) {
            usleep(attempt < 60 ? 50000 : 250000);
        }
    }
    return NULL;
}

static void oodle_log_summary_atexit(void)
{
    if (!g_oodle_debug_enabled && !g_debug_enabled) return;
    uint64_t nh = atomic_load_explicit(&g_oodle_stat_native_hits, memory_order_relaxed);
    uint64_t nb = atomic_load_explicit(&g_oodle_stat_native_bytes, memory_order_relaxed);
    uint64_t fa = atomic_load_explicit(&g_oodle_stat_fb_args, memory_order_relaxed);
    uint64_t fh = atomic_load_explicit(&g_oodle_stat_fb_header, memory_order_relaxed);
    uint64_t fd = atomic_load_explicit(&g_oodle_stat_fb_decode, memory_order_relaxed);
    if (nh || fa || fh || fd) {
        fprintf(stderr, "[bo6-ca] Oodle ARM64 stats: native_hits=%llu native_MB=%.2f fb_args=%llu fb_header=%llu fb_decode=%llu\n",
                (unsigned long long)nh, (double)nb / 1e6,
                (unsigned long long)fa, (unsigned long long)fh, (unsigned long long)fd);
        fflush(stderr);
    }
}

static void oodle_jit_arm_ec_and_scan(void)
{
    if (oodle_arm_ec_entry_page()) {
        oodle_scan_guest_vm();
    }
    if (!atomic_load_explicit(&g_oodle_done, memory_order_acquire)) {
        pthread_t th;
        if (pthread_create(&th, NULL, oodle_watcher_thread, NULL) == 0) {
            pthread_detach(th);
        }
    }
}
#endif

static void try_patch_bink_at(uint64_t base)
{
    if (g_bink_done) return;
    uint8_t hdr[0x400];
    if (!safe_read(base, hdr, sizeof(hdr))) return;
    if (hdr[0] != 'M' || hdr[1] != 'Z') return;
    uint32_t pe = 0;
    memcpy(&pe, hdr + 0x3c, 4);
    if (pe > 0x200) return;
    if (hdr[pe] != 'P' || hdr[pe + 1] != 'E' || hdr[pe + 2] != 0 || hdr[pe + 3] != 0) return;
    uint16_t magic = 0;
    memcpy(&magic, hdr + pe + 24, 2);
    if (magic != 0x20b) return;

    uint32_t img_sz = 0;
    memcpy(&img_sz, hdr + pe + 24 + 56, 4);
    if (img_sz < 0x10000U || img_sz > 0x20000000U) img_sz = 0x100000U;

    uint32_t exp_rva = 0, exp_sz = 0;
    memcpy(&exp_rva, hdr + pe + 24 + 112, 4);
    memcpy(&exp_sz,  hdr + pe + 24 + 116, 4);
    if (!exp_rva || exp_sz < 40) return;

    uint32_t exp_dir[10];
    if (!safe_read(base + exp_rva, exp_dir, sizeof(exp_dir))) return;
    char dll_name[64];
    memset(dll_name, 0, sizeof(dll_name));
    if (!safe_read(base + exp_dir[3], dll_name, sizeof(dll_name) - 1)) return;
    if (strncasecmp(dll_name, "bink2w64", 8) != 0) return;

    uint32_t nnames = exp_dir[6];
    uint32_t funcs_rva = exp_dir[7], names_rva = exp_dir[8], ords_rva = exp_dir[9];
    if (nnames == 0 || nnames > 512) return;

    uint64_t va_doframe = 0, va_asyncmulti = 0, va_skip = 0;
    for (uint32_t i = 0; i < nnames; i++) {
        uint32_t nrva = 0;
        if (!safe_read(base + names_rva + i * 4, &nrva, 4)) continue;
        char fname[64];
        memset(fname, 0, sizeof(fname));
        if (!safe_read(base + nrva, fname, sizeof(fname) - 1)) continue;
        uint16_t ord = 0;
        uint32_t frva = 0;
        if (!safe_read(base + ords_rva + i * 2, &ord, 2)) continue;
        if (!safe_read(base + funcs_rva + (uint32_t)ord * 4, &frva, 4)) continue;
        if (strcmp(fname, "BinkDoFrame") == 0) va_doframe = base + frva;
        else if (strcmp(fname, "BinkDoFrameAsyncMulti") == 0) va_asyncmulti = base + frva;
        else if (strcmp(fname, "BinkShouldSkip") == 0) va_skip = base + frva;
    }
    if (!va_doframe || !va_asyncmulti) return;

    int64_t rel = (int64_t)va_doframe - (int64_t)(va_asyncmulti + 9);
    if (g_bink_jit_enabled) {
        if (!g_decode_insn_patched) return; /* wait until framework_init hooks decode_insn */
        if (rel < -2147483647LL || rel > 2147483647LL) return;
        g_bink_va_doframe = va_doframe;
        g_bink_va_asyncmulti = va_asyncmulti;
        g_bink_va_skip = va_skip;
        g_bink_async_rel32 = (int32_t)rel;
        g_bo6_bink_jit_size = (uint64_t)img_sz;
        atomic_thread_fence(memory_order_release);
        atomic_store_explicit(&g_bo6_bink_jit_base, base, memory_order_release);
        invalidate_guest_code(va_asyncmulti, 19);
        if (va_skip) invalidate_guest_code(va_skip, 4);
        fprintf(stderr, "[bo6-ca] armed zero-write JIT Bink2 sync decode fix (base=0x%llx, size=0x%x)\n",
                (unsigned long long)base, img_sz);
        fflush(stderr);
        g_bink_done = 1;
        return;
    }

    int patched = 0;
    if (rel >= -2147483647LL && rel <= 2147483647LL) {
        int32_t rel32 = (int32_t)rel;
        uint8_t stub[19] = {
            0x48, 0x83, 0xEC, 0x28,
            0xE8, 0, 0, 0, 0,
            0x48, 0x83, 0xC4, 0x28,
            0xB8, 0x01, 0x00, 0x00, 0x00,
            0xC3
        };
        memcpy(stub + 5, &rel32, 4);
        if (patch_bytes(va_asyncmulti, stub, sizeof(stub), 1) == BO6_PATCH_OK) {
            invalidate_guest_code(va_asyncmulti, sizeof(stub));
            patched++;
        }
    } else {
        uint8_t stub[26] = {
            0x48, 0x83, 0xEC, 0x28,
            0x48, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0,
            0xFF, 0xD0,
            0x48, 0x83, 0xC4, 0x28,
            0xB8, 0x01, 0x00, 0x00, 0x00,
            0xC3
        };
        memcpy(stub + 6, &va_doframe, 8);
        if (patch_bytes(va_asyncmulti, stub, sizeof(stub), 1) == BO6_PATCH_OK) {
            invalidate_guest_code(va_asyncmulti, sizeof(stub));
            patched++;
        }
    }
    if (patched > 0) {
        fprintf(stderr, "[bo6-ca] applied opt-in Bink2 sync decode fix\n");
        fflush(stderr);
        g_bink_done = 1;
    }
}

static void *bink_patch_thread(void *arg)
{
    (void)arg;
    for (int attempt = 0; attempt < 240 && !g_bink_done; attempt++) {
        mach_vm_address_t addr = 0x100000000ULL;
        while (addr < 0x700000000000ULL && !g_bink_done) {
            mach_vm_size_t sz = 0;
            vm_region_basic_info_data_64_t info;
            mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
            mach_port_t obj = MACH_PORT_NULL;
            if (mach_vm_region(mach_task_self(), &addr, &sz, VM_REGION_BASIC_INFO_64,
                               (vm_region_info_t)&info, &cnt, &obj) != KERN_SUCCESS) {
                break;
            }
            if ((info.protection & VM_PROT_READ) && sz >= 0x1000 && addr >= 0x100000000ULL) {
                try_patch_bink_at(addr);
            }
            if (sz == 0) break;
            addr += sz;
        }
        if (!g_bink_done) usleep(attempt < 60 ? 50000 : 250000);
    }
    return NULL;
}

/* --- Shadow-mapped ARM64X PE -> real Wine DLL .hexpthk & FF 25 redirect --- */
static int read_pe_export_name_and_size(uint64_t base, char *out_name, size_t out_sz, uint32_t *out_img_sz)
{
    uint8_t hdr[0x400];
    if (!safe_read(base, hdr, sizeof(hdr))) return 0;
    if (hdr[0] != 'M' || hdr[1] != 'Z') return 0;
    uint32_t pe = 0;
    memcpy(&pe, hdr + 0x3c, 4);
    if (pe > 0x200) return 0;
    if (hdr[pe] != 'P' || hdr[pe + 1] != 'E' || hdr[pe + 2] != 0 || hdr[pe + 3] != 0) return 0;
    uint16_t magic = 0;
    memcpy(&magic, hdr + pe + 24, 2);
    if (magic != 0x20b) return 0;

    uint32_t img_sz = 0, exp_rva = 0, name_rva = 0;
    memcpy(&img_sz,  hdr + pe + 24 + 56, 4);
    memcpy(&exp_rva, hdr + pe + 24 + 112, 4);
    if (img_sz < 0x2000 || img_sz > 0x10000000U || !exp_rva || exp_rva + 16 >= img_sz) return 0;
    if (!safe_read(base + exp_rva + 12, &name_rva, 4) || !name_rva || name_rva >= img_sz) return 0;
    memset(out_name, 0, out_sz);
    if (!safe_read(base + name_rva, out_name, out_sz - 1)) return 0;
    if (out_img_sz) *out_img_sz = img_sz;
    return out_name[0] != '\0';
}

static uint64_t find_real_wine_dll(const char *want_name, uint32_t want_img_sz)
{
    mach_vm_address_t addr = 0x600000000000ULL;
    while (addr < 0x700000000000ULL) {
        mach_vm_size_t sz = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t obj = MACH_PORT_NULL;
        if (mach_vm_region(mach_task_self(), &addr, &sz,
                           VM_REGION_BASIC_INFO_64,
                           (vm_region_info_t)&info, &cnt, &obj) != KERN_SUCCESS) {
            break;
        }
        if ((info.protection & VM_PROT_READ) && sz >= 0x1000 && (addr & 0xFFFFULL) == 0) {
            uint8_t mz[2];
            if (safe_read(addr, mz, 2) && mz[0] == 'M' && mz[1] == 'Z') {
                char nm[64];
                uint32_t isz = 0;
                if (read_pe_export_name_and_size(addr, nm, sizeof(nm), &isz) &&
                    isz == want_img_sz && strcasecmp(nm, want_name) == 0) {
                    return (uint64_t)addr;
                }
            }
        }
        if (sz == 0) break;
        addr += sz;
    }
    return 0;
}

static uint64_t find_real_wine_dll_by_sig(uint32_t want_img_sz, uint16_t want_nsec,
                                          uint32_t want_entry, uint32_t want_hex_va,
                                          uint32_t want_hex_vsz, char *out_name, size_t out_sz)
{
    mach_vm_address_t addr = 0x600000000000ULL;
    while (addr < 0x700000000000ULL) {
        mach_vm_size_t sz = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t obj = MACH_PORT_NULL;
        if (mach_vm_region(mach_task_self(), &addr, &sz,
                           VM_REGION_BASIC_INFO_64,
                           (vm_region_info_t)&info, &cnt, &obj) != KERN_SUCCESS) {
            break;
        }
        if ((info.protection & VM_PROT_READ) && sz >= 0x1000 && (addr & 0xFFFFULL) == 0) {
            uint8_t hdr[0x400];
            if (safe_read(addr, hdr, sizeof(hdr)) && hdr[0] == 'M' && hdr[1] == 'Z') {
                uint32_t pe = 0;
                memcpy(&pe, hdr + 0x3c, 4);
                if (pe <= 0x200 && hdr[pe] == 'P' && hdr[pe + 1] == 'E' &&
                    hdr[pe + 2] == 0 && hdr[pe + 3] == 0) {
                    uint16_t nsec = 0, opt_sz = 0, magic = 0;
                    uint32_t entry = 0, isz = 0;
                    memcpy(&nsec,   hdr + pe + 6, 2);
                    memcpy(&opt_sz, hdr + pe + 20, 2);
                    memcpy(&magic,  hdr + pe + 24, 2);
                    memcpy(&entry,  hdr + pe + 24 + 16, 4);
                    memcpy(&isz,    hdr + pe + 24 + 56, 4);
                    if (magic == 0x20b && isz == want_img_sz &&
                        nsec == want_nsec && entry == want_entry && nsec <= 32) {
                        uint32_t sec_off = pe + 24U + (uint32_t)opt_sz;
                        for (uint16_t i = 0; i < nsec; i++) {
                            uint8_t sec[40];
                            if (!safe_read(addr + sec_off + (uint32_t)i * 40U, sec, sizeof(sec))) break;
                            if (memcmp(sec, ".hexpthk", 8) == 0) {
                                uint32_t hvsz = 0, hva = 0;
                                memcpy(&hvsz, sec + 8, 4);
                                memcpy(&hva,  sec + 12, 4);
                                if (hva == want_hex_va && hvsz == want_hex_vsz) {
                                    if (out_name && out_sz > 0) {
                                        if (!read_pe_export_name_and_size(addr, out_name, out_sz, NULL)) {
                                            snprintf(out_name, out_sz, "arm64x-0x%x", isz);
                                        }
                                    }
                                    return (uint64_t)addr;
                                }
                                break;
                            }
                        }
                    }
                }
            }
        }
        if (sz == 0) break;
        addr += sz;
    }
    return 0;
}

static uint32_t patch_shadow_pe_stubs(uint64_t scan, uint64_t real_base,
                                      uint32_t text_va, uint32_t text_vsz,
                                      uint32_t hex_va, uint32_t hex_vsz,
                                      uint32_t rdata_va, uint32_t rdata_vsz,
                                      uint64_t fault_rip, uint64_t *matched_slot_rva_io,
                                      uint32_t *out_ff25_patched)
{
    uint32_t patched_hex = 0, patched_ff25 = 0;
    for (uint32_t off = 0; off + 16U <= hex_vsz; off += 16U) {
        uint64_t slot_va = scan + (uint64_t)hex_va + (uint64_t)off;
        uint8_t thk[16];
        if (!safe_read(slot_va, thk, sizeof(thk))) break;
        if ((thk[0] == 0x48 || thk[0] == 0x47) && thk[1] == 0x8B && thk[2] == 0xC4 && thk[9] == 0xE9) {
            if (matched_slot_rva_io && !*matched_slot_rva_io && fault_rip) {
                int32_t rel = 0;
                memcpy(&rel, thk + 10, 4);
                uint64_t tgt = slot_va + 14ULL + (int64_t)rel;
                if (fault_rip >= tgt && fault_rip <= tgt + 8ULL) {
                    *matched_slot_rva_io = (uint64_t)hex_va + (uint64_t)off;
                }
            }
            uint64_t real_slot = real_base + (uint64_t)hex_va + (uint64_t)off;
            uint8_t tramp[16] = {
                0x48, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0,
                0xFF, 0xE0,
                0xCC, 0xCC, 0xCC, 0xCC
            };
            memcpy(tramp + 2, &real_slot, 8);
            if (mach_vm_write(mach_task_self(), slot_va, (vm_offset_t)tramp, sizeof(tramp)) == KERN_SUCCESS ||
                patch_bytes(slot_va, tramp, sizeof(tramp), 1) == BO6_PATCH_OK) {
                patched_hex++;
            }
        }
    }
    if (g_shadow_ff25_enabled && text_va && text_vsz >= 16U && rdata_va && rdata_vsz) {
        for (uint32_t off = 0; off + 16U <= text_vsz; off += 16U) {
            uint64_t slot_va = scan + (uint64_t)text_va + (uint64_t)off;
            uint8_t st[16];
            if (!safe_read(slot_va, st, sizeof(st))) break;
            if (st[0] != 0xFF || st[1] != 0x25) continue;
            int32_t disp = 0;
            memcpy(&disp, st + 2, 4);
            int64_t tgt_rva = (int64_t)text_va + (int64_t)off + 6LL + (int64_t)disp;
            if (tgt_rva < (int64_t)rdata_va || tgt_rva >= (int64_t)(rdata_va + rdata_vsz)) continue;
            int pad_ok = 1;
            for (int k = 6; k < 12; k++) {
                if (st[k] != 0x00 && st[k] != 0x90 && st[k] != 0xCC) { pad_ok = 0; break; }
            }
            if (!pad_ok) continue;
            uint64_t real_slot = real_base + (uint64_t)text_va + (uint64_t)off;
            uint8_t tramp[16] = {
                0x48, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0,
                0xFF, 0xE0,
                0xCC, 0xCC, 0xCC, 0xCC
            };
            memcpy(tramp + 2, &real_slot, 8);
            if (mach_vm_write(mach_task_self(), slot_va, (vm_offset_t)tramp, sizeof(tramp)) == KERN_SUCCESS ||
                patch_bytes(slot_va, tramp, sizeof(tramp), 1) == BO6_PATCH_OK) {
                patched_ff25++;
            }
        }
    }
    if (out_ff25_patched) *out_ff25_patched = patched_ff25;
    return patched_hex;
}

#define SHADOW_CACHE_SLOTS    32U
#define NONSHADOW_CACHE_SLOTS 64U
#define NONSHADOW_RANGE_SLOTS 32U
typedef struct {
    atomic_ullong base;
    atomic_ullong end;
    atomic_ullong vm_gen;
} NonShadowRange;
static atomic_ullong  g_shadow_seen_base[SHADOW_CACHE_SLOTS];
static atomic_ullong  g_nonshadow_64k[NONSHADOW_CACHE_SLOTS];
static atomic_ullong  g_nonshadow_64k_gen[NONSHADOW_CACHE_SLOTS];
static atomic_uint    g_nonshadow_next = 0;
static NonShadowRange g_nonshadow_ranges[NONSHADOW_RANGE_SLOTS];
static atomic_uint    g_nonshadow_range_next = 0;
static atomic_ullong  g_nonshadow_std140_gen = 0;
static atomic_ullong  g_nonshadow_std180_gen = 0;
static atomic_uint    g_shadow_lock = 0;

static void record_nonshadow_range(uint64_t base, uint64_t end, uint64_t vm_gen)
{
    if (base < 0x10000ULL || end <= base) return;
    if (atomic_load_explicit(&g_bo6_rwx_vm_gen, memory_order_acquire) != vm_gen) return;
    for (uint32_t i = 0; i < NONSHADOW_RANGE_SLOTS; i++) {
        uint64_t b = atomic_load_explicit(&g_nonshadow_ranges[i].base, memory_order_acquire);
        if (b == base) {
            uint64_t e = atomic_load_explicit(&g_nonshadow_ranges[i].end, memory_order_relaxed);
            uint64_t g = atomic_load_explicit(&g_nonshadow_ranges[i].vm_gen, memory_order_relaxed);
            if (e == end && g == vm_gen) return;
            atomic_store_explicit(&g_nonshadow_ranges[i].base, 0ULL, memory_order_release);
            atomic_store_explicit(&g_nonshadow_ranges[i].end, end, memory_order_relaxed);
            atomic_store_explicit(&g_nonshadow_ranges[i].vm_gen, vm_gen, memory_order_relaxed);
            atomic_store_explicit(&g_nonshadow_ranges[i].base, base, memory_order_release);
            return;
        }
    }
    uint32_t idx = atomic_fetch_add_explicit(&g_nonshadow_range_next, 1U, memory_order_relaxed) % NONSHADOW_RANGE_SLOTS;
    atomic_store_explicit(&g_nonshadow_ranges[idx].base, 0ULL, memory_order_release);
    atomic_store_explicit(&g_nonshadow_ranges[idx].end, end, memory_order_relaxed);
    atomic_store_explicit(&g_nonshadow_ranges[idx].vm_gen, vm_gen, memory_order_relaxed);
    atomic_store_explicit(&g_nonshadow_ranges[idx].base, base, memory_order_release);
}

/* Verify whether a PE32+ image mapped at `cand` contains `pc` and has NO `.hexpthk`
 * section (normal x64 game EXE/DLL, never an ARM64EC Wine shadow PE). If so, cache
 * `[cand, cand + SizeOfImage)` stamped with `vm_gen` so subsequent bo6_perm_query_c()
 * calls skip safe_read() completely with zero Mach traps. */
static int try_cache_nonshadow_pe_at(uint64_t cand, uint64_t pc, uint64_t vm_gen)
{
    uint8_t hdr[0x400];
    if (!safe_read(cand, hdr, sizeof(hdr))) return 0;
    if (hdr[0] != 'M' || hdr[1] != 'Z') return 0;
    uint32_t pe = 0;
    memcpy(&pe, hdr + 0x3c, 4);
    if (pe > 0x200U) return 0;
    if (hdr[pe] != 'P' || hdr[pe + 1] != 'E' || hdr[pe + 2] != 0 || hdr[pe + 3] != 0) return 0;
    uint16_t nsec = 0, opt_sz = 0, chars = 0, magic = 0;
    uint32_t img_sz = 0;
    memcpy(&nsec,   hdr + pe + 6, 2);
    memcpy(&opt_sz, hdr + pe + 20, 2);
    memcpy(&chars,  hdr + pe + 22, 2);
    memcpy(&magic,  hdr + pe + 24, 2);
    memcpy(&img_sz, hdr + pe + 24 + 56, 4);
    if (magic != 0x20bU || nsec == 0U || nsec > 32U ||
        img_sz < 0x2000U || img_sz > 0x80000000U) {
        return 0;
    }
    if ((chars & 0x2000U) == 0U) {
        /* Main executable (IMAGE_FILE_DLL == 0): record [cand, cand + img_sz) once. */
        if (atomic_load_explicit(&g_main_exe_base, memory_order_acquire) == 0ULL &&
            atomic_exchange_explicit(&g_main_exe_lock, 1U, memory_order_acquire) == 0U) {
            if (atomic_load_explicit(&g_main_exe_base, memory_order_relaxed) == 0ULL) {
                atomic_store_explicit(&g_main_exe_end, cand + (uint64_t)img_sz, memory_order_relaxed);
                atomic_store_explicit(&g_main_exe_base, cand, memory_order_release);
            }
            atomic_store_explicit(&g_main_exe_lock, 0U, memory_order_release);
        }
    }

    uint32_t sec_off = pe + 24U + (uint32_t)opt_sz;
    for (uint16_t i = 0; i < nsec; i++) {
        uint8_t sec[40];
        if (!safe_read(cand + sec_off + (uint32_t)i * 40U, sec, sizeof(sec))) return 0;
        if (memcmp(sec, ".hexpthk", 8) == 0) {
            return 0; /* ARM64EC Wine PE / shadow PE — never cache as non-shadow */
        }
    }
    record_nonshadow_range(cand, cand + (uint64_t)img_sz, vm_gen);
    return (pc >= cand && pc < cand + (uint64_t)img_sz) ? 1 : 0;
}

static void try_redirect_shadow_pe_prejit(uint64_t pc)
{
    uint64_t cur_vm_gen = atomic_load_explicit(&g_bo6_rwx_vm_gen, memory_order_acquire);

    /* Fast O(1) non-shadow PE range check (zero Mach traps on game EXE & Themida/normal DLLs). */
    for (uint32_t i = 0; i < NONSHADOW_RANGE_SLOTS; i++) {
        uint64_t b = atomic_load_explicit(&g_nonshadow_ranges[i].base, memory_order_acquire);
        if (b == 0ULL) continue;
        uint64_t e = atomic_load_explicit(&g_nonshadow_ranges[i].end, memory_order_relaxed);
        uint64_t g = atomic_load_explicit(&g_nonshadow_ranges[i].vm_gen, memory_order_relaxed);
        atomic_thread_fence(memory_order_acquire);
        if (atomic_load_explicit(&g_nonshadow_ranges[i].base, memory_order_relaxed) == b &&
            g == cur_vm_gen && pc >= b && pc < e) {
            return;
        }
    }

    /* One-time per-VM-epoch discovery of standard Win64 EXE (0x140000000) / DLL (0x180000000)
     * images so even addresses >2 MB past image base (e.g. 28 MB .themida) hit O(1) cache. */
    if (pc >= 0x140000000ULL && pc < 0x180000000ULL) {
        if (atomic_load_explicit(&g_nonshadow_std140_gen, memory_order_acquire) != cur_vm_gen) {
            atomic_store_explicit(&g_nonshadow_std140_gen, cur_vm_gen, memory_order_release);
            if (try_cache_nonshadow_pe_at(0x140000000ULL, pc, cur_vm_gen)) return;
        }
    } else if (pc >= 0x180000000ULL && pc < 0x200000000ULL) {
        if (atomic_load_explicit(&g_nonshadow_std180_gen, memory_order_acquire) != cur_vm_gen) {
            atomic_store_explicit(&g_nonshadow_std180_gen, cur_vm_gen, memory_order_release);
            if (try_cache_nonshadow_pe_at(0x180000000ULL, pc, cur_vm_gen)) return;
        }
    }

    uint64_t pc64k = pc & ~0xFFFFULL;
    for (uint32_t i = 0; i < NONSHADOW_CACHE_SLOTS; i++) {
        uint64_t b = atomic_load_explicit(&g_nonshadow_64k[i], memory_order_acquire);
        if (b == 0ULL) continue;
        if (b == pc64k) {
            uint64_t g = atomic_load_explicit(&g_nonshadow_64k_gen[i], memory_order_relaxed);
            atomic_thread_fence(memory_order_acquire);
            if (atomic_load_explicit(&g_nonshadow_64k[i], memory_order_relaxed) == b &&
                g == cur_vm_gen) {
                return;
            }
        }
    }

    uint8_t probe[12];
    if (!safe_read(pc, probe, sizeof(probe))) return;
    int is_ff25 = (probe[0] == 0xFF && probe[1] == 0x25);
    int is_hex  = ((probe[0] == 0x48 || probe[0] == 0x47) &&
                   probe[1] == 0x8B && probe[2] == 0xC4 && probe[9] == 0xE9);
    if (!is_ff25 && !is_hex) return;

    uint64_t scan = pc64k;
    int found_pe = 0;
    for (int step = 0; step < 32 && scan >= 0x10000ULL; step++, scan -= 0x10000ULL) {
        for (uint32_t i = 0; i < SHADOW_CACHE_SLOTS; i++) {
            uint64_t b = atomic_load_explicit(&g_shadow_seen_base[i], memory_order_acquire);
            if (b == scan) return;
            if (b == 0ULL) break;
        }
        uint8_t mz[2];
        if (!safe_read(scan, mz, 2) || mz[0] != 'M' || mz[1] != 'Z') continue;

        uint8_t hdr[0x400];
        if (!safe_read(scan, hdr, sizeof(hdr))) continue;
        uint32_t pe = 0;
        memcpy(&pe, hdr + 0x3c, 4);
        if (pe > 0x200) continue;
        if (hdr[pe] != 'P' || hdr[pe + 1] != 'E' || hdr[pe + 2] != 0 || hdr[pe + 3] != 0) continue;
        uint16_t nsec = 0, opt_sz = 0, magic = 0;
        uint32_t entry = 0, img_sz = 0;
        memcpy(&nsec,   hdr + pe + 6, 2);
        memcpy(&opt_sz, hdr + pe + 20, 2);
        memcpy(&magic,  hdr + pe + 24, 2);
        memcpy(&entry,  hdr + pe + 24 + 16, 4);
        memcpy(&img_sz, hdr + pe + 24 + 56, 4);
        if (magic != 0x20b || nsec == 0 || nsec > 32 || img_sz < 0x2000 || img_sz > 0x80000000U) continue;
        if (pc >= scan + (uint64_t)img_sz) break;
        found_pe = 1;

        uint32_t text_va = 0, text_vsz = 0, hex_va = 0, hex_vsz = 0, rdata_va = 0, rdata_vsz = 0;
        uint32_t sec_off = pe + 24U + (uint32_t)opt_sz;
        for (uint16_t i = 0; i < nsec; i++) {
            uint8_t sec[40];
            if (!safe_read(scan + sec_off + (uint32_t)i * 40U, sec, sizeof(sec))) break;
            if (memcmp(sec, ".text\0\0\0", 8) == 0 && !text_va) {
                memcpy(&text_vsz, sec + 8, 4);
                memcpy(&text_va,  sec + 12, 4);
            } else if (memcmp(sec, ".hexpthk", 8) == 0) {
                memcpy(&hex_vsz, sec + 8, 4);
                memcpy(&hex_va,  sec + 12, 4);
            } else if (memcmp(sec, ".rdata\0\0", 8) == 0 && !rdata_va) {
                memcpy(&rdata_vsz, sec + 8, 4);
                memcpy(&rdata_va,  sec + 12, 4);
            }
        }

        while (atomic_exchange_explicit(&g_shadow_lock, 1, memory_order_acquire) != 0) {}
        int already = 0;
        int free_slot = -1;
        for (uint32_t i = 0; i < SHADOW_CACHE_SLOTS; i++) {
            uint64_t b = atomic_load_explicit(&g_shadow_seen_base[i], memory_order_relaxed);
            if (b == scan) { already = 1; break; }
            if (b == 0ULL && free_slot < 0) { free_slot = (int)i; break; }
        }
        if (already) {
            atomic_store_explicit(&g_shadow_lock, 0, memory_order_release);
            return;
        }
        if (!hex_va || hex_vsz < 16 || hex_va + hex_vsz > img_sz) {
            record_nonshadow_range(scan, scan + (uint64_t)img_sz, cur_vm_gen);
            if (free_slot >= 0) {
                atomic_store_explicit(&g_shadow_seen_base[free_slot], scan, memory_order_release);
            }
            atomic_store_explicit(&g_shadow_lock, 0, memory_order_release);
            return;
        }

        char dll_name[64];
        memset(dll_name, 0, sizeof(dll_name));
        uint64_t real_base = 0;
        if (read_pe_export_name_and_size(scan, dll_name, sizeof(dll_name), NULL)) {
            real_base = find_real_wine_dll(dll_name, img_sz);
        }
        if (!real_base) {
            real_base = find_real_wine_dll_by_sig(img_sz, nsec, entry, hex_va, hex_vsz,
                                                  dll_name, sizeof(dll_name));
        }
        if (real_base) {
            uint32_t ff25_cnt = 0;
            uint32_t hex_cnt = patch_shadow_pe_stubs(scan, real_base, text_va, text_vsz,
                                                     hex_va, hex_vsz, rdata_va, rdata_vsz,
                                                     0, NULL, &ff25_cnt);
            if (hex_cnt > 0 || ff25_cnt > 0) {
                char buf[220];
                int l = snprintf(buf, sizeof(buf),
                    "[bo6-ca] pre-redirected shadow PE %s (base=0x%llx -> real=0x%llx, hex=%u, ff25=%u)\n",
                    dll_name[0] ? dll_name : "unknown", (unsigned long long)scan,
                    (unsigned long long)real_base, hex_cnt, ff25_cnt);
                if (l > 0 && (size_t)l < sizeof(buf)) (void)write(STDERR_FILENO, buf, (size_t)l);
            }
        }
        if (free_slot >= 0) {
            atomic_store_explicit(&g_shadow_seen_base[free_slot], scan, memory_order_release);
        }
        atomic_store_explicit(&g_shadow_lock, 0, memory_order_release);
        return;
    }
    if (!found_pe) {
        uint32_t idx = atomic_fetch_add_explicit(&g_nonshadow_next, 1U, memory_order_relaxed) % NONSHADOW_CACHE_SLOTS;
        atomic_store_explicit(&g_nonshadow_64k[idx], 0ULL, memory_order_release);
        atomic_store_explicit(&g_nonshadow_64k_gen[idx], cur_vm_gen, memory_order_relaxed);
        atomic_store_explicit(&g_nonshadow_64k[idx], pc64k, memory_order_release);
    }
}

static uint64_t redirect_shadow_pe_to_real(uint64_t fault_rip, uint64_t rdi, uint32_t mach_thread)
{
    if (fault_rip < 0x10000ULL || fault_rip >= 0x600000000000ULL) return 0;

    uint64_t scan = fault_rip & ~0xFFFFULL;
    for (int step = 0; step < 32 && scan >= 0x10000ULL; step++, scan -= 0x10000ULL) {
        uint8_t mz[2];
        if (!safe_read(scan, mz, 2) || mz[0] != 'M' || mz[1] != 'Z') continue;

        uint8_t hdr[0x400];
        if (!safe_read(scan, hdr, sizeof(hdr))) continue;
        uint32_t pe = 0;
        memcpy(&pe, hdr + 0x3c, 4);
        if (pe > 0x200) continue;
        if (hdr[pe] != 'P' || hdr[pe + 1] != 'E' || hdr[pe + 2] != 0 || hdr[pe + 3] != 0) continue;
        uint16_t magic = 0, nsec = 0, opt_sz = 0;
        uint32_t entry = 0, img_sz = 0;
        memcpy(&nsec,   hdr + pe + 6, 2);
        memcpy(&opt_sz, hdr + pe + 20, 2);
        memcpy(&magic,  hdr + pe + 24, 2);
        memcpy(&entry,  hdr + pe + 24 + 16, 4);
        memcpy(&img_sz, hdr + pe + 24 + 56, 4);
        if (magic != 0x20b || nsec == 0 || nsec > 32 || img_sz < 0x2000 || img_sz > 0x10000000U) continue;
        if (fault_rip >= scan + (uint64_t)img_sz) break;

        uint32_t text_va = 0, text_vsz = 0, hex_va = 0, hex_vsz = 0, rdata_va = 0, rdata_vsz = 0;
        uint32_t sec_off = pe + 24U + (uint32_t)opt_sz;
        for (uint16_t i = 0; i < nsec; i++) {
            uint8_t sec[40];
            if (!safe_read(scan + sec_off + (uint32_t)i * 40U, sec, sizeof(sec))) break;
            if (memcmp(sec, ".text\0\0\0", 8) == 0 && !text_va) {
                memcpy(&text_vsz, sec + 8, 4);
                memcpy(&text_va,  sec + 12, 4);
            } else if (memcmp(sec, ".hexpthk", 8) == 0) {
                memcpy(&hex_vsz, sec + 8, 4);
                memcpy(&hex_va,  sec + 12, 4);
            } else if (memcmp(sec, ".rdata\0\0", 8) == 0 && !rdata_va) {
                memcpy(&rdata_vsz, sec + 8, 4);
                memcpy(&rdata_va,  sec + 12, 4);
            }
        }
        if (!hex_va || hex_vsz < 16 || hex_va + hex_vsz > img_sz) return 0;

        char dll_name[64];
        memset(dll_name, 0, sizeof(dll_name));
        uint64_t real_base = 0;
        if (read_pe_export_name_and_size(scan, dll_name, sizeof(dll_name), NULL)) {
            real_base = find_real_wine_dll(dll_name, img_sz);
        }
        if (!real_base) {
            real_base = find_real_wine_dll_by_sig(img_sz, nsec, entry, hex_va, hex_vsz,
                                                  dll_name, sizeof(dll_name));
        }
        if (!real_base) return 0;

        uint64_t matched_slot_rva = 0;
        if (rdi >= scan + hex_va && rdi + 14ULL <= scan + hex_va + hex_vsz &&
            ((rdi - (scan + hex_va)) & 0xFULL) == 0) {
            matched_slot_rva = rdi - scan;
        }

        uint32_t ff25_patched = 0;
        uint32_t patched_slots = patch_shadow_pe_stubs(scan, real_base, text_va, text_vsz,
                                                       hex_va, hex_vsz, rdata_va, rdata_vsz,
                                                       fault_rip, &matched_slot_rva, &ff25_patched);
        if ((patched_slots > 0 || ff25_patched > 0) && g_orig_invalidate_region) {
            uint64_t pg = (scan + (uint64_t)hex_va) & ~0xFFFULL;
            uint64_t end = (scan + (uint64_t)hex_va + (uint64_t)hex_vsz + 0xFFFULL) & ~0xFFFULL;
            g_orig_invalidate_region(mach_thread, pg, end - pg);
            if (ff25_patched > 0 && text_va && text_vsz) {
                uint64_t tpg = (scan + (uint64_t)text_va) & ~0xFFFULL;
                uint64_t tend = (scan + (uint64_t)text_va + (uint64_t)text_vsz + 0xFFFULL) & ~0xFFFULL;
                g_orig_invalidate_region(mach_thread, tpg, tend - tpg);
            }
        }

        if (matched_slot_rva) {
            if (atomic_fetch_add(&g_shadow_pe_hits, 1) < 16) {
                char buf[160];
                int n = 0;
                const char *p1 = "[bo6-ca] redirected shadow PE ";
                while (*p1) buf[n++] = *p1++;
                for (int k = 0; k < 31 && dll_name[k] >= 0x20 && dll_name[k] < 0x7f; k++) {
                    buf[n++] = dll_name[k];
                }
                const char *p2 = " -> real 0x";
                while (*p2) buf[n++] = *p2++;
                log_hex64(buf + n, real_base);
                n += 16;
                buf[n++] = '\n';
                (void)write(STDERR_FILENO, buf, (size_t)n);
            }
            return real_base + matched_slot_rva;
        }
        return 0;
    }
    return 0;
}

__attribute__((constructor))
static void bo6_ca_init(void)
{
    /* Master kill switch: BO6_CROSSARCH_NOP=0 -> pure no-op */
    const char *master = getenv("BO6_CROSSARCH_NOP");
    if (master && master[0] == '0') return;

    if (!is_bo6_process()) return;

    /* Ring-0 driver-host mode (winedevice-ec.exe / winedevice.exe with SIL_CROSSARCH_DRV_HOST=1):
     * Enable <200 ns MOV DR0..DR7 + CRn/CLI/STI fast-paths while keeping D3DMetal, Reflex,
     * CoreAudio, Win32u, Winemac, and Bink hooks completely disabled in the service host.
     * In user-mode game processes (g_bo6_is_drv_host == 0), CPL=3 0F 21/0F 23 privilege traps
     * must continue raising STATUS_PRIVILEGED_INSTRUCTION so VMProtect/Arxan anti-emulator
     * __try { mov rax, dr0 } __except checks pass unless explicitly opted in via BO6_CA_DR_EMUL=1. */
    const char *dre = getenv("BO6_CA_DR_EMUL");
    const char *r0e = getenv("BO6_CA_RING0_EMUL");
    if (g_bo6_is_drv_host) {
        g_dr_emul_enabled = !(dre && dre[0] == '0');
        g_ring0_emul_enabled = !(r0e && r0e[0] == '0');
    } else {
        g_dr_emul_enabled = (dre && dre[0] == '1') ? 1 : 0;
        g_ring0_emul_enabled = (r0e && r0e[0] == '1') ? 1 : 0;
    }

    /* Tier A toggles (ABI-independent, default ON except mic/debug) */
    const char *sil_mc = getenv("SIL_MIC_CAPTURE");
    const char *mc = getenv("BO6_MIC_CAPTURE");
    if (sil_mc && sil_mc[0] == '0' && sil_mc[1] == '\0') {
        g_mic_capture_enabled = 0;
        g_mic_forced_off = 1;
    } else if (mc && mc[0] == '1') {
        g_mic_capture_enabled = 1;
    }
    const char *rs = getenv("BO6_REFLEX_SLEEP");
    const char *srs = getenv("SIL_REFLEX_SLEEP");
    if ((rs && rs[0] == '0' && rs[1] == '\0') || (srs && srs[0] == '0' && srs[1] == '\0')) {
        g_reflex_sleep_enabled = 0;
        g_reflex_sleep_patched = 1;
    }
    const char *wmf = getenv("BO6_WINEMAC_FIX");
    if (wmf && wmf[0] == '0') g_wm_flush_patched = 1;
    const char *ssf = getenv("BO6_CA_SIGUSR1_STACK_FIX");
    if (ssf && ssf[0] == '0') g_ntdll_rc_patched = 1;
    const char *pt   = getenv("BO6_PERF_TUNE");
    const char *dopt = getenv("BO6_DISMISS_OPTIMAL");
    if (dopt && dopt[0] != '\0') {
        g_dismiss_optimal_enabled = (dopt[0] == '0') ? 0 : 1;
    } else if (pt && pt[0] == '0') {
        g_dismiss_optimal_enabled = 0;
    }
    const char *af = getenv("BO6_AUTO_FOCUS");
    if (af && af[0] == '0') g_auto_focus_enabled = 0;
    const char *sff = getenv("BO6_CA_SHADOW_FF25");
    if (sff && sff[0] == '0') g_shadow_ff25_enabled = 0;
    const char *ncg = getenv("BO6_CA_NTCTX_GUARD");
    if (ncg && ncg[0] == '0') g_ntctx_guard_enabled = 0;
    const char *uwf = getenv("BO6_CA_UNWIND_FIX");
    if (uwf && uwf[0] == '0') g_unwind_fix_enabled = 0;
    const char *iph = getenv("SIL_IPHLPAPI_STUB_FIX");
    if (!iph || !iph[0]) iph = getenv("BO6_IPHLPAPI_STUB_FIX");
    if (g_bo6_is_drv_host || (iph && iph[0] == '0')) g_iphlpapi_stub_fix_enabled = 0;
    const char *alf = getenv("SIL_CROSSARCH_ALIGN_FAST");
    if (g_bo6_is_drv_host || (alf && alf[0] == '0')) g_align_fast_enabled = 0;
    const char *ntq = getenv("SIL_NTQIT_FAST");
    if (g_bo6_is_drv_host || (ntq && ntq[0] == '0')) g_ntqit_fast_enabled = 0;
    const char *ntq_dbg = getenv("SIL_NTQIT_DEBUG");
    if (ntq_dbg && ntq_dbg[0] && ntq_dbg[0] != '0') g_ntqit_debug_enabled = 1;
    const char *akg = getenv("SIL_ASYNC_KEY_GUARD");
    if (g_bo6_is_drv_host || (akg && akg[0] == '0')) g_async_key_guard_enabled = 0;
    const char *dbg = getenv("BO6_CA_DEBUG");
    if (dbg && dbg[0] && dbg[0] != '0') {
        g_debug_enabled = 1;
        g_reflex_debug_enabled = 1;
        g_ntqit_debug_enabled = 1;
    }
    const char *rdbg = getenv("SIL_REFLEX_DEBUG");
    const char *drdbg = getenv("SIL_DX12_REFLEX_DEBUG");
    if ((rdbg && rdbg[0] && rdbg[0] != '0') ||
        (drdbg && drdbg[0] && drdbg[0] != '0')) {
        g_reflex_debug_enabled = 1;
    }
    const char *ssg = getenv("SIL_SP22_SPLASH_GATE");
    if (g_is_sp22_proc && !g_bo6_is_drv_host) {
        g_sp22_splash_gate_enabled = !(ssg && ssg[0] == '0' && ssg[1] == '\0');
    } else if (!g_bo6_is_drv_host && ssg && ssg[0] == '1' && ssg[1] == '\0') {
        g_sp22_splash_gate_enabled = 1;
    }
    const char *t16 = getenv("SIL_TEB_16K");
    if (g_is_sp22_proc && !g_bo6_is_drv_host) {
        g_teb_16k_enabled = !(t16 && t16[0] == '0' && t16[1] == '\0');
    } else if (!g_bo6_is_drv_host && t16 && t16[0] == '1' && t16[1] == '\0') {
        g_teb_16k_enabled = 1;
    }
    if (!g_dismiss_optimal_enabled && !g_auto_focus_enabled && !g_debug_enabled &&
        !g_sp22_splash_gate_enabled) {
        g_w32_show_patched = 1;
    }

    /* Tier B toggles (strictly gated on SIL_CROSSARCH_ABI=gptk4b4 or SIL_BO6_CA_ABI=gptk4b4) */
    const char *abi = getenv("SIL_CROSSARCH_ABI");
    if (!abi || !abi[0]) abi = getenv("SIL_BO6_CA_ABI");
    g_is_gptk4b4 = (abi && strcmp(abi, "gptk4b4") == 0) ? 1 : 0;
    if (g_is_gptk4b4) {
        const char *spa = getenv("BO6_CA_SP_ALIGN");
        g_bo6_sp_align_enabled = !(spa && spa[0] == '0');
        const char *fsp = getenv("BO6_CA_FS_PROMOTE");
        g_fs_promote_enabled = !(fsp && fsp[0] == '0');
        const char *sse = getenv("BO6_CA_SINGLE_STEP");
        g_ss_enabled = !(sse && sse[0] == '0');
        const char *rwx = getenv("SIL_CROSSARCH_RWX_ELIDE");
        if (!rwx || !rwx[0]) rwx = getenv("BO6_CA_RWX_ELIDE");
        g_rwx_elide_enabled = (!g_bo6_is_drv_host && rwx && rwx[0] == '1') ? 1 : 0;
        const char *rwxs = getenv("SIL_CROSSARCH_RWX_STATS");
        if (rwxs && rwxs[0] == '0') g_rwx_stats_enabled = 0;
        const char *aj = getenv("SIL_CROSSARCH_ALIGN_JIT");
        g_align_jit_enabled = (!g_bo6_is_drv_host && g_align_fast_enabled && !(aj && aj[0] == '0')) ? 1 : 0;
        const char *sf = getenv("SIL_CROSSARCH_SYSCALL_FAST");
        g_syscall_fast_enabled = (!g_bo6_is_drv_host &&
                                  (g_ntqit_fast_enabled || g_async_key_guard_enabled) &&
                                  !(sf && sf[0] == '0')) ? 1 : 0;
        const char *bf_jit = getenv("BO6_BINK_FIX");
        const char *bj = getenv("SIL_BINK_JIT");
        if (!g_bo6_is_drv_host && bf_jit && bf_jit[0] == '1') {
            if (g_is_sp22_proc) {
                g_bink_jit_enabled = !(bj && bj[0] == '0' && bj[1] == '\0');
            } else if (bj && bj[0] == '1' && bj[1] == '\0') {
                g_bink_jit_enabled = 1;
            }
        }
#ifdef SIL_BO6_EMBEDDED_OODLE
        const char *oj = getenv("SIL_OODLE_JIT");
        const char *oa = getenv("SIL_OODLE_ARM64");
        const char *od = getenv("SIL_OODLE_DEBUG");
        if (od && od[0] && od[0] != '0') g_oodle_debug_enabled = 1;
        if (!g_bo6_is_drv_host && !(oa && oa[0] == '0' && oa[1] == '\0')) {
            if (oj && oj[0] == '1' && oj[1] == '\0') {
                g_oodle_jit_enabled = 1;
            } else if (g_is_sp22_proc && !(oj && oj[0] == '0' && oj[1] == '\0')) {
                g_oodle_jit_enabled = 1;
            }
        }
#endif
    } else {
        g_bo6_sp_align_enabled = 0;
        g_fs_promote_enabled = 0;
        g_ss_enabled = 0;
        g_rwx_elide_enabled = 0;
        g_align_jit_enabled = 0;
        g_syscall_fast_enabled = 0;
        g_bink_jit_enabled = 0;
        g_oodle_jit_enabled = 0;
    }

    if (g_bo6_is_drv_host) {
        g_mic_capture_enabled = 1;
        g_ca_mic_patched = 1;
        g_reflex_sleep_enabled = 0;
        g_reflex_sleep_patched = 1;
        g_wm_flush_patched = 1;
        g_dismiss_optimal_enabled = 0;
        g_auto_focus_enabled = 0;
        g_w32_show_patched = 1;
        g_w32_asynckey_patched = 1;
        g_ntqit_patched = 1;
        g_skip_tess_enabled = 0;
        g_tess_patched = 1;
        g_bink_done = 1;
    } else {
        atomic_store_explicit(&g_bo6_ca_active, 1, memory_order_release);
    }

    if (!g_ntctx_guard_enabled && !g_unwind_fix_enabled && !g_rwx_elide_enabled && !g_syscall_fast_enabled) {
        g_ntctx_patched = 1;
    }

    /* Hook framework_init if Tier A ntdll guards or any Tier B hook needs it */
    if (!g_ntctx_guard_enabled && !g_unwind_fix_enabled && !g_rwx_elide_enabled &&
        !g_bo6_sp_align_enabled && !g_fs_promote_enabled && !g_ss_enabled &&
        !g_align_jit_enabled && !g_syscall_fast_enabled && !g_bink_jit_enabled &&
        !g_oodle_jit_enabled) {
        g_fi_hooked = 1;
    }

    /* Tier C toggles (strictly opt-in, default OFF) */
    const char *st = getenv("BO6_SKIP_TESS");
    if (!g_bo6_is_drv_host && st && st[0] == '1') {
        g_skip_tess_enabled = 1;
    } else {
        g_tess_patched = 1;
    }

    if (g_reflex_sleep_enabled) {
        bo6_reflex_engine_init(g_reflex_debug_enabled);
    }

    if (g_ntqit_debug_enabled && g_ntqit_fast_enabled) {
        atexit(ntqit_log_summary_atexit);
    }
#ifdef SIL_BO6_EMBEDDED_OODLE
    if ((g_oodle_debug_enabled || g_debug_enabled) && g_oodle_jit_enabled) {
        atexit(oodle_log_summary_atexit);
    }
#endif

    _dyld_register_func_for_add_image(on_dyld_image_added);

    const char *bf = getenv("BO6_BINK_FIX");
    if (!g_bo6_is_drv_host && bf && bf[0] == '1') {
        /* On sp22-cod.exe or whenever SIL_BINK_JIT=1 is explicitly requested,
         * never fall back to in-memory bink2w64.dll writes (which trigger Arxan
         * rc=9) if Tier B decode_insn JIT mode is unavailable. */
        const char *bj = getenv("SIL_BINK_JIT");
        int jit_only = g_is_sp22_proc || (bj && bj[0] == '1' && bj[1] == '\0');
        if (!jit_only || g_bink_jit_enabled) {
            pthread_t th;
            if (pthread_create(&th, NULL, bink_patch_thread, NULL) == 0) {
                pthread_detach(th);
            }
        }
    }
}
