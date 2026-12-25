/// The part of a completion menu that shows: nvim-cmp's, or Neovim's own
/// (`<C-n>`, `<C-x><C-o>`, `vim.lsp.completion`). Rows and columns are grid
/// cells, 0-based.
package struct CompletionMenu: Equatable, Sendable {
    package enum Source: Sendable { case cmp, neovim }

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
    package let total: Int
    /// The first visible item, and the selected one if any, counted from 0
    /// over all items.
    package let first: Int
    package let selected: Int?
    package let items: [Item]

    package init(
        source: Source, row: Int, column: Int, total: Int, first: Int = 0, selected: Int? = nil, items: [Item]
    ) {
        self.source = source
        self.row = row
        self.column = column
        self.total = total
        self.first = first
        self.selected = selected
        self.items = items
    }

    init?(cmp info: [String: Value]) {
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
            source: .cmp, row: row, column: column, total: total, first: first - 1,
            selected: selected > 0 ? selected - 1 : nil, items: items)
    }

    /// Neovim's own menu, scrolled as little as possible from `first` to
    /// show its selection.
    package init?(_ popup: NeovimPopup, row: Int, column: Int, first: Int = 0) {
        let total = popup.items.count
        guard total > 0 else { return nil }
        let rows = min(Self.rows, total)
        var first = first
        let selected = popup.items.indices.contains(popup.selected) ? popup.selected : nil
        if let selected { first = min(max(first, selected - rows + 1), selected) }
        first = max(0, min(first, total - rows))
        self.init(
            source: .neovim, row: row, column: column, total: total, first: first, selected: selected,
            items: popup.items[first..<(first + rows)].map {
                Item(label: $0.word, kind: Self.kind(named: $0.kind), detail: $0.menu)
            })
    }

    /// The same items with `index` selected, if it is among them.
    package func selecting(_ index: Int?) -> CompletionMenu {
        CompletionMenu(
            source: source, row: row, column: column, total: total, first: first,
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
    /// Scroll the documentation by this many lines, as a cmp mapping asked.
    case scrollDocumentation(Int)

    init?(_ info: [String: Value]) {
        switch info["event"] {
        case .string("menu"):
            guard let menu = CompletionMenu(cmp: info) else { return nil }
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
    /// While `enabled`, nvim-cmp's menu and documentation windows open hidden
    /// and `picovim_completion` carries what they hold. cmp still finds, sorts
    /// and inserts, and every cmp mapping works. Its command-line menu stays
    /// its own. If cmp is not loaded yet, this waits for it.
    ///
    /// It relies on cmp internals (`cmp.view.custom_entries_view`'s `open`,
    /// `close` and `_select`, `cmp.view.docs_view`'s `open`, `close` and
    /// `scroll`), checked by `CompletionTests`. If they change, cmp draws its
    /// own menu.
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

    /// Shows other items of cmp's menu without changing its selection.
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
        local function in_buffer() return api.nvim_get_mode().mode:sub(1, 1) ~= 'c' end

        -- The window opens, and stays, hidden: cmp can still use it, and
        -- Neovim never draws it or its scrollbar.
        local hidden = {}
        local function hide(window)
          if hidden[window] then return end
          hidden[window] = true
          local open, update = window.open, window.update
          window.open = function(win, style)
            (style or win.style).hide = in_buffer()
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
          menu_shown = true
          notify({ event = 'menu', row = cursor[1] - 1, column = math.max(0, cursor[2] - vim.fn.strdisplaywidth(written)),
            total = total, first = top, selected = selected, items = items })
        end

        local stop_entries = when_loaded('cmp.view.custom_entries_view', function(entries)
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
            top = menu:is_direction_top_down() and 1 or #menu.entries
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
        end)

        local stop_docs = when_loaded('cmp.view.docs_view', function(docs)
          local open, close, scroll = docs.open, docs.close, docs.scroll
          if not (open and close and scroll) then return end
          docs.open = function(panel, entry, ...)
            hide(panel.window)
            open(panel, entry, ...)
            if not (entry and in_buffer()) then return end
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

        function self.choose(index)
          if not (menu_shown and view and view:visible() and view.entries[index]) then return end
          view:_select(index, { behavior = 'select', active = true })
          require('cmp').confirm({ select = true })
        end
        function self.scroll(rows)
          if not (menu_shown and view) then return end
          top = top + rows
          send(false)
        end
        function self.stop()
          stop_entries()
          stop_docs()
          for _, restore in ipairs(undo) do restore() end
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
