import AppKit
import PicoVimCore
import PicoVimMac
import PicoVimPresentation

extension NoticeCenter.Level {
    var symbol: String {
        switch self {
        case .error: "xmark.octagon.fill"
        case .warn: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        case .debug, .trace: "ladybug.fill"
        }
    }

    var tint: NSColor {
        switch self {
        case .error: .systemRed
        case .warn: .systemOrange
        case .info: .controlAccentColor
        case .debug, .trace: .secondaryLabelColor
        }
    }

    var name: String {
        switch self {
        case .error: "Error"
        case .warn: "Warning"
        case .info: "Notice"
        case .debug: "Debug"
        case .trace: "Trace"
        }
    }
}

@MainActor
func popoverBackground() -> NSVisualEffectView {
    let background = NSVisualEffectView()
    background.material = .popover
    background.blendingMode = .withinWindow
    background.state = .active
    background.wantsLayer = true
    background.layer?.cornerRadius = 10
    background.layer?.masksToBounds = true
    background.layer?.borderWidth = 1
    background.layer?.borderColor = NSColor.separatorColor.cgColor
    return background
}

@MainActor
func shadowed(_ view: NSView) {
    view.wantsLayer = true
    view.shadow = {
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 14
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
        return shadow
    }()
}

// MARK: - Toasts

/// A column of toasts at the top right of the window. Clicks outside a toast
/// pass through to the editor. A pointer over the column holds the toasts.
@MainActor
final class NoticeOverlay: NSView {
    var onDismiss: (Int) -> Void = { _ in }
    var onOpen: (Int) -> Void = { _ in }
    var hoverChanged: (Bool) -> Void = { _ in }
    private var toasts: [Int: ToastView] = [:]
    private var order: [Int] = []
    private(set) var hovering = false
    static let width: CGFloat = 340

    override var isFlipped: Bool { true }

    /// Shows `entries`, newest first, and returns the column's height.
    @discardableResult
    func show(_ entries: [NoticeCenter.Entry]) -> CGFloat {
        let ids = entries.map(\.id)
        for (id, view) in toasts where !ids.contains(id) {
            view.removeFromSuperview()
            toasts[id] = nil
        }
        for entry in entries {
            let view = toasts[entry.id] ?? makeToast(entry)
            view.show(entry)
        }
        order = ids
        return layoutToasts()
    }

    private func makeToast(_ entry: NoticeCenter.Entry) -> ToastView {
        let view = ToastView()
        view.onClose = { [weak self] in self?.onDismiss(entry.id) }
        view.onClick = { [weak self] in self?.onOpen(entry.id) }
        addSubview(view)
        toasts[entry.id] = view
        if entry.level >= .warn {
            let text = [entry.title.isEmpty ? entry.level.name : entry.title, entry.message].joined(separator: ": ")
            NSAccessibility.post(
                element: view, notification: .announcementRequested,
                userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            view.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                view.animator().alphaValue = 1
            }
        }
        return view
    }

    @discardableResult
    private func layoutToasts() -> CGFloat {
        var y: CGFloat = 0
        for id in order {
            guard let view = toasts[id] else { continue }
            let height = view.height(for: bounds.width)
            view.frame = CGRect(x: 0, y: y, width: bounds.width, height: height)
            y += height + 8
        }
        return max(0, y - 8)
    }

    override func layout() {
        super.layout()
        layoutToasts()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(
                rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        hoverChanged(true)
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        hoverChanged(false)
    }
}

@MainActor
private final class ToastView: NSView {
    var onClose: () -> Void = {}
    var onClick: () -> Void = {}
    private let background = popoverBackground()
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let close = NSButton()
    private static let inset: CGFloat = 12

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        shadowed(self)
        addSubview(background)
        icon.imageScaling = .scaleProportionallyDown
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        count.textColor = .secondaryLabelColor
        message.font = .systemFont(ofSize: 12)
        message.maximumNumberOfLines = 6
        message.lineBreakMode = .byTruncatingTail
        message.cell?.truncatesLastVisibleLine = true
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss")
        close.isBordered = false
        close.contentTintColor = .secondaryLabelColor
        close.target = self
        close.action = #selector(closeClicked)
        close.setAccessibilityLabel("Dismiss notification")
        for view in [icon, title, count, message, close] as [NSView] { addSubview(view) }
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func show(_ entry: NoticeCenter.Entry) {
        icon.image = NSImage(systemSymbolName: entry.level.symbol, accessibilityDescription: entry.level.name)
        icon.contentTintColor = entry.level.tint
        title.stringValue = entry.title.isEmpty ? entry.level.name : entry.title
        count.stringValue = entry.count > 1 ? "×\(entry.count)" : ""
        message.stringValue = entry.message
        setAccessibilityLabel([title.stringValue, entry.message].joined(separator: ", "))
        needsLayout = true
    }

