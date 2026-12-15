import AppKit
import IsolatedNeovim
import PicoVimCore
import PicoVimMac
import PicoVimPresentation

/// Everything one window needs to start its own Neovim.
struct WindowConfiguration {
    var options = LaunchOptions()
    var tabs = TabPolicy.composed
    var nativeShortcuts = true
    var typography = Typography()
    /// From preferences. nil searches PATH, or honors PICOVIM_NVIM.
    var executable: URL?
    /// Resolved just before launch, so a slow login shell never delays the window.
    var environment: @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment }
}

@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    private let editorView: EditorView
    private let session: WindowSession
    private var isolatedProfile: Profile?
    private var smoke: ApplicationSmoke?
    let configuration: WindowConfiguration
    /// Launcher requests waiting for this window to close.
    var waiters: [String] = []
    /// Called with false when a close or quit is refused, true once closed.
    var closeCompleted: (Bool) -> Void = { _ in }
    /// The window is gone. Carries Neovim's exit status for waiting launchers.
    var onFinished: (EditorWindowController, Int) -> Void = { _, _ in }
    /// The user picked a Neovim executable after a failed start.
    var onChooseNeovim: (EditorWindowController, URL) -> Void = { _, _ in }
    /// A file became current in this window, for Open Recent.
    var onRecent: (URL) -> Void = { _ in }
    private var current: EditorTitle?
    private var neovimTitle = ""
    var finished: Bool { session.phase == .finished }
    private var reported = false

    init(_ configuration: WindowConfiguration) throws {
        self.configuration = configuration
        let mode = configuration.options.mode
        let demo = mode == .demo
        switch mode {
        case .normal: break
        case .demo: isolatedProfile = try Profile.demo()
        case .smoke, .verify: isolatedProfile = try Profile.smoke()
        }
        let view = EditorView(
            demo: demo, scale: NSScreen.main?.backingScaleFactor ?? 1, typography: configuration.typography)
        editorView = view
        let privateBoard = mode == .verify ? NSPasteboard.withUniqueName() : nil
        session = WindowSession(size: view.gridSize, clipboard: Pasteboard(privateBoard ?? .general))
        let window = NSWindow(
            contentRect: view.bounds, styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.tabbingMode = .disallowed
        switch mode {
        case .demo: window.title = "PicoVim Demo · Space to advance"
        case .smoke, .verify: window.title = "PicoVim · Disposable workspace"
        case .normal:
            let files = configuration.options.files
            window.title = files.count == 1 ? (files[0] as NSString).lastPathComponent : "PicoVim"
            window.subtitle = Self.abbreviate(launchDirectory.path)
        }
        window.titlebarAppearsTransparent = true
        window.contentMinSize = NSSize(width: 400, height: 180)
        let host = EditorHost(editor: view, fileTabs: configuration.tabs.fileStrips)
        window.contentView = host
        window.delegate = self
        view.viewportChanged = { [weak session] size in session?.resize(to: size) }
        view.sendInput = { [weak session] keys in session?.input(keys) ?? false }
        view.nativeShortcuts = configuration.nativeShortcuts
        view.sendAction = { [weak session] action in session?.submit(action) ?? false }
        if mode == .normal {
            session.onTitle = { [weak self] title in self?.follow(title) }
        }
        if configuration.tabs.observesWorkspace {
            session.onWorkspace = { [weak host] model in host?.update(model) }
        }
        session.onEvent = { [weak self] in self?.handle($0) }
        if let privateBoard, let isolatedProfile {
            let check = ApplicationSmoke(
                root: isolatedProfile.root, board: privateBoard, tabs: configuration.tabs.observesWorkspace,
                files: configuration.tabs.fileStrips)
            smoke = check
            view.didDraw = { [weak self] screen in
                guard let self else { return }
                check.drew(screen, in: self.editorView)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    /// Neovim's working directory. Finder starts apps in /, so fall back to home.
    private var launchDirectory: URL {
        if let directory = configuration.options.directory, LaunchOptions.directoryExists(directory) {
            return URL(fileURLWithPath: directory, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    // MARK: - Title

    private func follow(_ title: EditorTitle) {
        let entered = title.path != current?.path
        current = title
        updateTitle()
        if entered && title.isFile && FileManager.default.fileExists(atPath: title.path) {
            onRecent(URL(fileURLWithPath: title.path))
        }
    }

    /// The file name, its folder, the proxy icon and the edited dot follow
    /// Neovim's current buffer. A 'titlestring' the user enabled wins for the text.
    private func updateTitle() {
        guard let window, let title = current else { return }
        window.isDocumentEdited = title.modified
        let name: String
        if title.isFile {
            name = (title.path as NSString).lastPathComponent
            window.subtitle = Self.abbreviate((title.path as NSString).deletingLastPathComponent)
            let exists = FileManager.default.fileExists(atPath: title.path)
            window.representedURL = exists ? URL(fileURLWithPath: title.path) : nil
        } else {
            switch title.kind {
            case "terminal": name = "Terminal"
            case _ where title.path.isEmpty: name = "[No Name]"
            default: name = (title.path as NSString).lastPathComponent
            }
            window.subtitle = Self.abbreviate(title.directory)
            window.representedURL = nil
        }
        window.title = neovimTitle.isEmpty ? name : neovimTitle
    }

    private static func abbreviate(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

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
            let configuration = configuration
            let arguments = configuration.options.neovimArguments
            let directory = launchDirectory
            session.start { size in
                let environment = await configuration.environment()
                return try await NeovimSession.launch(
                    executable: configuration.executable, arguments: arguments, environment: environment,
                    directory: directory, width: size.columns, height: size.rows)
            }
        }
    }

    // MARK: - Commands from the app

    /// Open files in this window's current split, as File ▸ Open does.
    func open(_ paths: [String]) {
        guard !configuration.options.mode.isolated else {
            NSSound.beep()
            return
        }
        for path in paths where !session.submit(.edit(.open(path))) {
            NSSound.beep()
            return
        }
        window?.makeKeyAndOrderFront(nil)
    }

    var typography: Typography {
        get { editorView.typography }
        set { editorView.typography = newValue }
    }

    func zoom(by points: Double?) {
        var next = editorView.typography
        next.zoom = points.map { max(-8, min(48, next.zoom + $0)) } ?? 0
        editorView.typography = next
    }

    var nativeShortcuts: Bool {
        get { editorView.nativeShortcuts }
        set { editorView.nativeShortcuts = newValue }
    }

    // MARK: - Window and session events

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
        switch event {
        case .closeRefused, .closeRequiresInput: closeCompleted(false)
        default: break
        }
        if let smoke, smoke.handled(event, in: editorView) { return }
        switch event {
        case .display(let screen):
            editorView.display(screen)
            if screen.frame.title != neovimTitle && configuration.options.mode == .normal {
                neovimTitle = screen.frame.title
                updateTitle()
            }
        case .operationFailed(let error):
            alert("Neovim could not complete the request", details: String(describing: error))
        case .closeRequiresInput:
            window?.makeFirstResponder(editorView)
        case .closeRefused(let error):
            alert(
                "Neovim is still open",
                details: "\(error)\n\nReturn to the editor, save any changes with :write and try closing again.")
        case .finished(let error):
            isolatedProfile = nil
            if smoke != nil {
                completeClose(status: 0)
                return
            }
            guard let error else {
                completeClose(status: 0)
                return
            }
            // A tool waiting on this window asked for Neovim's verdict. :cquit
            // is a deliberate answer, such as aborting a commit, not a failure.
            if !waiters.isEmpty, case NeovimError.exited(let status, false, _) = error {
                completeClose(status: Int(status))
                return
            }
            closeCompleted(false)
            failed(error)
        }
    }

    private func failed(_ error: Error) {
        let explanation: String
        var choose = false
        switch error as? NeovimError {
        case .executableNotFound?:
            choose = true
            explanation =
                "\(error)\n\nInstall Neovim with brew install neovim, choose its executable, or set it in PicoVim Settings."
        case .incompatible?:
            choose = true
            explanation = "\(error)\n\nUpdate Neovim or choose a compatible executable."
        default: explanation = "\(error)\n\nCheck the selected Neovim executable and its startup messages."
        }
        alert("Neovim session ended", details: explanation, terminal: true, choose: choose)
    }

    private func completeClose(status: Int) {
        window?.close()
        report(status)
        closeCompleted(true)
    }

    private func report(_ status: Int) {
        guard !reported else { return }
        reported = true
        onFinished(self, status)
    }

    private func alert(_ title: String, details: String, terminal: Bool = false, choose: Bool = false) {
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
        if choose { alert.addButton(withTitle: "Choose Neovim…") }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            if response == .alertSecondButtonReturn {
                self.chooseNeovim()
            } else if terminal {
                self.completeClose(status: 1)
            } else {
                self.window?.makeFirstResponder(self.editorView)
            }
        }
    }

    private func chooseNeovim() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose the nvim executable"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = true
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            // Open the replacement first. It takes over any waiting launcher,
            // and the app must not quit after this last window closes.
            if response == .OK, let url = panel.url { self.onChooseNeovim(self, url) }
            self.completeClose(status: 1)
        }
    }
}

extension LaunchOptions.Mode {
    /// Demo and smoke windows run disposable profiles.
    var isolated: Bool { self != .normal }
}
