/// Where indent guides go on screen: for each row, the screen columns of
/// its indent levels; and the rectangles floats cover, where none go.
package struct IndentGuides: Equatable, Sendable {
    package struct Cover: Equatable, Sendable {
        package let row: Int
        package let column: Int
        package let width: Int
        package let height: Int

        package init(row: Int, column: Int, width: Int, height: Int) {
            self.row = row
            self.column = column
            self.width = width
            self.height = height
        }

        package func contains(row: Int, column: Int) -> Bool {
            (self.row..<(self.row + height)).contains(row) && (self.column..<(self.column + width)).contains(column)
        }
    }

    /// Screen columns by screen row, 0-based.
    package let rows: [Int: [Int]]
    package let covers: [Cover]

    package init(rows: [Int: [Int]] = [:], covers: [Cover] = []) {
        self.rows = rows
        self.covers = covers
    }

    init(_ info: [String: Value]) {
        var rows: [Int: [Int]] = [:]
        // Each row as [row, column, column, ...].
        if case .array(let items)? = info["rows"] {
            for item in items.prefix(1_000) {
                guard case .array(let parts) = item, case .int(let row)? = parts.first, row >= 0 else { continue }
                let columns = parts.dropFirst().prefix(64).compactMap { part -> Int? in
                    if case .int(let column) = part, column >= 0 { return Int(clamping: column) }
                    return nil
                }
                if !columns.isEmpty { rows[Int(clamping: row), default: []] += columns }
            }
        }
        var covers: [Cover] = []
        if case .array(let items)? = info["covers"] {
            covers = items.prefix(64).compactMap { item in
                guard case .array(let parts) = item, parts.count == 4, case .int(let row) = parts[0],
                    case .int(let column) = parts[1], case .int(let width) = parts[2],
                    case .int(let height) = parts[3]
                else { return nil }
                return Cover(
                    row: Int(clamping: row), column: Int(clamping: column), width: Int(clamping: width),
                    height: Int(clamping: height))
            }
        }
        self.init(rows: rows, covers: covers)
    }
}

