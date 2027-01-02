/*
 * dx12-direct-scanout-arm64.m -> libdx12-direct-scanout-arm64.dylib
 *
 * Universal ARM64 CrossArchitecture Direct-to-Display scanout guard for all
 * DX12 Call of Duty titles running on GPTK 4 + CrossArch winemac.so:
 *   - Black Ops 6            (sp24-cod.exe)
 *   - Black Ops 7            (cod25-cod.exe)
 *   - Black Ops: Cold War    (BlackOpsColdWar.exe)
 *   - Modern Warfare (2019)  (ModernWarfare.exe)
 *   - IW8-Mod / Warzone      (ModernWarfare.exe)
 *   - Modern Warfare III     (cod23-cod.exe, sp23-cod.exe, cod.exe via opt-in)
 *   - Modern Warfare 4       (sp26-cod.exe - yields cleanly when
 *                             libmw4-runtime-arm64.dylib already armed it)
 *
 * Root cause proven by 2x2 live isolation on GPTK 4.0b4 + D3D12 (Metal 4):
 *   1. SDR 10-bit -> 8-bit BGRA8Unorm swapchain format promotion:
 *      When !wantsExtendedDynamicRangeContent, promotes RGB10A2Unorm (90) or
 *      BGR10A2Unorm (94) -> BGRA8Unorm (80) so 8-bit sRGB displays can scan out
 *      directly while D3DMetal's PresentMTL4/MTL3 dynamically selects
 *      GetBlitPipeline(BGRA8Unorm) with exact SDR gamma. BGRA8Unorm_sRGB (81)
 *      is NEVER downgraded so Metal ROP hardware linear->sRGB gamma encoding is
 *      preserved. HDR layers (wantsExtendedDynamicRangeContent == YES) and
 *      RGBA16Float (115) are never downgraded, and enabling HDR restores the
 *      requested 10-bit format automatically.
 *   2. Borderless fullscreen backing-layer clearing:
 *      Clears WineContentView / NSNextStepFrame ancestor backing layers
 *      (contents = nil, backgroundColor = NULL, masksToBounds = NO) on active
 *      full-display borderless game windows (supporting notched MacBook
 *      safeAreaInsets; never touching titled or small/dialog windows).
 *   3. Clean HideDock | HideMenuBar presentation lifecycle:
 *      Applies HideDock | HideMenuBar | DisableCursorLocationAssistance only
 *      while the borderless fullscreen game window is active, restoring
 *      NSApplicationPresentationDefault on resign-active, miniaturize, close,
 *      and terminate.
 *
 *   4. Metal 4 command queue residency set nil-guard (macOS 26/27):
 *      Guards IOGPUMetal4CommandQueue (and live concrete MTL4CommandQueue)
 *      addResidencySet: / addResidencySets:count: (and remove variants)
 *      against nil residency sets during PresentMTL4 display / Cmd+Tab /
 *      clamshell transitions. Clean no-op on macOS 15 without Metal 4.
 *
 * Opt-outs:
 *   SIL_DIRECT_SCANOUT=0           Master kill switch (0-byte stderr no-op)
 *   <TITLE>_DIRECT_SCANOUT=0       Per-title kill switch (BO6, BO7, COLDWAR,
 *                                  MW19, IW8MOD, MWIII, MW4)
 *   SIL_DIRECT_SCANOUT_BGRA8=0     Disable SDR 10-bit -> BGRA8 promotion
 *   <TITLE>_DIRECT_SCANOUT_BGRA8=0 Per-title SDR promotion opt-out
 *   SIL_DX12_FG_FOCUS_RECOVERY=0   Disable MetalFX focus-return history reset
 *   SIL_MTL4_RESIDENCY_NIL_GUARD=0 Disable Metal 4 nil residencySet guard
 *   SIL_DIRECT_SCANOUT_LOG=1       Verbose [dx12-ds] diagnostic logging
 *   MWIII_DIRECT_SCANOUT_DEBUG=1   MWIII verbose [dx12-ds] diagnostic logging
 *   SIL_DIRECT_SCANOUT_EXE=<csv>   Optional custom exe leaf allowlist (testing)
 */

#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <crt_externs.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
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
#import <time.h>
#import <unistd.h>

#import "dx12-winemac-cmdtab-arm64.h"

/* Exported sentinels for sibling shims and runtime verification tests. */
int sil_dx12_direct_scanout_active = 0;
_Atomic uint64_t sil_ds_focus_return_gen = 0;

static int g_ds_bgra8_enabled = 1;
static int g_ds_fg_recovery_enabled = 1;
static int g_ds_log_enabled = 0;

static BOOL g_ds_presentation_applied = NO;
static atomic_int g_ds_enforce_queued = 0;
static atomic_int g_ds_initial_scheduled = 0;
static atomic_uint_least64_t g_ds_focus_retry_epoch = 0;
static uint64_t g_ds_focus_retry_last_ns = 0;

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

/* Lazy MetalFX Frame Interpolator focus-return history reset (fail-closed). */
static os_unfair_lock g_ds_mfx_lock = OS_UNFAIR_LOCK_INIT;
static atomic_int g_ds_mfx_image_seen = 0;
static atomic_int g_ds_mfx_swizzle_done = 0;
static atomic_int g_ds_mfx_attempts = 0;
static atomic_uint g_ds_mfx_reset_frames = 0;
static IMP g_ds_orig_m4fx_encode = NULL;
static IMP g_ds_orig_mfx_encode = NULL;
static BOOL g_ds_m4fx_has_dt = NO;
static BOOL g_ds_mfx_has_dt = NO;
static SEL g_sel_mfx_set_should_reset = NULL;
static SEL g_sel_mfx_delta_time = NULL;
static SEL g_sel_mfx_set_delta_time = NULL;

