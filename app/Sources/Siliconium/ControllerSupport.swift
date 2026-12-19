import AppKit
import Foundation
import IOKit.hid

/// Bluetooth game controllers on macOS are HID devices behind Input
/// Monitoring (`kTCCServiceListenEvent`). Reading their buttons and sticks
/// needs that permission, and Wine — which reads the controller for every
/// game Siliconium starts — inherits it from this app (the responsible process).
///
/// Wired and USB-dongle controllers do not need it: only the Bluetooth HID
/// service reports `RequiresTCCAuthorization = Yes`. Players can also opt in
/// ahead of time from the welcome sheet.
enum BluetoothControllerAccess {
    /// Whether this app (and therefore the Wine processes it starts) may read
    /// HID input. On macOS 10.15+ this is the Input Monitoring permission.
    static var status: IOHIDAccessType { IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) }
    static var isGranted: Bool { status == kIOHIDAccessTypeGranted }

    static func requestAccess() async -> Bool {
        // IOHIDRequestAccess can wait for a response. Keep it off the main thread.
        await Task.detached(priority: .userInitiated) {
            IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        }.value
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
    /// identity at launch, before that distinction is lost. For mixed or
    /// unknown setups leave IW-Pad's existing gpad_ps_glyphs setting alone.
    static func wawButtonIcons(preference: String?) -> String? {
        if preference == "xbox" || preference == "playstation" { return preference }
        let vendors = Set(controllers().compactMap {
            (IOHIDDeviceGetProperty($0, kIOHIDVendorIDKey as CFString) as? NSNumber)?.intValue
        }.filter { $0 != 0 })
        if vendors.isEmpty { return nil }
        if vendors == [0x054c] { return "playstation" }
        if !vendors.contains(0x054c) { return "xbox" }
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
    /// Keep hardware-specific help discoverable without putting a modal over
    /// the library on activation, after dismissing Welcome or on an idle timer.
    func refreshInputHelp() {
        guard userSawMainWindow, !isDirectLaunchSession, !showWelcome,
              running == nil, progress == nil, !bo2SessionActive else { return }
        let access = BluetoothControllerAccess.status
        let title: String?
        if didOfferBluetoothAccess || access == kIOHIDAccessTypeGranted {
            title = nil
        } else if !BluetoothControllerAccess.connected().isEmpty {
            if access == kIOHIDAccessTypeDenied {
                let dismissed = UserDefaults.standard.string(forKey: "siliconiumBluetoothDeniedDismissedVersion")
                title = dismissed == appVersion ? nil : "Fix Bluetooth controller access…"
            } else {
                title = "Set up Bluetooth controller…"
            }
        } else if access == kIOHIDAccessTypeUnknown,
                  !BluetoothControllerAccess.conflictingMouseTapApps().isEmpty {
            title = "Prevent mouse jumps…"
        } else {
            title = nil
        }
        if inputHelpTitle != title { inputHelpTitle = title }
    }

    /// Explains the Bluetooth permission, but only if it is actually needed:
    /// a Bluetooth gamepad is connected and Input Monitoring is not granted.
    /// `force` is for the Settings button or help link (shows the explanation or
    /// current state even when no controller is connected).
    func checkBluetoothController(force: Bool = false) {
        let access = BluetoothControllerAccess.status
        if access == kIOHIDAccessTypeGranted {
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
        if !force && access == kIOHIDAccessTypeDenied {
            let dismissed = UserDefaults.standard.string(forKey: "siliconiumBluetoothDeniedDismissedVersion")
            if controllers.isEmpty || dismissed == appVersion { return }
        }
        guard force || !controllers.isEmpty || (access == kIOHIDAccessTypeUnknown && !mouseTaps.isEmpty) else { return }
        // Ask once per app run; the Settings button or help link can ask again.
        guard force || !didOfferBluetoothAccess else { return }
        didOfferBluetoothAccess = true
        inputHelpTitle = nil

        let alert = NSAlert()
        if access == kIOHIDAccessTypeDenied {
            alert.icon = NSImage(systemSymbolName: "gamecontroller.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 44, weight: .regular))
            if let name = controllers.first {
                alert.messageText = "Re-enable Input Monitoring for \(name)?"
            } else {
                alert.messageText = "Re-enable Input Monitoring for Bluetooth controllers"
            }
            alert.informativeText = """
                macOS Input Monitoring is off or outdated for this build of Siliconium (this can happen after updating Siliconium, even if it still looks turned on in System Settings). Wired USB controllers do not need it.

                In System Settings → Privacy & Security → Input Monitoring, select Siliconium, click “−” to remove it, click “+” to add /Applications/Siliconium.app back, turn it on, then fully quit (Cmd+Q) and reopen Siliconium.
                """
            alert.addButton(withTitle: "Open Input Monitoring")
            alert.addButton(withTitle: "Not Now").keyEquivalent = "\u{1b}"
            if alert.runModal() == .alertFirstButtonReturn {
                UserDefaults.standard.removeObject(forKey: "siliconiumBluetoothDeniedDismissedVersion")
                didRequestBluetoothAccess = true
                BluetoothControllerAccess.openSettings()
                waitForInputMonitoring()
            } else {
                UserDefaults.standard.set(appVersion, forKey: "siliconiumBluetoothDeniedDismissedVersion")
            }
            return
        }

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
        didRequestBluetoothAccess = true

        Task {
            if await BluetoothControllerAccess.requestAccess() {
                self.relaunchForBluetoothController()
            } else {
                BluetoothControllerAccess.openSettings()
                self.waitForInputMonitoring()
            }
        }
    }

    /// Synchronous pre-launch guard when a Bluetooth controller is connected without
    /// macOS Input Monitoring. Returns true to continue launching, false to cancel.
    func confirmBluetoothAccessBeforeLaunch() -> Bool {
        guard !BluetoothControllerAccess.isGranted, !didContinueWithoutBluetoothAccess else { return true }
        let controllers = BluetoothControllerAccess.connected()
        guard !controllers.isEmpty else { return true }

        let access = BluetoothControllerAccess.status
        let padName = controllers.first ?? "Bluetooth controller"
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.icon = NSImage(systemSymbolName: "gamecontroller.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 44, weight: .regular))
        if access == kIOHIDAccessTypeDenied {
            alert.messageText = "\(padName) needs updated Input Monitoring"
            alert.informativeText = """
                macOS Input Monitoring is off or outdated for this build of Siliconium (after an app update, Siliconium may still look turned on even though macOS revoked it). Without it, Bluetooth controllers will not respond in-game.

                Choose Open Input Monitoring, remove Siliconium with “−”, re-add /Applications/Siliconium.app with “+”, toggle it on, and Siliconium will reopen ready to play. Wired USB controllers work without this permission.
                """
        } else {
            alert.messageText = "Allow Input Monitoring for \(padName)?"
            alert.informativeText = """
                macOS requires Input Monitoring so games started by Siliconium can read Bluetooth controllers. Without it, your controller will not respond in-game.

                Choose Open Input Monitoring to grant access and reopen Siliconium ready to play, or Continue Anyway to play with keyboard/mouse or a wired controller.
                """
        }
        alert.addButton(withTitle: "Open Input Monitoring")
        alert.addButton(withTitle: "Continue Anyway")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            didOfferBluetoothAccess = true
            didRequestBluetoothAccess = true
            inputHelpTitle = nil
            UserDefaults.standard.removeObject(forKey: "siliconiumBluetoothDeniedDismissedVersion")
            if access == kIOHIDAccessTypeUnknown {
                Task {
                    if await BluetoothControllerAccess.requestAccess() {
                        self.relaunchForBluetoothController()
                    } else {
                        BluetoothControllerAccess.openSettings()
                        self.waitForInputMonitoring()
                    }
                }
            } else {
                BluetoothControllerAccess.openSettings()
                waitForInputMonitoring()
            }
            return false
        case .alertSecondButtonReturn:
            didContinueWithoutBluetoothAccess = true
            didOfferBluetoothAccess = true
            inputHelpTitle = nil
            logStore.append("Input Monitoring is off; continuing launch without Bluetooth controller HID access.")
            return true
        default:
            return false
        }
    }

    /// Watches for the Input Monitoring switch (up to 5 minutes) and reopens
    /// the app as soon as it is on, so the player never has to come back and
    /// start over.
    func waitForInputMonitoring() {
        inputMonitoringTask?.cancel()
        inputMonitoringTask = Task { @MainActor [weak self] in
            for _ in 0..<300 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                if BluetoothControllerAccess.isGranted {
                    self.inputMonitoringTask = nil
                    NSApp.activate(ignoringOtherApps: true)
                    self.relaunchForBluetoothController()
                    return
                }
            }
            self?.inputMonitoringTask = nil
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
