import AppKit
import CoreText
import PicoVimCore
import PicoVimPresentation

@MainActor
package final class EditorView: NSView {
    private let renderer: GridRenderer
    private let demo: Bool
    private var screen: Screen?
    private var background: Int?
    private var dragging: MouseInput.Button?
    private var scroll = ScrollAccumulator()
    private var composition = Composition()
    private var workspace: WorkspaceProjection?
    private var strips: [WindowID: TabStrip] = [:]
    private var fileLayout = FileStripLayout()
    package var viewportChanged: (GridSize) -> Void = { _ in }
    package var sendInput: (String) -> Bool = { _ in false }
    package var sendAction: (EditorAction) -> Bool = { _ in false }
    package var didDraw: ((Screen) -> Void)?
    package var nativeShortcuts = true

    package init(demo: Bool, scale: CGFloat, typography: Typography = Typography()) {
        let renderer = GridRenderer(scale: scale)
        renderer.typography = typography
        renderer.configure(frame: nil, scale: scale)
        self.renderer = renderer
        self.demo = demo
        let size = renderer.geometry.viewport(for: GridSize(columns: 112, rows: 32))
        super.init(frame: CGRect(origin: .zero, size: size))
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { return nil }

    package override var isFlipped: Bool { true }
    package override var isOpaque: Bool { true }
    package override var acceptsFirstResponder: Bool { true }
    package var fileStripCount: Int { strips.count }
    package var gridSize: GridSize {
        renderer.geometry.grid(for: CGSize(width: bounds.width, height: bounds.height - fileLayout.reserved))
    }

    func updateFiles(_ projection: WorkspaceProjection?) {
        workspace = projection
        layoutFiles()
    }

    private func layoutFiles() {
        let old = fileLayout.reserved
        if let workspace, let frame = screen?.frame {
            fileLayout = FileStripLayout(
                workspace, geometry: renderer.geometry, viewport: bounds.size,
                columns: frame.width, rows: frame.height, transient: frame.mode.hasPrefix("cmdline"))
        } else {
            fileLayout = FileStripLayout()
        }
        let visible = Set(fileLayout.headers.map { $0.window.id })
        for id in strips.keys where !visible.contains(id) { strips.removeValue(forKey: id)?.removeFromSuperview() }
        for header in fileLayout.headers {
            let id = header.window.id
            let strip: TabStrip
            if let existing = strips[id] {
                strip = existing
            } else {
                strip = TabStrip()
                strip.submit = { [weak self] in self?.workspaceAction($0) }
                addSubview(strip)
                strips[id] = strip
            }
            strip.frame = header.rect
            strip.update(workspace, split: header.window)
        }
        if old != fileLayout.reserved { viewportChanged(gridSize) }
        if hasMarkedText() { inputContext?.invalidateCharacterCoordinates() }
        needsDisplay = true
    }

    func workspaceAction(_ action: WorkspaceAction) {
        guard commitComposition() else { return }
        window?.makeFirstResponder(self)
        if !sendAction(.workspace(action)) { NSSound.beep() }
    }

    package func display(_ next: Screen) {
        let moved = screen?.frame.cursor != next.frame.cursor
        let reflow =
            screen?.frame.width != next.frame.width || screen?.frame.height != next.frame.height
            || screen?.frame.mode.hasPrefix("cmdline") != next.frame.mode.hasPrefix("cmdline")
        screen = next
        if !next.frame.mouseEnabled {
            dragging = nil
            scroll = ScrollAccumulator()
        }
        let rgb = next.palette.normal.background
        if background != rgb {
            background = rgb
            let r = CGFloat((rgb >> 16) & 255) / 255
            let g = CGFloat((rgb >> 8) & 255) / 255
            let b = CGFloat(rgb & 255) / 255
            let dark = 0.2126 * r + 0.7152 * g + 0.0722 * b < 0.5
            window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window?.backgroundColor = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
            for strip in strips.values { strip.needsDisplay = true }
        }
        updateMetrics()
        if reflow && workspace != nil { layoutFiles() }
        if moved && hasMarkedText() { inputContext?.invalidateCharacterCoordinates() }
        needsDisplay = true
    }

    /// The preferred font and zoom. `guifont` still takes priority.
    package var typography: Typography {
        get { renderer.typography }
        set {
            renderer.typography = newValue
            updateMetrics()
        }
    }

    private func updateMetrics() {
        guard let window else { return }
        let old = renderer.geometry
        renderer.configure(frame: screen?.frame, scale: window.backingScaleFactor)
        if renderer.geometry != old {
            if workspace != nil { layoutFiles() }
            if hasMarkedText() { inputContext?.invalidateCharacterCoordinates() }
            viewportChanged(gridSize)
            needsDisplay = true
        }
    }

    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateMetrics()
    }

    package override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateMetrics()
    }

    package override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if workspace != nil { layoutFiles() }
        viewportChanged(gridSize)
        needsDisplay = true
    }

    package override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        if let screen {
            renderer.draw(screen, in: context, bounds: bounds, focused: window?.isKeyWindow == true, layout: fileLayout)
            if hasMarkedText() { drawComposition() }
            didDraw?(screen)
        } else {
            NSColor.textBackgroundColor.setFill()
            bounds.fill()
            let label = NSAttributedString(
                string: "Starting Neovim…",
                attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor])
            let size = label.size()
            label.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
        }
    }

    @discardableResult
    private func pointer(_ action: MouseInput.Action, _ event: NSEvent) -> Bool {
        guard !demo, let frame = screen?.frame, frame.mouseEnabled else { return false }
        let dragging: Bool
        switch action {
        case .drag, .release: dragging = true
        case .press, .wheel: dragging = false
        }
        guard let point = fileLayout.gridPoint(convert(event.locationInWindow, from: nil), dragging: dragging)
        else { return false }
        guard
            let input = renderer.geometry.mouse(
                action, at: point, columns: frame.width, rows: frame.height,
                modifiers: KeyboardAdapter.modifiers(event.modifierFlags))
        else { return false }
        guard sendAction(.mouse(input)) else {
            NSSound.beep()
            return false
        }
        return true
    }

    private func press(_ button: MouseInput.Button, _ event: NSEvent) {
        guard commitComposition() else { return }
        window?.makeFirstResponder(self)
        // Send every physical click. Neovim uses 'mousetime' to detect repeats.
        if pointer(.press(button), event) { dragging = button }
    }

    private func drag(_ button: MouseInput.Button, _ event: NSEvent) {
        if dragging == button { pointer(.drag(button), event) }
    }

    private func release(_ button: MouseInput.Button, _ event: NSEvent) {
        guard dragging == button else { return }
        dragging = nil
        pointer(.release(button), event)
    }

    package override func mouseDown(with event: NSEvent) { press(.left, event) }
    package override func mouseDragged(with event: NSEvent) { drag(.left, event) }
    package override func mouseUp(with event: NSEvent) { release(.left, event) }
    package override func rightMouseDown(with event: NSEvent) { press(.right, event) }
    package override func rightMouseDragged(with event: NSEvent) { drag(.right, event) }
    package override func rightMouseUp(with event: NSEvent) { release(.right, event) }
    package override func otherMouseDown(with event: NSEvent) { if event.buttonNumber == 2 { press(.middle, event) } }
    package override func otherMouseDragged(with event: NSEvent) { if event.buttonNumber == 2 { drag(.middle, event) } }
    package override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { release(.middle, event) } }

    package override func scrollWheel(with event: NSEvent) {
        guard !demo, screen?.frame.mouseEnabled == true else { return }
        if event.phase.contains(.cancelled) {
            scroll = ScrollAccumulator()
            return
        }
        let steps = scroll.steps(
            x: event.scrollingDeltaX, y: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
            cell: renderer.geometry.cell, began: event.phase.contains(.began))
        for step in steps {
            if !pointer(.wheel(step), event) { break }
        }
    }

    @objc package func menuCommand(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let action = Shortcut(rawValue: key) else { return }
        perform(action)
    }

    private func perform(_ shortcut: Shortcut) {
        if shortcut == .quit {
            NSApp.terminate(nil)
            return
        }
        if shortcut == .close {
            window?.performClose(nil)
            return
        }
        guard !demo else {
            NSSound.beep()
            return
        }
        let action: EditorAction
        guard commitComposition() else { return }
        switch shortcut {
        case .copy: action = .copy
        case .cut: action = .cut
        case .paste: action = .paste
        case .undo: action = .edit(.undo)
        case .redo: action = .edit(.redo)
        case .selectAll: action = .edit(.selectAll)
        case .save: action = .edit(.save)
        case .new: action = .edit(.new)
        case .open:
            guard let window else { return }
            let panel = NSOpenPanel()
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.beginSheetModal(for: window) { [weak self] response in
                guard let self, response == .OK, let path = panel.url?.path else { return }
                if !self.sendAction(.edit(.open(path))) { NSSound.beep() }
            }
            return
        case .quit, .close: return
        }
        if !sendAction(action) { NSSound.beep() }
    }

    package override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard !demo, window?.firstResponder === self, event.type == .keyDown,
            event.modifierFlags.contains(.command),
            case .notation(let keys) = KeyboardAdapter.stroke(event).route(nativeShortcuts: nativeShortcuts)
        else { return super.performKeyEquivalent(with: event) }
        guard commitComposition() else { return true }
        if !sendInput(keys) { NSSound.beep() }
        return true
    }

    package override func keyDown(with event: NSEvent) {
        let stroke = KeyboardAdapter.stroke(event)
        if hasMarkedText() {
            if stroke.key == .escape { cancelOperation(nil) } else { interpretKeyEvents([event]) }
            return
        }
        switch stroke.route(nativeShortcuts: nativeShortcuts) {
        case .text(let text):
            if demo {
                if text == " " && !sendInput(" ") { NSSound.beep() }
            } else {
                // The input context owns dead keys and printable commits.
                // Never submit event.characters as a second fallback.
                interpretKeyEvents([event])
            }
        case .notation(let keys):
            if !demo && !sendInput(keys) { NSSound.beep() }
        case .shortcut(let action): perform(action)
        case .system:
            super.keyDown(with: event)
        }
    }

    package override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() {
            composition.cancel()
            inputContext?.discardMarkedText()
            needsDisplay = true
        } else if !demo && !sendInput("<Esc>") {
            NSSound.beep()
        }
    }

    package override func doCommand(by selector: Selector) {
        if selector == #selector(cancelOperation(_:)) {
            cancelOperation(nil)
            return
        }
        if hasMarkedText() {
            if selector == #selector(insertNewline(_:)) { unmarkText() }
            return
        }
        super.doCommand(by: selector)
    }
}

