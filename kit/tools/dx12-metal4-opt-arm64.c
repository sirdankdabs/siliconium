/*
 * Siliconium: Clean-Room MIT Shared DX12 Metal 4 Optimizer Interposer (ARM64).
 *
 * Copyright (c) 2026 Siliconium Contributors.
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
 *
 * Strictly process-scoped with deny-first helper exclusion (0 bytes stderr on
 * wineserver, wineboot, services.exe, winedevice, regedit, sc.exe, conhost,
 * start.exe, cmd.exe, rundll32.exe, KronosLauncher, T9ModManager, CrashHandler,
 * WerFault, and sp26-cod.exe which is owned by libmw4-runtime-arm64.dylib).
 * Built-in game allowlist: cod25-cod.exe (BO7), sp24-cod.exe (BO6),
 * BlackOpsColdWar.exe (Cold War), cod22-cod.exe / sp22-cod.exe (MWII),
 * cod23-cod.exe / sp23-cod.exe (MWIII), Vanguard.exe (Vanguard), plus opt-in
 * SIL_METAL4_OPT_EXE.
 * SIL_METAL4_OPT=0 disables Hooks 1-5 (Metal 4 perf opts); explicit opt-in
 * correctness hooks SIL_CAP_FIX=1 and SIL_EFT_W3D_FIX=1 remain independent
 * (silent 0-byte no-op when neither is explicitly set to 1).
 *
 * Pure static W^X ARM64 trampolines in dx12-metal4-opt-arm64.S (zero mmap,
 * zero mprotect, zero MAP_JIT, TEB x18 preserved). Every hook is independently
 * fail-closed with exact Mach-O symbol + ARM64 instruction self-verification:
 *
 *   1. Per-stage D3DM_BOUNDS_CHECK (D3DMetal D3DMStageCache::CompileAndLinkStage,
 *      opt-out SIL_STAGE_BC=0 / <TITLE>_STAGE_BC=0 / D3DM_BOUNDS_CHECK=0):
 *        Controls *(uint8_t*)(IRCompiler + 0x64) per IRShaderStage via
 *        SIL_BC_STAGE_MASK (default 0x100 = Compute-only bc=1, all Graphics
 *        stages VS/FS/HS/DS/MS/AS/GS bc=0) to eliminate Compute OOB corruption
 *        while cutting Graphics bounds-check GPU overhead & AGX variant bloat.
 *        Double fail-closed opcode verification checks both
 *        libmetalirconverter.dylib _IRCompilerSetCompatibilityFlags (+0x64)
 *        and D3DMetal D3DMStageCache::CompileAndLinkStage (4-word prologue).
 *        Also supports opt-in IR A/B experiment knobs (all unset by default):
 *          - SIL_SAMPLE_NAN_STAGE_MASK=<m> -> *(uint8_t*)(IRCompiler + 0x66)
 *          - SIL_IR_UNALIGNED_TYPED=0|1    -> *(uint8_t*)(IRCompiler + 0x9e)
 *          - SIL_IR_REDUCE_SINCOS=0|1      -> *(uint8_t*)(IRCompiler + 0x9c)
 *          - SIL_IR_FLOAT_TO_UNORM=0|1     -> *(uint8_t*)(IRCompiler + 0xa1)
 *          - SIL_IR_FLUSH_FRAG_NAN=0|1     -> IRCompilerFlushFragmentColorNanToZero(ir, bool)
 *          - SIL_IR_COHERENT_MASK=<m>      -> *(uint8_t*)(IRCompiler + 0x9d)
 *          - SIL_IR_COMPAT_CLEAR_MASK=<hex> (+ optional SIL_IR_COMPAT_STAGE_MASK)
 *        Yields cleanly if libmw4-runtime-arm64.dylib already patched D3DMetal.
 *
 *   2. MetalFX reactive-mask override (D3DMetal ngx::reactiveMaskMode(),
 *      unset/untouched by default):
 *        SIL_MTLFX_REACTIVE_MODE=0|1|2 overrides ngx::reactiveMaskMode() return
 *        (0=off, 1=TransparencyMask, 2=BiasCurrentColorMask) after verifying
 *        all 20 words of its ARM64 body.
 *
 *   3. winemac.so macdrv_surface_flush AB-BA deadlock guard (active on
 *      cod25-cod.exe; auto-disabled on sp24-cod.exe, BlackOpsColdWar.exe, and
 *      ModernWarfare.exe whose dedicated shims already own this hook; opt-out
 *      SIL_SURFACE_FLUSH_GUARD=0).
 *
 *   4. ntdll.so _restore_context SIGUSR1 guest-stack clobber guard (active on
 *      cod25-cod.exe; auto-disabled on sp24-cod.exe, BlackOpsColdWar.exe, and
 *      ModernWarfare.exe; opt-out SIL_SIGUSR1_GUARD=0).
 *
 *   5. Dynamic DXGI/NVAPI VRAM budget cap (opt-in via SIL_VRAM_BUDGET_MB,
 *      completely unarmed/untouched when unset or 0, e.g. >=24 GB Macs):
 *        Caps DXGIAdapter DedicatedVideoMemory / SharedSystemMemory (via C1/C2
 *        constructor post-clamp, feeding GetDesc/1/2/3 & unpackers coherently),
 *        DXGIAdapter::QueryVideoMemoryInfo (with 500 ms cached macOS
 *        kern.memorystatus_vm_pressure_level adaptive -15% WARN / -25% CRIT
 *        trimming), and nvapi::NvAPI_D3D12_QueryCpuVisibleVidmem without
 *        touching MTLDevice.recommendedMaxWorkingSetSize.
 *
 *   6. D3DMetal D3D12Device::CheckFeatureSupport real MTLDevice capability guard
 *      (opt-in SIL_CAP_FIX=1; opt-out <TITLE>_CAP_FIX=0; default 0 when unset):
 *        Strict arm64 Mach-O LC_UUID allowlist + 6-word prologue + 4-word
 *        Feature 18 verification. Queries MTLCreateSystemDefaultDevice() once
 *        for supportsDepthBoundsTesting and supportsAtomicUlongVoidMinMax
 *        (fail-closed supported if selector missing) and clears D3D12_OPTIONS2
 *        DepthBoundsTestSupported and D3D12_OPTIONS9
 *        AtomicInt64OnTypedResourceSupported / AtomicInt64OnGroupSharedSupported
 *        when hardware lacks support.
 *
 *   7. libmetalirconverter early_fragment_tests + write_texture_3d / 0-RT
 *      atomic.global guard (Fix A, opt-in SIL_EFT_W3D_FIX=1; opt-out
 *      <TITLE>_EFT_W3D_FIX=0; default 0 when unset):
 *        Strict arm64 Mach-O LC_UUID allowlist + LLVM MDNode/FunctionList
 *        layout + full 3-detour preflight & atomic rollback. Tracks per-thread
 *        DXIL::ResourceKind::Texture3D (4) writes in
 *        AIRBuilder::patchTextureWriteCore (scoped by DXIL2AIR::convert) and
 *        strips !"early_fragment_tests" from !air.fragment in
 *        AIRBuilder::convert post-hook ONLY when the fragment shader either
 *        wrote to a 3D texture OR has 0 render targets (!{}) and declares an
 *        air.atomic.global.* intrinsic (preserving OIT texture atomics,
 *        0-RT depth-only shaders, and color-RT fragment shaders).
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
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/sysctl.h>
#include <time.h>

#if !defined(__aarch64__)
#error "dx12-metal4-opt-arm64.c requires arm64"
#endif

#define IR_COMPILER_BOUNDS_CHECK_OFFSET    0x64ULL
#define IR_COMPILER_SAMPLE_NAN_OFFSET      0x66ULL
#define IR_COMPILER_COMPAT_BIT7_OFFSET     0x6aULL
#define IR_COMPILER_COMPAT_BIT8_OFFSET     0x6bULL
#define IR_COMPILER_COMPAT_BIT9_OFFSET     0x6cULL
#define IR_COMPILER_COMPAT_BIT10_OFFSET    0x6dULL
#define IR_COMPILER_REDUCE_SINCOS_OFFSET   0x9cULL
#define IR_COMPILER_COHERENT_OFFSET        0x9dULL
#define IR_COMPILER_UNALIGNED_TYPED_OFFSET 0x9eULL
#define IR_COMPILER_FLOAT_TO_UNORM_OFFSET  0xa1ULL
#define SIL_IR_COMPAT_CLEAR_SUPPORTED      0x780U
#define SIL_BC_STAGE_MASK_ALL              0x1FEU
#define SIL_BC_STAGE_MASK_GRAPHICS         0x0FEU
#define SIL_BC_STAGE_MASK_COMPUTE_ONLY     0x100U
#define SIL_BC_MAX_STAGES                  10U

typedef enum {
    SIL_TARGET_NONE = 0,
    SIL_TARGET_BO7,
    SIL_TARGET_BO6,
    SIL_TARGET_COLDWAR,
    SIL_TARGET_MW19,
    SIL_TARGET_MWII,
    SIL_TARGET_MWIII,
    SIL_TARGET_VANGUARD,
    SIL_TARGET_OPTIN,
    SIL_TARGET_TEST
} sil_target_kind_t;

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

/* Assembly trampoline entry points (dx12-metal4-opt-arm64.S) */
extern void sil_m4_stage_bc_tramp(void);
extern void sil_m4_restore_context_check_tramp(void);
extern void sil_m4_dxgi_ctor_c1_tramp(void);
extern void sil_m4_dxgi_ctor_c2_tramp(void);
extern void sil_m4_dxgi_query_vram_tramp(void);
extern void sil_m4_nvapi_vidmem_tramp(void);
extern void sil_m4_cfs_tramp(void);
extern void sil_m4_dxil2air_convert_tramp(void);
extern void sil_m4_tex_write_core_tramp(void);
extern void sil_m4_airbuilder_convert_tramp(void);

typedef struct {
    uint64_t budget;
    uint64_t current_usage;
    uint64_t available_for_reservation;
    uint64_t current_reservation;
} sil_dxgi_vram_info_t;

typedef void (*sil_ir_set_bool_fn)(void *, bool);

/* C helpers called from dx12-metal4-opt-arm64.S (and exported for offline unit tests) */
void sil_m4_stage_bc_apply_c(void *ir_compiler, uint32_t stage);
__attribute__((visibility("default"))) void *sil_m4_clamp_dxgi_adapter(void *adapter);
__attribute__((visibility("default"))) int32_t sil_m4_post_query_vram(
    void *adapter, uint32_t group, sil_dxgi_vram_info_t *info, int32_t hr);
__attribute__((visibility("default"))) int32_t sil_m4_post_nvapi_vidmem(
    uint64_t *p_total, uint64_t *p_free, int32_t rc);
__attribute__((visibility("default"))) int32_t sil_m4_post_check_feature_support(
    void *dev, uint32_t feat, void *data, uint32_t sz, int32_t hr);
__attribute__((visibility("default"))) uint64_t sil_m4_dxil2air_convert_enter(void);
__attribute__((visibility("default"))) void sil_m4_dxil2air_convert_exit(uint64_t prev_state);
__attribute__((visibility("default"))) void sil_m4_mark_wrote_tex3d_c(void);
__attribute__((visibility("default"))) int sil_m4_should_strip_eft(
    uint32_t wrote3d, int empty_rt_tuple, int has_air_atomic_global_decl);
__attribute__((visibility("default"))) void sil_m4_post_airbuilder_convert_c(void *air_builder, uint32_t ok);

