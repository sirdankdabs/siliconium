import AppKit
import CoreImage.CIFilterBuiltins
import CryptoKit
import Darwin
import SwiftUI

/// Native macOS sheet for downloading the official 32-bit Modern Warfare 3
/// Dedicated Server files from Steam (Depots 42682 and 42683) for Plutonium IW5.
struct MW3DownloadSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var installDir: String = ""
    @State private var revalidate: Bool = false
    @State private var authCodeInput: String = ""
    @State private var didInitFields: Bool = false
    @State private var stageSummary: StageSpaceSummary = .fresh
    @State private var cachedDestinationProblem: String? = nil
    @State private var cachedFreeSpaceBytes: Int64? = nil
    @State private var cachedInstallDirExists: Bool = false
    @State private var isInspectingStage: Bool = false
    @State private var stageInspectTask: Task<Void, Never>? = nil
    @State private var stageInspectGen: UInt64 = 0

    nonisolated private static let depot1ID = "42682"
    nonisolated private static let depot1Manifest = "2661317971072643596"
    nonisolated private static let depot1Bytes: Int64 = 8_458_000_000
    nonisolated private static let depot2ID = "42683"
    nonisolated private static let depot2Manifest = "1595601894688570808"
    nonisolated private static let depot2Bytes: Int64 = 7_784_000_000
    nonisolated private static let maxHeadroomBytes: Int64 = 2 * 1024 * 1024 * 1024 // 2 GiB cap
    nonisolated private static let minHeadroomBytes: Int64 = 256 * 1024 * 1024      // 256 MiB floor
    nonisolated private static let stageDirName = ".siliconium-mw3-stage"
    nonisolated private static let stageOwnerFile = ".siliconium-mw3-owner"
    nonisolated private static let stateFile = ".siliconium-iw5-depots.json"
    nonisolated private static let mergeJournalFile = ".siliconium-mw3-merge-journal.json"
    nonisolated private static let rollbackDirName = ".rollback"

    struct StageSpaceSummary: Equatable, Sendable {
        var hasOwnedStage: Bool
        var completedDepots: Int
        var lastVerifyFailed: Bool
        var stagedAllocatedBytes: Int64
        var reusablePendingBytes: Int64
        var requiredFreeBytes: Int64

        var isResumable: Bool {
            hasOwnedStage && (completedDepots > 0 || stagedAllocatedBytes > 0 || lastVerifyFailed)
        }

        var isFullyStagedRetry: Bool {
            hasOwnedStage && completedDepots == 2 && !lastVerifyFailed
        }

        static var fresh: StageSpaceSummary {
            let gross = MW3DownloadSheet.depot1Bytes + MW3DownloadSheet.depot2Bytes
            let req = MW3DownloadSheet.incrementalRequiredBytes(grossPending: gross, reusableStaged: 0)
            return StageSpaceSummary(
                hasOwnedStage: false,
                completedDepots: 0,
                lastVerifyFailed: false,
                stagedAllocatedBytes: 0,
                reusablePendingBytes: 0,
                requiredFreeBytes: req
            )
        }
    }

    private var status: AppState.MW3Status { state.mw3Status }
    private var isDownloading: Bool { state.mw3Download != nil || state.mw3DownloadCancelling }
    private var isCancelling: Bool { state.mw3DownloadCancelling }
    private var isResuming: Bool {
        if stageSummary.isResumable && !revalidate {
            return true
        }
        return status.completedDepots > 0 && !status.resumableDir.isEmpty && installDir == status.resumableDir && !revalidate
    }
    private var hasExistingBrokenIW5: Bool {
        state.folder(for: .iw5) != nil && !state.iw5Usable
    }
    private var canOfferRevalidate: Bool {
        state.iw5Usable || hasExistingBrokenIW5 || cachedInstallDirExists
    }
    private var destinationProblem: String? {
        cachedDestinationProblem
    }
    private var availableSpaceBytes: Int64? {
        cachedFreeSpaceBytes
    }
    private var requiredSpaceBytes: Int64 {
        stageSummary.requiredFreeBytes
    }
    private var hasLowSpace: Bool {
        guard let avail = availableSpaceBytes else { return false }
        return avail < requiredSpaceBytes
    }
    private var canStart: Bool {
        !isDownloading &&
        !isCancelling &&
        !isInspectingStage &&
        !state.loggingOutSteam &&
        !installDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        destinationProblem == nil &&
        state.running == nil &&
        state.progress == nil &&
        !hasLowSpace
    }
    private var primaryButtonTitle: String {
        if stageSummary.isFullyStagedRetry && !revalidate { return "Finish Verification & Install" }
        if isResuming { return "Resume Download" }
        if revalidate && hasExistingBrokenIW5 { return "Verify & Repair" }
        if revalidate { return "Verify & Download" }
        if hasExistingBrokenIW5 { return "Download / Repair Game Files" }
        return "Download Game Files"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            ScrollView {
                if let dl = state.mw3Download {
                    activeDownloadView(dl)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        if let err = state.mw3DownloadError {
                            errorBanner(err)
                        }
                        destinationSection
                        steamSignInSection
                    }
                    .padding(.vertical, 2)
                }
            }
            .id(isDownloading)

            Divider()
            footer
        }
        .padding(22)
        .frame(width: 560, height: isDownloading ? 460 : 450)
        .onAppear {
            state.refreshMW3Status()
            state.refreshSteamStorage()
            syncInitialFields()
            refreshStageSummary(autoInitRevalidate: !didInitFields && (!status.defaultDir.isEmpty || !status.resumableDir.isEmpty))
        }
        .onDisappear {
            stageInspectTask?.cancel()
            stageInspectTask = nil
            isInspectingStage = false
        }
        .onChange(of: state.mw3Status) { _, _ in
            syncInitialFields()
            refreshStageSummary(autoInitRevalidate: !didInitFields && (!status.defaultDir.isEmpty || !status.resumableDir.isEmpty))
        }
        .onChange(of: installDir) { _, _ in
            refreshStageSummary()
        }
        .onChange(of: revalidate) { _, _ in
            refreshStageSummary()
        }
    }

    private func refreshStageSummary(autoInitRevalidate: Bool = false) {
        stageInspectTask?.cancel()
        stageInspectGen &+= 1
        let gen = stageInspectGen
        let targetDir = installDir
        let targetRevalidate = revalidate
        let shouldCheckAutoReval = autoInitRevalidate && !didInitFields
        isInspectingStage = true
        stageInspectTask = Task.detached(priority: .userInitiated) {
            let problem = Self.destinationValidationProblem(for: targetDir)
            let freeBytes = Self.freeSpaceBytes(for: targetDir)
            let dirExists = !targetDir.isEmpty && FileManager.default.fileExists(atPath: targetDir)
            let summary = Self.inspectStageSpace(
                for: targetDir,
                revalidate: shouldCheckAutoReval ? false : targetRevalidate
            )
            await MainActor.run {
                guard !Task.isCancelled, self.stageInspectGen == gen, self.installDir == targetDir else { return }
                self.cachedDestinationProblem = problem
                self.cachedFreeSpaceBytes = freeBytes
                self.cachedInstallDirExists = dirExists
                if shouldCheckAutoReval && !self.didInitFields {
                    self.didInitFields = true
                    if (self.state.iw5Usable || self.hasExistingBrokenIW5) && !summary.isResumable && !self.revalidate {
                        self.revalidate = true
                        return
                    }
                }
                self.stageSummary = summary
                self.isInspectingStage = false
            }
        }
    }

    private func syncInitialFields() {
        if installDir.isEmpty {
            if !status.resumableDir.isEmpty {
                installDir = status.resumableDir
            } else if let existing = state.folder(for: .iw5),
                      Self.destinationValidationProblem(for: existing.path) == nil {
                installDir = existing.path
            } else if !status.defaultDir.isEmpty {
                installDir = status.defaultDir
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            ElementTile(game: .iw5, size: 42).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Modern Warfare 3")
                    .font(.system(size: 16, weight: .bold))
                Text("Official 32-bit Dedicated Server files from Steam (2 depots, ~15 GB).")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private func errorBanner(_ msg: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .padding(.top, 1)
            Text(msg)
                .font(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button { state.mw3DownloadError = nil } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Dismiss download error")
            .help("Dismiss download error")
        }
        .padding(10)
        .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.red.opacity(0.35), lineWidth: 1))
    }

    // MARK: Destination

    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Destination folder")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if let avail = availableSpaceBytes {
                    let freeText = ByteCountFormatter.string(fromByteCount: avail, countStyle: .file)
                    let needText = ByteCountFormatter.string(fromByteCount: requiredSpaceBytes, countStyle: .file)
                    HStack(spacing: 4) {
                        Image(systemName: hasLowSpace ? "exclamationmark.triangle.fill" : "internaldrive")
                            .font(.system(size: 10))
                        Text(hasLowSpace ? "\(freeText) free (need \(needText))" : "\(freeText) free")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                    }
                    .foregroundStyle(hasLowSpace ? .orange : .secondary)
                }
            }

            HStack(spacing: 8) {
                Text(installDir.isEmpty ? "Choose a destination folder…" : installDir)
                    .font(.system(size: 11.5))
                    .foregroundStyle(installDir.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                    .help(installDir.isEmpty ? "Choose a destination folder" : installDir)
                Button("Browse…") { chooseInstallFolder() }
                    .controlSize(.small)
                    .accessibilityLabel("Browse destination folder")
            }

            let driveTargets = quickDestinationTargets()
            if !driveTargets.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(driveTargets, id: \.path) { item in
                            let active = installDir == item.path
                            Button {
                                installDir = item.path
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: item.symbol).font(.system(size: 9.5))
                                    Text(item.free.isEmpty ? item.label : "\(item.label) (\(item.free) free)")
                                        .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                                }
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(active ? Color.accentColor.opacity(0.20) : Color.primary.opacity(0.06), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help(item.path)
                            .accessibilityAddTraits(active ? .isSelected : [])
                        }
                    }
                }
            }

            if let destErr = destinationProblem {
                Label(destErr, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if stageSummary.isFullyStagedRetry && !revalidate {
                Label("Both depots are already staged. Starting will verify and finish installing.", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.green)
            } else if stageSummary.hasOwnedStage && stageSummary.completedDepots == 1 && !revalidate {
                Label("Depot 1 of 2 is already staged. Starting will resume with Depot 2.", systemImage: "arrow.clockwise.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.green)
            } else if stageSummary.hasOwnedStage && stageSummary.stagedAllocatedBytes > 0 {
                let stagedText = ByteCountFormatter.string(fromByteCount: stageSummary.stagedAllocatedBytes, countStyle: .file)
                Label("Resumable staged files (\(stagedText)) found. Only remaining data will be downloaded.", systemImage: "arrow.clockwise.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.green)
            } else if isResuming {
                Label("Depot 1 of 2 is already staged. Starting will resume with Depot 2.", systemImage: "arrow.clockwise.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.green)
            } else {
                Text("Files download into a private staging folder and merge after 32-bit verification, leaving unrelated files untouched.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(11)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private func quickDestinationTargets() -> [(label: String, path: String, free: String, symbol: String)] {
        var items: [(String, String, String, String)] = []
        if !status.defaultDir.isEmpty {
            let freeStr = Self.freeSpaceBytes(for: status.defaultDir)
                .map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
            items.append(("Siliconium Games", status.defaultDir, freeStr, "internaldrive"))
        }
        for drv in state.externalDrives {
            let target = URL(fileURLWithPath: drv.mountPoint)
                .appendingPathComponent("Call of Duty Modern Warfare 3").path
            items.append((drv.name, target, drv.freeSpaceText, "externaldrive.fill"))
        }
        return items
    }

    private func chooseInstallFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Download Here"
        panel.message = "Choose where to save Modern Warfare 3 (~15 GB, outside Steam's steamapps/common folder)."
        if !installDir.isEmpty {
            let parent = URL(fileURLWithPath: installDir).deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: parent.path) {
                panel.directoryURL = parent
            }
        }
        if panel.runModal() == .OK, let url = panel.url {
            let name = url.lastPathComponent
            if name.localizedCaseInsensitiveContains("modern warfare 3") || name.localizedCaseInsensitiveContains("mw3") || name.localizedCaseInsensitiveContains("iw5") {
                installDir = url.path
            } else {
                installDir = url.appendingPathComponent("Call of Duty Modern Warfare 3").path
            }
        }
    }

    // MARK: Steam Sign-In Section

    private var steamSignInSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "qrcode")
                    .foregroundStyle(Color.accentColor)
                Text("Signs in once with the Steam mobile app QR code to download both 32-bit depots. Your Steam account name is never passed in process arguments or written to logs.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }

            if canOfferRevalidate {
                Toggle("Re-verify and repair existing files", isOn: $revalidate)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(11)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: Active Download View

    private func activeDownloadView(_ dl: AppState.MW3DownloadProgress) -> some View {
        let overallPct = dl.displayOverallPercent
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(activeTitle(dl))
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    if dl.stage == "downloading" && dl.depotIndex > 0 {
                        Text(overallPct > 0
                             ? String(format: "Depot %d of %d · %.1f%%", dl.depotIndex, dl.depotTotal, overallPct)
                             : "Depot \(dl.depotIndex) of \(dl.depotTotal)")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                if dl.stage == "downloading" && overallPct > 0 {
                    ProgressView(value: overallPct, total: 100)
                        .progressViewStyle(.linear)
                        .accessibilityLabel("Download progress")
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .accessibilityLabel(dl.stageMessage)
                }

                // 2-depot progress bar segments
                HStack(spacing: 6) {
                    depotPill(index: 1, title: "1. Base Content (~7.9 GB)", dl: dl)
                    depotPill(index: 2, title: "2. English Files (~7.3 GB)", dl: dl)
                }
                .padding(.top, 2)

                HStack(spacing: 8) {
                    Text(dl.currentFile.isEmpty ? dl.stageMessage : dl.currentFile)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    if let stats = dl.liveStatsText {
                        Text(stats)
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(dl.phase == "downloading" ? Color.green : Color.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))

            if let prompt = state.mw3AuthPrompt {
                authPromptCard(prompt)
            } else if dl.stage == "waiting_signin" {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.regular)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Sign in to Steam")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Sign in to Steam and tick Remember me. Siliconium will close Steam and start downloading automatically.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Button("Open Steam Again") { state.openSteamLibrary() }
                        .controlSize(.small)
                        .disabled(!state.canOpenSteam)
                }
                .padding(12)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 1))
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("You can close this window and keep downloading in the background.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }
        }
    }

    private func activeTitle(_ dl: AppState.MW3DownloadProgress) -> String {
        if dl.stage == "cancelling" || isCancelling { return "Cancelling download" }
        if state.mw3AuthPrompt != nil { return "Waiting for Steam sign-in" }
        switch dl.stage {
        case "waiting_signin": return "Waiting for Steam sign-in"
        case "installing_steam": return "Installing Steam for Windows"
        case "closing_steam": return "Closing Steam"
        case "verifying": return "Verifying Modern Warfare 3 files"
        case "downloading":
            if !dl.depotLabel.isEmpty { return dl.depotLabel }
            return "Downloading Modern Warfare 3"
        default:
            return "Preparing download"
        }
    }

    private func depotPill(index: Int, title: String, dl: AppState.MW3DownloadProgress) -> some View {
        let done = dl.stage == "verifying" || dl.stage == "done" || (dl.depotIndex > index)
        let active = dl.stage == "downloading" && dl.depotIndex == index
        let barColor: Color = done ? .green : (active ? Color.accentColor : Color.primary.opacity(0.14))
        return VStack(alignment: .leading, spacing: 3) {
            RoundedRectangle(cornerRadius: 2.5)
                .fill(barColor)
                .frame(height: 4)
            HStack(spacing: 4) {
                if done {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.green)
                }
                Text(title)
                    .font(.system(size: 10, weight: active ? .semibold : .regular))
                    .foregroundStyle(done ? .primary : (active ? .primary : .secondary))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func authPromptCard(_ prompt: AppState.MW3AuthPrompt) -> some View {
        switch prompt {
        case let .qr(width, height, bits):
            HStack(spacing: 16) {
                BO7QRCodeView(width: width, height: height, bits: bits)
                    .frame(width: 176, height: 176)
                    .accessibilityLabel("Steam sign-in QR code")
                    .padding(10)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                qrInstructions
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1))

        case let .qrURL(url):
            HStack(spacing: 16) {
                MW3URLQRCodeView(url: url)
                    .frame(width: 176, height: 176)
                    .accessibilityLabel("Steam sign-in QR code")
                    .padding(10)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                qrInstructions
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1))

        case let .mobileApproval(msg):
            HStack(spacing: 12) {
                ProgressView().controlSize(.regular)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Steam Guard Mobile Confirmation")
                        .font(.system(size: 13, weight: .semibold))
                    Text(msg)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))

        case let .code(msg):
            VStack(alignment: .leading, spacing: 8) {
                Label("Steam Guard Code Required", systemImage: "lock.shield.fill")
                    .font(.system(size: 13, weight: .semibold))
                Text(msg)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TextField("Enter 5-character code", text: $authCodeInput)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { sendAuthInput() }
                    Button("Submit") { sendAuthInput() }
                        .buttonStyle(.borderedProminent)
                        .disabled(authCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(12)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))

        case let .password(msg):
            VStack(alignment: .leading, spacing: 8) {
                Label("Steam Password Required", systemImage: "key.fill")
                    .font(.system(size: 13, weight: .semibold))
                Text(msg)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    SecureField("Enter Steam password", text: $authCodeInput)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { sendAuthInput() }
                    Button("Submit") { sendAuthInput() }
                        .buttonStyle(.borderedProminent)
                        .disabled(authCodeInput.isEmpty)
                }
            }
            .padding(12)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var qrInstructions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Scan with Steam", systemImage: "qrcode.viewfinder")
                .font(.system(size: 14, weight: .bold))
            Text("Open the Steam app on your phone, tap the shield icon and scan this code. Tap Sign In to start downloading.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sendAuthInput() {
        let code = authCodeInput
        guard !code.isEmpty else { return }
        authCodeInput = ""
        state.submitMW3AuthInput(code)
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            if isDownloading {
                Button(isCancelling ? "Cancelling…" : "Cancel Download", role: .destructive) {
                    state.cancelMW3Download()
                }
                .disabled(isCancelling)
                Spacer()
                Button("Hide and Keep Downloading") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isCancelling)
            } else {
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    state.startMW3Download(installDir: installDir, useQR: true, revalidate: revalidate)
                } label: {
                    Label(primaryButtonTitle, systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canStart)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Destination Validation & Disk Space Helpers

    nonisolated static func incrementalRequiredBytes(grossPending: Int64, reusableStaged: Int64) -> Int64 {
        let clampedPending = max(0, grossPending)
        let clampedReusable = min(clampedPending, max(0, reusableStaged))
        let remainingNet = max(0, clampedPending - clampedReusable)
        let headroom = min(maxHeadroomBytes, max(minHeadroomBytes, remainingNet / 16))
        return remainingNet + headroom
    }

    nonisolated private static func isStageTempFilename(_ name: String) -> Bool {
        name.hasPrefix(".sil-") || name.hasSuffix(".tmp") || name.hasSuffix(".part")
    }

    nonisolated private static func isMacOSMetadataFile(_ path: String, name: String, expectedUID: uid_t) -> Bool {
        let isDSStore = name == ".DS_Store"
        let isAppleDouble = name.hasPrefix("._") && name.count > 2
        guard isDSStore || isAppleDouble else { return false }
        var st = stat()
        guard lstat(path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == expectedUID else {
            return false
        }
        if isDSStore { return true }
        let fileSize = Int64(st.st_size)
        guard fileSize >= 4 && fileSize <= 2 * 1024 * 1024 else { return false }
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var magic: [UInt8] = [0, 0, 0, 0]
        let n = read(fd, &magic, 4)
        return n == 4 && magic[0] == 0x00 && magic[1] == 0x05 && magic[2] == 0x16 && magic[3] == 0x07
    }

    nonisolated private static func isOwnedRegularFile(_ path: String, expectedUID: uid_t) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG && st.st_uid == expectedUID
    }

    nonisolated private static func allocatedFileBytes(_ path: String, expectedUID: uid_t) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        guard (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == expectedUID else { return 0 }
        let fileSize = Int64(max(0, st.st_size))
        if fileSize <= 0 {
            return 0
        }
        let alloc = Int64(max(0, st.st_blocks)) * 512
        return alloc > 0 ? min(fileSize, alloc) : 0
    }

    nonisolated private static func readVarint(_ data: Data, _ pos: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while pos < data.count {
            let b = data[pos]
            pos += 1
            result |= UInt64(b & 0x7F) << shift
            if (b & 0x80) == 0 {
                return result
            }
            shift += 7
            if shift > 63 { return nil }
        }
        return nil
    }

    nonisolated private static func skipProtoField(_ data: Data, _ pos: inout Int, wireType: UInt64) -> Bool {
        switch wireType {
        case 0:
            return readVarint(data, &pos) != nil
        case 1:
            guard pos + 8 <= data.count else { return false }
            pos += 8
            return true
        case 2:
            guard let ln = readVarint(data, &pos), ln <= UInt64(data.count - pos) else { return false }
            pos += Int(ln)
            return true
        case 5:
            guard pos + 4 <= data.count else { return false }
            pos += 4
            return true
        default:
            return false
        }
    }

    nonisolated private static func normalizeManifestRelPath(_ raw: String) -> String? {
        var rel = raw.replacingOccurrences(of: "\\", with: "/").trimmingCharacters(in: .whitespacesAndNewlines)
        while rel.hasPrefix("./") {
            rel.removeFirst(2)
        }
        guard !rel.isEmpty, !rel.hasPrefix("/"), !rel.contains("\0") else { return nil }
        let parts = rel.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return parts.joined(separator: "/")
    }

    nonisolated private static func parseManifestFiles(
        manifestPath: String,
        expectedDepotID: String,
        expectedManifestID: String,
        expectedUID: uid_t
    ) -> [(rel: String, size: Int64)]? {
        guard isOwnedRegularFile(manifestPath, expectedUID: expectedUID),
              isOwnedRegularFile(manifestPath + ".sha", expectedUID: expectedUID),
              let data = try? Data(contentsOf: URL(fileURLWithPath: manifestPath)),
              !data.isEmpty,
              let shaData = try? Data(contentsOf: URL(fileURLWithPath: manifestPath + ".sha")),
              shaData.count == 20 else {
            return nil
        }
        let digest = Data(Insecure.SHA1.hash(data: data))
        guard digest == shaData else { return nil }

        func readLE32(_ offset: Int) -> UInt32 {
            UInt32(data[offset])
                | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16)
                | (UInt32(data[offset + 3]) << 24)
        }

        var pos = 0
        let n = data.count
        var payloadSlice: Data?
        var metaSlice: Data?
        var sawSig = false
        var sawEOF = false

        while pos + 4 <= n {
            let magic = readLE32(pos)
            pos += 4
            if magic == 0x32C415AB {
                sawEOF = true
                break
            }
            guard pos + 4 <= n else { return nil }
            let ln = Int(readLE32(pos))
            pos += 4
            guard ln >= 0, pos + ln <= n else { return nil }
            let chunk = Data(data[pos ..< (pos + ln)])
            pos += ln
            switch magic {
            case 0x71F617D0:
                guard payloadSlice == nil else { return nil }
                payloadSlice = chunk
            case 0x1F4812BE:
                guard metaSlice == nil else { return nil }
                metaSlice = chunk
            case 0x1B81B817:
                guard !sawSig else { return nil }
                sawSig = true
            default:
                return nil
            }
        }
        guard let payload = payloadSlice, let meta = metaSlice, sawSig, sawEOF, pos == n else {
            return nil
        }

        var mpos = 0
        var depotID: UInt64 = 0
        var manifestGID: UInt64 = 0
        var filenamesEncrypted: UInt64 = 0
        while mpos < meta.count {
            guard let tag = readVarint(meta, &mpos) else { return nil }
            let fnum = tag >> 3
            let wtype = tag & 7
            if wtype == 0 {
                guard let val = readVarint(meta, &mpos) else { return nil }
                if fnum == 1 { depotID = val }
                else if fnum == 2 { manifestGID = val }
                else if fnum == 4 { filenamesEncrypted = val }
            } else if !skipProtoField(meta, &mpos, wireType: wtype) {
                return nil
            }
        }
        guard filenamesEncrypted == 0,
              String(depotID) == expectedDepotID,
              String(manifestGID) == expectedManifestID else {
            return nil
        }

        var files: [(rel: String, size: Int64)] = []
        var ppos = 0
        while ppos < payload.count {
            guard let tag = readVarint(payload, &ppos) else { return nil }
            let fnum = tag >> 3
            let wtype = tag & 7
            if fnum == 1 && wtype == 2 {
                guard let ln = readVarint(payload, &ppos), ln <= UInt64(payload.count - ppos) else { return nil }
                let entryData = Data(payload[ppos ..< (ppos + Int(ln))])
                ppos += Int(ln)
                var epos = 0
                var fname = ""
                var fsize: UInt64 = 0
                var fflags: UInt64 = 0
                while epos < entryData.count {
                    guard let etag = readVarint(entryData, &epos) else { return nil }
                    let efnum = etag >> 3
                    let ewtype = etag & 7
                    if efnum == 1 && ewtype == 2 {
                        guard let fln = readVarint(entryData, &epos), fln <= UInt64(entryData.count - epos) else { return nil }
                        guard let decoded = String(data: entryData[epos ..< (epos + Int(fln))], encoding: .utf8) else { return nil }
                        fname = decoded
                        epos += Int(fln)
                    } else if efnum == 2 && ewtype == 0 {
                        guard let v = readVarint(entryData, &epos) else { return nil }
                        fsize = v
                    } else if efnum == 3 && ewtype == 0 {
                        guard let v = readVarint(entryData, &epos) else { return nil }
                        fflags = v
                    } else if !skipProtoField(entryData, &epos, wireType: ewtype) {
                        return nil
                    }
                }
                if (fflags & (0x40 | 0x200)) != 0 {
                    continue
                }
                guard let rel = normalizeManifestRelPath(fname) else { return nil }
                files.append((rel: rel, size: Int64(min(fsize, UInt64(Int64.max)))))
            } else if !skipProtoField(payload, &ppos, wireType: wtype) {
                return nil
            }
        }
        return files.isEmpty ? nil : files
    }

    nonisolated private static func volumeLacksHardlinks(at path: String) -> Bool {
        var url = URL(fileURLWithPath: path)
        let fm = FileManager.default
        while !fm.fileExists(atPath: url.path) {
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        var sfs = statfs()
        guard statfs(url.path, &sfs) == 0 else { return false }
        let fsName = withUnsafePointer(to: &sfs.f_fstypename) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) {
                String(cString: $0).lowercased()
            }
        }
        return fsName == "exfat" || fsName == "msdos" || fsName == "fat32" || fsName == "smbfs"
    }

    nonisolated private static func copyRollbackReserveBytes(
        installURL: URL,
        manifestRelPaths: [String]
    ) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: installURL.path), volumeLacksHardlinks(at: installURL.path) else {
            return 0
        }
        let maxCap = depot1Bytes + depot2Bytes
        var total: Int64 = 0
        if !manifestRelPaths.isEmpty {
            for rel in manifestRelPaths {
                let p = installURL.appendingPathComponent(rel).path
                var st = stat()
                if lstat(p, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0 {
                    total += Int64(st.st_size)
                }
            }
        } else {
            let myUID = getuid()
            var stack: [(URL, Bool)] = [(installURL, true)]
            while let (cur, isRoot) = stack.popLast() {
                guard let names = try? fm.contentsOfDirectory(atPath: cur.path) else { continue }
                for name in names {
                    if isRoot && name == stageDirName { continue }
                    let child = cur.appendingPathComponent(name)
                    var st = stat()
                    guard lstat(child.path, &st) == 0 else { continue }
                    let ft = st.st_mode & S_IFMT
                    if ft == S_IFLNK { continue }
                    if ft == S_IFDIR {
                        stack.append((child, false))
                    } else if ft == S_IFREG && st.st_size > 0 {
                        if isMacOSMetadataFile(child.path, name: name, expectedUID: myUID) { continue }
                        total += Int64(st.st_size)
                    }
                }
            }
        }
        return min(maxCap, total)
    }

    nonisolated static func inspectStageSpace(for installPath: String, revalidate: Bool) -> StageSpaceSummary {
        let trimmed = installPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .fresh }

        let installURL = URL(fileURLWithPath: trimmed)
        let stageURL = installURL.appendingPathComponent(stageDirName)
        guard !hasSymlinkAncestor(stageURL.path) else { return .fresh }
        let myUID = getuid()
        var stDir = stat()
        guard lstat(stageURL.path, &stDir) == 0,
              (stDir.st_mode & S_IFMT) == S_IFDIR,
              stDir.st_uid == myUID else {
            return .fresh
        }
        let ownerPath = stageURL.appendingPathComponent(stageOwnerFile).path
        guard isOwnedRegularFile(ownerPath, expectedUID: myUID),
              let ownerRaw = try? Data(contentsOf: URL(fileURLWithPath: ownerPath)),
              let ownerObj = try? JSONSerialization.jsonObject(with: ownerRaw) as? [String: Any],
              ownerObj["owner"] as? String == "siliconium-mw3-stage",
              (ownerObj["uid"] as? NSNumber)?.uint32Value == myUID,
              let recordedInstall = ownerObj["install_dir"] as? String,
              !recordedInstall.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .fresh
        }
        let recordedReal = URL(fileURLWithPath: recordedInstall).resolvingSymlinksInPath().path
        let stageParentReal = stageURL.deletingLastPathComponent().resolvingSymlinksInPath().path
        guard recordedReal == stageParentReal else {
            return .fresh
        }

        // Parse .siliconium-iw5-depots.json if present (matches mw3-depot.py load_state).
        var doneDepots: [String: String] = [:]
        var inProgress: Set<String> = []
        var lastVerifyFailed = false

        let stateURL = stageURL.appendingPathComponent(stateFile)
        if isOwnedRegularFile(stateURL.path, expectedUID: myUID),
           let raw = try? Data(contentsOf: stateURL),
           let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
            if let dm = obj["depots"] as? [String: String] {
                doneDepots = dm
            }
            if let ip = obj["in_progress"] as? [String] {
                inProgress = Set(ip)
            }
            if let lvf = obj["last_verify_failed"] as? Bool {
                lastVerifyFailed = lvf
            }
        }

        let manifestDir = stageURL.appendingPathComponent(".DepotDownloader")
        let fm = FileManager.default
        let depots: [(id: String, manifest: String, est: Int64)] = [
            (depot1ID, depot1Manifest, depot1Bytes),
            (depot2ID, depot2Manifest, depot2Bytes),
        ]

        // Parse available pinned manifests and verify actual staged files for completed depots
        // so Swift matches Python's build_download_queue() & compute_staged_reusable_bytes().
        var parsedManifests: [String: [(rel: String, size: Int64)]] = [:]
        for dep in depots {
            let manPath = manifestDir.appendingPathComponent("\(dep.id)_\(dep.manifest).manifest").path
            if let entries = parseManifestFiles(
                manifestPath: manPath,
                expectedDepotID: dep.id,
                expectedManifestID: dep.manifest,
                expectedUID: myUID
            ) {
                parsedManifests[dep.id] = entries
            }
        }

        var completedCount = 0
        var grossPending: Int64 = 0
        var pendingDepots: [(id: String, manifest: String, est: Int64)] = []
        var completedPaths: Set<String> = []

        for dep in depots {
            let stateClaimsDone = !revalidate &&
                !lastVerifyFailed &&
                !inProgress.contains(dep.id) &&
                doneDepots[dep.id] == dep.manifest

            var verifiedComplete = false
            if stateClaimsDone, let entries = parsedManifests[dep.id] {
                verifiedComplete = true
                for entry in entries {
                    let fpath = stageURL.appendingPathComponent(entry.rel).path
                    var fst = stat()
                    guard lstat(fpath, &fst) == 0,
                          (fst.st_mode & S_IFMT) == S_IFREG,
                          fst.st_uid == myUID,
                          Int64(fst.st_size) == entry.size,
                          (entry.size == 0 || fst.st_blocks > 0) else {
                        verifiedComplete = false
                        break
                    }
                }
            }

            if verifiedComplete, let entries = parsedManifests[dep.id] {
                completedCount += 1
                for entry in entries {
                    completedPaths.insert(entry.rel.lowercased())
                }
            } else {
                grossPending += dep.est
                pendingDepots.append(dep)
            }
        }

        var pendingManifestFiles: [String: (rel: String, size: Int64)] = [:]
        var allPendingHaveManifests = !pendingDepots.isEmpty
        for dep in pendingDepots {
            if let entries = parsedManifests[dep.id] {
                for entry in entries {
                    pendingManifestFiles[entry.rel.lowercased()] = entry
                }
            } else {
                allPendingHaveManifests = false
            }
        }

        // Sum total non-sparse, non-temp, owned regular staged files for resumability detection.
        var totalStagedAllocated: Int64 = 0
        var fallbackReusable: Int64 = 0
        let controlFiles: Set<String> = [stateFile, stageOwnerFile, mergeJournalFile]
        var stack: [(URL, String, Bool)] = [(stageURL, "", true)]
        while let (curURL, relRoot, isRoot) = stack.popLast() {
            guard let names = try? fm.contentsOfDirectory(atPath: curURL.path) else { continue }
            for name in names {
                if isRoot && (name == ".DepotDownloader" || name == rollbackDirName || controlFiles.contains(name)) {
                    continue
                }
                if isStageTempFilename(name) {
                    continue
                }
                let childURL = curURL.appendingPathComponent(name)
                var st = stat()
                guard lstat(childURL.path, &st) == 0 else { continue }
                let ftype = st.st_mode & S_IFMT
                if ftype == S_IFLNK || st.st_uid != myUID {
                    continue
                }
                let childRel = relRoot.isEmpty ? name : "\(relRoot)/\(name)"
                if ftype == S_IFDIR {
                    stack.append((childURL, childRel, false))
                } else if ftype == S_IFREG {
                    if isMacOSMetadataFile(childURL.path, name: name, expectedUID: myUID) {
                        continue
                    }
                    let alloc = allocatedFileBytes(childURL.path, expectedUID: myUID)
                    totalStagedAllocated += alloc
                    let lowRel = childRel.lowercased()
                    if completedPaths.contains(lowRel) && pendingManifestFiles[lowRel] == nil {
                        continue
                    }
                    if let expected = pendingManifestFiles[lowRel] {
                        fallbackReusable += min(expected.size, alloc)
                    } else {
                        fallbackReusable += alloc
                    }
                }
            }
        }

        let reusableForPending: Int64
        if grossPending == 0 {
            reusableForPending = 0
        } else if allPendingHaveManifests && !pendingManifestFiles.isEmpty {
            var exactReusable: Int64 = 0
            for (_, entry) in pendingManifestFiles {
                let alloc = allocatedFileBytes(stageURL.appendingPathComponent(entry.rel).path, expectedUID: myUID)
                exactReusable += min(entry.size, alloc)
            }
            reusableForPending = min(grossPending, exactReusable)
        } else {
            reusableForPending = min(grossPending, fallbackReusable)
        }

        var allManifestRels: [String] = []
        for dep in depots {
            if let entries = parsedManifests[dep.id] {
                allManifestRels.append(contentsOf: entries.map(\.rel))
            }
        }
        let copyRollback = copyRollbackReserveBytes(installURL: installURL, manifestRelPaths: allManifestRels)
        let required = incrementalRequiredBytes(grossPending: grossPending, reusableStaged: reusableForPending) + copyRollback
        return StageSpaceSummary(
            hasOwnedStage: true,
            completedDepots: completedCount,
            lastVerifyFailed: lastVerifyFailed,
            stagedAllocatedBytes: totalStagedAllocated,
            reusablePendingBytes: reusableForPending,
            requiredFreeBytes: required
        )
    }

    nonisolated private static func isMacOSRootSymlink(_ path: String) -> Bool {
        guard path == "/var" || path == "/tmp" else { return false }
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return false }
        return (path == "/var" && (target == "private/var" || target == "/private/var")) ||
               (path == "/tmp" && (target == "private/tmp" || target == "/private/tmp"))
    }

    nonisolated private static func hasSymlinkAncestor(_ path: String) -> Bool {
        let absPath = URL(fileURLWithPath: path).standardizedFileURL.path
        var cur = ""
        for comp in absPath.split(separator: "/") {
            cur += "/" + comp
            var st = stat()
            if lstat(cur, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK && !isMacOSRootSymlink(cur) {
                return true
            }
        }
        return false
    }

    nonisolated private static func destinationValidationProblem(for path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let rawURL = URL(fileURLWithPath: trimmed).standardizedFileURL
        var rawSt = stat()
        if lstat(rawURL.path, &rawSt) == 0 && (rawSt.st_mode & S_IFMT) == S_IFLNK {
            return "Destination folder cannot be a symbolic link. Choose a real folder."
        }
        if hasSymlinkAncestor(rawURL.path) {
            return "Destination folder cannot reside under a symbolic link. Choose a real folder."
        }
        let url = rawURL.resolvingSymlinksInPath()
        let low = url.path.lowercased()
        if low == "/" {
            return "Choose a dedicated subfolder, not the root directory."
        }
        if low.contains("/steamapps/common/") || low.hasSuffix("/steamapps/common") {
            return "Choose a folder outside Steam's steamapps/common directory so Steam cannot overwrite these 32-bit files."
        }
        let forbiddenPrefixes = ["/system", "/library", "/applications", "/usr", "/bin", "/sbin", "/etc", "/private/etc", "/dev"]
        for pref in forbiddenPrefixes {
            if low == pref || low.hasPrefix(pref + "/") {
                return "Choose a user or external drive folder outside macOS system directories."
            }
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            for x64 in ["bink2w64.dll", "steam_api64.dll", "iw5mp_server.exe"] {
                if fm.fileExists(atPath: url.appendingPathComponent(x64).path) {
                    return "That folder contains Steam's 64-bit Modern Warfare 3 (\(x64)). Choose a separate folder."
                }
            }
        }
        return nil
    }

    nonisolated private static func freeSpaceBytes(for path: String) -> Int64? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var url = URL(fileURLWithPath: trimmed)
        let fm = FileManager.default
        while !fm.fileExists(atPath: url.path) {
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        if let vals = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
            if let imp = vals.volumeAvailableCapacityForImportantUsage, imp > 0 {
                return imp
            }
            if let cap = vals.volumeAvailableCapacity, cap > 0 {
                return Int64(cap)
            }
        }
        return nil
    }
}

/// Renders a Steam QR URL using macOS CoreImage CIFilter.qrCodeGenerator().
private struct MW3URLQRCodeView: View {
    let url: String

    var body: some View {
        if let nsImage = Self.generateQRImage(from: url) {
            Image(nsImage: nsImage)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: "qrcode")
                .font(.system(size: 64))
                .foregroundStyle(.black)
        }
    }

    private static func generateQRImage(from text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}
