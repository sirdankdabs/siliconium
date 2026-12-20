/*
 * mw4-direct-scanout-arm64.m — MW4 (sp26-cod.exe) Metal 4 Direct-to-Display scanout guard.
 *
 * Linked into libmw4-runtime-arm64.dylib and invoked via mw4_direct_scanout_install()
 * ONLY inside sp26-cod.exe when MW4_RUNTIME_GUARD != 0 and MW4_DIRECT_SCANOUT != 0.
 *
 * Root cause proven by 2x2 live isolation on GPTK 4.0b4 + D3D12 (Metal 4):
 *   1. SDR 10-bit / sRGB -> 8-bit BGRA8Unorm swapchain format promotion:
 *      MW4 requests MTLPixelFormatRGB10A2Unorm (90) even in SDR (maxEDR <= 1.0,
 *      wantsExtendedDynamicRangeContent == NO). On 8-bit sRGB display modes this
 *      forces WindowServer composition. Promoting non-HDR RGB10A2Unorm (90),
 *      BGR10A2Unorm (94), or BGRA8Unorm_sRGB (81) -> BGRA8Unorm (80) lets
 *      D3DMetal's PresentMTL4 dynamically select GetBlitPipeline(BGRA8Unorm)
 *      with exact SDR gamma while enabling direct display scanout. HDR layers
 *      (wantsExtendedDynamicRangeContent == YES) and RGBA16Float (115) are never
 *      downgraded, and enabling HDR restores the exact requested 10-bit format.
 *   2. Borderless fullscreen backing-layer clearing:
 *      CrossArch winemac.so hosts WineMetalView inside WineContentView ->
 *      NSNextStepFrame, leaving WineContentView.layer.contents non-nil and
 *      NSNextStepFrame.layer.backgroundColor non-null with masksToBounds=YES.
 *      Clearing those ancestor backing properties on full-display borderless
 *      game windows (including notched MacBook safeAreaInsets) removes the
 *      composite layers behind CAMetalLayer.
 *   3. Clean HideDock | HideMenuBar presentation lifecycle:
 *      CrossArch winemac.so never sets NSApp.presentationOptions when
 *      capture_displays_for_fullscreen == 0. Applying HideDock | HideMenuBar |
 *      DisableCursorLocationAssistance only while the borderless fullscreen game
 *      window is active — and restoring NSApplicationPresentationDefault on
 *      resign-active, miniaturize, close, and terminate — unlocks WindowServer
 *      Direct-to-Display while keeping Cmd+Tab and quit clean.
 *
 * Opt-outs:
 *   MW4_DIRECT_SCANOUT=0       Disables this module entirely (checked by caller)
 *   MW4_DIRECT_SCANOUT_BGRA8=0 Keeps 10-bit BGR10A2Unorm without SDR promotion
 *   MW4_DIRECT_SCANOUT_LOG=1   Enables verbose [mw4-rt][ds] diagnostic logs
 */

#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <objc/runtime.h>
#import <stdatomic.h>
#import <stdbool.h>
#import <stdint.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <time.h>

static int g_ds_bgra8_enabled = 1;
static int g_ds_log_enabled = 0;

static BOOL g_ds_presentation_applied = NO;
static atomic_int g_ds_enforce_queued = 0;
static atomic_int g_ds_initial_scheduled = 0;
static atomic_uint_least64_t g_ds_focus_retry_epoch = 0;
static uint64_t g_ds_focus_retry_last_ns = 0;

static __weak CAMetalLayer *g_ds_tracked_layer = nil;
/* Store raw window identity keys (never __weak NSWindow * and never cast back
 * to NSWindow *) so closing/deallocating WineWindows can never trigger
 * libobjc's fatal "Cannot form weak reference to ... WineWindow" abort. */
static uintptr_t g_ds_tracked_window_ptr = 0;
static uintptr_t g_ds_closing_window_ptr = 0;

static IMP g_ds_orig_setPixelFormat = NULL;
static IMP g_ds_orig_setWantsEDR = NULL;
static IMP g_ds_orig_setDrawableSize = NULL;
static IMP g_ds_orig_nextDrawable = NULL;

