/// A place in a file reported by a language server: a reference, a call
/// site or a definition, with the line's text for display.
package struct Reference: Equatable, Sendable {
    /// The display form, shared with Find in Files: relative path, 1-based
    /// line, 1-based byte column, the line's text and the byte range in it.
    package let match: WorkspaceSearch.Match
    package let uri: String
    /// 0-based, in the server's position encoding.
    package let line: Int
    package let character: Int
    package let encoding: String

    package init(match: WorkspaceSearch.Match, uri: String, line: Int, character: Int, encoding: String = "utf-16") {
        self.match = match
        self.uri = uri
        self.line = line
        self.character = character
        self.encoding = encoding
    }
}

package struct ReferenceResult: Equatable, Sendable {
    /// The word under the cursor when asked, for the panel's title.
    package var name = ""
    /// Grouped by file: the current file first, then by path and position.
    package var references: [Reference] = []
    package var truncated = false
    package var error = ""

    package init(name: String = "", references: [Reference] = [], truncated: Bool = false, error: String = "") {
        self.name = name
        self.references = references
        self.truncated = truncated
        self.error = error
    }
}

/// One function or method in a call hierarchy. Its server-side item stays in
/// Neovim under `id`, so expanding it sends the server back exactly what it
/// gave, including any `data` field.
package struct CallNode: Equatable, Sendable {
    package let id: Int
    package let name: String
    package let detail: String
    package let kind: Int
    /// Where the function is defined.
    package let definition: Reference
    /// Where the call happens: in the caller for incoming calls, in the
    /// function being expanded for outgoing ones. Nil for a root.
    package let site: Reference?
    /// How many times it calls, or is called, from the parent.
    package let calls: Int

    package init(
        id: Int, name: String, detail: String = "", kind: Int = 12, definition: Reference, site: Reference? = nil,
        calls: Int = 0
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.kind = kind
        self.definition = definition
        self.site = site
        self.calls = calls
    }

    package var kindName: String { Symbol.kindNames.indices.contains(kind) ? Symbol.kindNames[kind] : "Symbol" }
}

package struct CallResult: Equatable, Sendable {
    package var nodes: [CallNode] = []
    package var error = ""

    package init(nodes: [CallNode] = [], error: String = "") {
        self.nodes = nodes
        self.error = error
    }
}

package enum CallDirection: String, Sendable, CaseIterable {
    case incoming, outgoing
}

extension Reference {
    init?(_ value: Value) {
        guard case .map(let info) = value else { return nil }
        func text(_ key: String, _ limit: Int = 1000) -> String {
            if case .string(let value)? = info[key] { return String(value.prefix(limit)) }
            return ""
        }
        func number(_ key: String) -> Int {
            if case .int(let value)? = info[key] { return Int(clamping: value) }
            return 0
        }
        let line = text("text", 400)
        let bytes = line.utf8.count
        let start = min(max(0, number("from")), bytes)
        let end = min(max(start, number("to")), bytes)
        self.init(
            match: WorkspaceSearch.Match(
                path: text("path"), line: number("line") + 1, column: max(1, number("column")), text: line,
                range: start..<end),
            uri: text("uri"), line: number("line"), character: number("character"),
            encoding: text("encoding").isEmpty ? "utf-16" : text("encoding"))
    }
}

extension NeovimSession {
    /// Every use of the symbol under the cursor, through
    /// `textDocument/references` with the declaration included.
    package func references(limit: Int = 5000) async throws -> ReferenceResult {
        let reply = try await rpc.call(
            "nvim_exec_lua", [.string(Self.lspPrelude + "\n" + Self.referenceScript), .array([.int(limit)])])
        guard case .map(let info) = reply else { throw NeovimError.malformed("references") }
        var result = ReferenceResult()
        if case .string(let name)? = info["name"] { result.name = String(name.prefix(200)) }
        if case .string(let error)? = info["error"] { result.error = error }
        result.truncated = info["truncated"] == .bool(true)
        result.references = ((try? info["items"]?.elements()) ?? []).compactMap(Reference.init)
        return result
    }

    /// The functions at the cursor, through `textDocument/prepareCallHierarchy`.
    /// Starts a new hierarchy: ids from an earlier one are forgotten.
    package func prepareCalls() async throws -> CallResult {
        try await calls(.string(Self.lspPrelude + "\n" + Self.prepareScript), [])
    }

    /// The callers or callees of a node from the current hierarchy.
    package func calls(_ direction: CallDirection, of id: Int, limit: Int = 1000) async throws -> CallResult {
        try await calls(
            .string(Self.lspPrelude + "\n" + Self.expandScript), [.int(id), .string(direction.rawValue), .int(limit)])
    }

