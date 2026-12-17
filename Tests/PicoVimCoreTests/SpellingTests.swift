import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct SpellingTests {
    @Test func misspellingsAreListedAndCorrectedThroughNeovim() async throws {
        try await withEditor { editor in
            _ = try await editor.lua(
                """
                vim.o.spellfile = vim.fn.tempname() .. '.en.utf-8.add'
                vim.bo.spelllang = 'en'
                vim.api.nvim_buf_set_lines(0, 0, -1, false, {
                  'This sentense is fine.', '  Another wrod and a speling slip.', 'All clear here.',
                })
                """)
            let report = try await editor.spellingReport()
            #expect(report.spellOff)
            #expect(report.language == "en")
            #expect(report.misspellings.map(\.word) == ["sentense", "wrod", "speling"])
            let wrod = report.misspellings[1]
            #expect(wrod.line == 2 && wrod.column == 11 && wrod.kind == "bad")
            #expect(wrod.context == "Another wrod and a speling slip.")
            // Scanning leaves the window's own 'spell' as it was.
            #expect(try await editor.lua("return vim.wo.spell") == .bool(false))

            let guesses = try await editor.spellingSuggestions("wrod")
            #expect(guesses.contains("word"))

            #expect(try await editor.apply(.change("word"), to: wrod, in: report.buffer) == "")
            #expect(try await editor.lua("return vim.fn.getline(2)") == .string("  Another word and a speling slip."))
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)") == .array([.int(2), .int(10)]))
            // One change, one undo.
            _ = try await editor.lua("vim.cmd('undo')")
            #expect(try await editor.lua("return vim.fn.getline(2)") == .string("  Another wrod and a speling slip."))
            _ = try await editor.lua("vim.cmd('redo')")

            // A word that has moved since the scan is refused, not overwritten.
            _ = try await editor.lua("vim.api.nvim_buf_set_text(0, 1, 0, 1, 2, {})")
            let stale = try await editor.apply(.change("spelling"), to: report.misspellings[2], in: report.buffer)
            #expect(stale == "The text there has changed")
            #expect(try await editor.lua("return vim.fn.getline(2)") == .string("Another word and a speling slip."))

            #expect(try await editor.apply(.learn, to: report.misspellings[0], in: report.buffer) == "")
            #expect(try await editor.lua("return vim.fn.readfile(vim.o.spellfile)") == .array([.string("sentense")]))
            let moved = try #require(try await editor.spellingReport().misspellings.first)
            #expect(try await editor.apply(.ignore, to: moved, in: report.buffer) == "")
            let after = try await editor.spellingReport()
            #expect(after.misspellings.isEmpty && !after.truncated)

            try await editor.reveal(report.misspellings[0], in: report.buffer)
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)") == .array([.int(1), .int(5)]))
        }
    }
}
