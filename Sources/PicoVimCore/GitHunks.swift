import Foundation

/// One gitsigns hunk, as the scrollbar's change popover shows it.
package struct GitHunk: Sendable, Equatable {
    /// gitsigns' type: "add", "change" or "delete".
    package let kind: String
    /// The first line of the hunk in the buffer (for a deletion, the line
    /// above it) and how many lines it adds.
    package let start: Int
    package let count: Int
    package let removed: [String]
    package let added: [String]

    package init(kind: String, start: Int, count: Int, removed: [String], added: [String]) {
        self.kind = kind
        self.start = start
        self.count = count
        self.removed = removed
        self.added = added
    }

    init?(_ value: Value) {
        guard case .map(let info) = value, case .int(let start)? = info["start"], case .int(let count)? = info["count"]
        else { return nil }
        func lines(_ key: String) -> [String] {
            guard case .array(let list)? = info[key] else { return [] }
            return list.compactMap { if case .string(let text) = $0 { text } else { nil } }
        }
        self.init(
            kind: (try? info["kind"]?.text) ?? "change", start: start, count: count, removed: lines("removed"),
            added: lines("added"))
    }
}

/// What the scrollbar's change popover does with a hunk.
package enum HunkChoice: String, Sendable {
    case stage, reset, jump
}

extension NeovimSession {
    /// The gitsigns hunk in `window` touching any of `lines`; nil without
    /// gitsigns or a hunk there.
    package func gitHunk(window: Int, near lines: ClosedRange<Int>) async throws -> GitHunk? {
        GitHunk(
            try await rpc.call(
                "nvim_exec_lua",
                [
                    .string(
                        """
                        local win, from, to = ...
                        local gitsigns = package.loaded.gitsigns
                        if not gitsigns or not vim.api.nvim_win_is_valid(win) then return nil end
                        local ok, hunks = pcall(gitsigns.get_hunks, vim.api.nvim_win_get_buf(win))
                        if not ok then return nil end
                        for _, hunk in ipairs(hunks or {}) do
                          local first = hunk.added.start
                          local last = first + math.max(hunk.added.count, 1) - 1
                          if last >= from and first <= to then
                            return { kind = hunk.type, start = first, count = hunk.added.count,
                                     removed = hunk.removed.lines, added = hunk.added.lines }
                          end
                        end
                        return nil
                        """),
                    .array([.int(window), .int(lines.lowerBound), .int(lines.upperBound)]),
                ]))
    }

    /// Stages or resets `hunk` with gitsigns' own functions, or moves the
    /// cursor to it, in `window`.
    package func perform(_ action: HunkChoice, on hunk: GitHunk, in window: Int) async throws {
        _ = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local win, line, action = ...
                    local api = vim.api
                    local gitsigns = package.loaded.gitsigns
                    if not api.nvim_win_is_valid(win) then return end
                    local position = { math.max(1, math.min(line, api.nvim_buf_line_count(api.nvim_win_get_buf(win)))), 0 }
                    if action == 'jump' then
                      api.nvim_set_current_win(win)
                      api.nvim_win_set_cursor(win, position)
                      vim.cmd('normal! zz')
                      return
                    end
                    if not gitsigns then error('gitsigns is not loaded') end
                    api.nvim_win_call(win, function()
                      api.nvim_win_set_cursor(win, position)
                      if action == 'stage' then gitsigns.stage_hunk() else gitsigns.reset_hunk() end
                    end)
                    """),
                .array([.int(window), .int(max(1, hunk.start)), .string(action.rawValue)]),
            ])
    }
}
