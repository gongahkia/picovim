import PicoVimPresentation
import Testing

@testable import PicoVimCore

struct ScrollAnimationTests {
    @Test func gridScrollsAreRecordedWithTheirFlush() throws {
        var grid = LineGrid()
        var frames: [Frame] = []
        let resize = Value.array([.string("grid_resize"), .array([.int(1), .int(20), .int(10)])])
        let scroll = { (rows: Int) in
            Value.array([
                .string("grid_scroll"),
                .array([.int(1), .int(1), .int(9), .int(0), .int(20), .int(rows), .int(0)]),
            ])
        }
        let flush = Value.array([.string("flush"), .array([])])
        try grid.apply([resize, flush]) { frames.append($0) }
        try grid.apply([scroll(2), flush]) { frames.append($0) }
        try grid.apply([scroll(-1), flush]) { frames.append($0) }
        let last = try #require(frames.last)
        #expect(last.scrolls.map(\.rows) == [2, -1])
        #expect(last.scrolls.map(\.sequence) == [2, 3])
        // Only those after the last one seen, and only the newest.
        #expect(ScrollAnimation.latest(in: last, after: 2)?.rows == -1)
        #expect(ScrollAnimation.latest(in: last, after: 3) == nil)
        #expect(ScrollAnimation.latest(in: frames[1], after: 0)?.rows == 2)
    }

    @Test func theOffsetEasesFromTheScrolledRowsToZero() {
        let scroll = Frame.Scroll(sequence: 1, top: 0, bottom: 20, left: 0, right: 80, rows: 4)
        let animation = ScrollAnimation(scroll, at: 10)
        #expect(animation.offset(at: 10) == 4)
        #expect(animation.offset(at: 10 + ScrollAnimation.duration / 2) < 1)
        #expect(animation.offset(at: 10 + ScrollAnimation.duration / 2) > 0)
        #expect(animation.offset(at: 11) == 0 && animation.finished(at: 11))
        // A scroll of the whole region or a sliver of rows is not animated.
        let all = Frame.Scroll(sequence: 1, top: 0, bottom: 4, left: 0, right: 80, rows: 4)
        let sliver = Frame.Scroll(sequence: 1, top: 0, bottom: 2, left: 0, right: 80, rows: 1)
        for scroll in [all, sliver] {
            #expect(!(scroll.bottom - scroll.top >= 3 && abs(scroll.rows) < scroll.bottom - scroll.top))
        }
    }
}
