import AppKit
import SwiftUI

/// Sidebar Game Client tab for Call of Duty: Black Ops 6 (`T10-Mod` — Multiplayer only).
/// Uses the Nebula Black Ops 6 folder linked in Your Own Game Files (`OWN_BO6_DIR`)
/// and launches directly via user-supplied `t10-mod.exe` without Steam.
struct BO6T10ModTabView: View {
    @EnvironmentObject var state: AppState
    @State private var importError: String? = nil

    private struct SupportedBuild: Identifiable {
        let version: String
        let label: String
        let noScripts: Bool
        var id: String { version }
    }

    private static let supportedBuilds: [SupportedBuild] = [
        .init(version: "1.0.1.19637111", label: "Beta", noScripts: false),
        .init(version: "1.01.0.20175420", label: "Pre-season, October 21st", noScripts: true),
        .init(version: "1.02.0.20309444", label: "Pre-season, October 23rd", noScripts: true),
        .init(version: "1.09.0.20921104", label: "Season 1 Reloaded", noScripts: false),
        .init(version: "1.12.0.21239815", label: "Season 2", noScripts: false),
        .init(version: "1.13.0.21445694", label: "Season 2 Reloaded", noScripts: true),
        .init(version: "1.15.0.21884735", label: "Season 3", noScripts: false),
        .init(version: "1.16.0.22235401", label: "Season 3 Reloaded", noScripts: false),
        .init(version: "1.22.0.24145749", label: "Season 6", noScripts: false),
    ]

    private var ownTitle: OwnGameTitle? {
        OwnGameTitle.catalog.first { $0.id == "bo6" }
    }
    private var ownFolder: URL? { ownTitle.flatMap { state.ownFolder(for: $0) } }

