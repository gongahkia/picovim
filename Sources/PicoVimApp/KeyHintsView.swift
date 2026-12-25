import AppKit
import PicoVimCore

/// which-key's popup drawn natively at the bottom of the window: the keys
/// typed so far, then every key that can follow, in columns. It never takes
/// the keyboard, so which-key keeps reading keys; clicking an entry sends
/// its keys as if typed.
@MainActor
final class KeyHintsView: NSView {
    /// Sends keys, in key notation, to Neovim.
    var choose: (String) -> Void = { _ in }

    private let background = popoverBackground()
    /// Above the blurred background, which as a subview would cover what
    /// this view draws itself.
    private let canvas = Canvas()
    private var hints = KeyHints(prefix: "", mode: "", items: [])
    private var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    /// Each entry's frame, in the order of `hints.items`.
    private var cells: [CGRect] = []
    private var hovered: Int?
    private static let inset = CGSize(width: 14, height: 10)
    private static let header: CGFloat = 22
    private static let spacing: CGFloat = 24

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        shadowed(self)
        addSubview(background)
        canvas.draws = { [weak self] in self?.drawEntries() }
        addSubview(canvas)
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self
            ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ hints: KeyHints, font: NSFont) {
        // which-key repeats its list after a scroll, which must not undo it.
        if hints.scroll != 0 {
            first = max(0, first + hints.scroll * max(1, shownRows - 1))
        } else if hints.items != self.hints.items || hints.prefix != self.hints.prefix {
            first = 0
        }
        self.hints = hints
        self.font = NSFont.monospacedSystemFont(ofSize: max(11, font.pointSize - 1), weight: .regular)
        hovered = nil
        setAccessibilityLabel("Keys after \(hints.prefix)")
        canvas.needsDisplay = true
    }

    /// Places the panel at the bottom of `bounds`, above Neovim's last row,
    /// as wide as needed and no wider than the window.
    func place(in bounds: CGRect, bottom: CGFloat) {
        let available = min(bounds.width - 24, 1_100)
        let keyWidth = hints.items.map { width($0.key, keyFont) }.max() ?? 0
        let column = min(available - Self.inset.width * 2, keyWidth + 12 + min(260, descriptionWidth))
        let columns = max(1, Int((available - Self.inset.width * 2 + Self.spacing) / (column + Self.spacing)))
        let rows = max(1, Int(ceil(Double(hints.items.count) / Double(columns))))
        let used = min(columns, max(1, hints.items.count))
        let line = ceil(font.ascender - font.descender + font.leading) + 4
        let maxRows = max(1, Int((bottom - 80 - Self.header - Self.inset.height * 2) / line))
        shownRows = min(rows, maxRows)
        first = min(first, rows - shownRows)
        // Entries in rows past the window's height, which the header counts.
        notShown = hints.items.indices.filter { !(first..<(first + shownRows)).contains($0 % rows) }.count
        let size = CGSize(
            width: CGFloat(used) * column + CGFloat(used - 1) * Self.spacing + Self.inset.width * 2,
            height: Self.header + CGFloat(shownRows) * line + Self.inset.height * 2)
        frame = CGRect(
            x: bounds.midX - size.width / 2, y: max(bounds.minY + 40, bottom - size.height), width: size.width,
            height: size.height)
        background.frame = self.bounds
        canvas.frame = self.bounds
        // Column-major, as which-key fills its own columns.
        self.keyWidth = keyWidth
        cells = hints.items.indices.map { index in
            CGRect(
                x: Self.inset.width + CGFloat(index / rows) * (column + Self.spacing),
                y: Self.inset.height + Self.header + CGFloat(index % rows - first) * line, width: column, height: line)
        }
        canvas.needsDisplay = true
    }

    private var keyWidth: CGFloat = 0
    private var notShown = 0
    private var shownRows = 1
    /// The first row in view of a list taller than the window.
    private var first = 0
    private var keyFont: NSFont { NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
    private var descriptionWidth: CGFloat {
        hints.items.map { width($0.description, font) }.max() ?? 0
    }

    private func width(_ text: String, _ font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    private func drawEntries() {
        let title = NSMutableAttributedString(
            string: hints.prefix,
            attributes: [.font: keyFont, .foregroundColor: NSColor.labelColor])
        title.append(
            NSAttributedString(
                string: notShown > 0
                    ? "   \(notShown) more: ⌃D ⌃U scroll · ⌫ back · esc close" : "   ⌫ back · esc close",
                attributes: [
                    .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                    .foregroundColor: NSColor.tertiaryLabelColor,
                ]))
        title.draw(at: CGPoint(x: Self.inset.width, y: Self.inset.height))
        for (index, cell) in cells.enumerated() where isShown(cell) {
            let item = hints.items[index]
            if index == hovered {
                NSColor.selectedContentBackgroundColor.withAlphaComponent(0.25).setFill()
                NSBezierPath(roundedRect: cell.insetBy(dx: -4, dy: 0), xRadius: 4, yRadius: 4).fill()
            }
            let key = NSAttributedString(
                string: item.key, attributes: [.font: keyFont, .foregroundColor: NSColor.controlAccentColor])
            let keyX = cell.minX + keyWidth - width(item.key, keyFont)
            key.draw(at: CGPoint(x: keyX, y: cell.minY + 2))
            let description = NSAttributedString(
                string: item.description,
                attributes: [
                    .font: font,
                    .foregroundColor: item.group ? NSColor.systemPurple : NSColor.labelColor,
                ])
            let left = cell.minX + keyWidth + 12
            description.draw(
                with: CGRect(x: left, y: cell.minY + 2, width: max(0, cell.maxX - left), height: cell.height),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    private func isShown(_ cell: CGRect) -> Bool {
        cell.minY >= Self.inset.height + Self.header - 1 && cell.maxY <= bounds.height - Self.inset.height + 1
    }

    private func index(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        return cells.firstIndex { $0.contains(point) && isShown($0) }
    }

    override func mouseMoved(with event: NSEvent) {
        let index = index(at: event)
        if index != hovered {
            hovered = index
            canvas.needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hovered = nil
        canvas.needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard let index = index(at: event) else { return }
        choose(hints.items[index].input)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Clicks anywhere on the panel come here, not to its background.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
}

/// A flipped view that draws with a closure and lets clicks through to its
/// superview.
@MainActor
private final class Canvas: NSView {
    var draws: () -> Void = {}
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { draws() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
