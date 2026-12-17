import Foundation

@main enum DialogueTests {
    static func main() {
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
