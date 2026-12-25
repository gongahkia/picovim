import AppKit
import PicoVimCore
import PicoVimMac
import PicoVimPresentation

/// A floating panel over the editor with the shared look and lifecycle.
@MainActor
class OverlayPanel: NSView {
    var dismissed: () -> Void = {}
    let background = popoverBackground()

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        shadowed(self)
        addSubview(background)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    /// Below the debug toolbar while a session shows it, which would
    /// otherwise sit behind the panel's top edge.
    static func top(in host: NSView) -> CGFloat {
        guard let bar = host.subviews.first(where: { $0 is DebugToolbar && !$0.isHidden }) else { return 0 }
        return bar.frame.maxY + 8
    }

    func present(in host: NSView, width: CGFloat, height: CGFloat, focus: NSView, editorFocus: @escaping () -> Void) {
        frame = PanelPlacement.frame(
            CGSize(width: width, height: height), minimum: CGSize(width: 360, height: 220), in: host.bounds,
            top: Self.top(in: host))
        autoresizingMask = PanelPlacement.resizing
        host.addSubview(self)
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(focus)
        let previous = dismissed
        dismissed = {
            previous()
            editorFocus()
        }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            animator().alphaValue = 1
        }
    }

    private var fitted = false
    private var fullHeight: CGFloat = 0

    /// Shrinks the panel to the rows its list holds, still centred. After
    /// that it only grows, so it does not jump about as the list changes.
    func fit(_ scroll: NSScrollView) {
        guard let host = superview, let table = scroll.documentView as? NSTableView else { return }
        layoutSubtreeIfNeeded()
        if !fitted { fullHeight = bounds.height }
        let last = table.numberOfRows - 1
        let list = last < 0 ? 0 : table.rect(ofRow: last).maxY + 4
        let height = min(fullHeight, max(fitted ? bounds.height : 72, bounds.height - scroll.frame.height + list))
        fitted = true
        guard abs(height - bounds.height) > 1 else { return }
        frame = PanelPlacement.frame(
            CGSize(width: bounds.width, height: height), minimum: CGSize(width: 360, height: 72), in: host.bounds,
            top: Self.top(in: host))
        layoutSubtreeIfNeeded()
        if table.selectedRow >= 0 { table.scrollRowToVisible(table.selectedRow) }
    }

    /// Where every panel keeps its key hints, and what it has to say.
    func layoutNote(_ note: NSTextField) {
        note.frame = CGRect(x: 16, y: bounds.height - 24, width: bounds.width - 32, height: 16)
    }

    /// Asked of the subclasses, which are their lists' delegates.
    @objc func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PanelRowView() }

    func close(then action: (@MainActor () -> Void)? = nil) {
        guard superview != nil else { return }
        willClose()
        removeFromSuperview()
        dismissed()
        if let action { DispatchQueue.main.async { action() } }
    }

    func willClose() {}

    override func layout() {
        super.layout()
        background.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) ?? self }
    override func cancelOperation(_ sender: Any?) { close() }
}

/// The one look of a selected row in PicoVim's panels.
@MainActor
final class PanelRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 6, yRadius: 6).fill()
    }
    override var isEmphasized: Bool {
        get { false }
        set {}
    }
}

// MARK: - Go to File

