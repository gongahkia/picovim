import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore

/// picovim:// links and the Services menu's new buffer.
struct OpenURLTests {
    private func link(_ text: String) -> OpenURL? { URL(string: text).flatMap(OpenURL.init) }

    @Test func readsTextMateStyleLinks() {
        let full = link("picovim://open?url=file:///tmp/a%20b/main.lua&line=12&column=5")
        #expect(full?.path == "/tmp/a b/main.lua")
        #expect(full?.line == 12 && full?.column == 5)
        let bare = link("picovim://open?url=/tmp/x.txt")
        #expect(bare?.path == "/tmp/x.txt" && bare?.line == nil)
        // Not a file, not ours, or out of range: refused or ignored.
        #expect(link("picovim://open?url=https://example.com") == nil)
        #expect(link("picovim://open?url=relative/path") == nil)
        #expect(link("txmt://open?url=file:///tmp/x") == nil)
        #expect(link("picovim://open") == nil)
        #expect(link("picovim://open?url=file:///tmp/x&line=0&column=-3")?.line == nil)
    }

    @Test func opensAtALineAndMakesANewBufferFromText() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("link-\(UUID().uuidString).txt")
        try (1...20).map { "row \($0)" }.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        try await withEditor { editor in
            try await editor.edit(.openAt(url.path, line: 7, column: 3))
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)") == .array([.int(7), .int(2)]))
            // Past the end clamps to the last line.
            try await editor.edit(.openAt(url.path, line: 99, column: 1))
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)[1]") == .int(20))
            try await editor.edit(.newBuffer("first\nsecond"))
            #expect(
                try await editor.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)")
                    == .array([.string("first"), .string("second")]))
            #expect(try await editor.lua("return vim.api.nvim_buf_get_name(0)") == .string(""))
        }
    }
}
