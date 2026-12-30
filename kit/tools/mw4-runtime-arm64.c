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
 *   1. Per-stage D3DM_BOUNDS_CHECK and IRCompiler overrides
 *      (D3DMetal D3DMStageCache::CompileAndLinkStage):
 *        When SIL_BC_STAGE_MASK (or MW4_BC_STAGE_MASK / MW4_STAGE_BC=1) is
 *        explicitly set (and not opted out via SIL_STAGE_BC=0 / MW4_STAGE_BC=0
 *        / D3DM_BOUNDS_CHECK=0), controls *(uint8_t*)(IRCompiler + 0x64) per
 *        IRShaderStage. When unset, leaves bounds checking completely untouched
 *        across all stages (full D3DM_BOUNDS_CHECK=1).
 *        Double fail-closed opcode verification checks both
 *        libmetalirconverter.dylib _IRCompilerSetCompatibilityFlags (+0x64)
 *        and D3DMetal D3DMStageCache::CompileAndLinkStage (4-word prologue).
 *        Optional env-only SIL_SAMPLE_NAN_STAGE_MASK (unset by default) can
 *        also control *(uint8_t*)(IRCompiler + 0x66) per stage once the full
 *        12-word _IRCompilerSetCompatibilityFlags shift sequence is verified.
 *        Optional opt-in IR A/B experiment knobs (all unset/untouched by default;
 *        each independently fail-closed against its verified ARM64 setter in
 *        libmetalirconverter.dylib):
 *          - SIL_IR_UNALIGNED_TYPED=0|1 -> *(uint8_t*)(IRCompiler + 0x9e)
 *          - SIL_IR_REDUCE_SINCOS=0|1   -> *(uint8_t*)(IRCompiler + 0x9c)
 *          - SIL_IR_FLOAT_TO_UNORM=0|1  -> *(uint8_t*)(IRCompiler + 0xa1)
 *          - SIL_IR_FLUSH_FRAG_NAN=0|1  -> IRCompilerFlushFragmentColorNanToZero(ir, bool)
 *          - SIL_IR_ENABLE_YIELD=0|1    -> IRCompilerEnableYield(ir, bool, mode, arg3, arg4)
 *                                          (identical on Apple9/M3/M4 and Apple10/M5+)
 *          - SIL_IR_SAMPLE_NAN=0|1      -> *(uint8_t*)(IRCompiler + 0x66) across all stages
 *                                          (overrides Apple10/M5 auto-zeroing of D3DM_SAMPLE_NAN_TO_ZERO;
 *                                           SIL_SAMPLE_NAN_STAGE_MASK takes precedence when set)
 *          - SIL_IR_LOD_BIAS=0|1        -> *(uint8_t*)(IRCompiler + 0x68) across all stages
 *                                          (overrides Apple10/M5 auto-zeroing of D3DM_LOD_BIAS)
 *          - SIL_IR_COHERENT_MASK=<m>   -> *(uint8_t*)(IRCompiler + 0x9d) per stage
 *          - SIL_IR_COMPAT_CLEAR_MASK=<hex> (+ optional SIL_IR_COMPAT_STAGE_MASK=<m>) ->
 *            clears selected CompatibilityFlags bits 7..10 (0x080=+0x6a, 0x100=+0x6b,
 *            0x200=+0x6c [restores nnan|ninf fast-math], 0x400=+0x6d [Apple7/8 compute
 *            barriers]) per stage once all 11 tail words of
 *            _IRCompilerSetCompatibilityFlags (+0x30..+0x58) are verified.
 *          - SIL_IR_COMPAT_SET_MASK=<hex> (+ optional SIL_IR_COMPAT_STAGE_MASK=<m>) ->
 *            force-sets selected CompatibilityFlags bits (0x008=+0x68 LOD_BIAS,
 *            0x020=+0x66 SAMPLE_NAN, 0x080..0x400=+0x6a..+0x6d including Apple10/M5
 *            auto-zeroed bit 8=0x100) per stage.
 *        Optional opt-in MetalFX reactive-mask override (unset/untouched by
 *        default; fail-closed against D3DMetal ngx::reactiveMaskMode()):
 *          - SIL_MTLFX_REACTIVE_MODE=0|1|2 -> overrides ngx::reactiveMaskMode()
 *            return (0=off, 1=TransparencyMask, 2=BiasCurrentColorMask).
 *
 *   2. winemac.so macdrv_surface_flush AB-BA deadlock guard
 *      (opt-out MW4_SURFACE_FLUSH_GUARD=0; Inv #13 delegated when
 *      libbo6-crossarch-arm64.dylib is co-loaded):
 *        Uses recursive pthread_mutex_trylock(win_data_mutex) to break the
 *        win32u user_lock <-> winemac win_data_mutex AB-BA deadlock on
 *        Cmd+Tab / resize / window-state transitions.
 *
 *   3. ntdll.so _restore_context SIGUSR1 guest-stack clobber guard
 *      (opt-out MW4_SIGUSR1_GUARD=0; Inv #13 delegated when
 *      libbo6-crossarch-arm64.dylib is co-loaded):
 *        Async-signal-safe guard preventing _restore_context from overwriting
 *        0x390 bytes below guest RSP when libcrossarchitecture.so parks an
 *        x86-64 thread on SIGUSR1.
 *
 *   4. win32u.so _NtUserShowWindow #32770 Safe Mode / Optimal Settings dialog
 *      auto-dismiss + sp26-cod.exe main-window auto-focus
 *      (opt-out MW4_DIALOG_GUARD=0 / MW4_PERF_TUNE=0 / MW4_AUTO_FOCUS=0;
 *      Inv #13 delegated when libbo6-crossarch-arm64.dylib is co-loaded):
 *        Pure static W^X post-call hook; auto-declines #32770 "Run in Safe
 *        Mode?" / "Set Optimal Settings?" dialogs (IDNO) and activates MW4's
 *        main game window via macOS 14-27.3 Cooperative Activation ([NSApp
 *        activate], skipping rex_sp's ConsoleWindowClass).
 *
 *   5. Dynamic DXGI/NVAPI VRAM budget cap (opt-in via SIL_VRAM_BUDGET_MB /
 *      MW4_VRAM_BUDGET_MB; completely unarmed/untouched when unset or 0):
 *        Caps DXGIAdapter DedicatedVideoMemory / SharedSystemMemory (via C1/C2
 *        constructor post-clamp), DXGIAdapter::QueryVideoMemoryInfo (with 500 ms
 *        cached macOS kern.memorystatus_vm_pressure_level adaptive -15% WARN /
 *        -25% CRIT trimming), and nvapi::NvAPI_D3D12_QueryCpuVisibleVidmem
 *        without touching MTLDevice.recommendedMaxWorkingSetSize.
 *
 *   6. Metal 4 Direct-to-Display scanout guard (mw4-direct-scanout-arm64.m,
 *      opt-out MW4_DIRECT_SCANOUT=0 / MW4_DIRECT_SCANOUT_BGRA8=0):
 *        Promotes non-HDR 10-bit CAMetalLayer formats (90/94) to BGRA8Unorm (80)
 *        while preserving _sRGB formats (81), clears full-display borderless backing
 *        superlayers, and applies HideDock|HideMenuBar while active (restoring cleanly
 *        on resign-active, miniaturize, close, and terminate).
 *
 *   7. D3DMetal D3D12Device::CheckFeatureSupport Apple7-Apple9 capability guard
 *      (opt-out MW4_CAP_FIX=0 or SIL_CAP_FIX=0; default enabled when runtime guard
 *      is active):
 *        Double fail-closed verification of CheckFeatureSupport prologue (6 words)
 *        and Feature 18 (OPTIONS2, +0xb0, 4 words). Queries MTLDevice once for
 *        supportsDepthBoundsTesting and supportsAtomicUlongVoidMinMax (fail-closed
 *        supported if selector missing) and clears D3D12_OPTIONS2 DepthBoundsTestSupported
 *        and D3D12_OPTIONS9 AtomicInt64OnTypedResourceSupported /
 *        AtomicInt64OnGroupSharedSupported when hardware lacks support.
 *
 *   8. libmetalirconverter early_fragment_tests + write_texture_3d guard (Fix A,
 *      opt-out MW4_EFT_W3D_FIX=0 or SIL_EFT_W3D_FIX=0; default enabled):
 *        Pure C/ARM64 in-process fix (zero Xcode/Python/air-as, MIT logic adapted
 *        from sukarnyakhmi-sys/mw4-metal-fix). Tracks DXIL::ResourceKind::Texture3D (4)
 *        writes in AIRBuilder::patchTextureWriteCore per thread (reset/restored in
 *        DXIL2AIR::convert) and strips !"early_fragment_tests" from !air.fragment
 *        in AIRBuilder::convert post-hook ONLY on fragment shaders writing to a 3D
 *        texture (cures AGXG16/AGXG17 silent 0/3240 tile drops on e059_lightvol).
 *
 *   9. libmetalirconverter 5-class Fog/Volumetric/Scatter/Deferred-Effect NaN/Inf
 *      sanitizer (Fix B, opt-out MW4_FOG_SAN_FIX=0 or SIL_FOG_SAN_FIX=0; default
 *      enabled):
 *        Classifies incoming DXBC/DXIL bytecode inside DXIL2AIR::convert via memmem
 *        (zero overhead on the other ~5,500 shaders) and uses libmetalirconverter's
 *        resident LLVM IR constructors (ConstantFP::get, CmpInst::Create,
 *        BinaryOperator::Create, SelectInst::Create) in AIRBuilder::convert post-hook
 *        to emit strict ordered fcmp oge/ole + and + select finite clamps (zero fast-math
 *        flags) before WriteAIRBitcodeToFile / DXIL2AIR::assemble.
 *
 *  10. Opt-in D3DMetal ICB batching threshold / ForceICB override (default OFF;
 *      unarmed unless MW4_ICB_THRESHOLD or MW4_FORCE_ICB is explicitly set):
 *        Strict fail-closed verification of D3D12CommandSignatureMPL::GetMPLSignature
 *        and its static guard/value globals in D3DMetal.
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
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <time.h>
#include <unistd.h>

#if !defined(__aarch64__)
#error "mw4-runtime-arm64.c requires arm64"
#endif

#define IR_COMPILER_BOUNDS_CHECK_OFFSET    0x64ULL
#define IR_COMPILER_SAMPLE_NAN_OFFSET      0x66ULL /* bit 5  (0x020, D3DM_SAMPLE_NAN_TO_ZERO; Apple10/M5 auto-OFF) */
#define IR_COMPILER_LOD_BIAS_OFFSET        0x68ULL /* bit 3  (0x008, D3DM_LOD_BIAS; Apple10/M5 auto-OFF) */
#define IR_COMPILER_COMPAT_BIT7_OFFSET     0x6aULL /* bit 7  (0x080) */
#define IR_COMPILER_COMPAT_BIT8_OFFSET     0x6bULL /* bit 8  (0x100, Apple10/M5 auto-OFF; active on Apple9/M4) */
#define IR_COMPILER_COMPAT_BIT9_OFFSET     0x6cULL /* bit 9  (0x200, strips nnan|ninf + setFast) */
#define IR_COMPILER_COMPAT_BIT10_OFFSET    0x6dULL /* bit 10 (0x400, Apple7/8 Compute barriers) */
#define IR_COMPILER_ENABLE_YIELD_OFFSET    0x6fULL /* bool enable (+0x70 mode, +0x72/+0x74 u16 thresholds) */
#define IR_COMPILER_YIELD_MODE_OFFSET      0x70ULL
#define IR_COMPILER_YIELD_ARG3_OFFSET      0x72ULL
#define IR_COMPILER_YIELD_ARG4_OFFSET      0x74ULL
#define IR_COMPILER_REDUCE_SINCOS_OFFSET   0x9cULL
#define IR_COMPILER_COHERENT_OFFSET        0x9dULL
#define IR_COMPILER_UNALIGNED_TYPED_OFFSET 0x9eULL
#define IR_COMPILER_FLOAT_TO_UNORM_OFFSET  0xa1ULL
#define SIL_IR_COMPAT_CLEAR_SUPPORTED      0x780U  /* bits 7..10 */
#define SIL_IR_COMPAT_SET_SUPPORTED        0x7A8U  /* bits 3, 5, 7..10 */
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

static const uint32_t kExpectedIREnableYield[5] = {
    0x3901bc01U, /* strb w1, [x0, #0x6f] */
    0x3901c002U, /* strb w2, [x0, #0x70] */
    0x7900e403U, /* strh w3, [x0, #0x72] */
    0x7900e804U, /* strh w4, [x0, #0x74] */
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
extern void mw4_rt_dxgi_ctor_c1_tramp(void);
extern void mw4_rt_dxgi_ctor_c2_tramp(void);
extern void mw4_rt_dxgi_query_vram_tramp(void);
extern void mw4_rt_nvapi_vidmem_tramp(void);
extern void mw4_rt_cfs_tramp(void);
extern void mw4_rt_dxil2air_convert_tramp(void);
extern void mw4_rt_tex_write_core_tramp(void);
extern void mw4_rt_airbuilder_convert_tramp(void);

/* Direct-to-Display scanout guard (mw4-direct-scanout-arm64.m) */
extern void mw4_direct_scanout_install(void);

typedef struct {
    uint64_t budget;
    uint64_t current_usage;
    uint64_t available_for_reservation;
    uint64_t current_reservation;
} mw4_dxgi_vram_info_t;

typedef void (*mw4_ir_set_bool_fn)(void *, bool);
typedef void (*mw4_ir_enable_yield_fn)(void *, bool, uint8_t, uint16_t, uint16_t);

/* C helpers called from mw4-runtime-arm64.S (and exported for offline verification) */
void mw4_rt_stage_bc_apply_c(void *ir_compiler, uint32_t stage);
void mw4_rt_post_show_window_c(void *hwnd, int cmd);
__attribute__((visibility("default"))) void *mw4_rt_clamp_dxgi_adapter(void *adapter);
__attribute__((visibility("default"))) int32_t mw4_rt_post_query_vram(
    void *adapter, uint32_t group, mw4_dxgi_vram_info_t *info, int32_t hr);
__attribute__((visibility("default"))) int32_t mw4_rt_post_nvapi_vidmem(
    uint64_t *p_total, uint64_t *p_free, int32_t rc);
__attribute__((visibility("default"))) int32_t mw4_rt_post_check_feature_support(
    void *dev, uint32_t feat, void *data, uint32_t sz, int32_t hr);
__attribute__((visibility("default"))) uint64_t mw4_rt_dxil2air_convert_enter(void *dxil2air);
__attribute__((visibility("default"))) void mw4_rt_dxil2air_convert_exit(uint64_t prev_state);
__attribute__((visibility("default"))) void mw4_rt_mark_wrote_tex3d_c(void);
__attribute__((visibility("default"))) void mw4_rt_post_airbuilder_convert_c(void *air_builder, uint32_t ok);
__attribute__((visibility("default"))) uint32_t mw4_rt_classify_shader_bytes(const uint8_t *buf, size_t len);

/* Shared globals referenced by mw4-runtime-arm64.S and offline verification harness */
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_orig_compile_resume = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_usr1_restore_ret    = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_libca_3558_ret      = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_is_emulated_code    = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_restore_ctx_direct  = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_restore_ctx_emul    = 0;
__attribute__((visibility("default"))) uint32_t   g_mw4_rt_usr1_stack_fix_hits = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_orig_show_win_resume = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_dxgi_c1_resume      = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_dxgi_c2_resume      = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_dxgi_qvmi_resume    = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_nvapi_vidmem_resume = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_cfs_resume          = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_dxil2air_convert_resume   = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_tex_write_resume          = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_airbuilder_convert_resume = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_vram_budget_bytes   = 0;
__attribute__((visibility("default"))) uint64_t   g_mw4_rt_vram_shared_bytes   = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_vram_cap_patched    = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_nvapi_vidmem_patched = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_vram_pressure_override = -1;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_cfs_patched         = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_eft_w3d_patched     = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_fog_san_patched     = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_icb_patched         = 0;
__attribute__((visibility("default"))) atomic_uint_least64_t g_mw4_rt_eft_w3d_stripped_cnt = 0;
__attribute__((visibility("default"))) atomic_uint_least64_t g_mw4_rt_fog_san_shaders      = 0;
__attribute__((visibility("default"))) atomic_uint_least64_t g_mw4_rt_fog_san_clamps       = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_cap_depth_bounds_override = -1;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_cap_atomic64_override     = -1;

__attribute__((visibility("default"))) atomic_int g_mw4_rt_ir_verified           = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_ir_nan_verified       = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_ir_compat_tail_verified = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_ir_unaligned_verified = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_ir_sincos_verified    = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_ir_ftu_verified       = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_ir_coherent_verified  = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_ir_ffn_verified       = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_ir_yield_verified     = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_reactive_patched      = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_stage_bc_patched      = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_wm_flush_patched      = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_ntdll_rc_patched      = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_show_win_patched      = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_direct_scanout_armed  = 0;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_bo6_coload_delegated  = 0;

__attribute__((visibility("default"))) uint32_t   g_mw4_rt_stage_bc_mask         = SIL_BC_STAGE_MASK_ALL;
__attribute__((visibility("default"))) int        g_mw4_rt_sample_nan_active     = 0;
__attribute__((visibility("default"))) uint32_t   g_mw4_rt_sample_nan_mask       = SIL_BC_STAGE_MASK_ALL;
__attribute__((visibility("default"))) int        g_mw4_rt_ir_lod_bias           = -1;
__attribute__((visibility("default"))) uint32_t   g_mw4_rt_compat_clear_mask     = 0U;
__attribute__((visibility("default"))) uint32_t   g_mw4_rt_compat_set_mask       = 0U;
__attribute__((visibility("default"))) uint32_t   g_mw4_rt_compat_stage_mask     = SIL_BC_STAGE_MASK_ALL;
__attribute__((visibility("default"))) int        g_mw4_rt_ir_unaligned_typed    = -1;
__attribute__((visibility("default"))) int        g_mw4_rt_ir_reduce_sincos      = -1;
__attribute__((visibility("default"))) int        g_mw4_rt_ir_float_to_unorm     = -1;
__attribute__((visibility("default"))) int        g_mw4_rt_ir_flush_frag_nan     = -1;
__attribute__((visibility("default"))) int        g_mw4_rt_ir_enable_yield       = -1;
__attribute__((visibility("default"))) int        g_mw4_rt_ir_coherent_active    = 0;
__attribute__((visibility("default"))) uint32_t   g_mw4_rt_ir_coherent_mask      = SIL_BC_STAGE_MASK_ALL;
__attribute__((visibility("default"))) int        g_mw4_rt_reactive_mode         = -1;

/* Per-hook enable flags */
static int g_bc_mask_enabled      = 0;
static int g_stage_bc_enabled     = 0;
static int g_wm_flush_enabled     = 1;
static int g_sigusr1_enabled      = 1;
static int g_dialog_guard_enabled = 1;
static int g_auto_focus_enabled   = 1;
static int g_cap_fix_enabled      = 1;
static int g_eft_w3d_enabled      = 1;
static int g_fog_san_enabled      = 1;
static int g_icb_threshold        = 0;  /* 0 = unset/untouched */
static int g_icb_force            = -1; /* -1 = unset/untouched */
static int g_verbose              = 0;

/* Stage BC telemetry */
static atomic_uint_least64_t g_stage_bc1[SIL_BC_MAX_STAGES];
static atomic_uint_least64_t g_stage_bc0[SIL_BC_MAX_STAGES];
static atomic_uint_least64_t g_stage_first_logged = 0;

/* Pending image headers for cross-image load-order independence */
static _Atomic(mw4_ir_set_bool_fn)     g_mw4_rt_ir_ffn_fn   = NULL;
static _Atomic(mw4_ir_enable_yield_fn) g_mw4_rt_ir_yield_fn = NULL;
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

/* Returns 0 if unset/empty/invalid; masks to supported_bits. */
static uint32_t parse_opt_compat_mask_env(const char *name, uint32_t supported_bits)
{
    const char *v = getenv(name);
    if (!v || !v[0]) return 0U;
    if (v[0] == '-' || v[0] == '+') return 0U;
    char *end = NULL;
    unsigned long num = strtoul(v, &end, 0);
    if (end == v || !end || *end != '\0') return 0U;
    return (uint32_t)(num & (unsigned long)supported_bits);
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

static int bo6_exe_matches_process(void)
{
    const char *csv = getenv("SIL_CROSSARCH_EXE");
    if (!csv || !csv[0]) return 0;
    int *argcp = _NSGetArgc();
    char ***argvp = _NSGetArgv();
    if (!argcp || !argvp || !*argvp) return 0;
    int argc = *argcp;
    char **argv = *argvp;
    for (int i = 0; i < argc && i < 16; i++) {
        if (!argv[i]) continue;
        if (leaf_matches_csv(path_leaf(argv[i]), csv)) {
            return 1;
        }
    }
    return 0;
}

static int is_bo6_ca_image_loaded(void)
{
    if (dlsym(RTLD_DEFAULT, "g_bo6_ca_active") != NULL) return 1;
    uint32_t cnt = _dyld_image_count();
    for (uint32_t i = 0; i < cnt; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strcasestr(name, "libbo6-crossarch-arm64.dylib") != NULL) {
            return 1;
        }
    }
    return 0;
}

/* Invariant #13 single-owner detection: when libbo6-crossarch-arm64.dylib is
 * co-loaded and enabled for this process, it owns winemac.so macdrv_surface_flush,
 * ntdll.so _restore_context, and win32u.so _NtUserShowWindow while mw4-runtime
 * retains D3DMetal/IRCompiler/MetalFX/VRAM/Direct Scanout/CDN DNS hooks. */
static int bo6_ca_owns_overlapping_hooks(void)
{
    if (env_is_zero("BO6_CROSSARCH_NOP")) return 0;
    if (env_is_one("SIL_BO6_CA_ACTIVE")) return 1;
    atomic_int *active = (atomic_int *)dlsym(RTLD_DEFAULT, "g_bo6_ca_active");
    if (active && atomic_load_explicit(active, memory_order_acquire) != 0) return 1;
    if (is_bo6_ca_image_loaded() && bo6_exe_matches_process()) return 1;
    return 0;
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

    kern_return_t wkr = mach_vm_write(mach_task_self(), (mach_vm_address_t)addr,
                                      (vm_offset_t)bytes, (mach_msg_type_number_t)len);
    kern_return_t rkr = mach_vm_protect(mach_task_self(), pg, pgsz, FALSE,
                                        VM_PROT_READ | VM_PROT_EXECUTE);
    sys_icache_invalidate((void *)(uintptr_t)addr, len);

    if (rkr != KERN_SUCCESS) {
        fprintf(stderr,
                "[mw4-rt] FATAL: failed to restore RX protection at 0x%llx (kr=%d); aborting to prevent non-RX code execution\n",
                (unsigned long long)addr, (int)rkr);
        fflush(stderr);
        abort();
    }
    return (wkr == KERN_SUCCESS) ? 1 : 0;
}

static int macho_uuid_matches(const struct mach_header_64 *mh, const uint8_t expected[16])
{
    if (!mh || mh->magic != MH_MAGIC_64 || !expected) return 0;
    const uint8_t *p = (const uint8_t *)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)p;
        if (lc->cmdsize < sizeof(*lc)) break;
        if (lc->cmd == LC_UUID && lc->cmdsize >= sizeof(struct uuid_command)) {
            const struct uuid_command *uc = (const struct uuid_command *)p;
            return (memcmp(uc->uuid, expected, 16) == 0) ? 1 : 0;
        }
        p += lc->cmdsize;
    }
    return 0;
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

__attribute__((visibility("default")))
int mw4_rt_verify_words5(const uint32_t got[5], const uint32_t expected[5])
{
    return (memcmp(got, expected, 20) == 0) ? 1 : 0;
}

__attribute__((visibility("default")))
int mw4_rt_verify_words6(const uint32_t got[6], const uint32_t expected[6])
{
    return (memcmp(got, expected, 24) == 0) ? 1 : 0;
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
        if (g_mw4_rt_ir_enable_yield >= 0 &&
            atomic_load_explicit(&g_mw4_rt_ir_yield_verified, memory_order_relaxed)) {
            mw4_ir_enable_yield_fn fn_yld =
                atomic_load_explicit(&g_mw4_rt_ir_yield_fn, memory_order_acquire);
            if (fn_yld != NULL) {
                if (g_mw4_rt_ir_enable_yield == 0) {
                    fn_yld(ir_compiler, false, 0U, 0U, 0U);
                } else {
                    uint8_t cur_mode = *((uint8_t *)ir_compiler + IR_COMPILER_YIELD_MODE_OFFSET);
                    if (cur_mode != 0U) {
                        uint16_t cur_arg3 = 0U, cur_arg4 = 0U;
                        memcpy(&cur_arg3, (uint8_t *)ir_compiler + IR_COMPILER_YIELD_ARG3_OFFSET, sizeof(cur_arg3));
                        memcpy(&cur_arg4, (uint8_t *)ir_compiler + IR_COMPILER_YIELD_ARG4_OFFSET, sizeof(cur_arg4));
                        fn_yld(ir_compiler, true, cur_mode, cur_arg3, cur_arg4);
                    } else {
                        /* Apple D3DMetal default yield tuple for Apple9/Apple10: (true, mode=3, 0x80, 0x800) */
                        fn_yld(ir_compiler, true, 3U, 0x80U, 0x800U);
                    }
                }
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
        if (g_mw4_rt_ir_lod_bias >= 0 &&
            atomic_load_explicit(&g_mw4_rt_ir_nan_verified, memory_order_relaxed)) {
            uint8_t want_lb = (uint8_t)g_mw4_rt_ir_lod_bias;
            uint8_t *lb_byte = (uint8_t *)ir_compiler + IR_COMPILER_LOD_BIAS_OFFSET;
            if (*lb_byte != want_lb) {
                *lb_byte = want_lb;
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
        if (g_mw4_rt_compat_set_mask != 0U &&
            stage >= 1U && stage <= 8U &&
            ((g_mw4_rt_compat_stage_mask & (1U << stage)) != 0U)) {
            if (atomic_load_explicit(&g_mw4_rt_ir_nan_verified, memory_order_relaxed)) {
                if (g_mw4_rt_compat_set_mask & 0x008U) {
                    *((uint8_t *)ir_compiler + IR_COMPILER_LOD_BIAS_OFFSET) = 1U;
                }
                if (g_mw4_rt_compat_set_mask & 0x020U) {
                    *((uint8_t *)ir_compiler + IR_COMPILER_SAMPLE_NAN_OFFSET) = 1U;
                }
            }
            if (atomic_load_explicit(&g_mw4_rt_ir_compat_tail_verified, memory_order_relaxed)) {
                if (g_mw4_rt_compat_set_mask & 0x080U) {
                    *((uint8_t *)ir_compiler + IR_COMPILER_COMPAT_BIT7_OFFSET) = 1U;
                }
                if (g_mw4_rt_compat_set_mask & 0x100U) {
                    *((uint8_t *)ir_compiler + IR_COMPILER_COMPAT_BIT8_OFFSET) = 1U;
                }
                if (g_mw4_rt_compat_set_mask & 0x200U) {
                    *((uint8_t *)ir_compiler + IR_COMPILER_COMPAT_BIT9_OFFSET) = 1U;
                }
                if (g_mw4_rt_compat_set_mask & 0x400U) {
                    *((uint8_t *)ir_compiler + IR_COMPILER_COMPAT_BIT10_OFFSET) = 1U;
                }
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
    if (g_mw4_rt_ir_enable_yield >= 0 &&
        atomic_load_explicit(&g_mw4_rt_ir_yield_verified, memory_order_acquire)) {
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

    if (!atomic_load_explicit(&g_mw4_rt_ir_yield_verified, memory_order_acquire)) {
        uint64_t p_yld = find_macho_sym(mh, slide,
                "__Z21IRCompilerEnableYieldP10IRCompilerb17DXIL2AIRYieldModett");
        if (p_yld) {
            uint32_t yld_got[5] = {0};
            if (safe_read(p_yld, yld_got, sizeof(yld_got)) &&
                mw4_rt_verify_words5(yld_got, kExpectedIREnableYield)) {
                atomic_store_explicit(&g_mw4_rt_ir_yield_fn,
                                      (mw4_ir_enable_yield_fn)(uintptr_t)p_yld,
                                      memory_order_release);
                atomic_store_explicit(&g_mw4_rt_ir_yield_verified, 1, memory_order_release);
            } else if (g_mw4_rt_ir_enable_yield >= 0) {
                fprintf(stderr, "[mw4-rt] fail-closed: libmetalirconverter IRCompilerEnableYield mismatch\n");
                fflush(stderr);
            }
        } else if (g_mw4_rt_ir_enable_yield >= 0) {
            fprintf(stderr, "[mw4-rt] fail-closed: libmetalirconverter IRCompilerEnableYield missing\n");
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
    char extra[256];
    size_t pos = 0;
    extra[0] = '\0';
    if (g_mw4_rt_sample_nan_active &&
        atomic_load_explicit(&g_mw4_rt_ir_nan_verified, memory_order_relaxed)) {
        pos += (size_t)snprintf(extra + pos, sizeof(extra) - pos, " +snm=0x%03x", g_mw4_rt_sample_nan_mask);
    }
    if (g_mw4_rt_ir_lod_bias >= 0 &&
        atomic_load_explicit(&g_mw4_rt_ir_nan_verified, memory_order_relaxed) &&
        pos < sizeof(extra)) {
        int n = snprintf(extra + pos, sizeof(extra) - pos, " +lb=%d", g_mw4_rt_ir_lod_bias);
        if (n > 0) pos += (size_t)n < (sizeof(extra) - pos) ? (size_t)n : (sizeof(extra) - pos - 1);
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
    if (g_mw4_rt_ir_enable_yield >= 0 &&
        atomic_load_explicit(&g_mw4_rt_ir_yield_verified, memory_order_relaxed) &&
        pos < sizeof(extra)) {
        int n = snprintf(extra + pos, sizeof(extra) - pos, " +yld=%d", g_mw4_rt_ir_enable_yield);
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
        int n;
        if (g_mw4_rt_compat_stage_mask != SIL_BC_STAGE_MASK_ALL) {
            n = snprintf(extra + pos, sizeof(extra) - pos, " +cm=0x%x@0x%03x",
                         g_mw4_rt_compat_clear_mask, g_mw4_rt_compat_stage_mask);
        } else {
            n = snprintf(extra + pos, sizeof(extra) - pos, " +cm=0x%x", g_mw4_rt_compat_clear_mask);
        }
        if (n > 0) pos += (size_t)n < (sizeof(extra) - pos) ? (size_t)n : (sizeof(extra) - pos - 1);
    }
    if (g_mw4_rt_compat_set_mask != 0U &&
        (atomic_load_explicit(&g_mw4_rt_ir_nan_verified, memory_order_relaxed) ||
         atomic_load_explicit(&g_mw4_rt_ir_compat_tail_verified, memory_order_relaxed)) &&
        pos < sizeof(extra)) {
        if (g_mw4_rt_compat_stage_mask != SIL_BC_STAGE_MASK_ALL) {
            (void)snprintf(extra + pos, sizeof(extra) - pos, " +cms=0x%x@0x%03x",
                           g_mw4_rt_compat_set_mask, g_mw4_rt_compat_stage_mask);
        } else {
            (void)snprintf(extra + pos, sizeof(extra) - pos, " +cms=0x%x", g_mw4_rt_compat_set_mask);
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
    if (bo6_ca_owns_overlapping_hooks()) return;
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
    if (bo6_ca_owns_overlapping_hooks()) return;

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

    void *(*msg0)(void *, void *)                    = (void *(*)(void *, void *))fn_msg;
    void (*msg_void)(void *, void *)                 = (void (*)(void *, void *))fn_msg;
    void (*msg_bool)(void *, void *, signed char)    = (void (*)(void *, void *, signed char))fn_msg;
    void (*msg_ulong)(void *, void *, unsigned long) = (void (*)(void *, void *, unsigned long))fn_msg;
    signed char (*msg_resp)(void *, void *, void *)  = (signed char (*)(void *, void *, void *))fn_msg;

    void *nsapp_cls = fn_get_class("NSApplication");
    if (nsapp_cls) {
        void *nsapp = msg0(nsapp_cls, fn_sel("sharedApplication"));
        if (nsapp) {
            void *sel_act = fn_sel("activate");
            if (msg_resp(nsapp, fn_sel("respondsToSelector:"), sel_act)) {
                /* macOS 14-27.3 Cooperative Activation ([NSApp activate]) */
                msg_void(nsapp, sel_act);
                return;
            }
            msg_bool(nsapp, fn_sel("activateIgnoringOtherApps:"), (signed char)1);
        }
    }

    /* Fallback for pre-macOS 14 when [NSApp activate] is unavailable */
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
    if (bo6_ca_owns_overlapping_hooks()) return;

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
 * Hook 5: Dynamic DXGI / NVAPI VRAM Budget Cap (Pressure-Adaptive)
 * ========================================================================= */

#define MW4_DXGI_ADAPTER_DEDICATED_OFF   0x1c0ULL
#define MW4_DXGI_ADAPTER_SHARED_OFF      0x1d0ULL
#define MW4_VRAM_BUDGET_MIN_MB           2048ULL
#define MW4_VRAM_BUDGET_MAX_MB           131072ULL
#define MW4_VRAM_SHARED_MIN_MB           512ULL
#define MW4_VRAM_SHARED_MAX_MB           65536ULL
#define MW4_VRAM_PRESSURE_CACHE_NS       500000000ULL /* 500 ms */

static const char *kDxgiQueryVramSym =
    "__ZN11DXGIAdapter20QueryVideoMemoryInfoEj25DXGI_MEMORY_SEGMENT_GROUPP28DXGI_QUERY_VIDEO_MEMORY_INFO";
static const char *kDxgiCtorC1Sym =
    "__ZN11DXGIAdapterC1EP11DXGIFactoryPU19objcproto9MTLDevice11objc_object";
static const char *kDxgiCtorC2Sym =
    "__ZN11DXGIAdapterC2EP11DXGIFactoryPU19objcproto9MTLDevice11objc_object";
static const char *kNvapiVidmemSym =
    "__ZN5nvapi33NvAPI_D3D12_QueryCpuVisibleVidmemEP12ID3D12DevicePyS2_";

static const uint32_t kExpectedDxgiQvmiPrologue[6] = {
    0xf81c0ff2U, /* str x18, [sp, #-0x40]! */
    0xa90157f6U, /* stp x22, x21, [sp, #0x10] */
    0xa9024ff4U, /* stp x20, x19, [sp, #0x20] */
    0xa9037bfdU, /* stp x29, x30, [sp, #0x30] */
    0xaa0003f5U, /* mov x21, x0 */
    0x52800ae0U  /* mov w0, #0x57 */
};

/* Verifies DXGIAdapter DedicatedVideoMemory (+0x1c0) & SharedSystemMemory (+0x1d0) offsets */
static const uint32_t kExpectedDxgiQvmiLayout[5] = {
    0x7100005fU, /* cmp  w2, #0x0 */
    0x52803a08U, /* mov  w8, #0x1d0 */
    0x52803809U, /* mov  w9, #0x1c0 */
    0x9a880128U, /* csel x8, x9, x8, eq */
    0xf8686ab6U  /* ldr  x22, [x21, x8] */
};

static const uint32_t kExpectedDxgiCtorC1Prologue[6] = {
    0xd10203ffU, /* sub sp, sp, #0x80 */
    0xa9026ffcU, /* stp x28, x27, [sp, #0x20] */
    0xa90367faU, /* stp x26, x25, [sp, #0x30] */
    0xa9045ff8U, /* stp x24, x23, [sp, #0x40] */
    0xa90557f6U, /* stp x22, x21, [sp, #0x50] */
    0xa9064ff4U  /* stp x20, x19, [sp, #0x60] */
};

static const uint32_t kExpectedDxgiCtorC2Prologue[6] = {
    0xd101c3ffU, /* sub sp, sp, #0x70 */
    0xa90267faU, /* stp x26, x25, [sp, #0x20] */
    0xa9035ff8U, /* stp x24, x23, [sp, #0x30] */
    0xa90457f6U, /* stp x22, x21, [sp, #0x40] */
    0xa9054ff4U, /* stp x20, x19, [sp, #0x50] */
    0xa9067bfdU  /* stp x29, x30, [sp, #0x60] */
};

static const uint32_t kExpectedNvapiVidmemPrologue[6] = {
    0xd10143ffU, /* sub sp, sp, #0x50 */
    0xf9000bf2U, /* str x18, [sp, #0x10] */
    0xa90257f6U, /* stp x22, x21, [sp, #0x20] */
    0xa9034ff4U, /* stp x20, x19, [sp, #0x30] */
    0xa9047bfdU, /* stp x29, x30, [sp, #0x40] */
    0xb4000260U  /* cbz x0, +0x4c */
};

static atomic_uint_fast64_t g_vram_pressure_last_ns = 0;
static atomic_int           g_vram_pressure_cached  = 1; /* 1=NORMAL, 2=WARN, 4=CRITICAL */

static uint64_t parse_u64_range_str(const char *s, uint64_t min_val, uint64_t max_val)
{
    if (!s) return 0;
    while (*s == ' ' || *s == '\t') s++;
    if (*s < '0' || *s > '9') return 0;
    char *end = NULL;
    unsigned long long v = strtoull(s, &end, 10);
    if (!end || end == s) return 0;
    while (*end == ' ' || *end == '\t') end++;
    if (*end != '\0') return 0;
    if ((uint64_t)v < min_val || (uint64_t)v > max_val) return 0;
    return (uint64_t)v;
}

static int mw4_rt_vm_pressure_level(void)
{
    int ov = atomic_load_explicit(&g_mw4_rt_vram_pressure_override, memory_order_relaxed);
    if (ov >= 0) return ov;

    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    uint64_t last = atomic_load_explicit(&g_vram_pressure_last_ns, memory_order_relaxed);
    if (last != 0 && now >= last && (now - last) < MW4_VRAM_PRESSURE_CACHE_NS) {
        return atomic_load_explicit(&g_vram_pressure_cached, memory_order_relaxed);
    }

    int level = 1;
    size_t sz = sizeof(level);
    if (sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &sz, NULL, 0) != 0) {
        level = 1;
    }
    atomic_store_explicit(&g_vram_pressure_cached, level, memory_order_relaxed);
    atomic_store_explicit(&g_vram_pressure_last_ns, now, memory_order_relaxed);
    return level;
}

static uint64_t mw4_rt_effective_vram_cap_bytes(void)
{
    uint64_t base = g_mw4_rt_vram_budget_bytes;
    if (base == 0) return 0;

    int lvl = mw4_rt_vm_pressure_level();
    uint64_t eff = base;
    if (lvl >= 4) {
        eff = (base * 3ULL) / 4ULL;   /* CRITICAL: -25% */
    } else if (lvl >= 2) {
        eff = (base * 17ULL) / 20ULL; /* WARN: -15% */
    }

    uint64_t floor_bytes = (base * 3ULL) / 5ULL; /* >= 60% of base cap */
    if (floor_bytes < (1024ULL << 20)) floor_bytes = (1024ULL << 20);
    if (eff < floor_bytes) eff = floor_bytes;
    return eff;
}

__attribute__((visibility("default")))
void *mw4_rt_clamp_dxgi_adapter(void *adapter)
{
    if (!adapter || g_mw4_rt_vram_budget_bytes == 0) return adapter;

    uint64_t *p_ded = (uint64_t *)((uint8_t *)adapter + MW4_DXGI_ADAPTER_DEDICATED_OFF);
    uint64_t *p_shr = (uint64_t *)((uint8_t *)adapter + MW4_DXGI_ADAPTER_SHARED_OFF);
    uint64_t ded = *p_ded;
    uint64_t shr = *p_shr;

    /* Sanity bounds (256 MiB .. 4 TiB) ensure we never clobber shifted layouts */
    if (ded >= (256ULL << 20) && ded <= (4096ULL << 30)) {
        if (ded > g_mw4_rt_vram_budget_bytes) {
            *p_ded = g_mw4_rt_vram_budget_bytes;
        }
    }
    if (g_mw4_rt_vram_shared_bytes > 0 &&
        shr >= (256ULL << 20) && shr <= (4096ULL << 30)) {
        if (shr > g_mw4_rt_vram_shared_bytes) {
            *p_shr = g_mw4_rt_vram_shared_bytes;
        }
    }
    return adapter;
}

__attribute__((visibility("default")))
int32_t mw4_rt_post_query_vram(void *adapter, uint32_t group, mw4_dxgi_vram_info_t *info, int32_t hr)
{
    (void)adapter;
    if (hr != 0 || !info || g_mw4_rt_vram_budget_bytes == 0) return hr;

    if (group == 0U) { /* DXGI_MEMORY_SEGMENT_GROUP_LOCAL */
        uint64_t cap = mw4_rt_effective_vram_cap_bytes();
        if (cap > 0 && info->budget > cap) {
            info->budget = cap;
        }
        uint64_t half = info->budget >> 1;
        if (info->available_for_reservation > half) {
            info->available_for_reservation = half;
        }
    } else if (group == 1U) { /* DXGI_MEMORY_SEGMENT_GROUP_NON_LOCAL */
        uint64_t scap = g_mw4_rt_vram_shared_bytes;
        if (scap > 0 && info->budget > scap) {
            info->budget = scap;
        }
        uint64_t half = info->budget >> 1;
        if (info->available_for_reservation > half) {
            info->available_for_reservation = half;
        }
    }
    return hr;
}

__attribute__((visibility("default")))
int32_t mw4_rt_post_nvapi_vidmem(uint64_t *p_total, uint64_t *p_free, int32_t rc)
{
    if (rc != 0 || g_mw4_rt_vram_budget_bytes == 0) return rc;

    uint64_t cap = mw4_rt_effective_vram_cap_bytes();
    if (cap == 0) return rc;

    uint64_t orig_total = p_total ? *p_total : 0;
    uint64_t orig_free  = p_free  ? *p_free  : 0;
    uint64_t used = (p_total && p_free && orig_total >= orig_free) ? (orig_total - orig_free) : 0;

    if (p_total && *p_total > cap) {
        *p_total = cap;
    }
    if (p_free) {
        if (p_total) {
            uint64_t new_total = *p_total;
            *p_free = (new_total > used) ? (new_total - used) : 0;
        } else if (*p_free > cap) {
            *p_free = cap;
        }
    }
    return rc;
}

static int preflight_static_detour6(uint64_t p_fn, const uint32_t expected[6])
{
    uint32_t got[6] = {0};
    if (!p_fn || !safe_read(p_fn, got, sizeof(got))) return 0;
    return (memcmp(got, expected, sizeof(got)) == 0) ? 1 : 0;
}

static int rollback_static_detour6(uint64_t p_fn, const uint32_t original[6], uint64_t *out_resume)
{
    int ok = 0;
    if (p_fn && original) {
        ok = patch_exec_bytes(p_fn, (const uint8_t *)original, 16);
    }
    if (out_resume) {
        *out_resume = 0;
        atomic_thread_fence(memory_order_release);
    }
    return ok;
}

static int install_static_detour6(uint64_t p_fn, const uint32_t expected[6],
                                  void (*tramp)(void), uint64_t *out_resume)
{
    if (!preflight_static_detour6(p_fn, expected)) return 0;

    *out_resume = p_fn + 16ULL;
    atomic_thread_fence(memory_order_release);

    uint32_t detour[4];
    uint64_t target = (uint64_t)(uintptr_t)tramp;
    detour[0] = 0x58000050U; /* ldr x16, .+8 */
    detour[1] = 0xD61F0200U; /* br  x16 */
    memcpy(&detour[2], &target, sizeof(target));

    if (!patch_exec_bytes(p_fn, (const uint8_t *)detour, sizeof(detour))) {
        *out_resume = 0;
        return 0;
    }
    return 1;
}

static void try_hook_d3dmetal_vram_budget(const struct mach_header_64 *mh, intptr_t slide)
{
    if (g_mw4_rt_vram_budget_bytes == 0 ||
        atomic_load_explicit(&g_mw4_rt_vram_cap_patched, memory_order_acquire)) {
        return;
    }

    uint64_t p_qvmi = find_macho_sym(mh, slide, kDxgiQueryVramSym);
    if (!p_qvmi) return;

    /* Self-verify both QueryVideoMemoryInfo prologue AND +0x1c0/+0x1d0 layout
       before touching QueryVideoMemoryInfo or DXGIAdapter constructors. */
    uint32_t layout[5] = {0};
    if (!safe_read(p_qvmi + 0x44ULL, layout, sizeof(layout)) ||
        memcmp(layout, kExpectedDxgiQvmiLayout, sizeof(layout)) != 0) {
        if (g_verbose) {
            fprintf(stderr, "[mw4-rt] fail-closed: DXGIAdapter QueryVideoMemoryInfo layout mismatch\n");
            fflush(stderr);
        }
        return;
    }

    if (!install_static_detour6(p_qvmi, kExpectedDxgiQvmiPrologue,
                                mw4_rt_dxgi_query_vram_tramp,
                                &g_mw4_rt_dxgi_qvmi_resume)) {
        if (g_verbose) {
            fprintf(stderr, "[mw4-rt] fail-closed: DXGIAdapter QueryVideoMemoryInfo prologue mismatch\n");
            fflush(stderr);
        }
        return;
    }

    /* Patch DXGIAdapter C1/C2 constructors so GetDesc/1/2/3 & unpackers report
       the exact same capped DedicatedVideoMemory / SharedSystemMemory. */
    uint64_t p_c1 = find_macho_sym(mh, slide, kDxgiCtorC1Sym);
    uint64_t p_c2 = find_macho_sym(mh, slide, kDxgiCtorC2Sym);
    int c1_ok = install_static_detour6(p_c1, kExpectedDxgiCtorC1Prologue,
                                       mw4_rt_dxgi_ctor_c1_tramp,
                                       &g_mw4_rt_dxgi_c1_resume);
    int c2_ok = install_static_detour6(p_c2, kExpectedDxgiCtorC2Prologue,
                                       mw4_rt_dxgi_ctor_c2_tramp,
                                       &g_mw4_rt_dxgi_c2_resume);

    /* Optional fail-closed NVAPI parity hook */
    uint64_t p_nvapi = find_macho_sym(mh, slide, kNvapiVidmemSym);
    int nvapi_ok = install_static_detour6(p_nvapi, kExpectedNvapiVidmemPrologue,
                                          mw4_rt_nvapi_vidmem_tramp,
                                          &g_mw4_rt_nvapi_vidmem_resume);
    if (nvapi_ok) {
        atomic_store_explicit(&g_mw4_rt_nvapi_vidmem_patched, 1, memory_order_release);
    }

    atomic_store_explicit(&g_mw4_rt_vram_cap_patched, 1, memory_order_release);
    fprintf(stderr,
            "[mw4-rt] capped DXGI VRAM budget -> %llu MiB dedicated / %llu MiB shared (pressure-adaptive%s%s)\n",
            (unsigned long long)(g_mw4_rt_vram_budget_bytes >> 20),
            (unsigned long long)(g_mw4_rt_vram_shared_bytes >> 20),
            (c1_ok || c2_ok) ? ", desc" : "",
            nvapi_ok ? ", nvapi" : "");
    fflush(stderr);
}

/* =========================================================================
 * Hook 7: D3DMetal D3D12Device::CheckFeatureSupport Apple7-Apple9 Guard
 * ========================================================================= */

static const char *kCfsSym =
    "__ZN11D3D12Device19CheckFeatureSupportE13D3D12_FEATUREPvj";

static const uint32_t kExpectedCfsPrologue[6] = {
    0xaa0003e8U, /* mov  x8, x0 */
    0x52800ae0U, /* mov  w0, #0x57 */
    0x72b000e0U, /* movk w0, #0x8007, lsl #16 (E_INVALIDARG) */
    0xb4003402U, /* cbz  x2, 0x57f9c */
    0xd10183ffU, /* sub  sp, sp, #0x60 */
    0xf9001bf2U  /* str  x18, [sp, #0x30] */
};

/* Feature 18 (D3D12_FEATURE_D3D12_OPTIONS2) site at +0xb0 (0x579c0..0x579cc) */
static const uint32_t kExpectedCfsFeat18[4] = {
    0x7100207fU, /* cmp     w3, #0x8 */
    0x54002e41U, /* b.ne    0x57f8c */
    0x52800000U, /* mov     w0, #0x0 */
    0x0f000420U  /* movi.2s v0, #0x1 */
};

static pthread_once_t g_cfs_caps_once       = PTHREAD_ONCE_INIT;
static int            g_cfs_hw_depth_bounds = 1; /* fail-closed: treat as supported if unknown */
static int            g_cfs_hw_atomic64     = 1; /* fail-closed: treat as supported if unknown */

static void mw4_rt_cfs_probe_metal_once(void)
{
    typedef void *(*fn_mtl_default_dev)(void);
    typedef void *(*fn_sel_reg)(const char *);
    typedef uint8_t (*fn_msg_bool0)(void *, void *);
    typedef uint8_t (*fn_msg_resp)(void *, void *, void *);
    typedef void (*fn_msg_void0)(void *, void *);
    typedef void *(*fn_pool_push)(void);
    typedef void (*fn_pool_pop)(void *);

    fn_mtl_default_dev fn_create =
        (fn_mtl_default_dev)dlsym(RTLD_DEFAULT, "MTLCreateSystemDefaultDevice");
    fn_sel_reg fn_sel =
        (fn_sel_reg)dlsym(RTLD_DEFAULT, "sel_registerName");
    void *fn_msg = dlsym(RTLD_DEFAULT, "objc_msgSend");
    if (!fn_create || !fn_sel || !fn_msg) {
        return;
    }

    fn_pool_push pool_push = (fn_pool_push)dlsym(RTLD_DEFAULT, "objc_autoreleasePoolPush");
    fn_pool_pop  pool_pop  = (fn_pool_pop)dlsym(RTLD_DEFAULT, "objc_autoreleasePoolPop");
    void *pool = pool_push ? pool_push() : NULL;

    void *dev = fn_create();
    if (dev) {
        fn_msg_resp  msg_resp  = (fn_msg_resp)fn_msg;
        fn_msg_bool0 msg_bool0 = (fn_msg_bool0)fn_msg;
        fn_msg_void0 msg_void0 = (fn_msg_void0)fn_msg;

        void *sel_resp = fn_sel("respondsToSelector:");
        void *sel_db   = fn_sel("supportsDepthBoundsTesting");
        void *sel_a64  = fn_sel("supportsAtomicUlongVoidMinMax");
        if (sel_resp) {
            if (sel_db && msg_resp(dev, sel_resp, sel_db)) {
                g_cfs_hw_depth_bounds = msg_bool0(dev, sel_db) ? 1 : 0;
            }
            if (sel_a64 && msg_resp(dev, sel_resp, sel_a64)) {
                g_cfs_hw_atomic64 = msg_bool0(dev, sel_a64) ? 1 : 0;
            }
        }

        void *sel_rel = fn_sel("release");
        if (sel_rel) {
            msg_void0(dev, sel_rel);
        }
    }

    if (pool_pop && pool) {
        pool_pop(pool);
    }
}

static void mw4_rt_cfs_get_caps(int *out_depth_bounds, int *out_atomic64)
{
    int ov_db  = atomic_load_explicit(&g_mw4_rt_cap_depth_bounds_override, memory_order_relaxed);
    int ov_a64 = atomic_load_explicit(&g_mw4_rt_cap_atomic64_override, memory_order_relaxed);
    if (ov_db < 0 || ov_a64 < 0) {
        pthread_once(&g_cfs_caps_once, mw4_rt_cfs_probe_metal_once);
    }
    *out_depth_bounds = (ov_db >= 0) ? (ov_db != 0 ? 1 : 0) : g_cfs_hw_depth_bounds;
    *out_atomic64     = (ov_a64 >= 0) ? (ov_a64 != 0 ? 1 : 0) : g_cfs_hw_atomic64;
}

__attribute__((visibility("default")))
int32_t mw4_rt_post_check_feature_support(void *dev, uint32_t feat, void *data,
                                          uint32_t sz, int32_t hr)
{
    (void)dev;
    if (hr != 0 || data == NULL) {
        return hr;
    }
    if (feat != 18U && feat != 37U) {
        return hr;
    }

    int has_depth_bounds = 1;
    int has_atomic64 = 1;
    mw4_rt_cfs_get_caps(&has_depth_bounds, &has_atomic64);

    if (feat == 18U && sz >= 8U && !has_depth_bounds) {
        uint32_t zero = 0U;
        memcpy((uint8_t *)data, &zero, sizeof(zero));
    } else if (feat == 37U && sz >= 16U && !has_atomic64) {
        uint32_t zeros[2] = { 0U, 0U };
        memcpy((uint8_t *)data + 8U, zeros, sizeof(zeros));
    }
    return hr;
}

static void try_hook_d3dmetal_cfs(const struct mach_header_64 *mh, intptr_t slide)
{
    if (!g_cap_fix_enabled ||
        atomic_load_explicit(&g_mw4_rt_cfs_patched, memory_order_acquire)) {
        return;
    }

    uint64_t p_fn = find_macho_sym(mh, slide, kCfsSym);
    if (!p_fn) return;

    uint32_t f18[4] = {0};
    if (!safe_read(p_fn + 0xb0ULL, f18, sizeof(f18)) ||
        !mw4_rt_verify_words4(f18, kExpectedCfsFeat18)) {
        fprintf(stderr, "[mw4-rt] fail-closed: D3DMetal CheckFeatureSupport Feature 18 mismatch\n");
        fflush(stderr);
        return;
    }

    if (!install_static_detour6(p_fn, kExpectedCfsPrologue,
                                mw4_rt_cfs_tramp,
                                &g_mw4_rt_cfs_resume)) {
        fprintf(stderr, "[mw4-rt] fail-closed: D3DMetal CheckFeatureSupport prologue mismatch\n");
        fflush(stderr);
        return;
    }

    atomic_store_explicit(&g_mw4_rt_cfs_patched, 1, memory_order_release);

    int has_db = 1, has_a64 = 1;
    mw4_rt_cfs_get_caps(&has_db, &has_a64);
    const char *cap_desc = "native";
    if (!has_db && !has_a64) {
        cap_desc = "depthBounds=0 atomic64=0";
    } else if (!has_db) {
        cap_desc = "depthBounds=0";
    } else if (!has_a64) {
        cap_desc = "atomic64=0";
    }
    fprintf(stderr, "[mw4-rt] guarded D3D12Device::CheckFeatureSupport (%s)\n", cap_desc);
    fflush(stderr);
}

/* =========================================================================
 * Hook 8 (Fix A) & Hook 9 (Fix B): libmetalirconverter In-Process Shader Fixes
 * =========================================================================
 * Fix A (MW4_EFT_W3D_FIX / SIL_EFT_W3D_FIX, default 1):
 *   Strip !"early_fragment_tests" ONLY on fragment shaders that emit a
 *   Texture3D write (DXIL::ResourceKind::Texture3D == 4, e.g. e059_lightvol).
 * Fix B (MW4_FOG_SAN_FIX / SIL_FOG_SAN_FIX, default 1):
 *   In-process 5-class NaN/Inf sanitizer (SAN_FOG_COMP, SAN_VOL_ACCUM,
 *   SAN_VOL_SCATTER, SAN_SKY_FOG, SAN_DEFERRED_EFFECT) emitting strict ordered
 *   fcmp oge/ole + and + select clamps via libmetalirconverter's resident LLVM
 *   IR constructors before WriteAIRBitcodeToFile / DXIL2AIR::assemble.
 */

#define MW4_SAN_FOG_COMP         (1U << 0)
#define MW4_SAN_VOL_ACCUM        (1U << 1)
#define MW4_SAN_VOL_SCATTER      (1U << 2)
#define MW4_SAN_SKY_FOG          (1U << 3)
#define MW4_SAN_DEFERRED_EFFECT  (1U << 4)

/* Verified LLVM 13/14 (GPTK 4.0b4 libmetalirconverter.dylib) constants */
#define MW4_LLVM_VAL_FUNCTION     0x00U
#define MW4_LLVM_VAL_CONSTANT_FP  0x11U
#define MW4_LLVM_VAL_ARGUMENT     0x15U
#define MW4_LLVM_VAL_INST_BASE    0x1cU
#define MW4_LLVM_OP_RET           0x01U
#define MW4_LLVM_OP_FADD          0x0eU
#define MW4_LLVM_OP_FMUL          0x12U
#define MW4_LLVM_OP_FDIV          0x15U
#define MW4_LLVM_OP_AND           0x1cU
#define MW4_LLVM_OP_ALLOCA        0x1fU
#define MW4_LLVM_OP_LOAD          0x20U
#define MW4_LLVM_OP_STORE         0x21U
#define MW4_LLVM_OP_GEP           0x22U
#define MW4_LLVM_OP_BITCAST       0x31U
#define MW4_LLVM_OP_FCMP          0x36U
#define MW4_LLVM_OP_CALL          0x38U
#define MW4_LLVM_OP_EXTRACTVALUE  0x40U
#define MW4_LLVM_OP_INSERTVALUE   0x41U
#define MW4_LLVM_FCMP_OGE         3U
#define MW4_LLVM_FCMP_OLE         5U
#define MW4_LLVM_TY_FLOAT         2U
#define MW4_LLVM_TY_FIXED_VEC     18U
#define MW4_LLVM_MD_STRING_KIND   0U
#define MW4_LLVM_MD_TUPLE_KIND    4U

typedef struct {
    const char *data;
    size_t      len;
} mw4_llvm_strref_t;

typedef struct {
    uint64_t lhs[2];
    uint64_t rhs[2];
    uint8_t  lhs_kind;
    uint8_t  rhs_kind;
    uint8_t  pad[6];
} mw4_llvm_twine_t;

_Static_assert(offsetof(mw4_llvm_twine_t, lhs_kind) == 0x20, "LLVM Twine lhs_kind must be at +0x20");

typedef void *(*mw4_llvm_const_fp_get_fn)(void *ty, double val);
typedef void *(*mw4_llvm_cmp_create_fn)(uint32_t op, uint32_t pred, void *lhs, void *rhs,
                                        const mw4_llvm_twine_t *name, void *insert_before);
typedef void *(*mw4_llvm_binop_create_fn)(uint32_t op, void *lhs, void *rhs,
                                          const mw4_llvm_twine_t *name, void *insert_before);
typedef void *(*mw4_llvm_select_create_fn)(void *cond, void *tval, void *fval,
                                           const mw4_llvm_twine_t *name, void *insert_before,
                                           void *md_from);
typedef void  (*mw4_llvm_user_set_op_fn)(void *user, uint32_t idx, void *val);
typedef void  (*mw4_llvm_val_rauw_fn)(void *old_val, void *new_val);
typedef mw4_llvm_strref_t (*mw4_llvm_val_get_name_fn)(const void *val);
typedef bool  (*mw4_llvm_gv_is_decl_fn)(const void *gv);
typedef float (*mw4_llvm_apfloat_to_f32_fn)(const void *apfloat);
typedef void  (*mw4_llvm_inst_set_fast_fn)(void *inst, bool fast);
typedef void *(*mw4_llvm_mod_get_named_md_fn)(const void *mod, const mw4_llvm_twine_t *name);
typedef uint32_t (*mw4_llvm_nmd_num_ops_fn)(const void *nmd);
typedef void *(*mw4_llvm_nmd_get_op_fn)(const void *nmd, uint32_t idx);
typedef void  (*mw4_llvm_nmd_set_op_fn)(void *nmd, uint32_t idx, void *mdnode);
typedef void *(*mw4_llvm_mdtuple_get_impl_fn)(void *ctx, void *const *elems, size_t count,
                                              uint32_t storage_type, bool should_create);
typedef mw4_llvm_strref_t (*mw4_llvm_mdstring_get_str_fn)(const void *mdstr);

static struct {
    mw4_llvm_const_fp_get_fn     const_fp_get;
    mw4_llvm_cmp_create_fn       cmp_create;
    mw4_llvm_binop_create_fn     binop_create;
    mw4_llvm_select_create_fn    select_create;
    mw4_llvm_user_set_op_fn      user_set_op;
    mw4_llvm_val_rauw_fn         val_rauw;
    mw4_llvm_val_get_name_fn     val_get_name;
    mw4_llvm_gv_is_decl_fn       gv_is_decl;
    mw4_llvm_apfloat_to_f32_fn   apfloat_to_f32;
    mw4_llvm_inst_set_fast_fn    inst_set_fast;
    mw4_llvm_mod_get_named_md_fn mod_get_named_md;
    mw4_llvm_nmd_num_ops_fn      nmd_num_ops;
    mw4_llvm_nmd_get_op_fn       nmd_get_op;
    mw4_llvm_nmd_set_op_fn       nmd_set_op;
    mw4_llvm_mdtuple_get_impl_fn mdtuple_get_impl;
    mw4_llvm_mdstring_get_str_fn mdstring_get_str;
} g_llvm_api;

static atomic_int g_ir_fixes_installed = 0;

/* Per-thread conversion state (zero cross-thread races under concurrent compilation) */
static _Thread_local uint32_t g_tls_wrote_tex3d = 0;
static _Thread_local uint32_t g_tls_san_class   = 0;

static const char *kDxil2AirConvertSym =
    "__ZN8DXIL2AIR7convertERK24DXIL2AIRCompilerSettingsR18IRShaderReflectionP8ABLayoutS6_"
    "RKNSt3__16vectorINS7_12basic_stringIcNS7_11char_traitsIcEENS7_9allocatorIcEEEENSC_ISE_EEEE"
    "PNS7_10unique_ptrI7IRErrorNS7_14default_deleteISK_EEEE";
static const char *kDxil2AirC2Sym =
    "__ZN8DXIL2AIRC2ERK14ShaderBytecodeRK24DXIL2AIRCompilerSettings";
static const char *kTexWriteCoreSym =
    "__ZN10AIRBuilder21patchTextureWriteCoreEPN4llvm6MDNodeERNS0_11InstructionE"
    "RNSt3__112basic_stringIcNS5_11char_traitsIcEENS5_9allocatorIcEEEER12TexWriteInfo";
static const char *kAirBuilderConvertSym =
    "__ZN10AIRBuilder7convertEP8ABLayoutS1_RKNSt3__16vectorINS2_12basic_stringIcNS2_11"
    "char_traitsIcEENS2_9allocatorIcEEEENS7_IS9_EEEEPNS2_10unique_ptrI7IRErrorNS2_14"
    "default_deleteISF_EEEE";
static const char *kDxilAirBuilderC1Sym =
    "__ZN14DXILAIRBuilderC1ERN4llvm11LLVMContextEPNS0_6ModuleERK18AIRBuilderSettings";

static const uint32_t kExpectedDxil2AirConvertPrologue[6] = {
    0xa9ba6ffcU, /* stp x28, x27, [sp, #-0x60]! */
    0xa90167faU, /* stp x26, x25, [sp, #0x10] */
    0xa9025ff8U, /* stp x24, x23, [sp, #0x20] */
    0xa90357f6U, /* stp x22, x21, [sp, #0x30] */
    0xa9044ff4U, /* stp x20, x19, [sp, #0x40] */
    0xa9057bfdU  /* stp x29, x30, [sp, #0x50] */
};

static const uint32_t kExpectedTexWriteCorePrologue[6] = {
    0xd10603ffU, /* sub sp, sp, #0x180 */
    0xa9126ffcU, /* stp x28, x27, [sp, #0x120] */
    0xa91367faU, /* stp x26, x25, [sp, #0x130] */
    0xa9145ff8U, /* stp x24, x23, [sp, #0x140] */
    0xa91557f6U, /* stp x22, x21, [sp, #0x150] */
    0xa9164ff4U  /* stp x20, x19, [sp, #0x160] */
};

static const uint32_t kExpectedAirBuilderConvertPrologue[6] = {
    0x6db733edU, /* stp d13, d12, [sp, #-0x90]! */
    0x6d012bebU, /* stp d11, d10, [sp, #0x10] */
    0x6d0223e9U, /* stp d9,  d8,  [sp, #0x20] */
    0xa9036ffcU, /* stp x28, x27, [sp, #0x30] */
    0xa90467faU, /* stp x26, x25, [sp, #0x40] */
    0xa9055ff8U  /* stp x24, x23, [sp, #0x50] */
};

static inline mw4_llvm_twine_t mw4_twine_empty(void)
{
    mw4_llvm_twine_t t;
    memset(&t, 0, sizeof(t));
    t.lhs_kind = 1U;
    t.rhs_kind = 1U;
    return t;
}

static inline mw4_llvm_twine_t mw4_twine_cstr(const char *s)
{
    mw4_llvm_twine_t t;
    memset(&t, 0, sizeof(t));
    t.lhs[0]   = (uint64_t)(uintptr_t)s;
    t.lhs_kind = 3U;
    t.rhs_kind = 1U;
    return t;
}

static inline uint8_t mw4_llvm_val_subclass(const void *v)
{
    return *(const uint8_t *)((const uint8_t *)v + 0x10);
}

static inline void *mw4_llvm_val_type(const void *v)
{
    return *(void *const *)v;
}

static inline int mw4_llvm_type_is_f32_or_vec_f32(const void *ty)
{
    if (!ty) return 0;
    uint32_t id = *(const uint32_t *)((const uint8_t *)ty + 0x08) & 0xFFU;
    if (id == MW4_LLVM_TY_FLOAT) return 1;
    if (id == MW4_LLVM_TY_FIXED_VEC) {
        const void *elem = *(const void *const *)((const uint8_t *)ty + 0x18);
        if (elem) {
            uint32_t eid = *(const uint32_t *)((const uint8_t *)elem + 0x08) & 0xFFU;
            if (eid == MW4_LLVM_TY_FLOAT) return 1;
        }
    }
    return 0;
}

static inline int mw4_llvm_type_is_scalar_f32(const void *ty)
{
    if (!ty) return 0;
    return ((*(const uint32_t *)((const uint8_t *)ty + 0x08) & 0xFFU) == MW4_LLVM_TY_FLOAT) ? 1 : 0;
}

static inline int mw4_llvm_val_is_runtime(const void *v)
{
    if (!v) return 0;
    uint8_t sc = mw4_llvm_val_subclass(v);
    return (sc > MW4_LLVM_VAL_INST_BASE || sc == MW4_LLVM_VAL_ARGUMENT) ? 1 : 0;
}

static inline uint32_t mw4_llvm_user_num_ops(const void *u)
{
    return *(const uint32_t *)((const uint8_t *)u + 0x14) & 0x07FFFFFFU;
}

static inline int mw4_llvm_user_has_descriptor(const void *u)
{
    return ((*(const uint32_t *)((const uint8_t *)u + 0x14) & (1U << 31)) != 0U) ? 1 : 0;
}

static inline void *mw4_llvm_user_get_op(const void *u, uint32_t idx)
{
    uint32_t word = *(const uint32_t *)((const uint8_t *)u + 0x14);
    uint32_t nops = word & 0x07FFFFFFU;
    if (idx >= nops) return NULL;
    const uint8_t *base;
    if (word & (1U << 30)) {
        base = *(const uint8_t *const *)((const uint8_t *)u - 8ULL);
    } else {
        base = (const uint8_t *)u - (size_t)nops * 32ULL;
    }
    if (!base) return NULL;
    return *(void *const *)(base + (size_t)idx * 32ULL);
}

static inline void *mw4_llvm_call_get_callee(const void *call_inst)
{
    if (!call_inst || mw4_llvm_val_subclass(call_inst) != (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_CALL)) {
        return NULL;
    }
    if (mw4_llvm_user_has_descriptor(call_inst)) return NULL;
    uint32_t nops = mw4_llvm_user_num_ops(call_inst);
    if (nops == 0U) return NULL;
    void *callee = mw4_llvm_user_get_op(call_inst, nops - 1U);
    if (!callee || mw4_llvm_val_subclass(callee) != MW4_LLVM_VAL_FUNCTION) return NULL;
    return callee;
}

static inline int mw4_strref_starts_with(mw4_llvm_strref_t sr, const char *pfx)
{
    size_t plen = strlen(pfx);
    return (sr.data != NULL && sr.len >= plen && memcmp(sr.data, pfx, plen) == 0) ? 1 : 0;
}

static inline int mw4_strref_equals(mw4_llvm_strref_t sr, const char *s)
{
    size_t slen = strlen(s);
    return (sr.data != NULL && sr.len == slen && memcmp(sr.data, s, slen) == 0) ? 1 : 0;
}

static int mw4_llvm_try_const_f32(const void *v, float *out_val)
{
    if (!v || mw4_llvm_val_subclass(v) != MW4_LLVM_VAL_CONSTANT_FP) return 0;
    if (!mw4_llvm_type_is_scalar_f32(mw4_llvm_val_type(v))) return 0;
    if (!g_llvm_api.apfloat_to_f32) return 0;
    *out_val = g_llvm_api.apfloat_to_f32((const uint8_t *)v + 0x18);
    return 1;
}

/* Classify incoming DXBC/DXIL bytecode into Fix B sanitizer bitmask (exported for unit tests). */
__attribute__((visibility("default")))
uint32_t mw4_rt_classify_shader_bytes(const uint8_t *buf, size_t len)
{
    if (!buf || len < 32) return 0U;
    uint32_t cls = 0U;

    if (memmem(buf, len, "cs_deferred_effect_lighting_", 28) != NULL) {
        cls |= MW4_SAN_DEFERRED_EFFECT;
    } else if (memmem(buf, len, "GetFogCircleDistance", 20) != NULL &&
               memmem(buf, len, "GetFog@@", 8) != NULL) {
        cls |= MW4_SAN_FOG_COMP;
    }

    if (memmem(buf, len, "cs_volumetric_forwardplus_accumulate", 36) != NULL) {
        cls |= MW4_SAN_VOL_ACCUM;
    }
    if (memmem(buf, len, "cs_volumetric_forwardplus_scatter", 33) != NULL) {
        cls |= MW4_SAN_VOL_SCATTER;
    }
    if (memmem(buf, len, "cs_fog_raymarching_", 19) != NULL ||
        memmem(buf, len, "cs_moment_fog_", 14) != NULL ||
        (len < 16384U && memmem(buf, len, "cs_lowpass", 10) != NULL)) {
        cls |= MW4_SAN_SKY_FOG;
    }
    return cls;
}

__attribute__((visibility("default")))
uint64_t mw4_rt_dxil2air_convert_enter(void *dxil2air)
{
    uint64_t prev = ((uint64_t)g_tls_wrote_tex3d << 32) | (uint64_t)g_tls_san_class;
    g_tls_wrote_tex3d = 0U;
    g_tls_san_class   = 0U;

    if (g_fog_san_enabled && dxil2air != NULL &&
        atomic_load_explicit(&g_mw4_rt_fog_san_patched, memory_order_relaxed)) {
        /* Prefer full DXBC container (+0xc0/+0xc8, includes ILDN shader names),
         * falling back to extracted DXIL bitcode (+0xd0/+0xd8) if absent. */
        const uint8_t *buf = *(const uint8_t *const *)((const uint8_t *)dxil2air + 0xc0);
        uint32_t len       = *(const uint32_t *)((const uint8_t *)dxil2air + 0xc8);
        if (!buf || len < 32U || len > (64U << 20)) {
            buf = *(const uint8_t *const *)((const uint8_t *)dxil2air + 0xd0);
            len = *(const uint32_t *)((const uint8_t *)dxil2air + 0xd8);
        }
        if (buf && len >= 32U && len <= (64U << 20)) {
            g_tls_san_class = mw4_rt_classify_shader_bytes(buf, (size_t)len);
        }
    }
    return prev;
}

__attribute__((visibility("default")))
void mw4_rt_dxil2air_convert_exit(uint64_t prev_state)
{
    g_tls_san_class   = (uint32_t)(prev_state & 0xFFFFFFFFULL);
    g_tls_wrote_tex3d = (uint32_t)(prev_state >> 32);
}

__attribute__((visibility("default")))
void mw4_rt_mark_wrote_tex3d_c(void)
{
    g_tls_wrote_tex3d = 1U;
}

/* Emit strict ordered [lo, hi] -> fb clamp before insert_before (works on scalar f32 and <N x f32>). */
static void *mw4_emit_clamp_finite(void *val, double lo, double hi, double fb,
                                   void *insert_before,
                                   void **out_cmp_lo, void **out_cmp_hi)
{
    if (!val || !insert_before) return val;
    void *ty = mw4_llvm_val_type(val);
    if (!mw4_llvm_type_is_f32_or_vec_f32(ty)) return val;

    mw4_llvm_twine_t empty = mw4_twine_empty();
    void *c_lo = g_llvm_api.const_fp_get(ty, lo);
    void *c_hi = g_llvm_api.const_fp_get(ty, hi);
    void *c_fb = g_llvm_api.const_fp_get(ty, fb);
    if (!c_lo || !c_hi || !c_fb) return val;

    void *cmp_lo = g_llvm_api.cmp_create(MW4_LLVM_OP_FCMP, MW4_LLVM_FCMP_OGE,
                                         val, c_lo, &empty, insert_before);
    void *cmp_hi = g_llvm_api.cmp_create(MW4_LLVM_OP_FCMP, MW4_LLVM_FCMP_OLE,
                                         val, c_hi, &empty, insert_before);
    if (!cmp_lo || !cmp_hi) return val;

    /* Ensure zero fast-math flags so ordered NaN/Inf comparisons are never folded away. */
    g_llvm_api.inst_set_fast(cmp_lo, false);
    g_llvm_api.inst_set_fast(cmp_hi, false);

    void *ok = g_llvm_api.binop_create(MW4_LLVM_OP_AND, cmp_lo, cmp_hi, &empty, insert_before);
    if (!ok) return val;

    void *sel = g_llvm_api.select_create(ok, val, c_fb, &empty, insert_before, NULL);
    if (!sel) return val;
    g_llvm_api.inst_set_fast(sel, false);

    if (out_cmp_lo) *out_cmp_lo = cmp_lo;
    if (out_cmp_hi) *out_cmp_hi = cmp_hi;
    return sel;
}

static int mw4_clamp_input_op(void *inst, uint32_t op_idx, double lo, double hi, double fb)
{
    void *val = mw4_llvm_user_get_op(inst, op_idx);
    if (!val || !mw4_llvm_val_is_runtime(val)) return 0;
    if (!mw4_llvm_type_is_f32_or_vec_f32(mw4_llvm_val_type(val))) return 0;
    void *clamped = mw4_emit_clamp_finite(val, lo, hi, fb, inst, NULL, NULL);
    if (clamped == val) return 0;
    g_llvm_api.user_set_op(inst, op_idx, clamped);
    return 1;
}

static int mw4_clamp_inst_output(void *inst, void *next_inst, double lo, double hi, double fb)
{
    if (!inst || !next_inst) return 0;
    if (!mw4_llvm_type_is_f32_or_vec_f32(mw4_llvm_val_type(inst))) return 0;

    void *cmp_lo = NULL;
    void *cmp_hi = NULL;
    void *sel = mw4_emit_clamp_finite(inst, lo, hi, fb, next_inst, &cmp_lo, &cmp_hi);
    if (sel == inst || !cmp_lo || !cmp_hi) return 0;

    g_llvm_api.val_rauw(inst, sel);
    g_llvm_api.user_set_op(cmp_lo, 0U, inst);
    g_llvm_api.user_set_op(cmp_hi, 0U, inst);
    g_llvm_api.user_set_op(sel, 1U, inst);
    return 1;
}

static int mw4_is_air_saturate_name(mw4_llvm_strref_t nm)
{
    return mw4_strref_starts_with(nm, "air.fast_saturate.") ||
           mw4_strref_starts_with(nm, "air.saturate.");
}

static int mw4_is_air_fmax_name(mw4_llvm_strref_t nm)
{
    return mw4_strref_starts_with(nm, "air.fast_fmax.") ||
           mw4_strref_starts_with(nm, "air.fmax.");
}

static int mw4_is_air_math_clamp_name(mw4_llvm_strref_t nm)
{
    return mw4_strref_starts_with(nm, "air.fast_sqrt.") ||
           mw4_strref_starts_with(nm, "air.sqrt.") ||
           mw4_strref_starts_with(nm, "air.fast_rsqrt.") ||
           mw4_strref_starts_with(nm, "air.rsqrt.") ||
           mw4_strref_starts_with(nm, "air.fast_log") ||
           mw4_strref_starts_with(nm, "air.log") ||
           mw4_strref_starts_with(nm, "air.fast_acos.") ||
           mw4_strref_starts_with(nm, "air.acos.");
}

static int mw4_is_air_tex_read_or_sample_name(mw4_llvm_strref_t nm)
{
    return mw4_strref_starts_with(nm, "air.read_texture_") ||
           mw4_strref_starts_with(nm, "air.sample_texture_");
}

static int mw4_is_air_tex_write_name(mw4_llvm_strref_t nm)
{
    return mw4_strref_starts_with(nm, "air.write_texture_");
}

static int mw4_clamp_tex_write_call(void *call_inst, double lo, double hi, double fb)
{
    if (mw4_llvm_user_has_descriptor(call_inst)) return 0;
    uint32_t nops = mw4_llvm_user_num_ops(call_inst);
    if (nops < 3U) return 0;
    uint32_t nargs = nops - 1U;
    /* Find the float / <N x float> pixel value argument (arg 0 is texture ptr;
     * coords/slice are integer; skips integer UAV writes like .u.v4i32). */
    for (uint32_t a = 1U; a < nargs; a++) {
        void *arg = mw4_llvm_user_get_op(call_inst, a);
        if (arg && mw4_llvm_type_is_f32_or_vec_f32(mw4_llvm_val_type(arg))) {
            return mw4_clamp_input_op(call_inst, a, lo, hi, fb);
        }
    }
    return 0;
}

/* Exported for offline dominance regression tests: returns 1 iff every external
 * input (vt, rt, rs, vs for k=0..2) is non-NULL and strictly outside insts[0..11],
 * guaranteeing clamps inserted before insts[0] strictly dominate all uses. */
__attribute__((visibility("default")))
int mw4_rt_check_fog_merge_dominance(void *const insts[12], void *const inputs[12])
{
    if (!insts || !inputs) return 0;
    for (int m = 0; m < 12; m++) {
        void *v = inputs[m];
        if (!v) return 0;
        for (int j = 0; j < 12; j++) {
            if (v == insts[j]) return 0;
        }
    }
    return 1;
}

/* Match exact 12-instruction volumetric+raymarched fog merge block in e078_fog_comp:
 *   i0..i2: fmul vt[k], rt[k]
 *   i3..i5: fmul vt[k], rs[k]
 *   i6..i8: fadd vs[k], i3..i5
 *   i9..i11: call @air.(fast_)saturate.f32(i0..i2)
 * Returns number of clamps inserted (0 if pattern does not match at node0).
 * Sets *out_skip_to_node to node after i11 when matched. */
static uint32_t mw4_try_patch_fog_merge_block(void *node0, void *bb_sent, void **out_skip_to_node)
{
    void *nodes[12];
    void *insts[12];
    void *cur = node0;
    for (int k = 0; k < 12; k++) {
        if (!cur || cur == bb_sent) return 0U;
        nodes[k] = cur;
        insts[k] = (uint8_t *)cur - 0x18;
        cur = *(void **)((uint8_t *)cur + 0x08);
    }
    void *after11 = cur;

    for (int k = 0; k < 6; k++) {
        if (mw4_llvm_val_subclass(insts[k]) != (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_FMUL)) return 0U;
    }
    for (int k = 6; k < 9; k++) {
        if (mw4_llvm_val_subclass(insts[k]) != (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_FADD)) return 0U;
    }
    for (int k = 9; k < 12; k++) {
        void *callee = mw4_llvm_call_get_callee(insts[k]);
        if (!callee || !mw4_is_air_saturate_name(g_llvm_api.val_get_name(callee))) return 0U;
    }

    /* Verify exact SSA wiring AND strict dominance of all external inputs before ANY mutation */
    void *ext_inputs[12];
    for (int k = 0; k < 3; k++) {
        void *vt = mw4_llvm_user_get_op(insts[k], 0U);
        void *rt = mw4_llvm_user_get_op(insts[k], 1U);
        void *rs = mw4_llvm_user_get_op(insts[3 + k], 1U);
        void *vs = mw4_llvm_user_get_op(insts[6 + k], 0U);
        if (!vt || mw4_llvm_user_get_op(insts[3 + k], 0U) != vt) return 0U;
        if (mw4_llvm_user_get_op(insts[6 + k], 1U) != insts[3 + k]) return 0U;
        if (mw4_llvm_user_get_op(insts[9 + k], 0U) != insts[k]) return 0U;
        ext_inputs[k * 4 + 0] = vt;
        ext_inputs[k * 4 + 1] = rt;
        ext_inputs[k * 4 + 2] = rs;
        ext_inputs[k * 4 + 3] = vs;
    }
    if (!mw4_rt_check_fog_merge_dominance(insts, ext_inputs)) {
        return 0U;
    }

    uint32_t clamps = 0U;
    for (int k = 0; k < 3; k++) {
        void *vt = mw4_llvm_user_get_op(insts[k], 0U);
        void *rt = mw4_llvm_user_get_op(insts[k], 1U);
        void *rs = mw4_llvm_user_get_op(insts[3 + k], 1U);
        void *vs = mw4_llvm_user_get_op(insts[6 + k], 0U);

        if (vt && mw4_llvm_val_is_runtime(vt)) {
            void *vt_s = mw4_emit_clamp_finite(vt, 0.0, 1.0e6, 1.0, insts[0], NULL, NULL);
            if (vt_s != vt) {
                g_llvm_api.user_set_op(insts[k], 0U, vt_s);
                g_llvm_api.user_set_op(insts[3 + k], 0U, vt_s);
                clamps++;
            }
        }
        if (rt && mw4_llvm_val_is_runtime(rt)) {
            void *rt_s = mw4_emit_clamp_finite(rt, 0.0, 1.0e6, 1.0, insts[0], NULL, NULL);
            if (rt_s != rt) {
                g_llvm_api.user_set_op(insts[k], 1U, rt_s);
                clamps++;
            }
        }
        if (rs && mw4_llvm_val_is_runtime(rs)) {
            void *rs_s = mw4_emit_clamp_finite(rs, 0.0, 65000.0, 0.0, insts[0], NULL, NULL);
            if (rs_s != rs) {
                g_llvm_api.user_set_op(insts[3 + k], 1U, rs_s);
                clamps++;
            }
        }
        if (vs && mw4_llvm_val_is_runtime(vs)) {
            void *vs_s = mw4_emit_clamp_finite(vs, 0.0, 65000.0, 0.0, insts[0], NULL, NULL);
            if (vs_s != vs) {
                g_llvm_api.user_set_op(insts[6 + k], 0U, vs_s);
                clamps++;
            }
        }
    }

    /* Clamp combined scattering outputs (i6..i8) to [0.0, 65000.0] -> 0.0
     * and combined transmittance inputs to fast_saturate (i9..i11) to [0.0, 1e6] -> 1.0. */
    for (int k = 0; k < 3; k++) {
        void *next_after_add = (k < 2) ? insts[6 + k + 1] : insts[9];
        clamps += (uint32_t)mw4_clamp_inst_output(insts[6 + k], next_after_add, 0.0, 65000.0, 0.0);
        clamps += (uint32_t)mw4_clamp_input_op(insts[9 + k], 0U, 0.0, 1.0e6, 1.0);
    }

    *out_skip_to_node = after11;
    return clamps;
}

/* Exported for offline unit testing of Hook 8 EFT strip predicate */
__attribute__((visibility("default")))
int mw4_rt_is_air_atomic_global_name(const char *name)
{
    if (!name) return 0;
    return (strncmp(name, "air.atomic.global.", 18) == 0) ? 1 : 0;
}

__attribute__((visibility("default")))
int mw4_rt_should_strip_eft(uint32_t wrote3d, uint32_t rt_nops, int has_atomic_global)
{
    if (wrote3d != 0U) return 1;
    return (rt_nops == 0U && has_atomic_global != 0) ? 1 : 0;
}

static int mw4_module_has_air_atomic_global_decl(void *mod)
{
    if (!mod) return 0;
    void *fn_sent = (uint8_t *)mod + 0x18;
    void *fn_node = *(void **)((uint8_t *)mod + 0x20);
    while (fn_node && fn_node != fn_sent) {
        void *fn = (uint8_t *)fn_node - 0x38;
        fn_node = *(void **)((uint8_t *)fn_node + 0x08);
        if (!g_llvm_api.gv_is_decl(fn)) continue;
        mw4_llvm_strref_t nm = g_llvm_api.val_get_name(fn);
        if (mw4_strref_starts_with(nm, "air.atomic.global.")) {
            return 1;
        }
    }
    return 0;
}

static void mw4_strip_early_fragment_tests(void *mod, void *ctx, uint32_t wrote3d)
{
    if (!mod || !ctx) return;
    mw4_llvm_twine_t nm_frag = mw4_twine_cstr("air.fragment");
    void *nmd = g_llvm_api.mod_get_named_md(mod, &nm_frag);
    if (!nmd) return;

    int atomic_global_checked = 0;
    int has_atomic_global = 0;

    uint32_t n_entries = g_llvm_api.nmd_num_ops(nmd);
    for (uint32_t ei = 0; ei < n_entries; ei++) {
        void *md_tuple = g_llvm_api.nmd_get_op(nmd, ei);
        if (!md_tuple) continue;

        uint32_t nops = *(const uint32_t *)((const uint8_t *)md_tuple + 0x08);
        if (nops == 0U || nops > 64U) continue;
        void *const *ops = (void *const *)((const uint8_t *)md_tuple - (size_t)nops * 8ULL);

        void *filtered[64];
        uint32_t out_n = 0U;
        int has_eft = 0;
        for (uint32_t j = 0; j < nops; j++) {
            void *op = ops[j];
            if (op && (*(const uint8_t *)op == MW4_LLVM_MD_STRING_KIND)) {
                mw4_llvm_strref_t sr = g_llvm_api.mdstring_get_str(op);
                if (mw4_strref_equals(sr, "early_fragment_tests")) {
                    has_eft = 1;
                    continue;
                }
            }
            filtered[out_n++] = op;
        }
        if (!has_eft) continue;

        uint32_t rt_nops = UINT32_MAX;
        if (wrote3d == 0U) {
            if (nops >= 2U) {
                void *rt_md = ops[1];
                if (rt_md && (*(const uint8_t *)rt_md == MW4_LLVM_MD_TUPLE_KIND)) {
                    rt_nops = *(const uint32_t *)((const uint8_t *)rt_md + 0x08);
                }
            }
            if (rt_nops == 0U && !atomic_global_checked) {
                has_atomic_global = mw4_module_has_air_atomic_global_decl(mod);
                atomic_global_checked = 1;
            }
        }

        if (!mw4_rt_should_strip_eft(wrote3d, rt_nops, has_atomic_global)) {
            continue;
        }

        void *new_tuple = g_llvm_api.mdtuple_get_impl(ctx, filtered, (size_t)out_n, 0U, true);
        if (new_tuple) {
            g_llvm_api.nmd_set_op(nmd, ei, new_tuple);
            uint64_t cnt = atomic_fetch_add_explicit(&g_mw4_rt_eft_w3d_stripped_cnt, 1ULL,
                                                     memory_order_relaxed) + 1ULL;
            if (g_verbose || cnt <= 8ULL) {
                fprintf(stderr,
                        "[mw4-rt] stripped early_fragment_tests from %s fragment shader (#%llu)\n",
                        wrote3d ? "write_texture_3d" : "0RT+air.atomic.global",
                        (unsigned long long)cnt);
                fflush(stderr);
            }
        }
    }
}

static int mw4_ptr_traces_to(const void *ptr, const void *target)
{
    const void *cur = ptr;
    for (int depth = 0; depth < 6 && cur != NULL; depth++) {
        if (cur == target) return 1;
        uint8_t sc = mw4_llvm_val_subclass(cur);
        if (sc != (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_GEP) &&
            sc != (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_BITCAST)) {
            return 0;
        }
        if (mw4_llvm_user_num_ops(cur) == 0U) return 0;
        cur = mw4_llvm_user_get_op(cur, 0U);
    }
    return 0;
}

static void *mw4_find_ret_alloca(void *fn)
{
    void *bb_sent = (uint8_t *)fn + 0x48;
    void *bb_node = *(void **)((uint8_t *)fn + 0x50);
    while (bb_node && bb_node != bb_sent) {
        void *bb = (uint8_t *)bb_node - 0x18;
        bb_node = *(void **)((uint8_t *)bb_node + 0x08);
        void *inst_sent = (uint8_t *)bb + 0x28;
        void *inst_node = *(void **)((uint8_t *)bb + 0x30);
        while (inst_node && inst_node != inst_sent) {
            void *inst = (uint8_t *)inst_node - 0x18;
            inst_node = *(void **)((uint8_t *)inst_node + 0x08);
            if (mw4_llvm_val_subclass(inst) != (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_RET)) continue;
            if (mw4_llvm_user_num_ops(inst) != 1U) continue;
            void *rv = mw4_llvm_user_get_op(inst, 0U);
            if (rv && mw4_llvm_val_subclass(rv) == (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_LOAD) &&
                mw4_llvm_user_num_ops(rv) >= 1U) {
                void *src = mw4_llvm_user_get_op(rv, 0U);
                if (src && mw4_llvm_val_subclass(src) == (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_ALLOCA)) {
                    return src;
                }
            }
        }
    }
    return NULL;
}

static void mw4_sanitize_air_module(void *mod, uint32_t cls)
{
    if (!mod || cls == 0U) return;

    void *fn_sent = (uint8_t *)mod + 0x18;
    void *fn_node = *(void **)((uint8_t *)mod + 0x20);
    uint32_t total_clamps = 0U;

    while (fn_node && fn_node != fn_sent) {
        void *fn = (uint8_t *)fn_node - 0x38;
        fn_node = *(void **)((uint8_t *)fn_node + 0x08);
        if (g_llvm_api.gv_is_decl(fn)) continue;

        mw4_llvm_strref_t fn_name = g_llvm_api.val_get_name(fn);
        int is_compute_fn = mw4_strref_starts_with(fn_name, "cs_");
        uint32_t eff_cls = cls;
        if (is_compute_fn) {
            eff_cls &= ~MW4_SAN_FOG_COMP;
        }
        if (eff_cls == 0U) continue;

        void *ret_alloca = ((eff_cls & MW4_SAN_FOG_COMP) != 0U) ? mw4_find_ret_alloca(fn) : NULL;

        void *bb_sent = (uint8_t *)fn + 0x48;
        void *bb_node = *(void **)((uint8_t *)fn + 0x50);
        while (bb_node && bb_node != bb_sent) {
            void *bb = (uint8_t *)bb_node - 0x18;
            bb_node = *(void **)((uint8_t *)bb_node + 0x08);

            void *inst_sent = (uint8_t *)bb + 0x28;
            void *inst_node = *(void **)((uint8_t *)bb + 0x30);
            while (inst_node && inst_node != inst_sent) {
                /* Save next node BEFORE any IR insertion so newly created
                 * fcmp/and/select instructions are never re-processed. */
                void *next_node = *(void **)((uint8_t *)inst_node + 0x08);
                void *inst      = (uint8_t *)inst_node - 0x18;
                void *next_inst = (next_node && next_node != inst_sent)
                                    ? ((uint8_t *)next_node - 0x18) : NULL;
                uint8_t sc      = mw4_llvm_val_subclass(inst);

                /* 1. SAN_FOG_COMP: exact fog merge block, saturate NaN guard, and RT output guard */
                if ((eff_cls & MW4_SAN_FOG_COMP) != 0U) {
                    if (sc == (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_FMUL)) {
                        void *skip_node = NULL;
                        uint32_t mc = mw4_try_patch_fog_merge_block(inst_node, inst_sent, &skip_node);
                        if (mc > 0U && skip_node != NULL) {
                            total_clamps += mc;
                            inst_node = skip_node;
                            continue;
                        }
                    } else if (sc == (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_CALL)) {
                        void *callee = mw4_llvm_call_get_callee(inst);
                        if (callee && mw4_is_air_saturate_name(g_llvm_api.val_get_name(callee))) {
                            /* Signed-preserving [-1e6, 1e6] -> 1.0 preserves saturate(-x)==0
                             * while preventing fast_saturate(NaN/Inf) -> 0.0 black blocks. */
                            total_clamps += (uint32_t)mw4_clamp_input_op(inst, 0U, -1.0e6, 1.0e6, 1.0);
                        }
                    } else if (sc == (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_STORE)) {
                        if (ret_alloca != NULL && mw4_llvm_user_num_ops(inst) >= 2U) {
                            void *dst = mw4_llvm_user_get_op(inst, 1U);
                            if (mw4_ptr_traces_to(dst, ret_alloca)) {
                                total_clamps += (uint32_t)mw4_clamp_input_op(inst, 0U, 0.0, 65000.0, 0.0);
                            }
                        }
                    } else if (sc == (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_RET)) {
                        if (mw4_llvm_user_num_ops(inst) == 1U) {
                            void *rv = mw4_llvm_user_get_op(inst, 0U);
                            if (rv && mw4_llvm_val_subclass(rv) == (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_INSERTVALUE) &&
                                mw4_llvm_user_num_ops(rv) == 2U) {
                                total_clamps += (uint32_t)mw4_clamp_input_op(rv, 1U, 0.0, 65000.0, 0.0);
                            } else if (rv && mw4_llvm_val_is_runtime(rv) &&
                                       mw4_llvm_type_is_f32_or_vec_f32(mw4_llvm_val_type(rv))) {
                                total_clamps += (uint32_t)mw4_clamp_input_op(inst, 0U, 0.0, 65000.0, 0.0);
                            }
                        }
                    }
                }

                /* 2. SAN_VOL_SCATTER: RGB9E5 fast_fmax input guard + texture write guard */
                if ((eff_cls & MW4_SAN_VOL_SCATTER) != 0U &&
                    sc == (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_CALL)) {
                    void *callee = mw4_llvm_call_get_callee(inst);
                    if (callee) {
                        mw4_llvm_strref_t cnm = g_llvm_api.val_get_name(callee);
                        if (mw4_is_air_fmax_name(cnm) && mw4_llvm_user_num_ops(inst) >= 3U) {
                            void *op0 = mw4_llvm_user_get_op(inst, 0U);
                            void *op1 = mw4_llvm_user_get_op(inst, 1U);
                            float cv = 0.0f;
                            int has_nonneg_const = 0;
                            int has_neg_const = 0;
                            if (mw4_llvm_try_const_f32(op0, &cv)) {
                                if (cv >= 0.0f) has_nonneg_const = 1;
                                else has_neg_const = 1;
                            }
                            if (mw4_llvm_try_const_f32(op1, &cv)) {
                                if (cv >= 0.0f) has_nonneg_const = 1;
                                else has_neg_const = 1;
                            }
                            double lo = (has_nonneg_const && !has_neg_const) ? 0.0 : -65000.0;
                            total_clamps += (uint32_t)mw4_clamp_input_op(inst, 0U, lo, 65408.0, 0.0);
                            total_clamps += (uint32_t)mw4_clamp_input_op(inst, 1U, lo, 65408.0, 0.0);
                        } else if (mw4_is_air_tex_write_name(cnm)) {
                            total_clamps += (uint32_t)mw4_clamp_tex_write_call(inst, -65000.0, 65000.0, 0.0);
                        }
                    }
                }

                /* 3. SAN_VOL_ACCUM | SAN_SKY_FOG: fdiv, sqrt/rsqrt/log/acos, tex reads & writes */
                if ((eff_cls & (MW4_SAN_VOL_ACCUM | MW4_SAN_SKY_FOG)) != 0U) {
                    if (sc == (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_FDIV)) {
                        total_clamps += (uint32_t)mw4_clamp_inst_output(inst, next_inst, -65000.0, 65000.0, 0.0);
                    } else if (sc == (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_EXTRACTVALUE)) {
                        void *agg = mw4_llvm_user_get_op(inst, 0U);
                        void *callee = mw4_llvm_call_get_callee(agg);
                        if (callee && mw4_is_air_tex_read_or_sample_name(g_llvm_api.val_get_name(callee))) {
                            total_clamps += (uint32_t)mw4_clamp_inst_output(inst, next_inst, -65000.0, 65000.0, 0.0);
                        }
                    } else if (sc == (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_CALL)) {
                        void *callee = mw4_llvm_call_get_callee(inst);
                        if (callee) {
                            mw4_llvm_strref_t cnm = g_llvm_api.val_get_name(callee);
                            if (mw4_is_air_math_clamp_name(cnm) || mw4_is_air_tex_read_or_sample_name(cnm)) {
                                total_clamps += (uint32_t)mw4_clamp_inst_output(inst, next_inst, -65000.0, 65000.0, 0.0);
                            } else if (mw4_is_air_tex_write_name(cnm)) {
                                total_clamps += (uint32_t)mw4_clamp_tex_write_call(inst, -65000.0, 65000.0, 0.0);
                            }
                        }
                    }
                }

                /* 4. SAN_DEFERRED_EFFECT: texture writes */
                if ((eff_cls & MW4_SAN_DEFERRED_EFFECT) != 0U &&
                    (eff_cls & (MW4_SAN_VOL_ACCUM | MW4_SAN_SKY_FOG | MW4_SAN_VOL_SCATTER)) == 0U &&
                    sc == (MW4_LLVM_VAL_INST_BASE + MW4_LLVM_OP_CALL)) {
                    void *callee = mw4_llvm_call_get_callee(inst);
                    if (callee && mw4_is_air_tex_write_name(g_llvm_api.val_get_name(callee))) {
                        total_clamps += (uint32_t)mw4_clamp_tex_write_call(inst, -65000.0, 65000.0, 0.0);
                    }
                }

                inst_node = next_node;
            }
        }
    }

    if (total_clamps > 0U) {
        uint64_t scnt = atomic_fetch_add_explicit(&g_mw4_rt_fog_san_shaders, 1ULL, memory_order_relaxed) + 1ULL;
        atomic_fetch_add_explicit(&g_mw4_rt_fog_san_clamps, (uint64_t)total_clamps, memory_order_relaxed);
        if (g_verbose) {
            fprintf(stderr, "[mw4-rt] sanitized shader #%llu (cls=0x%x clamps=%u)\n",
                    (unsigned long long)scnt, cls, total_clamps);
            fflush(stderr);
        }
    }
}

__attribute__((visibility("default")))
void mw4_rt_post_airbuilder_convert_c(void *air_builder, uint32_t ok)
{
    if (!air_builder || (ok & 1U) == 0U) return;

    uint32_t wrote3d = g_tls_wrote_tex3d;
    uint32_t san_cls = g_tls_san_class;

    int run_eft = g_eft_w3d_enabled &&
                  atomic_load_explicit(&g_mw4_rt_eft_w3d_patched, memory_order_relaxed);
    int run_san = (san_cls != 0U) && g_fog_san_enabled &&
                  atomic_load_explicit(&g_mw4_rt_fog_san_patched, memory_order_relaxed);
    if (!run_eft && !run_san) return;

    void *mod = *(void *const *)((const uint8_t *)air_builder + 0xa8);
    void *ctx = *(void *const *)((const uint8_t *)air_builder + 0xb0);
    if (!mod) return;

    if (run_eft) {
        mw4_strip_early_fragment_tests(mod, ctx, wrote3d);
    }

    if (run_san) {
        mw4_sanitize_air_module(mod, san_cls);
    }
}

/* Verified GPTK 4.0b4 arm64 Mach-O LC_UUID allowlist (fail-closed on any other build) */
static const uint8_t kGptk40b4MetalIRConverterUuid[16] = {
    0x2c, 0x8a, 0x73, 0x77, 0x71, 0x6c, 0x33, 0xf7,
    0x9b, 0x43, 0xa5, 0x53, 0xf4, 0x37, 0x69, 0x2a
}; /* 2C8A7377-716C-33F7-9B43-A553F437692A */

static const uint8_t kGptk40b4D3DMetalUuid[16] = {
    0x12, 0x6a, 0x1e, 0x4c, 0x1c, 0xd2, 0x31, 0x7e,
    0xbb, 0xca, 0x1c, 0xf1, 0x3d, 0x87, 0x58, 0x7e
}; /* 126A1E4C-1CD2-317E-BBCA-1CF13D87587E */

static int resolve_llvm_ir_api(const struct mach_header_64 *mh, intptr_t slide,
                               int *out_eft_api_ok, int *out_san_api_ok)
{
    /* Verify LLVM internal struct offsets directly from libmetalirconverter code (fail-closed) */
    uint64_t p_fn_icnt = find_macho_sym(mh, slide, "__ZNK4llvm8Function19getInstructionCountEv");
    uint64_t p_bb_nonphi = find_macho_sym(mh, slide, "__ZNK4llvm10BasicBlock29getFirstNonPHIOrDbgOrLifetimeEb");
    uint64_t p_md_rep = find_macho_sym(mh, slide, "__ZN4llvm6MDNode18replaceOperandWithEjPNS_8MetadataE");
    uint64_t p_user_set = find_macho_sym(mh, slide, "__ZN4llvm4User10setOperandEjPNS_5ValueE");

    int layout_ok = 0;
    if (p_fn_icnt && p_bb_nonphi && p_md_rep && p_user_set) {
        uint32_t w_fn[2] = {0}, w_bb[2] = {0}, w_md[2] = {0}, w_us[6] = {0}, w_us_ho = 0;
        if (safe_read(p_fn_icnt + 0x30ULL, w_fn, sizeof(w_fn)) &&
            w_fn[0] == 0x91012017U && /* add x23, x0, #0x48 */
            w_fn[1] == 0xf9402818U && /* ldr x24, [x0, #0x50] */
            safe_read(p_bb_nonphi + 0x10ULL, w_bb, sizeof(w_bb)) &&
            w_bb[0] == 0x9100a015U && /* add x21, x0, #0x28 */
            w_bb[1] == 0xf9401816U && /* ldr x22, [x0, #0x30] */
            safe_read(p_md_rep + 0x0cULL, w_md, sizeof(w_md)) &&
            w_md[0] == 0xb9400808U && /* ldr w8, [x0, #0x8] */
            w_md[1] == 0xcb080c08U && /* sub x8, x0, x8, lsl #3 */
            safe_read(p_user_set, w_us, sizeof(w_us)) &&
            w_us[0] == 0xb9401408U && /* ldr w8, [x0, #0x14] */
            w_us[1] == 0x37f002a8U && /* tbnz w8, #0x1e, +0x54 (HasHungOffUses bit 30) */
            w_us[2] == 0x92406908U && /* and x8, x8, #0x7ffffff (27-bit NumOps mask) */
            w_us[3] == 0xcb081408U && /* sub x8, x0, x8, lsl #5 (32-byte Use stride) */
            w_us[4] == 0x2a0103e9U && /* mov w9, w1 */
            w_us[5] == 0x8b091508U && /* add x8, x8, x9, lsl #5 (idx * 32) */
            safe_read(p_user_set + 0x58ULL, &w_us_ho, 4) &&
            w_us_ho == 0xf85f8008U) { /* ldur x8, [x0, #-0x8] (hung-off uses ptr) */
            layout_ok = 1;
        }
    }
    if (!layout_ok) {
        *out_eft_api_ok = 0;
        *out_san_api_ok = 0;
        return 0;
    }

    g_llvm_api.mod_get_named_md = (mw4_llvm_mod_get_named_md_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZNK4llvm6Module16getNamedMetadataERKNS_5TwineE");
    g_llvm_api.nmd_num_ops = (mw4_llvm_nmd_num_ops_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZNK4llvm11NamedMDNode14getNumOperandsEv");
    g_llvm_api.nmd_get_op = (mw4_llvm_nmd_get_op_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZNK4llvm11NamedMDNode10getOperandEj");
    g_llvm_api.nmd_set_op = (mw4_llvm_nmd_set_op_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZN4llvm11NamedMDNode10setOperandEjPNS_6MDNodeE");
    g_llvm_api.mdtuple_get_impl = (mw4_llvm_mdtuple_get_impl_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZN4llvm7MDTuple7getImplERNS_11LLVMContextENS_8ArrayRefIPNS_8MetadataEEENS4_11StorageTypeEb");
    g_llvm_api.mdstring_get_str = (mw4_llvm_mdstring_get_str_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZNK4llvm8MDString9getStringEv");

    g_llvm_api.const_fp_get = (mw4_llvm_const_fp_get_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZN4llvm10ConstantFP3getEPNS_4TypeEd");
    g_llvm_api.cmp_create = (mw4_llvm_cmp_create_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZN4llvm7CmpInst6CreateENS_11Instruction8OtherOpsENS0_9PredicateEPNS_5ValueES5_RKNS_5TwineEPS1_");
    g_llvm_api.binop_create = (mw4_llvm_binop_create_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZN4llvm14BinaryOperator6CreateENS_11Instruction9BinaryOpsEPNS_5ValueES4_RKNS_5TwineEPS1_");
    g_llvm_api.select_create = (mw4_llvm_select_create_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZN4llvm10SelectInst6CreateEPNS_5ValueES2_S2_RKNS_5TwineEPNS_11InstructionES7_");
    g_llvm_api.user_set_op = (mw4_llvm_user_set_op_fn)(uintptr_t)p_user_set;
    g_llvm_api.val_rauw = (mw4_llvm_val_rauw_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZN4llvm5Value18replaceAllUsesWithEPS0_");
    g_llvm_api.val_get_name = (mw4_llvm_val_get_name_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZNK4llvm5Value7getNameEv");
    g_llvm_api.gv_is_decl = (mw4_llvm_gv_is_decl_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZNK4llvm11GlobalValue13isDeclarationEv");
    g_llvm_api.apfloat_to_f32 = (mw4_llvm_apfloat_to_f32_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZNK4llvm7APFloat14convertToFloatEv");
    g_llvm_api.inst_set_fast = (mw4_llvm_inst_set_fast_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZN4llvm11Instruction7setFastEb");

    *out_eft_api_ok = (g_llvm_api.mod_get_named_md && g_llvm_api.nmd_num_ops &&
                       g_llvm_api.nmd_get_op && g_llvm_api.nmd_set_op &&
                       g_llvm_api.mdtuple_get_impl && g_llvm_api.mdstring_get_str &&
                       g_llvm_api.val_get_name && g_llvm_api.gv_is_decl) ? 1 : 0;

    *out_san_api_ok = (g_llvm_api.const_fp_get && g_llvm_api.cmp_create &&
                       g_llvm_api.binop_create && g_llvm_api.select_create &&
                       g_llvm_api.user_set_op && g_llvm_api.val_rauw &&
                       g_llvm_api.val_get_name && g_llvm_api.gv_is_decl &&
                       g_llvm_api.apfloat_to_f32 && g_llvm_api.inst_set_fast) ? 1 : 0;

    return (*out_eft_api_ok || *out_san_api_ok) ? 1 : 0;
}

static void mw4_fallback_rtz_on_fog_san_fail(void)
{
    if (!g_fog_san_enabled) return;
    if (atomic_load_explicit(&g_mw4_rt_fog_san_patched, memory_order_relaxed)) return;

    int flipped_rtz = 0;
    if (!env_is_zero("MW4_D3DM_FORCE_RTZ_TEXWRITE") && !env_is_one("MW4_D3DM_FAST_IR")) {
        const char *cur = getenv("D3DM_FORCE_RTZ_TEXWRITE");
        if (cur && strcmp(cur, "0") == 0) {
            if (setenv("D3DM_FORCE_RTZ_TEXWRITE", "1", 1) == 0) {
                flipped_rtz = 1;
                fprintf(stderr,
                        "[mw4-rt] fail-closed fallback: restored D3DM_FORCE_RTZ_TEXWRITE=1 (Hook 9 inactive)\n");
            } else {
                fprintf(stderr,
                        "[mw4-rt] warning: setenv(D3DM_FORCE_RTZ_TEXWRITE=1) failed during Hook 9 fallback\n");
            }
            fflush(stderr);
        }
    }

    const char *sfx = getenv("DIRHELPER_USER_DIR_SUFFIX");
    if (sfx && sfx[0] && (flipped_rtz || strstr(sfx, ".fsan1") != NULL)) {
        size_t slen = strlen(sfx);
        const char kTag[] = ".rtz1fb";
        size_t tlen = sizeof(kTag) - 1;
        int has_tag = (slen >= tlen && memcmp(sfx + slen - tlen, kTag, tlen) == 0);
        if (!has_tag) {
            size_t keep = (slen + tlen < 240) ? slen : 232U;
            char next_sfx[248];
            memcpy(next_sfx, sfx, keep);
            memcpy(next_sfx + keep, kTag, tlen + 1);
            if (setenv("DIRHELPER_USER_DIR_SUFFIX", next_sfx, 1) != 0) {
                fprintf(stderr,
                        "[mw4-rt] warning: setenv(DIRHELPER_USER_DIR_SUFFIX) failed during Hook 9 fallback\n");
                fflush(stderr);
            }
        }
    }
}

static void try_hook_metalirconverter_fixes(const struct mach_header_64 *mh, intptr_t slide)
{
    if ((!g_eft_w3d_enabled && !g_fog_san_enabled) ||
        atomic_load_explicit(&g_ir_fixes_installed, memory_order_acquire)) {
        return;
    }

    if (!macho_uuid_matches(mh, kGptk40b4MetalIRConverterUuid)) {
        fprintf(stderr, "[mw4-rt] fail-closed: libmetalirconverter LC_UUID mismatch (Fix A/B disabled)\n");
        fflush(stderr);
        goto fail_closed;
    }

    int eft_api_ok = 0, san_api_ok = 0;
    if (!resolve_llvm_ir_api(mh, slide, &eft_api_ok, &san_api_ok)) {
        fprintf(stderr, "[mw4-rt] fail-closed: libmetalirconverter LLVM IR API/layout mismatch (Fix A/B disabled)\n");
        fflush(stderr);
        goto fail_closed;
    }

    int want_eft = g_eft_w3d_enabled && eft_api_ok;
    int want_san = g_fog_san_enabled && san_api_ok;
    if (!want_eft && !want_san) {
        fprintf(stderr, "[mw4-rt] fail-closed: libmetalirconverter missing required LLVM symbols (eft=%d san=%d)\n",
                eft_api_ok, san_api_ok);
        fflush(stderr);
        goto fail_closed;
    }

    uint64_t p_d2a_conv = find_macho_sym(mh, slide, kDxil2AirConvertSym);
    uint64_t p_d2a_c2   = find_macho_sym(mh, slide, kDxil2AirC2Sym);
    uint64_t p_ab_conv  = find_macho_sym(mh, slide, kAirBuilderConvertSym);
    uint64_t p_ab_c1    = find_macho_sym(mh, slide, kDxilAirBuilderC1Sym);
    uint64_t p_twc      = find_macho_sym(mh, slide, kTexWriteCoreSym);

    /* Verify DXIL2AIR::convert (+0x90 DXIL ptr/len) and DXIL2AIR::C2 (+0x74/+0x7c DXBC ptr/len) */
    uint32_t w_d2a_dxil[2] = {0}, w_c2_ptr = 0, w_c2_len = 0;
    if (!p_d2a_conv || !p_d2a_c2 || !p_ab_conv || !p_ab_c1 ||
        !safe_read(p_d2a_conv + 0x90ULL, w_d2a_dxil, sizeof(w_d2a_dxil)) ||
        w_d2a_dxil[0] != 0xf9406800U || /* ldr x0, [x0, #0xd0] */
        w_d2a_dxil[1] != 0xb940d901U || /* ldr w1, [x8, #0xd8] */
        !safe_read(p_d2a_c2 + 0x74ULL, &w_c2_ptr, 4) || w_c2_ptr != 0xf9006008U || /* str x8, [x0, #0xc0] */
        !safe_read(p_d2a_c2 + 0x7cULL, &w_c2_len, 4) || w_c2_len != 0xb900c802U) { /* str w2, [x0, #0xc8] */
        fprintf(stderr, "[mw4-rt] fail-closed: libmetalirconverter DXIL2AIR layout mismatch (Fix A/B disabled)\n");
        fflush(stderr);
        goto fail_closed;
    }

    /* Verify AIRBuilder::convert Module/FunctionList (+0x60) and DXILAIRBuilder::C1 (+0xa8 Module*, +0xb0 Ctx*) */
    uint32_t w_ab_mod[3] = {0}, w_ab_ctor = 0;
    if (!safe_read(p_ab_conv + 0x60ULL, w_ab_mod, sizeof(w_ab_mod)) ||
        w_ab_mod[0] != 0xf9405408U || /* ldr x8, [x0, #0xa8] */
        w_ab_mod[1] != 0x91006116U || /* add x22, x8, #0x18 */
        w_ab_mod[2] != 0xf9401117U || /* ldr x23, [x8, #0x20] */
        !safe_read(p_ab_c1 + 0xa8ULL, &w_ab_ctor, 4) || w_ab_ctor != 0xa90a8402U) { /* stp x2, x1, [x0, #0xa8] */
        fprintf(stderr, "[mw4-rt] fail-closed: libmetalirconverter AIRBuilder layout mismatch (Fix A/B disabled)\n");
        fflush(stderr);
        goto fail_closed;
    }

    /* Preflight ALL required detour prologues BEFORE writing a single executable byte */
    if (!preflight_static_detour6(p_d2a_conv, kExpectedDxil2AirConvertPrologue) ||
        !preflight_static_detour6(p_ab_conv, kExpectedAirBuilderConvertPrologue)) {
        fprintf(stderr, "[mw4-rt] fail-closed: libmetalirconverter shared detour prologue mismatch (Fix A/B disabled)\n");
        fflush(stderr);
        goto fail_closed;
    }

    if (want_eft) {
        uint32_t w_res = 0, w_kind = 0, w_cmp = 0;
        if (!p_twc ||
            !preflight_static_detour6(p_twc, kExpectedTexWriteCorePrologue) ||
            !safe_read(p_twc + 0x48ULL, &w_res, 4) || w_res != 0xf9402cb9U || /* ldr x25, [x5, #0x58] */
            !safe_read(p_twc + 0xf0ULL, &w_kind, 4) || w_kind != 0x38464f73U || /* ldrb w19, [x27, #0x64]! */
            !safe_read(p_twc + 0x110ULL, &w_cmp, 4) || w_cmp != 0x71002a7fU) { /* cmp w19, #0xa */
            fprintf(stderr, "[mw4-rt] fail-closed: libmetalirconverter patchTextureWriteCore mismatch (Fix A disabled)\n");
            fflush(stderr);
            want_eft = 0;
        }
    }

    if (!want_eft && !want_san) {
        goto fail_closed;
    }

    /* Atomic multi-detour install with full rollback of detours 0..N-1 on any failure */
    if (!install_static_detour6(p_d2a_conv, kExpectedDxil2AirConvertPrologue,
                                mw4_rt_dxil2air_convert_tramp,
                                &g_mw4_rt_dxil2air_convert_resume)) {
        fprintf(stderr, "[mw4-rt] fail-closed: libmetalirconverter DXIL2AIR::convert detour write failed\n");
        fflush(stderr);
        goto fail_closed;
    }
    if (!install_static_detour6(p_ab_conv, kExpectedAirBuilderConvertPrologue,
                                mw4_rt_airbuilder_convert_tramp,
                                &g_mw4_rt_airbuilder_convert_resume)) {
        if (!rollback_static_detour6(p_d2a_conv, kExpectedDxil2AirConvertPrologue,
                                     &g_mw4_rt_dxil2air_convert_resume)) {
            fprintf(stderr, "[mw4-rt] FATAL: failed to roll back DXIL2AIR::convert detour; aborting\n");
            fflush(stderr);
            abort();
        }
        fprintf(stderr, "[mw4-rt] fail-closed: libmetalirconverter AIRBuilder::convert detour write failed (rolled back)\n");
        fflush(stderr);
        goto fail_closed;
    }

    if (want_eft) {
        if (!install_static_detour6(p_twc, kExpectedTexWriteCorePrologue,
                                    mw4_rt_tex_write_core_tramp,
                                    &g_mw4_rt_tex_write_resume)) {
            int rb1 = rollback_static_detour6(p_ab_conv, kExpectedAirBuilderConvertPrologue,
                                              &g_mw4_rt_airbuilder_convert_resume);
            int rb2 = rollback_static_detour6(p_d2a_conv, kExpectedDxil2AirConvertPrologue,
                                              &g_mw4_rt_dxil2air_convert_resume);
            if (!rb1 || !rb2) {
                fprintf(stderr, "[mw4-rt] FATAL: failed to roll back libmetalirconverter detours; aborting\n");
                fflush(stderr);
                abort();
            }
            fprintf(stderr, "[mw4-rt] fail-closed: libmetalirconverter patchTextureWriteCore detour write failed (rolled back)\n");
            fflush(stderr);
            goto fail_closed;
        }
        atomic_store_explicit(&g_mw4_rt_eft_w3d_patched, 1, memory_order_release);
        fprintf(stderr, "[mw4-rt] guarded early_fragment_tests+write_texture_3d (libmetalirconverter)\n");
        fflush(stderr);
    }

    if (want_san) {
        atomic_store_explicit(&g_mw4_rt_fog_san_patched, 1, memory_order_release);
        fprintf(stderr, "[mw4-rt] enabled 5-class fog/volumetric/scatter NaN/Inf sanitizer (libmetalirconverter)\n");
        fflush(stderr);
    }

    mw4_fallback_rtz_on_fog_san_fail();
    atomic_store_explicit(&g_ir_fixes_installed, 1, memory_order_release);
    return;

fail_closed:
    mw4_fallback_rtz_on_fog_san_fail();
    atomic_store_explicit(&g_ir_fixes_installed, 1, memory_order_release);
}

/* =========================================================================
 * Hook 10 (Opt-In): D3DMetal ICB Batching Threshold / ForceICB Override
 * ========================================================================= */

static void try_override_d3dmetal_icb(const struct mach_header_64 *mh, intptr_t slide)
{
    if ((g_icb_threshold <= 0 && g_icb_force < 0) ||
        atomic_load_explicit(&g_mw4_rt_icb_patched, memory_order_acquire)) {
        return;
    }

    if (!macho_uuid_matches(mh, kGptk40b4D3DMetalUuid)) {
        fprintf(stderr, "[mw4-rt] fail-closed: D3DMetal LC_UUID mismatch (ICB override disabled)\n");
        fflush(stderr);
        return;
    }

    uint64_t p_fn = find_macho_sym(mh, slide, "__ZN24D3D12CommandSignatureMPL15GetMPLSignatureEbjbj");
    uint64_t p_thr = find_macho_sym(mh, slide,
        "__ZZN24D3D12CommandSignatureMPL15GetMPLSignatureEbjbjE32ICBBatchingCommandCountThreshold");
    uint64_t p_thr_g = find_macho_sym(mh, slide,
        "__ZGVZN24D3D12CommandSignatureMPL15GetMPLSignatureEbjbjE32ICBBatchingCommandCountThreshold");
    uint64_t p_frc = find_macho_sym(mh, slide,
        "__ZZN24D3D12CommandSignatureMPL15GetMPLSignatureEbjbjE8ForceICB");
    uint64_t p_frc_g = find_macho_sym(mh, slide,
        "__ZGVZN24D3D12CommandSignatureMPL15GetMPLSignatureEbjbjE8ForceICB");
    if (!p_fn || !p_thr || !p_thr_g || !p_frc || !p_frc_g) return;

    /* Verify ALL 18 contiguous words across GetMPLSignature (+0x40..+0x84) plus default at +0x198,
     * covering ADRP+ADD/LDR global-address calculations, guard checks, branches, load widths
     * (ldr w8 / ldrb w8), and exact resolved symbol addresses. */
    uint32_t w_seq[18] = {0}, w_def = 0;
    uint64_t adrp_page = ((p_fn + 0x40ULL) & ~0xFFFULL) + (823ULL << 12);
    if (!safe_read(p_fn + 0x40ULL, w_seq, sizeof(w_seq)) ||
        w_seq[0]  != 0xf00019a8U || /* +0x40: adrp  x8, +823 pages */
        w_seq[1]  != 0x91194108U || /* +0x44: add   x8, x8, #0x650 (thr guard) */
        w_seq[2]  != 0x38bfc108U || /* +0x48: ldarb w8, [x8] */
        w_seq[3]  != 0x360009e8U || /* +0x4c: tbz   w8, #0, init_thr */
        w_seq[4]  != 0xf00019a8U || /* +0x50: adrp  x8, +823 pages */
        w_seq[5]  != 0x91198108U || /* +0x54: add   x8, x8, #0x660 (force guard) */
        w_seq[6]  != 0x38bfc108U || /* +0x58: ldarb w8, [x8] */
        w_seq[7]  != 0x36000ac8U || /* +0x5c: tbz   w8, #0, init_force */
        w_seq[8]  != 0x35000075U || /* +0x60: cbnz  w21, +0xc */
        w_seq[9]  != 0x39421e68U || /* +0x64: ldrb  w8, [x19, #0x87] */
        w_seq[10] != 0x37000128U || /* +0x68: tbnz  w8, #0, +0x24 */
        w_seq[11] != 0xf00019a8U || /* +0x6c: adrp  x8, +823 pages */
        w_seq[12] != 0xb9464908U || /* +0x70: ldr   w8, [x8, #0x648] (32-bit thr) */
        w_seq[13] != 0x6b0802ffU || /* +0x74: cmp   w23, w8 */
        w_seq[14] != 0x540000a2U || /* +0x78: b.hs  +0x14 */
        w_seq[15] != 0xf00019a8U || /* +0x7c: adrp  x8, +823 pages */
        w_seq[16] != 0x39596108U || /* +0x80: ldrb  w8, [x8, #0x658] (8-bit force) */
        w_seq[17] != 0x37000048U || /* +0x84: tbnz  w8, #0, use_icb */
        !safe_read(p_fn + 0x198ULL, &w_def, 4) || w_def != 0x52800328U ||
        (adrp_page + 0x648ULL) != p_thr ||
        (adrp_page + 0x650ULL) != p_thr_g ||
        (adrp_page + 0x658ULL) != p_frc ||
        (adrp_page + 0x660ULL) != p_frc_g) {
        fprintf(stderr, "[mw4-rt] fail-closed: D3DMetal GetMPLSignature ICB layout mismatch\n");
        fflush(stderr);
        return;
    }

    if (g_icb_threshold > 0) {
        *(uint32_t *)(uintptr_t)p_thr = (uint32_t)g_icb_threshold;
        atomic_thread_fence(memory_order_release);
        *(uint8_t *)(uintptr_t)p_thr_g = 1U;
    }
    if (g_icb_force >= 0) {
        *(uint8_t *)(uintptr_t)p_frc = (uint8_t)(g_icb_force != 0 ? 1U : 0U);
        atomic_thread_fence(memory_order_release);
        *(uint8_t *)(uintptr_t)p_frc_g = 1U;
    }

    atomic_store_explicit(&g_mw4_rt_icb_patched, 1, memory_order_release);
    fprintf(stderr, "[mw4-rt] overrode D3DMetal ICB settings (threshold=%d force=%d)\n",
            g_icb_threshold, g_icb_force);
    fflush(stderr);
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
             !atomic_load_explicit(&g_mw4_rt_ir_ffn_verified, memory_order_acquire) ||
             !atomic_load_explicit(&g_mw4_rt_ir_yield_verified, memory_order_acquire)) &&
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

    /* Hook 5: opt-in D3DMetal dynamic DXGI/NVAPI VRAM budget cap */
    if (g_mw4_rt_vram_budget_bytes > 0 &&
        !atomic_load_explicit(&g_mw4_rt_vram_cap_patched, memory_order_acquire) &&
        strcasestr(fname, "D3DMetal.framework") &&
        !strcasestr(fname, "libmetalirconverter") &&
        !strcasestr(fname, "libdxcompiler") &&
        !strcasestr(fname, "libdxilconv") &&
        !strcasestr(fname, "libdxccontainer")) {
        try_hook_d3dmetal_vram_budget(mh64, slide);
    }

    /* Hook 7: D3DMetal D3D12Device::CheckFeatureSupport Apple7-Apple9 capability guard */
    if (g_cap_fix_enabled &&
        !atomic_load_explicit(&g_mw4_rt_cfs_patched, memory_order_acquire) &&
        strcasestr(fname, "D3DMetal.framework") &&
        !strcasestr(fname, "libmetalirconverter") &&
        !strcasestr(fname, "libdxcompiler") &&
        !strcasestr(fname, "libdxilconv") &&
        !strcasestr(fname, "libdxccontainer")) {
        try_hook_d3dmetal_cfs(mh64, slide);
    }

    /* Hook 8 & 9: libmetalirconverter.dylib in-process shader fixes (Fix A + Fix B) */
    if ((g_eft_w3d_enabled || g_fog_san_enabled) &&
        !atomic_load_explicit(&g_ir_fixes_installed, memory_order_acquire) &&
        strcasestr(fname, "libmetalirconverter.dylib")) {
        try_hook_metalirconverter_fixes(mh64, slide);
    }

    /* Hook 10: opt-in D3DMetal ICB batching threshold / ForceICB override */
    if ((g_icb_threshold > 0 || g_icb_force >= 0) &&
        !atomic_load_explicit(&g_mw4_rt_icb_patched, memory_order_acquire) &&
        strcasestr(fname, "D3DMetal.framework") &&
        !strcasestr(fname, "libmetalirconverter") &&
        !strcasestr(fname, "libdxcompiler") &&
        !strcasestr(fname, "libdxilconv") &&
        !strcasestr(fname, "libdxccontainer")) {
        try_override_d3dmetal_icb(mh64, slide);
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

    /* Per-stage D3DM_BOUNDS_CHECK override is a complete no-op unless explicitly
     * requested via SIL_BC_STAGE_MASK / MW4_BC_STAGE_MASK or MW4_STAGE_BC=1 /
     * SIL_STAGE_BC=1 (allowing full bounds checks across all stages by default). */
    const char *bc_env = getenv("SIL_BC_STAGE_MASK");
    if (!bc_env || !bc_env[0]) bc_env = getenv("MW4_BC_STAGE_MASK");
    int has_bc_mask_env = (bc_env && bc_env[0]) ? 1 : 0;
    int bc_explicit_on  = env_is_one("SIL_STAGE_BC") || env_is_one("MW4_STAGE_BC");
    g_bc_mask_enabled   = (has_bc_mask_env || bc_explicit_on) &&
                          !env_is_zero("SIL_STAGE_BC") &&
                          !env_is_zero("MW4_STAGE_BC") &&
                          !env_is_zero("D3DM_BOUNDS_CHECK");

    /* Invariant #13 single-owner hook isolation with libbo6-crossarch-arm64.dylib:
     * disable ONLY the overlapping Wine guards (winemac.so macdrv_surface_flush,
     * ntdll.so _restore_context, win32u.so _NtUserShowWindow) when bo6-crossarch
     * is co-loaded, keeping all MW4-unique D3DMetal/IR/VRAM/scanout hooks active. */
    int bo6_coload = bo6_ca_owns_overlapping_hooks();
    if (bo6_coload) {
        g_wm_flush_enabled     = 0;
        g_sigusr1_enabled      = 0;
        g_dialog_guard_enabled = 0;
        g_auto_focus_enabled   = 0;
        atomic_store_explicit(&g_mw4_rt_bo6_coload_delegated, 1, memory_order_release);
        fprintf(stderr,
                "[mw4-rt] Inv #13 co-load delegation active (libbo6-crossarch-arm64 owns winemac/ntdll/win32u hooks; keeping D3DMetal/IR/VRAM/scanout hooks)\n");
        fflush(stderr);
    } else {
        g_wm_flush_enabled     = !env_is_zero("MW4_SURFACE_FLUSH_GUARD");
        g_sigusr1_enabled      = !env_is_zero("MW4_SIGUSR1_GUARD");
        g_dialog_guard_enabled = !env_is_zero("MW4_DIALOG_GUARD") && !env_is_zero("MW4_PERF_TUNE");
        g_auto_focus_enabled   = !env_is_zero("MW4_AUTO_FOCUS");
    }

    int ds_enabled         = !env_is_zero("MW4_DIRECT_SCANOUT");
    g_cap_fix_enabled      = !env_is_zero("MW4_CAP_FIX") && !env_is_zero("SIL_CAP_FIX");
    g_eft_w3d_enabled      = !env_is_zero("MW4_EFT_W3D_FIX") && !env_is_zero("SIL_EFT_W3D_FIX");
    g_fog_san_enabled      = !env_is_zero("MW4_FOG_SAN_FIX") && !env_is_zero("SIL_FOG_SAN_FIX");
    g_icb_threshold        = (int)parse_u64_range_str(getenv("MW4_ICB_THRESHOLD"), 1ULL, 65535ULL);
    g_icb_force            = parse_opt_bool_env("MW4_FORCE_ICB");
    g_verbose              = env_is_one("MW4_RUNTIME_VERBOSE") || env_is_one("SIL_BC_STAGE_VERBOSE");

    const char *nan_env = getenv("SIL_SAMPLE_NAN_STAGE_MASK");
    if (nan_env && nan_env[0]) {
        g_mw4_rt_sample_nan_mask = parse_stage_mask(nan_env,
                                                    SIL_BC_STAGE_MASK_ALL,
                                                    SIL_BC_STAGE_MASK_ALL);
        g_mw4_rt_sample_nan_active = 1;
    } else {
        int sn_bool = parse_opt_bool_env("SIL_IR_SAMPLE_NAN");
        if (sn_bool >= 0) {
            g_mw4_rt_sample_nan_mask = sn_bool ? SIL_BC_STAGE_MASK_ALL : 0U;
            g_mw4_rt_sample_nan_active = 1;
        }
    }

    g_mw4_rt_ir_lod_bias        = parse_opt_bool_env("SIL_IR_LOD_BIAS");
    g_mw4_rt_ir_unaligned_typed = parse_opt_bool_env("SIL_IR_UNALIGNED_TYPED");
    g_mw4_rt_ir_reduce_sincos   = parse_opt_bool_env("SIL_IR_REDUCE_SINCOS");
    g_mw4_rt_ir_float_to_unorm  = parse_opt_bool_env("SIL_IR_FLOAT_TO_UNORM");
    g_mw4_rt_ir_flush_frag_nan  = parse_opt_bool_env("SIL_IR_FLUSH_FRAG_NAN");
    g_mw4_rt_ir_enable_yield    = parse_opt_bool_env("SIL_IR_ENABLE_YIELD");
    const char *coh_env = getenv("SIL_IR_COHERENT_MASK");
    if (coh_env && coh_env[0]) {
        g_mw4_rt_ir_coherent_mask = parse_stage_mask(coh_env,
                                                     SIL_BC_STAGE_MASK_ALL,
                                                     SIL_BC_STAGE_MASK_ALL);
        g_mw4_rt_ir_coherent_active = 1;
    }

    g_mw4_rt_compat_clear_mask = parse_opt_compat_mask_env("SIL_IR_COMPAT_CLEAR_MASK",
                                                           SIL_IR_COMPAT_CLEAR_SUPPORTED);
    g_mw4_rt_compat_set_mask   = parse_opt_compat_mask_env("SIL_IR_COMPAT_SET_MASK",
                                                           SIL_IR_COMPAT_SET_SUPPORTED);
    if (g_mw4_rt_compat_clear_mask != 0U || g_mw4_rt_compat_set_mask != 0U) {
        const char *cms_env = getenv("SIL_IR_COMPAT_STAGE_MASK");
        g_mw4_rt_compat_stage_mask = parse_stage_mask(cms_env,
                                                      SIL_BC_STAGE_MASK_ALL,
                                                      SIL_BC_STAGE_MASK_ALL);
    }

    g_mw4_rt_reactive_mode = parse_opt_reactive_mode_env("SIL_MTLFX_REACTIVE_MODE");

    /* Hook 5: Dynamic DXGI/NVAPI VRAM budget cap (opt-in via SIL_VRAM_BUDGET_MB /
       MW4_VRAM_BUDGET_MB; unset or 0 leaves Hook 5 completely unarmed). */
    const char *vram_env = getenv("SIL_VRAM_BUDGET_MB");
    if (!vram_env) vram_env = getenv("MW4_VRAM_BUDGET_MB");
    uint64_t vram_mb = parse_u64_range_str(vram_env, MW4_VRAM_BUDGET_MIN_MB, MW4_VRAM_BUDGET_MAX_MB);
    if (vram_mb > 0) {
        g_mw4_rt_vram_budget_bytes = vram_mb << 20;
        const char *shr_env = getenv("SIL_VRAM_SHARED_MB");
        if (!shr_env) shr_env = getenv("MW4_VRAM_SHARED_MB");
        uint64_t shared_mb = parse_u64_range_str(shr_env,
                                                 MW4_VRAM_SHARED_MIN_MB, MW4_VRAM_SHARED_MAX_MB);
        if (shared_mb == 0) {
            shared_mb = vram_mb / 3ULL;
            if (shared_mb < 1024ULL) shared_mb = 1024ULL;
            if (shared_mb > 2048ULL) shared_mb = 2048ULL;
        }
        if (shared_mb > vram_mb) shared_mb = vram_mb;
        g_mw4_rt_vram_shared_bytes = shared_mb << 20;
    }

    int any_extra_ir = g_mw4_rt_sample_nan_active ||
                       (g_mw4_rt_ir_lod_bias >= 0) ||
                       (g_mw4_rt_ir_unaligned_typed >= 0) ||
                       (g_mw4_rt_ir_reduce_sincos >= 0) ||
                       (g_mw4_rt_ir_float_to_unorm >= 0) ||
                       (g_mw4_rt_ir_flush_frag_nan >= 0) ||
                       (g_mw4_rt_ir_enable_yield >= 0) ||
                       g_mw4_rt_ir_coherent_active ||
                       (g_mw4_rt_compat_clear_mask != 0U) ||
                       (g_mw4_rt_compat_set_mask != 0U);
    g_stage_bc_enabled = g_bc_mask_enabled || any_extra_ir;

    int any_c_hook = g_stage_bc_enabled || (g_mw4_rt_reactive_mode >= 0) ||
                     (g_mw4_rt_vram_budget_bytes > 0) || g_cap_fix_enabled ||
                     g_eft_w3d_enabled || g_fog_san_enabled ||
                     (g_icb_threshold > 0) || (g_icb_force >= 0) ||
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

    if (g_bc_mask_enabled) {
        g_mw4_rt_stage_bc_mask = parse_stage_mask(bc_env,
                                                  SIL_BC_STAGE_MASK_COMPUTE_ONLY,
                                                  SIL_BC_STAGE_MASK_ALL);
    } else {
        g_mw4_rt_stage_bc_mask = SIL_BC_STAGE_MASK_ALL;
    }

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
