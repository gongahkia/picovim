import AppKit
import PicoVimCore

/// The shape of a whole buffer beside a window's scrollbar: each line a
/// faint bar from its indent to its end, the part in view as a band, the
/// cursor's line as a stroke. Click or drag to scroll the window.
@MainActor
final class MinimapView: NSView {
    private(set) var state: MinimapWindow?
    private var shape: MinimapShape?
    private var color = NSColor.textColor
    var scrollTo: (Int) -> Void = { _ in }

    override var isFlipped: Bool { true }

    func show(_ state: MinimapWindow, shape: MinimapShape?, color: NSColor) {
        guard state != self.state || shape != self.shape || color != self.color else { return }
        self.state = state
        self.shape = shape
        self.color = color
        setAccessibilityRole(.scrollBar)
        setAccessibilityLabel("Minimap, lines \(state.top) to \(state.bottom) of \(state.lines)")
        needsDisplay = true
    }

    /// Points per buffer line: two, or less so a long file fits.
    var lineHeight: CGFloat {
        guard let state else { return 2 }
        return min(2, bounds.height / CGFloat(max(state.lines, 1)))
    }

    /// The buffer line drawn at `y`.
    func line(at y: CGFloat) -> Int {
        guard let state else { return 1 }
        return min(max(Int(y / lineHeight) + 1, 1), state.lines)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let state else { return }
        let height = lineHeight
        let column = bounds.width / 80
        if let shape, !shape.indents.isEmpty {
            color.withAlphaComponent(0.35).setFill()
            let step = height * CGFloat(shape.every)
            for index in shape.indents.indices {
                let length = min(shape.lengths[index], 80)
                let indent = min(shape.indents[index], length)
                guard length > indent else { continue }
                NSRect(
                    x: CGFloat(indent) * column, y: CGFloat(index) * step, width: CGFloat(length - indent) * column,
                    height: max(step * 0.7, 0.5)
                ).fill()
            }
        }
        let band = NSRect(
            x: 0, y: CGFloat(state.top - 1) * height, width: bounds.width,
            height: max(CGFloat(state.bottom - state.top + 1) * height, 3))
        color.withAlphaComponent(0.1).setFill()
        band.fill()
        color.withAlphaComponent(0.25).setStroke()
        NSBezierPath(rect: band.insetBy(dx: 0.5, dy: 0.5)).stroke()
        color.withAlphaComponent(0.7).setFill()
        NSRect(x: 0, y: CGFloat(state.cursor - 1) * height, width: bounds.width, height: max(height, 1)).fill()
    }

    override func mouseDown(with event: NSEvent) { scroll(event) }
    override func mouseDragged(with event: NSEvent) { scroll(event) }

    /// Centres the window on the line under the pointer.
    private func scroll(_ event: NSEvent) {
        guard let state else { return }
        let target = line(at: convert(event.locationInWindow, from: nil).y)
        let visible = state.bottom - state.top + 1
        scrollTo(max(1, min(target - visible / 2, state.lines - visible + 1)))
    }
}