    func height(for width: CGFloat) -> CGFloat {
        let textWidth = width - Self.inset * 2 - 24
        message.preferredMaxLayoutWidth = textWidth
        let messageHeight = min(message.fittingSize.height, 6 * 16)
        return Self.inset + 16 + 4 + max(16, messageHeight) + Self.inset
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        let inset = Self.inset
        icon.frame = CGRect(x: inset, y: inset, width: 16, height: 16)
        close.frame = CGRect(x: bounds.width - inset - 14, y: inset, width: 14, height: 14)
        let countWidth = count.stringValue.isEmpty ? 0 : count.fittingSize.width + 6
        count.frame = CGRect(x: close.frame.minX - countWidth - 2, y: inset, width: countWidth, height: 16)
        title.frame = CGRect(x: inset + 24, y: inset, width: max(0, count.frame.minX - inset - 28), height: 16)
        message.frame = CGRect(
            x: inset + 24, y: inset + 20, width: bounds.width - inset * 2 - 24,
            height: bounds.height - inset * 2 - 20)
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }

    @objc private func closeClicked() { onClose() }
}

// MARK: - Progress

/// Running tasks in the title bar: a spinner or a bar, the first task's
/// label and how many more run. Clicking opens the history.
@MainActor
final class ProgressBadge: NSView {
    var onClick: () -> Void = {}
    private let spinner = NSProgressIndicator()
    private let bar = NSProgressIndicator()
    private let label = NSTextField(labelWithString: "")
    private let done = NSImageView()

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        bar.style = .bar
        bar.isIndeterminate = false
        bar.controlSize = .small
        bar.minValue = 0
        bar.maxValue = 100
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        done.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Finished")
        done.contentTintColor = .systemGreen
        for view in [spinner, bar, label, done] as [NSView] { addSubview(view) }
        setAccessibilityRole(.progressIndicator)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    /// Returns the width it needs, 0 when there is nothing to show.
    @discardableResult
    func show(_ center: NoticeCenter) -> CGFloat {
        guard let first = center.running.first ?? center.tasks.last else {
            spinner.stopAnimation(nil)
            isHidden = true
            return 0
        }
        isHidden = false
        let running = center.running
        var text = first.label
        if running.count > 1 { text += "  +\(running.count - 1) more" }
        if running.isEmpty {
            text =
                first.progress.status == .success
                ? "\(first.label) · done" : "\(first.label) · \(first.progress.status.rawValue)"
        }
        label.stringValue = text
        label.toolTip = center.tasks.map(\.label).joined(separator: "\n")
        done.isHidden = !running.isEmpty || first.progress.status != .success
        if !running.isEmpty, let percent = center.overallPercent {
            spinner.stopAnimation(nil)
            bar.isHidden = false
            bar.doubleValue = Double(percent)
        } else {
            bar.isHidden = true
            if running.isEmpty { spinner.stopAnimation(nil) } else { spinner.startAnimation(nil) }
        }
        setAccessibilityLabel(text)
        if let percent = center.overallPercent { setAccessibilityValue("\(percent)%") }
        needsLayout = true
        return min(320, 16 + 6 + (bar.isHidden ? 0 : 56) + label.fittingSize.width)
    }

    override func layout() {
        super.layout()
        let mid = bounds.height / 2
        spinner.frame = CGRect(x: 0, y: mid - 8, width: 16, height: 16)
        done.frame = spinner.frame
        var x: CGFloat = 22
        if !bar.isHidden {
            bar.frame = CGRect(x: x, y: mid - 6, width: 50, height: 12)
            x += 56
        }
        label.frame = CGRect(x: x, y: mid - 8, width: max(0, bounds.width - x), height: 16)
    }

