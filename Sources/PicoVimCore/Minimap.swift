/// A window's minimap: where it goes, and which part of its buffer is in view.
package struct MinimapWindow: Equatable, Sendable {
    package let window: Int
    package let buffer: Int
    /// The minimap's screen cells, 0-based.
    package let row: Int
    package let column: Int
    package let width: Int
    package let height: Int
    /// 1-based first and last lines in view, the cursor's line, and the
    /// buffer's length.
    package let top: Int
    package let bottom: Int
    package let cursor: Int
    package let lines: Int

    package init(
        window: Int, buffer: Int, row: Int, column: Int, width: Int, height: Int, top: Int, bottom: Int, cursor: Int,
        lines: Int
    ) {
        self.window = window
        self.buffer = buffer
        self.row = row
        self.column = column
        self.width = width
        self.height = height
        self.top = top
        self.bottom = bottom
        self.cursor = cursor
        self.lines = lines
    }
}

/// A buffer's shape for the minimap: each line's indent and length in
/// display cells, sampled evenly when the buffer is very long.
package struct MinimapShape: Equatable, Sendable {
    package let tick: Int
    /// Line `i` of the shape stands for buffer line `i * every + 1`.
    package let every: Int
    package let indents: [Int]
    package let lengths: [Int]

    package init(tick: Int, every: Int = 1, indents: [Int], lengths: [Int]) {
        self.tick = tick
        self.every = max(every, 1)
        self.indents = indents
        self.lengths = lengths
    }
}

package struct MinimapSnapshot: Equatable, Sendable {
    package let windows: [MinimapWindow]
    /// Only the shapes of buffers that changed since the last snapshot.
    package let shapes: [Int: MinimapShape]
    /// Rectangles floats and the completion menu cover.
    package let covers: [IndentGuides.Cover]

    package init(windows: [MinimapWindow] = [], shapes: [Int: MinimapShape] = [:], covers: [IndentGuides.Cover] = []) {
        self.windows = windows
        self.shapes = shapes
        self.covers = covers
    }

    init(_ info: [String: Value]) {
        func int(_ fields: [String: Value], _ key: String) -> Int? {
            if case .int(let value)? = fields[key] { return value }
            return nil
        }
        var windows: [MinimapWindow] = []
        if case .array(let items)? = info["windows"] {
            for item in items.prefix(64) {
                guard case .map(let fields) = item, let window = int(fields, "window"),
                    let buffer = int(fields, "buffer"), let row = int(fields, "row"),
                    let column = int(fields, "column"),
                    let width = int(fields, "width"), let height = int(fields, "height"),
                    let top = int(fields, "top"), let bottom = int(fields, "bottom"),
                    let cursor = int(fields, "cursor"), let lines = int(fields, "lines"),
                    row >= 0, column >= 0, width > 0, height > 0, lines > 0
                else { continue }
                windows.append(
                    MinimapWindow(
                        window: window, buffer: buffer, row: row, column: column, width: width, height: height,
                        top: top, bottom: bottom, cursor: cursor, lines: lines))
            }
        }
        var shapes: [Int: MinimapShape] = [:]
        if case .array(let items)? = info["shapes"] {
            for item in items.prefix(64) {
                guard case .map(let fields) = item, let buffer = int(fields, "buffer"), let tick = int(fields, "tick"),
                    case .array(let flat)? = fields["shape"]
                else { continue }
                var indents: [Int] = []
                var lengths: [Int] = []
                indents.reserveCapacity(flat.count / 2)
                lengths.reserveCapacity(flat.count / 2)
                var index = 0
                while index + 1 < flat.count, indents.count < 20_000 {
                    if case .int(let indent) = flat[index], case .int(let length) = flat[index + 1] {
                        indents.append(max(indent, 0))
                        lengths.append(max(length, 0))
                    }
                    index += 2
                }
                shapes[buffer] = MinimapShape(
                    tick: tick, every: int(fields, "every") ?? 1, indents: indents, lengths: lengths)
            }
        }
        self.init(
            windows: windows, shapes: shapes, covers: IndentGuides(["covers": info["covers"] ?? .null]).covers)
    }
}

extension NeovimSession {
    /// Columns the minimap takes, and the columns kept free for the
    /// scrollbar to its right.
    package static let minimapColumns = 12
    package static let minimapGap = 2

