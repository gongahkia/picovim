import AppKit
import PicoVimMac
import PicoVimPresentation

@MainActor
final class EditorView: NSView {
    private let renderer: GridRenderer
    private let demo: Bool
    private var screen: Screen?
    private var background: Int?
    var viewportChanged: (GridSize) -> Void = { _ in }
    var sendInput: (String) -> Bool = { _ in false }
    var sendAction: (EditorAction) -> Bool = { _ in false }
    var nativeShortcuts = true

    init(demo: Bool, scale: CGFloat) {
        let renderer = GridRenderer(scale: scale)
        self.renderer = renderer
        self.demo = demo
        let size = renderer.geometry.viewport(for: GridSize(columns: 112, rows: 32))
        super.init(frame: CGRect(origin: .zero, size: size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    var gridSize: GridSize { renderer.geometry.grid(for: bounds.size) }

    func display(_ next: Screen) {
        screen = next
        let rgb = next.palette.normal.background
        if background != rgb {
            background = rgb
            let r = CGFloat((rgb >> 16) & 255) / 255
            let g = CGFloat((rgb >> 8) & 255) / 255
            let b = CGFloat(rgb & 255) / 255
            let dark = 0.2126 * r + 0.7152 * g + 0.0722 * b < 0.5
            window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window?.backgroundColor = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        }
        updateMetrics()
        needsDisplay = true
    }

    private func updateMetrics() {
        guard let window else { return }
        let old = renderer.geometry
        renderer.configure(frame: screen?.frame, scale: window.backingScaleFactor)
        if renderer.geometry != old {
            viewportChanged(gridSize)
            needsDisplay = true
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateMetrics()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateMetrics()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        viewportChanged(gridSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        if let screen {
            renderer.draw(screen, in: context, bounds: bounds, focused: window?.isKeyWindow == true)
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

    @objc func menuCommand(_ sender: NSMenuItem) {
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

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard !demo, window?.firstResponder === self, event.type == .keyDown,
            event.modifierFlags.contains(.command),
            case .notation(let keys) = KeyboardAdapter.stroke(event).route(nativeShortcuts: nativeShortcuts)
        else { return super.performKeyEquivalent(with: event) }
        if !sendInput(keys) { NSSound.beep() }
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch KeyboardAdapter.stroke(event).route(nativeShortcuts: nativeShortcuts) {
        case .text(let text):
            if demo && text != " " { return }
            if !text.isEmpty && !sendInput(KeyRoute.literal(text)) { NSSound.beep() }
        case .notation(let keys):
            if !demo && !sendInput(keys) { NSSound.beep() }
        case .shortcut(let action): perform(action)
        case .system:
            super.keyDown(with: event)
        }
    }
}
