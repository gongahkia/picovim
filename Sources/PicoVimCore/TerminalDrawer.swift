/// The terminal drawer: Neovim terminals in a split along the bottom of the
/// tab, and where their native tab bar goes.
package struct TerminalDrawer: Equatable, Sendable {
    package struct Terminal: Equatable, Sendable {
        package let buffer: Int
        /// The title the shell set, or the buffer's name.
        package let title: String
        /// False once its process has exited.
        package let running: Bool

        package init(buffer: Int, title: String, running: Bool = true) {
            self.buffer = buffer
            self.title = title
            self.running = running
        }
    }

    /// The drawer's terminals, oldest first.
    package let terminals: [Terminal]
    /// The one the drawer shows, when it is open.
    package let current: Int?
    /// The drawer's status line, 0-based, where the native bar goes; nil
    /// when the drawer is closed or its window has no status line of its own.
    package let row: Int?
    package let column: Int
    package let width: Int
    /// True when the drawer's window is the current one.
    package let focused: Bool

    package init(
        terminals: [Terminal] = [], current: Int? = nil, row: Int? = nil, column: Int = 0, width: Int = 0,
        focused: Bool = false
    ) {
        self.terminals = terminals
        self.current = current
        self.row = row
        self.column = column
        self.width = width
        self.focused = focused
    }

    init(_ info: [String: Value]) {
        var terminals: [Terminal] = []
        if case .array(let items)? = info["terminals"] {
            for case .map(let item) in items.prefix(50) {
                guard case .int(let buffer)? = item["buffer"], case .string(let title)? = item["title"] else {
                    continue
                }
                terminals.append(
                    Terminal(buffer: buffer, title: String(title.prefix(200)), running: item["running"] != .bool(false))
                )
            }
        }
        func int(_ key: String) -> Int? {
            if case .int(let value)? = info[key] { return value }
            return nil
        }
        let row = int("row").flatMap { $0 >= 0 ? $0 : nil }
        self.init(
            terminals: terminals, current: int("current"), row: row, column: max(int("column") ?? 0, 0),
            width: max(int("width") ?? 0, 0), focused: info["focused"] == .bool(true))
    }
}

package enum TerminalAction: Sendable, Equatable {
    /// Opens the drawer, starting a terminal if it has none, or hides it;
    /// with toggleterm, or a Snacks terminal already open, the plugin's own `toggle()`.
    case toggle
    /// A new terminal in the drawer.
    case new
    /// Shows that terminal in the drawer.
    case select(Int)
    /// Stops that terminal's process and closes its buffer.
    case close(Int)
}

extension NeovimSession {
    /// Lines the drawer takes: a third of the screen, at least 8.
    package static let drawerShare = 0.3

    /// Runs `action`; an error to show, or nil.
    package func terminal(_ action: TerminalAction) async throws -> String? {
        let (name, argument): (String, Value) =
            switch action {
            case .toggle: ("toggle", .null)
            case .new: ("new", .null)
            case .select(let buffer): ("select", .int(buffer))
            case .close(let buffer): ("close", .int(buffer))
            }
        let result = try await rpc.call(
            "nvim_exec_lua",
            [.string(Self.drawerScript), .array([.string(name), argument, .double(Self.drawerShare)])])
        if case .string(let error) = result { return error }
        return nil
    }

