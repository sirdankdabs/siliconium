/*
 * dx12-direct-scanout-x86_64.m -> libdx12-direct-scanout-x86_64.dylib
 *
 * Clean-room x86_64 Rosetta 2 Direct-to-Display scanout guard for D3D12
 * (Apple GPTK 4 D3DMetal) titles running on Wine 11.0 winemac.so, starting
 * with Modern Warfare 2 Enhanced (iw4sp.exe, iw4mp.exe, iw4x-sp.exe).
 *
 * Root cause proven by live isolation on GPTK 4.0b4 + Rosetta Wine 11.0:
 *   1. Wine 11.0 winemac.so's clearBackingForDirectDisplay skips D3DMetal
 *      because D3DMetal attaches a CAMetalLayer without a WineMetalView
 *      ([content metalView] == nil), leaving WineContentView / NSNextStepFrame
 *      ancestor backing layers with contents, backgroundColor, or
 *      masksToBounds set (WindowServer falls back to Composited).
 *   2. During gameplay and transitions, winemac.so can periodically re-dirty
 *      ancestor backing layers. A lightweight per-frame pointer check in
 *      -[CAMetalLayer nextDrawable] detects re-dirtied layers and schedules a
 *      coalesced disabled-actions CATransaction clear on the main queue.
 *   3. SDR 10-bit -> BGRA8Unorm swapchain promotion:
 *      When !wantsExtendedDynamicRangeContent, promotes RGB10A2Unorm (90) or
 *      BGR10A2Unorm (94) -> BGRA8Unorm (80) so 8-bit SDR displays scan out
 *      directly while D3DMetal selects the matching SDR blit pipeline.
 *      BGRA8Unorm_sRGB (81) and RGBA16Float (115) are never downgraded, and
 *      enabling HDR restores the originally requested 10-bit pixel format.
 *   4. Clean HideDock | HideMenuBar presentation lifecycle:
 *      Applies HideDock | HideMenuBar | DisableCursorLocationAssistance only
 *      while the active borderless fullscreen game window is frontmost, and
 *      restores NSApplicationPresentationDefault on resign-active, miniaturize,
 *      close, and terminate.
 *
 * Universal arm64 no-op slice:
 *   Includes an empty arm64 slice with no constructor or swizzles so
 *   DYLD_INSERT_LIBRARIES passes harmlessly if an arm64 child binary ever
 *   inherits the environment.
 *
 * Opt-outs & diagnostics:
 *   SIL_DIRECT_SCANOUT=0           Master kill switch (0-byte stderr no-op)
 *   MW2E_DIRECT_SCANOUT=0          MW2 Enhanced kill switch
 *   SIL_DIRECT_SCANOUT_BGRA8=0     Disable SDR 10-bit -> BGRA8 promotion
 *   MW2E_DIRECT_SCANOUT_BGRA8=0    MW2 Enhanced SDR promotion opt-out
 *   SIL_MENUBAR_MAINTHREAD_GUARD=0 Disable macOS 27+ NSMenuBar off-main guard
 *   SIL_DIRECT_SCANOUT_LOG=1       Verbose [dx12-ds-x64] diagnostic logging
 *   SIL_DIRECT_SCANOUT_EXE=<csv>   Optional custom exe leaf allowlist (testing)
 */

#if defined(__x86_64__)

#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <crt_externs.h>
#import <math.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <stdatomic.h>
#import <stdbool.h>
#import <stdint.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <strings.h>
#import <time.h>
#import <unistd.h>

/* Exported sentinels for runtime verification tests. */
__attribute__((visibility("default"))) int sil_dx12_direct_scanout_active = 0;
__attribute__((visibility("default"))) int sil_dx12_direct_scanout_x64_active = 0;

static int g_ds_bgra8_enabled = 1;
static int g_ds_log_enabled = 0;

static BOOL g_ds_presentation_applied = NO;
static atomic_int g_ds_enforce_queued = 0;
static atomic_int g_ds_initial_scheduled = 0;
static atomic_int g_ds_window_closing = 0;
static atomic_uint_least32_t g_ds_present_tick = 0;
static atomic_uint_least64_t g_ds_focus_retry_epoch = 0;
static uint64_t g_ds_focus_retry_last_ns = 0;

