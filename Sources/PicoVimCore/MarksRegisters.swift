import Foundation

/// Neovim's marks and registers, for the Marks and Registers panel.
package struct MarksAndRegisters: Sendable, Equatable {
    package struct Mark: Sendable, Equatable {
        /// `a`, `A`, `'`, `.`, `^` and so on, without the quote.
        package let name: String
        package let line: Int
        package let column: Int
        /// Relative to the working directory or home; empty for the current buffer's local marks.
        package let path: String
        /// The marked line's text when its buffer is loaded.
        package let text: String
        /// Local to the current buffer (a–z and the special ones).
        package let local: Bool

        package init(name: String, line: Int, column: Int = 1, path: String = "", text: String = "", local: Bool) {
            self.name = name
            self.line = line
            self.column = column
            self.path = path
            self.text = text
            self.local = local
        }
    }

    package struct Register: Sendable, Equatable {
        package let name: String
        /// `v` characterwise, `V` linewise, or `^V` with a width blockwise.
        package let type: String
        /// At most 200 lines.
        package let lines: [String]

        package init(name: String, type: String = "v", lines: [String]) {
            self.name = name
            self.type = type
            self.lines = lines
        }

        package var linewise: Bool { type == "V" }
    }

    /// A place this buffer was changed, from the change list.
    package struct Change: Sendable, Equatable {
        /// Its place in the change list, from 1 at the oldest.
        package let index: Int
        package let line: Int
        package let text: String

        package init(index: Int, line: Int, text: String) {
            self.index = index
            self.line = line
            self.text = text
        }
    }

    package let marks: [Mark]
    package let registers: [Register]
    /// Newest first.
    package let changes: [Change]

    package init(marks: [Mark] = [], registers: [Register] = [], changes: [Change] = []) {
        self.marks = marks
        self.registers = registers
        self.changes = changes
    }

    init(_ value: Value) throws {
        guard case .map(let info) = value else { throw NeovimError.malformed("marks and registers") }
        func string(_ map: [String: Value], _ key: String) -> String {
            if case .string(let value)? = map[key] { value } else { "" }
        }
        func int(_ map: [String: Value], _ key: String) -> Int {
            if case .int(let value)? = map[key] { value } else { 0 }
        }
        var marks: [Mark] = []
        if case .array(let list)? = info["marks"] {
            for case .map(let mark) in list {
                marks.append(
                    Mark(
                        name: string(mark, "name"), line: int(mark, "line"), column: int(mark, "column"),
                        path: string(mark, "path"), text: string(mark, "text"), local: mark["local"] == .bool(true)))
            }
        }
        var registers: [Register] = []
        if case .array(let list)? = info["registers"] {
            for case .map(let register) in list {
                var lines: [String] = []
                if case .array(let values)? = register["lines"] {
                    lines = values.compactMap { if case .string(let line) = $0 { line } else { nil } }
                }
                registers.append(
                    Register(name: string(register, "name"), type: string(register, "type"), lines: lines))
            }
        }
        var changes: [Change] = []
        if case .array(let list)? = info["changes"] {
            for case .map(let change) in list {
                changes.append(
                    Change(index: int(change, "index"), line: int(change, "line"), text: string(change, "text")))
            }
        }
        self.init(marks: marks, registers: registers, changes: changes)
    }
}