    override func mouseUp(with event: NSEvent) { onClick() }
}

// MARK: - History

/// Every notification this window received, newest first, with running
/// tasks above. Escape closes, ⌘C copies the chosen message.
@MainActor
final class NotificationsPanel: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var dismissed: () -> Void = {}
    var onClear: () -> Void = {}
    /// Closes the panel and runs an Ex command, such as `messages`.
    var openCommand: (String) -> Void = { _ in }
    private let background = popoverBackground()
    private let heading = NSTextField(labelWithString: "Notifications")
    private let tasksLabel = NSTextField(wrappingLabelWithString: "")
    private let table = KeyTable()
    private let scroll = NSScrollView()
    private let empty = NSTextField(labelWithString: "No notifications yet.")
    private let clear = NSButton(title: "Clear", target: nil, action: nil)
    private let messages = NSButton(title: "Show :messages", target: nil, action: nil)
    private var entries: [NoticeCenter.Entry] = []
    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .medium
        formatter.dateStyle = .none
        return formatter
    }()

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        shadowed(self)
        addSubview(background)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        addSubview(heading)
        tasksLabel.font = .systemFont(ofSize: 11)
        tasksLabel.textColor = .secondaryLabelColor
        addSubview(tasksLabel)
        clear.controlSize = .small
        clear.bezelStyle = .rounded
        clear.target = self
        clear.action = #selector(clearClicked)
        addSubview(clear)
        messages.isBordered = false
        messages.contentTintColor = .linkColor
        messages.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        messages.target = self
        messages.action = #selector(messagesClicked)
        messages.toolTip = "Neovim's own message history, which keeps messages PicoVim did not show"
        addSubview(messages)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("notice"))
        table.addTableColumn(column)
        table.headerView = nil
        table.usesAutomaticRowHeights = true
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Notifications")
        table.onEscape = { [weak self] in self?.close() }
        table.onCopy = { [weak self] in self?.copySelected() }
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        addSubview(scroll)
        empty.textColor = .secondaryLabelColor
        empty.alignment = .center
        addSubview(empty)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func present(in host: NSView, editorFocus: @escaping () -> Void) {
        frame = PanelPlacement.frame(
            CGSize(width: 560, height: entries.isEmpty ? 220 : 520), minimum: CGSize(width: 320, height: 220),
            in: host.bounds,
            top: OverlayPanel.top(in: host))
        autoresizingMask = PanelPlacement.resizing
        host.addSubview(self)
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(table)
        let previous = dismissed
        dismissed = {
            previous()
            editorFocus()
        }
    }

    func close(then action: (@MainActor () -> Void)? = nil) {
        guard superview != nil else { return }
        removeFromSuperview()
        dismissed()
        if let action { DispatchQueue.main.async { action() } }
    }

    func show(_ center: NoticeCenter) {
        let changed = center.history != entries
        entries = center.history
        if changed {
            table.reloadData()
            if !entries.isEmpty, table.selectedRow < 0 { table.selectRowIndexes([0], byExtendingSelection: false) }
        }
        tasksLabel.stringValue = center.running.map { task in
            task.progress.percent.map { "\(task.label) · \($0)%" } ?? task.label
        }.joined(separator: "\n")
        empty.isHidden = !entries.isEmpty
        clear.isEnabled = !entries.isEmpty
        needsLayout = true
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        let inset: CGFloat = 14
        heading.frame = CGRect(x: inset, y: 12, width: 200, height: 18)
        let clearWidth = clear.fittingSize.width
        clear.frame = CGRect(x: bounds.width - inset - clearWidth, y: 10, width: clearWidth, height: 22)
        tasksLabel.preferredMaxLayoutWidth = bounds.width - inset * 2
        let tasksHeight = tasksLabel.stringValue.isEmpty ? 0 : tasksLabel.fittingSize.height + 6
        tasksLabel.frame = CGRect(x: inset, y: 38, width: bounds.width - inset * 2, height: tasksHeight)
        let top = 38 + tasksHeight
        let footer: CGFloat = 30
        scroll.frame = CGRect(x: 4, y: top, width: bounds.width - 8, height: bounds.height - top - footer)
        table.tableColumns.first?.width = scroll.contentSize.width
        empty.frame = CGRect(x: inset, y: scroll.frame.midY - 10, width: bounds.width - inset * 2, height: 20)
        let messagesWidth = messages.fittingSize.width
        messages.frame = CGRect(x: inset, y: bounds.height - footer + 6, width: messagesWidth, height: 18)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) ?? self }

    override func cancelOperation(_ sender: Any?) { close() }

    private func copySelected() {
        guard table.selectedRow >= 0, table.selectedRow < entries.count else { return NSSound.beep() }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entries[table.selectedRow].message, forType: .string)
    }

    @objc private func clearClicked() { onClear() }

    @objc private func messagesClicked() {
        let open = openCommand
        close { open("messages") }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PanelRowView() }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let view = tableView.makeView(withIdentifier: HistoryRow.identifier, owner: nil) as? HistoryRow ?? HistoryRow()
        let entry = entries[row]
        view.show(entry, time: Self.time.string(from: entry.date))
        return view
    }
}

