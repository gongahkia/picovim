import Foundation

/// Finds command-line tools such as `rg` on PATH and in the usual install
/// locations, since an app started from Finder has a short PATH.
package enum Executable {
    package static func find(_ name: String, path: String? = ProcessInfo.processInfo.environment["PATH"]) -> URL? {
        var directories = (path ?? "").split(separator: ":").map(String.init)
        directories += ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        directories += [home + "/.cargo/bin", home + "/.local/bin"]
        for directory in directories where !directory.isEmpty {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}

/// Runs a tool and collects its output off the main thread. Cancelling the
/// task stops the process.
enum ToolRun {
    /// Calls `line` for each output line until it returns false or the
    /// process ends. Returns whether every line was read.
    static func lines(
        _ executable: URL, _ arguments: [String], in directory: URL, line: (Substring) -> Bool
    ) async -> Bool {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        let handle = output.fileHandleForReading
        var complete = true
        var pending = Data()
        // Reading blocks, so it happens on a background thread.
        let stream = AsyncStream<Data> { continuation in
            let thread = Thread {
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    continuation.yield(chunk)
                }
                continuation.finish()
            }
            thread.stackSize = 1 << 20
            thread.start()
        }
        await withTaskCancellationHandler {
            reading: for await chunk in stream {
                pending.append(chunk)
                while let newline = pending.firstIndex(of: 10) {
                    let text = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                    pending.removeSubrange(pending.startIndex...newline)
                    if !line(Substring(text)) {
                        complete = false
                        break reading
                    }
                }
            }
        } onCancel: {
            process.terminate()
        }
        if process.isRunning { process.terminate() }
        if complete && !pending.isEmpty { _ = line(Substring(String(decoding: pending, as: UTF8.self))) }
        if Task.isCancelled { complete = false }
        return complete
    }
}

/// The files under a directory, as `rg --files` or `git ls-files` lists
/// them, so `.gitignore` applies. Paths are relative and use `/`.
package struct FileIndex: Sendable, Equatable {
    package var paths: [String] = []
    /// More files existed than the limit.
    package var truncated = false
    /// "rg", "git" or "walk".
    package var source = ""

    package init(paths: [String] = [], truncated: Bool = false, source: String = "") {
        self.paths = paths
        self.truncated = truncated
        self.source = source
    }

    package static func list(_ root: URL, limit: Int = 200_000) async -> FileIndex {
        var index = FileIndex()
        func collect(_ tool: URL, _ arguments: [String], _ source: String) async -> Bool {
            var paths: [String] = []
            let complete = await ToolRun.lines(tool, arguments, in: root) { line in
                guard !line.isEmpty else { return true }
                if paths.count >= limit { return false }
                paths.append(line.hasPrefix("./") ? String(line.dropFirst(2)) : String(line))
                return true
            }
            guard !paths.isEmpty || complete else { return false }
            index = FileIndex(paths: paths, truncated: !complete && paths.count >= limit, source: source)
            return true
        }
        if let rg = Executable.find("rg"),
            await collect(rg, ["--files", "--hidden", "--glob", "!.git", "--no-messages"], "rg"),
            !index.paths.isEmpty
        {
            return index
        }
        if let git = Executable.find("git"),
            FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path),
            await collect(git, ["ls-files", "--cached", "--others", "--exclude-standard"], "git"), !index.paths.isEmpty
        {
            return index
        }
        return walk(root, limit: limit)
    }

    /// Without rg or git: every file, skipping hidden folders and the usual
    /// dependency and build folders.
    static func walk(_ root: URL, limit: Int) -> FileIndex {
        var index = FileIndex(source: "walk")
        let skipped: Set<String> = ["node_modules", ".git", ".build", "build", "target", "dist", "__pycache__"]
        guard
            let walker = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return index }
        let base = root.standardizedFileURL.path
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            if values?.isDirectory == true {
                if skipped.contains(url.lastPathComponent) { walker.skipDescendants() }
                continue
            }
            guard values?.isRegularFile == true else { continue }
            if index.paths.count >= limit {
                index.truncated = true
                break
            }
            let path = url.standardizedFileURL.path
            index.paths.append(path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : path)
        }
        index.paths.sort()
        return index
    }
}