static const void *kDX12RequestedPixelFormatKey = &kDX12RequestedPixelFormatKey;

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
        "codCrashHandler.exe",
        "sp22-codCrashHandler.exe",
        "CrashLogsGenerator.exe",
        "bootstrapper.exe",
        "bootstrapperCrashHandler.exe",
        "CrashHandler.exe",
        "CrashHandler",
        "ReportCodBug.exe",
        "ReportCodBug",
        "KronosLauncher.exe",
        "T9ModManager.exe",
        "mw19-settings-guard.exe",
        "MW4DialogueKeys.exe",
        "MW4DialogueKeys",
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
            if (strcasecmp(leaf, "sp24-cod.exe") == 0 ||
                strcasecmp(leaf, "cod25-cod.exe") == 0 ||
                strcasecmp(leaf, "cod22-cod.exe") == 0 ||
                strcasecmp(leaf, "sp22-cod.exe") == 0 ||
                strcasecmp(leaf, "cod23-cod.exe") == 0 ||
                strcasecmp(leaf, "sp23-cod.exe") == 0 ||
                strcasecmp(leaf, "BlackOpsColdWar.exe") == 0 ||
                strcasecmp(leaf, "ModernWarfare.exe") == 0 ||
                strcasecmp(leaf, "sp26-cod.exe") == 0) {
                matched_leaf = leaf;
            }
        }
    }
    return matched_leaf;
}

static int is_iw8x_app(void)
{
    const char *app = getenv("SIL_REFLEX_APP");
    return (app && strcasecmp(app, "iw8x") == 0) ? 1 : 0;
}

static int is_iw8mod_app(void)
{
    const char *app = getenv("SIL_REFLEX_APP");
    if (app && app[0]) {
        if (strcasecmp(app, "iw8mod") == 0) return 1;
        if (strcasecmp(app, "mw19") == 0 || strcasecmp(app, "iw8x") == 0) return 0;
    }
    const char *abi = getenv("SIL_IW8_CA_ABI");
    if (abi && (strcasecmp(abi, "wz144") == 0 || strcasecmp(abi, "wz138") == 0)) return 1;
    if (abi && strcasecmp(abi, "mw167") == 0) return 0;
    return 0;
}

static int is_mwii_leaf(const char *leaf)
{
    if (!leaf) return 0;
    if (strcasecmp(leaf, "cod22-cod.exe") == 0 ||
        strcasecmp(leaf, "sp22-cod.exe") == 0) {
        return 1;
    }
    if (strcasecmp(leaf, "cod.exe") == 0) {
        const char *app = getenv("SIL_REFLEX_APP");
        if (app && app[0] && strncasecmp(app, "mwiii", 5) != 0 &&
            (strcasecmp(app, "mwii") == 0 ||
             strncasecmp(app, "mwii-", 5) == 0 ||
             strncasecmp(app, "mwii_", 5) == 0)) {
            return 1;
        }
    }
    return 0;
}

static int is_mwiii_leaf(const char *leaf)
{
    if (!leaf) return 0;
    if (strcasecmp(leaf, "cod23-cod.exe") == 0 ||
        strcasecmp(leaf, "sp23-cod.exe") == 0) {
        return 1;
    }
    if (strcasecmp(leaf, "cod.exe") == 0) {
        const char *app = getenv("SIL_REFLEX_APP");
        if (!app || !app[0] || strncasecmp(app, "mwiii", 5) == 0) {
            return 1;
        }
    }
    return 0;
}

static int is_title_opted_out(const char *leaf, int is_iw8)
{
    if (!leaf) return 1;
    if (strcasecmp(leaf, "sp24-cod.exe") == 0) return env_is_zero("BO6_DIRECT_SCANOUT");
    if (strcasecmp(leaf, "cod25-cod.exe") == 0) return env_is_zero("BO7_DIRECT_SCANOUT");
    if (strcasecmp(leaf, "BlackOpsColdWar.exe") == 0) return env_is_zero("COLDWAR_DIRECT_SCANOUT");
    if (is_mwii_leaf(leaf)) return env_is_zero("MWII_DIRECT_SCANOUT");
    if (is_mwiii_leaf(leaf)) return env_is_zero("MWIII_DIRECT_SCANOUT");
    if (strcasecmp(leaf, "sp26-cod.exe") == 0) {
        return env_is_zero("MW4_DIRECT_SCANOUT") || env_is_zero("MW4_RUNTIME_GUARD");
    }
    if (strcasecmp(leaf, "game_dx12_ship_replay.exe") == 0) {
        return env_is_zero("IW8X_DIRECT_SCANOUT");
    }
    if (strcasecmp(leaf, "ModernWarfare.exe") == 0) {
        if (is_iw8x_app()) {
            return env_is_zero("IW8X_DIRECT_SCANOUT");
        }
        if (is_iw8) {
            return env_is_zero("IW8MOD_DIRECT_SCANOUT") || env_is_zero("MW19_DIRECT_SCANOUT");
        }
        return env_is_zero("MW19_DIRECT_SCANOUT");
    }
    return 0;
}

