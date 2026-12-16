import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

/// The notice observer against a real Neovim: native `vim.notify`, standing
/// aside for a configured one, and progress from both events.
struct NoticeTests {
    /// The next notice within two seconds, or nil.
    private func next(_ iterator: inout AsyncStream<EditorNotice>.Iterator) async -> EditorNotice? {
        let box = IteratorBox(iterator)
        let result = await withTaskGroup(of: EditorNotice?.self) { group in
            group.addTask { await box.next() }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        iterator = box.iterator
        return result
    }

    @Test func stockNotifyBecomesNativeWithoutAPrompt() async throws {
        try await withEditor { editor in
            try await editor.watchNotices(notifications: true)
            var notices = editor.notices.makeAsyncIterator()
            _ = try await editor.lua(
                "vim.notify('first line\\nsecond line', vim.log.levels.ERROR, { title = 'Build' })")
            #expect(
                await next(&notices)
                    == .notification(.init(message: "first line\nsecond line", level: .error, title: "Build")))
            _ = try await editor.lua("vim.notify({ answer = 42 })")
            #expect(await next(&notices) == .notification(.init(message: "{\n  answer = 42\n}")))
            // A multi-line error never stops at hit-enter, and nothing reached the grid's messages.
            #expect(try await editor.awaitingPromptInput() == false)
            #expect(try await editor.lua("return vim.fn.execute('messages'):find('second line') == nil") == .bool(true))
            // Switching the setting off gives Neovim its own function back.
            try await editor.watchNotices(notifications: false)
            #expect(
                try await editor.lua("return debug.getinfo(vim.notify, 'S').source:find('editor', 1, true) ~= nil")
                    == .bool(true))
        }
    }

    @Test func aConfiguredNotifyIsLeftAlone() async throws {
        let config = "vim.notify = function(msg) _G.configured = msg end"
        try await withEditor(config: config) { editor in
            try await editor.watchNotices(notifications: true)
            var notices = editor.notices.makeAsyncIterator()
            _ = try await editor.lua("vim.notify('mine')")
            #expect(try await editor.lua("return _G.configured") == .string("mine"))
            #expect(await next(&notices) == nil)
        }
    }

    @Test func lspProgressArrivesThrottledAndStandsAsideForFidget() async throws {
        try await withEditor { editor in
            try await editor.watchNotices(notifications: false)
            var notices = editor.notices.makeAsyncIterator()
            func progress(_ kind: String, _ percent: Int) -> String {
                """
                vim.api.nvim_exec_autocmds('LspProgress', { pattern = '\(kind)', data = { client_id = 99,
                  params = { token = 'index', value = { kind = '\(kind)', title = 'Indexing',
                  message = '\(percent) files', percentage = \(percent) } } } })
                """
            }
            _ = try await editor.lua(progress("begin", 0))
            #expect(
                await next(&notices)
                    == .progress(
                        .init(
                            id: "lsp.99.index", source: "LSP", title: "Indexing", message: "0 files", percent: 0)))
            // Fifty reports in one burst are throttled, and the end always arrives.
            _ = try await editor.lua((1...50).map { progress("report", $0) }.joined(separator: "\n"))
            _ = try await editor.lua(progress("end", 100))
            var seen: [EditorNotice.Progress] = []
            while let notice = await next(&notices), case .progress(let item) = notice {
                seen.append(item)
                if item.finished { break }
            }
            #expect(seen.count < 10, "\(seen.count) updates for a burst of 50")
            #expect(seen.last?.status == .success && seen.last?.percent == 100)
            // With fidget loaded, PicoVim shows nothing.
            _ = try await editor.lua("package.loaded.fidget = {}")
            _ = try await editor.lua(progress("begin", 0))
            #expect(await next(&notices) == nil)
        }
    }

    @Test func coreProgressMessagesArrive() async throws {
        try await withEditor { editor in
            guard try await editor.lua("return vim.fn.exists('##Progress')") == .int(1) else {
                print("Progress event: needs Neovim 0.12")
                return
            }
            try await editor.watchNotices(notifications: false)
            var notices = editor.notices.makeAsyncIterator()
            _ = try await editor.lua(
                """
                local opts = { kind = 'progress', source = 'my-plugin', title = 'Sync', status = 'running', percent = 10 }
                opts.id = vim.api.nvim_echo({ { 'fetching' } }, false, opts)
                _G.progress_id = opts.id
                """)
            guard case .progress(let started)? = await next(&notices) else {
                Issue.record("no progress notice")
                return
            }
            #expect(started.source == "my-plugin" && started.title == "Sync" && started.message == "fetching")
            #expect(started.status == .running && started.percent == 10 && started.id.hasPrefix("msg."))
            _ = try await editor.lua(
                """
                vim.api.nvim_echo({ { 'done' } }, false, { id = _G.progress_id, kind = 'progress',
                  source = 'my-plugin', title = 'Sync', status = 'success', percent = 100 })
                """)
            guard case .progress(let finished)? = await next(&notices) else {
                Issue.record("no finishing notice")
                return
            }
            #expect(finished.id == started.id && finished.status == .success && finished.message == "done")
        }
    }

    @Test func malformedNoticesAreIgnored() {
        #expect(EditorNotice(method: "picovim_notify", arguments: [.map(["level": .int(4)])]) == nil)
        #expect(EditorNotice(method: "picovim_progress", arguments: [.map(["id": .string("x")])]) == nil)
        #expect(
            EditorNotice(method: "picovim_notify", arguments: [.map(["message": .string("hi"), "level": .int(99)])])
                == .notification(.init(message: "hi", level: .error)))
    }
}

/// Lets a test hand a stream iterator to a child task and take it back.
private final class IteratorBox: @unchecked Sendable {
    var iterator: AsyncStream<EditorNotice>.Iterator
    init(_ iterator: AsyncStream<EditorNotice>.Iterator) { self.iterator = iterator }
    func next() async -> EditorNotice? { await iterator.next() }
}
