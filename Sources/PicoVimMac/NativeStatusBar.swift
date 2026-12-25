import AppKit
import PicoVimCore
import PicoVimPresentation

/// A window's lualine status line drawn natively over its own row: each
/// coloured section a rounded segment, the rest plain text, in the system
/// font. The grid paints the bar's background at the window's opacity and
/// leaves out Neovim's own text there. Clicking the encoding, line endings or language opens the same
/// menus as the file strip; other clicks go through to Neovim, so a status
/// line can still be dragged.
@MainActor
final class NativeStatusBar: NSView {
    /// What a piece of the line controls, found by matching its text to
    /// the window's file.
    enum Control: Equatable {
        case encoding, lineEndings, language
    }

    struct Item {
        let run: StatusBar.Run
        let frame: CGRect
        let pill: Bool
        let control: Control?
    }

    var opened: (Control, NSRect) -> Void = { _, _ in }
    private(set) var bar: StatusBar?
    private(set) var items: [Item] = []
    private var status: FileStatus?
    private(set) var mode: ModeStatus?
    private static let font = NSFont.systemFont(ofSize: 11)
    private static let bold = NSFont.systemFont(ofSize: 11, weight: .semibold)

    override var isFlipped: Bool { true }

    /// `mode` leads the bar of the current window, unless the plugin shows it.
    func show(_ bar: StatusBar, status: FileStatus?, mode: ModeStatus? = nil) {
        guard bar != self.bar || status != self.status || mode != self.mode else { return }
        self.bar = bar
        self.status = status
        self.mode = mode
        setAccessibilityRole(.group)
        setAccessibilityLabel(
            "Status: "
                + ([mode?.name, mode?.detail].compactMap { $0 } + bar.runs.map(\.label)).filter { !$0.isEmpty }.joined(
                    separator: ", "))
        needsLayout = true
        needsDisplay = true
    }

    /// Lualine's file format symbols, as its `fileformat` component shows them.
    private static let formatSymbols: [String: String] = ["\u{E712}": "unix", "\u{E70F}": "dos", "\u{E711}": "mac"]

    static func control(for label: String, status: FileStatus?) -> Control? {
        guard let status, !label.isEmpty else { return nil }
        let lowered = label.lowercased()
        if lowered == status.encoding.lowercased() || lowered == status.encoding.lowercased() + " [bom]" {
            return .encoding
        }
        if lowered == status.format || formatSymbols[label] == status.format { return .lineEndings }
        if !status.language.isEmpty,
            lowered == status.language || lowered.hasSuffix(" " + status.language)
        {
            return .language
        }
        return nil
    }

    override func layout() {
        super.layout()
        guard let bar else {
            items = []
            return
        }
        let background = bar.background
        func item(_ run: StatusBar.Run, x: CGFloat, fromRight: Bool) -> (Item, CGFloat) {
            let pill = run.background != nil && run.background != background
            let width = ceil(Self.size(run).width) + (pill ? 16 : 8)
            let originX = fromRight ? x - width : x
            let frame = CGRect(x: originX, y: 2, width: width, height: max(bounds.height - 4, 1))
            return (
                Item(run: run, frame: frame, pill: pill, control: Self.control(for: run.label, status: status)), width
            )
        }
        var laid: [Item] = []
        var right = bounds.width - 4
        for run in bar.sides.right.reversed() {
            let (placed, width) = item(run, x: right, fromRight: true)
            laid.append(placed)
            right -= width + 2
        }
        var left: CGFloat = 4
        if let mode {
            func text(_ text: String, like run: StatusBar.Run?, bold: Bool) -> StatusBar.Run {
                StatusBar.Run(
                    text: text, column: 0, width: text.count, foreground: run?.foreground,
                    background: run?.background, bold: bold)
            }
            let sides = bar.sides
            if !ModeStatus.isShown(in: bar.runs.map(\.label).filter { !$0.isEmpty }) {
                // The theme's own accent, which the plugin changes with the mode.
                let (placed, width) = item(
                    text(mode.name, like: sides.left.first, bold: true), x: left, fromRight: false)
                laid.append(placed)
                left += width + 2
            }
            if !mode.detail.isEmpty {
                let plain = (sides.left + sides.right).first { $0.background == background }
                let run = StatusBar.Run(
                    text: mode.detail, column: 0, width: mode.detail.count, foreground: plain?.foreground,
                    background: background)
                let (placed, width) = item(run, x: right, fromRight: true)
                if right - width >= left {
                    laid.append(placed)
                    right -= width + 2
                }
            }
        }
        for run in bar.sides.left {
            let (placed, width) = item(run, x: left, fromRight: false)
            // Left pieces give way to the right end when space runs out.
            guard left + width <= right else { break }
            laid.append(placed)
            left += width + 2
        }
        items = laid
    }

    private static func attributes(_ run: StatusBar.Run, color: NSColor) -> [NSAttributedString.Key: Any] {
        [.font: run.bold ? bold : font, .foregroundColor: color]
    }

    private static func size(_ run: StatusBar.Run) -> CGSize {
        (run.label as NSString).size(withAttributes: attributes(run, color: .labelColor))
    }

    private static func color(_ rgb: Int?, fallback: NSColor) -> NSColor {
        guard let rgb else { return fallback }
        return NSColor(
            srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    override func draw(_ dirtyRect: NSRect) {
        for item in items {
            if item.pill {
                Self.color(item.run.background, fallback: .controlAccentColor).setFill()
                let radius = item.frame.height / 2
                NSBezierPath(roundedRect: item.frame, xRadius: radius, yRadius: radius).fill()
            }
            let foreground = Self.color(item.run.foreground, fallback: .labelColor)
            let text = item.run.label as NSString
            let size = Self.size(item.run)
            text.draw(
                at: CGPoint(x: item.frame.midX - size.width / 2, y: item.frame.midY - size.height / 2),
                withAttributes: Self.attributes(item.run, color: foreground))
            if item.control != nil, !item.pill {
                foreground.withAlphaComponent(0.25).setFill()
                NSRect(x: item.frame.minX + 4, y: item.frame.maxY - 1, width: item.frame.width - 8, height: 1).fill()
            }
        }
    }

    /// Only pieces that open a menu take the pointer.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return nil }
        let local = convert(point, from: superview)
        return items.contains { $0.control != nil && $0.frame.contains(local) } ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let item = items.first(where: { $0.control != nil && $0.frame.contains(point) }),
            let control = item.control
        else { return }
        opened(control, item.frame)
    }

    override func resetCursorRects() {
        for item in items where item.control != nil { addCursorRect(item.frame, cursor: .pointingHand) }
    }
}
