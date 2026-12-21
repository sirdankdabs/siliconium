/*
 * Siliconium: Clean-room MIT Metal 4 / Metal 3 public GPU completion telemetry
 * tap + AppKit focus / thermal / display refresh bridge for
 * libdx12-reflex-sleep-{arm64,x86_64}.dylib and libbo6-crossarch-arm64.dylib.
 *
 * Design:
 *   - 100% public Apple Metal 4 (MTL4CommandQueue / MTL4CommitOptions /
 *     MTL4CommitFeedback), Metal 3 (MTLCommandBuffer), and Foundation APIs.
 *   - ZERO private GPTK / D3DMetal struct offsets.
 *   - ZERO CAMetalLayer.framebufferOnly mutations (preserves Direct-to-Display).
 *   - ZERO hard-linked macOS 26+ symbols (uses NSClassFromString / sel_registerName
 *     so -mmacosx-version-min=15.0 loads cleanly on macOS 15-27).
 *   - ZERO unconditional constructor: armed strictly by dx12-reflex-sleep.c only
 *     after process allowlist, opt-out, and BO6 double-hook guards pass.
 *   - Inheritance-safe ObjC swizzling that resolves original IMPs per selector
 *     through the class hierarchy, never publishes empty/NULL shadow slots,
 *     publishes all original IMPs atomically before installing replacements, and
 *     chains cleanly with libdx12-direct-scanout-arm64.dylib regardless of load
 *     order.
 *   - All +1 Cocoa `new*` factory swizzles use opaque `void *` pass-through so
 *     ARC never alters retain counts on D3DMetal-owned queues or drawables.
 *   - Queue-local (lock-protected, bounded TTL) Metal 4 waitForDrawable: tracking
 *     keyed by queue pointer so cross-thread wait/commit and interleaved
 *     multi-queue waits never lose present classification.
 *   - Supports both single-use and reusable MTL4CommitOptions instances safely:
 *     macOS Metal 4 drains MTL4CommitOptions feedback handlers on commit, so
 *     attaching a one-shot (`atomic_int fired`) feedback block per tracked commit
 *     under a thread-local re-entrancy guard handles both drain-on-commit and
 *     retained-handler semantics with zero dropped frames or duplicate replays.
 *   - Supports D3DMetal's split render/present MTL4CommandQueue architecture by
 *     probing early non-present commits across ANY MTL4CommandQueue (up to 8 per
 *     epoch) and forwarding samples to dx12-reflex-sleep.c for <50 us empty
 *     CommitSignalFeedback fence filtering and causal sim_start_ns validation.
 */

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <stdatomic.h>
#import <stdint.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <time.h>

/* Callbacks implemented in dx12-reflex-sleep.c (hidden visibility). */
__attribute__((visibility("hidden")))
extern uint64_t dx12_reflex_on_gpu_present_submitted(uint64_t submit_seq, uint64_t submit_ns);
__attribute__((visibility("hidden")))
extern void dx12_reflex_on_gpu_present_completed_gen(uint64_t submit_seq,
                                                     uint64_t inflight_gen,
                                                     uint64_t render_start_ns,
                                                     uint64_t present_start_ns,
                                                     uint64_t gpu_end_ns,
                                                     int had_error);
__attribute__((visibility("hidden")))
extern void dx12_reflex_on_gpu_render_probe(uint64_t epoch,
                                            uint64_t gpu_start_ns,
                                            uint64_t gpu_end_ns);
__attribute__((visibility("hidden")))
extern int  dx12_reflex_epoch_has_render_probe(uint64_t epoch);
__attribute__((visibility("hidden")))
extern void dx12_reflex_on_app_active_changed(int is_active);
__attribute__((visibility("hidden")))
extern void dx12_reflex_on_thermal_state_changed(int thermal_state);
__attribute__((visibility("hidden")))
extern void dx12_reflex_on_display_hz_updated(uint32_t hz);

#if defined(SIL_BO6_EMBEDDED_REFLEX)
#define SIL_M4_LOG_TAG "[bo6-ca]"
#else
#define SIL_M4_LOG_TAG "[dx12-reflex]"
#endif

#define MAX_SWIZZLED_CLASSES     16
#define MAX_SEEN_CLASSES         32
#define MTL3_TAG_RING_SZ         64
#define MTL4_WAIT_TABLE_SZ       64
#define MTL4_WAIT_TTL_NS         500000000ULL /* 500 ms stale wait expiry */
#define M4_MAX_PROBES_PER_EPOCH  8U

typedef void  (*mtl4_wait_imp_t)(id, SEL, id);
typedef void  (*mtl4_commit_opts_imp_t)(id, SEL, const void *, NSUInteger, id);
typedef void  (*mtl4_commit_imp_t)(id, SEL, const void *, NSUInteger);

typedef void  (*mtl3_present_imp_t)(id, SEL, id);
typedef void  (*mtl3_present_at_imp_t)(id, SEL, id, CFTimeInterval);
typedef void  (*mtl3_present_after_imp_t)(id, SEL, id, CFTimeInterval);
typedef void  (*mtl3_commit_imp_t)(id, SEL);

typedef void *(*dev_new_q_imp_t)(id, SEL);
typedef void *(*dev_new_q4_desc_imp_t)(id, SEL, id, NSError *__autoreleasing *);
typedef void *(*dev_new_q3_max_imp_t)(id, SEL, NSUInteger);
typedef void *(*layer_next_drawable_imp_t)(id, SEL);

typedef enum {
    METHOD_HOOK_UNAVAILABLE = 0,
    METHOD_HOOK_FRESH       = 1,
    METHOD_HOOK_INHERITED   = 2
} MethodHookStatus;

typedef enum {
    Q4_FIELD_WAIT = 0,
    Q4_FIELD_COMMIT_OPTS,
    Q4_FIELD_COMMIT
} Q4OrigField;

typedef enum {
    CB3_FIELD_PRESENT = 0,
    CB3_FIELD_PRESENT_AT,
    CB3_FIELD_PRESENT_AFTER,
    CB3_FIELD_COMMIT
} Cb3OrigField;

typedef enum {
    DEV_FIELD_NEW_Q4 = 0,
    DEV_FIELD_NEW_Q4_DESC,
    DEV_FIELD_NEW_Q3,
    DEV_FIELD_NEW_Q3_MAX
} DevOrigField;

typedef struct {
    _Atomic(uintptr_t) cls;
    _Atomic(uintptr_t) orig_wait_drawable;
    _Atomic(uintptr_t) orig_commit_opts;
    _Atomic(uintptr_t) orig_commit;
} Mtl4QueueHook;

typedef struct {
    _Atomic(uintptr_t) cls;
    _Atomic(uintptr_t) orig_present;
    _Atomic(uintptr_t) orig_present_at;
    _Atomic(uintptr_t) orig_present_after;
    _Atomic(uintptr_t) orig_commit;
} Mtl3CmdBufHook;

typedef struct {
    _Atomic(uintptr_t) cls;
    _Atomic(uintptr_t) orig_new_q4;
    _Atomic(uintptr_t) orig_new_q4_desc;
    _Atomic(uintptr_t) orig_new_q3;
    _Atomic(uintptr_t) orig_new_q3_max;
} MtlDeviceHook;

typedef struct {
    uintptr_t cb_ptr;
    uint64_t  tag_ns;
} Mtl3PresentTag;

typedef struct {
    uintptr_t queue_ptr;
    uint64_t  wait_ns;
} Mtl4WaitTag;

typedef struct {
    void *self_ptr;
    Class cls;
    IMP   orig_imp;
} SwizzleActiveFrame;

static os_unfair_lock            g_m4_lock = OS_UNFAIR_LOCK_INIT;
static int                       g_m4_debug = 0;
static atomic_int                g_m4_init_started = 0;
static atomic_int                g_m4_initialized = 0;
static atomic_int                g_m4_cametal_probed = 0;
static atomic_int                g_m4_default_dev_probed = 0;
static atomic_int                g_m4_cametal_hooked = 0;
static atomic_int                g_m4_tap_disabled = 0;

/* Cached dynamic selectors & classes (zero hard macOS 26+ symbols). */
static Class       g_cls_mtl4_commit_options = Nil;
static SEL         g_sel_waitForDrawable = NULL;
static SEL         g_sel_commitCountOptions = NULL;
static SEL         g_sel_commitCount = NULL;
static SEL         g_sel_addFeedbackHandler = NULL;
static SEL         g_sel_GPUStartTime = NULL;
static SEL         g_sel_GPUEndTime = NULL;
static SEL         g_sel_error = NULL;
static SEL         g_sel_newMTL4CommandQueue = NULL;
static SEL         g_sel_newMTL4CommandQueueDesc = NULL;

static _Atomic(uintptr_t) g_orig_cametal_nextDrawable = 0;

/* Swizzled concrete class tables (published under g_m4_lock, atomic acquire reads). */
static Mtl4QueueHook      g_q4_hooks[MAX_SWIZZLED_CLASSES];
static atomic_uint        g_q4_hook_cnt = 0;
static _Atomic(uintptr_t) g_q4_seen_cls[MAX_SEEN_CLASSES];
static atomic_uint        g_q4_seen_cnt = 0;

static Mtl3CmdBufHook     g_cb3_hooks[MAX_SWIZZLED_CLASSES];
static atomic_uint        g_cb3_hook_cnt = 0;
static _Atomic(uintptr_t) g_cb3_seen_cls[MAX_SEEN_CLASSES];
static atomic_uint        g_cb3_seen_cnt = 0;

