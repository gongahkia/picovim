// Draws PicoVim's app icon into an .iconset folder for iconutil. The drawing
// itself is Sources/PicoVimPresentation/AppIcon.swift; Scripts/bundle-macos
// compiles the two together. No third-party artwork is used.
import AppKit

@main
struct RenderIcon {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            FileHandle.standardError.write(Data("usage: render-icon OUTPUT.iconset\n".utf8))
            exit(2)
        }
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for factor in [1, 2] {
                let pixels = points * factor
                guard
                    let context = CGContext(
                        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { exit(1) }
                AppIcon.bundled.draw(in: context, size: CGFloat(pixels))
                let name = factor == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
                let image = NSBitmapImageRep(cgImage: context.makeImage()!)
                try image.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
            }
        }
    }
}
