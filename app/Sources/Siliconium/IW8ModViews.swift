import AppKit
import SwiftUI

/// Sidebar Game Client tab for Modern Warfare (2019) (`IW8-Mod`).
/// Uses the same linked/not-configured card layout as Black Ops: Cold War (`T9ModView`),
/// paired with the Black Ops 6 (`BO6T10ModTabView`) Discord & Supported Builds section.
struct IW8ModTabView: View {
    @EnvironmentObject var state: AppState
    @State private var showGraphicsConfig = false
    @State private var confirmRemove = false
    @State private var importError: String? = nil

    private struct SupportedBuild: Identifiable {
        let version: String
        let label: String
        var id: String { version }
    }

    private static let supportedBuilds: [SupportedBuild] = [
        .init(version: "1.38", label: "MP + Warzone"),
        .init(version: "1.44", label: "Warzone"),
        .init(version: "1.64 / 1.67", label: "Warzone"),
    ]

    private var linkedFolder: URL? { state.folder(for: .iw8mod) }
    private var folderProblem: String? { state.folderProblem(for: .iw8mod) }

    private var macOS27OrLater: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }

    private var crossArchReady: Bool {
        macOS27OrLater && state.snapshot.coldWarCrossArchKit
    }

    private var activeIW8ModPath: String? {
        state.resolvedUserClientPath(for: .iw8Mod, in: linkedFolder)
    }

    private var clientConflictDetail: String? {
        state.userClientConflictDetail(for: .iw8Mod, in: linkedFolder)
    }

    private var detectedBuildBadge: String? {
        switch state.snapshot.iw8BuildInfo.family {
        case .v138: return "1.38 · MP + Warzone"
        case .v144: return "1.44 · Warzone"
        case .v164: return "1.64 · Warzone"
        case .v167: return "1.67 · Warzone"
        case .other:
            if let v = state.snapshot.iw8BuildInfo.version, !v.isEmpty {
                return "v\(v)"
            }
            return nil
        case .unknown:
            return nil
        }
    }

    private var detectedBuildNote: String? {
        switch state.snapshot.iw8BuildInfo.family {
        case .v138:
            return IW8Preferences.v138
        case .v144:
            return IW8Preferences.verdansk
        case .v164:
            return "Build 1.64 (Warzone) runs on macOS 27+ with Wine 12 ARM64 CrossArch + Apple GPTK 4 + Metal Direct scanout in its own Wine prefix."
        case .v167:
            return "Build 1.67 (Warzone) runs on macOS 27+ with Wine 12 ARM64 CrossArch + Apple GPTK 4 + Metal Direct scanout in its own Wine prefix."
        default:
            return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let folder = linkedFolder {
                linkedCard(folder: folder)
            } else {
                notConfiguredCard
            }

            if let folder = linkedFolder, activeIW8ModPath == nil {
                missingIW8ModBanner(folder: folder)
            }

            if let err = importError {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .padding(.top, 1)
                    Text(err)
                        .font(.system(size: 11.5))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { importError = nil } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.7))
                    .accessibilityLabel("Dismiss import error")
                }
                .padding(10)
                .background(Color.red.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.red.opacity(0.38), lineWidth: 1))
            }

            Divider()

            aboutSection

            if linkedFolder != nil || state.engineInstalled {
                Button { confirmRemove = true } label: {
                    Label("Remove setup…", systemImage: "trash")
                        .labelStyle(AlignedNoteStyle())
                        .font(.system(size: 12, weight: .medium))
                        .frame(minHeight: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.75))
                .disabled(state.running != nil || state.progress != nil)
            }
        }
        .foregroundStyle(.white)
        .onAppear {
            state.refreshStatusSnapshot()
            state.refreshBO7Status()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state.refreshStatusSnapshot()
        }
        .sheet(isPresented: $showGraphicsConfig) {
            IW8GraphicsConfigSheet().environmentObject(state)
        }
        .confirmationDialog("Remove the \(Game.iw8mod.title) (\(Game.iw8mod.client)) setup?", isPresented: $confirmRemove) {
            Button("Remove the \(Game.iw8mod.client) setup", role: .destructive) { state.removeSetup(Game.iw8mod.rawValue) }
            Button("Remove everything (engine and Plutonium)", role: .destructive) { state.removeSetup("all") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("IW8-Mod setup: forgets the Modern Warfare (2019) folder and its switches, and moves IW8-Mod's Wine prefixes, engines and caches to the Trash. Your game files are not touched.\n\nEverything: also moves the engine and the shared Wine prefix to the Trash.")
        }
    }

    private func linkedCard(folder: URL) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.48))
                Text("Linked Modern Warfare (2019) folder")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                if let badge = detectedBuildBadge {
                    Text(badge)
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.white.opacity(0.12), in: Capsule())
                }
                if let exePath = activeIW8ModPath {
                    Label("iw8-mod.exe ready", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.48))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.green.opacity(0.16), in: Capsule())
                        .help(exePath)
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

            Label(state.iw8Description(warzone: true), systemImage: "cpu")
                .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.86))

            Label(IW8Preferences.controllerSetup, systemImage: "gamecontroller.fill")
                .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.74))
                .help(IW8Preferences.supportedControllers)
                .accessibilityHint(IW8Preferences.supportedControllers)

            if let note = detectedBuildNote {
                Label(note, systemImage: "info.circle")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.74))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !macOS27OrLater {
                Label("Modern Warfare (2019) (IW8-Mod) requires macOS 27 or later with Apple GPTK 4 (CrossArchitecture).", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let problem = folderProblem {
                HStack(alignment: .center, spacing: 10) {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Check Again") { state.refreshStatusSnapshot() }
                        .buttonStyle(.bordered).tint(.orange)
                        .controlSize(.small)
                }
            }

            if state.snapshot.iw8BuildInfo.manifestState == .undotted {
                HStack(alignment: .center, spacing: 10) {
                    Label("This folder has build.info without .build.info (causes DEV ERROR 6036). Create an identical .build.info copy before playing.",
                          systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Create .build.info Copy") { state.repairIW8BuildInfo() }
                        .buttonStyle(.bordered).tint(.orange)
                        .controlSize(.small)
                        .disabled(state.running != nil || state.progress != nil)
                }
            }

            if state.snapshot.iw8DiscordDLL == .themida {
                HStack(alignment: .center, spacing: 10) {
                    Label("discord_game_sdk.dll appears Themida-packed and may stall startup on macOS. You can replace it with an unpacked 64-bit copy (the original is backed up).",
                          systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Replace DLL…") { state.replaceIW8DiscordDLL() }
                        .buttonStyle(.bordered).tint(.orange)
                        .controlSize(.small)
                        .disabled(state.running != nil || state.progress != nil)
                }
            }

            HStack(spacing: 12) {
                if macOS27OrLater && !state.snapshot.coldWarCrossArchKit {
                    BigButton(title: "Import GPTK 4…", symbol: "shippingbox.and.arrow.backward.fill", primary: true) {
                        state.settingsGame = .iw8mod
                    }
                    .disabled(state.running != nil || state.progress != nil)
                } else {
                    BigButton(title: "Play", symbol: "play.fill", primary: true) {
                        if let mode = Game.iw8mod.modes.first {
                            state.play(.iw8mod, mode: mode)
                        }
                    }
                    .disabled(!crossArchReady || folderProblem != nil || state.running != nil || state.progress != nil || state.loggingOutSteam)
                }

                BigButton(title: "Settings", symbol: "slider.horizontal.3", outlined: true) {
                    state.settingsGame = .iw8mod
                }
                .help("Settings and patches")

                if state.running == .iw8mod {
                    Button { state.stop() } label: { Label("Stop the game", systemImage: "stop.fill") }
                        .buttonStyle(.bordered).tint(.white)
                }
            }

            WrappingRow(spacing: 10, lineSpacing: 8) {
                let target = LaunchTarget(source: .client, gameId: "iw8mod", modeId: "warzone")
                Menu {
                    Button("Create App Shortcut…") { ShortcutCreator.promptCreateApp(for: target, state: state) }
                    Button("Copy Launch Link") { ShortcutCreator.copyLink(for: target, state: state) }
                } label: {
                    Label("Shortcut", systemImage: "arrow.up.forward.app")
                }
                .fixedSize()
                .help("Create a standalone macOS .app shortcut or copy a siliconium:// link for Apple Shortcuts / Spotlight")

                Button("Graphics Config…") {
                    showGraphicsConfig = true
                }
                .disabled(state.running != nil || state.progress != nil)

                Button("Change folder…") {
                    state.chooseFolder(for: .iw8mod)
                }
                .disabled(state.running != nil || state.progress != nil)

                Button("Show Folder") {
                    NSWorkspace.shared.open(folder)
                }
            }
        }
        .padding(18)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }

    private var notConfiguredCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "scope")
                    .font(.system(size: 22))
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Modern Warfare (2019) is not linked yet")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Choose your Modern Warfare (2019) folder containing ModernWarfare.exe or game_dx12_ship_replay.exe (supported builds: 1.38 MP + Warzone, 1.44 Warzone, and 1.64 / 1.67 Warzone; Campaign files are not required) along with iw8-mod.exe from the Nebula Discord server.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !macOS27OrLater {
                Label("Modern Warfare (2019) (IW8-Mod) requires macOS 27 or later with Apple GPTK 4 (CrossArchitecture).", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 12) {
                BigButton(title: "Choose Game Folder…", symbol: "folder.badge.plus", primary: true) {
                    state.chooseFolder(for: .iw8mod)
                }
                .disabled(state.running != nil || state.progress != nil)

                if macOS27OrLater && !state.snapshot.coldWarCrossArchKit {
                    BigButton(title: "Import GPTK 4…", symbol: "shippingbox.and.arrow.backward.fill", outlined: true) {
                        state.settingsGame = .iw8mod
                    }
                    .disabled(state.running != nil || state.progress != nil)
                } else {
                    BigButton(title: "Settings", symbol: "slider.horizontal.3", outlined: true) {
                        state.settingsGame = .iw8mod
                    }
                }
            }
        }
        .padding(18)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }

    private func missingIW8ModBanner(folder: URL) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.orange)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 5) {
                Text("iw8-mod.exe not detected yet")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("IW8-Mod now runs via iw8-mod.exe (supported builds: 1.38 MP + Warzone, 1.44 Warzone, and 1.64 / 1.67 Warzone). Download iw8-mod.exe from the Nebula Discord server and place it inside your Modern Warfare (2019) folder (or in ~/Library/Application Support/Siliconium/iw8mod/iw8-mod.exe) before launching. More information is available in the Siliconium Discord.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
                if let conflict = clientConflictDetail, !conflict.isEmpty {
                    Text(conflict)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Button("Open Game Folder") {
                        NSWorkspace.shared.open(folder)
                    }
                    .buttonStyle(.bordered).tint(.orange)
                    .controlSize(.small)
                    Button("Import iw8-mod.exe…") {
                        importError = nil
                        switch state.promptImportUserClient(for: .iw8Mod, into: folder) {
                        case .success:
                            importError = nil
                        case .failure(let err):
                            let msg = err.localizedDescription
                            if !msg.isEmpty { importError = msg }
                        }
                    }
                    .buttonStyle(.bordered).tint(.white)
                    .controlSize(.small)
                    Button("Siliconium Discord") {
                        state.openDiscord()
                    }
                    .buttonStyle(.bordered).tint(.white)
                    .controlSize(.small)
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Label("About IW8-Mod", systemImage: "scope")
                    .font(.headline)
                Text("IW8-Mod runs Modern Warfare (2019) builds 1.38 (MP + Warzone), 1.44 (Warzone), and 1.64 / 1.67 (Warzone) with bots using user-supplied iw8-mod.exe from the Nebula Discord server. Siliconium does not bundle third-party clients — place iw8-mod.exe inside your Modern Warfare (2019) folder (or in ~/Library/Application Support/Siliconium/iw8mod/iw8-mod.exe).")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.84))
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(Color(red: 0.45, green: 0.65, blue: 1.0))
                    .frame(width: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(UserClientRequirement.iw8Mod.discordInfoText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                    Link(UserClientRequirement.siliconiumDiscordURLString,
                         destination: UserClientRequirement.siliconiumDiscordURL)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(red: 0.55, green: 0.78, blue: 1.0))
                }
                Spacer(minLength: 8)
                Button("Siliconium Discord") {
                    state.openDiscord()
                }
                .buttonStyle(.bordered).tint(.white)
                .controlSize(.small)
            }
            .padding(12)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.12), lineWidth: 1))

            VStack(alignment: .leading, spacing: 8) {
                Label("Supported Builds", systemImage: "checklist")
                    .font(.system(size: 13, weight: .semibold))
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Self.supportedBuilds) { build in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(build.version)
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.95))
                                .frame(width: 96, alignment: .leading)
                            Text(build.label)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.white.opacity(0.80))
                            Spacer(minLength: 0)
                        }
                    }
                }
                Text("Requires macOS 27 or later with Apple GPTK 4 (CrossArchitecture). Campaign files are not required.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.62))
                    .padding(.top, 2)
            }
            .padding(14)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.10), lineWidth: 1))

            VStack(alignment: .leading, spacing: 8) {
                Label("In-Game Bot Manager", systemImage: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("To add or configure bots, pause the game during a match (**Esc** on keyboard, **Options / Start** on controller) and open **Bot Manager**, or press **RB / R1** or **F6** on the pause screen.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
                Text("Adjust bot count, difficulty (Recruit to Veteran or Mixed), target team, presets, auto-spawn, and AI behavior right from the pause menu. At launch, Siliconium installs `Bots.gsc` and the pause-menu addon (`LUIRoot.lua`) when missing, while keeping your edits.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.74))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.10), lineWidth: 1))
        }
    }
}
