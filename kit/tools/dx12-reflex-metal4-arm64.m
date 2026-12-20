/*
 * Siliconium: Clean-room MIT Metal 4 / Metal 3 public GPU completion telemetry
 * tap + AppKit focus / thermal / display refresh bridge for
 * libdx12-reflex-sleep-arm64.dylib.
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
 *   - Inheritance-safe ObjC swizzling that chains cleanly with
 *     libdx12-direct-scanout-arm64.dylib regardless of dylib load order.
 *   - All +1 Cocoa `new*` factory swizzles use opaque `void *` pass-through so
 *     ARC never alters retain counts on D3DMetal-owned queues or drawables.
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
extern void dx12_reflex_on_gpu_present_submitted(uint64_t submit_seq, uint64_t submit_ns);
__attribute__((visibility("hidden")))
extern void dx12_reflex_on_gpu_present_completed(uint64_t submit_seq,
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

#define MAX_SWIZZLED_CLASSES     8
#define MTL3_TAG_RING_SZ         64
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

typedef struct {
    Class                  cls;
    mtl4_wait_imp_t        orig_wait_drawable;
    mtl4_commit_opts_imp_t orig_commit_opts;
    mtl4_commit_imp_t      orig_commit;
} Mtl4QueueHook;

typedef struct {
    Class                    cls;
    mtl3_present_imp_t       orig_present;
    mtl3_present_at_imp_t    orig_present_at;
    mtl3_present_after_imp_t orig_present_after;
    mtl3_commit_imp_t        orig_commit;
} Mtl3CmdBufHook;

typedef struct {
    Class                 cls;
    dev_new_q_imp_t       orig_new_q4;
    dev_new_q4_desc_imp_t orig_new_q4_desc;
    dev_new_q_imp_t       orig_new_q3;
    dev_new_q3_max_imp_t  orig_new_q3_max;
} MtlDeviceHook;

typedef struct {
    uintptr_t cb_ptr;
    uint64_t  tag_ns;
} Mtl3PresentTag;

static os_unfair_lock            g_m4_lock = OS_UNFAIR_LOCK_INIT;
static int                       g_m4_debug = 0;
static atomic_int                g_m4_initialized = 0;
static atomic_int                g_m4_classes_probed = 0;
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

static layer_next_drawable_imp_t g_orig_cametal_nextDrawable = NULL;

/* Swizzled concrete class tables (published under g_m4_lock, lock-free reads). */
static Mtl4QueueHook   g_q4_hooks[MAX_SWIZZLED_CLASSES];
static atomic_uint     g_q4_hook_cnt = 0;
static Mtl3CmdBufHook  g_cb3_hooks[MAX_SWIZZLED_CLASSES];
static atomic_uint     g_cb3_hook_cnt = 0;
static MtlDeviceHook   g_dev_hooks[MAX_SWIZZLED_CLASSES];
static atomic_uint     g_dev_hook_cnt = 0;

/* Present-tracking state for Metal 4 and Metal 3. */
static atomic_uint_least64_t g_submit_seq = 1ULL;
static atomic_uint_least64_t g_mtl4_present_seen = 0ULL;
static atomic_uint_least64_t g_mtl4_probe_state = 0ULL; /* (epoch << 4) | count */
static atomic_uint_least64_t g_mtl3_present_seen = 0ULL;
static atomic_uint_least64_t g_mtl3_probe_state = 0ULL; /* (epoch << 4) | count */

static os_unfair_lock  g_mtl3_tag_lock = OS_UNFAIR_LOCK_INIT;
static Mtl3PresentTag  g_mtl3_present_tags[MTL3_TAG_RING_SZ];

static __thread void    *t_mtl4_wait_queue = NULL;
static __thread uint64_t t_mtl4_wait_ns = 0ULL;
static __thread int      t_in_m4_commit = 0;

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

