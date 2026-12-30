/*
 * mw4-direct-scanout-arm64.m - MW4 (sp26-cod.exe) Metal 4 Direct-to-Display scanout guard.
 *
 * Linked into libmw4-runtime-arm64.dylib and invoked via mw4_direct_scanout_install()
 * ONLY inside sp26-cod.exe when MW4_RUNTIME_GUARD != 0 and MW4_DIRECT_SCANOUT != 0.
 *
 * Root cause proven by 2x2 live isolation on GPTK 4.0b4 + D3D12 (Metal 4):
 *   1. SDR 10-bit -> 8-bit BGRA8Unorm swapchain format promotion:
 *      MW4 requests MTLPixelFormatRGB10A2Unorm (90) even in SDR (maxEDR <= 1.0,
 *      wantsExtendedDynamicRangeContent == NO). On 8-bit sRGB display modes this
 *      forces WindowServer composition. Promoting non-HDR RGB10A2Unorm (90) or
 *      BGR10A2Unorm (94) -> BGRA8Unorm (80) lets D3DMetal's PresentMTL4 dynamically
 *      select GetBlitPipeline(BGRA8Unorm) with exact SDR gamma while enabling direct
 *      display scanout. BGRA8Unorm_sRGB (81) is NEVER downgraded so Metal ROP
 *      hardware linear->sRGB gamma encoding is preserved. HDR layers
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
 *      window is active, and restoring NSApplicationPresentationDefault on
 *      resign-active, miniaturize, close, and terminate, unlocks WindowServer
 *      Direct-to-Display while keeping Cmd+Tab and quit clean.
 *
 *   4. Metal 4 command queue residency set nil-guard (macOS 26/27):
 *      Guards IOGPUMetal4CommandQueue (and live concrete MTL4CommandQueue)
 *      addResidencySet: / addResidencySets:count: (and remove variants)
 *      against nil residency sets during PresentMTL4 display / Cmd+Tab /
 *      clamshell transitions. Clean no-op on macOS 15 without Metal 4.
 *   5. Selective MTLHeap color RT / MSAA unaliasing (MW4 water fix):
 *      Routes Private MSAA RTs (allowGPUOptimizedContents=NO) and optionally
 *      >= 64x64 non-3D/non-depth color RenderTargets (allowGPUOptimizedContents=YES)
 *      to automatic shadow heaps registered in a dedicated Siliconium-owned
 *      MTLResidencySet attached to participating command queues (never mutating
 *      or committing D3DMetal's own residency sets), preventing Apple Silicon
 *      lossless framebuffer compression corruption from D3D12 placed-resource
 *      heap aliasing.
 *
 * Opt-outs / controls:
 *   MW4_DIRECT_SCANOUT=0           Disables this module entirely (checked by caller)
 *   MW4_DIRECT_SCANOUT_BGRA8=0     Keeps 10-bit BGR10A2Unorm without SDR promotion
 *   MW4_DIRECT_SCANOUT_LOG=1       Enables verbose [mw4-rt][ds] diagnostic logs
 *   SIL_MTL4_RESIDENCY_NIL_GUARD=0 Disables Metal 4 nil residencySet guard
 *   MW4_WATER_UNALIAS=0|msaa|1|auto Controls selective water/MSAA RT unaliasing
 *                                  (default: msaa on <=16 GB, 1 on >=24 GB)
 *   MW4_SHADOW_HEAP_CAP=1..48      Optional shadow heap count cap override
 *   MW4_SHADOW_HEAP_MB=4..512      Optional shadow heap size in MiB override
 *   MW4_WATER_UNALIAS_LOG=1        Verbose [mw4-rt][water] diagnostic logs
 */

#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <stdatomic.h>
#import <stdbool.h>
#import <stdint.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <strings.h>
#import <sys/sysctl.h>
#import <time.h>

#import "dx12-winemac-cmdtab-arm64.h"

static int g_ds_bgra8_enabled = 1;
static int g_ds_log_enabled = 0;

static BOOL g_ds_presentation_applied = NO;
static atomic_int g_ds_enforce_queued = 0;
static atomic_int g_ds_initial_scheduled = 0;
static atomic_uintptr_t g_ds_last_drawable_layer_ptr = 0;
static atomic_uint_least64_t g_ds_boot_retry_epoch = 0;
static atomic_uint_least64_t g_ds_focus_retry_epoch = 0;
static uint64_t g_ds_focus_retry_last_ns = 0;
static uintptr_t g_ds_armed_window_ptr = 0;

static os_unfair_lock g_ds_track_lock = OS_UNFAIR_LOCK_INIT;
static __weak CAMetalLayer *g_ds_tracked_layer = nil;
/* Store raw window identity keys (never __weak NSWindow * and never cast back
 * to NSWindow *) so closing/deallocating WineWindows can never trigger
 * libobjc's fatal "Cannot form weak reference to ... WineWindow" abort. */
static uintptr_t g_ds_tracked_layer_window_ptr = 0;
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
            pf == MTLPixelFormatBGR10A2Unorm);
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

static BOOL view_belongs_to_window(NSView *view, NSWindow *win)
{
    if (!view || !win) return NO;
    NSView *cv = win.contentView;
    NSView *root = cv.superview ?: cv;
    return (root && (view == root || [view isDescendantOf:root]));
}

/* Walk a CALayer chain up to the nearest owning NSView delegate (handles both
 * direct view-backed CAMetalLayers and sublayers hosted under an ancestor
 * NSView's layer). */
static NSView *owning_view_for_metal_layer(CALayer *layer, CALayer **outOwnerLayer)
{
    CALayer *probe = layer;
    for (int depth = 0; probe && depth < 8; depth++) {
        id del = probe.delegate;
        if ([del isKindOfClass:[NSView class]]) {
            if (outOwnerLayer) *outOwnerLayer = probe;
            return (NSView *)del;
        }
        probe = probe.superlayer;
    }
    if (outOwnerLayer) *outOwnerLayer = nil;
    return nil;
}

static BOOL layer_belongs_to_window(CALayer *layer, NSWindow *win)
{
    if (!layer || !win) return NO;
    NSView *ownerView = owning_view_for_metal_layer(layer, NULL);
    if (ownerView) {
        return view_belongs_to_window(ownerView, win);
    }
    NSView *cv = win.contentView;
    NSView *root = cv.superview ?: cv;
    CALayer *contentLayer = cv.layer;
    CALayer *rootLayer = root.layer;
    if (!contentLayer && !rootLayer) return NO;
    CALayer *probe = layer;
    for (int depth = 0; probe && depth < 8; depth++) {
        if ((contentLayer && probe == contentLayer) ||
            (rootLayer && probe == rootLayer)) {
            return YES;
        }
        probe = probe.superlayer;
    }
    return NO;
}

static BOOL metal_layer_covers_window_frame(CAMetalLayer *layer, NSWindow *win, NSView *frameView)
{
    if (!layer || !win || !frameView) return NO;
    if (!layer_belongs_to_window(layer, win)) return NO;

    NSRect frameRect = [frameView convertRect:frameView.bounds toView:nil];
    const CGFloat slack = 1.0 / 64.0;
    CALayer *ownerLayer = nil;
    NSView *ownerView = owning_view_for_metal_layer(layer, &ownerLayer);
    if (ownerView) {
        NSRect coverRect;
        if (ownerLayer == layer) {
            coverRect = [ownerView convertRect:ownerView.bounds toView:nil];
        } else {
            CGRect inOwner = [layer convertRect:layer.bounds toLayer:ownerLayer];
            if (CGRectIsEmpty(inOwner)) return NO;
            coverRect = [ownerView convertRect:NSRectFromCGRect(inOwner) toView:nil];
        }
        return !(NSMinX(coverRect) > NSMinX(frameRect) + slack ||
                 NSMinY(coverRect) > NSMinY(frameRect) + slack ||
                 NSMaxX(coverRect) < NSMaxX(frameRect) - slack ||
                 NSMaxY(coverRect) < NSMaxY(frameRect) - slack);
    }
    CALayer *frameLayer = frameView.layer;
    if (frameLayer) {
        CGRect inFrame = [layer convertRect:layer.bounds toLayer:frameLayer];
        if (CGRectIsEmpty(inFrame)) return NO;
        CGRect fb = frameLayer.bounds;
        return !(CGRectGetMinX(inFrame) > CGRectGetMinX(fb) + slack ||
                 CGRectGetMinY(inFrame) > CGRectGetMinY(fb) + slack ||
                 CGRectGetMaxX(inFrame) < CGRectGetMaxX(fb) - slack ||
                 CGRectGetMaxY(inFrame) < CGRectGetMaxY(fb) - slack);
    }
    return NO;
}

static BOOL layer_is_large_size(CAMetalLayer *layer)
{
    if (!layer || ![layer isKindOfClass:[CAMetalLayer class]]) return NO;
    CGFloat w = fmax(layer.drawableSize.width, layer.bounds.size.width);
    CGFloat h = fmax(layer.drawableSize.height, layer.bounds.size.height);
    return (w >= 640.0 && h >= 400.0);
}

static BOOL layer_is_nonzero_small(CAMetalLayer *layer)
{
    if (!layer || ![layer isKindOfClass:[CAMetalLayer class]]) return NO;
    CGFloat w = fmax(layer.drawableSize.width, layer.bounds.size.width);
    CGFloat h = fmax(layer.drawableSize.height, layer.bounds.size.height);
    return ((w > 0.0 || h > 0.0) && (w < 640.0 || h < 400.0));
}

static CAMetalLayer *load_tracked_layer(void)
{
    os_unfair_lock_lock(&g_ds_track_lock);
    CAMetalLayer *layer = g_ds_tracked_layer;
    os_unfair_lock_unlock(&g_ds_track_lock);
    return layer;
}

