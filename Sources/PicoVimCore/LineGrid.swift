public struct Frame: Sendable, Equatable {
    package static let maxAxis = 8192
    package static let maxCells = 1_048_576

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

    public struct CursorStyle: Sendable, Equatable {
        public enum Shape: String, Sendable { case block, vertical, horizontal }
        public let shape: Shape
        public let percentage: Int
        public let highlight: Int
        /// 'guicursor' blink timings in milliseconds. Zero means no blinking.
        public let blinkWait: Int
        public let blinkOn: Int
        public let blinkOff: Int

        public init(
            shape: Shape, percentage: Int, highlight: Int, blinkWait: Int = 0, blinkOn: Int = 0, blinkOff: Int = 0
        ) {
            self.shape = shape
            self.percentage = percentage
            self.highlight = highlight
            self.blinkWait = blinkWait
            self.blinkOn = blinkOn
            self.blinkOff = blinkOff
        }

        /// Neovim blinks only when all three timings are positive.
        public var blinks: Bool { blinkWait > 0 && blinkOn > 0 && blinkOff > 0 }

        static let block = Self(shape: .block, percentage: 100, highlight: 0)
    }

    public struct Highlight: Sendable, Equatable {
        public let foreground: Int?
        public let background: Int?
        public let special: Int?
        public let blend: Int?
        public let traits: Set<String>
    }

    /// A vertical `grid_scroll`: rows top..<bottom, columns left..<right moved
    /// up by `rows` (down when negative), in the flush numbered `sequence`.
    public struct Scroll: Sendable, Equatable {
        public let sequence: Int
        public let top: Int
        public let bottom: Int
        public let left: Int
        public let right: Int
        public let rows: Int
    }

    public fileprivate(set) var sequence = 0
    /// The latest scrolls, oldest first, for smooth scrolling. Frames can be
    /// skipped, so a reader takes those newer than the last it saw.
    public fileprivate(set) var scrolls: [Scroll] = []
    public fileprivate(set) var rows: [[Cell]] = []
    public fileprivate(set) var cursor: Cursor?
    public fileprivate(set) var cursorStyle = CursorStyle.block
    public fileprivate(set) var cursorHidden = false
    package fileprivate(set) var mouseEnabled = false
    package fileprivate(set) var externalTabline = false
    public fileprivate(set) var mode = ""
    public fileprivate(set) var guiFont = ""
    /// Neovim's 'titlestring' result. Sent only when the user enables 'title'.
    public fileprivate(set) var title = ""
    public fileprivate(set) var lineSpace = 0
    /// Neovim's 'mousehide': hide the pointer while typing. On by default.
    public fileprivate(set) var mouseHide = true
    public fileprivate(set) var highlights: [Int: Highlight] = [:]
    /// The command line and messages, while PicoVim draws them itself.
    public fileprivate(set) var external = ExternalScreen()
    /// `ext_cmdline` and `ext_messages` as Neovim last reported them.
    public fileprivate(set) var externalCommandLine = false
    public fileprivate(set) var externalMessages = false
    package fileprivate(set) var highlightRevision = 0
    public var width: Int { rows.first?.count ?? 0 }
    public var height: Int { rows.count }
}

// Only this reducer sees unflushed mutations. Swift arrays share unchanged rows
// between snapshots until a subsequent update writes to them.
struct LineGrid {
    private var frame = Frame()
    private var cursorStyles: [Frame.CursorStyle] = []
    private var modeIndex = 0
    private(set) var tabOrder: [Value] = []

