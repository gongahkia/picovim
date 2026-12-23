import AppKit

/// One setting: a label shared by neighbouring rows, its controls and a note.
@MainActor
struct SettingsRow {
    struct Item {
        let view: NSView
        /// For controls without a natural width, such as sliders.
        var width: CGFloat?
    }
    var label = ""
    var items: [Item]
    var note = ""
    /// Other words people may look for.
    var keywords = ""

    init(_ label: String, _ views: [NSView], note: String = "", keywords: String = "") {
        self.init(label, items: views.map { Item(view: $0) }, note: note, keywords: keywords)
    }

    init(_ label: String, items: [Item], note: String = "", keywords: String = "") {
        self.label = label
        self.items = items
        self.note = note
        self.keywords = keywords
    }

    /// Everything on screen for this row, plus its keywords.
    func text(page: String) -> String {
        var parts = [page, label, note, keywords]
        for item in items {
            switch item.view {
            case let popup as NSPopUpButton: parts += popup.itemTitles
            case let button as NSButton: parts.append(button.title)
            case let field as NSTextField where !field.isEditable: parts.append(field.stringValue)
            default: break
            }
        }
        return parts.joined(separator: " ")
    }
}

@MainActor
final class SettingsPage {
    let title: String
    let intro: String
    let outro: String
    /// Built when the page is first shown or searched.
    private(set) lazy var rows = build()
    private let build: () -> [SettingsRow]

    init(title: String, intro: String = "", rows: @escaping () -> [SettingsRow], outro: String = "") {
        self.title = title
        self.intro = intro
        self.outro = outro
        build = rows
    }

    convenience init(title: String, intro: String = "", rows: [SettingsRow], outro: String = "") {
        self.init(title: title, intro: intro, rows: { rows }, outro: outro)
    }
}

/// The settings pages with a search field over all of them. Rows are placed
/// by hand, and only those on show: laying out every page with constraints
/// took seconds on a busy Mac.
@MainActor
final class SettingsView: NSView, NSSearchFieldDelegate {
    let pages: [SettingsPage]
    let search = NSSearchField()
    let picker: NSSegmentedControl
    let list = SettingsList()
    private let scroll = NSScrollView()
    let backdrop = NSVisualEffectView()
    let tint = SettingsTint()
    private(set) var page = 0

    init(pages: [SettingsPage], frame: NSRect) {
        self.pages = pages
        picker = NSSegmentedControl(
            labels: pages.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
        super.init(frame: frame)
        picker.target = self
        picker.action = #selector(pick(_:))
        picker.selectedSegment = 0
        picker.sizeToFit()
        search.placeholderString = "Search Settings"
        search.sendsSearchStringImmediately = true
        search.delegate = self
        search.setAccessibilityLabel("Search Settings")
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = list
        scroll.automaticallyAdjustsContentInsets = false
        backdrop.blendingMode = .behindWindow
        backdrop.material = .underWindowBackground
        backdrop.state = .active
        backdrop.isHidden = true
        for view in [backdrop, tint, picker, search, scroll] as [NSView] { addSubview(view) }
        place()
        show()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        place()
        list.arrange(width: scroll.contentSize.width)
    }

    /// ⌘F here means the settings, not the editor behind them.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
            event.charactersIgnoringModifiers == "f"
        {
            window?.makeFirstResponder(search)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    func controlTextDidChange(_ notification: Notification) { show() }

    @objc private func pick(_ sender: Any?) {
        page = max(0, picker.selectedSegment)
        search.stringValue = ""
        show()
    }

    /// Rows that contain every typed word, page by page.
    func matches(_ query: String) -> [SettingsPage] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return pages.compactMap { page in
            let rows = page.rows.filter { row in
                let text = row.text(page: page.title)
                return words.allSatisfy { text.localizedStandardContains($0) }
            }
            return rows.isEmpty ? nil : SettingsPage(title: page.title, rows: rows)
        }
    }

    func show() {
        // A field being edited commits before it leaves the window.
        if let editing = window?.firstResponder as? NSView, editing.isDescendant(of: list) {
            window?.makeFirstResponder(nil)
        }
        let query = search.stringValue.trimmingCharacters(in: .whitespaces)
        if query.isEmpty {
            picker.selectedSegment = page
            list.show([pages[page]], headings: false)
        } else {
            picker.selectedSegment = -1
            list.show(matches(query), headings: true)
        }
        list.arrange(width: scroll.contentSize.width)
        list.scroll(.zero)
    }

    /// The window's title bar lies over the top of this view.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        place()
    }

    /// Follows the editor's opacity and blur. Text stays readable: however
    /// clear the editor is, some of the background remains.
    func setTranslucency(opacity: Double, blur: Bool) {
        let blurred = opacity < 1 && blur
        backdrop.isHidden = !blurred
        tint.opacity = opacity < 1 ? max(blurred ? 0.5 : 0.75, opacity) : 1
    }

    private func place() {
        backdrop.frame = bounds
        tint.frame = bounds
        let top = safeAreaInsets.top
        picker.frame.origin = CGPoint(x: 16, y: top + 14)
        let left = picker.frame.maxX + 16
        search.frame = CGRect(x: left, y: top + 14, width: max(120, bounds.width - left - 16), height: 24)
        scroll.frame = CGRect(x: 0, y: top + 50, width: bounds.width, height: max(0, bounds.height - top - 50))
    }
}

