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
    var look = WindowLook()
    /// From preferences. nil searches PATH, or honors PICOVIM_NVIM.
    var executable: URL?
    /// Join other PicoVim windows as macOS window tabs.
    var windowTabs = false
    /// Attach with ext_multigrid: PicoVim composes Neovim's windows.
    var multigrid = false
    /// Resolved just before launch, so a slow login shell never delays the window.
    var environment: @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment }
    /// Set when `environment` is the one remembered from last time: what has
    /// changed since, once the login shell has answered.
    var lateEnvironment: (@Sendable () async -> [RememberedEnvironment.Change])?
    /// A Neovim already attaching at this size, for the first window.
    var early: (size: GridSize, neovim: Task<NeovimSession, Error>)?
}

/// Cursor motion, translucency and keyboard choices that apply live.
struct WindowLook: Equatable {
    var cursorMotion = CursorMotion()
    var smoothScroll = false
    var particles = ParticleMode.off
    var floatShadows = true
    var windowAnimations = true
    var floatBlur = true
    var copyShine = true
    var opacity = 1.0
    var blur = true
    var background: Int?
    var optionKey = Preferences.OptionKey.off
    var notifications = true
    var problems = true
    var debugToolbar = true
    var prompts = true
    /// Breadcrumbs in the file strip; only with file strips.
    var breadcrumbs = false
    var scrollbars = false
    var sessions = false
    var drops = true
    var markdownPreview = true
    var blame = true
    var pickers = true
    var contextMenu = true
    /// Language items the right-click menu may add, when their surfaces are on.
    var references = true
    var languageCommands = true
    var folding = true
    var folderList = true
    var chats = true
    var completion = true
    var markdownOutline = true
    var zenMode = true
    /// The panels plugins' commands open in place of their own.
    var pluginPanels: Set<NativePanel> = []
    var lightbulb = true
    var stickyScope = false
    var indentGuides = false
    var colorPreviews = false
    var statusBar = false
    var diagnosticCallouts = false
    var minimap = false
    var terminalDrawer = false
    var keyHints = true
    /// Each split's encoding, line endings, indent and language; only with file strips.
    var fileStatus = true
    /// Neovim's command line, messages and confirm prompts, drawn natively.
    var commandLine = false
    var messages = false
    var dialogs = false
    var numberedPrompts = true
}

