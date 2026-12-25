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
    /// The whole symbol's lines, 0-based, for finding the one at the cursor.
    package let firstLine: Int
    package let lastLine: Int

    package init(
        name: String, detail: String = "", kind: Int = 0, container: String = "", depth: Int = 0, path: String = "",
        uri: String = "", line: Int = 0, character: Int = 0, encoding: String = "utf-16", firstLine: Int? = nil,
        lastLine: Int? = nil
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
        self.firstLine = firstLine ?? line
        self.lastLine = max(lastLine ?? line, firstLine ?? line)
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
    /// With `markdown`, a Markdown file no server outlines gives its headings.
    package func documentSymbols(limit: Int = 5000, markdown: Bool = false) async throws -> SymbolResult {
        try await symbols("document", query: "", limit: limit, markdown: markdown)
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
                .string(Self.jumpToLocation),
                .array([.string(symbol.uri), .int(symbol.line), .int(symbol.character), .string(symbol.encoding)]),
            ])
        if case .string(let error) = reply { return error }
        return ""
    }

    private func symbols(_ scope: String, query: String, limit: Int, markdown: Bool = false) async throws
        -> SymbolResult
    {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(Self.symbolScript),
                .array([.string(scope), .string(query), .int(limit), .bool(markdown)]),
            ])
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
                    character: number("character"), encoding: text("encoding"), firstLine: number("first"),
                    lastLine: number("last")))
        }
        return result
    }

    private static let symbolScript = #"""
        local scope, query, limit, markdown = ...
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
        local kinds = { markdown = true, ['markdown.mdx'] = true, mdx = true, quarto = true, rmd = true, vimwiki = true }
        if not supported and markdown and scope == 'document' and kinds[vim.bo[buffer].filetype] then
          local lines = api.nvim_buf_get_lines(buffer, 0, -1, false)
          local uri, items, open, fence = vim.uri_from_bufnr(buffer), {}, {}, nil
          local path = vim.fn.fnamemodify(api.nvim_buf_get_name(buffer), ':~:.')
          local first = 1
          if lines[1] == '---' then  -- front matter
            for index = 2, #lines do
              if lines[index] == '---' or lines[index] == '...' then first = index + 1 break end
            end
          end
          local function close(level, line)
            while #open > 0 and open[#open].level >= level do table.remove(open).item.last = line end
          end
          local function add(level, title, index, column)
            if #items >= limit then return end
            close(level, index - 2)
            title = vim.trim(title)
            local container = open[#open]
            local item = { name = title ~= '' and title or '(empty heading)', detail = '', kind = 15,
              container = container and container.item.name or '', depth = #open, uri = uri, path = path,
              line = index - 1, character = column, encoding = 'utf-8', first = index - 1, last = #lines - 1 }
            items[#items + 1] = item
            open[#open + 1] = { level = level, item = item }
          end
          for index = first, #lines do
            local line = lines[index]
            local mark = line:match('^ ? ? ?(```+)[^`]*$') or line:match('^ ? ? ?(~~~+)')
            if fence then
              if mark and mark:sub(1, 1) == fence:sub(1, 1) and #mark >= #fence
                and line:match('^%s*[`~]+%s*$') then fence = nil end
            elseif mark then
              fence = mark
            else
              local marks, title = line:match('^ ? ? ?(#+)%s+(.*)$')
              if not marks then marks, title = line:match('^ ? ? ?(#+)%s*$'), '' end
              if marks and #marks <= 6 then
                add(#marks, (title:gsub('%s+#+%s*$', ''):gsub('^#+%s*$', '')), index, 0)
              else
                -- Setext: a paragraph line underlined with = or -.
                local under = line:match('^ ? ? ?(=+)%s*$') or line:match('^ ? ? ?(%-+)%s*$')
                local text = index > first and lines[index - 1] or ''
                if under and text:match('%S') and not text:match('^    ') and not text:match('^%s*[#>|]')
                  and not text:match('^%s*[-*+]%s') and not text:match('^%s*%d+[.)]%s')
                  and not text:match('^%s*[-=_*`~]+%s*$') then
                  add(under:sub(1, 1) == '=' and 1 or 2, text, index - 1, 0)
                end
              end
            end
          end
          return { items = items, truncated = #items >= limit }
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
          local function add(symbol, uri, range, container, depth, whole)
            if #items >= limit then truncated = true return end
            local start = range and range.start or { line = 0, character = 0 }
            whole = whole or range
            items[#items + 1] = {
              name = tostring(symbol.name or ''), detail = type(symbol.detail) == 'string' and symbol.detail or '',
              kind = tonumber(symbol.kind) or 0, container = container or '', depth = depth,
              uri = uri or '', path = path(uri), line = start.line or 0, character = start.character or 0,
              encoding = encoding,
              first = whole and whole.start and whole.start.line or start.line or 0,
              last = whole and whole['end'] and whole['end'].line or start.line or 0,
            }
          end
          local function walk(symbols, container, depth, uri)
            for _, symbol in ipairs(symbols or {}) do
              if symbol.location then
                add(symbol, symbol.location.uri, symbol.location.range, symbol.containerName, 0)
              else
                add(symbol, uri, symbol.selectionRange or symbol.range, container, depth, symbol.range)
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
}
