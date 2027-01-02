/*
 * Siliconium: Standalone DX12 / D3DMetal "Siliconium Metal Reflex" interposer
 * (ARM64 CrossArchitecture + x86_64 Rosetta 2).
 *
 * Clean-room MIT implementation providing:
 *   1. True Just-In-Time GPU-Backpressure Sleep (NvAPI_D3D_Sleep) driven by
 *      zero-offset public Metal 4 (MTL4CommitOptions.addFeedbackHandler:) /
 *      Metal 3 (MTLCommandBuffer.addCompletedHandler:) GPU completion telemetry
 *      in dx12-reflex-metal4-arm64.m, with adaptive slack & GPU bubble backoff
 *      (kill switch: SIL_REFLEX_JIT=0).
 *   2. Precision halved mach_wait_until() (<= 8 ms interruptible steps down to
 *      < 500 us) + short <= 150 us CLOCK_UPTIME_RAW yield/pause finish.
 *   3. macOS Reflex Boost: unprivileged Mach TASK_OVERRIDE_QOS_POLICY
 *      (LATENCY_QOS_TIER_0 + THROUGHPUT_QOS_TIER_0) + QOS_CLASS_USER_INTERACTIVE
 *      on bLowLatencyBoost == 1 while app is active, cleanly restored on
 *      bLowLatencyBoost == 0 or resign-active (kill switch: SIL_REFLEX_BOOST=0).
 *   4. Real NvAPI_D3D_GetLatency (64-frame rolling microsecond NVAPI
 *      NV_LATENCY_RESULT_PARAMS ring, fail-closed version & stub verification).
 *   5. 500 FPS splash-screen clamp (0 < minimumIntervalUs < 2500 clamped to
 *      display refresh interval; kill switch: SIL_REFLEX_SPLASH_CLAMP=0) and
 *      optional ProMotion/refresh thermal-state divisor cap (SIL_THERMAL_CAP=1,
 *      default OFF).
 *   6. Post-DXGISwapChain::Present1 tail pacing, 500 ms Metal 3/4 Frame
 *      Generation yield & focus-return 100 ms pipeline drain, strict executable
 *      leaf allowlist, BO6 Inv #13 double-hook guard, pure static W^X
 *      trampolines (zero mmap / MAP_JIT), and optional CoreAudio eCapture
 *      Direct Scanout guard (MW4 SP default suppress; BO7 MP voice ON by
 *      default per Inv #17).
 */

#include <crt_externs.h>
#include <dlfcn.h>
#include <errno.h>
#include <libkern/OSCacheControl.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/mach_vm.h>
#include <mach/task_policy.h>
#include <math.h>
#include <os/lock.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>

#if defined(SIL_BO6_EMBEDDED_REFLEX)
#if !defined(__aarch64__)
#error "SIL_BO6_EMBEDDED_REFLEX is only supported on arm64"
#endif
#define SIL_RFX_TAG                 "[bo6-ca]"
#define SIL_RFX_SET_SLEEP_C         bo6_nvapi_set_sleep_mode_c
#define SIL_RFX_GET_STATUS_C        bo6_nvapi_get_sleep_status_c
#define SIL_RFX_SLEEP_C             bo6_nvapi_sleep_c
#define SIL_RFX_GET_LATENCY_C       bo6_nvapi_get_latency_c
#define SIL_RFX_PRESENT_HEAD_C      bo6_reflex_present_head_c
#define SIL_RFX_PRESENT_TAIL_C      bo6_reflex_present_tail_c
#define SIL_RFX_NOTE_FG_C           bo6_reflex_note_fg_c
#define SIL_RFX_SET_SLEEP_TRAMP     bo6_nvapi_set_sleep_mode_tramp
#define SIL_RFX_GET_STATUS_TRAMP    bo6_nvapi_get_sleep_status_tramp
#define SIL_RFX_SLEEP_TRAMP         bo6_nvapi_sleep_tramp
#define SIL_RFX_GET_LATENCY_TRAMP   bo6_nvapi_get_latency_tramp
#define SIL_RFX_PRESENT1_TRAMP      bo6_present1_tramp
#define SIL_RFX_FG_MPL_TRAMP        bo6_fg_mpl_tramp
#define SIL_RFX_FG_MTL_TRAMP        bo6_fg_mtl_tramp
#define SIL_RFX_ORIG_PRES1_RESUME   g_bo6_orig_present1_resume
#define SIL_RFX_ORIG_FG_MPL_RESUME  g_bo6_orig_fg_mpl_resume
#define SIL_RFX_ORIG_FG_MTL_RESUME  g_bo6_orig_fg_mtl_resume
#else
#define SIL_RFX_TAG                 "[dx12-reflex]"
#define SIL_RFX_SET_SLEEP_C         dx12_nvapi_set_sleep_mode_c
#define SIL_RFX_GET_STATUS_C        dx12_nvapi_get_sleep_status_c
#define SIL_RFX_SLEEP_C             dx12_nvapi_sleep_c
#define SIL_RFX_GET_LATENCY_C       dx12_nvapi_get_latency_c
#define SIL_RFX_PRESENT_HEAD_C      dx12_reflex_present_head_c
#define SIL_RFX_PRESENT_TAIL_C      dx12_reflex_present_tail_c
#define SIL_RFX_NOTE_FG_C           dx12_reflex_note_fg_c
#define SIL_RFX_SET_SLEEP_TRAMP     dx12_nvapi_set_sleep_mode_tramp
#define SIL_RFX_GET_STATUS_TRAMP    dx12_nvapi_get_sleep_status_tramp
#define SIL_RFX_SLEEP_TRAMP         dx12_nvapi_sleep_tramp
#define SIL_RFX_GET_LATENCY_TRAMP   dx12_nvapi_get_latency_tramp
#define SIL_RFX_PRESENT1_TRAMP      dx12_present1_tramp
#define SIL_RFX_FG_MPL_TRAMP        dx12_fg_mpl_tramp
#define SIL_RFX_FG_MTL_TRAMP        dx12_fg_mtl_tramp
#define SIL_RFX_ORIG_PRES1_RESUME   g_dx12_orig_present1_resume
#define SIL_RFX_ORIG_FG_MPL_RESUME  g_dx12_orig_fg_mpl_resume
#define SIL_RFX_ORIG_FG_MTL_RESUME  g_dx12_orig_fg_mtl_resume

/* Exported sentinel so sibling shims can detect active standalone Reflex hook. */
int sil_dx12_reflex_sleep_active = 0;
#endif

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

typedef struct {
    uint64_t frameID;                /* +0x00 */
    uint64_t inputSampleTime;        /* +0x08 */
    uint64_t simStartTime;           /* +0x10 */
    uint64_t simEndTime;             /* +0x18 */
    uint64_t renderSubmitStartTime;  /* +0x20 */
    uint64_t renderSubmitEndTime;    /* +0x28 */
    uint64_t presentStartTime;       /* +0x30 */
    uint64_t presentEndTime;         /* +0x38 */
    uint64_t driverStartTime;        /* +0x40 */
    uint64_t driverEndTime;          /* +0x48 */
    uint64_t osRenderQueueStartTime; /* +0x50 */
    uint64_t osRenderQueueEndTime;   /* +0x58 */
    uint64_t gpuRenderStartTime;     /* +0x60 */
    uint64_t gpuRenderEndTime;       /* +0x68 */
    uint32_t gpuActiveRenderTimeUs;  /* +0x70 */
    uint32_t gpuFrameTimeUs;         /* +0x74 */
    uint8_t  rsvd[120];              /* +0x78..0xef */
} NvLatencyFrameReport;

typedef struct {
    uint32_t             version;          /* +0x00: 0x13c28 (MAKE_NVAPI_VERSION(0x3c28, 1)) */
    uint32_t             pad0;             /* +0x04 */
    NvLatencyFrameReport frameReport[64];  /* +0x08..0x3c07 (64 * 240 = 0x3c00 bytes) */
    uint8_t              rsvd[32];         /* +0x3c08..0x3c27 */
} NvLatencyResultParamsV1;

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

_Static_assert(sizeof(NvLatencyFrameReport) == 240, "NvLatencyFrameReport size");
_Static_assert(__builtin_offsetof(NvLatencyFrameReport, simStartTime) == 0x10, "simStartTime offset");
_Static_assert(__builtin_offsetof(NvLatencyFrameReport, presentStartTime) == 0x30, "presentStartTime offset");
_Static_assert(__builtin_offsetof(NvLatencyFrameReport, presentEndTime) == 0x38, "presentEndTime offset");
_Static_assert(__builtin_offsetof(NvLatencyFrameReport, gpuRenderStartTime) == 0x60, "gpuRenderStartTime offset");
_Static_assert(__builtin_offsetof(NvLatencyFrameReport, gpuRenderEndTime) == 0x68, "gpuRenderEndTime offset");
_Static_assert(__builtin_offsetof(NvLatencyFrameReport, gpuActiveRenderTimeUs) == 0x70, "gpuActiveRenderTimeUs offset");
_Static_assert(__builtin_offsetof(NvLatencyFrameReport, gpuFrameTimeUs) == 0x74, "gpuFrameTimeUs offset");
_Static_assert(sizeof(NvLatencyResultParamsV1) == 0x3c28, "NV_LATENCY_RESULT_PARAMS_V1 size");
_Static_assert(__builtin_offsetof(NvLatencyResultParamsV1, frameReport) == 0x08, "frameReport offset");
_Static_assert(sizeof(((NvLatencyResultParamsV1 *)0)->frameReport) == 0x3c00, "frameReport array byte size");

#define DX12_NV_SET_SLEEP_MODE_PARAMS_VER1   0x1002cU
#define DX12_NV_GET_SLEEP_STATUS_PARAMS_VER1 0x10088U
#define DX12_NV_LATENCY_RESULT_PARAMS_VER1   0x13c28U
#define DX12_REFLEX_MAX_INTERVAL_US          1000000U      /* >= 1 FPS safety floor */
#define DX12_REFLEX_SPLASH_THRESH_US         2500U         /* < 2500 us (>400 FPS) splash clamp (e.g. BO7 2000 us) */
#define DX12_REFLEX_SLEEP_CHUNK_NS           8000000ULL    /* <= 8 ms instant Cmd+Tab wakeup */
#define DX12_REFLEX_HALVE_STOP_NS            500000ULL     /* halve mach_wait_until down to 500 us */
#define DX12_REFLEX_SPIN_WINDOW_NS           150000ULL     /* <= 150 us yield/pause finish */
#define DX12_REFLEX_SPIN_GUARD_NS            250000ULL     /* hard upper bound on spin wall-time */
#define DX12_REFLEX_JIT_MAX_SLEEP_NS         100000000ULL  /* <= 100 ms JIT sanity clamp */
#define DX12_REFLEX_SLACK_MIN_NS             1500000ULL    /* 1.5 ms min nominal JIT slack (TBDR + jitter safe) */
#define DX12_REFLEX_SLACK_BASE_MAX_NS        3500000ULL    /* 3.5 ms max nominal JIT slack before bubble bonus */
#define DX12_REFLEX_BUBBLE_THRESH_NS         300000ULL     /* > 300 us GPU idle gap = bubble */
#define DX12_REFLEX_CADENCE_WIDEN_NS         1500000ULL    /* > 1.5 ms split-queue cadence widening = bubble */
#define DX12_REFLEX_NEAR_SUBMIT_MARGIN_NS    3000000ULL    /* 3.0 ms near-deadline window for split-queue widening */
#define DX12_REFLEX_BUBBLE_MAX_GAP_NS        50000000ULL   /* ignore > 50 ms pause/loading gaps */
#define DX12_REFLEX_BUBBLE_STEP_UP_NS        250000ULL     /* +0.25 ms gentle backoff on bubble */
#define DX12_REFLEX_BUBBLE_STEP_DN_NS        25000ULL      /* -0.025 ms gentle decay when saturated */
#define DX12_REFLEX_BUBBLE_BONUS_MAX_NS      2500000ULL    /* max adaptive bubble bonus */
#define DX12_REFLEX_SLACK_MAX_NS             (DX12_REFLEX_SLACK_BASE_MAX_NS + DX12_REFLEX_BUBBLE_BONUS_MAX_NS)
#define DX12_REFLEX_CADENCE_CLAMP_FLOOR_NS   5000000ULL    /* >= 5 ms: clamp single-frame hitch spikes to 1.5x */
#define DX12_REFLEX_FEEDBACK_STALE_NS        1000000000ULL /* 1 s stale feedback failsafe */
#define DX12_REFLEX_SUBMIT_STALE_NS          500000000ULL  /* 500 ms stale in-flight clamp */
#define DX12_REFLEX_MAX_IN_FLIGHT            8
#define DX12_REFLEX_YIELD_WINDOW_NS          500000000ULL  /* 500 ms yield to Sleep or Metal FG */
#define DX12_FG_OOF_THRESH_US                50000U        /* <= 20 FPS out-of-focus cap */
#define DX12_FG_HIATUS_FALLBACK_NS           1000000000ULL /* >= 1000 ms fallback hiatus */
#define DX12_FG_DRAIN_COOLDOWN_NS            1000000000ULL /* >= 1000 ms drain cooldown */
#define DX12_FG_DRAIN_DURATION_NS            100000000ULL  /* 100 ms evalWorker pipeline drain */
#define DX12_FG_DRAIN_CHUNK_NS               10000000ULL   /* 10 ms interruptible chunks */

#define DX12_CPU_FRAME_Q_SZ                  16U
#define DX12_INFLIGHT_RING_SZ                64U
#define DX12_LATENCY_RING_SZ                 64U
#define DX12_RETIRED_PID_RING_SZ             64U
#define DX12_SETTLED_OK_RING_SZ              16U
#define DX12_DBG_SAMPLE_CAP                  256U
#define DX12_RENDER_PROBE_MAX_PER_EPOCH      8U
#define DX12_MIN_RENDER_CB_NS                50000ULL      /* ignore < 50 us empty fence CBs */
#define DX12_DXGI_STATUS_OCCLUDED            ((int32_t)0x087A0001)

#if !defined(SIL_REFLEX_UNIT_TEST)
#if defined(__aarch64__) || defined(__x86_64__)
__attribute__((visibility("hidden"))) extern void dx12_reflex_metal_init(int debug_enabled);
__attribute__((visibility("hidden"))) extern void dx12_reflex_metal_ensure_armed(void);
__attribute__((visibility("hidden"))) extern uint32_t dx12_reflex_metal_query_display_hz(void);
#endif
#if defined(__aarch64__)
extern void SIL_RFX_SET_SLEEP_TRAMP(void);
extern void SIL_RFX_GET_STATUS_TRAMP(void);
extern void SIL_RFX_SLEEP_TRAMP(void);
extern void SIL_RFX_GET_LATENCY_TRAMP(void);
extern void SIL_RFX_PRESENT1_TRAMP(void);
extern void SIL_RFX_FG_MPL_TRAMP(void);
extern void SIL_RFX_FG_MTL_TRAMP(void);
#elif defined(__x86_64__)
extern void dx12_nvapi_qi_tramp(void);
extern void dx12_present1_tramp(void);
extern void dx12_fg_mpl_tramp(void);
extern void dx12_fg_mtl_tramp(void);
__attribute__((visibility("hidden"))) uint64_t g_dx12_orig_qi_resume = 0;
__attribute__((visibility("hidden"))) uint32_t g_dx12_x64_get_latency_ok = 0;
#else
#error "Unsupported architecture for dx12-reflex-sleep"
#endif
#endif

__attribute__((visibility("hidden"))) uint64_t SIL_RFX_ORIG_PRES1_RESUME = 0;
__attribute__((visibility("hidden"))) uint64_t SIL_RFX_ORIG_FG_MPL_RESUME = 0;
__attribute__((visibility("hidden"))) uint64_t SIL_RFX_ORIG_FG_MTL_RESUME = 0;

#if !defined(SIL_BO6_EMBEDDED_REFLEX)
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
#endif

typedef struct {
    uint64_t frame_id;
    uint64_t sim_start_ns;
    uint64_t present_start_ns;
    uint64_t present_end_ns;
    uint64_t gpu_submit_ns;
    uint64_t submit_seq;
    uint64_t inflight_gen;
    uint64_t comp_gpu_start_ns;
    uint64_t comp_gpu_end_ns;
    uint8_t  jit_slept;
    uint8_t  has_sleep_sim;
    uint8_t  submitted;
    uint8_t  completed;
    uint8_t  retired;
    uint8_t  await_tail;
    uint8_t  comp_valid;
    uint8_t  published;
    uint8_t  suppress_telemetry;
} PendingFrameRecord;

