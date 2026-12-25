/// The part of a completion menu that shows: nvim-cmp's, blink.cmp's or coc.nvim's, or Neovim's own
/// (`<C-n>`, `<C-x><C-o>`, `vim.lsp.completion`). Rows and columns are grid
/// cells, 0-based.
package struct CompletionMenu: Equatable, Sendable {
    package enum Source: Sendable { case plugin, neovim }

    package struct Item: Equatable, Sendable {
        package let label: String
        /// LSP's `CompletionItemKind`, or 0 when unknown.
        package let kind: Int
        /// What the source adds, such as its name or a type.
        package let detail: String
        package let deprecated: Bool
        /// Matched parts of the label, as UTF-8 offsets.
        package let matches: [Range<Int>]

        package init(
            label: String, kind: Int = 0, detail: String = "", deprecated: Bool = false, matches: [Range<Int>] = []
        ) {
            self.label = label
            self.kind = kind
            self.detail = detail
            self.deprecated = deprecated
            self.matches = matches
        }
    }

    package let source: Source
    /// Where the text being completed starts.
    package let row: Int
    package let column: Int
    /// On the command line, the byte of it that text starts at.
    package let commandByte: Int?
    package let total: Int
    /// The first visible item, and the selected one if any, counted from 0
    /// over all items.
    package let first: Int
    package let selected: Int?
    package let items: [Item]

    package init(
        source: Source, row: Int, column: Int, commandByte: Int? = nil, total: Int, first: Int = 0,
        selected: Int? = nil, items: [Item]
    ) {
        self.source = source
        self.row = row
        self.column = column
        self.commandByte = commandByte
        self.total = total
        self.first = first
        self.selected = selected
        self.items = items
    }

    init?(plugin info: [String: Value]) {
        func number(_ key: String) -> Int? {
            if case .int(let value)? = info[key] { return Int(clamping: value) }
            return nil
        }
        guard let row = number("row"), let column = number("column"), let total = number("total"),
            let first = number("first"), let selected = number("selected"), case .array(let values)? = info["items"],
            row >= 0, column >= 0, first >= 1
        else { return nil }
        // Each item as [label, kind, detail, deprecated (0 or 1), first byte, last byte…].
        let items = values.prefix(Self.rows).compactMap { value -> Item? in
            guard case .array(let parts) = value, parts.count >= 4 else { return nil }
            let numbers = parts.map { part -> Int in if case .int(let value) = part { Int(clamping: value) } else { 0 }
            }
            var matches: [Range<Int>] = []
            for index in stride(from: 4, to: parts.count - 1, by: 2)
            where numbers[index] >= 1 && numbers[index + 1] >= numbers[index] {
                matches.append((numbers[index] - 1)..<numbers[index + 1])
            }
            return Item(
                label: (try? parts[0].text) ?? "", kind: numbers[1], detail: (try? parts[2].text) ?? "",
                deprecated: numbers[3] == 1, matches: matches)
        }
        guard !items.isEmpty else { return nil }
        self.init(
            source: .plugin, row: row, column: column, commandByte: number("byte"), total: total, first: first - 1,
            selected: selected > 0 ? selected - 1 : nil, items: items)
    }

    /// Neovim's own menu, scrolled as little as possible from `first` to
    /// show its selection.
    package init?(_ popup: NeovimPopup, row: Int, column: Int, commandByte: Int? = nil, first: Int = 0) {
        let total = popup.items.count
        guard total > 0 else { return nil }
        let rows = min(Self.rows, total)
        var first = first
        let selected = popup.items.indices.contains(popup.selected) ? popup.selected : nil
        if let selected { first = min(max(first, selected - rows + 1), selected) }
        first = max(0, min(first, total - rows))
        self.init(
            source: .neovim, row: row, column: column, commandByte: commandByte, total: total, first: first,
            selected: selected,
            items: popup.items[first..<(first + rows)].map {
                Item(label: $0.word, kind: Self.kind(named: $0.kind), detail: $0.menu)
            })
    }

    /// The same items with `index` selected, if it is among them.
    package func selecting(_ index: Int?) -> CompletionMenu {
        CompletionMenu(
            source: source, row: row, column: column, commandByte: commandByte, total: total, first: first,
            selected: index.flatMap { $0 >= 0 ? $0 : nil }, items: items)
    }

    /// The most rows shown at once.
    package static let rows = 12

    /// LSP's names for `CompletionItemKind`, from 1.
    package static let kindNames = [
        "Text", "Method", "Function", "Constructor", "Field", "Variable", "Class", "Interface", "Module", "Property",
        "Unit", "Value", "Enum", "Keyword", "Snippet", "Color", "File", "Reference", "Folder", "EnumMember",
        "Constant", "Struct", "Event", "Operator", "TypeParameter",
    ]

    /// Neovim's items name their kind in full, or with Vim's one letter.
    static func kind(named name: String) -> Int {
        let letters = ["v": "Variable", "f": "Function", "m": "Field", "t": "Class", "d": "Constant"]
        return (kindNames.firstIndex(of: letters[name] ?? name) ?? -1) + 1
    }
}

