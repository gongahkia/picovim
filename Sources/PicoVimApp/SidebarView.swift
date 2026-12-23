import AppKit
import PicoVimCore
import PicoVimPresentation
import UniformTypeIdentifiers

/// What the Files tab asks its window to do; paths are relative to the root.
enum SidebarFileAction {
    case open(String, split: Bool, focus: Bool)
    case newFile(inFolder: String)
    case rename(String)
    case trash(String)
    case reveal(String)
    case copyPath(String, relative: Bool)
    case refresh
}

/// The sidebar at the window's left edge: the project's files with Git
/// marks, or the current file's symbols. The grid gives up the columns it
/// covers, so Neovim is resized rather than drawn under it.
@MainActor
final class SidebarView: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    enum Tab: Int {
        case files
        case outline
    }

    private(set) var tab: Tab = .files
    var tabChanged: (Tab) -> Void = { _ in }
    var fileAction: (SidebarFileAction) -> Void = { _ in }
    /// Jumps to a symbol; true when the editor should take focus.
    var jump: (Symbol, Bool) -> Void = { _, _ in }
    var focusEditor: () -> Void = {}
    /// The divider was dragged; the new width.
    var resized: (CGFloat) -> Void = { _ in }

    private let background = NSView()
    private let tabs = NSSegmentedControl(
        labels: ["Files", "Outline"], trackingMode: .selectOne, target: nil, action: nil)
    private let scroll = NSScrollView()
    let outline = KeyOutline()
    private let status = NSTextField(labelWithString: "")
    private let divider = SidebarDivider()
    private let contextMenu = NSMenu()

    // Files
    private var tree: FileTree?
    private var fileItems: [Box] = []
    private var marks = FileMarks()
    private var expanded: Set<String> = []
    private(set) var root = ""
    private var currentFile = ""
    private var filesNote = ""
    // Outline
    private var symbols: SymbolOutline?
    private var symbolItems: [Box] = []
    private var symbolNote = "No symbols"
    private var cursorSymbol: Int?

    /// NSOutlineView compares items by identity, so each index gets one box.
    final class Box {
        let index: Int
        init(_ index: Int) { self.index = index }
    }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        background.wantsLayer = true
        addSubview(background)
        tabs.selectedSegment = 0
        tabs.segmentStyle = .automatic
        tabs.controlSize = .small
        tabs.target = self
        tabs.action = #selector(tabClicked)
        tabs.setToolTip("Tab switches", forSegment: 0)
        tabs.setToolTip("Tab switches", forSegment: 1)
        addSubview(tabs)

        let column = NSTableColumn(identifier: .init("name"))
        // One column that always fits the sidebar, so the Git letter at the
        // right edge of each row stays in view.
        column.resizingMask = .autoresizingMask
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.rowHeight = 22
        outline.indentationPerLevel = 12
        outline.style = .sourceList
        outline.backgroundColor = .clear
        outline.focusRingType = .none
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(rowClicked)
        outline.doubleAction = #selector(rowDoubleClicked)
        outline.autosaveExpandedItems = false
        outline.onEscape = { [weak self] in self?.focusEditor() }
        outline.onReturn = { [weak self] in self?.activate(split: false, focus: true) }
        outline.onTab = { [weak self] in self?.switchTab() }
        outline.onKey = { [weak self] event in self?.key(event) ?? false }
        outline.setAccessibilityLabel("Sidebar")
        contextMenu.delegate = self
        outline.menu = contextMenu
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        addSubview(scroll)

        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        addSubview(status)
        divider.dragged = { [weak self] width in self?.resized(width) }
        addSubview(divider)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    /// The editor's background, with a light or dark appearance to match, so
    /// the sidebar reads as part of the editor rather than a separate pane.
    var canvas: CGColor? {
        didSet {
            background.layer?.backgroundColor = canvas
            guard let canvas, let color = NSColor(cgColor: canvas)?.usingColorSpace(.sRGB) else { return }
            let light = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
            appearance = NSAppearance(named: light > 0.5 ? .aqua : .darkAqua)
            needsDisplay = true
        }
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        tabs.sizeToFit()
        tabs.frame.origin = CGPoint(x: 10, y: 8)
        tabs.frame.size.width = min(tabs.frame.width, bounds.width - 20)
        let top = tabs.frame.maxY + 6
        let bottom: CGFloat = 22
        scroll.frame = CGRect(x: 0, y: top, width: bounds.width - 1, height: max(0, bounds.height - top - bottom))
        status.frame = CGRect(x: 10, y: bounds.height - bottom + 3, width: bounds.width - 20, height: 15)
        divider.frame = CGRect(x: bounds.width - 4, y: 0, width: 4, height: bounds.height)
        outline.sizeLastColumnToFit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        divider.needsDisplay = true
    }

    // MARK: - Tabs

    func show(_ tab: Tab) {
        guard tab != self.tab else { return }
        self.tab = tab
        tabs.selectedSegment = tab.rawValue
        outline.reloadData()
        restoreExpansion()
        updateStatus()
        tabChanged(tab)
        if tab == .files { revealCurrentFile() } else { selectCursorSymbol() }
    }

    private func switchTab() { show(tab == .files ? .outline : .files) }

    @objc private func tabClicked() { show(Tab(rawValue: tabs.selectedSegment) ?? .files) }

    // MARK: - Files

    func showFiles(_ tree: FileTree, root: String, note: String) {
        let changedRoot = root != self.root
        if !changedRoot, tree == self.tree {
            // Most openings: the rows are already right.
            filesNote = note
            if tab == .files, outline.selectedRow < 0 { revealCurrentFile() }
            return updateStatus()
        }
        self.tree = tree
        self.root = root
        filesNote = note
        fileItems = (0..<tree.entries.count).map(Box.init)
        if changedRoot { expanded = [] }
        guard tab == .files else { return updateStatus() }
        let selected = selectedFilePath()
        outline.reloadData()
        restoreExpansion()
        if let selected, let index = tree.index(of: selected), let row = row(forFile: index) {
            outline.selectRowIndexes([row], byExtendingSelection: false)
        } else {
            revealCurrentFile()
        }
        updateStatus()
    }

    func showMarks(_ marks: FileMarks) {
        guard marks != self.marks else { return }
        self.marks = marks
        if tab == .files { outline.reloadData(forRowIndexes: IndexSet(0..<outline.numberOfRows), columnIndexes: [0]) }
    }

    func showFilesError(_ message: String) {
        tree = nil
        filesNote = message
        if tab == .files { outline.reloadData() }
        updateStatus()
    }

    /// Absolute path of Neovim's current file; highlighted and revealed.
    func follow(file path: String) {
        guard path != currentFile else { return }
        let previous = currentFile
        currentFile = path
        guard tab == .files else { return }
        for path in [previous, currentFile] {
            if let index = relative(path).flatMap({ tree?.index(of: $0) }), let row = row(forFile: index) {
                outline.reloadData(forRowIndexes: [row], columnIndexes: [0])
            }
        }
        if window?.firstResponder !== outline { revealCurrentFile() }
    }

    /// Whether the current file is in the tree; a file that is not was
    /// probably just created, so the list needs reading again.
    var listsCurrentFile: Bool {
        guard let tree, let path = relative(currentFile) else { return true }
        return tree.index(of: path) != nil
    }

    private func relative(_ path: String) -> String? {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard !root.isEmpty, path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    private func revealCurrentFile() {
        guard let tree, let path = relative(currentFile), let index = tree.index(of: path) else { return }
        withoutAnimation {
            for folder in tree.ancestors(of: index) { outline.expandItem(fileItems[folder]) }
        }
        guard let row = row(forFile: index) else { return }
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
    }

    private func row(forFile index: Int) -> Int? {
        guard fileItems.indices.contains(index) else { return nil }
        let row = outline.row(forItem: fileItems[index])
        return row >= 0 ? row : nil
    }

    private func selectedFilePath() -> String? {
        guard tab == .files, let box = outline.item(atRow: outline.selectedRow) as? Box,
            let tree, tree.entries.indices.contains(box.index)
        else { return nil }
        return tree.entries[box.index].path
    }

    /// Folders the user opens slide; those opened for them are just there.
    private func withoutAnimation(_ change: () -> Void) {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        change()
        NSAnimationContext.endGrouping()
    }

    private func restoreExpansion() { withoutAnimation(expandAgain) }

    private func expandAgain() {
        switch tab {
        case .files:
            guard let tree else { return }
            // Parents first, so each folder's row exists before it opens.
            for path in expanded.sorted(by: { $0.count < $1.count }) {
                if let index = tree.index(of: path) { outline.expandItem(fileItems[index]) }
            }
        case .outline:
            outline.expandItem(nil, expandChildren: true)
        }
    }

    // MARK: - Outline

    func showSymbols(_ result: SymbolResult, cursorLine: Int) {
        let outline = SymbolOutline(result.symbols)
        symbols = outline
        symbolItems = (0..<outline.symbols.count).map(Box.init)
        symbolNote =
            !result.error.isEmpty
            ? result.error
            : result.symbols.isEmpty
                ? "No symbols in this file" : result.truncated ? "First \(result.symbols.count)" : ""
        cursorSymbol = outline.innermost(containing: cursorLine)
        guard tab == .outline else { return }
        self.outline.reloadData()
        restoreExpansion()
        selectCursorSymbol()
        updateStatus()
    }

    /// Highlights the innermost symbol around the cursor, unless the user is
    /// moving through the outline themself.
    func follow(cursorLine line: Int) {
        guard let symbols else { return }
        let found = symbols.innermost(containing: line)
        guard found != cursorSymbol else { return }
        cursorSymbol = found
        if tab == .outline { selectCursorSymbol() }
    }

    private func selectCursorSymbol() {
        guard window?.firstResponder !== outline else { return }
        guard let symbols, let index = cursorSymbol, symbolItems.indices.contains(index) else {
            outline.deselectAll(nil)
            return
        }
        withoutAnimation {
            for parent in symbols.ancestors(of: index) { outline.expandItem(symbolItems[parent]) }
        }
        let row = outline.row(forItem: symbolItems[index])
        guard row >= 0 else { return }
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
    }

    private func updateStatus() {
        switch tab {
        case .files:
            let count = tree.map { $0.entries.filter { !$0.isDirectory }.count } ?? 0
            let base = tree == nil ? "" : count == 1 ? "1 file" : "\(count) files"
            status.stringValue = [base, filesNote].filter { !$0.isEmpty }.joined(separator: " · ")
        case .outline:
            status.stringValue = symbolNote
        }
    }

    // MARK: - Acting on rows

    private var clickedOrSelected: Box? {
        let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
        return outline.item(atRow: row) as? Box
    }

    /// A click opens a file or jumps to a symbol and leaves focus here, so
    /// arrows keep browsing; a folder opens or closes.
    @objc private func rowClicked() {
        let row = outline.clickedRow
        guard row >= 0 else { return }
        // The disclosure arrow already opened or closed the folder.
        let point = outline.convert(NSApp.currentEvent?.locationInWindow ?? .zero, from: nil)
        let arrow = outline.frameOfOutlineCell(atRow: row).insetBy(dx: -4, dy: 0).contains(point)
        activate(split: false, focus: false, toggleFolders: !arrow)
    }

    @objc private func rowDoubleClicked() {
        guard outline.clickedRow >= 0 else { return }
        activate(split: false, focus: true)
    }

    private func activate(split: Bool, focus: Bool, toggleFolders: Bool = true) {
        guard let box = clickedOrSelected else { return }
        switch tab {
        case .files:
            guard let tree, tree.entries.indices.contains(box.index) else { return }
            let entry = tree.entries[box.index]
            if entry.isDirectory {
                guard toggleFolders else { return }
                if outline.isItemExpanded(box) { outline.collapseItem(box) } else { outline.expandItem(box) }
                return
            }
            fileAction(.open(entry.path, split: split, focus: focus))
        case .outline:
            guard let symbols, symbols.symbols.indices.contains(box.index) else { return }
            cursorSymbol = box.index
            jump(symbols.symbols[box.index], focus)
        }
    }

    private func key(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let enter = event.keyCode == 36 || event.keyCode == 76
        if enter && (flags.contains(.option) || flags.contains(.command)) {
            activate(split: tab == .files, focus: true)
            return true
        }
        // Space previews: opens the file or jumps, keeping focus here.
        if event.keyCode == 49 && flags.isEmpty {
            activate(split: false, focus: false, toggleFolders: true)
            return true
        }
        guard tab == .files, let path = selectedFilePath() else { return false }
        // ⌘⌫ moves to the Trash (after asking), as in Finder.
        if event.keyCode == 51 && flags == .command {
            fileAction(.trash(path))
            return true
        }
        return false
    }

    // MARK: - Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let box = clickedOrSelected
        switch tab {
        case .outline:
            guard let box, let symbols, symbols.symbols.indices.contains(box.index) else { return }
            add(menu, "Go to Symbol") { [weak self] in
                self?.jump(symbols.symbols[box.index], true)
            }
        case .files:
            guard let tree else { return }
            let entry = box.flatMap { tree.entries.indices.contains($0.index) ? tree.entries[$0.index] : nil }
            if let entry, !entry.isDirectory {
                add(menu, "Open") { [weak self] in self?.fileAction(.open(entry.path, split: false, focus: true)) }
                add(menu, "Open to the Side") { [weak self] in
                    self?.fileAction(.open(entry.path, split: true, focus: true))
                }
                menu.addItem(.separator())
            }
            let folder = entry.map { $0.isDirectory ? $0.path : ($0.path as NSString).deletingLastPathComponent } ?? ""
            add(menu, "New File…") { [weak self] in self?.fileAction(.newFile(inFolder: folder)) }
            if let entry {
                add(menu, "Rename or Move…") { [weak self] in self?.fileAction(.rename(entry.path)) }
                add(menu, "Move to Trash…") { [weak self] in self?.fileAction(.trash(entry.path)) }
                menu.addItem(.separator())
                add(menu, "Reveal in Finder") { [weak self] in self?.fileAction(.reveal(entry.path)) }
                add(menu, "Copy Path") { [weak self] in self?.fileAction(.copyPath(entry.path, relative: false)) }
                add(menu, "Copy Relative Path") { [weak self] in
                    self?.fileAction(.copyPath(entry.path, relative: true))
                }
            }
            menu.addItem(.separator())
            add(menu, "Refresh") { [weak self] in self?.fileAction(.refresh) }
        }
    }

    private func add(_ menu: NSMenu, _ title: String, _ action: @escaping @MainActor () -> Void) {
        let item = NSMenuItem(title: title, action: #selector(ClosureItem.run), keyEquivalent: "")
        let target = ClosureItem(action)
        item.target = target
        item.representedObject = target
        menu.addItem(item)
    }

    // MARK: - Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        children(of: item).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        let indices = children(of: item)
        return (tab == .files ? fileItems : symbolItems)[indices[index]]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let box = item as? Box else { return false }
        switch tab {
        case .files: return tree?.entries[box.index].isDirectory ?? false
        case .outline: return !(symbols?.children(of: box.index).isEmpty ?? true)
        }
    }

    private func children(of item: Any?) -> [Int] {
        let box = item as? Box
        switch tab {
        case .files: return tree?.children(of: box?.index ?? FileTree.root) ?? []
        case .outline:
            guard let symbols else { return [] }
            return box.map { symbols.children(of: $0.index) } ?? symbols.roots
        }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard tab == .files, let box = notification.userInfo?["NSObject"] as? Box, let tree else { return }
        expanded.insert(tree.entries[box.index].path)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard tab == .files, let box = notification.userInfo?["NSObject"] as? Box, let tree else { return }
        expanded.remove(tree.entries[box.index].path)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let box = item as? Box else { return nil }
        let view =
            outlineView.makeView(withIdentifier: SidebarRow.identifier, owner: nil) as? SidebarRow ?? SidebarRow()
        switch tab {
        case .files:
            guard let tree, tree.entries.indices.contains(box.index) else { return view }
            let entry = tree.entries[box.index]
            let mark = marks.mark(for: entry.path, isDirectory: entry.isDirectory)
            view.showFile(
                entry, mark: mark, current: !entry.isDirectory && relative(currentFile) == entry.path)
        case .outline:
            guard let symbols, symbols.symbols.indices.contains(box.index) else { return view }
            view.showSymbol(symbols.symbols[box.index])
        }
        return view
    }
}

