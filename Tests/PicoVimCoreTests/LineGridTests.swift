import Testing

@testable import PicoVimCore

struct LineGridTests {
    private func group(_ name: String, _ tuples: [Value]...) -> Value {
        .array([.string(name)] + tuples.map(Value.array))
    }

    private func line(_ row: Int, _ column: Int, _ cells: [Value]...) -> [Value] {
        [.int(1), .int(row), .int(column), .array(cells.map(Value.array)), .bool(false)]
    }

    private var resize: Value { group("grid_resize", [.int(1), .int(5), .int(3)]) }
    private var flush: Value { group("flush", []) }

    @Test func publishesExactlyAtFlushAcrossBatches() throws {
        var grid = LineGrid()
        var frames: [Frame] = []
        try grid.apply([
            resize, group("grid_line", line(0, 0, [.string("a"), .int(2), .int(5)])),
        ]) { frames.append($0) }
        #expect(frames.isEmpty)
        try grid.apply([
            group("future_event", [.int(4)]),
            group(
                "grid_line", line(0, 1, [.string("界"), .int(7)], [.string("")], [.string("e\u{301}")]),
                line(1, 0, [.string("x"), .int(1)], [.string(" "), .int(0), .int(0)], [.string("y")])),
            group("grid_cursor_goto", [.int(1), .int(1), .int(2), .null]),
            flush, group("grid_clear", [.int(1)]), group("flush", [], []),
            group("grid_line", line(1, 3, [.string("z"), .int(4)])),
        ]) { frames.append($0) }
        try #require(frames.count == 3)
        #expect(frames.map(\.sequence) == [1, 2, 3])
        #expect(frames[0].rows[0].map(\.text) == ["a", "界", "", "e\u{301}", "a"])
        #expect(frames[0].rows[0].map(\.highlight) == [2, 7, 7, 7, 2])
        #expect(frames[0].rows[1][0].text == "x")
        #expect(frames[0].rows[1][1].text == "y")
        #expect(frames[0].cursor == .init(row: 1, column: 2))
        #expect(frames[1].rows.joined().allSatisfy { $0 == .blank })
        #expect(frames[2].rows[1][3] == .blank)
    }

    @Test func scrollsOnlyTheSpecifiedRectangleWithoutOverwritingSource() throws {
        var grid = LineGrid()
        var frames: [Frame] = []
        try grid.apply([
            resize,
            group(
                "grid_line", line(0, 0, [.string("a"), .int(1), .int(5)]),
                line(1, 0, [.string("b"), .int(2), .int(5)]),
                line(2, 0, [.string("c"), .int(3), .int(5)])),
            group("grid_scroll", [1, 0, 3, 1, 4, -1, 0].map(Value.int)),
            group("grid_line", line(0, 1, [.string("x"), .int(4), .int(3)])), flush,
            group("grid_scroll", [1, 0, 3, 0, 5, 1, 0].map(Value.int)),
            group("grid_line", line(2, 0, [.string("y"), .int(5), .int(5)])), flush,
        ]) { frames.append($0) }
        try #require(frames.count == 2)
        #expect(frames[0].rows.map { $0.map(\.text).joined() } == ["axxxa", "baaab", "cbbbc"])
        #expect(frames[1].rows.map { $0.map(\.text).joined() } == ["baaab", "cbbbc", "yyyyy"])
        #expect(frames[1].rows[1][2].highlight == 2)
    }

    @Test func preservesStylesAndClipsOnResize() throws {
        var grid = LineGrid()
        var frames: [Frame] = []
        try grid.apply([
            resize, group("default_colors_set", [.int(1), .int(2), .int(3)]),
            group("hl_attr_define", [.int(5), .map(["bold": .bool(true), "background": .int(6)])]),
            group("mode_change", [.string("insert"), .int(2)]),
            group("grid_line", line(0, 0, [.string("x"), .int(5), .int(4)])),
            group("grid_cursor_goto", [.int(1), .int(2), .int(4)]), flush,
            group("grid_resize", [.int(1), .int(2), .int(4)]), flush,
        ]) { frames.append($0) }
        let last = try #require(frames.last)
        #expect(last.width == 2 && last.height == 4)
        #expect(last.rows[0].map(\.text) == ["x", "x"])
        #expect(last.cursor == nil)
        #expect(last.mode == "insert")
        #expect(last.highlights[0]?.special == 3)
        #expect(last.highlights[5]?.background == 6)
        #expect(last.highlights[5]?.traits.contains("bold") == true)
        #expect(last.highlights[5]?.foreground == nil)
    }

    @Test func rejectsMalformedEventsWithoutPublishing() {
        let malformed = [
            group("grid_resize", [.int(1), .int(.max), .int(.max)]),
            group("grid_line", line(0, 0, [.string("x")])),
            group("grid_line", line(0, 0, [.string("x"), .int(0), .int(-1)])),
            group("grid_line", line(0, 4, [.string("x"), .int(0), .int(.max)])),
            group("grid_line", line(-1, 0, [.string("x"), .int(0)])),
            group("grid_cursor_goto", [.int(1), .int(0), .int(5)]),
            group("grid_scroll", [1, 0, 3, 0, 5, Int.min, 0].map(Value.int)),
            group("grid_clear", [.int(2)]), group("grid_line", []),
            group("option_set", [.string("ext_linegrid"), .bool(false)]),
        ]
        for event in malformed {
            var grid = LineGrid()
            #expect(throws: NeovimError.self) {
                try grid.apply([resize, event, flush]) { _ in Issue.record("published malformed frame") }
            }
        }
    }
}
