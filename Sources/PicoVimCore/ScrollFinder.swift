/// Neovim repaints a window instead of reporting `grid_scroll` when its
/// options or highlights ask for it. This finds such a scroll by comparing
/// what two screens say.
package enum ScrollFinder {
    /// A window's place on the grid.
    package struct Area: Equatable, Sendable {
        package let top: Int
        package let bottom: Int
        package let left: Int
        package let right: Int

        package init(top: Int, bottom: Int, left: Int, right: Int) {
            self.top = top
            self.bottom = bottom
            self.left = left
            self.right = right
        }
    }

    /// The scroll that best explains how `area` went from `old` to `new`, or
    /// nil when most of its text did not move together.
    package static func scroll(from old: Frame, to new: Frame, in area: Area) -> Frame.Scroll? {
        guard old.width == new.width, old.height == new.height, area.top >= 0, area.bottom <= new.height,
            area.left >= 0, area.left < area.right, area.right <= new.width, area.bottom - area.top >= 4
        else { return nil }
        let rows = area.top..<area.bottom
        let columns = area.left..<area.right
        let changed = rows.filter { old.rows[$0] != new.rows[$0] && old.rows[$0][columns] != new.rows[$0][columns] }
        // A scroll changes nearly every row; an edit rarely does.
        guard changed.count * 2 > rows.count else { return nil }

        // Rows by their text. Text that repeats cannot tell where it went.
        var places: [String: Int?] = [:]
        for row in rows {
            guard let text = text(old.rows[row][columns]) else { continue }
            places[text] = places[text] == nil ? .some(row) : .some(nil)
        }
        var votes: [Int: [Int]] = [:]
        for row in rows {
            guard let text = text(new.rows[row][columns]), let place = places[text], let source = place else {
                continue
            }
            votes[source - row, default: []].append(row)
        }
        let still = votes.removeValue(forKey: 0)?.count ?? 0
        guard let best = votes.max(by: { $0.value.count < $1.value.count }), best.value.count >= 3,
            best.value.count > still, let first = best.value.min(), let last = best.value.max()
        else { return nil }
        let top = min(first, first + best.key)
        let bottom = max(last, last + best.key) + 1
        guard abs(best.key) < bottom - top else { return nil }
        return Frame.Scroll(
            sequence: new.sequence, top: top, bottom: bottom, left: area.left, right: area.right, rows: best.key)
    }

    /// A row's text without its line number and indentation; nil when that
    /// leaves too little to recognise it by.
    private static func text(_ cells: ArraySlice<Frame.Cell>) -> String? {
        let text = cells.drop { cell in
            guard let byte = cell.text.utf8.first else { return false }
            return byte == 32 || (48...57).contains(byte)
        }.map(\.text).joined()
        return text.contains { $0 != " " } ? text : nil
    }
}
