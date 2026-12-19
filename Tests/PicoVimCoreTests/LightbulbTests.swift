import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct LightbulbTests {
    private static func config(lightbulbPlugin: Bool) -> String {
        """
        vim.o.updatetime = 50
        vim.g.probes = 0
        \(lightbulbPlugin ? "package.loaded['nvim-lightbulb'] = {}" : "")
        local request = vim.lsp.buf_request_all
        vim.lsp.buf_request_all = function(buffer, method, ...)
          if method == 'textDocument/codeAction' then vim.g.probes = vim.g.probes + 1 end
          return request(buffer, method, ...)
        end
        vim.api.nvim_create_autocmd('VimEnter', { once = true, callback = function()
          vim.cmd('edit info.lua')
          vim.lsp.start({ name = 'picovim-test-peer', root_dir = vim.fn.getcwd(), cmd = { 'python3', 'lsp-peer.py' },
            on_attach = function() vim.g.attached = true end })
        end })
        """
    }

    private func withFixture(lightbulbPlugin: Bool = false, _ body: (NeovimSession) async throws -> Void)
        async throws
    {
        try await withProfile(config: Self.config(lightbulbPlugin: lightbulbPlugin)) { profile in
            try FileManager.default.copyItem(
                at: fixtureDirectory.appendingPathComponent("lsp-peer.py"),
                to: profile.root.appendingPathComponent("lsp-peer.py"))
            try "local plain = 1\nlocal fixable = 2\nlocal other = 3\n".write(
                to: profile.root.appendingPathComponent("info.lua"), atomically: true, encoding: .utf8)
            let editor = try await profile.launch()
            do {
                let ready = try await editor.lua("return vim.wait(5000, function() return vim.g.attached end, 10)")
                try #require(ready == .bool(true))
                try await body(editor)
                try await editor.discardFixture()
            } catch {
                try? await editor.discardFixture()
                throw error
            }
        }
    }

    /// What one lightbulb notice said.
    private enum Event: Sendable {
        case shown(Lightbulb)
        case hidden
    }

    /// Keeps every lightbulb notice, so a test can wait with a deadline.
    private actor Bulbs {
        private(set) var seen: [Event] = []
        init(_ editor: NeovimSession) {
            let notices = editor.notices
            Task { await self.read(notices) }
        }
        private func read(_ notices: AsyncStream<EditorNotice>) async {
            for await notice in notices {
                guard case .lightbulb(let bulb) = notice else { continue }
                if let bulb { seen.append(.shown(bulb)) } else { seen.append(.hidden) }
            }
        }
        /// The first bulb shown after notice number `count`.
        func shown(after count: Int) async throws -> Lightbulb {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                for event in seen.dropFirst(count) {
                    if case .shown(let bulb) = event { return bulb }
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw NeovimError.timeout("bulb; saw \(seen)")
        }
        /// Waits for a hide after notice number `count`.
        func hidden(after count: Int) async throws {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                for event in seen.dropFirst(count) {
                    if case .hidden = event { return }
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw NeovimError.timeout("hidden; saw \(seen)")
        }
        /// The index of the last bulb shown.
        func lastShown() -> Int {
            seen.lastIndex { if case .shown = $0 { return true } else { return false } } ?? 0
        }
    }

    private func probes(_ editor: NeovimSession) async throws -> Int {
        try await editor.lua("return vim.g.probes").number
    }

    @Test func aBulbShowsWhereActionsExistAndRestingAgainCostsNoRequest() async throws {
        try await withFixture { editor in
            let bulbs = Bulbs(editor)
            try await editor.watchLightbulb(enabled: true)
            // On a line with an action: a bulb at the window's left, on that row.
            try await editor.input("2G")
            let shown = try await bulbs.shown(after: 0)
            #expect(shown.row == 1 && shown.column == 0 && shown.count == 1)
            #expect(try await editor.lua("return vim.api.nvim_get_current_win()") == .int(shown.window))
            // Resting again on the same line asks nothing more.
            let asked = try await probes(editor)
            #expect(asked == 1)
            try await editor.input("l")
            try await Task.sleep(for: .milliseconds(300))
            #expect(try await probes(editor) == asked)
            // A line without actions: the bulb goes, after one probe.
            try await editor.input("j")
            // Only a hide that comes after the bulb counts.
            try await bulbs.hidden(after: await bulbs.lastShown() + 1)
            try await Task.sleep(for: .milliseconds(300))
            #expect(try await probes(editor) == asked + 1)
            // Switched off: no more probes.
            try await editor.watchLightbulb(enabled: false)
            try await editor.input("k")
            try await Task.sleep(for: .milliseconds(300))
            #expect(try await probes(editor) == asked + 1)
        }
    }

    @Test func nvimLightbulbKeepsTheJob() async throws {
        try await withFixture(lightbulbPlugin: true) { editor in
            try await editor.watchLightbulb(enabled: true)
            try await editor.input("2G")
            try await Task.sleep(for: .milliseconds(400))
            #expect(try await probes(editor) == 0)
        }
    }
}
