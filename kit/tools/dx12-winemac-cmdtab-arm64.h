/*
 * dx12-winemac-cmdtab-arm64.h
 *
 * Shared ARM64 CrossArch Wine 12 (winemac.so) Cmd+Tab & console-helper guards,
 * included by both dx12-direct-scanout-arm64.m (BO6, BO7, Cold War, MW2019,
 * Warzone / IW8-Mod) and mw4-direct-scanout-arm64.m (MW4).
 *
 * Pure Objective-C runtime swizzling armed lazily when winemac.so loads
 * (zero CrossArch overlay binary modification, zero mmap/mprotect/MAP_JIT):
 *
 *   1. DISPLAYS_CHANGED hardware-fingerprint deduplication:
 *      CrossArch aarch64-unix/winemac.so unconditionally calls
 *      -[WineApplicationController sendDisplaysChanged:YES] in
 *      applicationDidBecomeActive: and sendDisplaysChanged:NO in
 *      cgDisplay:wasReconfiguredWithFlags:. Toggling HideDock|HideMenuBar on
 *      Cmd+Tab mutates NSScreen.visibleFrame without changing hardware display
 *      topology/modes/scales, triggering multi-second Wine display-device
 *      rebuild / WM_DISPLAYCHANGE storms. Comparing a full CoreGraphics
 *      hardware fingerprint (active displays, mirroring, bounds, rotation,
 *      mode ID, point/pixel dimensions, refresh rate, IO flags, and
 *      NSScreen.backingScaleFactor) suppresses no-op notifications while
 *      failing open on any query failure or realized latentDisplayModes.
 *      Opt-out: SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED=1.
 *
 *   2. Console-helper Accessory activation policy:
 *      Keeps Wine console helpers (conhost.exe, wineconsole.exe, cmd.exe) at
 *      NSApplicationActivationPolicyAccessory instead of promoting them to
 *      Regular (Foreground) in transformProcessToForeground: and blocks
 *      programmatic activation in tryToActivateIgnoringOtherApps:. Console
 *      windows remain visible at layer 0 and clickable without polluting
 *      macOS's Cmd+Tab MRU switcher or stealing focus.
 *      Opt-out: SIL_WINEMAC_REGULAR_CONHOST=1.
 */

#ifndef SIL_DX12_WINEMAC_CMDTAB_ARM64_H
#define SIL_DX12_WINEMAC_CMDTAB_ARM64_H

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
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

#define SIL_WM_CA_MAX_DISPLAYS 32

struct sil_wm_ca_display_entry {
    CGDirectDisplayID id;
    CGDirectDisplayID mirrors;
    int32_t bounds_x;
    int32_t bounds_y;
    int32_t bounds_w;
    int32_t bounds_h;
    int32_t rotation_deg;
    int32_t mode_id;
    uint32_t mode_w;
    uint32_t mode_h;
    uint32_t pixel_w;
    uint32_t pixel_h;
    uint32_t refresh_mhz;
    uint32_t io_flags;
    uint32_t backing_scale_x100;
};

struct sil_wm_ca_display_fingerprint {
    uint32_t count;
    struct sil_wm_ca_display_entry entries[SIL_WM_CA_MAX_DISPLAYS];
};

static os_unfair_lock g_sil_wm_lock = OS_UNFAIR_LOCK_INIT;
static os_unfair_lock g_sil_wm_fp_lock = OS_UNFAIR_LOCK_INIT;

static atomic_int g_sil_wm_dedup_enabled = 0;
static atomic_int g_sil_wm_dedup_done = 0;
static atomic_int g_sil_wm_mode_guard_enabled = 0;
static atomic_int g_sil_wm_mode_guard_done = 0;
static atomic_int g_sil_wm_console_enabled = 0;
static atomic_int g_sil_wm_console_done = 0;
static atomic_int g_sil_wm_cursor_enabled = 0;
static atomic_int g_sil_wm_cursor_done = 0;
static atomic_int g_sil_wm_hooks_registered = 0;
static atomic_int g_sil_wm_log_enabled = 0;
static const char *g_sil_wm_log_tag = "dx12-ds";

static BOOL g_sil_wm_has_fp = NO;
static struct sil_wm_ca_display_fingerprint g_sil_wm_last_fp;
static _Thread_local int g_sil_wm_force_displays_changed = 0;

static IMP g_sil_wm_orig_sendDisplaysChanged = NULL;
static IMP g_sil_wm_orig_setModeForDisplay = NULL;
static IMP g_sil_wm_orig_updateCursor = NULL;
static IMP g_sil_wm_orig_hideCursor = NULL;
static IMP g_sil_wm_orig_unhideCursor = NULL;
static IMP g_sil_wm_orig_setCursorPosition = NULL;
static IMP g_sil_wm_orig_startClippingCursor = NULL;
static IMP g_sil_wm_orig_stopClippingCursor = NULL;

static Ivar g_sil_wm_ivar_cursor = NULL;
static Ivar g_sil_wm_ivar_lastTargetWindow = NULL;
static Ivar g_sil_wm_ivar_cursorIsCurrent = NULL;
static Ivar g_sil_wm_ivar_cursorHidden = NULL;
static Ivar g_sil_wm_ivar_clientWantsCursorHidden = NULL;

static BOOL g_sil_wm_clipping_active = NO;
static BOOL g_sil_wm_center_warp_hidden = NO;
static CGPoint g_sil_wm_last_warp_pos = {0.0, 0.0};
static NSTimeInterval g_sil_wm_last_warp_time = 0.0;
static int g_sil_wm_center_warp_streak = 0;
static BOOL g_sil_wm_cursor_monitor_armed = NO;
static __unsafe_unretained id g_sil_wm_cursor_ctrl = nil;
static IMP g_sil_wm_orig_didBecomeActive = NULL;
static Ivar g_sil_wm_ivar_latentDisplayModes = NULL;
static IMP g_sil_wm_orig_transformToForeground = NULL;
static IMP g_sil_wm_orig_tryToActivate = NULL;

static int sil_wm_env_is_one(const char *name)
{
    const char *v = getenv(name);
    return (v && v[0] == '1' && v[1] == '\0') ? 1 : 0;
}

static const char *sil_wm_path_leaf(const char *path)
{
    const char *leaf = path;
    if (!path) return "";
    for (const char *p = path; *p; p++) {
        if (*p == '/' || *p == '\\') leaf = p + 1;
    }
    return leaf;
}

static int sil_wm_is_wine_loader_leaf(const char *leaf)
{
    return (leaf && (strcasecmp(leaf, "wine") == 0 ||
                     strcasecmp(leaf, "wine64") == 0 ||
                     strcasecmp(leaf, "wine-preloader") == 0 ||
                     strcasecmp(leaf, "wine64-preloader") == 0 ||
                     strcasecmp(leaf, "wine-arm64") == 0));
}

