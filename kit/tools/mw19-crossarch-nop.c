/*
 * Siliconium: Call of Duty: Modern Warfare (2019) / IW8-Mod Native ARM64
 * CrossArchitecture runtime interposer for Optimized Wine 12 + Apple GPTK 4
 * (Metal 3 or 4).
 *
 * Strictly scoped to ModernWarfare.exe (never activates in wineserver, sc.exe,
 * winedevice-ec.exe, wineboot, regedit, CrashHandler, bootstrapper, or any
 * other process). Zero game files modified, zero ModernWarfare.exe code pages
 * modified. Wine compatibility changes are process-local. No files on disk
 * are patched. The ARM64EC boundary uses GPTK 4.0b4-specific layouts.
 *
 * Fixes:
 *   1. CrossArchitecture HINT_NOP & DIV/IDIV interposer:
 *      ModernWarfare.exe executes register-form HINT_NOP encodings (0F 18..1F,
 *      0F 0D) that Apple's CrossArchitecture.framework JIT (rosetta_xtajit)
 *      rejects with SIGILL -> STATUS_ILLEGAL_INSTRUCTION (0xC000001D).
 *      Hooking libcrossarchitecture.so's __DATA_CONST,__got slot for
 *      determine_action() lets us inspect SIGILL/SIGFPE via Apple's own
 *      convert_to_x86_context() / convert_to_arm_context() API, advance RIP
 *      past HINT_NOP (or zero RAX/RDX past timestamp DIV/IDIV by zero), and
 *      resume execution cleanly before Wine ever dispatches a Windows
 *      exception — avoiding Arxan VEH races while forwarding intentional UD2
 *      (0F 0B) and all other faults untouched to Wine/Arxan.
 *
 *   2. D3DMetal (arm64) D3DMStageCache::CompileHull short-circuit
 *      (disable with MW19_SKIP_TESS=0):
 *      IW8 precompiles 65-116 tessellation (HS+DS) PSOs even with Tessellation
 *      Off; Apple's AGX ObjectProgramKey compiler crashes MTLCompilerService
 *      repeatedly per hull PSO, stalling map/MP loads for 40-50s. Returning
 *      NULL takes D3DMetal's clean no-op PSO path in nanoseconds.
 *
 *   3. Bink2 cutscene macroblock fix (disable with MW19_BINK_FIX=0):
 *      Dynamically locates bink2w64.dll's PE32+ export table in memory and
 *      forces clean synchronous CPU decode (BinkGetGPUDataBuffersInfo -> 0,
 *      BinkShouldSkip -> 0, BinkDoFrameAsyncMulti -> sync BinkDoFrame + 1),
 *      invalidating any cached CrossArch JIT translations on the patched page.
 *
 * Note: Fragment-output NaN-to-zero flush is enabled natively on CrossArch via
 * D3DM_EXE_OVERRIDE="gotg.exe" without touching libmetalirconverter.dylib.
 *
 *   4. Verified ARM64EC builds only. Handle unaligned guest stacks, Wine
 *      context and unwind errors, incomplete Wine export tables, and repeated
 *      JIT invalidations from data sharing a host page with translated code.
 *      Keep Wine's ARM64EC ucrtbase for correct exception handling.
 *
 *   5. MW 1.67 only. Preserve guest RFLAGS.TF across context switches, deliver
 *      single-step exceptions from the translator to Wine, rewrite
 *      GfeSDK!NVGSDK_Create -> -1022 in CrossArch decode_insn with zero guest
 *      memory writes (MW19_GFESDK_JIT), and resolve a NULL ReleaseDC slot
 *      (+0xb25df60) dynamically from live user32.dll on the periodic GDI
 *      screenshot INT3 check (MW19_CA_RELEASEDC_FIX).
 *
 *   6. Verified Verdansk 1.44 (wz144) only (disable with MW19_CA_HAVOK_GUARD=0
 *      or MW19_CA_MEMPAGED_GUARD=0):
 *      (a) Recover cleanly from Havok hknpSimdTreeBroadPhase raycasts that
 *          dereference an unloaded mp_don4_cg_* transient hknpShape* or
 *          corrupted vtable during Warzone CLOSEST collision streaming,
 *          treating the stale leaf as a ray miss.
 *      (b) Re-commit decommitted (PROT_NONE, max RWX) high-address Mem_Paged
 *          regions when DB_Thread/Stream_Thread writes transient fastfiles
 *          (mp_don4_*_tr.ff) across a concurrent pre-match/infil decommit race.
 *      Zero ModernWarfare.exe code pages are modified.
 *
 *   7. CoreAudio eCapture Direct Scanout guard (disable mic privacy dot):
 *      Hooks winecoreaudio.so ___wine_unix_call_funcs[4] (unix_get_endpoint_ids)
 *      to return S_OK / num=0 for flow==1 (eCapture) while leaving eRender
 *      playback untouched. Enabled by default for both MW19 and IW8-Mod
 *      (Warzone) so macOS's orange mic dot never forces WindowServer Composite
 *      over Direct scanout (opt-in voice chat via MW19_MIC_CAPTURE=1 or
 *      IW8MOD_MIC_CAPTURE=1, subject to global SIL_MIC_CAPTURE=0).
 *
 * Build:
 *   clang -arch arm64 -mmacosx-version-min=15.0 -shared -O2 -Wall -Wextra -Werror \
 *     -Wl,-install_name,@rpath/libmw19-crossarch-arm64.dylib \
 *     -o kit/payload/mw19/libmw19-crossarch-arm64.dylib \
 *     kit/tools/mw19-crossarch-nop.c kit/tools/mw19-crossarch-tramp.S
 *   codesign -s - --force kit/payload/mw19/libmw19-crossarch-arm64.dylib
 */

#include <crt_externs.h>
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
#include <time.h>
#include <unistd.h>

#define DYLD_INTERPOSE(_replacement, _replacee) \
    __attribute__((used)) static struct { \
        const void *replacement; \
        const void *replacee; \
    } _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)(unsigned long)&_replacement, \
        (const void *)(unsigned long)&_replacee \
    };

typedef int  (*determine_action_fn)(uint32_t mach_thread, void *ca_ctx, void *exc_info);
typedef void (*convert_to_x86_fn)(uint32_t mach_thread, void *ca_ctx, void *exc_info, void *x86_ctx);
typedef void (*convert_to_arm_fn)(uint32_t mach_thread, void *ca_ctx, void *x86_ctx, void *exc_info);
typedef void (*invalidate_region_fn)(uint32_t mach_thread, uint64_t addr, uint64_t size);
typedef int      (*is_ec_bitmap_fn)(uint64_t addr);
typedef void     (*set_gpr_state_fn)(void *ca_ctx, const void *gpr_state);
typedef void     (*init_ss_cache_fn)(void);
typedef uint64_t (*translate_or_lookup_fn)(uint32_t mach_thread, uint64_t x86_rip, uint8_t single_step);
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

static determine_action_fn    g_orig_determine_action = NULL;
static convert_to_x86_fn    g_orig_convert_to_x86   = NULL;
static convert_to_arm_fn    g_orig_convert_to_arm   = NULL;
static _Atomic uintptr_t    g_orig_invalidate_region_ptr = 0;

static inline invalidate_region_fn load_invalidate_region(void)
{
    return (invalidate_region_fn)atomic_load_explicit(&g_orig_invalidate_region_ptr, memory_order_acquire);
}
static is_ec_bitmap_fn      g_is_ec_bitmap          = NULL;
static uint64_t * const    *g_ec_bitmap_ptr         = NULL;

static const struct mach_header_64 *g_libca_mh = NULL;
static intptr_t g_libca_slide = 0;
static const struct mach_header_64 *g_ntdll_mh = NULL;
static intptr_t g_ntdll_slide = 0;
static volatile int g_ntdll_rc_patched = 0;
static volatile int g_wm_flush_patched = 0;
static void *(*g_wm_get_win_data)(void *) = NULL;
static void  (*g_wm_release_win_data)(void *) = NULL;
static void  (*g_wm_set_view_hidden)(void *, int) = NULL;
static pthread_mutex_t *g_wm_win_data_mutex = NULL;

uint64_t g_mw19_usr1_restore_ret   = 0;
uint64_t g_mw19_libca_3558_ret     = 0;
uint64_t g_mw19_is_emulated_code   = 0;
uint64_t g_mw19_restore_ctx_direct = 0;
uint64_t g_mw19_restore_ctx_emul   = 0;
uint32_t g_mw19_usr1_stack_fix_hits = 0;

extern void mw19_restore_context_check_tramp(void);
extern void mw19_iw8x_revoke_dd_tramp(void);
uint64_t mw19_iw8x_check_droptarget_c(uint64_t ptr);

uint64_t g_ole32_release_thunk = 0;
uint64_t g_ole32_revoke_ok     = 0;
uint64_t g_ole32_revoke_skip   = 0;
static atomic_uint g_ole32_revoke_guard_hits = 0;
static atomic_int  g_ole32_revoke_patched    = 0;

static int g_is_mw19 = -1;
static int g_is_iw8mod = 0;
static int g_is_iw8x = 0;
static int g_mic_capture_enabled = 0;
static int g_mic_forced_off = 0;
static int g_ca_mic_patched = 0;
static wine_unix_call_fn g_orig_ca_get_endpoint_ids = NULL;
static int g_debug_enabled = 0;
static int g_mw167_releasedc_fix = 0;
static atomic_uint g_releasedc_fix_hits = 0;
static _Atomic uint64_t g_cached_user32_releasedc = 0;
static set_gpr_state_fn       g_orig_set_gpr_state    = NULL;
static init_ss_cache_fn       g_init_ss_cache         = NULL;
static translate_or_lookup_fn g_translate_or_lookup   = NULL;
static uint64_t               g_cafw_base             = 0;
void                         *g_orig_x86_resume       = NULL;
void                         *g_ss_cache_hdr          = NULL;
void                         *g_norm_cache_hdr        = NULL;
volatile int                  g_ss_ready              = 0;
static int                    g_ss_enabled            = 0;
static volatile int           g_ca_hooked             = 0;
static volatile int           g_ss_got_hooked         = 0;
static atomic_uint            g_ss_hits               = 0;

extern void my_x86_resume_tramp(void);
extern uint32_t mw19_decode_insn_tramp(void *dec, uint32_t off, void *out);
extern uint32_t mw19_orig_decode_insn_tramp(void *dec, uint32_t off, void *out);
uint32_t mw19_decode_insn_slow_c(void *dec, uint32_t off, void *out);

uint64_t            g_mw19_decode_insn_resume = 0;
_Atomic uint64_t    g_mw19_gfesdk_jit_base    = 0;
uint64_t            g_mw19_gfesdk_jit_size    = 0;
static _Atomic uint64_t g_gfesdk_va_create    = 0;
static atomic_uint  g_gfesdk_jit_hits         = 0;
static atomic_int   g_decode_insn_patched     = 0;
static atomic_int   g_framework_init_done     = 0;
static int          g_gfesdk_enabled          = 1;
static int          g_gfesdk_jit_enabled      = 0;
static int          g_gfesdk_jit_forced       = 0;

/* GPTK 4.0b4 CrossArchitecture.framework verified decode_insn & single-step offsets */
#define CAFW_OFF_DECODE_INSN        0x05af8ULL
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
static int g_tess_patched = 0;
static atomic_uint g_hint_nop_hits = 0;
static atomic_uint g_div_zero_hits = 0;
static atomic_uint g_diag_hits = 0;
static atomic_uint g_shadow_pe_hits = 0;
static atomic_uint g_shadow_prejit_hits = 0;
static int g_wz144_havok_guard = 0;
static atomic_uint g_havok_guard_hits = 0;
static int g_wz144_mempaged_guard = 0;
static atomic_uint g_mempaged_guard_hits = 0;

static int safe_read(uint64_t addr, void *dst, size_t sz);
static uint64_t find_macho_sym(const struct mach_header_64 *mh, intptr_t slide, const char *target);
static int read_pe_export_name_and_size(uint64_t base, char *out_name, size_t out_sz, uint32_t *out_img_sz);
static uint64_t redirect_shadow_pe_to_real(uint64_t fault_rip, uint64_t rdi, uint32_t mach_thread);
static void try_redirect_shadow_pe_prejit(uint64_t pc, int is_hex);
static int shadow_pe_range_contains(uint64_t addr);
static int g_shadow_ff25_enabled = 1;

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
    if (atomic_fetch_add(&g_diag_hits, 1) >= 8) return;
    static const char hx[] = "0123456789abcdef";
    char buf[320];
    int n = 0;
    const char *p1 = "[mw19-ca] exc kind=";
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

static atomic_uint g_fastfail_logged = 0;

static int find_enclosing_pe_info(uint64_t pc, uint64_t *out_base, uint32_t *out_img_sz,
                                  char *out_name, size_t out_name_sz)
{
    if (out_base) *out_base = 0;
    if (out_img_sz) *out_img_sz = 0;
    if (out_name && out_name_sz > 0) out_name[0] = '\0';
    if (pc < 0x10000ULL || pc >= 0x7fffffffffffULL) return 0;

    uint64_t scan = pc & ~0xFFFFULL;
    for (int st = 0; st < 2560 && scan >= 0x10000ULL; st++, scan -= 0x10000ULL) {
        uint8_t mz[2];
        if (!safe_read(scan, mz, 2)) continue;
        if (mz[0] == 'M' && mz[1] == 'Z') {
            uint8_t hdr[0x100];
            uint32_t pe = 0;
            if (safe_read(scan, hdr, sizeof(hdr))) {
                memcpy(&pe, hdr + 0x3c, 4);
                if (pe <= 0x200) {
                    uint8_t sig[0x60];
                    if (safe_read(scan + pe, sig, sizeof(sig)) &&
                        sig[0] == 'P' && sig[1] == 'E' && sig[2] == 0 && sig[3] == 0) {
                        uint32_t isz = 0;
                        memcpy(&isz, sig + 24 + 56, 4);
                        if (isz >= 0x1000 && pc < scan + (uint64_t)isz) {
                            if (out_base) *out_base = scan;
                            if (out_img_sz) *out_img_sz = isz;
                            if (out_name && out_name_sz > 0) {
                                (void)read_pe_export_name_and_size(scan, out_name, out_name_sz, NULL);
                            }
                            return 1;
                        }
                    }
                }
            }
        }
    }
    return 0;
}

