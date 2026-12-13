import Foundation
import PicoVimCore

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// Insert physical space between runs of rows in grid 1. Keep tall splits that
/// cross a neighboring boundary continuous by placing their slack at the bottom.
package struct FileStripLayout: Sendable {
    package struct Header: Sendable {
        package let window: EditorState.Window
        package let rect: CGRect
    }

    package struct Slice: Sendable {
        package let source: CGRect
        package let offset: CGFloat
        package let clear: CGRect?
        package var destination: CGRect { source.offsetBy(dx: 0, dy: offset) }
    }

    package private(set) var headers: [Header] = []
    package private(set) var slices: [Slice] = []
    package private(set) var reserved: CGFloat = 0
    package init() {}

    package init(
        _ projection: WorkspaceProjection, geometry: GridGeometry, viewport: CGSize,
        columns: Int, rows: Int, transient: Bool = false
    ) {
        let windows = projection.active.windows.filter { !$0.floating }
        let state = projection.state
        guard !state.customTabline, !windows.contains(where: \.customBar) else { return }
        let eligible = windows.filter { window in
            guard let index = projection.fileIndex[window.buffer],
                CGFloat(window.width) * geometry.cell.width >= 96
            else { return false }
            let kind = projection.files[index].kind
            return kind.isEmpty || kind == "terminal"
        }
        let starts = Set(eligible.map(\.row)).sorted()
        let height = (25 * geometry.scale).rounded(.up) / geometry.scale
        let total = CGFloat(starts.count) * height
        guard !starts.isEmpty, total <= viewport.height / 3 else { return }
        // A temporary overlay or mismatched layout must not trigger a resize.
        reserved = total
        guard columns == state.columns, rows == state.rows, columns > 0, rows > 0,
            windows.allSatisfy({ window in
                window.column >= 0 && window.row >= 0 && window.width > 0 && window.height > 0
                    && window.width <= columns - window.column && window.height <= rows - window.row
            })
        else { return }

        let overlay = transient || state.popupVisible || projection.active.windows.contains(where: \.floating)
        let boundaries = overlay ? starts.filter { $0 == 0 } : starts
        guard !boundaries.isEmpty else { return }
        func y(_ row: Int) -> CGFloat { geometry.rect(row: row, column: 0).minY }
        func shift(_ row: Int) -> CGFloat { CGFloat(boundaries.prefix { $0 <= row }.count) * height }
        let fullWidth = CGFloat(columns) * geometry.cell.width
        var previous = 0
        func appendRows(until end: Int) {
            if end > previous {
                let source = CGRect(x: geometry.inset, y: y(previous), width: fullWidth, height: y(end) - y(previous))
                slices.append(Slice(source: source, offset: shift(previous), clear: nil))
            }
            previous = end
        }
        for row in boundaries { appendRows(until: row) }
        appendRows(until: rows)

        for window in eligible where boundaries.contains(window.row) {
            var rect = geometry.rect(row: window.row, column: window.column, width: window.width)
            rect.origin.y += shift(window.row) - height
            rect.size.height = height
            headers.append(Header(window: window, rect: rect))
        }
        // Last-drawn slices replace the portions of a full-width band that
        // would otherwise bisect a taller neighbor in a T-shaped layout.
        for window in windows {
            let end = window.row + window.height
            let offset = shift(window.row)
            let extra = shift(end - 1) - offset
            guard extra > 0 else { continue }
            var content = geometry.rect(row: window.row, column: window.column, width: window.width)
            content.size.height = y(end) - y(window.row)
            var clear = content.offsetBy(dx: 0, dy: offset)
            clear.size.height += extra
            slices.append(Slice(source: content, offset: offset, clear: clear))
        }
    }

    package func displayPoint(_ point: CGPoint) -> CGPoint {
        guard let slice = slices.last(where: { $0.source.contains(point) }) else { return point }
        return CGPoint(x: point.x, y: point.y + slice.offset)
    }

    /// The inverse of drawing, including the noninteractive space below a
    /// spanning split. Crossing a strip during a drag clamps to its nearest row.
    package func gridPoint(_ point: CGPoint, dragging: Bool) -> CGPoint? {
        guard !slices.isEmpty else { return point }
        for slice in slices.reversed() {
            if slice.destination.contains(point) {
                return CGPoint(x: point.x, y: point.y - slice.offset)
            }
            if slice.clear?.contains(point) == true {
                return dragging ? CGPoint(x: point.x, y: slice.source.maxY.nextDown) : nil
            }
        }
        guard dragging else { return nil }
        let bands = slices.prefix { $0.clear == nil }
        guard
            let nearest = bands.min(by: {
                distance(point.y, to: $0.destination) < distance(point.y, to: $1.destination)
            })
        else { return point }
        return CGPoint(
            x: point.x, y: min(nearest.source.maxY.nextDown, max(nearest.source.minY, point.y - nearest.offset)))
    }

    private func distance(_ y: CGFloat, to rect: CGRect) -> CGFloat {
        max(rect.minY - y, y - rect.maxY, 0)
    }
}