static os_unfair_lock g_ds_track_lock = OS_UNFAIR_LOCK_INIT;
static __weak CAMetalLayer *g_ds_tracked_layer = nil;
/* Store raw window identity keys (never __weak NSWindow * and never cast back
 * to NSWindow *) so closing/deallocating WineWindows can never trigger
 * libobjc's fatal weak-reference abort. */
static uintptr_t g_ds_tracked_layer_window_ptr = 0;
static uintptr_t g_ds_tracked_window_ptr = 0;
static uintptr_t g_ds_closing_window_ptr = 0;

static IMP g_ds_orig_setPixelFormat = NULL;
static IMP g_ds_orig_setWantsEDR = NULL;
static IMP g_ds_orig_setDrawableSize = NULL;
static IMP g_ds_orig_nextDrawable = NULL;

static const void *kDX12X64RequestedPixelFormatKey = &kDX12X64RequestedPixelFormatKey;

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

static const char *path_leaf(const char *s)
{
    const char *leaf = s;
    for (const char *p = s; *p; p++) {
        if (*p == '/' || *p == '\\') leaf = p + 1;
    }
    return leaf;
}

static int is_disallowed_helper(const char *arg)
{
    const char *leaf = path_leaf(arg);
    static const char *const kHelpers[] = {
        "wineserver",
        "wineboot.exe",
        "wineboot",
        "conhost.exe",
        "conhost",
        "services.exe",
        "winedevice.exe",
        "winedevice-ec.exe",
        "regedit.exe",
        "regedit",
        "regsvr32.exe",
        "regsvr32",
        "reg.exe",
        "reg",
        "sc.exe",
        "cmd.exe",
        "cmd",
        "start.exe",
        "start",
        "rundll32.exe",
        "rundll32",
        "explorer.exe",
        "rpcss.exe",
        "rpcss",
        "plugplay.exe",
        "plugplay",
        "svchost.exe",
        "svchost",
        "tasklist.exe",
        "tasklist",
        "winedbg.exe",
        "winedbg",
        "msiexec.exe",
        "msiexec",
        "winecfg.exe",
        "winecfg",
        "winepath.exe",
        "winepath",
        "winemenubuilder.exe",
        "winemenubuilder",
        "tabtip.exe",
        "tabtip",
        "WerFault.exe",
        "WerFault",
        "CrashHandler.exe",
        "CrashHandler",
        "dialog-guard.exe",
        "pad-mapper.exe",
        "iw-pad.exe",
        "iw6-restore.exe",
        "miles-waveout.exe",
        "Steam.exe",
        "steamwebhelper.exe",
        "steamerrorreporter.exe",
        "steamservice.exe",
    };
    for (size_t i = 0; i < sizeof(kHelpers) / sizeof(kHelpers[0]); i++) {
        if (strcasecmp(leaf, kHelpers[i]) == 0) return 1;
    }
    return 0;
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
        if (len > 0 && strlen(leaf) == len && strncasecmp(leaf, start, len) == 0) {
            return 1;
        }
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
    const char *custom_exe = getenv("SIL_DIRECT_SCANOUT_EXE");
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
            if (strcasecmp(leaf, "iw4sp.exe") == 0 ||
                strcasecmp(leaf, "iw4mp.exe") == 0 ||
                strcasecmp(leaf, "iw4x-sp.exe") == 0) {
                matched_leaf = leaf;
            }
        }
    }
    return matched_leaf;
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
        } else if (new_large) {
            g_ds_tracked_layer = layer;
            g_ds_tracked_layer_window_ptr = 0;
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
    if (!ptr || !NSApp) return nil;
    if (ptr == load_closing_window_ptr()) return nil;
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
    atomic_store_explicit(&g_ds_window_closing, 1, memory_order_release);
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
        atomic_store(&g_ds_initial_scheduled, 0);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        os_unfair_lock_lock(&g_ds_track_lock);
        if (g_ds_closing_window_ptr == ptr) g_ds_closing_window_ptr = 0;
        os_unfair_lock_unlock(&g_ds_track_lock);
        atomic_store_explicit(&g_ds_window_closing, 0, memory_order_release);
    });
    return (matchedWindow || clearLayer);
}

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
        fprintf(stderr, "[dx12-ds-x64] restored NSApplicationPresentationDefault (%s)\n", reason);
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
                fprintf(stderr, "[dx12-ds-x64] set presentationOptions=0x%lx\n", (unsigned long)opts);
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
    }
}