static void log_fastfail_diag(uint32_t kind, uint32_t x86_exc, const uint8_t *x86_ctx, uint64_t rip)
{
    if (atomic_fetch_add(&g_fastfail_logged, 1) >= 4) return;
    static const char hx[] = "0123456789abcdef";
    uint64_t rax = 0, rcx = 0, rdx = 0, rsp = 0, rbp = 0;
    memcpy(&rax, x86_ctx + 0x18, 8);
    memcpy(&rcx, x86_ctx + 0x28, 8);
    memcpy(&rdx, x86_ctx + 0x30, 8);
    memcpy(&rbp, x86_ctx + 0x48, 8);
    memcpy(&rsp, x86_ctx + 0x50, 8);

    char buf[1024];
    int n = 0;
    const char *s;
    s = "[mw19-ca] fastfail kind="; while (*s) buf[n++] = *s++;
    buf[n++] = hx[kind & 0xF];
    s = " exc=0x"; while (*s) buf[n++] = *s++;
    for (int i = 7; i >= 0; i--) buf[n++] = hx[(x86_exc >> (i * 4)) & 0xF];
    s = " rip=0x"; while (*s) buf[n++] = *s++;
    log_hex64(buf + n, rip); n += 16;
    s = " rcx=0x"; while (*s) buf[n++] = *s++;
    log_hex64(buf + n, rcx); n += 16;
    s = " rax=0x"; while (*s) buf[n++] = *s++;
    log_hex64(buf + n, rax); n += 16;
    s = " rdx=0x"; while (*s) buf[n++] = *s++;
    log_hex64(buf + n, rdx); n += 16;
    s = " rsp=0x"; while (*s) buf[n++] = *s++;
    log_hex64(buf + n, rsp); n += 16;
    s = " rbp=0x"; while (*s) buf[n++] = *s++;
    log_hex64(buf + n, rbp); n += 16;

    /* Find enclosing PE image base (allow gaps across protected pages) */
    uint64_t pe_base = 0;
    uint32_t pe_img_sz = 0;
    char pe_nm[48];
    if (find_enclosing_pe_info(rip, &pe_base, &pe_img_sz, pe_nm, sizeof(pe_nm))) {
        s = " base=0x"; while (*s) buf[n++] = *s++;
        log_hex64(buf + n, pe_base); n += 16;
        s = " rva=0x"; while (*s) buf[n++] = *s++;
        log_hex64(buf + n, rip - pe_base); n += 16;
        if (pe_nm[0]) {
            s = " mod="; while (*s) buf[n++] = *s++;
            for (int k = 0; k < 31 && pe_nm[k] >= 0x20 && pe_nm[k] < 0x7f; k++) buf[n++] = pe_nm[k];
        }
    }
    buf[n++] = '\n';
    (void)write(STDERR_FILENO, buf, (size_t)n);

    /* Line 2: surrounding code bytes [rip-16..rip+16] */
    uint8_t surrounding[32];
    if (rip >= 16 && safe_read(rip - 16, surrounding, sizeof(surrounding))) {
        n = 0;
        s = "[mw19-ca] fastfail code="; while (*s) buf[n++] = *s++;
        for (int i = 0; i < 32; i++) {
            buf[n++] = hx[surrounding[i] >> 4];
            buf[n++] = hx[surrounding[i] & 0xF];
        }
        buf[n++] = '\n';
        (void)write(STDERR_FILENO, buf, (size_t)n);

        /* Decode MSVC __report_gsfailure `lea rcx, [rip+disp32]` (48 8D 0D) at rip+2 */
        if (surrounding[16] == 0xCD && surrounding[17] == 0x29 &&
            surrounding[18] == 0x48 && surrounding[19] == 0x8D && surrounding[20] == 0x0D) {
            int32_t disp = 0;
            memcpy(&disp, surrounding + 21, 4);
            uint64_t ep_va = (rip + 9ULL) + (int64_t)disp;
            uint64_t ep[2] = {0, 0};
            if (safe_read(ep_va, ep, sizeof(ep))) {
                uint32_t ecode = 0;
                uint64_t eaddr = 0, crip = 0, crsp = 0, crbp = 0, crcx = 0;
                if (ep[0] >= 0x10000ULL) {
                    (void)safe_read(ep[0], &ecode, 4);
                    (void)safe_read(ep[0] + 0x10ULL, &eaddr, 8);
                }
                if (ep[1] >= 0x10000ULL) {
                    (void)safe_read(ep[1] + 0x80ULL, &crcx, 8);
                    (void)safe_read(ep[1] + 0x98ULL, &crsp, 8);
                    (void)safe_read(ep[1] + 0xa0ULL, &crbp, 8);
                    (void)safe_read(ep[1] + 0xf8ULL, &crip, 8);
                }
                n = 0;
                s = "[mw19-ca] fastfail gs_ep=0x"; while (*s) buf[n++] = *s++;
                log_hex64(buf + n, ep_va); n += 16;
                s = " ecode=0x"; while (*s) buf[n++] = *s++;
                for (int i = 7; i >= 0; i--) buf[n++] = hx[(ecode >> (i * 4)) & 0xF];
                s = " eaddr=0x"; while (*s) buf[n++] = *s++;
                log_hex64(buf + n, eaddr); n += 16;
                s = " crip=0x"; while (*s) buf[n++] = *s++;
                log_hex64(buf + n, crip); n += 16;
                s = " crsp=0x"; while (*s) buf[n++] = *s++;
                log_hex64(buf + n, crsp); n += 16;
                s = " crbp=0x"; while (*s) buf[n++] = *s++;
                log_hex64(buf + n, crbp); n += 16;
                s = " crcx=0x"; while (*s) buf[n++] = *s++;
                log_hex64(buf + n, crcx); n += 16;
                if (pe_base && crip >= pe_base && crip < pe_base + (uint64_t)pe_img_sz) {
                    s = " crva=0x"; while (*s) buf[n++] = *s++;
                    log_hex64(buf + n, crip - pe_base); n += 16;
                }
                buf[n++] = '\n';
                (void)write(STDERR_FILENO, buf, (size_t)n);

                uint64_t target_pc = crip >= 0x10000ULL ? crip : eaddr;
                uint8_t ccode[64];
                if (target_pc >= 0x10020ULL && safe_read(target_pc - 32ULL, ccode, sizeof(ccode))) {
                    n = 0;
                    s = "[mw19-ca] fastfail gs_code="; while (*s) buf[n++] = *s++;
                    for (int i = 0; i < 64; i++) {
                        buf[n++] = hx[ccode[i] >> 4];
                        buf[n++] = hx[ccode[i] & 0xF];
                    }
                    buf[n++] = '\n';
                    (void)write(STDERR_FILENO, buf, (size_t)n);
                }
            }
        }
    }

    /* Stack dump: 32 qwords (256 bytes) from rsp..rsp+0x100 in 4 lines + caller code bytes */
    uint64_t stk[32];
    if (rsp >= 0x10000ULL && safe_read(rsp, stk, sizeof(stk))) {
        for (int row = 0; row < 4; row++) {
            n = 0;
            s = "[mw19-ca] fastfail stk+0x"; while (*s) buf[n++] = *s++;
            uint32_t off = (uint32_t)(row * 64);
            buf[n++] = hx[(off >> 4) & 0xF];
            buf[n++] = hx[off & 0xF];
            buf[n++] = '=';
            for (int i = 0; i < 8; i++) {
                if (i) buf[n++] = ',';
                log_hex64(buf + n, stk[row * 8 + i]); n += 16;
            }
            buf[n++] = '\n';
            (void)write(STDERR_FILENO, buf, (size_t)n);
        }

        /* Passive read-only decode of ntdll!call_seh_handlers DISPATCHER_CONTEXT
         * at stk[5] (rsp+0x5d8), plus the underlying original EXCEPTION_RECORD
         * (dc+0x8a8 == rsp+0xe80) and CONTEXT (dc+0x3b8 == rsp+0x990) that triggered
         * SEH unwind before __GSHandlerCheck masked it with 0xC0000409. */
        uint64_t dc_va = stk[5];
        if (dc_va > rsp && dc_va < rsp + 0x2000ULL && (dc_va & 7ULL) == 0ULL) {
            uint64_t dc[8];
            if (safe_read(dc_va, dc, sizeof(dc)) &&
                dc[6] >= 0x10000ULL && dc[6] < 0x7fffffffffffULL &&
                dc[3] > dc_va && dc[3] < dc_va + 0x40000ULL) {
                n = 0;
                s = "[mw19-ca] fastfail seh_dc=0x"; while (*s) buf[n++] = *s++;
                log_hex64(buf + n, dc_va); n += 16;
                s = " ctrl_pc=0x"; while (*s) buf[n++] = *s++;
                log_hex64(buf + n, dc[0]); n += 16;
                s = " img=0x"; while (*s) buf[n++] = *s++;
                log_hex64(buf + n, dc[1]); n += 16;
                s = " est_frame=0x"; while (*s) buf[n++] = *s++;
                log_hex64(buf + n, dc[3]); n += 16;
                s = " handler=0x"; while (*s) buf[n++] = *s++;
                log_hex64(buf + n, dc[6]); n += 16;
                s = " hdata=0x"; while (*s) buf[n++] = *s++;
                log_hex64(buf + n, dc[7]); n += 16;
                s = " ctx=0x"; while (*s) buf[n++] = *s++;
                log_hex64(buf + n, dc[5]); n += 16;
                if (dc[1] >= 0x10000ULL && dc[0] >= dc[1] && dc[0] - dc[1] < 0x40000000ULL) {
                    s = " ctrl_rva=0x"; while (*s) buf[n++] = *s++;
                    log_hex64(buf + n, dc[0] - dc[1]); n += 16;
                }
                buf[n++] = '\n';
                (void)write(STDERR_FILENO, buf, (size_t)n);

                uint8_t ctrl_cb[48];
                if (dc[0] >= 0x10018ULL && safe_read(dc[0] - 24ULL, ctrl_cb, sizeof(ctrl_cb))) {
                    n = 0;
                    s = "[mw19-ca] fastfail ctrl_code[-24..+24]="; while (*s) buf[n++] = *s++;
                    for (int i = 0; i < 48; i++) {
                        buf[n++] = hx[ctrl_cb[i] >> 4];
                        buf[n++] = hx[ctrl_cb[i] & 0xF];
                    }
                    buf[n++] = '\n';
                    (void)write(STDERR_FILENO, buf, (size_t)n);
                }

                uint64_t orig_rec_va = dc_va + 0x8a8ULL;
                uint64_t orig_ctx_va = dc_va + 0x3b8ULL;
                uint8_t orec[48];
                if (safe_read(orig_rec_va, orec, sizeof(orec))) {
                    uint32_t ocode = 0, oflags = 0, onp = 0;
                    uint64_t oaddr = 0, op0 = 0, op1 = 0;
                    memcpy(&ocode,  orec + 0x00, 4);
                    memcpy(&oflags, orec + 0x04, 4);
                    memcpy(&oaddr,  orec + 0x10, 8);
                    memcpy(&onp,    orec + 0x18, 4);
                    memcpy(&op0,    orec + 0x20, 8);
                    memcpy(&op1,    orec + 0x28, 8);
                    if (((ocode & 0xC0000000U) == 0xC0000000U ||
                         (ocode & 0xC0000000U) == 0x80000000U) &&
                        onp <= 15U) {
                        uint64_t orip = 0, orsp = 0, orbp = 0, orax = 0, orbx = 0, orcx = 0;
                        uint64_t ordx = 0, orsi = 0, ordi = 0;
                        uint64_t or8 = 0, or9 = 0, or10 = 0, or11 = 0, or12 = 0, or13 = 0, or14 = 0, or15 = 0;
                        uint64_t odr0 = 0, odr6 = 0, odr7 = 0;
                        uint32_t oeflags = 0;
                        int have_octx = 0;
                        uint8_t octx[0x100];
                        if (safe_read(orig_ctx_va, octx, sizeof(octx))) {
                            uint32_t cflags = 0;
                            uint64_t trsp = 0;
                            memcpy(&cflags, octx + 0x30, 4);
                            memcpy(&trsp,   octx + 0x98, 8);
                            if ((cflags & 0x00100000U) != 0U &&
                                trsp > orig_rec_va && trsp < orig_rec_va + 0x40000ULL) {
                                memcpy(&oeflags, octx + 0x44, 4);
                                memcpy(&odr0,    octx + 0x48, 8);
                                memcpy(&odr6,    octx + 0x68, 8);
                                memcpy(&odr7,    octx + 0x70, 8);
                                memcpy(&orax,    octx + 0x78, 8);
                                memcpy(&orcx,    octx + 0x80, 8);
                                memcpy(&ordx,    octx + 0x88, 8);
                                memcpy(&orbx,    octx + 0x90, 8);
                                memcpy(&orsp,    octx + 0x98, 8);
                                memcpy(&orbp,    octx + 0xa0, 8);
                                memcpy(&orsi,    octx + 0xa8, 8);
                                memcpy(&ordi,    octx + 0xb0, 8);
                                memcpy(&or8,     octx + 0xb8, 8);
                                memcpy(&or9,     octx + 0xc0, 8);
                                memcpy(&or10,    octx + 0xc8, 8);
                                memcpy(&or11,    octx + 0xd0, 8);
                                memcpy(&or12,    octx + 0xd8, 8);
                                memcpy(&or13,    octx + 0xe0, 8);
                                memcpy(&or14,    octx + 0xe8, 8);
                                memcpy(&or15,    octx + 0xf0, 8);
                                memcpy(&orip,    octx + 0xf8, 8);
                                have_octx = 1;
                            }
                        }
                        n = 0;
                        s = "[mw19-ca] fastfail orig_exc code=0x"; while (*s) buf[n++] = *s++;
                        for (int i = 7; i >= 0; i--) buf[n++] = hx[(ocode >> (i * 4)) & 0xF];
                        s = " flags=0x"; while (*s) buf[n++] = *s++;
                        for (int i = 7; i >= 0; i--) buf[n++] = hx[(oflags >> (i * 4)) & 0xF];
                        s = " addr=0x"; while (*s) buf[n++] = *s++;
                        log_hex64(buf + n, oaddr); n += 16;
                        s = " p0=0x"; while (*s) buf[n++] = *s++;
                        log_hex64(buf + n, op0); n += 16;
                        s = " p1=0x"; while (*s) buf[n++] = *s++;
                        log_hex64(buf + n, op1); n += 16;
                        if (have_octx) {
                            s = " rip=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, orip); n += 16;
                            s = " rsp=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, orsp); n += 16;
                            s = " rbp=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, orbp); n += 16;
                            s = " rax=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, orax); n += 16;
                            s = " rbx=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, orbx); n += 16;
                            s = " rcx=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, orcx); n += 16;
                        }
                        uint64_t orig_pc = (have_octx && orip >= 0x10000ULL) ? orip : oaddr;
                        uint64_t ope_base = 0;
                        uint32_t ope_sz = 0;
                        char ope_nm[48];
                        ope_nm[0] = '\0';
                        if (pe_base && orig_pc >= pe_base && orig_pc < pe_base + (uint64_t)pe_img_sz) {
                            ope_base = pe_base;
                            ope_sz = pe_img_sz;
                            memcpy(ope_nm, pe_nm, sizeof(ope_nm));
                        } else if (dc[1] >= 0x10000ULL && orig_pc >= dc[1] && orig_pc - dc[1] < 0x40000000ULL) {
                            ope_base = dc[1];
                        } else {
                            (void)find_enclosing_pe_info(orig_pc, &ope_base, &ope_sz, ope_nm, sizeof(ope_nm));
                        }
                        if (ope_base) {
                            s = " base=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, ope_base); n += 16;
                            s = " rva=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, orig_pc - ope_base); n += 16;
                            if (ope_nm[0]) {
                                s = " mod="; while (*s) buf[n++] = *s++;
                                for (int k = 0; k < 31 && ope_nm[k] >= 0x20 && ope_nm[k] < 0x7f; k++) {
                                    buf[n++] = ope_nm[k];
                                }
                            }
                        }
                        buf[n++] = '\n';
                        (void)write(STDERR_FILENO, buf, (size_t)n);

                        if (have_octx) {
                            n = 0;
                            s = "[mw19-ca] fastfail orig_regs1 rdx=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, ordx); n += 16;
                            s = " rsi=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, orsi); n += 16;
                            s = " rdi=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, ordi); n += 16;
                            s = " r8=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, or8); n += 16;
                            s = " r9=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, or9); n += 16;
                            s = " r10=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, or10); n += 16;
                            s = " r11=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, or11); n += 16;
                            s = " eflags=0x"; while (*s) buf[n++] = *s++;
                            for (int i = 7; i >= 0; i--) buf[n++] = hx[(oeflags >> (i * 4)) & 0xF];
                            buf[n++] = '\n';
                            (void)write(STDERR_FILENO, buf, (size_t)n);

                            n = 0;
                            s = "[mw19-ca] fastfail orig_regs2 r12=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, or12); n += 16;
                            s = " r13=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, or13); n += 16;
                            s = " r14=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, or14); n += 16;
                            s = " r15=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, or15); n += 16;
                            s = " dr0=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, odr0); n += 16;
                            s = " dr6=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, odr6); n += 16;
                            s = " dr7=0x"; while (*s) buf[n++] = *s++;
                            log_hex64(buf + n, odr7); n += 16;
                            buf[n++] = '\n';
                            (void)write(STDERR_FILENO, buf, (size_t)n);
                        }

                        uint8_t ocode_buf[64];
                        if (orig_pc >= 0x10020ULL && safe_read(orig_pc - 32ULL, ocode_buf, sizeof(ocode_buf))) {
                            n = 0;
                            s = "[mw19-ca] fastfail orig_code[-32..+32]="; while (*s) buf[n++] = *s++;
                            for (int i = 0; i < 64; i++) {
                                buf[n++] = hx[ocode_buf[i] >> 4];
                                buf[n++] = hx[ocode_buf[i] & 0xF];
                            }
                            buf[n++] = '\n';
                            (void)write(STDERR_FILENO, buf, (size_t)n);
                        } else if (orig_pc >= 0x10000ULL && safe_read(orig_pc, ocode_buf, 32)) {
                            n = 0;
                            s = "[mw19-ca] fastfail orig_code[0..+32]="; while (*s) buf[n++] = *s++;
                            for (int i = 0; i < 32; i++) {
                                buf[n++] = hx[ocode_buf[i] >> 4];
                                buf[n++] = hx[ocode_buf[i] & 0xF];
                            }
                            buf[n++] = '\n';
                            (void)write(STDERR_FILENO, buf, (size_t)n);
                        }

                        if (have_octx && orsp >= 0x10000ULL && orsp < 0x7fffffffffffULL - 0xc0ULL) {
                            uint64_t ostk[24];
                            if (safe_read(orsp, ostk, sizeof(ostk))) {
                                for (int row = 0; row < 3; row++) {
                                    n = 0;
                                    s = "[mw19-ca] fastfail orig_stk+0x"; while (*s) buf[n++] = *s++;
                                    uint32_t off = (uint32_t)(row * 64);
                                    buf[n++] = hx[(off >> 4) & 0xF];
                                    buf[n++] = hx[off & 0xF];
                                    buf[n++] = '=';
                                    for (int i = 0; i < 8; i++) {
                                        if (i) buf[n++] = ',';
                                        log_hex64(buf + n, ostk[row * 8 + i]); n += 16;
                                    }
                                    buf[n++] = '\n';
                                    (void)write(STDERR_FILENO, buf, (size_t)n);
                                }
                                int ofound = 0;
                                for (int i = 0; i < 24 && ofound < 2; i++) {
                                    uint64_t v = ostk[i];
                                    if (pe_base && v >= pe_base + 0x1000ULL && v < pe_base + (uint64_t)pe_img_sz) {
                                        uint8_t ocb[48];
                                        if (v >= 32 && safe_read(v - 32ULL, ocb, sizeof(ocb))) {
                                            n = 0;
                                            s = "[mw19-ca] fastfail orig_frame["; while (*s) buf[n++] = *s++;
                                            buf[n++] = hx[(i >> 4) & 0xF];
                                            buf[n++] = hx[i & 0xF];
                                            s = "] rva=0x"; while (*s) buf[n++] = *s++;
                                            log_hex64(buf + n, v - pe_base); n += 16;
                                            s = " code="; while (*s) buf[n++] = *s++;
                                            for (int j = 0; j < 48; j++) {
                                                buf[n++] = hx[ocb[j] >> 4];
                                                buf[n++] = hx[ocb[j] & 0xF];
                                            }
                                            buf[n++] = '\n';
                                            (void)write(STDERR_FILENO, buf, (size_t)n);
                                            ofound++;
                                        }
                                    }
                                }
                            }
                        }

                        if (have_octx && orbp >= 0x10020ULL && orbp < 0x7fffffffffffULL - 0x40ULL) {
                            uint64_t rbp_q[8];
                            if (safe_read(orbp - 0x20ULL, rbp_q, sizeof(rbp_q))) {
                                n = 0;
                                s = "[mw19-ca] fastfail orig_rbp-0x20="; while (*s) buf[n++] = *s++;
                                for (int i = 0; i < 8; i++) {
                                    if (i) buf[n++] = ',';
                                    log_hex64(buf + n, rbp_q[i]); n += 16;
                                }
                                buf[n++] = '\n';
                                (void)write(STDERR_FILENO, buf, (size_t)n);
                            }
                        }
                    }
                }
            }
        }

        /* Dump up to 4 candidate return addresses inside the PE's .text */
        int found = 0;
        for (int i = 6; i < 32 && found < 4; i++) {
            uint64_t v = stk[i];
            if (pe_base && v >= pe_base + 0x1000ULL && v < pe_base + (uint64_t)pe_img_sz) {
                uint8_t cb[48];
                if (v >= 32 && safe_read(v - 32ULL, cb, sizeof(cb))) {
                    n = 0;
                    s = "[mw19-ca] fastfail frame["; while (*s) buf[n++] = *s++;
                    buf[n++] = hx[(i >> 4) & 0xF];
                    buf[n++] = hx[i & 0xF];
                    s = "] rva=0x"; while (*s) buf[n++] = *s++;
                    log_hex64(buf + n, v - pe_base); n += 16;
                    s = " code="; while (*s) buf[n++] = *s++;
                    for (int j = 0; j < 48; j++) {
                        buf[n++] = hx[cb[j] >> 4];
                        buf[n++] = hx[cb[j] & 0xF];
                    }
                    buf[n++] = '\n';
                    (void)write(STDERR_FILENO, buf, (size_t)n);
                    found++;
                }
            }
        }
    }
}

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
    const char *p = csv;
    while (*p) {
        while (*p == ' ' || *p == '\t' || *p == ',' || *p == ':' || *p == ';') p++;
        if (!*p) break;
        const char *start = p;
        while (*p && *p != ',' && *p != ':' && *p != ';') p++;
        const char *end = p;
        while (end > start && (end[-1] == ' ' || end[-1] == '\t')) end--;
        size_t len = (size_t)(end - start);
        if (len > 0 && strlen(leaf) == len && strncasecmp(leaf, start, len) == 0) {
            return 1;
        }
    }
    return 0;
}

static int is_mw19_process(void)
{
    if (g_is_mw19 >= 0) return g_is_mw19;
    int *argcp = _NSGetArgc();
    char ***argvp = _NSGetArgv();
    if (!argcp || !argvp || !*argvp) {
        g_is_mw19 = 0;
        return 0;
    }
    int argc = *argcp;
    char **argv = *argvp;
    const char *custom_exe = getenv("SIL_MW19_EXE");
    int matched = 0;
    for (int i = 0; i < argc && i < 16; i++) {
        if (!argv[i]) continue;
        const char *leaf = path_leaf(argv[i]);
        if (strcasestr(leaf, "CrashHandler") ||
            strcasestr(leaf, "bootstrapper") ||
            strcasestr(leaf, "winedevice") ||
            strcasestr(leaf, "wineboot") ||
            strcasestr(leaf, "services.exe") ||
            strcasestr(leaf, "regedit") ||
            strcasestr(leaf, "sc.exe") ||
            strcasestr(leaf, "msedgewebview2") ||
            strcasestr(leaf, "msiexec") ||
            strcasecmp(leaf, "iw8-mod.exe") == 0 ||
            strcasecmp(leaf, "iw8x.exe") == 0) {
            g_is_mw19 = 0;
            return 0;
        }
        if (strcasecmp(leaf, "ModernWarfare.exe") == 0 ||
            strcasecmp(leaf, "game_dx12_ship_replay.exe") == 0 ||
            (custom_exe && leaf_matches_csv(leaf, custom_exe))) {
            matched = 1;
        }
    }
    g_is_mw19 = matched;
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

/* --- winemac.so macdrv_surface_flush AB-BA deadlock guard (MW19_WINEMAC_FIX=1) --- */
static void mw19_macdrv_flush_hide_view(void *hwnd)
{
    if (!hwnd || !g_wm_win_data_mutex || !g_wm_get_win_data ||
        !g_wm_release_win_data || !g_wm_set_view_hidden) {
        return;
    }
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
    uint64_t fn_va = (uint64_t)(uintptr_t)&mw19_macdrv_flush_hide_view;
    memcpy(&patch[4], &fn_va, 8);
    if (patch_bytes(site, (const uint8_t *)patch, sizeof(patch), 1)) {
        g_wm_flush_patched = 1;
        fprintf(stderr, "[mw19-ca] guarded winemac.so macdrv_surface_flush against AB-BA deadlock\n");
        fflush(stderr);
    }
}

/* --- ntdll.so _restore_context SIGUSR1 guest-stack clobber guard (MW19_CA_SIGUSR1_STACK_FIX=1) --- */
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

    g_mw19_usr1_restore_ret   = usr1_ret & 0x0000FFFFFFFFFFFFULL;
    g_mw19_libca_3558_ret     = libca_ret & 0x0000FFFFFFFFFFFFULL;
    g_mw19_is_emulated_code   = is_emul_va;
    g_mw19_restore_ctx_direct = direct_va;
    g_mw19_restore_ctx_emul   = emul_va;

    uint32_t detour[4];
    detour[0] = 0x58000050U; /* ldr x16, .+8 */
    detour[1] = 0xD61F0200U; /* br x16 */
    uint64_t tramp_va = (uint64_t)(uintptr_t)&mw19_restore_context_check_tramp;
    memcpy(&detour[2], &tramp_va, 8);
    if (patch_bytes(site, (const uint8_t *)detour, sizeof(detour), 1)) {
        g_ntdll_rc_patched = 1;
        fprintf(stderr, "[mw19-ca] guarded ntdll.so _restore_context against SIGUSR1 guest-stack clobber\n");
        fflush(stderr);
    }
}

