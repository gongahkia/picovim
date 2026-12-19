import AppKit
import CoreFoundation
import CoreText
import PicoVimCore
import PicoVimPresentation

/// The preferred font, used when `guifont` is empty or unavailable, and a
/// per-window zoom in points.
package struct Typography: Equatable, Sendable {
    package var name: String
    package var size: Double
    package var zoom: Double
    /// NSFontManager weight: 3 light, 5 regular, 6 medium, 8 semibold, 9 bold.
    package var weight: Int
    package var padding: Double

    package init(name: String = "", size: Double = 14, zoom: Double = 0, weight: Int = 5, padding: Double = 4) {
        self.name = name
        self.size = size
        self.zoom = zoom
        self.weight = min(max(weight, 1), 14)
        self.padding = min(max(padding.isFinite ? padding : 4, 0), 40)
    }

    package static func weight(_ value: Preferences.FontWeight) -> Int {
        switch value {
        case .light: 3
        case .regular: 5
        case .medium: 6
        case .semibold: 8
        case .bold: 9
        }
    }
}

/// Font-dependent data lives for one guifont selection. Backing scale changes
/// only recompute the device-aligned cell metrics.
@MainActor
final class GridFont {
    private struct Face {
        let font: CTFont
        let ascii: [CGGlyph]

