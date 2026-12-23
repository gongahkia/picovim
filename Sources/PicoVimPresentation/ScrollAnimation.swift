import Foundation
import PicoVimCore

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// Smooth scrolling for one region of the grid: after Neovim scrolls it by
/// some rows, the new content starts where the old was and eases into place.
package struct ScrollAnimation: Sendable, Equatable {
    package static let duration = 0.15

    /// The region scrolled, and by how many rows (positive: content moved up).
    package let scroll: Frame.Scroll
    package let start: TimeInterval
    /// How many rows from its place the content starts.
    package let distance: Double

    /// `remaining` is how far a scroll of the same region still had to go,
    /// so a held key glides rather than jumps.
    package init(_ scroll: Frame.Scroll, at start: TimeInterval, remaining: Double = 0) {
        self.scroll = scroll
        self.start = start
        distance = Double(scroll.rows) + remaining
    }

    /// The scrolls in `frame` to animate after the one numbered `seen`: the
    /// last of them, when it covers at least three rows and moves fewer rows
    /// than it has.
    package static func latest(in frame: Frame, after seen: Int) -> Frame.Scroll? {
        latest(of: frame.scrolls.filter { $0.sequence > seen && $0.sequence <= frame.sequence })
    }

    package static func latest(of scrolls: [Frame.Scroll]) -> Frame.Scroll? {
        guard let scroll = scrolls.last,
            scroll.bottom - scroll.top >= 3, abs(scroll.rows) < scroll.bottom - scroll.top
        else { return nil }
        return scroll
    }

    /// How far the region's content is drawn from its final place, in rows:
    /// `distance` at the start, easing out to 0.
    package func offset(at time: TimeInterval) -> Double {
        let progress = min(1, max(0, (time - start) / Self.duration))
        let remaining = 1 - progress
        // Ease out (cubic): quick at first, settling gently.
        return distance * remaining * remaining * remaining
    }

    package func finished(at time: TimeInterval) -> Bool { time - start >= Self.duration }
}
