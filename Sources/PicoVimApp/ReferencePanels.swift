import AppKit
import PicoVimCore
import PicoVimPresentation

// MARK: - Find References

/// ⇧⌘R: every use of the symbol under the cursor, grouped by file with the
/// line's text, as Find in Files shows matches. Return jumps through Neovim's
/// own LSP handling; Open in Quickfix hands the list to Neovim.
@MainActor
final class ReferencesPanel: OverlayPanel, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    var load: () async -> ReferenceResult = { ReferenceResult() }
    var choose: (Reference) -> Void = { _ in }
    var sendToQuickfix: ([WorkspaceSearch.Match], String) -> Void = { _, _ in }

    private let title = NSTextField(labelWithString: "References")
    private let field = NSSearchField()
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private let status = NSTextField(labelWithString: "Asking the language server…")
    private let quickfix = NSButton(title: "Open in Quickfix", target: nil, action: nil)
    private var result = ReferenceResult()
    private var rows: [Row] = []
    private var loading: Task<Void, Never>?

    private enum Row {
        case file(String, Int)
        case reference(Reference)
    }

    override init() {
        super.init()
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        field.placeholderString = "Filter by file or text"
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.setAccessibilityLabel("Filter references")
        quickfix.isBordered = false
        quickfix.contentTintColor = .linkColor
        quickfix.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        quickfix.target = self
        quickfix.action = #selector(quickfixClicked)
        quickfix.isEnabled = false
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("reference")))
        table.headerView = nil
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(chooseClicked)
        table.onEscape = { [weak self] in self?.close() }
        table.onReturn = { [weak self] in self?.chooseClicked() }
        table.setAccessibilityLabel("References")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        for view in [title, field, scroll, status, quickfix] as [NSView] { addSubview(view) }
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 760, height: 480, focus: field, editorFocus: editorFocus)
        loading = Task { @MainActor [weak self] in
            guard let self else { return }
            let found = await self.load()
            guard !Task.isCancelled else { return }
            self.result = found
            self.title.stringValue = found.name.isEmpty ? "References" : "References to \(found.name)"
            self.filter()
        }
    }

    override func willClose() { loading?.cancel() }

    override func layout() {
        super.layout()
        title.frame = CGRect(x: 16, y: 14, width: bounds.width * 0.45, height: 18)
        field.frame = CGRect(x: bounds.width * 0.45 + 24, y: 11, width: bounds.width * 0.55 - 40, height: 24)
        scroll.frame = CGRect(x: 6, y: 44, width: bounds.width - 12, height: bounds.height - 44 - 28)
        table.tableColumns.first?.width = scroll.contentSize.width
        status.frame = CGRect(x: 16, y: bounds.height - 22, width: bounds.width - 180, height: 16)
        quickfix.sizeToFit()
        quickfix.frame.origin = CGPoint(x: bounds.width - quickfix.frame.width - 14, y: bounds.height - 24)
    }

    func controlTextDidChange(_ notification: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)): chooseClicked()
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    /// Every word of the filter must appear in the path or the line.
    private func filter() {
        let words = field.stringValue.lowercased().split(whereSeparator: \.isWhitespace)
        let shown = result.references.filter { reference in
            guard !words.isEmpty else { return true }
            let haystack = (reference.match.path + " " + reference.match.text).lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
        rows = []
        var index = 0
        while index < shown.count {
            let path = shown[index].match.path
            var end = index
            while end < shown.count && shown[end].match.path == path { end += 1 }
            rows.append(.file(path, end - index))
            for reference in shown[index..<end] { rows.append(.reference(reference)) }
            index = end
        }
        table.reloadData()
        if let first = rows.firstIndex(where: { if case .reference = $0 { true } else { false } }) {
            table.selectRowIndexes([first], byExtendingSelection: false)
            table.scrollRowToVisible(0)
        }
        let files = rows.count - shown.count
        if !result.error.isEmpty {
            status.stringValue = result.error
        } else if result.references.isEmpty {
            status.stringValue = "No references found"
        } else if shown.isEmpty {
            status.stringValue = "Nothing matches the filter"
        } else {
            let count = "\(shown.count)\(result.truncated ? "+" : "")"
            status.stringValue =
                "\(count) reference\(shown.count == 1 ? "" : "s") in \(files) file\(files == 1 ? "" : "s")   ↩ go · esc close"
        }
        quickfix.isEnabled = !result.references.isEmpty
    }

    private func move(_ step: Int) {
        var next = table.selectedRow + step
        while next >= 0 && next < rows.count {
            if case .reference = rows[next] {
                table.selectRowIndexes([next], byExtendingSelection: false)
                table.scrollRowToVisible(next)
                return
            }
            next += step
        }
    }

    @objc private func chooseClicked() {
        let row = table.selectedRow
        guard row >= 0, row < rows.count, case .reference(let reference) = rows[row] else { return NSSound.beep() }
        let choose = choose
        close { choose(reference) }
    }

    @objc private func quickfixClicked() {
        let matches = result.references.map(\.match)
        let title = result.name.isEmpty ? "References" : "References: \(result.name)"
        let send = sendToQuickfix
        close { send(matches, title) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .file = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .reference = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .file = rows[row] { return 24 }
        return 22
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let view = tableView.makeView(withIdentifier: MatchRow.identifier, owner: nil) as? MatchRow ?? MatchRow()
        switch rows[row] {
        case .file(let path, let count): view.showFile(path, count, noun: count == 1 ? "reference" : "references")
        case .reference(let reference): view.show(reference.match)
        }
        return view
    }
}

// MARK: - Call Hierarchy

/// ⌃⌘H: who calls the function at the cursor, or what it calls, as a tree
/// that asks the language server one level at a time.
@MainActor
final class CallHierarchyPanel: OverlayPanel, NSOutlineViewDataSource, NSOutlineViewDelegate {
    var prepare: () async -> CallResult = { CallResult() }
    var expand: (CallDirection, Int) async -> CallResult = { _, _ in CallResult() }
    var choose: (Reference) -> Void = { _ in }

    /// A row: a function, or a line of text such as "Loading…".
    final class Node {
        let call: CallNode?
        let message: String
        var children: [Node]?

        init(_ call: CallNode) {
            self.call = call
            message = ""
        }

        init(message: String) {
            call = nil
            self.message = message
            children = []
        }
    }

    private let title = NSTextField(labelWithString: "Call Hierarchy")
    private let direction = NSSegmentedControl(
        labels: ["Callers", "Callees"], trackingMode: .selectOne, target: nil, action: nil)
    private let outline = KeyOutline()
    private let scroll = NSScrollView()
    private let status = NSTextField(labelWithString: "Asking the language server…")
    private var roots: [Node] = []
    /// Bumped when the direction changes, so late answers are dropped.
    private var generation = 0
    private var preparing: Task<Void, Never>?

    private var chosenDirection: CallDirection { direction.selectedSegment == 1 ? .outgoing : .incoming }

    override init() {
        super.init()
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        direction.selectedSegment = 0
        direction.target = self
        direction.action = #selector(directionChanged)
        direction.controlSize = .small
        direction.setToolTip("Functions that call this one", forSegment: 0)
        direction.setToolTip("Functions this one calls", forSegment: 1)
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("call"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.backgroundColor = .clear
        outline.style = .plain
        outline.rowHeight = 26
        outline.indentationPerLevel = 16
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(chooseClicked)
        outline.onEscape = { [weak self] in self?.close() }
        outline.onReturn = { [weak self] in self?.chooseClicked() }
        outline.onTab = { [weak self] in self?.toggleDirection() }
        outline.setAccessibilityLabel("Call hierarchy")
        let menu = NSMenu()
        menu.addItem(withTitle: "Go to Call Site", action: #selector(goToSite), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Go to Definition", action: #selector(goToDefinition), keyEquivalent: "").target = self
        outline.menu = menu
        scroll.documentView = outline
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        for view in [title, direction, scroll, status] as [NSView] { addSubview(view) }
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 680, height: 460, focus: outline, editorFocus: editorFocus)
        preparing = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.prepare()
            guard !Task.isCancelled else { return }
            self.roots = result.nodes.map(Node.init)
            if let first = result.nodes.first { self.title.stringValue = "Calls of \(first.name)" }
            self.outline.reloadData()
            if let first = self.roots.first {
                self.outline.expandItem(first)
                self.outline.selectRowIndexes([0], byExtendingSelection: false)
            }
            self.status.stringValue = result.error.isEmpty ? self.hint : result.error
        }
    }

    private var hint: String { "↩ go · → expand · ⇥ callers or callees · esc close" }

    override func willClose() { preparing?.cancel() }

    override func layout() {
        super.layout()
        direction.sizeToFit()
        direction.frame.origin = CGPoint(x: bounds.width - direction.frame.width - 14, y: 11)
        title.frame = CGRect(x: 16, y: 14, width: direction.frame.minX - 28, height: 18)
        scroll.frame = CGRect(x: 6, y: 42, width: bounds.width - 12, height: bounds.height - 42 - 28)
        outline.tableColumns.first?.width = scroll.contentSize.width
        status.frame = CGRect(x: 16, y: bounds.height - 22, width: bounds.width - 32, height: 16)
    }

    private func toggleDirection() {
        direction.selectedSegment = direction.selectedSegment == 0 ? 1 : 0
        directionChanged()
    }

    /// The roots stay; every level below is asked again in the new direction.
    @objc private func directionChanged() {
        generation += 1
        // Collapse first: an item the outline thinks is open never asks to
        // expand again, so its new children would never load.
        for root in roots {
            outline.collapseItem(root, collapseChildren: true)
            root.children = nil
        }
        outline.reloadData()
        if let first = roots.first {
            outline.expandItem(first)
            outline.selectRowIndexes([0], byExtendingSelection: false)
        }
        window?.makeFirstResponder(outline)
    }

    private func load(_ node: Node) {
        guard let call = node.call, node.children == nil else { return }
        node.children = [Node(message: "Loading…")]
        let asked = generation
        let way = chosenDirection
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.expand(way, call.id)
            guard asked == self.generation else { return }
            if !result.error.isEmpty {
                node.children = [Node(message: result.error)]
            } else if result.nodes.isEmpty {
                node.children = [Node(message: way == .incoming ? "No callers" : "No calls")]
            } else {
                node.children = result.nodes.map(Node.init)
            }
            self.outline.reloadItem(node, reloadChildren: true)
        }
    }

    private var selectedCall: (CallNode, isRoot: Bool)? {
        guard let node = outline.item(atRow: outline.selectedRow) as? Node, let call = node.call else { return nil }
        return (call, outline.parent(forItem: node) == nil)
    }

    /// Return: callers open at their call site, callees and the root at their
    /// definition, which is where you usually want to go next.
    @objc private func chooseClicked() {
        guard let (call, isRoot) = selectedCall else { return NSSound.beep() }
        let target = !isRoot && chosenDirection == .incoming ? (call.site ?? call.definition) : call.definition
        let choose = choose
        close { choose(target) }
    }

    @objc private func goToSite() {
        guard let (call, _) = clickedCall, let site = call.site else { return NSSound.beep() }
        let choose = choose
        close { choose(site) }
    }

    @objc private func goToDefinition() {
        guard let (call, _) = clickedCall else { return NSSound.beep() }
        let choose = choose
        close { choose(call.definition) }
    }

    private var clickedCall: (CallNode, Bool)? {
        let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
        guard let node = outline.item(atRow: row) as? Node, let call = node.call else { return nil }
        return (call, outline.parent(forItem: node) == nil)
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? Node else { return roots.count }
        return node.children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? Node else { return roots[index] }
        return node.children?[index] ?? Node(message: "")
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? Node, node.call != nil else { return false }
        return node.children.map { !$0.isEmpty } ?? true
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? Node else { return }
        load(node)
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? Node)?.call != nil
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node else { return nil }
        let view =
            outlineView.makeView(withIdentifier: CallRow.identifier, owner: nil) as? CallRow ?? CallRow()
        view.show(node, isRoot: outlineView.parent(forItem: node) == nil, direction: chosenDirection)
        return view
    }
}

