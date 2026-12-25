import AppKit
import PicoVimCore
import PicoVimPresentation

/// ⌥⌘': the current buffer's marks, the global marks, every register that
/// holds something and the change list. Return jumps to a mark or change, or puts a register after the
/// cursor, through Neovim; Delete removes a mark; ⌘C copies a register.
@MainActor
final class MarksPanel: OverlayPanel, NSTableViewDataSource, NSTableViewDelegate {
    enum Section: Int { case marks, registers, changes }

    var load: () async -> MarksAndRegisters? = { nil }
    /// Runs a choice; an error to show, or nil.
    var jump: (String) async -> String? = { _ in nil }
    var change: (String) async -> String? = { _ in nil }
    var put: (String) async -> String? = { _ in nil }
    var delete: (String) async -> String? = { _ in nil }

    private let sections = NSSegmentedControl(
        labels: ["Marks", "Registers", "Changes"], trackingMode: .selectOne, target: nil, action: nil)
    private let note = NSTextField(labelWithString: "")
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private(set) var contents = MarksAndRegisters()
    private(set) var section = Section.marks

    override init() {
        super.init()
        sections.selectedSegment = 0
        sections.target = self
        sections.action = #selector(sectionChanged)
        sections.setAccessibilityLabel("Marks, registers or changes")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item")))
        table.headerView = nil
        table.rowHeight = 38
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(choose)
        table.onEscape = { [weak self] in self?.close() }
        table.onReturn = { [weak self] in self?.choose() }
        table.onCopy = { [weak self] in self?.copyRegister() }
        table.setAccessibilityLabel("Marks, registers and changes")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        for view in [sections, note, scroll] { addSubview(view) }
        updateNote()
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 560, height: 480, focus: table, editorFocus: editorFocus)
        reload()
    }

    private func reload() {
        Task { [weak self] in
            guard let self, let contents = await self.load() else { return }
            self.show(contents)
        }
    }

    /// Fills the list; for tests too.
    func show(_ contents: MarksAndRegisters, section: Section? = nil) {
        self.contents = contents
        if let section {
            self.section = section
            sections.selectedSegment = section.rawValue
        }
        table.reloadData()
        if numberOfRows(in: table) > 0 { table.selectRowIndexes([0], byExtendingSelection: false) }
        updateNote()
    }

    /// Each row's title and detail, for tests and VoiceOver.
    var rows: [(title: String, detail: String)] {
        switch section {
        case .marks:
            contents.marks.map { mark in
                let place = mark.local ? "line \(mark.line)" : "\(mark.path.isEmpty ? "?" : mark.path):\(mark.line)"
                return ("'\(mark.name)  \(place)", mark.text)
            }
        case .registers:
            contents.registers.map { register in
                let kind = register.linewise ? "lines" : register.type.hasPrefix("\u{16}") ? "block" : "text"
                let count = register.lines.count
                let title = "\"\(register.name)  \(count == 1 ? kind : "\(count) \(kind == "text" ? "lines" : kind)")"
                return (title, register.lines.prefix(3).joined(separator: " ⏎ "))
            }
        case .changes:
            contents.changes.map { ("line \($0.line)", $0.text.isEmpty ? "Empty line" : $0.text) }
        }
    }

    private func updateNote() {
        note.stringValue =
            switch section {
            case .marks: "Return jumps · Delete removes · Escape closes"
            case .registers: "Return puts after the cursor · ⌘C copies · Escape closes"
            case .changes: "Newest first · Return jumps · Escape closes"
            }
    }

    @objc private func sectionChanged() {
        section = Section(rawValue: sections.selectedSegment) ?? .marks
        show(contents)
        window?.makeFirstResponder(table)
    }

    private var selectedName: String? {
        let row = table.selectedRow
        switch section {
        case .marks: return contents.marks.indices.contains(row) ? contents.marks[row].name : nil
        case .registers: return contents.registers.indices.contains(row) ? contents.registers[row].name : nil
        case .changes: return contents.changes.indices.contains(row) ? String(contents.changes[row].index) : nil
        }
    }

    @objc private func choose() {
        guard let name = selectedName else { return }
        let action = section == .marks ? jump : section == .registers ? put : change
        close()
        Task { _ = await action(name) }
    }

    override func keyDown(with event: NSEvent) {
        if section == .marks, event.keyCode == 51 || event.keyCode == 117, let name = selectedName {
            Task { [weak self] in
                guard let self else { return }
                if let error = await self.delete(name) { self.note.stringValue = error } else { self.reload() }
            }
            return
        }
        super.keyDown(with: event)
    }

    private func copyRegister() {
        guard section == .registers, contents.registers.indices.contains(table.selectedRow) else { return }
        let register = contents.registers[table.selectedRow]
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(
            register.lines.joined(separator: "\n") + (register.linewise ? "\n" : ""), forType: .string)
    }

    override func layout() {
        super.layout()
        sections.frame = CGRect(x: 16, y: 12, width: sections.fittingSize.width, height: 24)
        note.frame = CGRect(
            x: sections.frame.maxX + 12, y: 16, width: bounds.width - sections.frame.maxX - 28, height: 16)
        scroll.frame = CGRect(x: 6, y: 44, width: bounds.width - 12, height: bounds.height - 50)
        table.tableColumns.first?.width = scroll.contentSize.width
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let rows = rows
        guard rows.indices.contains(row) else { return nil }
        let cell = NSTableCellView()
        let title = NSTextField(labelWithString: rows[row].title)
        title.font = .monospacedSystemFont(ofSize: 12, weight: .semibold)
        let detail = NSTextField(labelWithString: rows[row].detail)
        detail.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        detail.textColor = .secondaryLabelColor
        for (label, y) in [(title, 19.0), (detail, 3.0)] {
            label.lineBreakMode = .byTruncatingTail
            label.frame = CGRect(x: 12, y: y, width: tableView.bounds.width - 24, height: 16)
            label.autoresizingMask = [.width]
            cell.addSubview(label)
        }
        cell.setAccessibilityLabel(rows[row].title + ", " + rows[row].detail)
        return cell
    }
}