static MtlDeviceHook      g_dev_hooks[MAX_SWIZZLED_CLASSES];
static atomic_uint        g_dev_hook_cnt = 0;
static _Atomic(uintptr_t) g_dev_seen_cls[MAX_SEEN_CLASSES];
static atomic_uint        g_dev_seen_cnt = 0;

/* Present-tracking state for Metal 4 and Metal 3. */
static atomic_uint_least64_t g_submit_seq = 1ULL;
static atomic_uint_least64_t g_mtl4_present_seen = 0ULL;
static atomic_uint_least64_t g_mtl4_probe_state = 0ULL; /* (epoch << 4) | count */
static atomic_uint_least64_t g_mtl3_present_seen = 0ULL;
static atomic_uint_least64_t g_mtl3_probe_state = 0ULL; /* (epoch << 4) | count */

static os_unfair_lock  g_mtl4_wait_lock = OS_UNFAIR_LOCK_INIT;
static Mtl4WaitTag     g_mtl4_waits[MTL4_WAIT_TABLE_SZ];

static os_unfair_lock  g_mtl3_tag_lock = OS_UNFAIR_LOCK_INIT;
static Mtl3PresentTag  g_mtl3_present_tags[MTL3_TAG_RING_SZ];

static __thread int                t_in_m4_commit = 0;
static __thread SwizzleActiveFrame t_act_q4_wait = { NULL, Nil, NULL };
static __thread SwizzleActiveFrame t_act_q4_commit_opts = { NULL, Nil, NULL };
static __thread SwizzleActiveFrame t_act_q4_commit = { NULL, Nil, NULL };
static __thread SwizzleActiveFrame t_act_cb3_present = { NULL, Nil, NULL };
static __thread SwizzleActiveFrame t_act_cb3_present_at = { NULL, Nil, NULL };
static __thread SwizzleActiveFrame t_act_cb3_present_after = { NULL, Nil, NULL };
static __thread SwizzleActiveFrame t_act_cb3_commit = { NULL, Nil, NULL };
static __thread SwizzleActiveFrame t_act_dev_q4 = { NULL, Nil, NULL };
static __thread SwizzleActiveFrame t_act_dev_q4_desc = { NULL, Nil, NULL };
static __thread SwizzleActiveFrame t_act_dev_q3 = { NULL, Nil, NULL };
static __thread SwizzleActiveFrame t_act_dev_q3_max = { NULL, Nil, NULL };

static inline uint64_t now_uptime_ns(void)
{
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

static inline uint64_t sec_to_ns_checked(double sec)
{
    if (!isfinite(sec) || sec <= 0.0 || sec > 1.0e10) return 0ULL;
    return (uint64_t)(sec * 1.0e9 + 0.5);
}

static int claim_epoch_render_probe(atomic_uint_least64_t *probe_state, uint64_t ep)
{
    if (ep == 0ULL || dx12_reflex_epoch_has_render_probe(ep)) return 0;
    uint64_t cur = atomic_load_explicit(probe_state, memory_order_acquire);
    for (;;) {
        uint64_t cur_ep = cur >> 4;
        uint64_t cur_cnt = cur & 0xFULL;
        uint64_t next;
        if (cur_ep != ep) {
            next = (ep << 4) | 1ULL;
        } else if (cur_cnt < (uint64_t)M4_MAX_PROBES_PER_EPOCH) {
            next = (ep << 4) | (cur_cnt + 1ULL);
        } else {
            return 0;
        }
        if (atomic_compare_exchange_weak_explicit(probe_state, &cur, next,
                                                  memory_order_acq_rel, memory_order_acquire)) {
            return 1;
        }
    }
}

static int class_is_seen(_Atomic(uintptr_t) *tbl, atomic_uint *cntp, Class cls)
{
    uintptr_t target = (uintptr_t)cls;
    uint32_t n = atomic_load_explicit(cntp, memory_order_acquire);
    for (uint32_t i = 0; i < n && i < MAX_SEEN_CLASSES; i++) {
        if (atomic_load_explicit(&tbl[i], memory_order_acquire) == target) {
            return 1;
        }
    }
    return 0;
}

static void mark_class_seen_locked(_Atomic(uintptr_t) *tbl, atomic_uint *cntp, Class cls)
{
    uintptr_t target = (uintptr_t)cls;
    uint32_t n = atomic_load_explicit(cntp, memory_order_relaxed);
    for (uint32_t i = 0; i < n && i < MAX_SEEN_CLASSES; i++) {
        if (atomic_load_explicit(&tbl[i], memory_order_relaxed) == target) return;
    }
    if (n < MAX_SEEN_CLASSES) {
        atomic_store_explicit(&tbl[n], target, memory_order_release);
        atomic_store_explicit(cntp, n + 1U, memory_order_release);
    }
}

static MethodHookStatus inspect_method_for_hook(Class cls, SEL sel, IMP replacement,
                                                unsigned expected_args, char expected_ret,
                                                IMP *orig_out)
{
    if (orig_out) *orig_out = NULL;
    if (!cls || !sel || !replacement) return METHOD_HOOK_UNAVAILABLE;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return METHOD_HOOK_UNAVAILABLE;
    if (expected_args > 0U && method_getNumberOfArguments(m) != expected_args) {
        return METHOD_HOOK_UNAVAILABLE;
    }
    const char *enc = method_getTypeEncoding(m);
    if (!enc) return METHOD_HOOK_UNAVAILABLE;
    if (expected_ret != '\0' && enc[0] != expected_ret) {
        return METHOD_HOOK_UNAVAILABLE;
    }
    IMP orig = method_getImplementation(m);
    if (!orig) return METHOD_HOOK_UNAVAILABLE;
    if (orig == replacement) return METHOD_HOOK_INHERITED;
    if (orig_out) *orig_out = orig;
    return METHOD_HOOK_FRESH;
}

/* Inheritance-safe instance method swizzle (never mutates a superclass IMP). */
static IMP install_method_override(Class cls, SEL sel, IMP replacement)
{
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NULL;
    const char *enc = method_getTypeEncoding(m);
    if (!enc) return NULL;
    IMP orig = method_getImplementation(m);
    if (!orig || orig == replacement) return NULL;
    if (!class_addMethod(cls, sel, replacement, enc)) {
        IMP prev = method_setImplementation(m, replacement);
        if (prev && prev != replacement) {
            orig = prev;
        }
    }
    return orig;
}

/* --- Display refresh rate query (pure dynamic, zero AppKit/CG hard links) --- */
static uint32_t query_display_hz_dynamic(void)
{
    const char *env_hz = getenv("SIL_DISPLAY_HZ");
    if (env_hz && env_hz[0]) {
        long v = strtol(env_hz, NULL, 10);
        if (v >= 24 && v <= 480) return (uint32_t)v;
    }

    if ([NSThread isMainThread]) {
        void **nsAppPtr = (void **)dlsym(RTLD_DEFAULT, "NSApp");
        if (nsAppPtr && *nsAppPtr != NULL) {
            Class scrCls = NSClassFromString(@"NSScreen");
            SEL selMain = sel_registerName("mainScreen");
            SEL selMaxFps = sel_registerName("maximumFramesPerSecond");
            if (scrCls && [scrCls respondsToSelector:selMain]) {
                id mainScr = ((id (*)(id, SEL))objc_msgSend)(scrCls, selMain);
                if (mainScr && [mainScr respondsToSelector:selMaxFps]) {
                    NSInteger fps = ((NSInteger (*)(id, SEL))objc_msgSend)(mainScr, selMaxFps);
                    if (fps >= 24 && fps <= 480) return (uint32_t)fps;
                }
            }
        }
    }

    void *cg = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
                      RTLD_LAZY | RTLD_NOLOAD);
    if (cg) {
        typedef uint32_t (*cg_main_id_fn)(void);
        typedef void *(*cg_copy_mode_fn)(uint32_t);
        typedef double (*cg_mode_hz_fn)(void *);
        typedef void (*cg_mode_rel_fn)(void *);

        cg_main_id_fn fn_main = (cg_main_id_fn)dlsym(cg, "CGMainDisplayID");
        cg_copy_mode_fn fn_copy = (cg_copy_mode_fn)dlsym(cg, "CGDisplayCopyDisplayMode");
        cg_mode_hz_fn fn_hz = (cg_mode_hz_fn)dlsym(cg, "CGDisplayModeGetRefreshRate");
        cg_mode_rel_fn fn_rel = (cg_mode_rel_fn)dlsym(cg, "CGDisplayModeRelease");
        if (fn_main && fn_copy && fn_hz && fn_rel) {
            uint32_t did = fn_main();
            void *mode = fn_copy(did);
            if (mode) {
                double hz = fn_hz(mode);
                fn_rel(mode);
                if (isfinite(hz) && hz >= 24.0 && hz <= 480.0) {
                    return (uint32_t)(hz + 0.5);
                }
            }
        }
    }
    return 0U;
}

static void refresh_display_hz(void)
{
    uint32_t hz = query_display_hz_dynamic();
    if (hz >= 24U && hz <= 480U) {
        dx12_reflex_on_display_hz_updated(hz);
    }
}

static int map_thermal_state(NSProcessInfoThermalState st)
{
    switch (st) {
        case NSProcessInfoThermalStateNominal:  return 0;
        case NSProcessInfoThermalStateFair:     return 1;
        case NSProcessInfoThermalStateSerious:  return 2;
        case NSProcessInfoThermalStateCritical: return 3;
        default:                                return 0;
    }
}

