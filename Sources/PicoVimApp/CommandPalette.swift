import AppKit
import PicoVimCore
import PicoVimMac
import PicoVimPresentation

/// One row in the palette. `run` happens after the palette closes and the
/// editor has focus again, so menu actions reach the right responder.
struct PaletteEntry {
    enum Group: String {
        case neovim = "Neovim"
        case plugins = "Plugins"
        case app = "PicoVim"
        case recent = "Recent"
        case command = "Command"
        case mapping = "Mapping"
        case line = "Run"
    }

    var title: String
    var detail: String
    var group: Group
    /// Extra words that match but are not shown.
    var keywords = ""
    var run: @MainActor () -> Void

    var searchText: String { keywords.isEmpty ? title : title + " " + keywords }
}

/// A floating search field over the editor. Type to filter PicoVim
/// actions, plugin managers, configuration shortcuts, user commands and
/// mappings. Start with ":" to run any Ex command with Neovim's completion.
@MainActor
final class CommandPalette: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    var dismissed: () -> Void = {}
    /// Completion for ":" lines, from the window's Neovim.
    var complete: (String) async -> [String] = { _ in [] }
    /// Runs a typed Ex command line.
    var runLine: (String) -> Void = { _ in }

    private let field = NSTextField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let background = NSVisualEffectView()
    private let hint = NSTextField(labelWithString: "")
    private var entries: [PaletteEntry] = []
    private let appEntries: [PaletteEntry]
    private var shown: [PaletteEntry] = []
    private var generation = 0
    private static let rowHeight: CGFloat = 30
    private static let maximumRows = 10

    override var isFlipped: Bool { true }

    init(entries: [PaletteEntry]) {
        self.entries = entries
        appEntries = entries
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = false
        shadow = {
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 18
            shadow.shadowOffset = NSSize(width: 0, height: -6)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            return shadow
        }()

        background.material = .popover
        background.blendingMode = .withinWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        background.layer?.borderWidth = 1
        background.layer?.borderColor = NSColor.separatorColor.cgColor
        addSubview(background)

        field.placeholderString = "Search actions, commands and mappings · : runs a command"
        field.font = .systemFont(ofSize: 15)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.setAccessibilityLabel("Command palette")
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        addSubview(field)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.backgroundColor = .clear
        table.style = .plain
        table.selectionHighlightStyle = .regular
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.refusesFirstResponder = true
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        addSubview(scroll)

        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .tertiaryLabelColor
        hint.stringValue = "↑↓ choose · ↩ run · ⇥ complete · esc close"
        addSubview(hint)

        filter()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    // MARK: - Presentation

    /// Adds the palette near the top of `host` and focuses the search field.
    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        // Centred at full height. As the list shortens the field stays where
        // it is, rather than moving with every letter.
        let full = height(rows: Self.maximumRows)
        frame = PanelPlacement.frame(
            CGSize(width: 640, height: full), minimum: CGSize(width: 320, height: full), in: host.bounds,
            top: OverlayPanel.top(in: host))
        frame.size.height = preferredHeight
        autoresizingMask = PanelPlacement.resizing
        host.addSubview(self)
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(field)
        let previous = dismissed
        dismissed = {
            previous()
            editorFocus()
        }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        alphaValue = 0
        let target = frame
        frame = target.offsetBy(dx: 0, dy: -8)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
            animator().frame = target
        }
    }

    func close(then action: (@MainActor () -> Void)? = nil) {
        guard superview != nil else { return }
        generation += 1
        let finish: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            self.removeFromSuperview()
            self.dismissed()
            // Menu actions go to the first responder: the editor, by now.
            if let action { DispatchQueue.main.async { action() } }
        }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return finish() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.09
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { finish() }
        }
    }

    private var preferredHeight: CGFloat { height(rows: shown.count) }

    private func height(rows count: Int) -> CGFloat {
        let rows = CGFloat(min(max(count, 1), Self.maximumRows))
        return 48 + rows * Self.rowHeight + 26
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        field.frame = CGRect(x: 16, y: 14, width: bounds.width - 32, height: 22)
        let listTop: CGFloat = 48
        scroll.frame = CGRect(x: 6, y: listTop, width: bounds.width - 12, height: bounds.height - listTop - 26)
        table.tableColumns.first?.width = scroll.contentSize.width
        hint.frame = CGRect(x: 16, y: bounds.height - 22, width: bounds.width - 32, height: 16)
    }

    // Clicks outside the palette close it. Inside, they stay here.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) ?? self }

    /// Neovim's entries, added once they arrive.
    /// Neovim's entries, in place of any given before.
    func add(_ more: [PaletteEntry]) {
        // App actions first, then Neovim's shortcuts, then the long lists.
        entries = more.filter { $0.group == .neovim || $0.group == .plugins } + appEntries
        entries += more.filter { $0.group != .neovim && $0.group != .plugins }
        if commandLine == nil {
            // Keep a moved selection. An untouched one stays on the best match.
            let moved = table.selectedRow > 0 && shown.indices.contains(table.selectedRow)
            let selected = moved ? shown[table.selectedRow].title : nil
            filter()
            if let selected, let row = shown.firstIndex(where: { $0.title == selected }) {
                table.selectRowIndexes([row], byExtendingSelection: false)
                table.scrollRowToVisible(row)
            }
        }
    }

    // MARK: - Filtering

    private var commandLine: String? {
        let text = field.stringValue
        guard text.hasPrefix(":") else { return nil }
        return String(text.dropFirst())
    }

    private func filter() {
        generation += 1
        if let line = commandLine {
            // Entries run after the palette is gone, so they hold the runner, not the palette.
            let runLine = runLine
            let run = PaletteEntry(
                title: ":" + line, detail: line.isEmpty ? "Type an Ex command" : "Run in Neovim", group: .line
            ) {
                if !line.isEmpty { runLine(line) }
            }
            show([run])
            let ticket = generation
            Task { @MainActor [weak self] in
                guard let self else { return }
                let lines = await self.complete(line)
                guard ticket == self.generation else { return }
                let completions = lines.filter { $0 != line }.prefix(100).map { completed in
                    PaletteEntry(title: ":" + completed, detail: "", group: .line) { runLine(completed) }
                }
                self.show([run] + completions)
            }
            return
        }
        show(PaletteSearch.rank(entries, query: field.stringValue) { $0.searchText })
    }

    private func show(_ next: [PaletteEntry]) {
        shown = Array(next.prefix(300))
        table.reloadData()
        if !shown.isEmpty {
            table.selectRowIndexes([0], byExtendingSelection: false)
            table.scrollRowToVisible(0)
        }
        guard superview != nil else { return }
        var frame = frame
        frame.size.height = preferredHeight
        self.frame = frame
        needsLayout = true
    }

    func controlTextDidChange(_ notification: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(moveUp(_:)): move(-1)
        case #selector(moveDown(_:)): move(1)
        case #selector(scrollPageUp(_:)), #selector(pageUp(_:)): move(-Self.maximumRows)
        case #selector(scrollPageDown(_:)), #selector(pageDown(_:)): move(Self.maximumRows)
        case #selector(insertNewline(_:)): runSelected()
        case #selector(cancelOperation(_:)): close()
        case #selector(insertTab(_:)): completeSelected()
        default: return false
        }
        return true
    }

    private func move(_ delta: Int) {
        guard !shown.isEmpty else { return }
        let row = min(shown.count - 1, max(0, table.selectedRow + delta))
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    /// Tab puts a completion, or the chosen command, into the field.
    private func completeSelected() {
        guard shown.indices.contains(table.selectedRow) else { return }
        let entry = shown[table.selectedRow]
        switch entry.group {
        case .line: field.stringValue = entry.title
        case .command: field.stringValue = entry.title + " "
        default: return
        }
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        filter()
    }

    private func runSelected() {
        guard shown.indices.contains(table.selectedRow) else {
            NSSound.beep()
            return
        }
        close(then: shown[table.selectedRow].run)
    }

    @objc private func clicked() {
        guard table.clickedRow >= 0 else { return }
        table.selectRowIndexes([table.clickedRow], byExtendingSelection: false)
        runSelected()
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("PaletteRow")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? PaletteRow ?? PaletteRow()
        cell.identifier = identifier
        cell.show(shown[row])
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PaletteRowView() }
}

@MainActor
private final class PaletteRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 6, yRadius: 6).fill()
    }
    override var isEmphasized: Bool {
        get { false }
        set {}
    }
}

@MainActor
private final class PaletteRow: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let group = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        title.font = .systemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle
        group.font = .systemFont(ofSize: 10, weight: .medium)
        group.textColor = .tertiaryLabelColor
        group.alignment = .right
        for label in [title, detail, group] {
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }
        title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        group.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            detail.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 10),
            detail.centerYAnchor.constraint(equalTo: centerYAnchor),
            group.leadingAnchor.constraint(greaterThanOrEqualTo: detail.trailingAnchor, constant: 10),
            group.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            group.centerYAnchor.constraint(equalTo: centerYAnchor),
            group.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func show(_ entry: PaletteEntry) {
        title.stringValue = entry.title
        detail.stringValue = entry.detail
        group.stringValue = entry.group.rawValue.uppercased()
        setAccessibilityLabel(
            [entry.title, entry.detail, entry.group.rawValue].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}
