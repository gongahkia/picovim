import AppKit
import PicoVimCore
import PicoVimPresentation

/// ⌥⌘Z: every state in the current file's undo history, newest first.
/// Moving through the list moves the file there with Neovim's `:undo`, so
/// you see each state as you go; Return or a double-click keeps it, Escape
/// goes back to where you started.
@MainActor
final class UndoHistoryPanel: OverlayPanel, NSTableViewDataSource, NSTableViewDelegate {
    var load: () async -> UndoHistory? = { nil }
    /// Moves the buffer to a change; returns an error to show, or nil.
    var jump: (_ sequence: Int, _ buffer: Int) async -> String? = { _, _ in nil }

    private let header = NSTextField(labelWithString: "Undo History")
    private let note = NSTextField(labelWithString: "")
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private var history: UndoHistory?
    /// Where the file was when the panel opened, for Escape.
    private var start: Int?
    private var kept = false
    private var moving: Task<Void, Never>?

    override init() {
        super.init()
        header.font = .boldSystemFont(ofSize: 13)
        header.lineBreakMode = .byTruncatingMiddle
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.stringValue = "↑↓ to step through · Return keeps · Escape goes back"
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("state")))
        table.headerView = nil
        table.rowHeight = 40
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(keep)
        table.onEscape = { [weak self] in self?.close() }
        table.onReturn = { [weak self] in self?.keep() }
        table.setAccessibilityLabel("Undo history")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        addSubview(header)
        addSubview(note)
        addSubview(scroll)
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 420, height: 460, focus: table, editorFocus: editorFocus)
        Task { [weak self] in
            guard let self else { return }
            guard let history = await self.load() else {
                self.header.stringValue = "Undo History"
                self.note.stringValue = "This buffer keeps no undo history."
                self.fit(self.scroll)
                return
            }
            self.show(history)
        }
    }

    /// Fills the list; for tests too.
    func show(_ history: UndoHistory) {
        self.history = history
        start = start ?? history.current
        let name = (history.name as NSString).lastPathComponent
        header.stringValue = name.isEmpty ? "Undo History" : "Undo History — \(name)"
        table.reloadData()
        if let row = history.states.firstIndex(where: { $0.sequence == history.current }) {
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
        fit(scroll)
    }

    var rows: [String] {
        guard let history else { return [] }
        return history.states.map { UndoText.title($0) + " — " + UndoText.detail($0, current: history.current) }
    }

    override func willClose() {
        moving?.cancel()
        guard !kept, let history, let start, history.current != start else { return }
        let jump = jump
        Task { _ = await jump(start, history.buffer) }
    }

    @objc private func keep() {
        kept = true
        close()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let history, history.states.indices.contains(table.selectedRow) else { return }
        let state = history.states[table.selectedRow]
        guard state.sequence != history.current else { return }
        let previous = moving
        moving = Task { [weak self, jump] in
            await previous?.value
            if let error = await jump(state.sequence, history.buffer) {
                self?.note.stringValue = error
                return
            }
            guard let self, !Task.isCancelled, let current = self.history else { return }
            self.history = UndoHistory(
                buffer: current.buffer, name: current.name, current: state.sequence, states: current.states)
            self.table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<current.states.count), columnIndexes: [0])
        }
    }

    override func layout() {
        super.layout()
        header.frame = CGRect(x: 16, y: 12, width: bounds.width - 32, height: 18)
        layoutNote(note)
        scroll.frame = CGRect(x: 6, y: 38, width: bounds.width - 12, height: bounds.height - 38 - 30)
        table.tableColumns.first?.width = scroll.contentSize.width
    }

    func numberOfRows(in tableView: NSTableView) -> Int { history?.states.count ?? 0 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let history, history.states.indices.contains(row) else { return nil }
        let state = history.states[row]
        let cell = NSTableCellView()
        let title = NSTextField(labelWithString: UndoText.title(state))
        title.font = state.sequence == history.current ? .boldSystemFont(ofSize: 13) : .systemFont(ofSize: 13)
        title.textColor = state.onPath ? .labelColor : .secondaryLabelColor
        let detail = NSTextField(labelWithString: UndoText.detail(state, current: history.current))
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        for (label, y) in [(title, 20.0), (detail, 4.0)] {
            label.lineBreakMode = .byTruncatingTail
            label.frame = CGRect(x: 12, y: y, width: tableView.bounds.width - 24, height: 16)
            label.autoresizingMask = [.width]
            cell.addSubview(label)
        }
        cell.setAccessibilityLabel(title.stringValue + ", " + detail.stringValue)
        return cell
    }
}
