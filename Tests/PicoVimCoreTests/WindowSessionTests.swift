import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore

// Limit simultaneous process launches under instrumentation. Other suites
// still run concurrently and each session keeps its real asynchronous I/O.
@Suite(.serialized)
@MainActor
struct WindowSessionTests {
    private let initial = GridSize(columns: 80, rows: 24)
    private typealias Events = AsyncThrowingStream<WindowSession.Event, Error>

    private func fixture() -> (WindowSession, Events) {
        let window = WindowSession(size: initial)
        let (events, sink) = Events.makeStream(bufferingPolicy: .bufferingNewest(32))
        window.onEvent = { event in sink.yield(event) }
        return (window, events)
    }

    private func displayed(_ events: Events, _ matches: @Sendable @escaping (Screen) -> Bool = { _ in true })
        async throws -> Screen
    {
        let event = try await nextMatch(in: events, "display") { event in
            if case .display(let screen) = event { return matches(screen) }
            return false
        }
        guard case .display(let screen) = event else { throw NeovimError.closed }
        return screen
    }

    private func finished(_ events: Events) async throws -> Error? {
        let event = try await nextMatch(in: events, "finished") {
            if case .finished = $0 { return true }
            return false
        }
        guard case .finished(let error) = event else { throw NeovimError.closed }
        return error
    }

