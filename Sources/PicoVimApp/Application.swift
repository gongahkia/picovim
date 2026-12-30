import AppKit
import PicoVimCore
import PicoVimMac
import PicoVimPresentation

@main
@MainActor
struct PicoVim {
    static func main() {
        let arguments = systemArgumentsRemoved(Array(CommandLine.arguments.dropFirst()))
        let parsed = Result {
            try LaunchOptions.parse(arguments, workingDirectory: FileManager.default.currentDirectoryPath)
        }
        if case .success(let options) = parsed {
            if options.launcher { Launcher.main(options) }
            if options.help {
                print(LaunchOptions.usage)
                exit(0)
            }
        } else if arguments.contains("--launcher") || arguments.contains("--smoke-test"),
            case .failure(let error) = parsed
        {
            FileHandle.standardError.write(Data("picovim: \(error)\n\n\(LaunchOptions.usage)\n".utf8))
            exit(2)
        }
        LaunchTrace.mark("main")
        // A Finder launch reads the login shell's environment. Begin before
        // AppKit starts, so the two overlap.
        if case .success(let options) = parsed, !options.mode.isolated, !options.help, !options.launcher,
            case let preferences = Preferences(.standard), preferences.shellEnvironment,
            ShellEnvironment.needsCapture(ProcessInfo.processInfo.environment)
        {
            AppDelegate.earlyShellEnvironment = AppDelegate.captureShellEnvironment(
                interactive: preferences.shellInteractive)
        }
        if LaunchTrace.enabled { NeovimSession.trace = { LaunchTrace.mark($0) } }
        if case .success(let options) = parsed { AppDelegate.prepareNeovim(options) }
        let app = NSApplication.shared
        LaunchTrace.mark("NSApplication")
        _ = RecentDocuments()
        LaunchTrace.mark("recent documents")
        let delegate = AppDelegate(parsed)
        LaunchTrace.mark("delegate")
        app.setActivationPolicy(PageTiming.enabled ? .prohibited : .regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    /// LaunchServices and Xcode may add `-psn_…` or `-NSKey value` pairs.
    static func systemArgumentsRemoved(_ arguments: [String]) -> [String] {
        var result: [String] = []
        var index = arguments.startIndex
        while index < arguments.endIndex {
            let argument = arguments[index]
            if argument == "--" {
                result += arguments[index...]
                break
            }
            if argument.hasPrefix("-psn_") {
                index += 1
            } else if argument.hasPrefix("-NS") || argument.hasPrefix("-Apple") {
                index += 2
            } else {
                result.append(argument)
                index += 1
            }
        }
        return result
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate, RecentOpening {
    private let launch: Result<LaunchOptions, Error>
    private var preferences = Preferences(.standard)
    private var controllers: [EditorWindowController] = []
    private var settings: SettingsWindowController?
    private var launched = false
    private var pendingOpens: [String] = []
    private var pendingLinks: [OpenURL] = []
    private let profilesMenu = NSMenu(title: "New Window With Profile")
    private let serversMenu = NSMenu(title: "Connect to Neovim")
    private let services = ServicesProvider()
    private var handledRequests = Set<String>()
    private var requestObserver: NSObjectProtocol?
    private var pendingQuit = false
    private var iconWatch: NSKeyValueObservation?
    private var shownIcon = AppIcon.bundled
    private weak var quitting: EditorWindowController?
    /// The last closed editor window's frame, remembered across launches.
    private var lastWindowFrame: NSRect? {
        get {
            guard let text = UserDefaults.standard.string(forKey: "WindowFrame") else { return nil }
            let frame = NSRectFromString(text)
            // A display may have gone away since. Never place a window off screen.
            let visible = NSScreen.screens.contains { $0.visibleFrame.intersection(frame).width >= 200 }
            return frame.width >= 400 && frame.height >= 180 && visible ? frame : nil
        }
        set { UserDefaults.standard.set(newValue.map(NSStringFromRect), forKey: "WindowFrame") }
    }
    /// Started from `main` when the launch needs it.
    static var earlyShellEnvironment: Task<[String: String]?, Never>?
    private lazy var shellEnvironment =
        Self.earlyShellEnvironment ?? Self.captureShellEnvironment(interactive: preferences.shellInteractive)

    /// The login shell has answered, so nothing needs the remembered values.
    private static var shellAnswered = false
    private static func rememberedKey(interactive: Bool) -> String {
        interactive ? "RememberedEnvironment" : "RememberedLoginEnvironment"
    }

    /// Nil when the shell failed, hung or printed nothing usable.
    static func captureShellEnvironment(interactive: Bool) -> Task<[String: String]?, Never> {
        Task.detached(priority: .userInitiated) { () -> [String: String]? in
            let base = ProcessInfo.processInfo.environment
            let shell = ShellEnvironment.loginShell(base)
            guard let captured = await ShellEnvironment.capture(shell: shell, base: base, interactive: interactive)
            else {
                await MainActor.run { shellAnswered = true }
                return nil
            }
            LaunchTrace.mark("login shell read")
            let remembered = RememberedEnvironment(inherited: base, captured: captured)
            await MainActor.run {
                shellAnswered = true
                guard !PageTiming.enabled else { return }
                UserDefaults.standard.set(remembered?.variables, forKey: rememberedKey(interactive: interactive))
            }
            return ShellEnvironment.merge(base, captured)
        }
    }

    /// Starts the first window's Neovim while AppKit loads, unless Finder or
    /// the launcher will say what to open or the environment is unknown.
    static func prepareNeovim(_ options: LaunchOptions) {
        guard options.mode == .normal, !options.service, options.server == nil else { return }
        let options = PageTiming.enabled ? PageTiming.adjust(options) : options
        let preferences = Preferences(.standard)
        var environment = ProcessInfo.processInfo.environment
        let executable = preferences.executable(environment)
        if preferences.shellEnvironment, ShellEnvironment.needsCapture(environment) {
            let key = rememberedKey(interactive: preferences.shellInteractive)
            guard let remembered = UserDefaults.standard.dictionary(forKey: key) as? [String: String] else { return }
            environment = ShellEnvironment.merge(environment, remembered)
        }
        EarlyNeovim.prepare(
            EarlyNeovim.Request(
                executable: executable, arguments: options.neovimArguments,
                environment: EarlyNeovim.environment(environment, options),
                directory: EarlyNeovim.directory(options)))
    }

    init(_ launch: Result<LaunchOptions, Error>) {
        self.launch = launch
    }

    /// The disposable demo and smoke workspaces own the whole app.
    private var isolated: Bool {
        guard case .success(let options) = launch else { return false }
        return options.mode.isolated
    }

    private var nativeShortcuts: Bool {
        if case .success(let options) = launch, options.mode == .verify {
            return ProcessInfo.processInfo.environment["PICOVIM_COMMAND_KEYS"] != "neovim"
        }
        return preferences.resolvedCommandKeys(ProcessInfo.processInfo.environment) == .mac
    }

    // MARK: - Launch

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === profilesMenu {
            listProfiles(in: menu)
            return
        }
        if menu === serversMenu {
            listServers(in: menu)
            return
        }
        menu.removeAllItems()
        let urls = NSDocumentController.shared.recentDocumentURLs
        let names = urls.map(\.lastPathComponent)
        for url in urls {
            // Same name in two folders: show the folder too, as AppKit does.
            let duplicate = names.filter { $0 == url.lastPathComponent }.count > 1
            let folder = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
            let title = duplicate ? "\(url.lastPathComponent) — \(folder)" : url.lastPathComponent
            let item = NSMenuItem(title: title, action: #selector(openRecentItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = url.path
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
        if !urls.isEmpty { menu.addItem(.separator()) }
        let clear = NSMenuItem(title: "Clear Menu", action: #selector(clearRecent(_:)), keyEquivalent: "")
        clear.target = self
        clear.isEnabled = !urls.isEmpty
        menu.addItem(clear)
    }

    @objc private func openRecentItem(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            NSSound.beep()
            return
        }
        openRecent(url)
    }

    @objc private func clearRecent(_ sender: Any?) {
        NSDocumentController.shared.clearRecentDocuments(sender)
    }

    func openRecent(_ url: URL) {
        if launched { open([url.path]) } else { pendingOpens.append(url.path) }
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        let paths = urls.filter(\.isFileURL).map(\.path)
        if !paths.isEmpty {
            if launched { open(paths) } else { pendingOpens += paths }
        }
        for link in urls.compactMap(OpenURL.init) {
            if launched { openLink(link) } else { pendingLinks.append(link) }
        }
    }

    /// A `picovim://open?url=…&line=…&column=…` link: only an existing file,
    /// and only after asking when macOS marks it as downloaded.
    private func openLink(_ link: OpenURL) {
        guard !isolated else {
            NSSound.beep()
            return
        }
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: link.path, isDirectory: &folder), !folder.boolValue else {
            let alert = NSAlert()
            alert.messageText = "PicoVim could not open the link"
            alert.informativeText = "There is no file at \(link.path)."
            alert.runModal()
            return
        }
        if getxattr(link.path, "com.apple.quarantine", nil, 0, 0, 0) >= 0 {
            let alert = NSAlert()
            alert.messageText = "Open a downloaded file?"
            alert.informativeText =
                "A link asked PicoVim to open “\((link.path as NSString).lastPathComponent)”, "
                + "which was downloaded from the internet."
            alert.addButton(withTitle: "Open")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let line = link.line ?? 1
        let column = link.column ?? 1
        if let editor = paletteEditor, !editor.finished {
            editor.submitWhenReady(.edit(.openAt(link.path, line: line, column: column)))
        } else {
            var options = LaunchOptions.opening([link.path])
            if link.line != nil { options.editorOptions.append("+call cursor(\(line), \(column))") }
            openWindow(configuration(options))
        }
    }

    /// Services ▸ New PicoVim Buffer With Selection.
    private func newBuffer(_ text: String) {
        guard !isolated else {
            NSSound.beep()
            return
        }
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        if let editor = paletteEditor, !editor.finished {
            editor.submitWhenReady(.edit(.newBuffer(text)))
        } else {
            openWindow(configuration(LaunchOptions()))?.submitWhenReady(.edit(.newBuffer(text)))
        }
    }

    /// Services ▸ New PicoVim Window Here, from a folder in Finder.
    private func windowHere(_ folders: [String]) {
        guard !isolated else {
            NSSound.beep()
            return
        }
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        for folder in folders {
            let options = LaunchOptions.opening([folder])
            noteFolder(options)
            openWindow(configuration(options))
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        LaunchTrace.mark("will finish launching")
        // Before any text input context reads it.
        PressAndHold.apply(holdToRepeat: preferences.holdToRepeat)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        LaunchTrace.mark("did finish launching")
        // The menus take a while to load. Neovim boots meanwhile.
        defer {
            EarlyNeovim.discard()
            installMenus()
            LaunchTrace.mark("menus installed")
        }
        if PageTiming.enabled { return measurePages() }
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        let options: LaunchOptions
        switch launch {
        case .success(let value): options = value
        case .failure(let error):
            installMenus()
            let alert = NSAlert()
            alert.messageText = "Unknown PicoVim arguments"
            alert.informativeText = "\(error)\n\n\(LaunchOptions.usage)"
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        launched = true
        if !options.mode.isolated {
            // First launch only: look like the user's Ghostty, if they have one.
            if preferences.adoptGhosttyOnce(defaults: .standard, import: GhosttyImport.load()) {
                preferences = Preferences(.standard)
            }
            // Begin reading the login shell while the first window appears.
            if needsShellEnvironment { _ = shellEnvironment }
            listenForLauncher()
            iconWatch = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor in self?.showIcon() }
            }
        }
        LaunchTrace.mark("preferences read")
        let opens = pendingOpens
        pendingOpens = []
        let explicit = !options.files.isEmpty || !options.editorOptions.isEmpty || options.mode.isolated
        // Finder and the launcher supply their own windows. Otherwise show one.
        if explicit || (opens.isEmpty && !options.service) {
            guard openWindow(configuration(options)) != nil else {
                if options.mode == .verify { exit(1) }
                return
            }
        }
        if !opens.isEmpty { open(opens) }
        let links = pendingLinks
        pendingLinks = []
        for link in links { openLink(link) }
        services.newBuffer = { [weak self] text in self?.newBuffer(text) }
        services.windowHere = { [weak self] folders in self?.windowHere(folders) }
        NSApp.servicesProvider = services
        NSUpdateDynamicServices()
    }

    /// No activation, launcher requests, recent files or window frame.
    private func measurePages() {
        guard case .success(let options) = launch else { exit(1) }
        var configuration = PageTiming.adjust(configuration(options))
        configuration.early = (PageTiming.size, EarlyNeovim.launch(configuration, size: PageTiming.size))
        guard let controller = try? EditorWindowController(configuration) else { exit(1) }
        controllers.append(controller)
        controller.start()
        Task {
            await PageTiming.run(controller, preferences: preferences) { [weak self] in self?.paletteEntries() ?? [] }
        }
    }

    /// The chosen icon in the Dock, following macOS between light and dark.
    private func showIcon() {
        let system = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let icon = AppIcon(colors: preferences.iconColors, dark: preferences.iconTheme.isDark(system: system))
        guard icon != shownIcon else { return }
        shownIcon = icon
        // nil returns to the bundle's own icon.
        NSApp.applicationIconImage = icon == .bundled ? nil : icon.image(side: 512)
    }

    private var needsShellEnvironment: Bool {
        preferences.shellEnvironment && ShellEnvironment.needsCapture(ProcessInfo.processInfo.environment)
    }

    private func configuration(_ options: LaunchOptions, environment: [String: String]? = nil) -> WindowConfiguration {
        var result = WindowConfiguration()
        result.options = options
        result.tabs = options.tabPolicy(preference: preferences.tabs)
        let windowEnvironment = environment ?? ProcessInfo.processInfo.environment
        if options.mode == .verify {
            result.nativeShortcuts = nativeShortcuts
        } else {
            result.nativeShortcuts = preferences.resolvedCommandKeys(windowEnvironment) == .mac
            result.typography = typography(preferences)
        }
        if options.mode == .normal {
            result.look = look(preferences)
        } else if options.mode != .verify {
            // Disposable sessions keep fixture colours but show the cursor motion.
            result.look.cursorMotion = preferences.cursorMotion
        } else {
            result.look.cursorMotion = .off
        }
        result.executable = preferences.executable(windowEnvironment)
        result.windowTabs = preferences.windowTabs && options.mode == .normal
        result.multigrid = options.mode == .normal && preferences.resolvedMultigrid(windowEnvironment)
        if let environment {
            result.environment = { environment }
        } else if needsShellEnvironment {
            let task = shellEnvironment
            let base = ProcessInfo.processInfo.environment
            let key = Self.rememberedKey(interactive: preferences.shellInteractive)
            if !Self.shellAnswered,
                let remembered = UserDefaults.standard.dictionary(forKey: key) as? [String: String]
            {
                // Start now; what the shell changes since last time follows.
                let started = ShellEnvironment.merge(base, remembered)
                result.environment = { started }
                result.lateEnvironment = {
                    guard let fresh = await task.value else { return [] }
                    return RememberedEnvironment.changes(started: started, fresh: fresh)
                }
            } else {
                result.environment = { await task.value ?? base }
            }
        }
        return result
    }

    private func typography(_ preferences: Preferences) -> Typography {
        Typography(
            name: preferences.fontName, size: preferences.fontSize,
            weight: Typography.weight(preferences.fontWeight), padding: preferences.padding,
            ligatures: preferences.ligatures)
    }

    private func look(_ preferences: Preferences) -> WindowLook {
        WindowLook(
            cursorMotion: preferences.cursorMotion, smoothScroll: preferences.smoothScroll,
            particles: preferences.cursorParticles, floatShadows: preferences.floatShadows,
            windowAnimations: preferences.windowAnimations, floatBlur: preferences.floatBlur,
            copyShine: preferences.copyShine,
            opacity: preferences.opacity,
            blur: preferences.blur,
            background: preferences.backgroundRGB, optionKey: preferences.optionKey,
            notifications: preferences.nativeNotifications,
            problems: preferences.nativeSurfaces.contains(.problems),
            debugToolbar: preferences.nativeSurfaces.contains(.debugToolbar),
            prompts: preferences.nativeSurfaces.contains(.prompts),
            breadcrumbs: preferences.nativeSurfaces.contains(.breadcrumbs),
            scrollbars: preferences.nativeSurfaces.contains(.scrollbar),
            sessions: preferences.nativeSurfaces.contains(.sessions),
            drops: preferences.nativeSurfaces.contains(.drops),
            markdownPreview: preferences.nativeSurfaces.contains(.markdownPreview),
            blame: preferences.nativeSurfaces.contains(.blame),
            pickers: preferences.nativeSurfaces.contains(.pickers),
            contextMenu: preferences.nativeSurfaces.contains(.contextMenu),
            references: preferences.nativeSurfaces.contains(.references),
            languageCommands: preferences.nativeSurfaces.contains(.languageCommands),
            folding: preferences.nativeSurfaces.contains(.folding),
            folderList: preferences.nativeSurfaces.contains(.folderList),
            chats: preferences.nativeSurfaces.contains(.chats),
            completion: preferences.nativeSurfaces.contains(.completion),
            markdownOutline: preferences.nativeSurfaces.contains(.markdownOutline),
            zenMode: preferences.nativeSurfaces.contains(.zenMode),
            pluginPanels: preferences.nativeSurfaces.contains(.pluginCommands)
                ? Set(
                    [(NativePanel.undoHistory, NativeSurface.undoHistory), (.sourceControl, .sourceControl)]
                        .filter { preferences.nativeSurfaces.contains($0.1) }.map(\.0)) : [],
            lightbulb: preferences.nativeSurfaces.contains(.lightbulb),
            stickyScope: preferences.nativeSurfaces.contains(.stickyScope),
            indentGuides: preferences.nativeSurfaces.contains(.indentGuides),
            colorPreviews: preferences.nativeSurfaces.contains(.colorPreviews),
            statusBar: preferences.nativeSurfaces.contains(.statusBar),
            diagnosticCallouts: preferences.nativeSurfaces.contains(.diagnosticCallouts),
            minimap: preferences.nativeSurfaces.contains(.minimap),
            terminalDrawer: preferences.nativeSurfaces.contains(.terminalDrawer),
            keyHints: preferences.nativeSurfaces.contains(.keyHints),
            fileStatus: preferences.nativeSurfaces.contains(.fileStatus),
            commandLine: preferences.nativeSurfaces.contains(.commandLine),
            messages: preferences.nativeSurfaces.contains(.messages),
            dialogs: preferences.nativeSurfaces.contains(.dialogs),
            numberedPrompts: preferences.nativeSurfaces.contains(.numberedPrompts))
    }

    @discardableResult
    private func openWindow(_ configuration: WindowConfiguration) -> EditorWindowController? {
        var configuration = configuration
        // The first window opens where the last one closed, so it probably
        // also has as many cells. Neovim then loads while macOS makes it.
        var signature: String?
        if controllers.isEmpty, configuration.options.mode == .normal, let frame = lastWindowFrame {
            let scale = NSScreen.main?.backingScaleFactor ?? 1
            let current = EarlyNeovim.signature(configuration, frame: frame, scale: scale)
            signature = current
            if let size = EarlyNeovim.rememberedSize(current) {
                configuration.early = (size, EarlyNeovim.launch(configuration, size: size))
            }
        }
        let controller: EditorWindowController
        do {
            controller = try EditorWindowController(configuration)
        } catch {
            if configuration.options.mode == .verify {
                FileHandle.standardError.write(Data("Could not start smoke test: \(error)\n".utf8))
                exit(1)
            }
            let alert = NSAlert(error: error)
            alert.messageText = "Could not open a PicoVim window"
            alert.runModal()
            if controllers.isEmpty { NSApp.terminate(nil) }
            return nil
        }
        controller.isQuitting = { [weak self, weak controller] in
            guard let self else { return false }
            return self.pendingQuit && self.quitting === controller
        }
        controller.closeCompleted = { [weak self, weak controller] allow in
            guard let self, let controller else { return }
            self.closeCompleted(controller, allow: allow)
        }
        controller.onFinished = { [weak self] controller, status in
            self?.finished(controller, status: status)
        }
        controller.onRecent = { url in NSDocumentController.shared.noteNewRecentDocumentURL(url) }
        controller.onOpenFolders = { [weak self] folders in
            guard let self, !self.isolated else { return }
            for folder in folders {
                let options = LaunchOptions.opening([folder])
                self.noteFolder(options)
                self.openWindow(self.configuration(options))
            }
        }
        controller.onChooseNeovim = { [weak self] controller, url in
            self?.chose(url, replacing: controller)
        }
        if let window = controller.window {
            let isolated = configuration.options.mode.isolated
            if configuration.windowTabs, let front = frontEditor?.window, front.tabbingMode != .disallowed {
                front.addTabbedWindow(window, ordered: .above)
            } else if let frame = (NSApp.keyWindow?.windowController as? EditorWindowController)?.window?.frame {
                window.setFrame(frame, display: false)
                window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: frame.minX, y: frame.maxY)))
            } else if !isolated, let frame = lastWindowFrame {
                window.setFrame(frame, display: false)
            } else {
                window.center()
            }
        }
        controllers.append(controller)
        controller.start()
        if let signature { EarlyNeovim.remember(controller.gridSize, for: signature) }
        return controller
    }

    private func open(_ paths: [String]) {
        guard !isolated else {
            NSSound.beep()
            return
        }
        if preferences.openFiles == .frontWindow, let front = frontEditor, !front.finished {
            front.open(paths)
        } else {
            let options = LaunchOptions.opening(paths)
            noteFolder(options)
            openWindow(configuration(options))
        }
    }

    /// Files reach Open Recent when Neovim enters them. A folder never
    /// becomes a file buffer, so note it here.
    private func noteFolder(_ options: LaunchOptions) {
        guard options.files.count == 1, let folder = options.directory, options.files[0] == folder else { return }
        NSDocumentController.shared.noteNewRecentDocumentURL(URL(fileURLWithPath: folder, isDirectory: true))
    }

    private var frontEditor: EditorWindowController? {
        (NSApp.keyWindow ?? NSApp.mainWindow)?.windowController as? EditorWindowController
    }

    /// The palette may be asked for while no window is key, for example from
    /// the menu bar with every window on another Space.
    private var paletteEditor: EditorWindowController? {
        frontEditor
            ?? NSApp.orderedWindows.lazy.compactMap { $0.windowController as? EditorWindowController }.first
    }

    // MARK: - Command-line launcher

    private func listenForLauncher() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        requestObserver = DistributedNotificationCenter.default().addObserver(
            forName: Remote.request, object: nil, queue: .main
        ) { [weak self] note in
            guard let request = Remote.Request(note) else { return }
            MainActor.assumeIsolated { self?.handle(request) }
        }
    }

    private func handle(_ request: Remote.Request) {
        // The launcher repeats its request until it hears back.
        guard handledRequests.insert(request.id).inserted else { return }
        let options: LaunchOptions
        do {
            options = try LaunchOptions.parse(request.arguments, workingDirectory: "/")
        } catch {
            Remote.send(.failed, to: request.id, message: "\(error)")
            return
        }
        guard !isolated, options.mode == .normal else {
            Remote.send(.failed, to: request.id, message: "PicoVim is running a disposable demo or smoke workspace.")
            return
        }
        noteFolder(options)
        guard let controller = openWindow(configuration(options, environment: request.environment)) else {
            Remote.send(.failed, to: request.id, message: "PicoVim could not open a window.")
            return
        }
        if request.wait { controller.waiters.append(request.id) }
        Remote.send(.opened, to: request.id)
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // MARK: - Closing and quitting

    private func closeCompleted(_ controller: EditorWindowController, allow: Bool) {
        guard pendingQuit, controller === quitting else { return }
        if allow {
            closeNext()
        } else {
            // Neovim refused. Leave this and every remaining window open.
            pendingQuit = false
            quitting = nil
            NSApp.reply(toApplicationShouldTerminate: false)
        }
    }

    private func finished(_ controller: EditorWindowController, status: Int) {
        if !controller.configuration.options.mode.isolated, let frame = controller.window?.frame {
            lastWindowFrame = frame
        }
        controllers.removeAll { $0 === controller }
        for id in controller.waiters { Remote.send(.closed, to: id, status: status) }
        controller.waiters = []
        if controllers.isEmpty && !pendingQuit && (preferences.quitWithLastWindow || isolated) {
            NSApp.terminate(nil)
        }
    }

    private func chose(_ url: URL, replacing old: EditorWindowController) {
        preferences.neovimPath = url.path
        preferences.save(to: .standard)
        settings?.reload(preferences)
        var next = configuration(old.configuration.options)
        next.executable = url
        next.environment = old.configuration.environment
        next.lateEnvironment = old.configuration.lateEnvironment
        if let controller = openWindow(next) {
            controller.waiters = old.waiters
            old.waiters = []
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let open = controllers.filter { !$0.finished }
        if open.isEmpty { return .terminateNow }
        if open.contains(where: { $0.window?.attachedSheet != nil }) { return .terminateCancel }
        if !pendingQuit {
            pendingQuit = true
            closeNext()
        }
        return .terminateLater
    }

    /// One window at a time, each through Neovim's own quit protection.
    private func closeNext() {
        guard let next = controllers.first(where: { !$0.finished }) else {
            pendingQuit = false
            quitting = nil
            NSApp.reply(toApplicationShouldTerminate: true)
            return
        }
        quitting = next
        next.window?.makeKeyAndOrderFront(nil)
        next.requestClose()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag && controllers.isEmpty && !isolated && launched { openWindow(configuration(LaunchOptions())) }
        return true
    }

    // MARK: - Menu actions

    /// File ▸ New Window With Profile: each Neovim configuration beside `nvim`.
    private func listProfiles(in menu: NSMenu) {
        menu.removeAllItems()
        let defaultItem = menu.addItem(
            withTitle: "Default (nvim)", action: #selector(newProfileWindow(_:)), keyEquivalent: "")
        defaultItem.target = self
        let profiles = configProfiles()
        if !profiles.isEmpty { menu.addItem(.separator()) }
        for profile in profiles {
            let item = menu.addItem(withTitle: profile, action: #selector(newProfileWindow(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = profile
        }
        menu.addItem(.separator())
        let note = menu.addItem(
            withTitle: "Folders in ~/.config with an init.lua or init.vim", action: nil, keyEquivalent: "")
        note.isEnabled = false
    }

    /// File ▸ Connect to Neovim: Neovims running on this Mac, then an address.
    private func listServers(in menu: NSMenu) {
        menu.removeAllItems()
        let servers = runningServers()
        if servers.isEmpty {
            menu.addItem(withTitle: "No Neovim Running on This Mac", action: nil, keyEquivalent: "").isEnabled = false
        }
        for server in servers {
            let place = server.directory.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "nvim"
            let item = menu.addItem(
                withTitle: "\(place) — process \(server.pid)", action: #selector(connectServer(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = server.address
            item.toolTip = server.address
        }
        menu.addItem(.separator())
        let other = menu.addItem(withTitle: "Address…", action: #selector(connectServer(_:)), keyEquivalent: "")
        other.target = self
    }

    @objc func connectServer(_ sender: NSMenuItem) {
        guard let address = (sender.representedObject as? String) ?? askServerAddress() else { return }
        var options = LaunchOptions()
        options.server = address
        openWindow(configuration(options))
    }

    private static let lastServer = "LastServerAddress"

    private func askServerAddress() -> String? {
        let alert = NSAlert()
        alert.messageText = "Connect to Neovim"
        alert.informativeText =
            "Start Neovim with nvim --listen ADDRESS, then enter the same address: a socket path, or host:port. "
            + "For another computer, forward a port with ssh -L rather than listening on a public address. "
            + "Closing the window leaves Neovim running."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "~/.cache/nvim/server.sock or localhost:6666"
        field.stringValue = UserDefaults.standard.string(forKey: Self.lastServer) ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let address = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !address.isEmpty else { return nil }
        UserDefaults.standard.set(address, forKey: Self.lastServer)
        return address
    }

    @objc func newProfileWindow(_ sender: NSMenuItem) {
        var options = LaunchOptions()
        options.profile = sender.representedObject as? String
        if let front = frontEditor, !front.configuration.options.mode.isolated {
            options.directory = front.configuration.options.directory
        }
        openWindow(configuration(options))
    }

    /// The + button in a window's tab bar.
    @objc func newWindowForTab(_ sender: Any?) { newWindow(sender) }

    @objc func newWindow(_ sender: Any?) {
        var options = LaunchOptions()
        var next = configuration(options)
        // Follow the front window's folder and environment, as a new terminal
        // tab would. A window opened from a project shell keeps its PATH.
        if let front = frontEditor, !front.configuration.options.mode.isolated {
            options.directory = front.configuration.options.directory
            // A new window keeps the front window's configuration.
            options.profile = front.configuration.options.profile
            next.options = options
            next.environment = front.configuration.environment
            next.lateEnvironment = front.configuration.lateEnvironment
        }
        openWindow(next)
    }

    @objc func showSettings(_ sender: Any?) {
        let controller =
            settings
            ?? SettingsWindowController(preferences, commandLine: CommandLineSetup(bundle: .main)) { [weak self] in
                self?.apply($0)
            }
        settings = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    @objc func showPalette(_ sender: Any?) {
        guard let editor = paletteEditor else {
            NSSound.beep()
            return
        }
        editor.window?.makeKeyAndOrderFront(nil)
        editor.togglePalette(appEntries: paletteEntries())
    }

    @objc func showFind(_ sender: Any?) { keyEditor { $0.showFind() } }
    @objc func showDocumentSymbols(_ sender: Any?) { keyEditor { $0.toggleSymbols(.document) } }
    @objc func showWorkspaceSymbols(_ sender: Any?) { keyEditor { $0.toggleSymbols(.workspace) } }
    @objc func showReferences(_ sender: Any?) { keyEditor { $0.toggleReferences() } }
    @objc func showUndoHistory(_ sender: Any?) { keyEditor { $0.toggleUndoHistory() } }
    @objc func showHelpTopics(_ sender: Any?) { keyEditor { $0.toggleHelp() } }
    @objc func showMarks(_ sender: Any?) { keyEditor { $0.toggleMarks() } }
    @objc func showSwitcher(_ sender: Any?) { keyEditor { $0.showSwitcher() } }
    @objc func showHarpoon(_ sender: Any?) { keyEditor { $0.toggleHarpoon() } }
    @objc func showTests(_ sender: Any?) { keyEditor { $0.toggleTests() } }
    @objc func toggleTerminal(_ sender: Any?) { keyEditor { $0.terminal(.toggle) } }
    @objc func newTerminal(_ sender: Any?) { keyEditor { $0.terminal(.new) } }
    @objc func showDebugPanel(_ sender: Any?) { keyEditor { $0.toggleDebugPanel() } }
    @objc func showQuickInfo(_ sender: Any?) { keyEditor { $0.showQuickInfo() } }
    @objc func showMessages(_ sender: Any?) { keyEditor { $0.showMessages() } }
    @objc func toggleFrameTimes(_ sender: Any?) { keyEditor { $0.toggleFrameTimes() } }
    @objc func showLanguageServers(_ sender: Any?) { keyEditor { $0.toggleLanguageServers() } }
    @objc func showSpelling(_ sender: Any?) { keyEditor { $0.toggleSpelling() } }
    @objc func formatDocument(_ sender: Any?) { keyEditor { $0.formatDocument() } }
    @objc func flipSidebar(_ sender: Any?) { keyEditor { $0.toggleSidebar() } }
    @objc func flipMarkdownPreview(_ sender: Any?) { keyEditor { $0.toggleMarkdownPreview() } }
    @objc func showFilesSidebar(_ sender: Any?) { keyEditor { $0.showSidebar(.files) } }
    @objc func showOutlineSidebar(_ sender: Any?) { keyEditor { $0.showSidebar(.outline) } }
    @objc func showCallHierarchy(_ sender: Any?) { keyEditor { $0.toggleCallHierarchy() } }
    @objc func showCodeActions(_ sender: Any?) { keyEditor { $0.runLanguage(.codeAction) } }
    @objc func renameSymbol(_ sender: Any?) { keyEditor { $0.runLanguage(.rename) } }
    @objc func toggleZenMode(_ sender: Any?) { keyEditor { $0.toggleZen() } }
    @objc func showSourceControl(_ sender: Any?) { keyEditor { $0.toggleSourceControl() } }
    @objc func showGoToFile(_ sender: Any?) { keyEditor { $0.toggleGoToFile() } }
    @objc func showFindInFiles(_ sender: Any?) { keyEditor { $0.showFindInFiles() } }
    @objc func showFindReplace(_ sender: Any?) { keyEditor { $0.showFind(replace: true) } }
    @objc func findNextMatch(_ sender: Any?) { keyEditor { $0.findAgain(forward: true) } }
    @objc func findPreviousMatch(_ sender: Any?) { keyEditor { $0.findAgain(forward: false) } }

    private func keyEditor(_ action: (EditorWindowController) -> Void) {
        guard let editor = paletteEditor else {
            NSSound.beep()
            return
        }
        editor.window?.makeKeyAndOrderFront(nil)
        action(editor)
    }

    @objc func showProblems(_ sender: Any?) {
        guard let editor = paletteEditor else {
            NSSound.beep()
            return
        }
        editor.window?.makeKeyAndOrderFront(nil)
        editor.toggleProblems()
    }

    @objc func showNotifications(_ sender: Any?) {
        guard let editor = paletteEditor else {
            NSSound.beep()
            return
        }
        editor.window?.makeKeyAndOrderFront(nil)
        editor.toggleNotifications()
    }

    @objc func showPackages(_ sender: Any?) {
        guard let editor = paletteEditor else {
            NSSound.beep()
            return
        }
        editor.window?.makeKeyAndOrderFront(nil)
        editor.togglePackages()
    }

    /// Every enabled menu command, then recent files.
    private func paletteEntries() -> [PaletteEntry] {
        var result: [PaletteEntry] = []
        func walk(_ menu: NSMenu, _ path: [String]) {
            menu.update()
            for item in menu.items where !item.isSeparatorItem && !item.isHidden {
                if let submenu = item.submenu {
                    // Open Recent is listed below with full paths.
                    if submenu.delegate == nil { walk(submenu, path + [item.title]) }
                    continue
                }
                guard let action = item.action, item.isEnabled, action != #selector(showPalette(_:)) else { continue }
                let shortcut = Self.shortcut(item)
                let target = item.target
                let tag = item.tag
                let represented = item.representedObject
                let title = item.title.replacingOccurrences(of: "…", with: "")
                result.append(
                    PaletteEntry(
                        title: title, detail: shortcut, group: .app, keywords: path.joined(separator: " ")
                    ) {
                        // A stand-in sender keeps tag-based handlers working.
                        let sender = NSMenuItem(title: title, action: action, keyEquivalent: "")
                        sender.tag = tag
                        sender.representedObject = represented
                        NSApp.sendAction(action, to: target, from: sender)
                    })
            }
        }
        if let main = NSApp.mainMenu {
            for top in main.items {
                if let submenu = top.submenu { walk(submenu, []) }
            }
        }
        for url in NSDocumentController.shared.recentDocumentURLs.prefix(20) {
            result.append(
                PaletteEntry(
                    title: url.lastPathComponent, detail: EditorWindowController.abbreviate(url.path), group: .recent,
                    keywords: "open recent"
                ) { [weak self] in
                    self?.open([url.path])
                })
        }
        return result
    }

    private static func shortcut(_ item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        var text = ""
        let flags = item.keyEquivalentModifierMask
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) || item.keyEquivalent != item.keyEquivalent.lowercased() { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        return text + item.keyEquivalent.uppercased()
    }

    @objc func zoomIn(_ sender: Any?) { frontEditor?.zoom(by: 1) }
    @objc func zoomOut(_ sender: Any?) { frontEditor?.zoom(by: -1) }
    @objc func actualSize(_ sender: Any?) { frontEditor?.zoom(by: nil) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(newWindow(_:)), #selector(newProfileWindow(_:)), #selector(connectServer(_:)):
            !isolated && launched
        case #selector(zoomIn(_:)), #selector(zoomOut(_:)), #selector(actualSize(_:)): frontEditor != nil
        case #selector(clearRecent(_:)): !NSDocumentController.shared.recentDocumentURLs.isEmpty
        case #selector(toggleFrameTimes(_:)):
            {
                item.state = frontEditor?.showsFrameTimes == true ? .on : .off
                return frontEditor != nil
            }()
        case #selector(openRecentItem(_:)): !isolated
        default: true
        }
    }

    private func apply(_ next: Preferences) {
        let shortcuts =
            preferences.commandKeys != next.commandKeys || preferences.nativeSurfaces != next.nativeSurfaces
        preferences = next
        preferences.save(to: .standard)
        PressAndHold.apply(holdToRepeat: next.holdToRepeat)
        showIcon()
        for controller in controllers {
            guard !controller.configuration.options.mode.isolated else {
                if controller.configuration.options.mode != .verify {
                    controller.look.cursorMotion = next.cursorMotion
                }
                continue
            }
            controller.window?.tabbingMode = next.windowTabs ? .preferred : .disallowed
            var typography = typography(next)
            typography.zoom = controller.typography.zoom
            controller.typography = typography
            controller.look = look(next)
            if shortcuts { controller.nativeShortcuts = nativeShortcuts }
        }
        if shortcuts { installMenus() }
    }

    // MARK: - Menus

    private func installMenus() {
        let native = nativeShortcuts
        let bar = NSMenu()
        func menu(_ name: String) -> NSMenu {
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            bar.addItem(item)
            let menu = NSMenu(title: name)
            item.submenu = menu
            return menu
        }
        func command(_ menu: NSMenu, _ label: String, _ shortcut: Shortcut) {
            let item = menu.addItem(
                withTitle: label, action: #selector(EditorView.menuCommand(_:)),
                keyEquivalent: native ? shortcut.rawValue.lowercased() : "")
            item.representedObject = shortcut.rawValue
            if shortcut == .redo { item.keyEquivalentModifierMask = [.command, .shift] }
        }
        @discardableResult
        func item(
            _ menu: NSMenu, _ label: String, _ action: Selector, _ key: String = "",
            _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil
        ) -> NSMenuItem {
            let item = menu.addItem(withTitle: label, action: action, keyEquivalent: native ? key : "")
            item.keyEquivalentModifierMask = modifiers
            item.target = target
            return item
        }
        let app = menu("PicoVim")
        item(app, "About PicoVim", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        app.addItem(.separator())
        item(app, "Settings…", #selector(showSettings(_:)), ",", target: self)
        app.addItem(.separator())
        app.addItem(withTitle: "Hide PicoVim", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(
            withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h"
        )
        .keyEquivalentModifierMask = [.option, .command]
        app.addItem(
            withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        item(app, "Quit PicoVim", #selector(NSApplication.terminate(_:)), "q")
        let file = menu("File")
        item(file, "New Window", #selector(newWindow(_:)), "n", [.command, .shift], target: self)
        profilesMenu.delegate = self
        file.addItem(withTitle: "New Window With Profile", action: nil, keyEquivalent: "").submenu = profilesMenu
        serversMenu.delegate = self
        file.addItem(withTitle: "Connect to Neovim", action: nil, keyEquivalent: "").submenu = serversMenu
        command(file, "New Buffer", .new)
        command(file, "Open…", .open)
        if preferences.nativeSurfaces.contains(.goToFile) {
            item(file, "Go to File…", #selector(showGoToFile(_:)), "p", target: self)
        }
        if preferences.nativeSurfaces.contains(.symbols) {
            item(
                file, "Go to Symbol in File…", #selector(showDocumentSymbols(_:)), "o", [.command, .shift], target: self
            )
            item(file, "Go to Symbol in Workspace…", #selector(showWorkspaceSymbols(_:)), "t", target: self)
        }
        // AppKit fills Open Recent only for menus loaded from a nib. Build it
        // from NSDocumentController's list each time it opens.
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        let recentMenu = NSMenu(title: "Open Recent")
        recentMenu.delegate = self
        recent.submenu = recentMenu
        file.addItem(recent)
        command(file, "Save", .save)
        file.addItem(.separator())
        item(file, "Close Window", #selector(NSWindow.performClose(_:)), "w")
        let edit = menu("Edit")
        command(edit, "Undo", .undo)
        command(edit, "Redo", .redo)
        edit.addItem(.separator())
        command(edit, "Cut", .cut)
        command(edit, "Copy", .copy)
        command(edit, "Paste", .paste)
        command(edit, "Select All", .selectAll)
        if preferences.nativeSurfaces.contains(.find) {
            edit.addItem(.separator())
            let findItem = edit.addItem(withTitle: "Find", action: nil, keyEquivalent: "")
            let find = NSMenu(title: "Find")
            findItem.submenu = find
            item(find, "Find…", #selector(showFind(_:)), "f", target: self)
            item(find, "Find and Replace…", #selector(showFindReplace(_:)), "f", [.command, .option], target: self)
            item(find, "Find Next", #selector(findNextMatch(_:)), "g", target: self)
            item(find, "Find Previous", #selector(findPreviousMatch(_:)), "g", [.command, .shift], target: self)
        }
        if preferences.nativeSurfaces.contains(.undoHistory) {
            edit.addItem(.separator())
            item(edit, "Undo History…", #selector(showUndoHistory(_:)), "z", [.command, .option], target: self)
        }
        if preferences.nativeSurfaces.contains(.spelling) {
            item(edit, "Spelling…", #selector(showSpelling(_:)), ";", [.command], target: self)
        }
        if preferences.nativeSurfaces.contains(.marks) {
            item(edit, "Marks and Registers…", #selector(showMarks(_:)), "'", [.command, .option], target: self)
        }
        if preferences.nativeSurfaces.contains(.formatDocument) {
            edit.addItem(.separator())
            item(
                edit, "Format Document", #selector(formatDocument(_:)), "f", [.command, .option, .shift], target: self)
        }
        if preferences.nativeSurfaces.contains(.quickInfo) {
            edit.addItem(.separator())
            item(edit, "Show Quick Info", #selector(showQuickInfo(_:)), "i", [.command, .control], target: self)
        }
        if preferences.nativeSurfaces.contains(.languageCommands) {
            if !preferences.nativeSurfaces.contains(.quickInfo) { edit.addItem(.separator()) }
            item(edit, "Code Actions…", #selector(showCodeActions(_:)), ".", target: self)
            item(edit, "Rename Symbol…", #selector(renameSymbol(_:)), "r", [.command, .option], target: self)
        }
        if preferences.nativeSurfaces.contains(.references) {
            if !preferences.nativeSurfaces.contains(.languageCommands) { edit.addItem(.separator()) }
            item(edit, "Find References…", #selector(showReferences(_:)), "r", [.command, .shift], target: self)
            item(edit, "Call Hierarchy…", #selector(showCallHierarchy(_:)), "h", [.command, .control], target: self)
        }
        if preferences.nativeSurfaces.contains(.findInFiles) {
            if !preferences.nativeSurfaces.contains(.find) { edit.addItem(.separator()) }
            item(edit, "Find in Files…", #selector(showFindInFiles(_:)), "f", [.command, .shift], target: self)
        }
        let view = menu("View")
        item(view, "Command Palette…", #selector(showPalette(_:)), "p", [.command, .shift], target: self)
        // A surface switched off has no menu item, so its key goes to Neovim.
        let surfaces = preferences.nativeSurfaces
        if surfaces.contains(.sidebar) {
            item(view, "Sidebar", #selector(flipSidebar(_:)), "b", target: self)
            item(view, "Files", #selector(showFilesSidebar(_:)), "", target: self)
            item(view, "Outline", #selector(showOutlineSidebar(_:)), "", target: self)
            view.addItem(.separator())
        }
        if surfaces.contains(.markdownPreview) {
            item(view, "Markdown Preview", #selector(flipMarkdownPreview(_:)), "v", [.command, .shift], target: self)
            view.addItem(.separator())
        }
        if surfaces.contains(.switcher) {
            item(view, "Recent Files and Jumps", #selector(showSwitcher(_:)), "\t", [.control], target: self)
        }
        if surfaces.contains(.harpoon) {
            item(view, "Harpoon…", #selector(showHarpoon(_:)), "p", [.command, .option], target: self)
        }
        if surfaces.contains(.terminalDrawer) {
            item(view, "Terminal", #selector(toggleTerminal(_:)), "`", [.control], target: self)
            item(view, "New Terminal", #selector(newTerminal(_:)), "`", [.control, .shift], target: self)
        }
        if surfaces.contains(.tests) {
            item(view, "Tests…", #selector(showTests(_:)), "t", [.command, .control], target: self)
        }
        if surfaces.contains(.languageServers) {
            item(
                view, "Language Servers…", #selector(showLanguageServers(_:)), "l", [.command, .control], target: self)
        }
        if surfaces.contains(.messages) {
            item(view, "Messages", #selector(showMessages(_:)), "", target: self)
        }
        if surfaces.contains(.debugPanels) {
            item(
                view, "Debugger…", #selector(showDebugPanel(_:)), "y", [.command, .shift], target: self)
        }
        if surfaces.contains(.problems) {
            item(view, "Problems…", #selector(showProblems(_:)), "m", [.command, .shift], target: self)
        }
        if surfaces.contains(.sourceControl) {
            item(view, "Source Control…", #selector(showSourceControl(_:)), "g", [.command, .control], target: self)
        }
        if surfaces.contains(.packages) {
            item(view, "Packages…", #selector(showPackages(_:)), "x", [.command, .shift], target: self)
        }
        if surfaces.contains(.notifications) {
            item(view, "Notifications…", #selector(showNotifications(_:)), "n", [.command, .option], target: self)
        }
        view.addItem(.separator())
        item(view, "Bigger", #selector(zoomIn(_:)), "=", target: self)
        item(view, "Smaller", #selector(zoomOut(_:)), "-", target: self)
        item(view, "Actual Size", #selector(actualSize(_:)), "0", target: self)
        view.addItem(.separator())
        item(view, "Show Frame Times", #selector(toggleFrameTimes(_:)), "", target: self)
        if surfaces.contains(.zenMode) {
            item(view, "Zen Mode", #selector(toggleZenMode(_:)), "z", [.control, .command], target: self)
        }
        item(view, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.control, .command])
        let window = menu("Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(
            withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = window
        let help = menu("Help")
        if surfaces.contains(.help) {
            item(help, "Search Neovim Help…", #selector(showHelpTopics(_:)), "/", [.command, .option], target: self)
        }
        NSApp.helpMenu = help
        // A new menu leaves out the windows already open until they are renamed.
        for open in NSApp.windows where open.isVisible && !open.isExcludedFromWindowsMenu {
            NSApp.addWindowsItem(open, title: open.title, filename: false)
        }
        NSApp.mainMenu = bar
    }
}

/// PicoVim has no NSDocument classes. Recent items open the same way as
/// files from Finder instead of failing as an unknown document type.
@MainActor
final class RecentDocuments: NSDocumentController {
    override func openDocument(
        withContentsOf url: URL, display displayDocument: Bool,
        completionHandler: @escaping (NSDocument?, Bool, Error?) -> Void
    ) {
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else {
            completionHandler(nil, false, CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]))
            return
        }
        (NSApp.delegate as? RecentOpening)?.openRecent(url)
        completionHandler(nil, false, nil)
    }
}

@MainActor
protocol RecentOpening: AnyObject {
    func openRecent(_ url: URL)
}