/* --- Per-selector, inheritance-safe atomic lookup helpers --- */
static _Atomic(uintptr_t) *q4_field_ptr(Mtl4QueueHook *hk, Q4OrigField field)
{
    switch (field) {
        case Q4_FIELD_WAIT:        return &hk->orig_wait_drawable;
        case Q4_FIELD_COMMIT_OPTS: return &hk->orig_commit_opts;
        case Q4_FIELD_COMMIT:      return &hk->orig_commit;
    }
    return NULL;
}

static IMP resolve_q4_orig(Class start_cls, Q4OrigField field, IMP skip_imp, Class *matched_cls_out)
{
    uint32_t n = atomic_load_explicit(&g_q4_hook_cnt, memory_order_acquire);
    for (Class c = start_cls; c != Nil; c = class_getSuperclass(c)) {
        uintptr_t tc = (uintptr_t)c;
        for (uint32_t i = 0; i < n && i < MAX_SWIZZLED_CLASSES; i++) {
            if (atomic_load_explicit(&g_q4_hooks[i].cls, memory_order_acquire) == tc) {
                _Atomic(uintptr_t) *fp = q4_field_ptr(&g_q4_hooks[i], field);
                uintptr_t fn = fp ? atomic_load_explicit(fp, memory_order_acquire) : 0U;
                if (fn != 0U && (IMP)fn != skip_imp) {
                    if (matched_cls_out) *matched_cls_out = c;
                    return (IMP)fn;
                }
            }
        }
    }
    return NULL;
}

static _Atomic(uintptr_t) *cb3_field_ptr(Mtl3CmdBufHook *hk, Cb3OrigField field)
{
    switch (field) {
        case CB3_FIELD_PRESENT:       return &hk->orig_present;
        case CB3_FIELD_PRESENT_AT:    return &hk->orig_present_at;
        case CB3_FIELD_PRESENT_AFTER: return &hk->orig_present_after;
        case CB3_FIELD_COMMIT:        return &hk->orig_commit;
    }
    return NULL;
}

static IMP resolve_cb3_orig(Class start_cls, Cb3OrigField field, IMP skip_imp, Class *matched_cls_out)
{
    uint32_t n = atomic_load_explicit(&g_cb3_hook_cnt, memory_order_acquire);
    for (Class c = start_cls; c != Nil; c = class_getSuperclass(c)) {
        uintptr_t tc = (uintptr_t)c;
        for (uint32_t i = 0; i < n && i < MAX_SWIZZLED_CLASSES; i++) {
            if (atomic_load_explicit(&g_cb3_hooks[i].cls, memory_order_acquire) == tc) {
                _Atomic(uintptr_t) *fp = cb3_field_ptr(&g_cb3_hooks[i], field);
                uintptr_t fn = fp ? atomic_load_explicit(fp, memory_order_acquire) : 0U;
                if (fn != 0U && (IMP)fn != skip_imp) {
                    if (matched_cls_out) *matched_cls_out = c;
                    return (IMP)fn;
                }
            }
        }
    }
    return NULL;
}

static _Atomic(uintptr_t) *dev_field_ptr(MtlDeviceHook *hk, DevOrigField field)
{
    switch (field) {
        case DEV_FIELD_NEW_Q4:      return &hk->orig_new_q4;
        case DEV_FIELD_NEW_Q4_DESC: return &hk->orig_new_q4_desc;
        case DEV_FIELD_NEW_Q3:      return &hk->orig_new_q3;
        case DEV_FIELD_NEW_Q3_MAX:  return &hk->orig_new_q3_max;
    }
    return NULL;
}

static IMP resolve_dev_orig(Class start_cls, DevOrigField field, IMP skip_imp, Class *matched_cls_out)
{
    uint32_t n = atomic_load_explicit(&g_dev_hook_cnt, memory_order_acquire);
    for (Class c = start_cls; c != Nil; c = class_getSuperclass(c)) {
        uintptr_t tc = (uintptr_t)c;
        for (uint32_t i = 0; i < n && i < MAX_SWIZZLED_CLASSES; i++) {
            if (atomic_load_explicit(&g_dev_hooks[i].cls, memory_order_acquire) == tc) {
                _Atomic(uintptr_t) *fp = dev_field_ptr(&g_dev_hooks[i], field);
                uintptr_t fn = fp ? atomic_load_explicit(fp, memory_order_acquire) : 0U;
                if (fn != 0U && (IMP)fn != skip_imp) {
                    if (matched_cls_out) *matched_cls_out = c;
                    return (IMP)fn;
                }
            }
        }
    }
    return NULL;
}

/* --- Queue-local (NOT thread-local) Metal 4 waitForDrawable: tracking --- */
static void mtl4_mark_wait_queue(id queue)
{
    uintptr_t ptr = (uintptr_t)(__bridge void *)queue;
    if (ptr == 0U) return;
    uint64_t now = now_uptime_ns();
    atomic_store_explicit(&g_mtl4_present_seen, 1ULL, memory_order_release);

    os_unfair_lock_lock(&g_mtl4_wait_lock);
    int empty_idx = -1;
    int oldest_idx = 0;
    uint64_t oldest_ns = UINT64_MAX;
    for (int i = 0; i < MTL4_WAIT_TABLE_SZ; i++) {
        uintptr_t qp = g_mtl4_waits[i].queue_ptr;
        if (qp == ptr) {
            g_mtl4_waits[i].wait_ns = now;
            os_unfair_lock_unlock(&g_mtl4_wait_lock);
            return;
        }
        if (qp != 0U && now >= g_mtl4_waits[i].wait_ns &&
            (now - g_mtl4_waits[i].wait_ns) >= MTL4_WAIT_TTL_NS) {
            /* Opportunistically evict expired/dead queue markers. */
            g_mtl4_waits[i].queue_ptr = 0U;
            g_mtl4_waits[i].wait_ns = 0ULL;
            qp = 0U;
        }
        if (qp == 0U && empty_idx < 0) {
            empty_idx = i;
        } else if (qp != 0U && g_mtl4_waits[i].wait_ns < oldest_ns) {
            oldest_ns = g_mtl4_waits[i].wait_ns;
            oldest_idx = i;
        }
    }
    int dst = (empty_idx >= 0) ? empty_idx : oldest_idx;
    g_mtl4_waits[dst].queue_ptr = ptr;
    g_mtl4_waits[dst].wait_ns = now;
    os_unfair_lock_unlock(&g_mtl4_wait_lock);
}

static int mtl4_peek_wait_queue(id queue)
{
    uintptr_t ptr = (uintptr_t)(__bridge void *)queue;
    if (ptr == 0U) return 0;
    uint64_t now = now_uptime_ns();
    int found = 0;

    os_unfair_lock_lock(&g_mtl4_wait_lock);
    for (int i = 0; i < MTL4_WAIT_TABLE_SZ; i++) {
        if (g_mtl4_waits[i].queue_ptr == ptr) {
            uint64_t wns = g_mtl4_waits[i].wait_ns;
            if (now < wns || (now - wns) < MTL4_WAIT_TTL_NS) {
                found = 1;
            } else {
                g_mtl4_waits[i].queue_ptr = 0U;
                g_mtl4_waits[i].wait_ns = 0ULL;
            }
            break;
        }
    }
    os_unfair_lock_unlock(&g_mtl4_wait_lock);
    return found;
}

static int mtl4_consume_wait_queue(id queue)
{
    uintptr_t ptr = (uintptr_t)(__bridge void *)queue;
    if (ptr == 0U) return 0;
    uint64_t now = now_uptime_ns();
    int found = 0;

    os_unfair_lock_lock(&g_mtl4_wait_lock);
    for (int i = 0; i < MTL4_WAIT_TABLE_SZ; i++) {
        uintptr_t qp = g_mtl4_waits[i].queue_ptr;
        if (qp == ptr) {
            uint64_t wns = g_mtl4_waits[i].wait_ns;
            g_mtl4_waits[i].queue_ptr = 0U;
            g_mtl4_waits[i].wait_ns = 0ULL;
            if (now < wns || (now - wns) < MTL4_WAIT_TTL_NS) {
                found = 1;
            }
            break;
        }
        if (qp != 0U && now >= g_mtl4_waits[i].wait_ns &&
            (now - g_mtl4_waits[i].wait_ns) >= MTL4_WAIT_TTL_NS) {
            g_mtl4_waits[i].queue_ptr = 0U;
            g_mtl4_waits[i].wait_ns = 0ULL;
        }
    }
    os_unfair_lock_unlock(&g_mtl4_wait_lock);
    return found;
}

/* --- Metal 4 MTL4CommandQueue swizzled implementations --- */
static void m4_swizzled_waitForDrawable(id self, SEL _cmd, id drawable)
{
    void *self_ptr = (__bridge void *)self;
    int is_super = (t_act_q4_wait.self_ptr == self_ptr && t_act_q4_wait.cls != Nil);
    Class start_cls = is_super ? class_getSuperclass(t_act_q4_wait.cls) : object_getClass(self);
    IMP skip_imp = is_super ? t_act_q4_wait.orig_imp : NULL;
    Class matched_cls = Nil;
    mtl4_wait_imp_t orig = (mtl4_wait_imp_t)resolve_q4_orig(start_cls, Q4_FIELD_WAIT, skip_imp, &matched_cls);

    if (orig) {
        SwizzleActiveFrame prev = t_act_q4_wait;
        t_act_q4_wait.self_ptr = self_ptr;
        t_act_q4_wait.cls = matched_cls;
        t_act_q4_wait.orig_imp = (IMP)orig;
        orig(self, _cmd, drawable);
        t_act_q4_wait = prev;
    }
    if (!is_super && drawable != nil) {
        mtl4_mark_wait_queue(self);
    }
}

