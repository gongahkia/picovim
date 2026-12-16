import AppKit
import PicoVimCore
import PicoVimPresentation

/// ⌃⌘G: the repository's changes by section, with staging, a commit box,
/// diffs in Neovim and, with gitsigns.nvim, hunk commands for the current
/// buffer. Every action is git or Neovim's own; nothing is discarded.
@MainActor
final class SourceControlPanel: OverlayPanel, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    /// The repository root and status, or nil outside a repository.
    var load: () async -> (root: URL, status: GitStatus)? = { nil }
    var openFile: (URL) -> Void = { _ in }
    /// Path, root, and whether to compare the staged version with HEAD.
    var diff: (String, URL, Bool) -> Void = { _, _, _ in }
    var hunk: (HunkAction) -> Void = { _ in }
    /// Called after git changed the index or HEAD.
    var changed: () -> Void = {}

    private let branch = NSTextField(labelWithString: "")
    private let message = NSTextField()
    private let commitButton = NSButton(title: "Commit", target: nil, action: nil)
    private let hunks = NSStackView()
    private let status = NSTextField(labelWithString: "")
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private var root: URL?
    private var rows: [Row] = []
    private var busy = false

    private enum Row {
        case header(String, Int)
        case entry(GitStatus.Entry, section: Section)
    }

    private enum Section {
        case conflicts, staged, changes, untracked
    }

    var hasGitsigns = false {
        didSet {
            hunks.isHidden = !hasGitsigns
            needsLayout = true
        }
    }

    override init() {
        super.init()
        branch.font = .systemFont(ofSize: 13, weight: .semibold)
        branch.lineBreakMode = .byTruncatingTail
        message.placeholderString = "Message (⌘↩ commits what is staged)"
        message.delegate = self
        message.setAccessibilityLabel("Commit message")
        commitButton.bezelStyle = .rounded
        commitButton.controlSize = .small
        commitButton.target = self
        commitButton.action = #selector(commit)
        hunks.orientation = .horizontal
        hunks.spacing = 4
        let label = NSTextField(labelWithString: "Hunk:")
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        hunks.addArrangedSubview(label)
        let actions: [(HunkAction, String, String)] = [
            (.previous, "chevron.up", "Previous Hunk"), (.next, "chevron.down", "Next Hunk"),
            (.stage, "plus", "Stage Hunk"), (.reset, "arrow.uturn.backward", "Reset Hunk (undo with u)"),
            (.preview, "eye", "Preview Hunk"), (.blame, "person.text.rectangle", "Blame Line"),
        ]
        for (action, symbol, title) in actions {
            let button = NSButton(
                image: NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage(),
                target: self, action: #selector(hunkClicked(_:)))
            button.bezelStyle = .recessed
            button.isBordered = false
            button.toolTip = title + " (gitsigns)"
            button.tag = HunkAction.allCases.firstIndex(of: action) ?? 0
            button.setAccessibilityLabel(title)
            hunks.addArrangedSubview(button)
        }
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
        table.onReturn = { [weak self] in self?.diffSelected() }
        // Space stages or unstages the selected file, as in many Git tools.
        table.onSpace = { [weak self] in
            guard let self, let section = self.selectedSection else { return }
            self.stage(section != .staged)
        }
        table.setAccessibilityLabel("Changes")
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Diff", action: #selector(diffClicked), keyEquivalent: "")
        menu.addItem(withTitle: "Open File", action: #selector(openClicked), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Stage", action: #selector(stageClicked), keyEquivalent: "")
        menu.addItem(withTitle: "Unstage", action: #selector(unstageClicked), keyEquivalent: "")
        for item in menu.items { item.target = self }
        table.menu = menu
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        for view in [branch, hunks, message, commitButton, status, scroll] as [NSView] { addSubview(view) }
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 560, height: 520, focus: table, editorFocus: editorFocus)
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
        }
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 14
        let hunkWidth = hunks.isHidden ? 0 : hunks.fittingSize.width
        hunks.frame = CGRect(x: bounds.width - inset - hunkWidth, y: 10, width: hunkWidth, height: 24)
        branch.frame = CGRect(x: inset, y: 14, width: bounds.width - 2 * inset - hunkWidth - 8, height: 18)
        let buttonWidth = commitButton.fittingSize.width
        commitButton.frame = CGRect(x: bounds.width - inset - buttonWidth, y: 42, width: buttonWidth, height: 22)
        message.frame = CGRect(x: inset, y: 42, width: commitButton.frame.minX - inset - 8, height: 22)
        status.frame = CGRect(x: inset, y: 72, width: bounds.width - 2 * inset, height: 16)
        scroll.frame = CGRect(x: 4, y: 94, width: bounds.width - 8, height: bounds.height - 100)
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
            status.stringValue = "↩ diff · double-click opens · right-click stages · unsaved buffers are not included"
        }
        commitButton.isEnabled = !git.staged.isEmpty
        message.isEnabled = root != nil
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

    private func stage(_ add: Bool) {
        guard let entry = targetEntry, let root, !busy else { return NSSound.beep() }
        busy = true
        Task { @MainActor [weak self] in
            let error = add ? await Git.stage([entry.path], in: root) : await Git.unstage([entry.path], in: root)
            guard let self else { return }
            self.busy = false
            if let error { self.status.stringValue = error }
            self.changed()
            self.reload()
        }
    }

    @objc private func commit() {
        guard let root, !busy else { return }
        let text = message.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            status.stringValue = "Write a commit message first"
            window?.makeFirstResponder(message)
            return
        }
        busy = true
        status.stringValue = "Committing…"
        Task { @MainActor [weak self] in
            let error = await Git.commit(text, in: root)
            guard let self else { return }
            self.busy = false
            if let error {
                self.status.stringValue = error.split(separator: "\n").first.map(String.init) ?? error
                return
            }
            self.message.stringValue = ""
            self.changed()
            self.reload()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                commit()
            } else {
                window?.makeFirstResponder(table)
            }
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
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

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .header = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .entry = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { 24 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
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
            default: .systemYellow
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
