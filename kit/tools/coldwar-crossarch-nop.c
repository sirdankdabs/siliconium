/*
 * Siliconium: Call of Duty: Black Ops Cold War (T9) Native ARM64
 * CrossArchitecture runtime interposer for Optimized Wine 12 + Apple GPTK 4
 * (Metal 3 or 4).
 *
 * Strictly scoped to BlackOpsColdWar.exe (never activates in wineserver,
 * T9ModManager.exe, CrashHandler, ReportCodBug, wineboot, regedit, conhost,
 * services.exe, winedevice, or any other process). Zero game files on disk
 * are modified. All compatibility hooks are strictly process-local in memory.
 *
 * Fixes:
 *   1. Shadow-mapped ARM64X PE redirect (pre-JIT and fault-time):
 *      BlackOpsColdWar.exe (Arxan) manually copies Wine ARM64X system DLLs
 *      (e.g. gdi32.dll, kernel32.dll) into VirtualAlloc buffers outside
 *      LdrLoadDll, leaving their ARM64EC Auxiliary IAT and EC_CODE_BITMAP
 *      uninitialized so CrossArchitecture translates ARM64 prologues
 *      (e.g. `fe 0f 1f f8` = `str x30, [sp, #-16]!`) as x86-64 and faults
 *      with STATUS_ILLEGAL_INSTRUCTION (0xC000001D) on byte `1f`.
 *      Redirecting shadow .hexpthk and .text FF 25 stubs to the real
 *      Wine-loaded ARM64X DLL resolves this cleanly with zero game edits.
 *
 *   2. CrossArchitecture HINT_NOP (0F 18..1F, 0F 0D) & DIV/IDIV handler.
 *
 *   3. Verified GPTK 4.0b4 + Wine 12 ARM64EC boundary fixes:
 *      - Universal unaligned guest RSP alignment across ARM64EC transitions.
 *      - Sustained 16KB false-sharing page promotion to avoid JIT thrashing.
 *      - ntdll Nt{Get,Set}ContextThread NULL-context guard + RtlUnwindEx
 *        stack-aliasing ContextRecord guard.
 *      - Genuine x86-64 RFLAGS.TF single-step exception delivery.
 *      - NEON-safe JIT decoder rewrites without modifying BlackOpsColdWar.exe .text:
 *        * Unaligned 64-bit reader-lock acquire (build-agnostic signature across
 *          Own Files RVA 0x095d3780, Steam RVA 0x0959f090, and alternate Cold War
 *          builds -> 32-bit atomics) to prevent main-menu spin deadlock on Apple
 *          Silicon.
 *        * Bink prefetch StreamClose (Own Files RVA 0x0c5d0bda..be8 -> 0x0c5d0f90
 *          and Steam RVA 0x0c58abaa..bb8 -> 0x0c58af60 blocking WaitForPrefetchSlot)
 *          so in-flight async I/O slots are never zeroed while the I/O completion
 *          thread still holds them.
 *      - ntdll.so _restore_context SIGUSR1 guest-stack guard: prevents
 *        clobbering 0x390 bytes below guest RSP when libcrossarchitecture.so
 *        parks an x86-64 thread for SIGUSR1.
 *      - winemac.so macdrv_surface_flush AB-BA deadlock guard (recursive
 *        pthread_mutex_trylock on win_data_mutex while user_lock is held).
 *      - NtUserShowWindow hooks: auto-activates Cold War's splash/main window
 *        when launched alongside T9ModManager or from background (preventing
 *        inactive startup stall; opt-out COLDWAR_AUTO_FOCUS=0) and optionally
 *        auto-dismisses the startup "Set Optimal Settings?" dialog (IDNO).
 *
 *   4. Guest DLL in-memory Wine compatibility (verified by exact code bytes):
 *      - Offline discord_game_sdk.dll: replaces the Windows-only ntdll.dll
 *        RtlDispatchException byte-pattern scan + MinHook (which returns NULL
 *        on Wine and throws an unhandled std::runtime_error 0xE06D7363) with
 *        a standard first-chance AddVectoredExceptionHandler wrapper, routing
 *        handled exceptions back through Wine's native RtlRestoreContext.
 *      - GfeSDK.dll: stubs NVGSDK_Create -> -1022 to avoid an ARM64EC
 *        STATUS_UNWIND_CONSOLIDATE crash when NVIDIA MessageBus is absent.
 *      - bink2w64.dll: optional sync-decode override (COLDWAR_BINK_FIX=1;
 *        off by default — Cold War only imports the D3D12 BinkGPU texture path,
 *        so BinkGetGPUDataBuffersInfo must never be stubbed to 0).
 *
 *   5. Optional D3DMetal D3DMStageCache::CompileHull short-circuit
 *      (opt-in / controllable via COLDWAR_SKIP_TESS).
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
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/mman.h>
#include <unistd.h>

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
typedef uint32_t (*decode_insn_fn)(void *dec, uint32_t off, void *out);
typedef int      (*ntuser_show_window_fn)(void *hwnd, int cmd);
typedef void    *(*ntdll_current_teb_fn)(void);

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

extern void cw_perm_query_neon_save(void);
extern void cw_perm_mprotect_neon_save(void);
extern void cw_call_orig_perm_query(void *fn, uint64_t addr, uint32_t check_host, PermResult *out);
extern void cw_host_boundary_enter(void);
extern void cw_host_boundary_enter_live(void);
extern void cw_rtl_unwind_ex_tramp(void);
extern void cw_x86_resume_tramp(void);
extern void cw_decode_insn_tramp(void);
extern void cw_restore_context_check_tramp(void);

decode_insn_fn g_cw_orig_decode_insn = NULL;
atomic_ullong  g_cw_main_exe_base    = 0ULL;
atomic_ullong  g_cw_main_exe_size    = 0ULL;
uint64_t g_cw_usr1_restore_ret = 0;
uint64_t g_cw_libca_3558_ret = 0;
uint64_t g_cw_is_emulated_code = 0;
uint64_t g_cw_restore_ctx_direct = 0;
uint64_t g_cw_restore_ctx_emul = 0;
uint32_t g_cw_usr1_stack_fix_hits = 0;

uint64_t g_cw_rtl_unwind_tramp = 0;
uint32_t g_cw_unwind_ctx_idx = 0;
uint8_t  g_cw_unwind_ctx_ring[64 * 0x500] __attribute__((aligned(64)));

void *g_cw_orig_boundary = NULL;
void *g_cw_orig_boundary_live = NULL;
void *g_cw_sp_pad_page = NULL;
int   g_cw_sp_align_enabled = 1;

void        *g_cw_orig_x86_resume = NULL;
void        *g_cw_ss_cache_hdr = NULL;
void        *g_cw_norm_cache_hdr = NULL;
volatile int g_cw_ss_ready = 0;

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
static ntdll_current_teb_fn   g_ntdll_current_teb     = NULL;
static atomic_uint            g_cw_main_exe_lock      = 0U;
static atomic_uint            g_cw_exe_fallback_probed = 0U;

static const struct mach_header_64 *g_libca_mh = NULL;
static intptr_t g_libca_slide = 0;
static const struct mach_header_64 *g_ntdll_mh = NULL;
static intptr_t g_ntdll_slide = 0;
static uint64_t g_cafw_base = 0;

static int          g_is_coldwar = -1;
static int          g_is_gptk4b4 = 0;
static int          g_debug_enabled = 0;
static int          g_ss_enabled = 0;
static int          g_lock_fix_enabled = 0;
static int          g_fs_promote_enabled = 1;
static int          g_shadow_ff25_enabled = 1;
static int          g_ntctx_guard_enabled = 1;
static int          g_unwind_fix_enabled = 1;
static int          g_dismiss_optimal_enabled = 1;
static int          g_auto_focus_enabled = 1;
static int          g_tess_patched = 0;
static volatile int g_ca_hooked = 0;
static volatile int g_fi_hooked = 0;
static volatile int g_ss_got_hooked = 0;
static int          g_ntctx_patched = 0;
static int          g_wm_flush_patched = 0;
static int          g_ntdll_rc_patched = 0;
static int          g_w32_show_patched = 0;
static int          g_ca_mic_patched = 0;
static int          g_mic_capture_enabled = 0;
static int          g_mic_forced_off = 0;

typedef unsigned int (*wine_unix_call_fn)(void *args);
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
static _Atomic(void *) g_last_dismissed_optimal = NULL;
static _Atomic(void *) g_last_focused_hwnd = NULL;
static atomic_uint g_show_win_log_cnt = 0;
static atomic_uint g_unaligned_fix_hits = 0;
static atomic_uint g_stream_close_fix_hits = 0;

static _Atomic(void *) g_discord_stub_page = NULL;
static atomic_uint g_hint_nop_hits = 0;
static atomic_uint g_div_zero_hits = 0;
static atomic_uint g_diag_hits = 0;
static atomic_uint g_align_diag_hits = 0;
static atomic_uint g_shadow_pe_hits = 0;
static atomic_uint g_ss_hits = 0;

/* GPTK 4.0b4 CrossArchitecture.framework verified single-step offsets */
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

static int safe_read(uint64_t addr, void *dst, size_t sz);
static int patch_bytes(uint64_t addr, const uint8_t *bytes, size_t len, int is_exec);
static int read_pe_export_name_and_size(uint64_t base, char *out_name, size_t out_sz, uint32_t *out_img_sz);
static uint64_t find_macho_sym(const struct mach_header_64 *mh, intptr_t slide, const char *target);
static int is_arm64_relocatable(uint32_t insn);
static uint64_t redirect_shadow_pe_to_real(uint64_t fault_rip, uint64_t rdi, uint32_t mach_thread);
static void try_redirect_shadow_pe_prejit(uint64_t pc);

/* --- Main BlackOpsColdWar.exe PE32+ image range discovery --- */
static int cw_record_main_exe_at(uint64_t cand)
{
    if (cand < 0x10000ULL || cand >= 0x7ffffffff000ULL || (cand & 0xFFFFULL) != 0ULL) return 0;
    if (atomic_load_explicit(&g_cw_main_exe_base, memory_order_acquire) != 0ULL) return 1;
    uint8_t hdr[0x400];
    if (!safe_read(cand, hdr, sizeof(hdr))) return 0;
    if (hdr[0] != 'M' || hdr[1] != 'Z') return 0;
    uint32_t pe = 0;
    memcpy(&pe, hdr + 0x3c, 4);
    if (pe < 0x40U || pe > 0x300U) return 0;
    if (hdr[pe] != 'P' || hdr[pe + 1] != 'E' || hdr[pe + 2] != 0 || hdr[pe + 3] != 0) return 0;
    uint16_t nsec = 0, opt_sz = 0, chars = 0, magic = 0;
    uint32_t img_sz = 0;
    memcpy(&nsec,   hdr + pe + 6, 2);
    memcpy(&opt_sz, hdr + pe + 20, 2);
    memcpy(&chars,  hdr + pe + 22, 2);
    memcpy(&magic,  hdr + pe + 24, 2);
    memcpy(&img_sz, hdr + pe + 24 + 56, 4);
    if (magic != 0x20bU || nsec == 0U || nsec > 96U ||
        opt_sz < 0x70U || opt_sz > 0x400U ||
        (chars & 0x2000U) != 0U /* IMAGE_FILE_DLL */ ||
        img_sz < 0x2000U || img_sz > 0x80000000U) {
        return 0;
    }
    if (cand + (uint64_t)img_sz < cand || cand + (uint64_t)img_sz > 0x7ffffffff000ULL) return 0;
    /* Reject ARM64EC Wine builtin PEs (which carry .hexpthk). */
    uint32_t sec_off = pe + 24U + (uint32_t)opt_sz;
    for (uint16_t i = 0; i < nsec; i++) {
        uint8_t sec[40];
        if (!safe_read(cand + (uint64_t)sec_off + (uint64_t)i * 40ULL, sec, sizeof(sec))) return 0;
        if (memcmp(sec, ".hexpthk", 8) == 0) return 0;
    }
    if (atomic_exchange_explicit(&g_cw_main_exe_lock, 1U, memory_order_acquire) == 0U) {
        if (atomic_load_explicit(&g_cw_main_exe_base, memory_order_relaxed) == 0ULL) {
            atomic_store_explicit(&g_cw_main_exe_size, (uint64_t)img_sz, memory_order_relaxed);
            atomic_store_explicit(&g_cw_main_exe_base, cand, memory_order_release);
        }
        atomic_store_explicit(&g_cw_main_exe_lock, 0U, memory_order_release);
        return 1;
    }
    return atomic_load_explicit(&g_cw_main_exe_base, memory_order_acquire) != 0ULL;
}

