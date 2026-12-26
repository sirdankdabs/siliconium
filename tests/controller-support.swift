import Foundation

@main
struct ControllerSupportTests {
    static func checkBundleLocation() {
        precondition(AppBundleLocation.classify(bundlePath: "/Applications/Siliconium.app") == .installed)
        precondition(AppBundleLocation.classify(bundlePath: "/Users/player/Applications/Siliconium.app") == .installed)
        precondition(AppBundleLocation.classify(bundlePath: "/Volumes/ExternalSSD/Apps/Siliconium.app", volumeIsReadOnly: false) == .installed)
        precondition(!AppBundleLocation.installed.needsMoveToApplications)

        let translocated = "/private/var/folders/xx/abc/T/AppTranslocation/12345678-ABCD/d/Siliconium.app"
        precondition(AppBundleLocation.classify(bundlePath: translocated) == .appTranslocated)
        precondition(AppBundleLocation.appTranslocated.needsMoveToApplications)

        precondition(AppBundleLocation.classify(bundlePath: "/Volumes/Siliconium 1.6.1/Siliconium.app") == .mountedDiskImage)
        precondition(AppBundleLocation.classify(bundlePath: "/Volumes/CustomImage/Siliconium.app", volumeIsReadOnly: true) == .mountedDiskImage)
        precondition(AppBundleLocation.mountedDiskImage.needsMoveToApplications)
    }

    static func checkDiagnosis() {
        // Translocation / DMG always takes precedence over everything.
        for state in [ControllerAccessState.granted, .denied, .unknown] {
            for ax in [false, true] {
                precondition(ControllerDiagnostics.diagnose(
                    inputMonitoring: state, accessibilityGranted: ax, location: .appTranslocated
                ) == .moveAppToApplications(.appTranslocated))
                precondition(ControllerDiagnostics.diagnose(
                    inputMonitoring: state, accessibilityGranted: ax, location: .mountedDiskImage
                ) == .moveAppToApplications(.mountedDiskImage))
            }
        }

        // Granted -> ready regardless of Accessibility.
        precondition(ControllerDiagnostics.diagnose(
            inputMonitoring: .granted, accessibilityGranted: false, location: .installed
        ) == .ready)
        precondition(ControllerDiagnostics.diagnose(
            inputMonitoring: .granted, accessibilityGranted: true, location: .installed
        ) == .ready)

        // Accessibility ON + Input Monitoring OFF -> explicit mix-up diagnosis.
        precondition(ControllerDiagnostics.diagnose(
            inputMonitoring: .unknown, accessibilityGranted: true, location: .installed
        ) == .accessibilityInsteadOfInputMonitoring(.unknown))
        precondition(ControllerDiagnostics.diagnose(
            inputMonitoring: .denied, accessibilityGranted: true, location: .installed
        ) == .accessibilityInsteadOfInputMonitoring(.denied))

        // Standard unknown vs denied when Accessibility is OFF.
        precondition(ControllerDiagnostics.diagnose(
            inputMonitoring: .unknown, accessibilityGranted: false, location: .installed
        ) == .needsInputMonitoring)
        precondition(ControllerDiagnostics.diagnose(
            inputMonitoring: .denied, accessibilityGranted: false, location: .installed
        ) == .needsInputMonitoringReadd)
    }

