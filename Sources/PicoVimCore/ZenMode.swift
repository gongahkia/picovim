/// Zen mode: the current window alone in a tab page of its own, which PicoVim
/// shows centred with its strips, sidebar and indicators hidden.
package struct ZenMode: Equatable, Sendable {
    package let active: Bool
    /// The text's width in columns when above 1, otherwise a share of the window's.
    package let width: Double
    /// The text's height, likewise in rows or a share.
    package let height: Double

    package init(active: Bool = false, width: Double = 120, height: Double = 1) {
        self.active = active
        self.width = width
        self.height = height
    }

    init(_ info: [String: Value]) {
        func number(_ key: String) -> Double? {
            switch info[key] {
            case .int(let value)?: Double(value)
            case .double(let value)?: value.isFinite ? value : nil
            default: nil
            }
        }
        func size(_ key: String, _ standard: Double) -> Double {
            let value = number(key) ?? standard
            return value > 0 ? value : standard
        }
        self.init(active: info["active"] == .bool(true), width: size("width", 120), height: size("height", 1))
    }

    /// Cells for one axis, out of the `available` ones.
    package static func cells(_ wanted: Double, of available: Int) -> Int {
        let cells = wanted > 1 ? wanted : wanted * Double(available)
        return max(1, min(available, Int(min(cells, Double(available)).rounded())))
    }
}

