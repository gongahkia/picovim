import AppKit
import PicoVimCore

/// One line of an inline diff: its number, a coloured edge, a tint and its
/// text. A removed line that stands again below keeps only its edge and its
/// old indentation red; the added copy is paler than new code.
@MainActor
package final class DiffLineView: NSTableCellView {
    package static let identifier = NSUserInterfaceItemIdentifier("DiffLine")
    package static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private static let lineHeight: CGFloat = 17
    private static let edge: CGFloat = 52
    private static let textStart: CGFloat = 62
    private static let tab = 4
    private static let advance = ("0" as NSString).size(withAttributes: [.font: font]).width

    private var line = FileDiff.Line(kind: .context, text: "")
    private var shown = NSAttributedString()
    override package var isFlipped: Bool { true }

    package init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    package static func height(_ line: FileDiff.Line, width: CGFloat) -> CGFloat {
        let room = max(80, width - textStart - 8)
        let text = text(line)
        guard text.string.utf8.allSatisfy({ $0 < 128 }) else {
            let size = text.boundingRect(with: CGSize(width: room, height: 10_000), options: .usesLineFragmentOrigin)
            return max(1, (size.height / lineHeight).rounded(.up)) * lineHeight
        }
        let columns = max(1, Int(room / advance))
        return CGFloat(max(1, (text.length + columns - 1) / columns)) * lineHeight
    }

    package func show(_ line: FileDiff.Line) {
        self.line = line
        shown = Self.text(line)
        let what =
            switch (line.kind, line.repeated != nil) {
            case (.context, _): "\(line.new)"
            case (.removed, false): "Removed"
            case (.removed, true): "Moved from here"
            case (.added, false): "Added, \(line.new)"
            case (.added, true): "Moved here, \(line.new)"
            }
        setAccessibilityLabel("\(what): \(line.text)")
        needsDisplay = true
    }

    private static func color(_ rgb: Int) -> NSColor {
        NSColor(
            srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    private static func text(_ line: FileDiff.Line) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byCharWrapping
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        // An unreadably long line is cut; opening the file shows it all.
        let bytes = Array(line.text.utf8.prefix(4000))
        let result = NSMutableAttributedString()
        func add(_ range: Range<Int>, _ color: NSColor) {
            guard !range.isEmpty else { return }
            result.append(
                NSAttributedString(
                    string: String(decoding: bytes[range], as: UTF8.self),
                    attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style]))
        }
        var place = 0
        for span in line.colors where span.start >= place && span.end <= bytes.count {
            add(place..<span.start, .labelColor)
            add(span.start..<span.end, color(span.color))
            place = span.end
        }
        add(place..<bytes.count, .labelColor)
        // Tabs last, so the colours' byte offsets hold.
        var column = 0
        var index = 0
        while index < result.length {
            if (result.string as NSString).character(at: index) == 9 {
                let width = tab - column % tab
                result.replaceCharacters(
                    in: NSRange(location: index, length: 1), with: String(repeating: " ", count: width))
                (column, index) = (column + width, index + width)
            } else {
                (column, index) = (column + 1, index + 1)
            }
        }
        if line.noNewline {
            result.append(
                NSAttributedString(
                    string: "  no newline at end",
                    attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor, .paragraphStyle: style]))
        }
        return result
    }

    override package func draw(_ dirtyRect: NSRect) {
        let body = CGRect(x: Self.edge, y: 0, width: bounds.width - Self.edge, height: bounds.height)
        if line.kind != .context {
            let color: NSColor = line.kind == .removed ? .systemRed : .systemGreen
            let strong = color.withAlphaComponent(0.15)
            switch (line.kind, line.repeated) {
            case (.removed, let indent?):
                var width = 0
                for character in line.text.prefix(indent) {
                    width += character == "\t" ? Self.tab - width % Self.tab : 1
                }
                let start = min(body.maxX, Self.textStart + CGFloat(width) * Self.advance)
                strong.setFill()
                CGRect(x: body.minX, y: 0, width: start - body.minX, height: body.height).fill(using: .sourceOver)
                NSColor.labelColor.withAlphaComponent(0.05).setFill()
                CGRect(x: start, y: 0, width: body.maxX - start, height: body.height).fill(using: .sourceOver)
            case (_, .some):
                color.withAlphaComponent(0.04).setFill()
                body.fill(using: .sourceOver)
            default:
                strong.setFill()
                body.fill(using: .sourceOver)
            }
            color.setFill()
            CGRect(x: Self.edge - 2, y: 0, width: 2, height: bounds.height).fill()
        }
        if line.kind != .removed {
            let number = NSAttributedString(
                string: String(line.new),
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ])
            number.draw(at: CGPoint(x: Self.edge - 9 - number.size().width, y: 2))
        }
        shown.draw(
            with: CGRect(x: Self.textStart, y: 0, width: bounds.width - Self.textStart - 8, height: bounds.height),
            options: .usesLineFragmentOrigin)
    }
}