static int sil_wm_is_console_exe_leaf(const char *leaf)
{
    return (leaf && (strcasecmp(leaf, "conhost.exe") == 0 ||
                     strcasecmp(leaf, "wineconsole.exe") == 0 ||
                     strcasecmp(leaf, "cmd.exe") == 0));
}

static int sil_wm_is_console_helper_process(void)
{
    static dispatch_once_t once;
    static int is_console = 0;

    dispatch_once(&once, ^{
        if (sil_wm_env_is_one("SIL_WINEMAC_REGULAR_CONHOST")) {
            is_console = 0;
            return;
        }
        int *argcp = _NSGetArgc();
        char ***argvp = _NSGetArgv();
        if (!argcp || !argvp || !*argvp || *argcp <= 0) {
            is_console = 0;
            return;
        }
        int argc = *argcp;
        char **argv = *argvp;
        const char *leaf0 = argv[0] ? sil_wm_path_leaf(argv[0]) : "";
        if (sil_wm_is_console_exe_leaf(leaf0)) {
            is_console = 1;
            return;
        }
        if (argc > 1 && argv[1] && sil_wm_is_wine_loader_leaf(leaf0)) {
            const char *leaf1 = sil_wm_path_leaf(argv[1]);
            if (sil_wm_is_console_exe_leaf(leaf1)) {
                is_console = 1;
                return;
            }
        }
        is_console = 0;
    });
    return is_console;
}

static BOOL sil_wm_always_displays_changed(void)
{
    static dispatch_once_t once;
    static BOOL always = NO;

    dispatch_once(&once, ^{
        always = sil_wm_env_is_one("SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED") ? YES : NO;
    });
    return always;
}

static BOOL sil_wm_allow_mode_capture(void)
{
    static dispatch_once_t once;
    static BOOL allow = NO;

    dispatch_once(&once, ^{
        allow = sil_wm_env_is_one("SIL_WINEMAC_ALLOW_MODE_CAPTURE") ? YES : NO;
    });
    return allow;
}

static BOOL sil_wm_allow_inactive_cursor(void)
{
    static dispatch_once_t once;
    static BOOL allow = NO;

    dispatch_once(&once, ^{
        allow = sil_wm_env_is_one("SIL_WINEMAC_ALLOW_INACTIVE_CURSOR") ? YES : NO;
    });
    return allow;
}

static BOOL sil_wm_suppress_mode_set(void)
{
    static dispatch_once_t once;
    static BOOL suppress = NO;

    dispatch_once(&once, ^{
        suppress = sil_wm_env_is_one("SIL_WINEMAC_SUPPRESS_MODE_SET") ? YES : NO;
    });
    return suppress;
}

static BOOL sil_wm_capture_display_fingerprint(struct sil_wm_ca_display_fingerprint *out)
{
    uint32_t total = 0, count = 0;
    CGDirectDisplayID ids[SIL_WM_CA_MAX_DISPLAYS];
    NSArray<NSScreen *> *screens = nil;

    memset(out, 0, sizeof(*out));

    if (CGGetActiveDisplayList(0, NULL, &total) != kCGErrorSuccess ||
        total == 0 || total > SIL_WM_CA_MAX_DISPLAYS) {
        return NO;
    }
    if (CGGetActiveDisplayList(total, ids, &count) != kCGErrorSuccess ||
        count == 0 || count > SIL_WM_CA_MAX_DISPLAYS) {
        return NO;
    }

    if ([NSThread isMainThread]) {
        screens = [NSScreen screens];
    }
    out->count = count;

    for (uint32_t i = 0; i < count; i++) {
        CGDirectDisplayID did = ids[i];
        CGDisplayModeRef mode = CGDisplayCopyDisplayMode(did);
        if (!mode) {
            return NO;
        }

        struct sil_wm_ca_display_entry *e = &out->entries[i];
        CGRect bounds = CGDisplayBounds(did);
        double refresh = CGDisplayModeGetRefreshRate(mode);

        e->id = did;
        e->mirrors = CGDisplayMirrorsDisplay(did);
        e->bounds_x = (int32_t)llround(bounds.origin.x);
        e->bounds_y = (int32_t)llround(bounds.origin.y);
        e->bounds_w = (int32_t)llround(bounds.size.width);
        e->bounds_h = (int32_t)llround(bounds.size.height);
        e->rotation_deg = (int32_t)llround(CGDisplayRotation(did));
        e->mode_id = CGDisplayModeGetIODisplayModeID(mode);
        e->mode_w = (uint32_t)CGDisplayModeGetWidth(mode);
        e->mode_h = (uint32_t)CGDisplayModeGetHeight(mode);
        e->pixel_w = (uint32_t)CGDisplayModeGetPixelWidth(mode);
        e->pixel_h = (uint32_t)CGDisplayModeGetPixelHeight(mode);
        e->refresh_mhz = (refresh > 0.0 && refresh < 100000.0)
                             ? (uint32_t)llround(refresh * 1000.0)
                             : 0U;
        e->io_flags = CGDisplayModeGetIOFlags(mode);
        CGDisplayModeRelease(mode);

        if (screens) {
            for (NSScreen *screen in screens) {
                NSNumber *num = [[screen deviceDescription] objectForKey:@"NSScreenNumber"];
                if (num && [num unsignedIntValue] == did) {
                    CGFloat scale = [screen backingScaleFactor];
                    e->backing_scale_x100 = (scale > 0.0 && scale < 100.0)
                                                ? (uint32_t)llround(scale * 100.0)
                                                : 0U;
                    break;
                }
            }
        } else if (e->mode_w > 0U && e->pixel_w > 0U) {
            double ratio = (double)e->pixel_w / (double)e->mode_w;
            if (ratio > 0.0 && ratio < 100.0) {
                e->backing_scale_x100 = (uint32_t)llround(ratio * 100.0);
            }
        }
    }

    return YES;
}

static void sil_wm_seed_display_fingerprint(void)
{
    struct sil_wm_ca_display_fingerprint fp;
    if (sil_wm_capture_display_fingerprint(&fp)) {
        os_unfair_lock_lock(&g_sil_wm_fp_lock);
        g_sil_wm_last_fp = fp;
        g_sil_wm_has_fp = YES;
        os_unfair_lock_unlock(&g_sil_wm_fp_lock);
    }
}

