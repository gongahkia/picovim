import AppKit
import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

@MainActor
struct DiagnosticCalloutViewTests {
    @Test func notesFollowTheirLinesAndHideUnderFloats() async throws {
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 80, height: 20)
        do {
            let notices = editor.notices
            let script = """
                vim.api.nvim_buf_set_lines(0, 0, -1, false,
                  { 'local unused = 2', 'print(undefined_name)', '', '', '', '', 'local covered = 3' })
                local ns = vim.api.nvim_create_namespace('picovim_view_diagnostics')
                vim.diagnostic.set(ns, 0, {
                  { lnum = 0, col = 6, severity = 2, message = 'Unused local `unused`.', source = 'lua_ls' },
                  { lnum = 1, col = 6, severity = 1, message = 'Undefined global `undefined_name`.' },
                  { lnum = 1, col = 0, severity = 4, message = 'A hint as well' },
                  { lnum = 6, col = 0, severity = 1, message = 'Under the float' },
                })
                vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false,
                  { relative = 'editor', row = 5, col = 10, width = 40, height = 3 })
                """
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(script), .array([])])
            try await editor.watchCallouts(enabled: true)
            var found: CalloutSnapshot?
            for await notice in notices {
                // The first report can come before the sign column moves the text two cells; another follows.
                if case .callouts(let value) = notice, value.callouts.count == 3, !value.covers.isEmpty,
                    value.callouts[0].column == 20
                {
                    found = value
                    break
                }
            }
            let snapshot = try #require(found)
            let frame = try await nextMatch(in: editor.frames, "text") {
                $0.rows[1].dropFirst(2).map(\.text).joined().hasPrefix("print(undefined_name")
            }
            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 900, height: 460)
            view.display(try #require(Screen(frame) as Screen?))
            view.showCallouts(snapshot)
            let shown = view.calloutFrames
            #expect(shown.map(\.line) == [1, 2], "the covered line's note is hidden")
            let first = try #require(shown.first)
            let text = view.cellsRect(row: 0, column: 2, width: 16)
            #expect(first.frame.minX > text.maxX && first.frame.minY == text.minY)
            if let path = ProcessInfo.processInfo.environment["PICOVIM_CALLOUT_PNG"],
                let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            view.showCallouts(CalloutSnapshot())
            #expect(view.calloutFrames.isEmpty)
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }
}
