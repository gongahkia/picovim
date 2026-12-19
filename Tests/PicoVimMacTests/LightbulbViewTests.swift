import AppKit
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

@MainActor
struct LightbulbViewTests {
    @Test func theBulbSitsOnItsCellAndRunsCodeActions() async throws {
        let profile = try Profile(config: "")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch()
        do {
            let frame = try await nextMatch(in: editor.frames, "first frame")
            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 700, height: 500)
            view.display(try #require(Screen(frame) as Screen?))
            #expect(view.lightbulbFrame == nil)
            var clicks = 0
            view.lightbulbClicked = { clicks += 1 }
            view.showLightbulb(Lightbulb(window: 1000, row: 3, column: 0, count: 2))
            let bulb = try #require(view.lightbulbFrame)
            let cell = view.cellsRect(row: 3, column: 0, width: 1)
            #expect(abs(bulb.midY - cell.midY) < 1 && abs(bulb.minX - cell.minX) < 1)
            let button = try #require(view.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden })
            #expect(button.toolTip == "2 code actions (⌘.)")
            button.performClick(nil)
            #expect(clicks == 1)
            view.showLightbulb(nil)
            #expect(view.lightbulbFrame == nil)
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }
}
