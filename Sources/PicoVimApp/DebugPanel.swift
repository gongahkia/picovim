import AppKit
import PicoVimCore
import PicoVimPresentation

/// ⇧⌘Y: a paused nvim-dap session's variables and call stack, read from
/// nvim-dap's own session. Return or → expands a variable, ← folds it;
/// in Call Stack, Return makes a frame current as nvim-dap's frames list
/// does, and the variables follow. ⌘C copies a value.
@MainActor
final class DebugPanel: OverlayPanel, NSTableViewDataSource, NSTableViewDelegate {
    enum Section: Int { case variables, stack }

    var load: () async -> DebugInspection? = { nil }
    var children: (Int) async -> [DebugInspection.Variable] = { _ in [] }
    /// Makes a frame current; an error to show, or nil.
    var selectFrame: (Int) async -> String? = { _ in nil }

    private struct Row {
        var title: String
        var detail: String
        var depth: Int
        var reference: Int
        var expanded = false
        var header = false
        var value = ""
    }

    private let sections = NSSegmentedControl(
        labels: ["Variables", "Call Stack"], trackingMode: .selectOne, target: nil, action: nil)
    private let note = NSTextField(labelWithString: "")
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private(set) var inspection = DebugInspection()
    private(set) var section = Section.variables
    private var rows: [Row] = []

