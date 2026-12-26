import AppKit
import PicoVimCore
import UniformTypeIdentifiers

/// A folder in Oil, a file tree or fugitive's blame, as native rows over the
/// plugin's own lines, whose text the grid leaves undrawn. The keyboard stays with Neovim: this view only shows
/// its cursor as the selected row. A click moves there; a double-click, or a
/// click on a folder's triangle, opens.
@MainActor
final class FolderListView: NSView, WindowContentView {
    /// The entry's buffer line, and whether to open it.
    var choose: (_ line: Int, _ open: Bool) -> Void = { _, _ in }
    private(set) var state: FolderWindow?
    /// Each grid row's frame in this view, and the cells floats cover.
    private var rows: [CGRect] = []
    private var covered: [CGRect] = []
    private var focused = false
    /// Measured once for the entries that show.
    private var columnWidths: [CGFloat]?

    private let spinner = NSProgressIndicator()
    private let label = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        addSubview(spinner)
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ state: FolderWindow, rows: [CGRect], covered: [CGRect], focused: Bool) {
        guard state != self.state || rows != self.rows || covered != self.covered || focused != self.focused else {
            return
        }
        let before = self.state
        let same =
            before?.moved(to: state.cursor) == state && before?.loading == false && rows == self.rows
            && covered == self.covered && focused == self.focused
        if before?.entries != state.entries || rows != self.rows { columnWidths = nil }
        self.state = state
        self.rows = rows
        self.covered = covered
        self.focused = focused
        if same, let before {
            // Only the cursor moved: its old and new rows.
            for line in [before.cursor, state.cursor] where rows.indices.contains(line - state.top) {
                setNeedsDisplay(rows[line - state.top])
            }
            setAccessibilityValue(selected?.name)
            return
        }
        let name = (state.path as NSString).lastPathComponent
        // Hidden under a float, which would otherwise show the label over it.
        let message =
            state.loading ? "Loading “\(name)”…" : state.entries.isEmpty ? "Empty folder" : ""
        label.stringValue = message
        label.isHidden = message.isEmpty || !covered.isEmpty
        spinner.isHidden = !state.loading || !covered.isEmpty
        if state.loading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        setAccessibilityLabel(
            state.entries.first?.type == "commit"
                ? "Blame" : state.entries.contains { $0.expanded != nil } ? "File tree" : "Folder \(name)")
        setAccessibilityValue(message.isEmpty ? selected?.name : message)
        needsLayout = true
        needsDisplay = true
    }

    private var selected: FolderWindow.Entry? {
        guard let state, state.entries.indices.contains(state.cursor - state.top) else { return nil }
        return state.entries[state.cursor - state.top]
    }

    /// What the loading or empty message says, for tests.
    var message: String? { label.isHidden ? nil : label.stringValue }
    var isSpinning: Bool { !spinner.isHidden }

    override func layout() {
        super.layout()
        let size = label.intrinsicContentSize
        let gap: CGFloat = spinner.isHidden ? 0 : 24
        // A label cut to its exact width may still shorten its text.
        let width = min(size.width.rounded(.up) + 4, max(0, bounds.width - gap - 16))
        let left = ((bounds.width - width - gap) / 2).rounded()
        let middle = (bounds.height / 2).rounded()
        spinner.frame = CGRect(x: left, y: middle - 8, width: 16, height: 16)
        label.frame = CGRect(x: left + gap, y: middle - size.height / 2, width: width, height: size.height)
    }

    // MARK: Drawing

    private static var icons: [String: NSImage] = [:]

    /// By type alone: looking at the file itself could be slow, or ask for
    /// permission. Kept at the size it is drawn: scaling one down for every
    /// row was most of the cost of a list.
    private static func icon(_ entry: FolderWindow.Entry, side: CGFloat, scale: CGFloat) -> NSImage {
        let folder = entry.type == "directory" || entry.type == "up"
        let suffix = folder ? "/" : (entry.name as NSString).pathExtension.lowercased()
        let key = "\(suffix) \(side) \(scale)"
        if let known = icons[key] { return known }
        let type: UTType =
            folder ? .folder : suffix.isEmpty ? .data : UTType(filenameExtension: suffix) ?? .data
        var image = NSWorkspace.shared.icon(for: type)
        var pixels = CGRect(x: 0, y: 0, width: side * scale, height: side * scale)
        if let whole = image.cgImage(forProposedRect: &pixels, context: nil, hints: nil),
            let context = CGContext(
                data: nil, width: Int(pixels.width.rounded(.up)), height: Int(pixels.height.rounded(.up)),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        {
            context.interpolationQuality = .high
            context.draw(whole, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
            if let small = context.makeImage() {
                image = NSImage(cgImage: small, size: CGSize(width: side, height: side))
            }
        }
        icons[key] = image
        return image
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let state, !state.loading, let height = rows.first?.height else { return }
        if !covered.isEmpty {
            // Cells under a float belong to it.
            let path = NSBezierPath(rect: bounds)
            for rect in covered { path.appendRect(rect.intersection(bounds)) }
            path.windingRule = .evenOdd
            path.addClip()
        }
        let size = min(max(9, (height * 0.72).rounded()), 18)
        let nameFont = NSFont.systemFont(ofSize: size)
        let detailFont = NSFont.monospacedDigitSystemFont(ofSize: max(9, size - 1), weight: .regular)
        let columns = columnWidths ?? widths(state, font: detailFont)
        columnWidths = columns
        let side = min(height - 1, size + 5)
        let scale = window?.backingScaleFactor ?? 2
        let tree = state.entries.contains { $0.expanded != nil || $0.type == "root" }
        for (index, entry) in state.entries.enumerated() where rows.indices.contains(index) {
            let rect = rows[index]
            guard needsToDraw(rect) else { continue }
            let chosen = state.current && state.top + index == state.cursor
            let bright = chosen && focused
            if chosen {
                (bright ? NSColor.selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor)
                    .setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 2, dy: 0), xRadius: 4, yRadius: 4).fill()
            }
            let secondary: NSColor = bright ? .alternateSelectedControlTextColor : .secondaryLabelColor
            if entry.type == "commit" {
                drawCommit(entry, in: rect, chosen: chosen, font: nameFont, detail: detailFont, color: secondary)
                continue
            }
            if entry.type == "root" || entry.type == "text" {
                let font = entry.type == "root" ? NSFont.systemFont(ofSize: size, weight: .semibold) : detailFont
                text(entry.name, font: font, color: secondary, in: rect.insetBy(dx: 10, dy: 0))
                continue
            }
            let quiet = entry.name.hasPrefix(".") && entry.type != "up"
            let start = rect.minX + 8 + (tree ? CGFloat(entry.depth) * Self.indent + Self.indent : 0)
            if let expanded = entry.expanded {
                let name = expanded ? "chevron.down" : "chevron.right"
                let configuration = NSImage.SymbolConfiguration(pointSize: size * 0.62, weight: .semibold)
                    .applying(.init(paletteColors: [secondary]))
                if let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                    .withSymbolConfiguration(configuration)
                {
                    image.draw(
                        in: CGRect(
                            x: start - Self.indent / 2 - image.size.width / 2, y: rect.midY - image.size.height / 2,
                            width: image.size.width, height: image.size.height), from: .zero, operation: .sourceOver,
                        fraction: 1, respectFlipped: true, hints: nil)
                }
            }
            Self.icon(entry, side: side, scale: scale).draw(
                in: CGRect(x: start, y: rect.midY - side / 2, width: side, height: side), from: .zero,
                operation: .sourceOver, fraction: quiet ? 0.55 : 1, respectFlipped: true, hints: nil)

            var right = rect.maxX - 10
            for (column, width) in columns.enumerated().reversed() where width > 0 {
                right -= width
                text(
                    entry.columns.indices.contains(column) ? entry.columns[column] : "", font: detailFont,
                    color: secondary, in: CGRect(x: right, y: rect.minY, width: width, height: rect.height))
                right -= Self.gap
            }
            if !entry.badge.isEmpty {
                let wide = ceil((entry.badge as NSString).size(withAttributes: [.font: detailFont]).width)
                right -= max(14, wide)
                let color = bright ? .alternateSelectedControlTextColor : Self.badgeColor(entry.badge)
                text(
                    entry.badge, font: detailFont, color: color,
                    in: CGRect(x: right, y: rect.minY, width: max(14, wide) + 2, height: rect.height))
                right -= 4
            }
            let left = start + side + 6
            let area = CGRect(x: left, y: rect.minY, width: max(0, right - left), height: rect.height)
            let primary: NSColor =
                bright ? .alternateSelectedControlTextColor : quiet ? .secondaryLabelColor : .labelColor
            let used = text(entry.name, font: nameFont, color: primary, in: area)
            if !entry.target.isEmpty {
                let rest = CGRect(
                    x: area.minX + used + 8, y: area.minY, width: max(0, area.width - used - 8), height: area.height)
                text("→ " + entry.target, font: detailFont, color: secondary, in: rest)
            }
        }
    }

    private static let gap: CGFloat = 18
    /// One level of a tree, which its triangles sit in.
    private static let indent: CGFloat = 14

    private static func badgeColor(_ badge: String) -> NSColor {
        if badge.hasPrefix("✓") { return .systemGreen }
        return switch badge {
        case "A", "U", "C": .systemGreen
        case "D", "!": .systemRed
        case "M", "R", "T": .systemOrange
        default: .secondaryLabelColor
        }
    }

    /// Blame's commit: its colour, who and when; lines of the same commit
    /// below the first show only the colour.
    private func drawCommit(
        _ entry: FolderWindow.Entry, in rect: CGRect, chosen: Bool, font: NSFont, detail: NSFont, color: NSColor
    ) {
        let uncommitted = entry.target.allSatisfy { $0 == "0" }
        let hue = CGFloat((Int(entry.target.prefix(6), radix: 16) ?? 0) % 360) / 360
        (uncommitted ? NSColor.tertiaryLabelColor : NSColor(hue: hue, saturation: 0.55, brightness: 0.85, alpha: 1))
            .setFill()
        NSRect(x: rect.minX + 4, y: rect.minY, width: 3, height: rect.height).fill()
        guard !entry.repeated || chosen else { return }
        let day = entry.columns.first ?? ""
        func measure(_ text: String) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: detail]).width.rounded(.up)
        }
        // The commit and time too, where they leave the author most of a name.
        let whole = ([String(entry.target.prefix(7))] + entry.columns).filter { !$0.isEmpty }.joined(separator: "  ")
        let when = measure(whole) + 110 < rect.width ? whole : day
        let width = measure(when)
        var right = rect.maxX - 10
        if !uncommitted, width + 60 < rect.width {
            right -= width
            text(
                when, font: detail, color: color,
                in: CGRect(x: right, y: rect.minY, width: width + 1, height: rect.height))
            right -= 8
        }
        let left = rect.minX + 14
        text(
            uncommitted ? "Not committed" : entry.name, font: font, color: color,
            in: CGRect(x: left, y: rect.minY, width: max(0, right - left), height: rect.height))
    }

    /// Each column's width, or 0 for those a narrow window has no room for;
    /// the last ones stay.
    private func widths(_ state: FolderWindow, font: NSFont) -> [CGFloat] {
        let count = state.entries.map(\.columns.count).max() ?? 0
        var result = [CGFloat](repeating: 0, count: count)
        for entry in state.entries {
            for (index, value) in entry.columns.enumerated() {
                result[index] = max(result[index], (value as NSString).size(withAttributes: [.font: font]).width)
            }
        }
        result = result.map { $0.rounded(.up) }
        // Names keep at least half of the window.
        for index in result.indices
        where result.reduce(0, { $1 > 0 ? $0 + $1 + Self.gap : $0 }) > bounds.width / 2 { result[index] = 0 }
        return result
    }

    @discardableResult
    private func text(_ value: String, font: NSFont, color: NSColor, in rect: CGRect) -> CGFloat {
        guard !value.isEmpty, rect.width > 4 else { return 0 }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let string = NSAttributedString(
            string: value, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        let size = string.size()
        string.draw(
            in: CGRect(x: rect.minX, y: rect.midY - size.height / 2, width: rect.width, height: size.height))
        return min(size.width, rect.width)
    }

    // MARK: Mouse

    private func line(at point: CGPoint) -> Int? {
        guard let state, !state.loading, !covered.contains(where: { $0.contains(point) }),
            let index = rows.firstIndex(where: { $0.contains(point) }), state.entries.indices.contains(index)
        else { return nil }
        return state.top + index
    }

    /// Only entries take clicks; the rest of the window is Neovim's.
    override func hitTest(_ point: NSPoint) -> NSView? {
        line(at: convert(point, from: superview)) == nil ? nil : self
    }

    private func onTriangle(_ location: CGPoint, line: Int) -> Bool {
        guard let state, let rect = rows.dropFirst(line - state.top).first else { return false }
        let entry = state.entries[line - state.top]
        let left = rect.minX + 8 + CGFloat(entry.depth) * Self.indent
        return entry.expanded != nil && (left..<(left + Self.indent)).contains(convert(location, from: nil).x)
    }

    override func mouseDown(with event: NSEvent) {
        guard let line = line(at: convert(event.locationInWindow, from: nil)) else { return }
        guard event.clickCount < 3 else { return }
        choose(line, event.clickCount == 2 || event.clickCount == 1 && onTriangle(event.locationInWindow, line: line))
    }
}
