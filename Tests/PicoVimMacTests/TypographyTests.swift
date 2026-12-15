import AppKit
import Testing

@testable import PicoVimMac

@MainActor
struct TypographyTests {
    @Test func preferredFontAppliesOnlyWithoutGuifont() {
        let menlo = Typography(name: "Menlo", size: 16)
        #expect(GridFont.select("", typography: menlo).familyName == "Menlo")
        #expect(GridFont.select("", typography: menlo).pointSize == 16)
        // guifont names and sizes win. An unknown guifont falls back to the preference.
        #expect(GridFont.select("Courier:h11", typography: menlo).familyName == "Courier")
        #expect(GridFont.select("Courier:h11", typography: menlo).pointSize == 11)
        #expect(GridFont.select("No Such Font:h12", typography: menlo).familyName == "Menlo")
        #expect(GridFont.select("No Such Font:h12", typography: menlo).pointSize == 12)
        // Unknown names everywhere use the system monospaced face.
        #expect(GridFont.select("", typography: Typography(name: "No Such Font", size: 13)).pointSize == 13)
    }

    @Test func zoomAddsPointsWithinBounds() {
        #expect(GridFont.select("", typography: Typography(size: 14, zoom: 3)).pointSize == 17)
        #expect(GridFont.select("Menlo:h20", typography: Typography(zoom: -2)).pointSize == 18)
        #expect(GridFont.select("", typography: Typography(size: 8, zoom: -10)).pointSize == 6)
        #expect(GridFont.select("", typography: Typography(size: 90, zoom: 40)).pointSize == 96)
        #expect(GridFont.select("", typography: Typography(size: 500)).pointSize == 14)
    }

    @Test func viewZoomChangesTheGridWithoutChangingTheWindow() {
        let view = EditorView(demo: false, scale: 2, typography: Typography(size: 14))
        let window = NSWindow(
            contentRect: view.bounds, styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = view
        let before = view.gridSize
        var sizes: [Int] = []
        view.viewportChanged = { sizes.append($0.columns) }
        view.typography = Typography(size: 14, zoom: 6)
        #expect(view.gridSize.columns < before.columns)
        #expect(view.gridSize.rows < before.rows)
        #expect(sizes.last == view.gridSize.columns)
        view.typography = Typography(size: 14)
        #expect(view.gridSize == before)
    }
}
