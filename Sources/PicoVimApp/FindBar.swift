import AppKit
import PicoVimCore
import PicoVimPresentation

/// The ⌘F bar at the top right. Every match, count and replacement comes
/// from Neovim, so 'ignorecase', 'smartcase', 'hlsearch', `n`, `N` and undo
/// behave as after a typed `/` or `:s`.
@MainActor
final class FindBar: NSView, NSSearchFieldDelegate {
    /// Runs one step in Neovim and returns the result, nil if not ready.
    var run: (FindQuery, FindAction) async -> FindResult? = { _, _ in nil }
    var dismissed: () -> Void = {}
    /// The bar's height changed, so overlays below it move.
    var resized: () -> Void = {}

    private let background = popoverBackground()
    private let disclosure = NSButton()
    private let field = NSSearchField()
    private let replaceField = NSTextField()
    private let matchCase = FindBar.toggle("Aa", "Match Case")
    private let wholeWord = FindBar.toggle("ab", "Whole Word")
    private let regex = FindBar.toggle(".*", "Vim Regular Expression")
    private let count = NSTextField(labelWithString: "")
    private let previous = FindBar.icon("chevron.up", "Previous Match (⇧⌘G)")
    private let next = FindBar.icon("chevron.down", "Next Match (⌘G)")
    private let closeButton = FindBar.icon("xmark", "Close (Escape)")
    private let replaceOne = NSButton(title: "Replace", target: nil, action: nil)
    private let replaceAll = NSButton(title: "All", target: nil, action: nil)
    private var busy = false
    private var pending: FindAction?
    private(set) var replacing = false

    static let width: CGFloat = 470
    var height: CGFloat { replacing ? 70 : 38 }
    override var isFlipped: Bool { true }

    var query: FindQuery {
        FindQuery(
            field.stringValue, regex: regex.state == .on, matchCase: matchCase.state == .on,
            wholeWord: wholeWord.state == .on)
    }

