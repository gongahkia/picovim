import Foundation

/// The working tree as `git status` reports it, for the Source Control panel.
package struct GitStatus: Sendable, Equatable {
    package struct Entry: Sendable, Equatable {
        /// Relative to the repository root.
        package let path: String
        /// The old path of a rename or copy.
        package let from: String
        /// Index and worktree status letters, as in `git status --short`.
        package let index: Character
        package let worktree: Character

        package init(path: String, from: String = "", index: Character, worktree: Character) {
            self.path = path
            self.from = from
            self.index = index
            self.worktree = worktree
        }

        package var untracked: Bool { index == "?" }
        package var conflicted: Bool {
            index == "U" || worktree == "U" || (index == "A" && worktree == "A") || (index == "D" && worktree == "D")
        }
        package var staged: Bool { !untracked && !conflicted && index != " " }
        package var changed: Bool { !untracked && !conflicted && worktree != " " }
    }

    package var branch = ""
    /// "ahead 1, behind 2", or empty.
    package var tracking = ""
    package var entries: [Entry] = []

    package init(branch: String = "", tracking: String = "", entries: [Entry] = []) {
        self.branch = branch
        self.tracking = tracking
        self.entries = entries
    }

    package var conflicts: [Entry] { entries.filter(\.conflicted) }
    package var staged: [Entry] { entries.filter(\.staged) }
    package var changes: [Entry] { entries.filter(\.changed) }
    package var untracked: [Entry] { entries.filter(\.untracked) }

    /// `git status --porcelain=v1 -z --branch` output.
    package init(porcelain data: Data) {
        let fields = data.split(separator: 0, omittingEmptySubsequences: false).map {
            String(decoding: $0, as: UTF8.self)
        }
        var index = 0
        while index < fields.count {
            let field = fields[index]
            index += 1
            if field.hasPrefix("## ") {
                let head = field.dropFirst(3)
                var name = head
                if let bracket = head.range(of: " [") {
                    tracking = String(head[bracket.upperBound...].dropLast())
                    name = head[..<bracket.lowerBound]
                }
                if let dots = name.range(of: "...") { name = name[..<dots.lowerBound] }
                branch = String(name).replacingOccurrences(of: "No commits yet on ", with: "")
                continue
            }
            let letters = Array(field.prefix(2))
            guard letters.count == 2, field.count > 3 else { continue }
            var from = ""
            if letters[0] == "R" || letters[0] == "C", index < fields.count {
                from = fields[index]
                index += 1
            }
            entries.append(Entry(path: String(field.dropFirst(3)), from: from, index: letters[0], worktree: letters[1]))
        }
    }
}

