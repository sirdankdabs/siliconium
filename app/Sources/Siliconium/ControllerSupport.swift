import AppKit
import Foundation
import IOKit.hid

/// Bluetooth game controllers on macOS are HID devices behind Input
/// Monitoring (`kTCCServiceListenEvent`). Reading their buttons and sticks
/// needs that permission, and Wine — which reads the controller for every
/// game Siliconium starts — inherits it from this app (the responsible process).
///
/// Wired and USB-dongle controllers do not need it: only the Bluetooth HID
/// service reports `RequiresTCCAuthorization = Yes`. So Siliconium asks only when
/// a Bluetooth gamepad is actually connected and the permission is missing.
enum BluetoothControllerAccess {
    /// Whether this app (and therefore the Wine processes it starts) may read
    /// HID input. On macOS 10.15+ this is the Input Monitoring permission.
    static var isGranted: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    /// Listing HID devices does not open them, so this works without the
    /// permission (and does not trigger a prompt on its own).
    private static func controllers() -> Set<IOHIDDevice> {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        // Gamepads (DualShock 4, DualSense, Xbox), but also controllers that
        // describe themselves as a joystick or multi-axis controller (Switch
        // Pro, Joy-Con, many 8BitDo and third-party pads).
        let usages = [kHIDUsage_GD_GamePad, kHIDUsage_GD_Joystick, kHIDUsage_GD_MultiAxisController]
        let matches: [[String: Any]] = usages.map {
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: $0]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)
        return IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
    }

    /// Wine exposes both families through XInput. Use the Mac's device
    /// identity at launch, before that distinction is lost. For ambiguous
    /// configurations leave IW-Pad's existing gpad_ps_glyphs setting alone.
    static func wawButtonIcons(preference: String?) -> String? {
        if preference == "xbox" || preference == "playstation" { return preference }
        let vendors = Set(controllers().map {
            (IOHIDDeviceGetProperty($0, kIOHIDVendorIDKey as CFString) as? NSNumber)?.intValue ?? 0
        })
        if vendors == [0x054c] { return "playstation" }
        if vendors == [0x045e] { return "xbox" }
        return nil
    }

    /// Names of the game controllers currently connected over Bluetooth.
    static func connected() -> [String] {
        let names = controllers().compactMap { device -> String? in
            // A wireless controller reports "Bluetooth", or "Bluetooth Low
            // Energy" (Xbox Series X|S and other BLE pads); wired and USB
            // dongles report "USB" and need no permission.
            guard let transport = IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String,
                  transport.hasPrefix("Bluetooth")
            else { return nil }
            return IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String
                ?? "Bluetooth controller"
        }
        // One controller can expose several matching interfaces.
        return Array(Set(names)).sorted()
    }

    /// Opens System Settings → Privacy & Security → Input Monitoring.
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Third-party apps currently holding an active (filtering) CGEventTap on
    /// left/right mouse-drag events (`kCGSessionEventTap` or `kCGHIDEventTap`).
    /// Such taps (e.g. window switchers or mouse gesture utilities) can stall
    /// 1000 Hz ADS + shoot drag streams by 50–100 ms unless Siliconium reads
    /// raw mouse deltas directly from IOHIDManager (which requires Input
    /// Monitoring). Querying `CGGetEventTapList` needs no permission.
    static func conflictingMouseTapApps() -> [String] {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success, count > 0 else { return [] }
        var taps = Array(repeating: CGEventTapInformation(), count: Int(count))
        guard CGGetEventTapList(count, &taps, &count) == .success else { return [] }

        let dragMask: UInt64 = (1 << CGEventType.leftMouseDragged.rawValue)
                             | (1 << CGEventType.rightMouseDragged.rawValue)
        let myPid = ProcessInfo.processInfo.processIdentifier
        var names: [String] = []
        for tap in taps.prefix(Int(count)) {
            guard tap.enabled,
                  tap.options == .defaultTap,
                  tap.tapPoint == .cgSessionEventTap || tap.tapPoint == .cghidEventTap,
                  (tap.eventsOfInterest & dragMask) != 0,
                  tap.tappingProcess != myPid
            else { continue }
            guard let app = NSRunningApplication(processIdentifier: tap.tappingProcess) else { continue }
            if let bid = app.bundleIdentifier, bid.hasPrefix("com.apple.") { continue }
            let name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? "A mouse utility"
            if !names.contains(name) { names.append(name) }
        }
        return names.sorted()
    }
}