static int cw_discover_main_exe_from_teb(uint64_t teb)
{
    if (teb < 0x10000ULL || teb >= 0x7ffffffff000ULL || (teb & 7ULL) != 0ULL) return 0;
    uint64_t self_ptr = 0ULL, peb = 0ULL, img_base = 0ULL;
    if (!safe_read(teb + 0x30ULL, &self_ptr, sizeof(self_ptr)) || self_ptr != teb) return 0;
    if (!safe_read(teb + 0x60ULL, &peb, sizeof(peb))) return 0;
    if (peb < 0x10000ULL || peb >= 0x7ffffffff000ULL || (peb & 7ULL) != 0ULL) return 0;
    if (!safe_read(peb + 0x10ULL, &img_base, sizeof(img_base))) return 0;
    return cw_record_main_exe_at(img_base);
}

static void cw_discover_main_exe_range(void)
{
    if (atomic_load_explicit(&g_cw_main_exe_base, memory_order_acquire) != 0ULL) return;
    /* 1. Fast read of Wine ARM64EC TEB (x18) -> PEB (+0x60) -> ImageBaseAddress (+0x10). */
    uint64_t x18_val = 0ULL;
    __asm__ volatile("mov %0, x18" : "=r"(x18_val));
    if (cw_discover_main_exe_from_teb(x18_val)) return;
    /* 2. Fallback via ntdll.so:_NtCurrentTeb if resolved. */
    if (g_ntdll_current_teb) {
        uint64_t teb = (uint64_t)(uintptr_t)g_ntdll_current_teb();
        if (teb != x18_val && cw_discover_main_exe_from_teb(teb)) return;
    }
    /* 3. One-time fallback probe of standard Win64 non-ASLR EXE base 0x140000000. */
    if (atomic_exchange_explicit(&g_cw_exe_fallback_probed, 1U, memory_order_acq_rel) == 0U) {
        (void)cw_record_main_exe_at(0x140000000ULL);
    }
}

/* --- Bug #2: JIT decoder rewrite for unaligned 64-bit reader-lock acquire --- */
static int match_unaligned_reader_lock_58(const uint8_t cur[58], uint64_t fn,
                                          uint64_t exe_base, uint64_t exe_end,
                                          uint32_t *out_disp)
{
    /* +0x00: 48 8b be [disp32]           mov rdi, qword ptr [rsi + disp32] */
    if (cur[0] != 0x48 || cur[1] != 0x8b || cur[2] != 0xbe) return 0;
    /* Require a positive 4-byte-aligned, non-8-byte-aligned struct offset (< 1 MiB)
       matching identically at +0x03 and +0x36. */
    uint32_t disp = 0;
    memcpy(&disp, cur + 3, 4);
    if ((disp & 7U) != 4U || disp >= 0x100000U) return 0;
    if (memcmp(cur + 3, cur + 0x36, 4) != 0) return 0;
    /* +0x07..+0x19: inc ebp; mov ebx, edi; shr ebx, 0x1f; lea r14, [rdi+1];
       cmp ebp, 1; jle +0x13; lea rdx, [rip+disp32] */
    static const uint8_t mid1[19] = {
        0xff, 0xc5, 0x8b, 0xdf, 0xc1, 0xeb, 0x1f, 0x4c, 0x8d, 0x77, 0x01,
        0x83, 0xfd, 0x01, 0x7e, 0x13, 0x48, 0x8d, 0x15
    };
    if (memcmp(cur + 0x07, mid1, sizeof(mid1)) != 0) return 0;
    /* +0x1e..+0x20: xor ecx, ecx; call rel32 ; +0x25: call rel32 */
    if (cur[0x1e] != 0x33 || cur[0x1f] != 0xc9 || cur[0x20] != 0xe8 || cur[0x25] != 0xe8) {
        return 0;
    }
    /* +0x2a..+0x35: test bl, bl; jne -0x2e; mov rax, rdi; lock cmpxchg [rsi+disp32], r14 */
    static const uint8_t mid2[12] = {
        0x84, 0xdb, 0x75, 0xd2, 0x48, 0x8b, 0xc7, 0xf0, 0x4c, 0x0f, 0xb1, 0xb6
    };
    if (memcmp(cur + 0x2a, mid2, sizeof(mid2)) != 0) return 0;

    /* Verify all three RIP-relative targets (lea rdx, call fn1, call fn2) resolve
       strictly inside BlackOpsColdWar.exe and fn1 != fn2. */
    int32_t rip_rdx = 0, rel_fn1 = 0, rel_fn2 = 0;
    memcpy(&rip_rdx, cur + 0x1a, 4);
    memcpy(&rel_fn1, cur + 0x21, 4);
    memcpy(&rel_fn2, cur + 0x26, 4);
    uint64_t tgt_rdx = (fn + 0x1eULL) + (uint64_t)(int64_t)rip_rdx;
    uint64_t tgt_fn1 = (fn + 0x25ULL) + (uint64_t)(int64_t)rel_fn1;
    uint64_t tgt_fn2 = (fn + 0x2aULL) + (uint64_t)(int64_t)rel_fn2;
    if (tgt_rdx < exe_base || tgt_rdx >= exe_end ||
        tgt_fn1 < exe_base || tgt_fn1 >= exe_end ||
        tgt_fn2 < exe_base || tgt_fn2 >= exe_end ||
        tgt_fn1 == tgt_fn2) {
        return 0;
    }

    if (out_disp) *out_disp = disp;
    return 1;
}

