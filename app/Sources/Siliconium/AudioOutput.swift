import AppKit
import CoreAudio
import os
import SwiftUI

// MARK: - CoreAudio Output Enumeration

/// Read-only macOS CoreAudio HAL enumerator for output-capable audio devices.
/// Queries global device properties (`kAudioObjectPropertyScopeGlobal`) first
/// so third-party USB/Thunderbolt AudioServerPlugIn drivers never drop out.
enum CoreAudioOutputEnumerator {
    static func enumerate() -> [AudioOutputDevice] {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        let defaultID = defaultOutputDeviceID(systemObject: systemObject)
        let ids = allDeviceIDs(systemObject: systemObject)
        var results: [AudioOutputDevice] = []
        results.reserveCapacity(ids.count)
        for deviceID in ids {
            guard isAlive(deviceID: deviceID) else { continue }
            let channels = outputChannelCount(deviceID: deviceID)
            guard channels > 0 else { continue }
            guard let rawUID = stringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceUID),
                  !rawUID.isEmpty else { continue }
            let rawName = stringProperty(deviceID: deviceID, selector: kAudioObjectPropertyName) ?? "Audio Output"
            let transport = transportType(deviceID: deviceID)
            let rate = sampleRate(deviceID: deviceID)
            results.append(AudioOutputDevice(
                uid: rawUID,
                name: rawName,
                transport: transport,
                outputChannels: channels,
                sampleRateHz: rate,
                isDefault: deviceID == defaultID
            ))
        }
        return AudioOutputState.sortDevices(results)
    }

    private static func allDeviceIDs(systemObject: AudioObjectID) -> [AudioDeviceID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &addr, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return [] }
        let allocatedCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.stride
        guard allocatedCount > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: AudioDeviceID(kAudioObjectUnknown), count: allocatedCount)
        guard AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &dataSize, &ids) == noErr else { return [] }
        let actualCount = min(allocatedCount, Int(dataSize) / MemoryLayout<AudioDeviceID>.stride)
        return ids.prefix(actualCount).filter { $0 != AudioDeviceID(kAudioObjectUnknown) }
    }

    private static func defaultOutputDeviceID(systemObject: AudioObjectID) -> AudioDeviceID {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &dataSize, &deviceID) == noErr else {
            return AudioDeviceID(kAudioObjectUnknown)
        }
        return deviceID
    }

    private static func isAlive(deviceID: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var alive: UInt32 = 1
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &dataSize, &alive)
        return status != noErr || alive != 0
    }

    private static func outputChannelCount(deviceID: AudioDeviceID) -> Int {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<UInt32>.size) else { return 0 }
        let allocSize = Int(dataSize)
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: allocSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: allocSize)
        var returnedSize = dataSize
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &returnedSize, raw) == noErr else { return 0 }
        let actualSize = min(allocSize, Int(returnedSize))
        guard actualSize >= MemoryLayout<UInt32>.size else { return 0 }
        let numBuffers = Int(raw.load(as: UInt32.self))
        guard numBuffers > 0 else { return 0 }
        let buffersOffset = MemoryLayout<AudioBufferList>.offset(of: \AudioBufferList.mBuffers) ?? MemoryLayout<AudioBuffer>.alignment
        guard actualSize > buffersOffset else { return 0 }
        let maxBuffers = (actualSize - buffersOffset) / MemoryLayout<AudioBuffer>.stride
        let safeBuffers = min(numBuffers, maxBuffers)
        guard safeBuffers > 0 else { return 0 }
        let bufferPtr = raw.advanced(by: buffersOffset).bindMemory(to: AudioBuffer.self, capacity: safeBuffers)
        var total = 0
        for idx in 0..<safeBuffers {
            total += Int(bufferPtr[idx].mNumberChannels)
        }
        return total
    }

    private static func stringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        for scope in [kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyScopeOutput] {
            var addr = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: scope,
                mElement: kAudioObjectPropertyElementMain
            )
            var unmanaged: Unmanaged<CFString>?
            var dataSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            let status = withUnsafeMutablePointer(to: &unmanaged) { ptr in
                AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &dataSize, ptr)
            }
            if status == noErr, let cf = unmanaged?.takeRetainedValue() {
                let value = cf as String
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    private static func transportType(deviceID: AudioDeviceID) -> AudioOutputTransport {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var raw: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &dataSize, &raw) == noErr else {
            return .other
        }
        switch raw {
        case kAudioDeviceTransportTypeBuiltIn: return .builtIn
        case kAudioDeviceTransportTypeUSB: return .usb
        case kAudioDeviceTransportTypeThunderbolt: return .thunderbolt
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .bluetooth
        case kAudioDeviceTransportTypeHDMI: return .hdmi
        case kAudioDeviceTransportTypeDisplayPort: return .displayPort
        case kAudioDeviceTransportTypeAirPlay: return .airPlay
        case kAudioDeviceTransportTypeVirtual: return .virtual
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate: return .aggregate
        case kAudioDeviceTransportTypePCI: return .pci
        default: return .other
        }
    }

    private static func sampleRate(deviceID: AudioDeviceID) -> Double {
        for scope in [kAudioObjectPropertyScopeOutput, kAudioObjectPropertyScopeGlobal] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: scope,
                mElement: kAudioObjectPropertyElementMain
            )
            var rate: Float64 = 0
            var dataSize = UInt32(MemoryLayout<Float64>.size)
            if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &dataSize, &rate) == noErr,
               rate.isFinite, rate > 0 {
                return rate
            }
        }
        return 0
    }
}