/// A table that hands Escape and ⌘C to its panel.
/// An outline with the same keys as `KeyTable`; arrows still expand and
/// collapse.
@MainActor
final class KeyOutline: NSOutlineView {
    var onEscape: () -> Void = {}
    var onReturn: (() -> Void)?
    var onTab: (() -> Void)?
    /// Sees every key first; true when it handled the key.
    var onKey: ((NSEvent) -> Bool)?

    override func cancelOperation(_ sender: Any?) { onEscape() }
    override func keyDown(with event: NSEvent) {
        if let onKey, onKey(event) { return }
        if event.keyCode == 53 { return onEscape() }
        if event.keyCode == 36 || event.keyCode == 76, let onReturn { return onReturn() }
        if event.keyCode == 48, let onTab { return onTab() }
        super.keyDown(with: event)
    }
}

@MainActor
final class KeyTable: NSTableView {
    var onEscape: () -> Void = {}
    var onCopy: () -> Void = {}
    /// Return and Space, when a panel uses them; nil leaves them to the table.
    var onReturn: (() -> Void)?
    var onSpace: (() -> Void)?
    /// Sees every key first; true when the panel handled it.
    var onKey: ((NSEvent) -> Bool)?

    override func cancelOperation(_ sender: Any?) { onEscape() }
    override func keyDown(with event: NSEvent) {
        if let onKey, onKey(event) { return }
        if event.keyCode == 53 { return onEscape() }
        if event.keyCode == 36 || event.keyCode == 76, let onReturn { return onReturn() }
        if event.keyCode == 49, let onSpace { return onSpace() }
        super.keyDown(with: event)
    }
    @objc func copy(_ sender: Any?) { onCopy() }
}

@MainActor
private final class HistoryRow: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("HistoryRow")
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let time = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        time.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        time.textColor = .tertiaryLabelColor
        message.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        message.maximumNumberOfLines = 12
        message.lineBreakMode = .byTruncatingTail
        message.isSelectable = false
        for view in [icon, title, time, message] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            icon.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            icon.widthAnchor.constraint(equalToConstant: 14),
            icon.heightAnchor.constraint(equalToConstant: 14),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            title.firstBaselineAnchor.constraint(equalTo: icon.bottomAnchor, constant: -3),
            time.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
            time.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            time.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            message.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            message.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            message.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 3),
            message.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func show(_ entry: NoticeCenter.Entry, time stamp: String) {
        icon.image = NSImage(systemSymbolName: entry.level.symbol, accessibilityDescription: entry.level.name)
        icon.contentTintColor = entry.level.tint
        let name = entry.title.isEmpty ? entry.level.name : entry.title
        title.stringValue = entry.count > 1 ? "\(name)  ×\(entry.count)" : name
        time.stringValue = stamp
        message.stringValue = entry.message
        setAccessibilityLabel("\(entry.level.name), \(name), \(stamp): \(entry.message)")
    }
}