uint32_t cw_decode_insn_slow_c(void *dec, uint32_t off, void *out)
{
    uint8_t *d = (uint8_t *)dec;
    if (d[0] != 0) {
        return g_cw_orig_decode_insn(dec, off, out);
    }
    uint64_t base      = *(uint64_t *)(d + 0x08);
    uint64_t end       = *(uint64_t *)(d + 0x10);
    uint64_t cur_start = *(uint64_t *)(d + 0x18);
    uint64_t cur_ptr   = *(uint64_t *)(d + 0x20);
    uint64_t pc        = base + (uint64_t)off;
    if (pc < base || pc < 0x10000ULL || pc >= 0x7fff00000000ULL ||
        end <= pc || (end - pc) < 4ULL) {
        return g_cw_orig_decode_insn(dec, off, out);
    }

    /* Strictly scope all Cold War JIT rewrites to the verified main BlackOpsColdWar.exe
       PE32+ image (never rewrite DLLs, Wine stubs, or dynamic JIT buffers). */
    uint64_t exe_base = atomic_load_explicit(&g_cw_main_exe_base, memory_order_acquire);
    if (exe_base == 0ULL) {
        cw_discover_main_exe_range();
        exe_base = atomic_load_explicit(&g_cw_main_exe_base, memory_order_acquire);
    }
    if (exe_base == 0ULL) {
        return g_cw_orig_decode_insn(dec, off, out);
    }
    uint64_t exe_size = atomic_load_explicit(&g_cw_main_exe_size, memory_order_relaxed);
    if (exe_size == 0ULL || pc < exe_base || (pc - exe_base) >= exe_size) {
        return g_cw_orig_decode_insn(dec, off, out);
    }
    uint64_t exe_end = exe_base + exe_size;
    uint32_t pgo     = (uint32_t)(pc & 0xfffULL);

    /* Unaligned 64-bit reader-lock acquire ([rsi+disp32], (disp32 & 7) == 4):
       Build-agnostic match strictly inside BlackOpsColdWar.exe covering Own Files
       (RVA 0x095d3780), Steam (RVA 0x0959f090), and alternate Cold War builds/repacks
       regardless of RVA, 4KB page alignment, or RIP-relative backoff call offsets. */
    {
        uint8_t head[4];
        if (safe_read(pc, head, sizeof(head))) {
            int which = -1;
            uint64_t fn = 0;
            uint64_t insn_len = 0;
            if (head[0] == 0x48 && head[1] == 0x8b && head[2] == 0xbe && (head[3] & 7U) == 4U) {
                which = 0;
                fn = pc;
                insn_len = 7ULL;
            } else if (head[0] == 0x4c && head[1] == 0x8d && head[2] == 0x77 && head[3] == 0x01) {
                if (pc >= exe_base + 0x0eULL) {
                    which = 1;
                    fn = pc - 0x0eULL;
                    insn_len = 4ULL;
                }
            } else if (head[0] == 0xf0 && head[1] == 0x4c && head[2] == 0x0f && head[3] == 0xb1) {
                if (pc >= exe_base + 0x31ULL) {
                    which = 2;
                    fn = pc - 0x31ULL;
                    insn_len = 9ULL;
                }
            }
            if (which >= 0 && (end - pc) >= insn_len &&
                fn >= exe_base && (exe_end - fn) >= 58ULL) {
                uint8_t cur[58];
                uint32_t disp = 0;
                if (safe_read(fn, cur, sizeof(cur)) &&
                    match_unaligned_reader_lock_58(cur, fn, exe_base, exe_end, &disp)) {
                    uint8_t fake[32];
                    memset(fake, 0x90, sizeof(fake));
                    if (which == 0) {
                        memcpy(fake, cur, 7);
                        fake[0] = 0x40; /* mov edi, dword ptr [rsi + disp32] */
                    } else if (which == 1) {
                        memcpy(fake, cur + 0x0e, 4);
                        fake[0] = 0x44; /* lea r14d, [rdi + 1] */
                    } else {
                        memcpy(fake, cur + 0x31, 9);
                        fake[1] = 0x44; /* lock cmpxchg dword ptr [rsi + disp32], r14d */
                    }
                    *(uint64_t *)(d + 0x08) = (uint64_t)(uintptr_t)fake - (uint64_t)off;
                    *(uint64_t *)(d + 0x10) = (uint64_t)(uintptr_t)fake + sizeof(fake);
                    uint32_t ret = g_cw_orig_decode_insn(dec, off, out);
                    *(uint64_t *)(d + 0x08) = base;
                    *(uint64_t *)(d + 0x10) = end;
                    *(uint64_t *)(d + 0x18) = cur_start;
                    *(uint64_t *)(d + 0x20) = cur_ptr;
                    if (atomic_fetch_add(&g_unaligned_fix_hits, 1) < 6) {
                        fprintf(stderr, "[cw-ca] JIT-rewrote unaligned 64b lock insn at 0x%llx (rva=0x%llx pgo=0x%x disp=0x%x -> 32b atomic)\n",
                                (unsigned long long)pc, (unsigned long long)(pc - exe_base), pgo, disp);
                        fflush(stderr);
                    }
                    return ret;
                }
            }
        }
    }

    if (pgo == 0xbdaU || pgo == 0xbdeU || pgo == 0xbe4U || pgo == 0xbe8U ||
        pgo == 0xbaaU || pgo == 0xbaeU || pgo == 0xbb4U || pgo == 0xbb8U) {
        /* BlackOpsColdWar.exe Bink prefetch StreamClose:
           - Own Files: RVA 0x0c5d0bd5..0x0c5d0bee -> WaitForPrefetchSlot 0x0c5d0f90 (+0x3a3)
           - Steam:     RVA 0x0c58aba5..0x0c58abbe -> WaitForPrefetchSlot 0x0c58af60 (+0x3a3)
           Calls non-blocking FileStream_CheckBatch and immediately memset()s the
           16-slot request table while I/O threads still hold slots, causing a NULL
           deref in FileStream_ReadCallback. Rewrite the 4-insn call site (exact
           same byte lengths) to invoke blocking WaitForPrefetchSlot(slot+0x30, 1). */
        static const uint8_t sc_sig_bnet[26] = {
            0x80, 0x3b, 0x00, 0x74, 0x1a, 0x48, 0x8d, 0x53, 0xa0, 0x41, 0xb8, 0x01, 0x00,
            0x00, 0x00, 0x48, 0x8d, 0x4a, 0x48, 0xe8, 0x33, 0xc7, 0x26, 0x00, 0x84, 0xc0
        };
        static const uint8_t sc_sig_steam[26] = {
            0x80, 0x3b, 0x00, 0x74, 0x1a, 0x48, 0x8d, 0x53, 0xa0, 0x41, 0xb8, 0x01, 0x00,
            0x00, 0x00, 0x48, 0x8d, 0x4a, 0x48, 0xe8, 0xd3, 0xcd, 0x26, 0x00, 0x84, 0xc0
        };
        int is_steam_sc = (pgo == 0xbaaU || pgo == 0xbaeU || pgo == 0xbb4U || pgo == 0xbb8U);
        uint64_t site = (pc & ~0xfffULL) + (is_steam_sc ? 0xba5ULL : 0xbd5ULL);
        const uint8_t *sc_sig = is_steam_sc ? sc_sig_steam : sc_sig_bnet;
        uint64_t sc_len = (pgo == 0xbdeU || pgo == 0xbaeU) ? 6ULL :
                          (pgo == 0xbe8U || pgo == 0xbb8U) ? 5ULL : 4ULL;
        uint8_t cur[26];
        if ((end - pc) >= sc_len && site >= exe_base && (exe_end - site) >= sizeof(cur) &&
            safe_read(site, cur, sizeof(cur)) &&
            memcmp(cur, sc_sig, sizeof(cur)) == 0) {
            uint8_t fake[32];
            memset(fake, 0x90, sizeof(fake));
            if (pgo == 0xbdaU || pgo == 0xbaaU) {
                static const uint8_t p[4] = { 0x48, 0x8d, 0x4b, 0x98 }; /* lea rcx, [rbx-0x68] */
                memcpy(fake, p, sizeof(p));
            } else if (pgo == 0xbdeU || pgo == 0xbaeU) {
                static const uint8_t p[6] = { 0x40, 0xba, 0x01, 0x00, 0x00, 0x00 }; /* rex mov edx, 1 */
                memcpy(fake, p, sizeof(p));
            } else if (pgo == 0xbe4U || pgo == 0xbb4U) {
                static const uint8_t p[4] = { 0x48, 0x8d, 0x49, 0x00 }; /* lea rcx, [rcx+0] */
                memcpy(fake, p, sizeof(p));
            } else {
                static const uint8_t p[5] = { 0xe8, 0xa3, 0x03, 0x00, 0x00 }; /* call WaitForPrefetchSlot (+0x3a3) */
                memcpy(fake, p, sizeof(p));
            }
            *(uint64_t *)(d + 0x08) = (uint64_t)(uintptr_t)fake - (uint64_t)off;
            *(uint64_t *)(d + 0x10) = (uint64_t)(uintptr_t)fake + sizeof(fake);
            uint32_t ret = g_cw_orig_decode_insn(dec, off, out);
            *(uint64_t *)(d + 0x08) = base;
            *(uint64_t *)(d + 0x10) = end;
            *(uint64_t *)(d + 0x18) = cur_start;
            *(uint64_t *)(d + 0x20) = cur_ptr;
            if (atomic_fetch_add(&g_stream_close_fix_hits, 1) < 8) {
                fprintf(stderr, "[cw-ca] JIT-rewrote Bink StreamClose insn at 0x%llx (pgo=0x%x -> blocking wait)\n",
                        (unsigned long long)pc, pgo);
                fflush(stderr);
            }
            return ret;
        }
    }
    return g_cw_orig_decode_insn(dec, off, out);
}

static void setup_decode_lock_fix(uint64_t cafw_base)
{
    if (!g_lock_fix_enabled || g_cw_orig_decode_insn || !cafw_base) return;
    uint64_t target = cafw_base + 0x5af8ULL;
    uint32_t orig[4];
    if (!safe_read(target, orig, sizeof(orig))) return;
    if (orig[0] != 0xd503237fU || orig[1] != 0xd10243ffU ||
        orig[2] != 0xa9036ffcU || orig[3] != 0xa90467faU) {
        return;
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
    uint64_t ret_va = target + 16ULL;
    memcpy(&tramp[6], &ret_va, 8);
    memcpy(tpg, tramp, sizeof(tramp));
    if (mprotect(tpg, 0x4000, PROT_READ | PROT_EXEC) != 0) {
        munmap(tpg, 0x4000);
        return;
    }
    sys_icache_invalidate(tpg, 0x4000);
    g_cw_orig_decode_insn = (decode_insn_fn)(uintptr_t)tpg;

    uint32_t detour[4];
    detour[0] = 0x58000050U;
    detour[1] = 0xD61F0200U;
    uint64_t hook_va = (uint64_t)(uintptr_t)&cw_decode_insn_tramp;
    memcpy(&detour[2], &hook_va, 8);
    if (patch_bytes(target, (const uint8_t *)detour, sizeof(detour), 1)) {
        fprintf(stderr, "[cw-ca] enabled NEON-safe JIT decoder fix for unaligned 64-bit lock cmpxchgq\n");
        fflush(stderr);
    } else {
        g_cw_orig_decode_insn = NULL;
    }
}

/* --- Bug #1: winemac.so macdrv_surface_flush AB-BA deadlock guard --- */
static void cw_macdrv_flush_hide_view(void *hwnd)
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
    uint64_t fn_va = (uint64_t)(uintptr_t)&cw_macdrv_flush_hide_view;
    memcpy(&patch[4], &fn_va, 8);
    if (patch_bytes(site, (const uint8_t *)patch, sizeof(patch), 1)) {
        g_wm_flush_patched = 1;
        fprintf(stderr, "[cw-ca] guarded winemac.so macdrv_surface_flush against AB-BA deadlock\n");
        fflush(stderr);
    }
}

/* --- Suppress unconditional CoreAudio mic capture when COLDWAR_MIC_CAPTURE!=1 ---
 * Cold War opens a WASAPI eCapture stream even with enable_voice="0", triggering
 * macOS's persistent layer=2147483630 orange mic StatusIndicator dot on top of the
 * fullscreen Metal layer and preventing Direct scanout. Returning 0 capture
 * endpoints (identical to a PC with no microphone) preserves all playback audio
 * while letting macOS promote fullscreen 1x presentation to Direct scanout. */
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
    if (patch_bytes(slot_va, (const uint8_t *)&repl, sizeof(repl), 0)) {
        g_ca_mic_patched = 1;
        if (g_mic_forced_off) {
            fprintf(stderr, "[cw-ca] disabled CoreAudio mic capture (SIL_MIC_CAPTURE=0)\n");
        } else {
            fprintf(stderr, "[cw-ca] disabled unused CoreAudio mic capture (set COLDWAR_MIC_CAPTURE=1 to enable)\n");
        }
        fflush(stderr);
    }
}

/* --- Bug #3: ntdll.so _restore_context SIGUSR1 guest-stack clobber guard --- */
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
                    /* 0x37b0: blr x8; ldr x8, [x21, #0x1788]; cbz x8, ...; strb w24, [x8] */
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

    g_cw_usr1_restore_ret = usr1_ret & 0x0000FFFFFFFFFFFFULL;
    g_cw_libca_3558_ret   = libca_ret & 0x0000FFFFFFFFFFFFULL;
    g_cw_is_emulated_code = is_emul_va;
    g_cw_restore_ctx_direct = direct_va;
    g_cw_restore_ctx_emul = emul_va;

    uint32_t detour[4];
    detour[0] = 0x58000050U; /* ldr x16, .+8 */
    detour[1] = 0xD61F0200U; /* br x16 */
    uint64_t tramp_va = (uint64_t)(uintptr_t)&cw_restore_context_check_tramp;
    memcpy(&detour[2], &tramp_va, 8);
    if (patch_bytes(site, (const uint8_t *)detour, sizeof(detour), 1)) {
        g_ntdll_rc_patched = 1;
        fprintf(stderr, "[cw-ca] guarded ntdll.so _restore_context against SIGUSR1 guest-stack clobber\n");
        fflush(stderr);
    }
}

/* --- Startup window focus & "Set Optimal Settings?" dialog guard (NtUserShowWindow) --- */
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