/* Shared globals referenced by dx12-metal4-opt-arm64.S and offline tests */
__attribute__((visibility("default"))) uint64_t   g_sil_m4_orig_compile_resume     = 0;
__attribute__((visibility("default"))) uint64_t   g_sil_m4_usr1_restore_ret        = 0;
__attribute__((visibility("default"))) uint64_t   g_sil_m4_libca_3558_ret          = 0;
__attribute__((visibility("default"))) uint64_t   g_sil_m4_is_emulated_code        = 0;
__attribute__((visibility("default"))) uint64_t   g_sil_m4_restore_ctx_direct      = 0;
__attribute__((visibility("default"))) uint64_t   g_sil_m4_restore_ctx_emul        = 0;
__attribute__((visibility("default"))) uint32_t   g_sil_m4_usr1_stack_fix_hits     = 0;
__attribute__((visibility("default"))) uint64_t   g_sil_m4_dxgi_c1_resume          = 0;
__attribute__((visibility("default"))) uint64_t   g_sil_m4_dxgi_c2_resume          = 0;
__attribute__((visibility("default"))) uint64_t   g_sil_m4_dxgi_qvmi_resume        = 0;
__attribute__((visibility("default"))) uint64_t   g_sil_m4_nvapi_vidmem_resume     = 0;
__attribute__((visibility("default"))) uint64_t   g_sil_m4_cfs_resume              = 0;
__attribute__((visibility("default"))) uint64_t   g_sil_m4_dxil2air_convert_resume   = 0;
__attribute__((visibility("default"))) uint64_t   g_sil_m4_tex_write_resume          = 0;
__attribute__((visibility("default"))) uint64_t   g_sil_m4_airbuilder_convert_resume = 0;
__attribute__((visibility("default"))) uint64_t   g_sil_m4_vram_budget_bytes       = 0;
__attribute__((visibility("default"))) uint64_t   g_sil_m4_vram_shared_bytes       = 0;
__attribute__((visibility("default"))) atomic_int g_sil_m4_vram_cap_patched        = 0;
__attribute__((visibility("default"))) atomic_int g_sil_m4_nvapi_vidmem_patched    = 0;
__attribute__((visibility("default"))) atomic_int g_sil_m4_vram_pressure_override  = -1;
__attribute__((visibility("default"))) atomic_int g_sil_m4_cfs_patched             = 0;
__attribute__((visibility("default"))) atomic_int g_sil_m4_eft_w3d_patched         = 0;
__attribute__((visibility("default"))) atomic_uint_least64_t g_sil_m4_eft_w3d_stripped_cnt = 0;
__attribute__((visibility("default"))) atomic_int g_sil_m4_cap_depth_bounds_override = -1;
__attribute__((visibility("default"))) atomic_int g_sil_m4_cap_atomic64_override     = -1;

__attribute__((visibility("default"))) atomic_int g_sil_m4_ir_verified             = 0;
__attribute__((visibility("default"))) atomic_int g_sil_m4_ir_nan_verified         = 0;
__attribute__((visibility("default"))) atomic_int g_sil_m4_ir_compat_tail_verified = 0;
__attribute__((visibility("default"))) atomic_int g_sil_m4_ir_unaligned_verified   = 0;
__attribute__((visibility("default"))) atomic_int g_sil_m4_ir_sincos_verified      = 0;
__attribute__((visibility("default"))) atomic_int g_sil_m4_ir_ftu_verified         = 0;
__attribute__((visibility("default"))) atomic_int g_sil_m4_ir_coherent_verified    = 0;
__attribute__((visibility("default"))) atomic_int g_sil_m4_ir_ffn_verified         = 0;
__attribute__((visibility("default"))) atomic_int g_sil_m4_stage_bc_patched        = 0;
__attribute__((visibility("default"))) atomic_int g_sil_m4_reactive_patched        = 0;
__attribute__((visibility("default"))) atomic_int g_sil_m4_wm_flush_patched        = 0;
__attribute__((visibility("default"))) atomic_int g_sil_m4_ntdll_rc_patched        = 0;

__attribute__((visibility("default"))) uint32_t   g_sil_m4_stage_bc_mask           = SIL_BC_STAGE_MASK_COMPUTE_ONLY;
__attribute__((visibility("default"))) int        g_sil_m4_sample_nan_active       = 0;
__attribute__((visibility("default"))) uint32_t   g_sil_m4_sample_nan_mask         = SIL_BC_STAGE_MASK_ALL;
__attribute__((visibility("default"))) uint32_t   g_sil_m4_compat_clear_mask       = 0U;
__attribute__((visibility("default"))) uint32_t   g_sil_m4_compat_stage_mask       = SIL_BC_STAGE_MASK_ALL;
__attribute__((visibility("default"))) int        g_sil_m4_ir_unaligned_typed      = -1;
__attribute__((visibility("default"))) int        g_sil_m4_ir_reduce_sincos        = -1;
__attribute__((visibility("default"))) int        g_sil_m4_ir_float_to_unorm       = -1;
__attribute__((visibility("default"))) int        g_sil_m4_ir_flush_frag_nan       = -1;
__attribute__((visibility("default"))) int        g_sil_m4_ir_coherent_active      = 0;
__attribute__((visibility("default"))) uint32_t   g_sil_m4_ir_coherent_mask        = SIL_BC_STAGE_MASK_ALL;
__attribute__((visibility("default"))) int        g_sil_m4_reactive_mode           = -1;
__attribute__((visibility("default"))) int        g_sil_m4_wm_flush_enabled        = 0;
__attribute__((visibility("default"))) int        g_sil_m4_sigusr1_enabled         = 0;

/* Per-hook enable flags */
static int g_bc_mask_enabled  = 1;
static int g_stage_bc_enabled = 1;
static int g_cap_fix_enabled  = 0;
static int g_eft_w3d_enabled  = 0;
static int g_verbose          = 0;
static int g_wm_flush_explicit = 0;
static int g_sigusr1_explicit  = 0;

/* Stage BC telemetry */
static atomic_uint_least64_t g_stage_bc1[SIL_BC_MAX_STAGES];
static atomic_uint_least64_t g_stage_bc0[SIL_BC_MAX_STAGES];
static atomic_uint_least64_t g_stage_first_logged = 0;

/* Pending image headers for cross-image load-order independence */
static _Atomic(sil_ir_set_bool_fn)  g_sil_m4_ir_ffn_fn   = NULL;
static const struct mach_header_64 *g_pending_d3dm_mh    = NULL;
static intptr_t                     g_pending_d3dm_slide = 0;
static const struct mach_header_64 *g_ntdll_mh           = NULL;
static intptr_t                     g_ntdll_slide        = 0;
static const struct mach_header_64 *g_libca_mh           = NULL;
static intptr_t                     g_libca_slide        = 0;

/* Hook 3 (winemac.so) resolved pointers */
static void *(*g_wm_get_win_data)(void *hwnd)                = NULL;
static void  (*g_wm_release_win_data)(void *data)            = NULL;
static void  (*g_wm_set_view_hidden)(void *view, int hidden) = NULL;
static pthread_mutex_t *g_wm_win_data_mutex                  = NULL;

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

static int leaf_matches_exe_list(const char *leaf, const char *list)
{
    if (!leaf || !leaf[0] || !list || !list[0]) return 0;
    const char *p = list;
    while (*p) {
        while (*p == ',' || *p == ';' || *p == ':' || *p == ' ') p++;
        if (!*p) break;
        const char *st = p;
        while (*p && *p != ',' && *p != ';' && *p != ':' && *p != ' ') p++;
        size_t len = (size_t)(p - st);
        if (len > 0 && strlen(leaf) == len && strncasecmp(leaf, st, len) == 0) {
            return 1;
        }
    }
    return 0;
}

static int is_mwii_reflex_app(const char *app)
{
    if (!app || !app[0]) return 0;
    if (strncasecmp(app, "mwiii", 5) == 0) return 0;
    return (strcasecmp(app, "mwii") == 0 ||
            strncasecmp(app, "mwii-", 5) == 0 ||
            strncasecmp(app, "mwii_", 5) == 0);
}

static sil_target_kind_t detect_target_process(int *out_mw19_exe_optin)
{
    if (out_mw19_exe_optin) *out_mw19_exe_optin = 0;
    int *argcp = _NSGetArgc();
    char ***argvp = _NSGetArgv();
    if (!argcp || !argvp || !*argvp) {
        return env_is_one("SIL_METAL4_OPT_ALLOW_ANY") ? SIL_TARGET_OPTIN : SIL_TARGET_NONE;
    }
    int argc = *argcp;
    char **argv = *argvp;
    const char *extra_exe = getenv("SIL_METAL4_OPT_EXE");
    sil_target_kind_t matched = SIL_TARGET_NONE;

    for (int i = 0; i < argc && i < 16; i++) {
        if (!argv[i]) continue;
        const char *leaf = path_leaf(argv[i]);
        /* Deny-first blocklist: never activate in launchers, Wine helpers, or MW4. */
        if (strcasestr(leaf, "codCrashHandler") ||
            strcasestr(leaf, "bootstrapperCrashHandler") ||
            strcasestr(leaf, "CrashHandler") ||
            strcasestr(leaf, "ReportCodBug") ||
            strcasestr(leaf, "bootstrapper") ||
            strcasestr(leaf, "MW4DialogueKeys") ||
            strcasestr(leaf, "KronosLauncher") ||
            strcasestr(leaf, "T9ModManager") ||
            strcasestr(leaf, "steamwebhelper") ||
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
            strcasecmp(leaf, "rundll32") == 0 ||
            strcasecmp(leaf, "sp26-cod.exe") == 0) {
            return SIL_TARGET_NONE;
        }
        if (strcasecmp(leaf, "cod25-cod.exe") == 0) {
            matched = SIL_TARGET_BO7;
        } else if (strcasecmp(leaf, "sp24-cod.exe") == 0) {
            matched = SIL_TARGET_BO6;
        } else if (strcasecmp(leaf, "BlackOpsColdWar.exe") == 0) {
            matched = SIL_TARGET_COLDWAR;
        } else if (strcasecmp(leaf, "ModernWarfare.exe") == 0 ||
                   strcasecmp(leaf, "iw8-mod.exe") == 0 ||
                   strcasecmp(leaf, "game_dx12_ship_replay.exe") == 0) {
            if (leaf_matches_exe_list(leaf, extra_exe)) {
                matched = SIL_TARGET_MW19;
                if (out_mw19_exe_optin) *out_mw19_exe_optin = 1;
            } else if (env_is_one("SIL_CAP_FIX") || env_is_one("SIL_EFT_W3D_FIX")) {
                matched = SIL_TARGET_MW19;
            }
        } else if (strcasecmp(leaf, "cod22-cod.exe") == 0 ||
                   strcasecmp(leaf, "sp22-cod.exe") == 0) {
            matched = SIL_TARGET_MWII;
        } else if (strcasecmp(leaf, "cod23-cod.exe") == 0 ||
                   strcasecmp(leaf, "sp23-cod.exe") == 0) {
            matched = SIL_TARGET_MWIII;
        } else if (strcasecmp(leaf, "Vanguard.exe") == 0) {
            matched = SIL_TARGET_VANGUARD;
        } else if (strcasecmp(leaf, "cod.exe") == 0 && leaf_matches_exe_list(leaf, extra_exe)) {
            const char *app = getenv("SIL_REFLEX_APP");
            if (app && strncasecmp(app, "mwiii", 5) == 0) {
                matched = SIL_TARGET_MWIII;
            } else if (is_mwii_reflex_app(app)) {
                matched = SIL_TARGET_MWII;
            } else if (!app || !app[0]) {
                matched = SIL_TARGET_MWIII;
            } else if (matched == SIL_TARGET_NONE) {
                matched = SIL_TARGET_OPTIN;
            }
        } else if (strcasecmp(leaf, "dx12-metal4-opt-test") == 0) {
            if (matched == SIL_TARGET_NONE) matched = SIL_TARGET_TEST;
        } else if (leaf_matches_exe_list(leaf, extra_exe)) {
            if (matched == SIL_TARGET_NONE) matched = SIL_TARGET_OPTIN;
        }
    }

    if (matched == SIL_TARGET_NONE && env_is_one("SIL_METAL4_OPT_ALLOW_ANY")) {
        return SIL_TARGET_OPTIN;
    }
    return matched;
}

static int mw4_rt_flag_is_set(const char *sym_name)
{
    atomic_int *flag = (atomic_int *)dlsym(RTLD_DEFAULT, sym_name);
    if (!flag) return 0;
    return atomic_load_explicit(flag, memory_order_acquire) != 0;
}

static int bo6_ca_shim_owns_wine_guards(sil_target_kind_t target)
{
    if (env_is_zero("BO6_CROSSARCH_NOP")) return 0;
    atomic_int *active = (atomic_int *)dlsym(RTLD_DEFAULT, "g_bo6_ca_active");
    if (active && atomic_load_explicit(active, memory_order_acquire) != 0) return 1;
    if (target == SIL_TARGET_MWIII || target == SIL_TARGET_MWII ||
        target == SIL_TARGET_VANGUARD || target == SIL_TARGET_BO6) {
        const char *ins = getenv("DYLD_INSERT_LIBRARIES");
        if (ins && strstr(ins, "libbo6-crossarch-arm64.dylib") != NULL) return 1;
    }
    return 0;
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
                "[dx12-m4opt] FATAL: failed to restore RX protection at 0x%llx (kr=%d); aborting to prevent non-RX code execution\n",
                (unsigned long long)addr, (int)rkr);
        fflush(stderr);
        abort();
    }
    return (wkr == KERN_SUCCESS) ? 1 : 0;
}

