import AppKit
import Testing

@testable import PicoVimMac

@MainActor
struct PanelPlacementTests {
    private final class Flipped: NSView {
        override var isFlipped: Bool { true }
    }
    private let minimum = CGSize(width: 360, height: 220)

    @Test func panelsOpenInTheMiddleOfTheWindow() {
        let window = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let frame = PanelPlacement.frame(CGSize(width: 640, height: 400), minimum: minimum, in: window)
        #expect(frame == CGRect(x: 180, y: 150, width: 640, height: 400))
        // Too tall: it shrinks and is still centred.
        let tall = PanelPlacement.frame(CGSize(width: 640, height: 900), minimum: minimum, in: window)
        #expect(tall.midY == window.midY && tall.minY == 52 && tall.maxY == 648)
        // Under the debug toolbar rather than behind it.
        let debugging = PanelPlacement.frame(
            CGSize(width: 640, height: 900), minimum: minimum, in: window, top: 90)
        #expect(debugging.minY == 90 && debugging.maxY == 648)
        // A window smaller than the panel's minimum keeps the top in reach.
        let small = PanelPlacement.frame(
            CGSize(width: 640, height: 400), minimum: minimum, in: CGRect(x: 0, y: 0, width: 420, height: 200))
        #expect(small.minY == 52 && small.midX == 210)
    }

    @Test func theCommandLineIsCentredAndGrowsWithoutMovingItsFirstLine() {
        let window = CGRect(x: 0, y: 0, width: 1000, height: 700)
        func place(_ height: CGFloat, in bounds: CGRect) -> CGRect {
            PanelPlacement.commandLine(height: height, line: 40, in: bounds, top: 36)
        }
        let line = place(40, in: window)
        #expect(line == CGRect(x: 140, y: 330, width: 720, height: 40))
        #expect(place(120, in: window).minY == line.minY)
        // A long :function block moves up rather than off the bottom.
        #expect(place(500, in: window).maxY == 648)
        #expect(place(900, in: window).minY == 36)
        #expect(place(40, in: CGRect(x: 0, y: 0, width: 300, height: 90)).minY == 36)
    }

    @Test func aPanelStaysCentredAsTheWindowIsResized() {
        let host = Flipped(frame: CGRect(x: 0, y: 0, width: 1000, height: 700))
        let panel = Flipped(
            frame: PanelPlacement.frame(CGSize(width: 640, height: 400), minimum: minimum, in: host.bounds))
        panel.autoresizingMask = PanelPlacement.resizing
        host.addSubview(panel)
        host.setFrameSize(CGSize(width: 1300, height: 900))
        #expect(abs(panel.frame.midX - 650) <= 1 && abs(panel.frame.midY - 450) <= 1)
        #expect(panel.frame.size == CGSize(width: 640, height: 400))
    }
}