    /// Jumps to a reference with Neovim's own LSP handling, recording the
    /// jump so `<C-o>` returns. Returns Neovim's error, or empty.
    package func jump(to reference: Reference) async throws -> String {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(Self.jumpToLocation),
                .array([
                    .string(reference.uri), .int(reference.line), .int(reference.character),
                    .string(reference.encoding),
                ]),
            ])
        if case .string(let error) = reply { return error }
        return ""
    }

    private func calls(_ script: Value, _ arguments: [Value]) async throws -> CallResult {
        let reply = try await rpc.call("nvim_exec_lua", [script, .array(arguments)])
        guard case .map(let info) = reply else { throw NeovimError.malformed("call hierarchy") }
        var result = CallResult()
        if case .string(let error)? = info["error"] { result.error = error }
        for item in (try? info["items"]?.elements()) ?? [] {
            guard case .map(let raw) = item, case .int(let id)? = raw["id"],
                let definition = raw["definition"].flatMap(Reference.init)
            else { continue }
            func text(_ key: String) -> String {
                if case .string(let value)? = raw[key] { return String(value.prefix(500)) }
                return ""
            }
            var calls = 0
            if case .int(let count)? = raw["calls"] { calls = Int(clamping: count) }
            var kind = 0
            if case .int(let value)? = raw["kind"] { kind = Int(clamping: value) }
            result.nodes.append(
                CallNode(
                    id: Int(clamping: id), name: text("name"), detail: text("detail"), kind: kind,
                    definition: definition, site: raw["site"].flatMap(Reference.init), calls: calls))
        }
        return result
    }

    /// Shared helpers: ask each attached client that supports a method, in its
    /// own position encoding, and turn LSP locations into display entries.
    static let lspPrelude = #"""
        local api = vim.api
        local P = {}
        function P.editing_window()
          if api.nvim_win_get_config(0).relative ~= '' then pcall(vim.cmd, 'wincmd p') end
          return api.nvim_get_current_win()
        end
        function P.clients(buffer, method)
          local found = {}
          for _, client in ipairs((vim.lsp.get_clients or vim.lsp.get_active_clients)({ bufnr = buffer })) do
            local ok, yes = pcall(function() return client:supports_method(method, buffer) end)
            if not ok then ok, yes = pcall(client.supports_method, method) end
            if ok and yes then found[#found + 1] = client end
          end
          return found
        end
        function P.request(client, method, params, buffer)
          local ok, reply, err = pcall(function() return client:request_sync(method, params, 2000, buffer) end)
          if not ok then ok, reply, err = pcall(client.request_sync, method, params, 2000, buffer) end
          if not ok then return nil, tostring(reply) end
          if not reply then return nil, tostring(err or 'timeout') end
          if reply.err then return nil, tostring(reply.err.message or reply.err), reply.err.code end
          return reply.result
        end
        function P.byte(text, encoding, index)
          if encoding == 'utf-8' then return math.min(index, #text) end
          local ok, value = pcall(vim.str_byteindex, text, encoding, index, false)
          if ok and type(value) == 'number' then return value end
          ok, value = pcall(vim.str_byteindex, text, index, encoding == 'utf-16')
          if ok and type(value) == 'number' then return value end
          return math.min(index, #text)
        end
        local names, lines = {}, {}
        function P.path(uri)
          if names[uri] == nil then
            local ok, name = pcall(vim.uri_to_fname, uri)
            names[uri] = ok and vim.fn.fnamemodify(name, ':~:.') or uri
          end
          return names[uri]
        end
        -- Line text from the buffer when it is loaded, otherwise from disk,
        -- read once per file up to the last line asked for.
        function P.line(uri, line, deepest)
          local cached = lines[uri]
          if not cached then
            local buffer = vim.uri_to_bufnr(uri)
            if api.nvim_buf_is_loaded(buffer) then
              cached = { buffer = buffer }
            else
              local ok, name = pcall(vim.uri_to_fname, uri)
              local read = ok and vim.fn.filereadable(name) == 1 and vim.fn.readfile(name, '', (deepest or line) + 1) or {}
              cached = { text = read }
            end
            lines[uri] = cached
          end
          if cached.buffer then
            return api.nvim_buf_get_lines(cached.buffer, line, line + 1, false)[1] or ''
          end
          return cached.text[line + 1] or ''
        end
        function P.entry(uri, range, encoding, deepest)
          local start = range and range.start or { line = 0, character = 0 }
          local finish = range and range['end'] or start
          local text = P.line(uri, start.line or 0, deepest)
          local from = P.byte(text, encoding, start.character or 0)
          local to = (finish.line or 0) == (start.line or 0) and P.byte(text, encoding, finish.character or 0) or #text
          local column = from + 1
          -- Long lines keep a window around the match.
          if #text > 400 then
            local offset = math.max(0, from - 120)
            text = text:sub(offset + 1, offset + 400)
            from, to = from - offset, math.min(to - offset, #text)
          end
          return {
            uri = uri, path = P.path(uri), line = start.line or 0, character = start.character or 0,
            encoding = encoding, text = text, from = from, to = to, column = column,
          }
        end
        """#

    private static let referenceScript = #"""
        local limit = ...
        local window = P.editing_window()
        local buffer = api.nvim_win_get_buf(window)
        local name = vim.fn.expand('<cword>')
        local method = 'textDocument/references'
        local clients = P.clients(buffer, method)
        if #clients == 0 then
          return { name = name, error = 'No language server attached to this buffer finds references' }
        end
        local found, failure, seen = {}, nil, {}
        for _, client in ipairs(clients) do
          local params = vim.lsp.util.make_position_params(window, client.offset_encoding)
          params.context = { includeDeclaration = true }
          local result, err = P.request(client, method, params, buffer)
          if err then failure = err end
          for _, location in ipairs(result or {}) do
            local uri = location.uri or location.targetUri
            local range = location.range or location.targetSelectionRange
            local key = uri and range and (uri .. ':' .. range.start.line .. ':' .. range.start.character)
            if key and not seen[key] then
              seen[key] = true
              found[#found + 1] = { uri = uri, range = range, encoding = client.offset_encoding or 'utf-16' }
            end
          end
        end
        if #found == 0 and failure then return { name = name, error = 'The language server did not answer: ' .. failure } end
        local current = vim.uri_from_bufnr(buffer)
        local deepest = {}
        for _, f in ipairs(found) do deepest[f.uri] = math.max(deepest[f.uri] or 0, f.range.start.line) end
        table.sort(found, function(a, b)
          if a.uri ~= b.uri then
            if a.uri == current or b.uri == current then return a.uri == current end
            return P.path(a.uri) < P.path(b.uri)
          end
          if a.range.start.line ~= b.range.start.line then return a.range.start.line < b.range.start.line end
          return a.range.start.character < b.range.start.character
        end)
        local items, truncated = {}, false
        for _, f in ipairs(found) do
          if #items >= limit then truncated = true break end
          items[#items + 1] = P.entry(f.uri, f.range, f.encoding, deepest[f.uri])
        end
        return { name = name, items = items, truncated = truncated }
        """#

    private static let prepareScript = #"""
        local window = P.editing_window()
        local buffer = api.nvim_win_get_buf(window)
        local state = { items = {}, next = 0 }
        _G.__picovim_calls = state
        local method = 'textDocument/prepareCallHierarchy'
        local clients = P.clients(buffer, method)
        if #clients == 0 then return { error = 'No language server attached to this buffer offers a call hierarchy' } end
        local nodes, failure = {}, nil
        for _, client in ipairs(clients) do
          local params = vim.lsp.util.make_position_params(window, client.offset_encoding)
          local result, err = P.request(client, method, params, buffer)
          if err then failure = err end
          for _, item in ipairs(result or {}) do
            state.next = state.next + 1
            state.items[state.next] = { client = client.id, item = item }
            local encoding = client.offset_encoding or 'utf-16'
            nodes[#nodes + 1] = {
              id = state.next, name = item.name or '', detail = item.detail or '', kind = item.kind or 0,
              definition = P.entry(item.uri, item.selectionRange or item.range, encoding),
            }
          end
        end
        if #nodes == 0 then
          return { error = failure and ('The language server did not answer: ' .. failure) or 'No function or method at the cursor' }
        end
        return { items = nodes }
        """#

    private static let expandScript = #"""
        local id, direction, limit = ...
        local state = _G.__picovim_calls
        local entry = state and state.items[id]
        if not entry then return { error = 'This call hierarchy is out of date; open it again' } end
        local client = vim.lsp.get_client_by_id(entry.client)
        if not client then return { error = 'The language server has stopped' } end
        local method = direction == 'incoming' and 'callHierarchy/incomingCalls' or 'callHierarchy/outgoingCalls'
        local result, err, code = P.request(client, method, { item = entry.item }, vim.uri_to_bufnr(entry.item.uri))
        if code == -32601 then
          return { error = (client.name or 'The language server') .. ' does not list '
            .. (direction == 'incoming' and 'callers' or 'callees') }
        end
        if err then return { error = 'The language server did not answer: ' .. err } end
        local encoding = client.offset_encoding or 'utf-16'
        local nodes = {}
        for _, call in ipairs(result or {}) do
          if #nodes >= limit then break end
          local item = direction == 'incoming' and call.from or call.to
          if item then
            state.next = state.next + 1
            state.items[state.next] = { client = client.id, item = item }
            -- Call sites are in the caller: the new item for incoming calls,
            -- the item being expanded for outgoing ones.
            local ranges = call.fromRanges or {}
            local site_uri = direction == 'incoming' and item.uri or entry.item.uri
            nodes[#nodes + 1] = {
              id = state.next, name = item.name or '', detail = item.detail or '', kind = item.kind or 0,
              definition = P.entry(item.uri, item.selectionRange or item.range, encoding),
              site = ranges[1] and P.entry(site_uri, ranges[1], encoding) or nil,
              calls = #ranges,
            }
          end
        end
        return { items = nodes }
        """#

    static let jumpToLocation = #"""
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
