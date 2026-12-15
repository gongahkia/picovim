import Foundation

/// What the running Neovim offers the command palette: its user commands
/// (plugins included), normal-mode mappings and where its configuration lives.
package struct PaletteCatalog: Sendable, Equatable {
    package struct Entry: Sendable, Equatable {
        package enum Kind: String, Sendable { case command, mapping }
        package let kind: Kind
        /// A command name, or a mapping's left-hand side in Neovim notation.
        package let name: String
        /// The description, empty when there is none.
        package let detail: String
        /// What it runs: a command's replacement text or a mapping's keys.
        package let definition: String
    }

    package var entries: [Entry] = []
    /// `stdpath('config')`.
    package var configDirectory = ""
    /// `$MYVIMRC`, empty without a user configuration.
    package var configFile = ""
    /// Neovim 0.12's built-in `vim.pack` package manager is available.
    package var hasPack = false

    package init() {}

    init(_ value: Value) throws {
        guard case .map(let info) = value else { throw NeovimError.malformed("palette catalog") }
        configDirectory = try info["config"]?.text ?? ""
        configFile = try info["vimrc"]?.text ?? ""
        hasPack = info["pack"] == .bool(true)
        for item in try info["entries"]?.elements() ?? [] {
            let fields = try item.elements(4)
            guard let kind = Entry.Kind(rawValue: try fields[0].text) else { continue }
            entries.append(
                Entry(
                    kind: kind, name: try fields[1].text, detail: try fields[2].text, definition: try fields[3].text))
            if entries.count >= 4000 { break }
        }
    }
}

extension NeovimSession {
    package func paletteCatalog() async throws -> PaletteCatalog {
        try PaletteCatalog(try await rpc.call("nvim_exec_lua", [.string(Self.catalogScript), .array([])]))
    }

    private static let catalogScript = #"""
        local api = vim.api
        local entries, seen = {}, {}
        local function add(kind, name, detail, definition)
          local key = kind .. '\0' .. name
          if seen[key] or #entries >= 4000 then return end
          seen[key] = true
          table.insert(entries, {kind, name, detail or '', definition or ''})
        end
        for _, list in ipairs({api.nvim_get_commands({builtin=false}),
                               api.nvim_buf_get_commands(0, {builtin=false})}) do
          for name, info in pairs(list) do add('command', name, '', info.definition) end
        end
        for _, list in ipairs({api.nvim_buf_get_keymap(0, 'n'), api.nvim_get_keymap('n')}) do
          for _, map in ipairs(list) do
            local lhs = vim.fn.keytrans(map.lhs or '')
            -- <Plug> and script-local mappings are building blocks, not actions.
            if lhs ~= '' and not lhs:find('^<Plug>') and not lhs:find('<SNR>') then
              local rhs = (map.rhs and map.rhs ~= '') and map.rhs or 'Lua function'
              add('mapping', lhs, map.desc or '', rhs)
            end
          end
        end
        return {
          entries = entries,
          config = vim.fn.stdpath('config'),
          vimrc = vim.env.MYVIMRC or '',
          pack = type(vim.pack) == 'table' and type(vim.pack.update) == 'function',
        }
        """#

    /// Neovim's own command-line completion for `line`, as whole lines.
    package func completeCommandLine(_ line: String) async throws -> [String] {
        guard !line.contains("\0"), line.utf8.count <= 4096 else { return [] }
        let value = try await rpc.call("nvim_exec_lua", [.string(Self.completionScript), .array([.string(line)])])
        return try value.elements().prefix(200).map { try $0.text }
    }

    private static let completionScript = #"""
        local line = ...
        local ok, items = pcall(vim.fn.getcompletion, line, 'cmdline')
        if not ok then return {} end
        local head = line:match('^(.-)%S*$') or ''
        local out = {}
        for i = 1, math.min(#items, 200) do out[i] = head .. items[i] end
        return out
        """#

    /// Runs an Ex command or a normal-mode mapping as if typed, after the
    /// current request returns. Errors appear in Neovim, not as alerts.
    package func runPalette(command: String) async throws {
        try await runPalette("command", command)
    }

    package func runPalette(mapping: String) async throws {
        try await runPalette("mapping", mapping)
    }

    private func runPalette(_ kind: String, _ text: String) async throws {
        guard !text.isEmpty, !text.contains("\0"), text.utf8.count <= 4096 else {
            throw NeovimError.incompatible("Command is empty or too long")
        }
        try await rpc.call("nvim_exec_lua", [.string(Self.runScript), .array([.string(kind), .string(text)])])
    }

    private static let runScript = #"""
        local kind, text = ...
        local api = vim.api
        assert(vim.fn.getcmdtype() == '', 'Leave the command line first')
        vim.schedule(function()
          if kind == 'command' then
            local ok, err = pcall(vim.cmd, text)
            if not ok then
              -- One short line, so a mistyped command never waits for Enter.
              local message = tostring(err):match('Vim%(%a*%):(E%d+:.*)$')
                or tostring(err):match('Vim:(E%d+:.*)$') or tostring(err)
              message = message:gsub('\n.*', '')
              local width = math.max(20, vim.o.columns - 12)
              if #message > width then message = message:sub(1, width - 1) .. '…' end
              api.nvim_echo({{message, 'ErrorMsg'}}, true, {})
            end
          else
            -- Normal mode first, then the mapping with remapping on.
            local keys = api.nvim_replace_termcodes('<C-\\><C-N>' .. text, true, true, true)
            api.nvim_feedkeys(keys, 'm', false)
          end
        end)
        """#
}
