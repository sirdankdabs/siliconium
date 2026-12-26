import CoreGraphics
import Foundation

// US v1.01. 0x2770D0 rescales the horizontal tangent after computing
// vertical FOV. Preserve the live zoom and the menu's saved preference.
func writeScreen(_ mode: String) throws {
    let wide: Float = 16.0 / 9.0
    guard let aspect = COD3Files.DisplayCapabilities.resolvedAspect(for: mode) else {
        throw COD3Files.DiscError.wrongDisc
    }
    print(aspect)
    print("1 004C1AD4 4 1")
    guard aspect > wide else { return }
    func patch(_ value: Float, _ addresses: [UInt32]) {
        for address in addresses {
            print(String(format: "1 %08X 4 %08X", address, value.bitPattern))
        }
    }
    // Adjust the frustum and hit indicators. Keep the stock 16:9 geometry
    // constants for the HUD. The GS fits freshly built and cached quads
    // together, including the compass after it rotates.
    patch(aspect, [0x5851F4])
    patch(aspect * 2.25, [0x582DB4])
    patch(4 / (3 * aspect), [0x58106C, 0x5817C0])
    let arcHalf: Float = 0.25 * wide / aspect
    patch(-0.5 + arcHalf, [0x581140])
    patch(-0.5 - arcHalf, [0x581144])
}

// Shared disc reader for the play launcher and local static recompilation.
// Keep game bytes out of Siliconium and never mount the image.
func inspectDisc() throws {
    let args = CommandLine.arguments
    if args.count == 2 && args[1] == "--refresh-hz" {
        print(COD3Files.mainDisplayRefreshHz ?? 0)
        return
    }
    if args.count == 2 && args[1] == "--display-info" {
        let caps = COD3Files.DisplayCapabilities.current()
        print(String(format: "%d %d %d %.6f", caps.refreshHz ?? 0, caps.width, caps.height, caps.aspectRatio))
        return
    }
    if args.count == 3 && args[1] == "--verify" {
        let verified = try COD3Files.fastVerify(URL(fileURLWithPath: args[2]), requireRedumpSize: true)
        print("\(verified.revision) \(verified.fastFingerprint) \(verified.matchesKnownV101CRC ? 1 : 0)")
        return
    }
    // The launcher retains this open file description across exec. The
    // kernel drops the lock on exit, including a crash during setup.
    if args.count == 2 && args[1] == "--lock" {
        guard flock(9, LOCK_EX | LOCK_NB) == 0 else {
            fputs(errno == EWOULDBLOCK ? "ERROR: Call of Duty 3 is already open.\n"
                  : "ERROR: Cannot lock the Call of Duty 3 folder.\n", stderr)
            exit(1)
        }
        return
    }
    guard args.count == 2 || (args.count == 4 && ["--extract-elf", "--screen"].contains(args[2])) else {
        throw COD3Files.DiscError.wrongDisc
    }
    let disc = try COD3Files.inspect(URL(fileURLWithPath: args[1]))
    guard disc.elfLength <= 32 * 1024 * 1024 else { throw COD3Files.DiscError.invalidExecutable }
    let file = try FileHandle(forReadingFrom: disc.url)
    defer { try? file.close() }
    try file.seek(toOffset: UInt64(disc.elfOffset))
    guard let elf = try file.read(upToCount: disc.elfLength), elf.count == disc.elfLength else {
        throw COD3Files.DiscError.incomplete
    }
    let crc = COD3Files.computeELFCRC(elf)
    if args.count == 4 && args[2] == "--screen" {
        guard disc.serial == "SLUS-21426", crc == 0x5E843024 else { throw COD3Files.DiscError.wrongDisc }
        try writeScreen(args[3])
        return
    } else if args.count == 4 {
        try elf.write(to: URL(fileURLWithPath: args[3]), options: .withoutOverwriting)
    }
    print(String(format: "%@_%08X", disc.serial, crc))
}

do {
    try inspectDisc()
} catch {
    fputs("ERROR: \(error.localizedDescription)\n", stderr)
    exit(1)
}
