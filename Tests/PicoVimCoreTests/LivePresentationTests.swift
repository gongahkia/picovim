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
            #expect(updated.mouseHide)
            try await editor.input(":set nomousehide<CR>")
            _ = try await nextMatch(in: editor.frames, "pointer kept while typing") { !$0.mouseHide }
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

    @Test func demoUsesRealSplitsHighlightChangesAndCompleteFrames() async throws {
        let profile = try Profile.demo()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 112, height: 32)
        do {
            var previous: Screen?
            var rightColumn = 0
            var rightBuffer: BufferID?
            var originalWidth = 0
            for step in Array(1...10) + [1] {
                if previous != nil { try await editor.input("<Space>") }
                let frame = try await demoFrame(step, in: editor)
                let screen = try #require(Screen(frame, replacing: previous))
                let windows = try await editor.state().tabpages[0].windows
                try #require(windows.count == (step == 8 ? 3 : 2))
                let left = windows[0]
                let right = windows[1]
                func line(_ row: Int) -> String { frame.rows[row].map(\.text).joined() }
                func style(_ row: Int, _ col: Int) -> Style { screen.palette[frame.rows[row][col].highlight] }
                let overlay = frame.rows.contains { $0.map(\.text).joined().contains("Neovim floating window") }
                #expect(overlay == (step == 8))
                // The bitmap test samples the float's trailing padding, clear
                // of glyphs both before and after the overlay is dismissed.
                if (7...9).contains(step) {
                    #expect(frame.rows[4][31].text == " ")
                    #expect((style(4, 31).background != screen.palette.normal.background) == (step == 8))
                }
                #expect(screen.cursor != nil)
                switch step {
                case 1:
                    #expect(left.column == 0 && right.column > left.width)
                    #expect(left.buffer != right.buffer)
                    rightColumn = right.column
                    rightBuffer = right.buffer
                    originalWidth = left.width
                    #expect(line(1).hasPrefix("local city = \"Kyoto\""))
                    #expect(line(5).contains("京都") && line(6).contains("Cafe\u{301}   🙂"))
                    #expect(line(7).contains("\u{e0b0}"))
                    #expect(frame.rows[5][rightColumn + 1].text == "")
                    #expect(line(30).contains("evening.lua") && line(30).contains("notes.txt"))
                    #expect(screen.palette.normal.background == 0x17202a)
                    #expect(style(0, rightColumn).background != screen.palette.normal.background)
                    #expect(style(1, 0).foreground != style(1, 14).foreground)
                    #expect(style(2, rightColumn).bold && style(2, rightColumn + 7).italic)
                    #expect(style(3, rightColumn).underline == .single)
                    #expect(style(3, rightColumn + 12).underline == .curl)
                    #expect(style(3, rightColumn + 24).strikethrough)
                case 2: #expect(screen.cursor?.row == 6 && previous?.cursor?.row == 1)
                case 3: #expect(line(1).hasPrefix("local city = \"Osaka\""))
                case 4:
                    #expect(style(2, rightColumn).foreground == 0xffb454)
                    #expect(style(2, rightColumn).background == 0x55321a)
                case 5: #expect(line(0).hasPrefix("local value_013"))
                case 6:
                    #expect(right.buffer != rightBuffer)
                    #expect(line(0).contains("Shared buffers"))
                case 7: #expect(left.width > originalWidth)
                case 10:
                    #expect(screen.palette.normal.background == 0xf7f5ee)
                    #expect(right.buffer == rightBuffer)
                default: break
                }
                previous = screen
            }
            try await editor.shutdown()
        } catch {
            try? await editor.discardFixture()
            throw error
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
