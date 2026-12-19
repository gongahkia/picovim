import Foundation
import PicoVimCore

/// Window animations under multigrid: when the layout changes (a split opens,
/// closes or is resized), each split window that stays slides and stretches
/// from where it was to where it now is, as Neovide animates windows.
package struct WindowMotion: Sendable, Equatable {
    package static let duration = 0.18

    /// A window's place in cells. Fractional while it moves.
    package struct Box: Sendable, Equatable {
        package var row: Double
        package var column: Double
        package var width: Double
        package var height: Double

        package init(row: Double, column: Double, width: Double, height: Double) {
            self.row = row
            self.column = column
            self.width = width
            self.height = height
        }

        package init(_ layer: Frame.GridPlacement) {
            self.init(
                row: Double(layer.row), column: Double(layer.column), width: Double(layer.width),
                height: Double(layer.height))
        }

        func toward(_ other: Box, by amount: Double) -> Box {
            func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * amount }
            return Box(
                row: mix(row, other.row), column: mix(column, other.column), width: mix(width, other.width),
                height: mix(height, other.height))
        }
    }

    package struct Move: Sendable, Equatable {
        package let grid: Int
        package let from: Box
        package let to: Box
    }

    package let moves: [Move]
    package let start: TimeInterval

    /// The animation for a change of layout from `old` to `new`, or nil when
    /// no split window that is in both moved. A window still moving in
    /// `current` starts from where it is now, so changes in quick succession
    /// carry on smoothly instead of jumping.
    package static func between(
        _ old: [Frame.GridPlacement], _ new: [Frame.GridPlacement], current: WindowMotion?, at time: TimeInterval
    ) -> WindowMotion? {
        func boxes(_ layers: [Frame.GridPlacement]) -> [Int: Box] {
            Dictionary(layers.filter(\.split).map { ($0.grid, Box($0)) }) { first, _ in first }
        }
        return between(boxes(old), boxes(new), current: current, at: time)
    }

    /// The same for boxes in any unit, such as points on screen where file
    /// strips push windows down: each grid's box before and after.
    package static func between(
        _ old: [Int: Box], _ new: [Int: Box], current: WindowMotion?, at time: TimeInterval
    ) -> WindowMotion? {
        guard new.contains(where: { grid, box in old[grid].map { $0 != box } ?? false }) else { return nil }
        let moves = new.sorted { $0.key < $1.key }.compactMap { grid, target -> Move? in
            guard let was = old[grid] else { return nil }
            let from = current?.box(of: grid, at: time) ?? was
            return from == target ? nil : Move(grid: grid, from: from, to: target)
        }
        return moves.isEmpty ? nil : WindowMotion(moves: moves, start: time)
    }

    private func progress(at time: TimeInterval) -> Double {
        let linear = min(1, max(0, (time - start) / Self.duration))
        let remaining = 1 - linear
        // Ease out (cubic), as smooth scrolling.
        return 1 - remaining * remaining * remaining
    }

    /// Where a moving window is drawn at `time`; nil for one not moving.
    package func box(of grid: Int, at time: TimeInterval) -> Box? {
        guard let move = moves.first(where: { $0.grid == grid }) else { return nil }
        return move.from.toward(move.to, by: progress(at: time))
    }

    package func finished(at time: TimeInterval) -> Bool { time - start >= Self.duration }
}
