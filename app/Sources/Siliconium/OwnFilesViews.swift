import AppKit
import SwiftUI

/// Play from Windows game folders or a PS2 disc image without Steam.
struct OwnFilesView: View {
    @EnvironmentObject var state: AppState
    var search = ""
    @State private var bannerDismissed = false
    @State private var connectedBT: [ConnectedController] = []
    @State private var controllerDiagnosis: ControllerAccessDiagnosis = .ready

    private var shouldShowControllerBanner: Bool {
        Self.shouldShowControllerBanner(
            isBusy: state.running != nil || state.progress != nil,
            diagnosis: controllerDiagnosis,
            hasBluetoothController: !connectedBT.isEmpty,
            awaitingRelaunch: state.awaitingInputMonitoringRelaunch,
            dismissed: bannerDismissed
        )
    }

    nonisolated static func shouldShowControllerBanner(
        isBusy: Bool,
        diagnosis: ControllerAccessDiagnosis,
        hasBluetoothController: Bool,
        awaitingRelaunch: Bool,
        dismissed: Bool
    ) -> Bool {
        guard !isBusy, diagnosis != .ready else { return false }
        if dismissed && !hasBluetoothController && !awaitingRelaunch { return false }
        return true
    }

    private func refreshControllerBanner() {
        let bt = BluetoothControllerAccess.connectedRequiringTCC()
        let diag = BluetoothControllerAccess.diagnosis
        if !bt.isEmpty && connectedBT.isEmpty {
            // Re-surface if a Bluetooth controller is connected after dismissing.
            bannerDismissed = false
        }
        connectedBT = bt
        controllerDiagnosis = diag
    }

    var body: some View {
        let results = OwnGameTitle.catalog.filter {
            LibrarySearch.matches(search, title: $0.title, id: $0.id, badge: $0.badge, year: $0.year)
        }
        let ps2Only = results.count == 1 && results.first?.id == "cod3"
        VStack(alignment: .leading, spacing: 18) {
            if !ps2Only && !state.engineInstalled && !state.runningColdWar && !state.runningBO6 && !state.runningMW4
                && state.runningIWDX12 == nil
                && state.running != .ownFiles
                && !(results.count == 1 && ["mw19", "coldwar", "bo6", "mw4", "mwii", "mwiii", "vanguard"].contains(results.first?.id ?? "")) {
                VStack(alignment: .leading, spacing: 14) {
                    Check(done: state.rosettaInstalled, title: "Rosetta 2 for Windows games",
                          detail: "Run in Terminal: softwareupdate --install-rosetta --agree-to-license")
                    Check(done: state.engineInstalled, title: "Siliconium engine for Windows games",
                          detail: "Downloads our engine, built from open source, and adds our patches. About 330 MB.") {
                        Button("Install") { state.installEngine() }.disabled(state.progress != nil)
                    }
                }
                .padding(18)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
            } else {
                HStack(spacing: 12) {
                    if !ps2Only {
                        Button { state.settingsGame = .ownFiles } label: {
                            Label("Settings", systemImage: "slider.horizontal.3")
                        }
                        .help("Frame-rate cap and patches for Windows campaigns")
                    }
                    if state.running == .ownFiles || state.running == .t9mod || state.runningBO6 {
                        Button { state.stop() } label: { Label("Stop the game", systemImage: "stop.fill") }
                            .buttonStyle(.bordered).tint(.white)
                    }
                    Text(ps2Only
                         ? COD3Settings.launchHelp(native: state.cod3Native)
                         : "Choose a Windows game folder or a Call of Duty 3 PS2 disc image.")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if shouldShowControllerBanner {
                BluetoothControllerBanner(
                    diagnosis: controllerDiagnosis,
                    bluetoothControllers: connectedBT,
                    awaitingRelaunch: state.awaitingInputMonitoringRelaunch,
                    onSetup: { state.checkBluetoothController(force: true) },
                    onOpenApplications: { BluetoothControllerAccess.openApplicationsFolder() },
                    onReopen: { state.relaunchForBluetoothController() },
                    onDismiss: { bannerDismissed = true }
                )
            }

            ScrollView {
                VStack(spacing: 8) {
                    if results.isEmpty { LibrarySearch.emptyResults }
                    ForEach(results) { title in
                        OwnGameRow(title: title)
                    }
                }
                .padding(.bottom, 32)   // the last row can scroll clear of the edge
            }
            .id(search)
        }
        .onAppear {
            state.discoverCOD3Disc()
            state.refreshBO7Status()
            state.refreshBO6Status()
            refreshControllerBanner()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshControllerBanner()
        }
        .onReceive(Timer.publish(every: 8, on: .main, in: .common).autoconnect()) { _ in
            refreshControllerBanner()
        }
        .sheet(item: $state.ownGPTK4SheetTitle) { title in
            BO7GPTK4SetupSheet(ownTitle: title).environmentObject(state)
        }
        .sheet(isPresented: $state.showMW4TexturesSheet) {
            MW4TexturesSheet().environmentObject(state)
        }
    }
}

private struct BluetoothControllerBanner: View {
    let diagnosis: ControllerAccessDiagnosis
    let bluetoothControllers: [ConnectedController]
    let awaitingRelaunch: Bool
    let onSetup: () -> Void
    let onOpenApplications: () -> Void
    let onReopen: () -> Void
    let onDismiss: () -> Void

    private var icon: String {
        switch diagnosis {
        case .moveAppToApplications: "folder.badge.questionmark"
        case .accessibilityInsteadOfInputMonitoring, .needsInputMonitoringReadd: "exclamationmark.triangle.fill"
        default: bluetoothControllers.isEmpty ? "gamecontroller.fill" : "exclamationmark.triangle.fill"
        }
    }

    private var accent: Color {
        switch diagnosis {
        case .moveAppToApplications, .accessibilityInsteadOfInputMonitoring, .needsInputMonitoringReadd:
            .orange
        default:
            (!bluetoothControllers.isEmpty || awaitingRelaunch) ? .orange : .white.opacity(0.85)
        }
    }

    private var message: String {
        if case .moveAppToApplications = diagnosis {
            return "Siliconium is running from a disk image or temporary folder. Move Siliconium.app to /Applications before allowing Input Monitoring for Bluetooth controllers."
        }
        if awaitingRelaunch {
            return "Turned on Input Monitoring in System Settings? Reopen Siliconium so all games inherit Bluetooth controller access."
        }
        if case .accessibilityInsteadOfInputMonitoring = diagnosis {
            return "Accessibility is on, but Bluetooth PlayStation, Xbox and Switch controllers require System Settings → Privacy & Security → Input Monitoring (not Accessibility) for all games."
        }
        if let pad = bluetoothControllers.first {
            if diagnosis == .needsInputMonitoringReadd {
                return "\(pad.displayName) over Bluetooth needs refreshed Input Monitoring for all games: in System Settings → Privacy & Security → Input Monitoring, select Siliconium, remove it with “−”, and re-add /Applications/Siliconium.app with “+”. Wired USB works without it."
            }
            return "\(pad.displayName) over Bluetooth needs macOS Input Monitoring to respond in all games (after updating Siliconium, remove it with “−” and re-add /Applications/Siliconium.app with “+” in System Settings → Privacy & Security → Input Monitoring). Wired USB works without it."
        }
        if diagnosis == .needsInputMonitoringReadd {
            return "Using a Bluetooth PlayStation, Xbox or Switch controller? After updating Siliconium, remove Siliconium with “−” and re-add /Applications/Siliconium.app with “+” in System Settings → Privacy & Security → Input Monitoring so all games receive controller input (wired USB works without it)."
        }
        return "Using a Bluetooth PlayStation, Xbox or Switch controller? Enable macOS Input Monitoring in System Settings → Privacy & Security → Input Monitoring so all games receive controller input (after updating Siliconium, remove with “−” and re-add with “+”; wired USB works without it)."
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(accent)
                .accessibilityHidden(true)
            Text(message)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if case .moveAppToApplications = diagnosis {
                Button("Open Applications", action: onOpenApplications)
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
            } else if awaitingRelaunch {
                Button("Quit & Reopen", action: onReopen)
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                Button("Help…", action: onSetup)
                    .controlSize(.small)
                    .buttonStyle(.bordered)
            } else {
                Button(diagnosis == .needsInputMonitoring ? "Set Up…" : "Fix…", action: onSetup)
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .tint(.white)
            }
            if bluetoothControllers.isEmpty && !awaitingRelaunch {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.65))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss controller banner")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(accent.opacity(0.32), lineWidth: 1))
    }
}

/// The two launch modes share the game directory, but each has its own H2-Mod data.
struct MW2ROfflineCheck: View {
    @EnvironmentObject var state: AppState
    let folder: String
    let battleNet: Bool
    @State private var checking = false
    @State private var report = ""
    @State private var showReport = false

