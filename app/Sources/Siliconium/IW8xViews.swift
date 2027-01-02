import AppKit
import SwiftUI

/// Sidebar Game Client tab for Modern Warfare (2019) (`IW8x` Online Client).
/// Installs user-supplied `IW8x.msi` alongside Microsoft Edge WebView2 Runtime
/// into an isolated Wine 12 ARM64 CrossArch + Apple GPTK 4 prefix.
struct IW8xTabView: View {
    @EnvironmentObject var state: AppState
    @AppStorage("iw8xFirstLaunchNoticeSeen") private var firstLaunchNoticeSeen = false
    @State private var confirmRemove = false
    @State private var showGraphicsConfig = false
    @State private var showLaunchNotice = false
    @State private var installError: String? = nil

    private var linkedFolder: URL? { state.folder(for: .iw8x) }

    private var detectedGameFolder: URL? {
        let raw = state.iw8xDetectedGamePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: raw, isDirectory: &isDir), isDir.boolValue else { return nil }
        return URL(fileURLWithPath: raw, isDirectory: true)
    }

    private var effectiveGameFolder: URL? {
        linkedFolder ?? detectedGameFolder
    }

    private var hasGameDetected: Bool {
        effectiveGameFolder != nil
    }

    private var macOS27OrLater: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }

    private var crossArchReady: Bool {
        macOS27OrLater && state.snapshot.coldWarCrossArchKit
    }

    private var iw8xInstallFolder: URL {
        Paths.home.appendingPathComponent("prefix-iw8x-crossarch/drive_c/Program Files/IW8x", isDirectory: true)
    }

    private var canRemoveSetup: Bool {
        state.snapshot.iw8xInstalled
            || state.snapshot.iw8xWebView2Installed
            || state.snapshot.iw8xPrefixExists
            || linkedFolder != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if state.snapshot.iw8xInstalled {
                installedCard
            } else {
                notInstalledCard
            }

            if let err = installError {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .padding(.top, 1)
                    Text(err)
                        .font(.system(size: 11.5))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { installError = nil } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.7))
                    .accessibilityLabel("Dismiss installer error")
                }
                .padding(10)
                .background(Color.red.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.red.opacity(0.38), lineWidth: 1))
            }

            Divider()

            aboutSection

            if canRemoveSetup {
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
            state.refreshIW8xStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state.refreshStatusSnapshot()
            state.refreshIW8xStatus()
        }
        .sheet(isPresented: $showGraphicsConfig) {
            IW8GraphicsConfigSheet(isIW8x: true).environmentObject(state)
        }
        .sheet(isPresented: $showLaunchNotice) {
            IW8xFirstLaunchNoticeSheet(
                onContinue: {
                    firstLaunchNoticeSeen = true
                    showLaunchNotice = false
                    launchIW8xNow()
                },
                onCancel: {
                    showLaunchNotice = false
                }
            )
        }
        .confirmationDialog("Remove the \(Game.iw8x.title) (\(Game.iw8x.client)) setup?", isPresented: $confirmRemove) {
            Button("Remove the IW8x setup", role: .destructive) { state.removeSetup(Game.iw8x.rawValue) }
            Button("Remove everything (engine and Plutonium)", role: .destructive) { state.removeSetup("all") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("IW8x setup: forgets your optional Modern Warfare (2019) folder link and IW8x switches, and moves IW8x's CrossArch Wine prefix, caches, and logs to the Trash. Any external game folder you linked is not touched.\n\nEverything: also moves the engine and the shared Wine prefix to the Trash.")
        }
    }

    private func launchIW8xNow() {
        if let mode = Game.iw8x.modes.first {
            state.play(.iw8x, mode: mode)
        }
    }

    private func installMSI() {
        installError = nil
        switch state.promptInstallIW8xMSI() {
        case .success:
            installError = nil
        case .failure(let err):
            let msg = err.localizedDescription
            if !msg.isEmpty { installError = msg }
        }
    }

    private func onboardingStepRow(number: Int, title: String, detail: String, done: Bool, warning: Bool = false, actionTitle: String? = nil, action: (() -> Void)? = nil) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if done {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.48))
                } else if warning {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                } else {
                    Text("\(number)")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.90))
                        .frame(width: 18, height: 18)
                        .background(.white.opacity(0.16), in: Circle())
                }
            }
            .font(.system(size: 15))
            .frame(width: 18, height: 18)
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(done ? .white.opacity(0.75) : .white)
                    if let actionTitle, let action, !done {
                        Button(actionTitle, action: action)
                            .buttonStyle(.bordered).tint(.white)
                            .controlSize(.mini)
                            .disabled(state.running != nil || state.progress != nil)
                    }
                }
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(done ? 0.60 : 0.78))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var onboardingGuideCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Quick start")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.88))

            onboardingStepRow(
                number: 1,
                title: "Apple GPTK 4 (CrossArchitecture)",
                detail: crossArchReady
                    ? "Ready on macOS 27+."
                    : (!macOS27OrLater
                       ? "Requires macOS 27 or later with Apple GPTK 4 (CrossArchitecture)."
                       : "Import the full Apple GPTK 4 disk image in Settings before installing IW8x."),
                done: crossArchReady,
                warning: !crossArchReady,
                actionTitle: macOS27OrLater && !state.snapshot.coldWarCrossArchKit ? "Open Settings" : nil,
                action: macOS27OrLater && !state.snapshot.coldWarCrossArchKit ? { state.settingsGame = .iw8x } : nil
            )

            onboardingStepRow(
                number: 2,
                title: "Install IW8x Launcher (IW8x.msi)",
                detail: state.snapshot.iw8xInstalled
                    ? "IW8x.exe and WebView2 Runtime are installed."
                    : "Download IW8x.msi from the IW8x Discord, then select it below.",
                done: state.snapshot.iw8xInstalled
            )

            onboardingStepRow(
                number: 3,
                title: "Open IW8x to download or choose your game folder",
                detail: hasGameDetected
                    ? "Game folder detected and ready to launch."
                    : "Download the game inside IW8x or select an existing folder. Your Mac folders (Downloads, Documents, Mac Home) and connected external drives appear directly inside IW8x's drive and folder picker.",
                done: hasGameDetected
            )
        }
        .padding(12)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.10), lineWidth: 1))
    }

    private var notInstalledCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "globe")
                    .font(.system(size: 22))
                    .foregroundStyle(Color(red: 0.35, green: 0.78, blue: 1.0))
                VStack(alignment: .leading, spacing: 4) {
                    Text("IW8x is not installed yet")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Select your downloaded IW8x.msi below. Siliconium automatically installs Microsoft Edge WebView2 Runtime and IW8x into an isolated CrossArch Wine prefix.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.80))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            onboardingGuideCard

            HStack(spacing: 12) {
                if macOS27OrLater && !state.snapshot.coldWarCrossArchKit {
                    BigButton(title: "Import GPTK 4…", symbol: "shippingbox.and.arrow.backward.fill", primary: true) {
                        state.settingsGame = .iw8x
                    }
                    .disabled(state.running != nil || state.progress != nil)

                    BigButton(title: "Select & Install IW8x.msi…", symbol: "square.and.arrow.down", outlined: true) {
                        installMSI()
                    }
                    .disabled(true)
                } else {
                    BigButton(title: "Select & Install IW8x.msi…", symbol: "square.and.arrow.down", primary: true) {
                        installMSI()
                    }
                    .disabled(!crossArchReady || state.running != nil || state.progress != nil)
                }

                BigButton(title: "Siliconium Discord", symbol: "bubble.left.and.bubble.right.fill", outlined: true) {
                    state.openDiscord()
                }

                BigButton(title: "Settings", symbol: "slider.horizontal.3", outlined: true) {
                    state.settingsGame = .iw8x
                }
                .help("Settings and patches")
            }
        }
        .padding(18)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }

    private var shaderStatusBanner: some View {
        Group {
            if state.iw8xShadersWarm {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.48))
                    Text(hasGameDetected
                         ? "Shaders cached · Ready for fast launch"
                         : "Metal shaders cached")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.90))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.green.opacity(0.26), lineWidth: 1))
            } else {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "hourglass")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(red: 0.50, green: 0.82, blue: 1.0))
                        .padding(.top, 1)
                    Text("First game launch compiles Metal shaders (about 2–4 minutes on a dark screen). Later launches open much faster.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.84))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.blue.opacity(0.26), lineWidth: 1))
            }
        }
    }

    private var installedCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.48))
                Text("IW8x Launcher Installed")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Label("IW8x.exe ready", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.48))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.green.opacity(0.16), in: Capsule())
                    .help(iw8xInstallFolder.appendingPathComponent("IW8x.exe").path)
                if state.snapshot.iw8xWebView2Installed {
                    Label("WebView2 ready", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(red: 0.45, green: 0.82, blue: 1.0))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.blue.opacity(0.18), in: Capsule())
                }
            }

            Label(state.iw8xDescription(), systemImage: "cpu")
                .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.86))

            Label(IW8Preferences.controllerSetup, systemImage: "gamecontroller.fill")
                .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.74))
                .help(IW8Preferences.supportedControllers)
                .accessibilityHint(IW8Preferences.supportedControllers)

            if let folder = linkedFolder {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.48))
                        Text(folder.path)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.84))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(folder.path)
                    }
                    Text("Mounted at C:\\iw8x-game inside IW8x")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.60))
                        .padding(.leading, 18)
                }
            } else if let detected = detectedGameFolder {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.48))
                        Text("Game detected")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.90))
                        Text(detected.path)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(detected.path)
                    }
                }
            } else {
                onboardingGuideCard
            }

            if !macOS27OrLater {
                Label("Modern Warfare (2019) (IW8x) requires macOS 27 or later with Apple GPTK 4 (CrossArchitecture).", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            shaderStatusBanner

            HStack(spacing: 12) {
                if macOS27OrLater && !state.snapshot.coldWarCrossArchKit {
                    BigButton(title: "Import GPTK 4…", symbol: "shippingbox.and.arrow.backward.fill", primary: true) {
                        state.settingsGame = .iw8x
                    }
                    .disabled(state.running != nil || state.progress != nil)
                } else {
                    BigButton(title: "Open IW8x", symbol: "play.fill", primary: true) {
                        if firstLaunchNoticeSeen {
                            launchIW8xNow()
                        } else {
                            showLaunchNotice = true
                        }
                    }
                    .disabled(!crossArchReady || state.running != nil || state.progress != nil || state.loggingOutSteam)
                }

                BigButton(title: "Settings", symbol: "slider.horizontal.3", outlined: true) {
                    state.settingsGame = .iw8x
                }
                .help("Settings and patches")

                if state.running == .iw8x {
                    Button { state.stop() } label: { Label("Stop IW8x", systemImage: "stop.fill") }
                        .buttonStyle(.bordered).tint(.white)
                }
            }

            WrappingRow(spacing: 10, lineSpacing: 8) {
                let target = LaunchTarget(source: .client, gameId: "iw8x", modeId: "play")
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

                if let gameFolder = effectiveGameFolder {
                    Button("Show Game Folder") {
                        NSWorkspace.shared.open(gameFolder)
                    }
                }

                Button("Reinstall / Update IW8x.msi…") {
                    installMSI()
                }
                .disabled(!crossArchReady || state.running != nil || state.progress != nil)

                Button(linkedFolder == nil ? "Link Game Folder…" : "Change Folder…") {
                    state.chooseFolder(for: .iw8x)
                }
                .disabled(state.running != nil || state.progress != nil)

                Button("Show IW8x Folder") {
                    NSWorkspace.shared.open(iw8xInstallFolder)
                }
            }
        }
        .padding(18)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Label("About IW8x", systemImage: "globe")
                    .font(.headline)
                Text("IW8x is an online client and launcher for Modern Warfare (2019) that downloads and launches game_dx12_ship_replay.exe with its XInput9_1_0.dll client module. Siliconium never bundles IW8x.msi — select your downloaded IW8x.msi above and Siliconium automatically provides Microsoft Edge WebView2 Runtime, isolated CrossArch Wine 12 + Apple GPTK 4 configuration, and Modern Warfare (2019) Apple silicon fixes.")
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
                    Text(UserClientRequirement.iw8x.discordInfoText)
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
        }
    }
}

private struct IW8xFirstLaunchNoticeSheet: View {
    let onContinue: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.yellow)
                VStack(alignment: .leading, spacing: 2) {
                    Text("IW8x takes 2-4 minutes to launch")
                        .font(.system(size: 16, weight: .semibold))
                    Text("First-time launch notice")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("After you press Play inside the IW8x launcher, the game can take 2 to 4 minutes to appear, especially on the first run while Metal shaders compile.")
                    .font(.system(size: 12.5))
                    .fixedSize(horizontal: false, vertical: true)

                Text("The window may stay black or look frozen during this time, but it is still loading in the background. Please give it time and do not force-quit.")
                    .font(.system(size: 12.5, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.yellow.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.yellow.opacity(0.42), lineWidth: 1))

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Open IW8x", action: onContinue)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
