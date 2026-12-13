import AppKit
import IsolatedNeovim
import PicoVimCore
import PicoVimMac
import PicoVimPresentation

@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    private let editorView: EditorView
    private let session: WindowSession
    private var isolatedProfile: Profile?
    private var smoke: ApplicationSmoke?
    var closeCompleted: (Bool) -> Void = { _ in }
    var finished: Bool { session.phase == .finished }

    init(mode: LaunchMode, nativeShortcuts: Bool, tabs: Bool, files: Bool) throws {
        let demo = mode == .demo
        switch mode {
        case .normal: break
        case .demo: isolatedProfile = try Profile.demo()
        case .smoke, .verify: isolatedProfile = try Profile.smoke()
        }
        let view = EditorView(demo: demo, scale: NSScreen.main?.backingScaleFactor ?? 1)
        editorView = view
        let privateBoard = mode == .verify ? NSPasteboard.withUniqueName() : nil
        session = WindowSession(size: view.gridSize, clipboard: Pasteboard(privateBoard ?? .general))
        let window = NSWindow(
            contentRect: view.bounds, styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.title =
            switch mode {
            case .demo: "PicoVim Demo · Space to advance"
            case .normal: "PicoVim"
            case .smoke, .verify: "PicoVim · Disposable workspace"
            }
        window.titlebarAppearsTransparent = true
        window.contentMinSize = NSSize(width: 400, height: 180)
        let host = EditorHost(editor: view, fileTabs: files)
        window.contentView = host
        window.delegate = self
        window.center()
        view.viewportChanged = { [weak session] size in session?.resize(to: size) }
        view.sendInput = { [weak session] keys in session?.input(keys) ?? false }
        view.nativeShortcuts = nativeShortcuts
        view.sendAction = { [weak session] action in session?.submit(action) ?? false }
        if tabs {
            session.onWorkspace = { [weak host] model in host?.update(model) }
        }
        session.onEvent = { [weak self] in self?.handle($0) }
        if let privateBoard, let isolatedProfile {
            let check = ApplicationSmoke(root: isolatedProfile.root, board: privateBoard, tabs: tabs, files: files)
            smoke = check
            view.didDraw = { [weak self] screen in
                guard let self else { return }
                check.drew(screen, in: self.editorView)
            }
            check.requestClose = { [weak self] in self?.requestClose() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func start() {
        showWindow(nil)
        window?.makeFirstResponder(editorView)
        session.resize(to: editorView.gridSize)
        if let isolatedProfile {
            // The controller owns the temporary directory through child exit.
            // A still-unwinding frame reader must not extend it past app quit.
            session.start { [weak isolatedProfile] size in
                guard let isolatedProfile else { throw NeovimError.closed }
                return try await isolatedProfile.launch(width: size.columns, height: size.rows)
            }
        } else {
            session.start { size in
                try await NeovimSession.launch(width: size.columns, height: size.rows)
            }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        session.focus(true)
        editorView.needsDisplay = true
    }

    func windowDidResignKey(_ notification: Notification) {
        session.focus(false)
        editorView.needsDisplay = true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if finished { return true }
        requestClose()
        return false
    }

    func requestClose() {
        guard editorView.commitComposition() else {
            closeCompleted(false)
            return
        }
        session.close()
    }

    private func handle(_ event: WindowSession.Event) {
        if let smoke, smoke.handled(event, in: editorView) { return }
        switch event {
        case .display(let screen): editorView.display(screen)
        case .operationFailed(let error):
            alert("Neovim could not complete the request", details: String(describing: error))
        case .closeRequiresInput:
            closeCompleted(false)
            window?.makeFirstResponder(editorView)
        case .closeRefused(let error):
            closeCompleted(false)
            alert(
                "Neovim is still open",
                details: "\(error)\n\nReturn to the editor, save any changes with :write and try closing again.")
        case .finished(let error):
            isolatedProfile = nil
            if smoke != nil {
                completeClose()
                return
            }
            if let error {
                closeCompleted(false)
                let startup = error as? NeovimError
                let explanation: String
                switch startup {
                case .executableNotFound:
                    explanation =
                        "\(error)\n\nInstall Neovim with brew install neovim or set PICOVIM_NVIM to its absolute path."
                case .incompatible:
                    explanation = "\(error)\n\nUpdate Neovim or set PICOVIM_NVIM to a compatible executable."
                default: explanation = "\(error)\n\nCheck the selected Neovim executable and its startup messages."
                }
                alert("Neovim session ended", details: explanation, terminal: true)
            } else {
                completeClose()
            }
        }
    }

    private func completeClose() {
        window?.close()
        closeCompleted(true)
    }

    private func alert(_ title: String, details: String, terminal: Bool = false) {
        guard let window else { return }
        if let sheet = window.attachedSheet {
            guard terminal else { return }
            window.endSheet(sheet)
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = details
        alert.alertStyle = terminal ? .critical : .warning
        alert.addButton(withTitle: terminal ? "Close" : "Return to Editor")
        alert.beginSheetModal(for: window) { [weak self] _ in
            guard let self else { return }
            if terminal {
                self.completeClose()
            } else {
                self.window?.makeFirstResponder(self.editorView)
            }
        }
    }
}
