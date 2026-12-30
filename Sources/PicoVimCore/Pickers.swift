import Foundation

/// A picker plugin's state, sent while it is open, for a native list over
/// it. The plugin finds, sorts and acts on the results; this only mirrors.
package struct PickerSnapshot: Sendable, Equatable {
    package struct Entry: Sendable, Equatable {
        package let text: String
        /// The file and line the entry points at, when it says.
        package let path: String
        package let line: Int
        /// Among those the picker acts on together, as Tab marks them.
        package let marked: Bool

        package init(text: String, path: String = "", line: Int = 0, marked: Bool = false) {
            self.marked = marked
            self.text = Self.withoutIcons(text)
            self.path = path
            self.line = line
        }

        /// Icon fonts keep their icons in Unicode's private areas, which
        /// show as boxes in any other font; the list draws its own.
        private static func withoutIcons(_ text: String) -> String {
            func isIcon(_ scalar: Unicode.Scalar) -> Bool {
                (0xE000...0xF8FF).contains(scalar.value) || scalar.value >= 0xF0000
            }
            guard text.unicodeScalars.contains(where: isIcon) else { return text }
            var kept = String.UnicodeScalarView()
            kept.append(contentsOf: text.unicodeScalars.filter { !isIcon($0) })
            return String(kept).trimmingCharacters(in: .whitespaces)
        }
    }

    /// The prompt buffer, which names the picker in every request.
    package let buffer: Int
    /// "telescope", "snacks" or "mini.pick".
    package let source: String
    package let title: String
    package let prompt: String
    /// In the plugin's order, best first, at most `limit`.
    package let entries: [Entry]
    /// Index into `entries`, or nil when nothing is selected or the
    /// selection is past the first `limit`.
    package let selected: Int?
    package let total: Int
    /// Everything searched, or 0 when the plugin does not say.
    package let all: Int
    /// The prompt is in Normal mode, where letters are commands.
    package let normal: Bool
    /// What the plugin's own previewer shows, from its top line.
    package let preview: [String]
    package let closed: Bool

    package static let limit = 300

    package init(
        buffer: Int, source: String = "telescope", title: String = "", prompt: String = "", entries: [Entry] = [],
        selected: Int? = nil, total: Int = 0, all: Int = 0, normal: Bool = false, preview: [String] = [],
        closed: Bool = false
    ) {
        self.buffer = buffer
        self.source = source
        self.title = title
        self.prompt = prompt
        self.entries = entries
        self.selected = selected
        self.total = total
        self.all = all
        self.normal = normal
        self.preview = preview
        self.closed = closed
    }

    init?(_ info: [String: Value]) {
        guard case .int(let buffer)? = info["buffer"] else { return nil }
        func text(_ key: String) -> String {
            if case .string(let value)? = info[key] { value } else { "" }
        }
        func number(_ key: String) -> Int? {
            if case .int(let value)? = info[key] { value } else { nil }
        }
        func strings(_ key: String) -> [String] {
            guard case .array(let list)? = info[key] else { return [] }
            return list.compactMap { if case .string(let line) = $0 { line } else { nil } }
        }
        var entries: [Entry] = []
        if case .array(let list)? = info["entries"] {
            for item in list.prefix(Self.limit) {
                guard case .map(let entry) = item, case .string(let text)? = entry["text"] else { continue }
                var path = ""
                if case .string(let value)? = entry["path"] { path = value }
                var line = 0
                if case .int(let value)? = entry["line"] { line = value }
                entries.append(Entry(text: text, path: path, line: line, marked: entry["marked"] == .bool(true)))
            }
        }
        let selected = number("selected").flatMap { entries.indices.contains($0) ? $0 : nil }
        self.init(
            buffer: buffer, source: text("source").isEmpty ? "telescope" : text("source"), title: text("title"),
            prompt: text("prompt"), entries: entries, selected: selected, total: number("total") ?? entries.count,
            all: number("all") ?? 0, normal: info["normal"] == .bool(true), preview: strings("preview"),
            closed: info["closed"] == .bool(true))
    }
}