/// ⌘P: fuzzy-find a file under Neovim's working directory and open it.
/// Recent files come first; Return opens, ⌘Return opens in a split.
@MainActor
final class GoToFilePanel: OverlayPanel, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    /// Opens a path relative to the working directory.
    var open: (String, Bool) -> Void = { _, _ in }

    private let field = NSTextField()
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private let status = NSTextField(labelWithString: "")
    private var matcher: FileMatcher?
    private var shown: [String] = []
    private var ranking: Task<Void, Never>?
    private var generation = 0
    private var note = ""

    override init() {
        super.init()
        field.placeholderString = "Go to file"
        field.font = .systemFont(ofSize: 15)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.setAccessibilityLabel("Go to file")
        addSubview(field)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 34
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openClicked)
        table.refusesFirstResponder = true
        table.onEscape = { [weak self] in self?.close() }
        table.setAccessibilityLabel("Files")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        addSubview(scroll)
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .tertiaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        addSubview(status)
        status.stringValue = "Listing files…"
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 640, height: 420, focus: field, editorFocus: editorFocus)
    }

    /// The file list, ready to search. `note` explains a short list.
    func load(_ matcher: FileMatcher, note: String) {
        self.matcher = matcher
        self.note = note
        rank()
    }

    override func willClose() { ranking?.cancel() }

    override func layout() {
        super.layout()
        field.frame = CGRect(x: 16, y: 14, width: bounds.width - 32, height: 22)
        scroll.frame = CGRect(x: 6, y: 46, width: bounds.width - 12, height: bounds.height - 46 - 26)
        table.tableColumns.first?.width = scroll.contentSize.width
        status.frame = CGRect(x: 16, y: bounds.height - 22, width: bounds.width - 32, height: 16)
    }

    func controlTextDidChange(_ notification: Notification) { rank() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)):
            openSelected(split: NSApp.currentEvent?.modifierFlags.contains(.command) == true)
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    /// Ranks off the main thread; a newer keystroke supersedes an older one.
    private func rank() {
        guard let matcher else { return }
        generation += 1
        let current = generation
        let query = field.stringValue
        ranking?.cancel()
        ranking = Task { @MainActor [weak self] in
            let found = await Task.detached(priority: .userInitiated) { matcher.best(query, limit: 200) }.value
            guard let self, !Task.isCancelled, current == self.generation else { return }
            self.shown = found
            self.table.reloadData()
            if !found.isEmpty { self.table.selectRowIndexes([0], byExtendingSelection: false) }
            self.table.scrollRowToVisible(0)
            let total = matcher.candidates.count
            var text =
                query.isEmpty ? "\(total) files" : "\(found.count == 200 ? "200+" : "\(found.count)") of \(total)"
            if !self.note.isEmpty { text += " · " + self.note }
            self.status.stringValue = text + "   ↩ open · ⌘↩ split · esc close"
        }
    }

    private func move(_ step: Int) {
        guard !shown.isEmpty else { return }
        let next = max(0, min(shown.count - 1, table.selectedRow + step))
        table.selectRowIndexes([next], byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    @objc private func openClicked() { openSelected(split: false) }

    private func openSelected(split: Bool) {
        let row = table.selectedRow
        guard row >= 0, row < shown.count else { return NSSound.beep() }
        let path = shown[row]
        let open = open
        close { open(path, split) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let view = tableView.makeView(withIdentifier: FileRow.identifier, owner: nil) as? FileRow ?? FileRow()
        view.show(shown[row])
        return view
    }
}

@MainActor
private final class FileRow: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("FileRow")
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        label.lineBreakMode = .byTruncatingHead
        addSubview(icon)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func show(_ path: String) {
        let name = (path as NSString).lastPathComponent
        let folder = (path as NSString).deletingLastPathComponent
        let text = NSMutableAttributedString(
            string: name, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
        if !folder.isEmpty {
            text.append(
                NSAttributedString(
                    string: "  " + folder,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
                    ]))
        }
        label.attributedStringValue = text
        icon.image = NSWorkspace.shared.icon(for: .init(filenameExtension: (path as NSString).pathExtension) ?? .data)
        setAccessibilityLabel(path)
    }

    override func layout() {
        super.layout()
        icon.frame = CGRect(x: 10, y: (bounds.height - 16) / 2, width: 16, height: 16)
        label.frame = CGRect(x: 32, y: (bounds.height - 17) / 2, width: bounds.width - 40, height: 17)
    }
}

// MARK: - Find in Files

/// ⇧⌘F: search the working directory with ripgrep, results by file. Return
/// opens a match in Neovim; Replace changes buffers through `:cdo`, unsaved.
@MainActor
final class FindInFilesPanel: OverlayPanel, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    /// Searches with the given options; nil when Neovim is not ready.
    var search: (WorkspaceSearch.Options) async -> WorkspaceSearch? = { _ in nil }
    var openMatch: (WorkspaceSearch.Match) -> Void = { _ in }
    var sendToQuickfix: ([WorkspaceSearch.Match], String) -> Void = { _, _ in }
    /// Replaces in the given matches; returns a short outcome for the status.
    var replace: ([WorkspaceSearch.Match], WorkspaceSearch.Options, String) async -> String = { _, _, _ in "" }

    private let field = NSSearchField()
    private let include = NSTextField()
    private let replaceField = NSTextField()
    private let replaceButton = NSButton(title: "Replace All", target: nil, action: nil)
    private let disclosure = NSButton()
    private let matchCase = NSButton(title: "Aa", target: nil, action: nil)
    private let wholeWord = NSButton(title: "ab", target: nil, action: nil)
    private let regex = NSButton(title: ".*", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private let quickfix = NSButton(title: "Open in Quickfix", target: nil, action: nil)
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private var result = WorkspaceSearch()
    private var rows: [Row] = []
    private var running: Task<Void, Never>?
    private var replacing = false

    private enum Row {
        case file(String, Int)
        case match(WorkspaceSearch.Match)
    }

    var options: WorkspaceSearch.Options {
        WorkspaceSearch.Options(
            field.stringValue, regex: regex.state == .on, caseSensitive: matchCase.state == .on ? true : nil,
            wholeWord: wholeWord.state == .on, include: include.stringValue)
    }

    override init() {
        super.init()
        field.placeholderString = "Search in files"
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.setAccessibilityLabel("Search in files")
        include.placeholderString = "Files to include, such as *.lua, src"
        include.delegate = self
        include.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        include.setAccessibilityLabel("Files to include")
        replaceField.placeholderString = "Replace"
        replaceField.delegate = self
        replaceField.setAccessibilityLabel("Replace with")
        disclosure.bezelStyle = .disclosure
        disclosure.setButtonType(.pushOnPushOff)
        disclosure.title = ""
        disclosure.setAccessibilityLabel("Show Replace")
        for (button, tip) in [
            (matchCase, "Match Case"), (wholeWord, "Whole Word"), (regex, "Regular Expression (ripgrep)"),
        ] {
            button.bezelStyle = .recessed
            button.setButtonType(.pushOnPushOff)
            button.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
            button.toolTip = tip
            button.setAccessibilityLabel(tip)
            button.target = self
            button.action = #selector(optionsChanged)
        }
        disclosure.target = self
        disclosure.action = #selector(toggleReplace)
        replaceButton.bezelStyle = .rounded
        replaceButton.controlSize = .small
        replaceButton.target = self
        replaceButton.action = #selector(replaceClicked)
        replaceButton.toolTip = "Changes the files' buffers in Neovim. Nothing is saved until you write them."
        quickfix.isBordered = false
        quickfix.contentTintColor = .linkColor
        quickfix.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        quickfix.target = self
        quickfix.action = #selector(quickfixClicked)
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("match"))
        table.addTableColumn(column)
        table.headerView = nil
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openSelected)
        table.onEscape = { [weak self] in self?.close() }
        table.setAccessibilityLabel("Search results")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        for view in [
            disclosure, field, matchCase, wholeWord, regex, include, replaceField, replaceButton, status, quickfix,
            scroll,
        ] as [NSView] {
            addSubview(view)
        }
        showReplace(false)
        quickfix.isHidden = true
    }

    /// The Visual selection, unless something was typed while Neovim answered.
    func seed(_ text: String) {
        guard !text.isEmpty, field.stringValue.isEmpty, superview != nil else { return }
        field.stringValue = text
        field.currentEditor()?.selectAll(nil)
        runSearch(after: .zero)
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 760, height: 580, focus: field, editorFocus: editorFocus)
        field.currentEditor()?.selectAll(nil)
        if !field.stringValue.isEmpty { runSearch(after: .zero) }
    }

    override func willClose() { running?.cancel() }

    override func layout() {
        super.layout()
        let inset: CGFloat = 12
        disclosure.frame = CGRect(x: 6, y: inset, width: 18, height: 24)
        var x = bounds.width - inset
        for button in [regex, wholeWord, matchCase] {
            x -= 26
            button.frame = CGRect(x: x, y: inset + 1, width: 24, height: 22)
            x -= 2
        }
        field.frame = CGRect(x: 28, y: inset, width: x - 28 - 6, height: 24)
        var y = inset + 30
        if replacing {
            let width = replaceButton.fittingSize.width
            replaceButton.frame = CGRect(x: bounds.width - inset - width, y: y + 1, width: width, height: 22)
            replaceField.frame = CGRect(x: 28, y: y, width: replaceButton.frame.minX - 28 - 8, height: 22)
            y += 28
        }
        include.frame = CGRect(x: 28, y: y, width: bounds.width - 28 - inset, height: 20)
        y += 26
        let quickWidth = quickfix.fittingSize.width
        quickfix.frame = CGRect(x: bounds.width - inset - quickWidth, y: y, width: quickWidth, height: 16)
        status.frame = CGRect(x: inset + 2, y: y, width: quickfix.frame.minX - inset - 8, height: 16)
        y += 20
        scroll.frame = CGRect(x: 4, y: y, width: bounds.width - 8, height: bounds.height - y - 6)
        table.tableColumns.first?.width = scroll.contentSize.width
    }

    @objc private func toggleReplace() { showReplace(!replacing) }

    private func showReplace(_ show: Bool) {
        replacing = show
        disclosure.state = show ? .on : .off
        replaceField.isHidden = !show
        replaceButton.isHidden = !show
        updateReplaceButton()
        needsLayout = true
        if show { window?.makeFirstResponder(replaceField) }
    }

    private func updateReplaceButton() {
        replaceButton.isEnabled = !result.matches.isEmpty && regex.state == .off
        replaceButton.toolTip =
            regex.state == .on
            ? "Replace in files works on literal text. Turn off .* to replace."
            : "Changes the files' buffers in Neovim. Nothing is saved until you write them."
    }

    @objc private func optionsChanged() { runSearch(after: .zero) }

    func controlTextDidChange(_ notification: Notification) {
        let source = notification.object as? NSTextField
        if source === field || source === include { runSearch(after: .milliseconds(180)) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)):
            if control === replaceField { replaceClicked() } else { openSelected() }
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    /// Debounced; a new search cancels the running one and its process.
    private func runSearch(after delay: Duration) {
        running?.cancel()
        let options = options
        guard !options.text.isEmpty else {
            show(WorkspaceSearch(), searching: false)
            return
        }
        status.stringValue = "Searching…"
        running = Task { @MainActor [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            let found = await self.search(options)
            guard !Task.isCancelled else { return }
            self.show(found ?? WorkspaceSearch(), searching: false)
        }
    }

    private func show(_ next: WorkspaceSearch, searching: Bool) {
        result = next
        quickfix.isHidden = next.matches.isEmpty
        rows = []
        var index = 0
        let matches = next.matches
        while index < matches.count {
            let path = matches[index].path
            var end = index
            while end < matches.count && matches[end].path == path { end += 1 }
            rows.append(.file(path, end - index))
            for match in matches[index..<end] { rows.append(.match(match)) }
            index = end
        }
        table.reloadData()
        if let first = rows.firstIndex(where: { if case .match = $0 { true } else { false } }) {
            table.selectRowIndexes([first], byExtendingSelection: false)
        }
        let files = rows.count - matches.count
        if field.stringValue.isEmpty {
            status.stringValue = ""
        } else if matches.isEmpty {
            status.stringValue = "No results"
        } else {
            status.stringValue =
                "\(matches.count)\(next.truncated ? "+" : "") results in \(files) file\(files == 1 ? "" : "s")"
                + (next.tool.isEmpty ? "" : " · \(next.tool)")
        }
        quickfix.isEnabled = !matches.isEmpty
        updateReplaceButton()
    }

    private func move(_ step: Int) {
        var next = table.selectedRow + step
        while next >= 0 && next < rows.count {
            if case .match = rows[next] {
                table.selectRowIndexes([next], byExtendingSelection: false)
                table.scrollRowToVisible(next)
                return
            }
            next += step
        }
    }

    @objc private func openSelected() {
        let row = table.selectedRow
        guard row >= 0, row < rows.count, case .match(let match) = rows[row] else { return NSSound.beep() }
        let open = openMatch
        close { open(match) }
    }

    @objc private func quickfixClicked() {
        let matches = result.matches
        let title = "Search: " + field.stringValue
        let send = sendToQuickfix
        close { send(matches, title) }
    }

    @objc private func replaceClicked() {
        guard replaceButton.isEnabled else { return NSSound.beep() }
        let matches = result.matches
        let options = options
        let text = replaceField.stringValue
        let files = Set(matches.map(\.path)).count
        let alert = NSAlert()
        alert.messageText = "Replace \(matches.count) matches in \(files) files?"
        alert.informativeText =
            "The changes go into Neovim's buffers, one undo step per file. Nothing is written to disk until you save, for example with :wa."
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Cancel")
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            Task { @MainActor in
                self.status.stringValue = "Replacing…"
                self.status.stringValue = await self.replace(matches, options, text)
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .file = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .match = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .file = rows[row] { return 24 }
        return 22
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let view = tableView.makeView(withIdentifier: MatchRow.identifier, owner: nil) as? MatchRow ?? MatchRow()
        switch rows[row] {
        case .file(let path, let count): view.showFile(path, count)
        case .match(let match): view.show(match)
        }
        return view
    }
}

@MainActor
final class MatchRow: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("MatchRow")
    private let label = NSTextField(labelWithString: "")
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func showFile(_ path: String, _ count: Int, noun: String = "matches") {
        let text = NSMutableAttributedString(
            string: path, attributes: [.font: NSFont.boldSystemFont(ofSize: 12), .foregroundColor: NSColor.labelColor])
        text.append(
            NSAttributedString(
                string: "  \(count)",
                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        label.attributedStringValue = text
        label.lineBreakMode = .byTruncatingHead
        setAccessibilityLabel("\(path), \(count) \(noun)")
    }

    func show(_ match: WorkspaceSearch.Match) {
        let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        let text = NSMutableAttributedString(
            string: String(format: "%5d  ", match.line),
            attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor])
        // Trim leading indentation, keeping the match in view.
        let bytes = Array(match.text.utf8)
        var start = 0
        while start < bytes.count && start < match.range.lowerBound && (bytes[start] == 32 || bytes[start] == 9) {
            start += 1
        }
        func string(_ range: Range<Int>) -> String {
            String(decoding: bytes[max(0, range.lowerBound)..<min(bytes.count, range.upperBound)], as: UTF8.self)
        }
        let lower = min(max(match.range.lowerBound, start), bytes.count)
        let upper = min(max(match.range.upperBound, lower), bytes.count)
        text.append(
            NSAttributedString(
                string: string(start..<lower), attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
        text.append(
            NSAttributedString(
                string: string(lower..<upper),
                attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .bold),
                    .foregroundColor: NSColor.labelColor,
                    .backgroundColor: NSColor.findHighlightColor.withAlphaComponent(0.45),
                ]))
        text.append(
            NSAttributedString(
                string: string(upper..<bytes.count), attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
        label.attributedStringValue = text
        label.lineBreakMode = .byTruncatingTail
        setAccessibilityLabel("Line \(match.line): \(match.text)")
    }

    override func layout() {
        super.layout()
        label.frame = CGRect(x: 10, y: (bounds.height - 16) / 2, width: bounds.width - 20, height: 16)
    }
}