static void m4_swizzled_commit_count_options(id self, SEL _cmd,
                                             const void *cmdBufs, NSUInteger count,
                                             id options)
{
    void *self_ptr = (__bridge void *)self;
    int is_super = (t_act_q4_commit_opts.self_ptr == self_ptr && t_act_q4_commit_opts.cls != Nil);
    Class start_cls = is_super ? class_getSuperclass(t_act_q4_commit_opts.cls) : object_getClass(self);
    IMP skip_imp = is_super ? t_act_q4_commit_opts.orig_imp : NULL;
    Class matched_cls = Nil;
    mtl4_commit_opts_imp_t orig = (mtl4_commit_opts_imp_t)resolve_q4_orig(
        start_cls, Q4_FIELD_COMMIT_OPTS, skip_imp, &matched_cls);
    if (!orig) return;

    if (t_in_m4_commit) {
        SwizzleActiveFrame prev = t_act_q4_commit_opts;
        t_act_q4_commit_opts.self_ptr = self_ptr;
        t_act_q4_commit_opts.cls = matched_cls;
        t_act_q4_commit_opts.orig_imp = (IMP)orig;
        orig(self, _cmd, cmdBufs, count, options);
        t_act_q4_commit_opts = prev;
        return;
    }

    id useOpts = options;
    int is_present = (count > 0U) ? mtl4_consume_wait_queue(self) : 0;

    if (is_present && count > 0U) {
        if (useOpts == nil && g_cls_mtl4_commit_options != Nil) {
            useOpts = [[g_cls_mtl4_commit_options alloc] init];
        }
        if (useOpts != nil && [useOpts respondsToSelector:g_sel_addFeedbackHandler]) {
            uint64_t now = now_uptime_ns();
            uint64_t seq = atomic_fetch_add_explicit(&g_submit_seq, 1ULL, memory_order_acq_rel);
            uint64_t gen = dx12_reflex_on_gpu_present_submitted(seq, now);
            __block atomic_int fired = 0;
            void (^fbBlock)(id) = ^(id fb) {
                if (atomic_exchange_explicit(&fired, 1, memory_order_acq_rel) != 0) return;
                double gs = 0.0, ge = 0.0;
                id err = nil;
                if (fb != nil) {
                    gs = ((double (*)(id, SEL))objc_msgSend)(fb, g_sel_GPUStartTime);
                    ge = ((double (*)(id, SEL))objc_msgSend)(fb, g_sel_GPUEndTime);
                    err = ((id (*)(id, SEL))objc_msgSend)(fb, g_sel_error);
                }
                uint64_t gs_ns = sec_to_ns_checked(gs);
                uint64_t ge_ns = sec_to_ns_checked(ge);
                dx12_reflex_on_gpu_present_completed_gen(seq, gen, 0ULL, gs_ns, ge_ns,
                                                         err != nil ? 1 : 0);
            };
            id copied = [fbBlock copy];
            ((void (*)(id, SEL, id))objc_msgSend)(useOpts, g_sel_addFeedbackHandler, copied);
        }
    } else if (count > 0U &&
               atomic_load_explicit(&g_mtl4_present_seen, memory_order_acquire) != 0ULL) {
        /* D3DMetal uses separate render and present MTL4CommandQueues: probe early
         * non-present render commits on ANY MTL4CommandQueue until a real (>=50 us,
         * post-Sleep) render CB records the frame epoch's GPUStartTime. */
        uint64_t ep = atomic_load_explicit(&g_submit_seq, memory_order_acquire);
        if (claim_epoch_render_probe(&g_mtl4_probe_state, ep)) {
            if (useOpts == nil && g_cls_mtl4_commit_options != Nil) {
                useOpts = [[g_cls_mtl4_commit_options alloc] init];
            }
            if (useOpts != nil && [useOpts respondsToSelector:g_sel_addFeedbackHandler]) {
                __block atomic_int fired = 0;
                void (^probeBlock)(id) = ^(id fb) {
                    if (atomic_exchange_explicit(&fired, 1, memory_order_acq_rel) != 0) return;
                    if (fb == nil) return;
                    id err = ((id (*)(id, SEL))objc_msgSend)(fb, g_sel_error);
                    if (err != nil) return;
                    double gs = ((double (*)(id, SEL))objc_msgSend)(fb, g_sel_GPUStartTime);
                    double ge = ((double (*)(id, SEL))objc_msgSend)(fb, g_sel_GPUEndTime);
                    uint64_t gs_ns = sec_to_ns_checked(gs);
                    uint64_t ge_ns = sec_to_ns_checked(ge);
                    if (gs_ns > 0ULL && ge_ns > gs_ns) {
                        dx12_reflex_on_gpu_render_probe(ep, gs_ns, ge_ns);
                    }
                };
                id copied = [probeBlock copy];
                ((void (*)(id, SEL, id))objc_msgSend)(useOpts, g_sel_addFeedbackHandler, copied);
            }
        }
    }

    int prev_in = t_in_m4_commit;
    SwizzleActiveFrame prev_act = t_act_q4_commit_opts;
    t_in_m4_commit = 1;
    t_act_q4_commit_opts.self_ptr = self_ptr;
    t_act_q4_commit_opts.cls = matched_cls;
    t_act_q4_commit_opts.orig_imp = (IMP)orig;
    orig(self, _cmd, cmdBufs, count, useOpts);
    t_act_q4_commit_opts = prev_act;
    t_in_m4_commit = prev_in;
}

static void m4_swizzled_commit_count(id self, SEL _cmd, const void *cmdBufs, NSUInteger count)
{
    void *self_ptr = (__bridge void *)self;
    int is_super = (t_act_q4_commit.self_ptr == self_ptr && t_act_q4_commit.cls != Nil);
    Class self_cls = object_getClass(self);

    if (!is_super && !t_in_m4_commit && count > 0U &&
        g_cls_mtl4_commit_options != Nil &&
        resolve_q4_orig(self_cls, Q4_FIELD_COMMIT_OPTS, NULL, NULL) != NULL) {
        int is_present = mtl4_peek_wait_queue(self);
        uint64_t ep = atomic_load_explicit(&g_submit_seq, memory_order_acquire);
        uint64_t ps = atomic_load_explicit(&g_mtl4_probe_state, memory_order_acquire);
        int can_probe = ((ps >> 4) != ep || (ps & 0xFULL) < (uint64_t)M4_MAX_PROBES_PER_EPOCH);
        int want_render = (!is_present &&
                           atomic_load_explicit(&g_mtl4_present_seen, memory_order_acquire) != 0ULL &&
                           can_probe &&
                           !dx12_reflex_epoch_has_render_probe(ep));
        if (is_present || want_render) {
            m4_swizzled_commit_count_options(self, g_sel_commitCountOptions, cmdBufs, count, nil);
            return;
        }
    }

    Class start_cls = is_super ? class_getSuperclass(t_act_q4_commit.cls) : self_cls;
    IMP skip_imp = is_super ? t_act_q4_commit.orig_imp : NULL;
    Class matched_cls = Nil;
    mtl4_commit_imp_t orig = (mtl4_commit_imp_t)resolve_q4_orig(
        start_cls, Q4_FIELD_COMMIT, skip_imp, &matched_cls);
    if (orig) {
        int prev_in = t_in_m4_commit;
        SwizzleActiveFrame prev_act = t_act_q4_commit;
        t_in_m4_commit = 1;
        t_act_q4_commit.self_ptr = self_ptr;
        t_act_q4_commit.cls = matched_cls;
        t_act_q4_commit.orig_imp = (IMP)orig;
        orig(self, _cmd, cmdBufs, count);
        t_act_q4_commit = prev_act;
        t_in_m4_commit = prev_in;
    }
}

