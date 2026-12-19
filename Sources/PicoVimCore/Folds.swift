/// One window's fold gutter: the column Neovim reserved ('foldcolumn' 1,
/// set by PicoVim) and the folds starting on the rows it shows.
package struct FoldWindow: Equatable, Sendable {
    package struct Fold: Equatable, Sendable {
        /// The grid row, 0-based, of the line's first text row.
        package let row: Int
        /// The buffer line, 1-based.
        package let line: Int
        package let closed: Bool
        /// 'foldlevel' of the line: 1 for an outermost fold.
        package let level: Int

        package init(row: Int, line: Int, closed: Bool, level: Int) {
            self.row = row
            self.line = line
            self.closed = closed
            self.level = level
        }
    }

    package let window: Int
    /// The text area's first row and the fold column, in grid cells, 0-based.
    package let row: Int
    package let column: Int
    package let height: Int
    package let folds: [Fold]

    package init(window: Int, row: Int, column: Int, height: Int, folds: [Fold]) {
        self.window = window
        self.row = row
        self.column = column
        self.height = height
        self.folds = folds
    }

    init?(_ value: Value) {
        guard case .map(let fields) = value else { return nil }
        func number(_ key: String) -> Int? {
            if case .int(let value)? = fields[key] { return Int(clamping: value) }
            return nil
        }
        guard let window = number("window"), let row = number("row"), let column = number("column"),
            let height = number("height")
        else { return nil }
        var folds: [Fold] = []
        // Each fold as [row, line, closed (0 or 1), level].
        if case .array(let items)? = fields["folds"] {
            folds = items.prefix(1_000).compactMap { item in
                guard case .array(let parts) = item, parts.count == 4,
                    case .int(let row) = parts[0], case .int(let line) = parts[1],
                    case .int(let closed) = parts[2], case .int(let level) = parts[3]
                else { return nil }
                return Fold(
                    row: Int(clamping: row), line: Int(clamping: line), closed: closed == 1,
                    level: Int(clamping: level))
            }
        }
        self.init(window: window, row: row, column: column, height: height, folds: folds)
    }
}

package struct FoldSnapshot: Equatable, Sendable {
    package let windows: [FoldWindow]

    package init(windows: [FoldWindow]) { self.windows = windows }

    init(_ info: [String: Value]) {
        var windows: [FoldWindow] = []
        if case .array(let values)? = info["windows"] { windows = values.compactMap(FoldWindow.init) }
        self.init(windows: windows)
    }
}

