import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore

let fixtureDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Fixtures")

struct PluginSurfaceTests {
    @Test func builtinLSPAttachesAndRendersHoverThroughTheComposedGrid() async throws {
        let config = """
            local api = vim.api
            api.nvim_create_autocmd('VimEnter',{once=true,callback=function()
              vim.cmd('edit hover.lua')
              vim.o.laststatus = 2
              vim.keymap.set('n','K',vim.lsp.buf.hover)
              vim.lsp.start({
                name='picovim-test-peer', root_dir=vim.fn.getcwd(),
                cmd={'python3', 'lsp-peer.py'},
                on_attach=function() vim.o.statusline='LSP ATTACHED'; vim.cmd('redrawstatus') end,
              })
            end})
            """
        try await withProfile(config: config) { profile in
            try FileManager.default.copyItem(
                at: fixtureDirectory.appendingPathComponent("lsp-peer.py"),
                to: profile.root.appendingPathComponent("lsp-peer.py"))
            try "local greeting = 42\n".write(
                to: profile.root.appendingPathComponent("hover.lua"),
                atomically: true, encoding: .utf8)
            let editor = try await profile.launch()
            do {
                try await editor.watchWorkspace()
                _ = try await nextMatch(in: editor.frames, "LSP attached") { $0.contains("LSP ATTACHED") }
                try await editor.input("wK")
                _ = try await nextMatch(in: editor.frames, "LSP hover") { $0.contains("Hover from PicoVim fixture") }
                let state = try await editor.state()
                #expect(state.tabpages[0].windows.contains { $0.floating })
                try await editor.input("0")
                _ = try await nextMatch(in: editor.frames, "hover dismissed") {
                    !$0.contains("Hover from PicoVim fixture")
                }
                try await editor.shutdown()
            } catch {
                try? await editor.discardFixture()
                throw error
            }
        }
    }

    /// What lspconfig and mason users see most: an underlined error with its
    /// own colour, a sign, virtual text and a bordered float.
    @Test func lspDiagnosticsReachTheGridWithUndercurlSignVirtualTextAndFloat() async throws {
        let config = """
            local api = vim.api
            vim.diagnostic.config({virtual_text={prefix='■'}, signs={text={[vim.diagnostic.severity.ERROR]='E'}},
                                   underline=true, float={border='rounded', source=true}})
            api.nvim_set_hl(0, 'DiagnosticUnderlineError', {undercurl=true, sp='#ff0000'})
            api.nvim_create_autocmd('VimEnter',{once=true,callback=function()
              vim.cmd('edit diagnose.lua')
              vim.wo.signcolumn = 'yes'
              vim.lsp.start({name='picovim-test-peer', root_dir=vim.fn.getcwd(), cmd={'python3', 'lsp-peer.py'}})
            end})
            """
        try await withProfile(config: config) { profile in
            try FileManager.default.copyItem(
                at: fixtureDirectory.appendingPathComponent("lsp-peer.py"),
                to: profile.root.appendingPathComponent("lsp-peer.py"))
            try "local diagnose = 42\n".write(
                to: profile.root.appendingPathComponent("diagnose.lua"), atomically: true, encoding: .utf8)
            let editor = try await profile.launch()
            do {
                let frame = try await nextMatch(in: editor.frames, "diagnostic drawn") {
                    $0.contains("PicoVim fixture diagnostic")
                }
                let row = try #require(frame.rows.firstIndex { $0.map(\.text).joined().contains("local diagnose") })
                let cells = frame.rows[row]
                let text = cells.map(\.text).joined()
                #expect(text.hasPrefix("E "), "error sign in the sign column")
                #expect(text.contains("■ PicoVim fixture diagnostic"), "virtual text after the line")
                let start = try #require(text.range(of: "diagnose")).lowerBound.utf16Offset(in: text)
                let word = Set(cells[start..<(start + 8)].map(\.highlight))
                #expect(word.count == 1, "one highlight across the diagnosed word")
                let id = try #require(word.first)
                let curled = try #require(frame.highlights[id])
                #expect(curled.traits.contains("undercurl") && curled.special == 0xff0000)
                #expect(!(frame.highlights[cells[start - 1].highlight]?.traits.contains("undercurl") ?? false))
                let style = Palette(frame)[id]
                #expect(style.underline == .curl && style.special == 0xff0000)

                _ = try await editor.lua("vim.diagnostic.open_float()")
                _ = try await nextMatch(in: editor.frames, "diagnostic float") {
                    $0.contains("╭") && $0.contains("fixture: PicoVim fixture diagnostic")
                }
                #expect(try await editor.state().tabpages[0].windows.contains { $0.floating })
                try await editor.input("w")
                _ = try await nextMatch(in: editor.frames, "float dismissed") { !$0.contains("╭") }
                try await editor.shutdown()
            } catch {
                try? await editor.discardFixture()
                throw error
            }
        }
    }

    @Test func builtinTreeSitterHighlightsLuaAndTracksEdits() async throws {
        let config = """
            vim.cmd('syntax off')
            vim.bo.filetype='lua'
            vim.api.nvim_buf_set_lines(0,0,-1,false,{'local greeting = 42'})
            vim.treesitter.start(0, 'lua')
            vim.api.nvim_set_hl(0, '@number', { fg='#bf6124' })
            vim.api.nvim_set_hl(0, '@number.lua', { fg='#bf6124' })
            """
        try await withEditor(config: config) { editor in
            _ = try await nextMatch(in: editor.frames, "tree-sitter number") { frame in
                let cell = frame.rows[0][17]
                return cell.text == "4" && frame.highlights[cell.highlight]?.foreground == 0xbf6124
            }
            try await editor.input("gg0f4cwtrue<Esc>")
            _ = try await nextMatch(in: editor.frames, "tree-sitter boolean") { frame in
                let cell = frame.rows[0][17]
                return frame.contains("greeting = true") && frame.highlights[cell.highlight]?.foreground != 0xbf6124
            }
            #expect(
                try await editor.lua("return vim.treesitter.get_parser():parse()[1]:root():type()") == .string("chunk"))
        }
    }

    @Test func nativeCompletionAndCommandLineKeepNeovimsPopupAndMappings() async throws {
        let config = """
            vim.o.completeopt='menu,menuone,noselect'
            vim.keymap.set('i','<F7>',function()
              vim.fn.complete(1,{'CandidateAlpha', 'CandidateOmega'})
            end)
            vim.keymap.set('c','<C-g>', 'let g:from_prompt=17')
            """
        try await withEditor(config: config) { editor in
            try await editor.watchWorkspace()
            try await editor.input("i<F7>")
            _ = try await nextMatch(in: editor.frames, "Neovim completion menu") { $0.contains("CandidateOmega") }
            _ = try await nextWorkspace(editor, "completion visible") { $0.state.popupVisible }
            try await editor.input("<C-n><C-y><Esc>")
            _ = try await nextMatch(in: editor.frames, "completion accepted") {
                $0.contains("CandidateAlpha") && !$0.contains("CandidateOmega")
            }
            _ = try await nextWorkspace(editor, "completion dismissed") { !$0.state.popupVisible }
            try await editor.input(":<C-g><CR>")
            #expect(try await editor.lua("return vim.g.from_prompt") == .int(17))
        }
    }
}