@MainActor
private final class CallRow: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("CallRow")
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        label.lineBreakMode = .byTruncatingTail
        addSubview(icon)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func show(_ node: CallHierarchyPanel.Node, isRoot: Bool, direction: CallDirection) {
        guard let call = node.call else {
            icon.image = nil
            label.attributedStringValue = NSAttributedString(
                string: node.message,
                attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor])
            setAccessibilityLabel(node.message)
            return
        }
        let letter = call.kindName.first.map { String($0).lowercased() } ?? "f"
        icon.image = NSImage(systemSymbolName: "\(letter).square", accessibilityDescription: call.kindName)
        icon.contentTintColor = .systemPurple
        let text = NSMutableAttributedString(
            string: call.name, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
        var detail: [String] = []
        if !call.detail.isEmpty { detail.append(call.detail) }
        // Where Return goes: the call site for callers, the definition otherwise.
        let place = !isRoot && direction == .incoming ? (call.site ?? call.definition) : call.definition
        detail.append("\(place.match.path):\(place.match.line)")
        if call.calls > 1 { detail.append("\(call.calls) calls") }
        text.append(
            NSAttributedString(
                string: "  " + detail.joined(separator: " · "),
                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        label.attributedStringValue = text
        setAccessibilityLabel("\(call.kindName) \(call.name), \(detail.joined(separator: ", "))")
    }

    override func layout() {
        super.layout()
        icon.frame = CGRect(x: 2, y: (bounds.height - 16) / 2, width: 16, height: 16)
        label.frame = CGRect(x: 24, y: (bounds.height - 17) / 2, width: max(0, bounds.width - 28), height: 17)
    }
}
