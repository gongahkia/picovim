import AppKit
import PicoVimCore
import PicoVimPresentation
import UserNotifications

/// Draws what `ext_cmdline` and `ext_messages` hand over: the command line at
/// the top, short messages in a bubble at the bottom, long output in a panel,
/// confirm prompts as a sheet and the mode at the bottom right. Keys always
/// go to Neovim, except while a panel or sheet is open.
@MainActor
final class ExternalScreenPresenter {
    /// Item 23: confirm prompts as sheets. Item 22's messages are on whenever
    /// Neovim sends them, which the session decides.
    var dialogs = false
    var input: (String) -> Void = { _ in }
    /// Gives the keyboard back to the editor after a panel closes.
    var editorFocus: () -> Void = {}

    private weak var container: NSView?
    private let commandLine = CommandLineView()
    private let bubble = MessageBubble()
    private let mode = MessageBubble()
    private var panel: MessagesPanel?
    private var sheet: NSAlert?
    private var lastRevision = 0
    private var lastHistory = 0
    private var hide: Task<Void, Never>?
    private var submitted: Date?
    private var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    init(container: NSView) {
        self.container = container
        bubble.onClick = { [weak self] in self?.bubble.isHidden = true }
        mode.compact = true
    }

    /// The number of lines past which output opens in a panel.
    static let bubbleLines = 4

