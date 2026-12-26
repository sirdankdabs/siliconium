import Foundation

/// Shared `settings.conf` keys for Black Ops III audio output routing
/// (BO3 Steam, BO3 EZZ / BOIII, and BO3 Mod Tools).
enum AudioOutputSettings {
    static let bo3DeviceKey = "BO3_AUDIO_DEVICE"
    static let bo3DeviceNameKey = "BO3_AUDIO_DEVICE_NAME"
}

/// Transport classification for a macOS CoreAudio output device.
enum AudioOutputTransport: String, Equatable, Hashable, Sendable, CaseIterable {
    case builtIn
    case usb
    case thunderbolt
    case bluetooth
    case hdmi
    case displayPort
    case airPlay
    case virtual
    case aggregate
    case pci
    case other

    var displayName: String {
        switch self {
        case .builtIn: "Built-in"
        case .usb: "USB"
        case .thunderbolt: "Thunderbolt"
        case .bluetooth: "Bluetooth"
        case .hdmi: "HDMI"
        case .displayPort: "DisplayPort"
        case .airPlay: "AirPlay"
        case .virtual: "Virtual"
        case .aggregate: "Aggregate"
        case .pci: "PCI"
        case .other: "External"
        }
    }

    var isExternal: Bool {
        switch self {
        case .usb, .thunderbolt, .bluetooth, .hdmi, .displayPort, .airPlay, .pci, .other:
            true
        case .builtIn, .virtual, .aggregate:
            false
        }
    }

    var symbolName: String {
        switch self {
        case .usb, .thunderbolt, .pci: "cable.connector"
        case .bluetooth: "headphones"
        case .hdmi, .displayPort: "display"
        case .airPlay: "airplayaudio"
        case .virtual, .aggregate: "waveform"
        case .builtIn, .other: "speaker.wave.2"
        }
    }

    /// Lower values appear earlier in sorted device lists (external hardware
    /// before built-in speakers, virtual/aggregate drivers last).
    var sortPriority: Int {
        switch self {
        case .usb, .thunderbolt, .pci: 0
        case .bluetooth, .hdmi, .displayPort, .airPlay, .other: 1
        case .builtIn: 2
        case .virtual, .aggregate: 3
        }
    }
}

/// Snapshot of a single live macOS CoreAudio output-capable device.
struct AudioOutputDevice: Identifiable, Equatable, Hashable, Sendable {
    let uid: String
    let name: String
    let transport: AudioOutputTransport
    let outputChannels: Int
    let sampleRateHz: Double
    let isDefault: Bool

    var id: String { uid }

    init(
        uid: String,
        name: String,
        transport: AudioOutputTransport,
        outputChannels: Int,
        sampleRateHz: Double,
        isDefault: Bool
    ) {
        self.uid = Self.sanitizeUID(uid)
        self.name = Self.sanitizeName(name)
        self.transport = transport
        self.outputChannels = max(0, outputChannels)
        self.sampleRateHz = sampleRateHz.isFinite && sampleRateHz > 0 ? sampleRateHz : 0
        self.isDefault = isDefault
    }

    /// Strips CR/LF/tabs/control characters, collapses internal whitespace runs,
    /// trims outer whitespace, and falls back to `"Audio Output"` when empty.
    static func sanitizeName(_ raw: String) -> String {
        var cleaned = String()
        cleaned.reserveCapacity(raw.count)
        var lastWasSpace = false
        for scalar in raw.unicodeScalars {
            let isLineBreakOrControl = scalar == "\r" || scalar == "\n" || scalar == "\t"
                || scalar.properties.generalCategory == .control
                || scalar.properties.generalCategory == .lineSeparator
                || scalar.properties.generalCategory == .paragraphSeparator
            let isWhitespace = isLineBreakOrControl || scalar.properties.isWhitespace
            if isWhitespace {
                if !cleaned.isEmpty && !lastWasSpace {
                    cleaned.append(" ")
                    lastWasSpace = true
                }
            } else {
                cleaned.unicodeScalars.append(scalar)
                lastWasSpace = false
            }
        }
        while cleaned.last == " " {
            cleaned.removeLast()
        }
        return cleaned.isEmpty ? "Audio Output" : cleaned
    }

    /// Preserves CoreAudio UID characters verbatim (including spaces, `#`, `:`, `,`)
    /// while stripping only CR/LF so `settings.conf` lines can never be split.
    static func sanitizeUID(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
    }

