import Foundation
import PicoVimPresentation
import Testing

@testable import PicoVimCore

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

struct PresentationTests {
    private func event(_ name: String, _ fields: Value...) -> Value {
        .array([.string(name), .array(fields)])
    }

    private func frames(_ updates: [Value]) throws -> [Frame] {
        var grid = LineGrid()
        var result: [Frame] = []
        try grid.apply([event("grid_resize", .int(1), .int(16), .int(4))] + updates) { result.append($0) }
        return result
    }

    private var flush: Value { event("flush") }
    private var defaults: Value { event("default_colors_set", .int(0xeeeeee), .int(0x222222), .int(0xabcdef)) }

    @Test func viewportRoundingUsesIntegerBackingPixels() {
        for scale: CGFloat in [1, 1.25, 1.5, 2, 3] {
            let geometry = GridGeometry(advance: 8.2, ascent: 11.3, descent: 3.1, leading: 1, scale: scale)
            let size = GridSize(columns: 175, rows: 41)
            let viewport = geometry.viewport(for: size)
            #expect(geometry.grid(for: viewport) == size)
            let smaller = CGSize(width: viewport.width - geometry.pixel, height: viewport.height - geometry.pixel)
            #expect(geometry.grid(for: smaller) == GridSize(columns: 174, rows: 40))
            let rect = geometry.rect(row: 40, column: 173, width: 2)
            #expect(abs(rect.maxX + geometry.inset - viewport.width) < 1e-8)
            #expect(abs(rect.maxY + geometry.inset - viewport.height) < 1e-8)
            for value in [rect.minX, rect.minY, rect.width, rect.height, geometry.baseline] {
                #expect(abs(value * scale - (value * scale).rounded()) < 1e-8)
            }
            #expect(geometry.baseline >= 11.3)
            #expect(geometry.cell.height - geometry.baseline >= 3.1)
        }
    }

    @Test func viewportBoundsAreSafeForNeovimAndTheReducer() throws {
        let geometry = GridGeometry(advance: .nan, ascent: 0, descent: -5, leading: .infinity, scale: 0)
        #expect(geometry.cell == CGSize(width: 1, height: 1))
        #expect(geometry.grid(for: .zero) == GridSize(columns: 12, rows: 3))
        let invalid = geometry.grid(for: .init(width: -1, height: CGFloat.nan))
        #expect(invalid.columns == 12 && invalid.rows == 3)
        let large = geometry.grid(for: .init(width: CGFloat.greatestFiniteMagnitude, height: 1e90))
        #expect(large.columns == 8192 && large.rows == 128)
        try LineGrid.validateSize(width: large.columns, height: large.rows)
        let tall = GridSize(columns: .min, rows: .max)
        #expect(tall.columns == 12 && tall.rows == 8192)
    }

