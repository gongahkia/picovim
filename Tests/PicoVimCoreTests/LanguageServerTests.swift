import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

/// The Language Servers panel lists, restarts and stops Neovim's own clients.
struct LanguageServerTests {
    @Test func listRestartStopAndLog() async throws {
        let config = """
            vim.api.nvim_create_autocmd('VimEnter',{once=true,callback=function()
              vim.cmd('edit one.lua')
              vim.lsp.start({name='picovim-test-peer', root_dir=vim.fn.getcwd(), cmd={'python3', 'lsp-peer.py'}})
            end})
            """
        try await withProfile(config: config) { profile in
            try FileManager.default.copyItem(
                at: fixtureDirectory.appendingPathComponent("lsp-peer.py"),
                to: profile.root.appendingPathComponent("lsp-peer.py"))
            try "local one = 1\n".write(
                to: profile.root.appendingPathComponent("one.lua"), atomically: true, encoding: .utf8)
            let editor = try await profile.launch()
            do {
                let ready = try await editor.lua(
                    "return vim.wait(5000, function() local c = vim.lsp.get_clients()[1] return c and c.initialized end, 10)"
                )
                try #require(ready == .bool(true), "the peer starts")
                var list = try await editor.languageServers()
                #expect(list.log.hasSuffix("lsp.log"))
                // Neovim 0.12 deprecated get_log_path; nothing may warn about it.
                #expect(
                    try await editor.lua("return vim.fn.execute('messages'):find('deprecated') == nil") == .bool(true))
                let client = try #require(list.clients.first)
                #expect(list.clients.count == 1)
                #expect(client.name == "picovim-test-peer" && client.status == "Running" && client.current)
                #expect(client.buffers.count == 1 && client.buffers[0].hasSuffix("one.lua"))
                #expect(
                    client.capabilities == [
                        "hover", "signatureHelp", "codeAction", "documentFormatting", "foldingRange",
                    ])
                #expect(client.command == "python3 lsp-peer.py")
                #expect(
                    URL(fileURLWithPath: client.root).standardized == profile.root.standardized
                        || client.root.hasSuffix(profile.root.lastPathComponent))

                // Restart: a new client for the same buffer.
                #expect(try await editor.languageServer(.restart(client.id)) == "")
                let restarted = try await editor.lua(
                    """
                    return vim.wait(5000, function()
                      local c = vim.lsp.get_clients()
                      return #c == 1 and c[1].id ~= \(client.id) and c[1].initialized
                    end, 10)
                    """)
                #expect(restarted == .bool(true))
                list = try await editor.languageServers()
                let again = try #require(list.clients.first)
                #expect(again.id != client.id && again.current && again.buffers == client.buffers)

                // Stop: gone, and acting on it again says so.
                #expect(try await editor.languageServer(.stop(again.id)) == "")
                let stopped = try await editor.lua(
                    "return vim.wait(5000, function() return #vim.lsp.get_clients() == 0 end, 10)")
                #expect(stopped == .bool(true))
                #expect(try await editor.languageServers().clients.isEmpty)
                #expect(try await editor.languageServer(.stop(again.id)) == "That language server has already stopped")

                // The log opens read-only in a split.
                #expect(try await editor.languageServer(.openLog) == "")
                #expect(
                    try await editor.lua("return {#vim.api.nvim_list_wins(), vim.bo.readonly}")
                        == .array([.int(2), .bool(true)]))
                let shown = try await editor.lua("return vim.fn.resolve(vim.api.nvim_buf_get_name(0))")
                let log = try await editor.lua("return vim.fn.resolve(vim.lsp.log.get_filename())")
                #expect(shown == log)
                try await editor.shutdown()
            } catch {
                try? await editor.discardFixture()
                throw error
            }
        }
    }
}