static const void *kMW4RequestedPixelFormatKey = &kMW4RequestedPixelFormatKey;

static int env_is_zero(const char *name)
{
    const char *v = getenv(name);
    return (v && v[0] == '0' && v[1] == '\0') ? 1 : 0;
}

static int env_is_truthy(const char *name)
{
    const char *v = getenv(name);
    return (v && v[0] && strcmp(v, "0") != 0) ? 1 : 0;
}

static BOOL is_promotable_sdr_pixel_format(MTLPixelFormat pf)
{
    return (pf == MTLPixelFormatRGB10A2Unorm ||
            pf == MTLPixelFormatBGR10A2Unorm ||
            pf == MTLPixelFormatBGRA8Unorm_sRGB);
}

static BOOL rect_covers_screen(NSRect wf, NSScreen *scr)
{
    if (!scr) return NO;
    NSRect sf = scr.frame;
    if (sf.size.width < 640.0 || sf.size.height < 400.0) return NO;
    NSRect expanded = NSInsetRect(wf, -2.0, -2.0);
    if (NSContainsRect(expanded, sf)) return YES;
    if (@available(macOS 12.0, *)) {
        NSEdgeInsets insets = scr.safeAreaInsets;
        if (insets.top > 0.0 && sf.size.height > insets.top) {
            NSRect safeFrame = sf;
            safeFrame.size.height -= insets.top;
            if (NSContainsRect(expanded, safeFrame)) return YES;
        }
    }
    return NO;
}

static BOOL is_borderless_fullscreen_window(NSWindow *win)
{
    if (!win) return NO;
    if (!win.isVisible || win.isMiniaturized || !win.isOnActiveSpace) return NO;
    NSWindowStyleMask style = win.styleMask;
    if (style & NSWindowStyleMaskTitled) return NO;
    if (style & NSWindowStyleMaskFullScreen) return NO;
    NSRect wf = win.frame;
    if (wf.size.width < 640.0 || wf.size.height < 400.0) return NO;
    NSScreen *scr = win.screen ?: [NSScreen mainScreen];
    return rect_covers_screen(wf, scr);
}

static BOOL metal_layer_covers_frame_view(CAMetalLayer *layer, NSView *frameView)
{
    if (!layer || !frameView) return NO;
    NSRect frameRect = [frameView convertRect:frameView.bounds toView:nil];
    if ([layer.delegate isKindOfClass:[NSView class]]) {
        NSView *metalView = (NSView *)layer.delegate;
        NSRect viewRect = [metalView convertRect:metalView.bounds toView:nil];
        const CGFloat slack = 1.0 / 64.0;
        return !(NSMinX(viewRect) > NSMinX(frameRect) + slack ||
                 NSMinY(viewRect) > NSMinY(frameRect) + slack ||
                 NSMaxX(viewRect) < NSMaxX(frameRect) - slack ||
                 NSMaxY(viewRect) < NSMaxY(frameRect) - slack);
    }
    return (fabs(layer.bounds.size.width - frameRect.size.width) <= 2.0 &&
            fabs(layer.bounds.size.height - frameRect.size.height) <= 2.0);
}

static BOOL view_belongs_to_window(NSView *view, NSWindow *win)
{
    if (!view || !win) return NO;
    NSView *cv = win.contentView;
    NSView *root = cv.superview ?: cv;
    return (root && (view == root || [view isDescendantOf:root]));
}

static NSWindow *resolve_live_window_ptr(uintptr_t ptr)
{
    if (!ptr || !NSApp || ptr == g_ds_closing_window_ptr) return nil;
    for (NSWindow *w in [NSApp windows]) {
        if ((uintptr_t)(__bridge void *)w == ptr) {
            return w;
        }
    }
    return nil;
}