typedef struct {
    uint64_t epoch;
    uint32_t count;
    uint64_t starts_ns[DX12_RENDER_PROBE_MAX_PER_EPOCH];
} RenderProbeSlot;

/* Feature toggles (all independently env-gated). */
static int g_debug_enabled = 0;
static int g_fg_recovery_enabled = 1;
static int g_jit_enabled = 1;
static int g_auto_present_jit = 0;
static int g_jit_depth = 0;           /* default 0 = true Reflex JIT (0 queued frames ahead of active GPU) */
static int g_boost_enabled = 1;
static int g_boost_on_ll = 0;         /* optional SIL_REFLEX_BOOST_ON_LL=1: arm Mach Tier-0 QoS boost on bLowLatencyMode=1 */
static int g_splash_clamp_enabled = 1;
static int g_thermal_cap_enabled = 0; /* default OFF */

/* Hook / CoreAudio state. */
static atomic_int            g_patched = 0;
#if !defined(SIL_BO6_EMBEDDED_REFLEX)
static int                   g_mic_suppress = 0;
static int                   g_mic_is_bo7 = 0;
static int                   g_mic_forced_off = 0;
static atomic_int            g_ca_mic_patched = 0;
static wine_unix_call_fn     g_orig_ca_get_endpoint_ids = NULL;
#endif

/* Reflex sleep / FPS cap / Boost / Focus / Display / Thermal state. */
static os_unfair_lock        g_cap_lock = OS_UNFAIR_LOCK_INIT;
static atomic_uint           g_reflex_base_min_us = 0;
static atomic_uint           g_reflex_min_interval_us = 0;
static atomic_uint           g_reflex_low_latency = 0;
static atomic_uint           g_reflex_boost_req = 0;
static atomic_int            g_reflex_boost_applied = 0;
static atomic_int            g_app_active = 1;     /* optimistic active on startup (Inv #6) */
static atomic_int            g_thermal_state = 0;  /* 0=Nominal, 1=Fair, 2=Serious, 3=Critical */
static atomic_uint           g_display_hz = 60U;
static atomic_int            g_display_hz_known = 0;
static atomic_int            g_display_hz_env_locked = 0;

static atomic_uint_least64_t g_reflex_next_wake_ns = 0;
static atomic_uint_least64_t g_reflex_last_sleep_ns = 0;
static atomic_uint_least64_t g_reflex_last_fg_ns = 0;
static atomic_int            g_reflex_get_status_last = -1;
static atomic_uint           g_reflex_sleep_logged = 0;
static atomic_uint           g_reflex_sleep_paced_logged = 0;
static atomic_uint           g_reflex_present_paced_logged = 0;
static atomic_uint           g_reflex_fg_logged = 0;

/* Mach timebase cache for precision halved mach_wait_until(). */
static atomic_int            g_tb_ready = 0;
static uint32_t              g_tb_numer = 1U;
static uint32_t              g_tb_denom = 1U;

/* Boost synchronization lock + per-thread QoS save/restore & active Present1 ID. */
static os_unfair_lock        g_boost_lock = OS_UNFAIR_LOCK_INIT;
static __thread int          t_thread_boost_applied = 0;
static __thread qos_class_t  t_thread_saved_qos = QOS_CLASS_DEFAULT;
static __thread int          t_thread_saved_relprio = 0;
static __thread uint64_t     t_active_present_id = 0ULL;

/* JIT backpressure + GPU completion telemetry state. */
static os_unfair_lock        g_telemetry_lock = OS_UNFAIR_LOCK_INIT;
static atomic_uint_least64_t g_inflight_gen = 1ULL;
static atomic_int            g_presents_in_flight = 0;
static atomic_uint_least64_t g_last_present_submit_ns = 0;
static atomic_uint_least64_t g_last_gpu_end_ns = 0;
static atomic_uint_least64_t g_last_gpu_feedback_ns = 0;
static atomic_uint_least64_t g_gpu_feedback_count = 0;
static atomic_uint_least64_t g_ewma_gpu_cadence_ns = 0; /* true GPU completion cadence (inter-end, bubble-safe) */
static atomic_uint_least64_t g_ewma_gpu_active_ns = 0;  /* active GPU span (gpu_end - render_start) */
static atomic_uint_least64_t g_ewma_cpu_prep_ns = 0;
static atomic_uint_least64_t g_bubble_bonus_ns = 0;
static atomic_uint_least64_t g_bubble_count = 0;

static atomic_uint_least64_t g_pending_sim_start_ns = 0;
static atomic_uint_least64_t g_last_present_head_ns = 0;
static atomic_int            g_present_head_seen = 0;
static uint64_t              g_last_present_id = 0ULL;
static atomic_uint           g_pending_jit_slept = 0;
static atomic_uint_least64_t g_frame_id_counter = 1ULL;

/* Pending CPU frames (Present1 -> Metal submit), render probes, and in-flight GPU frames. */
static PendingFrameRecord    g_cpu_frame_q[DX12_CPU_FRAME_Q_SZ];
static uint32_t              g_cpu_q_head = 0;
static uint32_t              g_cpu_q_tail = 0;
static PendingFrameRecord    g_inflight_frames[DX12_INFLIGHT_RING_SZ];
static uint64_t              g_retired_present_ids[DX12_RETIRED_PID_RING_SZ];
static uint32_t              g_retired_pid_head = 0;
static PendingFrameRecord    g_settled_ok_frames[DX12_SETTLED_OK_RING_SZ];
static uint32_t              g_settled_ok_head = 0;
static RenderProbeSlot       g_render_probes[DX12_INFLIGHT_RING_SZ];
static atomic_uint_least64_t g_render_probe_done_epoch = 0ULL;

/* 64-frame rolling NVAPI latency report ring (oldest..newest). */
static NvLatencyFrameReport  g_lat_ring[DX12_LATENCY_RING_SZ];
static uint32_t              g_lat_ring_head = 0;
static uint32_t              g_lat_ring_count = 0;
static uint64_t              g_prev_completed_gpu_end_ns = 0;

/* Automatic FG focus-return pipeline drain state. */
static atomic_uintptr_t      g_ds_focus_gen_ptr = 0;
static atomic_int            g_ds_focus_gen_probed = 0;
static atomic_uint_least64_t g_fg_last_seen_focus_gen = 0;
static atomic_uint           g_fg_focus_drain_pending = 0;
static atomic_uint_least64_t g_fg_last_drain_ns = 0;

/* Diagnostic telemetry (locked & active ONLY when g_debug_enabled != 0). */
static os_unfair_lock        g_dbg_lock = OS_UNFAIR_LOCK_INIT;
static uint64_t              g_dbg_last_present_ns = 0;
static uint64_t              g_dbg_last_eval_ns = 0;
static uint64_t              g_dbg_window_start_ns = 0;
static uint64_t              g_dbg_stats_start_ns = 0;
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

static uint64_t              g_dbg_sim_to_gpu_us[DX12_DBG_SAMPLE_CAP];
static uint32_t              g_dbg_sim_to_gpu_cnt = 0;
static uint64_t              g_dbg_jit_sleep_sum_us = 0;
static uint32_t              g_dbg_jit_sleep_cnt = 0;

int32_t  SIL_RFX_SET_SLEEP_C(void *dev, const void *params_ptr);
int32_t  SIL_RFX_GET_STATUS_C(void *dev, void *params_ptr);
int32_t  SIL_RFX_SLEEP_C(void *dev);
int32_t  SIL_RFX_GET_LATENCY_C(void *dev, void *params_ptr);
uint64_t SIL_RFX_PRESENT_HEAD_C(void);
void     SIL_RFX_PRESENT_TAIL_C(uint64_t present_id, int32_t hr);
void     SIL_RFX_NOTE_FG_C(void);

__attribute__((visibility("hidden")))
uint64_t dx12_reflex_get_active_present_id(void);
__attribute__((visibility("hidden")))
uint64_t dx12_reflex_on_gpu_present_submitted_ex(uint64_t submit_seq,
                                                 uint64_t submit_ns,
                                                 uint64_t explicit_present_id);
__attribute__((visibility("hidden")))
uint64_t dx12_reflex_on_gpu_present_submitted(uint64_t submit_seq, uint64_t submit_ns);
__attribute__((visibility("hidden")))
void dx12_reflex_on_gpu_render_probe(uint64_t epoch, uint64_t gpu_start_ns, uint64_t gpu_end_ns);
__attribute__((visibility("hidden")))
int  dx12_reflex_epoch_has_render_probe(uint64_t epoch);
__attribute__((visibility("hidden")))
void dx12_reflex_on_gpu_present_completed_gen(uint64_t submit_seq,
                                              uint64_t inflight_gen,
                                              uint64_t render_start_ns,
                                              uint64_t present_start_ns,
                                              uint64_t gpu_end_ns,
                                              int had_error);
__attribute__((visibility("hidden")))
void dx12_reflex_on_gpu_present_completed_ex(uint64_t submit_seq,
                                             uint64_t render_start_ns,
                                             uint64_t present_start_ns,
                                             uint64_t gpu_end_ns,
                                             int had_error);
__attribute__((visibility("hidden")))
void dx12_reflex_on_gpu_present_completed(uint64_t submit_seq,
                                          uint64_t gpu_start_ns,
                                          uint64_t gpu_end_ns,
                                          int had_error);
__attribute__((visibility("hidden")))
void dx12_reflex_on_app_active_changed(int is_active);
__attribute__((visibility("hidden")))
void dx12_reflex_on_thermal_state_changed(int thermal_state);
__attribute__((visibility("hidden")))
void dx12_reflex_on_display_hz_updated(uint32_t hz);

/* --- Env helpers & strict executable leaf scoping --- */
static int env_is_zero(const char *name)
{
    const char *v = getenv(name);
    return (v && v[0] == '0' && v[1] == '\0');
}

static int env_is_truthy(const char *name)
{
    const char *v = getenv(name);
    return (v && v[0] && !(v[0] == '0' && v[1] == '\0'));
}