    /// Truncates a device label cleanly to fit compact toolbar/row buttons.
    static func compact(_ text: String, maxLength: Int = 18) -> String {
        guard maxLength > 0 else { return "" }
        guard text.count > maxLength else { return text }
        if maxLength == 1 { return "…" }
        var prefix = String(text.prefix(maxLength - 1))
        while prefix.last == " " { prefix.removeLast() }
        if prefix.isEmpty {
            return String(text.prefix(maxLength - 1)) + "…"
        }
        return prefix + "…"
    }

    func compactName(maxLength: Int = 18) -> String {
        Self.compact(name, maxLength: maxLength)
    }

    var formattedSampleRate: String? {
        guard sampleRateHz > 0 else { return nil }
        let kHz = sampleRateHz / 1000.0
        if abs(kHz - kHz.rounded()) < 0.05 {
            return "\(Int(kHz.rounded())) kHz"
        }
        return String(format: "%.1f kHz", locale: Locale(identifier: "en_US_POSIX"), kHz)
    }

    /// Detailed summary for Settings captions and tooltips (omits `"2 ch"` for
    /// standard stereo built-in output to keep copy uncluttered).
    var formatSummary: String {
        var parts = [transport.displayName]
        if outputChannels > 0 && (outputChannels != 2 || transport.isExternal) {
            parts.append("\(outputChannels) ch")
        }
        if let rate = formattedSampleRate {
            parts.append(rate)
        }
        return parts.joined(separator: " · ")
    }

    /// Compact suffix used inside dropdown menus and pickers.
    var menuDetail: String {
        var parts = [transport.displayName]
        if outputChannels > 0 && outputChannels != 2 {
            parts.append("\(outputChannels) ch")
        }
        if let rate = formattedSampleRate {
            parts.append(rate)
        }
        return parts.joined(separator: " · ")
    }

    var menuTitle: String {
        "\(name) · \(menuDetail)"
    }

    /// True when the interface exposes >2 output channels or >48 kHz sample rate
    /// and Siliconium's CoreAudio driver transparently adapts it for BO3.
    var needsAdaptationNote: Bool {
        outputChannels > 2 || sampleRateHz > 48_000
    }

    var adaptationNote: String? {
        needsAdaptationNote ? "Automatically adapted to 48 kHz stereo for BO3." : nil
    }
}

/// Resolved BO3 audio output state combining saved preferences and live devices.
enum AudioOutputState: Equatable, Sendable {
    case automatic(activeDefault: AudioOutputDevice?)
    case pinned(device: AudioOutputDevice)
    case disconnectedFallback(savedUID: String, savedName: String, activeDefault: AudioOutputDevice?)

    static func isAutomaticValue(_ raw: String?) -> Bool {
        guard let raw else { return true }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let lower = trimmed.lowercased()
        return lower == "auto" || lower == "default"
    }

