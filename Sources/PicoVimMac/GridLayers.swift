import AppKit
import PicoVimCore
import PicoVimPresentation

/// A run of columns in one grid row, with the picture it last drew.
private final class RowTile: CALayer {
    var columns = 0..<0
    var row = 0
    /// What is drawn, or nil before the first drawing.
    var content: GridLayers.Content?
    var paint: (@MainActor (RowTile, CGContext) -> Void)?

    override func action(forKey event: String) -> (any CAAction)? { NSNull() }

    override func draw(in context: CGContext) {
        nonisolated(unsafe) let context = context
        nonisolated(unsafe) let tile = self
        MainActor.assumeIsolated { tile.paint?(tile, context) }
    }
}

private final class CursorLayer: CALayer {
    var paint: (@MainActor (CGContext) -> Void)?

    override func action(forKey event: String) -> (any CAAction)? { NSNull() }

    override func draw(in context: CGContext) {
        nonisolated(unsafe) let context = context
        nonisolated(unsafe) let layer = self
        MainActor.assumeIsolated { layer.paint?(context) }
    }
}

private final class StillLayer: CALayer {
    override func action(forKey event: String) -> (any CAAction)? { NSNull() }
}

private final class StillShape: CAShapeLayer {
    override func action(forKey event: String) -> (any CAAction)? { NSNull() }
}

/// The grid as one layer per row, or per split window's part of a row. A
/// scroll moves the layers it can keep, and a changed row repaints only the
/// columns that changed. Each layer is compared with what it last drew, so
/// skipped frames and missed scrolls cost time, never correctness.
@MainActor
final class GridLayers {
    /// Everything that decides how one row looks, apart from where it is.
    struct Content: Equatable {
        var cells: [Frame.Cell]
        var covers: [GridRenderer.Cover] = []
        var hidden: [Int] = []
        var guides: [Int] = []
        var swatches: [Swatch] = []

        struct Swatch: Equatable {
            let column: Int
            let width: Int
            let rgb: Int
            let alpha: Double
        }

        /// Equal in what can't be told column by column.
        func dressed(as other: Content) -> Bool { covers == other.covers && swatches == other.swatches }
    }

    /// What every row shares. A change repaints them all.
    struct Look: Equatable {
        var geometry: GridGeometry
        var columns: Int
        var typography: Typography
        var font: String
        var normal: Style
        var clear: CGColor?
        var coverOpacity: CGFloat
    }

    /// The region a smooth scroll moves, in grid cells.
    struct Region: Equatable {
        let top: Int
        let bottom: Int
        let left: Int
        let right: Int

        init(_ scroll: Frame.Scroll) {
            top = scroll.top
            bottom = scroll.bottom
            left = scroll.left
            right = scroll.right
        }
    }

    private let root = StillLayer()
    private let margins = StillShape()
    private let cursor = CursorLayer()
    private var rows: [[RowTile]] = []
    private var look: Look?
    private var palette: (revision: Int, value: Palette)?
    private var offsets: [CGFloat] = []
    private let paint: @MainActor (CGContext, _ row: Int, _ area: CGRect) -> Void

    /// The rows in motion, clipped to their region, and those leaving it by
    /// how many rows from its top they are.
    private var slider: (region: Region, layer: CALayer, leaving: [(place: Int, tile: RowTile)])?

    /// Tiles repainted, and how many columns, since the counts were reset.
    private(set) var repainted = (tiles: 0, columns: 0)

    /// `paint` draws a row over `area`, in grid coordinates.
    init(
        in host: CALayer, paint: @escaping @MainActor (CGContext, _ row: Int, _ area: CGRect) -> Void,
        cursor paintCursor: @escaping @MainActor (CGContext) -> Void
    ) {
        self.paint = paint
        margins.fillRule = .evenOdd
        // Under every native view over the grid, whatever order they arrive in.
        root.zPosition = -2
        cursor.zPosition = -1
        root.addSublayer(margins)
        host.addSublayer(root)
        host.addSublayer(cursor)
        cursor.paint = { [weak cursor] context in
            guard let cursor else { return }
            context.translateBy(x: -cursor.frame.minX, y: -cursor.frame.minY)
            paintCursor(context)
        }
        isHidden = true
    }

