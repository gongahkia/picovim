import PicoVimCore
import PicoVimPresentation

/// Which rows of the grid a new screen changes. Text, backgrounds and
/// underlines stay within their row, so the other rows can be left as drawn.
enum GridDamage {
    /// The changed rows, or nil when anything may have changed. `covers` are
    /// cells a native bar draws over, which are not drawn at all.
    static func rows(from old: Screen?, to new: Screen, covers: [GridRenderer.Cover]) -> [Int]? {
        guard let old else { return nil }
        let (before, after) = (old.frame, new.frame)
        guard before.width == after.width, before.height == after.height,
            before.highlightRevision == after.highlightRevision, before.guiFont == after.guiFont,
            before.lineSpace == after.lineSpace, placed(before) == placed(after),
            // A blur spreads what is beneath it over several rows.
            before.underlays.isEmpty, after.underlays.isEmpty
        else { return nil }
        return after.rows.indices.filter { row in
            guard before.rows[row] != after.rows[row] else { return false }
            let covered = covers.filter { $0.row == row }
            guard !covered.isEmpty else { return true }
            return after.rows[row].indices.contains { column in
                before.rows[row][column] != after.rows[row][column]
                    && !covered.contains { $0.columns.contains(column) }
            }
        }
    }

    /// Where the grids are, without the lines they show: those follow the
    /// cursor, and only the scrollbars, which are views, use them.
    private static func placed(_ frame: Frame) -> [Frame.GridPlacement] {
        frame.layers.map {
            var layer = $0
            layer.viewport = nil
            return layer
        }
    }
}