static void arm_mtl4_queue_class(Class cls)
{
    if (!cls || atomic_load_explicit(&g_m4_tap_disabled, memory_order_acquire)) return;
    if (g_cls_mtl4_commit_options == Nil) return;
    if (class_is_seen(g_q4_seen_cls, &g_q4_seen_cnt, cls)) return;

    os_unfair_lock_lock(&g_m4_lock);
    if (class_is_seen(g_q4_seen_cls, &g_q4_seen_cnt, cls)) {
        os_unfair_lock_unlock(&g_m4_lock);
        return;
    }

    IMP pre_wait = NULL, pre_comm = NULL, pre_c = NULL;
    MethodHookStatus st_wait = inspect_method_for_hook(
        cls, g_sel_waitForDrawable, (IMP)m4_swizzled_waitForDrawable, 3U, 'v', &pre_wait);
    MethodHookStatus st_comm = inspect_method_for_hook(
        cls, g_sel_commitCountOptions, (IMP)m4_swizzled_commit_count_options, 5U, 'v', &pre_comm);
    MethodHookStatus st_c = inspect_method_for_hook(
        cls, g_sel_commitCount, (IMP)m4_swizzled_commit_count, 4U, 'v', &pre_c);

    Class super_cls = class_getSuperclass(cls);
    int wait_ok = (st_wait == METHOD_HOOK_FRESH) ||
                  (st_wait == METHOD_HOOK_INHERITED &&
                   resolve_q4_orig(super_cls, Q4_FIELD_WAIT, NULL, NULL) != NULL);
    int comm_ok = (st_comm == METHOD_HOOK_FRESH) ||
                  (st_comm == METHOD_HOOK_INHERITED &&
                   resolve_q4_orig(super_cls, Q4_FIELD_COMMIT_OPTS, NULL, NULL) != NULL);
    if (!wait_ok || !comm_ok) {
        mark_class_seen_locked(g_q4_seen_cls, &g_q4_seen_cnt, cls);
        os_unfair_lock_unlock(&g_m4_lock);
        return;
    }

    int need_install = (st_wait == METHOD_HOOK_FRESH) ||
                       (st_comm == METHOD_HOOK_FRESH) ||
                       (st_c == METHOD_HOOK_FRESH);
    if (!need_install) {
        /* All methods are already inherited from an armed superclass: never publish a shadow slot. */
        mark_class_seen_locked(g_q4_seen_cls, &g_q4_seen_cnt, cls);
        os_unfair_lock_unlock(&g_m4_lock);
        return;
    }

    uint32_t n = atomic_load_explicit(&g_q4_hook_cnt, memory_order_relaxed);
    if (n >= MAX_SWIZZLED_CLASSES) {
        mark_class_seen_locked(g_q4_seen_cls, &g_q4_seen_cnt, cls);
        os_unfair_lock_unlock(&g_m4_lock);
        return;
    }

    Mtl4QueueHook *slot = &g_q4_hooks[n];
    atomic_store_explicit(&slot->cls, (uintptr_t)cls, memory_order_release);
    atomic_store_explicit(&slot->orig_wait_drawable,
                          (st_wait == METHOD_HOOK_FRESH) ? (uintptr_t)pre_wait : 0U,
                          memory_order_release);
    atomic_store_explicit(&slot->orig_commit_opts,
                          (st_comm == METHOD_HOOK_FRESH) ? (uintptr_t)pre_comm : 0U,
                          memory_order_release);
    atomic_store_explicit(&slot->orig_commit,
                          (st_c == METHOD_HOOK_FRESH) ? (uintptr_t)pre_c : 0U,
                          memory_order_release);
    atomic_store_explicit(&g_q4_hook_cnt, n + 1U, memory_order_release);

    if (st_wait == METHOD_HOOK_FRESH) {
        IMP act = install_method_override(cls, g_sel_waitForDrawable,
                                          (IMP)m4_swizzled_waitForDrawable);
        if (act && act != (IMP)m4_swizzled_waitForDrawable && act != pre_wait) {
            atomic_store_explicit(&slot->orig_wait_drawable, (uintptr_t)act, memory_order_release);
        }
    }
    if (st_comm == METHOD_HOOK_FRESH) {
        IMP act = install_method_override(cls, g_sel_commitCountOptions,
                                          (IMP)m4_swizzled_commit_count_options);
        if (act && act != (IMP)m4_swizzled_commit_count_options && act != pre_comm) {
            atomic_store_explicit(&slot->orig_commit_opts, (uintptr_t)act, memory_order_release);
        }
    }
    if (st_c == METHOD_HOOK_FRESH) {
        IMP act = install_method_override(cls, g_sel_commitCount,
                                          (IMP)m4_swizzled_commit_count);
        if (act && act != (IMP)m4_swizzled_commit_count && act != pre_c) {
            atomic_store_explicit(&slot->orig_commit, (uintptr_t)act, memory_order_release);
        }
    }

    mark_class_seen_locked(g_q4_seen_cls, &g_q4_seen_cnt, cls);
    if (g_m4_debug) {
        fprintf(stderr, SIL_M4_LOG_TAG " armed Metal 4 feedback tap on %s\n", class_getName(cls));
        fflush(stderr);
    }
    os_unfair_lock_unlock(&g_m4_lock);
}

/* --- Metal 3 MTLCommandBuffer fallback swizzled implementations --- */
static void mtl3_mark_present_cb(id cb)
{
    uintptr_t ptr = (uintptr_t)(__bridge void *)cb;
    uint64_t now = now_uptime_ns();
    atomic_store_explicit(&g_mtl3_present_seen, 1ULL, memory_order_release);

    os_unfair_lock_lock(&g_mtl3_tag_lock);
    int empty_idx = -1;
    int oldest_idx = 0;
    uint64_t oldest_ns = UINT64_MAX;
    for (int i = 0; i < MTL3_TAG_RING_SZ; i++) {
        if (g_mtl3_present_tags[i].cb_ptr == ptr) {
            g_mtl3_present_tags[i].tag_ns = now;
            os_unfair_lock_unlock(&g_mtl3_tag_lock);
            return;
        }
        if (g_mtl3_present_tags[i].cb_ptr == 0 && empty_idx < 0) {
            empty_idx = i;
        } else if (g_mtl3_present_tags[i].tag_ns < oldest_ns) {
            oldest_ns = g_mtl3_present_tags[i].tag_ns;
            oldest_idx = i;
        }
    }
    int dst = (empty_idx >= 0) ? empty_idx : oldest_idx;
    g_mtl3_present_tags[dst].cb_ptr = ptr;
    g_mtl3_present_tags[dst].tag_ns = now;
    os_unfair_lock_unlock(&g_mtl3_tag_lock);
}

static int mtl3_consume_present_cb(id cb)
{
    uintptr_t ptr = (uintptr_t)(__bridge void *)cb;
    int found = 0;
    os_unfair_lock_lock(&g_mtl3_tag_lock);
    for (int i = 0; i < MTL3_TAG_RING_SZ; i++) {
        if (g_mtl3_present_tags[i].cb_ptr == ptr) {
            g_mtl3_present_tags[i].cb_ptr = 0;
            g_mtl3_present_tags[i].tag_ns = 0ULL;
            found = 1;
            break;
        }
    }
    os_unfair_lock_unlock(&g_mtl3_tag_lock);
    return found;
}

static void m3_swizzled_presentDrawable(id self, SEL _cmd, id drawable)
{
    void *self_ptr = (__bridge void *)self;
    int is_super = (t_act_cb3_present.self_ptr == self_ptr && t_act_cb3_present.cls != Nil);
    Class start_cls = is_super ? class_getSuperclass(t_act_cb3_present.cls) : object_getClass(self);
    IMP skip_imp = is_super ? t_act_cb3_present.orig_imp : NULL;
    Class matched_cls = Nil;
    mtl3_present_imp_t orig = (mtl3_present_imp_t)resolve_cb3_orig(
        start_cls, CB3_FIELD_PRESENT, skip_imp, &matched_cls);

    if (!is_super && drawable != nil) mtl3_mark_present_cb(self);
    if (orig) {
        SwizzleActiveFrame prev = t_act_cb3_present;
        t_act_cb3_present.self_ptr = self_ptr;
        t_act_cb3_present.cls = matched_cls;
        t_act_cb3_present.orig_imp = (IMP)orig;
        orig(self, _cmd, drawable);
        t_act_cb3_present = prev;
    }
}

static void m3_swizzled_presentDrawable_atTime(id self, SEL _cmd, id drawable, CFTimeInterval t)
{
    void *self_ptr = (__bridge void *)self;
    int is_super = (t_act_cb3_present_at.self_ptr == self_ptr && t_act_cb3_present_at.cls != Nil);
    Class start_cls = is_super ? class_getSuperclass(t_act_cb3_present_at.cls) : object_getClass(self);
    IMP skip_imp = is_super ? t_act_cb3_present_at.orig_imp : NULL;
    Class matched_cls = Nil;
    mtl3_present_at_imp_t orig = (mtl3_present_at_imp_t)resolve_cb3_orig(
        start_cls, CB3_FIELD_PRESENT_AT, skip_imp, &matched_cls);

    if (!is_super && drawable != nil) mtl3_mark_present_cb(self);
    if (orig) {
        SwizzleActiveFrame prev = t_act_cb3_present_at;
        t_act_cb3_present_at.self_ptr = self_ptr;
        t_act_cb3_present_at.cls = matched_cls;
        t_act_cb3_present_at.orig_imp = (IMP)orig;
        orig(self, _cmd, drawable, t);
        t_act_cb3_present_at = prev;
    }
}

static void m3_swizzled_presentDrawable_afterDuration(id self, SEL _cmd, id drawable, CFTimeInterval d)
{
    void *self_ptr = (__bridge void *)self;
    int is_super = (t_act_cb3_present_after.self_ptr == self_ptr && t_act_cb3_present_after.cls != Nil);
    Class start_cls = is_super ? class_getSuperclass(t_act_cb3_present_after.cls) : object_getClass(self);
    IMP skip_imp = is_super ? t_act_cb3_present_after.orig_imp : NULL;
    Class matched_cls = Nil;
    mtl3_present_after_imp_t orig = (mtl3_present_after_imp_t)resolve_cb3_orig(
        start_cls, CB3_FIELD_PRESENT_AFTER, skip_imp, &matched_cls);

    if (!is_super && drawable != nil) mtl3_mark_present_cb(self);
    if (orig) {
        SwizzleActiveFrame prev = t_act_cb3_present_after;
        t_act_cb3_present_after.self_ptr = self_ptr;
        t_act_cb3_present_after.cls = matched_cls;
        t_act_cb3_present_after.orig_imp = (IMP)orig;
        orig(self, _cmd, drawable, d);
        t_act_cb3_present_after = prev;
    }
}