extension NeovimSession {
    /// Sends `picovim_indent` while `enabled`: for every ordinary window, the
    /// screen columns of each visible line's indent levels, one per
    /// 'shiftwidth' before its indent, with blank lines taking the smaller
    /// indent of the lines around them as indent-blankline does; and the
    /// rectangles floats and the completion menu cover. Lines in closed folds
    /// get none, and columns scrolled off to the left are left out. Sent soon
    /// after a scroll, edit, resize or float change. indent-blankline, when
    /// loaded, keeps the job.
    package func watchIndentGuides(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.indentScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    private static let indentScript = #"""
        local channel, enabled = ...
        local api, fn = vim.api, vim.fn
        local group = api.nvim_create_augroup('PicoVimIndent' .. channel, { clear = true })
        local function notify(payload) pcall(vim.rpcnotify, channel, 'picovim_indent', payload) end
        if not enabled then
          pcall(api.nvim_set_decoration_provider, api.nvim_create_namespace('picovim_indent'), {})
          return notify({})
        end

        local function window_rows(window, rows)
          local buffer = api.nvim_win_get_buf(window)
          if vim.bo[buffer].buftype ~= '' then return end
          local info = fn.getwininfo(window)[1]
          local view = api.nvim_win_call(window, fn.winsaveview)
          local width = api.nvim_win_call(window, fn.shiftwidth)
          if width <= 0 then return end
          local left = info.wincol - 1 + info.textoff - view.leftcol
          local first, last = info.topline, math.min(info.botline, api.nvim_buf_line_count(buffer))
          -- Look a little beyond the view so blank lines at its edges know their neighbours.
          local from, to = math.max(1, first - 50), math.min(api.nvim_buf_line_count(buffer), last + 50)
          local lines = api.nvim_buf_get_lines(buffer, from - 1, to, false)
          local indents = {}
          api.nvim_win_call(window, function()
            for index, text in ipairs(lines) do
              indents[from + index - 1] = text:match('^%s*$') and -1 or fn.indent(from + index - 1)
            end
          end)
          local function blank_indent(line)
            local above, below = nil, nil
            for l = line - 1, from, -1 do if indents[l] >= 0 then above = indents[l] break end end
            for l = line + 1, to do if indents[l] >= 0 then below = indents[l] break end end
            if not above or not below then return 0 end
            return math.min(above, below)
          end
          -- Scrolled sideways (no wrap), a line's first column may be off screen and
          -- have no screen position, so rows are counted down from the top line.
          local counted = info.winrow - 1 + (info.winbar or 0)
          local line = first
          while line <= last do
            local closed_end = api.nvim_win_call(window, function() return fn.foldclosedend(line) end)
            local row_here = counted
            counted = counted + 1
            if closed_end ~= -1 then
              line = closed_end + 1
            else
              local indent = indents[line]
              if indent and indent < 0 then indent = blank_indent(line) end
              if indent and indent > 0 then
                local screen_row = row_here
                if view.leftcol == 0 then
                  local position = fn.screenpos(window, line, 1)
                  screen_row = position.row > 0 and position.row - 1 or -1
                end
                if screen_row >= 0 then
                  local row = { screen_row }
                  for column = 0, indent - 1, width do
                    local screen = left + column
                    if column >= view.leftcol and screen < info.wincol - 1 + info.width then
                      row[#row + 1] = screen
                    end
                  end
                  if #row > 1 then rows[#rows + 1] = row end
                end
              end
              line = line + 1
            end
          end
        end

        local last
        local function send()
          if package.loaded['ibl'] or package.loaded['indent_blankline'] then return notify({}) end
          local rows, covers = {}, {}
          for _, window in ipairs(api.nvim_tabpage_list_wins(0)) do
            local config = api.nvim_win_get_config(window)
            if config.relative == '' then
              window_rows(window, rows)
            elseif not config.hide then
              local info = fn.getwininfo(window)[1]
              if info then
                local border = (config.border and config.border ~= 'none' and #config.border > 0) and 1 or 0
                -- A float's reported corner is its border's; its size is the text's.
                covers[#covers + 1] = { info.winrow - 1, info.wincol - 1,
                  info.width + 2 * border, info.height + 2 * border }
              end
            end
          end
          local pum = fn.pum_getpos()
          if pum and pum.row and not _G.__picovim_popup then
            covers[#covers + 1] = { pum.row, pum.col, pum.width + (pum.scrollbar and 1 or 0), pum.height }
          end
          local payload = { rows = rows, covers = covers }
          local encoded = vim.mpack.encode(payload)
          if encoded == last then return end
          last = encoded
          notify(payload)
        end

        local pending = false
        local function soon()
          if pending then return end
          pending = true
          vim.defer_fn(function()
            pending = false
            send()
          end, 30)
        end
        -- Opening or closing a fold fires no event, but changes the lines a
        -- window shows at its next redraw.
        local namespace = api.nvim_create_namespace('picovim_indent')
        local shown = {}
        api.nvim_set_decoration_provider(namespace, {
          on_win = function(_, window, buffer, top, bottom)
            -- Closing or opening a fold changes the visible lines' screen height.
            local ok, height = pcall(api.nvim_win_text_height, window, { start_row = top, end_row = bottom })
            local key = top .. ':' .. bottom .. ':' .. api.nvim_buf_get_changedtick(buffer) .. ':'
              .. (ok and height.all or '')
            if shown[window] ~= key then
              shown[window] = key
              soon()
            end
            return false
          end,
        })
        api.nvim_create_autocmd({ 'WinScrolled', 'WinResized', 'BufWinEnter', 'WinEnter', 'WinNew', 'WinClosed',
          'TabEnter', 'TextChanged', 'TextChangedI', 'InsertLeave', 'VimResized', 'OptionSet', 'CompleteChanged',
          'CompleteDone' }, { group = group, callback = soon })
        send()
        """#
}
