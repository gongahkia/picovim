import AppKit
import PicoVimCore
import PicoVimMac
import PicoVimPresentation

/// With `PICOVIM_MEASURE_PAGES=1`, opens every panel and Settings page in a
/// window that is never shown, prints how long each takes and quits. Names,
/// such as `Settings,Problems`, choose some of them. It uses the real
/// preferences and Neovim configuration but saves nothing.
///
/// *Drawn* is the time from the request to the page's first drawing, *filled*
/// to the last change of its contents. *Work* is the millions of processor
/// instructions until drawn: unlike the times, other programs hardly affect
/// it. The window server, the display and the panels' short fade are not
/// included.
@MainActor
enum PageTiming {
    nonisolated private static let request = ProcessInfo.processInfo.environment["PICOVIM_MEASURE_PAGES"] ?? ""
    nonisolated static let enabled = !request.isEmpty
    private static func wanted(_ name: String) -> Bool {
        request == "1" || request.split(separator: ",").contains { $0 == name }
    }
    private static let runs = 5
    private typealias Sample = (drawn: Double, filled: Double, work: Double)

    /// What a measurement must not touch: history, swap files and sessions.
    static func adjust(_ configuration: WindowConfiguration) -> WindowConfiguration {
        var result = configuration
        result.options = adjust(configuration.options)
        result.look.sessions = false
        return result
    }

    static func adjust(_ options: LaunchOptions) -> LaunchOptions {
        var result = options
        result.editorOptions += ["-n", "-i", "NONE"]
        return result
    }

    /// What Neovim attaches with before the window is there to ask.
    static let size = GridSize(columns: 80, rows: 24)

