import Foundation

/// Neovim's own right-click menu (`PopUp`, see `:help popup-menu`) for one
/// click, as the native menu shows it. Neovim's defaults, the user's own
/// `:amenu PopUp.…` items and plugins' items all come through, and choosing
/// one runs it with `:emenu`, so Neovim stays in charge of what each does.
package struct ContextMenu: Sendable, Equatable {
    package struct Item: Sendable, Equatable {
        /// The menu's own name, for `:emenu`; separators start and end with `-`.
        package let name: String
        package let enabled: Bool
        package var isSeparator: Bool { name.hasPrefix("-") && name.hasSuffix("-") }
        /// The name without its `&` accelerator marker.
        package var title: String {
            var result = ""
            var escaped = false
            for character in name {
                if character == "&" && !escaped {
                    escaped = true
                    continue
                }
                result.append(character)
                escaped = false
            }
            return result
        }

        package init(name: String, enabled: Bool) {
            self.name = name
            self.enabled = enabled
        }
    }

    /// The mode the menu was read for: n, v, i (or another `:menu` mode).
    package let mode: String
    package let items: [Item]
    /// The misspelled word under the click and Neovim's suggestions for it.
    package let misspelled: String
    package let suggestions: [String]
    /// Whether a language server is attached to the clicked buffer.
    package let language: Bool

    package init(
        mode: String, items: [Item], misspelled: String = "", suggestions: [String] = [], language: Bool = false
    ) {
        self.mode = mode
        self.items = items
        self.misspelled = misspelled
        self.suggestions = suggestions
        self.language = language
    }

    init?(_ value: Value) throws {
        guard case .map(let info) = value else { return nil }
        if case .string? = info["defer"] { return nil }
        let mode = (try? info["mode"]?.text) ?? "n"
        var items: [Item] = []
        if case .array(let list)? = info["items"] {
            for entry in list {
                guard case .array(let pair) = entry, pair.count == 2, case .string(let name) = pair[0] else { continue }
                items.append(Item(name: name, enabled: pair[1] == .bool(true)))
            }
        }
        var suggestions: [String] = []
        if case .array(let list)? = info["suggestions"] {
            suggestions = list.compactMap { if case .string(let text) = $0 { text } else { nil } }
        }
        self.init(
            mode: mode, items: items, misspelled: (try? info["misspelled"]?.text) ?? "", suggestions: suggestions,
            language: info["language"] == .bool(true))
    }
}

package enum ContextChoice: Sendable, Equatable {
    /// A `PopUp` item, by its menu name.
    case item(String)
    /// Replace the misspelled word with suggestion `index` (from 0).
    case suggestion(Int)
    /// Add the word to the spell file (`zg`), or ignore it this session (`zG`).
    case learn, ignore
    /// The menu closed with nothing chosen: a Visual selection comes back.
    case cancel
}

extension NeovimSession {
    /// Prepares the menu for a right-click at a grid cell, as Neovim would:
    /// with 'mousemodel' "popup_setpos" the cursor moves there first (unless
    /// the click is inside the Visual selection), then `MenuPopup` runs so
    /// Neovim and plugins can enable or hide items. Nil when the click should
    /// go to Neovim instead: 'mousemodel' "extend", a `<RightMouse>` mapping,
    /// or a click outside any window's text.
    package func contextMenu(row: Int, column: Int) async throws -> ContextMenu? {
        let reply = try await rpc.call(
            "nvim_exec_lua", [.string(Self.contextMenuScript), .array([.int(row), .int(column)])])
        return try ContextMenu(reply)
    }

    /// Runs a choice from the menu `menu` returned.
    package func runContext(_ choice: ContextChoice, in menu: ContextMenu) async throws {
        let argument: Value
        switch choice {
        case .item(let name): argument = .array([.string("item"), .string(name)])
        case .suggestion(let index): argument = .array([.string("suggestion"), .int(index + 1)])
        case .learn: argument = .array([.string("learn")])
        case .ignore: argument = .array([.string("ignore")])
        case .cancel: argument = .array([.string("cancel")])
        }
        _ = try await rpc.call(
            "nvim_exec_lua", [.string(Self.contextRunScript), .array([argument, .string(menu.mode)])])
    }

    private static let contextMenuScript = #"""
        local row, column = ...
        local api, fn = vim.api, vim.fn
        local mode = fn.mode()
        local visual = mode == 'v' or mode == 'V' or mode == '\22'
        local menu_mode = visual and 'v' or ((mode == 'i' or mode == 'R') and 'i' or 'n')
        if not vim.o.mousemodel:find('popup') then return { defer = 'mousemodel' } end
        if fn.maparg('<RightMouse>', menu_mode) ~= '' or fn.maparg('<RightRelease>', menu_mode) ~= '' then
          return { defer = 'mapping' }
        end

        -- The window under the cell: the topmost float, else the split.
        local found, found_z = nil, -1
        for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
          local info = fn.getwininfo(win)[1]
          local config = api.nvim_win_get_config(win)
          local z = config.relative ~= '' and (config.zindex or 50) or 0
          local top = info.winrow - 1
          if row >= top and row < top + info.winbar + info.height and column >= info.wincol - 1
            and column < info.wincol - 1 + info.width and z > found_z and config.focusable ~= false then
            found, found_z = info, z
          end
        end
        if not found then return { defer = 'outside' } end
        local win = found.winid