/// The window's background colour at some opacity, in light and dark.
@MainActor
final class SettingsTint: NSView {
    var opacity = 1.0 {
        didSet { if opacity != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.withAlphaComponent(opacity).setFill()
        bounds.fill(using: .copy)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class SettingsCheckbox: NSButton {}

/// The rows on show, from top to bottom.
@MainActor
final class SettingsList: NSView {
    private enum Line {
        case text(NSTextField, indent: Bool, gap: CGFloat)
        case row(NSTextField?, [SettingsRow.Item])
    }
    private var lines: [Line] = []
    /// Pages stay in place, hidden, so returning to one is quick.
    private var kept: [ObjectIdentifier: [Line]] = [:]
    /// Labels made for a search, which go with it.
    private var temporary: [NSView] = []
    /// A checkbox's size without its title.
    private var checkbox: NSSize?
    private(set) var rows: [SettingsRow] = []

    override var isFlipped: Bool { true }

    func show(_ pages: [SettingsPage], headings: Bool) {
        for view in temporary { view.removeFromSuperview() }
        temporary = []
        for view in subviews { view.isHidden = true }
        rows = pages.flatMap(\.rows)
        let key = headings ? nil : pages.first.map(ObjectIdentifier.init)
        if let key, let page = kept[key] {
            lines = page
            for view in lines.flatMap(Self.views) { view.isHidden = false }
            return
        }
        lines = []
        for page in pages {
            if headings {
                let field = NSTextField(labelWithString: page.title)
                field.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
                append(.text(field, indent: false, gap: lines.isEmpty ? 0 : 12), [field])
            }
            if !page.intro.isEmpty { note(page.intro) }
            var previous: String?
            for row in page.rows {
                var label: NSTextField?
                if !row.label.isEmpty, row.label != previous {
                    label = NSTextField(labelWithString: row.label + ":")
                    label?.alignment = .right
                }
                previous = row.label
                for case let control as NSControl in row.items.map(\.view)
                where !row.label.isEmpty && (control is NSPopUpButton || !(control is NSButton)) {
                    control.setAccessibilityLabel(row.label)
                }
                append(.row(label, row.items), [label].compactMap { $0 } + row.items.map(\.view))
                if !row.note.isEmpty { note(row.note) }
            }
            if !page.outro.isEmpty { note(page.outro) }
        }
        if pages.isEmpty { note("No settings match.") }
        if let key {
            kept[key] = lines
        } else {
            let controls = Set(rows.flatMap(\.items).map { ObjectIdentifier($0.view) })
            temporary = lines.flatMap(Self.views).filter { !controls.contains(ObjectIdentifier($0)) }
        }
    }

    private static func views(_ line: Line) -> [NSView] {
        switch line {
        case .text(let field, _, _): [field]
        case .row(let label, let items): [label].compactMap { $0 } + items.map(\.view)
        }
    }

    /// AppKit measures a checkbox slowly. Their titles are plain text, so one
    /// measurement gives the rest.
    private func natural(_ view: NSView) -> NSSize {
        guard let box = view as? SettingsCheckbox else { return view.intrinsicContentSize }
        let text = box.title.size(withAttributes: [.font: box.font as Any]).width
        if let checkbox { return NSSize(width: ceil(text + checkbox.width), height: checkbox.height) }
        let size = box.intrinsicContentSize
        checkbox = NSSize(width: size.width - text, height: size.height)
        return size
    }

    private func note(_ text: String) {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.textColor = .secondaryLabelColor
        field.isSelectable = false
        append(.text(field, indent: true, gap: 0), [field])
    }

    private func append(_ line: Line, _ views: [NSView]) {
        lines.append(line)
        for view in views {
            view.isHidden = false
            guard view.superview !== self else { continue }
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
        }
    }

    static let column: CGFloat = 136

    func arrange(width: CGFloat) {
        var y: CGFloat = 8
        for line in lines {
            switch line {
            case .text(let field, let indent, let gap):
                let x = indent ? Self.column : 20
                let available = max(80, width - x - 20)
                let height = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: available, height: 2000)).height
                y += gap
                field.frame = CGRect(x: x, y: y, width: available, height: ceil(height ?? 16))
                y = field.frame.maxY + 8
            case .row(let label, let items):
                let sizes = items.map { item in
                    let natural = natural(item.view)
                    return CGSize(
                        width: item.width ?? max(ceil(natural.width) + 2, 20),
                        height: natural.height > 0 ? natural.height : 22)
                }
                let height = max(20, sizes.map(\.height).max() ?? 20)
                var x = Self.column
                for (item, size) in zip(items, sizes) {
                    let room = min(size.width, max(40, width - x - 20))
                    item.view.frame = CGRect(x: x, y: y + (height - size.height) / 2, width: room, height: size.height)
                    x += room + 8
                }
                if let label {
                    let size = label.intrinsicContentSize
                    label.frame = CGRect(
                        x: 8, y: y + (height - size.height) / 2, width: Self.column - 18, height: size.height)
                }
                y += height + 6
            }
        }
        setFrameSize(NSSize(width: width, height: y + 10))
    }
}
