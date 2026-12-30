import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

/// A real repository, so that ignore files count for `git grep` too.
func gitInit(_ root: URL) throws {
    let process = Process()
    let git: URL = try #require(Executable.find("git"))
    process.executableURL = git
    process.arguments = ["init", "-q", root.path]
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
}

struct WorkspaceSearchTests {
    private func project() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("picovim-search-\(UUID().uuidString)")
        let files = [
            "a.lua": "local Foo = 1\nprint(foo)\n", "src/b.lua": "-- foo.bar\nreturn foo\n",
            "notes.txt": "nothing here\n", "build/skip.lua": "foo\n", ".gitignore": "build/\n",
        ]
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try gitInit(root)
        return root
    }

    @Test func ripgrepJSONLinesBecomeMatches() {
        let line =
            #"{"type":"match","data":{"path":{"text":"./src/b.lua"},"lines":{"text":"return foo.foo\n"},"line_number":2,"absolute_offset":11,"submatches":[{"match":{"text":"foo"},"start":7,"end":10},{"match":{"text":"foo"},"start":11,"end":14}]}}"#
        let matches = WorkspaceSearch.parseRipgrep(Substring(line))
        #expect(matches.count == 2)
        #expect(matches[0] == .init(path: "src/b.lua", line: 2, column: 8, text: "return foo.foo", range: 7..<10))
        #expect(WorkspaceSearch.parseRipgrep(#"{"type":"begin","data":{}}"#).isEmpty)
        #expect(WorkspaceSearch.parseRipgrep("not json").isEmpty)
        let grep = WorkspaceSearch.parseGrep("src/b.lua:2:8:return foo", .init("foo"))
        #expect(grep == .init(path: "src/b.lua", line: 2, column: 8, text: "return foo", range: 7..<10))
        let plain = WorkspaceSearch.parseGrep("./a.lua:2:print(foo): x", .init("foo"))
        #expect(plain?.column == 7 && plain?.text == "print(foo): x")
    }

    @Test func argumentsFollowTheOptions() {
        let args = WorkspaceSearch.ripgrepArguments(.init("a.b", wholeWord: true, include: "*.lua, src"))
        #expect(args.contains("--fixed-strings") && args.contains("--word-regexp") && args.contains("--smart-case"))
        #expect(args.suffix(3) == ["--", "a.b", "."])
        #expect(args.contains("*.lua") && args.contains("src/**"))
        #expect(
            WorkspaceSearch.ripgrepArguments(.init("x", regex: true, caseSensitive: true)).contains("--case-sensitive"))
        #expect(SearchContext(ignoreCase: true, smartCase: true).caseSensitive == nil)
        #expect(SearchContext(ignoreCase: false).caseSensitive == true)
        #expect(SearchContext(ignoreCase: true).caseSensitive == false)
    }

    @Test(arguments: [true, false]) func searchAndListRespectIgnoreFiles(ripgrep: Bool) async throws {
        let rg = ripgrep ? Executable.find("rg") : nil
        let root = try project()
        defer { try? FileManager.default.removeItem(at: root) }
        let index = await FileIndex.list(root)
        #expect(Set(index.paths) == ["a.lua", "src/b.lua", "notes.txt", ".gitignore"] || index.source == "walk")
        let result = await WorkspaceSearch.run(.init("foo", caseSensitive: false), in: root, ripgrep: rg)
        let found = Set(result.matches.map { "\($0.path):\($0.line)" })
        #expect(found.isSuperset(of: ["a.lua:1", "a.lua:2", "src/b.lua:1", "src/b.lua:2"]))
        #expect(!found.contains("build/skip.lua:1"))
        let exact = await WorkspaceSearch.run(.init("Foo", caseSensitive: true), in: root, ripgrep: rg)
        #expect(exact.matches.map(\.line) == [1])
        let limited = await WorkspaceSearch.run(.init("foo", caseSensitive: false), in: root, limit: 2, ripgrep: rg)
        #expect(limited.matches.count == 2 && limited.truncated)
    }

    @Test func openReplaceAndQuickfixGoThroughNeovim() async throws {
        let root = try project()
        defer { try? FileManager.default.removeItem(at: root) }
        try await withEditor { editor in
            _ = try await editor.lua("vim.o.hidden = false vim.cmd.cd([[\(root.path)]])")
            let context = try await editor.searchContext()
            #expect(URL(fileURLWithPath: context.directory).resolvingSymlinksInPath() == root.resolvingSymlinksInPath())
            #expect(try await editor.open("src/b.lua", line: 2, column: 8) == "")
            #expect(
                try await editor.lua("return {vim.fn.expand('%'), vim.fn.line('.'), vim.fn.col('.')}")
                    == .array([.string("src/b.lua"), .int(2), .int(8)]))
            #expect(try await editor.open("missing dir/x.lua") == "")
            let found = await WorkspaceSearch.run(.init("foo", caseSensitive: true), in: root)
            let lua = found.matches.filter { !$0.path.hasPrefix("build") }
            let pattern = FindQuery("foo", matchCase: true).pattern
            let outcome = try await editor.replace(in: lua, pattern: pattern, with: "a/b&")
            #expect(outcome.error == "")
            #expect(outcome.files == 2)
            #expect(
                try await editor.lua("return vim.fn.getbufline(vim.fn.bufnr('a.lua'), 1, 2)")
                    == .array([.string("local Foo = 1"), .string("print(a/b&)")]))
            // Files are changed in buffers only, never written behind the user's back.
            #expect(
                try String(contentsOf: root.appendingPathComponent("a.lua"), encoding: .utf8).contains("print(foo)"))
            #expect(try await editor.lua("return vim.o.hidden") == .bool(false))
            try await editor.sendToQuickfix(lua, title: "Search: foo")
            #expect(try await editor.lua("return vim.fn.getqflist({ title = 0 }).title") == .string("Search: foo"))
            _ = try await editor.lua("vim.cmd('silent! %bwipeout!')")
        }
    }
}