    /// Deterministic ordering: active macOS default first, then external
    /// interfaces before built-in speakers, virtual/aggregate drivers last.
    static func sortDevices(_ devices: [AudioOutputDevice]) -> [AudioOutputDevice] {
        devices.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            if lhs.transport.sortPriority != rhs.transport.sortPriority {
                return lhs.transport.sortPriority < rhs.transport.sortPriority
            }
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.uid < rhs.uid
        }
    }

    static func resolve(
        savedUID: String?,
        savedName: String?,
        devices: [AudioOutputDevice]
    ) -> AudioOutputState {
        let activeDefault = devices.first(where: \.isDefault) ?? devices.first
        if isAutomaticValue(savedUID) {
            return .automatic(activeDefault: activeDefault)
        }
        let cleanUID = AudioOutputDevice.sanitizeUID(savedUID ?? "")
        if let matched = devices.first(where: { $0.uid == cleanUID }) {
            return .pinned(device: matched)
        }
        let fallbackName: String = {
            guard let savedName else { return "Saved Audio Device" }
            let trimmed = savedName.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Saved Audio Device" : AudioOutputDevice.sanitizeName(savedName)
        }()
        return .disconnectedFallback(
            savedUID: cleanUID,
            savedName: fallbackName,
            activeDefault: activeDefault
        )
    }

    var effectiveDevice: AudioOutputDevice? {
        switch self {
        case .automatic(let activeDefault): activeDefault
        case .pinned(let device): device
        case .disconnectedFallback(_, _, let activeDefault): activeDefault
        }
    }

    var isWarning: Bool {
        if case .disconnectedFallback = self { return true }
        return false
    }

    var isAutomatic: Bool {
        if case .automatic = self { return true }
        return false
    }

    var symbolName: String {
        switch self {
        case .disconnectedFallback:
            "exclamationmark.triangle.fill"
        case .automatic(let activeDefault):
            activeDefault?.transport.symbolName ?? "speaker.wave.2"
        case .pinned(let device):
            device.transport.symbolName
        }
    }

    /// Compact label for the button-dense BO3 Steam row.
    func compactButtonLabel(maxNameLength: Int = 16) -> String {
        switch self {
        case .automatic:
            "Audio"
        case .pinned(let device):
            device.compactName(maxLength: maxNameLength)
        case .disconnectedFallback(_, let savedName, _):
            AudioOutputDevice.compact(savedName, maxLength: maxNameLength)
        }
    }

    /// Descriptive label for the spacious BO3 EZZ / BOIII detail page.
    func labeledButtonTitle(maxNameLength: Int = 20) -> String {
        switch self {
        case .automatic(let activeDefault):
            if let activeDefault {
                return "Audio: Auto (\(activeDefault.compactName(maxLength: maxNameLength)))"
            }
            return "Audio: Automatic"
        case .pinned(let device):
            return "Audio: \(device.compactName(maxLength: maxNameLength))"
        case .disconnectedFallback(_, let savedName, _):
            return "Audio: \(AudioOutputDevice.compact(savedName, maxLength: maxNameLength)) (Disconnected)"
        }
    }

    var automaticOptionTitle: String {
        if let def = effectiveDefaultForAutomaticLabel {
            return "Automatic (macOS Default — \(def.name))"
        }
        return "Automatic (macOS Default)"
    }

    private var effectiveDefaultForAutomaticLabel: AudioOutputDevice? {
        switch self {
        case .automatic(let activeDefault), .disconnectedFallback(_, _, let activeDefault):
            activeDefault
        case .pinned:
            nil
        }
    }

    static func automaticOptionTitle(defaultDevice: AudioOutputDevice?) -> String {
        if let defaultDevice {
            return "Automatic (macOS Default — \(defaultDevice.name))"
        }
        return "Automatic (macOS Default)"
    }

    var tooltip: String {
        switch self {
        case .automatic(let activeDefault):
            guard let activeDefault else {
                return "BO3 audio output: Automatic (macOS Default). Shared across BO3 Steam, EZZ (BOIII), and Mod Tools."
            }
            var text = "BO3 audio output: Automatic (macOS Default — \(activeDefault.name) · \(activeDefault.formatSummary)). Shared across BO3 Steam, EZZ (BOIII), and Mod Tools."
            if let note = activeDefault.adaptationNote {
                text += " \(note)"
            }
            return text
        case .pinned(let device):
            var text = "BO3 audio output: \(device.name) (\(device.formatSummary)). Shared across BO3 Steam, EZZ (BOIII), and Mod Tools."
            if let note = device.adaptationNote {
                text += " \(note)"
            }
            return text
        case .disconnectedFallback(_, let savedName, let activeDefault):
            let fallback = activeDefault.map { " (\($0.name))" } ?? ""
            return "Saved BO3 audio output \"\(savedName)\" is disconnected. Falling back to macOS Default\(fallback) until it is reconnected."
        }
    }

    /// Privacy-safe one-line summary for `LogView.diagnosticHeader`.
    static func diagnosticSummary(
        devices: [AudioOutputDevice],
        savedBO3UID: String?,
        savedBO3Name: String?
    ) -> String {
        let activeDefault = devices.first(where: \.isDefault) ?? devices.first
        let base: String
        if let activeDefault {
            let ratePart = activeDefault.formattedSampleRate.map { ", \($0)" } ?? ""
            let chPart = activeDefault.outputChannels > 0 ? ", \(activeDefault.outputChannels)ch" : ""
            base = "\(activeDefault.name) (\(activeDefault.transport.displayName)\(chPart)\(ratePart))"
        } else {
            base = "none"
        }
        let resolved = resolve(savedUID: savedBO3UID, savedName: savedBO3Name, devices: devices)
        switch resolved {
        case .automatic:
            return base
        case .pinned(let device):
            let ratePart = device.formattedSampleRate.map { ", \($0)" } ?? ""
            let chPart = device.outputChannels > 0 ? ", \(device.outputChannels)ch" : ""
            return "\(base) · BO3: \(device.name) (\(device.transport.displayName)\(chPart)\(ratePart))"
        case .disconnectedFallback(_, let savedName, _):
            return "\(base) · BO3: \(savedName) (disconnected, fallback to default)"
        }
    }
}