static int macho_uuid_matches(const struct mach_header_64 *mh, const uint8_t expected[16])
{
    if (!mh || mh->magic != MH_MAGIC_64 || mh->cputype != CPU_TYPE_ARM64 || !expected) return 0;
    const uint8_t *start = (const uint8_t *)(mh + 1);
    const uint8_t *end   = start + mh->sizeofcmds;
    const uint8_t *p     = start;
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        if ((size_t)(end - p) < sizeof(struct load_command)) break;
        const struct load_command *lc = (const struct load_command *)p;
        if (lc->cmdsize < sizeof(*lc) || (size_t)(end - p) < lc->cmdsize) break;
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
int sil_m4_verify_words4(const uint32_t got[4], const uint32_t expected[4])
{
    return (memcmp(got, expected, 16) == 0) ? 1 : 0;
}

__attribute__((visibility("default")))
int sil_m4_verify_words2(const uint32_t got[2], const uint32_t expected[2])
{
    return (memcmp(got, expected, 8) == 0) ? 1 : 0;
}

__attribute__((visibility("default")))
int sil_m4_verify_words6(const uint32_t got[6], const uint32_t expected[6])
{
    return (memcmp(got, expected, 24) == 0) ? 1 : 0;
}

__attribute__((visibility("default")))
int sil_m4_verify_compat_tail(const uint32_t got[11])
{
    return (memcmp(got, kExpectedIRCompatTail, sizeof(kExpectedIRCompatTail)) == 0) ? 1 : 0;
}

__attribute__((visibility("default")))
int sil_m4_verify_reactive_mode_body(const uint32_t got[20])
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
    if (got[15] != 0x52834020U) return 0; /* mov    w0, #0x1a01 */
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
            fprintf(stderr, "[dx12-m4opt] unrecognized stage mask '%s'; falling back to 0x%03x\n",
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
void sil_m4_stage_bc_apply_c(void *ir_compiler, uint32_t stage)
{
    uint32_t idx = (stage < SIL_BC_MAX_STAGES - 1U) ? stage : (SIL_BC_MAX_STAGES - 1U);
    uint8_t want_bc = 1U;
    if (stage >= 1U && stage <= 8U) {
        want_bc = ((g_sil_m4_stage_bc_mask & (1U << stage)) != 0U) ? 1U : 0U;
    }

    if (ir_compiler != NULL) {
        if (g_bc_mask_enabled &&
            atomic_load_explicit(&g_sil_m4_ir_verified, memory_order_relaxed)) {
            uint8_t *bc_byte = (uint8_t *)ir_compiler + IR_COMPILER_BOUNDS_CHECK_OFFSET;
            if (*bc_byte != want_bc) {
                *bc_byte = want_bc;
            }
        }
        if (g_sil_m4_ir_flush_frag_nan >= 0) {
            sil_ir_set_bool_fn fn_ffn =
                atomic_load_explicit(&g_sil_m4_ir_ffn_fn, memory_order_acquire);
            if (fn_ffn != NULL) {
                fn_ffn(ir_compiler, g_sil_m4_ir_flush_frag_nan != 0);
            }
        }
        if (g_sil_m4_sample_nan_active &&
            atomic_load_explicit(&g_sil_m4_ir_nan_verified, memory_order_relaxed)) {
            uint8_t want_nan = 1U;
            if (stage >= 1U && stage <= 8U) {
                want_nan = ((g_sil_m4_sample_nan_mask & (1U << stage)) != 0U) ? 1U : 0U;
            }
            uint8_t *nan_byte = (uint8_t *)ir_compiler + IR_COMPILER_SAMPLE_NAN_OFFSET;
            if (*nan_byte != want_nan) {
                *nan_byte = want_nan;
            }
        }
        if (g_sil_m4_ir_unaligned_typed >= 0 &&
            atomic_load_explicit(&g_sil_m4_ir_unaligned_verified, memory_order_relaxed)) {
            uint8_t want = (uint8_t)g_sil_m4_ir_unaligned_typed;
            uint8_t *p = (uint8_t *)ir_compiler + IR_COMPILER_UNALIGNED_TYPED_OFFSET;
            if (*p != want) *p = want;
        }
        if (g_sil_m4_ir_reduce_sincos >= 0 &&
            atomic_load_explicit(&g_sil_m4_ir_sincos_verified, memory_order_relaxed)) {
            uint8_t want = (uint8_t)g_sil_m4_ir_reduce_sincos;
            uint8_t *p = (uint8_t *)ir_compiler + IR_COMPILER_REDUCE_SINCOS_OFFSET;
            if (*p != want) *p = want;
        }
        if (g_sil_m4_ir_float_to_unorm >= 0 &&
            atomic_load_explicit(&g_sil_m4_ir_ftu_verified, memory_order_relaxed)) {
            uint8_t want = (uint8_t)g_sil_m4_ir_float_to_unorm;
            uint8_t *p = (uint8_t *)ir_compiler + IR_COMPILER_FLOAT_TO_UNORM_OFFSET;
            if (*p != want) *p = want;
        }
        if (g_sil_m4_ir_coherent_active &&
            atomic_load_explicit(&g_sil_m4_ir_coherent_verified, memory_order_relaxed)) {
            uint8_t want_coh = 1U;
            if (stage >= 1U && stage <= 8U) {
                want_coh = ((g_sil_m4_ir_coherent_mask & (1U << stage)) != 0U) ? 1U : 0U;
            }
            uint8_t *p = (uint8_t *)ir_compiler + IR_COMPILER_COHERENT_OFFSET;
            if (*p != want_coh) *p = want_coh;
        }
        if (g_sil_m4_compat_clear_mask != 0U &&
            atomic_load_explicit(&g_sil_m4_ir_compat_tail_verified, memory_order_relaxed) &&
            stage >= 1U && stage <= 8U &&
            ((g_sil_m4_compat_stage_mask & (1U << stage)) != 0U)) {
            if (g_sil_m4_compat_clear_mask & 0x080U) {
                *((uint8_t *)ir_compiler + IR_COMPILER_COMPAT_BIT7_OFFSET) = 0U;
            }
            if (g_sil_m4_compat_clear_mask & 0x100U) {
                *((uint8_t *)ir_compiler + IR_COMPILER_COMPAT_BIT8_OFFSET) = 0U;
            }
            if (g_sil_m4_compat_clear_mask & 0x200U) {
                *((uint8_t *)ir_compiler + IR_COMPILER_COMPAT_BIT9_OFFSET) = 0U;
            }
            if (g_sil_m4_compat_clear_mask & 0x400U) {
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
            fprintf(stderr, "[dx12-m4opt] stage=%u (%s) -> boundsCheck=%u (mask=0x%03x)\n",
                    stage, kStageNames[idx], (unsigned)want_bc, g_sil_m4_stage_bc_mask);
            fflush(stderr);
        }
    }
}

static void log_stage_summary_atexit(void)
{
    if (!g_verbose || !atomic_load_explicit(&g_sil_m4_stage_bc_patched, memory_order_acquire)) return;
    uint64_t total = 0;
    for (uint32_t i = 0; i < SIL_BC_MAX_STAGES; i++) {
        total += atomic_load_explicit(&g_stage_bc1[i], memory_order_relaxed);
        total += atomic_load_explicit(&g_stage_bc0[i], memory_order_relaxed);
    }
    fprintf(stderr, "[dx12-m4opt] stage-bc summary mask=0x%03x total=%llu",
            g_sil_m4_stage_bc_mask, (unsigned long long)total);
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
    return safe_read(addr, got, sizeof(got)) && sil_m4_verify_words2(got, expected);
}

static int ir_hook_ready(void)
{
    if (atomic_load_explicit(&g_sil_m4_ir_verified, memory_order_acquire)) return 1;
    if (g_sil_m4_ir_flush_frag_nan >= 0 &&
        atomic_load_explicit(&g_sil_m4_ir_ffn_verified, memory_order_acquire)) {
        return 1;
    }
    return 0;
}

static void verify_metalirconverter(const struct mach_header_64 *mh, intptr_t slide)
{
    if (!atomic_load_explicit(&g_sil_m4_ir_ffn_verified, memory_order_acquire)) {
        uint64_t p_ffn = find_macho_sym(mh, slide,
                "__Z37IRCompilerFlushFragmentColorNanToZeroP10IRCompilerb");
        if (p_ffn) {
            atomic_store_explicit(&g_sil_m4_ir_ffn_fn,
                                  (sil_ir_set_bool_fn)(uintptr_t)p_ffn,
                                  memory_order_release);
            atomic_store_explicit(&g_sil_m4_ir_ffn_verified, 1, memory_order_release);
        } else if (g_sil_m4_ir_flush_frag_nan >= 0) {
            fprintf(stderr, "[dx12-m4opt] fail-closed: libmetalirconverter IRCompilerFlushFragmentColorNanToZero missing\n");
            fflush(stderr);
        }
    }

    if (atomic_load_explicit(&g_sil_m4_ir_verified, memory_order_acquire)) return;
    uint64_t p_compat = find_macho_sym(mh, slide, "_IRCompilerSetCompatibilityFlags");
    if (!p_compat) return;

    uint32_t got[23] = {0};
    if (!safe_read(p_compat, got, 16) || !sil_m4_verify_words4(got, kExpectedIRCompatPrefix)) {
        fprintf(stderr, "[dx12-m4opt] fail-closed: libmetalirconverter IRCompilerSetCompatibilityFlags mismatch\n");
        fflush(stderr);
        return;
    }

    if (safe_read(p_compat, got, 12 * sizeof(uint32_t)) &&
        got[4] == 0x0e020c20U &&
        got[5] == 0x2f07b7e0U &&
        (got[6] & 0x9F00001FU) == 0x90000008U &&
        (got[7] & 0xFFC003FFU) == 0xFD400101U &&
        got[8] == 0x2e614400U &&
        got[9] == 0x2f0797c0U &&
        got[10] == 0x0e001800U &&
        got[11] == 0xbc065000U) {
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
            atomic_store_explicit(&g_sil_m4_ir_nan_verified, 1, memory_order_release);
        }
    }

    if (safe_read(p_compat, got, sizeof(got)) && sil_m4_verify_compat_tail(&got[12])) {
        atomic_store_explicit(&g_sil_m4_ir_compat_tail_verified, 1, memory_order_release);
    }

    if (verify_ir_setter2(mh, slide,
            "__Z38IRCompilerSupportUnAlignedTypedBuffersP10IRCompilerb",
            kExpectedIRUnalignedTyped)) {
        atomic_store_explicit(&g_sil_m4_ir_unaligned_verified, 1, memory_order_release);
    }
    if (verify_ir_setter2(mh, slide,
            "__Z36IRCompilerReduceLargeSinCosArgumentsP10IRCompilerb",
            kExpectedIRReduceSinCos)) {
        atomic_store_explicit(&g_sil_m4_ir_sincos_verified, 1, memory_order_release);
    }
    if (verify_ir_setter2(mh, slide,
            "__Z27IRCompilerPatchFloatToUnormP10IRCompilerb",
            kExpectedIRFloatToUnorm)) {
        atomic_store_explicit(&g_sil_m4_ir_ftu_verified, 1, memory_order_release);
    }
    if (verify_ir_setter2(mh, slide,
            "__Z33IRCompilerSupportGloballyCoherentP10IRCompilerb",
            kExpectedIRCoherent)) {
        atomic_store_explicit(&g_sil_m4_ir_coherent_verified, 1, memory_order_release);
    }

    atomic_store_explicit(&g_sil_m4_ir_verified, 1, memory_order_release);
}

static void try_hook_d3dmetal(const struct mach_header_64 *mh, intptr_t slide)
{
    if (!g_stage_bc_enabled || atomic_load_explicit(&g_sil_m4_stage_bc_patched, memory_order_acquire)) return;
    if (mw4_rt_flag_is_set("g_mw4_rt_stage_bc_patched")) return;
    if (!ir_hook_ready()) {
        g_pending_d3dm_mh = mh;
        g_pending_d3dm_slide = slide;
        return;
    }

    uint64_t p_fn = find_macho_sym(mh, slide, kCompileAndLinkSym);
    if (!p_fn) return;

    uint32_t got[4] = {0};
    if (!safe_read(p_fn, got, sizeof(got)) || !sil_m4_verify_words4(got, kExpectedCompilePrologue)) {
        if (got[0] != 0x58000050U || got[1] != 0xD61F0200U) {
            fprintf(stderr, "[dx12-m4opt] fail-closed: D3DMetal CompileAndLinkStage prologue mismatch\n");
            fflush(stderr);
        }
        return;
    }

    g_sil_m4_orig_compile_resume = p_fn + 16ULL;
    atomic_thread_fence(memory_order_release);

    uint32_t detour[4];
    uint64_t target = (uint64_t)(uintptr_t)&sil_m4_stage_bc_tramp;
    detour[0] = 0x58000050U; /* ldr x16, .+8 */
    detour[1] = 0xD61F0200U; /* br  x16 */
    memcpy(&detour[2], &target, sizeof(target));

    if (!patch_exec_bytes(p_fn, (const uint8_t *)detour, sizeof(detour))) {
        g_sil_m4_orig_compile_resume = 0;
        return;
    }

    atomic_store_explicit(&g_sil_m4_stage_bc_patched, 1, memory_order_release);
    char extra[224];
    size_t pos = 0;
    extra[0] = '\0';
    if (g_sil_m4_sample_nan_active &&
        atomic_load_explicit(&g_sil_m4_ir_nan_verified, memory_order_relaxed)) {
        pos += (size_t)snprintf(extra + pos, sizeof(extra) - pos, " +snm=0x%03x", g_sil_m4_sample_nan_mask);
    }
    if (g_sil_m4_ir_unaligned_typed >= 0 &&
        atomic_load_explicit(&g_sil_m4_ir_unaligned_verified, memory_order_relaxed)) {
        pos += (size_t)snprintf(extra + pos, sizeof(extra) - pos, " +uat=%d", g_sil_m4_ir_unaligned_typed);
    }
    if (g_sil_m4_ir_reduce_sincos >= 0 &&
        atomic_load_explicit(&g_sil_m4_ir_sincos_verified, memory_order_relaxed)) {
        pos += (size_t)snprintf(extra + pos, sizeof(extra) - pos, " +rsc=%d", g_sil_m4_ir_reduce_sincos);
    }
    if (g_sil_m4_ir_float_to_unorm >= 0 &&
        atomic_load_explicit(&g_sil_m4_ir_ftu_verified, memory_order_relaxed) &&
        pos < sizeof(extra)) {
        int n = snprintf(extra + pos, sizeof(extra) - pos, " +ftu=%d", g_sil_m4_ir_float_to_unorm);
        if (n > 0) pos += (size_t)n < (sizeof(extra) - pos) ? (size_t)n : (sizeof(extra) - pos - 1);
    }
    if (g_sil_m4_ir_flush_frag_nan >= 0 &&
        atomic_load_explicit(&g_sil_m4_ir_ffn_verified, memory_order_relaxed) &&
        pos < sizeof(extra)) {
        int n = snprintf(extra + pos, sizeof(extra) - pos, " +ffn=%d", g_sil_m4_ir_flush_frag_nan);
        if (n > 0) pos += (size_t)n < (sizeof(extra) - pos) ? (size_t)n : (sizeof(extra) - pos - 1);
    }
    if (g_sil_m4_ir_coherent_active &&
        atomic_load_explicit(&g_sil_m4_ir_coherent_verified, memory_order_relaxed) &&
        pos < sizeof(extra)) {
        int n = snprintf(extra + pos, sizeof(extra) - pos, " +coh=0x%03x", g_sil_m4_ir_coherent_mask);
        if (n > 0) pos += (size_t)n < (sizeof(extra) - pos) ? (size_t)n : (sizeof(extra) - pos - 1);
    }
    if (g_sil_m4_compat_clear_mask != 0U &&
        atomic_load_explicit(&g_sil_m4_ir_compat_tail_verified, memory_order_relaxed) &&
        pos < sizeof(extra)) {
        (void)snprintf(extra + pos, sizeof(extra) - pos, " +cm=0x%03x@0x%03x",
                       g_sil_m4_compat_clear_mask, g_sil_m4_compat_stage_mask);
    }
    if (g_bc_mask_enabled &&
        atomic_load_explicit(&g_sil_m4_ir_verified, memory_order_relaxed)) {
        fprintf(stderr,
                "[dx12-m4opt] enabled per-stage D3DM_BOUNDS_CHECK (mask=0x%03x VS=%u FS=%u HS=%u DS=%u MS=%u AS=%u GS=%u CS=%u%s)\n",
                g_sil_m4_stage_bc_mask,
                (g_sil_m4_stage_bc_mask >> 1) & 1U, (g_sil_m4_stage_bc_mask >> 2) & 1U,
                (g_sil_m4_stage_bc_mask >> 3) & 1U, (g_sil_m4_stage_bc_mask >> 4) & 1U,
                (g_sil_m4_stage_bc_mask >> 5) & 1U, (g_sil_m4_stage_bc_mask >> 6) & 1U,
                (g_sil_m4_stage_bc_mask >> 7) & 1U, (g_sil_m4_stage_bc_mask >> 8) & 1U,
                extra);
    } else {
        fprintf(stderr, "[dx12-m4opt] enabled IR compiler overrides (%s)\n", extra[0] ? extra + 1 : "none");
    }
    fflush(stderr);
}

/* =========================================================================
 * Hook 2: MetalFX ngx::reactiveMaskMode() Override
 * ========================================================================= */

static void try_hook_d3dmetal_reactive_mode(const struct mach_header_64 *mh, intptr_t slide)
{
    if (g_sil_m4_reactive_mode < 0 || g_sil_m4_reactive_mode > 2 ||
        atomic_load_explicit(&g_sil_m4_reactive_patched, memory_order_acquire)) {
        return;
    }
    if (mw4_rt_flag_is_set("g_mw4_rt_reactive_patched")) return;

    uint64_t p_fn = find_macho_sym(mh, slide, "__ZN3ngx16reactiveMaskModeEv");
    if (!p_fn) return;

    uint32_t got[20] = {0};
    if (!safe_read(p_fn, got, sizeof(got)) || !sil_m4_verify_reactive_mode_body(got)) {
        if ((got[0] & 0xFFE0001FU) != 0x52800000U || got[1] != 0xd65f03c0U) {
            fprintf(stderr, "[dx12-m4opt] fail-closed: D3DMetal ngx::reactiveMaskMode() mismatch\n");
            fflush(stderr);
        }
        return;
    }

    uint32_t patch[2];
    patch[0] = 0x52800000U | ((uint32_t)g_sil_m4_reactive_mode << 5); /* mov w0, #<0|1|2> */
    patch[1] = 0xd65f03c0U;                                           /* ret */
    if (!patch_exec_bytes(p_fn, (const uint8_t *)patch, sizeof(patch))) {
        return;
    }

    atomic_store_explicit(&g_sil_m4_reactive_patched, 1, memory_order_release);
    fprintf(stderr, "[dx12-m4opt] overrode D3DMetal ngx::reactiveMaskMode() -> %d (SIL_MTLFX_REACTIVE_MODE=%d)\n",
            g_sil_m4_reactive_mode, g_sil_m4_reactive_mode);
    fflush(stderr);
}

/* =========================================================================
 * Hook 3: winemac.so macdrv_surface_flush AB-BA Deadlock Guard
 * ========================================================================= */

static void sil_m4_macdrv_flush_hide_view(void *hwnd)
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
    if (!g_sil_m4_wm_flush_enabled ||
        atomic_load_explicit(&g_sil_m4_wm_flush_patched, memory_order_acquire)) {
        return;
    }
    if (!g_wm_flush_explicit && bo6_ca_shim_owns_wine_guards(SIL_TARGET_NONE)) return;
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

    g_wm_get_win_data    = (void *(*)(void *))(uintptr_t)p_get;
    g_wm_release_win_data = (void (*)(void *))(uintptr_t)p_rel;
    g_wm_set_view_hidden = (void (*)(void *, int))(uintptr_t)p_hid;
    g_wm_win_data_mutex  = (pthread_mutex_t *)(uintptr_t)mutex_addr;
    atomic_thread_fence(memory_order_release);

    uint32_t patch[6];
    patch[0] = 0x58000090U; /* ldr x16, .+16 */
    patch[1] = 0xD63F0200U; /* blr x16 */
    patch[2] = 0x14000009U; /* b +0x24 (-> site + 0x2c) */
    patch[3] = 0xD503201FU; /* nop */
    uint64_t fn_va = (uint64_t)(uintptr_t)&sil_m4_macdrv_flush_hide_view;
    memcpy(&patch[4], &fn_va, 8);
    if (patch_exec_bytes(site, (const uint8_t *)patch, sizeof(patch))) {
        atomic_store_explicit(&g_sil_m4_wm_flush_patched, 1, memory_order_release);
        fprintf(stderr, "[dx12-m4opt] guarded winemac.so macdrv_surface_flush against AB-BA deadlock\n");
        fflush(stderr);
    }
}

/* =========================================================================
 * Hook 4: ntdll.so _restore_context SIGUSR1 Guest-Stack Clobber Guard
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
    if (!g_sil_m4_sigusr1_enabled ||
        atomic_load_explicit(&g_sil_m4_ntdll_rc_patched, memory_order_acquire) ||
        !g_ntdll_mh || !g_libca_mh) {
        return;
    }
    if (!g_sigusr1_explicit && bo6_ca_shim_owns_wine_guards(SIL_TARGET_NONE)) return;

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

    g_sil_m4_usr1_restore_ret   = usr1_ret & 0x0000FFFFFFFFFFFFULL;
    g_sil_m4_libca_3558_ret     = libca_ret & 0x0000FFFFFFFFFFFFULL;
    g_sil_m4_is_emulated_code   = is_emul_va;
    g_sil_m4_restore_ctx_direct = direct_va;
    g_sil_m4_restore_ctx_emul   = emul_va;
    atomic_thread_fence(memory_order_release);

    uint32_t detour[4];
    detour[0] = 0x58000050U; /* ldr x16, .+8 */
    detour[1] = 0xD61F0200U; /* br x16 */
    uint64_t tramp_va = (uint64_t)(uintptr_t)&sil_m4_restore_context_check_tramp;
    memcpy(&detour[2], &tramp_va, 8);
    if (patch_exec_bytes(site, (const uint8_t *)detour, sizeof(detour))) {
        atomic_store_explicit(&g_sil_m4_ntdll_rc_patched, 1, memory_order_release);
        fprintf(stderr, "[dx12-m4opt] guarded ntdll.so _restore_context against SIGUSR1 guest-stack clobber\n");
        fflush(stderr);
    }
}

