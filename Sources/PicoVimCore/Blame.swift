import Foundation

/// Who last changed one line, from `git blame --line-porcelain`.
package struct BlameLine: Equatable, Sendable {
    package let commit: String
    package let author: String
    package let email: String
    package let time: Date
    package let summary: String
    /// The line has changes that are not committed yet.
    package var uncommitted: Bool { commit.allSatisfy { $0 == "0" } }
}

/// Blame for every line of a file, indexed by 1-based line.
package struct FileBlame: Equatable, Sendable {
    package let lines: [BlameLine]

    package subscript(line: Int) -> BlameLine? { line >= 1 && line <= lines.count ? lines[line - 1] : nil }

    /// Parses `--line-porcelain` output, where every line repeats its commit's fields.
    package init(porcelain data: Data) {
        var lines: [BlameLine] = []
        var commit = ""
        var fields: [String: String] = [:]
        var expectHeader = true
        for raw in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) {
            if raw.first == UInt8(ascii: "\t") {
                // The line's content ends its record.
                lines.append(
                    BlameLine(
                        commit: commit, author: fields["author"] ?? "", email: fields["author-mail"] ?? "",
                        time: Date(timeIntervalSince1970: TimeInterval(fields["author-time"] ?? "") ?? 0),
                        summary: fields["summary"] ?? ""))
                fields = [:]
                expectHeader = true
                continue
            }
            let text = String(decoding: raw, as: UTF8.self)
            if expectHeader {
                guard let hash = text.split(separator: " ").first, hash.count >= 7,
                    hash.allSatisfy(\.isHexDigit)
                else { continue }
                commit = String(hash)
                expectHeader = false
                continue
            }
            if let space = text.firstIndex(of: " ") {
                fields[String(text[..<space])] = String(text[text.index(after: space)...])
            }
        }
        self.lines = lines
    }
}

extension Git {
    /// Blames `file` as committed plus its saved working-tree changes; nil
    /// for an untracked or unreadable file.
    package static func blame(_ file: URL, in root: URL) async -> FileBlame? {
        let result = await run(["blame", "--line-porcelain", "--", file.path], in: root)
        guard result.succeeded else { return nil }
        return FileBlame(porcelain: result.output)
    }

    /// The commit's message, author, date and changed files, for display.
    package static func show(_ commit: String, in root: URL) async -> String? {
        guard commit.count >= 7, commit.allSatisfy(\.isHexDigit) else { return nil }
        let result = await run(
            [
                "show", "--stat", "--no-color", "--date=format:%e %B %Y, %H:%M",
                "--format=%H%nAuthor: %an <%ae>%nDate:   %ad%n%n%B",
                commit,
            ],
            in: root)
        guard result.succeeded else { return nil }
        return String(decoding: result.output, as: UTF8.self)
    }

    /// The configured `user.email`, to show the user's own lines as "You".
    package static func userEmail(in root: URL) async -> String? {
        let result = await run(["config", "user.email"], in: root)
        let email = String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return result.succeeded && !email.isEmpty ? email : nil
    }
}

/// The current window's file and line, for blame.
package struct CursorLine: Equatable, Sendable {
    package let path: String
    package let line: Int
    package let modified: Bool
    /// A plugin that already shows line blame, which PicoVim leaves it to.
    package let asideFor: String

    package init(path: String, line: Int, modified: Bool, asideFor: String = "") {
        self.path = path
        self.line = line
        self.modified = modified
        self.asideFor = asideFor
    }

    init?(_ info: [String: Value]) {
        guard case .int(let line)? = info["line"] else { return nil }
        let path = (try? info["path"]?.text) ?? ""
        self.init(
            path: path, line: line, modified: info["modified"] == .bool(true),
            asideFor: (try? info["aside"]?.text) ?? "")
    }
}

extension NeovimSession {
    /// Sends `picovim_line` while `enabled`: 200 ms after the cursor rests on
    /// a new line, a buffer is entered, written or changed. Only for normal
    /// file buffers; other buffers send an empty path.
    package func watchCursorLine(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.lineScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    private static let lineScript = #"""
        local channel, enabled = ...
        local api = vim.api
        local group = api.nvim_create_augroup('PicoVimLine' .. channel, { clear = true })
        local key = '__picovim_line_' .. channel
        _G[key] = (_G[key] or 0) + 1
        local generation = _G[key]
        if not enabled then return end

        -- Inline blame a plugin already draws.
        local function aside()
          local gitsigns = package.loaded['gitsigns.config']
          if gitsigns and gitsigns.config and gitsigns.config.current_line_blame then return 'gitsigns' end
          if package.loaded.gitblame and vim.g.gitblame_enabled ~= 0 then return 'git-blame.nvim' end
          return ''
        end

        local timer, last = nil, nil
        local function send()
          if _G[key] ~= generation or api.nvim_win_get_config(0).relative ~= '' then return end
          local buffer = api.nvim_get_current_buf()
          local path = vim.bo[buffer].buftype == '' and api.nvim_buf_get_name(buffer) or ''
          local payload = { path = path, line = api.nvim_win_get_cursor(0)[1], modified = vim.bo[buffer].modified,
                            aside = aside() }
          local signature = table.concat({ payload.path, payload.line, tostring(payload.modified), payload.aside }, '\0')
          if signature == last then return end
          last = signature
          pcall(vim.rpcnotify, channel, 'picovim_line', payload)
        end
        local function soon()
          if timer then timer:stop() else timer = (vim.uv or vim.loop).new_timer() end
          timer:start(200, 0, vim.schedule_wrap(send))
        end
        local events = { 'CursorMoved', 'CursorMovedI', 'BufEnter', 'BufWritePost', 'TextChanged', 'InsertLeave' }
        -- 0.13 replaces BufModifiedSet with OptionSet modified.
        if vim.fn.exists('##BufModifiedSet') == 1 then table.insert(events, 'BufModifiedSet') end
        api.nvim_create_autocmd(events, { group = group, callback = soon })
        api.nvim_create_autocmd('OptionSet', { group = group, pattern = 'modified', callback = soon })
        -- A write changes the file under the same line: send again.
        api.nvim_create_autocmd('BufWritePost', { group = group, callback = function() last = nil end })
        soon()
        """#
}