    var isHidden: Bool {
        get { root.isHidden }
        set {
            root.isHidden = newValue
            if newValue { cursor.isHidden = true }
        }
    }

    // MARK: Rows

    /// Shows `screen`. `offsets` move each row down past the file strips.
    /// `scrolls` happened since the last screen shown, as hints of what to
    /// reuse. `sliding` is the region a smooth scroll is moving, if any.
    func show(
        _ screen: Screen, look next: Look, offsets: [CGFloat], bounds: CGRect, canvas: CGColor,
        scrolls: [Frame.Scroll], sliding: Region?, content: (Int) -> Content
    ) {
        repainted = (0, 0)
        let frame = screen.frame
        if slider != nil, slider?.region != sliding { endSlide() }
        let rebuild =
            rows.count != frame.height || look?.columns != next.columns || look?.geometry != next.geometry
        var stale = look != next
        look = next
        if rebuild {
            endSlide()
            for tile in rows.joined() { tile.removeFromSuperlayer() }
            rows = (0..<frame.height).map { _ in [tile(0..<next.columns)] }
            stale = true
        } else {
            for scroll in scrolls { move(scroll, sliding: sliding) }
        }

        var recolored: Set<Int> = []
        if let palette, palette.revision != frame.highlightRevision {
            recolored = screen.palette.changes(from: palette.value)
        }
        palette = (frame.highlightRevision, screen.palette)

        self.offsets = offsets
        for (row, tiles) in rows.enumerated() {
            let wanted = content(row)
            for tile in tiles {
                tile.row = row
                place(tile)
                update(tile, wanted, stale: stale, recolored: recolored, palette: screen.palette)
            }
        }
        showMargins(bounds, canvas: canvas)
        for tile in rows.joined() { tile.displayIfNeeded() }
    }

    private func tile(_ columns: Range<Int>) -> RowTile {
        let tile = RowTile()
        tile.columns = columns
        tile.anchorPoint = .zero
        tile.contentsScale = look?.geometry.scale ?? 1
        tile.paint = { [weak self] tile, context in self?.draw(tile, in: context) }
        root.addSublayer(tile)
        return tile
    }

    private func draw(_ tile: RowTile, in context: CGContext) {
        guard let look else { return }
        let area = look.geometry.rect(row: tile.row, column: tile.columns.lowerBound, width: tile.columns.count)
        context.translateBy(x: -area.minX, y: -area.minY)
        paint(context, tile.row, area)
    }

    private func place(_ tile: RowTile) {
        guard let look else { return }
        let rect = look.geometry.rect(row: tile.row, column: tile.columns.lowerBound, width: tile.columns.count)
        var origin = CGPoint(x: rect.minX, y: rect.minY + offsets[tile.row])
        if let slider, tile.superlayer === slider.layer {
            origin.x -= slider.layer.frame.minX
            origin.y -= slider.layer.frame.minY
        }
        if tile.bounds.size != rect.size { tile.bounds = CGRect(origin: .zero, size: rect.size) }
        if tile.position != origin { tile.position = origin }
    }