// MARK: - Live Zero-Polling CoreAudio Monitor

/// Publishes live macOS output devices and reacts instantaneously to USB /
/// Thunderbolt / Bluetooth hotplug and Sound output switches without polling.
@MainActor
final class AudioOutputMonitor: ObservableObject {
    @Published private(set) var devices: [AudioOutputDevice] = []

    private let listenerQueue = DispatchQueue(label: "io.github.siliconium.audio-output-monitor", qos: .utility)
    private let generationLock = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    private nonisolated(unsafe) var devicesListener: AudioObjectPropertyListenerBlock?
    private nonisolated(unsafe) var defaultListener: AudioObjectPropertyListenerBlock?
    private nonisolated(unsafe) var pendingWork: DispatchWorkItem?

    init() {
        devices = CoreAudioOutputEnumerator.enumerate()
        registerListeners()
    }

    deinit {
        pendingWork?.cancel()
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        if let block = devicesListener {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &addr, listenerQueue, block)
        }
        if let block = defaultListener {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &addr, listenerQueue, block)
        }
    }

    func refresh() {
        let gen = generationLock.withLock { value -> UInt64 in
            value &+= 1
            return value
        }
        listenerQueue.async { [weak self] in
            self?.pendingWork?.cancel()
            self?.pendingWork = nil
        }
        let updated = CoreAudioOutputEnumerator.enumerate()
        guard generationLock.withLock({ $0 }) == gen else { return }
        if devices != updated {
            devices = updated
        }
    }

    private func registerListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        let scheduleRefresh: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            self.pendingWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let gen = self.generationLock.withLock { value -> UInt64 in
                    value &+= 1
                    return value
                }
                let updated = CoreAudioOutputEnumerator.enumerate()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard self.generationLock.withLock({ $0 }) == gen else { return }
                        if self.devices != updated {
                            self.devices = updated
                        }
                    }
                }
            }
            self.pendingWork = work
            self.listenerQueue.asyncAfter(deadline: .now() + .milliseconds(80), execute: work)
        }

        let devBlock: AudioObjectPropertyListenerBlock = { _, _ in scheduleRefresh() }
        var devAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectAddPropertyListenerBlock(systemObject, &devAddr, listenerQueue, devBlock) == noErr {
            devicesListener = devBlock
        }

        let defBlock: AudioObjectPropertyListenerBlock = { _, _ in scheduleRefresh() }
        var defAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectAddPropertyListenerBlock(systemObject, &defAddr, listenerQueue, defBlock) == noErr {
            defaultListener = defBlock
        }
    }

    /// Opens macOS System Settings → Sound.
    static func openSoundSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension"),
           NSWorkspace.shared.open(url) {
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }
}

// MARK: - Quick-Access BO3 Audio Menu

/// Native macOS dropdown for selecting the shared Black Ops III audio output
/// directly from BO3 Steam (`.compact`) and BO3 EZZ / BOIII (`.labeled`).
struct BO3AudioMenu: View {
    enum Style {
        case compact
        case labeled
    }

    @EnvironmentObject var state: AppState
    @ObservedObject var monitor: AudioOutputMonitor
    let style: Style

    private var busy: Bool {
        state.running != nil || state.progress != nil || state.loggingOutSteam
    }

    private var resolved: AudioOutputState {
        state.bo3AudioState(devices: monitor.devices)
    }

    private var activeDefault: AudioOutputDevice? {
        monitor.devices.first(where: \.isDefault) ?? monitor.devices.first
    }

    private var buttonTitle: String {
        switch style {
        case .compact: resolved.compactButtonLabel()
        case .labeled: resolved.labeledButtonTitle()
        }
    }

    private var helpText: String {
        if state.running != nil {
            return "Quit the running game before changing audio output."
        }
        if state.loggingOutSteam {
            return "Wait for Steam logout to finish before changing audio output."
        }
        if state.progress != nil {
            return "Wait for the current task to finish before changing audio output."
        }
        return resolved.tooltip
    }

