import AppKit
import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

@MainActor
struct ScopeHeaderTests {
    @Test func headersCoverTheTopRowsOfTheirSplitAndJumpOnClick() async throws {
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 80, height: 24)
        do {
            _ = try await editor.rpc.call(
                "nvim_exec_lua",
                [
                    .string(
                        "vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.fn['repeat']({'    body line'}, 30)) vim.cmd('vsplit')"
                    ), .array([]),
                ])
            let frame = try await nextMatch(in: editor.frames, "split") {
                $0.rows[0].map(\.text).joined().hasPrefix("    body line")
            }
            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 800, height: 520)
            view.display(try #require(Screen(frame) as Screen?))
            var chosen: (Int, Int)?
            view.scopeChosen = { chosen = ($0, $1) }
            let right = ScopeWindow(
                window: 1001, row: 0, column: 41, width: 39,
                lines: [.init(line: 2, text: "function M.outer()"), .init(line: 3, text: "  local function inner()")])
            view.showScopes([right])
            let header = try #require(view.scopeHeaderViews[1001] as? ScopeHeader)
            let top = view.cellsRect(row: 0, column: 41, width: 39)
            #expect(abs(header.frame.minX - top.minX) < 1 && abs(header.frame.minY - top.minY) < 1)
            #expect(abs(header.frame.height - top.height * 2) < 1 && abs(header.frame.width - top.width) < 1)
            #expect(header.line(at: view.cellSize.height * 1.5) == 3)
            #expect(header.line(at: view.cellSize.height * 2.5) == nil)
            header.jump(2)
            #expect(chosen.map { [$0.0, $0.1] } == [1001, 2])
            if let path = ProcessInfo.processInfo.environment["PICOVIM_SCOPE_PNG"],
                let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            view.showScopes([])
            #expect(view.scopeHeaderViews.isEmpty)
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }
}
