import Foundation

/// What the find bar searches for, turned into a Vim pattern so Neovim does
/// the matching with its own engine, and `n` and `N` keep working after.
package struct FindQuery: Equatable, Sendable {
    package var text: String
    /// A Vim regular expression instead of literal text.
    package var regex: Bool
    /// Match case exactly. Off follows the user's 'ignorecase' and 'smartcase'.
    package var matchCase: Bool
    package var wholeWord: Bool

    package init(_ text: String, regex: Bool = false, matchCase: Bool = false, wholeWord: Bool = false) {
        self.text = text
        self.regex = regex
        self.matchCase = matchCase
        self.wholeWord = wholeWord
    }

    package var pattern: String {
        guard !text.isEmpty else { return "" }
        var body: String
        if regex {
            body = text
        } else {
            // Very nomagic: only a backslash is special, and a typed line
            // break matches an end of line.
            body = "\\V" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n")
        }
        if wholeWord { body = (regex ? "\\<\\(" : "\\<") + body + (regex ? "\\)\\>" : "\\>") }
        return (matchCase ? "\\C" : "") + body
    }
}

package enum FindAction: Equatable, Sendable {
    /// Incremental search from where the bar opened.
    case preview
    case next
    case previous
    /// Replaces the match at the cursor, then moves to the next one.
    case replace(String)
    /// One `:substitute` over the buffer, so a single `u` undoes it.
    case replaceAll(String)
}

package struct FindResult: Equatable, Sendable {
    /// 1-based index of the match at the cursor, 0 when outside a match.
    package var current = 0
    package var total = 0
    /// `searchcount()` gave up on a long buffer; `total` is a lower bound.
    package var incomplete = false
    /// Replacements made by Replace All.
    package var replaced = 0
    /// Neovim's error for an invalid pattern, empty otherwise.
    package var error = ""

    package init(current: Int = 0, total: Int = 0, incomplete: Bool = false, replaced: Int = 0, error: String = "") {
        self.current = current
        self.total = total
        self.incomplete = incomplete
        self.replaced = replaced
        self.error = error
    }

    /// "3 of 17", "No results" or "17+".
    package var label: String {
        if !error.isEmpty { return "Invalid pattern" }
        if total == 0 { return "No results" }
        let count = incomplete ? "\(total)+" : "\(total)"
        return current > 0 ? "\(current) of \(count)" : count + (total == 1 && !incomplete ? " result" : " results")
    }

    init(_ value: Value) {
        guard case .map(let info) = value else { return }
        func number(_ key: String) -> Int {
            if case .int(let value)? = info[key] { return max(0, value) }
            return 0
        }
        current = number("current")
        total = number("total")
        replaced = number("replaced")
        incomplete = info["incomplete"] == .bool(true)
        if case .string(let text)? = info["error"] { error = String(text.prefix(300)) }
    }
}

extension NeovimSession {
    /// Starts a find session: remembers the cursor for incremental search
    /// and returns the Visual selection's text, if Neovim is in Visual mode
    /// on one line, leaving Visual mode.
    package func beginFind() async throws -> String {
        let reply = try await rpc.call("nvim_exec_lua", [.string(Self.beginScript), .array([])])
        if case .string(let text) = reply { return text }
        return ""
    }

    package func find(_ query: FindQuery, _ action: FindAction) async throws -> FindResult {
        var replacement = ""
        var kind = "preview"
        switch action {
        case .preview: kind = "preview"
        case .next: kind = "next"
        case .previous: kind = "previous"
        case .replace(let text):
            kind = "replace"
            replacement = text
        case .replaceAll(let text):
            kind = "replace_all"
            replacement = text
        }
        return FindResult(
            try await rpc.call(
                "nvim_exec_lua",
                [
                    .string(Self.findScript),
                    .array([.string(query.pattern), .string(kind), .string(replacement), .bool(query.regex)]),
                ]))
    }

    /// Ends the find session: removes PicoVim's own highlight. `@/` and
    /// 'hlsearch' stay as a `/` search would leave them.
    package func endFind() async throws {
        try await rpc.call("nvim_exec_lua", [.string(Self.endScript), .array([])])
    }

