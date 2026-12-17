/// A `vim.ui.select` call PicoVim shows as a native menu.
package struct SelectRequest: Equatable, Sendable {
    package let id: Int
    package let prompt: String
    /// `opts.kind`, such as "codeaction".
    package let kind: String
    /// Each item as `opts.format_item` renders it.
    package let items: [String]

    package init(id: Int, prompt: String = "", kind: String = "", items: [String]) {
        self.id = id
        self.prompt = prompt
        self.kind = kind
        self.items = items
    }
}

/// A `vim.ui.input` call PicoVim shows as a native field.
package struct InputRequest: Equatable, Sendable {
    package let id: Int
    package let prompt: String
    package let text: String
    /// When the default text is the word under the cursor, as for a rename:
    /// the grid cell where that word starts (0-based) and its width in cells.
    package let word: (row: Int, column: Int, width: Int)?

    package init(id: Int, prompt: String = "", text: String = "", word: (row: Int, column: Int, width: Int)? = nil) {
        self.id = id
        self.prompt = prompt
        self.text = text
        self.word = word
    }

    package static func == (a: InputRequest, b: InputRequest) -> Bool {
        a.id == b.id && a.prompt == b.prompt && a.text == b.text && a.word?.row == b.word?.row
            && a.word?.column == b.word?.column && a.word?.width == b.word?.width
    }
}

extension SelectRequest {
    init?(_ info: [String: Value]) {
        guard case .int(let id)? = info["id"], case .array(let raw)? = info["items"] else { return nil }
        self.id = Int(clamping: id)
        prompt = info["prompt"].flatMap { if case .string(let s) = $0 { String(s.prefix(300)) } else { nil } } ?? ""
        kind = info["kind"].flatMap { if case .string(let s) = $0 { String(s.prefix(100)) } else { nil } } ?? ""
        items = raw.prefix(10_000).map { if case .string(let s) = $0 { String(s.prefix(500)) } else { "" } }
    }
}

extension InputRequest {
    init?(_ info: [String: Value]) {
        guard case .int(let id)? = info["id"] else { return nil }
        self.id = Int(clamping: id)
        prompt = info["prompt"].flatMap { if case .string(let s) = $0 { String(s.prefix(300)) } else { nil } } ?? ""
        text = info["default"].flatMap { if case .string(let s) = $0 { String(s.prefix(4000)) } else { nil } } ?? ""
        if case .map(let word)? = info["word"], case .int(let row)? = word["row"],
            case .int(let column)? = word["column"], case .int(let width)? = word["width"], row >= 0, column >= 0,
            width > 0, width <= 500
        {
            self.word = (row, column, width)
        } else {
            word = nil
        }
    }
}

/// Language server commands PicoVim offers from its menus. Each calls
/// Neovim's own `vim.lsp.buf` function, so the user's handlers apply.
package enum LanguageCommand: String, Sendable, CaseIterable {
    case codeAction = "code_action"
    case rename
}

