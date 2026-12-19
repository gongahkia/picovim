import AppKit
import PicoVimCore

/// A line's diagnostics as a rounded note after its text: the severity's
/// symbol, the first line of the most severe message and how many more
/// there are, tinted in the colour scheme's colour for that severity.
/// Clicking it lists every message on the line.
@MainActor
final class DiagnosticCalloutView: NSView {
    private(set) var callout: DiagnosticCallout?
    var clicked: (DiagnosticCallout) -> Void = { _ in }
    private static let font = NSFont.systemFont(ofSize: 11)

    override var isFlipped: Bool { true }

    static func symbol(_ severity: Int) -> String {
        switch severity {
        case 1: "xmark.octagon.fill"
        case 2: "exclamationmark.triangle.fill"
        case 3: "info.circle.fill"
        default: "circle.fill"
        }
    }

    static func color(_ callout: DiagnosticCallout) -> NSColor { color(callout.severity, rgb: callout.color) }

    static func color(_ severity: Int, rgb: Int?) -> NSColor {
        if let rgb {
            return NSColor(
                srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        switch severity {
        case 1: return .systemRed
        case 2: return .systemOrange
        case 3: return .systemBlue
        default: return .systemGray
        }
    }

    var label: String {
        guard let callout else { return "" }
        let more = callout.messages.count - 1
        return callout.summary + (more > 0 ? "  +\(more)" : "")
    }

    /// The width it wants for its text, at most `limit`.
    func idealWidth(limit: CGFloat) -> CGFloat {
        let text = ceil((label as NSString).size(withAttributes: [.font: Self.font]).width)
        return min(limit, text + 28)
    }

    func show(_ callout: DiagnosticCallout) {
        guard callout != self.callout else { return }
        self.callout = callout
        toolTip = callout.messages.map(\.text).joined(separator: "\n")
        setAccessibilityRole(.button)
        setAccessibilityLabel("Line \(callout.line): \(label)")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let callout else { return }
        let color = Self.color(callout)
        let box = bounds.insetBy(dx: 0.5, dy: 1.5)
        let path = NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2)
        color.withAlphaComponent(0.16).setFill()
        path.fill()
        color.withAlphaComponent(0.4).setStroke()
        path.lineWidth = 1
        path.stroke()
        let side = min(11, box.height - 4)
        if let image = NSImage(systemSymbolName: Self.symbol(callout.severity), accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: side, weight: .medium).applying(.init(hierarchicalColor: color)))
        {
            image.draw(in: CGRect(x: box.minX + 6, y: box.midY - side / 2, width: side, height: side))
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Self.font, .foregroundColor: color.blended(withFraction: 0.35, of: .labelColor) ?? color,
            .paragraphStyle: paragraph,
        ]
        let height = (label as NSString).size(withAttributes: attributes).height
        (label as NSString).draw(
            in: CGRect(
                x: box.minX + 10 + side, y: box.midY - height / 2, width: box.maxX - box.minX - 16 - side,
                height: height),
            withAttributes: attributes)
    }

    override func mouseDown(with event: NSEvent) {
        if let callout { clicked(callout) }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// Every diagnostic on a line, for the popover a callout opens.
@MainActor
final class DiagnosticListController: NSViewController {
    private let callout: DiagnosticCallout

    init(_ callout: DiagnosticCallout) {
        self.callout = callout
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    override func loadView() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        for message in callout.messages {
            let row = NSStackView()
            row.alignment = .top
            row.spacing = 6
            let color = DiagnosticCalloutView.color(message.severity, rgb: nil)
            let icon = NSImageView(
                image: NSImage(
                    systemSymbolName: DiagnosticCalloutView.symbol(message.severity), accessibilityDescription: nil)
                    ?? NSImage())
            icon.contentTintColor = color
            let text = NSTextField(wrappingLabelWithString: message.text)
            text.isSelectable = true
            text.preferredMaxLayoutWidth = 420
            text.font = .systemFont(ofSize: 12)
            let column = NSStackView(views: [text])
            column.orientation = .vertical
            column.alignment = .leading
            column.spacing = 2
            if !message.source.isEmpty {
                let source = NSTextField(labelWithString: message.source)
                source.font = .systemFont(ofSize: 11)
                source.textColor = .secondaryLabelColor
                column.addArrangedSubview(source)
            }
            row.addArrangedSubview(icon)
            row.addArrangedSubview(column)
            stack.addArrangedSubview(row)
        }
        view = stack
    }
}
