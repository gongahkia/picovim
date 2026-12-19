import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

/// Item 26: the native fold gutter's snapshots and clicks.
struct FoldTests {
    /// The next fold snapshot whose current window matches.
    private func nextFolds(
        _ notices: inout AsyncStream<EditorNotice>.Iterator, _ description: String,
        _ matches: (FoldSnapshot) -> Bool
    ) async throws -> FoldSnapshot {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            guard let notice = await notices.next() else { break }
            if case .folds(let snapshot) = notice, matches(snapshot) { return snapshot }
        }
        throw NeovimError.timeout(description)
    }

    private func folds(_ snapshot: FoldSnapshot) -> [FoldWindow.Fold] { snapshot.windows.first?.folds ?? [] }

    @Test func treeSitterFoldsThatTouchAreSeparateAndClicksToggleThem() async throws {
        try await withEditor { editor in
            _ = try await editor.lua(
                """
                vim.api.nvim_buf_set_lines(0, 0, -1, false, {
                  'local function a()', '  return 1', 'end', 'local function b()', '  if x then', '    y()',
                  '  end', 'end', 'return a' })
                vim.bo.filetype = 'lua'
                vim.treesitter.start(0, 'lua')
                vim.wo.foldmethod = 'expr'
                vim.wo.foldexpr = 'v:lua.vim.treesitter.foldexpr()'
                vim.wo.foldlevel = 99
                vim.bo.modified = false
                """)
            var notices = editor.notices.makeAsyncIterator()
            try await editor.watchFolds(enabled: true)
            var snapshot = try await nextFolds(&notices, "three folds") { folds($0).count == 3 }
            #expect(folds(snapshot).map(\.line) == [1, 4, 5])
            #expect(folds(snapshot).map(\.level) == [1, 1, 2])
            #expect(folds(snapshot).map(\.row) == [0, 3, 4])
            #expect(folds(snapshot).allSatisfy { !$0.closed })
            #expect(try await editor.lua("return vim.wo.foldcolumn") == .string("1"))
            let window = try #require(snapshot.windows.first).window

            // Closing b's fold makes it one row; `return a` moves up to row 4.
            try await editor.toggleFold(window: window, line: 4, recursive: false)
            snapshot = try await nextFolds(&notices, "closed") { folds($0).contains { $0.line == 4 && $0.closed } }
            #expect(folds(snapshot).map(\.line) == [1, 4])
            #expect(try await editor.lua("return vim.fn.foldclosedend(4)") == .int(8))
            try await editor.toggleFold(window: window, line: 4, recursive: false)
            snapshot = try await nextFolds(&notices, "opened") { folds($0).count == 3 }

            // Recursive close reaches the inner fold too, which starts on a
            // later line, so a plain open leaves the inner one closed.
            try await editor.toggleFold(window: window, line: 4, recursive: true)
            _ = try await nextFolds(&notices, "closed all") { folds($0).contains { $0.line == 4 && $0.closed } }
            try await editor.toggleFold(window: window, line: 4, recursive: false)
            snapshot = try await nextFolds(&notices, "inner still closed") {
                folds($0).contains { $0.line == 5 && $0.closed }
            }
            #expect(folds(snapshot).first { $0.line == 4 }?.closed == false)
            // Recursive open from a closed outer fold opens the inner one too.
            try await editor.toggleFold(window: window, line: 4, recursive: false)
            _ = try await nextFolds(&notices, "outer closed") { folds($0).contains { $0.line == 4 && $0.closed } }
            try await editor.toggleFold(window: window, line: 4, recursive: true)
            _ = try await nextFolds(&notices, "opened all") { folds($0).count == 3 }
            #expect(try await editor.lua("return vim.fn.foldclosed(5)") == .int(-1))

            // Switching off gives the column back.
            try await editor.watchFolds(enabled: false)
            _ = try await nextFolds(&notices, "cleared") { $0.windows.isEmpty }
            #expect(try await editor.lua("return vim.wo.foldcolumn") == .string("0"))
        }
    }

    @Test func languageServerFoldsAndWrappedLinesLineUp() async throws {
        let config = """
            vim.api.nvim_create_autocmd('VimEnter', { once = true, callback = function()
              vim.cmd('edit ranges.txt')
              vim.wo.foldmethod = 'expr'
              vim.wo.foldexpr = 'v:lua.vim.lsp.foldexpr()'
              vim.wo.foldlevel = 99
              vim.lsp.start({ name = 'picovim-test-peer', root_dir = vim.fn.getcwd(), cmd = { 'python3', 'lsp-peer.py' } })
            end })
            """
        try await withProfile(config: config) { profile in
            try FileManager.default.copyItem(
                at: fixtureDirectory.appendingPathComponent("lsp-peer.py"),
                to: profile.root.appendingPathComponent("lsp-peer.py"))
            let long = String(repeating: "wrapped ", count: 30)
            try "intro\n\(long)\nbegin\n  inside\nfinish\nbegin\n  more\nfinish\n".write(
                to: profile.root.appendingPathComponent("ranges.txt"), atomically: true, encoding: .utf8)
            let editor = try await profile.launch()
            do {
                var notices = editor.notices.makeAsyncIterator()
                try await editor.watchFolds(enabled: true)
                let snapshot = try await nextFolds(&notices, "LSP folds") { folds($0).count == 2 }
                #expect(folds(snapshot).map(\.line) == [3, 6])
                // The long line wraps, so line 3 starts further down by its extra rows.
                let height = try await editor.lua(
                    "return vim.api.nvim_win_text_height(0, { start_row = 1, end_row = 1 }).all")
                let extra = try height.number - 1
                #expect(extra > 0)
                #expect(folds(snapshot)[0].row == 2 + extra)
                #expect(folds(snapshot)[1].row == 5 + extra)
                try await editor.discardFixture()
            } catch {
                try? await editor.discardFixture()
                throw error
            }
        }
    }

    @Test func theUsersOwnColumnsAreLeftAlone() async throws {
        try await withEditor { editor in
            _ = try await editor.lua(
                """
                vim.bo.shiftwidth = 2
                vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'a', '  b', '  c', 'd' })
                vim.wo.foldmethod = 'indent'
                vim.wo.foldlevel = 99
                vim.cmd('vsplit')
                vim.wo.foldcolumn = '2'
                vim.cmd('split')
                vim.wo.foldcolumn = '0'
                vim.wo.statuscolumn = '%l '
                vim.bo.modified = false
                """)
            var notices = editor.notices.makeAsyncIterator()
            try await editor.watchFolds(enabled: true)
            let snapshot = try await nextFolds(&notices, "one window") { $0.windows.count == 1 }
            #expect(folds(snapshot).map(\.line) == [2])
            #expect(
                try await editor.lua(
                    "local out = {} for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do out[#out+1] = vim.wo[w].foldcolumn end return table.concat(out, ',')"
                ) == .string("0,2,1"))
            try await editor.watchFolds(enabled: false)
        }
    }
}
