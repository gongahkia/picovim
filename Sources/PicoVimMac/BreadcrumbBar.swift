import AppKit
import PicoVimPresentation

/// The symbol path at the cursor, at the right of the current window's file
/// strip. Each part opens a menu of the symbols beside it.
@MainActor
final class BreadcrumbBar: NSView {
    /// A symbol was chosen, by index into the outline's symbols.
    var chosen: (Int) -> Void = { _ in }
    private var crumbs: [Crumb] = []
    private var parts: [NSButton] = []
    private var separators: [NSTextField] = []
    private static let font = NSFont.systemFont(ofSize: 11)

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Breadcrumbs")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    var isEmpty: Bool { crumbs.isEmpty }

    func show(_ crumbs: [Crumb]) {
        guard crumbs != self.crumbs else { return }
        self.crumbs = crumbs
        for view in parts { view.removeFromSuperview() }
        for view in separators { view.removeFromSuperview() }
        parts = crumbs.enumerated().map { position, crumb in
            let button = NSButton(title: crumb.current.name, target: self, action: #selector(open(_:)))
            button.isBordered = false
            button.font = Self.font
            button.contentTintColor = position == crumbs.count - 1 ? .labelColor : .secondaryLabelColor
            button.lineBreakMode = .byTruncatingTail
            button.tag = position
            button.toolTip = crumb.current.name
            button.setAccessibilityLabel("\(crumb.current.name), \(crumb.siblings.count) symbols at this level")
            addSubview(button)
            return button
        }
        separators = crumbs.dropLast().map { _ in
            let label = NSTextField(labelWithString: "›")
            label.font = Self.font
            label.textColor = .tertiaryLabelColor
            addSubview(label)
            return label
        }
        needsLayout = true
    }

    /// The width it needs to show every part in full.
    var idealWidth: CGFloat {
        guard !crumbs.isEmpty else { return 0 }
        let names = crumbs.reduce(CGFloat(0)) { width, crumb in
            width + (crumb.current.name as NSString).size(withAttributes: [.font: Self.font]).width + 8
        }
        return ceil(names + CGFloat(crumbs.count - 1) * 12 + 16)
    }

    override func layout() {
        super.layout()
        guard !parts.isEmpty else { return }
        // When short of room, the innermost parts keep their width and the
        // outer ones shrink first.
        let gaps = CGFloat(separators.count) * 12 + 16
        var room = max(0, bounds.width - gaps)
        var widths = Array(repeating: CGFloat(0), count: parts.count)
        for position in parts.indices.reversed() {
            let ideal =
                ceil((crumbs[position].current.name as NSString).size(withAttributes: [.font: Self.font]).width) + 8
            let width = min(ideal, room)
            widths[position] = width
            room -= width
        }
        var x: CGFloat = 8
        for position in parts.indices {
            parts[position].frame = CGRect(x: x, y: (bounds.height - 18) / 2, width: widths[position], height: 18)
            parts[position].isHidden = widths[position] < 14
            x += widths[position]
            if position < separators.count {
                separators[position].frame = CGRect(x: x + 1, y: (bounds.height - 15) / 2, width: 10, height: 15)
                x += 12
            }
        }
    }

    @objc private func open(_ sender: NSButton) {
        guard crumbs.indices.contains(sender.tag) else { return }
        let crumb = crumbs[sender.tag]
        let menu = NSMenu()
        for sibling in crumb.siblings {
            let item = NSMenuItem(title: sibling.name, action: #selector(pick(_:)), keyEquivalent: "")
            item.target = self
            item.tag = sibling.index
            item.state = sibling.index == crumb.current.index ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func pick(_ sender: NSMenuItem) { chosen(sender.tag) }
}
