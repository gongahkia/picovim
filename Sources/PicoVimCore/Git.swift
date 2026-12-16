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

    package static func run(_ arguments: [String], in directory: URL) async -> Output {
        guard let git = Executable.find("git") else {
            return Output(status: -1, output: Data(), error: "git was not found")
        }
        return await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = git
            process.arguments = ["-c", "core.quotepath=off", "-c", "color.ui=false"] + arguments
            process.currentDirectoryURL = directory
            var environment = ProcessInfo.processInfo.environment
            // Never stop for a prompt nobody can answer.
            environment["GIT_TERMINAL_PROMPT"] = "0"
            environment["GIT_EDITOR"] = "true"
            process.environment = environment
            let output = Pipe()
            let error = Pipe()
            process.standardOutput = output
            process.standardError = error
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch {
                return Output(status: -1, output: Data(), error: "\(error)")
            }
            // Read both pipes concurrently so a full stderr cannot deadlock.
            nonisolated(unsafe) var errorData = Data()
            let reader = Thread { errorData = error.fileHandleForReading.readDataToEndOfFile() }
            reader.start()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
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
        let result = await run(["add", "--"] + paths, in: root)
        return result.succeeded ? nil : result.error
    }

    /// Unstages paths, keeping their changes in the working tree.
    package static func unstage(_ paths: [String], in root: URL) async -> String? {
        var result = await run(["restore", "--staged", "--"] + paths, in: root)
        if !result.succeeded {
            // Before the first commit there is no HEAD to restore from.
            result = await run(["rm", "--cached", "-q", "--"] + paths, in: root)
        }
        return result.succeeded ? nil : result.error
    }

    /// Commits what is staged; returns git's error, or nil.
    package static func commit(_ message: String, in root: URL) async -> String? {
        let result = await run(["commit", "-q", "-m", message], in: root)
        guard !result.succeeded else { return nil }
        let text = result.error.isEmpty ? String(decoding: result.output, as: UTF8.self) : result.error
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Hunk commands for the current buffer, through gitsigns.nvim.
package enum HunkAction: String, Sendable, CaseIterable {
    case next, previous, stage, reset, preview, blame
}

extension NeovimSession {
    /// Whether gitsigns.nvim is loaded, so hunk commands run with the user's setup.
    package func hasGitsigns() async throws -> Bool {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string("return package.loaded.gitsigns ~= nil"),
                .array([]),
            ])
        return reply == .bool(true)
    }

    /// Runs a gitsigns hunk command; returns Neovim's error, or empty.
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

    /// Asks Neovim to re-read buffers whose files changed and lets gitsigns
    /// see the new index.
    package func gitChanged() async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    "pcall(vim.cmd, 'silent! checktime') local ok, gs = pcall(require, 'gitsigns') if ok and package.loaded.gitsigns and gs.refresh then pcall(gs.refresh) end"
                ),
                .array([]),
            ])
    }

    private static let hunkScript = #"""
        local action = ...
        local ok, err = pcall(function()
          local gs = require('gitsigns')
          if vim.api.nvim_win_get_config(0).relative ~= '' then vim.cmd('wincmd p') end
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
          vim.cmd('tab drop ' .. vim.fn.fnameescape(full))
          -- Only a gitsigns the user set up; requiring it here would load it bare.
          local gs = package.loaded.gitsigns
          if gs and gs.diffthis and vim.b.gitsigns_status_dict then
            gs.diffthis(staged and '~' or nil)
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