#if !defined(SIL_BO6_EMBEDDED_REFLEX)
static const char *path_leaf(const char *s)
{
    const char *leaf = s;
    for (const char *p = s; *p; p++) {
        if (*p == '/' || *p == '\\') leaf = p + 1;
    }
    return leaf;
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
    if (strcasecmp(leaf, "game_dx12_ship_replay.exe") == 0) {
        return env_is_zero("IW8X_REFLEX_SLEEP");
    }
    if (strcasecmp(leaf, "ModernWarfare.exe") == 0) {
        const char *app = getenv("SIL_REFLEX_APP");
        if (app && strcasecmp(app, "iw8x") == 0) {
            return env_is_zero("IW8X_REFLEX_SLEEP");
        }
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
#endif /* !SIL_BO6_EMBEDDED_REFLEX */

/* --- Pure unit-testable math: Splash Clamp, Thermal Divisor Cap, JIT Wake --- */
static uint32_t dx12_reflex_apply_splash_clamp_us(uint32_t raw_us,
                                                  uint32_t display_hz,
                                                  int splash_clamp_enabled)
{
    if (!splash_clamp_enabled) return raw_us;
    if (raw_us == 0U || raw_us >= DX12_REFLEX_SPLASH_THRESH_US) return raw_us;
    uint32_t hz = (display_hz >= 24U && display_hz <= 480U) ? display_hz : 60U;
    uint32_t display_interval_us = (1000000U + hz / 2U) / hz;
    return (raw_us < display_interval_us) ? display_interval_us : raw_us;
}

static uint32_t dx12_reflex_apply_thermal_cap_us(uint32_t eff_us,
                                                 uint32_t display_hz,
                                                 int thermal_state,
                                                 int thermal_cap_enabled)
{
    if (!thermal_cap_enabled || thermal_state < 2) return eff_us;
    uint32_t hz = (display_hz >= 24U && display_hz <= 480U) ? display_hz : 60U;
    /* ProMotion 120 Hz uses a 240 Hz (4.17 ms) cadence grid: 240/3=80, 240/4=60, 240/6=40. */
    uint32_t grid = (hz == 120U) ? 240U : hz;
    uint32_t min_div = (hz == 120U)
                           ? ((thermal_state >= 3) ? 4U : 3U)
                           : ((thermal_state >= 3) ? 3U : 2U);
    double base_fps = (double)hz;
    if (eff_us > 0U) {
        double cur_fps = 1000000.0 / (double)eff_us;
        if (cur_fps < base_fps) base_fps = cur_fps;
    }
    double scale = (thermal_state >= 3) ? 0.50 : 0.75;
    double target_fps = base_fps * scale;
    if (target_fps < 30.0) target_fps = 30.0;

    uint32_t div = (uint32_t)ceil((double)grid / target_fps);
    if (div < min_div) div = min_div;
    double snapped_fps = (double)grid / (double)div;
    if (snapped_fps < 30.0) snapped_fps = 30.0;

    uint32_t thermal_us = (uint32_t)(1000000.0 / snapped_fps + 0.5);
    if (thermal_us > DX12_REFLEX_MAX_INTERVAL_US) thermal_us = DX12_REFLEX_MAX_INTERVAL_US;
    if (eff_us == 0U || thermal_us > eff_us) return thermal_us;
    return eff_us;
}

static uint64_t dx12_reflex_compute_slack_ns(uint64_t cpu_prep_ns, uint64_t bubble_bonus_ns)
{
    uint64_t base = cpu_prep_ns / 4ULL;
    if (base < DX12_REFLEX_SLACK_MIN_NS) base = DX12_REFLEX_SLACK_MIN_NS;
    if (base > DX12_REFLEX_SLACK_BASE_MAX_NS) base = DX12_REFLEX_SLACK_BASE_MAX_NS;
    uint64_t bonus = (bubble_bonus_ns <= DX12_REFLEX_BUBBLE_BONUS_MAX_NS)
                         ? bubble_bonus_ns
                         : DX12_REFLEX_BUBBLE_BONUS_MAX_NS;
    uint64_t slack = base + bonus;
    if (slack > DX12_REFLEX_SLACK_MAX_NS) slack = DX12_REFLEX_SLACK_MAX_NS;
    return slack;
}

typedef struct {
    uint64_t now_ns;
    uint64_t fps_cap_deadline_ns;
    uint32_t low_latency_mode;
    int      jit_enabled;
    int      jit_depth;
    int      app_active;
    int      fg_active;
    int32_t  presents_in_flight;
    uint64_t last_gpu_end_ns;
    uint64_t last_gpu_feedback_ns;
    uint64_t last_present_submit_ns;
    uint64_t gpu_cadence_ns;
    uint64_t cpu_prep_ns;
    uint64_t bubble_bonus_ns;
} Dx12JitInputs;

static uint64_t dx12_reflex_compute_jit_wake_ns(const Dx12JitInputs *in, int *used_jit_out)
{
    if (used_jit_out) *used_jit_out = 0;
    if (!in) return 0ULL;

    uint64_t fps_dl = in->fps_cap_deadline_ns;
    uint64_t jit_dl = 0ULL;

    int feedback_fresh = (in->last_gpu_feedback_ns != 0ULL &&
                          (in->now_ns <= in->last_gpu_feedback_ns ||
                           (in->now_ns - in->last_gpu_feedback_ns) < DX12_REFLEX_FEEDBACK_STALE_NS));
    int submit_fresh = (in->last_present_submit_ns == 0ULL ||
                        in->now_ns <= in->last_present_submit_ns ||
                        (in->now_ns - in->last_present_submit_ns) < DX12_REFLEX_SUBMIT_STALE_NS);

    if (in->jit_enabled &&
        in->low_latency_mode &&
        in->app_active &&
        !in->fg_active &&
        in->presents_in_flight > 0 &&
        feedback_fresh &&
        submit_fresh &&
        in->gpu_cadence_ns >= 200000ULL &&
        in->gpu_cadence_ns <= 250000000ULL) {
        int32_t depth = (in->jit_depth >= 0 && in->jit_depth <= 3) ? in->jit_depth : 0;
        int32_t inflight = in->presents_in_flight;
        if (inflight > DX12_REFLEX_MAX_IN_FLIGHT) inflight = DX12_REFLEX_MAX_IN_FLIGHT;

        uint64_t base = in->last_gpu_end_ns;
        if (base == 0ULL || (in->now_ns > base && (in->now_ns - base) > in->gpu_cadence_ns * 2ULL)) {
            /* After a pause/hitch when exactly 1 frame is in flight, anchor to its
             * submit time rather than now_ns so already-elapsed GPU time is honored. */
            if (inflight == 1 &&
                in->last_present_submit_ns != 0ULL &&
                in->last_present_submit_ns <= in->now_ns) {
                base = in->last_present_submit_ns;
            } else {
                base = in->now_ns;
            }
        }
        uint64_t gpu_free_ns = 0ULL;
        if (depth == 0) {
            /* Default true Reflex JIT (0 queued frames ahead of active GPU frame):
             * on D3DMetal where steady-state in_flight == 1, predicts completion of
             * the active GPU frame(s) using true GPU completion cadence so CPU wakes
             * just in time for zero GPU starvation and minimal Sim-to-GPU latency. */
            gpu_free_ns = base + in->gpu_cadence_ns * (uint64_t)inflight;
        } else {
            /* Optional conservative mode (SIL_REFLEX_JIT_DEPTH=1..3): holds <= depth
             * queued frames, anchored to last_gpu_end_ns to avoid sawtooth hitches. */
            uint64_t queued_ahead = (inflight > depth) ? (uint64_t)(inflight - depth) : 0ULL;
            if (queued_ahead > 0ULL) {
                gpu_free_ns = base + in->gpu_cadence_ns * queued_ahead;
            }
        }

        uint64_t eff_cpu_ns = in->cpu_prep_ns;
        if (eff_cpu_ns == 0ULL) {
            eff_cpu_ns = in->gpu_cadence_ns / 2ULL;
            if (eff_cpu_ns < 500000ULL) eff_cpu_ns = 500000ULL;
            if (eff_cpu_ns > 4000000ULL) eff_cpu_ns = 4000000ULL;
        }
        uint64_t slack_ns = dx12_reflex_compute_slack_ns(eff_cpu_ns, in->bubble_bonus_ns);
        uint64_t lead_ns = eff_cpu_ns + slack_ns;

        if (gpu_free_ns > in->now_ns + lead_ns) {
            jit_dl = gpu_free_ns - lead_ns;
            if (jit_dl > in->now_ns + DX12_REFLEX_JIT_MAX_SLEEP_NS) {
                jit_dl = in->now_ns + DX12_REFLEX_JIT_MAX_SLEEP_NS;
            }
        }
    }

    if (jit_dl > in->now_ns && jit_dl > fps_dl) {
        if (used_jit_out) *used_jit_out = 1;
        return jit_dl;
    }
    return fps_dl;
}

/* --- Display Hz & effective interval sync --- */
static uint32_t query_display_hz_c(void)
{
    const char *env_hz = getenv("SIL_DISPLAY_HZ");
    if (env_hz && env_hz[0]) {
        long v = strtol(env_hz, NULL, 10);
        if (v >= 24 && v <= 480) {
            atomic_store_explicit(&g_display_hz, (uint32_t)v, memory_order_release);
            atomic_store_explicit(&g_display_hz_known, 1, memory_order_release);
            atomic_store_explicit(&g_display_hz_env_locked, 1, memory_order_release);
            return (uint32_t)v;
        }
    }
    if (atomic_load_explicit(&g_display_hz_known, memory_order_acquire)) {
        return atomic_load_explicit(&g_display_hz, memory_order_acquire);
    }

#if (defined(__aarch64__) || defined(__x86_64__)) && !defined(SIL_REFLEX_UNIT_TEST)
    uint32_t mhz = dx12_reflex_metal_query_display_hz();
    if (mhz >= 24U && mhz <= 480U) {
        atomic_store_explicit(&g_display_hz, mhz, memory_order_release);
        atomic_store_explicit(&g_display_hz_known, 1, memory_order_release);
        return mhz;
    }
#endif

    /* Thread-safe CoreGraphics fallback (only when CoreGraphics is already mapped). */
    void *cg = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
                      RTLD_LAZY | RTLD_NOLOAD);
    if (cg) {
        typedef uint32_t (*cg_main_fn)(void);
        typedef void *(*cg_copy_fn)(uint32_t);
        typedef double (*cg_rate_fn)(void *);
        typedef void (*cg_rel_fn)(void *);
        cg_main_fn fn_main = (cg_main_fn)dlsym(cg, "CGMainDisplayID");
        cg_copy_fn fn_copy = (cg_copy_fn)dlsym(cg, "CGDisplayCopyDisplayMode");
        cg_rate_fn fn_rate = (cg_rate_fn)dlsym(cg, "CGDisplayModeGetRefreshRate");
        cg_rel_fn fn_rel = (cg_rel_fn)dlsym(cg, "CGDisplayModeRelease");
        if (fn_main && fn_copy && fn_rate && fn_rel) {
            uint32_t did = fn_main();
            void *mode = fn_copy(did);
            if (mode) {
                double hz = fn_rate(mode);
                fn_rel(mode);
                if (isfinite(hz) && hz >= 24.0 && hz <= 480.0) {
                    uint32_t ihz = (uint32_t)(hz + 0.5);
                    atomic_store_explicit(&g_display_hz, ihz, memory_order_release);
                    atomic_store_explicit(&g_display_hz_known, 1, memory_order_release);
                    return ihz;
                }
            }
        }
    }
    return atomic_load_explicit(&g_display_hz, memory_order_acquire);
}

static void recompute_effective_min_interval(void)
{
    os_unfair_lock_lock(&g_cap_lock);
    uint32_t raw_base_us = atomic_load_explicit(&g_reflex_base_min_us, memory_order_acquire);
    uint32_t hz = atomic_load_explicit(&g_display_hz, memory_order_acquire);
    int thermal = atomic_load_explicit(&g_thermal_state, memory_order_acquire);
    uint32_t clamped = dx12_reflex_apply_splash_clamp_us(raw_base_us, hz, g_splash_clamp_enabled);
    uint32_t eff = dx12_reflex_apply_thermal_cap_us(clamped, hz, thermal, g_thermal_cap_enabled);
    uint32_t prev = atomic_exchange_explicit(&g_reflex_min_interval_us, eff, memory_order_acq_rel);
    if (eff == 0U || eff < prev) {
        atomic_store_explicit(&g_reflex_next_wake_ns, 0ULL, memory_order_relaxed);
    }
    os_unfair_lock_unlock(&g_cap_lock);
}

/* --- Mach Tier-0 QoS Boost (TASK_OVERRIDE_QOS_POLICY + pthread QoS) --- */
static void dx12_reflex_sync_task_boost(void)
{
    int want = (g_boost_enabled &&
                atomic_load_explicit(&g_reflex_boost_req, memory_order_acquire) != 0U &&
                atomic_load_explicit(&g_app_active, memory_order_acquire) != 0)
                   ? 1
                   : 0;
    if (want == atomic_load_explicit(&g_reflex_boost_applied, memory_order_acquire)) {
        return;
    }
    os_unfair_lock_lock(&g_boost_lock);
    want = (g_boost_enabled &&
            atomic_load_explicit(&g_reflex_boost_req, memory_order_acquire) != 0U &&
            atomic_load_explicit(&g_app_active, memory_order_acquire) != 0)
               ? 1
               : 0;
    int cur = atomic_load_explicit(&g_reflex_boost_applied, memory_order_relaxed);
    if (want != cur) {
        struct task_qos_policy qos;
        if (want) {
            qos.task_latency_qos_tier = LATENCY_QOS_TIER_0;
            qos.task_throughput_qos_tier = THROUGHPUT_QOS_TIER_0;
        } else {
            qos.task_latency_qos_tier = LATENCY_QOS_TIER_UNSPECIFIED;
            qos.task_throughput_qos_tier = THROUGHPUT_QOS_TIER_UNSPECIFIED;
        }
        kern_return_t kr = task_policy_set(mach_task_self(),
                                           TASK_OVERRIDE_QOS_POLICY,
                                           (task_policy_t)&qos,
                                           TASK_QOS_POLICY_COUNT);
        if (kr == KERN_SUCCESS) {
            atomic_store_explicit(&g_reflex_boost_applied, want, memory_order_release);
            if (g_debug_enabled) {
                fprintf(stderr, SIL_RFX_TAG " Mach Tier-0 QoS boost %s\n",
                        want ? "ENABLED" : "RESTORED");
                fflush(stderr);
            }
        }
    }
    os_unfair_lock_unlock(&g_boost_lock);
}

static void dx12_reflex_sync_thread_qos(void)
{
    int want = (g_boost_enabled &&
                atomic_load_explicit(&g_reflex_boost_req, memory_order_acquire) != 0U &&
                atomic_load_explicit(&g_app_active, memory_order_acquire) != 0)
                   ? 1
                   : 0;
    if (want && !t_thread_boost_applied) {
        qos_class_t prev_qos = QOS_CLASS_DEFAULT;
        int prev_rel = 0;
        if (pthread_get_qos_class_np(pthread_self(), &prev_qos, &prev_rel) == 0 &&
            prev_qos != QOS_CLASS_UNSPECIFIED) {
            t_thread_saved_qos = prev_qos;
            t_thread_saved_relprio = prev_rel;
        } else {
            t_thread_saved_qos = QOS_CLASS_DEFAULT;
            t_thread_saved_relprio = 0;
        }
        if (pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0) == 0) {
            t_thread_boost_applied = 1;
        }
    } else if (!want && t_thread_boost_applied) {
        if (pthread_set_qos_class_self_np(t_thread_saved_qos, t_thread_saved_relprio) != 0) {
            (void)pthread_set_qos_class_self_np(QOS_CLASS_DEFAULT, 0);
        }
        t_thread_boost_applied = 0;
    }
}

/* --- Precision halved mach_wait_until() + short ARM64 yield / x86_64 pause spin --- */
static inline void ensure_mach_timebase(void)
{
    if (__builtin_expect(atomic_load_explicit(&g_tb_ready, memory_order_acquire) != 0, 1)) {
        return;
    }
    mach_timebase_info_data_t tb = { 1U, 1U };
    (void)mach_timebase_info(&tb);
    if (tb.numer == 0U || tb.denom == 0U) {
        tb.numer = 1U;
        tb.denom = 1U;
    }
    g_tb_numer = tb.numer;
    g_tb_denom = tb.denom;
    atomic_store_explicit(&g_tb_ready, 1, memory_order_release);
}

static inline uint64_t ns_to_mach_ticks(uint64_t ns)
{
    ensure_mach_timebase();
    if (g_tb_numer == g_tb_denom) return ns;
    return (uint64_t)(((__uint128_t)ns * (uint64_t)g_tb_denom) / (uint64_t)g_tb_numer);
}

static inline void cpu_relax_yield(void)
{
#if defined(__aarch64__)
    __asm__ volatile("yield" ::: "memory");
#elif defined(__x86_64__)
    __asm__ volatile("pause" ::: "memory");
#endif
}

/* Waits until target_ns using halved mach_wait_until() steps (capped at <= 8 ms)
 * down to <= 150 us, finishing with a short CLOCK_UPTIME_RAW + yield/pause spin.
 * Re-evaluates dynamic abort conditions (cap drop, focus loss, FG, GPU drain) on
 * every step. Returns 1 if reached deadline normally, 0 if woken early by abort. */
static int dx12_reflex_sleep_until_ns(uint64_t target_ns,
                                      uint64_t base_ns,
                                      uint32_t cap_min_us,
                                      uint64_t fps_cap_deadline_ns,
                                      int is_jit_wait,
                                      uint64_t *now_out,
                                      uint64_t *cur_interval_out,
                                      uint64_t *final_deadline_out)
{
    uint64_t cur_deadline = target_ns;
    uint64_t cur_interval_ns = (uint64_t)cap_min_us * 1000ULL;
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);

    for (;;) {
        if (cap_min_us > 0U) {
            uint32_t cur_us = atomic_load_explicit(&g_reflex_min_interval_us, memory_order_acquire);
            if (cur_us == 0U || cur_us < cap_min_us) {
                if (now_out) *now_out = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                if (cur_interval_out) *cur_interval_out = cur_interval_ns;
                if (final_deadline_out) *final_deadline_out = cur_deadline;
                return 0;
            }
            cur_interval_ns = (uint64_t)cur_us * 1000ULL;
            if (base_ns != 0ULL) {
                uint64_t updated_fps_dl = base_ns + cur_interval_ns;
                if (!is_jit_wait || updated_fps_dl > cur_deadline) {
                    cur_deadline = updated_fps_dl;
                }
                fps_cap_deadline_ns = updated_fps_dl;
            }
        }

        if (is_jit_wait) {
            int active = atomic_load_explicit(&g_app_active, memory_order_acquire);
            uint32_t ll = atomic_load_explicit(&g_reflex_low_latency, memory_order_acquire);
            int32_t inflight = atomic_load_explicit(&g_presents_in_flight, memory_order_acquire);
            uint64_t last_fg = atomic_load_explicit(&g_reflex_last_fg_ns, memory_order_acquire);
            int fg_now = (last_fg != 0ULL && now >= last_fg &&
                          (now - last_fg) < DX12_REFLEX_YIELD_WINDOW_NS);
            if (!active || !ll || fg_now || inflight <= 0) {
                is_jit_wait = 0;
                if (fps_cap_deadline_ns == 0ULL || now >= fps_cap_deadline_ns) {
                    if (now_out) *now_out = now;
                    if (cur_interval_out) *cur_interval_out = cur_interval_ns;
                    if (final_deadline_out) *final_deadline_out = fps_cap_deadline_ns;
                    return 0;
                }
                cur_deadline = fps_cap_deadline_ns;
            }
        }

        now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (now >= cur_deadline) break;

        uint64_t rem = cur_deadline - now;
        if (rem > DX12_REFLEX_HALVE_STOP_NS) {
            uint64_t step = rem >> 1;
            if (step > DX12_REFLEX_SLEEP_CHUNK_NS) step = DX12_REFLEX_SLEEP_CHUNK_NS;
            uint64_t ticks = ns_to_mach_ticks(step);
            if (ticks > 0ULL) {
                (void)mach_wait_until(mach_absolute_time() + ticks);
            }
        } else if (rem > DX12_REFLEX_SPIN_WINDOW_NS) {
            uint64_t step = rem >> 1;
            if (step < 50000ULL) step = 50000ULL;
            uint64_t ticks = ns_to_mach_ticks(step);
            if (ticks > 0ULL) {
                (void)mach_wait_until(mach_absolute_time() + ticks);
            }
        } else {
            uint64_t spin_start = now;
            while (now < cur_deadline) {
                if (now >= spin_start + DX12_REFLEX_SPIN_GUARD_NS) break;
                cpu_relax_yield();
                now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            }
            break;
        }
    }

    if (now_out) *now_out = now;
    if (cur_interval_out) *cur_interval_out = cur_interval_ns;
    if (final_deadline_out) *final_deadline_out = cur_deadline;
    return 1;
}

/* --- Mach-O symbol lookup & safe memory patching --- */
#define SIL_PATCH_MAX_BYTES 32U

typedef enum {
    SIL_PATCH_ERR_DIRTY = -1, /* target modified and rollback/protection restore failed */
    SIL_PATCH_ERR_CLEAN = 0,  /* target untouched or cleanly rolled back with restored prot */
    SIL_PATCH_OK        = 1   /* target patched and final protection restored */
} SilPatchStatus;

typedef kern_return_t (*sil_vm_read_fn)(vm_map_t, mach_vm_address_t, mach_vm_size_t,
                                        mach_vm_address_t, mach_vm_size_t *);
typedef kern_return_t (*sil_vm_protect_fn)(vm_map_t, mach_vm_address_t, mach_vm_size_t,
                                           boolean_t, vm_prot_t);
typedef kern_return_t (*sil_vm_write_fn)(vm_map_t, mach_vm_address_t, vm_offset_t,
                                         mach_msg_type_number_t);
typedef void (*sil_icache_inval_fn)(void *, size_t);
typedef void (*sil_patch_fatal_fn)(const char *reason, uint64_t addr, kern_return_t kr);

static void sil_patch_fatal_abort(const char *reason, uint64_t addr, kern_return_t kr)
{
    char buf[256];
    int n = snprintf(buf, sizeof(buf),
                     SIL_RFX_TAG " FATAL: %s (addr=0x%llx kr=%d)\n",
                     reason ? reason : "failed to restore RX protection after patch",
                     (unsigned long long)addr, (int)kr);
    if (n > 0) {
        size_t wn = ((size_t)n < sizeof(buf)) ? (size_t)n : (sizeof(buf) - 1U);
        (void)write(STDERR_FILENO, buf, wn);
    }
    _exit(70);
}