static NSWindow *window_for_metal_layer(CAMetalLayer *layer)
{
    if (layer && NSApp) {
        NSView *metalView = nil;
        CALayer *probe = layer;
        for (int depth = 0; probe && depth < 4; depth++) {
            if ([probe.delegate isKindOfClass:[NSView class]]) {
                metalView = (NSView *)probe.delegate;
                break;
            }
            probe = probe.superlayer;
        }
        if (metalView) {
            for (NSWindow *w in [NSApp windows]) {
                if ((uintptr_t)(__bridge void *)w == g_ds_closing_window_ptr) continue;
                if (view_belongs_to_window(metalView, w)) {
                    return w;
                }
            }
        }
    }
    return resolve_live_window_ptr(g_ds_tracked_window_ptr);
}

static void restore_presentation_on_main(const char *reason)
{
    if (!g_ds_presentation_applied) return;
    if (NSApp && !(NSApp.presentationOptions & NSApplicationPresentationFullScreen)) {
        if (NSApp.presentationOptions != NSApplicationPresentationDefault) {
            NSApp.presentationOptions = NSApplicationPresentationDefault;
        }
    }
    g_ds_presentation_applied = NO;
    if (g_ds_log_enabled) {
        fprintf(stderr, "[mw4-rt][ds] restored NSApplicationPresentationDefault (%s)\n", reason);
        fflush(stderr);
    }
}

static void update_presentation_on_main(NSWindow *win)
{
    if (!NSApp) return;
    if (NSApp.presentationOptions & NSApplicationPresentationFullScreen) return;
    if (![NSApp isActive]) {
        restore_presentation_on_main("inactive");
        return;
    }

    BOOL wantHide = (win && (uintptr_t)(__bridge void *)win != g_ds_closing_window_ptr &&
                     is_borderless_fullscreen_window(win));
    if (!wantHide) {
        for (NSWindow *candidate in [NSApp windows]) {
            if ((uintptr_t)(__bridge void *)candidate == g_ds_closing_window_ptr) continue;
            if (is_borderless_fullscreen_window(candidate)) {
                wantHide = YES;
                break;
            }
        }
    }

    if (wantHide) {
        NSApplicationPresentationOptions opts =
            NSApplicationPresentationHideDock | NSApplicationPresentationHideMenuBar;
        if (@available(macOS 15.0, *)) {
            opts |= NSApplicationPresentationDisableCursorLocationAssistance;
        }
        if (NSApp.presentationOptions != opts) {
            NSApp.presentationOptions = opts;
            if (g_ds_log_enabled) {
                fprintf(stderr, "[mw4-rt][ds] set presentationOptions=0x%lx\n", (unsigned long)opts);
                fflush(stderr);
            }
        }
        g_ds_presentation_applied = YES;
    } else {
        restore_presentation_on_main("not-fullscreen");
    }
}

static void snap_borderless_origin_if_needed(NSWindow *win)
{
    if (!win || (win.styleMask & (NSWindowStyleMaskTitled | NSWindowStyleMaskFullScreen))) return;
    NSScreen *scr = win.screen;
    if (!scr) return;
    NSRect sf = scr.frame;
    NSRect wf = win.frame;
    NSPoint center = NSMakePoint(NSMidX(wf), NSMidY(wf));
    if (!NSPointInRect(center, sf)) return;
    if (fabs(wf.size.width - sf.size.width) > 2.0 ||
        fabs(wf.size.height - sf.size.height) > 2.0) {
        return;
    }
    CGFloat dx = wf.origin.x - sf.origin.x;
    CGFloat topOffset = NSMaxY(sf) - NSMaxY(wf);
    if (dx >= -16.0 && dx <= 32.0 && topOffset >= 0.0 && topOffset <= 48.0 &&
        !NSEqualRects(wf, sf)) {
        [win setFrame:sf display:NO];
        if (g_ds_log_enabled) {
            fprintf(stderr, "[mw4-rt][ds] snapped borderless frame to screen origin (%.0f,%.0f %.0fx%.0f)\n",
                    sf.origin.x, sf.origin.y, sf.size.width, sf.size.height);
            fflush(stderr);
        }
    }
}

