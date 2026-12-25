import AppKit
import PicoVimCore
import PicoVimPresentation

/// ⇧⌘O and ⌘T: symbols from the language server, the current file's
/// outline or the whole project's. Return jumps through Neovim's own LSP
/// handling, so `<C-o>` comes back.
@MainActor
final class SymbolPanel: OverlayPanel, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    enum Scope { case document, workspace }

    var load: (Scope, String) async -> SymbolResult = { _, _ in SymbolResult() }
    var choose: (Symbol) -> Void = { _ in }

    private let scope: Scope
    private let field = NSTextField()
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private let status = NSTextField(labelWithString: "")
    private var all: [Symbol] = []
    private var shown: [Symbol] = []
    private var matcher = FileMatcher(paths: [])
    private var querying: Task<Void, Never>?

    init(scope: Scope) {
        self.scope = scope
        super.init()
        field.placeholderString = scope == .document ? "Go to symbol in this file" : "Go to symbol in the project"
        field.font = .systemFont(ofSize: 15)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.setAccessibilityLabel(field.placeholderString)
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("symbol")))
        table.headerView = nil
        table.rowHeight = 28
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(chooseClicked)
        table.refusesFirstResponder = true
        table.onEscape = { [weak self] in self?.close() }
        table.setAccessibilityLabel("Symbols")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .tertiaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        for view in [field, scroll, status] as [NSView] { addSubview(view) }
        status.stringValue = scope == .document ? "Asking the language server…" : "Type to search the project"
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 600, height: 440, focus: field, editorFocus: editorFocus)
        if scope == .document { query(after: .zero) }
    }

    override func willClose() { querying?.cancel() }

    override func layout() {
        super.layout()
        field.frame = CGRect(x: 16, y: 14, width: bounds.width - 32, height: 22)
        scroll.frame = CGRect(x: 6, y: 46, width: bounds.width - 12, height: bounds.height - 46 - 26)
        table.tableColumns.first?.width = scroll.contentSize.width
        status.frame = CGRect(x: 16, y: bounds.height - 22, width: bounds.width - 32, height: 16)
    }

    func controlTextDidChange(_ notification: Notification) {
        // The outline is filtered here; the project is asked again.
        if scope == .document { filter() } else { query(after: .milliseconds(150)) }
    }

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

    private func query(after delay: Duration) {
        querying?.cancel()
        let text = field.stringValue
        if scope == .workspace && text.isEmpty {
            show([], note: "Type to search the project")
            return
        }
        querying = Task { @MainActor [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let self, !Task.isCancelled else { return }
            let result = await self.load(self.scope, text)
            guard !Task.isCancelled else { return }
            self.all = result.symbols
            self.matcher = FileMatcher(paths: result.symbols.map(\.name))
            self.filter(note: result.error, truncated: result.truncated)
        }
    }

    private func filter(note: String = "", truncated: Bool = false) {
        let text = field.stringValue
        // The outline keeps its order and nesting until you type.
        let picked =
            text.isEmpty && scope == .document
            ? Array(all.indices) : matcher.bestIndices(text, limit: 300)
        show(picked.map { all[$0] }, note: note, truncated: truncated)
    }

    private func show(_ symbols: [Symbol], note: String, truncated: Bool = false) {
        shown = symbols
        table.reloadData()
        if !shown.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
        table.scrollRowToVisible(0)
        if !note.isEmpty {
            status.stringValue = note
        } else {
            let count = "\(shown.count)\(truncated ? "+" : "") symbol\(shown.count == 1 ? "" : "s")"
            status.stringValue = count + "   ↩ go · esc close"
        }
        // The whole outline is known here; a project search would make the field jump as you type.
        if scope == .document { fit(scroll) }
    }

    private func move(_ step: Int) {
        guard !shown.isEmpty else { return }
        let next = max(0, min(shown.count - 1, table.selectedRow + step))
        table.selectRowIndexes([next], byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    @objc private func chooseClicked() {
        let row = table.selectedRow
        guard row >= 0, row < shown.count else { return NSSound.beep() }
        let symbol = shown[row]
        let choose = choose
        close { choose(symbol) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let view = tableView.makeView(withIdentifier: SymbolRow.identifier, owner: nil) as? SymbolRow ?? SymbolRow()
        let indent = field.stringValue.isEmpty && scope == .document
        view.show(shown[row], indent: indent, showPath: scope == .workspace)
        return view
    }
}

@MainActor
private final class SymbolRow: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SymbolRow")
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var indent: CGFloat = 0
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

    func show(_ symbol: Symbol, indent nested: Bool, showPath: Bool) {
        indent = nested ? CGFloat(min(symbol.depth, 8)) * 14 : 0
        let letter = symbol.kindName.first.map { String($0).lowercased() } ?? "s"
        icon.image = NSImage(systemSymbolName: "\(letter).square", accessibilityDescription: symbol.kindName)
        icon.contentTintColor = Self.tint(symbol.kind)
        let text = NSMutableAttributedString(
            string: symbol.name,
            attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
        var detail = [symbol.detail, symbol.container].filter { !$0.isEmpty }.joined(separator: " · ")
        if showPath { detail += (detail.isEmpty ? "" : "  ") + "\(symbol.path):\(symbol.line + 1)" }
        if !detail.isEmpty {
            text.append(
                NSAttributedString(
                    string: "  " + detail,
                    attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        label.attributedStringValue = text
        setAccessibilityLabel("\(symbol.kindName) \(symbol.name) \(detail)")
        needsLayout = true
    }

    static func tint(_ kind: Int) -> NSColor {
        switch kind {
        case 5, 10, 11, 23, 26: .systemOrange  // types
        case 6, 9, 12: .systemPurple  // callables
        case 7, 8, 13, 14, 22: .systemBlue  // values
        default: .secondaryLabelColor
        }
    }

    override func layout() {
        super.layout()
        icon.frame = CGRect(x: 10 + indent, y: (bounds.height - 16) / 2, width: 16, height: 16)
        label.frame = CGRect(
            x: 32 + indent, y: (bounds.height - 17) / 2, width: max(0, bounds.width - 40 - indent), height: 17)
    }
}

/// A long `vim.ui.select` list, filtered as you type. Short ones use a menu
/// at the cursor instead.
@MainActor
final class ChoicePanel: OverlayPanel, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    /// Called exactly once: a 1-based index, or nil.
    var answered: (Int?) -> Void = { _ in }

    private let request: SelectRequest
    /// Neovim's number for each item, shown and accepted as typed text.
    private let numbers: [Int]
    private let field = NSTextField()
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private let matcher: FileMatcher
    private var shown: [Int] = []
    private var answer: Int?

    init(_ request: SelectRequest, numbers: [Int] = []) {
        self.request = request
        self.numbers = numbers
        matcher = FileMatcher(paths: request.items)
        super.init()
        field.placeholderString = request.prompt.isEmpty ? "Choose" : request.prompt
        field.font = .systemFont(ofSize: 15)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.setAccessibilityLabel(field.placeholderString)
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("choice")))
        table.headerView = nil
        table.rowHeight = 26
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(chooseClicked)
        table.refusesFirstResponder = true
        table.onEscape = { [weak self] in self?.close() }
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        addSubview(field)
        addSubview(scroll)
        shown = Array(request.items.indices)
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 560, height: 400, focus: field, editorFocus: editorFocus)
        table.reloadData()
        if !shown.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
        fit(scroll)
    }

    override func willClose() { answered(answer) }

    override func layout() {
        super.layout()
        field.frame = CGRect(x: 16, y: 14, width: bounds.width - 32, height: 22)
        scroll.frame = CGRect(x: 6, y: 46, width: bounds.width - 12, height: bounds.height - 52)
        table.tableColumns.first?.width = scroll.contentSize.width
    }

    func controlTextDidChange(_ notification: Notification) {
        let typed = Int(field.stringValue)
        shown =
            field.stringValue.isEmpty
            ? Array(request.items.indices)
            : typed != nil && !numbers.isEmpty
                ? numbers.indices.filter { numbers[$0] == typed }
                : matcher.bestIndices(field.stringValue, limit: request.items.count)
        table.reloadData()
        if !shown.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            let step = selector == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            guard !shown.isEmpty else { return true }
            let next = max(0, min(shown.count - 1, table.selectedRow + step))
            table.selectRowIndexes([next], byExtendingSelection: false)
            table.scrollRowToVisible(next)
        case #selector(NSResponder.insertNewline(_:)): chooseClicked()
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    @objc private func chooseClicked() {
        let row = table.selectedRow
        guard row >= 0, row < shown.count else { return NSSound.beep() }
        answer = shown[row] + 1
        close()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let label = NSTextField(labelWithString: request.items[shown[row]])
        label.lineBreakMode = .byTruncatingTail
        let cell = NSTableCellView()
        cell.addSubview(label)
        var left: CGFloat = 10
        if !numbers.isEmpty {
            let number = NSTextField(labelWithString: String(numbers[shown[row]]))
            number.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            number.textColor = .secondaryLabelColor
            number.alignment = .right
            number.frame = CGRect(x: 6, y: 5, width: 28, height: 16)
            cell.addSubview(number)
            left = 42
        }
        label.frame = CGRect(x: left, y: 4, width: tableView.bounds.width - left - 10, height: 18)
        label.autoresizingMask = [.width]
        return cell
    }
}

/// `vim.ui.input` as a field beside the cursor, such as the new name for a
/// rename. Return answers, Escape or clicking away cancels.
@MainActor
final class PromptPopover: NSObject, NSPopoverDelegate, NSTextFieldDelegate {
    private let popover = NSPopover()
    private let field = NSTextField()
    private var answered: ((String?) -> Void)?
    private var answer: String?

    init(_ request: InputRequest, answered: @escaping (String?) -> Void) {
        self.answered = answered
        super.init()
        let label = NSTextField(labelWithString: request.prompt.trimmingCharacters(in: .whitespaces))
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        field.stringValue = request.text
        field.delegate = self
        field.setAccessibilityLabel(request.prompt.isEmpty ? "Input" : request.prompt)
        let width = max(240, min(480, CGFloat(request.text.count) * 8 + 80))
        let content = NSView(frame: CGRect(x: 0, y: 0, width: width + 24, height: label.stringValue.isEmpty ? 46 : 66))
        var y: CGFloat = 12
        field.frame = CGRect(x: 12, y: y, width: width, height: 22)
        content.addSubview(field)
        y += 28
        if !label.stringValue.isEmpty {
            label.frame = CGRect(x: 12, y: y, width: width, height: 16)
            content.addSubview(label)
        }
        let controller = NSViewController()
        controller.view = content
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.delegate = self
    }

    func show(at rect: CGRect, in view: NSView) {
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)
        popover.contentViewController?.view.window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            answer = field.stringValue
            popover.performClose(nil)
        case #selector(NSResponder.cancelOperation(_:)):
            popover.performClose(nil)
        default: return false
        }
        return true
    }

    func popoverDidClose(_ notification: Notification) {
        answered?(answer)
        answered = nil
    }
}

/// `vim.ui.input` for the word under the cursor, such as a rename: a field
/// in the editor's own font laid over that word, so the name is edited in
/// place. Return answers; Escape or leaving the field cancels.
@MainActor
final class InlinePromptField: NSTextField, NSTextFieldDelegate {
    private var answered: ((String?) -> Void)?
    private var answer: String?
    private var cell0 = CGSize(width: 8, height: 16)
    private var minimumCells = 1

    init(_ request: InputRequest, answered: @escaping (String?) -> Void) {
        self.answered = answered
        super.init(frame: .zero)
        stringValue = request.text
        isBordered = false
        isBezeled = false
        drawsBackground = true
        backgroundColor = .textBackgroundColor
        focusRingType = .exterior
        wantsLayer = true
        layer?.cornerRadius = 3
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        delegate = self
        let prompt = request.prompt.trimmingCharacters(in: .whitespaces)
        placeholderString = prompt
        toolTip = prompt.isEmpty ? nil : "\(prompt) Return to confirm, Escape to cancel"
        setAccessibilityLabel(prompt.isEmpty ? "Input" : prompt)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Lays the field over the word, whose cells are `word` in `view`.
    func show(over word: CGRect, cells: Int, in view: NSView, font: NSFont, cell: CGSize) {
        self.font = font
        cell0 = cell
        minimumCells = cells
        let origin = CGPoint(x: word.minX - 3, y: word.minY - 2)
        frame = CGRect(origin: origin, size: CGSize(width: 0, height: cell.height + 4))
        fit()
        // Keep the whole field inside the editor.
        if frame.maxX > view.bounds.maxX { frame.origin.x = max(0, view.bounds.maxX - frame.width) }
        frame.origin.x = max(0, frame.origin.x)
        view.addSubview(self)
        window?.makeFirstResponder(self)
        currentEditor()?.selectAll(nil)
    }

    private func fit() {
        let cells = max(minimumCells, stringValue.count) + 2
        frame.size.width = CGFloat(cells) * cell0.width + 6
    }

    func controlTextDidChange(_ obj: Notification) { fit() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            finish(stringValue)
        case #selector(NSResponder.cancelOperation(_:)):
            finish(nil)
        default: return false
        }
        return true
    }

    /// Clicking elsewhere cancels, as clicking away from a popover does.
    func controlTextDidEndEditing(_ obj: Notification) { finish(answer) }

    private func finish(_ text: String?) {
        guard let answered else { return }
        self.answered = nil
        answer = text
        removeFromSuperview()
        answered(text)
    }
}

/// A short `vim.ui.select` list as a menu at the cursor; 1 to 9 pick.
@MainActor
final class ChoiceMenu: NSObject {
    private var chosen: Int?

    func choose(_ request: SelectRequest, at point: CGPoint, in view: NSView) -> Int? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let title = request.prompt.trimmingCharacters(in: CharacterSet(charactersIn: ": "))
        if !title.isEmpty {
            let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            menu.addItem(.separator())
        }
        for (index, text) in request.items.enumerated() {
            let item = NSMenuItem(
                title: text, action: #selector(picked(_:)), keyEquivalent: index < 9 ? String(index + 1) : "")
            item.keyEquivalentModifierMask = []
            item.target = self
            item.tag = index + 1
            menu.addItem(item)
        }
        chosen = nil
        menu.popUp(positioning: nil, at: point, in: view)
        return chosen
    }

    @objc private func picked(_ sender: NSMenuItem) { chosen = sender.tag }
}
