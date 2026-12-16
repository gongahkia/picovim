/// One window's scrollbar: where it sits in the grid, what it shows of its
/// buffer, and its markers. Markers come binned: each lane is one digit per
/// bin, top to bottom, so a long file costs no more to send than a short one.
package struct ScrollWindow: Equatable, Sendable {
    package let window: Int
    /// The window's text area in grid cells, 0-based.
    package let row: Int
    package let column: Int
    package let width: Int
    package let height: Int
    /// First and last buffer lines shown, the cursor line and the total, 1-based.
    package let top: Int
    package let bottom: Int
    package let cursor: Int
    package let lines: Int
    /// Highest diagnostic severity per bin: 0 none, 1 error … 4 hint.
    package let diagnostics: [UInt8]
    /// 1 where a search match falls.
    package let search: [UInt8]
    /// Gitsigns hunks: 0 none, 1 added, 2 changed, 3 deleted.
    package let git: [UInt8]

    package init(
        window: Int, row: Int, column: Int, width: Int, height: Int, top: Int, bottom: Int, cursor: Int, lines: Int,
        diagnostics: [UInt8] = [], search: [UInt8] = [], git: [UInt8] = []
    ) {
        self.window = window
        self.row = row
        self.column = column
        self.width = width
        self.height = height
        self.top = top
        self.bottom = bottom
        self.cursor = cursor
        self.lines = max(1, lines)
        self.diagnostics = diagnostics
        self.search = search
        self.git = git
    }

    init?(_ value: Value) {
        guard case .map(let fields) = value else { return nil }
        func number(_ key: String) -> Int? {
            if case .int(let value)? = fields[key] { return Int(clamping: value) }
            return nil
        }
        func lane(_ key: String) -> [UInt8] {
            guard case .string(let text)? = fields[key] else { return [] }
            return text.utf8.map { $0 >= 48 && $0 <= 57 ? $0 - 48 : 0 }
        }
        guard let window = number("window"), let row = number("row"), let column = number("column"),
            let width = number("width"), let height = number("height"), let top = number("top"),
            let bottom = number("bottom"), let lines = number("lines")
        else { return nil }
        self.init(
            window: window, row: row, column: column, width: width, height: height, top: top, bottom: bottom,
            cursor: number("cursor") ?? top, lines: lines, diagnostics: lane("diagnostics"), search: lane("search"),
            git: lane("git"))
    }

    /// The shown part of the buffer as fractions of its length, for the thumb.
    package var visible: ClosedRange<Double> {
        let total = Double(lines)
        let start = Double(max(1, top) - 1) / total
        let end = Double(min(lines, max(bottom, top))) / total
        return start...max(start, end)
    }

    /// The top line that centres the thumb on `fraction` of the buffer,
    /// clamped so the window stays full where it can.
    package func topLine(at fraction: Double) -> Int {
        let shown = max(1, bottom - top + 1)
        let middle = Int((max(0, min(1, fraction)) * Double(lines)).rounded())
        return max(1, min(middle - shown / 2, lines - shown + 1))
    }
}

/// Every scrollbar in the current tab page; `asideFor` names the plugin that
/// draws its own (satellite.nvim, nvim-scrollbar, nvim-scrollview), and then
/// the list is empty.
package struct ScrollSnapshot: Equatable, Sendable {
    package let windows: [ScrollWindow]
    package let asideFor: String

    package init(windows: [ScrollWindow], asideFor: String = "") {
        self.windows = windows
        self.asideFor = asideFor
    }

    init(_ info: [String: Value]) {
        var windows: [ScrollWindow] = []
        if case .array(let values)? = info["windows"] { windows = values.compactMap(ScrollWindow.init) }
        var aside = ""
        if case .string(let name)? = info["aside"] { aside = name }
        self.init(windows: windows, asideFor: aside)
    }
}