        init(_ font: CTFont) {
            self.font = font
            let characters = (32...126).map { UniChar($0) }
            var glyphs = [CGGlyph](repeating: 0, count: characters.count)
            _ = CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count)
            ascii = glyphs
        }
    }

    private struct Key: Hashable {
        let face: Int
        let text: String
    }

    private let faces: [Face]
    let base: NSFont
    private let advance: CGFloat
    private var lines: [Key: CTLine] = [:]
    private var glyphs: [CGGlyph] = []
    private var positions: [CGPoint] = []
    private lazy var symbols: NSFont? = {
        let size = CTFontGetSize(faces[0].font)
        return NSFont(name: "SymbolsNFM", size: size) ?? NSFont(name: "Symbols Nerd Font Mono", size: size)
    }()

    init(option: String, typography: Typography = Typography()) {
        base = Self.select(option, typography: typography)
        let font = base as CTFont
        let face = Face(font)
        let variants: [CTFontSymbolicTraits] = [.traitBold, .traitItalic, [.traitBold, .traitItalic]]
        faces =
            [face]
            + variants.map {
                Face(CTFontCreateCopyWithSymbolicTraits(font, 0, nil, $0, $0) ?? font)
            }
        var glyph = face.ascii[77 - 32]  // M
        var size = CGSize.zero
        _ = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &size, 1)
        advance = size.width > 0 ? size.width : CTFontGetSize(font) * 0.6
    }

    /// `guifont` wins over the preferred font. Zoom applies to either size.
    static func select(_ option: String, typography: Typography = Typography()) -> NSFont {
        let range = 6.0...96.0
        var pointSize = range.contains(typography.size) ? typography.size : 14
        var families: [String] = []
        for candidate in option.split(separator: ",") {
            let fields = candidate.split(separator: ":")
            guard let name = fields.first else { continue }
            for field in fields.dropFirst() where field.hasPrefix("h") {
                if let value = Double(field.dropFirst()), range.contains(value) { pointSize = value }
            }
            families.append(
                String(name).replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "\\ ", with: " "))
        }
        if !typography.name.isEmpty { families.append(typography.name) }
        let size = CGFloat(min(range.upperBound, max(range.lowerBound, pointSize + typography.zoom)))
        let manager = NSFontManager.shared
        for family in families {
            // A weighted face of the family first, so "Medium" works with a family name.
            if typography.weight != 5,
                let weighted = manager.font(withFamily: family, traits: [], weight: typography.weight, size: size)
            {
                return weighted
            }
            if let selected = NSFont(name: family, size: size)
                ?? manager.font(withFamily: family, traits: [], weight: 5, size: size)
            {
                return selected
            }
        }
        let system: NSFont.Weight =
            switch typography.weight {
            case ...3: .light
            case 6: .medium
            case 7...8: .semibold
            case 9...: .bold
            default: .regular
            }
        return NSFont.monospacedSystemFont(ofSize: size, weight: system)
    }

    private func clusterFont(_ text: String, face: Int) -> CTFont {
        let primary = faces[face].font
        // Prefer an explicitly selected patched font. Private-use scalars have
        // no universal meaning for the system's automatic fallback cascade.
        guard let first = text.unicodeScalars.first, first.properties.generalCategory == .privateUse,
            !CFCharacterSetIsLongCharacterMember(CTFontCopyCharacterSet(primary), first.value),
            let symbols, symbols.coveredCharacterSet.contains(first)
        else { return primary }
        return symbols as CTFont
    }

    func metrics(scale: CGFloat, lineSpace: Int, padding: Double = 4) -> GridGeometry {
        let font = faces[0].font
        return GridGeometry(
            advance: advance, ascent: CTFontGetAscent(font), descent: CTFontGetDescent(font),
            leading: CTFontGetLeading(font) + 1, scale: scale, lineSpace: lineSpace, inset: CGFloat(padding))
    }

    /// Position every ASCII glyph explicitly. Font advances, kerning and
    /// ligatures must never displace the next Neovim cell.
    func draw(
        cells: [Frame.Cell], columns: Range<Int>, ascii: Bool, style: Style,
        box: CGRect, geometry: GridGeometry, context: CGContext
    ) {
        let index = (style.bold ? 1 : 0) + (style.italic ? 2 : 0)
        let face = faces[index]
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: box)
        if !ascii, let shape = BoxGlyphs.shape(for: cells[columns.lowerBound].text, in: box, scale: geometry.scale) {
            // The renderer has set the colour and any dimming alpha.
            if shape.alpha < 1 { context.setAlpha(shape.alpha * (style.dim ? 0.5 : 1)) }
            context.addPath(shape.path)
            context.fillPath()
            return
        }
        context.translateBy(x: box.minX, y: box.minY + geometry.baseline)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        if ascii {
            glyphs.removeAll(keepingCapacity: true)
            positions.removeAll(keepingCapacity: true)
            for column in columns {
                let byte = cells[column].text.utf8.first ?? 32
                let glyph = face.ascii[Int(byte) - 32]
                let x = CGFloat(column - columns.lowerBound) * geometry.cell.width
                if glyph == 0 {
                    context.saveGState()
                    context.translateBy(x: x, y: 0)
                    drawCluster(
                        cells[column].text, face: index, width: geometry.cell.width, geometry: geometry,
                        context: context)
                    context.restoreGState()
                } else {
                    glyphs.append(glyph)
                    positions.append(CGPoint(x: x, y: 0))
                }
            }
            if !glyphs.isEmpty {
                CTFontDrawGlyphs(face.font, glyphs, positions, glyphs.count, context)
            }
        } else {
            drawCluster(
                cells[columns.lowerBound].text, face: index, width: box.width, geometry: geometry, context: context)
        }
    }

    /// Core Text supplies shaping and font fallback within one Neovim cluster,
    /// including combining marks and color emoji. Reuse lines across colors.
    private func drawCluster(
        _ text: String, face: Int, width: CGFloat, geometry: GridGeometry, context: CGContext
    ) {
        let key = Key(face: face, text: text)
        let line: CTLine
        if let cached = lines[key] {
            line = cached
        } else {
            let attributed = NSAttributedString(
                string: text,
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): clusterFont(text, face: face),
                    NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
                ])
            line = CTLineCreateWithAttributedString(attributed as CFAttributedString)
            if text.utf8.count <= 128 {
                if lines.count >= 512 { lines.removeAll(keepingCapacity: true) }
                lines[key] = line
            }
        }
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let natural = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let fit = min(
            1, width / max(1, natural), geometry.baseline / max(1, ascent),
            (geometry.cell.height - geometry.baseline) / max(1, descent))
        context.translateBy(x: max(0, (width - natural * fit) / 2), y: 0)
        context.scaleBy(x: fit, y: fit)
        context.textPosition = .zero
        CTLineDraw(line, context)
    }
}
