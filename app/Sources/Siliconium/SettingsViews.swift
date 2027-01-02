import AppKit
import SwiftUI

// MARK: - Settings, Info, Log & Setup Note

/// Keep the title and actions visible while the grouped form scrolls.
private struct SettingsPanel<Content: View>: View {
    let title: String
    let tall: Bool
    var canSave = true
    var restoreDefaults: (() -> Void)? = nil
    let close: () -> Void
    let save: () -> Void
    let content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(title) settings")
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close without saving")
                .help("Close without saving")
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)
            content
            Divider()
            HStack {
                if let restoreDefaults {
                    Button("Restore Defaults", action: restoreDefaults)
                        .help("Restore this game's settings. Choose Save to apply them.")
                }
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Save") { save(); close() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(maxWidth: 540, maxHeight: tall ? 640 : 560)
    }
}

private struct GameFolderSection: View {
    @EnvironmentObject var state: AppState
    let folder: URL
    let change: (() -> Void)?

    var body: some View {
        Section("Game folder") {
            HStack {
                Text(folder.path)
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    .help(folder.path)
                Spacer(minLength: 8)
                if let change {
                    Button("Change…", action: change)
                        .fixedSize()
                        .disabled(state.running != nil || state.progress != nil)
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                    .fixedSize()
            }
        }
    }
}

private struct PatchToggle: View {
    let title: String
    let info: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 6) {
            Toggle(isOn: $isOn) {
                Text(title).fixedSize(horizontal: false, vertical: true)
            }
            InfoButton(text: info, label: "About \(title)")
        }
    }
}

private struct DiscordPresenceSection: View {
    @Binding var enabled: Bool

