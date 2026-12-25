import AppKit
import PicoVimCore
import PicoVimMac
import PicoVimPresentation

/// A completion menu beside the text being typed, with the selected item's
/// documentation next to it. Neovim or nvim-cmp keeps the keyboard, the
/// matching and the selection; a click accepts an item.
@MainActor
final class CompletionView: NSView {
    var choose: (Int) -> Void = { _ in }
    /// Rows to scroll by, from the wheel.
    var scrolled: (Int) -> Void = { _ in }

    let documentation = CompletionDocumentation()
    private let background = popoverBackground()
    private let canvas = Canvas()
    private(set) var shown: CompletionMenu?
    private var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private var hovered: Int?
    private var wheel: CGFloat = 0
    /// Kept while the menu is open, so it does not jump as its height changes.
    private var above: Bool?
    private static let inset: CGFloat = 5
    /// From the left edge to the label, past the kind's icon.
    private static let textLeft: CGFloat = 30

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        shadowed(self)
        background.layer?.cornerRadius = 8
        addSubview(background)
        canvas.draws = { [weak self] in self?.drawItems() }
        addSubview(canvas)
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel("Completions")
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self
            ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ menu: CompletionMenu, font: NSFont) {
        if menu.row != shown?.row { above = nil }
        shown = menu
        self.font = font
        setAccessibilityValue(menu.selected.flatMap { item($0)?.label })
        canvas.needsDisplay = true
    }

    private func item(_ index: Int) -> CompletionMenu.Item? {
        guard let menu = shown, menu.items.indices.contains(index - menu.first) else { return nil }
        return menu.items[index - menu.first]
    }

    private var detailFont: NSFont { .systemFont(ofSize: max(10, font.pointSize - 2)) }
    private var rowHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) + 5 }

    private func width(_ text: String, _ font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// Below `anchor`, the text being completed, or above it where there is
    /// more room; the documentation goes beside the menu.
    func place(at anchor: CGRect, in bounds: CGRect) {
        guard let menu = shown else { return }
        let label = menu.items.map { width($0.label, font) }.max() ?? 0
        let detail = menu.items.map { width($0.detail, detailFont) }.max() ?? 0
        let wanted = Self.textLeft + min(label, 460) + (detail > 0 ? 18 + min(detail, 200) : 0) + 14
        let size = CGSize(
            width: min(max(140, wanted), max(0, bounds.width - 16)),
            height: CGFloat(menu.items.count) * rowHeight + Self.inset * 2)
        let below = bounds.maxY - 8 - anchor.maxY
        let over = anchor.minY - bounds.minY - 8
        let above = self.above ?? (size.height > below && over > below)
        self.above = above
        let left = max(bounds.minX + 8, min(anchor.minX - Self.textLeft, bounds.maxX - 8 - size.width))
        frame = CGRect(
            x: left, y: above ? anchor.minY - 4 - size.height : anchor.maxY + 4, width: size.width, height: size.height)
        background.frame = self.bounds
        canvas.frame = self.bounds
        canvas.needsDisplay = true
        let right = bounds.maxX - 8 - frame.maxX - 6
        let leading = frame.minX - bounds.minX - 8 - 6
        let room = max(right, leading)
        documentation.fits = room >= 200
        guard documentation.fits else { return }
        let limit = max(80, min(320, above ? frame.maxY - bounds.minY - 8 : bounds.maxY - 8 - frame.minY))
        let panel = documentation.size(width: min(420, room), height: limit)
        documentation.frame = CGRect(
            x: right >= min(leading, 420) ? frame.maxX + 6 : frame.minX - 6 - panel.width,
            y: above ? frame.maxY - panel.height : frame.minY, width: panel.width, height: panel.height)
    }

    private func rect(_ row: Int) -> CGRect {
        CGRect(
            x: Self.inset, y: Self.inset + CGFloat(row) * rowHeight, width: bounds.width - Self.inset * 2,
            height: rowHeight)
    }

    private func drawItems() {
        guard let menu = shown else { return }
        let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        for (row, item) in menu.items.enumerated() {
            let rect = rect(row)
            let selected = menu.first + row == menu.selected
            if selected || row == hovered {
                (selected ? NSColor.selectedContentBackgroundColor : NSColor.labelColor.withAlphaComponent(0.08))
                    .setFill()
                NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
            }
            let primary: NSColor = selected ? .alternateSelectedControlTextColor : .labelColor
            let secondary: NSColor =
                selected ? .alternateSelectedControlTextColor.withAlphaComponent(0.8) : .secondaryLabelColor
            drawIcon(item.kind, in: rect, color: selected ? primary : nil)
            var right = rect.maxX - 8
            if !item.detail.isEmpty {
                let detail = NSAttributedString(
                    string: item.detail, attributes: [.font: detailFont, .foregroundColor: secondary])
                let size = detail.size()
                let used = min(ceil(size.width), 200)
                right -= used
                detail.draw(
                    with: CGRect(x: right, y: rect.midY - size.height / 2, width: used, height: size.height),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                right -= 12
            }
            let text = Self.label(
                item, font: font, bold: bold, color: primary, accent: selected ? primary : .controlAccentColor)
            let height = ceil(text.size().height)
            text.draw(
                with: CGRect(
                    x: Self.textLeft, y: rect.midY - height / 2, width: max(0, right - Self.textLeft), height: height),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        if menu.total > menu.items.count {
            let track = bounds.height - Self.inset * 2
            let height = max(16, track * CGFloat(menu.items.count) / CGFloat(menu.total))
            let top = (track - height) * CGFloat(menu.first) / CGFloat(menu.total - menu.items.count)
            NSColor.tertiaryLabelColor.setFill()
            NSBezierPath(
                roundedRect: CGRect(x: bounds.maxX - 5, y: Self.inset + top, width: 3, height: height), xRadius: 1.5,
                yRadius: 1.5
            ).fill()
        }
    }

    static func label(
        _ item: CompletionMenu.Item, font: NSFont, bold: NSFont, color: NSColor, accent: NSColor
    ) -> NSAttributedString {
        let text = NSMutableAttributedString(string: item.label, attributes: [.font: font, .foregroundColor: color])
        if item.deprecated {
            text.addAttribute(
                .strikethroughStyle, value: NSUnderlineStyle.single.rawValue,
                range: NSRange(location: 0, length: text.length))
        }
        let bytes = item.label.utf8
        for match in item.matches where match.upperBound <= bytes.count {
            let start = bytes.index(bytes.startIndex, offsetBy: match.lowerBound)
            let end = bytes.index(bytes.startIndex, offsetBy: match.upperBound)
            guard let from = start.samePosition(in: item.label), let to = end.samePosition(in: item.label) else {
                continue
            }
            text.addAttributes(
                [.font: bold, .foregroundColor: accent],
                range: NSRange(from..<to, in: item.label))
        }
        return text
    }

    private func drawIcon(_ kind: Int, in rect: CGRect, color: NSColor?) {
        guard let image = Self.image(kind, color: color) else { return }
        image.draw(
            in: CGRect(
                x: rect.minX + 11 - image.size.width / 2, y: rect.midY - image.size.height / 2,
                width: image.size.width, height: image.size.height), from: .zero, operation: .sourceOver, fraction: 1,
            respectFlipped: true, hints: nil)
    }

    /// Made once per kind; a symbol takes longer to make than to draw.
    private static var images: [String: NSImage] = [:]
    private static func image(_ kind: Int, color: NSColor?) -> NSImage? {
        let key = "\(kind)\(color == nil ? "" : " selected")"
        if let image = images[key] { return image }
        let style = icon(kind)
        let image = NSImage(systemSymbolName: style.name, accessibilityDescription: nil)?
            .withSymbolConfiguration(
                .init(pointSize: 12, weight: .medium).applying(.init(paletteColors: [color ?? style.color])))
        images[key] = image
        return image
    }

    /// An SF Symbol and colour for each of LSP's `CompletionItemKind`s.
    static func icon(_ kind: Int) -> (name: String, color: NSColor) {
        switch kind {
        case 2, 3, 4: ("function", .systemPurple)  // callables
        case 5, 10: ("p.square", .systemBlue)
        case 6: ("v.square", .systemBlue)
        case 7: ("c.square", .systemOrange)
        case 8: ("i.square", .systemOrange)
        case 22: ("s.square", .systemOrange)
        case 13, 20: ("e.square", .systemOrange)
        case 25: ("t.square", .systemOrange)
        case 9: ("shippingbox", .systemBrown)
        case 11, 12, 21: ("number", .systemTeal)
        case 14: ("k.square", .systemPink)
        case 15: ("curlybraces", .systemGreen)  // snippets
        case 16: ("paintpalette", .systemPink)
        case 17: ("doc", .secondaryLabelColor)
        case 18: ("arrow.turn.down.right", .secondaryLabelColor)
        case 19: ("folder", .systemBlue)
        case 23: ("bolt", .systemYellow)
        case 24: ("plus.forwardslash.minus", .systemGray)
        default: ("textformat", .secondaryLabelColor)
        }
    }

    private func row(at event: NSEvent) -> Int? {
        guard let menu = shown else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        return menu.items.indices.first { rect($0).contains(point) }
    }

    override func mouseMoved(with event: NSEvent) {
        let row = row(at: event)
        if row != hovered {
            hovered = row
            canvas.needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hovered = nil
        canvas.needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if let row = row(at: event), let menu = shown { choose(menu.first + row) }
    }

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began { wheel = 0 }
        wheel -= event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 / rowHeight : 1)
        let rows = Int(wheel)
        guard rows != 0 else { return }
        wheel -= CGFloat(rows)
        scrolled(rows)
    }

    private final class Canvas: NSView {
        var draws: () -> Void = {}
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) { draws() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// The selected completion's documentation, rendered from Markdown.
@MainActor
final class CompletionDocumentation: NSView {
    private let background = popoverBackground()
    private let scroll = NSScrollView()
    /// TextKit 1, as `layoutManager` measures it.
    private let text = NSTextView(usingTextLayoutManager: false)
    private(set) var markdown = ""
    var fits = true { didSet { isHidden = !fits || markdown.isEmpty } }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        shadowed(self)
        background.layer?.cornerRadius = 8
        addSubview(background)
        text.isEditable = false
        text.isSelectable = false  // so a click leaves the keyboard with the editor
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 6, height: 8)
        text.isVerticallyResizable = true
        text.maxSize = NSSize(width: 1e7, height: 1e7)
        text.textContainer?.widthTracksTextView = false
        fit(420)
        scroll.documentView = text
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        addSubview(scroll)
        text.setAccessibilityLabel("Documentation")
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ markdown: String) {
        guard markdown != self.markdown else { return }
        self.markdown = markdown
        isHidden = markdown.isEmpty || !fits
        guard !markdown.isEmpty else { return }
        text.textStorage?.setAttributedString(
            MarkdownRenderer.render(MarkdownDocument(markdown), base: nil, width: 380, truncated: false).text)
        text.scroll(.zero)
    }

    /// The size its text needs, up to a limit.
    func size(width: CGFloat, height: CGFloat) -> CGSize {
        guard let container = text.textContainer, let layout = text.layoutManager, let content = text.textStorage
        else { return .zero }
        // As wide as its longest line, with room for a code block's padding.
        let unlimited = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let longest = content.boundingRect(with: unlimited, options: [.usesLineFragmentOrigin]).width
        let wide = min(width, max(200, ceil(longest) + 48))
        fit(wide)
        layout.ensureLayout(for: container)
        return CGSize(width: wide, height: min(height, ceil(layout.usedRect(for: container).height) + 18))
    }

    private func fit(_ width: CGFloat) {
        text.frame.size.width = width
        text.textContainer?.size = CGSize(
            width: max(1, width - text.textContainerInset.width * 2), height: 1e7)
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        scroll.frame = bounds.insetBy(dx: 1, dy: 1)
        if bounds.width > 0 { fit(bounds.width - 2) }
    }

    func scroll(lines: Int) {
        let clip = scroll.contentView
        let step = CGFloat(lines) * 17
        let limit = max(0, text.frame.height - clip.bounds.height)
        clip.scroll(to: CGPoint(x: 0, y: min(max(0, clip.bounds.minY + step), limit)))
        scroll.reflectScrolledClipView(clip)
    }
}