    func show(_ screen: Screen, font: NSFont) {
        self.font = font
        let frame = screen.frame
        let external = frame.external
        showCommandLine(external, palette: screen.palette)
        guard frame.externalMessages else {
            bubble.isHidden = true
            mode.isHidden = true
            lastRevision = external.messageRevision
            return
        }
        if external.messageRevision != lastRevision {
            lastRevision = external.messageRevision
            showMessages(external.messages)
        }
        if external.historyRevision != lastHistory {
            lastHistory = external.historyRevision
            openPanel("Messages", external.history)
        }
        let status = [external.showMode.text, external.showCommand.text, external.ruler.text]
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "   ")
        mode.show([ExternalMessage(kind: "", content: [StyledChunk(status)])], font: font)
        mode.isHidden = status.isEmpty
        layout()
    }

    private func showCommandLine(_ external: ExternalScreen, palette: Palette) {
        guard let line = external.commandLine else {
            if commandLine.superview != nil {
                commandLine.removeFromSuperview()
                submitted = Date()
            }
            sheet.map { container?.window?.endSheet($0.window) }
            return
        }
        if dialogs, sheet == nil, !line.prompt.isEmpty, external.messages.last?.kind == "confirm",
            case let choices = PromptChoice.parse(line.prompt), !choices.isEmpty
        {
            ask(external.messages.last?.text ?? "", choices)
        }
        guard sheet == nil else {
            commandLine.removeFromSuperview()
            return
        }
        commandLine.show(line, block: external.block, palette: palette, font: font)
        if commandLine.superview == nil { container?.addSubview(commandLine) }
    }

    private func showMessages(_ messages: [ExternalMessage]) {
        hide?.cancel()
        guard !messages.isEmpty else { return }
        notifyIfAway(messages)
        let lines = messages.reduce(0) { $0 + $1.text.split(separator: "\n", omittingEmptySubsequences: false).count }
        // A confirm question shows in its sheet.
        if sheet != nil, messages.last?.kind == "confirm" { return }
        if lines > Self.bubbleLines {
            bubble.isHidden = true
            openPanel("Output", messages)
            return
        }
        bubble.show(messages, font: font)
        bubble.isHidden = false
        let errors = messages.contains { $0.isError || $0.isWarning }
        hide = Task { [weak self] in
            try? await Task.sleep(for: .seconds(errors ? 8 : 4))
            guard !Task.isCancelled, let self, !self.bubble.hovering else { return }
            self.bubble.isHidden = true
        }
    }

    private func openPanel(_ title: String, _ messages: [ExternalMessage]) {
        guard let container else { return }
        panel?.close()
        let panel = MessagesPanel(title: title, messages: messages, font: font)
        self.panel = panel
        panel.dismissed = { [weak self, weak panel] in
            if self?.panel === panel { self?.panel = nil }
        }
        panel.present(in: container, width: 760, height: 460, focus: panel.text) { [weak self] in
            self?.editorFocus()
        }
    }

    private func ask(_ question: String, _ choices: [PromptChoice]) {
        guard let window = container?.window else { return }
        let alert = NSAlert()
        let lines = question.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        alert.messageText = lines.first ?? "Neovim"
        alert.informativeText = lines.dropFirst().joined(separator: "\n")
        let ordered = choices.filter(\.isDefault) + choices.filter { !$0.isDefault }
        for choice in ordered {
            let button = alert.addButton(withTitle: choice.title)
            button.keyEquivalent = choice.isDefault ? "\r" : choice.key.lowercased()
        }
        // Escape cancels every confirm prompt, as it does in Neovim.
        let cancels = !ordered.contains { ["cancel", "abort"].contains($0.title.lowercased()) }
        if cancels { alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}" }
        sheet = alert
        bubble.isHidden = true
        panel?.close()
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.sheet = nil
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            if ordered.indices.contains(index) {
                self.input(ordered[index].key.lowercased())
            } else if cancels, index == ordered.count {
                self.input("<Esc>")
            }
            self.editorFocus()
        }
    }

    /// A banner when a command the user ran finishes while PicoVim is in
    /// the background, at least ten seconds after they ran it. Where macOS
    /// does not allow PicoVim's notifications, the Dock icon bounces once.
    private func notifyIfAway(_ messages: [ExternalMessage]) {
        guard !NSApp.isActive, let submitted, Date().timeIntervalSince(submitted) >= 10,
            Bundle.main.bundleURL.pathExtension == "app"
        else { return }
        self.submitted = nil
        let content = UNMutableNotificationContent()
        let failed = messages.contains(where: \.isError)
        content.title = failed ? "Neovim reported an error" : "Neovim finished"
        content.body = String(messages.map(\.text).joined(separator: "\n").prefix(240))
        let identifier = UUID().uuidString
        Task {
            let center = UNUserNotificationCenter.current()
            // macOS refuses banners to an app it does not allow, such as an
            // ad-hoc signed build: bounce the Dock icon once instead.
            guard (try? await center.requestAuthorization(options: [.alert])) == true else {
                NSApp.requestUserAttention(.informationalRequest)
                return
            }
            try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
        }
    }

    func layout() {
        guard let container else { return }
        let bounds = container.bounds
        let width = min(720, max(240, bounds.width - 96))
        let titleHeight = (container as? WindowContainer)?.titleHeight ?? 0
        let height = commandLine.preferredHeight
        commandLine.frame = CGRect(x: (bounds.width - width) / 2, y: titleHeight + 52, width: width, height: height)
        // Above Neovim's last row, which is the status line with no command line.
        let bottom = bounds.height - ceil(font.ascender - font.descender) - 14
        let room = max(200, bounds.width * 0.6)
        if !mode.isHidden {
            if mode.superview == nil { container.addSubview(mode) }
            let size = mode.fitting(maxWidth: 320)
            mode.frame = CGRect(
                x: bounds.width - size.width - 12, y: bottom - size.height, width: size.width, height: size.height)
        }
        if !bubble.isHidden {
            if bubble.superview == nil { container.addSubview(bubble) }
            let size = bubble.fitting(maxWidth: room)
            let right = mode.isHidden ? bounds.width - 12 : mode.frame.minX - 8
            bubble.frame = CGRect(
                x: max(12, right - size.width), y: bottom - size.height, width: size.width, height: size.height)
        }
    }

    func removeAll() {
        hide?.cancel()
        commandLine.removeFromSuperview()
        bubble.removeFromSuperview()
        mode.removeFromSuperview()
        panel?.close()
        sheet.map { container?.window?.endSheet($0.window) }
    }
}

