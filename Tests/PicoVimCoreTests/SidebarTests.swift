import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore

struct SidebarTests {
    private func names(_ tree: FileTree, _ index: Int) -> [String] {
        tree.children(of: index).map { tree.entries[$0].name }
    }

    @Test func theFileTreeNestsFoldersFirstInFinderOrder() throws {
        let tree = FileTree(paths: [
            "b.txt", "src/main.swift", "src/util/a10.swift", "src/util/a2.swift", "A.md", "docs/guide.md", ".env",
        ])
        #expect(tree.count == 10)
        #expect(names(tree, FileTree.root) == ["docs", "src", ".env", "A.md", "b.txt"])
        let src = try #require(tree.index(of: "src"))
        #expect(names(tree, src) == ["util", "main.swift"])
        // Numbers sort as Finder does: a2 before a10.
        let util = try #require(tree.index(of: "src/util"))
        #expect(names(tree, util) == ["a2.swift", "a10.swift"])
        let deep = try #require(tree.index(of: "src/util/a2.swift"))
        #expect(tree.ancestors(of: deep) == [src, util])
        #expect(tree.entries[util].isDirectory && !tree.entries[deep].isDirectory)
        #expect(tree.index(of: "missing") == nil)
        #expect(FileTree(paths: []).children(of: FileTree.root).isEmpty)
    }

    @Test func gitMarksAreRelativeToTheShownFolderAndRollUpToFolders() {
        let status = GitStatus(entries: [
            .init(path: "app/src/a.swift", index: " ", worktree: "M"),
            .init(path: "app/src/new.swift", index: "?", worktree: "?"),
            .init(path: "app/docs/x.md", index: "A", worktree: " "),
            .init(path: "app/docs/y.md", index: "M", worktree: " "),
            .init(path: "app/both.txt", index: "U", worktree: "U"),
            .init(path: "other/z.txt", index: " ", worktree: "M"),
        ])
        let marks = FileMarks(status, gitRoot: "/repo", root: "/repo/app")
        #expect(marks.mark(for: "src/a.swift", isDirectory: false) == .modified)
        #expect(marks.mark(for: "src/new.swift", isDirectory: false) == .untracked)
        #expect(marks.mark(for: "docs/x.md", isDirectory: false) == .added)
        #expect(marks.mark(for: "docs/y.md", isDirectory: false) == .staged)
        #expect(marks.mark(for: "both.txt", isDirectory: false) == .conflict)
        // A folder shows its strongest mark; files outside the shown folder are left out.
        #expect(marks.mark(for: "src", isDirectory: true) == .modified)
        #expect(marks.mark(for: "docs", isDirectory: true) == .added)
        #expect(marks.mark(for: "z.txt", isDirectory: false) == nil)
        #expect(marks.mark(for: "src", isDirectory: false) == nil)
        #expect(FileMark.modified.letter == "M" && FileMark.untracked.letter == "U")
    }

    @Test func theOutlineNestsByDepthAndFindsTheSymbolAtTheCursor() throws {
        let symbols = [
            Symbol(name: "Point", depth: 0, line: 2, firstLine: 2, lastLine: 5),
            Symbol(name: "x", depth: 1, line: 3, firstLine: 3, lastLine: 3),
            Symbol(name: "y", depth: 1, line: 4, firstLine: 4, lastLine: 4),
            Symbol(name: "distance", depth: 0, line: 11, firstLine: 11, lastLine: 15),
            Symbol(name: "inner", depth: 1, line: 12, firstLine: 12, lastLine: 14),
            Symbol(name: "deepest", depth: 2, line: 13, firstLine: 13, lastLine: 13),
            Symbol(name: "main", depth: 0, line: 20, firstLine: 20, lastLine: 24),
        ]
        let outline = SymbolOutline(symbols)
        #expect(outline.roots == [0, 3, 6])
        #expect(outline.children(of: 0) == [1, 2] && outline.children(of: 4) == [5])
        #expect(outline.parent(of: 5) == 4 && outline.ancestors(of: 5) == [3, 4])
        #expect(outline.innermost(containing: 13) == 5)
        #expect(outline.innermost(containing: 14) == 4)
        #expect(outline.innermost(containing: 4) == 2)
        #expect(outline.innermost(containing: 8) == nil)
        // Breadcrumbs: top level down to the innermost, each with its siblings.
        let crumbs = outline.breadcrumbs(at: 13)
        #expect(crumbs.map(\.current.name) == ["distance", "inner", "deepest"])
        #expect(crumbs[0].siblings.map(\.name) == ["Point", "distance", "main"])
        #expect(crumbs[2].siblings.map(\.index) == [5])
        #expect(outline.breadcrumbs(at: 8).isEmpty)
        #expect(outline.siblings(of: 1) == [1, 2])
        // A server that reports only flat SymbolInformation still works.
        let flat = SymbolOutline([Symbol(name: "a", line: 1), Symbol(name: "b", line: 4)])
        #expect(flat.roots == [0, 1] && flat.innermost(containing: 4) == 1)
    }

