import Foundation
import PicoVimCore

/// Only viewport changes feed this queue. A grid_resize redraw is output,
/// so Neovim clamping a request cannot trigger another resize.
package struct ResizeQueue {
    private var applied: GridSize?
    private var sending: GridSize?
    package var latest: GridSize

    package init(initial: GridSize) {
        applied = initial
        latest = initial
    }

    package mutating func begin() -> GridSize? {
        guard sending == nil, latest != applied else { return nil }
        sending = latest
        return latest
    }

    package mutating func complete(success: Bool) {
        // A timed-out request may still have changed Neovim's grid. The
        // previously acknowledged size is no longer safe to deduplicate.
        applied = success ? sending : nil
        sending = nil
    }
}

/// One window, one child and one consumer. UI callbacks run synchronously on
/// the main actor. The only backlog of flushed frames lives in NeovimSession.
@MainActor
package final class WindowSession {
    package enum Phase { case idle, starting, running, closing, finished }
    package enum Event: Sendable {
        case display(Screen)
        case operationFailed(Error)
        case closeRequiresInput
        case closeRefused(Error)
        case finished(Error?)
    }

    package private(set) var phase: Phase = .idle
    package var onEvent: (Event) -> Void = { _ in }
    package var onWorkspace: ((WorkspaceProjection?) -> Void)?
    /// Neovim finished starting and the observers run.
    package var onReady: (() -> Void)?
    /// Set before start to follow the current buffer for the title bar.
    package var onTitle: ((EditorTitle) -> Void)?
    /// Set before start to receive notifications and progress.
    package var onNotice: ((EditorNotice) -> Void)?
    /// Whether Neovim's own `vim.notify` becomes native. Applies live.
    package var nativeNotifications = true {
        didSet {
            guard nativeNotifications != oldValue, phase == .running, let editor else { return }
            let native = nativeNotifications
            Task { try? await editor.watchNotices(notifications: native) }
        }
    }
    /// Sends diagnostic totals for the Problems indicator. Live.
    package var nativeProblems = true {
        didSet {
            guard nativeProblems != oldValue, phase == .running, let editor else { return }
            let native = nativeProblems
            Task { try? await editor.watchProblems(enabled: native) }
        }
    }
    /// Shows `vim.ui.select` and `vim.ui.input` natively. Live.
    package var nativePrompts = true {
        didSet {
            guard nativePrompts != oldValue, phase == .running, let editor else { return }
            let native = nativePrompts
            Task { try? await editor.watchPrompts(enabled: native) }
        }
    }
    /// Sends `picovim_outline` for the sidebar's Outline and breadcrumbs. Live.
    package var nativeOutline = false {
        didSet {
            guard nativeOutline != oldValue, phase == .running, let editor else { return }
            let native = nativeOutline
            Task { try? await editor.watchOutline(enabled: native) }
        }
    }
    /// Sends `picovim_scroll` for the scrollbars. Live.
    package var nativeScrollbars = false {
        didSet {
            guard nativeScrollbars != oldValue, phase == .running, let editor else { return }
            let native = nativeScrollbars
            Task { try? await editor.watchScrollbars(enabled: native) }
        }
    }

    /// Draws Neovim's command line natively (`ext_cmdline`). Live; stands
    /// aside while noice or Neovim's ui2 draws it.
    package var nativeCommandLine = false {
        didSet { if nativeCommandLine != oldValue { applyExternal() } }
    }
    /// Draws Neovim's messages and prompts natively (`ext_messages`). Live;
    /// stands aside while noice or Neovim's ui2 draws them.
    package var nativeMessages = false {
        didSet { if nativeMessages != oldValue { applyExternal() } }
    }
    /// noice or ui2 has the command line and messages, so PicoVim leaves them.
    package private(set) var messagesTaken = false
    private var externalTask: Task<Void, Never>?

    /// Opens Neovim's message history in the native panel.
    package func showMessageHistory() {
        guard phase == .running, let editor else { return }
        Task { try? await editor.showMessageHistory() }
    }

    private func applyExternal() {
        guard phase == .running, let editor, editor.supportsExternalMessages else { return }
        let line = nativeCommandLine
        let messages = nativeMessages
        let popup = nativeCompletion
        let previous = externalTask
        externalTask = Task { [weak self] in
            await previous?.value
            // Behind a startup prompt this times out; Neovim keeps its own.
            guard let taken = try? await editor.watchMessageTakeover(enabled: line || messages || popup) else { return }
            self?.messagesTaken = taken
            try? await editor.setExternal(
                commandLine: line && !taken, messages: messages && !taken, popup: popup && !taken)
        }
    }

    /// Whether macOS is in dark mode, passed to Neovim as `g:picovim_appearance`
    /// and, unless the user set it, 'background'. Live.
    package var systemDark: Bool? {
        didSet {
            guard systemDark != oldValue, phase == .running, let editor, let dark = systemDark else { return }
            Task { try? await editor.setAppearance(dark: dark) }
        }
    }

    /// Sends `picovim_yank` for the shine across copied text. Live.
    package var copyShine = false {
        didSet {
            guard copyShine != oldValue, phase == .running, let editor else { return }
            let shine = copyShine
            Task { try? await editor.watchYanks(enabled: shine) }
        }
    }

    /// Sends `picovim_folds` for the fold gutter. Live.
    package var nativeFolds = false {
        didSet {
            guard nativeFolds != oldValue, phase == .running, let editor else { return }
            let native = nativeFolds
            Task { try? await editor.watchFolds(enabled: native) }
        }
    }

    /// Sends `picovim_terminals` for the terminal drawer's bar. Live.
    package var nativeTerminals = false {
        didSet {
            guard nativeTerminals != oldValue, phase == .running, let editor else { return }
            let native = nativeTerminals
            Task { try? await editor.watchTerminals(enabled: native) }
        }
    }

    /// Runs a terminal drawer action; an error to show, or nil.
    package func terminal(_ action: TerminalAction) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not running" }
        do { return try await editor.terminal(action) } catch { return "Neovim did not answer" }
    }

    /// Sends `picovim_minimap` for minimaps. Live.
    package var nativeMinimap = false {
        didSet {
            guard nativeMinimap != oldValue, phase == .running, let editor else { return }
            let native = nativeMinimap
            Task { try? await editor.watchMinimap(enabled: native) }
        }
    }

    /// Sends `picovim_callouts` for diagnostic callouts. Live.
    package var nativeCallouts = false {
        didSet {
            guard nativeCallouts != oldValue, phase == .running, let editor else { return }
            let native = nativeCallouts
            Task { try? await editor.watchCallouts(enabled: native) }
        }
    }

    /// Sends `picovim_statusbars` for native status bars. Live.
    package var nativeStatusBars = false {
        didSet {
            guard nativeStatusBars != oldValue, phase == .running, let editor else { return }
            let native = nativeStatusBars
            Task { try? await editor.watchStatusBars(enabled: native) }
        }
    }

    /// Sends `picovim_colors` for colour swatches. Live.
    package var nativeColors = false {
        didSet {
            guard nativeColors != oldValue, phase == .running, let editor else { return }
            let native = nativeColors
            Task { try? await editor.watchColors(enabled: native) }
        }
    }

    /// Writes a colour picked in the colour panel back over `swatch`'s
    /// current text; false if that text has changed under it.
    package func replaceColor(_ swatch: ColorSwatch, expected: String, with replacement: String, join: Bool) async
        -> Bool
    {
        guard phase == .running, let editor else { return false }
        return
            (try? await editor.replaceColor(
                buffer: swatch.buffer, line: swatch.line, byteColumn: swatch.byteColumn, expected: expected,
                replacement: replacement, join: join)) ?? false
    }

    /// Sends `picovim_indent` for native indent guides. Live.
    package var nativeIndentGuides = false {
        didSet {
            guard nativeIndentGuides != oldValue, phase == .running, let editor else { return }
            let native = nativeIndentGuides
            Task { try? await editor.watchIndentGuides(enabled: native) }
        }
    }

    /// Sends `picovim_scope` for sticky scope headers. Live.
    package var nativeScope = false {
        didSet {
            guard nativeScope != oldValue, phase == .running, let editor else { return }
            let native = nativeScope
            Task { try? await editor.watchScope(enabled: native) }
        }
    }

    /// Sends `picovim_lightbulb` for the code-action lightbulb. Live.
    package var nativeLightbulb = false {
        didSet {
            guard nativeLightbulb != oldValue, phase == .running, let editor else { return }
            let native = nativeLightbulb
            Task { try? await editor.watchLightbulb(enabled: native) }
        }
    }

    /// Sends `picovim_whichkey` in place of which-key's popup. Live.
    package var nativeKeyHints = false {
        didSet {
            guard nativeKeyHints != oldValue, phase == .running, let editor else { return }
            let native = nativeKeyHints
            Task { try? await editor.watchKeyHints(enabled: native) }
        }
    }

    /// Opens or closes a fold from the gutter.
    package func jumpToScope(window: Int, line: Int) {
        guard phase == .running, let editor else { return }
        Task { try? await editor.jumpToScope(window: window, line: line) }
    }

    package func toggleFold(window: Int, line: Int, recursive: Bool) {
        guard phase == .running, let editor else { return }
        Task { try? await editor.toggleFold(window: window, line: line, recursive: recursive) }
    }

    /// Sends `picovim_folders` for Oil's native list. Live.
    package var nativeFolders = false { didSet { if nativeFolders != oldValue { watchFolders() } } }
    /// With them, AI chats as formatted text. Live.
    package var nativeChats = false { didSet { if nativeChats != oldValue { watchFolders() } } }

    private func watchFolders() {
        guard phase == .running, let editor else { return }
        let (folders, chats) = (nativeFolders, nativeChats)
        Task { try? await editor.watchFolders(enabled: folders, chats: chats) }
    }

    /// Draws nvim-cmp's menu (`picovim_completion`) and Neovim's own
    /// (`ext_popupmenu`) natively. Live.
    package var nativeCompletion = false {
        didSet {
            guard nativeCompletion != oldValue else { return }
            applyExternal()
            guard phase == .running, let editor else { return }
            let native = nativeCompletion
            Task { try? await editor.watchCompletion(enabled: native) }
        }
    }

    package func chooseCompletion(_ index: Int, from source: CompletionMenu.Source) {
        guard phase == .running, let editor else { return }
        Task { try? await editor.chooseCompletion(index, from: source) }
    }

    package func scrollCompletion(by rows: Int) {
        guard phase == .running, let editor else { return }
        Task { try? await editor.scrollCompletion(by: rows) }
    }

    /// Sends `picovim_zen` for the native Zen mode. Live.
    package var nativeZen = false {
        didSet {
            guard nativeZen != oldValue, phase == .running, let editor else { return }
            let native = nativeZen
            Task { try? await editor.watchZen(enabled: native) }
        }
    }

    package func toggleZen() {
        guard phase == .running, let editor else { return }
        Task { try? await editor.toggleZen() }
    }

    /// The panels plugins' commands open in place of their own. Live.
    package var pluginPanels: Set<NativePanel> = [] {
        didSet {
            guard pluginPanels != oldValue, phase == .running, let editor else { return }
            let panels = pluginPanels
            Task { try? await editor.watchPluginCommands(panels) }
        }
    }

    /// Whether `documentSymbols` falls back to a Markdown file's headings.
    package var markdownOutline = false

    /// Moves to an entry of an Oil folder, and opens it if asked.
    package func chooseFolderEntry(window: Int, line: Int, open: Bool) {
        guard phase == .running, let editor else { return }
        Task { try? await editor.chooseFolderEntry(window: window, line: line, open: open) }
    }

    /// Sends `picovim_markdown` for the Markdown preview. Live.
    package var nativeMarkdown = false {
        didSet {
            guard nativeMarkdown != oldValue, phase == .running, let editor else { return }
            let native = nativeMarkdown
            Task { try? await editor.watchMarkdown(enabled: native) }
        }
    }

    /// Sends `picovim_picker` while a Telescope or Snacks picker is open. Live.
    package var nativePickers = false {
        didSet {
            guard nativePickers != oldValue, phase == .running, let editor else { return }
            let native = nativePickers
            Task { try? await editor.watchPickers(enabled: native) }
        }
    }

    package func setPickerPrompt(_ text: String, buffer: Int) {
        guard phase == .running, let editor else { return }
        Task { try? await editor.setPickerPrompt(text, buffer: buffer) }
    }

    package func selectPickerEntry(_ index: Int, buffer: Int) {
        guard phase == .running, let editor else { return }
        Task { try? await editor.selectPickerEntry(index, buffer: buffer) }
    }

    package func languageServers() async -> LanguageServerList? {
        guard phase == .running, let editor else { return nil }
        return try? await editor.languageServers()
    }

    /// Restarts or stops a server or opens the log; an error to show, or nil.
    package func languageServer(_ action: LanguageServerAction) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        let error = (try? await editor.languageServer(action)) ?? "Neovim did not answer"
        return error.isEmpty ? nil : error
    }

    package func quickInfo() async -> QuickInfo? {
        guard phase == .running, let editor else { return nil }
        return try? await editor.quickInfo()
    }

    package func debugInspection() async -> DebugInspection? {
        guard phase == .running, let editor else { return nil }
        return try? await editor.debugInspection()
    }

    package func debugVariables(_ reference: Int) async -> [DebugInspection.Variable] {
        guard phase == .running, let editor else { return [] }
        return (try? await editor.debugVariables(reference)) ?? []
    }

    /// Makes a debug frame current; an error to show, or nil.
    package func selectDebugFrame(_ id: Int) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        let error = (try? await editor.selectDebugFrame(id)) ?? "Neovim did not answer"
        return error.isEmpty ? nil : error
    }

    package func debugBreakpoints() async -> [DebugBreakpoint] {
        guard phase == .running, let editor else { return [] }
        return (try? await editor.debugBreakpoints()) ?? []
    }

    /// Changes a breakpoint; an error to show, or nil.
    package func debugBreakpoint(_ change: DebugBreakpoint.Change) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        let error = (try? await editor.debugBreakpoint(change)) ?? "Neovim did not answer"
        return error.isEmpty ? nil : error
    }

    package func debugWatch(_ expressions: [String]) async -> [DebugWatch] {
        guard phase == .running, let editor else { return [] }
        return (try? await editor.debugWatch(expressions)) ?? []
    }

    /// Gives a variable a new value; an error to show, or nil.
    package func debugSet(name: String, container: Int, expression: String, value: String) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        let error =
            (try? await editor.debugSet(name: name, container: container, expression: expression, value: value))
            ?? "Neovim did not answer"
        return error.isEmpty ? nil : error
    }

    package func debugConsole(since tick: Int) async -> (tick: Int, lines: [String])? {
        guard phase == .running, let editor else { return nil }
        return (try? await editor.debugConsole(since: tick)) ?? nil
    }

    /// Runs a line in nvim-dap's console; an error to show, or nil.
    package func debugExecute(_ text: String) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        let error = (try? await editor.debugExecute(text)) ?? "Neovim did not answer"
        return error.isEmpty ? nil : error
    }

    package func harpoonList() async -> HarpoonList? {
        guard phase == .running, let editor else { return nil }
        return try? await editor.harpoonList()
    }

    /// neotest's tests, or nil when Neovim did not answer.
    package func testTree() async -> TestTree? {
        guard phase == .running, let editor else { return nil }
        return try? await editor.testTree()
    }

    /// Runs a neotest action; an error to show, or nil.
    package func test(_ action: TestAction) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not running" }
        do { return try await editor.test(action) } catch { return "Neovim did not answer" }
    }

    /// Runs a Harpoon action; an error to show, or nil.
    package func harpoon(_ action: HarpoonAction) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        let error = (try? await editor.harpoon(action)) ?? "Neovim did not answer"
        return error.isEmpty ? nil : error
    }

    package func marksAndRegisters() async -> MarksAndRegisters? {
        guard phase == .running, let editor else { return nil }
        return try? await editor.marksAndRegisters()
    }

    /// Jumps to a mark, puts a register or deletes a mark; an error to show, or nil.
    package func markAction(_ action: String, _ name: String) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        do {
            let error =
                switch action {
                case "jump": try await editor.jump(toMark: name)
                case "put": try await editor.put(register: name)
                case "change": try await editor.jump(toChange: Int(name) ?? 0)
                default: try await editor.delete(mark: name)
                }
            return error.isEmpty ? nil : error
        } catch {
            return "\(error)"
        }
    }

    package func helpTopics() async -> [HelpTopic] {
        guard phase == .running, let editor else { return [] }
        return (try? await editor.helpTopics()) ?? []
    }

    /// Opens a help topic; an error to show, or nil.
    package func help(_ tag: String, beside: Bool) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        let error = (try? await editor.help(tag, beside: beside)) ?? "Neovim did not answer"
        return error.isEmpty ? nil : error
    }

    package func spellingReport() async -> SpellingReport? {
        guard phase == .running, let editor else { return nil }
        return try? await editor.spellingReport()
    }

    package func spellingSuggestions(_ word: String) async -> [String] {
        guard phase == .running, let editor else { return [] }
        return (try? await editor.spellingSuggestions(word)) ?? []
    }

    package func reveal(_ misspelling: SpellingReport.Misspelling, in buffer: Int) {
        guard phase == .running, let editor else { return }
        Task { try? await editor.reveal(misspelling, in: buffer) }
    }

    package func apply(_ choice: SpellingChoice, to misspelling: SpellingReport.Misspelling, in buffer: Int) async
        -> String?
    {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        let error = (try? await editor.apply(choice, to: misspelling, in: buffer)) ?? "Neovim did not answer"
        return error.isEmpty ? nil : error
    }

    package func recentPlaces() async -> RecentPlaces? {
        guard phase == .running, let editor else { return nil }
        return try? await editor.recentPlaces()
    }

    package func open(recent file: RecentPlaces.File) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        let error = (try? await editor.open(recent: file)) ?? "Neovim did not answer"
        return error.isEmpty ? nil : error
    }

    package func jump(by offset: Int) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        let error = (try? await editor.jump(by: offset)) ?? "Neovim did not answer"
        return error.isEmpty ? nil : error
    }

    package func closePicker(buffer: Int) {
        guard phase == .running, let editor else { return }
        Task { try? await editor.closePicker(buffer: buffer) }
    }

    package func sendPickerKeys(_ keys: String, buffer: Int) {
        guard phase == .running, let editor else { return }
        Task { try? await editor.sendPickerKeys(keys, buffer: buffer) }
    }

    /// Sends `picovim_line` for line blame. Live.
    package var nativeBlame = false {
        didSet {
            guard nativeBlame != oldValue, phase == .running, let editor else { return }
            let native = nativeBlame
            Task { try? await editor.watchCursorLine(enabled: native) }
        }
    }

    /// Scrolls a window so `top` is its first line.
    package func scroll(window: Int, toTop top: Int) {
        guard phase == .running, let editor else { return }
        Task { try? await editor.scroll(window: window, toTop: top) }
    }

    /// Where Neovim writes its session as it quits; nil writes none. Live.
    package var sessionFile: String? {
        didSet {
            guard sessionFile != oldValue, phase == .running, let editor else { return }
            let file = sessionFile
            Task { try? await editor.saveSessionOnQuit(to: file ?? "", enabled: file != nil) }
        }
    }

    /// Reopens the session saved in `file`, when nothing is open yet.
    package func restoreSession(from file: String) async -> SessionRestore {
        guard phase == .running, let editor else { return SessionRestore(error: "Neovim is not ready") }
        do { return try await editor.restoreSession(from: file) } catch { return SessionRestore(error: "\(error)") }
    }

    /// Follows nvim-dap sessions for the debug toolbar. Live.
    package var nativeDebug = true {
        didSet {
            guard nativeDebug != oldValue, phase == .running, let editor else { return }
            let native = nativeDebug
            Task { try? await editor.watchDebug(enabled: native) }
        }
    }
    private var editor: NeovimSession?
    private var screen: Screen?
    private var sizes: ResizeQueue
    private var actions = ActionQueue()
    private let clipboard: (any Clipboard)?
    private var delivering = false
    // Only wakeups coalesce. The ordered payload lives on the main actor.
    private let (wake, waker) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var pendingFocus: Bool?
    private var reader: Task<Void, Never>?
    private var workspaceReader: Task<Void, Never>?
    private var titleReader: Task<Void, Never>?
    private var noticeReader: Task<Void, Never>?
    private var resizeTask: Task<Void, Never>?
    private var focusTask: Task<Void, Never>?
    private var inputTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?

    package init(size: GridSize, clipboard: (any Clipboard)? = nil) {
        self.clipboard = clipboard
        sizes = ResizeQueue(initial: size)
    }

    deinit {
        reader?.cancel()
        workspaceReader?.cancel()
        titleReader?.cancel()
        noticeReader?.cancel()
        resizeTask?.cancel()
        focusTask?.cancel()
        inputTask?.cancel()
        closeTask?.cancel()
    }

    package func start(launch: @escaping @Sendable (GridSize) async throws -> NeovimSession) {
        guard phase == .idle else { return }
        phase = .starting
        let initial = sizes.latest
        sizes = ResizeQueue(initial: initial)
        reader = Task { [weak self] in
            do {
                let editor = try await launch(initial)
                guard self != nil else {
                    try await editor.shutdown()
                    return
                }
                self?.attached(editor)
                for try await frame in editor.frames {
                    guard let self, !Task.isCancelled else { return }
                    if let next = Screen(frame, replacing: self.screen) {
                        // A normal quit with 'confirm' can itself draw a prompt.
                        // Probe only during close, never on ordinary redraws.
                        if self.phase == .closing, (try? await editor.awaitingPromptInput()) == true {
                            self.resume(.closeRequiresInput)
                        }
                        guard !Task.isCancelled else { return }
                        self.screen = next
                        self.onEvent(.display(next))
                    }
                }
                self?.finish(nil)
            } catch {
                self?.finish(error)
            }
        }
    }

    /// Give the running Neovim what the login shell reported after it started.
    package func adopt(_ changes: [RememberedEnvironment.Change]) async {
        try? await editor?.adopt(changes)
    }

    private func attached(_ editor: NeovimSession) {
        self.editor = editor
        if onWorkspace != nil && editor.capabilities.uiOptions.contains("ext_tabline") { observeWorkspace(editor) }
        if onTitle != nil { observeTitle(editor) }
        if onNotice != nil { observeNotices(editor) }
        inputTask = Task { [weak self, wake] in
            for await _ in wake {
                guard !Task.isCancelled, let self else { return }
                await self.deliverInput(to: editor)
            }
        }
        if phase == .closing {
            beginShutdown()
        } else {
            phase = .running
            sendResizeIfNeeded()
            sendFocusIfNeeded()
            drainInput()
            if nativeCommandLine || nativeMessages || nativeCompletion { applyExternal() }
        }
    }

    private func observeTitle(_ editor: NeovimSession) {
        titleReader = Task { [weak self] in
            do {
                try await editor.watchTitle()
            } catch NeovimError.timeout {
                // Queued behind a startup prompt. The notification still follows.
            } catch {
                // A title is cosmetic. Never surface or retry a failure here.
                return
            }
            for await title in editor.titles {
                guard !Task.isCancelled, let self else { return }
                self.onTitle?(title)
            }
        }
    }

    private func observeNotices(_ editor: NeovimSession) {
        let native = nativeNotifications
        let problems = nativeProblems
        let debug = nativeDebug
        let prompts = nativePrompts
        noticeReader = Task { [weak self] in
            do {
                try await editor.watchNotices(notifications: native)
                if let dark = self?.systemDark { try await editor.setAppearance(dark: dark) }
                try await editor.watchProblems(enabled: problems)
                if debug { try await editor.watchDebug(enabled: true) }
                if prompts { try await editor.watchPrompts(enabled: true) }
                // Read now, so a sidebar opened during startup is not missed.
                if self?.nativeOutline == true { try await editor.watchOutline(enabled: true) }
                if self?.nativeScrollbars == true { try await editor.watchScrollbars(enabled: true) }
                if self?.copyShine == true { try await editor.watchYanks(enabled: true) }
                if self?.nativeFolds == true { try await editor.watchFolds(enabled: true) }
                if let self, self.nativeFolders || self.nativeChats {
                    try await editor.watchFolders(enabled: self.nativeFolders, chats: self.nativeChats)
                }
                if self?.nativeCompletion == true { try await editor.watchCompletion(enabled: true) }
                if self?.nativeZen == true { try await editor.watchZen(enabled: true) }
                if let panels = self?.pluginPanels, !panels.isEmpty { try await editor.watchPluginCommands(panels) }
                if self?.nativeLightbulb == true { try await editor.watchLightbulb(enabled: true) }
                if self?.nativeScope == true { try await editor.watchScope(enabled: true) }
                if self?.nativeIndentGuides == true { try await editor.watchIndentGuides(enabled: true) }
                if self?.nativeColors == true { try await editor.watchColors(enabled: true) }
                if self?.nativeStatusBars == true { try await editor.watchStatusBars(enabled: true) }
                if self?.nativeCallouts == true { try await editor.watchCallouts(enabled: true) }
                if self?.nativeMinimap == true { try await editor.watchMinimap(enabled: true) }
                if self?.nativeTerminals == true { try await editor.watchTerminals(enabled: true) }
                if self?.nativeKeyHints == true { try await editor.watchKeyHints(enabled: true) }
                if self?.nativeMarkdown == true { try await editor.watchMarkdown(enabled: true) }
                if self?.nativeBlame == true { try await editor.watchCursorLine(enabled: true) }
                if self?.nativePickers == true { try await editor.watchPickers(enabled: true) }
                if let file = self?.sessionFile { try await editor.saveSessionOnQuit(to: file, enabled: true) }
                self?.onReady?()
            } catch NeovimError.timeout {
                // Queued behind a startup prompt. It still runs after it.
            } catch {
                // Notices are a convenience. Neovim keeps its own messages.
                return
            }
            for await notice in editor.notices {
                guard !Task.isCancelled, let self else { return }
                if case .messagesTaken = notice { self.applyExternal() }
                self.onNotice?(notice)
            }
        }
    }

    private func observeWorkspace(_ editor: NeovimSession) {
        workspaceReader = Task { [weak self] in
            do {
                do {
                    try await editor.watchWorkspace()
                } catch NeovimError.timeout {
                    // An attachment behind a startup prompt is still queued.
                    // Keep listening for its initial notification.
                }
                var external = false
                var previous: WorkspaceProjection?
                for await revision in editor.workspaceChanges {
                    guard !Task.isCancelled else { return }
                    do {
                        guard
                            let projection = try await WorkspaceProjection.read(
                                editor, at: revision, reusing: previous),
                            !Task.isCancelled
                        else { continue }
                        let requested = !projection.state.customTabline
                        if requested != external {
                            try await editor.setNativeTabline(requested)
                            external = requested
                            guard await editor.workspaceIsCurrent(revision), !Task.isCancelled else { continue }
                        }
                        previous = external ? projection : nil
                        self?.onWorkspace?(previous)
                    } catch {
                        await self?.reportUIFailure(error)
                    }
                }
            } catch {
                await self?.reportUIFailure(error)
            }
        }
    }

    package func resize(to size: GridSize) {
        sizes.latest = size
        sendResizeIfNeeded()
    }

    private func sendResizeIfNeeded() {
        guard phase == .running, let editor, let size = sizes.begin() else { return }
        resizeTask = Task { [weak self] in
            do {
                try await editor.resize(width: size.columns, height: size.rows)
                await self?.resizeCompleted(size, error: nil)
            } catch {
                await self?.resizeCompleted(size, error: error)
            }
        }
    }

    private func resizeCompleted(_ size: GridSize, error: Error?) async {
        resizeTask = nil
        sizes.complete(success: error == nil)
        guard phase == .running else { return }
        if let error, sizes.latest == size {
            await reportUIFailure(error)
            return
        }
        sendResizeIfNeeded()
    }

    @discardableResult
    package func commit(_ text: String) -> Bool {
        input(KeyRoute.literal(text))
    }

    /// Already encoded notation. Bound pending keys even if the child stalls.
    @discardableResult
    package func input(_ notation: String) -> Bool {
        submit(.keys(notation))
    }

    package func submit(_ action: EditorAction) -> Bool {
        guard phase == .running, actions.append(action) else { return false }
        drainInput()
        return true
    }

    /// The palette's Neovim entries. nil before Neovim is ready or if it is
    /// waiting at a prompt that does not answer in time.
    package func paletteCatalog() async -> PaletteCatalog? {
        guard phase == .running, let editor else { return nil }
        return try? await editor.paletteCatalog()
    }

    /// What the package managers report. nil before Neovim is ready or while
    /// it is blocked at a prompt.
    package func packageSnapshot(tools: Bool = true) async -> PackageSnapshot? {
        guard phase == .running, let editor else { return nil }
        return try? await editor.packageSnapshot(tools: tools)
    }

    /// Starts a package action. Returns false before Neovim is ready.
    @discardableResult
    package func runPackage(_ action: PackageAction, failed: @escaping () -> Void = {}) -> Bool {
        guard phase == .running, let editor else { return false }
        Task { @MainActor in
            do { try await editor.runPackage(action) } catch { failed() }
        }
        return true
    }

    /// Remembers the cursor for incremental search; returns a one-line
    /// Visual selection to search for, or an empty string.
    package func beginFind() async -> String {
        guard phase == .running, let editor else { return "" }
        return (try? await editor.beginFind()) ?? ""
    }

    package func find(_ query: FindQuery, _ action: FindAction) async -> FindResult? {
        guard phase == .running, let editor else { return nil }
        return try? await editor.find(query, action)
    }

    package func endFind() {
        guard phase == .running, let editor else { return }
        Task { try? await editor.endFind() }
    }

    /// The subset of `keys` the user mapped in Neovim.
    package func mappedKeys(_ keys: [String]) async -> Set<String> {
        guard phase == .running, let editor, !keys.isEmpty else { return [] }
        return (try? await editor.mappedKeys(keys)) ?? []
    }

    package func searchContext() async -> SearchContext? {
        guard phase == .running, let editor else { return nil }
        return try? await editor.searchContext()
    }

    /// Opens a file in Neovim. Its reason when it cannot, nil on success.
    package func open(_ path: String, line: Int = 0, column: Int = 0, split: Bool = false) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        do {
            let error = try await editor.open(path, line: line, column: column, split: split)
            return error.isEmpty ? nil : error
        } catch {
            return "\(error)"
        }
    }

    package func replace(in matches: [WorkspaceSearch.Match], pattern: String, with text: String) async -> (
        files: Int, error: String
    ) {
        guard phase == .running, let editor else { return (0, "Neovim is not ready") }
        do { return try await editor.replace(in: matches, pattern: pattern, with: text) } catch {
            return (0, "\(error)")
        }
    }

    package func sendToQuickfix(_ matches: [WorkspaceSearch.Match], title: String) {
        guard phase == .running, let editor else { return }
        Task { try? await editor.sendToQuickfix(matches, title: title) }
    }

    package func debug(_ action: DebugAction) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        let error = (try? await editor.debug(action)) ?? ""
        return error.isEmpty ? nil : error
    }

    package func hunk(_ action: HunkAction) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        let error = (try? await editor.hunk(action)) ?? ""
        return error.isEmpty ? nil : error
    }

    /// Shows a commit in Neovim; an error to show, or nil.
    package func showCommit(_ hash: String, root: String) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        let error = (try? await editor.showCommit(hash, root: root)) ?? "Neovim did not answer"
        return error.isEmpty ? nil : error
    }

    package func diff(_ path: String, root: String, staged: Bool) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        let error = (try? await editor.diff(path, root: root, staged: staged)) ?? ""
        return error.isEmpty ? nil : error
    }

    /// Neovim's colours for rows of a text, by its file name.
    package func syntaxColors(path: String, text: String, rows: [Int]) async -> [Int: [FileDiff.Span]] {
        guard phase == .running, let editor else { return [:] }
        return (try? await editor.syntaxColors(path: path, text: text, rows: rows)) ?? [:]
    }

    package func hunkPlugin() async -> String? {
        guard phase == .running, let editor else { return nil }
        return try? await editor.hunkPlugin()
    }

    package func gitChanged() {
        guard phase == .running, let editor else { return }
        Task { try? await editor.gitChanged() }
    }

    package func documentSymbols() async -> SymbolResult {
        guard phase == .running, let editor else { return SymbolResult(error: "Neovim is not ready") }
        do { return try await editor.documentSymbols(markdown: markdownOutline) } catch {
            return SymbolResult(error: "\(error)")
        }
    }

    package func workspaceSymbols(_ query: String) async -> SymbolResult {
        guard phase == .running, let editor else { return SymbolResult(error: "Neovim is not ready") }
        do { return try await editor.workspaceSymbols(query) } catch { return SymbolResult(error: "\(error)") }
    }

    /// Loaded buffers with unsaved changes at or under `path`, or nil when
    /// Neovim cannot say, so the caller refuses rather than risk an edit.
    package func modifiedBuffers(under path: String) async -> [String]? {
        guard phase == .running, let editor else { return nil }
        return try? await editor.modifiedBuffers(under: path)
    }

    /// Points loaded buffers at a file or folder's new place after a move.
    package func followMove(from old: String, to new: String) async {
        guard phase == .running, let editor else { return }
        _ = try? await editor.followMove(from: old, to: new)
    }

    package func references() async -> ReferenceResult {
        guard phase == .running, let editor else { return ReferenceResult(error: "Neovim is not ready") }
        do { return try await editor.references() } catch { return ReferenceResult(error: "\(error)") }
    }

    package func prepareCalls() async -> CallResult {
        guard phase == .running, let editor else { return CallResult(error: "Neovim is not ready") }
        do { return try await editor.prepareCalls() } catch { return CallResult(error: "\(error)") }
    }

    package func calls(_ direction: CallDirection, of id: Int) async -> CallResult {
        guard phase == .running, let editor else { return CallResult(error: "Neovim is not ready") }
        do { return try await editor.calls(direction, of: id) } catch { return CallResult(error: "\(error)") }
    }

    /// Changes a split's encoding, line endings, indent or language.
    package func changeFileStatus(_ change: FileStatusChange, window: WindowID) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        do {
            try await editor.changeFileStatus(change, window: window)
            return nil
        } catch NeovimError.incompatible(let message) {
            return message
        } catch {
            return String(describing: error)
        }
    }

    package func jump(to reference: Reference) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        let error = (try? await editor.jump(to: reference)) ?? ""
        return error.isEmpty ? nil : error
    }

    package func jump(to symbol: Symbol) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        let error = (try? await editor.jump(to: symbol)) ?? ""
        return error.isEmpty ? nil : error
    }

    package func run(_ command: LanguageCommand) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        let error = (try? await editor.run(command)) ?? ""
        return error.isEmpty ? nil : error
    }

    /// Answers must always be sent, even when dismissed, so a plugin's
    /// callback is never left waiting.
    package func answer(_ request: SelectRequest, index: Int?) {
        guard let editor else { return }
        Task { try? await editor.answerSelect(request.id, index: index) }
    }

    package func answer(_ request: InputRequest, text: String?) {
        guard let editor else { return }
        Task { try? await editor.answerInput(request.id, text: text) }
    }

    package func gitHunk(window: Int, near lines: ClosedRange<Int>) async -> GitHunk? {
        guard phase == .running, let editor else { return nil }
        return try? await editor.gitHunk(window: window, near: lines)
    }

    package func perform(_ choice: HunkChoice, on hunk: GitHunk, in window: Int) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        do {
            try await editor.perform(choice, on: hunk, in: window)
            return nil
        } catch {
            return "\(error)"
        }
    }

    /// Formats the current buffer; an error to show, or nil.
    package func formatDocument() async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        do {
            _ = try await editor.formatDocument()
            return nil
        } catch NeovimError.incompatible(let message) {
            return message
        } catch {
            return "\(error)"
        }
    }

    package func undoHistory() async -> UndoHistory? {
        guard phase == .running, let editor else { return nil }
        return try? await editor.undoHistory()
    }

    package func undo(to sequence: Int, in buffer: Int) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        do {
            try await editor.undo(to: sequence, in: buffer)
            return nil
        } catch NeovimError.incompatible(let message) {
            return message
        } catch {
            return "\(error)"
        }
    }

    package func contextMenu(row: Int, column: Int) async -> ContextMenu? {
        guard phase == .running, let editor else { return nil }
        return try? await editor.contextMenu(row: row, column: column)
    }

    package func runContext(_ choice: ContextChoice, in menu: ContextMenu) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        do {
            try await editor.runContext(choice, in: menu)
            return nil
        } catch {
            return "\(error)"
        }
    }

    /// Diagnostics, lists and TODOs, and trouble.nvim's modes with the items
    /// of `troubleMode` when it names one.
    /// `early` receives everything but the TODO comments as soon as Neovim
    /// has answered.
    package func problemSnapshot(
        troubleMode: String = "", early: (@MainActor @Sendable (ProblemSnapshot) -> Void)? = nil
    ) async -> ProblemSnapshot? {
        guard phase == .running, let editor else { return nil }
        guard var snapshot = try? await editor.problemSnapshot() else { return nil }
        if let trouble = try? await editor.trouble(mode: troubleMode) {
            snapshot.troubleModes = trouble.modes
            snapshot.trouble = trouble.items
            snapshot.troubleMode = troubleMode
        }
        if let early {
            snapshot.todosPending = true
            early(snapshot)
            snapshot.todosPending = false
        }
        // TODO comments in the working directory, with the user's keywords.
        if let context = try? await editor.searchContext(), !context.directory.isEmpty,
            let keywords = try? await editor.todoKeywords()
        {
            let found = await TodoSearch.run(keywords, in: URL(fileURLWithPath: context.directory))
            snapshot.todos = found.todos
            if found.truncated { snapshot.truncated = true }
        }
        return snapshot
    }

    /// Jumps to `problem`. Neovim's reason when it cannot, nil on success.
    package func jump(to problem: Problem) async -> String? {
        guard phase == .running, let editor else { return "Neovim is not ready" }
        do {
            let error = try await editor.jump(to: problem)
            return error.isEmpty ? nil : error
        } catch {
            return "\(error)"
        }
    }

    package func completeCommandLine(_ line: String) async -> [String] {
        guard phase == .running, let editor else { return [] }
        return (try? await editor.completeCommandLine(line)) ?? []
    }

    /// Runs a palette choice. Returns false before Neovim is ready. Errors
    /// from the command itself appear as Neovim messages.
    @discardableResult
    package func runPalette(command: String? = nil, mapping: String? = nil, failed: @escaping () -> Void = {}) -> Bool {
        guard phase == .running, let editor else { return false }
        Task { @MainActor in
            do {
                if let command { try await editor.runPalette(command: command) }
                if let mapping { try await editor.runPalette(mapping: mapping) }
            } catch {
                failed()
            }
        }
        return true
    }

    package func focus(_ focused: Bool) {
        pendingFocus = focused
        sendFocusIfNeeded()
    }

    // Neovim can defer focus and resize until hit-enter is dismissed.
    // Neither RPC may hold up the fast input that dismisses it.
    private func sendFocusIfNeeded() {
        guard phase == .running, let editor, focusTask == nil, let focused = pendingFocus else { return }
        pendingFocus = nil
        focusTask = Task { [weak self] in
            do {
                try await editor.setFocus(focused)
            } catch {
                await self?.reportUIFailure(error)
            }
            self?.focusTask = nil
            self?.sendFocusIfNeeded()
        }
    }

    private func reportUIFailure(_ error: Error) async {
        guard phase == .running, !finishIfExited(error) else { return }
        // A timed out, deferred request is still queued in Neovim. Leave
        // the prompt visible instead of covering it with a failure sheet.
        if case NeovimError.timeout = error, (try? await editor?.awaitingPromptInput()) == true { return }
        if phase == .running { onEvent(.operationFailed(error)) }
    }

    private func drainInput() {
        if !actions.isEmpty { waker.yield(()) }
    }

    private func deliverInput(to editor: NeovimSession) async {
        guard phase != .finished, let action = actions.next() else { return }
        delivering = true
        do {
            try await action.perform(on: editor, clipboard: clipboard)
        } catch {
            if !finishIfExited(error) {
                if phase == .closing {
                    resume(.closeRefused(error))
                } else if phase == .running {
                    onEvent(.operationFailed(error))
                }
            }
        }
        delivering = false
        drainInput()
        if phase == .closing { beginShutdown() }
    }

    /// What keeps Neovim from closing, after it refused.
    package func unsavedBuffers() async -> [UnsavedBuffer] {
        guard phase == .running, let editor else { return [] }
        return (try? await editor.unsavedBuffers()) ?? []
    }

    /// Writes one of them; returns why it could not, or nil once saved.
    package func save(_ buffer: UnsavedBuffer, to path: String = "") async -> String? {
        guard phase == .running, let editor else { return "Neovim is not running." }
        do { return try await editor.save(buffer, to: path) } catch { return "\(error)" }
    }

    /// Set only by the user's answer to the question about unsaved changes,
    /// and only for that one close.
    private var discarding = false

    package func close(discardingChanges: Bool = false) {
        if phase == .running { discarding = discardingChanges }
        switch phase {
        case .idle: finish(nil)
        case .starting, .running:
            // Do not abandon a launch. If attachment succeeds, it owns a
            // potentially modified session and must follow the normal quit path.
            phase = .closing
            beginShutdown()
        case .closing, .finished: break
        }
    }

    private func beginShutdown() {
        guard let editor, !delivering, actions.isEmpty, closeTask == nil else { return }
        closeTask = Task { [weak self] in
            do {
                if !editor.remote, try await editor.awaitingPromptInput() {
                    if !Task.isCancelled { self?.resume(.closeRequiresInput) }
                    return
                }
                if editor.remote {
                    // Closing the window leaves a server it attached to running.
                    try await editor.detach()
                } else {
                    try await editor.shutdown(discardChanges: self?.discarding ?? false)
                }
                self?.finish(nil)
            } catch {
                guard let self, !Task.isCancelled, !self.finishIfExited(error) else { return }
                self.resume(.closeRefused(error))
            }
        }
    }

    // The final RPC and the frame reader can learn of exit in either order.
    // A successful :qall typed in the editor may win a race with Close.
    private func finishIfExited(_ error: Error) -> Bool {
        switch error {
        case NeovimError.closed: finish(nil)
        case NeovimError.exited: finish(error)
        default: return false
        }
        return true
    }

    private func resume(_ event: Event) {
        guard phase == .closing else { return }
        discarding = false
        // The original command may still be waiting for an answer in Neovim.
        // Its late response or timeout must not affect a subsequent close.
        closeTask?.cancel()
        closeTask = nil
        phase = .running
        sendResizeIfNeeded()
        sendFocusIfNeeded()
        drainInput()
        onEvent(event)
    }

    private func finish(_ error: Error?) {
        guard phase != .finished else { return }
        phase = .finished
        waker.finish()
        reader?.cancel()
        workspaceReader?.cancel()
        titleReader?.cancel()
        resizeTask?.cancel()
        focusTask?.cancel()
        inputTask?.cancel()
        closeTask?.cancel()
        editor = nil
        screen = nil
        actions = ActionQueue()
        onEvent(.finished(error))
    }
}
