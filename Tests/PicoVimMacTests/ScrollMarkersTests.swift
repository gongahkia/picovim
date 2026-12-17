import AppKit
import PicoVimCore
import Testing

@testable import PicoVimMac

@MainActor
struct ScrollMarkersTests {
    @Test func aClickOnAGitMarkNamesTheLinesItsBinCovers() {
        // 1000 lines in 40 bins: bin b covers lines 25b + 1 ... 25b + 25.
        var git = [UInt8](repeating: 0, count: 40)
        git[4] = 2
        let view = ScrollMarkers()
        view.frame = CGRect(x: 0, y: 0, width: ScrollMarkers.width, height: 400)
        view.show(
            ScrollWindow(
                window: 1000, row: 0, column: 0, width: 80, height: 20, top: 1, bottom: 20, cursor: 1, lines: 1000,
                diagnostics: [UInt8](repeating: 0, count: 40), search: [UInt8](repeating: 0, count: 40), git: git))
        let mark = view.gitMark(at: CGPoint(x: 1, y: 45))
        #expect(mark?.lines == 101...125)
        #expect(mark?.rect == CGRect(x: 0, y: 40, width: ScrollMarkers.width, height: 10))
        // Beside a mark, or in the right half where diagnostics are drawn: nothing.
        #expect(view.gitMark(at: CGPoint(x: 1, y: 55)) == nil)
        #expect(view.gitMark(at: CGPoint(x: 8, y: 45)) == nil)

        // A short file: bins wider than a line still name real lines.
        var short = [UInt8](repeating: 0, count: 40)
        short[39] = 1
        view.show(
            ScrollWindow(
                window: 1000, row: 0, column: 0, width: 80, height: 20, top: 1, bottom: 3, cursor: 1, lines: 3,
                git: short))
        #expect(view.gitMark(at: CGPoint(x: 1, y: 399))?.lines == 3...3)
    }
}
