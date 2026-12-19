import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

/// Quick Info reads diagnostics and asks the attached server for hover and
/// signature help, through Neovim's own LSP client and the test peer.
struct QuickInfoTests {
    @Test func diagnosticsHoverAndSignatureHelpAtTheCursor() async throws {
        let config = """
            vim.api.nvim_create_autocmd('VimEnter',{once=true,callback=function()
              vim.cmd('edit info.lua')
              vim.lsp.start({
                name='picovim-test-peer', root_dir=vim.fn.getcwd(), cmd={'python3', 'lsp-peer.py'},
                on_attach=function() vim.g.attached = true end,
              })
            end})
            """
        try await withProfile(config: config) { profile in
            try FileManager.default.copyItem(
                at: fixtureDirectory.appendingPathComponent("lsp-peer.py"),
                to: profile.root.appendingPathComponent("lsp-peer.py"))
            try "local greeting = 42\nlocal diagnose = pico_sig(1, 2)\n".write(
                to: profile.root.appendingPathComponent("info.lua"), atomically: true, encoding: .utf8)
            let editor = try await profile.launch()
            do {
                let ready = try await editor.lua(
                    "return vim.wait(5000, function() return vim.g.attached and #vim.diagnostic.get(0) > 0 end, 10)")
                try #require(ready == .bool(true), "the peer attaches and diagnoses")
                // On `greeting`: hover only, and a signature only where there is a call.
                var info = try await editor.quickInfo()
                #expect(info.diagnostics.isEmpty)
                #expect(info.hover == "Hover from PicoVim fixture")
                #expect(info.signature == "pico_sig(first, second)")
                #expect(info.codeActions, "the peer offers code actions")
                // On `diagnose`: its diagnostic, and the active parameter.
                _ = try await editor.lua("vim.api.nvim_win_set_cursor(0, {2, 8})")
                info = try await editor.quickInfo()
                #expect(
                    info.diagnostics == [
                        .init(severity: 1, message: "PicoVim fixture diagnostic", source: "fixture")
                    ])
                let active = try #require(info.activeParameter)
                let label = info.signature.utf16
                #expect(
                    String(
                        label[
                            label.index(
                                label.startIndex, offsetBy: active.lowerBound)..<label.index(
                                    label.startIndex, offsetBy: active.upperBound)])
                        == "second")
                #expect(info.signatureDocumentation == "Joins two values.")
                // Past the diagnostic's range on its line: the line's diagnostic still shows.
                _ = try await editor.lua("vim.api.nvim_win_set_cursor(0, {2, 25})")
                #expect(try await editor.quickInfo().diagnostics.count == 1)
                try await editor.shutdown()
            } catch {
                try? await editor.discardFixture()
                throw error
            }
        }
    }

    @Test func withoutALanguageServerOnlyDiagnosticsCount() async throws {
        try await withProfile { profile in
            let editor = try await profile.launch()
            do {
                #expect(try await editor.quickInfo().isEmpty)
                let namespace = try await editor.lua(
                    """
                    vim.api.nvim_buf_set_lines(0, 0, -1, false, {'one two'})
                    local ns = vim.api.nvim_create_namespace('picovim-quickinfo-test')
                    vim.diagnostic.set(ns, 0, {
                      {lnum=0, col=4, end_col=7, severity=2, message='second word', source='lint', code=7},
                      {lnum=0, col=0, end_col=3, severity=1, message='first word'},
                    })
                    vim.api.nvim_win_set_cursor(0, {1, 5})
                    vim.bo.modified = false
                    return ns
                    """)
                #expect(namespace != .null)
                let info = try await editor.quickInfo()
                #expect(info.diagnostics == [.init(severity: 2, message: "second word", source: "lint", code: "7")])
                #expect(info.hover.isEmpty && info.signature.isEmpty)
                try await editor.shutdown()
            } catch {
                try? await editor.discardFixture()
                throw error
            }
        }
    }
}
