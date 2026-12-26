import AppKit
import PicoVimCore
import PicoVimMac
import PicoVimPresentation

extension Problem.Severity {
    var symbol: String {
        switch self {
        case .error: "xmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        case .hint: "lightbulb.fill"
        case .none: "smallcircle.filled.circle"
        }
    }

    var tint: NSColor {
        switch self {
        case .error: .systemRed
        case .warning: .systemOrange
        case .info: .systemBlue
        case .hint: .systemTeal
        case .none: .tertiaryLabelColor
        }
    }

    var name: String {
        switch self {
        case .error: "Errors"
        case .warning: "Warnings"
        case .info: "Info"
        case .hint: "Hints"
        case .none: "Other"
        }
    }
}

// MARK: - Badge

/// Error and warning totals in the title bar. Clicking opens Problems.
@MainActor
final class ProblemBadge: NSView {
    var onClick: () -> Void = {}
    private let label = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .secondaryLabelColor
        addSubview(label)
        setAccessibilityRole(.button)
        toolTip = "Problems (⇧⌘M)"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    /// Returns the width it needs, 0 when there are no errors or warnings.
    @discardableResult
    func show(_ counts: ProblemCounts) -> CGFloat {
        guard counts.errors + counts.warnings > 0 else {
            isHidden = true
            return 0
        }
        isHidden = false
        let text = NSMutableAttributedString()
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        func add(_ severity: Problem.Severity, _ count: Int) {
            guard count > 0 else { return }
            if text.length > 0 { text.append(NSAttributedString(string: "  ")) }
            if let image = NSImage(systemSymbolName: severity.symbol, accessibilityDescription: severity.name)?
                .withSymbolConfiguration(
                    .init(pointSize: 10, weight: .regular).applying(.init(paletteColors: [severity.tint])))
            {
                let attachment = NSTextAttachment()
                attachment.image = image
                attachment.bounds = CGRect(x: 0, y: -1.5, width: 11, height: 11)
                text.append(NSAttributedString(attachment: attachment))
            }
            text.append(
                NSAttributedString(
                    string: " \(count)", attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
        }
        add(.error, counts.errors)
        add(.warning, counts.warnings)
        label.attributedStringValue = text
        setAccessibilityLabel("\(counts.errors) errors, \(counts.warnings) warnings. Show Problems")
        needsLayout = true
        return ceil(label.fittingSize.width) + 4
    }

    override func layout() {
        super.layout()
        label.frame = CGRect(x: 2, y: bounds.height / 2 - 8, width: bounds.width - 2, height: 16)
    }

    override func mouseUp(with event: NSEvent) { onClick() }
    override func accessibilityPerformPress() -> Bool {
        onClick()
        return true
    }
}

// MARK: - Panel

/// Diagnostics from `vim.diagnostic` and the quickfix list, grouped by
/// file. Return or a double-click jumps there through Neovim; Escape closes.
@MainActor
final class ProblemsPanel: NSView, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    var dismissed: () -> Void = {}
    /// A fresh snapshot, with the items of this trouble.nvim mode when it
    /// names one; nil while Neovim cannot answer. `early` has all but the
    /// TODO comments, which take a search of the whole folder.
    var load:
        (_ troubleMode: String, _ early: @escaping @MainActor @Sendable (ProblemSnapshot) -> Void) async ->
            ProblemSnapshot? = {
                _, _ in nil
            }
    /// Closes the panel first, then moves Neovim to the problem.
    var jump: (Problem) -> Void = { _ in }
    /// Closes the panel and runs an Ex command, such as `copen`.
    var openCommand: (String) -> Void = { _ in }

    private let background = popoverBackground()
    private let sections = NSSegmentedControl()
    private let field = NSSearchField()
    private let summary = NSTextField(labelWithString: "")
    private let severityButtons: [(Problem.Severity, NSButton)]
    private let scope = NSPopUpButton()
    /// trouble.nvim's modes, shown in the Trouble section.
    private let modes = NSPopUpButton()
    private var troubleMode = ""
    /// The sections offered: Trouble only while trouble.nvim is loaded.
    private var shownSections = ProblemList.Section.allCases.filter { $0 != .trouble }
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private let empty = NSTextField(labelWithString: "")
    private let footer = NSStackView()
    private var snapshot: ProblemSnapshot?
    private var list = ProblemList(ProblemSnapshot())
    private var section = ProblemList.Section.diagnostics
    private var severities = Set(Problem.Severity.allCases)
    private var loader: Task<Void, Never>?
    private var reloadAgain = false

    override var isFlipped: Bool { true }

    init() {
        severityButtons = [Problem.Severity.error, .warning, .info, .hint].map { severity in
            let button = NSButton(title: "", target: nil, action: nil)
            button.bezelStyle = .recessed
            button.setButtonType(.pushOnPushOff)
            button.state = .on
            button.image = NSImage(systemSymbolName: severity.symbol, accessibilityDescription: severity.name)?
                .withSymbolConfiguration(.init(paletteColors: [severity.tint]))
            button.imagePosition = .imageLeading
            button.toolTip = "Show \(severity.name.lowercased())"
            button.setAccessibilityLabel(severity.name)
            return (severity, button)
        }
        super.init(frame: .zero)
        shadowed(self)
        addSubview(background)

        labelSections()
        sections.selectedSegment = 0
        sections.target = self
        sections.action = #selector(sectionChanged)
        sections.setAccessibilityLabel("Problem list")
        addSubview(sections)

        field.placeholderString = "Filter"
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.setAccessibilityLabel("Filter problems")
        addSubview(field)

        summary.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
        addSubview(summary)
        for (_, button) in severityButtons {
            button.target = self
            button.action = #selector(filterChanged)
            addSubview(button)
        }
        scope.addItems(withTitles: ProblemList.Scope.allCases.map(\.rawValue))
        scope.controlSize = .small
        scope.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        scope.target = self
        scope.action = #selector(filterChanged)
        scope.setAccessibilityLabel("Scope")
        addSubview(scope)
        modes.controlSize = .small
        modes.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        modes.target = self
        modes.action = #selector(modeChanged)
        modes.setAccessibilityLabel("Trouble mode")
        modes.isHidden = true
        addSubview(modes)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("problem"))
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.usesAutomaticRowHeights = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(rowDoubleClicked)
        table.onEscape = { [weak self] in self?.close() }
        table.onCopy = { [weak self] in self?.copySelected() }
        table.setAccessibilityLabel("Problems")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        addSubview(scroll)

        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        addSubview(empty)

        footer.orientation = .horizontal
        footer.spacing = 14
        addSubview(footer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    private func labelSections() {
        sections.segmentCount = shownSections.count
        for (index, section) in shownSections.enumerated() {
            sections.setLabel(section.rawValue, forSegment: index)
            sections.setWidth(section == .trouble ? 80 : 92, forSegment: index)
        }
    }

    /// Offers the Trouble section and its modes while trouble.nvim is loaded.
    private func updateTrouble() {
        let available = snapshot?.troubleModes ?? []
        let wanted = ProblemList.Section.allCases.filter { $0 != .trouble || !available.isEmpty }
        if wanted != shownSections {
            shownSections = wanted
            labelSections()
            if !wanted.contains(section) { section = .diagnostics }
            sections.selectedSegment = wanted.firstIndex(of: section) ?? 0
            needsLayout = true
        }
        if modes.itemTitles != available {
            modes.removeAllItems()
            modes.addItems(withTitles: available)
        }
        if !available.contains(troubleMode) {
            troubleMode = available.contains("diagnostics") ? "diagnostics" : available.first ?? ""
        }
        if !troubleMode.isEmpty { modes.selectItem(withTitle: troubleMode) }
        modes.isHidden = section != .trouble
    }

    // MARK: Presentation

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        frame = PanelPlacement.frame(
            CGSize(width: 760, height: 560), minimum: CGSize(width: 380, height: 240), in: host.bounds,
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
        render()
        reload()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            animator().alphaValue = 1
        }
    }

    func close(then action: (@MainActor () -> Void)? = nil) {
        guard superview != nil else { return }
        loader?.cancel()
        loader = nil
        removeFromSuperview()
        dismissed()
        if let action { DispatchQueue.main.async { action() } }
    }

    /// Fetches a new snapshot. Calls during a fetch fold into one more.
    func reload() {
        guard loader == nil else {
            reloadAgain = true
            return
        }
        loader = Task { @MainActor [weak self] in
            guard let self else { return }
            repeat {
                self.reloadAgain = false
                let next = await self.load(self.section == .trouble ? self.troubleMode : "") { [weak self] early in
                    // Later loads keep what is on show until all of it is new.
                    guard let self, self.snapshot == nil, self.superview != nil else { return }
                    self.snapshot = early
                    self.render()
                }
                guard !Task.isCancelled else { return }
                if let next { self.snapshot = next }
                self.render()
            } while self.reloadAgain
            self.loader = nil
        }
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        let inset: CGFloat = 12
        sections.frame = CGRect(x: inset, y: inset, width: sections.fittingSize.width, height: 24)
        field.frame = CGRect(
            x: sections.frame.maxX + 10, y: inset, width: max(80, bounds.width - sections.frame.maxX - 10 - inset),
            height: 24)
        var x = bounds.width - inset
        let scopeWidth = scope.fittingSize.width
        x -= scopeWidth
        scope.frame = CGRect(x: x, y: 44, width: scopeWidth, height: 22)
        x -= 8
        if !modes.isHidden {
            let width = modes.fittingSize.width
            x -= width
            modes.frame = CGRect(x: x, y: 44, width: width, height: 22)
            x -= 8
        }
        for (_, button) in severityButtons.reversed() where !button.isHidden {
            let width = button.fittingSize.width
            x -= width
            button.frame = CGRect(x: x, y: 45, width: width, height: 20)
            x -= 4
        }
        summary.frame = CGRect(x: inset + 2, y: 47, width: max(0, x - inset - 6), height: 16)
        let footerHeight: CGFloat = 28
        let top: CGFloat = 74
        scroll.frame = CGRect(x: 4, y: top, width: bounds.width - 8, height: bounds.height - top - footerHeight - 4)
        table.tableColumns.first?.width = scroll.contentSize.width
        empty.frame = CGRect(x: inset, y: scroll.frame.midY - 10, width: bounds.width - inset * 2, height: 20)
        let footerSize = footer.fittingSize
        footer.frame = CGRect(x: inset, y: bounds.height - footerHeight + 2, width: footerSize.width, height: 22)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) ?? self }
    override func cancelOperation(_ sender: Any?) { close() }

