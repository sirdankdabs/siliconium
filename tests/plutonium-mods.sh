#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMPDIR_TEST="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_TEST"' EXIT

cat > "$TMPDIR_TEST/main.swift" <<'EOF'
import Foundation

enum Paths {
    static let home = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("sil-plutonium-mods-home", isDirectory: true)
    static var prefix: URL { home.appendingPathComponent("prefix") }
    static var plutonium: URL {
        prefix.appendingPathComponent("drive_c/users/crossover/AppData/Local/Plutonium")
    }
    static func plutoniumModsFolder(for game: Game) -> URL? {
        guard let plutoID = game.plutoniumID else { return nil }
        return plutonium
            .appendingPathComponent("storage", isDirectory: true)
            .appendingPathComponent(plutoID, isDirectory: true)
            .appendingPathComponent("mods", isDirectory: true)
    }
}

func expect(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("FAIL: \(msg)\n", stderr)
        exit(1)
    }
}

func zipList(_ zipURL: URL) -> [String] {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    p.arguments = ["-Z1", zipURL.path]
    let pipe = Pipe()
    p.standardOutput = pipe
    try! p.run()
    p.waitUntilExit()
    expect(p.terminationStatus == 0, "unzip -Z1 failed for \(zipURL.path)")
    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return out.split(separator: "\n").map(String.init)
}

let fm = FileManager.default
let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("sil-plutonium-mods-test-\(UUID().uuidString)", isDirectory: true)
try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: tmp) }

// 1. Catalog integrity across all 4 Plutonium games
let all = PlutoniumModCatalog.builtIn
expect(all.count >= 10, "Expected at least 10 curated Plutonium mods")
let ids = Set(all.map(\.id))
expect(ids.count == all.count, "Duplicate mod IDs in catalog")
for pid in ["t4", "t5", "t6", "iw5"] {
    expect(all.contains { $0.gameID == pid }, "Missing curated mods for \(pid)")
}
for entry in all {
    expect(entry.sourceURL.hasPrefix("https://"), "sourceURL must be https: \(entry.id)")
    if let dl = entry.downloadURL {
        expect(dl.hasPrefix("https://github.com/") && dl.hasSuffix(".zip"), "Direct download should be GitHub .zip: \(entry.id)")
    } else {
        expect(entry.isExternal, "Nil downloadURL must be marked external: \(entry.id)")
    }
}
expect(all.contains { $0.id == "t6-ashes-of-the-damned" && $0.isExternal }, "Ashes of the Damned should be featured external entry")

// 2. Paths.plutoniumModsFolder mapping
for (game, pid) in [(Game.waw, "t4"), (.bo1, "t5"), (.bo2, "t6"), (.iw5, "iw5")] {
    let url = Paths.plutoniumModsFolder(for: game)
    expect(url != nil, "Expected mods folder URL for \(game.rawValue)")
    expect(url!.path.hasSuffix("/AppData/Local/Plutonium/storage/\(pid)/mods"), "Unexpected path: \(url!.path)")
}
expect(Paths.plutoniumModsFolder(for: .bo3) == nil, "Non-Plutonium game must return nil")

// 3. copySafeTree blocks executables/DLLs/symlinks/metadata and keeps valid mod assets
let srcTree = tmp.appendingPathComponent("srcTree", isDirectory: true)
try fm.createDirectory(at: srcTree.appendingPathComponent("scripts/zm"), withIntermediateDirectories: true)
try fm.createDirectory(at: srcTree.appendingPathComponent("__MACOSX"), withIntermediateDirectories: true)
try "gsc".write(to: srcTree.appendingPathComponent("scripts/zm/main.gsc"), atomically: true, encoding: .utf8)
try "bad".write(to: srcTree.appendingPathComponent("d3d9.dll"), atomically: true, encoding: .utf8)
try "bad".write(to: srcTree.appendingPathComponent("installer.exe"), atomically: true, encoding: .utf8)
try "bad".write(to: srcTree.appendingPathComponent("run.bat"), atomically: true, encoding: .utf8)
try "meta".write(to: srcTree.appendingPathComponent("__MACOSX/junk.gsc"), atomically: true, encoding: .utf8)
try fm.createSymbolicLink(atPath: srcTree.appendingPathComponent("evil_link.gsc").path, withDestinationPath: "/etc/passwd")

