import PicoVimCore

/// The Problems panel's rows: diagnostics, the quickfix list or the
/// location list, filtered
/// and grouped by file. Pure, so it is tested without AppKit.
package struct ProblemList: Equatable, Sendable {
    package enum Section: String, CaseIterable, Sendable {
        case diagnostics = "Diagnostics"
        case quickfix = "Quickfix"
        case location = "Location List"
        case todos = "TODOs"
        case trouble = "Trouble"
    }

    package enum Scope: String, CaseIterable, Sendable {
        case all = "All Files"
        case current = "This File"
    }

    package enum Row: Equatable, Sendable {
        case file(path: String, count: Int)
        case problem(Problem)

        package var id: String {
            switch self {
            case .file(let path, _): "f:" + path
            case .problem(let problem): problem.id
            }
        }
    }

    /// Rows past this are left out; the summary says how many.
    package static let shownLimit = 2000

    package private(set) var rows: [Row] = []
    package private(set) var counts = ProblemCounts()
    package private(set) var files = 0
    package private(set) var hidden = 0
    /// Matches before the severity, scope and search filters.
    package private(set) var unfiltered = 0

    package init(
        _ snapshot: ProblemSnapshot, section: Section = .diagnostics, scope: Scope = .all,
        severities: Set<Problem.Severity> = Set(Problem.Severity.allCases), query: String = ""
    ) {
        var items =
            switch section {
            case .diagnostics: snapshot.diagnostics
            case .quickfix: snapshot.quickfix
            case .location: snapshot.location
            case .todos: snapshot.todos
            case .trouble: snapshot.trouble
            }
        unfiltered = items.count
        if scope == .current { items = items.filter { $0.path == snapshot.currentPath } }
        items = items.filter { severities.contains($0.severity) }
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        if !words.isEmpty {
            items = items.filter { item in
                let haystack = [item.message, item.path, item.source, item.code].joined(separator: " ").lowercased()
                return words.allSatisfy { haystack.contains($0) }
            }
        }
        if section == .diagnostics || section == .todos {
            // Named files in path order, unnamed buffers last; then position.
            items.sort { a, b in
                if a.path != b.path {
                    if a.path.isEmpty != b.path.isEmpty { return !a.path.isEmpty }
                    return a.path.localizedStandardCompare(b.path) == .orderedAscending
                }
                if a.line != b.line { return a.line < b.line }
                if a.column != b.column { return a.column < b.column }
                return a.severity < b.severity
            }
        }
        for item in items {
            switch item.severity {
            case .error: counts.errors += 1
            case .warning: counts.warnings += 1
            case .info: counts.infos += 1
            case .hint: counts.hints += 1
            case .none: break
            }
        }
        // Quickfix and location lists keep their own order; a file header starts each run.
        var shown = 0
        var index = 0
        while index < items.count {
            let path = items[index].path
            var end = index
            while end < items.count && items[end].path == path { end += 1 }
            files += 1
            if shown < Self.shownLimit {
                rows.append(.file(path: path, count: end - index))
                for item in items[index..<end] {
                    guard shown < Self.shownLimit else {
                        hidden += 1
                        continue
                    }
                    rows.append(.problem(item))
                    shown += 1
                }
            } else {
                hidden += end - index
            }
            index = end
        }
    }

    /// "3 errors, 1 warning in 2 files".
    package var summary: String {
        func plural(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }
        var parts: [String] = []
        if counts.errors > 0 { parts.append(plural(counts.errors, "error")) }
        if counts.warnings > 0 { parts.append(plural(counts.warnings, "warning")) }
        if counts.infos > 0 { parts.append(plural(counts.infos, "info")) }
        if counts.hints > 0 { parts.append(plural(counts.hints, "hint")) }
        let plain = rows.filter { if case .problem(let p) = $0 { p.severity == .none } else { false } }.count + hidden
        if parts.isEmpty && plain > 0 { parts.append(plural(plain, "item")) }
        guard !parts.isEmpty else { return "" }
        return parts.joined(separator: ", ") + " in " + plural(files, "file")
    }

    /// The next problem row after `row` in `direction` (+1 or −1), skipping
    /// file headers, for the arrow keys.
    package func step(from row: Int, by direction: Int) -> Int? {
        var next = row + direction
        while next >= 0 && next < rows.count {
            if case .problem = rows[next] { return next }
            next += direction
        }
        return nil
    }
}