static void enforce_direct_scanout_on_main(CAMetalLayer *layer)
{
    if (!layer) layer = g_ds_tracked_layer;
    NSWindow *win = window_for_metal_layer(layer);
    if (win && (uintptr_t)(__bridge void *)win != g_ds_closing_window_ptr) {
        g_ds_tracked_window_ptr = (uintptr_t)(__bridge void *)win;
    }

    if (layer && g_ds_bgra8_enabled &&
        !layer.wantsExtendedDynamicRangeContent &&
        is_promotable_sdr_pixel_format(layer.pixelFormat)) {
        MTLPixelFormat curPf = layer.pixelFormat;
        objc_setAssociatedObject(layer, kMW4RequestedPixelFormatKey,
                                 @(curPf),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ((void (*)(id, SEL, MTLPixelFormat))g_ds_orig_setPixelFormat)(
            layer, @selector(setPixelFormat:), MTLPixelFormatBGRA8Unorm);
    }

    if (win) {
        snap_borderless_origin_if_needed(win);
        if (is_borderless_fullscreen_window(win)) {
            NSView *contentView = win.contentView;
            NSView *frameView = contentView.superview;
            if (!win.isOpaque) [win setOpaque:YES];
            if (win.hasShadow) [win setHasShadow:NO];

            if (layer && frameView && metal_layer_covers_frame_view(layer, frameView)) {
                [win setBackgroundColor:[NSColor clearColor]];
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                if (!layer.opaque) layer.opaque = YES;
                if (layer.backgroundColor != NULL) layer.backgroundColor = NULL;
                if (layer.masksToBounds) layer.masksToBounds = NO;

                CALayer *frameLayer = frameView.layer;
                CALayer *contentLayer = contentView.layer;
                CALayer *cur = layer.superlayer;
                for (int depth = 0; cur && depth < 6; depth++) {
                    if (cur.contents != nil) cur.contents = nil;
                    if (cur.backgroundColor != NULL) cur.backgroundColor = NULL;
                    if (cur.masksToBounds) cur.masksToBounds = NO;
                    if (cur == frameLayer) break;
                    cur = cur.superlayer;
                }
                if (contentLayer && contentLayer != layer) {
                    if (contentLayer.contents != nil) contentLayer.contents = nil;
                    if (contentLayer.backgroundColor != NULL) contentLayer.backgroundColor = NULL;
                    if (contentLayer.masksToBounds) contentLayer.masksToBounds = NO;
                }
                if (frameLayer) {
                    if (frameLayer.contents != nil) frameLayer.contents = nil;
                    if (frameLayer.backgroundColor != NULL) frameLayer.backgroundColor = NULL;
                    if (frameLayer.masksToBounds) frameLayer.masksToBounds = NO;
                }
                [CATransaction commit];
            }
        }
    }

    update_presentation_on_main(win);
}

static void schedule_enforce_on_main(CAMetalLayer *layer)
{
    if (layer) g_ds_tracked_layer = layer;
    if (atomic_exchange(&g_ds_enforce_queued, 1)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        atomic_store(&g_ds_enforce_queued, 0);
        enforce_direct_scanout_on_main(g_ds_tracked_layer);
    });
}

static void cancel_focus_return_retries_on_main(void)
{
    atomic_fetch_add_explicit(&g_ds_focus_retry_epoch, 1ULL, memory_order_acq_rel);
    g_ds_focus_retry_last_ns = 0;
}

static void schedule_focus_return_retries_on_main(const char *reason, BOOL force_new_series)
{
    /* Post-Cmd+Tab Direct Scanout recovery schedule: {0, 250, 750, 1500, 3000} ms.
     * Outlasts MetalFX FG drain + post-drain Present1 + macOS 27.3 MenuBarAgent
     * push + winemac.so updateLayer/checkTransparency re-dirtying.
     * Each delayed fire checks both the retry epoch (cancelled on resign or
     * superseded by a newer focus return) and [NSApp isActive]. */
    uint64_t now_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (!force_new_series && g_ds_focus_retry_last_ns != 0 &&
        now_ns >= g_ds_focus_retry_last_ns &&
        (now_ns - g_ds_focus_retry_last_ns) < 200ULL * NSEC_PER_MSEC) {
        return;
    }
    g_ds_focus_retry_last_ns = now_ns;
    uint64_t epoch = atomic_fetch_add_explicit(&g_ds_focus_retry_epoch, 1ULL,
                                               memory_order_acq_rel) + 1ULL;

    static const int64_t kFocusRetryDelaysMs[4] = { 250, 750, 1500, 3000 };
    for (size_t i = 0; i < sizeof(kFocusRetryDelaysMs) / sizeof(kFocusRetryDelaysMs[0]); i++) {
        int64_t delay_ms = kFocusRetryDelaysMs[i];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay_ms * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            if (atomic_load_explicit(&g_ds_focus_retry_epoch, memory_order_acquire) != epoch) {
                return;
            }
            if (!NSApp || ![NSApp isActive]) return;
            if (g_ds_log_enabled) {
                fprintf(stderr, "[mw4-rt][ds] focus-return re-enforce +%lldms (%s)\n",
                        (long long)delay_ms, reason);
                fflush(stderr);
            }
            enforce_direct_scanout_on_main(g_ds_tracked_layer);
        });
    }
}