static BOOL sil_wm_display_state_changed(void)
{
    struct sil_wm_ca_display_fingerprint fp;
    if (!sil_wm_capture_display_fingerprint(&fp)) {
        os_unfair_lock_lock(&g_sil_wm_fp_lock);
        g_sil_wm_has_fp = NO;
        os_unfair_lock_unlock(&g_sil_wm_fp_lock);
        return YES;
    }

    BOOL changed = NO;
    os_unfair_lock_lock(&g_sil_wm_fp_lock);
    if (!g_sil_wm_has_fp || memcmp(&fp, &g_sil_wm_last_fp, sizeof(fp)) != 0) {
        g_sil_wm_last_fp = fp;
        g_sil_wm_has_fp = YES;
        changed = YES;
    }
    os_unfair_lock_unlock(&g_sil_wm_fp_lock);
    return changed;
}

static void sil_wm_swizzled_applicationDidBecomeActive(id self, SEL _cmd, id note)
{
    IMP orig = g_sil_wm_orig_didBecomeActive;
    if (!orig) return;

    int prev_force = g_sil_wm_force_displays_changed;
    if (g_sil_wm_ivar_latentDisplayModes) {
        id latent = object_getIvar(self, g_sil_wm_ivar_latentDisplayModes);
        if ([latent isKindOfClass:[NSDictionary class]] &&
            [(NSDictionary *)latent count] > 0) {
            g_sil_wm_force_displays_changed = 1;
        }
    }

    ((void (*)(id, SEL, id))orig)(self, _cmd, note);
    g_sil_wm_force_displays_changed = prev_force;
}

static void sil_wm_swizzled_sendDisplaysChanged(id self, SEL _cmd, BOOL activating)
{
    IMP orig = g_sil_wm_orig_sendDisplaysChanged;
    if (!orig) return;

    BOOL changed = sil_wm_display_state_changed();
    if (sil_wm_always_displays_changed() || g_sil_wm_force_displays_changed || changed) {
        ((void (*)(id, SEL, BOOL))orig)(self, _cmd, activating);
        return;
    }

    if (atomic_load_explicit(&g_sil_wm_log_enabled, memory_order_relaxed)) {
        fprintf(stderr, "[%s] suppressed no-op winemac sendDisplaysChanged:%d\n",
                g_sil_wm_log_tag, activating ? 1 : 0);
        fflush(stderr);
    }
}