static BOOL layer_needs_backing_clear(CAMetalLayer *layer)
{
    if (!layer) return NO;
    if (!layer.opaque || layer.backgroundColor != NULL || layer.masksToBounds) return YES;
    if (g_ds_bgra8_enabled &&
        !layer.wantsExtendedDynamicRangeContent &&
        is_promotable_sdr_pixel_format(layer.pixelFormat)) {
        return YES;
    }
    CALayer *cur = layer.superlayer;
    for (int depth = 0; cur && depth < 6; depth++) {
        if (cur.contents != nil || cur.backgroundColor != NULL || cur.masksToBounds) return YES;
        cur = cur.superlayer;
    }
    return NO;
}

static void enforce_direct_scanout_on_main(CAMetalLayer *layer)
{
    if (!layer) layer = load_tracked_layer();
    NSWindow *confirmedWin = confirmed_window_for_metal_layer(layer);
    if (confirmedWin) {
        store_tracked_window(confirmedWin);
        store_tracked_layer_owner(layer, confirmedWin);
    }

    if (layer && g_ds_bgra8_enabled &&
        !layer.wantsExtendedDynamicRangeContent &&
        is_promotable_sdr_pixel_format(layer.pixelFormat)) {
        MTLPixelFormat curPf = layer.pixelFormat;
        objc_setAssociatedObject(layer, kDX12X64RequestedPixelFormatKey,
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
                fprintf(stderr, "[dx12-ds-x64] focus-return re-enforce +%lldms (%s)\n",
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
        fprintf(stderr, "[dx12-ds-x64] %s\n", reason);
        fflush(stderr);
    }
    schedule_enforce_on_main(nil);
    schedule_focus_return_retries_on_main(reason, NO);
}

static void dx12_ds_x64_setPixelFormat(id self, SEL _cmd, MTLPixelFormat pf)
{
    if (![self isKindOfClass:[CAMetalLayer class]]) {
        ((void (*)(id, SEL, MTLPixelFormat))g_ds_orig_setPixelFormat)(self, _cmd, pf);
        return;
    }
    CAMetalLayer *layer = (CAMetalLayer *)self;
    track_metal_layer(layer, NO);
    objc_setAssociatedObject(layer, kDX12X64RequestedPixelFormatKey, @(pf),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    MTLPixelFormat effective = pf;
    if (g_ds_bgra8_enabled &&
        !layer.wantsExtendedDynamicRangeContent &&
        is_promotable_sdr_pixel_format(pf)) {
        effective = MTLPixelFormatBGRA8Unorm;
    }
    if (g_ds_log_enabled && effective != pf) {
        fprintf(stderr, "[dx12-ds-x64] promoted SDR CAMetalLayer pixelFormat %lu -> %lu (BGRA8Unorm)\n",
                (unsigned long)pf, (unsigned long)effective);
        fflush(stderr);
    }
    ((void (*)(id, SEL, MTLPixelFormat))g_ds_orig_setPixelFormat)(self, _cmd, effective);
}

static void dx12_ds_x64_setWantsEDR(id self, SEL _cmd, BOOL edr)
{
    if (![self isKindOfClass:[CAMetalLayer class]]) {
        ((void (*)(id, SEL, BOOL))g_ds_orig_setWantsEDR)(self, _cmd, edr);
        return;
    }
    CAMetalLayer *layer = (CAMetalLayer *)self;
    track_metal_layer(layer, NO);
    ((void (*)(id, SEL, BOOL))g_ds_orig_setWantsEDR)(self, _cmd, edr);

    if (!g_ds_bgra8_enabled) return;
    NSNumber *reqObj = objc_getAssociatedObject(layer, kDX12X64RequestedPixelFormatKey);
    if (!reqObj) return;
    MTLPixelFormat req = (MTLPixelFormat)reqObj.unsignedIntegerValue;
    if (edr && is_promotable_sdr_pixel_format(req) &&
        layer.pixelFormat == MTLPixelFormatBGRA8Unorm) {
        if (g_ds_log_enabled) {
            fprintf(stderr, "[dx12-ds-x64] HDR enabled: restoring CAMetalLayer pixelFormat -> %lu\n",
                    (unsigned long)req);
            fflush(stderr);
        }
        ((void (*)(id, SEL, MTLPixelFormat))g_ds_orig_setPixelFormat)(
            layer, @selector(setPixelFormat:), req);
    } else if (!edr && is_promotable_sdr_pixel_format(req) &&
               layer.pixelFormat != MTLPixelFormatBGRA8Unorm) {
        if (g_ds_log_enabled) {
            fprintf(stderr, "[dx12-ds-x64] SDR active: promoting CAMetalLayer pixelFormat -> %lu (BGRA8Unorm)\n",
                    (unsigned long)MTLPixelFormatBGRA8Unorm);
            fflush(stderr);
        }
        ((void (*)(id, SEL, MTLPixelFormat))g_ds_orig_setPixelFormat)(
            layer, @selector(setPixelFormat:), MTLPixelFormatBGRA8Unorm);
    }
}

static void dx12_ds_x64_setDrawableSize(id self, SEL _cmd, CGSize size)
{
    ((void (*)(id, SEL, CGSize))g_ds_orig_setDrawableSize)(self, _cmd, size);
    if (![self isKindOfClass:[CAMetalLayer class]]) return;
    if (size.width <= 0.0 || size.height <= 0.0) return;
    CAMetalLayer *layer = (CAMetalLayer *)self;
    track_metal_layer(layer, YES);
    schedule_enforce_on_main(nil);
}

static id dx12_ds_x64_nextDrawable(id self, SEL _cmd)
{
    if (![self isKindOfClass:[CAMetalLayer class]]) {
        return ((id (*)(id, SEL))g_ds_orig_nextDrawable)(self, _cmd);
    }
    CAMetalLayer *layer = (CAMetalLayer *)self;
    if (!atomic_exchange(&g_ds_initial_scheduled, 1)) {
        track_metal_layer(layer, YES);
        schedule_enforce_on_main(layer);
        const int64_t delays_ms[3] = { 250, 1500, 5000 };
        for (int i = 0; i < 3; i++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delays_ms[i] * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), ^{
                enforce_direct_scanout_on_main(load_tracked_layer());
            });
        }
    } else if (!atomic_load_explicit(&g_ds_window_closing, memory_order_acquire)) {
        uint32_t tick = atomic_fetch_add_explicit(&g_ds_present_tick, 1U, memory_order_relaxed);
        /* Fast O(1) check catches mid-game winemac backing re-dirtying immediately. */
        if ((tick & 63U) == 0U || layer_needs_backing_clear(layer)) {
            track_metal_layer(layer, YES);
            schedule_enforce_on_main(nil);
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
    if (!class_addMethod(cls, sel, replacement, method_getTypeEncoding(m))) {
        *origOut = method_setImplementation(m, replacement);
    }
}

/* macOS 27.3 AppKit workaround: bounce off-main-thread NSMenuBarAgent updates
 * back to the main queue (fail-closed; opt-out SIL_MENUBAR_MAINTHREAD_GUARD=0). */
static IMP g_ds_orig_menu_push_items = NULL;
static IMP g_ds_orig_menubar_did_layout = NULL;
static _Atomic int g_ds_menubar_bounce_logged = 0;

static void dx12_ds_x64_menu_push_items(id self, SEL _cmd)
{
    IMP orig = g_ds_orig_menu_push_items;
    if (!orig) return;
    if (![NSThread isMainThread]) {
        if (!atomic_exchange(&g_ds_menubar_bounce_logged, 1) && g_ds_log_enabled) {
            fprintf(stderr, "[dx12-ds-x64] bounced off-main-thread AppKit MenuBar update to main queue\n");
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

static void dx12_ds_x64_menubar_did_layout(id self, SEL _cmd)
{
    IMP orig = g_ds_orig_menubar_did_layout;
    if (!orig) return;
    if (![NSThread isMainThread]) {
        if (!atomic_exchange(&g_ds_menubar_bounce_logged, 1) && g_ds_log_enabled) {
            fprintf(stderr, "[dx12-ds-x64] bounced off-main-thread AppKit MenuBar update to main queue\n");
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
                                  (IMP)dx12_ds_x64_menu_push_items, &g_ds_orig_menu_push_items);
    swizzle_void_noarg_if_present("NSMenuBarImpl", "viewDidLayout",
                                  (IMP)dx12_ds_x64_menubar_did_layout, &g_ds_orig_menubar_did_layout);
}

__attribute__((constructor))
static void dx12_direct_scanout_x64_init(void)
{
    static atomic_int g_ds_init_once = 0;
    if (atomic_exchange_explicit(&g_ds_init_once, 1, memory_order_acq_rel) != 0) return;

    if (env_is_zero("SIL_DIRECT_SCANOUT") || env_is_zero("MW2E_DIRECT_SCANOUT")) return;

    const char *matched_leaf = find_matched_leaf();
    if (!matched_leaf) return;

    g_ds_bgra8_enabled = !(env_is_zero("SIL_DIRECT_SCANOUT_BGRA8") ||
                           env_is_zero("MW2E_DIRECT_SCANOUT_BGRA8"));
    g_ds_log_enabled = env_is_truthy("SIL_DIRECT_SCANOUT_LOG") ||
                       env_is_truthy("MW2E_DIRECT_SCANOUT_LOG");

    Class metalCls = [CAMetalLayer class];
    swizzle_instance_method(metalCls, @selector(setPixelFormat:),
                            (IMP)dx12_ds_x64_setPixelFormat, &g_ds_orig_setPixelFormat);
    swizzle_instance_method(metalCls, @selector(setWantsExtendedDynamicRangeContent:),
                            (IMP)dx12_ds_x64_setWantsEDR, &g_ds_orig_setWantsEDR);
    swizzle_instance_method(metalCls, @selector(setDrawableSize:),
                            (IMP)dx12_ds_x64_setDrawableSize, &g_ds_orig_setDrawableSize);
    swizzle_instance_method(metalCls, @selector(nextDrawable),
                            (IMP)dx12_ds_x64_nextDrawable, &g_ds_orig_nextDrawable);
    install_menubar_main_thread_guard();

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

    sil_dx12_direct_scanout_active = 1;
    sil_dx12_direct_scanout_x64_active = 1;
    char pid_buf[32];
    snprintf(pid_buf, sizeof(pid_buf), "%ld", (long)getpid());
    const char *prev_pid = getenv("SIL_DS_X64_ARMED_PID");
    int already_logged_pid = (prev_pid && strcmp(prev_pid, pid_buf) == 0);
    setenv("SIL_DS_X64_ARMED_PID", pid_buf, 1);
    if (!already_logged_pid) {
        fprintf(stderr, "[dx12-ds-x64] armed Direct Scanout guard for %s (SDR 10bit->BGRA8=%d, backing clear, HideDock|HideMenuBar)\n",
                matched_leaf, g_ds_bgra8_enabled);
        fflush(stderr);
    }
}

#else

/* Empty arm64 slice so DYLD_INSERT_LIBRARIES passes harmlessly through any
 * arm64 child binary without dyld architecture mismatch. */
__attribute__((visibility("default"))) int sil_dx12_direct_scanout_active = 0;
__attribute__((visibility("default"))) int sil_dx12_direct_scanout_x64_active = 0;

#endif
