import AppKit
import PicoVimCore

/// A changed part of the file from the scrollbar: the removed and added lines, and
/// Stage, Reset and Go to Change through its plugin's own functions.
@MainActor
final class HunkPopover: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private let chose: (HunkChoice) -> Void

    init(_ hunk: GitHunk, chose: @escaping (HunkChoice) -> Void) {
        self.chose = chose
        super.init()
        popover.behavior = .transient
        popover.delegate = self
        let controller = NSViewController()
        controller.view = content(hunk)
        popover.contentViewController = controller
    }

    func show(relativeTo rect: CGRect, of view: NSView) {
        popover.show(relativeTo: rect, of: view, preferredEdge: .minX)
    }

    func close() { popover.close() }

    private func content(_ hunk: GitHunk) -> NSView {
        let title: String
        switch hunk.kind {
        case "add":
            title =
                hunk.count == 1
                ? "Added line \(hunk.start)" : "Added lines \(hunk.start)–\(hunk.start + hunk.count - 1)"
        case "delete": title = "Deleted after line \(hunk.start)"
        default:
            title =
                hunk.count <= 1
                ? "Changed line \(hunk.start)" : "Changed lines \(hunk.start)–\(hunk.start + hunk.count - 1)"
        }
        let header = NSTextField(labelWithString: title)
        header.font = .boldSystemFont(ofSize: 12)

        // Removed lines in red, added in green, at most 30 of each.
        let text = NSMutableAttributedString()
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        func add(_ lines: [String], prefix: String, color: NSColor) {
            for line in lines.prefix(30) {
                text.append(
                    NSAttributedString(
                        string: prefix + line + "\n",
                        attributes: [
                            .font: font, .foregroundColor: color,
                            .backgroundColor: color.withAlphaComponent(0.08),
                        ]))
            }
            if lines.count > 30 {
                text.append(
                    NSAttributedString(
                        string: "… \(lines.count - 30) more\n",
                        attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
            }
        }
        add(hunk.removed, prefix: "- ", color: .systemRed)
        add(hunk.added, prefix: "+ ", color: .systemGreen)
        let body = NSTextField(labelWithAttributedString: text)
        body.lineBreakMode = .byTruncatingTail
        body.maximumNumberOfLines = 62

        let stage = NSButton(title: "Stage", target: self, action: #selector(stagePressed))
        let reset = NSButton(title: "Reset", target: self, action: #selector(resetPressed))
        reset.toolTip = "Discard this change in the buffer; u undoes it"
        let jump = NSButton(title: "Go to Change", target: self, action: #selector(jumpPressed))
        jump.keyEquivalent = "\r"
        let buttons = NSStackView(views: [jump, NSView(), reset, stage])
        buttons.distribution = .fill

        let stack = NSStackView(views: [header, body, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true
        stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
        stack.widthAnchor.constraint(lessThanOrEqualToConstant: 640).isActive = true
        return stack
    }

    @objc private func stagePressed() { pick(.stage) }
    @objc private func resetPressed() { pick(.reset) }
    @objc private func jumpPressed() { pick(.jump) }

    private func pick(_ choice: HunkChoice) {
        popover.close()
        chose(choice)
    }
}