static BOOL sil_wm_swizzled_setModeForDisplay(id self, SEL _cmd,
                                              CGDisplayModeRef mode,
                                              CGDirectDisplayID displayID)
{
    if (sil_wm_allow_mode_capture()) {
        IMP orig = g_sil_wm_orig_setModeForDisplay;
        return orig ? ((BOOL (*)(id, SEL, CGDisplayModeRef, CGDirectDisplayID))orig)(
                          self, _cmd, mode, displayID)
                    : NO;
    }
    if (!mode) return NO;

    if (sil_wm_suppress_mode_set()) {
        if (atomic_load_explicit(&g_sil_wm_log_enabled, memory_order_relaxed)) {
            fprintf(stderr,
                    "[%s] suppressed winemac setMode:forDisplay: display=%u (%zux%zu)\n",
                    g_sil_wm_log_tag, (unsigned)displayID,
                    CGDisplayModeGetWidth(mode), CGDisplayModeGetHeight(mode));
            fflush(stderr);
        }
        return YES;
    }

    size_t reqW = CGDisplayModeGetWidth(mode);
    size_t reqH = CGDisplayModeGetHeight(mode);
    size_t reqPW = CGDisplayModeGetPixelWidth(mode);
    size_t reqPH = CGDisplayModeGetPixelHeight(mode);

    CGDisplayModeRef curMode = CGDisplayCopyDisplayMode(displayID);
    if (!curMode) {
        return NO;
    }
    size_t curW = CGDisplayModeGetWidth(curMode);
    size_t curH = CGDisplayModeGetHeight(curMode);
    double curHz = CGDisplayModeGetRefreshRate(curMode);
    CGDisplayModeRelease(curMode);

    /* Logical point dimensions already match (e.g. 2048x1152 HiDPI @ 144 Hz vs
     * Wine's 2048x1152 1x @ 157 Hz, or 1920x1080 1x @ 144 Hz vs 157 Hz):
     * return YES immediately with zero display capture and zero DP retrain. */
    if (reqW == curW && reqH == curH) {
        if (atomic_load_explicit(&g_sil_wm_log_enabled, memory_order_relaxed)) {
            fprintf(stderr,
                    "[%s] setMode:forDisplay: display=%u already %zux%zu (no capture/modeset)\n",
                    g_sil_wm_log_tag, (unsigned)displayID, curW, curH);
            fflush(stderr);
        }
        return YES;
    }

    /* Genuine resolution change: apply WITHOUT CGCaptureAllDisplays(), preferring
     * a matching refresh rate at the requested logical size so Apple Silicon DCP
     * switches cleanly without a 3-5 s DisplayPort wire-timing blackout. */
    CGDisplayModeRef chosen = mode;
    CFArrayRef allModes = NULL;
    if (curHz >= 1.0) {
        NSDictionary *opts = @{ (__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes : @YES };
        allModes = CGDisplayCopyAllDisplayModes(displayID, (__bridge CFDictionaryRef)opts);
        if (allModes) {
            CFIndex n = CFArrayGetCount(allModes);
            CGDisplayModeRef fallbackSameHz = NULL;
            for (CFIndex i = 0; i < n; i++) {
                CGDisplayModeRef cand = (CGDisplayModeRef)CFArrayGetValueAtIndex(allModes, i);
                if (!cand || !CGDisplayModeIsUsableForDesktopGUI(cand)) continue;
                if (CGDisplayModeGetWidth(cand) != reqW ||
                    CGDisplayModeGetHeight(cand) != reqH) continue;
                double candHz = CGDisplayModeGetRefreshRate(cand);
                if (fabs(candHz - curHz) > 0.5) continue;
                if (CGDisplayModeGetPixelWidth(cand) == reqPW &&
                    CGDisplayModeGetPixelHeight(cand) == reqPH) {
                    chosen = cand;
                    break;
                }
                if (!fallbackSameHz &&
                    CGDisplayModeGetPixelWidth(cand) == reqW &&
                    CGDisplayModeGetPixelHeight(cand) == reqH) {
                    fallbackSameHz = cand;
                }
            }
            if (chosen == mode && fallbackSameHz) {
                chosen = fallbackSameHz;
            }
        }
    }

    CGDisplayConfigRef cfg = NULL;
    CGError err = CGBeginDisplayConfiguration(&cfg);
    if (err == kCGErrorSuccess && cfg) {
        err = CGConfigureDisplayWithDisplayMode(cfg, displayID, chosen, NULL);
        if (err == kCGErrorSuccess) {
            err = CGCompleteDisplayConfiguration(cfg, kCGConfigureForAppOnly);
        } else {
            CGCancelDisplayConfiguration(cfg);
        }
    }
    if (err != kCGErrorSuccess) {
        err = CGDisplaySetDisplayMode(displayID, chosen, NULL);
    }
    if (allModes) CFRelease(allModes);

    if (atomic_load_explicit(&g_sil_wm_log_enabled, memory_order_relaxed)) {
        fprintf(stderr,
                "[%s] setMode:forDisplay: display=%u %zux%zu -> %zux%zu (no capture, err=%d)\n",
                g_sil_wm_log_tag, (unsigned)displayID, curW, curH, reqW, reqH, (int)err);
        fflush(stderr);
    }
    return (err == kCGErrorSuccess) ? YES : NO;
}

static BOOL sil_wm_method_matches_set_mode_for_display(Method m)
{
    if (!m || method_getNumberOfArguments(m) != 4) return NO;
    const char *enc = method_getTypeEncoding(m);
    if (!enc || (enc[0] != 'B' && enc[0] != 'c')) return NO;
    char arg2[32], arg3[16];
    memset(arg2, 0, sizeof(arg2));
    memset(arg3, 0, sizeof(arg3));
    method_getArgumentType(m, 2, arg2, sizeof(arg2));
    method_getArgumentType(m, 3, arg3, sizeof(arg3));
    return (arg2[0] == '^' && (arg3[0] == 'I' || arg3[0] == 'i'));
}

static void sil_wm_swizzled_transformProcessToForeground(id self, SEL _cmd,
                                                         BOOL activateIfTransformed)
{
    if (sil_wm_is_console_helper_process()) {
        if (NSApp && [NSApp activationPolicy] != NSApplicationActivationPolicyAccessory) {
            [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        }
        return;
    }
    IMP orig = g_sil_wm_orig_transformToForeground;
    if (orig) {
        ((void (*)(id, SEL, BOOL))orig)(self, _cmd, activateIfTransformed);
    }
}

static void sil_wm_swizzled_tryToActivateIgnoringOtherApps(id self, SEL _cmd, BOOL ignore)
{
    if (sil_wm_is_console_helper_process()) {
        return;
    }
    IMP orig = g_sil_wm_orig_tryToActivate;
    if (orig) {
        ((void (*)(id, SEL, BOOL))orig)(self, _cmd, ignore);
    }
}

static BOOL sil_wm_method_matches_void_bool(Method m)
{
    if (!m || method_getNumberOfArguments(m) != 3) return NO;
    const char *enc = method_getTypeEncoding(m);
    if (!enc || enc[0] != 'v') return NO;
    char arg2[16];
    memset(arg2, 0, sizeof(arg2));
    method_getArgumentType(m, 2, arg2, sizeof(arg2));
    return (arg2[0] == 'B' || arg2[0] == 'c');
}

static BOOL sil_wm_method_matches_void_obj(Method m)
{
    if (!m || method_getNumberOfArguments(m) != 3) return NO;
    const char *enc = method_getTypeEncoding(m);
    if (!enc || enc[0] != 'v') return NO;
    char arg2[16];
    memset(arg2, 0, sizeof(arg2));
    method_getArgumentType(m, 2, arg2, sizeof(arg2));
    return (arg2[0] == '@');
}

static BOOL sil_wm_install_override(Class cls, SEL sel, Method m, IMP replacement, IMP *origOut)
{
    IMP orig = method_getImplementation(m);
    if (!orig || orig == replacement) return NO;
    *origOut = orig;
    atomic_thread_fence(memory_order_release);
    if (!class_addMethod(cls, sel, replacement, method_getTypeEncoding(m))) {
        *origOut = method_setImplementation(m, replacement);
    }
    return YES;
}

static BOOL sil_wm_method_matches_void_noarg(Method m)
{
    if (!m || method_getNumberOfArguments(m) != 2) return NO;
    const char *enc = method_getTypeEncoding(m);
    return (enc && enc[0] == 'v');
}

static BOOL sil_wm_method_matches_bool_noarg(Method m)
{
    if (!m || method_getNumberOfArguments(m) != 2) return NO;
    const char *enc = method_getTypeEncoding(m);
    return (enc && (enc[0] == 'B' || enc[0] == 'c'));
}

static BOOL sil_wm_method_matches_bool_struct(Method m, const char *prefix)
{
    if (!m || !prefix || method_getNumberOfArguments(m) != 3) return NO;
    const char *enc = method_getTypeEncoding(m);
    if (!enc || (enc[0] != 'B' && enc[0] != 'c')) return NO;
    char arg2[32];
    memset(arg2, 0, sizeof(arg2));
    method_getArgumentType(m, 2, arg2, sizeof(arg2));
    return (strncmp(arg2, prefix, strlen(prefix)) == 0);
}

static NSCursor *sil_wm_transparent_cursor(void)
{
    static dispatch_once_t once;
    static NSCursor *cursor = nil;
    dispatch_once(&once, ^{
        NSImage *img = [[NSImage alloc] initWithSize:NSMakeSize(1.0, 1.0)];
        cursor = [[NSCursor alloc] initWithImage:img hotSpot:NSZeroPoint];
    });
    return cursor;
}

static BOOL sil_wm_read_bool_ivar(id obj, Ivar iv)
{
    if (!obj || !iv) return NO;
    const uint8_t *p = (const uint8_t *)(__bridge const void *)obj + ivar_getOffset(iv);
    return (*p != 0) ? YES : NO;
}

static void sil_wm_write_bool_ivar(id obj, Ivar iv, BOOL val)
{
    if (!obj || !iv) return;
    uint8_t *p = (uint8_t *)(__bridge void *)obj + ivar_getOffset(iv);
    *p = val ? 1 : 0;
}

static BOOL sil_wm_is_near_game_center(CGPoint cgPos)
{
    if (!NSApp) return NO;
    NSWindow *w = [NSApp keyWindow] ?: [NSApp mainWindow];
    if (!w) return NO;
    NSRect wf = w.frame;
    if (wf.size.width < 640.0 || wf.size.height < 360.0) return NO;
    NSArray<NSScreen *> *screens = [NSScreen screens];
    if (!screens || screens.count == 0) return NO;
    CGFloat primaryH = screens[0].frame.size.height;
    CGFloat cx = wf.origin.x + wf.size.width * 0.5;
    CGFloat cy = primaryH - (wf.origin.y + wf.size.height * 0.5);
    return (fabs(cgPos.x - cx) <= 16.0 && fabs(cgPos.y - cy) <= 16.0);
}

static void sil_wm_apply_transparent_cursor_state(id ctrl, BOOL force)
{
    if (!ctrl || !NSApp) return;
    g_sil_wm_cursor_ctrl = ctrl;

    BOOL clientHidden = sil_wm_read_bool_ivar(ctrl, g_sil_wm_ivar_clientWantsCursorHidden);
    BOOL wantsHidden = clientHidden || g_sil_wm_center_warp_hidden;
    BOOL curHidden = sil_wm_read_bool_ivar(ctrl, g_sil_wm_ivar_cursorHidden);
    BOOL curIsCurrent = sil_wm_read_bool_ivar(ctrl, g_sil_wm_ivar_cursorIsCurrent);
    id lastTarget = g_sil_wm_ivar_lastTargetWindow ? object_getIvar(ctrl, g_sil_wm_ivar_lastTargetWindow) : nil;
    BOOL hasActiveWin = (lastTarget != nil || [NSApp keyWindow] != nil || [NSApp mainWindow] != nil);

    if ([NSApp isActive] && (force || hasActiveWin)) {
        if (curHidden) {
            [NSCursor unhide];
            sil_wm_write_bool_ivar(ctrl, g_sil_wm_ivar_cursorHidden, NO);
        }
        NSCursor *desired = nil;
        if (wantsHidden) {
            desired = sil_wm_transparent_cursor();
        } else {
            NSCursor *cur = g_sil_wm_ivar_cursor ? (NSCursor *)object_getIvar(ctrl, g_sil_wm_ivar_cursor) : nil;
            desired = cur ?: [NSCursor arrowCursor];
        }
        if (force || [NSCursor currentCursor] != desired) {
            [desired set];
        }
        sil_wm_write_bool_ivar(ctrl, g_sil_wm_ivar_cursorIsCurrent, YES);
    } else {
        g_sil_wm_center_warp_hidden = NO;
        g_sil_wm_center_warp_streak = 0;
        if (curIsCurrent) {
            [[NSCursor arrowCursor] set];
            sil_wm_write_bool_ivar(ctrl, g_sil_wm_ivar_cursorIsCurrent, NO);
        }
        if (curHidden) {
            [NSCursor unhide];
            sil_wm_write_bool_ivar(ctrl, g_sil_wm_ivar_cursorHidden, NO);
        }
    }
}

static void sil_wm_swizzled_updateCursor(id self, SEL _cmd, BOOL force)
{
    (void)_cmd;
    sil_wm_apply_transparent_cursor_state(self, force);
}

static void sil_wm_swizzled_hideCursor(id self, SEL _cmd)
{
    g_sil_wm_cursor_ctrl = self;
    g_sil_wm_center_warp_hidden = NO;
    IMP orig = g_sil_wm_orig_hideCursor;
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    if (NSApp && [NSApp isActive]) {
        sil_wm_apply_transparent_cursor_state(self, YES);
    }
}

static void sil_wm_swizzled_unhideCursor(id self, SEL _cmd)
{
    g_sil_wm_cursor_ctrl = self;
    g_sil_wm_center_warp_hidden = NO;
    g_sil_wm_center_warp_streak = 0;
    IMP orig = g_sil_wm_orig_unhideCursor;
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    if (NSApp && [NSApp isActive]) {
        sil_wm_apply_transparent_cursor_state(self, YES);
    }
}

static BOOL sil_wm_swizzled_startClippingCursor(id self, SEL _cmd, CGRect rect)
{
    g_sil_wm_cursor_ctrl = self;
    if (!sil_wm_allow_inactive_cursor() && (!NSApp || ![NSApp isActive])) {
        g_sil_wm_clipping_active = NO;
        g_sil_wm_center_warp_hidden = NO;
        g_sil_wm_center_warp_streak = 0;
        return NO;
    }
    IMP orig = g_sil_wm_orig_startClippingCursor;
    BOOL ok = orig ? ((BOOL (*)(id, SEL, CGRect))orig)(self, _cmd, rect) : NO;
    if (ok) {
        g_sil_wm_clipping_active = YES;
        if (rect.size.width <= 4.0 && rect.size.height <= 4.0 && NSApp && [NSApp isActive]) {
            g_sil_wm_center_warp_hidden = YES;
            sil_wm_apply_transparent_cursor_state(self, YES);
        } else {
            BOOL was_hidden = g_sil_wm_center_warp_hidden;
            g_sil_wm_center_warp_hidden = NO;
            g_sil_wm_center_warp_streak = 0;
            if (was_hidden && NSApp && [NSApp isActive]) {
                sil_wm_apply_transparent_cursor_state(self, YES);
            }
        }
    }
    return ok;
}

static BOOL sil_wm_swizzled_stopClippingCursor(id self, SEL _cmd)
{
    g_sil_wm_cursor_ctrl = self;
    g_sil_wm_clipping_active = NO;
    g_sil_wm_center_warp_hidden = NO;
    g_sil_wm_center_warp_streak = 0;
    IMP orig = g_sil_wm_orig_stopClippingCursor;
    BOOL ok = orig ? ((BOOL (*)(id, SEL))orig)(self, _cmd) : NO;
    if (NSApp && [NSApp isActive]) {
        sil_wm_apply_transparent_cursor_state(self, YES);
    }
    return ok;
}

static BOOL sil_wm_swizzled_setCursorPosition(id self, SEL _cmd, CGPoint pos)
{
    g_sil_wm_cursor_ctrl = self;
    if (!sil_wm_allow_inactive_cursor() && (!NSApp || ![NSApp isActive])) {
        return NO;
    }
    IMP orig = g_sil_wm_orig_setCursorPosition;
    BOOL ok = orig ? ((BOOL (*)(id, SEL, CGPoint))orig)(self, _cmd, pos) : NO;
    if (ok && NSApp && [NSApp isActive]) {
        BOOL was_hidden = g_sil_wm_center_warp_hidden;
        if (g_sil_wm_clipping_active && sil_wm_is_near_game_center(pos)) {
            NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
            if ((now - g_sil_wm_last_warp_time) <= 0.5 &&
                fabs(pos.x - g_sil_wm_last_warp_pos.x) <= 2.0 &&
                fabs(pos.y - g_sil_wm_last_warp_pos.y) <= 2.0) {
                if (g_sil_wm_center_warp_streak < 8) g_sil_wm_center_warp_streak++;
                if (g_sil_wm_center_warp_streak >= 3 && !g_sil_wm_center_warp_hidden) {
                    g_sil_wm_center_warp_hidden = YES;
                }
            } else {
                g_sil_wm_center_warp_streak = 1;
            }
            g_sil_wm_last_warp_pos = pos;
            g_sil_wm_last_warp_time = now;
        } else if (!sil_wm_is_near_game_center(pos)) {
            g_sil_wm_center_warp_streak = 0;
            g_sil_wm_center_warp_hidden = NO;
        }
        BOOL wantsHidden = sil_wm_read_bool_ivar(self, g_sil_wm_ivar_clientWantsCursorHidden) ||
                           g_sil_wm_center_warp_hidden;
        if (wantsHidden) {
            [sil_wm_transparent_cursor() set];
        } else if (was_hidden) {
            sil_wm_apply_transparent_cursor_state(self, YES);
        }
    }
    return ok;
}

static void sil_wm_release_cursor_on_resign_on_main(void)
{
    g_sil_wm_center_warp_hidden = NO;
    g_sil_wm_center_warp_streak = 0;
    if (!sil_wm_allow_inactive_cursor()) {
        if (g_sil_wm_clipping_active && g_sil_wm_cursor_ctrl && g_sil_wm_orig_stopClippingCursor) {
            g_sil_wm_clipping_active = NO;
            ((BOOL (*)(id, SEL))g_sil_wm_orig_stopClippingCursor)(
                g_sil_wm_cursor_ctrl, sel_registerName("stopClippingCursor"));
        } else {
            g_sil_wm_clipping_active = NO;
        }
        CGAssociateMouseAndMouseCursorPosition(true);
    }
    if (g_sil_wm_cursor_ctrl) {
        sil_wm_apply_transparent_cursor_state(g_sil_wm_cursor_ctrl, YES);
    } else {
        [[NSCursor arrowCursor] set];
    }
}

static void sil_wm_arm_cursor_event_monitor_on_main(void)
{
    if (g_sil_wm_cursor_monitor_armed) return;
    g_sil_wm_cursor_monitor_armed = YES;
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskCursorUpdate
                                          handler:^NSEvent *(NSEvent *ev) {
        if (NSApp && [NSApp isActive] && g_sil_wm_cursor_ctrl) {
            BOOL wantsHidden = sil_wm_read_bool_ivar(g_sil_wm_cursor_ctrl,
                                                     g_sil_wm_ivar_clientWantsCursorHidden) ||
                               g_sil_wm_center_warp_hidden;
            if (wantsHidden) {
                [sil_wm_transparent_cursor() set];
            }
        }
        return ev;
    }];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:NSApplicationWillResignActiveNotification
                    object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *note) {
        sil_wm_release_cursor_on_resign_on_main();
    }];
    [nc addObserverForName:NSApplicationDidResignActiveNotification
                    object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *note) {
        sil_wm_release_cursor_on_resign_on_main();
    }];
    [nc addObserverForName:NSApplicationDidBecomeActiveNotification
                    object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *note) {
        if (g_sil_wm_cursor_ctrl) {
            sil_wm_apply_transparent_cursor_state(g_sil_wm_cursor_ctrl, YES);
        }
    }];
}