    private func update(
        _ tile: RowTile, _ wanted: Content, stale: Bool, recolored: Set<Int>, palette: Palette
    ) {
        defer { tile.content = wanted }
        guard !stale, let old = tile.content, let look, old.dressed(as: wanted), old.cells.count == wanted.cells.count
        else { return repaint(tile, tile.columns) }
        let marked = Set(old.guides).symmetricDifference(wanted.guides)
            .union(Set(old.hidden).symmetricDifference(wanted.hidden))
        if recolored.isEmpty, marked.isEmpty, old.cells == wanted.cells { return }
        func changed(_ column: Int) -> Bool {
            marked.contains(column) || old.cells[column] != wanted.cells[column]
                || recolored.contains(wanted.cells[column].highlight)
        }
        guard var first = tile.columns.first(where: changed), var last = tile.columns.last(where: changed) else {
            return
        }
        // A ligature can span unchanged cells.
        if look.typography.ligatures { return repaint(tile, tile.columns) }
        // A patterned underline starts over where its run does.
        func patterned(_ column: Int) -> Bool {
            tile.columns.contains(column)
                && (palette[old.cells[column].highlight].patterned || palette[wanted.cells[column].highlight].patterned)
        }
        while patterned(first - 1) { first -= 1 }
        while patterned(last + 1) { last += 1 }
        // A slanted glyph may lean over its neighbour.
        repaint(tile, max(tile.columns.lowerBound, first - 2)..<min(tile.columns.upperBound, last + 3))
    }

    private func repaint(_ tile: RowTile, _ columns: Range<Int>) {
        guard let look else { return }
        repainted.tiles += 1
        repainted.columns += columns.count
        if columns == tile.columns { return tile.setNeedsDisplay() }
        tile.setNeedsDisplay(
            CGRect(
                x: CGFloat(columns.lowerBound - tile.columns.lowerBound) * look.geometry.cell.width, y: 0,
                width: CGFloat(columns.count) * look.geometry.cell.width, height: look.geometry.cell.height))
    }

    /// The canvas around the rows. They paint their own, so a see-through
    /// window is tinted once everywhere.
    private func showMargins(_ bounds: CGRect, canvas: CGColor) {
        guard let look else { return }
        let path = CGMutablePath()
        path.addRect(bounds)
        var row = 0
        while row < rows.count {
            var end = row + 1
            while end < rows.count, offsets[end] == offsets[row] { end += 1 }
            var band = look.geometry.rect(row: row, column: 0, width: look.columns)
            band.size.height = CGFloat(end - row) * look.geometry.cell.height
            // Rows past the edge, during a live resize, must not invert it.
            band = band.offsetBy(dx: 0, dy: offsets[row]).intersection(bounds)
            if !band.isEmpty { path.addRect(band) }
            row = end
        }
        if margins.path != path { margins.path = path }
        if margins.fillColor != canvas { margins.fillColor = canvas }
    }

    // MARK: Scrolling

    private func move(_ scroll: Frame.Scroll, sliding: Region?) {
        let region = Region(scroll)
        let height = region.bottom - region.top
        guard region.top >= 0, region.bottom <= rows.count, scroll.rows != 0, abs(scroll.rows) < height,
            region.left >= 0, region.left < region.right, region.right <= look?.columns ?? 0
        else { return }
        cut(region)
        let columns = region.left..<region.right
        func inside(_ tile: RowTile) -> Bool {
            columns.contains(tile.columns.lowerBound) && tile.columns.upperBound <= columns.upperBound
        }
        let old = (region.top..<region.bottom).map { rows[$0].filter(inside) }
        let slides = sliding == region
        if slides { beginSlide(region, old) }

        var leaving: [(place: Int, tile: RowTile)] = []
        if slides {
            leaving = (slider?.leaving ?? []).map { ($0.place - scroll.rows, $0.tile) }
        }
        for place in 0..<height {
            let source = place + scroll.rows
            let tiles: [RowTile]
            if (0..<height).contains(source) {
                tiles = old[source]
            } else {
                // The rows that scrolled out: reused at the other end, or
                // left to slide away while new ones come in.
                let out = source - (scroll.rows > 0 ? height : -height)
                if slides, let layer = slider?.layer {
                    leaving += old[out].map { (out - scroll.rows, $0) }
                    tiles = old[out].map {
                        let fresh = tile($0.columns)
                        layer.addSublayer(fresh)
                        return fresh
                    }
                } else {
                    tiles = old[out]
                }
            }
            let row = region.top + place
            rows[row] = (rows[row].filter { !inside($0) } + tiles).sorted {
                $0.columns.lowerBound < $1.columns.lowerBound
            }
        }
        guard slides, let look else { return }
        for (place, tile) in leaving {
            if place < -height || place >= 2 * height {
                tile.removeFromSuperlayer()
            } else {
                tile.position.y = CGFloat(place) * look.geometry.cell.height
            }
        }
        slider?.leaving = leaving.filter { $0.place >= -height && $0.place < 2 * height }
    }

