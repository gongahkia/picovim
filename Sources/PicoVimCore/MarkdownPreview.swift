/// The current Markdown buffer, for the preview. `text` is nil when only the
/// cursor or the view moved since the last snapshot of the same buffer.
package struct MarkdownSnapshot: Equatable, Sendable {
    package let buffer: Int
    /// The buffer's full path; empty for an unnamed buffer.
    package let name: String
    package let tick: Int
    package let text: String?
    /// More lines than the preview reads (it shows the first 20 000).
    package let truncated: Bool
    /// 1-based cursor line and the window's first visible line.
    package let cursor: Int
    package let top: Int
    /// An HTML buffer rather than Markdown.
    package let html: Bool

    package init(
        buffer: Int, name: String, tick: Int, text: String?, truncated: Bool = false, cursor: Int = 1, top: Int = 1,
        html: Bool = false
    ) {
        self.html = html
        self.buffer = buffer
        self.name = name
        self.tick = tick
        self.text = text
        self.truncated = truncated
        self.cursor = cursor
        self.top = top
    }

    init?(_ info: [String: Value]) {
        guard case .int(let buffer)? = info["buffer"] else { return nil }
        func number(_ key: String) -> Int { if case .int(let value)? = info[key] { value } else { 0 } }
        // Neovim may send Lua strings as msgpack binary; `text` reads both.
        let name = (try? info["name"]?.text) ?? ""
        let text = try? info["text"]?.text
        self.init(
            buffer: buffer, name: name, tick: number("tick"), text: text, truncated: info["truncated"] == .bool(true),
            cursor: max(1, number("cursor")), top: max(1, number("top")), html: info["html"] == .bool(true))
    }
}

extension NeovimSession {
    /// Sends `picovim_markdown` while `enabled`: whenever a Markdown or HTML buffer
    /// is entered or its text changes (150 ms after typing pauses), and when
    /// its window scrolls or the cursor moves (with no text). Buffers of other
    /// file types send nothing, so the preview keeps the last Markdown file.
    package func watchMarkdown(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.markdownScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    private static let markdownScript = #"""
        local channel, enabled = ...
        local api = vim.api
        local group = api.nvim_create_augroup('PicoVimMarkdown' .. channel, { clear = true })
        -- A send already scheduled by an earlier call stays silent.
        local key = '__picovim_markdown_' .. channel
        _G[key] = (_G[key] or 0) + 1
        local generation = _G[key]
        if not enabled then return end

        local limit = 20000
        local sent_buffer, sent_tick
        local pending = false
        local function html(buffer)
          local filetype = vim.bo[buffer].filetype
          if filetype == 'html' or filetype == 'xhtml' then return true end
          return filetype == '' and api.nvim_buf_get_name(buffer):match('%.x?html?$') ~= nil
        end
        local function markdown(buffer)
          local filetype = vim.bo[buffer].filetype
          if filetype == 'markdown' or filetype:match('^markdown%.') then return true end
          return (filetype == '' and api.nvim_buf_get_name(buffer):match('%.md$') ~= nil) or html(buffer)
        end

        local function send()
          pending = false
          if _G[key] ~= generation or api.nvim_win_get_config(0).relative ~= '' then return end
          local buffer = api.nvim_get_current_buf()
          if not markdown(buffer) then return end
          local tick = api.nvim_buf_get_changedtick(buffer)
          local payload = {
            buffer = buffer, name = api.nvim_buf_get_name(buffer), tick = tick,
            cursor = api.nvim_win_get_cursor(0)[1], top = vim.fn.line('w0'), html = html(buffer),
          }
          if buffer ~= sent_buffer or tick ~= sent_tick then
            local count = api.nvim_buf_line_count(buffer)
            payload.text = table.concat(api.nvim_buf_get_lines(buffer, 0, math.min(count, limit), false), '\n')
            payload.truncated = count > limit
            sent_buffer, sent_tick = buffer, tick
          end
          pcall(vim.rpcnotify, channel, 'picovim_markdown', payload)
        end

        local function soon(delay)
          if pending then return end
          pending = true
          vim.defer_fn(send, delay)
        end
        api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI', 'BufEnter', 'BufWinEnter', 'FileType',
          'BufWritePost', 'BufFilePost' }, { group = group, callback = function() soon(150) end })
        api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI', 'WinScrolled' },
          { group = group, callback = function() soon(40) end })
        soon(0)
        """#
}
