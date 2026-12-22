/// `ext_multigrid`: Neovim sends each window, float, the popup menu and the
/// message area as its own grid, with positions, and the UI composes them.
/// This reducer keeps every grid and composes the same screen that
/// `ext_linegrid` alone would send, so the renderer is unchanged; the grids
/// and their places are kept for effects that need windows apart.
struct GridSet {
    struct Placement: Equatable {
        var row: Int
        var column: Int
        /// 0: a window in the layout; 1: a float or the message area.
        var layer: Int
        var zindex = 0
        var order = 0
        var hidden = false
        var mouse = true
        /// The message area scrolled up: a separator line goes above it.
        var separator: String?
        var message = false
    }

    /// Each grid's window handle, viewport and margins, as Neovim reported.
    private var windows: [Int: Int] = [:]
    private var viewports: [Int: Frame.Viewport] = [:]
    private var margins: [Int: (top: Int, bottom: Int)] = [:]

    /// `hl_group_set`'s id for MsgSeparator, drawn under the separator line.
    var separatorHighlight = 0
    /// Blended highlights already defined, by back, front and see-through.
    private var blends: [BlendKey: Int] = [:]
    private var blendRevision = -1
    private static let firstBlend = 1 << 24

    private struct BlendKey: Hashable {
        let back: Int
        let front: Int
        let through: Bool
    }

    private(set) var grids: [Int: [[Frame.Cell]]] = [:]
    private(set) var placements: [Int: Placement] = [:]
    private(set) var cursor: (grid: Int, row: Int, column: Int)?
    /// Vertical scrolls since the last compose, in screen rows.
    private var scrolls: [Frame.Scroll] = []

    static let events: Set<String> = [
        "grid_resize", "grid_clear", "grid_line", "grid_cursor_goto", "grid_scroll", "grid_destroy", "win_pos",
        "win_float_pos", "win_external_pos", "win_hide", "win_close", "msg_set_pos", "win_viewport",
        "win_viewport_margins", "win_extmark",
    ]

    mutating func update(_ name: String, _ tuple: Value, sequence: Int) throws {
        let args = try tuple.elements(1)
        let grid = try args[0].number
        switch name {
        case "grid_resize":
            let args = try tuple.elements(3)
            let width = try args[1].number
            let height = try args[2].number
            try LineGrid.validateSize(width: width, height: height)
            let old = grids[grid] ?? []
            var rows = Array(repeating: Array(repeating: Frame.Cell.blank, count: width), count: height)
            let columns = 0..<min(old.first?.count ?? 0, width)
            for row in 0..<min(old.count, height) {
                rows[row].replaceSubrange(columns, with: old[row][columns])
            }
            grids[grid] = rows
            if let cursor, cursor.grid == grid, cursor.row >= height || cursor.column >= width { self.cursor = nil }
        case "grid_clear":
            guard let rows = grids[grid] else { return }
            grids[grid] = Array(repeating: Array(repeating: .blank, count: rows.first?.count ?? 0), count: rows.count)
        case "grid_line":
            let args = try tuple.elements(4)
            guard var rows = grids[grid] else { throw NeovimError.malformed("grid_line for unknown grid \(grid)") }
            grids[grid] = nil  // keep the rows uniquely referenced while editing
            defer { grids[grid] = rows }
            try LineGrid.line(&rows, row: args[1].number, column: args[2].number, cells: args[3])
        case "grid_cursor_goto":
            let args = try tuple.elements(3)
            let row = try args[1].number
            let column = try args[2].number
            guard let rows = grids[grid], rows.indices.contains(row), (0..<(rows.first?.count ?? 0)).contains(column)
            else { throw NeovimError.malformed("cursor outside grid") }
            cursor = (grid, row, column)
        case "grid_scroll":
            let args = try tuple.elements(7)
            guard var rows = grids[grid] else { throw NeovimError.malformed("grid_scroll for unknown grid \(grid)") }
            grids[grid] = nil
            defer { grids[grid] = rows }
            let scroll = try LineGrid.scroll(&rows, args)
            if let scroll, let place = placements[grid] {
                scrolls.append(
                    Frame.Scroll(
                        sequence: sequence, top: scroll.top + place.row, bottom: scroll.bottom + place.row,
                        left: scroll.left + place.column, right: scroll.right + place.column, rows: scroll.rows))
            } else if let scroll, grid == 1 {
                scrolls.append(
                    Frame.Scroll(
                        sequence: sequence, top: scroll.top, bottom: scroll.bottom,
                        left: scroll.left, right: scroll.right, rows: scroll.rows))
            }
        case "grid_destroy":
            grids[grid] = nil
            placements[grid] = nil
            windows[grid] = nil
            viewports[grid] = nil
            margins[grid] = nil
            if cursor?.grid == grid { cursor = nil }
        case "win_pos":
            let args = try tuple.elements(6)
            placements[grid] = Placement(row: try args[2].number, column: try args[3].number, layer: 0)
            windows[grid] = try? args[1].handle(type: 1)
        case "win_float_pos":
            let args = try tuple.elements(8)
            var place = Placement(row: 0, column: 0, layer: 1)
            windows[grid] = try? args[1].handle(type: 1)
            place.mouse = args[6] != .bool(false)
            place.zindex = try args[7].number
            place.order = args.count > 8 ? try args[8].number : 0
            if args.count > 10 {
                // Neovim 0.10 and later report where the float lands on screen.
                place.row = try args[9].number
                place.column = try args[10].number
            } else {
                let anchor = try args[2].text
                let base = placements[try args[3].number] ?? Placement(row: 0, column: 0, layer: 0)
                let size = (rows: grids[grid]?.count ?? 0, columns: grids[grid]?.first?.count ?? 0)
                var row = base.row + Int(try args[4].coordinate)
                var column = base.column + Int(try args[5].coordinate)
                if anchor.hasPrefix("S") { row -= size.rows }
                if anchor.hasSuffix("E") { column -= size.columns }
                place.row = row
                place.column = column
            }
            placements[grid] = place
        case "msg_set_pos":
            guard grid > 0 else { return }
            let args = try tuple.elements(2)
            var place = Placement(row: try args[1].number, column: 0, layer: 1)
            place.message = true
            if args.count > 3, args[2] == .bool(true) {
                let character = try args[3].text
                place.separator = character.isEmpty ? " " : character
            }
            place.zindex = args.count > 4 ? try args[4].number : 200
            place.order = args.count > 5 ? try args[5].number : Int.max
            placements[grid] = place
        case "win_hide", "win_external_pos":
            placements[grid]?.hidden = true
        case "win_viewport":
            let args = try tuple.elements(7)
            let top = try args[2].number
            let lines = max(1, try args[6].number)
            viewports[grid] = Frame.Viewport(
                // botline is the first line past the window.
                top: top + 1, bottom: min(lines, max(top + 1, try args[3].number - 1)),
                cursor: try args[4].number + 1, lines: lines)
            windows[grid] = (try? args[1].handle(type: 1)) ?? windows[grid]
        case "win_viewport_margins":
            let args = try tuple.elements(4)
            margins[grid] = (try args[2].number, try args[3].number)
        case "win_close":
            placements[grid] = nil
        default:
            break
        }
    }

