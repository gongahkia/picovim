// Draws PicoVim's app icon into an .iconset folder for iconutil.
// Usage: swift Packaging/render-icon.swift OUTPUT.iconset
// The design is original: a dark editor tile with a mode line, two text
// lines and a block cursor. No third-party artwork is used.
import AppKit

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: render-icon.swift OUTPUT.iconset\n".utf8))
    exit(2)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
        blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

/// Drawn in a 1024-point space and scaled, so every size shares one design.
func draw(_ context: CGContext, size: Int) {
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)

    // Apple's grid: an 824-point tile centred in 1024, with a soft shadow.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
    context.addPath(shape)
    context.setFillColor(color(0x161b22))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(shape)
    context.clip()
    let gradient = CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: [color(0x2a3140), color(0x12161d)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(
        gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Text lines, as an editor shows them.
    let lines: [(x: CGFloat, y: CGFloat, width: CGFloat, hex: UInt32)] = [
        (190, 720, 300, 0x7aa2f7), (520, 720, 170, 0x9aa5b8),
        (250, 640, 380, 0x9ece6a),
        (250, 560, 220, 0xe0af68), (500, 560, 190, 0x9aa5b8),
        (190, 480, 160, 0x7aa2f7),
    ]
    for line in lines {
        let bar = CGRect(x: line.x, y: line.y, width: line.width, height: 44)
        context.addPath(CGPath(roundedRect: bar, cornerWidth: 22, cornerHeight: 22, transform: nil))
        context.setFillColor(color(line.hex, 0.9))
        context.fillPath()
    }

    // The block cursor, the one bright element.
    context.setFillColor(color(0x73daca))
    context.fill(CGRect(x: 380, y: 466, width: 64, height: 72))

    // Mode line along the bottom of the tile.
    context.setFillColor(color(0x73daca, 0.85))
    context.fill(CGRect(x: 100, y: 230, width: 824, height: 70))
    context.setFillColor(color(0x12161d, 0.9))
    context.addPath(
        CGPath(
            roundedRect: CGRect(x: 160, y: 250, width: 150, height: 30),
            cornerWidth: 15, cornerHeight: 15, transform: nil))
    context.fillPath()

    // A faint highlight on the top edge.
    context.setStrokeColor(color(0xffffff, 0.08))
    context.setLineWidth(6)
    context.addPath(
        CGPath(
            roundedRect: tile.insetBy(dx: 3, dy: 3), cornerWidth: 182, cornerHeight: 182,
            transform: nil))
    context.strokePath()
    context.restoreGState()
}

for points in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let pixels = points * factor
        guard
            let context = CGContext(
                data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { exit(1) }
        draw(context, size: pixels)
        let image = context.makeImage()!
        let name = factor == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        let rep = NSBitmapImageRep(cgImage: image)
        try rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}
