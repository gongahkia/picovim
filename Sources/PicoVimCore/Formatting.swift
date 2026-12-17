import Foundation

extension NeovimSession {
    /// Formats the current buffer the way the user set up: conform.nvim when
    /// it is loaded (falling back to the language server as conform does),
    /// otherwise an attached language server that formats. Returns what
    /// formatted it, or throws with the reason nothing could.
    package func formatDocument() async throws -> String {
        let reply = try await rpc.call("nvim_exec_lua", [.string(Self.formatScript), .array([])])
        guard case .array(let pair) = reply, pair.count == 2, case .string(let message) = pair[1] else {
            throw NeovimError.malformed("unexpected format reply")
        }
        guard pair[0] == .bool(true) else { throw NeovimError.incompatible(message) }
        return message
    }

    private static let formatScript = #"""
        local api = vim.api
        local buffer = api.nvim_get_current_buf()
        if not vim.bo[buffer].modifiable then return { false, 'This buffer cannot be changed' } end
        local view = vim.fn.winsaveview()
        local conform = package.loaded.conform
        if conform then
          local ok, result = pcall(conform.format, { bufnr = buffer, async = false, timeout_ms = 5000,
                                                     lsp_format = 'fallback' })
          vim.fn.winrestview(view)
          if not ok then return { false, 'conform.nvim: ' .. tostring(result) } end
          if result == false then return { false, 'conform.nvim found no formatter for this file' } end
          return { true, 'conform.nvim' }
        end
        local clients = vim.lsp.get_clients({ bufnr = buffer, method = 'textDocument/formatting' })
        if #clients > 0 then
          local ok, problem = pcall(vim.lsp.buf.format, { bufnr = buffer, async = false, timeout_ms = 5000 })
          vim.fn.winrestview(view)
          if not ok then return { false, tostring(problem) } end
          return { true, clients[1].name }
        end
        return { false, 'No formatter for this file: attach a language server that formats, or set up conform.nvim' }
        """#
}
