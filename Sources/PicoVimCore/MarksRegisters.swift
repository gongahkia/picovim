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

    package let marks: [Mark]
    package let registers: [Register]

    package init(marks: [Mark] = [], registers: [Register] = []) {
        self.marks = marks
        self.registers = registers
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
        self.init(marks: marks, registers: registers)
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
                        return { marks = marks, registers = registers }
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
