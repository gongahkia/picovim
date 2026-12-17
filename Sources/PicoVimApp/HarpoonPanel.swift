import AppKit
import PicoVimCore
import PicoVimPresentation

/// ⌥⌘P: Harpoon 2's pinned files. Harpoon keeps the list and opens the
/// files; this shows it and sends each change through Harpoon, so the
/// user's own Harpoon mappings see the same order. 1–9 or Return opens,
/// dragging or ⌥↑↓ reorders, Delete unpins, ⌘D pins the current file.
@MainActor
final class HarpoonPanel: OverlayPanel, NSTableViewDataSource, NSTableViewDelegate {
    var load: () async -> HarpoonList? = { nil }
    /// Runs an action through Harpoon; an error to show, or nil.
    var run: (HarpoonAction) async -> String? = { _ in nil }

    private static let row = NSPasteboard.PasteboardType("io.github.gongahkia.picovim.harpoon-row")
    private let header = NSTextField(labelWithString: "Harpoon")
    private let note = NSTextField(labelWithString: "")
    private let pin = NSButton(title: "Pin This File", target: nil, action: nil)
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private(set) var list = HarpoonList()

    override init() {
        super.init()
        header.font = .boldSystemFont(ofSize: 13)
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        pin.bezelStyle = .rounded
        pin.target = self
        pin.action = #selector(pinCurrent)
        pin.keyEquivalent = "d"
        pin.keyEquivalentModifierMask = .command
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file")))
        table.headerView = nil
        table.rowHeight = 36
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(choose)
        table.onEscape = { [weak self] in self?.close() }
        table.onReturn = { [weak self] in self?.choose() }
        table.onKey = { [weak self] event in self?.handle(event) ?? false }
        table.allowsTypeSelect = false
        table.registerForDraggedTypes([Self.row])
        table.draggingDestinationFeedbackStyle = .gap
        table.setAccessibilityLabel("Harpoon files")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        for view in [header, note, pin, scroll] { addSubview(view) }
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 520, height: 360, focus: table, editorFocus: editorFocus)
        reload(select: nil)
    }

    private func reload(select slot: Int?) {
        Task { [weak self] in
            guard let self else { return }
            guard let list = await self.load() else {
                self.note.stringValue = "Neovim could not read Harpoon."
                return
            }
            self.show(list, select: slot)
        }
    }

    /// Fills the list, selecting `slot` or else the current file; for tests too.
    func show(_ list: HarpoonList, select slot: Int? = nil) {
        self.list = list
        table.reloadData()
        pin.isEnabled = list.loaded
        if !list.loaded {
            note.stringValue = "Harpoon 2 is not installed. Switch this panel off in Settings ▸ Native UI."
        } else if list.entries.isEmpty {
            note.stringValue = "Nothing pinned yet. ⌘D pins the current file."
        } else {
            note.stringValue = "1–9 or Return opens · drag or ⌥↑↓ reorders · Delete unpins · ⌘D pins"
        }
        let wanted = slot ?? list.current
        let row = list.entries.firstIndex { $0.slot == wanted } ?? 0
        if list.entries.indices.contains(row) {
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
    }

    private var selected: HarpoonList.Entry? {
        list.entries.indices.contains(table.selectedRow) ? list.entries[table.selectedRow] : nil
    }

    @objc private func choose() {
        guard let entry = selected else { return }
        open(entry.slot)
    }

    private func open(_ slot: Int) {
        close()
        let run = run
        Task { _ = await run(.select(slot)) }
    }

    @objc private func pinCurrent() { apply(.addCurrent, select: nil) }

    private func apply(_ action: HarpoonAction, select slot: Int?) {
        Task { [weak self] in
            guard let self else { return }
            if let error = await self.run(action) { self.note.stringValue = error } else { self.reload(select: slot) }
        }
    }

    /// Moves the entry at `from` to `to` (row indices) and saves the order.
    private func move(from: Int, to: Int) {
        guard list.entries.indices.contains(from), list.entries.indices.contains(to), from != to else { return }
        var slots = list.entries.map(\.slot)
        let slot = slots.remove(at: from)
        slots.insert(slot, at: to)
        // Harpoon renumbers from 1 in the new order.
        apply(.reorder(slots), select: to + 1)
    }

    /// Delete, ⌥↑↓ and 1–9 in the list; false leaves the key to the table.
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let row = table.selectedRow
        switch (event.keyCode, flags) {
        case (51, []), (117, []):
            if let entry = selected { apply(.remove(entry.slot), select: nil) }
        case (126, [.option]): move(from: row, to: row - 1)
        case (125, [.option]): move(from: row, to: row + 1)
        default:
            guard flags.isEmpty, let digit = event.characters.flatMap(Int.init), (1...9).contains(digit),
                list.entries.contains(where: { $0.slot == digit })
            else { return false }
            open(digit)
        }
        return true
    }

    override func layout() {
        super.layout()
        let width = pin.fittingSize.width + 8
        pin.frame = CGRect(x: bounds.width - width - 12, y: 10, width: width, height: 28)
        header.frame = CGRect(x: 16, y: 12, width: pin.frame.minX - 28, height: 18)
        note.frame = CGRect(x: 16, y: 32, width: bounds.width - 32, height: 16)
        scroll.frame = CGRect(x: 6, y: 54, width: bounds.width - 12, height: bounds.height - 60)
        table.tableColumns.first?.width = scroll.contentSize.width
    }

    // MARK: Rows

    func numberOfRows(in tableView: NSTableView) -> Int { list.entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard list.entries.indices.contains(row) else { return nil }
        let entry = list.entries[row]
        let cell = NSTableCellView()
        let current = entry.slot == list.current
        let name = (entry.text as NSString).lastPathComponent
        let folder = (entry.text as NSString).deletingLastPathComponent
        let title = NSTextField(labelWithString: "\(entry.slot)  \(name.isEmpty ? entry.text : name)")
        title.font = .monospacedSystemFont(ofSize: 12, weight: current ? .bold : .regular)
        let place = [folder, entry.line > 0 ? "line \(entry.line)" : ""].filter { !$0.isEmpty }
        let detail = NSTextField(labelWithString: place.joined(separator: " · "))
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        for (label, y) in [(title, 18.0), (detail, 2.0)] {
            label.lineBreakMode = .byTruncatingMiddle
            label.frame = CGRect(x: 12, y: y, width: tableView.bounds.width - 24, height: 16)
            label.autoresizingMask = [.width]
            cell.addSubview(label)
        }
        cell.setAccessibilityLabel("\(entry.slot), \(entry.text)\(current ? ", current file" : "")")
        return cell
    }

    // MARK: Dragging to reorder

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        let item = NSPasteboardItem()
        item.setString(String(row), forType: Self.row)
        return item
    }

    func tableView(
        _ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
        proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === table else { return [] }
        tableView.setDropRow(row, dropOperation: .above)
        return .move
    }

    func tableView(
        _ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
        dropOperation: NSTableView.DropOperation
    ) -> Bool {
        guard let text = info.draggingPasteboard.string(forType: Self.row), let from = Int(text) else { return false }
        // Dropping above `row` lands before it; past the dragged row, one less.
        move(from: from, to: row > from ? row - 1 : row)
        return true
    }
}