extension NeovimSession {
    /// The current buffer's marks and the global ones, then every register
    /// that holds something, in `:registers` order.
    package func marksAndRegisters() async throws -> MarksAndRegisters {
        try MarksAndRegisters(
            try await rpc.call(
                "nvim_exec_lua",
                [
                    .string(
                        #"""
                        local api, fn = vim.api, vim.fn
                        -- The window being edited, not a float over it.
                        local window = api.nvim_get_current_win()
                        if api.nvim_win_get_config(window).relative ~= '' then
                          local previous = fn.win_getid(fn.winnr('#'))
                          if previous ~= 0 then window = previous end
                        end
                        local buffer = api.nvim_win_get_buf(window)
                        local function text(bufnr, line)
                          if bufnr == 0 or not api.nvim_buf_is_loaded(bufnr) then return '' end
                          local got = api.nvim_buf_get_lines(bufnr, line - 1, line, false)[1] or ''
                          return (got:gsub('^%s+', ''):sub(1, 300))
                        end
                        local marks = {}
                        for _, mark in ipairs(fn.getmarklist(buffer)) do
                          local name = mark.mark:sub(2)
                          marks[#marks + 1] = { name = name, line = mark.pos[2], column = mark.pos[3],
                                                text = text(buffer, mark.pos[2]), path = '', ['local'] = true }
                        end
                        for _, mark in ipairs(fn.getmarklist()) do
                          local name = mark.mark:sub(2)
                          -- 0–9 are shada history: kept, after the letters.
                          local bufnr = mark.pos[1]
                          local file = mark.file or (bufnr > 0 and api.nvim_buf_get_name(bufnr)) or ''
                          marks[#marks + 1] = { name = name, line = mark.pos[2], column = mark.pos[3],
                                                text = text(bufnr, mark.pos[2]), path = fn.fnamemodify(file, ':~:.'),
                                                ['local'] = false }
                        end
                        local registers = {}
                        local names = '"0123456789abcdefghijklmnopqrstuvwxyz-*+.:%#/'
                        for i = 1, #names do
                          local name = names:sub(i, i)
                          local ok, lines = pcall(fn.getreg, name, 1, true)
                          if ok and type(lines) == 'table' and #lines > 0 and not (#lines == 1 and lines[1] == '') then
                            local shown = {}
                            for j = 1, math.min(#lines, 200) do shown[j] = lines[j]:sub(1, 1000) end
                            registers[#registers + 1] = { name = name, type = fn.getregtype(name), lines = shown }
                          end
                        end
                        local changes = {}
                        local list = fn.getchangelist(buffer)[1] or {}
                        for i = #list, 1, -1 do
                          local line = math.min(list[i].lnum, api.nvim_buf_line_count(buffer))
                          if line > 0 then changes[#changes + 1] = { index = i, line = line, text = text(buffer, line) } end
                        end
                        return { marks = marks, registers = registers, changes = changes }
                        """#),
                    .array([]),
                ]))
    }

    /// Jumps to a mark as `` `x `` would, in the window being edited, so the
    /// jump list and 'shada' behave as usual. Neovim's error, or empty.
    package func jump(toMark name: String) async throws -> String {
        try await markCall("jump", name)
    }

    /// Puts a register after the cursor, as `"xp` would. Neovim's error, or empty.
    package func put(register name: String) async throws -> String {
        try await markCall("put", name)
    }

    /// Deletes a mark with `:delmarks`. Neovim's error, or empty.
    package func delete(mark name: String) async throws -> String {
        try await markCall("delete", name)
    }

    /// Goes to an entry of the change list with `g;` or `g,`, so those keys
    /// carry on from there. Neovim's error, or empty.
    package func jump(toChange index: Int) async throws -> String {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local index = ...
                    local api = vim.api
                    if api.nvim_win_get_config(0).relative ~= '' then vim.cmd('wincmd p') end
                    local list, position = unpack(vim.fn.getchangelist(api.nvim_get_current_buf()))
                    local entry = list[index]
                    if not entry then return 'That change is no longer listed' end
                    vim.cmd("normal! m'")
                    -- position is 0-based, and #list before any g;
                    local back = position - (index - 1)
                    local ok, err = pcall(function()
                      if back ~= 0 then vim.cmd('normal! ' .. math.abs(back) .. (back > 0 and 'g;' or 'g,')) end
                      local line = math.min(entry.lnum, api.nvim_buf_line_count(0))
                      api.nvim_win_set_cursor(0, { line, entry.col })
                      vim.cmd('normal! zv')
                    end)
                    return ok and '' or (tostring(err):gsub('^.-:%d+: ', ''):gsub('^Vim%(%a+%):', ''))
                    """),
                .array([.int(index)]),
            ])
        if case .string(let error) = reply { return error }
        return ""
    }

    private func markCall(_ action: String, _ name: String) async throws -> String {
        guard name.count == 1 else { return "Not a mark or register" }
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local action, name = ...
                    local api = vim.api
                    if api.nvim_win_get_config(0).relative ~= '' then vim.cmd('wincmd p') end
                    local ok, err = pcall(function()
                      if action == 'jump' then
                        vim.cmd('normal! `' .. name)
                        vim.cmd('normal! zv')
                      elseif action == 'put' then
                        vim.cmd('normal! "' .. name .. 'p')
                      else
                        vim.cmd('delmarks ' .. (name == '"' and '\\\\"' or name))
                      end
                    end)
                    if ok then return '' end
                    return (tostring(err):gsub('^.-:%d+: ', ''):gsub('^Vim%(%a+%):', ''))
                    """),
                .array([.string(action), .string(name)]),
            ])
        if case .string(let error) = reply { return error }
        return ""
    }
}