extension NeovimSession {
    /// Shows `vim.ui.select` and `vim.ui.input` natively, as `picovim_select`
    /// and `picovim_input` notices, while they are still Neovim's own
    /// functions. dressing.nvim, snacks.nvim and telescope-ui-select keep
    /// theirs. Call with false to put Neovim's back.
    package func watchPrompts(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.promptScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    /// Answers a select: a 1-based index, or nil when dismissed.
    package func answerSelect(_ id: Int, index: Int?) async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [.string(Self.answerScript), .array([.int(id), index.map { .int($0) } ?? .null])])
    }

    /// Answers an input: the text, or nil when cancelled.
    package func answerInput(_ id: Int, text: String?) async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [.string(Self.answerScript), .array([.int(id), text.map { .string($0) } ?? .null])])
    }

    /// Runs `vim.lsp.buf.code_action()` or `rename()` from the window the
    /// user was editing. Returns Neovim's error, or empty.
    package func run(_ command: LanguageCommand) async throws -> String {
        let reply = try await rpc.call(
            "nvim_exec_lua", [.string(Self.commandScript), .array([.string(command.rawValue)])])
        if case .string(let error) = reply { return error }
        return ""
    }

    private static let commandScript = #"""
        local name = ...
        if vim.api.nvim_win_get_config(0).relative ~= '' then pcall(vim.cmd, 'wincmd p') end
        local clients = (vim.lsp.get_clients or vim.lsp.get_active_clients)({ bufnr = 0 })
        if #clients == 0 then return 'No language server is attached to this buffer' end
        local ok, err = pcall(vim.lsp.buf[name])
        if ok then return '' end
        return (tostring(err):gsub('^.-:%d+: ', ''))
        """#

    private static let answerScript = #"""
        local id, value = ...
        local state = _G.__picovim_ui
        local callback = state and state.pending[id]
        if not callback then return end
        state.pending[id] = nil
        if value == vim.NIL then value = nil end
        -- Outside the RPC request, so the callback may prompt or edit freely.
        vim.schedule(function() callback(value) end)
        """#

    private static let promptScript = #"""
        local channel, enabled = ...
        local state = _G.__picovim_ui or { pending = {}, next = 0 }
        _G.__picovim_ui = state
        local function stock(f)
          local info = type(f) == 'function' and debug.getinfo(f, 'S')
          return info and info.source:match('vim/ui%.lua$') ~= nil
        end
        if not enabled then
          if state.select and vim.ui.select == state.select then vim.ui.select = state.original_select end
          if state.input and vim.ui.input == state.input then vim.ui.input = state.original_input end
          state.select, state.input = nil, nil
          for id, callback in pairs(state.pending) do
            state.pending[id] = nil
            vim.schedule(function() callback(nil) end)
          end
          return
        end
        local function ask(method, payload, callback, fallback)
          state.next = state.next + 1
          payload.id = state.next
          state.pending[payload.id] = callback
          if not pcall(vim.rpcnotify, channel, method, payload) then
            state.pending[payload.id] = nil
            fallback()
          end
        end
        if not state.select and stock(vim.ui.select) then
          local original = vim.ui.select
          state.original_select = original
          state.select = function(items, opts, on_choice)
            opts = opts or {}
            local format = opts.format_item or tostring
            local labels = {}
            for index, item in ipairs(items) do
              local ok, label = pcall(format, item)
              labels[index] = ok and tostring(label) or tostring(item)
            end
            ask('picovim_select', { prompt = opts.prompt or '', kind = type(opts.kind) == 'string' and opts.kind or '', items = labels },
              function(index)
                index = tonumber(index)
                if index and items[index] ~= nil then on_choice(items[index], index) else on_choice(nil, nil) end
              end,
              function() original(items, opts, on_choice) end)
          end
          vim.ui.select = state.select
        end
        if not state.input and stock(vim.ui.input) then
          local original = vim.ui.input
          state.original_input = original
          state.input = function(opts, on_confirm)
            opts = opts or {}
            local default = opts.default or ''
            -- A default that is the word under the cursor, as rename passes,
            -- lets the field sit over that word.
            local word
            if default ~= '' and not default:find('\n') then
              local line = vim.api.nvim_get_current_line()
              local col = vim.api.nvim_win_get_cursor(0)[2]
              local from = 1
              while true do
                local first, last = line:find(default, from, true)
                if not first then break end
                if first - 1 <= col and col < last then
                  -- Its screen cell, not the cursor's: the cursor may be on the
                  -- command line when the input was asked for from there.
                  local pos = vim.fn.screenpos(0, vim.fn.line('.'), first)
                  if pos.row > 0 then
                    word = { row = pos.row - 1, column = pos.col - 1, width = vim.fn.strdisplaywidth(default) }
                  end
                  break
                end
                from = first + 1
              end
            end
            ask('picovim_input', { prompt = opts.prompt or '', default = default, word = word },
              function(text) on_confirm(type(text) == 'string' and text or nil) end,
              function() original(opts, on_confirm) end)
          end
          vim.ui.input = state.input
        end
        """#
}