    /// The composed screen: grid 1, then windows, then floats and the message
    /// area by z-index and composition order, each clipped to the screen.
    mutating func compose(into frame: inout Frame) {
        guard let base = grids[1] else { return }
        if blendRevision != frame.highlightRevision {
            blends.removeAll()
        }
        // Defining a blend is a change too, but not one that outdates the rest.
        defer { blendRevision = frame.highlightRevision }
        var rows = base
        let height = rows.count
        let width = rows.first?.count ?? 0
        var layers: [Frame.GridPlacement] = []
        var underlays: [Frame.Underlay] = []
        for (grid, place) in stacked() {
            guard let cells = grids[grid] else { continue }
            let gridHeight = cells.count
            let gridWidth = cells.first?.count ?? 0
            layers.append(
                Frame.GridPlacement(
                    grid: grid, row: place.row, column: place.column, width: gridWidth, height: gridHeight,
                    mouse: place.mouse, floating: place.layer == 1 && !place.message, message: place.message,
                    window: place.message ? nil : windows[grid], viewport: viewports[grid],
                    marginTop: margins[grid]?.top ?? 0, marginBottom: margins[grid]?.bottom ?? 0))
            let rowRange = max(0, place.row)..<min(height, place.row + gridHeight)
            let columnRange = max(0, place.column)..<min(width, place.column + gridWidth)
            guard !rowRange.isEmpty, !columnRange.isEmpty else { continue }
            if place.layer == 1, !place.message {
                var strongest = 0
                for row in rowRange {
                    for column in columnRange {
                        let id = cells[row - place.row][column - place.column].highlight
                        strongest = max(strongest, frame.highlights[id]?.blend ?? 0)
                    }
                }
                if strongest > 0 {
                    underlays.append(
                        Frame.Underlay(
                            grid: grid, row: rowRange.lowerBound, column: columnRange.lowerBound,
                            width: columnRange.count, height: rowRange.count, blend: min(100, strongest),
                            beneath: rowRange.map { Array(rows[$0][columnRange]) },
                            own: rowRange.map { row in
                                columnRange.map { cells[row - place.row][$0 - place.column] }
                            }))
                }
            }
            for row in rowRange {
                let source = cells[row - place.row]
                let from = columnRange.lowerBound - place.column
                if place.layer == 1, source.contains(where: { (frame.highlights[$0.highlight]?.blend ?? 0) > 0 }) {
                    for column in columnRange {
                        rows[row][column] = blend(source[column - place.column], over: rows[row][column], in: &frame)
                    }
                } else {
                    rows[row].replaceSubrange(columnRange, with: source[from..<(from + columnRange.count)])
                }
            }
            if let separator = place.separator, (0..<height).contains(place.row - 1) {
                let cell = Frame.Cell(text: separator, highlight: separatorHighlight)
                rows[place.row - 1] = Array(repeating: cell, count: width)
            }
        }
        frame.setComposed(rows: rows, layers: layers.reversed())
        frame.setUnderlays(underlays)
        if let cursor, let screen = screenPosition(cursor), (0..<height).contains(screen.row),
            (0..<width).contains(screen.column)
        {
            frame.setCursor(row: screen.row, column: screen.column)
        } else if cursor != nil {
            frame.setCursor(nil)
        }
        for scroll in scrolls { frame.appendScroll(scroll) }
        scrolls.removeAll()
    }