static void sil_wm_try_arm_winemac_swizzles(void)
{
    int want_dedup = atomic_load_explicit(&g_sil_wm_dedup_enabled, memory_order_acquire) &&
                     !atomic_load_explicit(&g_sil_wm_dedup_done, memory_order_acquire);
    int want_mode = atomic_load_explicit(&g_sil_wm_mode_guard_enabled, memory_order_acquire) &&
                    !atomic_load_explicit(&g_sil_wm_mode_guard_done, memory_order_acquire);
    int want_console = atomic_load_explicit(&g_sil_wm_console_enabled, memory_order_acquire) &&
                       !atomic_load_explicit(&g_sil_wm_console_done, memory_order_acquire);
    int want_cursor = atomic_load_explicit(&g_sil_wm_cursor_enabled, memory_order_acquire) &&
                      !atomic_load_explicit(&g_sil_wm_cursor_done, memory_order_acquire);
    if (!want_dedup && !want_mode && !want_console && !want_cursor) return;

    Class cls = objc_getClass("WineApplicationController");
    if (!cls) return;

    os_unfair_lock_lock(&g_sil_wm_lock);

    if (atomic_load_explicit(&g_sil_wm_dedup_enabled, memory_order_relaxed) &&
        !atomic_load_explicit(&g_sil_wm_dedup_done, memory_order_relaxed)) {
        /* Process-wide uniqued SEL key prevents double-swizzling when both
         * libmw4-runtime-arm64.dylib and libdx12-direct-scanout-arm64.dylib
         * are loaded in the same process. */
        const void *dedupKey = (const void *)sel_registerName("sil_winemac_cmdtab_dedup_armed");
        if (objc_getAssociatedObject(cls, dedupKey) != nil) {
            atomic_store_explicit(&g_sil_wm_dedup_done, 1, memory_order_release);
        } else {
            SEL selSend = sel_registerName("sendDisplaysChanged:");
            Method mSend = class_getInstanceMethod(cls, selSend);
            if (sil_wm_method_matches_void_bool(mSend)) {
                sil_wm_seed_display_fingerprint();

                Ivar ivLatent = class_getInstanceVariable(cls, "latentDisplayModes");
                if (ivLatent) {
                    const char *ivType = ivar_getTypeEncoding(ivLatent);
                    if (ivType && ivType[0] == '@') {
                        g_sil_wm_ivar_latentDisplayModes = ivLatent;
                    }
                }
                SEL selAct = sel_registerName("applicationDidBecomeActive:");
                Method mAct = class_getInstanceMethod(cls, selAct);
                if (g_sil_wm_ivar_latentDisplayModes && sil_wm_method_matches_void_obj(mAct)) {
                    sil_wm_install_override(cls, selAct, mAct,
                                            (IMP)sil_wm_swizzled_applicationDidBecomeActive,
                                            &g_sil_wm_orig_didBecomeActive);
                }

                if (sil_wm_install_override(cls, selSend, mSend,
                                            (IMP)sil_wm_swizzled_sendDisplaysChanged,
                                            &g_sil_wm_orig_sendDisplaysChanged)) {
                    objc_setAssociatedObject(cls, dedupKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    atomic_store_explicit(&g_sil_wm_dedup_done, 1, memory_order_release);
                    if (atomic_load_explicit(&g_sil_wm_log_enabled, memory_order_relaxed)) {
                        fprintf(stderr, "[%s] armed CrossArch winemac DISPLAYS_CHANGED dedup\n",
                                g_sil_wm_log_tag);
                        fflush(stderr);
                    }
                }
            }
        }
    }

    if (atomic_load_explicit(&g_sil_wm_mode_guard_enabled, memory_order_relaxed) &&
        !atomic_load_explicit(&g_sil_wm_mode_guard_done, memory_order_relaxed)) {
        const void *modeKey = (const void *)sel_registerName("sil_winemac_no_mode_capture_armed");
        if (objc_getAssociatedObject(cls, modeKey) != nil) {
            atomic_store_explicit(&g_sil_wm_mode_guard_done, 1, memory_order_release);
        } else {
            SEL selSetMode = sel_registerName("setMode:forDisplay:");
            Method mSetMode = class_getInstanceMethod(cls, selSetMode);
            if (sil_wm_method_matches_set_mode_for_display(mSetMode)) {
                if (sil_wm_install_override(cls, selSetMode, mSetMode,
                                            (IMP)sil_wm_swizzled_setModeForDisplay,
                                            &g_sil_wm_orig_setModeForDisplay)) {
                    objc_setAssociatedObject(cls, modeKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    atomic_store_explicit(&g_sil_wm_mode_guard_done, 1, memory_order_release);
                    if (atomic_load_explicit(&g_sil_wm_log_enabled, memory_order_relaxed)) {
                        fprintf(stderr, "[%s] armed CrossArch winemac setMode:forDisplay: no-capture guard\n",
                                g_sil_wm_log_tag);
                        fflush(stderr);
                    }
                }
            }
        }
    }

    if (atomic_load_explicit(&g_sil_wm_console_enabled, memory_order_relaxed) &&
        !atomic_load_explicit(&g_sil_wm_console_done, memory_order_relaxed)) {
        const void *consoleKey = (const void *)sel_registerName("sil_winemac_cmdtab_console_armed");
        if (objc_getAssociatedObject(cls, consoleKey) != nil) {
            atomic_store_explicit(&g_sil_wm_console_done, 1, memory_order_release);
        } else {
            SEL selTf = sel_registerName("transformProcessToForeground:");
            Method mTf = class_getInstanceMethod(cls, selTf);
            if (sil_wm_method_matches_void_bool(mTf)) {
                BOOL armed = sil_wm_install_override(cls, selTf, mTf,
                                                     (IMP)sil_wm_swizzled_transformProcessToForeground,
                                                     &g_sil_wm_orig_transformToForeground);
                SEL selAct = sel_registerName("tryToActivateIgnoringOtherApps:");
                Method mAct = class_getInstanceMethod(cls, selAct);
                if (sil_wm_method_matches_void_bool(mAct)) {
                    sil_wm_install_override(cls, selAct, mAct,
                                            (IMP)sil_wm_swizzled_tryToActivateIgnoringOtherApps,
                                            &g_sil_wm_orig_tryToActivate);
                }
                if (armed) {
                    objc_setAssociatedObject(cls, consoleKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    atomic_store_explicit(&g_sil_wm_console_done, 1, memory_order_release);
                    if (atomic_load_explicit(&g_sil_wm_log_enabled, memory_order_relaxed)) {
                        fprintf(stderr, "[%s] armed CrossArch winemac console Accessory policy\n",
                                g_sil_wm_log_tag);
                        fflush(stderr);
                    }
                }
            }
        }
    }

    if (atomic_load_explicit(&g_sil_wm_cursor_enabled, memory_order_relaxed) &&
        !atomic_load_explicit(&g_sil_wm_cursor_done, memory_order_relaxed)) {
        const void *cursorKey = (const void *)sel_registerName("sil_winemac_cursor_guard_armed");
        if (objc_getAssociatedObject(cls, cursorKey) != nil) {
            atomic_store_explicit(&g_sil_wm_cursor_done, 1, memory_order_release);
        } else {
            Ivar ivCur = class_getInstanceVariable(cls, "cursor");
            Ivar ivLast = class_getInstanceVariable(cls, "lastTargetWindow");
            Ivar ivCurIs = class_getInstanceVariable(cls, "cursorIsCurrent");
            Ivar ivHid = class_getInstanceVariable(cls, "cursorHidden");
            Ivar ivWants = class_getInstanceVariable(cls, "clientWantsCursorHidden");
            SEL selUpd = sel_registerName("updateCursor:");
            Method mUpd = class_getInstanceMethod(cls, selUpd);
            BOOL ivTypesOk = (ivCur && ivar_getTypeEncoding(ivCur) && ivar_getTypeEncoding(ivCur)[0] == '@') &&
                             (ivCurIs && ivar_getTypeEncoding(ivCurIs) && (ivar_getTypeEncoding(ivCurIs)[0] == 'B' || ivar_getTypeEncoding(ivCurIs)[0] == 'c')) &&
                             (ivHid && ivar_getTypeEncoding(ivHid) && (ivar_getTypeEncoding(ivHid)[0] == 'B' || ivar_getTypeEncoding(ivHid)[0] == 'c')) &&
                             (ivWants && ivar_getTypeEncoding(ivWants) && (ivar_getTypeEncoding(ivWants)[0] == 'B' || ivar_getTypeEncoding(ivWants)[0] == 'c'));
            if (ivTypesOk && sil_wm_method_matches_void_bool(mUpd)) {
                g_sil_wm_ivar_cursor = ivCur;
                g_sil_wm_ivar_lastTargetWindow = (ivLast && ivar_getTypeEncoding(ivLast) && ivar_getTypeEncoding(ivLast)[0] == '@') ? ivLast : NULL;
                g_sil_wm_ivar_cursorIsCurrent = ivCurIs;
                g_sil_wm_ivar_cursorHidden = ivHid;
                g_sil_wm_ivar_clientWantsCursorHidden = ivWants;

                if (sil_wm_install_override(cls, selUpd, mUpd,
                                            (IMP)sil_wm_swizzled_updateCursor,
                                            &g_sil_wm_orig_updateCursor)) {
                    SEL selHide = sel_registerName("hideCursor");
                    Method mHide = class_getInstanceMethod(cls, selHide);
                    if (sil_wm_method_matches_void_noarg(mHide)) {
                        sil_wm_install_override(cls, selHide, mHide,
                                                (IMP)sil_wm_swizzled_hideCursor,
                                                &g_sil_wm_orig_hideCursor);
                    }
                    SEL selUnhide = sel_registerName("unhideCursor");
                    Method mUnhide = class_getInstanceMethod(cls, selUnhide);
                    if (sil_wm_method_matches_void_noarg(mUnhide)) {
                        sil_wm_install_override(cls, selUnhide, mUnhide,
                                                (IMP)sil_wm_swizzled_unhideCursor,
                                                &g_sil_wm_orig_unhideCursor);
                    }
                    SEL selStartClip = sel_registerName("startClippingCursor:");
                    Method mStartClip = class_getInstanceMethod(cls, selStartClip);
                    if (sil_wm_method_matches_bool_struct(mStartClip, "{CGRect")) {
                        sil_wm_install_override(cls, selStartClip, mStartClip,
                                                (IMP)sil_wm_swizzled_startClippingCursor,
                                                &g_sil_wm_orig_startClippingCursor);
                    }
                    SEL selStopClip = sel_registerName("stopClippingCursor");
                    Method mStopClip = class_getInstanceMethod(cls, selStopClip);
                    if (sil_wm_method_matches_bool_noarg(mStopClip)) {
                        sil_wm_install_override(cls, selStopClip, mStopClip,
                                                (IMP)sil_wm_swizzled_stopClippingCursor,
                                                &g_sil_wm_orig_stopClippingCursor);
                    }
                    SEL selSetPos = sel_registerName("setCursorPosition:");
                    Method mSetPos = class_getInstanceMethod(cls, selSetPos);
                    if (sil_wm_method_matches_bool_struct(mSetPos, "{CGPoint")) {
                        sil_wm_install_override(cls, selSetPos, mSetPos,
                                                (IMP)sil_wm_swizzled_setCursorPosition,
                                                &g_sil_wm_orig_setCursorPosition);
                    }

                    objc_setAssociatedObject(cls, cursorKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    atomic_store_explicit(&g_sil_wm_cursor_done, 1, memory_order_release);
                    dispatch_async(dispatch_get_main_queue(), ^{
                        sil_wm_arm_cursor_event_monitor_on_main();
                    });
                    fprintf(stderr, "[%s] armed CrossArch winemac transparent-cursor FPS guard\n",
                            g_sil_wm_log_tag);
                    fflush(stderr);
                }
            }
        }
    }

    os_unfair_lock_unlock(&g_sil_wm_lock);
}

static void sil_wm_on_dyld_image_added(const struct mach_header *mh, intptr_t slide)
{
    (void)slide;
    if (!mh) return;
    int need = (atomic_load_explicit(&g_sil_wm_dedup_enabled, memory_order_acquire) &&
                !atomic_load_explicit(&g_sil_wm_dedup_done, memory_order_acquire)) ||
               (atomic_load_explicit(&g_sil_wm_mode_guard_enabled, memory_order_acquire) &&
                !atomic_load_explicit(&g_sil_wm_mode_guard_done, memory_order_acquire)) ||
               (atomic_load_explicit(&g_sil_wm_console_enabled, memory_order_acquire) &&
                !atomic_load_explicit(&g_sil_wm_console_done, memory_order_acquire)) ||
               (atomic_load_explicit(&g_sil_wm_cursor_enabled, memory_order_acquire) &&
                !atomic_load_explicit(&g_sil_wm_cursor_done, memory_order_acquire));
    if (!need) return;

    Dl_info dli;
    if (!dladdr(mh, &dli) || !dli.dli_fname) return;
    if (!strcasestr(dli.dli_fname, "winemac.so")) return;

    sil_wm_try_arm_winemac_swizzles();
    dispatch_async(dispatch_get_main_queue(), ^{
        sil_wm_try_arm_winemac_swizzles();
    });
}

static void sil_wm_register_lazy_hooks_once(void)
{
    if (atomic_exchange_explicit(&g_sil_wm_hooks_registered, 1, memory_order_acq_rel)) {
        return;
    }

    /* Register synchronous notification observers (pure Foundation; never
     * initializes NSApplication or connects to WindowServer) so swizzles arm
     * after dlopen("winemac.so") finishes class realization and BEFORE the
     * first transformProcessToForeground: or applicationDidBecomeActive:. */
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:NSApplicationWillFinishLaunchingNotification
                    object:nil queue:nil
                usingBlock:^(__unused NSNotification *note) {
        sil_wm_try_arm_winemac_swizzles();
    }];
    [nc addObserverForName:NSApplicationDidFinishLaunchingNotification
                    object:nil queue:nil
                usingBlock:^(__unused NSNotification *note) {
        sil_wm_try_arm_winemac_swizzles();
    }];
    [nc addObserverForName:NSApplicationWillBecomeActiveNotification
                    object:nil queue:nil
                usingBlock:^(__unused NSNotification *note) {
        sil_wm_try_arm_winemac_swizzles();
    }];

    _dyld_register_func_for_add_image(sil_wm_on_dyld_image_added);
}

static void sil_winemac_install_no_mode_capture(const char *log_tag, int verbose_log)
{
    if (sil_wm_allow_mode_capture()) return;
    if (log_tag) g_sil_wm_log_tag = log_tag;
    if (verbose_log) atomic_store_explicit(&g_sil_wm_log_enabled, 1, memory_order_relaxed);
    atomic_store_explicit(&g_sil_wm_mode_guard_enabled, 1, memory_order_release);
    sil_wm_try_arm_winemac_swizzles();
    if (!atomic_load_explicit(&g_sil_wm_mode_guard_done, memory_order_acquire)) {
        sil_wm_register_lazy_hooks_once();
    }
}

static void sil_winemac_cmdtab_install_displays_dedup(const char *log_tag, int verbose_log)
{
    sil_winemac_install_no_mode_capture(log_tag, verbose_log);
    if (sil_wm_always_displays_changed()) return;
    if (log_tag) g_sil_wm_log_tag = log_tag;
    atomic_store_explicit(&g_sil_wm_log_enabled, verbose_log ? 1 : 0, memory_order_relaxed);
    atomic_store_explicit(&g_sil_wm_dedup_enabled, 1, memory_order_release);
    sil_wm_try_arm_winemac_swizzles();
    if (!atomic_load_explicit(&g_sil_wm_dedup_done, memory_order_acquire)) {
        sil_wm_register_lazy_hooks_once();
    }
}

static void sil_winemac_cmdtab_install_console_accessory(const char *log_tag, int verbose_log)
{
    if (!sil_wm_is_console_helper_process()) return;
    if (log_tag) g_sil_wm_log_tag = log_tag;
    atomic_store_explicit(&g_sil_wm_log_enabled, verbose_log ? 1 : 0, memory_order_relaxed);
    atomic_store_explicit(&g_sil_wm_console_enabled, 1, memory_order_release);
    sil_wm_try_arm_winemac_swizzles();
    if (!atomic_load_explicit(&g_sil_wm_console_done, memory_order_acquire)) {
        sil_wm_register_lazy_hooks_once();
    }
}

__attribute__((unused))
static void sil_winemac_install_cursor_guard(const char *log_tag, int verbose_log)
{
    const char *v = getenv("SIL_DX12_CURSOR_FIX");
    if (v && v[0] == '0' && v[1] == '\0') return;
    if (log_tag) g_sil_wm_log_tag = log_tag;
    if (verbose_log) atomic_store_explicit(&g_sil_wm_log_enabled, 1, memory_order_relaxed);
    atomic_store_explicit(&g_sil_wm_cursor_enabled, 1, memory_order_release);
    sil_wm_try_arm_winemac_swizzles();
    if (!atomic_load_explicit(&g_sil_wm_cursor_done, memory_order_acquire)) {
        sil_wm_register_lazy_hooks_once();
    }
}

#endif /* SIL_DX12_WINEMAC_CMDTAB_ARM64_H */
