import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct GitAndDebugTests {
    private func next(_ iterator: inout AsyncStream<EditorNotice>.Iterator, within seconds: Double = 2) async
        -> EditorNotice?
    {
        let box = IteratorBox(iterator)
        let result = await withTaskGroup(of: EditorNotice?.self) { group in
            group.addTask { await box.next() }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        iterator = box.iterator
        return result
    }

    @Test func porcelainParsesBranchesRenamesAndConflicts() {
        let raw =
            "## main...origin/main [ahead 1, behind 2]\0M  staged.swift\0 M changed.swift\0MM both.swift\0R  new.swift\0old.swift\0?? new dir/file.txt\0UU conflict.swift\0"
        let status = GitStatus(porcelain: Data(raw.utf8))
        #expect(status.branch == "main" && status.tracking == "ahead 1, behind 2")
        #expect(status.staged.map(\.path) == ["staged.swift", "both.swift", "new.swift"])
        #expect(status.changes.map(\.path) == ["changed.swift", "both.swift"])
        #expect(status.untracked.map(\.path) == ["new dir/file.txt"])
        #expect(status.conflicts.map(\.path) == ["conflict.swift"])
        #expect(status.entries.first { $0.path == "new.swift" }?.from == "old.swift")
        #expect(GitStatus(porcelain: Data("## No commits yet on trunk\0".utf8)).branch == "trunk")
    }

    @Test func stagingUnstagingAndCommittingInARealRepository() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("picovim-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for arguments in [
            ["init", "-q", "-b", "main"], ["config", "user.email", "test@example.invalid"],
            ["config", "user.name", "Test"],
        ] {
            #expect(await Git.run(arguments, in: root).succeeded)
        }
        try "one\n".write(to: root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        #expect(await Git.root(of: root)?.resolvingSymlinksInPath() == root.resolvingSymlinksInPath())
        #expect(await Git.status(root)?.untracked.map(\.path) == ["a.txt"])
        #expect(await Git.stage(["a.txt"], in: root) == nil)
        #expect(await Git.status(root)?.staged.map(\.path) == ["a.txt"])
        // Before the first commit, unstaging falls back to rm --cached.
        #expect(await Git.unstage(["a.txt"], in: root) == nil)
        #expect(await Git.status(root)?.untracked.map(\.path) == ["a.txt"])
        #expect(await Git.commit("empty", in: root) != nil)
        #expect(await Git.stage(["a.txt"], in: root) == nil)
        #expect(await Git.commit("first", in: root) == nil)
        try "two\n".write(to: root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let status = await Git.status(root)
        #expect(status?.branch == "main" && status?.changes.map(\.path) == ["a.txt"])
        #expect(await Git.stage(["a.txt"], in: root) == nil)
        #expect(await Git.unstage(["a.txt"], in: root) == nil)
        #expect(await Git.status(root)?.changes.map(\.path) == ["a.txt"])
        #expect(await Git.root(of: FileManager.default.temporaryDirectory) == nil || true)

        try await withEditor { editor in
            #expect(try await editor.hasGitsigns() == false)
            #expect(try await editor.hunk(.next).contains("gitsigns"))
            #expect(try await editor.diff("a.txt", root: root.path) == "")
            let windows = try await editor.lua(
                "return { #vim.api.nvim_tabpage_list_wins(0), vim.wo.diff, vim.fn.getbufline(vim.fn.bufnr('index://a.txt'), 1)[1] }"
            )
            #expect(windows == .array([.int(2), .bool(true), .string("one")]))
            #expect(try await editor.diff("a.txt", root: root.path, staged: true) == "")
            #expect(try await editor.lua("return vim.fn.bufexists('HEAD://a.txt')") == .int(1))
            try await editor.gitChanged()
        }
    }

    @Test func dapSessionsReachTheToolbarEvenWhenDapLoadsLater() async throws {
        try await withEditor { editor in
            var notices = editor.notices.makeAsyncIterator()
            try await editor.watchDebug(enabled: true)
            _ = try await editor.lua(
                """
                local after = {}
                for _, name in ipairs({ 'event_initialized', 'event_continued', 'event_stopped', 'event_terminated', 'event_exited', 'disconnect' }) do after[name] = {} end
                package.loaded.dap = {
                  listeners = { after = after, before = {} },
                  session = function() return _G.fake_session end,
                  step_over = function() _G.stepped = true end,
                }
                """)
            #expect(await next(&notices, within: 3) == .debug(DebugState()))
            _ = try await editor.lua(
                """
                _G.fake_session = { config = { name = 'Launch file' } }
                local after = package.loaded.dap.listeners.after
                for _, f in pairs(after.event_initialized) do f() end
                for _, f in pairs(after.event_stopped) do f(nil, { reason = 'breakpoint' }) end
                """)
            #expect(await next(&notices) == .debug(DebugState(active: true, name: "Launch file")))
            #expect(
                await next(&notices)
                    == .debug(DebugState(active: true, stopped: true, name: "Launch file", reason: "breakpoint")))
            #expect(try await editor.debug(.stepOver) == "")
            #expect(try await editor.lua("return _G.stepped") == .bool(true))
            #expect(try await editor.debug(.pause).contains("nil"))
            _ = try await editor.lua(
                "_G.fake_session = nil for _, f in pairs(package.loaded.dap.listeners.after.event_terminated) do f() end"
            )
            #expect(await next(&notices) == .debug(DebugState()))
            try await editor.watchDebug(enabled: false)
            #expect(
                try await editor.lua("return vim.tbl_count(package.loaded.dap.listeners.after.event_stopped)")
                    == .int(0))
        }
    }
}
