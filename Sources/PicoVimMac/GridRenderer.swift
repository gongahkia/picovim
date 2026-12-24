import AppKit
import CoreGraphics
import PicoVimCore
import PicoVimPresentation

@MainActor
package final class GridRenderer {
    private var font: GridFont
    /// The grid's resolved regular face, for native fields drawn over text.
    var baseFont: NSFont { font.base }
    var compositionFont: NSFont { font.base }
    private var option = ""
    private var lineSpace = 0
    private var colors: [Int: CGColor] = [:]
    package private(set) var geometry: GridGeometry

    package init(scale: CGFloat) {
        let font = GridFont(option: "")
        self.font = font
        geometry = font.metrics(scale: scale, lineSpace: 0)
    }

    package var typography = Typography() {
        didSet { if typography != oldValue { stale = true } }
    }
    private var stale = false

    package func configure(frame: Frame?, scale: CGFloat) {
        let requested = frame?.guiFont ?? ""
        let spacing = frame?.lineSpace ?? 0
        guard stale || requested != option || spacing != lineSpace || scale != geometry.scale else { return }
        if stale || requested != option {
            option = requested
            stale = false
            font = GridFont(option: requested, typography: typography)
        }
        lineSpace = spacing
        geometry = font.metrics(scale: scale, lineSpace: spacing, padding: typography.padding)
    }

    private func color(_ rgb: Int) -> CGColor {
        if let cached = colors[rgb] { return cached }
        let value = CGColor(
            srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
        if colors.count >= 256 { colors.removeAll(keepingCapacity: true) }
        colors[rgb] = value
        return value
    }

    /// Accepts a flipped (top-left origin) context in points. The caller's clip
    /// may be smaller than the view. Clear the entire exposed area, including
    /// edges vacated by an old grid during a live resize.
    package func draw(
        _ screen: Screen, in context: CGContext, bounds: CGRect, focused: Bool, layout: FileStripLayout? = nil,
        cursor drawsCursor: Bool = true, tint: CGFloat = 1
    ) {
        backgroundTint = tint
        defer { backgroundTint = 1 }
        let matrix = context.textMatrix
        let position = context.textPosition
        context.saveGState()
        defer {
            context.restoreGState()
            context.textMatrix = matrix
            context.textPosition = position
        }
        context.clip(to: bounds)
        let background = screen.palette.normal.background
        if tint < 1 {
            // Over something already drawn: each cell tints it once, below.
            context.setFillColor(CGColor(gray: 0, alpha: 0))
        } else if let clear = clearBackground {
            // A translucent window: the Normal colour only where Neovim set none.
            context.clear(bounds)
            context.setFillColor(clear)
        } else {
            context.setFillColor(color(background))
        }
        context.fill(bounds)

        guard let layout, !layout.slices.isEmpty else {
            drawGrid(screen, in: context, focused: focused, cursor: drawsCursor)
            return
        }
        for slice in layout.slices {
            if let clear = slice.clear {
                // Instead of the band drawn here before, not over it.
                if tint == 1, clearBackground != nil { context.clear(clear) }
                context.fill(clear)
            }
            guard slice.destination.intersects(context.boundingBoxOfClipPath) else { continue }
            context.saveGState()
            context.clip(to: slice.destination)
            context.translateBy(x: 0, y: slice.offset)
            drawGrid(screen, in: context, focused: focused, cursor: drawsCursor)
            context.restoreGState()
        }
    }

    /// Below 1 while drawing over a blur: cell backgrounds at that opacity.
    private var backgroundTint: CGFloat = 1

    /// Set for a translucent window: the colour drawn where a cell uses the
    /// default background. Cells with their own colour stay opaque.
    package var clearBackground: CGColor?

    /// What an empty part of the grid is painted with.
    func canvas(_ screen: Screen) -> CGColor { clearBackground ?? color(screen.palette.normal.background) }

    /// Cells whose text is not drawn, by row: the fold columns the native
    /// gutter draws over. Their backgrounds still are.
    package var hiddenText: [Int: [Int]] = [:]

    /// Cells a native bar draws over. Neovim's own cells are left out there,
    /// so a see-through window shows only the bar; `background` fills them.
    struct Cover: Equatable {
        let row: Int
        let columns: Range<Int>
        let background: Int?

        /// The same cover wherever its row is.
        var placed: Cover { Cover(row: 0, columns: columns, background: background) }
    }
    var covers: [Cover] = []
    /// The opacity of the covers' backgrounds.
    var coverOpacity: CGFloat = 1

    private func fill(_ covers: [Cover], in context: CGContext) {
        context.saveGState()
        // In place of the canvas colour, not on top of it.
        context.setBlendMode(.copy)
        for cover in covers {
            guard let background = cover.background, let fill = color(background).copy(alpha: coverOpacity) else {
                continue
            }
            context.setFillColor(fill)
            context.fill(geometry.rect(row: cover.row, column: cover.columns.lowerBound, width: cover.columns.count))
        }
        context.restoreGState()
    }

    private func drawGrid(_ screen: Screen, in context: CGContext, focused: Bool, cursor drawsCursor: Bool) {
        let background = screen.palette.normal.background
        let frame = screen.frame
        let clip = context.boundingBoxOfClipPath
        for row in frame.rows.indices {
            let strip = geometry.rect(row: row, column: 0, width: frame.width)
            guard strip.intersects(clip) else { continue }
            let covered = backgroundTint < 1 ? [] : covers.filter { $0.row == row }
            if !covered.isEmpty {
                context.saveGState()
                context.addRect(strip)
                for cover in covered {
                    context.addRect(
                        geometry.rect(row: row, column: cover.columns.lowerBound, width: cover.columns.count))
                }
                context.clip(using: .evenOdd)
            }
            defer {
                if !covered.isEmpty {
                    context.restoreGState()
                    fill(covered, in: context)
                }
            }
            screen.forEachRun(in: row) { columns, style in
                guard style.background != background || backgroundTint < 1 else { return }
                let fill = color(style.background)
                context.setFillColor(backgroundTint < 1 ? fill.copy(alpha: backgroundTint) ?? fill : fill)
                context.fill(geometry.rect(row: row, column: columns.lowerBound, width: columns.count))
            }
            let hidden = hiddenText[row]
            if let hidden {
                context.saveGState()
                context.addRect(strip)
                for column in hidden { context.addRect(geometry.rect(row: row, column: column, width: 1)) }
                context.clip(using: .evenOdd)
            }
            defer { if hidden != nil { context.restoreGState() } }
            screen.forEachText(in: row) { run in
                let box = geometry.rect(row: row, column: run.columns.lowerBound, width: run.columns.count)
                guard box.intersects(clip) else { return }
                context.setFillColor(color(run.style.foreground))
                if run.style.dim { context.setAlpha(0.5) }
                font.draw(
                    cells: frame.rows[row], columns: run.columns, ascii: run.ascii, style: run.style,
                    box: box, geometry: geometry, context: context)
                if run.style.dim { context.setAlpha(1) }
            }
            screen.forEachRun(in: row) { columns, style in
                guard !style.concealed, style.underline != .none || style.strikethrough || style.overline else {
                    return
                }
                let box = geometry.rect(row: row, column: columns.lowerBound, width: columns.count)
                decorate(style, in: box, context: context)
            }
        }
        if drawsCursor, let cursor = screen.cursor {
            drawCursor(cursor, screen: screen, focused: focused, context: context)
        }
    }

    /// The animated cursor, in view coordinates. The glyph under a block
    /// cursor appears once the shape has landed, at the target cell moved by
    /// that cell's file strip `offset`.
    /// The cursor's colour, for effects drawn around it.
    package func cursorColor(_ screen: Screen) -> CGColor? {
        screen.cursor.map { color($0.background) }
    }

    package func drawCursor(
        _ screen: Screen, shape: CursorQuad, landed: Bool, offset: CGFloat, focused: Bool, context: CGContext
    ) {
        guard let cursor = screen.cursor else { return }
        guard focused, !landed else {
            context.saveGState()
            context.translateBy(x: 0, y: offset)
            drawCursor(cursor, screen: screen, focused: focused, context: context)
            context.restoreGState()
            return
        }
        context.saveGState()
        defer { context.restoreGState() }
        if cursor.blend > 0 { context.setAlpha(CGFloat(100 - cursor.blend) / 100) }
        context.addPath(shape.path)
        context.setFillColor(color(cursor.background))
        context.fillPath()
    }

    private func decorate(_ style: Style, in box: CGRect, context: CGContext) {
        let pixel = geometry.pixel
        let y = box.maxY - 2 * pixel
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: box)
        context.setFillColor(color(style.foreground))
        func rule(_ y: CGFloat) {
            context.fill(CGRect(x: box.minX, y: y, width: box.width, height: pixel))
        }
        if style.overline { rule(box.minY) }
        if style.strikethrough { rule(box.minY + (geometry.baseline * geometry.scale * 0.6).rounded() * pixel) }
        context.setFillColor(color(style.special))
        switch style.underline {
        case .none: break
        case .single: rule(y)
        case .double:
            rule(y)
            rule(y - 2 * pixel)
        case .curl:
            context.setLineWidth(pixel)
            context.setStrokeColor(color(style.special))
            let radius = max(pixel, 1)
            var x = box.minX
            let center = box.maxY - radius - pixel
            var direction: CGFloat = 1
            context.beginPath()
            context.move(to: CGPoint(x: x, y: center))
            while x < box.maxX {
                context.addQuadCurve(
                    to: CGPoint(x: x + 2 * radius, y: center),
                    control: CGPoint(x: x + radius, y: center + direction * 2 * radius))
                direction = -direction
                x += 2 * radius
            }
            context.strokePath()
        case .dotted, .dashed:
            let length = style.underline == .dotted ? pixel : 3
            var x = box.minX
            while x < box.maxX {
                context.fill(CGRect(x: x, y: y, width: length, height: pixel))
                x += length + 2 * pixel
            }
        }
    }

    private func drawCursor(_ cursor: Screen.Cursor, screen: Screen, focused: Bool, context: CGContext) {
        let cell = geometry.rect(row: cursor.row, column: cursor.column, width: cursor.width)
        if cursor.blend > 0 {
            context.setAlpha(CGFloat(100 - cursor.blend) / 100)
            context.beginTransparencyLayer(in: cell, auxiliaryInfo: nil)
        }
        defer { if cursor.blend > 0 { context.endTransparencyLayer() } }
        if !focused {
            let half = geometry.pixel / 2
            context.setStrokeColor(color(cursor.background))
            context.stroke(cell.insetBy(dx: half, dy: half), width: geometry.pixel)
            return
        }
        context.setFillColor(color(cursor.background))
        context.fill(geometry.cursorRect(cursor))
        guard cursor.style.shape == .block else { return }
        let cells = screen.frame.rows[cursor.row]
        let current = cells[cursor.column]
        let style = screen.palette[current.highlight]
        guard !style.concealed, !current.text.isEmpty, current.text != " " else { return }
        context.setFillColor(color(cursor.foreground))
        let bytes = current.text.utf8
        let ascii = cursor.width == 1 && bytes.count == 1 && (32...126).contains(bytes.first ?? 0)
        font.draw(
            cells: cells, columns: cursor.column..<(cursor.column + cursor.width), ascii: ascii,
            style: style, box: cell, geometry: geometry, context: context)
    }
}