// The Xcode 16 SDK imports this Objective-C protocol without actor annotations.
// Keep the view isolated and use dynamic isolation checks at this boundary.
extension EditorView: @preconcurrency NSTextInputClient {
    package func hasMarkedText() -> Bool { !composition.text.isEmpty }
    package func markedRange() -> NSRange { composition.marked }
    package func selectedRange() -> NSRange { composition.selection }
    package func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    private func plain(_ value: Any) -> String? {
        (value as? NSAttributedString)?.string ?? value as? String
    }

    package func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard !demo, let text = plain(string),
            composition.mark(text, selected: selectedRange, replacing: replacementRange)
        else {
            NSSound.beep()
            return
        }
        needsDisplay = true
        inputContext?.invalidateCharacterCoordinates()
    }

    package func insertText(_ string: Any, replacementRange: NSRange) {
        guard !demo, let text = plain(string),
            let commit = composition.replacing(replacementRange, with: text)
        else {
            NSSound.beep()
            return
        }
        _ = commitText(commit)
    }

    private func commitText(_ text: String) -> Bool {
        guard text.isEmpty || sendInput(KeyRoute.literal(text)) else {
            NSSound.beep()
            return false
        }
        if hasMarkedText() {
            composition.cancel()
            needsDisplay = true
        }
        return true
    }

    package func unmarkText() {
        if hasMarkedText() { _ = commitText(composition.text) }
    }

    package func commitComposition() -> Bool {
        guard hasMarkedText() else { return true }
        guard commitText(composition.text) else { return false }
        inputContext?.discardMarkedText()
        return true
    }

    private var preedit: NSAttributedString {
        let attributed = NSMutableAttributedString(
            string: composition.text,
            attributes: [
                .font: renderer.compositionFont, .foregroundColor: NSColor.textColor,
                .backgroundColor: NSColor.textBackgroundColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
            ])
        if composition.selection.length > 0 {
            attributed.addAttributes(
                [
                    .backgroundColor: NSColor.selectedTextBackgroundColor,
                    .foregroundColor: NSColor.selectedTextColor,
                ], range: composition.selection)
        }
        return attributed
    }

    package func attributedSubstring(
        forProposedRange range: NSRange, actualRange: NSRangePointer?
    ) -> NSAttributedString? {
        guard hasMarkedText(), let actual = composition.range(for: range) else {
            actualRange?.pointee = Composition.unspecified
            return nil
        }
        actualRange?.pointee = actual
        return preedit.attributedSubstring(from: actual)
    }

    private func anchor(for string: NSAttributedString) -> CGRect {
        let cursor = screen?.frame.cursor
        var rect = renderer.geometry.rect(row: cursor?.row ?? 0, column: cursor?.column ?? 0)
        rect.origin = fileLayout.displayPoint(rect.origin)
        rect.size.width = max(rect.width, string.size().width.rounded(.up))
        rect.origin.x = max(0, min(rect.minX, bounds.maxX - rect.width))
        rect.origin.y = max(0, min(rect.minY, bounds.maxY - rect.height))
        return rect
    }

    private func drawComposition() {
        let string = preedit
        let rect = anchor(for: string)
        NSColor.textBackgroundColor.setFill()
        rect.fill()
        string.draw(at: CGPoint(x: rect.minX, y: rect.midY - string.size().height / 2))
        if composition.selection.length == 0 {
            let line = CTLineCreateWithAttributedString(string)
            let x = rect.minX + CTLineGetOffsetForStringIndex(line, composition.selection.location, nil)
            NSColor.textColor.setFill()
            CGRect(x: x, y: rect.minY, width: renderer.geometry.pixel, height: rect.height).fill()
        }
    }

    package func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let string = preedit
        var rect = anchor(for: string)
        let actual = composition.range(for: range) ?? composition.selection
        actualRange?.pointee = actual
        if hasMarkedText() {
            let line = CTLineCreateWithAttributedString(string)
            let start = CTLineGetOffsetForStringIndex(line, actual.location, nil)
            let end = CTLineGetOffsetForStringIndex(line, NSMaxRange(actual), nil)
            rect.origin.x = min(bounds.maxX, rect.minX + min(start, end))
            rect.size.width = max(renderer.geometry.pixel, abs(end - start))
        }
        guard let window else { return rect }
        return window.convertToScreen(convert(rect, to: nil))
    }

    package func characterIndex(for point: NSPoint) -> Int {
        guard let window else { return NSNotFound }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        let string = preedit
        let box = anchor(for: string)
        guard box.contains(local) else { return NSNotFound }
        if !hasMarkedText() { return 0 }
        let line = CTLineCreateWithAttributedString(string)
        let index = CTLineGetStringIndexForPosition(line, CGPoint(x: local.x - box.minX, y: 0))
        return composition.range(for: NSRange(location: index, length: 0))?.location ?? NSNotFound
    }
}