    /// Sends `picovim_minimap` while `enabled`: for every ordinary window at
    /// least 40 columns wide and 10 rows tall whose lines in view leave the
    /// minimap's columns at its right edge empty, where the minimap goes and
    /// what is in view; and each shown buffer's shape whenever it changed.
    /// Sent soon after a scroll, edit, cursor move or resize, and only when
    /// it differs. neominimap and mini.map, when loaded, keep the job.
    package func watchMinimap(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [
                .string(Self.minimapScript),
                .array([
                    .int(capabilities.channel), .bool(enabled), .int(Self.minimapColumns), .int(Self.minimapGap),
                ]),
            ])
    }

    private static let minimapScript = #"""
        local channel, enabled, columns, gap = ...
        local api, fn = vim.api, vim.fn
        local group = api.nvim_create_augroup('PicoVimMinimap' .. channel, { clear = true })
        local namespace = api.nvim_create_namespace('picovim_minimap')
        local function notify(payload) pcall(vim.rpcnotify, channel, 'picovim_minimap', payload) end
        if not enabled then
          pcall(api.nvim_set_decoration_provider, namespace, {})
          return notify({})
        end

        local sent = {}
        local function shape(buffer)
          local tick = api.nvim_buf_get_changedtick(buffer)
          if sent[buffer] == tick then return nil end
          sent[buffer] = tick
          local count = api.nvim_buf_line_count(buffer)
          local every = math.max(1, math.ceil(count / 20000))
          local flat = {}
          local tabstop = vim.bo[buffer].tabstop
          local lines = api.nvim_buf_get_lines(buffer, 0, -1, false)
          for index = 1, count, every do
            local text = lines[index] or ''
            local lead = text:match('^%s*')
            local indent = select(2, lead:gsub('\t', '')) * (tabstop - 1) + #lead
            local length = #text <= 400 and fn.strdisplaywidth(text) or #text
            flat[#flat + 1] = text:match('^%s*$') and 0 or indent
            flat[#flat + 1] = text:match('^%s*$') and 0 or length
          end
          return { buffer = buffer, tick = tick, every = every, shape = flat }
        end

        local last
        local function send()
          local windows, shapes, covers = {}, {}, {}
          -- neominimap has no top module; its command marks it loaded.
          local peer = package.loaded['mini.map'] or rawget(_G, 'MiniMap') or fn.exists(':Neominimap') == 2
          if not peer then
            local seen = {}
            for _, window in ipairs(api.nvim_tabpage_list_wins(0)) do
              local config = api.nvim_win_get_config(window)
              local buffer = api.nvim_win_get_buf(window)
              local info = fn.getwininfo(window)[1]
              if config.relative ~= '' and not config.hide and info then
                local border = (config.border and config.border ~= 'none' and #config.border > 0) and 1 or 0
                covers[#covers + 1] = { info.winrow - 1, info.wincol - 1, info.width + 2 * border,
                  info.height + 2 * border }
              elseif config.relative == '' and info.width >= 40 and info.height >= 10
                and vim.bo[buffer].buftype == '' then
                local text_width = info.width - info.textoff
                local leftcol = api.nvim_win_call(window, function() return fn.winsaveview().leftcol end)
                local widest = 0
                for _, text in ipairs(api.nvim_buf_get_lines(buffer, info.topline - 1, info.botline, false)) do
                  widest = math.max(widest, (#text <= 400 and fn.strdisplaywidth(text) or #text) - leftcol)
                end
                if widest <= text_width - columns - gap then
                  windows[#windows + 1] = {
                    window = window, buffer = buffer,
                    row = info.winrow - 1 + (info.winbar or 0), column = info.wincol - 1 + info.width - columns - gap,
                    width = columns, height = info.height,
                    top = info.topline, bottom = math.min(info.botline, api.nvim_buf_line_count(buffer)),
                    cursor = api.nvim_win_get_cursor(window)[1], lines = api.nvim_buf_line_count(buffer),
                  }
                  if not seen[buffer] then
                    seen[buffer] = true
                    local changed = shape(buffer)
                    if changed then shapes[#shapes + 1] = changed end
                  end
                end
              end
            end
          end
          local pum = fn.pum_getpos()
          if pum and pum.row and not _G.__picovim_popup then
            covers[#covers + 1] = { pum.row, pum.col, pum.width + (pum.scrollbar and 1 or 0), pum.height }
          end
          local payload = { windows = windows, shapes = shapes, covers = covers }
          local encoded = vim.mpack.encode({ windows, covers })
          if #shapes == 0 and encoded == last then return end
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
        api.nvim_set_decoration_provider(namespace, { on_start = function() soon() return false end })
        api.nvim_create_autocmd({ 'BufDelete', 'ColorScheme' }, { group = group, callback = function(event)
          sent[event.buf] = nil
          soon()
        end })
        send()
        """#
}
