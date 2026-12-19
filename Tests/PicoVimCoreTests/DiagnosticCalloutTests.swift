import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct DiagnosticCalloutTests {
    actor Callouts {
        private(set) var latest: CalloutSnapshot?
        init(_ editor: NeovimSession) {
            let notices = editor.notices
            Task { await self.read(notices) }
        }
        private func read(_ notices: AsyncStream<EditorNotice>) async {
            for await notice in notices {
                if case .callouts(let snapshot) = notice { latest = snapshot }
            }
        }
        func wait(_ description: String, _ matches: (CalloutSnapshot) -> Bool) async throws -> CalloutSnapshot {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                if let latest, matches(latest) { return latest }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw NeovimError.timeout("\(description); last \(String(describing: latest))")
        }
    }

    private static let setup = """
        vim.api.nvim_set_hl(0, 'DiagnosticError', { fg = 0xEE1111 })
        vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'local a = 1', 'local unused = 2', '', 'print(a)' })
        local ns = vim.api.nvim_create_namespace('picovim_test_diagnostics')
        vim.g.test_ns = ns
        vim.diagnostic.set(ns, 0, {
          { lnum = 1, col = 6, severity = vim.diagnostic.severity.WARN, message = 'unused local', source = 'lua_ls', code = 'unused' },
          { lnum = 1, col = 0, severity = vim.diagnostic.severity.ERROR, message = 'first line\\nsecond line' },
          { lnum = 2, col = 0, severity = vim.diagnostic.severity.HINT, message = 'empty line hint' },
        })
        """

    @Test func calloutsSitAfterEachLineMostSevereFirst() async throws {
        try await withEditor { editor in
            let callouts = Callouts(editor)
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(Self.setup), .array([])])
            try await editor.watchCallouts(enabled: true)
            let shown = try await callouts.wait("two lines") { $0.callouts.count == 2 }
            let first = shown.callouts[0]
            let place: [Int] = [first.line, first.row, first.column, first.width]
            // The signs take two columns, so "local unused = 2" ends in
            // column 17; two cells of space follow.
            #expect(place == [2, 1, 20, 60])
            #expect(first.messages.map(\.severity) == [1, 2] && first.summary == "first line")
            #expect(first.messages[1].source == "lua_ls unused" && first.color == 0xEE1111)
            // An empty line's callout starts two cells into its text.
            #expect([shown.callouts[1].line, shown.callouts[1].column] == [3, 4] as [Int])

            // End-of-line virtual text from another plugin pushes it right.
            _ = try await editor.rpc.call(
                "nvim_exec_lua",
                [
                    .string(
                        "vim.api.nvim_buf_set_extmark(0, vim.api.nvim_create_namespace('blame'), 1, 0, { virt_text = { { 'You, now' } }, virt_text_pos = 'eol' })"
                    ), .array([]),
                ])
            _ = try await callouts.wait("after blame") { $0.callouts.first?.column == 20 + 9 }

            // None while typing, back on leaving Insert mode.
            _ = try await editor.input("i")
            _ = try await callouts.wait("hidden in insert") { $0.callouts.isEmpty }
            _ = try await editor.input("<Esc>")
            _ = try await callouts.wait("back") { $0.callouts.count == 2 }

            // A closed fold hides its lines' callouts.
            _ = try await editor.rpc.call("nvim_exec_lua", [.string("vim.cmd('2,3fold')"), .array([])])
            _ = try await callouts.wait("folded") { $0.callouts.isEmpty }

            try await editor.watchCallouts(enabled: false)
            _ = try await callouts.wait("cleared") { $0.callouts.isEmpty && $0.covers.isEmpty }
        }
    }

    @Test func neovimsOwnVirtualTextKeepsTheJob() async throws {
        try await withEditor { editor in
            let callouts = Callouts(editor)
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(Self.setup), .array([])])
            try await editor.watchCallouts(enabled: true)
            _ = try await callouts.wait("shown") { !$0.callouts.isEmpty }
            _ = try await editor.rpc.call(
                "nvim_exec_lua", [.string("vim.diagnostic.config({ virtual_text = true })"), .array([])])
            _ = try await callouts.wait("aside for virtual text") { $0.callouts.isEmpty }
            _ = try await editor.rpc.call(
                "nvim_exec_lua",
                [
                    .string("vim.diagnostic.config({ virtual_text = false }) package.loaded['lsp_lines'] = {}"),
                    .array([]),
                ])
            try await Task.sleep(for: .milliseconds(200))
            _ = try await callouts.wait("aside for lsp_lines") { $0.callouts.isEmpty }
        }
    }

    @Test func narrowWindowsGetNone() async throws {
        try await withEditor { editor in
            let callouts = Callouts(editor)
            let script =
                Self.setup
                + "\nvim.api.nvim_buf_set_lines(0, 1, 2, false, { string.rep('x', 72) })"
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(script), .array([])])
            try await editor.watchCallouts(enabled: true)
            let shown = try await callouts.wait("only the roomy line") { $0.callouts.count == 1 }
            #expect(shown.callouts[0].line == 3)
        }
    }
}