static int is_iw8x_app(void)
{
    const char *app = getenv("SIL_REFLEX_APP");
    if (app && strcasecmp(app, "iw8x") == 0) return 1;
    return 0;
}

static int is_iw8mod_app(void)
{
    const char *app = getenv("SIL_REFLEX_APP");
    if (app && app[0]) {
        if (strcasecmp(app, "iw8mod") == 0) return 1;
        if (strcasecmp(app, "iw8x") == 0) return 0;
        if (strcasecmp(app, "mw19") == 0) return 0;
    }
    const char *abi = getenv("SIL_IW8_CA_ABI");
    if (abi && (strcasecmp(abi, "wz144") == 0 || strcasecmp(abi, "wz138") == 0)) return 1;
    if (abi && strcasecmp(abi, "mw167") == 0) return 0;
    int *argcp = _NSGetArgc();
    char ***argvp = _NSGetArgv();
    if (argcp && argvp && *argvp) {
        int argc = *argcp;
        char **argv = *argvp;
        for (int i = 0; i < argc && i < 16; i++) {
            if (argv[i] && strcasestr(argv[i], "iw8mod")) return 1;
        }
    }
    return 0;
}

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

static uint64_t find_macho_sym(const struct mach_header_64 *mh, intptr_t slide, const char *target);

static void try_guard_coreaudio_capture(const struct mach_header_64 *mh, intptr_t slide)
{
    if (g_ca_mic_patched || g_mic_capture_enabled) return;
    uint64_t tbl = find_macho_sym(mh, slide, "___wine_unix_call_funcs");
    if (!tbl) return;
    uint64_t slot_va = tbl + 4ULL * sizeof(uint64_t); /* unix_get_endpoint_ids */
    uint64_t orig_fn = 0;
    if (!safe_read(slot_va, &orig_fn, sizeof(orig_fn)) || !orig_fn) return;
    uint64_t fn_addr = orig_fn & 0x0000FFFFFFFFFFFFULL;
    if (fn_addr == (uint64_t)(uintptr_t)&my_coreaudio_get_endpoint_ids) {
        g_ca_mic_patched = 1;
        return;
    }
    /* Verify Wine 12 winecoreaudio.so _unix_get_endpoint_ids signature at +0x3c:
       ldr w8, [x0] ; cbz w8, ... ; cmp w8, #1 */
    uint32_t sig[3];
    if (!safe_read(fn_addr + 0x3cULL, sig, sizeof(sig))) return;
    if (sig[0] != 0xb9400008U || (sig[1] & 0xFF00001FU) != 0x34000008U || sig[2] != 0x7100051fU) {
        return;
    }
    g_orig_ca_get_endpoint_ids = (wine_unix_call_fn)(uintptr_t)fn_addr;
    atomic_thread_fence(memory_order_release);
    uint64_t repl = (uint64_t)(uintptr_t)&my_coreaudio_get_endpoint_ids;
    if (patch_bytes(slot_va, (const uint8_t *)&repl, sizeof(repl), 0)) {
        g_ca_mic_patched = 1;
        if (g_mic_forced_off) {
            fprintf(stderr, "[mw19-ca] disabled CoreAudio mic capture (SIL_MIC_CAPTURE=0)\n");
        } else if (g_is_iw8x) {
            fprintf(stderr, "[mw19-ca] disabled unused CoreAudio mic capture for IW8x (Direct scanout; set IW8X_MIC_CAPTURE=1 to enable)\n");
        } else if (g_is_iw8mod) {
            fprintf(stderr, "[mw19-ca] disabled unused CoreAudio mic capture for IW8-Mod (Direct scanout; set IW8MOD_MIC_CAPTURE=1 to enable)\n");
        } else {
            fprintf(stderr, "[mw19-ca] disabled unused CoreAudio mic capture (set MW19_MIC_CAPTURE=1 to enable)\n");
        }
        fflush(stderr);
    }
}

/* Decode x86-64 ModRM + optional SIB + displacement starting at p[i]. */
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

/* Decode x86-64 HINT_NOP (0F 18..1F, 0F 0D) length in bytes; 0 otherwise. */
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

/* Decode x86-64 DIV / IDIV (F6 /6|/7, F7 /6|/7) length in bytes; 0 otherwise. */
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


typedef int  (*framework_init_fn)(uint32_t mach_thread, void *params);
typedef void (*perm_mprotect_fn)(uint64_t addr, uint64_t len, int prot);
typedef void (*perm_add_fn)(uint64_t addr, uint64_t size, uint32_t win_prot);
typedef struct {
    uint32_t valid;
    uint32_t prot;
    uint64_t start;
    uint64_t end;
} PermResult;

extern void my_perm_query_neon_save(void);
extern void my_perm_mprotect_neon_save(void);
extern void call_orig_perm_query(void *fn, uint64_t addr, uint32_t check_host, PermResult *out);
extern void my_host_boundary_enter(void);
extern void my_host_boundary_enter_live(void);
extern void my_rtl_unwind_ex_tramp(void);

uint64_t g_rtl_unwind_tramp = 0;
uint32_t g_unwind_ctx_idx = 0;
uint8_t  g_unwind_ctx_ring[64 * 0x500] __attribute__((aligned(64)));

void *g_orig_boundary = NULL;
void *g_orig_boundary_live = NULL;
void *g_sp_pad_page = NULL;
int   g_sp_align_enabled = 1;

static framework_init_fn g_orig_framework_init = NULL;
static void *g_orig_perm_query = NULL;
static perm_mprotect_fn g_orig_perm_mprotect = NULL;
static perm_add_fn g_perm_tracker_add = NULL;
static volatile int g_fi_hooked = 0;
static int g_is_verified_abi = 0;
static int g_fs_promote_enabled = 1;


/* Allocate 4KB page with 16 x86-64 stubs spaced 16 bytes apart:
 *   stub[0]:     c3                   (retq)
 *   stub[1..15]: 48 8d 64 24 <r> c3   (lea rsp, [rsp + r]; retq) -- zero RFLAGS clobber! */