    // MARK: Rendering

    private func render() {
        updateTrouble()
        let selectedID =
            table.selectedRow >= 0 && table.selectedRow < list.rows.count ? list.rows[table.selectedRow].id : nil
        let chosenScope = ProblemList.Scope(rawValue: scope.titleOfSelectedItem ?? "") ?? .all
        let next = ProblemList(
            snapshot ?? ProblemSnapshot(), section: section, scope: chosenScope, severities: severities,
            query: field.stringValue)
        if next != list {
            list = next
            table.reloadData()
        }
        if let selectedID, let index = list.rows.firstIndex(where: { $0.id == selectedID }) {
            table.selectRowIndexes([index], byExtendingSelection: false)
        } else if let first = list.step(from: -1, by: 1) {
            table.selectRowIndexes([first], byExtendingSelection: false)
        }
        // Severity buttons count what the other filters leave.
        let all = ProblemList(
            snapshot ?? ProblemSnapshot(), section: section, scope: chosenScope, query: field.stringValue
        ).counts
        let counts: [Problem.Severity: Int] = [
            .error: all.errors, .warning: all.warnings, .info: all.infos, .hint: all.hints,
        ]
        for (severity, button) in severityButtons {
            button.title = "\(counts[severity] ?? 0)"
            button.isHidden = section != .diagnostics
        }
        var text = list.summary
        let title =
            section == .quickfix ? snapshot?.quickfixTitle : section == .location ? snapshot?.locationTitle : nil
        if let title, !title.isEmpty {
            text = text.isEmpty ? title : "\(title) · \(text)"
        }
        if list.hidden > 0 { text += " · filter to see \(list.hidden) more" }
        if snapshot?.truncated == true { text += " · first \(ProblemSnapshot.limit) only" }
        summary.stringValue = snapshot == nil ? "Loading…" : text
        empty.isHidden = !list.rows.isEmpty || snapshot == nil
        let nothing =
            switch section {
            case .diagnostics: "No problems in loaded buffers."
            case .quickfix: "The quickfix list is empty."
            case .location: "This window's location list is empty."
            case .todos where snapshot?.todosPending == true: "Looking for TODO comments…"
            case .todos: "No TODO, FIXME or similar comments in this folder."
            case .trouble:
                snapshot?.troubleMode == troubleMode
                    ? "Trouble's \(troubleMode) mode has nothing here." : "Asking Trouble…"
            }
        empty.stringValue = list.unfiltered > 0 ? "Nothing matches the filters." : nothing
        rebuildFooter()
        needsLayout = true
    }

