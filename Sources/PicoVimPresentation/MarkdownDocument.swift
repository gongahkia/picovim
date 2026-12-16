import Foundation

/// Markdown split into blocks for the native preview, each with the source
/// line it starts on so the preview can follow the editor. Inline markup
/// (emphasis, code, links, images) stays in the text for the renderer.
package struct MarkdownDocument: Equatable, Sendable {
    package enum Alignment: Equatable, Sendable { case left, center, right }

    package enum Kind: Equatable, Sendable {
        case heading(level: Int)
        case paragraph
        /// `number` for ordered items; `checked` for task items.
        case item(depth: Int, number: Int?, checked: Bool?)
        case quote
        case code(language: String)
        case rule
        case table(header: [String], alignments: [Alignment], rows: [[String]])
    }

    package struct Block: Equatable, Sendable {
        package let kind: Kind
        package var text: String
        /// 1-based line in the source.
        package let line: Int
    }

    package private(set) var blocks: [Block] = []

    package init(_ source: String) {
        var lines = source.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        var index = 0
        // Front matter is metadata, not text.
        if lines.first == "---", let end = lines.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }) {
            index = end + 1
        }
        var paragraph: (text: String, line: Int)?
        var quote: (text: String, line: Int)?

        func flush() {
            if let open = paragraph {
                blocks.append(Block(kind: .paragraph, text: open.text.trimmingTrailingSpaces, line: open.line))
            }
            if let open = quote {
                let text = open.text.trimmingCharacters(in: .newlines)
                blocks.append(Block(kind: .quote, text: text, line: open.line))
            }
            paragraph = nil
            quote = nil
        }
        /// Soft breaks become spaces; two trailing spaces or a backslash break the line.
        func join(_ text: String, _ next: String) -> String {
            if text.hasSuffix("  ") { return text.trimmingTrailingSpaces + "\n" + next }
            if text.hasSuffix("\\") { return String(text.dropLast()) + "\n" + next }
            return text + " " + next
        }

        lines.append("")
        while index < lines.count {
            let raw = lines[index]
            let line = index + 1
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            let indent = raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            index += 1

            if trimmed.isEmpty {
                flush()
                continue
            }
            // Fenced code: ``` or ~~~, closed by the same fence at least as long.
            if indent < 4, let fence = Self.fence(trimmed) {
                flush()
                var body: [String] = []
                while index < lines.count - 1 {
                    let next = lines[index].trimmingCharacters(in: .whitespaces)
                    index += 1
                    if next.hasPrefix(fence.marker), next.allSatisfy({ String($0) == fence.marker.prefix(1) }) {
                        break
                    }
                    body.append(Self.dedent(lines[index - 1], by: indent))
                }
                blocks.append(
                    Block(kind: .code(language: fence.language), text: body.joined(separator: "\n"), line: line))
                continue
            }
            // Indented code, only where it cannot continue a list or paragraph.
            if indent >= 4, paragraph == nil, quote == nil, !Self.inList(blocks.last) {
                var body = [Self.dedent(raw, by: 4)]
                while index < lines.count - 1 {
                    let next = lines[index]
                    let nextIndent = next.prefix { $0 == " " || $0 == "\t" }.count
                    let blank = next.trimmingCharacters(in: .whitespaces).isEmpty
                    guard nextIndent >= 4 || blank else { break }
                    if blank, index + 1 < lines.count,
                        lines[index + 1].prefix(while: { $0 == " " || $0 == "\t" }).count < 4
                    {
                        break
                    }
                    body.append(Self.dedent(next, by: 4))
                    index += 1
                }
                blocks.append(Block(kind: .code(language: ""), text: body.joined(separator: "\n"), line: line))
                continue
            }
            if let level = Self.headingLevel(trimmed) {
                flush()
                var text = String(trimmed.dropFirst(level)).trimmingCharacters(in: .whitespaces)
                // A closing run of #s is decoration.
                if let hashes = text.range(of: #"\s+#+$"#, options: .regularExpression) { text.removeSubrange(hashes) }
                if text.allSatisfy({ $0 == "#" }) { text = "" }
                blocks.append(Block(kind: .heading(level: level), text: text, line: line))
                continue
            }
            // Setext headings underline the paragraph above them.
            if let open = paragraph, quote == nil, indent < 4,
                trimmed.allSatisfy({ $0 == "=" }) || (trimmed.allSatisfy({ $0 == "-" }) && trimmed.count >= 2)
            {
                blocks.append(
                    Block(kind: .heading(level: trimmed.first == "=" ? 1 : 2), text: open.text, line: open.line))
                paragraph = nil
                continue
            }
            if indent < 4, Self.isRule(trimmed) {
                flush()
                blocks.append(Block(kind: .rule, text: "", line: line))
                continue
            }
            if trimmed.hasPrefix(">") {
                if let open = paragraph {
                    blocks.append(Block(kind: .paragraph, text: open.text.trimmingTrailingSpaces, line: open.line))
                    paragraph = nil
                }
                var content = String(trimmed.dropFirst())
                if content.hasPrefix(" ") { content.removeFirst() }
                if let open = quote {
                    // An empty `>` line ends a paragraph inside the quote.
                    if content.isEmpty {
                        quote = (open.text.hasSuffix("\n\n") ? open.text : open.text + "\n\n", open.line)
                    } else if open.text.hasSuffix("\n") || open.text.isEmpty {
                        quote = (open.text + content, open.line)
                    } else {
                        quote = (join(open.text, content), open.line)
                    }
                } else {
                    quote = (content, line)
                }
                continue
            }
            if let item = Self.listItem(raw) {
                flush()
                blocks.append(
                    Block(
                        kind: .item(depth: item.depth, number: item.number, checked: item.checked), text: item.text,
                        line: line))
                continue
            }
            // A table: a row of cells, then a separator row.
            if trimmed.contains("|"), paragraph == nil, index < lines.count,
                let alignments = Self.separator(lines[index]), Self.cells(trimmed).count == alignments.count
            {
                flush()
                let header = Self.cells(trimmed)
                index += 1
                var rows: [[String]] = []
                while index < lines.count {
                    let next = lines[index].trimmingCharacters(in: .whitespaces)
                    guard !next.isEmpty, next.contains("|") else { break }
                    var cells = Self.cells(next)
                    cells =
                        Array(cells.prefix(header.count))
                        + Array(repeating: "", count: max(0, header.count - cells.count))
                    rows.append(cells)
                    index += 1
                }
                blocks.append(
                    Block(kind: .table(header: header, alignments: alignments, rows: rows), text: "", line: line))
                continue
            }
            if let open = quote {
                // Lazy continuation of a quote's paragraph.
                quote = (join(open.text, trimmed), open.line)
                continue
            }
            if paragraph == nil, indent >= 2, case .item? = blocks.last?.kind {
                // An indented line continues the list item above.
                blocks[blocks.count - 1].text = join(blocks[blocks.count - 1].text, trimmed)
                continue
            }
            // Keep trailing spaces: two of them make a hard break.
            let content = String(raw.drop { $0 == " " || $0 == "\t" })
            if let open = paragraph {
                paragraph = (join(open.text, content), open.line)
            } else {
                paragraph = (content, line)
            }
        }
        flush()
    }

    /// The block to show at the top when the editor's first visible line is `line`.
    package func block(at line: Int) -> Int? {
        blocks.lastIndex { $0.line <= line } ?? (blocks.isEmpty ? nil : 0)
    }

    // MARK: Line kinds

    private static func fence(_ line: String) -> (marker: String, language: String)? {
        for mark in ["`", "~"] {
            let run = line.prefix { String($0) == mark }.count
            guard run >= 3 else { continue }
            let info = line.dropFirst(run).trimmingCharacters(in: .whitespaces)
            // A backtick fence's info string cannot hold backticks.
            if mark == "`", info.contains("`") { return nil }
            return (String(repeating: mark, count: run), String(info.split(separator: " ").first ?? ""))
        }
        return nil
    }

    private static func headingLevel(_ line: String) -> Int? {
        let level = line.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let rest = line.dropFirst(level)
        return rest.isEmpty || rest.first == " " || rest.first == "\t" ? level : nil
    }

    private static func isRule(_ line: String) -> Bool {
        let marks = line.filter { $0 != " " && $0 != "\t" }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    private static func listItem(_ line: String) -> (depth: Int, number: Int?, checked: Bool?, text: String)? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let body = line.drop { $0 == " " || $0 == "\t" }
        var number: Int?
        var rest: Substring
        if let first = body.first, "-*+".contains(first), body.dropFirst().first == " " {
            rest = body.dropFirst(2)
        } else {
            let digits = body.prefix { $0.isASCII && $0.isNumber }
            guard (1...9).contains(digits.count), let mark = body.dropFirst(digits.count).first,
                mark == "." || mark == ")",
                body.dropFirst(digits.count + 1).first == " "
            else { return nil }
            number = Int(digits)
            rest = body.dropFirst(digits.count + 2)
        }
        rest = rest.drop { $0 == " " }
        var checked: Bool?
        if rest.hasPrefix("[ ] ") || rest == "[ ]" {
            checked = false
            rest = rest.dropFirst(3).drop { $0 == " " }
        } else if rest.lowercased().hasPrefix("[x] ") || rest.lowercased() == "[x]" {
            checked = true
            rest = rest.dropFirst(3).drop { $0 == " " }
        }
        return (min(5, indent / 2), number, checked, String(rest))
    }

    private static func inList(_ block: Block?) -> Bool {
        if case .item? = block?.kind { return true }
        return false
    }

    private static func cells(_ row: String) -> [String] {
        var row = row.trimmingCharacters(in: .whitespaces)
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|") && !row.hasSuffix("\\|") { row.removeLast() }
        // `\|` is a literal bar inside a cell.
        var cells: [String] = []
        var current = ""
        var escaped = false
        for character in row {
            if escaped {
                current.append(character == "|" ? "|" : "\\\(character)")
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
        }
        if escaped { current.append("\\") }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func separator(_ line: String) -> [Alignment]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-") else { return nil }
        var alignments: [Alignment] = []
        for cell in cells(trimmed) {
            guard !cell.isEmpty, cell.allSatisfy({ ":-".contains($0) }), cell.contains("-") else { return nil }
            switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
            case (true, true): alignments.append(.center)
            case (false, true): alignments.append(.right)
            default: alignments.append(.left)
            }
        }
        return alignments
    }

    private static func dedent(_ line: String, by count: Int) -> String {
        var removed = 0
        var rest = Substring(line)
        while removed < count, let first = rest.first, first == " " || first == "\t" {
            removed += first == "\t" ? 4 : 1
            rest = rest.dropFirst()
        }
        return String(rest)
    }
}

extension String {
    fileprivate var trimmingTrailingSpaces: String {
        var text = self
        while text.last == " " { text.removeLast() }
        return text
    }
}
