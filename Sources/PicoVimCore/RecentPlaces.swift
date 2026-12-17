import Foundation

/// Where you have been: files by last use and the window's jump list, for
/// the ⌃Tab switcher.
package struct RecentPlaces: Sendable, Equatable {
    package struct File: Sendable, Equatable {
        /// Relative to the working directory or home.
        package let path: String
        /// The buffer number when it is loaded or listed, else 0 (from v:oldfiles).
        package let buffer: Int
        package let modified: Bool

        package init(path: String, buffer: Int = 0, modified: Bool = false) {
            self.path = path
            self.buffer = buffer
            self.modified = modified
        }
    }

    package struct Jump: Sendable, Equatable {
        package let path: String
        package let line: Int
        package let text: String
        /// Steps from the current position: negative is back (`<C-o>`), positive forward.
        package let offset: Int

        package init(path: String, line: Int, text: String = "", offset: Int) {
            self.path = path
            self.line = line
            self.text = text
            self.offset = offset
        }
    }

    /// The current file first, then the most recently used.
    package let files: [File]
    /// Newest first; only entries away from the current position.
    package let jumps: [Jump]
    /// Neovim would rather keep the key: the user mapped it, or not in Normal mode.
    package let keyMapped: Bool

    package init(files: [File] = [], jumps: [Jump] = [], keyMapped: Bool = false) {
        self.files = files
        self.jumps = jumps
        self.keyMapped = keyMapped
    }

    init(_ value: Value) throws {
        guard case .map(let info) = value else { throw NeovimError.malformed("recent places") }
        func string(_ map: [String: Value], _ key: String) -> String {
            if case .string(let value)? = map[key] { value } else { "" }
        }
        func int(_ map: [String: Value], _ key: String) -> Int {
            if case .int(let value)? = map[key] { value } else { 0 }
        }
        var files: [File] = []
        if case .array(let list)? = info["files"] {
            for case .map(let file) in list {
                files.append(
                    File(
                        path: string(file, "path"), buffer: int(file, "buffer"),
                        modified: file["modified"] == .bool(true)))
            }
        }
        var jumps: [Jump] = []
        if case .array(let list)? = info["jumps"] {
            for case .map(let jump) in list {
                jumps.append(
                    Jump(
                        path: string(jump, "path"), line: int(jump, "line"), text: string(jump, "text"),
                        offset: int(jump, "offset")))
            }
        }
        self.init(files: files, jumps: jumps, keyMapped: info["mapped"] == .bool(true))
    }
}

extension NeovimSession {
    /// Files by last use (open buffers, then `v:oldfiles`, at most `limit`)
    /// and the current window's jump list. `key` is checked for a mapping in
    /// Normal mode, so the user's own wins.
    package func recentPlaces(key: String = "<C-Tab>", limit: Int = 30) async throws -> RecentPlaces {
        try RecentPlaces(
            try await rpc.call(
                "nvim_exec_lua",
                [
                    .string(
                        #"""
                        local key, limit = ...
                        local api, fn = vim.api, vim.fn
                        local mode = api.nvim_get_mode().mode
                        local mapped = mode ~= 'n' or fn.maparg(key, 'n') ~= ''
                        if mapped then return { mapped = true } end
                        local window = api.nvim_get_current_win()
                        local current = api.nvim_win_get_buf(window)
                        local files, seen = {}, {}
                        local buffers = {}
                        for _, info in ipairs(fn.getbufinfo({ buflisted = 1 })) do
                          if info.name ~= '' and vim.bo[info.bufnr].buftype == '' then buffers[#buffers + 1] = info end
                        end
                        table.sort(buffers, function(a, b)
                          if (a.bufnr == current) ~= (b.bufnr == current) then return a.bufnr == current end
                          return a.lastused > b.lastused
                        end)
                        for _, info in ipairs(buffers) do
                          local full = fn.fnamemodify(info.name, ':p')
                          seen[full] = true
                          files[#files + 1] = { path = fn.fnamemodify(info.name, ':~:.'), buffer = info.bufnr,
                                                modified = info.changed == 1 }
                        end
                        for _, name in ipairs(vim.v.oldfiles or {}) do
                          if #files >= limit then break end
                          local full = fn.fnamemodify(fn.expand(name), ':p')
                          if not seen[full] and fn.filereadable(full) == 1 then
                            seen[full] = true
                            files[#files + 1] = { path = fn.fnamemodify(full, ':~:.'), buffer = 0 }
                          end
                        end
                        local list, position = unpack(fn.getjumplist(window))
                        local jumps = {}
                        -- position is 0-based; it equals #list when at the newest end.
                        for i = #list, 1, -1 do
                          local entry = list[i]
                          local offset = (i - 1) - position
                          if offset ~= 0 and entry.bufnr > 0 and api.nvim_buf_is_valid(entry.bufnr) then
                            local name = api.nvim_buf_get_name(entry.bufnr)
                            local text = ''
                            if api.nvim_buf_is_loaded(entry.bufnr) then
                              text = (api.nvim_buf_get_lines(entry.bufnr, entry.lnum - 1, entry.lnum, false)[1] or '')
                                :gsub('^%s+', ''):sub(1, 300)
                            end
                            jumps[#jumps + 1] = { path = name == '' and '[No Name]' or fn.fnamemodify(name, ':~:.'),
                                                  line = entry.lnum, text = text, offset = offset }
                            if #jumps >= limit then break end
                          end
                        end
                        return { files = files, jumps = jumps, mapped = false }
                        """#),
                    .array([.string(key), .int(limit)]),
                ]))
    }

    /// Opens a recent file: its buffer when loaded, else `:edit`. Neovim's
    /// error, or empty.
    package func open(recent file: RecentPlaces.File) async throws -> String {
        try await placeCall("file", .string(file.path), .int(file.buffer))
    }

    /// Moves through the jump list as `N<C-o>` or `N<C-i>` would.
    package func jump(by offset: Int) async throws -> String {
        try await placeCall("jump", .string(""), .int(offset))
    }

    private func placeCall(_ action: String, _ path: Value, _ number: Value) async throws -> String {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local action, path, number = ...
                    local api = vim.api
                    if api.nvim_win_get_config(0).relative ~= '' then vim.cmd('wincmd p') end
                    local ok, err = pcall(function()
                      if action == 'file' then
                        if number > 0 and api.nvim_buf_is_valid(number) then
                          vim.cmd.buffer(number)
                        else
                          vim.cmd.edit(vim.fn.fnameescape(path))
                        end
                      elseif number < 0 then
                        vim.cmd('execute "normal! ' .. -number .. '\\\\<C-o>"')
                      elseif number > 0 then
                        vim.cmd('execute "normal! ' .. number .. '\\\\<C-i>"')
                      end
                    end)
                    if ok then return '' end
                    return (tostring(err):gsub('^.-:%d+: ', ''):gsub('^Vim%(%a+%):', ''))
                    """),
                .array([.string(action), path, number]),
            ])
        if case .string(let error) = reply { return error }
        return ""
    }
}
