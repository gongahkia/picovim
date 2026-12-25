/// One line's diagnostics, for a callout at the end of the line.
package struct DiagnosticCallout: Equatable, Sendable {
    package struct Message: Equatable, Sendable {
        /// 1 error, 2 warning, 3 information, 4 hint, as Neovim numbers them.
        package let severity: Int
        package let text: String
        /// Where it came from, such as the server's name and its code.
        package let source: String

        package init(severity: Int, text: String, source: String = "") {
            self.severity = severity
            self.text = text
            self.source = source
        }
    }

    package let window: Int
    /// 1-based buffer line.
    package let line: Int
    /// Where the callout may go on screen, 0-based: after the line's text
    /// and anything plugins put at its end, up to the window's right edge.
    package let row: Int
    package let column: Int
    package let width: Int
    /// The line's diagnostics, most severe first.
    package let messages: [Message]
    /// The colour the colour scheme gives the most severe one, if any.
    package let color: Int?

    package init(
        window: Int, line: Int, row: Int, column: Int, width: Int, messages: [Message], color: Int? = nil
    ) {
        self.window = window
        self.line = line
        self.row = row
        self.column = column
        self.width = width
        self.messages = messages
        self.color = color
    }

    package var severity: Int { messages.first?.severity ?? 4 }
    /// The first line of the most severe message.
    package var summary: String {
        let first = messages.first?.text.split(separator: "\n", omittingEmptySubsequences: true).first
        return first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
    }
}

package struct CalloutSnapshot: Equatable, Sendable {
    package let callouts: [DiagnosticCallout]
    package let covers: [IndentGuides.Cover]

    package init(callouts: [DiagnosticCallout] = [], covers: [IndentGuides.Cover] = []) {
        self.callouts = callouts
        self.covers = covers
    }

    init(_ info: [String: Value]) {
        var callouts: [DiagnosticCallout] = []
        if case .array(let items)? = info["callouts"] {
            for item in items.prefix(300) {
                guard case .map(let fields) = item, case .int(let window)? = fields["window"],
                    case .int(let line)? = fields["line"], case .int(let row)? = fields["row"],
                    case .int(let column)? = fields["column"], case .int(let width)? = fields["width"],
                    row >= 0, column >= 0, width > 0, case .array(let list)? = fields["messages"]
                else { continue }
                let messages = list.prefix(20).compactMap { value -> DiagnosticCallout.Message? in
                    guard case .map(let message) = value, case .int(let severity)? = message["severity"],
                        case .string(let text)? = message["text"]
                    else { return nil }
                    var source = ""
                    if case .string(let value)? = message["source"] { source = value }
                    return DiagnosticCallout.Message(
                        severity: min(max(severity, 1), 4), text: String(text.prefix(2000)),
                        source: String(source.prefix(200)))
                }
                guard !messages.isEmpty else { continue }
                var color: Int?
                if case .int(let rgb)? = fields["color"] { color = rgb & 0xFF_FFFF }
                callouts.append(
                    DiagnosticCallout(
                        window: window, line: line, row: row, column: column, width: width, messages: messages,
                        color: color))
            }
        }
        self.init(callouts: callouts, covers: IndentGuides(["covers": info["covers"] ?? .null]).covers)
    }
}

