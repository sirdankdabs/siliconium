import CoreGraphics
import Foundation

// Inspect ownership and geometry only. A minimized game or a window on a
// different Space must also prevent automatic recovery.
enum MW4StartupWindow {
    static func status(_ windows: [[String: Any]], pid: pid_t) -> String? {
        guard !windows.isEmpty else { return nil }
        // Match the launcher's main-window threshold even if Wine never
        // writes a Metal banner. Ignore menu bars and the small splash.
        if windows.contains(where: { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  window[kCGWindowIsOnscreen as String] as? Bool == true,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let size = CGRect(dictionaryRepresentation: bounds)?.size else { return false }
            return size.width >= 1000 && size.height >= 600
        }) { return "game" }
        var splash: CGWindowID?
        var hasWindow = false
        for window in windows {
            guard let owner = window[kCGWindowOwnerPID as String] as? pid_t else { return nil }
            guard owner == pid else { continue }
            hasWindow = true
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let size = CGRect(dictionaryRepresentation: bounds)?.size else { return nil }
            let visible = window[kCGWindowIsOnscreen as String] as? Bool == true
            // Wine also creates a hidden helper and menu bars on each display.
            // Keep unknown and minimized windows protected, including other Spaces.
            if !visible && (size == CGSize(width: 500, height: 500) ||
                (size.width >= 800 && (size.height == 30 || size.height == 33))) { continue }
            guard visible, size == CGSize(width: 854, height: 480), splash == nil,
                  let id = window[kCGWindowNumber as String] as? CGWindowID else { return nil }
            splash = id
        }
        if let splash { return "splash-\(splash)" }
        return hasWindow ? nil : "none"
    }
}

// Top-left at 1080p. A narrow strip covers the three 22 x 22 interiors and a small margin.
enum Tiles {
    static let crop = CGRect(x: 659, y: 622, width: 32, height: 128)
    static let rows = [16, 64, 112]

    // Input is the 32 x 128 BGRA strip only. Require a mix of saturated colours,
    // tiny sharp transitions and dark pixels in each tile.
    static let all = (1 << rows.count) - 1
    static func mask(_ bytes: UnsafePointer<UInt8>, stride: Int) -> Int {
        guard stride >= Int(crop.width) * 4 else { return 0 }
        var hits = 0
        for (index, row) in rows.enumerated() {
            var colorful = 0, dark = 0, edges = 0, red = 0, green = 0, blue = 0
            var speckles = 0
            for y in (row - 11)..<(row + 11) {
                let line = bytes + y * stride
                for x in 5..<27 {
                    let p = line + x * 4
                    let b = Int(p[0]), g = Int(p[1]), r = Int(p[2])
                    let hi = max(r, g, b)
                    if hi - min(r, g, b) > 65 { colorful += 1 }
                    if hi < 70 { dark += 1 }
                    if r > max(g, b) + 35 { red += 1 }
                    if g > max(b, r) + 35 { green += 1 }
                    if b > max(r, g) + 35 { blue += 1 }
                    if x > 5 {
                        let horizontal = abs(b - Int(p[-4])) + abs(g - Int(p[-3])) + abs(r - Int(p[-2]))
                        if horizontal > 115 { edges += 1 }
                        if horizontal > 60 && y > row - 11 {
                            let above = p - stride
                            let vertical = abs(b - Int(above[0])) + abs(g - Int(above[1])) + abs(r - Int(above[2]))
                            if vertical > 60 { speckles += 1 }
                        }
                    }
                }
            }
            // A scaled capture can soften sharp edges. For those tiles require
            // contrast in both axes and stronger evidence of all three colors.
            let leastColor = min(red, green, blue)
            let sharp = edges > 100 && dark > 25 && leastColor >= 10
            let filtered = speckles >= 90 && dark >= 80 && leastColor >= 20
            if colorful > 110, sharp || filtered {
                hits |= 1 << index
            }
        }
        return hits
    }

    static func match(_ bytes: UnsafePointer<UInt8>, stride: Int) -> Bool {
        mask(bytes, stride: stride) == all
    }
}

struct DialogueState {
    private var lastFull: TimeInterval?
    private var choice: Int?

    // The two unused rows fade shortly before the selected answer disappears.
    // A single tile can never open the panel, extend its deadline or change keys.
    mutating func observe(_ mask: Int, at time: TimeInterval) -> Int {
        if mask == Tiles.all {
            lastFull = time
            choice = nil
            return mask
        }
        if let lastFull, time - lastFull < 1.25, mask.nonzeroBitCount == 1,
           choice == nil || choice == mask {
            choice = mask
            return mask
        }
        self = DialogueState()
        return 0
    }
}