let dstTree = tmp.appendingPathComponent("dstTree", isDirectory: true)
let copied = try PlutoniumModInstaller.copySafeTree(from: srcTree, to: dstTree)
expect(copied == 1, "Expected exactly 1 safe file copied, got \(copied)")
expect(fm.fileExists(atPath: dstTree.appendingPathComponent("scripts/zm/main.gsc").path), "Missing safe .gsc")
expect(!fm.fileExists(atPath: dstTree.appendingPathComponent("d3d9.dll").path), "DLL must be blocked")
expect(!fm.fileExists(atPath: dstTree.appendingPathComponent("installer.exe").path), "EXE must be blocked")
expect(!fm.fileExists(atPath: dstTree.appendingPathComponent("run.bat").path), "BAT must be blocked")
expect(!fm.fileExists(atPath: dstTree.appendingPathComponent("evil_link.gsc").path), "Symlink must be blocked")

// 4. installExtracted: modFoldersWithPrefix (COD5-Remastered layout skipping T4M)
let cod5Extract = tmp.appendingPathComponent("cod5Extract", isDirectory: true)
try fm.createDirectory(at: cod5Extract.appendingPathComponent("T4M"), withIntermediateDirectories: true)
try fm.createDirectory(at: cod5Extract.appendingPathComponent("nazi_zombie_remastered"), withIntermediateDirectories: true)
try fm.createDirectory(at: cod5Extract.appendingPathComponent("nazi_zombie_remastered_dlc3"), withIntermediateDirectories: true)
try "dll".write(to: cod5Extract.appendingPathComponent("T4M/d3d9.dll"), atomically: true, encoding: .utf8)
try "ff".write(to: cod5Extract.appendingPathComponent("nazi_zombie_remastered/mod.ff"), atomically: true, encoding: .utf8)
try "ff".write(to: cod5Extract.appendingPathComponent("nazi_zombie_remastered_dlc3/mod.ff"), atomically: true, encoding: .utf8)

let t4Storage = tmp.appendingPathComponent("storage_t4", isDirectory: true)
let cod5Owned = try PlutoniumModInstaller.installExtracted(
    from: cod5Extract, into: t4Storage, rule: .modFoldersWithPrefix(prefix: "nazi_zombie_remastered")
)
expect(cod5Owned == ["mods/nazi_zombie_remastered", "mods/nazi_zombie_remastered_dlc3"], "Unexpected COD5 owned: \(cod5Owned)")
expect(!fm.fileExists(atPath: t4Storage.appendingPathComponent("mods/T4M").path), "T4M must not be installed")

// 4b. installExtracted: modSubfolder must prefer mods/Reimagined (mod.ff + .iwd) over players/mods/Reimagined (config.cfg only)
let bo1Extract = tmp.appendingPathComponent("bo1Extract", isDirectory: true)
try fm.createDirectory(at: bo1Extract.appendingPathComponent("players/mods/Reimagined"), withIntermediateDirectories: true)
try fm.createDirectory(at: bo1Extract.appendingPathComponent("mods/Reimagined"), withIntermediateDirectories: true)
try "seta com_maxfps 90".write(to: bo1Extract.appendingPathComponent("players/mods/Reimagined/config.cfg"), atomically: true, encoding: .utf8)
try "ff_data".write(to: bo1Extract.appendingPathComponent("mods/Reimagined/mod.ff"), atomically: true, encoding: .utf8)
try "iwd_data".write(to: bo1Extract.appendingPathComponent("mods/Reimagined/Reimagined.iwd"), atomically: true, encoding: .utf8)
try "{\"name\":\"Reimagined\"}".write(to: bo1Extract.appendingPathComponent("mods/Reimagined/mod.json"), atomically: true, encoding: .utf8)
let t5Storage = tmp.appendingPathComponent("storage_t5", isDirectory: true)
let bo1Owned = try PlutoniumModInstaller.installExtracted(
    from: bo1Extract, into: t5Storage, rule: .modSubfolder(sourceMatch: "Reimagined", targetFolderName: "Reimagined")
)
expect(bo1Owned == ["mods/Reimagined"], "Unexpected BO1 owned: \(bo1Owned)")
expect(fm.fileExists(atPath: t5Storage.appendingPathComponent("mods/Reimagined/mod.ff").path), "Expected mods/Reimagined/mod.ff (not players/mods/Reimagined)")
expect(fm.fileExists(atPath: t5Storage.appendingPathComponent("mods/Reimagined/Reimagined.iwd").path), "Expected mods/Reimagined/Reimagined.iwd")
expect(!fm.fileExists(atPath: t5Storage.appendingPathComponent("mods/Reimagined/config.cfg").path), "Must not pick players/mods/Reimagined")