        -- The buffer position of the cell, through Neovim's own screen layout
        -- so folds, wrapping and concealed text count.
        local text_row = row + 1 - found.winbar
        local line = nil
        local first = found.topline
        for lnum = found.topline, found.botline do
          local pos = fn.screenpos(win, lnum, 1)
          if pos.row ~= 0 and pos.row <= text_row then line, first = lnum, pos.row end
        end
        local position = nil
        if line then
          local width = math.max(1, found.width - found.textoff)
          local offset = math.max(0, column + 1 - found.wincol - found.textoff)
          local vcol = (text_row - first) * width + offset + 1
          if not vim.wo[win].wrap then vcol = offset + 1 + found.leftcol end
          local byte = fn.virtcol2col(win, line, vcol)
          position = { line, math.max(0, byte - 1) }
        end

        -- Keep the Visual selection when the click is inside it; Neovim does.
        local inside = false
        if visual and position and win == api.nvim_get_current_win() then
          local a, b = fn.getpos('v'), fn.getpos('.')
          local s, e = math.min(a[2], b[2]), math.max(a[2], b[2])
          inside = position[1] >= s and position[1] <= e
          if inside and mode == 'v' and s == e then
            local c1, c2 = math.min(a[3], b[3]), math.max(a[3], b[3])
            inside = position[2] + 1 >= c1 and position[2] + 1 <= c2
          end
        end
        if visual then
          -- Leave Visual mode while the menu is open; '< and '> keep the
          -- selection, and choosing an item selects it again.
          -- Typed, not :normal, so Neovim records the selection as a key would.
          api.nvim_feedkeys(api.nvim_replace_termcodes('<Esc>', true, false, true), 'nx', false)
          if not inside then menu_mode = 'n' end
        end
        if vim.o.mousemodel == 'popup_setpos' and position and not inside then
          api.nvim_set_current_win(win)
          pcall(api.nvim_win_set_cursor, win, position)
        end

        pcall(api.nvim_exec_autocmds, 'MenuPopup', { pattern = menu_mode, modeline = false })
        local items = {}
        local ok, menus = pcall(fn.menu_get, 'PopUp', menu_mode == 'v' and 'v' or menu_mode)
        if ok and menus[1] then
          for _, item in ipairs(menus[1].submenus or {}) do
            local mapping = item.mappings and item.mappings[menu_mode == 'v' and 'v' or menu_mode]
            local separator = item.name:match('^%-.*%-$') ~= nil
            if item.hidden ~= 1 and (separator or mapping) then
              items[#items + 1] = { item.name, separator or (mapping and mapping.enabled == 1) or false }
            end
          end
        end
        -- Drop leading, trailing and doubled separators left by hidden items.
        local tidy = {}
        for _, item in ipairs(items) do
          local separator = item[1]:match('^%-.*%-$') ~= nil
          local last = tidy[#tidy]
          if not (separator and (not last or last[1]:match('^%-.*%-$'))) then tidy[#tidy + 1] = item end
        end
        while tidy[#tidy] and tidy[#tidy][1]:match('^%-.*%-$') do tidy[#tidy] = nil end

        local misspelled, suggestions = '', {}
        if vim.wo[win].spell and position then
          local word = fn.expand('<cword>')
          local bad = word ~= '' and fn.spellbadword(word)[1] or ''
          if bad ~= '' then misspelled, suggestions = bad, fn.spellsuggest(bad, 6) end
        end
        local language = #vim.lsp.get_clients({ bufnr = api.nvim_win_get_buf(win) }) > 0
        return { mode = menu_mode, items = tidy, misspelled = misspelled, suggestions = suggestions,
                 language = language }
        """#

    private static let contextRunScript = #"""
        local choice, mode = ...
        local fn = vim.fn
        local kind = choice[1]
        if kind == 'item' then
          local name = choice[2]:gsub('([%. \\])', '\\%1')
          if mode == 'v' then
            -- :emenu takes no range here; it runs the Visual item while Visual is active.
            vim.api.nvim_feedkeys('gv', 'nx', false)
            vim.cmd('emenu PopUp.' .. name)
          elseif mode == 'i' then
            -- :emenu runs Normal mode items; insert ones go through their keys.
            local menu = fn.menu_get('PopUp.' .. choice[2]:gsub('%.', '\\.'), 'i')[1]
            local mapping = menu and menu.mappings and menu.mappings.i
            if mapping then
              local keys = vim.api.nvim_replace_termcodes(mapping.rhs, true, true, true)
              vim.api.nvim_feedkeys(keys, mapping.noremap == 1 and 'n' or 'm', false)
            end
          else
            vim.cmd('emenu PopUp.' .. name)
          end
        elseif kind == 'suggestion' then
          vim.cmd('normal! ' .. choice[2] .. 'z=')
        elseif kind == 'learn' then
          vim.cmd('normal! zg')
        elseif kind == 'ignore' then
          vim.cmd('normal! zG')
        elseif kind == 'cancel' and mode == 'v' then
          vim.api.nvim_feedkeys('gv', 'nx', false)
        end
        """#
}