/// What a completion observer reports.
package enum CompletionEvent: Equatable, Sendable {
    case menu(CompletionMenu)
    case closed
    /// The selected item's documentation as Markdown; empty when there is none.
    case documentation(String)
    /// Scroll the documentation by this many lines, as the user's mapping asked.
    case scrollDocumentation(Int)

    init?(_ info: [String: Value]) {
        switch info["event"] {
        case .string("menu"):
            guard let menu = CompletionMenu(plugin: info) else { return nil }
            self = .menu(menu)
        case .string("closed"): self = .closed
        case .string("docs"):
            guard case .string(let text)? = info["text"] else { return nil }
            self = .documentation(String(text.prefix(20_000)))
        case .string("scroll"):
            guard case .int(let lines)? = info["lines"] else { return nil }
            self = .scrollDocumentation(Int(clamping: lines))
        default: return nil
        }
    }
}

/// Neovim's own completion menu while PicoVim draws it (`ext_popupmenu`).
public struct NeovimPopup: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public let word: String
        public let kind: String
        public let menu: String
        public let info: String
    }

    public let items: [Item]
    /// The selected item, or -1.
    public internal(set) var selected: Int
    /// Where the completed word starts, within `grid`. On the command line,
    /// `grid` is -1 and `column` a byte offset into it.
    public let row: Int
    public let column: Int
    public let grid: Int

    package var unselected: NeovimPopup {
        var copy = self
        copy.selected = -1
        return copy
    }
}