    private var macOS27OrLater: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }

    private var crossArchReady: Bool {
        macOS27OrLater && state.snapshot.coldWarCrossArchKit
    }

    private var activeT10ModPath: String? {
        state.t10ModPath(for: ownFolder)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let folder = ownFolder {
                installedCard(folder: folder)
            } else {
                notConfiguredCard
            }

            if activeT10ModPath == nil, let folder = ownFolder {
                missingT10Banner(folder: folder)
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
        }
        .foregroundStyle(.white)
        .onAppear {
            state.refreshBO6Status()
            state.refreshBO7Status()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state.refreshBO6Status()
        }
        .sheet(item: $state.ownGPTK4SheetTitle) { title in
            BO7GPTK4SetupSheet(ownTitle: title).environmentObject(state)
        }
    }

    private func missingT10Banner(folder: URL) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.orange)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 5) {
                Text("t10-mod.exe not detected yet")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("T10-Mod is Multiplayer only and requires the Nebula Black Ops 6 build. Download t10-mod.exe from the Nebula Discord server and place it inside your Black Ops 6 game folder (or in ~/Library/Application Support/Siliconium/t10mod/t10-mod.exe) before launching. More information is available in the Siliconium Discord.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Open Game Folder") {
                        NSWorkspace.shared.open(folder)
                    }
                    .buttonStyle(.bordered).tint(.orange)
                    .controlSize(.small)
                    Button("Import t10-mod.exe…") {
                        importError = nil
                        switch state.promptImportUserClient(for: .t10Mod, into: folder) {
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
                Label("About T10-Mod (Multiplayer)", systemImage: "bolt.shield.fill")
                    .font(.headline)
                Text("T10-Mod is Multiplayer only and requires the Nebula Black Ops 6 build together with user-supplied t10-mod.exe from the Nebula Discord server. Siliconium does not bundle third-party clients — place t10-mod.exe inside your Black Ops 6 game folder (or in ~/Library/Application Support/Siliconium/t10mod/t10-mod.exe).")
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
                    Text(UserClientRequirement.t10Mod.discordInfoText)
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
                Label("Supported Nebula Builds", systemImage: "checklist")
                    .font(.system(size: 13, weight: .semibold))
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Self.supportedBuilds) { build in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(build.version)
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.95))
                                .frame(width: 132, alignment: .leading)
                            Text(build.label)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.white.opacity(0.80))
                            if build.noScripts {
                                Text("No scripts included")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.orange.opacity(0.95))
                                    .padding(.horizontal, 6).padding(.vertical, 1.5)
                                    .background(Color.orange.opacity(0.16), in: Capsule())
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
                Text("Newer standalone Steam builds are not supported by t10-mod.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.62))
                    .padding(.top, 2)
            }
            .padding(14)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.10), lineWidth: 1))
        }
    }

    private func installedCard(folder: URL) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.48))
                Text("Detected from Your Own Game Files")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                if let t10Path = activeT10ModPath {
                    Label("t10-mod.exe ready", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.48))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.green.opacity(0.16), in: Capsule())
                        .help(t10Path)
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

            if state.bo6OwnIsFullBuild {
                let sizeLabel = state.bo6Status.ownSizeGB > 0 ? " (\(state.bo6Status.ownSizeGB) GB)" : ""
                Label("Full Black Ops 6 build detected\(sizeLabel) — launches via T10-Mod (Multiplayer).", systemImage: "sparkles")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color(red: 0.96, green: 0.65, blue: 0.28))
            }

            if !macOS27OrLater {
                Label("Black Ops 6 requires macOS 27 or later with Apple GPTK 4 (CrossArchitecture).", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 12) {
                if macOS27OrLater && !state.snapshot.coldWarCrossArchKit, let own = ownTitle {
                    BigButton(title: "Import GPTK 4…", symbol: "shippingbox.and.arrow.backward.fill", primary: true) {
                        state.ownGPTK4SheetTitle = own
                    }
                    .disabled(state.running != nil || state.progress != nil)
                } else {
                    BigButton(title: "Play with T10-Mod", symbol: "play.fill", primary: true) {
                        state.playBO6T10(source: "own")
                    }
                    .disabled(!crossArchReady || state.running != nil || state.progress != nil)
                }

                BigButton(title: "Settings", symbol: "slider.horizontal.3", outlined: true) {
                    state.steamSettingsTarget = SteamSettingsTarget(
                        id: "bo6",
                        title: "Call of Duty: Black Ops 6",
                        isOffline: true,
                        folderPath: folder.path
                    )
                }

                if state.runningBO6 {
                    Button { state.stop() } label: { Label("Stop the game", systemImage: "stop.fill") }
                        .buttonStyle(.bordered).tint(.white)
                }
            }

            WrappingRow(spacing: 10, lineSpacing: 8) {
                let target = LaunchTarget(source: .client, gameId: "t10mod", modeId: "play")
                Menu {
                    Button("Create App Shortcut…") { ShortcutCreator.promptCreateApp(for: target, state: state) }
                    Button("Copy Launch Link") { ShortcutCreator.copyLink(for: target, state: state) }
                } label: {
                    Label("Shortcut", systemImage: "arrow.up.forward.app")
                }
                .fixedSize()

                if let own = ownTitle {
                    Button("Change Folder…") {
                        state.chooseOwnFolder(for: own)
                    }
                    .disabled(state.running != nil || state.progress != nil)
                    .help("Choose your Nebula Black Ops 6 game folder in Your Own Game Files.")
                }

                Button("Open Game Folder") {
                    NSWorkspace.shared.open(folder)
                }

                Button("Your Own Game Files") { state.goTo = .ownFiles }
            }
        }
        .padding(18)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }

    private var notConfiguredCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 22))
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Black Ops 6 (Nebula build) is not configured yet")
                        .font(.system(size: 15, weight: .semibold))
                    Text("T10-Mod is for Multiplayer only and requires the Nebula Black Ops 6 build along with t10-mod.exe from the Nebula Discord server. Choose your Nebula Black Ops 6 folder below to link it in Your Own Game Files.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 12) {
                if let own = ownTitle {
                    BigButton(title: "Choose Game Folder…", symbol: "folder.badge.plus", primary: true) {
                        state.chooseOwnFolder(for: own)
                    }
                    .disabled(state.running != nil || state.progress != nil)
                    .help("Choose your Nebula Black Ops 6 game folder to save in Your Own Game Files.")
                }
                BigButton(title: "Your Own Game Files", symbol: "folder", outlined: true) {
                    state.goTo = .ownFiles
                }
            }
        }
        .padding(18)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }
}
