/// Neovim's language server clients, as the Language Servers panel lists them.
package struct LanguageServerList: Equatable, Sendable {
    package struct Client: Equatable, Sendable {
        package let id: Int
        package let name: String
        package let root: String
        /// The files of the buffers it is attached to.
        package let buffers: [String]
        /// Attached to the current buffer.
        package let current: Bool
        package let initialized: Bool
        package let stopped: Bool
        /// Short names, such as "hover" or "rename", in a fixed order.
        package let capabilities: [String]
        package let command: String
        package let version: String

        package init(
            id: Int, name: String, root: String = "", buffers: [String] = [], current: Bool = false,
            initialized: Bool = true, stopped: Bool = false, capabilities: [String] = [], command: String = "",
            version: String = ""
        ) {
            self.id = id
            self.name = name
            self.root = root
            self.buffers = buffers
            self.current = current
            self.initialized = initialized
            self.stopped = stopped
            self.capabilities = capabilities
            self.command = command
            self.version = version
        }

        package var status: String { stopped ? "Stopped" : initialized ? "Running" : "Starting" }
    }

    package var clients: [Client] = []
    /// Neovim's LSP log file.
    package var log = ""

    package init(clients: [Client] = [], log: String = "") {
        self.clients = clients
        self.log = log
    }

    init(_ value: Value) {
        guard case .map(let info) = value else { return }
        if case .string(let text)? = info["log"] { log = text }
        guard case .array(let list)? = info["clients"] else { return }
        func strings(_ value: Value?) -> [String] {
            guard case .array(let items)? = value else { return [] }
            return items.compactMap { if case .string(let text) = $0 { text } else { nil } }
        }
        clients = list.compactMap { item in
            guard case .map(let c) = item, case .int(let id)? = c["id"], case .string(let name)? = c["name"] else {
                return nil
            }
            func text(_ key: String) -> String {
                if case .string(let value)? = c[key] { return value }
                return ""
            }
            return Client(
                id: id, name: name, root: text("root"), buffers: strings(c["buffers"]),
                current: c["current"] == .bool(true),
                initialized: c["initialized"] == .bool(true), stopped: c["stopped"] == .bool(true),
                capabilities: strings(c["capabilities"]), command: text("command"), version: text("version"))
        }
    }
}

package enum LanguageServerAction: Sendable, Equatable {
    case restart(Int)
    case stop(Int)
    /// Opens Neovim's LSP log read-only in a split.
    case openLog
}

extension NeovimSession {
    package func languageServers() async throws -> LanguageServerList {
        LanguageServerList(try await rpc.call("nvim_exec_lua", [.string(Self.listScript), .array([])]))
    }

    /// Runs an action through Neovim's LSP client; its error, or empty.
    package func languageServer(_ action: LanguageServerAction) async throws -> String {
        let (name, id): (String, Int) =
            switch action {
            case .restart(let id): ("restart", id)
            case .stop(let id): ("stop", id)
            case .openLog: ("log", 0)
            }
        let reply = try await rpc.call(
            "nvim_exec_lua", [.string(Self.actionScript), .array([.string(name), .int(id)])])
        if case .string(let error) = reply { return error }
        return ""
    }

    private static let listScript = #"""
        local get = vim.lsp.get_clients or vim.lsp.get_active_clients
        -- get_log_path is deprecated from Neovim 0.12; log.get_filename is not.
        local log = vim.lsp.log and vim.lsp.log.get_filename and vim.lsp.log.get_filename() or vim.lsp.get_log_path()
        local current = vim.api.nvim_get_current_buf()
        local names = {
          'hover', 'completion', 'signatureHelp', 'definition', 'references', 'rename', 'codeAction',
          'documentFormatting', 'documentSymbol', 'workspaceSymbol', 'callHierarchy', 'inlayHint',
          'semanticTokens', 'foldingRange', 'diagnostic',
        }
        local out = {}
        for _, client in ipairs(get()) do
          local buffers = {}
          for buffer in pairs(client.attached_buffers or {}) do
            if vim.api.nvim_buf_is_valid(buffer) then
              local name = vim.api.nvim_buf_get_name(buffer)
              buffers[#buffers + 1] = name ~= '' and name or ('[No Name ' .. buffer .. ']')
            end
          end
          table.sort(buffers)
          local caps, server = {}, client.server_capabilities or {}
          for _, name in ipairs(names) do
            if server[name .. 'Provider'] then caps[#caps + 1] = name end
          end
          local ok, stopped = pcall(function() return client:is_stopped() end)
          local cmd = client.config and client.config.cmd
          out[#out + 1] = {
            id = client.id, name = client.name or '', root = client.root_dir or '',
            buffers = buffers, current = vim.lsp.buf_is_attached(current, client.id),
            initialized = client.initialized == true, stopped = ok and stopped == true,
            capabilities = caps, command = type(cmd) == 'table' and table.concat(cmd, ' ') or '',
            version = client.server_info and client.server_info.version or '',
          }
        end
        table.sort(out, function(a, b)
          if a.current ~= b.current then return a.current end
          return a.id < b.id
        end)
        return { clients = out, log = log }
        """#

    private static let actionScript = #"""
        local name, id = ...
        if name == 'log' then
          local path = vim.lsp.log and vim.lsp.log.get_filename and vim.lsp.log.get_filename() or vim.lsp.get_log_path()
          local ok, err = pcall(vim.cmd, 'sview ' .. vim.fn.fnameescape(path))
          return ok and '' or tostring(err)
        end
        local client = vim.lsp.get_client_by_id(id)
        if not client then return 'That language server has already stopped' end
        local buffers = vim.tbl_keys(client.attached_buffers or {})
        local config = client.config
        local ok, err = pcall(function() client:stop() end)
        if not ok then return tostring(err) end
        if name == 'stop' then return '' end
        -- Restart: wait for the old one to exit, then start it again for the
        -- same buffers with the same configuration, as :LspRestart does.
        vim.wait(3000, function()
          local stopped, value = pcall(function() return client:is_stopped() end)
          return stopped and value
        end, 20)
        for _, buffer in ipairs(buffers) do
          if vim.api.nvim_buf_is_valid(buffer) then
            local started, problem = pcall(vim.lsp.start, config, { bufnr = buffer })
            if not started then return tostring(problem) end
          end
        end
        return ''
        """#
}