/* =========================================================================
 * Hook 5: Dynamic DXGI / NVAPI VRAM Budget Cap (Pressure-Adaptive)
 * ========================================================================= */

#define SIL_DXGI_ADAPTER_DEDICATED_OFF   0x1c0ULL
#define SIL_DXGI_ADAPTER_SHARED_OFF      0x1d0ULL
#define SIL_VRAM_BUDGET_MIN_MB           2048ULL
#define SIL_VRAM_BUDGET_MAX_MB           131072ULL
#define SIL_VRAM_SHARED_MIN_MB           512ULL
#define SIL_VRAM_SHARED_MAX_MB           65536ULL
#define SIL_VRAM_PRESSURE_CACHE_NS       500000000ULL /* 500 ms */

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

static int sil_m4_vm_pressure_level(void)
{
    int ov = atomic_load_explicit(&g_sil_m4_vram_pressure_override, memory_order_relaxed);
    if (ov >= 0) return ov;

    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    uint64_t last = atomic_load_explicit(&g_vram_pressure_last_ns, memory_order_relaxed);
    if (last != 0 && now >= last && (now - last) < SIL_VRAM_PRESSURE_CACHE_NS) {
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

static uint64_t sil_m4_effective_vram_cap_bytes(void)
{
    uint64_t base = g_sil_m4_vram_budget_bytes;
    if (base == 0) return 0;

    int lvl = sil_m4_vm_pressure_level();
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
void *sil_m4_clamp_dxgi_adapter(void *adapter)
{
    if (!adapter || g_sil_m4_vram_budget_bytes == 0) return adapter;

    uint64_t *p_ded = (uint64_t *)((uint8_t *)adapter + SIL_DXGI_ADAPTER_DEDICATED_OFF);
    uint64_t *p_shr = (uint64_t *)((uint8_t *)adapter + SIL_DXGI_ADAPTER_SHARED_OFF);
    uint64_t ded = *p_ded;
    uint64_t shr = *p_shr;

    /* Sanity bounds (256 MiB .. 4 TiB) ensure we never clobber shifted layouts */
    if (ded >= (256ULL << 20) && ded <= (4096ULL << 30)) {
        if (ded > g_sil_m4_vram_budget_bytes) {
            *p_ded = g_sil_m4_vram_budget_bytes;
        }
    }
    if (g_sil_m4_vram_shared_bytes > 0 &&
        shr >= (256ULL << 20) && shr <= (4096ULL << 30)) {
        if (shr > g_sil_m4_vram_shared_bytes) {
            *p_shr = g_sil_m4_vram_shared_bytes;
        }
    }
    return adapter;
}

__attribute__((visibility("default")))
int32_t sil_m4_post_query_vram(void *adapter, uint32_t group, sil_dxgi_vram_info_t *info, int32_t hr)
{
    (void)adapter;
    if (hr != 0 || !info || g_sil_m4_vram_budget_bytes == 0) return hr;

    if (group == 0U) { /* DXGI_MEMORY_SEGMENT_GROUP_LOCAL */
        uint64_t cap = sil_m4_effective_vram_cap_bytes();
        if (cap > 0 && info->budget > cap) {
            info->budget = cap;
        }
        uint64_t half = info->budget >> 1;
        if (info->available_for_reservation > half) {
            info->available_for_reservation = half;
        }
    } else if (group == 1U) { /* DXGI_MEMORY_SEGMENT_GROUP_NON_LOCAL */
        uint64_t scap = g_sil_m4_vram_shared_bytes;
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
int32_t sil_m4_post_nvapi_vidmem(uint64_t *p_total, uint64_t *p_free, int32_t rc)
{
    if (rc != 0 || g_sil_m4_vram_budget_bytes == 0) return rc;

    uint64_t cap = sil_m4_effective_vram_cap_bytes();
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
    if (g_sil_m4_vram_budget_bytes == 0 ||
        atomic_load_explicit(&g_sil_m4_vram_cap_patched, memory_order_acquire)) {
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
            fprintf(stderr, "[dx12-m4opt] fail-closed: DXGIAdapter QueryVideoMemoryInfo layout mismatch\n");
            fflush(stderr);
        }
        return;
    }

    if (!install_static_detour6(p_qvmi, kExpectedDxgiQvmiPrologue,
                                sil_m4_dxgi_query_vram_tramp,
                                &g_sil_m4_dxgi_qvmi_resume)) {
        if (g_verbose) {
            fprintf(stderr, "[dx12-m4opt] fail-closed: DXGIAdapter QueryVideoMemoryInfo prologue mismatch\n");
            fflush(stderr);
        }
        return;
    }

    /* Patch DXGIAdapter C1/C2 constructors so GetDesc/1/2/3 & unpackers report
       the exact same capped DedicatedVideoMemory / SharedSystemMemory. */
    uint64_t p_c1 = find_macho_sym(mh, slide, kDxgiCtorC1Sym);
    uint64_t p_c2 = find_macho_sym(mh, slide, kDxgiCtorC2Sym);
    int c1_ok = install_static_detour6(p_c1, kExpectedDxgiCtorC1Prologue,
                                       sil_m4_dxgi_ctor_c1_tramp,
                                       &g_sil_m4_dxgi_c1_resume);
    int c2_ok = install_static_detour6(p_c2, kExpectedDxgiCtorC2Prologue,
                                       sil_m4_dxgi_ctor_c2_tramp,
                                       &g_sil_m4_dxgi_c2_resume);

    /* Optional fail-closed NVAPI parity hook */
    uint64_t p_nvapi = find_macho_sym(mh, slide, kNvapiVidmemSym);
    int nvapi_ok = install_static_detour6(p_nvapi, kExpectedNvapiVidmemPrologue,
                                          sil_m4_nvapi_vidmem_tramp,
                                          &g_sil_m4_nvapi_vidmem_resume);
    if (nvapi_ok) {
        atomic_store_explicit(&g_sil_m4_nvapi_vidmem_patched, 1, memory_order_release);
    }

    atomic_store_explicit(&g_sil_m4_vram_cap_patched, 1, memory_order_release);
    fprintf(stderr,
            "[dx12-m4opt] capped DXGI VRAM budget -> %llu MiB dedicated / %llu MiB shared (pressure-adaptive%s%s)\n",
            (unsigned long long)(g_sil_m4_vram_budget_bytes >> 20),
            (unsigned long long)(g_sil_m4_vram_shared_bytes >> 20),
            (c1_ok || c2_ok) ? ", desc" : "",
            nvapi_ok ? ", nvapi" : "");
    fflush(stderr);
}

/* =========================================================================
 * Hook 6: D3DMetal D3D12Device::CheckFeatureSupport Real MTLDevice Caps
 * ========================================================================= */

/* Verified GPTK 4.0b4 arm64 Mach-O LC_UUID allowlist (fail-closed on any other build) */
static const uint8_t kGptk40b4D3DMetalUuid[16] = {
    0x12, 0x6a, 0x1e, 0x4c, 0x1c, 0xd2, 0x31, 0x7e,
    0xbb, 0xca, 0x1c, 0xf1, 0x3d, 0x87, 0x58, 0x7e
}; /* 126A1E4C-1CD2-317E-BBCA-1CF13D87587E */

static const uint8_t kGptk40b4MetalIRConverterUuid[16] = {
    0x2c, 0x8a, 0x73, 0x77, 0x71, 0x6c, 0x33, 0xf7,
    0x9b, 0x43, 0xa5, 0x53, 0xf4, 0x37, 0x69, 0x2a
}; /* 2C8A7377-716C-33F7-9B43-A553F437692A */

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

static void sil_m4_cfs_probe_metal_once(void)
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
    if (!fn_create) {
        void *h_mtl = dlopen("/System/Library/Frameworks/Metal.framework/Metal",
                             RTLD_LAZY | RTLD_LOCAL);
        if (h_mtl) {
            fn_create = (fn_mtl_default_dev)dlsym(h_mtl, "MTLCreateSystemDefaultDevice");
        }
    }

    fn_sel_reg fn_sel      = (fn_sel_reg)dlsym(RTLD_DEFAULT, "sel_registerName");
    void *fn_msg           = dlsym(RTLD_DEFAULT, "objc_msgSend");
    fn_pool_push pool_push = (fn_pool_push)dlsym(RTLD_DEFAULT, "objc_autoreleasePoolPush");
    fn_pool_pop  pool_pop  = (fn_pool_pop)dlsym(RTLD_DEFAULT, "objc_autoreleasePoolPop");
    if (!fn_sel || !fn_msg) {
        void *h_objc = dlopen("/usr/lib/libobjc.A.dylib", RTLD_LAZY | RTLD_LOCAL);
        if (h_objc) {
            if (!fn_sel)    fn_sel    = (fn_sel_reg)dlsym(h_objc, "sel_registerName");
            if (!fn_msg)    fn_msg    = dlsym(h_objc, "objc_msgSend");
            if (!pool_push) pool_push = (fn_pool_push)dlsym(h_objc, "objc_autoreleasePoolPush");
            if (!pool_pop)  pool_pop  = (fn_pool_pop)dlsym(h_objc, "objc_autoreleasePoolPop");
        }
    }
    if (!fn_create || !fn_sel || !fn_msg) {
        return;
    }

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

static void sil_m4_cfs_get_caps(int *out_depth_bounds, int *out_atomic64)
{
    int ov_db  = atomic_load_explicit(&g_sil_m4_cap_depth_bounds_override, memory_order_relaxed);
    int ov_a64 = atomic_load_explicit(&g_sil_m4_cap_atomic64_override, memory_order_relaxed);
    if (ov_db < 0 || ov_a64 < 0) {
        pthread_once(&g_cfs_caps_once, sil_m4_cfs_probe_metal_once);
    }
    *out_depth_bounds = (ov_db >= 0) ? (ov_db != 0 ? 1 : 0) : g_cfs_hw_depth_bounds;
    *out_atomic64     = (ov_a64 >= 0) ? (ov_a64 != 0 ? 1 : 0) : g_cfs_hw_atomic64;
}

__attribute__((visibility("default")))
int32_t sil_m4_post_check_feature_support(void *dev, uint32_t feat, void *data,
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
    sil_m4_cfs_get_caps(&has_depth_bounds, &has_atomic64);

    if (feat == 18U && sz >= 8U && !has_depth_bounds) {
        uint32_t zero = 0U;
        memcpy((uint8_t *)data, &zero, sizeof(zero));
    } else if (feat == 37U && sz >= 16U && !has_atomic64) {
        uint32_t zeros[2] = { 0U, 0U };
        memcpy((uint8_t *)data + 8U, zeros, sizeof(zeros));
    }
    return hr;
}

static atomic_int g_cfs_install_attempted = 0;

static void try_hook_d3dmetal_cfs(const struct mach_header_64 *mh, intptr_t slide)
{
    if (!g_cap_fix_enabled ||
        atomic_load_explicit(&g_cfs_install_attempted, memory_order_acquire) ||
        atomic_load_explicit(&g_sil_m4_cfs_patched, memory_order_acquire)) {
        return;
    }
    if (mw4_rt_flag_is_set("g_mw4_rt_cfs_patched")) return;

    if (!macho_uuid_matches(mh, kGptk40b4D3DMetalUuid)) {
        fprintf(stderr, "[dx12-m4opt] fail-closed: D3DMetal LC_UUID mismatch (CheckFeatureSupport guard disabled)\n");
        fflush(stderr);
        atomic_store_explicit(&g_cfs_install_attempted, 1, memory_order_release);
        return;
    }

    uint64_t p_fn = find_macho_sym(mh, slide, kCfsSym);
    if (!p_fn) {
        fprintf(stderr, "[dx12-m4opt] fail-closed: D3DMetal CheckFeatureSupport symbol missing\n");
        fflush(stderr);
        atomic_store_explicit(&g_cfs_install_attempted, 1, memory_order_release);
        return;
    }

    uint32_t f18[4] = {0};
    if (!safe_read(p_fn + 0xb0ULL, f18, sizeof(f18)) ||
        !sil_m4_verify_words4(f18, kExpectedCfsFeat18)) {
        fprintf(stderr, "[dx12-m4opt] fail-closed: D3DMetal CheckFeatureSupport Feature 18 mismatch\n");
        fflush(stderr);
        atomic_store_explicit(&g_cfs_install_attempted, 1, memory_order_release);
        return;
    }

    if (!install_static_detour6(p_fn, kExpectedCfsPrologue,
                                sil_m4_cfs_tramp,
                                &g_sil_m4_cfs_resume)) {
        fprintf(stderr, "[dx12-m4opt] fail-closed: D3DMetal CheckFeatureSupport prologue mismatch\n");
        fflush(stderr);
        atomic_store_explicit(&g_cfs_install_attempted, 1, memory_order_release);
        return;
    }

    atomic_store_explicit(&g_sil_m4_cfs_patched, 1, memory_order_release);
    atomic_store_explicit(&g_cfs_install_attempted, 1, memory_order_release);

    int has_db = 1, has_a64 = 1;
    sil_m4_cfs_get_caps(&has_db, &has_a64);
    const char *cap_desc = "native";
    if (!has_db && !has_a64) {
        cap_desc = "depthBounds=0 atomic64=0";
    } else if (!has_db) {
        cap_desc = "depthBounds=0";
    } else if (!has_a64) {
        cap_desc = "atomic64=0";
    }
    fprintf(stderr, "[dx12-m4opt] guarded D3D12Device::CheckFeatureSupport (%s)\n", cap_desc);
    fflush(stderr);
}

/* =========================================================================
 * Hook 7 (Fix A): libmetalirconverter early_fragment_tests Guard
 * =========================================================================
 * Opt-in via SIL_EFT_W3D_FIX=1 (default 0 when unset; launchers preflight
 * libmetalirconverter.dylib arm64 LC_UUID and append .eft1 to
 * DIRHELPER_USER_DIR_SUFFIX). Strips !"early_fragment_tests" from !air.fragment
 * ONLY when wrote3d != 0 (DXIL::ResourceKind::Texture3D == 4) OR when the
 * fragment entry has 0 render targets (!{}) and the module declares an
 * air.atomic.global.* intrinsic (preserving OIT texture atomics, 0-RT
 * depth-only shaders, and color-RT fragment shaders).
 */

#define SIL_LLVM_MD_STRING_KIND 0U
#define SIL_LLVM_MD_TUPLE_KIND  4U

typedef struct {
    const char *data;
    size_t      len;
} sil_llvm_strref_t;

typedef struct {
    uint64_t lhs[2];
    uint64_t rhs[2];
    uint8_t  lhs_kind;
    uint8_t  rhs_kind;
    uint8_t  pad[6];
} sil_llvm_twine_t;

_Static_assert(offsetof(sil_llvm_twine_t, lhs_kind) == 0x20, "LLVM Twine lhs_kind must be at +0x20");

typedef void *(*sil_llvm_mod_get_named_md_fn)(const void *mod, const sil_llvm_twine_t *name);
typedef uint32_t (*sil_llvm_nmd_num_ops_fn)(const void *nmd);
typedef void *(*sil_llvm_nmd_get_op_fn)(const void *nmd, uint32_t idx);
typedef void  (*sil_llvm_nmd_set_op_fn)(void *nmd, uint32_t idx, void *mdnode);
typedef void *(*sil_llvm_mdtuple_get_impl_fn)(void *ctx, void *const *elems, size_t count,
                                              uint32_t storage_type, bool should_create);
typedef sil_llvm_strref_t (*sil_llvm_mdstring_get_str_fn)(const void *mdstr);
typedef sil_llvm_strref_t (*sil_llvm_val_get_name_fn)(const void *val);
typedef bool (*sil_llvm_gv_is_decl_fn)(const void *gv);

static struct {
    sil_llvm_mod_get_named_md_fn mod_get_named_md;
    sil_llvm_nmd_num_ops_fn      nmd_num_ops;
    sil_llvm_nmd_get_op_fn       nmd_get_op;
    sil_llvm_nmd_set_op_fn       nmd_set_op;
    sil_llvm_mdtuple_get_impl_fn mdtuple_get_impl;
    sil_llvm_mdstring_get_str_fn mdstring_get_str;
    sil_llvm_val_get_name_fn     val_get_name;
    sil_llvm_gv_is_decl_fn       gv_is_decl;
} g_sil_llvm_api;

static atomic_int g_eft_install_attempted = 0;

/* Per-thread write_texture_3d tracking (zero cross-thread races under concurrent compilation) */
static _Thread_local uint32_t g_tls_wrote_tex3d = 0;

static const char *kDxil2AirConvertSym =
    "__ZN8DXIL2AIR7convertERK24DXIL2AIRCompilerSettingsR18IRShaderReflectionP8ABLayoutS6_"
    "RKNSt3__16vectorINS7_12basic_stringIcNS7_11char_traitsIcEENS7_9allocatorIcEEEENSC_ISE_EEEE"
    "PNS7_10unique_ptrI7IRErrorNS7_14default_deleteISK_EEEE";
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

static inline sil_llvm_twine_t sil_twine_cstr(const char *s)
{
    sil_llvm_twine_t t;
    memset(&t, 0, sizeof(t));
    t.lhs[0]   = (uint64_t)(uintptr_t)s;
    t.lhs_kind = 3U;
    t.rhs_kind = 1U;
    return t;
}

static inline int sil_strref_equals(sil_llvm_strref_t sr, const char *s)
{
    size_t slen = strlen(s);
    return (sr.data != NULL && sr.len == slen && memcmp(sr.data, s, slen) == 0) ? 1 : 0;
}

static inline int sil_strref_starts_with(sil_llvm_strref_t sr, const char *pfx)
{
    size_t plen = strlen(pfx);
    return (sr.data != NULL && sr.len >= plen && memcmp(sr.data, pfx, plen) == 0) ? 1 : 0;
}

__attribute__((visibility("default")))
int sil_m4_should_strip_eft(uint32_t wrote3d, int empty_rt_tuple, int has_air_atomic_global_decl)
{
    return (wrote3d != 0U || (empty_rt_tuple && has_air_atomic_global_decl)) ? 1 : 0;
}

static int sil_m4_module_has_air_atomic_global_decl(const void *mod)
{
    if (!mod || !g_sil_llvm_api.gv_is_decl || !g_sil_llvm_api.val_get_name) return 0;
    const void *fn_sent = (const uint8_t *)mod + 0x18;
    const void *fn_node = *(const void *const *)((const uint8_t *)mod + 0x20);
    uint32_t guard = 0U;
    while (fn_node && fn_node != fn_sent && guard++ < 65536U) {
        const void *fn = (const uint8_t *)fn_node - 0x38;
        fn_node = *(const void *const *)((const uint8_t *)fn_node + 0x08);
        if (!g_sil_llvm_api.gv_is_decl(fn)) continue;
        sil_llvm_strref_t nm = g_sil_llvm_api.val_get_name(fn);
        if (sil_strref_starts_with(nm, "air.atomic.global.")) {
            return 1;
        }
    }
    return 0;
}

__attribute__((visibility("default")))
uint64_t sil_m4_dxil2air_convert_enter(void)
{
    uint64_t prev = (uint64_t)g_tls_wrote_tex3d;
    g_tls_wrote_tex3d = 0U;
    return prev;
}

__attribute__((visibility("default")))
void sil_m4_dxil2air_convert_exit(uint64_t prev_state)
{
    g_tls_wrote_tex3d = (uint32_t)prev_state;
}

__attribute__((visibility("default")))
void sil_m4_mark_wrote_tex3d_c(void)
{
    g_tls_wrote_tex3d = 1U;
}

static void sil_m4_strip_early_fragment_tests(void *mod, void *ctx, uint32_t wrote3d)
{
    if (!mod || !ctx) return;
    sil_llvm_twine_t nm_frag = sil_twine_cstr("air.fragment");
    void *nmd = g_sil_llvm_api.mod_get_named_md(mod, &nm_frag);
    if (!nmd) return;

    int has_atomic_global = -1;
    uint32_t n_entries = g_sil_llvm_api.nmd_num_ops(nmd);
    for (uint32_t ei = 0; ei < n_entries; ei++) {
        void *md_tuple = g_sil_llvm_api.nmd_get_op(nmd, ei);
        if (!md_tuple) continue;

        uint32_t nops = *(const uint32_t *)((const uint8_t *)md_tuple + 0x08);
        if (nops == 0U || nops > 64U) continue;
        void *const *ops = (void *const *)((const uint8_t *)md_tuple - (size_t)nops * 8ULL);

        void *filtered[64];
        uint32_t out_n = 0U;
        int has_eft = 0;
        for (uint32_t j = 0; j < nops; j++) {
            void *op = ops[j];
            if (op && (*(const uint8_t *)op == SIL_LLVM_MD_STRING_KIND)) {
                sil_llvm_strref_t sr = g_sil_llvm_api.mdstring_get_str(op);
                if (sil_strref_equals(sr, "early_fragment_tests")) {
                    has_eft = 1;
                    continue;
                }
            }
            filtered[out_n++] = op;
        }
        if (!has_eft) continue;

        int empty_rt_tuple = 0;
        if (nops >= 2U && ops[1] != NULL &&
            (*(const uint8_t *)ops[1] == SIL_LLVM_MD_TUPLE_KIND)) {
            uint32_t rt_nops = *(const uint32_t *)((const uint8_t *)ops[1] + 0x08);
            if (rt_nops == 0U) {
                empty_rt_tuple = 1;
            }
        }

        int has_ag = 0;
        if (wrote3d == 0U && empty_rt_tuple) {
            if (has_atomic_global < 0) {
                has_atomic_global = sil_m4_module_has_air_atomic_global_decl(mod);
            }
            has_ag = has_atomic_global;
        }

        if (!sil_m4_should_strip_eft(wrote3d, empty_rt_tuple, has_ag)) {
            continue;
        }

        void *new_tuple = g_sil_llvm_api.mdtuple_get_impl(ctx, filtered, (size_t)out_n, 0U, true);
        if (new_tuple) {
            g_sil_llvm_api.nmd_set_op(nmd, ei, new_tuple);
            uint64_t cnt = atomic_fetch_add_explicit(&g_sil_m4_eft_w3d_stripped_cnt, 1ULL,
                                                     memory_order_relaxed) + 1ULL;
            if (g_verbose || cnt <= 4ULL) {
                fprintf(stderr,
                        "[dx12-m4opt] stripped early_fragment_tests from %s fragment shader (#%llu)\n",
                        wrote3d ? "write_texture_3d" : "0RT+atomic.global",
                        (unsigned long long)cnt);
                fflush(stderr);
            }
        }
    }
}

__attribute__((visibility("default")))
void sil_m4_post_airbuilder_convert_c(void *air_builder, uint32_t ok)
{
    if (!air_builder || (ok & 1U) == 0U) return;
    if (!g_eft_w3d_enabled ||
        !atomic_load_explicit(&g_sil_m4_eft_w3d_patched, memory_order_relaxed)) {
        return;
    }

    void *mod = *(void *const *)((const uint8_t *)air_builder + 0xa8);
    void *ctx = *(void *const *)((const uint8_t *)air_builder + 0xb0);
    if (!mod || !ctx) return;

    sil_m4_strip_early_fragment_tests(mod, ctx, g_tls_wrote_tex3d);
}

static int resolve_llvm_eft_api(const struct mach_header_64 *mh, intptr_t slide)
{
    /* Verify LLVM MDTuple internal operand layout directly from MDNode::replaceOperandWith */
    uint64_t p_md_rep = find_macho_sym(mh, slide, "__ZN4llvm6MDNode18replaceOperandWithEjPNS_8MetadataE");
    uint32_t w_md[2] = {0};
    if (!p_md_rep ||
        !safe_read(p_md_rep + 0x0cULL, w_md, sizeof(w_md)) ||
        w_md[0] != 0xb9400808U || /* ldr w8, [x0, #0x8] */
        w_md[1] != 0xcb080c08U) { /* sub x8, x0, x8, lsl #3 */
        return 0;
    }

    g_sil_llvm_api.mod_get_named_md = (sil_llvm_mod_get_named_md_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZNK4llvm6Module16getNamedMetadataERKNS_5TwineE");
    g_sil_llvm_api.nmd_num_ops = (sil_llvm_nmd_num_ops_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZNK4llvm11NamedMDNode14getNumOperandsEv");
    g_sil_llvm_api.nmd_get_op = (sil_llvm_nmd_get_op_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZNK4llvm11NamedMDNode10getOperandEj");
    g_sil_llvm_api.nmd_set_op = (sil_llvm_nmd_set_op_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZN4llvm11NamedMDNode10setOperandEjPNS_6MDNodeE");
    g_sil_llvm_api.mdtuple_get_impl = (sil_llvm_mdtuple_get_impl_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZN4llvm7MDTuple7getImplERNS_11LLVMContextENS_8ArrayRefIPNS_8MetadataEEENS4_11StorageTypeEb");
    g_sil_llvm_api.mdstring_get_str = (sil_llvm_mdstring_get_str_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZNK4llvm8MDString9getStringEv");
    g_sil_llvm_api.val_get_name = (sil_llvm_val_get_name_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZNK4llvm5Value7getNameEv");
    g_sil_llvm_api.gv_is_decl = (sil_llvm_gv_is_decl_fn)(uintptr_t)
        find_macho_sym(mh, slide, "__ZNK4llvm11GlobalValue13isDeclarationEv");

    return (g_sil_llvm_api.mod_get_named_md && g_sil_llvm_api.nmd_num_ops &&
            g_sil_llvm_api.nmd_get_op && g_sil_llvm_api.nmd_set_op &&
            g_sil_llvm_api.mdtuple_get_impl && g_sil_llvm_api.mdstring_get_str &&
            g_sil_llvm_api.val_get_name && g_sil_llvm_api.gv_is_decl) ? 1 : 0;
}

static void sil_m4_isolate_eft_fail_closed_suffix(void)
{
    const char *sfx = getenv("DIRHELPER_USER_DIR_SUFFIX");
    if (!sfx || !sfx[0] || strstr(sfx, ".eft1") == NULL) return;

    const char kTag[] = ".eft0fb";
    const size_t tlen = sizeof(kTag) - 1;
    size_t slen = strlen(sfx);
    if (slen >= tlen && memcmp(sfx + slen - tlen, kTag, tlen) == 0) {
        return;
    }
    size_t keep = slen;
    if (keep + tlen >= 240) {
        keep = 239 - tlen;
    }
    char next_sfx[248];
    memcpy(next_sfx, sfx, keep);
    memcpy(next_sfx + keep, kTag, tlen + 1);
    if (setenv("DIRHELPER_USER_DIR_SUFFIX", next_sfx, 1) != 0) {
        fprintf(stderr, "[dx12-m4opt] warning: failed to append .eft0fb to DIRHELPER_USER_DIR_SUFFIX\n");
        fflush(stderr);
    }
}

static void try_hook_metalirconverter_eft_w3d(const struct mach_header_64 *mh, intptr_t slide)
{
    if (!g_eft_w3d_enabled ||
        atomic_load_explicit(&g_eft_install_attempted, memory_order_acquire) ||
        atomic_load_explicit(&g_sil_m4_eft_w3d_patched, memory_order_acquire)) {
        return;
    }
    if (mw4_rt_flag_is_set("g_mw4_rt_eft_w3d_patched")) return;

    if (!macho_uuid_matches(mh, kGptk40b4MetalIRConverterUuid)) {
        fprintf(stderr, "[dx12-m4opt] fail-closed: libmetalirconverter LC_UUID mismatch (Fix A disabled)\n");
        fflush(stderr);
        goto fail_closed;
    }

    if (!resolve_llvm_eft_api(mh, slide)) {
        fprintf(stderr, "[dx12-m4opt] fail-closed: libmetalirconverter LLVM metadata API/layout mismatch (Fix A disabled)\n");
        fflush(stderr);
        goto fail_closed;
    }

    uint64_t p_d2a_conv = find_macho_sym(mh, slide, kDxil2AirConvertSym);
    uint64_t p_ab_conv  = find_macho_sym(mh, slide, kAirBuilderConvertSym);
    uint64_t p_ab_c1    = find_macho_sym(mh, slide, kDxilAirBuilderC1Sym);
    uint64_t p_twc      = find_macho_sym(mh, slide, kTexWriteCoreSym);

    /* Verify AIRBuilder::convert Module/FunctionList (+0x60..+0x68, +0xb4, +0xc0) and DXILAIRBuilder::C1 (+0xa8/+0xb0) */
    uint32_t w_ab_mod[3] = {0}, w_ab_next = 0, w_ab_fn = 0, w_ab_ctor = 0;
    if (!p_d2a_conv || !p_ab_conv || !p_ab_c1 || !p_twc ||
        !safe_read(p_ab_conv + 0x60ULL, w_ab_mod, sizeof(w_ab_mod)) ||
        w_ab_mod[0] != 0xf9405408U || /* ldr x8, [x0, #0xa8] */
        w_ab_mod[1] != 0x91006116U || /* add x22, x8, #0x18 */
        w_ab_mod[2] != 0xf9401117U || /* ldr x23, [x8, #0x20] */
        !safe_read(p_ab_conv + 0xb4ULL, &w_ab_next, 4) || w_ab_next != 0xf94006f7U || /* ldr x23, [x23, #0x8] */
        !safe_read(p_ab_conv + 0xc0ULL, &w_ab_fn, 4) || w_ab_fn != 0xd100e2f5U ||     /* sub x21, x23, #0x38 */
        !safe_read(p_ab_c1 + 0xa8ULL, &w_ab_ctor, 4) || w_ab_ctor != 0xa90a8402U) {   /* stp x2, x1, [x0, #0xa8] */
        fprintf(stderr, "[dx12-m4opt] fail-closed: libmetalirconverter AIRBuilder layout mismatch (Fix A disabled)\n");
        fflush(stderr);
        goto fail_closed;
    }

    /* Verify patchTextureWriteCore TexWriteInfo->Resource (+0x58) and ResourceKind (+0x64) layout */
    uint32_t w_res = 0, w_kind = 0, w_cmp = 0;
    if (!safe_read(p_twc + 0x48ULL, &w_res, 4) || w_res != 0xf9402cb9U || /* ldr x25, [x5, #0x58] */
        !safe_read(p_twc + 0xf0ULL, &w_kind, 4) || w_kind != 0x38464f73U || /* ldrb w19, [x27, #0x64]! */
        !safe_read(p_twc + 0x110ULL, &w_cmp, 4) || w_cmp != 0x71002a7fU) { /* cmp w19, #0xa */
        fprintf(stderr, "[dx12-m4opt] fail-closed: libmetalirconverter patchTextureWriteCore layout mismatch (Fix A disabled)\n");
        fflush(stderr);
        goto fail_closed;
    }

    /* Preflight ALL 3 detour prologues BEFORE writing a single executable byte */
    if (!preflight_static_detour6(p_d2a_conv, kExpectedDxil2AirConvertPrologue) ||
        !preflight_static_detour6(p_ab_conv, kExpectedAirBuilderConvertPrologue) ||
        !preflight_static_detour6(p_twc, kExpectedTexWriteCorePrologue)) {
        fprintf(stderr, "[dx12-m4opt] fail-closed: libmetalirconverter detour prologue mismatch (Fix A disabled)\n");
        fflush(stderr);
        goto fail_closed;
    }

    /* Atomic 3-detour install with full rollback of detours 0..N-1 on any partial failure */
    if (!install_static_detour6(p_d2a_conv, kExpectedDxil2AirConvertPrologue,
                                sil_m4_dxil2air_convert_tramp,
                                &g_sil_m4_dxil2air_convert_resume)) {
        fprintf(stderr, "[dx12-m4opt] fail-closed: libmetalirconverter DXIL2AIR::convert detour write failed\n");
        fflush(stderr);
        goto fail_closed;
    }
    if (!install_static_detour6(p_ab_conv, kExpectedAirBuilderConvertPrologue,
                                sil_m4_airbuilder_convert_tramp,
                                &g_sil_m4_airbuilder_convert_resume)) {
        if (!rollback_static_detour6(p_d2a_conv, kExpectedDxil2AirConvertPrologue,
                                     &g_sil_m4_dxil2air_convert_resume)) {
            fprintf(stderr, "[dx12-m4opt] FATAL: failed to roll back DXIL2AIR::convert detour; aborting\n");
            fflush(stderr);
            abort();
        }
        fprintf(stderr, "[dx12-m4opt] fail-closed: libmetalirconverter AIRBuilder::convert detour write failed (rolled back)\n");
        fflush(stderr);
        goto fail_closed;
    }
    if (!install_static_detour6(p_twc, kExpectedTexWriteCorePrologue,
                                sil_m4_tex_write_core_tramp,
                                &g_sil_m4_tex_write_resume)) {
        int rb1 = rollback_static_detour6(p_ab_conv, kExpectedAirBuilderConvertPrologue,
                                          &g_sil_m4_airbuilder_convert_resume);
        int rb2 = rollback_static_detour6(p_d2a_conv, kExpectedDxil2AirConvertPrologue,
                                          &g_sil_m4_dxil2air_convert_resume);
        if (!rb1 || !rb2) {
            fprintf(stderr, "[dx12-m4opt] FATAL: failed to roll back libmetalirconverter detours; aborting\n");
            fflush(stderr);
            abort();
        }
        fprintf(stderr, "[dx12-m4opt] fail-closed: libmetalirconverter patchTextureWriteCore detour write failed (rolled back)\n");
        fflush(stderr);
        goto fail_closed;
    }

    atomic_store_explicit(&g_sil_m4_eft_w3d_patched, 1, memory_order_release);
    atomic_store_explicit(&g_eft_install_attempted, 1, memory_order_release);
    fprintf(stderr, "[dx12-m4opt] guarded early_fragment_tests+write_texture_3d (libmetalirconverter)\n");
    fflush(stderr);
    return;

fail_closed:
    sil_m4_isolate_eft_fail_closed_suffix();
    atomic_store_explicit(&g_eft_install_attempted, 1, memory_order_release);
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
    if (g_stage_bc_enabled && !atomic_load_explicit(&g_sil_m4_stage_bc_patched, memory_order_acquire)) {
        if ((!atomic_load_explicit(&g_sil_m4_ir_verified, memory_order_acquire) ||
             !atomic_load_explicit(&g_sil_m4_ir_ffn_verified, memory_order_acquire)) &&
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

    /* Hook 2: D3DMetal ngx::reactiveMaskMode() override */
    if (g_sil_m4_reactive_mode >= 0 &&
        !atomic_load_explicit(&g_sil_m4_reactive_patched, memory_order_acquire) &&
        strcasestr(fname, "D3DMetal.framework") &&
        !strcasestr(fname, "libmetalirconverter") &&
        !strcasestr(fname, "libdxcompiler") &&
        !strcasestr(fname, "libdxilconv") &&
        !strcasestr(fname, "libdxccontainer")) {
        try_hook_d3dmetal_reactive_mode(mh64, slide);
    }

    /* Hook 5: D3DMetal dynamic DXGI/NVAPI VRAM budget cap */
    if (g_sil_m4_vram_budget_bytes > 0 &&
        !atomic_load_explicit(&g_sil_m4_vram_cap_patched, memory_order_acquire) &&
        strcasestr(fname, "D3DMetal.framework") &&
        !strcasestr(fname, "libmetalirconverter") &&
        !strcasestr(fname, "libdxcompiler") &&
        !strcasestr(fname, "libdxilconv") &&
        !strcasestr(fname, "libdxccontainer")) {
        try_hook_d3dmetal_vram_budget(mh64, slide);
    }

    /* Hook 6: D3DMetal D3D12Device::CheckFeatureSupport real MTLDevice caps guard */
    if (g_cap_fix_enabled &&
        !atomic_load_explicit(&g_cfs_install_attempted, memory_order_acquire) &&
        !atomic_load_explicit(&g_sil_m4_cfs_patched, memory_order_acquire) &&
        strcasestr(fname, "D3DMetal.framework") &&
        !strcasestr(fname, "libmetalirconverter") &&
        !strcasestr(fname, "libdxcompiler") &&
        !strcasestr(fname, "libdxilconv") &&
        !strcasestr(fname, "libdxccontainer")) {
        try_hook_d3dmetal_cfs(mh64, slide);
    }

    /* Hook 7: libmetalirconverter early_fragment_tests + write_texture_3d guard (Fix A) */
    if (g_eft_w3d_enabled &&
        !atomic_load_explicit(&g_eft_install_attempted, memory_order_acquire) &&
        strcasestr(fname, "libmetalirconverter.dylib")) {
        try_hook_metalirconverter_eft_w3d(mh64, slide);
    }

    /* Hook 3: winemac.so */
    if (g_sil_m4_wm_flush_enabled &&
        !atomic_load_explicit(&g_sil_m4_wm_flush_patched, memory_order_acquire) &&
        strcasestr(fname, "winemac.so")) {
        try_patch_winemac_deadlock(mh64, slide);
    }

    /* Hook 4: ntdll.so + libcrossarchitecture.so */
    if (g_sil_m4_sigusr1_enabled &&
        !atomic_load_explicit(&g_sil_m4_ntdll_rc_patched, memory_order_acquire)) {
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
}

__attribute__((constructor))
static void dx12_metal4_opt_init(void)
{
    int mw19_exe_optin = 0;
    sil_target_kind_t target = detect_target_process(&mw19_exe_optin);
    if (target == SIL_TARGET_NONE) return;

    int mw19_m4opt_off    = 0;
    int mw19_stage_bc_off = 0;
    int mw19_cap_fix_off  = 0;
    int mw19_eft_w3d_off  = 0;
    if (target == SIL_TARGET_MW19) {
        const char *app = getenv("SIL_REFLEX_APP");
        if (app && strcasecmp(app, "iw8x") == 0) {
            mw19_m4opt_off    = env_is_zero("IW8X_METAL4_OPT") || !mw19_exe_optin;
            mw19_stage_bc_off = env_is_zero("IW8X_STAGE_BC");
            mw19_cap_fix_off  = env_is_zero("IW8X_CAP_FIX");
            mw19_eft_w3d_off  = env_is_zero("IW8X_EFT_W3D_FIX");
        } else if (app && strcasecmp(app, "iw8mod") == 0) {
            mw19_m4opt_off    = env_is_zero("IW8MOD_METAL4_OPT") || !mw19_exe_optin;
            mw19_stage_bc_off = env_is_zero("IW8MOD_STAGE_BC");
            mw19_cap_fix_off  = env_is_zero("IW8MOD_CAP_FIX");
            mw19_eft_w3d_off  = env_is_zero("IW8MOD_EFT_W3D_FIX");
        } else if (app && strcasecmp(app, "mw19") == 0) {
            mw19_m4opt_off    = env_is_zero("MW19_METAL4_OPT") || !mw19_exe_optin;
            mw19_stage_bc_off = env_is_zero("MW19_STAGE_BC");
            mw19_cap_fix_off  = env_is_zero("MW19_CAP_FIX");
            mw19_eft_w3d_off  = env_is_zero("MW19_EFT_W3D_FIX");
        } else {
            mw19_m4opt_off    = env_is_zero("IW8MOD_METAL4_OPT") || env_is_zero("MW19_METAL4_OPT") || !mw19_exe_optin;
            mw19_stage_bc_off = env_is_zero("IW8MOD_STAGE_BC") || env_is_zero("MW19_STAGE_BC");
            mw19_cap_fix_off  = env_is_zero("IW8MOD_CAP_FIX") || env_is_zero("MW19_CAP_FIX");
            mw19_eft_w3d_off  = env_is_zero("IW8MOD_EFT_W3D_FIX") || env_is_zero("MW19_EFT_W3D_FIX");
        }
    }

    int title_m4opt_off =
        (target == SIL_TARGET_BO7      && env_is_zero("BO7_METAL4_OPT")) ||
        (target == SIL_TARGET_BO6      && env_is_zero("BO6_METAL4_OPT")) ||
        (target == SIL_TARGET_COLDWAR  && env_is_zero("COLDWAR_METAL4_OPT")) ||
        (target == SIL_TARGET_MWII     && env_is_zero("MWII_METAL4_OPT")) ||
        (target == SIL_TARGET_MWIII    && env_is_zero("MWIII_METAL4_OPT")) ||
        (target == SIL_TARGET_VANGUARD && env_is_zero("VANGUARD_METAL4_OPT")) ||
        mw19_m4opt_off;
    int m4opt_off = env_is_zero("SIL_METAL4_OPT") || title_m4opt_off;

    int title_cap_fix_off =
        (target == SIL_TARGET_BO7      && env_is_zero("BO7_CAP_FIX")) ||
        (target == SIL_TARGET_BO6      && env_is_zero("BO6_CAP_FIX")) ||
        (target == SIL_TARGET_COLDWAR  && (env_is_zero("COLDWAR_CAP_FIX") || env_is_zero("CW_CAP_FIX"))) ||
        (target == SIL_TARGET_MWII     && env_is_zero("MWII_CAP_FIX")) ||
        (target == SIL_TARGET_MWIII    && env_is_zero("MWIII_CAP_FIX")) ||
        (target == SIL_TARGET_VANGUARD && env_is_zero("VANGUARD_CAP_FIX")) ||
        mw19_cap_fix_off;

    int title_eft_w3d_off =
        (target == SIL_TARGET_BO7      && env_is_zero("BO7_EFT_W3D_FIX")) ||
        (target == SIL_TARGET_BO6      && env_is_zero("BO6_EFT_W3D_FIX")) ||
        (target == SIL_TARGET_COLDWAR  && (env_is_zero("COLDWAR_EFT_W3D_FIX") || env_is_zero("CW_EFT_W3D_FIX"))) ||
        (target == SIL_TARGET_MWII     && env_is_zero("MWII_EFT_W3D_FIX")) ||
        (target == SIL_TARGET_MWIII    && env_is_zero("MWIII_EFT_W3D_FIX")) ||
        (target == SIL_TARGET_VANGUARD && env_is_zero("VANGUARD_EFT_W3D_FIX")) ||
        mw19_eft_w3d_off;

    /* Hook 6 (CheckFeatureSupport real MTLDevice caps) & Hook 7 (early_fragment_tests +
     * write_texture_3d): both default 0 when unset and activate ONLY when explicitly
     * set to 1 (and not disabled by per-title opt-out), staying independent of
     * SIL_METAL4_OPT=0 / <TITLE>_METAL4_OPT=0 (which disable Hooks 1-5 only). */
    g_cap_fix_enabled = env_is_one("SIL_CAP_FIX") && !title_cap_fix_off;
    g_eft_w3d_enabled = env_is_one("SIL_EFT_W3D_FIX") && !title_eft_w3d_off;

    g_verbose = env_is_one("SIL_METAL4_OPT_VERBOSE") || env_is_one("SIL_BC_STAGE_VERBOSE");

    if (!m4opt_off) {
        int title_stage_bc_off =
            (target == SIL_TARGET_BO7      && env_is_zero("BO7_STAGE_BC")) ||
            (target == SIL_TARGET_BO6      && env_is_zero("BO6_STAGE_BC")) ||
            (target == SIL_TARGET_COLDWAR  && env_is_zero("COLDWAR_STAGE_BC")) ||
            (target == SIL_TARGET_MWII     && env_is_zero("MWII_STAGE_BC")) ||
            (target == SIL_TARGET_MWIII    && env_is_zero("MWIII_STAGE_BC")) ||
            (target == SIL_TARGET_VANGUARD && env_is_zero("VANGUARD_STAGE_BC")) ||
            mw19_stage_bc_off;

        g_bc_mask_enabled = !env_is_zero("SIL_STAGE_BC") &&
                            !title_stage_bc_off &&
                            !env_is_zero("D3DM_BOUNDS_CHECK");

        /* Hooks 3 & 4 (winemac.so AB-BA + ntdll.so SIGUSR1) default ON for BO7/MWII/MWIII/Vanguard(standalone)/opt-in/test,
           and auto-disabled for BO6/Cold War/MW19 or whenever libbo6-crossarch-arm64.dylib is co-loaded
           (single-owner isolation, preventing load-order conflicts if inserted ahead of that shim). */
        int bo6_owns = bo6_ca_shim_owns_wine_guards(target);
        int default_wine_guards = (!bo6_owns &&
                                   (target == SIL_TARGET_BO7 ||
                                    target == SIL_TARGET_MWII ||
                                    target == SIL_TARGET_MWIII ||
                                    target == SIL_TARGET_VANGUARD ||
                                    target == SIL_TARGET_OPTIN ||
                                    target == SIL_TARGET_TEST)) ? 1 : 0;
        int ov_wm  = parse_opt_bool_env("SIL_SURFACE_FLUSH_GUARD");
        int ov_sig = parse_opt_bool_env("SIL_SIGUSR1_GUARD");
        g_wm_flush_explicit = (ov_wm >= 0) ? 1 : 0;
        g_sigusr1_explicit  = (ov_sig >= 0) ? 1 : 0;
        g_sil_m4_wm_flush_enabled = (ov_wm  >= 0) ? ov_wm  : default_wine_guards;
        g_sil_m4_sigusr1_enabled  = (ov_sig >= 0) ? ov_sig : default_wine_guards;

        const char *nan_env = getenv("SIL_SAMPLE_NAN_STAGE_MASK");
        if (nan_env && nan_env[0]) {
            g_sil_m4_sample_nan_mask = parse_stage_mask(nan_env,
                                                        SIL_BC_STAGE_MASK_ALL,
                                                        SIL_BC_STAGE_MASK_ALL);
            g_sil_m4_sample_nan_active = 1;
        }

        g_sil_m4_ir_unaligned_typed = parse_opt_bool_env("SIL_IR_UNALIGNED_TYPED");
        g_sil_m4_ir_reduce_sincos   = parse_opt_bool_env("SIL_IR_REDUCE_SINCOS");
        g_sil_m4_ir_float_to_unorm  = parse_opt_bool_env("SIL_IR_FLOAT_TO_UNORM");
        g_sil_m4_ir_flush_frag_nan  = parse_opt_bool_env("SIL_IR_FLUSH_FRAG_NAN");
        const char *coh_env = getenv("SIL_IR_COHERENT_MASK");
        if (coh_env && coh_env[0]) {
            g_sil_m4_ir_coherent_mask = parse_stage_mask(coh_env,
                                                         SIL_BC_STAGE_MASK_ALL,
                                                         SIL_BC_STAGE_MASK_ALL);
            g_sil_m4_ir_coherent_active = 1;
        }

        g_sil_m4_compat_clear_mask = parse_opt_compat_clear_env("SIL_IR_COMPAT_CLEAR_MASK");
        if (g_sil_m4_compat_clear_mask != 0U) {
            const char *cms_env = getenv("SIL_IR_COMPAT_STAGE_MASK");
            g_sil_m4_compat_stage_mask = parse_stage_mask(cms_env,
                                                          SIL_BC_STAGE_MASK_ALL,
                                                          SIL_BC_STAGE_MASK_ALL);
        }

        g_sil_m4_reactive_mode = parse_opt_reactive_mode_env("SIL_MTLFX_REACTIVE_MODE");

        /* Hook 5: Dynamic DXGI/NVAPI VRAM budget cap (opt-in via SIL_VRAM_BUDGET_MB;
           unset or 0 leaves Hook 5 completely unarmed). */
        const char *vram_env = getenv("SIL_VRAM_BUDGET_MB");
        if (!vram_env || !vram_env[0]) {
            if (target == SIL_TARGET_BO7)           vram_env = getenv("BO7_VRAM_BUDGET_MB");
            else if (target == SIL_TARGET_BO6)      vram_env = getenv("BO6_VRAM_BUDGET_MB");
            else if (target == SIL_TARGET_MWII)     vram_env = getenv("MWII_VRAM_BUDGET_MB");
            else if (target == SIL_TARGET_MWIII)    vram_env = getenv("MWIII_VRAM_BUDGET_MB");
            else if (target == SIL_TARGET_VANGUARD) vram_env = getenv("VANGUARD_VRAM_BUDGET_MB");
            else if (target == SIL_TARGET_COLDWAR) {
                vram_env = getenv("COLDWAR_VRAM_BUDGET_MB");
                if (!vram_env || !vram_env[0]) vram_env = getenv("CW_VRAM_BUDGET_MB");
            } else if (target == SIL_TARGET_MW19) {
                const char *app = getenv("SIL_REFLEX_APP");
                if (app && strcasecmp(app, "iw8x") == 0) {
                    vram_env = getenv("IW8X_VRAM_BUDGET_MB");
                } else if (app && strcasecmp(app, "iw8mod") == 0) {
                    vram_env = getenv("IW8MOD_VRAM_BUDGET_MB");
                } else if (app && strcasecmp(app, "mw19") == 0) {
                    vram_env = getenv("MW19_VRAM_BUDGET_MB");
                } else {
                    vram_env = getenv("IW8MOD_VRAM_BUDGET_MB");
                    if (!vram_env || !vram_env[0]) vram_env = getenv("MW19_VRAM_BUDGET_MB");
                }
            }
        }
        uint64_t vram_mb = parse_u64_range_str(vram_env, SIL_VRAM_BUDGET_MIN_MB, SIL_VRAM_BUDGET_MAX_MB);
        if (vram_mb > 0) {
            g_sil_m4_vram_budget_bytes = vram_mb << 20;
            uint64_t shared_mb = parse_u64_range_str(getenv("SIL_VRAM_SHARED_MB"),
                                                     SIL_VRAM_SHARED_MIN_MB, SIL_VRAM_SHARED_MAX_MB);
            if (shared_mb == 0) {
                shared_mb = vram_mb / 3ULL;
                if (shared_mb < 1024ULL) shared_mb = 1024ULL;
                if (shared_mb > 2048ULL) shared_mb = 2048ULL;
            }
            if (shared_mb > vram_mb) shared_mb = vram_mb;
            g_sil_m4_vram_shared_bytes = shared_mb << 20;
        }

        int any_extra_ir = g_sil_m4_sample_nan_active ||
                           (g_sil_m4_ir_unaligned_typed >= 0) ||
                           (g_sil_m4_ir_reduce_sincos >= 0) ||
                           (g_sil_m4_ir_float_to_unorm >= 0) ||
                           (g_sil_m4_ir_flush_frag_nan >= 0) ||
                           g_sil_m4_ir_coherent_active ||
                           (g_sil_m4_compat_clear_mask != 0U);
        g_stage_bc_enabled = g_bc_mask_enabled || any_extra_ir;
    } else {
        g_bc_mask_enabled  = 0;
        g_stage_bc_enabled = 0;
    }

    int any_hook = g_stage_bc_enabled || (g_sil_m4_reactive_mode >= 0) ||
                   (g_sil_m4_vram_budget_bytes > 0) ||
                   g_sil_m4_wm_flush_enabled || g_sil_m4_sigusr1_enabled ||
                   g_cap_fix_enabled || g_eft_w3d_enabled;
    if (!any_hook) return;

    if (g_stage_bc_enabled) {
        const char *bc_env = getenv("SIL_BC_STAGE_MASK");
        if (!bc_env || !bc_env[0]) {
            if (target == SIL_TARGET_BO7)           bc_env = getenv("BO7_BC_STAGE_MASK");
            else if (target == SIL_TARGET_BO6)      bc_env = getenv("BO6_BC_STAGE_MASK");
            else if (target == SIL_TARGET_MWII)     bc_env = getenv("MWII_BC_STAGE_MASK");
            else if (target == SIL_TARGET_MWIII)    bc_env = getenv("MWIII_BC_STAGE_MASK");
            else if (target == SIL_TARGET_VANGUARD) bc_env = getenv("VANGUARD_BC_STAGE_MASK");
            else if (target == SIL_TARGET_COLDWAR)  bc_env = getenv("COLDWAR_BC_STAGE_MASK");
            else if (target == SIL_TARGET_MW19) {
                const char *app = getenv("SIL_REFLEX_APP");
                if (app && strcasecmp(app, "iw8x") == 0) {
                    bc_env = getenv("IW8X_BC_STAGE_MASK");
                } else if (app && strcasecmp(app, "iw8mod") == 0) {
                    bc_env = getenv("IW8MOD_BC_STAGE_MASK");
                } else if (app && strcasecmp(app, "mw19") == 0) {
                    bc_env = getenv("MW19_BC_STAGE_MASK");
                } else {
                    bc_env = getenv("IW8MOD_BC_STAGE_MASK");
                    if (!bc_env || !bc_env[0]) bc_env = getenv("MW19_BC_STAGE_MASK");
                }
            }
        }
        g_sil_m4_stage_bc_mask = parse_stage_mask(bc_env,
                                                  SIL_BC_STAGE_MASK_COMPUTE_ONLY,
                                                  SIL_BC_STAGE_MASK_ALL);
        atexit(log_stage_summary_atexit);
    }
    _dyld_register_func_for_add_image(on_image_added);
}
