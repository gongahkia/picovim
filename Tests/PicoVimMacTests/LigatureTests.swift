import AppKit
import CoreText
import PicoVimMac
import Testing

struct LigatureTests {
    private func advance(_ font: CTFont) -> CGFloat {
        var glyph = CGGlyph(0)
        var character = UniChar(77)
        _ = CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)
        var size = CGSize.zero
        _ = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &size, 1)
        return size.width
    }

    @Test func aFontWithoutLigaturesShapesOneGlyphPerColumn() throws {
        let font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular) as CTFont
        let text = "a -> b != c"
        let run = try #require(Ligatures.shape(text, font: font, advance: advance(font)))
        #expect(run.map(\.column) == Array(0..<text.count))
        #expect(run.allSatisfy { abs($0.offset) < 0.01 })
    }

    /// Only where a ligature font is installed: the glyphs change, and every
    /// glyph still starts in the column of its first character.
    @Test func aLigatureFontKeepsGlyphsOnTheirColumns() throws {
        let candidates = ["Fira Code", "JetBrains Mono", "Cascadia Code", "Iosevka NF", "Iosevka"]
        guard let font = candidates.lazy.compactMap({ NSFont(name: $0, size: 14) }).first.map({ $0 as CTFont })
        else { return }
        let text = "x != y -> z"
        let run = try #require(Ligatures.shape(text, font: font, advance: advance(font)))
        #expect(run.map(\.column) == run.map(\.column).sorted())
        #expect(run.allSatisfy { (0..<text.count).contains($0.column) && abs($0.offset) < advance(font) * 2 })
        let plain = text.utf16.map { character -> CGGlyph in
            var glyph = CGGlyph(0)
            var unit = character
            _ = CTFontGetGlyphsForCharacters(font, &unit, &glyph, 1)
            return glyph
        }
        #expect(run.map(\.glyph) != plain)
    }
}