/// A rounded card of one or more short messages; errors red, warnings orange.
@MainActor
final class MessageBubble: NSView {
    var onClick: () -> Void = {}
    var compact = false
    private(set) var hovering = false
    private let background = popoverBackground()
    private let label = NSTextField(wrappingLabelWithString: "")

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        shadowed(self)
        addSubview(background)
        label.isSelectable = false
        addSubview(label)
        isHidden = true
        addTrackingArea(
            NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ messages: [ExternalMessage], font: NSFont) {
        let text = NSMutableAttributedString()
        let size = compact ? font.pointSize - 1 : font.pointSize
        let body = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        for (index, message) in messages.enumerated() {
            if index > 0 { text.append(NSAttributedString(string: "\n")) }
            let color: NSColor =
                message.isError
                ? .systemRed : message.isWarning ? .systemOrange : compact ? .secondaryLabelColor : .labelColor
            text.append(NSAttributedString(string: message.text, attributes: [.font: body, .foregroundColor: color]))
        }
        label.attributedStringValue = text
        setAccessibilityLabel(text.string)
        needsLayout = true
    }

    private var inset: CGSize { compact ? CGSize(width: 8, height: 3) : CGSize(width: 12, height: 8) }

    func fitting(maxWidth: CGFloat) -> CGSize {
        let width = maxWidth - inset.width * 2
        label.preferredMaxLayoutWidth = width
        // The field's own cell, which wraps with its padding: measuring the
        // string alone wrapped later than the field does and cut off the
        // last line of a long message.
        let size =
            label.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: width, height: 2000))
            ?? label.intrinsicContentSize
        return CGSize(
            width: ceil(min(size.width, width)) + inset.width * 2, height: ceil(size.height) + inset.height * 2)
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        background.layer?.cornerRadius = compact ? 6 : 10
        label.frame = bounds.insetBy(dx: inset.width, dy: inset.height)
    }

    override func mouseDown(with event: NSEvent) { if !compact { onClick() } }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func hitTest(_ point: NSPoint) -> NSView? { compact ? nil : super.hitTest(point).map { _ in self } }
}

/// Long output such as `:ls` or `:!make`, and `:messages`, in a scrolling
/// panel. Escape or Return closes it and gives the keyboard back to Neovim.
@MainActor
final class MessagesPanel: OverlayPanel {
    let text = ClosingTextView()
    private let header = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()

    init(title: String, messages: [ExternalMessage], font: NSFont) {
        super.init()
        header.stringValue = title
        header.font = .systemFont(ofSize: 13, weight: .semibold)
        addSubview(header)
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.textContainerInset = CGSize(width: 10, height: 6)
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.onClose = { [weak self] in self?.close() }
        let body = NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular)
        let content = NSMutableAttributedString()
        for (index, message) in messages.enumerated() {
            if index > 0 { content.append(NSAttributedString(string: "\n")) }
            let color: NSColor = message.isError ? .systemRed : message.isWarning ? .systemOrange : .labelColor
            content.append(
                NSAttributedString(string: message.text, attributes: [.font: body, .foregroundColor: color]))
        }
        text.textStorage?.setAttributedString(content)
        text.setAccessibilityLabel(title)
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        addSubview(scroll)
    }

    override func layout() {
        super.layout()
        header.frame = CGRect(x: 14, y: 10, width: bounds.width - 28, height: 18)
        scroll.frame = CGRect(x: 4, y: 34, width: bounds.width - 8, height: bounds.height - 40)
        text.frame.size.width = scroll.contentSize.width
        // Start at the end, where the latest output is.
        text.scrollToEndOfDocument(nil)
    }
}

/// A read-only text view that closes its panel on Escape or Return.
@MainActor
final class ClosingTextView: NSTextView {
    var onClose: () -> Void = {}
    override func cancelOperation(_ sender: Any?) { onClose() }
    override func keyDown(with event: NSEvent) {
        if [36, 76, 53].contains(event.keyCode) { return onClose() }
        if event.charactersIgnoringModifiers == "q"
            && event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty
        {
            return onClose()
        }
        super.keyDown(with: event)
    }
}