static SilPatchStatus patch_bytes_with_ops(uint64_t addr, const uint8_t *bytes, size_t len,
                                           int is_exec,
                                           sil_vm_read_fn fn_read,
                                           sil_vm_protect_fn fn_protect,
                                           sil_vm_write_fn fn_write,
                                           sil_icache_inval_fn fn_icache,
                                           sil_patch_fatal_fn fn_fatal)
{
    if (len == 0 || len > SIL_PATCH_MAX_BYTES || !bytes ||
        !fn_read || !fn_protect || !fn_write) {
        return SIL_PATCH_ERR_CLEAN;
    }
    mach_vm_size_t page_sz = (mach_vm_size_t)vm_page_size;
    if (page_sz < 0x1000ULL) page_sz = 0x1000ULL;
    mach_vm_address_t page_mask = page_sz - 1ULL;
    mach_vm_address_t pg = addr & ~page_mask;
    mach_vm_size_t pgsz = ((addr + len + page_mask) & ~page_mask) - pg;
    mach_port_t self_task = mach_task_self();

    /* Save original bytes BEFORE altering protection or writing so any failed RX/R
     * restoration can immediately roll back to the exact original instructions. */
    uint8_t saved[SIL_PATCH_MAX_BYTES];
    mach_vm_size_t got = 0;
    if (fn_read(self_task, (mach_vm_address_t)addr, (mach_vm_size_t)len,
                (mach_vm_address_t)(uintptr_t)saved, &got) != KERN_SUCCESS ||
        got != (mach_vm_size_t)len) {
        return SIL_PATCH_ERR_CLEAN;
    }

    kern_return_t kr = fn_protect(self_task, pg, pgsz, FALSE,
                                  VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) {
        kr = fn_protect(self_task, pg, pgsz, FALSE, VM_PROT_READ | VM_PROT_WRITE);
        if (kr != KERN_SUCCESS) return SIL_PATCH_ERR_CLEAN;
    }

    vm_prot_t final_prot = is_exec ? (VM_PROT_READ | VM_PROT_EXECUTE) : VM_PROT_READ;
    kern_return_t wkr = fn_write(self_task, (mach_vm_address_t)addr, (vm_offset_t)bytes,
                                 (mach_msg_type_number_t)len);
    if (wkr != KERN_SUCCESS) {
        /* Write failed: target bytes were not overwritten; restore RX/R protection. */
        kern_return_t rkr = fn_protect(self_task, pg, pgsz, FALSE, final_prot);
        if (rkr == KERN_SUCCESS) {
            if (is_exec && fn_icache) {
                fn_icache((void *)(uintptr_t)addr, len);
            }
            return SIL_PATCH_ERR_CLEAN;
        }
        if (is_exec && fn_fatal) {
            fn_fatal("failed to restore RX protection after patch", addr, rkr);
        }
        return SIL_PATCH_ERR_DIRTY;
    }

    /* Restore final RX/R protection after successful write. */
    kern_return_t rkr = fn_protect(self_task, pg, pgsz, FALSE, final_prot);
    if (rkr == KERN_SUCCESS) {
        if (is_exec && fn_icache) {
            fn_icache((void *)(uintptr_t)addr, len);
        }
        return SIL_PATCH_OK;
    }

    /* Write succeeded but initial RX/R restore failed: immediately restore original
     * saved bytes while still writable, retry RX/R protection, and flush icache so
     * execution stays clean and executable. */
    kern_return_t rb_wkr = fn_write(self_task, (mach_vm_address_t)addr, (vm_offset_t)saved,
                                    (mach_msg_type_number_t)len);
    kern_return_t rb_rkr = fn_protect(self_task, pg, pgsz, FALSE, final_prot);
    if (is_exec && fn_icache) {
        fn_icache((void *)(uintptr_t)addr, len);
    }
    if (rb_wkr == KERN_SUCCESS && rb_rkr == KERN_SUCCESS) {
        return SIL_PATCH_ERR_CLEAN;
    }
    if (is_exec && fn_fatal) {
        if (rb_rkr != KERN_SUCCESS) {
            fn_fatal("failed to restore RX protection after patch", addr, rb_rkr);
        } else {
            fn_fatal("failed to roll back executable patch after RX restore failure", addr, rb_wkr);
        }
    }
    return SIL_PATCH_ERR_DIRTY;
}

static SilPatchStatus install_relay_hook_with_ops(uint64_t target_addr,
                                                  uint64_t resume_addr,
                                                  uint64_t *resume_slot,
                                                  const uint8_t *detour,
                                                  size_t detour_len,
                                                  sil_vm_read_fn fn_read,
                                                  sil_vm_protect_fn fn_protect,
                                                  sil_vm_write_fn fn_write,
                                                  sil_icache_inval_fn fn_icache,
                                                  sil_patch_fatal_fn fn_fatal)
{
    if (!resume_slot) return SIL_PATCH_ERR_CLEAN;
    *resume_slot = resume_addr;
    atomic_thread_fence(memory_order_release);
    SilPatchStatus st = patch_bytes_with_ops(target_addr, detour, detour_len, 1,
                                             fn_read, fn_protect, fn_write, fn_icache,
                                             fn_fatal);
    if (st == SIL_PATCH_ERR_CLEAN) {
        /* Target was never modified or was cleanly rolled back to exact original bytes + RX. */
        *resume_slot = 0ULL;
        atomic_thread_fence(memory_order_release);
    }
    return st;
}

#if !defined(SIL_REFLEX_UNIT_TEST)
static int safe_read(uint64_t addr, void *dst, size_t sz)
{
    mach_vm_size_t out = 0;
    return mach_vm_read_overwrite(mach_task_self(),
                                  (mach_vm_address_t)addr,
                                  (mach_vm_size_t)sz,
                                  (mach_vm_address_t)(uintptr_t)dst,
                                  &out) == KERN_SUCCESS && out == sz;
}

static SilPatchStatus patch_bytes(uint64_t addr, const uint8_t *bytes, size_t len, int is_exec)
{
    return patch_bytes_with_ops(addr, bytes, len, is_exec,
                                mach_vm_read_overwrite, mach_vm_protect,
                                mach_vm_write, sys_icache_invalidate,
                                sil_patch_fatal_abort);
}

static SilPatchStatus install_relay_hook(uint64_t target_addr, uint64_t resume_addr,
                                         uint64_t *resume_slot,
                                         const uint8_t *detour, size_t detour_len)
{
    return install_relay_hook_with_ops(target_addr, resume_addr, resume_slot,
                                       detour, detour_len,
                                       mach_vm_read_overwrite, mach_vm_protect,
                                       mach_vm_write, sys_icache_invalidate,
                                       sil_patch_fatal_abort);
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
#endif

/* --- Shared Reflex telemetry, debug stats & FG focus-return drain core --- */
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

static void insertion_sort_u64(uint64_t *a, uint32_t n)
{
    for (uint32_t i = 1; i < n; i++) {
        uint64_t v = a[i];
        uint32_t j = i;
        while (j > 0 && a[j - 1] > v) {
            a[j] = a[j - 1];
            j--;
        }
        a[j] = v;
    }
}

static void dx12_dbg_maybe_flush_stats_locked(uint64_t now)
{
    if (g_dbg_stats_start_ns == 0ULL) {
        g_dbg_stats_start_ns = now;
        return;
    }
    if (now < g_dbg_stats_start_ns || (now - g_dbg_stats_start_ns) < 1000000000ULL) {
        return;
    }
    if (g_dbg_sim_to_gpu_cnt > 0U || g_dbg_jit_sleep_cnt > 0U) {
        double p50_ms = 0.0, p95_ms = 0.0;
        if (g_dbg_sim_to_gpu_cnt > 0U) {
            uint32_t n = (g_dbg_sim_to_gpu_cnt <= DX12_DBG_SAMPLE_CAP)
                             ? g_dbg_sim_to_gpu_cnt
                             : DX12_DBG_SAMPLE_CAP;
            uint64_t sorted[DX12_DBG_SAMPLE_CAP];
            memcpy(sorted, g_dbg_sim_to_gpu_us, n * sizeof(uint64_t));
            insertion_sort_u64(sorted, n);
            p50_ms = (double)sorted[n / 2U] / 1000.0;
            uint32_t idx95 = (n * 95U) / 100U;
            if (idx95 >= n) idx95 = n - 1U;
            p95_ms = (double)sorted[idx95] / 1000.0;
        }
        double jit_avg_ms = (g_dbg_jit_sleep_cnt > 0U)
                                ? ((double)g_dbg_jit_sleep_sum_us / (1000.0 * (double)g_dbg_jit_sleep_cnt))
                                : 0.0;
        double gpu_cad_ms = (double)atomic_load_explicit(&g_ewma_gpu_cadence_ns, memory_order_relaxed) / 1e6;
        double gpu_ms = (double)atomic_load_explicit(&g_ewma_gpu_active_ns, memory_order_relaxed) / 1e6;
        uint64_t cpu_ns = atomic_load_explicit(&g_ewma_cpu_prep_ns, memory_order_relaxed);
        double cpu_ms = (double)cpu_ns / 1e6;
        uint64_t bonus_ns = atomic_load_explicit(&g_bubble_bonus_ns, memory_order_relaxed);
        double slack_ms = (double)dx12_reflex_compute_slack_ns(cpu_ns, bonus_ns) / 1e6;
        int32_t inflight = atomic_load_explicit(&g_presents_in_flight, memory_order_relaxed);
        uint64_t bubbles = atomic_load_explicit(&g_bubble_count, memory_order_relaxed);
        int boost = atomic_load_explicit(&g_reflex_boost_applied, memory_order_relaxed);
        uint32_t cur_us = atomic_load_explicit(&g_reflex_min_interval_us, memory_order_relaxed);

        fprintf(stderr,
                SIL_RFX_TAG " stats 1s: sim_to_gpu_p50_ms=%.2f sim_to_gpu_p95_ms=%.2f "
                "gpu_cad_ms=%.2f gpu_ms=%.2f cpu_prep_ms=%.2f jit_sleep_ms=%.2f in_flight=%d "
                "bubbles=%llu boost=%d slack_ms=%.2f minIntervalUs=%u\n",
                p50_ms, p95_ms, gpu_cad_ms, gpu_ms, cpu_ms, jit_avg_ms, (int)inflight,
                (unsigned long long)bubbles, boost, slack_ms, (unsigned)cur_us);
        fflush(stderr);
    }
    g_dbg_stats_start_ns = now;
    g_dbg_sim_to_gpu_cnt = 0U;
    g_dbg_jit_sleep_sum_us = 0ULL;
    g_dbg_jit_sleep_cnt = 0U;
}

static void dx12_dbg_maybe_flush_locked(uint64_t now)
{
    dx12_dbg_maybe_flush_stats_locked(now);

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
                SIL_RFX_TAG " cadence 2s: presents=%u (short<4ms=%u min=%.1fms avg=%.1fms max=%.1fms) "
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
            fprintf(stderr, SIL_RFX_TAG " post-drain Evaluate dt=%.1fms\n", (double)dt_us / 1000.0);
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
            fprintf(stderr, SIL_RFX_TAG " post-drain Present1 dt=%.1fms\n", (double)dt_us / 1000.0);
            fflush(stderr);
        }
    }
    g_dbg_last_present_ns = now;
    dx12_dbg_maybe_flush_locked(now);
    os_unfair_lock_unlock(&g_dbg_lock);
}

static void dx12_dbg_record_sim_to_gpu(uint64_t now, uint64_t sim_to_gpu_us)
{
    if (!g_debug_enabled) return;
    os_unfair_lock_lock(&g_dbg_lock);
    if (sim_to_gpu_us > 0ULL && sim_to_gpu_us < 2000000ULL) {
        if (g_dbg_sim_to_gpu_cnt < DX12_DBG_SAMPLE_CAP) {
            g_dbg_sim_to_gpu_us[g_dbg_sim_to_gpu_cnt++] = sim_to_gpu_us;
        }
    }
    dx12_dbg_maybe_flush_stats_locked(now);
    os_unfair_lock_unlock(&g_dbg_lock);
}

static void dx12_dbg_record_jit_sleep(uint64_t now, uint64_t slept_ns)
{
    if (!g_debug_enabled) return;
    os_unfair_lock_lock(&g_dbg_lock);
    g_dbg_jit_sleep_sum_us += slept_ns / 1000ULL;
    g_dbg_jit_sleep_cnt++;
    dx12_dbg_maybe_flush_stats_locked(now);
    os_unfair_lock_unlock(&g_dbg_lock);
}

/* --- Telemetry callbacks invoked from dx12-reflex-metal4-arm64.m (or unit tests) --- */
static inline void dx12_decrement_inflight_sat(void)
{
    /* Saturating decrement: presents_in_flight can NEVER drift negative. */
    int cur = atomic_load_explicit(&g_presents_in_flight, memory_order_acquire);
    while (cur > 0) {
        if (atomic_compare_exchange_weak_explicit(&g_presents_in_flight, &cur, cur - 1,
                                                  memory_order_acq_rel, memory_order_acquire)) {
            break;
        }
    }
}

static int pop_cpu_frame_by_id_locked(uint64_t want_id, PendingFrameRecord *out)
{
    uint32_t count = g_cpu_q_tail - g_cpu_q_head;
    for (uint32_t i = 0; i < count && i < DX12_CPU_FRAME_Q_SZ; i++) {
        uint32_t pos = g_cpu_q_head + i;
        PendingFrameRecord *r = &g_cpu_frame_q[pos & (DX12_CPU_FRAME_Q_SZ - 1U)];
        if (r->frame_id == want_id) {
            if (out) *out = *r;
            for (uint32_t j = i; j + 1U < count; j++) {
                uint32_t dst = g_cpu_q_head + j;
                uint32_t src = g_cpu_q_head + j + 1U;
                g_cpu_frame_q[dst & (DX12_CPU_FRAME_Q_SZ - 1U)] =
                    g_cpu_frame_q[src & (DX12_CPU_FRAME_Q_SZ - 1U)];
            }
            g_cpu_q_tail--;
            return 1;
        }
    }
    return 0;
}

static void record_retired_present_id_locked(uint64_t pid)
{
    if (pid == 0ULL) return;
    g_retired_present_ids[g_retired_pid_head & (DX12_RETIRED_PID_RING_SZ - 1U)] = pid;
    g_retired_pid_head++;
}

static int is_retired_present_id_locked(uint64_t pid)
{
    if (pid == 0ULL) return 0;
    uint32_t count = (g_retired_pid_head < DX12_RETIRED_PID_RING_SZ)
                         ? g_retired_pid_head
                         : DX12_RETIRED_PID_RING_SZ;
    for (uint32_t i = 0; i < count; i++) {
        uint32_t idx = (g_retired_pid_head - 1U - i) & (DX12_RETIRED_PID_RING_SZ - 1U);
        if (g_retired_present_ids[idx] == pid) return 1;
    }
    return 0;
}

static void record_settled_ok_frame_locked(const PendingFrameRecord *rec)
{
    if (!rec || rec->frame_id == 0ULL) return;
    g_settled_ok_frames[g_settled_ok_head & (DX12_SETTLED_OK_RING_SZ - 1U)] = *rec;
    g_settled_ok_head++;
}

static int pop_settled_ok_frame_by_id_locked(uint64_t want_id, PendingFrameRecord *out)
{
    if (want_id == 0ULL) return 0;
    for (uint32_t i = 0; i < DX12_SETTLED_OK_RING_SZ; i++) {
        if (g_settled_ok_frames[i].frame_id == want_id) {
            if (out) *out = g_settled_ok_frames[i];
            memset(&g_settled_ok_frames[i], 0, sizeof(g_settled_ok_frames[i]));
            return 1;
        }
    }
    return 0;
}

uint64_t dx12_reflex_get_active_present_id(void)
{
    return t_active_present_id;
}

