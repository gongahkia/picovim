import Foundation
import PicoVimCore

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

extension GridGeometry {
    /// Use the displayed grid, which can lag the viewport during live resize.
    package func mouse(
        _ action: MouseInput.Action, at point: CGPoint, columns: Int, rows: Int, modifiers: KeyModifiers = []
    ) -> MouseInput? {
        guard point.x.isFinite, point.y.isFinite, (1...Frame.maxAxis).contains(columns),
            (1...Frame.maxAxis).contains(rows)
        else { return nil }
        let x = (point.x - inset) / cell.width
        let y = (point.y - inset) / cell.height
        switch action {
        case .press, .wheel:
            guard x >= 0, y >= 0, x < CGFloat(columns), y < CGFloat(rows) else { return nil }
        case .drag, .release: break
        }
        return MouseInput(
            action: action, modifiers: modifiers.notation, row: Int(min(max(0, y), CGFloat(rows - 1))),
            column: Int(min(max(0, x), CGFloat(columns - 1))))
    }
}

package struct ScrollAccumulator {
    private var remainder = CGPoint.zero
    package init() {}

    /// AppKit has already applied natural scrolling. Preserve fractional
    /// movement through the momentum phase, but never replay an unbounded burst.
    package mutating func steps(
        x: CGFloat, y: CGFloat, precise: Bool, cell: CGSize, began: Bool = false
    ) -> [MouseInput.Direction] {
        if began || !precise { remainder = .zero }
        guard x.isFinite, y.isFinite, cell.width > 0, cell.height > 0 else { return [] }
        func ticks(_ delta: CGFloat, by distance: CGFloat, pending: inout CGFloat) -> Int {
            let total = precise ? pending + delta / distance : delta.rounded(.awayFromZero)
            let whole = min(12, max(-12, total.rounded(.towardZero)))
            pending = (total - total.rounded(.towardZero))
            return Int(whole)
        }
        // One default Neovim wheel step scrolls three lines or six columns.
        // Non-default 'mousescroll' remains Neovim's sensitivity control.
        let vertical = ticks(y, by: 3 * cell.height, pending: &remainder.y)
        let horizontal = ticks(x, by: 6 * cell.width, pending: &remainder.x)
        return Array(repeating: vertical > 0 ? .up : .down, count: abs(vertical))
            + Array(repeating: horizontal > 0 ? .left : .right, count: abs(horizontal))
    }
}
