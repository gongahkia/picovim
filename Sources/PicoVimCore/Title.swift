/// The current window's buffer, for the native title bar, the proxy icon,
/// the edited dot and Open Recent. A hint only: it never drives editing.
public struct EditorTitle: Equatable, Sendable {
    /// Absolute buffer name, or empty for an unnamed buffer.
    public let path: String
    /// 'buftype': empty for a file, "terminal", "help", "nofile" and so on.
    public let kind: String
    public let modified: Bool
    /// Neovim's current working directory for that window.
    public let directory: String
    /// Whether the Normal highlight has its own background. Neovim reports
    /// black or white to the UI when it has none, as with transparent.nvim,
    /// so this is the only way to tell. nil when not reported.
    public let normalBackground: Bool?

    public init(
        path: String, kind: String = "", modified: Bool = false, directory: String, normalBackground: Bool? = nil
    ) {
        self.path = path
        self.kind = kind
        self.modified = modified
        self.directory = directory
        self.normalBackground = normalBackground
    }

    init?(_ arguments: [Value]) {
        guard arguments.count == 1, case .map(let info) = arguments[0],
            case .string(let path)? = info["path"], case .string(let kind)? = info["kind"],
            case .bool(let modified)? = info["modified"], case .string(let directory)? = info["cwd"]
        else { return nil }
        var normal: Bool?
        if case .bool(let value)? = info["normal_bg"] { normal = value }
        self.init(path: path, kind: kind, modified: modified, directory: directory, normalBackground: normal)
    }

    /// A real file on disk, as opposed to a terminal, help or scratch buffer.
    public var isFile: Bool { kind.isEmpty && path.hasPrefix("/") }
}

extension NeovimSession {
    /// One consumer. Only the newest title is kept.
    package var titles: AsyncStream<EditorTitle> { rpc.titles }

    /// A session-local autocommand group, like the workspace observer. It
    /// reads but never changes options, and stops when Neovim exits.
    package func watchTitle() async throws {
        try await rpc.call("nvim_exec_lua", [.string(Self.observeTitle), .array([.int(capabilities.channel)])])
    }

    private static let observeTitle = #"""
        local channel = ...
        local api = vim.api
        local group = api.nvim_create_augroup('PicoVimTitle' .. channel, { clear = true })
        local pending, last = false, nil
        local function changed()
          if pending then return end
          pending = true
          vim.schedule(function()
            pending = false
            if vim.v.exiting ~= vim.NIL then return end
            -- Floating pickers and prompts (Telescope, Lazy, Mason) keep the
            -- title of the file underneath.
            if api.nvim_win_get_config(0).relative ~= '' then return end
            local buf = api.nvim_get_current_buf()
            if vim.bo[buf].buftype == 'prompt' then return end
            local name = api.nvim_buf_get_name(buf)
            if name ~= '' and vim.bo[buf].buftype == '' then name = vim.fn.fnamemodify(name, ':p') end
            local ok, normal = pcall(api.nvim_get_hl, 0, { name = 'Normal', link = false })
            local title = { path = name, kind = vim.bo[buf].buftype, modified = vim.bo[buf].modified,
                            cwd = vim.fn.getcwd(), normal_bg = not ok or normal.bg ~= nil }
            if vim.deep_equal(title, last) then return end
            last = title
            vim.rpcnotify(channel, 'picovim_title', title)
          end)
        end
        local events = {'VimEnter','BufEnter','WinEnter','TabEnter','BufFilePost','BufWritePost',
                        'DirChanged','TermOpen','TermClose','BufModifiedSet','ColorScheme'}
        for i = #events, 1, -1 do
          if vim.fn.exists('##' .. events[i]) == 0 then table.remove(events, i) end
        end
        api.nvim_create_autocmd(events, { group = group, callback = changed })
        -- 0.13 reports 'modified' changes through OptionSet.
        api.nvim_create_autocmd('OptionSet', { group = group, pattern = 'modified', callback = changed })
        -- Theme plugins such as transparent.nvim clear Normal after ColorScheme;
        -- the scheduled check runs after their handlers.
        api.nvim_create_autocmd('OptionSet', { group = group, pattern = 'background', callback = changed })
        changed()
        """#
}
