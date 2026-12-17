// Classic icon for builds with just Command Line Tools. The source PNG is the
// full-bleed Default rendition of AppIcon.icon exported by Icon Composer.
import AppKit

let source = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
guard let file = CGImageSourceCreateWithURL(source as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(file, 0, nil) else {
    throw CocoaError(.fileReadCorruptFile)
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = points * scale
        let edge = CGFloat(px)
        let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let inset = (edge * 100 / 1024).rounded()
        let rect = CGRect(x: 0, y: 0, width: edge, height: edge).insetBy(dx: inset, dy: inset)
        ctx.interpolationQuality = .high
        ctx.setShadow(offset: CGSize(width: 0, height: -edge * 0.01), blur: edge * 0.025,
                      color: CGColor(gray: 0, alpha: 0.24))
        ctx.draw(image, in: rect)
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        try rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}
