// Minimal native macOS launcher binary copied into user-generated Siliconium
// game shortcut apps (<Game>.app/Contents/MacOS/Launcher).
//
// Reads "SiliconiumLaunchURL" (a siliconium:// URL) from its own Info.plist and
// hands it directly to Siliconium.app via NSWorkspace so TCC permissions
// (microphone, Bluetooth Input Monitoring), macOS Game Mode, display-mode
// restoration and single-instance protection all stay with Siliconium.app.
#import <AppKit/AppKit.h>

static NSURL *findInstalledSiliconium(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *candidates = @[
        @"/Applications/Siliconium.app",
        [NSHomeDirectory() stringByAppendingPathComponent:@"Applications/Siliconium.app"]
    ];
    for (NSString *path in candidates) {
        if ([fm fileExistsAtPath:path]) {
            return [NSURL fileURLWithPath:path isDirectory:YES];
        }
    }
    return nil;
}

static void showMissingAlert(NSString *detail) {
    NSApplication *app = [NSApplication sharedApplication];
    [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
    [app activateIgnoringOtherApps:YES];
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = @"Siliconium could not be opened";
    alert.informativeText = detail;
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
}

int main(int argc, const char *argv[]) {
    (void)argc;
    (void)argv;
    @autoreleasepool {
        NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
        NSString *raw = [info objectForKey:@"SiliconiumLaunchURL"];
        if (![raw isKindOfClass:[NSString class]] || raw.length == 0) {
            showMissingAlert(@"This shortcut is missing its launch link. Create it again from Siliconium.");
            return 1;
        }
        NSURL *url = [NSURL URLWithString:raw];
        if (!url || ![[url.scheme lowercaseString] isEqualToString:@"siliconium"]) {
            showMissingAlert(@"This shortcut has an invalid launch link. Create it again from Siliconium.");
            return 1;
        }

        NSWorkspace *ws = [NSWorkspace sharedWorkspace];
        // Prefer an already-running Siliconium instance, then /Applications/Siliconium.app,
        // then whatever LaunchServices has registered for siliconium://.
        NSArray<NSRunningApplication *> *running =
            [NSRunningApplication runningApplicationsWithBundleIdentifier:@"io.github.siliconium"];
        BOOL isRunning = (running.count > 0);
        NSURL *handler = nil;
        if (isRunning && running.firstObject.bundleURL) {
            handler = running.firstObject.bundleURL;
        }
        if (!handler) {
            handler = findInstalledSiliconium();
        }
        if (!handler) {
            handler = [ws URLForApplicationToOpenURL:url];
        }
        if (!handler) {
            showMissingAlert(@"Siliconium.app was not found. Open Siliconium once from Applications, then try this shortcut again.");
            return 1;
        }

        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        __block NSError *openError = nil;
        NSWorkspaceOpenConfiguration *cfg = [NSWorkspaceOpenConfiguration configuration];
        cfg.activates = NO;
        // When launching Siliconium cold, also pass the URL on argv so Siliconium
        // receives it immediately in applicationWillFinishLaunching before SwiftUI
        // paints the main window (openURLs also delivers the kAEGetURL AppleEvent).
        if (!isRunning) {
            cfg.arguments = @[@"--play-url", url.absoluteString];
        }

        [ws openURLs:@[url]
            withApplicationAtURL:handler
            configuration:cfg
            completionHandler:^(NSRunningApplication *app, NSError *error) {
                (void)app;
                openError = error;
                dispatch_semaphore_signal(sem);
            }];

        long timedOut = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)));
        if (timedOut != 0) {
            showMissingAlert(@"Siliconium took too long to respond. Open Siliconium once from Applications, then try this shortcut again.");
            return 1;
        }
        if (openError) {
            showMissingAlert(openError.localizedDescription ?: @"Open Siliconium once and try this shortcut again.");
            return 1;
        }
        return 0;
    }
}
