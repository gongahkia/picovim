import Foundation

/// Where PicoVim keeps the last session for each folder it opened. The file
/// name carries the folder's name, for people browsing the folder, and a
/// hash of its full path, so two folders with one name never collide.
package enum SessionFiles {
    package static func file(for directory: String, in root: URL) -> URL {
        let path = (directory as NSString).standardizingPath
        let name = (path as NSString).lastPathComponent
        let readable = String(
            name.unicodeScalars.map {
                CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0) ? Character($0) : "_"
            }
            .prefix(40))
        return root.appendingPathComponent("\(readable.isEmpty ? "root" : readable)-\(hash(path)).vim")
    }

    /// 64-bit FNV-1a, stable across launches and machines, as hex.
    static func hash(_ text: String) -> String {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            value ^= UInt64(byte)
            value &*= 0x0000_0100_0000_01b3
        }
        return String(value, radix: 16).leftPadded(to: 16)
    }
}

extension String {
    fileprivate func leftPadded(to length: Int) -> String {
        count >= length ? self : String(repeating: "0", count: length - count) + self
    }
}

/// What restoring found.
package struct SessionRestore: Equatable, Sendable {
    /// Files listed after restoring; 0 when there was nothing to restore.
    package var files = 0
    /// A session plugin or autocommand that handles sessions instead.
    package var asideFor = ""
    /// Why it did not restore: the user already opened or edited something.
    package var skipped = ""
    package var error = ""

    package init(files: Int = 0, asideFor: String = "", skipped: String = "", error: String = "") {
        self.files = files
        self.asideFor = asideFor
        self.skipped = skipped
        self.error = error
    }
}

extension NeovimSession {
    /// While `enabled`, writes the session to `file` as Neovim quits, unless a
    /// session plugin is in charge; with no file left open it removes the
    /// file instead, so an empty session is never restored.
    package func saveSessionOnQuit(to file: String, enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [
                .string(Self.sessionPrelude + "\n" + Self.saveScript),
                .array([.int(capabilities.channel), .string(file), .bool(enabled)]),
            ])
    }

    /// Restores the session in `file` when nothing has been opened or edited
    /// yet and no session plugin is in charge.
    package func restoreSession(from file: String) async throws -> SessionRestore {
        // After the user's configuration and VimEnter, so plugins that load
        // then (and set up session handling) are seen. Give up after 10 s.
        for _ in 0..<100 {
            let entered = try await rpc.call("nvim_get_vvar", [.string("vim_did_enter")])
            if entered == .int(1) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(Self.sessionPrelude + "\n" + Self.restoreScript),
                .array([.int(capabilities.channel), .string(file)]),
            ])
        guard case .map(let info) = reply else { return SessionRestore(error: "Neovim gave no answer") }
        func text(_ key: String) -> String {
            if case .string(let value)? = info[key] { return value }
            return ""
        }
        var files = 0
        if case .int(let count)? = info["files"] { files = count }
        return SessionRestore(files: files, asideFor: text("aside"), skipped: text("skipped"), error: text("error"))
    }

    /// Shared by both: what counts as a session plugin, and as a file.
    private static let sessionPrelude = #"""
        local channel = ...
        local api = vim.api
        local own = 'PicoVimSession' .. channel
        local P = {}
        function P.aside()
          for module, name in pairs({ persistence = 'persistence.nvim', ['auto-session'] = 'auto-session',
            possession = 'possession.nvim', ['mini.sessions'] = 'mini.sessions' }) do
            if package.loaded[module] then return name end
          end
          -- lazy.nvim knows about plugins that will load later, on an event.
          if package.loaded.lazy then
            local ok, config = pcall(require, 'lazy.core.config')
            if ok and type(config.plugins) == 'table' then
              for _, name in ipairs({ 'persistence.nvim', 'auto-session', 'possession.nvim', 'mini.sessions' }) do
                if config.plugins[name] then return name end
              end
            end
          end
          -- An ungrouped SessionLoadPost is the user's own session handling;
          -- plugins put theirs in a group.
          for _, command in ipairs(api.nvim_get_autocmds({ event = 'SessionLoadPost' })) do
            if command.group == nil and command.group_name ~= own then return 'your SessionLoadPost autocommand' end
          end
        end
        function P.files()
          local count = 0
          for _, buffer in ipairs(api.nvim_list_bufs()) do
            local name = api.nvim_buf_get_name(buffer)
            if vim.bo[buffer].buflisted and vim.bo[buffer].buftype == '' and name ~= ''
              and vim.fn.isdirectory(name) == 0 then
              count = count + 1
            end
          end
          return count
        end
        """#

    private static let saveScript = #"""
        local _, file, enabled = ...
        local group = api.nvim_create_augroup(own, { clear = true })
        if not enabled then return end
        api.nvim_create_autocmd('VimLeavePre', {
          group = group,
          callback = function()
            if P.aside() then return end
            if P.files() == 0 then
              os.remove(file)
              return
            end
            vim.fn.mkdir(vim.fn.fnamemodify(file, ':h'), 'p')
            -- Files, windows, tabs, folds and the folder; never options or
            -- globals, which would override the user's configuration.
            local saved = vim.o.sessionoptions
            vim.o.sessionoptions = 'buffers,curdir,folds,tabpages,winsize'
            pcall(vim.cmd, 'silent mksession! ' .. vim.fn.fnameescape(file))
            vim.o.sessionoptions = saved
          end,
        })
        """#

    private static let restoreScript = #"""
        local _, file = ...
        local plugin = P.aside()
        if plugin then return { aside = plugin } end
        if vim.fn.filereadable(file) == 0 then return { files = 0 } end
        for _, buffer in ipairs(api.nvim_list_bufs()) do
          if vim.bo[buffer].modified then return { skipped = 'a buffer has changes' } end
        end
        if P.files() > 0 then return { skipped = 'files are already open' } end
        local ok, problem = pcall(vim.cmd, 'silent source ' .. vim.fn.fnameescape(file))
        if not ok then return { error = tostring(problem) } end
        -- The folder PicoVim was opened on shows as a directory buffer; drop it
        -- once no window shows it.
        for _, buffer in ipairs(api.nvim_list_bufs()) do
          local name = api.nvim_buf_get_name(buffer)
          if name ~= '' and vim.fn.isdirectory(name) == 1 and #vim.fn.win_findbuf(buffer) == 0
            and not vim.bo[buffer].modified then
            pcall(api.nvim_buf_delete, buffer, {})
          end
        end
        return { files = P.files() }
        """#
}
