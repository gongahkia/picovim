import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore

struct LivePresentationTests {
    @Test func realModesChangeCursorShapeAndWideCellCoverage() async throws {
        let config = """
            vim.cmd("highlight Marker guifg=#101010 guibg=#ffaa11")
            vim.o.guicursor = "n:block-Marker,i:ver30,r:hor15"
            vim.api.nvim_buf_set_lines(0, 0, -1, false, { '界abc' })
            """
        try await withEditor(config: config) { editor in
            let initial = try await nextMatch(in: editor.frames, "custom cursor") { frame in
                frame.rows[0][0].text == "界" && frame.cursorStyle.highlight != 0
            }
            let normal = try #require(Screen(initial)?.cursor)
            #expect(normal.width == 2 && normal.style.shape == .block)
            #expect(normal.foreground == 0x101010 && normal.background == 0xffaa11)
            try await editor.input("i")
            let insert = try await nextMatch(in: editor.frames, "insert") { $0.mode == "insert" }
            #expect(insert.cursorStyle.shape == .vertical && insert.cursorStyle.percentage == 30)
            try await editor.input("<Esc>R")
            let replace = try await nextMatch(in: editor.frames, "replace") { $0.mode == "replace" }
            #expect(replace.cursorStyle.shape == .horizontal && replace.cursorStyle.percentage == 15)
            try await editor.input("<Esc>:set guicursor=<CR>")
            let reset = try await nextMatch(in: editor.frames, "disabled styling") {
                $0.mode == "normal" && $0.cursorStyle.highlight == 0
            }
            #expect(reset.cursorStyle.shape == .block)
        }
    }

    @Test func fontChangesAndOversizedCursorPercentagesReachPresentation() async throws {
        try await withEditor(config: "vim.o.guicursor = 'n:ver150'") { editor in
            let frame = try await nextMatch(in: editor.frames, "wide bar") { $0.cursorStyle.percentage == 150 }
            let cursor = try #require(Screen(frame)?.cursor)
            let geometry = GridGeometry(advance: 8, ascent: 12, descent: 4, leading: 0, scale: 2)
            #expect(cursor.style.shape == .vertical)
            #expect(geometry.cursorRect(cursor).width == geometry.cell.width)
            try await editor.input(":set guifont=Menlo:h16 linespace=3<CR>")
            let updated = try await nextMatch(in: editor.frames, "font settings") {
                $0.guiFont == "Menlo:h16" && $0.lineSpace == 3
            }
            #expect(updated.sequence > frame.sequence)
        }
    }

    @Test func transparentCursorHighlightHidesOnlyTheRequestedMode() async throws {
        let config = """
            vim.cmd('highlight Transparent guibg=#abcdef blend=100')
            vim.cmd('highlight Partial guibg=#ffccaa blend=30')
            vim.o.guicursor = 'n:block-Transparent,i:ver20-Partial'
            """
        try await withEditor(config: config) { editor in
            let normal = try await nextMatch(in: editor.frames, "transparent cursor") {
                $0.cursor != nil && !$0.cursorHidden && $0.highlights[$0.cursorStyle.highlight]?.blend == 100
            }
            let screen = try #require(Screen(normal))
            #expect(screen.cursor == nil)
            try await editor.input("i")
            let insert = try await nextMatch(in: editor.frames, "translucent cursor") { $0.mode == "insert" }
            let cursor = try #require(Screen(insert, replacing: screen)?.cursor)
            #expect(cursor.blend == 30 && cursor.background == 0xffccaa)
        }
    }

    @Test func queuedFramesKeepTheLatestGridAndAllEarlierMutations() async throws {
        try await withEditor { editor in
            _ = try await nextMatch(in: editor.frames, "first frame")
            for row in 0..<16 {
                let code = "vim.api.nvim_buf_set_lines(0, \(row), -1, false, { 'line \(row)' }); vim.cmd('redraw!')"
                try await editor.rpc.call("nvim_exec_lua", [.string(code), .array([])])
            }
            let last = try await nextMatch(in: editor.frames, "latest grid")
            #expect(last.sequence > 15)
            let screen = try #require(Screen(last))
            for row in 0..<16 {
                #expect(screen.frame.rows[row].map(\.text).joined().hasPrefix("line \(row) "))
            }
        }
    }
}
