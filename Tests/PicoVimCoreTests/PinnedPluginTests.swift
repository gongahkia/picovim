import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore

private let pluginRoot = ProcessInfo.processInfo.environment["PICOVIM_PLUGIN_ROOT"]
/// A comma-separated subset, such as `notify,fidget`, for a focused run.
private let pluginOnly = ProcessInfo.processInfo.environment["PICOVIM_PLUGIN_ONLY"]?.split(separator: ",").map(
    String.init)

@Suite(.serialized, .enabled(if: pluginRoot != nil, "Run Scripts/verify-plugins to fetch the pinned test sources"))
struct PinnedPluginTests {
    enum Scenario: String, CaseIterable, Sendable {
        case lazy, telescope, snacks, nvimtree, neotree, oil, whichkey, bufferline, lualine, cmp, blink, gitsigns,
            treesitter, lspconfig, mason, luasnip, autopairs, comment, ibl, colors, conform, trouble, todo, notify,
            noice, fidget, fugitive, diffview, dap, flash, toggleterm, fzflua, lazygit, zenmode, twilight, undotree,
            markdown, packages,
            // Plugins PicoVim's own surfaces stand aside for.
            satellite, nvimscrollbar, scrollview, persistence, autosession, possession, minisessions, dropbar,
            barbecue, gitblame, gitsignsblame, mdplugins,
            // Native surfaces over a plugin that stays in charge.
            telescopepicker, snackspicker, harpoon, dapinspect,
            // Plugins the 19 December surfaces stand aside for, loaded late.
            tscontext, colorizer, hipatterns, lightbulbplugin, tinyinline, neominimap, minimap, neotest,
            // Popular plugins the 25 December surfaces read from.
            airline, lightline, ministatusline, gitgutter, minidiff,
            minipick, harpoon1, vimplug, coc, avante, codecompanion, copilotchat
    }

    @Test(arguments: Scenario.allCases.filter { pluginOnly?.contains($0.rawValue) ?? true })
    func interaction(_ scenario: Scenario) async throws {
        let root = try #require(pluginRoot)
        try #require(root.hasPrefix("/"))
        // Encode bytes, including quotes and spaces, without interpreting paths as Lua.
        func lua(_ text: String) -> String { "'" + text.utf8.map { String(format: "\\%03d", $0) }.joined() + "'" }
        let peer = fixtureDirectory.appendingPathComponent("lsp-peer.py").path
        let fixture = try String(contentsOf: fixtureDirectory.appendingPathComponent("plugins.lua"), encoding: .utf8)
        let config = "local root, scenario, peer = \(lua(root)), '\(scenario.rawValue)', \(lua(peer))\n" + fixture
        try await withEditor(config: config) { editor in
            do {
                _ = try await nextMatch(in: editor.frames, "startup of \(scenario)") {
                    $0.contains("local PicoCandidate")
                }
                #expect(try await editor.lua("return vim.g.fixture_loaded") == .string(scenario.rawValue))
                let native = ProcessInfo.processInfo.environment["PICOVIM_PLUGIN_UI"] != "composed"
                if native {
                    try await editor.watchWorkspace()
                    let (_, initial) = try await nextWorkspace(editor, "initial plugin state")
                    if !initial.state.customTabline { try await editor.setNativeTabline(true) }
                }
                try await editor.resize(width: 120, height: 36)
                let viewport = try await nextMatch(in: editor.frames, "plugin viewport") {
                    $0.width == 120 && $0.height == 36
                }
                if scenario == .bufferline {
                    let line = viewport.rows[0].map(\.text).joined()
                    #expect(line.contains("alpha.lua") && line.contains("zeta.lua"))
                }
                try await exercise(scenario, in: editor)
                let message = try await editor.lua("return vim.v.errmsg")
                #expect(message == .string(""))
            } catch {
                if (try? await editor.awaitingPromptInput()) == true { try? await editor.input("<CR>") }
                let info = try? await editor.lua(
                    """
                    return {vim.bo.filetype,vim.fn.mode(),vim.v.errmsg,
                            vim.fn.execute('messages'):sub(-1000), vim.api.nvim_get_current_line()}
                    """)
                print("Plugin \(scenario) failed: \(error), state: \(String(describing:info))")
                throw error
            }
        }
    }