    static func validateSize(width: Int, height: Int) throws {
        guard width > 0, height > 0, height <= Frame.maxAxis, width <= Frame.maxAxis,
            width <= Frame.maxCells / height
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
                foreground: args[0].number, background: args[1].number, special: args[2].number, blend: nil, traits: [])
            frame.highlightRevision += 1
        case "hl_attr_define":
            let args = try tuple.elements(2)
            guard case .map(let attributes) = args[1] else { throw NeovimError.malformed("highlight attributes") }
            let id = try args[0].number
            guard id >= 0 else { throw NeovimError.malformed("negative highlight ID") }
            guard id != 0 else { return }  // reserved for default_colors_set
            frame.highlights[id] = try .init(
                foreground: attributes["foreground"]?.number, background: attributes["background"]?.number,
                special: attributes["special"]?.number, blend: attributes["blend"]?.number,
                traits: Set(attributes.compactMap { $1 == .bool(true) ? $0 : nil }))
            frame.highlightRevision += 1
        case "mode_info_set":
            let args = try tuple.elements(2)
            let styles = try args[1].elements()
            cursorStyles = try args[0].flag ? styles.map(Self.cursorStyle) : []
        case "mode_change":
            let args = try tuple.elements(2)
            frame.mode = try args[0].text
            modeIndex = try args[1].number
            guard modeIndex >= 0 else { throw NeovimError.malformed("negative mode index") }
        case "busy_start", "busy_stop":
            _ = try tuple.elements()
            frame.cursorHidden = name == "busy_start"
        case "mouse_on", "mouse_off":
            _ = try tuple.elements()
            frame.mouseEnabled = name == "mouse_on"
        case "tabline_update":
            // A plugin can move tabpages without firing an autocmd. Compare
            // just the handles, ignoring label, buffer and cursor activity.
            let args = try tuple.elements(2)
            let tabs = try args[1].elements()
            let handles = tabs.compactMap { item -> Value? in
                guard case .map(let info) = item else { return nil }
                return info["tab"]
            }
            if handles.count == tabs.count { tabOrder = handles }
        case "set_title":
            frame.title = try tuple.elements(1)[0].text
        case "option_set":
            let args = try tuple.elements(2)
            switch args[0] {
            case .string("guifont"): frame.guiFont = try args[1].text
            case .string("linespace"): frame.lineSpace = try args[1].number
            case .string("mousehide"): frame.mouseHide = try args[1].flag
            case .string("ext_tabline"): frame.externalTabline = try args[1].flag
            case .string("ext_cmdline"):
                frame.externalCommandLine = try args[1].flag
                if !frame.externalCommandLine { frame.external = ExternalScreen() }
            case .string("ext_messages"):
                frame.externalMessages = try args[1].flag
                if !frame.externalMessages { frame.external = ExternalScreen() }
            case .string("ext_linegrid") where args[1] != .bool(true):
                throw NeovimError.incompatible("ext_linegrid was disabled")
            default: break
            }
        case "flush":
            _ = try tuple.elements()
            guard !frame.rows.isEmpty else { throw NeovimError.malformed("flush before grid_resize") }
            frame.cursorStyle = cursorStyles.indices.contains(modeIndex) ? cursorStyles[modeIndex] : .block
            frame.sequence += 1
            publish(frame)
        default:
            _ = try frame.external.update(name, tuple)
        }
    }

    private static func cursorStyle(_ value: Value) throws -> Frame.CursorStyle {
        guard case .map(let info) = value else { throw NeovimError.malformed("mode properties") }
        let shape = try Frame.CursorStyle.Shape(rawValue: info["cursor_shape"]?.text ?? "block") ?? .block
        let percent = try info["cell_percentage"]?.number ?? 0
        let highlight = try info["attr_id"]?.number ?? 0
        guard percent >= 0, highlight >= 0 else { throw NeovimError.malformed("cursor style") }
        // Neovim accepts e.g. ver150. Preserve its value and clip at draw time.
        // A block generally arrives with percentage zero. Some modes have no shape fields.
        func timing(_ key: String) throws -> Int { max(0, min(60_000, try info[key]?.number ?? 0)) }
        return .init(
            shape: shape, percentage: shape == .block || percent == 0 ? 100 : percent, highlight: highlight,
            blinkWait: try timing("blinkwait"), blinkOn: try timing("blinkon"), blinkOff: try timing("blinkoff"))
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

        if dx == 0, dy != 0 {
            frame.scrolls.append(
                Frame.Scroll(sequence: frame.sequence + 1, top: top, bottom: bottom, left: left, right: right, rows: dy)
            )
            if frame.scrolls.count > 16 { frame.scrolls.removeFirst(frame.scrolls.count - 16) }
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