    static func checkControllersAndSummary() {
        let ds4Bt = ConnectedController(name: "Wireless Controller", vendorID: 0x054c, productID: 0x09cc, transport: "Bluetooth", requiresTCCProperty: true)
        precondition(ds4Bt.family == .playstation)
        precondition(ds4Bt.displayName == "DualShock 4")
        precondition(ds4Bt.isBluetooth && ds4Bt.requiresInputMonitoring)
        precondition(ds4Bt.diagnosticToken == "DualShock_4(054c:09cc,BT,tcc=1)")

        let ds5Bt = ConnectedController(name: "DualSense Wireless Controller", vendorID: 0x054c, productID: 0x0ce6, transport: "Bluetooth", requiresTCCProperty: nil)
        precondition(ds5Bt.family == .playstation)
        precondition(ds5Bt.displayName == "DualSense")
        precondition(ds5Bt.requiresInputMonitoring)
        precondition(ds5Bt.diagnosticToken == "DualSense(054c:0ce6,BT,tcc=1)")

        let ds5EdgeUsb = ConnectedController(name: "DualSense Edge", vendorID: 0x054c, productID: 0x0df2, transport: "USB", requiresTCCProperty: false)
        precondition(ds5EdgeUsb.family == .playstation)
        precondition(ds5EdgeUsb.displayName == "DualSense Edge")
        precondition(!ds5EdgeUsb.isBluetooth && !ds5EdgeUsb.requiresInputMonitoring)
        precondition(ds5EdgeUsb.diagnosticToken == "DualSense_Edge(054c:0df2,USB,tcc=0)")

        // Non-BT transport that explicitly reports RequiresTCCAuthorization = true must still be flagged.
        let tccDongle = ConnectedController(name: "Special Pad\n/Users/secret", vendorID: 0x1234, productID: 0x5678, transport: "USB", requiresTCCProperty: true)
        precondition(!tccDongle.isBluetooth && tccDongle.requiresInputMonitoring)
        precondition(!tccDongle.diagnosticToken.contains("\n") && !tccDongle.diagnosticToken.contains("/"))
        precondition(tccDongle.diagnosticToken.hasSuffix("(1234:5678,USB,tcc=1)"))

        let xboxBle = ConnectedController(name: "Xbox Wireless Controller", vendorID: 0x045e, productID: 0x0b13, transport: "Bluetooth Low Energy", requiresTCCProperty: true)
        precondition(xboxBle.family == .xbox && xboxBle.isBluetooth && xboxBle.requiresInputMonitoring)

        let switchPro = ConnectedController(name: "Pro Controller", vendorID: 0x057e, productID: 0x2009, transport: "Bluetooth", requiresTCCProperty: true)
        precondition(switchPro.family == .nintendo && switchPro.isBluetooth && switchPro.requiresInputMonitoring)

        // Multi-interface deduplication keeps requiresInputMonitoring = true AND non-empty name regardless of order.
        let dup1 = ConnectedController(name: "", vendorID: 0x054c, productID: 0x0ce6, transport: "Bluetooth", requiresTCCProperty: false)
        let dup2 = ConnectedController(name: "DualSense", vendorID: 0x054c, productID: 0x0ce6, transport: "Bluetooth", requiresTCCProperty: true)
        let deduped = ControllerDiagnostics.deduplicated([dup1, dup2, ds5EdgeUsb])
        precondition(deduped.count == 2)
        precondition(deduped[0].displayName == "DualSense" && deduped[0].requiresInputMonitoring)
        precondition(deduped[1].displayName == "DualSense Edge" && !deduped[1].requiresInputMonitoring)

        let usbTccOnly = ConnectedController(name: "", vendorID: 0x1234, productID: 0x5678, transport: "USB", requiresTCCProperty: true, physicalID: "aaa111")
        let usbNameOnly = ConnectedController(name: "Custom USB Pad", vendorID: 0x1234, productID: 0x5678, transport: "USB", requiresTCCProperty: false, physicalID: "aaa111")
        let mergedOrder = ControllerDiagnostics.deduplicated([usbTccOnly, usbNameOnly])
        precondition(mergedOrder.count == 1)
        precondition(mergedOrder[0].displayName == "Custom USB Pad" && mergedOrder[0].requiresInputMonitoring)

        // Two identical physical controllers with distinct physicalIDs remain separate without leaking physicalID into diagnosticToken.
        let padA = ConnectedController(name: "DualSense", vendorID: 0x054c, productID: 0x0ce6, transport: "USB", requiresTCCProperty: false, physicalID: "phys-a")
        let padB = ConnectedController(name: "DualSense", vendorID: 0x054c, productID: 0x0ce6, transport: "USB", requiresTCCProperty: false, physicalID: "phys-b")
        let twoPads = ControllerDiagnostics.deduplicated([padA, padB])
        precondition(twoPads.count == 2 && twoPads[0].id != twoPads[1].id)
        precondition(!twoPads[0].diagnosticToken.contains("phys-a") && !twoPads[1].diagnosticToken.contains("phys-b"))

        // Additional controller families: DS4 v1, DS4 USB Adapter, DS3, 3rd-party PS, Switch Joy-Con, 8BitDo/Logitech/Stadia.
        let ds4v1Usb = ConnectedController(name: "Wireless Controller", vendorID: 0x054c, productID: 0x05c4, transport: "USB", requiresTCCProperty: false)
        precondition(ds4v1Usb.family == .playstation && ds4v1Usb.displayName == "DualShock 4" && !ds4v1Usb.requiresInputMonitoring)
        let ds4Adapter = ConnectedController(name: "DUALSHOCK 4 USB Wireless Adaptor", vendorID: 0x054c, productID: 0x0ba0, transport: "USB", requiresTCCProperty: false)
        precondition(ds4Adapter.family == .playstation && ds4Adapter.displayName == "DualShock 4 USB Adapter")
        let ds3Usb = ConnectedController(name: "PLAYSTATION(R)3 Controller", vendorID: 0x054c, productID: 0x0268, transport: "USB", requiresTCCProperty: false)
        precondition(ds3Usb.family == .playstation && ds3Usb.displayName == "DualShock 3")
        let thirdPartyPS = ConnectedController(name: "Nacon PlayStation 4 Controller", vendorID: 0x146b, productID: 0x0d01, transport: "USB", requiresTCCProperty: false)
        precondition(thirdPartyPS.family == .playstation)
        let joyConL = ConnectedController(name: "Joy-Con (L)", vendorID: 0x057e, productID: 0x2006, transport: "Bluetooth", requiresTCCProperty: true)
        precondition(joyConL.family == .nintendo && joyConL.requiresInputMonitoring)
        let eightBitDo = ConnectedController(name: "8BitDo Ultimate 2C", vendorID: 0x2dc8, productID: 0x310a, transport: "USB", requiresTCCProperty: false)
        precondition(eightBitDo.family == .generic && !eightBitDo.requiresInputMonitoring)
        let logitechF310 = ConnectedController(name: "Logitech Dual Action", vendorID: 0x046d, productID: 0xc216, transport: "USB", requiresTCCProperty: false)
        precondition(logitechF310.family == .generic)
        let stadiaBt = ConnectedController(name: "Stadia Controller", vendorID: 0x18d1, productID: 0x9400, transport: "Bluetooth", requiresTCCProperty: true)
        precondition(stadiaBt.family == .generic && stadiaBt.isBluetooth && stadiaBt.requiresInputMonitoring)

        // Summary diagnostics
        precondition(ControllerDiagnostics.summary(
            controllers: [], location: .installed, inputMonitoringGranted: true, accessibilityGranted: false
        ) == "none")
        precondition(ControllerDiagnostics.summary(
            controllers: [ds5Bt], location: .installed, inputMonitoringGranted: false, accessibilityGranted: true
        ) == "DualSense(054c:0ce6,BT,tcc=1),ax=1,im=0")
        precondition(ControllerDiagnostics.summary(
            controllers: [], location: .appTranslocated, inputMonitoringGranted: false, accessibilityGranted: false
        ) == "none,loc=translocated")
        precondition(ControllerDiagnostics.summary(
            controllers: [ds4Bt], location: .mountedDiskImage, inputMonitoringGranted: false, accessibilityGranted: false
        ) == "DualShock_4(054c:09cc,BT,tcc=1),loc=dmg")
    }

