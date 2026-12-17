import Foundation

extension NeovimSession {
    /// trouble.nvim's modes and, unless `mode` is empty, that mode's items,
    /// fetched as Trouble's own view would: one section per `Spec.sections`
    /// entry, refreshed from the current window. Nil when Trouble is not loaded.
    package func trouble(mode: String) async throws -> (modes: [String], items: [Problem])? {
        let reply = try await rpc.call(
            "nvim_exec_lua", [.string(Self.troubleScript), .array([.string(mode), .int(ProblemSnapshot.limit)])])
        guard case .map(let info) = reply, info["loaded"] == .bool(true) else { return nil }
        let modes = (try? info["modes"]?.elements())?.compactMap { try? $0.text } ?? []
        var items: [Problem] = []
        for case .map(let item) in (try? info["items"]?.elements()) ?? [] {
            func number(_ key: String) -> Int {
                if case .int(let value)? = item[key] { value } else { 0 }
            }
            func text(_ key: String, _ limit: Int = 400) -> String {
                if case .string(let value)? = item[key] { String(value.prefix(limit)) } else { "" }
            }
            items.append(
                Problem(
                    kind: .trouble, buffer: number("buffer"), path: text("path", 1000), line: max(1, number("line")),
                    column: max(1, number("column")), severity: Problem.Severity(rawValue: number("severity")) ?? .none,
                    message: text("message", 2000), source: text("source"), code: text("code"),
                    index: items.count + 1))
        }
        return (modes, items)
    }

    private static let troubleScript = #"""
        local mode, limit = ...
        if not package.loaded.trouble then return { loaded = false } end
        local ok, Config = pcall(require, 'trouble.config')
        if not ok then return { loaded = false } end
        local modes = Config.modes()
        if mode == '' or not vim.tbl_contains(modes, mode) then return { loaded = true, modes = modes } end
        local api = vim.api
        -- Read from the last ordinary window, as Trouble's main window.
        if api.nvim_win_get_config(0).relative ~= '' then pcall(vim.cmd, 'wincmd p') end
        local Spec, Section = require('trouble.spec'), require('trouble.view.section')
        local opts = Config.get(mode)
        local sections, pending = {}, 0
        for _, spec in ipairs(Spec.sections(opts)) do
          local section = Section.new(spec, opts)
          pending = pending + 1
          section.on_update = function() pending = pending - 1 end
          sections[#sections + 1] = section
          section:refresh()
        end
        vim.wait(2500, function() return pending <= 0 end, 10)
        local items = {}
        for _, section in ipairs(sections) do
          for _, item in ipairs(section.items or {}) do
            if #items >= limit then break end
            local data = type(item.item) == 'table' and item.item or {}
            local message = data.message or data.text or data.name or item.text or ''
            if type(message) ~= 'string' then message = tostring(message) end
            local filename = item.filename or ''
            items[#items + 1] = {
              buffer = item.buf or 0,
              path = filename ~= '' and vim.fn.fnamemodify(filename, ':~:.') or '',
              line = type(item.pos) == 'table' and item.pos[1] or 1,
              column = type(item.pos) == 'table' and (item.pos[2] or 0) + 1 or 1,
              severity = tonumber(item.severity or data.severity) or 5,
              message = (message:gsub('\n', ' ')),
              source = tostring(data.source or item.source or ''),
              code = data.code ~= nil and tostring(data.code) or '',
            }
          end
        end
        return { loaded = true, modes = modes, items = items }
        """#
}
