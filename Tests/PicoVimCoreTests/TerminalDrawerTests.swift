import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct TerminalDrawerTests {
    actor Drawers {
        private(set) var latest: TerminalDrawer?
        init(_ editor: NeovimSession) {
            let notices = editor.notices
            Task { await self.read(notices) }
        }
        private func read(_ notices: AsyncStream<EditorNotice>) async {
            for await notice in notices {
                if case .terminals(let drawer) = notice { latest = drawer }
            }
        }
        func wait(_ description: String, _ matches: (TerminalDrawer) -> Bool) async throws -> TerminalDrawer {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                if let latest, matches(latest) { return latest }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw NeovimError.timeout("\(description); last \(String(describing: latest))")
        }
    }

    private static let config = "vim.o.shell = '/bin/sh'"

    @Test func togglesHidesAndKeepsItsTerminals() async throws {
        try await withEditor(config: Self.config) { editor in
            let drawers = Drawers(editor)
            try await editor.watchTerminals(enabled: true)
            _ = try await drawers.wait("empty") { $0.terminals.isEmpty && $0.current == nil }

            #expect(try await editor.terminal(.toggle) == nil)
            let open = try await drawers.wait("open") { $0.current != nil && $0.terminals.count == 1 }
            let first = try #require(open.current)
            // A third of 24 lines is 8; its status line sits just below.
            let layout = try await editor.lua(
                "local w = vim.api.nvim_get_current_win() return { vim.fn.winheight(w), vim.fn.win_screenpos(w)[1], #vim.api.nvim_tabpage_list_wins(0), vim.bo.buftype }"
            )
            #expect(layout == .array([.int(8), .int(15), .int(2), .string("terminal")]))
            #expect(open.row == 22 && open.column == 0 && open.width == 80 && open.focused)
            #expect(try await editor.lua("return vim.api.nvim_get_mode().mode") == .string("t"))
            #expect(try await editor.lua("return vim.bo.buflisted") == .bool(false), ":bnext passes over it")

            // Hiding keeps the shell; showing again brings the same one back.
            #expect(try await editor.terminal(.toggle) == nil)
            let hidden = try await drawers.wait("hidden") { $0.current == nil }
            #expect(hidden.terminals.map(\.buffer) == [first] && hidden.terminals[0].running && hidden.row == nil)
            #expect(try await editor.terminal(.toggle) == nil)
            _ = try await drawers.wait("shown again") { $0.current == first }

            #expect(try await editor.terminal(.new) == nil)
            let two = try await drawers.wait("two") { $0.terminals.count == 2 && $0.current != first }
            #expect(two.terminals.map(\.title) == ["sh", "sh 2"])
            let second = try #require(two.current)
            #expect(try await editor.terminal(.select(first)) == nil)
            _ = try await drawers.wait("first again") { $0.current == first }
            #expect(try await editor.terminal(.close(first)) == nil)
            let one = try await drawers.wait("closed") { $0.terminals.count == 1 }
            #expect(one.current == second)

            // When its shell exits, the terminal closes and the drawer with it.
            try await editor.input("exit<CR>")
            _ = try await drawers.wait("exited") { $0.terminals.isEmpty && $0.current == nil }
            #expect(try await editor.lua("return #vim.api.nvim_tabpage_list_wins(0)") == .int(1))
        }
    }

    @Test func aGlobalStatusLineLeavesNoRowForTheBar() async throws {
        try await withEditor(config: Self.config + "\nvim.o.laststatus = 3") { editor in
            let drawers = Drawers(editor)
            try await editor.watchTerminals(enabled: true)
            #expect(try await editor.terminal(.toggle) == nil)
            let open = try await drawers.wait("open") { $0.current != nil }
            #expect(open.row == nil)
        }
    }

    @Test func otherTerminalsAreNotTheDrawers() async throws {
        try await withEditor(config: Self.config) { editor in
            let drawers = Drawers(editor)
            try await editor.watchTerminals(enabled: true)
            try await editor.input(":terminal<CR>")
            try await Task.sleep(for: .milliseconds(200))
            #expect(try await drawers.wait("none") { _ in true }.terminals.isEmpty)
            guard case .int(let buffer) = try await editor.lua("return vim.api.nvim_get_current_buf()") else {
                Issue.record("no buffer")
                return
            }
            #expect(try await editor.terminal(.select(buffer)) == "not a drawer terminal")
        }
    }
}