extension NeovimSession {
    /// Sends `picovim_picker` while a Telescope, Snacks or mini.pick picker is open,
    /// `enabled`: when its results finish updating and when its selection moves.
    package func watchPickers(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [
                .string(Self.pickerScript),
                .array([.int(capabilities.channel), .bool(enabled), .int(PickerSnapshot.limit)]),
            ])
    }

    /// Replaces the picker's prompt text, as typing in its prompt would.
    package func setPickerPrompt(_ text: String, buffer: Int) async throws {
        try await pickerCall("prompt", buffer, .string(text))
    }

    /// Selects the entry at `index` in the snapshot's order.
    package func selectPickerEntry(_ index: Int, buffer: Int) async throws {
        try await pickerCall("select", buffer, .int(index))
    }

    /// Types `keys` (Neovim notation) into the picker's prompt, so its own
    /// and the user's mappings act, such as `<CR>`, `<C-v>` or `<Esc>`.
    package func sendPickerKeys(_ keys: String, buffer: Int) async throws {
        try await pickerCall("keys", buffer, .string(keys))
    }

    /// Closes the picker with its own close action.
    package func closePicker(buffer: Int) async throws {
        try await pickerCall("close", buffer, .null)
    }

    private func pickerCall(_ action: String, _ buffer: Int, _ argument: Value) async throws {
        _ = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local action, buffer, argument = ...
                    local api = vim.api
                    if not api.nvim_buf_is_valid(buffer) then return end
                    -- A Snacks picker whose input is this buffer, if Snacks is loaded.
                    local snacks
                    if package.loaded.snacks and _G.Snacks and Snacks.picker and Snacks.picker.get then
                      for _, candidate in ipairs(Snacks.picker.get({ tab = false })) do
                        if candidate.input and candidate.input.win and candidate.input.win.buf == buffer then
                          snacks = candidate
                        end
                      end
                    end
                    local function type_keys(window, changed)
                      if window and api.nvim_win_is_valid(window) then api.nvim_set_current_win(window) end
                      api.nvim_input(argument)
                      -- Marking, scrolling the preview and changing mode say nothing themselves.
                      if changed then vim.defer_fn(changed, 60) end
                    end
                    if snacks then
                      if action == 'prompt' then
                        snacks.input:set(argument, snacks.opts.live and argument or nil)
                      elseif action == 'close' then
                        snacks:close()
                      elseif action == 'select' then
                        snacks.list:view(argument + 1)
                      else
                        type_keys(snacks.input.win.win, snacks.__picovim_send)
                      end
                      return
                    end
                    local mini = _G.MiniPick
                    if mini and mini.is_picker_active and mini.is_picker_active() then
                      if mini.get_picker_state().buffers.main ~= buffer then return end
                      if action == 'prompt' then
                        mini.set_picker_query(vim.fn.split(argument, '\\zs'))
                      elseif action == 'close' then
                        mini.stop()
                      elseif action == 'select' then
                        local index = mini.get_picker_matches().all_inds[argument + 1]
                        if index then mini.set_picker_match_inds({ index }, 'current') end
                      else
                        -- mini.pick reads keys itself, whichever window is current.
                        api.nvim_input(argument)
                      end
                      return
                    end
                    local ok, action_state = pcall(require, 'telescope.actions.state')
                    if not ok then return end
                    local picker = action_state.get_current_picker(buffer)
                    if not picker then return end
                    if action == 'prompt' then
                      picker:set_prompt(argument)
                    elseif action == 'close' then
                      require('telescope.actions').close(buffer)
                    elseif action == 'select' then
                      picker:set_selection(picker:get_row(argument + 1))
                    else
                      type_keys(picker.prompt_win, picker.__picovim_send)
                    end
                    """),
                .array([.string(action), .int(buffer), argument]),
            ])
    }

    private static let pickerScript = #"""
        local channel, enabled, limit = ...
        local api = vim.api
        local group = api.nvim_create_augroup('PicoVimPicker' .. channel, { clear = true })
        local key = '__picovim_picker_' .. channel
        _G[key] = (_G[key] or 0) + 1
        local generation = _G[key]
        if _G[key .. '_restore'] then
          _G[key .. '_restore']()
          _G[key .. '_restore'] = nil
        end
        if not enabled then return end
        \#(NeovimSession.whenLoadedScript)
        -- The panel lists the best result first, so the picker must too, or
        -- its own "next" would move the highlight up.
        local restore_new
        local stop = when_loaded('telescope.pickers', function(pickers)
          local new = pickers.new
          local function best_first(...)
            local picker = new(...)
            if picker and picker.sorting_strategy ~= 'ascending' then
              picker.sorting_strategy = 'ascending'
              picker.scroller = require('telescope.pickers.scroller').create(picker.scroll_strategy, 'ascending')
            end
            -- Telescope leaves the preview out of a small terminal, whose
            -- size says nothing about the panel's. A copy, for this picker.
            if picker and type(picker.layout_config) == 'table' then
              local layout = vim.deepcopy(picker.layout_config)
              if layout.preview_cutoff then layout.preview_cutoff = 1 end
              for _, name in ipairs({ 'horizontal', 'vertical', 'center', 'cursor', 'bottom_pane' }) do
                if type(layout[name] or {}) == 'table' then
                  layout[name] = vim.tbl_extend('force', layout[name] or {}, { preview_cutoff = 1 })
                end
              end
              picker.layout_config = layout
            end
            return picker
          end
          pickers.new = best_first
          restore_new = function() if pickers.new == best_first then pickers.new = new end end
        end)
        _G[key .. '_restore'] = function()
          stop()
          if restore_new then restore_new() end
        end
        local function is_normal(window)
          return window == api.nvim_get_current_win() and api.nvim_get_mode().mode == 'n'
        end

        local function snapshot(buffer, picker)
          local entries, selected = {}, nil
          local chosen = picker:get_selection()
          local count = 0
          if picker.manager then
            for entry in picker.manager:iter() do
              count = count + 1
              if count > limit then break end
              local text = entry.ordinal
              if type(entry.display) == 'function' then
                local ok, shown = pcall(entry.display, entry)
                if ok and type(shown) == 'string' then text = shown end
              elseif type(entry.display) == 'string' then
                text = entry.display
              end
              local path = entry.path or entry.filename
              entries[#entries + 1] = {
                text = tostring(text or ''):gsub('\n', ' '):sub(1, 500),
                path = type(path) == 'string' and path or '',
                line = tonumber(entry.lnum) or 0, marked = picker:is_multi_selected(entry) and true or false,
              }
              if entry == chosen then selected = #entries - 1 end
            end
          end
          -- What the plugin's own previewer shows.
          local preview = {}
          local window = picker.preview_win
          if window and api.nvim_win_is_valid(window) then
            local top = api.nvim_win_call(window, function() return vim.fn.line('w0') end)
            local lines = api.nvim_buf_get_lines(api.nvim_win_get_buf(window), top - 1, top + 79, false)
            for _, line in ipairs(lines) do preview[#preview + 1] = line:sub(1, 400) end
          end
          local prompt = ''
          pcall(function() prompt = picker:_get_prompt() end)
          return {
            buffer = buffer, source = 'telescope', title = tostring(picker.prompt_title or ''), prompt = prompt,
            entries = entries, selected = selected, total = picker.manager and picker.manager:num_results() or 0,
            all = picker.stats and picker.stats.processed or 0, normal = is_normal(picker.prompt_win),
            preview = preview,
          }
        end

        local function hook(buffer)
          if _G[key] ~= generation or not api.nvim_buf_is_valid(buffer) then return end
          local ok, action_state = pcall(require, 'telescope.actions.state')
          if not ok then return end
          local picker = action_state.get_current_picker(buffer)
          if not picker or picker.__picovim == generation then return end
          picker.__picovim = generation
          -- Telescope's own windows and borders, which the panel draws in
          -- place of: hidden, the prompt keeps the cursor and every key.
          local function hide()
            local status = require('telescope.state').get_status(buffer) or {}
            for _, name in ipairs({ 'prompt_win', 'prompt_border_win', 'results_win', 'results_border_win',
              'preview_win', 'preview_border_win' }) do
              local id = status[name]
              if type(id) == 'number' and api.nvim_win_is_valid(id) and not api.nvim_win_get_config(id).hide then
                pcall(api.nvim_win_set_config, id, { hide = true })
              end
            end
          end
          local last
          local function send()
            if _G[key] ~= generation or not api.nvim_buf_is_valid(buffer) then return end
            pcall(hide)
            local ok, payload = pcall(snapshot, buffer, picker)
            if ok and not vim.deep_equal(payload, last) then
              last = payload
              pcall(vim.rpcnotify, channel, 'picovim_picker', payload)
            end
          end
          picker.__picovim_send = send
          api.nvim_create_autocmd('ModeChanged', {
            group = group, pattern = { '*:n', '*:i' }, desc = 'PicoVim picker mode',
            callback = function()
              if not api.nvim_buf_is_valid(buffer) then return true end
              if api.nvim_get_current_buf() == buffer then vim.defer_fn(send, 20) end
            end,
          })
          local waiting = false
          local function soon(delay)
            if waiting then return end
            waiting = true
            vim.defer_fn(function() waiting = false send() end, delay)
          end
          picker:register_completion_callback(function() soon(15) end)
          -- This picker only: the previewer follows the selection a little later.
          local set_selection = picker.set_selection
          picker.set_selection = function(self, row)
            set_selection(self, row)
            soon(10)
            vim.defer_fn(send, 220)
          end
          api.nvim_create_autocmd({ 'BufWipeout', 'BufUnload' }, {
            group = group, buffer = buffer, once = true,
            callback = function()
              pcall(vim.rpcnotify, channel, 'picovim_picker', { buffer = buffer, closed = true })
            end,
          })
          soon(15)
        end

        -- What the plugin's own preview window shows, from its top line.
        local function preview_of(window)
          local preview = {}
          if window and api.nvim_win_is_valid(window) then
            local top = api.nvim_win_call(window, function() return vim.fn.line('w0') end)
            local lines = api.nvim_buf_get_lines(api.nvim_win_get_buf(window), top - 1, top + 79, false)
            for _, line in ipairs(lines) do preview[#preview + 1] = line:sub(1, 400) end
          end
          return preview
        end

        local function snacks_snapshot(buffer, picker)
          local entries, selected = {}, nil
          local count = picker.list:count()
          -- The panel drops icons, and without an icon plugin each lookup
          -- searches the whole runtime path, so rows are formatted without.
          local icons = (picker.opts.icons or {}).files or {}
          local with_icons = icons.enabled
          for index = 1, math.min(count, limit) do
            local item = picker.list:get(index)
            if item then
              -- The picker's own format: a match's line and text, a symbol's name.
              local text = item.text
              icons.enabled = false
              local shown, line = pcall(function()
                Snacks.picker.util.resolve(item)
                local parts = Snacks.picker.highlight.resolve(picker.format(item, picker), 160)
                return (Snacks.picker.highlight.to_text(parts))
              end)
              icons.enabled = with_icons
              if shown and vim.trim(line) ~= '' then text = vim.trim(line) end
              local ok, path = pcall(Snacks.picker.util.path, item)
              entries[#entries + 1] = {
                text = tostring(text or ''):gsub('\n', ' '):sub(1, 500),
                path = ok and type(path) == 'string' and path or '',
                line = type(item.pos) == 'table' and tonumber(item.pos[1]) or 0,
                marked = picker.list:is_selected(item),
              }
              if index == picker.list.cursor then selected = #entries - 1 end
            end
          end
          local window = picker.preview and picker.preview.win and picker.preview.win.win
          return {
            buffer = buffer, source = 'snacks',
            title = tostring(picker.title or picker.opts.title or picker.opts.source or ''),
            prompt = picker.input:get(), entries = entries, selected = selected, total = count,
            all = picker.finder and picker.finder.items and #picker.finder.items or 0,
            normal = is_normal(picker.input.win.win), preview = preview_of(window),
          }
        end

        -- Snacks: this picker's list render (results and cursor) and close.
        local function hook_snacks(buffer)
          if _G[key] ~= generation or not api.nvim_buf_is_valid(buffer) then return end
          if not (_G.Snacks and Snacks.picker and Snacks.picker.get) then return end
          local picker
          for _, candidate in ipairs(Snacks.picker.get({ tab = false })) do
            if candidate.input and candidate.input.win and candidate.input.win.buf == buffer then picker = candidate end
          end
          if not picker or picker.__picovim == generation then return end
          -- The explorer and others that stay open are sidebars, not pickers.
          if picker.opts.source == 'explorer' or picker.opts.auto_close == false then return end
          picker.__picovim = generation
          -- Best first, as the panel lists them.
          if picker.list.reverse then
            picker.list.reverse = false
            pcall(picker.list.update, picker.list, { force = true })
          end
          -- Snacks' own windows, which the panel draws in place of: hidden,
          -- they keep the cursor and every key, and Snacks' later layout
          -- changes leave them hidden.
          local function hide()
            local layout = picker.layout
            if not layout then return end
            for _, list in ipairs({ layout.wins or {}, layout.box_wins or {} }) do
              for _, win in pairs(list) do
                local id = type(win) == 'table' and win.win
                if id and api.nvim_win_is_valid(id) and not api.nvim_win_get_config(id).hide then
                  pcall(api.nvim_win_set_config, id, { hide = true })
                end
              end
            end
          end
          local last
          local function send()
            if _G[key] ~= generation or picker.closed then return end
            pcall(hide)
            local ok, payload = pcall(snacks_snapshot, buffer, picker)
            if ok and not vim.deep_equal(payload, last) then
              last = payload
              pcall(vim.rpcnotify, channel, 'picovim_picker', payload)
            end
          end
          picker.__picovim_send = send
          api.nvim_create_autocmd('ModeChanged', {
            group = group, pattern = { '*:n', '*:i' }, desc = 'PicoVim picker mode',
            callback = function()
              if not api.nvim_buf_is_valid(buffer) then return true end
              if api.nvim_get_current_buf() == buffer then vim.defer_fn(send, 20) end
            end,
          })
          local waiting, cursor = false, nil
          local function soon(delay)
            if waiting then return end
            waiting = true
            vim.defer_fn(function() waiting = false send() end, delay)
          end
          local render = picker.list.render
          picker.list.render = function(self, ...)
            render(self, ...)
            soon(15)
            -- The previewer follows the cursor a little later.
            if self.cursor ~= cursor then
              cursor = self.cursor
              vim.defer_fn(send, 220)
            end
          end
          local close = picker.close
          picker.close = function(self, ...)
            local was_closed = self.closed
            local result = close(self, ...)
            if not was_closed then pcall(vim.rpcnotify, channel, 'picovim_picker', { buffer = buffer, closed = true }) end
            return result
          end
          soon(15)
        end

        -- mini.pick: one picker at a time, which waits for keys in a loop of
        -- its own. It says when it starts, finds and stops; a moved selection
        -- only redraws, so every redraw is a look at what is current.
        local mini = { namespace = api.nvim_create_namespace('picovim_minipick') }
        local function mini_entry(item)
          local text, path, line = item, '', 0
          if type(item) == 'table' then
            text = item.text or item.path or vim.inspect(item)
            path, line = item.path or '', tonumber(item.lnum) or 0
          elseif type(item) == 'string' then
            local parts = vim.split(item, '\0', { plain = true })
            path, line = parts[1], tonumber(parts[2]) or 0
            text = #parts > 1 and table.concat(parts, ':') or item
          end
          path = type(path) == 'string' and path ~= '' and vim.fn.fnamemodify(path, ':p') or ''
          if path ~= '' and not vim.uv.fs_stat(path) then path = '' end
          return { text = tostring(text):gsub('\n', ' '):sub(1, 500), path = path, line = line }
        end
        -- mini.pick shows a preview only when asked, in place of its list;
        -- for a file, the panel shows it beside the list.
        local function mini_preview(entry)
          local stat = entry and entry.path ~= '' and vim.uv.fs_stat(entry.path)
          if not stat or stat.type ~= 'file' or stat.size > 1000000 then return {} end
          local first = math.max(1, entry.line - 5)
          local ok, lines = pcall(vim.fn.readfile, entry.path, '', first + 79)
          if not ok then return {} end
          return vim.tbl_map(function(line) return (line:gsub('[%z\n]', ' ')):sub(1, 400) end, vim.list_slice(lines, first))
        end
        function mini.send()
          local pick = _G.MiniPick
          if _G[key] ~= generation or not (pick and pick.is_picker_active()) then return end
          local state = pick.get_picker_state()
          local window = state.windows.main
          if api.nvim_win_is_valid(window) and not api.nvim_win_get_config(window).hide then
            pcall(api.nvim_win_set_config, window, { hide = true })
          end
          local matches, options = pick.get_picker_matches() or {}, pick.get_picker_opts() or {}
          local entries, selected = {}, nil
          for index, item in ipairs(matches.all or {}) do
            if index > limit then break end
            entries[index] = mini_entry(item)
            entries[index].marked = vim.list_contains(matches.marked_inds or {}, matches.all_inds[index])
            if matches.all_inds[index] == matches.current_ind then selected = index - 1 end
          end
          mini.buffer = state.buffers.main
          local payload = {
            buffer = mini.buffer, source = 'mini.pick', title = tostring((options.source or {}).name or ''),
            prompt = table.concat(pick.get_picker_query() or {}), entries = entries, selected = selected,
            total = #(matches.all or {}), all = #(pick.get_picker_items() or {}), preview = mini_preview(selected and entries[selected + 1]),
          }
          if vim.deep_equal(payload, mini.last) then return end
          mini.last = payload
          pcall(vim.rpcnotify, channel, 'picovim_picker', payload)
        end
        function mini.soon()
          if mini.waiting then return end
          mini.waiting = true
          vim.defer_fn(function() mini.waiting = false pcall(mini.send) end, 15)
        end
        api.nvim_create_autocmd('User', {
          group = group, pattern = { 'MiniPickStart', 'MiniPickMatch' },
          callback = function(event)
            if event.match == 'MiniPickStart' then
              api.nvim_set_decoration_provider(mini.namespace, { on_start = function() mini.soon() return false end })
            end
            mini.soon()
          end,
        })
        api.nvim_create_autocmd('User', {
          group = group, pattern = 'MiniPickStop',
          callback = function()
            api.nvim_set_decoration_provider(mini.namespace, {})
            if mini.buffer then
              pcall(vim.rpcnotify, channel, 'picovim_picker', { buffer = mini.buffer, closed = true })
            end
            mini.buffer, mini.last = nil, nil
          end,
        })

        api.nvim_create_autocmd('FileType', {
          group = group, pattern = 'snacks_picker_input',
          callback = function(event) vim.schedule(function() hook_snacks(event.buf) end) end,
        })

        api.nvim_create_autocmd('FileType', {
          group = group, pattern = 'TelescopePrompt',
          callback = function(event) vim.schedule(function() hook(event.buf) end) end,
        })
        """#
}
