extension NeovimSession {
    /// Tells Neovim whether macOS is in dark mode, as a terminal's colours
    /// tell terminal Neovim. Sets `g:picovim_appearance` to "dark" or "light"
    /// and fires `User PicoVimAppearance` for configurations that switch
    /// colorschemes. Sets 'background' by Neovim's own rule for terminals:
    /// only while nothing but this automatic detection has set it, so a
    /// configuration or colorscheme that sets it keeps its choice.
    package func setAppearance(dark: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local dark = ...
                    local value = dark and 'dark' or 'light'
                    local function apply()
                      vim.g.picovim_appearance = value
                      local info = vim.api.nvim_get_option_info2('background', {})
                      -- -8 is Lua, as Neovim's own detection and this function set it.
                      if (not info.was_set or info.last_set_sid == -8) and vim.o.background ~= value then
                        vim.o.background = value
                      end
                      vim.api.nvim_exec_autocmds('User', { pattern = 'PicoVimAppearance', modeline = false })
                    end
                    if vim.v.vim_did_enter == 1 then
                      apply()
                    else
                      vim.api.nvim_create_autocmd('VimEnter', { once = true, nested = true, callback = apply })
                    end
                    """), .array([.bool(dark)]),
            ])
    }
}
