import CoreGraphics
import Foundation

@main enum DialogueTests {
    static func main() {
        func window(_ width: CGFloat, _ height: CGFloat, visible: Bool = true, pid: pid_t = 42) -> [String: Any] {
            [kCGWindowOwnerPID as String: pid,
             kCGWindowNumber as String: CGWindowID(7),
             kCGWindowIsOnscreen as String: visible,
             kCGWindowBounds as String: CGRect(x: 0, y: 0, width: width, height: height).dictionaryRepresentation]
        }
        let splash = window(854, 480)
        let hidden = window(500, 500, visible: false)
        precondition(MW4StartupWindow.status([], pid: 42) == nil)
        precondition(MW4StartupWindow.status([window(854, 480, pid: 3)], pid: 42) == "none")
        precondition(MW4StartupWindow.status([splash, hidden], pid: 42) == "splash-7")
        let bars = [window(1920, 30, visible: false), window(1728, 33, visible: false)]
        precondition(MW4StartupWindow.status([splash, hidden] + bars, pid: 42) == "splash-7")
        precondition(MW4StartupWindow.status(bars, pid: 42) == nil)
        let full = window(2560, 1440)
        precondition(MW4StartupWindow.status([window(2560, 30), full, hidden], pid: 42) == "game")
        precondition(MW4StartupWindow.status([splash, full], pid: 42) == "game")
        precondition(MW4StartupWindow.status([splash, window(1920, 1080, pid: 3)], pid: 42) == "splash-7")
        for other in [window(1024, 768, visible: false), window(800, 600), window(1920, 30),
                      window(1728, 34, visible: false), window(400, 30, visible: false),
                      window(854, 480, visible: false), splash, [:]] {
            precondition(MW4StartupWindow.status([splash, other], pid: 42) == nil)
        }
        print("PASS MW4 startup detects only the known splash and protects game windows across Spaces")

        let stride = 160 // include row padding, as CVPixelBuffer can do
        var pixels = [UInt8](repeating: 0, count: stride * 128)
        func matches() -> Bool {
            pixels.withUnsafeBufferPointer { Tiles.match($0.baseAddress!, stride: stride) }
        }
        func paint(_ row: Int, noise: Bool) {
            for y in row-11..<row+11 {
                for x in 5..<27 {
                    let base = y * stride + x * 4
                    let phase = (x + y * 3) % 4
                    for c in 0..<3 {
                        pixels[base + c] = noise ? (phase == c ? 224 : 8) : (x % 2 == 0 ? 0 : 250)
                    }
                    pixels[base + 3] = 255
                }
            }
        }
        precondition(!matches())
        for row in Tiles.rows { paint(row, noise: false) }
        precondition(!matches(), "Monochrome text must stay visible")
        for (n, row) in Tiles.rows.enumerated() {
            paint(row, noise: true)
            precondition(matches() == (n == 2))
        }
        for row in Tiles.rows {
            paint(row, noise: false)
            precondition(!matches(), "A partial match must hide the labels")
            paint(row, noise: true)
        }
        // Filtering the 1440p strip down to 32 x 128 softens the speckles.
        // Distinguish them from colored stripes with the same contrast.
        func paintFiltered(_ row: Int, stripes: Bool = false) {
            var seed = UInt32(row)
            for y in row-11..<row+11 {
                for x in 5..<27 {
                    seed = seed &* 1664525 &+ 1013904223
                    let channel = stripes ? (x.isMultiple(of: 2) ? x % 3 : 3) : Int(seed >> 29)
                    for c in 0..<3 { pixels[y * stride + x * 4 + c] = channel == c ? 88 : 0 }
                }
            }
        }
        for row in Tiles.rows { paintFiltered(row) }
        precondition(matches(), "Filtered dialogue at 1440p")
        for row in Tiles.rows {
            paintFiltered(row, stripes: true)
            precondition(!matches(), "Colored stripes are not dialogue noise")
            paintFiltered(row)
        }
        print("PASS MW4 recognizes filtered dialogue and rejects colored stripes")
        precondition(!pixels.withUnsafeBufferPointer { Tiles.match($0.baseAddress!, stride: 32) })
        for single in [1, 2, 4] {
            var state = DialogueState()
            precondition(state.observe(single, at: 0) == 0)
            precondition(state.observe(Tiles.all, at: 1) == Tiles.all)
            precondition(state.observe(single, at: 1.3) == single)
            precondition(state.observe(single, at: 1.9) == single)
            precondition(state.observe(single, at: 2.3) == 0, "Partial matches cannot renew the deadline")
            precondition(state.observe(Tiles.all, at: 3) == Tiles.all)
            precondition(state.observe(single, at: 3.25) == single)
            precondition(state.observe(single == 1 ? 2 : 1, at: 3.5) == 0)
            precondition(state.observe(single, at: 3.75) == 0)
            precondition(state.observe(Tiles.all, at: 4) == Tiles.all)
            precondition(state.observe(0, at: 4.25) == 0)
            precondition(state.observe(single, at: 4.5) == 0)
        }
        print("PASS MW4 selected key follows a full dialogue only and clears on expiry, change or dismissal")
        print("PASS MW4 dialogue accepts three noisy tiles and rejects partial matches, text and bad strides")
    }
}
