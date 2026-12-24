import AppKit
import PicoVimPresentation

/// Text being composed, such as the accent waiting after ⌥E, over the
/// cursor's cell. A view of its own, so the grid under it draws as usual.
@MainActor
final class CompositionView: NSView {
    private var text = NSAttributedString()
    private var caret: Int?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// `caret` is where the next text goes, or nil while part is selected.
    func show(_ text: NSAttributedString, caret: Int?, in frame: CGRect) {
        self.text = text
        self.caret = caret
        self.frame = frame
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        // A lone accent is a few pixels: the tint says something is pending.
        NSColor.controlAccentColor.withAlphaComponent(0.45).setFill()
        bounds.fill(using: .sourceOver)
        text.draw(at: CGPoint(x: 0, y: bounds.midY - text.size().height / 2))
        NSColor.controlAccentColor.setFill()
        CGRect(x: 0, y: bounds.maxY - 2, width: bounds.width, height: 2).fill()
        guard let caret else { return }
        let x = CTLineGetOffsetForStringIndex(CTLineCreateWithAttributedString(text), caret, nil)
        NSColor.textColor.setFill()
        CGRect(x: min(x, bounds.maxX - 1), y: 0, width: 1, height: bounds.height).fill()
    }
}
