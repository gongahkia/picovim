import AppKit
import PicoVimCore
import PicoVimPresentation

/// ⌃⌘L: Neovim's language server clients, those of the current file first,
/// with their state, root, files and capabilities. ⌘R restarts the selected
/// one for the same files, ⌘⌫ stops it, ⌘L opens Neovim's LSP log.
/// Installing servers stays with Packages and Mason.
@MainActor
final class LanguageServersPanel: OverlayPanel, NSTableViewDataSource, NSTableViewDelegate {
    var load: () async -> LanguageServerList? = { nil }
    /// Runs an action; an error to show, or nil.
    var run: (LanguageServerAction) async -> String? = { _ in nil }

    private let header = NSTextField(labelWithString: "Language Servers")
    private let note = NSTextField(labelWithString: "")
    private let restart = NSButton(title: "Restart", target: nil, action: nil)
    private let stop = NSButton(title: "Stop", target: nil, action: nil)
    private let log = NSButton(title: "Open Log", target: nil, action: nil)
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private(set) var list = LanguageServerList()

    override init() {
        super.init()
        header.font = .boldSystemFont(ofSize: 13)
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        for (button, key, modifiers, action) in [
            (restart, "r", NSEvent.ModifierFlags.command, #selector(restartSelected)),
            (stop, "\u{8}", .command, #selector(stopSelected)),
            (log, "l", .command, #selector(openLog)),
        ] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.target = self
            button.action = action
            button.keyEquivalent = key
            button.keyEquivalentModifierMask = modifiers
        }
        restart.toolTip = "Stop the server and start it again for the same files (⌘R)"
        stop.toolTip = "Stop the server (⌘⌫)"
        log.toolTip = "Open Neovim's LSP log read-only in a split (⌘L)"
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("server")))
        table.headerView = nil
        table.rowHeight = 52
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.allowsTypeSelect = false
        table.onEscape = { [weak self] in self?.close() }
        table.setAccessibilityLabel("Language servers")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        for view in [header, note, restart, stop, log, scroll] { addSubview(view) }
    }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 620, height: 400, focus: table, editorFocus: editorFocus)
        reload(select: nil)
    }

    private func reload(select name: String?) {
        Task { [weak self] in
            guard let self else { return }
            guard let list = await self.load() else {
                self.note.stringValue = "Neovim could not list its language servers."
                return
            }
            self.show(list, select: name)
        }
    }

    /// Fills the list, selecting the server named `name`; for tests too.
    func show(_ list: LanguageServerList, select name: String? = nil) {
        let previous = name ?? selected?.name
        self.list = list
        table.reloadData()
        note.stringValue =
            list.clients.isEmpty
            ? "No language server is running. Open a file your configuration starts one for."
            : "⌘R restarts · ⌘⌫ stops · ⌘L opens the log"
        let row = list.clients.firstIndex { $0.name == previous } ?? 0
        if list.clients.indices.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
        restart.isEnabled = !list.clients.isEmpty
        stop.isEnabled = !list.clients.isEmpty
        fit(scroll)
    }

    private var selected: LanguageServerList.Client? {
        list.clients.indices.contains(table.selectedRow) ? list.clients[table.selectedRow] : nil
    }

    @objc private func restartSelected() {
        guard let client = selected else { return NSSound.beep() }
        note.stringValue = "Restarting \(client.name)…"
        apply(.restart(client.id), select: client.name)
    }

    @objc private func stopSelected() {
        guard let client = selected else { return NSSound.beep() }
        apply(.stop(client.id), select: nil)
    }

    @objc private func openLog() {
        close()
        let run = run
        Task { _ = await run(.openLog) }
    }

    private func apply(_ action: LanguageServerAction, select name: String?) {
        Task { [weak self] in
            guard let self else { return }
            if let error = await self.run(action) {
                self.note.stringValue = error
            } else {
                // A stopped client takes a moment to leave the list.
                try? await Task.sleep(for: .milliseconds(300))
                self.reload(select: name)
            }
        }
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 16
        var x = bounds.width - inset
        for button in [log, stop, restart] {
            let width = button.fittingSize.width
            x -= width
            button.frame = CGRect(x: x, y: 12, width: width, height: 22)
            x -= 6
        }
        header.frame = CGRect(x: inset, y: 14, width: max(0, x - inset - 8), height: 18)
        layoutNote(note)
        scroll.frame = CGRect(x: 6, y: 42, width: bounds.width - 12, height: bounds.height - 42 - 30)
        table.tableColumns.first?.width = scroll.contentSize.width
    }

    func numberOfRows(in tableView: NSTableView) -> Int { list.clients.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard list.clients.indices.contains(row) else { return nil }
        let client = list.clients[row]
        let cell = NSTableCellView()
        let title = NSMutableAttributedString(
            string: client.name,
            attributes: [.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
        let state = [client.status, client.version.isEmpty ? "" : client.version, client.current ? "this file" : ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let color: NSColor = client.stopped ? .systemRed : client.initialized ? .systemGreen : .systemOrange
        title.append(
            NSAttributedString(
                string: "  ● ", attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: color]))
        title.append(
            NSAttributedString(
                string: state,
                attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
        let files = client.buffers.count == 1 ? "1 file" : "\(client.buffers.count) files"
        let root = (client.root as NSString).abbreviatingWithTildeInPath
        let lines = [
            title,
            NSAttributedString(string: [root, files].filter { !$0.isEmpty }.joined(separator: " · ")),
            NSAttributedString(string: client.capabilities.joined(separator: " ")),
        ]
        for (index, line) in lines.enumerated() {
            let label = NSTextField(labelWithAttributedString: line)
            if index > 0 {
                label.font = .systemFont(ofSize: 11)
                label.textColor = index == 1 ? .labelColor : .secondaryLabelColor
            }
            label.lineBreakMode = .byTruncatingMiddle
            label.frame = CGRect(x: 12, y: 34 - CGFloat(index) * 16, width: tableView.bounds.width - 24, height: 16)
            label.autoresizingMask = [.width]
            cell.addSubview(label)
        }
        cell.toolTip = ([client.command] + client.buffers).filter { !$0.isEmpty }.joined(separator: "\n")
        cell.setAccessibilityLabel("\(client.name), \(state), \(files)")
        return cell
    }
}
