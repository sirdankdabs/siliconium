"""Compile and exercise the winemac Steam minimize fix methods with no window server or Steam."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
patch = (root / "kit/patches/wine-winemac-steam-minimize.patch").read_text(encoding="utf-8")


def fragment(start, end):
    rows = patch[patch.index(start):patch.index(end)].splitlines()
    return "\n".join(row[1:] for row in rows if row.startswith(("+", " ")))


# Structural invariants across setWindowFeatures:, orderBelow:, deminiaturize:,
# doOrderOut, makeKeyAndOrderFront:, windowWillClose:, and cocoa_app.m.
for required in (
    "newStyle |= NSWindowStyleMaskMiniaturizable;",
    "((currentStyle | newStyle) & NSWindowStyleMaskTitled)",
    "if (steamSurfaceSuppressed)\n+            steamSavedHasShadow = (fullscreen ? NO : wantShadow);",
    "!(sil_steam_minimize_fix_enabled() && (steamMinimizing || steamSurfaceSuppressed))",
    "- (void) deminiaturize:(id)sender",
    "if (!state->minimized && (steamMinimizing || steamSurfaceSuppressed))",
    "[window setWineAlphaValue:alpha];",
    "!w.steamSurfaceSuppressed",
    "[bestOption restoreFromSuppressedSteamMinimize];",
):
    assert required in patch, f"missing expected patch invariant: {required!r}"

ivars = fragment("+    BOOL steamMinimizing;", "     BOOL pendingOrderOut;")
driver = fragment("+    static BOOL sil_is_steam_exe_name(NSString *path)", "     - (void) setMacDrvState:")
assert "dispatch_after" in driver

source = r'''
#import <AppKit/AppKit.h>
#include <unistd.h>
#include <assert.h>

static NSString *execPath = @"/opt/wine/wine";
static NSArray *procArgs = nil;
static BOOL stage = NO, shown = YES, appHidden = NO;
static int owner = 0, layer = 0;

static NSMutableArray *scheduled = nil;
static void clear_timers(void) { [scheduled removeAllObjects]; }
static NSUInteger timer_count(void) { return [scheduled count]; }
static void fire_next(void) {
    assert([scheduled count] > 0);
    dispatch_block_t blk = [scheduled objectAtIndex:0];
    [[blk retain] autorelease];
    [scheduled removeObjectAtIndex:0];
    blk();
}
static void fire_all(void) {
    while ([scheduled count] > 0) fire_next();
}

static BOOL stage_manager_enabled(void) { return stage; }

@interface ProcessStub : NSObject
@property (readonly) NSURL *executableURL;
@end
@implementation ProcessStub
+ (ProcessStub *)processInfo { return [[ProcessStub new] autorelease]; }
+ (ProcessStub *)currentApplication { return [[ProcessStub new] autorelease]; }
- (NSURL *)executableURL { return [NSURL fileURLWithPath:execPath]; }
- (NSArray *)arguments { return procArgs; }
@end

@interface AppStub : NSObject
- (BOOL)isHidden;
@end
@implementation AppStub
- (BOOL)isHidden { return appHidden; }
@end
static AppStub *gApp = nil;

@interface ViewStub : NSObject
@property NSInteger needsDisplayCount;
- (void)setNeedsDisplay:(BOOL)flag;
@end
@implementation ViewStub
- (void)setNeedsDisplay:(BOOL)flag { if (flag) _needsDisplayCount++; }
@end

static CFArrayRef listing(CGWindowListOption option, CGWindowID number) {
    (void)option;
    return (CFArrayRef)CFBridgingRetain(@[@{
        (NSString *)kCGWindowIsOnscreen: @(shown),
        (NSString *)kCGWindowNumber: @(number),
        (NSString *)kCGWindowOwnerPID: @(owner),
        (NSString *)kCGWindowLayer: @(layer),
    }]);
}

#undef NSApp
#define NSApp gApp
#define NSRunningApplication ProcessStub
#define NSProcessInfo ProcessStub
#define CGWindowListCopyWindowInfo listing
#define dispatch_after(t, q, b) do { \
    dispatch_block_t _copy = [b copy]; \
    [scheduled addObject:_copy]; \
    [_copy release]; \
} while (0)

@interface BasePanel : NSObject
@property NSInteger superMiniaturizeCount;
- (void)miniaturize:(id)sender;
@end
@implementation BasePanel
- (void)miniaturize:(id)sender { (void)sender; _superMiniaturizeCount++; }
@end

@interface Panel : BasePanel {
IVARS
}
@property BOOL disabled, floating, noForeground, closing, isMiniaturized, ignoresMouseEvents, hasShadow;
@property NSInteger windowNumber, styleMask;
@property CGFloat alphaValue;
@property (strong) id parentWindow;
@property (strong) ViewStub *contentView;
@property NSInteger unminimizeEventCount;
@property NSInteger orderFrontActivateCount;
@property (readonly) BOOL steamSurfaceSuppressed;
@property BOOL testSteamMinimizing;
- (void)postDidUnminimizeEvent;
- (void)orderBelow:(id)prev orAbove:(id)next activate:(BOOL)activate;
@end

@implementation Panel
@synthesize steamSurfaceSuppressed;
- (BOOL)testSteamMinimizing { return steamMinimizing; }
- (void)setTestSteamMinimizing:(BOOL)v { steamMinimizing = v; }
- (void)postDidUnminimizeEvent { _unminimizeEventCount++; }
- (void)orderBelow:(id)prev orAbove:(id)next activate:(BOOL)activate {
    (void)prev; (void)next;
    if (activate) _orderFrontActivateCount++;
}
METHODS
@end

int main(void) { @autoreleasepool {
    scheduled = [[NSMutableArray alloc] init];
    gApp = [[AppStub alloc] init];
    owner = getpid();

    Panel *p = [[Panel alloc] init];
    p.contentView = [[[ViewStub alloc] init] autorelease];
    p.windowNumber = 3675;
    p.alphaValue = 0.75;
    p.hasShadow = YES;
    p.isMiniaturized = YES;

    // 1. Default ON for steamwebhelper.exe & Steam.exe when SIL_STEAM_MINIMIZE_FIX is unset;
    //    opt-out via SIL_STEAM_MINIMIZE_FIX=0.
    unsetenv("SIL_STEAM_MINIMIZE_FIX");
    procArgs = @[@"C:\\Program Files (x86)\\Steam\\bin\\cef\\cef.win7x64\\steamwebhelper.exe"];
    [p checkSteamMiniatureWithRetry:NO];
    assert(timer_count() == 3);
    clear_timers();

    procArgs = @[@"C:\\Program Files (x86)\\Steam\\Steam.exe"];
    [p checkSteamMiniatureWithRetry:NO];
    assert(timer_count() == 3);
    clear_timers();

    // Wine loader argv[0] + Steam argv[1]
    procArgs = @[@"/engine/bin/wine64", @"C:\\Steam\\SteamWebHelper.EXE"];
    [p checkSteamMiniatureWithRetry:NO];
    assert(timer_count() == 3);
    clear_timers();

    // Opt-out via SIL_STEAM_MINIMIZE_FIX=0 disables completely
    setenv("SIL_STEAM_MINIMIZE_FIX", "0", 1);
    [p checkSteamMiniatureWithRetry:NO];
    assert(timer_count() == 0);
    unsetenv("SIL_STEAM_MINIMIZE_FIX");

    // 2. Non-Steam processes (including games passing steamwebhelper.exe as arg1) are strictly ignored
    procArgs = @[@"iw4mp.exe", @"steamwebhelper.exe"];
    [p checkSteamMiniatureWithRetry:NO];
    assert(timer_count() == 0);

    procArgs = @[@"/engine/bin/wine64", @"C:\\Games\\sp22-cod.exe"];
    [p checkSteamMiniatureWithRetry:NO];
    assert(timer_count() == 0);

    // 3. Eligibility exclusions
    procArgs = @[@"C:\\Steam\\SteamWebHelper.EXE"];
    stage = YES; [p checkSteamMiniatureWithRetry:NO]; assert(timer_count() == 0); stage = NO;
    p.parentWindow = [[[NSObject alloc] init] autorelease]; [p checkSteamMiniatureWithRetry:NO]; assert(timer_count() == 0); p.parentWindow = nil;
    p.floating = YES; [p checkSteamMiniatureWithRetry:NO]; assert(timer_count() == 0); p.floating = NO;
    p.disabled = YES; [p checkSteamMiniatureWithRetry:NO]; assert(timer_count() == 0); p.disabled = NO;
    p.noForeground = YES; [p checkSteamMiniatureWithRetry:NO]; assert(timer_count() == 0); p.noForeground = NO;
    p.closing = YES; [p checkSteamMiniatureWithRetry:NO]; assert(timer_count() == 0); p.closing = NO;
    appHidden = YES; [p checkSteamMiniatureWithRetry:NO]; assert(timer_count() == 0); appHidden = NO;
    p.styleMask = NSWindowStyleMaskFullScreen; [p checkSteamMiniatureWithRetry:NO]; assert(timer_count() == 0); p.styleMask = 0;

    // 4. Generation cancellation on restoreSteamSurface
    [p checkSteamMiniatureWithRetry:NO];
    assert(timer_count() == 3);
    [p restoreSteamSurface];
    fire_all();
    assert(!p.steamSurfaceSuppressed && p.alphaValue == 0.75 && !p.ignoresMouseEvents && p.hasShadow);

    // 5. Window number, owner PID, layer, onscreen, and isMiniaturized guards
    [p checkSteamMiniatureWithRetry:NO]; p.windowNumber++; fire_all(); assert(!p.steamSurfaceSuppressed && p.alphaValue == 0.75);
    [p checkSteamMiniatureWithRetry:NO]; owner++; fire_all(); assert(!p.steamSurfaceSuppressed && p.alphaValue == 0.75); owner--;
    [p checkSteamMiniatureWithRetry:NO]; layer++; fire_all(); assert(!p.steamSurfaceSuppressed && p.alphaValue == 0.75); layer--;
    [p checkSteamMiniatureWithRetry:NO]; shown = NO; fire_all(); assert(!p.steamSurfaceSuppressed && p.alphaValue == 0.75); shown = YES;
    [p checkSteamMiniatureWithRetry:NO]; p.isMiniaturized = NO; fire_all(); assert(!p.steamSurfaceSuppressed && p.alphaValue == 0.75);
    p.isMiniaturized = YES;

    // 6. Stale on-screen suppression, setWineAlphaValue: deferral, and full restoration
    for (int im = 0; im < 2; im++) {
        for (int hs = 0; hs < 2; hs++) {
            p.alphaValue = 0.75;
            p.ignoresMouseEvents = (BOOL)im;
            p.hasShadow = (BOOL)hs;
            NSInteger drawsBefore = p.contentView.needsDisplayCount;

            [p checkSteamMiniatureWithRetry:NO];
            assert(timer_count() == 3);
            fire_next();
            assert(p.steamSurfaceSuppressed);
            assert(p.alphaValue == 0.0 && p.ignoresMouseEvents && !p.hasShadow);
            // Subsequent timers are harmless no-ops once suppressed
            fire_all();
            assert(p.steamSurfaceSuppressed && p.alphaValue == 0.0);

            // Wine changing alpha while suppressed must not reveal the window,
            // and must restore the updated alpha upon un-suppressing.
            [p setWineAlphaValue:0.9];
            assert(p.alphaValue == 0.0);

            [p restoreSteamSurface];
            assert(!p.steamSurfaceSuppressed);
            assert(p.alphaValue == 0.9);
            assert(p.ignoresMouseEvents == (BOOL)im);
            assert(p.hasShadow == (BOOL)hs);
            assert(p.contentView.needsDisplayCount == drawsBefore + 1);
        }
    }

    // 7. Dropped-miniaturize retry path (allowRetry:YES) + Dock restoreFromSuppressedSteamMinimize
    p.alphaValue = 1.0;
    p.ignoresMouseEvents = NO;
    p.hasShadow = YES;
    p.isMiniaturized = NO;
    p.styleMask = 0;
    p.testSteamMinimizing = YES;
    p.superMiniaturizeCount = 0;
    [p checkSteamMiniatureWithRetry:YES];
    assert(timer_count() == 2);

    // 250ms timer: not miniaturized yet -> adds Miniaturizable and retries [super miniaturize:nil]
    fire_next();
    assert((p.styleMask & NSWindowStyleMaskMiniaturizable) != 0);
    assert(p.superMiniaturizeCount == 1);
    assert(!p.steamSurfaceSuppressed);

    // 650ms timer: still onscreen -> suppresses stale surface
    fire_next();
    assert(p.steamSurfaceSuppressed);
    assert(p.alphaValue == 0.0 && p.ignoresMouseEvents && !p.hasShadow);

    // Dock reopen via restoreFromSuppressedSteamMinimize restores everything and notifies Wine
    [p restoreFromSuppressedSteamMinimize];
    assert(!p.steamSurfaceSuppressed);
    assert(!p.testSteamMinimizing);
    assert(p.alphaValue == 1.0 && !p.ignoresMouseEvents && p.hasShadow);
    assert(p.unminimizeEventCount == 1);
    assert(p.orderFrontActivateCount == 1);

    puts("PASS Steam minimize eligibility, opt-out, retry, suppression, alpha deferral and restoration");
    return 0;
}}
'''

with tempfile.TemporaryDirectory() as folder:
    exe = Path(folder) / "steam-minimize-test"
    subprocess.run(
        ["clang", "-fno-objc-arc", "-Wall", "-Wextra", "-framework", "AppKit",
         "-x", "objective-c", "-", "-o", str(exe)],
        input=source.replace("IVARS", ivars).replace("METHODS", driver),
        text=True,
        check=True,
    )
    subprocess.run([str(exe)], check=True)