    /// Splits the region's rows at its sides, alike in every row, so its
    /// tiles can move without the windows beside it.
    private func cut(_ region: Region) {
        let lines = region.top..<region.bottom
        var cuts = Set(lines.flatMap { rows[$0].map(\.columns.lowerBound) })
        cuts.formUnion([region.left, region.right])
        // Splits come and go. Forget their old places rather than keep
        // cutting the rows smaller.
        if cuts.count > 8 { cuts = [region.left, region.right] }
        let width = look?.columns ?? 0
        let starts = cuts.union([0]).filter { $0 < width }.sorted()
        let wanted = zip(starts, starts.dropFirst() + [width]).map { $0..<$1 }
        for row in lines where rows[row].map(\.columns) != wanted {
            for tile in rows[row] { tile.removeFromSuperlayer() }
            rows[row] = wanted.map(tile)
        }
    }

    private func beginSlide(_ region: Region, _ tiles: [[RowTile]]) {
        guard let look, offsets.count >= region.bottom, offsets[region.top] == offsets[region.bottom - 1] else {
            return
        }
        if slider == nil {
            let layer = StillLayer()
            layer.masksToBounds = true
            var frame = look.geometry.rect(row: region.top, column: region.left, width: region.right - region.left)
            frame.size.height *= CGFloat(region.bottom - region.top)
            layer.frame = frame.offsetBy(dx: 0, dy: offsets[region.top])
            root.addSublayer(layer)
            slider = (region, layer, [])
        }
        guard let layer = slider?.layer else { return }
        for tile in tiles.joined() where tile.superlayer !== layer {
            tile.position.x -= layer.frame.minX
            tile.position.y -= layer.frame.minY
            layer.addSublayer(tile)
        }
    }

    /// Draws the sliding rows `offset` rows below their places.
    func slide(to offset: Double) {
        guard let slider, let look else { return }
        // No further than there are rows to fill the gap.
        let above = -(slider.leaving.map(\.place).min() ?? 0)
        let below = (slider.leaving.map(\.place).max() ?? -1) - (slider.region.bottom - slider.region.top) + 1
        let rows = min(Double(max(0, above)), max(-Double(max(0, below)), offset))
        let scale = look.geometry.scale
        let shift = (CGFloat(rows) * look.geometry.cell.height * scale).rounded() / scale
        slider.layer.sublayerTransform = CATransform3DMakeTranslation(0, shift, 0)
    }

    func endSlide() {
        guard let slider else { return }
        self.slider = nil
        for (_, tile) in slider.leaving { tile.removeFromSuperlayer() }
        for tile in rows.joined() where tile.superlayer === slider.layer {
            tile.position.x += slider.layer.frame.minX
            tile.position.y += slider.layer.frame.minY
            root.addSublayer(tile)
        }
        slider.layer.removeFromSuperlayer()
    }

    var isSliding: Bool { slider != nil }

    // MARK: Cursor

    /// Redraws the cursor and its effects over `area`; null hides them.
    func showCursor(in area: CGRect) {
        guard let look, !root.isHidden, !area.isNull, !area.isEmpty else {
            cursor.isHidden = true
            return
        }
        let scale = look.geometry.scale
        let minX = (area.minX * scale).rounded(.down) / scale
        let minY = (area.minY * scale).rounded(.down) / scale
        let frame = CGRect(
            x: minX, y: minY, width: (area.maxX * scale).rounded(.up) / scale - minX,
            height: (area.maxY * scale).rounded(.up) / scale - minY)
        cursor.isHidden = false
        cursor.contentsScale = scale
        if cursor.frame != frame { cursor.frame = frame }
        cursor.setNeedsDisplay()
    }
}
