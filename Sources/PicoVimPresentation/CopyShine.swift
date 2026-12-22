import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// A band of light that sweeps once across text just copied, over a faint
/// glow that fades. PicoVim's own take on Rex's "shine" on copy.
package struct CopyShine: Sendable {
    package static let lifetime = 0.55
    /// How far the band leans from upright, in radians.
    package static let lean = 0.35

    /// The copied text's rows, in view coordinates.
    package let rects: [CGRect]
    package let bounds: CGRect
    private let born: TimeInterval

    package init?(_ rects: [CGRect], at now: TimeInterval) {
        guard let first = rects.first else { return nil }
        self.rects = rects
        bounds = rects.dropFirst().reduce(first) { $0.union($1) }
        born = now
    }

    package func alive(at now: TimeInterval) -> Bool { now - born < Self.lifetime }

    private func progress(_ now: TimeInterval) -> Double { min(1, max(0, (now - born) / Self.lifetime)) }

    /// The glow's opacity under the band.
    package func glow(at now: TimeInterval) -> Double { 0.16 * (1 - progress(now)) }

    /// The band's two edges: the lines through these points, square to the
    /// line between them. It starts before the text and ends past it.
    package func band(at now: TimeInterval) -> (start: CGPoint, end: CGPoint) {
        let t = progress(now)
        let eased = t * t * (3 - 2 * t)
        let axis = CGVector(dx: cos(Self.lean), dy: sin(Self.lean))
        let half = min(110, max(28, bounds.width * 0.2))
        // The text's extent along the axis, from its top left corner.
        let length = bounds.width * axis.dx + bounds.height * axis.dy
        let center = -half + (length + 2 * half) * eased
        func point(_ along: CGFloat) -> CGPoint {
            CGPoint(x: bounds.minX + along * axis.dx, y: bounds.minY + along * axis.dy)
        }
        return (point(center - half), point(center + half))
    }
}
