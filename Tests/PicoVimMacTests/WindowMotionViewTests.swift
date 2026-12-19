import AppKit
import Foundation
import IsolatedNeovim
import PicoVimMac
import PicoVimPresentation
import Testing

@testable import PicoVimCore

@MainActor
struct WindowMotionViewTests {
    private func pixels(_ view: EditorView) throws -> Data {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return try #require(bitmap.tiffRepresentation)
    }

    @Test func aSplitSlidesTheOldWindowToItsNewPlace() async throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 60, height: 20, multigrid: true)
        do {
            func lua(_ code: String) async throws {
                _ = try await editor.rpc.call("nvim_exec_lua", [.string(code), .array([])])
            }
            try await lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.fn['repeat']({string.rep('x', 50)}, 15))")
            let single = try await nextMatch(in: editor.frames, "text") {
                $0.layers.filter(\.split).count == 1 && $0.rows[0].map(\.text).joined().contains("xxxxx")
            }
            let first = single.layers.first { $0.split }
            let window = try #require(first)
            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 700, height: 500)
            view.windowAnimations = true
            let before = try #require(Screen(single) as Screen?)
            view.display(before)
            try await lua("vim.cmd('vsplit')")
            let split = try await nextMatch(in: editor.frames, "split") { $0.layers.filter(\.split).count == 2 }
            let found = split.layers.first { $0.grid == window.grid }
            let moved = try #require(found)
            #expect(moved.column > 0 && moved.width < window.width)
            let screen = try #require(Screen(split) as Screen?)
            view.display(screen)
            let start = try #require(view.windowMotionBoxes[window.grid])
            #expect(start.column < Double(moved.column) / 2 && start.width > Double(window.width + moved.width) / 2)
            let moving = try pixels(view)
            try await Task.sleep(for: .milliseconds(400))
            #expect(view.windowMotionBoxes.isEmpty)
            let settled = try pixels(view)
            view.windowAnimations = false
            view.display(screen)
            #expect(try pixels(view) == settled)
            #expect(moving != settled)
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }
}
