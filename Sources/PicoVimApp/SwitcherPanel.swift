import AppKit
import PicoVimCore
import PicoVimPresentation

/// ⌃Tab: recent files, then the jump list, like ⌘Tab for places. Holding
/// Control, Tab moves down and ⇧Tab up; letting go of Control opens the
/// selection. Return, a click or a double-click open too; Escape cancels.
@MainActor
final class SwitcherPanel: OverlayPanel, NSTableViewDataSource, NSTableViewDelegate {
    enum Row: Equatable {
        case header(String)
        case file(RecentPlaces.File)
        case jump(RecentPlaces.Jump)
    }

    var open: (Row) -> Void = { _ in }

    private let table = KeyTable()
    private let scroll = NSScrollView()
    private(set) var rows: [Row] = []
    private var monitor: Any?
    /// Opened with Control down: letting go of it opens the selection.
    private var held: Bool

    init(_ places: RecentPlaces, held: Bool) {
        self.held = held
        super.init()
        if !places.files.isEmpty {
            rows.append(.header("Recent Files"))
            rows += places.files.map(Row.file)
        }
        if !places.jumps.isEmpty {
            rows.append(.header("Jump List"))
            rows += places.jumps.map(Row.jump)
        }
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("place")))
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.doubleAction = #selector(choose)
        table.onEscape = { [weak self] in self?.close() }
        table.onReturn = { [weak self] in self?.choose() }
        table.setAccessibilityLabel("Recent files and jumps")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        addSubview(scroll)
        // The current file is first, so start on the one before it, as ⌘Tab does.
        let selectable = rows.indices.filter { !isHeader($0) }
        let start =
            selectable.count > 1 && rows.indices.contains(1) && places.files.count > 1
            ? selectable[1] : selectable.first
        if let start { table.selectRowIndexes([start], byExtendingSelection: false) }
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 520, height: 440, focus: table, editorFocus: editorFocus)
        fit(scroll)
        if table.selectedRow >= 0 { table.scrollRowToVisible(table.selectedRow) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.superview != nil, event.window === self.window else { return event }
            if event.type == .flagsChanged {
                if self.held, !event.modifierFlags.contains(.control) {
                    self.held = false
                    self.choose()
                }
                return event
            }
            if event.keyCode == 48 {  // Tab
                self.advance(event.modifierFlags.contains(.shift) ? -1 : 1)
                return nil
            }
            return event
        }
    }

    override func willClose() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Moves the selection, skipping headers and wrapping round.
    func advance(_ step: Int) {
        let selectable = rows.indices.filter { !isHeader($0) }
        guard !selectable.isEmpty else { return }
        let position = selectable.firstIndex(of: table.selectedRow) ?? -1
        let next = selectable[(position + step + selectable.count) % selectable.count]
        table.selectRowIndexes([next], byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    var selected: Row? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

    private func isHeader(_ row: Int) -> Bool {
        if case .header = rows[row] { true } else { false }
    }

    @objc private func clicked() {
        // A single click opens only when Control was let go of already.
        if !held, NSApp.currentEvent?.clickCount == 1, table.clickedRow >= 0, !isHeader(table.clickedRow) {
            choose()
        }
    }

    @objc private func choose() {
        guard let row = selected, !isHeader(table.selectedRow) else { return close() }
        let open = open
        close()
        open(row)
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds.insetBy(dx: 6, dy: 8)
        table.tableColumns.first?.width = scroll.contentSize.width
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { isHeader(row) ? 24 : 38 }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { isHeader(row) }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { !isHeader(row) }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        func label(_ text: String, _ font: NSFont, _ color: NSColor, y: CGFloat) {
            let field = NSTextField(labelWithString: text)
            field.font = font
            field.textColor = color
            field.lineBreakMode = .byTruncatingMiddle
            field.frame = CGRect(x: 12, y: y, width: tableView.bounds.width - 24, height: 16)
            field.autoresizingMask = [.width]
            cell.addSubview(field)
        }
        switch rows[row] {
        case .header(let title):
            label(title, .boldSystemFont(ofSize: 11), .secondaryLabelColor, y: 4)
            cell.setAccessibilityLabel(title)
        case .file(let file):
            let name = (file.path as NSString).lastPathComponent + (file.modified ? " •" : "")
            label(name, .systemFont(ofSize: 13), .labelColor, y: 19)
            let folder = (file.path as NSString).deletingLastPathComponent
            label(
                file.buffer == 0 ? "\(folder.isEmpty ? "." : folder) · not open" : folder.isEmpty ? "." : folder,
                .systemFont(ofSize: 11), .secondaryLabelColor, y: 3)
            cell.setAccessibilityLabel(file.path)
        case .jump(let jump):
            label(
                "\((jump.path as NSString).lastPathComponent):\(jump.line)", .systemFont(ofSize: 13), .labelColor, y: 19
            )
            let steps = jump.offset < 0 ? "\(-jump.offset) back" : "\(jump.offset) forward"
            label(
                jump.text.isEmpty ? steps : "\(steps) · \(jump.text)",
                .monospacedSystemFont(ofSize: 11, weight: .regular),
                .secondaryLabelColor, y: 3)
            cell.setAccessibilityLabel("\(jump.path) line \(jump.line), \(steps)")
        }
        return cell
    }
}
