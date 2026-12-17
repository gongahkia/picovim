import AppKit
import PicoVimCore

/// A thin scrollbar over a window's right edge: the visible part as a thumb,
/// Git hunks, search matches and diagnostics as marks in three lanes, and the
/// cursor line. Dragging or clicking scrolls through Neovim.
@MainActor
final class ScrollMarkers: NSView {
    static let width: CGFloat = 10
    var scrollTo: (Int) -> Void = { _ in }
    /// A click on a Git mark: the buffer lines the mark covers and its rect.
    var hunkClicked: ((_ lines: ClosedRange<Int>, _ rect: CGRect) -> Void)?
    private(set) var state: ScrollWindow?
    private var hovering = false
    private var dragging = false
    /// Where in the thumb the drag started, so it does not jump to centre.
    private var grab: Double = 0

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.scrollBar)
        setAccessibilityOrientation(.vertical)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func show(_ state: ScrollWindow) {
        guard state != self.state else { return }
        self.state = state
        setAccessibilityValue(state.visible.lowerBound)
        setAccessibilityLabel("Lines \(state.top) to \(state.bottom) of \(state.lines)")
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    private var scrollable: Bool {
        guard let state else { return false }
        return state.top > 1 || state.bottom < state.lines
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let state else { return }
        let height = bounds.height
        if hovering || dragging {
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            bounds.fill()
        }
        if scrollable {
            let thumb = CGRect(
                x: 1, y: height * state.visible.lowerBound, width: bounds.width - 2,
                height: max(6, height * (state.visible.upperBound - state.visible.lowerBound)))
            NSColor.labelColor.withAlphaComponent(hovering || dragging ? 0.28 : 0.14).setFill()
            NSBezierPath(roundedRect: thumb, xRadius: 2, yRadius: 2).fill()
        }
        func lane(_ values: [UInt8], x: CGFloat, width: CGFloat, color: (UInt8) -> NSColor?) {
            guard !values.isEmpty else { return }
            let step = height / CGFloat(values.count)
            for (index, value) in values.enumerated() where value != 0 {
                guard let color = color(value) else { continue }
                color.setFill()
                CGRect(x: x, y: CGFloat(index) * step, width: width, height: max(2, step)).fill()
            }
        }
        lane(state.git, x: 0, width: 2) { value in
            switch value {
            case 1: .systemGreen
            case 2: .systemOrange
            case 3: .systemRed
            default: nil
            }
        }
        lane(state.search, x: 3, width: 3) { _ in NSColor.systemYellow.withAlphaComponent(0.9) }
        lane(state.diagnostics, x: 6, width: 4) { value in
            switch value {
            case 1: .systemRed
            case 2: .systemOrange
            case 3: .systemBlue
            case 4: .systemGray
            default: nil
            }
        }
        // The cursor line, across the whole bar.
        let cursor = (CGFloat(state.cursor) - 0.5) / CGFloat(state.lines) * height
        NSColor.labelColor.withAlphaComponent(0.6).setFill()
        CGRect(x: 0, y: min(max(0, cursor - 1), height - 2), width: bounds.width, height: 2).fill()
    }

    /// The Git mark under a point in the left half of the bar, if any: the
    /// lines its bin covers and where it is drawn.
    func gitMark(at point: CGPoint) -> (lines: ClosedRange<Int>, rect: CGRect)? {
        guard let state, !state.git.isEmpty, point.x <= bounds.width / 2, bounds.height > 0 else { return nil }
        let bins = state.git.count
        let bin = min(bins - 1, max(0, Int(point.y / bounds.height * CGFloat(bins))))
        guard state.git[bin] != 0 else { return nil }
        // Line n falls in bin (n - 1) * bins / lines, as the observer bins them.
        let lines = max(1, state.lines)
        let first = min(lines, (bin * lines + bins - 1) / bins + 1)
        let last = min(lines, max(first, ((bin + 1) * lines + bins - 1) / bins))
        let step = bounds.height / CGFloat(bins)
        return (
            first...min(last, lines), CGRect(x: 0, y: CGFloat(bin) * step, width: bounds.width, height: max(2, step))
        )
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let hunkClicked, let mark = gitMark(at: point) { return hunkClicked(mark.lines, mark.rect) }
        guard let state, scrollable else { return }
        let fraction = Double(point.y / max(1, bounds.height))
        dragging = true
        if state.visible.contains(fraction) {
            grab = fraction - (state.visible.lowerBound + state.visible.upperBound) / 2
        } else {
            // A click on the track centres the view there.
            grab = 0
            scrollTo(state.topLine(at: fraction))
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let state, dragging else { return }
        let fraction = Double(convert(event.locationInWindow, from: nil).y / max(1, bounds.height)) - grab
        scrollTo(state.topLine(at: fraction))
    }

    override func mouseUp(with event: NSEvent) {
        dragging = false
        needsDisplay = true
    }

    // The thumb steps through the buffer by window heights for VoiceOver.
    override func accessibilityPerformIncrement() -> Bool {
        guard let state else { return false }
        scrollTo(min(state.lines, state.bottom + 1))
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        guard let state else { return false }
        scrollTo(max(1, state.top - (state.bottom - state.top + 1)))
        return true
    }
}
