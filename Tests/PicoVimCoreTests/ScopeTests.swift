import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct ScopeTests {
    /// Keeps the latest scope snapshot, so a test can wait with a deadline.
    private actor Scopes {
        private(set) var latest: ScopeSnapshot?
        init(_ editor: NeovimSession) {
            let notices = editor.notices
            Task { await self.read(notices) }
        }
        private func read(_ notices: AsyncStream<EditorNotice>) async {
            for await notice in notices {
                if case .scope(let snapshot) = notice { latest = snapshot }
            }
        }
        func wait(_ description: String, _ matches: (ScopeSnapshot) -> Bool) async throws -> ScopeSnapshot {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                if let latest, matches(latest) { return latest }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw NeovimError.timeout("\(description); last \(String(describing: latest))")
        }
    }

    private static let source =
        (["local M = {}", "function M.outer()", "  local function inner()"]
        + (1...30).map { "    local value\($0) = \($0)" } + ["  end", "  return inner", "end", "return M"])
        .joined(separator: "\n")

    private func load(_ editor: NeovimSession) async throws {
        _ = try await editor.rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    "vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.split(..., '\\n')) vim.bo.filetype = 'lua'"),
                .array([.string(Self.source)]),
            ])
    }

    @Test func aWindowScrolledIntoNestedFunctionsShowsThemOutermostFirst() async throws {
        try await withEditor { editor in
            let scopes = Scopes(editor)
            try await load(editor)
            try await editor.watchScope(enabled: true)
            // At the top, nothing encloses the first line.
            _ = try await scopes.wait("none at top") { $0.windows.isEmpty }
            try await editor.input("15Gzt5j")
            let snapshot = try await scopes.wait("two scopes") { $0.windows.first?.lines.count == 2 }
            let window = try #require(snapshot.windows.first)
            #expect(window.lines.map(\.line) == [2, 3])
            #expect(window.lines.map(\.text) == ["function M.outer()", "  local function inner()"])
            #expect(window.row == 0 && window.column == 0 && window.width == 80)
            // The header never covers the cursor's row.
            try await editor.input("15Gztj")
            let close = try await scopes.wait("one scope") { $0.windows.first?.lines.count == 1 }
            #expect(close.windows.first?.lines.map(\.line) == [3])
            // Clicking a header line jumps there.
            try await editor.jumpToScope(window: window.window, line: 2)
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)") == .array([.int(2), .int(0)]))
            try await editor.watchScope(enabled: false)
            _ = try await scopes.wait("cleared") { $0.windows.isEmpty }
        }
    }

    @Test func treesitterContextKeepsTheJob() async throws {
        try await withEditor(config: "package.loaded['treesitter-context'] = {}") { editor in
            let scopes = Scopes(editor)
            try await load(editor)
            try await editor.input("15Gzt5j")
            try await editor.watchScope(enabled: true)
            try await Task.sleep(for: .milliseconds(300))
            #expect(try await scopes.wait("empty") { $0.windows.isEmpty }.windows.isEmpty)
        }
    }
}
