import AppKit
import PicoVimCore
import PicoVimPresentation

/// ⌃⌘G: the repository's changes by section, with staging, a commit
/// message editor (amend included), diffs in Neovim, the history with each
/// commit shown in Neovim and, with gitsigns.nvim, hunk commands for the
/// current buffer. Every action is git or Neovim's own; nothing is discarded.
@MainActor
final class SourceControlPanel: OverlayPanel, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate {
    /// The repository root and status, or nil outside a repository.
    var load: () async -> (root: URL, status: GitStatus)? = { nil }
    var openFile: (URL) -> Void = { _ in }
    /// Path, root, and whether to compare the staged version with HEAD.
    var diff: (String, URL, Bool) -> Void = { _, _, _ in }
    var hunk: (HunkAction) -> Void = { _ in }
    /// Called after git changed the index or HEAD.
    var changed: () -> Void = {}
    /// Shows a commit, by hash, in Neovim.
    var showCommit: (String, URL) -> Void = { _, _ in }

    private let branch = NSTextField(labelWithString: "")
    private let modes = NSSegmentedControl(
        labels: ["Changes", "History"], trackingMode: .selectOne, target: nil, action: nil)
    private let message = NSTextView()
    private let messageScroll = NSScrollView()
    private let placeholder = NSTextField(labelWithString: "Message: a summary line, a blank line, then details")
    private let amend = NSButton(checkboxWithTitle: "Amend", target: nil, action: nil)
    private let subjectHint = NSTextField(labelWithString: "")
    private let commitButton = NSButton(title: "Commit", target: nil, action: nil)
    private let hunks = NSStackView()
    private let status = NSTextField(labelWithString: "")
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private var root: URL?
    private var rows: [Row] = []
    private var history: [GitCommit] = []
    private var showingHistory = false
    private var stagedCount = 0
    /// The message amend filled in, so unticking can take it back out.
    private var amendedMessage: String?
    private let changesMenu = NSMenu()
    private var busy = false

    private enum Row {
        case header(String, Int)
        case entry(GitStatus.Entry, section: Section)
    }

    private enum Section {
        case conflicts, staged, changes, untracked
    }

    var hunkPlugin: String? {
        didSet {
            if hunkPlugin != nil, hunks.arrangedSubviews.isEmpty { buildHunks() }
            hunks.isHidden = hunkPlugin == nil
            needsLayout = true
        }
    }