static void track_metal_layer(CAMetalLayer *layer, BOOL prefer_large_only)
{
    if (!layer || ![layer isKindOfClass:[CAMetalLayer class]]) return;
    os_unfair_lock_lock(&g_ds_track_lock);
    CAMetalLayer *cur = g_ds_tracked_layer;
    if (cur != layer) {
        BOOL cur_large = layer_is_large_size(cur);
        BOOL new_large = layer_is_large_size(layer);
        if (cur == nil) {
            if (!prefer_large_only || new_large || !layer_is_nonzero_small(layer)) {
                g_ds_tracked_layer = layer;
                g_ds_tracked_layer_window_ptr = 0;
            }
        } else if (!cur_large) {
            if (new_large || !layer_is_nonzero_small(layer)) {
                g_ds_tracked_layer = layer;
                g_ds_tracked_layer_window_ptr = 0;
            }
        } else {
            if (new_large) {
                g_ds_tracked_layer = layer;
                g_ds_tracked_layer_window_ptr = 0;
            }
        }
    }
    os_unfair_lock_unlock(&g_ds_track_lock);
}

static uintptr_t load_tracked_window_ptr(void)
{
    os_unfair_lock_lock(&g_ds_track_lock);
    uintptr_t ptr = g_ds_tracked_window_ptr;
    os_unfair_lock_unlock(&g_ds_track_lock);
    return ptr;
}

static uintptr_t load_closing_window_ptr(void)
{
    os_unfair_lock_lock(&g_ds_track_lock);
    uintptr_t ptr = g_ds_closing_window_ptr;
    os_unfair_lock_unlock(&g_ds_track_lock);
    return ptr;
}

static NSWindow *resolve_live_window_ptr(uintptr_t ptr)
{
    if (!ptr || !NSApp || ptr == load_closing_window_ptr()) return nil;
    for (NSWindow *w in [NSApp windows]) {
        if ((uintptr_t)(__bridge void *)w == ptr) {
            return w;
        }
    }
    return nil;
}

static NSWindow *load_tracked_window(void)
{
    return resolve_live_window_ptr(load_tracked_window_ptr());
}

static void store_tracked_window(NSWindow *win)
{
    uintptr_t ptr = win ? (uintptr_t)(__bridge void *)win : 0;
    os_unfair_lock_lock(&g_ds_track_lock);
    if (ptr && ptr == g_ds_closing_window_ptr) {
        os_unfair_lock_unlock(&g_ds_track_lock);
        return;
    }
    g_ds_tracked_window_ptr = ptr;
    os_unfair_lock_unlock(&g_ds_track_lock);
}

static void store_tracked_layer_owner(CAMetalLayer *layer, NSWindow *win)
{
    if (!layer) return;
    uintptr_t ptr = win ? (uintptr_t)(__bridge void *)win : 0;
    os_unfair_lock_lock(&g_ds_track_lock);
    if (g_ds_tracked_layer == layer && !(ptr && ptr == g_ds_closing_window_ptr)) {
        g_ds_tracked_layer_window_ptr = ptr;
    }
    os_unfair_lock_unlock(&g_ds_track_lock);
}

static BOOL handle_window_will_close(NSWindow *closing)
{
    if (!closing) return NO;
    uintptr_t ptr = (uintptr_t)(__bridge void *)closing;
    CAMetalLayer *curLayer = load_tracked_layer();
    BOOL layerBelongsToClosing = (curLayer && layer_belongs_to_window(curLayer, closing));
    os_unfair_lock_lock(&g_ds_track_lock);
    g_ds_closing_window_ptr = ptr;
    BOOL matchedWindow = (g_ds_tracked_window_ptr == ptr);
    if (matchedWindow) g_ds_tracked_window_ptr = 0;
    BOOL matchedLayerOwner = (g_ds_tracked_layer_window_ptr == ptr);
    if (matchedLayerOwner) g_ds_tracked_layer_window_ptr = 0;
    BOOL clearLayer = (curLayer != nil && g_ds_tracked_layer == curLayer &&
                       (layerBelongsToClosing || matchedLayerOwner));
    if (clearLayer) {
        g_ds_tracked_layer = nil;
        g_ds_tracked_layer_window_ptr = 0;
    }
    os_unfair_lock_unlock(&g_ds_track_lock);
    if (matchedWindow || clearLayer) {
        atomic_store_explicit(&g_ds_initial_scheduled, 0, memory_order_release);
        atomic_store_explicit(&g_ds_last_drawable_layer_ptr, 0, memory_order_release);
        atomic_fetch_add_explicit(&g_ds_boot_retry_epoch, 1ULL, memory_order_acq_rel);
        if (g_ds_armed_window_ptr == ptr || clearLayer) {
            g_ds_armed_window_ptr = 0;
        }
    }
    /* Clear closing sentinel after current close/dealloc turn so heap address
     * reuse by a future NSWindow is never suppressed. */
    dispatch_async(dispatch_get_main_queue(), ^{
        os_unfair_lock_lock(&g_ds_track_lock);
        if (g_ds_closing_window_ptr == ptr) g_ds_closing_window_ptr = 0;
        os_unfair_lock_unlock(&g_ds_track_lock);
    });
    return (matchedWindow || clearLayer);
}

/* Shared live-window ownership resolver for enforcement and cleanup.
 * Resolves strictly through [NSApp windows] without calling -[NSView window],
 * avoiding any touch/retain of a closing WineWindow. Returns nil when the
 * layer has no confirmed live window association (never falls back to an
 * unrelated tracked window). */
static NSWindow *confirmed_window_for_metal_layer(CAMetalLayer *layer)
{
    if (!layer || !NSApp) return nil;
    uintptr_t closing = load_closing_window_ptr();
    for (NSWindow *w in [NSApp windows]) {
        if ((uintptr_t)(__bridge void *)w == closing) continue;
        if (layer_belongs_to_window(layer, w)) {
            return w;
        }
    }
    return nil;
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

    uintptr_t closing = load_closing_window_ptr();
    BOOL wantHide = (win && (uintptr_t)(__bridge void *)win != closing &&
                     is_borderless_fullscreen_window(win));
    if (!wantHide) {
        for (NSWindow *candidate in [NSApp windows]) {
            if ((uintptr_t)(__bridge void *)candidate == closing) continue;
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

static void cancel_boot_settle_retries(void)
{
    atomic_fetch_add_explicit(&g_ds_boot_retry_epoch, 1ULL, memory_order_acq_rel);
}

static void enforce_direct_scanout_on_main(CAMetalLayer *layer);

static void schedule_boot_settle_retries(CAMetalLayer *layer, const char *reason, BOOL include_immediate)
{
    uint64_t epoch = atomic_fetch_add_explicit(&g_ds_boot_retry_epoch, 1ULL,
                                               memory_order_acq_rel) + 1ULL;
    if (g_ds_log_enabled) {
        fprintf(stderr, "[mw4-rt][ds] arming settle timers (%s, layer=%p, epoch=%llu)\n",
                reason ? reason : "boot", (__bridge void *)layer, (unsigned long long)epoch);
        fflush(stderr);
    }
    if (include_immediate) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (atomic_load_explicit(&g_ds_boot_retry_epoch, memory_order_acquire) != epoch) {
                return;
            }
            enforce_direct_scanout_on_main(load_tracked_layer());
        });
    }
    static const int64_t kBootDelaysMs[3] = { 250, 1500, 5000 };
    for (size_t i = 0; i < sizeof(kBootDelaysMs) / sizeof(kBootDelaysMs[0]); i++) {
        int64_t delay_ms = kBootDelaysMs[i];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay_ms * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            if (atomic_load_explicit(&g_ds_boot_retry_epoch, memory_order_acquire) != epoch) {
                return;
            }
            if (g_ds_log_enabled) {
                fprintf(stderr, "[mw4-rt][ds] settle re-enforce +%lldms (%s)\n",
                        (long long)delay_ms, reason ? reason : "boot");
                fflush(stderr);
            }
            enforce_direct_scanout_on_main(load_tracked_layer());
        });
    }
}

static void log_direct_scanout_state_on_main(CAMetalLayer *layer, NSWindow *win)
{
    if (!g_ds_log_enabled) return;
    unsigned long pf = layer ? (unsigned long)layer.pixelFormat : 0UL;
    int edr = (layer && layer.wantsExtendedDynamicRangeContent) ? 1 : 0;
    unsigned long pres = NSApp ? (unsigned long)NSApp.presentationOptions : 0UL;
    char csBuf[128];
    const char *csStr = "null";
    if (layer && layer.colorspace) {
        CFStringRef csName = CGColorSpaceCopyName(layer.colorspace);
        if (csName) {
            if (CFStringGetCString(csName, csBuf, (CFIndex)sizeof(csBuf), kCFStringEncodingUTF8)) {
                csStr = csBuf;
            } else {
                csStr = "named";
            }
            CFRelease(csName);
        } else {
            csStr = "custom";
        }
    }
    fprintf(stderr,
            "[mw4-rt][ds] state: layer=%p win=%p pixelFormat=%lu colorspace=%s wantsExtendedDynamicRangeContent=%d presentationOptions=0x%lx\n",
            (__bridge void *)layer, (__bridge void *)win, pf, csStr, edr, pres);
    fflush(stderr);
}

