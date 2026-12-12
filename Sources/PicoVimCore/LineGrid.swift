public struct Frame: Sendable, Equatable {
    public struct Cell: Sendable, Equatable {
        /// An empty string is the continuation cell of a wide character.
        public let text: String
        public let highlight: Int
        static let blank = Cell(text: " ", highlight: 0)
    }

    public struct Cursor: Sendable, Equatable {
        public let row: Int
        public let column: Int
    }

    public struct Highlight: Sendable, Equatable {
        public let foreground: Int?
        public let background: Int?
        public let special: Int?
        public let traits: Set<String>
    }

    public fileprivate(set) var sequence = 0
    public fileprivate(set) var rows: [[Cell]] = []
    public fileprivate(set) var cursor: Cursor?
    public fileprivate(set) var mode = ""
    public fileprivate(set) var highlights: [Int: Highlight] = [:]
    public var width: Int { rows.first?.count ?? 0 }
    public var height: Int { rows.count }
}

// Only this reducer sees unflushed mutations. Swift arrays share unchanged rows
// between snapshots until a subsequent update writes to them.
struct LineGrid {
    private var frame = Frame()

    static func validateSize(width: Int, height: Int) throws {
        guard width > 0, height > 0, height <= 8192, width <= 8192,
            width <= 1_048_576 / height
        else {
            throw NeovimError.malformed("unsupported grid size \(width) x \(height)")
        }
    }

    mutating func apply(_ groups: [Value], publish: (Frame) -> Void) throws {
        for group in groups {
            let values = try group.elements(2)
            let name = try values[0].text
            for tuple in values.dropFirst() {
                try update(name, tuple, publish: publish)
            }
        }
    }

    private mutating func update(_ name: String, _ tuple: Value, publish: (Frame) -> Void) throws {
        func gridArguments(_ count: Int) throws -> [Value] {
            let args = try tuple.elements(count)
            guard args[0] == .int(1) else {
                throw NeovimError.malformed("unexpected grid in \(name)")
            }
            return args
        }

        switch name {
        case "grid_resize":
            let args = try gridArguments(3)
            let width = try args[1].number
            let height = try args[2].number
            try Self.validateSize(width: width, height: height)
            var rows = Array(repeating: Array(repeating: Frame.Cell.blank, count: width), count: height)
            let columns = 0..<min(frame.width, width)
            for row in 0..<min(frame.height, height) {
                rows[row].replaceSubrange(columns, with: frame.rows[row][columns])
            }
            frame.rows = rows
            if let cursor = frame.cursor, cursor.row >= height || cursor.column >= width {
                frame.cursor = nil
            }
        case "grid_clear":
            _ = try gridArguments(1)
            frame.rows = Array(repeating: Array(repeating: .blank, count: frame.width), count: frame.height)
        case "grid_line":
            let args = try gridArguments(4)
            let row = try args[1].number
            var column = try args[2].number
            guard frame.rows.indices.contains(row), (0..<frame.width).contains(column) else {
                throw NeovimError.malformed("grid_line outside grid")
            }
            var highlight: Int?
            for item in try args[3].elements() {
                let cell = try item.elements(1)
                if cell.count > 1 { highlight = try cell[1].number }
                let count = try cell.count > 2 ? cell[2].number : 1
                // Neovim 0.12.6 can end a welcome-screen line with [" ", 0, 0].
                guard let highlight, highlight >= 0, count >= 0, count <= frame.width - column else {
                    throw NeovimError.malformed(
                        "invalid cell run at (\(row), \(column)), count \(count), highlight \(String(describing: highlight)), width \(frame.width)"
                    )
                }
                let contents = Frame.Cell(text: try cell[0].text, highlight: highlight)
                for index in column..<(column + count) { frame.rows[row][index] = contents }
                column += count
            }
        case "grid_cursor_goto":
            let args = try gridArguments(3)
            let row = try args[1].number
            let column = try args[2].number
            guard frame.rows.indices.contains(row), (0..<frame.width).contains(column) else {
                throw NeovimError.malformed("cursor outside grid")
            }
            frame.cursor = .init(row: row, column: column)
        case "grid_scroll":
            try scroll(gridArguments(7))
        case "default_colors_set":
            let args = try tuple.elements(3)
            frame.highlights[0] = try .init(
                foreground: args[0].number, background: args[1].number, special: args[2].number, traits: [])
        case "hl_attr_define":
            let args = try tuple.elements(2)
            guard case .map(let attributes) = args[1] else { throw NeovimError.malformed("highlight attributes") }
            let id = try args[0].number
            frame.highlights[id] = try .init(
                foreground: attributes["foreground"]?.number, background: attributes["background"]?.number,
                special: attributes["special"]?.number,
                traits: Set(attributes.compactMap { $1 == .bool(true) ? $0 : nil }))
        case "mode_change":
            frame.mode = try tuple.elements(1)[0].text
        case "option_set":
            let args = try tuple.elements(2)
            if args[0] == .string("ext_linegrid"), args[1] != .bool(true) {
                throw NeovimError.incompatible("ext_linegrid was disabled")
            }
        case "flush":
            _ = try tuple.elements()
            guard !frame.rows.isEmpty else { throw NeovimError.malformed("flush before grid_resize") }
            frame.sequence += 1
            publish(frame)
        default:
            break
        }
    }

    private mutating func scroll(_ args: [Value]) throws {
        let top = try args[1].number
        let bottom = try args[2].number
        let left = try args[3].number
        let right = try args[4].number
        let dy = try args[5].number
        let dx = try args[6].number
        guard top >= 0, top < bottom, bottom <= frame.height, left >= 0, left < right, right <= frame.width,
            (top - bottom...bottom - top).contains(dy), (left - right...right - left).contains(dx)
        else {
            throw NeovimError.malformed("invalid scroll rectangle")
        }

        // The source and destination can overlap. Neovim fills newly exposed cells with grid_line.
        let before = frame.rows
        let columns = max(left, left - dx)..<min(right, right - dx)
        for row in max(top, top - dy)..<min(bottom, bottom - dy) {
            if columns.count == frame.width {
                frame.rows[row] = before[row + dy]
            } else {
                let source = (columns.lowerBound + dx)..<(columns.upperBound + dx)
                frame.rows[row].replaceSubrange(columns, with: before[row + dy][source])
            }
        }
    }
}