// 5. installExtracted: wrapIntoModFolder packs loose scripts/images into real .iwd + mod.json
let bo2Extract = tmp.appendingPathComponent("bo2Extract", isDirectory: true)
try fm.createDirectory(at: bo2Extract.appendingPathComponent("scripts/zm"), withIntermediateDirectories: true)
try fm.createDirectory(at: bo2Extract.appendingPathComponent("images"), withIntermediateDirectories: true)
try "gsc".write(to: bo2Extract.appendingPathComponent("scripts/zm/reimagined.gsc"), atomically: true, encoding: .utf8)
try "iwi".write(to: bo2Extract.appendingPathComponent("images/perk.iwi"), atomically: true, encoding: .utf8)
try "bad".write(to: bo2Extract.appendingPathComponent("bad.exe"), atomically: true, encoding: .utf8)

let t6Storage = tmp.appendingPathComponent("storage_t6", isDirectory: true)
let bo2Owned = try PlutoniumModInstaller.installExtracted(
    from: bo2Extract,
    into: t6Storage,
    rule: .wrapIntoModFolder(targetFolderName: "bo2_reimagined", displayName: "BO2 Zombies Reimagined"),
    author: "Jbleezy",
    version: "v1.3.4",
    description: "Overhaul"
)
expect(bo2Owned == ["mods/bo2_reimagined"], "Unexpected BO2 owned: \(bo2Owned)")
let bo2ModDir = t6Storage.appendingPathComponent("mods/bo2_reimagined")
let bo2IWD = bo2ModDir.appendingPathComponent("bo2_reimagined.iwd")
let bo2JSON = bo2ModDir.appendingPathComponent("mod.json")
expect(fm.fileExists(atPath: bo2IWD.path), "Expected packed bo2_reimagined.iwd")
expect(fm.fileExists(atPath: bo2JSON.path), "Expected generated mod.json")
let iwdEntries = zipList(bo2IWD)
expect(iwdEntries.contains("scripts/zm/reimagined.gsc"), "Expected scripts/zm/reimagined.gsc inside .iwd, got \(iwdEntries)")
expect(iwdEntries.contains("images/perk.iwi"), "Expected images/perk.iwi inside .iwd, got \(iwdEntries)")
expect(!iwdEntries.contains { $0.contains("bad.exe") || $0.hasPrefix("./") }, "Unexpected junk in .iwd: \(iwdEntries)")
let modMeta = try JSONSerialization.jsonObject(with: Data(contentsOf: bo2JSON)) as? [String: String]
expect(modMeta?["name"] == "BO2 Zombies Reimagined" && modMeta?["author"] == "Jbleezy" && modMeta?["version"] == "v1.3.4", "Unexpected mod.json: \(String(describing: modMeta))")

// 6. installExtracted: storageRootFiles (IW5 Bot Warfare)
let iw5Extract = tmp.appendingPathComponent("iw5Extract", isDirectory: true)
try fm.createDirectory(at: iw5Extract, withIntermediateDirectories: true)
try "iwd".write(to: iw5Extract.appendingPathComponent("z_svr_bots.iwd"), atomically: true, encoding: .utf8)
try "bat".write(to: iw5Extract.appendingPathComponent("install.bat"), atomically: true, encoding: .utf8)
let iw5Storage = tmp.appendingPathComponent("storage_iw5", isDirectory: true)
let iw5Owned = try PlutoniumModInstaller.installExtracted(
    from: iw5Extract, into: iw5Storage, rule: .storageRootFiles(extensions: ["iwd"])
)
expect(iw5Owned == ["z_svr_bots.iwd"], "Unexpected IW5 owned: \(iw5Owned)")
expect(fm.fileExists(atPath: iw5Storage.appendingPathComponent("z_svr_bots.iwd").path), "Expected z_svr_bots.iwd in storage root")
expect(!fm.fileExists(atPath: iw5Storage.appendingPathComponent("install.bat").path), "install.bat must not be copied")

// 7a. Local ZIP import (`mods/<name>/`) + manifest tracking + clean uninstall
let zipSource = tmp.appendingPathComponent("aotd_src", isDirectory: true)
try fm.createDirectory(at: zipSource.appendingPathComponent("mods/ashes_of_the_damned"), withIntermediateDirectories: true)
try "ff".write(to: zipSource.appendingPathComponent("mods/ashes_of_the_damned/mod.ff"), atomically: true, encoding: .utf8)
try "exe".write(to: zipSource.appendingPathComponent("mods/ashes_of_the_damned/bad.exe"), atomically: true, encoding: .utf8)
let zipFile = tmp.appendingPathComponent("AshesOfTheDamned.zip")
let zipProc = Process()
zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
zipProc.arguments = ["-c", "-k", "--keepParent", zipSource.path, zipFile.path]
try zipProc.run()
zipProc.waitUntilExit()
expect(zipProc.terminationStatus == 0, "Failed creating test zip")

