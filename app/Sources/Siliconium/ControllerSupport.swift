import AppKit
import ApplicationServices
import AVFoundation
import Foundation
import IOKit.hid
import SwiftUI

/// Bluetooth game controllers on macOS are HID devices behind Input
/// Monitoring (`kTCCServiceListenEvent`). Reading their buttons and sticks
/// needs that permission, and Wine — which reads the controller for every
/// game Siliconium starts — inherits it from this app (the responsible process).
///
/// Wired and USB-dongle controllers do not need it unless IOKit explicitly
/// marks `RequiresTCCAuthorization = Yes`. Players can also opt in ahead of
/// time from the welcome sheet or Controller settings.
enum BluetoothControllerAccess {
    /// Whether this app (and therefore the Wine processes it starts) may read
    /// HID input. On macOS 10.15+ this is the Input Monitoring permission.
    static var status: IOHIDAccessType { IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) }
    static var isGranted: Bool { status == kIOHIDAccessTypeGranted }
    static var isAccessibilityGranted: Bool { AXIsProcessTrusted() }

    static var accessState: ControllerAccessState {
        switch status {
        case kIOHIDAccessTypeGranted: .granted
        case kIOHIDAccessTypeDenied: .denied
        default: .unknown
        }
    }

    static var appLocation: AppBundleLocation { AppBundleLocation.current() }

    static var diagnosis: ControllerAccessDiagnosis {
        ControllerDiagnostics.diagnose(
            inputMonitoring: accessState,
            accessibilityGranted: isAccessibilityGranted,
            location: appLocation
        )
    }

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

    /// Non-reversible local-only FNV-1a 64-bit hash so identical physical controllers
    /// stay distinct during HID deduplication without retaining raw MACs or serials.
    private static func hashedPhysicalID(for device: IOHIDDevice) -> String? {
        let rawKey: String?
        if let unique = (IOHIDDeviceGetProperty(device, kIOHIDPhysicalDeviceUniqueIDKey as CFString) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !unique.isEmpty {
            rawKey = "u:\(unique)"
        } else if let loc = (IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? NSNumber)?.int64Value,
                  loc != 0 {
            rawKey = "l:\(loc)"
        } else {
            rawKey = nil
        }
        guard let rawKey else { return nil }
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in rawKey.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }

    /// All currently connected game controllers (both USB and Bluetooth),
    /// deduplicated across HID interfaces.
    static func connectedAll() -> [ConnectedController] {
        let raw: [ConnectedController] = controllers().map { device in
            let name = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String) ?? ""
            let vid = (IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? NSNumber)?.intValue ?? 0
            let pid = (IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? NSNumber)?.intValue ?? 0
            let transport = (IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String) ?? ""
            let reqTCC = (IOHIDDeviceGetProperty(device, "RequiresTCCAuthorization" as CFString) as? NSNumber)?.boolValue
            let physID = hashedPhysicalID(for: device)
            return ConnectedController(
                name: name,
                vendorID: vid,
                productID: pid,
                transport: transport,
                requiresTCCProperty: reqTCC,
                physicalID: physID
            )
        }
        return ControllerDiagnostics.deduplicated(raw)
    }

    /// Connected game controllers whose macOS HID interface requires Input
    /// Monitoring (Bluetooth / BLE or `RequiresTCCAuthorization == true`).
    static func connectedRequiringTCC() -> [ConnectedController] {
        connectedAll().filter(\.requiresInputMonitoring)
    }

    /// Known third-party USB/Bluetooth controller vendors that ship licensed
    /// PlayStation-layout gamepads (HORI, Nacon/BigBen, Razer, PDP/Victrix,
    /// PowerA, Brook/Zeroplus, Mad Catz, Gioteck, Snakebyte, Qanba, Scuf/Corsair,
    /// Thrustmaster, Astro/Logitech). These vendors also ship Xbox/Switch pads,
    /// so PlayStation glyph classification checks product-name hints as well.
    private static let thirdPartyPlayStationVendors: Set<Int> = [
        0x0f0d, // HORI
        0x146b, // BigBen / Nacon
        0x3285, // Nacon
        0x1532, // Razer
        0x0e6f, // PDP / Victrix
        0x20d6, // PowerA
        0x0c12, // Zeroplus / Brook
        0x0738, // Mad Catz
        0x25f0, // Gioteck
        0x20bc, // Snakebyte
        0x2c22, // Qanba
        0x2e95, // Scuf / Corsair
        0x044f, // Thrustmaster
        0x9886, // Astro Gaming (C40 TR)
    ]

    /// True when `name` contains `token` separated by non-alphanumeric boundaries
    /// (prevents false matches like "fps4" matching "ps4").
    private static func containsWord(_ token: String, in lowercasedName: String) -> Bool {
        let parts = lowercasedName.split { !$0.isLetter && !$0.isNumber }
        return parts.contains { $0 == token }
    }

    /// Classify a connected controller's button glyph style (`"playstation"` or
    /// `"xbox"`) from its macOS HID identity before Wine maps it onto XInput.
    static func buttonIconStyle(for controller: ConnectedController) -> String? {
        if controller.vendorID == 0x054c || controller.family == .playstation {
            return "playstation"
        }
        let lower = controller.name.lowercased()
        let hasPSWord = lower.contains("dualshock")
            || lower.contains("dualsense")
            || lower.contains("playstation")
            || containsWord("ps4", in: lower)
            || containsWord("ps5", in: lower)
            || containsWord("ps3", in: lower)
        if hasPSWord {
            return "playstation"
        }
        if thirdPartyPlayStationVendors.contains(controller.vendorID) {
            let thirdPartyPSModels = [
                "raiju", "revolution", "onyx", "horipad fps", "fighting commander",
                "scuf impact", "scuf infinity", "scuf reflex", "victrix pro bfg",
                "c40 tr", "wolverine v2 pro", "tac pro",
            ]
            if thirdPartyPSModels.contains(where: { lower.contains($0) }) {
                return "playstation"
            }
        }
        if controller.vendorID != 0 || !lower.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "xbox"
        }
        return nil
    }

    /// Wine exposes PlayStation, Xbox, Nintendo, and generic controllers through
    /// XInput. Use the Mac's HID identity at launch before that distinction is
    /// lost. For mixed or unknown setups leave IW-Pad's `gpad_ps_glyphs` alone.
    static func iwPadButtonIcons(preference: String?, controllers: [ConnectedController]) -> String? {
        if let pref = preference?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           pref == "xbox" || pref == "playstation" {
            return pref
        }
        let styles = Set(controllers.compactMap(buttonIconStyle(for:)))
        if styles.isEmpty { return nil }
        if styles == ["playstation"] { return "playstation" }
        if styles == ["xbox"] { return "xbox" }
        return nil
    }

    static func iwPadButtonIcons(preference: String?) -> String? {
        iwPadButtonIcons(preference: preference, controllers: connectedAll())
    }

    static func wawButtonIcons(preference: String?) -> String? {
        iwPadButtonIcons(preference: preference)
    }

    /// Display names of currently connected controllers that require Input Monitoring.
    static func connected() -> [String] {
        Array(Set(connectedRequiringTCC().map(\.displayName))).sorted()
    }

    /// Compact privacy-safe summary for `SIL_CONTROLLERS` and diagnostic logs.
    static func diagnosticsSummary() -> String {
        ControllerDiagnostics.summary(
            controllers: connectedAll(),
            location: appLocation,
            inputMonitoringGranted: isGranted,
            accessibilityGranted: isAccessibilityGranted
        )
    }

    /// Opens System Settings → Privacy & Security → Input Monitoring.
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Opens `/Applications` in Finder so the user can move a translocated or
    /// disk-image copy of Siliconium.app into Applications first.
    static func openApplicationsFolder() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications"))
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