    /// A float cell over what is beneath, as Neovim's compositor blends a
    /// window with 'winblend' or 'pumblend' (`hl_blend_attrs`): a blank lets
    /// the text beneath show through, and colours mix by the blend ratio.
    private mutating func blend(_ front: Frame.Cell, over back: Frame.Cell, in frame: inout Frame) -> Frame.Cell {
        guard let ratio = frame.highlights[front.highlight]?.blend, ratio > 0 else { return front }
        let through = front.text == " " && !back.text.isEmpty
        let key = BlendKey(back: back.highlight, front: front.highlight, through: through)
        let id: Int
        if let known = blends[key] {
            id = known
        } else {
            id = Self.firstBlend + blends.count
            blends[key] = id
            frame.define(id, Self.blended(back.highlight, front.highlight, ratio: ratio, through: through, in: frame))
        }
        return Frame.Cell(text: through ? back.text : front.text, highlight: id)
    }

    static func blended(_ back: Int, _ front: Int, ratio: Int, through: Bool, in frame: Frame) -> Frame.Highlight {
        let normal = frame.highlights[0]
        let backHighlight = frame.highlights[back]
        let frontHighlight = frame.highlights[front]
        // Unset colours are the default ones, as Neovim's get_colors_force.
        func colors(_ highlight: Frame.Highlight?) -> (foreground: Int, background: Int, special: Int) {
            var foreground = highlight?.foreground ?? normal?.foreground ?? 0xffffff
            var background = highlight?.background ?? normal?.background ?? 0
            if highlight?.traits.contains("reverse") == true { swap(&foreground, &background) }
            return (foreground, background, highlight?.special ?? normal?.special ?? foreground)
        }
        let b = colors(backHighlight)
        let f = colors(frontHighlight)
        func mix(_ ratio: Int, _ first: Int, _ second: Int) -> Int {
            func channel(_ shift: Int) -> Int {
                (ratio * ((first >> shift) & 0xff) + (100 - ratio) * ((second >> shift) & 0xff)) / 100
            }
            return (channel(16) << 16) + (channel(8) << 8) + channel(0)
        }
        let underlined: Set<String> = ["underline", "undercurl", "underdouble", "underdotted", "underdashed"]
        var traits = (through ? backHighlight?.traits : frontHighlight?.traits) ?? []
        traits.remove("reverse")
        let foreground = through ? mix(ratio, b.foreground, f.background) : mix(ratio / 2, b.foreground, f.foreground)
        let special: Int? =
            traits.isDisjoint(with: underlined)
            ? nil : (through ? mix(ratio, b.special, f.background) : mix(ratio / 2, b.background, f.special))
        return Frame.Highlight(
            foreground: foreground, background: mix(ratio, b.background, f.background), special: special, blend: nil,
            traits: traits, mix: .init(back: back, front: front, ratio: ratio, through: through))
    }

    private func stacked() -> [(Int, Placement)] {
        placements.filter { !$0.value.hidden && $0.key != 1 }.sorted { a, b in
            let left = a.value
            let right = b.value
            if left.layer != right.layer { return left.layer < right.layer }
            if left.zindex != right.zindex { return left.zindex < right.zindex }
            if left.order != right.order { return left.order < right.order }
            return a.key < b.key
        }
    }

    private func screenPosition(_ cursor: (grid: Int, row: Int, column: Int)) -> (row: Int, column: Int)? {
        if cursor.grid == 1 { return (cursor.row, cursor.column) }
        guard let place = placements[cursor.grid], !place.hidden else { return nil }
        return (place.row + cursor.row, place.column + cursor.column)
    }
}

extension Value {
    /// An anchor coordinate: Neovim sends floats, older versions integers.
    fileprivate var coordinate: Double {
        get throws {
            switch self {
            case .double(let value): value
            case .int(let value): Double(value)
            default: throw NeovimError.malformed("expected a number")
            }
        }
    }
}