@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    private let colorPicker = ColorPicker()

    /// Opens the Mac colour panel on a colour ⌘-clicked in the editor.
    private func editColor(_ swatch: ColorSwatch) { colorPicker.edit(swatch) }
    private let backdrop = NSVisualEffectView()
    private var container: WindowContainer?
    private var external: ExternalScreenPresenter?
    private var keyHintsView: KeyHintsView?
    private var completionView: CompletionView?
    /// Neovim's own menu as last shown.
    private var popup: NeovimPopup?
    private var host: EditorHost?
    private var palette: CommandPalette?
    private var packages: PackagesPanel?
    private var history: NotificationsPanel?
    private var problemsPanel: ProblemsPanel?
    private var findBar: FindBar?
    private var goToFile: GoToFilePanel?
    private var findInFiles: FindInFilesPanel?
    /// The last file list, reused for a minute so ⌘P opens instantly.
    private var fileIndex: (directory: String, index: FileIndex, made: Date)?
    private var lastFind: FindQuery?
    private let problemBadge = ProblemBadge()
    private let blameLabel = BlameLabel()
    private var blameState = BlameState()
    /// Made for the first debug session.
    private var debugBar: DebugToolbar?
    private var appearanceWatch: NSKeyValueObservation?
    private var sourceControl: SourceControlPanel?
    private var symbolPanel: SymbolPanel?
    private var undoPanel: UndoHistoryPanel?
    private var referencesPanel: ReferencesPanel?
    private var callPanel: CallHierarchyPanel?
    private var sidebar: SidebarView?
    private var preview: MarkdownPreviewView?
    private var fileStrips = false
    private var choicePanel: ChoicePanel?
    private var promptPopover: PromptPopover?
    private var problemCounts = ProblemCounts()
    private var notices = NoticeCenter()
    private let toasts = NoticeOverlay()
    private let progress = ProgressBadge()
    private var noticeTimer: Task<Void, Never>?
    private let editorView: EditorView
    private let session: WindowSession
    private var isolatedProfile: Profile?
    private var smoke: ApplicationSmoke?
    let configuration: WindowConfiguration
    /// Launcher requests waiting for this window to close.
    var waiters: [String] = []
    /// Called with false when a close or quit is refused, true once closed.
    var closeCompleted: (Bool) -> Void = { _ in }
    /// Whether this window is closing because the app is quitting.
    var isQuitting: () -> Bool = { false }
    /// The window is gone. Carries Neovim's exit status for waiting launchers.
    var onFinished: (EditorWindowController, Int) -> Void = { _, _ in }
    /// The user picked a Neovim executable after a failed start.
    var onChooseNeovim: (EditorWindowController, URL) -> Void = { _, _ in }
    /// A file became current in this window, for Open Recent.
    var onRecent: (URL) -> Void = { _ in }
    /// Folders dropped on the window, each to open in a new window.
    var onOpenFolders: ([String]) -> Void = { _ in }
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
        window.tabbingIdentifier = "PicoVim"
        window.tabbingMode = configuration.windowTabs ? .preferred : .disallowed
        if mode == .normal {
            // The system's light or dark mode, as a terminal's colours tell terminal Neovim.
            appearanceWatch = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    let match = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
                    self?.session.systemDark = match == .darkAqua
                }
            }
        }
        switch mode {
        case .demo: window.title = "PicoVim Demo · Space to advance"
        case .smoke, .verify: window.title = "PicoVim · Disposable workspace"
        case .normal:
            let files = configuration.options.files
            window.title = files.count == 1 ? (files[0] as NSString).lastPathComponent : "PicoVim"
            window.subtitle = Self.abbreviate(launchDirectory.path)
            if let server = configuration.options.server { window.subtitle = "Attached · \(Self.abbreviate(server))" }
            if let profile = configuration.options.profile { window.subtitle = "\(profile) · \(window.subtitle)" }
        }
        window.titlebarAppearsTransparent = true
        window.contentMinSize = NSSize(width: 400, height: 180)
        fileStrips = configuration.tabs.fileStrips
        let host = EditorHost(editor: view, fileTabs: configuration.tabs.fileStrips)
        // Blur sits behind the editor and shows only through a translucent background.
        // The content fills the title bar too, so a translucent window paints
        // and clears it like the rest. AppKit leaves a clear title bar
        // undrawn, which smeared old titles over each other.
        window.styleMask.insert(.fullSizeContentView)
        let container = WindowContainer(host: host, backdrop: backdrop)
        container.frame = CGRect(origin: .zero, size: view.bounds.size)
        backdrop.blendingMode = .behindWindow
        backdrop.material = .underWindowBackground
        backdrop.state = .active
        backdrop.isHidden = true
        window.contentView = container
        window.setContentSize(
            NSSize(width: view.bounds.width, height: view.bounds.height + container.titleHeight))
        self.container = container
        self.host = host
        let external = ExternalScreenPresenter(container: container)
        external.input = { [weak session] keys in _ = session?.input(keys) }
        external.statusBarShowsMode = { [weak self] in self?.editorView.statusBarShowsMode ?? false }
        external.toast = { [weak self] messages in
            guard let self else { return }
            if messages.isEmpty {
                self.notices.dismiss(NoticeCenter.messageID)
            } else {
                self.notices.show(messages, at: Date())
            }
            self.showNotices()
        }
        external.editorFocus = { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
        self.external = external
        window.delegate = self
        view.viewportChanged = { [weak session] size in session?.resize(to: size) }
        view.sendInput = { [weak session] keys in session?.input(keys) ?? false }
        view.nativeShortcuts = configuration.nativeShortcuts
        view.backgroundChanged = { [weak self] _, opacity in self?.translucent(opacity) }
        apply(configuration.look)
        view.sendAction = { [weak session] action in session?.submit(action) ?? false }
        view.scrollRequested = { [weak session] window, top in session?.scroll(window: window, toTop: top) }
        view.terminalChosen = { [weak self] action in self?.terminal(action) }
        view.lightbulbClicked = { [weak self] in self?.runLanguage(.codeAction) }
        view.scopeChosen = { [weak session] window, line in session?.jumpToScope(window: window, line: line) }
        view.colorClicked = { [weak self] swatch, _ in self?.editColor(swatch) }
        colorPicker.write = { [weak session] swatch, expected, replacement, join in
            await session?.replaceColor(swatch, expected: expected, with: replacement, join: join) ?? false
        }
        view.folderEntryChosen = { [weak session] window, line, open in
            session?.chooseFolderEntry(window: window, line: line, open: open)
        }
        view.foldToggled = { [weak session] window, line, recursive in
            session?.toggleFold(window: window, line: line, recursive: recursive)
        }
        view.hunkRequested = { [weak self] window, lines, rect in self?.showHunk(window: window, lines: lines, at: rect)
        }
        view.breadcrumbChosen = { [weak self] index in
            guard let self, let symbols = self.symbolOutline?.symbols, symbols.indices.contains(index) else { return }
            let session = self.session
            Task { @MainActor [weak self] in
                if let error = await session.jump(to: symbols[index]) { self?.report(error) }
            }
        }
        if mode == .normal {
            session.onTitle = { [weak self] title in self?.follow(title) }
        }
        if configuration.tabs.observesWorkspace {
            session.onWorkspace = { [weak self, weak host] model in
                host?.update(model)
                self?.workspace = model
                self?.updateBreadcrumbs()
            }
        }
        session.onEvent = { [weak self] in self?.handle($0) }
        if mode != .verify {
            session.onNotice = { [weak self] notice in self?.receive(notice) }
            session.onReady = { [weak self] in
                self?.refreshMappedKeys()
                self?.reopenSession()
                let queued = self?.readyActions ?? []
                self?.readyActions = []
                for action in queued { _ = self?.session.submit(action) }
            }
            toasts.onDismiss = { [weak self] id in
                self?.notices.dismiss(id)
                self?.showNotices()
            }
            toasts.onOpen = { [weak self] id in
                guard let self else { return }
                // Neovim keeps its own messages; the rest are in our history.
                if id == NoticeCenter.messageID {
                    self.notices.dismiss(id)
                    self.showNotices()
                    self.showMessages()
                } else {
                    self.toggleNotifications()
                }
            }
            toasts.hoverChanged = { [weak self] _ in self?.showNotices() }
            progress.onClick = { [weak self] in self?.toggleNotifications() }
            problemBadge.onClick = { [weak self] in self?.toggleProblems() }
            problemBadge.isHidden = true
            container.addSubview(problemBadge)
            blameLabel.isHidden = true
            blameLabel.onClick = { [weak self] in self?.showBlameCommit() }
            container.addSubview(blameLabel)
            progress.isHidden = true
            container.addSubview(toasts)
            container.addSubview(progress)
            container.arrangeOverlays = { [weak self] in self?.layoutNotices() }
        }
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
    private var launchDirectory: URL { EarlyNeovim.directory(configuration.options) }

    // MARK: - Title

    private func follow(_ title: EditorTitle) {
        let entered = title.path != current?.path
        let moved = title.directory != current?.directory
        current = title
        if sidebarVisible {
            if title.isFile { sidebar?.follow(file: title.path) }
            // :cd changes what the Files tab lists.
            if moved && !title.directory.isEmpty && title.directory != sidebar?.root { reloadSidebarFiles() }
        }
        if let normal = title.normalBackground { editorView.neovimHasBackground = normal }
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
        if let profile = configuration.options.profile { window.subtitle = "\(profile) · \(window.subtitle)" }
        if configuration.options.server != nil { window.subtitle = "Attached · \(window.subtitle)" }
    }

    static func abbreviate(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// The cells that fit now, as Neovim is told when it attaches.
    var gridSize: GridSize { editorView.gridSize }

    func start() {
        LaunchTrace.mark("window created")
        if !PageTiming.enabled { showWindow(nil) }
        window?.makeFirstResponder(editorView)
        LaunchTrace.mark("window shown")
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
            // Start Neovim now, off the main thread, so it boots while the
            // window draws its first frame instead of after it.
            let size = configuration.early?.size ?? editorView.gridSize
            let pending = configuration.early?.neovim ?? EarlyNeovim.launch(configuration, size: size)
            if let late = configuration.lateEnvironment, configuration.options.server == nil {
                Task { [weak self] in
                    let changes = await late()
                    guard (try? await pending.value) != nil else { return }
                    await self?.session.adopt(changes)
                    LaunchTrace.mark("environment up to date")
                }
            }
            session.start { requested in
                let editor = try await pending.value
                // A resize while Neovim started is queued by the session; only
                // the initial size must match what Neovim was attached with.
                if requested != size { try? await editor.resize(width: requested.columns, height: requested.rows) }
                return editor
            }
        }
    }

    // MARK: - Commands from the app

    /// Open files in this window's current split, as File ▸ Open does.
    /// View ▸ Show Frame Times, for this window.
    var showsFrameTimes: Bool { editorView.showsFrameTimes }
    func toggleFrameTimes() { editorView.showsFrameTimes.toggle() }

    /// Runs `action` now, or once Neovim is ready in a window still starting.
    func submitWhenReady(_ action: EditorAction) {
        guard !configuration.options.mode.isolated else {
            NSSound.beep()
            return
        }
        if !session.submit(action) { readyActions.append(action) }
        window?.makeKeyAndOrderFront(nil)
    }
    private var readyActions: [EditorAction] = []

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

    var look: WindowLook {
        get { currentLook }
        set { apply(newValue) }
    }
    private var currentLook = WindowLook()

    private func apply(_ look: WindowLook) {
        var look = look
        // Breadcrumbs live in the file strip, so they need one.
        look.breadcrumbs = look.breadcrumbs && fileStrips
        currentLook = look
        editorView.cursorMotion = look.cursorMotion
        editorView.smoothScroll = look.smoothScroll
        editorView.particleMode = look.particles
        editorView.floatShadows = look.floatShadows
        editorView.windowAnimations = look.windowAnimations
        editorView.floatBlur = look.floatBlur
        editorView.copyShine = look.copyShine
        session.copyShine = look.copyShine
        editorView.optionKey = look.optionKey
        editorView.fallbackBackground = look.background
        editorView.opacity = look.opacity
        session.nativeNotifications = look.notifications
        session.nativeProblems = look.problems
        session.nativeDebug = look.debugToolbar
        session.nativePrompts = look.prompts
        editorView.fileStatusChanged =
            look.fileStatus && fileStrips
            ? { [weak self] window, change in self?.changeFileStatus(change, window: window) } : nil
        session.nativeCommandLine = look.commandLine
        session.nativeMessages = look.messages
        external?.dialogs = look.dialogs
        external?.numbered = look.numberedPrompts
        updateOutlineWatch()
        if !look.breadcrumbs { editorView.showBreadcrumbs([], in: nil) }
        session.nativeScrollbars = look.scrollbars
        editorView.viewportScrollbars = look.scrollbars
        session.nativeFolds = look.folding
        session.nativeFolders = look.folderList
        session.nativeChats = look.chats
        session.nativeCompletion = look.completion
        if !look.completion { showCompletion(nil) }
        if session.markdownOutline != look.markdownOutline {
            session.markdownOutline = look.markdownOutline
            reloadOutline()
        }
        session.nativeZen = look.zenMode
        if !look.zenMode { showZen(nil) }
        session.pluginPanels = look.pluginPanels
        session.nativeLightbulb = look.lightbulb
        session.nativeScope = look.stickyScope
        session.nativeIndentGuides = look.indentGuides
        session.nativeColors = look.colorPreviews
        session.nativeStatusBars = look.statusBar
        session.nativeCallouts = look.diagnosticCallouts
        session.nativeMinimap = look.minimap
        session.nativeTerminals = look.terminalDrawer
        if !look.terminalDrawer { editorView.showTerminals(TerminalDrawer()) }
        if !look.minimap { editorView.showMinimap(MinimapSnapshot()) }
        if !look.diagnosticCallouts { editorView.showCallouts(CalloutSnapshot()) }
        if !look.statusBar {
            editorView.showStatusBars([])
            external?.showMode()
        }
        if !look.colorPreviews { editorView.showColors(ColorSnapshot()) }
        if !look.indentGuides { editorView.showIndentGuides(IndentGuides()) }
        if !look.stickyScope { editorView.showScopes([]) }
        if !look.lightbulb { editorView.showLightbulb(nil) }
        session.nativeKeyHints = look.keyHints
        if !look.keyHints { showKeyHints(nil) }
        if !look.folding { editorView.showFolds([]) }
        if !look.folderList && !look.chats { editorView.showFolders(FolderSnapshot()) }
        editorView.acceptsDrops = look.drops && !configuration.options.mode.isolated
        editorView.contextClick =
            look.contextMenu && !configuration.options.mode.isolated
            ? { [weak self] row, column, point in self?.showContextMenu(row: row, column: column, at: point) } : nil
        editorView.openFolders = { [weak self] in self?.onOpenFolders($0) }
        session.nativeBlame = look.blame
        session.nativePickers = look.pickers
        if !look.pickers { pickerPanel?.close() }
        if !look.blame { showBlame(nil) }
        if !look.markdownPreview, preview != nil, container?.preview === preview { toggleMarkdownPreview() }
        session.sessionFile = look.sessions ? sessionFile : nil
        if !look.scrollbars { editorView.showScrollbars([]) }
        if !look.debugToolbar {
            _ = debugBar?.show(DebugState())
        }
        if !look.problems {
            problemCounts = ProblemCounts()
            layoutNotices()
        }
        translucent(look.opacity)
    }

    private func translucent(_ opacity: Double) {
        guard let window else { return }
        let clear = opacity < 1
        window.isOpaque = !clear
        window.hasShadow = true
        backdrop.isHidden = !(clear && currentLook.blur)
        container?.titleColor = editorView.canvasColor
        host?.canvas = editorView.canvasColor
        sidebar?.canvas = editorView.canvasColor
        preview?.canvas = editorView.canvasColor
        window.invalidateShadow()
        if !clear { editorView.needsDisplay = true }
    }

    private func showDebugBar(_ state: DebugState) {
        if debugBar == nil, state != DebugState(), let container {
            let bar = DebugToolbar()
            bar.isHidden = true
            bar.perform = { [weak self] action in
                Task { @MainActor in
                    guard let self, let error = await self.session.debug(action) else { return }
                    self.report("nvim-dap: \(error)")
                }
            }
            // Under the toasts and any open panel.
            container.addSubview(bar, positioned: .below, relativeTo: toasts)
            debugBar = bar
        }
        _ = debugBar?.show(state)
    }

    // MARK: - Command palette

    private var paletteCatalog: PaletteCatalog?

    /// Opens the palette, or closes it if it is already open.
    func togglePalette(appEntries: [PaletteEntry]) {
        if let palette {
            palette.close()
            return
        }
        closePanels()
        guard let container else { return }
        let palette = CommandPalette(entries: appEntries)
        self.palette = palette
        let session = session
        palette.complete = { line in await session.completeCommandLine(line) }
        palette.runLine = { [weak self] line in self?.runPalette(command: line) }
        palette.dismissed = { [weak self] in self?.palette = nil }
        palette.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
        // Neovim's entries arrive after the window opens, so the palette never
        // waits. Until they do, it has those of last time.
        let last = paletteCatalog
        if let last { palette.add(neovimEntries(last)) }
        Task { @MainActor [weak self, weak palette] in
            guard let self, let catalog = await session.paletteCatalog() else { return }
            self.paletteCatalog = catalog
            if catalog != last { palette?.add(self.neovimEntries(catalog)) }
        }
    }

    // MARK: - Notifications

    private func receive(_ notice: EditorNotice) {
        if case .select(let request) = notice {
            choose(request)
            return
        }
        if case .input(let request) = notice {
            ask(request)
            return
        }
        if case .line(let line) = notice {
            blame(line)
            return
        }
        if case .picker(let snapshot) = notice {
            showPicker(snapshot)
            return
        }
        if case .markdown(let snapshot) = notice {
            preview?.show(snapshot)
            return
        }
        if case .keyHints(let hints) = notice {
            showKeyHints(currentLook.keyHints && !hints.items.isEmpty ? hints : nil)
            return
        }
        if case .completion(let event) = notice {
            guard currentLook.completion else { return }
            switch event {
            case .menu(let menu): showCompletion(menu)
            case .closed: if completionView?.shown?.source == .plugin { showCompletion(nil) }
            case .documentation(let text): documentCompletion(text)
            case .scrollDocumentation(let lines): completionView?.documentation.scroll(lines: lines)
            }
            return
        }
        if case .zen(let zen) = notice {
            showZen(currentLook.zenMode && zen.active ? zen : nil)
            return
        }
        if case .open(let panel) = notice {
            guard currentLook.pluginPanels.contains(panel) else { return }
            switch panel {
            case .undoHistory: toggleUndoHistory()
            case .sourceControl: toggleSourceControl()
            }
            return
        }
        if case .terminals(let drawer) = notice {
            editorView.showTerminals(currentLook.terminalDrawer ? drawer : TerminalDrawer())
            return
        }
        if case .minimap(let snapshot) = notice {
            editorView.showMinimap(currentLook.minimap ? snapshot : MinimapSnapshot())
            return
        }
        if case .callouts(let snapshot) = notice {
            editorView.showCallouts(currentLook.diagnosticCallouts ? snapshot : CalloutSnapshot())
            return
        }
        if case .statusBars(let bars) = notice {
            editorView.showStatusBars(currentLook.statusBar ? bars : [])
            external?.showMode()
            return
        }
        if case .colors(let snapshot) = notice {
            editorView.showColors(currentLook.colorPreviews ? snapshot : ColorSnapshot())
            return
        }
        if case .indent(let guides) = notice {
            editorView.showIndentGuides(currentLook.indentGuides ? guides : IndentGuides())
            return
        }
        if case .scope(let snapshot) = notice {
            editorView.showScopes(currentLook.stickyScope ? snapshot.windows : [])
            return
        }
        if case .lightbulb(let bulb) = notice {
            editorView.showLightbulb(currentLook.lightbulb ? bulb : nil)
            return
        }
        if case .yank(let snapshot) = notice {
            editorView.showYank(snapshot.spans)
            return
        }
        if case .folders(let snapshot) = notice {
            editorView.showFolders(currentLook.folderList || currentLook.chats ? snapshot : FolderSnapshot())
            return
        }
        if case .folds(let snapshot) = notice {
            editorView.showFolds(currentLook.folding ? snapshot.windows : [], covers: snapshot.covers)
            return
        }
        if case .scroll(let snapshot) = notice {
            editorView.showScrollbars(currentLook.scrollbars ? snapshot.windows : [])
            return
        }
        if case .outline(let event) = notice {
            outlineEvent(event)
            return
        }
        if case .debug(let state) = notice {
            // A step or stop changes what the variables panel shows.
            debugPanel?.reload()
            guard look.debugToolbar else { return }
            showDebugBar(state)
            layoutNotices()
            return
        }
        if case .problems(let counts) = notice {
            guard look.problems else { return }
            problemCounts = counts
            layoutNotices()
            problemsPanel?.reload()
            return
        }
        notices.receive(notice, at: Date())
        // With the history open, new notifications appear there instead.
        if history != nil { notices.markRead() }
        showNotices()
    }

    private func showNotices() {
        notices.tick(at: Date(), pauseToasts: toasts.hovering)
        layoutNotices()
        history?.show(notices)
        noticeTimer?.cancel()
        guard let deadline = notices.nextDeadline(pauseToasts: toasts.hovering) else { return }
        noticeTimer = Task { @MainActor [weak self] in
            let delay = max(0.05, deadline.timeIntervalSinceNow)
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.showNotices()
        }
    }

    /// which-key's list, or nil to close the panel.
    private func showKeyHints(_ hints: KeyHints?) {
        guard let hints, let container else {
            keyHintsView?.removeFromSuperview()
            keyHintsView = nil
            return
        }
        let view = keyHintsView ?? KeyHintsView()
        view.choose = { [weak session] keys in _ = session?.input(keys) }
        view.show(hints, font: editorView.gridFont)
        if view.superview == nil { container.addSubview(view) }
        keyHintsView = view
        layoutNotices()
    }

    // MARK: - Completion

    private func showCompletion(_ menu: CompletionMenu?) {
        guard let menu, let container else {
            completionView?.documentation.removeFromSuperview()
            completionView?.removeFromSuperview()
            completionView = nil
            return
        }
        let view = completionView ?? CompletionView()
        if completionView == nil {
            view.choose = { [weak self, weak view] index in
                guard let source = view?.shown?.source else { return }
                self?.session.chooseCompletion(index, from: source)
            }
            view.scrolled = { [weak self] rows in self?.scrollCompletion(rows) }
            container.addSubview(view)
            container.addSubview(view.documentation)
            completionView = view
        }
        view.show(menu, font: editorView.gridFont)
        placeCompletion()
    }

    private func documentCompletion(_ text: String) {
        guard let completionView else { return }
        completionView.documentation.show(text)
        placeCompletion()
    }

    private func placeCompletion() {
        guard let container, let completionView, let menu = completionView.shown else { return }
        var anchor = container.convert(
            editorView.cellsRect(row: menu.row, column: menu.column, width: 1), from: editorView)
        if let byte = menu.commandByte, let field = external?.commandLineAnchor(byte: byte) { anchor = field }
        let top = container.titleHeight
        completionView.place(
            at: anchor,
            in: CGRect(x: 0, y: top, width: container.bounds.width, height: container.bounds.height - top))
    }

    /// The wheel over the menu: a plugin's items come from Neovim, which already
    /// sent all of its own.
    private func scrollCompletion(_ rows: Int) {
        guard let menu = completionView?.shown else { return }
        if menu.source == .plugin { return session.scrollCompletion(by: rows) }
        guard var popup else { return }
        popup = popup.unselected
        guard
            let scrolled = CompletionMenu(
                popup, row: menu.row, column: menu.column, commandByte: menu.commandByte, first: menu.first + rows)
        else {
            return
        }
        showCompletion(scrolled.selecting(self.popup?.selected))
    }

    private func showPopup(_ frame: Frame) {
        let next = currentLook.completion ? frame.external.popup : nil
        guard next != popup else { return }
        popup = next
        guard let next else {
            if completionView?.shown?.source == .neovim { showCompletion(nil) }
            return
        }
        let origin = frame.origin(ofGrid: next.grid)
        let row = next.grid == -1 ? max(0, frame.height - 1) : origin.row + next.row
        let previous = completionView?.shown
        let first = previous?.source == .neovim && previous?.total == next.items.count ? previous?.first ?? 0 : 0
        showCompletion(
            CompletionMenu(
                next, row: row, column: max(0, origin.column + next.column),
                commandByte: next.grid == -1 ? next.column : nil, first: first))
        documentCompletion(
            next.items.indices.contains(next.selected) ? next.items[next.selected].info : "")
    }

    // MARK: - Zen mode

    func toggleZen() { session.toggleZen() }

    private func showZen(_ zen: ZenMode?) {
        guard host?.zen != zen else { return }
        host?.zen = zen
        editorView.quiet = zen != nil
        container?.quiet = zen != nil
        for view in [problemBadge, blameLabel, progress] as [NSView] { view.alphaValue = zen == nil ? 1 : 0 }
        window?.titleVisibility = zen == nil ? .visible : .hidden
        if zen != nil { window?.makeFirstResponder(editorView) }
    }

    private func layoutNotices() {
        guard let container else { return }
        external?.layout()
        placeCompletion()
        if let keyHintsView {
            // Above Neovim's status line and command line, where which-key's
            // own popup sits.
            let row = editorView.cellSize.height
            keyHintsView.place(in: container.bounds, bottom: container.bounds.height - row * 2 - 8)
        }
        let top = container.titleHeight
        var below = top + 8
        if let findBar {
            let width = min(FindBar.width, max(0, container.bounds.width - 24))
            findBar.frame = CGRect(
                x: container.bounds.width - width - 12, y: top + 8, width: width, height: findBar.height)
            below = findBar.frame.maxY + 8
        }
        if let debugBar, !debugBar.isHidden {
            let width = debugBar.show(debugBar.state)
            debugBar.frame = CGRect(
                x: (container.bounds.width - width) / 2, y: top + 8, width: width, height: DebugToolbar.height)
        }
        let width = min(NoticeOverlay.width, max(0, container.bounds.width - 24))
        toasts.frame.size.width = width
        let height = toasts.show(notices.toastEntries)
        toasts.frame = CGRect(x: container.bounds.width - width - 12, y: below, width: width, height: height)
        // Problem counts and progress sit in the title bar at the right, so
        // they never cover text.
        let barHeight: CGFloat = top > 0 ? max(top, 28) : 24
        let barY: CGFloat = top > 0 ? 0 : 4
        var right = container.bounds.width - 12
        let counts = problemBadge.show(problemCounts)
        problemBadge.frame = CGRect(x: right - counts, y: barY, width: counts, height: barHeight)
        if counts > 0 { right -= counts + 14 }
        let needed = progress.show(notices)
        let room = max(0, container.bounds.width / 2 - 120 - (counts > 0 ? counts + 14 : 0))
        progress.frame = CGRect(x: right - min(needed, room), y: barY, width: min(needed, room), height: barHeight)
        if needed > 0 { right -= min(needed, room) + 14 }
        // Blame takes what is left of the right half, past the centred title.
        let blameRoom = max(0, right - container.bounds.width / 2 - 110)
        let blameWidth = min(blameLabel.idealWidth, blameRoom)
        blameLabel.isHidden = blameLabel.isEmpty || blameWidth < 90
        blameLabel.frame = CGRect(x: right - blameWidth, y: barY, width: blameWidth, height: barHeight)
    }

    // MARK: - Line blame

    /// Blames the line Neovim reports: saved files only, whole files at a
    /// time, read again when the file on disk changes.
    private func blame(_ line: CursorLine) {
        blameState.task?.cancel()
        guard currentLook.blame, !line.path.isEmpty, !line.modified, line.asideFor.isEmpty,
            line.path.hasPrefix("/")
        else {
            showBlame(nil)
            return
        }
        let file = URL(fileURLWithPath: line.path)
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let cached = blameState.files[line.path], cached.modified == modified {
            showBlame(cached.blame[line.line], root: cached.root)
            return
        }
        blameState.task = Task { @MainActor [weak self] in
            let folder = file.deletingLastPathComponent()
            let root: URL?
            if let known = self?.blameState.roots[folder.path] {
                root = known
            } else {
                root = await Git.root(of: folder)
                self?.blameState.roots[folder.path] = .some(root)
            }
            guard let root, !Task.isCancelled else {
                if !Task.isCancelled { self?.showBlame(nil) }
                return
            }
            if self?.blameState.emails[root.path] == nil {
                self?.blameState.emails[root.path] = .some(await Git.userEmail(in: root))
            }
            // Large files are left alone: blaming them takes seconds.
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size < 2_000_000, let blame = await Git.blame(file, in: root), !Task.isCancelled, let self else {
                if !Task.isCancelled { self?.showBlame(nil) }
                return
            }
            self.blameState.files[line.path] = (modified, root, blame)
            if self.blameState.files.count > 50 { self.blameState.files.removeAll() }
            self.showBlame(blame[line.line], root: root)
        }
    }

    private func showBlame(_ line: BlameLine?, root: URL? = nil) {
        let email = root.flatMap { blameState.emails[$0.path] ?? nil }
        blameState.shown = line.flatMap { line in root.map { (line, $0) } }
        if let line {
            blameLabel.show(BlameText.summary(line, you: email), detail: BlameText.detail(line))
        } else {
            blameLabel.show("", detail: "")
        }
        layoutNotices()
    }

    /// The shown line's commit in a popover under the blame.
    private func showBlameCommit() {
        guard let (line, root) = blameState.shown, !line.uncommitted else { return }
        Task { @MainActor [weak self] in
            guard let text = await Git.show(line.commit, in: root), let self else { return }
            self.blameLabel.present(text)
        }
    }

    // MARK: - Find

    /// Opens the find bar, or focuses it, seeded with a one-line Visual
    /// selection or the last search.
    func showFind(replace: Bool = false) {
        if let findBar {
            findBar.focus(seed: nil, replace: replace)
            return
        }
        guard let container else { return }
        let bar = FindBar()
        findBar = bar
        let session = session
        bar.run = { [weak self] query, action in
            self?.lastFind = query
            return await session.find(query, action)
        }
        bar.resized = { [weak self] in self?.layoutNotices() }
        bar.dismissed = { [weak self] in
            session.endFind()
            guard let self else { return }
            self.findBar = nil
            self.layoutNotices()
            self.window?.makeFirstResponder(self.editorView)
        }
        container.addSubview(bar)
        layoutNotices()
        let last = lastFind?.text
        Task { @MainActor [weak bar] in
            let selection = await session.beginFind()
            bar?.focus(seed: selection.isEmpty ? last : selection, replace: replace)
        }
    }

    /// ⌘G and ⇧⌘G: the bar's next or previous match, or the last search's
    /// when the bar is closed.
    func findAgain(forward: Bool) {
        if let findBar {
            if forward { findBar.findNext() } else { findBar.findPrevious() }
            return
        }
        guard let query = lastFind else { return NSSound.beep() }
        let session = session
        Task { @MainActor in
            let result = await session.find(query, forward ? .next : .previous)
            session.endFind()
            if result?.total == 0 { NSSound.beep() }
        }
    }

    // MARK: - Go to File and Find in Files

    private func closePanels() {
        palette?.close()
        packages?.close()
        history?.close()
        problemsPanel?.close()
        goToFile?.close()
        findInFiles?.close()
        sourceControl?.close()
        symbolPanel?.close()
        choicePanel?.close()
        referencesPanel?.close()
        callPanel?.close()
        undoPanel?.close()
        pickerPanel?.close()
        marksPanel?.close()
        helpPanel?.close()
        switcher?.close()
        spellingPanel?.close()
        harpoonPanel?.close()
        testsPanel?.close()
        debugPanel?.close()
        languageServersPanel?.close()
    }

    // MARK: - Language server

    /// Opens Go to Symbol for the file or the project, or closes it.
    func toggleSymbols(_ scope: SymbolPanel.Scope) {
        if let symbolPanel {
            symbolPanel.close()
            return
        }
        closePanels()
        guard let container else { return }
        let panel = SymbolPanel(scope: scope)
        symbolPanel = panel
        let session = session
        panel.load = { scope, query in
            switch scope {
            case .document: await session.documentSymbols()
            case .workspace: await session.workspaceSymbols(query)
            }
        }
        panel.choose = { [weak self] symbol in
            Task { @MainActor in
                guard let error = await session.jump(to: symbol) else { return }
                self?.report("Could not go to \(symbol.name): \(error)")
            }
        }
        panel.dismissed = { [weak self] in self?.symbolPanel = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
    }

    /// ⇧⌘R: every use of the symbol under the cursor.
    private var hunkPopover: HunkPopover?
    private var quickInfoPopover: QuickInfoPopover?

    /// ⌃⌘I: diagnostics, signature help and hover at the cursor.
    func showMessages() { session.showMessageHistory() }

    private func changeFileStatus(_ change: FileStatusChange, window: WindowID) {
        let session = session
        Task { @MainActor [weak self] in
            if let error = await session.changeFileStatus(change, window: window) { self?.report(error) }
        }
    }

    func showQuickInfo() {
        if let quickInfoPopover {
            quickInfoPopover.close()
            return
        }
        let session = session
        Task { @MainActor [weak self] in
            guard let info = await session.quickInfo(), let self else { return }
            guard self.quickInfoPopover == nil else { return }
            let popover = QuickInfoPopover(info) { [weak self] in self?.runLanguage(.codeAction) }
            popover.closed = { [weak self] in
                guard let self else { return }
                self.quickInfoPopover = nil
                self.window?.makeFirstResponder(self.editorView)
            }
            self.quickInfoPopover = popover
            popover.show(relativeTo: self.cursorAnchor, of: self.editorView)
        }
    }
    private var pickerPanel: PickerPanel?

    /// A Telescope, Snacks or mini.pick picker opened, changed or closed.
    private func showPicker(_ snapshot: PickerSnapshot) {
        if let panel = pickerPanel, panel.snapshot.buffer == snapshot.buffer {
            panel.show(snapshot)
            if snapshot.closed { panel.close() }
            return
        }
        guard !snapshot.closed, currentLook.pickers, let container else { return }
        closePanels()
        let panel = PickerPanel(snapshot)
        pickerPanel = panel
        let session = session
        let buffer = snapshot.buffer
        panel.setPrompt = { text in session.setPickerPrompt(text, buffer: buffer) }
        panel.select = { index in session.selectPickerEntry(index, buffer: buffer) }
        panel.sendKeys = { keys in session.sendPickerKeys(keys, buffer: buffer) }
        panel.abandon = { session.closePicker(buffer: buffer) }
        panel.dismissed = { [weak self] in self?.pickerPanel = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
    }

    /// A Git mark on the scrollbar was clicked: its hunk in a popover.
    private func showHunk(window: Int, lines: ClosedRange<Int>, at rect: CGRect) {
        let session = session
        Task { @MainActor [weak self] in
            guard let hunk = await session.gitHunk(window: window, near: lines), let self else { return }
            self.hunkPopover?.close()
            let popover = HunkPopover(hunk) { [weak self] choice in
                Task { @MainActor in
                    if let error = await session.perform(choice, on: hunk, in: window) { self?.report(error) }
                    if choice == .jump, let self { self.window?.makeFirstResponder(self.editorView) }
                }
            }
            self.hunkPopover = popover
            popover.show(relativeTo: rect, of: self.editorView)
        }
    }

    /// ⌥⇧⌘F: conform.nvim or the language server formats the file.
    func formatDocument() {
        let session = session
        Task { @MainActor [weak self] in
            guard let error = await session.formatDocument() else { return }
            self?.report(error)
        }
    }

    /// ⌥⌘Z: the current file's undo history.
    private var marksPanel: MarksPanel?
    private var helpPanel: HelpPanel?
    private var switcher: SwitcherPanel?
    private var spellingPanel: SpellingPanel?
    private var harpoonPanel: HarpoonPanel?
    private var testsPanel: TestsPanel?
    private var debugPanel: DebugPanel?
    /// Expressions the debugger panel watches, kept while the window is open.
    private var debugWatches: [String] = []
    private var languageServersPanel: LanguageServersPanel?

    /// ⌃⌘L: Neovim's language servers, with restart and stop.
    func toggleLanguageServers() {
        if let languageServersPanel {
            languageServersPanel.close()
            return
        }
        closePanels()
        guard let container else { return }
        let panel = LanguageServersPanel()
        languageServersPanel = panel
        let session = session
        panel.load = { await session.languageServers() }
        panel.run = { action in await session.languageServer(action) }
        panel.dismissed = { [weak self] in self?.languageServersPanel = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
    }

    /// ⇧⌘Y: the paused debug session's variables and call stack.
    func toggleDebugPanel() {
        if let debugPanel {
            debugPanel.close()
            return
        }
        closePanels()
        guard let container else { return }
        let panel = DebugPanel()
        debugPanel = panel
        let session = session
        panel.load = { await session.debugInspection() }
        panel.children = { reference in await session.debugVariables(reference) }
        panel.selectFrame = { id in await session.selectDebugFrame(id) }
        panel.breakpoints = { await session.debugBreakpoints() }
        panel.change = { change in await session.debugBreakpoint(change) }
        panel.evaluate = { expressions in await session.debugWatch(expressions) }
        panel.setValue = { name, container, expression, value in
            await session.debugSet(name: name, container: container, expression: expression, value: value)
        }
        panel.console = { tick in await session.debugConsole(since: tick) }
        panel.execute = { text in await session.debugExecute(text) }
        panel.expressions = debugWatches
        panel.expressionsChanged = { [weak self] in self?.debugWatches = $0 }
        panel.openFile = { [weak self] path, line in
            Task { @MainActor in
                guard let error = await session.open(path, line: line, column: 1) else { return }
                self?.report("Could not open \(path): \(error)")
            }
        }
        panel.dismissed = { [weak self] in self?.debugPanel = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
    }

    /// ⌃`: the terminal drawer; ⌃⇧`: a new terminal in it.
    func terminal(_ action: TerminalAction) {
        Task { [weak self] in
            guard let self else { return }
            if let error = await self.session.terminal(action) { self.report("Terminal: \(error)") }
        }
    }

    /// ⌃⌘T: neotest's tests.
    func toggleTests() {
        if let testsPanel {
            testsPanel.close()
            return
        }
        closePanels()
        guard let container else { return }
        let panel = TestsPanel()
        testsPanel = panel
        let session = session
        panel.load = { await session.testTree() }
        panel.run = { action in await session.test(action) }
        panel.dismissed = { [weak self] in self?.testsPanel = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
    }

    /// ⌥⌘P: Harpoon's pinned files.
    func toggleHarpoon() {
        if let harpoonPanel {
            harpoonPanel.close()
            return
        }
        closePanels()
        guard let container else { return }
        let panel = HarpoonPanel()
        harpoonPanel = panel
        let session = session
        panel.load = { await session.harpoonList() }
        panel.run = { [weak self] action in
            let error = await session.harpoon(action)
            if let error { self?.report("Harpoon: \(error)") }
            return error
        }
        panel.dismissed = { [weak self] in self?.harpoonPanel = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
    }

    func toggleSpelling() {
        if let spellingPanel {
            spellingPanel.close()
            return
        }
        closePanels()
        guard let container else { return }
        let panel = SpellingPanel()
        spellingPanel = panel
        let session = session
        panel.load = { await session.spellingReport() }
        panel.suggest = { word in await session.spellingSuggestions(word) }
        panel.reveal = { word, buffer in session.reveal(word, in: buffer) }
        panel.apply = { choice, word, buffer in await session.apply(choice, to: word, in: buffer) }
        panel.dismissed = { [weak self] in self?.spellingPanel = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
    }

    /// ⌃Tab: the recent files and jumps switcher. A second press while it is
    /// open moves down; with <C-Tab> mapped, or outside Normal mode, the key
    /// goes to Neovim.
    func showSwitcher() {
        if let switcher {
            switcher.advance(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1)
            return
        }
        let held = NSEvent.modifierFlags.contains(.control)
        let session = session
        Task { @MainActor [weak self] in
            guard let self, let places = await session.recentPlaces() else { return }
            if places.keyMapped {
                _ = session.input("<C-Tab>")
                return
            }
            guard let container = self.container, places.files.count + places.jumps.count > 0 else { return }
            self.closePanels()
            // Control may have been let go of while Neovim answered.
            let panel = SwitcherPanel(places, held: held && NSEvent.modifierFlags.contains(.control))
            self.switcher = panel
            panel.open = { [weak self] row in
                Task { @MainActor in
                    let error: String?
                    switch row {
                    case .file(let file): error = await session.open(recent: file)
                    case .jump(let jump): error = await session.jump(by: jump.offset)
                    case .header: error = nil
                    }
                    if let error { self?.report("Could not open it: \(error)") }
                }
            }
            panel.dismissed = { [weak self] in self?.switcher = nil }
            panel.present(in: container) { [weak self] in
                guard let self else { return }
                self.window?.makeFirstResponder(self.editorView)
            }
        }
    }

    func toggleHelp() {
        if let helpPanel {
            helpPanel.close()
            return
        }
        closePanels()
        guard let container else { return }
        let panel = HelpPanel()
        helpPanel = panel
        let session = session
        panel.load = { await session.helpTopics() }
        panel.choose = { [weak self] topic, beside in
            Task {
                if let error = await session.help(topic.tag, beside: beside) { self?.report(error) }
            }
        }
        panel.dismissed = { [weak self] in self?.helpPanel = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
    }

    func toggleMarks() {
        if let marksPanel {
            marksPanel.close()
            return
        }
        closePanels()
        guard let container else { return }
        let panel = MarksPanel()
        marksPanel = panel
        let session = session
        panel.load = { await session.marksAndRegisters() }
        panel.jump = { [weak self] name in
            let error = await session.markAction("jump", name)
            if let error { self?.report("Could not jump to mark \(name): \(error)") }
            return error
        }
        panel.change = { [weak self] name in
            let error = await session.markAction("change", name)
            if let error { self?.report("Could not go to that change: \(error)") }
            return error
        }
        panel.put = { [weak self] name in
            let error = await session.markAction("put", name)
            if let error { self?.report("Could not put register \(name): \(error)") }
            return error
        }
        panel.delete = { name in await session.markAction("delete", name) }
        panel.dismissed = { [weak self] in self?.marksPanel = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
    }

    func toggleUndoHistory() {
        if let undoPanel {
            undoPanel.close()
            return
        }
        closePanels()
        guard let container else { return }
        let panel = UndoHistoryPanel()
        undoPanel = panel
        let session = session
        panel.load = { await session.undoHistory() }
        panel.jump = { sequence, buffer in await session.undo(to: sequence, in: buffer) }
        panel.dismissed = { [weak self] in self?.undoPanel = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
    }

    func toggleReferences() {
        if let referencesPanel {
            referencesPanel.close()
            return
        }
        closePanels()
        guard let container else { return }
        let panel = ReferencesPanel()
        referencesPanel = panel
        let session = session
        panel.load = { await session.references() }
        panel.choose = { [weak self] reference in self?.jump(to: reference) }
        panel.sendToQuickfix = { matches, title in session.sendToQuickfix(matches, title: title) }
        panel.dismissed = { [weak self] in self?.referencesPanel = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
    }

    /// ⌃⌘H: callers and callees of the function at the cursor.
    func toggleCallHierarchy() {
        if let callPanel {
            callPanel.close()
            return
        }
        closePanels()
        guard let container else { return }
        let panel = CallHierarchyPanel()
        callPanel = panel
        let session = session
        panel.prepare = { await session.prepareCalls() }
        panel.expand = { direction, id in await session.calls(direction, of: id) }
        panel.choose = { [weak self] reference in self?.jump(to: reference) }
        panel.dismissed = { [weak self] in self?.callPanel = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
    }

    private func jump(to reference: Reference) {
        let session = session
        Task { @MainActor [weak self] in
            guard let error = await session.jump(to: reference) else { return }
            self?.report("Could not open \(reference.match.path): \(error)")
        }
    }

    /// ⌘. and ⌥⌘R: Neovim's own code action and rename.
    /// Neovim's right-click menu as a native menu at `point`; the click goes
    /// to Neovim instead when it says so ('mousemodel', a mapping).
    private func showContextMenu(row: Int, column: Int, at point: CGPoint) {
        let session = session
        Task { @MainActor [weak self] in
            guard let menu = await session.contextMenu(row: row, column: column) else {
                self?.editorView.sendRightClick(row: row, column: column)
                return
            }
            guard let self, self.window != nil else { return }
            let look = self.currentLook
            let chooser = NativeContextMenu()
            let result = withExtendedLifetime(chooser) {
                chooser.choose(
                    menu, references: look.references, commands: look.languageCommands, at: point, in: self.editorView)
            }
            switch result {
            case .neovim(let choice)?:
                if let error = await session.runContext(choice, in: menu) { self.report(error) }
            case .references?: self.toggleReferences()
            case .rename?: self.runLanguage(.rename)
            case .codeActions?: self.runLanguage(.codeAction)
            case nil: _ = await session.runContext(.cancel, in: menu)
            }
        }
    }

    func runLanguage(_ command: LanguageCommand) {
        let session = session
        Task { @MainActor [weak self] in
            guard let error = await session.run(command) else { return }
            self?.report(error)
        }
    }

    /// Where a menu or field for the cursor should appear, in the editor view.
    private var cursorAnchor: CGRect {
        if let rect = editorView.cursorRect { return rect }
        let bounds = editorView.bounds
        return CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
    }

    private func choose(_ request: SelectRequest) {
        let session = session
        guard look.prompts, let container, window != nil else { return session.answer(request, index: nil) }
        if request.items.count > 30 || request.items.contains(where: { $0.count > 120 }) {
            closePanels()
            let panel = ChoicePanel(request)
            choicePanel = panel
            panel.answered = { index in session.answer(request, index: index) }
            panel.dismissed = { [weak self] in self?.choicePanel = nil }
            panel.present(in: container) { [weak self] in
                guard let self else { return }
                self.window?.makeFirstResponder(self.editorView)
            }
            return
        }
        let anchor = cursorAnchor
        let point = CGPoint(x: anchor.minX, y: editorView.isFlipped ? anchor.maxY + 2 : anchor.minY - 2)
        // After this notice returns, so the menu's own event loop runs freely.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return session.answer(request, index: nil) }
            // Menu items hold their target weakly: keep the chooser alive while its menu is open.
            let chooser = ChoiceMenu()
            let index = withExtendedLifetime(chooser) { chooser.choose(request, at: point, in: self.editorView) }
            session.answer(request, index: index)
            self.window?.makeFirstResponder(self.editorView)
        }
    }

    private func ask(_ request: InputRequest) {
        let session = session
        guard look.prompts, window != nil else { return session.answer(request, text: nil) }
        if let word = request.word {
            let field = InlinePromptField(request) { [weak self] text in
                session.answer(request, text: text)
                if let self { self.window?.makeFirstResponder(self.editorView) }
            }
            let rect = editorView.cellsRect(row: word.row, column: word.column, width: word.width)
            field.show(
                over: rect, cells: word.width, in: editorView, font: editorView.gridFont, cell: editorView.cellSize)
            return
        }
        promptPopover = PromptPopover(request) { [weak self] text in
            session.answer(request, text: text)
            self?.promptPopover = nil
            if let self { self.window?.makeFirstResponder(self.editorView) }
        }
        promptPopover?.show(at: cursorAnchor, in: editorView)
    }

    /// Opens Source Control, or closes it.
    func toggleSourceControl() {
        if let sourceControl {
            sourceControl.close()
            return
        }
        closePanels()
        guard let container else { return }
        let panel = SourceControlPanel()
        sourceControl = panel
        let session = session
        panel.load = {
            guard let context = await session.searchContext() else { return nil }
            // Git answers for the whole repository from any folder in it.
            let directory = URL(fileURLWithPath: context.directory)
            async let root = Git.root(of: directory)
            async let status = Git.status(directory)
            guard let root = await root, let status = await status else { return nil }
            return (root, status)
        }
        panel.openFile = { [weak self] url in
            Task { @MainActor in
                guard let error = await session.open(url.path) else { return }
                self?.report("Could not open \(url.lastPathComponent): \(error)")
            }
        }
        panel.showCommit = { [weak self] hash, root in
            Task { @MainActor in
                guard let error = await session.showCommit(hash, root: root.path) else { return }
                self?.report("Could not show commit \(hash.prefix(8)): \(error)")
            }
        }
        panel.diff = { [weak self] path, root, staged in
            Task { @MainActor in
                guard let error = await session.diff(path, root: root.path, staged: staged) else { return }
                self?.report("Could not diff \(path): \(error)")
            }
        }
        panel.hunk = { [weak self] action in
            Task { @MainActor in
                guard let error = await session.hunk(action) else { return }
                self?.report("Could not \(action.rawValue) the hunk: \(error)")
            }
        }
        panel.colors = { path, text, rows in await session.syntaxColors(path: path, text: text, rows: rows) }
        panel.changed = { session.gitChanged() }
        panel.dismissed = { [weak self] in self?.sourceControl = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
        Task { @MainActor [weak panel] in
            let plugin = await session.hunkPlugin()
            panel?.hunkPlugin = plugin
        }
    }

    /// Opens Go to File, or closes it.
    func toggleGoToFile() {
        if let goToFile {
            goToFile.close()
            return
        }
        closePanels()
        guard let container else { return }
        let panel = GoToFilePanel()
        goToFile = panel
        let session = session
        panel.open = { [weak self] path, split in
            Task { @MainActor in
                guard let error = await session.open(path, split: split) else { return }
                self?.report("Could not open \(path): \(error)")
            }
        }
        panel.dismissed = { [weak self] in self?.goToFile = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
        Task { @MainActor [weak self, weak panel] in
            guard let context = await session.searchContext(), let self else { return }
            let directory = context.directory
            var index: FileIndex
            if let cached = self.fileIndex, cached.directory == directory, cached.made.timeIntervalSinceNow > -60 {
                index = cached.index
            } else {
                index = await Task.detached(priority: .userInitiated) {
                    await FileIndex.list(URL(fileURLWithPath: directory))
                }.value
                self.fileIndex = (directory, index, Date())
            }
            let recent = context.recent
            let paths = index.paths
            let matcher = await Task.detached(priority: .userInitiated) {
                FileMatcher(paths: paths, recent: recent)
            }.value
            var note = ""
            if index.truncated { note = "first \(paths.count) files" }
            if index.source == "walk" { note = "install ripgrep or use git to honour .gitignore" }
            panel?.load(matcher, note: note)
        }
    }

    /// Opens Find in Files, or focuses it, seeded with a one-line Visual
    /// selection.
    func showFindInFiles() {
        if let findInFiles {
            findInFiles.window?.makeFirstResponder(findInFiles)
            return
        }
        closePanels()
        guard let container else { return }
        let panel = FindInFilesPanel()
        findInFiles = panel
        let session = session
        panel.search = { options in
            guard let context = await session.searchContext() else { return nil }
            var options = options
            if options.caseSensitive == nil { options.caseSensitive = context.caseSensitive }
            let root = URL(fileURLWithPath: context.directory)
            return await WorkspaceSearch.run(options, in: root)
        }
        panel.openMatch = { [weak self] match in
            Task { @MainActor in
                guard let error = await session.open(match.path, line: match.line, column: match.column) else { return }
                self?.report("Could not open \(match.path): \(error)")
            }
        }
        panel.sendToQuickfix = { matches, title in session.sendToQuickfix(matches, title: title) }
        panel.replace = { matches, options, text in
            let pattern = FindQuery(
                options.text, matchCase: options.caseSensitive == true, wholeWord: options.wholeWord
            )
            .pattern
            let outcome = await session.replace(in: matches, pattern: pattern, with: text)
            if !outcome.error.isEmpty { return "Replace failed: \(outcome.error)" }
            return
                "Changed \(outcome.files) file\(outcome.files == 1 ? "" : "s"), not saved · :wa writes them, u undoes"
        }
        panel.dismissed = { [weak self] in self?.findInFiles = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
        Task { @MainActor [weak panel] in
            let selection = await session.beginFind()
            session.endFind()
            panel?.seed(selection)
        }
    }

    /// Opens the Problems panel, or closes it.
    func toggleProblems() {
        if let problemsPanel {
            problemsPanel.close()
            return
        }
        closePanels()
        guard let container else { return }
        let panel = ProblemsPanel()
        problemsPanel = panel
        let session = session
        panel.load = { mode, early in await session.problemSnapshot(troubleMode: mode, early: early) }
        panel.jump = { [weak self] problem in
            Task { @MainActor in
                guard let error = await session.jump(to: problem) else { return }
                self?.report("Could not open the problem: \(error)")
            }
        }
        panel.openCommand = { [weak self] command in self?.runPalette(command: command) }
        panel.dismissed = { [weak self] in self?.problemsPanel = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
    }

    /// A short warning: a toast when notifications are native, else a beep.
    private func report(_ message: String) {
        guard look.notifications else { return NSSound.beep() }
        receive(.notification(.init(message: message, level: .warn, title: "PicoVim")))
    }

    /// Opens the notification history, or closes it.
    func toggleNotifications() {
        if let history {
            history.close()
            return
        }
        closePanels()
        guard let container else { return }
        let panel = NotificationsPanel()
        history = panel
        notices.markRead()
        panel.onClear = { [weak self] in
            self?.notices.clearHistory()
            self?.showNotices()
        }
        panel.openCommand = { [weak self] command in self?.runPalette(command: command) }
        panel.dismissed = { [weak self] in self?.history = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
        showNotices()
    }

    // MARK: - Packages

    /// Opens the Packages panel at `section`, or closes it if it is already open there.
    func togglePackages(_ section: PackageList.Section = .plugins) {
        if let packages {
            packages.close()
            return
        }
        closePanels()
        guard let container else { return }
        let panel = PackagesPanel()
        packages = panel
        let session = session
        panel.load = { tools in await session.packageSnapshot(tools: tools) }
        panel.run = { action in session.runPackage(action) { NSSound.beep() } }
        panel.openCommand = { [weak self] command in self?.runPalette(command: command) }
        panel.dismissed = { [weak self] in self?.packages = nil }
        panel.present(in: container) { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
        if section != .plugins { panel.select(section) }
    }

    func runPalette(command: String? = nil, mapping: String? = nil) {
        let ok = session.runPalette(command: command, mapping: mapping) {
            NSSound.beep()
        }
        if !ok { NSSound.beep() }
    }

    private func neovimEntries(_ catalog: PaletteCatalog) -> [PaletteEntry] {
        var result: [PaletteEntry] = []
        let commands = Set(catalog.entries.filter { $0.kind == .command }.map(\.name))
        func command(_ title: String, _ line: String, _ group: PaletteEntry.Group = .neovim, keywords: String = "")
            -> PaletteEntry
        {
            PaletteEntry(title: title, detail: ":" + line, group: group, keywords: keywords) { [weak self] in
                self?.runPalette(command: line)
            }
        }
        // Configuration. Paths never pass through Ex parsing as text.
        if !catalog.configFile.isEmpty {
            result.append(
                command(
                    "Edit Neovim Config", "execute 'edit' fnameescape($MYVIMRC)",
                    keywords: "init.lua vimrc settings open"))
        }
        result.append(
            command(
                "Browse Config Folder", "execute 'edit' fnameescape(stdpath('config'))",
                keywords: "nvim dotfiles lua"))
        if commands.contains("Telescope") {
            result.append(
                command(
                    "Find File in Config",
                    "lua require('telescope.builtin').find_files({cwd = vim.fn.stdpath('config')})",
                    keywords: "telescope dotfiles"))
        }
        if !catalog.configDirectory.isEmpty {
            let folder = URL(fileURLWithPath: catalog.configDirectory, isDirectory: true)
            result.append(
                PaletteEntry(
                    title: "Reveal Config in Finder", detail: Self.abbreviate(folder.path), group: .neovim,
                    keywords: "dotfiles show"
                ) {
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                })
        }
        // Workspaces are Neovim tab pages, with or without the native strip.
        result.append(
            PaletteEntry(title: "New Workspace", detail: ":tabnew", group: .app, keywords: "tab create") {
                [weak self] in
                if self?.session.submit(.workspace(.create)) != true { NSSound.beep() }
            })
        result.append(command("Next Workspace", "tabnext", .app, keywords: "tab switch"))
        result.append(command("Previous Workspace", "tabprevious", .app, keywords: "tab switch"))
        result.append(command("Close Workspace", "tabclose", .app, keywords: "tab"))
        result.append(command("Check Health", "checkhealth", keywords: "diagnose doctor"))
        result.append(command("Show Messages", "messages", keywords: "errors log notifications"))
        result.append(command("LSP Status", "checkhealth vim.lsp", keywords: "language server info"))
        result.append(command("Neovim Version", "version"))

        // Plugin managers that this configuration actually has.
        if commands.contains("Lazy") {
            for (title, line) in [
                ("Lazy: Open", "Lazy"), ("Lazy: Sync Plugins", "Lazy sync"), ("Lazy: Update Plugins", "Lazy update"),
                ("Lazy: Check for Updates", "Lazy check"), ("Lazy: Clean Unused", "Lazy clean"),
                ("Lazy: Profile Startup", "Lazy profile"), ("Lazy: Health", "Lazy health"),
            ] {
                result.append(command(title, line, .plugins, keywords: "plugins package manager lazy.nvim"))
            }
        }
        if commands.contains("Mason") {
            result.append(command("Mason: Open", "Mason", .plugins, keywords: "lsp servers formatters install"))
            if commands.contains("MasonUpdate") {
                result.append(command("Mason: Update Registries", "MasonUpdate", .plugins))
            }
            if commands.contains("MasonLog") { result.append(command("Mason: Log", "MasonLog", .plugins)) }
        }
        if commands.contains("PackerSync") {
            for (title, line) in [
                ("Packer: Sync Plugins", "PackerSync"), ("Packer: Status", "PackerStatus"),
                ("Packer: Compile", "PackerCompile"), ("Packer: Clean", "PackerClean"),
            ] where commands.contains(line) {
                result.append(command(title, line, .plugins, keywords: "plugins package manager packer.nvim"))
            }
        }
        if commands.contains("PaqSync") {
            result.append(command("Paq: Sync Plugins", "PaqSync", .plugins, keywords: "plugins package manager"))
        }
        if catalog.hasPack {
            result.append(
                command("vim.pack: Update Plugins", "lua vim.pack.update()", .plugins, keywords: "plugins builtin"))
        }
        if commands.contains("TSUpdate") {
            result.append(command("Treesitter: Update Parsers", "TSUpdate", .plugins, keywords: "syntax"))
        }

        // Every user command and normal-mode mapping.
        for entry in catalog.entries {
            switch entry.kind {
            case .command:
                result.append(
                    PaletteEntry(title: ":" + entry.name, detail: entry.definition, group: .command) { [weak self] in
                        self?.runPalette(command: entry.name)
                    })
            case .mapping:
                // A described mapping reads by its description; others by their keys.
                let named = !entry.detail.isEmpty
                result.append(
                    PaletteEntry(
                        title: named ? entry.detail : entry.name, detail: named ? entry.name : entry.definition,
                        group: .mapping, keywords: named ? entry.name : ""
                    ) { [weak self] in
                        self?.runPalette(mapping: entry.name)
                    })
            }
        }
        return result
    }

    var typography: Typography {
        get { editorView.typography }
        set { editorView.typography = newValue }
    }

    func zoom(by points: Double?) { editorView.zoom(by: points) }

    var nativeShortcuts: Bool {
        get { editorView.nativeShortcuts }
        set { editorView.nativeShortcuts = newValue }
    }

    /// Asks Neovim which of PicoVim's ⌘ shortcuts the user mapped, so those
    /// keys reach the mapping instead of the menu: your configuration wins.
    func refreshMappedKeys() {
        let keys = MenuKeys.notations(in: NSApp.mainMenu)
        let session = session
        Task { @MainActor [weak self] in
            let mapped = await session.mappedKeys(keys)
            self?.editorView.mappedCommandKeys = mapped
        }
    }

    // MARK: - Sidebar

    /// ⌘B: shows the sidebar and focuses it; when it already has focus,
    /// hides it; when it is open but the editor has focus, focuses it.
    func toggleSidebar() {
        if let sidebar, container?.sidebar === sidebar {
            if window?.firstResponder === sidebar.outline {
                hideSidebar()
            } else {
                window?.makeFirstResponder(sidebar.outline)
            }
            return
        }
        showSidebar(nil)
    }

    /// Shows the sidebar on `tab` (or the last one) and focuses it.
    func showSidebar(_ tab: SidebarView.Tab?) {
        let sidebar = self.sidebar ?? makeSidebar()
        if let tab { sidebar.show(tab) }
        if container?.sidebar !== sidebar {
            container?.sidebarWidth = Self.sidebarWidth
            container?.sidebar = sidebar
            sidebar.canvas = editorView.canvasColor
            updateOutlineWatch()
            if let current, current.isFile { sidebar.follow(file: current.path) }
            reloadSidebarFiles()
        }
        window?.makeFirstResponder(sidebar.outline)
    }

    private func hideSidebar() {
        guard container?.sidebar != nil else { return }
        container?.sidebar = nil
        updateOutlineWatch()
        filesTask?.cancel()
        window?.makeFirstResponder(editorView)
    }

    private var sidebarVisible: Bool { sidebar != nil && container?.sidebar === sidebar }

    /// Neovim reports buffer changes and cursor moves while the sidebar is
    /// open or breadcrumbs are on, and only then.
    private func updateOutlineWatch() {
        session.nativeOutline = sidebarVisible || currentLook.breadcrumbs
    }

    /// Shared by every window and kept between launches.
    // MARK: Markdown preview

    /// Shows the preview beside the editor, or hides it.
    func toggleMarkdownPreview() {
        if let preview, container?.preview === preview {
            container?.preview = nil
            session.nativeMarkdown = false
            return
        }
        let preview = self.preview ?? makePreview()
        container?.previewWidth = Self.previewWidth
        container?.preview = preview
        preview.canvas = editorView.canvasColor
        session.nativeMarkdown = true
    }

    private func makePreview() -> MarkdownPreviewView {
        let preview = MarkdownPreviewView()
        self.preview = preview
        preview.close = { [weak self] in self?.toggleMarkdownPreview() }
        preview.resized = { [weak self] width in
            let width = min(max(width, 240), 900)
            Self.previewWidth = width
            self?.container?.previewWidth = width
        }
        preview.openLink = { [weak self] url in self?.openPreviewLink(url) }
        return preview
    }

    /// Web and mail links go to their apps; a local file opens in Neovim.
    private func openPreviewLink(_ url: URL) {
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto":
            NSWorkspace.shared.open(url)
        case "file":
            if FileManager.default.fileExists(atPath: url.path) {
                open([url.path])
                window?.makeFirstResponder(editorView)
            } else {
                report("No file at \(url.path)")
            }
        default:
            NSSound.beep()
        }
    }

    private static var previewWidth: CGFloat {
        get {
            let stored = UserDefaults.standard.double(forKey: "PreviewWidth")
            return stored > 0 ? CGFloat(stored) : 420
        }
        set { UserDefaults.standard.set(Double(newValue), forKey: "PreviewWidth") }
    }

    private static var sidebarWidth: CGFloat {
        get {
            let stored = UserDefaults.standard.double(forKey: "SidebarWidth")
            return stored > 0 ? CGFloat(stored) : 240
        }
        set { UserDefaults.standard.set(Double(newValue), forKey: "SidebarWidth") }
    }

    private func makeSidebar() -> SidebarView {
        let sidebar = SidebarView()
        self.sidebar = sidebar
        sidebar.focusEditor = { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editorView)
        }
        sidebar.resized = { [weak self] width in
            let width = min(max(width, 160), 560)
            Self.sidebarWidth = width
            self?.container?.sidebarWidth = width
        }
        sidebar.tabChanged = { [weak self] tab in
            guard tab == .outline, let self else { return }
            // Breadcrumbs may already hold this buffer's symbols.
            if let symbolResult = self.symbolResult {
                self.sidebar?.showSymbols(symbolResult, cursorLine: self.outlineLine)
            } else {
                self.reloadOutline()
            }
        }
        sidebar.jump = { [weak self] symbol, focus in
            guard let self else { return }
            let session = self.session
            Task { @MainActor [weak self] in
                if let error = await session.jump(to: symbol) { self?.report(error) }
                if focus, let self { self.window?.makeFirstResponder(self.editorView) }
            }
        }
        sidebar.fileAction = { [weak self] action in self?.perform(action) }
        return sidebar
    }

    private var filesTask: Task<Void, Never>?
    private var outlineTask: Task<Void, Never>?
    private var outlineBuffer = -1
    private var outlineLine = 0

    /// Reads the file list (reusing Go to File's for a minute unless
    /// `fresh`) and Git status for Neovim's working directory.
    private func reloadSidebarFiles(fresh: Bool = false) {
        guard let sidebar, sidebarVisible else { return }
        filesTask?.cancel()
        let session = session
        filesTask = Task { @MainActor [weak self, weak sidebar] in
            guard let context = await session.searchContext(), let self else {
                sidebar?.showFilesError("Neovim is not ready")
                return
            }
            let directory = context.directory
            // Git answers while the files are listed.
            async let marks = Self.marks(in: directory)
            let index = await self.files(in: directory, fresh: fresh)
            guard !Task.isCancelled else { return }
            let paths = index.paths
            let tree = await Task.detached(priority: .userInitiated) { FileTree(paths: paths) }.value
            guard !Task.isCancelled, let sidebar else { return }
            var note = index.truncated ? "first \(paths.count)" : ""
            if index.source == "walk" { note = "install ripgrep or use git to honour .gitignore" }
            sidebar.showFiles(tree, root: directory, note: note)
            let found = await marks
            guard !Task.isCancelled else { return }
            sidebar.showMarks(found)
        }
    }

    private func reloadMarks(in directory: String) async {
        let marks = await Self.marks(in: directory)
        guard !Task.isCancelled else { return }
        sidebar?.showMarks(marks)
    }

    private nonisolated static func marks(in directory: String) async -> FileMarks {
        await Task.detached(priority: .userInitiated) { () -> FileMarks in
            let folder = URL(fileURLWithPath: directory)
            async let root = Git.root(of: folder)
            async let status = Git.status(folder)
            guard let root = await root, let status = await status else { return FileMarks() }
            return FileMarks(status, gitRoot: root.path, root: directory)
        }.value
    }

    private func files(in directory: String, fresh: Bool) async -> FileIndex {
        if !fresh, let cached = fileIndex, cached.directory == directory, cached.made.timeIntervalSinceNow > -60 {
            return cached.index
        }
        let index = await Task.detached(priority: .userInitiated) {
            await FileIndex.list(URL(fileURLWithPath: directory))
        }.value
        fileIndex = (directory, index, Date())
        return index
    }

    /// The current buffer's symbols, shared by the Outline tab and the
    /// breadcrumbs; nil until read, and cleared on entering another buffer.
    private var symbolResult: SymbolResult?
    private var symbolOutline: SymbolOutline?
    private var workspace: WorkspaceProjection?

    private var outlineWanted: Bool {
        (sidebarVisible && sidebar?.tab == .outline) || currentLook.breadcrumbs
    }

    private func reloadOutline() {
        guard outlineWanted else { return }
        outlineTask?.cancel()
        let session = session
        outlineTask = Task { @MainActor [weak self] in
            let result = await session.documentSymbols()
            guard !Task.isCancelled, let self else { return }
            self.symbolResult = result
            self.symbolOutline = SymbolOutline(result.symbols)
            if self.sidebarVisible, self.sidebar?.tab == .outline {
                self.sidebar?.showSymbols(result, cursorLine: self.outlineLine)
            }
            self.updateBreadcrumbs()
        }
    }

    private func outlineEvent(_ event: OutlineEvent) {
        outlineLine = event.line
        let entered = event.buffer != outlineBuffer
        outlineBuffer = event.buffer
        if entered {
            symbolResult = nil
            symbolOutline = nil
            updateBreadcrumbs()
        }
        if event.changed || entered {
            reloadOutline()
        } else {
            if sidebarVisible, sidebar?.tab == .outline { sidebar?.follow(cursorLine: event.line) }
            updateBreadcrumbs()
        }
        guard event.wrote, let sidebar, sidebarVisible else { return }
        // A new file appears on its first write; otherwise only Git changed.
        if sidebar.listsCurrentFile {
            Task { @MainActor [weak self] in
                guard let self, let root = self.sidebar?.root, !root.isEmpty else { return }
                await self.reloadMarks(in: root)
            }
        } else {
            reloadSidebarFiles(fresh: true)
        }
    }

    /// The symbol path at the cursor, in the current window's file strip.
    private func updateBreadcrumbs() {
        guard currentLook.breadcrumbs else { return }
        guard let workspace, let symbolOutline else { return editorView.showBreadcrumbs([], in: nil) }
        let window = workspace.active.windows.first { $0.id == workspace.active.currentWindow }
        // A float such as Telescope leaves the trail on the window below.
        guard let window, window.floating || Int(window.buffer.rawValue) == outlineBuffer else {
            return editorView.showBreadcrumbs([], in: nil)
        }
        if window.floating { return }
        editorView.showBreadcrumbs(symbolOutline.breadcrumbs(at: outlineLine), in: window.id)
    }

    // MARK: Files actions

    private func perform(_ action: SidebarFileAction) {
        guard let sidebar else { return }
        let root = sidebar.root
        func absolute(_ path: String) -> String { path.isEmpty ? root : root + "/" + path }
        switch action {
        case .open(let path, let split, let focus):
            let session = session
            Task { @MainActor [weak self] in
                if let error = await session.open(absolute(path), split: split) {
                    self?.report("Could not open \(path): \(error)")
                } else if focus, let self {
                    self.window?.makeFirstResponder(self.editorView)
                }
            }
        case .newFile(let folder):
            ask(
                "New File",
                detail: "A name inside the project. Use / for folders, such as docs/notes.md. "
                    + "It is written to disk when you save it.",
                initial: folder.isEmpty ? "" : folder + "/", button: "Create"
            ) { [weak self] name in
                self?.createFile(name, root: root)
            }
        case .rename(let path):
            ask(
                "Rename or Move", detail: "A new path inside the project. Folders are made as needed.",
                initial: path, button: "Move"
            ) { [weak self] target in
                self?.move(path, to: target, root: root)
            }
        case .trash(let path):
            trash(path, root: root)
        case .reveal(let path):
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: absolute(path))])
        case .copyPath(let path, let relative):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(relative ? path : absolute(path), forType: .string)
        case .refresh:
            reloadSidebarFiles(fresh: true)
        }
    }

    /// A relative path inside `root`, or nil with a message for anything
    /// that would leave it.
    private func inside(_ path: String, root: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        let standard = (root as NSString).appendingPathComponent(trimmed) as NSString
        let resolved = standard.standardizingPath
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/"), resolved.hasPrefix(root + "/"), !trimmed.hasSuffix("/")
        else {
            report("Choose a file name inside \((root as NSString).lastPathComponent)")
            return nil
        }
        return resolved
    }

    private func createFile(_ name: String, root: String) {
        guard let target = inside(name, root: root) else { return }
        if FileManager.default.fileExists(atPath: target) { return perform(.open(name, split: false, focus: true)) }
        do {
            try FileManager.default.createDirectory(
                atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        } catch {
            return report("Could not make the folder: \(error.localizedDescription)")
        }
        // Neovim makes the buffer; the file exists once it is written.
        let session = session
        Task { @MainActor [weak self] in
            let error = await session.open(target)
            guard let self else { return }
            if let error { return self.report("Could not open \(name): \(error)") }
            self.window?.makeFirstResponder(self.editorView)
        }
    }

    private func move(_ path: String, to target: String, root: String) {
        guard let destination = inside(target, root: root) else { return }
        let source = root + "/" + path
        guard destination != source else { return }
        guard !FileManager.default.fileExists(atPath: destination) else {
            return report("\(target) already exists")
        }
        guard !destination.hasPrefix(source + "/") else { return report("A folder cannot move inside itself") }
        let session = session
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Unsaved edits would be written to the old place, so refuse.
            guard let modified = await session.modifiedBuffers(under: source) else {
                return self.report("Neovim did not answer, so nothing was moved")
            }
            if let first = modified.first {
                let name = (first as NSString).lastPathComponent
                return self.report("Save or undo the changes to \(name) first; nothing was moved")
            }
            do {
                try FileManager.default.createDirectory(
                    atPath: (destination as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try FileManager.default.moveItem(atPath: source, toPath: destination)
            } catch {
                return self.report("Could not move \(path): \(error.localizedDescription)")
            }
            await session.followMove(from: source, to: destination)
            self.reloadSidebarFiles(fresh: true)
        }
    }

    private func trash(_ path: String, root: String) {
        guard let window, !path.isEmpty else { return }
        let source = root + "/" + path
        let session = session
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let modified = await session.modifiedBuffers(under: source) else {
                return self.report("Neovim did not answer, so nothing was moved to the Trash")
            }
            if let first = modified.first {
                let name = (first as NSString).lastPathComponent
                return self.report("\(name) has unsaved changes; save or undo them first")
            }
            let alert = NSAlert()
            alert.messageText = "Move “\((path as NSString).lastPathComponent)” to the Trash?"
            alert.informativeText = "You can put it back from the Trash in Finder. Open buffers keep their text."
            alert.addButton(withTitle: "Move to Trash")
            alert.addButton(withTitle: "Cancel")
            alert.buttons.first?.hasDestructiveAction = true
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn, let self else { return }
                do {
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: source), resultingItemURL: nil)
                } catch {
                    return self.report("Could not move \(path) to the Trash: \(error.localizedDescription)")
                }
                self.reloadSidebarFiles(fresh: true)
            }
        }
    }

    /// A sheet with one text field; `done` runs only on the button.
    private func ask(
        _ title: String, detail: String, initial: String, button: String, done: @escaping (String) -> Void
    ) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let field = NSTextField(string: initial)
        field.frame = CGRect(x: 0, y: 0, width: 320, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            done(field.stringValue)
        }
    }

    // MARK: - Sessions

    /// The folder's session file, when this window was opened on a folder
    /// with no files. Kept in PicoVim's own Application Support folder.
    private lazy var sessionFile: String? = {
        guard let folder = configuration.options.sessionFolder,
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        let root = support.appendingPathComponent("PicoVim/Sessions", isDirectory: true)
        return SessionFiles.file(for: folder, in: root).path
    }()

    private var reopened = false

    /// Once, after Neovim and the user's configuration have started.
    private func reopenSession() {
        guard !reopened, currentLook.sessions, let file = sessionFile,
            FileManager.default.fileExists(atPath: file)
        else { return }
        reopened = true
        let session = session
        let folder = (configuration.options.sessionFolder.map { ($0 as NSString).lastPathComponent }) ?? "this folder"
        Task { @MainActor [weak self] in
            let result = await session.restoreSession(from: file)
            guard let self else { return }
            if !result.error.isEmpty {
                self.report("Could not reopen the last session in \(folder): \(result.error)")
            } else if result.files > 0, self.currentLook.notifications {
                let noun = result.files == 1 ? "file" : "files"
                self.receive(
                    .notification(
                        .init(
                            message: "Reopened \(result.files) \(noun) from your last session in \(folder).",
                            level: .info, title: "PicoVim")))
            }
        }
    }

    // MARK: - Window and session events

    func windowDidBecomeKey(_ notification: Notification) {
        session.focus(true)
        // Files may have changed in another app.
        if sidebarVisible, let root = sidebar?.root, !root.isEmpty {
            Task { @MainActor [weak self] in await self?.reloadMarks(in: root) }
        }
        refreshMappedKeys()
        editorView.focusChanged()
    }

    func windowDidResignKey(_ notification: Notification) {
        session.focus(false)
        editorView.focusChanged()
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
        case .closeRefused(let error):
            // Quitting waits for the answer to the question about it.
            if smoke == nil, (error as? NeovimError)?.protectsWork == true { return askAboutUnsaved(error) }
            closeCompleted(false)
        case .closeRequiresInput: closeCompleted(false)
        default: break
        }
        if let smoke, smoke.handled(event, in: editorView) { return }
        switch event {
        case .display(let screen):
            editorView.display(screen)
            // As drawn, so the command line has the editor's background too.
            external?.show(editorView.screen ?? screen, font: editorView.gridFont)
            showPopup(screen.frame)
            if LaunchTrace.enabled {
                LaunchTrace.mark("first screen")
                editorView.displayIfNeeded()
                LaunchTrace.mark("first screen drawn")
            }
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
            colorPicker.stop()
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

    /// Save, discard or cancel. Every path but a successful close ends in
    /// `closeCompleted(false)`, so quitting never hangs.
    private func askAboutUnsaved(_ error: Error) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let buffers = await self.session.unsavedBuffers()
            guard let window = self.window, window.attachedSheet == nil, !self.finished else {
                return self.closeCompleted(false)
            }
            let prompt = UnsavedPrompt(buffers, quitting: self.isQuitting())
            let alert = NSAlert()
            alert.messageText = prompt.title
            alert.informativeText = prompt.details
            alert.alertStyle = .warning
            var answers: [CloseAnswer] = []
            if let save = prompt.save {
                alert.addButton(withTitle: save).keyEquivalent = "\r"
                answers.append(.save)
            }
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            answers.append(.cancel)
            let discard = alert.addButton(withTitle: prompt.discard)
            discard.hasDestructiveAction = true
            discard.keyEquivalent = "d"
            discard.keyEquivalentModifierMask = .command
            answers.append(.discard)
            let response = await alert.beginSheetModal(for: window)
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            switch answers.indices.contains(index) ? answers[index] : .cancel {
            case .discard: self.session.close(discardingChanges: true)
            case .save:
                if await self.saveAll(buffers.filter { !$0.running }, in: window) {
                    self.session.close()
                } else {
                    self.stayOpen()
                }
            case .cancel: self.stayOpen()
            }
        }
    }

    private enum CloseAnswer { case save, discard, cancel }

    private func stayOpen() {
        closeCompleted(false)
        window?.makeFirstResponder(editorView)
    }

    /// Stops at the first file that is not saved; files written stay written.
    private func saveAll(_ buffers: [UnsavedBuffer], in window: NSWindow) async -> Bool {
        for buffer in buffers {
            var path = ""
            if buffer.name.isEmpty {
                let panel = NSSavePanel()
                panel.message = "Save the untitled file"
                panel.nameFieldStringValue = "Untitled.txt"
                panel.isExtensionHidden = false
                guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return false }
                path = url.path
            }
            if let reason = await session.save(buffer, to: path) {
                let name = buffer.name.isEmpty ? path : buffer.name
                alert("“\((name as NSString).lastPathComponent)” was not saved", details: reason)
                return false
            }
        }
        return true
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

/// The whole window, title bar included: blur at the back, the title bar
/// strip in the editor's colour, and the editor below it. Top-left origin,
/// so overlays such as the palette stay at the top while the window resizes.
@MainActor
final class WindowContainer: NSView {
    private let host: NSView
    private let backdrop: NSView
    private let titleBar = NSView()

    init(host: NSView, backdrop: NSView) {
        self.host = host
        self.backdrop = backdrop
        super.init(frame: .zero)
        titleBar.wantsLayer = true
        addSubview(backdrop)
        addSubview(titleBar)
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    override var isFlipped: Bool { true }

    /// The editor's background, with the window's opacity.
    /// Positions overlays such as toasts after every layout pass.
    var arrangeOverlays: (() -> Void)?

    var titleColor: CGColor? {
        didSet { titleBar.layer?.backgroundColor = titleColor }
    }

    /// Zero in full screen, where the title bar slides over the content.
    var titleHeight: CGFloat {
        guard let window, !window.styleMask.contains(.fullScreen) else { return 0 }
        return max(0, window.frame.height - window.contentLayoutRect.height)
    }

    /// The sidebar at the left edge; the editor gives up its width, so
    /// Neovim is resized to the columns that remain.
    var sidebar: NSView? {
        didSet {
            guard sidebar !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let sidebar { addSubview(sidebar, positioned: .above, relativeTo: host) }
            sidebar?.isHidden = quiet
            needsLayout = true
        }
    }

    var sidebarWidth: CGFloat = 240 {
        didSet { if sidebar != nil { needsLayout = true } }
    }

    /// The Markdown preview at the right edge, taking columns as the sidebar does.
    var preview: NSView? {
        didSet {
            guard preview !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let preview { addSubview(preview, positioned: .above, relativeTo: host) }
            preview?.isHidden = quiet
            needsLayout = true
        }
    }

    var previewWidth: CGFloat = 420 {
        didSet { if preview != nil { needsLayout = true } }
    }

    /// Zen mode: the sidebar and preview step aside, and come back after it.
    var quiet = false {
        didSet {
            guard quiet != oldValue else { return }
            sidebar?.isHidden = quiet
            preview?.isHidden = quiet
            needsLayout = true
        }
    }

    /// The editor keeps at least this much, however wide the sidebar is set.
    static let editorMinimum: CGFloat = 240

    override func layout() {
        super.layout()
        let top = titleHeight
        let height = max(0, bounds.height - top)
        backdrop.frame = bounds
        titleBar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: top)
        let side = sidebar == nil || quiet ? 0 : max(0, min(sidebarWidth, bounds.width - Self.editorMinimum))
        // Hidden, they keep their size, so their contents are not squeezed.
        if !quiet { sidebar?.frame = CGRect(x: 0, y: top, width: side, height: height) }
        let right = preview == nil || quiet ? 0 : max(0, min(previewWidth, bounds.width - side - Self.editorMinimum))
        if !quiet { preview?.frame = CGRect(x: bounds.width - right, y: top, width: right, height: height) }
        host.frame = CGRect(x: side, y: top, width: max(0, bounds.width - side - right), height: height)
        arrangeOverlays?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }
}
