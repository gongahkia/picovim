/// A window's status line as lualine, airline, lightline or mini.statusline
/// drew it, for a native bar over it.
package struct StatusBar: Equatable, Sendable {
    /// One highlighted piece of the line, in order.
    package struct Run: Equatable, Sendable {
        package let text: String
        /// Its cell column within the bar, and its width in cells.
        package let column: Int
        package let width: Int
        package let foreground: Int?
        package let background: Int?
        package let bold: Bool

        package init(text: String, column: Int, width: Int, foreground: Int?, background: Int?, bold: Bool = false) {
            self.text = text
            self.column = column
            self.width = width
            self.foreground = foreground
            self.background = background
            self.bold = bold
        }

        /// The text without lualine's separator glyphs (Powerline arrows,
        /// rounded and slanted ends) and surrounding blanks.
        package var label: String {
            let kept = text.unicodeScalars.filter { !(0xE0B0...0xE0D7).contains($0.value) }
            return String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces)
        }
    }

    package let window: Int
    /// The status line's screen row and first column, 0-based, and its width in cells.
    package let row: Int
    package let column: Int
    package let width: Int
    /// Whether it belongs to the current window.
    package let current: Bool
    package let runs: [Run]

    package init(window: Int, row: Int, column: Int, width: Int, current: Bool, runs: [Run]) {
        self.window = window
        self.row = row
        self.column = column
        self.width = width
        self.current = current
        self.runs = runs
    }

    /// The colour most of the line is painted in: the bar's own background.
    package var background: Int? {
        var cells: [Int: Int] = [:]
        for run in runs { if let background = run.background { cells[background, default: 0] += run.width } }
        return cells.max { $0.value < $1.value || ($0.value == $1.value && $0.key < $1.key) }?.key
    }

    /// The pieces worth drawing, split into the left and right ends of the
    /// line by where lualine placed them.
    package var sides: (left: [Run], right: [Run]) {
        let shown = runs.filter { !$0.label.isEmpty }
        let middle = Double(width) / 2
        return (
            shown.filter { Double($0.column) + Double($0.width) / 2 < middle },
            shown.filter { Double($0.column) + Double($0.width) / 2 >= middle }
        )
    }
}

extension StatusBar {
    init?(_ value: Value) {
        guard case .map(let fields) = value, case .int(let window)? = fields["window"],
            case .int(let row)? = fields["row"], case .int(let column)? = fields["column"],
            case .int(let width)? = fields["width"], row >= 0, column >= 0, width > 0,
            case .array(let items)? = fields["runs"]
        else { return nil }
        var runs: [Run] = []
        for item in items.prefix(200) {
            guard case .map(let run) = item, case .string(let text)? = run["text"],
                case .int(let start)? = run["column"],
                case .int(let cells)? = run["width"], start >= 0, cells >= 0
            else { continue }
            func color(_ key: String) -> Int? {
                if case .int(let rgb)? = run[key] { return rgb & 0xFF_FFFF }
                return nil
            }
            runs.append(
                Run(
                    text: String(text.prefix(400)), column: start, width: cells, foreground: color("fg"),
                    background: color("bg"), bold: run["bold"] == .bool(true)))
        }
        self.init(
            window: window, row: row, column: column, width: width, current: fields["current"] == .bool(true),
            runs: runs)
    }
}

extension NeovimSession {
    /// Sends `picovim_statusbars` while `enabled` and a known plugin draws the
    /// status line: each visible one as that plugin drew it (read back from
    /// the window's 'statusline', which lualine fills in and the others
    /// compute as Neovim does), split into highlighted runs with their colours and cell
    /// places. One bar for a global status line ('laststatus' 3). Sent soon
    /// after a redraw, and only when it differs. Without such
    /// a plugin an empty list is sent and Neovim's own status line shows.
    package func watchStatusBars(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.statusScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    private static let statusScript = #"""
        local channel, enabled = ...
        local api, fn = vim.api, vim.fn
        local group = api.nvim_create_augroup('PicoVimStatusBars' .. channel, { clear = true })
        local namespace = api.nvim_create_namespace('picovim_statusbars')
        local function notify(payload) pcall(vim.rpcnotify, channel, 'picovim_statusbars', payload) end
        if not enabled then
          pcall(api.nvim_set_decoration_provider, namespace, {})
          return notify({ bars = {} })
        end

        local colors = {}
        local function color(name)
          if colors[name] == nil then
            local ok, hl = pcall(api.nvim_get_hl, 0, { name = name, link = false })
            colors[name] = ok and hl or {}
          end
          return colors[name]
        end

        local function known(line)
          return package.loaded['lualine'] or line:find('airline#', 1, true) or line:find('lightline', 1, true)
            or line:find('MiniStatusline', 1, true)
        end

        local function bar(window, row, column, width, current)
          local line = vim.wo[window].statusline
          if line == '' then line = vim.o.statusline end
          if line == '' or not known(line) then return nil end
          local ok, result = pcall(api.nvim_eval_statusline, line,
            { winid = window, highlights = true, maxwidth = width, fillchar = ' ' })
          if not ok then return nil end
          local base = current and 'StatusLine' or 'StatusLineNC'
          local runs, text, marks = {}, result.str, result.highlights
          if #marks == 0 then marks = { { start = 0, group = base } } end
          for index, mark in ipairs(marks) do
            local finish = marks[index + 1] and marks[index + 1].start or #text
            local piece = text:sub(mark.start + 1, finish)
            if piece ~= '' and not mark.group:match('^lualine_transitional')
              and not mark.group:match('^airline_.*_to_') then
              local hl, fallback = color(mark.group), color(base)
              runs[#runs + 1] = {
                text = piece,
                column = fn.strdisplaywidth(text:sub(1, mark.start)),
                width = fn.strdisplaywidth(piece),
                fg = hl.fg or fallback.fg, bg = hl.bg or fallback.bg,
                bold = hl.bold or false,
              }
            end
          end
          return { window = window, row = row, column = column, width = width, current = current, runs = runs }
        end

        local last
        local function send()
          colors = {}
          local bars = {}
          if vim.o.laststatus ~= 0 then
            local current = api.nvim_get_current_win()
            if vim.o.laststatus == 3 then
              bars[1] = bar(current, vim.o.lines - vim.o.cmdheight - 1, 0, vim.o.columns, true)
            else
              local windows = vim.tbl_filter(function(window)
                return api.nvim_win_get_config(window).relative == ''
              end, api.nvim_tabpage_list_wins(0))
              if vim.o.laststatus == 2 or #windows > 1 then
                for _, window in ipairs(windows) do
                  local info = fn.getwininfo(window)[1]
                  bars[#bars + 1] = bar(window, info.winrow - 1 + (info.winbar or 0) + info.height,
                    info.wincol - 1, info.width, window == current)
                end
              end
            end
          end
          local payload = { bars = bars }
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
        -- lualine redraws its line on a timer and on many events; every
        -- redraw is a chance to read it back.
        api.nvim_set_decoration_provider(namespace, { on_start = function() soon() return false end })
        api.nvim_create_autocmd({ 'ColorScheme', 'VimResized', 'WinResized', 'ModeChanged' },
          { group = group, callback = soon })
        send()
        """#
}