    var body: some View {
        Section {
            Toggle("Show activity in Discord", isOn: $enabled)
        } header: {
            Text("Discord")
        } footer: {
            Text("Updates your native macOS Discord status while a game is running.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

private struct IW8WarzoneRuntimeControls: View {
    @EnvironmentObject var state: AppState
    let game: Game
    @Binding var preferences: IW8Preferences
    @State private var showGraphicsConfig = false

    private var isIW8x: Bool { game == .iw8x }
    private var resKey: String { isIW8x ? "IW8X_RES" : "IW8MOD_RES" }
    private var macOSMajor: Int { ProcessInfo.processInfo.operatingSystemVersion.majorVersion }
    private var supportsMetal4: Bool { macOSMajor >= 27 }
    private var automaticMetal: Int {
        // kit/iw8x.sh defaults to D3DM_MTL4=0 (Metal 3), matching non-Warzone MW19.
        IW8Runtime.crossarch.automaticMetal(macOS: macOSMajor, warzone: !isIW8x,
                                            isVerdansk: !isIW8x && state.snapshot.iw8IsVerdansk,
                                            isV138: !isIW8x && state.snapshot.iw8IsV138)
    }

    var body: some View {
        Section(isIW8x ? "Modern Warfare (2019) · IW8x" : "Modern Warfare (2019) · IW8-Mod") {
            Picker("Fullscreen resolution", selection: $preferences.resolution) {
                Text("Automatic").tag("")
                Text("1920 × 1080").tag("1920 1080")
                Text("2560 × 1440").tag("2560 1440")
                Text("Keep desktop resolution").tag("none")
                if let saved = state.settings[resKey], !["", "none", "1920 1080", "2560 1440"].contains(saved) {
                    Text("Custom (\(saved))").tag(saved)
                }
            }
            Text("Automatic follows Smart display mode. Choose 1080p for smoother play or 1440p for more detail. Your desktop resolution returns when you quit.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Engine and graphics") {
            LabeledContent("Engine", value: "Wine 12 ARM64 · CrossArchitecture")
            Picker("Frame buffering", selection: $preferences.buffering) {
                Text("Automatic").tag(IW8Preferences.Buffering.automatic)
                Text("2 buffers").tag(IW8Preferences.Buffering.double)
                Text("3 buffers").tag(IW8Preferences.Buffering.triple)
            }
            Text("Automatic uses 3 buffers on Macs with 16 GB or more memory and 2 buffers on 8–12 GB Macs.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("GPTK 4 renderer", selection: $preferences.metal) {
                Text("Automatic (Metal \(automaticMetal))").tag("auto")
                Text("Metal 4 · macOS 27+").tag("1").disabled(!supportsMetal4)
                Text("Metal 3").tag("0")
            }
            Picker("MetalFX", selection: $preferences.metalFX) {
                Text("Automatic (on)").tag("auto")
                Text("On").tag("1")
                Text("Off").tag("0")
            }
            if !isIW8x {
                Text(state.snapshot.iw8VersionInfo)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Text("Uses Wine 12 ARM64 CrossArch + Apple GPTK 4 with Metal Direct scanout on macOS 27+. Choose DLSS in the game to use MetalFX Temporal where available.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        Section("In-game graphics config") {
            HStack {
                Button("Edit Graphics Config…") { showGraphicsConfig = true }
                    .disabled(state.running != nil)
                Spacer()
            }
            Text(isIW8x
                 ? "Edit render resolution, textures, shadows, anti-aliasing, filtering and FOV directly in IW8x's config.cfg with automatic backups."
                 : (state.snapshot.iw8IsV138
                    ? "Edit render resolution, textures, shadows, anti-aliasing and filtering directly in config.cfg with automatic backups — especially useful on 1.38 (MP + Warzone) where the in-game Graphics menu returns to gameplay."
                    : "Edit render resolution, textures, shadows, anti-aliasing and filtering directly in config.cfg with automatic backups."))
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .sheet(isPresented: $showGraphicsConfig) {
            IW8GraphicsConfigSheet(isIW8x: isIW8x).environmentObject(state)
        }
        Section("Apple Game Porting Toolkit 4") {
            if !supportsMetal4 {
                Label(isIW8x
                      ? "Modern Warfare (2019) (IW8x) requires macOS 27 or later."
                      : "Modern Warfare (2019) (IW8-Mod) requires macOS 27 or later.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else {
                BO7GPTK4Card(compact: true, gameLabel: isIW8x ? "IW8x" : "IW8-Mod", requiresCrossArch: true)
            }
        }
    }
}

private struct IWDX12RuntimeControls: View {
    @EnvironmentObject var state: AppState
    let titleId: String
    let titleName: String
    @Binding var preferences: IWDX12Preferences

    private var prefix: String { titleId.uppercased() }
    private var macOSMajor: Int { ProcessInfo.processInfo.operatingSystemVersion.majorVersion }
    private var supportsMetal4: Bool { macOSMajor >= 27 }
    private var automaticMetal: Int {
        IWDX12Runtime.crossarch.automaticMetal(macOS: macOSMajor)
    }

    var body: some View {
        Section("Display") {
            Picker("Fullscreen resolution", selection: $preferences.resolution) {
                Text("Automatic").tag("")
                Text("1920 × 1080").tag("1920 1080")
                Text("2560 × 1440").tag("2560 1440")
                Text("Keep desktop resolution").tag("none")
                if let saved = state.settings["\(prefix)_RES"], !["", "none", "1920 1080", "2560 1440"].contains(saved) {
                    Text("Custom (\(saved))").tag(saved)
                }
            }
            Text("Automatic follows Smart display mode. Choose 1080p for smoother play or 1440p for more detail. Your desktop resolution returns when you quit.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Engine and graphics") {
            LabeledContent("Engine", value: "Wine ARM64 · CrossArchitecture")
            if !supportsMetal4 {
                Text("\(titleName) requires macOS 27 or later with Wine 12 ARM64 CrossArchitecture and Apple GPTK 4.")
                    .font(.caption).foregroundStyle(.orange)
            } else if !state.snapshot.coldWarCrossArchKit {
                Text("Import the full Apple GPTK 4 disk image (with CrossArchitecture) below to run \(titleName).")
                    .font(.caption).foregroundStyle(.orange)
            }
            Picker("Frame buffering", selection: $preferences.buffering) {
                Text("Automatic").tag(IW8Preferences.Buffering.automatic)
                Text("2 buffers").tag(IW8Preferences.Buffering.double)
                Text("3 buffers").tag(IW8Preferences.Buffering.triple)
            }
            Text("Automatic uses 3 buffers on Macs with 16 GB or more memory and 2 buffers on 8–12 GB Macs.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("GPTK 4 renderer", selection: $preferences.metal) {
                Text("Automatic (Metal \(automaticMetal))").tag("auto")
                Text("Metal 4 · macOS 27+").tag("1").disabled(!supportsMetal4)
                Text("Metal 3").tag("0")
            }
            Picker("MetalFX", selection: $preferences.metalFX) {
                Text("Automatic (on)").tag("auto")
                Text("On").tag("1")
                Text("Off").tag("0")
            }
            Text("Uses Wine 12 ARM64 CrossArch + Apple GPTK 4 with Metal Direct scanout on macOS 27+. Choose DLSS in the game for MetalFX Temporal where available.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        Section("Apple Game Porting Toolkit 4") {
            BO7GPTK4Card(compact: true, gameLabel: titleName, requiresCrossArch: true)
        }
    }
}

private struct IW8RuntimeControls: View {
    @EnvironmentObject var state: AppState
    @Binding var preferences: IW8Preferences
    var steamMW19: Bool = false

    private var macOSMajor: Int { ProcessInfo.processInfo.operatingSystemVersion.majorVersion }
    private var supportsMetal4: Bool { macOSMajor >= 27 }
    private var automaticMetal: Int {
        IW8Runtime.crossarch.automaticMetal(macOS: macOSMajor, warzone: false, isVerdansk: false, isV138: false)
    }

    var body: some View {
        Section("Engine and graphics") {
            LabeledContent("Engine", value: "Wine ARM64 · CrossArchitecture")
            if !supportsMetal4 {
                Text("Call of Duty: Modern Warfare requires macOS 27 or later with Wine 12 ARM64 CrossArchitecture and Apple GPTK 4.")
                    .font(.caption).foregroundStyle(.orange)
            } else if !state.snapshot.iw8CrossArchKit {
                Text("Import the full Apple GPTK 4 disk image (with CrossArchitecture) below to run Call of Duty: Modern Warfare.")
                    .font(.caption).foregroundStyle(.orange)
            }
            Picker("Frame buffering", selection: $preferences.buffering) {
                Text("Automatic").tag(IW8Preferences.Buffering.automatic)
                Text("2 buffers").tag(IW8Preferences.Buffering.double)
                Text("3 buffers").tag(IW8Preferences.Buffering.triple)
            }
            Text("Automatic uses 3 buffers on Macs with 16 GB or more memory and 2 buffers on 8–12 GB Macs. On a 16 GB M1 Pro with Metal 3, camera turns were smoother with 2 buffers in Hackney Yard. Changes apply to both modes on the next launch.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Picker("GPTK 4 renderer", selection: $preferences.metal) {
                Text("Automatic (Metal \(automaticMetal))").tag("auto")
                Text("Metal 4 · macOS 27+").tag("1").disabled(!supportsMetal4)
                Text("Metal 3").tag("0")
            }
            Picker("MetalFX", selection: $preferences.metalFX) {
                Text("Automatic (on)").tag("auto")
                Text("On").tag("1")
                Text("Off").tag("0")
            }
            Text("Uses Wine 12 ARM64 CrossArch + Apple GPTK 4 (Metal 3) with Metal Direct scanout on macOS 27+. Choose DLSS in the game to use MetalFX Temporal where available.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        Section("Apple Game Porting Toolkit 4") {
            BO7GPTK4Card(compact: true, gameLabel: "Call of Duty: Modern Warfare", requiresCrossArch: true)
        }
    }
}

struct IW8GraphicsConfigSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    var isIW8x: Bool = false

    @State private var selectedLane: IW8GraphicsLane = .crossarch
    @State private var configURL: URL?
    @State private var originalText = ""
    @State private var savedValues: IW8GraphicsValues = .balanced
    @State private var draftValues: IW8GraphicsValues = .balanced
    @State private var savedFOV: Int? = nil
    @State private var draftFOV: Int? = nil
    @State private var backups: [URL] = []
    @State private var statusMessage = ""
    @State private var statusIsError = false

    private var buildFamily: IW8BuildFamily { state.snapshot.iw8BuildInfo.family }
    private var lanes: [IW8GraphicsLane] { IW8GraphicsConfigStore.availableLanes() }
    private var buildLabel: String { IW8GraphicsConfigStore.buildTag(for: buildFamily) }
    private var hasLoadedConfig: Bool { !originalText.isEmpty && configURL != nil }
    private var aaChoices: [String] { isIW8x ? IW8xGraphicsConfigStore.aaChoices : IW8GraphicsValues.aaChoices }
    private var hasChanges: Bool { draftValues != savedValues || draftFOV != savedFOV }

    private func defaultLane() -> IW8GraphicsLane { .crossarch }

    private func backupDir(for lane: IW8GraphicsLane) -> URL {
        if isIW8x {
            return IW8xGraphicsConfigStore.backupDirectory(home: Paths.home)
        }
        return IW8GraphicsConfigStore.backupDirectory(home: Paths.home, family: buildFamily, lane: lane)
    }

    private func reload() {
        originalText = ""
        configURL = nil
        savedFOV = nil
        draftFOV = nil
        statusIsError = false
        let bdir = backupDir(for: selectedLane)
        backups = IW8GraphicsConfigStore.listBackups(in: bdir)
        if isIW8x {
            guard let url = IW8xGraphicsConfigStore.locateConfig(home: Paths.home) else {
                statusMessage = "No IW8x config.cfg found yet. Open IW8x and launch the game once first."
                return
            }
            do {
                let text = try IW8GraphicsConfigStore.readRegularText(at: url)
                let parsed = try IW8xGraphicsConfigStore.transform(text).values
                configURL = url
                originalText = text
                savedValues = parsed.graphics
                draftValues = parsed.graphics
                savedFOV = parsed.fov
                draftFOV = parsed.fov
                statusMessage = "Loaded \(url.lastPathComponent). Close IW8x before applying; changes take effect on next launch."
            } catch {
                statusIsError = true
                statusMessage = error.localizedDescription
            }
            return
        }
        guard let url = IW8GraphicsConfigStore.locateConfig(home: Paths.home, family: buildFamily, lane: selectedLane) else {
            statusMessage = "No config.cfg found for \(selectedLane.title) (v\(buildLabel)) yet. Launch the game once with this engine first."
            return
        }
        do {
            let text = try IW8GraphicsConfigStore.readRegularText(at: url)
            let parsed = try IW8GraphicsConfigStore.transform(text).values
            configURL = url
            originalText = text
            savedValues = parsed
            draftValues = parsed
            statusMessage = "Loaded \(url.lastPathComponent). Close the game before applying; changes take effect on next launch."
        } catch {
            statusIsError = true
            statusMessage = error.localizedDescription
        }
    }

    private func previewBackup(_ url: URL, label: String) {
        do {
            let text = try IW8GraphicsConfigStore.readRegularText(at: url)
            if isIW8x {
                let parsed = try IW8xGraphicsConfigStore.transform(text).values
                draftValues = parsed.graphics
                if savedFOV != nil { draftFOV = parsed.fov }
            } else {
                draftValues = try IW8GraphicsConfigStore.transform(text).values
            }
            statusIsError = false
            statusMessage = "\(label) backup loaded into preview. Click Apply Settings to save."
        } catch {
            statusIsError = true
            statusMessage = error.localizedDescription
        }
    }

    private func applyChanges() {
        guard let url = configURL else { return }
        do {
            if isIW8x {
                try IW8xGraphicsConfigStore.save(
                    configURL: url,
                    backupDir: backupDir(for: selectedLane),
                    expectedOriginal: originalText,
                    newValues: IW8xGraphicsValues(graphics: draftValues, fov: draftFOV)
                )
                reload()
                statusIsError = false
                statusMessage = "Saved and verified (backup created). Launch IW8x to use the updated graphics settings."
            } else {
                try IW8GraphicsConfigStore.save(
                    configURL: url,
                    backupDir: backupDir(for: selectedLane),
                    expectedOriginal: originalText,
                    newValues: draftValues
                )
                reload()
                statusIsError = false
                statusMessage = "Saved and verified (backup created). Launch IW8-Mod to use the updated graphics settings."
            }
        } catch {
            statusIsError = true
            statusMessage = error.localizedDescription
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isIW8x ? "IW8x Graphics Config" : "IW8-Mod Graphics Config").font(.title3.bold())
                    Text(isIW8x
                         ? "\(selectedLane.title) · edits IW8x config.cfg directly with automatic backups"
                         : "\(selectedLane.title) · Build v\(buildLabel) · edits config.cfg directly with automatic backups")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Reload") { reload() }
            }

            if !isIW8x && lanes.count > 1 {
                Picker("Engine profile", selection: $selectedLane) {
                    ForEach(lanes) { lane in
                        Text(lane.title).tag(lane)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: selectedLane) { _, _ in reload() }

                Text("Select the engine profile you launch with. Editing this config leaves your Siliconium engine choice unchanged.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("Presets:").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Button("Performance") { draftValues = .performance }
                        .buttonStyle(.bordered).tint(draftValues == .performance ? .accentColor : nil)
                    Button("Balanced") { draftValues = .balanced }
                        .buttonStyle(.bordered).tint(draftValues == .balanced ? .accentColor : nil)
                    Button("Quality") { draftValues = .quality }
                        .buttonStyle(.bordered).tint(draftValues == .quality ? .accentColor : nil)
                    Spacer()
                }
                Divider()

                HStack {
                    Text("Render resolution").frame(width: 150, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { Double(draftValues.renderResolution) },
                            set: { draftValues.renderResolution = Int($0.rounded()) }
                        ),
                        in: 50...100,
                        step: 1
                    )
                    Text("\(draftValues.renderResolution)%").monospacedDigit().frame(width: 42, alignment: .trailing)
                    Text("\(savedValues.renderResolution)%")
                        .font(.caption).foregroundStyle(.secondary).frame(width: 72, alignment: .trailing)
                }

                HStack {
                    Text("Texture quality").frame(width: 150, alignment: .leading)
                    Picker("Texture quality", selection: $draftValues.textureQuality) {
                        ForEach(IW8GraphicsValues.textureChoices, id: \.self) { v in
                            Text(IW8GraphicsValues.textureLabel(v)).tag(v)
                        }
                    }
                    .labelsHidden()
                    Text(IW8GraphicsValues.textureLabel(savedValues.textureQuality))
                        .font(.caption).foregroundStyle(.secondary).frame(width: 72, alignment: .trailing)
                }

                HStack {
                    Text("Shadow quality").frame(width: 150, alignment: .leading)
                    Picker("Shadow quality", selection: $draftValues.shadowQuality) {
                        ForEach(IW8GraphicsValues.shadowChoices, id: \.self) { v in
                            Text(v).tag(v)
                        }
                    }
                    .labelsHidden()
                    Text(savedValues.shadowQuality)
                        .font(.caption).foregroundStyle(.secondary).frame(width: 72, alignment: .trailing)
                }

                HStack {
                    Text("Anti-aliasing").frame(width: 150, alignment: .leading)
                    Picker("Anti-aliasing", selection: $draftValues.antiAliasing) {
                        ForEach(aaChoices, id: \.self) { v in
                            Text(v).tag(v)
                        }
                    }
                    .labelsHidden()
                    Text(savedValues.antiAliasing)
                        .font(.caption).foregroundStyle(.secondary).frame(width: 72, alignment: .trailing)
                }

                HStack {
                    Text("Anisotropic filtering").frame(width: 150, alignment: .leading)
                    Picker("Anisotropic filtering", selection: $draftValues.anisotropic) {
                        ForEach(IW8GraphicsValues.anisoChoices, id: \.self) { v in
                            Text(IW8GraphicsValues.anisoLabel(v)).tag(v)
                        }
                    }
                    .labelsHidden()
                    Text(IW8GraphicsValues.anisoLabel(savedValues.anisotropic))
                        .font(.caption).foregroundStyle(.secondary).frame(width: 72, alignment: .trailing)
                }

                if isIW8x, let currentFOV = draftFOV, let savedFOV {
                    HStack {
                        Text("Field of view").frame(width: 150, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { Double(currentFOV) },
                                set: { draftFOV = Int($0.rounded()) }
                            ),
                            in: Double(IW8xGraphicsConfigStore.fovRange.lowerBound)...Double(IW8xGraphicsConfigStore.fovRange.upperBound),
                            step: 1
                        )
                        Text("\(currentFOV)°").monospacedDigit().frame(width: 42, alignment: .trailing)
                        Text("\(savedFOV)°")
                            .font(.caption).foregroundStyle(.secondary).frame(width: 72, alignment: .trailing)
                    }
                }

                Text("Right column shows saved values. Presets and backup restores are previews until applied.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .disabled(!hasLoadedConfig)
            .padding(14)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))

            HStack {
                Button("Original") {
                    if let first = backups.first { previewBackup(first, label: "Original") }
                }
                .disabled(backups.isEmpty)
                Button("Previous") {
                    if let last = backups.last { previewBackup(last, label: "Previous") }
                }
                .disabled(backups.isEmpty)
                Spacer()
                Button("Done") { dismiss() }
                Button("Apply Settings") { applyChanges() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!hasLoadedConfig || !hasChanges || state.running != nil)
            }

            if !statusMessage.isEmpty {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(statusIsError ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear {
            selectedLane = defaultLane()
            reload()
        }
    }
}

private struct ColdWarRuntimeControls: View {
    @EnvironmentObject var state: AppState
    @Binding var graphics: ColdWarGraphics

    private var supportsMetal4: Bool { ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 }

    var body: some View {
        Section("Engine and graphics") {
            LabeledContent("Engine", value: "Wine ARM64 · CrossArchitecture")
            Picker("Frame buffering", selection: $graphics.buffering) {
                Text("Automatic").tag(IW8Preferences.Buffering.automatic)
                Text("2 buffers").tag(IW8Preferences.Buffering.double)
                Text("3 buffers").tag(IW8Preferences.Buffering.triple)
            }
            Picker("GPTK 4 renderer", selection: $graphics.metal) {
                Text("Automatic (Metal \(supportsMetal4 ? 4 : 3))").tag("auto")
                Text("Metal 4 · macOS 27+").tag("1").disabled(!supportsMetal4)
                Text("Metal 3").tag("0")
            }
            Picker("MetalFX", selection: $graphics.metalFX) {
                Text("Automatic (on)").tag("auto")
                Text("On").tag("1")
                Text("Off").tag("0")
            }
        }
        Section("Apple Game Porting Toolkit 4") {
            if !supportsMetal4 {
                Label("Cold War requires macOS 27 or later.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else if state.snapshot.coldWarCrossArchKit {
                Label("D3DMetal and CrossArchitecture installed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Text("Import the full GPTK 4 disk image from Apple to include CrossArchitecture.")
                HStack {
                    Button(state.bo7GPTK4Importing ? "Importing…" : "Import .dmg…") {
                        state.promptImportBO7GPTK4(trashAfterImport: false)
                    }
                    .disabled(state.bo7GPTK4Importing || state.running != nil)
                    Button("Apple’s GPTK page") { state.openAppleGPTK4Page() }
                }
                if let message = state.bo7GPTK4Error {
                    Text(message).foregroundStyle(.orange)
                }
            }
        }
    }
}

private struct BO6RuntimeControls: View {
    @EnvironmentObject var state: AppState
    @Binding var graphics: BO6Graphics

    private var supportsMetal4: Bool { ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 }
    private var usesMetal4: Bool { graphics.metal == "1" || (graphics.metal == "auto" && supportsMetal4) }
    private var usesMetalFX: Bool { graphics.metalFX != "0" }

    var body: some View {
        Section("Engine and graphics") {
            LabeledContent("Engine", value: "Wine ARM64 · CrossArchitecture")
            Picker("Frame buffering", selection: $graphics.buffering) {
                Text("Automatic").tag(IW8Preferences.Buffering.automatic)
                Text("2 buffers").tag(IW8Preferences.Buffering.double)
                Text("3 buffers").tag(IW8Preferences.Buffering.triple)
            }
            Picker("GPTK 4 renderer", selection: $graphics.metal) {
                Text("Automatic (Metal \(supportsMetal4 ? 4 : 3))").tag("auto")
                Text("Metal 4 · macOS 27+").tag("1").disabled(!supportsMetal4)
                Text("Metal 3").tag("0")
            }
            Picker("MetalFX", selection: $graphics.metalFX) {
                Text("Automatic (on)").tag("auto")
                Text("On").tag("1")
                Text("Off").tag("0")
            }
            Picker("Frame generation (DLSS)", selection: $graphics.dlssFg) {
                Text("Automatic").tag("auto")
                Text("On").tag("1")
                Text("Off").tag("0")
            }
            .disabled(!usesMetal4 || !usesMetalFX)
            if !usesMetal4 || !usesMetalFX {
                Text("Enable Metal 4 and MetalFX to use native Metal 4 frame generation.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Automatic uses your Mac’s GPU to decide when to enable native Metal 4 frame generation. Choose Off for lower input latency.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        Section("Apple Game Porting Toolkit 4") {
            if !supportsMetal4 {
                Label("Black Ops 6 requires macOS 27 or later.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else {
                BO7GPTK4Card(compact: true, gameLabel: "Call of Duty: Black Ops 6", requiresCrossArch: true)
            }
        }
    }
}

private struct MW4RuntimeControls: View {
    @EnvironmentObject var state: AppState
    @Binding var graphics: MW4Graphics

    private var supportsMetal4: Bool { ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 }
    private var usesMetal4: Bool { graphics.metal == "1" || (graphics.metal == "auto" && supportsMetal4) }
    private var usesMetalFX: Bool { graphics.metalFX != "0" }
    private var lowMemoryMac: Bool { ProcessInfo.processInfo.physicalMemory <= 12 * 1024 * 1024 * 1024 }

    var body: some View {
        Section("Engine and graphics") {
            if lowMemoryMac {
                Label("This Mac has 12 GB or less of unified memory. Siliconium uses a conservative VRAM budget and 2 frame buffers by default to reduce memory pressure; close other apps before playing.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LabeledContent("Engine", value: "Wine ARM64 · CrossArchitecture")
            Picker("Frame buffering", selection: $graphics.buffering) {
                Text("Automatic").tag(IW8Preferences.Buffering.automatic)
                Text("2 buffers").tag(IW8Preferences.Buffering.double)
                Text("3 buffers").tag(IW8Preferences.Buffering.triple)
            }
            Text("Automatic uses 3 buffers on Macs with 16 GB or more memory so Frame Generation never stalls, and 2 buffers on 8–12 GB Macs (3 when Frame Generation is active).")
                .font(.caption).foregroundStyle(.secondary)
            Picker("GPTK 4 renderer", selection: $graphics.metal) {
                Text("Automatic (Metal \(supportsMetal4 ? 4 : 3))").tag("auto")
                Text("Metal 4 · macOS 27+").tag("1").disabled(!supportsMetal4)
                Text("Metal 3").tag("0")
            }
            Picker("Texture quality", selection: $graphics.textureQuality) {
                ForEach(MW4TextureQuality.allCases) { quality in
                    Text(quality.title).tag(quality)
                }
            }
            Text("Automatic picks a safe level for your Mac's memory. Higher texture quality uses more unified memory (on 8 to 16 GB Macs, Normal or Low helps prevent stutter or memory pressure).")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Frame generation (DLSS)", selection: $graphics.dlssFg) {
                Text("Automatic").tag("auto")
                Text("On").tag("1")
                Text("Off").tag("0")
            }
            .disabled(!usesMetal4 || !usesMetalFX)
            if !usesMetal4 || !usesMetalFX {
                Text("Enable Metal 4 and MetalFX above to use native Metal 4 frame generation.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Automatic keeps Frame Generation off on Tier 1-2 Macs for crisp native frames and low latency, and enables it on high-FPS Tier 3-4 (>=24 GB) Metal 4 Macs. Choose On to opt in manually.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Picker("Reflection updates", selection: $graphics.reflectionStages) {
                Text("Automatic (Four stages)").tag("keep")
                Text("One stage (original)").tag("1")
                Text("Two stages").tag("2")
                Text("Four stages").tag("4")
            }
            Text("Siliconium defaults to Four stages for higher FPS without changing resolution. Choose One or Two stages for faster reflection updates.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Aiming input device", selection: $graphics.aimInput) {
                Text("Automatic").tag("auto")
                Text("Controller").tag("controller")
                Text("Mouse & Keyboard").tag("mouse")
            }
            Text("Automatic enables Controller whenever a USB or Bluetooth gamepad is connected, without permanently locking out future launches. If you switch back to Mouse & Keyboard in-game, Siliconium respects that choice until you switch again or select Controller here.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Apple Game Porting Toolkit 4") {
            if !supportsMetal4 {
                Label("Modern Warfare 4 requires macOS 27 or later.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else {
                BO7GPTK4Card(compact: true, gameLabel: "Call of Duty: Modern Warfare 4", requiresCrossArch: true)
            }
        }
    }
}

private struct IWPadControllerSection: View {
    @Binding var preferences: IWPadPreferences

    private var hasCustomSensitivity: Bool {
        preferences.sensitivity != "auto" &&
            !IWPadPreferences.sensitivityPresets.contains { $0.tag == preferences.sensitivity }
    }

    private var hasCustomDeadzone: Bool {
        preferences.deadzone != "auto" &&
            !IWPadPreferences.deadzonePresets.contains { $0.tag == preferences.deadzone }
    }

    var body: some View {
        Section("Classic Controller (IW-Pad)") {
            Picker("Button Layout", selection: $preferences.buttonLayout) {
                Text("In-Game Default").tag("auto")
                ForEach(IWPadPreferences.buttonLayoutPresets, id: \.tag) { preset in
                    Text(preset.label).tag(preset.tag)
                }
            }
            Picker("Stick Layout", selection: $preferences.stickLayout) {
                Text("In-Game Default").tag("auto")
                ForEach(IWPadPreferences.stickLayoutPresets, id: \.tag) { preset in
                    Text(preset.label).tag(preset.tag)
                }
            }
            Picker("Look Sensitivity", selection: $preferences.sensitivity) {
                Text("In-Game Default").tag("auto")
                ForEach(IWPadPreferences.sensitivityPresets, id: \.tag) { preset in
                    Text(preset.label).tag(preset.tag)
                }
                if hasCustomSensitivity {
                    Text("Custom (\(preferences.sensitivity))").tag(preferences.sensitivity)
                }
            }
            Picker("Stick Deadzone", selection: $preferences.deadzone) {
                Text("In-Game Default").tag("auto")
                ForEach(IWPadPreferences.deadzonePresets, id: \.tag) { preset in
                    Text(preset.label).tag(preset.tag)
                }
                if hasCustomDeadzone {
                    Text("Custom (\(preferences.deadzone))").tag(preferences.deadzone)
                }
            }
            Picker("Invert Look", selection: $preferences.invert) {
                Text("In-Game Default").tag("auto")
                Text("Off").tag("0")
                Text("On").tag("1")
            }
            Picker("Vibration (Rumble)", selection: $preferences.rumble) {
                Text("In-Game Default").tag("auto")
                Text("On").tag("1")
                Text("Off").tag("0")
            }
            Text("Applies across all IW-Pad titles (CoD1, UO, CoD2, WaW, MW2 32/64-bit, MW3 32/64-bit). In-Game Default leaves your in-game controller settings untouched.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    let game: Game
    var close: () -> Void
    @State private var iw8 = IW8Preferences()
    @State private var iwpad = IWPadPreferences()
    @State private var fps = "monitor"
    @State private var patches: [String: Bool] = [:]
    @State private var deadzone = 0.08
    @State private var name = "Player"
    @State private var mods = ""
    @State private var discordPresence = true
    @State private var psBluetoothRumble = true
    @State private var bo3AudioUID = ""
    @State private var bo3AudioName = ""
    @State private var mw2EnhancedDX12 = false
    @State private var mw2EnhancedMetal = "auto"
    @State private var showMW2GPTK4Sheet = false

    private var isIW8CrossArch: Bool { game == .iw8mod || game == .iw8x }
    private var panelTitle: String {
        switch game {
        case .iw8mod: return "Modern Warfare (2019) (IW8-Mod)"
        case .iw8x: return "Modern Warfare (2019) (IW8x)"
        default: return game.title
        }
    }

    var body: some View {
        SettingsPanel(title: panelTitle, tall: isIW8CrossArch,
                      restoreDefaults: isIW8CrossArch ? restoreIW8Defaults : (game == .boiii ? restoreBOIIIDefaults : nil),
                      close: close, save: save, content: form)
            .onAppear {
                load()
                if isIW8CrossArch { state.refreshBO7Status() }
            }
    }

    private func restoreIW8Defaults() {
        iw8 = IW8Preferences()
        psBluetoothRumble = true
        fps = state.settings["MAXFPS"] == nil ? "monitor" : "global"
        for p in Patch.for(game) { patches[p.key] = p.defaultOn }
    }

    private func restoreBOIIIDefaults() {
        fps = "monitor"
        name = "Player"
        bo3AudioUID = ""
        bo3AudioName = ""
        mw2EnhancedDX12 = false
        mw2EnhancedMetal = "auto"
        for p in Patch.for(.boiii) { patches[p.key] = p.defaultOn }
    }

    private var form: some View {
        Form {
            if let folder = state.folder(for: game) {
                let canChange = game.usesPlutonium || [Game.iw4, .cod4x, .iw6x, .s1x, .iw7mod, .horizonmw, .iw8mod, .iw8x, .boiii].contains(game)
                GameFolderSection(folder: folder, change: canChange ? {
                    state.chooseFolder(for: game)
                    if state.folder(for: game) != folder { close() }
                } : nil)
            }
            if isIW8CrossArch {
                IW8WarzoneRuntimeControls(game: game, preferences: $iw8)
            }
            Section("Play") {
                if !game.usesPlutonium && game != .cod4x && !game.usesCBLauncher && game != .horizonmw && !isIW8CrossArch && game != .ownFiles {
                    TextField("Player name (offline)", text: $name)
                }
                Picker("Frame-rate cap", selection: $fps) {
                    if isIW8CrossArch, let global = state.settings["MAXFPS"] {
                        Text("Global default (\(global == "0" ? "No cap" : "\(global) FPS"))").tag("global")
                    }
                    Text("Monitor's refresh rate").tag("monitor")
                    Text("240").tag("240"); Text("160").tag("160"); Text("120").tag("120")
                    Text("80").tag("80"); Text("60").tag("60"); Text("40").tag("40"); Text("No cap").tag("0")
                }
            }
            if game == .boiii {
                BO3AudioSettingsSection(monitor: state.audioOutputs,
                                        selectedUID: $bo3AudioUID,
                                        savedName: $bo3AudioName)
            }
            if game == .iw5 {
                Section("Display") {
                    Text("Modern Warfare 3 starts at your display’s resolution with 2× anti-aliasing. Adjust both in the game’s Video options.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            let gamePatches = Patch.for(game)
            let hasOptInPatches = gamePatches.contains { !$0.defaultOn }
            Section {
                ForEach(gamePatches) { patch in
                    PatchToggle(title: patch.title, info: patch.info,
                                isOn: Binding(get: { patches[patch.key] ?? patch.defaultOn }, set: { patches[patch.key] = $0 }))
                }
            } header: {
                HStack {
                    Text("Patches")
                    Spacer()
                    Button(hasOptInPatches ? "Restore defaults" : "Turn all on") {
                        for p in gamePatches { patches[p.key] = p.defaultOn }
                    }
                    .buttonStyle(.link).font(.system(size: 11))
                }
            } footer: {
                Text(hasOptInPatches
                     ? "Changes apply the next time the game starts."
                     : "All patches are on by default. Changes apply the next time the game starts.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if game == .bo2 {
                Section("Shaders") {
                    HStack {
                        Text("Open one map offline in Plutonium to cache common shaders. The game closes automatically. New areas and effects may still flash briefly.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer()
                        BO2ShaderMenu(folder: state.folder(for: game)) { map in
                            save()
                            close()
                            state.prepareShaders(.bo2, map: map)
                        }
                        .disabled(!state.plutoniumInstalled || !state.engineInstalled || state.running != nil || state.progress != nil)
                    }
                }
            }
            if game == .waw || game == .bo1 || game == .iw4 {
                Section("Shaders") {
                    HStack {
                        Text("The game opens each map offline to cache its shaders, then closes automatically. Allow 1–2 minutes per map.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Prepare all maps") {
                            save()
                            close()
                            state.prepareShaders(game)
                        }
                        .fixedSize()
                        .disabled(state.running != nil || state.progress != nil || state.folder(for: game) == nil)
                    }
                }
            }
            Section("Controller") {
                if game == .iw5 {
                    Text("Plutonium supports Xbox controllers. Modern Warfare 3 keeps its stick settings in the game (Options → Controls → Gamepad).")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if game == .boiii {
                    Text("Connect the controller before starting BOIII. For Bluetooth, including Switch Pro, check Input Monitoring using the link below.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if game == .iw4 {
                    Text("Modern Warfare 2 keeps its controller settings in the game (Options → Controls).")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if game.usesCBLauncher {
                    Text("Connect your controller and accept the in-game prompt to switch to gamepad. Adjust it in Options → Controls.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if game == .horizonmw {
                    Text("Connect an Xbox or PlayStation controller and configure it in Options → Controls.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if isIW8CrossArch {
                    Text(IW8Preferences.controllers)
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if game == .cod4x {
                    Text("Siliconium maps your controller to keyboard and mouse inputs. Your keyboard bindings stay the same.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Stick deadzone")
                            if game == .ownFiles {
                                Text("World at War and Black Ops II").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .fixedSize()
                        Slider(value: $deadzone, in: 0.02...0.25, step: 0.01)
                            .accessibilityLabel("Stick deadzone")
                            .accessibilityValue(Text(String(format: "%.2f", deadzone)))
                        Text(String(format: "%.2f", deadzone)).monospacedDigit().frame(width: 36)
                    }
                    if game == .ownFiles {
                        DisclosureGroup("Controller support by game") {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Call of Duty, United Offensive, Call of Duty 2, Call of Duty 4, Modern Warfare 2 and Modern Warfare 3 use Siliconium’s controller mapping. IW3SP-MOD and IW-Pad add native support where available.")
                                Text("World at War Campaign & Zombies (1.0–1.7, Steam and Offline) support all wired and Bluetooth controllers with console aim assist, button icons, and menu navigation via IW-Pad, or native 1.2+ XInput without mods.")
                                Text("Black Ops II, Ghosts, Advanced Warfare, Modern Warfare Remastered, WWII, Modern Warfare (2019), Modern Warfare 2 Remastered, Black Ops: Cold War, Black Ops 6 and Modern Warfare 4 support controllers directly.")
                                Text("In Modern Warfare (2019), Black Ops 6, Black Ops 7 and Modern Warfare 4, switch Settings → Controller → Aiming Input Device to Controller in-game. After updating Siliconium, remove and re-add Siliconium in System Settings → Privacy & Security → Input Monitoring if a Bluetooth controller stops responding.")
                            }
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if [.iw8mod, .iw8x, .t9mod, .t10mod, .kronos, .ownFiles, .steam].contains(game) {
                    Toggle("PlayStation Bluetooth rumble (DualSense / DualShock 4)", isOn: $psBluetoothRumble)
                    Text("Enabled by default so Bluetooth DualSense, DualSense Edge, and DualShock 4 controllers stay connected with vibration active. Turn off only if a third-party DualShock 4 clone disconnects over Bluetooth.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ControllerCheckView()
            }
            if game == .steam || game == .ownFiles {
                IWPadControllerSection(preferences: $iwpad)
            }
            DiscordPresenceSection(enabled: $discordPresence)
            if ![Game.steam, .battlenet, .plutonium, .ownFiles, .alterware].contains(game) {
                StorageCleanupSettingsSection(gameID: game.rawValue, gameTitle: panelTitle) { id in
                    close()
                    state.openStorageCleanup(gameID: id)
                }
            } else {
                Section("Storage & Shaders") {
                    HStack {
                        Text("Inspect and clean macOS shader caches, orphaned runtimes, and logs.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Button("Manage…") {
                            close()
                            state.openStorageCleanup()
                        }
                        .fixedSize()
                    }
                }
            }
            if game.usesPlutonium {
                Section("LAN") {
                    TextField("LAN player name", text: $name)
                    if game == .bo2 {
                        TextField("Extra arguments", text: $mods, prompt: Text("+set fs_game mods/dlc5"))
                    }
                    Menu("Play on LAN") {
                        ForEach(game.modes) { mode in
                            Button(mode.title) {
                                save()
                                close()
                                state.play(game, mode: mode, lan: true)
                            }
                        }
                    }
                    .disabled(state.running != nil || state.progress != nil)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private func load() {
        let s = state.settings
        if game == .iw8mod {
            iw8 = IW8Preferences(s.values, warzone: true)
            let cap = s["IW8MOD_MAX_FPS"] ?? (s["MAXFPS"] == nil ? "monitor" : "global")
            fps = cap == "auto" ? "monitor" : cap
        } else if game == .iw8x {
            iw8 = IW8Preferences(iw8x: s.values)
            let cap = s["IW8X_MAX_FPS"] ?? (s["MAXFPS"] == nil ? "monitor" : "global")
            fps = cap == "auto" ? "monitor" : cap
        } else {
            fps = s["MAXFPS"] ?? "monitor"
        }
        for p in Patch.for(game) {
            patches[p.key] = p.isEnabled(in: s.values)
        }
        deadzone = Double(s["STICK_DEADZONE"] ?? "") ?? 0.08
        name = s["PLAYER_NAME"] ?? "Player"
        mods = s["BO2_MODS"] ?? ""
        discordPresence = state.discordPresenceEnabled
        psBluetoothRumble = s["SIL_PS_BT_RUMBLE"] != "0"
        if game == .steam || game == .ownFiles {
            iwpad = IWPadPreferences(s.values)
        }
        if game == .boiii {
            bo3AudioUID = state.bo3AudioDeviceUID ?? ""
            bo3AudioName = state.bo3AudioDeviceName ?? ""
        }
    }

    private func save() {
        if game == .iw8mod {
            iw8.save(to: &state.settings.values, warzone: true)
            let monitor = state.settings["MAXFPS"] == nil ? nil : "auto"
            state.settings["IW8MOD_MAX_FPS"] = fps == "global" ? nil : (fps == "monitor" ? monitor : fps)
        } else if game == .iw8x {
            iw8.saveIW8x(to: &state.settings.values)
            let monitor = state.settings["MAXFPS"] == nil ? nil : "auto"
            state.settings["IW8X_MAX_FPS"] = fps == "global" ? nil : (fps == "monitor" ? monitor : fps)
        } else {
            state.settings["MAXFPS"] = fps == "monitor" ? nil : fps
            state.settings["STICK_DEADZONE"] = String(format: "%.2f", deadzone)
            state.settings["PLAYER_NAME"] = name
            state.settings["BO2_MODS"] = mods
        }
        if game == .steam || game == .ownFiles {
            iwpad.save(to: &state.settings.values)
        }
        let s = state.settings
        for p in Patch.for(game) {
            let desired = patches[p.key] ?? p.defaultOn
            if p.key.hasSuffix("_MIC_CAPTURE"), desired, s[p.key] != p.onValue, state.micPermissionPolicy == .skip {
                state.settings["MIC_PERMISSION_POLICY"] = nil
            }
            p.apply(desired, to: &state.settings.values)
        }
        if game == .boiii {
            state.setBO3AudioDevice(uid: bo3AudioUID, name: bo3AudioName, save: false)
        }
        if [.iw8mod, .iw8x, .t9mod, .t10mod, .kronos, .ownFiles, .steam].contains(game) {
            state.settings["SIL_PS_BT_RUMBLE"] = psBluetoothRumble ? nil : "0"
        }
        state.setDiscordPresenceEnabled(discordPresence)
        state.refreshStatusSnapshot()
    }
}

/// Per-title settings panel for Steam Library and Offline ("Your Own Game Files") games.
struct SteamTitleSettingsView: View {
    @EnvironmentObject var state: AppState
    let target: SteamSettingsTarget
    var close: () -> Void
    @State private var iw8 = IW8Preferences()
    @State private var iwDX12 = IWDX12Preferences()
    @State private var coldWarGraphics = ColdWarGraphics()
    @State private var bo6Graphics = BO6Graphics()
    @State private var mw4Graphics = MW4Graphics()
    @State private var fps = "global"
    @State private var q3Res = "native"
    @State private var customWidth = ""
    @State private var customHeight = ""
    @State private var wmglStretch = "1"
    @State private var wawIcons = "auto"
    @State private var iwpad = IWPadPreferences()
    @State private var confirmMW19Reset = false
    @State private var bo7Metal = "auto"
    @State private var bo7DlssFg = "auto"
    @State private var mwiiiDlssFg = "auto"
    @State private var mw4DialogueKeys = false
    @State private var mw4ScreenAccess = false
    @State private var showMW4TexturesSheet = false
    @State private var patches: [String: Bool] = [:]
    @State private var discordPresence = true
    @State private var psBluetoothRumble = true
    @State private var bo3AudioUID = ""
    @State private var bo3AudioName = ""
    @State private var mw2EnhancedDX12 = false
    @State private var mw2EnhancedMetal = "auto"
    @State private var showMW2GPTK4Sheet = false

    private var isCrossArchControllerTitle: Bool {
        ["mw4", "bo6", "bo7", "coldwar", "mw19", "mwii", "mwiii", "vanguard"].contains(target.id)
    }

    private var mw4UpscalingSelection: Binding<String> {
        Binding(
            get: {
                if mw4Graphics.metalFX == "0" { return "off" }
                if mw4Graphics.upscalingQuality == .auto { return "auto" }
                return mw4Graphics.upscalingQuality.rawValue
            },
            set: { newValue in
                if newValue == "off" {
                    mw4Graphics.metalFX = "0"
                    mw4Graphics.upscalingQuality = .auto
                } else if newValue == "auto" {
                    mw4Graphics.metalFX = "auto"
                    mw4Graphics.upscalingQuality = .auto
                } else if let q = MW4UpscalingQuality(rawValue: newValue) {
                    mw4Graphics.metalFX = "1"
                    mw4Graphics.upscalingQuality = q
                }
            }
        )
    }

    private var mw4EffectiveResolution: MW4EffectiveResolution {
        let screen = NSScreen.screens.first ?? NSScreen.main
        let ptW = max(640, Int((screen?.frame.width ?? 1920).rounded()))
        let ptH = max(360, Int((screen?.frame.height ?? 1080).rounded()))
        let scale = max(1.0, screen?.backingScaleFactor ?? 1.0)
        let pxW = max(ptW, Int((Double(ptW) * scale).rounded()))
        let pxH = max(ptH, Int((Double(ptH) * scale).rounded()))
        let hardware = MW4HardwareProfile.hostProfile(gpuCores: MW4HardwareProfile.hostGPUCores)
        return MW4EffectiveResolution.compute(
            resolutionSetting: mw4Graphics.resolution,
            metalFX: mw4Graphics.metalFX,
            upscalingQuality: mw4Graphics.upscalingQuality,
            desktopPointWidth: ptW,
            desktopPointHeight: ptH,
            desktopPixelWidth: pxW,
            desktopPixelHeight: pxH,
            hardware: hardware
        )
    }

    private var titlePatches: [SteamTitlePatch] {
        SteamTitlePatch.forTitle(target.id, isOffline: target.isOffline)
    }
    private var isIWDX12: Bool { IWDX12Preferences.titleIds.contains(target.id) }
    private var maxFpsKey: String { "STEAM_\(target.id.uppercased())_MAXFPS" }
    private var legacyMaxFpsKey: String? {
        switch target.id {
        case "bo7": return "BO7_MAX_FPS"
        case "bo6": return "BO6_MAX_FPS"
        case "mw4": return "MW4_MAX_FPS"
        case "mw19": return "MW19_MAX_FPS"
        case "mwii": return "MWII_MAX_FPS"
        case "mwiii": return "MWIII_MAX_FPS"
        case "vanguard": return "VANGUARD_MAX_FPS"
        default: return nil
        }
    }
    private var q3ResKey: String { "STEAM_\(target.id.uppercased())_Q3_RES" }
    private var wmglStretchKey: String { "STEAM_\(target.id.uppercased())_WMGL_STRETCH" }
    private var globalMaxFps: String? { state.settings["MAXFPS"] }
    private var isQ3Title: Bool { target.id == "cod1" || target.id == "uo" || target.id == "cod2" }
    private var isCoD1GLTitle: Bool { target.id == "cod1" || target.id == "uo" }
    private var isIWPadTitle: Bool { IWPadPreferences.titleIds.contains(target.id) }

    private var folderPath: String? {
        if target.id == "bo7", !state.bo7Status.folder.isEmpty { return state.bo7Status.folder }
        return target.folderPath
    }

    /// Two blank fields leave resolution control to the game. An incomplete
    /// or invalid size must not silently switch to that mode when saved.
    private var customResolution: String? {
        let width = customWidth.trimmingCharacters(in: .whitespacesAndNewlines)
        let height = customHeight.trimmingCharacters(in: .whitespacesAndNewlines)
        if width.isEmpty && height.isEmpty { return "custom" }
        guard let w = Int(width), let h = Int(height),
              (320...7680).contains(w), (240...4320).contains(h) else { return nil }
        return "\(w)x\(h)"
    }

    var body: some View {
        let tall = ["bo7", "mw19", "coldwar", "bo6", "mw4", "mwii", "mwiii", "vanguard"].contains(target.id)
            || (target.id == "mw2" && !target.isOffline)
        SettingsPanel(title: target.title, tall: tall, canSave: q3Res != "custom" || customResolution != nil,
                      restoreDefaults: restoreDefaults, close: close, save: save, content: form)
            .onAppear {
                load()
                if tall { state.refreshBO7Status() }
            }
            .sheet(isPresented: $showMW4TexturesSheet) {
                MW4TexturesSheet().environmentObject(state)
            }
            .sheet(isPresented: $showMW2GPTK4Sheet) {
                BO7GPTK4SetupSheet(steamTitle: SteamTitle.catalog.first { $0.id == "mw2" }, requiresCrossArch: false)
                    .environmentObject(state)
            }
            .onChange(of: showMW4TexturesSheet) { _, isPresented in
                if !isPresented && target.id == "mw4" {
                    mw4Graphics.syncHDTextureSettings(from: MW4Graphics(state.settings.values))
                }
            }
    }

    private func restoreDefaults() {
        fps = "global"
        q3Res = "native"
        customWidth = ""
        customHeight = ""
        wmglStretch = "1"
        wawIcons = "auto"
        bo7Metal = "auto"
        bo7DlssFg = "auto"
        mwiiiDlssFg = "auto"
        mw4DialogueKeys = false
        bo3AudioUID = ""
        bo3AudioName = ""
        mw2EnhancedDX12 = false
        mw2EnhancedMetal = "auto"
        if target.id == "mw19" { iw8 = IW8Preferences() }
        if isIWDX12 { iwDX12 = IWDX12Preferences() }
        if target.id == "coldwar" { coldWarGraphics = ColdWarGraphics() }
        if target.id == "bo6" { bo6Graphics = BO6Graphics() }
        if target.id == "mw4" { mw4Graphics = MW4Graphics() }
        if isCrossArchControllerTitle { psBluetoothRumble = true }
        for p in titlePatches { patches[p.key] = fallbackState(for: p, in: state.settings) }
    }

    private var form: some View {
        Form {
            if let path = folderPath, !path.isEmpty {
                GameFolderSection(folder: URL(fileURLWithPath: path),
                                  change: target.id == "bo7" ? { state.locateBO7Folder() } : nil)
            }
            if target.id == "bo7" {
                Section("Apple Game Porting Toolkit 4") {
                    BO7GPTK4Card(compact: true, requiresCrossArch: true)
                }
            } else if target.id == "mw19" {
                IW8RuntimeControls(preferences: $iw8, steamMW19: !target.isOffline)
            } else if isIWDX12 {
                IWDX12RuntimeControls(titleId: target.id, titleName: target.title, preferences: $iwDX12)
            } else if target.id == "coldwar" {
                ColdWarRuntimeControls(graphics: $coldWarGraphics)
            } else if target.id == "bo6" {
                bo6PlaySettings
                BO6RuntimeControls(graphics: $bo6Graphics)
            } else if target.id == "mw4" {
                mw4PlaySettings
                MW4RuntimeControls(graphics: $mw4Graphics)
            } else if target.id == "mw2" && !target.isOffline {
                mw2EnhancedDX12Section
            }
            Section("Play") {
                Picker("Frame-rate cap", selection: $fps) {
                    if let g = globalMaxFps {
                        Text("Global default (\(g == "0" ? "No cap" : "\(g) FPS"))").tag("global")
                        Text("Monitor's refresh rate").tag("auto")
                    } else {
                        Text("Monitor's refresh rate").tag("global")
                    }
                    if isQ3Title { Text("250 (max COD1Plus)").tag("250") }
                    Text("240").tag("240")
                    Text("160").tag("160")
                    if isQ3Title { Text("125 (classic Q3)").tag("125") }
                    Text("120").tag("120")
                    Text("80").tag("80")
                    Text("60").tag("60")
                    Text("40").tag("40")
                    Text("No cap").tag("0")
                }
                if target.id == "cod1" {
                    Text("COD1Plus multiplayer limits competitive play to 43–250 FPS, including with IW-Pad. No cap uses 250 FPS.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if isCoD1GLTitle {
                    Picker("Resolution", selection: $q3Res) {
                        Text("Native (display size)").tag("native")
                        Text("1440×1080 (4:3)").tag("1440x1080")
                        Text("1280×960 (4:3)").tag("1280x960")
                        Text("1024×768 (4:3)").tag("1024x768")
                        Text("Custom…").tag("custom")
                    }
                    if q3Res == "custom" {
                        HStack(spacing: 8) {
                            Text("Custom size")
                            Spacer()
                            TextField("Width in pixels", text: $customWidth, prompt: Text("Width"))
                                .labelsHidden().textFieldStyle(.roundedBorder)
                                .frame(width: 74)
                            Text("×").foregroundStyle(.secondary)
                            TextField("Height in pixels", text: $customHeight, prompt: Text("Height"))
                                .labelsHidden().textFieldStyle(.roundedBorder)
                                .frame(width: 74)
                        }
                        if customResolution == nil {
                            Text("Enter a width of 320–7680 and a height of 240–4320 pixels, or clear both fields.")
                                .font(.callout).foregroundStyle(.orange)
                        } else {
                            Text("Leave both fields blank to use the resolution set in the game or in config_mp.cfg.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    if q3Res != "native" {
                        Picker("4:3 scaling", selection: $wmglStretch) {
                            Text("Stretched (fullscreen)").tag("1")
                            Text("Black bars (keep aspect)").tag("0")
                        }
                    }
                }
            }
            if target.id == "bo3" {
                BO3AudioSettingsSection(monitor: state.audioOutputs,
                                        selectedUID: $bo3AudioUID,
                                        savedName: $bo3AudioName)
            }
            Section {
                ForEach(titlePatches) { patch in
                    PatchToggle(title: patch.title, info: patch.info,
                                isOn: Binding(get: { patches[patch.key] ?? patch.defaultOn }, set: { patches[patch.key] = $0 }))
                }
            } header: {
                Text("Patches")
            } footer: {
                Text("Changes apply to \(target.title) on the next launch. Per-game toggles override global defaults only when changed.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section("Controller") {
                if target.id == "waw" {
                    Picker("IW-Pad button icons", selection: $wawIcons) {
                        Text("Automatic").tag("auto")
                        Text("Xbox").tag("xbox")
                        Text("PlayStation").tag("playstation")
                    }
                }
                if isCrossArchControllerTitle {
                    Toggle("PlayStation Bluetooth rumble (DualSense / DualShock 4)", isOn: $psBluetoothRumble)
                    Text("Enabled by default so Bluetooth DualSense, DualSense Edge, and DualShock 4 controllers stay connected with vibration active. Turn off only if a third-party DualShock 4 clone disconnects over Bluetooth.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(controllerNote)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                ControllerCheckView()
            }
            if isIWPadTitle {
                IWPadControllerSection(preferences: $iwpad)
            }
            DiscordPresenceSection(enabled: $discordPresence)
            StorageCleanupSettingsSection(gameID: target.id, gameTitle: target.title) { id in
                close()
                state.openStorageCleanup(gameID: id)
            }
            if target.id == "bo7" {
                Section("Black Ops 7 Runtime") {
                    LabeledContent("Engine", value: "Wine ARM64 · CrossArchitecture")
                    let supportsMetal4 = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
                    let bo7UsingCrossArch = supportsMetal4 && state.bo7Status.crossArchInstalled
                    let bo7AutoMetal = supportsMetal4 ? 4 : 3
                    let bo7UsesMetal4 = bo7Metal == "1" || (bo7Metal == "auto" && bo7AutoMetal == 4)
                    Picker("GPTK 4 renderer", selection: $bo7Metal) {
                        Text("Automatic (Metal \(bo7AutoMetal))").tag("auto")
                        Text("Metal 4 · macOS 27+").tag("1").disabled(!supportsMetal4)
                        Text("Metal 3").tag("0")
                    }
                    Picker("Frame generation (DLSS)", selection: $bo7DlssFg) {
                        Text("Automatic").tag("auto")
                        Text("On").tag("1")
                        Text("Off").tag("0")
                    }
                    .disabled(!bo7UsingCrossArch || !bo7UsesMetal4 || patches["BO7_METALFX"] == false)
                    if !bo7UsingCrossArch {
                        Text("Black Ops 7 requires macOS 27 or later and the full Apple GPTK 4 disk image (with CrossArchitecture).")
                            .font(.callout).foregroundStyle(.orange)
                    } else if !bo7UsesMetal4 || patches["BO7_METALFX"] == false {
                        Text("Enable Metal 4 and MetalFX to use native Metal 4 frame generation.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text("Automatic uses your Mac’s GPU to decide when to enable native Metal 4 frame generation. Choose Off for lower input latency.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Text(bo7UsingCrossArch
                         ? "Black Ops 7 uses Wine 12 ARM64 with CrossArch and Metal 4 in its own Wine prefix. Your game folder stays untouched."
                         : "Import the full Apple GPTK 4 disk image (with CrossArchitecture) above on macOS 27 or later.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Reset BO7 runtime…", role: .destructive) {
                        if state.resetBO7Runtime() { close() }
                    }
                    .disabled(state.running != nil || state.progress != nil)
                }
            } else if target.id == "mw19" {
                Section("Modern Warfare (2019) Runtime") {
                    Text(state.snapshot.iw8CrossArchKit
                         ? "Modern Warfare (2019) uses Wine 12 ARM64 with CrossArch in its own Wine prefix. Your game folder stays untouched."
                         : "Modern Warfare (2019) requires macOS 27 or later and CrossArchitecture. Import the full GPTK 4 disk image above.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Button("Reset MW2019 runtimes…", role: .destructive) { confirmMW19Reset = true }
                        .disabled(state.running != nil || state.progress != nil)
                        .confirmationDialog("Reset Modern Warfare (2019)?", isPresented: $confirmMW19Reset) {
                            Button("Reset runtimes and settings", role: .destructive) {
                                state.resetMW19Runtime()
                                close()
                            }
                        } message: {
                            Text("This resets per-game settings and moves the MW2019 Wine prefixes, their profiles, engines, logs and caches to the Trash. Siliconium keeps your game files, Steam installation and GPTK 4 import.")
                        }
                }
            } else if isIWDX12 {
                Section("\(target.title) Runtime") {
                    if target.id == "mwiii" {
                        Picker("Frame generation (DLSS)", selection: $mwiiiDlssFg) {
                            Text("Automatic").tag("auto")
                            Text("On").tag("1")
                            Text("Off").tag("0")
                        }
                        Text("Automatic uses your Mac’s GPU and memory to decide when to enable native Metal 4 frame generation. Choose Off for lower input latency or on 16 GB Macs if VRAM is tight.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Text(state.snapshot.coldWarCrossArchKit
                         ? "\(target.title) uses Wine 12 ARM64 with CrossArch in its own Wine prefix. Your game folder stays untouched."
                         : "\(target.title) requires macOS 27 or later and CrossArchitecture. Import the full GPTK 4 disk image above.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Button("Reset \(target.title) runtime…", role: .destructive) {
                        if state.resetIWDX12Runtime(id: target.id, title: target.title) { close() }
                    }
                    .disabled(state.running != nil || state.progress != nil)
                }
            } else if target.id == "coldwar" {
                Section("Black Ops: Cold War Runtime") {
                    Text(state.snapshot.coldWarCrossArchKit
                         ? "Cold War uses Wine 12 ARM64 with CrossArch in its own Wine prefix. Your game folder stays untouched."
                         : "Cold War requires macOS 27 or later and CrossArchitecture. Import the full GPTK 4 disk image above.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Button("Reset Cold War runtime…", role: .destructive) {
                        if state.resetColdWarRuntime() { close() }
                    }
                    .disabled(state.running != nil || state.progress != nil)
                }
            } else if target.id == "bo6" {
                Section("Black Ops 6 Runtime") {
                    Text(state.snapshot.coldWarCrossArchKit
                         ? "Black Ops 6 uses Wine 12 ARM64 with CrossArch in its own Wine prefix. Your game folder stays untouched."
                         : "Black Ops 6 requires macOS 27 or later and CrossArchitecture. Import the full GPTK 4 disk image above.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Button("Reset Black Ops 6 runtime…", role: .destructive) {
                        if state.resetBO6Runtime() { close() }
                    }
                    .disabled(state.running != nil || state.progress != nil)
                }
            } else if target.id == "mw4" {
                Section("Modern Warfare 4 Runtime") {
                    Text(state.snapshot.coldWarCrossArchKit
                         ? "MW4 uses Wine 12 ARM64 with CrossArch. Its Wine prefix is separate from your other games."
                         : "MW4 requires macOS 27 or later and CrossArchitecture. Import the full GPTK 4 disk image above.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Clear MW4 shader cache") {
                        _ = state.clearMW4ShaderCache()
                    }
                    .disabled(state.running != nil || state.progress != nil)
                    Text("Removes only MW4’s compiled D3DMetal shader cache so it rebuilds cleanly on the next launch. Your saves and game files stay untouched.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Reset MW4 runtime…", role: .destructive) {
                        if state.resetMW4Runtime() { close() }
                    }
                    .disabled(state.running != nil || state.progress != nil)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private var mw2EnhancedDX12Section: some View {
        Section("MW2 Enhanced (DirectX 12 & Upscaling)") {
            Toggle("DirectX 12 & MetalFX upscaling", isOn: $mw2EnhancedDX12)
            Text("Runs MW2 Enhanced's native DirectX 12 renderer with Apple MetalFX Temporal upscaling (via DLSS or FSR 3 in Settings > Enhanced), Direct Scanout, persistent shader caching, and automatic Apple Silicon GPU tuning using Apple GPTK 4. Off by default; while off, Siliconium safely resets in-game DirectX 12 and upscaling options to prevent startup crashes.")
                .font(.caption).foregroundStyle(.secondary)
            if mw2EnhancedDX12 {
                if !state.snapshot.mw2EnhancedDX12Kit {
                    Label("Import Apple GPTK 4 below before playing. Without GPTK 4, Siliconium safely falls back to Direct3D 9 (mtld3d).", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                let supportsMetal4 = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
                Picker("GPTK 4 renderer", selection: $mw2EnhancedMetal) {
                    Text("Automatic (Recommended)").tag("auto")
                    Text("Metal 3").tag("0")
                    Text("Metal 4 · macOS 27+").tag("1").disabled(!supportsMetal4)
                }
                Text("Automatic uses Metal 3 on M1/M2 and 16 GB Macs for optimal frame pacing, and Metal 4 on M3 (24 GB+) and M4+ Macs on macOS 27+.")
                    .font(.caption).foregroundStyle(.secondary)
                BO7GPTK4Card(compact: true, gameLabel: "MW2 Enhanced", requiresCrossArch: false)
            } else {
                HStack(spacing: 8) {
                    if state.snapshot.mw2EnhancedDX12Kit {
                        Label(state.snapshot.mw2EnhancedMetalFXKit
                              ? "Apple GPTK 4 imported (D3DMetal 4 + MetalFX ready)"
                              : "Apple GPTK 4 imported (D3DMetal 4 ready)",
                              systemImage: "checkmark.seal.fill")
                            .font(.callout)
                            .foregroundStyle(.green)
                    } else {
                        Label("Requires Apple GPTK 4 (macOS 15 or later)", systemImage: "shippingbox")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button("Import GPTK 4…") {
                            state.refreshBO7Status()
                            showMW2GPTK4Sheet = true
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private var bo6PlaySettings: some View {
        Section("Display") {
            Picker("Fullscreen resolution", selection: $bo6Graphics.resolution) {
                Text("Automatic").tag("")
                Text("1920 × 1080").tag("1920 1080")
                Text("2560 × 1440").tag("2560 1440")
                Text("Keep desktop resolution").tag("none")
                if let saved = state.settings["BO6_RES"], !["", "none", "1920 1080", "2560 1440"].contains(saved) {
                    Text("Custom (\(saved))").tag(saved)
                }
            }
            Text("Automatic follows Smart display mode. Choose 1080p for smoother play or 1440p for more detail. Your desktop resolution returns when you quit.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var mw4HDTexturesSummary: String {
        switch mw4Graphics.hdTexturesMode {
        case .off:
            return "Off: base game textures only. Open to enable on-demand high-res streaming, local caching, or an existing local pack."
        case .cache:
            return "Stream + Local Cache (up to \(mw4Graphics.hdCacheLimitGB) GB): downloads textures once as you play and keeps cached areas playable offline."
        case .live:
            return "Stream On-Demand Only: streams textures live into MW4 without Siliconium's extra cache."
        case .mirror:
            let folderLabel = mw4Graphics.hdMirrorDir.isEmpty
                ? "selected local folder"
                : URL(fileURLWithPath: mw4Graphics.hdMirrorDir).lastPathComponent
            return "Existing Local Pack / Cache: serves read-only from \(folderLabel)."
        }
    }

    private var mw4PlaySettings: some View {
        Group {
            Section("Display & Upscaling") {
                Picker("Display resolution", selection: $mw4Graphics.resolution) {
                    Text("Automatic (Smart)").tag("")
                    Text("1920 x 1080").tag("1920 1080")
                    Text("2560 x 1440").tag("2560 1440")
                    Text("3840 x 2160 (4K)").tag("3840 2160")
                    Text("Native Retina / HiDPI").tag("native")
                    Text("Keep desktop resolution").tag("none")
                    if let saved = state.settings["MW4_RES"], !MW4Graphics.presetResolutionValues.contains(saved) {
                        Text("Custom (\(saved))").tag(saved)
                    }
                }
                Picker("MetalFX / Upscaling", selection: mw4UpscalingSelection) {
                    Text("Automatic (Hardware preset)").tag("auto")
                    Text("Native Resolution (100% MetalFX AA)").tag(MW4UpscalingQuality.nativeResolution.rawValue)
                    Text("Maximum Quality (67%)").tag(MW4UpscalingQuality.maximumQuality.rawValue)
                    Text("Balanced (58%)").tag(MW4UpscalingQuality.balanced.rawValue)
                    Text("Maximum Performance (50%)").tag(MW4UpscalingQuality.maximumPerformance.rawValue)
                    Text("Ultra Performance (33%)").tag(MW4UpscalingQuality.ultraPerformance.rawValue)
                    Text("Off (Native Filmic SMAA)").tag("off")
                }
                Text(mw4EffectiveResolution.summaryLine)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Automatic uses your display's physical pixel resolution matched to your Mac's GPU tier. Choose Native Retina / HiDPI or 3840 x 2160 (4K) for full-pixel sharpness. Your desktop resolution returns when you quit.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Campaign") {
                LabeledContent("High-Res Textures") {
                    HStack(spacing: 8) {
                        Text(mw4Graphics.hdTexturesMode.shortTitle)
                            .font(.callout)
                            .foregroundStyle(mw4Graphics.hdTexturesMode.isEnabled ? Color.accentColor : .secondary)
                        Button("High-Res Textures…") {
                            showMW4TexturesSheet = true
                        }
                        .disabled(state.running != nil || state.progress != nil)
                    }
                }
                Text(mw4HDTexturesSummary)
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Show MAYHEM dialogue keys in game", isOn: $mw4DialogueKeys)
                    .onChange(of: mw4DialogueKeys, initial: true) { _, enabled in
                        mw4ScreenAccess = enabled && CGPreflightScreenCaptureAccess()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        if mw4DialogueKeys { mw4ScreenAccess = CGPreflightScreenCaptureAccess() }
                    }
                Text("Native key icons are enabled by default. Turn this on only if you still want extra 3, 4 and 5 labels in 16:9 fullscreen on your main display.")
                    .font(.caption).foregroundStyle(.secondary)
                if mw4DialogueKeys {
                    Text("Screen Recording access lets Siliconium check a narrow strip of MW4 for these icons. No images or audio are saved.")
                        .font(.caption).foregroundStyle(.secondary)
                    if !mw4ScreenAccess {
                        Button("Allow screen access for dialogue labels…") {
                            mw4ScreenAccess = CGRequestScreenCaptureAccess()
                        }
                        Button("Open Screen Recording in Privacy & Security…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            }
        }
    }

    private var controllerNote: String {
        switch target.id {
        case "cod1", "uo", "cod2":
            "Uses Siliconium's controller mapping by default, or native gamepad support with console aim assist, button prompts, and controller settings (Options > Controls > Look) when IW-Pad is selected for Campaign."
        case "cod4":
            "Call of Duty 4 uses Siliconium's controller mapping by default, or native gamepad support with aim assist when IW3SP-MOD is selected for Campaign."
        case "waw":
            "IW-Pad supports all 32-bit World at War Campaign and Zombies builds (1.0–1.7, Steam & Offline) across Xbox, PlayStation, Switch, 8BitDo, Logitech and generic wired/Bluetooth controllers, with console aim assist, menu navigation, and Xbox/PlayStation button icons. Connect your controller before launch for automatic icon detection."
        case "bo3":
            "Connect your controller before opening Steam. For a Bluetooth Switch Pro, Xbox or PlayStation controller, check Input Monitoring using the link below. If input doubles, check whether Steam Input is also mapping the controller."
        case "mw19": IW8Preferences.controllers
        case "coldwar", "bo6", "mw4", "bo7", "mwii", "mwiii", "vanguard":
            "Connect your controller before launch, then set Settings → Controller → Aiming Input Device to Controller in the game. Supports Xbox, DualShock 4, DualSense, Switch Pro and 8BitDo controllers over USB or Bluetooth. For Bluetooth controllers, allow Input Monitoring using the link below (re-add Siliconium there after an app update if it stops responding)."
        case "mw2", "mw3":
            "Uses Siliconium's controller mapping by default, or native gamepad support with aim assist when IW-Pad is selected for Campaign."
        default:
            "\(target.title) has native controller support: connect an Xbox or PlayStation controller and configure gamepad options inside the game."
        }
    }

    private func isOn(_ value: String?, for patch: SteamTitlePatch) -> Bool {
        guard let value else { return patch.defaultOn }
        return value != patch.offValue
    }

    private func fallbackState(for patch: SteamTitlePatch, in s: Settings) -> Bool {
        guard let fb = patch.fallbackKey else { return patch.defaultOn }
        return isOn(s[fb], for: patch)
    }

    private func load() {
        let s = state.settings
        if target.id == "waw" {
            wawIcons = s["WAW_IWPAD_ICONS"] ?? "auto"
        }
        if isIWPadTitle {
            iwpad = IWPadPreferences(s.values)
        }
        if target.id == "mw19" { iw8 = IW8Preferences(s.values, warzone: false) }
        if isIWDX12 {
            iwDX12 = IWDX12Preferences(s.values, prefix: target.id)
            if target.id == "mwiii" {
                let fg = s["MWIII_DLSS_FG"] ?? "auto"
                mwiiiDlssFg = (fg == "1" || fg == "0") ? fg : "auto"
            }
        }
        if target.id == "coldwar" { coldWarGraphics = ColdWarGraphics(s.values) }
        if target.id == "bo6" { bo6Graphics = BO6Graphics(s.values) }
        if target.id == "bo7" {
            let mtl = s["BO7_D3DM_MTL4"] ?? "auto"
            bo7Metal = (mtl == "1" || mtl == "0") ? mtl : "auto"
            let fg = s["BO7_DLSS_FG"] ?? "auto"
            bo7DlssFg = (fg == "1" || fg == "0") ? fg : "auto"
        }
        if target.id == "mw4" {
            mw4Graphics = MW4Graphics(s.values)
            mw4DialogueKeys = s["MW4_DIALOGUE_KEYS"] == "1"
        }
        if target.id == "mw2" && !target.isOffline {
            mw2EnhancedDX12 = s["STEAM_MW2_DX12"] == "1"
            let mtl = s["MW2E_D3DM_MTL4"] ?? "auto"
            mw2EnhancedMetal = (mtl == "1" || mtl == "0") ? mtl : "auto"
        }
        if let v = s[maxFpsKey] ?? legacyMaxFpsKey.flatMap({ s[$0] }) {
            fps = (v == "auto" && globalMaxFps == nil) ? "global" : v
        } else {
            fps = "global"
        }
        if isCoD1GLTitle {
            let savedRes = s[q3ResKey] ?? ""
            switch savedRes {
            case "", "native":
                q3Res = "native"; customWidth = ""; customHeight = ""
            case "1440x1080", "1280x960", "1024x768":
                q3Res = savedRes; customWidth = ""; customHeight = ""
            case "custom":
                q3Res = "custom"; customWidth = ""; customHeight = ""
            default:
                let parts = savedRes.split(separator: "x", maxSplits: 1)
                if parts.count == 2, Int(parts[0]) != nil, Int(parts[1]) != nil {
                    q3Res = "custom"
                    customWidth = String(parts[0])
                    customHeight = String(parts[1])
                } else {
                    q3Res = "native"; customWidth = ""; customHeight = ""
                }
            }
            wmglStretch = s[wmglStretchKey] == "0" ? "0" : "1"
        }
        for p in titlePatches {
            if let explicit = s[p.key] {
                patches[p.key] = isOn(explicit, for: p)
            } else {
                patches[p.key] = fallbackState(for: p, in: s)
            }
        }
        if target.id == "bo3" {
            bo3AudioUID = state.bo3AudioDeviceUID ?? ""
            bo3AudioName = state.bo3AudioDeviceName ?? ""
        }
        discordPresence = state.discordPresenceEnabled
        psBluetoothRumble = s["SIL_PS_BT_RUMBLE"] != "0"
    }

    private func save() {
        let s = state.settings
        if target.id == "waw" {
            state.settings["WAW_IWPAD_ICONS"] = wawIcons == "auto" ? nil : wawIcons
        }
        if isIWPadTitle {
            iwpad.save(to: &state.settings.values)
        }
        if target.id == "mw19" { iw8.save(to: &state.settings.values, warzone: false) }
        if isIWDX12 {
            iwDX12.save(to: &state.settings.values, prefix: target.id)
            if target.id == "mwiii" {
                state.settings["MWIII_DLSS_FG"] = mwiiiDlssFg == "auto" ? nil : mwiiiDlssFg
            }
        }
        if target.id == "coldwar" { coldWarGraphics.save(to: &state.settings.values) }
        if target.id == "bo6" { bo6Graphics.save(to: &state.settings.values) }
        if target.id == "bo7" {
            state.settings["BO7_ENGINE"] = nil
            state.settings["BO7_D3DM_MTL4"] = bo7Metal == "auto" ? nil : bo7Metal
            state.settings["BO7_DLSS_FG"] = bo7DlssFg == "auto" ? nil : bo7DlssFg
            state.settings["BO7_FRAMEGEN"] = nil
        }
        if target.id == "mw4" {
            mw4Graphics.save(to: &state.settings.values)
            if mw4DialogueKeys != (s["MW4_DIALOGUE_KEYS"] == "1") {
                state.settings["MW4_DIALOGUE_KEYS"] = mw4DialogueKeys ? "1" : "0"
            }
        }
        if target.id == "mw2" && !target.isOffline {
            state.settings["STEAM_MW2_DX12"] = mw2EnhancedDX12 ? "1" : nil
            state.settings["MW2E_D3DM_MTL4"] = mw2EnhancedMetal == "auto" ? nil : mw2EnhancedMetal
        }
        if fps == "global" {
            state.settings[maxFpsKey] = nil
        } else if fps == "auto" {
            state.settings[maxFpsKey] = globalMaxFps != nil ? "auto" : nil
        } else {
            state.settings[maxFpsKey] = fps
        }
        if let legacy = legacyMaxFpsKey { state.settings[legacy] = nil }
        if isCoD1GLTitle {
            switch q3Res {
            case "native":
                state.settings[q3ResKey] = nil
                state.settings[wmglStretchKey] = nil
            case "custom":
                state.settings[q3ResKey] = customResolution
                state.settings[wmglStretchKey] = wmglStretch == "0" ? "0" : nil
            default:
                state.settings[q3ResKey] = q3Res
                state.settings[wmglStretchKey] = wmglStretch == "0" ? "0" : nil
            }
        }
        for p in titlePatches {
            let desired = patches[p.key] ?? p.defaultOn
            let inherited = fallbackState(for: p, in: s)
            if p.key.hasSuffix("_MIC_CAPTURE"), desired, s[p.key] != p.onValue, state.micPermissionPolicy == .skip {
                state.settings["MIC_PERMISSION_POLICY"] = nil
            }
            if p.key == "MWR_PRELOAD" || p.key == "MW2R_PRELOAD" {
                if desired {
                    state.settings[p.key] = p.onValue
                } else if s[p.key] != nil {
                    state.settings[p.key] = p.offValue
                }
            } else if desired == inherited {
                state.settings[p.key] = nil
            } else {
                state.settings[p.key] = desired ? p.onValue : p.offValue
            }
        }
        if target.id == "bo3" {
            state.setBO3AudioDevice(uid: bo3AudioUID, name: bo3AudioName, save: false)
        }
        if isCrossArchControllerTitle {
            state.settings["SIL_PS_BT_RUMBLE"] = psBluetoothRumble ? nil : "0"
        }
        state.setDiscordPresenceEnabled(discordPresence)
        state.refreshStatusSnapshot()
    }
}

struct InfoButton: View {
    let text: String
    var label = "More information"
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
                .frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .help(text)
        .popover(isPresented: $shown, arrowEdge: .trailing) {
            Text(text)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 280, alignment: .leading)
                .padding(12)
        }
    }
}

struct LogView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var logStore: LogStore
    @ObservedObject var audioOutputs: AudioOutputMonitor
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var renderedText = ""
    @State private var didInitialScroll = false

    /// Read-only summary of imported Apple GPTK 4 (D3DMetal + CrossArchitecture)
    /// from `cache/gptk4` for bug report headers.
    static func gptk4Summary(in home: URL, fallbackVersion: String = "") -> String {
        let fm = FileManager.default
        let dir = home.appendingPathComponent("cache/gptk4")
        func hasFile(_ rel: String) -> Bool {
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: dir.appendingPathComponent(rel).path, isDirectory: &isDir) && !isDir.boolValue
        }
        let hasD3DMetal = hasFile("D3DMetal.framework/Versions/A/D3DMetal") || hasFile("D3DMetal.framework/D3DMetal")
        guard hasD3DMetal else { return "none" }
        let hasCrossArch = hasFile("CrossArchitecture.framework/Versions/A/CrossArchitecture")
            || hasFile("CrossArchitecture.framework/CrossArchitecture")
        let versionFile = (try? String(contentsOf: dir.appendingPathComponent("VERSION"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawVersion = !versionFile.isEmpty ? versionFile : fallbackVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeVersion: String = {
            let line = rawVersion.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            guard !line.isEmpty, line.count <= 48,
                  line.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil else {
                return "installed"
            }
            return line
        }()
        return hasCrossArch ? "\(safeVersion) (CrossArch)" : safeVersion
    }

    /// Compact summary of initialized modern per-game prefixes (omits absent ones).
    static func modernPrefixSummary(in home: URL) -> [String] {
        let fm = FileManager.default
        func hasPrefix(_ name: String) -> Bool {
            fm.fileExists(atPath: home.appendingPathComponent("\(name)/system.reg").path)
        }
        let specs: [(String, [(String, String)])] = [
            ("mw4", [("crossarch", "prefix-mw4-crossarch")]),
            ("bo7", [("rosetta", "prefix-bo7-native"), ("crossarch", "prefix-bo7-crossarch"), ("fex", "prefix-bo7-fex")]),
            ("bo6", [("crossarch", "prefix-bo6-crossarch"), ("steam-crossarch", "prefix-bo6-steam-crossarch")]),
            ("mwiii", [("crossarch", "prefix-mwiii-crossarch"), ("rosetta", "prefix-mwiii-native")]),
            ("mwii", [("crossarch", "prefix-mwii-crossarch"), ("rosetta", "prefix-mwii-native")]),
            ("vanguard", [("crossarch", "prefix-vanguard-crossarch"), ("rosetta", "prefix-vanguard-native")]),
            ("mw19", [("rosetta", "prefix-mw19-native"), ("crossarch", "prefix-mw19-crossarch"),
                      ("steam-rosetta", "prefix-mw19-steam-native"), ("steam-crossarch", "prefix-mw19-steam-crossarch")]),
            ("iw8", [("crossarch", "prefix-iw8-crossarch"),
                     ("144-ca", "prefix-iw8-crossarch-144"),
                     ("138-ca", "prefix-iw8-crossarch-138")]),
            ("coldwar", [("crossarch", "prefix-coldwar-crossarch"), ("steam-crossarch", "prefix-coldwar-steam-crossarch"), ("rosetta", "prefix-coldwar-native")])
        ]
        return specs.compactMap { game, modes in
            let ready = modes.compactMap { label, dir in hasPrefix(dir) ? label : nil }
            return ready.isEmpty ? nil : "\(game)=\(ready.joined(separator: "+"))"
        }
    }

    /// Privacy-safe system summary so bug reports immediately show OS, chip,
    /// RAM, Rosetta, engine/x87/GPTK 4 versions, prefixes, and free disk space.
    private var diagnosticHeader: String {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let chip = Paths.cpuBrand()
        let ramGB = Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0).rounded())
        let rosetta = state.rosettaInstalled ? "yes" : "no"
        let info = state.engineInfo
        let eng = state.engineInstalled ? (info["base"] ?? info["crossover"].map { "CrossOver \($0)" } ?? "installed") : "not installed"
        let kitV = info["kit"] ?? state.kitVersion ?? "?"
        let x87 = info["x87sidecar"] ?? "none"
        let disp: String = {
            guard let d = state.display else { return "unknown" }
            let mode = d.plan == "kept" ? (d.keepMode == "1" ? "Smart HiDPI" : "HiDPI") : d.plan
            return "\(d.gameWidth)x\(d.gameHeight) @ \(d.gameHz) Hz (\(mode))"
        }()
        let fm = FileManager.default
        let gptk4 = Self.gptk4Summary(in: Paths.home, fallbackVersion: state.bo7Status.gptk4Version)
        let pMain = state.prefixReady ? "ready" : "none"
        let pSteam = fm.fileExists(atPath: Paths.steamPrefix.appendingPathComponent("system.reg").path) ? "ready" : "none"
        let pBnet = fm.fileExists(atPath: Paths.home.appendingPathComponent("prefix-battlenet/system.reg").path) ? "ready" : "none"
        let prefixes = (["main=\(pMain)", "steam=\(pSteam)", "battlenet=\(pBnet)"] + Self.modernPrefixSummary(in: Paths.home))
            .joined(separator: ", ")
        let disk = Paths.freeDiskGB().map { "\($0) GB free" } ?? "unknown"
        var line3 = "GPTK 4: \(gptk4) · Disk: \(disk)"
        if Paths.usesIsolatedHome { line3 += " · Storage: isolated (special char in home path)" }
        let ctrlDiag = BluetoothControllerAccess.diagnosticsSummary()
        let imState = BluetoothControllerAccess.isGranted ? "on" : "off"
        let audioDiag = AudioOutputState.diagnosticSummary(
            devices: audioOutputs.devices,
            savedBO3UID: state.bo3AudioDeviceUID,
            savedBO3Name: state.bo3AudioDeviceName
        )
        return """
        Siliconium \(state.appVersion) · macOS \(os) · \(chip) · \(ramGB) GB RAM · Rosetta 2: \(rosetta)
        Engine: \(eng) (kit \(kitV)) · x87sidecar: \(x87) · Display: \(disp)
        \(line3) · Input Monitoring: \(imState) · Controllers: \(ctrlDiag)
        Audio: \(audioDiag)
        Prefixes: \(prefixes)
        """
    }

    /// Most recent setup/error log modified in the last 10 minutes if an error
    /// message did not explicitly name a `logs/*.log` file (e.g. Steam setup).
    private var recentErrorLogName: String? {
        guard state.errorLog == nil, state.error != nil else { return nil }
        return Self.recentErrorLog(in: Paths.home.appendingPathComponent("logs"))
    }

    nonisolated static func recentErrorLog(in logsDir: URL, now: Date = Date()) -> String? {
        ProcessOutput.recentErrorLog(in: logsDir, now: now)
    }

    /// Reads at most the final `maxBytes` (default 256 KiB) of a verified regular
    /// non-symlink log file inside `home`, walking every directory component with
    /// `O_NOFOLLOW` so ancestor or final symlinks can never be traversed.
    nonisolated static func readBoundedLogTail(
        relativePath name: String,
        in home: URL,
        maxBytes: Int = 256 * 1024,
        maxLines: Int = 300
    ) -> String? {
        guard !name.isEmpty, !name.hasPrefix("/"), !name.utf8.contains(0) else { return nil }
        let comps = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !comps.isEmpty,
              comps.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }

        var dirFD = open(home.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard dirFD >= 0 else { return nil }
        for seg in comps.dropLast() {
            let nextFD = openat(dirFD, seg, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(dirFD)
            guard nextFD >= 0 else { return nil }
            dirFD = nextFD
        }
        let fileFD = openat(dirFD, comps.last!, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        close(dirFD)
        guard fileFD >= 0 else { return nil }

        var st = stat()
        guard fstat(fileFD, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            close(fileFD)
            return nil
        }
        if st.st_size == 0 {
            close(fileFD)
            return "(empty)"
        }
        let fh = FileHandle(fileDescriptor: fileFD, closeOnDealloc: true)
        let fileSize = Int64(st.st_size)
        let cap = Int64(max(1024, maxBytes))
        let offset = max(0, fileSize - cap)
        if offset > 0 {
            do {
                try fh.seek(toOffset: UInt64(offset))
            } catch {
                return nil
            }
        }
        guard let data = try? fh.read(upToCount: Int(cap)) else { return nil }
        var text = String(decoding: data, as: UTF8.self)
        if offset > 0, let nl = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: nl)...])
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).suffix(maxLines)
        return lines.isEmpty ? "(empty)" : lines.joined(separator: "\n")
    }

    private var snapshotKey: String {
        let devIDs = audioOutputs.devices.map(\.uid).joined(separator: ",")
        return "\(logStore.lines.count)|\(state.errorLog ?? "")|\(state.error ?? "")|\(devIDs)|\(state.bo3AudioDeviceUID ?? "")|\(state.bo3AudioDeviceName ?? "")"
    }

    var body: some View {
        VStack(alignment: .leading) {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(renderedText)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1).id("end")
                }
                .onChange(of: renderedText) { _, newValue in
                    if !didInitialScroll && !newValue.isEmpty {
                        didInitialScroll = true
                        proxy.scrollTo("end", anchor: .bottom)
                    }
                }
            }
            HStack {
                Button("Copy Log") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(renderedText, forType: .string)
                }
                .disabled(renderedText.isEmpty)
                Button("Open Logs Folder") { Paths.showLogs() }
                if copied {
                    Text("Copied").font(.callout).foregroundStyle(.secondary)
                        .task {
                            try? await Task.sleep(for: .seconds(2))
                            if !Task.isCancelled { copied = false }
                        }
                }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 700, height: 440)
        .onAppear { audioOutputs.refresh() }
        .task(id: snapshotKey) {
            let header = diagnosticHeader
            let appLines = logStore.lines
            let explicitLog = state.errorLog
            let hasError = (state.error != nil)
            let home = Paths.home
            let combined = await Task.detached(priority: .userInitiated) { () -> String in
                var parts: [String] = [header]
                if !appLines.isEmpty {
                    parts.append(appLines.joined(separator: "\n"))
                }
                let logName: String? = explicitLog ?? (hasError ? Self.recentErrorLog(in: home.appendingPathComponent("logs")) : nil)
                if let name = logName {
                    if let tail = Self.readBoundedLogTail(relativePath: name, in: home) {
                        parts.append("— \(name)\n" + tail)
                    } else {
                        parts.append("— \(name)\n(not found)")
                    }
                }
                return parts.joined(separator: "\n\n")
            }.value
            guard !Task.isCancelled else { return }
            renderedText = Paths.redact(combined)
        }
        .onExitCommand { dismiss() }
    }
}

// MARK: - Setup note

struct SetupNoteView: View {
    @ObservedObject var model: SetupNoteModel
    var heightChanged: (CGFloat) -> Void
    var showApp: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ProgressView().controlSize(.small).padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text("Plutonium").font(.system(size: 12.5, weight: .semibold))
                Text(model.step)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                Text(model.hint)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(3)
                Button("Show Siliconium", action: showApp)
                    .buttonStyle(.link)
                    .font(.system(size: 10.5))
            }
        }
        .padding(14)
        .frame(width: 360, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heightChanged($0) }
    }
}

/// Only scan when the BO2 settings are open. The shell launcher uses the
/// same list of fastfiles and Zombies launch parameters.
private struct BO2ShaderMenu: View {
    let folder: URL?
    let prepare: (String) -> Void
    private struct Map: Identifiable, Sendable {
        let id: String
        let title: String
    }
    @State private var maps: [Map] = []

    var body: some View {
        Menu("Prepare a map") {
            ForEach(["mp_", "zm_"], id: \.self) { prefix in
                let choices = maps.filter { $0.id.hasPrefix(prefix) }
                if !choices.isEmpty {
                    Menu(prefix == "mp_" ? "Multiplayer" : "Zombies") {
                        ForEach(choices) { map in
                            Button(map.title) { prepare(map.id) }
                        }
                    }
                }
            }
        }
        .fixedSize()
        .disabled(maps.isEmpty)
        .task(id: folder) {
            guard let folder else { maps = []; return }
            let found = await Task.detached(priority: .utility) {
                Self.installedMaps(in: folder)
            }.value
            if !Task.isCancelled { maps = found }
        }
    }

    nonisolated private static func installedMaps(in folder: URL) -> [Map] {
        let fm = FileManager.default
        let list = Paths.kit.appendingPathComponent("tools/bo2-maps.txt")
        guard let text = try? String(contentsOf: list, encoding: .utf8) else { return [] }
        var files = Set<String>()
        for root in [folder, Paths.plutonium.appendingPathComponent("storage/t6")] {
            let zone = root.appendingPathComponent("zone")
            let entries = (try? fm.contentsOfDirectory(at: zone, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            for entry in entries {
                if entry.pathExtension == "ff" {
                    files.insert(entry.lastPathComponent)
                } else if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    files.formUnion((try? fm.contentsOfDirectory(atPath: entry.path)) ?? [])
                }
            }
        }
        var result: [Map] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let id = parts[0].split(separator: ":").first,
                  files.contains("\(id).ff") else { continue }
            // TranZit and the Survival starts share one fastfile. Keep
            // the location and mode in the selection sent to the launcher.
            result.append(Map(id: String(parts[0]), title: String(parts[1])))
        }
        return result.sorted { $0.title < $1.title }
    }
}