static void handle_window_focus_notification_on_main(NSNotification *note, const char *reason)
{
    if (!NSApp || ![NSApp isActive]) return;
    NSWindow *w = [note.object isKindOfClass:[NSWindow class]] ? (NSWindow *)note.object : nil;
    if (!w) return;
    uintptr_t ptr = (uintptr_t)(__bridge void *)w;
    if (ptr == g_ds_closing_window_ptr) return;

    uintptr_t tracked = g_ds_tracked_window_ptr;
    if (tracked != 0 && ptr != tracked && !is_borderless_fullscreen_window(w)) {
        return;
    }
    if (tracked == 0 && is_borderless_fullscreen_window(w)) {
        g_ds_tracked_window_ptr = ptr;
    }
    if (g_ds_log_enabled) {
        fprintf(stderr, "[mw4-rt][ds] %s\n", reason);
        fflush(stderr);
    }
    schedule_enforce_on_main(g_ds_tracked_layer);
    schedule_focus_return_retries_on_main(reason, NO);
}

static void mw4_ds_setPixelFormat(id self, SEL _cmd, MTLPixelFormat pf)
{
    if (![self isKindOfClass:[CAMetalLayer class]]) {
        ((void (*)(id, SEL, MTLPixelFormat))g_ds_orig_setPixelFormat)(self, _cmd, pf);
        return;
    }
    CAMetalLayer *layer = (CAMetalLayer *)self;
    g_ds_tracked_layer = layer;
    objc_setAssociatedObject(layer, kMW4RequestedPixelFormatKey, @(pf),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    MTLPixelFormat effective = pf;
    if (g_ds_bgra8_enabled &&
        !layer.wantsExtendedDynamicRangeContent &&
        is_promotable_sdr_pixel_format(pf)) {
        effective = MTLPixelFormatBGRA8Unorm;
    }
    if (g_ds_log_enabled && effective != pf) {
        fprintf(stderr, "[mw4-rt][ds] promoted SDR CAMetalLayer pixelFormat %lu -> %lu (BGRA8Unorm)\n",
                (unsigned long)pf, (unsigned long)effective);
        fflush(stderr);
    }
    ((void (*)(id, SEL, MTLPixelFormat))g_ds_orig_setPixelFormat)(self, _cmd, effective);
}

static void mw4_ds_setWantsEDR(id self, SEL _cmd, BOOL edr)
{
    if (![self isKindOfClass:[CAMetalLayer class]]) {
        ((void (*)(id, SEL, BOOL))g_ds_orig_setWantsEDR)(self, _cmd, edr);
        return;
    }
    CAMetalLayer *layer = (CAMetalLayer *)self;
    g_ds_tracked_layer = layer;
    ((void (*)(id, SEL, BOOL))g_ds_orig_setWantsEDR)(self, _cmd, edr);

    if (!g_ds_bgra8_enabled) return;
    NSNumber *reqObj = objc_getAssociatedObject(layer, kMW4RequestedPixelFormatKey);
    if (!reqObj) return;
    MTLPixelFormat req = (MTLPixelFormat)reqObj.unsignedIntegerValue;
    if (edr && is_promotable_sdr_pixel_format(req) &&
        layer.pixelFormat == MTLPixelFormatBGRA8Unorm) {
        if (g_ds_log_enabled) {
            fprintf(stderr, "[mw4-rt][ds] HDR enabled: restoring CAMetalLayer pixelFormat -> %lu\n",
                    (unsigned long)req);
            fflush(stderr);
        }
        ((void (*)(id, SEL, MTLPixelFormat))g_ds_orig_setPixelFormat)(
            layer, @selector(setPixelFormat:), req);
    } else if (!edr && is_promotable_sdr_pixel_format(req) &&
               layer.pixelFormat != MTLPixelFormatBGRA8Unorm) {
        if (g_ds_log_enabled) {
            fprintf(stderr, "[mw4-rt][ds] SDR active: promoting CAMetalLayer pixelFormat -> %lu (BGRA8Unorm)\n",
                    (unsigned long)MTLPixelFormatBGRA8Unorm);
            fflush(stderr);
        }
        ((void (*)(id, SEL, MTLPixelFormat))g_ds_orig_setPixelFormat)(
            layer, @selector(setPixelFormat:), MTLPixelFormatBGRA8Unorm);
    }
}

static void mw4_ds_setDrawableSize(id self, SEL _cmd, CGSize size)
{
    ((void (*)(id, SEL, CGSize))g_ds_orig_setDrawableSize)(self, _cmd, size);
    if (![self isKindOfClass:[CAMetalLayer class]]) return;
    if (size.width <= 0.0 || size.height <= 0.0) return;
    schedule_enforce_on_main((CAMetalLayer *)self);
}

static id mw4_ds_nextDrawable(id self, SEL _cmd)
{
    if (![self isKindOfClass:[CAMetalLayer class]]) {
        return ((id (*)(id, SEL))g_ds_orig_nextDrawable)(self, _cmd);
    }
    if (!atomic_exchange(&g_ds_initial_scheduled, 1)) {
        CAMetalLayer *layer = (CAMetalLayer *)self;
        g_ds_tracked_layer = layer;
        const int64_t delays_ms[3] = { 250, 1500, 5000 };
        for (int i = 0; i < 3; i++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delays_ms[i] * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), ^{
                enforce_direct_scanout_on_main(g_ds_tracked_layer);
            });
        }
    }
    return ((id (*)(id, SEL))g_ds_orig_nextDrawable)(self, _cmd);
}

