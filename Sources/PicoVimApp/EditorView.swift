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

    // Enough for hit-enter prompts, simple answers and :write. Full keyboard
    // translation and NSTextInputClient are intentionally left to M3.
    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags
        guard !flags.contains(.command), !flags.contains(.option), let characters = event.characters else {
            super.keyDown(with: event)
            return
        }
        let keys: String
        switch characters {
        case " ": keys = "<Space>"
        case "\r", "\n": keys = "<CR>"
        case "\u{3}": keys = flags.contains(.control) ? "<C-c>" : "<CR>"
        case "\u{1b}": keys = "<Esc>"
        case "\u{7f}", "\u{8}": keys = "<BS>"
        case "<": keys = "<LT>"
        default:
            guard characters.utf8.count == 1, let first = characters.utf8.first, (33...126).contains(first) else {
                super.keyDown(with: event)
                return
            }
            keys = characters
        }
        if demo && keys != "<Space>" { return }
        if !sendInput(keys) { NSSound.beep() }
    }
}
