import AppKit
import PicoVimCore
import PicoVimMac
import PicoVimPresentation
import UniformTypeIdentifiers

/// A Telescope or Snacks picker drawn natively: its prompt as a search field,
/// its results as a list and its previewer's text beside them. The plugin
/// still finds, sorts and acts: typing replaces its prompt, moving selects its
/// entry, and Return, Escape and Control keys go to its prompt, so its own
/// and the user's mappings run.
@MainActor
final class PickerPanel: OverlayPanel, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    var setPrompt: (String) -> Void = { _ in }
    var select: (Int) -> Void = { _ in }
    /// Keys in Neovim notation, for the picker's prompt.
    var sendKeys: (String) -> Void = { _ in }
    /// Closes the picker when PicoVim closes this panel for another one.
    var abandon: () -> Void = {}

    private(set) var snapshot: PickerSnapshot
    private let header = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let field = NSSearchField()
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private let preview = NSTextView()
    private let previewScroll = NSScrollView()
    private var monitor: Any?
    /// The prompt as the user typed it, so a slower echo does not overwrite it.
    private var typed: String?

    init(_ snapshot: PickerSnapshot) {
        self.snapshot = snapshot
        super.init()
        header.font = .boldSystemFont(ofSize: 13)
        header.lineBreakMode = .byTruncatingTail
        count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        count.textColor = .secondaryLabelColor
        count.alignment = .right
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .tertiaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.focusRingType = .none
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry")))
        table.headerView = nil
        table.rowHeight = 24
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(choose)
        table.setAccessibilityLabel("Picker results")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        preview.isEditable = false
        preview.isSelectable = true
        preview.drawsBackground = false
        preview.textColor = .labelColor  // a text view starts with fixed black
        preview.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        preview.textContainerInset = NSSize(width: 6, height: 6)
        preview.textContainer?.widthTracksTextView = false
        preview.textContainer?.containerSize = NSSize(width: 10_000, height: CGFloat.greatestFiniteMagnitude)
        preview.isHorizontallyResizable = true
        preview.isVerticallyResizable = true
        // Made with no frame, it could otherwise never grow to show anything.
        preview.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        preview.setAccessibilityLabel("Preview")
        previewScroll.documentView = preview
        previewScroll.drawsBackground = false
        previewScroll.hasVerticalScroller = true
        previewScroll.hasHorizontalScroller = true
        for view in [header, count, field, scroll, previewScroll, hint] { addSubview(view) }
        show(snapshot)
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 1000, height: 560, focus: field, editorFocus: editorFocus)
        // Control and Option keys go to the picker, where its mappings are.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.window === event.window, self.superview != nil else { return event }
            let flags = event.modifierFlags.intersection([.control, .option, .command])
            // In the prompt's Normal mode, letters are the picker's commands too.
            let command =
                self.snapshot.normal && flags.isEmpty
                && event.characters?.unicodeScalars.first.map {
                    $0.value > 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value)
                } == true
            guard flags.contains(.control) || flags == .option || command else { return event }
            guard case .notation(let keys) = KeyboardAdapter.stroke(event).route(optionAsMeta: true) else {
                return event
            }
            self.sendKeys(keys)
            return nil
        }
    }

    override func willClose() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if !snapshot.closed { abandon() }
    }

    /// Whether `show` ran at least once.
    private var filled = false

    /// Takes a new snapshot of the same picker.
    func show(_ snapshot: PickerSnapshot) {
        // Moving the selection changes neither the rows nor, at first, the preview.
        let old = self.snapshot
        self.snapshot = snapshot
        guard !snapshot.closed else { return }
        header.stringValue = snapshot.title.isEmpty ? snapshot.source.capitalized : snapshot.title
        let marked = snapshot.entries.count(where: \.marked)
        count.stringValue =
            (marked > 0 ? "\(marked) marked · " : "")
            + (snapshot.all > snapshot.total ? "\(snapshot.total) of \(snapshot.all)" : "\(snapshot.total)")
        hint.stringValue =
            snapshot.normal
            ? "Normal mode: letters are commands · i types again · esc close"
            : "↩ open · ⇥ mark · esc close"
        if typed == nil || typed == snapshot.prompt {
            typed = nil
            if field.stringValue != snapshot.prompt { field.stringValue = snapshot.prompt }
        }
        if !filled || old.entries != snapshot.entries || old.prompt != snapshot.prompt { table.reloadData() }
        if let selected = snapshot.selected {
            table.selectRowIndexes([selected], byExtendingSelection: false)
            table.scrollRowToVisible(selected)
        } else {
            table.deselectAll(nil)
        }
        if !filled || old.preview != snapshot.preview {
            preview.string = snapshot.preview.joined(separator: "\n")
            preview.scrollToBeginningOfDocument(nil)
        }
        filled = true
    }

    var rows: [String] { snapshot.entries.map(\.text) }

    // MARK: Input

    func controlTextDidChange(_ notification: Notification) {
        typed = field.stringValue
        setPrompt(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)): move(10)
        case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)): move(-10)
        case #selector(NSResponder.insertNewline(_:)): sendKeys("<CR>")
        case #selector(NSResponder.insertTab(_:)): sendKeys("<Tab>")
        case #selector(NSResponder.insertBacktab(_:)): sendKeys("<S-Tab>")
        // The picker closes from its own mappings, which then close this panel.
        case #selector(NSResponder.cancelOperation(_:)): sendKeys("<Esc>")
        default: return false
        }
        return true
    }

    override func cancelOperation(_ sender: Any?) { sendKeys("<Esc>") }

    private func move(_ change: Int) {
        guard !snapshot.entries.isEmpty else { return }
        let current = snapshot.selected ?? -1
        let next = max(0, min(snapshot.entries.count - 1, current + change))
        table.selectRowIndexes([next], byExtendingSelection: false)
        table.scrollRowToVisible(next)
        select(next)
    }

    @objc private func choose() {
        guard table.clickedRow >= 0 else { return }
        select(table.clickedRow)
        sendKeys("<CR>")
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // Clicks select through the picker; keyboard moves already did.
        guard table.selectedRow >= 0, table.selectedRow != snapshot.selected, NSApp.currentEvent?.type == .leftMouseDown
        else { return }
        select(table.selectedRow)
        window?.makeFirstResponder(field)
    }

    // MARK: Layout and rows

    override func layout() {
        super.layout()
        let listWidth = floor(bounds.width * 0.45)
        header.frame = CGRect(x: 16, y: 12, width: listWidth - 190, height: 18)
        count.frame = CGRect(x: listWidth - 176, y: 13, width: 166, height: 16)
        layoutNote(hint)
        field.frame = CGRect(x: 12, y: 36, width: listWidth - 18, height: 26)
        scroll.frame = CGRect(x: 6, y: 68, width: listWidth - 6, height: bounds.height - 68 - 30)
        table.tableColumns.first?.width = scroll.contentSize.width
        previewScroll.frame = CGRect(
            x: listWidth + 6, y: 12, width: bounds.width - listWidth - 18, height: bounds.height - 12 - 30)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { snapshot.entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard snapshot.entries.indices.contains(row) else { return nil }
        let entry = snapshot.entries[row]
        let text = NSMutableAttributedString(
            string: entry.text,
            attributes: [
                .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
            ])
        // What was typed, where it stands whole; the plugin's own fuzzy matching stays its own.
        for word in snapshot.prompt.split(separator: " ") {
            let found = (entry.text as NSString).range(of: String(word), options: .caseInsensitive)
            guard found.location != NSNotFound else { continue }
            text.addAttributes(
                [.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.controlAccentColor], range: found)
        }
        let label = NSTextField(labelWithAttributedString: text)
        label.lineBreakMode = .byTruncatingMiddle
        let cell = NSTableCellView()
        var left: CGFloat = 8
        if entry.marked || !entry.path.isEmpty {
            let type = UTType(filenameExtension: (entry.path as NSString).pathExtension) ?? .data
            let image =
                entry.marked
                ? NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Marked")
                : NSWorkspace.shared.icon(for: type)
            let icon = NSImageView(image: image ?? NSImage())
            icon.contentTintColor = .controlAccentColor
            icon.frame = CGRect(x: 8, y: 4, width: 16, height: 16)
            cell.addSubview(icon)
            left = 30
        }
        label.frame = CGRect(x: left, y: 3, width: tableView.bounds.width - left - 8, height: 17)
        label.autoresizingMask = [.width]
        cell.addSubview(label)
        cell.setAccessibilityLabel(entry.text + (entry.marked ? ", marked" : ""))
        return cell
    }
}
