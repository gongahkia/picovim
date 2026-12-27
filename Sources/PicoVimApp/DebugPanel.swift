import AppKit
import PicoVimCore
import PicoVimPresentation

/// ⇧⌘Y: nvim-dap's session in five lists, all read from nvim-dap itself.
/// Variables and Watches expand with Return or →; Breakpoints lists every
/// one, session or not, to open, remove or make conditional; Call Stack
/// makes a frame current as nvim-dap's own list does; Console mirrors
/// nvim-dap's and runs what is typed there.
@MainActor
final class DebugPanel: OverlayPanel, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    enum Section: Int { case variables, watches, breakpoints, stack, console }

    var load: () async -> DebugInspection? = { nil }
    var children: (Int) async -> [DebugInspection.Variable] = { _ in [] }
    /// Makes a frame current; an error to show, or nil.
    var selectFrame: (Int) async -> String? = { _ in nil }
    var breakpoints: () async -> [DebugBreakpoint] = { [] }
    var change: (DebugBreakpoint.Change) async -> String? = { _ in nil }
    var evaluate: ([String]) async -> [DebugWatch] = { _ in [] }
    /// Name, what holds it, its expression and the new value.
    var setValue: (String, Int, String, String) async -> String? = { _, _, _, _ in nil }
    /// The console's lines if they changed since a tick.
    var console: (Int) async -> (tick: Int, lines: [String])? = { _ in nil }
    var execute: (String) async -> String? = { _ in nil }
    var openFile: (String, Int) -> Void = { _, _ in }
    var expressions: [String] = []
    var expressionsChanged: ([String]) -> Void = { _ in }

    private struct Row {
        var title: String
        var detail: String
        var depth: Int
        var reference: Int
        var expanded = false
        var header = false
        var value = ""
        var warning = false
        /// The scope or variable holding it, and how to write it.
        var container = 0
        var expression = ""
    }

    private let sections = NSSegmentedControl(
        labels: ["Variables", "Watches", "Breakpoints", "Call Stack", "Console"], trackingMode: .selectOne, target: nil,
        action: nil)
    private let note = NSTextField(labelWithString: "")
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private(set) var inspection = DebugInspection()
    private(set) var section = Section.variables
    private var rows: [Row] = []
    /// Adds a watch, sets a breakpoint's condition or runs a console line.
    private let field = NSTextField()
    private let output = NSTextView()
    private let outputScroll = NSScrollView()
    private var points: [DebugBreakpoint] = []
    private var watches: [DebugWatch] = []
    private var tick = -1
    private var following: Task<Void, Never>?
    /// Console lines typed here, newest last, for ↑ and ↓.
    private var typed: [String] = []
    private var recalled = 0
    private var chosen = false
    /// The variable whose new value the field holds.
    private var editing: Row?

    override init() {
        super.init()
        sections.selectedSegment = 0
        sections.target = self
        sections.action = #selector(sectionChanged)
        sections.setAccessibilityLabel("Debugger list")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item")))
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(choose)
        table.allowsTypeSelect = false
        table.onEscape = { [weak self] in self?.close() }
        table.onReturn = { [weak self] in self?.choose() }
        table.onCopy = { [weak self] in self?.copyValue() }
        table.onKey = { [weak self] event in self?.handle(event) ?? false }
        table.setAccessibilityLabel("Debug variables")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        field.bezelStyle = .roundedBezel
        field.delegate = self
        output.isEditable = false
        output.isRichText = false
        output.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        output.textColor = .labelColor  // a text view starts with fixed black
        output.drawsBackground = false
        output.isVerticallyResizable = true
        output.autoresizingMask = [.width]
        output.textContainer?.widthTracksTextView = true
        output.setAccessibilityLabel("Debug console")
        outputScroll.documentView = output
        outputScroll.drawsBackground = false
        outputScroll.hasVerticalScroller = true
        for view in [sections, note, scroll, field, outputScroll] { addSubview(view) }
        updateControls()
    }

    override func willClose() { following?.cancel() }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        present(in: host, width: 660, height: 400, focus: table, editorFocus: editorFocus)
        reload()
    }

    /// Reads the session again, as after a step; keeps expanded variables
    /// only while the frame is the same.
    func reload() {
        Task { [weak self] in
            guard let self, let inspection = await self.load() else { return }
            self.points = await self.breakpoints()
            self.watches = await self.evaluate(self.expressions)
            // Nothing is running: the breakpoints are what there is to see.
            if !self.chosen, !inspection.active, !self.points.isEmpty { self.go(to: .breakpoints) }
            self.chosen = true
            let open = self.rows.indices.filter { self.rows[$0].expanded }.map(self.path)
            let selected = self.rows.indices.contains(self.table.selectedRow) ? self.path(self.table.selectedRow) : []
            self.show(inspection)
            await self.reopen(open, selected: selected)
        }
    }

    /// A row's titles from the outermost in.
    private func path(_ index: Int) -> [String] {
        var titles = [rows[index].title]
        var depth = rows[index].depth
        for row in rows[..<index].reversed() where row.depth < depth {
            titles.insert(row.title, at: 0)
            depth = row.depth
        }
        return titles
    }

    /// Opens again what was open before a step or an edit, where it still is.
    private func reopen(_ open: [[String]], selected: [String]) async {
        guard expands else { return }
        let shown = section
        for path in open {
            guard section == shown, let index = rows.indices.first(where: { self.path($0) == path }) else { continue }
            await expand(index)
        }
        guard section == shown, let index = rows.indices.first(where: { self.path($0) == selected }) else { return }
        table.selectRowIndexes([index], byExtendingSelection: false)
        table.scrollRowToVisible(index)
    }

    /// Fills the lists; for tests too.
    func show(_ inspection: DebugInspection) {
        self.inspection = inspection
        rebuild()
    }

    private func rebuild() {
        let before = table.selectedRow
        switch section {
        case .watches:
            rows = watches.map { watch in
                Row(
                    title: watch.expression,
                    detail: watch.error.isEmpty
                        ? watch.value + (watch.type.isEmpty ? "" : "  \(watch.type)") : watch.error,
                    depth: 1, reference: watch.reference, value: watch.value, warning: !watch.error.isEmpty,
                    expression: watch.expression)
            }
        case .breakpoints:
            rows = points.map { point in
                let file = (point.path as NSString).lastPathComponent
                let limits = [
                    point.rejected ? (point.message.isEmpty ? "not set by the debugger" : point.message) : "",
                    point.condition.isEmpty ? "" : "if \(point.condition)",
                    point.hits.isEmpty ? "" : "hits \(point.hits)", point.log.isEmpty ? "" : "logs \(point.log)",
                ].filter { !$0.isEmpty }
                return Row(
                    title: "\(point.rejected ? "○" : "●") \(file):\(point.line)",
                    detail: (limits + [point.text]).joined(separator: "  ·  "), depth: 1, reference: 0,
                    warning: point.rejected)
            }
        case .console: rows = []
        case .variables:
            rows = []
            for scope in inspection.scopes {
                rows.append(Row(title: scope.name, detail: "", depth: 0, reference: scope.reference, header: true))
                rows += scope.variables.map { Self.row($0, depth: 1, container: scope.reference) }
            }
        case .stack:
            rows = inspection.frames.map { frame in
                let file = (frame.path as NSString).lastPathComponent
                return Row(
                    title: (frame.current ? "▶ " : "   ") + frame.name,
                    detail: file.isEmpty ? "" : "\(file):\(frame.line)", depth: 0, reference: frame.id)
            }
        }
        table.reloadData()
        let selected =
            switch section {
            case .stack: inspection.frames.firstIndex(where: \.current) ?? 0
            case .variables: rows.firstIndex { !$0.header } ?? 0
            default: max(0, min(before, rows.count - 1))
            }
        if rows.indices.contains(selected) { table.selectRowIndexes([selected], byExtendingSelection: false) }
        updateNote()
        showCondition()
    }

    private static func row(_ variable: DebugInspection.Variable, depth: Int, container: Int) -> Row {
        let type = variable.type.isEmpty ? "" : "  \(variable.type)"
        return Row(
            title: variable.name, detail: variable.value + type, depth: depth, reference: variable.reference,
            value: variable.value, container: container, expression: variable.expression)
    }

    private func updateNote() {
        if section == .breakpoints {
            note.stringValue =
                points.isEmpty
                ? "No breakpoints. Set one with your nvim-dap mapping or :DapToggleBreakpoint."
                : "Return opens · ⌫ removes · ⌥⌫ removes all · Tab edits the condition"
        } else if section == .console {
            note.stringValue =
                inspection.active ? "Return runs · ↑ ↓ recall · .help lists nvim-dap's commands" : "No debug session."
        } else if section == .watches, !inspection.active || inspection.stopped {
            note.stringValue =
                expressions.isEmpty
                ? "Type an expression to see its value at every stop"
                : "→ expands · ← folds · e changes a value · ⌫ removes · ⌘C copies"
        } else if !inspection.active {
            note.stringValue = "No debug session. Start one with your nvim-dap mapping or :DapContinue."
        } else if inspection.dapUI {
            note.stringValue = "nvim-dap-ui's panels are open and show the same."
        } else if !inspection.stopped {
            note.stringValue = "Running. Pause or wait for a breakpoint."
        } else {
            let thread = inspection.thread.isEmpty ? "" : "\(inspection.thread) · "
            note.stringValue =
                thread
                + (section == .variables
                    ? "→ expands · ← folds · e changes a value · ⌘C copies" : "Return makes a frame current")
        }
    }

    @objc private func sectionChanged() {
        chosen = true
        go(to: Section(rawValue: sections.selectedSegment) ?? .variables)
        rebuild()
        let typing = section == .console || section == .watches && expressions.isEmpty
        window?.makeFirstResponder(typing ? field : table)
        showCondition()  // the field may have had the keyboard until now
    }

    /// Switches lists; for tests and pictures too.
    func go(to section: Section) {
        self.section = section
        sections.selectedSegment = section.rawValue
        rows = []
        table.reloadData()
        updateControls()
        following?.cancel()
        guard section == .console else { return }
        // nvim-dap says nothing when its console changes.
        following = Task { [weak self] in
            while !Task.isCancelled, let self, self.superview != nil {
                if let console = await self.console(self.tick) { self.showConsole(console.tick, console.lines) }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func updateControls() {
        editing = nil
        let names = ["Debug variables", "Watched expressions", "Breakpoints", "Call stack", "Debug console"]
        table.setAccessibilityLabel(names[section.rawValue])
        scroll.isHidden = section == .console
        outputScroll.isHidden = section != .console
        field.isHidden = section == .variables || section == .stack
        field.stringValue = ""
        field.placeholderString =
            switch section {
            case .watches: "Watch an expression"
            case .breakpoints: "Stop only when… (a condition for the selected breakpoint)"
            default: "Evaluate an expression"
            }
        field.setAccessibilityLabel(field.placeholderString)
        needsLayout = true
    }

    private func showConsole(_ tick: Int, _ lines: [String]) {
        self.tick = tick
        let atEnd = outputScroll.documentVisibleRect.maxY >= output.bounds.height - 20
        output.string = lines.joined(separator: "\n")
        if atEnd { output.scrollToEndOfDocument(nil) }
    }

    func tableViewSelectionDidChange(_ notification: Notification) { showCondition() }

    /// The field holds the selected breakpoint's condition, unless in use.
    private func showCondition() {
        guard section == .breakpoints, field.currentEditor() == nil else { return }
        field.stringValue = points.indices.contains(table.selectedRow) ? points[table.selectedRow].condition : ""
    }

    /// Return in the field.
    private func submit() {
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let row = editing {
            guard !text.isEmpty else { return NSSound.beep() }
            return assign(text, to: row)
        }
        switch section {
        case .watches:
            guard !text.isEmpty else { return }
            field.stringValue = ""
            if !expressions.contains(text) { expressions.append(text) }
            expressionsChanged(expressions)
            reload()
        case .breakpoints:
            guard points.indices.contains(table.selectedRow) else { return NSSound.beep() }
            apply(.condition(points[table.selectedRow], text))
            window?.makeFirstResponder(table)
        case .console:
            guard !text.isEmpty else { return }
            field.stringValue = ""
            if typed.last != text { typed.append(text) }
            recalled = typed.count
            Task { [weak self] in
                guard let self else { return }
                if let error = await self.execute(text) { self.note.stringValue = error }
            }
        default: break
        }
    }

    /// Puts the selected variable's value in the field, to change it.
    private func edit(_ index: Int) {
        guard expands, rows.indices.contains(index), !rows[index].header else { return NSSound.beep() }
        guard inspection.stopped, !rows[index].warning else {
            note.stringValue = "Pause first: a value can change only while the program is stopped"
            return
        }
        let row = rows[index]
        editing = row
        field.isHidden = false
        field.stringValue = row.value
        field.placeholderString = "New value"
        field.setAccessibilityLabel("New value for \(row.title)")
        note.stringValue = "New value for \(row.title) · Return sets it · Esc leaves it"
        needsLayout = true
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    private func stopEditing() {
        updateControls()
        updateNote()
        window?.makeFirstResponder(table)
    }

    private func assign(_ value: String, to row: Row) {
        Task { [weak self] in
            guard let self else { return }
            let error = await self.setValue(row.title, row.container, row.expression, value)
            guard self.editing != nil else { return }
            // What was typed stays, to be put right.
            if let error {
                self.note.stringValue = error
                return
            }
            self.stopEditing()
            self.reload()
        }
    }

    private func apply(_ change: DebugBreakpoint.Change) {
        Task { [weak self] in
            guard let self else { return }
            let error = await self.change(change)
            self.points = await self.breakpoints()
            if self.section == .breakpoints { self.rebuild() }
            if let error { self.note.stringValue = error }
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): submit()
        case #selector(NSResponder.cancelOperation(_:)) where editing != nil: stopEditing()
        case #selector(NSResponder.cancelOperation(_:)): close()
        case #selector(NSResponder.insertTab(_:)) where editing != nil: stopEditing()
        case #selector(NSResponder.insertTab(_:)) where section != .console: window?.makeFirstResponder(table)
        case #selector(NSResponder.moveUp(_:)) where section == .console: recall(-1)
        case #selector(NSResponder.moveDown(_:)) where section == .console: recall(1)
        default: return false
        }
        return true
    }

    private func recall(_ step: Int) {
        recalled = max(0, min(typed.count, recalled + step))
        field.stringValue = typed.indices.contains(recalled) ? typed[recalled] : ""
    }

    /// ⌫ takes away the selected watch or breakpoint; ⌥⌫ every breakpoint.
    private func remove(all: Bool) {
        let index = table.selectedRow
        switch section {
        case .breakpoints where all: apply(.clear)
        case .breakpoints where points.indices.contains(index): apply(.remove(points[index]))
        case .watches where rows.indices.contains(index):
            // A row inside an expanded value belongs to the watch above it.
            let watch = rows[...index].filter { $0.depth == 1 }.count - 1
            guard expressions.indices.contains(watch) else { return }
            expressions.remove(at: watch)
            watches.remove(at: watch)
            expressionsChanged(expressions)
            rebuild()
        default: NSSound.beep()
        }
    }

    @objc private func choose() {
        let index = table.selectedRow
        guard rows.indices.contains(index) else { return }
        switch section {
        case .variables, .watches: if rows[index].reference > 0 { toggle(index) } else { edit(index) }
        case .breakpoints:
            guard points.indices.contains(index) else { return }
            let point = points[index]
            let open = openFile
            close { open(point.path, point.line) }
        case .console: break
        case .stack:
            let id = rows[index].reference
            Task { [weak self] in
                guard let self else { return }
                if let error = await self.selectFrame(id) { self.note.stringValue = error } else { self.reload() }
            }
        }
    }

    private var expands: Bool { section == .variables || section == .watches }

    /// Expands a variable with children, or folds it.
    private func toggle(_ index: Int, open: Bool? = nil) {
        guard expands, rows.indices.contains(index), !rows[index].header, rows[index].reference > 0
        else { return }
        let row = rows[index]
        if row.expanded {
            guard open != true else { return }
            var end = index + 1
            while end < rows.count, rows[end].depth > row.depth { end += 1 }
            rows.removeSubrange((index + 1)..<end)
            rows[index].expanded = false
            table.reloadData()
            table.selectRowIndexes([index], byExtendingSelection: false)
            return
        }
        guard open != false else { return }
        Task { [weak self] in await self?.expand(index) }
    }

    private func expand(_ index: Int) async {
        let row = rows[index]
        guard row.reference > 0, !row.header, !row.expanded else { return }
        let found = await children(row.reference)
        // The list may have changed while Neovim answered.
        guard rows.indices.contains(index), rows[index].reference == row.reference, !rows[index].expanded
        else { return }
        rows[index].expanded = true
        rows.insert(
            contentsOf: found.map { Self.row($0, depth: row.depth + 1, container: row.reference) }, at: index + 1)
        table.reloadData()
        table.selectRowIndexes([index], byExtendingSelection: false)
    }

    /// → and ← open and fold variables.
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 51 || event.keyCode == 117, section == .watches || section == .breakpoints,
            flags.isEmpty || flags == .option
        {
            remove(all: flags == .option)
            return true
        }
        if event.keyCode == 48, flags.isEmpty, !field.isHidden {
            window?.makeFirstResponder(field)
            return true
        }
        guard expands, flags.isEmpty else { return false }
        if event.charactersIgnoringModifiers == "e" {
            edit(table.selectedRow)
            return true
        }
        switch event.keyCode {
        case 124: toggle(table.selectedRow, open: true)
        case 123: toggle(table.selectedRow, open: false)
        default: return false
        }
        return true
    }

    private func copyValue() {
        guard rows.indices.contains(table.selectedRow) else { return }
        let row = rows[table.selectedRow]
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(expands ? row.value : row.detail, forType: .string)
    }

    override func layout() {
        super.layout()
        sections.frame = CGRect(x: 16, y: 12, width: sections.fittingSize.width, height: 24)
        layoutNote(note)
        let room: CGFloat = field.isHidden ? 0 : 32
        field.frame = CGRect(x: 14, y: bounds.height - 30 - 28, width: bounds.width - 28, height: 24)
        scroll.frame = CGRect(x: 6, y: 44, width: bounds.width - 12, height: bounds.height - 44 - 30 - room)
        outputScroll.frame = scroll.frame.insetBy(dx: 8, dy: 0)
        table.tableColumns.first?.width = scroll.contentSize.width
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        rows.indices.contains(row) && rows[row].header
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows.indices.contains(row) && !rows[row].header
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { 22 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let item = rows[row]
        let cell = NSTableCellView()
        let indent = CGFloat(max(0, item.depth - 1)) * 16 + 12
        let disclosure = item.reference > 0 && !item.header && expands
        let marker = disclosure ? (item.expanded ? "▾ " : "▸ ") : (expands && !item.header ? "   " : "")
        let title = NSTextField(labelWithString: marker + item.title)
        title.font =
            item.header
            ? .systemFont(ofSize: 11, weight: .semibold) : .monospacedSystemFont(ofSize: 12, weight: .regular)
        title.textColor = item.header ? .secondaryLabelColor : .labelColor
        // One width for every row, so values line up under each other.
        let titleWidth = max(120, 220 - indent)
        title.frame = CGRect(x: indent, y: 3, width: titleWidth, height: 16)
        title.lineBreakMode = .byTruncatingTail
        cell.addSubview(title)
        if !item.detail.isEmpty {
            let detail = NSTextField(labelWithString: item.detail)
            detail.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            detail.textColor = item.warning ? .systemOrange : .secondaryLabelColor
            detail.lineBreakMode = .byTruncatingTail
            detail.frame = CGRect(
                x: indent + titleWidth + 8, y: 3, width: max(40, tableView.bounds.width - indent - titleWidth - 20),
                height: 16)
            detail.autoresizingMask = [.width]
            cell.addSubview(detail)
        }
        cell.setAccessibilityLabel(item.detail.isEmpty ? item.title : "\(item.title), \(item.detail)")
        return cell
    }
}