uint64_t dx12_reflex_on_gpu_present_submitted_ex(uint64_t submit_seq,
                                                 uint64_t submit_ns,
                                                 uint64_t explicit_present_id)
{
    uint64_t want_pid = (explicit_present_id != 0ULL) ? explicit_present_id : t_active_present_id;
    os_unfair_lock_lock(&g_telemetry_lock);

    /* Direct attribution via Metal marker explicit_present_id (works across worker
     * threads) or same-thread t_active_present_id first; fall back to pending CPU
     * queue ONLY when there is a single unambiguous pending presentation. */
    PendingFrameRecord rec;
    int matched = 0;
    int reject_retired = 0;
    int ambiguous_unresolved = 0;
    uint32_t pending_cnt = g_cpu_q_tail - g_cpu_q_head;
    if (want_pid != 0ULL) {
        if (is_retired_present_id_locked(want_pid)) {
            reject_retired = 1;
        } else if (pop_cpu_frame_by_id_locked(want_pid, &rec)) {
            matched = 1;
        } else if (pop_settled_ok_frame_by_id_locked(want_pid, &rec)) {
            matched = 1;
        } else {
            /* Unresolved explicit present_id (retired & evicted from the retired
             * ring, duplicate submit, or unknown ID): reject to prevent synthetic
             * resurrection of retired telemetry. */
            reject_retired = 1;
        }
    } else if (pending_cnt == 1U) {
        rec = g_cpu_frame_q[g_cpu_q_head & (DX12_CPU_FRAME_Q_SZ - 1U)];
        g_cpu_q_head++;
        matched = 1;
    } else if (pending_cnt > 1U) {
        /* Multiple pending presentations exist without explicit/TLS attribution:
         * do NOT consume a pending FIFO record and suppress telemetry publication
         * so unresolved attribution never publishes bogus presentation telemetry. */
        ambiguous_unresolved = 1;
    } else if (atomic_load_explicit(&g_present_head_seen, memory_order_acquire) != 0) {
        /* Present1 CPU-head tracking is active in this process and the pending CPU
         * queue is empty. If the most recent Present1 settled S_OK without yet
         * matching a GPU commit (e.g. post-Present1 async Metal commit with a
         * zero-ID marker), attribute once to that exact settled record; otherwise
         * (e.g. an off-thread zero-ID Metal marker whose CPU Present1 failed or
         * returned DXGI_STATUS_OCCLUDED before commit, or a duplicate zero-ID
         * commit) suppress synthetic telemetry publication while keeping
         * intentional GPU-only fallback (g_present_head_seen == 0) intact. */
        if (g_last_present_id != 0ULL &&
            pop_settled_ok_frame_by_id_locked(g_last_present_id, &rec)) {
            matched = 1;
        } else {
            ambiguous_unresolved = 1;
        }
    }

    if (reject_retired) {
        uint64_t cur_gen = atomic_load_explicit(&g_inflight_gen, memory_order_acquire);
        uint32_t ring_idx = (uint32_t)(submit_seq & (DX12_INFLIGHT_RING_SZ - 1U));
        PendingFrameRecord *existing = &g_inflight_frames[ring_idx];
        if (existing->submit_seq != 0ULL &&
            existing->inflight_gen == cur_gen &&
            existing->completed == 0U &&
            existing->retired == 0U) {
            dx12_decrement_inflight_sat();
        }
        memset(&rec, 0, sizeof(rec));
        rec.frame_id = want_pid;
        rec.gpu_submit_ns = submit_ns;
        rec.submit_seq = submit_seq;
        rec.inflight_gen = cur_gen;
        rec.submitted = 1U;
        rec.completed = 1U;
        rec.retired = 1U;
        rec.suppress_telemetry = 1U;
        g_inflight_frames[ring_idx] = rec;
        os_unfair_lock_unlock(&g_telemetry_lock);
        return cur_gen;
    }

    uint64_t prev_sub = atomic_exchange_explicit(&g_last_present_submit_ns, submit_ns,
                                                 memory_order_acq_rel);
    /* If no present was submitted for >= 500 ms (loading/pause/Cmd+Tab), advance the
     * in-flight generation so late completions from prior frames are ignored, then
     * reset the outstanding counter before counting this new submission. */
    if (prev_sub != 0ULL && submit_ns > prev_sub &&
        (submit_ns - prev_sub) >= DX12_REFLEX_SUBMIT_STALE_NS) {
        atomic_fetch_add_explicit(&g_inflight_gen, 1ULL, memory_order_acq_rel);
        atomic_store_explicit(&g_presents_in_flight, 0, memory_order_release);
    }

    uint64_t cur_gen = atomic_load_explicit(&g_inflight_gen, memory_order_acquire);
    uint32_t ring_idx = (uint32_t)(submit_seq & (DX12_INFLIGHT_RING_SZ - 1U));
    PendingFrameRecord *existing = &g_inflight_frames[ring_idx];
    int evicted_live = (existing->submit_seq != 0ULL &&
                        existing->inflight_gen == cur_gen &&
                        existing->completed == 0U &&
                        existing->retired == 0U) ? 1 : 0;

    /* Maintain an exact outstanding count (no lossy saturation at 8 on increment);
     * the 8-frame safety clamp is applied solely inside dx12_reflex_compute_jit_wake_ns(). */
    int cur = atomic_load_explicit(&g_presents_in_flight, memory_order_relaxed);
    if (cur < 0) cur = 0;
    if (evicted_live && cur > 0) cur--;
    atomic_store_explicit(&g_presents_in_flight, cur + 1, memory_order_release);

    if (!matched) {
        memset(&rec, 0, sizeof(rec));
        rec.frame_id = atomic_fetch_add_explicit(&g_frame_id_counter, 1ULL, memory_order_relaxed);
        if (ambiguous_unresolved) {
            rec.sim_start_ns = submit_ns;
            rec.present_start_ns = submit_ns;
            rec.present_end_ns = submit_ns;
            rec.suppress_telemetry = 1U;
        } else {
            uint64_t sim = atomic_exchange_explicit(&g_pending_sim_start_ns, 0ULL, memory_order_acq_rel);
            rec.has_sleep_sim = (sim != 0ULL && sim <= submit_ns) ? 1U : 0U;
            rec.sim_start_ns = rec.has_sleep_sim ? sim : submit_ns;
            rec.present_start_ns = submit_ns;
            rec.present_end_ns = submit_ns;
            rec.jit_slept = (uint8_t)atomic_exchange_explicit(&g_pending_jit_slept, 0U, memory_order_acq_rel);
        }
    }
    rec.gpu_submit_ns = submit_ns;
    rec.submit_seq = submit_seq;
    rec.inflight_gen = cur_gen;
    rec.comp_gpu_start_ns = 0ULL;
    rec.comp_gpu_end_ns = 0ULL;
    rec.submitted = 1U;
    rec.completed = 0U;
    rec.retired = 0U;
    rec.comp_valid = 0U;
    rec.published = 0U;
    g_inflight_frames[ring_idx] = rec;
    os_unfair_lock_unlock(&g_telemetry_lock);
    return cur_gen;
}

uint64_t dx12_reflex_on_gpu_present_submitted(uint64_t submit_seq, uint64_t submit_ns)
{
    return dx12_reflex_on_gpu_present_submitted_ex(submit_seq, submit_ns, 0ULL);
}

void dx12_reflex_on_gpu_render_probe(uint64_t epoch, uint64_t gpu_start_ns, uint64_t gpu_end_ns)
{
    if (epoch == 0ULL || gpu_start_ns == 0ULL || gpu_end_ns <= gpu_start_ns) return;
    uint64_t dur = gpu_end_ns - gpu_start_ns;
    /* Ignore trivial (<50 us) empty CommitSignalFeedback / CommitDrainFeedback fence CBs. */
    if (dur < DX12_MIN_RENDER_CB_NS || dur > 500000000ULL) return;

    os_unfair_lock_lock(&g_telemetry_lock);
    RenderProbeSlot *slot = &g_render_probes[epoch & (DX12_INFLIGHT_RING_SZ - 1U)];
    if (slot->epoch != epoch) {
        slot->epoch = epoch;
        slot->count = 0U;
    }
    if (slot->count < DX12_RENDER_PROBE_MAX_PER_EPOCH) {
        slot->starts_ns[slot->count++] = gpu_start_ns;
    }
    os_unfair_lock_unlock(&g_telemetry_lock);

    /* Mark epoch complete only when this probe is causally post-Sleep (or on a
     * non-Sleep game), so an early pre-Sleep cleanup CB never blocks probing the
     * real frame render CBs. */
    uint64_t last_sleep = atomic_load_explicit(&g_reflex_last_sleep_ns, memory_order_acquire);
    uint64_t pend_sim = atomic_load_explicit(&g_pending_sim_start_ns, memory_order_acquire);
    if (last_sleep == 0ULL || (pend_sim != 0ULL && gpu_start_ns >= pend_sim)) {
        atomic_store_explicit(&g_render_probe_done_epoch, epoch, memory_order_release);
    }
}

int dx12_reflex_epoch_has_render_probe(uint64_t epoch)
{
    if (epoch == 0ULL) return 0;
    return (atomic_load_explicit(&g_render_probe_done_epoch, memory_order_acquire) == epoch) ? 1 : 0;
}

static void publish_completed_frame_locked(PendingFrameRecord *slot,
                                           uint64_t now,
                                           uint64_t *sim_to_gpu_us_out)
{
    if (sim_to_gpu_us_out) *sim_to_gpu_us_out = 0ULL;
    if (!slot || slot->published != 0U || slot->retired != 0U ||
        slot->suppress_telemetry != 0U || slot->comp_valid == 0U) {
        return;
    }
    uint64_t gpu_start_ns = slot->comp_gpu_start_ns;
    uint64_t gpu_end_ns   = slot->comp_gpu_end_ns;
    if (gpu_end_ns == 0ULL || gpu_start_ns > gpu_end_ns) {
        slot->comp_valid = 0U;
        return;
    }
    uint64_t gpu_dur_ns = gpu_end_ns - gpu_start_ns;
    if (gpu_dur_ns > 500000000ULL) {
        slot->comp_valid = 0U;
        return;
    }

    slot->published = 1U;
    slot->comp_valid = 0U;
    PendingFrameRecord rec = *slot;
    int have_rec = 1;

    /* 1. Update rolling active GPU span EWMA (alpha = 1/8, diagnostics / GetLatency;
     *    on Metal 4 split-queue pipelining this spans overlapping frames, e.g. ~49 ms). */
    if (gpu_dur_ns >= 100000ULL && gpu_dur_ns <= 250000000ULL) {
        uint64_t prev_act = atomic_load_explicit(&g_ewma_gpu_active_ns, memory_order_relaxed);
        uint64_t next_act = (prev_act == 0ULL) ? gpu_dur_ns : ((prev_act * 7ULL + gpu_dur_ns) / 8ULL);
        atomic_store_explicit(&g_ewma_gpu_active_ns, next_act, memory_order_release);
    }

    /* 2. Adaptive GPU bubble detection (single-queue idle gap + split-queue late/widening):
     *    - Direct idle gap: gpu_start_ns > prev_end + 300 us (GPU sat idle waiting for CPU).
     *    - Split-queue starvation: even when an early render CB overlapped prev_end, if JIT
     *      slept and CPU submission arrived late (> prev_end + 300 us) with cadence growth,
     *      OR arrived near prev_end (within 3 ms) and cadence widened by > 1.5 ms, gently
     *      bump bubble_bonus_ns. Gently decay back down whenever GPU stays saturated. */
    uint64_t prev_end = g_prev_completed_gpu_end_ns;
    uint64_t prev_cad = atomic_load_explicit(&g_ewma_gpu_cadence_ns, memory_order_relaxed);
    uint64_t inter_end_ns = (prev_end != 0ULL && gpu_end_ns > prev_end)
                                ? (gpu_end_ns - prev_end)
                                : 0ULL;
    int direct_idle_gap = (prev_end != 0ULL &&
                           gpu_start_ns > prev_end + DX12_REFLEX_BUBBLE_THRESH_NS &&
                           gpu_start_ns < gpu_end_ns);
    uint64_t cpu_submit_ns = (have_rec && rec.gpu_submit_ns > 0ULL) ? rec.gpu_submit_ns : 0ULL;
    int late_submit = (prev_end != 0ULL && cpu_submit_ns != 0ULL &&
                       cpu_submit_ns > prev_end + DX12_REFLEX_BUBBLE_THRESH_NS);
    int near_submit = (prev_end != 0ULL && cpu_submit_ns != 0ULL &&
                       cpu_submit_ns + DX12_REFLEX_NEAR_SUBMIT_MARGIN_NS >= prev_end);

    int jit_bubble = 0;
    if (prev_end != 0ULL) {
        uint64_t bonus = atomic_load_explicit(&g_bubble_bonus_ns, memory_order_relaxed);
        if (direct_idle_gap) {
            uint64_t gap = gpu_start_ns - prev_end;
            if (have_rec && rec.jit_slept && gap < DX12_REFLEX_BUBBLE_MAX_GAP_NS) {
                jit_bubble = 1;
            }
        } else if (have_rec && rec.jit_slept && prev_cad > 0ULL && inter_end_ns > 0ULL &&
                   inter_end_ns < prev_cad + DX12_REFLEX_BUBBLE_MAX_GAP_NS) {
            if (late_submit && inter_end_ns > prev_cad + DX12_REFLEX_BUBBLE_THRESH_NS) {
                jit_bubble = 1;
            } else if (near_submit && inter_end_ns > prev_cad + DX12_REFLEX_CADENCE_WIDEN_NS) {
                jit_bubble = 1;
            }
        }

        if (jit_bubble) {
            atomic_fetch_add_explicit(&g_bubble_count, 1ULL, memory_order_relaxed);
            bonus += DX12_REFLEX_BUBBLE_STEP_UP_NS;
            if (bonus > DX12_REFLEX_BUBBLE_BONUS_MAX_NS) {
                bonus = DX12_REFLEX_BUBBLE_BONUS_MAX_NS;
            }
            atomic_store_explicit(&g_bubble_bonus_ns, bonus, memory_order_release);
        } else if (!direct_idle_gap && bonus > 0ULL) {
            bonus = (bonus > DX12_REFLEX_BUBBLE_STEP_DN_NS)
                        ? (bonus - DX12_REFLEX_BUBBLE_STEP_DN_NS)
                        : 0ULL;
            atomic_store_explicit(&g_bubble_bonus_ns, bonus, memory_order_release);
        }
    }

    /* 3. Update true GPU completion cadence EWMA (g_ewma_gpu_cadence_ns):
     *    - Genuine GPU idle gap: clamp to min(inter_end, gpu_dur) so CPU-bound /
     *      FPS-capped / pause gaps never inflate predicted GPU cadence.
     *    - Split-queue late-submit JIT bubble: hold prev_cad (zero positive feedback).
     *    - Saturated GPU (including overlapping Metal 4 split-queue frames): use
     *      true inter_end (~28 ms on BO7, instead of ~49 ms overlapping active span).
     *    - Asymmetric EWMA: faster downward (1/4) tracks sudden scene light-ups
     *      without bubbles; slower hitch-clamped upward (1/8, <= 1.5x when >= 5 ms)
     *      prevents single-frame stutters from over-sleeping the next frame. */
    uint64_t cad_sample_ns = 0ULL;
    if (prev_end == 0ULL) {
        cad_sample_ns = gpu_dur_ns;
    } else if (inter_end_ns > 0ULL) {
        if (direct_idle_gap) {
            cad_sample_ns = (gpu_dur_ns < inter_end_ns) ? gpu_dur_ns : inter_end_ns;
        } else if (jit_bubble && late_submit && prev_cad > 0ULL) {
            cad_sample_ns = prev_cad;
        } else {
            cad_sample_ns = inter_end_ns;
        }
    }
    if (cad_sample_ns >= 100000ULL && cad_sample_ns <= 250000000ULL) {
        uint64_t next_cad;
        if (prev_cad == 0ULL) {
            next_cad = cad_sample_ns;
        } else {
            uint64_t eff_sample = cad_sample_ns;
            if (prev_cad >= DX12_REFLEX_CADENCE_CLAMP_FLOOR_NS) {
                uint64_t max_up = prev_cad + (prev_cad >> 1);
                if (eff_sample > max_up) eff_sample = max_up;
            }
            if (eff_sample < prev_cad) {
                next_cad = (prev_cad * 3ULL + eff_sample) / 4ULL;
            } else {
                next_cad = (prev_cad * 7ULL + eff_sample) / 8ULL;
            }
        }
        atomic_store_explicit(&g_ewma_gpu_cadence_ns, next_cad, memory_order_release);
    }

    if (gpu_end_ns > g_prev_completed_gpu_end_ns) {
        g_prev_completed_gpu_end_ns = gpu_end_ns;
    }
    atomic_store_explicit(&g_last_gpu_end_ns, g_prev_completed_gpu_end_ns, memory_order_release);
    atomic_store_explicit(&g_last_gpu_feedback_ns, now, memory_order_release);
    atomic_fetch_add_explicit(&g_gpu_feedback_count, 1ULL, memory_order_relaxed);

    /* Populate 64-frame rolling NVAPI NV_LATENCY_RESULT_PARAMS entry (microseconds). */
    NvLatencyFrameReport rep;
    memset(&rep, 0, sizeof(rep));
    uint64_t gpu_start_us = gpu_start_ns / 1000ULL;
    uint64_t gpu_end_us   = gpu_end_ns / 1000ULL;
    uint64_t submit_us    = (have_rec && rec.gpu_submit_ns > 0ULL) ? (rec.gpu_submit_ns / 1000ULL) : gpu_start_us;
    uint64_t pres_start_us = (have_rec && rec.present_start_ns > 0ULL) ? (rec.present_start_ns / 1000ULL) : submit_us;
    uint64_t pres_end_us   = (have_rec && rec.present_end_ns >= rec.present_start_ns && rec.present_end_ns > 0ULL)
                                 ? (rec.present_end_ns / 1000ULL)
                                 : pres_start_us;
    uint64_t sim_start_us  = (have_rec && rec.sim_start_ns > 0ULL) ? (rec.sim_start_ns / 1000ULL) : pres_start_us;

    /* Keep timestamps monotonically ordered for NVAPI consumers, including normal
     * split-queue DX12 frames where GPU rendering starts before Present1(). */
    if (gpu_start_us > gpu_end_us) gpu_start_us = gpu_end_us;
    if (sim_start_us > gpu_start_us) sim_start_us = gpu_start_us;
    if (sim_start_us > pres_start_us) sim_start_us = pres_start_us;
    if (pres_start_us > gpu_end_us) pres_start_us = gpu_end_us;
    if (pres_end_us < pres_start_us) pres_end_us = pres_start_us;
    if (pres_end_us > gpu_end_us) pres_end_us = gpu_end_us;

    uint64_t drv_end_us = submit_us;
    if (drv_end_us > gpu_start_us) drv_end_us = gpu_start_us;
    if (drv_end_us < sim_start_us) drv_end_us = sim_start_us;
    uint64_t drv_start_us = (pres_start_us <= drv_end_us) ? pres_start_us : sim_start_us;
    if (drv_start_us < sim_start_us) drv_start_us = sim_start_us;
    if (drv_start_us > drv_end_us) drv_start_us = drv_end_us;

    rep.frameID                = have_rec ? rec.frame_id : rec.submit_seq;
    rep.inputSampleTime        = sim_start_us;
    rep.simStartTime           = sim_start_us;
    rep.simEndTime             = pres_start_us;
    rep.renderSubmitStartTime  = sim_start_us;
    rep.renderSubmitEndTime    = pres_start_us;
    rep.presentStartTime       = pres_start_us;
    rep.presentEndTime         = pres_end_us;
    rep.driverStartTime        = drv_start_us;
    rep.driverEndTime          = drv_end_us;
    rep.osRenderQueueStartTime = drv_end_us;
    rep.osRenderQueueEndTime   = gpu_start_us;
    rep.gpuRenderStartTime     = gpu_start_us;
    rep.gpuRenderEndTime       = gpu_end_us;
    uint64_t active_us = (gpu_end_us >= gpu_start_us) ? (gpu_end_us - gpu_start_us) : 0ULL;
    rep.gpuActiveRenderTimeUs = (active_us > UINT32_MAX) ? UINT32_MAX : (uint32_t)active_us;
    uint64_t frame_us = (prev_end != 0ULL && gpu_end_ns >= prev_end)
                            ? ((gpu_end_ns - prev_end) / 1000ULL)
                            : active_us;
    rep.gpuFrameTimeUs = (frame_us > UINT32_MAX) ? UINT32_MAX : (uint32_t)frame_us;

    g_lat_ring[g_lat_ring_head & (DX12_LATENCY_RING_SZ - 1U)] = rep;
    g_lat_ring_head++;
    if (g_lat_ring_count < DX12_LATENCY_RING_SZ) {
        g_lat_ring_count++;
    }

    if (sim_to_gpu_us_out && gpu_end_us >= sim_start_us) {
        *sim_to_gpu_us_out = gpu_end_us - sim_start_us;
    }
}