static void swizzle_instance_method(Class cls, SEL sel, IMP replacement, IMP *origOut)
{
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    IMP orig = method_getImplementation(m);
    if (!orig || orig == replacement) return;
    *origOut = orig;
    atomic_thread_fence(memory_order_release);
    /* Inheritance-safe override: if `cls` inherits `sel` from a superclass
     * (e.g. CAMetalLayer inherits setWantsExtendedDynamicRangeContent: from
     * CALayer on macOS 27), class_addMethod adds an override strictly on `cls`
     * without mutating the superclass IMP for unrelated subclasses such as
     * SwiftUI.ImageLayer. */
    if (!class_addMethod(cls, sel, replacement, method_getTypeEncoding(m))) {
        *origOut = method_setImplementation(m, replacement);
    }
}

/* macOS 27.3 AppKit workaround: bounce off-main-thread NSMenuBarImpl /
 * MenuBarAgent updates to dispatch_get_main_queue() so -[NSMenu itemArray]
 * does not throw NSInternalInconsistencyException on worker threads. */
static IMP g_ds_orig_menu_push_items = NULL;
static IMP g_ds_orig_menubar_did_layout = NULL;
static _Atomic int g_ds_menubar_bounce_logged = 0;

static void mw4_ds_menu_push_items(id self, SEL _cmd)
{
    IMP orig = g_ds_orig_menu_push_items;
    if (!orig) return;
    if (![NSThread isMainThread]) {
        if (!atomic_exchange(&g_ds_menubar_bounce_logged, 1)) {
            fprintf(stderr, "[mw4-ds] bounced off-main-thread AppKit MenuBar update to main queue\n");
            fflush(stderr);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            @autoreleasepool {
                ((void (*)(id, SEL))orig)(self, _cmd);
            }
        });
        return;
    }
    ((void (*)(id, SEL))orig)(self, _cmd);
}

