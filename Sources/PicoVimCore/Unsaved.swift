import Foundation

/// A buffer that keeps Neovim from quitting: unsaved changes, or a terminal
/// whose program still runs.
package struct UnsavedBuffer: Sendable, Equatable {
    package let id: Int
    /// Its full name, empty when it has none yet.
    package let name: String
    package let running: Bool

    package init(id: Int, name: String, running: Bool = false) {
        self.id = id
        self.name = name
        self.running = running
    }
}

extension NeovimError {
    /// Whether Neovim refused to quit to protect unsaved work or a running
    /// job, rather than for a reason a forced quit would hide.
    package var protectsWork: Bool {
        guard case .rpc = self else { return false }
        return "\(self)".range(of: #"\bE(37|89|162|947|948):"#, options: .regularExpression) != nil
    }
}

extension NeovimSession {
    package func unsavedBuffers() async throws -> [UnsavedBuffer] {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    #"""
                    local found = {}
                    for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
                      local kind = vim.bo[buffer].buftype
                      local running = false
                      if kind == 'terminal' then
                        local ok, state = pcall(vim.fn.jobwait, { vim.bo[buffer].channel }, 0)
                        running = ok and state[1] == -1
                      end
                      local dirty = vim.bo[buffer].modified and (kind == '' or kind == 'acwrite')
                      if running or dirty then
                        local name = vim.api.nvim_buf_get_name(buffer)
                        if running then name = vim.fn.fnamemodify(name:match('//%d+:(.*)$') or name, ':t') end
                        found[#found + 1] = { id = buffer, name = name, running = running }
                      end
                    end
                    return found
                    """#), .array([]),
            ])
        guard case .array(let items) = reply else { return [] }
        return items.compactMap { item in
            guard case .map(let fields) = item, case .int(let id)? = fields["id"],
                case .string(let name)? = fields["name"], case .bool(let running)? = fields["running"]
            else { return nil }
            return UnsavedBuffer(id: id, name: name, running: running)
        }
    }

    /// Writes a buffer, to `path` when it has no name yet; the caller has
    /// asked before replacing a file there. Returns why it is still unsaved.
    package func save(_ buffer: UnsavedBuffer, to path: String = "") async throws -> String? {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    #"""
                    local buffer, path = ...
                    local ok, reason = pcall(vim.api.nvim_buf_call, buffer, function()
                      if path == '' then
                        vim.cmd('silent write')
                      else
                        vim.cmd('silent saveas! ' .. vim.fn.fnameescape(path))
                      end
                    end)
                    if not ok then
                      -- Still untitled, so the next try asks for a name again.
                      if path ~= '' then
                        pcall(vim.api.nvim_buf_call, buffer, function() vim.cmd('silent 0file') end)
                      end
                      reason = tostring(reason)
                      return reason:match('(E%d+:.*)$') or reason
                    end
                    return vim.bo[buffer].modified and 'It still has unsaved changes.' or ''
                    """#), .array([.int(buffer.id), .string(path)]),
            ])
        guard case .string(let reason) = reply, !reason.isEmpty else { return nil }
        return reason
    }
}
