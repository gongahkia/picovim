import AppKit
import PicoVimCore
import PicoVimMac
import PicoVimPresentation

/// ⌃⌘I: what the language servers and diagnostics say about the cursor's
/// position, in one popover beside it: the diagnostics there with their
/// source and code, the signature being called with the active parameter
/// in bold, and the hover rendered as Markdown. Escape closes it; Quick Fixes
/// runs the usual code actions.
@MainActor
final class QuickInfoPopover: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private let quickFix: () -> Void
    var closed: () -> Void = {}

    init(_ info: QuickInfo, quickFix: @escaping () -> Void) {
        self.quickFix = quickFix
        super.init()
        popover.behavior = .transient
        popover.delegate = self
        let controller = NSViewController()
        controller.view = content(info)
        popover.contentViewController = controller
    }

    func show(relativeTo rect: CGRect, of view: NSView) {
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)
    }

    func close() { popover.close() }

    func popoverDidClose(_ notification: Notification) { closed() }

    static func severityName(_ severity: Int) -> String {
        switch severity {
        case 1: "Error"
        case 2: "Warning"
        case 3: "Info"
        default: "Hint"
        }
    }

    private static func severityColor(_ severity: Int) -> NSColor {
        switch severity {
        case 1: .systemRed
        case 2: .systemOrange
        case 3: .systemBlue
        default: .secondaryLabelColor
        }
    }

    /// The popover's text, as one attributed string; for tests too.
    static func text(_ info: QuickInfo, width: CGFloat) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body = NSFont.systemFont(ofSize: 13)
        let small = NSFont.systemFont(ofSize: 11)
        let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        func gap() { if out.length > 0 { out.append(NSAttributedString(string: "\n\n", attributes: [.font: small])) } }
        for diagnostic in info.diagnostics {
            gap()
            out.append(
                NSAttributedString(
                    string: "● \(severityName(diagnostic.severity))  ",
                    attributes: [
                        .font: NSFont.boldSystemFont(ofSize: 12), .foregroundColor: severityColor(diagnostic.severity),
                    ]))
            out.append(
                NSAttributedString(
                    string: diagnostic.message, attributes: [.font: body, .foregroundColor: NSColor.labelColor]))
            let origin = [diagnostic.source, diagnostic.code.isEmpty ? "" : "(\(diagnostic.code))"]
                .filter { !$0.isEmpty }.joined(separator: " ")
            if !origin.isEmpty {
                out.append(
                    NSAttributedString(
                        string: "\n" + origin,
                        attributes: [.font: small, .foregroundColor: NSColor.secondaryLabelColor]))
            }
        }
        if !info.signature.isEmpty {
            gap()
            let signature = NSMutableAttributedString(
                string: info.signature, attributes: [.font: mono, .foregroundColor: NSColor.labelColor])
            if let active = info.activeParameter {
                signature.addAttributes(
                    [
                        .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .bold),
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                    ], range: NSRange(location: active.lowerBound, length: active.count))
            }
            out.append(signature)
            if !info.signatureDocumentation.isEmpty {
                out.append(
                    NSAttributedString(
                        string: "\n" + info.signatureDocumentation,
                        attributes: [.font: small, .foregroundColor: NSColor.secondaryLabelColor]))
            }
        }
        if !info.hover.isEmpty {
            gap()
            out.append(
                MarkdownRenderer.render(MarkdownDocument(info.hover), base: nil, width: width, truncated: false).text)
        }
        if out.length == 0 {
            out.append(
                NSAttributedString(
                    string: "Nothing here: no diagnostics, and no language server answered.",
                    attributes: [.font: body, .foregroundColor: NSColor.secondaryLabelColor]))
        }
        return out
    }

    private func content(_ info: QuickInfo) -> NSView {
        let width: CGFloat = 520
        let textView = NSTextView(frame: CGRect(x: 0, y: 0, width: width, height: 10))
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 4, height: 4)
        textView.textStorage?.setAttributedString(Self.text(info, width: width - 40))
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.setAccessibilityLabel("Quick Info")
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        let used = textView.layoutManager?.usedRect(for: textView.textContainer!).height ?? 40
        let height = min(360, used + 12)
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = used + 12 > 360
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.widthAnchor.constraint(equalToConstant: width).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: height).isActive = true

        var views: [NSView] = [scroll]
        if !info.diagnostics.isEmpty || info.codeActions {
            let fix = NSButton(title: "Quick Fixes…", target: self, action: #selector(fixPressed))
            fix.toolTip = "The language server's code actions at the cursor"
            fix.controlSize = .small
            views.append(fix)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        return stack
    }

    @objc private func fixPressed() {
        popover.close()
        quickFix()
    }
}
