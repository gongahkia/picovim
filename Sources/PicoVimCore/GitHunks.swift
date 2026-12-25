import Foundation

/// One changed part of a file, from gitsigns, vim-gitgutter or mini.diff, as
/// the scrollbar's change popover shows it.
package struct GitHunk: Sendable, Equatable {
    /// "add", "change" or "delete".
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
    /// Lua's `git_plugin()`, the loaded plugin that tracks changes, and
    /// `git_hunks(buffer)`, its hunks as `{ kind, start, count }` plus where
    /// the old lines are (`old`, `old_count`) or, from gitsigns, their text.
    static let hunksScript = #"""
        local function git_plugin()
          if package.loaded.gitsigns and package.loaded.gitsigns.get_hunks then return 'gitsigns' end
          if vim.g.loaded_gitgutter and vim.fn.exists(':GitGutterStageHunk') == 2 then return 'gitgutter' end
          if _G.MiniDiff and _G.MiniDiff.get_buf_data then return 'mini.diff' end
        end
        local function git_hunks(buffer)
          local plugin, result = git_plugin(), {}
          if plugin == 'gitsigns' then
            local ok, hunks = pcall(package.loaded.gitsigns.get_hunks, buffer)
            for _, hunk in ipairs(ok and hunks or {}) do
              result[#result + 1] = { kind = hunk.type, start = hunk.added.start, count = hunk.added.count,
                removed = (hunk.removed or {}).lines or {}, added = hunk.added.lines or {} }
            end
          elseif plugin == 'gitgutter' then
            local ok, hunks = pcall(vim.fn['gitgutter#hunk#hunks'], buffer)
            for _, hunk in ipairs(ok and hunks or {}) do
              result[#result + 1] = { kind = hunk[2] == 0 and 'add' or hunk[4] == 0 and 'delete' or 'change',
                start = hunk[3], count = hunk[4], old = hunk[1], old_count = hunk[2] }
            end
          elseif plugin == 'mini.diff' then
            local ok, data = pcall(_G.MiniDiff.get_buf_data, buffer)
            for _, hunk in ipairs(ok and data and data.hunks or {}) do
              result[#result + 1] = { kind = hunk.type, start = hunk.buf_start, count = hunk.buf_count,
                old = hunk.ref_start, old_count = hunk.ref_count }
            end
          end
          return result, plugin
        end
        """#

    /// The hunk in `window` touching any of `lines`; nil without a plugin
    /// that tracks changes or a hunk there.
    package func gitHunk(window: Int, near lines: ClosedRange<Int>) async throws -> GitHunk? {
        GitHunk(
            try await rpc.call(
                "nvim_exec_lua",
                [
                    .string(
                        Self.hunksScript + #"""

                            local win, from, to = ...
                            if not vim.api.nvim_win_is_valid(win) then return nil end
                            local buffer = vim.api.nvim_win_get_buf(win)
                            local hunks, plugin = git_hunks(buffer)
                            for _, hunk in ipairs(hunks) do
                              if hunk.start + math.max(hunk.count, 1) - 1 >= from and math.max(hunk.start, 1) <= to then
                                if hunk.removed then return hunk end
                                hunk.added = vim.api.nvim_buf_get_lines(buffer, math.max(hunk.start - 1, 0),
                                  math.max(hunk.start - 1, 0) + hunk.count, false)
                                hunk.removed = {}
                                if hunk.old_count > 0 then
                                  local text
                                  if plugin == 'mini.diff' then
                                    text = _G.MiniDiff.get_buf_data(buffer).ref_text
                                  else
                                    -- gitgutter keeps no old text; it compares with this version.
                                    local name = vim.api.nvim_buf_get_name(buffer)
                                    local ok, shown = pcall(function()
                                      return vim.system({ 'git', 'show', (vim.g.gitgutter_diff_base or '') .. ':./'
                                        .. vim.fs.basename(name) }, { cwd = vim.fs.dirname(name), text = true }):wait(2000)
                                    end)
                                    text = ok and shown.code == 0 and shown.stdout or nil
                                  end
                                  if text then
                                    hunk.removed = vim.list_slice(vim.split(text, '\n'), hunk.old, hunk.old + hunk.old_count - 1)
                                  end
                                end
                                return hunk
                              end
                            end
                            return nil
                            """#),
                    .array([.int(window), .int(lines.lowerBound), .int(lines.upperBound)]),
                ]))
    }

    /// Stages or resets `hunk` with its plugin's own functions, or moves the
    /// cursor to it, in `window`.
    package func perform(_ action: HunkChoice, on hunk: GitHunk, in window: Int) async throws {
        _ = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    Self.hunksScript + #"""

                        local win, line, action, count = ...
                        local api = vim.api
                        if not api.nvim_win_is_valid(win) then return end
                        local position = { math.max(1, math.min(line, api.nvim_buf_line_count(api.nvim_win_get_buf(win)))), 0 }
                        if action == 'jump' then
                          api.nvim_set_current_win(win)
                          api.nvim_win_set_cursor(win, position)
                          vim.cmd('normal! zz')
                          return
                        end
                        local plugin = git_plugin()
                        if not plugin then error('no plugin that tracks Git changes is loaded') end
                        api.nvim_win_call(win, function()
                          api.nvim_win_set_cursor(win, position)
                          local stage = action == 'stage'
                          if plugin == 'gitsigns' then
                            package.loaded.gitsigns[stage and 'stage_hunk' or 'reset_hunk']()
                          elseif plugin == 'gitgutter' then
                            vim.cmd(stage and 'GitGutterStageHunk' or 'GitGutterUndoHunk')
                          else
                            _G.MiniDiff.do_hunks(0, stage and 'apply' or 'reset',
                              { line_start = position[1], line_end = position[1] + math.max(count, 1) - 1 })
                          end
                        end)
                        """#),
                .array([
                    .int(window), .int(max(1, hunk.start)), .string(action.rawValue), .int(hunk.count),
                ]),
            ])
    }
}
