import AppKit
import PicoVimCore
import Testing

@testable import PicoVimMac

@MainActor
struct DiffLineViewTests {
    private func color(_ line: FileDiff.Line, at x: Int) throws -> NSColor {
        let view = DiffLineView()
        view.frame = CGRect(x: 0, y: 0, width: 400, height: DiffLineView.height(line, width: 400))
        view.appearance = NSAppearance(named: .aqua)
        view.show(line)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = rep.pixelsWide / 400
        return try #require(rep.colorAt(x: x * scale, y: 1)?.usingColorSpace(.sRGB))
    }

    /// Only the old indentation of a line that moved stays red, and its new
    /// copy is paler than a line that is really new.
    @Test func repeatedLinesLoseTheirColour() throws {
        var line = FileDiff.Line(kind: .removed, text: "        moved", old: 3)
        let gone = try color(line, at: 390)
        #expect(gone.redComponent > gone.greenComponent && gone.alphaComponent > 0.1)
        line.repeated = 8
        let margin = try color(line, at: 70)
        #expect(margin.redComponent > margin.greenComponent && margin.alphaComponent > 0.1)
        let kept = try color(line, at: 390)
        #expect(abs(kept.redComponent - kept.greenComponent) < 0.05 && kept.alphaComponent < 0.1)
        var added = FileDiff.Line(kind: .added, text: "moved", new: 3)
        let new = try color(added, at: 390)
        added.repeated = 0
        #expect(try color(added, at: 390).alphaComponent < new.alphaComponent / 2)
        #expect(try color(FileDiff.Line(kind: .context, text: "same", old: 1, new: 1), at: 390).alphaComponent == 0)
    }

    @Test func longLinesWrap() {
        func height(_ text: String) -> CGFloat { DiffLineView.height(.init(kind: .context, text: text), width: 400) }
        #expect(height("") == height("short"))
        #expect(height(String(repeating: "x", count: 100)) >= 2 * height("short"))
        #expect(height(String(repeating: "漢", count: 60)) >= 2 * height("short"))
    }
}
