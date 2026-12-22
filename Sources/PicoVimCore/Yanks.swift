import Foundation

/// Where text just yanked shows on screen, one span per row it touches.
package struct YankSnapshot: Equatable, Sendable {
    /// Grid cells, 0-based.
    package struct Span: Equatable, Sendable {
        package let row: Int
        package let column: Int
        package let width: Int

        package init(row: Int, column: Int, width: Int) {
            self.row = row
            self.column = column
            self.width = width
        }
    }

    package let spans: [Span]

    package init(spans: [Span]) { self.spans = spans }

    init(_ info: [String: Value]) {
        var spans: [Span] = []
        // Each span as [row, column, width].
        if case .array(let values)? = info["spans"] {
            spans = values.prefix(1_000).compactMap { value in
                guard case .array(let parts) = value, parts.count == 3,
                    case .int(let row) = parts[0], case .int(let column) = parts[1], case .int(let width) = parts[2],
                    row >= 0, column >= 0, width > 0
                else { return nil }
                return Span(row: Int(clamping: row), column: Int(clamping: column), width: Int(clamping: width))
            }
        }
        self.init(spans: spans)
    }
}

extension NeovimSession {
    /// Sends `picovim_yank` after each yank while `enabled`: the visible cells
    /// of the text, once Neovim has redrawn. Deletes, the black hole register
    /// and yanks animated by tiny-glimmer are left out.
    package func watchYanks(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.yankScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    /// Reports the Visual selection in the same way, for ⌘C, which writes the
    /// clipboard without a yank. Does nothing while `watchYanks` is off.
    package func reportCopiedSelection() async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.selectionSpansScript), .array([.int(capabilities.channel)])])
    }

    private static let selectionSpansScript =
        "local channel = ...\nlocal api, fn = vim.api, vim.fn\n" + spansFunction + #"""

            local ok, watching = pcall(api.nvim_get_autocmds, { group = 'PicoVimYanks' .. channel })
            if not ok or #watching == 0 then return end
            local mode = fn.mode()
            local kind = ({ s = 'v', S = 'V', ['\19'] = '\22' })[mode] or mode
            if kind ~= 'v' and kind ~= 'V' and kind ~= '\22' then return end
            local first, last = fn.getpos('v'), fn.getpos('.')
            if first[2] > last[2] or (first[2] == last[2] and first[3] > last[3]) then first, last = last, first end
            local result = spans(first, last, kind, vim.o.selection == 'exclusive')
            if #result > 0 then vim.rpcnotify(channel, 'picovim_yank', { spans = result }) end
            """#

    /// Lua: the visible cells between two positions, one span per row.
    private static let spansFunction = #"""
        local function spans(first, last, kind, exclusive)
          local window = api.nvim_get_current_win()
          local top, bottom = fn.line('w0'), fn.line('w$')
          if first[2] > bottom or last[2] < top then return {} end
          -- Only what shows matters, however long the yank. A block keeps both
          -- corners, which give its columns.
          if kind:sub(1, 1) ~= '\22' then
            if first[2] < top then first = { first[1], top, 1, 0 } end
            if last[2] > bottom then
              last, exclusive = { last[1], bottom, math.max(1, #fn.getline(bottom)), 0 }, false
            end
          end
          local info = fn.getwininfo(window)[1]
          local left, right = info.wincol + info.textoff, info.wincol + info.width - 1
          local upper = info.winrow + info.winbar
          local lower = upper + info.height - 1
          local result, folded = {}, {}
          local function add(row, from, to)
            from, to = math.max(from, left), math.min(to, right)
            if row >= upper and row <= lower and from <= to then
              result[#result + 1] = { row - 1, from - 1, to - from + 1 }
            end
          end
          local shift = fn.winsaveview().leftcol
          for _, pair in ipairs(fn.getregionpos(first, last, { type = kind, exclusive = exclusive or false })) do
            local line = pair[1][2]
            local from, to = math.max(1, pair[1][3]), math.max(1, pair[2][3])
            if line >= top and line <= bottom then
              local closed = fn.foldclosed(line)
              if closed ~= -1 then
                -- A closed fold is one row.
                if not folded[closed] then
                  folded[closed] = true
                  add(fn.screenpos(window, closed, 1).row, left, right)
                end
              elseif vim.wo[window].wrap then
                local a, b = fn.screenpos(window, line, from), fn.screenpos(window, line, to)
                -- A wrapped line may begin above the window or end below it.
                if a.row == 0 then a = { row = upper, col = left } end
                if b.row == 0 then b = { row = lower, endcol = right } end
                for row = a.row, b.row do
                  add(row, row == a.row and a.col or left, row == b.row and b.endcol or right)
                end
              else
                local a, b = fn.virtcol({ line, from }, true)[1], fn.virtcol({ line, to }, true)[2]
                if b > shift or b == 0 then
                  local seen = fn.virtcol2col(window, line, shift + 1)
                  local row = fn.screenpos(window, line, math.max(1, seen)).row
                  add(row, left + math.max(a - shift, 1) - 1, left + math.max(b - shift, 1) - 1)
                end
              end
            end
          end
          return result
        end
        """#

    private static let yankScript =
        "local channel, enabled = ...\nlocal api, fn = vim.api, vim.fn\n" + spansFunction + #"""

            local group = api.nvim_create_augroup('PicoVimYanks' .. channel, { clear = true })
            if not enabled then return end

            local generation = 0
            api.nvim_create_autocmd('TextYankPost', {
              group = group,
              callback = function()
                local event = vim.v.event
                if event.operator ~= 'y' or event.regname == '_' or package.loaded['tiny-glimmer'] then return end
                -- '] is on the last character yanked, even for exclusive motions.
                local first, last = fn.getpos("'["), fn.getpos("']")
                local kind = event.regtype
                local window, buffer = api.nvim_get_current_win(), api.nvim_get_current_buf()
                generation = generation + 1
                local mine = generation
                -- After the redraw: a yank may move the cursor and scroll.
                vim.defer_fn(function()
                  if mine ~= generation or api.nvim_get_current_win() ~= window
                    or api.nvim_get_current_buf() ~= buffer then return end
                  local ok, result = pcall(spans, first, last, kind)
                  if ok and #result > 0 then pcall(vim.rpcnotify, channel, 'picovim_yank', { spans = result }) end
                end, 10)
              end,
            })
            """#
}