    @Test func fallbackBackgroundReplacesMissingDefaultEverywhere() throws {
        // transparent.nvim: Neovim reports no default background.
        let updates = try frames([
            event("default_colors_set", .int(0xd8dee9), .int(-1), .int(-1)),
            event("hl_attr_define", .int(2), .map(["reverse": .bool(true)])),
            event("hl_attr_define", .int(3), .map(["background": .int(0x3b4252)])), flush,
        ])
        let frame = try #require(updates.last)
        let plain = Palette(frame)
        #expect(plain.normal.background == 0)
        let nord = Palette(frame, background: 0x2e3440)
        #expect(nord.normal.background == 0x2e3440)
        #expect(nord[2].foreground == 0x2e3440, "reverse video uses the fallback")
        #expect(nord[3].background == 0x3b4252, "own colours stay")
        #expect(Palette(frame, background: -5).normal.background == 0)
        let screen = Screen(frame, palette: nord)
        #expect(screen.palette.normal.background == 0x2e3440 && screen.frame.sequence == frame.sequence)

        // What Neovim actually sends for a cleared Normal with a dark
        // 'background': black. The view passes the fallback only when the
        // title observer says Normal has no background, so it must win.
        let reported = try #require(
            try frames([
                event("default_colors_set", .int(0xd8dee9), .int(0), .int(0xff0000)),
                event("hl_attr_define", .int(2), .map(["reverse": .bool(true)])), flush,
            ]).last)
        #expect(Palette(reported).normal.background == 0, "without a fallback, Neovim's report stands")
        let overridden = Palette(reported, background: 0x2e3440)
        #expect(overridden.normal.background == 0x2e3440)
        #expect(overridden[0] == overridden.normal, "plain text and empty cells, highlight 0, use it too")
        #expect(overridden[2].foreground == 0x2e3440, "reverse video under transparent.nvim")
        #expect(overridden.normal.foreground == 0xd8dee9 && overridden.normal.special == 0xff0000)
    }

    @Test func paletteTracksDefaultsRedefinitionsAndSkippedFlushes() throws {
        let updates = try frames([
            defaults,
            event("hl_attr_define", .int(2), .map(["foreground": .int(0x112233), "reverse": .bool(true)])),
            event("grid_line", .int(1), .int(1), .int(0), .array([.array([.string("A"), .int(2)])])), flush,
            event("grid_line", .int(1), .int(2), .int(0), .array([.array([.string("B"), .int(0)])])),
            event("default_colors_set", .int(0), .int(0xeeeeee), .int(0x990000)), flush,
            event("grid_cursor_goto", .int(1), .int(1), .int(0)), flush,
            event("hl_attr_define", .int(2), .map(["special": .int(42), "underline": .bool(true)])), flush,
        ])
        let first = try #require(Screen(updates[0]))
        #expect(first.palette[2].foreground == 0x222222)
        #expect(first.palette[2].background == 0x112233)
        #expect(first.palette[2].special == 0xabcdef)
        #expect(first.palette[777] == first.palette.normal)
        let latest = try #require(Screen(updates[2], replacing: first))
        #expect(latest.palette[2].foreground == 0xeeeeee)
        #expect(latest.palette[2].special == 0x990000)
        #expect(latest.frame.rows[2][0].text == "B" && first.frame.rows[2][0].text == " ")
        #expect(Screen(updates[1], replacing: latest) == nil)
        #expect(Screen(updates[2], replacing: latest) == nil)
        let changed = try #require(Screen(updates[3], replacing: latest))
        #expect(changed.palette[2].foreground == 0)
        #expect(changed.palette[2].background == 0xeeeeee)
        #expect(changed.palette[2].special == 42)
        #expect(changed.palette[2].underline == .single)
    }

    @Test func decorationsAndMissingColorsUseNeovimDefaults() throws {
        let flags = ["bold", "italic", "strikethrough", "overline", "dim", "conceal"]
        let variants: [(String, Style.Underline)] = [
            ("underline", .single), ("undercurl", .curl), ("underdouble", .double),
            ("underdotted", .dotted), ("underdashed", .dashed),
        ]
        let events = variants.enumerated().map { index, pair in
            var properties = Dictionary(uniqueKeysWithValues: flags.map { ($0, Value.bool(true)) })
            properties[pair.0] = .bool(true)
            properties["background"] = .int(-1)
            return event("hl_attr_define", .int(index + 1), .map(properties))
        }
        let screen = try #require(Screen(frames([defaults] + events + [flush])[0]))
        for (index, variant) in variants.enumerated() {
            let style = screen.palette[index + 1]
            #expect(style.bold && style.italic && style.strikethrough && style.overline && style.dim && style.concealed)
            #expect(style.underline == variant.1)
            #expect(style.background == 0x222222 && style.special == 0xabcdef)
        }
    }

    @Test func textOriginsFollowNeovimCellsIncludingWideContinuations() throws {
        let cells: [Value] = [
            .array([.string("A"), .int(4)]), .array([.string("B")]), .array([.string("!"), .int(2)]),
            .array([.string("界")]), .array([.string("")]), .array([.string("e\u{301}")]),
            .array([.string("🙂")]), .array([.string("")]), .array([.string("\u{e0b0}")]),
            .array([.string("X")]), .array([.string(" ")]), .array([.string("Y")]),
        ]
        let snapshot = try frames([
            event("grid_line", .int(1), .int(0), .int(0), .array(cells)),
            event("hl_attr_define", .int(4), .map(["bold": .bool(true)])), flush,
        ])[0]
        let screen = try #require(Screen(snapshot))
        var highlights: [Range<Int>] = []
        screen.forEachRun(in: 0) { range, _ in highlights.append(range) }
        #expect(highlights == [0..<2, 2..<12, 12..<16])
        var runs: [Screen.TextRun] = []
        screen.forEachText(in: 0) { runs.append($0) }
        #expect(runs.map(\.columns) == [0..<2, 2..<3, 3..<5, 5..<6, 6..<8, 8..<9, 9..<12])
        #expect(runs.map(\.ascii) == [true, true, false, false, false, false, true])
        #expect(runs.first?.style.bold == true)
        #expect(Array(snapshot.rows[0][5].text.utf8) == [101, 204, 129])
        screen.forEachText(in: 1) { _ in Issue.record("blank row emitted text") }
    }

    @Test func cursorTableIndexControlsGeometryAndVisibility() throws {
        let modes: Value = .array([
            .map([:]),
            .map(["cursor_shape": .string("vertical"), "cell_percentage": .int(25), "attr_id": .int(4)]),
            .map(["cursor_shape": .string("horizontal"), "cell_percentage": .int(20)]),
        ])
        let updates = try frames([
            defaults, event("mode_info_set", .bool(true), modes),
            event("hl_attr_define", .int(4), .map(["background": .int(0xabcdef)])),
            event(
                "grid_line", .int(1), .int(2), .int(3),
                .array([
                    .array([.string("界"), .int(4)]), .array([.string("")]),
                ])),
            event("grid_cursor_goto", .int(1), .int(2), .int(3)), flush,
            event("mode_change", .string("custom"), .int(1)), flush,
            event("mode_change", .string("custom"), .int(2)), flush,
            event("busy_start"), flush, event("busy_stop"), flush,
            event("mode_info_set", .bool(false), modes), flush,
            event("mode_info_set", .bool(true), modes), event("mode_change", .string("future"), .int(999)), flush,
        ])
        let geometry = GridGeometry(advance: 8, ascent: 15, descent: 5, leading: 0, scale: 2)
        let block = try #require(Screen(updates[0])?.cursor)
        #expect(block.width == 2 && block.background == 0xeeeeee && block.foreground == 0xabcdef)
        #expect(geometry.cursorRect(block) == CGRect(x: 28, y: 44, width: 16, height: 20))
        let vertical = try #require(Screen(updates[1])?.cursor)
        #expect(vertical.background == 0xabcdef && vertical.foreground == 0xeeeeee)
        #expect(geometry.cursorRect(vertical) == CGRect(x: 28, y: 44, width: 2, height: 20))
        let horizontal = try #require(Screen(updates[2])?.cursor)
        #expect(geometry.cursorRect(horizontal) == CGRect(x: 28, y: 60, width: 16, height: 4))
        #expect(Screen(updates[3])?.cursor == nil)
        #expect(Screen(updates[4])?.cursor?.style.shape == .horizontal)
        #expect(Screen(updates[5])?.cursor?.style.shape == .block)
        #expect(Screen(updates[6])?.cursor?.style.shape == .block)
    }

    @Test func invalidEventsFailButUnknownPropertiesFallBack() throws {
        for invalid in [
            event("hl_attr_define", .int(-1), .map([:])), event("mode_change", .string("x"), .int(-1)),
            event("mode_info_set", .bool(true), .array([.int(1)])),
            event("mode_info_set", .bool(true), .array([.map(["cell_percentage": .int(-1)])])),
            event("option_set", .string("linespace"), .string("oops")),
        ] {
            #expect(throws: NeovimError.self) { try frames([invalid, flush]) }
        }
        let snapshot = try frames([
            event("mode_info_set", .bool(true), .array([.map(["cursor_shape": .string("future")])])),
            event("option_set", .string("guifont"), .string("Menlo:h14")),
            event("option_set", .string("linespace"), .int(2)), event("future"), flush,
        ])[0]
        #expect(snapshot.cursorStyle.shape == .block)
        #expect(snapshot.guiFont == "Menlo:h14" && snapshot.lineSpace == 2)
        #expect(snapshot.mouseHide)
        let shown = try frames([event("option_set", .string("mousehide"), .bool(false)), flush])[0]
        #expect(!shown.mouseHide)
    }
}