    @Test func theOutlineObserverReportsChangesAndCursorMovesOnce() async throws {
        try await withEditor { editor in
            var notices = editor.notices.makeAsyncIterator()
            _ = try await editor.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'a', 'b', 'c', 'd' })")
            try await editor.watchOutline(enabled: true)
            guard case .outline(let first)? = await notices.next() else {
                Issue.record("no first outline event")
                return
            }
            #expect(first.changed && first.line == 0)
            // A burst of moves is one report, with the last line.
            _ = try await editor.lua(
                "for line = 1, 4 do vim.api.nvim_win_set_cursor(0, { line, 0 }) vim.cmd('doautocmd CursorMoved') end")
            guard case .outline(let moved)? = await notices.next() else {
                Issue.record("no cursor event")
                return
            }
            #expect(!moved.changed && moved.line == 3)
            _ = try await editor.lua("vim.cmd('doautocmd TextChanged')")
            guard case .outline(let changed)? = await notices.next() else {
                Issue.record("no change event")
                return
            }
            #expect(changed.changed && !changed.wrote)
            _ = try await editor.lua("vim.cmd('doautocmd BufWritePost')")
            guard case .outline(let wrote)? = await notices.next() else {
                Issue.record("no write event")
                return
            }
            #expect(wrote.changed && wrote.wrote)
            try await editor.watchOutline(enabled: false)
            let channel = editor.capabilities.channel
            #expect(
                try await editor.lua(
                    "return #vim.api.nvim_get_autocmds({ group = vim.api.nvim_create_augroup("
                        + "'PicoVimOutline\(channel)', { clear = false }) })") == .int(0))
        }
    }

    @Test func buffersFollowAMoveAndModifiedOnesAreReported() async throws {
        try await withEditor { editor in
            let root = try await editor.lua("return vim.fn.getcwd()").text
            let folder = root + "/pkg [1]"
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try "one\n".write(toFile: folder + "/a.txt", atomically: true, encoding: .utf8)
            try "two\n".write(toFile: folder + "/b.txt", atomically: true, encoding: .utf8)
            _ = try await editor.lua(
                """
                local e = vim.fn.fnameescape
                vim.cmd('edit ' .. e('pkg [1]/a.txt'))
                vim.cmd('vsplit ' .. e('pkg [1]/b.txt'))
                vim.cmd('normal! Ochanged')
                """)
            #expect(try await editor.modifiedBuffers(under: folder) == [folder + "/b.txt"])
            #expect(try await editor.modifiedBuffers(under: folder + "/a.txt").isEmpty)
            // A sibling whose name only starts the same does not count as inside.
            #expect(try await editor.modifiedBuffers(under: root + "/pk").isEmpty)
            _ = try await editor.lua("vim.cmd('write')")
            try FileManager.default.moveItem(atPath: folder, toPath: root + "/lib")
            #expect(try await editor.followMove(from: folder, to: root + "/lib") == 2)
            let names = try await editor.lua(
                """
                local names = {}
                    for _, b in ipairs(vim.api.nvim_list_bufs()) do
                      local name = vim.api.nvim_buf_get_name(b)
                      if name ~= '' then names[#names + 1] = vim.fn.fnamemodify(name, ':.') end
                    end
                return names
                """)
            #expect(names == .array([.string("lib/a.txt"), .string("lib/b.txt")]), "\(names)")
            // Both windows still show them, unmodified, and :w writes to the new place.
            #expect(try await editor.lua("return #vim.api.nvim_tabpage_list_wins(0)") == .int(2))
            #expect(try await editor.lua("return vim.bo.modified") == .bool(false))
            _ = try await editor.lua("vim.cmd('normal! Gomore') vim.cmd('write')")
            #expect(try String(contentsOfFile: root + "/lib/b.txt", encoding: .utf8) == "changed\ntwo\nmore\n")
        }
    }
}
