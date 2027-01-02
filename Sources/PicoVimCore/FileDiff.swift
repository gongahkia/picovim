import Foundation

/// One file's changes, read from git and marked so that code which only
/// moved or changed its indentation reads as unchanged.
package struct FileDiff: Sendable, Equatable {
    package enum Kind: Sendable { case context, removed, added }

    /// A coloured stretch of a line, in UTF-8 bytes.
    package struct Span: Sendable, Equatable {
        package let start: Int
        package let end: Int
        package let color: Int

        package init(start: Int, end: Int, color: Int) {
            self.start = start
            self.end = end
            self.color = color
        }
    }

    package struct Line: Sendable, Equatable {
        package var kind: Kind
        package var text: String
        /// Line numbers in the old and new file; 0 where it has none.
        package var old: Int
        package var new: Int
        /// The same line stands on the other side. For a removed line, the
        /// characters of indentation its whole block shares.
        package var repeated: Int?
        package var noNewline = false
        package var colors: [Span] = []

        package init(kind: Kind, text: String, old: Int = 0, new: Int = 0) {
            self.kind = kind
            self.text = text
            self.old = old
            self.new = new
        }
    }

    package struct Hunk: Sendable, Equatable {
        /// The function or section git names for it.
        package var title: String
        package var lines: [Line]
    }

    package var path = ""
    package var from = ""
    package var binary = false
    package var hunks: [Hunk] = []

    package var added: Int { count(.added) }
    package var removed: Int { count(.removed) }
    private func count(_ kind: Kind) -> Int {
        hunks.reduce(0) { $0 + $1.lines.reduce(0) { $0 + ($1.kind == kind ? 1 : 0) } }
    }

    package init(path: String) { self.path = path }

    /// Without Neovim's colours, as read from git.
    package var plain: FileDiff {
        var result = self
        for h in hunks.indices { for l in hunks[h].lines.indices { result.hunks[h].lines[l].colors = [] } }
        return result
    }

    /// A new file git does not track yet: every line added.
    package init(path: String, contents: Data) {
        self.path = path
        if contents.prefix(8000).contains(0) {
            binary = true
            return
        }
        guard !contents.isEmpty else { return }
        var texts = Self.lines(contents)
        let ended = texts.last?.isEmpty == true
        if ended { texts.removeLast() }
        var lines = texts.enumerated().map { Line(kind: .added, text: $1, new: $0 + 1) }
        if !ended, !lines.isEmpty { lines[lines.count - 1].noNewline = true }
        hunks = [Hunk(title: "", lines: lines)]
    }

    /// Splits on bytes: to Swift, a CR and LF are one character.
    package static func lines(_ data: Data) -> [String] {
        data.split(separator: 0x0A, omittingEmptySubsequences: false).map {
            String(decoding: $0.last == 0x0D ? $0.dropLast() : $0, as: UTF8.self)
        }
    }

    // MARK: Reading git's output

    /// The files of `git diff` or `git show --format=`.
    package static func parse(_ data: Data) -> [FileDiff] {
        var files: [FileDiff] = []
        var old = 0
        var new = 0
        var oldLeft = 0
        var newLeft = 0
        for line in lines(data) {
            // By the header's counts: a removed "-- x" looks like a header.
            if oldLeft > 0 || newLeft > 0, let last = files.indices.last, let hunk = files[last].hunks.indices.last {
                let text = String(line.dropFirst())
                switch line.first {
                case "-":
                    files[last].hunks[hunk].lines.append(Line(kind: .removed, text: text, old: old))
                    old += 1
                    oldLeft -= 1
                case "+":
                    files[last].hunks[hunk].lines.append(Line(kind: .added, text: text, new: new))
                    new += 1
                    newLeft -= 1
                case "\\": files[last].hunks[hunk].lines[files[last].hunks[hunk].lines.count - 1].noNewline = true
                default:
                    files[last].hunks[hunk].lines.append(Line(kind: .context, text: text, old: old, new: new))
                    old += 1
                    new += 1
                    oldLeft -= 1
                    newLeft -= 1
                }
                continue
            }
            if line.hasPrefix("diff --") {
                files.append(FileDiff(path: ""))
                continue
            }
            guard let last = files.indices.last else { continue }
            if line.hasPrefix("@@ "), let header = hunkHeader(line) {
                (old, oldLeft, new, newLeft) = (header.old, header.oldCount, header.new, header.newCount)
                files[last].hunks.append(Hunk(title: header.title, lines: []))
            } else if line.hasPrefix("\\"), let hunk = files[last].hunks.indices.last,
                let end = files[last].hunks[hunk].lines.indices.last
            {
                files[last].hunks[hunk].lines[end].noNewline = true
            } else if line.hasPrefix("+++ ") {
                if let path = name(line.dropFirst(4), prefix: "b/") { files[last].path = path }
            } else if line.hasPrefix("--- ") {
                // A deleted file has only this name.
                if let path = name(line.dropFirst(4), prefix: "a/") { files[last].path = path }
            } else if line.hasPrefix("rename from ") || line.hasPrefix("copy from ") {
                files[last].from = name(line.dropFirst(line.hasPrefix("r") ? 12 : 10), prefix: "") ?? ""
            } else if line.hasPrefix("rename to ") || line.hasPrefix("copy to ") {
                files[last].path = name(line.dropFirst(line.hasPrefix("r") ? 10 : 8), prefix: "") ?? ""
            } else if line.hasPrefix("Binary files ") {
                files[last].binary = true
                if files[last].path.isEmpty { files[last].path = binaryName(line) }
            }
        }
        return files.map { $0.marked() }
    }

    static func hunkHeader(_ line: String) -> (
        old: Int, oldCount: Int, new: Int, newCount: Int, title: String
    )? {
        let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: false)
        guard parts.count >= 4, parts[1].first == "-", parts[2].first == "+" else { return nil }
        func range(_ text: Substring) -> (Int, Int)? {
            let numbers = text.dropFirst().split(separator: ",").map { Int($0) }
            guard let start = numbers.first ?? nil else { return nil }
            return (start, numbers.count > 1 ? numbers[1] ?? 1 : 1)
        }
        guard let old = range(parts[1]), let new = range(parts[2]) else { return nil }
        return (old.0, old.1, new.0, new.1, parts.count > 4 ? String(parts[4]) : "")
    }

    /// A name from a header line, unquoted; nil for /dev/null.
    private static func name(_ raw: Substring, prefix: String) -> String? {
        var text = String(raw)
        if text.hasSuffix("\t") { text.removeLast() }  // git ends a name holding spaces so
        if text == "/dev/null" { return nil }
        if text.hasPrefix("\""), text.hasSuffix("\""), text.count > 1 { text = unquoted(text) }
        return text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : text
    }

    private static func unquoted(_ text: String) -> String {
        var bytes: [UInt8] = []
        var rest = Array(text.utf8.dropFirst().dropLast())[...]
        while let byte = rest.popFirst() {
            guard byte == UInt8(ascii: "\\"), let next = rest.popFirst() else {
                bytes.append(byte)
                continue
            }
            switch next {
            case UInt8(ascii: "n"): bytes.append(10)
            case UInt8(ascii: "t"): bytes.append(9)
            case UInt8(ascii: "0")...UInt8(ascii: "3"):
                let digits = [next] + rest.prefix(2)
                rest = rest.dropFirst(2)
                bytes.append(UInt8(truncatingIfNeeded: digits.reduce(0) { $0 * 8 + Int($1) - 48 }))
            default: bytes.append(next)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func binaryName(_ line: String) -> String {
        let body = line.dropFirst("Binary files ".count).replacingOccurrences(of: " differ", with: "")
        guard let range = body.range(of: " and ", options: .backwards) else { return "" }
        return name(Substring(body[range.upperBound...]), prefix: "b/")
            ?? name(Substring(body[..<range.lowerBound]), prefix: "a/") ?? ""
    }

    // MARK: Finding what only moved

    /// Marks lines that stand on both sides, whatever their indentation:
    /// first inside each change, then larger blocks across the whole file.
    func marked() -> FileDiff {
        var result = self
        for index in result.hunks.indices { result.hunks[index].lines = Self.joined(result.hunks[index].lines) }
        var removed: [Slot] = []
        var added: [Slot] = []
        for (h, hunk) in result.hunks.enumerated() {
            for (l, line) in hunk.lines.enumerated() {
                let open = line.repeated == nil && !line.noNewline
                let slot = Slot(hunk: h, line: l, text: open && line.kind != .context ? line.text : nil)
                if line.kind != .added { removed.append(slot) }
                if line.kind != .removed { added.append(slot) }
            }
            removed.append(Slot(hunk: h, line: -1, text: nil))
            added.append(Slot(hunk: h, line: -1, text: nil))
        }
        for block in Self.blocks(removed.map(\.text), added.map(\.text), lines: 3, letters: 30) {
            let indent = Self.indent(removed[block.removed].compactMap(\.text))
            for slot in removed[block.removed] { result.hunks[slot.hunk].lines[slot.line].repeated = indent }
            for slot in added[block.added] { result.hunks[slot.hunk].lines[slot.line].repeated = 0 }
        }
        return result
    }

    private struct Slot {
        let hunk: Int
        let line: Int
        let text: String?
    }

    private struct Block {
        var removed: Range<Int>
        var added: Range<Int>
    }

    /// One hunk's changes, each a removed block and then an added one. Two
    /// changes parted only by lines such as "}" become one where the same
    /// code runs across the gap, since git paired that bracket by accident.
    private static func joined(_ lines: [Line]) -> [Line] {
        var result: [Line] = []
        var index = 0
        while index < lines.count {
            guard lines[index].kind != .context else {
                result.append(lines[index])
                index += 1
                continue
            }
            var end = change(lines, from: index)
            var side = Side(lines[index..<end])
            while true {
                var next = end
                while next < lines.count, next - end < 4, lines[next].kind == .context, letters(lines[next].text) == 0 {
                    next += 1
                }
                guard next > end, next < lines.count, lines[next].kind != .context else { break }
                let wideEnd = change(lines, from: next)
                let wide = Side(lines[index..<wideEnd])
                // The gap's place on each side.
                let before = Side(lines[index..<end])
                let gap = next - end
                let crosses = wide.blocks.contains { block in
                    func over(_ range: Range<Int>, _ start: Int) -> Bool {
                        range.lowerBound < start && range.upperBound > start + gap
                    }
                    return over(block.removed, before.removed.count) || over(block.added, before.added.count)
                }
                guard crosses else { break }
                (end, side) = (wideEnd, wide)
            }
            result += side.lines
            index = end
        }
        return result
    }

    private static func change(_ lines: [Line], from start: Int) -> Int {
        var end = start
        while end < lines.count, lines[end].kind != .context { end += 1 }
        return end
    }

    /// Both sides of one change, with what stands on both found.
    private struct Side {
        var removed: [Line] = []
        var added: [Line] = []
        var blocks: [Block] = []

        init(_ lines: ArraySlice<Line>) {
            for var line in lines {
                let kind = line.kind
                if kind != .added {
                    line.kind = .removed
                    removed.append(line)
                }
                if kind != .removed {
                    line.kind = .added
                    added.append(line)
                }
            }
            blocks = FileDiff.blocks(
                removed.map { $0.noNewline ? nil : $0.text }, added.map { $0.noNewline ? nil : $0.text }, lines: 1,
                letters: 3)
        }

        var lines: [Line] {
            var (removed, added) = (removed, added)
            for index in removed.indices { removed[index].new = 0 }
            for index in added.indices { added[index].old = 0 }
            for block in blocks {
                let indent = FileDiff.indent(removed[block.removed].map(\.text))
                for index in block.removed { removed[index].repeated = indent }
                for index in block.added { added[index].repeated = 0 }
            }
            return removed + added
        }
    }

    /// Runs of lines found on both sides, the longest first and none used
    /// twice. `nil` never matches. `lines` and `letters` are the least that
    /// counts, so stray brackets do not.
    private static func blocks(_ removed: [String?], _ added: [String?], lines: Int, letters least: Int) -> [Block] {
        let left = removed.map { $0.map(trimmed) }
        let right = added.map { $0.map(trimmed) }
        var places: [Substring: [Int]] = [:]
        for (index, text) in right.enumerated() {
            if let text, letters(text) > 0 { places[text, default: []].append(index) }
        }
        guard !places.isEmpty else { return [] }
        var found: [(block: Block, score: Int)] = []
        var seen: Set<Int> = []
        var budget = 200_000  // a huge generated file keeps its plain colours
        for (i, text) in left.enumerated() {
            guard let text, let candidates = places[text] else { continue }
            for j in candidates {
                budget -= 1
                guard budget > 0 else { return [] }
                if i > 0, j > 0, let before = left[i - 1], before == right[j - 1], letters(before) > 0 { continue }
                var (a, b) = (i, j)
                while a > 0, b > 0, let before = left[a - 1], before == right[b - 1] { (a, b) = (a - 1, b - 1) }
                guard seen.insert(a * (right.count + 1) + b).inserted else { continue }
                var length = 0
                var score = 0
                while a + length < left.count, b + length < right.count, let text = left[a + length],
                    text == right[b + length]
                {
                    score += letters(text)
                    length += 1
                }
                budget -= length
                found.append((Block(removed: a..<a + length, added: b..<b + length), score))
            }
        }
        found.sort {
            $0.score != $1.score
                ? $0.score > $1.score
                : ($0.block.removed.lowerBound, $0.block.added.lowerBound)
                    < ($1.block.removed.lowerBound, $1.block.added.lowerBound)
        }
        var usedLeft = Set<Int>()
        var usedRight = Set<Int>()
        var result: [Block] = []
        for (block, _) in found {
            // What a longer run already took splits this one.
            var start = 0
            let length = block.removed.count
            for offset in 0...length {
                let taken =
                    offset == length || usedLeft.contains(block.removed.lowerBound + offset)
                    || usedRight.contains(block.added.lowerBound + offset)
                guard taken else { continue }
                let a = block.removed.lowerBound + start
                let b = block.added.lowerBound + start
                let count = offset - start
                let score = (0..<count).reduce(0) { $0 + letters(left[a + $1] ?? "") }
                start = offset + 1
                guard count >= lines, score >= least else { continue }
                result.append(Block(removed: a..<a + count, added: b..<b + count))
                usedLeft.formUnion(a..<a + count)
                usedRight.formUnion(b..<b + count)
            }
        }
        return result
    }

    private static func trimmed(_ text: String) -> Substring {
        var slice = Substring(text)
        while let first = slice.unicodeScalars.first, first == " " || first == "\t" {
            slice.unicodeScalars.removeFirst()
        }
        while let last = slice.unicodeScalars.last, last == " " || last == "\t" { slice.unicodeScalars.removeLast() }
        return slice
    }

    private static func letters(_ text: some StringProtocol) -> Int {
        text.unicodeScalars.reduce(0) { $0 + ($1.properties.isAlphabetic || ("0"..."9").contains($1) ? 1 : 0) }
    }

    /// The indentation every line that has text shares.
    private static func indent(_ lines: [String]) -> Int {
        lines.filter { !trimmed($0).isEmpty }.map { $0.prefix { $0 == " " || $0 == "\t" }.count }.min() ?? 0
    }
}

extension Git {
    private static let diffOptions = [
        "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/", "-M", "-U3",
    ]

    /// One changed file's diff: staged against HEAD, otherwise against the
    /// index, or an untracked file as wholly new.
    package static func diff(_ entry: GitStatus.Entry, staged: Bool, in root: URL) async -> FileDiff? {
        if entry.untracked {
            let url = root.appendingPathComponent(entry.path)
            return await Task.detached {
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                return FileDiff(path: entry.path, contents: data)
            }.value
        }
        let result = await rawDiff(entry, staged: staged, in: root)
        guard result.succeeded else { return nil }
        return await Task.detached { FileDiff.parse(result.output) }.value.first ?? FileDiff(path: entry.path)
    }

    static func rawDiff(_ entry: GitStatus.Entry, staged: Bool, in root: URL) async -> Output {
        let paths = staged && !entry.from.isEmpty ? [entry.from, entry.path] : [entry.path]
        return await run(
            ["--literal-pathspecs", "diff"] + diffOptions + (staged ? ["--cached"] : []) + ["--"] + paths, in: root)
    }

    /// A commit's files; a merge against its first parent.
    package static func diff(commit hash: String, in root: URL) async -> [FileDiff] {
        let result = await run(["show", "--format=", "-m", "--first-parent"] + diffOptions + [hash, "--"], in: root)
        guard result.succeeded else { return [] }
        return await Task.detached { FileDiff.parse(result.output) }.value
    }

    /// A file at a revision, as `git show` names it: "HEAD:a.txt", ":a.txt".
    package static func contents(_ name: String, in root: URL) async -> Data? {
        let result = await run(["show", "--no-textconv", name], in: root)
        return result.succeeded ? result.output : nil
    }

    /// Lines added and removed by path, for the list.
    package static func counts(staged: Bool, in root: URL) async -> [String: (added: Int, removed: Int)] {
        let result = await run(
            ["diff", "--numstat", "-z", "-M", "--no-ext-diff"] + (staged ? ["--cached"] : []), in: root)
        guard result.succeeded else { return [:] }
        var counts: [String: (added: Int, removed: Int)] = [:]
        var fields = result.output.split(separator: 0, omittingEmptySubsequences: false).map {
            String(decoding: $0, as: UTF8.self)
        }[...]
        while let field = fields.popFirst() {
            let parts = field.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            var path = String(parts[2])
            if path.isEmpty {  // a rename: the old and new names follow
                _ = fields.popFirst()
                path = fields.popFirst() ?? ""
            }
            if let added = Int(parts[0]), let removed = Int(parts[1]) { counts[path] = (added, removed) }
        }
        return counts
    }

    /// Hashes of HEAD's commits its upstream lacks, or without an upstream
    /// that no remote has, newest first. Nil without a remote to push to.
    /// As of the last fetch: nothing here uses the network.
    package static func unpushed(_ root: URL) async -> [String]? {
        var result = await run(["rev-list", "-n", "1000", "@{upstream}..HEAD"], in: root)
        if !result.succeeded {
            let remotes = await run(["remote"], in: root)
            guard remotes.succeeded, !remotes.output.isEmpty else { return nil }
            result = await run(["rev-list", "-n", "1000", "HEAD", "--not", "--remotes"], in: root)
        }
        guard result.succeeded else { return nil }
        return String(decoding: result.output, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    /// The upstream's commits HEAD lacks, newest first, and when anything was
    /// last fetched, if ever. Nil without an upstream. As of that fetch, too.
    package static func incoming(_ root: URL) async -> (commits: [GitCommit], fetched: Date?)? {
        let result = await run(["log", "-n", "1000", GitCommit.format, "HEAD..@{upstream}"], in: root)
        guard result.succeeded else { return nil }
        let place = await run(["rev-parse", "--git-path", "FETCH_HEAD"], in: root)
        let path = String(decoding: place.output, as: UTF8.self).trimmingCharacters(in: .newlines)
        let file = path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appendingPathComponent(path)
        let fetched = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        return (GitCommit.parse(result.output), fetched)
    }

    /// Takes a file back to its staged version, or removes an untracked one.
    /// What goes is handed to `trash` first, and nothing changes if that
    /// fails. Returns an error, or nil.
    package static func discard(
        _ entry: GitStatus.Entry, in root: URL, trash: @Sendable (URL) throws -> Void
    ) async -> String? {
        guard !entry.conflicted else { return "Resolve the conflict first" }
        guard entry.untracked || entry.changed else { return "Unstage it first" }
        let files = FileManager.default
        let url = root.appendingPathComponent(entry.path)
        // Not fileExists, which follows a link.
        let type = (try? files.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
        if type == .typeDirectory { return "\(entry.path) is a folder or submodule" }
        do {
            if entry.untracked {
                try trash(url)
                return nil
            }
            if type != nil { try keep(url, trash: trash) }
        } catch { return "Nothing was discarded: \(error.localizedDescription)" }
        let result = await run(["--literal-pathspecs", "restore", "--worktree", "--", entry.path], in: root)
        return result.succeeded ? nil : result.error
    }
}

extension NeovimSession {
    /// The colours Neovim gives lines of a text, by its file name: with a
    /// Tree-sitter parser when there is one, otherwise its syntax file.
    /// `rows` count from 1; a row without colours is missing.
    package func syntaxColors(path: String, text: String, rows: [Int]) async throws -> [Int: [FileDiff.Span]] {
        guard !rows.isEmpty, text.utf8.count < 500_000 else { return [:] }
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [.string(Self.colorsScript), .array([.string(path), .string(text), .array(rows.map { .int($0) })])])
        guard case .array(let list) = reply else { return [:] }
        var result: [Int: [FileDiff.Span]] = [:]
        for case .array(let item) in list {
            guard case .int(let row)? = item.first else { continue }
            let numbers = item.dropFirst().compactMap { if case .int(let n) = $0 { n } else { nil } }
            result[row] = stride(from: 0, to: numbers.count - 2, by: 3).map {
                FileDiff.Span(start: numbers[$0], end: numbers[$0 + 1], color: numbers[$0 + 2])
            }
        }
        return result
    }

    private static let colorsScript = #"""
        local path, text, rows = ...
        local api = vim.api
        local lines = vim.split(text, '\n', { plain = true })
        local filetype = vim.filetype.match({ filename = path, contents = lines })
        if not filetype then return {} end
        local wanted, first, last = {}, math.huge, 0
        for _, row in ipairs(rows) do
          if lines[row] and #lines[row] < 1000 then
            wanted[row], first, last = {}, math.min(first, row), math.max(last, row)
          end
        end
        if last == 0 then return {} end
        local function result()
          local out = {}
          for row, paint in pairs(wanted) do
            local item, start, color = { row }, nil, nil
            for column = 1, #lines[row] + 1 do
              local now = paint[column]
              if now ~= color then
                if color then vim.list_extend(item, { start - 1, column - 1, color }) end
                start, color = column, now
              end
            end
            if #item > 1 then out[#out + 1] = item end
          end
          return out
        end
        local lang = vim.treesitter.language.get_lang(filetype) or filetype
        local ok, parser = pcall(vim.treesitter.get_string_parser, text, lang)
        if ok and parser and vim.treesitter.query.get(lang, 'highlights') then
          local known = {}
          -- "@keyword.return.lua" falls back to "@keyword.return", then "@keyword".
          local function color(name)
            if known[name] == nil then
              local group = name
              known[name] = false
              while group do
                local set = api.nvim_get_hl(0, { name = group, link = false, create = false })
                if set.fg then
                  known[name] = set.fg
                  break
                end
                group = group:match('^(.+)%.[^.]+$')
              end
            end
            return known[name]
          end
          parser:parse(true)
          parser:for_each_tree(function(tree, inner)
            local query = vim.treesitter.query.get(inner:lang(), 'highlights')
            if not query then return end
            for id, node in query:iter_captures(tree:root(), text, first - 1, last) do
              local capture = query.captures[id]
              local paint = capture:sub(1, 1) ~= '_' and capture ~= 'spell' and capture ~= 'nospell'
                and color('@' .. capture .. '.' .. inner:lang())
              if paint then
                local top, left, bottom, right = node:range()
                for row = math.max(top + 1, first), math.min(bottom + 1, last) do
                  if wanted[row] then
                    local from = row == top + 1 and left + 1 or 1
                    for column = from, row == bottom + 1 and right or #lines[row] do wanted[row][column] = paint end
                  end
                end
              end
            end
          end)
          return result()
        end
        if not vim.g.syntax_on then return {} end
        local buffer = api.nvim_create_buf(false, true)
        local deadline = vim.uv.hrtime() + 150 * 1e6
        pcall(function()
          api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
          api.nvim_buf_call(buffer, function()
            vim.bo.syntax = filetype
            for row = first, last do
              if wanted[row] then
                if vim.uv.hrtime() > deadline then return end
                for column = 1, #lines[row] do
                  local id = vim.fn.synIDtrans(vim.fn.synID(row, column, 1))
                  local set = id > 0 and vim.fn.synIDattr(id, 'fg#', 'gui') or ''
                  if set:match('^#%x%x%x%x%x%x$') then wanted[row][column] = tonumber(set:sub(2), 16) end
                end
              end
            end
          end)
        end)
        api.nvim_buf_delete(buffer, { force = true })
        return result()
        """#
}