    /// With nvim-notify, noice or fidget loaded, PicoVim's notice observer
    /// leaves `vim.notify` to the plugin and sends nothing. nvim-notify does
    /// not show progress, so there PicoVim still does (`progress: false`).
    private func picoVimStandsAside(_ editor: NeovimSession, progress: Bool = true) async throws {
        try await editor.watchNotices(notifications: true)
        _ = try await editor.lua(
            """
            if not package.loaded.fidget then vim.notify('PicoVim aside check') end
            if \(progress) then
              vim.api.nvim_exec_autocmds('LspProgress', { pattern = 'begin', data = { client_id = 1,
                params = { token = 'aside', value = { kind = 'begin', title = 'Aside' } } } })
            end
            """)
        let notices = editor.notices
        let received = await withTaskGroup(of: EditorNotice?.self) { group in
            group.addTask {
                var iterator = notices.makeAsyncIterator()
                return await iterator.next()
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(1))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        #expect(received == nil, "PicoVim must stand aside for the configured plugin")
    }

    /// The first package snapshot within 15 seconds that satisfies `predicate`.
    private func packages(
        _ editor: NeovimSession, _ label: String, _ predicate: (PackageSnapshot) -> Bool
    ) async throws -> PackageSnapshot {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(15)
        while true {
            let snapshot = try await editor.packageSnapshot()
            if predicate(snapshot) { return snapshot }
            guard clock.now < deadline else {
                Issue.record("Timed out waiting for \(label): \(snapshot.tools)")
                return snapshot
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// The first notice `pick` accepts, poking Neovim with `poke` meanwhile;
    /// nil after 8 seconds.
    /// Whether any notice matching `pick` arrives within `duration`.
    private func noNotice(
        _ editor: NeovimSession, for duration: Duration, poke: String, _ pick: (EditorNotice) -> Bool
    ) async throws -> Bool {
        var notices = editor.notices.makeAsyncIterator()
        let channel = editor.capabilities.channel
        let marker = Task {
            try await Task.sleep(for: duration)
            _ = try await editor.lua("vim.rpcnotify(\(channel), 'picovim_line', { line = -1 })")
        }
        defer { marker.cancel() }
        let poker = Task {
            while !Task.isCancelled {
                _ = try? await editor.lua(poke)
                try await Task.sleep(for: .milliseconds(300))
            }
        }
        defer { poker.cancel() }
        while let next = await notices.next() {
            if case .line(let line) = next, line.line == -1 { return false }
            if pick(next) { return true }
        }
        return false
    }

    private func notice<T>(
        _ editor: NeovimSession, _ label: String, poke: String = "", _ pick: (EditorNotice) -> T?
    ) async throws -> T? {
        var notices = editor.notices.makeAsyncIterator()
        let channel = editor.capabilities.channel
        // A line notice with line -1 marks the end of the wait.
        let marker = Task {
            try await Task.sleep(for: .seconds(8))
            _ = try await editor.lua("vim.rpcnotify(\(channel), 'picovim_line', { line = -1 })")
        }
        defer { marker.cancel() }
        let poker = Task {
            while !Task.isCancelled, !poke.isEmpty {
                _ = try? await editor.lua(poke)
                try await Task.sleep(for: .milliseconds(300))
            }
        }
        defer { poker.cancel() }
        while let next = await notices.next() {
            if case .line(let line) = next, line.line == -1 { break }
            if let found = pick(next) { return found }
        }
        Issue.record("no matching notice: \(label)")
        return nil
    }

    /// The scrollbar observer reports `plugin` and draws nothing.
    /// The sticky scope header shows over a nested function, then gives way
    /// once nvim-treesitter-context is loaded, whose own header appears.
    private func scopeStandsAside(_ editor: NeovimSession) async throws {
        try await editor.input(":edit nested.lua<CR>20Gzt5j")
        try await editor.watchScope(enabled: true)
        let shown = try await notice(editor, "scope shown", poke: "vim.cmd('doautocmd WinScrolled')") {
            if case .scope(let snapshot) = $0, !snapshot.windows.isEmpty { return snapshot }
            return nil
        }
        #expect(shown?.windows.first?.lines.map(\.text).first == "function M.outer()")
        _ = try await editor.lua(
            "vim.opt.rtp:prepend(vim.g.picovim_tscontext) vim.cmd('runtime! plugin/treesitter-context.lua')")
        let aside = try await notice(editor, "scope aside", poke: "vim.cmd('doautocmd WinScrolled')") {
            if case .scope(let snapshot) = $0, snapshot.windows.isEmpty { return snapshot }
            return nil
        }
        #expect(aside != nil)
        // treesitter-context draws its own header as a float.
        _ = try await nextMatch(in: editor.frames, "treesitter-context header") {
            $0.rows[0].map(\.text).joined().hasPrefix("function M.outer()")
        }
        try await editor.watchScope(enabled: false)
    }

    /// Colour previews show over a CSS file, then give way once `load`
    /// starts the plugin.
    private func colorsStandAside(_ editor: NeovimSession, load: String) async throws {
        try await editor.input(":edit paint.css<CR>")
        try await editor.watchColors(enabled: true)
        let shown = try await notice(editor, "colours shown", poke: "vim.cmd('doautocmd WinScrolled')") {
            if case .colors(let snapshot) = $0, !snapshot.swatches.isEmpty { return snapshot }
            return nil
        }
        #expect(shown?.swatches.map(\.text) == ["#ff8800", "red"])
        _ = try await editor.lua(load)
        let aside = try await notice(editor, "colours aside", poke: "vim.cmd('doautocmd TextChanged')") {
            if case .colors(let snapshot) = $0, snapshot.swatches.isEmpty { return snapshot }
            return nil
        }
        #expect(aside != nil)
        try await editor.watchColors(enabled: false)
    }

    /// The Tests panel's view of neotest: discovery, a run with a pass, a
    /// failure and a test still running, results rolled up to the file, and
    /// each action through neotest.
    private func neotestScenario(_ editor: NeovimSession) async throws {
        func tree(_ description: String, seconds: Double = 10, _ matches: (TestTree) -> Bool) async throws
            -> TestTree
        {
            let deadline = Date().addingTimeInterval(seconds)
            var last: TestTree?
            while Date() < deadline {
                let found = try await editor.testTree()
                if matches(found) { return found }
                last = found
                try await Task.sleep(for: .milliseconds(50))
            }
            throw NeovimError.timeout("\(description); last \(String(describing: last))")
        }
        // neotest looks for tests only once something asks it to.
        let idle = try await editor.testTree()
        #expect(idle.loaded && idle.ready && idle.items.isEmpty)

        // Signs, and so statuses, come from files open in a buffer.
        try await editor.input(":edit math_spec.txt<CR>")
        guard case .string(let path) = try await editor.lua("return vim.fn.expand('%:p')") else {
            Issue.record("no path")
            return
        }
        // The first run makes neotest look for tests, then runs them.
        #expect(try await editor.test(.run(path)) == nil)
        let done = try await tree("results") { tree in
            tree.items.first { $0.name == "slow_sum" }?.status == .passed
        }
        let names = done.items.map { "\($0.depth) \($0.kind) \($0.name)" }
        #expect(names.contains("1 file math_spec.txt") && names.contains("2 test fails_on_zero"), "\(names)")
        #expect(done.items.filter { $0.kind == "test" }.count == 4 && done.counts.total == 4)
        let file = try #require(done.items.first { $0.name == "math_spec.txt" })
        let adds = try #require(done.items.first { $0.name == "adds" })
        let slow = try #require(done.items.first { $0.name == "slow_sum" })
        #expect(adds.line == 1 && adds.path == file.path && file.id == path)
        let statuses = done.items.filter { $0.path == file.path }.map { "\($0.name) \($0.status.rawValue)" }
        #expect(statuses == ["math_spec.txt failed", "adds passed", "fails_on_zero failed", "slow_sum passed"])
        #expect(done.counts.failed == 1 && done.counts.passed == 2 && done.counts.running == 0)

        // A rerun shows in the count of running tests, then clears.
        #expect(try await editor.test(.run(slow.id)) == nil)
        _ = try await tree("running") { $0.counts.running == 1 }
        _ = try await tree("finished") { $0.counts.running == 0 }
        #expect(try await editor.test(.runLast) == nil)
        #expect(try await editor.test(.stop) == nil)
        #expect(try await editor.test(.output(adds.id)) == nil)
        // The output opens a little later and takes the cursor.
        _ = try await editor.lua(
            """
            vim.wait(3000, function()
              for _, window in ipairs(vim.api.nvim_list_wins()) do
                if vim.api.nvim_win_get_config(window).relative ~= '' then
                  vim.api.nvim_win_close(window, true)
                  return true
                end
              end
            end, 10)
            """)
        _ = try await editor.lua("vim.cmd('silent! only | silent! bwipeout! #')")
        #expect(try await editor.test(.open(path: file.path, line: 4)) == nil)
        let cursor = try await editor.lua("return { vim.fn.expand('%:t'), vim.fn.line('.') }")
        #expect(cursor == .array([.string("math_spec.txt"), .int(4)]))
    }

    /// The minimap shows, then gives way once the plugin loads late.
    private func minimapStandsAside(_ editor: NeovimSession, plugin: String, start: String) async throws {
        try await editor.input(":edit long.lua<CR>")
        try await editor.watchMinimap(enabled: true)
        let shown = try await notice(editor, "minimap shown", poke: "vim.cmd('redraw')") {
            if case .minimap(let snapshot) = $0, !snapshot.windows.isEmpty { return snapshot }
            return nil
        }
        #expect(shown?.windows.first?.lines == 200)
        let root = try #require(ProcessInfo.processInfo.environment["PICOVIM_PLUGIN_ROOT"])
        _ = try await editor.lua("vim.opt.runtimepath:prepend([==[\(root)/\(plugin)]==])")
        _ = try await editor.lua(start)
        let aside = try await notice(editor, "minimap aside", poke: "vim.cmd('redraw')") {
            if case .minimap(let snapshot) = $0, snapshot.windows.isEmpty { return snapshot }
            return nil
        }
        #expect(aside != nil)
        try await editor.watchMinimap(enabled: false)
    }

    /// Diagnostic callouts show, then give way once tiny-inline-diagnostic
    /// starts, which draws its own.
    private func calloutsStandAside(_ editor: NeovimSession) async throws {
        try await editor.input(":edit diag.lua<CR>")
        _ = try await editor.lua(
            """
            vim.diagnostic.set(vim.api.nvim_create_namespace('pinned'), 0,
              { { lnum = 0, col = 6, severity = 2, message = 'unused local' } })
            """)
        try await editor.watchCallouts(enabled: true)
        let shown = try await notice(editor, "callouts shown", poke: "vim.cmd('redraw')") {
            if case .callouts(let snapshot) = $0, !snapshot.callouts.isEmpty { return snapshot }
            return nil
        }
        #expect(shown?.callouts.first?.summary == "unused local")
        _ = try await editor.lua("require('tiny-inline-diagnostic').setup()")
        let aside = try await notice(editor, "callouts aside", poke: "vim.cmd('redraw')") {
            if case .callouts(let snapshot) = $0, snapshot.callouts.isEmpty { return snapshot }
            return nil
        }
        #expect(aside != nil)
        try await editor.watchCallouts(enabled: false)
    }

    /// With nvim-lightbulb loaded, PicoVim sends no lightbulb and asks the
    /// server nothing, while nvim-lightbulb shows its own sign.
    private func lightbulbStandsAside(_ editor: NeovimSession) async throws {
        _ = try await editor.lua(
            """
            vim.g.probes = 0
            local request = vim.lsp.buf_request_all
            vim.lsp.buf_request_all = function(buffer, method, ...)
              if method == 'textDocument/codeAction' then vim.g.probes = vim.g.probes + 1 end
              return request(buffer, method, ...)
            end
            require('nvim-lightbulb').setup({ autocmd = { enabled = true } })
            """)
        try await editor.input(":edit bulb.lua<CR>")
        try await editor.watchLightbulb(enabled: true)
        let attached = try await notice(
            editor, "peer attached",
            poke:
                "if #vim.lsp.get_clients({ bufnr = 0 }) > 0 then vim.rpcnotify(\(editor.capabilities.channel), 'picovim_line', { line = -2 }) end"
        ) {
            if case .line(let line) = $0, line.line == -2 { return true }
            return nil
        }
        #expect(attached == true)
        let sign = try await notice(
            editor, "nvim-lightbulb sign",
            poke: """
                vim.cmd('doautocmd CursorHold')
                local marks = vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })
                for _, mark in ipairs(marks) do
                  if mark[4].sign_text then vim.rpcnotify(\(editor.capabilities.channel), 'picovim_line', { line = -3 }) end
                end
                """
        ) {
            if case .line(let line) = $0, line.line == -3 { return true }
            return nil
        }
        #expect(sign == true, "nvim-lightbulb shows its own sign")
        // nvim-lightbulb's own probes call buf_request_all too; PicoVim's
        // watcher sends no bulb.
        let shownBulb = try await noNotice(editor, for: .seconds(1.5), poke: "vim.cmd('doautocmd CursorHold')") {
            if case .lightbulb(let bulb) = $0 { return bulb != nil }
            return false
        }
        #expect(shownBulb == false, "PicoVim shows no bulb beside nvim-lightbulb")
        try await editor.watchLightbulb(enabled: false)
    }

    private func scrollbarStandsAside(_ editor: NeovimSession, for plugin: String) async throws {
        try await editor.watchScrollbars(enabled: true)
        let snapshot = try await notice(editor, "scrollbar aside", poke: "vim.cmd('doautocmd CursorMoved')") {
            if case .scroll(let snapshot) = $0, snapshot.asideFor == plugin { return snapshot }
            return nil
        }
        #expect(snapshot?.windows.isEmpty == true)
        try await editor.watchScrollbars(enabled: false)
    }

    /// Session restoring reports `plugin` and restores nothing, and saving
    /// on quit leaves the plugin's sessions alone.
    private func sessionsStandAside(_ editor: NeovimSession, for plugin: String) async throws {
        let file = NSTemporaryDirectory() + "picovim-pinned-session-\(UUID().uuidString).vim"
        let restored = try await editor.restoreSession(from: file)
        #expect(restored.asideFor == plugin && restored.files == 0)
        try await editor.saveSessionOnQuit(to: file, enabled: true)
        _ = try await editor.lua("vim.api.nvim_exec_autocmds('VimLeavePre', {})")
        #expect(!FileManager.default.fileExists(atPath: file), "PicoVim must not write a session beside \(plugin)")
        try await editor.saveSessionOnQuit(to: file, enabled: false)
    }

    /// Line blame reports `plugin` for the current line.
    private func blameStandsAside(_ editor: NeovimSession, for plugin: String) async throws {
        try await editor.watchCursorLine(enabled: true)
        let line = try await notice(editor, "blame aside", poke: "vim.cmd('doautocmd CursorMoved')") {
            if case .line(let line) = $0, line.asideFor == plugin { return line }
            return nil
        }
        #expect(line?.path.hasSuffix("alpha.lua") == true)
        try await editor.watchCursorLine(enabled: false)
    }

    /// The plugin's winbar is on the current window, which is what turns
    /// PicoVim's breadcrumbs off there.
    private func breadcrumbsStandAside(_ editor: NeovimSession, _ label: String) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(8)
        while clock.now < deadline {
            let state = try await editor.state()
            let tab = state.tabpages.first { $0.id == state.currentTabpage }
            if let window = tab?.windows.first(where: { $0.id == tab?.currentWindow }), window.customBar { return }
            _ = try await editor.lua("vim.cmd('doautocmd BufWinEnter')")
            try await Task.sleep(for: .milliseconds(200))
        }
        Issue.record("\(label) set no winbar on the current window")
    }

    /// Item 27: which-key's popup opens hidden and its list arrives as a
    /// notice; keys still go to which-key. Switching off gives its popup back.
    private func whichKeyHints(_ editor: NeovimSession) async throws {
        var notices = editor.notices.makeAsyncIterator()
        func next(_ description: String, _ matches: (KeyHints) -> Bool) async throws -> KeyHints {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                guard let notice = await notices.next() else { break }
                if case .keyHints(let hints) = notice, matches(hints) { return hints }
            }
            throw NeovimError.timeout(description)
        }
        // which-key loads its view on the first trigger, so this wraps it
        // through package.preload; a second watch wraps the loaded module.
        #expect(try await editor.lua("return package.loaded['which-key.view'] == nil") == .bool(true))
        try await editor.watchKeyHints(enabled: true)
        #expect(try await editor.lua("return type(package.preload['which-key.view'])") == .string("function"))
        try await editor.input(" ")
        let hints = try await next("which-key list") { !$0.items.isEmpty }
        #expect(hints.prefix == "<Space>" && hints.mode == "n")
        let item = try #require(hints.items.first { $0.input == "k" })
        #expect(item.description == "Open fixture" && !item.group)
        // which-key is still waiting for a key, with its float open but hidden.
        #expect(
            try await editor.lua(
                """
                local view = require('which-key.view').view
                return require('which-key.state').state ~= nil and view ~= nil
                  and vim.api.nvim_win_get_config(view.win).hide == true
                """) == .bool(true))
        // which-key's scroll keys move the native list; which-key repeats its list after.
        try await editor.input("<C-d>")
        #expect(try await next("scrolled on") { $0.scroll != 0 }.scroll == 1)
        try await editor.input("<C-u>")
        #expect(try await next("scrolled back") { $0.scroll != 0 }.items == hints.items)
        // Choosing the item sends its keys; which-key runs it and closes.
        try await editor.input(item.input)
        _ = try await next("which-key closed") { $0.items.isEmpty }
        _ = try await nextMatch(in: editor.frames, "fixture opened") { $0.contains("zeta.lua") }
        // Watching again, with the view loaded, wraps it in place.
        try await editor.watchKeyHints(enabled: true)
        try await editor.input(" ")
        _ = try await next("which-key list, loaded view") { $0.items.contains { $0.input == "k" } }
        try await editor.input("<Esc>")
        _ = try await next("which-key closed by Escape") { $0.items.isEmpty }
        // Off: which-key draws its own popup again.
        try await editor.watchKeyHints(enabled: false)
        try await editor.input(" ")
        _ = try await nextMatch(in: editor.frames, "which-key's own popup") { $0.contains("Open fixture") }
        try await editor.input("<Esc>")
        _ = try await nextMatch(in: editor.frames, "popup closed") { !$0.contains("Open fixture") }
        try await editor.input("<Space>k")
    }

    private func exercise(_ scenario: Scenario, in editor: NeovimSession) async throws {
        switch scenario {
        case .satellite:
            try await scrollbarStandsAside(editor, for: "satellite.nvim")
            return
        case .nvimscrollbar:
            try await scrollbarStandsAside(editor, for: "nvim-scrollbar")
            return
        case .scrollview:
            // Loaded late, after PicoVim's scrollbar is already drawing.
            try await editor.watchScrollbars(enabled: true)
            let drawn = try await notice(editor, "scrollbar drawn", poke: "vim.cmd('doautocmd CursorMoved')") {
                if case .scroll(let snapshot) = $0, !snapshot.windows.isEmpty { return snapshot }
                return nil
            }
            #expect(drawn?.asideFor == "")
            _ = try await editor.lua("fixture_load('nvim-scrollview') require('scrollview').setup({})")
            try await scrollbarStandsAside(editor, for: "nvim-scrollview")
            return
        case .persistence:
            try await sessionsStandAside(editor, for: "persistence.nvim")
            return
        case .autosession:
            try await sessionsStandAside(editor, for: "auto-session")
            return
        case .possession:
            try await sessionsStandAside(editor, for: "possession.nvim")
            return
        case .minisessions:
            // Loaded after startup: restoring found nothing to defer to, but
            // saving on quit checks again.
            let file = NSTemporaryDirectory() + "picovim-pinned-session-\(UUID().uuidString).vim"
            try await editor.saveSessionOnQuit(to: file, enabled: true)
            _ = try await editor.lua(
                "fixture_load('mini.sessions') require('mini.sessions').setup({autoread=false, autowrite=false})")
            _ = try await editor.lua("vim.api.nvim_exec_autocmds('VimLeavePre', {})")
            #expect(
                !FileManager.default.fileExists(atPath: file), "PicoVim must not write a session beside mini.sessions")
            try await editor.saveSessionOnQuit(to: file, enabled: false)
            #expect(try await editor.restoreSession(from: file).asideFor == "mini.sessions")
            return
        case .dropbar:
            try await breadcrumbsStandAside(editor, "dropbar")
            return
        case .tscontext:
            try await scopeStandsAside(editor)
            return
        case .colorizer:
            try await colorsStandAside(editor, load: "require('colorizer').setup({ filetypes = { 'css' } })")
            return
        case .hipatterns:
            try await colorsStandAside(
                editor,
                load:
                    "local h = require('mini.hipatterns') h.setup({ highlighters = { hex = h.gen_highlighter.hex_color() } })"
            )
            return
        case .lightbulbplugin:
            try await lightbulbStandsAside(editor)
            return
        case .tinyinline:
            try await calloutsStandAside(editor)
            return
        case .neotest:
            try await neotestScenario(editor)
            return
        case .neominimap:
            try await minimapStandsAside(
                editor, plugin: "neominimap.nvim", start: "vim.cmd('runtime! plugin/neominimap.lua')")
            return
        case .minimap:
            try await minimapStandsAside(editor, plugin: "mini.map", start: "require('mini.map').setup()")
            return
        case .barbecue:
            try await breadcrumbsStandAside(editor, "barbecue")
            return
        case .gitblame:
            try await blameStandsAside(editor, for: "git-blame.nvim")
            return
        case .gitsignsblame:
            try await blameStandsAside(editor, for: "gitsigns")
            return
        case .mdplugins:
            // The native preview keeps working beside all three.
            try await editor.input(":edit notes.md<CR>")
            try await editor.watchMarkdown(enabled: true)
            let snapshot = try await notice(editor, "markdown snapshot") {
                if case .markdown(let snapshot) = $0, snapshot.text?.contains("# Title") == true { return snapshot }
                return nil
            }
            #expect(snapshot?.name.hasSuffix("notes.md") == true)
            // markdown-preview's command is there for the Markdown buffer; peek needs Deno, so only loads.
            #expect(try await editor.lua("return vim.fn.exists(':MarkdownPreview')") == .int(2))
            #expect(try await editor.lua("return package.loaded['render-markdown'] ~= nil") == .bool(true))
            try await editor.watchMarkdown(enabled: false)
            return
        case .telescope, .snacks:
            try await telescopeSnacksScenario(editor, scenario)
        case .telescopepicker:
            try await nativePicker(editor, source: "telescope")
        case .snackspicker:
            try await nativePicker(editor, source: "snacks")
        case .avante:
            try await editor.watchFolders(enabled: false, chats: true)
            _ = try await editor.lua(
                """
                require('avante').setup({ provider = 'claude', input = { provider = 'native' } })
                require('avante').open_sidebar({})
                local message = require('avante.history').Message
                require('avante').get(false):add_history_messages({
                  message:new('user', 'Why slow?'), message:new('assistant', '## Cause\\nThe **loop** reads.') })
                """)
            let chat = try await notice(editor, "avante chat") {
                if case .folders(let shown) = $0 {
                    return shown.windows.first { $0.chat?.contains("**loop**") == true }
                }
                return nil
            }
            #expect(chat?.path == "markdown.Avante" && chat?.chat?.contains("# Why slow?") == true)
            return
        case .codecompanion, .copilotchat:
            try await editor.watchFolders(enabled: false, chats: true)
            _ = try await editor.lua(
                scenario == .codecompanion
                    ? """
                    require('codecompanion').setup({})
                    require('codecompanion').chat()
                    """
                    : """
                    require('CopilotChat').setup({ auto_insert_mode = false })
                    require('CopilotChat').open()
                    """)
            let wanted = scenario == .codecompanion ? "codecompanion" : "copilot-chat"
            _ = try await editor.rpc.call(
                "nvim_exec_lua",
                [
                    .string(
                        """
                        local kind, found = ..., nil
                        vim.wait(5000, function()
                          for _, window in ipairs(vim.api.nvim_list_wins()) do
                            local buffer = vim.api.nvim_win_get_buf(window)
                            if vim.bo[buffer].filetype == kind then found = window end
                          end
                          return found
                        end, 20)
                        local buffer = vim.api.nvim_win_get_buf(found)
                        vim.bo[buffer].modifiable = true
                        vim.api.nvim_buf_set_lines(buffer, -1, -1, false, { '## Cause', '', 'The **loop** reads.' })
                        vim.cmd('wincmd p')
                        """), .array([.string(wanted)]),
                ])
            let chat = try await notice(editor, "\(scenario) chat") {
                if case .folders(let shown) = $0 {
                    return shown.windows.first { $0.chat?.contains("**loop**") == true }
                }
                return nil
            }
            #expect(chat?.path == wanted)
            return
        case .coc:
            // coc.nvim runs in Node; without it there is nothing to test.
            guard try await editor.lua("return vim.fn.executable('node')") == .int(1) else { return }
            try await cocCompletion(editor)
            return
        case .minipick:
            try await nativePicker(editor, source: "mini.pick")
        case .vimplug:
            let snapshot = try await editor.packageSnapshot(tools: false)
            #expect(snapshot.managers.contains(.plug))
            let plugins = Dictionary(
                snapshot.plugins.filter { $0.manager == .plug }.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            #expect(plugins["oil.nvim"]?.loaded == true && plugins["oil.nvim"]?.commit.count == 7)
            #expect(plugins["undotree"]?.loaded == false && plugins["undotree"]?.onDemand == true)
            #expect(plugins["missing.nvim"]?.installed == false)
            #expect(plugins["missing.nvim"]?.source == "https://github.com/example/missing.nvim.git")
            return
        case .harpoon1:
            try await harpoonList(editor, version: 1)
        case .harpoon:
            try await harpoonList(editor, version: 2)
        case .dapinspect:
            try await debugInspection(editor)
            return
        case .nvimtree, .neotree, .oil, .lazy:
            try await nvimtreeNeotreeOilLazyScenario(editor, scenario)
        case .whichkey:
            // which-key schedules buffer-local triggers after VimEnter. A
            // painted buffer alone doesn't mean Space is attached yet.
            let attached = try await editor.lua(
                """
                local ready = vim.wait(3000, function()
                  return vim.fn.maparg(' ', 'n', false, true).desc == 'which-key-trigger'
                end, 10)
                return ready
                """)
            try #require(attached == .bool(true))
            try await whichKeyHints(editor)
        case .bufferline:
            #expect(try await editor.state().customTabline)
            #expect(try await editor.lua("return vim.api.nvim_list_uis()[1].ext_tabline") == .bool(false))
            try await editor.input(":BufferLineCycleNext<CR>")
        case .lualine:
            // The native status bar reads lualine's own line back as it changes.
            let bars = StatusBarTests.Bars(editor)
            try await editor.watchStatusBars(enabled: true)
            let normal = try await bars.wait("bar in normal mode") { bars in
                bars.contains { $0.runs.map(\.label).contains("NORMAL") }
            }
            let mode = try #require(normal.first?.runs.first { $0.label == "NORMAL" })
            // With the default colour scheme, lualine's auto theme paints every
            // section alike; the colours still come through.
            #expect(mode.foreground != nil && mode.background != nil)
            #expect(normal.first?.runs.contains { $0.label.contains("alpha.lua") } == true)
            try await editor.input("i")
            _ = try await nextMatch(in: editor.frames, "lualine insert") {
                $0.contains("INSERT") && $0.contains("alpha.lua")
            }
            _ = try await bars.wait("bar in insert mode") { bars in
                bars.contains { $0.runs.map(\.label).contains("INSERT") }
            }
            try await editor.input("<Esc>")
            _ = try await nextMatch(in: editor.frames, "lualine normal") {
                $0.contains("NORMAL") && $0.mode == "normal"
            }
            return
        case .airline, .lightline, .ministatusline:
            let bars = StatusBarTests.Bars(editor)
            try await editor.watchStatusBars(enabled: true)
            func shows(_ mode: String, _ bars: [StatusBar]) -> Bool {
                bars.contains { bar in
                    let labels = bar.runs.map(\.label).filter { !$0.isEmpty }
                    return bar.current && labels.contains { $0.uppercased().hasPrefix(mode) }
                        && ModeStatus.isShown(in: labels)
                }
            }
            let bar = try #require(try await bars.wait("normal") { shows("NORMAL", $0) }.first)
            print("Bar of \(scenario):", bar.runs.map { "\($0.column)+\($0.width) \($0.label)" })
            #expect(bar.runs.contains { $0.label.contains("alpha.lua") })
            #expect(Set(bar.runs.compactMap(\.background)).count > 1, "sections in their own colours")
            try await editor.input("i")
            _ = try await bars.wait("insert") { shows("INSERT", $0) }
            try await editor.input("<Esc>:vsplit<CR>")
            _ = try await bars.wait("one for each split") { $0.count == 2 && $0.filter(\.current).count == 1 }
            return
        case .cmp, .blink:
            try await cmpBlinkScenario(editor, scenario)
            return
        case .gitgutter, .minidiff:
            try await otherHunksScenario(editor, scenario)
            return
        case .gitsigns:
            try await gitsignsScenario(editor)
            return
        case .lspconfig:
            try await lspconfigScenario(editor)
            return
        case .luasnip:
            try await luasnipScenario(editor)
            return
        case .autopairs:
            try await autopairsScenario(editor)
            return
        case .comment:
            try await commentScenario(editor)
            return
        case .ibl:
            try await iblScenario(editor)
            return
        case .colors:
            try await colorsScenario(editor)
            return
        case .conform:
            try await editor.input(":edit format.lua<CR>")
            _ = try await nextMatch(in: editor.frames, "unformatted") { $0.contains("local  spaced  =  1") }
            _ = try await editor.lua("require('conform').format({async = true})")
            _ = try await nextMatch(in: editor.frames, "formatted by a PATH job") { $0.contains("local spaced = 1") }
            #expect(try await editor.lua("return vim.bo.modified") == .bool(true))
            try await editor.input("u")
            _ = try await nextMatch(in: editor.frames, "format undone") { $0.contains("local  spaced  =  1") }
            // Format Document goes through conform when it is loaded.
            #expect(try await editor.formatDocument() == "conform.nvim")
            #expect(try await editor.lua("return vim.api.nvim_get_current_line()") == .string("local spaced = 1"))
            return
        case .trouble:
            try await troubleScenario(editor)
            return
        case .todo:
            // Problems' TODO section uses todo-comments' own keywords, aliases included.
            let keywords = try await editor.todoKeywords()
            #expect(keywords.contains(TodoKeyword("TODO", .info)) && keywords.contains(TodoKeyword("FIXME", .error)))
            try await editor.input(":edit todo.lua<CR>")
            _ = try await nextMatch(in: editor.frames, "todo keyword") { frame in
                guard let row = frame.rows.first(where: { $0.map(\.text).joined().contains("TODO: pico task") }),
                    let text = Optional(row.map(\.text).joined()), let range = text.range(of: "TODO")
                else { return false }
                let start = text.distance(from: text.startIndex, to: range.lowerBound)
                let keyword = row[start..<(start + 4)].map { frame.highlights[$0.highlight]?.background }
                return text.hasPrefix("T ") && keyword.allSatisfy { $0 == 0x2563eb }
            }
            return
        case .notify:
            try await picoVimStandsAside(editor, progress: false)
            _ = try await editor.lua("vim.notify('Pico notice', vim.log.levels.INFO, {title = 'Pico'})")
            // The fade animation ends with the message fully drawn in a float.
            _ = try await nextMatch(in: editor.frames, "notification") { $0.contains("Pico notice") }
            #expect(try await editor.state().tabpages[0].windows.contains { $0.floating })
            _ = try await editor.lua("require('notify').dismiss({silent = true, pending = true})")
            _ = try await nextMatch(in: editor.frames, "notification dismissed") { !$0.contains("Pico notice") }
            return
        case .noice:
            try await noiceScenario(editor)
            return
        case .fidget:
            try await fidgetScenario(editor)
            return
        case .fugitive:
            try await fugitiveScenario(editor)
            return
        case .diffview:
            try await editor.input("ggA -- changed<Esc>:write<CR>")
            _ = try await nextMatch(in: editor.frames, "saved change") {
                $0.contains("42 -- changed") && $0.mode == "normal"
            }
            // Diffview opens its own tabpage, which the native strip must follow.
            try await editor.input(":DiffviewOpen<CR>")
            _ = try await nextMatch(in: editor.frames, "diffview") {
                $0.contains("Changes") && $0.contains("alpha.lua")
            }
            #expect(try await editor.state().tabpages.count == 2)
            // Closed while it still loads the staged file, it reports an error.
            // Asked from here, since waiting inside Neovim holds up its loading.
            var loaded = Value.null
            let start = ContinuousClock.now
            while loaded != .bool(true), start.duration(to: .now) < .seconds(5) {
                try await Task.sleep(for: .milliseconds(20))
                loaded = try await editor.lua(
                    """
                    for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
                      if vim.api.nvim_buf_get_name(buffer):match('^diffview://.*:0:.*alpha%.lua$')
                        and vim.api.nvim_buf_get_lines(buffer, 0, 1, false)[1] ~= '' then return true end
                    end
                    return false
                    """)
            }
            #expect(loaded == .bool(true))
            try await editor.input(":DiffviewClose<CR>")
            _ = try await nextMatch(in: editor.frames, "diffview closed") { !$0.contains("Changes") }
            #expect(try await editor.state().tabpages.count == 1)
            return
        case .dap:
            try await dapScenario(editor)
            return
        case .flash:
            try await flashScenario(editor)
            return
        case .toggleterm:
            try await editor.input(":ToggleTerm<CR>")
            _ = try await nextMatch(in: editor.frames, "terminal float") { $0.mode == "terminal" }
            #expect(try await editor.state().tabpages[0].windows.contains { $0.floating })
            try await Task.sleep(for: .milliseconds(300))
            try await editor.input("echo pico-term-$((40+2))<CR>")
            _ = try await nextMatch(in: editor.frames, "shell output") { $0.contains("pico-term-42") }
            try await editor.input("<C-\\><C-n>:ToggleTerm<CR>")
            _ = try await nextMatch(in: editor.frames, "terminal hidden") {
                !$0.contains("pico-term-42") && $0.mode == "normal"
            }
            // The drawer's toggle is toggleterm's, so its float comes back,
            // and no drawer terminal or bar appears.
            try await editor.watchTerminals(enabled: true)
            #expect(try await editor.terminal(.toggle) == nil)
            _ = try await nextMatch(in: editor.frames, "toggleterm again") { $0.contains("pico-term-42") }
            #expect(try await editor.state().tabpages[0].windows.contains { $0.floating })
            let drawer = try await notice(editor, "no drawer", poke: "vim.cmd('redraw')") {
                if case .terminals(let drawer) = $0 { return drawer }
                return nil
            }
            #expect(drawer?.terminals.isEmpty == true && drawer?.row == nil)
            try await editor.watchTerminals(enabled: false)
            return
        case .fzflua:
            guard try await editor.lua("return vim.fn.executable('fzf')") == .int(1) else {
                print("fzf-lua: skipped, fzf is not installed")
                return
            }
            try await editor.input(":FzfLua files<CR>")
            _ = try await nextMatch(in: editor.frames, "fzf list") { $0.contains("zeta.lua") && $0.mode == "terminal" }
            try await Task.sleep(for: .milliseconds(300))
            try await editor.input("zeta")
            _ = try await nextMatch(in: editor.frames, "fzf filtered") { $0.contains("1/2") }
            try await editor.input("<CR>")
        case .lazygit:
            #expect(try await editor.lua("return vim.fn.exists(':LazyGit')") == .int(2))
            guard try await editor.lua("return vim.fn.executable('lazygit')") == .int(1) else {
                print("lazygit.nvim: command checked, interaction skipped, lazygit is not installed")
                return
            }
            try await editor.input(":LazyGit<CR>")
            _ = try await nextMatch(in: editor.frames, "lazygit") { $0.contains("Status") && $0.mode == "terminal" }
            try await Task.sleep(for: .milliseconds(500))
            try await editor.input("q")
            _ = try await nextMatch(in: editor.frames, "lazygit closed") { $0.mode == "normal" }
            return
        case .zenmode:
            try await zenmodeScenario(editor)
            return
        case .twilight:
            try await twilightScenario(editor)
            return
        case .undotree:
            try await editor.input("ggA one<Esc>A two<Esc>")
            _ = try await nextMatch(in: editor.frames, "two edits") { $0.contains("42 one two") && $0.mode == "normal" }
            let before = try await editor.state().tabpages[0].windows.count
            try await editor.input(":UndotreeToggle<CR>")
            _ = try await nextMatch(in: editor.frames, "undotree") { $0.contains("Press ? for help") }
            #expect(try await editor.state().tabpages[0].windows.count == before + 2, "tree and diff panels")
            try await editor.input(":UndotreeToggle<CR>")
            _ = try await nextMatch(in: editor.frames, "undotree closed") { !$0.contains("Press ? for help") }
            return
        case .markdown:
            try await editor.input(":edit notes.md<CR>:set conceallevel=2 foldlevel=99<CR>")
            // vim-markdown conceals emphasis markers; PicoVim draws the cells Neovim sends.
            _ = try await nextMatch(in: editor.frames, "concealed bold") {
                $0.contains("Some bold text") && !$0.contains("**bold**")
            }
            // With vim-markdown's default level the heading stays open and its
            // body folds; Neovim draws the fold line, as in a terminal.
            try await editor.input("3Gzc")
            _ = try await nextMatch(in: editor.frames, "folded section") { frame in
                frame.contains("# Heading") && !frame.contains("Some bold text")
                    && frame.rows.contains { $0.map(\.text).joined().contains("lines") }
            }
            return
        case .packages:
            try await packagesScenario(editor)
            return
        case .mason:
            let path = try await editor.lua("return vim.env.PATH")
            guard case .string(let value) = path else { throw NeovimError.malformed("PATH") }
            #expect(value.contains("/mason/bin"), "mason puts its tools on PATH for :terminal and jobs")
            try await editor.input(":Mason<CR>")
            _ = try await nextMatch(in: editor.frames, "mason window") { $0.contains("mason.nvim") && $0.contains("╭") }
            #expect(try await editor.state().tabpages[0].windows.contains { $0.floating })
            try await editor.input("q")
            _ = try await nextMatch(in: editor.frames, "mason closed") {
                !$0.contains("mason.nvim") && $0.contains("local PicoCandidate")
            }
            #expect(try await editor.lua("return vim.fn.exists(':LspInstall')") == .int(2))
            return
        case .treesitter:
            #expect(try await editor.lua("return vim.g.loaded_nvim_treesitter") == .bool(true))
            #expect(try await editor.lua("return require('nvim-treesitter.indent').get_indent(3)") == .int(2))
            try await editor.input("3G==")
            _ = try await nextMatch(in: editor.frames, "nvim-treesitter indentation") {
                $0.contains("  print(PicoCandidate)")
            }
            #expect(try await editor.lua("return vim.fn.getline(3)") == .string("  print(PicoCandidate)"))
            return
        }
        _ = try await nextMatch(in: editor.frames, "\(scenario) opens selected file") {
            $0.contains("opened zeta fixture")
        }
        #expect(try await editor.lua("return vim.fn.expand('%:t')") == .string("zeta.lua"))
    }

    /// The telescope, snacks scenario, kept out of `exercise` to bound the compiler's memory.
    private func telescopeSnacksScenario(_ editor: NeovimSession, _ scenario: Scenario) async throws {
        try await editor.input("<C-p>")
        _ = try await nextMatch(in: editor.frames, "\(scenario) picker") { $0.contains("zeta.lua") }
        if scenario == .telescope {
            try await editor.input("zeta")
            _ = try await nextMatch(in: editor.frames, "picker query") {
                $0.rows.filter { $0.map(\.text).joined().contains("zeta") }.count >= 2
            }
            // The underlying status line still shows alpha.lua. Check the
            // actual result buffer and selection before accepting the match.
            let filtered = try await editor.lua(
                """
                local ok = vim.wait(3000, function()
                  local entry = require('telescope.actions.state').get_selected_entry()
                  if not entry or entry[1] ~= 'zeta.lua' then return false end
                  for _,w in ipairs(vim.api.nvim_list_wins()) do
                    local b = vim.api.nvim_win_get_buf(w)
                    if vim.bo[b].filetype == 'TelescopeResults' then
                      local list = table.concat(vim.api.nvim_buf_get_lines(b,0,-1,false))
                      return list:find('zeta.lua',1,true) ~= nil and not list:find('alpha.lua',1,true)
                    end
                  end
                end, 10)
                return ok
                """)
            try #require(filtered == .bool(true))
        }
        try await editor.input("<CR>")
    }

    /// The nvimtree, neotree, oil, lazy scenario, kept out of `exercise` to bound the compiler's memory.
    private func nvimtreeNeotreeOilLazyScenario(_ editor: NeovimSession, _ scenario: Scenario) async throws {
        switch scenario {
        case .nvimtree: try await editor.input(":NvimTreeOpen<CR>")
        case .neotree: try await editor.input(":Neotree filesystem left<CR>")
        case .oil: try await editor.input("<C-n>")
        default:
            #expect(try await editor.lua("return package.loaded.oil == nil") == .bool(true))
            try await editor.input(":Oil<CR>")
        }
        _ = try await nextMatch(in: editor.frames, "\(scenario) file browser") { $0.contains("zeta.lua") }
        if scenario == .lazy {
            #expect(
                try await editor.lua("return require('lazy.core.config').plugins['oil.nvim']._.loaded ~= nil")
                    == .bool(true))
        }
        let found = try await editor.lua("return vim.fn.search('zeta[.]lua', 'w')").number
        try #require(found > 0)
        try await editor.input("<CR>")
    }

