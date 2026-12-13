import Foundation
import IsolatedNeovim
import PicoVimCore
import PicoVimPresentation
import Testing

struct TabViewportTests {
    @Test func controlsStayBoundedAndSelectionRevealsOnlyWhenChanged() {
        var viewport = TabViewport()
        viewport.update(count: 10000, selected: 9999, available: 480)
        #expect(viewport.overflow && viewport.visible.count == 3)
        #expect(viewport.visible.last == 9999)
        viewport.scroll(Int.min)
        #expect(viewport.visible.lowerBound == 0)
        viewport.update(count: 10000, selected: 9999, available: 480)
        #expect(viewport.visible.lowerBound == 0)
        viewport.update(count: 10000, selected: 8000, available: 480)
        #expect(viewport.visible.contains(8000))
        viewport.scroll(Int.max)
        #expect(!viewport.canScrollRight)
        viewport.update(count: 1, selected: 0, available: 400)
        #expect(viewport.visible == 0..<1 && !viewport.overflow)
        viewport.update(count: 0, selected: nil, available: .nan)
        #expect(viewport.visible.isEmpty && viewport.width == 0)
    }

    @Test @MainActor func liveWorkspaceBarDefersToCustomTablineAndResumes() async throws {
        let profile = try Profile.smoke()
        let window = WindowSession(size: GridSize(columns: 112, rows: 32))
        let (bars, sink) = AsyncThrowingStream<Bool, Error>.makeStream()
        let (events, screens) = AsyncThrowingStream<WindowSession.Event, Error>.makeStream()
        window.onWorkspace = { [weak window] projection in
            sink.yield(projection != nil)
            window?.resize(to: GridSize(columns: 112, rows: projection == nil ? 32 : 30))
        }
        window.onEvent = { screens.yield($0) }
        window.start { _ in try await profile.launch(width: 112, height: 32) }
        _ = try await nextMatch(in: bars, "native tabs") { $0 }
        _ = try await nextMatch(in: events, "resized for tabs") {
            if case .display(let screen) = $0 { return screen.frame.externalTabline && screen.frame.height == 30 }
            return false
        }
        try #require(window.input(":SmokeTabline<CR>"))
        _ = try await nextMatch(in: bars, "revert to plugin UI") { !$0 }
        _ = try await nextMatch(in: events, "restored custom tabline") {
            if case .display(let screen) = $0 {
                return screen.frame.contains("CUSTOM TABS") && screen.frame.height == 32
            }
            return false
        }
        try #require(window.input(":SmokeTabline<CR>"))
        _ = try await nextMatch(in: bars, "return to native tabs") { $0 }
        window.close()
        _ = try await nextMatch(in: events, "close window") {
            if case .finished(nil) = $0 { return true }
            return false
        }
    }
}