extension NeovimSession {
    /// Sends `picovim_folds` while `enabled`: the folds starting in every
    /// ordinary window's visible lines, soon after a redraw, scroll or edit.
    /// Windows whose user set 'foldcolumn' or 'statuscolumn' are left alone;
    /// others get 'foldcolumn' 1 once they have a fold. PicoVim leaves that
    /// column's text undrawn and draws triangles there instead. Call with false to stop: the columns PicoVim set go back to 0
    /// and an empty snapshot follows.
    package func watchFolds(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.foldScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    /// Opens or closes the fold starting at `line` in `window`, and with
    /// `recursive` the folds inside it too, as `zO` and `zC` do.
    package func toggleFold(window: Int, line: Int, recursive: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local window, line, recursive = ...
                    if not vim.api.nvim_win_is_valid(window) then return end
                    vim.api.nvim_win_call(window, function()
                      if line < 1 or line > vim.fn.line('$') then return end
                      -- Recursive acts on every fold in the clicked fold's lines,
                      -- not only those containing the line as zC and zO do.
                      if vim.fn.foldclosed(line) ~= -1 then
                        if recursive then
                          vim.cmd(line .. ',' .. vim.fn.foldclosedend(line) .. 'foldopen!')
                        else
                          vim.cmd(line .. 'foldopen')
                        end
                      elseif pcall(vim.cmd, line .. 'foldclose') and recursive then
                        local last = vim.fn.foldclosedend(line)
                        vim.cmd(line .. 'foldopen')
                        vim.cmd(line .. ',' .. last .. 'foldclose!')
                      end
                    end)
                    """), .array([.int(window), .int(line), .bool(recursive)]),
            ])
    }

    private static let foldScript = #"""
        local channel, enabled = ...
        local api = vim.api
        local group = api.nvim_create_augroup('PicoVimFolds' .. channel, { clear = true })
        local key = '__picovim_folds_' .. channel
        _G[key] = (_G[key] or 0) + 1
        local generation = _G[key]
        local namespace = api.nvim_create_namespace('picovim_folds')
        local function notify(payload) pcall(vim.rpcnotify, channel, 'picovim_folds', payload) end

        -- Windows whose 'foldcolumn' PicoVim set, so switching off restores only those.
        local function release()
          for _, window in ipairs(api.nvim_list_wins()) do
            if vim.w[window].picovim_foldcolumn then
              vim.w[window].picovim_foldcolumn = nil
              if vim.wo[window].foldcolumn == '1' then vim.wo[window].foldcolumn = '0' end
            end
          end
        end
        if not enabled then
          pcall(api.nvim_set_decoration_provider, namespace, {})
          release()
          return notify({ windows = {} })
        end

        -- Where folds start. Expression folds say so ('>N'), which also
        -- separates two folds that touch; markers mark them; for indent,
        -- syntax, manual and diff folding a rising level is the start.
        local function starts(window, line, level, previous)
          if level > previous then return true end
          if level == 0 then return false end
          local method = vim.wo[window].foldmethod
          if method == 'expr' then
            local saved = vim.v.lnum
            vim.v.lnum = line
            local ok, value = pcall(api.nvim_eval, vim.wo[window].foldexpr)
            vim.v.lnum = saved
            return ok and type(value) == 'string' and value:sub(1, 1) == '>'
          elseif method == 'marker' then
            local open = vim.split(vim.wo[window].foldmarker, ',', { plain = true })[1] or '{{{'
            local text = api.nvim_buf_get_lines(api.nvim_win_get_buf(window), line - 1, line, false)[1] or ''
            return text:find(open, 1, true) ~= nil
          end
          return false
        end

        local function read(window)
          local wo = vim.wo[window]
          if not wo.foldenable or wo.statuscolumn ~= '' then return nil end
          if wo.foldcolumn ~= '0' and not vim.w[window].picovim_foldcolumn then return nil end
          local buffer = api.nvim_win_get_buf(window)
          if vim.bo[buffer].buftype ~= '' then return nil end
          return api.nvim_win_call(window, function()
            local top, bottom = vim.fn.line('w0'), vim.fn.line('w$')
            local height = api.nvim_win_get_height(window)
            local view = vim.fn.winsaveview()
            local folds, row = {}, 0
            local line = top
            -- Filler above the top line that is scrolled out of view.
            local first = api.nvim_win_text_height(window, { start_row = top - 1, end_row = top - 1 })
            row = (view.topfill or 0) - (first.fill or 0)
            local previous = top > 1 and vim.fn.foldlevel(top - 1) or 0
            while line <= bottom and row < height do
              local level = vim.fn.foldlevel(line)
              local closed = vim.fn.foldclosed(line)
              local size = api.nvim_win_text_height(window, { start_row = line - 1, end_row = line - 1 })
              local shown = row + (size.fill or 0)
              if closed ~= -1 then
                -- A closed fold is one row; its first line is where it starts.
                if shown >= 0 then folds[#folds + 1] = { shown, closed, 1, vim.fn.foldlevel(closed) } end
                local last = vim.fn.foldclosedend(line)
                row = shown + 1
                previous = vim.fn.foldlevel(last)
                line = last + 1
              else
                if shown >= 0 and starts(window, line, level, previous) then
                  folds[#folds + 1] = { shown, line, 0, level }
                end
                row = row + size.all
                previous = level
                line = line + 1
              end
            end
            return folds
          end)
        end

        local last = nil
        local function send()
          if _G[key] ~= generation then return end
          local windows = {}
          for _, window in ipairs(api.nvim_tabpage_list_wins(0)) do
            if api.nvim_win_get_config(window).relative == '' then
              local ok, folds = pcall(read, window)
              if ok and folds then
                -- Reserve the column once the window has a fold, and keep it.
                if #folds > 0 and not vim.w[window].picovim_foldcolumn then
                  vim.w[window].picovim_foldcolumn = true
                  vim.wo[window].foldcolumn = '1'
                  -- The column narrows the text, so long lines may wrap more.
                  ok, folds = pcall(read, window)
                  folds = ok and folds or {}
                end
                if vim.w[window].picovim_foldcolumn then
                  local position = api.nvim_win_get_position(window)
                  local bar = vim.wo[window].winbar ~= '' and 1 or 0
                  local rows = {}
                  for index, fold in ipairs(folds) do
                    fold[1] = fold[1] + position[1] + bar
                    rows[index] = fold
                  end
                  windows[#windows + 1] = {
                    window = window, row = position[1] + bar, column = position[2],
                    height = api.nvim_win_get_height(window), folds = rows,
                  }
                end
              end
            end
          end
          local payload = { windows = windows }
          if last and vim.deep_equal(last, payload) then return end
          last = payload
          notify(payload)
        end

        local pending = false
        local function soon(delay)
          if pending then return end
          pending = true
          vim.defer_fn(function()
            pending = false
            send()
          end, delay)
        end

        -- zo, zc and za fire no event, but every change to the folds redraws
        -- the window, which the decoration provider sees.
        api.nvim_set_decoration_provider(namespace, {
          on_win = function()
            if _G[key] == generation then soon(30) end
            return false
          end,
        })
        api.nvim_create_autocmd({ 'WinScrolled', 'WinResized', 'BufWinEnter', 'TabEnter', 'TextChanged',
          'InsertLeave', 'OptionSet', 'VimResized' }, {
          group = group, callback = function() soon(30) end,
        })
        send()
        """#
}
