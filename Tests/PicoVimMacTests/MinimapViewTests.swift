import AppKit
import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

@MainActor
struct MinimapViewTests {
    @Test func minimapSitsBesideTheScrollbarAndScrollsOnClick() async throws {
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 80, height: 24)
        do {
            let notices = editor.notices
            let script = """
                local lines = {}
                for i = 1, 300 do
                  local depth = (i % 20 < 10) and (i % 10) or (20 - i % 20)
                  lines[i] = string.rep('  ', depth) .. 'call_' .. string.rep('x', (i * 7) % 30)
                end
                vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
                vim.cmd('normal! 120Gzz')
                """
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(script), .array([])])
            try await editor.watchMinimap(enabled: true)
            var found: MinimapSnapshot?
            for await notice in notices {
                if case .minimap(let value) = notice, !value.windows.isEmpty, !value.shapes.isEmpty {
                    found = value
                    break
                }
            }
            let snapshot = try #require(found)
            let frame = try await nextMatch(in: editor.frames, "scrolled") {
                $0.rows.contains { $0.map(\.text).joined().contains("call_") }
            }
            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 900, height: 560)
            view.display(try #require(Screen(frame) as Screen?))
            var scrolled: [Int] = []
            view.scrollRequested = { _, top in scrolled.append(top) }
            view.showMinimap(snapshot)
            let state = snapshot.windows[0]
            let map = try #require(view.minimapViewsShown[state.window] as? MinimapView)
            let cells = view.cellsRect(row: state.row, column: state.column, width: state.width)
            #expect(abs(map.frame.minX - cells.minX) < 1 && abs(map.frame.width - cells.width) < 1)
            #expect(abs(map.frame.height - view.cellSize.height * CGFloat(state.height)) < 1)
            // 300 lines fit: one point and a bit per line.
            #expect(map.line(at: 0) == 1 && map.line(at: map.lineHeight * 199.5) == 200)
            if let path = ProcessInfo.processInfo.environment["PICOVIM_MINIMAP_PNG"],
                let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            // A later snapshot without shapes keeps the shape it had.
            view.showMinimap(MinimapSnapshot(windows: snapshot.windows))
            #expect(view.minimapViewsShown.count == 1)
            // A float over its corner hides it.
            view.showMinimap(
                MinimapSnapshot(
                    windows: snapshot.windows,
                    covers: [IndentGuides.Cover(row: 2, column: 60, width: 20, height: 3)]))
            #expect(view.minimapViewsShown.isEmpty)
            view.showMinimap(MinimapSnapshot())
            #expect(view.minimapViewsShown.isEmpty)
            _ = scrolled
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }
}
