/// What a file strip shows at its right end, each part a menu.
package struct FileStatus: Sendable, Equatable {
    /// 'fileencoding', or 'encoding' when it is empty.
    package let encoding: String
    /// 'fileformat': unix, dos or mac.
    package let format: String
    /// 'expandtab'.
    package let spaces: Bool
    /// The effective indent width: 'shiftwidth', or 'tabstop' when that is 0.
    package let width: Int
    /// 'filetype', empty when Neovim found none.
    package let language: String
    /// 'bomb'.
    package let byteOrderMark: Bool

    package init(
        encoding: String, format: String, spaces: Bool, width: Int, language: String, byteOrderMark: Bool = false
    ) {
        self.encoding = encoding
        self.format = format
        self.spaces = spaces
        self.width = width
        self.language = language
        self.byteOrderMark = byteOrderMark
    }

    init?(_ value: Value) throws {
        guard case .array = value else { return nil }
        let fields = try value.elements(6)
        self.init(
            encoding: try fields[0].text, format: try fields[1].text, spaces: try fields[2].flag,
            width: try fields[3].number, language: try fields[4].text, byteOrderMark: try fields[5].flag)
    }
}

/// A change made from a file strip's status menus.
package enum FileStatusChange: Sendable, Equatable {
    /// Writes the file in another encoding next time (`'fileencoding'`).
    case saveEncoding(String)
    /// Reads the file again as another encoding (`:edit ++enc=`); refused when modified.
    case reopenEncoding(String)
    case format(String)
    case byteOrderMark(Bool)
    /// Spaces or tabs, and the indent width.
    case indent(spaces: Bool, width: Int)
    case language(String)
    /// Neovim's own detection, replacing a filetype chosen by hand.
    case detectLanguage
    /// Every filetype Neovim knows, offered through `vim.ui.select`.
    case chooseLanguage
}

extension NeovimSession {
    /// Applies a status change to the buffer shown in `window`, in that window.
    package func changeFileStatus(_ change: FileStatusChange, window: WindowID) async throws {
        let (kind, value, flag, width): (String, String, Bool, Int) =
            switch change {
            case .saveEncoding(let name): ("save_encoding", name, false, 0)
            case .reopenEncoding(let name): ("reopen_encoding", name, false, 0)
            case .format(let name): ("format", name, false, 0)
            case .byteOrderMark(let on): ("bomb", "", on, 0)
            case .indent(let spaces, let width): ("indent", "", spaces, width)
            case .language(let name): ("language", name, false, 0)
            case .detectLanguage: ("detect", "", false, 0)
            case .chooseLanguage: ("choose", "", false, 0)
            }
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(Self.fileStatusScript),
                .array([.int(window.rawValue), .string(kind), .string(value), .bool(flag), .int(width)]),
            ])
        if case .string(let error) = reply { throw NeovimError.incompatible(error) }
    }

    private static let fileStatusScript = #"""
        local window, kind, value, flag, width = ...
        local api = vim.api
        if not api.nvim_win_is_valid(window) then return 'The split is gone' end
        local buffer = api.nvim_win_get_buf(window)
        local bo = vim.bo[buffer]
        if bo.buftype ~= '' then return 'Only a file has these settings' end
        local ok, err = pcall(api.nvim_win_call, window, function()
          if kind == 'save_encoding' then
            bo.fileencoding = value
          elseif kind == 'reopen_encoding' then
            if bo.modified then error('Save or undo the changes before reopening', 0) end
            if api.nvim_buf_get_name(buffer) == '' then error('The buffer has no file to reopen', 0) end
            vim.cmd('edit ++enc=' .. vim.fn.fnameescape(value))
          elseif kind == 'format' then
            assert(value == 'unix' or value == 'dos' or value == 'mac', 'Unknown line ending')
            bo.fileformat = value
          elseif kind == 'bomb' then
            bo.bomb = flag
          elseif kind == 'indent' then
            assert(width >= 1 and width <= 16, 'Indent width out of range')
            bo.expandtab = flag
            if flag then
              bo.shiftwidth = width
              bo.softtabstop = -1
            else
              -- Tabs: one indent is one tab, shown this wide.
              bo.tabstop = width
              bo.shiftwidth = 0
              bo.softtabstop = 0
            end
          elseif kind == 'language' then
            bo.filetype = value
          elseif kind == 'detect' then
            -- :filetype detect keeps a filetype already set, so ask directly.
            local found = vim.filetype.match({ buf = buffer })
            if found then bo.filetype = found else vim.cmd('filetype detect') end
          elseif kind == 'choose' then
            local kinds = vim.fn.getcompletion('', 'filetype')
            vim.ui.select(kinds, { prompt = 'Language' }, function(choice)
              if choice and api.nvim_buf_is_valid(buffer) then vim.bo[buffer].filetype = choice end
            end)
          else
            error('Unknown change', 0)
          end
        end)
        if not ok then return tostring(err) end
        return vim.NIL
        """#
}