/// A text search across the working directory with ripgrep, or `git grep`
/// and `grep` without it.
package struct WorkspaceSearch: Sendable, Equatable {
    package struct Options: Sendable, Equatable {
        package var text: String
        package var regex = false
        /// nil follows Neovim's 'ignorecase' and 'smartcase'.
        package var caseSensitive: Bool?
        package var wholeWord = false
        /// Comma-separated globs such as `*.lua, src/**`. Empty searches all.
        package var include = ""

        package init(
            _ text: String, regex: Bool = false, caseSensitive: Bool? = nil, wholeWord: Bool = false,
            include: String = ""
        ) {
            self.text = text
            self.regex = regex
            self.caseSensitive = caseSensitive
            self.wholeWord = wholeWord
            self.include = include
        }

        package var globs: [String] {
            include.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }

    package struct Match: Sendable, Equatable {
        package let path: String
        package let line: Int
        /// 1-based byte column of the match start.
        package let column: Int
        /// The whole line, without its line break, at most 400 bytes.
        package let text: String
        /// UTF-8 byte range of the match within `text`.
        package let range: Range<Int>

        package init(path: String, line: Int, column: Int, text: String, range: Range<Int>) {
            self.path = path
            self.line = line
            self.column = column
            self.text = text
            self.range = range
        }
    }

    package var matches: [Match] = []
    package var truncated = false
    package var tool = ""

    package init(matches: [Match] = [], truncated: Bool = false, tool: String = "") {
        self.matches = matches
        self.truncated = truncated
        self.tool = tool
    }

    package static func ripgrepArguments(_ options: Options) -> [String] {
        var arguments = ["--json", "--hidden", "--glob", "!.git", "--max-columns", "400", "--max-columns-preview"]
        arguments += ["--max-count", "1000", "--no-messages"]
        switch options.caseSensitive {
        case true?: arguments.append("--case-sensitive")
        case false?: arguments.append("--ignore-case")
        case nil: arguments.append("--smart-case")
        }
        if !options.regex { arguments.append("--fixed-strings") }
        if options.wholeWord { arguments.append("--word-regexp") }
        for glob in options.globs {
            // A bare folder name searches inside it.
            let pattern = glob.contains("*") || glob.contains(".") ? glob : glob + "/**"
            arguments += ["--glob", pattern]
        }
        return arguments + ["--", options.text, "."]
    }

    /// One `rg --json` line: a match line becomes one entry per submatch.
    package static func parseRipgrep(_ line: Substring) -> [Match] {
        guard line.contains("\"type\":\"match\""),
            let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
            object["type"] as? String == "match", let data = object["data"] as? [String: Any],
            let path = (data["path"] as? [String: Any])?["text"] as? String,
            let number = data["line_number"] as? Int,
            let text = (data["lines"] as? [String: Any])?["text"] as? String
        else { return [] }
        var body = text
        while body.hasSuffix("\n") || body.hasSuffix("\r") { body.removeLast() }
        let clean = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        let length = body.utf8.count
        let submatches = data["submatches"] as? [[String: Any]] ?? []
        return submatches.compactMap { sub in
            guard let start = sub["start"] as? Int, let end = sub["end"] as? Int, start <= length else { return nil }
            return Match(
                path: clean, line: number, column: start + 1, text: body, range: start..<min(max(end, start), length))
        }
    }

    /// `path:line:column:text` from `git grep --column` or `grep -n`
    /// (without a column, the first literal occurrence is used).
    /// `expression` is the compiled pattern of a regex search, since neither
    /// tool says how long a match is.
    package static func parseGrep(
        _ line: Substring, _ options: Options, expression: NSRegularExpression? = nil
    ) -> Match? {
        let parts = line.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count >= 3, let number = Int(parts[1]) else { return nil }
        var path = String(parts[0])
        if path.hasPrefix("./") { path.removeFirst(2) }
        var text: String
        var column: Int
        if parts.count == 4, let given = Int(parts[2]) {
            column = given
            text = String(parts[3])
        } else {
            text = String(line[parts[2].startIndex...])
            column = 1
            if let found = text.range(of: options.text, options: options.caseSensitive == true ? [] : .caseInsensitive)
            {
                column = text.utf8.distance(from: text.startIndex, to: found.lowerBound) + 1
            }
        }
        if text.utf8.count > 400 { text = String(text.prefix(400)) }
        var width = options.regex ? 1 : options.text.utf8.count
        let whole = NSRange(text.startIndex..., in: text)
        for found in expression?.matches(in: text, range: whole) ?? [] {
            guard let range = Range(found.range, in: text) else { continue }
            let place = text.utf8.distance(from: text.startIndex, to: range.lowerBound) + 1
            // git grep names the column; grep does not, so the first one counts.
            if parts.count == 4, Int(parts[2]) != nil, place != column { continue }
            column = place
            width = text[range].utf8.count
            break
        }
        let start = min(column - 1, text.utf8.count)
        return Match(
            path: path, line: number, column: column, text: text, range: start..<min(start + width, text.utf8.count))
    }

    package static func run(
        _ options: Options, in root: URL, limit: Int = 5000, ripgrep: URL? = Executable.find("rg")
    ) async -> WorkspaceSearch {
        guard !options.text.isEmpty else { return WorkspaceSearch() }
        var result = WorkspaceSearch()
        if let rg = ripgrep {
            result.tool = "rg"
            let complete = await ToolRun.lines(rg, ripgrepArguments(options), in: root) { line in
                for match in parseRipgrep(line) {
                    guard result.matches.count < limit else { return false }
                    result.matches.append(match)
                }
                return true
            }
            result.truncated = !complete && result.matches.count >= limit
            return result
        }
        var arguments: [String]
        let tool: URL
        if let git = Executable.find("git"),
            FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path)
        {
            tool = git
            result.tool = "git grep"
            arguments = ["grep", "-n", "--column", "-I", "--no-color", "--untracked"]
            if options.caseSensitive != true { arguments.append("-i") }
            // -P, since on macOS -E knows no \b, \d or \w, which ripgrep does.
            arguments.append(options.regex ? "-P" : "-F")
            if options.wholeWord { arguments.append("-w") }
            arguments += ["-e", options.text, "--"] + options.globs
        } else {
            tool = URL(fileURLWithPath: "/usr/bin/grep")
            result.tool = "grep"
            arguments = ["-rnI", "--exclude-dir=.git", "--exclude-dir=node_modules"]
            if options.caseSensitive != true { arguments.append("-i") }
            arguments.append(options.regex ? "-E" : "-F")
            if options.wholeWord { arguments.append("-w") }
            for glob in options.globs { arguments.append("--include=\(glob)") }
            arguments += ["-e", options.text, "."]
        }
        let expression =
            options.regex
            ? try? NSRegularExpression(
                pattern: options.text, options: options.caseSensitive == true ? [] : .caseInsensitive) : nil
        let complete = await ToolRun.lines(tool, arguments, in: root) { line in
            guard let match = parseGrep(line, options, expression: expression) else { return true }
            guard result.matches.count < limit else { return false }
            result.matches.append(match)
            return true
        }
        result.truncated = !complete && result.matches.count >= limit
        return result
    }
}

