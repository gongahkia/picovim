import AppKit
import PicoVimCore

/// A sticky header over the top rows of a split: the definitions its top
/// line sits inside, outermost first, in the editor's font. Clicking a line
/// jumps to it.
final class ScopeHeader: NSView {
    private(set) var state: ScopeWindow?
    private var font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private var cell = CGSize(width: 7, height: 16)
    private var foreground = NSColor.textColor
    private var background = NSColor.textBackgroundColor
    var jump: (Int) -> Void = { _ in }

    override var isFlipped: Bool { true }

    func show(_ state: ScopeWindow, font: NSFont, cell: CGSize, foreground: NSColor, background: NSColor) {
        guard
            state != self.state || font != self.font || cell != self.cell || foreground != self.foreground
                || background != self.background
        else { return }
        self.state = state
        self.font = font
        self.cell = cell
        self.foreground = foreground
        self.background = background
        setAccessibilityRole(.list)
        setAccessibilityLabel(
            "Enclosing scopes: "
                + state.lines.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: ", "))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let state else { return }
        // A little of the text colour in the background sets the header apart.
        (background.blended(withFraction: 0.08, of: foreground) ?? background).setFill()
        bounds.fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: foreground]
        let baseline = (cell.height - font.ascender + font.descender) / 2
        for (index, line) in state.lines.enumerated() {
            let text = NSAttributedString(
                string: line.text.replacingOccurrences(of: "\t", with: "    "), attributes: attributes)
            NSGraphicsContext.saveGraphicsState()
            NSRect(x: 0, y: CGFloat(index) * cell.height, width: bounds.width, height: cell.height).clip()
            text.draw(at: CGPoint(x: 0, y: CGFloat(index) * cell.height + baseline))
            NSGraphicsContext.restoreGraphicsState()
        }
        foreground.withAlphaComponent(0.25).setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard let state else { return }
        let point = convert(event.locationInWindow, from: nil)
        let index = Int(point.y / cell.height)
        guard state.lines.indices.contains(index) else { return }
        jump(state.lines[index].line)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    /// Which line a click at `y` in this view goes to, for tests.
    func line(at y: CGFloat) -> Int? {
        guard let state else { return nil }
        let index = Int(y / cell.height)
        return state.lines.indices.contains(index) ? state.lines[index].line : nil
    }
}
