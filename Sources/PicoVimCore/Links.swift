extension NeovimSession {
    /// Opens what a ⌘-click at grid `row` and `column` (0-based) landed on:
    /// a URL through `vim.ui.open`, or a file, with an optional `:line:col`,
    /// in the clicked window (or the last normal one, for a terminal or a
    /// float). A `<D-LeftMouse>` mapping of the user's wins, and a word that
    /// names no file is clicked as before.
    /// `grid` is where a replayed click goes under multigrid: the grid and
    /// grid-relative cell under the pointer. nil sends it to the whole screen.
    package func openLink(
        _ text: String, row: Int, column: Int, grid: (id: Int, row: Int, column: Int)? = nil
    ) async throws {
        let target = grid ?? (0, row, column)
        try await rpc.call(
            "nvim_exec_lua",
            [
                .string(Self.linkScript),
                .array([
                    .string(text), .int(row), .int(column), .int(target.id), .int(target.row), .int(target.column),
                ]),
            ])
    }

    private static let linkScript = #"""
        local text, row, column, grid, grid_row, grid_column = ...
        local api, fn = vim.api, vim.fn
        local function click()
          api.nvim_input_mouse('left', 'press', 'D', grid, grid_row, grid_column)
          api.nvim_input_mouse('left', 'release', 'D', grid, grid_row, grid_column)
        end
        local mode = api.nvim_get_mode().mode:sub(1, 1)
        if fn.maparg('<D-LeftMouse>', mode == 'V' and 'x' or mode) ~= '' then return click() end
        if text:match('^%a[%w+.-]*://') or text:match('^mailto:') then
          vim.ui.open(text)
          return
        end
        local name, line, col = text:match('^(.-):(%d+):(%d+)$')
        if not name then name, line = text:match('^(.-):(%d+)$') end
        name = name or text
        -- The window drawn at the click, topmost float first.
        local target
        local best = -1
        for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
          local top, left = unpack(fn.win_screenpos(win))
          local config = api.nvim_win_get_config(win)
          local z = config.relative ~= '' and (config.zindex or 50) or 0
          if top > 0 and row + 1 >= top and row + 1 < top + api.nvim_win_get_height(win)
              and column + 1 >= left and column + 1 < left + api.nvim_win_get_width(win) and z > best then
            target, best = win, z
          end
        end
        local base = target and fn.fnamemodify(api.nvim_buf_get_name(api.nvim_win_get_buf(target)), ':p:h') or ''
        local found
        for _, candidate in ipairs({ name, fn.getcwd() .. '/' .. name, base .. '/' .. name }) do
          local path = fn.fnamemodify(fn.expand(candidate), ':p')
          if candidate ~= '' and (fn.filereadable(path) == 1 or fn.isdirectory(path) == 1) then
            found = path
            break
          end
        end
        if not found then return click() end
        -- A terminal or a float keeps its buffer; the file opens where you last edited.
        local function plain(win)
          return win and api.nvim_win_is_valid(win) and api.nvim_win_get_config(win).relative == ''
            and vim.bo[api.nvim_win_get_buf(win)].buftype ~= 'terminal'
        end
        if not plain(target) then
          target = fn.win_getid(fn.winnr('#'))
          if not plain(target) then
            target = nil
            for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
              if plain(win) then target = win break end
            end
          end
        end
        if target then api.nvim_set_current_win(target) else vim.cmd('split') end
        vim.cmd.edit(fn.fnameescape(found))
        if line then
          local last = api.nvim_buf_line_count(0)
          pcall(api.nvim_win_set_cursor, 0, { math.min(tonumber(line), last), math.max(0, (tonumber(col) or 1) - 1) })
        end
        """#
}
