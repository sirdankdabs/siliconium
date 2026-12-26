import Foundation

/// Where `Siliconium.app` is currently running from. macOS cannot persist
/// Input Monitoring grants for an App-Translocated quarantine path (randomized
/// UUID path on every launch) or a read-only mounted disk image.
enum AppBundleLocation: Equatable {
    case installed
    case appTranslocated
    case mountedDiskImage

    var needsMoveToApplications: Bool { self != .installed }

    static func classify(bundlePath: String, volumeIsReadOnly: Bool = false) -> AppBundleLocation {
        if bundlePath.contains("/AppTranslocation/") {
            return .appTranslocated
        }
        if bundlePath.hasPrefix("/Volumes/") {
            if volumeIsReadOnly {
                return .mountedDiskImage
            }
            let comps = bundlePath.split(separator: "/")
            if comps.count >= 2 && comps[1].lowercased().hasPrefix("siliconium") {
                return .mountedDiskImage
            }
        }
        return .installed
    }

    static func current(bundleURL: URL = Bundle.main.bundleURL) -> AppBundleLocation {
        let readOnly = (try? bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) ?? false
        return classify(bundlePath: bundleURL.path, volumeIsReadOnly: readOnly)
    }
}

enum ControllerFamily: String, Equatable, Hashable {
    case playstation
    case xbox
    case nintendo
    case generic

    var label: String {
        switch self {
        case .playstation: "PlayStation"
        case .xbox: "Xbox"
        case .nintendo: "Nintendo"
        case .generic: "Controller"
        }
    }
}

/// Snapshot of a connected HID game controller discovered via IOHIDManager
/// without opening the device (so enumeration never triggers a TCC prompt).
struct ConnectedController: Equatable, Hashable, Identifiable {
    let name: String
    let vendorID: Int
    let productID: Int
    let transport: String
    let requiresTCCProperty: Bool?
    /// Local-only hashed identifier differentiating two identical physical controllers
    /// (never emitted in `diagnosticToken` or logs).
    let physicalID: String?

    init(
        name: String,
        vendorID: Int,
        productID: Int,
        transport: String,
        requiresTCCProperty: Bool?,
        physicalID: String? = nil
    ) {
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.transport = transport
        self.requiresTCCProperty = requiresTCCProperty
        self.physicalID = physicalID
    }

    var id: String {
        let suffix = (physicalID?.isEmpty == false) ? ":\(physicalID!)" : ""
        return "\(vendorID):\(productID):\(transport.lowercased()):\(displayName)\(suffix)"
    }

    var isBluetooth: Bool {
        transport.lowercased().hasPrefix("bluetooth")
    }

    /// True when macOS gates `IOHIDDeviceOpen` behind Input Monitoring
    /// (`kTCCServiceListenEvent`). Uses IOKit's `RequiresTCCAuthorization`
    /// property when present and always treats Bluetooth transports as gated.
    var requiresInputMonitoring: Bool {
        (requiresTCCProperty == true) || isBluetooth
    }

    var family: ControllerFamily {
        if vendorID == 0x054c { return .playstation }
        if vendorID == 0x045e { return .xbox }
        if vendorID == 0x057e { return .nintendo }
        let lower = name.lowercased()
        if lower.contains("dualsense") || lower.contains("dualshock") || lower.contains("playstation") {
            return .playstation
        }
        if lower.contains("xbox") { return .xbox }
        if lower.contains("pro controller") || lower.contains("joy-con") || lower.contains("nintendo") {
            return .nintendo
        }
        return .generic
    }

    var displayName: String {
        if vendorID == 0x054c {
            switch productID {
            case 0x05c4, 0x09cc: return "DualShock 4"
            case 0x0ba0: return "DualShock 4 USB Adapter"
            case 0x0ce6: return "DualSense"
            case 0x0df2: return "DualSense Edge"
            case 0x05c5: return "DualShock 4 (Dongle)"
            case 0x0268: return "DualShock 3"
            default: break
            }
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return isBluetooth ? "Bluetooth controller" : "USB controller"
    }

    var connectionLabel: String {
        if isBluetooth { return "Bluetooth" }
        let trimmed = transport.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Wired" : trimmed
    }

    /// Compact ASCII-safe token for `SIL_CONTROLLERS` launch diagnostics.
    /// Never contains usernames, serial numbers, MAC addresses, or paths.
    var diagnosticToken: String {
        let rawLabel = displayName
        var clean = ""
        clean.reserveCapacity(min(rawLabel.count, 24))
        for scalar in rawLabel.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_" {
                clean.unicodeScalars.append(scalar)
            } else if scalar == " " && !clean.hasSuffix("_") && !clean.isEmpty {
                clean.append("_")
            }
            if clean.count >= 24 { break }
        }
        while clean.hasSuffix("_") { clean.removeLast() }
        if clean.isEmpty { clean = family.rawValue }
        let vid = String(format: "%04x", vendorID & 0xffff)
        let pid = String(format: "%04x", productID & 0xffff)
        let tx = isBluetooth ? "BT" : (transport.lowercased().hasPrefix("usb") ? "USB" : "HID")
        let tcc = requiresInputMonitoring ? "1" : "0"
        return "\(clean)(\(vid):\(pid),\(tx),tcc=\(tcc))"
    }
}