    /// The one the footer was made for.
    private var footerSection: ProblemList.Section?

    private func rebuildFooter() {
        guard footerSection != section else { return }
        footerSection = section
        for view in footer.arrangedSubviews { view.removeFromSuperview() }
        func link(_ title: String, _ action: Selector) {
            let button = NSButton(title: title, target: self, action: action)
            button.isBordered = false
            button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            button.contentTintColor = .linkColor
            footer.addArrangedSubview(button)
        }
        if section == .diagnostics {
            link("Send to Quickfix", #selector(sendToQuickfix))
        }
        if section == .location {
            link("Open :lopen", #selector(openLocationList))
        } else {
            link("Open :copen", #selector(openQuickfix))
        }
    }

    // MARK: Actions

    @objc private func sectionChanged() {
        section = shownSections[max(0, min(shownSections.count - 1, sections.selectedSegment))]
        render()
        if section == .trouble, snapshot?.troubleMode != troubleMode { reload() }
    }

    @objc private func modeChanged() {
        troubleMode = modes.titleOfSelectedItem ?? troubleMode
        render()
        reload()
    }

    @objc private func filterChanged() {
        severities = Set(severityButtons.filter { $0.1.state == .on }.map(\.0))
        severities.insert(.none)
        render()
    }

    func controlTextDidChange(_ notification: Notification) { render() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)): jumpToSelection()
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

    private func move(_ direction: Int) {
        guard let next = list.step(from: table.selectedRow, by: direction) else { return NSSound.beep() }
        table.selectRowIndexes([next], byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    @objc private func rowDoubleClicked() { jumpToSelection() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { return jumpToSelection() }
        super.keyDown(with: event)
    }

    private func jumpToSelection() {
        let row = table.selectedRow
        guard row >= 0, row < list.rows.count, case .problem(let problem) = list.rows[row] else {
            return NSSound.beep()
        }
        let jump = jump
        close { jump(problem) }
    }

    private func copySelected() {
        let row = table.selectedRow
        guard row >= 0, row < list.rows.count else { return NSSound.beep() }
        let text: String
        switch list.rows[row] {
        case .file(let path, _): text = path
        case .problem(let p): text = "\(p.path):\(p.line):\(p.column): \(p.message)"
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func sendToQuickfix() {
        let open = openCommand
        close { open("lua vim.diagnostic.setqflist()") }
    }

    @objc private func openLocationList() {
        let open = openCommand
        close { open("lopen") }
    }

    @objc private func openQuickfix() {
        let open = openCommand
        close { open("copen") }
    }

    // MARK: Table

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PanelRowView() }

    func numberOfRows(in tableView: NSTableView) -> Int { list.rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .file = list.rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .problem = list.rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .file = list.rows[row] { return 24 }
        return 38
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch list.rows[row] {
        case .file(let path, let count):
            let view =
                tableView.makeView(withIdentifier: FileHeader.identifier, owner: nil) as? FileHeader ?? FileHeader()
            view.show(path: path, count: count)
            return view
        case .problem(let problem):
            let view =
                tableView.makeView(withIdentifier: ProblemRow.identifier, owner: nil) as? ProblemRow ?? ProblemRow()
            view.show(problem)
            return view
        }
    }
}

@MainActor
private final class FileHeader: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ProblemFile")
    private let label = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        label.lineBreakMode = .byTruncatingHead
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func show(path: String, count: Int) {
        let text = NSMutableAttributedString(
            string: path.isEmpty ? "[No Name]" : path,
            attributes: [.font: NSFont.boldSystemFont(ofSize: 12), .foregroundColor: NSColor.labelColor])
        text.append(
            NSAttributedString(
                string: "  \(count)",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
                ]))
        label.attributedStringValue = text
    }

    override func layout() {
        super.layout()
        label.frame = CGRect(x: 10, y: (bounds.height - 16) / 2, width: bounds.width - 20, height: 16)
    }
}

@MainActor
private final class ProblemRow: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ProblemRow")
    private let icon = NSImageView()
    private let message = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        message.font = .systemFont(ofSize: 12)
        message.lineBreakMode = .byTruncatingTail
        detail.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        for view in [icon, message, detail] as [NSView] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func show(_ problem: Problem) {
        icon.image = NSImage(systemSymbolName: problem.severity.symbol, accessibilityDescription: problem.severity.name)
        icon.contentTintColor = problem.severity.tint
        // One line: the first line of a multi-line message.
        let first = problem.message.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        message.stringValue = first
        message.toolTip = problem.message
        var parts = ["\(problem.line):\(problem.column)"]
        if !problem.source.isEmpty {
            parts.append(problem.code.isEmpty ? problem.source : "\(problem.source)(\(problem.code))")
        } else if !problem.code.isEmpty {
            parts.append(problem.code)
        }
        detail.stringValue = parts.joined(separator: "  ")
        setAccessibilityLabel("\(problem.severity.name): \(problem.message), line \(problem.line)")
    }

    override func layout() {
        super.layout()
        icon.frame = CGRect(x: 22, y: 5, width: 14, height: 14)
        message.frame = CGRect(x: 42, y: 3, width: bounds.width - 52, height: 17)
        detail.frame = CGRect(x: 42, y: 20, width: bounds.width - 52, height: 14)
    }
}
