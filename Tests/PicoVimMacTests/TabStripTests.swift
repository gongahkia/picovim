import AppKit
import IsolatedNeovim
import PicoVimCore
import PicoVimPresentation
import Testing

@testable import PicoVimMac

@MainActor
struct TabStripTests {
    @Test func fileButtonsChangeOnlyTheirOwnSplit() async throws {
        _ = NSApplication.shared
        let profile = try Profile.smoke()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 112, height: 32)
        do {
            _ = try await nextMatch(in: editor.frames, "smoke profile") {
                $0.rows.contains { $0.map(\.text).joined().contains("Other split") }
            }
            try await editor.setNativeTabline(true)
            try await editor.resize(width: 112, height: 30)
            let frame = try await nextMatch(in: editor.frames, "native tabline") {
                $0.height == 30 && $0.externalTabline
            }
            let model = try #require(WorkspaceProjection(try await editor.state()))
            let view = EditorView(demo: false, scale: 2)
            let host = EditorHost(editor: view, fileTabs: true)
            view.display(try #require(Screen(frame)))
            host.update(model)
            host.layoutSubtreeIfNeeded()
            let strips = view.subviews.compactMap { $0 as? TabStrip }.sorted { $0.frame.minX < $1.frame.minX }
            try #require(strips.count == 2)
            #expect(!strips[0].frame.intersects(strips[1].frame))
            let windows = model.active.windows.sorted { $0.column < $1.column }
            var submitted: WorkspaceAction?
            view.sendAction = {
                guard case .workspace(let command) = $0 else { return false }
                submitted = command
                return true
            }
            let tab = try #require(
                strips[1].subviews.compactMap { $0 as? NSButton }.first {
                    $0.title == model.title(for: windows[0].buffer)
                })
            tab.performClick(nil)
            let action = try #require(submitted)
            try await editor.perform(action)
            let after = try await editor.state().tabpages[0]
            #expect(after.currentWindow == windows[1].id)
            #expect(after.windows.allSatisfy { $0.buffer == windows[0].buffer })
            try await editor.shutdown()
        } catch {
            try? await editor.shutdown(discardChanges: true)
            throw error
        }
    }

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