void dx12_reflex_on_gpu_present_completed_gen(uint64_t submit_seq,
                                              uint64_t inflight_gen,
                                              uint64_t render_start_ns,
                                              uint64_t present_start_ns,
                                              uint64_t gpu_end_ns,
                                              int had_error)
{
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t sim_to_gpu_us = 0ULL;

    os_unfair_lock_lock(&g_telemetry_lock);
    if (submit_seq == 0ULL) {
        os_unfair_lock_unlock(&g_telemetry_lock);
        return;
    }

    uint64_t cur_gen = atomic_load_explicit(&g_inflight_gen, memory_order_acquire);
    PendingFrameRecord *slot = &g_inflight_frames[submit_seq & (DX12_INFLIGHT_RING_SZ - 1U)];
    /* Validate exact submit_seq, active generation, and single-completion flag
     * BEFORE decrementing g_presents_in_flight or updating any telemetry/EWMA. */
    if (slot->submit_seq != submit_seq ||
        slot->inflight_gen != cur_gen ||
        (inflight_gen != 0ULL && inflight_gen != cur_gen) ||
        slot->completed != 0U ||
        slot->retired != 0U) {
        os_unfair_lock_unlock(&g_telemetry_lock);
        return;
    }
    slot->completed = 1U;
    dx12_decrement_inflight_sat();

    if (had_error || gpu_end_ns == 0ULL || slot->suppress_telemetry != 0U) {
        slot->comp_valid = 0U;
        os_unfair_lock_unlock(&g_telemetry_lock);
        return;
    }

    PendingFrameRecord rec = *slot;
    int have_rec = 1;

    /* Causal lower bound for render-start probes: strictly reject any pre-Sleep
     * leftover CB from the previous frame, while keeping pure non-Sleep / single-
     * frame probes valid. */
    uint64_t min_allowed_render_ns = 0ULL;
    if (have_rec && rec.sim_start_ns > 0ULL &&
        (rec.has_sleep_sim || rec.sim_start_ns < rec.present_start_ns)) {
        min_allowed_render_ns = rec.sim_start_ns;
    }

    /* If caller did not pass an explicit render_start_ns, select the earliest
     * causally-valid real (>=50 us) render probe recorded for this frame epoch. */
    if (render_start_ns == 0ULL && submit_seq != 0ULL) {
        RenderProbeSlot *pslot = &g_render_probes[submit_seq & (DX12_INFLIGHT_RING_SZ - 1U)];
        if (pslot->epoch == submit_seq && pslot->count > 0U) {
            uint64_t best = 0ULL;
            for (uint32_t i = 0; i < pslot->count && i < DX12_RENDER_PROBE_MAX_PER_EPOCH; i++) {
                uint64_t cand = pslot->starts_ns[i];
                if (cand == 0ULL || cand > gpu_end_ns) continue;
                if ((gpu_end_ns - cand) > 500000000ULL) continue;
                if (min_allowed_render_ns != 0ULL && cand < min_allowed_render_ns) continue;
                if (best == 0ULL || cand < best) best = cand;
            }
            render_start_ns = best;
        }
    }

    /* Validate candidate render_start_ns causally against rec.sim_start_ns so an
     * earlier frame's stray post-Present fence CB can never poison GPUStartTime. */
    int present_valid = (present_start_ns > 0ULL && present_start_ns <= gpu_end_ns &&
                         (gpu_end_ns - present_start_ns) <= 500000000ULL);
    int render_valid  = (render_start_ns > 0ULL && render_start_ns <= gpu_end_ns &&
                         (gpu_end_ns - render_start_ns) <= 500000000ULL &&
                         !(min_allowed_render_ns != 0ULL && render_start_ns < min_allowed_render_ns));

    uint64_t gpu_start_ns = 0ULL;
    if (render_valid) {
        gpu_start_ns = (present_valid && present_start_ns < render_start_ns)
                           ? present_start_ns
                           : render_start_ns;
    } else if (present_valid) {
        gpu_start_ns = present_start_ns;
    } else {
        slot->comp_valid = 0U;
        os_unfair_lock_unlock(&g_telemetry_lock);
        return;
    }

    uint64_t gpu_dur_ns = gpu_end_ns - gpu_start_ns;
    if (gpu_dur_ns > 500000000ULL) {
        slot->comp_valid = 0U;
        os_unfair_lock_unlock(&g_telemetry_lock);
        return;
    }

    slot->comp_gpu_start_ns = gpu_start_ns;
    slot->comp_gpu_end_ns = gpu_end_ns;
    slot->comp_valid = 1U;

    /* Hold latency ring and GPU feedback publication until Present1 returns a
     * non-error, non-occluded HRESULT so failed/occluded presents can never
     * pollute telemetry even when GPU completion beats Present1 tail. */
    if (slot->await_tail == 0U && slot->retired == 0U &&
        slot->suppress_telemetry == 0U && slot->published == 0U) {
        publish_completed_frame_locked(slot, now, &sim_to_gpu_us);
    }

    os_unfair_lock_unlock(&g_telemetry_lock);

    if (g_debug_enabled && sim_to_gpu_us > 0ULL) {
        dx12_dbg_record_sim_to_gpu(now, sim_to_gpu_us);
    }
}

void dx12_reflex_on_gpu_present_completed_ex(uint64_t submit_seq,
                                             uint64_t render_start_ns,
                                             uint64_t present_start_ns,
                                             uint64_t gpu_end_ns,
                                             int had_error)
{
    dx12_reflex_on_gpu_present_completed_gen(submit_seq, 0ULL, render_start_ns,
                                             present_start_ns, gpu_end_ns, had_error);
}

void dx12_reflex_on_gpu_present_completed(uint64_t submit_seq,
                                          uint64_t gpu_start_ns,
                                          uint64_t gpu_end_ns,
                                          int had_error)
{
    dx12_reflex_on_gpu_present_completed_gen(submit_seq, 0ULL, 0ULL, gpu_start_ns,
                                             gpu_end_ns, had_error);
}

void dx12_reflex_on_app_active_changed(int is_active)
{
    int norm = is_active ? 1 : 0;
    int prev = atomic_exchange_explicit(&g_app_active, norm, memory_order_acq_rel);
    if (!norm) {
        /* Resigning focus: invalidate active in-flight generation under g_telemetry_lock,
         * clear stale anchors, and immediately restore Mach QoS boost. */
        os_unfair_lock_lock(&g_telemetry_lock);
        atomic_fetch_add_explicit(&g_inflight_gen, 1ULL, memory_order_acq_rel);
        atomic_store_explicit(&g_presents_in_flight, 0, memory_order_release);
        os_unfair_lock_unlock(&g_telemetry_lock);
        atomic_store_explicit(&g_reflex_next_wake_ns, 0ULL, memory_order_relaxed);
        dx12_reflex_sync_task_boost();
    } else if (prev == 0) {
        /* Regaining focus: clear stale wake anchor & re-apply boost if requested. */
        atomic_store_explicit(&g_reflex_next_wake_ns, 0ULL, memory_order_relaxed);
        dx12_reflex_sync_task_boost();
    }
}

void dx12_reflex_on_thermal_state_changed(int thermal_state)
{
    if (thermal_state < 0) thermal_state = 0;
    if (thermal_state > 3) thermal_state = 3;
    int prev = atomic_exchange_explicit(&g_thermal_state, thermal_state, memory_order_acq_rel);
    if (prev != thermal_state && g_thermal_cap_enabled) {
        recompute_effective_min_interval();
        if (g_debug_enabled) {
            fprintf(stderr, SIL_RFX_TAG " thermal state %d->%d effective minIntervalUs=%u\n",
                    prev, thermal_state,
                    (unsigned)atomic_load_explicit(&g_reflex_min_interval_us, memory_order_acquire));
            fflush(stderr);
        }
    }
}

void dx12_reflex_on_display_hz_updated(uint32_t hz)
{
    if (hz < 24U || hz > 480U) return;
    if (atomic_load_explicit(&g_display_hz_env_locked, memory_order_acquire)) return;
    atomic_store_explicit(&g_display_hz, hz, memory_order_release);
    atomic_store_explicit(&g_display_hz_known, 1, memory_order_release);
    recompute_effective_min_interval();
}

/* --- Unified Reflex Pacing Core (FPS cap + JIT GPU Backpressure) --- */
static int dx12_reflex_pace_now(uint32_t min_us, int allow_jit)
{
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t base_ns = 0ULL;
    uint64_t interval_ns = (uint64_t)min_us * 1000ULL;
    uint64_t fps_deadline = 0ULL;

    if (min_us == 0U) {
        atomic_store_explicit(&g_reflex_next_wake_ns, 0ULL, memory_order_relaxed);
    } else {
        base_ns = atomic_load_explicit(&g_reflex_next_wake_ns, memory_order_relaxed);
        if (base_ns == 0ULL || base_ns > now || now >= base_ns + interval_ns) {
            atomic_store_explicit(&g_reflex_next_wake_ns, now, memory_order_relaxed);
            base_ns = 0ULL;
        } else {
            fps_deadline = base_ns + interval_ns;
        }
    }

    int used_jit = 0;
    uint64_t target_ns = fps_deadline;
    if (allow_jit && g_jit_enabled) {
        uint64_t last_fg = atomic_load_explicit(&g_reflex_last_fg_ns, memory_order_acquire);
        int fg_active = (last_fg != 0ULL && now >= last_fg &&
                         (now - last_fg) < DX12_REFLEX_YIELD_WINDOW_NS);
        Dx12JitInputs jin;
        jin.now_ns                 = now;
        jin.fps_cap_deadline_ns    = fps_deadline;
        jin.low_latency_mode       = atomic_load_explicit(&g_reflex_low_latency, memory_order_acquire);
        jin.jit_enabled            = g_jit_enabled;
        jin.jit_depth              = g_jit_depth;
        jin.app_active             = atomic_load_explicit(&g_app_active, memory_order_acquire);
        jin.fg_active              = fg_active;
        os_unfair_lock_lock(&g_telemetry_lock);
        jin.presents_in_flight     = atomic_load_explicit(&g_presents_in_flight, memory_order_acquire);
        jin.last_gpu_end_ns        = atomic_load_explicit(&g_last_gpu_end_ns, memory_order_acquire);
        jin.last_gpu_feedback_ns   = atomic_load_explicit(&g_last_gpu_feedback_ns, memory_order_acquire);
        jin.last_present_submit_ns = atomic_load_explicit(&g_last_present_submit_ns, memory_order_acquire);
        jin.gpu_cadence_ns         = atomic_load_explicit(&g_ewma_gpu_cadence_ns, memory_order_acquire);
        jin.bubble_bonus_ns        = atomic_load_explicit(&g_bubble_bonus_ns, memory_order_acquire);
        os_unfair_lock_unlock(&g_telemetry_lock);
        jin.cpu_prep_ns            = atomic_load_explicit(&g_ewma_cpu_prep_ns, memory_order_acquire);
        target_ns = dx12_reflex_compute_jit_wake_ns(&jin, &used_jit);
    }

    if (target_ns == 0ULL || now >= target_ns) {
        if (allow_jit && g_debug_enabled) {
            dx12_dbg_record_jit_sleep(now, 0ULL);
        }
        return 0;
    }

    uint64_t sleep_start = now;
    uint64_t end_now = now;
    uint64_t cur_interval_ns = interval_ns;
    uint64_t final_deadline = target_ns;
    int completed = dx12_reflex_sleep_until_ns(target_ns, base_ns, min_us,
                                               fps_deadline, used_jit,
                                               &end_now, &cur_interval_ns,
                                               &final_deadline);
    if (!completed) {
        if (min_us > 0U && atomic_load_explicit(&g_reflex_min_interval_us, memory_order_acquire) < min_us) {
            atomic_store_explicit(&g_reflex_next_wake_ns, 0ULL, memory_order_relaxed);
        }
        if (used_jit && g_debug_enabled && end_now > sleep_start) {
            dx12_dbg_record_jit_sleep(end_now, end_now - sleep_start);
        }
        return used_jit;
    }

    if (used_jit) {
        if (min_us > 0U) {
            atomic_store_explicit(&g_reflex_next_wake_ns, end_now, memory_order_relaxed);
        }
        if (g_debug_enabled && end_now > sleep_start) {
            dx12_dbg_record_jit_sleep(end_now, end_now - sleep_start);
        }
        return 1;
    }

    /* Phase-lock to deadline for drift-free FPS-cap pacing, clamping large overshoots
     * so a stall or background->foreground drop never triggers an uncapped burst. */
    if (min_us > 0U) {
        uint64_t next_base = (end_now >= final_deadline &&
                              (end_now - final_deadline) <= (cur_interval_ns / 2ULL))
                                 ? final_deadline
                                 : end_now;
        atomic_store_explicit(&g_reflex_next_wake_ns, next_base, memory_order_relaxed);
    }
    return 0;
}

