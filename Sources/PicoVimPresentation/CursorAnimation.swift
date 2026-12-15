import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// How the cursor moves between cells. The motion and trail are PicoVim's own
/// design: four corners ease towards the new cell, and corners on the leading
/// edge arrive sooner than those behind, so long jumps stretch into a short
/// trail that snaps back into the cell.
package struct CursorMotion: Sendable, Equatable {
    /// Seconds for a trailing corner to arrive. Zero disables animation.
    package var duration: Double
    /// 0 keeps the shape rigid. 1 lets leading corners arrive almost at once.
    package var trail: Double

    package init(duration: Double = 0.12, trail: Double = 0.7) {
        self.duration = min(max(duration.isFinite ? duration : 0, 0), 1)
        self.trail = min(max(trail.isFinite ? trail : 0, 0), 1)
    }

    package static let off = CursorMotion(duration: 0, trail: 0)
    package var animates: Bool { duration > 0 }
}

/// Four corners in view points, clockwise from the top left.
package struct CursorQuad: Sendable, Equatable {
    package var corners: [CGPoint]

    package init(_ rect: CGRect) {
        corners = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
        ]
    }

    package init(corners: [CGPoint]) {
        precondition(corners.count == 4)
        self.corners = corners
    }

    package var bounds: CGRect {
        let xs = corners.map(\.x)
        let ys = corners.map(\.y)
        return CGRect(
            x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    #if canImport(CoreGraphics)
        package var path: CGPath {
            let path = CGMutablePath()
            path.addLines(between: corners)
            path.closeSubpath()
            return path
        }
    #endif
}

/// Pure state for one cursor: no timers, no drawing. The view asks for the
/// shape at a time and keeps redrawing until `settled`.
package struct CursorAnimator: Sendable {
    private struct Corner: Sendable {
        var start: CGPoint
        var end: CGPoint
        var duration: Double
    }

    package private(set) var target: CGRect?
    private var corners: [Corner] = []
    private var started: Double = 0

    package init() {}

    /// Moves the target. The first target, a resize or `motion.off` jumps.
    package mutating func move(to rect: CGRect, at time: Double, motion: CursorMotion, jump: Bool = false) {
        defer { target = rect }
        let destination = CursorQuad(rect).corners
        guard let target, motion.animates, !jump, target != rect else {
            corners = destination.map { Corner(start: $0, end: $0, duration: 0) }
            started = time
            return
        }
        // Continue from wherever the cursor is drawn now.
        let current = quad(at: time).corners
        let dx = rect.midX - target.midX
        let dy = rect.midY - target.midY
        let distance = (dx * dx + dy * dy).squareRoot()
        // One cell of typing should feel immediate. Longer jumps take the full time.
        let reach = min(1, Double(distance / max(rect.width, rect.height, 1)) / 3)
        let duration = motion.duration * (0.4 + 0.6 * reach)
        let center = CGPoint(x: target.midX, y: target.midY)
        corners = zip(current, destination).map { start, end in
            var lead = 0.5
            if distance > 0 {
                // Corners on the side the cursor moves towards lead.
                let ox = start.x - center.x
                let oy = start.y - center.y
                let length = max((ox * ox + oy * oy).squareRoot(), 0.0001)
                let alignment = Double((ox * dx + oy * dy) / (length * distance))
                lead = (alignment + 1) / 2
            }
            return Corner(start: start, end: end, duration: duration * (1 - motion.trail * 0.85 * lead))
        }
        started = time
    }

    /// Ease out: fast at first, gentle as it lands.
    package func quad(at time: Double) -> CursorQuad {
        guard !corners.isEmpty else { return CursorQuad(target ?? .zero) }
        let elapsed = max(0, time - started)
        return CursorQuad(
            corners: corners.map { corner in
                guard corner.duration > 0, elapsed < corner.duration else { return corner.end }
                let t = elapsed / corner.duration
                let eased = 1 - pow(1 - t, 3)
                return CGPoint(
                    x: corner.start.x + (corner.end.x - corner.start.x) * eased,
                    y: corner.start.y + (corner.end.y - corner.start.y) * eased)
            })
    }

    package func settled(at time: Double) -> Bool {
        corners.allSatisfy { $0.duration <= 0 || time - started >= $0.duration }
    }
}

/// Neovim's 'guicursor' blink: solid for blinkwait, then on and off.
package struct CursorBlink: Sendable, Equatable {
    package let wait: Double
    package let on: Double
    package let off: Double

    package init(wait: Int, on: Int, off: Int) {
        self.wait = Double(wait) / 1000
        self.on = Double(on) / 1000
        self.off = Double(off) / 1000
    }

    package var enabled: Bool { wait > 0 && on > 0 && off > 0 }

    /// Whether the cursor shows `elapsed` seconds after it last moved, and
    /// how long until that changes.
    package func phase(after elapsed: Double) -> (visible: Bool, next: Double) {
        guard enabled else { return (true, .infinity) }
        if elapsed < wait { return (true, wait - elapsed) }
        let cycle = (elapsed - wait).truncatingRemainder(dividingBy: on + off)
        return cycle < off ? (false, off - cycle) : (true, on + off - cycle)
    }
}
