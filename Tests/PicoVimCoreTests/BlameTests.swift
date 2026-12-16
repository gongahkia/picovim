import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore
@testable import PicoVimPresentation

struct BlameTests {
    @Test func aRepositorysLinesBlameToTheirCommitsAndAuthors() async throws {
        let temporary = FileManager.default.temporaryDirectory.path
        let real = realpath(temporary, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        }
        let root = URL(fileURLWithPath: real ?? temporary).appendingPathComponent("picovim-blame-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func git(_ arguments: String...) async throws {
            let result = await Git.run(["-c", "commit.gpgsign=false"] + arguments, in: root)
            try #require(result.succeeded, "git \(arguments): \(result.error)")
        }
        let file = root.appendingPathComponent("notes.txt")
        try await git("init", "-q")
        try await git("config", "user.email", "me@example.com")
        try await git("config", "user.name", "Me")
        try "one\ntwo\n".write(to: file, atomically: true, encoding: .utf8)
        try await git("add", "notes.txt")
        try await git("commit", "-q", "-m", "First lines")
        try "one\ntwo\nthree\n".write(to: file, atomically: true, encoding: .utf8)
        try await git("-c", "user.name=Ada", "-c", "user.email=ada@example.com", "commit", "-q", "-am", "Add three")
        try "one\nTWO\nthree\n".write(to: file, atomically: true, encoding: .utf8)

        let blame = try #require(await Git.blame(file, in: root))
        #expect(blame.lines.count == 3)
        let first = try #require(blame[1])
        #expect(first.author == "Me" && first.email == "<me@example.com>" && first.summary == "First lines")
        #expect(!first.uncommitted && first.commit.count == 40)
        #expect(blame[2]?.uncommitted == true)
        #expect(blame[3]?.author == "Ada" && blame[3]?.summary == "Add three")
        #expect(blame[0] == nil && blame[4] == nil && FileBlame(porcelain: Data())[1] == nil)
        #expect(Date().timeIntervalSince(first.time) < 600)

        let email = await Git.userEmail(in: root)
        #expect(email == "me@example.com")
        #expect(BlameText.summary(first, you: email) == "You · just now · First lines")
        #expect(BlameText.summary(blame[3]!, you: email).hasPrefix("Ada · "))
        #expect(BlameText.summary(blame[2]!, you: email) == "Not committed yet")
        let shown = try #require(await Git.show(blame[3]!.commit, in: root))
        #expect(
            shown.contains("Add three") && shown.contains("Author: Ada <ada@example.com>")
                && shown.contains("notes.txt"))
        #expect(await Git.show("not a hash", in: root) == nil)
        // Untracked files have no blame.
        let loose = root.appendingPathComponent("loose.txt")
        try "x\n".write(to: loose, atomically: true, encoding: .utf8)
        #expect(await Git.blame(loose, in: root) == nil)
    }

    @Test func agesReadNaturally() {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        let line = BlameLine(
            commit: String(repeating: "a", count: 40), author: "Ada", email: "<ada@example.com>",
            time: now.addingTimeInterval(-3 * 86_400), summary: "Fix it")
        #expect(BlameText.summary(line, you: nil, now: now).hasPrefix("Ada · 3 days ago"))
        #expect(BlameText.summary(line, you: "ADA@example.com", now: now).hasPrefix("You · "))
        #expect(BlameText.detail(line, now: now).contains("ada@example.com"))
    }

    @Test func theObserverReportsTheCurrentFileLineAndStandsAside() async throws {
        try await withEditor { editor in
            var notices = editor.notices.makeAsyncIterator()
            let channel = editor.capabilities.channel
            func next(_ label: String, until done: (CursorLine) -> Bool) async -> CursorLine? {
                let marker = Task {
                    try await Task.sleep(for: .seconds(5))
                    _ = try await editor.lua("vim.rpcnotify(\(channel), 'picovim_line', { line = -1 })")
                }
                defer { marker.cancel() }
                while let notice = await notices.next() {
                    guard case .line(let line) = notice else { continue }
                    if line.line == -1 { break }
                    if done(line) { return line }
                }
                Issue.record("no matching line: \(label)")
                return nil
            }
            _ = try await editor.lua(
                """
                vim.api.nvim_buf_set_name(0, '/tmp/picovim-blame-test.txt')
                vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'a', 'b', 'c' })
                vim.bo.modified = false
                """)
            try await editor.watchCursorLine(enabled: true)
            guard let first = await next("first", until: { $0.line == 1 }) else { return }
            #expect(first.path.hasSuffix("/tmp/picovim-blame-test.txt") && !first.modified && first.asideFor.isEmpty)
            _ = try await editor.lua("vim.api.nvim_win_set_cursor(0, {3, 0}) vim.cmd('doautocmd CursorMoved')")
            _ = await next("third line", until: { $0.line == 3 })
            _ = try await editor.lua(
                "vim.api.nvim_buf_set_lines(0, 0, 1, false, { 'A' }) vim.cmd('doautocmd TextChanged')")
            _ = await next("modified", until: { $0.modified })
            // gitsigns' own line blame takes over.
            _ = try await editor.lua(
                """
                package.loaded['gitsigns.config'] = { config = { current_line_blame = true } }
                vim.cmd('doautocmd CursorMoved')
                """)
            _ = await next("aside", until: { $0.asideFor == "gitsigns" })
            // A special buffer has no path to blame.
            _ = try await editor.lua("vim.cmd('enew') vim.bo.buftype = 'nofile' vim.cmd('doautocmd BufEnter')")
            _ = await next("special", until: { $0.path.isEmpty })
            try await editor.watchCursorLine(enabled: false)
            #expect(
                try await editor.lua(
                    "return #vim.api.nvim_get_autocmds({ group = vim.api.nvim_create_augroup("
                        + "'PicoVimLine\(channel)', { clear = false }) })") == .int(0))
        }
    }
}