static void m3_swizzled_commit(id self, SEL _cmd)
{
    void *self_ptr = (__bridge void *)self;
    int is_super = (t_act_cb3_commit.self_ptr == self_ptr && t_act_cb3_commit.cls != Nil);
    Class start_cls = is_super ? class_getSuperclass(t_act_cb3_commit.cls) : object_getClass(self);
    IMP skip_imp = is_super ? t_act_cb3_commit.orig_imp : NULL;
    Class matched_cls = Nil;
    mtl3_commit_imp_t orig = (mtl3_commit_imp_t)resolve_cb3_orig(
        start_cls, CB3_FIELD_COMMIT, skip_imp, &matched_cls);
    if (!orig) return;

    if (!is_super) {
        if (mtl3_consume_present_cb(self)) {
            uint64_t now = now_uptime_ns();
            uint64_t seq = atomic_fetch_add_explicit(&g_submit_seq, 1ULL, memory_order_acq_rel);
            uint64_t gen = dx12_reflex_on_gpu_present_submitted(seq, now);
            [(id<MTLCommandBuffer>)self addCompletedHandler:^(id<MTLCommandBuffer> b) {
                uint64_t gs_ns = sec_to_ns_checked(b.GPUStartTime);
                uint64_t ge_ns = sec_to_ns_checked(b.GPUEndTime);
                dx12_reflex_on_gpu_present_completed_gen(seq, gen, 0ULL, gs_ns, ge_ns,
                                                         b.error != nil ? 1 : 0);
            }];
        } else if (atomic_load_explicit(&g_mtl3_present_seen, memory_order_acquire) != 0ULL) {
            uint64_t ep = atomic_load_explicit(&g_submit_seq, memory_order_acquire);
            if (claim_epoch_render_probe(&g_mtl3_probe_state, ep)) {
                [(id<MTLCommandBuffer>)self addCompletedHandler:^(id<MTLCommandBuffer> b) {
                    if (b.error != nil) return;
                    uint64_t gs_ns = sec_to_ns_checked(b.GPUStartTime);
                    uint64_t ge_ns = sec_to_ns_checked(b.GPUEndTime);
                    if (gs_ns > 0ULL && ge_ns > gs_ns) {
                        dx12_reflex_on_gpu_render_probe(ep, gs_ns, ge_ns);
                    }
                }];
            }
        }
    }

    SwizzleActiveFrame prev = t_act_cb3_commit;
    t_act_cb3_commit.self_ptr = self_ptr;
    t_act_cb3_commit.cls = matched_cls;
    t_act_cb3_commit.orig_imp = (IMP)orig;
    orig(self, _cmd);
    t_act_cb3_commit = prev;
}

static void arm_mtl3_cmdbuf_class(Class cls)
{
    if (!cls || atomic_load_explicit(&g_m4_tap_disabled, memory_order_acquire)) return;
    if (class_is_seen(g_cb3_seen_cls, &g_cb3_seen_cnt, cls)) return;

    os_unfair_lock_lock(&g_m4_lock);
    if (class_is_seen(g_cb3_seen_cls, &g_cb3_seen_cnt, cls)) {
        os_unfair_lock_unlock(&g_m4_lock);
        return;
    }

    IMP pre_pres = NULL, pre_comm = NULL, pre_at = NULL, pre_after = NULL;
    MethodHookStatus st_pres = inspect_method_for_hook(
        cls, @selector(presentDrawable:), (IMP)m3_swizzled_presentDrawable, 3U, 'v', &pre_pres);
    MethodHookStatus st_comm = inspect_method_for_hook(
        cls, @selector(commit), (IMP)m3_swizzled_commit, 2U, 'v', &pre_comm);
    MethodHookStatus st_at = inspect_method_for_hook(
        cls, @selector(presentDrawable:atTime:), (IMP)m3_swizzled_presentDrawable_atTime, 4U, 'v', &pre_at);
    MethodHookStatus st_after = inspect_method_for_hook(
        cls, @selector(presentDrawable:afterMinimumDuration:),
        (IMP)m3_swizzled_presentDrawable_afterDuration, 4U, 'v', &pre_after);

    Class super_cls = class_getSuperclass(cls);
    int pres_ok = (st_pres == METHOD_HOOK_FRESH) ||
                  (st_pres == METHOD_HOOK_INHERITED &&
                   resolve_cb3_orig(super_cls, CB3_FIELD_PRESENT, NULL, NULL) != NULL);
    int comm_ok = (st_comm == METHOD_HOOK_FRESH) ||
                  (st_comm == METHOD_HOOK_INHERITED &&
                   resolve_cb3_orig(super_cls, CB3_FIELD_COMMIT, NULL, NULL) != NULL);
    if (!pres_ok || !comm_ok) {
        mark_class_seen_locked(g_cb3_seen_cls, &g_cb3_seen_cnt, cls);
        os_unfair_lock_unlock(&g_m4_lock);
        return;
    }

    int need_install = (st_pres == METHOD_HOOK_FRESH) ||
                       (st_comm == METHOD_HOOK_FRESH) ||
                       (st_at == METHOD_HOOK_FRESH) ||
                       (st_after == METHOD_HOOK_FRESH);
    if (!need_install) {
        mark_class_seen_locked(g_cb3_seen_cls, &g_cb3_seen_cnt, cls);
        os_unfair_lock_unlock(&g_m4_lock);
        return;
    }

    uint32_t n = atomic_load_explicit(&g_cb3_hook_cnt, memory_order_relaxed);
    if (n >= MAX_SWIZZLED_CLASSES) {
        mark_class_seen_locked(g_cb3_seen_cls, &g_cb3_seen_cnt, cls);
        os_unfair_lock_unlock(&g_m4_lock);
        return;
    }

    Mtl3CmdBufHook *slot = &g_cb3_hooks[n];
    atomic_store_explicit(&slot->cls, (uintptr_t)cls, memory_order_release);
    atomic_store_explicit(&slot->orig_present,
                          (st_pres == METHOD_HOOK_FRESH) ? (uintptr_t)pre_pres : 0U,
                          memory_order_release);
    atomic_store_explicit(&slot->orig_present_at,
                          (st_at == METHOD_HOOK_FRESH) ? (uintptr_t)pre_at : 0U,
                          memory_order_release);
    atomic_store_explicit(&slot->orig_present_after,
                          (st_after == METHOD_HOOK_FRESH) ? (uintptr_t)pre_after : 0U,
                          memory_order_release);
    atomic_store_explicit(&slot->orig_commit,
                          (st_comm == METHOD_HOOK_FRESH) ? (uintptr_t)pre_comm : 0U,
                          memory_order_release);
    atomic_store_explicit(&g_cb3_hook_cnt, n + 1U, memory_order_release);

    if (st_pres == METHOD_HOOK_FRESH) {
        IMP act = install_method_override(cls, @selector(presentDrawable:),
                                          (IMP)m3_swizzled_presentDrawable);
        if (act && act != (IMP)m3_swizzled_presentDrawable && act != pre_pres) {
            atomic_store_explicit(&slot->orig_present, (uintptr_t)act, memory_order_release);
        }
    }
    if (st_at == METHOD_HOOK_FRESH) {
        IMP act = install_method_override(cls, @selector(presentDrawable:atTime:),
                                          (IMP)m3_swizzled_presentDrawable_atTime);
        if (act && act != (IMP)m3_swizzled_presentDrawable_atTime && act != pre_at) {
            atomic_store_explicit(&slot->orig_present_at, (uintptr_t)act, memory_order_release);
        }
    }
    if (st_after == METHOD_HOOK_FRESH) {
        IMP act = install_method_override(cls, @selector(presentDrawable:afterMinimumDuration:),
                                          (IMP)m3_swizzled_presentDrawable_afterDuration);
        if (act && act != (IMP)m3_swizzled_presentDrawable_afterDuration && act != pre_after) {
            atomic_store_explicit(&slot->orig_present_after, (uintptr_t)act, memory_order_release);
        }
    }
    if (st_comm == METHOD_HOOK_FRESH) {
        IMP act = install_method_override(cls, @selector(commit),
                                          (IMP)m3_swizzled_commit);
        if (act && act != (IMP)m3_swizzled_commit && act != pre_comm) {
            atomic_store_explicit(&slot->orig_commit, (uintptr_t)act, memory_order_release);
        }
    }

    mark_class_seen_locked(g_cb3_seen_cls, &g_cb3_seen_cnt, cls);
    if (g_m4_debug) {
        fprintf(stderr, SIL_M4_LOG_TAG " armed Metal 3 fallback feedback tap on %s\n", class_getName(cls));
        fflush(stderr);
    }
    os_unfair_lock_unlock(&g_m4_lock);
}

/* --- MTLDevice queue-factory swizzles (void * pass-through preserves +1 ARC ownership) --- */
static void *m4_swizzled_newMTL4CommandQueue(id self, SEL _cmd)
{
    void *self_ptr = (__bridge void *)self;
    int is_super = (t_act_dev_q4.self_ptr == self_ptr && t_act_dev_q4.cls != Nil);
    Class start_cls = is_super ? class_getSuperclass(t_act_dev_q4.cls) : object_getClass(self);
    IMP skip_imp = is_super ? t_act_dev_q4.orig_imp : NULL;
    Class matched_cls = Nil;
    dev_new_q_imp_t orig = (dev_new_q_imp_t)resolve_dev_orig(
        start_cls, DEV_FIELD_NEW_Q4, skip_imp, &matched_cls);
    if (!orig) return NULL;

    SwizzleActiveFrame prev = t_act_dev_q4;
    t_act_dev_q4.self_ptr = self_ptr;
    t_act_dev_q4.cls = matched_cls;
    t_act_dev_q4.orig_imp = (IMP)orig;
    void *raw = orig(self, _cmd);
    t_act_dev_q4 = prev;

    if (!is_super && raw) {
        Class qcls = object_getClass((__bridge id)raw);
        if (qcls && !class_is_seen(g_q4_seen_cls, &g_q4_seen_cnt, qcls)) {
            arm_mtl4_queue_class(qcls);
        }
    }
    return raw;
}

