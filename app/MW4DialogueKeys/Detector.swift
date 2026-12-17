import CoreGraphics
import Foundation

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
                    if x > 5 && abs(b - Int(p[-4])) + abs(g - Int(p[-3])) + abs(r - Int(p[-2])) > 115 {
                        edges += 1
                    }
                }
            }
            if colorful > 110, dark > 25, edges > 100, min(red, green, blue) >= 10 {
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