/// Runs git in a repository, off the main thread.
package enum Git {
    package struct Output: Sendable {
        package let status: Int32
        package let output: Data
        package let error: String
        package var succeeded: Bool { status == 0 }
    }

    package static func run(
        _ arguments: [String], in directory: URL, environment extra: [String: String] = [:]
    ) async -> Output {
        guard let git = Executable.find("git") else {
            return Output(status: -1, output: Data(), error: "git was not found")
        }
        return await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = git
            process.arguments = ["-c", "core.quotepath=off", "-c", "color.ui=false"] + arguments
            process.currentDirectoryURL = directory
            var environment = ProcessInfo.processInfo.environment.merging(extra) { $1 }
            // Never stop for a prompt nobody can answer.
            environment["GIT_TERMINAL_PROMPT"] = "0"
            environment["GIT_EDITOR"] = "true"
            process.environment = environment
            let output = Pipe()
            let error = Pipe()
            process.standardOutput = output
            process.standardError = error
            process.standardInput = FileHandle.nullDevice
            let exit = ProcessExit(process)
            do { try process.run() } catch {
                return Output(status: -1, output: Data(), error: "\(error)")
            }
            // Read both pipes concurrently so a full stderr cannot deadlock.
            nonisolated(unsafe) var errorData = Data()
            let reader = Thread { errorData = error.fileHandleForReading.readDataToEndOfFile() }
            reader.start()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            exit.wait()
            while !reader.isFinished { usleep(1000) }
            let message = String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return Output(status: process.terminationStatus, output: data, error: message)
        }.value
    }

    /// The repository holding `directory`, or nil outside one.
    package static func root(of directory: URL) async -> URL? {
        let result = await run(["rev-parse", "--show-toplevel"], in: directory)
        guard result.succeeded else { return nil }
        let path = String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }

    package static func status(_ root: URL) async -> GitStatus? {
        let result = await run(["status", "--porcelain=v1", "-z", "--branch", "--untracked-files=all"], in: root)
        return result.succeeded ? GitStatus(porcelain: result.output) : nil
    }

    /// Stages paths; returns git's error, or nil.
    package static func stage(_ paths: [String], in root: URL) async -> String? {
        let result = await run(["--literal-pathspecs", "add", "--"] + paths, in: root)
        return result.succeeded ? nil : result.error
    }

    /// Unstages paths, keeping their changes in the working tree.
    package static func unstage(_ paths: [String], in root: URL) async -> String? {
        var result = await run(["--literal-pathspecs", "restore", "--staged", "--"] + paths, in: root)
        if !result.succeeded {
            // Before the first commit there is no HEAD to restore from.
            result = await run(["--literal-pathspecs", "rm", "--cached", "-q", "--"] + paths, in: root)
        }
        return result.succeeded ? nil : result.error
    }

    /// Commits what is staged, or with `amend` replaces the last commit;
    /// returns git's error, or nil. Hooks run as for any `git commit`.
    package static func commit(_ message: String, amend: Bool = false, in root: URL) async -> String? {
        let result = await run(["commit", "-q"] + (amend ? ["--amend"] : []) + ["-m", message], in: root)
        guard !result.succeeded else { return nil }
        let text = result.error.isEmpty ? String(decoding: result.output, as: UTF8.self) : result.error
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// One commit in `git log`, for Source Control's history.
package struct GitCommit: Sendable, Equatable {
    package let hash: String
    package let short: String
    package let author: String
    /// Relative, as `git log` says it: "3 hours ago".
    package let date: String
    package let subject: String
    /// Branch and tag names pointing here, as `%D` gives them.
    package let refs: String

    package init(hash: String, short: String, author: String, date: String, subject: String, refs: String = "") {
        self.hash = hash
        self.short = short
        self.author = author
        self.date = date
        self.subject = subject
        self.refs = refs
    }

    /// The format `parse` reads: unit separators between fields, record
    /// separators between commits.
    package static let format = "--format=%H%x1f%h%x1f%an%x1f%ar%x1f%s%x1f%D%x1e"

    package static func parse(_ data: Data) -> [GitCommit] {
        String(decoding: data, as: UTF8.self).split(separator: "\u{1e}").compactMap { record in
            let fields = record.trimmingCharacters(in: .newlines).split(
                separator: "\u{1f}", omittingEmptySubsequences: false
            ).map(String.init)
            guard fields.count >= 6, !fields[0].isEmpty else { return nil }
            return GitCommit(
                hash: fields[0], short: fields[1], author: fields[2], date: fields[3], subject: fields[4],
                refs: fields[5])
        }
    }
}

extension Git {
    /// The newest `limit` commits on HEAD; empty before the first commit.
    package static func log(_ root: URL, limit: Int = 300) async -> [GitCommit] {
        let result = await run(["log", "-n", String(limit), GitCommit.format], in: root)
        return result.succeeded ? GitCommit.parse(result.output) : []
    }

    /// HEAD's full message, for amending; nil before the first commit.
    package static func lastMessage(_ root: URL) async -> String? {
        let result = await run(["log", "-1", "--format=%B"], in: root)
        guard result.succeeded else { return nil }
        return String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Hunk commands for the current buffer, through gitsigns, vim-gitgutter or
/// mini.diff. Only gitsigns has `blame`.
package enum HunkAction: String, Sendable, CaseIterable {
    case next, previous, stage, reset, preview, blame
}

extension NeovimSession {
    /// The loaded plugin that hunk commands go through, with the user's setup;
    /// nil without one.
    package func hunkPlugin() async throws -> String? {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(Self.hunksScript + "\nreturn git_plugin()"),
                .array([]),
            ])
        if case .string(let name) = reply { return name }
        return nil
    }

    /// Runs a hunk command; returns Neovim's error, or empty.
    package func hunk(_ action: HunkAction) async throws -> String {
        let reply = try await rpc.call("nvim_exec_lua", [.string(Self.hunkScript), .array([.string(action.rawValue)])])
        if case .string(let error) = reply { return error }
        return ""
    }

    /// Opens `path` beside the version in the index (or, for a staged
    /// change, in HEAD) in Vim's diff mode. With gitsigns loaded, through
    /// its `diffthis`.
    package func diff(_ path: String, root: String, staged: Bool = false) async throws -> String {
        let reply = try await rpc.call(
            "nvim_exec_lua", [.string(Self.diffScript), .array([.string(path), .string(root), .bool(staged)])])
        if case .string(let error) = reply { return error }
        return ""
    }

    /// Shows a commit in the current window: fugitive's commit buffer when
    /// fugitive is loaded, otherwise `git show` in a read-only buffer.
    package func showCommit(_ hash: String, root: String) async throws -> String {
        let reply = try await rpc.call(
            "nvim_exec_lua", [.string(Self.showCommitScript), .array([.string(hash), .string(root)])])
        if case .string(let error) = reply { return error }
        return ""
    }

    private static let showCommitScript = #"""
        local hash, root = ...
        local api = vim.api
        local ok, err = pcall(function()
          if api.nvim_win_get_config(0).relative ~= '' then vim.cmd('wincmd p') end
          -- fugitive's commit buffer, when the current buffer is in this repository.
          if vim.fn.exists(':Gedit') == 2 and vim.fn.FugitiveWorkTree() == vim.fs.normalize(root) then
            vim.cmd('Gedit ' .. hash)
            return
          end
          local shown = vim.system({ 'git', '-c', 'color.ui=false', 'show', '--stat', '--patch', '--format=fuller', hash },
            { cwd = root, text = true }):wait()
          if shown.code ~= 0 then error(vim.trim(shown.stderr ~= '' and shown.stderr or 'git show failed')) end
          local name = 'picovim://commit/' .. hash
          local buffer = vim.fn.bufnr('^' .. name .. '$')
          if buffer == -1 then
            buffer = api.nvim_create_buf(true, true)
            api.nvim_buf_set_name(buffer, name)
          end
          vim.bo[buffer].modifiable = true
          api.nvim_buf_set_lines(buffer, 0, -1, false, vim.split(shown.stdout, '\n', { trimempty = true }))
          vim.bo[buffer].modifiable = false
          vim.bo[buffer].modified = false
          vim.bo[buffer].bufhidden = 'wipe'
          vim.bo[buffer].filetype = 'git'
          vim.cmd("normal! m'")
          api.nvim_win_set_buf(0, buffer)
        end)
        if ok then return '' end
        return (tostring(err):gsub('^.-:%d+: ', ''):gsub('^Vim%(%a+%):', ''))
        """#

    /// Asks Neovim to re-read buffers whose files changed and lets gitsigns
    /// see the new index.
    package func gitChanged() async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    "pcall(vim.cmd, 'silent! checktime') local ok, gs = pcall(require, 'gitsigns') if ok and package.loaded.gitsigns and gs.refresh then pcall(gs.refresh) end if vim.fn.exists(':GitGutterAll') == 2 then pcall(vim.cmd, 'GitGutterAll') end"
                ),
                .array([]),
            ])
    }

    private static let hunkScript =
        hunksScript + #"""

            local action = ...
            local ok, err = pcall(function()
              local plugin = git_plugin()
              if vim.api.nvim_win_get_config(0).relative ~= '' then vim.cmd('wincmd p') end
              if plugin == 'gitgutter' then
                local name = ({ next = 'NextHunk', previous = 'PrevHunk', stage = 'StageHunk', reset = 'UndoHunk',
                  preview = 'PreviewHunk' })[action]
                if not name then error('vim-gitgutter has no ' .. action) end
                return vim.cmd('GitGutter' .. name)
              elseif plugin == 'mini.diff' then
                local diff, line = _G.MiniDiff, vim.fn.line('.')
                if action == 'next' or action == 'previous' then
                  return diff.goto_hunk(action == 'next' and 'next' or 'prev')
                elseif action == 'preview' then
                  return diff.toggle_overlay(0)
                elseif action == 'blame' then
                  error('mini.diff has no blame')
                end
                for _, hunk in ipairs((git_hunks(vim.api.nvim_get_current_buf()))) do
                  local first = math.max(hunk.start, 1)
                  local last = first + math.max(hunk.count, 1) - 1
                  if line >= first and line <= last then
                    return diff.do_hunks(0, action == 'stage' and 'apply' or 'reset', { line_start = first, line_end = last })
                  end
                end
                error('no change on this line')
              end
              local gs = require('gitsigns')
              if action == 'next' or action == 'previous' then
                local direction = action == 'next' and 'next' or 'prev'
                if gs.nav_hunk then gs.nav_hunk(direction) else gs[direction .. '_hunk']() end
              elseif action == 'blame' then
                gs.blame_line({ full = true })
              else
                gs[action .. '_hunk']()
              end
            end)
            if ok then return '' end
            return (tostring(err):gsub('^.-:%d+: ', ''))
            """#

    private static let diffScript = #"""
        local path, root, staged = ...
        local ok, err = pcall(function()
          if vim.api.nvim_win_get_config(0).relative ~= '' then vim.cmd('wincmd p') end
          local full = root .. '/' .. path
          -- `:drop` refuses a file with unsaved changes, even one on show.
          local open = vim.fn.win_findbuf(vim.fn.bufnr('^' .. vim.fn.escape(full, '\\*?[{,') .. '$'))[1]
          if open then vim.api.nvim_set_current_win(open) else vim.cmd('tab drop ' .. vim.fn.fnameescape(full)) end
          -- Only a gitsigns the user set up; requiring it here would load it bare.
          local gs = package.loaded.gitsigns
          if gs and gs.diffthis and vim.b.gitsigns_status_dict then
            -- '~' would be the commit before HEAD.
            gs.diffthis(staged and 'HEAD' or nil)
            return
          end
          local base = staged and 'HEAD:' or ':'
          local lines = vim.fn.systemlist({ 'git', '-C', root, 'show', base .. path })
          if vim.v.shell_error ~= 0 then lines = {} end
          local filetype = vim.bo.filetype
          vim.cmd('diffthis')
          vim.cmd('leftabove vnew')
          vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
          vim.bo.buftype, vim.bo.bufhidden, vim.bo.swapfile = 'nofile', 'wipe', false
          vim.bo.filetype = filetype
          vim.bo.modifiable = false
          pcall(vim.api.nvim_buf_set_name, 0, (staged and 'HEAD://' or 'index://') .. path)
          vim.cmd('diffthis')
          vim.cmd('wincmd p')
        end)
        if ok then return '' end
        return (tostring(err):gsub('^.-:%d+: ', ''):gsub('^Vim%(%a+%):', ''))
        """#
}

/// Waits for a short command to exit. On macOS `waitUntilExit()` often returns
/// about 70 ms late when it is called just as the command ends.
private struct ProcessExit {
    private let process: Process
    private let ended = DispatchSemaphore(value: 0)

    /// Made before the process runs.
    init(_ process: Process) {
        self.process = process
        #if canImport(Darwin)
            process.terminationHandler = { [ended] _ in ended.signal() }
        #endif
    }

    func wait() {
        #if canImport(Darwin)
            ended.wait()
        #else
            process.waitUntilExit()
        #endif
    }
}