/// macOS Microphone (`kTCCServiceMicrophone`) access helper.
/// Reading `state` never prompts; calling `requestAccess()` happens only from
/// Siliconium's Permissions UI or before fullscreen Wine launches when the
/// player explicitly opted in.
enum MicrophoneAccess {
    static var rawStatus: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    static var state: MicAuthorizationState {
        switch rawStatus {
        case .authorized: .authorized
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .denied
        }
    }

    static var isAuthorized: Bool { state == .authorized }

    static func requestAccess() async -> Bool {
        await withCheckedContinuation { cont in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                cont.resume(returning: granted)
            }
        }
    }

    /// Opens System Settings → Privacy & Security → Microphone.
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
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

    /// Explains the Bluetooth permission and shows live connected controllers
    /// in a clean sheet. `force` is for the Settings button, banner, or help link.
    func checkBluetoothController(force: Bool = false) {
        let access = BluetoothControllerAccess.status
        if access == kIOHIDAccessTypeGranted, didRequestBluetoothAccess, !didRelaunchForBluetooth {
            relaunchForBluetoothController()
            return
        }
        if !force {
            if access == kIOHIDAccessTypeGranted { return }
            let controllers = BluetoothControllerAccess.connected()
            let mouseTaps = BluetoothControllerAccess.conflictingMouseTapApps()
            if access == kIOHIDAccessTypeDenied {
                let dismissed = UserDefaults.standard.string(forKey: "siliconiumBluetoothDeniedDismissedVersion")
                if controllers.isEmpty || dismissed == appVersion { return }
            }
            guard !controllers.isEmpty || (access == kIOHIDAccessTypeUnknown && !mouseTaps.isEmpty) else { return }
            guard !didOfferBluetoothAccess else { return }
            didOfferBluetoothAccess = true
            inputHelpTitle = nil
        }
        showControllerHelpSheet = true
    }

    /// Triggers macOS Input Monitoring setup without racing System Settings on
    /// top of Apple's own "Keystroke Receiving" dialog when status is unknown.
    func requestInputMonitoringFromUI() {
        guard !BluetoothControllerAccess.appLocation.needsMoveToApplications else {
            BluetoothControllerAccess.openApplicationsFolder()
            return
        }
        let access = BluetoothControllerAccess.status
        if access == kIOHIDAccessTypeGranted {
            relaunchForBluetoothController()
            return
        }
        UserDefaults.standard.removeObject(forKey: "siliconiumBluetoothDeniedDismissedVersion")
        didRequestBluetoothAccess = true
        awaitingInputMonitoringRelaunch = true
        if access == kIOHIDAccessTypeUnknown {
            Task { @MainActor [weak self] in
                let granted = await BluetoothControllerAccess.requestAccess()
                guard let self else { return }
                if granted || BluetoothControllerAccess.isGranted {
                    self.relaunchForBluetoothController()
                } else {
                    self.waitForInputMonitoring()
                }
            }
        } else {
            BluetoothControllerAccess.openSettings()
            waitForInputMonitoring()
        }
    }

    /// Opens System Settings → Privacy & Security → Input Monitoring directly
    /// and starts polling in case macOS flips the live check without a restart.
    func openInputMonitoringSettingsFromUI() {
        guard !BluetoothControllerAccess.appLocation.needsMoveToApplications else {
            BluetoothControllerAccess.openApplicationsFolder()
            return
        }
        UserDefaults.standard.removeObject(forKey: "siliconiumBluetoothDeniedDismissedVersion")
        didRequestBluetoothAccess = true
        awaitingInputMonitoringRelaunch = true
        BluetoothControllerAccess.openSettings()
        waitForInputMonitoring()
    }

    /// Synchronous pre-launch guard when a Bluetooth controller (or any device
    /// requiring TCC) is connected without macOS Input Monitoring. Returns true
    /// to continue launching, false to cancel.
    func confirmBluetoothAccessBeforeLaunch() -> Bool {
        guard !BluetoothControllerAccess.isGranted, !didContinueWithoutBluetoothAccess else { return true }
        let tccControllers = BluetoothControllerAccess.connectedRequiringTCC()
        guard !tccControllers.isEmpty else { return true }

        let diagnosis = BluetoothControllerAccess.diagnosis
        let padName = tccControllers.first?.displayName ?? "Bluetooth controller"
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.icon = NSImage(systemSymbolName: "gamecontroller.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 44, weight: .regular))

        switch diagnosis {
        case .moveAppToApplications(let location):
            let source = location == .mountedDiskImage ? "a mounted disk image" : "a temporary translocated location"
            alert.messageText = "Move Siliconium to Applications for \(padName)"
            alert.informativeText = """
                Siliconium is currently running from \(source). macOS cannot save Input Monitoring permissions for apps outside /Applications, so \(padName) over Bluetooth will not respond in-game.

                Drag Siliconium.app into /Applications, open it from there, and allow Input Monitoring, or connect \(padName) with a USB cable to play right away.
                """
            alert.addButton(withTitle: "Open Applications Folder")
            alert.addButton(withTitle: "Continue Anyway (USB / Keyboard)")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"

            switch alert.runModal() {
            case .alertFirstButtonReturn:
                BluetoothControllerAccess.openApplicationsFolder()
                return false
            case .alertSecondButtonReturn:
                didContinueWithoutBluetoothAccess = true
                logStore.append("Siliconium is running from a non-Applications location; continuing launch without Bluetooth controller HID access.")
                return true
            default:
                return false
            }

        case .ready:
            return true

        case .accessibilityInsteadOfInputMonitoring(let accessState):
            if awaitingInputMonitoringRelaunch {
                alert.messageText = "Reopen Siliconium for \(padName)?"
                alert.informativeText = """
                    Accessibility is turned on for Siliconium, but Bluetooth controllers require Input Monitoring (not Accessibility).

                    If you just turned on Siliconium in System Settings → Privacy & Security → Input Monitoring, choose Quit & Reopen Siliconium so macOS applies the permission to this session.
                    """
                alert.addButton(withTitle: "Quit & Reopen Siliconium")
                alert.addButton(withTitle: "Open Input Monitoring Settings")
                alert.addButton(withTitle: "Continue Anyway (USB / Keyboard)")
                alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
                switch alert.runModal() {
                case .alertFirstButtonReturn:
                    relaunchForBluetoothController()
                    return false
                case .alertSecondButtonReturn:
                    openInputMonitoringSettingsFromUI()
                    return false
                case .alertThirdButtonReturn:
                    didContinueWithoutBluetoothAccess = true
                    didOfferBluetoothAccess = true
                    inputHelpTitle = nil
                    logStore.append("Input Monitoring is off (Accessibility is on); continuing launch without Bluetooth controller HID access.")
                    return true
                default:
                    return false
                }
            }
            alert.messageText = "\(padName) needs Input Monitoring (not Accessibility)"
            let extra = accessState == .denied
                ? "If Siliconium is already listed in Input Monitoring after an app update, select it, click \"-\" to remove it, then click \"+\" to add /Applications/Siliconium.app back."
                : "macOS labels Input Monitoring as \"Keystroke Receiving\" in its prompt. Siliconium only uses it for Bluetooth controllers and direct mouse input."
            alert.informativeText = """
                Accessibility is turned on for Siliconium, but macOS requires Privacy & Security > Input Monitoring so games can read Bluetooth PlayStation, Xbox and Switch controllers.

                \(extra) After turning it on, quit and reopen Siliconium. Wired USB controllers work without this permission.
                """
            alert.addButton(withTitle: "Open Input Monitoring Settings")
            alert.addButton(withTitle: "Continue Anyway (USB / Keyboard)")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                didOfferBluetoothAccess = true
                inputHelpTitle = nil
                openInputMonitoringSettingsFromUI()
                return false
            case .alertSecondButtonReturn:
                didContinueWithoutBluetoothAccess = true
                didOfferBluetoothAccess = true
                inputHelpTitle = nil
                logStore.append("Input Monitoring is off (Accessibility is on); continuing launch without Bluetooth controller HID access.")
                return true
            default:
                return false
            }

        case .needsInputMonitoringReadd, .needsInputMonitoring:
            if awaitingInputMonitoringRelaunch {
                alert.messageText = "Reopen Siliconium for \(padName)?"
                alert.informativeText = """
                    macOS caches Input Monitoring per app session, so turning on Siliconium in System Settings → Privacy & Security → Input Monitoring only takes effect after reopening Siliconium.

                    If you already enabled Siliconium there (after an update: remove with “−” and re-add /Applications/Siliconium.app with “+”), choose Quit & Reopen Siliconium.
                    """
                alert.addButton(withTitle: "Quit & Reopen Siliconium")
                alert.addButton(withTitle: "Open Input Monitoring Settings")
                alert.addButton(withTitle: "Continue Anyway (USB / Keyboard)")
                alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
                switch alert.runModal() {
                case .alertFirstButtonReturn:
                    relaunchForBluetoothController()
                    return false
                case .alertSecondButtonReturn:
                    openInputMonitoringSettingsFromUI()
                    return false
                case .alertThirdButtonReturn:
                    didContinueWithoutBluetoothAccess = true
                    didOfferBluetoothAccess = true
                    inputHelpTitle = nil
                    logStore.append("Input Monitoring is off; continuing launch without Bluetooth controller HID access.")
                    return true
                default:
                    return false
                }
            }

            if diagnosis == .needsInputMonitoringReadd {
                alert.messageText = "\(padName) needs updated Input Monitoring"
                alert.informativeText = """
                    macOS Input Monitoring is off or outdated for this build of Siliconium (after an app update, Siliconium may still appear turned on even though macOS revoked it). Without it, \(padName) over Bluetooth will not respond in-game.

                    Choose Open Input Monitoring Settings, select Siliconium, click "-" to remove it, click "+" to add /Applications/Siliconium.app back, turn it on, then quit and reopen Siliconium. Wired USB controllers work without this permission.
                    """
                alert.addButton(withTitle: "Open Input Monitoring Settings")
            } else {
                alert.messageText = "Allow Input Monitoring for \(padName)?"
                alert.informativeText = """
                    macOS requires Privacy & Security > Input Monitoring (labeled "Keystroke Receiving" in Apple's prompt) so games started by Siliconium can read Bluetooth PlayStation, Xbox and Switch controllers.

                    Choose Open Input Monitoring Settings, enable Siliconium, then reopen Siliconium, or plug \(padName) in over USB to play without this permission.
                    """
                alert.addButton(withTitle: "Open Input Monitoring Settings")
            }
            alert.addButton(withTitle: "Continue Anyway (USB / Keyboard)")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"

            switch alert.runModal() {
            case .alertFirstButtonReturn:
                didOfferBluetoothAccess = true
                inputHelpTitle = nil
                requestInputMonitoringFromUI()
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
    }

    /// Watches for the Input Monitoring switch (up to 5 minutes) and reopens
    /// the app as soon as it is on, so the player never has to come back and
    /// start over when macOS updates the permission live.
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

    /// Reopens Siliconium once the permission is granted (or requested after
    /// toggling in System Settings), so Wine inherits the fresh TCC token.
    /// Never relaunches a translocated or disk-image copy, and never kills a
    /// running game.
    func relaunchForBluetoothController() {
        if BluetoothControllerAccess.appLocation.needsMoveToApplications {
            let alert = NSAlert()
            alert.messageText = "Move Siliconium to Applications first"
            alert.informativeText = "Siliconium is running from a disk image or temporary folder. Drag Siliconium.app into /Applications and open it from there before enabling Input Monitoring."
            alert.addButton(withTitle: "Open Applications Folder")
            alert.addButton(withTitle: "OK")
            if alert.runModal() == .alertFirstButtonReturn {
                BluetoothControllerAccess.openApplicationsFolder()
            }
            return
        }
        guard !didRelaunchForBluetooth else { return }
        didRelaunchForBluetooth = true
        if let running {
            let alert = NSAlert()
            alert.messageText = "Input Monitoring updated"
            alert.informativeText = "Quit \(running.title), then quit and reopen Siliconium so the game can see your Bluetooth controller."
            alert.addButton(withTitle: "OK")
            alert.runModal()
            didRelaunchForBluetooth = false
            return
        }
        UserDefaults.standard.set(true, forKey: "siliconiumBluetoothPermissionGranted")
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "sleep 1; open -n \"$0\"", Bundle.main.bundleURL.path]
        try? relaunch.run()
        NSApp.terminate(nil)
    }

    /// After that relaunch: verify whether macOS actually granted Input
    /// Monitoring instead of assuming success, then clear the flag.
    func confirmBluetoothPermissionAfterRelaunch() {
        guard UserDefaults.standard.bool(forKey: "siliconiumBluetoothPermissionGranted") else { return }
        UserDefaults.standard.removeObject(forKey: "siliconiumBluetoothPermissionGranted")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let alert = NSAlert()
            if BluetoothControllerAccess.isGranted {
                alert.messageText = "Input Monitoring is on"
                alert.informativeText = """
                    Input Monitoring is active for Siliconium. Connect your PlayStation, Xbox or Switch controller before starting a game, and set Aiming Input Device to Controller in MW4, BO6, BO7 or MW (2019).

                    Wired USB controllers also work as before.
                    """
                alert.addButton(withTitle: "OK")
                alert.runModal()
            } else {
                alert.alertStyle = .warning
                let diagnosis = BluetoothControllerAccess.diagnosis
                if case .accessibilityInsteadOfInputMonitoring = diagnosis {
                    alert.messageText = "Input Monitoring is still off (Accessibility is on)"
                    alert.informativeText = """
                        Siliconium has Accessibility enabled, but macOS needs Privacy & Security → Input Monitoring for Bluetooth controllers.

                        Open Input Monitoring, select Siliconium (or remove with “−” and re-add /Applications/Siliconium.app with “+”), turn it on, then quit and reopen Siliconium.
                        """
                } else {
                    alert.messageText = "Input Monitoring is still off"
                    alert.informativeText = """
                        macOS still reports Input Monitoring as off for this build of Siliconium.

                        In System Settings → Privacy & Security → Input Monitoring, select Siliconium, click “−” to remove it, click “+” to add /Applications/Siliconium.app back, turn it on, then quit (Cmd+Q) and reopen Siliconium.
                        """
                }
                alert.addButton(withTitle: "Open Input Monitoring")
                alert.addButton(withTitle: "OK")
                if alert.runModal() == .alertFirstButtonReturn {
                    self.openInputMonitoringSettingsFromUI()
                }
            }
        }
    }
}