extension NeovimSession {
    /// While `enabled`, the menu and documentation windows of nvim-cmp,
    /// blink.cmp and coc.nvim open hidden and `picovim_completion` carries what they hold.
    /// The plugin still finds, sorts and inserts, and its mappings work. On
    /// the command line this needs `ext_cmdline`; without it the plugin draws
    /// there itself. A plugin not loaded yet is waited for.
    ///
    /// It relies on internals: `cmp.view.custom_entries_view`'s and
    /// `wildmenu_entries_view`'s `open`, `close` and `_select`,
    /// `cmp.view.docs_view`'s `open`, `close` and `scroll`, and blink's
    /// `completion.windows` modules, and coc's `coc#pum` functions, window
    /// kinds and highlight groups. `CompletionTests` checks them. If they
    /// change, the plugin draws its own menu.
    package func watchCompletion(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.completionScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    /// Accepts an item, counted from 0, as if it were selected and confirmed.
    package func chooseCompletion(_ index: Int, from source: CompletionMenu.Source) async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local channel, index, own = ...
                    if own then
                      local mode = vim.api.nvim_get_mode().mode:sub(1, 1)
                      if vim.fn.pumvisible() == 1 and (mode == 'i' or mode == 'c') then
                        vim.api.nvim_select_popupmenu_item(index, true, true, {})
                      end
                      return
                    end
                    local state = _G['__picovim_completion_' .. channel]
                    if state then state.choose(index + 1) end
                    """),
                .array([.int(capabilities.channel), .int(index), .bool(source == .neovim)]),
            ])
    }

    /// Shows other items of the plugin's menu without changing its selection.
    package func scrollCompletion(by rows: Int) async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    "local channel, rows = ... local state = _G['__picovim_completion_' .. channel] if state then state.scroll(rows) end"
                ), .array([.int(capabilities.channel), .int(rows)]),
            ])
    }

    private static let completionScript = #"""
        local channel, enabled = ...
        local api = vim.api
        local key = '__picovim_completion_' .. channel
        if _G[key] then _G[key].stop() end
        _G[key] = nil
        if not enabled or vim.fn.has('nvim-0.10') == 0 then return end

        \#(NeovimSession.whenLoadedScript)

        local self, undo = {}, {}
        local view, top, menu_shown, docs_shown = nil, 1, false, false
        local function notify(payload) pcall(vim.rpcnotify, channel, 'picovim_completion', payload) end
        local function on_command_line() return api.nvim_get_mode().mode:sub(1, 1) == 'c' end
        -- Where PicoVim can place a menu: beside text, and on its own command line.
        local function native()
          if not on_command_line() then return true end
          for _, ui in ipairs(api.nvim_list_uis()) do if ui.ext_cmdline then return true end end
          return false
        end
        local source

        -- The window opens, and stays, hidden: cmp can still use it, and
        -- Neovim never draws it or its scrollbar.
        local hidden = {}
        local function hide(window)
          if hidden[window] then return end
          hidden[window] = true
          local open, update = window.open, window.update
          window.open = function(win, style)
            (style or win.style).hide = native()
            return open(win, style)
          end
          window.update = function(win)
            if not win.style.hide then return update(win) end
            for _, name in ipairs({ 'sbar_win', 'thumb_win' }) do
              if win[name] and api.nvim_win_is_valid(win[name]) then api.nvim_win_hide(win[name]) end
              win[name] = nil
            end
          end
        end

        local function closed()
          if menu_shown then notify({ event = 'closed' }) end
          menu_shown, docs_shown = false, false
        end

        local function send(follow)
          local window = view.entries_win
          if not (window:visible() and window.style.hide) then return closed() end
          local total, selected = #view.entries, view:get_selected_index() or 0
          local completion = require('cmp.config').get().window.completion
          local rows = completion.max_height or vim.o.pumheight
          rows = math.min(rows > 0 and rows or 12, 12, total)
          if follow and selected > 0 then top = math.min(math.max(top, selected - rows + 1), selected) end
          top = math.max(1, math.min(top, total - rows + 1))
          local items, buffer = {}, window:get_buffer()
          for index = top, top + rows - 1 do
            local entry = view.entries[index]
            local shown = entry:get_view(view.offset, buffer)
            local item = { shown.abbr.text, entry:get_kind(), shown.menu.text, entry:is_deprecated() and 1 or 0 }
            for _, match in ipairs(entry:get_view_matches(shown.abbr.text) or {}) do
              item[#item + 1] = match.word_match_start
              item[#item + 1] = match.word_match_end
            end
            items[#items + 1] = item
          end
          local position = require('cmp.utils.api')
          local cursor = position.get_screen_cursor()
          local written = position.get_cursor_before_line():sub(view.offset)
          menu_shown, source = true, 'cmp'
          notify({ event = 'menu', row = cursor[1] - 1, column = math.max(0, cursor[2] - vim.fn.strdisplaywidth(written)),
            byte = on_command_line() and view.offset - 1 or nil, total = total, first = top, selected = selected, items = items })
        end

        local function entries_ready(entries)
          local open, close, select = entries.open, entries.close, entries._select
          if not (open and close and select) then return end
          local opening = false
          entries.open = function(menu, ...)
            view = menu
            hide(menu.entries_win)
            opening = true
            local ok, problem = pcall(open, menu, ...)
            opening = false
            if not ok then error(problem, 0) end
            -- A menu that grows upwards starts at its end.
            top = (not menu.is_direction_top_down or menu:is_direction_top_down()) and 1 or #menu.entries
            if menu.entries_win.win then pcall(send, true) else closed() end
          end
          entries._select = function(menu, ...)
            select(menu, ...)
            if not opening and menu == view then pcall(send, true) end
          end
          entries.close = function(menu, ...)
            close(menu, ...)
            if menu == view then closed() end
          end
          undo[#undo + 1] = function() entries.open, entries.close, entries._select = open, close, select end
        end
        local stop_entries = when_loaded('cmp.view.custom_entries_view', entries_ready)
        local stop_wildmenu = when_loaded('cmp.view.wildmenu_entries_view', entries_ready)

        local stop_docs = when_loaded('cmp.view.docs_view', function(docs)
          local open, close, scroll = docs.open, docs.close, docs.scroll
          if not (open and close and scroll) then return end
          docs.open = function(panel, entry, ...)
            hide(panel.window)
            open(panel, entry, ...)
            if not (entry and native()) then return end
            local text = table.concat(entry:get_documentation(), '\n')
            if text ~= '' or docs_shown then notify({ event = 'docs', text = text }) end
            docs_shown = text ~= ''
          end
          docs.close = function(panel, ...)
            close(panel, ...)
            if docs_shown then notify({ event = 'docs', text = '' }) end
            docs_shown = false
          end
          docs.scroll = function(panel, delta)
            if panel:visible() and panel.window.style.hide then return notify({ event = 'scroll', lines = delta }) end
            return scroll(panel, delta)
          end
          undo[#undo + 1] = function() docs.open, docs.close, docs.scroll = open, close, scroll end
        end)

        -- blink.cmp: its windows open hidden too, and its own list says what
        -- they hold.
        local blink = { stop = {} }
        local function hide_blink(window)
          local open, close, scrollbar = window.open, window.close, window.scrollbar
          window.open = function(win)
            if win:is_open() then return end
            win.scrollbar = not native() and scrollbar or nil
            win.redraw_if_needed = function() end
            local ok, problem = pcall(open, win)
            win.redraw_if_needed = nil
            if not ok then error(problem, 0) end
            if native() then api.nvim_win_set_config(win:get_win(), { hide = true }) end
          end
          undo[#undo + 1] = function()
            pcall(close, window)
            window.open, window.scrollbar = nil, scrollbar
          end
        end
        local function hidden_blink(window)
          return window:is_open() and api.nvim_win_get_config(window:get_win()).hide
        end
        function blink.send(follow)
          local menu = blink.menu
          if not (menu.context and hidden_blink(menu.win)) then
            if source == 'blink' then closed() end
            return
          end
          local total, selected = #menu.items, menu.selected_item_idx or 0
          local items = {}
          if total == 0 then
            total, top, items[1] = 1, 1, { 'Loading…', 0, '', 0 }
          else
            local rows = math.min(menu.win.config.max_height, 12, total)
            if follow then
              if selected == 0 then top = 1 else top = math.min(math.max(top, selected - rows + 1), selected) end
            end
            top = math.max(1, math.min(top, total - rows + 1))
            local shown, labels = {}, {}
            for index = top, top + rows - 1 do
              shown[#shown + 1] = menu.items[index]
              labels[#labels + 1] = (menu.items[index].label:gsub('\n', '↲'))
            end
            local ok, matched = pcall(require('blink.cmp.fuzzy').fuzzy_matched_indices, menu.context.get_line(),
              menu.context.get_cursor()[2], labels, require('blink.cmp.config').completion.keyword.range)
            for index, item in ipairs(shown) do
              local detail = type(item.labelDetails) == 'table' and item.labelDetails.description or ''
              local old = item.deprecated == true or type(item.tags) == 'table' and vim.tbl_contains(item.tags, 1)
              -- Overloads differ only here: "add(a, b)".
              local extra = type(item.labelDetails) == 'table' and item.labelDetails.detail or ''
              local label = labels[index] .. (type(extra) == 'string' and extra:gsub('\n', ' ') or '')
              local row = { label, item.kind or 0, type(detail) == 'string' and detail or '', old and 1 or 0 }
              for _, at in ipairs(ok and matched[index] or {}) do row[#row + 1], row[#row + 2] = at + 1, at + 1 end
              items[index] = row
            end
          end
          local start = menu.context.bounds.start_col
          local place, byte = { row = 1, col = 1 }, nil
          if on_command_line() then
            byte = start - 1
          else
            place = vim.fn.screenpos(0, menu.context.get_cursor()[1], start)
          end
          menu_shown, source = true, 'blink'
          notify({ event = 'menu', row = math.max(0, place.row - 1), column = math.max(0, place.col - 1), byte = byte,
            total = total, first = top, selected = selected, items = items })
        end
        blink.stop[1] = when_loaded('blink.cmp.completion.windows.menu', function(menu)
          if not (menu.win and menu.open_with_items and menu.set_selected_item_idx and menu.update_position) then
            return
          end
          blink.menu = menu
          hide_blink(menu.win)
          for _, name in ipairs({ 'open_with_items', 'open_loading', 'open', 'close', 'set_selected_item_idx',
            'update_position' }) do
            local original = menu[name]
            if original then
              menu[name] = function(...)
                blink.depth = (blink.depth or 0) + 1
                local ok, problem = pcall(original, ...)
                blink.depth = blink.depth - 1
                if not ok then error(problem, 0) end
                -- Once for each change, however these call each other.
                if blink.depth == 0 and (name ~= 'update_position' or menu_shown) then pcall(blink.send, true) end
              end
              undo[#undo + 1] = function() menu[name] = original end
            end
          end
        end)
        blink.stop[2] = when_loaded('blink.cmp.completion.windows.documentation', function(docs)
          if not (docs.win and docs.scroll_up and docs.scroll_down) then return end
          hide_blink(docs.win)
          local open, close = docs.win.open, docs.win.close
          docs.win.open = function(win)
            open(win)
            if not hidden_blink(win) then return end
            local item, parts = docs.shown_item or {}, {}
            local detail = type(item.detail) == 'table' and table.concat(item.detail, '\n') or item.detail
            if type(detail) == 'string' and detail ~= '' then
              parts[1] = '```' .. vim.bo.filetype .. '\n' .. detail .. '\n```'
            end
            local text = item.documentation
            if type(text) == 'table' then
              text = text.draw and table.concat(api.nvim_buf_get_lines(win:get_buf(), 0, -1, false), '\n') or text.value
            end
            if type(text) == 'string' and text ~= '' then parts[#parts + 1] = text end
            notify({ event = 'docs', text = table.concat(parts, '\n\n') })
            docs_shown = true
          end
          docs.win.close = function(win)
            close(win)
            if docs_shown then notify({ event = 'docs', text = '' }) end
            docs_shown = false
          end
          undo[#undo + 1] = function() docs.win.close = nil end
          for name, sign in pairs({ scroll_up = -1, scroll_down = 1 }) do
            local original = docs[name]
            docs[name] = function(amount)
              if hidden_blink(docs.win) then return notify({ event = 'scroll', lines = sign * amount }) end
              return original(amount)
            end
            undo[#undo + 1] = function() docs[name] = original end
          end
        end)

        -- coc.nvim: Vim functions draw its menu, so its window is hidden once
        -- open, and read whenever Neovim is idle or redraws while it is there.
        local coc = { group = api.nvim_create_augroup('PicoVimCoc' .. channel, { clear = true }) }
        local coc_space = api.nvim_create_namespace('picovim_coc')
        local kinds = {}
        for index, name in ipairs({ \#(CompletionMenu.kindNames.map { "'\($0)'" }.joined(separator: ", ")) }) do
          kinds['CocSymbol' .. name] = index
        end
        local function hide_coc(window)
          if not api.nvim_win_get_config(window).hide then pcall(api.nvim_win_set_config, window, { hide = true }) end
          for _, related in ipairs(vim.w[window].related or {}) do
            if api.nvim_win_is_valid(related) and not api.nvim_win_get_config(related).hide then
              pcall(api.nvim_win_set_config, related, { hide = true })
            end
          end
        end
        local function coc_row(buffer, line, word)
          local text = api.nvim_buf_get_lines(buffer, line, line + 1, false)[1] or ''
          local finish, kind, old, source_name, matches = #text, 0, 0, '', {}
          for _, mark in ipairs(api.nvim_buf_get_extmarks(buffer, -1, { line, 0 }, { line, -1 }, { details = true })) do
            local from, name, to = mark[3], mark[4].hl_group, mark[4].end_col or mark[3]
            if type(name) ~= 'string' then name = '' end
            if name == 'CocPumSearch' then
              matches[#matches + 1] = { from, to }
            elseif name == 'CocPumDeprecated' then
              old = 1
            elseif name:find('^CocSymbol') or name == 'CocPumShortcut' then
              finish = math.min(finish, from)
              if name == 'CocPumShortcut' then source_name = vim.trim(text:sub(from + 1, to)):gsub('^%[(.*)%]$', '%1') end
              kind = kinds[name] or kind
            end
          end
          local label = text:sub(1, finish)
          local pad = #label:match('^%s*')
          label = vim.trim(label)
          if label == '' then label = word or '' end
          local row = { label, kind, source_name, old }
          for _, match in ipairs(matches) do
            if match[1] >= pad and match[2] - pad <= #label then
              row[#row + 1], row[#row + 2] = match[1] - pad + 1, match[2] - pad
            end
          end
          return row
        end
        function coc.send(follow)
          if vim.fn['coc#pum#visible']() ~= 1 then
            if source == 'coc' then closed() end
            coc.last, coc.docs = nil, nil
            return api.nvim_set_decoration_provider(coc_space, {})
          end
          local window = vim.fn['coc#pum#winid']()
          hide_coc(window)
          local info, buffer = vim.fn['coc#pum#info'](), api.nvim_win_get_buf(window)
          local total, selected, words = info.size, info.index + 1, vim.w[window].words or {}
          local rows = math.min(api.nvim_win_get_height(window), 12, total)
          if follow and selected ~= coc.selected then
            if selected == 0 then top = 1 else top = math.min(math.max(top, selected - rows + 1), selected) end
          end
          coc.selected = selected
          top = math.max(1, math.min(top, total - rows + 1))
          local items = {}
          for index = top, top + rows - 1 do
            local line = info.reversed == true and total - index or index - 1
            items[#items + 1] = coc_row(buffer, line, words[index])
          end
          local place = vim.fn.screenpos(0, vim.fn.line('.'), info.startcol + 1)
          local payload = { event = 'menu', row = math.max(0, place.row - 1), column = math.max(0, place.col - 1),
            total = total, first = top, selected = selected, items = items }
          menu_shown, source = true, 'coc'
          if not vim.deep_equal(payload, coc.last) then
            coc.last = payload
            notify(payload)
          end
          local detail, text = vim.fn['coc#float#get_float_by_kind']('pumdetail'), ''
          if detail ~= 0 then
            hide_coc(detail)
            text = table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(detail), 0, -1, false), '\n')
          end
          if text ~= (coc.docs or '') then notify({ event = 'docs', text = text }) end
          coc.docs, docs_shown = text, text ~= ''
        end
        function coc.soon()
          if coc.waiting then return end
          coc.waiting = true
          vim.schedule(function()
            coc.waiting = false
            pcall(coc.send, true)
          end)
        end
        api.nvim_create_autocmd('User', {
          group = coc.group, pattern = 'CocOpenFloat',
          callback = function()
            api.nvim_set_decoration_provider(coc_space, { on_start = function() coc.soon() return false end })
            coc.soon()
          end,
        })
        if vim.fn.exists('##SafeState') == 1 then
          api.nvim_create_autocmd('SafeState', {
            group = coc.group, callback = function() if source == 'coc' and menu_shown then pcall(coc.send, true) end end,
          })
        end

        function self.choose(index)
          if source == 'coc' then
            if menu_shown then vim.fn['coc#pum#select'](index - 1, true, true) end
            return
          end
          if source == 'blink' then
            if menu_shown and blink.menu.items[index] then require('blink.cmp').accept({ index = index }) end
            return
          end
          if not (menu_shown and view and view:visible() and view.entries[index]) then return end
          view:_select(index, { behavior = 'select', active = true })
          require('cmp').confirm({ select = true })
        end
        function self.scroll(rows)
          if not menu_shown then return end
          top = top + rows
          if source == 'coc' then return coc.send(false) end
          if source == 'blink' then blink.send(false) else send(false) end
        end
        function self.stop()
          stop_entries()
          stop_wildmenu()
          stop_docs()
          for _, stop in ipairs(blink.stop) do stop() end
          api.nvim_del_augroup_by_id(coc.group)
          api.nvim_set_decoration_provider(coc_space, {})
          if source == 'coc' and menu_shown then pcall(vim.fn['coc#pum#close'], 'cancel') end
          for index = #undo, 1, -1 do undo[index]() end
          for window in pairs(hidden) do
            window.open, window.update = nil, nil
            -- cmp opens a visible one at its next change.
            pcall(window.close, window)
          end
          closed()
        end
        _G[key] = self
        """#
}
