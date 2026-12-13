import Foundation
import PicoVimCore

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

package struct GridSize: Sendable, Equatable {
    package let columns: Int
    package let rows: Int

    package init(columns: Int, rows: Int) {
        // Small requests are clamped by Neovim. Its actual redraw may be larger
        // still, for example when a configuration reserves several status lines.
        self.columns = min(Frame.maxAxis, max(12, columns))
        self.rows = min(Frame.maxAxis, Frame.maxCells / self.columns, max(3, rows))
    }
}

/// Points, measured from the top left. All cell edges land on backing pixels.
package struct GridGeometry: Sendable, Equatable {
    package let scale: CGFloat
    package let inset: CGFloat
    package let cell: CGSize
    package let baseline: CGFloat
    package var pixel: CGFloat { 1 / scale }

    package init(
        advance: CGFloat, ascent: CGFloat, descent: CGFloat, leading: CGFloat,
        scale: CGFloat, lineSpace: Int = 0, inset: CGFloat = 4
    ) {
        let scale = scale.isFinite ? min(max(1, scale), 8) : 1
        func aligned(_ value: CGFloat) -> CGFloat {
            guard value.isFinite else { return 0 }
            return (min(max(value, 0), 4096) * scale).rounded(.up) / scale
        }
        let top = max(1 / scale, aligned(ascent))
        let bottom = aligned(descent)
        let spacing = aligned(leading + CGFloat(lineSpace))
        self.scale = scale
        self.inset = aligned(inset)
        cell = CGSize(width: max(1 / scale, aligned(advance)), height: top + bottom + spacing)
        baseline = top + (spacing * scale / 2).rounded(.down) / scale
    }

    package func viewport(for size: GridSize) -> CGSize {
        CGSize(
            width: CGFloat(size.columns) * cell.width + 2 * inset, height: CGFloat(size.rows) * cell.height + 2 * inset)
    }

    package func grid(for viewport: CGSize) -> GridSize {
        func count(_ dimension: CGFloat, by step: CGFloat) -> Int {
            guard dimension.isFinite, dimension > 0 else { return 0 }
            let cells = (dimension - inset * 2) / step
            // Account for round-off on fractional scales before taking the floor.
            return Int(max(0, min(cells + 1e-9, CGFloat(Frame.maxAxis))))
        }
        return GridSize(columns: count(viewport.width, by: cell.width), rows: count(viewport.height, by: cell.height))
    }

    package func rect(row: Int, column: Int, width: Int = 1) -> CGRect {
        CGRect(
            x: inset + cell.width * CGFloat(column), y: inset + cell.height * CGFloat(row),
            width: cell.width * CGFloat(width), height: cell.height)
    }

    package func cursorRect(_ cursor: Screen.Cursor) -> CGRect {
        var box = rect(row: cursor.row, column: cursor.column, width: cursor.width)
        func thickness(_ size: CGFloat) -> CGFloat {
            max(1, (size * scale * CGFloat(min(100, cursor.style.percentage)) / 100).rounded()) / scale
        }
        switch cursor.style.shape {
        case .block: break
        case .vertical: box.size.width = thickness(cell.width)
        case .horizontal:
            let height = thickness(cell.height)
            box.origin.y = box.maxY - height
            box.size.height = height
        }
        return box
    }
}