    @Test func typingInDirtyBufferUsesOneInputRequestAndNoWorkspaceReadsPerKey() async throws {
        let profile = try Profile()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch()
        do {
            let (window, events) = fixture()
            let (models, sink) = AsyncThrowingStream<WorkspaceProjection, Error>.makeStream(
                bufferingPolicy: .bufferingNewest(1))
            window.onWorkspace = { if let model = $0 { sink.yield(model) } }
            window.start { _ in editor }
            _ = try await nextMatch(in: models, "initial workspace")
            #expect(window.input("iX"))
            _ = try await displayed(events) { $0.frame.mode == "insert" && $0.frame.cursor?.column == 1 }
            _ = try await nextMatch(in: models, "modified indicator") { $0.tabs.first?.modified == true }
            let before = await editor.activity()
            for column in 2...33 {
                try #require(window.commit("a"))
                _ = try await displayed(events) { $0.frame.cursor?.column == column }
            }
            let after = await editor.activity()
            #expect(after.requests - before.requests == 32)
            #expect(after.workspaceInvalidations == before.workspaceInvalidations)
            try #require(window.input("<Esc>:qall!<CR>"))
            #expect(try await finished(events) == nil)
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func problemsArriveBeforeTheTodoSearchEnds() async throws {
        let profile = try Profile()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch()
        do {
            let (window, events) = fixture()
            window.start { _ in editor }
            _ = try await displayed(events)
            _ = try await editor.lua(
                "vim.fn.setqflist({ { bufnr = vim.api.nvim_get_current_buf(), lnum = 1, text = 'soon' } })")
            var early: [ProblemSnapshot] = []
            let full = try #require(await window.problemSnapshot { early.append($0) })
            #expect(early.map(\.todosPending) == [true])
            #expect(early.first?.quickfix.map(\.message) == ["soon"])
            #expect(!full.todosPending && full.quickfix == early.first?.quickfix)
            #expect(window.input("<Esc>:qall!<CR>"))
            #expect(try await finished(events) == nil)
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func notificationsArriveAndTheSettingSwitchesLive() async throws {
        let profile = try Profile()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch()
        do {
            let (window, events) = fixture()
            let (notices, sink) = AsyncThrowingStream<EditorNotice, Error>.makeStream(
                bufferingPolicy: .bufferingNewest(8))
            window.onNotice = { sink.yield($0) }
            window.start { _ in editor }
            _ = try await displayed(events)
            #expect(window.input(":lua vim.notify('from the editor', vim.log.levels.WARN)<CR>"))
            #expect(
                try await nextMatch(in: notices, "native notification") {
                    if case .notification = $0 { true } else { false }
                }
                    == .notification(.init(message: "from the editor", level: .warn)))
            // Switching the setting off hands vim.notify back to Neovim, so
            // the message is drawn in the grid instead.
            window.nativeNotifications = false
            let restored = try await editor.lua(
                """
                return vim.wait(3000, function()
                  return debug.getinfo(vim.notify, 'S').source:find('editor', 1, true) ~= nil
                end, 10)
                """)
            #expect(restored == .bool(true))
            #expect(window.input(":lua vim.notify('in the grid')<CR>"))
            _ = try await displayed(events) { $0.frame.contains("in the grid") }
            window.nativeNotifications = true
            let replaced = try await editor.lua(
                """
                return vim.wait(3000, function()
                  return debug.getinfo(vim.notify, 'S').source:find('editor', 1, true) == nil
                end, 10)
                """)
            #expect(replaced == .bool(true))
            #expect(window.input(":lua vim.notify('native again')<CR>"))
            #expect(
                try await nextMatch(in: notices, "native again") {
                    if case .notification = $0 { true } else { false }
                }
                    == .notification(.init(message: "native again")))
            try #require(window.input("<Esc>:qall!<CR>"))
            #expect(try await finished(events) == nil)
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func resizeCoalescesUntilAcknowledgedAndCanReturnToOriginalSize() {
        var queue = ResizeQueue(initial: initial)
        #expect(queue.begin() == nil)
        queue.latest = GridSize(columns: 90, rows: 30)
        #expect(queue.begin() == queue.latest)
        for width in 100...200 {
            queue.latest = GridSize(columns: width, rows: 40)
            #expect(queue.begin() == nil)
        }
        queue.complete(success: true)
        #expect(queue.begin() == GridSize(columns: 200, rows: 40))
        queue.latest = initial
        queue.complete(success: true)
        #expect(queue.begin() == initial)
        queue.complete(success: false)
        #expect(queue.begin() == initial)
        queue.complete(success: true)
        #expect(queue.begin() == nil)
        queue.latest = GridSize(columns: 120, rows: 24)
        #expect(queue.begin() == queue.latest)
        queue.latest = initial
        queue.complete(success: false)
        #expect(queue.begin() == initial)
    }

    @Test func tablinePluginCanTakeAndReturnTheViewportAtRuntime() async throws {
        let profile = try Profile.smoke()
        defer { withExtendedLifetime(profile) {} }
        let (window, events) = fixture()
        // Mirror the host's layout response to the strip appearing or leaving.
        window.onWorkspace = { [weak window] model in
            window?.resize(to: GridSize(columns: 100, rows: model == nil ? 32 : 30))
        }
        window.start { _ in try await profile.launch(width: 100, height: 32) }
        for _ in 0..<3 {
            _ = try await displayed(events) {
                $0.frame.externalTabline && $0.frame.height == 30 && $0.frame.contains("PicoVim input")
            }
            try #require(window.input(":SmokeTabline<CR>"))
            _ = try await displayed(events) {
                !$0.frame.externalTabline && $0.frame.height == 32 && $0.frame.contains("CUSTOM TABS")
            }
            try #require(window.input(":SmokeTabline<CR>"))
        }
        _ = try await displayed(events) {
            $0.frame.externalTabline && $0.frame.height == 30 && !$0.frame.contains("CUSTOM TABS")
        }
        window.close()
        #expect(try await finished(events) == nil)
    }

    @Test func startupPromptDoesNotBlockNativeWorkspaceObservationOrOrderedKeys() async throws {
        let profile = try Profile(
            config: """
                local answer = vim.fn.input('Input needed: ')
                vim.api.nvim_buf_set_name(0, answer)
                vim.cmd('tab split')
                """)
        defer { withExtendedLifetime(profile) {} }
        let (window, events) = fixture()
        let (models, sink) = AsyncThrowingStream<WorkspaceProjection, Error>.makeStream(
            bufferingPolicy: .bufferingNewest(1))
        window.onWorkspace = { if let model = $0 { sink.yield(model) } }
        window.start { _ in try await profile.launch() }
        _ = try await displayed(events) { $0.frame.contains("Input needed:") }
        try #require(window.input("hello.txt<CR>"))
        _ = try await nextMatch(in: models, "workspace after startup prompt") {
            $0.tabs.count == 2 && $0.tabs.allSatisfy { $0.title == "hello.txt" }
        }
        window.close()
        #expect(try await finished(events) == nil)
    }

    @Test func resizeDuringStartupAndRapidChangesReachFinalViewport() async throws {
        let profile = try Profile()
        defer { withExtendedLifetime(profile) {} }
        let (window, events) = fixture()
        window.start { size in try await profile.launch(width: size.columns, height: size.rows) }
        window.resize(to: GridSize(columns: 101, rows: 32))
        _ = try await displayed(events) { $0.frame.width == 101 && $0.frame.height == 32 }
        for i in 1...500 {
            window.resize(to: GridSize(columns: 90 + i % 50, rows: 30 + i % 7))
        }
        window.resize(to: initial)
        let last = try await displayed(events) { $0.frame.width == 80 && $0.frame.height == 24 }
        #expect(last.frame.sequence > 1)
        window.close()
        #expect(try await finished(events) == nil)
        #expect(window.phase == .finished)
        #expect(!window.input("<CR>"))
    }

    @Test func closeDuringStartupWaitsForTheChildAndRunsVimLeave() async throws {
        let profile = try Profile(
            config: """
                vim.api.nvim_create_autocmd('VimLeave', {
                  callback = function() vim.fn.writefile({'left'}, 'exit.txt') end,
                })
                """)
        let (window, events) = fixture()
        window.start { size in try await profile.launch(width: size.columns, height: size.rows) }
        window.close()
        window.close()
        #expect(window.phase == .closing)
        #expect(try await finished(events) == nil)
        let path = profile.root.appendingPathComponent("exit.txt")
        #expect(try String(contentsOf: path, encoding: .utf8) == "left\n")
    }

    @Test func closeDuringStartupCanBeRefusedAndResumePresentation() async throws {
        let profile = try Profile(config: "vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'from init.lua' })")
        let (window, events) = fixture()
        window.start { _ in
            let editor = try await profile.launch()
            _ = try await editor.state()
            return editor
        }
        window.close()
        window.resize(to: GridSize(columns: 93, rows: 31))
        _ = try await nextMatch(in: events, "refused startup quit") {
            if case .closeRefused = $0 { return true }
            return false
        }
        #expect(window.phase == .running)
        let resumed = try await displayed(events) { $0.frame.width == 93 && $0.frame.height == 31 }
        #expect(resumed.frame.rows[0].map(\.text).joined().hasPrefix("from init.lua"))
        #expect(window.input(":write startup.txt<CR>"))
        window.close()
        #expect(try await finished(events) == nil)
        let saved = profile.root.appendingPathComponent("startup.txt")
        #expect(try String(contentsOf: saved, encoding: .utf8) == "from init.lua\n")
    }

    @Test func refusedQuitPreservesEditingAndAnOrderedSaveCanClose() async throws {
        let profile = try Profile()
        let (window, events) = fixture()
        window.start { _ in try await profile.launch() }
        _ = try await displayed(events)
        #expect(!window.input(String(repeating: "x", count: 4097)))
        #expect(window.input("iUnsaved"))
        #expect(window.input(" work<Esc>"))
        _ = try await displayed(events) { $0.frame.rows[0].map(\.text).joined().hasPrefix("Unsaved work") }
        window.close()
        let refused = try await nextMatch(in: events, "refused quit") {
            if case .closeRefused = $0 { return true }
            return false
        }
        guard case .closeRefused(let reason) = refused, case NeovimError.rpc = reason else {
            Issue.record("expected Neovim to reject closing a modified buffer")
            return
        }
        #expect(window.phase == .running)
        #expect(window.input(":write saved.txt<CR>"))
        window.close()
        #expect(try await finished(events) == nil)
        let saved = try String(contentsOf: profile.root.appendingPathComponent("saved.txt"), encoding: .utf8)
        #expect(saved == "Unsaved work\n")
    }

    private func refused(_ events: Events) async throws -> NeovimError {
        let event = try await nextMatch(in: events, "refused close") {
            if case .closeRefused = $0 { return true }
            return false
        }
        guard case .closeRefused(let error) = event, let error = error as? NeovimError else {
            throw NeovimError.closed
        }
        return error
    }

    @Test func aRefusedCloseNamesItsFilesAndSavingThemLetsItClose() async throws {
        let profile = try Profile()
        let named = profile.root.appendingPathComponent("notes.txt")
        try "before\n".write(to: named, atomically: true, encoding: .utf8)
        let (window, events) = fixture()
        window.start { _ in try await profile.launch() }
        _ = try await displayed(events)
        #expect(window.input("iuntitled<Esc>:set hidden | edit notes.txt<CR>ccafter<Esc>"))
        _ = try await displayed(events) { $0.frame.rows[0].map(\.text).joined().hasPrefix("after") }
        window.close()
        #expect(try await refused(events).protectsWork)
        let buffers = await window.unsavedBuffers()
        try #require(buffers.count == 2)
        #expect(buffers[0].name.isEmpty && buffers[1].name.hasSuffix("/notes.txt"))

        // A failed save says why, and nothing closes or is lost.
        let nowhere = profile.root.appendingPathComponent("missing/file.txt").path
        #expect(await window.save(buffers[0], to: nowhere)?.contains("E212") == true)
        #expect(await window.save(buffers[0])?.contains("E32") == true, "no name to save it under")
        #expect(window.phase == .running)

        #expect(await window.save(buffers[1]) == nil)
        #expect(try String(contentsOf: named, encoding: .utf8) == "after\n")
        #expect(await window.unsavedBuffers().map(\.id) == [buffers[0].id])
        let odd = profile.root.appendingPathComponent("a file % #1.txt")
        #expect(await window.save(buffers[0], to: odd.path) == nil)
        #expect(try String(contentsOf: odd, encoding: .utf8) == "untitled\n")
        window.close()
        #expect(try await finished(events) == nil)
    }

    @Test func onlyAnExplicitDiscardClosesOverUnsavedChanges() async throws {
        let profile = try Profile()
        let named = profile.root.appendingPathComponent("notes.txt")
        try "before\n".write(to: named, atomically: true, encoding: .utf8)
        let (window, events) = fixture()
        window.start { _ in try await profile.launch() }
        _ = try await displayed(events)
        #expect(window.input(":edit notes.txt<CR>ccafter<Esc>"))
        _ = try await displayed(events) { $0.frame.rows[0].map(\.text).joined().hasPrefix("after") }
        for _ in 0..<2 {
            window.close()
            #expect(try await refused(events).protectsWork)
            #expect(window.phase == .running)
        }
        window.close(discardingChanges: true)
        #expect(try await finished(events) == nil)
        #expect(try String(contentsOf: named, encoding: .utf8) == "before\n")
    }

    @Test func aRunningTerminalIsNamedAndCanBeClosedAnyway() async throws {
        let profile = try Profile()
        let (window, events) = fixture()
        window.start { _ in try await profile.launch() }
        _ = try await displayed(events)
        #expect(window.input(":terminal /bin/cat<CR>"))
        _ = try await displayed(events) { $0.frame.title.contains("cat") || $0.frame.mode == "normal" }
        for _ in 0..<100 where await window.unsavedBuffers().isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await window.unsavedBuffers().map(\.name) == ["cat"])
        #expect(await window.unsavedBuffers().map(\.running) == [true])
        // Neovim 0.13 quits over a running job; older versions refuse (E948).
        window.close(discardingChanges: true)
        #expect(try await finished(events) == nil)
    }

    @Test func theQuestionSaysWhatWouldBeLost() {
        let untitled = UnsavedBuffer(id: 1, name: "")
        let file = UnsavedBuffer(id: 2, name: "/project/main.lua")
        let shell = UnsavedBuffer(id: 3, name: "zsh", running: true)
        var prompt = UnsavedPrompt([untitled], quitting: true)
        #expect(prompt.title == "Do you want to save the changes to the untitled file?")
        #expect(prompt.save == "Save" && prompt.discard == "Quit Without Saving")
        #expect(prompt.details == "Your changes will be lost if you don’t save them.")
        prompt = UnsavedPrompt([untitled, file, shell], quitting: false)
        #expect(prompt.title == "2 files have unsaved changes.")
        #expect(prompt.details.contains("“main.lua”") && prompt.details.contains("zsh"))
        #expect(prompt.save == "Save All" && prompt.discard == "Close Without Saving")
        prompt = UnsavedPrompt([shell], quitting: false)
        #expect(prompt.title == "“zsh” is still running." && prompt.details == "Closing stops it.")
        #expect(prompt.save == nil && prompt.discard == "Close Anyway")
        // Neovim refused but nothing is listed: still a choice, never a dead end.
        prompt = UnsavedPrompt([], quitting: true)
        #expect(prompt.title == "You have unsaved changes." && prompt.save == nil)
        #expect(!NeovimError.rpc(method: "nvim_command", code: 0, message: "queued input").protectsWork)
    }

    @Test func startupFailureTerminatesOnceAndReleasesOwner() async throws {
        weak var released: WindowSession?
        do {
            let (window, events) = fixture()
            released = window
            var terminalCount = 0
            let record = window.onEvent
            window.onEvent = { event in
                if case .finished = event { terminalCount += 1 }
                record(event)
            }
            window.start { _ in throw NeovimError.executableNotFound("missing") }
            let failure = try await finished(events)
            #expect(failure as? NeovimError == .executableNotFound("missing"))
            window.close()
            #expect(terminalCount == 1)
        }
        #expect(released == nil)
    }

    @Test func closeDrainsAcceptedEditsEvenBeforeTheNextFrame() async throws {
        let profile = try Profile()
        let (window, events) = fixture()
        window.start { _ in try await profile.launch() }
        _ = try await displayed(events)
        #expect(window.input("iSave this<Esc>"))
        window.close()
        let result = try await nextMatch(in: events, "close after input") {
            if case .display = $0 { return false }
            return true
        }
        guard case .closeRefused = result else {
            Issue.record("closing bypassed the last accepted input")
            return
        }
        #expect(window.input(":write last.txt<CR>"))
        window.close()
        #expect(try await finished(events) == nil)
        let file = profile.root.appendingPathComponent("last.txt")
        #expect(try String(contentsOf: file, encoding: .utf8) == "Save this\n")
    }

    @Test func closeDoesNotHideRejectedInput() async throws {
        let profile = try Profile()
        defer { withExtendedLifetime(profile) {} }
        let (window, events) = fixture()
        window.start { _ in try await profile.launch() }
        _ = try await displayed(events)
        // Incomplete key notation makes nvim_input accept zero bytes.
        #expect(window.input("<"))
        window.close()
        let result = try await nextMatch(in: events, "failed input during close") {
            if case .display = $0 { return false }
            return true
        }
        guard case .closeRefused(let error) = result, case NeovimError.transport = error else {
            Issue.record("closing hid a failed input request")
            return
        }
        #expect(window.phase == .running)
        window.close()
        #expect(try await finished(events) == nil)
    }

    @Test(arguments: [0, 420])
    func keyboardQuitRacingCloseFinishesWithoutARefusal(escapes: Int) async throws {
        let profile = try Profile()
        defer { withExtendedLifetime(profile) {} }
        let (window, events) = fixture()
        window.start { _ in try await profile.launch() }
        _ = try await displayed(events)
        // A burst crosses the input chunk boundary, leaving an RPC in
        // flight when the first command has already exited the editor.
        try #require(window.input(":qall<CR>" + String(repeating: "<Esc>", count: escapes)))
        window.close()
        let event = try await nextMatch(in: events, "keyboard quit and close") {
            if case .display = $0 { return false }
            return true
        }
        guard case .finished(nil) = event else {
            Issue.record("clean keyboard quit produced \(event)")
            return
        }
        #expect(window.phase == .finished)
    }

    @Test func closingAtAStartupErrorLeavesThePromptAndBufferAvailable() async throws {
        let profile = try Profile(
            config: """
                vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'from broken init' })
                error('invalid startup fixture')
                """)
        let (window, events) = fixture()
        window.focus(true)
        window.start { _ in try await profile.launch(timeout: 1) }
        window.resize(to: GridSize(columns: 104, rows: 30))
        _ = try await displayed(events) { screen in
            screen.frame.rows.contains { $0.map(\.text).joined().contains("Press ENTER") }
        }
        window.close()
        let event = try await nextMatch(in: events, "startup prompt remains interactive") {
            if case .display = $0 { return false }
            return true
        }
        guard case .closeRequiresInput = event else {
            Issue.record("quit was sent behind a blocking startup prompt")
            return
        }
        try #require(window.input("<CR>"))
        _ = try await displayed(events) {
            $0.frame.width == 104 && $0.frame.rows[0].map(\.text).joined().hasPrefix("from broken init")
        }
        try #require(window.input(":write recovered.txt<CR>"))
        window.close()
        #expect(try await finished(events) == nil)
        let saved = profile.root.appendingPathComponent("recovered.txt")
        #expect(try String(contentsOf: saved, encoding: .utf8) == "from broken init\n")
    }

    @Test func confirmPromptAcceptsCancellationAndPreservesEditsDuringResize() async throws {
        let profile = try Profile(config: "vim.o.confirm = true")
        let editor = try await profile.launch()
        let (window, events) = fixture()
        window.start { _ in editor }
        _ = try await displayed(events)
        #expect(window.input("iStill here<Esc>"))
        _ = try await displayed(events) { $0.frame.rows[0].map(\.text).joined().hasPrefix("Still here") }
        window.resize(to: GridSize(columns: 100, rows: 25))
        window.close()
        window.close()
        window.resize(to: GridSize(columns: 122, rows: 35))
        _ = try await nextMatch(in: events, "release application termination for the prompt") {
            if case .closeRequiresInput = $0 { return true }
            return false
        }
        _ = try await displayed(events) { screen in
            screen.frame.rows.contains { $0.map(\.text).joined().contains("Save changes") }
        }
        window.close()
        _ = try await nextMatch(in: events, "repeat close while awaiting an answer") {
            if case .closeRequiresInput = $0 { return true }
            return false
        }
        try #require(window.input("<Esc>"))
        _ = try await displayed(events) { screen in
            screen.frame.width == 122 && screen.frame.height == 35
                && !screen.frame.rows.contains { $0.map(\.text).joined().contains("Save changes") }
        }
        #expect(window.phase == .running)
        #expect(try await editor.state().listedBuffers.first?.modified == true)
        #expect(window.input(":write kept.txt<CR>"))
        window.close()
        let error = try await finished(events)
        #expect(error == nil)
        let saved = profile.root.appendingPathComponent("kept.txt")
        #expect(try String(contentsOf: saved, encoding: .utf8) == "Still here\n")
    }

    @Test func demoCanReleaseItsProfileBeforeTheWindowIsDestroyed() async throws {
        var owner: Profile? = try Profile.demo()
        let root = try #require(owner?.root)
        let (window, events) = fixture()
        window.start { [weak owner] _ in
            guard let owner else { throw NeovimError.closed }
            return try await owner.launch(width: 112, height: 32)
        }
        _ = try await displayed(events) { $0.palette.normal.background == 0x17202a }
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("evening.lua").path))
        window.close()
        #expect(try await finished(events) == nil)
        owner = nil
        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(window.phase == .finished)
    }

    @Test func unexpectedExitEndsWindowWithDiagnostics() async throws {
        let profile = try Profile()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch()
        let (window, events) = fixture()
        window.start { _ in editor }
        _ = try await displayed(events)
        do {
            try await editor.rpc.call("nvim_exec_lua", [.string("os.exit(18)"), .array([])])
            Issue.record("exited child returned successfully")
        } catch NeovimError.exited {}
        let failure = try await finished(events)
        guard case .exited(let status, false, _) = failure as? NeovimError else {
            Issue.record("missing error from frame stream")
            return
        }
        #expect(status == 18 && window.phase == .finished)
    }

    @Test func activationReachesNeovimFocusAutocommands() async throws {
        let profile = try Profile(
            config: """
                vim.api.nvim_create_autocmd({'FocusGained', 'FocusLost'}, {
                  callback = function(ev)
                    vim.api.nvim_buf_set_lines(0, 0, -1, false, {ev.event})
                    vim.bo.modified = false
                  end,
                })
                """)
        defer { withExtendedLifetime(profile) {} }
        let (window, events) = fixture()
        window.start { _ in try await profile.launch() }
        _ = try await displayed(events)
        window.focus(false)
        _ = try await displayed(events) { $0.frame.rows[0].map(\.text).joined().hasPrefix("FocusLost") }
        window.focus(true)
        _ = try await displayed(events) { $0.frame.rows[0].map(\.text).joined().hasPrefix("FocusGained") }
        window.close()
        #expect(try await finished(events) == nil)
    }

    @Test func startupPromptAcceptsAnAnswerWhileFocusAndResizeArePending() async throws {
        let profile = try Profile(
            config: """
                local answer = vim.fn.input('Workspace name: ')
                vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'Opened ' .. answer })
                vim.bo.modified = false
                """)
        defer { withExtendedLifetime(profile) {} }
        let (window, events) = fixture()
        window.focus(true)
        window.start { _ in try await profile.launch() }
        window.resize(to: GridSize(columns: 104, rows: 32))
        _ = try await displayed(events) { screen in
            screen.frame.rows.contains { $0.map(\.text).joined().contains("Workspace name:") }
        }
        #expect(window.input("demo<CR>"))
        _ = try await displayed(events) {
            $0.frame.width == 104 && $0.frame.height == 32
                && $0.frame.rows[0].map(\.text).joined().hasPrefix("Opened demo")
        }
        window.close()
        #expect(try await finished(events) == nil)
    }

    @Test func explicitExecutableWinsAndInvalidOverrideDoesNotFallThrough() throws {
        let profile = try Profile()
        defer { withExtendedLifetime(profile) {} }
        let installed = try NeovimSession.resolveExecutable(profile.executable, environment: profile.environment)
        let bad = ["PATH": installed.deletingLastPathComponent().path, "PICOVIM_NVIM": "relative"]
        #expect(try NeovimSession.resolveExecutable(installed, environment: bad) == installed)
        #expect(throws: NeovimError.executableNotFound("relative")) {
            try NeovimSession.resolveExecutable(nil, environment: bad)
        }
        #expect(try NeovimSession.resolveExecutable(nil, environment: ["PICOVIM_NVIM": installed.path]) == installed)
        #expect(throws: NeovimError.self) {
            try NeovimSession.resolveExecutable(profile.root, environment: profile.environment)
        }
    }
}