let imported = try PlutoniumModInstaller.importLocalZip(archiveURL: zipFile, game: .bo2, storageRoot: t6Storage)
expect(imported.isLocalImport, "Expected isLocalImport == true")
expect(imported.ownedRelativePaths == ["mods/ashes_of_the_damned"], "Unexpected imported owned: \(imported.ownedRelativePaths)")
expect(fm.fileExists(atPath: t6Storage.appendingPathComponent("mods/ashes_of_the_damned/mod.ff").path), "Expected imported mod.ff")
expect(!fm.fileExists(atPath: t6Storage.appendingPathComponent("mods/ashes_of_the_damned/bad.exe").path), "Imported .exe must be stripped")
expect(PlutoniumModInstaller.loadManifest(in: t6Storage).mods.count == 1, "Expected 1 tracked mod in manifest")

try PlutoniumModInstaller.uninstall(modID: imported.id, storageRoot: t6Storage)
expect(!fm.fileExists(atPath: t6Storage.appendingPathComponent("mods/ashes_of_the_damned").path), "Uninstall should remove mod folder")
expect(PlutoniumModInstaller.loadManifest(in: t6Storage).mods.isEmpty, "Manifest should be empty after uninstall")

// 7b. Local ZIP import (UGX-Mods WaW map layout: single folder containing mod.ff preserves exact folder name)
let ugxSrc = tmp.appendingPathComponent("nazi_zombie_haus", isDirectory: true)
try fm.createDirectory(at: ugxSrc, withIntermediateDirectories: true)
try "ff".write(to: ugxSrc.appendingPathComponent("mod.ff"), atomically: true, encoding: .utf8)
let ugxZip = tmp.appendingPathComponent("Haus_Custom_Map_v2_Final.zip")
let ugxProc = Process()
ugxProc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
ugxProc.arguments = ["-c", "-k", "--keepParent", ugxSrc.path, ugxZip.path]
try ugxProc.run()
ugxProc.waitUntilExit()
let ugxImported = try PlutoniumModInstaller.importLocalZip(archiveURL: ugxZip, game: .waw, storageRoot: t4Storage)
expect(ugxImported.ownedRelativePaths == ["mods/nazi_zombie_haus"], "Expected preserved folder name mods/nazi_zombie_haus, got \(ugxImported.ownedRelativePaths)")
try PlutoniumModInstaller.uninstall(modID: ugxImported.id, storageRoot: t4Storage)

// 7c. Non-ZIP file rejected cleanly by verifyZipHeader
let fakeZip = tmp.appendingPathComponent("not_a_zip.zip")
try "<html>404</html>".write(to: fakeZip, atomically: true, encoding: .utf8)
var rejectedFake = false
do {
    _ = try PlutoniumModInstaller.importLocalZip(archiveURL: fakeZip, game: .bo2, storageRoot: t6Storage)
} catch PlutoniumModError.invalidArchive {
    rejectedFake = true
}
expect(rejectedFake, "Expected non-ZIP file to throw invalidArchive")

// 8. Remote plutonium-mods.json decoding + validation + security filtering
let repoJSONPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ""
expect(!repoJSONPath.isEmpty, "Expected path to plutonium-mods.json")
let repoJSONData = try Data(contentsOf: URL(fileURLWithPath: repoJSONPath))
let decodedRepo = try PlutoniumModCatalog.decodeCatalog(from: repoJSONData)
expect(decodedRepo == PlutoniumModCatalog.builtIn, "plutonium-mods.json must decode identically to builtIn catalog")

let badJSON = """
{
  "schemaVersion": 1,
  "mods": [
    {
      "id": "bad-http",
      "gameID": "t6",
      "name": "Insecure",
      "author": "X",
      "version": "1",
      "category": "Zombies",
      "summary": "bad",
      "howToPlay": "bad",
      "sizeText": "1 KB",
      "featured": false,
      "downloadURL": "http://example.com/mod.zip",
      "sourceURL": "https://example.com",
      "installRule": { "type": "storageRootFiles", "extensions": ["iwd"] },
      "tags": []
    },
    {
      "id": "bad-game",
      "gameID": "bo3",
      "name": "Wrong Game",
      "author": "X",
      "version": "1",
      "category": "Zombies",
      "summary": "bad",
      "howToPlay": "bad",
      "sizeText": "1 KB",
      "featured": false,
      "downloadURL": null,
      "sourceURL": "https://example.com",
      "installRule": { "type": "externalDownload" },
      "tags": []
    }
  ]
}
""".data(using: .utf8)!
let filteredBad = try PlutoniumModCatalog.decodeCatalog(from: badJSON)
expect(filteredBad.isEmpty, "Expected non-HTTPS and unsupported-game entries to be rejected")