extension NeovimSession {
    /// Sends `picovim_callouts` while `enabled`: for every visible line with
    /// diagnostics in ordinary windows, its messages (most severe first),
    /// the colour scheme's colour for the most severe, and the free space at
    /// the end of its last screen row, after the text and any end-of-line
    /// virtual text; and the rectangles floats cover. Nothing in Insert
    /// mode, where the line's end moves as you type. Sent soon after a
    /// change of diagnostics, a scroll, edit or resize, and only when it
    /// differs. Neovim's own virtual text or virtual lines, when turned on,
    /// and lsp_lines and tiny-inline-diagnostic, when loaded, keep the job.
    package func watchCallouts(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.calloutScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    private static let calloutScript = #"""
        local channel, enabled = ...
        local api, fn = vim.api, vim.fn
        local group = api.nvim_create_augroup('PicoVimCallouts' .. channel, { clear = true })
        local namespace = api.nvim_create_namespace('picovim_callouts')
        local places = api.nvim_create_namespace('picovim_callout_places')
        local function notify(payload) pcall(vim.rpcnotify, channel, 'picovim_callouts', payload) end
        if not enabled then
          pcall(api.nvim_set_decoration_provider, namespace, {})
          for _, buffer in ipairs(api.nvim_list_bufs()) do
            pcall(api.nvim_buf_clear_namespace, buffer, places, 0, -1)
          end
          return notify({})
        end

        local function aside()
          if package.loaded['lsp_lines'] or package.loaded['tiny-inline-diagnostic'] then return true end
          local config = vim.diagnostic.config() or {}
          return config.virtual_text and true or config.virtual_lines and true or false
        end

        local names = { 'DiagnosticError', 'DiagnosticWarn', 'DiagnosticInfo', 'DiagnosticHint' }
        local function color(severity)
          local ok, hl = pcall(api.nvim_get_hl, 0, { name = names[severity] or 'DiagnosticHint', link = false })
          return ok and hl.fg or nil
        end

        -- Cells taken at the end of a line by other plugins' virtual text.
        local function eol_width(buffer, row)
          local width = 0
          local ok, marks = pcall(api.nvim_buf_get_extmarks, buffer, -1, { row, 0 }, { row, -1 }, { details = true })
          if not ok then return 0 end
          for _, mark in ipairs(marks) do
            local details = mark[4]
            if details.virt_text_pos == 'eol' and details.virt_text and details.ns_id ~= namespace then
              for _, chunk in ipairs(details.virt_text) do width = width + fn.strdisplaywidth(chunk[1]) end
              width = width + 1
            end
          end
          return width
        end

        -- vim.diagnostic.get() keeps the line a diagnostic was reported on, so
        -- after an edit it is wrong until the next report. An invisible mark on
        -- each one's line moves with the text, as Neovim's own signs do.
        -- tracked[buffer][namespace] = { reported = list, marks = ids }
        local tracked = {}
        local function track(buffer, changed)
          local reported = {}
          for _, diagnostic in ipairs(vim.diagnostic.get(buffer)) do
            local space = diagnostic.namespace or 0
            reported[space] = reported[space] or {}
            table.insert(reported[space], diagnostic)
          end
          local old = tracked[buffer] or {}
          local new = {}
          for space, list in pairs(reported) do
            -- Another source's report says nothing new about this one's lines.
            if old[space] and not changed[space] and vim.deep_equal(old[space].reported, list) then
              new[space] = old[space]
              old[space] = nil
            else
              local marks = {}
              for index, diagnostic in ipairs(list) do
                local row = math.min(math.max(diagnostic.lnum, 0), api.nvim_buf_line_count(buffer) - 1)
                local text = api.nvim_buf_get_lines(buffer, row, row + 1, false)[1] or ''
                local ok, id = pcall(api.nvim_buf_set_extmark, buffer, places, row, 0,
                  { end_row = row, end_col = #text, invalidate = #text > 0, undo_restore = true })
                marks[index] = ok and id or false
              end
              new[space] = { reported = list, marks = marks }
            end
          end
          for _, entry in pairs(old) do
            for _, id in ipairs(entry.marks) do
              if id then pcall(api.nvim_buf_del_extmark, buffer, places, id) end
            end
          end
          tracked[buffer] = new
        end

        -- Each enabled diagnostic with the line it is on now.
        local function current(buffer)
          if not tracked[buffer] then track(buffer, {}) end
          local list = {}
          for space, entry in pairs(tracked[buffer]) do
            if vim.diagnostic.is_enabled({ bufnr = buffer, ns_id = space }) then
              for index, diagnostic in ipairs(entry.reported) do
                local id = entry.marks[index]
                local mark = id and api.nvim_buf_get_extmark_by_id(buffer, places, id, { details = true })
                if mark and mark[1] and not mark[3].invalid then
                  list[#list + 1] = { line = mark[1] + 1, diagnostic = diagnostic }
                end
              end
            end
          end
          return list
        end

        local function scan(window, callouts)
          local buffer = api.nvim_win_get_buf(window)
          local info = fn.getwininfo(window)[1]
          local by_line = {}
          for _, item in ipairs(current(buffer)) do
            local line, diagnostic = item.line, item.diagnostic
            if line >= info.topline and line <= info.botline then
              by_line[line] = by_line[line] or {}
              table.insert(by_line[line], diagnostic)
            end
          end
          local right = info.wincol - 1 + info.width
          for line, list in pairs(by_line) do
            local folded = api.nvim_win_call(window, function() return fn.foldclosed(line) end)
            if folded == -1 then
              table.sort(list, function(a, b)
                if a.severity ~= b.severity then return a.severity < b.severity end
                return (a.col or 0) < (b.col or 0)
              end)
              local text = api.nvim_buf_get_lines(buffer, line - 1, line, false)[1] or ''
              local position = fn.screenpos(window, line, math.max(#text, 1))
              if position.row > 0 then
                local start = (#text == 0 and position.col - 1 or position.endcol) + 2
                  + eol_width(buffer, line - 1)
                local width = right - start
                if width >= 12 then
                  local messages = {}
                  for index, diagnostic in ipairs(list) do
                    if index > 20 then break end
                    local source = diagnostic.source or ''
                    if diagnostic.code then source = source .. (source ~= '' and ' ' or '') .. tostring(diagnostic.code) end
                    messages[#messages + 1] = { severity = diagnostic.severity, text = diagnostic.message, source = source }
                  end
                  callouts[#callouts + 1] = { window = window, line = line, row = position.row - 1, column = start,
                    width = width, messages = messages, color = color(list[1].severity) }
                end
              end
            end
          end
        end

        local last
        local function send()
          local callouts, covers = {}, {}
          local mode = api.nvim_get_mode().mode
          if not aside() and not mode:match('^[iR]') then
            for _, window in ipairs(api.nvim_tabpage_list_wins(0)) do
              local config = api.nvim_win_get_config(window)
              if config.relative == '' then
                scan(window, callouts)
              elseif not config.hide then
                local info = fn.getwininfo(window)[1]
                if info then
                  local border = (config.border and config.border ~= 'none' and #config.border > 0) and 1 or 0
                  covers[#covers + 1] = { info.winrow - 1, info.wincol - 1, info.width + 2 * border,
                    info.height + 2 * border }
                end
              end
            end
            table.sort(callouts, function(a, b)
              if a.window ~= b.window then return a.window < b.window end
              return a.line < b.line
            end)
            local pum = fn.pum_getpos()
            if pum and pum.row and not _G.__picovim_popup then
              covers[#covers + 1] = { pum.row, pum.col, pum.width + (pum.scrollbar and 1 or 0), pum.height }
            end
          end
          local payload = { callouts = callouts, covers = covers }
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
        -- Another plugin's end-of-line text, a fold or a change to
        -- vim.diagnostic.config shows only as a redraw; gathering is cheap,
        -- and unchanged results are not sent.
        api.nvim_set_decoration_provider(namespace, { on_start = function() soon() return false end })
        api.nvim_create_autocmd('DiagnosticChanged', { group = group, callback = function(event)
          local changed = {}
          for _, diagnostic in ipairs(event.data and event.data.diagnostics or {}) do
            if diagnostic.namespace then changed[diagnostic.namespace] = true end
          end
          if api.nvim_buf_is_loaded(event.buf) then track(event.buf, changed) end
          soon()
        end })
        api.nvim_create_autocmd('BufUnload', { group = group, callback = function(event) tracked[event.buf] = nil end })
        api.nvim_create_autocmd({ 'WinScrolled', 'WinResized', 'BufWinEnter', 'WinEnter',
          'WinNew', 'WinClosed', 'TabEnter', 'InsertEnter', 'InsertLeave', 'VimResized', 'ColorScheme',
          'CompleteChanged', 'CompleteDone', 'ModeChanged' }, { group = group, callback = soon })
        send()
        """#
}