static void init_sp_pad_page(void)
{
    if (g_sp_pad_page) return;
    void *pg = mmap(NULL, 0x4000, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (pg == MAP_FAILED) return;
    uint8_t *b = (uint8_t *)pg;
    memset(b, 0xCC, 0x4000);
    b[0] = 0xC3; /* r=0: retq */
    for (int r = 1; r < 16; r++) {
        uint8_t *s = b + r * 16;
        s[0] = 0x48; s[1] = 0x8D; s[2] = 0x64; s[3] = 0x24; s[4] = (uint8_t)r; /* lea rsp, [rsp + r] */
        s[5] = 0xC3; /* retq */
    }
    if (mprotect(pg, 0x4000, PROT_READ | PROT_EXEC) != 0) {
        munmap(pg, 0x4000);
        return;
    }
    sys_icache_invalidate(pg, 0x4000);
    g_sp_pad_page = pg;
}

/* General per-16KB-page sustained false-sharing promotion */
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

void my_perm_query_c(uint64_t addr, PermResult *out)
{
    /* Serve our own x86-64 SP-alignment fixup stub page directly as R|X */
    if (g_sp_pad_page) {
        uint64_t sb = (uint64_t)(uintptr_t)g_sp_pad_page;
        if (addr >= sb && addr < sb + 0x1000ULL) {
            out->valid = 1;
            out->prot = 5; /* PROT_READ | PROT_EXEC */
            out->start = sb;
            out->end = sb + 0x1000ULL;
            return;
        }
    }
    call_orig_perm_query(g_orig_perm_query, addr, 1, out);
    /* Pre-JIT shadow ARM64X PE redirect: catches Arxan shadow copies (including
     * partial copies like kernel32.dll headers+.text+.hexpthk without .rdata)
     * BEFORE CrossArch compiles .text `FF 25` IAT-jump stubs that would jump
     * through an unresolved/unmapped shadow IAT to RIP=0x0. */
    if (g_shadow_ff25_enabled && addr >= 0x10000ULL && addr < 0x600000000000ULL &&
        out->valid && (out->prot & 4U)) {
        uint8_t probe[12];
        if (safe_read(addr, probe, sizeof(probe))) {
            int is_ff25 = (probe[0] == 0xFF && probe[1] == 0x25);
            int is_hex  = ((probe[0] == 0x48 || probe[0] == 0x47) &&
                           probe[1] == 0x8B && probe[2] == 0xC4 && probe[9] == 0xE9);
            if (is_ff25 || is_hex) {
                try_redirect_shadow_pe_prejit(addr, is_hex);
            }
        }
    }
    if (!g_fs_promote_enabled) return;
    FsSlot *sl = fs_find(addr & ~0x3FFFULL);
    if (!sl) return;
    if (!out->valid || !(out->prot & 4U)) {
        /* Page unmapped or no longer executable -> demote safely */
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
    {
        if (addr + 128ULL <= mn || addr >= mx + 64ULL) {
            uint32_t was = atomic_exchange_explicit(&sl->promoted, 1, memory_order_acq_rel);
            if (!was) {
                char buf[220];
                int l = snprintf(buf, sizeof(buf),
                    "[mw19-ca] promoted false-sharing 16KB page 0x%llx (pc=0x%llx, data=[0x%llx..0x%llx], hits=%u)\n",
                    (unsigned long long)(addr & ~0x3FFFULL), (unsigned long long)addr,
                    (unsigned long long)mn, (unsigned long long)mx, hits);
                if (l > 0 && (size_t)l < sizeof(buf)) (void)write(STDERR_FILENO, buf, (size_t)l);
            }
            if (out->prot & 2U) out->prot &= ~2U;
        } else {
            atomic_store_explicit(&sl->promoted, 0, memory_order_release);
        }
    }
}

void my_perm_mprotect_c(uint64_t addr, uint64_t len, int prot)
{
    /* Never omit updates spanning a second host page. */
    if (g_fs_promote_enabled && len && len <= 0x4000ULL - (addr & 0x3fffULL) &&
        (prot == 5 || prot == 1)) {
        FsSlot *sl = fs_find(addr & ~0x3FFFULL);
        if (sl && atomic_load_explicit(&sl->promoted, memory_order_acquire)) {
            return;
        }
    }
    g_orig_perm_mprotect(addr, len, prot);
}


/* --- Wine 12 ARM64EC NtGetContextThread / NtSetContextThread NULL-context guard ---
 * On Windows x64 and x86_64 Wine, NtGetContextThread(h, NULL) / NtSetContextThread(h, NULL)
 * return STATUS_ACCESS_VIOLATION (0xC0000005) cleanly. Wine 12 ARM64EC's user-mode
 * wrappers dereference context->ContextFlags without checking for NULL/low pointers,
 * causing an unhandled 0xC0000005 crash when IW8/Arxan calls GetThreadContext(h, NULL).
 * Dynamically locates ntdll.dll's ARM64EC $hp_target entries via PE export table + CHPE
 * redirection metadata (zero hardcoded RVAs, zero disk writes) and installs a minimal
 * low-pointer guard returning STATUS_ACCESS_VIOLATION before the prologue executes. */
static int g_ntctx_guard_enabled = 1;
static int g_unwind_fix_enabled = 1;
static int g_ntctx_patched = 0;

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

/* Follow an ARM64X export RVA via IMAGE_ARM64EC_METADATA RedirectionMetadata
 * (falling back to .hexpthk / ARM64 fast-forwarder) to #Func$hp_target. */
static uint64_t resolve_arm64ec_target(uint64_t base, uint32_t exp_rva,
                                       uint32_t redir_rva, uint32_t redir_cnt)
{
    if (redir_rva && redir_cnt > 0 && redir_cnt <= 16384) {
        /* RedirectionMetadata is sorted by Source RVA: binary search */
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
    /* Fallback 1: .hexpthk x86 stub: `48 8b c4 ... e9 rel32` */
    if ((b[0] == 0x48 || b[0] == 0x47) && b[1] == 0x8B && b[2] == 0xC4 && b[9] == 0xE9) {
        int32_t rel = 0;
        memcpy(&rel, b + 10, 4);
        va = va + 14ULL + (int64_t)rel;
        if (!safe_read(va, b, sizeof(b))) return 0;
    }
    /* Fallback 2: ARM64 fast-forwarder `b <imm26>` */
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

/* Check that an ARM64 instruction is safe to relocate (not PC-relative branch/adr/ldr-lit). */
static int is_arm64_relocatable(uint32_t insn)
{
    uint32_t op = insn >> 24;
    if ((op & 0x1F) == 0x10) return 0; /* ADR / ADRP */
    if ((op & 0x3B) == 0x18) return 0; /* LDR literal */
    if ((op & 0x7C) == 0x14) return 0; /* B / BL */
    if ((op & 0x7E) == 0x34) return 0; /* CBZ / CBNZ / TBZ / TBNZ */
    if (op == 0x54) return 0;          /* B.cond */
    return 1;
}

static int prepare_null_ctx_tramp(uint64_t target_va, uint8_t *tramp_slot, uint64_t tramp_va, uint32_t detour_out[4])
{
    uint32_t orig[4];
    if (!safe_read(target_va, orig, sizeof(orig))) return 0;
    for (int i = 0; i < 4; i++) {
        if (!is_arm64_relocatable(orig[i])) return 0;
    }
    /* Trampoline layout (13 uint32s = 52 bytes):
     *   [0] cmp  x1, #0x10, lsl #12  (0xF140403F -> compare x1 vs 0x10000)
     *   [1] b.hs +16                 (0x54000082 -> jump to [5] if x1 >= 0x10000)
     *   [2] mov  w0, #0x0005         (0x528000A0)
     *   [3] movk w0, #0xC000, lsl#16 (0x72B80000 -> w0 = 0xC0000005 = STATUS_ACCESS_VIOLATION)
     *   [4] ret                      (0xD65F03C0)
     *   [5..8] orig[0..3]
     *   [9]  ldr x16, .+8            (0x58000050 -> loads [11..12])
     *   [10] br  x16                 (0xD61F0200)
     *   [11..12] target_va + 16      (uint64_t) */
    uint32_t code[13];
    code[0]  = 0xF140403FU; /* cmp x1, #0x10000 */
    code[1]  = 0x54000082U; /* b.hs +16 (to code[5]) */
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

    /* Detour at target_va (16 bytes): ldr x16, .+8; br x16; .quad tramp_va */
    detour_out[0] = 0x58000050U; /* ldr x16, .+8 */
    detour_out[1] = 0xD61F0200U; /* br x16 */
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

    /* Read IMAGE_ARM64EC_METADATA RedirectionMetadata via LoadConfig */
    uint32_t redir_rva = 0, redir_cnt = 0;
    uint32_t lc_rva = 0, lc_sz = 0;
    memcpy(&lc_rva, hdr + pe + 24 + 112 + 10 * 8, 4);
    memcpy(&lc_sz,  hdr + pe + 24 + 112 + 10 * 8 + 4, 4);
    if (lc_rva && lc_sz >= 0xd0) {
        uint64_t chpe_va = 0;
        if (safe_read(base + lc_rva + 0xc8, &chpe_va, 8) && chpe_va >= base) {
            uint32_t chpe[16];
            if (safe_read(chpe_va, chpe, sizeof(chpe))) {
                redir_rva = chpe[4];  /* +0x10 RedirectionMetadata */
                redir_cnt = chpe[13]; /* +0x34 RedirectionMetadataCount */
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
            ue_tramp[4] = 0x58000050U; /* ldr x16, .+8 */
            ue_tramp[5] = 0xD61F0200U; /* br x16 */
            uint64_t ret_ue = tgt_ue + 16ULL;
            memcpy(&ue_tramp[6], &ret_ue, 8);
            memcpy((uint8_t *)tpg + 256, ue_tramp, sizeof(ue_tramp));
            g_rtl_unwind_tramp = (uint64_t)(uintptr_t)((uint8_t *)tpg + 256);
            uint64_t wrap_va = (uint64_t)(uintptr_t)&my_rtl_unwind_ex_tramp;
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

    /* Make trampoline RX + flush icache BEFORE patching target entry points */
    if (mprotect(tpg, 0x4000, PROT_READ | PROT_EXEC) != 0) {
        munmap(tpg, 0x4000);
        return;
    }
    sys_icache_invalidate(tpg, 0x4000);

    int cnt = 0;
    if (ok_get && patch_bytes(tgt_get, (const uint8_t *)det_get, sizeof(det_get), 1)) cnt++;
    if (ok_set && patch_bytes(tgt_set, (const uint8_t *)det_set, sizeof(det_set), 1)) cnt++;
    int installed_ue = 0;
    if (ok_ue && patch_bytes(tgt_ue,  (const uint8_t *)det_ue,  sizeof(det_ue),  1)) {
        installed_ue = 1;
        fprintf(stderr, "[mw19-ca] guarded ntdll RtlUnwindEx against stack-aliased ContextRecord (+0x%llx)\n",
                (unsigned long long)(tgt_ue - base));
        fflush(stderr);
    }
    if (cnt > 0 || installed_ue) {
        fprintf(stderr, "[mw19-ca] guarded ntdll Nt{Get,Set}ContextThread against NULL context (%d patched, get=+0x%llx set=+0x%llx)\n",
                cnt, (unsigned long long)(tgt_get ? tgt_get - base : 0), (unsigned long long)(tgt_set ? tgt_set - base : 0));
        fflush(stderr);
        g_ntctx_patched = 1;
    } else {
        munmap(tpg, 0x4000);
    }
}


/* --- Genuine x86-64 RFLAGS.TF single-step support for CrossArchitecture.framework (GPTK 4.0b4) ---
 * Apple's CrossArchitecture.framework compiles the full Rosetta 2 single-step JIT
 * backend (BRK #9 / BRK #13), but stubs _runtime_toggle_single_step to `ret`,
 * omits TranslationKind::SingleStep (2) in JIT compilation, and aborts in
 * convert_to_x86_context on BRK #9 / #13. Enabling those exact hooks delivers
 * real x86-64 EXCEPTION_SINGLE_STEP (0x80000004) traps to Windows SEH/VEH. */
static void sync_ca_single_step_mode(void *ca_ctx, uint64_t *ss_regs, uint8_t want_ss)
{
    if (!g_ss_ready || !ca_ctx || !g_cafw_base) return;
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
    if (g_ss_ready && exc_info && ca_ctx) {
        uint32_t kind = *(const uint32_t *)exc_info;
        if (kind == 6) {
            uint64_t *ss = NULL;
            uint64_t arm_pc = get_exc_arm_pc(exc_info, &ss);
            uint32_t insn = 0;
            if (arm_pc && ss && safe_read(arm_pc, &insn, 4) &&
                (insn == ARM64_INSN_BRK_SS || insn == ARM64_INSN_BRK_SS_REP)) {
                uint8_t exc_copy[0x30];
                memcpy(exc_copy, exc_info, sizeof(exc_copy));
                /* Ask for the register snapshot first. The host BREAKPOINT
                 * represents a completed JIT step, not an x86 INT3. */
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
                    static const char msg[] = "[mw19-ca] delivered x86-64 RFLAGS.TF EXCEPTION_SINGLE_STEP\n";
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
    if (g_ss_ready && ca_ctx && x86_ctx && exc_info) {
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
    if (g_ss_ready && ca_ctx && gpr_state) {
        uint64_t eflags = 0;
        memcpy(&eflags, (const uint8_t *)gpr_state + 0x80, 8);
        uint8_t want_ss = (eflags & 0x100ULL) ? 1 : 0;
        sync_ca_single_step_mode(ca_ctx, NULL, want_ss);
        if (want_ss) {
            *(uint64_t *)((uint8_t *)ca_ctx + 0x180) = 0;
        }
    }
}

/* Zero-guest-write JIT rewriting for GfeSDK!NVGSDK_Create -> -1022 inside
 * CrossArchitecture.framework decode_insn (+0x05af8). Avoids any writes or
 * mach_vm_protect calls on GfeSDK.dll guest memory (same proven pattern as
 * bo6-crossarch-nop.c SIL_BINK_JIT). */
uint32_t mw19_decode_insn_slow_c(void *dec, uint32_t off, void *out)
{
    uint8_t *d = (uint8_t *)dec;
    uint64_t base = *(uint64_t *)(d + 0x08);
    uint64_t end  = *(uint64_t *)(d + 0x10);
    uint64_t pc   = base + (uint64_t)off;
    if (end <= pc) {
        return mw19_orig_decode_insn_tramp(dec, off, out);
    }

    uint64_t va = atomic_load_explicit(&g_gfesdk_va_create, memory_order_acquire);
    if (va != 0ULL && (pc == va || pc == va + 5ULL)) {
        uint8_t fake[32];
        memset(fake, 0x90, sizeof(fake));
        int is_entry = 0;
        if (pc == va) {
            /* mov eax, -1022 (0xfffffc02) */
            static const uint8_t mov_err[5] = { 0xB8, 0x02, 0xFC, 0xFF, 0xFF };
            memcpy(fake, mov_err, sizeof(mov_err));
            is_entry = 1;
        } else {
            /* ret */
            fake[0] = 0xC3;
        }
        *(uint64_t *)(d + 0x08) = (uint64_t)(uintptr_t)fake - (uint64_t)off;
        *(uint64_t *)(d + 0x10) = (uint64_t)(uintptr_t)fake + sizeof(fake);
        uint32_t ret = mw19_orig_decode_insn_tramp(dec, off, out);
        *(uint64_t *)(d + 0x08) = base;
        *(uint64_t *)(d + 0x10) = end;
        if (is_entry && atomic_fetch_add(&g_gfesdk_jit_hits, 1) < 4) {
            char lbuf[128];
            int ln = 0;
            const char *p1 = "[mw19-ca] JIT-rewrote GfeSDK!NVGSDK_Create -> -1022 at 0x";
            while (*p1) lbuf[ln++] = *p1++;
            log_hex64(lbuf + ln, pc); ln += 16;
            const char *p2 = " (zero guest writes)\n";
            while (*p2) lbuf[ln++] = *p2++;
            (void)write(STDERR_FILENO, lbuf, (size_t)ln);
        }
        return ret;
    }
    return mw19_orig_decode_insn_tramp(dec, off, out);
}

static int my_framework_init(uint32_t mach_thread, void *params)
{
    /* Tier A (ABI-independent): Wine ARM64EC ntdll.dll is already mapped
       before CrossArchitecture framework_init executes. */
    try_patch_ntdll_null_ctx();

    if (!g_is_verified_abi || !params) {
        int rc = g_orig_framework_init(mach_thread, params);
        atomic_store_explicit(&g_framework_init_done, 1, memory_order_release);
        return rc;
    }

    /* Tier B (strictly gated on verified SIL_IW8_CA_ABI) */
    void **slots = (void **)params;
    if (g_orig_perm_query && g_orig_perm_mprotect) {
        slots[4] = (void *)&my_perm_query_neon_save;
        slots[5] = (void *)&my_perm_mprotect_neon_save;
    }
    if (g_sp_align_enabled && slots[4] == (void *)&my_perm_query_neon_save) {
        init_sp_pad_page();
        if (g_sp_pad_page && slots[0] && slots[8]) {
            g_orig_boundary = slots[0];
            g_orig_boundary_live = slots[8];
            slots[0] = (void *)&my_host_boundary_enter;
            slots[8] = (void *)&my_host_boundary_enter_live;
            if (g_perm_tracker_add) {
                g_perm_tracker_add((uint64_t)(uintptr_t)g_sp_pad_page, 0x1000ULL, 0x20U);
            }
            fprintf(stderr, "[mw19-ca] enabled universal ARM64EC SP-alignment boundary (pad=%p, fs_promote=%d)\n",
                    g_sp_pad_page, g_fs_promote_enabled);
            fflush(stderr);
        }
    }
    if (g_gfesdk_jit_enabled && g_cafw_base && !atomic_load_explicit(&g_decode_insn_patched, memory_order_relaxed)) {
        uint32_t dec_orig[4] = {0};
        if (safe_read(g_cafw_base + CAFW_OFF_DECODE_INSN, dec_orig, sizeof(dec_orig)) &&
            dec_orig[0] == 0xd503237fU && dec_orig[1] == 0xd10243ffU &&
            dec_orig[2] == 0xa9036ffcU && dec_orig[3] == 0xa90467faU) {
            g_mw19_decode_insn_resume = g_cafw_base + CAFW_OFF_DECODE_INSN + 16ULL;
            atomic_thread_fence(memory_order_release);
            uint32_t detour[4];
            detour[0] = 0x58000050U; /* ldr x16, .+8 */
            detour[1] = 0xD61F0200U; /* br x16 */
            uint64_t hook_va = (uint64_t)(uintptr_t)&mw19_decode_insn_tramp;
            memcpy(&detour[2], &hook_va, 8);
            if (patch_bytes(g_cafw_base + CAFW_OFF_DECODE_INSN,
                            (const uint8_t *)detour, sizeof(detour), 1)) {
                atomic_store_explicit(&g_decode_insn_patched, 1, memory_order_release);
                fprintf(stderr, "[mw19-ca] hooked CrossArch decode_insn for zero-write JIT (GfeSDK)\n");
                fflush(stderr);
            } else {
                g_mw19_decode_insn_resume = 0;
            }
        }
    }
    int ss_patched = 0;
    if (g_ss_enabled && g_cafw_base && g_ss_got_hooked && !g_ss_ready) {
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
            uint32_t dec_new  = 0x0b0602e5U; /* add w5, w23, w6 */
            uint32_t is32_new = 0x52800008U; /* mov w8, #0 (keep 64-bit decoder) */
            uint32_t gen_new[4] = {
                0xa90022c8U, /* stp x8, x8, [x22] */
                0xb9404be8U, /* ldr w8, [sp, #0x48] */
                0x0b0802f7U, /* add w23, w23, w8 */
                0x790022d7U  /* strh w23, [x22, #0x10] */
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
            g_ss_cache_hdr = ss_hdr;
            g_norm_cache_hdr = nm_hdr;
            g_ss_ready = 1;
            fprintf(stderr, "[mw19-ca] enabled genuine x86-64 RFLAGS.TF single-step support\n");
            fflush(stderr);
        }
    } else if (g_ss_enabled) {
        fprintf(stderr, "[mw19-ca] single-step skipped: cafw=%llx got=%d patched=%d\n",
                (unsigned long long)g_cafw_base, (int)g_ss_got_hooked, ss_patched);
        fflush(stderr);
    }
    atomic_store_explicit(&g_framework_init_done, 1, memory_order_release);
    return rc;
}

/* Verified Verdansk 1.44 (wz144) Havok hknpSimdTreeBroadPhase raycast leaf guard.
 * When mp_don4_cg_* transient collision tiles unload while a bot/AI raycast
 * traverses a cached leaf, hknpShape* (r14) or its vtable (rax) can point to
 * unmapped/reused Mem_Paged memory at:
 *   +0x69ea35e: 49 8b 06                 mov  rax, qword ptr [r14]
 *   +0x69ea361: 48 8d 4c 24 50           lea  rcx, [rsp + 0x50]
 *   ...
 *   +0x69ea37a: ff 90 b8 00 00 00        call qword ptr [rax + 0xb8]
 *   +0x69ea380: 48 8b 05 49 4f 37 15     mov  rax, qword ptr [rip + 0x15374f49]
 * Advancing RIP to +0x69ea380 (or popping the return address if the indirect
 * call already jumped to a bogus vtable target) treats the unloaded shape as
 * a clean raycast miss; +0x69ea380 immediately reloads rax and reads the
 * collector state from rsi without depending on call scratch registers. */
static int try_guard_wz144_havok_shape(uint32_t kind, uint8_t *x86_ctx)
{
    static const uint8_t sig_vptr[8] = {
        0x49, 0x8B, 0x06,
        0x48, 0x8D, 0x4C, 0x24, 0x50
    };
    static const uint8_t sig_call[13] = {
        0xFF, 0x90, 0xB8, 0x00, 0x00, 0x00,
        0x48, 0x8B, 0x05, 0x49, 0x4F, 0x37, 0x15
    };

    uint64_t rip = 0, rsp = 0;
    memcpy(&rip, x86_ctx + 0x98, 8);
    memcpy(&rsp, x86_ctx + 0x50, 8);

    if (kind == 1 && rip >= 0x10000ULL && rip < 0x7fffffffffffULL - 0x30ULL) {
        uint8_t b13[13];
        if (safe_read(rip, b13, sizeof(b13))) {
            /* Case A: fault loading vtable pointer from unloaded hknpShape* [r14] */
            if (memcmp(b13, sig_vptr, sizeof(sig_vptr)) == 0) {
                uint8_t tail[13];
                if (safe_read(rip + 0x1cULL, tail, sizeof(tail)) &&
                    memcmp(tail, sig_call, sizeof(sig_call)) == 0) {
                    uint64_t next_rip = rip + 0x22ULL;
                    memcpy(x86_ctx + 0x98, &next_rip, 8);
                    return 1;
                }
            }
            /* Case B: fault dereferencing [rax + 0xb8] through stale vtable pointer */
            if (memcmp(b13, sig_call, sizeof(sig_call)) == 0) {
                uint64_t next_rip = rip + 0x06ULL;
                memcpy(x86_ctx + 0x98, &next_rip, 8);
                return 1;
            }
        }
    }

    /* Case C: indirect call [rax + 0xb8] jumped to an invalid/garbage target;
     * top of stack still holds return address (+0x69ea380). */
    if ((kind == 1 || kind == 2 || kind == 6) &&
        rsp >= 0x10000ULL && rsp < 0x7fffffffffffULL - 8ULL) {
        uint64_t ret_addr = 0;
        if (safe_read(rsp, &ret_addr, sizeof(ret_addr)) &&
            ret_addr >= 0x10006ULL && ret_addr < 0x7fffffffffffULL - 0x10ULL) {
            uint8_t call_bytes[13];
            if (safe_read(ret_addr - 6ULL, call_bytes, sizeof(call_bytes)) &&
                memcmp(call_bytes, sig_call, sizeof(sig_call)) == 0) {
                rsp += 8ULL;
                memcpy(x86_ctx + 0x50, &rsp, 8);
                memcpy(x86_ctx + 0x98, &ret_addr, 8);
                return 1;
            }
        }
    }

    return 0;
}

static uint64_t find_real_wine_export(const char *want_dll, const char *want_fn)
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
        if (obj != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), obj);
        if (sz == 0) break;
        if ((info.protection & VM_PROT_READ) && sz >= 0x1000) {
            uint64_t cur = (addr + 0xFFFFULL) & ~0xFFFFULL;
            uint64_t end = addr + sz;
            if (end - cur > 0x8000000ULL) end = cur + 0x8000000ULL;
            while (cur + 0x1000ULL <= end) {
                uint8_t mz[2];
                uint32_t img_sz = 0;
                char dnm[64];
                if (safe_read(cur, mz, 2) && mz[0] == 'M' && mz[1] == 'Z' &&
                    read_pe_export_name_and_size(cur, dnm, sizeof(dnm), &img_sz)) {
                    if (strcasecmp(dnm, want_dll) == 0) {
                        uint8_t hdr[0x400];
                        if (safe_read(cur, hdr, sizeof(hdr))) {
                            uint32_t pe = 0;
                            memcpy(&pe, hdr + 0x3c, 4);
                            if (pe <= 0x200 && hdr[pe] == 'P' && hdr[pe + 1] == 'E') {
                                uint32_t exp_rva = 0, exp_sz = 0;
                                memcpy(&exp_rva, hdr + pe + 24 + 112, 4);
                                memcpy(&exp_sz,  hdr + pe + 24 + 116, 4);
                                if (exp_rva && exp_sz >= 40 && exp_rva + 40 < img_sz) {
                                    uint32_t ed[10];
                                    if (safe_read(cur + exp_rva, ed, sizeof(ed))) {
                                        uint32_t nnames = ed[6], f_rva = ed[7], n_rva = ed[8], o_rva = ed[9];
                                        if (nnames > 0 && nnames <= 4096) {
                                            for (uint32_t i = 0; i < nnames; i++) {
                                                uint32_t nrva = 0;
                                                if (!safe_read(cur + n_rva + (uint64_t)i * 4ULL, &nrva, 4)) continue;
                                                char fn[64];
                                                memset(fn, 0, sizeof(fn));
                                                if (safe_read(cur + nrva, fn, sizeof(fn) - 1) &&
                                                    strcmp(fn, want_fn) == 0) {
                                                    uint16_t oi = 0;
                                                    uint32_t frva = 0;
                                                    if (safe_read(cur + o_rva + (uint64_t)i * 2ULL, &oi, 2) &&
                                                        safe_read(cur + f_rva + (uint64_t)oi * 4ULL, &frva, 4) &&
                                                        frva != 0 && frva < img_sz &&
                                                        !(frva >= exp_rva && frva < exp_rva + exp_sz)) {
                                                        return cur + (uint64_t)frva;
                                                    }
                                                    break;
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        return 0;
                    }
                    if (img_sz >= 0x10000U) {
                        uint64_t step = ((uint64_t)img_sz + 0xFFFFULL) & ~0xFFFFULL;
                        if (cur > UINT64_MAX - step) break;
                        cur += step;
                        continue;
                    }
                }
                if (cur > UINT64_MAX - 0x10000ULL) break;
                cur += 0x10000ULL;
            }
        }
        if (addr > UINT64_MAX - sz) break;
        addr += sz;
    }
    return 0;
}

/* Verified MW 1.67 (mw167) ReleaseDC NULL-slot guard (disable with MW19_CA_RELEASEDC_FIX=0).
 * In ModernWarfare.exe (Steam 1.67) under Wine 12 ARM64EC, the periodic GDI screenshot
 * cleanup path resolves 10/11 GDI/User32 pointers into +0xb25df28..+0xb25df88 but leaves
 * +0xb25df60 (ReleaseDC(NULL, hdc)) as NULL, then immediately executes an INT3 check:
 *   rip-7: 48 8B 0D <disp32>          mov   rcx, qword ptr [ModernWarfare.exe + 0xb25df60]
 *   rip+0: 0F B6 09                   movzx ecx, byte ptr [rcx]      ; 0xC0000005 NULL read
 *   rip+3: 83 F1 3D                   xor   ecx, 0x3d
 *   rip+6: 3B C1                      cmp   eax, ecx                 ; eax == 0xf1 (0xCC^0x3d)
 * Unwinding that NULL read from .text#2 hits MSVC __GSHandlerCheck -> __fastfail(2) (exit=9)
 * after ~5-6 minutes online. Lazily populating the writable .bss slot +0xb25df60 with live
 * user32.dll!ReleaseDC and updating x86 RCX retries movzx cleanly with zero code-page writes. */
static int try_fix_mw167_releasedc_null(uint8_t *x86_ctx)
{
    static const uint8_t sig_cc[8] = {
        0x0F, 0xB6, 0x09,
        0x83, 0xF1, 0x3D,
        0x3B, 0xC1
    };

    uint64_t rip = 0, rcx = 0;
    memcpy(&rip, x86_ctx + 0x98, 8);
    memcpy(&rcx, x86_ctx + 0x28, 8);
    if (rcx != 0ULL || rip < 0x10007ULL || rip >= 0x7fffffffffffULL - 16ULL) {
        return 0;
    }

    uint8_t win[15];
    if (!safe_read(rip - 7ULL, win, sizeof(win))) return 0;
    if (win[0] != 0x48 || win[1] != 0x8B || win[2] != 0x0D) return 0;
    if (memcmp(win + 7, sig_cc, sizeof(sig_cc)) != 0) return 0;

    int32_t disp = 0;
    memcpy(&disp, win + 3, 4);
    int64_t slot_s = (int64_t)rip + (int64_t)disp;
    if (slot_s < (int64_t)(0x10000ULL + 0x0b25df60ULL) || slot_s >= (int64_t)0x7fffffffffffULL) {
        return 0;
    }
    uint64_t slot_va = (uint64_t)slot_s;
    if ((slot_va & 7ULL) != 0ULL) return 0;

    /* Verify exact mw167 image header at slot_va - 0x0b25df60 in O(1) */
    uint64_t pe_base = slot_va - 0x0b25df60ULL;
    if ((pe_base & 0xFFFFULL) != 0ULL) return 0;
    uint8_t hdr[0x100];
    if (!safe_read(pe_base, hdr, sizeof(hdr)) || hdr[0] != 'M' || hdr[1] != 'Z') return 0;
    uint32_t pe = 0;
    memcpy(&pe, hdr + 0x3c, 4);
    if (pe > 0x400U) return 0;
    uint8_t sig[0x60];
    if (!safe_read(pe_base + pe, sig, sizeof(sig)) ||
        sig[0] != 'P' || sig[1] != 'E' || sig[2] != 0 || sig[3] != 0) {
        return 0;
    }
    uint16_t magic = 0;
    uint32_t img_sz = 0;
    memcpy(&magic, sig + 24, 2);
    memcpy(&img_sz, sig + 24 + 56, 4);
    if (magic != 0x20b || img_sz < 0x20000000U || rip < pe_base + 0x1000ULL ||
        rip >= pe_base + (uint64_t)img_sz) {
        return 0;
    }

    uint64_t cur_val = 0;
    if (!safe_read(slot_va, &cur_val, sizeof(cur_val))) return 0;

    uint64_t fn_va = cur_val;
    if (fn_va == 0ULL) {
        fn_va = atomic_load_explicit(&g_cached_user32_releasedc, memory_order_acquire);
        if (!fn_va) {
            fn_va = find_real_wine_export("user32.dll", "ReleaseDC");
            if (fn_va) {
                uint8_t b0 = 0xCC;
                if (safe_read(fn_va, &b0, 1) && b0 != 0xCC) {
                    atomic_store_explicit(&g_cached_user32_releasedc, fn_va, memory_order_release);
                } else {
                    fn_va = 0ULL;
                }
            }
        }
        if (!fn_va) return 0;

        /* Confirm slot_va sits in writable .bss memory before storing */
        mach_vm_address_t raddr = slot_va;
        mach_vm_size_t rsz = 0;
        vm_region_basic_info_data_64_t rinfo;
        mach_msg_type_number_t rcnt = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t robj = MACH_PORT_NULL;
        kern_return_t rkr = mach_vm_region(mach_task_self(), &raddr, &rsz,
                                           VM_REGION_BASIC_INFO_64,
                                           (vm_region_info_t)&rinfo, &rcnt, &robj);
        if (robj != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), robj);
        if (rkr != KERN_SUCCESS || raddr > slot_va || slot_va + 8ULL > raddr + rsz ||
            (rinfo.protection & (VM_PROT_READ | VM_PROT_WRITE)) != (VM_PROT_READ | VM_PROT_WRITE)) {
            return 0;
        }
        uint64_t expected = 0ULL;
        _Atomic uint64_t *slot_ptr = (_Atomic uint64_t *)(uintptr_t)slot_va;
        if (!atomic_compare_exchange_strong_explicit(slot_ptr, &expected, fn_va,
                                                     memory_order_acq_rel, memory_order_acquire) &&
            expected != 0ULL) {
            fn_va = expected;
        }
    }

    memcpy(x86_ctx + 0x28, &fn_va, 8);
    if (atomic_fetch_add(&g_releasedc_fix_hits, 1) < 4U) {
        char buf[160];
        int n = 0;
        const char *p1 = "[mw19-ca] resolved NULL ReleaseDC slot (+0xb25df60) -> user32.dll!ReleaseDC (0x";
        while (*p1) buf[n++] = *p1++;
        log_hex64(buf + n, fn_va); n += 16;
        buf[n++] = ')';
        buf[n++] = '\n';
        (void)write(STDERR_FILENO, buf, (size_t)n);
    }
    return 1;
}

static int my_determine_action(uint32_t mach_thread, void *ca_ctx, void *exc_info)
{
    uint32_t pre_kind = exc_info ? *(const uint32_t *)exc_info : 0;
    if (g_ss_ready && pre_kind == 6 && ca_ctx && exc_info) {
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
    uint64_t pre_acc  = exc_info ? *(const uint64_t *)((const uint8_t *)exc_info + 8) : 0;
    uint64_t pre_far  = exc_info ? *(const uint64_t *)((const uint8_t *)exc_info + 16) : 0;
    int action = g_orig_determine_action(mach_thread, ca_ctx, exc_info);
    if (action == 3 && pre_kind == 1 && pre_acc == 2) {
        fs_record_write_fault(pre_far);
    }
    if (action != 1 || !exc_info || !g_orig_convert_to_x86 || !g_orig_convert_to_arm) {
        return action;
    }

    /* CrossArchExceptionInfo.kind: 1 = SIGSEGV, 2 = SIGILL, 3 = SIGFPE, 6 = SIGTRAP (BRK from JIT) */
    uint32_t kind = *(const uint32_t *)exc_info;
    if (kind != 2 && kind != 3 && kind != 6 &&
        !((g_wz144_havok_guard || g_wz144_mempaged_guard ||
           g_shadow_ff25_enabled || g_mw167_releasedc_fix) && kind == 1)) {
        return action;
    }
    if (g_ss_ready && kind == 6) {
        uint64_t arm_pc = get_exc_arm_pc(exc_info, NULL);
        uint32_t insn = 0;
        if (arm_pc && safe_read(arm_pc, &insn, 4) &&
            (insn == ARM64_INSN_BRK_SS || insn == ARM64_INSN_BRK_SS_REP)) {
            return action;
        }
    }

    /* Pre-filter SIGSEGV (kind == 1) directly from exc_info/ARM64 thread state
     * so we never invoke convert_to_x86_context on normal startup/Arxan/guard
     * page faults. In CrossArch JIT, ss[0]=RAX, ss[4]=RSP, ss[7]=RDI, ss[14]=R14. */
    int maybe_shadow_segv = 0;
    int maybe_releasedc = 0;
    if (kind == 1) {
        uint64_t *ss = *(uint64_t * const *)((const uint8_t *)exc_info + 0x18);
        if (!ss) {
            return action;
        }
        /* Verified wz144 Mem_Paged write guard: when DB_Thread/Stream_Thread writes
         * to a high-address (>=256 GB) Mem_Paged transient region that was concurrently
         * decommitted (PROT_NONE, max RWX, >=64 KB, >2 MB from thread RSP), re-enable
         * PROT_READ|PROT_WRITE and retry the faulting write cleanly without touching
         * Wine's reserved region or any live allocation. */
        if (g_wz144_mempaged_guard && pre_acc == 2 &&
            pre_far >= 0x4000000000ULL && pre_far < 0x100000000000ULL) {
            uint64_t rsp_cur = ss[4];
            uint64_t dist = (pre_far >= rsp_cur) ? (pre_far - rsp_cur) : (rsp_cur - pre_far);
            if (dist > 0x200000ULL) {
                mach_vm_address_t raddr = pre_far;
                mach_vm_size_t rsz = 0;
                vm_region_basic_info_data_64_t rinfo;
                mach_msg_type_number_t rcnt = VM_REGION_BASIC_INFO_COUNT_64;
                mach_port_t robj = MACH_PORT_NULL;
                kern_return_t rkr = mach_vm_region(mach_task_self(), &raddr, &rsz,
                                                   VM_REGION_BASIC_INFO_64,
                                                   (vm_region_info_t)&rinfo, &rcnt, &robj);
                if (rkr == KERN_SUCCESS &&
                    raddr <= pre_far && pre_far < raddr + rsz &&
                    rsz >= 0x10000ULL &&
                    rinfo.protection == VM_PROT_NONE &&
                    rinfo.max_protection == (VM_PROT_READ | VM_PROT_WRITE | VM_PROT_EXECUTE)) {
                    uint64_t cstart = raddr;
                    uint64_t clen = rsz;
                    if (clen > 0x1000000ULL) {
                        cstart = pre_far & ~0xFFFFULL;
                        if (cstart < raddr) cstart = raddr;
                        uint64_t avail = (raddr + rsz) - cstart;
                        clen = (avail > 0x400000ULL) ? 0x400000ULL : avail;
                    }
                    if (clen >= 0x4000ULL &&
                        mprotect((void *)(uintptr_t)cstart, (size_t)clen, PROT_READ | PROT_WRITE) == 0) {
                        if (atomic_fetch_add(&g_mempaged_guard_hits, 1) < 8) {
                            char buf[160];
                            int n = 0;
                            const char *p1 = "[mw19-ca] recommitted wz144 Mem_Paged region 0x";
                            while (*p1) buf[n++] = *p1++;
                            log_hex64(buf + n, cstart); n += 16;
                            const char *p2 = " len=0x";
                            while (*p2) buf[n++] = *p2++;
                            log_hex64(buf + n, clen); n += 16;
                            buf[n++] = '\n';
                            (void)write(STDERR_FILENO, buf, (size_t)n);
                        }
                        return 4;
                    }
                }
            }
            return action;
        }
        /* Shadow ARM64X PE SIGSEGV safety net: ARM64 prologues executed as x86-64
         * (e.g. gdi32!StretchBlt `ff 43 02` -> inc [rbx+2], BitBlt `ff 03`,
         * CreateCompatibleDC `30 03`) raise SIGSEGV (kind=1) rather than #UD.
         * Pre-filter strictly to data R/W faults on the permanently-unmapped NULL
         * page (<0x10000) or when RDI (ss[7]) points into a tracked shadow PE so
         * normal PAGE_GUARD / Arxan faults never invoke convert_to_x86_context. */
        if (g_shadow_ff25_enabled && (pre_acc == 1 || pre_acc == 2) &&
            (pre_far < 0x10000ULL || shadow_pe_range_contains(ss[7]))) {
            maybe_shadow_segv = 1;
        }
        if (g_mw167_releasedc_fix && pre_acc == 1 && pre_far == 0ULL) {
            maybe_releasedc = 1;
        }
        int maybe_havok = 0;
        if (g_wz144_havok_guard && (pre_acc == 1 || pre_acc == 4)) {
            if (pre_acc == 1 && (pre_far == ss[14] || pre_far == ss[0] + 0xb8ULL)) {
                maybe_havok = 1;
            } else if (ss[4] >= 0x10000ULL && ss[4] < 0x7fffffffffffULL - 8ULL) {
                uint64_t ret_addr = 0;
                static const uint8_t sig_call[13] = {
                    0xFF, 0x90, 0xB8, 0x00, 0x00, 0x00,
                    0x48, 0x8B, 0x05, 0x49, 0x4F, 0x37, 0x15
                };
                if (safe_read(ss[4], &ret_addr, sizeof(ret_addr)) &&
                    ret_addr >= 0x10006ULL && ret_addr < 0x7fffffffffffULL - 0x10ULL) {
                    uint8_t cb[13];
                    if (safe_read(ret_addr - 6ULL, cb, sizeof(cb)) &&
                        memcmp(cb, sig_call, sizeof(sig_call)) == 0) {
                        maybe_havok = 1;
                    }
                }
            }
        }
        if (!maybe_havok && !maybe_shadow_segv && !maybe_releasedc) {
            return action;
        }
    }

    uint8_t x86_ctx[0x480] __attribute__((aligned(16)));
    memset(x86_ctx, 0, sizeof(x86_ctx));
    g_orig_convert_to_x86(mach_thread, ca_ctx, exc_info, x86_ctx);

    if (g_wz144_havok_guard && (kind == 1 || kind == 2 || kind == 6) &&
        try_guard_wz144_havok_shape(kind, x86_ctx)) {
        g_orig_convert_to_arm(mach_thread, ca_ctx, x86_ctx, exc_info);
        if (atomic_fetch_add(&g_havok_guard_hits, 1) < 4) {
            static const char msg[] = "[mw19-ca] guarded wz144 Havok unloaded-shape raycast cleanly\n";
            (void)write(STDERR_FILENO, msg, sizeof(msg) - 1);
        }
        return 4;
    }
    if (kind == 1) {
        if (maybe_releasedc && try_fix_mw167_releasedc_null(x86_ctx)) {
            g_orig_convert_to_arm(mach_thread, ca_ctx, x86_ctx, exc_info);
            return 4;
        }
        if (maybe_shadow_segv) {
            uint64_t rip1 = 0, rdi1 = 0;
            memcpy(&rip1, x86_ctx + 0x98, 8);
            memcpy(&rdi1, x86_ctx + 0x38, 8);
            if (rip1 >= 0x10000ULL && rip1 < 0x600000000000ULL) {
                uint64_t real_target = redirect_shadow_pe_to_real(rip1, rdi1, mach_thread);
                if (real_target) {
                    memcpy(x86_ctx + 0x98, &real_target, 8);
                    g_orig_convert_to_arm(mach_thread, ca_ctx, x86_ctx, exc_info);
                    return 4;
                }
            }
        }
        return action;
    }

    /* X86ExceptionCtx offsets verified against libcrossarchitecture.so:
     *   +0x00: exception_type, +0x18: RAX, +0x20: RBX, +0x28: RCX,
     *   +0x30: RDX, +0x38: RDI, +0x40: RSI, +0x48: RBP, +0x50: RSP, +0x98: RIP */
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
        uint8_t prev2[2] = {0, 0};
        if ((code[0] == 0xCD && code[1] == 0x29) ||
            (rip >= 0x10002ULL && safe_read(rip - 2ULL, prev2, 2) &&
             prev2[0] == 0xCD && prev2[1] == 0x29)) {
            log_fastfail_diag(kind, x86_exc, x86_ctx, rip);
            return action;
        }
        int len = decode_hint_nop(code, (int)sizeof(code));
        if (len > 0) {
            rip += (uint64_t)len;
            memcpy(x86_ctx + 0x98, &rip, 8);
            g_orig_convert_to_arm(mach_thread, ca_ctx, x86_ctx, exc_info);
            if (atomic_fetch_add(&g_hint_nop_hits, 1) == 0) {
                static const char msg[] = "[mw19-ca] handled CrossArch HINT_NOP cleanly\n";
                (void)write(STDERR_FILENO, msg, sizeof(msg) - 1);
            }
            /* Action 4 bypasses Windows exception dispatch and resumes JIT at updated ucontext */
            return 4;
        }

        /* Shadow-mapped ARM64X PE trap (e.g. ModernWarfare.exe manually copying
         * gdi32.dll into a VirtualAlloc buffer outside LdrLoadDll, without
         * resolving ARM64EC Auxiliary IAT / .data / EC_CODE_BITMAP):
         * Patch the shadow copy's .hexpthk thunks to jump directly into the real
         * Wine-loaded ARM64X DLL (which has valid Auxiliary IAT, .data, and EC=1)
         * and resume cleanly at the real DLL's matching .hexpthk thunk. */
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
                static const char msg[] = "[mw19-ca] handled CrossArch DIV/IDIV cleanly\n";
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
        if ((syms[i].n_type & N_STAB) != 0) continue;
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
    uint64_t res_addr = g_orig_x86_resume     ? ((uint64_t)(uintptr_t)g_orig_x86_resume     & 0x0000FFFFFFFFFFFFULL) : 0;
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
                            fprintf(stderr, "[mw19-ca] hooked libcrossarchitecture.so determine_action GOT slot\n");
                            fflush(stderr);
                            g_ca_hooked = 1;
                        }
                    } else if (!g_fi_hooked && fi_addr && stripped == fi_addr) {
                        uint64_t repl = (uint64_t)(uintptr_t)&my_framework_init;
                        if (patch_bytes(slot_addr, (const uint8_t *)&repl, sizeof(repl), 0)) {
                            fprintf(stderr, "[mw19-ca] hooked libcrossarchitecture.so framework_init GOT slot\n");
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
                        uint64_t repl = (uint64_t)(uintptr_t)&my_x86_resume_tramp;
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

/* --- Tier A: win32u.so NtUserGetAsyncKeyState runaway-poller guard (SIL_ASYNC_KEY_GUARD=1) --- */
typedef int16_t (*mw19_ntuser_get_async_key_fn)(int vkey);
typedef void *  (*mw19_ntdll_current_teb_fn)(void);
typedef uint32_t (*mw19_ntqit_fn)(void *handle, uint32_t cls, void *info, uint32_t len, uint32_t *ret_len);
typedef uint32_t (*mw19_ntsit_fn)(void *handle, uint32_t cls, void *info, uint32_t len);
typedef uint32_t (*mw19_ntclose_fn)(void *handle);
typedef uint32_t (*mw19_ntterm_fn)(void *handle, uint32_t exit_code);

static int g_async_key_guard_enabled = 0;
static int g_w32_asynckey_patched = 0;
static int g_ntqit_fast_enabled = 0;
static int g_ntqit_patched = 0;

static mw19_ntuser_get_async_key_fn g_orig_ntuser_get_async_key = NULL;
static mw19_ntdll_current_teb_fn    g_ntdll_current_teb = NULL;
static mw19_ntqit_fn                g_orig_ntqit = NULL;
static mw19_ntsit_fn                g_orig_ntsit = NULL;
static mw19_ntclose_fn              g_orig_ntclose = NULL;
static mw19_ntterm_fn               g_orig_ntterm = NULL;

typedef struct {
    uint64_t win_start_ns;
    uint32_t win_calls;
    uint32_t throttled_calls;
    uint8_t  hot_streak;
    uint8_t  throttled;
    uint8_t  logged;
    int8_t   is_main;
} Mw19AsyncKeyGuardTls;
static __thread Mw19AsyncKeyGuardTls g_mw19_tls_ak = { 0, 0, 0, 0, 0, 0, -1 };

static int16_t mw19_my_ntuser_get_async_key_state(int vkey)
{
    if (g_async_key_guard_enabled) {
        Mw19AsyncKeyGuardTls *st = &g_mw19_tls_ak;
        if (st->is_main < 0) st->is_main = pthread_main_np() ? 1 : 0;
        if (!st->is_main) {
            uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            if (st->win_start_ns == 0ULL) {
                st->win_start_ns = now;
                st->win_calls = 1U;
            } else {
                uint64_t elapsed = (now >= st->win_start_ns) ? (now - st->win_start_ns) : 0ULL;
                if (st->throttled) {
                    if (elapsed >= 8000000ULL) {
                        st->throttled = 0U;
                        st->hot_streak = 0U;
                        st->throttled_calls = 0U;
                        st->win_start_ns = now;
                        st->win_calls = 1U;
                    } else if (++st->throttled_calls >= 16U) {
                        st->throttled_calls = 0U;
                        struct timespec ts = { 0, 1000000L };
                        nanosleep(&ts, NULL);
                        st->win_start_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                    }
                } else if (elapsed < 1000000ULL) {
                    if (++st->win_calls >= 128U) {
                        st->hot_streak++;
                        st->win_calls = 0U;
                        st->win_start_ns = now;
                        if (st->hot_streak >= 4U) {
                            st->throttled = 1U;
                            st->throttled_calls = 0U;
                            if (!st->logged) {
                                st->logged = 1U;
                                static const char msg[] = "[mw19-ca] throttled runaway NtUserGetAsyncKeyState poller (>128/ms -> 1ms yield)\n";
                                (void)write(STDERR_FILENO, msg, sizeof(msg) - 1);
                            }
                            struct timespec ts = { 0, 1000000L };
                            nanosleep(&ts, NULL);
                            st->win_start_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                        }
                    }
                } else {
                    if (elapsed >= 2000000ULL) st->hot_streak = 0U;
                    st->win_start_ns = now;
                    st->win_calls = 1U;
                }
            }
        }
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

    g_orig_ntuser_get_async_key = (mw19_ntuser_get_async_key_fn)(uintptr_t)p_ak;
    atomic_thread_fence(memory_order_release);
    uint64_t repl = (uint64_t)(uintptr_t)&mw19_my_ntuser_get_async_key_state;
    if (patch_bytes(p_tbl + (uint64_t)found_idx * 8ULL, (const uint8_t *)&repl, sizeof(repl), 0)) {
        g_w32_asynckey_patched = 1;
        fprintf(stderr, "[mw19-ca] armed win32u.so NtUserGetAsyncKeyState runaway-poller guard (ssn=0x%x)\n",
                0x1000U + found_idx);
        fflush(stderr);
    } else {
        g_orig_ntuser_get_async_key = NULL;
    }
}

/* --- Tier A: ntdll.so NtQueryInformationThread lock-free cache (SIL_NTQIT_FAST=1) --- */
typedef struct {
    uint32_t ExitStatus;
    uint32_t pad0;
    uint64_t TebBaseAddress;
    uint64_t UniqueProcess;
    uint64_t UniqueThread;
    uint64_t AffinityMask;
    int32_t  Priority;
    int32_t  BasePriority;
} Mw19WinThreadBasicInfo;
_Static_assert(sizeof(Mw19WinThreadBasicInfo) == 48U, "THREAD_BASIC_INFORMATION must be 48 bytes");

#define MW19_WIN_STATUS_PENDING        0x00000103U
#define MW19_NTQIT_CLASS_BASIC         0U
#define MW19_NTQIT_CLASS_IS_TERMINATED 20U
#define MW19_NTQIT_REMOTE_SLOTS        256U
#define MW19_NTQIT_REMOTE_TTL_NS       2000000ULL

typedef struct {
    uint64_t gen;
    uint64_t teb;
    uint64_t affinity;
    int32_t  priority;
    int32_t  base_priority;
    uint8_t  valid;
} Mw19NtqitSelfTls;
static __thread Mw19NtqitSelfTls g_mw19_tls_ntqit = { 0, 0, 0, 0, 0, 0 };

typedef struct {
    atomic_uint            seq;
    atomic_uint_least64_t  close_gen;
    uint64_t               handle;
    uint64_t               expires_ns;
    uint64_t               setinfo_gen;
    Mw19WinThreadBasicInfo tbi;
    uint8_t                has_tbi;
    uint8_t                has_term0;
} Mw19NtqitRemoteSlot;

static Mw19NtqitRemoteSlot   g_mw19_ntqit_remote[MW19_NTQIT_REMOTE_SLOTS];
static atomic_uint_least64_t g_mw19_ntqit_gen = 1ULL;

static inline uint32_t mw19_ntqit_slot_idx(void *handle)
{
    uintptr_t h = (uintptr_t)handle;
    return (uint32_t)(((h >> 2) ^ (h >> 10)) & (MW19_NTQIT_REMOTE_SLOTS - 1U));
}

static inline int mw19_ntqit_ptr_ok(const void *ptr, uint32_t len)
{
    uintptr_t a = (uintptr_t)ptr;
    return (a >= 0x10000ULL && a < 0x7ffffffff000ULL &&
            (uint64_t)len <= 0x7ffffffff000ULL - (uint64_t)a);
}

static void mw19_ntqit_remote_invalidate(void *handle)
{
    if (!handle || (intptr_t)handle < 0) return;
    Mw19NtqitRemoteSlot *sl = &g_mw19_ntqit_remote[mw19_ntqit_slot_idx(handle)];
    atomic_fetch_add_explicit(&sl->close_gen, 1ULL, memory_order_acq_rel);
    for (int spin = 0; spin < 64; spin++) {
        uint32_t s = atomic_load_explicit(&sl->seq, memory_order_acquire);
        if (s & 1U) continue;
        uint64_t sh = sl->handle;
        atomic_thread_fence(memory_order_acquire);
        if (atomic_load_explicit(&sl->seq, memory_order_relaxed) != s) continue;
        if (sh != (uint64_t)(uintptr_t)handle) return;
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
    atomic_fetch_add_explicit(&g_mw19_ntqit_gen, 1ULL, memory_order_acq_rel);
}

static void mw19_ntqit_remote_store(void *handle, uint64_t set_gen, uint64_t close_gen_before,
                                    const Mw19WinThreadBasicInfo *tbi_or_null, int set_term0)
{
    if (!handle || (intptr_t)handle < 0) return;
    Mw19NtqitRemoteSlot *sl = &g_mw19_ntqit_remote[mw19_ntqit_slot_idx(handle)];
    if (atomic_load_explicit(&g_mw19_ntqit_gen, memory_order_acquire) != set_gen ||
        atomic_load_explicit(&sl->close_gen, memory_order_acquire) != close_gen_before) {
        return;
    }
    uint32_t s = atomic_load_explicit(&sl->seq, memory_order_acquire);
    if (s & 1U) return;
    if (!atomic_compare_exchange_strong_explicit(&sl->seq, &s, s + 1U,
                                                 memory_order_acq_rel, memory_order_relaxed)) {
        return;
    }
    if (atomic_load_explicit(&g_mw19_ntqit_gen, memory_order_acquire) == set_gen &&
        atomic_load_explicit(&sl->close_gen, memory_order_acquire) == close_gen_before) {
        uint64_t h = (uint64_t)(uintptr_t)handle;
        if (sl->handle != h) {
            sl->handle = h;
            sl->has_tbi = 0U;
            sl->has_term0 = 0U;
        }
        sl->setinfo_gen = set_gen;
        sl->expires_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + MW19_NTQIT_REMOTE_TTL_NS;
        if (tbi_or_null) {
            sl->tbi = *tbi_or_null;
            sl->has_tbi = 1U;
        }
        if (set_term0) sl->has_term0 = 1U;
    }
    atomic_store_explicit(&sl->seq, s + 2U, memory_order_release);
}

static uint32_t mw19_my_ntqit(void *handle, uint32_t cls, void *info,
                              uint32_t info_len, uint32_t *ret_len)
{
    if (!g_ntqit_fast_enabled ||
        (cls != MW19_NTQIT_CLASS_BASIC && cls != MW19_NTQIT_CLASS_IS_TERMINATED)) {
        return g_orig_ntqit(handle, cls, info, info_len, ret_len);
    }
    if (ret_len != NULL && !mw19_ntqit_ptr_ok(ret_len, 4U)) {
        return g_orig_ntqit(handle, cls, info, info_len, ret_len);
    }

    int is_self = ((uintptr_t)handle == ~(uintptr_t)1ULL);
    uint64_t teb = g_ntdll_current_teb ? (uint64_t)(uintptr_t)g_ntdll_current_teb() : 0ULL;
    uint64_t cur_gen = atomic_load_explicit(&g_mw19_ntqit_gen, memory_order_acquire);

    if (cls == MW19_NTQIT_CLASS_IS_TERMINATED && info_len == 4U &&
        info != NULL && mw19_ntqit_ptr_ok(info, 4U)) {
        if (is_self) {
            uint32_t zero = 0U;
            memcpy(info, &zero, 4U);
            if (ret_len) *ret_len = 4U;
            return 0U;
        }
        if (handle != NULL && (intptr_t)handle > 0) {
            Mw19NtqitRemoteSlot *sl = &g_mw19_ntqit_remote[mw19_ntqit_slot_idx(handle)];
            uint32_t s1 = atomic_load_explicit(&sl->seq, memory_order_acquire);
            if (!(s1 & 1U)) {
                uint64_t sh = sl->handle, sexp = sl->expires_ns, sgen = sl->setinfo_gen;
                uint8_t sterm0 = sl->has_term0;
                atomic_thread_fence(memory_order_acquire);
                if (atomic_load_explicit(&sl->seq, memory_order_relaxed) == s1 &&
                    sh == (uint64_t)(uintptr_t)handle && sterm0 && sgen == cur_gen &&
                    clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < sexp) {
                    uint32_t zero = 0U;
                    memcpy(info, &zero, 4U);
                    if (ret_len) *ret_len = 4U;
                    return 0U;
                }
            }
            uint64_t cgen = atomic_load_explicit(&sl->close_gen, memory_order_acquire);
            uint32_t st = g_orig_ntqit(handle, cls, info, info_len, ret_len);
            if (st == 0U) {
                uint32_t tv = 1U;
                memcpy(&tv, info, 4U);
                if (tv == 0U) mw19_ntqit_remote_store(handle, cur_gen, cgen, NULL, 1);
                else mw19_ntqit_remote_invalidate(handle);
            }
            return st;
        }
    }

    if (cls == MW19_NTQIT_CLASS_BASIC && info != NULL) {
        uint32_t copy_len = (info_len < (uint32_t)sizeof(Mw19WinThreadBasicInfo))
                            ? info_len : (uint32_t)sizeof(Mw19WinThreadBasicInfo);
        if (copy_len == 0U || mw19_ntqit_ptr_ok(info, copy_len)) {
            if (is_self && mw19_ntqit_ptr_ok((const void *)(uintptr_t)teb, 0x50U) &&
                g_mw19_tls_ntqit.valid && g_mw19_tls_ntqit.gen == cur_gen &&
                g_mw19_tls_ntqit.teb == teb) {
                uint64_t self_ptr = *(const uint64_t *)(uintptr_t)(teb + 0x30ULL);
                uint64_t pid      = *(const uint64_t *)(uintptr_t)(teb + 0x40ULL);
                uint64_t tid      = *(const uint64_t *)(uintptr_t)(teb + 0x48ULL);
                if (self_ptr == teb && pid != 0ULL && tid != 0ULL) {
                    Mw19WinThreadBasicInfo tbi;
                    tbi.ExitStatus     = MW19_WIN_STATUS_PENDING;
                    tbi.pad0           = 0U;
                    tbi.TebBaseAddress = self_ptr;
                    tbi.UniqueProcess  = pid;
                    tbi.UniqueThread   = tid;
                    tbi.AffinityMask   = g_mw19_tls_ntqit.affinity;
                    tbi.Priority       = g_mw19_tls_ntqit.priority;
                    tbi.BasePriority   = g_mw19_tls_ntqit.base_priority;
                    if (copy_len > 0U) memcpy(info, &tbi, copy_len);
                    if (ret_len) *ret_len = copy_len;
                    return 0U;
                }
            }
            if (!is_self && handle != NULL && (intptr_t)handle > 0) {
                Mw19NtqitRemoteSlot *sl = &g_mw19_ntqit_remote[mw19_ntqit_slot_idx(handle)];
                uint32_t s1 = atomic_load_explicit(&sl->seq, memory_order_acquire);
                if (!(s1 & 1U)) {
                    uint64_t sh = sl->handle, sexp = sl->expires_ns, sgen = sl->setinfo_gen;
                    uint8_t stbi = sl->has_tbi;
                    Mw19WinThreadBasicInfo tbi = sl->tbi;
                    atomic_thread_fence(memory_order_acquire);
                    if (atomic_load_explicit(&sl->seq, memory_order_relaxed) == s1 &&
                        sh == (uint64_t)(uintptr_t)handle && stbi && sgen == cur_gen &&
                        clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < sexp) {
                        if (copy_len > 0U) memcpy(info, &tbi, copy_len);
                        if (ret_len) *ret_len = copy_len;
                        return 0U;
                    }
                }
            }
            uint64_t cgen = (!is_self && handle != NULL && (intptr_t)handle > 0)
                ? atomic_load_explicit(&g_mw19_ntqit_remote[mw19_ntqit_slot_idx(handle)].close_gen,
                                       memory_order_acquire)
                : 0ULL;
            Mw19WinThreadBasicInfo full_tbi;
            memset(&full_tbi, 0, sizeof(full_tbi));
            uint32_t full_ret = 0U;
            uint32_t st = g_orig_ntqit(handle, MW19_NTQIT_CLASS_BASIC, &full_tbi,
                                       (uint32_t)sizeof(full_tbi), &full_ret);
            if (st == 0U) {
                if (copy_len > 0U) memcpy(info, &full_tbi, copy_len);
                if (ret_len) *ret_len = copy_len;
                if (is_self) {
                    if (mw19_ntqit_ptr_ok((const void *)(uintptr_t)teb, 0x50U) &&
                        full_tbi.TebBaseAddress == teb &&
                        atomic_load_explicit(&g_mw19_ntqit_gen, memory_order_acquire) == cur_gen) {
                        g_mw19_tls_ntqit.teb           = teb;
                        g_mw19_tls_ntqit.gen           = cur_gen;
                        g_mw19_tls_ntqit.affinity      = full_tbi.AffinityMask;
                        g_mw19_tls_ntqit.priority      = full_tbi.Priority;
                        g_mw19_tls_ntqit.base_priority = full_tbi.BasePriority;
                        g_mw19_tls_ntqit.valid         = 1U;
                    }
                } else if (handle != NULL && (intptr_t)handle > 0) {
                    if (full_tbi.ExitStatus == MW19_WIN_STATUS_PENDING) {
                        mw19_ntqit_remote_store(handle, cur_gen, cgen, &full_tbi, 0);
                    } else {
                        mw19_ntqit_remote_invalidate(handle);
                    }
                }
            }
            return st;
        }
    }

    return g_orig_ntqit(handle, cls, info, info_len, ret_len);
}

static uint32_t mw19_my_ntsit(void *handle, uint32_t cls, void *info, uint32_t len)
{
    atomic_fetch_add_explicit(&g_mw19_ntqit_gen, 1ULL, memory_order_acq_rel);
    uint32_t st = g_orig_ntsit(handle, cls, info, len);
    atomic_fetch_add_explicit(&g_mw19_ntqit_gen, 1ULL, memory_order_acq_rel);
    return st;
}

static uint32_t mw19_my_ntclose(void *handle)
{
    mw19_ntqit_remote_invalidate(handle);
    uint32_t st = g_orig_ntclose(handle);
    mw19_ntqit_remote_invalidate(handle);
    return st;
}

static uint32_t mw19_my_ntterm(void *handle, uint32_t exit_code)
{
    if (!handle || (uintptr_t)handle == ~(uintptr_t)1ULL) g_mw19_tls_ntqit.valid = 0U;
    else mw19_ntqit_remote_invalidate(handle);
    atomic_fetch_add_explicit(&g_mw19_ntqit_gen, 1ULL, memory_order_acq_rel);
    uint32_t st = g_orig_ntterm(handle, exit_code);
    if (!handle || (uintptr_t)handle == ~(uintptr_t)1ULL) g_mw19_tls_ntqit.valid = 0U;
    else mw19_ntqit_remote_invalidate(handle);
    atomic_fetch_add_explicit(&g_mw19_ntqit_gen, 1ULL, memory_order_acq_rel);
    return st;
}

static void try_hook_ntdll_ntqit(const struct mach_header_64 *mh, intptr_t slide)
{
    if (g_ntqit_patched || !g_ntqit_fast_enabled) return;
    uint64_t p_teb   = find_macho_sym(mh, slide, "_NtCurrentTeb");
    uint64_t p_tbl   = find_macho_sym(mh, slide, "_syscalls");
    uint64_t p_ntqit = find_macho_sym(mh, slide, "_NtQueryInformationThread");
    uint64_t p_ntsit = find_macho_sym(mh, slide, "_NtSetInformationThread");
    uint64_t p_close = find_macho_sym(mh, slide, "_NtClose");
    uint64_t p_term  = find_macho_sym(mh, slide, "_NtTerminateThread");
    if (!p_teb || !p_tbl || !p_ntqit || !p_ntsit || !p_close || !p_term) return;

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
        ssn_cls == UINT32_MAX || ssn_trm == UINT32_MAX) return;

    g_ntdll_current_teb = (mw19_ntdll_current_teb_fn)(uintptr_t)p_teb;
    g_orig_ntqit   = (mw19_ntqit_fn)(uintptr_t)p_ntqit;
    g_orig_ntsit   = (mw19_ntsit_fn)(uintptr_t)p_ntsit;
    g_orig_ntclose = (mw19_ntclose_fn)(uintptr_t)p_close;
    g_orig_ntterm  = (mw19_ntterm_fn)(uintptr_t)p_term;
    atomic_thread_fence(memory_order_release);

    uint64_t r_sit = (uint64_t)(uintptr_t)&mw19_my_ntsit;
    uint64_t r_cls = (uint64_t)(uintptr_t)&mw19_my_ntclose;
    uint64_t r_trm = (uint64_t)(uintptr_t)&mw19_my_ntterm;
    uint64_t r_qit = (uint64_t)(uintptr_t)&mw19_my_ntqit;
    if (patch_bytes(p_tbl + (uint64_t)ssn_sit * 8ULL, (const uint8_t *)&r_sit, 8, 0) &&
        patch_bytes(p_tbl + (uint64_t)ssn_cls * 8ULL, (const uint8_t *)&r_cls, 8, 0) &&
        patch_bytes(p_tbl + (uint64_t)ssn_trm * 8ULL, (const uint8_t *)&r_trm, 8, 0) &&
        patch_bytes(p_tbl + (uint64_t)ssn_qit * 8ULL, (const uint8_t *)&r_qit, 8, 0)) {
        g_ntqit_patched = 1;
        fprintf(stderr, "[mw19-ca] armed ntdll.so NtQueryInformationThread fast cache (ssn=0x%x)\n", ssn_qit);
        fflush(stderr);
    }
}

/* Forward declaration so CrossArchitecture.framework / libcrossarchitecture.so
 * load callbacks atomically publish _invalidate_region and flush any guest code
 * invalidations queued before it was resolved (serialized under g_inval_lock). */
static void register_invalidate_region(invalidate_region_fn fn);

static void on_dyld_image_added(const struct mach_header *mh, intptr_t slide)
{
    if (!mh || mh->magic != MH_MAGIC_64) return;
    if (g_ca_hooked && g_fi_hooked && (!g_ss_enabled || g_ss_got_hooked) &&
        g_tess_patched && load_invalidate_region() &&
        g_wm_flush_patched && g_ntdll_rc_patched &&
        (g_ntqit_patched || !g_ntqit_fast_enabled) &&
        (g_w32_asynckey_patched || !g_async_key_guard_enabled) &&
        (g_ca_mic_patched || g_mic_capture_enabled)) return;

    Dl_info dli;
    if (!dladdr(mh, &dli) || !dli.dli_fname) return;

    /* 0a. winemac.so macdrv_surface_flush AB-BA deadlock guard */
    if (!g_wm_flush_patched && strcasestr(dli.dli_fname, "winemac.so")) {
        try_patch_winemac_deadlock((const struct mach_header_64 *)mh, slide);
    }

    /* 0a2. win32u.so NtUserGetAsyncKeyState runaway-poller guard */
    if (!g_w32_asynckey_patched && g_async_key_guard_enabled && strcasestr(dli.dli_fname, "win32u.so")) {
        try_hook_win32u_async_key((const struct mach_header_64 *)mh, slide);
    }

    /* 0b. CoreAudio eCapture Direct Scanout guard (MW19 & IW8-Mod default) */
    if (!g_ca_mic_patched && !g_mic_capture_enabled && strcasestr(dli.dli_fname, "winecoreaudio.so")) {
        try_guard_coreaudio_capture((const struct mach_header_64 *)mh, slide);
    }

    /* 0c. ntdll.so _restore_context SIGUSR1 guard + NtQueryInformationThread cache */
    if (!g_ntdll_mh && strcasestr(dli.dli_fname, "ntdll.so")) {
        g_ntdll_mh = (const struct mach_header_64 *)mh;
        g_ntdll_slide = slide;
        try_patch_ntdll_restore_context();
        try_hook_ntdll_ntqit((const struct mach_header_64 *)mh, slide);
    }

    /* 1. Capture CrossArchitecture.framework symbols even if opened RTLD_LOCAL */
    if (!g_cafw_base && strcasestr(dli.dli_fname, "CrossArchitecture.framework")) {
        const struct mach_header_64 *mh64 = (const struct mach_header_64 *)mh;
        uint64_t p_det = find_macho_sym(mh64, slide, "_determine_action");
        uint64_t p_x86 = find_macho_sym(mh64, slide, "_convert_to_x86_context");
        uint64_t p_arm = find_macho_sym(mh64, slide, "_convert_to_arm_context");
        uint64_t p_inv = find_macho_sym(mh64, slide, "_invalidate_region");
        if (p_det) g_orig_determine_action = (determine_action_fn)(uintptr_t)p_det;
        if (p_x86) g_orig_convert_to_x86   = (convert_to_x86_fn)(uintptr_t)p_x86;
        if (p_arm) g_orig_convert_to_arm   = (convert_to_arm_fn)(uintptr_t)p_arm;
        if (p_inv) {
            register_invalidate_region((invalidate_region_fn)(uintptr_t)p_inv);
        }
        g_cafw_base = (uint64_t)(uintptr_t)mh;
        uint64_t p_fi  = find_macho_sym(mh64, slide, "_framework_init");
        uint64_t p_gpr = find_macho_sym(mh64, slide, "_set_context_gpr_state");
        uint64_t p_res = find_macho_sym(mh64, slide, "_x86_resume");
        if (p_fi)  g_orig_framework_init = (framework_init_fn)(uintptr_t)p_fi;
        if (p_gpr) g_orig_set_gpr_state  = (set_gpr_state_fn)(uintptr_t)p_gpr;
        if (p_res) g_orig_x86_resume     = (void *)(uintptr_t)p_res;
        try_patch_ntdll_restore_context();
        try_hook_libca_got();
    }

    /* 2. Hook libcrossarchitecture.so __got entry for determine_action / framework_init */
    if ((!g_ca_hooked || !g_fi_hooked || (g_ss_enabled && !g_ss_got_hooked) || !g_ntdll_rc_patched) && strcasestr(dli.dli_fname, "libcrossarchitecture.so")) {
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
            if (p_ec) {
                g_is_ec_bitmap = (is_ec_bitmap_fn)(uintptr_t)p_ec;
                /* Decode first two arm64 instructions of is_host_region_ec_bitmap:
                 *   adrp x8, page ; ldr x8, [x8, #off]
                 * to locate &g_ec_bitmap dynamically without hardcoded offsets. */
                uint32_t insns[2] = {0, 0};
                if (safe_read(p_ec, insns, sizeof(insns)) &&
                    (insns[0] & 0x9F000000U) == 0x90000000U &&
                    (insns[1] & 0xFFC00000U) == 0xF9400000U) {
                    int64_t immlo = (int64_t)((insns[0] >> 29) & 3U);
                    int64_t immhi = (int64_t)((insns[0] >> 5) & 0x7FFFFU);
                    int64_t imm = (((immhi << 2) | immlo) << 43) >> 43;
                    uint64_t page = (p_ec & ~0xFFFULL) + (uint64_t)(imm << 12);
                    uint64_t off  = (uint64_t)((insns[1] >> 10) & 0xFFFU) * 8ULL;
                    g_ec_bitmap_ptr = (uint64_t * const *)(uintptr_t)(page + off);
                }
            }
        }
        if (!g_orig_determine_action) {
            g_orig_determine_action  = (determine_action_fn)dlsym(RTLD_DEFAULT, "determine_action");
            g_orig_convert_to_x86    = (convert_to_x86_fn)dlsym(RTLD_DEFAULT, "convert_to_x86_context");
            g_orig_convert_to_arm    = (convert_to_arm_fn)dlsym(RTLD_DEFAULT, "convert_to_arm_context");
            register_invalidate_region((invalidate_region_fn)dlsym(RTLD_DEFAULT, "invalidate_region"));
            if (!g_orig_framework_init) g_orig_framework_init = (framework_init_fn)dlsym(RTLD_DEFAULT, "framework_init");
            if (!g_orig_set_gpr_state)  g_orig_set_gpr_state  = (set_gpr_state_fn)dlsym(RTLD_DEFAULT, "set_context_gpr_state");
            if (!g_orig_x86_resume)     g_orig_x86_resume     = dlsym(RTLD_DEFAULT, "x86_resume");
        }
        try_patch_ntdll_restore_context();
        try_hook_libca_got();
    }

    /* 3. Short-circuit D3DMStageCache::CompileHull -> NULL on arm64 D3DMetal.framework */
    if (!g_tess_patched && strcasestr(dli.dli_fname, "D3DMetal.framework")) {
        const char *env = getenv("MW19_SKIP_TESS");
        if (!env || env[0] != '0') {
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
                /* arm64: mov x0, #0 ; ret */
                static const uint8_t ret_null[8] = {
                    0x00, 0x00, 0x80, 0xD2,
                    0xC0, 0x03, 0x5F, 0xD6
                };
                if (safe_read(sym, got_hull, sizeof(got_hull)) &&
                    memcmp(got_hull, expected_hull, sizeof(expected_hull)) == 0 &&
                    patch_bytes(sym, ret_null, sizeof(ret_null), 1)) {
                    fprintf(stderr, "[mw19-ca] skipped D3DMStageCache::CompileHull (arm64, prevents MTLCompilerService crashes)\n");
                    fflush(stderr);
                    g_tess_patched = 1;
                }
            }
        }
    }
}

/* --- Bink2 cutscene macroblock-corruption fix (x86_64 guest DLL in memory) --- */

typedef struct {
    uint64_t addr;
    size_t   len;
} PendingGuestInval;

#define MAX_PENDING_INVAL 8
static PendingGuestInval g_pending_inval[MAX_PENDING_INVAL];
static uint32_t          g_pending_inval_cnt = 0;
static atomic_uint       g_inval_lock = 0;

static void register_invalidate_region(invalidate_region_fn fn)
{
    if (!fn) return;
    PendingGuestInval local[MAX_PENDING_INVAL];
    uint32_t n = 0;
    while (atomic_exchange_explicit(&g_inval_lock, 1, memory_order_acquire) != 0) {}
    atomic_store_explicit(&g_orig_invalidate_region_ptr, (uintptr_t)fn, memory_order_release);
    n = g_pending_inval_cnt;
    if (n > 0) {
        if (n > MAX_PENDING_INVAL) n = MAX_PENDING_INVAL;
        memcpy(local, g_pending_inval, n * sizeof(PendingGuestInval));
        g_pending_inval_cnt = 0;
    }
    atomic_store_explicit(&g_inval_lock, 0, memory_order_release);
    if (n > 0) {
        uint32_t th = pthread_mach_thread_np(pthread_self());
        for (uint32_t i = 0; i < n; i++) {
            uint64_t pg = local[i].addr & ~0xFFFULL;
            uint64_t end = (local[i].addr + local[i].len + 0xFFFULL) & ~0xFFFULL;
            fn(th, pg, end - pg);
        }
        fprintf(stderr, "[mw19-ca] flushed %u deferred CrossArch guest code invalidation(s)\n", n);
        fflush(stderr);
    }
}

static int invalidate_guest_code(uint64_t addr, size_t len)
{
    invalidate_region_fn fn = load_invalidate_region();
    if (!fn) {
        while (atomic_exchange_explicit(&g_inval_lock, 1, memory_order_acquire) != 0) {}
        fn = load_invalidate_region();
        if (!fn && g_pending_inval_cnt < MAX_PENDING_INVAL) {
            g_pending_inval[g_pending_inval_cnt].addr = addr;
            g_pending_inval[g_pending_inval_cnt].len = len;
            g_pending_inval_cnt++;
        }
        atomic_store_explicit(&g_inval_lock, 0, memory_order_release);
    }
    if (fn) {
        uint64_t pg = addr & ~0xFFFULL;
        uint64_t end = (addr + len + 0xFFFULL) & ~0xFFFULL;
        fn(pthread_mach_thread_np(pthread_self()), pg, end - pg);
        return 1;
    }
    return 0;
}

static int g_bink_done = 0;
static int g_gfesdk_done = 0;

static void try_patch_guest_dll_at(uint64_t base, int want_bink, int sync_only, uint32_t *out_img_sz)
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
    if (magic != 0x20b) return; /* PE32+ */

    uint32_t img_sz = 0;
    memcpy(&img_sz, hdr + pe + 24 + 56, 4);
    if (out_img_sz && img_sz >= 0x10000U && img_sz <= 0x20000000U) {
        *out_img_sz = img_sz;
    }

    uint32_t exp_rva = 0, exp_sz = 0;
    memcpy(&exp_rva, hdr + pe + 24 + 112, 4);
    memcpy(&exp_sz, hdr + pe + 24 + 116, 4);
    if (!exp_rva || exp_sz < 40) return;

    uint32_t exp_dir[10];
    if (!safe_read(base + exp_rva, exp_dir, sizeof(exp_dir))) return;
    char dll_name[64];
    memset(dll_name, 0, sizeof(dll_name));
    if (!safe_read(base + exp_dir[3], dll_name, sizeof(dll_name) - 1)) return;

    uint32_t nnames = exp_dir[6];
    uint32_t funcs_rva = exp_dir[7], names_rva = exp_dir[8], ords_rva = exp_dir[9];
    if (nnames == 0 || nnames > 512) return;

    /* 1. Optional NVIDIA GeForce Experience Highlights SDK (GfeSDK.dll):
     *    On macOS there is no NVIDIA MessageBus, so NVGSDK_Create throws an
     *    internal C++ exception whose STATUS_UNWIND_CONSOLIDATE misaligns RSP
     *    on ARM64EC (kernelbase+0xF0BFC 0xC0000005). Returning NVGSDK_ERR_LOAD_LIBRARY
     *    (-1022) directly matches GfeSDK's normal failure return without throwing. */
    if (!g_gfesdk_done && g_gfesdk_enabled && strncasecmp(dll_name, "GfeSDK", 6) == 0) {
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
                    if (g_gfesdk_jit_enabled) {
                        if (!atomic_load_explicit(&g_decode_insn_patched, memory_order_acquire)) {
                            if (!atomic_load_explicit(&g_framework_init_done, memory_order_acquire)) {
                                /* Wait for framework_init to hook decode_insn before arming JIT. */
                                return;
                            }
                            if (g_gfesdk_jit_forced) {
                                fprintf(stderr, "[mw19-ca] GfeSDK zero-write JIT unavailable (decode_insn unhooked); skipping guest write\n");
                                fflush(stderr);
                                g_gfesdk_done = 1;
                                return;
                            }
                            /* Non-forced auto mode on unverified GPTK falls through to legacy stub. */
                        } else if (img_sz >= 0x1000U && img_sz <= 0x20000000U && frva < img_sz) {
                            atomic_store_explicit(&g_gfesdk_va_create, va, memory_order_release);
                            g_mw19_gfesdk_jit_size = (uint64_t)img_sz;
                            atomic_thread_fence(memory_order_release);
                            atomic_store_explicit(&g_mw19_gfesdk_jit_base, base, memory_order_release);
                            int inval_ok = invalidate_guest_code(va, 6);
                            fprintf(stderr, "[mw19-ca] armed zero-write JIT GfeSDK!NVGSDK_Create -> -1022 (base=0x%llx size=0x%x va=0x%llx inval=%s)\n",
                                    (unsigned long long)base, img_sz, (unsigned long long)va,
                                    inval_ok ? "ok" : "deferred");
                            fflush(stderr);
                            g_gfesdk_done = 1;
                            return;
                        }
                    }
                    /* Fallback / MW19_GFESDK_JIT=0: mov eax, -1022 (0xfffffc02); ret */
                    static const uint8_t ret_err[6] = { 0xB8, 0x02, 0xFC, 0xFF, 0xFF, 0xC3 };
                    if (patch_bytes(va, ret_err, sizeof(ret_err), 1)) {
                        int inval_ok = invalidate_guest_code(va, sizeof(ret_err));
                        fprintf(stderr, "[mw19-ca] stubbed GfeSDK!NVGSDK_Create -> -1022 (base=0x%llx inval=%s)\n",
                                (unsigned long long)base, inval_ok ? "ok" : "deferred");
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

    uint64_t va_gpu = 0, va_doframe = 0, va_asyncmulti = 0, va_skip = 0;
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
        if (strcmp(fname, "BinkGetGPUDataBuffersInfo") == 0) va_gpu = base + frva;
        else if (strcmp(fname, "BinkDoFrame") == 0) va_doframe = base + frva;
        else if (strcmp(fname, "BinkDoFrameAsyncMulti") == 0) va_asyncmulti = base + frva;
        else if (strcmp(fname, "BinkShouldSkip") == 0) va_skip = base + frva;
    }
    if (!va_doframe || !va_asyncmulti) return;

    /* x86_64 guest stubs: xor eax, eax; ret */
    static const uint8_t ret0[3] = { 0x31, 0xC0, 0xC3 };
    int patched = 0;
    int all_inval = 1;
    if (!sync_only && va_gpu && patch_bytes(va_gpu, ret0, sizeof(ret0), 1)) {
        if (!invalidate_guest_code(va_gpu, sizeof(ret0))) all_inval = 0;
        patched++;
    }
    if (va_skip && patch_bytes(va_skip, ret0, sizeof(ret0), 1)) {
        if (!invalidate_guest_code(va_skip, sizeof(ret0))) all_inval = 0;
        patched++;
    }

    int64_t rel = (int64_t)va_doframe - (int64_t)(va_asyncmulti + 9);
    if (rel >= -2147483647LL && rel <= 2147483647LL) {
        int32_t rel32 = (int32_t)rel;
        uint8_t stub[19] = {
            0x48, 0x83, 0xEC, 0x28,       /* sub rsp, 0x28 */
            0xE8, 0, 0, 0, 0,             /* call BinkDoFrame */
            0x48, 0x83, 0xC4, 0x28,       /* add rsp, 0x28 */
            0xB8, 0x01, 0x00, 0x00, 0x00, /* mov eax, 1 */
            0xC3                          /* ret */
        };
        memcpy(stub + 5, &rel32, 4);
        if (patch_bytes(va_asyncmulti, stub, sizeof(stub), 1)) {
            if (!invalidate_guest_code(va_asyncmulti, sizeof(stub))) all_inval = 0;
            patched++;
        }
    } else {
        uint8_t stub[26] = {
            0x48, 0x83, 0xEC, 0x28,             /* sub rsp, 0x28 */
            0x48, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, /* movabs rax, BinkDoFrame */
            0xFF, 0xD0,                         /* call rax */
            0x48, 0x83, 0xC4, 0x28,             /* add rsp, 0x28 */
            0xB8, 0x01, 0x00, 0x00, 0x00,       /* mov eax, 1 */
            0xC3                                /* ret */
        };
        memcpy(stub + 6, &va_doframe, 8);
        if (patch_bytes(va_asyncmulti, stub, sizeof(stub), 1)) {
            if (!invalidate_guest_code(va_asyncmulti, sizeof(stub))) all_inval = 0;
            patched++;
        }
    }

    if (patched > 0) {
        fprintf(stderr, "[mw19-ca] applied %d Bink2 cutscene fixes (%s, base=0x%llx, inval=%s)\n",
                patched, sync_only ? "sync-only decode" : "CPU sync decode",
                (unsigned long long)base, all_inval ? "ok" : "deferred");
        fflush(stderr);
        g_bink_done = 1;
    }
}

static void *bink_patch_thread(void *arg)
{
    (void)arg;
    const char *env = getenv("MW19_BINK_FIX");
    int want_bink = (!env || env[0] != '0');
    const char *sync_env = getenv("MW19_BINK_SYNC_ONLY");
    int sync_only = (sync_env && sync_env[0] == '1') ? 1 : 0;
    if (g_gfesdk_done && (!want_bink || g_bink_done)) return NULL;
    /* Fast 50 ms burst for the first 3 s to catch statically-loaded bink2w64.dll
     * before BinkOpen/BinkGetGPUDataBuffersInfo runs, then 250 ms bounded polling
     * up to ~60 s for delay-loaded GfeSDK.dll. Scans from 0x10000 (including 64 KiB-
     * aligned PE headers inside coalesced readable regions) and exits immediately
     * once all requested DLLs are patched. */
    for (int attempt = 0; attempt < 288; attempt++) {
        mach_vm_address_t addr = 0x10000ULL;
        while (addr < 0x700000000000ULL) {
            mach_vm_size_t sz = 0;
            vm_region_basic_info_data_64_t info;
            mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
            mach_port_t obj = MACH_PORT_NULL;
            kern_return_t kr = mach_vm_region(mach_task_self(), &addr, &sz,
                                              VM_REGION_BASIC_INFO_64,
                                              (vm_region_info_t)&info, &cnt, &obj);
            if (obj != MACH_PORT_NULL) {
                mach_port_deallocate(mach_task_self(), obj);
            }
            if (kr != KERN_SUCCESS) break;
            if ((info.protection & VM_PROT_READ) && sz >= 0x1000 && addr >= 0x10000ULL) {
                uint64_t region_end = addr + sz;
                uint64_t cur = addr;
                if ((cur & 0xFFFFULL) != 0ULL) {
                    /* Check non-64K-aligned region start first, then advance to 64 KiB boundary. */
                    uint8_t mz[2];
                    if (safe_read(cur, mz, 2) && mz[0] == 'M' && mz[1] == 'Z') {
                        uint32_t img_sz = 0;
                        try_patch_guest_dll_at(cur, want_bink, sync_only, &img_sz);
                        if (g_gfesdk_done && (!want_bink || g_bink_done)) return NULL;
                    }
                    cur = (cur + 0xFFFFULL) & ~0xFFFFULL;
                }
                /* Step 64 KiB boundaries inside coalesced mappings (cap interior walk to
                 * <= 128 MiB per region so huge game heaps are never walked). */
                uint64_t walk_end = region_end;
                if (sz > 0x8000000ULL && cur + 0x10000ULL < walk_end) {
                    walk_end = cur + 0x10000ULL;
                }
                while (cur + 0x1000ULL <= walk_end) {
                    uint8_t mz[2];
                    uint32_t img_sz = 0;
                    if (safe_read(cur, mz, 2) && mz[0] == 'M' && mz[1] == 'Z') {
                        try_patch_guest_dll_at(cur, want_bink, sync_only, &img_sz);
                        if (g_gfesdk_done && (!want_bink || g_bink_done)) return NULL;
                    }
                    if (img_sz >= 0x10000U) {
                        uint64_t step = ((uint64_t)img_sz + 0xFFFFULL) & ~0xFFFFULL;
                        if (cur > UINT64_MAX - step) break;
                        cur += step;
                    } else {
                        cur += 0x10000ULL;
                    }
                }
            }
            if (sz == 0) break;
            if (addr > UINT64_MAX - sz) break;
            addr += sz;
        }
        usleep(attempt < 60 ? 50000 : 250000);
    }
    return NULL;
}

/* --- Shadow-mapped ARM64X PE -> real Wine DLL .hexpthk redirect ---
 * IW8/Arxan manually copies Wine ARM64X system DLLs (e.g. gdi32.dll) into
 * VirtualAlloc buffers outside LdrLoadDll, leaving their ARM64EC Auxiliary IAT,
 * .data dispatchers, and EC_CODE_BITMAP uninitialized. Redirecting the shadow
 * copy's 16-byte .hexpthk thunks to the real Wine-loaded DLL's .hexpthk thunks
 * (via 12-byte `movabs rax, real_thunk; jmp rax`) executes the real initialized
 * ARM64EC DLL with zero EC_CODE_BITMAP pollution and zero game modifications. */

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
    /* 1. Redirect all .hexpthk thunks */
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
                0x48, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, /* movabs rax, real_slot */
                0xFF, 0xE0,                         /* jmp rax */
                0xCC, 0xCC, 0xCC, 0xCC
            };
            memcpy(tramp + 2, &real_slot, 8);
            if (mach_vm_write(mach_task_self(), slot_va, (vm_offset_t)tramp, sizeof(tramp)) == KERN_SUCCESS ||
                patch_bytes(slot_va, tramp, sizeof(tramp), 1)) {
                patched_hex++;
            }
        }
    }
    /* 2. Redirect all 16-byte-aligned .text `FF 25 rel32` IAT-jump stubs
     *    (e.g. kernel32!Sleep at +0x71290) whose target falls inside .rdata. */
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
                0x48, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, /* movabs rax, real_slot */
                0xFF, 0xE0,                         /* jmp rax */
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

/* Cache ONLY confirmed non-ARM64X PEs (pure x86-64 images with no .hexpthk
 * section, e.g. ModernWarfare.exe / steamclient64.dll) in a 64-slot ring.
 * NEVER cache patched shadow ARM64X PEs: once patched, their stubs begin with
 * `48 B8` so my_perm_query_c's `is_ff25 || is_hex` check already skips them,
 * whereas if Arxan frees and reallocates a fresh unpatched shadow PE at the
 * same VA, the unpatched bytes immediately trigger re-patching. */
#define SHADOW_NON_ARM64X_SLOTS 64
static atomic_ullong g_shadow_non_arm64x_base[SHADOW_NON_ARM64X_SLOTS];
static atomic_uint   g_shadow_non_arm64x_next = 0;
static atomic_uint   g_shadow_lock = 0;

#define SHADOW_PE_RANGE_SLOTS 16
typedef struct {
    atomic_ullong base;
    atomic_ullong end;
} ShadowPeRange;
static ShadowPeRange g_shadow_pe_ranges[SHADOW_PE_RANGE_SLOTS];
static atomic_uint   g_shadow_pe_range_next = 0;

static void record_shadow_pe_range(uint64_t base, uint64_t end)
{
    if (!base || end <= base) return;
    for (int i = 0; i < SHADOW_PE_RANGE_SLOTS; i++) {
        uint64_t b = atomic_load_explicit(&g_shadow_pe_ranges[i].base, memory_order_relaxed);
        if (b == base) {
            atomic_store_explicit(&g_shadow_pe_ranges[i].end, end, memory_order_release);
            return;
        }
    }
    uint32_t idx = atomic_fetch_add_explicit(&g_shadow_pe_range_next, 1, memory_order_relaxed) % SHADOW_PE_RANGE_SLOTS;
    atomic_store_explicit(&g_shadow_pe_ranges[idx].end, end, memory_order_relaxed);
    atomic_store_explicit(&g_shadow_pe_ranges[idx].base, base, memory_order_release);
}

static int shadow_pe_range_contains(uint64_t addr)
{
    if (addr < 0x10000ULL || addr >= 0x600000000000ULL) return 0;
    for (int i = 0; i < SHADOW_PE_RANGE_SLOTS; i++) {
        uint64_t b = atomic_load_explicit(&g_shadow_pe_ranges[i].base, memory_order_acquire);
        if (!b) continue;
        uint64_t e = atomic_load_explicit(&g_shadow_pe_ranges[i].end, memory_order_relaxed);
        if (addr >= b && addr < e) return 1;
    }
    return 0;
}

static void evict_non_arm64x_base_locked(uint64_t base)
{
    for (int i = 0; i < SHADOW_NON_ARM64X_SLOTS; i++) {
        if (atomic_load_explicit(&g_shadow_non_arm64x_base[i], memory_order_relaxed) == base) {
            atomic_store_explicit(&g_shadow_non_arm64x_base[i], 0ULL, memory_order_release);
        }
    }
}

static void cache_non_arm64x_base_locked(uint64_t base)
{
    int free_slot = -1;
    for (int i = 0; i < SHADOW_NON_ARM64X_SLOTS; i++) {
        uint64_t b = atomic_load_explicit(&g_shadow_non_arm64x_base[i], memory_order_relaxed);
        if (b == base) return;
        if (b == 0 && free_slot < 0) free_slot = i;
    }
    int slot = (free_slot >= 0)
        ? free_slot
        : (int)(atomic_fetch_add_explicit(&g_shadow_non_arm64x_next, 1, memory_order_relaxed) % SHADOW_NON_ARM64X_SLOTS);
    atomic_store_explicit(&g_shadow_non_arm64x_base[slot], base, memory_order_release);
}

static int shadow_lock_acquire_bounded(void)
{
    for (uint32_t spins = 0; spins < 200000U; spins++) {
        if (atomic_exchange_explicit(&g_shadow_lock, 1, memory_order_acquire) == 0) {
            return 1;
        }
        __asm__ volatile("yield");
    }
    return 0;
}

static void try_redirect_shadow_pe_prejit(uint64_t pc, int is_hex)
{
    uint64_t scan = pc & ~0xFFFFULL;
    for (int step = 0; step < 64 && scan >= 0x10000ULL; step++, scan -= 0x10000ULL) {
        /* Pure x86-64 PEs never contain ARM64EC .hexpthk thunks, so bypass the
         * non-ARM64X cache whenever is_hex triggered (handles VA reuse even if
         * a pure x86-64 PE previously occupied the same 64 KiB base). */
        if (!is_hex) {
            for (int i = 0; i < SHADOW_NON_ARM64X_SLOTS; i++) {
                uint64_t b = atomic_load_explicit(&g_shadow_non_arm64x_base[i], memory_order_acquire);
                if (b == scan) return;
            }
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

        /* Acquire spinlock to avoid concurrent double-patching of the same shadow copy */
        if (!shadow_lock_acquire_bounded()) return;
        if (!hex_va || hex_vsz < 16 || hex_va + hex_vsz > img_sz) {
            /* Normal pure x86-64 PE (e.g. ModernWarfare.exe / bink2w64.dll) -> cache and skip */
            cache_non_arm64x_base_locked(scan);
            atomic_store_explicit(&g_shadow_lock, 0, memory_order_release);
            return;
        }

        evict_non_arm64x_base_locked(scan);
        record_shadow_pe_range(scan, scan + (uint64_t)img_sz);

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
            if ((hex_cnt > 0 || ff25_cnt > 0) &&
                atomic_fetch_add_explicit(&g_shadow_prejit_hits, 1, memory_order_relaxed) < 16U) {
                char buf[220];
                int l = snprintf(buf, sizeof(buf),
                    "[mw19-ca] pre-redirected shadow PE %s (base=0x%llx -> real=0x%llx, hex=%u, ff25=%u)\n",
                    dll_name[0] ? dll_name : "unknown", (unsigned long long)scan,
                    (unsigned long long)real_base, hex_cnt, ff25_cnt);
                if (l > 0 && (size_t)l < sizeof(buf)) (void)write(STDERR_FILENO, buf, (size_t)l);
            }
        }
        atomic_store_explicit(&g_shadow_lock, 0, memory_order_release);
        return;
    }
}

static uint64_t redirect_shadow_pe_to_real(uint64_t fault_rip, uint64_t rdi, uint32_t mach_thread)
{
    if (fault_rip < 0x10000ULL || fault_rip >= 0x600000000000ULL) return 0;

    uint64_t scan = fault_rip & ~0xFFFFULL;
    for (int step = 0; step < 64 && scan >= 0x10000ULL; step++, scan -= 0x10000ULL) {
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

        /* Locate .text, .hexpthk, .rdata sections in shadow PE */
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

        /* Determine matching .hexpthk slot RVA for this faulting call */
        uint64_t matched_slot_rva = 0;
        if (rdi >= scan + hex_va && rdi + 14ULL <= scan + hex_va + hex_vsz &&
            ((rdi - (scan + hex_va)) & 0xFULL) == 0) {
            matched_slot_rva = rdi - scan;
        } else if (fault_rip >= scan + hex_va && fault_rip < scan + hex_va + hex_vsz) {
            matched_slot_rva = (fault_rip - scan) & ~0xFULL;
        }

        int locked = shadow_lock_acquire_bounded();
        if (locked) {
            evict_non_arm64x_base_locked(scan);
        }
        record_shadow_pe_range(scan, scan + (uint64_t)img_sz);

        uint32_t ff25_patched = 0;
        uint32_t patched_slots = patch_shadow_pe_stubs(scan, real_base, text_va, text_vsz,
                                                       hex_va, hex_vsz, rdata_va, rdata_vsz,
                                                       fault_rip, &matched_slot_rva, &ff25_patched);
        if (locked) {
            atomic_store_explicit(&g_shadow_lock, 0, memory_order_release);
        }
        invalidate_region_fn inv_fn = load_invalidate_region();
        if ((patched_slots > 0 || ff25_patched > 0) && inv_fn) {
            uint64_t pg = (scan + (uint64_t)hex_va) & ~0xFFFULL;
            uint64_t end = (scan + (uint64_t)hex_va + (uint64_t)hex_vsz + 0xFFFULL) & ~0xFFFULL;
            inv_fn(mach_thread, pg, end - pg);
            if (ff25_patched > 0 && text_va && text_vsz) {
                uint64_t tpg = (scan + (uint64_t)text_va) & ~0xFFFULL;
                uint64_t tend = (scan + (uint64_t)text_va + (uint64_t)text_vsz + 0xFFFULL) & ~0xFFFULL;
                inv_fn(mach_thread, tpg, tend - tpg);
            }
        }

        if (matched_slot_rva) {
            if (atomic_fetch_add(&g_shadow_pe_hits, 1) < 16) {
                char buf[160];
                int n = 0;
                const char *p1 = "[mw19-ca] redirected shadow PE ";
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

static int is_iw8x_launcher_process(void)
{
    if (!is_iw8x_app()) return 0;
    const char *og = getenv("IW8X_OLE32_GUARD");
    if (og && og[0] == '0' && og[1] == '\0') return 0;
    int *argcp = _NSGetArgc();
    char ***argvp = _NSGetArgv();
    if (!argcp || !argvp || !*argvp) return 0;
    int argc = *argcp;
    char **argv = *argvp;
    int matched = 0;
    for (int i = 0; i < argc && i < 16; i++) {
        if (!argv[i]) continue;
        const char *leaf = path_leaf(argv[i]);
        if (strcasestr(leaf, "msedgewebview2") ||
            strcasestr(leaf, "CrashHandler") ||
            strcasestr(leaf, "winedevice") ||
            strcasestr(leaf, "wineboot") ||
            strcasestr(leaf, "services.exe") ||
            strcasestr(leaf, "regedit") ||
            strcasestr(leaf, "sc.exe") ||
            strcasestr(leaf, "msiexec")) {
            return 0;
        }
        if (strcasecmp(leaf, "IW8x.exe") == 0) {
            matched = 1;
        }
    }
    return matched;
}

uint64_t mw19_iw8x_check_droptarget_c(uint64_t ptr)
{
    if (ptr < 0x10000ULL || ptr >= 0x7fffffffffffULL || (ptr & 7ULL) != 0ULL) {
        atomic_fetch_add(&g_ole32_revoke_guard_hits, 1);
        return 0;
    }
    uint64_t vtbl = 0;
    if (!safe_read(ptr, &vtbl, sizeof(vtbl)) ||
        vtbl < 0x10000ULL || vtbl >= 0x7fffffffffffULL || (vtbl & 7ULL) != 0ULL) {
        atomic_fetch_add(&g_ole32_revoke_guard_hits, 1);
        return 0;
    }
    uint64_t rel_fn = 0;
    if (!safe_read(vtbl + 0x10ULL, &rel_fn, sizeof(rel_fn)) ||
        rel_fn < 0x10000ULL || rel_fn >= 0x7fffffffffffULL) {
        atomic_fetch_add(&g_ole32_revoke_guard_hits, 1);
        return 0;
    }
    return vtbl;
}

static int try_patch_ole32_revoke_drag_drop(uint64_t base, uint32_t img_sz)
{
    if (atomic_load(&g_ole32_revoke_patched)) return 1;
    if (img_sz < 0x20000U || img_sz > 0x800000U) return 0;

    uint8_t hdr[0x400];
    if (!safe_read(base, hdr, sizeof(hdr))) return 0;
    uint32_t pe = 0;
    memcpy(&pe, hdr + 0x3c, 4);
    if (pe + 24 + 0x100 > sizeof(hdr) || memcmp(hdr + pe, "PE\0\0", 4) != 0) return 0;
    uint16_t nsec = 0, opt_sz = 0;
    memcpy(&nsec, hdr + pe + 6, 2);
    memcpy(&opt_sz, hdr + pe + 20, 2);
    uint32_t sec_off = pe + 24 + opt_sz;

    for (uint16_t s = 0; s < nsec && s < 16; s++) {
        uint8_t sec[40];
        if (!safe_read(base + sec_off + (uint64_t)s * 40ULL, sec, sizeof(sec))) break;
        if (memcmp(sec, ".text", 5) != 0) continue;
        uint32_t vsz = 0, va = 0;
        memcpy(&vsz, sec + 8, 4);
        memcpy(&va, sec + 12, 4);
        if (va < 0x1000U || vsz < 0x100U || (uint64_t)va + (uint64_t)vsz > (uint64_t)img_sz) continue;

        uint8_t *buf = (uint8_t *)malloc(vsz);
        if (!buf) return 0;
        size_t chunk_ok = 1;
        for (uint32_t off = 0; off < vsz; off += 0x4000U) {
            uint32_t take = (vsz - off < 0x4000U) ? (vsz - off) : 0x4000U;
            if (!safe_read(base + va + off, buf + off, take)) {
                chunk_ok = 0;
                break;
            }
        }
        if (!chunk_ok) {
            free(buf);
            continue;
        }
        uint64_t found_site = 0;
        uint32_t found_w2 = 0, found_w3 = 0;
        int hits = 0;
        for (uint32_t off = 0x60U; off + 32U <= vsz; off += 4U) {
            uint32_t w[8];
            memcpy(w, buf + off, sizeof(w));
            if (w[0] == 0xb4000100U &&
                w[1] == 0xf9400008U &&
                (w[2] & 0x9F00001FU) == 0x9000000AU &&
                (w[3] & 0xFFC003FFU) == 0x9100014AU &&
                w[4] == 0xf940090bU &&
                w[6] == 0xd63f0100U &&
                w[7] == 0xd63f0160U) {
                int has_lo = 0, has_hi = 0;
                for (uint32_t p = off - 0x60U; p < off; p += 4U) {
                    uint32_t pw = 0;
                    memcpy(&pw, buf + p, 4);
                    if (pw == 0x52802054U) has_lo = 1;
                    if (pw == 0x72b00094U) has_hi = 1;
                }
                if (has_lo && has_hi) {
                    found_site = base + va + off;
                    found_w2 = w[2];
                    found_w3 = w[3];
                    hits++;
                }
            }
        }
        free(buf);
        if (hits == 1 && found_site) {
            uint32_t immlo = (found_w2 >> 29) & 3U;
            uint32_t immhi = (found_w2 >> 5) & 0x7FFFFU;
            int32_t imm21 = (int32_t)((immhi << 2) | immlo);
            imm21 = (imm21 << 11) >> 11;
            uint64_t adrp_pc = found_site + 8ULL;
            uint64_t page = (adrp_pc & ~0xFFFULL) + ((int64_t)imm21 << 12);
            uint32_t imm12 = (found_w3 >> 10) & 0xFFFU;
            g_ole32_release_thunk = page + (uint64_t)imm12;
            g_ole32_revoke_ok = found_site + 0x10ULL;
            g_ole32_revoke_skip = found_site + 0x20ULL;
            atomic_thread_fence(memory_order_release);

            uint32_t detour[4];
            detour[0] = 0x58000050U; /* ldr x16, .+8 */
            detour[1] = 0xD61F0200U; /* br  x16      */
            uint64_t tramp_va = (uint64_t)(uintptr_t)&mw19_iw8x_revoke_dd_tramp;
            memcpy(&detour[2], &tramp_va, 8);
            if (patch_bytes(found_site, (const uint8_t *)detour, sizeof(detour), 1)) {
                atomic_store(&g_ole32_revoke_patched, 1);
                fprintf(stderr, "[mw19-ca] guarded ole32.dll!RevokeDragDrop (base=0x%llx site=0x%llx)\n",
                        (unsigned long long)base, (unsigned long long)found_site);
                fflush(stderr);
                return 1;
            }
        }
    }
    return 0;
}

static void *iw8x_ole32_patch_thread(void *arg)
{
    (void)arg;
    for (int iter = 0; iter < 500 && !atomic_load(&g_ole32_revoke_patched); iter++) {
        mach_vm_address_t addr = 0x10000ULL;
        mach_vm_size_t size = 0;
        for (int guard = 0; guard < 16384; guard++) {
            vm_region_basic_info_data_64_t info;
            mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
            mach_port_t obj = MACH_PORT_NULL;
            kern_return_t kr = mach_vm_region(mach_task_self(), &addr, &size,
                                              VM_REGION_BASIC_INFO_64,
                                              (vm_region_info_t)&info, &count, &obj);
            if (obj != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), obj);
            if (kr != KERN_SUCCESS || size == 0) break;
            if ((info.protection & VM_PROT_READ) && size >= 0x10000ULL &&
                addr < 0x7fffffffffffULL) {
                uint64_t step_end = addr + size;
                uint64_t scan_limit = addr + (size > 0x4000000ULL ? 0x4000000ULL : size);
                uint64_t cand = (addr + 0xFFFFULL) & ~0xFFFFULL;
                if (addr == (addr & ~0xFFFFULL)) cand = addr;
                for (; cand + 0x1000ULL <= scan_limit && cand + 0x1000ULL <= step_end; cand += 0x10000ULL) {
                    char dll_name[64];
                    uint32_t img_sz = 0;
                    if (read_pe_export_name_and_size(cand, dll_name, sizeof(dll_name), &img_sz) &&
                        strcasecmp(dll_name, "ole32.dll") == 0) {
                        if (try_patch_ole32_revoke_drag_drop(cand, img_sz)) {
                            return NULL;
                        }
                    }
                }
            }
            if (addr > UINT64_MAX - size) break;
            addr += size;
        }
        usleep(20000);
    }
    return NULL;
}

__attribute__((constructor))
static void mw19_ca_init(void)
{
    if (!is_mw19_process()) {
        if (is_iw8x_launcher_process()) {
            pthread_t th;
            if (pthread_create(&th, NULL, iw8x_ole32_patch_thread, NULL) == 0) {
                pthread_detach(th);
            }
        }
        return;
    }
    const char *ncg = getenv("MW19_CA_NTCTX_GUARD");
    if (ncg && ncg[0] == '0') g_ntctx_guard_enabled = 0;
    const char *uwf = getenv("MW19_CA_UNWIND_FIX");
    if (uwf && uwf[0] == '0') g_unwind_fix_enabled = 0;
    if (!g_ntctx_guard_enabled && !g_unwind_fix_enabled) g_ntctx_patched = 1;

    /* Only verified executables and the matching translator can use the
     * ARM64EC boundary (SP-alignment, shadow PE redirect, false-sharing).
     * Executable-specific guards remain separately gated below.
     * Tier A ntdll.dll guards remain active across ABI updates. */
    const char *abi = getenv("SIL_IW8_CA_ABI");
    g_is_verified_abi = (abi && (!strcmp(abi, "mw167") || !strcmp(abi, "wz144") ||
                                 !strcmp(abi, "wz138") || !strcmp(abi, "iw8x"))) ? 1 : 0;
    if (!g_is_verified_abi) {
        g_sp_align_enabled = 0;
        g_fs_promote_enabled = 0;
    }
    const char *ntq = getenv("SIL_NTQIT_FAST");
    g_ntqit_fast_enabled = (ntq && ntq[0] == '1') ? 1 : 0;
    const char *akg = getenv("SIL_ASYNC_KEY_GUARD");
    g_async_key_guard_enabled = (akg && akg[0] == '1') ? 1 : 0;
    /* Only the launcher's hash-verified MW 1.67 / GPTK 4.0b4 ABI can opt in.
     * A process-wide environment override must never enable this on IW8-Mod. */
    const char *sse = getenv("MW19_CA_SINGLE_STEP");
    g_ss_enabled = abi && !strcmp(abi, "mw167") && !(sse && sse[0] == '0');
    const char *rdc = getenv("MW19_CA_RELEASEDC_FIX");
    g_mw167_releasedc_fix = abi && !strcmp(abi, "mw167") && !(rdc && rdc[0] == '0');
    const char *hkg = getenv("MW19_CA_HAVOK_GUARD");
    g_wz144_havok_guard = abi && !strcmp(abi, "wz144") && !(hkg && hkg[0] == '0');
    const char *mpg = getenv("MW19_CA_MEMPAGED_GUARD");
    g_wz144_mempaged_guard = abi && !strcmp(abi, "wz144") && !(mpg && mpg[0] == '0');
    const char *fsp = getenv("MW19_CA_FS_PROMOTE");
    if (fsp && fsp[0] == '0') g_fs_promote_enabled = 0;
    const char *spa = getenv("MW19_CA_SP_ALIGN");
    if (spa && spa[0] == '0') g_sp_align_enabled = 0;
    const char *gfef = getenv("MW19_GFESDK_FIX");
    if (gfef && gfef[0] == '0' && gfef[1] == '\0') {
        g_gfesdk_enabled = 0;
        g_gfesdk_done = 1;
    }
    const char *gfej = getenv("MW19_GFESDK_JIT");
    if (g_gfesdk_enabled) {
        if (gfej && gfej[0] == '0' && gfej[1] == '\0') {
            g_gfesdk_jit_enabled = 0;
        } else if (gfej && gfej[0] == '1' && gfej[1] == '\0') {
            g_gfesdk_jit_enabled = 1;
            g_gfesdk_jit_forced = 1;
        } else {
            g_gfesdk_jit_enabled = g_is_verified_abi ? 1 : 0;
        }
    }
    if (!g_ntctx_guard_enabled && !g_unwind_fix_enabled &&
        !g_sp_align_enabled && !g_fs_promote_enabled && !g_ss_enabled &&
        !g_gfesdk_jit_enabled) {
        g_fi_hooked = 1;
    }
    const char *sff = getenv("MW19_CA_SHADOW_FF25");
    if (sff && sff[0] == '0') g_shadow_ff25_enabled = 0;
    const char *ssf = getenv("MW19_CA_SIGUSR1_STACK_FIX");
    if (ssf && ssf[0] == '0') g_ntdll_rc_patched = 1;
    const char *wmf = getenv("MW19_WINEMAC_FIX");
    if (wmf && wmf[0] == '0') g_wm_flush_patched = 1;
    g_is_iw8x = is_iw8x_app();
    g_is_iw8mod = is_iw8mod_app();
    const char *sil_mc = getenv("SIL_MIC_CAPTURE");
    if (sil_mc && sil_mc[0] == '0' && sil_mc[1] == '\0') {
        g_mic_capture_enabled = 0;
        g_mic_forced_off = 1;
    } else if (g_is_iw8x) {
        const char *xmc = getenv("IW8X_MIC_CAPTURE");
        g_mic_capture_enabled = (xmc && xmc[0] == '1') ? 1 : 0;
    } else if (g_is_iw8mod) {
        const char *imc = getenv("IW8MOD_MIC_CAPTURE");
        g_mic_capture_enabled = (imc && imc[0] == '1') ? 1 : 0;
    } else {
        const char *mmc = getenv("MW19_MIC_CAPTURE");
        g_mic_capture_enabled = (mmc && mmc[0] == '1') ? 1 : 0;
    }
    const char *dbg = getenv("MW19_CA_DEBUG");
    if (dbg && dbg[0] && dbg[0] != '0') g_debug_enabled = 1;
    _dyld_register_func_for_add_image(on_dyld_image_added);
    pthread_t th;
    if (pthread_create(&th, NULL, bink_patch_thread, NULL) == 0) {
        pthread_detach(th);
    }
}