enum ControllerAccessState: Equatable {
    case granted
    case denied
    case unknown
}

enum ControllerAccessDiagnosis: Equatable {
    case moveAppToApplications(AppBundleLocation)
    case ready
    case accessibilityInsteadOfInputMonitoring(ControllerAccessState)
    case needsInputMonitoringReadd
    case needsInputMonitoring
}

/// Pure-Foundation mirror of `AVAuthorizationStatus` so Microphone policy and
/// `SIL_MIC_CAPTURE` gating can be unit-tested without AVFoundation.
enum MicAuthorizationState: Equatable {
    case notDetermined
    case authorized
    case denied
    case restricted
}

/// User's explicit Microphone preference from Siliconium's Permissions UI,
/// persisted in `settings.conf` as `MIC_PERMISSION_POLICY`.
enum MicPermissionPolicy: String, Equatable {
    /// Undecided (default). Never surprise-prompts on game launch unless the
    /// player explicitly enabled a per-game `*_MIC_CAPTURE=1` toggle.
    case ask
    /// Player explicitly opted in via Permissions.
    case allow
    /// Player explicitly chose "No thanks (keep microphone off)". Siliconium
    /// exports `SIL_MIC_CAPTURE=0` and never prompts on launch.
    case skip

    static func parse(_ raw: String?) -> MicPermissionPolicy {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let parsed = MicPermissionPolicy(rawValue: normalized) else {
            return .ask
        }
        return parsed
    }

    /// Value stored in `settings.conf` (`nil` removes the key for default `.ask`).
    var settingsValue: String? {
        self == .ask ? nil : rawValue
    }
}

enum ControllerDiagnostics {
    /// One physical controller can expose multiple HID interfaces (gamepad +
    /// motion/audio/vendor). Collapse duplicates while preserving the richest
    /// metadata and TCC flag.
    static func deduplicated(_ raw: [ConnectedController]) -> [ConnectedController] {
        var byKey: [String: ConnectedController] = [:]
        for c in raw {
            let txKey = c.isBluetooth ? "bt" : c.transport.lowercased()
            let physSuffix = (c.physicalID?.isEmpty == false) ? ":\(c.physicalID!)" : ""
            let key = (c.vendorID != 0 || c.productID != 0)
                ? "\(c.vendorID):\(c.productID):\(txKey)\(physSuffix)"
                : "\(c.displayName.lowercased()):\(txKey)\(physSuffix)"
            if let existing = byKey[key] {
                let mergedName = existing.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? c.name
                    : existing.name
                let mergedTCC: Bool? = (existing.requiresTCCProperty == true || c.requiresTCCProperty == true)
                    ? true
                    : (existing.requiresTCCProperty ?? c.requiresTCCProperty)
                let mergedTransport = existing.isBluetooth
                    ? existing.transport
                    : (c.isBluetooth ? c.transport : (existing.transport.isEmpty ? c.transport : existing.transport))
                byKey[key] = ConnectedController(
                    name: mergedName,
                    vendorID: existing.vendorID != 0 ? existing.vendorID : c.vendorID,
                    productID: existing.productID != 0 ? existing.productID : c.productID,
                    transport: mergedTransport,
                    requiresTCCProperty: mergedTCC,
                    physicalID: existing.physicalID ?? c.physicalID
                )
            } else {
                byKey[key] = c
            }
        }
        return byKey.values.sorted {
            if $0.displayName != $1.displayName { return $0.displayName < $1.displayName }
            if $0.connectionLabel != $1.connectionLabel { return $0.connectionLabel < $1.connectionLabel }
            return ($0.physicalID ?? "") < ($1.physicalID ?? "")
        }
    }

