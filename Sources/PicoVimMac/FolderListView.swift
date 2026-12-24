import AppKit
import PicoVimCore
import UniformTypeIdentifiers

/// A folder Oil shows, as native rows over Oil's own lines, whose text the
/// grid leaves undrawn. The keyboard stays with Neovim: this view only shows
/// its cursor as the selected row. A click moves there; a double-click opens.
@MainActor
final class FolderListView: NSView {
    /// The entry's buffer line, and whether to open it.
    var choose: (_ line: Int, _ open: Bool) -> Void = { _, _ in }
    private(set) var state: FolderWindow?
    /// Each grid row's frame in this view, and the cells floats cover.
    private var rows: [CGRect] = []
    private var covered: [CGRect] = []
    private var focused = false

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
        self.state = state
        self.rows = rows
        self.covered = covered
        self.focused = focused
        let name = (state.path as NSString).lastPathComponent
        // Hidden under a float, which would otherwise show the label over it.
        let message =
            state.loading ? "Loading “\(name)”…" : state.entries.isEmpty ? "Empty folder" : ""
        label.stringValue = message
        label.isHidden = message.isEmpty || !covered.isEmpty
        spinner.isHidden = !state.loading || !covered.isEmpty
        if state.loading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        setAccessibilityLabel("Folder \(name)")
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
    /// permission.
    private static func icon(_ entry: FolderWindow.Entry) -> NSImage {
        let folder = entry.type == "directory"
        let key = folder ? "/" : (entry.name as NSString).pathExtension.lowercased()
        if let known = icons[key] { return known }
        let type: UTType = folder ? .folder : key.isEmpty ? .data : UTType(filenameExtension: key) ?? .data
        let image = NSWorkspace.shared.icon(for: type)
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
        let columns = widths(state, font: detailFont)
        let side = min(height - 1, size + 5)
        for (index, entry) in state.entries.enumerated() where rows.indices.contains(index) {
            let rect = rows[index]
            let chosen = state.current && state.top + index == state.cursor
            let bright = chosen && focused
            if chosen {
                (bright ? NSColor.selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor)
                    .setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 2, dy: 0), xRadius: 4, yRadius: 4).fill()
            }
            let quiet = entry.name.hasPrefix(".")
            Self.icon(entry).draw(
                in: CGRect(x: rect.minX + 8, y: rect.midY - side / 2, width: side, height: side), from: .zero,
                operation: .sourceOver, fraction: quiet ? 0.55 : 1, respectFlipped: true, hints: nil)

            let secondary: NSColor = bright ? .alternateSelectedControlTextColor : .secondaryLabelColor
            var right = rect.maxX - 10
            for (column, width) in columns.enumerated().reversed() where width > 0 {
                right -= width
                text(
                    entry.columns.indices.contains(column) ? entry.columns[column] : "", font: detailFont,
                    color: secondary, in: CGRect(x: right, y: rect.minY, width: width, height: rect.height))
                right -= Self.gap
            }
            let left = rect.minX + 8 + side + 6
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

    override func mouseDown(with event: NSEvent) {
        guard let line = line(at: convert(event.locationInWindow, from: nil)) else { return }
        if event.clickCount < 3 { choose(line, event.clickCount == 2) }
    }
}