static int is_bgra8_opted_out(const char *leaf, int is_iw8)
{
    if (env_is_zero("SIL_DIRECT_SCANOUT_BGRA8")) return 1;
    if (!leaf) return 0;
    if (strcasecmp(leaf, "sp24-cod.exe") == 0) return env_is_zero("BO6_DIRECT_SCANOUT_BGRA8");
    if (strcasecmp(leaf, "cod25-cod.exe") == 0) return env_is_zero("BO7_DIRECT_SCANOUT_BGRA8");
    if (strcasecmp(leaf, "BlackOpsColdWar.exe") == 0) return env_is_zero("COLDWAR_DIRECT_SCANOUT_BGRA8");
    if (is_mwii_leaf(leaf)) return env_is_zero("MWII_DIRECT_SCANOUT_BGRA8");
    if (is_mwiii_leaf(leaf)) return env_is_zero("MWIII_DIRECT_SCANOUT_BGRA8");
    if (strcasecmp(leaf, "sp26-cod.exe") == 0) return env_is_zero("MW4_DIRECT_SCANOUT_BGRA8");
    if (strcasecmp(leaf, "game_dx12_ship_replay.exe") == 0) {
        return env_is_zero("IW8X_DIRECT_SCANOUT_BGRA8");
    }
    if (strcasecmp(leaf, "ModernWarfare.exe") == 0) {
        if (is_iw8x_app()) {
            return env_is_zero("IW8X_DIRECT_SCANOUT_BGRA8");
        }
        if (is_iw8) {
            return env_is_zero("IW8MOD_DIRECT_SCANOUT_BGRA8") || env_is_zero("MW19_DIRECT_SCANOUT_BGRA8");
        }
        return env_is_zero("MW19_DIRECT_SCANOUT_BGRA8");
    }
    return 0;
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
            /* Already tracking a >=640x400 fullscreen game layer: never let a
             * small splash/overlay or unsized layer clobber it. */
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
        fprintf(stderr, "[dx12-ds] restored NSApplicationPresentationDefault (%s)\n", reason);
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
                fprintf(stderr, "[dx12-ds] set presentationOptions=0x%lx\n", (unsigned long)opts);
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
        objc_setAssociatedObject(layer, kDX12RequestedPixelFormatKey,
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
    /* Post-Cmd+Tab Direct Scanout recovery schedule: {0, 250, 750, 1500, 3000} ms.
     * Outlasts MetalFX FG 100 ms drain + post-drain Present1 + macOS 27.3
     * MenuBarAgent push + winemac.so updateLayer/checkTransparency re-dirtying.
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
                fprintf(stderr, "[dx12-ds] focus-return re-enforce +%lldms (%s)\n",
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
        fprintf(stderr, "[dx12-ds] %s\n", reason);
        fflush(stderr);
    }
    schedule_enforce_on_main(nil);
    schedule_focus_return_retries_on_main(reason, NO);
}

static void apply_mfx_focus_reset_if_needed(id self, BOOL has_dt, const char *cls_label)
{
    uint32_t rem = atomic_load_explicit(&g_ds_mfx_reset_frames, memory_order_acquire);
    while (rem > 0U) {
        if (atomic_compare_exchange_weak_explicit(&g_ds_mfx_reset_frames, &rem, rem - 1U,
                                                  memory_order_acq_rel, memory_order_acquire)) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(self, g_sel_mfx_set_should_reset, YES);
            float dt_val = -1.0f;
            if (has_dt && g_sel_mfx_delta_time && g_sel_mfx_set_delta_time) {
                dt_val = ((float (*)(id, SEL))objc_msgSend)(self, g_sel_mfx_delta_time);
                if (!(dt_val > 0.0f && dt_val <= 0.1f)) {
                    ((void (*)(id, SEL, float))objc_msgSend)(self, g_sel_mfx_set_delta_time, 1.0f / 60.0f);
                }
            }
            if (g_ds_log_enabled) {
                fprintf(stderr, "[dx12-ds] MetalFX focus-return reset history (%s, rem=%u, dt=%.4f)\n",
                        cls_label, (unsigned)(rem - 1U), (double)dt_val);
                fflush(stderr);
            }
            break;
        }
    }
}

static void dx12_ds_m4fx_encode(id self, SEL _cmd, id cmdBuf)
{
    apply_mfx_focus_reset_if_needed(self, g_ds_m4fx_has_dt, "M4FX");
    ((void (*)(id, SEL, id))g_ds_orig_m4fx_encode)(self, _cmd, cmdBuf);
}

static void dx12_ds_mfx_encode(id self, SEL _cmd, id cmdBuf)
{
    apply_mfx_focus_reset_if_needed(self, g_ds_mfx_has_dt, "MFX");
    ((void (*)(id, SEL, id))g_ds_orig_mfx_encode)(self, _cmd, cmdBuf);
}

static void try_swizzle_one_metalfx_class(const char *cls_name, IMP replacement,
                                          IMP *orig_out, BOOL *has_dt_out)
{
    if (*orig_out != NULL) return;
    Class cls = objc_getClass(cls_name);
    if (!cls) return;

    SEL sel_enc = sel_registerName("encodeToCommandBuffer:");
    SEL sel_reset = sel_registerName("setShouldResetHistory:");
    if (![cls instancesRespondToSelector:sel_reset]) return;

    Method m_enc = class_getInstanceMethod(cls, sel_enc);
    Method m_reset = class_getInstanceMethod(cls, sel_reset);
    if (!m_enc || !m_reset) return;
    if (method_getNumberOfArguments(m_enc) != 3 || method_getNumberOfArguments(m_reset) != 3) return;
    const char *enc_types = method_getTypeEncoding(m_enc);
    const char *rst_types = method_getTypeEncoding(m_reset);
    if (!enc_types || enc_types[0] != 'v' || !rst_types || rst_types[0] != 'v') return;

    g_sel_mfx_set_should_reset = sel_reset;

    SEL sel_dt = sel_registerName("deltaTime");
    SEL sel_set_dt = sel_registerName("setDeltaTime:");
    Method m_dt = class_getInstanceMethod(cls, sel_dt);
    Method m_set_dt = class_getInstanceMethod(cls, sel_set_dt);
    if (m_dt && m_set_dt &&
        method_getNumberOfArguments(m_dt) == 2 &&
        method_getNumberOfArguments(m_set_dt) == 3) {
        const char *dt_t = method_getTypeEncoding(m_dt);
        const char *sdt_t = method_getTypeEncoding(m_set_dt);
        if (dt_t && dt_t[0] == 'f' && sdt_t && sdt_t[0] == 'v') {
            g_sel_mfx_delta_time = sel_dt;
            g_sel_mfx_set_delta_time = sel_set_dt;
            *has_dt_out = YES;
        }
    }

    IMP orig = method_getImplementation(m_enc);
    if (!orig || orig == replacement) return;
    *orig_out = orig;
    atomic_thread_fence(memory_order_release);
    if (!class_addMethod(cls, sel_enc, replacement, enc_types)) {
        *orig_out = method_setImplementation(m_enc, replacement);
    }
    if (g_ds_log_enabled) {
        fprintf(stderr, "[dx12-ds] armed MetalFX focus-return history reset on %s\n", cls_name);
        fflush(stderr);
    }
}

static void try_swizzle_metalfx_interpolators(void)
{
    if (!g_ds_fg_recovery_enabled) return;
    if (atomic_load_explicit(&g_ds_mfx_swizzle_done, memory_order_acquire)) return;
    os_unfair_lock_lock(&g_ds_mfx_lock);
    if (!atomic_load_explicit(&g_ds_mfx_swizzle_done, memory_order_relaxed)) {
        try_swizzle_one_metalfx_class("_M4FXFrameInterpolatorEffect",
                                      (IMP)dx12_ds_m4fx_encode,
                                      &g_ds_orig_m4fx_encode,
                                      &g_ds_m4fx_has_dt);
        try_swizzle_one_metalfx_class("_MFXFrameInterpolatorEffect",
                                      (IMP)dx12_ds_mfx_encode,
                                      &g_ds_orig_mfx_encode,
                                      &g_ds_mfx_has_dt);
        if (g_ds_orig_m4fx_encode != NULL || g_ds_orig_mfx_encode != NULL) {
            atomic_store_explicit(&g_ds_mfx_swizzle_done, 1, memory_order_release);
        } else if (atomic_load_explicit(&g_ds_mfx_image_seen, memory_order_acquire)) {
            if (atomic_fetch_add_explicit(&g_ds_mfx_attempts, 1, memory_order_relaxed) >= 4) {
                /* Fail closed silently on macOS builds without these private classes. */
                atomic_store_explicit(&g_ds_mfx_swizzle_done, 1, memory_order_release);
            }
        }
    }
    os_unfair_lock_unlock(&g_ds_mfx_lock);
}