    /// The cmp, blink scenario, kept out of `exercise` to bound the compiler's memory.
    private func cmpBlinkScenario(_ editor: NeovimSession, _ scenario: Scenario) async throws {
        try await editor.input("GoPicoCa")
        _ = try await nextMatch(in: editor.frames, "completion prefix") {
            $0.mode == "insert" && $0.contains("PicoCa")
        }
        try await editor.input("<C-Space>")
        _ = try await nextMatch(in: editor.frames, "\(scenario) suggestions") {
            $0.rows.filter { $0.map(\.text).joined().contains("PicoCandidate") }.count >= 3
        }
        try await editor.input("<CR>")
        _ = try await nextMatch(in: editor.frames, "\(scenario) accepted") {
            $0.rows[4].map(\.text).joined().hasPrefix("PicoCandidate")
        }
        #expect(try await editor.lua("return vim.fn.getline('$')") == .string("PicoCandidate"))
        try await editor.input("<Esc>")
    }

    /// The scrollbar, its popover and the hunk buttons over vim-gitgutter or mini.diff.
    private func otherHunksScenario(_ editor: NeovimSession, _ scenario: Scenario) async throws {
        #expect(try await editor.hunkPlugin() == (scenario == .gitgutter ? "gitgutter" : "mini.diff"))
        try await editor.watchScrollbars(enabled: true)
        try await editor.input("gg0iChanged <Esc>jjdd")
        let shown = try await notice(editor, "marks on the scrollbar") {
            if case .scroll(let snapshot) = $0, let git = snapshot.windows.first?.git, git.contains(2), git.contains(3)
            {
                return true
            }
            return nil
        }
        #expect(shown == true)
        let window = try await editor.lua("return vim.api.nvim_get_current_win()").number
        let change = try #require(try await editor.gitHunk(window: window, near: 1...1))
        #expect(change.kind == "change" && change.start == 1 && change.count == 1)
        #expect(change.removed == ["local PicoCandidate = 42"] && change.added == ["Changed local PicoCandidate = 42"])
        let deletion = try #require(try await editor.gitHunk(window: window, near: 2...2))
        #expect(deletion.kind == "delete" && deletion.removed == ["print(PicoCandidate)"] && deletion.added.isEmpty)
        try await editor.perform(.reset, on: deletion, in: window)
        #expect(try await editor.lua("return vim.fn.getline(3)") == .string("print(PicoCandidate)"))
        try await editor.input(":write<CR>G")
        let settled = try await notice(editor, "only the change left") {
            if case .scroll(let snapshot) = $0, let git = snapshot.windows.first?.git, git.contains(2), !git.contains(3)
            {
                return true
            }
            return nil
        }
        #expect(settled == true)
        #expect(try await editor.hunk(.previous) == "")
        #expect(try await editor.lua("return vim.fn.line('.')") == .int(1))
        #expect(try await editor.hunk(.stage) == "")
        let staged = try await editor.lua(
            "return vim.wait(5000, function() return vim.fn.system({'git', 'diff', '--cached', '--name-only'}) == 'alpha.lua\\n' end, 50)"
        )
        #expect(staged == .bool(true))
        #expect(try await editor.hunk(.blame).contains("no blame"))
        // gitgutter tries vim-repeat, which is not installed, with silent!.
        _ = try await editor.lua("vim.v.errmsg = ''")
    }

