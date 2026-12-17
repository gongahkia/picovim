import Foundation

/// Every word Neovim's spell checker flags in a buffer, for the Spelling panel.
package struct SpellingReport: Sendable, Equatable {
    package struct Misspelling: Sendable, Equatable {
        package let word: String
        /// 1-based line and byte column.
        package let line: Int
        package let column: Int
        /// `bad`, `rare`, `local` or `caps`, as `spellbadword()` says.
        package let kind: String
        /// The line's text, trimmed, for context.
        package let context: String

        package init(word: String, line: Int, column: Int, kind: String = "bad", context: String = "") {
            self.word = word
            self.line = line
            self.column = column
            self.kind = kind
            self.context = context
        }
    }

    package let buffer: Int
    package let name: String
    package let language: String
    package let misspellings: [Misspelling]
    /// The scan stopped at its limit.
    package let truncated: Bool
    /// 'spell' was off in the window, so this is what it would flag.
    package let spellOff: Bool

    package static let limit = 1000

    package init(
        buffer: Int, name: String = "", language: String = "en", misspellings: [Misspelling] = [],
        truncated: Bool = false, spellOff: Bool = false
    ) {
        self.buffer = buffer
        self.name = name
        self.language = language
        self.misspellings = misspellings
        self.truncated = truncated
        self.spellOff = spellOff
    }

    init(_ value: Value) throws {
        guard case .map(let info) = value, case .int(let buffer)? = info["buffer"] else {
            throw NeovimError.malformed("spelling report")
        }
        func string(_ map: [String: Value], _ key: String) -> String {
            if case .string(let value)? = map[key] { value } else { "" }
        }
        func int(_ map: [String: Value], _ key: String) -> Int {
            if case .int(let value)? = map[key] { value } else { 0 }
        }
        var found: [Misspelling] = []
        if case .array(let list)? = info["words"] {
            for case .map(let word) in list {
                found.append(
                    Misspelling(
                        word: string(word, "word"), line: int(word, "line"), column: int(word, "column"),
                        kind: string(word, "kind"), context: string(word, "context")))
            }
        }
        self.init(
            buffer: buffer, name: string(info, "name"), language: string(info, "language"), misspellings: found,
            truncated: info["truncated"] == .bool(true), spellOff: info["off"] == .bool(true))
    }
}

package enum SpellingChoice: Sendable, Equatable {
    /// Replaces the word with this text, one undoable change.
    case change(String)
    /// `:spellgood`: adds the word to the user's spell file, as `zg`.
    case learn
    /// `:spellgood!`: accepts it until Neovim quits, as `zG`.
    case ignore
}

extension NeovimSession {
    /// Walks the current buffer with `spellbadword()`, line by line, using the
    /// window's 'spelllang'. Works with 'spell' off too.
    package func spellingReport() async throws -> SpellingReport {
        try SpellingReport(
            try await rpc.call(
                "nvim_exec_lua",
                [
                    .string(
                        #"""
                        local limit = ...
                        local api, fn = vim.api, vim.fn
                        local window = api.nvim_get_current_win()
                        if api.nvim_win_get_config(window).relative ~= '' then
                          local previous = fn.win_getid(fn.winnr('#'))
                          if previous ~= 0 then window = previous end
                        end
                        local buffer = api.nvim_win_get_buf(window)
                        local words, truncated = {}, false
                        local off = not vim.wo[window].spell
                        api.nvim_win_call(window, function()
                          local saved = vim.wo.spell
                          vim.wo.spell = true
                          local ok, err = pcall(function()
                            local lines = api.nvim_buf_get_lines(buffer, 0, -1, false)
                            for number, line in ipairs(lines) do
                              local offset = 0
                              while offset < #line do
                                local rest = line:sub(offset + 1)
                                local found = fn.spellbadword(rest)
                                local word, kind = found[1], found[2]
                                if word == '' then break end
                                local start = rest:find(word, 1, true)
                                if not start then break end
                                if #words >= limit then truncated = true break end
                                words[#words + 1] = { word = word, line = number, column = offset + start, kind = kind,
                                                      context = (line:gsub('^%s+', '')):sub(1, 300) }
                                offset = offset + start + #word - 1
                              end
                              if truncated then break end
                            end
                          end)
                          vim.wo.spell = saved
                          if not ok then error(err) end
                        end)
                        return { buffer = buffer, name = fn.fnamemodify(api.nvim_buf_get_name(buffer), ':t'),
                                 language = vim.bo[buffer].spelllang,
                                 words = words, truncated = truncated, off = off }
                        """#),
                    .array([.int(SpellingReport.limit)]),
                ]))
    }

    /// Spelling suggestions for `word`, best first, from `spellsuggest()`.
    package func spellingSuggestions(_ word: String, limit: Int = 12) async throws -> [String] {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local word, limit = ...
                    local saved = vim.wo.spell
                    vim.wo.spell = true
                    local ok, result = pcall(vim.fn.spellsuggest, word, limit)
                    vim.wo.spell = saved
                    return ok and result or {}
                    """),
                .array([.string(word), .int(limit)]),
            ])
        guard case .array(let list) = reply else { return [] }
        return list.compactMap { if case .string(let text) = $0 { text } else { nil } }
    }

    /// Moves the window showing `buffer` to the word, so it can be seen.
    package func reveal(_ misspelling: SpellingReport.Misspelling, in buffer: Int) async throws {
        try await spellCall("reveal", misspelling, buffer, .null)
    }

    /// Changes, learns or ignores a word. Neovim's error, or empty; a change
    /// is refused if the text there is no longer the word.
    package func apply(_ choice: SpellingChoice, to misspelling: SpellingReport.Misspelling, in buffer: Int)
        async throws -> String
    {
        switch choice {
        case .change(let text): try await spellCall("change", misspelling, buffer, .string(text))
        case .learn: try await spellCall("learn", misspelling, buffer, .null)
        case .ignore: try await spellCall("ignore", misspelling, buffer, .null)
        }
    }

    @discardableResult
    private func spellCall(
        _ action: String, _ misspelling: SpellingReport.Misspelling, _ buffer: Int, _ argument: Value
    ) async throws -> String {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local action, buffer, line, column, word, text = ...
                    local api = vim.api
                    if not api.nvim_buf_is_valid(buffer) then return 'The buffer was closed' end
                    local ok, err = pcall(function()
                      if action == 'learn' or action == 'ignore' then
                        vim.cmd((action == 'learn' and 'spellgood ' or 'spellgood! ') .. vim.fn.fnameescape(word))
                        return
                      end
                      local current = api.nvim_buf_get_lines(buffer, line - 1, line, false)[1] or ''
                      if current:sub(column, column + #word - 1) ~= word then error('The text there has changed') end
                      if action == 'change' then
                        api.nvim_buf_set_text(buffer, line - 1, column - 1, line - 1, column - 1 + #word, { text })
                      end
                      for _, window in ipairs(vim.fn.win_findbuf(buffer)) do
                        api.nvim_win_set_cursor(window, { line, column - 1 })
                        api.nvim_win_call(window, function() vim.cmd('normal! zv') end)
                        break
                      end
                    end)
                    if ok then return '' end
                    return (tostring(err):gsub('^.-:%d+: ', ''):gsub('^Vim%(%a+%):', ''))
                    """),
                .array([
                    .string(action), .int(buffer), .int(misspelling.line), .int(misspelling.column),
                    .string(misspelling.word), argument,
                ]),
            ])
        if case .string(let error) = reply { return error }
        return ""
    }
}