extension AppState {
    /// Explains the Bluetooth permission, but only if it is actually needed:
    /// a Bluetooth gamepad is connected and Input Monitoring is not granted.
    /// `force` is for the Settings button (shows the explanation or the
    /// current state even when no controller is connected).
    func checkBluetoothController(force: Bool = false) {
        if BluetoothControllerAccess.isGranted {
            // The permission was just granted (from our prompt or from System
            // Settings): reopen Siliconium so every game it starts inherits it.
            if didRequestBluetoothAccess && !didRelaunchForBluetooth {
                relaunchForBluetoothController()
                return
            }
            guard force else { return }
            let alert = NSAlert()
            alert.icon = NSImage(systemSymbolName: "gamecontroller.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 44, weight: .regular))
            alert.messageText = "Bluetooth controllers are ready"
            alert.informativeText = """
                Input Monitoring is on for Siliconium. Connect your controller before starting the game.

                Wired and USB-dongle controllers work without this permission.
                """
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }

        let controllers = BluetoothControllerAccess.connected()
        let mouseTaps = BluetoothControllerAccess.conflictingMouseTapApps()
        guard force || !controllers.isEmpty || !mouseTaps.isEmpty else { return }
        // Ask once per app run; the Settings button can ask again.
        guard force || !didOfferBluetoothAccess else { return }
        didOfferBluetoothAccess = true
        didRequestBluetoothAccess = true

        let alert = NSAlert()
        if let name = controllers.first {
            alert.icon = NSImage(systemSymbolName: "gamecontroller.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 44, weight: .regular))
            alert.messageText = "Use your \(name) with Siliconium?"
            alert.informativeText = """
                macOS needs your OK once so Siliconium and its games can read wireless controllers (Input Monitoring). Wired and USB-dongle controllers don't need it.

                Click Allow. If System Settings opens, turn on Siliconium there: Siliconium reopens by itself, ready to play.
                """
        } else if let tapApp = mouseTaps.first {
            alert.icon = NSImage(systemSymbolName: "computermouse.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 44, weight: .regular))
            alert.messageText = "Prevent mouse jumps with \(tapApp)?"
            alert.informativeText = """
                \(tapApp) intercepts mouse drag events, which can make aiming jump during fast aim + shoot.

                Allow Input Monitoring once so Siliconium reads your mouse directly from USB/HID (bypassing \(tapApp)), or turn off mouse-drag / window-switching hooks in \(tapApp).
                """
        } else {
            alert.icon = NSImage(systemSymbolName: "gamecontroller.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 44, weight: .regular))
            alert.messageText = "Use a Bluetooth controller"
            alert.informativeText = """
                macOS needs your OK once so Siliconium and its games can read wireless controllers (Input Monitoring). Wired and USB-dongle controllers don't need it.

                Click Allow. If System Settings opens, turn on Siliconium there: Siliconium reopens by itself, ready to play.
                """
        }
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        // IOHIDRequestAccess shows macOS's own prompt. Do it off the main
        // thread: the call waits for the user, and the window must not freeze.
        DispatchQueue.global(qos: .userInitiated).async {
            let granted = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            Task { @MainActor in
                if granted {
                    // Reopen the app so the permission belongs to a clean
                    // process before any game starts (the same as the update).
                    self.relaunchForBluetoothController()
                } else {
                    // macOS shows its prompt only once: after an earlier "Don't
                    // Allow" it answers no at once. Go straight to the switch.
                    BluetoothControllerAccess.openSettings()
                    self.waitForInputMonitoring()
                }
            }
        }
    }

    /// Watches for the Input Monitoring switch (up to 5 minutes) and reopens
    /// the app as soon as it is on, so the player never has to come back and
    /// start over.
    func waitForInputMonitoring() {
        Task { @MainActor in
            for _ in 0..<300 {
                try? await Task.sleep(for: .seconds(1))
                if BluetoothControllerAccess.isGranted {
                    NSApp.activate(ignoringOtherApps: true)
                    self.relaunchForBluetoothController()
                    return
                }
            }
        }
    }

    /// Reopens Siliconium once the permission is granted, so Wine (and every game
    /// it starts) inherits it. A game already running is never killed: it says
    /// to start it again instead.
    func relaunchForBluetoothController() {
        guard !didRelaunchForBluetooth else { return }
        didRelaunchForBluetooth = true
        if let running {
            let alert = NSAlert()
            alert.messageText = "Input Monitoring is on"
            alert.informativeText = "Quit \(running.title) and start it again so it can see the Bluetooth controller."
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }
        UserDefaults.standard.set(true, forKey: "siliconiumBluetoothPermissionGranted")
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "sleep 1; open -n \"$0\"", Bundle.main.bundleURL.path]
        try? relaunch.run()
        NSApp.terminate(nil)
    }

    /// After that relaunch: one short confirmation, then the flag is cleared.
    func confirmBluetoothPermissionAfterRelaunch() {
        guard UserDefaults.standard.bool(forKey: "siliconiumBluetoothPermissionGranted") else { return }
        UserDefaults.standard.removeObject(forKey: "siliconiumBluetoothPermissionGranted")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let alert = NSAlert()
            alert.messageText = "Input Monitoring is on"
            alert.informativeText = """
                Input Monitoring is on. Start a game to use wireless controllers and direct raw USB mouse input.

                Wired and USB-dongle controllers work as before.
                """
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }
}
