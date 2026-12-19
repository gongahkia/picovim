import AppKit
import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

@MainActor
struct WindowMotionViewTests {
    private func pixels(_ view: EditorView) throws -> Data {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return try #require(bitmap.tiffRepresentation)
    }

    @Test func stripsRideOnTheirMovingWindows() async throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        _ = NSApplication.shared
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 100, height: 30, multigrid: true)
        do {
            func lua(_ code: String) async throws {
                _ = try await editor.rpc.call("nvim_exec_lua", [.string(code), .array([])])
            }
            try await editor.setNativeTabline(true)
            try await lua("vim.cmd('edit one.txt') vim.api.nvim_buf_set_lines(0, 0, -1, false, {'one', 'two'})")
            let single = try await nextMatch(in: editor.frames, "one file") {
                $0.externalTabline && $0.layers.filter(\.split).count == 1
                    && $0.rows[0].map(\.text).joined().hasPrefix("one")
            }
            let view = EditorView(demo: false, scale: 2)
            let host = EditorHost(editor: view, fileTabs: true)
            view.windowAnimations = true
            view.display(try #require(Screen(single) as Screen?))
            host.update(WorkspaceProjection(try await editor.state()))
            host.layoutSubtreeIfNeeded()
            // A strip appearing moves the window on screen, not in the grid: no slide.
            #expect(view.windowMotionBoxes.isEmpty)
            let strip = try #require(view.subviews.compactMap { $0 as? TabStrip }.first)
            let windowID = try #require(WorkspaceProjection(try await editor.state())?.active.windows.first?.id)
            let outer = Crumb.Entry(index: 0, name: "Outer", kind: 5)
            let inner = Crumb.Entry(index: 1, name: "inner", kind: 12)
            view.showBreadcrumbs(
                [Crumb(current: outer, siblings: [outer]), Crumb(current: inner, siblings: [inner])], in: windowID)
            let before = strip.frame
            let first = single.layers.first { $0.split }
            let window = try #require(first)

            try await lua("vim.cmd('vsplit')")
            let split = try await nextMatch(in: editor.frames, "split") { $0.layers.filter(\.split).count == 2 }
            let state = try await editor.state()
            view.holdWindowMotion(0)
            view.display(try #require(Screen(split) as Screen?))
            host.update(WorkspaceProjection(state))
            let strips = view.subviews.compactMap { $0 as? TabStrip }
            try #require(strips.count == 2)
            let box = try #require(view.windowMotionBoxes[window.grid])
            // The moving window's strip is where the window is, not where it ends.
            let riding = try #require(strips.first { abs($0.frame.minX - CGFloat(box.column)) < 3 })
            let trail = try #require(riding.subviews.first { $0 is BreadcrumbBar })
            let crumbs = view.convert(trail.frame, from: riding)
            #expect(crumbs.minX >= riding.frame.minX && crumbs.maxX <= riding.frame.maxX + 1)
            #expect(abs(riding.frame.maxY - CGFloat(box.row)) < 3)
            #expect(riding.frame.minX < before.minX + before.width / 2)
            view.holdWindowMotion(nil)
            try await Task.sleep(for: .milliseconds(400))
            #expect(view.windowMotionSettled)
            view.display(try #require(Screen(split) as Screen?))
            #expect(
                riding.frame.minX > before.minX + before.width / 3 && riding.frame.minY == before.minY,
                "\(before) \(riding.frame) \(strips.map(\.frame))")
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func scrollbarsComeFromTheGridsAndRideMovingWindows() async throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 80, height: 24, multigrid: true)
        do {
            func lua(_ code: String) async throws {
                _ = try await editor.rpc.call("nvim_exec_lua", [.string(code), .array([])])
            }
            try await lua(
                "vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.tbl_map(tostring, vim.fn.range(1, 300))) vim.cmd('normal! 150Gzt')"
            )
            let single = try await nextMatch(in: editor.frames, "scrolled") {
                $0.layers.contains { $0.split && $0.viewport?.top == 150 }
            }
            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 900, height: 600)
            view.windowAnimations = true
            view.viewportScrollbars = true
            view.display(try #require(Screen(single) as Screen?))
            // No observer has reported: the bar comes from the grid alone.
            var bars = view.subviews.compactMap { $0 as? ScrollMarkers }
            try #require(bars.count == 1)
            #expect(bars[0].accessibilityLabel()?.hasPrefix("Lines 150 to ") == true)
            #expect(bars[0].accessibilityLabel()?.hasSuffix("of 300") == true)
            let first = single.layers.first { $0.split }
            let window = try #require(first)
            let before = bars[0].frame
            let handle = try #require(window.window)
            let fold = FoldWindow.Fold(row: 2, line: 152, closed: false, level: 1)
            view.showFolds([FoldWindow(window: handle, row: 0, column: 0, height: 22, folds: [fold])])
            let gutter = try #require(view.subviews.compactMap { $0 as? FoldGutter }.first)

            try await lua("vim.cmd('vsplit')")
            let split = try await nextMatch(in: editor.frames, "split") { $0.layers.filter(\.split).count == 2 }
            view.holdWindowMotion(0)
            view.display(try #require(Screen(split) as Screen?))
            bars = view.subviews.compactMap { $0 as? ScrollMarkers }
            #expect(bars.count == 2)
            let box = try #require(view.windowMotionBoxes[window.grid])
            let riding = bars.first { abs($0.frame.maxX - CGFloat(box.column + box.width)) < 3 }
            // The fold column rides at the moving window's left edge.
            #expect(abs(gutter.frame.minX - CGFloat(box.column)) < 3, "\(gutter.frame) \(box)")
            #expect(riding != nil, "\(box) \(bars.map(\.frame))")
            #expect(before.maxX > CGFloat(box.column + box.width) - 3 || riding != nil)
            view.holdWindowMotion(nil)
            try await Task.sleep(for: .milliseconds(400))
            #expect(view.windowMotionSettled)
            view.display(try #require(Screen(split) as Screen?))
            let final = split.layers.first { $0.grid == window.grid }
            let moved = try #require(final)
            let edge = view.cellsRect(row: 0, column: moved.column, width: moved.width).maxX
            #expect(view.subviews.compactMap { $0 as? ScrollMarkers }.contains { abs($0.frame.maxX - edge) < 1 })
            #expect(abs(gutter.frame.minX - view.cellsRect(row: 0, column: moved.column, width: 1).minX) < 1)
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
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
            view.holdWindowMotion(0)
            view.display(screen)
            let start = try #require(view.windowMotionBoxes[window.grid])
            let was = view.cellsRect(row: 0, column: window.column, width: window.width)
            let now = view.cellsRect(row: 0, column: moved.column, width: moved.width)
            #expect(start.column < Double(was.minX + now.minX) / 2 && start.width > Double(was.width + now.width) / 2)
            let moving = try pixels(view)
            view.holdWindowMotion(nil)
            try await Task.sleep(for: .milliseconds(400))
            #expect(view.windowMotionSettled)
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