    static func diagnose(inputMonitoring: ControllerAccessState,
                         accessibilityGranted: Bool,
                         location: AppBundleLocation) -> ControllerAccessDiagnosis {
        if location.needsMoveToApplications {
            return .moveAppToApplications(location)
        }
        if inputMonitoring == .granted {
            return .ready
        }
        if accessibilityGranted {
            return .accessibilityInsteadOfInputMonitoring(inputMonitoring)
        }
        return inputMonitoring == .denied ? .needsInputMonitoringReadd : .needsInputMonitoring
    }

    /// Compact, privacy-safe `SIL_CONTROLLERS` string for launch logs.
    static func summary(controllers: [ConnectedController],
                        location: AppBundleLocation,
                        inputMonitoringGranted: Bool,
                        accessibilityGranted: Bool) -> String {
        let unique = deduplicated(controllers)
        var parts: [String] = unique.isEmpty ? ["none"] : unique.map(\.diagnosticToken)
        switch location {
        case .installed: break
        case .appTranslocated: parts.append("loc=translocated")
        case .mountedDiskImage: parts.append("loc=dmg")
        }
        if !inputMonitoringGranted && accessibilityGranted {
            parts.append("ax=1,im=0")
        }
        return parts.joined(separator: ",")
    }

    /// Returns only direct non-symlink `io.siliconium.mw4.crossarch*` cache
    /// directories inside `$DARWIN_USER_CACHE_DIR`. Never follows symlinks and
    /// never touches other titles, Wine prefixes, or user game files.
    static func mw4ShaderCacheURLs(in cacheDir: URL) -> [URL] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let items = try? fm.contentsOfDirectory(
            at: cacheDir, includingPropertiesForKeys: keys, options: []
        ) else { return [] }
        return items.filter { url in
            guard url.lastPathComponent.hasPrefix("io.siliconium.mw4.crossarch") else { return false }
            guard let rv = try? url.resourceValues(forKeys: Set(keys)) else { return false }
            return rv.isDirectory == true && rv.isSymbolicLink != true
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// True ONLY when Siliconium should call `AVCaptureDevice.requestAccess(for: .audio)`
    /// before launching a fullscreen Wine game:
    /// - Never prompts once macOS has already decided (`.authorized`, `.denied`, `.restricted`).
    /// - Never prompts unconditionally when the player skipped Microphone (`.skip`) or
    ///   has not opted in yet (`.ask`) with no per-game `*_MIC_CAPTURE=1` toggle.
    /// - Prompts cleanly before fullscreen Wine starts when the player explicitly
    ///   chose `.allow` in Permissions OR explicitly enabled a per-game `*_MIC_CAPTURE=1` toggle.
    static func shouldRequestMicrophoneBeforeLaunch(
        policy: MicPermissionPolicy,
        auth: MicAuthorizationState,
        explicitTitleMicOptIn: Bool
    ) -> Bool {
        guard auth == .notDetermined else { return false }
        return policy == .allow || explicitTitleMicOptIn
    }

    /// Value exported as `SIL_MIC_CAPTURE` to child scripts and Wine processes.
    /// - `"1"` ONLY when macOS has authorized Microphone AND the player has not
    ///   explicitly chosen `.skip`. Preserves default multiplayer voice chat
    ///   (BO7) for players who already granted Microphone access.
    /// - `"0"` whenever Microphone is `.notDetermined`, `.denied`, `.restricted`,
    ///   or explicitly kept off (`.skip`), preventing mid-game TCC dialogs or freezes.
    static func silMicCaptureEnvValue(
        auth: MicAuthorizationState,
        policy: MicPermissionPolicy
    ) -> String {
        (auth == .authorized && policy != .skip) ? "1" : "0"
    }

    /// True when the player explicitly turned on a per-game `*_MIC_CAPTURE=1`
    /// setting (e.g. `BO6_MIC_CAPTURE`, `MW4_MIC_CAPTURE`, `COLDWAR_MIC_CAPTURE`,
    /// `MW19_MIC_CAPTURE`, `BO7_MIC_CAPTURE`, `IW8MOD_MIC_CAPTURE`).
    static func hasExplicitTitleMicOptIn(
        titleID: String,
        settings: [String: String],
        envOverrides: [String: String] = [:]
    ) -> Bool {
        let normalized = titleID
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .filter { $0.isLetter || $0.isNumber }
        guard !normalized.isEmpty else { return false }
        let key = "\(normalized)_MIC_CAPTURE"
        if let override = envOverrides[key] {
            return override == "1"
        }
        return settings[key] == "1"
    }
}
