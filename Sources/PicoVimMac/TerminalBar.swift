import AppKit
import PicoVimCore

/// The terminal drawer's tab bar, over its status line: a tab for each
/// drawer terminal, then buttons for a new terminal, closing this one and
/// hiding the drawer.
@MainActor
final class TerminalBar: NSView {
    enum Target: Equatable {
        case terminal(Int)
        case new
        case close
        case hide
    }

    var chosen: (Target) -> Void = { _ in }
    private(set) var drawer = TerminalDrawer()
    private var foreground = NSColor.textColor
    private var background = NSColor.textBackgroundColor
    /// Where each target was drawn, for clicks and tests.
    private(set) var targets: [(target: Target, rect: CGRect)] = []
    private static let font = NSFont.systemFont(ofSize: 11)
    private static let bold = NSFont.systemFont(ofSize: 11, weight: .semibold)

    override var isFlipped: Bool { true }

    func show(_ drawer: TerminalDrawer, foreground: NSColor, background: NSColor) {
        guard drawer != self.drawer || foreground != self.foreground || background != self.background else { return }
        self.drawer = drawer
        self.foreground = foreground
        self.background = background
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Terminals")
        needsLayout = true
        needsDisplay = true
    }

    private func title(_ terminal: TerminalDrawer.Terminal) -> String {
        terminal.running ? terminal.title : "\(terminal.title) (exited)"
    }

    override func layout() {
        super.layout()
        var items: [(Target, CGRect)] = []
        let height = bounds.height
        var right = bounds.maxX - 4
        for target in [Target.hide, .close, .new] {
            right -= height
            items.append((target, CGRect(x: right, y: 0, width: height, height: height)))
        }
        var x: CGFloat = 26
        for terminal in drawer.terminals {
            let font = terminal.buffer == drawer.current ? Self.bold : Self.font
            let width = min(220, ceil((title(terminal) as NSString).size(withAttributes: [.font: font]).width) + 20)
            guard x + width <= right - 6 else { break }
            items.append((.terminal(terminal.buffer), CGRect(x: x, y: 0, width: width, height: height)))
            x += width + 2
        }
        targets = items
    }

    override func draw(_ dirtyRect: NSRect) {
        let tint = background.blended(withFraction: 0.08, of: foreground) ?? background
        tint.setFill()
        bounds.fill()
        foreground.withAlphaComponent(0.15).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 0.5).fill()
        let side = min(12, bounds.height - 4)
        func symbol(_ name: String, in rect: CGRect, alpha: CGFloat) {
            guard
                let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                    .withSymbolConfiguration(
                        .init(pointSize: side, weight: .regular)
                            .applying(.init(paletteColors: [foreground.withAlphaComponent(alpha)])))
            else { return }
            let size = image.size
            image.draw(
                in: CGRect(
                    x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width,
                    height: size.height))
        }
        symbol("terminal", in: CGRect(x: 4, y: 0, width: 20, height: bounds.height), alpha: 0.6)
        for (target, rect) in targets {
            switch target {
            case .terminal(let buffer):
                guard let terminal = drawer.terminals.first(where: { $0.buffer == buffer }) else { continue }
                let current = buffer == drawer.current
                if current {
                    let pill = NSBezierPath(
                        roundedRect: rect.insetBy(dx: 1, dy: 2), xRadius: (rect.height - 4) / 2,
                        yRadius: (rect.height - 4) / 2)
                    foreground.withAlphaComponent(drawer.focused ? 0.18 : 0.1).setFill()
                    pill.fill()
                }
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineBreakMode = .byTruncatingMiddle
                paragraph.alignment = .center
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: current ? Self.bold : Self.font,
                    .foregroundColor: foreground.withAlphaComponent(terminal.running ? (current ? 1 : 0.7) : 0.45),
                    .paragraphStyle: paragraph,
                ]
                let text = title(terminal) as NSString
                let height = text.size(withAttributes: attributes).height
                text.draw(
                    in: CGRect(x: rect.minX + 8, y: rect.midY - height / 2, width: rect.width - 16, height: height),
                    withAttributes: attributes)
            case .new: symbol("plus", in: rect, alpha: 0.7)
            case .close: symbol("xmark", in: rect, alpha: drawer.current == nil ? 0.3 : 0.7)
            case .hide: symbol("chevron.down", in: rect, alpha: 0.7)
            }
        }
    }

    func target(at point: CGPoint) -> Target? {
        targets.first { $0.rect.contains(point) }?.target
    }

    override func mouseDown(with event: NSEvent) {
        guard let target = target(at: convert(event.locationInWindow, from: nil)) else { return }
        if target == .close, drawer.current == nil { return }
        chosen(target)
    }

    override func resetCursorRects() {
        for (_, rect) in targets { addCursorRect(rect, cursor: .pointingHand) }
    }
}
