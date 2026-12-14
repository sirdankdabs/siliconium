"""Compile and exercise the trial driver's actual methods with no window server or Steam."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
patch = (root / "engine/experimental/wine-winemac-steam-minimize.patch").read_text()
def fragment(start, end):
    rows = patch[patch.index(start):patch.index(end)].splitlines()
    return "\n".join(row[1:] for row in rows if row.startswith(("+", " ")))


ivars = fragment("+    NSUInteger steamMinimizeGeneration;", "     BOOL pendingOrderOut;")
driver = fragment("+    - (void) restoreSteamSurface", "     - (void) setMacDrvState:")
assert "dispatch_after" in driver

source = r'''
#import <AppKit/AppKit.h>
#include <unistd.h>
#include <assert.h>
static NSString *program = @"C:\\Steam\\steamwebhelper.exe";
static BOOL stage, shown = YES;
static int owner, layer, major = 27;
static dispatch_block_t deferred;
static BOOL stage_manager_enabled(void) { return stage; }
@interface Process : NSObject
@property (readonly) NSOperatingSystemVersion operatingSystemVersion;
@property (readonly) NSURL *executableURL;
@end
@implementation Process
+ (Process *)processInfo { return [[Process new] autorelease]; }
+ (Process *)currentApplication { return [[Process new] autorelease]; }
- (NSURL *)executableURL { return [NSURL fileURLWithPath:@"/wine"]; }
- (NSArray *)arguments { return @[program, @"steamwebhelper.exe"]; }
- (NSOperatingSystemVersion)operatingSystemVersion { return (NSOperatingSystemVersion){major,0,0}; }
@end
static CFArrayRef listing(CGWindowListOption option, CGWindowID number) {
    return (CFArrayRef)CFBridgingRetain(@[@{(NSString *)kCGWindowIsOnscreen:@(shown),
        (NSString *)kCGWindowNumber:@(number), (NSString *)kCGWindowOwnerPID:@(owner),
        (NSString *)kCGWindowLayer:@(layer)}]);
}
#define NSRunningApplication Process
#define NSProcessInfo Process
#define CGWindowListCopyWindowInfo listing
#define dispatch_after(t,q,b) deferred = [b copy]
@interface Panel : NSObject {
IVARS
}
@property BOOL disabled, floating, noForeground, isMiniaturized, ignoresMouseEvents;
@property NSInteger windowNumber, styleMask;
@property CGFloat alphaValue;
@property (strong) id parentWindow;
@end
@implementation Panel
METHODS
@end
static void fire(void) { assert(deferred); deferred(); [deferred release]; deferred = nil; }
int main(void) { @autoreleasepool {
    Panel *p = [Panel new];
    p.windowNumber = 3675; p.alphaValue = 0.75; p.isMiniaturized = YES;
    owner = getpid();
    unsetenv("SIL_STEAM_MINIMIZE_FIX");
    [p checkSteamMiniature]; assert(!deferred);
    setenv("SIL_STEAM_MINIMIZE_FIX", "1", 1);
    major = 26; [p checkSteamMiniature]; assert(!deferred); major = 27;
    stage = YES; [p checkSteamMiniature]; assert(!deferred); stage = NO;
    p.parentWindow = [NSObject new]; [p checkSteamMiniature]; assert(!deferred); p.parentWindow = nil;
    p.styleMask = NSWindowStyleMaskFullScreen; [p checkSteamMiniature]; assert(!deferred); p.styleMask = 0;
    program = @"iw4mp.exe"; [p checkSteamMiniature]; assert(!deferred);
    program = @"C:\\Steam\\SteamWebHelper.EXE";
    [p checkSteamMiniature]; [p restoreSteamSurface]; fire();
    assert(p.alphaValue == 0.75 && !p.ignoresMouseEvents);
    [p checkSteamMiniature]; p.windowNumber++; fire(); assert(p.alphaValue == 0.75);
    [p checkSteamMiniature]; owner++; fire(); assert(p.alphaValue == 0.75); owner--;
    [p checkSteamMiniature]; layer++; fire(); assert(p.alphaValue == 0.75); layer--;
    [p checkSteamMiniature]; shown = NO; fire(); assert(p.alphaValue == 0.75); shown = YES;
    [p checkSteamMiniature]; p.isMiniaturized = NO; fire(); assert(p.alphaValue == 0.75);
    p.isMiniaturized = YES;
    for (int i=0;i<2;i++) {
        p.ignoresMouseEvents = i;
        [p checkSteamMiniature]; fire(); assert(p.alphaValue == 0 && p.ignoresMouseEvents);
        [p restoreSteamSurface]; assert(p.alphaValue == 0.75 && p.ignoresMouseEvents == i);
    }
    puts("PASS isolated Steam panel eligibility, cancellation, owner, visibility and restoration");
}}
'''
with tempfile.TemporaryDirectory() as folder:
    exe = Path(folder) / "trial"
    subprocess.run(["clang", "-fno-objc-arc", "-framework", "AppKit", "-x", "objective-c",
                    "-", "-o", str(exe)], input=source.replace("IVARS", ivars).replace("METHODS", driver),
                   text=True, check=True)
    subprocess.run([str(exe)], check=True)
