/// The definitions a window's top line sits inside, for a sticky header.
package struct ScopeWindow: Equatable, Sendable {
    package struct Line: Equatable, Sendable {
        /// The buffer line, 1-based, where the definition starts.
        package let line: Int
        package let text: String

        package init(line: Int, text: String) {
            self.line = line
            self.text = text
        }
    }

    package let window: Int
    /// The text area's first row and column on screen, 0-based, and width.
    package let row: Int
    package let column: Int
    package let width: Int
    /// Outermost first.
    package let lines: [Line]

    package init(window: Int, row: Int, column: Int, width: Int, lines: [Line]) {
        self.window = window
        self.row = row
        self.column = column
        self.width = width
        self.lines = lines
    }

    init?(_ value: Value) {
        guard case .map(let fields) = value else { return nil }
        func number(_ key: String) -> Int? {
            if case .int(let value)? = fields[key] { return Int(clamping: value) }
            return nil
        }
        guard let window = number("window"), let row = number("row"), let column = number("column"),
            let width = number("width"), row >= 0, column >= 0, width > 0,
            case .array(let items)? = fields["lines"]
        else { return nil }
        let lines = items.prefix(3).compactMap { item -> Line? in
            guard case .array(let parts) = item, parts.count == 2, case .int(let line) = parts[0],
                case .string(let text) = parts[1]
            else { return nil }
            return Line(line: Int(clamping: line), text: String(text.prefix(500)))
        }
        guard !lines.isEmpty else { return nil }
        self.init(window: window, row: row, column: column, width: width, lines: lines)
    }
}

package struct ScopeSnapshot: Equatable, Sendable {
    package let windows: [ScopeWindow]

    package init(windows: [ScopeWindow]) { self.windows = windows }

    init(_ info: [String: Value]) {
        var windows: [ScopeWindow] = []
        if case .array(let values)? = info["windows"] { windows = values.prefix(64).compactMap(ScopeWindow.init) }
        self.init(windows: windows)
    }
}

extension NeovimSession {
    /// Sends `picovim_scope` while `enabled`: for each ordinary window whose
    /// buffer has a Tree-sitter parser, the functions, classes and other
    /// definitions that start above its top line and contain it, at most
    /// three and never reaching the cursor's row. nvim-treesitter-context,
    /// when loaded, keeps the job.
    package func watchScope(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.scopeScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    /// Moves `window`'s cursor to `line`, as clicking a sticky header line does.
    package func jumpToScope(window: Int, line: Int) async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local window, line = ...
                    if not vim.api.nvim_win_is_valid(window) then return end
                    vim.api.nvim_set_current_win(window)
                    vim.cmd("normal! m'")
                    vim.api.nvim_win_set_cursor(window, { line, 0 })
                    vim.cmd('normal! ^')
                    """), .array([.int(window), .int(line)]),
            ])
    }

    private static let scopeScript = #"""
        local channel, enabled = ...
        local api = vim.api
        local group = api.nvim_create_augroup('PicoVimScope' .. channel, { clear = true })
        local function notify(payload) pcall(vim.rpcnotify, channel, 'picovim_scope', payload) end
        if not enabled then return notify({ windows = {} }) end

        local kinds = { 'function', 'method', 'class', 'struct', 'impl', 'interface', 'module', 'namespace',
          'enum', 'trait', 'protocol', 'extension', 'object', 'type_spec' }
        local function scope(node)
          local kind = node:type()
          if kind:find('call') or kind:find('arguments') or kind:find('parameters') then return false end
          for _, word in ipairs(kinds) do
            if kind:find(word, 1, true) then return true end
          end
          return false
        end
        local function header(window, buffer, top, limit)
          if limit <= 0 then return {} end
          local ok, parser = pcall(vim.treesitter.get_parser, buffer)
          if not ok or not parser then return {} end
          pcall(function() parser:parse({ top - 1, top }) end)
          local text = api.nvim_buf_get_lines(buffer, top - 1, top, false)[1] or ''
          local column = #(text:match('^%s*') or '')
          local found, node = pcall(vim.treesitter.get_node, { bufnr = buffer, pos = { top - 1, column }, ignore_injections = true })
          if not found then return {} end
          local lines, seen = {}, {}
          while node do
            local start = node:start()
            if start < top - 1 and scope(node) and not seen[start] then
              seen[start] = true
              local first = api.nvim_buf_get_lines(buffer, start, start + 1, false)[1] or ''
              table.insert(lines, 1, { start + 1, first })
            end
            node = node:parent()
          end
          while #lines > limit do table.remove(lines, 1) end
          return lines
        end

        local function send()
          if package.loaded['treesitter-context'] then return notify({ windows = {} }) end
          local windows = {}
          for _, window in ipairs(api.nvim_tabpage_list_wins(0)) do
            local buffer = api.nvim_win_get_buf(window)
            if api.nvim_win_get_config(window).relative == '' and vim.bo[buffer].buftype == '' then
              local info = vim.fn.getwininfo(window)[1]
              local cursor = api.nvim_win_get_cursor(window)[1]
              -- Never cover the cursor's row.
              local rows = vim.fn.screenpos(window, cursor, 1).row - (info.winrow + (info.winbar or 0))
              local lines = header(window, buffer, info.topline, math.min(3, rows))
              if #lines > 0 then
                table.insert(windows, {
                  window = window, row = info.winrow - 1 + (info.winbar or 0), column = info.wincol - 1 + info.textoff,
                  width = info.width - info.textoff, lines = lines,
                })
              end
            end
          end
          notify({ windows = windows })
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
        api.nvim_create_autocmd({ 'WinScrolled', 'WinResized', 'BufWinEnter', 'WinEnter', 'TabEnter', 'CursorMoved',
          'TextChanged', 'InsertLeave', 'VimResized', 'FileType' }, { group = group, callback = soon })
        send()
        """#
}