static void enforce_direct_scanout_on_main(CAMetalLayer *layer)
{
    if (!layer) layer = load_tracked_layer();
    NSWindow *confirmedWin = confirmed_window_for_metal_layer(layer);
    if (confirmedWin) {
        store_tracked_window(confirmedWin);
        store_tracked_layer_owner(layer, confirmedWin);
        uintptr_t winPtr = (uintptr_t)(__bridge void *)confirmedWin;
        if (winPtr != 0 && winPtr != g_ds_armed_window_ptr) {
            uintptr_t prevWinPtr = g_ds_armed_window_ptr;
            g_ds_armed_window_ptr = winPtr;
            if (prevWinPtr != 0) {
                /* Two-window boot transition (e.g. splash window -> main game window
                 * without closing the first window): re-arm {250, 1500, 5000} ms
                 * backing-clear + HideDock|HideMenuBar refresh for the new window. */
                if (g_ds_log_enabled) {
                    fprintf(stderr, "[mw4-rt][ds] window transitioned 0x%lx -> 0x%lx\n",
                            (unsigned long)prevWinPtr, (unsigned long)winPtr);
                    fflush(stderr);
                }
                schedule_boot_settle_retries(layer, "window-changed", NO);
            }
        }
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

    if (confirmedWin) {
        snap_borderless_origin_if_needed(confirmedWin);
        if (is_borderless_fullscreen_window(confirmedWin)) {
            NSView *contentView = confirmedWin.contentView;
            NSView *frameView = contentView.superview;
            if (!confirmedWin.isOpaque) [confirmedWin setOpaque:YES];
            if (confirmedWin.hasShadow) [confirmedWin setHasShadow:NO];

            if (layer && frameView && metal_layer_covers_window_frame(layer, confirmedWin, frameView)) {
                [confirmedWin setBackgroundColor:[NSColor clearColor]];
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                if (!layer.opaque) layer.opaque = YES;
                if (layer.backgroundColor != NULL) layer.backgroundColor = NULL;
                if (layer.masksToBounds) layer.masksToBounds = NO;

                CALayer *frameLayer = frameView.layer;
                CALayer *contentLayer = contentView.layer;
                CALayer *cur = layer.superlayer;
                for (int depth = 0; cur && depth < 8; depth++) {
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

    update_presentation_on_main(confirmedWin ?: load_tracked_window());
    log_direct_scanout_state_on_main(layer, confirmedWin ?: load_tracked_window());
}

static void schedule_enforce_on_main(CAMetalLayer *layer)
{
    if (layer) track_metal_layer(layer, NO);
    if (atomic_exchange(&g_ds_enforce_queued, 1)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        atomic_store(&g_ds_enforce_queued, 0);
        enforce_direct_scanout_on_main(load_tracked_layer());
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
            enforce_direct_scanout_on_main(load_tracked_layer());
        });
    }
}

static void handle_window_focus_notification_on_main(NSNotification *note, const char *reason)
{
    if (!NSApp || ![NSApp isActive]) return;
    NSWindow *w = [note.object isKindOfClass:[NSWindow class]] ? (NSWindow *)note.object : nil;
    if (!w) return;
    uintptr_t ptr = (uintptr_t)(__bridge void *)w;
    if (ptr == load_closing_window_ptr()) return;

    uintptr_t tracked = load_tracked_window_ptr();
    if (tracked != 0 && ptr != tracked && !is_borderless_fullscreen_window(w)) {
        return;
    }
    if (tracked == 0 && is_borderless_fullscreen_window(w)) {
        store_tracked_window(w);
    }
    if (g_ds_log_enabled) {
        fprintf(stderr, "[mw4-rt][ds] %s\n", reason);
        fflush(stderr);
    }
    schedule_enforce_on_main(nil);
    schedule_focus_return_retries_on_main(reason, NO);
}

static void mw4_ds_setPixelFormat(id self, SEL _cmd, MTLPixelFormat pf)
{
    if (![self isKindOfClass:[CAMetalLayer class]]) {
        ((void (*)(id, SEL, MTLPixelFormat))g_ds_orig_setPixelFormat)(self, _cmd, pf);
        return;
    }
    CAMetalLayer *layer = (CAMetalLayer *)self;
    track_metal_layer(layer, NO);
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
    track_metal_layer(layer, NO);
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
    track_metal_layer((CAMetalLayer *)self, YES);
    schedule_enforce_on_main(nil);
}

static id mw4_ds_nextDrawable(id self, SEL _cmd)
{
    if (![self isKindOfClass:[CAMetalLayer class]]) {
        return ((id (*)(id, SEL))g_ds_orig_nextDrawable)(self, _cmd);
    }
    CAMetalLayer *layer = (CAMetalLayer *)self;
    uintptr_t layerPtr = (uintptr_t)(__bridge void *)layer;
    uintptr_t prevLayerPtr = atomic_load_explicit(&g_ds_last_drawable_layer_ptr, memory_order_acquire);
    int initialArmed = atomic_load_explicit(&g_ds_initial_scheduled, memory_order_acquire);
    if (layerPtr != prevLayerPtr || !initialArmed) {
        /* Avoid letting tiny auxiliary/splash layers clobber an already tracked
         * full-size game swapchain layer. When a new full-size layer appears
         * (e.g. splash hwnd -> main game hwnd), re-arm the {250, 1500, 5000} ms
         * backing-clear + HideDock|HideMenuBar schedule cleanly. */
        CAMetalLayer *tracked = load_tracked_layer();
        BOOL skipSmallAux = (layer_is_nonzero_small(layer) && tracked != nil &&
                             layer_is_large_size(tracked));
        if (!skipSmallAux) {
            atomic_store_explicit(&g_ds_last_drawable_layer_ptr, layerPtr, memory_order_release);
            atomic_store_explicit(&g_ds_initial_scheduled, 1, memory_order_release);
            track_metal_layer(layer, YES);
            schedule_boot_settle_retries(layer,
                                         (!initialArmed || prevLayerPtr == 0) ? "initial-drawable" : "layer-changed",
                                         (prevLayerPtr != 0));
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
                if (![NSThread isMainThread]) return;
                @try {
                    ((void (*)(id, SEL))orig)(self, _cmd);
                } @catch (NSException *ex) {
                    (void)ex;
                }
            }
        });
        return;
    }
    @try {
        ((void (*)(id, SEL))orig)(self, _cmd);
    } @catch (NSException *ex) {
        (void)ex;
    }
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
                if (![NSThread isMainThread]) return;
                @try {
                    ((void (*)(id, SEL))orig)(self, _cmd);
                } @catch (NSException *ex) {
                    (void)ex;
                }
            }
        });
        return;
    }
    @try {
        ((void (*)(id, SEL))orig)(self, _cmd);
    } @catch (NSException *ex) {
        (void)ex;
    }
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

/* Metal 4 command queue residency set nil-guard.
 * Adapted from passs0/bottle-utility commit 1210d9a4 (Sources/ClamshellFix.m,
 * MIT License): prevents macOS 26/27 Metal 4 NSInvalidArgumentException /
 * MTLReportFailure aborts when PresentMTL4 display, Cmd+Tab, or clamshell
 * transitions pass a nil MTLResidencySet to addResidencySet: or
 * addResidencySets:count: (and removeResidencySet: / removeResidencySets:count:).
 * Opt-out: SIL_MTL4_RESIDENCY_NIL_GUARD=0. No-op on macOS 15 without Metal 4. */
typedef id (*mw4_new_mtl4_queue_fn)(id, SEL) NS_RETURNS_RETAINED;

static IMP g_mtl4_orig_iogpu_add_res = NULL;
static IMP g_mtl4_orig_iogpu_add_res_arr = NULL;
static IMP g_mtl4_orig_iogpu_rem_res = NULL;
static IMP g_mtl4_orig_iogpu_rem_res_arr = NULL;
static IMP g_mtl4_orig_live_add_res = NULL;
static IMP g_mtl4_orig_live_add_res_arr = NULL;
static IMP g_mtl4_orig_live_rem_res = NULL;
static IMP g_mtl4_orig_live_rem_res_arr = NULL;
static atomic_int g_mtl4_nil_res_logged = 0;

static void mw4_log_mtl4_nil_suppressed(id self, SEL _cmd)
{
    if (!atomic_exchange_explicit(&g_mtl4_nil_res_logged, 1, memory_order_acq_rel) ||
        g_ds_log_enabled) {
        fprintf(stderr, "[mw4-rt][ds] suppressed nil residencySet in -[%s %s]\n",
                self ? class_getName(object_getClass(self)) : "MTL4CommandQueue",
                sel_getName(_cmd));
        fflush(stderr);
    }
}

static void mw4_mtl4_guard_single_res(id self, SEL _cmd, id residencySet, IMP orig)
{
    if (residencySet == nil) {
        mw4_log_mtl4_nil_suppressed(self, _cmd);
        return;
    }
    if (!orig) return;
    ((void (*)(id, SEL, id))orig)(self, _cmd, residencySet);
}

static void mw4_mtl4_guard_array_res(id self, SEL _cmd,
                                     const __unsafe_unretained id *residencySets,
                                     NSUInteger count, IMP orig)
{
    if (!orig || count == 0) return;
    if (!residencySets) {
        mw4_log_mtl4_nil_suppressed(self, _cmd);
        return;
    }
    BOOL hasNil = NO;
    for (NSUInteger i = 0; i < count; i++) {
        if (residencySets[i] == nil) {
            hasNil = YES;
            break;
        }
    }
    if (!hasNil) {
        ((void (*)(id, SEL, const __unsafe_unretained id *, NSUInteger))orig)(
            self, _cmd, residencySets, count);
        return;
    }
    mw4_log_mtl4_nil_suppressed(self, _cmd);
    __unsafe_unretained id stackBuf[64];
    __unsafe_unretained id *filtered = stackBuf;
    if (count > 64) {
        filtered = (__unsafe_unretained id *)malloc(sizeof(id) * (size_t)count);
        if (!filtered) return;
    }
    NSUInteger kept = 0;
    for (NSUInteger i = 0; i < count; i++) {
        if (residencySets[i] != nil) {
            filtered[kept++] = residencySets[i];
        }
    }
    if (kept > 0) {
        ((void (*)(id, SEL, const __unsafe_unretained id *, NSUInteger))orig)(
            self, _cmd, filtered, kept);
    }
    if (filtered != stackBuf) {
        free(filtered);
    }
}

