import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct FindTests {
    @Test func literalTextBecomesAVeryNomagicPattern() {
        #expect(FindQuery("a.b*c").pattern == "\\Va.b*c")
        #expect(FindQuery("C:\\dir").pattern == "\\VC:\\\\dir")
        #expect(FindQuery("two\nlines").pattern == "\\Vtwo\\nlines")
        #expect(FindQuery("Word", matchCase: true, wholeWord: true).pattern == "\\C\\<\\VWord\\>")
        #expect(FindQuery("a\\|b", regex: true, wholeWord: true).pattern == "\\<\\(a\\|b\\)\\>")
        #expect(FindQuery("").pattern == "")
        #expect(FindResult(current: 3, total: 17).label == "3 of 17")
        #expect(FindResult(total: 1).label == "1 result")
        #expect(FindResult(current: 2, total: 9999, incomplete: true).label == "2 of 9999+")
        #expect(FindResult().label == "No results")
        #expect(FindResult(error: "E54").label == "Invalid pattern")
    }

    private static let text = #"""
        vim.api.nvim_buf_set_lines(0, 0, -1, false, {
          'alpha a.b Alpha', 'beta a.b', 'gamma ALPHA café', 'a/b and a/b', 'end',
        })
        vim.api.nvim_win_set_cursor(0, { 2, 0 })
        """#

    private func cursor(_ editor: NeovimSession) async throws -> Value {
        try await editor.lua("return vim.api.nvim_win_get_cursor(0)")
    }

    @Test func incrementalSearchCountsAndMovesLikeSlash() async throws {
        try await withEditor(config: "vim.o.ignorecase = true; vim.o.smartcase = true") { editor in
            _ = try await editor.lua(Self.text)
            #expect(try await editor.beginFind() == "")
            // Typing narrows from where the bar opened: "a.b" literal, not "a any b".
            var result = try await editor.find(FindQuery("a.b"), .preview)
            #expect(result == FindResult(current: 2, total: 2))
            #expect(try await cursor(editor) == .array([.int(2), .int(5)]))
            // Lowercase follows 'ignorecase'; a capital follows 'smartcase'.
            result = try await editor.find(FindQuery("alpha"), .preview)
            #expect(result.total == 3 && result.current == 3)
            #expect(try await editor.find(FindQuery("Alpha"), .preview).total == 1)
            #expect(try await editor.find(FindQuery("alpha", matchCase: true), .preview).total == 1)
            // The last preview rests on the first match. Next and previous
            // wrap like n and N; @/ is set for them.
            #expect(try await editor.find(FindQuery("alpha"), .next).current == 2)
            #expect(try await editor.find(FindQuery("alpha"), .previous).current == 1)
            #expect(try await editor.find(FindQuery("alpha"), .previous).current == 3)
            #expect(try await editor.lua("return vim.fn.getreg('/')") == .string("\\Valpha"))
            // An invalid regex reports instead of throwing.
            result = try await editor.find(FindQuery("a\\(", regex: true), .preview)
            #expect(!result.error.isEmpty && result.label == "Invalid pattern")
            // Clearing the text returns the cursor to where the bar opened.
            _ = try await editor.find(FindQuery(""), .preview)
            #expect(try await cursor(editor) == .array([.int(2), .int(0)]))
            try await editor.endFind()
        }
    }

    @Test func replaceOneAndReplaceAllAreLiteralAndUndoable() async throws {
        try await withEditor(config: "vim.o.hlsearch = false") { editor in
            _ = try await editor.lua(Self.text)
            _ = try await editor.beginFind()
            let slash = FindQuery("a/b")
            _ = try await editor.find(slash, .preview)
            // PicoVim highlights with its own match while 'hlsearch' is off.
            #expect(try await editor.lua("return #vim.fn.getmatches()") == .int(1))
            var result = try await editor.find(slash, .replace("&\\1"))
            #expect(try await editor.lua("return vim.fn.getline(4)") == .string("&\\1 and a/b"))
            #expect(result.current == 1 && result.total == 1)
            result = try await editor.find(FindQuery("café"), .preview)
            _ = try await editor.find(FindQuery("café"), .replace("tea"))
            #expect(try await editor.lua("return vim.fn.getline(3)") == .string("gamma ALPHA tea"))
            result = try await editor.find(FindQuery("a.b"), .replaceAll("x/y"))
            #expect(result.replaced == 2 && result.total == 0)
            #expect(
                try await editor.lua("return vim.fn.getline(1, 2)")
                    == .array([.string("alpha x/y Alpha"), .string("beta x/y")]))
            // One undo restores the whole Replace All.
            _ = try await editor.lua("vim.cmd('silent undo')")
            #expect(try await editor.lua("return vim.fn.getline(2)") == .string("beta a.b"))
            // A regex replacement keeps Vim's groups.
            _ = try await editor.find(FindQuery("\\(beta\\) \\(a\\)", regex: true), .replaceAll("\\2 \\1"))
            #expect(try await editor.lua("return vim.fn.getline(2)") == .string("a beta.b"))
            try await editor.endFind()
            #expect(try await editor.lua("return #vim.fn.getmatches()") == .int(0))
        }
    }

    @Test func aOneLineVisualSelectionSeedsTheBar() async throws {
        try await withEditor { editor in
            _ = try await editor.lua(Self.text)
            try await editor.input("ggwviw")
            #expect(try await editor.beginFind() == "a")
            #expect(try await editor.lua("return vim.api.nvim_get_mode().mode") == .string("n"))
        }
    }

    @Test func userMappingsOfCommandKeysAreReported() async throws {
        let config = """
            vim.keymap.set('n', '<D-p>', '<Cmd>echo "mine"<CR>')
            vim.keymap.set('i', '<D-S-m>', function() end)
            """
        try await withEditor(config: config) { editor in
            let mapped = try await editor.mappedKeys(["<D-p>", "<D-S-m>", "<D-f>", "<M-D-n>"])
            #expect(mapped == ["<D-p>", "<D-S-m>"])
        }
    }
}