    static func checkMW4ShaderCacheFilter() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sil-mw4-cache-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let good1 = root.appendingPathComponent("io.siliconium.mw4.crossarch.mtl1.bc1.os26C62", isDirectory: true)
        let good2 = root.appendingPathComponent("io.siliconium.mw4.crossarch.mtl0", isDirectory: true)
        let otherTitle = root.appendingPathComponent("io.siliconium.bo6.crossarch.mtl1", isDirectory: true)
        let regularFile = root.appendingPathComponent("io.siliconium.mw4.crossarch.file")
        let victim = root.appendingPathComponent("do-not-delete", isDirectory: true)
        let symlink = root.appendingPathComponent("io.siliconium.mw4.crossarch.symlink")

        try fm.createDirectory(at: good1, withIntermediateDirectories: true)
        try fm.createDirectory(at: good2, withIntermediateDirectories: true)
        try fm.createDirectory(at: otherTitle, withIntermediateDirectories: true)
        try fm.createDirectory(at: victim, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: regularFile)
        try fm.createSymbolicLink(at: symlink, withDestinationURL: victim)

        let found = ControllerDiagnostics.mw4ShaderCacheURLs(in: root).map(\.lastPathComponent)
        precondition(found == ["io.siliconium.mw4.crossarch.mtl0", "io.siliconium.mw4.crossarch.mtl1.bc1.os26C62"],
                     "Unexpected MW4 shader cache URLs: \(found)")
    }

    static func checkMicrophonePolicyAndGating() {
        // Policy parsing & settings serialization
        precondition(MicPermissionPolicy.parse(nil) == .ask)
        precondition(MicPermissionPolicy.parse("") == .ask)
        precondition(MicPermissionPolicy.parse("  ASK ") == .ask)
        precondition(MicPermissionPolicy.parse("allow") == .allow)
        precondition(MicPermissionPolicy.parse("SKIP") == .skip)
        precondition(MicPermissionPolicy.parse("bogus") == .ask)
        precondition(MicPermissionPolicy.ask.settingsValue == nil)
        precondition(MicPermissionPolicy.allow.settingsValue == "allow")
        precondition(MicPermissionPolicy.skip.settingsValue == "skip")

        // No-unconditional-prompt matrix:
        // Never prompt once macOS has decided (.authorized / .denied / .restricted).
        for auth in [MicAuthorizationState.authorized, .denied, .restricted] {
            for policy in [MicPermissionPolicy.ask, .allow, .skip] {
                for optIn in [false, true] {
                    precondition(!ControllerDiagnostics.shouldRequestMicrophoneBeforeLaunch(
                        policy: policy, auth: auth, explicitTitleMicOptIn: optIn
                    ), "Should never re-prompt when auth=\(auth)")
                }
            }
        }
        // When .notDetermined: NEVER prompt when skipped or undecided with no per-game opt-in.
        precondition(!ControllerDiagnostics.shouldRequestMicrophoneBeforeLaunch(
            policy: .skip, auth: .notDetermined, explicitTitleMicOptIn: false
        ))
        precondition(!ControllerDiagnostics.shouldRequestMicrophoneBeforeLaunch(
            policy: .ask, auth: .notDetermined, explicitTitleMicOptIn: false
        ))
        // Prompt cleanly before fullscreen Wine ONLY when user explicitly allowed in Permissions
        // or explicitly toggled a per-game *_MIC_CAPTURE=1 setting.
        precondition(ControllerDiagnostics.shouldRequestMicrophoneBeforeLaunch(
            policy: .allow, auth: .notDetermined, explicitTitleMicOptIn: false
        ))
        precondition(ControllerDiagnostics.shouldRequestMicrophoneBeforeLaunch(
            policy: .allow, auth: .notDetermined, explicitTitleMicOptIn: true
        ))
        precondition(ControllerDiagnostics.shouldRequestMicrophoneBeforeLaunch(
            policy: .ask, auth: .notDetermined, explicitTitleMicOptIn: true
        ))
        precondition(ControllerDiagnostics.shouldRequestMicrophoneBeforeLaunch(
            policy: .skip, auth: .notDetermined, explicitTitleMicOptIn: true
        ))

        // SIL_MIC_CAPTURE export matrix:
        // "0" whenever not authorized (.notDetermined / .denied / .restricted) OR policy == .skip.
        for auth in [MicAuthorizationState.notDetermined, .denied, .restricted] {
            for policy in [MicPermissionPolicy.ask, .allow, .skip] {
                precondition(ControllerDiagnostics.silMicCaptureEnvValue(auth: auth, policy: policy) == "0")
            }
        }
        precondition(ControllerDiagnostics.silMicCaptureEnvValue(auth: .authorized, policy: .skip) == "0")
        // Invariant #4: once authorized and not skipped, SIL_MIC_CAPTURE="1" keeps default MP voice ON.
        precondition(ControllerDiagnostics.silMicCaptureEnvValue(auth: .authorized, policy: .ask) == "1")
        precondition(ControllerDiagnostics.silMicCaptureEnvValue(auth: .authorized, policy: .allow) == "1")

        // Per-game explicit *_MIC_CAPTURE=1 detection
        precondition(!ControllerDiagnostics.hasExplicitTitleMicOptIn(titleID: "bo6", settings: [:]))
        precondition(!ControllerDiagnostics.hasExplicitTitleMicOptIn(titleID: "bo6", settings: ["BO6_MIC_CAPTURE": "0"]))
        precondition(ControllerDiagnostics.hasExplicitTitleMicOptIn(titleID: "bo6", settings: ["BO6_MIC_CAPTURE": "1"]))
        precondition(ControllerDiagnostics.hasExplicitTitleMicOptIn(titleID: "mw4", settings: ["MW4_MIC_CAPTURE": "1"]))
        precondition(ControllerDiagnostics.hasExplicitTitleMicOptIn(titleID: "iw8mod", settings: ["IW8MOD_MIC_CAPTURE": "1"]))
        precondition(ControllerDiagnostics.hasExplicitTitleMicOptIn(titleID: "bo7", settings: [:], envOverrides: ["BO7_MIC_CAPTURE": "1"]))
        precondition(!ControllerDiagnostics.hasExplicitTitleMicOptIn(titleID: "bo6", settings: ["BO6_MIC_CAPTURE": "1"], envOverrides: ["BO6_MIC_CAPTURE": "0"]))
    }

    static func main() throws {
        checkBundleLocation()
        checkDiagnosis()
        checkControllersAndSummary()
        try checkMW4ShaderCacheFilter()
        checkMicrophonePolicyAndGating()
        print("PASS ControllerDiagnostics (AppTranslocation/DMG, Accessibility vs Input Monitoring, PS4/PS5/Xbox/Switch TCC & summary, symlink-safe MW4 shader cache, MicPermissionPolicy & SIL_MIC_CAPTURE)")
    }
}
