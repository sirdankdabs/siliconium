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
#import <os/lock.h>
#import <stdatomic.h>
#import <stdbool.h>
#import <stdint.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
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

        fprintf(stderr, "[mw4-rt] armed Direct Scanout guard (SDR 10bit->BGRA8=%d, backing clear, HideDock|HideMenuBar)\n",
                g_ds_bgra8_enabled);
        fflush(stderr);
    });
}
