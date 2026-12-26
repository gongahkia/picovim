import AppKit
import PicoVimCore

/// Caches for line blame, per window.
struct BlameState {
    var task: Task<Void, Never>?
    /// Each folder's repository root, or nil outside one.
    var roots: [String: URL?] = [:]
    var emails: [String: String?] = [:]
    var files: [String: (modified: Date?, root: URL, blame: FileBlame)] = [:]
    var shown: (BlameLine, URL)?
}

/// The current line's blame in the title bar: quiet text that shows the
/// commit when clicked.
@MainActor
final class BlameLabel: NSView {
    var onClick: () -> Void = {}
    private let label = NSTextField(labelWithString: "")
    private var popover: NSPopover?

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .tertiaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.alignment = .right
        addSubview(label)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Line blame")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    var isEmpty: Bool { label.stringValue.isEmpty }
    var idealWidth: CGFloat { isEmpty ? 0 : min(420, ceil(label.intrinsicContentSize.width) + 4) }

    func show(_ text: String, detail: String) {
        label.stringValue = text
        toolTip = detail.isEmpty ? nil : detail
        setAccessibilityValue(text)
    }

    override func layout() {
        super.layout()
        let height = ceil(label.intrinsicContentSize.height)
        label.frame = CGRect(x: 0, y: (bounds.height - height) / 2, width: bounds.width, height: height)
    }

    override func mouseDown(with event: NSEvent) { onClick() }
    override func accessibilityPerformPress() -> Bool {
        onClick()
        return true
    }

    /// The commit's text, selectable, under the label.
    func present(_ text: String) {
        popover?.close()
        let view = NSTextView(frame: CGRect(x: 0, y: 0, width: 520, height: 10))
        view.isEditable = false
        view.drawsBackground = false
        view.textColor = .labelColor  // a text view starts with fixed black
        view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        view.string = text.trimmingCharacters(in: .whitespacesAndNewlines)
        view.textContainerInset = NSSize(width: 10, height: 10)
        view.layoutManager?.ensureLayout(for: view.textContainer!)
        let used = view.layoutManager?.usedRect(for: view.textContainer!).height ?? 200
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 520, height: min(420, used + 24)))
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        view.frame.size.height = max(used + 24, scroll.frame.height)
        let controller = NSViewController()
        controller.view = scroll
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
        self.popover = popover
    }
}
