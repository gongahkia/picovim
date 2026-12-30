import AppKit
import Foundation
import IsolatedNeovim
import PicoVimMac
import PicoVimPresentation
import Testing

@testable import PicoVimCore

@MainActor
struct SmoothScrollTests {
    // macOS Reduce Motion turns it off, as on GitHub's Macs.
    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
    func aScrollInNeovimEasesIntoPlaceInTheView() async throws {
        let profile = try Profile(config: "")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch()
        do {
            let lines = (1...200).map { Value.string("line \($0)") }
            _ = try await editor.rpc.call(
                "nvim_buf_set_lines", [.int(0), .int(0), .int(-1), .bool(false), .array(lines)])
            let first = try await nextMatch(in: editor.frames, "lines") { $0.rows.first?.first?.text == "l" }
            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 640, height: 400)
            view.smoothScroll = true
            view.display(try #require(Screen(first)))
            #expect(view.scrollAnimationRows == nil)

            // Five lines down with Ctrl-E: Neovim scrolls the window's rows.
            try await editor.input("5<C-e>")
            let scrolled = try await nextMatch(in: editor.frames, "scrolled") {
                $0.rows.first.map { $0.prefix(6).map(\.text).joined() } == "line 6"
            }
            let scroll = try #require(scrolled.scrolls.last)
            #expect(scroll.rows == 5 && scroll.top == 0)
            view.display(try #require(Screen(scrolled, replacing: Screen(first))))
            let rows = try #require(view.scrollAnimationRows)
            #expect(rows > 0 && rows <= 5)
            // The partway frame draws without trouble.
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try await Task.sleep(for: .milliseconds(Int(ScrollAnimation.duration * 1000) + 100))
            #expect((view.scrollAnimationRows ?? 0) == 0)

            // Off: the same scroll jumps.
            view.smoothScroll = false
            try await editor.input("5<C-y>")
            let back = try await nextMatch(in: editor.frames, "back") {
                $0.rows.first.map { $0.prefix(6).map(\.text).joined() } == "line 1"
            }
            view.display(try #require(Screen(back)))
            #expect(view.scrollAnimationRows == nil)
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }
}
