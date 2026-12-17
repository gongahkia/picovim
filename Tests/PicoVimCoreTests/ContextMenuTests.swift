import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

@Suite(.serialized)
struct ContextMenuTests {
    @Test func titlesDropTheAcceleratorMarker() {
        #expect(ContextMenu.Item(name: "&Paste", enabled: true).title == "Paste")
        #expect(ContextMenu.Item(name: "Fish && Chips", enabled: true).title == "Fish & Chips")
        #expect(ContextMenu.Item(name: "-1-", enabled: true).isSeparator)
    }

    @Test func neovimsOwnMenuMovesTheCursorAndRunsItsItems() async throws {
        try await withEditor { editor in
            _ = try await editor.lua(
                """
                vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'first line', 'second line', 'third line here' })
                vim.cmd([[amenu PopUp.PicoVim\\ Test :let g:picked = 1<CR>]])
                """)
            // A click on the third line, sixth column, with 'mousemodel' popup_setpos.
            let menu = try #require(try await editor.contextMenu(row: 2, column: 5))
            #expect(menu.mode == "n")
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)") == .array([.int(3), .int(5)]))
            let titles = menu.items.map(\.title)
            #expect(titles.contains("Paste") && titles.contains("PicoVim Test"))
            #expect(menu.items.first?.isSeparator == false && menu.items.last?.isSeparator == false)
            #expect(menu.misspelled.isEmpty && !menu.language)
            try await editor.runContext(.item("PicoVim Test"), in: menu)
            #expect(try await editor.lua("return vim.g.picked") == .int(1))
        }
    }

    @Test func aClickInsideTheSelectionKeepsItForTheMenu() async throws {
        try await withEditor { editor in
            _ = try await editor.lua(
                """
                vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'alpha', 'beta', 'gamma' })
                vim.cmd([[vmenu PopUp.Shout gU]])
                vim.api.nvim_win_set_cursor(0, { 1, 0 })
                """)
            try await editor.input("Vj")
            let menu = try #require(try await editor.contextMenu(row: 1, column: 2))
            #expect(menu.mode == "v" && menu.items.map(\.title).contains("Shout"))
            try await editor.runContext(.item("Shout"), in: menu)
            #expect(
                try await editor.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)")
                    == .array([.string("ALPHA"), .string("BETA"), .string("gamma")]))

            // Outside the selection, the selection goes and the cursor moves.
            try await editor.input("ggV")
            let outside = try #require(try await editor.contextMenu(row: 2, column: 1))
            #expect(outside.mode == "n" && !outside.items.map(\.title).contains("Shout"))
            #expect(try await editor.lua("return vim.fn.mode()") == .string("n"))
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)") == .array([.int(3), .int(1)]))
        }
    }

    @Test func aMisspelledWordOffersNeovimsSuggestions() async throws {
        try await withEditor { editor in
            _ = try await editor.lua(
                """
                vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'say helo world' })
                vim.o.spelllang = 'en'
                vim.wo.spell = true
                """)
            let menu = try #require(try await editor.contextMenu(row: 0, column: 5))
            #expect(menu.misspelled == "helo" && !menu.suggestions.isEmpty)
            let first = try #require(menu.suggestions.first)
            try await editor.runContext(.suggestion(0), in: menu)
            #expect(try await editor.lua("return vim.api.nvim_get_current_line()") == .string("say \(first) world"))
        }
    }

    @Test func theClickGoesToNeovimWhenTheUserSaysSo() async throws {
        try await withEditor { editor in
            _ = try await editor.lua("vim.o.mousemodel = 'extend'")
            #expect(try await editor.contextMenu(row: 0, column: 0) == nil)
            _ = try await editor.lua("vim.o.mousemodel = 'popup_setpos' vim.keymap.set('n', '<RightMouse>', '<Nop>')")
            #expect(try await editor.contextMenu(row: 0, column: 0) == nil)
        }
    }
}
