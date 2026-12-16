/// A symbol from the language server, for Go to Symbol.
package struct Symbol: Equatable, Sendable {
    package let name: String
    /// The server's detail, such as a signature, often empty.
    package let detail: String
    /// LSP `SymbolKind`, 1 (File) to 26 (TypeParameter), 0 when unknown.
    package let kind: Int
    /// The enclosing symbol's name, empty at the top level.
    package let container: String
    /// Nesting depth in a document outline.
    package let depth: Int
    /// Relative to the working directory or home.
    package let path: String
    package let uri: String
    /// 0-based, in the server's position encoding.
    package let line: Int
    package let character: Int
    package let encoding: String

    package init(
        name: String, detail: String = "", kind: Int = 0, container: String = "", depth: Int = 0, path: String = "",
        uri: String = "", line: Int = 0, character: Int = 0, encoding: String = "utf-16"
    ) {
        self.name = name
        self.detail = detail
        self.kind = kind
        self.container = container
        self.depth = depth
        self.path = path
        self.uri = uri
        self.line = line
        self.character = character
        self.encoding = encoding
    }

    /// LSP's names for `SymbolKind`.
    package static let kindNames = [
        "Symbol", "File", "Module", "Namespace", "Package", "Class", "Method", "Property", "Field", "Constructor",
        "Enum", "Interface", "Function", "Variable", "Constant", "String", "Number", "Boolean", "Array", "Object",
        "Key", "Null", "Enum Member", "Struct", "Event", "Operator", "Type Parameter",
    ]

    package var kindName: String { Self.kindNames.indices.contains(kind) ? Self.kindNames[kind] : "Symbol" }
}

package struct SymbolResult: Equatable, Sendable {
    package var symbols: [Symbol] = []
    package var truncated = false
    /// Why there are no symbols: no server, or no answer in time.
    package var error = ""

    package init(symbols: [Symbol] = [], truncated: Bool = false, error: String = "") {
        self.symbols = symbols
        self.truncated = truncated
        self.error = error
    }
}

extension NeovimSession {
    /// The current buffer's outline, through `textDocument/documentSymbol`.
    package func documentSymbols(limit: Int = 5000) async throws -> SymbolResult {
        try await symbols("document", query: "", limit: limit)
    }

    /// Symbols across the project matching `query`, through `workspace/symbol`.
    package func workspaceSymbols(_ query: String, limit: Int = 500) async throws -> SymbolResult {
        try await symbols("workspace", query: query, limit: limit)
    }

    /// Jumps to a symbol with Neovim's own LSP location handling, recording
    /// the jump so `<C-o>` returns. Returns Neovim's error, or empty.
    package func jump(to symbol: Symbol) async throws -> String {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(Self.jumpToSymbol),
                .array([.string(symbol.uri), .int(symbol.line), .int(symbol.character), .string(symbol.encoding)]),
            ])
        if case .string(let error) = reply { return error }
        return ""
    }

    private func symbols(_ scope: String, query: String, limit: Int) async throws -> SymbolResult {
        let reply = try await rpc.call(
            "nvim_exec_lua", [.string(Self.symbolScript), .array([.string(scope), .string(query), .int(limit)])])
        guard case .map(let info) = reply else { throw NeovimError.malformed("symbols") }
        var result = SymbolResult()
        if case .string(let error)? = info["error"] { result.error = error }
        result.truncated = info["truncated"] == .bool(true)
        for item in (try? info["items"]?.elements()) ?? [] {
            guard case .map(let raw) = item else { continue }
            func text(_ key: String) -> String {
                if case .string(let value)? = raw[key] { return String(value.prefix(1000)) }
                return ""
            }
            func number(_ key: String) -> Int {
                if case .int(let value)? = raw[key] { return Int(clamping: value) }
                return 0
            }
            result.symbols.append(
                Symbol(
                    name: text("name"), detail: text("detail"), kind: number("kind"), container: text("container"),
                    depth: number("depth"), path: text("path"), uri: text("uri"), line: number("line"),
                    character: number("character"), encoding: text("encoding")))
        }
        return result
    }

    private static let symbolScript = #"""
        local scope, query, limit = ...
        local api = vim.api
        if api.nvim_win_get_config(0).relative ~= '' then pcall(vim.cmd, 'wincmd p') end
        local buffer = api.nvim_get_current_buf()
        local method = scope == 'document' and 'textDocument/documentSymbol' or 'workspace/symbol'
        local supported = false
        for _, client in ipairs((vim.lsp.get_clients or vim.lsp.get_active_clients)({ bufnr = buffer })) do
          local ok, yes = pcall(function() return client:supports_method(method) end)
          if not ok then ok, yes = pcall(client.supports_method, method) end
          if ok and yes then supported = true end
        end
        if not supported then
          return { error = 'No language server attached to this buffer offers '
            .. (scope == 'document' and 'document symbols' or 'workspace symbols') }
        end
        local params = scope == 'document' and { textDocument = vim.lsp.util.make_text_document_params(buffer) }
          or { query = query }
        local responses, failure = vim.lsp.buf_request_sync(buffer, method, params, 2000)
        if not responses then return { error = 'The language server did not answer: ' .. tostring(failure or 'timeout') } end
        local items, names = {}, {}
        local function path(uri)
          if not uri then return '' end
          if names[uri] == nil then
            local ok, name = pcall(vim.uri_to_fname, uri)
            names[uri] = ok and vim.fn.fnamemodify(name, ':~:.') or uri
          end
          return names[uri]
        end
        local truncated = false
        for client_id, response in pairs(responses) do
          local client = vim.lsp.get_client_by_id(client_id)
          local encoding = client and client.offset_encoding or 'utf-16'
          local function add(symbol, uri, range, container, depth)
            if #items >= limit then truncated = true return end
            local start = range and range.start or { line = 0, character = 0 }
            items[#items + 1] = {
              name = tostring(symbol.name or ''), detail = type(symbol.detail) == 'string' and symbol.detail or '',
              kind = tonumber(symbol.kind) or 0, container = container or '', depth = depth,
              uri = uri or '', path = path(uri), line = start.line or 0, character = start.character or 0,
              encoding = encoding,
            }
          end
          local function walk(symbols, container, depth, uri)
            for _, symbol in ipairs(symbols or {}) do
              if symbol.location then
                add(symbol, symbol.location.uri, symbol.location.range, symbol.containerName, 0)
              else
                add(symbol, uri, symbol.selectionRange or symbol.range, container, depth)
                walk(symbol.children, symbol.name, depth + 1, uri)
              end
            end
          end
          if type(response.result) == 'table' then
            walk(response.result, '', 0, params.textDocument and params.textDocument.uri)
          end
        end
        return { items = items, truncated = truncated }
        """#

    private static let jumpToSymbol = #"""
        local uri, line, character, encoding = ...
        local ok, err = pcall(function()
          if vim.api.nvim_win_get_config(0).relative ~= '' then vim.cmd('wincmd p') end
          vim.cmd("normal! m'")
          local position = { line = line, character = character }
          local location = { uri = uri, range = { start = position, ['end'] = position } }
          if vim.lsp.util.show_document then
            vim.lsp.util.show_document(location, encoding, { focus = true })
          else
            vim.lsp.util.jump_to_location(location, encoding)
          end
          vim.cmd('normal! zv')
        end)
        if ok then return '' end
        return (tostring(err):gsub('^.-:%d+: ', ''):gsub('^Vim%(%a+%):', ''))
        """#
}
