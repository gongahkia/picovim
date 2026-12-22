import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

/// Where the shine across copied text goes.
struct YankTests {
    private typealias Span = YankSnapshot.Span

    /// The spans reported for the next yank. Other notices are skipped.
    private func next(
        _ notices: inout AsyncStream<EditorNotice>.Iterator, _ description: String
    ) async throws -> [Span] {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            guard let notice = await notices.next() else { break }
            if case .yank(let snapshot) = notice { return snapshot.spans }
        }
        throw NeovimError.timeout(description)
    }

    @Test func eachKindOfYankReportsItsVisibleCells() async throws {
        try await withEditor { editor in
            _ = try await editor.lua(
                """
                vim.api.nvim_buf_set_lines(0, 0, -1, false, {
                  'one two three', '\\tin', '', '日本 end', string.rep('x', vim.o.columns + 5), 'last' })
                vim.o.tabstop = 4
                """)
            var notices = editor.notices.makeAsyncIterator()
            try await editor.watchYanks(enabled: true)
            let width = try await editor.lua("return vim.o.columns")
            guard case .int(let value) = width else { throw NeovimError.timeout("columns") }
            let columns = Int(value)

            try await editor.input("ggwyiw")
            #expect(try await next(&notices, "word") == [Span(row: 0, column: 4, width: 3)])
            // An exclusive motion stops before the cursor's target.
            try await editor.input("0yw")
            #expect(try await next(&notices, "exclusive") == [Span(row: 0, column: 0, width: 4)])
            try await editor.input("y3j")
            #expect(
                try await next(&notices, "lines") == [
                    Span(row: 0, column: 0, width: 13), Span(row: 1, column: 0, width: 6),
                    Span(row: 2, column: 0, width: 1), Span(row: 3, column: 0, width: 8),
                ], "tabs, an empty line and wide characters")
            // Deletes and the black hole register copy nothing worth showing.
            try await editor.input("ggx\"_yyjyy")
            #expect(try await next(&notices, "only the last") == [Span(row: 1, column: 0, width: 6)])
            try await editor.input("gg0l<C-v>3lj\"ay")
            let block = try await next(&notices, "block")
            #expect(block.first == Span(row: 0, column: 1, width: 4) && block.count == 2)

            try await editor.input("5Gyy")
            #expect(
                try await next(&notices, "wrapped") == [
                    Span(row: 4, column: 0, width: columns), Span(row: 5, column: 0, width: 5),
                ])
            // Scrolled sideways, only what shows; lines that end before that do not.
            try await editor.input(":set nowrap<CR>5G0zlzlzlzlyG")
            #expect(try await next(&notices, "nowrap").allSatisfy { $0.column >= 0 && $0.column + $0.width <= columns })

            try await editor.input(":set wrap<CR>:1,3fold<CR>ggyy")
            #expect(
                try await next(&notices, "fold") == [Span(row: 0, column: 0, width: columns)],
                "a closed fold is one row"
            )

            // ⌘C reads the selection without a yank, from either end of it.
            // The `x` above left the first line one shorter.
            try await editor.input(":set nofoldenable<CR>gg0wve")
            try await editor.reportCopiedSelection()
            let selected = try await next(&notices, "selection")
            #expect(selected == [Span(row: 0, column: 3, width: 3)])
            try await editor.input("<Esc>gg$v0")
            try await editor.reportCopiedSelection()
            let backwards = try await next(&notices, "backwards")
            #expect(backwards == [Span(row: 0, column: 0, width: 12)])
            try await editor.input("<Esc>ggVj")
            try await editor.reportCopiedSelection()
            #expect(try await next(&notices, "line selection").map(\.width) == [12, 6])
            try await editor.input("<Esc>")

            try await editor.watchYanks(enabled: false)
            // Off, ⌘C reports nothing either.
            try await editor.input("V")
            try await editor.reportCopiedSelection()
            try await editor.input("<Esc>")
            #expect(try await editor.lua("return #vim.api.nvim_get_autocmds({ event = 'TextYankPost' })") == .int(0))
        }
    }
}