static void on_dyld_image_added_ds(const struct mach_header *mh, intptr_t slide)
{
    (void)slide;
    if (!mh || !g_ds_fg_recovery_enabled) return;
    if (atomic_load_explicit(&g_ds_mfx_swizzle_done, memory_order_acquire)) return;
    Dl_info dli;
    if (!dladdr(mh, &dli) || !dli.dli_fname) return;
    if (!strcasestr(dli.dli_fname, "MetalFX")) return;
    atomic_store_explicit(&g_ds_mfx_image_seen, 1, memory_order_release);
    /* On macOS dyld4, add_image runs before libobjc maps newly dlopen'd classes;
     * try now (covers pre-loaded MetalFX) and defer one pass to main queue after
     * dlopen finishes class realization. */
    try_swizzle_metalfx_interpolators();
    if (!atomic_load_explicit(&g_ds_mfx_swizzle_done, memory_order_acquire)) {
        dispatch_async(dispatch_get_main_queue(), ^{
            try_swizzle_metalfx_interpolators();
        });
    }
}

static void dx12_ds_setPixelFormat(id self, SEL _cmd, MTLPixelFormat pf)
{
    if (![self isKindOfClass:[CAMetalLayer class]]) {
        ((void (*)(id, SEL, MTLPixelFormat))g_ds_orig_setPixelFormat)(self, _cmd, pf);
        return;
    }
    CAMetalLayer *layer = (CAMetalLayer *)self;
    track_metal_layer(layer, NO);
    objc_setAssociatedObject(layer, kDX12RequestedPixelFormatKey, @(pf),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    MTLPixelFormat effective = pf;
    if (g_ds_bgra8_enabled &&
        !layer.wantsExtendedDynamicRangeContent &&
        is_promotable_sdr_pixel_format(pf)) {
        effective = MTLPixelFormatBGRA8Unorm;
    }
    if (g_ds_log_enabled && effective != pf) {
        fprintf(stderr, "[dx12-ds] promoted SDR CAMetalLayer pixelFormat %lu -> %lu (BGRA8Unorm)\n",
                (unsigned long)pf, (unsigned long)effective);
        fflush(stderr);
    }
    ((void (*)(id, SEL, MTLPixelFormat))g_ds_orig_setPixelFormat)(self, _cmd, effective);
}

static void dx12_ds_setWantsEDR(id self, SEL _cmd, BOOL edr)
{
    if (![self isKindOfClass:[CAMetalLayer class]]) {
        ((void (*)(id, SEL, BOOL))g_ds_orig_setWantsEDR)(self, _cmd, edr);
        return;
    }
    CAMetalLayer *layer = (CAMetalLayer *)self;
    track_metal_layer(layer, NO);
    ((void (*)(id, SEL, BOOL))g_ds_orig_setWantsEDR)(self, _cmd, edr);

    if (!g_ds_bgra8_enabled) return;
    NSNumber *reqObj = objc_getAssociatedObject(layer, kDX12RequestedPixelFormatKey);
    if (!reqObj) return;
    MTLPixelFormat req = (MTLPixelFormat)reqObj.unsignedIntegerValue;
    if (edr && is_promotable_sdr_pixel_format(req) &&
        layer.pixelFormat == MTLPixelFormatBGRA8Unorm) {
        if (g_ds_log_enabled) {
            fprintf(stderr, "[dx12-ds] HDR enabled: restoring CAMetalLayer pixelFormat -> %lu\n",
                    (unsigned long)req);
            fflush(stderr);
        }
        ((void (*)(id, SEL, MTLPixelFormat))g_ds_orig_setPixelFormat)(
            layer, @selector(setPixelFormat:), req);
    } else if (!edr && is_promotable_sdr_pixel_format(req) &&
               layer.pixelFormat != MTLPixelFormatBGRA8Unorm) {
        if (g_ds_log_enabled) {
            fprintf(stderr, "[dx12-ds] SDR active: promoting CAMetalLayer pixelFormat -> %lu (BGRA8Unorm)\n",
                    (unsigned long)MTLPixelFormatBGRA8Unorm);
            fflush(stderr);
        }
        ((void (*)(id, SEL, MTLPixelFormat))g_ds_orig_setPixelFormat)(
            layer, @selector(setPixelFormat:), MTLPixelFormatBGRA8Unorm);
    }
}

static void dx12_ds_setDrawableSize(id self, SEL _cmd, CGSize size)
{
    ((void (*)(id, SEL, CGSize))g_ds_orig_setDrawableSize)(self, _cmd, size);
    if (![self isKindOfClass:[CAMetalLayer class]]) return;
    if (size.width <= 0.0 || size.height <= 0.0) return;
    CAMetalLayer *layer = (CAMetalLayer *)self;
    track_metal_layer(layer, YES);
    schedule_enforce_on_main(nil);
}

static void maybe_activate_on_initial_present_on_main(void)
{
    if (!NSApp || [NSApp isActive]) return;
    if (!(is_iw8x_app() || env_is_truthy("SIL_DS_AUTO_FOCUS"))) return;
    if (env_is_zero("SIL_DS_AUTO_FOCUS")) return;

    NSRunningApplication *front = [[NSWorkspace sharedWorkspace] frontmostApplication];
    BOOL allowActivate = (front == nil);
    if (front) {
        NSString *name = front.localizedName ?: @"";
        NSString *bid = front.bundleIdentifier ?: @"";
        if (front.processIdentifier == getpid() ||
            [name caseInsensitiveCompare:@"Wine"] == NSOrderedSame ||
            [name rangeOfString:@"Siliconium" options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [bid rangeOfString:@"wine" options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [bid rangeOfString:@"siliconium" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            allowActivate = YES;
        }
    }
    if (!allowActivate) return;

    NSWindow *win = load_tracked_window();
    if (!win) {
        for (NSWindow *candidate in [NSApp windows]) {
            if (is_borderless_fullscreen_window(candidate)) {
                win = candidate;
                break;
            }
        }
    }
    if (!win) return;
    [NSApp activateIgnoringOtherApps:YES];
    [win makeKeyAndOrderFront:nil];
    if (g_ds_log_enabled) {
        fprintf(stderr, "[dx12-ds] activated game window on initial present for Direct Scanout\n");
        fflush(stderr);
    }
}

static id dx12_ds_nextDrawable(id self, SEL _cmd)
{
    if (![self isKindOfClass:[CAMetalLayer class]]) {
        return ((id (*)(id, SEL))g_ds_orig_nextDrawable)(self, _cmd);
    }
    CAMetalLayer *layer = (CAMetalLayer *)self;
    if (__builtin_expect(atomic_load_explicit(&g_ds_mfx_image_seen, memory_order_acquire) &&
                         !atomic_load_explicit(&g_ds_mfx_swizzle_done, memory_order_acquire), 0)) {
        try_swizzle_metalfx_interpolators();
    }
    if (!atomic_exchange(&g_ds_initial_scheduled, 1)) {
        track_metal_layer(layer, YES);
        if (g_ds_fg_recovery_enabled &&
            !atomic_load_explicit(&g_ds_mfx_swizzle_done, memory_order_acquire)) {
            try_swizzle_metalfx_interpolators();
        }
        const int64_t delays_ms[3] = { 250, 1500, 5000 };
        for (int i = 0; i < 3; i++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delays_ms[i] * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), ^{
                if (i == 0) maybe_activate_on_initial_present_on_main();
                enforce_direct_scanout_on_main(load_tracked_layer());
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

/* macOS 27.3 AppKit workaround: -[NSMenuBarImpl viewDidLayout] can fire on a
 * background libdispatch worker thread and invoke
 * -[NSMenu(MenuBarAgent) _agent_pushMenuBarItems] -> -[NSMenu itemArray],
 * crashing Wine with NSInternalInconsistencyException ("modification of a
 * menu's items on a non-main thread when the menu is part of the main menu").
 * Fail-closed: only swizzles void(id, SEL) selectors when present on host
 * AppKit; main-thread calls pass straight through, off-main calls bounce to
 * dispatch_get_main_queue(). Opt-out: SIL_MENUBAR_MAINTHREAD_GUARD=0. */
static IMP g_ds_orig_menu_push_items = NULL;
static IMP g_ds_orig_menubar_did_layout = NULL;
static _Atomic int g_ds_menubar_bounce_logged = 0;

static void dx12_ds_menu_push_items(id self, SEL _cmd)
{
    IMP orig = g_ds_orig_menu_push_items;
    if (!orig) return;
    if (![NSThread isMainThread]) {
        if (!atomic_exchange(&g_ds_menubar_bounce_logged, 1)) {
            fprintf(stderr, "[dx12-ds] bounced off-main-thread AppKit MenuBar update to main queue\n");
            fflush(stderr);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            @autoreleasepool {
                /* Under Wine, thread 0 does not run CFRunLoop/dispatch_main so
                 * dispatch_get_main_queue() can drain on a GCD worker pthread
                 * where [NSThread isMainThread] is still NO. Calling orig there
                 * throws NSInternalInconsistencyException from -[NSMenu itemArray]. */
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

static void dx12_ds_menubar_did_layout(id self, SEL _cmd)
{
    IMP orig = g_ds_orig_menubar_did_layout;
    if (!orig) return;
    if (![NSThread isMainThread]) {
        if (!atomic_exchange(&g_ds_menubar_bounce_logged, 1)) {
            fprintf(stderr, "[dx12-ds] bounced off-main-thread AppKit MenuBar update to main queue\n");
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
                                  (IMP)dx12_ds_menu_push_items, &g_ds_orig_menu_push_items);
    swizzle_void_noarg_if_present("NSMenuBarImpl", "viewDidLayout",
                                  (IMP)dx12_ds_menubar_did_layout, &g_ds_orig_menubar_did_layout);
}

/* Metal 4 command queue residency set nil-guard.
 * Adapted from passs0/bottle-utility commit 1210d9a4 (Sources/ClamshellFix.m,
 * MIT License): prevents macOS 26/27 Metal 4 NSInvalidArgumentException /
 * MTLReportFailure aborts when PresentMTL4 display, Cmd+Tab, or clamshell
 * transitions pass a nil MTLResidencySet to addResidencySet: or
 * addResidencySets:count: (and removeResidencySet: / removeResidencySets:count:).
 * Opt-out: SIL_MTL4_RESIDENCY_NIL_GUARD=0. No-op on macOS 15 without Metal 4. */
typedef id (*dx12_new_mtl4_queue_fn)(id, SEL) NS_RETURNS_RETAINED;

static IMP g_mtl4_orig_iogpu_add_res = NULL;
static IMP g_mtl4_orig_iogpu_add_res_arr = NULL;
static IMP g_mtl4_orig_iogpu_rem_res = NULL;
static IMP g_mtl4_orig_iogpu_rem_res_arr = NULL;
static IMP g_mtl4_orig_live_add_res = NULL;
static IMP g_mtl4_orig_live_add_res_arr = NULL;
static IMP g_mtl4_orig_live_rem_res = NULL;
static IMP g_mtl4_orig_live_rem_res_arr = NULL;
static atomic_int g_mtl4_nil_res_logged = 0;

static void dx12_log_mtl4_nil_suppressed(id self, SEL _cmd)
{
    if (!atomic_exchange_explicit(&g_mtl4_nil_res_logged, 1, memory_order_acq_rel) ||
        g_ds_log_enabled) {
        fprintf(stderr, "[dx12-ds] suppressed nil residencySet in -[%s %s]\n",
                self ? class_getName(object_getClass(self)) : "MTL4CommandQueue",
                sel_getName(_cmd));
        fflush(stderr);
    }
}

static void dx12_mtl4_guard_single_res(id self, SEL _cmd, id residencySet, IMP orig)
{
    if (residencySet == nil) {
        dx12_log_mtl4_nil_suppressed(self, _cmd);
        return;
    }
    if (!orig) return;
    ((void (*)(id, SEL, id))orig)(self, _cmd, residencySet);
}

static void dx12_mtl4_guard_array_res(id self, SEL _cmd,
                                      const __unsafe_unretained id *residencySets,
                                      NSUInteger count, IMP orig)
{
    if (!orig || count == 0) return;
    if (!residencySets) {
        dx12_log_mtl4_nil_suppressed(self, _cmd);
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
    dx12_log_mtl4_nil_suppressed(self, _cmd);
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

static void dx12_mtl4_iogpu_add_res(id self, SEL _cmd, id residencySet)
{
    dx12_mtl4_guard_single_res(self, _cmd, residencySet, g_mtl4_orig_iogpu_add_res);
}

static void dx12_mtl4_iogpu_add_res_arr(id self, SEL _cmd,
                                        const __unsafe_unretained id *residencySets,
                                        NSUInteger count)
{
    dx12_mtl4_guard_array_res(self, _cmd, residencySets, count, g_mtl4_orig_iogpu_add_res_arr);
}

static void dx12_mtl4_iogpu_rem_res(id self, SEL _cmd, id residencySet)
{
    dx12_mtl4_guard_single_res(self, _cmd, residencySet, g_mtl4_orig_iogpu_rem_res);
}

static void dx12_mtl4_iogpu_rem_res_arr(id self, SEL _cmd,
                                        const __unsafe_unretained id *residencySets,
                                        NSUInteger count)
{
    dx12_mtl4_guard_array_res(self, _cmd, residencySets, count, g_mtl4_orig_iogpu_rem_res_arr);
}

static void dx12_mtl4_live_add_res(id self, SEL _cmd, id residencySet)
{
    dx12_mtl4_guard_single_res(self, _cmd, residencySet, g_mtl4_orig_live_add_res);
}

static void dx12_mtl4_live_add_res_arr(id self, SEL _cmd,
                                       const __unsafe_unretained id *residencySets,
                                       NSUInteger count)
{
    dx12_mtl4_guard_array_res(self, _cmd, residencySets, count, g_mtl4_orig_live_add_res_arr);
}

static void dx12_mtl4_live_rem_res(id self, SEL _cmd, id residencySet)
{
    dx12_mtl4_guard_single_res(self, _cmd, residencySet, g_mtl4_orig_live_rem_res);
}

static void dx12_mtl4_live_rem_res_arr(id self, SEL _cmd,
                                       const __unsafe_unretained id *residencySets,
                                       NSUInteger count)
{
    dx12_mtl4_guard_array_res(self, _cmd, residencySets, count, g_mtl4_orig_live_rem_res_arr);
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
    return (*origOut != NULL) ? 1 : 0;
}

static int install_mtl4_residency_nil_guard(void)
{
    if (env_is_zero("SIL_MTL4_RESIDENCY_NIL_GUARD")) return 0;
    int armed = 0;
    @autoreleasepool {
        /* Calling MTLCreateSystemDefaultDevice() ensures IOGPU.framework and the
         * AGX Metal bundle are loaded so IOGPUMetal4CommandQueue is realized. */
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        Class iogpuCls = objc_getClass("IOGPUMetal4CommandQueue");
        Class liveCls = Nil;
        if (dev) {
            SEL selNewQ = sel_registerName("newMTL4CommandQueue");
            if ([dev respondsToSelector:selNewQ]) {
                id mtl4Q = ((dx12_new_mtl4_queue_fn)objc_msgSend)(dev, selNewQ);
                if (mtl4Q) {
                    liveCls = object_getClass(mtl4Q);
                }
            }
        }
        if (!iogpuCls && !liveCls) return 0;

        SEL selAdd = sel_registerName("addResidencySet:");
        SEL selAddArr = sel_registerName("addResidencySets:count:");
        SEL selRem = sel_registerName("removeResidencySet:");
        SEL selRemArr = sel_registerName("removeResidencySets:count:");

        if (iogpuCls) {
            armed |= swizzle_mtl4_method_if_needed(iogpuCls, selAdd, 3,
                                                   (IMP)dx12_mtl4_iogpu_add_res, NULL,
                                                   &g_mtl4_orig_iogpu_add_res);
            armed |= swizzle_mtl4_method_if_needed(iogpuCls, selAddArr, 4,
                                                   (IMP)dx12_mtl4_iogpu_add_res_arr, NULL,
                                                   &g_mtl4_orig_iogpu_add_res_arr);
            armed |= swizzle_mtl4_method_if_needed(iogpuCls, selRem, 3,
                                                   (IMP)dx12_mtl4_iogpu_rem_res, NULL,
                                                   &g_mtl4_orig_iogpu_rem_res);
            armed |= swizzle_mtl4_method_if_needed(iogpuCls, selRemArr, 4,
                                                   (IMP)dx12_mtl4_iogpu_rem_res_arr, NULL,
                                                   &g_mtl4_orig_iogpu_rem_res_arr);
        }

        if (liveCls && liveCls != iogpuCls) {
            armed |= swizzle_mtl4_method_if_needed(liveCls, selAdd, 3,
                                                   (IMP)dx12_mtl4_live_add_res,
                                                   (IMP)dx12_mtl4_iogpu_add_res,
                                                   &g_mtl4_orig_live_add_res);
            armed |= swizzle_mtl4_method_if_needed(liveCls, selAddArr, 4,
                                                   (IMP)dx12_mtl4_live_add_res_arr,
                                                   (IMP)dx12_mtl4_iogpu_add_res_arr,
                                                   &g_mtl4_orig_live_add_res_arr);
            armed |= swizzle_mtl4_method_if_needed(liveCls, selRem, 3,
                                                   (IMP)dx12_mtl4_live_rem_res,
                                                   (IMP)dx12_mtl4_iogpu_rem_res,
                                                   &g_mtl4_orig_live_rem_res);
            armed |= swizzle_mtl4_method_if_needed(liveCls, selRemArr, 4,
                                                   (IMP)dx12_mtl4_live_rem_res_arr,
                                                   (IMP)dx12_mtl4_iogpu_rem_res_arr,
                                                   &g_mtl4_orig_live_rem_res_arr);
        }

        if (armed && g_ds_log_enabled) {
            fprintf(stderr, "[dx12-ds] armed Metal 4 residency nil-guard (iogpu=%s live=%s)\n",
                    iogpuCls ? class_getName(iogpuCls) : "none",
                    liveCls ? class_getName(liveCls) : "none");
            fflush(stderr);
        }
    }
    return armed;
}

__attribute__((constructor))
static void dx12_direct_scanout_init(void)
{
    static atomic_int g_ds_init_once = 0;
    if (atomic_exchange_explicit(&g_ds_init_once, 1, memory_order_acq_rel) != 0) return;

    if (env_is_zero("SIL_DIRECT_SCANOUT")) return;

    if (sil_wm_is_console_helper_process()) {
        sil_winemac_cmdtab_install_console_accessory(
            "dx12-ds",
            env_is_truthy("SIL_DIRECT_SCANOUT_LOG") ||
            env_is_truthy("MW4_DIRECT_SCANOUT_LOG") ||
            env_is_truthy("MWII_DIRECT_SCANOUT_DEBUG") ||
            env_is_truthy("MWII_DIRECT_SCANOUT_LOG") ||
            env_is_truthy("MWIII_DIRECT_SCANOUT_DEBUG") ||
            env_is_truthy("MWIII_DIRECT_SCANOUT_LOG"));
        return;
    }

    const char *matched_leaf = find_matched_leaf();
    if (!matched_leaf) return;

    int is_iw8 = (strcasecmp(matched_leaf, "ModernWarfare.exe") == 0) ? is_iw8mod_app() : 0;
    if (is_title_opted_out(matched_leaf, is_iw8)) return;

    /* Double-install guard: if libmw4-runtime-arm64.dylib already armed
     * Direct Scanout in this process, yield cleanly to avoid double-swizzling. */
    int *mw4_armed = (int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_direct_scanout_armed");
    if (mw4_armed && *mw4_armed) return;

    g_ds_bgra8_enabled = !is_bgra8_opted_out(matched_leaf, is_iw8);
    g_ds_fg_recovery_enabled = !env_is_zero("SIL_DX12_FG_FOCUS_RECOVERY");
    g_ds_log_enabled = env_is_truthy("SIL_DIRECT_SCANOUT_LOG") ||
                       env_is_truthy("MW4_DIRECT_SCANOUT_LOG") ||
                       env_is_truthy("MWII_DIRECT_SCANOUT_DEBUG") ||
                       env_is_truthy("MWII_DIRECT_SCANOUT_LOG") ||
                       env_is_truthy("MWIII_DIRECT_SCANOUT_DEBUG") ||
                       env_is_truthy("MWIII_DIRECT_SCANOUT_LOG");

    Class metalCls = [CAMetalLayer class];
    swizzle_instance_method(metalCls, @selector(setPixelFormat:),
                            (IMP)dx12_ds_setPixelFormat, &g_ds_orig_setPixelFormat);
    swizzle_instance_method(metalCls, @selector(setWantsExtendedDynamicRangeContent:),
                            (IMP)dx12_ds_setWantsEDR, &g_ds_orig_setWantsEDR);
    swizzle_instance_method(metalCls, @selector(setDrawableSize:),
                            (IMP)dx12_ds_setDrawableSize, &g_ds_orig_setDrawableSize);
    swizzle_instance_method(metalCls, @selector(nextDrawable),
                            (IMP)dx12_ds_nextDrawable, &g_ds_orig_nextDrawable);
    install_menubar_main_thread_guard();
    int mtl4_nil_armed = install_mtl4_residency_nil_guard();
    sil_winemac_cmdtab_install_displays_dedup("dx12-ds", g_ds_log_enabled);
    sil_winemac_install_cursor_guard("dx12-ds", g_ds_log_enabled);

    if (g_ds_fg_recovery_enabled) {
        _dyld_register_func_for_add_image(on_dyld_image_added_ds);
    }

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    NSOperationQueue *mainQ = [NSOperationQueue mainQueue];

    [nc addObserverForName:NSApplicationDidBecomeActiveNotification
                    object:nil queue:mainQ
                usingBlock:^(__unused NSNotification *note) {
        uint64_t gen = atomic_fetch_add_explicit(&sil_ds_focus_return_gen, 1ULL,
                                                 memory_order_acq_rel) + 1ULL;
        if (g_ds_fg_recovery_enabled) {
            if (!atomic_load_explicit(&g_ds_mfx_swizzle_done, memory_order_acquire)) {
                try_swizzle_metalfx_interpolators();
            }
            atomic_store_explicit(&g_ds_mfx_reset_frames, 2U, memory_order_release);
        }
        if (g_ds_log_enabled) {
            fprintf(stderr, "[dx12-ds] did-become-active gen=%llu\n",
                    (unsigned long long)gen);
            fflush(stderr);
        }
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
    char pid_buf[32];
    snprintf(pid_buf, sizeof(pid_buf), "%ld", (long)getpid());
    const char *prev_pid = getenv("SIL_DS_ARMED_PID");
    int already_logged_pid = (prev_pid && strcmp(prev_pid, pid_buf) == 0);
    setenv("SIL_DS_ARMED_PID", pid_buf, 1);
    if (!already_logged_pid) {
        fprintf(stderr, "[dx12-ds] armed Direct Scanout guard for %s (SDR 10bit->BGRA8=%d, backing clear, HideDock|HideMenuBar, mtl4-nil-guard=%d)\n",
                matched_leaf, g_ds_bgra8_enabled, mtl4_nil_armed);
        fflush(stderr);
    }
}