    var body: some View {
        Menu {
            Button {
                state.setBO3AudioDevice(nil)
            } label: {
                let title = AudioOutputState.automaticOptionTitle(defaultDevice: activeDefault)
                if resolved.isAutomatic {
                    Label(title, systemImage: "checkmark")
                } else {
                    Text(title)
                }
            }
            Text("Follows macOS Sound output automatically")
            if !monitor.devices.isEmpty {
                Divider()
                ForEach(monitor.devices) { device in
                    Button {
                        state.setBO3AudioDevice(device)
                    } label: {
                        if case .pinned(let pinned) = resolved, pinned.uid == device.uid {
                            Label(device.menuTitle, systemImage: "checkmark")
                        } else {
                            Text(device.menuTitle)
                        }
                    }
                }
            }
            if case .disconnectedFallback(_, let savedName, _) = resolved {
                Divider()
                Button {} label: {
                    Label("\(savedName) · Disconnected (using macOS Default)", systemImage: "checkmark")
                }
                .disabled(true)
            }
            Divider()
            Button("Open macOS Sound Settings…") {
                AudioOutputMonitor.openSoundSettings()
            }
        } label: {
            Label {
                Text(buttonTitle)
                    .lineLimit(1)
            } icon: {
                Image(systemName: resolved.symbolName)
                    .foregroundStyle(resolved.isWarning ? Color.orange : Color.primary)
            }
        }
        .fixedSize()
        .tint(resolved.isWarning ? .orange : nil)
        .disabled(busy)
        .accessibilityLabel("Black Ops III audio output")
        .accessibilityValue(buttonTitle)
        .help(helpText)
    }
}

// MARK: - Grouped Settings Section (Shared by BO3 Steam & BO3 EZZ Settings)

/// Shared grouped `Section("Audio")` embedded in both BO3 EZZ (`SettingsView`)
/// and BO3 Steam (`SteamTitleSettingsView`).
struct BO3AudioSettingsSection: View {
    @ObservedObject var monitor: AudioOutputMonitor
    @Binding var selectedUID: String
    @Binding var savedName: String

    private var activeDefault: AudioOutputDevice? {
        monitor.devices.first(where: \.isDefault) ?? monitor.devices.first
    }

    private var resolved: AudioOutputState {
        AudioOutputState.resolve(
            savedUID: selectedUID.isEmpty ? nil : selectedUID,
            savedName: savedName.isEmpty ? nil : savedName,
            devices: monitor.devices
        )
    }

    private var pickerBinding: Binding<String> {
        Binding(
            get: {
                AudioOutputState.isAutomaticValue(selectedUID) ? "" : selectedUID
            },
            set: { newUID in
                if AudioOutputState.isAutomaticValue(newUID) {
                    selectedUID = ""
                    savedName = ""
                } else {
                    selectedUID = newUID
                    if let match = monitor.devices.first(where: { $0.uid == newUID }) {
                        savedName = match.name
                    }
                }
            }
        )
    }

    var body: some View {
        Section("Audio") {
            Picker("Output device", selection: pickerBinding) {
                Text(AudioOutputState.automaticOptionTitle(defaultDevice: activeDefault))
                    .tag("")
                if !monitor.devices.isEmpty {
                    Divider()
                    ForEach(monitor.devices) { device in
                        Text(device.menuTitle).tag(device.uid)
                    }
                }
                if case .disconnectedFallback(let uid, let name, _) = resolved {
                    Divider()
                    Text("\(name) (Disconnected)").tag(uid)
                }
            }

            if case .disconnectedFallback(_, let name, let fallback) = resolved {
                Label {
                    Text("\"\(name)\" is currently disconnected. BO3 will fall back to macOS Default\(fallback.map { " (\($0.name))" } ?? "") and automatically return to this device when reconnected.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.system(size: 11))
                .foregroundStyle(.orange)
            }

            if let active = resolved.effectiveDevice {
                HStack(spacing: 6) {
                    Image(systemName: active.transport.symbolName)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("\(active.name) · \(active.formatSummary)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let adaptNote = active.adaptationNote {
                    Text(adaptNote)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Text(resolved.isAutomatic
                 ? "Follows macOS Sound output automatically (including external interfaces). Shared across BO3 Steam, EZZ (BOIII), and Mod Tools."
                 : "Routes BO3 Steam, EZZ (BOIII), and Mod Tools directly to this output without changing macOS Sound. Applies on next launch.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button("Refresh") { monitor.refresh() }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                Text("·").font(.system(size: 11)).foregroundStyle(.tertiary)
                Button("Open Sound Settings…") { AudioOutputMonitor.openSoundSettings() }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
            }
        }
        .onAppear { monitor.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            monitor.refresh()
        }
    }
}