    private static let drawerScript = #"""
        local action, argument, share = ...
        local api, fn = vim.api, vim.fn
        local function run()
          if action == 'toggle' then
            -- toggleterm, when installed, keeps the job with the user's settings.
            local ok, toggleterm = pcall(require, 'toggleterm')
            if ok and type(toggleterm) == 'table' and type(toggleterm.toggle) == 'function' then
              return toggleterm.toggle()
            end
            -- So does Snacks, once its user has opened one of its terminals.
            local snacks = package.loaded.snacks and _G.Snacks
            if snacks and #snacks.terminal.list() > 0 then
              snacks.terminal.list()[1]:toggle()
              return
            end
          end
          local function drawer_buffers()
            local list = {}
            for _, buffer in ipairs(api.nvim_list_bufs()) do
              if api.nvim_buf_is_valid(buffer) and vim.b[buffer].picovim_drawer
                and vim.bo[buffer].buftype == 'terminal' then
                list[#list + 1] = buffer
              end
            end
            return list
          end
          local function drawer_window()
            for _, window in ipairs(api.nvim_tabpage_list_wins(0)) do
              if vim.b[api.nvim_win_get_buf(window)].picovim_drawer then return window end
            end
          end
          local function start(window)
            api.nvim_set_current_win(window)
            -- Unlisted, so :bnext and the file strips pass over the drawer.
            local buffer = api.nvim_create_buf(false, false)
            api.nvim_win_set_buf(window, buffer)
            fn.jobstart(vim.o.shell, { term = true })
            vim.b[buffer].picovim_drawer = true
            return buffer
          end
          local function open(buffer)
            local window = drawer_window()
            if not window then
              local height = math.max(8, math.floor(vim.o.lines * share))
              vim.cmd('botright ' .. height .. 'split')
              window = api.nvim_get_current_win()
              vim.wo[window].winfixheight = true
            end
            api.nvim_set_current_win(window)
            if buffer then
              api.nvim_win_set_buf(window, buffer)
            else
              start(window)
            end
            vim.cmd('startinsert')
          end

          if action == 'toggle' then
            local window = drawer_window()
            if window then
              if #api.nvim_tabpage_list_wins(0) > 1 then api.nvim_win_hide(window) end
              return
            end
            local buffers = drawer_buffers()
            return open(buffers[#buffers])
          elseif action == 'new' then
            local window = drawer_window()
            if window then
              start(window)
              vim.cmd('startinsert')
            else
              open(nil)
            end
          elseif action == 'select' then
            if not vim.b[argument].picovim_drawer then return 'not a drawer terminal' end
            open(argument)
          elseif action == 'close' then
            if not api.nvim_buf_is_valid(argument) or not vim.b[argument].picovim_drawer then return end
            local others = vim.tbl_filter(function(b) return b ~= argument end, drawer_buffers())
            local window = drawer_window()
            if window and api.nvim_win_get_buf(window) == argument then
              if #others > 0 then
                api.nvim_win_set_buf(window, others[#others])
              elseif #api.nvim_tabpage_list_wins(0) > 1 then
                api.nvim_win_hide(window)
              end
            end
            pcall(fn.jobstop, vim.bo[argument].channel)
            pcall(api.nvim_buf_delete, argument, { force = true })
          end
        end
        local ok, message = pcall(run)
        if ok then
          -- toggleterm's toggle returns nothing; a refusal returns its reason.
          return type(message) == 'string' and message or vim.NIL
        end
        return (tostring(message):gsub('^[^:]*:%d+: ', ''))
        """#

    /// Sends `picovim_terminals` while `enabled`: the drawer's terminals,
    /// which one it shows, and its status line for the native bar. A drawer
    /// terminal whose shell exits is closed. Sent soon after a change, and
    /// only when it differs.
    package func watchTerminals(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.terminalWatchScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    private static let terminalWatchScript = #"""
        local channel, enabled = ...
        local api, fn = vim.api, vim.fn
        local group = api.nvim_create_augroup('PicoVimTerminals' .. channel, { clear = true })
        local namespace = api.nvim_create_namespace('picovim_terminals')
        local function notify(payload) pcall(vim.rpcnotify, channel, 'picovim_terminals', payload) end
        if not enabled then
          pcall(api.nvim_set_decoration_provider, namespace, {})
          return notify({})
        end
        local last
        local function send()
          local terminals, payload, seen = {}, {}, {}
          for _, buffer in ipairs(api.nvim_list_bufs()) do
            if api.nvim_buf_is_valid(buffer) and vim.b[buffer].picovim_drawer
              and vim.bo[buffer].buftype == 'terminal' then
              -- Neovim's own title is the buffer name, term://DIR//PID:COMMAND,
              -- until the shell sets one; show the program's name instead.
              local title = vim.b[buffer].term_title
              if type(title) ~= 'string' or title == '' or title:match('^term://') then
                local command = api.nvim_buf_get_name(buffer):match('^term://.-//%d+:(.*)$') or ''
                title = vim.fs.basename(vim.split(command, ' ', { plain = true })[1] or '')
                if title == '' then title = 'terminal' end
                seen[title] = (seen[title] or 0) + 1
                if seen[title] > 1 then title = title .. ' ' .. seen[title] end
              end
              local running = fn.jobwait({ vim.bo[buffer].channel }, 0)[1] == -1
              terminals[#terminals + 1] = { buffer = buffer, title = title, running = running }
            end
          end
          payload.terminals = terminals
          local windows = api.nvim_tabpage_list_wins(0)
          for _, window in ipairs(windows) do
            local buffer = api.nvim_win_get_buf(window)
            if vim.b[buffer].picovim_drawer and api.nvim_win_get_config(window).relative == '' then
              payload.current = buffer
              payload.focused = window == api.nvim_get_current_win()
              local status = vim.o.laststatus
              local normal = 0
              for _, other in ipairs(windows) do
                if api.nvim_win_get_config(other).relative == '' then normal = normal + 1 end
              end
              if status == 2 or (status == 1 and normal > 1) then
                local info = fn.getwininfo(window)[1]
                payload.row = info.winrow - 1 + info.height + (info.winbar or 0)
                payload.column = info.wincol - 1
                payload.width = info.width
              end
              break
            end
          end
          local encoded = vim.mpack.encode(payload)
          if encoded == last then return end
          last = encoded
          notify(payload)
        end
        local pending = false
        local function soon()
          if pending then return end
          pending = true
          vim.defer_fn(function()
            pending = false
            send()
          end, 30)
        end
        api.nvim_set_decoration_provider(namespace, { on_start = function() soon() return false end })
        api.nvim_create_autocmd('TermClose', { group = group, callback = function(event)
          if not vim.b[event.buf].picovim_drawer then return end
          vim.schedule(function()
            if not api.nvim_buf_is_valid(event.buf) then return end
            for _, window in ipairs(fn.win_findbuf(event.buf)) do
              if #api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(window)) > 1 then
                pcall(api.nvim_win_hide, window)
              end
            end
            pcall(api.nvim_buf_delete, event.buf, { force = true })
            soon()
          end)
        end })
        send()
        """#
}
