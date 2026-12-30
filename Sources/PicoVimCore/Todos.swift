import Foundation

/// A comment keyword such as TODO or FIXME and how serious it reads.
package struct TodoKeyword: Sendable, Equatable {
    package let word: String
    package let severity: Problem.Severity

    package init(_ word: String, _ severity: Problem.Severity) {
        self.word = word
        self.severity = severity
    }

    /// todo-comments.nvim's default keywords and colours, used without it.
    package static let defaults: [TodoKeyword] = [
        .init("FIX", .error), .init("FIXME", .error), .init("BUG", .error), .init("FIXIT", .error),
        .init("ISSUE", .error), .init("WARN", .warning), .init("WARNING", .warning), .init("XXX", .warning),
        .init("HACK", .warning), .init("TODO", .info), .init("PERF", .hint), .init("OPTIM", .hint),
        .init("PERFORMANCE", .hint), .init("OPTIMIZE", .hint), .init("NOTE", .hint), .init("INFO", .hint),
        .init("TEST", .hint), .init("TESTING", .hint), .init("PASSED", .hint), .init("FAILED", .hint),
    ]
}

package enum TodoSearch {
    /// Finds `KEYWORD:` comments (also `KEYWORD(author):`) under `root` with
    /// the same search as Find in Files, as problems with paths relative to `root`.
    package static func run(
        _ keywords: [TodoKeyword], in root: URL, limit: Int = 2000, ripgrep: URL? = Executable.find("rg")
    ) async -> (todos: [Problem], truncated: Bool) {
        guard !keywords.isEmpty else { return ([], false) }
        let words = keywords.map(\.word).sorted { $0.count > $1.count }
        let pattern =
            "\\b(" + words.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
            + ")(\\([^)]*\\))?:"
        let search = await WorkspaceSearch.run(
            .init(pattern, regex: true, caseSensitive: true), in: root, limit: limit, ripgrep: ripgrep)
        let severity = Dictionary(keywords.map { ($0.word, $0.severity) }, uniquingKeysWith: { first, _ in first })
        let todos = search.matches.compactMap { match -> Problem? in
            let bytes = Array(match.text.utf8)
            guard match.range.upperBound <= bytes.count else { return nil }
            let found = String(decoding: bytes[match.range], as: UTF8.self)
            let word = String(found.prefix { $0.isLetter })
            let rest = String(decoding: bytes[match.range.upperBound...], as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
            return Problem(
                kind: .todo, buffer: 0, path: match.path, line: match.line, column: match.column,
                severity: severity[word] ?? .info, message: rest.isEmpty ? found : rest, source: word)
        }
        return (todos, search.truncated)
    }
}

extension NeovimSession {
    /// todo-comments.nvim's keywords, aliases included, when it is loaded;
    /// otherwise its defaults.
    package func todoKeywords() async throws -> [TodoKeyword] {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    if not package.loaded['todo-comments'] then return nil end
                    local ok, config = pcall(require, 'todo-comments.config')
                    if not ok or not config.keywords or vim.tbl_isempty(config.keywords) then return nil end
                    local colors = { error = 1, warning = 2, info = 3, hint = 4 }
                    local result = {}
                    for word, group in pairs(config.keywords) do
                      local options = (config.options.keywords or {})[group] or {}
                      result[#result + 1] = { word, colors[options.color] or 4 }
                    end
                    return result
                    """),
                .array([]),
            ])
        guard case .array(let list) = reply else { return TodoKeyword.defaults }
        let keywords = list.compactMap { entry -> TodoKeyword? in
            guard case .array(let pair) = entry, pair.count == 2, case .string(let word) = pair[0],
                case .int(let level) = pair[1]
            else { return nil }
            return TodoKeyword(word, Problem.Severity(rawValue: level) ?? .hint)
        }
        return keywords.isEmpty ? TodoKeyword.defaults : keywords
    }
}