    private static func toggle(_ title: String, _ tip: String) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
        button.bezelStyle = .recessed
        button.setButtonType(.pushOnPushOff)
        button.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        button.toolTip = tip
        button.setAccessibilityLabel(tip)
        return button
    }

    private static func icon(_ symbol: String, _ tip: String) -> NSButton {
        let button = NSButton(
            image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage(), target: nil,
            action: nil)
        button.isBordered = false
        button.toolTip = tip
        return button
    }

    init() {
        super.init(frame: .zero)
        shadowed(self)
        addSubview(background)
        disclosure.bezelStyle = .disclosure
        disclosure.setButtonType(.pushOnPushOff)
        disclosure.title = ""
        disclosure.toolTip = "Replace (⌥⌘F)"
        disclosure.setAccessibilityLabel("Show Replace")
        field.placeholderString = "Find"
        field.sendsSearchStringImmediately = true
        field.delegate = self
        field.setAccessibilityLabel("Find")
        (field.cell as? NSSearchFieldCell)?.cancelButtonCell = nil
        replaceField.placeholderString = "Replace"
        replaceField.delegate = self
        replaceField.setAccessibilityLabel("Replace with")
        count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        count.textColor = .secondaryLabelColor
        count.alignment = .right
        for button in [replaceOne, replaceAll] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        }
        replaceAll.toolTip = "Replace All in this buffer (one undo)"
        let actions: [(NSButton, Selector)] = [
            (disclosure, #selector(toggleReplace)), (matchCase, #selector(optionsChanged)),
            (wholeWord, #selector(optionsChanged)), (regex, #selector(optionsChanged)),
            (previous, #selector(findPrevious)), (next, #selector(findNext)), (closeButton, #selector(closeClicked)),
            (replaceOne, #selector(replaceClicked)), (replaceAll, #selector(replaceAllClicked)),
        ]
        for (button, action) in actions {
            button.target = self
            button.action = action
        }
        for view in [
            disclosure, field, matchCase, wholeWord, regex, count, previous, next, closeButton, replaceField,
            replaceOne, replaceAll,
        ] as [NSView] {
            addSubview(view)
        }
        setAccessibilityRole(.group)
        setAccessibilityLabel("Find")
        showReplace(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    // MARK: Presentation

    /// Focuses the find field, seeded with `text` when given, and searches.
    func focus(seed: String?, replace: Bool) {
        if let seed, !seed.isEmpty { field.stringValue = seed }
        if replace != replacing && (replace || seed != nil) { showReplace(replace) }
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        if !field.stringValue.isEmpty { perform(.preview) }
    }

    func close() {
        guard superview != nil else { return }
        removeFromSuperview()
        dismissed()
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        let h: CGFloat = 22
        var x: CGFloat = 6
        disclosure.frame = CGRect(x: x, y: 8, width: 18, height: h)
        x += 22
        let right = bounds.width - 8
        closeButton.frame = CGRect(x: right - 18, y: 8, width: 18, height: h)
        next.frame = CGRect(x: closeButton.frame.minX - 22, y: 8, width: 18, height: h)
        previous.frame = CGRect(x: next.frame.minX - 20, y: 8, width: 18, height: h)
        count.frame = CGRect(x: previous.frame.minX - 82, y: 11, width: 78, height: 16)
        var toggleX = count.frame.minX - 4
        for button in [regex, wholeWord, matchCase] {
            toggleX -= 26
            button.frame = CGRect(x: toggleX, y: 8, width: 24, height: h)
            toggleX -= 2
        }
        field.frame = CGRect(x: x, y: 8, width: max(60, toggleX - x - 4), height: h)
        let replaceWidth = replaceAll.fittingSize.width
        replaceAll.frame = CGRect(x: right - replaceWidth, y: 39, width: replaceWidth, height: h)
        let oneWidth = replaceOne.fittingSize.width
        replaceOne.frame = CGRect(x: replaceAll.frame.minX - oneWidth - 4, y: 39, width: oneWidth, height: h)
        replaceField.frame = CGRect(x: x, y: 39, width: max(60, replaceOne.frame.minX - x - 8), height: h)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) ?? self }
    override func cancelOperation(_ sender: Any?) { close() }

    @objc func toggleReplace() { showReplace(!replacing) }

    private func showReplace(_ show: Bool) {
        replacing = show
        disclosure.state = show ? .on : .off
        for view in [replaceField, replaceOne, replaceAll] as [NSView] { view.isHidden = !show }
        frame.size.height = height
        resized()
        if show { window?.makeFirstResponder(replaceField) }
        needsLayout = true
    }

    // MARK: Searching

    @objc private func optionsChanged() { perform(.preview) }
    @objc func findNext() { perform(.next) }
    @objc func findPrevious() { perform(.previous) }
    @objc private func closeClicked() { close() }
    @objc private func replaceClicked() { perform(.replace(replaceField.stringValue)) }
    @objc private func replaceAllClicked() { perform(.replaceAll(replaceField.stringValue)) }

    func controlTextDidChange(_ notification: Notification) {
        guard (notification.object as? NSTextField) === field else { return }
        perform(.preview)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if control === replaceField {
                perform(.replace(replaceField.stringValue))
            } else {
                perform(shift ? .previous : .next)
            }
        case #selector(NSResponder.cancelOperation(_:)): close()
        case #selector(NSResponder.insertTab(_:)) where control === field && replacing:
            window?.makeFirstResponder(replaceField)
        case #selector(NSResponder.insertBacktab(_:)) where control === replaceField:
            window?.makeFirstResponder(field)
        default: return false
        }
        return true
    }

    /// Runs `action` in Neovim. While one runs, only the latest waits, so
    /// fast typing never queues stale searches.
    func perform(_ action: FindAction) {
        if busy {
            pending = action
            return
        }
        busy = true
        let query = query
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.run(query, action)
            self.busy = false
            if let result { self.show(result) }
            if let next = self.pending {
                self.pending = nil
                self.perform(next)
            }
        }
    }

    private func show(_ result: FindResult) {
        let empty = field.stringValue.isEmpty
        count.stringValue = empty ? "" : result.label
        count.textColor = !empty && (result.total == 0 || !result.error.isEmpty) ? .systemRed : .secondaryLabelColor
        count.toolTip = result.error.isEmpty ? nil : result.error
        if result.replaced > 0 {
            count.stringValue = "Replaced \(result.replaced)"
            count.textColor = .secondaryLabelColor
        }
        let hasMatches = result.total > 0
        for button in [previous, next, replaceOne, replaceAll] { button.isEnabled = hasMatches }
        setAccessibilityValue(count.stringValue)
    }
}
