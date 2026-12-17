import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

/// Problems against a real Neovim: the snapshot, jumping and live counts.
struct ProblemTests {
    private static let setup = #"""
        local a = vim.api.nvim_create_buf(true, false)
        vim.api.nvim_buf_set_name(a, vim.fn.getcwd() .. '/src/a.lua')
        vim.api.nvim_buf_set_lines(a, 0, -1, false, { 'one', 'two', 'three', 'four' })
        vim.bo[a].modified = false
        local ns = vim.api.nvim_create_namespace('picovim-test')
        vim.diagnostic.set(ns, a, {
          { lnum = 2, col = 1, severity = vim.diagnostic.severity.ERROR, message = 'bad three', source = 'test', code = 'E1' },
          { lnum = 0, col = 0, severity = vim.diagnostic.severity.WARN, message = 'odd one' },
        })
        vim.fn.setqflist({}, ' ', { title = ':grep two', items = {
          { bufnr = a, lnum = 2, col = 1, text = 'two' },
          { text = 'a context line without a location' },
        } })
        return a
        """#

    @Test func snapshotListsDiagnosticsAndQuickfixAndJumps() async throws {
        try await withEditor { editor in
            guard case .int(let buffer) = try await editor.lua(Self.setup) else {
                Issue.record("no buffer")
                return
            }
            let snapshot = try await editor.problemSnapshot()
            #expect(snapshot.diagnostics.count == 2)
            let error = try #require(snapshot.diagnostics.first { $0.severity == .error })
            #expect(error.path == "src/a.lua" && error.line == 3 && error.column == 2 && error.buffer == buffer)
            #expect(error.message == "bad three" && error.source == "test" && error.code == "E1")
            #expect(snapshot.quickfix.count == 1 && snapshot.quickfix[0].index == 1)
            #expect(snapshot.quickfixTitle == ":grep two")
            #expect(try await editor.jump(to: error) == "")
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)") == .array([.int(3), .int(1)]))
            #expect(try await editor.lua("return vim.api.nvim_get_current_buf()") == .int(buffer))
            // Quickfix entries go through :cc.
            #expect(try await editor.jump(to: snapshot.quickfix[0]) == "")
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)[1]") == .int(2))
            // A stale problem reports Neovim's reason instead of failing silently.
            let gone = Problem(buffer: 9999, path: "gone.lua", line: 1, message: "x")
            #expect(try await editor.jump(to: gone) == "The buffer was closed")
            // A line past the end clamps to the last line.
            let past = Problem(buffer: buffer, path: "src/a.lua", line: 99, column: 50, message: "x")
            #expect(try await editor.jump(to: past) == "")
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)") == .array([.int(4), .int(3)]))
        }
    }

    /// The location list belongs to a window: the snapshot reads the one being
    /// edited, even from a float, and jumps go through :ll.
    @Test func theEditedWindowsLocationListIsReadAndJumpedTo() async throws {
        try await withEditor { editor in
            _ = try await editor.lua("vim.api.nvim_set_current_buf((function() \(Self.setup) end)())")
            #expect(try await editor.problemSnapshot().location.isEmpty)
            _ = try await editor.lua(
                """
                vim.fn.setloclist(0, {}, ' ', { title = ':lgrep four', items = {
                  { bufnr = vim.api.nvim_get_current_buf(), lnum = 4, col = 2, text = 'four', type = 'W' },
                  { bufnr = vim.api.nvim_get_current_buf(), lnum = 1, col = 1, text = 'one' },
                } })
                vim.api.nvim_win_set_cursor(0, { 1, 0 })
                vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true,
                  { relative = 'editor', row = 1, col = 1, width = 10, height = 2 })
                """)
            let snapshot = try await editor.problemSnapshot()
            #expect(snapshot.location.map(\.line) == [4, 1])
            #expect(snapshot.location[0].kind == .location && snapshot.location[0].severity == .warning)
            #expect(snapshot.locationTitle == ":lgrep four")
            #expect(snapshot.location[0].id != snapshot.quickfix[0].id)
            #expect(try await editor.jump(to: snapshot.location[0]) == "")
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)") == .array([.int(4), .int(1)]))
            #expect(try await editor.lua("return vim.fn.getloclist(0, { idx = 0 }).idx") == .int(1))
        }
    }

    @Test func countsArriveOncePerBurstAndStopWhenSwitchedOff() async throws {
        try await withEditor { editor in
            try await editor.watchProblems(enabled: true)
            var notices = editor.notices.makeAsyncIterator()
            #expect(await next(&notices) == .problems(ProblemCounts()))
            _ = try await editor.lua(Self.setup)
            // Fifty changes in one burst produce one report.
            _ = try await editor.lua(
                """
                local ns = vim.api.nvim_create_namespace('burst')
                for i = 1, 50 do
                  vim.diagnostic.set(ns, 0, { { lnum = 0, col = 0, message = 'm' .. i, severity = 3 } })
                end
                """)
            var last: EditorNotice?
            var reports = 0
            while let notice = await next(&notices, within: .milliseconds(600)) {
                last = notice
                reports += 1
            }
            #expect(reports <= 2)
            #expect(last == .problems(ProblemCounts(errors: 1, warnings: 1, infos: 1)))
            try await editor.watchProblems(enabled: false)
            _ = try await editor.lua("vim.diagnostic.reset()")
            #expect(await next(&notices, within: .milliseconds(600)) == nil)
        }
    }

    @Test func malformedCountsAreIgnored() {
        #expect(EditorNotice(method: "picovim_problems", arguments: [.string("x")]) == nil)
        #expect(
            EditorNotice(method: "picovim_problems", arguments: [.map(["errors": .int(-3), "hints": .int(2)])])
                == .problems(ProblemCounts(hints: 2)))
    }

    private func next(
        _ iterator: inout AsyncStream<EditorNotice>.Iterator, within limit: Duration = .seconds(2)
    ) async -> EditorNotice? {
        let box = IteratorBox(iterator)
        let result = await withTaskGroup(of: EditorNotice?.self) { group in
            group.addTask { await box.next() }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        iterator = box.iterator
        return result
    }

    /// Without trouble.nvim there is no Trouble section to offer.
    @Test func withoutTroubleThereAreNoModes() async throws {
        try await withEditor { editor async throws in
            #expect(try await editor.trouble(mode: "diagnostics") == nil)
        }
    }
}
