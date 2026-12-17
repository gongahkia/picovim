import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct FormattingTests {
    @Test func aLanguageServerFormatsAndWithoutOneTheReasonIsGiven() async throws {
        let config = """
            vim.api.nvim_create_autocmd('VimEnter', { once = true, callback = function()
              vim.cmd('edit spaced.lua')
              vim.lsp.start({ name = 'picovim-test-peer', root_dir = vim.fn.getcwd(), cmd = { 'python3', 'lsp-peer.py' } })
            end })
            """
        try await withProfile(config: config) { profile in
            try FileManager.default.copyItem(
                at: fixtureDirectory.appendingPathComponent("lsp-peer.py"),
                to: profile.root.appendingPathComponent("lsp-peer.py"))
            try "local  spaced  =  1\nreturn   spaced\n".write(
                to: profile.root.appendingPathComponent("spaced.lua"), atomically: true, encoding: .utf8)
            let editor = try await profile.launch()
            do {
                // Wait for the server to attach.
                for _ in 0..<50 {
                    if try await editor.lua("return #vim.lsp.get_clients({ bufnr = 0 })") == .int(1) { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                #expect(try await editor.formatDocument() == "picovim-test-peer")
                #expect(
                    try await editor.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)")
                        == .array([.string("local spaced = 1"), .string("return spaced")]))
                _ = try await editor.lua("vim.cmd('enew')")
                await #expect(throws: NeovimError.self) { _ = try await editor.formatDocument() }
                try await editor.discardFixture()
            } catch {
                try? await editor.discardFixture()
                throw error
            }
        }
    }
}
