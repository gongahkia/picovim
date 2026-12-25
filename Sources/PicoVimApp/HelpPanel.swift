import AppKit
import PicoVimCore
import PicoVimPresentation

/// ⌥⌘/: every `:help` topic, found as you type. Return opens it where `:help`
/// would, ⌘Return beside the file.
@MainActor
final class HelpPanel: OverlayPanel, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    var load: () async -> [HelpTopic] = { [] }
    var choose: (HelpTopic, Bool) -> Void = { _, _ in }

    private let field = NSTextField()
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private let status = NSTextField(labelWithString: "Reading help topics…")
    private var all: [HelpTopic] = []
    private var shown: [HelpTopic] = []
    private var matcher = FileMatcher(paths: [])

    override init() {
        super.init()
        field.placeholderString = "Search Neovim Help"
        field.font = .systemFont(ofSize: 15)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.setAccessibilityLabel(field.placeholderString)
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("topic")))
        table.headerView = nil
        table.rowHeight = 26
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(chooseClicked)
        table.refusesFirstResponder = true
        table.setAccessibilityLabel("Help topics")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .tertiaryLabelColor
        for view in [field, scroll, status] as [NSView] { addSubview(view) }
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 600, height: 440, focus: field, editorFocus: editorFocus)
        Task { [weak self] in
            guard let topics = await self?.load(), let self else { return }
            self.all = topics
            self.matcher = FileMatcher(paths: topics.map(\.tag))
            self.filter()
        }
    }

    override func layout() {
        super.layout()
        field.frame = CGRect(x: 16, y: 14, width: bounds.width - 32, height: 22)
        scroll.frame = CGRect(x: 6, y: 46, width: bounds.width - 12, height: bounds.height - 46 - 26)
        table.tableColumns.first?.width = scroll.contentSize.width
        status.frame = CGRect(x: 16, y: bounds.height - 22, width: bounds.width - 32, height: 16)
    }

    func controlTextDidChange(_ notification: Notification) { filter() }

    private func filter() {
        guard !all.isEmpty else {
            status.stringValue = "No help topics found"
            return
        }
        let text = field.stringValue
        // An exact topic first, as `:help` would pick it.
        var picked = text.isEmpty ? [] : matcher.bestIndices(text, limit: 200)
        if let exact = all.firstIndex(where: { $0.tag == text }) {
            picked.removeAll { $0 == exact }
            picked.insert(exact, at: 0)
        }
        shown = picked.map { all[$0] }
        table.reloadData()
        if !shown.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
        table.scrollRowToVisible(0)
        status.stringValue =
            text.isEmpty
            ? "\(all.count.formatted()) topics from Neovim and your plugins"
            : shown.isEmpty ? "No matching topic" : "↩ open · ⌘↩ open beside · esc close"
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)): open(beside: false)
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 36, event.modifierFlags.contains(.command) {
            open(beside: true)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func move(_ step: Int) {
        guard !shown.isEmpty else { return }
        let next = max(0, min(shown.count - 1, table.selectedRow + step))
        table.selectRowIndexes([next], byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    @objc private func chooseClicked() { open(beside: false) }

    private func open(beside: Bool) {
        guard shown.indices.contains(table.selectedRow) else { return NSSound.beep() }
        let topic = shown[table.selectedRow]
        let choose = choose
        close { choose(topic, beside) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let topic = shown[row]
        let text = NSMutableAttributedString(
            string: topic.tag,
            attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
        text.append(
            NSAttributedString(
                string: "  " + topic.file,
                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        let label = NSTextField(labelWithAttributedString: text)
        label.lineBreakMode = .byTruncatingTail
        label.frame = CGRect(x: 10, y: 4, width: tableView.bounds.width - 20, height: 18)
        label.autoresizingMask = [.width]
        let cell = NSTableCellView()
        cell.addSubview(label)
        cell.setAccessibilityLabel("\(topic.tag), \(topic.file)")
        return cell
    }
}