static void mw4_ds_menubar_did_layout(id self, SEL _cmd)
{
    IMP orig = g_ds_orig_menubar_did_layout;
    if (!orig) return;
    if (![NSThread isMainThread]) {
        if (!atomic_exchange(&g_ds_menubar_bounce_logged, 1)) {
            fprintf(stderr, "[mw4-ds] bounced off-main-thread AppKit MenuBar update to main queue\n");
            fflush(stderr);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            @autoreleasepool {
                ((void (*)(id, SEL))orig)(self, _cmd);
            }
        });
        return;
    }
    ((void (*)(id, SEL))orig)(self, _cmd);
}

static void swizzle_void_noarg_if_present(const char *clsName, const char *selName,
                                          IMP replacement, IMP *origOut)
{
    Class cls = objc_getClass(clsName);
    if (!cls) return;
    SEL sel = sel_registerName(selName);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    const char *enc = method_getTypeEncoding(m);
    if (!enc || enc[0] != 'v' || method_getNumberOfArguments(m) != 2) return;
    swizzle_instance_method(cls, sel, replacement, origOut);
}

static void install_menubar_main_thread_guard(void)
{
    if (env_is_zero("SIL_MENUBAR_MAINTHREAD_GUARD")) return;
    swizzle_void_noarg_if_present("NSMenu", "_agent_pushMenuBarItems",
                                  (IMP)mw4_ds_menu_push_items, &g_ds_orig_menu_push_items);
    swizzle_void_noarg_if_present("NSMenuBarImpl", "viewDidLayout",
                                  (IMP)mw4_ds_menubar_did_layout, &g_ds_orig_menubar_did_layout);
}

