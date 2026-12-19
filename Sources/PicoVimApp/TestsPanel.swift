import AppKit
import PicoVimCore
import PicoVimPresentation

/// ⌃⌘T: neotest's tests with their results. neotest finds, runs and keeps
/// them; this shows them and sends each action through neotest. Return runs
/// the selection, ⌘R runs them all, ⌘. stops, ⌘O shows the selection's
/// output, double-click or ⌘↓ goes to it.
@MainActor
final class TestsPanel: OverlayPanel, NSTableViewDataSource, NSTableViewDelegate {
    var load: () async -> TestTree? = { nil }
    /// Runs an action through neotest; an error to show, or nil.
    var run: (TestAction) async -> String? = { _ in nil }

    private let header = NSTextField(labelWithString: "Tests")
    private let summary = NSTextField(labelWithString: "")
    private let note = NSTextField(labelWithString: "")
    private let runAll = NSButton(title: "Run All", target: nil, action: nil)
    private let stop = NSButton(title: "Stop", target: nil, action: nil)
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private var timer: Timer?
    private var error: String?
    private(set) var tree = TestTree()

    override init() {
        super.init()
        header.font = .boldSystemFont(ofSize: 13)
        summary.font = .systemFont(ofSize: 11)
        summary.textColor = .secondaryLabelColor
        summary.alignment = .right
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        for (button, key, action) in [
            (runAll, "r", #selector(runEverything)), (stop, ".", #selector(stopRunning)),
        ] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            button.keyEquivalent = key
            button.keyEquivalentModifierMask = .command
        }
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("test")))
        table.headerView = nil
        table.rowHeight = 22
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(goTo)
        table.onEscape = { [weak self] in self?.close() }
        table.onReturn = { [weak self] in self?.runSelection() }
        table.onKey = { [weak self] event in self?.handle(event) ?? false }
        table.setAccessibilityLabel("Tests")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        for view in [header, summary, note, runAll, stop, scroll] { addSubview(view) }
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 560, height: 440, focus: table, editorFocus: editorFocus)
        reload()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    override func willClose() {
        timer?.invalidate()
        timer = nil
    }

    private var loading = false
    private func reload() {
        guard !loading else { return }
        loading = true
        Task { [weak self] in
            guard let self else { return }
            let tree = await self.load()
            self.loading = false
            if let tree { self.show(tree) } else { self.note.stringValue = "Neovim could not read neotest." }
        }
    }

    /// Fills the list, keeping the selected test selected; for tests too.
    func show(_ tree: TestTree) {
        guard tree != self.tree || table.numberOfRows != tree.items.count else { return }
        let selectedID = selected?.id
        self.tree = tree
        table.reloadData()
        let counts = tree.counts
        let parts = [
            counts.passed > 0 ? "\(counts.passed) passed" : "", counts.failed > 0 ? "\(counts.failed) failed" : "",
            counts.skipped > 0 ? "\(counts.skipped) skipped" : "",
            counts.running > 0 ? "running \(counts.running)…" : "",
        ].filter { !$0.isEmpty }
        summary.stringValue = parts.joined(separator: " · ")
        stop.isEnabled = counts.running > 0
        runAll.isEnabled = tree.loaded && tree.ready
        if let error {
            note.stringValue = error
        } else if !tree.loaded {
            note.stringValue = "neotest is not installed. Switch this panel off in Settings ▸ Native UI."
        } else if !tree.ready {
            note.stringValue = "neotest is installed but its setup() has not run."
        } else if tree.items.isEmpty {
            note.stringValue = "neotest looks for tests once one runs. ⌘R runs them all."
        } else {
            note.stringValue = "Return runs · ⌘O output · double-click goes to the test"
        }
        let row = tree.items.firstIndex { $0.id == selectedID } ?? (tree.items.isEmpty ? -1 : 0)
        if row >= 0, table.selectedRow != row { table.selectRowIndexes([row], byExtendingSelection: false) }
    }

    private var selected: TestTree.Item? {
        tree.items.indices.contains(table.selectedRow) ? tree.items[table.selectedRow] : nil
    }

    private func apply(_ action: TestAction, closing: Bool = false) {
        if closing { close() }
        Task { [weak self] in
            guard let self else { return }
            self.error = await self.run(action)
            if !closing { self.reload() }
        }
    }

    @objc private func runEverything() { apply(.runAll) }
    @objc private func stopRunning() { apply(.stop) }
    private func runSelection() { if let item = selected { apply(.run(item.id)) } }

    @objc private func goTo() {
        guard let item = selected, !item.path.isEmpty, item.kind != "dir" else { return }
        apply(.open(path: item.path, line: item.line), closing: true)
    }

    /// ⌘O and ⌘↓ in the list; false leaves the key to the table.
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (event.keyCode, flags) {
        case (31, [.command]):
            guard let item = selected else { return true }
            apply(.output(item.id), closing: true)
        case (125, [.command]): goTo()
        default: return false
        }
        return true
    }

    override func layout() {
        super.layout()
        let stopWidth = stop.fittingSize.width + 8
        let runWidth = runAll.fittingSize.width + 8
        stop.frame = CGRect(x: bounds.width - stopWidth - 12, y: 10, width: stopWidth, height: 28)
        runAll.frame = CGRect(x: stop.frame.minX - runWidth - 4, y: 10, width: runWidth, height: 28)
        header.frame = CGRect(x: 16, y: 12, width: 60, height: 18)
        summary.frame = CGRect(x: 76, y: 14, width: runAll.frame.minX - 88, height: 16)
        note.frame = CGRect(x: 16, y: 34, width: bounds.width - 32, height: 16)
        scroll.frame = CGRect(x: 6, y: 56, width: bounds.width - 12, height: bounds.height - 62)
        table.tableColumns.first?.width = scroll.contentSize.width
    }

    // MARK: Rows

    static func symbol(_ item: TestTree.Item) -> (name: String, color: NSColor) {
        switch item.status {
        case .passed: return ("checkmark.circle.fill", .systemGreen)
        case .failed: return ("xmark.circle.fill", .systemRed)
        case .skipped: return ("minus.circle", .secondaryLabelColor)
        case .running: return ("clock", .systemOrange)
        case .none:
            switch item.kind {
            case "dir": return ("folder", .secondaryLabelColor)
            case "file": return ("doc", .secondaryLabelColor)
            case "namespace": return ("square.stack", .secondaryLabelColor)
            default: return ("circle", .tertiaryLabelColor)
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { tree.items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard tree.items.indices.contains(row) else { return nil }
        let item = tree.items[row]
        let cell = NSTableCellView()
        let indent = 8 + CGFloat(min(item.depth, 12)) * 16
        let (name, color) = Self.symbol(item)
        let icon = NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = color
        icon.frame = CGRect(x: indent, y: 3, width: 16, height: 16)
        let title = NSTextField(labelWithString: item.name)
        title.font =
            item.kind == "test"
            ? .monospacedSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 12, weight: .medium)
        title.lineBreakMode = .byTruncatingMiddle
        title.frame = CGRect(x: indent + 22, y: 3, width: tableView.bounds.width - indent - 30, height: 16)
        title.autoresizingMask = [.width]
        cell.addSubview(icon)
        cell.addSubview(title)
        let state = item.status == .none ? "" : ", \(item.status.rawValue)"
        cell.setAccessibilityLabel("\(item.kind) \(item.name)\(state)")
        return cell
    }
}
