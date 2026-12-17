import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct UndoHistoryTests {
    @Test func everyStateOnEveryBranchAndJumpingThroughUndo() async throws {
        try await withEditor { editor in
            let file = NSTemporaryDirectory() + "picovim-undo-\(UUID().uuidString).txt"
            defer { try? FileManager.default.removeItem(atPath: file) }
            // Setting 'undolevels' closes the undo block, as typing would.
            _ = try await editor.lua(
                """
                vim.cmd.edit(vim.fn.fnameescape(\(lua(file))))
                vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'a' })
                local function change(text)
                  vim.o.undolevels = vim.o.undolevels
                  vim.api.nvim_buf_set_lines(0, -1, -1, false, { text })
                end
                change('one')
                vim.cmd('silent write')
                change('two')
                vim.cmd('silent undo')
                change('three')
                """)
            let history = try #require(try await editor.undoHistory())
            #expect(history.name.hasSuffix(".txt") && history.current == 4)
            #expect(history.states.map(\.sequence) == [4, 3, 2, 1, 0])
            #expect(history.states.map(\.onPath) == [true, false, true, true, true])
            #expect(history.states.first { $0.sequence == 2 }?.save == 1)
            #expect(history.states.first?.time != nil && history.states.last?.time == nil)

            // The abandoned branch, then the original.
            try await editor.undo(to: 3, in: history.buffer)
            #expect(
                try await editor.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)")
                    == .array([.string("a"), .string("one"), .string("two")]))
            #expect(try await editor.undoHistory()?.current == 3)
            try await editor.undo(to: 0, in: history.buffer)
            #expect(try await editor.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)") == .array([.string("")]))

            // Another buffer: the jump refuses rather than undo the wrong file.
            _ = try await editor.lua("vim.cmd('enew')")
            await #expect(throws: NeovimError.self) { try await editor.undo(to: 4, in: history.buffer) }
            #expect(try await editor.undoHistory()?.states.map(\.sequence) == [0])
        }
    }

    private func lua(_ text: String) -> String { "'" + text.utf8.map { String(format: "\\%03d", $0) }.joined() + "'" }
}
