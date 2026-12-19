/// Where a code-action lightbulb goes: the screen cell at the left of the
/// cursor's line in the current window, and how many actions are offered.
package struct Lightbulb: Equatable, Sendable {
    package let window: Int
    package let row: Int
    package let column: Int
    package let count: Int

    package init(window: Int, row: Int, column: Int, count: Int) {
        self.window = window
        self.row = row
        self.column = column
        self.count = count
    }

    init?(_ info: [String: Value]) {
        func number(_ key: String) -> Int? {
            if case .int(let value)? = info[key] { return Int(clamping: value) }
            return nil
        }
        guard let window = number("window"), let row = number("row"), let column = number("column"),
            let count = number("count"), row >= 0, column >= 0, count > 0
        else { return nil }
        self.init(window: window, row: row, column: column, count: count)
    }
}

extension NeovimSession {
    /// Sends `picovim_lightbulb` while `enabled`: after the cursor rests
    /// ('updatetime', CursorHold) on a line of a buffer whose language
    /// servers offer code actions, one `textDocument/codeAction` request for
    /// that line, and where the bulb goes if any action comes back; an empty
    /// notice when it should go. A probe is skipped while the window, line,
    /// text and the line's diagnostics are as last asked, so resting again
    /// costs nothing. nvim-lightbulb, when loaded, keeps the job.
    package func watchLightbulb(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.lightbulbScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    private static let lightbulbScript = #"""
        local channel, enabled = ...
        local api = vim.api
        local group = api.nvim_create_augroup('PicoVimLightbulb' .. channel, { clear = true })
        local function notify(payload) pcall(vim.rpcnotify, channel, 'picovim_lightbulb', payload) end
        notify({})
        if not enabled then return end

        local shown, asked, probe = nil, nil, 0
        local function clear()
          if shown then
            shown = nil
            notify({})
          end
        end
        local function place()
          if not shown or not api.nvim_win_is_valid(shown.window) then return clear() end
          local position = vim.fn.screenpos(shown.window, shown.line, 1)
          if position.row == 0 then return clear() end
          local corner = vim.fn.win_screenpos(shown.window)
          notify({ window = shown.window, row = position.row - 1, column = corner[2] - 1, count = shown.count })
        end
        local function check()
          probe = probe + 1
          local id = probe
          if package.loaded['nvim-lightbulb'] then return clear() end
          local window = api.nvim_get_current_win()
          if api.nvim_win_get_config(window).relative ~= '' then return clear() end
          local buffer = api.nvim_win_get_buf(window)
          if vim.bo[buffer].buftype ~= '' then return clear() end
          local clients = vim.lsp.get_clients({ bufnr = buffer, method = 'textDocument/codeAction' })
          if #clients == 0 then return clear() end
          local line = api.nvim_win_get_cursor(window)[1]
          local diagnostics = vim.diagnostic.get(buffer, { lnum = line - 1 })
          local key = table.concat({ window, buffer, line, api.nvim_buf_get_changedtick(buffer), #diagnostics }, ':')
          if key == asked then return end
          asked = key
          local text = api.nvim_buf_get_lines(buffer, line - 1, line, false)[1] or ''
          local ok, lsp_diagnostics = pcall(vim.lsp.diagnostic.from, diagnostics)
          vim.lsp.buf_request_all(buffer, 'textDocument/codeAction', function(client)
            local character = vim.str_utfindex(text, client.offset_encoding or 'utf-16')
            return {
              textDocument = { uri = vim.uri_from_bufnr(buffer) },
              range = { start = { line = line - 1, character = 0 }, ['end'] = { line = line - 1, character = character } },
              context = { diagnostics = ok and lsp_diagnostics or {}, triggerKind = 2 },
            }
          end, function(results)
            if id ~= probe then return end
            local count = 0
            for _, reply in pairs(results or {}) do
              if type(reply) == 'table' and type(reply.result) == 'table' then count = count + #reply.result end
            end
            if count == 0 or not api.nvim_win_is_valid(window) or api.nvim_get_current_win() ~= window
              or api.nvim_win_get_cursor(window)[1] ~= line then
              return clear()
            end
            shown = { window = window, line = line, count = count }
            place()
          end)
        end
        api.nvim_create_autocmd('CursorHold', { group = group, callback = check })
        api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI' }, { group = group, callback = function()
          local window = api.nvim_get_current_win()
          if shown and (shown.window ~= window or api.nvim_win_get_cursor(window)[1] ~= shown.line) then
            clear()
            asked = nil
          end
        end })
        api.nvim_create_autocmd({ 'InsertEnter', 'WinLeave', 'BufLeave', 'LspDetach' }, { group = group, callback = function()
          clear()
          asked = nil
        end })
        api.nvim_create_autocmd({ 'WinScrolled', 'WinResized', 'VimResized' }, { group = group, callback = function()
          if shown then place() end
        end })
        """#
}
