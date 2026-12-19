import CoreGraphics
import PicoVimMac
import Testing

/// Shapes are checked by which points of a 10 × 20 cell they cover; the view
/// is flipped, so y grows downward.
struct BoxGlyphsTests {
    private let box = CGRect(x: 10, y: 40, width: 10, height: 20)

    private func covers(_ text: String, _ x: CGFloat, _ y: CGFloat) throws -> Bool {
        let shape = try #require(BoxGlyphs.shape(for: text, in: box, scale: 2))
        return shape.path.contains(CGPoint(x: box.minX + x, y: box.minY + y))
    }

    @Test func linesReachTheEdgesTheyJoin() throws {
        // ─ spans the cell's width at mid-height, and nothing above it.
        #expect(try covers("─", 0.1, 9.9))
        #expect(try covers("─", 9.9, 9.9))
        #expect(try !covers("─", 5, 2))
        // │ spans the full height, so rows join with no gap.
        #expect(try covers("│", 4.9, 0.1))
        #expect(try covers("│", 4.9, 19.9))
        // ┌ reaches right and down only.
        #expect(try covers("┌", 9.9, 9.9))
        #expect(try covers("┌", 4.9, 19.9))
        #expect(try !covers("┌", 0.1, 9.9))
        #expect(try !covers("┌", 4.9, 0.1))
        // ┼ reaches all four edges.
        for (x, y) in [(0.1, 9.9), (9.9, 9.9), (4.9, 0.1), (4.9, 19.9)] {
            #expect(try covers("┼", CGFloat(x), CGFloat(y)))
        }
    }

    @Test func heavyIsThickerAndDoubleLeavesAGap() throws {
        let light = try #require(BoxGlyphs.shape(for: "─", in: box, scale: 2)).path.boundingBox.height
        let heavy = try #require(BoxGlyphs.shape(for: "━", in: box, scale: 2)).path.boundingBox.height
        #expect(heavy == light * 2)
        // ═ has two strokes with nothing on the middle line between them.
        let double = try #require(BoxGlyphs.shape(for: "═", in: box, scale: 2)).path
        #expect(double.boundingBox.height > light * 2)
        #expect(!double.contains(CGPoint(x: box.midX, y: double.boundingBox.midY)))
        // ╔'s inner corner leaves the cell's centre empty.
        #expect(try !covers("╔", 5.2, 10.2))
        #expect(try covers("╔", 9.9, 9))
    }

    @Test func blocksAndShadesFillTheirPart() throws {
        #expect(try covers("▀", 5, 2))
        #expect(try !covers("▀", 5, 18))
        #expect(try covers("▄", 5, 18))
        #expect(try covers("█", 0.1, 0.1))
        #expect(try covers("▌", 2, 10))
        #expect(try !covers("▌", 8, 10))
        #expect(try covers("▗", 8, 18))
        #expect(try !covers("▗", 2, 2))
        let shade = try #require(BoxGlyphs.shape(for: "▒", in: box, scale: 2))
        #expect(shade.alpha == 0.5)
        #expect(shade.path.boundingBox == box)
    }

    @Test func powerlineSeparatorsFillTheCellHeight() throws {
        // The solid arrow: the left edge's full height and the tip at the middle right.
        #expect(try covers("\u{E0B0}", 0.2, 0.5))
        #expect(try covers("\u{E0B0}", 0.2, 19.5))
        #expect(try covers("\u{E0B0}", 9.5, 10))
        #expect(try !covers("\u{E0B0}", 9.5, 1))
        #expect(try covers("\u{E0B2}", 9.8, 0.5))
        #expect(try !covers("\u{E0B2}", 0.5, 1))
        // The slant: lower left filled, upper right empty.
        #expect(try covers("\u{E0B8}", 1, 18))
        #expect(try !covers("\u{E0B8}", 9, 2))
    }

    @Test func everyCoveredCharacterHasAShapeAndOthersDoNot() {
        for value in UInt32(0x2500)...0x259F {
            let text = String(Character(Unicode.Scalar(value)!))
            #expect(BoxGlyphs.shape(for: text, in: box, scale: 2) != nil, "U+\(String(value, radix: 16))")
        }
        for value in UInt32(0xE0B0)...0xE0BF {
            let text = String(Character(Unicode.Scalar(value)!))
            #expect(BoxGlyphs.shape(for: text, in: box, scale: 2) != nil, "U+\(String(value, radix: 16))")
        }
        for text in ["a", "é", "→", "─́", "🙂", "\u{E0C0}"] {
            #expect(BoxGlyphs.shape(for: text, in: box, scale: 2) == nil)
        }
    }
}
