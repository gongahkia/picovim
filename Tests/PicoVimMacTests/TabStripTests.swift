import AppKit
import IsolatedNeovim
import PicoVimCore
import PicoVimPresentation
import Testing

@testable import PicoVimMac

@MainActor
struct TabStripTests {
    @Test func nativeWorkspaceSelectionUsesHandlesAndReservesHeight() async throws {
        _ = NSApplication.shared
        let profile = try Profile.smoke()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch()
        do {
            _ = try await nextMatch(in: editor.frames, "smoke workspace") {
                $0.rows.contains { $0.map(\.text).joined().contains("PicoVim input") }
            }
            let model = try #require(WorkspaceProjection(try await editor.state()))
            let view = EditorView(demo: false, scale: 2)
            var selected: TabpageID?
            view.sendAction = {
                if case .workspace(.select(let tab)) = $0 {
                    selected = tab
                    return true
                }
                return false
            }
            let host = EditorHost(editor: view)
            let original = view.frame.height
            host.update(model)
            host.layoutSubtreeIfNeeded()
            #expect(view.frame.height == original - 30)
            let bar = try #require(host.subviews.compactMap { $0 as? TabStrip }.first)
            let notes = try #require(
                bar.subviews.compactMap { $0 as? NSButton }.first { $0.title.contains("notes.txt") })
            notes.performClick(nil)
            #expect(selected == model.tabs[1].id)
            host.update(nil)
            host.layoutSubtreeIfNeeded()
            #expect(bar.isHidden && view.frame.height == original)
            try await editor.shutdown()
        } catch {
            try? await editor.shutdown(discardChanges: true)
            throw error
        }
    }
}