    override init() {
        super.init()
        branch.font = .systemFont(ofSize: 13, weight: .semibold)
        branch.lineBreakMode = .byTruncatingTail
        modes.selectedSegment = 0
        modes.controlSize = .small
        modes.target = self
        modes.action = #selector(modeChanged)
        modes.setAccessibilityLabel("Changes or history")
        message.isRichText = false
        message.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        message.isAutomaticQuoteSubstitutionEnabled = false
        message.isAutomaticDashSubstitutionEnabled = false
        message.isAutomaticTextReplacementEnabled = false
        message.allowsUndo = true
        message.textContainerInset = NSSize(width: 2, height: 4)
        message.isVerticallyResizable = true
        message.autoresizingMask = [.width]
        message.textContainer?.widthTracksTextView = true
        message.drawsBackground = false
        message.textColor = .labelColor  // a text view starts with fixed black
        message.insertionPointColor = .labelColor
        message.delegate = self
        message.setAccessibilityLabel("Commit message")
        message.toolTip = "⌘↩ commits what is staged; Return starts a new line"
        messageScroll.documentView = message
        messageScroll.hasVerticalScroller = true
        messageScroll.autohidesScrollers = true
        messageScroll.borderType = .bezelBorder
        messageScroll.drawsBackground = true
        messageScroll.backgroundColor = .textBackgroundColor
        placeholder.font = .systemFont(ofSize: 12)
        placeholder.textColor = .placeholderTextColor
        amend.controlSize = .small
        amend.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        amend.target = self
        amend.action = #selector(amendChanged)
        amend.toolTip = "Replace the last commit with what is staged and this message"
        subjectHint.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        subjectHint.alignment = .right
        subjectHint.textColor = .secondaryLabelColor
        commitButton.bezelStyle = .rounded
        commitButton.controlSize = .small
        commitButton.target = self
        commitButton.action = #selector(commit)
        hunks.orientation = .horizontal
        hunks.spacing = 4
        hunks.isHidden = true
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("change")))
        table.headerView = nil
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openClicked)
        table.onEscape = { [weak self] in self?.close() }
        table.onReturn = { [weak self] in
            guard let self else { return }
            if self.showingHistory { self.showSelectedCommit() } else { self.diffSelected() }
        }
        // Space stages or unstages the selected file, as in many Git tools.
        table.onSpace = { [weak self] in
            guard let self, !self.showingHistory, let section = self.selectedSection else { return }
            self.stage(section != .staged)
        }
        table.onCopy = { [weak self] in self?.copySelectedHash() }
        table.setAccessibilityLabel("Changes")
        changesMenu.addItem(withTitle: "Open Diff", action: #selector(diffClicked), keyEquivalent: "")
        changesMenu.addItem(withTitle: "Open File", action: #selector(openClicked), keyEquivalent: "")
        changesMenu.addItem(.separator())
        changesMenu.addItem(withTitle: "Stage", action: #selector(stageClicked), keyEquivalent: "")
        changesMenu.addItem(withTitle: "Unstage", action: #selector(unstageClicked), keyEquivalent: "")
        changesMenu.addItem(.separator())
        changesMenu.addItem(withTitle: "Stage All", action: #selector(stageAllClicked), keyEquivalent: "")
        changesMenu.addItem(withTitle: "Unstage All", action: #selector(unstageAllClicked), keyEquivalent: "")
        for item in changesMenu.items { item.target = self }
        table.menu = changesMenu
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        for view in [
            branch, modes, hunks, messageScroll, placeholder, amend, subjectHint, commitButton, status, scroll,
        ] as [NSView] {
            addSubview(view)
        }
        updateComposer()
    }

    /// The buttons gitsigns, vim-gitgutter or mini.diff can act on.
    private func buildHunks() {
        let label = NSTextField(labelWithString: "Hunk:")
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        hunks.addArrangedSubview(label)
        let actions: [(HunkAction, String, String)] = [
            (.previous, "chevron.up", "Previous Hunk"), (.next, "chevron.down", "Next Hunk"),
            (.stage, "plus", "Stage Hunk"), (.reset, "arrow.uturn.backward", "Reset Hunk (undo with u)"),
            (.preview, "eye", "Preview Hunk"), (.blame, "person.text.rectangle", "Blame Line"),
        ]
        for (action, symbol, title) in actions where action != .blame || hunkPlugin == "gitsigns" {
            let button = NSButton(
                image: NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage(),
                target: self, action: #selector(hunkClicked(_:)))
            button.bezelStyle = .recessed
            button.isBordered = false
            button.toolTip = title + " (\(hunkPlugin ?? ""))"
            button.tag = HunkAction.allCases.firstIndex(of: action) ?? 0
            button.setAccessibilityLabel(title)
            hunks.addArrangedSubview(button)
        }
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 580, height: 560, focus: table, editorFocus: editorFocus)
        branch.stringValue = "Source Control"
        status.stringValue = "Reading git status…"
        reload()
    }

    func reload() {
        Task { @MainActor [weak self] in
            guard let self, let loaded = await self.load() else {
                self?.root = nil
                self?.show(GitStatus(), note: "Not in a Git repository")
                return
            }
            self.root = loaded.root
            self.show(loaded.status, note: "")
            if self.showingHistory { self.loadHistory() }
        }
    }

    private func loadHistory() {
        guard let root else { return }
        Task { @MainActor [weak self] in
            let log = await Git.log(root)
            guard let self, self.showingHistory else { return }
            let selected = self.selectedCommit?.hash
            self.history = log
            self.table.reloadData()
            let index = log.firstIndex { $0.hash == selected } ?? (log.isEmpty ? nil : 0)
            if let index { self.table.selectRowIndexes([index], byExtendingSelection: false) }
            self.status.stringValue =
                log.isEmpty ? "No commits yet" : "↩ shows the commit in Neovim · ⌘C copies its hash"
        }
    }

    @objc private func modeChanged() {
        showingHistory = modes.selectedSegment == 1
        table.menu = showingHistory ? nil : changesMenu
        table.setAccessibilityLabel(showingHistory ? "History" : "Changes")
        history = []
        table.reloadData()
        for view in [messageScroll, placeholder, amend, subjectHint, commitButton] as [NSView] {
            view.isHidden = showingHistory
        }
        if showingHistory {
            status.stringValue = "Reading history…"
            loadHistory()
        } else {
            reload()
            updateComposer()
        }
        needsLayout = true
        window?.makeFirstResponder(table)
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 14
        let hunkWidth = hunks.isHidden ? 0 : hunks.fittingSize.width
        hunks.frame = CGRect(x: bounds.width - inset - hunkWidth, y: 10, width: hunkWidth, height: 24)
        let modesWidth = modes.fittingSize.width
        hunks.frame.origin.x -= modesWidth + 10
        modes.frame = CGRect(x: bounds.width - inset - modesWidth, y: 11, width: modesWidth, height: 22)
        branch.frame = CGRect(x: inset, y: 14, width: max(0, hunks.frame.minX - inset - 8), height: 18)
        var y: CGFloat = 42
        if !showingHistory {
            let buttonWidth = max(commitButton.fittingSize.width, amend.fittingSize.width)
            commitButton.frame = CGRect(x: bounds.width - inset - buttonWidth, y: y, width: buttonWidth, height: 22)
            amend.frame = CGRect(x: commitButton.frame.minX, y: y + 28, width: buttonWidth, height: 18)
            messageScroll.frame = CGRect(x: inset, y: y, width: commitButton.frame.minX - inset - 8, height: 64)
            placeholder.frame = CGRect(x: inset + 7, y: y + 5, width: messageScroll.frame.width - 14, height: 16)
            y += 70
            // As wide as the counter, so the hint beside it keeps its room.
            let hintWidth = ceil(subjectHint.intrinsicContentSize.width) + 4
            subjectHint.frame = CGRect(x: bounds.width - inset - hintWidth, y: y, width: hintWidth, height: 16)
        }
        status.frame = CGRect(
            x: inset, y: y,
            width: bounds.width - 2 * inset
                - (showingHistory || subjectHint.stringValue.isEmpty ? 0 : subjectHint.frame.width + 8),
            height: 16)
        y += 22
        scroll.frame = CGRect(x: 4, y: y, width: bounds.width - 8, height: bounds.height - y - 6)
        table.tableColumns.first?.width = scroll.contentSize.width
    }

    private func show(_ git: GitStatus, note: String) {
        let selected = selectedEntry?.path
        rows = []
        let sections: [(String, [GitStatus.Entry], Section)] = [
            ("Merge Conflicts", git.conflicts, .conflicts), ("Staged Changes", git.staged, .staged),
            ("Changes", git.changes, .changes), ("Untracked", git.untracked, .untracked),
        ]
        for (title, entries, section) in sections where !entries.isEmpty {
            rows.append(.header(title, entries.count))
            rows += entries.map { .entry($0, section: section) }
        }
        table.reloadData()
        let index =
            rows.firstIndex { if case .entry(let entry, _) = $0 { entry.path == selected } else { false } }
            ?? rows.firstIndex { if case .entry = $0 { true } else { false } }
        if let index { table.selectRowIndexes([index], byExtendingSelection: false) }
        branch.stringValue =
            root == nil ? "Source Control" : "⎇ \(git.branch)" + (git.tracking.isEmpty ? "" : "  (\(git.tracking))")
        if !note.isEmpty {
            status.stringValue = note
        } else if git.entries.isEmpty {
            status.stringValue = "No changes"
        } else {
            status.stringValue = "↩ diff · space stages · right-click for more · unsaved buffers are not included"
        }
        stagedCount = git.staged.count
        message.isEditable = root != nil
        updateComposer()
        fit(scroll)
    }

    /// The commit button, the placeholder and the summary line's length:
    /// 50 is the usual goal and 72 the usual limit.
    private func updateComposer() {
        let text = message.string
        placeholder.isHidden = showingHistory || !text.isEmpty
        let subject = text.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let length = subject.count
        subjectHint.stringValue = length == 0 ? "" : "summary \(length)/50"
        subjectHint.textColor = length > 72 ? .systemRed : length > 50 ? .systemOrange : .secondaryLabelColor
        let hasMessage = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        commitButton.isEnabled = root != nil && hasMessage && (stagedCount > 0 || amend.state == .on)
        commitButton.title = amend.state == .on ? "Amend" : "Commit"
        needsLayout = true
    }

    func textDidChange(_ notification: Notification) { updateComposer() }

    @objc private func amendChanged() {
        guard let root else { return }
        if amend.state == .on {
            guard message.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return updateComposer()
            }
            Task { @MainActor [weak self] in
                let last = await Git.lastMessage(root)
                guard let self, self.amend.state == .on, self.message.string.isEmpty else { return }
                guard let last else {
                    self.amend.state = .off
                    self.status.stringValue = "There is no commit to amend yet"
                    return self.updateComposer()
                }
                self.message.string = last
                self.amendedMessage = last
                self.updateComposer()
            }
        } else {
            if let amendedMessage, message.string == amendedMessage { message.string = "" }
            amendedMessage = nil
            updateComposer()
        }
    }

    private var selectedEntry: GitStatus.Entry? {
        let row = table.selectedRow
        guard row >= 0, row < rows.count, case .entry(let entry, _) = rows[row] else { return nil }
        return entry
    }

    private var selectedSection: Section? {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard row >= 0, row < rows.count, case .entry(_, let section) = rows[row] else { return nil }
        return section
    }

    private var targetEntry: GitStatus.Entry? {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard row >= 0, row < rows.count, case .entry(let entry, _) = rows[row] else { return nil }
        return entry
    }

    @objc private func openClicked() {
        if showingHistory { return showSelectedCommit() }
        guard let entry = targetEntry, let root else { return NSSound.beep() }
        let open = openFile
        close { open(root.appendingPathComponent(entry.path)) }
    }

    @objc private func diffClicked() { diffSelected() }

    private func diffSelected() {
        guard let entry = targetEntry, let root else { return NSSound.beep() }
        let diff = diff
        let staged = selectedSection == .staged
        close { diff(entry.path, root, staged) }
    }

    @objc private func stageClicked() { stage(true) }
    @objc private func unstageClicked() { stage(false) }

    /// Conflicts are left out: staging one marks it resolved.
    @objc private func stageAllClicked() { stage(true, paths: paths(in: [.changes, .untracked])) }
    @objc private func unstageAllClicked() { stage(false, paths: paths(in: [.staged])) }

    private func paths(in sections: [Section]) -> [String] {
        rows.compactMap {
            if case .entry(let entry, let section) = $0, sections.contains(section) { entry.path } else { nil }
        }
    }

    private func stage(_ add: Bool) { stage(add, paths: targetEntry.map { [$0.path] } ?? []) }

    private func stage(_ add: Bool, paths: [String]) {
        guard !paths.isEmpty, let root, !busy else { return NSSound.beep() }
        busy = true
        Task { @MainActor [weak self] in
            let error = add ? await Git.stage(paths, in: root) : await Git.unstage(paths, in: root)
            guard let self else { return }
            self.busy = false
            if let error { self.status.stringValue = error }
            self.changed()
            self.reload()
        }
    }

    @objc private func commit() {
        guard let root, !busy else { return }
        let text = message.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let amending = amend.state == .on
        guard !text.isEmpty else {
            status.stringValue = "Write a commit message first"
            window?.makeFirstResponder(message)
            return
        }
        busy = true
        status.stringValue = amending ? "Amending…" : "Committing…"
        Task { @MainActor [weak self] in
            let error = await Git.commit(text, amend: amending, in: root)
            guard let self else { return }
            self.busy = false
            if let error {
                self.status.stringValue = error.split(separator: "\n").first.map(String.init) ?? error
                return
            }
            self.message.string = ""
            self.amend.state = .off
            self.amendedMessage = nil
            self.updateComposer()
            self.changed()
            self.reload()
        }
    }

    /// ⌘↩ commits; Return starts a new line; Tab moves to the list.
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            guard NSApp.currentEvent?.modifierFlags.contains(.command) == true else { return false }
            commit()
        case #selector(NSResponder.insertTab(_:)): window?.makeFirstResponder(table)
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    private var selectedCommit: GitCommit? {
        let row = table.selectedRow
        return showingHistory && history.indices.contains(row) ? history[row] : nil
    }

    private func showSelectedCommit() {
        guard let commit = selectedCommit, let root else { return NSSound.beep() }
        let show = showCommit
        close { show(commit.hash, root) }
    }

    private func copySelectedHash() {
        guard let commit = selectedCommit else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(commit.hash, forType: .string)
        status.stringValue = "Copied \(commit.short)"
    }

    @objc private func hunkClicked(_ sender: NSButton) {
        let action = HunkAction.allCases[sender.tag]
        let hunk = hunk
        let changed = changed
        close {
            hunk(action)
            if action == .stage { changed() }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { showingHistory ? history.count : rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        guard !showingHistory, rows.indices.contains(row) else { return false }
        if case .header = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if showingHistory { return true }
        guard rows.indices.contains(row) else { return false }
        if case .entry = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { showingHistory ? 38 : 24 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if showingHistory {
            guard history.indices.contains(row) else { return nil }
            return CommitRow(history[row], width: tableView.bounds.width)
        }
        guard rows.indices.contains(row) else { return nil }
        let view = tableView.makeView(withIdentifier: ChangeRow.identifier, owner: nil) as? ChangeRow ?? ChangeRow()
        switch rows[row] {
        case .header(let title, let count): view.showHeader(title, count)
        case .entry(let entry, let section):
            let letter: Character =
                switch section {
                case .staged: entry.index
                case .changes: entry.worktree
                case .untracked: "U"
                case .conflicts: "!"
                }
            view.show(entry, letter: letter)
        }
        return view
    }
}

/// One commit: short hash and summary, then author, date and refs.
@MainActor
private final class CommitRow: NSTableCellView {
    init(_ commit: GitCommit, width: CGFloat) {
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: 38))
        let title = NSTextField(labelWithString: "")
        let line = NSMutableAttributedString(
            string: commit.short + "  ",
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])
        line.append(
            NSAttributedString(
                string: commit.subject,
                attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]))
        title.attributedStringValue = line
        let detail = NSTextField(
            labelWithString: [commit.author, commit.date, commit.refs].filter { !$0.isEmpty }.joined(separator: " · "))
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        for (label, y) in [(title, 19.0), (detail, 3.0)] {
            label.lineBreakMode = .byTruncatingTail
            label.frame = CGRect(x: 12, y: y, width: width - 24, height: 16)
            label.autoresizingMask = [.width]
            addSubview(label)
        }
        setAccessibilityLabel("\(commit.subject), \(commit.author), \(commit.date)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

@MainActor
private final class ChangeRow: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ChangeRow")
    private let label = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: "")
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        label.lineBreakMode = .byTruncatingHead
        badge.font = .monospacedSystemFont(ofSize: 11, weight: .bold)
        badge.alignment = .center
        addSubview(label)
        addSubview(badge)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func showHeader(_ title: String, _ count: Int) {
        label.attributedStringValue = NSAttributedString(
            string: "\(title)  \(count)",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor,
            ])
        badge.stringValue = ""
        setAccessibilityLabel("\(title), \(count)")
    }

    func show(_ entry: GitStatus.Entry, letter: Character) {
        let name = (entry.path as NSString).lastPathComponent
        let folder = (entry.path as NSString).deletingLastPathComponent
        let text = NSMutableAttributedString(
            string: name, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
        let detail = entry.from.isEmpty ? folder : "← " + entry.from
        if !detail.isEmpty {
            text.append(
                NSAttributedString(
                    string: "  " + detail,
                    attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        label.attributedStringValue = text
        badge.stringValue = String(letter)
        badge.textColor =
            switch letter {
            case "A", "U": .systemGreen
            case "D": .systemRed
            case "!": .systemOrange
            default: .systemOrange
            }
        setAccessibilityLabel("\(entry.path), \(letter)")
    }

    override func layout() {
        super.layout()
        label.frame = CGRect(x: 12, y: (bounds.height - 17) / 2, width: bounds.width - 44, height: 17)
        badge.frame = CGRect(x: bounds.width - 26, y: (bounds.height - 15) / 2, width: 16, height: 15)
    }
}

/// A floating bar while an nvim-dap session runs: continue or pause, the
/// three steps, restart and stop. It calls nvim-dap, so the user's own
/// mappings, adapters and nvim-dap-ui keep working alongside it.
@MainActor
final class DebugToolbar: NSView {
    var perform: (DebugAction) -> Void = { _ in }
    private let background = popoverBackground()
    private let stack = NSStackView()
    private let label = NSTextField(labelWithString: "")
    private var playPause: NSButton?
    private(set) var state = DebugState()

    static let height: CGFloat = 34

    override init(frame: NSRect) {
        super.init(frame: frame)
        shadowed(self)
        addSubview(background)
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 10)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        let buttons: [(DebugAction, String, String)] = [
            (.continue, "play.fill", "Continue"), (.stepOver, "arrow.turn.down.right", "Step Over"),
            (.stepInto, "arrow.down.to.line", "Step Into"), (.stepOut, "arrow.up.to.line", "Step Out"),
            (.restart, "arrow.clockwise", "Restart"), (.terminate, "stop.fill", "Stop"),
        ]
        for (action, symbol, title) in buttons {
            let button = NSButton(
                image: NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage(),
                target: self, action: #selector(clicked(_:)))
            button.isBordered = false
            button.bezelStyle = .recessed
            button.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
            button.toolTip = title + " (nvim-dap)"
            button.setAccessibilityLabel(title)
            button.widthAnchor.constraint(equalToConstant: 26).isActive = true
            if action == .terminate { button.contentTintColor = .systemRed }
            if action == .continue { playPause = button }
            stack.addArrangedSubview(button)
        }
        stack.addArrangedSubview(label)
        addSubview(stack)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Debug")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    /// Updates the bar; returns its width.
    func show(_ state: DebugState) -> CGFloat {
        self.state = state
        isHidden = !state.active
        let running = !state.stopped
        playPause?.image = NSImage(
            systemSymbolName: running ? "pause.fill" : "play.fill",
            accessibilityDescription: running ? "Pause" : "Continue")
        playPause?.identifier = NSUserInterfaceItemIdentifier(
            running ? DebugAction.pause.rawValue : DebugAction.continue.rawValue)
        playPause?.toolTip = (running ? "Pause" : "Continue") + " (nvim-dap)"
        playPause?.setAccessibilityLabel(running ? "Pause" : "Continue")
        for view in stack.arrangedSubviews.dropFirst().prefix(3) { (view as? NSButton)?.isEnabled = state.stopped }
        var text = state.name
        if state.stopped {
            text += (text.isEmpty ? "" : " · ") + (state.reason.isEmpty ? "paused" : "paused on \(state.reason)")
        }
        label.stringValue = text
        return min(stack.fittingSize.width, 460)
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        stack.frame = bounds
    }

    @objc private func clicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let action = DebugAction(rawValue: raw) else { return }
        perform(action)
    }
}
