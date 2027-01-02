import AppKit
import PicoVimCore
import PicoVimMac
import PicoVimPresentation

/// ⌃⌘G: the repository's changes by section, each opening into its diff in
/// place, with staging, discarding, a commit message editor (amend included),
/// the history with what is not pulled or pushed yet first and, with gitsigns.nvim,
/// hunk commands for the current buffer. Every action is git or Neovim's own.
@MainActor
final class SourceControlPanel: OverlayPanel, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate,
    NSMenuDelegate
{
    /// The repository root and status, or nil outside a repository.
    var load: () async -> (root: URL, status: GitStatus)? = { nil }
    var openFile: (URL) -> Void = { _ in }
    /// Path, root, and whether to compare the staged version with HEAD.
    var diff: (String, URL, Bool) -> Void = { _, _, _ in }
    var hunk: (HunkAction) -> Void = { _ in }
    /// Neovim's colours for rows of a text, by its file name.
    var colors: (String, String, [Int]) async -> [Int: [FileDiff.Span]] = { _, _, _ in [:] }
    /// Called after git changed the index, HEAD or a file.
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
    private var changes = GitStatus()
    private var counts: [Section: [String: (added: Int, removed: Int)]] = [:]
    private var history: [GitCommit] = []
    private var unpushed: [String]?
    private var incoming: (commits: [GitCommit], fetched: Date?)?
    /// Diffs by the row they belong to; empty while git is asked.
    private var diffs: [String: [FileDiff]] = [:]
    private var open: Set<String> = []
    private var openedFirst = false
    /// Goes up as the changes are read again, so late diffs are dropped.
    private var generation = 0
    private var showingHistory = false
    /// Where to go once a diff is read again: its row's key and which change.
    private var resume: (key: String, change: Int)?
    /// The ends of a selection ⇧↑ and ⇧↓ are growing.
    private var stretch: (anchor: Int, lead: Int)?
    /// Sizes as first seen, so files keep their places while parts of them
    /// are staged.
    private var sizes: [String: Int] = [:]
    private static let byNameKey = "SourceControlSortsByName"
    private var byName: Bool {
        get { UserDefaults.standard.bool(forKey: Self.byNameKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.byNameKey) }
    }
    private var stagedCount = 0
    /// The message amend filled in, so unticking can take it back out.
    private var amendedMessage: String?
    private let changesMenu = NSMenu()
    private var busy = false

    private static let fileHint =
        "↩ diff · space stages · ⌘⌫ discards · ↓ into a diff picks a change · unsaved buffers are not included"
    private static let partHint = "Selected lines: space stages or unstages · ⌘⌫ discards · ⇧↑ ⇧↓ picks more or fewer"

    private enum Row {
        case header(String, Int)
        case entry(GitStatus.Entry, section: Section)
        case commit(GitCommit)
        case file(FileDiff)
        case hunk(String)
        case line(FileDiff.Line)
        case note(String)

        /// A removed or added line.
        var isChange: Bool {
            if case .line(let line) = self { line.kind != .context } else { false }
        }

        /// What its diff is kept under; nil for a row without one.
        var key: String? {
            switch self {
            case .entry(let entry, let section): "\(section) \(entry.path)"
            case .commit(let commit): commit.hash
            default: nil
            }
        }
    }

    private enum Section {
        case conflicts, staged, changes, untracked
    }

    /// The most lines of one diff listed here; Neovim shows the rest.
    private static let lineLimit = 2000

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
        table.floatsGroupRows = false  // a heading has no background to float on
        table.backgroundColor = .clear
        table.style = .plain
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openClicked)
        table.onEscape = { [weak self] in self?.close() }
        table.action = #selector(rowClicked)
        table.onReturn = { [weak self] in self?.toggle() }
        table.onKey = { [weak self] event in self?.handle(event) ?? false }
        // Space stages or unstages what is selected, as in many Git tools.
        table.onSpace = { [weak self] in
            guard let self, !self.showingHistory, let section = self.selectedSection else { return }
            self.stageSelected(section != .staged)
        }
        table.onCopy = { [weak self] in self?.copySelectedHash() }
        table.setAccessibilityLabel("Changes")
        changesMenu.addItem(withTitle: "Show Diff", action: #selector(toggleClicked), keyEquivalent: "")
        changesMenu.addItem(withTitle: "Compare in Neovim", action: #selector(diffClicked), keyEquivalent: "")
        changesMenu.addItem(withTitle: "Open File", action: #selector(openClicked), keyEquivalent: "")
        changesMenu.addItem(.separator())
        changesMenu.addItem(withTitle: "Stage", action: #selector(stageClicked), keyEquivalent: "")
        changesMenu.addItem(withTitle: "Unstage", action: #selector(unstageClicked), keyEquivalent: "")
        changesMenu.addItem(.separator())
        changesMenu.addItem(withTitle: "Stage All", action: #selector(stageAllClicked), keyEquivalent: "")
        changesMenu.addItem(withTitle: "Unstage All", action: #selector(unstageAllClicked), keyEquivalent: "")
        changesMenu.addItem(.separator())
        changesMenu.addItem(withTitle: "Discard Changes…", action: #selector(discardClicked), keyEquivalent: "")
        changesMenu.addItem(.separator())
        changesMenu.addItem(withTitle: "Important Files First", action: #selector(orderClicked), keyEquivalent: "")
        for item in changesMenu.items { item.target = self }
        changesMenu.delegate = self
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
        present(in: host, width: 820, height: 680, focus: table, editorFocus: editorFocus)
        branch.stringValue = "Source Control"
        status.stringValue = "Reading git status…"
        reload()
    }

    func reload(note: String = "") {
        Task { @MainActor [weak self] in
            guard let self, let loaded = await self.load() else {
                self?.root = nil
                self?.show(GitStatus(), note: "Not in a Git repository")
                return
            }
            async let staged = Git.counts(staged: true, in: loaded.root)
            async let unstaged = Git.counts(staged: false, in: loaded.root)
            self.counts = await [.staged: staged, .changes: unstaged]
            self.root = loaded.root
            self.show(loaded.status, note: note)
            if self.showingHistory { self.loadHistory() }
        }
    }

    private func loadHistory() {
        guard let root else { return }
        Task { @MainActor [weak self] in
            async let log = Git.log(root)
            async let waiting = Git.unpushed(root)
            async let upstream = Git.incoming(root)
            let (commits, unpushed, incoming) = await (log, waiting, upstream)
            guard let self, self.showingHistory else { return }
            self.history = commits
            self.unpushed = unpushed
            self.incoming = incoming
            self.rebuild()
            self.status.stringValue = commits.isEmpty ? "No commits yet" : self.historyHint
        }
    }

    private var historyHint: String {
        var parts: [String] = []
        if unpushed == nil {
            parts.append("No remote to push to")
        } else if unpushed == [] {
            parts.append(incoming?.commits.isEmpty == true ? "Nothing to push or pull" : "Everything is pushed")
        }
        // Git knows what to pull only from the last fetch, which PicoVim never runs.
        if let fetched = incoming?.fetched {
            let ago = RelativeDateTimeFormatter().localizedString(for: fetched, relativeTo: Date())
            parts.append("Fetched " + (fetched.timeIntervalSinceNow > -60 ? "just now" : ago))
        }
        return (parts + ["↩ diff", "⌘↩ opens in Neovim", "⌘C copies the hash"]).joined(separator: " · ")
    }

    // MARK: Rows

    /// Lists the current mode's rows with every open diff under its own.
    private func rebuild() {
        let place = owner(table.selectedRow)
        let selected = place.flatMap { rows[$0].key }
        let lines =
            place.map { place in table.selectedRowIndexes.filter { rows[$0].isChange }.map { $0 - place } } ?? []
        rows = []
        if showingHistory {
            let toPull = incoming?.commits ?? []
            if !toPull.isEmpty {
                rows.append(.header("Not Pulled", toPull.count))
                for commit in toPull { add(.commit(commit)) }
            }
            let waiting = Set(unpushed ?? [])
            let first = history.filter { waiting.contains($0.hash) }
            if !first.isEmpty {
                rows.append(.header("Not Pushed", waiting.count))
                for commit in first { add(.commit(commit)) }
            }
            let rest = history.filter { !waiting.contains($0.hash) }
            if !rows.isEmpty, !rest.isEmpty { rows.append(.header("Pushed", 0)) }
            for commit in rest { add(.commit(commit)) }
        } else {
            let sections: [(String, [GitStatus.Entry], Section)] = [
                ("Merge Conflicts", changes.conflicts, .conflicts), ("Staged Changes", changes.staged, .staged),
                ("Changes", changes.changes, .changes), ("Untracked", changes.untracked, .untracked),
            ]
            for (title, entries, section) in sections where !entries.isEmpty {
                rows.append(.header(title, entries.count))
                for (path, lines) in counts[section] ?? [:] where sizes[path] == nil {
                    sizes[path] = lines.added + lines.removed
                }
                let ordered =
                    byName
                    ? entries : FileImportance.sorted(entries, path: \.path, size: { sizes[$0.path] ?? 0 })
                for entry in ordered { add(.entry(entry, section: section)) }
            }
        }
        table.reloadData()
        let index = rows.firstIndex { $0.key != nil && $0.key == selected } ?? rows.firstIndex { $0.key != nil }
        if let index {
            // Lines stay selected only while the same diff is listed.
            let kept = IndexSet(lines.map { $0 + index })
            let holds = !kept.isEmpty && rows[index].key == selected && kept.allSatisfy { isChange($0, of: index) }
            table.selectRowIndexes(holds ? kept : [index], byExtendingSelection: false)
        }
        fit(scroll)
        goOn()
    }

    private func isChange(_ row: Int, of owner: Int? = nil) -> Bool {
        rows.indices.contains(row) && rows[row].isChange && (owner == nil || self.owner(row) == owner)
    }

    /// The change around a changed line, as one run of rows.
    private func change(at row: Int) -> Range<Int> {
        var (start, end) = (row, row + 1)
        while isChange(start - 1) { start -= 1 }
        while isChange(end) { end += 1 }
        return start..<end
    }

    private func changes(of owner: Int) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var row = owner + 1
        while row < rows.count, self.owner(row) == owner {
            if isChange(row) {
                result.append(change(at: row))
                row = result[result.count - 1].upperBound
            } else {
                row += 1
            }
        }
        return result
    }

    /// After a part is staged or discarded, on to the next change.
    private func goOn() {
        guard let resume, let place = rows.firstIndex(where: { $0.key == resume.key }), diffs[resume.key] != nil
        else { return }
        self.resume = nil
        let changes = changes(of: place)
        guard !changes.isEmpty else { return }
        select(changes[min(resume.change, changes.count - 1)])
    }

    private func select(_ lines: Range<Int>) {
        table.selectRowIndexes(IndexSet(integersIn: lines), byExtendingSelection: false)
        table.scrollRowToVisible(lines.upperBound - 1)
        table.scrollRowToVisible(lines.lowerBound)
    }

    /// ↑ and ↓ go from file to file and through the changes of open diffs.
    private func move(_ step: Int) {
        guard let end = step > 0 ? table.selectedRowIndexes.last : table.selectedRowIndexes.first else { return }
        var row = end + step
        while rows.indices.contains(row) {
            if rows[row].key != nil {
                table.selectRowIndexes([row], byExtendingSelection: false)
                return table.scrollRowToVisible(row)
            }
            if isChange(row), !showingHistory { return select(change(at: row)) }
            row += step
        }
    }

    /// ⇧↑ and ⇧↓ move one end of the selected lines, within their file.
    private func extend(_ step: Int) {
        let selected = table.selectedRowIndexes
        guard let first = selected.first, let last = selected.last, isChange(first), let place = owner(first) else {
            return NSSound.beep()
        }
        var ends = stretch ?? (step > 0 ? (first, last) : (last, first))
        var row = ends.lead + step
        while rows.indices.contains(row), owner(row) == place, !isChange(row) { row += step }
        guard isChange(row, of: place) else { return }
        ends.lead = row
        let range = min(ends.anchor, row)...max(ends.anchor, row)
        table.selectRowIndexes(IndexSet(range.filter { isChange($0) }), byExtendingSelection: false)
        stretch = ends
        table.scrollRowToVisible(row)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        stretch = nil
        guard [Self.fileHint, Self.partHint].contains(status.stringValue) else { return }
        status.stringValue = selectedPart == nil ? Self.fileHint : Self.partHint
    }

    /// The selected lines of a changed file's diff; nil when a file is.
    private var selectedPart: DiffPart? {
        guard !showingHistory else { return nil }
        let lines = table.selectedRowIndexes.compactMap { row -> FileDiff.Line? in
            if isChange(row), case .line(let line) = rows[row] { line } else { nil }
        }
        return lines.isEmpty ? nil : DiffPart(lines)
    }

    private func add(_ row: Row) {
        rows.append(row)
        guard let key = row.key, open.contains(key), let files = diffs[key] else { return }
        if files.isEmpty { rows.append(.note("No changes to show")) }
        var left = Self.lineLimit
        let ordered =
            byName ? files : FileImportance.sorted(files, path: \.path, size: { $0.added + $0.removed })
        for file in ordered {
            if case .commit = row { rows.append(.file(file)) }
            if file.binary {
                rows.append(.note("Binary file"))
            } else if file.hunks.isEmpty {
                rows.append(.note("No lines changed"))
            }
            for (index, hunk) in file.hunks.enumerated() where left > 0 {
                if index > 0 || !hunk.title.isEmpty { rows.append(.hunk(hunk.title)) }
                rows += hunk.lines.prefix(left).map { .line($0) }
                left -= hunk.lines.count
            }
            if left <= 0 {
                rows.append(.note("The rest is too long to list here · ⌘↩ opens it in Neovim"))
                break
            }
        }
    }

    /// Opens the selected row's diff under it, or folds it away.
    private func toggle(_ row: Int? = nil, open wanted: Bool? = nil) {
        guard let index = owner(row ?? table.selectedRow), let key = rows[index].key, let root else {
            return NSSound.beep()
        }
        if case .entry(let entry, _) = rows[index], entry.conflicted { return diffSelected() }
        let show = wanted ?? !open.contains(key)
        guard show != open.contains(key) else { return }
        if show {
            open.insert(key)
            if diffs[key] == nil { read(rows[index], key: key, root: root) } else { rebuild() }
        } else {
            open.remove(key)
            table.selectRowIndexes([index], byExtendingSelection: false)
            rebuild()
        }
    }

    /// Reads a diff and lists it, then colours it when Neovim answers.
    private func read(_ row: Row, key: String, root: URL) {
        let generation = generation
        Task { @MainActor [weak self] in
            var files: [FileDiff] = []
            var names: (FileDiff) -> (old: String, new: String?) = { _ in ("", nil) }
            switch row {
            case .entry(let entry, let section):
                files = await Git.diff(entry, staged: section == .staged, in: root).map { [$0] } ?? []
                let from = entry.from.isEmpty ? entry.path : entry.from
                if section == .staged {
                    names = { _ in ("HEAD:" + from, ":" + entry.path) }
                } else {
                    names = { _ in (":" + entry.path, nil) }
                }
            case .commit(let commit):
                files = await Git.diff(commit: commit.hash, in: root)
                names = { file in
                    let from = file.from.isEmpty ? file.path : file.from
                    return ("\(commit.hash)^:\(from)", "\(commit.hash):\(file.path)")
                }
            default: return
            }
            guard let self, self.current(row, root, generation) else { return }
            self.diffs[key] = files
            self.rebuild()
            var left = Self.lineLimit
            for index in files.indices where left > 0 && !files[index].binary {
                left -= files[index].hunks.reduce(0) { $0 + $1.lines.count }
                guard self.superview != nil, self.open.contains(key) else { return }
                files[index] = await self.colored(files[index], names: names(files[index]), root: root)
            }
            guard self.current(row, root, generation) else { return }
            self.diffs[key] = files
            self.rebuild()
        }
    }

    /// Whether a diff read for `row` still describes it; a commit never changes.
    private func current(_ row: Row, _ root: URL, _ generation: Int) -> Bool {
        if case .commit = row { return self.root == root }
        return self.root == root && self.generation == generation
    }

    private func colored(_ file: FileDiff, names: (old: String, new: String?), root: URL) async -> FileDiff {
        var file = file
        for old in [true, false] {
            let rows = file.hunks.flatMap(\.lines).filter { ($0.kind == .removed) == old }.map { old ? $0.old : $0.new }
            guard !rows.isEmpty else { continue }
            let data: Data?
            if old {
                data = await Git.contents(names.old, in: root)
            } else if let new = names.new {
                data = await Git.contents(new, in: root)
            } else {
                data = try? Data(contentsOf: root.appendingPathComponent(file.path))
            }
            guard let data, data.count < 500_000 else { continue }
            let texts = FileDiff.lines(data)
            let path = old && !file.from.isEmpty ? file.from : file.path
            let found = await colors(path, texts.joined(separator: "\n"), Array(rows.prefix(Self.lineLimit)))
            for h in file.hunks.indices {
                for l in file.hunks[h].lines.indices where (file.hunks[h].lines[l].kind == .removed) == old {
                    let line = file.hunks[h].lines[l]
                    let row = old ? line.old : line.new
                    // The file may have been written since git read it.
                    guard texts.indices.contains(row - 1), texts[row - 1] == line.text else { continue }
                    file.hunks[h].lines[l].colors = found[row] ?? []
                }
            }
        }
        return file
    }

    /// A click on a row's triangle opens or folds its diff.
    @objc private func rowClicked() {
        let row = table.clickedRow
        guard rows.indices.contains(row), rows[row].key != nil, let event = NSApp.currentEvent,
            table.convert(event.locationInWindow, from: nil).x < 26
        else { return }
        toggle(row)
    }

    @objc private func toggleClicked() { toggle() }

    @objc private func orderClicked() {
        byName.toggle()
        rebuild()
    }

    /// The menu acts on what is highlighted, so a click elsewhere moves it.
    func menuNeedsUpdate(_ menu: NSMenu) {
        let row = table.clickedRow
        if rows.indices.contains(row), !table.selectedRowIndexes.contains(row) {
            if isChange(row) {
                table.selectRowIndexes(IndexSet(integersIn: change(at: row)), byExtendingSelection: false)
            } else if let owner = owner(row) {
                table.selectRowIndexes([owner], byExtendingSelection: false)
            }
        }
        let part = selectedPart != nil
        let section = selectedSection
        for item in menu.items {
            switch item.action {
            case #selector(stageClicked):
                item.title = part ? "Stage Selected Lines" : "Stage"
                item.isHidden = section == .staged
            case #selector(unstageClicked):
                item.title = part ? "Unstage Selected Lines" : "Unstage"
                item.isHidden = section != .staged
            case #selector(discardClicked):
                item.title = part ? "Discard Selected Lines…" : "Discard Changes…"
                item.isHidden = section == .staged || section == .conflicts
            case #selector(toggleClicked):
                item.title =
                    owner(table.selectedRow).flatMap { rows[$0].key }.map(open.contains) == true
                    ? "Hide Diff" : "Show Diff"
            case #selector(orderClicked): item.state = byName ? .off : .on
            default: break
            }
        }
    }

    /// → and ← open and fold a diff, ⌘↩ goes to Neovim, ⌘⌫ discards.
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (event.keyCode, flags) {
        case (125, []): move(1)
        case (126, []): move(-1)
        case (125, .shift): extend(1)
        case (126, .shift): extend(-1)
        case (124, []): toggle(open: true)
        case (123, []): toggle(open: false)
        case (36, .command), (76, .command):
            if showingHistory { showSelectedCommit() } else { diffSelected() }
        case (51, .command) where !showingHistory: discard()
        default: return false
        }
        return true
    }

    // MARK: Discarding

    @objc private func discardClicked() { discard() }

    /// Asks, then takes the file back to its staged version. A copy of what
    /// goes is in the Trash.
    private func discard() {
        guard let entry = targetEntry, let section = selectedSection, let root, !busy, let window else {
            return NSSound.beep()
        }
        guard section == .changes || section == .untracked else {
            status.stringValue = section == .staged ? "Unstage it first, then discard" : "Resolve the conflict first"
            return
        }
        let name = (entry.path as NSString).lastPathComponent
        if let part = selectedPart { return discard(part, name: name, window: window) }
        let alert = NSAlert()
        alert.messageText = section == .untracked ? "Move “\(name)” to the Trash?" : "Discard the changes to “\(name)”?"
        alert.informativeText =
            section == .untracked
            ? "Git does not track this file, so the Trash holds the only copy."
            : entry.worktree == "D"
                ? "The deleted file comes back."
                : "The file goes back to its last staged or committed version. A copy with your changes goes to the Trash."
        alert.addButton(withTitle: section == .untracked ? "Move to Trash" : "Discard Changes").hasDestructiveAction =
            true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .alertFirstButtonReturn, let self, !self.busy else { return }
            self.busy = true
            Task { @MainActor [weak self] in
                let error = await Git.discard(entry, in: root) { url in
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                }
                guard let self else { return }
                self.busy = false
                self.changed()
                self.reload(note: error ?? "\(name) is in the Trash as it was")
            }
        }
    }

    private func discard(_ part: DiffPart, name: String, window: NSWindow) {
        let count = table.selectedRowIndexes.count
        let alert = NSAlert()
        alert.messageText = "Discard \(count == 1 ? "the selected line" : "\(count) selected lines") of “\(name)”?"
        alert.informativeText =
            "Added lines go and removed ones come back. A copy of the file as it is now goes to the Trash."
        alert.addButton(withTitle: "Discard Lines").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .alertFirstButtonReturn else { return }
            self?.apply(.discard, part, note: "\(name) is in the Trash as it was")
        }
    }

    /// Stages, unstages or discards the selected lines, then selects the
    /// next change.
    private func apply(_ action: DiffPart.Action, _ part: DiffPart, note: String = "") {
        guard let place = owner(table.selectedRow), case .entry(let entry, let section) = rows[place],
            let key = rows[place].key, let shown = diffs[key]?.first, let root, !busy
        else { return NSSound.beep() }
        busy = true
        let first = table.selectedRowIndexes.first ?? place
        let change = changes(of: place).firstIndex { $0.contains(first) } ?? 0
        Task { @MainActor [weak self] in
            let error = await Git.apply(action, part, of: entry, shown: shown, in: root) { url in
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
            guard let self else { return }
            self.busy = false
            // Staging part of a new file moves the rest to Changes.
            let next = section == .untracked && action == .stage ? Section.changes : section
            if let key = Row.entry(entry, section: next).key, error == nil { self.resume = (key, change) }
            self.changed()
            self.reload(note: error ?? note)
        }
    }

    @objc private func modeChanged() {
        showingHistory = modes.selectedSegment == 1
        table.menu = showingHistory ? nil : changesMenu
        table.setAccessibilityLabel(showingHistory ? "History" : "Changes")
        history = []
        rows = []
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
        guard !showingHistory else { return }
        // A file keeps its diff open as it moves between sections.
        var before: [String: Set<String>] = [:]
        for row in rows {
            guard case .entry(let entry, _) = row, let key = row.key, open.contains(key) else { continue }
            before[entry.path, default: []].insert(key)
        }
        let selected = target
        changes = git
        generation += 1
        let hashes = open.filter { !$0.contains(" ") }
        open = hashes
        diffs = diffs.filter { hashes.contains($0.key) }
        rebuild()
        if let resume, !rows.contains(where: { $0.key == resume.key }) { self.resume = nil }
        let places = rows.indices.filter {
            if case .entry(let entry, _) = rows[$0] { entry.path == selected?.entry.path } else { false }
        }
        let same = places.first {
            if case .entry(_, let section) = rows[$0] { section == selected?.section } else { false }
        }
        if let index = same ?? places.first { table.selectRowIndexes([index], byExtendingSelection: false) }
        // The first file's diff shows at once.
        if !openedFirst, let place = owner(table.selectedRow), let key = rows[place].key, let entry = selectedEntry {
            before[entry.path] = [key]
        }
        openedFirst = true
        if let root {
            let listed = Set(rows.compactMap(\.key))
            for case .entry(let entry, let section) in rows where !entry.conflicted {
                let row = Row.entry(entry, section: section)
                guard let key = row.key, let keys = before[entry.path],
                    keys.contains(key) || keys.isDisjoint(with: listed)
                else { continue }
                open.insert(key)
                read(row, key: key, root: root)
            }
        }
        branch.stringValue =
            root == nil ? "Source Control" : "⎇ \(git.branch)" + (git.tracking.isEmpty ? "" : "  (\(git.tracking))")
        if !note.isEmpty {
            status.stringValue = note
        } else if git.entries.isEmpty {
            status.stringValue = "No changes"
        } else {
            status.stringValue = Self.fileHint
        }
        stagedCount = git.staged.count
        message.isEditable = root != nil
        updateComposer()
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

    /// The file or commit a row belongs to.
    private func owner(_ row: Int) -> Int? {
        guard rows.indices.contains(row) else { return nil }
        var row = row
        while row > 0, rows[row].key == nil {
            if case .header = rows[row] { return nil }
            row -= 1
        }
        return rows[row].key == nil ? nil : row
    }

    private var target: (entry: GitStatus.Entry, section: Section)? {
        guard let row = owner(table.selectedRow), case .entry(let entry, let section) = rows[row] else { return nil }
        return (entry, section)
    }

    private var selectedEntry: GitStatus.Entry? { target?.entry }
    private var targetEntry: GitStatus.Entry? { target?.entry }
    private var selectedSection: Section? { target?.section }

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

    @objc private func stageClicked() { stageSelected(true) }
    @objc private func unstageClicked() { stageSelected(false) }

    private func stageSelected(_ add: Bool) {
        if let part = selectedPart { return apply(add ? .stage : .unstage, part) }
        stage(add, paths: targetEntry.map { [$0.path] } ?? [])
    }

    /// Conflicts are left out: staging one marks it resolved.
    @objc private func stageAllClicked() { stage(true, paths: paths(in: [.changes, .untracked])) }
    @objc private func unstageAllClicked() { stage(false, paths: paths(in: [.staged])) }

    private func paths(in sections: [Section]) -> [String] {
        rows.compactMap {
            if case .entry(let entry, let section) = $0, sections.contains(section) { entry.path } else { nil }
        }
    }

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
        guard rows.indices.contains(row), case .commit(let commit) = rows[row] else { return nil }
        return commit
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

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if rows.indices.contains(row), case .header = rows[row] { return true }
        return false
    }

    /// One file or commit, or any changed lines of one file. A click left of
    /// a line's text takes its whole change.
    func tableView(
        _ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet
    ) -> IndexSet {
        let current = tableView.selectedRowIndexes
        let event = NSApp.currentEvent
        let clicked = event.map { tableView.row(at: tableView.convert($0.locationInWindow, from: nil)) } ?? -1
        let row = proposed.contains(clicked) ? clicked : proposed.subtracting(current).first ?? proposed.first ?? -1
        guard rows.indices.contains(row) else { return current }
        if rows[row].key != nil { return [row] }
        guard !showingHistory, let place = owner(row) else { return current }
        let lines = proposed.filteredIndexSet { isChange($0, of: place) }
        guard !lines.isEmpty else { return current }
        if proposed.count == 1, let event, event.type == .leftMouseDown,
            tableView.convert(event.locationInWindow, from: nil).x < 58
        {
            return IndexSet(integersIn: change(at: row))
        }
        return lines
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return 24 }
        return switch rows[row] {
        case .commit: 38
        case .line(let line): DiffLineView.height(line, width: tableView.bounds.width)
        default: 24
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let isOpen = rows[row].key.map(open.contains) ?? false
        if case .commit(let commit) = rows[row] {
            return CommitRow(commit, open: isOpen, width: tableView.bounds.width)
        }
        if case .line(let line) = rows[row] {
            let view =
                tableView.makeView(withIdentifier: DiffLineView.identifier, owner: nil) as? DiffLineView
                ?? DiffLineView()
            view.show(line)
            return view
        }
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
            view.show(
                path: entry.path, from: entry.from, letter: letter, open: entry.conflicted ? nil : isOpen,
                counts: counts[section]?[entry.path])
        case .file(let file): view.show(path: file.path, from: file.from, counts: (file.added, file.removed))
        case .hunk(let title): view.showNote(title, code: true)
        case .note(let text): view.showNote(text)
        case .commit, .line: break
        }
        return view
    }
}

/// One commit: short hash and summary, then author, date and refs.
@MainActor
private final class CommitRow: NSTableCellView {
    init(_ commit: GitCommit, open: Bool, width: CGFloat) {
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
            label.frame = CGRect(x: 26, y: y, width: width - 38, height: 16)
            label.autoresizingMask = [.width]
            addSubview(label)
        }
        let triangle = disclosureTriangle(open)
        triangle.frame = CGRect(x: 8, y: 19, width: 14, height: 16)
        addSubview(triangle)
        setAccessibilityLabel("\(commit.subject), \(commit.author), \(commit.date)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

@MainActor
private func disclosureTriangle(_ open: Bool) -> NSImageView {
    let view = NSImageView()
    setTriangle(view, open)
    return view
}

@MainActor
private func setTriangle(_ view: NSImageView, _ open: Bool) {
    view.image = NSImage(
        systemSymbolName: open ? "chevron.down" : "chevron.right",
        accessibilityDescription: open ? "Diff shown" : "Diff hidden")
    view.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
    view.contentTintColor = .secondaryLabelColor
}

/// A section's title, a changed file, or a word between parts of a diff.
@MainActor
private final class ChangeRow: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ChangeRow")
    private let label = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: "")
    private let counts = NSTextField(labelWithString: "")
    private let triangle = disclosureTriangle(false)
    private var indent: CGFloat = 12
    private var tinted = false
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        label.lineBreakMode = .byTruncatingHead
        badge.font = .monospacedSystemFont(ofSize: 11, weight: .bold)
        badge.alignment = .center
        counts.alignment = .right
        for view in [label, badge, counts, triangle] as [NSView] { addSubview(view) }
    }

    private func reset(indent: CGFloat, open: Bool? = nil, tinted: Bool = false) {
        badge.stringValue = ""
        counts.stringValue = ""
        triangle.isHidden = open == nil
        if let open { setTriangle(triangle, open) }
        label.lineBreakMode = .byTruncatingHead
        self.indent = indent
        self.tinted = tinted
        needsLayout = true
        needsDisplay = true
    }

    /// A gap in a diff, with the function git names, or a remark.
    func showNote(_ text: String, code: Bool = false) {
        reset(indent: code ? 62 : 26, tinted: code)
        label.lineBreakMode = .byTruncatingTail
        label.attributedStringValue = NSAttributedString(
            string: code && text.isEmpty ? "⋯" : text,
            attributes: [
                .font: code ? DiffLineView.font : .systemFont(ofSize: 12),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])
        setAccessibilityLabel(text.isEmpty ? "Lines left out" : text)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard tinted else { return }
        NSColor.labelColor.withAlphaComponent(0.04).setFill()
        bounds.fill(using: .sourceOver)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func showHeader(_ title: String, _ count: Int) {
        reset(indent: 12)
        label.attributedStringValue = NSAttributedString(
            string: count > 0 ? "\(title)  \(count)" : title,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor,
            ])
        setAccessibilityLabel(count > 0 ? "\(title), \(count)" : title)
    }

    /// `open` is nil for a row that does not open.
    func show(
        path: String, from: String, letter: Character? = nil, open: Bool? = nil,
        counts lines: (added: Int, removed: Int)? = nil
    ) {
        reset(indent: 26, open: open)
        let name = (path as NSString).lastPathComponent
        let folder = (path as NSString).deletingLastPathComponent
        let color: NSColor = FileImportance(path: path).minor ? .secondaryLabelColor : .labelColor
        let text = NSMutableAttributedString(
            string: name, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: color])
        let detail = from.isEmpty ? folder : "← " + from
        if !detail.isEmpty {
            text.append(
                NSAttributedString(
                    string: "  " + detail,
                    attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        label.attributedStringValue = text
        let numbers = NSMutableAttributedString()
        for (count, sign, color) in [
            (lines?.added ?? 0, "+", NSColor.systemGreen), (lines?.removed ?? 0, "−", NSColor.systemRed),
        ] where count > 0 {
            numbers.append(
                NSAttributedString(
                    string: "  \(sign)\(count)",
                    attributes: [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: color,
                    ]))
        }
        counts.attributedStringValue = numbers
        let added = lines.map { ", \($0.added) added, \($0.removed) removed" } ?? ""
        guard let letter else { return setAccessibilityLabel(path + added) }
        badge.stringValue = String(letter)
        badge.textColor =
            switch letter {
            case "A", "U": .systemGreen
            case "D": .systemRed
            case "!": .systemOrange
            default: .systemOrange
            }
        setAccessibilityLabel("\(path), \(letter)\(added)")
    }

    override func layout() {
        super.layout()
        let room = counts.stringValue.isEmpty ? 0 : ceil(counts.attributedStringValue.size().width) + 6
        triangle.frame = CGRect(x: 8, y: (bounds.height - 16) / 2, width: 14, height: 16)
        counts.frame = CGRect(x: bounds.width - 32 - room, y: (bounds.height - 15) / 2, width: room, height: 15)
        label.frame = CGRect(
            x: indent, y: (bounds.height - 17) / 2, width: max(0, bounds.width - 32 - room - indent), height: 17)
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
