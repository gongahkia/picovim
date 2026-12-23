import PicoVimCore

package struct Style: Sendable, Equatable {
    package enum Underline: Sendable { case none, single, double, curl, dotted, dashed }

    package let foreground: Int
    package let background: Int
    package let special: Int
    package let bold: Bool
    package let italic: Bool
    package let underline: Underline
    package let strikethrough: Bool
    package let overline: Bool
    package let dim: Bool
    package let concealed: Bool

    /// Its underline repeats a pattern from where a run of cells starts.
    package var patterned: Bool { [.curl, .dotted, .dashed].contains(underline) }

    fileprivate init(_ highlight: Frame.Highlight?, defaults: Frame.Highlight?, background fallback: Int?) {
        func rgb(_ color: Int?) -> Int? {
            guard let color, (0...0xff_ffff).contains(color) else { return nil }
            return color
        }
        let traits = highlight?.traits ?? []
        let fg = rgb(highlight?.foreground) ?? rgb(defaults?.foreground) ?? 0xffffff
        // The fallback stands in for Neovim's default background, which is
        // black or white rather than absent when Normal has none.
        let bg = rgb(highlight?.background) ?? fallback ?? rgb(defaults?.background) ?? 0
        foreground = traits.contains("reverse") ? bg : fg
        background = traits.contains("reverse") ? fg : bg
        special = rgb(highlight?.special) ?? rgb(defaults?.special) ?? foreground
        bold = traits.contains("bold")
        italic = traits.contains("italic")
        strikethrough = traits.contains("strikethrough")
        overline = traits.contains("overline")
        dim = traits.contains("dim")
        concealed = traits.contains("conceal")
        if traits.contains("undercurl") {
            underline = .curl
        } else if traits.contains("underdouble") {
            underline = .double
        } else if traits.contains("underdotted") {
            underline = .dotted
        } else if traits.contains("underdashed") {
            underline = .dashed
        } else if traits.contains("underline") {
            underline = .single
        } else {
            underline = .none
        }
    }
}

package struct Palette: Sendable {
    private let styles: [Int: Style]
    package let normal: Style

    /// `background` replaces Neovim's default background, for when `Normal`
    /// has none, as with transparent.nvim. Neovim then still reports black
    /// or white, so pass it only when the title observer says so. Reverse
    /// video and every highlight without its own background use it too.
    package init(_ frame: Frame, background: Int? = nil) {
        let defaults = frame.highlights[0]
        let fallback = background.flatMap { (0...0xff_ffff).contains($0) ? $0 : nil }
        normal = Style(nil, defaults: defaults, background: fallback)
        let highlights = fallback.map { frame.highlights(background: $0) } ?? frame.highlights
        var styles = highlights.mapValues { Style($0, defaults: defaults, background: fallback) }
        // Highlight 0 holds the defaults themselves, not a colour of its own:
        // cells that use it must take the replacement too.
        styles[0] = normal
        self.styles = styles
    }

    package subscript(_ id: Int) -> Style { styles[id] ?? normal }

    /// The highlights that look different from `old`.
    package func changes(from old: Palette) -> Set<Int> {
        Set(styles.keys).union(old.styles.keys).filter { self[$0] != old[$0] }
    }
}

/// A presentation of a complete frame from one session. Rows and the resolved
/// palette are copy-on-write. No incremental damage survives between frames.
package struct Screen: Sendable {
    package struct Cursor: Sendable {
        package let row: Int
        package let column: Int
        package let width: Int
        package let style: Frame.CursorStyle
        package let foreground: Int
        package let background: Int
        package let blend: Int
    }

    package struct TextRun: Sendable {
        package let columns: Range<Int>
        package let style: Style
        /// Only single-cell printable ASCII can use the fixed-offset fast path.
        package let ascii: Bool
    }

    package let frame: Frame
    package let palette: Palette

    /// The same frame with another palette, such as one with a fallback background.
    package init(_ frame: Frame, palette: Palette) {
        self.frame = frame
        self.palette = palette
    }

    package init?(_ frame: Frame, replacing previous: Screen? = nil) {
        guard frame.sequence > (previous?.frame.sequence ?? 0) else { return nil }
        self.frame = frame
        if let previous, previous.frame.highlightRevision == frame.highlightRevision {
            palette = previous.palette
        } else {
            palette = Palette(frame)
        }
    }

    package var cursor: Cursor? {
        // The native command line draws its own caret.
        guard !frame.cursorHidden, frame.external.commandLine == nil, let position = frame.cursor else { return nil }
        let row = frame.rows[position.row]
        var column = position.column
        if row[column].text.isEmpty && column > 0 { column -= 1 }
        let wide = column + 1 < row.count && row[column + 1].text.isEmpty
        let style = frame.cursorStyle
        let highlight = frame.highlights[style.highlight]
        let invert = style.highlight == 0 || highlight == nil
        let blend = max(0, highlight?.blend ?? 0)
        guard blend < 100 else { return nil }
        let colors = palette[invert ? row[column].highlight : style.highlight]
        return Cursor(
            row: position.row, column: column, width: wide ? 2 : 1, style: style,
            foreground: invert ? colors.background : colors.foreground,
            background: invert ? colors.foreground : colors.background, blend: blend)
    }

    /// Backgrounds and decorations follow highlight boundaries, even on spaces.
    package func forEachRun(in row: Int, _ draw: (Range<Int>, Style) -> Void) {
        let cells = frame.rows[row]
        var start = 0
        while start < cells.count {
            let id = cells[start].highlight
            var end = start + 1
            while end < cells.count && cells[end].highlight == id { end += 1 }
            draw(start..<end, palette[id])
            start = end
        }
    }

    /// The grid owns glyph origins. Keep a non-ASCII cluster together and
    /// reserve the adjacent continuation cell exactly when Neovim sends one.
    package func forEachText(in row: Int, _ draw: (TextRun) -> Void) {
        let cells = frame.rows[row]
        func wide(_ index: Int) -> Bool { index + 1 < cells.count && cells[index + 1].text.isEmpty }
        func printable(_ index: Int) -> Bool {
            let bytes = cells[index].text.utf8
            guard bytes.count == 1, let byte = bytes.first else { return false }
            return (32...126).contains(byte) && !wide(index)
        }
        var index = 0
        while index < cells.count {
            let cell = cells[index]
            let start = index
            if cell.text.isEmpty || cell.text == " " {
                index += 1
                continue
            }
            let style = palette[cell.highlight]
            if printable(index) {
                index += 1
                var end = index
                while index < cells.count && cells[index].highlight == cell.highlight && printable(index) {
                    if cells[index].text != " " { end = index + 1 }
                    index += 1
                }
                if !style.concealed { draw(TextRun(columns: start..<end, style: style, ascii: true)) }
            } else {
                index += wide(index) ? 2 : 1
                if !style.concealed { draw(TextRun(columns: start..<index, style: style, ascii: false)) }
            }
        }
    }
}
