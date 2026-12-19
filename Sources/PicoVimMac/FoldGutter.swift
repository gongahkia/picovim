import AppKit
import PicoVimCore

/// Disclosure triangles over one window's fold column. Neovim reserves the
/// column and draws its own marks there in the background's colour; this
/// view draws a chevron where a fold starts. Clicking toggles the
/// fold; Option-click toggles the folds inside it too.
@MainActor
final class FoldGutter: NSView {
    /// The fold's buffer line, and whether Option was held.
    var toggle: (_ line: Int, _ recursive: Bool) -> Void = { _, _ in }
    private(set) var state: FoldWindow?
    /// Each shown row's frame in this view.
    private var rows: [CGRect] = []
    private var hovering = false

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Folds")
        addTrackingArea(
            NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ state: FoldWindow, rows: [CGRect]) {
        guard state != self.state || rows != self.rows else { return }
        self.state = state
        self.rows = rows
        setAccessibilityValue(
            state.folds.map { "line \($0.line) \($0.closed ? "folded" : "open")" }.joined(separator: ", "))
        needsDisplay = true
    }

    private func fold(at point: CGPoint) -> FoldWindow.Fold? {
        guard let state else { return nil }
        return state.folds.first { fold in
            let index = fold.row - state.row
            return rows.indices.contains(index) && rows[index].minY <= point.y && point.y < rows[index].maxY
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let state else { return }
        for fold in state.folds {
            let index = fold.row - state.row
            guard rows.indices.contains(index) else { continue }
            let rect = rows[index]
            let symbol = fold.closed ? "chevron.right" : "chevron.down"
            // From the row's height: a cell is too narrow to size a legible chevron.
            let size = max(7, min(rect.height * 0.5, rect.width * 1.25))
            let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
            guard
                let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(configuration)
            else { continue }
            // Open folds are dimmer until the pointer is over the gutter.
            let tint: NSColor =
                fold.closed || hovering ? .labelColor : .secondaryLabelColor
            let tinted = NSImage(size: image.size, flipped: false) { bounds in
                image.draw(in: bounds)
                tint.set()
                bounds.fill(using: .sourceAtop)
                return true
            }
            let origin = CGPoint(
                x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2)
            tinted.draw(in: CGRect(origin: origin, size: image.size))
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return fold(at: local) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        guard let fold = fold(at: convert(event.locationInWindow, from: nil)) else { return }
        toggle(fold.line, event.modifierFlags.contains(.option))
    }

    override func resetCursorRects() {
        guard let state else { return }
        for fold in state.folds {
            let index = fold.row - state.row
            if rows.indices.contains(index) { addCursorRect(rows[index], cursor: .pointingHand) }
        }
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }
}