static IMP peek_method_checked(Class cls, SEL sel, IMP replacement,
                               unsigned expected_args, char expected_ret)
{
    if (!cls || !sel || !replacement) return NULL;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NULL;
    if (expected_args > 0U && method_getNumberOfArguments(m) != expected_args) return NULL;
    const char *enc = method_getTypeEncoding(m);
    if (!enc) return NULL;
    if (expected_ret != '\0' && enc[0] != expected_ret) return NULL;
    IMP orig = method_getImplementation(m);
    if (!orig || orig == replacement) return NULL;
    return orig;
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

/* --- Lookup helpers for swizzled class tables --- */
static const Mtl4QueueHook *find_q4_hook(Class cls)
{
    uint32_t n = atomic_load_explicit(&g_q4_hook_cnt, memory_order_acquire);
    for (Class c = cls; c != Nil; c = class_getSuperclass(c)) {
        for (uint32_t i = 0; i < n && i < MAX_SWIZZLED_CLASSES; i++) {
            if (g_q4_hooks[i].cls == c) return &g_q4_hooks[i];
        }
    }
    return NULL;
}

static const Mtl3CmdBufHook *find_cb3_hook(Class cls)
{
    uint32_t n = atomic_load_explicit(&g_cb3_hook_cnt, memory_order_acquire);
    for (Class c = cls; c != Nil; c = class_getSuperclass(c)) {
        for (uint32_t i = 0; i < n && i < MAX_SWIZZLED_CLASSES; i++) {
            if (g_cb3_hooks[i].cls == c) return &g_cb3_hooks[i];
        }
    }
    return NULL;
}

static const MtlDeviceHook *find_dev_hook(Class cls)
{
    uint32_t n = atomic_load_explicit(&g_dev_hook_cnt, memory_order_acquire);
    for (Class c = cls; c != Nil; c = class_getSuperclass(c)) {
        for (uint32_t i = 0; i < n && i < MAX_SWIZZLED_CLASSES; i++) {
            if (g_dev_hooks[i].cls == c) return &g_dev_hooks[i];
        }
    }
    return NULL;
}

/* --- Metal 4 MTL4CommandQueue swizzled implementations --- */
static void m4_swizzled_waitForDrawable(id self, SEL _cmd, id drawable)
{
    const Mtl4QueueHook *hk = find_q4_hook(object_getClass(self));
    if (hk && hk->orig_wait_drawable) {
        hk->orig_wait_drawable(self, _cmd, drawable);
    }
    if (drawable != nil) {
        t_mtl4_wait_queue = (__bridge void *)self;
        t_mtl4_wait_ns = now_uptime_ns();
        atomic_store_explicit(&g_mtl4_present_seen, 1ULL, memory_order_release);
    }
}

static void m4_swizzled_commit_count_options(id self, SEL _cmd,
                                             const void *cmdBufs, NSUInteger count,
                                             id options)
{
    const Mtl4QueueHook *hk = find_q4_hook(object_getClass(self));
    if (!hk || !hk->orig_commit_opts) return;

    if (t_in_m4_commit) {
        hk->orig_commit_opts(self, _cmd, cmdBufs, count, options);
        return;
    }

    id useOpts = options;
    void *selfPtr = (__bridge void *)self;
    int is_present = 0;

    if (t_mtl4_wait_queue == selfPtr) {
        t_mtl4_wait_queue = NULL;
        uint64_t now = now_uptime_ns();
        if (now >= t_mtl4_wait_ns && (now - t_mtl4_wait_ns) < 500000000ULL) {
            is_present = 1;
        }
    }

    if (is_present && count > 0U) {
        if (useOpts == nil && g_cls_mtl4_commit_options != Nil) {
            useOpts = [[g_cls_mtl4_commit_options alloc] init];
        }
        if (useOpts != nil && [useOpts respondsToSelector:g_sel_addFeedbackHandler]) {
            uint64_t now = now_uptime_ns();
            uint64_t seq = atomic_fetch_add_explicit(&g_submit_seq, 1ULL, memory_order_acq_rel);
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
                dx12_reflex_on_gpu_present_completed(seq, gs_ns, ge_ns, err != nil ? 1 : 0);
            };
            id copied = [fbBlock copy];
            ((void (*)(id, SEL, id))objc_msgSend)(useOpts, g_sel_addFeedbackHandler, copied);
            dx12_reflex_on_gpu_present_submitted(seq, now);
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
    t_in_m4_commit = 1;
    hk->orig_commit_opts(self, _cmd, cmdBufs, count, useOpts);
    t_in_m4_commit = prev_in;
}

static void m4_swizzled_commit_count(id self, SEL _cmd, const void *cmdBufs, NSUInteger count)
{
    const Mtl4QueueHook *hk = find_q4_hook(object_getClass(self));
    if (!hk) return;

    if (!t_in_m4_commit && count > 0U &&
        g_cls_mtl4_commit_options != Nil && hk->orig_commit_opts != NULL) {
        void *selfPtr = (__bridge void *)self;
        int is_present = (t_mtl4_wait_queue == selfPtr);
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
    if (hk->orig_commit) {
        int prev_in = t_in_m4_commit;
        t_in_m4_commit = 1;
        hk->orig_commit(self, _cmd, cmdBufs, count);
        t_in_m4_commit = prev_in;
    }
}

static void arm_mtl4_queue_class(Class cls)
{
    if (!cls || atomic_load_explicit(&g_m4_tap_disabled, memory_order_acquire)) return;
    if (g_cls_mtl4_commit_options == Nil) return;

    os_unfair_lock_lock(&g_m4_lock);
    uint32_t n = atomic_load_explicit(&g_q4_hook_cnt, memory_order_relaxed);
    for (uint32_t i = 0; i < n && i < MAX_SWIZZLED_CLASSES; i++) {
        if (g_q4_hooks[i].cls == cls) {
            os_unfair_lock_unlock(&g_m4_lock);
            return;
        }
    }
    if (n >= MAX_SWIZZLED_CLASSES) {
        os_unfair_lock_unlock(&g_m4_lock);
        return;
    }

    IMP pre_wait = peek_method_checked(cls, g_sel_waitForDrawable,
                                       (IMP)m4_swizzled_waitForDrawable, 3U, 'v');
    IMP pre_comm = peek_method_checked(cls, g_sel_commitCountOptions,
                                       (IMP)m4_swizzled_commit_count_options, 5U, 'v');
    if (!pre_wait || !pre_comm) {
        os_unfair_lock_unlock(&g_m4_lock);
        return;
    }
    IMP pre_c = peek_method_checked(cls, g_sel_commitCount,
                                    (IMP)m4_swizzled_commit_count, 4U, 'v');

    Mtl4QueueHook *slot = &g_q4_hooks[n];
    slot->cls = cls;
    slot->orig_wait_drawable = (mtl4_wait_imp_t)pre_wait;
    slot->orig_commit_opts = (mtl4_commit_opts_imp_t)pre_comm;
    slot->orig_commit = (mtl4_commit_imp_t)pre_c;
    atomic_store_explicit(&g_q4_hook_cnt, n + 1U, memory_order_release);

    IMP act_wait = install_method_override(cls, g_sel_waitForDrawable,
                                           (IMP)m4_swizzled_waitForDrawable);
    if (act_wait) slot->orig_wait_drawable = (mtl4_wait_imp_t)act_wait;
    IMP act_comm = install_method_override(cls, g_sel_commitCountOptions,
                                           (IMP)m4_swizzled_commit_count_options);
    if (act_comm) slot->orig_commit_opts = (mtl4_commit_opts_imp_t)act_comm;
    if (pre_c) {
        IMP act_c = install_method_override(cls, g_sel_commitCount,
                                            (IMP)m4_swizzled_commit_count);
        if (act_c) slot->orig_commit = (mtl4_commit_imp_t)act_c;
    }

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
    const Mtl3CmdBufHook *hk = find_cb3_hook(object_getClass(self));
    if (drawable != nil) mtl3_mark_present_cb(self);
    if (hk && hk->orig_present) {
        hk->orig_present(self, _cmd, drawable);
    }
}

static void m3_swizzled_presentDrawable_atTime(id self, SEL _cmd, id drawable, CFTimeInterval t)
{
    const Mtl3CmdBufHook *hk = find_cb3_hook(object_getClass(self));
    if (drawable != nil) mtl3_mark_present_cb(self);
    if (hk && hk->orig_present_at) {
        hk->orig_present_at(self, _cmd, drawable, t);
    }
}

static void m3_swizzled_presentDrawable_afterDuration(id self, SEL _cmd, id drawable, CFTimeInterval d)
{
    const Mtl3CmdBufHook *hk = find_cb3_hook(object_getClass(self));
    if (drawable != nil) mtl3_mark_present_cb(self);
    if (hk && hk->orig_present_after) {
        hk->orig_present_after(self, _cmd, drawable, d);
    }
}

static void m3_swizzled_commit(id self, SEL _cmd)
{
    const Mtl3CmdBufHook *hk = find_cb3_hook(object_getClass(self));
    if (!hk || !hk->orig_commit) return;

    if (mtl3_consume_present_cb(self)) {
        uint64_t now = now_uptime_ns();
        uint64_t seq = atomic_fetch_add_explicit(&g_submit_seq, 1ULL, memory_order_acq_rel);
        dx12_reflex_on_gpu_present_submitted(seq, now);
        [(id<MTLCommandBuffer>)self addCompletedHandler:^(id<MTLCommandBuffer> b) {
            uint64_t gs_ns = sec_to_ns_checked(b.GPUStartTime);
            uint64_t ge_ns = sec_to_ns_checked(b.GPUEndTime);
            dx12_reflex_on_gpu_present_completed(seq, gs_ns, ge_ns, b.error != nil ? 1 : 0);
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

    hk->orig_commit(self, _cmd);
}

static void arm_mtl3_cmdbuf_class(Class cls)
{
    if (!cls || atomic_load_explicit(&g_m4_tap_disabled, memory_order_acquire)) return;

    os_unfair_lock_lock(&g_m4_lock);
    uint32_t n = atomic_load_explicit(&g_cb3_hook_cnt, memory_order_relaxed);
    for (uint32_t i = 0; i < n && i < MAX_SWIZZLED_CLASSES; i++) {
        if (g_cb3_hooks[i].cls == cls) {
            os_unfair_lock_unlock(&g_m4_lock);
            return;
        }
    }
    if (n >= MAX_SWIZZLED_CLASSES) {
        os_unfair_lock_unlock(&g_m4_lock);
        return;
    }

    IMP pre_pres = peek_method_checked(cls, @selector(presentDrawable:),
                                       (IMP)m3_swizzled_presentDrawable, 3U, 'v');
    IMP pre_comm = peek_method_checked(cls, @selector(commit),
                                       (IMP)m3_swizzled_commit, 2U, 'v');
    if (!pre_pres || !pre_comm) {
        os_unfair_lock_unlock(&g_m4_lock);
        return;
    }
    IMP pre_at = peek_method_checked(cls, @selector(presentDrawable:atTime:),
                                     (IMP)m3_swizzled_presentDrawable_atTime, 4U, 'v');
    IMP pre_after = peek_method_checked(cls, @selector(presentDrawable:afterMinimumDuration:),
                                        (IMP)m3_swizzled_presentDrawable_afterDuration, 4U, 'v');

    Mtl3CmdBufHook *slot = &g_cb3_hooks[n];
    slot->cls = cls;
    slot->orig_present = (mtl3_present_imp_t)pre_pres;
    slot->orig_present_at = (mtl3_present_at_imp_t)pre_at;
    slot->orig_present_after = (mtl3_present_after_imp_t)pre_after;
    slot->orig_commit = (mtl3_commit_imp_t)pre_comm;
    atomic_store_explicit(&g_cb3_hook_cnt, n + 1U, memory_order_release);

    IMP act_pres = install_method_override(cls, @selector(presentDrawable:),
                                           (IMP)m3_swizzled_presentDrawable);
    if (act_pres) slot->orig_present = (mtl3_present_imp_t)act_pres;
    if (pre_at) {
        IMP act_at = install_method_override(cls, @selector(presentDrawable:atTime:),
                                             (IMP)m3_swizzled_presentDrawable_atTime);
        if (act_at) slot->orig_present_at = (mtl3_present_at_imp_t)act_at;
    }
    if (pre_after) {
        IMP act_after = install_method_override(cls, @selector(presentDrawable:afterMinimumDuration:),
                                                (IMP)m3_swizzled_presentDrawable_afterDuration);
        if (act_after) slot->orig_present_after = (mtl3_present_after_imp_t)act_after;
    }
    IMP act_comm = install_method_override(cls, @selector(commit),
                                           (IMP)m3_swizzled_commit);
    if (act_comm) slot->orig_commit = (mtl3_commit_imp_t)act_comm;

    if (g_m4_debug) {
        fprintf(stderr, SIL_M4_LOG_TAG " armed Metal 3 fallback feedback tap on %s\n", class_getName(cls));
        fflush(stderr);
    }
    os_unfair_lock_unlock(&g_m4_lock);
}

/* --- MTLDevice queue-factory swizzles (void * pass-through preserves +1 ARC ownership) --- */
static void *m4_swizzled_newMTL4CommandQueue(id self, SEL _cmd)
{
    const MtlDeviceHook *hk = find_dev_hook(object_getClass(self));
    if (!hk || !hk->orig_new_q4) return NULL;
    void *raw = hk->orig_new_q4(self, _cmd);
    if (raw) {
        Class qcls = object_getClass((__bridge id)raw);
        if (qcls && !find_q4_hook(qcls)) {
            arm_mtl4_queue_class(qcls);
        }
    }
    return raw;
}

static void *m4_swizzled_newMTL4CommandQueueWithDesc(id self, SEL _cmd, id desc,
                                                     NSError *__autoreleasing *err)
{
    const MtlDeviceHook *hk = find_dev_hook(object_getClass(self));
    if (!hk || !hk->orig_new_q4_desc) return NULL;
    void *raw = hk->orig_new_q4_desc(self, _cmd, desc, err);
    if (raw) {
        Class qcls = object_getClass((__bridge id)raw);
        if (qcls && !find_q4_hook(qcls)) {
            arm_mtl4_queue_class(qcls);
        }
    }
    return raw;
}

static void *m3_swizzled_newCommandQueue(id self, SEL _cmd)
{
    const MtlDeviceHook *hk = find_dev_hook(object_getClass(self));
    if (!hk || !hk->orig_new_q3) return NULL;
    void *raw = hk->orig_new_q3(self, _cmd);
    if (raw && atomic_load_explicit(&g_cb3_hook_cnt, memory_order_acquire) == 0U) {
        @autoreleasepool {
            id<MTLCommandQueue> q = (__bridge id<MTLCommandQueue>)raw;
            id<MTLCommandBuffer> probe = [q commandBuffer];
            if (probe) arm_mtl3_cmdbuf_class(object_getClass(probe));
        }
    }
    return raw;
}

static void *m3_swizzled_newCommandQueueWithMax(id self, SEL _cmd, NSUInteger maxCount)
{
    const MtlDeviceHook *hk = find_dev_hook(object_getClass(self));
    if (!hk || !hk->orig_new_q3_max) return NULL;
    void *raw = hk->orig_new_q3_max(self, _cmd, maxCount);
    if (raw && atomic_load_explicit(&g_cb3_hook_cnt, memory_order_acquire) == 0U) {
        @autoreleasepool {
            id<MTLCommandQueue> q = (__bridge id<MTLCommandQueue>)raw;
            id<MTLCommandBuffer> probe = [q commandBuffer];
            if (probe) arm_mtl3_cmdbuf_class(object_getClass(probe));
        }
    }
    return raw;
}

static void arm_device_and_probe_queues(id<MTLDevice> dev)
{
    if (!dev || atomic_load_explicit(&g_m4_tap_disabled, memory_order_acquire)) return;
    Class devCls = object_getClass(dev);
    if (!devCls) return;

    int already_hooked = 0;
    os_unfair_lock_lock(&g_m4_lock);
    uint32_t n = atomic_load_explicit(&g_dev_hook_cnt, memory_order_relaxed);
    for (uint32_t i = 0; i < n && i < MAX_SWIZZLED_CLASSES; i++) {
        if (g_dev_hooks[i].cls == devCls) {
            already_hooked = 1;
            break;
        }
    }
    if (!already_hooked && n < MAX_SWIZZLED_CLASSES) {
        IMP pre_q4 = (g_cls_mtl4_commit_options != Nil)
                         ? peek_method_checked(devCls, g_sel_newMTL4CommandQueue,
                                               (IMP)m4_swizzled_newMTL4CommandQueue, 2U, '@')
                         : NULL;
        IMP pre_q4_desc = (g_cls_mtl4_commit_options != Nil)
                              ? peek_method_checked(devCls, g_sel_newMTL4CommandQueueDesc,
                                                    (IMP)m4_swizzled_newMTL4CommandQueueWithDesc, 4U, '@')
                              : NULL;
        IMP pre_q3 = peek_method_checked(devCls, @selector(newCommandQueue),
                                         (IMP)m3_swizzled_newCommandQueue, 2U, '@');
        IMP pre_q3_max = peek_method_checked(devCls, @selector(newCommandQueueWithMaxCommandBufferCount:),
                                             (IMP)m3_swizzled_newCommandQueueWithMax, 3U, '@');

        MtlDeviceHook *slot = &g_dev_hooks[n];
        slot->cls = devCls;
        slot->orig_new_q4 = (dev_new_q_imp_t)pre_q4;
        slot->orig_new_q4_desc = (dev_new_q4_desc_imp_t)pre_q4_desc;
        slot->orig_new_q3 = (dev_new_q_imp_t)pre_q3;
        slot->orig_new_q3_max = (dev_new_q3_max_imp_t)pre_q3_max;
        atomic_store_explicit(&g_dev_hook_cnt, n + 1U, memory_order_release);

        if (pre_q4) {
            IMP act = install_method_override(devCls, g_sel_newMTL4CommandQueue,
                                              (IMP)m4_swizzled_newMTL4CommandQueue);
            if (act) slot->orig_new_q4 = (dev_new_q_imp_t)act;
        }
        if (pre_q4_desc) {
            IMP act = install_method_override(devCls, g_sel_newMTL4CommandQueueDesc,
                                              (IMP)m4_swizzled_newMTL4CommandQueueWithDesc);
            if (act) slot->orig_new_q4_desc = (dev_new_q4_desc_imp_t)act;
        }
        if (pre_q3) {
            IMP act = install_method_override(devCls, @selector(newCommandQueue),
                                              (IMP)m3_swizzled_newCommandQueue);
            if (act) slot->orig_new_q3 = (dev_new_q_imp_t)act;
        }
        if (pre_q3_max) {
            IMP act = install_method_override(devCls, @selector(newCommandQueueWithMaxCommandBufferCount:),
                                              (IMP)m3_swizzled_newCommandQueueWithMax);
            if (act) slot->orig_new_q3_max = (dev_new_q3_max_imp_t)act;
        }
    }
    os_unfair_lock_unlock(&g_m4_lock);

    if (already_hooked) return;

    @autoreleasepool {
        @try {
            if (g_cls_mtl4_commit_options != Nil && [dev respondsToSelector:g_sel_newMTL4CommandQueue]) {
                void *q4_raw = ((void *(*)(id, SEL))objc_msgSend)(dev, g_sel_newMTL4CommandQueue);
                if (q4_raw) {
                    id q4 = (__bridge_transfer id)q4_raw;
                    arm_mtl4_queue_class(object_getClass(q4));
                }
            }
            id<MTLCommandQueue> q3 = [dev newCommandQueue];
            if (q3) {
                id<MTLCommandBuffer> cb = [q3 commandBuffer];
                if (cb) {
                    arm_mtl3_cmdbuf_class(object_getClass(cb));
                }
            }
        } @catch (__unused NSException *ex) {
        }
    }
}

/* --- CAMetalLayer -nextDrawable lazy discovery hook (void * pass-through) --- */
static void *m4_swizzled_cametal_nextDrawable(id self, SEL _cmd)
{
    if (__builtin_expect(!atomic_load_explicit(&g_m4_classes_probed, memory_order_acquire), 0)) {
        SEL selDevice = sel_registerName("device");
        if ([self respondsToSelector:selDevice]) {
            id<MTLDevice> dev = ((id<MTLDevice> (*)(id, SEL))objc_msgSend)(self, selDevice);
            if (dev) {
                arm_device_and_probe_queues(dev);
                atomic_store_explicit(&g_m4_classes_probed, 1, memory_order_release);
                refresh_display_hz();
            }
        }
    }
    if (g_orig_cametal_nextDrawable) {
        return g_orig_cametal_nextDrawable(self, _cmd);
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
        IMP pre = peek_method_checked(caCls, sel, (IMP)m4_swizzled_cametal_nextDrawable, 2U, '@');
        if (pre) {
            g_orig_cametal_nextDrawable = (layer_next_drawable_imp_t)pre;
            atomic_thread_fence(memory_order_release);
            IMP act = install_method_override(caCls, sel, (IMP)m4_swizzled_cametal_nextDrawable);
            if (act) {
                g_orig_cametal_nextDrawable = (layer_next_drawable_imp_t)act;
                atomic_thread_fence(memory_order_release);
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
    if (atomic_exchange_explicit(&g_m4_initialized, 1, memory_order_acq_rel) != 0) return;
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
}

__attribute__((visibility("hidden")))
void dx12_reflex_metal_ensure_armed(void)
{
    if (!atomic_load_explicit(&g_m4_initialized, memory_order_acquire)) return;
    if (atomic_load_explicit(&g_m4_classes_probed, memory_order_acquire)) return;

    refresh_display_hz();
    if (atomic_load_explicit(&g_m4_tap_disabled, memory_order_acquire)) {
        atomic_store_explicit(&g_m4_classes_probed, 1, memory_order_release);
        return;
    }

    try_hook_cametal_layer();

    if (atomic_exchange_explicit(&g_m4_classes_probed, 1, memory_order_acq_rel) == 0) {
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
