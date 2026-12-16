/// What the Outline sidebar hears from Neovim: the buffer's text or its
/// language server changed (ask for symbols again), or only the cursor moved.
package struct OutlineEvent: Equatable, Sendable {
    package let changed: Bool
    /// A buffer was written, so Git marks and the file list may be stale.
    package let wrote: Bool
    /// 0-based cursor line in the window being edited.
    package let line: Int
    package let buffer: Int

    package init(changed: Bool, wrote: Bool = false, line: Int, buffer: Int) {
        self.changed = changed
        self.wrote = wrote
        self.line = line
        self.buffer = buffer
    }

    init?(_ info: [String: Value]) {
        guard case .int(let line)? = info["line"], case .int(let buffer)? = info["buffer"] else { return nil }
        self.init(
            changed: info["changed"] == .bool(true), wrote: info["wrote"] == .bool(true), line: Int(clamping: line),
            buffer: Int(clamping: buffer))
    }
}

extension NeovimSession {
    /// Sends `picovim_outline` while `enabled`: once 400 ms after the text,
    /// the buffer or its language servers change, and once 120 ms after the
    /// cursor settles. Floats are ignored. Call with false to stop.
    package func watchOutline(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.outlineScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    /// Loaded buffers at `path` or under it (a folder) that have unsaved
    /// changes, as absolute names. The sidebar refuses to rename or trash
    /// them, so an edit is never lost.
    package func modifiedBuffers(under path: String) async throws -> [String] {
        let reply = try await rpc.call("nvim_exec_lua", [.string(Self.modifiedScript), .array([.string(path)])])
        return (try? reply.elements())?.compactMap { if case .string(let name) = $0 { name } else { nil } } ?? []
    }

    /// After a file or folder moved on disk, points every loaded buffer that
    /// was at the old place to the new one and reloads it, so it keeps its
    /// windows (and its undo history, within 'undoreload') and the next `:w`
    /// writes to the new name.
    /// Returns how many buffers followed.
    package func followMove(from old: String, to new: String) async throws -> Int {
        let reply = try await rpc.call(
            "nvim_exec_lua", [.string(Self.followScript), .array([.string(old), .string(new)])])
        if case .int(let count) = reply { return Int(clamping: count) }
        return 0
    }

    private static let underScript = #"""
        local function under(name, path)
          return name == path or name:sub(1, #path + 1) == path .. '/'
        end
        """#

    private static let modifiedScript =
        underScript + "\n" + #"""
            local path = ...
            local found = {}
            for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
              local name = vim.api.nvim_buf_get_name(buffer)
              if vim.api.nvim_buf_is_loaded(buffer) and vim.bo[buffer].modified and name ~= '' and under(name, path) then
                found[#found + 1] = name
              end
            end
            return found
            """#

    private static let followScript =
        underScript + "\n" + #"""
            local old, new = ...
            local count = 0
            for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
              local name = vim.api.nvim_buf_get_name(buffer)
              if name ~= '' and vim.bo[buffer].buftype == '' and under(name, old) then
                local target = new .. name:sub(#old + 1)
                vim.api.nvim_buf_call(buffer, function()
                  vim.cmd('silent keepalt file ' .. vim.fn.fnameescape(target))
                  -- :file leaves an empty unlisted buffer under the old name.
                  for _, left in ipairs(vim.api.nvim_list_bufs()) do
                    if left ~= buffer and vim.api.nvim_buf_get_name(left) == name
                      and not vim.api.nvim_buf_is_loaded(left) then
                      pcall(vim.api.nvim_buf_delete, left, {})
                    end
                  end
                  -- :file marks the buffer as not yet written to its new name;
                  -- reloading the unchanged text from there clears that.
                  if vim.api.nvim_buf_is_loaded(buffer) and not vim.bo.modified then vim.cmd('silent! edit') end
                end)
                count = count + 1
              end
            end
            return count
            """#

    private static let outlineScript = #"""
        local channel, enabled = ...
        local api = vim.api
        local group = api.nvim_create_augroup('PicoVimOutline' .. channel, { clear = true })
        -- A report already scheduled by an earlier call stays silent.
        local key = '__picovim_outline_' .. channel
        _G[key] = (_G[key] or 0) + 1
        local generation = _G[key]
        if not enabled then return end
        local timers = {}
        -- kind is 'changed', 'wrote' (also a change) or 'cursor'.
        local function send(kind)
          if _G[key] ~= generation or api.nvim_win_get_config(0).relative ~= '' then return end
          pcall(vim.rpcnotify, channel, 'picovim_outline', {
            changed = kind ~= 'cursor', wrote = kind == 'wrote',
            line = api.nvim_win_get_cursor(0)[1] - 1, buffer = api.nvim_get_current_buf(),
          })
        end
        -- One report per burst, on a timer per kind.
        local function later(kind, delay)
          if timers[kind] then return end
          timers[kind] = true
          vim.defer_fn(function()
            timers[kind] = nil
            send(kind)
          end, delay)
        end
        api.nvim_create_autocmd({ 'BufEnter', 'LspAttach', 'TextChanged', 'InsertLeave' }, {
          group = group, callback = function() later('changed', 400) end,
        })
        api.nvim_create_autocmd('BufWritePost', { group = group, callback = function() later('wrote', 100) end })
        api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI' }, {
          group = group, callback = function() later('cursor', 120) end,
        })
        send('changed')
        """#
}