    var body: some View {
        Button {
            checking = true
            let arguments = [Paths.kit.appendingPathComponent("tools/h2mod.sh").path,
                             "check", folder, Paths.home.path, battleNet ? "battlenet" : "own"]
            Task {
                let output = await Task.detached(priority: .userInitiated) {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/bin/bash")
                    process.arguments = arguments
                    return ProcessOutput.capture(process).trimmingCharacters(in: .whitespacesAndNewlines)
                }.value
                report = output.isEmpty ? "Could not check the game folder. Check disk access and try again." : output
                checking = false
                showReport = true
            }
        } label: {
            Label(checking ? "Checking files…" : "Check offline files", systemImage: "externaldrive.badge.checkmark")
                .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
        }
        .font(.system(size: 11))
        .buttonStyle(.link)
        .disabled(checking || state.running != nil || state.progress != nil)
        .alert("MW2 Remastered · H2-Mod", isPresented: $showReport) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(report)
        }
    }
}

struct OwnGameRow: View {
    @EnvironmentObject var state: AppState
    let title: OwnGameTitle
    @State private var showModInfo = false
    @State private var showPS2Settings = false

    private var folder: URL? { state.ownFolder(for: title) }
    private var isPS2: Bool { title.id == "cod3" }
    private var isMW19: Bool { title.id == "mw19" }
    private var isIWDX12: Bool { IWDX12Preferences.titleIds.contains(title.id) }
    private var isColdWar: Bool { title.id == "coldwar" }
    private var isBO6: Bool { title.id == "bo6" }
    private var isMW4: Bool { title.id == "mw4" }
    private var isCrossArch: Bool { isColdWar || isBO6 || isMW4 }
    private var bo6AutoFullBuild: Bool { isBO6 && folder != nil && state.bo6OwnIsFullBuild }
    private var bo6T10Active: Bool { isBO6 && folder != nil && (state.bo6OwnIsFullBuild || state.ownMod(title)?.id == "t10mod") }
    private var missingGPTK4: Bool {
        if isCrossArch { return !state.snapshot.coldWarCrossArchKit }
        if isMW19 { return state.iw8Runtime(warzone: false) == .needsGPTK4 }
        if isIWDX12 { return state.iwDX12Runtime(for: title.id) == .needsGPTK4 }
        return false
    }
    private var isReady: Bool {
        if isPS2 { return state.snapshot.cod3Ready }
        return (isCrossArch || isIWDX12 || isMW19 || state.engineInstalled)
            && folder != nil
            && (!isCrossArch || ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27)
            && (isMW19 ? state.iw8RuntimeReady(warzone: false) : (isIWDX12 ? state.iwDX12RuntimeReady(for: title.id) : !missingGPTK4))
    }
    private var applicableMods: [SteamTitle.Mod] { state.ownApplicableMods(title) }
    private var linkedClient: Game? {
        switch title.id {
        case "waw": .waw
        case "mw2": .iw4
        case "cod4": .cod4x
        case "bo2": .bo2
        case "mw3": .iw5
        case "ghosts": .iw6x
        case "aw": .s1x
        case "mwr": .horizonmw
        case "coldwar": .t9mod
        default: nil
        }
    }

    private var steamTileProxy: SteamTitle {
        SteamTitle(id: title.id, title: title.title, year: title.year,
                   badge: title.badge, colors: title.colors, mods: applicableMods)
    }