extension NeovimSession {
    /// While `enabled`, `:ZenMode` (zen-mode.nvim) opens PicoVim's Zen mode in
    /// place of its floating windows, reported by `picovim_zen`. zen-mode's
    /// own width, height, window options, plugins such as twilight, and
    /// `on_open` and `on_close` still apply. If the plugin is not loaded yet,
    /// this waits for it.
    ///
    /// It replaces `zen-mode.view.create` and wraps `close`; `ZenModeTests`
    /// checks both. If they are missing, the plugin works as it does anywhere.
    package func watchZen(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.zenScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    /// Enters or leaves Zen mode, through zen-mode.nvim when installed.
    package func toggleZen() async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local state = _G['__picovim_zen_' .. ...]
                    if state then state.toggle() end
                    """), .array([.int(capabilities.channel)]),
            ])
    }

    private static let zenScript = #"""
        local channel, enabled = ...
        local api = vim.api
        local key = '__picovim_zen_' .. channel
        if _G[key] then _G[key].stop() end
        _G[key] = nil
        if not enabled then return end

        \#(NeovimSession.whenLoadedScript)

        local self, undo = {}, {}
        local group = api.nvim_create_augroup('PicoVimZen' .. channel, { clear = true })
        local layouts, options, own, page = nil, {}, nil, nil
        local function notify(payload) pcall(vim.rpcnotify, channel, 'picovim_zen', payload) end

        -- Runs `work` in each tab page that has splits.
        local function each_tab(work)
          local current, before = api.nvim_get_current_tabpage(), api.nvim_tabpage_get_win(0)
          local ignored, last = vim.o.eventignore, vim.o.lazyredraw
          vim.o.eventignore, vim.o.lazyredraw = 'all', true
          for _, tab in ipairs(api.nvim_list_tabpages()) do
            if #api.nvim_tabpage_list_wins(tab) > 1 then
              pcall(api.nvim_set_current_tabpage, tab)
              pcall(work, tab)
            end
          end
          pcall(api.nvim_set_current_tabpage, current)
          pcall(api.nvim_set_current_win, before)
          vim.o.eventignore, vim.o.lazyredraw = ignored, last
        end

        -- The narrower screen squeezes the other tab pages' splits. Their
        -- sizes come back once the screen has its old size again.
        local function restore_layouts()
          if not layouts or vim.o.columns ~= layouts.columns or vim.o.lines ~= layouts.lines then return end
          local saved = layouts
          layouts = nil
          each_tab(function(tab)
            if saved[tab] then vim.cmd(saved[tab]) end
          end)
        end

        local function enter(width, height)
          layouts = { columns = vim.o.columns, lines = vim.o.lines }
          each_tab(function(tab) layouts[tab] = vim.fn.winrestcmd() end)
          for name, value in pairs({ laststatus = 0, showtabline = 0 }) do
            options[name] = { vim.o[name], value }
            vim.o[name] = value
          end
          vim.cmd('tab split')
          page = api.nvim_get_current_tabpage()
          vim.opt_local.fillchars:append({ eob = ' ' })
          notify({ active = true, width = width, height = height })
          return api.nvim_get_current_win()
        end

        local function leave()
          -- Splits opened in Zen mode, such as :help, close with it.
          if page and api.nvim_tabpage_is_valid(page) and #api.nvim_list_tabpages() > 1 then
            pcall(vim.cmd, 'tabclose ' .. api.nvim_tabpage_get_number(page))
          end
          page = nil
          for name, change in pairs(options) do
            -- A value set in the meantime stays.
            if vim.o[name] == change[2] then vim.o[name] = change[1] end
          end
          options = {}
          notify({ active = false })
          api.nvim_create_autocmd('VimResized', { group = group, callback = vim.schedule_wrap(restore_layouts) })
          vim.schedule(restore_layouts)
          vim.defer_fn(function() if not own then layouts = nil end end, 3000)
        end

        -- Closing the window, or going to another tab page, ends Zen mode.
        local function follow(window, close)
          api.nvim_clear_autocmds({ group = group })
          api.nvim_create_autocmd('WinClosed', { group = group, pattern = tostring(window), once = true, nested = true,
            callback = function() vim.schedule(close) end })
          api.nvim_create_autocmd('TabEnter', { group = group, callback = vim.schedule_wrap(function()
            if not own or api.nvim_get_current_tabpage() == page then return end
            local chosen = api.nvim_get_current_win()
            close()
            if api.nvim_win_is_valid(chosen) then api.nvim_set_current_win(chosen) end
          end) })
        end

        local stop_waiting = when_loaded('zen-mode.view', function(view)
          local create, close = view.create, view.close
          if not (create and close and view.plugins_on_open) then return end
          view.create = function(opts)
            local config = require('zen-mode.config')
            opts = vim.tbl_deep_extend('force', {}, config.options, opts or {})
            view.opts, view.state, view.parent = opts, {}, api.nvim_get_current_win()
            view.plugins_on_open()
            local function size(value)
              if type(value) == 'function' then value = value() end
              return type(value) == 'number' and value or 1
            end
            own = view
            view.win = enter(size(opts.window.width), size(opts.window.height))
            for name, value in pairs(opts.window.options or {}) do
              api.nvim_set_option_value(name, value, { win = view.win, scope = 'local' })
            end
            if type(opts.on_open) == 'function' then opts.on_open(view.win) end
            follow(view.win, view.close)
          end
          view.close = function(...)
            local active = own == view
            own = nil
            if active then api.nvim_clear_autocmds({ group = group }) end
            close(...)
            if active then
              view.win = nil
              leave()
            end
          end
          undo[#undo + 1] = function() view.create, view.close = create, close end
        end)

        -- Without the plugin: its defaults, with twilight if loaded.
        local plain = {}
        function plain.close()
          if own ~= plain then return end
          own = nil
          api.nvim_clear_autocmds({ group = group })
          local window, parent = plain.win, plain.parent
          if api.nvim_win_is_valid(window) then
            local cursor, buffer = api.nvim_win_get_cursor(window), api.nvim_win_get_buf(window)
            if api.nvim_win_is_valid(parent) and api.nvim_win_get_buf(parent) == buffer then
              pcall(api.nvim_win_set_cursor, parent, cursor)
            end
            pcall(api.nvim_win_close, window, true)
          end
          if api.nvim_win_is_valid(parent) then api.nvim_set_current_win(parent) end
          if plain.twilight then pcall(plain.twilight.disable) end
          leave()
        end
        function plain.open()
          plain.parent = api.nvim_get_current_win()
          own = plain
          plain.win = enter(120, 1)
          local twilight = package.loaded['twilight.view']
          plain.twilight = twilight and not twilight.enabled and twilight or nil
          if plain.twilight then pcall(twilight.enable) end
          follow(plain.win, plain.close)
        end

        function self.toggle()
          if own then return own.close() end
          if api.nvim_win_get_config(0).relative ~= '' then vim.cmd('wincmd p') end
          if vim.fn.exists(':ZenMode') == 2 then return vim.cmd('ZenMode') end
          plain.open()
        end
        function self.stop()
          if own then own.close() end
          stop_waiting()
          for _, restore in ipairs(undo) do restore() end
          restore_layouts()
          pcall(api.nvim_del_augroup_by_id, group)
        end
        _G[key] = self
        """#
}