    override init() {
        super.init()
        sections.selectedSegment = 0
        sections.target = self
        sections.action = #selector(sectionChanged)
        sections.setAccessibilityLabel("Variables or call stack")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item")))
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(choose)
        table.allowsTypeSelect = false
        table.onEscape = { [weak self] in self?.close() }
        table.onReturn = { [weak self] in self?.choose() }
        table.onCopy = { [weak self] in self?.copyValue() }
        table.onKey = { [weak self] event in self?.handle(event) ?? false }
        table.setAccessibilityLabel("Debug variables")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        for view in [sections, note, scroll] { addSubview(view) }
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 600, height: 460, focus: table, editorFocus: editorFocus)
        reload()
    }

    /// Reads the session again, as after a step; keeps expanded variables
    /// only while the frame is the same.
    func reload() {
        Task { [weak self] in
            guard let self, let inspection = await self.load() else { return }
            self.show(inspection)
        }
    }

    /// Fills the lists; for tests too.
    func show(_ inspection: DebugInspection) {
        self.inspection = inspection
        rebuild()
    }

    private func rebuild() {
        switch section {
        case .variables:
            rows = []
            for scope in inspection.scopes {
                rows.append(Row(title: scope.name, detail: "", depth: 0, reference: scope.reference, header: true))
                rows += scope.variables.map { Self.row($0, depth: 1) }
            }
        case .stack:
            rows = inspection.frames.map { frame in
                let file = (frame.path as NSString).lastPathComponent
                return Row(
                    title: (frame.current ? "▶ " : "   ") + frame.name,
                    detail: file.isEmpty ? "" : "\(file):\(frame.line)", depth: 0, reference: frame.id)
            }
        }
        table.reloadData()
        let selected =
            section == .stack
            ? inspection.frames.firstIndex(where: \.current) ?? 0 : rows.firstIndex { !$0.header } ?? 0
        if rows.indices.contains(selected) { table.selectRowIndexes([selected], byExtendingSelection: false) }
        updateNote()
    }

    private static func row(_ variable: DebugInspection.Variable, depth: Int) -> Row {
        let type = variable.type.isEmpty ? "" : "  \(variable.type)"
        return Row(
            title: variable.name, detail: variable.value + type, depth: depth, reference: variable.reference,
            value: variable.value)
    }

    private func updateNote() {
        if !inspection.active {
            note.stringValue = "No debug session. Start one with your nvim-dap mapping or :DapContinue."
        } else if inspection.dapUI {
            note.stringValue = "nvim-dap-ui's panels are open and show the same."
        } else if !inspection.stopped {
            note.stringValue = "Running. Pause or wait for a breakpoint."
        } else {
            let thread = inspection.thread.isEmpty ? "" : "\(inspection.thread) · "
            note.stringValue =
                thread
                + (section == .variables ? "→ expands · ← folds · ⌘C copies" : "Return makes a frame current")
        }
    }

    @objc private func sectionChanged() {
        section = Section(rawValue: sections.selectedSegment) ?? .variables
        table.setAccessibilityLabel(section == .variables ? "Debug variables" : "Call stack")
        rebuild()
        window?.makeFirstResponder(table)
    }

    @objc private func choose() {
        let index = table.selectedRow
        guard rows.indices.contains(index) else { return }
        switch section {
        case .variables: toggle(index)
        case .stack:
            let id = rows[index].reference
            Task { [weak self] in
                guard let self else { return }
                if let error = await self.selectFrame(id) { self.note.stringValue = error } else { self.reload() }
            }
        }
    }

    /// Expands a variable with children, or folds it.
    private func toggle(_ index: Int, open: Bool? = nil) {
        guard section == .variables, rows.indices.contains(index), !rows[index].header, rows[index].reference > 0
        else { return }
        let row = rows[index]
        if row.expanded {
            guard open != true else { return }
            var end = index + 1
            while end < rows.count, rows[end].depth > row.depth { end += 1 }
            rows.removeSubrange((index + 1)..<end)
            rows[index].expanded = false
            table.reloadData()
            table.selectRowIndexes([index], byExtendingSelection: false)
            return
        }
        guard open != false else { return }
        Task { [weak self] in
            guard let self else { return }
            let found = await self.children(row.reference)
            // The list may have changed while Neovim answered.
            guard self.rows.indices.contains(index), self.rows[index].reference == row.reference,
                !self.rows[index].expanded
            else { return }
            self.rows[index].expanded = true
            self.rows.insert(contentsOf: found.map { Self.row($0, depth: row.depth + 1) }, at: index + 1)
            self.table.reloadData()
            self.table.selectRowIndexes([index], byExtendingSelection: false)
        }
    }

    /// → and ← open and fold variables.
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard section == .variables, flags.isEmpty else { return false }
        switch event.keyCode {
        case 124: toggle(table.selectedRow, open: true)
        case 123: toggle(table.selectedRow, open: false)
        default: return false
        }
        return true
    }

    private func copyValue() {
        guard rows.indices.contains(table.selectedRow) else { return }
        let row = rows[table.selectedRow]
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(section == .variables ? row.value : row.detail, forType: .string)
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

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        rows.indices.contains(row) && rows[row].header
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows.indices.contains(row) && !rows[row].header
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { 22 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let item = rows[row]
        let cell = NSTableCellView()
        let indent = CGFloat(max(0, item.depth - 1)) * 16 + 12
        let disclosure = item.reference > 0 && !item.header && section == .variables
        let marker = disclosure ? (item.expanded ? "▾ " : "▸ ") : (section == .variables && !item.header ? "   " : "")
        let title = NSTextField(labelWithString: marker + item.title)
        title.font =
            item.header
            ? .systemFont(ofSize: 11, weight: .semibold) : .monospacedSystemFont(ofSize: 12, weight: .regular)
        title.textColor = item.header ? .secondaryLabelColor : .labelColor
        // One width for every row, so values line up under each other.
        let titleWidth = max(120, 220 - indent)
        title.frame = CGRect(x: indent, y: 3, width: titleWidth, height: 16)
        title.lineBreakMode = .byTruncatingTail
        cell.addSubview(title)
        if !item.detail.isEmpty {
            let detail = NSTextField(labelWithString: item.detail)
            detail.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            detail.textColor = .secondaryLabelColor
            detail.lineBreakMode = .byTruncatingTail
            detail.frame = CGRect(
                x: indent + titleWidth + 8, y: 3, width: max(40, tableView.bounds.width - indent - titleWidth - 20),
                height: 16)
            detail.autoresizingMask = [.width]
            cell.addSubview(detail)
        }
        cell.setAccessibilityLabel(item.detail.isEmpty ? item.title : "\(item.title), \(item.detail)")
        return cell
    }
}
