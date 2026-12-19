import AppKit
import PicoVimCore
import PicoVimPresentation
import WebKit

/// The Markdown preview at the right of the window. It shows the last
/// Markdown buffer Neovim reported, rendered natively, and keeps the block
/// at the editor's first visible line at its top. An HTML buffer shows as a
/// web page instead, with the page's own scripts off.
@MainActor
package final class MarkdownPreviewView: NSView, NSTextViewDelegate, WKNavigationDelegate {
    package var close: () -> Void = {}
    package var resized: (CGFloat) -> Void = { _ in }
    /// A link was clicked that is not a heading in this document.
    package var openLink: (URL) -> Void = { _ in }

    private let background = NSView()
    private let header = NSView()
    private let title = NSTextField(labelWithString: "Preview")
    private let closeButton = NSButton()
    private let divider = PreviewDivider()
    private let scroll = NSScrollView()
    private let text = NSTextView(usingTextLayoutManager: false)
    private let placeholder = NSTextField(labelWithString: "Open a Markdown or HTML file to preview it.")
    /// Created for the first HTML buffer.
    private var web: WKWebView?
    /// The page's URL: the file, so relative links, images and styles resolve.
    private var page: URL?
    private var pageScroll: Double = 0

    private var document: MarkdownDocument?
    private var buffer: Int?
    private var path = ""
    private var truncated = false
    private var starts: [Int] = []
    private var top = 1
    private var renderedWidth: CGFloat = 0

    package override var isFlipped: Bool { true }

    package init() {
        super.init(frame: .zero)
        background.wantsLayer = true
        addSubview(background)
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.textColor = .secondaryLabelColor
        title.lineBreakMode = .byTruncatingMiddle
        header.addSubview(title)
        closeButton.isBordered = false
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Preview")
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.toolTip = "Close Preview"
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        header.addSubview(closeButton)
        addSubview(header)

        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 18, height: 14)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.delegate = self
        text.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        text.setAccessibilityLabel("Markdown Preview")
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        addSubview(scroll)

        placeholder.textColor = .tertiaryLabelColor
        placeholder.alignment = .center
        addSubview(placeholder)
        divider.dragged = { [weak self] x in
            guard let self else { return }
            // The divider is the left edge: dragging left widens the panel.
            self.resized(self.bounds.width - x)
        }
        addSubview(divider)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    /// The editor's background, with a light or dark appearance to match.
    package var canvas: CGColor? {
        didSet {
            background.layer?.backgroundColor = canvas
            guard let canvas, let color = NSColor(cgColor: canvas)?.usingColorSpace(.sRGB) else { return }
            let light = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
            let appearance = NSAppearance(named: light > 0.5 ? .aqua : .darkAqua)
            if self.appearance != appearance {
                self.appearance = appearance
                // Semantic colours are resolved when drawn, but text blocks keep theirs.
                rerender()
            }
        }
    }

    package override func layout() {
        super.layout()
        background.frame = bounds
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 30)
        closeButton.frame = CGRect(x: bounds.width - 28, y: 6, width: 18, height: 18)
        title.frame = CGRect(x: 14, y: 8, width: max(0, bounds.width - 50), height: 16)
        scroll.frame = CGRect(x: 0, y: 30, width: bounds.width, height: max(0, bounds.height - 30))
        web?.frame = scroll.frame
        placeholder.frame = CGRect(x: 10, y: bounds.height / 2 - 10, width: max(0, bounds.width - 20), height: 20)
        divider.frame = CGRect(x: 0, y: 0, width: 5, height: bounds.height)
        if text.frame.width != scroll.contentSize.width {
            text.frame.size.width = scroll.contentSize.width
            text.sizeToFit()
        }
        // Images are sized to the panel.
        if abs(scroll.contentSize.width - renderedWidth) > 24 { rerender() }
    }

    /// Takes a snapshot from Neovim: new text renders; a new view scrolls.
    package func show(_ snapshot: MarkdownSnapshot) {
        var changed = false
        if let source = snapshot.text, snapshot.html {
            buffer = snapshot.buffer
            path = snapshot.name
            showPage(source)
            return
        } else if snapshot.html {
            return
        }
        if let source = snapshot.text {
            if let web, !web.isHidden {
                web.isHidden = true
                scroll.isHidden = false
            }
            document = MarkdownDocument(source)
            buffer = snapshot.buffer
            path = snapshot.name
            truncated = snapshot.truncated
            changed = true
            rerender()
        } else if snapshot.buffer != buffer {
            // The preview missed this buffer's text; the next change brings it.
            return
        }
        if changed || snapshot.top != top {
            top = snapshot.top
            follow(animated: !changed)
        }
    }

    private func rerender() {
        guard let document else {
            text.textStorage?.setAttributedString(NSAttributedString())
            placeholder.isHidden = false
            title.stringValue = "Preview"
            return
        }
        placeholder.isHidden = true
        let name = path.isEmpty ? "Untitled" : (path as NSString).lastPathComponent
        title.stringValue = "Preview · \(name)"
        let base =
            path.isEmpty ? nil : URL(fileURLWithPath: (path as NSString).deletingLastPathComponent, isDirectory: true)
        renderedWidth = scroll.contentSize.width
        let width = max(120, renderedWidth - 2 * text.textContainerInset.width)
        let output = MarkdownRenderer.render(document, base: base, width: width, truncated: truncated)
        starts = output.starts
        // Keep the reader's place while the text is replaced.
        let origin = scroll.contentView.bounds.origin
        text.textStorage?.setAttributedString(output.text)
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Brings the block at the editor's first visible line to the top.
    private func follow(animated: Bool) {
        guard let document, let index = document.block(at: top), index < starts.count,
            let layout = text.layoutManager, let container = text.textContainer
        else { return }
        layout.ensureLayout(for: container)
        text.sizeToFit()
        let glyph = layout.glyphIndexForCharacter(at: min(starts[index], max(0, text.string.utf16.count - 1)))
        let rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let limit = max(0, text.frame.height - scroll.contentSize.height)
        let y = min(limit, max(0, index == 0 ? 0 : rect.minY + text.textContainerInset.height - 6))
        let target = CGPoint(x: 0, y: y)
        guard abs(scroll.contentView.bounds.origin.y - y) > 1 else { return }
        if animated, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                context.allowsImplicitAnimation = true
                scroll.contentView.animator().setBoundsOrigin(target)
            }
        } else {
            scroll.contentView.scroll(to: target)
        }
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Shows an HTML buffer, keeping the reader's place across edits.
    private func showPage(_ source: String) {
        let web = self.web ?? makeWeb()
        scroll.isHidden = true
        placeholder.isHidden = true
        web.isHidden = false
        let name = path.isEmpty ? "Untitled" : (path as NSString).lastPathComponent
        title.stringValue = "Preview · \(name)"
        page = path.isEmpty ? nil : URL(fileURLWithPath: path)
        web.evaluateJavaScript("window.scrollY") { [weak self, weak web] value, _ in
            MainActor.assumeIsolated {
                if let y = value as? Double { self?.pageScroll = y }
                web?.loadHTMLString(source, baseURL: self?.page)
            }
        }
    }

    private func makeWeb() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // A preview never runs the page's own scripts.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: scroll.frame, configuration: configuration)
        web.navigationDelegate = self
        web.setAccessibilityLabel("HTML Preview")
        addSubview(web, positioned: .below, relativeTo: divider)
        self.web = web
        return web
    }

    package func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let policy = Self.policy(
            for: action.navigationType, url: action.request.url, page: page,
            main: action.targetFrame?.isMainFrame ?? false)
        decisionHandler(policy)
        if policy == .cancel, action.navigationType == .linkActivated, let url = action.request.url { openLink(url) }
    }

    /// The preview loads its own page and anchors within it. Links leave
    /// through `openLink`; forms and page-driven navigation are refused.
    package static func policy(
        for type: WKNavigationType, url: URL?, page: URL?, main: Bool
    ) -> WKNavigationActionPolicy {
        switch type {
        case .other where !main: return .allow
        case .other: return url == page || url?.absoluteString == "about:blank" || page == nil ? .allow : .cancel
        case .linkActivated:
            guard let url, url.fragment != nil, let page else { return .cancel }
            var bare = URLComponents(url: url, resolvingAgainstBaseURL: false)
            bare?.fragment = nil
            return bare?.url == page ? .allow : .cancel
        default: return .cancel
        }
    }

    package func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if pageScroll > 0 { webView.evaluateJavaScript("window.scrollTo(0, \(pageScroll))") }
    }

    /// Whether an HTML page is showing, for tests.
    package var showsPage: Bool { web.map { !$0.isHidden } ?? false }
    package var pageTitle: String? { web?.title }

    package func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let url: URL? = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
        guard let url else { return true }
        // A heading in this document: scroll the preview to it.
        if let fragment = url.fragment, !fragment.isEmpty,
            url.scheme == nil || (url.isFileURL && (url.path == path || url.path.hasSuffix("/") || url.path.isEmpty)),
            let document,
            let index = document.blocks.firstIndex(where: {
                if case .heading = $0.kind { return Self.slug($0.text) == fragment.lowercased() }
                return false
            })
        {
            top = document.blocks[index].line
            follow(animated: true)
            return true
        }
        openLink(url)
        return true
    }

    /// GitHub's heading anchors: lower case, spaces to hyphens, punctuation dropped.
    package static func slug(_ heading: String) -> String {
        let plain = heading.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" || $0 == "_" }
        return plain.replacingOccurrences(of: " ", with: "-")
    }

    /// How far the preview is scrolled, and its title, for tests.
    package var scrollOffset: CGFloat { scroll.contentView.bounds.origin.y }
    package var heading: String { title.stringValue }
    package var renderedText: NSAttributedString { text.attributedString() }

    @objc private func closeClicked() { close() }
}

/// The preview's left edge, dragged to resize it.
@MainActor
final class PreviewDivider: NSView {
    var dragged: (CGFloat) -> Void = { _ in }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        CGRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let panel = superview else { return }
        dragged(panel.convert(event.locationInWindow, from: nil).x)
    }
}