/// What a file search needs from Neovim: where to search, how to treat case
/// and which files the user worked on recently.
package struct SearchContext: Sendable, Equatable {
    package var directory = ""
    package var ignoreCase = false
    package var smartCase = false
    /// Recent files under `directory`, relative, newest first.
    package var recent: [String] = []

    package init(directory: String = "", ignoreCase: Bool = false, smartCase: Bool = false, recent: [String] = []) {
        self.directory = directory
        self.ignoreCase = ignoreCase
        self.smartCase = smartCase
        self.recent = recent
    }

    /// The case rule ripgrep gets when the user did not ask for exact case.
    package var caseSensitive: Bool? {
        if !ignoreCase { return true }
        return smartCase ? nil : false
    }
}

extension NeovimSession {
    package func searchContext() async throws -> SearchContext {
        let reply = try await rpc.call("nvim_exec_lua", [.string(Self.contextScript), .array([])])
        guard case .map(let info) = reply else { throw NeovimError.malformed("search context") }
        return SearchContext(
            directory: try info["cwd"]?.text ?? "", ignoreCase: info["ignorecase"] == .bool(true),
            smartCase: info["smartcase"] == .bool(true),
            recent: try (info["recent"]?.elements() ?? []).compactMap { try? $0.text })
    }

    /// Opens `path` in the current window (or a split) at a position, and
    /// returns Neovim's error, or an empty string.
    package func open(_ path: String, line: Int = 0, column: Int = 0, split: Bool = false) async throws -> String {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [.string(Self.openScript), .array([.string(path), .int(line), .int(column), .bool(split)])])
        if case .string(let error) = reply { return error }
        return ""
    }

    /// Replaces `pattern` with literal `replacement` on the given lines
    /// through the quickfix list and `:cdo`, leaving buffers modified and
    /// unsaved. Returns the number of changed files, or Neovim's error.
    package func replace(
        in matches: [WorkspaceSearch.Match], pattern: String, with replacement: String
    ) async throws -> (files: Int, error: String) {
        var seen = Set<String>()
        var items: [Value] = []
        for match in matches where seen.insert("\(match.path):\(match.line)").inserted {
            items.append(.map(["filename": .string(match.path), "lnum": .int(match.line), "col": .int(match.column)]))
        }
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [.string(Self.replaceScript), .array([.array(items), .string(pattern), .string(replacement)])])
        guard case .map(let info) = reply else { return (0, "") }
        let files: Int = if case .int(let count)? = info["files"] { count } else { 0 }
        return (files, (try? info["error"]?.text) ?? "")
    }

    /// Puts matches in the quickfix list and opens it.
    package func sendToQuickfix(_ matches: [WorkspaceSearch.Match], title: String) async throws {
        let items: [Value] = matches.prefix(5000).map { match in
            .map([
                "filename": .string(match.path), "lnum": .int(match.line), "col": .int(match.column),
                "text": .string(match.text),
            ])
        }
        try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    "vim.fn.setqflist({}, ' ', { title = select(2, ...), items = select(1, ...) }) vim.cmd('copen')"),
                .array([.array(items), .string(title)]),
            ])
    }

    private static let contextScript = #"""
        local cwd = vim.fn.getcwd()
        local recent, seen = {}, {}
        local function add(name)
          if name == '' or seen[name] or #recent >= 200 then return end
          local full = vim.fn.fnamemodify(name, ':p')
          if full:sub(1, #cwd + 1) == cwd .. '/' and vim.fn.filereadable(full) == 1 then
            seen[name] = true
            table.insert(recent, full:sub(#cwd + 2))
          end
        end
        for _, b in ipairs(vim.fn.getbufinfo({ buflisted = 1 })) do add(b.name) end
        for _, name in ipairs(vim.v.oldfiles or {}) do add(name) end
        return { cwd = cwd, ignorecase = vim.o.ignorecase, smartcase = vim.o.smartcase, recent = recent }
        """#

    private static let openScript = #"""
        local path, line, column, split = ...
        local api = vim.api
        local ok, err = pcall(function()
          if api.nvim_win_get_config(0).relative ~= '' then vim.cmd('wincmd p') end
          vim.cmd((split and 'vsplit ' or 'edit ') .. vim.fn.fnameescape(path))
          if line > 0 then
            local last = api.nvim_buf_line_count(0)
            line = math.min(line, last)
            api.nvim_win_set_cursor(0, { line, math.max(column - 1, 0) })
            vim.cmd('normal! zvzz')
          end
        end)
        if ok then return '' end
        return (tostring(err):gsub('^.-:%d+: ', ''):gsub('^Vim%(%a+%):', ''))
        """#

    private static let replaceScript = #"""
        local items, pattern, replacement = ...
        local ok, err = pcall(function()
          vim.fn.setqflist({}, ' ', { title = 'PicoVim: replace in files', items = items })
          vim.g.__picovim_replacement = replacement
          -- :cdo moves between modified buffers, which needs 'hidden'.
          local hidden = vim.o.hidden
          vim.o.hidden = true
          local flags = vim.o.gdefault and '' or 'g'
          local escaped = (pattern:gsub('/', '\\/'))
          local done, failure = pcall(vim.cmd, ('silent cdo s/%s/\\=g:__picovim_replacement/%se'):format(escaped, flags))
          vim.o.hidden = hidden
          if not done then error(failure) end
        end)
        vim.g.__picovim_replacement = nil
        local files = {}
        for _, item in ipairs(vim.fn.getqflist()) do
          if item.bufnr > 0 and vim.bo[item.bufnr].modified then files[item.bufnr] = true end
        end
        local count = 0
        for _ in pairs(files) do count = count + 1 end
        return { files = count, error = ok and '' or tostring(err) }
        """#
}