    static func run(
        _ controller: EditorWindowController, preferences: Preferences, palette: @escaping () -> [PaletteEntry]
    ) async {
        guard let window = controller.window, let content = window.contentView,
            let editor = descendants(content).compactMap({ $0 as? EditorView }).first
        else { return finish("No window") }
        // Shown as they come, also through a pipe.
        // Without a window on screen, macOS would slow the process down.
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical], reason: "Measuring")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        setvbuf(stdout, nil, _IOLBF, 0)
        let start = ContinuousClock.now
        while editor.screen == nil {
            guard start.duration(to: .now) < .seconds(20) else { return finish("Neovim did not start") }
            try? await Task.sleep(for: .milliseconds(1))
        }
        // Plugins and language servers that start with the file.
        try? await Task.sleep(for: .seconds(4))

        if wanted("Settings") { settings(preferences) }
        print("\nPanel, ms            first: drawn   filled     work   then: drawn   filled     work")
        let pages: [(String, () -> Void)] = [
            ("Command Palette", { controller.togglePalette(appEntries: palette()) }),
            ("Go to File", { controller.toggleGoToFile() }),
            ("Find in Files", { controller.showFindInFiles() }),
            ("Symbols", { controller.toggleSymbols(.document) }),
            ("Workspace Symbols", { controller.toggleSymbols(.workspace) }),
            ("References", { controller.toggleReferences() }),
            ("Call Hierarchy", { controller.toggleCallHierarchy() }),
            ("Problems", { controller.toggleProblems() }),
            ("Source Control", { controller.toggleSourceControl() }),
            ("Packages", { controller.togglePackages() }),
            ("Notifications", { controller.toggleNotifications() }),
            ("Recent Files", { controller.showSwitcher() }),
            ("Marks & Registers", { controller.toggleMarks() }),
            ("Undo History", { controller.toggleUndoHistory() }),
            ("Spelling", { controller.toggleSpelling() }),
            ("Language Servers", { controller.toggleLanguageServers() }),
            ("Tests", { controller.toggleTests() }),
            ("Debugger", { controller.toggleDebugPanel() }),
            ("Harpoon", { controller.toggleHarpoon() }),
            ("Sidebar", { controller.toggleSidebar() }),
            ("Markdown Preview", { controller.toggleMarkdownPreview() }),
        ]
        for (name, open) in pages where wanted(name) {
            var samples: [Sample] = []
            for _ in 0..<runs {
                guard let sample = await measure(in: content, open: open) else { break }
                samples.append(sample)
            }
            row(name, samples)
        }
        finish(nil)
    }

    /// Opens a page, draws it, waits for it to stop changing and closes it.
    private static func measure(in content: NSView, open: () -> Void) async -> Sample? {
        let before = Set(content.subviews.map(ObjectIdentifier.init))
        func added() -> NSView? { content.subviews.first { !before.contains(ObjectIdentifier($0)) } }
        let start = ContinuousClock.now
        let cpu = work()
        open()
        while added() == nil {
            guard start.duration(to: .now) < .seconds(3) else { return nil }
            try? await Task.sleep(for: .microseconds(200))
        }
        guard let page = added() else { return nil }
        content.layoutSubtreeIfNeeded()
        draw(page)
        let drawn = ms(start)
        let used = work() - cpu
        var filled = drawn
        var last = signature(page)
        var quiet = ContinuousClock.now
        while quiet.duration(to: .now) < .milliseconds(500), start.duration(to: .now) < .seconds(8) {
            try? await Task.sleep(for: .milliseconds(1))
            let next = signature(page)
            guard next != last else { continue }
            last = next
            draw(page)
            filled = ms(start)
            quiet = .now
        }
        // Asking for an open page again closes it, except for a few panels.
        if let panel = page as? OverlayPanel { panel.close() } else { open() }
        let closing = ContinuousClock.now
        while page.superview != nil, closing.duration(to: .now) < .seconds(1) {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return page.superview == nil ? (drawn, filled, used) : nil
    }

    private static func settings(_ preferences: Preferences) {
        var opened: [Sample] = []
        var pages: [String: [Sample]] = [:]
        var names: [String] = []
        for _ in 0..<runs {
            let start = ContinuousClock.now
            let cpu = work()
            let controller = SettingsWindowController(preferences) { _ in }
            guard let view = controller.window?.contentView else { return }
            view.layoutSubtreeIfNeeded()
            draw(view)
            opened.append((ms(start), ms(start), work() - cpu))
            guard let picker = descendants(view).compactMap({ $0 as? NSSegmentedControl }).first else { return }
            names = (0..<picker.segmentCount).map { picker.label(forSegment: $0) ?? "" }
            // The last page first, so that each one is a change.
            for index in [picker.segmentCount - 1] + Array(0..<picker.segmentCount) {
                let start = ContinuousClock.now
                let cpu = work()
                picker.selectedSegment = index
                picker.sendAction(picker.action, to: picker.target)
                view.layoutSubtreeIfNeeded()
                draw(view)
                pages[names[index], default: []].append((ms(start), ms(start), work() - cpu))
            }
        }
        print("\nSettings, ms         first: drawn   filled     work   then: drawn   filled     work")
        for (name, times) in [("Opening the window", opened)] + names.map({ ($0, pages[$0] ?? []) }) {
            row(name, times)
        }
    }

    /// Draws what changed and hands it to the window server, as the app does.
    /// `cacheDisplay` would render all of it again in software, several times
    /// the work of opening most pages.
    private static func draw(_ view: NSView) {
        view.displayIfNeeded()
        CATransaction.flush()
    }

    private static func descendants(_ view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(descendants)
    }

    /// Changes whenever rows or labels do.
    private static func signature(_ page: NSView) -> Int {
        var hasher = Hasher()
        for view in descendants(page) {
            if let table = view as? NSTableView {
                hasher.combine(table.numberOfRows)
            } else if let field = view as? NSTextField, !field.isHidden {
                hasher.combine(field.stringValue)
            }
        }
        return hasher.finalize()
    }

    private static func row(_ name: String, _ samples: [Sample]) {
        guard let first = samples.first, samples.count >= runs else {
            print("\(pad(name))not measured (\(samples.count) of \(runs) opened)")
            return
        }
        let rest = samples.dropFirst()
        func text(_ values: [Double]) -> String { values.map(number).joined(separator: "  ") }
        print(
            "\(pad(name))      \(text([first.drawn, first.filled, first.work]))        "
                + text([best(rest.map(\.drawn)), best(rest.map(\.filled)), best(rest.map(\.work))]))
    }

    /// Instructions this process has run, in millions.
    private static func work() -> Double {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        return result == 0 ? Double(usage.ri_instructions) / 1e6 : 0
    }

    private static func finish(_ failure: String?) {
        if let failure { print("Could not measure: \(failure)") }
        fflush(stdout)
        exit(failure == nil ? 0 : 1)
    }

    private static func ms(_ start: ContinuousClock.Instant) -> Double {
        let time = start.duration(to: .now).components
        return Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15
    }
    private static func best(_ values: [Double]) -> Double { values.min() ?? 0 }
    private static func pad(_ text: String) -> String { text.padding(toLength: 20, withPad: " ", startingAt: 0) }
    private static func number(_ value: Double) -> String { String(format: "%7.1f", value) }
}