// Optional live GitHub E2E verification (when --live is passed)
if CommandLine.arguments.contains("--live") {
    let sem = DispatchSemaphore(value: 0)
    var liveErr: Error?
    Task {
        do {
            let liveIDs = ["t6-bo2-reimagined", "t6-any-player-ee", "t6-grief-promod", "t5-bot-warfare", "t4-bot-warfare", "iw5-bot-warfare"]
            let liveRoot = tmp.appendingPathComponent("live_e2e", isDirectory: true)
            for id in liveIDs {
                guard let entry = PlutoniumModCatalog.builtIn.first(where: { $0.id == id }) else {
                    fatalError("Missing \(id)")
                }
                let gameRoot = liveRoot.appendingPathComponent(entry.gameID, isDirectory: true)
                let installed = try await PlutoniumModInstaller.downloadAndInstall(entry: entry, storageRoot: gameRoot) { _ in }
                expect(!installed.ownedRelativePaths.isEmpty, "Live install empty for \(id)")
                for rel in installed.ownedRelativePaths {
                    let p = gameRoot.appendingPathComponent(rel)
                    expect(fm.fileExists(atPath: p.path), "Missing installed path \(rel) for \(id)")
                }
                // Verify wrapped mods actually produced a valid non-empty .iwd + mod.json
                if id == "t6-bo2-reimagined" || id == "t6-grief-promod" {
                    let modDir = gameRoot.appendingPathComponent(installed.ownedRelativePaths[0])
                    let slug = modDir.lastPathComponent
                    let iwd = modDir.appendingPathComponent("\(slug).iwd")
                    let mj = modDir.appendingPathComponent("mod.json")
                    expect(fm.fileExists(atPath: iwd.path) && fm.fileExists(atPath: mj.path), "Expected .iwd and mod.json for \(id)")
                    let entries = zipList(iwd)
                    expect(entries.contains { $0.hasSuffix(".gsc") }, "Expected .gsc files inside \(id) .iwd")
                }
                try PlutoniumModInstaller.uninstall(modID: installed.id, storageRoot: gameRoot)
                for rel in installed.ownedRelativePaths {
                    let p = gameRoot.appendingPathComponent(rel)
                    expect(!fm.fileExists(atPath: p.path), "Uninstall left path \(rel) for \(id)")
                }
                print("LIVE E2E PASS: \(id) (\(installed.ownedRelativePaths.joined(separator: ", ")))")
            }
        } catch {
            liveErr = error
        }
        sem.signal()
    }
    sem.wait()
    if let liveErr {
        fputs("FAIL LIVE E2E: \(liveErr)\n", stderr)
        exit(1)
    }
}

print("PASS PlutoniumModManager catalog, remote JSON, .iwd packing, UGX-Mods import, safety filtering, and uninstall tests")
EOF

swiftc \
    -o "$TMPDIR_TEST/test-plutonium-mods" \
    "$ROOT/app/Sources/Siliconium/GameCatalog.swift" \
    "$ROOT/app/Sources/Siliconium/PlutoniumModManager.swift" \
    "$TMPDIR_TEST/main.swift"

"$TMPDIR_TEST/test-plutonium-mods" "$ROOT/plutonium-mods.json" "$@"

grep -q 'static func plutoniumModsFolder(for game: Game) -> URL?' "$ROOT/app/Sources/Siliconium/GameWindowWatcher.swift"
grep -q 'declassifiedUnifiedCard' "$ROOT/app/Sources/Siliconium/PlutoniumModsView.swift"
! grep -q 'DeclassifiedCard(' "$ROOT/app/Sources/Siliconium/PlutoniumModsView.swift"
! grep -q 'DeclassifiedCard(' "$ROOT/app/Sources/Siliconium/PlutoniumLauncherView.swift"
grep -q 'URLSessionDownloadDelegate' "$ROOT/app/Sources/Siliconium/PlutoniumModManager.swift"
echo "PASS UI wiring and streaming downloader checks"