// MARK: - Live Controller Check & Setup Sheet

/// Inline live controller diagnostics embedded inside Controller settings.
struct ControllerCheckView: View {
    @EnvironmentObject var state: AppState
    @State private var controllers: [ConnectedController] = []
    @State private var diagnosis: ControllerAccessDiagnosis = .ready

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: statusIcon)
                    .foregroundStyle(statusColor)
                    .accessibilityHidden(true)
                Text(statusTitle)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button("Refresh") { refresh() }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
            }
            Text(statusSubtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if controllers.isEmpty {
                Text("No game controller detected right now. Connect over USB or Bluetooth and click Refresh.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(controllers) { pad in
                        HStack(spacing: 8) {
                            Image(systemName: "gamecontroller.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Text(pad.displayName)
                                .font(.system(size: 11, weight: .medium))
                            Text(pad.connectionLabel)
                                .font(.system(size: 10))
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(.secondary.opacity(0.16), in: Capsule())
                            Spacer()
                            if !pad.requiresInputMonitoring || diagnosis == .ready {
                                Label("Ready", systemImage: "checkmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.green)
                            } else {
                                Label("Needs Input Monitoring", systemImage: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }
                .padding(8)
                .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(spacing: 10) {
                Button(actionButtonTitle) { state.checkBluetoothController(force: true) }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                Text("·").font(.system(size: 11)).foregroundStyle(.tertiary)
                Button("All permissions…") { state.openPermissions() }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                if state.awaitingInputMonitoringRelaunch && diagnosis != .ready && !BluetoothControllerAccess.appLocation.needsMoveToApplications {
                    Text("·").font(.system(size: 11)).foregroundStyle(.tertiary)
                    Button("Quit & Reopen Siliconium") { state.relaunchForBluetoothController() }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                }
            }
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func refresh() {
        controllers = BluetoothControllerAccess.connectedAll()
        diagnosis = BluetoothControllerAccess.diagnosis
    }

    private var statusIcon: String {
        switch diagnosis {
        case .ready: "checkmark.circle.fill"
        case .moveAppToApplications, .accessibilityInsteadOfInputMonitoring, .needsInputMonitoringReadd:
            "exclamationmark.triangle.fill"
        case .needsInputMonitoring:
            controllers.contains(where: \.requiresInputMonitoring) ? "exclamationmark.triangle.fill" : "info.circle.fill"
        }
    }

    private var statusColor: Color {
        switch diagnosis {
        case .ready: .green
        case .moveAppToApplications, .accessibilityInsteadOfInputMonitoring, .needsInputMonitoringReadd: .orange
        case .needsInputMonitoring:
            controllers.contains(where: \.requiresInputMonitoring) ? .orange : .secondary
        }
    }

    private var statusTitle: String {
        switch diagnosis {
        case .ready:
            return "macOS Input Monitoring is on"
        case .moveAppToApplications:
            return "Move Siliconium to /Applications first"
        case .accessibilityInsteadOfInputMonitoring:
            return "Accessibility is on — Bluetooth needs Input Monitoring"
        case .needsInputMonitoringReadd:
            return "Input Monitoring is off or outdated after an update"
        case .needsInputMonitoring:
            return "Input Monitoring is not enabled yet"
        }
    }

    private var statusSubtitle: String {
        switch diagnosis {
        case .ready:
            return "Bluetooth PlayStation (DualShock 4 / DualSense), Xbox and Switch controllers can be read by games. Wired USB controllers also work."
        case .moveAppToApplications:
            return "Siliconium is running from a disk image or temporary folder. Move Siliconium.app to /Applications so macOS can keep Input Monitoring access."
        case .accessibilityInsteadOfInputMonitoring:
            return "Accessibility does not grant Bluetooth controller access. Enable Siliconium in Privacy & Security → Input Monitoring (labeled “Keystroke Receiving” by macOS), then quit and reopen Siliconium."
        case .needsInputMonitoringReadd:
            return "Wired USB controllers work now. For Bluetooth PlayStation/Xbox/Switch controllers, remove Siliconium (“−”) and re-add /Applications/Siliconium.app (“+”) in Input Monitoring, then reopen Siliconium."
        case .needsInputMonitoring:
            return "Wired USB controllers work without permission. For Bluetooth PlayStation/Xbox/Switch controllers, enable Input Monitoring (labeled “Keystroke Receiving” by macOS) and reopen Siliconium."
        }
    }

    private var actionButtonTitle: String {
        switch diagnosis {
        case .ready: "Controller & Bluetooth details…"
        case .moveAppToApplications: "Fix app location & Bluetooth help…"
        case .accessibilityInsteadOfInputMonitoring, .needsInputMonitoringReadd: "Fix Input Monitoring…"
        case .needsInputMonitoring: "Set up Bluetooth controller access…"
        }
    }
}

/// Clean non-blocking setup sheet for macOS Input Monitoring with live
/// controller status, explicit Open Input Monitoring and Quit & Reopen actions.
struct ControllerHelpSheet: View {
    @EnvironmentObject var state: AppState
    var close: () -> Void
    @State private var controllers: [ConnectedController] = []
    @State private var diagnosis: ControllerAccessDiagnosis = .ready
    @State private var mouseTaps: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: headerSymbol)
                    .font(.system(size: 28))
                    .foregroundStyle(headerColor)
                    .frame(width: 34)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(headerTitle)
                        .font(.system(size: 16, weight: .bold))
                    Text(headerSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Connected controllers")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Button("Refresh") { refresh() }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                }
                if controllers.isEmpty {
                    Text("No game controller detected right now. Wired USB controllers work immediately; Bluetooth PlayStation, Xbox and Switch controllers need Input Monitoring.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(controllers) { pad in
                        HStack(spacing: 8) {
                            Image(systemName: "gamecontroller.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Text(pad.displayName)
                                .font(.system(size: 12, weight: .medium))
                            Text(pad.connectionLabel)
                                .font(.system(size: 10.5))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.secondary.opacity(0.16), in: Capsule())
                            Spacer()
                            if !pad.requiresInputMonitoring || diagnosis == .ready {
                                Label("Ready", systemImage: "checkmark.circle.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.green)
                            } else {
                                Label("Needs Input Monitoring", systemImage: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }
            }
            .padding(12)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(idx + 1).")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 16, alignment: .trailing)
                        Text(step)
                            .font(.system(size: 12))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if !mouseTaps.isEmpty && diagnosis != .ready {
                Text("Mouse tip: \(mouseTaps.joined(separator: ", ")) intercepts mouse-drag events. Input Monitoring also lets Siliconium bypass it with direct USB mouse input.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if state.awaitingInputMonitoringRelaunch && diagnosis != .ready && !BluetoothControllerAccess.appLocation.needsMoveToApplications {
                Label("Already enabled Siliconium in Input Monitoring? macOS requires reopening Siliconium for the change to take effect.", systemImage: "arrow.clockwise.circle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack(spacing: 8) {
                switch diagnosis {
                case .moveAppToApplications:
                    Button("Open Applications Folder") {
                        BluetoothControllerAccess.openApplicationsFolder()
                    }
                    .buttonStyle(.borderedProminent)
                    Spacer()
                    Button("Close", action: close).keyboardShortcut(.cancelAction)

                case .ready:
                    Spacer()
                    Button("Done", action: close).keyboardShortcut(.defaultAction)

                case .needsInputMonitoring:
                    Button("Allow Input Monitoring") {
                        state.requestInputMonitoringFromUI()
                        refresh()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Open Input Monitoring") {
                        state.openInputMonitoringSettingsFromUI()
                        refresh()
                    }
                    Button("Quit & Reopen Siliconium") {
                        state.relaunchForBluetoothController()
                    }
                    Spacer()
                    Button("Close", action: close).keyboardShortcut(.cancelAction)

                case .accessibilityInsteadOfInputMonitoring, .needsInputMonitoringReadd:
                    Button("Open Input Monitoring") {
                        state.openInputMonitoringSettingsFromUI()
                        refresh()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Quit & Reopen Siliconium") {
                        state.relaunchForBluetoothController()
                    }
                    Spacer()
                    Button("Close", action: close).keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(22)
        .frame(width: 540)
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
            if BluetoothControllerAccess.isGranted, state.didRequestBluetoothAccess, !state.didRelaunchForBluetooth {
                state.relaunchForBluetoothController()
            }
        }
        .onExitCommand { close() }
    }

    private func refresh() {
        controllers = BluetoothControllerAccess.connectedAll()
        diagnosis = BluetoothControllerAccess.diagnosis
        mouseTaps = BluetoothControllerAccess.conflictingMouseTapApps()
    }

    private var headerSymbol: String {
        switch diagnosis {
        case .ready: "checkmark.circle.fill"
        case .moveAppToApplications: "folder.badge.questionmark"
        case .accessibilityInsteadOfInputMonitoring, .needsInputMonitoringReadd: "exclamationmark.triangle.fill"
        case .needsInputMonitoring: "gamecontroller.fill"
        }
    }

    private var headerColor: Color {
        switch diagnosis {
        case .ready: .green
        case .moveAppToApplications, .accessibilityInsteadOfInputMonitoring, .needsInputMonitoringReadd: .orange
        case .needsInputMonitoring: .accentColor
        }
    }

    private var headerTitle: String {
        switch diagnosis {
        case .ready:
            return "Bluetooth controllers are ready"
        case .moveAppToApplications:
            return "Move Siliconium to /Applications first"
        case .accessibilityInsteadOfInputMonitoring:
            return "Enable Input Monitoring (not Accessibility)"
        case .needsInputMonitoringReadd:
            return "Re-enable Input Monitoring for Bluetooth controllers"
        case .needsInputMonitoring:
            return "Set up Input Monitoring for Bluetooth controllers"
        }
    }

    private var headerSubtitle: String {
        switch diagnosis {
        case .ready:
            return "macOS Input Monitoring is active. Wine and every game started by Siliconium inherit it automatically."
        case .moveAppToApplications(let loc):
            let src = loc == .mountedDiskImage ? "a mounted disk image (.dmg)" : "a temporary translocated folder"
            return "Siliconium is running from \(src). macOS cannot save Input Monitoring grants until you copy Siliconium.app into /Applications and open it from there."
        case .accessibilityInsteadOfInputMonitoring:
            return "Accessibility is turned on for Siliconium, but macOS gates Bluetooth PlayStation, Xbox and Switch controllers behind Privacy & Security → Input Monitoring instead."
        case .needsInputMonitoringReadd:
            return "macOS Input Monitoring is off or invalidated for this build of Siliconium. After an app update, Siliconium may still look turned on even though macOS revoked it."
        case .needsInputMonitoring:
            return "macOS requires Privacy & Security → Input Monitoring (labeled “Keystroke Receiving” in Apple's prompt) to read Bluetooth gamepads. Wired USB controllers work without it."
        }
    }

    private var steps: [String] {
        switch diagnosis {
        case .ready:
            return [
                "Connect your DualShock 4, DualSense, Xbox, or Switch Pro controller before starting the game.",
                "In MW4, BO6, BO7 or MW (2019), verify Settings → Controller → Aiming Input Device is set to Controller (MW4 also supports automatic controller seeding in Siliconium’s MW4 Settings)."
            ]
        case .moveAppToApplications:
            return [
                "Click Open Applications Folder and drag Siliconium.app into /Applications.",
                "Eject the disk image (if mounted), quit this copy, and open /Applications/Siliconium.app.",
                "Plug in via USB to play immediately, or allow Input Monitoring once opened from /Applications."
            ]
        case .accessibilityInsteadOfInputMonitoring:
            return [
                "Click Open Input Monitoring (System Settings → Privacy & Security → Input Monitoring — NOT Accessibility).",
                "If Siliconium is already listed there, select it, click “−” to remove it, then click “+” to add /Applications/Siliconium.app and turn the switch on.",
                "Click Quit & Reopen Siliconium so macOS applies the permission to games (wired USB controllers work without this step)."
            ]
        case .needsInputMonitoringReadd:
            return [
                "Click Open Input Monitoring (System Settings → Privacy & Security → Input Monitoring).",
                "Select Siliconium, click “−” to remove the outdated entry, click “+” to add /Applications/Siliconium.app back, and turn it on.",
                "Click Quit & Reopen Siliconium (macOS requires a relaunch for Input Monitoring changes to take effect)."
            ]
        case .needsInputMonitoring:
            return [
                "Click Allow Input Monitoring (macOS calls this \"Keystroke Receiving\"; Siliconium never logs keystrokes and only reads Bluetooth gamepads and direct mouse input).",
                "If System Settings opens, turn on the switch next to Siliconium in Privacy & Security > Input Monitoring.",
                "Click Quit & Reopen Siliconium if macOS does not reopen it automatically, then start your game."
            ]
        }
    }
}

/// Non-blocking pre-launch prompt payload when a Bluetooth controller requiring
/// macOS Input Monitoring (TCC) is connected before launching a CrossArch game.
struct BluetoothPreLaunchPrompt: Identifiable {
    let id = UUID()
    let gameTitle: String
    let controllers: [ConnectedController]
    let diagnosis: ControllerAccessDiagnosis
    let continueLaunch: @MainActor () -> Void
}

/// Clean non-blocking pre-launch sheet guiding players through macOS Input
/// Monitoring for Bluetooth PS4/PS5 and other Bluetooth controllers before
/// CrossArch Wine spawns.
struct BluetoothPreLaunchSheet: View {
    @EnvironmentObject var state: AppState
    let prompt: BluetoothPreLaunchPrompt
    @State private var controllers: [ConnectedController] = []
    @State private var diagnosis: ControllerAccessDiagnosis = .needsInputMonitoring

    private var primaryPadName: String {
        controllers.first?.displayName ?? prompt.controllers.first?.displayName ?? "Bluetooth controller"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: diagnosis == .ready ? "checkmark.circle.fill" : "gamecontroller.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(diagnosis == .ready ? .green : .orange)
                    .frame(width: 34)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(headerTitle)
                        .font(.system(size: 16, weight: .bold))
                    Text(headerSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Detected Bluetooth controller")
                    .font(.system(size: 12, weight: .semibold))
                ForEach(controllers.isEmpty ? prompt.controllers : controllers) { pad in
                    HStack(spacing: 8) {
                        Image(systemName: "gamecontroller.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(pad.displayName)
                            .font(.system(size: 12, weight: .medium))
                        Text(pad.connectionLabel)
                            .font(.system(size: 10.5))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.secondary.opacity(0.16), in: Capsule())
                        Spacer()
                        if diagnosis == .ready {
                            Label("Ready", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.green)
                        } else {
                            Label("Needs Input Monitoring", systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }
            .padding(12)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(guidanceSteps.enumerated()), id: \.offset) { idx, step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(idx + 1).")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 16, alignment: .trailing)
                        Text(step)
                            .font(.system(size: 12))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if state.awaitingInputMonitoringRelaunch && diagnosis != .ready && !BluetoothControllerAccess.appLocation.needsMoveToApplications {
                Label("After enabling Siliconium in Input Monitoring, choose Quit & Reopen Siliconium so macOS applies the permission to this session.", systemImage: "arrow.clockwise.circle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack(spacing: 8) {
                if diagnosis == .ready {
                    Button("Launch \(prompt.gameTitle)") {
                        state.pendingBluetoothLaunchPrompt = nil
                        prompt.continueLaunch()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    Spacer()
                    Button("Cancel") {
                        state.pendingBluetoothLaunchPrompt = nil
                    }
                    .keyboardShortcut(.cancelAction)
                } else {
                    if case .moveAppToApplications = diagnosis {
                        Button("Open Applications Folder") {
                            BluetoothControllerAccess.openApplicationsFolder()
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("Open Input Monitoring Settings") {
                            state.didOfferBluetoothAccess = true
                            state.inputHelpTitle = nil
                            state.openInputMonitoringSettingsFromUI()
                            refresh()
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    if state.awaitingInputMonitoringRelaunch && !BluetoothControllerAccess.appLocation.needsMoveToApplications {
                        Button("Quit & Reopen Siliconium") {
                            state.pendingBluetoothLaunchPrompt = nil
                            state.relaunchForBluetoothController()
                        }
                    }

                    Button("Continue Anyway (USB / Keyboard)") {
                        state.didContinueWithoutBluetoothAccess = true
                        state.didOfferBluetoothAccess = true
                        state.inputHelpTitle = nil
                        state.logStore.append("Input Monitoring is off; continuing \(prompt.gameTitle) launch without Bluetooth controller HID access.")
                        state.pendingBluetoothLaunchPrompt = nil
                        prompt.continueLaunch()
                    }

                    Spacer()

                    Button("Cancel") {
                        state.pendingBluetoothLaunchPrompt = nil
                    }
                    .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(22)
        .frame(width: 580)
        .onAppear {
            controllers = prompt.controllers
            diagnosis = prompt.diagnosis
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
            if BluetoothControllerAccess.isGranted, state.didRequestBluetoothAccess, !state.didRelaunchForBluetooth {
                state.pendingBluetoothLaunchPrompt = nil
                state.relaunchForBluetoothController()
            }
        }
        .onExitCommand { state.pendingBluetoothLaunchPrompt = nil }
    }

    private func refresh() {
        let live = BluetoothControllerAccess.connectedRequiringTCC()
        if !live.isEmpty { controllers = live }
        diagnosis = BluetoothControllerAccess.diagnosis
    }

    private var headerTitle: String {
        switch diagnosis {
        case .ready:
            return "Bluetooth controller is ready"
        case .moveAppToApplications:
            return "Move Siliconium to /Applications for \(primaryPadName)"
        case .accessibilityInsteadOfInputMonitoring:
            return "Input Monitoring required (not Accessibility)"
        case .needsInputMonitoringReadd:
            return "Re-enable Input Monitoring for \(primaryPadName)"
        case .needsInputMonitoring:
            return "Input Monitoring required for \(primaryPadName)"
        }
    }

    private var headerSubtitle: String {
        switch diagnosis {
        case .ready:
            return "macOS Input Monitoring is active. You can launch \(prompt.gameTitle) now."
        case .moveAppToApplications(let location):
            let source = location == .mountedDiskImage ? "a mounted disk image (.dmg)" : "a temporary translocated folder"
            return "Siliconium is running from \(source). macOS cannot save Input Monitoring permissions outside /Applications, so Bluetooth PS4/PS5 controllers will not respond in \(prompt.gameTitle)."
        case .accessibilityInsteadOfInputMonitoring:
            return "Accessibility is turned on for Siliconium, but macOS requires Privacy & Security > Input Monitoring for Bluetooth PS4/PS5 and other Bluetooth controllers in \(prompt.gameTitle)."
        case .needsInputMonitoringReadd:
            return "macOS Input Monitoring is off or outdated after an app update (Siliconium may still appear turned on even though macOS revoked it). Without it, \(primaryPadName) over Bluetooth will not respond in \(prompt.gameTitle)."
        case .needsInputMonitoring:
            return "macOS requires Privacy & Security > Input Monitoring so \(prompt.gameTitle) can read Bluetooth PS4/PS5 and other Bluetooth controllers. Wired USB controllers and keyboard/mouse work without this permission."
        }
    }

    private var guidanceSteps: [String] {
        switch diagnosis {
        case .ready:
            return ["Your Bluetooth controller has macOS Input Monitoring access."]
        case .moveAppToApplications:
            return [
                "Click Open Applications Folder and drag Siliconium.app into /Applications.",
                "Eject the disk image (if mounted), quit this copy, and open /Applications/Siliconium.app.",
                "Allow Input Monitoring there, or connect \(primaryPadName) with a USB cable to play right away."
            ]
        case .accessibilityInsteadOfInputMonitoring:
            return [
                "Click Open Input Monitoring Settings (Privacy & Security > Input Monitoring, not Accessibility).",
                "If Siliconium is already listed after an app update, select it, click \"-\" to remove it, click \"+\" to add /Applications/Siliconium.app back, and turn it on.",
                "Quit and reopen Siliconium so macOS applies the permission, or connect over USB to play right away."
            ]
        case .needsInputMonitoringReadd:
            return [
                "Click Open Input Monitoring Settings (Privacy & Security > Input Monitoring).",
                "Select Siliconium, click \"-\" to remove the stale entry from an earlier build, then click \"+\" to add /Applications/Siliconium.app back and turn it on.",
                "Quit and reopen Siliconium so macOS applies the fresh permission, or plug \(primaryPadName) in over USB."
            ]
        case .needsInputMonitoring:
            return [
                "Click Open Input Monitoring Settings and turn on Siliconium in Privacy & Security > Input Monitoring.",
                "Quit and reopen Siliconium so macOS passes Input Monitoring access to Wine and \(prompt.gameTitle).",
                "Or choose Continue Anyway (USB / Keyboard) and connect \(primaryPadName) with a USB cable."
            ]
        }
    }
}

extension MW4HardwareProfile {
    /// Cached Apple Silicon GPU core count read directly from IOKit `AGXAccelerator`
    /// without spawning any external process.
    static let hostGPUCores: Int = {
        guard let matching = IOServiceMatching("AGXAccelerator") else { return 16 }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return 16 }
        defer { IOObjectRelease(service) }
        if let prop = IORegistryEntryCreateCFProperty(service, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber {
            let val = prop.intValue
            if (1...256).contains(val) { return val }
        }
        return 16
    }()
}