static void mw4_mtl4_iogpu_add_res(id self, SEL _cmd, id residencySet)
{
    mw4_mtl4_guard_single_res(self, _cmd, residencySet, g_mtl4_orig_iogpu_add_res);
}

static void mw4_mtl4_iogpu_add_res_arr(id self, SEL _cmd,
                                       const __unsafe_unretained id *residencySets,
                                       NSUInteger count)
{
    mw4_mtl4_guard_array_res(self, _cmd, residencySets, count, g_mtl4_orig_iogpu_add_res_arr);
}

static void mw4_mtl4_iogpu_rem_res(id self, SEL _cmd, id residencySet)
{
    mw4_mtl4_guard_single_res(self, _cmd, residencySet, g_mtl4_orig_iogpu_rem_res);
}

static void mw4_mtl4_iogpu_rem_res_arr(id self, SEL _cmd,
                                       const __unsafe_unretained id *residencySets,
                                       NSUInteger count)
{
    mw4_mtl4_guard_array_res(self, _cmd, residencySets, count, g_mtl4_orig_iogpu_rem_res_arr);
}

static void mw4_mtl4_live_add_res(id self, SEL _cmd, id residencySet)
{
    mw4_mtl4_guard_single_res(self, _cmd, residencySet, g_mtl4_orig_live_add_res);
}

static void mw4_mtl4_live_add_res_arr(id self, SEL _cmd,
                                      const __unsafe_unretained id *residencySets,
                                      NSUInteger count)
{
    mw4_mtl4_guard_array_res(self, _cmd, residencySets, count, g_mtl4_orig_live_add_res_arr);
}

static void mw4_mtl4_live_rem_res(id self, SEL _cmd, id residencySet)
{
    mw4_mtl4_guard_single_res(self, _cmd, residencySet, g_mtl4_orig_live_rem_res);
}

static void mw4_mtl4_live_rem_res_arr(id self, SEL _cmd,
                                      const __unsafe_unretained id *residencySets,
                                      NSUInteger count)
{
    mw4_mtl4_guard_array_res(self, _cmd, residencySets, count, g_mtl4_orig_live_rem_res_arr);
}

static BOOL verify_installed_imp(Class cls, SEL sel, IMP expected)
{
    if (!cls || !sel || !expected) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    return (m != NULL && method_getImplementation(m) == expected);
}

static int swizzle_mtl4_method_if_needed(Class cls, SEL sel, unsigned int expectedArgs,
                                         IMP replacement, IMP skipIfImp, IMP *origOut)
{
    if (!cls || !sel || !replacement || !origOut) return 0;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return 0;
    const char *enc = method_getTypeEncoding(m);
    if (!enc || enc[0] != 'v' || method_getNumberOfArguments(m) != expectedArgs) return 0;
    IMP cur = method_getImplementation(m);
    if (!cur || cur == replacement || (skipIfImp && cur == skipIfImp)) return 0;
    swizzle_instance_method(cls, sel, replacement, origOut);
    return (*origOut != NULL && verify_installed_imp(cls, sel, replacement)) ? 1 : 0;
}

static int install_mtl4_residency_nil_guard(Class liveCls)
{
    if (env_is_zero("SIL_MTL4_RESIDENCY_NIL_GUARD")) return 0;
    int armed = 0;
    @autoreleasepool {
        Class iogpuCls = objc_getClass("IOGPUMetal4CommandQueue");
        if (!iogpuCls && !liveCls) return 0;

        SEL selAdd = sel_registerName("addResidencySet:");
        SEL selAddArr = sel_registerName("addResidencySets:count:");
        SEL selRem = sel_registerName("removeResidencySet:");
        SEL selRemArr = sel_registerName("removeResidencySets:count:");

        if (iogpuCls) {
            armed |= swizzle_mtl4_method_if_needed(iogpuCls, selAdd, 3,
                                                   (IMP)mw4_mtl4_iogpu_add_res, NULL,
                                                   &g_mtl4_orig_iogpu_add_res);
            armed |= swizzle_mtl4_method_if_needed(iogpuCls, selAddArr, 4,
                                                   (IMP)mw4_mtl4_iogpu_add_res_arr, NULL,
                                                   &g_mtl4_orig_iogpu_add_res_arr);
            armed |= swizzle_mtl4_method_if_needed(iogpuCls, selRem, 3,
                                                   (IMP)mw4_mtl4_iogpu_rem_res, NULL,
                                                   &g_mtl4_orig_iogpu_rem_res);
            armed |= swizzle_mtl4_method_if_needed(iogpuCls, selRemArr, 4,
                                                   (IMP)mw4_mtl4_iogpu_rem_res_arr, NULL,
                                                   &g_mtl4_orig_iogpu_rem_res_arr);
        }

        if (liveCls && liveCls != iogpuCls) {
            armed |= swizzle_mtl4_method_if_needed(liveCls, selAdd, 3,
                                                   (IMP)mw4_mtl4_live_add_res,
                                                   (IMP)mw4_mtl4_iogpu_add_res,
                                                   &g_mtl4_orig_live_add_res);
            armed |= swizzle_mtl4_method_if_needed(liveCls, selAddArr, 4,
                                                   (IMP)mw4_mtl4_live_add_res_arr,
                                                   (IMP)mw4_mtl4_iogpu_add_res_arr,
                                                   &g_mtl4_orig_live_add_res_arr);
            armed |= swizzle_mtl4_method_if_needed(liveCls, selRem, 3,
                                                   (IMP)mw4_mtl4_live_rem_res,
                                                   (IMP)mw4_mtl4_iogpu_rem_res,
                                                   &g_mtl4_orig_live_rem_res);
            armed |= swizzle_mtl4_method_if_needed(liveCls, selRemArr, 4,
                                                   (IMP)mw4_mtl4_live_rem_res_arr,
                                                   (IMP)mw4_mtl4_iogpu_rem_res_arr,
                                                   &g_mtl4_orig_live_rem_res_arr);
        }

        if (armed && g_ds_log_enabled) {
            fprintf(stderr, "[mw4-rt][ds] armed Metal 4 residency nil-guard (iogpu=%s live=%s)\n",
                    iogpuCls ? class_getName(iogpuCls) : "none",
                    liveCls ? class_getName(liveCls) : "none");
            fflush(stderr);
        }
    }
    return armed;
}

/* Selective MTLHeap Color RenderTarget / MSAA Unaliasing (MW4 water fix).
 * Adapted from sukarnyakhmi-sys/mw4-metal-fix (src/sp26_shader_fix.m:200-286,
 * Copyright (c) 2026 Contributors, MIT License), hardened with a dedicated
 * Siliconium-owned MTLResidencySet so D3DMetal's own residency sets are never
 * mutated or prematurely committed.
 *
 * Prevents Apple Silicon lossless framebuffer compression corruption on water
 * and color/MSAA RTs caused by D3D12 placed-resource MTLHeap aliasing.
 * Controlled via MW4_WATER_UNALIAS:
 *   0    - disabled (zero Metal device/heap/queue swizzles)
 *   msaa - Private non-depth MSAA textures only (allowGPUOptimizedContents=NO)
 *   1    - full selective unaliasing (Private MSAA opt=NO + >=64x64 non-3D/
 *          non-depth color RenderTargets opt=YES)
 *   unset/auto - msaa on <=16 GB Macs, 1 on >=24 GB Macs */
typedef enum {
    MW4_WATER_UNALIAS_OFF  = 0,
    MW4_WATER_UNALIAS_MSAA = 1,
    MW4_WATER_UNALIAS_FULL = 2,
} mw4_water_unalias_mode_t;

typedef id (*mw4_wu_heap_new_tex_off_fn)(
    id, SEL, MTLTextureDescriptor *, NSUInteger) NS_RETURNS_RETAINED;
typedef id (*mw4_wu_new_q0_fn)(id, SEL) NS_RETURNS_RETAINED;
typedef id (*mw4_wu_new_q_u_fn)(id, SEL, NSUInteger) NS_RETURNS_RETAINED;
typedef id (*mw4_wu_new_q_id_fn)(id, SEL, id) NS_RETURNS_RETAINED;
typedef id (*mw4_wu_new_q_desc_err_fn)(
    id, SEL, id, NSError * __autoreleasing *) NS_RETURNS_RETAINED;

static os_unfair_lock g_wu_lock = OS_UNFAIR_LOCK_INIT;
static os_unfair_lock g_wu_queue_attach_lock = OS_UNFAIR_LOCK_INIT;
static mw4_water_unalias_mode_t g_wu_mode = MW4_WATER_UNALIAS_OFF;
static int g_wu_log_enabled = 0;
static int g_wu_max_heaps = 2;
static NSUInteger g_wu_heap_base_bytes = 64ULL * 1024ULL * 1024ULL;
static NSUInteger g_wu_heap_max_bytes = 128ULL * 1024ULL * 1024ULL;
static id<MTLDevice> g_wu_dev = nil;
static id<MTLResidencySet> g_wu_residency_set = nil;
static NSMutableArray<id<MTLHeap>> *g_wu_shadow_heaps = nil;
static IMP g_wu_orig_heap_new_tex_off = NULL;
static IMP g_wu_orig_new_mtl4_q = NULL;
static IMP g_wu_orig_new_mtl4_q_desc = NULL;
static IMP g_wu_orig_new_q = NULL;
static IMP g_wu_orig_new_q_max = NULL;
static IMP g_wu_orig_new_q_desc = NULL;
static IMP g_wu_orig_mtl4_commit = NULL;
static IMP g_wu_orig_mtl4_commit_opts = NULL;
static IMP g_wu_orig_mtl3_cb = NULL;
static IMP g_wu_orig_mtl3_cb_unretained = NULL;
static IMP g_wu_orig_mtl3_cb_desc = NULL;
static atomic_uint_least64_t g_wu_unaliased_count = 0;
static atomic_uint_least64_t g_wu_fallback_count = 0;
static atomic_int g_wu_heap_count = 0;
static atomic_int g_wu_disabled = 0;
static _Thread_local int g_wu_in_hook = 0;
static const void *kMW4WUQueueAttachedKey = &kMW4WUQueueAttachedKey;

