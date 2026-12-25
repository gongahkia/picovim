import AppKit
import PicoVimCore
import PicoVimMac
import PicoVimPresentation
import UserNotifications

/// Draws what `ext_cmdline` and `ext_messages` hand over: the command line in
/// the centre, short messages as toasts, long output in a panel,
/// confirm prompts as a sheet and the mode at the bottom right. Keys always
/// go to Neovim, except while a panel or sheet is open.
@MainActor
final class ExternalScreenPresenter {
    /// Item 23: confirm prompts as sheets. Item 22's messages are on whenever
    /// Neovim sends them, which the session decides.
    var dialogs = false
    /// Numbered lists as a chooser, and the swap-file question as a sheet.
    var numbered = true
    var input: (String) -> Void = { _ in }
    /// Shows short messages as a toast; an empty list takes it away.
    var toast: ([ExternalMessage]) -> Void = { _ in }
    var statusBarShowsMode: () -> Bool = { false }
    /// Gives the keyboard back to the editor after a panel closes.
    var editorFocus: () -> Void = {}

    private weak var container: NSView?
    private let commandLine = CommandLineView()
    private let mode = ModeLabel()
    private var modeText = ""
    private var panel: MessagesPanel?
    private var sheet: NSAlert?
    private var chooser: ChoicePanel?
    /// The chooser answered; Neovim's prompt goes away with the next frame.
    private var chosen = false
    private var batch = MessageBatch()
    private var lastHistory = 0
    private var submitted: Date?
    private var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    init(container: NSView) {
        self.container = container
    }

    /// Where a byte of the native command line is in the window, while it shows.
    func commandLineAnchor(byte offset: Int) -> CGRect? {
        guard let container, commandLine.superview != nil else { return nil }
        return container.convert(commandLine.anchor(byte: offset), from: commandLine)
    }

    /// The number of lines past which output opens in a panel.
    static let toastLines = 4