/* --- Hooked NvAPI & DXGI / MetalFX C entry points --- */
int32_t SIL_RFX_SET_SLEEP_C(void *dev, const void *params_ptr)
{
    (void)dev;
    if (!params_ptr) return -1;
    uint32_t ver = 0;
    memcpy(&ver, params_ptr, sizeof(ver));
    if (ver != DX12_NV_SET_SLEEP_MODE_PARAMS_VER1) return -1;

#if (defined(__aarch64__) || defined(__x86_64__)) && !defined(SIL_REFLEX_UNIT_TEST)
    dx12_reflex_metal_ensure_armed();
#endif

    NvSetSleepModeParamsV1 p;
    memcpy(&p, params_ptr, sizeof(p));

    uint32_t raw_us = p.minimumIntervalUs;
    if (raw_us > DX12_REFLEX_MAX_INTERVAL_US) raw_us = DX12_REFLEX_MAX_INTERVAL_US;

    /* 500 FPS splash-screen clamp (e.g. BO7 2000 us burst -> display refresh interval).
     * Store raw unclamped interval in g_reflex_base_min_us so later display-Hz or
     * thermal-state updates recompute cleanly without getting stuck at 60 Hz fallback. */
    uint32_t ll = p.bLowLatencyMode ? 1U : 0U;
    uint32_t boost = (ll && (p.bLowLatencyBoost || g_boost_on_ll)) ? 1U : 0U;
    uint32_t raw_base_us = ll ? raw_us : 0U;
    uint32_t hz = query_display_hz_c();

    os_unfair_lock_lock(&g_cap_lock);
    uint32_t cur_hz = atomic_load_explicit(&g_display_hz, memory_order_acquire);
    if (cur_hz >= 24U && cur_hz <= 480U) hz = cur_hz;
    uint32_t clamped_us = dx12_reflex_apply_splash_clamp_us(raw_base_us, hz, g_splash_clamp_enabled);
    int thermal = atomic_load_explicit(&g_thermal_state, memory_order_acquire);
    uint32_t eff_us = dx12_reflex_apply_thermal_cap_us(clamped_us, hz, thermal, g_thermal_cap_enabled);

    atomic_store_explicit(&g_reflex_base_min_us, raw_base_us, memory_order_release);
    uint32_t prev_us = atomic_exchange_explicit(&g_reflex_min_interval_us, eff_us, memory_order_acq_rel);
    uint32_t prev_ll = atomic_exchange_explicit(&g_reflex_low_latency, ll, memory_order_acq_rel);
    uint32_t prev_boost = atomic_exchange_explicit(&g_reflex_boost_req, boost, memory_order_acq_rel);

    if (eff_us == 0U || eff_us < prev_us) {
        atomic_store_explicit(&g_reflex_next_wake_ns, 0ULL, memory_order_relaxed);
    }
    os_unfair_lock_unlock(&g_cap_lock);

    dx12_reflex_sync_task_boost();
    dx12_reflex_sync_thread_qos();

    /* Zero-false-positive focus-return trigger: cap dropped out of >=50 ms
     * (<=20 FPS MaxFpsOutOfFocus) after FG was already active in this session. */
    if (g_fg_recovery_enabled &&
        prev_us >= DX12_FG_OOF_THRESH_US &&
        eff_us < DX12_FG_OOF_THRESH_US &&
        atomic_load_explicit(&g_reflex_last_fg_ns, memory_order_acquire) != 0ULL) {
        atomic_store_explicit(&g_fg_focus_drain_pending, 1U, memory_order_release);
    }

    if (g_debug_enabled && (eff_us != prev_us || ll != prev_ll || boost != prev_boost)) {
#if defined(SIL_BO6_EMBEDDED_REFLEX)
        fprintf(stderr,
                SIL_RFX_TAG " Reflex SetSleepMode lowLatency=%u boost=%u minIntervalUs=%u->%u rawUs=%u hz=%u\n",
                (unsigned)p.bLowLatencyMode, (unsigned)p.bLowLatencyBoost,
                (unsigned)prev_us, (unsigned)eff_us, (unsigned)raw_us, (unsigned)hz);
#else
        fprintf(stderr,
                "[dx12-reflex] Reflex SetSleepMode lowLatency=%u boost=%u rawUs=%u minIntervalUs=%u->%u hz=%u\n",
                (unsigned)p.bLowLatencyMode, (unsigned)p.bLowLatencyBoost,
                (unsigned)raw_us, (unsigned)prev_us, (unsigned)eff_us, (unsigned)hz);
#endif
        fflush(stderr);
    }
    return 0;
}

int32_t SIL_RFX_GET_STATUS_C(void *dev, void *params_ptr)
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
            fprintf(stderr, SIL_RFX_TAG " Reflex GetSleepStatus first hit (lowLatency=%u)\n",
                    (unsigned)ll);
            fflush(stderr);
        } else if (prev != (int)ll) {
            fprintf(stderr, SIL_RFX_TAG " Reflex GetSleepStatus lowLatency=%u\n",
                    (unsigned)ll);
            fflush(stderr);
        }
    }
    return 0;
}

int32_t SIL_RFX_SLEEP_C(void *dev)
{
    (void)dev;
#if (defined(__aarch64__) || defined(__x86_64__)) && !defined(SIL_REFLEX_UNIT_TEST)
    dx12_reflex_metal_ensure_armed();
#endif
    dx12_reflex_sync_thread_qos();

    atomic_store_explicit(&g_reflex_last_sleep_ns,
                          clock_gettime_nsec_np(CLOCK_UPTIME_RAW),
                          memory_order_release);
    uint32_t min_us = atomic_load_explicit(&g_reflex_min_interval_us, memory_order_acquire);
    if (g_debug_enabled) {
        if (atomic_exchange_explicit(&g_reflex_sleep_logged, 1U, memory_order_relaxed) == 0U) {
            if (min_us > 0U) {
                atomic_store_explicit(&g_reflex_sleep_paced_logged, 1U, memory_order_relaxed);
            }
#if defined(SIL_BO6_EMBEDDED_REFLEX)
            fprintf(stderr, SIL_RFX_TAG " Reflex Sleep first hit (minIntervalUs=%u) jit=%d\n",
                    (unsigned)min_us, g_jit_enabled);
#else
            fprintf(stderr, "[dx12-reflex] Reflex Sleep first hit (minIntervalUs=%u jit=%d)\n",
                    (unsigned)min_us, g_jit_enabled);
#endif
            fflush(stderr);
        } else if (min_us > 0U &&
                   atomic_exchange_explicit(&g_reflex_sleep_paced_logged, 1U, memory_order_relaxed) == 0U) {
            fprintf(stderr, SIL_RFX_TAG " Reflex Sleep active pacing (minIntervalUs=%u)\n",
                    (unsigned)min_us);
            fflush(stderr);
        }
    }

    int jit_slept = dx12_reflex_pace_now(min_us, 1);

    uint64_t exit_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    atomic_store_explicit(&g_reflex_last_sleep_ns, exit_ns, memory_order_release);
    atomic_store_explicit(&g_pending_sim_start_ns, exit_ns, memory_order_release);
    atomic_store_explicit(&g_pending_jit_slept, jit_slept ? 1U : 0U, memory_order_release);
    return 0;
}

int32_t SIL_RFX_GET_LATENCY_C(void *dev, void *params_ptr)
{
    (void)dev;
    if (!params_ptr) return -1;
    uint32_t ver = 0;
    memcpy(&ver, params_ptr, sizeof(ver));
    /* Fail-closed: never touch caller buffer if struct version is unexpected. */
    if (ver != DX12_NV_LATENCY_RESULT_PARAMS_VER1) return -1;

    NvLatencyResultParamsV1 *out = (NvLatencyResultParamsV1 *)params_ptr;
    memset(out->frameReport, 0, sizeof(out->frameReport));

    os_unfair_lock_lock(&g_telemetry_lock);
    uint32_t count = g_lat_ring_count;
    if (count > DX12_LATENCY_RING_SZ) count = DX12_LATENCY_RING_SZ;
    if (count > 0U) {
        /* Arrange chronologically with newest completed frame at index 63. */
        uint32_t start_dst = DX12_LATENCY_RING_SZ - count;
        uint32_t oldest_idx = (g_lat_ring_head - count) & (DX12_LATENCY_RING_SZ - 1U);
        for (uint32_t i = 0; i < count; i++) {
            out->frameReport[start_dst + i] =
                g_lat_ring[(oldest_idx + i) & (DX12_LATENCY_RING_SZ - 1U)];
        }
    }
    os_unfair_lock_unlock(&g_telemetry_lock);
    return 0;
}

void SIL_RFX_NOTE_FG_C(void)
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
                                    SIL_RFX_TAG " FG focus-return pipeline drain (%s, gap_ms=%.1f, drain_ms=%u)\n",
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
            fprintf(stderr, SIL_RFX_TAG " Metal FG Evaluate detected (Present1 tail pacing yielding 500ms)\n");
            fflush(stderr);
        }
        dx12_dbg_record_eval(now);
    }
}

uint64_t SIL_RFX_PRESENT_HEAD_C(void)
{
    /* Strictly non-blocking: records Present1 entry for cpu_prep_ns EWMA &
     * NVAPI presentStartTime BEFORE original DXGISwapChain::Present1 runs. */
#if (defined(__aarch64__) || defined(__x86_64__)) && !defined(SIL_REFLEX_UNIT_TEST)
    dx12_reflex_metal_ensure_armed();
#endif
    dx12_reflex_sync_thread_qos();

    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t sim_start = atomic_exchange_explicit(&g_pending_sim_start_ns, 0ULL, memory_order_acq_rel);
    uint8_t  has_sleep_sim = (sim_start != 0ULL && now >= sim_start) ? 1U : 0U;
    uint32_t jit_slept = atomic_exchange_explicit(&g_pending_jit_slept, 0U, memory_order_acq_rel);
    uint64_t prev_head = atomic_exchange_explicit(&g_last_present_head_ns, now, memory_order_acq_rel);

    if (sim_start != 0ULL && now > sim_start) {
        uint64_t prep_ns = now - sim_start;
        if (prep_ns >= 100000ULL && prep_ns <= 100000000ULL) {
            uint64_t prev_ewma = atomic_load_explicit(&g_ewma_cpu_prep_ns, memory_order_relaxed);
            uint64_t next_ewma;
            if (prev_ewma == 0ULL) {
                next_ewma = prep_ns;
            } else if (prep_ns > prev_ewma) {
                /* Asymmetric EWMA: faster attack (1/4) prevents CPU-spike GPU bubbles. */
                next_ewma = (prev_ewma * 3ULL + prep_ns) / 4ULL;
            } else {
                next_ewma = (prev_ewma * 7ULL + prep_ns) / 8ULL;
            }
            atomic_store_explicit(&g_ewma_cpu_prep_ns, next_ewma, memory_order_release);
        }
    } else if (sim_start == 0ULL) {
        sim_start = (prev_head != 0ULL && now >= prev_head && (now - prev_head) < 250000000ULL)
                        ? prev_head
                        : now;
    }

    PendingFrameRecord rec;
    memset(&rec, 0, sizeof(rec));
    uint64_t present_id = atomic_fetch_add_explicit(&g_frame_id_counter, 1ULL, memory_order_relaxed);
    rec.frame_id = present_id;
    rec.sim_start_ns = sim_start;
    rec.present_start_ns = now;
    rec.present_end_ns = now;
    rec.jit_slept = (uint8_t)(jit_slept ? 1U : 0U);
    rec.has_sleep_sim = has_sleep_sim;
    rec.await_tail = 1U;

    os_unfair_lock_lock(&g_telemetry_lock);
    atomic_store_explicit(&g_present_head_seen, 1, memory_order_release);
    g_last_present_id = present_id;
    if ((g_cpu_q_tail - g_cpu_q_head) >= DX12_CPU_FRAME_Q_SZ) {
        g_cpu_q_head++; /* drop oldest unmatched CPU record */
    }
    g_cpu_frame_q[g_cpu_q_tail & (DX12_CPU_FRAME_Q_SZ - 1U)] = rec;
    g_cpu_q_tail++;
    os_unfair_lock_unlock(&g_telemetry_lock);
    t_active_present_id = present_id;
    return present_id;
}

void SIL_RFX_PRESENT_TAIL_C(uint64_t present_id, int32_t hr)
{
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t sim_to_gpu_us = 0ULL;
    if (present_id != 0ULL && t_active_present_id == present_id) {
        t_active_present_id = 0ULL;
    }

    int retire_frame = (hr < 0 || hr == DX12_DXGI_STATUS_OCCLUDED) ? 1 : 0;

    os_unfair_lock_lock(&g_telemetry_lock);
    if (present_id != 0ULL) {
        uint64_t cur_gen = atomic_load_explicit(&g_inflight_gen, memory_order_acquire);
        if (retire_frame) {
            /* Failed (HRESULT < 0) or DXGI_STATUS_OCCLUDED Present1: explicitly retire
             * present_id from BOTH the pending CPU queue AND any already-promoted
             * in-flight GPU submission, and record it in g_retired_present_ids[] so
             * a delayed worker handoff can never resurrect retired telemetry. */
            record_retired_present_id_locked(present_id);
            (void)pop_cpu_frame_by_id_locked(present_id, NULL);
            (void)pop_settled_ok_frame_by_id_locked(present_id, NULL);
            for (uint32_t i = 0; i < DX12_INFLIGHT_RING_SZ; i++) {
                PendingFrameRecord *r = &g_inflight_frames[i];
                if (r->submit_seq != 0ULL && r->frame_id == present_id) {
                    if (r->inflight_gen == cur_gen && r->completed == 0U && r->retired == 0U) {
                        dx12_decrement_inflight_sat();
                    }
                    r->retired = 1U;
                    r->completed = 1U;
                    r->await_tail = 0U;
                    r->comp_valid = 0U;
                    r->suppress_telemetry = 1U;
                }
            }
        } else {
            PendingFrameRecord popped;
            if (pop_cpu_frame_by_id_locked(present_id, &popped)) {
                /* Successful Present1 returned before async Metal worker commit: retain
                 * its finalized CPU record in g_settled_ok_frames[] for delayed handoff. */
                if (now >= popped.present_start_ns) {
                    popped.present_end_ns = now;
                }
                popped.await_tail = 0U;
                record_settled_ok_frame_locked(&popped);
            } else {
                /* Successful Present1 that already promoted to g_inflight_frames: finalize
                 * present_end_ns, clear await_tail, and publish buffered GPU completion if
                 * GPU already finished before Present1 returned. */
                for (uint32_t i = 0; i < DX12_INFLIGHT_RING_SZ; i++) {
                    PendingFrameRecord *r = &g_inflight_frames[i];
                    if (r->submit_seq != 0ULL && r->frame_id == present_id && r->retired == 0U) {
                        if (now >= r->present_start_ns) {
                            r->present_end_ns = now;
                        }
                        r->await_tail = 0U;
                        if (r->completed != 0U && r->comp_valid != 0U &&
                            r->suppress_telemetry == 0U &&
                            r->published == 0U && r->inflight_gen == cur_gen) {
                            publish_completed_frame_locked(r, now, &sim_to_gpu_us);
                        }
                        break;
                    }
                }
            }
        }
    }
    os_unfair_lock_unlock(&g_telemetry_lock);

    if (g_debug_enabled && sim_to_gpu_us > 0ULL) {
        dx12_dbg_record_sim_to_gpu(now, sim_to_gpu_us);
    }
    if (hr < 0) return;

    if (g_debug_enabled) {
        dx12_dbg_record_present(now);
    }

    uint32_t min_us = atomic_load_explicit(&g_reflex_min_interval_us, memory_order_acquire);
    int allow_present_jit = g_auto_present_jit && g_jit_enabled &&
                            (atomic_load_explicit(&g_reflex_low_latency, memory_order_acquire) != 0U);
    if (min_us == 0U && !allow_present_jit) return;

    /* Yield while NvAPI_D3D_Sleep fired within last 500 ms (zero double-sleep). */
    uint64_t last_slp = atomic_load_explicit(&g_reflex_last_sleep_ns, memory_order_acquire);
    if (last_slp != 0ULL && now >= last_slp && (now - last_slp) < DX12_REFLEX_YIELD_WINDOW_NS) {
        return;
    }

    /* Yield while Metal 3/4 DLSS Frame Generation (sl.dlss_g.dll) is active
     * (within last 500 ms) so 2x Present1 calls never half-cap FG output. */
    uint64_t last_fg = atomic_load_explicit(&g_reflex_last_fg_ns, memory_order_acquire);
    if (last_fg != 0ULL && now >= last_fg && (now - last_fg) < DX12_REFLEX_YIELD_WINDOW_NS) {
        atomic_store_explicit(&g_reflex_next_wake_ns, 0ULL, memory_order_relaxed);
        return;
    }

    if (g_debug_enabled && min_us > 0U &&
        atomic_exchange_explicit(&g_reflex_present_paced_logged, 1U, memory_order_relaxed) == 0U) {
        fprintf(stderr, SIL_RFX_TAG " Reflex Present1 tail pacing active (minIntervalUs=%u)\n",
                (unsigned)min_us);
        fflush(stderr);
    }
    (void)dx12_reflex_pace_now(min_us, allow_present_jit);
}

