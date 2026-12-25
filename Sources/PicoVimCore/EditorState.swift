public struct BufferID: Sendable, Hashable {
    public let rawValue: Int
}

public struct WindowID: Sendable, Hashable {
    public let rawValue: Int
}

public struct TabpageID: Sendable, Hashable {
    public let rawValue: Int
}

public struct EditorState: Sendable, Equatable {
    public struct Buffer: Sendable, Equatable {
        public let id: BufferID
        public let name: String
        public let listed: Bool
        public let modified: Bool
        package let readOnly: Bool
        package let kind: String
        package let loaded: Bool
        /// Encoding, line endings, indent and language; loaded file buffers only.
        package let status: FileStatus?
    }

    public struct Window: Sendable, Equatable {
        public let id: WindowID
        public let buffer: BufferID
        public let row: Int
        public let column: Int
        public let width: Int
        public let height: Int
        package let floating: Bool
        package let customBar: Bool
    }

    public struct Tabpage: Sendable, Equatable {
        public let id: TabpageID
        public let currentWindow: WindowID
        public let windows: [Window]
    }

    public let currentTabpage: TabpageID
    public let tabpages: [Tabpage]
    public let buffers: [Buffer]
    public var listedBuffers: [Buffer] { buffers.filter(\.listed) }
    package let customTabline: Bool
    /// The file strips' order set by dragging; may name buffers that are gone.
    package let fileOrder: [BufferID]
    package let popupVisible: Bool
    package let columns: Int
    package let rows: Int

    // Read the relationships in a single Neovim turn. No globals, callbacks or
    // cached ownership, and no interpolation of client-provided strings.
    static let query = """
        local api = vim.api
        local count, last = ...
        local ids = api.nvim_list_bufs()
        local buffers, tabs = vim.NIL, {}
        if count ~= #ids or last ~= ids[#ids] then
          buffers = {}
          for _, b in ipairs(ids) do
            local bo = vim.bo[b]
            local loaded, status = api.nvim_buf_is_loaded(b), vim.NIL
            if loaded and bo.buftype == '' then
              local width = bo.shiftwidth ~= 0 and bo.shiftwidth or bo.tabstop
              status = { bo.fileencoding ~= '' and bo.fileencoding or vim.o.encoding, bo.fileformat,
                         bo.expandtab, width, bo.filetype, bo.bomb }
            end
            buffers[#buffers + 1] = { b, api.nvim_buf_get_name(b), bo.buflisted, bo.modified,
                                      bo.readonly, bo.buftype, loaded, status }
          end
        end
        for _, t in ipairs(api.nvim_list_tabpages()) do
          local windows = {}
          for _, w in ipairs(api.nvim_tabpage_list_wins(t)) do
            local pos = api.nvim_win_get_position(w)
            local config = api.nvim_win_get_config(w)
            if not config.hide then windows[#windows + 1] = { w, api.nvim_win_get_buf(w), pos[1], pos[2],
                                    api.nvim_win_get_width(w), api.nvim_win_get_height(w),
                                    config.relative ~= '' or config.external == true, vim.wo[w].winbar ~= '' } end
          end
          tabs[#tabs + 1] = { t, api.nvim_tabpage_get_win(t), windows }
        end
        return { api.nvim_get_current_tabpage(), tabs, buffers, vim.o.tabline ~= '', vim.o.columns, vim.o.lines,
                 vim.fn.pumvisible() == 1 and not _G.__picovim_popup, _G.__picovim_file_order or {} }
        """

    init(_ response: Value, reusing previous: [Buffer]? = nil) throws {
        let state = try response.elements(8)
        popupVisible = try state[6].flag
        fileOrder = try state[7].elements().map { try BufferID(rawValue: $0.number) }
        currentTabpage = try .init(rawValue: state[0].number)
        customTabline = try state[3].flag
        columns = try state[4].number
        rows = try state[5].number
        tabpages = try state[1].elements(1).map { tab in
            let fields = try tab.elements(3)
            let windows = try fields[2].elements(1).map { window in
                let w = try window.elements(8)
                return try Window(
                    id: .init(rawValue: w[0].number), buffer: .init(rawValue: w[1].number),
                    row: w[2].number, column: w[3].number, width: w[4].number, height: w[5].number,
                    floating: w[6].flag, customBar: w[7].flag)
            }
            return try Tabpage(
                id: .init(rawValue: fields[0].number),
                currentWindow: .init(rawValue: fields[1].number), windows: windows)
        }
        if let previous, case .null = state[2] {
            buffers = previous
            return
        }
        buffers = try state[2].elements().map { buffer in
            let b = try buffer.elements(7)
            return try Buffer(
                id: .init(rawValue: b[0].number), name: b[1].text, listed: b[2].flag, modified: b[3].flag,
                readOnly: b[4].flag, kind: b[5].text, loaded: b[6].flag,
                status: b.count > 7 ? FileStatus(b[7]) : nil)
        }
    }
}

/// Invalidation hints only. Use a fresh read for authoritative text.
public enum BufferEvent: Sendable, Equatable {
    case changed(BufferID, tick: Int)
    case detached(BufferID)

    init?(method: String, arguments: [Value], type: Int8) throws {
        guard let first = arguments.first else { throw NeovimError.malformed(method) }
        let buffer = try BufferID(rawValue: first.handle(type: type))
        if method == "nvim_buf_detach_event" {
            self = .detached(buffer)
        } else {
            guard arguments.count >= 2 else { throw NeovimError.malformed(method) }
            // A null changedtick represents a display-only preview.
            guard arguments[1] != .null else { return nil }
            self = try .changed(buffer, tick: arguments[1].number)
        }
    }
}