    /// The gitsigns scenario, kept out of `exercise` to bound the compiler's memory.
    private func gitsignsScenario(_ editor: NeovimSession) async throws {
        try await editor.input("gg0iChanged <Esc>")
        _ = try await nextMatch(in: editor.frames, "gitsigns change") {
            $0.rows[0].first?.text == "~" && $0.contains("Changed local")
        }
        #expect(try await editor.lua("return #require('gitsigns').get_hunks()") == .int(1))
        // The scrollbar's change popover finds the hunk and stages it through gitsigns.
        let window = try await editor.lua("return vim.api.nvim_get_current_win()").number
        let hunk = try #require(try await editor.gitHunk(window: window, near: 1...2))
        #expect(hunk.kind == "change" && hunk.start == 1 && hunk.count == 1)
        #expect(hunk.removed == ["local PicoCandidate = 42"] && hunk.added == ["Changed local PicoCandidate = 42"])
        #expect(try await editor.gitHunk(window: window, near: 3...4) == nil)
        try await editor.perform(.stage, on: hunk, in: window)
        let staged = try await editor.lua(
            "return vim.wait(5000, function() return #require('gitsigns').get_hunks() == 0 end, 20)")
        #expect(staged == .bool(true))
        #expect(
            try await editor.lua("return vim.fn.system({'git', 'diff', '--cached', '--name-only'})")
                == .string("alpha.lua\n"))
        // The staged change beside HEAD, the only commit there is.
        guard case .string(let root) = try await editor.lua("return vim.fn.getcwd()") else {
            Issue.record("no folder")
            return
        }
        let outcome = try await editor.diff("alpha.lua", root: root, staged: true)
        #expect(outcome.isEmpty, "\(outcome)")
        let beside = try await editor.lua(
            """
            local found
            vim.wait(3000, function()
              for _, window in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
                local line = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(window), 0, 1, false)[1]
                if vim.wo[window].diff and line == 'local PicoCandidate = 42' then found = true end
              end
              return found
            end, 20)
            vim.cmd('diffoff!')
            for _, window in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
              if vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(window)):find('^gitsigns') then
                vim.api.nvim_win_close(window, true)
              end
            end
            return found
            """)
        #expect(beside == .bool(true))
        _ = try await editor.lua("vim.fn.system({'git', 'reset', '-q'})")
        _ = try await editor.lua(
            "require('gitsigns').refresh() vim.wait(5000, function() return #require('gitsigns').get_hunks() == 1 end, 20)"
        )
        try await editor.input(":Gitsigns reset_hunk<CR>")
        _ = try await nextMatch(in: editor.frames, "gitsigns reset") {
            !$0.contains("Changed local") && $0.contains("local PicoCandidate")
        }
        #expect(try await editor.lua("return vim.fn.getline(1)") == .string("local PicoCandidate = 42"))
    }

    /// The lspconfig scenario, kept out of `exercise` to bound the compiler's memory.
    private func lspconfigScenario(_ editor: NeovimSession) async throws {
        // lspconfig's lua_ls definition attaches the peer by filetype and root.
        try await editor.input(":edit beta.lua<CR>")
        let attached = try await editor.lua(
            """
            local ok = vim.wait(5000, function()
              local clients = (vim.lsp.get_clients or vim.lsp.get_active_clients)({bufnr = 0})
              return #clients == 1 and clients[1].name == 'lua_ls'
            end, 10)
            return ok
            """)
        try #require(attached == .bool(true))
        let frame = try await nextMatch(in: editor.frames, "lspconfig diagnostic") {
            $0.contains("PicoVim fixture diagnostic")
        }
        let row = try #require(frame.rows.first { $0.map(\.text).joined().contains("local diagnose") })
        #expect(row.map(\.text).joined().hasPrefix("E "))
        try await editor.input("ggwK")
        _ = try await nextMatch(in: editor.frames, "lspconfig hover") {
            $0.contains("Hover from PicoVim fixture") && $0.contains("╭")
        }
        try await editor.input("j")
        _ = try await nextMatch(in: editor.frames, "hover dismissed") { !$0.contains("Hover from PicoVim fixture") }
    }

    /// The luasnip scenario, kept out of `exercise` to bound the compiler's memory.
    private func luasnipScenario(_ editor: NeovimSession) async throws {
        try await editor.input("Goforp")
        _ = try await nextMatch(in: editor.frames, "snippet prefix") { $0.mode == "insert" && $0.contains("forp") }
        try await editor.input("<C-Space>")
        _ = try await nextMatch(in: editor.frames, "snippet suggestion") {
            $0.rows.filter { $0.map(\.text).joined().contains("forp") }.count >= 2
        }
        try await editor.input("<CR>")
        let expanded = try await nextMatch(in: editor.frames, "snippet expanded") {
            $0.contains("for k, v in pairs(t) do")
        }
        // Select mode, which Neovim's UI reports with the visual cursor.
        #expect(expanded.mode == "visual")
        #expect(try await editor.lua("return vim.fn.mode()") == .string("s"))
        // Each placeholder is selected; typing replaces it.
        try await editor.input("key<Tab>value<Tab>tbl<S-Tab>val<Tab><Tab>print(key)<Esc>")
        _ = try await nextMatch(in: editor.frames, "snippet filled") {
            $0.mode == "normal" && $0.contains("for key, val in pairs(tbl) do") && $0.contains("print(key)")
        }
        let lines = try await editor.lua("return vim.api.nvim_buf_get_lines(0, 4, -1, false)")
        #expect(
            lines == .array([.string("for key, val in pairs(tbl) do"), .string("  print(key)"), .string("end")]))
        // LuaSnip runs `silent! foldopen!` on every jump, which records E490
        // in a buffer without folds, in a terminal too. Nothing is shown.
        _ = try await editor.lua("if vim.v.errmsg:find('^E490') then vim.v.errmsg = '' end")
    }

    /// The autopairs scenario, kept out of `exercise` to bound the compiler's memory.
    private func autopairsScenario(_ editor: NeovimSession) async throws {
        func line(_ number: Int) async throws -> Value { try await editor.lua("return vim.fn.getline(\(number))") }
        // Opening a bracket pairs it, and Return splits the pair with indentation.
        try await editor.input("Golocal t = {")
        _ = try await nextMatch(in: editor.frames, "paired brace") { $0.contains("local t = {}") }
        try await editor.input("<CR>x = 1<Esc>")
        _ = try await nextMatch(in: editor.frames, "split pair") { $0.mode == "normal" && $0.contains("  x = 1") }
        // Backspace inside an empty pair removes both halves.
        try await editor.input("Goprint(<BS>(<Esc>")
        _ = try await nextMatch(in: editor.frames, "pair deleted and retyped") {
            $0.mode == "normal" && $0.contains("print()")
        }
        #expect(try await line(8) == .string("print()"))
        // Fast wrap (<M-e>, Option-E with Option as Meta) labels targets and waits; $ wraps to the end.
        try await editor.input("owrap me<Esc>0i(")
        _ = try await nextMatch(in: editor.frames, "unpaired before a word") { $0.contains("(wrap me") }
        try await editor.input("<M-e>")
        // The labels sit on a virtual line under the text, in Search colours.
        _ = try await nextMatch(in: editor.frames, "fast wrap labels") { frame in
            guard let row = frame.rows.firstIndex(where: { $0.map(\.text).joined().hasPrefix("(wrap me") }),
                row + 1 < frame.height
            else { return false }
            let labels = frame.rows[row + 1].filter { frame.highlights[$0.highlight]?.background == 0xff00ff }
            return labels.map(\.text) == ["q", "$"]
        }
        // Fast wrap draws first and reads its key 10 ms later, from a timer
        // Neovim does not report as blocking. Press at human speed.
        try await Task.sleep(for: .milliseconds(300))
        try await editor.input("$")
        // Fast wrap moves the bracket and returns to Insert mode.
        _ = try await nextMatch(in: editor.frames, "fast wrapped") {
            $0.mode == "insert" && $0.contains("(wrap me)")
        }
        try await editor.input("<Esc>")
        _ = try await nextMatch(in: editor.frames, "left insert") { $0.mode == "normal" }
        // nvim-cmp's Return confirms without a stray newline, and autopairs
        // adds the call brackets after a function.
        try await editor.input("oPico<C-Space>")
        _ = try await nextMatch(in: editor.frames, "function suggestion") {
            $0.rows.filter { $0.map(\.text).joined().contains("PicoFunc") }.count >= 1 && $0.mode == "insert"
        }
        // Confirmation and the added brackets run as scheduled steps.
        try await editor.input("<CR>")
        _ = try await nextMatch(in: editor.frames, "function confirmed") {
            $0.mode == "insert" && $0.contains("PicoFunc()")
        }
        try await editor.input("<Esc>")
        _ = try await nextMatch(in: editor.frames, "left insert after completion") { $0.mode == "normal" }
        let lines = try await editor.lua("return vim.api.nvim_buf_get_lines(0, 4, -1, false)")
        #expect(
            lines
                == .array(
                    ["local t = {", "  x = 1", "}", "print()", "(wrap me)", "PicoFunc()"].map { .string($0) }))
    }

    /// The comment scenario, kept out of `exercise` to bound the compiler's memory.
    private func commentScenario(_ editor: NeovimSession) async throws {
        let original = ["local PicoCandidate = 42", "if true then", "print(PicoCandidate)", "end"]
        // Type the keys, wait for every changed line to be drawn, then
        // compare the whole buffer and undo back to the original.
        func toggle(_ keys: String, _ expected: [String], undo: Int = 1) async throws {
            try await editor.input(keys)
            let changed = expected.filter { !original.contains($0) }
            try #require(!changed.isEmpty)
            _ = try await nextMatch(in: editor.frames, "after \(keys)") { frame in
                frame.mode == "normal" && changed.allSatisfy { frame.contains($0) }
            }
            let lines = try await editor.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)")
            #expect(lines == .array(expected.map { .string($0) }), "after \(keys)")
            try await editor.input(String(repeating: "u", count: undo) + "gg")
            _ = try await nextMatch(in: editor.frames, "undo \(keys)") { frame in
                frame.mode == "normal" && !changed.contains { frame.contains($0) }
            }
        }
        // Comment.nvim replaces Neovim's built-in gc mappings (0.10 and later).
        let owner = try await editor.lua("return vim.fn.maparg('gcc', 'n', false, true).desc or ''")
        guard case .string(let description) = owner else { throw NeovimError.malformed("gcc mapping") }
        #expect(description.contains("Comment"), "gcc belongs to Comment.nvim: \(description)")
        try await toggle("gcc", ["-- local PicoCandidate = 42"] + original[1...])
        try await toggle("gccj.", ["-- local PicoCandidate = 42", "-- if true then"] + original[2...], undo: 2)
        try await toggle("2GVjgc", [original[0], "-- if true then", "-- print(PicoCandidate)", original[3]])
        try await toggle("2gcc", ["-- local PicoCandidate = 42", "-- if true then"] + original[2...])
        try await toggle("gcip", original.map { "-- " + $0 })
        try await toggle("gbc", ["--[[ local PicoCandidate = 42 ]]"] + original[1...])
        try await toggle("gcoPico note<Esc>", [original[0], "-- Pico note"] + original[1...])
        let restored = try await editor.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)")
        #expect(restored == .array(original.map { .string($0) }), "every change undone")
    }

    /// The ibl scenario, kept out of `exercise` to bound the compiler's memory.
    private func iblScenario(_ editor: NeovimSession) async throws {
        let indent = 0x00ff00
        let scope = 0xff8800
        // The row whose text contains `text`, with the guides found on it
        // as column → colour, and the column where `text` starts.
        @Sendable func guides(_ frame: Frame, _ text: String) -> (guides: [Int: Int], start: Int)? {
            guard let row = frame.rows.first(where: { $0.map(\.text).joined().contains(text) }) else { return nil }
            var found: [Int: Int] = [:]
            for (column, cell) in row.enumerated() where cell.text == "│" {
                found[column] = frame.highlights[cell.highlight]?.foreground
            }
            let joined = row.map(\.text).joined()
            return (found, joined.distance(from: joined.startIndex, to: joined.range(of: text)!.lowerBound))
        }
        // Spaces: a guide per level, the cursor's scope in its own colour,
        // and the text in the same column as without guides.
        try await editor.input(":edit nest.lua<CR>3G")
        _ = try await nextMatch(in: editor.frames, "space guides") {
            guides($0, "print(1)").map { $0.guides == [0: indent, 2: scope] && $0.start == 4 } ?? false
        }
        // Tabs expand to 'tabstop' cells and keep the guides on tab stops.
        try await editor.input(":set noexpandtab tabstop=4<CR>:edit tabs.lua<CR>3G")
        _ = try await nextMatch(in: editor.frames, "tab guides") {
            guides($0, "print(2)").map { $0.guides == [0: indent, 4: scope] && $0.start == 8 } ?? false
        }
        // Horizontal scrolling moves guides with the text.
        try await editor.input(":set nowrap<CR>2zl")
        _ = try await nextMatch(in: editor.frames, "scrolled guides") {
            guides($0, "print(2)").map { $0.guides == [2: scope] && $0.start == 6 } ?? false
        }
        try await editor.input("zH")
        // Redraw cost: page through 3,000 nested lines, waiting for every page and its guides.
        try await editor.input(":edit long.lua<CR>")
        var previous = try await nextMatch(in: editor.frames, "long file") { $0.contains("x1 = 1") }
        let clock = ContinuousClock()
        let pages = 40
        let elapsed = try await clock.measure {
            for page in 1...pages {
                try await editor.input("<C-f>")
                let shown = previous.rows[0]
                // A page counts once indent-blankline has drawn its guides,
                // which it does after a short debounce.
                previous = try await nextMatch(in: editor.frames, "page \(page)") { frame in
                    frame.rows[0] != shown && frame.rows.contains { $0.contains { $0.text == "│" } }
                }
            }
        }
        print("indent-blankline: \(pages) pages of a 3,000-line file in \(elapsed)")
        #expect(elapsed < .seconds(pages), "each page within a second")
        // PicoVim's native indent guides give way to it.
        try await editor.watchIndentGuides(enabled: true)
        let aside = try await notice(editor, "indent guides aside", poke: "vim.cmd('doautocmd WinScrolled')") {
            if case .indent(let guides) = $0, guides.rows.isEmpty { return guides }
            return nil
        }
        #expect(aside != nil)
        try await editor.watchIndentGuides(enabled: false)
    }

    /// The colors scenario, kept out of `exercise` to bound the compiler's memory.
    private func colorsScenario(_ editor: NeovimSession) async throws {
        // Neovim's default colours, which PicoVim paints, follow each theme's Normal.
        func normal() async throws -> (fg: Int, bg: Int) {
            let value = try await editor.lua(
                "local n = vim.api.nvim_get_hl(0, {name = 'Normal'}); return {n.fg or -1, n.bg or -1}")
            guard case .array(let pair) = value, pair.count == 2 else { throw NeovimError.malformed("Normal") }
            return (try pair[0].number, try pair[1].number)
        }
        func expectTheme(_ command: String) async throws {
            try await editor.input(":\(command)<CR>")
            let colors = try await normal()
            try #require(colors.bg >= 0, "\(command) sets a background")
            let frame = try await nextMatch(in: editor.frames, command) {
                $0.highlights[0]?.background == colors.bg && $0.highlights[0]?.foreground == colors.fg
            }
            let palette = Palette(frame)
            #expect(palette.normal.background == colors.bg && palette.normal.foreground == colors.fg, "\(command)")
        }
        for theme in ["catppuccin", "tokyonight", "kanagawa", "gruvbox", "rose-pine", "nord"] {
            try await expectTheme("colorscheme \(theme)")
        }
        // A light background switches tokyonight to its day style.
        try await expectTheme("colorscheme tokyonight")
        let night = try await normal().bg
        try await expectTheme("set background=light")
        #expect(try await normal().bg != night, "tokyonight day differs from night")
        try await expectTheme("set background=dark")
        // transparent.nvim clears Normal's background. The title observer
        // reports that, and PicoVim's fallback colour fills the editor.
        try await editor.watchTitle()
        var titles = editor.titles.makeAsyncIterator()
        func nextTitle(_ label: String, _ match: (EditorTitle) -> Bool) async throws -> EditorTitle {
            while let title = await titles.next() { if match(title) { return title } }
            throw NeovimError.malformed("titles ended waiting for \(label)")
        }
        _ = try await nextTitle("theme background") { $0.normalBackground == true }
        try await editor.input(":TransparentEnable<CR>")
        _ = try await nextTitle("transparent") { $0.normalBackground == false }
        #expect(try await normal().bg == -1)
        let clear = try await nextMatch(in: editor.frames, "transparent frame") { _ in true }
        #expect(Palette(clear, background: 0x2e3440).normal.background == 0x2e3440)
        try await editor.input(":TransparentDisable<CR>")
        _ = try await nextTitle("opaque again") { $0.normalBackground == true }
    }

    /// The trouble scenario, kept out of `exercise` to bound the compiler's memory.
    private func troubleScenario(_ editor: NeovimSession) async throws {
        _ = try await editor.lua(
            """
            local ns = vim.api.nvim_create_namespace('pico_trouble')
            vim.diagnostic.set(ns, 0, {{lnum = 2, col = 6, message = 'Pico trouble item',
                                        severity = vim.diagnostic.severity.ERROR}})
            """)
        let before = try await editor.state().tabpages[0].windows.count
        // Problems' Trouble section reads a mode without opening Trouble's window.
        let trouble = try #require(try await editor.trouble(mode: "diagnostics"))
        #expect(trouble.modes.contains("diagnostics") && trouble.modes.contains("qflist"))
        let item = try #require(trouble.items.first { $0.message == "Pico trouble item" })
        #expect(item.kind == .trouble && item.path == "alpha.lua" && item.line == 3 && item.column == 7)
        #expect(item.severity == .error)
        #expect(try await editor.state().tabpages[0].windows.count == before)
        #expect(try await editor.trouble(mode: "no-such-mode")?.items.isEmpty == true)
        _ = try await editor.lua("vim.api.nvim_win_set_cursor(0, {1, 0})")
        #expect(try await editor.jump(to: item) == "")
        #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)") == .array([.int(3), .int(6)]))
        try await editor.input(":Trouble diagnostics open focus=true<CR>")
        _ = try await nextMatch(in: editor.frames, "trouble list") { $0.contains("Pico trouble item") }
        #expect(try await editor.state().tabpages[0].windows.count == before + 1, "a split, not a float")
        #expect(try await editor.lua("return vim.bo.filetype") == .string("trouble"))
        let found = try await editor.lua("return vim.fn.search('Pico trouble item', 'w')").number
        try #require(found > 0)
        try await editor.input("<CR>")
        let jumped = try await editor.lua(
            """
            local ok = vim.wait(3000, function()
              return vim.fn.expand('%:t') == 'alpha.lua' and vim.api.nvim_win_get_cursor(0)[1] == 3
            end, 10)
            return ok
            """)
        #expect(jumped == .bool(true), "Return jumps to the diagnostic")
        try await editor.input(":Trouble diagnostics close<CR>")
        _ = try await nextMatch(in: editor.frames, "trouble closed") { !$0.contains("Pico trouble item") }
        // Its text can go before its window does.
        var windows = try await editor.state().tabpages[0].windows.count
        let start = ContinuousClock.now
        while windows != before, start.duration(to: .now) < .seconds(5) {
            try await Task.sleep(for: .milliseconds(20))
            windows = try await editor.state().tabpages[0].windows.count
        }
        #expect(windows == before)
    }

    /// The noice scenario, kept out of `exercise` to bound the compiler's memory.
    private func noiceScenario(_ editor: NeovimSession) async throws {
        try await picoVimStandsAside(editor)
        // noice draws the command line in its own popup through vim.ui_attach.
        try await editor.input(":")
        _ = try await nextMatch(in: editor.frames, "noice command line") { $0.contains("Cmdline") }
        #expect(try await editor.state().tabpages[0].windows.contains { $0.floating })
        try await editor.input("echo 'pico noice'")
        _ = try await nextMatch(in: editor.frames, "typed in popup") { $0.contains("echo 'pico noice'") }
        try await editor.input("<CR>")
        _ = try await nextMatch(in: editor.frames, "message through noice") {
            $0.contains("pico noice") && !$0.contains("echo 'pico noice'")
        }
        #expect(try await editor.awaitingPromptInput() == false, "no hit-enter prompt")
        try await editor.input(":Noice dismiss<CR>")
        _ = try await nextMatch(in: editor.frames, "noice dismissed") { !$0.contains("pico noice") }
    }

    /// The fidget scenario, kept out of `exercise` to bound the compiler's memory.
    private func fidgetScenario(_ editor: NeovimSession) async throws {
        try await picoVimStandsAside(editor)
        _ = try await editor.lua("require('fidget').notify('Pico fidget', vim.log.levels.INFO)")
        let note = try await nextMatch(in: editor.frames, "fidget notification") { $0.contains("Pico fidget") }
        // Fidget's window has 'winblend' 100. Without multigrid Neovim blends
        // it before sending, so every cell on the row keeps the editor's
        // background and PicoVim must not blend again.
        let row = try #require(note.rows.first { $0.map(\.text).joined().contains("Pico fidget") })
        let palette = Palette(note)
        #expect(Set(row.map { palette[$0.highlight].background }) == [palette.normal.background])
        _ = try await editor.lua(
            """
            _G.pico_progress = require('fidget.progress').handle.create({
              title = 'Indexing', message = 'pico files', lsp_client = {name = 'picols'}})
            """)
        _ = try await nextMatch(in: editor.frames, "fidget progress") {
            $0.contains("pico files") && $0.contains("picols")
        }
        _ = try await editor.lua("_G.pico_progress:finish()")
        _ = try await nextMatch(in: editor.frames, "progress finished") {
            !$0.contains("pico files") || $0.contains("Completed")
        }
    }

    /// The fugitive scenario, kept out of `exercise` to bound the compiler's memory.
    private func fugitiveScenario(_ editor: NeovimSession) async throws {
        // A saved change, then fugitive's status window and a diff split.
        try await editor.input("ggA -- changed<Esc>:write<CR>")
        _ = try await nextMatch(in: editor.frames, "saved change") {
            $0.contains("42 -- changed") && $0.mode == "normal"
        }
        try await editor.input(":Git<CR>")
        _ = try await nextMatch(in: editor.frames, "fugitive status") {
            $0.contains("Unstaged (1)") && $0.contains("alpha.lua")
        }
        #expect(try await editor.lua("return vim.bo.filetype") == .string("fugitive"))
        try await editor.input(":close<CR>:Gvdiffsplit<CR>")
        let diff = try await nextMatch(in: editor.frames, "fugitive diff") { frame in
            frame.rows.contains { $0.contains { frame.highlights[$0.highlight]?.background == 0xaa00aa } }
        }
        #expect(diff.contains("-- changed"))
        #expect(try await editor.state().tabpages[0].windows.count == 2)
        try await editor.input(":only<CR>")
        _ = try await nextMatch(in: editor.frames, "diff closed") { frame in
            !frame.rows.contains { $0.contains { frame.highlights[$0.highlight]?.background == 0xaa00aa } }
        }
        // Source Control's history shows a commit through fugitive when it is loaded.
        let head = try await editor.lua("return vim.trim(vim.fn.system('git rev-parse HEAD'))").text
        let root = try await editor.lua("return vim.fn.getcwd()").text
        #expect(try await editor.showCommit(head, root: root) == "")
        #expect(try await editor.lua("return vim.api.nvim_buf_get_name(0)").text.hasPrefix("fugitive://"))
        let shown = try await editor.lua(
            "return table.concat(vim.api.nvim_buf_get_lines(0, 0, 3, false), '|') .. '#' .. vim.bo.filetype")
        #expect(try shown.text.hasPrefix("tree ") || shown.text.hasPrefix("commit "), "\(shown)")
    }

    /// The dap scenario, kept out of `exercise` to bound the compiler's memory.
    private func dapScenario(_ editor: NeovimSession) async throws {
        _ = try await editor.lua("require('dap').toggle_breakpoint()")
        _ = try await nextMatch(in: editor.frames, "breakpoint sign") {
            $0.rows.contains { $0.map(\.text).joined().hasPrefix("B local PicoCandidate") }
        }
        _ = try await editor.lua("require('dapui').open()")
        let panels = try await editor.lua(
            """
            local ok = vim.wait(5000, function()
              local n = 0
              for _, w in ipairs(vim.api.nvim_list_wins()) do
                if vim.bo[vim.api.nvim_win_get_buf(w)].filetype:match('^dapui_') then n = n + 1 end
              end
              return n >= 5
            end, 10)
            return ok
            """)
        try #require(panels == .bool(true), "dap-ui panels open")
        #expect(try await editor.state().tabpages[0].windows.count >= 7)
        _ = try await nextMatch(in: editor.frames, "breakpoints panel") {
            $0.contains("alpha.lua") && $0.contains("Breakpoints") || $0.contains("1 local PicoCandidate")
        }
        _ = try await editor.lua("require('dapui').close()")
        let closed = try await editor.lua(
            "return vim.wait(5000, function() return #vim.api.nvim_tabpage_list_wins(0) == 1 end, 10)")
        #expect(closed == .bool(true), "dap-ui closes its panels")
    }

    /// The flash scenario, kept out of `exercise` to bound the compiler's memory.
    private func flashScenario(_ editor: NeovimSession) async throws {
        // flash reads keys with getchar; type at human speed.
        try await editor.input("s")
        try await Task.sleep(for: .milliseconds(300))
        try await editor.input("Pic")
        let labelled = try await nextMatch(in: editor.frames, "flash labels") { frame in
            frame.rows.contains { row in
                row.map(\.text).joined().contains("print(Pic")
                    && row.contains { frame.highlights[$0.highlight]?.background == 0xff00ff }
            }
        }
        let row = try #require(labelled.rows.first { $0.map(\.text).joined().contains("print(Pic") })
        let label = try #require(row.first { labelled.highlights[$0.highlight]?.background == 0xff00ff }?.text)
        try await Task.sleep(for: .milliseconds(300))
        try await editor.input(label)
        let landed = try await editor.lua(
            """
            local ok = vim.wait(3000, function()
              local c = vim.api.nvim_win_get_cursor(0)
              return c[1] == 3 and c[2] == 6
            end, 10)
            return ok
            """)
        #expect(landed == .bool(true), "label \(label) jumps to line 3")
    }

    /// The zenmode scenario, kept out of `exercise` to bound the compiler's memory.
    private func zenmodeScenario(_ editor: NeovimSession) async throws {
        let before = try await editor.state().tabpages[0].windows.count
        try await editor.input(":ZenMode<CR>")
        _ = try await nextMatch(in: editor.frames, "zen window") { _ in true }
        let zen = try await editor.lua(
            """
            return vim.wait(3000, function()
              local cfg = vim.api.nvim_win_get_config(0)
              return cfg.relative ~= '' and vim.api.nvim_win_get_width(0) == 60
            end, 10)
            """)
        #expect(zen == .bool(true), "the file in a 60-column float")
        #expect(try await editor.lua("return vim.fn.expand('%:t')") == .string("alpha.lua"))
        try await editor.input(":ZenMode<CR>")
        let closed = try await editor.lua(
            "return vim.wait(3000, function() return vim.api.nvim_win_get_config(0).relative == '' end, 10)")
        #expect(closed == .bool(true))
        #expect(try await editor.state().tabpages[0].windows.count == before)
    }

    /// The twilight scenario, kept out of `exercise` to bound the compiler's memory.
    private func twilightScenario(_ editor: NeovimSession) async throws {
        try await editor.input(":edit twilight.lua<CR>2G")
        let plain = try await nextMatch(in: editor.frames, "undimmed") { $0.contains("local function second()") }
        @Sendable func foreground(_ frame: Frame, _ text: String) -> Int? {
            guard let row = frame.rows.first(where: { $0.map(\.text).joined().contains(text) }),
                let joined = Optional(row.map(\.text).joined()), let range = joined.range(of: text)
            else { return nil }
            let column = joined.distance(from: joined.startIndex, to: range.lowerBound)
            return Palette(frame)[row[column + 2].highlight].foreground
        }
        let normal = try #require(foreground(plain, "return 2"))
        try await editor.input(":Twilight<CR>")
        // The other function dims; the one under the cursor keeps its colour.
        let dimmed = try await nextMatch(in: editor.frames, "dimmed") { frame in
            foreground(frame, "return 2").map { $0 != normal } ?? false
        }
        #expect(foreground(dimmed, "return 1") == foreground(plain, "return 1"))
        try await editor.input(":Twilight<CR>")
        _ = try await nextMatch(in: editor.frames, "undimmed again") { foreground($0, "return 2") == normal }
    }

    /// The packages scenario, kept out of `exercise` to bound the compiler's memory.
    private func packagesScenario(_ editor: NeovimSession) async throws {
        // The native Packages panel's snapshot and actions against the real managers.
        var snapshot = try await editor.packageSnapshot()
        #expect(snapshot.managers.isSuperset(of: [.lazy, .mason]))
        let lazy = Dictionary(
            snapshot.plugins.filter { $0.manager == .lazy }.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let oil = try #require(lazy["oil.nvim"])
        #expect(oil.installed && oil.onDemand && !oil.loaded && oil.error.isEmpty && !oil.working)
        #expect(try #require(lazy["nvim-autopairs"]).loaded)
        #expect(snapshot.tools.map(\.name).sorted() == ["picobad", "picolint", "picotool"])
        #expect(snapshot.tools.allSatisfy { !$0.installed && $0.latest == "1.2.0" })
        try await editor.runPackage(.install(tool: "picotool"))
        snapshot = try await packages(editor, "picotool installed") {
            $0.tools.contains { $0.name == "picotool" && $0.installed && !$0.installing }
        }
        let tool = try #require(snapshot.tools.first { $0.name == "picotool" })
        #expect(tool.version == "1.2.0" && !tool.outdated)
        #expect(
            try await editor.lua("return vim.fn.system('picotool')") == .string("picotool\n"),
            "mason's bin folder is on PATH")
        // lazy.nvim's check runs with its window closed.
        try await editor.runPackage(.check)
        // Like lazy.nvim's own window, a failure is final, never working forever.
        _ = try await packages(editor, "check settled") {
            $0.plugins.filter { $0.manager == .lazy }.allSatisfy { !$0.working || !$0.error.isEmpty }
        }
        #expect(try await editor.lua("return vim.bo.filetype") != .string("lazy"))
        #expect(try await editor.state().tabpages[0].windows.allSatisfy { !$0.floating })
        try await editor.runPackage(.uninstall(tool: "picotool"))
        _ = try await packages(editor, "picotool removed") {
            $0.tools.allSatisfy { !$0.installed && !$0.installing }
        }
        // A failed install keeps its reason, and trying again clears it first.
        try await editor.runPackage(.install(tool: "picobad"))
        snapshot = try await packages(editor, "picobad failed") {
            $0.tools.contains { $0.name == "picobad" && !$0.error.isEmpty && !$0.installing }
        }
        #expect(snapshot.tools.first { $0.name == "picobad" }?.installed == false)
        // A plugin no longer in the configuration is listed before Clean deletes it.
        let stray = try await editor.lua(
            """
            local folder = require('lazy.core.config').options.root .. '/stray.nvim'
            vim.fn.mkdir(folder, 'p')
            require('lazy.core.plugin').update_state()
            return folder
            """)
        snapshot = try await packages(editor, "stray listed") { $0.plugins.contains { $0.unused } }
        #expect(snapshot.plugins.filter(\.unused).map(\.name) == ["stray.nvim"])
        try await editor.runPackage(.clean)
        _ = try await packages(editor, "stray deleted") { !$0.plugins.contains { $0.unused } }
        #expect(
            try await editor.rpc.call(
                "nvim_exec_lua", [.string("return vim.uv.fs_stat(...) == nil"), .array([stray])]) == .bool(true))
    }

    /// The Debugger panel reads nvim-dap's own session.
    private func debugInspection(_ editor: NeovimSession) async throws {
        #expect(try await editor.debugInspection() == DebugInspection())
        // Breakpoints are listed before any session.
        #expect(try await editor.debugBreakpoints().isEmpty)
        _ = try await editor.lua(
            """
            for _, line in ipairs({ 1, 2 }) do
              vim.api.nvim_win_set_cursor(0, { line, 0 })
              require('dap').toggle_breakpoint()
            end
            """)
        var points = try await editor.debugBreakpoints()
        #expect(points.map(\.line) == [1, 2] && points.allSatisfy { $0.path.hasSuffix("alpha.lua") && !$0.rejected })
        #expect(points[0].text.contains("PicoCandidate"))
        #expect(try await editor.debugWatch(["count"]).map(\.error) == ["not paused"])
        _ = try await editor.lua("require('dap').continue()")
        let stopped = try await editor.lua(
            """
            return vim.wait(5000, function()
              local s = require('dap').session()
              -- nvim-dap records the stop before it has fetched the frames and scopes.
              return s ~= nil and s.stopped_thread_id ~= nil and s.current_frame ~= nil
                and s.current_frame.scopes ~= nil
            end, 10)
            """)
        try #require(stopped == .bool(true), "the fake adapter stops")
        var inspection = try await editor.debugInspection()
        #expect(inspection.active && inspection.stopped && !inspection.dapUI)
        #expect(inspection.thread == "Main Thread")
        #expect(inspection.frames.map(\.name) == ["inner", "main"])
        #expect(inspection.frames[0].current && inspection.frames[0].path.hasSuffix("alpha.lua"))
        #expect(inspection.frames[0].line == 3)
        let locals = try #require(inspection.scopes.first)
        #expect(locals.name == "Locals" && locals.variables.map(\.name) == ["count", "point"])
        #expect(locals.variables[0].value == "42" && locals.variables[0].type == "integer")
        let point = locals.variables[1]
        #expect(point.reference > 0)
        #expect(try await editor.debugVariables(point.reference).map { "\($0.name)=\($0.value)" } == ["x=1", "y=2"])
        // The adapter refused line 2; a condition reaches the live session.
        points = try await editor.debugBreakpoints()
        #expect(points.map(\.rejected) == [false, true] && points[1].message == "no code here")
        #expect(try await editor.debugBreakpoint(.condition(points[0], "x > 1")) == "")
        #expect(try await editor.debugBreakpoints().first?.condition == "x > 1")
        #expect(try await editor.debugBreakpoint(.remove(points[1])) == "")
        #expect(try await editor.debugBreakpoint(.remove(points[1])) == "That breakpoint is gone")
        #expect(try await editor.debugBreakpoints().map(\.line) == [1])
        #expect(try await editor.debugBreakpoint(.clear) == "")
        #expect(try await editor.debugBreakpoints().isEmpty)
        let watches = try await editor.debugWatch(["count", "point", "missing"])
        #expect(watches.map(\.value) == ["count is watch", "{x=1, y=2}", ""])
        #expect(watches[1].reference == 2 && watches[2].error.contains("missing is not defined"))
        // Setting a value: by its container, or by expression where it can.
        let holder = try #require(try await editor.debugInspection().scopes.first?.reference)
        #expect(try await editor.debugSet(name: "count", container: holder, expression: "", value: "7") == "")
        #expect(try await editor.debugInspection().scopes.first?.variables.first?.value == "7", "read again")
        #expect(
            try await editor.debugSet(name: "count", container: holder, expression: "", value: "bad")
                .contains("not a value"))
        // A watch has no container: a variable of that name will do.
        #expect(try await editor.debugSet(name: "count", container: 0, expression: "count", value: "8") == "")
        #expect(try await editor.debugInspection().scopes.first?.variables.first?.value == "8")
        #expect(try await editor.debugSet(name: "x", container: 2, expression: "", value: "5") == "")
        #expect(try await editor.debugVariables(2).first?.value == "5")
        #expect(
            try await editor.debugSet(name: "point.y", container: 0, expression: "point.y", value: "6")
                == "This debugger cannot change point.y")
        _ = try await editor.lua("require('dap').session().capabilities.supportsSetExpression = true")
        #expect(try await editor.debugSet(name: "y", container: 0, expression: "point.y", value: "6") == "")
        #expect(try await editor.debugVariables(2).last?.value == "6")
        let before = try #require(try await editor.debugConsole())
        #expect(try await editor.debugExecute("answer") == "")
        _ = try await editor.lua("vim.wait(200)")
        let console = try #require(try await editor.debugConsole(since: before.tick))
        #expect(console.lines.contains { $0.contains("answer is repl") })
        #expect(try await editor.debugConsole(since: console.tick) == nil)
        // Choosing a frame makes it current, as nvim-dap's frames widget does.
        #expect(try await editor.selectDebugFrame(inspection.frames[1].id) == "")
        _ = try await editor.lua(
            """
            vim.wait(2000, function()
              local f = require('dap').session().current_frame
              return f.id == 1001 and f.scopes ~= nil and f.scopes[1].variables ~= nil
            end, 10)
            """)
        inspection = try await editor.debugInspection()
        #expect(inspection.frames[1].current && inspection.scopes.first?.variables.map(\.name) == ["argv"])
        #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)[1]") == .int(1))
        #expect(try await editor.selectDebugFrame(99) == "That frame is gone")
        _ = try await editor.lua("require('dap').continue()")
        let ended = try await editor.lua(
            "return vim.wait(5000, function() return require('dap').session() == nil end, 10)")
        #expect(ended == .bool(true))
        #expect(try await editor.debugInspection() == DebugInspection())
    }

    /// The Harpoon panel's reads and actions all go through Harpoon 2.
    private func harpoonList(_ editor: NeovimSession, version: Int) async throws {
        #expect(try await editor.harpoonList() == HarpoonList(loaded: true))
        for file in ["alpha.lua", "zeta.lua"] {
            _ = try await editor.lua("vim.cmd.edit('\(file)')")
            #expect(try await editor.harpoon(.addCurrent) == "")
        }
        var list = try await editor.harpoonList()
        #expect(list.entries.map(\.text) == ["alpha.lua", "zeta.lua"])
        #expect(list.entries.map(\.slot) == [1, 2] && list.current == 2)
        #expect(list.entries[1].path.hasSuffix("/zeta.lua") && list.entries[1].path.hasPrefix("/"))
        // Harpoon's own list, and so the user's own mappings, see the new order.
        #expect(try await editor.harpoon(.reorder([2, 1])) == "")
        list = try await editor.harpoonList()
        #expect(list.entries.map(\.text) == ["zeta.lua", "alpha.lua"] && list.current == 1)
        let first =
            version == 1
            ? "return require('harpoon.mark').get_marked_file_name(1)" : "return require('harpoon'):list():get(1).value"
        #expect(try await editor.lua(first) == .string("zeta.lua"))
        #expect(try await editor.harpoon(.select(2)) == "")
        #expect(try await editor.lua("return vim.fn.expand('%:t')") == .string("alpha.lua"))
        #expect(try await editor.harpoonList().current == 2)
        #expect(try await editor.harpoon(.remove(2)) == "")
        #expect(try await editor.harpoonList().entries.map(\.slot) == [1])
        #expect(try await editor.harpoon(.select(1)) == "")
    }

    private func cocCompletion(_ editor: NeovimSession) async throws {
        func menu(_ what: String, where matches: @escaping (CompletionMenu) -> Bool) async throws -> CompletionMenu {
            try #require(
                try await notice(editor, what) {
                    if case .completion(.menu(let menu)) = $0, matches(menu) { return menu }
                    return nil
                })
        }
        try await editor.watchCompletion(enabled: true)
        let ready = try await editor.lua(
            "return vim.wait(8000, function() return vim.g.coc_service_initialized == 1 end)")
        try #require(ready == .bool(true))
        _ = try await editor.lua(
            "vim.cmd.enew() vim.api.nvim_buf_set_lines(0, 0, -1, false, {'zqvolong zqvoshort zqvotall', ''}) vim.cmd('2')"
        )
        #expect(try await editor.lua("return vim.fn.CocAction('ensureDocument')") == .bool(true))
        try await editor.input("izq")
        // coc looks once typing pauses, and only from two letters on.
        try await Task.sleep(for: .milliseconds(200))
        try await editor.input("vo")
        let opened = try await menu("coc menu") { $0.total == 3 && $0.items[0].matches == [0..<4] }
        #expect(Set(opened.items.map(\.label)) == ["zqvolong", "zqvoshort", "zqvotall"])
        #expect(opened.row == 1 && opened.column == 0 && opened.selected == 0)
        #expect(opened.items.allSatisfy { $0.detail == "A" && $0.matches == [0..<4] }, "\(opened.items)")
        #expect(
            try await editor.lua("return vim.api.nvim_win_get_config(vim.fn['coc#pum#winid']()).hide") == .bool(true))
        try await editor.input("<C-n>")
        let moved = try await menu("coc selection") { $0.selected == 1 }
        #expect(moved.items == opened.items)
        try await editor.chooseCompletion(2, from: .plugin)
        let closed = try await notice(editor, "coc closes") {
            if case .completion(.closed) = $0 { return true }
            return nil
        }
        #expect(closed == true)
        #expect(try await editor.lua("return vim.api.nvim_get_current_line()") == .string(opened.items[2].label))
        try await editor.watchCompletion(enabled: false)
    }

    /// Kept out of `exercise`, whose size slows the compiler.
    private func nativePicker(_ editor: NeovimSession, source: String) async throws {
        // The native picker mirrors Telescope or Snacks; typing, selecting and Return go through it.
        // Narrower than Telescope's own limit for a preview, which the panel still shows.
        if source == "telescope" { try await editor.rpc.call("nvim_ui_try_resize", [.int(90), .int(24)]) }
        try await editor.watchPickers(enabled: true)
        try await editor.input("<C-p>")
        let opened = try #require(
            try await notice(editor, "picker opens") {
                if case .picker(let p) = $0, p.title == "Find fixture", p.source == source, p.selected == 0,
                    p.entries.contains(where: { $0.text == "zeta.lua" })
                {
                    return p
                }
                return nil
            })
        #expect(opened.total == opened.entries.count)
        try await editor.setPickerPrompt("zeta", buffer: opened.buffer)
        let filtered = try #require(
            try await notice(editor, "picker filters") {
                if case .picker(let p) = $0, p.prompt == "zeta", p.entries.map(\.text) == ["zeta.lua"],
                    p.selected == 0, !p.preview.isEmpty
                {
                    return p
                }
                return nil
            })
        #expect(filtered.entries[0].path.hasSuffix("zeta.lua"))
        if source == "snacks" {
            // Snacks' own windows are hidden while the panel shows, the input still current.
            let hidden = try await editor.lua(
                """
                local picker = Snacks.picker.get({ tab = false })[1]
                local shown, total = 0, 0
                for _, list in ipairs({ picker.layout.wins, picker.layout.box_wins }) do
                  for _, win in pairs(list) do
                    if win.win and vim.api.nvim_win_is_valid(win.win) then
                      total = total + 1
                      if not vim.api.nvim_win_get_config(win.win).hide then shown = shown + 1 end
                    end
                  end
                end
                return total > 2 and shown == 0 and vim.api.nvim_get_current_win() == picker.input.win.win
                """)
            #expect(hidden == .bool(true))
            // The list drops icons, so its rows look none up: each lookup without an icon plugin searches the runtime path.
            let lookups = try await editor.lua(
                """
                local picker, icon, count = Snacks.picker.get({ tab = false })[1], Snacks.util.icon, 0
                Snacks.util.icon = function(...) count = count + 1 return icon(...) end
                local before = picker.opts.icons.files.enabled
                picker.__picovim_send()
                Snacks.util.icon = icon
                return { count, picker.opts.icons.files.enabled == before }
                """)
            #expect(lookups == .array([.int(0), .bool(true)]))
        } else if source == "mini.pick" {
            let hidden = try await editor.lua(
                "return vim.api.nvim_win_get_config(MiniPick.get_picker_state().windows.main).hide")
            #expect(hidden == .bool(true))
            // A selection moved by its own keys shows too.
            try await editor.setPickerPrompt("", buffer: opened.buffer)
            try await editor.sendPickerKeys("<C-n>", buffer: opened.buffer)
            let moved = try await notice(editor, "selection moves") {
                if case .picker(let p) = $0, p.prompt.isEmpty, p.selected == 1 { return true }
                return nil
            }
            #expect(moved == true)
            try await editor.setPickerPrompt("zeta", buffer: opened.buffer)
        } else {
            let hidden = try await editor.lua(
                """
                local status = require('telescope.state').get_status(\(opened.buffer))
                local shown, total = 0, 0
                for _, name in ipairs({ 'prompt_win', 'results_win', 'preview_win', 'prompt_border_win' }) do
                  local id = status[name]
                  if type(id) == 'number' and vim.api.nvim_win_is_valid(id) then
                    total = total + 1
                    if not vim.api.nvim_win_get_config(id).hide then shown = shown + 1 end
                  end
                end
                return total > 2 and shown == 0 and vim.api.nvim_get_current_win() == status.prompt_win
                """)
            #expect(hidden == .bool(true))
        }
        if source != "mini.pick" {
            // "Next" moves down the panel, Tab marks, and Escape leaves the
            // prompt in Normal mode, where the panel sends letters as commands.
            try await editor.setPickerPrompt("", buffer: opened.buffer)
            func waitFor(_ what: String, _ matches: @escaping (PickerSnapshot) -> Bool) async throws {
                let seen = try await notice(editor, what) {
                    if case .picker(let p) = $0, matches(p) { return true }
                    return nil
                }
                #expect(seen == true)
            }
            try await waitFor("everything back") { $0.prompt.isEmpty && $0.entries.count > 1 && $0.selected == 0 }
            try await editor.sendPickerKeys("<C-n>", buffer: opened.buffer)
            try await waitFor("next moves down") { $0.selected == 1 }
            try await editor.sendPickerKeys("<Tab>", buffer: opened.buffer)
            try await waitFor("Tab marks") { $0.entries.map(\.marked).filter { $0 }.count == 1 }
            try await editor.sendPickerKeys("<Tab>", buffer: opened.buffer)
            if source == "telescope" {
                try await editor.sendPickerKeys("<Esc>", buffer: opened.buffer)
                try await waitFor("Normal mode") { $0.normal }
                try await editor.sendPickerKeys("i", buffer: opened.buffer)
                try await waitFor("typing again") { !$0.normal }
            }
            try await editor.setPickerPrompt("zeta", buffer: opened.buffer)
            try await waitFor("filtered again") { $0.entries.map(\.text) == ["zeta.lua"] }
        }
        try await editor.selectPickerEntry(0, buffer: opened.buffer)
        try await editor.sendPickerKeys("<CR>", buffer: opened.buffer)
        let closed = try await notice(editor, "picker closes") {
            if case .picker(let p) = $0, p.buffer == opened.buffer, p.closed { return true }
            return nil
        }
        #expect(closed == true)
        guard source == "snacks" else { return }
        // Matches keep their line and text, and the explorer, a sidebar, stays Snacks' own.
        _ = try await editor.lua(
            """
            Snacks.explorer()
            vim.wait(500, function() return #Snacks.picker.get({ source = 'explorer' }) > 0 end, 10)
            Snacks.picker.pick({ title = 'Lines', format = 'file', items = {
              { text = 'one', file = 'alpha.lua', pos = { 1, 0 }, line = 'first hit' },
              { text = 'two', file = 'alpha.lua', pos = { 2, 0 }, line = 'second hit' } } })
            """)
        let lines = try await notice(editor, "matches with their lines") {
            if case .picker(let p) = $0, !p.closed, !p.entries.isEmpty { return p }
            return nil
        }
        #expect(lines?.title == "Lines", "the explorer is not a picker")
        let texts = lines?.entries.map(\.text) ?? []
        #expect(texts.count == 2 && texts[0].contains("first hit") && texts[1].contains("second hit"))
        _ = try await editor.lua(
            """
            for _, picker in ipairs(Snacks.picker.get({ tab = false })) do picker:close() end
            vim.wait(200, function() return vim.fn.expand('%:t') == 'zeta.lua' end, 10)
            """)
    }
}