/// Runs a closure from a menu item; the item keeps it alive.
@MainActor
final class ClosureItem: NSObject {
    private let action: @MainActor () -> Void
    init(_ action: @escaping @MainActor () -> Void) { self.action = action }
    @objc func run() { action() }
}

/// The sidebar's right edge, dragged to change its width.
@MainActor
final class SidebarDivider: NSView {
    var dragged: (CGFloat) -> Void = { _ in }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        CGRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let sidebar = superview else { return }
        dragged(sidebar.convert(event.locationInWindow, from: nil).x)
    }
}

@MainActor
final class SidebarRow: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarRow")
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: "")
    private static var icons: [String: NSImage] = [:]

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        label.lineBreakMode = .byTruncatingMiddle
        badge.font = .monospacedSystemFont(ofSize: 10, weight: .semibold)
        badge.alignment = .right
        addSubview(icon)
        addSubview(label)
        addSubview(badge)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func showFile(_ entry: FileTree.Entry, mark: FileMark?, current: Bool) {
        icon.image = Self.icon(for: entry)
        icon.contentTintColor = nil
        let color = mark.map(Self.color) ?? .labelColor
        label.attributedStringValue = NSAttributedString(
            string: entry.name,
            attributes: [
                .font: current ? NSFont.boldSystemFont(ofSize: 12) : NSFont.systemFont(ofSize: 12),
                .foregroundColor: color,
            ])
        // Folders show a dot; files show Git's letter.
        badge.stringValue = mark.map { entry.isDirectory ? "•" : $0.letter } ?? ""
        badge.textColor = color
        var spoken = entry.name
        if let mark { spoken += ", " + Self.describe(mark) }
        if current { spoken += ", current file" }
        setAccessibilityLabel(spoken)
        needsLayout = true
    }

    func showSymbol(_ symbol: Symbol) {
        let letter = symbol.kindName.first.map { String($0).lowercased() } ?? "s"
        icon.image = NSImage(systemSymbolName: "\(letter).square", accessibilityDescription: symbol.kindName)
        icon.contentTintColor = Self.tint(symbol.kind)
        let text = NSMutableAttributedString(
            string: symbol.name,
            attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor])
        if !symbol.detail.isEmpty {
            text.append(
                NSAttributedString(
                    string: "  " + symbol.detail,
                    attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        label.attributedStringValue = text
        badge.stringValue = ""
        setAccessibilityLabel("\(symbol.kindName) \(symbol.name)")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        icon.frame = CGRect(x: 2, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let badgeWidth: CGFloat = badge.stringValue.isEmpty ? 0 : 18
        badge.frame = CGRect(
            x: bounds.width - badgeWidth - 6, y: (bounds.height - 14) / 2, width: badgeWidth, height: 14)
        label.frame = CGRect(
            x: 22, y: (bounds.height - 16) / 2, width: max(0, bounds.width - 30 - badgeWidth), height: 16)
    }

    private static func icon(for entry: FileTree.Entry) -> NSImage? {
        if entry.isDirectory {
            return NSImage(systemSymbolName: "folder", accessibilityDescription: "Folder")
        }
        let ext = (entry.name as NSString).pathExtension.lowercased()
        if let cached = icons[ext] { return cached }
        let image = NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
        image.size = NSSize(width: 16, height: 16)
        icons[ext] = image
        return image
    }

    static func color(_ mark: FileMark) -> NSColor {
        switch mark {
        case .modified: .systemOrange
        case .untracked, .added: .systemGreen
        case .staged: .systemTeal
        case .conflict: .systemRed
        }
    }

    private static func describe(_ mark: FileMark) -> String {
        switch mark {
        case .modified: "modified"
        case .untracked: "untracked"
        case .added: "added"
        case .staged: "staged"
        case .conflict: "conflict"
        }
    }

    static func tint(_ kind: Int) -> NSColor {
        switch kind {
        case 5, 10, 11, 23, 26: .systemOrange
        case 6, 9, 12: .systemPurple
        case 7, 8, 13, 14, 22: .systemBlue
        default: .secondaryLabelColor
        }
    }
}
