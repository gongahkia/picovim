import Foundation

/// A notification or a progress update from Neovim, for native toasts and
/// the progress indicator. Hints only: they never drive editing.
package enum EditorNotice: Equatable, Sendable {
    case notification(Notification)
    case progress(Progress)
    /// Diagnostic totals, for the Problems indicator.
    case problems(ProblemCounts)
    /// An nvim-dap session started, paused, resumed or ended.
    case debug(DebugState)
    /// `vim.ui.select` and `vim.ui.input`, waiting for an answer.
    case select(SelectRequest)
    /// The Outline sidebar should refresh or follow the cursor.
    case outline(OutlineEvent)
    /// Scrollbars for the current tab page's windows.
    case scroll(ScrollSnapshot)
    /// The current Markdown buffer, for the preview.
    case markdown(MarkdownSnapshot)
    /// The current window's file and line, for blame.
    case line(CursorLine)
    case input(InputRequest)
    /// A picker plugin opened, changed or closed.
    case picker(PickerSnapshot)
    /// Folds starting in each window's visible lines.
    case folds(FoldSnapshot)
    /// Oil folders to show as native lists.
    case folders(FolderSnapshot)
    /// Text was just yanked: where it shows.
    case yank(YankSnapshot)
    /// The terminal drawer's terminals and where its native bar goes.
    case terminals(TerminalDrawer)
    /// Where minimaps go and the shapes of the buffers they show.
    case minimap(MinimapSnapshot)
    /// Each visible line's diagnostics, for callouts at the line's end.
    case callouts(CalloutSnapshot)
    /// Status lines as lualine drew them, for native bars.
    case statusBars([StatusBar])
    /// Colours written in buffers, for swatches.
    case colors(ColorSnapshot)
    /// Where indent guides go.
    case indent(IndentGuides)
    /// Each window's enclosing definitions, for sticky headers.
    case scope(ScopeSnapshot)
    /// A code-action lightbulb to show, or nil to hide it.
    case lightbulb(Lightbulb?)
    /// which-key's list while its popup is open; empty items when it closes.
    case keyHints(KeyHints)
    /// nvim-cmp's menu opened, changed or closed.
    case completion(CompletionEvent)
    /// Zen mode started or ended.
    case zen(ZenMode)
    /// A plugin's command asked for one of PicoVim's own panels.
    case open(NativePanel)
    /// noice or Neovim's ui2 took the command line and messages.
    case messagesTaken

    package struct Notification: Equatable, Sendable {
        /// `vim.log.levels`, from trace to error.
        package enum Level: Int, Sendable, Comparable, CaseIterable {
            case trace = 0
            case debug
            case info
            case warn
            case error

            package static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }
        }

        package let message: String
        package let level: Level
        /// `opts.title`, empty when the caller gave none.
        package let title: String

        package init(message: String, level: Level = .info, title: String = "") {
            self.message = message
            self.level = level
            self.title = title
        }
    }

    package struct Progress: Equatable, Sendable {
        package enum Status: String, Sendable { case running, success, failed, cancel }

        /// Unique while the task runs: a message id, or the LSP client and token.
        package let id: String
        /// Who reports it: "vim.pack", "health" or a language server's name.
        package let source: String
        package let title: String
        package let message: String
        package let status: Status
        /// 0 to 100, nil when the task does not say.
        package let percent: Int?

        package init(
            id: String, source: String, title: String, message: String = "", status: Status = .running,
            percent: Int? = nil
        ) {
            self.id = id
            self.source = source
            self.title = title
            self.message = message
            self.status = status
            self.percent = percent
        }

        package var finished: Bool { status != .running }
    }

    init?(method: String, arguments: [Value]) {
        guard arguments.count == 1 else { return nil }
        let info: [String: Value]
        switch arguments[0] {
        case .map(let fields): info = fields
        // Lua sends an empty table as an empty array: an empty notice.
        case .array(let items) where items.isEmpty: info = [:]
        default: return nil
        }
        func text(_ key: String, limit: Int = 4000) -> String {
            guard case .string(let value)? = info[key] else { return "" }
            return String(value.prefix(limit))
        }
        switch method {
        case "picovim_scroll":
            self = .scroll(ScrollSnapshot(info))
        case "picovim_folds":
            self = .folds(FoldSnapshot(info))
        case "picovim_folders":
            self = .folders(FolderSnapshot(info))
        case "picovim_completion":
            guard let event = CompletionEvent(info) else { return nil }
            self = .completion(event)
        case "picovim_zen":
            self = .zen(ZenMode(info))
        case "picovim_open":
            guard let panel = NativePanel(rawValue: text("panel")) else { return nil }
            self = .open(panel)
        case "picovim_yank":
            self = .yank(YankSnapshot(info))
        case "picovim_terminals":
            self = .terminals(TerminalDrawer(info))
        case "picovim_minimap":
            self = .minimap(MinimapSnapshot(info))
        case "picovim_callouts":
            self = .callouts(CalloutSnapshot(info))
        case "picovim_statusbars":
            guard case .array(let bars)? = info["bars"] else {
                self = .statusBars([])
                return
            }
            self = .statusBars(bars.prefix(64).compactMap(StatusBar.init))
        case "picovim_colors":
            self = .colors(ColorSnapshot(info))
        case "picovim_indent":
            self = .indent(IndentGuides(info))
        case "picovim_scope":
            self = .scope(ScopeSnapshot(info))
        case "picovim_lightbulb":
            self = .lightbulb(Lightbulb(info))
        case "picovim_whichkey":
            self = .keyHints(KeyHints(info))
        case "picovim_extui":
            guard info["taken"] == .bool(true) else { return nil }
            self = .messagesTaken
        case "picovim_picker":
            guard let snapshot = PickerSnapshot(info) else { return nil }
            self = .picker(snapshot)
        case "picovim_line":
            guard let line = CursorLine(info) else { return nil }
            self = .line(line)
        case "picovim_markdown":
            guard let snapshot = MarkdownSnapshot(info) else { return nil }
            self = .markdown(snapshot)
        case "picovim_outline":
            guard let event = OutlineEvent(info) else { return nil }
            self = .outline(event)
        case "picovim_select":
            guard let request = SelectRequest(info) else { return nil }
            self = .select(request)
        case "picovim_input":
            guard let request = InputRequest(info) else { return nil }
            self = .input(request)
        case "picovim_debug":
            guard let state = DebugState(arguments) else { return nil }
            self = .debug(state)
        case "picovim_problems":
            guard let counts = ProblemCounts(arguments) else { return nil }
            self = .problems(counts)
        case "picovim_notify":
            guard case .string? = info["message"] else { return nil }
            var level = Notification.Level.info
            if case .int(let raw)? = info["level"] {
                level = Notification.Level(rawValue: Int(clamping: max(0, min(4, raw)))) ?? .info
            }
            self = .notification(
                Notification(message: text("message", limit: 8000), level: level, title: text("title")))
        case "picovim_progress":
            let id = text("id", limit: 200)
            guard !id.isEmpty, let status = Progress.Status(rawValue: text("status")) else { return nil }
            var percent: Int?
            if case .int(let raw)? = info["percent"] { percent = Int(clamping: max(0, min(100, raw))) }
            self = .progress(
                Progress(
                    id: id, source: text("source", limit: 200), title: text("title", limit: 200),
                    message: text("message", limit: 400), status: status, percent: percent))
        default:
            return nil
        }
    }
}

