import IsolatedNeovim
import Testing

@testable import PicoVimCore

/// The system's light or dark mode reaching Neovim.
struct AppearanceTests {
    @Test func followsTheSystemUnlessTheUserSetBackground() async throws {
        let config = """
            vim.g.appearance_events = 0
            vim.api.nvim_create_autocmd('User', { pattern = 'PicoVimAppearance',
              callback = function() vim.g.appearance_events = vim.g.appearance_events + 1 end })
            """
        try await withEditor(config: config) { editor in
            try await editor.setAppearance(dark: false)
            #expect(try await editor.lua("return vim.o.background") == .string("light"))
            #expect(try await editor.lua("return vim.g.picovim_appearance") == .string("light"))
            try await editor.setAppearance(dark: true)
            #expect(try await editor.lua("return vim.o.background") == .string("dark"))
            #expect(try await editor.lua("return vim.g.appearance_events") == .int(2))
            // A user's own ':set' wins; the variable and the event still follow.
            try await editor.input(":set background=dark<CR>")
            try await editor.setAppearance(dark: false)
            #expect(try await editor.lua("return vim.o.background") == .string("dark"))
            #expect(try await editor.lua("return vim.g.picovim_appearance") == .string("light"))
            #expect(try await editor.lua("return vim.g.appearance_events") == .int(3))
        }
    }

    @Test func aBackgroundSetInTheConfigurationIsKept() async throws {
        try await withEditor(config: "vim.o.background = 'dark'") { editor in
            try await editor.setAppearance(dark: false)
            #expect(try await editor.lua("return vim.o.background") == .string("dark"))
        }
    }
}
