import Foundation

/// Harpoon's list of pinned files (either version), for the Harpoon panel. Harpoon keeps
/// the list; this only mirrors it, and every change goes through Harpoon.
package struct HarpoonList: Sendable, Equatable {
    package struct Entry: Sendable, Equatable {
        /// Harpoon's 1-based slot, which its own `list:select(n)` mappings use.
        package let slot: Int
        /// As Harpoon's `display` shows it.
        package let text: String
        /// Absolute, when the item names a file under Harpoon's root.
        package let path: String
        /// Where Harpoon will put the cursor, 1-based; 0 when it has none.
        package let line: Int

        package init(slot: Int, text: String, path: String = "", line: Int = 0) {
            self.slot = slot
            self.text = text
            self.path = path
            self.line = line
        }
    }

    /// False when Harpoon is not installed or could not load.
    package let loaded: Bool
    package let entries: [Entry]
    /// The slot holding the current buffer's file, if any.
    package let current: Int?

    package init(loaded: Bool = true, entries: [Entry] = [], current: Int? = nil) {
        self.loaded = loaded
        self.entries = entries
        self.current = current
    }

    init(_ value: Value) throws {
        guard case .map(let info) = value else { throw NeovimError.malformed("harpoon list") }
        var entries: [Entry] = []
        if case .array(let list)? = info["entries"] {
            for case .map(let item) in list {
                guard case .int(let slot)? = item["slot"], case .string(let text)? = item["text"] else { continue }
                var path = ""
                if case .string(let value)? = item["path"] { path = value }
                var line = 0
                if case .int(let value)? = item["line"] { line = value }
                entries.append(Entry(slot: slot, text: text, path: path, line: line))
            }
        }
        var current: Int?
        if case .int(let slot)? = info["current"] { current = slot }
        self.init(loaded: info["loaded"] == .bool(true), entries: entries, current: current)
    }
}

package enum HarpoonAction: Sendable, Equatable {
    /// `list:select(slot)`: opens the file through Harpoon's own `select`.
    case select(Int)
    /// `list:remove_at(slot)`, which leaves the slot empty as Harpoon does.
    case remove(Int)
    /// `list:add()`: the current buffer, as a typical `<leader>a` mapping does.
    case addCurrent
    /// The occupied slots in their new order, applied with Harpoon's
    /// `resolve_displayed`, as saving its own menu does.
    case reorder([Int])
}

extension NeovimSession {
    /// Harpoon 2's default list, or Harpoon 1's marks. Requiring `harpoon` lets a lazy loader set
    /// it up with the user's configuration first.
    package func harpoonList() async throws -> HarpoonList {
        try HarpoonList(
            try await rpc.call(
                "nvim_exec_lua",
                [
                    .string(
                        #"""
                        local api = vim.api
                        local ok, harpoon = pcall(require, 'harpoon')
                        if not ok or type(harpoon) ~= 'table' or type(harpoon.list) ~= 'function' then
                          -- Harpoon 1.
                          local found, marks = pcall(require, 'harpoon.mark')
                          if not ok or not found or type(marks.get_marked_file) ~= 'function' then
                            return { loaded = false }
                          end
                          local current = vim.fs.normalize(api.nvim_buf_get_name(0))
                          local entries, slot_of_current = {}, nil
                          for slot = 1, marks.get_length() do
                            local mark = marks.get_marked_file(slot)
                            local name = mark and mark.filename or ''
                            if name ~= '' and name ~= '(empty)' then
                              local path = vim.fs.normalize(vim.fn.fnamemodify(name, ':p'))
                              entries[#entries + 1] = { slot = slot, text = name, path = path, line = tonumber(mark.row) or 0 }
                              if path == current then slot_of_current = slot end
                            end
                          end
                          return { loaded = true, entries = entries, current = slot_of_current }
                        end
                        local list = harpoon:list()
                        local root = vim.uv.cwd()
                        if type(list.config.get_root_dir) == 'function' then
                          local found, dir = pcall(list.config.get_root_dir)
                          if found and type(dir) == 'string' then root = dir end
                        end
                        local current = vim.fs.normalize(api.nvim_buf_get_name(0))
                        local entries, slot_of_current = {}, nil
                        for slot = 1, list:length() do
                          local item = list.items[slot]
                          if item ~= nil and item.value ~= nil then
                            local value = tostring(item.value)
                            local shown_ok, shown = pcall(list.config.display, item)
                            local path = value
                            if value ~= '' and not value:match('^/') and not value:match('^%a[%w+.-]*://') then
                              path = vim.fs.normalize(root .. '/' .. value)
                            end
                            local line = type(item.context) == 'table' and tonumber(item.context.row) or 0
                            entries[#entries + 1] = {
                              slot = slot, text = shown_ok and tostring(shown) or value, path = path, line = line,
                            }
                            if current ~= '' and path == current then slot_of_current = slot end
                          end
                        end
                        return { loaded = true, entries = entries, current = slot_of_current }
                        """#),
                    .array([]),
                ]))
    }

    /// Runs `action` through Harpoon. Harpoon's error, or empty.
    @discardableResult
    package func harpoon(_ action: HarpoonAction) async throws -> String {
        let (name, argument): (String, Value) =
            switch action {
            case .select(let slot): ("select", .int(slot))
            case .remove(let slot): ("remove", .int(slot))
            case .addCurrent: ("add", .null)
            case .reorder(let slots): ("reorder", .array(slots.map { .int($0) }))
            }
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local action, argument = ...
                    local loaded, harpoon = pcall(require, 'harpoon')
                    if not loaded or type(harpoon) ~= 'table' then return 'Harpoon is not installed' end
                    local ok, err = pcall(function()
                      if type(harpoon.list) ~= 'function' then
                        local marks = require('harpoon.mark')
                        if action == 'select' then
                          require('harpoon.ui').nav_file(argument)
                        elseif action == 'remove' then
                          marks.rm_file(marks.get_marked_file(argument).filename)
                        elseif action == 'add' then
                          marks.add_file()
                        elseif action == 'reorder' then
                          marks.set_mark_list(vim.tbl_map(marks.get_marked_file, argument))
                        end
                        return
                      end
                      local list = harpoon:list()
                      if action == 'select' then
                        list:select(argument)
                      elseif action == 'remove' then
                        list:remove_at(argument)
                      elseif action == 'add' then
                        list:add()
                      elseif action == 'reorder' then
                        local shown, order = list:display(), {}
                        for index, slot in ipairs(argument) do order[index] = shown[slot] or '' end
                        list:resolve_displayed(order, #order)
                        local settings = harpoon.config and harpoon.config.settings or {}
                        if settings.sync_on_ui_close then harpoon:sync() end
                      end
                    end)
                    if ok then return '' end
                    return (tostring(err):gsub('^.-:%d+: ', ''))
                    """),
                .array([.string(name), argument]),
            ])
        if case .string(let error) = reply { return error }
        return ""
    }
}