extension NeovimSession {
    /// One consumer. Notices queue in order, up to a bound.
    package var notices: AsyncStream<EditorNotice> { rpc.notices }

    /// Starts the notice observer: progress from Neovim 0.12's `Progress`
    /// event and from `LspProgress` (0.10), unless fidget or noice is loaded,
    /// and, when `notifications` is true, a native `vim.notify` while it is
    /// still Neovim's own. Call again to switch notifications on or off.
    package func watchNotices(notifications: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [.string(Self.observeNotices), .array([.int(capabilities.channel), .bool(notifications)])])
    }

    private static let observeNotices = #"""
        local channel, native = ...
        local api, uv = vim.api, vim.uv or vim.loop
        _G.__picovim_notices = _G.__picovim_notices or {}
        local state = _G.__picovim_notices

        -- Notifications. Only Neovim's own vim.notify is replaced, so
        -- nvim-notify, noice or a wrapper in the user's configuration wins.
        local function stock(fn)
          local ok, info = pcall(debug.getinfo, fn, 'S')
          if not ok or not info or type(info.source) ~= 'string' then return false end
          return info.source:find('vim/_core/editor', 1, true) ~= nil
            or info.source:find('vim/_editor', 1, true) ~= nil
        end
        if native then
          if stock(vim.notify) then
            state.original = vim.notify
            state.notify = function(msg, level, opts)
              if type(msg) ~= 'string' then msg = vim.inspect(msg) end
              local title = type(opts) == 'table' and type(opts.title) == 'string' and opts.title or ''
              vim.rpcnotify(channel, 'picovim_notify',
                {message = msg:sub(1, 8000), level = tonumber(level) or vim.log.levels.INFO, title = title})
            end
            vim.notify = state.notify
          end
        elseif state.notify and vim.notify == state.notify and state.original then
          vim.notify = state.original
        end

        -- Progress. fidget and noice already show it, so PicoVim stands aside.
        local group = api.nvim_create_augroup('PicoVimNotices' .. channel, { clear = true })
        local sent = {}
        local function owned()
          return package.loaded.fidget ~= nil or package.loaded.noice ~= nil
        end
        local function send(item)
          if owned() then return end
          local now = uv.now()
          local last = sent[item.id]
          -- Language servers can report hundreds of times a second. Starts,
          -- ends and status changes always go; reports at most every 100 ms.
          if item.status == 'running' and last and last.status == 'running' and now - last.time < 100 then return end
          sent[item.id] = item.status == 'running' and { time = now, status = item.status } or nil
          vim.rpcnotify(channel, 'picovim_progress', item)
        end
        if vim.fn.exists('##Progress') == 1 then
          api.nvim_create_autocmd('Progress', { group = group, callback = function(ev)
            local data = ev.data
            if type(data) ~= 'table' or data.id == nil then return end
            local text = data.text
            if type(text) == 'table' then text = table.concat(vim.tbl_map(tostring, text), '') end
            local status = data.status
            if status ~= 'success' and status ~= 'failed' and status ~= 'cancel' then status = 'running' end
            send({ id = 'msg.' .. tostring(data.id), source = tostring(data.source or ''),
                   title = tostring(data.title or ''), message = tostring(text or ''), status = status,
                   percent = tonumber(data.percent) and math.floor(tonumber(data.percent)) or nil })
          end })
        end
        if vim.fn.exists('##LspProgress') == 1 then
          api.nvim_create_autocmd('LspProgress', { group = group, callback = function(ev)
            local data = ev.data
            if type(data) ~= 'table' or type(data.params) ~= 'table' then return end
            local value = data.params.value
            if type(value) ~= 'table' or value.kind == nil then return end
            local client = vim.lsp.get_client_by_id(data.client_id)
            send({ id = 'lsp.' .. tostring(data.client_id) .. '.' .. tostring(data.params.token),
                   source = client and client.name or 'LSP', title = tostring(value.title or ''),
                   message = tostring(value.message or ''), status = value.kind == 'end' and 'success' or 'running',
                   percent = tonumber(value.percentage) and math.floor(tonumber(value.percentage)) or nil })
          end })
        end
        """#
}
