import AppKit
import PicoVimCore
import PicoVimPresentation

/// ⌘; — every misspelling in the current file, with Neovim's suggestions.
/// Selecting a word shows it in the editor; Change (Return or a
/// double-click on a suggestion) replaces it as one undoable change, Learn
/// adds it to the spell file as `zg` does, Ignore accepts it as `zG` does.
@MainActor
final class SpellingPanel: OverlayPanel, NSTableViewDataSource, NSTableViewDelegate {
    var load: () async -> SpellingReport? = { nil }
    var suggest: (String) async -> [String] = { _ in [] }
    var reveal: (SpellingReport.Misspelling, Int) -> Void = { _, _ in }
    var apply: (SpellingChoice, SpellingReport.Misspelling, Int) async -> String? = { _, _, _ in nil }

    private let header = NSTextField(labelWithString: "Spelling")
    private let note = NSTextField(labelWithString: "")
    private let words = KeyTable()
    private let wordScroll = NSScrollView()
    private let suggestions = KeyTable()
    private let suggestionScroll = NSScrollView()
    private let change = NSButton(title: "Change", target: nil, action: nil)
    private let learn = NSButton(title: "Learn Spelling", target: nil, action: nil)
    private let ignore = NSButton(title: "Ignore", target: nil, action: nil)
    private(set) var report: SpellingReport?
    private(set) var guesses: [String] = []
    private var suggesting: Task<Void, Never>?

    override init() {
        super.init()
        header.font = .boldSystemFont(ofSize: 13)
        header.lineBreakMode = .byTruncatingMiddle
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        note.stringValue = "Checking…"
        for (table, scroll, label) in [
            (words, wordScroll, "Misspelled words"), (suggestions, suggestionScroll, "Suggestions"),
        ] {
            table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier(label)))
            table.headerView = nil
            table.backgroundColor = .clear
            table.style = .plain
            table.dataSource = self
            table.delegate = self
            table.target = self
            table.onEscape = { [weak self] in self?.close() }
            table.setAccessibilityLabel(label)
            scroll.documentView = table
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            addSubview(scroll)
        }
        words.rowHeight = 36
        suggestions.rowHeight = 22
        words.onReturn = { [weak self] in self?.changeWord() }
        suggestions.onReturn = { [weak self] in self?.changeWord() }
        suggestions.doubleAction = #selector(changeWord)
        change.keyEquivalent = "\r"
        for (button, action) in [
            (change, #selector(changeWord)), (learn, #selector(learnWord)), (ignore, #selector(ignoreWord)),
        ] {
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
            addSubview(button)
        }
        addSubview(header)
        addSubview(note)
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 620, height: 420, focus: words, editorFocus: editorFocus)
        reload(keeping: 0)
    }

    private func reload(keeping row: Int) {
        Task { [weak self] in
            guard let self else { return }
            guard let report = await self.load() else {
                self.note.stringValue = "Neovim could not check this buffer."
                return
            }
            self.show(report, select: row)
        }
    }

    /// Fills the list; for tests too.
    func show(_ report: SpellingReport, select row: Int = 0) {
        self.report = report
        header.stringValue = report.name.isEmpty ? "Spelling" : "Spelling — \(report.name)"
        let count = report.misspellings.count
        var text =
            count == 0
            ? "No misspellings (\(report.language))."
            : "\(count)\(report.truncated ? "+" : "") misspelled (\(report.language))"
        if report.spellOff { text += " · 'spell' is off in this window" }
        note.stringValue = text
        words.reloadData()
        if count > 0 {
            let row = min(row, count - 1)
            words.selectRowIndexes([row], byExtendingSelection: false)
            words.scrollRowToVisible(row)
        } else {
            guesses = []
            suggestions.reloadData()
        }
        updateButtons()
    }

    private var selected: SpellingReport.Misspelling? {
        guard let report, report.misspellings.indices.contains(words.selectedRow) else { return nil }
        return report.misspellings[words.selectedRow]
    }

    private func updateButtons() {
        change.isEnabled = selected != nil && suggestions.selectedRow >= 0
        learn.isEnabled = selected != nil
        ignore.isEnabled = selected != nil
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if (notification.object as? NSTableView) === words, let word = selected, let report {
            reveal(word, report.buffer)
            suggesting?.cancel()
            suggesting = Task { [weak self] in
                guard let self else { return }
                let found = await self.suggest(word.word)
                guard !Task.isCancelled, self.selected == word else { return }
                self.guesses = found
                self.suggestions.reloadData()
                if !found.isEmpty { self.suggestions.selectRowIndexes([0], byExtendingSelection: false) }
                self.updateButtons()
            }
        }
        updateButtons()
    }

    private func run(_ choice: SpellingChoice) {
        guard let word = selected, let report else { return }
        let row = words.selectedRow
        Task { [weak self] in
            guard let self else { return }
            if let error = await self.apply(choice, word, report.buffer) {
                self.note.stringValue = error
                return
            }
            self.reload(keeping: row)
        }
    }

    @objc private func changeWord() {
        guard guesses.indices.contains(suggestions.selectedRow) else { return }
        run(.change(guesses[suggestions.selectedRow]))
    }

    @objc private func learnWord() { run(.learn) }
    @objc private func ignoreWord() { run(.ignore) }

    /// Two lists: the system's look tells which has the keyboard.
    override func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { nil }

    override func layout() {
        super.layout()
        header.frame = CGRect(x: 16, y: 12, width: bounds.width - 32, height: 18)
        note.frame = CGRect(x: 16, y: 32, width: bounds.width - 32, height: 16)
        let split = floor(bounds.width * 0.55)
        let bottom = bounds.height - 44
        wordScroll.frame = CGRect(x: 6, y: 54, width: split - 6, height: bottom - 54)
        suggestionScroll.frame = CGRect(x: split + 6, y: 54, width: bounds.width - split - 12, height: bottom - 54)
        words.tableColumns.first?.width = wordScroll.contentSize.width
        suggestions.tableColumns.first?.width = suggestionScroll.contentSize.width
        var x = bounds.width - 12
        for button in [change, ignore, learn] {
            let width = button.fittingSize.width + 8
            x -= width
            button.frame = CGRect(x: x, y: bottom + 8, width: width, height: 28)
            x -= 6
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === words ? report?.misspellings.count ?? 0 : guesses.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        func label(_ text: String, _ font: NSFont, _ color: NSColor, y: CGFloat) {
            let field = NSTextField(labelWithString: text)
            field.font = font
            field.textColor = color
            field.lineBreakMode = .byTruncatingTail
            field.frame = CGRect(x: 10, y: y, width: tableView.bounds.width - 20, height: 16)
            field.autoresizingMask = [.width]
            cell.addSubview(field)
        }
        if tableView === suggestions {
            guard guesses.indices.contains(row) else { return nil }
            label(guesses[row], .systemFont(ofSize: 13), .labelColor, y: 3)
            cell.setAccessibilityLabel(guesses[row])
            return cell
        }
        guard let word = report?.misspellings[safe: row] else { return nil }
        let kind = word.kind == "bad" ? "" : " (\(word.kind))"
        label("\(word.word)\(kind)", .systemFont(ofSize: 13, weight: .medium), .labelColor, y: 18)
        label("line \(word.line) · \(word.context)", .systemFont(ofSize: 11), .secondaryLabelColor, y: 2)
        cell.setAccessibilityLabel("\(word.word), line \(word.line)")
        return cell
    }
}

extension Array {
    fileprivate subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
