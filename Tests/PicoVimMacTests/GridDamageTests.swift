import AppKit
import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

@MainActor
struct GridDamageTests {
    private func picture(_ view: EditorView) throws -> NSBitmapImageRep {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    /// Pixels that differ between two pictures outside `areas`, and inside.
    private func differences(
        _ old: NSBitmapImageRep, _ new: NSBitmapImageRep, areas: [CGRect], in view: EditorView
    ) throws -> (outside: Int, inside: Int) {
        let before = try #require(old.bitmapData)
        let after = try #require(new.bitmapData)
        let scale = CGFloat(new.pixelsWide) / view.bounds.width
        let bytes = new.bitsPerPixel / 8
        var outside = 0
        var inside = 0
        for y in 0..<new.pixelsHigh {
            for x in 0..<new.pixelsWide {
                let offset = y * new.bytesPerRow + x * bytes
                guard memcmp(before + offset, after + offset, bytes) != 0 else { continue }
                let point = CGPoint(x: (CGFloat(x) + 0.5) / scale, y: (CGFloat(y) + 0.5) / scale)
                if areas.contains(where: { $0.contains(point) }) { inside += 1 } else { outside += 1 }
            }
        }
        return (outside, inside)
    }

    /// Whatever a new screen leaves out of its redraw must look the same.
    @Test(arguments: [false, true]) func onlyMarkedAreasChange(strips: Bool) async throws {
        _ = NSApplication.shared
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I' vim.o.termguicolors = true")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 60, height: 16)
        do {
            func lua(_ code: String) async throws {
                _ = try await editor.rpc.call("nvim_exec_lua", [.string(code), .array([])])
            }
            if strips { try await editor.setNativeTabline(true) }
            try await lua(
                """
                vim.cmd('edit one.txt') vim.o.ruler = false vim.o.showmode = false vim.o.laststatus = 0
                vim.api.nvim_set_hl(0, 'Marked', {fg='#ff0000', undercurl=true, italic=true})
                local lines = {} for i = 1, 10 do lines[i] = 'line ' .. i .. ' gjpqy 漢字 é' end
                vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
                vim.fn.matchadd('Marked', 'line')
                vim.api.nvim_win_set_cursor(0, {3, 2})
                """)
            var last = try await nextMatch(in: editor.frames, "text") {
                $0.externalTabline == strips && $0.rows.contains { $0.map(\.text).joined().hasPrefix("line 10") }
                    && $0.cursor?.column == 2
            }
            let view = EditorView(demo: false, scale: 2)
            view.rowLayers = false
            let host = EditorHost(editor: view, fileTabs: strips)
            host.frame = CGRect(x: 0, y: 0, width: 620, height: 420)
            view.display(try #require(Screen(last) as Screen?))
            if strips { host.update(WorkspaceProjection(try await editor.state())) }
            host.layoutSubtreeIfNeeded()
            #expect(view.subviews.contains { $0 is TabStrip } == strips)

            let top = try #require(last.cursor?.row) - 2
            let steps: [(code: String, done: @Sendable (Frame) -> Bool)] = [
                ("vim.api.nvim_win_set_cursor(0, {6, 4})", { $0.cursor?.row == top + 5 }),
                (
                    "vim.api.nvim_buf_set_lines(0, 5, 6, false, {'line changed 漢'})",
                    { $0.rows[top + 5].map(\.text).joined().contains("changed") }
                ),
                ("vim.api.nvim_win_set_cursor(0, {1, 0})", { $0.cursor?.row == top }),
            ]
            for step in steps {
                let old = try picture(view)
                try await lua(step.code)
                last = try await nextMatch(in: editor.frames, step.code, matching: step.done)
                view.display(try #require(Screen(last) as Screen?))
                let areas = try #require(view.changedAreas, "redrew everything for \(step.code)")
                let found = try differences(old, try picture(view), areas: areas, in: view)
                #expect(found.outside == 0, "\(found) for \(step.code)")
                #expect(found.inside > 0, "nothing changed for \(step.code)")
                let height = areas.reduce(0) { $0 + $1.height }
                #expect(height < view.bounds.height, "\(areas)")
            }

            // New colours may change any row.
            try await lua("vim.api.nvim_set_hl(0, 'Marked', {fg='#00ff00'})")
            last = try await nextMatch(in: editor.frames, "recoloured") {
                $0.highlights.values.contains { $0.foreground == 0x00ff00 }
            }
            view.display(try #require(Screen(last) as Screen?))
            #expect(view.changedAreas == nil)
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func coveredCellsAreNotRedrawn() async throws {
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 40, height: 10)
        do {
            func text(_ value: String) async throws -> Screen {
                _ = try await editor.rpc.call(
                    "nvim_buf_set_lines", [.int(0), .int(0), .int(-1), .bool(false), .array([.string(value)])])
                let frame = try await nextMatch(in: editor.frames, value) {
                    $0.rows[0].map(\.text).joined().hasPrefix(value)
                }
                return try #require(Screen(frame) as Screen?)
            }
            let old = try await text("abc")
            let new = try await text("abd")
            func cover(_ columns: Range<Int>) -> [GridRenderer.Cover] {
                [GridRenderer.Cover(row: 0, columns: columns, background: nil)]
            }
            #expect(GridDamage.rows(from: nil, to: new, covers: []) == nil)
            #expect(GridDamage.rows(from: old, to: new, covers: [])?.contains(0) == true)
            #expect(GridDamage.rows(from: old, to: new, covers: cover(0..<40))?.contains(0) == false)
            #expect(GridDamage.rows(from: old, to: new, covers: cover(0..<2))?.contains(0) == true)
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }
}
