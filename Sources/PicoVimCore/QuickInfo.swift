/// What is known about the cursor's position: the diagnostics that cover it,
/// the language servers' hover and their signature help, for a native popover.
package struct QuickInfo: Equatable, Sendable {
    package struct Diagnostic: Equatable, Sendable {
        /// 1 error, 2 warning, 3 info, 4 hint, as in `vim.diagnostic.severity`.
        package let severity: Int
        package let message: String
        package let source: String
        package let code: String

        package init(severity: Int, message: String, source: String = "", code: String = "") {
            self.severity = severity
            self.message = message
            self.source = source
            self.code = code
        }
    }

    package var diagnostics: [Diagnostic] = []
    /// Markdown, one section per server that answered.
    package var hover = ""
    /// The active signature's label, with the active parameter's range in
    /// UTF-16 units of `signature` when the server named one.
    package var signature = ""
    package var activeParameter: Range<Int>?
    package var signatureDocumentation = ""
    /// A client that offers code actions is attached.
    package var codeActions = false

    package init(
        diagnostics: [Diagnostic] = [], hover: String = "", signature: String = "", activeParameter: Range<Int>? = nil,
        signatureDocumentation: String = "", codeActions: Bool = false
    ) {
        self.diagnostics = diagnostics
        self.hover = hover
        self.signature = signature
        self.activeParameter = activeParameter
        self.signatureDocumentation = signatureDocumentation
        self.codeActions = codeActions
    }

    package var isEmpty: Bool { diagnostics.isEmpty && hover.isEmpty && signature.isEmpty }

    init(_ value: Value) {
        guard case .map(let info) = value else { return }
        if case .array(let list)? = info["diagnostics"] {
            diagnostics = list.compactMap { item in
                guard case .map(let d) = item, case .string(let message)? = d["message"] else { return nil }
                var severity = 1
                var source = ""
                var code = ""
                if case .int(let number)? = d["severity"] { severity = number }
                if case .string(let text)? = d["source"] { source = text }
                if case .string(let text)? = d["code"] { code = text }
                return Diagnostic(severity: severity, message: message, source: source, code: code)
            }
        }
        if case .string(let text)? = info["hover"] { hover = text }
        if case .string(let text)? = info["signature"] { signature = text }
        if case .string(let text)? = info["signature_doc"] { signatureDocumentation = text }
        if case .array(let range)? = info["active"], range.count == 2, case .int(let start) = range[0],
            case .int(let end) = range[1], start >= 0, start <= end, end <= signature.utf16.count
        {
            activeParameter = start..<end
        }
        codeActions = info["code_actions"] == .bool(true)
    }
}

extension NeovimSession {
    /// Reads diagnostics under the cursor and asks every attached server
    /// for hover and signature help, waiting at most `timeout` ms for each.
    package func quickInfo(timeout: Int = 1500) async throws -> QuickInfo {
        QuickInfo(try await rpc.call("nvim_exec_lua", [.string(Self.quickInfoScript), .array([.int(timeout)])]))
    }

    private static let quickInfoScript = #"""
        local timeout = ...
        local buffer = vim.api.nvim_get_current_buf()
        local row, col = unpack(vim.api.nvim_win_get_cursor(0))
        row = row - 1
        local result = { diagnostics = {}, hover = '', signature = '', signature_doc = '', code_actions = false }
        local found = {}
        for _, d in ipairs(vim.diagnostic.get(buffer, { lnum = row })) do
          local last = d.end_lnum == row and d.end_col or math.huge
          if d.end_lnum and d.end_lnum > row then last = math.huge end
          -- An empty range, as some servers send, covers its own column.
          if col >= d.col and (col < last or (d.col == last and col == d.col)) then found[#found + 1] = d end
        end
        -- None at the cursor: the line's, as `vim.diagnostic.open_float` does.
        if #found == 0 then found = vim.diagnostic.get(buffer, { lnum = row }) end
        table.sort(found, function(a, b) return a.severity < b.severity end)
        for _, d in ipairs(found) do
          result.diagnostics[#result.diagnostics + 1] = {
            severity = d.severity or 1, message = tostring(d.message or ''):sub(1, 4000),
            source = tostring(d.source or ''), code = d.code ~= nil and tostring(d.code) or '',
          }
        end
        local get = vim.lsp.get_clients or vim.lsp.get_active_clients
        local clients = get({ bufnr = buffer })
        local function text(value)
          if type(value) == 'string' then return value end
          if type(value) == 'table' and value.value then return value.value end
          return ''
        end
        local hovers, signed = {}, false
        for _, client in ipairs(clients) do
          local caps = client.server_capabilities or {}
          if caps.codeActionProvider then result.code_actions = true end
          local params = vim.lsp.util.make_position_params(0, client.offset_encoding or 'utf-16')
          if caps.hoverProvider then
            local reply = client.request_sync and client:request_sync('textDocument/hover', params, timeout, buffer)
            local contents = reply and reply.result and reply.result.contents
            if contents then
              local lines = vim.lsp.util.convert_input_to_markdown_lines(contents)
              local joined = vim.trim(table.concat(lines, '\n'))
              if joined ~= '' then hovers[#hovers + 1] = joined end
            end
          end
          if caps.signatureHelpProvider and not signed then
            local reply = client:request_sync('textDocument/signatureHelp', params, timeout, buffer)
            local help = reply and reply.result
            local signature = help and help.signatures and help.signatures[(help.activeSignature or 0) + 1]
            if signature then
              signed = true
              result.signature = signature.label
              result.signature_doc = text(signature.documentation)
              local index = signature.activeParameter or help.activeParameter
              local parameter = index and signature.parameters and signature.parameters[index + 1]
              if parameter then
                local label = parameter.label
                local first, last
                if type(label) == 'table' then
                  first, last = label[1], label[2]
                else
                  local at = signature.label:find(label, 1, true)
                  if at then
                    first = vim.str_utfindex(signature.label:sub(1, at - 1), 'utf-16')
                    last = first + vim.str_utfindex(label, 'utf-16')
                  end
                end
                if first then result.active = { first, last } end
              end
            end
          end
        end
        result.hover = table.concat(hovers, '\n\n---\n\n')
        return result
        """#
}
