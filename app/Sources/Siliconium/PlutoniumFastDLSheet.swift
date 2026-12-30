import SwiftUI

struct PlutoniumFastDLSheet: View {
    @EnvironmentObject var state: AppState

    private var session: AppState.PlutoniumFastDLSession? { state.plutoniumFastDL }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let session {
                header(session)
                Divider().opacity(0.2)
                progressSection(session)
                if let err = session.errorMessage {
                    errorBanner(err)
                }
                footer(session)
            } else {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Preparing server connection…")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.8))
                }
                .padding(.vertical, 12)
                HStack {
                    Spacer()
                    Button("Close") { state.showPlutoniumFastDLSheet = false }
                        .buttonStyle(.bordered)
                }
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(Color(red: 0.11, green: 0.12, blue: 0.15))
        .preferredColorScheme(.dark)
    }

    private func header(_ session: AppState.PlutoniumFastDLSession) -> some View {
        HStack(spacing: 12) {
            ElementTile(game: session.game, size: 42).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(session.displayServerName)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 6) {
                    Text("\(session.game.title) · \(session.mode.title)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.72))
                    Text("·")
                        .foregroundStyle(.white.opacity(0.35))
                    Text(session.address)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.62))
                }
                if !session.progress.fsGame.isEmpty {
                    Text(session.progress.fsGame)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.45, green: 0.80, blue: 1.0))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color(red: 0.25, green: 0.58, blue: 0.95).opacity(0.18), in: Capsule())
                        .padding(.top, 2)
                }
            }
            Spacer()
        }
    }

    private func progressSection(_ session: AppState.PlutoniumFastDLSession) -> some View {
        let prog = session.progress
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(phaseHeadline(prog))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer()
                if prog.phase == .downloading, prog.bytesPerSecond > 0 {
                    Text(formatSpeed(prog.bytesPerSecond))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color(red: 0.42, green: 0.90, blue: 0.58))
                }
            }

            if let frac = prog.fractionCompleted, session.errorMessage == nil {
                ProgressView(value: frac, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(Color(red: 0.35, green: 0.75, blue: 1.0))
            } else if session.errorMessage == nil {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(Color(red: 0.35, green: 0.75, blue: 1.0))
            }

            HStack(spacing: 10) {
                Text(prog.message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if prog.phase == .downloading {
                    Text(downloadStatsText(prog))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.82))
                        .fixedSize()
                }
            }

            if !prog.currentFile.isEmpty && (prog.phase == .verifying || prog.phase == .downloading) {
                HStack(spacing: 6) {
                    Text("File:")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.45))
                    Text(prog.currentFile)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if let eta = prog.etaSeconds {
                        Text("ETA \(formatETA(eta))")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.65))
                            .fixedSize()
                    }
                }
            }

            if prog.skippedFiles > 0 && prog.phase == .downloading {
                Text("\(prog.skippedFiles) already up-to-date file\(prog.skippedFiles == 1 ? "" : "s") skipped via hash check.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .padding(14)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.08), lineWidth: 0.75))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14))
                .foregroundStyle(.orange)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text("Native FastDL could not finish")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.75))
    }

    private func footer(_ session: AppState.PlutoniumFastDLSession) -> some View {
        HStack(spacing: 10) {
            if session.errorMessage != nil {
                Button("Close") { state.dismissPlutoniumFastDL() }
                    .buttonStyle(.bordered)
                Spacer()
                Button("Retry") { state.retryPlutoniumFastDL() }
                    .buttonStyle(.bordered)
                if session.canFallbackLaunch {
                    Button("Launch Anyway") { state.fallbackLaunchPlutoniumFastDL() }
                        .buttonStyle(.borderedProminent)
                        .help("Start the game and let \(session.game.client) handle downloads and connection.")
                }
            } else {
                Text("Native macOS parallel FastDL · Instant Join")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.45))
                Spacer()
                Button(session.isCancelling ? "Cancelling…" : "Cancel") {
                    state.cancelPlutoniumFastDL()
                }
                .buttonStyle(.bordered)
                .disabled(session.isCancelling)
            }
        }
    }

    private func phaseHeadline(_ prog: PlutoniumFastDLProgress) -> String {
        switch prog.phase {
        case .probing: return "Querying server…"
        case .verifying: return "Checking local mod files…"
        case .downloading: return "Downloading mod files…"
        case .ready: return "Launching game…"
        case .failed: return "Pre-download paused"
        case .cancelled: return "Cancelled"
        }
    }

    private func downloadStatsText(_ prog: PlutoniumFastDLProgress) -> String {
        let dl = formatBytes(prog.downloadedBytes)
        if prog.expectedTotalBytes > 0 {
            return "\(dl) / \(formatBytes(prog.expectedTotalBytes))"
        }
        return "\(dl) · \(prog.completedDownloadFiles)/\(prog.totalDownloadFiles) files"
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let b = Double(max(0, bytes))
        if b >= 1_073_741_824 { return String(format: "%.2f GB", b / 1_073_741_824.0) }
        if b >= 1_048_576 { return String(format: "%.1f MB", b / 1_048_576.0) }
        if b >= 1024 { return String(format: "%.0f KB", b / 1024.0) }
        return "\(Int(b)) B"
    }

    private func formatSpeed(_ bps: Double) -> String {
        if bps >= 1_048_576 { return String(format: "%.1f MB/s", bps / 1_048_576.0) }
        return String(format: "%.0f KB/s", max(1.0, bps / 1024.0))
    }

    private func formatETA(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        let m = seconds / 60
        let s = seconds % 60
        return "\(m)m \(s)s"
    }
}
