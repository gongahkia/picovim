import Foundation

/// Only the visible slice needs native controls. Scrolling away from the
/// selection is intentional until focus or the available width changes.
package struct TabViewport {
    package private(set) var visible = 0..<0
    package private(set) var width: CGFloat = 0
    package private(set) var overflow = false
    private var count = 0
    private var selected: Int?
    package init() {}

    package mutating func update(count: Int, selected: Int?, available: CGFloat) {
        let available = available.isFinite ? min(65536, max(0, available)) : 0
        let count = max(0, count)
        let slots = max(1, Int(available / 112))
        overflow = count > slots && available >= 84
        let body = max(0, available - (overflow ? 44 : 0))
        let capacity = min(count, max(1, Int(body / 112)))
        width = min(180, body / CGFloat(max(1, capacity)))
        var start = min(visible.lowerBound, count - capacity)
        if let selected, (0..<count).contains(selected), selected != self.selected || capacity != visible.count {
            start = min(max(start, selected - capacity + 1), selected)
        }
        self.selected = selected
        self.count = count
        visible = start..<(start + capacity)
    }

    package mutating func scroll(_ offset: Int) {
        let distance = min(count - visible.upperBound, max(-visible.lowerBound, offset))
        visible = (visible.lowerBound + distance)..<(visible.upperBound + distance)
    }

    package var canScrollLeft: Bool { visible.lowerBound > 0 }
    package var canScrollRight: Bool { visible.upperBound < count }
}