extension NeovimSession {
    /// Sends `picovim_scroll` while `enabled`: soon after any window scrolls,
    /// moves its cursor or changes size, and after diagnostics, the text, the
    /// search or gitsigns hunks change. Call with false to stop (an empty
    /// snapshot follows, so overlays clear).
    package func watchScrollbars(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.scrollScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    /// Scrolls `window` so `top` is its first line, as dragging the thumb asks.
    package func scroll(window: Int, toTop top: Int) async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local window, top = ...
                    if not vim.api.nvim_win_is_valid(window) then return end
                    vim.api.nvim_win_call(window, function()
                      -- Like the mouse wheel, bring the cursor into the new view
                      -- (inside 'scrolloff'), or Neovim scrolls back to it.
                      local height, total = vim.api.nvim_win_get_height(0), vim.fn.line('$')
                      top = math.max(1, math.min(top, total))
                      local margin = math.min(vim.wo.scrolloff, math.floor((height - 1) / 2))
                      local first = top == 1 and 1 or top + margin
                      local last = top + height - 1 >= total and total or top + height - 1 - margin
                      local line = math.max(first, math.min(vim.fn.line('.'), last))
                      vim.fn.winrestview({ topline = top, lnum = line })
                    end)
                    """), .array([.int(window), .int(top)]),
            ])
    }

    private static let scrollScript = #"""
        local channel, enabled = ...
        local api = vim.api
        local group = api.nvim_create_augroup('PicoVimScroll' .. channel, { clear = true })
        -- A send already scheduled by an earlier call stays silent.
        local key = '__picovim_scroll_' .. channel
        _G[key] = (_G[key] or 0) + 1
        local generation = _G[key]
        local function notify(payload) pcall(vim.rpcnotify, channel, 'picovim_scroll', payload) end
        if not enabled then return notify({ windows = {} }) end

        -- Markers per buffer, read again only when something they show changed.
        local marks, dirty = {}, {}
        local last_search, last_hl = nil, nil
        local search_cap = 2000

        local function aside()
          for module, name in pairs({ satellite = 'satellite.nvim', scrollbar = 'nvim-scrollbar',
            scrollview = 'nvim-scrollview' }) do
            if package.loaded[module] then return name end
          end
        end

        local function collect(buffer)
          local diagnostics, search, git = {}, {}, {}
          for _, item in ipairs(vim.diagnostic.get(buffer)) do
            local line = item.lnum + 1
            if not diagnostics[line] or item.severity < diagnostics[line] then diagnostics[line] = item.severity end
          end
          local pattern = vim.fn.getreg('/')
          if vim.v.hlsearch == 1 and pattern ~= '' and vim.fn.exists('*matchbufline') == 1 then
            local ok, found = pcall(vim.fn.matchbufline, buffer, pattern, 1, '$')
            if ok then
              for index, match in ipairs(found) do
                if index > search_cap then break end
                search[#search + 1] = match.lnum
              end
            end
          end
          local gitsigns = package.loaded.gitsigns
          if gitsigns and gitsigns.get_hunks then
            local ok, hunks = pcall(gitsigns.get_hunks, buffer)
            for _, hunk in ipairs(ok and hunks or {}) do
              local kind = hunk.type == 'add' and 1 or hunk.type == 'delete' and 3 or 2
              local start = math.max(1, hunk.added and hunk.added.start or 1)
              local count = math.max(1, hunk.added and hunk.added.count or 1)
              for line = start, math.min(start + count - 1, start + 5000) do git[line] = kind end
            end
          end
          marks[buffer] = { diagnostics = diagnostics, search = search, git = git }
          dirty[buffer] = nil
        end

        local function lanes(entry, lines, bins)
          local diagnostics, search, git = {}, {}, {}
          for index = 1, bins do diagnostics[index], search[index], git[index] = 0, 0, 0 end
          local function bin(line) return math.max(1, math.min(bins, math.floor((line - 1) * bins / lines) + 1)) end
          for line, severity in pairs(entry.diagnostics) do
            local index = bin(line)
            if diagnostics[index] == 0 or severity < diagnostics[index] then diagnostics[index] = severity end
          end
          for _, line in ipairs(entry.search) do search[bin(line)] = 1 end
          for line, kind in pairs(entry.git) do
            local index = bin(line)
            if git[index] == 0 or kind > git[index] then git[index] = kind end
          end
          return table.concat(diagnostics), table.concat(search), table.concat(git)
        end

        local function send()
          if _G[key] ~= generation then return end
          local plugin = aside()
          if plugin then return notify({ windows = {}, aside = plugin }) end
          -- A new search or :nohlsearch changes every buffer's matches.
          local pattern, hl = vim.fn.getreg('/'), vim.v.hlsearch
          if pattern ~= last_search or hl ~= last_hl then
            last_search, last_hl = pattern, hl
            marks = {}
          end
          local windows = {}
          for _, window in ipairs(api.nvim_tabpage_list_wins(0)) do
            if api.nvim_win_get_config(window).relative == '' then
              local buffer = api.nvim_win_get_buf(window)
              if not marks[buffer] or dirty[buffer] then collect(buffer) end
              local position = api.nvim_win_get_position(window)
              local height = api.nvim_win_get_height(window)
              local lines = api.nvim_buf_line_count(buffer)
              local bins = math.max(1, math.min(400, height * 2))
              local diagnostics, search, git = lanes(marks[buffer], lines, bins)
              windows[#windows + 1] = {
                window = window, row = position[1], column = position[2],
                width = api.nvim_win_get_width(window), height = height,
                top = vim.fn.line('w0', window), bottom = vim.fn.line('w$', window),
                cursor = api.nvim_win_get_cursor(window)[1], lines = lines,
                diagnostics = diagnostics, search = search, git = git,
              }
            end
          end
          notify({ windows = windows })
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
        local function changed(buffer)
          dirty[buffer] = true
          soon(150)
        end

        api.nvim_create_autocmd({ 'WinScrolled', 'WinResized', 'WinEnter', 'BufWinEnter', 'VimResized',
          'CursorMoved', 'CursorMovedI', 'TabEnter', 'CmdlineLeave', 'OptionSet' }, {
          group = group, callback = function() soon(30) end,
        })
        api.nvim_create_autocmd({ 'TextChanged', 'InsertLeave', 'BufWritePost' }, {
          group = group, callback = function(event) changed(event.buf) end,
        })
        api.nvim_create_autocmd('DiagnosticChanged', {
          group = group, callback = function(event) changed(event.buf) end,
        })
        api.nvim_create_autocmd('User', {
          group = group, pattern = 'GitSignsUpdate',
          callback = function(event)
            local buffer = event.data and event.data.buffer
            if buffer then changed(buffer) else marks = {} soon(150) end
          end,
        })
        api.nvim_create_autocmd('BufWipeout', {
          group = group, callback = function(event) marks[event.buf], dirty[event.buf] = nil, nil end,
        })
        send()
        """#
}
