#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// The app icon: a "p" made of a stem and a block cursor. The design is
/// PicoVim's own. `Packaging/render-icon.swift` compiles this file too, so
/// the bundle, the Dock and Settings share one drawing.
package struct AppIcon: Equatable, Sendable {
    package enum Colors: String, Sendable, CaseIterable {
        case ocean, lagoon, moss, honey, coral, rose, iris, graphite

        package var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

        /// 0xRRGGBB values.
        func palette(dark: Bool) -> Palette {
            switch (self, dark) {
            case (.ocean, false): Palette(stem: 0x14284B, block: 0x2F7CF6)
            case (.ocean, true): Palette(top: 0x1F304F, bottom: 0x101A2E, stem: 0xEAF1FF, block: 0x4C93FF)
            case (.lagoon, false): Palette(stem: 0x10343A, block: 0x12A5A5)
            case (.lagoon, true): Palette(top: 0x193B41, bottom: 0x0C2024, stem: 0xE4F7F6, block: 0x2CC7C2)
            case (.moss, false): Palette(stem: 0x21301F, block: 0x6BA539)
            case (.moss, true): Palette(top: 0x2A3923, bottom: 0x151D11, stem: 0xF0F6E8, block: 0x93CC5B)
            case (.honey, false): Palette(stem: 0x3A2A0C, block: 0xF2AE1C)
            case (.honey, true): Palette(top: 0x403319, bottom: 0x211A0B, stem: 0xFFF6E0, block: 0xF9C038)
            case (.coral, false): Palette(stem: 0x40201B, block: 0xF2654A)
            case (.coral, true): Palette(top: 0x462822, bottom: 0x251411, stem: 0xFFEDE8, block: 0xFF7D62)
            case (.rose, false): Palette(stem: 0x3D1A2C, block: 0xE64980)
            case (.rose, true): Palette(top: 0x432133, bottom: 0x230F1A, stem: 0xFFEAF2, block: 0xFF6B9D)
            case (.iris, false): Palette(stem: 0x2A2150, block: 0x7A5AF5)
            case (.iris, true): Palette(top: 0x2F2850, bottom: 0x17132A, stem: 0xF0ECFF, block: 0x9B80FF)
            case (.graphite, false): Palette(stem: 0x1F2226, block: 0x9AA1AA)
            case (.graphite, true): Palette(top: 0x33363C, bottom: 0x1B1D21, stem: 0xF3F4F6, block: 0x8A919B)
            }
        }
    }

    /// Light, dark, or whichever macOS is using.
    package enum Theme: String, Sendable, CaseIterable {
        case automatic, light, dark

        package var title: String {
            switch self {
            case .automatic: "Match macOS"
            case .light: "Light"
            case .dark: "Dark"
            }
        }

        package func isDark(system: Bool) -> Bool { self == .automatic ? system : self == .dark }
    }

    struct Palette: Equatable {
        var top: UInt32 = 0xFFFFFF
        var bottom: UInt32 = 0xF1F2F4
        let stem: UInt32
        let block: UInt32
    }

    package var colors: Colors
    package var dark: Bool

    /// What the app bundle holds, and so what Finder shows.
    package static let bundled = AppIcon(colors: .ocean, dark: false)

    package init(colors: Colors, dark: Bool) {
        self.colors = colors
        self.dark = dark
    }

    #if canImport(CoreGraphics)
        /// Drawn in a 1024-point space and scaled, so every size is one design.
        package func draw(in context: CGContext, size: CGFloat) {
            func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
                CGColor(
                    srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
                    blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
            }
            func fill(_ rect: CGRect, radius: CGFloat, _ hex: UInt32) {
                context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.setFillColor(color(hex))
                context.fillPath()
            }
            let palette = colors.palette(dark: dark)
            context.saveGState()
            defer { context.restoreGState() }
            context.scaleBy(x: size / 1024, y: size / 1024)

            // Apple's grid: an 824-point tile centred in 1024, with a soft shadow.
            // Shadows ignore the context's scale, so theirs is applied here.
            let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
            context.saveGState()
            context.setShadow(
                offset: CGSize(width: 0, height: -10 * size / 1024), blur: 24 * size / 1024, color: color(0, 0.28))
            fill(tile, radius: 185, palette.bottom)
            context.restoreGState()
            context.saveGState()
            context.addPath(CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil))
            context.clip()
            if let space = CGColorSpace(name: CGColorSpace.sRGB),
                let gradient = CGGradient(
                    colorsSpace: space, colors: [color(palette.top), color(palette.bottom)] as CFArray,
                    locations: [0, 1])
            {
                context.drawLinearGradient(
                    gradient, start: CGPoint(x: 512, y: tile.maxY), end: CGPoint(x: 512, y: tile.minY), options: [])
            }
            context.restoreGState()

            fill(CGRect(x: 330, y: 262, width: 92, height: 500), radius: 30, palette.stem)
            fill(CGRect(x: 454, y: 492, width: 240, height: 270), radius: 44, palette.block)
        }
    #endif
}