static void *m4_swizzled_newMTL4CommandQueueWithDesc(id self, SEL _cmd, id desc,
                                                     NSError *__autoreleasing *err)
{
    void *self_ptr = (__bridge void *)self;
    int is_super = (t_act_dev_q4_desc.self_ptr == self_ptr && t_act_dev_q4_desc.cls != Nil);
    Class start_cls = is_super ? class_getSuperclass(t_act_dev_q4_desc.cls) : object_getClass(self);
    IMP skip_imp = is_super ? t_act_dev_q4_desc.orig_imp : NULL;
    Class matched_cls = Nil;
    dev_new_q4_desc_imp_t orig = (dev_new_q4_desc_imp_t)resolve_dev_orig(
        start_cls, DEV_FIELD_NEW_Q4_DESC, skip_imp, &matched_cls);
    if (!orig) return NULL;

    SwizzleActiveFrame prev = t_act_dev_q4_desc;
    t_act_dev_q4_desc.self_ptr = self_ptr;
    t_act_dev_q4_desc.cls = matched_cls;
    t_act_dev_q4_desc.orig_imp = (IMP)orig;
    void *raw = orig(self, _cmd, desc, err);
    t_act_dev_q4_desc = prev;

    if (!is_super && raw) {
        Class qcls = object_getClass((__bridge id)raw);
        if (qcls && !class_is_seen(g_q4_seen_cls, &g_q4_seen_cnt, qcls)) {
            arm_mtl4_queue_class(qcls);
        }
    }
    return raw;
}

static void *m3_swizzled_newCommandQueue(id self, SEL _cmd)
{
    void *self_ptr = (__bridge void *)self;
    int is_super = (t_act_dev_q3.self_ptr == self_ptr && t_act_dev_q3.cls != Nil);
    Class start_cls = is_super ? class_getSuperclass(t_act_dev_q3.cls) : object_getClass(self);
    IMP skip_imp = is_super ? t_act_dev_q3.orig_imp : NULL;
    Class matched_cls = Nil;
    dev_new_q_imp_t orig = (dev_new_q_imp_t)resolve_dev_orig(
        start_cls, DEV_FIELD_NEW_Q3, skip_imp, &matched_cls);
    if (!orig) return NULL;

    SwizzleActiveFrame prev = t_act_dev_q3;
    t_act_dev_q3.self_ptr = self_ptr;
    t_act_dev_q3.cls = matched_cls;
    t_act_dev_q3.orig_imp = (IMP)orig;
    void *raw = orig(self, _cmd);
    t_act_dev_q3 = prev;

    if (!is_super && raw && atomic_load_explicit(&g_cb3_hook_cnt, memory_order_acquire) == 0U) {
        @autoreleasepool {
            id<MTLCommandQueue> q = (__bridge id<MTLCommandQueue>)raw;
            if ([q respondsToSelector:@selector(commandBuffer)]) {
                id<MTLCommandBuffer> probe = [q commandBuffer];
                if (probe) arm_mtl3_cmdbuf_class(object_getClass(probe));
            }
        }
    }
    return raw;
}

static void *m3_swizzled_newCommandQueueWithMax(id self, SEL _cmd, NSUInteger maxCount)
{
    void *self_ptr = (__bridge void *)self;
    int is_super = (t_act_dev_q3_max.self_ptr == self_ptr && t_act_dev_q3_max.cls != Nil);
    Class start_cls = is_super ? class_getSuperclass(t_act_dev_q3_max.cls) : object_getClass(self);
    IMP skip_imp = is_super ? t_act_dev_q3_max.orig_imp : NULL;
    Class matched_cls = Nil;
    dev_new_q3_max_imp_t orig = (dev_new_q3_max_imp_t)resolve_dev_orig(
        start_cls, DEV_FIELD_NEW_Q3_MAX, skip_imp, &matched_cls);
    if (!orig) return NULL;

    SwizzleActiveFrame prev = t_act_dev_q3_max;
    t_act_dev_q3_max.self_ptr = self_ptr;
    t_act_dev_q3_max.cls = matched_cls;
    t_act_dev_q3_max.orig_imp = (IMP)orig;
    void *raw = orig(self, _cmd, maxCount);
    t_act_dev_q3_max = prev;

    if (!is_super && raw && atomic_load_explicit(&g_cb3_hook_cnt, memory_order_acquire) == 0U) {
        @autoreleasepool {
            id<MTLCommandQueue> q = (__bridge id<MTLCommandQueue>)raw;
            if ([q respondsToSelector:@selector(commandBuffer)]) {
                id<MTLCommandBuffer> probe = [q commandBuffer];
                if (probe) arm_mtl3_cmdbuf_class(object_getClass(probe));
            }
        }
    }
    return raw;
}

static void arm_device_and_probe_queues(id<MTLDevice> dev)
{
    if (!dev || atomic_load_explicit(&g_m4_tap_disabled, memory_order_acquire)) return;
    Class devCls = object_getClass(dev);
    if (!devCls) return;
    if (class_is_seen(g_dev_seen_cls, &g_dev_seen_cnt, devCls)) return;

    int already_seen = 0;
    os_unfair_lock_lock(&g_m4_lock);
    if (class_is_seen(g_dev_seen_cls, &g_dev_seen_cnt, devCls)) {
        already_seen = 1;
    } else {
        IMP pre_q4 = NULL, pre_q4_desc = NULL, pre_q3 = NULL, pre_q3_max = NULL;
        MethodHookStatus st_q4 = (g_cls_mtl4_commit_options != Nil)
            ? inspect_method_for_hook(devCls, g_sel_newMTL4CommandQueue,
                                      (IMP)m4_swizzled_newMTL4CommandQueue, 2U, '@', &pre_q4)
            : METHOD_HOOK_UNAVAILABLE;
        MethodHookStatus st_q4_desc = (g_cls_mtl4_commit_options != Nil)
            ? inspect_method_for_hook(devCls, g_sel_newMTL4CommandQueueDesc,
                                      (IMP)m4_swizzled_newMTL4CommandQueueWithDesc, 4U, '@', &pre_q4_desc)
            : METHOD_HOOK_UNAVAILABLE;
        MethodHookStatus st_q3 = inspect_method_for_hook(
            devCls, @selector(newCommandQueue), (IMP)m3_swizzled_newCommandQueue, 2U, '@', &pre_q3);
        MethodHookStatus st_q3_max = inspect_method_for_hook(
            devCls, @selector(newCommandQueueWithMaxCommandBufferCount:),
            (IMP)m3_swizzled_newCommandQueueWithMax, 3U, '@', &pre_q3_max);

        int need_install = (st_q4 == METHOD_HOOK_FRESH) ||
                           (st_q4_desc == METHOD_HOOK_FRESH) ||
                           (st_q3 == METHOD_HOOK_FRESH) ||
                           (st_q3_max == METHOD_HOOK_FRESH);

        uint32_t n = atomic_load_explicit(&g_dev_hook_cnt, memory_order_relaxed);
        /* Only publish a hook slot when at least one factory on devCls is freshly hooked;
         * inherited factories resolve per selector up the superclass chain without NULL shadows. */
        if (need_install && n < MAX_SWIZZLED_CLASSES) {
            MtlDeviceHook *slot = &g_dev_hooks[n];
            atomic_store_explicit(&slot->cls, (uintptr_t)devCls, memory_order_release);
            atomic_store_explicit(&slot->orig_new_q4,
                                  (st_q4 == METHOD_HOOK_FRESH) ? (uintptr_t)pre_q4 : 0U,
                                  memory_order_release);
            atomic_store_explicit(&slot->orig_new_q4_desc,
                                  (st_q4_desc == METHOD_HOOK_FRESH) ? (uintptr_t)pre_q4_desc : 0U,
                                  memory_order_release);
            atomic_store_explicit(&slot->orig_new_q3,
                                  (st_q3 == METHOD_HOOK_FRESH) ? (uintptr_t)pre_q3 : 0U,
                                  memory_order_release);
            atomic_store_explicit(&slot->orig_new_q3_max,
                                  (st_q3_max == METHOD_HOOK_FRESH) ? (uintptr_t)pre_q3_max : 0U,
                                  memory_order_release);
            atomic_store_explicit(&g_dev_hook_cnt, n + 1U, memory_order_release);

            if (st_q4 == METHOD_HOOK_FRESH) {
                IMP act = install_method_override(devCls, g_sel_newMTL4CommandQueue,
                                                  (IMP)m4_swizzled_newMTL4CommandQueue);
                if (act && act != (IMP)m4_swizzled_newMTL4CommandQueue && act != pre_q4) {
                    atomic_store_explicit(&slot->orig_new_q4, (uintptr_t)act, memory_order_release);
                }
            }
            if (st_q4_desc == METHOD_HOOK_FRESH) {
                IMP act = install_method_override(devCls, g_sel_newMTL4CommandQueueDesc,
                                                  (IMP)m4_swizzled_newMTL4CommandQueueWithDesc);
                if (act && act != (IMP)m4_swizzled_newMTL4CommandQueueWithDesc && act != pre_q4_desc) {
                    atomic_store_explicit(&slot->orig_new_q4_desc, (uintptr_t)act, memory_order_release);
                }
            }
            if (st_q3 == METHOD_HOOK_FRESH) {
                IMP act = install_method_override(devCls, @selector(newCommandQueue),
                                                  (IMP)m3_swizzled_newCommandQueue);
                if (act && act != (IMP)m3_swizzled_newCommandQueue && act != pre_q3) {
                    atomic_store_explicit(&slot->orig_new_q3, (uintptr_t)act, memory_order_release);
                }
            }
            if (st_q3_max == METHOD_HOOK_FRESH) {
                IMP act = install_method_override(devCls, @selector(newCommandQueueWithMaxCommandBufferCount:),
                                                  (IMP)m3_swizzled_newCommandQueueWithMax);
                if (act && act != (IMP)m3_swizzled_newCommandQueueWithMax && act != pre_q3_max) {
                    atomic_store_explicit(&slot->orig_new_q3_max, (uintptr_t)act, memory_order_release);
                }
            }
        }
        mark_class_seen_locked(g_dev_seen_cls, &g_dev_seen_cnt, devCls);
    }
    os_unfair_lock_unlock(&g_m4_lock);

    if (already_seen) return;

    @autoreleasepool {
        @try {
            if (g_cls_mtl4_commit_options != Nil && [dev respondsToSelector:g_sel_newMTL4CommandQueue]) {
                void *q4_raw = ((void *(*)(id, SEL))objc_msgSend)(dev, g_sel_newMTL4CommandQueue);
                if (q4_raw) {
                    id q4 = (__bridge_transfer id)q4_raw;
                    arm_mtl4_queue_class(object_getClass(q4));
                }
            }
            if ([dev respondsToSelector:@selector(newCommandQueue)]) {
                id<MTLCommandQueue> q3 = [dev newCommandQueue];
                if (q3 && [q3 respondsToSelector:@selector(commandBuffer)]) {
                    id<MTLCommandBuffer> cb = [q3 commandBuffer];
                    if (cb) {
                        arm_mtl3_cmdbuf_class(object_getClass(cb));
                    }
                }
            }
        } @catch (__unused NSException *ex) {
        }
    }
}

