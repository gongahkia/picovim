import Foundation

/// Diagnostic totals across loaded buffers, sent when diagnostics change.
package struct ProblemCounts: Equatable, Sendable {
    package var errors = 0
    package var warnings = 0
    package var infos = 0
    package var hints = 0

    package init(errors: Int = 0, warnings: Int = 0, infos: Int = 0, hints: Int = 0) {
        self.errors = errors
        self.warnings = warnings
        self.infos = infos
        self.hints = hints
    }

    package var total: Int { errors + warnings + infos + hints }
}

/// One diagnostic from `vim.diagnostic`, or one entry of the quickfix or
/// location list.
package struct Problem: Equatable, Sendable {
    package enum Kind: String, Sendable { case diagnostic, quickfix, location, todo, trouble }
    /// `vim.diagnostic.severity`; quickfix entries map E, W, I and N, and
    /// anything else, such as a `:grep` match, has no severity.
    package enum Severity: Int, Sendable, Comparable, CaseIterable {
        case error = 1
        case warning
        case info
        case hint
        case none

        package static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    package let kind: Kind
    package let buffer: Int
    /// Relative to the working directory or home, empty for an unnamed buffer.
    package let path: String
    package let line: Int
    package let column: Int
    package let severity: Severity
    package let message: String
    /// The reporting tool, such as `lua_ls` or `eslint`, or the quickfix title.
    package let source: String
    package let code: String
    /// The 1-based quickfix or location list index, 0 for diagnostics.
    package let index: Int

    package init(
        kind: Kind = .diagnostic, buffer: Int, path: String, line: Int, column: Int = 1,
        severity: Severity = .error, message: String, source: String = "", code: String = "", index: Int = 0
    ) {
        self.kind = kind
        self.buffer = buffer
        self.path = path
        self.line = line
        self.column = column
        self.severity = severity
        self.message = message
        self.source = source
        self.code = code
        self.index = index
    }

    package var id: String {
        switch kind {
        case .quickfix: "q\(index)"
        case .location: "l\(index)"
        case .todo: "t\(path):\(line):\(column)"
        case .trouble: "r\(index):\(path):\(line):\(column):\(message)"
        case .diagnostic: "d\(buffer):\(line):\(column):\(severity.rawValue):\(message)"
        }
    }
}

package struct ProblemSnapshot: Equatable, Sendable {
    package var diagnostics: [Problem] = []
    package var quickfix: [Problem] = []
    package var quickfixTitle = ""
    /// The location list of the window being edited.
    package var location: [Problem] = []
    package var locationTitle = ""
    /// TODO comments across the project, found by the app, not Neovim.
    package var todos: [Problem] = []
    /// The search for them has not finished.
    package var todosPending = false
    /// trouble.nvim's modes, sorted; empty when Trouble is not loaded.
    package var troubleModes: [String] = []
    /// The items of `troubleMode`, as Trouble's own view would list them.
    package var trouble: [Problem] = []
    package var troubleMode = ""
    /// The current buffer's path, for the "This File" scope.
    package var currentPath = ""
    /// More items existed than the snapshot carries.
    package var truncated = false

    package init(
        diagnostics: [Problem] = [], quickfix: [Problem] = [], quickfixTitle: String = "", currentPath: String = "",
        location: [Problem] = [], locationTitle: String = "", truncated: Bool = false
    ) {
        self.diagnostics = diagnostics
        self.quickfix = quickfix
        self.quickfixTitle = quickfixTitle
        self.currentPath = currentPath
        self.location = location
        self.locationTitle = locationTitle
        self.truncated = truncated
    }

    package static let limit = 5000

    init(_ value: Value) throws {
        guard case .map(let info) = value else { throw NeovimError.malformed("problem snapshot") }
        func problems(_ key: String, _ kind: Problem.Kind) throws -> [Problem] {
            try (info[key]?.elements() ?? []).prefix(Self.limit).compactMap { item in
                guard case .map(let p) = item else { return nil }
                func number(_ key: String) -> Int {
                    if case .int(let value)? = p[key] { return value }
                    return 0
                }
                func text(_ key: String, _ limit: Int = 400) -> String {
                    if case .string(let value)? = p[key] { return String(value.prefix(limit)) }
                    return ""
                }
                return Problem(
                    kind: kind, buffer: number("buffer"), path: text("path", 1000), line: max(1, number("line")),
                    column: max(1, number("column")), severity: Problem.Severity(rawValue: number("severity")) ?? .none,
                    message: text("message", 2000), source: text("source"), code: text("code"), index: number("index"))
            }
        }
        diagnostics = try problems("diagnostics", .diagnostic)
        quickfix = try problems("quickfix", .quickfix)
        quickfixTitle = try info["quickfix_title"]?.text ?? ""
        location = try problems("location", .location)
        locationTitle = try info["location_title"]?.text ?? ""
        currentPath = try info["current"]?.text ?? ""
        truncated = info["truncated"] == .bool(true)
    }
}

extension ProblemCounts {
    init?(_ arguments: [Value]) {
        guard arguments.count == 1, case .map(let info) = arguments[0] else { return nil }
        func number(_ key: String) -> Int {
            if case .int(let value)? = info[key] { return max(0, value) }
            return 0
        }
        self.init(
            errors: number("errors"), warnings: number("warnings"), infos: number("infos"), hints: number("hints"))
    }
}

extension NeovimSession {
    /// Every diagnostic in loaded buffers and the quickfix list.
    package func problemSnapshot() async throws -> ProblemSnapshot {
        try ProblemSnapshot(
            try await rpc.call("nvim_exec_lua", [.string(Self.problemScript), .array([.int(ProblemSnapshot.limit)])]))
    }

    /// Moves the current window to a problem, as `:cc` or a jump would, and
    /// returns Neovim's error, or an empty string.
    package func jump(to problem: Problem) async throws -> String {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(Self.jumpScript),
                .array([
                    .string(problem.kind.rawValue), .int(problem.buffer), .int(problem.line), .int(problem.column),
                    .int(problem.index), .string(problem.path),
                ]),
            ])
        if case .string(let error) = reply { return error }
        return ""
    }

    /// Sends `picovim_problems` with diagnostic totals, at most every 150 ms,
    /// while `enabled`. Call again with false to stop.
    package func watchProblems(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.watchScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    private static let problemScript = #"""
        local limit = ...
        local api = vim.api
        local names = {}
        local function path(buffer)
          if names[buffer] == nil then
            local name = api.nvim_buf_is_valid(buffer) and api.nvim_buf_get_name(buffer) or ''
            names[buffer] = name == '' and '' or vim.fn.fnamemodify(name, ':~:.')
          end
          return names[buffer]
        end
        local diagnostics, truncated = {}, false
        for _, d in ipairs(vim.diagnostic.get(nil)) do
          if #diagnostics >= limit then truncated = true break end
          table.insert(diagnostics, {
            buffer = d.bufnr, path = path(d.bufnr), line = (d.lnum or 0) + 1, column = (d.col or 0) + 1,
            severity = d.severity or 1, message = tostring(d.message or ''):sub(1, 2000),
            source = d.source and tostring(d.source) or '', code = d.code and tostring(d.code) or '',
          })
        end
        local kinds = { E = 1, W = 2, I = 3, N = 4, H = 4 }
        local function entries(list)
          local result = {}
          for index, item in ipairs(list.items or {}) do
            if #result >= limit then truncated = true break end
            if item.valid == 1 and item.bufnr > 0 then
              table.insert(result, {
                buffer = item.bufnr, path = path(item.bufnr), line = item.lnum, column = item.col,
                severity = kinds[(item.type or ''):upper()] or 5, message = tostring(item.text or ''):sub(1, 2000),
                source = '', code = item.nr and item.nr > 0 and tostring(item.nr) or '', index = index,
              })
            end
          end
          return result
        end
        local list = vim.fn.getqflist({ items = 0, title = 0 })
        -- The window being edited, not a float over it.
        local window = api.nvim_get_current_win()
        if api.nvim_win_get_config(window).relative ~= '' then
          local previous = vim.fn.win_getid(vim.fn.winnr('#'))
          if previous ~= 0 then window = previous end
        end
        local own = vim.fn.getloclist(window, { items = 0, title = 0 })
        return {
          diagnostics = diagnostics, quickfix = entries(list), quickfix_title = list.title or '',
          location = entries(own), location_title = own.title or '',
          current = path(api.nvim_get_current_buf()), truncated = truncated,
        }
        """#

    private static let jumpScript = #"""
        local kind, buffer, line, column, index, path = ...
        local api = vim.api
        local ok, err = pcall(function()
          -- Jump from the last ordinary window, never inside a float.
          if api.nvim_win_get_config(0).relative ~= '' then vim.cmd('wincmd p') end
          if kind == 'quickfix' then
            vim.cmd('cc ' .. index)
          elseif kind == 'location' then
            vim.cmd('ll ' .. index)
          elseif kind == 'todo' or kind == 'trouble' then
            -- A file found on disk, open or not.
            vim.cmd("normal! m'")
            vim.cmd.edit(vim.fn.fnameescape(path))
            local last = api.nvim_buf_line_count(0)
            line = math.min(math.max(line, 1), last)
            api.nvim_win_set_cursor(0, { line, math.max(column - 1, 0) })
          else
            if not api.nvim_buf_is_valid(buffer) then error('The buffer was closed') end
            vim.cmd("normal! m'")
            if api.nvim_get_current_buf() ~= buffer then vim.cmd.buffer(buffer) end
            local last = api.nvim_buf_line_count(buffer)
            line = math.min(math.max(line, 1), last)
            local text = api.nvim_buf_get_lines(buffer, line - 1, line, false)[1] or ''
            api.nvim_win_set_cursor(0, { line, math.min(math.max(column - 1, 0), math.max(#text - 1, 0)) })
          end
          vim.cmd('normal! zv')
        end)
        if ok then return '' end
        return (tostring(err):gsub('^.-:%d+: ', ''):gsub('^Vim%(%a+%):', ''))
        """#

    private static let watchScript = #"""
        local channel, enabled = ...
        local api = vim.api
        local group = api.nvim_create_augroup('PicoVimProblems' .. channel, { clear = true })
        if not enabled then return end
        local pending = false
        local function flush()
          pending = false
          local c = { 0, 0, 0, 0 }
          if vim.diagnostic.count then
            for severity, n in pairs(vim.diagnostic.count(nil)) do c[severity] = n end
          else
            for _, d in ipairs(vim.diagnostic.get(nil)) do c[d.severity] = (c[d.severity] or 0) + 1 end
          end
          pcall(vim.rpcnotify, channel, 'picovim_problems',
            { errors = c[1], warnings = c[2], infos = c[3], hints = c[4] })
        end
        -- One report per burst: a language server can publish many times a second.
        api.nvim_create_autocmd({ 'DiagnosticChanged', 'QuickFixCmdPost', 'BufDelete' }, {
          group = group,
          callback = function()
            if pending then return end
            pending = true
            vim.defer_fn(flush, 150)
          end,
        })
        flush()
        """#
}