    var body: some View {
        SteamRowLayout(spacing: 14) {
            SteamTile(title: steamTileProxy, size: 44)
            details
            WrappingRow(spacing: 12) { actions }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
        .sheet(isPresented: $showPS2Settings) { COD3Settings() }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title.title).font(.system(size: 14, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(title.year).font(.system(size: 11).monospacedDigit()).opacity(0.6)
                    .fixedSize()
            }
            HStack(spacing: 5) {
                Circle().fill(dotColor).frame(width: 6, height: 6).accessibilityHidden(true)
                Text(statusText).font(.system(size: 11)).opacity(0.75).fixedSize()
                    .help(isCrossArch || isIWDX12 ? (folder?.path ?? "") : "")
                if isMW4, folder != nil, let hdBadge = state.mw4Graphics.hdTexturesMode.badgeLabel {
                    Text(hdBadge)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(red: 0.45, green: 0.86, blue: 0.62))
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(Color(red: 0.30, green: 0.82, blue: 0.48).opacity(0.16), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color(red: 0.30, green: 0.82, blue: 0.48).opacity(0.35), lineWidth: 0.75))
                        .fixedSize()
                        .help("High-Res Textures: \(state.mw4Graphics.hdTexturesMode.shortTitle)")
                }
                if isMW19, isReady {
                    Text("· " + state.iw8Description(warzone: false))
                        .font(.system(size: 10)).opacity(0.75)
                    Image(systemName: "gamecontroller.fill").font(.system(size: 10)).opacity(0.7)
                        .accessibilityLabel(IW8Preferences.controllers)
                        .help(IW8Preferences.controllers)
                } else if isIWDX12, isReady {
                    Text("· " + state.iwDX12Description(for: title.id))
                        .font(.system(size: 10)).opacity(0.75)
                    Image(systemName: "gamecontroller.fill").font(.system(size: 10)).opacity(0.7)
                        .accessibilityLabel(IW8Preferences.controllers)
                        .help(IW8Preferences.controllers)
                } else if let folder, !isMW19, !isCrossArch, !isIWDX12 {
                    Text("· \(folder.lastPathComponent)")
                        .font(.system(size: 11)).opacity(0.65)
                        .lineLimit(1).truncationMode(.middle)
                        .help(folder.path)
                }
            }
            if isPS2, let prog = state.cod3Progress {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: prog.stage.systemImage)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color(red: 0.35, green: 0.78, blue: 1.0))
                        Text(prog.stage.displayTitle)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                        Text("· Step \(prog.stage.stepIndex)/\(COD3Files.PipelineStage.totalSteps)")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.65))
                        Spacer(minLength: 4)
                        Text("\(prog.overallPercent)%")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Color(red: 0.45, green: 0.84, blue: 1.0))
                    }
                    ProgressView(value: prog.fraction, total: 1.0)
                        .progressViewStyle(.linear)
                        .tint(Color(red: 0.35, green: 0.78, blue: 1.0))
                        .frame(maxWidth: 360)
                    HStack(spacing: 6) {
                        Text(prog.message)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if prog.hasStepCounts {
                            Text("(\(prog.stageCurrent)/\(prog.stageTotal))")
                                .font(.system(size: 10, weight: .medium).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.75))
                                .fixedSize()
                        }
                        if let elapsed = prog.formattedElapsed {
                            Text("· \(elapsed)")
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.62))
                                .fixedSize()
                        }
                        if let eta = prog.formattedETA {
                            Text("· \(eta)")
                                .font(.system(size: 10, weight: .medium).monospacedDigit())
                                .foregroundStyle(Color(red: 0.45, green: 0.84, blue: 1.0))
                                .fixedSize()
                        }
                    }
                }
                .padding(.top, 3)
            } else if isPS2, folder != nil, state.cod3Native, let preflight = state.snapshot.cod3Preflight {
                switch preflight.buildStatus {
                case .bundledReady, .ready:
                    Label(preflight.buildStatus.shortLabel, systemImage: "bolt.fill")
                        .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                        .font(.system(size: 11))
                        .foregroundStyle(Color(red: 0.40, green: 0.86, blue: 0.56))
                        .fixedSize(horizontal: false, vertical: true)
                case .needsUpdate:
                    Label(preflight.buildStatus.shortLabel, systemImage: "arrow.triangle.2.circlepath")
                        .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                        .font(.system(size: 11))
                        .foregroundStyle(Color(red: 0.45, green: 0.82, blue: 1.0))
                        .fixedSize(horizontal: false, vertical: true)
                case .needsFirstBuild:
                    Label("\(preflight.buildStatus.shortLabel) (\(preflight.recommendedJobs) parallel jobs)", systemImage: "hammer")
                        .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.72))
                        .fixedSize(horizontal: false, vertical: true)
                case .missingCommandLineTools, .insufficientDiskSpace:
                    Label(preflight.buildStatus.shortLabel, systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if isPS2, folder != nil, state.cod3Native, state.cod3Progress == nil {
                Label(state.cod3UsesBundledSession
                      ? "Press F1 in-game to open the menu (save states, FOV & controls)."
                      : "Press F1 in-game to open the menu.",
                      systemImage: "keyboard")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 11))
                    .opacity(0.7)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if folder != nil, let avoid = title.avoid {
                Label(avoid, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let folder,
               let modId = state.ownMod(title)?.id,
               (modId == "iwpad" || modId == "mw2enhanced_iwpad" || modId == "cod1plus_iwpad"),
               let iwPadWarn = AppState.iwPadIncompatibilityMessage(for: title.id, in: folder) {
                Label(iwPadWarn, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if bo6T10Active && state.t10ModPath(for: folder) == nil {
                Label("T10-Mod (Multiplayer) requires the Nebula Black Ops 6 build — download t10-mod.exe from the Nebula Discord server and place it in your Black Ops 6 folder (or ~/Library/Application Support/Siliconium/t10mod/t10-mod.exe). More information is available in the Siliconium Discord.", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if folder != nil, !isColdWar, !isBO6, let known = title.known {
                Label(known, systemImage: "info.circle")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 11))
                    .opacity(0.7)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if title.id == "mw2r", let folder {
                MW2ROfflineCheck(folder: folder.path, battleNet: false)
            }
        }
        .foregroundStyle(.white)
    }

    private func shortcut(_ part: SteamTitle.Mode, mod: SteamTitle.Mod?, create: Bool) -> some View {
        let fix = mod.flatMap { LaunchTarget.fixApplies($0, toMode: part.id, titleId: title.id) ? $0 : nil }
        let target = LaunchTarget(source: .own, gameId: title.id, modeId: part.id, fixOverride: fix?.id)
        return Button(fix.map { "\(part.title) (\($0.title))" } ?? part.title) {
            if create { ShortcutCreator.promptCreateApp(for: target, state: state) }
            else { ShortcutCreator.copyLink(for: target, state: state) }
        }
    }

    private func openSettings() {
        if isPS2 {
            showPS2Settings = true
        } else if let folder {
            state.steamSettingsTarget = SteamSettingsTarget(id: title.id, title: title.title, isOffline: true, folderPath: folder.path)
        }
    }

    private var settingsButton: some View {
        Button(action: openSettings) {
            Image(systemName: "slider.horizontal.3")
        }
        .buttonStyle(.bordered)
        .accessibilityLabel("Settings for \(title.title)")
        .help(isPS2 ? "Choose a runtime, adjust graphics and view controls" : "Settings for \(title.title)")
    }

    @ViewBuilder private var actions: some View {
        if let folder {
            if bo6AutoFullBuild {
                HStack(spacing: 4) {
                    Label("T10-Mod (Auto)", systemImage: "bolt.shield.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.96, green: 0.65, blue: 0.28))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))
                        .fixedSize()
                        .help("Full Black Ops 6 build (>120 GB) automatically launches exclusively via t10-mod.exe.")
                    Button { showModInfo.toggle() } label: { Image(systemName: "info.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("About automatic T10-Mod for Black Ops 6")
                        .help("Why T10-Mod is active automatically")
                        .popover(isPresented: $showModInfo, arrowEdge: .bottom) { SteamModInfo(title: steamTileProxy) }
                }
            } else if !applicableMods.isEmpty {
                modPicker
            }
            let availableModes = state.ownAvailableModes(for: title, in: folder)
            let primaryMode = availableModes.first ?? title.mode
            let otherModes = Array(availableModes.dropFirst())
            let chosenFix = state.ownMod(title)?.id
            let restriction = SteamTitle.modeRestriction(title.id, primaryMode.id, fix: chosenFix)
            if (title.id == "coldwar" || isBO6 || isMW4 || isIWDX12 || isMW19) && ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 {
                Label("macOS 27 required", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            } else if missingGPTK4 {
                Button {
                    if isMW19 || isIWDX12 || title.id == "coldwar" {
                        state.steamSettingsTarget = SteamSettingsTarget(id: title.id, title: title.title, isOffline: true, folderPath: folder.path)
                    } else {
                        state.ownGPTK4SheetTitle = title
                    }
                } label: {
                    Label("Import GPTK 4…", systemImage: "shippingbox.and.arrow.backward.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(state.running != nil || state.progress != nil)
                .accessibilityLabel("Import GPTK 4 for \(title.title)")
                .help("Import Apple Game Porting Toolkit 4 (D3DMetal 4\(isMW4 || isBO6 || title.id == "coldwar" || isIWDX12 || isMW19 ? " + CrossArchitecture" : "")) from your Apple Developer .dmg to run \(title.title)")
            } else if let restriction {
                Button { state.playOwn(title, mode: primaryMode) } label: { Label(primaryMode.title, systemImage: primaryMode.symbol) }
                    .buttonStyle(.bordered)
                    .disabled(true)
                    .accessibilityLabel("\(primaryMode.title), \(title.title)")
                    .accessibilityHint(restriction)
                    .help(restriction)
            } else {
                Button { state.playOwn(title, mode: primaryMode) } label: { Label(primaryMode.title, systemImage: primaryMode.symbol) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!isReady || state.running != nil || state.progress != nil)
                    .accessibilityLabel("\(primaryMode.title), \(title.title)")
                    .help(isPS2 ? COD3Settings.launchHelp(native: state.cod3Native) : "")
            }
            ForEach(otherModes) { part in
                let reason = SteamTitle.modeRestriction(title.id, part.id, fix: chosenFix)
                let play = Button { state.playOwn(title, mode: part) } label: {
                    Label(part.title, systemImage: part.symbol)
                }
                .disabled(reason != nil || !isReady || state.running != nil || state.progress != nil)
                .accessibilityLabel("\(part.title), \(title.title)")
                .accessibilityHint(reason ?? "")
                .help(reason ?? "")
                if restriction != nil {
                    play.buttonStyle(.borderedProminent)
                } else {
                    play.buttonStyle(.bordered).tint(.white)
                }
            }
            if title.id == "mwr" {
                Button { state.openHorizonMW(fromOwnFolder: folder.path) } label: {
                    Label("Multiplayer (HMW)", systemImage: "person.3.fill")
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .help("Open Horizon MW for Modern Warfare Remastered Multiplayer")
            }
            if isMW4 {
                Button { state.showMW4TexturesSheet = true } label: {
                    Label("High-Res Textures…", systemImage: "photo.stack")
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .disabled(state.running != nil || state.progress != nil)
                .accessibilityLabel("High-Res Textures for \(title.title)")
                .help("Configure Modern Warfare 4 on-demand high-res texture streaming and local cache.")
            }
            settingsButton
            Menu {
                Button("Settings…", action: openSettings)
                if isMW4 {
                    Button("High-Res Textures…") { state.showMW4TexturesSheet = true }
                        .disabled(state.running != nil || state.progress != nil)
                }
                if isReady {
                    let activeMod = state.ownMod(title)
                    Divider()
                    if availableModes.count > 1 {
                        let parts = availableModes.filter {
                            SteamTitle.modeRestriction(title.id, $0.id, fix: chosenFix) == nil
                        }
                        Menu("Create App Shortcut…") {
                            ForEach(parts) { part in
                                shortcut(part, mod: activeMod, create: true)
                            }
                        }
                        Menu("Copy Launch Link") {
                            ForEach(parts) { part in
                                shortcut(part, mod: activeMod, create: false)
                            }
                        }
                    } else {
                        let spFix = activeMod.flatMap { LaunchTarget.fixApplies($0, toMode: primaryMode.id, titleId: title.id) ? $0.id : nil }
                        let target = LaunchTarget(source: .own, gameId: title.id, modeId: primaryMode.id, fixOverride: spFix)
                        Button("Create App Shortcut…") { ShortcutCreator.promptCreateApp(for: target, state: state) }
                        Button("Copy Launch Link") { ShortcutCreator.copyLink(for: target, state: state) }
                    }
                    Divider()
                }
                Button(isPS2 ? "Change ISO…" : "Change folder…") { state.chooseOwnFolder(for: title) }
                    .disabled(state.running != nil || state.progress != nil)
                if isPS2 {
                    Button("Show ISO in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                } else {
                    Button("Show the game's folder") { NSWorkspace.shared.open(folder) }
                }
                if let linked = linkedClient, state.gameFolderProblem(linked, folder) == nil {
                    Button("Use this folder in \(linked.client)") { state.useSteamFolder(linked, folder.path) }
                }
                if title.id == "mw19" {
                    Button("Open MW2019 Warzone (IW8-Mod)") { state.goTo = .iw8mod }
                }
                if title.id == "bo6" {
                    Button("Open Black Ops 6 (T10-Mod)") { state.goTo = .t10mod }
                }
                Divider()
                Button(isPS2 ? "Forget ISO" : "Forget folder", role: .destructive) { state.forgetOwnFolder(for: title) }
                    .disabled(state.running != nil || state.progress != nil)
                    .help("Remove this selection from Siliconium and keep the game files on disk.")
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More actions for \(title.title)")
            .help("More actions for \(title.title)")
        } else if isPS2 {
            Button { state.chooseOwnFolder(for: title) } label: {
                Label("Choose ISO…", systemImage: "opticaldisc")
            }
            .buttonStyle(.borderedProminent)
            .disabled(state.running != nil || state.progress != nil)
            .accessibilityLabel("Choose ISO for \(title.title)")
            .help("Choose your Call of Duty 3 PS2 disc image (.iso, USA or Europe)")
            settingsButton
        } else {
            Button { state.chooseOwnFolder(for: title) } label: {
                Label("Choose Folder…", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.borderedProminent)
            .disabled(state.running != nil || state.progress != nil)
            .accessibilityLabel("Choose folder for \(title.title)")
            .help("Choose your \(title.title) Windows game folder")
            if title.id == "mwr" {
                Button { state.openHorizonMW(fromOwnFolder: nil) } label: {
                    Label("Multiplayer (HMW)", systemImage: "person.3.fill")
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .help("Open Horizon MW for Modern Warfare Remastered Multiplayer")
            }
            if title.id == "mw19" {
                Button { state.goTo = .iw8mod } label: {
                    Label("Warzone (IW8-Mod)", systemImage: "scope")
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .help("Open MW2019 Warzone (IW8-Mod) under Game Clients (macOS 27+ CrossArch)")
            }
        }
    }

    @ViewBuilder private var modPicker: some View {
        let chosen = state.ownMod(title)
        let selectable = applicableMods.filter { !$0.opensLinked }
        let linked = applicableMods.filter(\.opensLinked)
        HStack(spacing: 4) {
            Menu {
                Button { state.setOwnMod(title, nil) } label: {
                    if chosen == nil { Label("None", systemImage: "checkmark") } else { Text("None") }
                }
                ForEach(selectable) { mod in
                    Button { state.setOwnMod(title, mod) } label: {
                        if chosen?.id == mod.id { Label("\(mod.title) (\(mod.parts))", systemImage: "checkmark") }
                        else { Text("\(mod.title) (\(mod.parts))") }
                    }
                }
                if !linked.isEmpty, let game = linkedClient, let folder {
                    Divider()
                    ForEach(linked) { mod in
                        Button { state.openInLinkedGame(game, folder.path) } label: { Label(mod.title, systemImage: game.symbol) }
                    }
                }
            } label: {
                Label(chosen?.title ?? "No fix", systemImage: "wrench.and.screwdriver")
            }
            .fixedSize()
            .disabled(state.running != nil || state.progress != nil)
            .accessibilityLabel("Community fix for \(title.title)")
            .accessibilityValue(chosen?.title ?? "None")
            .help("Choose a community fix or select None to play without one.")
            Button { showModInfo.toggle() } label: { Image(systemName: "info.circle") }
                .buttonStyle(.borderless)
                .accessibilityLabel("About community fixes for \(title.title)")
                .help("What each fix does")
                .popover(isPresented: $showModInfo, arrowEdge: .bottom) { SteamModInfo(title: steamTileProxy) }
        }
    }

    private var statusText: String {
        if isPS2 {
            if state.snapshot.cod3Ambiguous { return "Multiple discs found. Choose an ISO." }
            let runtime = state.cod3Native ? "Native ARM64" : "PCSX2"
            if folder == nil { return "\(runtime) · USA or Europe ISO required" }
            let backend = switch state.cod3Renderer {
            case .tiled: "MetalGS"
            case .compute: "MetalGS Compute"
            case .classic: state.cod3Native ? "Classic" : "Metal"
            }
            let renderer = "\(runtime) · \(backend) \(state.cod3Scale)×"
            if state.cod3StartAtSaintLo { return renderer + " · Saint-Lô training" }
            if state.cod3Native && state.cod3UnlockFPS {
                let target = state.cod3FrameRateTarget == "0" ? "Uncapped"
                    : state.cod3FrameRateTarget == "adaptive" ? "Adaptive"
                    : "\(state.cod3FrameRateTarget) FPS"
                return renderer + " · Unlocked (\(target))"
            }
            if let fps = state.snapshot.cod3Disc?.patchFPS, state.cod3PatchFPS {
                return renderer + " · \(fps) FPS patch"
            }
            return state.snapshot.cod3Disc?.isPAL == true ? renderer + " · PAL 50 Hz" : renderer
        }
        if folder != nil {
            if isCrossArch {
                if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { return "macOS 27 required" }
                if missingGPTK4 {
                    return state.bo7Status.gptk4Installed ? "CrossArch GPTK 4 required" : "GPTK 4 required"
                }
                if isBO6 {
                    if bo6AutoFullBuild {
                        let sizeLabel = state.bo6Status.ownSizeGB > 0 ? " (\(state.bo6Status.ownSizeGB) GB)" : ""
                        return "Wine ARM64 · CrossArch · Full build\(sizeLabel) · T10-Mod"
                    }
                    if state.ownMod(title)?.id == "t10mod" {
                        return "Wine ARM64 · CrossArch · T10-Mod"
                    }
                    return "Wine ARM64 · CrossArch · Campaign"
                }
                return "Wine ARM64 · CrossArch"
            }
            if isIWDX12 {
                if state.iwDX12Runtime(for: title.id) == .needsMacOS27 { return "macOS 27 required" }
                if missingGPTK4 { return "CrossArch GPTK 4 required" }
                return "Wine ARM64 · CrossArch"
            }
            if isMW19 {
                if state.iw8Runtime(warzone: false) == .needsMacOS27 { return "macOS 27 required" }
                if missingGPTK4 { return "CrossArch GPTK 4 required" }
                return "Wine ARM64 · CrossArch"
            }
            if !state.engineInstalled { return "Engine required" }
            if missingGPTK4 {
                return "GPTK 4 required"
            }
            return "Ready"
        }
        return "Folder not set"
    }

    private var dotColor: Color {
        if isReady { return Color(red: 0.30, green: 0.82, blue: 0.48) }
        if folder != nil { return Color.orange }
        return .white.opacity(0.35)
    }
}

private struct COD3Settings: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var biosError: String?
    @State private var showBindings = false

    static func launchHelp(native: Bool, bundled: Bool = false) -> String {
        if native && bundled {
            return "Instant launch with Siliconium’s built-in ARM64 Metal PS2 engine — no Xcode Command Line Tools or first-time build required. PCSX2 is available as an optional fallback."
        }
        return native
            ? "Siliconium builds the game once on your Mac with Apple’s Command Line Tools. Allow a few minutes. PCSX2 is available in game settings as an optional fallback."
            : "Optional fallback runtime. Siliconium downloads PCSX2 on first launch. Your ISO stays in place."
    }

    private var busy: Bool { state.running != nil || state.progress != nil }
    private var hasCustomBIOS: Bool { state.settings["COD3_BIOS"] != nil }
    private var isBundledSession: Bool { state.cod3UsesBundledSession }
    private var isBundledNativeAvailable: Bool {
        state.cod3UsesBundledEngine && !state.cod3StartAtSaintLo && state.snapshot.cod3Disc?.isPAL != true
    }
    private var discLabel: String {
        guard let disc = state.snapshot.cod3Disc else { return "USA or Europe" }
        return "\(disc.region) · \(disc.serial)"
    }
    private var displayHelp: String {
        if state.cod3Display == "original" { return "Preserve the original frame. Wider displays show side bars." }
        guard let disc = state.snapshot.cod3Disc else {
            return "Choose a disc to see its widescreen options."
        }
        if state.cod3Display == "ultrawide" {
            return "Matches your display from 16∶9 to 32∶9. Some menus and overlays may stretch."
        }
        if AppState.cod3UltrawideModes.contains(state.cod3Display) {
            return "Expands the horizontal view. Narrower displays show bars above and below the game."
        }
        let help = disc.isPAL
            ? "Also select Widescreen in the game’s Screen options."
            : "The US widescreen patch expands the game’s horizontal field of view."
        return help + (state.cod3Display == "fill" ? " Fill stretches 16∶9 to fit other screen shapes." : "")
    }
    private var frameRateHelp: String {
        guard let disc = state.snapshot.cod3Disc else {
            return "Choose an ISO to see its frame-rate options. European discs use 50 Hz PAL timing."
        }
        if disc.patchFPS == nil {
            return "This disc uses 50 Hz PAL timing. No matching frame-rate patch is available. Lower the resolution if the game slows down."
        }
        let timing = disc.isPAL ? "PAL output is limited to 50 Hz. " : ""
        return timing + "If the game slows down or audio stretches, turn off the FPS patch and lower the resolution."
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Call of Duty 3 (PS2) settings")
                        .font(.system(size: 15, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text("\(discLabel) · \(isBundledSession ? "Siliconium ARM64 · Metal" : "Metal")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .help("Close")
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 6)

            Form {
                runtimeSection
                if !state.cod3Native { biosSection }
                savesSection
                graphicsSection
                performanceSection
                mouseSection
                controllerSection
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .disabled(busy)

            Divider()
            HStack(spacing: 12) {
                Button("Restore Defaults") { state.resetCOD3Defaults() }
                    .disabled(busy)
                    .help("Restore Call of Duty 3 settings to Native ARM64 defaults. Your ISO, BIOS and saves stay untouched.")
                if state.cod3Native {
                    if !isBundledSession {
                        Link("ps2-native-recomp", destination: URL(string: "https://github.com/exoteric33/ps2-native-recomp")!)
                            .font(.callout)
                    }
                } else {
                    Link("PS2 BIOS guide", destination: URL(string: "https://pcsx2.net/docs/setup/bios/")!)
                        .font(.callout)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(width: 560, height: 640)
        .alert("Couldn’t use this BIOS", isPresented: Binding(
            get: { biosError != nil },
            set: { if !$0 { biosError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(biosError ?? "")
        }
    }

    private var runtimeSection: some View {
        Section("Runtime") {
            Picker("Runtime", selection: $state.cod3Native) {
                Text(isBundledNativeAvailable ? "Native ARM64 (Built-in)" : "Native ARM64").tag(true)
                Text("PCSX2 (fallback)").tag(false)
            }
            .pickerStyle(.segmented)
            Text(Self.launchHelp(native: state.cod3Native, bundled: isBundledNativeAvailable))
                .font(.caption).foregroundStyle(.secondary)
            Text("Native ARM64 and PCSX2 keep separate saves.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var savesSection: some View {
        Section("Saves & checkpoints") {
            if state.cod3Native && state.cod3IsUSA { trainingControls }
            if !isBundledSession {
                Toggle("Resume on launch", isOn: $state.cod3Resume)
                    .disabled(state.cod3StartAtSaintLo)
            }
            if state.cod3StartAtSaintLo {
                Text("Turn off Start at Saint-Lô to resume your campaign.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if isBundledSession {
                Text("Campaign progress saves automatically to your private PS2 virtual memory card (mc0). Press F1 in-game for 10 save-state slots, or F5 / F9 to quick save and load.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(state.cod3Native
                     ? "Press F5 to save and F8 to reload. Resume tries each new quick save once with the same disc, screen shape, hardware drawing setting and timing."
                     : "Quit normally to save a session. Changing the disc, BIOS, screen shape or FPS patch starts a fresh session.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var trainingControls: some View {
        Group {
            Toggle("Start at Saint-Lô", isOn: $state.cod3StartAtSaintLo)
                .disabled(!state.cod3CanStartAtSaintLo)
            Text(state.cod3CanStartAtSaintLo
                 ? "Starts training with a separate memory card. Press F5 to save practice progress and F8 to reload."
                 : "Choose Wide or Ultrawide and turn off classic hardware drawing and the legacy 60 FPS patch.")
                .font(.caption).foregroundStyle(.secondary)
            if state.cod3HasSaintLoCheckpoint {
                HStack {
                    Text("Rebuild the starting point on the next practice launch.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset Saint-Lô checkpoint") {
                        state.resetCOD3SaintLoCheckpoint()
                    }
                    .help("Keeps your practice quick saves and memory cards.")
                }
            }
        }
    }

    private var biosSection: some View {
        Section("PCSX2 BIOS (fallback)") {
            HStack {
                if let bios = state.snapshot.cod3BIOS {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([bios])
                    } label: {
                        Label(bios.lastPathComponent, systemImage: "cpu")
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(.link).help(bios.path)
                } else {
                    Label("OpenPS2BIOS (experimental)", systemImage: "cpu")
                }
                Spacer()
                Button(hasCustomBIOS ? "Change BIOS…" : "Use my BIOS…") {
                    biosError = state.chooseCOD3BIOS()
                }
                .help("Choose an optional BIOS dump from your PlayStation 2 (.bin or .rom0)")
                if hasCustomBIOS {
                    Button("Use default") { state.forgetCOD3BIOS() }
                        .help("Use OpenPS2BIOS and keep your BIOS file on disk")
                }
            }
            if hasCustomBIOS && state.snapshot.cod3BIOS == nil {
                Text("Your BIOS is unavailable. Siliconium will use the experimental OpenPS2BIOS fallback.")
                    .font(.caption).foregroundStyle(.orange)
            }
            Text("On first save, choose Format only for the new, blank virtual memory card.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var graphicsSection: some View {
        Section("Graphics") {
            if state.cod3Native && state.cod3IsUSA && !isBundledSession {
                Picker("Renderer", selection: $state.cod3Renderer) {
                    Text("MetalGS · Tiled (default)").tag(AppState.COD3Renderer.tiled)
                    Text("MetalGS · Compute (reference)").tag(AppState.COD3Renderer.compute)
                    Text("Classic · wgpu").tag(AppState.COD3Renderer.classic)
                }
            }
            Picker("Screen", selection: $state.cod3Display) {
                Text("Original 4∶3").tag("original")
                Text("Wide 16∶9").tag("wide")
                if state.cod3Native && state.cod3IsUSA {
                    Text("Ultrawide · Match display").tag("ultrawide")
                    Text("Ultrawide 21∶9").tag("21:9")
                    Text("Ultrawide 32∶9").tag("32:9")
                }
                Text("Fill screen").tag("fill")
            }
            Text(displayHelp).font(.caption).foregroundStyle(.secondary)
            if state.cod3Native {
                let displayCaps = state.snapshot.cod3Preflight?.display ?? COD3Files.DisplayCapabilities.current()
                if displayCaps.isUltrawide && state.cod3IsUSA && state.cod3Display == "wide" {
                    Text("Ultrawide display detected (\(displayCaps.width)×\(displayCaps.height)). Choose Ultrawide · Match display for full-width gameplay.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Launch in fullscreen", isOn: $state.cod3Fullscreen)
                Text("Turn off to start Call of Duty 3 in a window. Press F11 anytime in-game to toggle fullscreen.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if isBundledSession || state.cod3Renderer == .tiled {
                Picker("Graphics quality", selection: $state.cod3Quality) {
                    Text("Performance · 1×").tag(AppState.COD3Quality.performance)
                    Text("Balanced · 2× with filtering").tag(AppState.COD3Quality.balanced)
                    Text("Quality · 3× with filtering and sharpening").tag(AppState.COD3Quality.quality)
                    if isBundledSession {
                        Text("4K · 6× with filtering").tag(AppState.COD3Quality.ultra4K)
                    }
                    Text("Custom").tag(nil as AppState.COD3Quality?).disabled(true)
                }
            }
            Picker("Internal resolution", selection: $state.cod3Scale) {
                if state.cod3Native {
                    let defaultScale = isBundledSession ? 2 : 1
                    ForEach(state.cod3NativeResolutionScales, id: \.self) { scale in
                        let label = COD3Files.formatNativeScale(scale)
                        Text(scale == defaultScale ? "\(label) · default" : label).tag(scale)
                    }
                } else {
                    Text("2×").tag(2)
                    Text("3× (default)").tag(3)
                    Text("4×").tag(4)
                    Text("6×").tag(6)
                }
            }
            if state.cod3Native && !isBundledSession && state.cod3Renderer == .classic {
                Toggle("Classic hardware drawing (experimental)", isOn: $state.cod3HardwareDrawing)
                Text("May cause flickering textures or increased memory use.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if isBundledSession || state.cod3Renderer == .tiled {
                Picker("Anisotropic filtering", selection: $state.cod3AnisotropicFiltering) {
                    Text("Off (default)").tag(AppState.COD3Anisotropy.off)
                    Text("8×").tag(AppState.COD3Anisotropy.x8)
                    Text("16×").tag(AppState.COD3Anisotropy.x16)
                }
                .help("Sharpens angled surfaces on supported mipmapped textures. Higher settings may lower frame rate.")
            }
            if isBundledSession || state.cod3Renderer != .classic {
                Toggle("MetalFX spatial upscaling", isOn: $state.cod3MetalFX)
                if isBundledSession {
                    Text("Upscales lower internal scales (such as 3× or 4×) to sharp 4K output at higher frame rates on Apple Silicon.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(state.cod3Native ? "Sharpen text and edges" : "Contrast-adaptive sharpening", isOn: $state.cod3Sharpen)
        }
    }

    private var performanceSection: some View {
        Section("Frame rate & performance") {
            if state.cod3Native && state.cod3IsUSA {
                Toggle("Unlock frame rate", isOn: $state.cod3UnlockFPS)
                if state.cod3UnlockFPS {
                    let displayHz = state.snapshot.cod3Preflight?.display.refreshHz ?? COD3Files.mainDisplayRefreshHz
                    Picker("Target frame rate", selection: $state.cod3FrameRateTarget) {
                        Text(COD3Files.DisplayCapabilities.formatFrameRateTarget("adaptive", displayHz: displayHz)).tag("adaptive")
                        ForEach(AppState.cod3FixedFrameRates, id: \.self) { rate in
                            Text(COD3Files.DisplayCapabilities.formatFrameRateTarget(rate, displayHz: displayHz)).tag(rate)
                        }
                        Text("Uncapped").tag("0")
                    }
                    Text("Adaptive uses the main display’s refresh rate at launch. Actual FPS depends on the scene and resolution. The game clock targets real time.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Toggle("60 FPS patch (experimental)", isOn: $state.cod3PatchFPS)
                    Text(frameRateHelp).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                if let fps = state.snapshot.cod3Disc?.patchFPS {
                    Toggle("\(fps) FPS patch (experimental)", isOn: $state.cod3PatchFPS)
                }
                Text(frameRateHelp).font(.caption).foregroundStyle(.secondary)
            }

            if !isBundledSession && state.cod3Renderer == .classic {
                Toggle("Metal frame generation (experimental)", isOn: $state.cod3FrameGeneration)
                Text("Interpolated frames can add delay or ghosting. They leave game FPS and simulation speed unchanged.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Toggle("Show performance statistics", isOn: $state.cod3ShowFPS)
            if isBundledSession {
                Text("Logs live FPS, GPU frame time, and resolution stats periodically to Show Logs.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if state.cod3Renderer != .classic {
                Text("Show Logs lists display refresh, PS2 VBlanks, rendered FPS, simulation speed, generated frames and Metal presentations separately.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if state.cod3Native {
                Text("The Metal HUD counts presentations, including any interpolated frames.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var mouseSection: some View {
        Section("Mouse & keyboard") {
            HStack(spacing: 10) {
                Text("Mouse sensitivity")
                    .fixedSize()
                Slider(value: $state.cod3MouseSensitivity, in: 0.15...1.20, step: 0.01)
                    .accessibilityLabel("Mouse sensitivity")
                    .accessibilityValue(Text(String(format: "%.2f", state.cod3MouseSensitivity)))
                Text(String(format: "%.2f", state.cod3MouseSensitivity))
                    .monospacedDigit().frame(width: 36, alignment: .trailing)
            }
            Picker("Preset", selection: Binding<String?>(
                get: { ["precision", "balanced", "fast"].contains(state.cod3Mouse) ? state.cod3Mouse : nil },
                set: { if let preset = $0 { state.cod3Mouse = preset } }
            )) {
                Text("Precision").tag(Optional("precision"))
                Text("Balanced").tag(Optional("balanced"))
                Text("Fast").tag(Optional("fast"))
            }
            .pickerStyle(.segmented)
            if state.cod3Native && state.cod3IsUSA {
                Toggle("Direct raw PC mouse look", isOn: $state.cod3DirectMouse)
            }
            if state.cod3Native {
                Toggle("Invert mouse Y-axis", isOn: $state.cod3MouseInvertY)
            }
            if state.cod3DirectMouse {
                Text("Relative motion controls the camera directly. In-game aiming limits and controller input stay active.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(isBundledSession
                 ? "Press F1 in-game to pause, manage 10 save-state slots, or remap keys and controller buttons. Press F2 to toggle mouse capture, Cmd+Tab to release the cursor, or Cmd+Q to quit."
                 : "Press Cmd+Tab to pause and release the cursor or Cmd+Q to quit.")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Keyboard & mouse bindings", isExpanded: $showBindings) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    if isBundledSession {
                        binding("WASD", "Move", "Mouse", "Look")
                        binding("Left click", "Fire", "Right click", "Aim")
                        binding("Space", "Jump / confirm", "C", "Crouch / back")
                        binding("R", "Reload / use", "1", "Switch weapon")
                        binding("Left Shift", "Sprint / hold breath", "F", "Melee")
                        binding("G", "Frag grenade", "Q", "Smoke / flash grenade")
                        binding("Esc", "Start / pause", "Tab", "Objectives")
                        binding("Arrows", "D-pad", "F1", "Pause, save states & controls")
                        binding("F2", "Toggle mouse capture", "F11", "Toggle fullscreen")
                        binding("F5", "Quick save", "F9", "Quick load")
                    } else {
                        binding("WASD", "Move", "Mouse or IJKL", "Look")
                        binding("Left click or Z", "Fire", "Right click or X", "Aim")
                        binding("Return", "Start / pause", "Arrows", "D-pad")
                        binding("Space", "Jump / accept", "Q", "Switch weapon / back")
                        binding("R", "Reload", "Hold F", "Use")
                        binding("C", "Crouch / hold for prone", "V", "Melee")
                        binding("G", "Frag grenade", "E", "Smoke grenade")
                        binding("Shift", "Hold breath", "Tab", "Objectives")
                        if state.cod3Native {
                            binding("F1 or Esc", "Quick menu", "F11", "Toggle fullscreen")
                            binding("F5", "Quick save", "F8", "Load quick save")
                        } else {
                            binding("Esc", "Release mouse", "F11", "Toggle fullscreen")
                        }
                    }
                }
                .font(.callout)
                .padding(.top, 4)
            }
        }
    }

    private var controllerSection: some View {
        Section("Controller") {
            if state.cod3Native {
                Toggle("Controller vibration (rumble)", isOn: $state.cod3Rumble)
                HStack(spacing: 10) {
                    Text("Stick deadzone")
                        .fixedSize()
                    Slider(value: $state.cod3StickDeadzone, in: 0.00...0.25, step: 0.01)
                        .accessibilityLabel("Stick deadzone")
                        .accessibilityValue(Text(String(format: "%.2f", state.cod3StickDeadzone)))
                    Text(String(format: "%.2f", state.cod3StickDeadzone))
                        .monospacedDigit().frame(width: 36, alignment: .trailing)
                }
            }
            Text(isBundledSession
                 ? "Supports Xbox, DualShock 4, DualSense, Switch Pro and 8BitDo controllers over USB or Bluetooth with hotplug. Defaults to Modern FPS (LT Aim, RT Fire, LB Smoke/Flash, RB Frag); switch to Classic PS2 (LB/RB Aim & Fire) or remap any button in the F1 menu."
                 : "Supports Xbox, DualShock 4, DualSense, Switch Pro and 8BitDo controllers over USB or Bluetooth with hotplug and original PS2 controls.")
                .font(.caption).foregroundStyle(.secondary)
            ControllerCheckView()
        }
    }

    private func binding(_ key: String, _ action: String, _ other: String, _ otherAction: String) -> some View {
        GridRow {
            Text(key).fontWeight(.semibold)
            Text(action).foregroundStyle(.secondary)
            Text(other).fontWeight(.semibold)
            Text(otherAction).foregroundStyle(.secondary)
        }
    }
}

/// Links Black Ops: Cold War from Steam Library or Your Own Game Files
/// (preserving whichever folder was linked first) and plays with T9-Mod Manager.
struct T9ModView: View {
    @EnvironmentObject var state: AppState
    @State private var showSteamBanWarning = false

    private var ownTitle: OwnGameTitle? {
        OwnGameTitle.catalog.first { $0.id == "coldwar" }
    }
    private var ownFolder: URL? {
        ownTitle.flatMap { state.ownFolder(for: $0) }
    }
    private var steamFolder: URL? {
        guard state.steamLibrary["coldwar"]?.state == "installed",
              let path = state.steamLibrary["coldwar"]?.folder, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }
    private var linkedFolder: URL? { state.t9ModFolder }
    private var usesSteam: Bool { state.t9ModUsesSteam(linkedFolder) }
    private var hasBothSources: Bool { steamFolder != nil && ownFolder != nil }
    private var macOS27OrLater: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }
    private var crossArchReady: Bool {
        macOS27OrLater && state.snapshot.coldWarCrossArchKit
    }
    private var sourceLabel: String {
        if usesSteam { return "Linked from Steam Library" }
        if let ownFolder, let linkedFolder,
           ownFolder.resolvingSymlinksInPath().path == linkedFolder.resolvingSymlinksInPath().path {
            return "Linked from Your Own Game Files"
        }
        return "Linked Cold War folder"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let folder = linkedFolder {
                linkedCard(folder: folder)
            } else {
                notConfiguredCard
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Label("T9-Mod Manager", systemImage: "puzzlepiece.extension.fill").font(.headline)
                Text("Siliconium checks GitHub for updates when you play. The manager lives in your Siliconium folder and shares Cold War’s Wine session.")
                Text("Use mods only in solo or private Zombies matches. The developer warns that online use can result in an account ban.")
                    .foregroundStyle(.orange)
                Link("FanaticSoftware · Releases", destination: URL(string: "https://github.com/FanaticSoftware/T9ModManager/releases")!)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            state.refreshBO7Status()
            state.refreshSteamLibrary()
            state.detectSteamDownloads()
        }
        .sheet(isPresented: $showSteamBanWarning) {
            MW19BanWarningSheet(gameTitle: MW19BanWarning.displayName(for: ["coldwar"]), action: .play) {
                state.playT9Mod()
            }
        }
    }

    private func linkedCard(folder: URL) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.48))
                Text(sourceLabel)
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Text(usesSteam ? "Steam" : "Offline")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.white.opacity(0.12), in: Capsule())
            }

            if hasBothSources, let steamFolder, let ownFolder {
                let sourceBinding = Binding<String>(
                    get: { usesSteam ? "steam" : "own" },
                    set: { choice in
                        let target = choice == "steam" ? steamFolder.path : ownFolder.path
                        state.useSteamFolder(.t9mod, target)
                    }
                )
                HStack(spacing: 10) {
                    Text("Game source")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                    Picker("Game source", selection: sourceBinding) {
                        Text("Steam Library").tag("steam")
                        Text("Your Own Game Files").tag("own")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 320)
                    .disabled(state.running != nil || state.progress != nil)
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.65))
                Text(folder.path)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(folder.path)
            }

            if !macOS27OrLater {
                Label("Black Ops: Cold War requires macOS 27 or later with Apple GPTK 4 (CrossArchitecture).", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 12) {
                if macOS27OrLater && !state.snapshot.coldWarCrossArchKit {
                    BigButton(title: "Import GPTK 4…", symbol: "shippingbox.and.arrow.backward.fill", primary: true) {
                        state.steamSettingsTarget = SteamSettingsTarget(
                            id: "coldwar",
                            title: "Black Ops: Cold War",
                            isOffline: !usesSteam,
                            folderPath: folder.path
                        )
                    }
                    .disabled(state.running != nil || state.progress != nil)
                } else {
                    BigButton(title: "Play", symbol: "play.fill", primary: true) {
                        if usesSteam {
                            showSteamBanWarning = true
                        } else {
                            state.playT9Mod()
                        }
                    }
                    .disabled(!crossArchReady || state.running != nil || state.progress != nil || (usesSteam && state.loggingOutSteam))
                }

                BigButton(title: "Settings", symbol: "slider.horizontal.3", outlined: true) {
                    state.steamSettingsTarget = SteamSettingsTarget(
                        id: "coldwar",
                        title: "Black Ops: Cold War",
                        isOffline: !usesSteam,
                        folderPath: folder.path
                    )
                }

                if state.runningColdWar {
                    Button { state.stop() } label: { Label("Stop the game", systemImage: "stop.fill") }
                        .buttonStyle(.bordered).tint(.white)
                }
            }

            WrappingRow(spacing: 10, lineSpacing: 8) {
                let target = LaunchTarget(source: .client, gameId: "t9mod", modeId: "play")
                Menu {
                    Button("Create App Shortcut…") { ShortcutCreator.promptCreateApp(for: target, state: state) }
                    Button("Copy Launch Link") { ShortcutCreator.copyLink(for: target, state: state) }
                } label: {
                    Label("Shortcut", systemImage: "arrow.up.forward.app")
                }
                .fixedSize()

                Button("Change folder…") {
                    state.chooseFolder(for: .t9mod)
                }
                .disabled(state.running != nil || state.progress != nil)

                Button("Show Folder") {
                    NSWorkspace.shared.open(folder)
                }

                Button("Steam Library") { state.goTo = .steam }
                Button("Your Own Game Files") { state.goTo = .ownFiles }
            }
        }
        .padding(18)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }

    private var notConfiguredCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Black Ops: Cold War is not linked yet")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Download Cold War in Steam Library or choose your folder in Your Own Game Files to link it here automatically, or choose a folder directly below.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 12) {
                BigButton(title: "Choose Game Folder…", symbol: "folder.badge.plus", primary: true) {
                    state.chooseFolder(for: .t9mod)
                }
                .disabled(state.running != nil || state.progress != nil)

                BigButton(title: "Steam Library", symbol: "cart.fill", outlined: true) {
                    state.goTo = .steam
                }

                Button("Your Own Game Files") { state.goTo = .ownFiles }
            }
        }
        .padding(18)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }
}
