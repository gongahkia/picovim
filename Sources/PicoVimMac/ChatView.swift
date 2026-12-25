import AppKit
import PicoVimCore
import PicoVimPresentation

/// A native view drawn exactly over a Neovim window's text.
@MainActor
protocol WindowContentView: NSView {
    /// Go to a buffer line of that window, and whether to open what is there.
    var choose: (_ line: Int, _ open: Bool) -> Void { get set }
    /// `rows` are the grid rows' frames in this view, `covered` the cells floats take.
    func show(_ state: FolderWindow, rows: [CGRect], covered: [CGRect], focused: Bool)
}

/// An AI chat (avante.nvim, codecompanion.nvim or CopilotChat.nvim) as
/// formatted text while the cursor is in another window. It keeps to the end
/// as an answer arrives, unless the reader scrolled up. A click enters the
/// window, where the plugin's own text and keys take over.
@MainActor
final class ChatView: NSView, WindowContentView, NSTextViewDelegate {
    var choose: (_ line: Int, _ open: Bool) -> Void = { _, _ in }
    /// Keys typed here after selecting text belong to Neovim.
    var typed: (NSEvent) -> Void = { _ in }
    private(set) var state: FolderWindow?
    private let scroll = NSScrollView()
    private let text = ChatTextView(usingTextLayoutManager: false)
    private var covered: [CGRect] = []
    private var renderedWidth: CGFloat = 0

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.delegate = self
        text.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        text.setAccessibilityLabel("AI chat")
        text.clicked = { [weak self] in self.map { $0.choose($0.state?.cursor ?? 1, false) } }
        text.typed = { [weak self] in self?.typed($0) }
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        addSubview(scroll)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ state: FolderWindow, rows: [CGRect], covered: [CGRect], focused: Bool) {
        let changed = state.chat != self.state?.chat
        self.state = state
        if covered != self.covered {
            self.covered = covered
            needsLayout = true
        }
        if changed { render() }
    }

    /// What it shows, for tests.
    var shownText: String { text.string }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        if covered.isEmpty {
            layer?.mask = nil
        } else {
            // Cells under a float belong to it.
            let path = CGMutablePath()
            path.addRect(bounds)
            for rect in covered { path.addRect(rect.intersection(bounds)) }
            let mask = CAShapeLayer()
            mask.path = path
            mask.fillRule = .evenOdd
            layer?.mask = mask
        }
        if abs(scroll.contentSize.width - renderedWidth) > 1 { render() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // Text blocks keep the colours they were made with.
        render()
    }

    private func render() {
        guard let chat = state?.chat, scroll.contentSize.width > 0 else { return }
        let clip = scroll.contentView
        let atEnd = renderedWidth == 0 || clip.bounds.maxY >= text.frame.height - 24
        let origin = clip.bounds.origin
        renderedWidth = scroll.contentSize.width
        text.frame.size.width = renderedWidth
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let output = MarkdownRenderer.render(
                MarkdownDocument(chat), base: nil, width: max(120, renderedWidth - 16))
            text.textStorage?.setAttributedString(output.text)
        }
        if let container = text.textContainer { text.layoutManager?.ensureLayout(for: container) }
        text.sizeToFit()
        let end = max(0, text.frame.height - clip.bounds.height)
        clip.scroll(to: CGPoint(x: 0, y: atEnd ? end : min(origin.y, end)))
        scroll.reflectScrolledClipView(clip)
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let url = link as? URL ?? (link as? String).flatMap(URL.init(string:))
        // A chat's text is not the user's own: web pages only.
        guard let url, ["http", "https"].contains(url.scheme?.lowercased()) else { return true }
        NSWorkspace.shared.open(url)
        return true
    }
}

private final class ChatTextView: NSTextView {
    var clicked: () -> Void = {}
    var typed: (NSEvent) -> Void = { _ in }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        let onLink =
            index < (textStorage?.length ?? 0) && textStorage?.attribute(.link, at: index, effectiveRange: nil) != nil
        // Returns once the button is up.
        super.mouseDown(with: event)
        if selectedRange().length == 0, !onLink { clicked() }
    }

    override func keyDown(with event: NSEvent) { typed(event) }
}
