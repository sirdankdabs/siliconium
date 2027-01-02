import AppKit
import SwiftUI

/// Guided popup shown when a user clicks Play on Black Ops 6 (T10-Mod),
/// Modern Warfare (2019) (IW8-Mod / IW8x), or Black Ops 7 (Kronos Launcher)
/// without the required user-supplied client binary (`t10-mod.exe`, `iw8-mod.exe`,
/// `IW8x.msi`, or `KronosLauncher.exe`). Siliconium never bundles these third-party binaries.
struct MissingClientSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    let prompt: AppState.MissingClientPrompt

    @State private var detectedPath: String? = nil
    @State private var liveConflict: String? = nil
    @State private var importError: String? = nil
    @State private var checkedMissingNotice = false

    private var kind: UserClientRequirement { prompt.kind }

    private var activeConflict: String? {
        liveConflict ?? prompt.problemDetail
    }

    private var openableFolder: URL? {
        if let folder = prompt.gameFolder, FileManager.default.fileExists(atPath: folder.path) {
            return folder
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            header
            statusCard
            discordCard
            folderCard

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
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Dismiss import error")
                }
                .padding(10)
                .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.red.opacity(0.35), lineWidth: 1))
            }

            if checkedMissingNotice && detectedPath == nil {
                Label(kind.isMSI
                      ? "IW8x is still not installed. Choose Select & Install IW8x.msi… below to install it."
                      : "\(kind.filename) was still not found. Place it in your game folder or choose Import \(kind.filename)… below.",
                      systemImage: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            footer
        }
        .padding(22)
        .frame(width: 520)
        .onAppear {
            recheckClient(showNotFoundFeedback: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            recheckClient(showNotFoundFeedback: false)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            ElementTile(game: kind.game, size: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.sheetTitle)
                    .font(.system(size: 17, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(kind.sheetSubtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var statusCard: some View {
        if let found = detectedPath {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(kind.isMSI ? "IW8x installed — ready to open" : "\(kind.filename) detected — ready to play")
                        .font(.system(size: 13, weight: .semibold))
                    Text(found)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Color.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.green.opacity(0.40), lineWidth: 1))
        } else {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(kind.missingHeadline)
                            .font(.system(size: 13, weight: .semibold))
                        Text(kind.instructionsText)
                            .font(.system(size: 12))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let conflict = activeConflict, !conflict.isEmpty {
                    Text(conflict)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 22)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.40), lineWidth: 1))
        }
    }

    private var discordCard: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 15))
                .foregroundStyle(Color.accentColor)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.discordInfoText)
                    .font(.system(size: 12, weight: .medium))
                Link(UserClientRequirement.siliconiumDiscordURLString,
                     destination: UserClientRequirement.siliconiumDiscordURL)
                    .font(.system(size: 12, weight: .semibold))
            }
            Spacer(minLength: 8)
            Button("Siliconium Discord") {
                state.openDiscord()
            }
            .controlSize(.small)
        }
        .padding(11)
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(0.30), lineWidth: 1))
    }

    private var folderCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(kind.isMSI ? "Install \(kind.filename) into Siliconium’s CrossArch prefix" : "Place \(kind.filename) in your game folder")
                .font(.system(size: 12, weight: .semibold))
            if !kind.isMSI, let folder = openableFolder {
                HStack(spacing: 8) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(folder.path)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(folder.path)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            }
            Text(kind.sharedFolderNote)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button("Close") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Spacer()

            if detectedPath == nil {
                if kind == .iw8x {
                    Button("Try Again") {
                        if recheckClient(showNotFoundFeedback: true) {
                            launchNow()
                        }
                    }
                    .buttonStyle(.bordered)

                    Button {
                        importError = nil
                        checkedMissingNotice = false
                        switch state.promptInstallIW8xMSI() {
                        case .success:
                            dismiss()
                        case .failure(let err):
                            let msg = err.localizedDescription
                            if !msg.isEmpty { importError = msg }
                        }
                    } label: {
                        Label("Select & Install IW8x.msi…", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.borderedProminent)
                    .help("Select your downloaded IW8x.msi installer to set up WebView2 and IW8x")
                } else {
                    Button {
                        importError = nil
                        checkedMissingNotice = false
                        switch state.promptImportUserClient(for: kind, into: openableFolder) {
                        case .success:
                            recheckClient(showNotFoundFeedback: false)
                        case .failure(let err):
                            let msg = err.localizedDescription
                            if !msg.isEmpty { importError = msg }
                        }
                    } label: {
                        Label("Import \(kind.filename)…", systemImage: "square.and.arrow.down")
                    }
                    .help("Copy your downloaded \(kind.filename) directly into the game folder")

                    Button("Try Again") {
                        if recheckClient(showNotFoundFeedback: true) {
                            launchNow()
                        }
                    }
                    .buttonStyle(.bordered)

                    if let folder = openableFolder {
                        Button {
                            NSWorkspace.shared.open(folder)
                        } label: {
                            Label("Open Game Folder", systemImage: "folder.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .help("Open your \(kind.gameTitle) folder in Finder")
                    }
                }
            } else {
                Button {
                    launchNow()
                } label: {
                    Label(kind == .iw8x ? "Open IW8x" : "Play \(kind.gameTitle)", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    @discardableResult
    private func recheckClient(showNotFoundFeedback: Bool) -> Bool {
        let found = state.resolvedUserClientPath(for: kind, in: openableFolder)
        let conflict = state.userClientConflictDetail(for: kind, in: openableFolder)
        let previouslyDetected = detectedPath != nil
        detectedPath = found
        liveConflict = conflict
        if found != nil {
            checkedMissingNotice = false
            importError = nil
            if !previouslyDetected {
                state.refreshAfterClientImport(kind)
            }
            return true
        }
        if showNotFoundFeedback {
            checkedMissingNotice = true
        }
        return false
    }

    private func launchNow() {
        let retry = prompt.onRetry
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            retry()
        }
    }
}
