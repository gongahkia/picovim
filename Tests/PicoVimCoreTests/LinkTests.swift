import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore

/// ⌘-click on URLs and paths.
struct LinkTests {
    private func cells(_ text: String) -> [String] { text.map(String.init) }

    @Test func findsTheURLOrPathUnderTheClick() {
        let line = cells("see https://example.com/a_(b) now")
        #expect(linkText(in: line, at: 8) == "https://example.com/a_(b)")
        let grep = cells("src/main.lua:12:5: unused value")
        #expect(linkText(in: grep, at: 2) == "src/main.lua:12:5")
        #expect(linkText(in: cells("(see README.md.)"), at: 7) == "README.md")
        #expect(linkText(in: cells("open ~/notes/todo"), at: 9) == "~/notes/todo")
        // Plain words and spaces stay ordinary clicks.
        #expect(linkText(in: cells("hello world"), at: 2) == nil)
        #expect(linkText(in: cells("a b"), at: 1) == nil)
        #expect(linkText(in: cells("x"), at: 4) == nil)
    }

    private let config = """
        vim.g.opened = ''
        vim.ui.open = function(url) vim.g.opened = url end
        """

    /// Whether the current buffer is `path`, both resolved by Neovim (/var is /private/var).
    private func showing(_ path: String, in editor: NeovimSession) async throws -> Bool {
        let code = "local p = ...; return vim.fn.resolve(vim.api.nvim_buf_get_name(0)) == vim.fn.resolve(p)"
        return try await editor.rpc.call("nvim_exec_lua", [.string(code), .array([.string(path)])]) == .bool(true)
    }

    private func file(_ name: String, lines: Int) throws -> String {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("links-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try (1...lines).map { "line \($0)" }.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    @Test func opensFilesAtTheirLineAndURLsThroughUIOpen() async throws {
        let path = try file("target.txt", lines: 30)
        try await withEditor(config: config) { editor in
            try await editor.openLink("\(path):12:6", row: 0, column: 0)
            #expect(try await showing(path, in: editor))
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)") == .array([.int(12), .int(5)]))
            // Relative to Neovim's directory.
            try await editor.input(":cd \(URL(fileURLWithPath: path).deletingLastPathComponent().path)<CR>:enew<CR>")
            try await editor.openLink("target.txt:3", row: 0, column: 0)
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)[1]") == .int(3))
            try await editor.openLink("https://example.com/x", row: 0, column: 0)
            #expect(try await editor.lua("return vim.g.opened") == .string("https://example.com/x"))
            // A word naming no file changes nothing.
            try await editor.openLink("missing/nothing.txt", row: 0, column: 0)
            #expect(try await showing(path, in: editor))
        }
    }

    @Test func aTerminalKeepsItsBufferAndAMappingWins() async throws {
        let path = try file("other.txt", lines: 5)
        try await withEditor(config: config) { editor in
            // A terminal below the file window: clicking a path in it opens the file above.
            try await editor.input(":belowright split | terminal<CR>")
            _ = try await editor.lua("vim.wait(2000, function() return vim.bo.buftype == 'terminal' end)")
            let row = try await editor.lua("return vim.fn.win_screenpos(0)[1]")
            guard case .int(let top) = row else { throw NeovimError.timeout("terminal row") }
            try await editor.openLink(path, row: top - 1 + 1, column: 2)
            #expect(try await showing(path, in: editor))
            #expect(
                try await editor.lua(
                    "return #vim.tbl_filter(function(w) return vim.bo[vim.api.nvim_win_get_buf(w)].buftype == 'terminal' end, vim.api.nvim_list_wins())"
                ) == .int(1))
            // The user's own <D-LeftMouse> mapping runs instead.
            _ = try await editor.lua("vim.keymap.set('n', '<D-LeftMouse>', function() vim.g.mapped = 1 end)")
            try await editor.openLink(path, row: 0, column: 0)
            #expect(
                try await editor.lua("vim.wait(1000, function() return vim.g.mapped == 1 end); return vim.g.mapped")
                    == .int(1))
        }
    }
}
