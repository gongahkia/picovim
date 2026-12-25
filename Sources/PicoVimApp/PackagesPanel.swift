import AppKit
import PicoVimCore
import PicoVimMac
import PicoVimPresentation

/// The native Packages panel: lazy.nvim, vim-plug and `vim.pack` plugins, and mason
/// tools, over the editor. It reads snapshots and runs actions through the
/// managers' own functions, and opens their own windows on request.
@MainActor
final class PackagesPanel: NSView, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    var dismissed: () -> Void = {}
    /// A fresh snapshot, nil while Neovim cannot answer.
    var load: (_ tools: Bool) async -> PackageSnapshot? = { _ in nil }
    /// Starts an action. Returns false if Neovim is not ready.
    var run: (PackageAction) -> Bool = { _ in false }
    /// Closes the panel and runs an Ex command, such as `Lazy`.
    var openCommand: (String) -> Void = { _ in }

    private let background = NSVisualEffectView()
    private let sections = NSSegmentedControl()
    private let field = NSSearchField()
    private let summary = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let empty = NSTextField(wrappingLabelWithString: "")
    private let toolbar = NSStackView()
    private let footer = NSStackView()
    private var snapshot: PackageSnapshot?
    private var list = PackageList(PackageSnapshot(), section: .plugins)
    private var section = PackageList.Section.plugins
    private var refresher: Task<Void, Never>?
    private var nudge: AsyncStream<Void>.Continuation?
    /// No snapshot has been asked for yet, as opposed to Neovim not answering.
    private var loading = true
    private var buttonsKey = ""

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        shadow = {
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 18
            shadow.shadowOffset = NSSize(width: 0, height: -6)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            return shadow
        }()
        background.material = .popover
        background.blendingMode = .withinWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        background.layer?.borderWidth = 1
        background.layer?.borderColor = NSColor.separatorColor.cgColor
        addSubview(background)

        sections.segmentCount = PackageList.Section.allCases.count
        for (index, section) in PackageList.Section.allCases.enumerated() {
            sections.setLabel(section.rawValue, forSegment: index)
            sections.setWidth(84, forSegment: index)
        }
        sections.selectedSegment = 0
        sections.target = self
        sections.action = #selector(sectionChanged)
        sections.setAccessibilityLabel("Package section")
        addSubview(sections)

        field.placeholderString = "Search"
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.setAccessibilityLabel("Search packages")
        addSubview(field)

        summary.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
        addSubview(summary)

        toolbar.orientation = .horizontal
        toolbar.spacing = 6
        addSubview(toolbar)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("package"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 40
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.refusesFirstResponder = true
        table.setAccessibilityLabel("Packages")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        addSubview(scroll)

        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        empty.isHidden = true
        addSubview(empty)

        footer.orientation = .horizontal
        footer.spacing = 12
        addSubview(footer)

        render()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    // MARK: - Presentation

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        frame = PanelPlacement.frame(
            CGSize(width: 720, height: 560), minimum: CGSize(width: 360, height: 240), in: host.bounds,
            top: OverlayPanel.top(in: host))
        autoresizingMask = PanelPlacement.resizing
        host.addSubview(self)
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(field)
        let previous = dismissed
        dismissed = {
            previous()
            editorFocus()
        }
        startRefreshing()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            animator().alphaValue = 1
        }
    }

    func close(then action: (@MainActor () -> Void)? = nil) {
        guard superview != nil else { return }
        refresher?.cancel()
        refresher = nil
        removeFromSuperview()
        dismissed()
        if let action { DispatchQueue.main.async { action() } }
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        let inset: CGFloat = 12
        let width = bounds.width - inset * 2
        sections.frame = CGRect(x: inset, y: inset, width: sections.fittingSize.width, height: 24)
        field.frame = CGRect(
            x: sections.frame.maxX + 10, y: inset, width: max(80, width - sections.frame.width - 10), height: 24)
        let toolbarSize = toolbar.fittingSize
        toolbar.frame = CGRect(
            x: bounds.width - inset - toolbarSize.width, y: 44, width: toolbarSize.width, height: 24)
        summary.frame = CGRect(x: inset + 2, y: 48, width: max(0, toolbar.frame.minX - inset - 8), height: 18)
        let footerHeight: CGFloat = 28
        let top: CGFloat = 76
        scroll.frame = CGRect(x: 4, y: top, width: bounds.width - 8, height: bounds.height - top - footerHeight - 6)
        table.tableColumns.first?.width = scroll.contentSize.width
        empty.frame = scroll.frame.insetBy(dx: 24, dy: max(0, scroll.frame.height / 2 - 30))
        let footerSize = footer.fittingSize
        footer.frame = CGRect(
            x: inset, y: bounds.height - footerHeight, width: max(footerSize.width, width), height: 22)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) ?? self }

    // MARK: - Data

    private func startRefreshing() {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        nudge = continuation
        refresher = Task { @MainActor [weak self] in
            var first = true
            while !Task.isCancelled {
                guard let self else { return }
                let tools = self.section == .tools
                let next = await self.load(tools)
                guard !Task.isCancelled else { return }
                if let next {
                    self.snapshot = next
                } else if first {
                    self.snapshot = nil
                }
                first = false
                // The Tools section was opened meanwhile; its list is next.
                self.loading = self.section == .tools && !tools
                self.render()
                // Poll fast while something runs, slowly otherwise, and at
                // once after an action.
                let busy = self.list.rows.contains { $0.status == .working || $0.status == .installing }
                let delay: Duration = busy ? .milliseconds(700) : .seconds(3)
                await Self.wait(delay, or: stream)
            }
        }
    }

    private static func wait(_ delay: Duration, or stream: AsyncStream<Void>) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await Task.sleep(for: delay) }
            group.addTask {
                var iterator = stream.makeAsyncIterator()
                _ = await iterator.next()
            }
            await group.next()
            group.cancelAll()
        }
    }

    private func render() {
        let selectedID =
            table.selectedRow >= 0 && table.selectedRow < list.rows.count ? list.rows[table.selectedRow].id : nil
        let next = PackageList(snapshot ?? PackageSnapshot(), section: section, query: field.stringValue)
        // A refresh that changes nothing keeps every view, so a click or
        // VoiceOver never loses the control it is on.
        if next != list || table.numberOfRows != next.rows.count {
            let sameRows = next.rows.map(\.id) == list.rows.map(\.id)
            list = next
            if sameRows {
                for row in 0..<list.rows.count {
                    (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? PackageRow)?.show(list.rows[row]) {
                        [weak self] action in self?.perform(action)
                    }
                }
            } else {
                table.reloadData()
            }
        }
        if let selectedID, let index = list.rows.firstIndex(where: { $0.id == selectedID }) {
            table.selectRowIndexes([index], byExtendingSelection: false)
        } else if !list.rows.isEmpty {
            table.selectRowIndexes([0], byExtendingSelection: false)
        }
        var text = list.summary
        if list.hidden > 0 { text += " · search to find \(list.hidden) more" }
        summary.stringValue = snapshot == nil || loading ? (loading ? "Loading…" : "Waiting for Neovim…") : text
        empty.stringValue = emptyMessage
        empty.isHidden = !list.rows.isEmpty
        rebuildButtons()
        needsLayout = true
    }

    private var emptyMessage: String {
        if loading { return "" }
        guard let snapshot else { return "Neovim is busy. The list appears when it answers." }
        if !field.stringValue.isEmpty { return "No matches." }
        switch section {
        case .plugins:
            return snapshot.managers.isDisjoint(with: [.lazy, .plug, .pack])
                ? "No plugin manager found. PicoVim lists plugins from lazy.nvim, vim-plug and Neovim's vim.pack."
                : "No plugins."
        case .tools:
            return snapshot.managers.contains(.mason)
                ? "No tools installed. Search to find one to install."
                : "mason.nvim is not loaded, so there are no tools to list."
        }
    }

    private func rebuildButtons() {
        let managers = snapshot?.managers ?? []
        let hasPack = snapshot?.plugins.contains(where: { $0.manager == .pack }) == true
        let key = "\(section)|\(managers.map(\.rawValue).sorted())|\(hasPack)"
        guard key != buttonsKey else { return }
        buttonsKey = key
        var tools: [NSButton] = []
        var links: [NSButton] = []
        switch section {
        case .plugins:
            if managers.contains(.lazy) {
                tools += [
                    button("Check", .check), button("Update All", .updateAll), button("Sync", .sync),
                    button("Clean", .clean),
                ]
                links.append(link("Open :Lazy", "Lazy"))
            }
            if managers.contains(.plug) {
                tools += [button("Install Missing", .plugInstall), button("Update All", .plugUpdate())]
                links += [link("Open :PlugStatus", "PlugStatus"), link("Clean…", "PlugClean")]
            }
            // Neovim 0.12 always has vim.pack. Offer it only when it manages something.
            if hasPack {
                tools.append(
                    button(!managers.isDisjoint(with: [.lazy, .plug]) ? "Update vim.pack" : "Update All", .packUpdate))
            }
        case .tools:
            if managers.contains(.mason) { links.append(link("Open :Mason", "Mason")) }
        }
        toolbar.setViews(tools, in: .leading)
        footer.setViews(links + [hint], in: .leading)
    }

    private lazy var hint: NSTextField = {
        let hint = NSTextField(labelWithString: "↑↓ choose · ↩ update or install · ⌘1 ⌘2 section · esc close")
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .tertiaryLabelColor
        return hint
    }()

    private func button(_ title: String, _ action: PackageAction) -> NSButton {
        let button = ActionButton(title: title, target: self, action: #selector(toolbarAction(_:)))
        button.packageAction = action
        button.controlSize = .small
        button.bezelStyle = .rounded
        return button
    }

    private func link(_ title: String, _ command: String) -> NSButton {
        let button = ActionButton(title: title, target: self, action: #selector(openManager(_:)))
        button.command = command
        button.isBordered = false
        button.contentTintColor = .linkColor
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        return button
    }

    // MARK: - Actions

    fileprivate func perform(_ action: PackageAction) {
        if run(action) {
            nudge?.yield()
            // The manager works in the background. Look again soon.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                self?.nudge?.yield()
            }
        } else {
            NSSound.beep()
        }
    }

    @objc private func toolbarAction(_ sender: ActionButton) {
        guard let action = sender.packageAction else { return }
        let unused = snapshot?.plugins.filter(\.unused).map(\.name).sorted() ?? []
        guard action == .clean || action == .sync else { return perform(action) }
        guard !unused.isEmpty, let window else {
            if action == .clean { summary.stringValue = "Nothing to clean" } else { perform(action) }
            return
        }
        // lazy.nvim lists these before it deletes them, so this does too.
        let alert = NSAlert()
        alert.messageText =
            "Delete \(unused.count) plugin\(unused.count == 1 ? "" : "s") no longer in your configuration?"
        alert.informativeText =
            unused.prefix(12).joined(separator: "\n") + (unused.count > 12 ? "\nand \(unused.count - 12) more" : "")
            + "\n\nThey can be installed again if you add them back."
        alert.addButton(withTitle: action == .clean ? "Delete" : "Sync and Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.perform(action) }
        }
    }

    @objc private func openManager(_ sender: ActionButton) {
        guard let command = sender.command else { return }
        let open = openCommand
        close { open(command) }
    }

    @objc private func sectionChanged() {
        section = PackageList.Section.allCases[max(0, sections.selectedSegment)]
        if section == .tools, snapshot?.managers.contains(.mason) != true { loading = true }
        nudge?.yield()
        table.deselectAll(nil)
        render()
    }

    func select(_ next: PackageList.Section) {
        sections.selectedSegment = PackageList.Section.allCases.firstIndex(of: next) ?? 0
        sectionChanged()
    }

    func controlTextDidChange(_ notification: Notification) {
        table.deselectAll(nil)
        render()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)): runSelected()
        case #selector(NSResponder.cancelOperation(_:)):
            if field.stringValue.isEmpty {
                close()
            } else {
                field.stringValue = ""
                render()
            }
        default: return false
        }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let key = event.charactersIgnoringModifiers {
            if key == "1" {
                select(.plugins)
                return true
            }
            if key == "2" {
                select(.tools)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { close() }

    private func move(_ delta: Int) {
        guard !list.rows.isEmpty else { return }
        let next = min(max(table.selectedRow + delta, 0), list.rows.count - 1)
        table.selectRowIndexes([next], byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    /// Return never uninstalls: that takes a click on the row's button.
    private func runSelected() {
        guard table.selectedRow >= 0, table.selectedRow < list.rows.count,
            let action = list.rows[table.selectedRow].action, !action.destructive
        else { return NSSound.beep() }
        perform(action.action)
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { list.rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let view = tableView.makeView(withIdentifier: PackageRow.identifier, owner: nil) as? PackageRow ?? PackageRow()
        view.show(list.rows[row]) { [weak self] action in self?.perform(action) }
        return view
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PanelRowView() }
}

@MainActor
private final class ActionButton: NSButton {
    var packageAction: PackageAction?
    var command: String?
}

@MainActor
private final class PackageRow: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("PackageRow")
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let action = NSButton(title: "", target: nil, action: nil)
    private var handler: (PackageAction) -> Void = { _ in }
    private var packageAction: PackageAction?
    /// The status sits before the button, or at the edge when there is none.
    private lazy var beforeAction = status.trailingAnchor.constraint(equalTo: action.leadingAnchor, constant: -10)
    private lazy var atEdge = status.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle
        status.font = .systemFont(ofSize: 11, weight: .medium)
        status.alignment = .right
        status.lineBreakMode = .byTruncatingTail
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        action.controlSize = .small
        action.bezelStyle = .rounded
        action.target = self
        action.action = #selector(clicked)
        for view in [title, detail, status, spinner, action] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        status.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        action.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            title.trailingAnchor.constraint(lessThanOrEqualTo: spinner.leadingAnchor, constant: -8),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 1),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: spinner.leadingAnchor, constant: -8),
            spinner.trailingAnchor.constraint(equalTo: status.leadingAnchor, constant: -6),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            status.centerYAnchor.constraint(equalTo: centerYAnchor),
            status.widthAnchor.constraint(lessThanOrEqualToConstant: 220),
            action.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            action.centerYAnchor.constraint(equalTo: centerYAnchor),
            action.widthAnchor.constraint(greaterThanOrEqualToConstant: 76),
        ])
        beforeAction.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func show(_ row: PackageList.Row, perform: @escaping (PackageAction) -> Void) {
        handler = perform
        title.stringValue = row.title
        detail.stringValue = row.detail
        status.stringValue = row.status.label
        toolTip = if case .failed(let message) = row.status { message } else { row.changes.isEmpty ? nil : row.changes }
        status.textColor =
            switch row.status {
            case .failed: .systemRed
            case .update, .outdated, .unused: .systemOrange
            case .loaded: .secondaryLabelColor  // the usual state, so nothing to notice
            default: .secondaryLabelColor
            }
        if row.status == .working || row.status == .installing {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
        packageAction = row.action?.action
        action.title = row.action?.title ?? ""
        action.isHidden = row.action == nil
        beforeAction.isActive = !action.isHidden
        atEdge.isActive = action.isHidden
        action.hasDestructiveAction = row.action?.destructive == true
        action.setAccessibilityLabel("\(row.action?.title ?? "") \(row.title)")
        setAccessibilityLabel([row.title, row.status.label, row.detail].joined(separator: ", "))
    }

    @objc private func clicked() {
        guard let packageAction else { return }
        handler(packageAction)
    }
}