static const char *mw4_wu_mode_name(mw4_water_unalias_mode_t mode)
{
    switch (mode) {
        case MW4_WATER_UNALIAS_MSAA: return "msaa";
        case MW4_WATER_UNALIAS_FULL: return "1";
        default: return "0";
    }
}

static uint64_t mw4_detect_physical_ram_gb(void)
{
    uint64_t membytes = 0;
    size_t sz = sizeof(membytes);
    if (sysctlbyname("hw.memsize", &membytes, &sz, NULL, 0) == 0 && membytes > 0) {
        return membytes / (1024ULL * 1024ULL * 1024ULL);
    }
    return 16ULL;
}

static int mw4_wu_default_cap_for_ram_gb(uint64_t ram_gb)
{
    if (ram_gb <= 16ULL) return 2;
    if (ram_gb < 24ULL)  return 4;
    if (ram_gb <= 24ULL) return 8;
    if (ram_gb <= 40ULL) return 14;
    return 24;
}

static mw4_water_unalias_mode_t mw4_wu_parse_mode(uint64_t ram_gb)
{
    mw4_water_unalias_mode_t autoMode =
        (ram_gb >= 24ULL) ? MW4_WATER_UNALIAS_FULL : MW4_WATER_UNALIAS_MSAA;
    const char *v = getenv("MW4_WATER_UNALIAS");
    if (!v || !v[0] || strcasecmp(v, "auto") == 0) {
        return autoMode;
    }
    if (strcmp(v, "0") == 0 || strcasecmp(v, "off") == 0 ||
        strcasecmp(v, "false") == 0 || strcasecmp(v, "no") == 0) {
        return MW4_WATER_UNALIAS_OFF;
    }
    if (strcasecmp(v, "msaa") == 0) {
        return MW4_WATER_UNALIAS_MSAA;
    }
    if (strcmp(v, "1") == 0 || strcasecmp(v, "full") == 0 ||
        strcasecmp(v, "on") == 0 || strcasecmp(v, "true") == 0 ||
        strcasecmp(v, "yes") == 0) {
        return MW4_WATER_UNALIAS_FULL;
    }
    return autoMode;
}

static inline BOOL mw4_wu_is_depth_or_stencil_fmt(MTLPixelFormat f)
{
    NSUInteger v = (NSUInteger)f;
    return (v >= 250 && v <= 262);
}

static inline BOOL mw4_wu_is_msaa_tex(MTLTextureDescriptor *d)
{
    if (!d) return NO;
    return (d.textureType == MTLTextureType2DMultisample ||
            d.textureType == MTLTextureType2DMultisampleArray ||
            d.sampleCount > 1);
}

static inline BOOL mw4_wu_should_unalias(MTLTextureDescriptor *d)
{
    if (g_wu_mode == MW4_WATER_UNALIAS_OFF ||
        atomic_load_explicit(&g_wu_disabled, memory_order_acquire)) {
        return NO;
    }
    if (!d || d.storageMode != MTLStorageModePrivate) return NO;
    if (d.width == 0 || d.height == 0) return NO;
    if (mw4_wu_is_depth_or_stencil_fmt(d.pixelFormat)) return NO;
    if (mw4_wu_is_msaa_tex(d)) return YES;
    if (g_wu_mode != MW4_WATER_UNALIAS_FULL) return NO;
    if (d.textureType == MTLTextureType3D) return NO;
    if (d.width < 64 || d.height < 64) return NO;
    if ((d.usage & MTLTextureUsageRenderTarget) != 0) return YES;
    return NO;
}

static void mw4_wu_disable_fail_closed(const char *reason, id queue)
{
    if (!atomic_exchange_explicit(&g_wu_disabled, 1, memory_order_acq_rel)) {
        fprintf(stderr, "[mw4-rt][water] disabled shadow-heap unaliasing (%s, queue=%s)\n",
                reason ? reason : "attach-failed",
                queue ? class_getName(object_getClass(queue)) : "none");
        fflush(stderr);
    }
}