void mw4_direct_scanout_install(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        g_ds_bgra8_enabled = !env_is_zero("MW4_DIRECT_SCANOUT_BGRA8");
        g_ds_log_enabled = env_is_truthy("MW4_DIRECT_SCANOUT_LOG");

        Class metalCls = [CAMetalLayer class];
        swizzle_instance_method(metalCls, @selector(setPixelFormat:),
                                (IMP)mw4_ds_setPixelFormat, &g_ds_orig_setPixelFormat);
        swizzle_instance_method(metalCls, @selector(setWantsExtendedDynamicRangeContent:),
                                (IMP)mw4_ds_setWantsEDR, &g_ds_orig_setWantsEDR);
        swizzle_instance_method(metalCls, @selector(setDrawableSize:),
                                (IMP)mw4_ds_setDrawableSize, &g_ds_orig_setDrawableSize);
        swizzle_instance_method(metalCls, @selector(nextDrawable),
                                (IMP)mw4_ds_nextDrawable, &g_ds_orig_nextDrawable);
        install_menubar_main_thread_guard();

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        NSOperationQueue *mainQ = [NSOperationQueue mainQueue];

        [nc addObserverForName:NSApplicationDidBecomeActiveNotification
                        object:nil queue:mainQ
                    usingBlock:^(__unused NSNotification *note) {
            if (NSApp && [NSApp isActive]) {
                enforce_direct_scanout_on_main(g_ds_tracked_layer);
                schedule_focus_return_retries_on_main("did-become-active", YES);
            }
        }];
        [nc addObserverForName:NSApplicationWillResignActiveNotification
                        object:nil queue:mainQ
                    usingBlock:^(__unused NSNotification *note) {
            cancel_focus_return_retries_on_main();
            restore_presentation_on_main("will-resign-active");
        }];
        [nc addObserverForName:NSApplicationDidResignActiveNotification
                        object:nil queue:mainQ
                    usingBlock:^(__unused NSNotification *note) {
            cancel_focus_return_retries_on_main();
            restore_presentation_on_main("did-resign-active");
        }];
        [nc addObserverForName:NSApplicationWillTerminateNotification
                        object:nil queue:mainQ
                    usingBlock:^(__unused NSNotification *note) {
            cancel_focus_return_retries_on_main();
            restore_presentation_on_main("will-terminate");
        }];
        [nc addObserverForName:NSWindowWillCloseNotification
                        object:nil queue:nil
                    usingBlock:^(NSNotification *note) {
            if (![NSThread isMainThread]) return;
            NSWindow *closing = [note.object isKindOfClass:[NSWindow class]] ? (NSWindow *)note.object : nil;
            if (closing) {
                uintptr_t ptr = (uintptr_t)(__bridge void *)closing;
                g_ds_closing_window_ptr = ptr;
                CAMetalLayer *curLayer = g_ds_tracked_layer;
                BOOL clearLayer = (curLayer && [curLayer.delegate isKindOfClass:[NSView class]] &&
                                   view_belongs_to_window((NSView *)curLayer.delegate, closing));
                if (clearLayer) g_ds_tracked_layer = nil;
                BOOL matched = (g_ds_tracked_window_ptr == ptr);
                if (matched) g_ds_tracked_window_ptr = 0;
                if (matched || clearLayer) atomic_store(&g_ds_initial_scheduled, 0);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (g_ds_closing_window_ptr == ptr) g_ds_closing_window_ptr = 0;
                });
                if (matched) {
                    cancel_focus_return_retries_on_main();
                    restore_presentation_on_main("window-will-close");
                } else {
                    update_presentation_on_main(resolve_live_window_ptr(g_ds_tracked_window_ptr));
                }
            } else {
                update_presentation_on_main(resolve_live_window_ptr(g_ds_tracked_window_ptr));
            }
        }];
        [nc addObserverForName:NSWindowWillMiniaturizeNotification
                        object:nil queue:mainQ
                    usingBlock:^(NSNotification *note) {
            NSWindow *mini = [note.object isKindOfClass:[NSWindow class]] ? (NSWindow *)note.object : nil;
            if (mini && (uintptr_t)(__bridge void *)mini == g_ds_tracked_window_ptr) {
                cancel_focus_return_retries_on_main();
                restore_presentation_on_main("window-will-miniaturize");
            }
        }];
        [nc addObserverForName:NSWindowDidDeminiaturizeNotification
                        object:nil queue:mainQ
                    usingBlock:^(__unused NSNotification *note) {
            if (NSApp && [NSApp isActive]) {
                enforce_direct_scanout_on_main(g_ds_tracked_layer);
                schedule_focus_return_retries_on_main("window-did-deminiaturize", YES);
            }
        }];
        [nc addObserverForName:NSWindowDidBecomeKeyNotification
                        object:nil queue:mainQ
                    usingBlock:^(NSNotification *note) {
            handle_window_focus_notification_on_main(note, "window-did-become-key");
        }];
        [nc addObserverForName:NSWindowDidBecomeMainNotification
                        object:nil queue:mainQ
                    usingBlock:^(NSNotification *note) {
            handle_window_focus_notification_on_main(note, "window-did-become-main");
        }];
        [nc addObserverForName:NSWindowDidResizeNotification
                        object:nil queue:mainQ
                    usingBlock:^(NSNotification *note) {
            if (note.object && (uintptr_t)(__bridge void *)note.object == g_ds_tracked_window_ptr) {
                schedule_enforce_on_main(g_ds_tracked_layer);
            }
        }];
        [nc addObserverForName:NSWindowDidChangeScreenNotification
                        object:nil queue:mainQ
                    usingBlock:^(NSNotification *note) {
            if (note.object && (uintptr_t)(__bridge void *)note.object == g_ds_tracked_window_ptr) {
                schedule_enforce_on_main(g_ds_tracked_layer);
            }
        }];
        [nc addObserverForName:NSApplicationDidChangeScreenParametersNotification
                        object:nil queue:mainQ
                    usingBlock:^(__unused NSNotification *note) {
            schedule_enforce_on_main(g_ds_tracked_layer);
        }];

        fprintf(stderr, "[mw4-rt] armed Direct Scanout guard (SDR 10bit->BGRA8=%d, backing clear, HideDock|HideMenuBar)\n",
                g_ds_bgra8_enabled);
        fflush(stderr);
    });
}