static int my_ntuser_show_window(void *hwnd, int cmd)
{
    int ret = g_orig_ntuser_show_window(hwnd, cmd);
    if (cmd != 0 && hwnd && g_w32_get_text) {
        uint16_t title[128];
        int n = g_w32_get_text(hwnd, title, 128);
        if (g_debug_enabled && n > 0 && atomic_fetch_add(&g_show_win_log_cnt, 1) < 24) {
            char ascii[65];
            int k = n < 64 ? n : 64;
            for (int i = 0; i < k; i++) {
                ascii[i] = (title[i] >= 0x20 && title[i] < 0x7f) ? (char)title[i] : '?';
            }
            ascii[k] = '\0';
            fprintf(stderr, "[cw-ca] ShowWindow hwnd=%p cmd=%d title=\"%s\"\n", hwnd, cmd, ascii);
            fflush(stderr);
        }
        if (g_w32_get_class) {
            uint16_t cls_buf[64];
            WinUnicodeString us;
            us.Length = 0;
            us.MaximumLength = (uint16_t)sizeof(cls_buf);
            us.pad = 0;
            us.Buffer = cls_buf;
            int clen = g_w32_get_class(hwnd, 0, &us);
            if (g_dismiss_optimal_enabled && g_w32_post_msg &&
                utf16_equals_ascii(title, n, "Set Optimal Settings?") &&
                utf16_equals_ascii(cls_buf, clen, "#32770")) {
                void *prev = atomic_exchange_explicit(&g_last_dismissed_optimal, hwnd, memory_order_acq_rel);
                if (prev != hwnd) {
                    g_w32_post_msg(hwnd, 0x0111U /* WM_COMMAND */, 7 /* IDNO */, 0);
                    fprintf(stderr, "[cw-ca] auto-dismissed \"Set Optimal Settings?\" dialog (IDNO)\n");
                    fflush(stderr);
                }
            }
            if (g_auto_focus_enabled && clen > 0 &&
                (utf16_stripped_contains(cls_buf, clen, "CoDBlackOps") ||
                 utf16_stripped_contains(cls_buf, clen, "CoD Splash Screen"))) {
                void *prev_fg = atomic_exchange_explicit(&g_last_focused_hwnd, hwnd, memory_order_acq_rel);
                if (prev_fg != hwnd) {
                    if (g_w32_set_fg) g_w32_set_fg(hwnd);
                    dispatch_async_f(dispatch_get_main_queue(), NULL, activate_cocoa_app_main);
                    fprintf(stderr, "[cw-ca] activated Cold War window (hwnd=%p)\n", hwnd);
                    fflush(stderr);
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
    tramp[4] = 0x58000050U;
    tramp[5] = 0xD61F0200U;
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
    if (patch_bytes(p_sw, (const uint8_t *)detour, sizeof(detour), 1)) {
        g_w32_show_patched = 1;
    } else {
        g_orig_ntuser_show_window = NULL;
    }
}

static void log_hex64(char *dst, uint64_t v)
{
    static const char hx[] = "0123456789abcdef";
    for (int i = 15; i >= 0; i--) {
        dst[i] = hx[v & 0xF];
        v >>= 4;
    }
}

static void log_align_abort(int action, uint64_t arm_pc, uint32_t insn,
                            uint64_t far, uint32_t esr, uint64_t x86_rip,
                            uint64_t x86_rva, const uint8_t *x86_bytes)
{
    static const char hx[] = "0123456789abcdef";
    char buf[256];
    int n = 0;
    const char *p1 = "[cw-ca] align-abort action=";
    while (*p1) buf[n++] = *p1++;
    buf[n++] = hx[action & 0xF];
    const char *p2 = " arm_pc=0x";
    while (*p2) buf[n++] = *p2++;
    log_hex64(buf + n, arm_pc);
    n += 16;
    const char *p3 = " insn=0x";
    while (*p3) buf[n++] = *p3++;
    for (int i = 7; i >= 0; i--) buf[n++] = hx[(insn >> (i * 4)) & 0xF];
    const char *p4 = " far=0x";
    while (*p4) buf[n++] = *p4++;
    log_hex64(buf + n, far);
    n += 16;
    const char *p5 = " esr=0x";
    while (*p5) buf[n++] = *p5++;
    for (int i = 7; i >= 0; i--) buf[n++] = hx[(esr >> (i * 4)) & 0xF];
    if (x86_rip) {
        const char *p6 = " rip=0x";
        while (*p6) buf[n++] = *p6++;
        log_hex64(buf + n, x86_rip);
        n += 16;
        if (x86_rva) {
            const char *p7 = " rva=0x";
            while (*p7) buf[n++] = *p7++;
            log_hex64(buf + n, x86_rva);
            n += 16;
        }
        if (x86_bytes) {
            const char *p8 = " bytes=";
            while (*p8) buf[n++] = *p8++;
            for (int i = 0; i < 16; i++) {
                buf[n++] = hx[(x86_bytes[i] >> 4) & 0xF];
                buf[n++] = hx[x86_bytes[i] & 0xF];
                if (i < 15) buf[n++] = ' ';
            }
        }
    }
    buf[n++] = '\n';
    (void)write(STDERR_FILENO, buf, (size_t)n);
}

static void log_unhandled_exc(uint32_t kind, uint32_t x86_exc, uint64_t rip, uint64_t rsp, const uint8_t *code)
{
    if (!g_debug_enabled) return;
    if (atomic_fetch_add(&g_diag_hits, 1) >= 24) return;
    static const char hx[] = "0123456789abcdef";
    char buf[340];
    int n = 0;
    const char *p1 = "[cw-ca] exc kind=";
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

static const char *path_leaf(const char *s)
{
    const char *leaf = s;
    for (const char *p = s; *p; p++) {
        if (*p == '/' || *p == '\\') leaf = p + 1;
    }
    return leaf;
}

static int is_coldwar_process(void)
{
    if (g_is_coldwar >= 0) return g_is_coldwar;
    int *argcp = _NSGetArgc();
    char ***argvp = _NSGetArgv();
    if (!argcp || !argvp || !*argvp) {
        g_is_coldwar = 0;
        return 0;
    }
    int argc = *argcp;
    char **argv = *argvp;
    int matched = 0;
    for (int i = 0; i < argc && i < 16; i++) {
        if (!argv[i]) continue;
        const char *leaf = path_leaf(argv[i]);
        if (strcasestr(leaf, "CrashHandler") ||
            strcasestr(leaf, "ReportCodBug") ||
            strcasestr(leaf, "T9ModManager") ||
            strcasestr(leaf, "Launcher.exe") ||
            strcasestr(leaf, "bootstrapper") ||
            strcasestr(leaf, "winedevice") ||
            strcasestr(leaf, "wineboot") ||
            strcasestr(leaf, "services.exe") ||
            strcasestr(leaf, "regedit") ||
            strcasestr(leaf, "conhost") ||
            strcasestr(leaf, "explorer.exe") ||
            strcasestr(leaf, "tasklist") ||
            strcasestr(leaf, "winedbg") ||
            strcasestr(leaf, "sc.exe")) {
            g_is_coldwar = 0;
            return 0;
        }
        if (strcasecmp(leaf, "BlackOpsColdWar.exe") == 0) {
            matched = 1;
        }
    }
    g_is_coldwar = matched;
    return matched;
}

static int safe_read(uint64_t addr, void *dst, size_t sz)
{
    mach_vm_size_t got = 0;
    return mach_vm_read_overwrite(mach_task_self(), addr, sz,
                                  (mach_vm_address_t)dst, &got) == KERN_SUCCESS && got == sz;
}

static int patch_bytes(uint64_t addr, const uint8_t *bytes, size_t len, int is_exec)
{
    uint64_t pgsz = (uint64_t)vm_page_size;
    if (pgsz < 0x1000ULL) pgsz = 0x4000ULL;
    uint64_t pg = addr & ~(pgsz - 1ULL);
    size_t span = (size_t)((((addr + len - 1ULL) & ~(pgsz - 1ULL)) - pg) + pgsz);

    kern_return_t kr = mach_vm_protect(mach_task_self(), pg, span, FALSE,
                                       VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) {
        kr = mach_vm_protect(mach_task_self(), pg, span, FALSE,
                             VM_PROT_READ | VM_PROT_WRITE);
    }
    if (kr != KERN_SUCCESS) return 0;

    if (mach_vm_write(mach_task_self(), addr, (vm_offset_t)bytes,
                      (mach_msg_type_number_t)len) != KERN_SUCCESS) {
        return 0;
    }

    vm_prot_t final_prot = is_exec ? (VM_PROT_READ | VM_PROT_EXECUTE) : VM_PROT_READ;
    mach_vm_protect(mach_task_self(), pg, span, FALSE, final_prot);
    if (is_exec) {
        sys_icache_invalidate((void *)(uintptr_t)addr, len);
    }
    return 1;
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

static void init_sp_pad_page(void)
{
    if (g_cw_sp_pad_page) return;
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
    g_cw_sp_pad_page = pg;
}

/* Sustained 16KB false-sharing promotion */
#define FS_SLOTS 32
typedef struct {
    atomic_ullong pg16k;
    atomic_ullong far_min;
    atomic_ullong far_max;
    atomic_uint   hits;
    atomic_uint   promoted;
} FsSlot;
static FsSlot g_fs[FS_SLOTS];

static FsSlot *fs_find_or_alloc(uint64_t pg16k, uint64_t far)
{
    for (int i = 0; i < FS_SLOTS; i++) {
        uint64_t cur = atomic_load_explicit(&g_fs[i].pg16k, memory_order_acquire);
        if (cur == pg16k) return &g_fs[i];
        if (cur == 0) {
            uint64_t z = 0;
            if (atomic_compare_exchange_strong_explicit(&g_fs[i].pg16k, &z, pg16k,
                    memory_order_acq_rel, memory_order_acquire)) {
                atomic_store_explicit(&g_fs[i].far_min, far, memory_order_relaxed);
                atomic_store_explicit(&g_fs[i].far_max, far, memory_order_relaxed);
                return &g_fs[i];
            }
            if (z == pg16k) return &g_fs[i];
        }
    }
    return NULL;
}

static FsSlot *fs_find(uint64_t pg16k)
{
    for (int i = 0; i < FS_SLOTS; i++) {
        if (atomic_load_explicit(&g_fs[i].pg16k, memory_order_acquire) == pg16k)
            return &g_fs[i];
    }
    return NULL;
}

static void fs_record_write_fault(uint64_t far)
{
    if (!g_fs_promote_enabled) return;
    FsSlot *sl = fs_find_or_alloc(far & ~0x3FFFULL, far);
    if (!sl) return;
    uint64_t mn = atomic_load_explicit(&sl->far_min, memory_order_relaxed);
    while (far < mn && !atomic_compare_exchange_weak_explicit(&sl->far_min, &mn, far,
            memory_order_relaxed, memory_order_relaxed)) {}
    uint64_t mx = atomic_load_explicit(&sl->far_max, memory_order_relaxed);
    while (far > mx && !atomic_compare_exchange_weak_explicit(&sl->far_max, &mx, far,
            memory_order_relaxed, memory_order_relaxed)) {}
    atomic_fetch_add_explicit(&sl->hits, 1, memory_order_release);
}

void cw_perm_query_c(uint64_t addr, PermResult *out)
{
    if (g_cw_sp_pad_page) {
        uint64_t sb = (uint64_t)(uintptr_t)g_cw_sp_pad_page;
        if (addr >= sb && addr < sb + 0x1000ULL) {
            out->valid = 1;
            out->prot = 5;
            out->start = sb;
            out->end = sb + 0x1000ULL;
            return;
        }
    }
    void *dsp = atomic_load_explicit(&g_discord_stub_page, memory_order_acquire);
    if (dsp) {
        uint64_t db = (uint64_t)(uintptr_t)dsp;
        if (addr >= db && addr < db + 0x1000ULL) {
            out->valid = 1;
            out->prot = 5;
            out->start = db;
            out->end = db + 0x1000ULL;
            return;
        }
    }
    cw_call_orig_perm_query(g_orig_perm_query, addr, 1, out);

    if (g_shadow_ff25_enabled && addr >= 0x10000ULL && addr < 0x600000000000ULL &&
        out->valid && (out->prot & 4U)) {
        try_redirect_shadow_pe_prejit(addr);
    }
    if (!g_fs_promote_enabled) return;
    FsSlot *sl = fs_find(addr & ~0x3FFFULL);
    if (!sl) return;
    if (!out->valid || !(out->prot & 4U)) {
        atomic_store_explicit(&sl->promoted, 0, memory_order_release);
        return;
    }
    uint32_t hits = atomic_load_explicit(&sl->hits, memory_order_acquire);
    if (hits < 128) return;
    uint64_t mn = atomic_load_explicit(&sl->far_min, memory_order_relaxed);
    uint64_t mx = atomic_load_explicit(&sl->far_max, memory_order_relaxed);
    if (mx < mn || (mx - mn) > 64ULL) {
        atomic_store_explicit(&sl->promoted, 0, memory_order_release);
        return;
    }
    if (addr + 128ULL <= mn || addr >= mx + 64ULL) {
        uint32_t was = atomic_exchange_explicit(&sl->promoted, 1, memory_order_acq_rel);
        if (!was) {
            char buf[220];
            int l = snprintf(buf, sizeof(buf),
                "[cw-ca] promoted false-sharing 16KB page 0x%llx (pc=0x%llx, data=[0x%llx..0x%llx], hits=%u)\n",
                (unsigned long long)(addr & ~0x3FFFULL), (unsigned long long)addr,
                (unsigned long long)mn, (unsigned long long)mx, hits);
            if (l > 0 && (size_t)l < sizeof(buf)) (void)write(STDERR_FILENO, buf, (size_t)l);
        }
        if (out->prot & 2U) out->prot &= ~2U;
    } else {
        atomic_store_explicit(&sl->promoted, 0, memory_order_release);
    }
}

void cw_perm_mprotect_c(uint64_t addr, uint64_t len, int prot)
{
    if (g_fs_promote_enabled && len && len <= 0x4000ULL - (addr & 0x3fffULL) &&
        (prot == 5 || prot == 1)) {
        FsSlot *sl = fs_find(addr & ~0x3FFFULL);
        if (sl && atomic_load_explicit(&sl->promoted, memory_order_acquire)) {
            return;
        }
    }
    g_orig_perm_mprotect(addr, len, prot);
}

/* --- Wine 12 ARM64EC ntdll guards (Nt{Get,Set}ContextThread NULL & RtlUnwindEx) --- */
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
                if (read_pe_export_name_and_size(addr, nm, sizeof(nm), NULL) &&
                    strcasecmp(nm, "ntdll.dll") == 0) {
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
    return va;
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

static void try_patch_ntdll_null_ctx(void)
{
    if (g_ntctx_patched) return;
    if (!g_ntctx_guard_enabled && !g_unwind_fix_enabled) { g_ntctx_patched = 1; return; }

    uint64_t base = find_ntdll_base();
    if (!base) return;
    uint8_t hdr[0x400];
    if (!safe_read(base, hdr, sizeof(hdr))) return;
    uint32_t pe = 0; memcpy(&pe, hdr + 0x3c, 4);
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

    uint32_t rva_get = 0, rva_set = 0, rva_unwind = 0;
    for (uint32_t i = 0; i < nnames; i++) {
        uint32_t nrva = 0;
        if (!safe_read(base + names_rva + i * 4, &nrva, 4)) continue;
        char fn[40]; memset(fn, 0, sizeof(fn));
        if (!safe_read(base + nrva, fn, sizeof(fn) - 1)) continue;
        if ((g_ntctx_guard_enabled &&
             (strcmp(fn, "NtGetContextThread") == 0 || strcmp(fn, "NtSetContextThread") == 0)) ||
            (g_unwind_fix_enabled && strcmp(fn, "RtlUnwindEx") == 0)) {
            uint16_t ord = 0; uint32_t frva = 0;
            if (safe_read(base + ords_rva + i * 2, &ord, 2) &&
                safe_read(base + funcs_rva + (uint32_t)ord * 4, &frva, 4)) {
                if (fn[0] == 'R') rva_unwind = frva;
                else if (fn[2] == 'G') rva_get = frva;
                else if (fn[2] == 'S') rva_set = frva;
            }
            if ((!g_ntctx_guard_enabled || (rva_get && rva_set)) &&
                (!g_unwind_fix_enabled || rva_unwind)) break;
        }
    }
    if (!rva_get && !rva_set && !rva_unwind) return;

    void *tpg = mmap(NULL, 0x4000, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (tpg == MAP_FAILED) return;

    uint64_t tgt_get = rva_get ? resolve_arm64ec_target(base, rva_get, redir_rva, redir_cnt) : 0;
    uint64_t tgt_set = rva_set ? resolve_arm64ec_target(base, rva_set, redir_rva, redir_cnt) : 0;
    uint64_t tgt_ue  = rva_unwind ? resolve_arm64ec_target(base, rva_unwind, redir_rva, redir_cnt) : 0;
    uint32_t det_get[4], det_set[4], det_ue[4];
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
            g_cw_rtl_unwind_tramp = (uint64_t)(uintptr_t)((uint8_t *)tpg + 256);
            uint64_t wrap_va = (uint64_t)(uintptr_t)&cw_rtl_unwind_ex_tramp;
            det_ue[0] = 0x58000050U;
            det_ue[1] = 0xD61F0200U;
            memcpy(&det_ue[2], &wrap_va, 8);
            ok_ue = 1;
        }
    }
    if (!ok_get && !ok_set && !ok_ue) {
        munmap(tpg, 0x4000);
        return;
    }
    if (mprotect(tpg, 0x4000, PROT_READ | PROT_EXEC) != 0) {
        munmap(tpg, 0x4000);
        return;
    }
    sys_icache_invalidate(tpg, 0x4000);

    int cnt = 0;
    if (ok_get && patch_bytes(tgt_get, (const uint8_t *)det_get, sizeof(det_get), 1)) cnt++;
    if (ok_set && patch_bytes(tgt_set, (const uint8_t *)det_set, sizeof(det_set), 1)) cnt++;
    int installed_ue = 0;
    if (ok_ue && patch_bytes(tgt_ue, (const uint8_t *)det_ue, sizeof(det_ue), 1)) {
        installed_ue = 1;
        fprintf(stderr, "[cw-ca] guarded ntdll RtlUnwindEx (+0x%llx)\n",
                (unsigned long long)(tgt_ue - base));
        fflush(stderr);
    }
    if (cnt > 0 || installed_ue) {
        fprintf(stderr, "[cw-ca] guarded ntdll Nt{Get,Set}ContextThread (%d patched)\n", cnt);
        fflush(stderr);
        g_ntctx_patched = 1;
    } else {
        munmap(tpg, 0x4000);
    }
}

/* --- Genuine x86-64 RFLAGS.TF single-step support (GPTK 4.0b4) --- */
static void sync_ca_single_step_mode(void *ca_ctx, uint64_t *ss_regs, uint8_t want_ss)
{
    if (!g_cw_ss_ready || !ca_ctx || !g_cafw_base) return;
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
    if (g_cw_ss_ready && exc_info && ca_ctx) {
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
                    static const char msg[] = "[cw-ca] delivered x86-64 RFLAGS.TF EXCEPTION_SINGLE_STEP\n";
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
    if (g_cw_ss_ready && ca_ctx && x86_ctx && exc_info) {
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
    if (g_cw_ss_ready && ca_ctx && gpr_state) {
        uint64_t eflags = 0;
        memcpy(&eflags, (const uint8_t *)gpr_state + 0x80, 8);
        uint8_t want_ss = (eflags & 0x100ULL) ? 1 : 0;
        sync_ca_single_step_mode(ca_ctx, NULL, want_ss);
        if (want_ss) {
            *(uint64_t *)((uint8_t *)ca_ctx + 0x180) = 0;
        }
    }
}

static int my_framework_init(uint32_t mach_thread, void *params)
{
    /* Tier A (ABI-independent): Wine ARM64EC ntdll.dll and main EXE are mapped
       before CrossArchitecture framework_init executes. */
    try_patch_ntdll_null_ctx();
    cw_discover_main_exe_range();

    if (!g_is_gptk4b4 || !params) {
        return g_orig_framework_init(mach_thread, params);
    }

    /* Tier B (strictly gated on SIL_CW_CA_ABI=gptk4b4) */
    void **slots = (void **)params;
    if (g_orig_perm_query && g_orig_perm_mprotect) {
        slots[4] = (void *)&cw_perm_query_neon_save;
        slots[5] = (void *)&cw_perm_mprotect_neon_save;
    }
    if (g_cw_sp_align_enabled && slots[4] == (void *)&cw_perm_query_neon_save) {
        init_sp_pad_page();
        if (g_cw_sp_pad_page && slots[0] && slots[8]) {
            g_cw_orig_boundary = slots[0];
            g_cw_orig_boundary_live = slots[8];
            slots[0] = (void *)&cw_host_boundary_enter;
            slots[8] = (void *)&cw_host_boundary_enter_live;
            if (g_perm_tracker_add) {
                g_perm_tracker_add((uint64_t)(uintptr_t)g_cw_sp_pad_page, 0x1000ULL, 0x20U);
            }
            fprintf(stderr, "[cw-ca] enabled universal ARM64EC SP-alignment boundary (pad=%p, fs_promote=%d)\n",
                    g_cw_sp_pad_page, g_fs_promote_enabled);
            fflush(stderr);
        }
    }
    void *dsp = atomic_load_explicit(&g_discord_stub_page, memory_order_acquire);
    if (dsp && g_perm_tracker_add) {
        g_perm_tracker_add((uint64_t)(uintptr_t)dsp, 0x1000ULL, 0x20U);
    }

    int ss_patched = 0;
    if (g_ss_enabled && g_cafw_base && g_ss_got_hooked && !g_cw_ss_ready) {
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
            if (patch_bytes(g_cafw_base + CAFW_OFF_TOGGLE_SS, (const uint8_t *)&brk_insn, 4, 1) &&
                patch_bytes(g_cafw_base + CAFW_OFF_JIT_DEC_MODE, (const uint8_t *)&dec_new, 4, 1) &&
                patch_bytes(g_cafw_base + CAFW_OFF_DEC_IS32_CSET, (const uint8_t *)&is32_new, 4, 1) &&
                patch_bytes(g_cafw_base + CAFW_OFF_JIT_GEN_MODE, (const uint8_t *)gen_new, 16, 1)) {
                g_init_ss_cache = (init_ss_cache_fn)(uintptr_t)(g_cafw_base + CAFW_OFF_INIT_SS_CACHE);
                g_translate_or_lookup = (translate_or_lookup_fn)(uintptr_t)(g_cafw_base + CAFW_OFF_TRANSLATE_LOOKUP);
                ss_patched = 1;
            }
        }
    }
    int rc = g_orig_framework_init(mach_thread, params);
    if (ss_patched && g_init_ss_cache && g_translate_or_lookup) {
        g_init_ss_cache();
        void *ss_hdr = *(void * const *)(uintptr_t)(g_cafw_base + CAFW_OFF_SS_CACHE_HDR_PTR);
        void *nm_hdr = *(void * const *)(uintptr_t)(g_cafw_base + CAFW_OFF_NORM_CACHE_HDR_PTR);
        if (ss_hdr && nm_hdr) {
            g_cw_ss_cache_hdr = ss_hdr;
            g_cw_norm_cache_hdr = nm_hdr;
            g_cw_ss_ready = 1;
            fprintf(stderr, "[cw-ca] enabled genuine x86-64 RFLAGS.TF single-step support\n");
            fflush(stderr);
        }
    }
    return rc;
}

static int my_determine_action(uint32_t mach_thread, void *ca_ctx, void *exc_info)
{
    uint32_t pre_kind = exc_info ? *(const uint32_t *)exc_info : 0;
    if (g_cw_ss_ready && pre_kind == 6 && ca_ctx && exc_info) {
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
    uint64_t pre_arm_pc = 0;
    uint32_t pre_esr = 0;
    uint32_t pre_insn = 0;
    int pre_is_align = 0;
    if (g_debug_enabled && pre_kind == 1 && exc_info) {
        uint64_t *ss = NULL;
        pre_arm_pc = get_exc_arm_pc(exc_info, &ss);
        if (ss && safe_read((uint64_t)(uintptr_t)((const uint8_t *)ss - 0x08), &pre_esr, sizeof(pre_esr)) &&
            (pre_esr & 0xF800003FU) == 0x90000021U) {
            pre_is_align = 1;
            if (pre_arm_pc) (void)safe_read(pre_arm_pc, &pre_insn, sizeof(pre_insn));
        }
    }
    int action = g_orig_determine_action(mach_thread, ca_ctx, exc_info);
    if (action == 3 && pre_kind == 1 && pre_acc == 2) {
        fs_record_write_fault(pre_far);
    }
    if (pre_is_align && atomic_fetch_add(&g_align_diag_hits, 1) < 16U) {
        uint64_t x86_rip = 0;
        uint64_t x86_rva = 0;
        uint8_t x86_bytes[16];
        int have_x86_bytes = 0;
        memset(x86_bytes, 0, sizeof(x86_bytes));
        if ((action == 1 || action == 3) && ca_ctx && g_orig_convert_to_x86) {
            uint8_t x86_ctx[0x480] __attribute__((aligned(16)));
            memset(x86_ctx, 0, sizeof(x86_ctx));
            g_orig_convert_to_x86(mach_thread, ca_ctx, exc_info, x86_ctx);
            memcpy(&x86_rip, x86_ctx + 0x98, 8);
            if (x86_rip >= 0x10000ULL && x86_rip < 0x7fffffffffffULL) {
                uint64_t eb = atomic_load_explicit(&g_cw_main_exe_base, memory_order_acquire);
                uint64_t es = atomic_load_explicit(&g_cw_main_exe_size, memory_order_relaxed);
                if (eb && es && x86_rip >= eb && (x86_rip - eb) < es) {
                    x86_rva = x86_rip - eb;
                }
                if (safe_read(x86_rip, x86_bytes, sizeof(x86_bytes))) {
                    have_x86_bytes = 1;
                }
            }
        }
        log_align_abort(action, pre_arm_pc, pre_insn, pre_far, pre_esr,
                        x86_rip, x86_rva, have_x86_bytes ? x86_bytes : NULL);
    }
    if (action != 1 || !exc_info || !g_orig_convert_to_x86 || !g_orig_convert_to_arm) {
        return action;
    }

    uint32_t kind = *(const uint32_t *)exc_info;
    if (kind != 2 && kind != 3 && kind != 6) {
        return action;
    }
    if (g_cw_ss_ready && kind == 6) {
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
        int len = decode_hint_nop(code, (int)sizeof(code));
        if (len > 0) {
            rip += (uint64_t)len;
            memcpy(x86_ctx + 0x98, &rip, 8);
            g_orig_convert_to_arm(mach_thread, ca_ctx, x86_ctx, exc_info);
            if (atomic_fetch_add(&g_hint_nop_hits, 1) == 0) {
                static const char msg[] = "[cw-ca] handled CrossArch HINT_NOP cleanly\n";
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
                static const char msg[] = "[cw-ca] handled CrossArch DIV/IDIV cleanly\n";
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
        (!g_orig_determine_action && !g_orig_framework_init)) return;

    uint64_t target_addr = g_orig_determine_action ? ((uint64_t)(uintptr_t)g_orig_determine_action & 0x0000FFFFFFFFFFFFULL) : 0;
    uint64_t fi_addr  = g_orig_framework_init ? ((uint64_t)(uintptr_t)g_orig_framework_init & 0x0000FFFFFFFFFFFFULL) : 0;
    uint64_t x86_addr = g_orig_convert_to_x86 ? ((uint64_t)(uintptr_t)g_orig_convert_to_x86 & 0x0000FFFFFFFFFFFFULL) : 0;
    uint64_t arm_addr = g_orig_convert_to_arm ? ((uint64_t)(uintptr_t)g_orig_convert_to_arm & 0x0000FFFFFFFFFFFFULL) : 0;
    uint64_t gpr_addr = g_orig_set_gpr_state  ? ((uint64_t)(uintptr_t)g_orig_set_gpr_state  & 0x0000FFFFFFFFFFFFULL) : 0;
    uint64_t res_addr = g_cw_orig_x86_resume  ? ((uint64_t)(uintptr_t)g_cw_orig_x86_resume  & 0x0000FFFFFFFFFFFFULL) : 0;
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
                        if (patch_bytes(slot_addr, (const uint8_t *)&repl, sizeof(repl), 0)) {
                            fprintf(stderr, "[cw-ca] hooked libcrossarchitecture.so determine_action GOT slot\n");
                            fflush(stderr);
                            g_ca_hooked = 1;
                        }
                    } else if (!g_fi_hooked && fi_addr && stripped == fi_addr) {
                        uint64_t repl = (uint64_t)(uintptr_t)&my_framework_init;
                        if (patch_bytes(slot_addr, (const uint8_t *)&repl, sizeof(repl), 0)) {
                            fprintf(stderr, "[cw-ca] hooked libcrossarchitecture.so framework_init GOT slot\n");
                            fflush(stderr);
                            g_fi_hooked = 1;
                        }
                    } else if (g_ss_enabled && !g_ss_got_hooked && x86_addr && stripped == x86_addr) {
                        uint64_t repl = (uint64_t)(uintptr_t)&my_convert_to_x86;
                        if (patch_bytes(slot_addr, (const uint8_t *)&repl, sizeof(repl), 0)) ss_slots |= 1u;
                    } else if (g_ss_enabled && !g_ss_got_hooked && arm_addr && stripped == arm_addr) {
                        uint64_t repl = (uint64_t)(uintptr_t)&my_convert_to_arm;
                        if (patch_bytes(slot_addr, (const uint8_t *)&repl, sizeof(repl), 0)) ss_slots |= 2u;
                    } else if (g_ss_enabled && !g_ss_got_hooked && gpr_addr && stripped == gpr_addr) {
                        uint64_t repl = (uint64_t)(uintptr_t)&my_set_gpr_state;
                        if (patch_bytes(slot_addr, (const uint8_t *)&repl, sizeof(repl), 0)) ss_slots |= 4u;
                    } else if (g_ss_enabled && !g_ss_got_hooked && res_addr && stripped == res_addr) {
                        uint64_t repl = (uint64_t)(uintptr_t)&cw_x86_resume_tramp;
                        if (patch_bytes(slot_addr, (const uint8_t *)&repl, sizeof(repl), 0)) ss_slots |= 8u;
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

static void on_dyld_image_added(const struct mach_header *mh, intptr_t slide)
{
    if (!mh || mh->magic != MH_MAGIC_64) return;
    if (g_ca_hooked && g_fi_hooked && (!g_ss_enabled || g_ss_got_hooked) &&
        g_tess_patched && g_orig_invalidate_region && g_wm_flush_patched &&
        g_ntdll_rc_patched && g_w32_show_patched &&
        (g_ca_mic_patched || g_mic_capture_enabled)) return;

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
        uint64_t p_teb = find_macho_sym(g_ntdll_mh, g_ntdll_slide, "_NtCurrentTeb");
        if (p_teb) g_ntdll_current_teb = (ntdll_current_teb_fn)(uintptr_t)p_teb;
        try_patch_ntdll_restore_context();
    }

    if (!g_w32_show_patched && strcasestr(dli.dli_fname, "win32u.so")) {
        try_hook_win32u_show_window((const struct mach_header_64 *)mh, slide);
    }

    if (!g_cafw_base && strcasestr(dli.dli_fname, "CrossArchitecture.framework")) {
        const struct mach_header_64 *mh64 = (const struct mach_header_64 *)mh;
        uint64_t p_det = find_macho_sym(mh64, slide, "_determine_action");
        uint64_t p_x86 = find_macho_sym(mh64, slide, "_convert_to_x86_context");
        uint64_t p_arm = find_macho_sym(mh64, slide, "_convert_to_arm_context");
        uint64_t p_inv = find_macho_sym(mh64, slide, "_invalidate_region");
        if (p_det) g_orig_determine_action = (determine_action_fn)(uintptr_t)p_det;
        if (p_x86) g_orig_convert_to_x86   = (convert_to_x86_fn)(uintptr_t)p_x86;
        if (p_arm) g_orig_convert_to_arm   = (convert_to_arm_fn)(uintptr_t)p_arm;
        if (p_inv) g_orig_invalidate_region = (invalidate_region_fn)(uintptr_t)p_inv;
        g_cafw_base = (uint64_t)(uintptr_t)mh;
        uint64_t p_fi  = find_macho_sym(mh64, slide, "_framework_init");
        uint64_t p_gpr = find_macho_sym(mh64, slide, "_set_context_gpr_state");
        uint64_t p_res = find_macho_sym(mh64, slide, "_x86_resume");
        if (p_fi)  g_orig_framework_init = (framework_init_fn)(uintptr_t)p_fi;
        if (p_gpr) g_orig_set_gpr_state  = (set_gpr_state_fn)(uintptr_t)p_gpr;
        if (p_res) g_cw_orig_x86_resume  = (void *)(uintptr_t)p_res;
        setup_decode_lock_fix(g_cafw_base);
        try_hook_libca_got();
    }

    if ((!g_ca_hooked || !g_fi_hooked || (g_ss_enabled && !g_ss_got_hooked) || !g_ntdll_rc_patched) &&
        strcasestr(dli.dli_fname, "libcrossarchitecture.so")) {
        g_libca_mh = (const struct mach_header_64 *)mh;
        g_libca_slide = slide;
        if (!g_orig_perm_query) {
            uint64_t pq = find_macho_sym(g_libca_mh, slide, "_permission_tracker_query");
            uint64_t pm = find_macho_sym(g_libca_mh, slide, "_permission_tracker_mprotect");
            uint64_t pa = find_macho_sym(g_libca_mh, slide, "__Z22permission_tracker_addyyj");
            if (pq) g_orig_perm_query = (void *)(uintptr_t)pq;
            if (pm) g_orig_perm_mprotect = (perm_mprotect_fn)(uintptr_t)pm;
            if (pa) g_perm_tracker_add = (perm_add_fn)(uintptr_t)pa;
        }
        if (!g_is_ec_bitmap) {
            uint64_t p_ec = find_macho_sym(g_libca_mh, slide, "__Z24is_host_region_ec_bitmapy");
            if (p_ec) g_is_ec_bitmap = (is_ec_bitmap_fn)(uintptr_t)p_ec;
        }
        if (!g_orig_determine_action) {
            g_orig_determine_action  = (determine_action_fn)dlsym(RTLD_DEFAULT, "determine_action");
            g_orig_convert_to_x86    = (convert_to_x86_fn)dlsym(RTLD_DEFAULT, "convert_to_x86_context");
            g_orig_convert_to_arm    = (convert_to_arm_fn)dlsym(RTLD_DEFAULT, "convert_to_arm_context");
            g_orig_invalidate_region = (invalidate_region_fn)dlsym(RTLD_DEFAULT, "invalidate_region");
            if (!g_orig_framework_init) g_orig_framework_init = (framework_init_fn)dlsym(RTLD_DEFAULT, "framework_init");
            if (!g_orig_set_gpr_state)  g_orig_set_gpr_state  = (set_gpr_state_fn)dlsym(RTLD_DEFAULT, "set_context_gpr_state");
            if (!g_cw_orig_x86_resume)  g_cw_orig_x86_resume  = dlsym(RTLD_DEFAULT, "x86_resume");
        }
        try_patch_ntdll_restore_context();
        try_hook_libca_got();
    }

    if (!g_tess_patched && strcasestr(dli.dli_fname, "D3DMetal.framework")) {
        const char *env = getenv("COLDWAR_SKIP_TESS");
        if (env && env[0] == '1') {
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
                    0x00, 0x00, 0x80, 0xD2,
                    0xC0, 0x03, 0x5F, 0xD6
                };
                if (safe_read(sym, got_hull, sizeof(got_hull)) &&
                    memcmp(got_hull, expected_hull, sizeof(expected_hull)) == 0 &&
                    patch_bytes(sym, ret_null, sizeof(ret_null), 1)) {
                    fprintf(stderr, "[cw-ca] skipped D3DMStageCache::CompileHull (arm64)\n");
                    fflush(stderr);
                    g_tess_patched = 1;
                }
            }
        } else {
            g_tess_patched = 1;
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

/* --- Guest x86-64 DLL compatibility patches (strictly in-memory) --- */
static int g_bink_done = 0;
static int g_gfesdk_done = 0;
static int g_discord_done = 0;

static void try_patch_discord_veh_bridge(uint64_t base)
{
    if (g_discord_done) return;
    const char *env = getenv("COLDWAR_DISCORD_VEH");
    if (env && env[0] == '0') { g_discord_done = 1; return; }

    /* Verify exact offline discord_game_sdk.dll RtlDispatchException hook site
     * (RVA 0x4b75..0x4b97) and NtContinue calls (RVA 0x4596, 0x45b9) before patching. */
    static const uint8_t expected_hook_site[34] = {
        0x48, 0x8D, 0x0D, 0xCC, 0x5C, 0x00, 0x00, /* lea rcx, "ntdll.dll" */
        0xE8, 0x1F, 0x10, 0x00, 0x00,             /* call scan_pattern */
        0x4C, 0x8D, 0x05, 0xA8, 0xF9, 0xFF, 0xFF, /* lea r8, handler (0x4530) */
        0x48, 0x8B, 0xD0,                         /* mov rdx, rax */
        0x48, 0x8D, 0x0D, 0x0E, 0xC2, 0x00, 0x00, /* lea rcx, hook_obj */
        0xE8, 0x59, 0xCC, 0xFF, 0xFF              /* call hook::create */
    };
    static const uint8_t expected_ntc1[5] = { 0xE8, 0x55, 0xF7, 0xFF, 0xFF };
    static const uint8_t expected_ntc2[5] = { 0xE8, 0x32, 0xF7, 0xFF, 0xFF };

    uint8_t cur_site[34], cur_ntc1[5], cur_ntc2[5];
    if (!safe_read(base + 0x4b75ULL, cur_site, sizeof(cur_site)) ||
        !safe_read(base + 0x4596ULL, cur_ntc1, sizeof(cur_ntc1)) ||
        !safe_read(base + 0x45b9ULL, cur_ntc2, sizeof(cur_ntc2))) {
        return;
    }
    if (memcmp(cur_site, expected_hook_site, sizeof(expected_hook_site)) != 0 ||
        memcmp(cur_ntc1, expected_ntc1, sizeof(expected_ntc1)) != 0 ||
        memcmp(cur_ntc2, expected_ntc2, sizeof(expected_ntc2)) != 0) {
        /* Official Steam/Battle.net discord_game_sdk.dll does not carry the
         * offline RtlDispatchException hook; stop rescanning all VM regions. */
        g_discord_done = 1;
        return;
    }

    void *pg = mmap(NULL, 0x4000, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (pg == MAP_FAILED) return;
    uint8_t *b = (uint8_t *)pg;
    memset(b, 0xCC, 0x4000);
    uint64_t pg_va = (uint64_t)(uintptr_t)pg;

    /* Layout inside g_discord_stub_page:
     *   +0x000: orig_stub (returns 0 -> EXCEPTION_CONTINUE_SEARCH)
     *   +0x010: veh_wrapper(EXCEPTION_POINTERS *ep)
     *   +0x080: install_veh_stub(void)
     *   +0x180: "kernel32.dll\0"
     *   +0x1a0: "AddVectoredExceptionHandler\0"
     */
    uint64_t orig_stub_va    = pg_va + 0x000ULL;
    uint64_t veh_wrapper_va  = pg_va + 0x010ULL;
    uint64_t install_stub_va = pg_va + 0x080ULL;
    uint64_t str_k32_va      = pg_va + 0x180ULL;
    uint64_t str_addveh_va   = pg_va + 0x1a0ULL;

    /* +0x000: xor eax, eax; ret */
    b[0] = 0x31; b[1] = 0xC0; b[2] = 0xC3;

    /* +0x180 / +0x1a0: ASCII strings */
    memcpy(b + 0x180, "kernel32.dll", 13);
    memcpy(b + 0x1a0, "AddVectoredExceptionHandler", 28);

    /* +0x010: veh_wrapper(rcx = EXCEPTION_POINTERS*) */
    uint64_t handler_va = base + 0x4530ULL;
    uint8_t *p = b + 0x010;
    /* sub rsp, 0x28 */
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xEC; *p++ = 0x28;
    /* mov rdx, [rcx + 8] */
    *p++ = 0x48; *p++ = 0x8B; *p++ = 0x51; *p++ = 0x08;
    /* mov rcx, [rcx] */
    *p++ = 0x48; *p++ = 0x8B; *p++ = 0x09;
    /* movabs rax, handler_va */
    *p++ = 0x48; *p++ = 0xB8; memcpy(p, &handler_va, 8); p += 8;
    /* call rax */
    *p++ = 0xFF; *p++ = 0xD0;
    /* test al, al ; jz +10 (to xor eax, eax) */
    *p++ = 0x84; *p++ = 0xC0;
    *p++ = 0x74; *p++ = 0x0A;
    /* mov eax, -1 ; add rsp, 0x28 ; ret (5+4+1 = 10 bytes) */
    *p++ = 0xB8; *p++ = 0xFF; *p++ = 0xFF; *p++ = 0xFF; *p++ = 0xFF;
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xC4; *p++ = 0x28;
    *p++ = 0xC3;
    /* xor eax, eax ; add rsp, 0x28 ; ret */
    *p++ = 0x31; *p++ = 0xC0;
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xC4; *p++ = 0x28;
    *p++ = 0xC3;

    /* +0x080: install_veh_stub() */
    uint64_t orig_slot_va = base + 0x10dc0ULL;
    uint64_t iat_gmh_va   = base + 0x0a070ULL; /* GetModuleHandleA IAT */
    uint64_t iat_gpa_va   = base + 0x0a080ULL; /* GetProcAddress IAT */
    p = b + 0x080;
    /* sub rsp, 0x28 */
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xEC; *p++ = 0x28;
    /* movabs rax, orig_slot_va ; movabs rcx, orig_stub_va ; mov [rax], rcx */
    *p++ = 0x48; *p++ = 0xB8; memcpy(p, &orig_slot_va, 8); p += 8;
    *p++ = 0x48; *p++ = 0xB9; memcpy(p, &orig_stub_va, 8); p += 8;
    *p++ = 0x48; *p++ = 0x89; *p++ = 0x08;
    /* movabs rcx, str_k32_va ; movabs rax, iat_gmh_va ; call qword ptr [rax] */
    *p++ = 0x48; *p++ = 0xB9; memcpy(p, &str_k32_va, 8); p += 8;
    *p++ = 0x48; *p++ = 0xB8; memcpy(p, &iat_gmh_va, 8); p += 8;
    *p++ = 0xFF; *p++ = 0x10;
    /* test rax, rax ; jz .done */
    *p++ = 0x48; *p++ = 0x85; *p++ = 0xC0;
    *p++ = 0x74; uint8_t *jz1 = p++;
    /* mov rcx, rax ; movabs rdx, str_addveh_va ; movabs rax, iat_gpa_va ; call qword ptr [rax] */
    *p++ = 0x48; *p++ = 0x89; *p++ = 0xC1;
    *p++ = 0x48; *p++ = 0xBA; memcpy(p, &str_addveh_va, 8); p += 8;
    *p++ = 0x48; *p++ = 0xB8; memcpy(p, &iat_gpa_va, 8); p += 8;
    *p++ = 0xFF; *p++ = 0x10;
    /* test rax, rax ; jz .done */
    *p++ = 0x48; *p++ = 0x85; *p++ = 0xC0;
    *p++ = 0x74; uint8_t *jz2 = p++;
    /* mov ecx, 1 ; movabs rdx, veh_wrapper_va ; call rax */
    *p++ = 0xB9; *p++ = 0x01; *p++ = 0x00; *p++ = 0x00; *p++ = 0x00;
    *p++ = 0x48; *p++ = 0xBA; memcpy(p, &veh_wrapper_va, 8); p += 8;
    *p++ = 0xFF; *p++ = 0xD0;
    /* .done: add rsp, 0x28 ; ret */
    *jz1 = (uint8_t)(p - (jz1 + 1));
    *jz2 = (uint8_t)(p - (jz2 + 1));
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xC4; *p++ = 0x28;
    *p++ = 0xC3;

    if (mprotect(pg, 0x4000, PROT_READ | PROT_EXEC) != 0) {
        munmap(pg, 0x4000);
        return;
    }
    sys_icache_invalidate(pg, 0x4000);
    /* cw_perm_query_c serves g_discord_stub_page lock-free; avoid racing
     * libcrossarchitecture's permission_tracker from this background thread. */
    atomic_store_explicit(&g_discord_stub_page, pg, memory_order_release);

    /* NOP out the two NtContinue calls inside 0x4530 so veh_wrapper returns
     * EXCEPTION_CONTINUE_EXECUTION (-1) and Wine restores context natively. */
    static const uint8_t nop5[5] = { 0x90, 0x90, 0x90, 0x90, 0x90 };
    uint8_t call_stub[34];
    memset(call_stub, 0x90, sizeof(call_stub));
    call_stub[0] = 0x48; call_stub[1] = 0xB8;
    memcpy(call_stub + 2, &install_stub_va, 8);
    call_stub[10] = 0xFF; call_stub[11] = 0xD0;

    if (patch_bytes(base + 0x4596ULL, nop5, sizeof(nop5), 1) &&
        patch_bytes(base + 0x45b9ULL, nop5, sizeof(nop5), 1) &&
        patch_bytes(base + 0x4b75ULL, call_stub, sizeof(call_stub), 1)) {
        invalidate_guest_code(base + 0x4596ULL, 0x30);
        invalidate_guest_code(base + 0x4b75ULL, sizeof(call_stub));
        fprintf(stderr, "[cw-ca] bridged discord_game_sdk.dll exception handler to Wine VEH (stub=%p)\n", pg);
        fflush(stderr);
        g_discord_done = 1;
    }
}

static void try_patch_guest_dll_at(uint64_t base, int want_bink)
{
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

    uint32_t exp_rva = 0, exp_sz = 0;
    memcpy(&exp_rva, hdr + pe + 24 + 112, 4);
    memcpy(&exp_sz,  hdr + pe + 24 + 116, 4);
    if (!exp_rva || exp_sz < 40) return;

    uint32_t exp_dir[10];
    if (!safe_read(base + exp_rva, exp_dir, sizeof(exp_dir))) return;
    char dll_name[64];
    memset(dll_name, 0, sizeof(dll_name));
    if (!safe_read(base + exp_dir[3], dll_name, sizeof(dll_name) - 1)) return;

    if (!g_discord_done && strcasecmp(dll_name, "discord_game_sdk.dll") == 0) {
        try_patch_discord_veh_bridge(base);
        return;
    }

    uint32_t nnames = exp_dir[6];
    uint32_t funcs_rva = exp_dir[7], names_rva = exp_dir[8], ords_rva = exp_dir[9];
    if (nnames == 0 || nnames > 512) return;

    if (!g_gfesdk_done && strncasecmp(dll_name, "GfeSDK", 6) == 0) {
        for (uint32_t i = 0; i < nnames; i++) {
            uint32_t nrva = 0;
            if (!safe_read(base + names_rva + i * 4, &nrva, 4)) continue;
            char fname[64];
            memset(fname, 0, sizeof(fname));
            if (!safe_read(base + nrva, fname, sizeof(fname) - 1)) continue;
            if (strcmp(fname, "NVGSDK_Create") == 0) {
                uint16_t ord = 0;
                uint32_t frva = 0;
                if (safe_read(base + ords_rva + i * 2, &ord, 2) &&
                    safe_read(base + funcs_rva + (uint32_t)ord * 4, &frva, 4)) {
                    uint64_t va = base + frva;
                    static const uint8_t ret_err[6] = { 0xB8, 0x02, 0xFC, 0xFF, 0xFF, 0xC3 };
                    if (patch_bytes(va, ret_err, sizeof(ret_err), 1)) {
                        invalidate_guest_code(va, sizeof(ret_err));
                        fprintf(stderr, "[cw-ca] stubbed GfeSDK!NVGSDK_Create -> -1022\n");
                        fflush(stderr);
                        g_gfesdk_done = 1;
                    }
                }
                break;
            }
        }
        return;
    }

    if (!want_bink || g_bink_done || strncasecmp(dll_name, "bink2w64", 8) != 0) return;

    /* Note: BlackOpsColdWar.exe only imports BinkGetGPUDataBuffersInfo /
       BinkRegisterGPUDataBuffers (no CPU frame-buffer fallback). Stubbing
       BinkGetGPUDataBuffersInfo to 0 breaks Create_Bink_textures_D3D12
       (0x01a2dd20) and aborts every .bk2 cutscene/loading movie. Only force
       synchronous BinkDoFrame if the user explicitly opts in (COLDWAR_BINK_FIX=1). */
    uint64_t va_doframe = 0, va_asyncmulti = 0;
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
    }
    if (!va_doframe || !va_asyncmulti) return;

    int patched = 0;
    int64_t rel = (int64_t)va_doframe - (int64_t)(va_asyncmulti + 9);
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
        if (patch_bytes(va_asyncmulti, stub, sizeof(stub), 1)) {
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
        if (patch_bytes(va_asyncmulti, stub, sizeof(stub), 1)) {
            invalidate_guest_code(va_asyncmulti, sizeof(stub));
            patched++;
        }
    }
    if (patched > 0) {
        fprintf(stderr, "[cw-ca] applied %d Bink2 cutscene fixes (CPU sync decode)\n", patched);
        fflush(stderr);
        g_bink_done = 1;
    }
}

static void *guest_dll_patch_thread(void *arg)
{
    (void)arg;
    const char *env = getenv("COLDWAR_BINK_FIX");
    int want_bink = (env && env[0] == '1');
    /* Fast poll for the first 3 s to patch early-loaded DLLs (bink2w64,
     * discord_game_sdk), then slower polling up to ~60 s for late-loaded
     * renderer DLLs (GfeSDK), then exit so gameplay has zero VM-scan load. */
    for (int attempt = 0; attempt < 288; attempt++) {
        mach_vm_address_t addr = 0x100000000ULL;
        while (addr < 0x700000000000ULL) {
            mach_vm_size_t sz = 0;
            vm_region_basic_info_data_64_t info;
            mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
            mach_port_t obj = MACH_PORT_NULL;
            kern_return_t kr = mach_vm_region(mach_task_self(), &addr, &sz,
                                              VM_REGION_BASIC_INFO_64,
                                              (vm_region_info_t)&info, &cnt, &obj);
            if (kr != KERN_SUCCESS) break;
            if ((info.protection & VM_PROT_READ) && sz >= 0x1000 && addr >= 0x100000000ULL) {
                try_patch_guest_dll_at(addr, want_bink);
                if (g_discord_done && g_gfesdk_done && (!want_bink || g_bink_done)) {
                    if (g_debug_enabled) {
                        uint32_t rc_hits = __atomic_load_n(&g_cw_usr1_stack_fix_hits, __ATOMIC_RELAXED);
                        fprintf(stderr, "[cw-ca] guest DLL patching complete (sigusr1_stack_guard_hits=%u)\n", rc_hits);
                        fflush(stderr);
                    }
                    return NULL;
                }
            }
            if (sz == 0) break;
            addr += sz;
        }
        usleep(attempt < 60 ? 50000 : 250000);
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
                patch_bytes(slot_va, tramp, sizeof(tramp), 1)) {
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
                patch_bytes(slot_va, tramp, sizeof(tramp), 1)) {
                patched_ff25++;
            }
        }
    }
    if (out_ff25_patched) *out_ff25_patched = patched_ff25;
    return patched_hex;
}

#define SHADOW_CACHE_SLOTS 32
#define NONSHADOW_CACHE_SLOTS 64
static atomic_ullong g_shadow_seen_base[SHADOW_CACHE_SLOTS];
static atomic_ullong g_nonshadow_64k[NONSHADOW_CACHE_SLOTS];
static atomic_uint   g_nonshadow_next = 0;
static atomic_uint   g_shadow_lock = 0;

static void try_redirect_shadow_pe_prejit(uint64_t pc)
{
    uint64_t pc64k = pc & ~0xFFFFULL;
    for (int i = 0; i < NONSHADOW_CACHE_SLOTS; i++) {
        uint64_t b = atomic_load_explicit(&g_nonshadow_64k[i], memory_order_acquire);
        if (b == pc64k) return;
        if (b == 0) break;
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
        for (int i = 0; i < SHADOW_CACHE_SLOTS; i++) {
            uint64_t b = atomic_load_explicit(&g_shadow_seen_base[i], memory_order_acquire);
            if (b == scan) return;
            if (b == 0) break;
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
        if (magic != 0x20b || nsec == 0 || nsec > 32 || img_sz < 0x2000 || img_sz > 0x10000000U) continue;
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
        for (int i = 0; i < SHADOW_CACHE_SLOTS; i++) {
            uint64_t b = atomic_load_explicit(&g_shadow_seen_base[i], memory_order_relaxed);
            if (b == scan) { already = 1; break; }
            if (b == 0 && free_slot < 0) { free_slot = i; break; }
        }
        if (already) {
            atomic_store_explicit(&g_shadow_lock, 0, memory_order_release);
            return;
        }
        if (!hex_va || hex_vsz < 16 || hex_va + hex_vsz > img_sz) {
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
                    "[cw-ca] pre-redirected shadow PE %s (base=0x%llx -> real=0x%llx, hex=%u, ff25=%u)\n",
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
        uint32_t idx = atomic_fetch_add_explicit(&g_nonshadow_next, 1, memory_order_relaxed) % NONSHADOW_CACHE_SLOTS;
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
                const char *p1 = "[cw-ca] redirected shadow PE ";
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
static void coldwar_ca_init(void)
{
    if (!is_coldwar_process()) return;
    const char *ncg = getenv("COLDWAR_CA_NTCTX_GUARD");
    if (ncg && ncg[0] == '0') g_ntctx_guard_enabled = 0;
    const char *uwf = getenv("COLDWAR_CA_UNWIND_FIX");
    if (uwf && uwf[0] == '0') g_unwind_fix_enabled = 0;
    if (!g_ntctx_guard_enabled && !g_unwind_fix_enabled) g_ntctx_patched = 1;

    const char *abi = getenv("SIL_CW_CA_ABI");
    g_is_gptk4b4 = (abi && strcmp(abi, "gptk4b4") == 0) ? 1 : 0;
    if (!g_is_gptk4b4) {
        g_cw_sp_align_enabled = 0;
        g_fs_promote_enabled = 0;
    }
    const char *sse = getenv("COLDWAR_CA_SINGLE_STEP");
    g_ss_enabled = g_is_gptk4b4 && !(sse && sse[0] == '0');
    const char *lfe = getenv("COLDWAR_CA_LOCK_FIX");
    g_lock_fix_enabled = g_is_gptk4b4 && !(lfe && lfe[0] == '0');
    const char *fsp = getenv("COLDWAR_CA_FS_PROMOTE");
    if (fsp && fsp[0] == '0') g_fs_promote_enabled = 0;
    const char *spa = getenv("COLDWAR_CA_SP_ALIGN");
    if (spa && spa[0] == '0') g_cw_sp_align_enabled = 0;
    if (!g_ntctx_guard_enabled && !g_unwind_fix_enabled &&
        !g_cw_sp_align_enabled && !g_fs_promote_enabled && !g_ss_enabled &&
        !g_lock_fix_enabled) {
        g_fi_hooked = 1;
    }
    const char *sff = getenv("COLDWAR_CA_SHADOW_FF25");
    if (sff && sff[0] == '0') g_shadow_ff25_enabled = 0;
    const char *wmf = getenv("COLDWAR_WINEMAC_FIX");
    if (wmf && wmf[0] == '0') g_wm_flush_patched = 1;
    const char *ssf = getenv("COLDWAR_CA_SIGUSR1_STACK_FIX");
    if (ssf && ssf[0] == '0') g_ntdll_rc_patched = 1;
    const char *pt  = getenv("COLDWAR_PERF_TUNE");
    const char *dopt = getenv("COLDWAR_DISMISS_OPTIMAL");
    if ((pt && pt[0] == '0') || (dopt && dopt[0] == '0')) g_dismiss_optimal_enabled = 0;
    const char *af = getenv("COLDWAR_AUTO_FOCUS");
    if (af && af[0] == '0') g_auto_focus_enabled = 0;
    const char *sil_mc = getenv("SIL_MIC_CAPTURE");
    const char *mc = getenv("COLDWAR_MIC_CAPTURE");
    if (sil_mc && sil_mc[0] == '0' && sil_mc[1] == '\0') {
        g_mic_capture_enabled = 0;
        g_mic_forced_off = 1;
    } else if (mc && mc[0] == '1') {
        g_mic_capture_enabled = 1;
    }
    const char *dbg = getenv("COLDWAR_CA_DEBUG");
    if (dbg && dbg[0] && dbg[0] != '0') g_debug_enabled = 1;
    if (!g_dismiss_optimal_enabled && !g_auto_focus_enabled && !g_debug_enabled) g_w32_show_patched = 1;

    _dyld_register_func_for_add_image(on_dyld_image_added);
    pthread_t th;
    if (pthread_create(&th, NULL, guest_dll_patch_thread, NULL) == 0) {
        pthread_detach(th);
    }
}