/* --- CAMetalLayer -nextDrawable lazy discovery hook (void * pass-through) --- */
static void *m4_swizzled_cametal_nextDrawable(id self, SEL _cmd)
{
    if (__builtin_expect(!atomic_load_explicit(&g_m4_cametal_probed, memory_order_acquire), 0)) {
        SEL selDevice = sel_registerName("device");
        if ([self respondsToSelector:selDevice]) {
            id<MTLDevice> dev = ((id<MTLDevice> (*)(id, SEL))objc_msgSend)(self, selDevice);
            if (dev) {
                arm_device_and_probe_queues(dev);
                atomic_store_explicit(&g_m4_cametal_probed, 1, memory_order_release);
                refresh_display_hz();
            }
        }
    }
    layer_next_drawable_imp_t orig = (layer_next_drawable_imp_t)atomic_load_explicit(
        &g_orig_cametal_nextDrawable, memory_order_acquire);
    if (orig) {
        return orig(self, _cmd);
    }
    return NULL;
}

static void try_hook_cametal_layer(void)
{
    if (atomic_load_explicit(&g_m4_cametal_hooked, memory_order_acquire)) return;
    Class caCls = NSClassFromString(@"CAMetalLayer");
    if (!caCls) return;
    os_unfair_lock_lock(&g_m4_lock);
    if (!atomic_load_explicit(&g_m4_cametal_hooked, memory_order_relaxed)) {
        SEL sel = sel_registerName("nextDrawable");
        IMP pre = NULL;
        MethodHookStatus st = inspect_method_for_hook(
            caCls, sel, (IMP)m4_swizzled_cametal_nextDrawable, 2U, '@', &pre);
        if (st == METHOD_HOOK_FRESH && pre != NULL) {
            atomic_store_explicit(&g_orig_cametal_nextDrawable, (uintptr_t)pre, memory_order_release);
            IMP act = install_method_override(caCls, sel, (IMP)m4_swizzled_cametal_nextDrawable);
            if (act && act != (IMP)m4_swizzled_cametal_nextDrawable && act != pre) {
                atomic_store_explicit(&g_orig_cametal_nextDrawable, (uintptr_t)act, memory_order_release);
            }
            atomic_store_explicit(&g_m4_cametal_hooked, 1, memory_order_release);
        }
    }
    os_unfair_lock_unlock(&g_m4_lock);
}

/* --- Entry points called by dx12-reflex-sleep.c --- */
__attribute__((visibility("hidden")))
void dx12_reflex_metal_init(int debug_enabled)
{
    if (atomic_exchange_explicit(&g_m4_init_started, 1, memory_order_acq_rel) != 0) return;
    g_m4_debug = debug_enabled;

    const char *tap = getenv("SIL_REFLEX_METAL_TAP");
    if (tap && tap[0] == '0' && tap[1] == '\0') {
        atomic_store_explicit(&g_m4_tap_disabled, 1, memory_order_release);
    }

    g_cls_mtl4_commit_options     = NSClassFromString(@"MTL4CommitOptions");
    g_sel_waitForDrawable         = sel_registerName("waitForDrawable:");
    g_sel_commitCountOptions      = sel_registerName("commit:count:options:");
    g_sel_commitCount             = sel_registerName("commit:count:");
    g_sel_addFeedbackHandler      = sel_registerName("addFeedbackHandler:");
    g_sel_GPUStartTime            = sel_registerName("GPUStartTime");
    g_sel_GPUEndTime              = sel_registerName("GPUEndTime");
    g_sel_error                   = sel_registerName("error");
    g_sel_newMTL4CommandQueue     = sel_registerName("newMTL4CommandQueue");
    g_sel_newMTL4CommandQueueDesc = sel_registerName("newMTL4CommandQueueWithDescriptor:error:");

    @autoreleasepool {
        NSProcessInfo *pi = [NSProcessInfo processInfo];
        dx12_reflex_on_thermal_state_changed(map_thermal_state(pi.thermalState));

        const char *env_hz = getenv("SIL_DISPLAY_HZ");
        if (env_hz && env_hz[0]) {
            long v = strtol(env_hz, NULL, 10);
            if (v >= 24 && v <= 480) {
                dx12_reflex_on_display_hz_updated((uint32_t)v);
            }
        }

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserverForName:@"NSApplicationDidBecomeActiveNotification"
                        object:nil queue:nil
                    usingBlock:^(__unused NSNotification *note) {
            dx12_reflex_on_app_active_changed(1);
            refresh_display_hz();
        }];
        [nc addObserverForName:@"NSApplicationWillResignActiveNotification"
                        object:nil queue:nil
                    usingBlock:^(__unused NSNotification *note) {
            dx12_reflex_on_app_active_changed(0);
        }];
        [nc addObserverForName:@"NSApplicationDidResignActiveNotification"
                        object:nil queue:nil
                    usingBlock:^(__unused NSNotification *note) {
            dx12_reflex_on_app_active_changed(0);
        }];
        [nc addObserverForName:@"NSApplicationWillTerminateNotification"
                        object:nil queue:nil
                    usingBlock:^(__unused NSNotification *note) {
            dx12_reflex_on_app_active_changed(0);
        }];
        [nc addObserverForName:@"NSApplicationDidChangeScreenParametersNotification"
                        object:nil queue:nil
                    usingBlock:^(__unused NSNotification *note) {
            refresh_display_hz();
        }];
        [nc addObserverForName:NSProcessInfoThermalStateDidChangeNotification
                        object:nil queue:nil
                    usingBlock:^(__unused NSNotification *note) {
            dx12_reflex_on_thermal_state_changed(
                map_thermal_state([NSProcessInfo processInfo].thermalState));
        }];
    }

    if (!atomic_load_explicit(&g_m4_tap_disabled, memory_order_acquire)) {
        try_hook_cametal_layer();
    }
    atomic_store_explicit(&g_m4_initialized, 1, memory_order_release);
}

__attribute__((visibility("hidden")))
void dx12_reflex_metal_ensure_armed(void)
{
    if (!atomic_load_explicit(&g_m4_initialized, memory_order_acquire)) return;
    if (atomic_load_explicit(&g_m4_default_dev_probed, memory_order_acquire)) return;

    refresh_display_hz();
    if (atomic_load_explicit(&g_m4_tap_disabled, memory_order_acquire)) {
        atomic_store_explicit(&g_m4_default_dev_probed, 1, memory_order_release);
        return;
    }

    try_hook_cametal_layer();

    if (atomic_exchange_explicit(&g_m4_default_dev_probed, 1, memory_order_acq_rel) == 0) {
        @autoreleasepool {
            @try {
                if (&MTLCreateSystemDefaultDevice != NULL) {
                    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
                    if (dev) {
                        arm_device_and_probe_queues(dev);
                    }
                }
            } @catch (__unused NSException *ex) {
            }
        }
    }
}

__attribute__((visibility("hidden")))
uint32_t dx12_reflex_metal_query_display_hz(void)
{
    return query_display_hz_dynamic();
}