#if !defined(SIL_REFLEX_UNIT_TEST)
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
    make_arm64_detour(patch_set, (uint64_t)(uintptr_t)&SIL_RFX_SET_SLEEP_TRAMP);
    make_arm64_detour(patch_get, (uint64_t)(uintptr_t)&SIL_RFX_GET_STATUS_TRAMP);
    make_arm64_detour(patch_slp, (uint64_t)(uintptr_t)&SIL_RFX_SLEEP_TRAMP);

    if (patch_bytes(p_set, (const uint8_t *)patch_set, sizeof(patch_set), 1) != SIL_PATCH_OK) return;
    if (patch_bytes(p_get, (const uint8_t *)patch_get, sizeof(patch_get), 1) != SIL_PATCH_OK) {
        if (patch_bytes(p_set, (const uint8_t *)expected_set, sizeof(patch_set), 1) != SIL_PATCH_OK) {
            sil_patch_fatal_abort("failed to roll back SetSleepMode hook after GetSleepStatus failure", p_set, KERN_FAILURE);
        }
        return;
    }
    if (patch_bytes(p_slp, (const uint8_t *)patch_slp, sizeof(patch_slp), 1) != SIL_PATCH_OK) {
        if (patch_bytes(p_get, (const uint8_t *)expected_get, sizeof(patch_get), 1) != SIL_PATCH_OK) {
            sil_patch_fatal_abort("failed to roll back GetSleepStatus hook after Sleep failure", p_get, KERN_FAILURE);
        }
        if (patch_bytes(p_set, (const uint8_t *)expected_set, sizeof(patch_set), 1) != SIL_PATCH_OK) {
            sil_patch_fatal_abort("failed to roll back SetSleepMode hook after Sleep failure", p_set, KERN_FAILURE);
        }
        return;
    }

    /* Optional fail-closed hook for NvAPI_D3D_GetLatency (60-byte bzero stub). */
    int get_lat_hooked = 0;
    uint64_t p_get_lat = find_macho_sym(
        mh, slide, "__ZN5nvapi20NvAPI_D3D_GetLatencyEP8IUnknownP25_NV_LATENCY_RESULT_PARAMS");
    if (p_get_lat) {
        static const uint32_t expected_gl_head[8] = {
            0xb9400028U, /* ldr   w8, [x1] */
            0x51404d08U, /* sub   w8, w8, #0x13, lsl #12 */
            0x7130a11fU, /* cmp   w8, #0xc28 */
            0x54000141U, /* b.ne  +0x28 */
            0xf81e0ff2U, /* str   x18, [sp, #-0x20]! */
            0xa9017bfdU, /* stp   x29, x30, [sp, #0x10] */
            0x91002020U, /* add   x0, x1, #0x8 */
            0x52878001U  /* mov   w1, #0x3c00 */
        };
        static const uint32_t expected_gl_tail[6] = {
            0x52800000U, /* mov   w0, #0x0 */
            0xa9417bfdU, /* ldp   x29, x30, [sp, #0x10] */
            0xf84207f2U, /* ldr   x18, [sp], #0x20 */
            0xd65f03c0U, /* ret */
            0x12800000U, /* mov   w0, #-0x1 */
            0xd65f03c0U  /* ret */
        };
        uint32_t got_gl[15];
        if (safe_read(p_get_lat, got_gl, sizeof(got_gl)) &&
            memcmp(got_gl, expected_gl_head, sizeof(expected_gl_head)) == 0 &&
            (got_gl[8] & 0xFC000000U) == 0x94000000U /* bl _bzero */ &&
            memcmp(&got_gl[9], expected_gl_tail, sizeof(expected_gl_tail)) == 0) {
            uint32_t patch_gl[4];
            make_arm64_detour(patch_gl, (uint64_t)(uintptr_t)&SIL_RFX_GET_LATENCY_TRAMP);
            if (patch_bytes(p_get_lat, (const uint8_t *)patch_gl, sizeof(patch_gl), 1) == SIL_PATCH_OK) {
                get_lat_hooked = 1;
            }
        }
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
            uint32_t patch[4];
            make_arm64_detour(patch, (uint64_t)(uintptr_t)&SIL_RFX_FG_MPL_TRAMP);
            if (install_relay_hook(p_fg_mpl, p_fg_mpl + 16ULL, &SIL_RFX_ORIG_FG_MPL_RESUME,
                                   (const uint8_t *)patch, sizeof(patch)) == SIL_PATCH_OK) {
                fg_hooked++;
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
            uint32_t patch[4];
            make_arm64_detour(patch, (uint64_t)(uintptr_t)&SIL_RFX_FG_MTL_TRAMP);
            if (install_relay_hook(p_fg_mtl, p_fg_mtl + 16ULL, &SIL_RFX_ORIG_FG_MTL_RESUME,
                                   (const uint8_t *)patch, sizeof(patch)) == SIL_PATCH_OK) {
                fg_hooked++;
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
            uint32_t patch[4];
            make_arm64_detour(patch, (uint64_t)(uintptr_t)&SIL_RFX_PRESENT1_TRAMP);
            if (install_relay_hook(p_pres1, p_pres1 + 16ULL, &SIL_RFX_ORIG_PRES1_RESUME,
                                   (const uint8_t *)patch, sizeof(patch)) == SIL_PATCH_OK) {
                present1_hooked = 1;
            }
        }
    }

#if defined(SIL_BO6_EMBEDDED_REFLEX)
    atomic_store_explicit(&g_patched, 1, memory_order_release);
    fprintf(stderr,
            "[bo6-ca] hooked D3DMetal NvAPI Reflex sleep pacing (%s, BO6_REFLEX_SLEEP=1)\n",
            present1_hooked
                ? "SetSleepMode/GetSleepStatus/Sleep+Present1"
                : "SetSleepMode/GetSleepStatus/Sleep");
    if (get_lat_hooked || g_debug_enabled) {
        fprintf(stderr,
                "[bo6-ca] Metal Reflex active (getLatency=%d jit=%d boost=%d splashClamp=%d thermalCap=%d depth=%d fg=%d)\n",
                get_lat_hooked, g_jit_enabled, g_boost_enabled,
                g_splash_clamp_enabled, g_thermal_cap_enabled, g_jit_depth, fg_hooked);
    }
#else
    sil_dx12_reflex_sleep_active = 1;
    atomic_store_explicit(&g_patched, 1, memory_order_release);
    fprintf(stderr,
            "[dx12-reflex] hooked D3DMetal arm64 Reflex sleep pacing (%s, fg=%d)\n",
            present1_hooked
                ? "SetSleepMode/GetSleepStatus/Sleep+Present1"
                : "SetSleepMode/GetSleepStatus/Sleep",
            fg_hooked);
    if (get_lat_hooked || g_debug_enabled) {
        fprintf(stderr,
                "[dx12-reflex] Metal Reflex active (getLatency=%d jit=%d boost=%d splashClamp=%d thermalCap=%d depth=%d)\n",
                get_lat_hooked, g_jit_enabled, g_boost_enabled,
                g_splash_clamp_enabled, g_thermal_cap_enabled, g_jit_depth);
    }
#endif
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

    /* Optional fail-closed verification of x86_64 NvAPI_D3D_GetLatency stub (181B). */
    int get_lat_hooked = 0;
    uint64_t p_get_lat = find_macho_sym(
        mh, slide, "__ZN5nvapi20NvAPI_D3D_GetLatencyEP8IUnknownP25_NV_LATENCY_RESULT_PARAMS");
    if (p_get_lat) {
        static const uint8_t expected_gl_head[26] = {
            0xb8, 0xff, 0xff, 0xff, 0xff,
            0x81, 0x3a, 0x28, 0x3c, 0x01, 0x00,
            0x0f, 0x85, 0xa3, 0x00, 0x00, 0x00,
            0x56, 0x57,
            0x48, 0x81, 0xec, 0xa8, 0x00, 0x00, 0x00
        };
        static const uint8_t expected_gl_mid[13] = {
            0x48, 0x83, 0xc2, 0x08,
            0xbe, 0x00, 0x3c, 0x00, 0x00,
            0x48, 0x89, 0xd7,
            0xe8
        };
        static const uint8_t expected_gl_tail[3] = { 0x5f, 0x5e, 0xc3 };
        uint8_t got_gl[181];
        if (safe_read(p_get_lat, got_gl, sizeof(got_gl)) &&
            memcmp(got_gl, expected_gl_head, sizeof(expected_gl_head)) == 0 &&
            memcmp(got_gl + 0x59, expected_gl_mid, sizeof(expected_gl_mid)) == 0 &&
            memcmp(got_gl + 0xb2, expected_gl_tail, sizeof(expected_gl_tail)) == 0) {
            g_dx12_x64_get_latency_ok = 1U;
            get_lat_hooked = 1;
        }
    }

    uint8_t patch_qi[19];
    make_x64_detour(patch_qi, sizeof(patch_qi), (uint64_t)(uintptr_t)&dx12_nvapi_qi_tramp);
    SilPatchStatus st_qi = install_relay_hook(p_qi, p_qi + sizeof(expected_qi),
                                              &g_dx12_orig_qi_resume,
                                              patch_qi, sizeof(patch_qi));
    if (st_qi != SIL_PATCH_OK) {
        if (st_qi == SIL_PATCH_ERR_CLEAN) {
            g_dx12_x64_get_latency_ok = 0;
        }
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
            uint8_t patch[17];
            make_x64_detour(patch, sizeof(patch), (uint64_t)(uintptr_t)&dx12_fg_mpl_tramp);
            if (install_relay_hook(p_fg_mpl, p_fg_mpl + sizeof(expected_fg_mpl),
                                   &g_dx12_orig_fg_mpl_resume,
                                   patch, sizeof(patch)) == SIL_PATCH_OK) {
                fg_hooked++;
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
            uint8_t patch[17];
            make_x64_detour(patch, sizeof(patch), (uint64_t)(uintptr_t)&dx12_fg_mtl_tramp);
            if (install_relay_hook(p_fg_mtl, p_fg_mtl + sizeof(expected_fg_mtl),
                                   &g_dx12_orig_fg_mtl_resume,
                                   patch, sizeof(patch)) == SIL_PATCH_OK) {
                fg_hooked++;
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
            uint8_t patch[19];
            make_x64_detour(patch, sizeof(patch), (uint64_t)(uintptr_t)&dx12_present1_tramp);
            if (install_relay_hook(p_pres1, p_pres1 + sizeof(expected_pres1),
                                   &g_dx12_orig_present1_resume,
                                   patch, sizeof(patch)) == SIL_PATCH_OK) {
                present1_hooked = 1;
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
    if (get_lat_hooked || g_debug_enabled) {
        fprintf(stderr,
                "[dx12-reflex] Metal Reflex active (getLatency=%d jit=%d boost=%d splashClamp=%d thermalCap=%d depth=%d)\n",
                get_lat_hooked, g_jit_enabled, g_boost_enabled,
                g_splash_clamp_enabled, g_thermal_cap_enabled, g_jit_depth);
    }
    fflush(stderr);
}
#endif

#if defined(SIL_BO6_EMBEDDED_REFLEX)
/* Embedded entry points invoked strictly by bo6-crossarch-nop.c after BO6
 * process scoping, BO6_CROSSARCH_NOP!=0, and BO6_REFLEX_SLEEP!=0 gates pass. */
__attribute__((visibility("hidden")))
void bo6_reflex_engine_init(int debug_enabled)
{
    g_fg_recovery_enabled = !env_is_zero("SIL_DX12_FG_FOCUS_RECOVERY");
    g_jit_enabled = !env_is_zero("SIL_REFLEX_JIT");
    g_auto_present_jit = env_is_truthy("SIL_REFLEX_AUTO_PRESENT_JIT");
    g_boost_enabled = !env_is_zero("SIL_REFLEX_BOOST");
    g_boost_on_ll = env_is_truthy("SIL_REFLEX_BOOST_ON_LL");
    g_splash_clamp_enabled = !env_is_zero("SIL_REFLEX_SPLASH_CLAMP");
    g_thermal_cap_enabled = env_is_truthy("SIL_THERMAL_CAP");

    const char *depth_env = getenv("SIL_REFLEX_JIT_DEPTH");
    if (depth_env && depth_env[0]) {
        long d = strtol(depth_env, NULL, 10);
        if (d >= 0 && d <= 3) g_jit_depth = (int)d;
    }

    const char *hz_env = getenv("SIL_DISPLAY_HZ");
    if (hz_env && hz_env[0]) {
        long hz = strtol(hz_env, NULL, 10);
        if (hz >= 24 && hz <= 480) {
            atomic_store_explicit(&g_display_hz, (uint32_t)hz, memory_order_release);
            atomic_store_explicit(&g_display_hz_known, 1, memory_order_release);
            atomic_store_explicit(&g_display_hz_env_locked, 1, memory_order_release);
        }
    }

    g_debug_enabled = debug_enabled ? 1 : 0;
    ensure_mach_timebase();
    dx12_reflex_metal_init(g_debug_enabled);
}

__attribute__((visibility("hidden")))
int bo6_reflex_hook_d3dmetal(const struct mach_header_64 *mh, intptr_t slide)
{
    try_hook_d3dmetal(mh, slide);
    return atomic_load_explicit(&g_patched, memory_order_acquire);
}
#else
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
    if (patch_bytes(slot_va, (const uint8_t *)&repl, sizeof(repl), 0) == SIL_PATCH_OK) {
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
    g_jit_enabled = !env_is_zero("SIL_REFLEX_JIT");
    g_auto_present_jit = env_is_truthy("SIL_REFLEX_AUTO_PRESENT_JIT");
    g_boost_enabled = !env_is_zero("SIL_REFLEX_BOOST");
    g_boost_on_ll = env_is_truthy("SIL_REFLEX_BOOST_ON_LL");
    g_splash_clamp_enabled = !env_is_zero("SIL_REFLEX_SPLASH_CLAMP");
    g_thermal_cap_enabled = env_is_truthy("SIL_THERMAL_CAP");

    const char *depth_env = getenv("SIL_REFLEX_JIT_DEPTH");
    if (depth_env && depth_env[0]) {
        long d = strtol(depth_env, NULL, 10);
        if (d >= 0 && d <= 3) g_jit_depth = (int)d;
    }

    const char *hz_env = getenv("SIL_DISPLAY_HZ");
    if (hz_env && hz_env[0]) {
        long hz = strtol(hz_env, NULL, 10);
        if (hz >= 24 && hz <= 480) {
            atomic_store_explicit(&g_display_hz, (uint32_t)hz, memory_order_release);
            atomic_store_explicit(&g_display_hz_known, 1, memory_order_release);
            atomic_store_explicit(&g_display_hz_env_locked, 1, memory_order_release);
        }
    }

    const char *ddbg = getenv("SIL_DX12_REFLEX_DEBUG");
    const char *dbg = getenv("SIL_REFLEX_DEBUG");
    const char *bdbg = getenv("BO6_CA_DEBUG");
    if ((ddbg && ddbg[0] && ddbg[0] != '0') ||
        (dbg && dbg[0] && dbg[0] != '0') ||
        (bdbg && bdbg[0] && bdbg[0] != '0')) {
        g_debug_enabled = 1;
    }

    ensure_mach_timebase();

#if defined(__aarch64__) || defined(__x86_64__)
    if (reflex_on) {
        dx12_reflex_metal_init(g_debug_enabled);
    }
#endif

    _dyld_register_func_for_add_image(on_dyld_image_added);
}
#endif /* !SIL_BO6_EMBEDDED_REFLEX */
#endif