    private static let beginScript = #"""
        local api = vim.api
        _G.__picovim_find = { origin = api.nvim_win_get_cursor(0), win = api.nvim_get_current_win() }
        local mode = api.nvim_get_mode().mode
        if mode == 'v' or mode == 'V' or mode == '\22' then
          local ok, lines = pcall(vim.fn.getregion, vim.fn.getpos('v'), vim.fn.getpos('.'), { type = mode })
          api.nvim_feedkeys(api.nvim_replace_termcodes('<Esc>', true, false, true), 'nx', false)
          _G.__picovim_find.origin = api.nvim_win_get_cursor(0)
          if ok and #lines == 1 then return lines[1]:sub(1, 1000) end
        end
        return ''
        """#

    private static let findScript = #"""
        local pattern, action, replacement, regex = ...
        local api, fn = vim.api, vim.fn
        local state = _G.__picovim_find or {}
        _G.__picovim_find = state
        local function clear()
          if state.match and state.match_win and api.nvim_win_is_valid(state.match_win) then
            pcall(fn.matchdelete, state.match, state.match_win)
          end
          state.match = nil
        end
        clear()
        if pattern == '' then
          if state.origin then pcall(api.nvim_win_set_cursor, 0, state.origin) end
          return { current = 0, total = 0 }
        end
        local ok_re, err = pcall(fn.matchstrpos, '', pattern)
        if ok_re then
          -- The same register a typed / sets, so n, N and :s// follow.
          pcall(fn.setreg, '/', pattern)
          pcall(fn.histadd, 'search', pattern)
        end
        local function count()
          local ok_count, c = pcall(fn.searchcount, { pattern = pattern, recompute = true, maxcount = 9999, timeout = 150 })
          if not ok_count or type(c) ~= 'table' then return { current = 0, total = 0 } end
          return { current = c.current or 0, total = c.total or 0, incomplete = (c.incomplete or 0) ~= 0 }
        end
        local replaced = 0
        local run, failure = pcall(function()
          if action == 'preview' then
            if state.origin then api.nvim_win_set_cursor(0, state.origin) end
            fn.search(pattern, 'c')
          elseif action == 'next' then
            fn.search(pattern, '')
          elseif action == 'previous' then
            fn.search(pattern, 'b')
          elseif action == 'replace' then
            local row, col = unpack(api.nvim_win_get_cursor(0))
            local found = fn.searchpos(pattern, 'cn')
            if found[1] == row and found[2] - 1 == col then
              local stop = fn.searchpos(pattern, 'cnez')
              -- searchpos gives the last character's first byte; include all of it.
              local tail = api.nvim_buf_get_lines(0, stop[1] - 1, stop[1], false)[1] or ''
              local stop_col = stop[2] - 1 + #fn.strcharpart(tail:sub(stop[2]), 0, 1)
              if stop[1] < row or (stop[1] == row and stop_col <= col) then stop = { row, col } stop_col = col end
              local text = api.nvim_buf_get_text(0, row - 1, col, stop[1] - 1, stop_col, {})
              local new = replacement
              if regex then new = fn.substitute(table.concat(text, '\n'), pattern, replacement, '') end
              local lines = vim.split(new, '\n', { plain = true })
              api.nvim_buf_set_text(0, row - 1, col, stop[1] - 1, stop_col, lines)
              -- Rest on the last inserted character, so the next search
              -- starts after the replacement.
              local last_row = row + #lines - 1
              local last_col = (#lines == 1 and col or 0) + #lines[#lines] - 1
              api.nvim_win_set_cursor(0, { last_row, math.max(last_col, #lines == 1 and col or 0) })
            end
            fn.search(pattern, '')
          elseif action == 'replace_all' then
            local before = count().total
            local flags = vim.o.gdefault and '' or 'g'
            local escaped = (pattern:gsub('/', '\\/'))
            if regex then
              vim.cmd(('keepjumps %%s/%s/%s/%se'):format(escaped, (replacement:gsub('/', '\\/')), flags))
            else
              -- An expression replacement inserts the text exactly as typed.
              vim.g.__picovim_replacement = replacement
              vim.cmd(('keepjumps %%s/%s/\\=g:__picovim_replacement/%se'):format(escaped, flags))
              vim.g.__picovim_replacement = nil
            end
            replaced = before
          end
          vim.cmd('normal! zv')
        end)
        local result = count()
        result.replaced = replaced
        if not ok_re or not run then
          result.error = tostring(not ok_re and err or failure):gsub('^.-:%d+: ', ''):gsub('^Vim%(%a+%):', '')
          return result
        end
        -- Highlight like a search does. With 'hlsearch' off, PicoVim adds its
        -- own match for this window until the bar closes.
        if vim.o.hlsearch then
          vim.v.hlsearch = 1
        else
          state.match_win = api.nvim_get_current_win()
          state.match = fn.matchadd('Search', pattern, 0)
        end
        return result
        """#

    private static let endScript = #"""
        local state = _G.__picovim_find
        if state and state.match and state.match_win and vim.api.nvim_win_is_valid(state.match_win) then
          pcall(vim.fn.matchdelete, state.match, state.match_win)
        end
        _G.__picovim_find = nil
        """#
}

extension NeovimSession {
    /// Which of `keys`, in Neovim notation such as `<D-p>`, the user mapped
    /// in Normal, Visual or Insert mode. PicoVim leaves those keys to Neovim.
    package func mappedKeys(_ keys: [String]) async throws -> Set<String> {
        let reply = try await rpc.call(
            "nvim_exec_lua", [.string(Self.mappedScript), .array([.array(keys.prefix(200).map { .string($0) })])])
        return Set(try reply.elements().compactMap { try? $0.text })
    }

    private static let mappedScript = #"""
        local keys = ...
        local mapped = {}
        for _, lhs in ipairs(keys) do
          for _, mode in ipairs({ 'n', 'x', 'i' }) do
            local ok, map = pcall(vim.fn.maparg, lhs, mode, false, true)
            if ok and type(map) == 'table' and next(map) ~= nil then
              table.insert(mapped, lhs)
              break
            end
          end
        end
        return mapped
        """#
}