static BOOL mw4_wu_attach_residency_set_to_queue(id queue)
{
    if (!queue || !g_wu_residency_set) {
        mw4_wu_disable_fail_closed("missing-queue-or-residency-set", queue);
        return NO;
    }
    if (objc_getAssociatedObject(queue, kMW4WUQueueAttachedKey) != nil) return YES;
    if ([queue respondsToSelector:@selector(device)]) {
        id qDev = ((id (*)(id, SEL))objc_msgSend)(queue, @selector(device));
        if (qDev != g_wu_dev) return YES;
    }
    SEL selAdd = sel_registerName("addResidencySet:");
    if (![queue respondsToSelector:selAdd]) {
        mw4_wu_disable_fail_closed("unsupported-addResidencySet", queue);
        return NO;
    }

    BOOL attached = NO;
    os_unfair_lock_lock(&g_wu_queue_attach_lock);
    if (objc_getAssociatedObject(queue, kMW4WUQueueAttachedKey) != nil) {
        attached = YES;
    } else {
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(queue, selAdd, g_wu_residency_set);
            attached = YES;
        } @catch (NSException *ex) {
            if (g_wu_log_enabled) {
                fprintf(stderr, "[mw4-rt][water] failed attaching residency set to %s: %s\n",
                        class_getName(object_getClass(queue)),
                        ex.reason ? ex.reason.UTF8String : "exception");
                fflush(stderr);
            }
            attached = NO;
        }
        if (attached) {
            objc_setAssociatedObject(queue, kMW4WUQueueAttachedKey, @YES,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    os_unfair_lock_unlock(&g_wu_queue_attach_lock);

    if (!attached) {
        mw4_wu_disable_fail_closed("addResidencySet-exception", queue);
    }
    return attached;
}

static inline BOOL mw4_wu_should_attach_new_queue(id dev)
{
    if (dev != g_wu_dev || g_wu_in_hook) return NO;
    if (!atomic_load_explicit(&g_wu_disabled, memory_order_acquire)) return YES;
    return (atomic_load_explicit(&g_wu_heap_count, memory_order_acquire) > 0);
}

static id mw4_wu_new_mtl4_q(id self, SEL _cmd) NS_RETURNS_RETAINED
{
    IMP orig = g_wu_orig_new_mtl4_q;
    if (!orig) return nil;
    id q = ((mw4_wu_new_q0_fn)orig)(self, _cmd);
    if (q && mw4_wu_should_attach_new_queue(self)) {
        (void)mw4_wu_attach_residency_set_to_queue(q);
    }
    return q;
}

static id mw4_wu_new_mtl4_q_desc(id self, SEL _cmd, id desc,
                                 NSError * __autoreleasing *err) NS_RETURNS_RETAINED
{
    IMP orig = g_wu_orig_new_mtl4_q_desc;
    if (!orig) return nil;
    id q = ((mw4_wu_new_q_desc_err_fn)orig)(self, _cmd, desc, err);
    if (q && mw4_wu_should_attach_new_queue(self)) {
        (void)mw4_wu_attach_residency_set_to_queue(q);
    }
    return q;
}

static id mw4_wu_new_q(id self, SEL _cmd) NS_RETURNS_RETAINED
{
    IMP orig = g_wu_orig_new_q;
    if (!orig) return nil;
    id q = ((mw4_wu_new_q0_fn)orig)(self, _cmd);
    if (q && mw4_wu_should_attach_new_queue(self)) {
        (void)mw4_wu_attach_residency_set_to_queue(q);
    }
    return q;
}

static id mw4_wu_new_q_max(id self, SEL _cmd, NSUInteger maxCount) NS_RETURNS_RETAINED
{
    IMP orig = g_wu_orig_new_q_max;
    if (!orig) return nil;
    id q = ((mw4_wu_new_q_u_fn)orig)(self, _cmd, maxCount);
    if (q && mw4_wu_should_attach_new_queue(self)) {
        (void)mw4_wu_attach_residency_set_to_queue(q);
    }
    return q;
}

static id mw4_wu_new_q_desc(id self, SEL _cmd, id desc) NS_RETURNS_RETAINED
{
    IMP orig = g_wu_orig_new_q_desc;
    if (!orig) return nil;
    id q = ((mw4_wu_new_q_id_fn)orig)(self, _cmd, desc);
    if (q && mw4_wu_should_attach_new_queue(self)) {
        (void)mw4_wu_attach_residency_set_to_queue(q);
    }
    return q;
}

static void mw4_wu_mtl4_commit_count(id self, SEL _cmd,
                                     const __unsafe_unretained id *commandBuffers,
                                     NSUInteger count)
{
    if (atomic_load_explicit(&g_wu_heap_count, memory_order_acquire) > 0) {
        if (!mw4_wu_attach_residency_set_to_queue(self)) {
            return;
        }
    }
    IMP orig = g_wu_orig_mtl4_commit;
    if (!orig) return;
    ((void (*)(id, SEL, const __unsafe_unretained id *, NSUInteger))orig)(
        self, _cmd, commandBuffers, count);
}

static void mw4_wu_mtl4_commit_count_opts(id self, SEL _cmd,
                                          const __unsafe_unretained id *commandBuffers,
                                          NSUInteger count, id options)
{
    if (atomic_load_explicit(&g_wu_heap_count, memory_order_acquire) > 0) {
        if (!mw4_wu_attach_residency_set_to_queue(self)) {
            return;
        }
    }
    IMP orig = g_wu_orig_mtl4_commit_opts;
    if (!orig) return;
    ((void (*)(id, SEL, const __unsafe_unretained id *, NSUInteger, id))orig)(
        self, _cmd, commandBuffers, count, options);
}

static id mw4_wu_mtl3_cb(id self, SEL _cmd)
{
    if (atomic_load_explicit(&g_wu_heap_count, memory_order_acquire) > 0) {
        if (!mw4_wu_attach_residency_set_to_queue(self)) {
            return nil;
        }
    }
    IMP orig = g_wu_orig_mtl3_cb;
    return orig ? ((id (*)(id, SEL))orig)(self, _cmd) : nil;
}

static id mw4_wu_mtl3_cb_unretained(id self, SEL _cmd)
{
    if (atomic_load_explicit(&g_wu_heap_count, memory_order_acquire) > 0) {
        if (!mw4_wu_attach_residency_set_to_queue(self)) {
            return nil;
        }
    }
    IMP orig = g_wu_orig_mtl3_cb_unretained;
    return orig ? ((id (*)(id, SEL))orig)(self, _cmd) : nil;
}

static id mw4_wu_mtl3_cb_desc(id self, SEL _cmd, id desc)
{
    if (atomic_load_explicit(&g_wu_heap_count, memory_order_acquire) > 0) {
        if (!mw4_wu_attach_residency_set_to_queue(self)) {
            return nil;
        }
    }
    IMP orig = g_wu_orig_mtl3_cb_desc;
    return orig ? ((id (*)(id, SEL, id))orig)(self, _cmd, desc) : nil;
}

/* Caller must hold g_wu_lock and have g_wu_in_hook != 0. */
static id<MTLHeap> mw4_wu_create_shadow_heap_locked(NSUInteger minBytes)
{
    if (!g_wu_dev || !g_wu_residency_set ||
        atomic_load_explicit(&g_wu_disabled, memory_order_acquire)) {
        return nil;
    }
    if (g_wu_shadow_heaps && (int)g_wu_shadow_heaps.count >= g_wu_max_heaps) return nil;

    NSUInteger heapSize = g_wu_heap_base_bytes;
    if (minBytes > heapSize) {
        const NSUInteger gran = 16ULL * 1024ULL * 1024ULL;
        NSUInteger rounded = ((minBytes + gran - 1ULL) / gran) * gran;
        if (rounded > g_wu_heap_max_bytes) rounded = g_wu_heap_max_bytes;
        heapSize = rounded;
    }

    MTLHeapDescriptor *hd = [MTLHeapDescriptor new];
    hd.type = MTLHeapTypeAutomatic;
    hd.size = heapSize;
    hd.storageMode = MTLStorageModePrivate;
    hd.hazardTrackingMode = MTLHazardTrackingModeUntracked;
    id<MTLHeap> h = [g_wu_dev newHeapWithDescriptor:hd];
    if (!h) return nil;

    /* Register and commit strictly on our dedicated Siliconium-owned
     * MTLResidencySet (never mutating or committing D3DMetal's sets).
     * Publish h into g_wu_shadow_heaps ONLY after registration + commit
     * succeed without exception; on failure, roll back and discard h so
     * caller falls back cleanly to original placement. */
    BOOL registered = NO;
    @try {
        [g_wu_residency_set addAllocation:h];
        [g_wu_residency_set commit];
        registered = [g_wu_residency_set containsAllocation:h];
    } @catch (NSException *ex) {
        if (g_wu_log_enabled) {
            fprintf(stderr, "[mw4-rt][water] shadow heap residency commit failed: %s\n",
                    ex.reason ? ex.reason.UTF8String : "exception");
            fflush(stderr);
        }
        registered = NO;
    }
    if (!registered) {
        @try {
            if ([g_wu_residency_set containsAllocation:h]) {
                [g_wu_residency_set removeAllocation:h];
                [g_wu_residency_set commit];
            }
        } @catch (NSException *ex) {
            (void)ex;
        }
        return nil;
    }

    if (!g_wu_shadow_heaps) {
        g_wu_shadow_heaps = [NSMutableArray array];
    }
    [g_wu_shadow_heaps addObject:h];
    int count = (int)g_wu_shadow_heaps.count;
    atomic_store_explicit(&g_wu_heap_count, count, memory_order_release);

    if (g_wu_log_enabled) {
        fprintf(stderr,
                "[mw4-rt][water] created shadow heap #%d/%d (%lu MiB) in dedicated residency set\n",
                count, g_wu_max_heaps, (unsigned long)(heapSize / (1024ULL * 1024ULL)));
        fflush(stderr);
    }
    return h;
}

static id mw4_wu_heap_new_texture_offset(id self, SEL _cmd,
                                         MTLTextureDescriptor *desc,
                                         NSUInteger offset) NS_RETURNS_RETAINED
{
    IMP origOff = g_wu_orig_heap_new_tex_off;
    if (!origOff) return nil;
    if (g_wu_in_hook || !mw4_wu_should_unalias(desc)) {
        return ((mw4_wu_heap_new_tex_off_fn)origOff)(self, _cmd, desc, offset);
    }

    id<MTLHeap> origHeap = (id<MTLHeap>)self;
    if (!origHeap || origHeap.device != g_wu_dev ||
        origHeap.storageMode != MTLStorageModePrivate ||
        origHeap.type != MTLHeapTypePlacement) {
        return ((mw4_wu_heap_new_tex_off_fn)origOff)(self, _cmd, desc, offset);
    }

    BOOL isMsaa = mw4_wu_is_msaa_tex(desc);
    MTLTextureDescriptor *c = [desc copy];
    c.storageMode = MTLStorageModePrivate;
    c.hazardTrackingMode = MTLHazardTrackingModeUntracked;
    c.allowGPUOptimizedContents = isMsaa ? NO : YES;

    MTLSizeAndAlign sa = [g_wu_dev heapTextureSizeAndAlignWithDescriptor:c];
    NSUInteger needed = sa.size + sa.align;
    if (needed == 0 || needed > g_wu_heap_max_bytes) {
        return ((mw4_wu_heap_new_tex_off_fn)origOff)(self, _cmd, desc, offset);
    }

    id<MTLTexture> tex = nil;
    g_wu_in_hook = 1;

    /* Fast path: snapshot existing shadow heaps under os_unfair_lock and
     * allocate outside the lock (MTLHeap allocation is thread-safe). */
    NSArray<id<MTLHeap>> *heaps = nil;
    os_unfair_lock_lock(&g_wu_lock);
    if (g_wu_shadow_heaps && g_wu_shadow_heaps.count > 0) {
        heaps = [g_wu_shadow_heaps copy];
    }
    os_unfair_lock_unlock(&g_wu_lock);

    NSUInteger triedCount = 0;
    if (heaps) {
        triedCount = heaps.count;
        for (id<MTLHeap> sh in heaps) {
            tex = [sh newTextureWithDescriptor:c];
            if (tex) break;
        }
    }

    /* Slow path: serialize shadow-heap growth under os_unfair_lock so
     * concurrent threads enforce g_wu_max_heaps strictly and reuse any
     * shadow heap just created by a peer thread. */
    if (!tex) {
        os_unfair_lock_lock(&g_wu_lock);
        NSUInteger curCount = g_wu_shadow_heaps ? g_wu_shadow_heaps.count : 0;
        for (NSUInteger i = triedCount; i < curCount; i++) {
            id<MTLHeap> sh = g_wu_shadow_heaps[i];
            tex = [sh newTextureWithDescriptor:c];
            if (tex) break;
        }
        if (!tex && (int)curCount < g_wu_max_heaps) {
            id<MTLHeap> sh = mw4_wu_create_shadow_heap_locked(needed);
            if (sh) {
                tex = [sh newTextureWithDescriptor:c];
            }
        }
        os_unfair_lock_unlock(&g_wu_lock);
    }

    g_wu_in_hook = 0;

    if (tex) {
        uint64_t cnt = atomic_fetch_add_explicit(&g_wu_unaliased_count, 1ULL,
                                                 memory_order_relaxed) + 1ULL;
        if (g_wu_log_enabled && (cnt == 1ULL || (cnt % 250ULL) == 0ULL)) {
            fprintf(stderr,
                    "[mw4-rt][water] unaliased #%llu fmt=%lu type=%lu %lux%lu ms=%lu opt=%d\n",
                    (unsigned long long)cnt, (unsigned long)c.pixelFormat,
                    (unsigned long)c.textureType, (unsigned long)c.width,
                    (unsigned long)c.height, (unsigned long)c.sampleCount,
                    (int)c.allowGPUOptimizedContents);
            fflush(stderr);
        }
        return tex;
    }

    uint64_t fb = atomic_fetch_add_explicit(&g_wu_fallback_count, 1ULL,
                                            memory_order_relaxed) + 1ULL;
    if (g_wu_log_enabled && (fb == 1ULL || (fb % 250ULL) == 0ULL)) {
        fprintf(stderr,
                "[mw4-rt][water] cap/OOM fallback #%llu fmt=%lu %lux%lu ms=%lu (heaps=%d/%d)\n",
                (unsigned long long)fb, (unsigned long)desc.pixelFormat,
                (unsigned long)desc.width, (unsigned long)desc.height,
                (unsigned long)desc.sampleCount,
                atomic_load_explicit(&g_wu_heap_count, memory_order_relaxed),
                g_wu_max_heaps);
        fflush(stderr);
    }
    return ((mw4_wu_heap_new_tex_off_fn)origOff)(self, _cmd, desc, offset);
}

static BOOL check_method_sig(Class cls, SEL sel, char retType, unsigned int expectedArgs)
{
    if (!cls || !sel) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    const char *enc = method_getTypeEncoding(m);
    return (enc && enc[0] == retType && method_getNumberOfArguments(m) == expectedArgs);
}

static int swizzle_obj_method_if_present(Class cls, SEL sel, unsigned int expectedArgs,
                                         IMP replacement, IMP *origOut)
{
    if (!cls || !sel || !replacement || !origOut) return 0;
    if (!check_method_sig(cls, sel, '@', expectedArgs)) return 0;
    swizzle_instance_method(cls, sel, replacement, origOut);
    return (*origOut != NULL && verify_installed_imp(cls, sel, replacement)) ? 1 : 0;
}

static void install_mw4_water_unalias(id<MTLDevice> dev, Class mtl4QueueCls)
{
    uint64_t ram_gb = mw4_detect_physical_ram_gb();
    g_wu_mode = mw4_wu_parse_mode(ram_gb);
    g_wu_log_enabled = g_ds_log_enabled || env_is_truthy("MW4_WATER_UNALIAS_LOG");
    if (g_wu_mode == MW4_WATER_UNALIAS_OFF || !dev) {
        g_wu_mode = MW4_WATER_UNALIAS_OFF;
        return;
    }

    g_wu_max_heaps = mw4_wu_default_cap_for_ram_gb(ram_gb);
    const char *cap_env = getenv("MW4_SHADOW_HEAP_CAP");
    if (cap_env && cap_env[0]) {
        char *endp = NULL;
        long cap = strtol(cap_env, &endp, 10);
        if (endp != cap_env && cap >= 1 && cap <= 48) {
            g_wu_max_heaps = (int)cap;
        }
    }

    if (g_wu_mode == MW4_WATER_UNALIAS_MSAA) {
        g_wu_heap_base_bytes = 64ULL * 1024ULL * 1024ULL;
        g_wu_heap_max_bytes = 128ULL * 1024ULL * 1024ULL;
    } else {
        g_wu_heap_base_bytes = 256ULL * 1024ULL * 1024ULL;
        g_wu_heap_max_bytes = 256ULL * 1024ULL * 1024ULL;
    }
    const char *mb_env = getenv("MW4_SHADOW_HEAP_MB");
    if (mb_env && mb_env[0]) {
        char *endp = NULL;
        long mb = strtol(mb_env, &endp, 10);
        if (endp != mb_env && mb >= 4 && mb <= 512) {
            g_wu_heap_base_bytes = (NSUInteger)mb * 1024ULL * 1024ULL;
            g_wu_heap_max_bytes = g_wu_heap_base_bytes;
        }
    }

    @autoreleasepool {
        Class devCls = object_getClass(dev);
        MTLHeapDescriptor *hd = [MTLHeapDescriptor new];
        hd.type = MTLHeapTypePlacement;
        hd.size = 65536;
        hd.storageMode = MTLStorageModePrivate;
        hd.hazardTrackingMode = MTLHazardTrackingModeUntracked;
        id<MTLHeap> probeHeap = [dev newHeapWithDescriptor:hd];
        id<MTLCommandQueue> probeMtl3Q = [dev newCommandQueue];
        if (!probeHeap || !probeMtl3Q) {
            g_wu_mode = MW4_WATER_UNALIAS_OFF;
            return;
        }

        Class heapCls = object_getClass(probeHeap);
        Class mtl3QueueCls = object_getClass(probeMtl3Q);
        BOOL hasMtl4 = (mtl4QueueCls != Nil ||
                        [dev respondsToSelector:sel_registerName("newMTL4CommandQueue")]);

        /* Strict preflight BEFORE installing ANY swizzle:
         * - Heap placement target must exist.
         * - Legacy MTLCommandQueue constructor + all 3 commandBuffer* submission
         *   guards must exist.
         * - If Metal 4 is available on this device, newMTL4CommandQueue + BOTH
         *   commit:count: and commit:count:options: guards MUST exist. */
        SEL selNewMtl4Q = sel_registerName("newMTL4CommandQueue");
        SEL selNewMtl4QDesc = sel_registerName("newMTL4CommandQueueWithDescriptor:error:");
        SEL selMtl4Commit = sel_registerName("commit:count:");
        SEL selMtl4CommitOpts = sel_registerName("commit:count:options:");
        SEL selNewQDesc = sel_registerName("newCommandQueueWithDescriptor:");
        SEL selMtl3CbDesc = sel_registerName("commandBufferWithDescriptor:");

        BOOL hasNewMtl4Desc = hasMtl4 && [dev respondsToSelector:selNewMtl4QDesc];
        BOOL hasNewQMax = [dev respondsToSelector:@selector(newCommandQueueWithMaxCommandBufferCount:)];
        BOOL hasNewQDesc = [dev respondsToSelector:selNewQDesc];

        BOOL preflightOk =
            check_method_sig(heapCls, @selector(newTextureWithDescriptor:offset:), '@', 4) &&
            check_method_sig(devCls, @selector(newCommandQueue), '@', 2) &&
            (!hasNewQMax || check_method_sig(devCls, @selector(newCommandQueueWithMaxCommandBufferCount:), '@', 3)) &&
            (!hasNewQDesc || check_method_sig(devCls, selNewQDesc, '@', 3)) &&
            check_method_sig(mtl3QueueCls, @selector(commandBuffer), '@', 2) &&
            check_method_sig(mtl3QueueCls, @selector(commandBufferWithUnretainedReferences), '@', 2) &&
            check_method_sig(mtl3QueueCls, selMtl3CbDesc, '@', 3);
        if (hasMtl4) {
            preflightOk = preflightOk &&
                (mtl4QueueCls != Nil) &&
                check_method_sig(devCls, selNewMtl4Q, '@', 2) &&
                (!hasNewMtl4Desc || check_method_sig(devCls, selNewMtl4QDesc, '@', 4)) &&
                check_method_sig(mtl4QueueCls, selMtl4Commit, 'v', 4) &&
                check_method_sig(mtl4QueueCls, selMtl4CommitOpts, 'v', 5);
        }
        if (!preflightOk) {
            g_wu_mode = MW4_WATER_UNALIAS_OFF;
            return;
        }

        /* Allocate and commit our dedicated Siliconium-owned MTLResidencySet
         * before installing any swizzle. Fail closed if unavailable. */
        MTLResidencySetDescriptor *rsd = [MTLResidencySetDescriptor new];
        rsd.label = @"com.siliconium.mw4.water_unalias";
        rsd.initialCapacity = (NSUInteger)g_wu_max_heaps;
        NSError *rsErr = nil;
        id<MTLResidencySet> ownRs = [dev newResidencySetWithDescriptor:rsd error:&rsErr];
        if (!ownRs) {
            g_wu_mode = MW4_WATER_UNALIAS_OFF;
            return;
        }
        BOOL initCommitted = NO;
        @try {
            [ownRs commit];
            initCommitted = YES;
        } @catch (NSException *ex) {
            (void)ex;
        }
        if (!initCommitted) {
            g_wu_mode = MW4_WATER_UNALIAS_OFF;
            return;
        }

        g_wu_dev = dev;
        g_wu_residency_set = ownRs;

        int mtl4QOk = 0;
        int mtl4QDescOk = 0;
        int mtl4CommitOk = 0;
        if (hasMtl4) {
            mtl4QOk = swizzle_obj_method_if_present(devCls, selNewMtl4Q, 2,
                                                    (IMP)mw4_wu_new_mtl4_q, &g_wu_orig_new_mtl4_q);
            if (hasNewMtl4Desc) {
                mtl4QDescOk = swizzle_obj_method_if_present(devCls, selNewMtl4QDesc, 4,
                                                            (IMP)mw4_wu_new_mtl4_q_desc,
                                                            &g_wu_orig_new_mtl4_q_desc);
            }
            mtl4CommitOk += swizzle_mtl4_method_if_needed(mtl4QueueCls, selMtl4Commit, 4,
                                                          (IMP)mw4_wu_mtl4_commit_count, NULL,
                                                          &g_wu_orig_mtl4_commit);
            mtl4CommitOk += swizzle_mtl4_method_if_needed(mtl4QueueCls, selMtl4CommitOpts, 5,
                                                          (IMP)mw4_wu_mtl4_commit_count_opts, NULL,
                                                          &g_wu_orig_mtl4_commit_opts);
        }

        int mtl3QOk = swizzle_obj_method_if_present(devCls, @selector(newCommandQueue), 2,
                                                    (IMP)mw4_wu_new_q, &g_wu_orig_new_q);
        int mtl3QMaxOk = hasNewQMax ? swizzle_obj_method_if_present(
            devCls, @selector(newCommandQueueWithMaxCommandBufferCount:), 3,
            (IMP)mw4_wu_new_q_max, &g_wu_orig_new_q_max) : 1;
        int mtl3QDescOk = hasNewQDesc ? swizzle_obj_method_if_present(
            devCls, selNewQDesc, 3, (IMP)mw4_wu_new_q_desc, &g_wu_orig_new_q_desc) : 1;
        int mtl3CbOk = 0;
        mtl3CbOk += swizzle_obj_method_if_present(mtl3QueueCls, @selector(commandBuffer), 2,
                                                  (IMP)mw4_wu_mtl3_cb, &g_wu_orig_mtl3_cb);
        mtl3CbOk += swizzle_obj_method_if_present(mtl3QueueCls,
                                                  @selector(commandBufferWithUnretainedReferences), 2,
                                                  (IMP)mw4_wu_mtl3_cb_unretained,
                                                  &g_wu_orig_mtl3_cb_unretained);
        mtl3CbOk += swizzle_obj_method_if_present(mtl3QueueCls, selMtl3CbDesc, 3,
                                                  (IMP)mw4_wu_mtl3_cb_desc, &g_wu_orig_mtl3_cb_desc);

        /* Post-swizzle IMP verification BEFORE swizzling newTextureWithDescriptor:offset::
         * confirm method_getImplementation(class_getInstanceMethod(cls, sel)) matches
         * our replacement IMP for every installed constructor & submission guard. */
        BOOL guardsComplete =
            (mtl3QOk == 1 && mtl3QMaxOk == 1 && mtl3QDescOk == 1 && mtl3CbOk == 3 &&
             verify_installed_imp(devCls, @selector(newCommandQueue), (IMP)mw4_wu_new_q) &&
             (!hasNewQMax || verify_installed_imp(devCls,
                                                  @selector(newCommandQueueWithMaxCommandBufferCount:),
                                                  (IMP)mw4_wu_new_q_max)) &&
             (!hasNewQDesc || verify_installed_imp(devCls, selNewQDesc, (IMP)mw4_wu_new_q_desc)) &&
             verify_installed_imp(mtl3QueueCls, @selector(commandBuffer), (IMP)mw4_wu_mtl3_cb) &&
             verify_installed_imp(mtl3QueueCls, @selector(commandBufferWithUnretainedReferences),
                                  (IMP)mw4_wu_mtl3_cb_unretained) &&
             verify_installed_imp(mtl3QueueCls, selMtl3CbDesc, (IMP)mw4_wu_mtl3_cb_desc) &&
             (!hasMtl4 ||
              (mtl4QOk == 1 && (!hasNewMtl4Desc || mtl4QDescOk == 1) && mtl4CommitOk == 2 &&
               verify_installed_imp(devCls, selNewMtl4Q, (IMP)mw4_wu_new_mtl4_q) &&
               (!hasNewMtl4Desc || verify_installed_imp(devCls, selNewMtl4QDesc,
                                                        (IMP)mw4_wu_new_mtl4_q_desc)) &&
               verify_installed_imp(mtl4QueueCls, selMtl4Commit, (IMP)mw4_wu_mtl4_commit_count) &&
               verify_installed_imp(mtl4QueueCls, selMtl4CommitOpts,
                                    (IMP)mw4_wu_mtl4_commit_count_opts))));
        if (!guardsComplete) {
            atomic_store_explicit(&g_wu_disabled, 1, memory_order_release);
            g_wu_mode = MW4_WATER_UNALIAS_OFF;
            g_wu_residency_set = nil;
            g_wu_dev = nil;
            return;
        }

        swizzle_instance_method(heapCls, @selector(newTextureWithDescriptor:offset:),
                                (IMP)mw4_wu_heap_new_texture_offset, &g_wu_orig_heap_new_tex_off);

        if (!g_wu_orig_heap_new_tex_off ||
            !verify_installed_imp(heapCls, @selector(newTextureWithDescriptor:offset:),
                                  (IMP)mw4_wu_heap_new_texture_offset)) {
            atomic_store_explicit(&g_wu_disabled, 1, memory_order_release);
            g_wu_mode = MW4_WATER_UNALIAS_OFF;
            g_wu_residency_set = nil;
            g_wu_dev = nil;
            return;
        }

        if (g_wu_log_enabled) {
            fprintf(stderr,
                    "[mw4-rt][water] armed selective MTLHeap unaliasing (mode=%s ram=%lluGB cap=%d heap=%lu-%luMiB dev=%s heapCls=%s mtl4Guards=%d mtl3Guards=%d ownRs=%p)\n",
                    mw4_wu_mode_name(g_wu_mode), (unsigned long long)ram_gb,
                    g_wu_max_heaps,
                    (unsigned long)(g_wu_heap_base_bytes / (1024ULL * 1024ULL)),
                    (unsigned long)(g_wu_heap_max_bytes / (1024ULL * 1024ULL)),
                    class_getName(devCls), class_getName(heapCls),
                    mtl4CommitOk, mtl3CbOk,
                    (__bridge void *)g_wu_residency_set);
            fflush(stderr);
        }
    }
}

__attribute__((constructor))
static void mw4_winemac_console_init(void)
{
    if (env_is_zero("MW4_RUNTIME_GUARD") || env_is_zero("MW4_RUNTIME_ARM64")) return;
    if (!sil_wm_is_console_helper_process()) return;
    sil_winemac_cmdtab_install_console_accessory("mw4-ds", env_is_truthy("MW4_DIRECT_SCANOUT_LOG"));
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
        int mtl4_nil_armed = 0;
        @autoreleasepool {
            id<MTLDevice> mtlDev = MTLCreateSystemDefaultDevice();
            Class mtl4QueueCls = Nil;
            if (mtlDev) {
                SEL selNewQ = sel_registerName("newMTL4CommandQueue");
                if ([mtlDev respondsToSelector:selNewQ]) {
                    id probeQ = ((mw4_new_mtl4_queue_fn)objc_msgSend)(mtlDev, selNewQ);
                    if (probeQ) {
                        mtl4QueueCls = object_getClass(probeQ);
                    }
                }
            }
            mtl4_nil_armed = install_mtl4_residency_nil_guard(mtl4QueueCls);
            install_mw4_water_unalias(mtlDev, mtl4QueueCls);
        }
        sil_winemac_cmdtab_install_displays_dedup("mw4-ds", g_ds_log_enabled);
        sil_winemac_install_cursor_guard("mw4-ds", g_ds_log_enabled);

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        NSOperationQueue *mainQ = [NSOperationQueue mainQueue];

        [nc addObserverForName:NSApplicationDidBecomeActiveNotification
                        object:nil queue:mainQ
                    usingBlock:^(__unused NSNotification *note) {
            if (NSApp && [NSApp isActive]) {
                enforce_direct_scanout_on_main(load_tracked_layer());
                schedule_focus_return_retries_on_main("did-become-active", YES);
            }
        }];
        [nc addObserverForName:NSApplicationWillResignActiveNotification
                        object:nil queue:mainQ
                    usingBlock:^(__unused NSNotification *note) {
            cancel_boot_settle_retries();
            cancel_focus_return_retries_on_main();
            restore_presentation_on_main("will-resign-active");
        }];
        [nc addObserverForName:NSApplicationDidResignActiveNotification
                        object:nil queue:mainQ
                    usingBlock:^(__unused NSNotification *note) {
            cancel_boot_settle_retries();
            cancel_focus_return_retries_on_main();
            restore_presentation_on_main("did-resign-active");
        }];
        [nc addObserverForName:NSApplicationWillTerminateNotification
                        object:nil queue:mainQ
                    usingBlock:^(__unused NSNotification *note) {
            cancel_boot_settle_retries();
            cancel_focus_return_retries_on_main();
            restore_presentation_on_main("will-terminate");
        }];
        [nc addObserverForName:NSWindowWillCloseNotification
                        object:nil queue:nil
                    usingBlock:^(NSNotification *note) {
            if (![NSThread isMainThread]) return;
            NSWindow *closing = [note.object isKindOfClass:[NSWindow class]] ? (NSWindow *)note.object : nil;
            if (closing && handle_window_will_close(closing)) {
                cancel_focus_return_retries_on_main();
                restore_presentation_on_main("window-will-close");
            } else {
                update_presentation_on_main(load_tracked_window());
            }
        }];
        [nc addObserverForName:NSWindowWillMiniaturizeNotification
                        object:nil queue:mainQ
                    usingBlock:^(NSNotification *note) {
            NSWindow *mini = [note.object isKindOfClass:[NSWindow class]] ? (NSWindow *)note.object : nil;
            if (mini && (uintptr_t)(__bridge void *)mini == load_tracked_window_ptr()) {
                cancel_boot_settle_retries();
                cancel_focus_return_retries_on_main();
                restore_presentation_on_main("window-will-miniaturize");
            }
        }];
        [nc addObserverForName:NSWindowDidDeminiaturizeNotification
                        object:nil queue:mainQ
                    usingBlock:^(__unused NSNotification *note) {
            if (NSApp && [NSApp isActive]) {
                enforce_direct_scanout_on_main(load_tracked_layer());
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
            if (note.object && (uintptr_t)(__bridge void *)note.object == load_tracked_window_ptr()) {
                schedule_enforce_on_main(nil);
            }
        }];
        [nc addObserverForName:NSWindowDidChangeScreenNotification
                        object:nil queue:mainQ
                    usingBlock:^(NSNotification *note) {
            if (note.object && (uintptr_t)(__bridge void *)note.object == load_tracked_window_ptr()) {
                schedule_enforce_on_main(nil);
            }
        }];
        [nc addObserverForName:NSApplicationDidChangeScreenParametersNotification
                        object:nil queue:mainQ
                    usingBlock:^(__unused NSNotification *note) {
            schedule_enforce_on_main(nil);
        }];

        fprintf(stderr, "[mw4-rt] armed Direct Scanout guard (SDR 10bit->BGRA8=%d, backing clear, HideDock|HideMenuBar, mtl4-nil-guard=%d, water-unalias=%s)\n",
                g_ds_bgra8_enabled, mtl4_nil_armed, mw4_wu_mode_name(g_wu_mode));
        fflush(stderr);
    });
}
