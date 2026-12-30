import AppKit
import SwiftUI

/// Native macOS sheet for configuring Modern Warfare 4 High-Res on-demand texture
/// streaming, local caching, read-only texture mirrors, and optional reversible tweaks.
struct MW4TexturesSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var draft = MW4Graphics()
    @State private var mirrorValidation: MW4MirrorValidation?
    @State private var validatingMirror = false
    @State private var confirmClearCache = false
    @State private var didLoadInitial = false

    private static let lowMemoryThresholdBytes: UInt64 = 12 * 1024 * 1024 * 1024
    private static let freeSpaceWarnThresholdBytes: Int64 = 12 * 1024 * 1024 * 1024

    private var lowMemoryMac: Bool {
        ProcessInfo.processInfo.physicalMemory <= Self.lowMemoryThresholdBytes
    }

    private var gameBusy: Bool {
        state.running != nil || state.progress != nil
    }

    private var inspection: MW4TexturesInspection? {
        state.mw4TexturesInspection
    }

    private var effectiveCachePath: String {
        state.effectiveMW4HDCachePath(for: draft.hdCacheDir)
    }

    private var selectedCacheFreeBytes: Int64? {
        if let insp = inspection,
           !insp.managedCacheDir.isEmpty,
           URL(fileURLWithPath: insp.managedCacheDir).standardizedFileURL.path == URL(fileURLWithPath: effectiveCachePath).standardizedFileURL.path,
           insp.managedCacheFreeBytes > 0 {
            return insp.managedCacheFreeBytes
        }
        return AppState.volumeAvailableCapacity(for: effectiveCachePath)
    }

    private var helperAvailable: Bool {
        AppState.mw4TexturesHelperURL() != nil
    }

    private var effectiveMirrorKind: String {
        if let v = mirrorValidation { return v.kind }
        if let insp = inspection,
           !draft.hdMirrorDir.isEmpty,
           insp.mirrorKind != "none" {
            return insp.mirrorKind
        }
        return "none"
    }

    private var effectiveMirrorValid: Bool {
        if let v = mirrorValidation { return v.valid }
        if let insp = inspection, !draft.hdMirrorDir.isEmpty { return insp.mirrorValid }
        return false
    }

    private var effectiveMirrorNote: String {
        if let v = mirrorValidation { return v.note }
        if let insp = inspection, !draft.hdMirrorDir.isEmpty { return insp.mirrorNote }
        return ""
    }

    private var mirrorBlocksSave: Bool {
        guard draft.hdTexturesMode == .mirror else { return false }
        if draft.hdMirrorDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if validatingMirror { return true }
        if helperAvailable, let v = mirrorValidation, !v.valid {
            return true
        }
        return false
    }

    private var linkXpakDisabledReason: String? {
        guard let insp = inspection else {
            return helperAvailable
                ? "Inspecting your Modern Warfare 4 folder…"
                : "Unavailable until the MW4 Textures helper is bundled (rebuild with ./build-app.sh)."
        }
        if !insp.gameDirExists {
            return "Select your Modern Warfare 4 folder first."
        }
        if insp.isReadOnly {
            return "Unavailable because your Modern Warfare 4 folder is on a read-only volume."
        }
        if !insp.symlinksSupported {
            return "Unavailable because your Modern Warfare 4 folder is on \(insp.formattedFSType), which does not support macOS symbolic links."
        }
        if insp.hasRealNonEmptyXpakCache {
            let payloadBytes = insp.xpakDataPayloadBytes ?? insp.xpakCacheBytes
            let sizeText = Self.formatBytes(payloadBytes)
            let shards = insp.xpakShardCount > 0 ? ", \(insp.xpakShardCount) shard\(insp.xpakShardCount == 1 ? "" : "s")" : ""
            return "Disabled to protect your existing xpak_cache folder (\(sizeText)\(shards)). Siliconium never overwrites or deletes a real xpak_cache directory."
        }
        return nil
    }

    private var showGoldbergToggle: Bool {
        if draft.hdGoldbergNet { return true }
        return inspection?.shouldShowGoldbergToggle ?? false
    }

    private var hasCachedDataToClear: Bool {
        guard let insp = inspection else { return false }
        return insp.managedCacheBytes > 0 || insp.managedCacheChunks > 0
    }

    private var hasReversibleArtifactsOnDisk: Bool {
        guard let insp = inspection else { return false }
        return insp.goldbergBackupPresent || insp.sp26XpakCacheIsSymlink || insp.xpakCacheIsSymlink
    }

    private var mw4TileProxy: SteamTitle {
        if let mw4 = OwnGameTitle.catalog.first(where: { $0.id == "mw4" }) {
            return SteamTitle(id: mw4.id, title: mw4.title, year: mw4.year, badge: mw4.badge, colors: mw4.colors)
        }
        return SteamTitle(
            id: "mw4",
            title: "Call of Duty: Modern Warfare 4",
            year: "2026",
            badge: "MW4",
            colors: [Color(red: 0.36, green: 0.72, blue: 0.42), Color(red: 0.05, green: 0.14, blue: 0.08)]
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    introBanner

                    if lowMemoryMac {
                        lowMemoryBanner
                    }

                    if let err = state.mw4TexturesError {
                        noticeBanner(err, isWarning: true)
                    }

                    modeSection

                    if draft.hdTexturesMode == .mirror {
                        mirrorFolderSection
                    }

                    if draft.hdTexturesMode == .cache {
                        cacheSettingsSection
                    } else if hasCachedDataToClear {
                        compactCacheClearCard
                    }

                    diagnosticsSection

                    if draft.hdTexturesMode != .off || draft.hdLinkXpakCache || draft.hdGoldbergNet {
                        optionalSafetySection
                    } else if hasReversibleArtifactsOnDisk {
                        noticeBanner(
                            "Saving Off will restore your original configs.main.ini backup and remove any Siliconium-created xpak_cache symlink on the next launch.",
                            isWarning: false
                        )
                    }
                }
                .padding(.vertical, 2)
            }

            Divider()
            footer
        }
        .padding(22)
        .frame(width: 620, height: 640)
        .onAppear {
            guard !didLoadInitial else { return }
            didLoadInitial = true
            draft = state.mw4Graphics
            state.inspectMW4Textures(cacheDir: draft.hdCacheDir, mirrorDir: draft.hdMirrorDir)
            if !draft.hdMirrorDir.isEmpty {
                triggerMirrorValidation(path: draft.hdMirrorDir)
            }
        }
        .onChange(of: draft.hdCacheDir) { _, newDir in
            state.inspectMW4Textures(cacheDir: newDir, mirrorDir: draft.hdMirrorDir)
        }
        .onChange(of: draft.hdMirrorDir) { _, newDir in
            if newDir.isEmpty {
                mirrorValidation = nil
            } else {
                triggerMirrorValidation(path: newDir)
            }
            state.inspectMW4Textures(cacheDir: draft.hdCacheDir, mirrorDir: newDir)
        }
        .confirmationDialog(
            "Clear Local MW4 Texture Cache?",
            isPresented: $confirmClearCache,
            titleVisibility: .visible
        ) {
            Button("Clear Local Cache", role: .destructive) {
                Task {
                    await state.clearMW4TextureCache(cacheDir: draft.hdCacheDir, mirrorDir: draft.hdMirrorDir)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let size = Self.formatBytes(inspection?.managedCacheBytes ?? 0)
            Text("Removes only Siliconium’s downloaded texture cache files (\(size)) in \(effectiveCachePath). Your Modern Warfare 4 game folder, saves, and any external texture mirror stay untouched.")
        }
    }

    // MARK: - Header & Banners

    private var header: some View {
        HStack(spacing: 12) {
            SteamTile(title: mw4TileProxy, size: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text("Modern Warfare 4 · High-Res Textures")
                    .font(.system(size: 16, weight: .bold))
                Text("Optional on-demand texture streaming and local caching.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button {
                state.inspectMW4Textures(cacheDir: draft.hdCacheDir, mirrorDir: draft.hdMirrorDir)
                if !draft.hdMirrorDir.isEmpty {
                    triggerMirrorValidation(path: draft.hdMirrorDir)
                }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .controlSize(.small)
            .disabled(state.mw4TexturesBusy)
            .help("Re-scan your MW4 folder and local texture cache")
        }
    }

    private var introBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "shield.checkmark.fill")
                .font(.system(size: 15))
                .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.48))
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text("Safe by default — your game files stay untouched")
                    .font(.system(size: 12, weight: .semibold))
                Text("MW4 streams high-resolution textures on demand from Activision’s CDN. Siliconium runs everything in user space — no administrator password (sudo), no /etc/hosts edits, and no changes to your game folder unless you turn on an optional reversible toggle below.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(Color(red: 0.30, green: 0.82, blue: 0.48).opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(red: 0.30, green: 0.82, blue: 0.48).opacity(0.28), lineWidth: 1))
    }

    private var lowMemoryBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14))
                .foregroundStyle(.orange)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text("12 GB or less unified memory detected")
                    .font(.system(size: 12, weight: .semibold))
                Text("High-resolution textures increase memory usage and can cause stutter or memory pressure on 8–12 GB Macs. If you enable streaming, keep Texture Quality on Normal or Low in MW4 settings and close other apps before playing.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.32), lineWidth: 1))
    }

    private func noticeBanner(_ text: String, isWarning: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isWarning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(isWarning ? .orange : Color.accentColor)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background((isWarning ? Color.orange : Color.accentColor).opacity(0.11), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder((isWarning ? Color.orange : Color.accentColor).opacity(0.30), lineWidth: 1))
    }

    // MARK: - Mode Picker

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Texture streaming mode")
                .font(.system(size: 13, weight: .semibold))

            VStack(spacing: 6) {
                ForEach(MW4HDTexturesMode.allCases) { mode in
                    let selected = draft.hdTexturesMode == mode
                    Button {
                        draft.hdTexturesMode = mode
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                .font(.system(size: 14))
                                .foregroundStyle(selected ? Color.accentColor : .secondary)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Text(mode.summary)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 11).padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.03),
                            in: RoundedRectangle(cornerRadius: 9)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9)
                                .strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.10), lineWidth: 1)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    // MARK: - Existing Local Pack / Mirror Section

    private var mirrorFolderSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Existing local pack or xpak_cache folder")
                .font(.system(size: 13, weight: .semibold))

            HStack(spacing: 8) {
                Text(draft.hdMirrorDir.isEmpty ? "Choose an existing texture mirror or xpak_cache folder…" : draft.hdMirrorDir)
                    .font(.system(size: 11.5))
                    .foregroundStyle(draft.hdMirrorDir.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                    .help(draft.hdMirrorDir.isEmpty ? "Choose a local texture pack folder" : draft.hdMirrorDir)

                if !draft.hdMirrorDir.isEmpty {
                    Button("Clear") {
                        draft.hdMirrorDir = ""
                        mirrorValidation = nil
                    }
                    .controlSize(.small)
                }

                Button("Choose Folder…") {
                    chooseMirrorFolder()
                }
                .controlSize(.small)
            }

            if validatingMirror {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Checking selected folder…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            } else if !draft.hdMirrorDir.isEmpty {
                if effectiveMirrorValid {
                    if effectiveMirrorKind == "ccs-mirror" {
                        let chunks = mirrorValidation?.chunks ?? inspection?.mirrorChunks ?? 0
                        let bytes = mirrorValidation?.bytes ?? inspection?.mirrorBytes ?? 0
                        Label(
                            "Valid read-only texture mirror (\(Self.formatCount(chunks)) chunks, \(Self.formatBytes(bytes))). Siliconium serves it locally without modifying your pack or game folder.",
                            systemImage: "checkmark.circle.fill"
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(.green)
                        .fixedSize(horizontal: false, vertical: true)
                    } else if effectiveMirrorKind == "xpak-cache" {
                        let shards = mirrorValidation?.shards ?? 0
                        let bytes = mirrorValidation?.bytes ?? inspection?.mirrorBytes ?? 0
                        let shardText = shards > 0 ? "\(shards) shard\(shards == 1 ? "" : "s"), " : ""
                        Label(
                            "Valid xpak_cache folder (\(shardText)\(Self.formatBytes(bytes))). Enable “Link sp26/xpak_cache” below to use it directly without copying.",
                            systemImage: "checkmark.circle.fill"
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(.green)
                        .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Label(
                            effectiveMirrorNote.isEmpty ? "Valid local texture folder." : effectiveMirrorNote,
                            systemImage: "checkmark.circle.fill"
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(.green)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    let note = effectiveMirrorNote.isEmpty
                        ? "This folder does not look like a local texture mirror (objects/ + index.sqlite) or an xpak_cache folder."
                        : effectiveMirrorNote
                    Label(note, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Select a read-only texture mirror folder containing objects/ and index.sqlite, or an existing xpak_cache folder with cache_*_2.xpak shards.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(11)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Cache Location, Limit & Clear

    private var cacheSettingsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Local cache location & limit")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if let free = selectedCacheFreeBytes {
                    let tight = free < Self.freeSpaceWarnThresholdBytes
                    HStack(spacing: 4) {
                        Image(systemName: tight ? "exclamationmark.triangle.fill" : "internaldrive")
                            .font(.system(size: 10))
                        Text("\(Self.formatBytes(free)) free")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                    }
                    .foregroundStyle(tight ? .orange : .secondary)
                }
            }

            HStack(spacing: 8) {
                Text(draft.hdCacheDir.isEmpty ? "Default Siliconium Cache (~/Library/Application Support/Siliconium/cache/mw4-hd-textures)" : draft.hdCacheDir)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                    .help(effectiveCachePath)

                Button("Choose Folder…") {
                    chooseCacheFolder()
                }
                .controlSize(.small)
            }

            let targets = quickCacheTargets()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(targets, id: \.id) { item in
                        let active = draft.hdCacheDir == item.settingValue
                        Button {
                            draft.hdCacheDir = item.settingValue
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
                        .help(item.displayPath)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
            }

            if let free = selectedCacheFreeBytes, free < Self.freeSpaceWarnThresholdBytes {
                Label("Low free space on this volume. Siliconium always keeps at least 10 GB free and will skip caching new chunks if space drops below that reserve.", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack {
                Text("Cache size limit")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Picker("Cache size limit", selection: $draft.hdCacheLimitGB) {
                    ForEach(MW4Graphics.hdCacheLimitOptionsGB, id: \.self) { gb in
                        Text(gb == MW4Graphics.defaultHDCacheLimitGB ? "\(gb) GB (Default)" : "\(gb) GB").tag(gb)
                    }
                    if !MW4Graphics.hdCacheLimitOptionsGB.contains(draft.hdCacheLimitGB) {
                        Text("\(draft.hdCacheLimitGB) GB (Custom)").tag(draft.hdCacheLimitGB)
                    }
                }
                .labelsHidden()
                .frame(width: 150)
            }

            Text("Least-recently-used chunks are removed automatically when the limit is reached, and at least 10 GB is always kept free on the drive. This limit controls Siliconium's local CDN proxy cache; MW4's internal xpak_cache has a separate engine cap of 32 GB.")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Currently cached: \(Self.formatBytes(inspection?.managedCacheBytes ?? 0)) (\(Self.formatCount(inspection?.managedCacheChunks ?? 0)) chunks)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Clear Local Cache…", role: .destructive) {
                    confirmClearCache = true
                }
                .controlSize(.small)
                .disabled(gameBusy || state.mw4TexturesBusy || !hasCachedDataToClear || !helperAvailable)
            }
        }
        .padding(11)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private var compactCacheClearCard: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Local texture cache on disk")
                    .font(.system(size: 12, weight: .semibold))
                Text("\(Self.formatBytes(inspection?.managedCacheBytes ?? 0)) (\(Self.formatCount(inspection?.managedCacheChunks ?? 0)) chunks) stored in \(effectiveCachePath)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button("Clear Local Cache…", role: .destructive) {
                confirmClearCache = true
            }
            .controlSize(.small)
            .disabled(gameBusy || state.mw4TexturesBusy || !helperAvailable)
        }
        .padding(11)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Diagnostics Card

    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Game folder & cache diagnostics")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if state.mw4TexturesBusy {
                    ProgressView().controlSize(.small)
                }
            }

            if let insp = inspection {
                if !insp.gameDirExists {
                    Label("Modern Warfare 4 folder was not found on disk. Connect the drive or choose the folder again in Your Own Game Files.", systemImage: "folder.badge.questionmark")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    if insp.iCloudDatalessCount > 0 {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "icloud.and.arrow.down")
                                .foregroundStyle(.orange)
                                .padding(.top, 1)
                            Text("\(insp.iCloudDatalessCount) file\(insp.iCloudDatalessCount == 1 ? " is" : "s are") stored only in iCloud Drive (not downloaded locally). Open the folder in Finder and choose Download Now before playing to avoid hangs or missing textures.")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(8)
                        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                    }

                    if draft.hdTexturesMode != .off, let prof = state.mw4ProfileDiagnostics, prof.isLowTextureQuality {
                        let warningText: String = {
                            if draft.textureQuality == .auto {
                                return "Your MW4 profile currently has TextureQuality set to \(prof.textureQualityLabel), which caps streamed texture resolution. Because Texture quality is set to Automatic in MW4 Settings, Siliconium will upgrade it automatically on your next launch."
                            } else if draft.textureQuality == .low || draft.textureQuality == .veryLow {
                                return "Your MW4 profile currently has TextureQuality set to \(prof.textureQualityLabel), and MW4 Settings is set to \(draft.textureQuality.title). Raise Texture quality to High or Normal in MW4 Settings so streamed high-res textures actually render."
                            } else {
                                return "Your MW4 profile currently has TextureQuality set to \(prof.textureQualityLabel). Siliconium will apply your selected \(draft.textureQuality.title) setting on the next launch so streamed high-res textures render properly."
                            }
                        }()
                        noticeBanner(warningText, isWarning: true)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        diagnosticRow(
                            label: "Streaming catalogs",
                            value: catalogSummary(insp)
                        )
                        if insp.totalChunks > 0 {
                            diagnosticRow(
                                label: "Full catalog sizes (info only)",
                                value: "Standard \(Self.formatBytes(insp.standardBytes)) · High \(Self.formatBytes(insp.highBytes)) · Ultra \(Self.formatBytes(insp.ultraBytes))"
                            )
                        }
                        diagnosticRow(
                            label: "Game folder filesystem",
                            value: filesystemSummary(insp),
                            highlightOrange: insp.isReadOnly || !insp.symlinksSupported
                        )
                        diagnosticRow(
                            label: "Game xpak_cache",
                            value: xpakCacheSummary(insp)
                        )
                        diagnosticRow(
                            label: "Siliconium local cache",
                            value: "\(Self.formatBytes(insp.managedCacheBytes)) (\(Self.formatCount(insp.managedCacheChunks)) chunks) · \(Self.formatBytes(insp.managedCacheFreeBytes)) free"
                        )
                        if let prof = state.mw4ProfileDiagnostics {
                            diagnosticRow(
                                label: "Profile TextureQuality",
                                value: prof.textureQualityLabel,
                                highlightOrange: draft.hdTexturesMode != .off && prof.isLowTextureQuality
                            )
                            diagnosticRow(
                                label: "Profile HTTP stream limit",
                                value: prof.httpStreamLimitLabel,
                                highlightOrange: draft.hdTexturesMode != .off && prof.httpStreamUsageLimit == true
                            )
                        }
                    }

                    if insp.totalChunks > 0 {
                        Text("Catalog sizes above are total CDN archive sizes for reference only — MW4 streams only the textures needed for the scenes you play.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else if state.mw4TexturesBusy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Scanning MW4 streaming catalogs and cache…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Diagnostics will appear here once the MW4 Textures helper scans your folder.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(11)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private func diagnosticRow(label: String, value: String, highlightOrange: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 155, alignment: .leading)
            Text(value)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(highlightOrange ? .orange : .primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func catalogSummary(_ insp: MW4TexturesInspection) -> String {
        guard insp.cdnCatalogCount > 0 else {
            return insp.cdnStubCount > 0
                ? "None active (\(insp.cdnStubCount) empty stub\(insp.cdnStubCount == 1 ? "" : "s") ignored)"
                : "No *_cdn.xpak catalogs detected"
        }
        var parts = ["\(insp.cdnCatalogCount) catalog\(insp.cdnCatalogCount == 1 ? "" : "s")", "\(Self.formatCount(insp.totalChunks)) chunks"]
        if insp.cdnStubCount > 0 {
            parts.append("\(insp.cdnStubCount) stub\(insp.cdnStubCount == 1 ? "" : "s") ignored")
        }
        return parts.joined(separator: " · ")
    }

    private func filesystemSummary(_ insp: MW4TexturesInspection) -> String {
        if insp.isReadOnly {
            return "\(insp.formattedFSType) · Read-only (symlinks unavailable)"
        }
        if !insp.symlinksSupported {
            return "\(insp.formattedFSType) · Symlinks unsupported (streaming still works)"
        }
        return "\(insp.formattedFSType) · Writable, symlinks supported"
    }

    private func xpakCacheSummary(_ insp: MW4TexturesInspection) -> String {
        if insp.sp26XpakCacheIsSymlink, let target = insp.sp26XpakCacheSymlinkTarget {
            return "sp26/xpak_cache linked → \(URL(fileURLWithPath: target).lastPathComponent)"
        }
        if insp.xpakCacheIsSymlink, let target = insp.xpakCacheSymlinkTarget {
            return "xpak_cache linked → \(URL(fileURLWithPath: target).lastPathComponent)"
        }
        if insp.xpakCacheExists || insp.sp26XpakCacheExists {
            if let payloadBytes = insp.xpakDataPayloadBytes, payloadBytes == 0 {
                return "Empty stubs (0 B cached data)"
            }
            let displayBytes = insp.xpakDataPayloadBytes ?? insp.xpakCacheBytes
            let shards = insp.xpakShardCount > 0 ? " (\(insp.xpakShardCount) shard\(insp.xpakShardCount == 1 ? "" : "s"))" : ""
            return "\(Self.formatBytes(displayBytes))\(shards)"
        }
        return "None present"
    }

    // MARK: - Optional Reversible Safety Toggles

    private var optionalSafetySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Optional & reversible game folder options")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("Off by default")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Link sp26/xpak_cache to managed cache", isOn: $draft.hdLinkXpakCache)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12, weight: .medium))
                    .disabled(!draft.hdLinkXpakCache && linkXpakDisabledReason != nil)

                if let reason = linkXpakDisabledReason {
                    Text(reason)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 20)
                } else {
                    Text("Creates a tracked, reversible symlink at sp26/xpak_cache so MW4’s own texture shards live in your cache folder instead of inside the game folder. Turning this off removes only Siliconium’s symlink.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 20)
                }
            }

            if showGoldbergToggle {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Toggle("Allow offline Steam-emu networking (configs.main.ini)", isOn: $draft.hdGoldbergNet)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 12, weight: .medium))
                        if inspection?.goldbergBackupPresent == true {
                            Text("Backup saved")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.green.opacity(0.14), in: Capsule())
                        }
                    }
                    Text("Your game folder has sp26/steam_settings/configs.main.ini set to offline mode. Turning this on allows MW4 to make outbound network connections so on-demand textures can stream. Siliconium creates an atomic .siliconium-bak backup before editing and restores your exact original file when turned back off.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 20)
                }
            }
        }
        .padding(11)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)

            if draft.hdTexturesMode != .off || draft.hdLinkXpakCache || draft.hdGoldbergNet {
                Button("Reset to Off") {
                    draft.hdTexturesMode = .off
                    draft.hdLinkXpakCache = false
                    draft.hdGoldbergNet = false
                }
                .help("Disable High-Res Textures and revert optional game folder toggles on Save")
            }

            Spacer()

            if mirrorBlocksSave {
                Text(draft.hdMirrorDir.isEmpty ? "Choose a local pack folder to save" : "Select a valid mirror or xpak_cache folder")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            }

            Button("Save") {
                saveAndClose()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(mirrorBlocksSave || gameBusy)
        }
    }

    // MARK: - Actions & Helpers

    private func saveAndClose() {
        var toSave = draft
        if toSave.hdTexturesMode == .off {
            toSave.hdLinkXpakCache = false
            toSave.hdGoldbergNet = false
        }
        state.saveMW4HDTextureSettings(toSave)
        dismiss()
    }

    private func triggerMirrorValidation(path: String) {
        validatingMirror = true
        Task {
            let result = await state.validateMW4Mirror(at: path)
            if draft.hdMirrorDir == path {
                mirrorValidation = result
                validatingMirror = false
            }
        }
    }

    private struct QuickCacheTarget {
        let id: String
        let label: String
        let settingValue: String
        let displayPath: String
        let free: String
        let symbol: String
    }

    private func quickCacheTargets() -> [QuickCacheTarget] {
        var items: [QuickCacheTarget] = []
        let defaultPath = AppState.defaultMW4HDCacheDir.path
        let defaultFree = AppState.volumeAvailableCapacity(for: defaultPath)
            .map { Self.formatBytes($0) } ?? ""
        items.append(QuickCacheTarget(
            id: "default",
            label: "Default Siliconium Cache",
            settingValue: "",
            displayPath: defaultPath,
            free: defaultFree,
            symbol: "internaldrive"
        ))
        for drive in state.mw4QuickExternalDrives {
            let targetPath = URL(fileURLWithPath: drive.mountPoint)
                .appendingPathComponent("Siliconium-MW4-HD-Textures").path
            items.append(QuickCacheTarget(
                id: drive.mountPoint,
                label: drive.name,
                settingValue: targetPath,
                displayPath: targetPath,
                free: drive.freeSpaceText,
                symbol: "externaldrive.fill"
            ))
        }
        return items
    }

    private func chooseCacheFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.message = "Choose where Siliconium should store cached Modern Warfare 4 high-res textures."
        let currentURL = URL(fileURLWithPath: effectiveCachePath)
        let parent = currentURL.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: parent.path) {
            panel.directoryURL = parent
        }
        if panel.runModal() == .OK, let url = panel.url {
            if url.standardizedFileURL.path == AppState.defaultMW4HDCacheDir.standardizedFileURL.path {
                draft.hdCacheDir = ""
            } else {
                draft.hdCacheDir = url.path
            }
        }
    }

    private func chooseMirrorFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.prompt = "Select Pack"
        panel.message = "Choose an existing local MW4 texture mirror (objects/ + index.sqlite) or xpak_cache folder."
        if !draft.hdMirrorDir.isEmpty {
            let existing = URL(fileURLWithPath: draft.hdMirrorDir)
            if FileManager.default.fileExists(atPath: existing.path) {
                panel.directoryURL = existing
            }
        } else if let mw4 = state.mw4Folder, FileManager.default.fileExists(atPath: mw4.path) {
            panel.directoryURL = mw4
        }
        if panel.runModal() == .OK, let url = panel.url {
            draft.hdMirrorDir = url.path
        }
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 B" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private static func formatCount(_ count: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: count), number: .decimal)
    }
}