    func show(_ screen: Screen, font: NSFont) {
        self.font = font
        let frame = screen.frame
        let external = frame.external
        showCommandLine(external, palette: screen.palette)
        guard frame.externalMessages else {
            modeText = ""
            mode.isHidden = true
            batch.skip(external)
            return
        }
        if let messages = batch.update(external, at: Date(), continuing: panel != nil) { showMessages(messages) }
        if external.historyRevision != lastHistory {
            lastHistory = external.historyRevision
            openPanel("Messages", external.history)
        }
        modeText = [external.showMode.text, external.showCommand.text, external.ruler.text]
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "   ")
        showMode()
    }

    /// The mode in its own label, unless the native status bar has it.
    func showMode() {
        mode.show(modeText, font: font)
        mode.isHidden = modeText.isEmpty || statusBarShowsMode()
        layout()
    }

    private func showCommandLine(_ external: ExternalScreen, palette: Palette) {
        guard let line = external.commandLine else {
            if commandLine.superview != nil {
                commandLine.removeFromSuperview()
                submitted = Date()
            }
            sheet.map { container?.window?.endSheet($0.window) }
            // Neovim's prompt went another way, such as a number typed ahead.
            let open = chooser
            chooser = nil
            open?.close()
            chosen = false
            return
        }
        let question = external.messages.last?.kind == "confirm" ? external.messages.last?.text ?? "" : ""
        if numbered, chooser == nil, !chosen, line.text.isEmpty,
            let list = NumberedChoices(message: question, prompt: line.prompt)
        {
            choose(list)
        }
        guard chooser == nil, !chosen else {
            commandLine.removeFromSuperview()
            return
        }
        let swap = numbered ? SwapQuestion(message: question) : nil
        if dialogs || swap != nil, sheet == nil, !line.prompt.isEmpty, external.messages.last?.kind == "confirm",
            case let choices = PromptChoice.parse(line.prompt), !choices.isEmpty
        {
            ask(question, choices, swap: swap)
        }
        guard sheet == nil else {
            commandLine.removeFromSuperview()
            return
        }
        commandLine.show(line, block: external.block, palette: palette, font: font)
        if commandLine.superview == nil { container?.addSubview(commandLine) }
    }

    private func showMessages(_ messages: [ExternalMessage]) {
        guard !messages.isEmpty else { return }
        notifyIfAway(messages)
        let lines = messages.reduce(0) { $0 + $1.text.split(separator: "\n", omittingEmptySubsequences: false).count }
        // A confirm question shows in its sheet.
        if sheet != nil || chooser != nil, messages.last?.kind == "confirm" { return }
        if lines > Self.toastLines {
            toast([])
            openPanel("Output", messages)
            return
        }
        toast(messages)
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

    private func choose(_ list: NumberedChoices) {
        guard let container else { return }
        let panel = ChoicePanel(SelectRequest(id: 0, prompt: list.title, items: list.items), numbers: list.numbers)
        chooser = panel
        toast([])
        self.panel?.close()
        panel.answered = { [weak self, weak panel] index in
            guard let self, self.chooser === panel else { return }
            self.chooser = nil
            self.chosen = true
            // An empty answer cancels.
            self.input((index.map { String(list.numbers[$0 - 1]) } ?? "") + "<CR>")
        }
        panel.present(in: container) { [weak self] in self?.editorFocus() }
    }

    private func ask(_ question: String, _ choices: [PromptChoice], swap: SwapQuestion? = nil) {
        guard let window = container?.window else { return }
        let alert = NSAlert()
        let lines = question.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        alert.messageText = lines.first ?? "Neovim"
        alert.informativeText = lines.dropFirst().joined(separator: "\n")
        if let swap {
            alert.alertStyle = .warning
            alert.messageText = swap.title
            alert.informativeText = swap.explanation
        }
        let ordered = choices.filter(\.isDefault) + choices.filter { !$0.isDefault }
        for choice in ordered {
            let button = alert.addButton(withTitle: choice.title)
            button.keyEquivalent = choice.isDefault ? "\r" : choice.key.lowercased()
            button.hasDestructiveAction = swap != nil && choice.key.lowercased() == "d"
        }
        // Escape cancels every confirm prompt, as it does in Neovim.
        let cancels = !ordered.contains { ["cancel", "abort"].contains($0.title.lowercased()) }
        if cancels { alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}" }
        sheet = alert
        toast([])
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
        let titleHeight = (container as? WindowContainer)?.titleHeight ?? 0
        commandLine.frame = PanelPlacement.commandLine(
            height: commandLine.preferredHeight, line: CommandLineView.height, in: bounds,
            top: max(titleHeight + 8, OverlayPanel.top(in: container)))
        // Above Neovim's status line and command line.
        let bottom = bounds.height - ceil(font.ascender - font.descender) * 2 - 14
        if !mode.isHidden {
            if mode.superview == nil { container.addSubview(mode) }
            let size = mode.fitting(maxWidth: 320)
            mode.frame = CGRect(
                x: bounds.width - size.width - 12, y: bottom - size.height, width: size.width, height: size.height)
        }
    }

    func removeAll() {
        commandLine.removeFromSuperview()
        mode.removeFromSuperview()
        panel?.close()
        sheet.map { container?.window?.endSheet($0.window) }
    }
}

/// The mode, pending keys and ruler in a small label; clicks pass through.
@MainActor
final class ModeLabel: NSView {
    private let background = popoverBackground()
    private let label = NSTextField(labelWithString: "")
    private static let inset = CGSize(width: 8, height: 3)

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        shadowed(self)
        background.layer?.cornerRadius = 6
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        addSubview(background)
        addSubview(label)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ text: String, font: NSFont) {
        label.font = .monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular)
        label.stringValue = text
        setAccessibilityLabel(text)
        needsLayout = true
    }

    func fitting(maxWidth: CGFloat) -> CGSize {
        // The cell's own size: the intrinsic one could cut the end off.
        let size = label.cell?.cellSize ?? label.intrinsicContentSize
        return CGSize(
            width: min(maxWidth, ceil(size.width) + 2 + Self.inset.width * 2),
            height: ceil(size.height) + Self.inset.height * 2)
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        label.frame = bounds.insetBy(dx: Self.inset.width, dy: Self.inset.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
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
