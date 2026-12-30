import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore
@testable import PicoVimPresentation

private let plugins =
    (ProcessInfo.processInfo.environment["PICOVIM_PLUGIN_ROOT"].map { URL(fileURLWithPath: $0) }
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".toolchain/plugins"))

private func path(_ name: String) -> String { plugins.appendingPathComponent(name).path }
private func installed(_ name: String) -> Bool { FileManager.default.fileExists(atPath: path(name)) }

/// The first notice `matches` turns into a value.
private func next<T: Sendable>(
    in notices: AsyncStream<EditorNotice>, _ name: String, _ matches: @escaping @Sendable (EditorNotice) -> T?
) async throws -> T {
    try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask {
            for await notice in notices { if let value = matches(notice) { return value } }
            return nil
        }
        group.addTask {
            try await Task.sleep(for: .seconds(10))
            throw NeovimError.timeout(name)
        }
        defer { group.cancelAll() }
        guard let value = try await group.next() ?? nil else { throw NeovimError.timeout(name) }
        return value
    }
}

private func menu(_ notice: EditorNotice) -> CompletionMenu? {
    if case .completion(.menu(let menu)) = notice { return menu }
    return nil
}

private func closed(_ notice: EditorNotice) -> Bool? { notice == .completion(.closed) ? true : nil }

private func with(
    _ config: String, multigrid: Bool = false, width: Int = 100, height: Int = 24,
    _ body: (NeovimSession) async throws -> Void
) async throws {
    let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'\n" + config)
    defer { withExtendedLifetime(profile) {} }
    let editor = try await profile.launch(width: width, height: height, multigrid: multigrid)
    do {
        try await body(editor)
        try await editor.discardFixture()
    } catch {
        try? await editor.discardFixture()
        throw error
    }
}

extension NeovimSession {
    fileprivate func run(_ code: String, _ arguments: [Value] = []) async throws -> Value {
        try await rpc.call("nvim_exec_lua", [.string(code), .array(arguments)])
    }
    fileprivate func fill(_ lines: [String]) async throws {
        _ = try await run("vim.api.nvim_buf_set_lines(0, 0, -1, false, ...)", [.array(lines.map { .string($0) })])
    }
    /// Floats Neovim would draw.
    fileprivate func visibleFloats() async throws -> Value {
        try await run(
            """
            local count = 0
            for _, window in ipairs(vim.api.nvim_list_wins()) do
              local config = vim.api.nvim_win_get_config(window)
              if config.relative ~= '' and not config.hide then count = count + 1 end
            end
            return count
            """)
    }
}

private let cmpConfig = """
    vim.opt.runtimepath:prepend('\(path("nvim-cmp"))')
    local cmp = require('cmp')
    local source = {}
    function source.new() return setmetatable({}, { __index = source }) end
    function source:complete(_, done)
      local items = {}
      for index = 1, 30 do
        items[index] = { label = ('candidate%02d'):format(index), kind = 3, sortText = ('%02d'):format(index),
          documentation = { kind = 'markdown', value = '**About** ' .. index } }
      end
      items[2].deprecated = true
      done(items)
    end
    cmp.register_source('fake', source.new())
    cmp.setup({
      completion = { autocomplete = false }, sources = { { name = 'fake' } }, preselect = cmp.PreselectMode.None,
      formatting = { format = function(_, item) item.menu = '[fake]' return item end },
      mapping = { ['<C-Space>'] = cmp.mapping.complete(), ['<CR>'] = cmp.mapping.confirm({ select = false }),
        ['<C-n>'] = cmp.mapping.select_next_item(), ['<C-e>'] = cmp.mapping.abort(),
        ['<C-d>'] = cmp.mapping.scroll_docs(4) },
    })
    """

/// cmp sets its mappings up on entering Insert mode, so they come after the text.
private func complete(_ text: String, in editor: NeovimSession) async throws {
    try await editor.input("i" + text)
    _ = try await nextMatch(in: editor.frames, "text") { $0.mode == "insert" && $0.contains(text) }
    try await editor.input("<C-Space>")
}

@Suite(.enabled(if: installed("nvim-cmp")))
struct CompletionTests {
    /// nvim-cmp's menu arrives as data while its own windows stay hidden, and
    /// cmp still selects, scrolls and inserts.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func cmpDrawsNatively(multigrid: Bool) async throws {
        try await with(cmpConfig, multigrid: multigrid) { editor in
            try await editor.watchCompletion(enabled: true)
            try await complete("one cand", in: editor)
            let first = try await next(in: editor.notices, "menu", menu)
            #expect(first.row == 0 && first.column == 4, "where the word starts")
            #expect(first.total == 30 && first.items.count == 12 && first.first == 0 && first.selected == nil)
            let item = try #require(first.items.first)
            #expect(item.label == "candidate01" && item.kind == 3 && item.detail == "[fake]")
            #expect(item.matches == [0..<4] && !item.deprecated)
            #expect(first.items[1].deprecated)
            #expect(try await editor.visibleFloats() == .int(0))
            #expect(try await editor.state().tabpages[0].windows.count == 1, "hidden windows are not a layout change")

            // cmp filters once more after opening; a selection made before
            // that narrows the list to itself, with cmp's own menu too.
            try await Task.sleep(for: .milliseconds(300))
            try await editor.input("<C-n>")
            let chosen = try await next(in: editor.notices, "selection") { menu($0)?.selected == 0 ? true : nil }
            #expect(chosen)
            let text = try await next(in: editor.notices, "documentation") {
                if case .completion(.documentation(let text)) = $0, !text.isEmpty { return text }
                return nil
            }
            #expect(text.contains("**About** 1"))
            try await editor.input("<C-d>")
            let lines = try await next(in: editor.notices, "scrolling") {
                if case .completion(.scrollDocumentation(let lines)) = $0 { return lines }
                return nil
            }
            #expect(lines == 4)
            #expect(try await editor.visibleFloats() == .int(0))

            // Scrolling shows other rows and keeps the selection.
            try await editor.scrollCompletion(by: 5)
            let scrolled = try await next(in: editor.notices, "rows") { menu($0).flatMap { $0.first == 5 ? $0 : nil } }
            #expect(scrolled.selected == 0 && scrolled.items.first?.label == "candidate06")

            try await editor.chooseCompletion(6, from: .plugin)
            _ = try await next(in: editor.notices, "closed", closed)
            #expect(try await editor.run("return vim.api.nvim_get_current_line()") == .string("one candidate07"))
        }
    }

    /// Switched off, cmp draws its own menu again; a menu on the command line
    /// is always cmp's.
    @Test(.timeLimit(.minutes(1))) func cmpGetsItsWindowsBack() async throws {
        try await with(cmpConfig) { editor in
            try await editor.watchCompletion(enabled: true)
            try await complete("cand", in: editor)
            _ = try await next(in: editor.notices, "menu", menu)
            try await editor.watchCompletion(enabled: false)
            _ = try await next(in: editor.notices, "closed", closed)
            try await editor.input("<C-e><C-Space>")
            _ = try await nextMatch(in: editor.frames, "cmp's own menu") {
                $0.rows.dropFirst().contains { $0.map(\.text).joined().contains("candidate01") }
            }
            #expect(try await editor.visibleFloats() != .int(0))
        }
    }

    /// cmp loaded after PicoVim attached, as lazy.nvim does on InsertEnter.
    @Test(.timeLimit(.minutes(1))) func cmpLoadedLater() async throws {
        try await with("") { editor in
            try await editor.watchCompletion(enabled: true)
            _ = try await editor.run(cmpConfig)
            try await complete("cand", in: editor)
            let first = try await next(in: editor.notices, "menu", menu)
            #expect(first.total == 30)
            #expect(try await editor.visibleFloats() == .int(0))
        }
    }
}

private let blinkConfig = """
    vim.opt.runtimepath:prepend('\(path("blink.cmp"))')
    package.preload['pico_source'] = function()
      local source = {}
      function source.new() return setmetatable({}, { __index = source }) end
      function source:get_completions(_, done)
        local items = {}
        for index = 1, 30 do
          items[index] = { label = ('candidate%02d'):format(index), kind = 3, sortText = ('%02d'):format(index),
            labelDetails = { description = '[fake]' }, detail = 'function candidate()',
            documentation = { kind = 'markdown', value = '**About** ' .. index } }
        end
        items[2].deprecated = true
        done({ items = items, is_incomplete_forward = false, is_incomplete_backward = false })
      end
      return source
    end
    require('blink.cmp').setup({
      fuzzy = { implementation = 'lua', prebuilt_binaries = { download = false } },
      keymap = { preset = 'none', ['<C-Space>'] = { 'show' }, ['<C-n>'] = { 'select_next' },
        ['<CR>'] = { 'accept', 'fallback' }, ['<C-d>'] = { 'scroll_documentation_down' } },
      sources = { default = { 'fake' }, providers = { fake = { name = 'Fake', module = 'pico_source' } } },
      completion = { menu = { auto_show = true }, list = { selection = { preselect = false, auto_insert = false } },
        documentation = { auto_show = true, auto_show_delay_ms = 0 } },
      cmdline = { enabled = true, keymap = { preset = 'none', ['<C-Space>'] = { 'show' } },
        completion = { menu = { auto_show = false } } },
    })
    """

@Suite(.enabled(if: installed("blink.cmp")))
struct BlinkCompletionTests {
    /// blink's menu arrives as data while its windows stay hidden, and blink
    /// still selects, scrolls and inserts.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func drawsNatively(multigrid: Bool) async throws {
        try await with(blinkConfig, multigrid: multigrid) { editor in
            try await editor.watchCompletion(enabled: true)
            try await editor.input("ione cand")
            let first = try await next(in: editor.notices, "menu") { menu($0).flatMap { $0.total == 30 ? $0 : nil } }
            #expect(first.row == 0 && first.column == 4 && first.commandByte == nil, "where the word starts")
            #expect(first.items.count == 10 && first.first == 0 && first.selected == nil, "blink's own max_height")
            let item = try #require(first.items.first)
            #expect(item.label == "candidate01" && item.kind == 3 && item.detail == "[fake]")
            #expect(item.matches.map(\.lowerBound) == [0, 1, 2, 3] && !item.deprecated)
            #expect(first.items[1].deprecated)
            #expect(try await editor.visibleFloats() == .int(0))
            try await Task.sleep(for: .milliseconds(200))
            try await editor.input("<C-n>")
            _ = try await next(in: editor.notices, "selection") { menu($0)?.selected == 0 ? true : nil }
            let text = try await next(in: editor.notices, "documentation") {
                if case .completion(.documentation(let text)) = $0, !text.isEmpty { return text }
                return nil
            }
            #expect(text.contains("**About** 1") && text.contains("function candidate()"))
            #expect(try await editor.visibleFloats() == .int(0))
            try await editor.input("<C-d>")
            let lines = try await next(in: editor.notices, "scrolling") {
                if case .completion(.scrollDocumentation(let lines)) = $0 { return lines }
                return nil
            }
            #expect(lines == 4)
            try await editor.scrollCompletion(by: 5)
            let scrolled = try await next(in: editor.notices, "rows") { menu($0).flatMap { $0.first == 5 ? $0 : nil } }
            #expect(scrolled.selected == 0 && scrolled.items.first?.label == "candidate06")
            try await editor.chooseCompletion(6, from: .plugin)
            _ = try await next(in: editor.notices, "closed", closed)
            _ = try await nextMatch(in: editor.frames, "accepted") { $0.contains("one candidate07") }
        }
    }

    @Test(.timeLimit(.minutes(1))) func getsItsWindowsBack() async throws {
        try await with(blinkConfig) { editor in
            try await editor.watchCompletion(enabled: true)
            try await editor.input("icand")
            _ = try await next(in: editor.notices, "menu", menu)
            try await editor.watchCompletion(enabled: false)
            _ = try await next(in: editor.notices, "closed", closed)
            try await editor.input("<Esc>ocand")
            _ = try await nextMatch(in: editor.frames, "blink's own menu") { $0.contains("candidate05") }
            #expect(try await editor.visibleFloats() != .int(0))
        }
    }

    /// On PicoVim's command line the menu is native; on Neovim's it is blink's.
    @Test(.timeLimit(.minutes(1))) func commandLine() async throws {
        try await with(blinkConfig) { editor in
            try await editor.setExternal(commandLine: true, messages: false)
            try await editor.watchCompletion(enabled: true)
            try await editor.input(":echo cole<C-Space>")
            let shown = try await next(in: editor.notices, "menu") { menu($0).flatMap { $0.total > 1 ? $0 : nil } }
            #expect(shown.commandByte == 5)
            #expect(try await editor.visibleFloats() == .int(0))
        }
    }
}

@Suite(.enabled(if: installed("nvim-cmp")))
struct CommandLineCompletionTests {
    private func config(_ view: String) -> String {
        cmpConfig + """

            cmp.setup.cmdline(':', { completion = { autocomplete = false }, view = { entries = '\(view)' },
              mapping = { ['<C-Space>'] = { c = cmp.mapping.complete() }, ['<C-n>'] = { c = cmp.mapping.select_next_item() } },
              sources = { { name = 'fake' } } })
            """
    }

    /// cmp's list and its one-line wildmenu both become the native menu, by
    /// the native command line.
    @Test(.timeLimit(.minutes(1)), arguments: ["custom", "wildmenu"])
    func cmpOnTheNativeCommandLine(view: String) async throws {
        try await with(config(view)) { editor in
            try await editor.setExternal(commandLine: true, messages: false)
            try await editor.watchCompletion(enabled: true)
            try await editor.input(":echo cand")
            try await Task.sleep(for: .milliseconds(200))
            try await editor.input("<C-Space>")
            let shown = try await next(in: editor.notices, "menu", menu)
            #expect(shown.commandByte == 5 && shown.total == 30 && shown.items.count == 12)
            #expect(try await editor.visibleFloats() == .int(0))
            try await Task.sleep(for: .milliseconds(300))
            try await editor.input("<C-n>")
            _ = try await next(in: editor.notices, "selection") { menu($0)?.selected == 0 ? true : nil }
            try await editor.chooseCompletion(3, from: .plugin)
            _ = try await next(in: editor.notices, "closed", closed)
            // cmp closes its menu first, then types the text.
            var typed = try await editor.run("return vim.fn.getcmdline()")
            let start = ContinuousClock.now
            while typed != .string("echo candidate04"), start.duration(to: .now) < .seconds(5) {
                try await Task.sleep(for: .milliseconds(10))
                typed = try await editor.run("return vim.fn.getcmdline()")
            }
            #expect(typed == .string("echo candidate04"))
        }
    }

    /// Neovim's own command line keeps cmp's own menu.
    @Test(.timeLimit(.minutes(1))) func cmpOnNeovimsCommandLine() async throws {
        try await with(config("custom")) { editor in
            try await editor.watchCompletion(enabled: true)
            try await editor.input(":echo cand")
            try await Task.sleep(for: .milliseconds(200))
            try await editor.input("<C-Space>")
            _ = try await nextMatch(in: editor.frames, "cmp's own menu") { $0.contains("candidate05") }
            #expect(try await editor.visibleFloats() != .int(0))
        }
    }
}

struct NeovimPopupTests {
    /// `<C-n>` and a user function's menu, without any plugin.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func neovimsOwnMenuArrives(multigrid: Bool) async throws {
        try await with("vim.o.completeopt = 'menuone,noinsert'", multigrid: multigrid) { editor in
            guard editor.supportsExternalMessages else { return }
            try await editor.setExternal(commandLine: false, messages: false, popup: true)
            try await editor.input(":vsplit | wincmd l<CR>i  ")
            _ = try await editor.run(
                """
                vim.schedule(function() vim.fn.complete(3, {
                  { word = 'alpha', kind = 'Function', menu = 'one', info = 'About alpha' }, { word = 'beta', kind = 'v' } }) end)
                """)
            let frame = try await nextMatch(in: editor.frames, "popup") { $0.external.popup != nil }
            let popup = try #require(frame.external.popup)
            #expect(popup.items.map(\.word) == ["alpha", "beta"] && popup.selected == 0)
            let origin = frame.origin(ofGrid: popup.grid)
            #expect(origin.column + popup.column == frame.cursor?.column && origin.row + popup.row == 0)
            let menu = try #require(CompletionMenu(popup, row: 0, column: 0))
            #expect(menu.items.map(\.kind) == [3, 6] && menu.items[0].detail == "one" && menu.selected == 0)
            #expect(!frame.contains("alpha"), "Neovim leaves the drawing to PicoVim")
            #expect(try await editor.state().popupVisible == false, "so it covers nothing")
            try await editor.chooseCompletion(1, from: .neovim)
            let after = try await nextMatch(in: editor.frames, "accepted") { $0.external.popup == nil }
            #expect(after.contains("beta"))

            // Switched off, Neovim draws it.
            try await editor.setExternal(commandLine: false, messages: false, popup: false)
            _ = try await editor.run("vim.schedule(function() vim.fn.complete(3, { 'gamma', 'delta' }) end)")
            _ = try await nextMatch(in: editor.frames, "Neovim's menu") { $0.contains("delta") }
        }
    }

    @Test func theMenuScrollsOnlyAsFarAsItMust() throws {
        let items = (0..<30).map { NeovimPopup.Item(word: "\($0)", kind: "", menu: "", info: "") }
        func menu(_ selected: Int, from first: Int) throws -> CompletionMenu {
            try #require(
                CompletionMenu(
                    NeovimPopup(items: items, selected: selected, row: 0, column: 0, grid: 1), row: 0, column: 0,
                    first: first))
        }
        #expect(try menu(-1, from: 0).selected == nil)
        #expect(try menu(-1, from: 99).first == 18)
        #expect(try [menu(12, from: 0), menu(5, from: 3), menu(2, from: 3)].map(\.first) == [1, 3, 2])
    }
}

struct NumberedPromptTests {
    @Test(.timeLimit(.minutes(1))) func neovimsNumberedListsAreAnswered() async throws {
        try await with("vim.o.spell = true vim.o.spelllang = 'en'") { editor in
            guard editor.supportsExternalMessages else { return }
            try await editor.setExternal(commandLine: true, messages: true)
            func question() async throws -> NumberedChoices? {
                let frame = try await nextMatch(in: editor.frames, "a numbered prompt") {
                    $0.external.commandLine?.prompt.isEmpty == false && $0.external.messages.last?.kind == "confirm"
                }
                return NumberedChoices(
                    message: frame.external.messages.last?.text ?? "", prompt: frame.external.commandLine?.prompt ?? "")
            }
            try await editor.input("ihelo<Esc>z=")
            let words = try #require(try await question())
            #expect(words.items.count > 3 && words.title.contains("helo"))
            try await editor.input("2<CR>")
            _ = try await nextMatch(in: editor.frames, "the answer") { $0.external.commandLine == nil }
            let word = words.items[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            #expect(try await editor.run("return vim.api.nvim_get_current_line()") == .string(word))

            try await editor.input(":let g:picked = inputlist(['Colour?', 'red', 'blue'])<CR>")
            let colours = try #require(try await question())
            #expect(colours.title == "Colour?" && colours.items == ["red", "blue"])
            try await editor.input("<CR>")
            _ = try await nextMatch(in: editor.frames, "cancelled") { $0.external.commandLine == nil }
            #expect(try await editor.run("return vim.g.picked") == .int(0))
        }
    }
}

struct MarkdownOutlineTests {
    @Test(.timeLimit(.minutes(1))) func headingsStandInForSymbols() async throws {
        try await with("") { editor in
            try await editor.fill([
                "---", "title: x", "---", "# One ##", "text", "", "## Two *a*", "```sh", "# not a heading", "```",
                "Setext", "------", "- item", "---", "#hashtag", "### Deep", "Last", "====",
            ])
            #expect(try await editor.documentSymbols(markdown: true).symbols.isEmpty, "only Markdown files")
            _ = try await editor.run("vim.bo.filetype = 'markdown'")
            #expect(try await editor.documentSymbols().error.isEmpty == false, "off: a language server or nothing")
            let result = try await editor.documentSymbols(markdown: true)
            #expect(result.error.isEmpty)
            #expect(result.symbols.map(\.name) == ["One", "Two *a*", "Setext", "Deep", "Last"])
            #expect(result.symbols.map(\.depth) == [0, 1, 1, 2, 0])
            #expect(result.symbols.map(\.firstLine) == [3, 6, 10, 15, 16])
            #expect(result.symbols.map(\.lastLine) == [15, 9, 15, 15, 17])
            #expect(result.symbols[3].container == "Setext")
            #expect(try await editor.jump(to: result.symbols[3]).isEmpty)
            #expect(try await editor.run("return vim.fn.line('.')") == .int(16))
        }
    }
}

struct ZenModeTests {
    private func zen(_ active: Bool) -> @Sendable (EditorNotice) -> ZenMode? {
        { if case .zen(let zen) = $0, zen.active == active { return zen } else { return nil } }
    }

    /// The current window alone in a tab page, then everything as it was.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func withoutAPlugin(multigrid: Bool) async throws {
        try await with("vim.o.laststatus = 2", multigrid: multigrid, width: 160) { editor in
            try await editor.fill((1...50).map(String.init))
            _ = try await editor.run("vim.cmd('vsplit') vim.api.nvim_win_set_width(0, 110)")
            try await editor.watchZen(enabled: true)
            try await editor.toggleZen()
            let on = try await next(in: editor.notices, "zen", zen(true))
            #expect(on == ZenMode(active: true, width: 120, height: 1))
            #expect(
                try await editor.run("return { #vim.api.nvim_tabpage_list_wins(0), vim.o.laststatus }").elements() == [
                    .int(1), .int(0),
                ])
            // The narrower screen would squeeze the other tab page's splits.
            try await editor.resize(width: 100, height: 24)
            try await editor.input("20G")
            try await editor.toggleZen()
            _ = try await next(in: editor.notices, "zen ended", zen(false))
            try await editor.resize(width: 160, height: 24)
            let restored = try await editor.run(
                """
                vim.wait(2000, function() return vim.api.nvim_win_get_width(0) == 110 end, 10)
                return { #vim.api.nvim_list_tabpages(), vim.api.nvim_win_get_width(0), vim.o.laststatus, vim.fn.line('.') }
                """)
            #expect(try restored.elements() == [.int(1), .int(110), .int(2), .int(20)])
        }
    }

    /// Quitting the window ends Zen mode, as does going to another tab page.
    /// A split, such as :help, stays in it.
    @Test(.timeLimit(.minutes(1)), arguments: [":q<CR>", ":tabprevious<CR>", ":help<CR>gt"])
    func leavingEndsIt(keys: String) async throws {
        try await with("") { editor in
            try await editor.watchZen(enabled: true)
            try await editor.toggleZen()
            _ = try await next(in: editor.notices, "zen", zen(true))
            try await editor.input(keys)
            _ = try await next(in: editor.notices, "zen ended", zen(false))
        }
    }

    /// `:ZenMode` keeps its width, options, twilight and callbacks.
    @Test(.enabled(if: installed("zen-mode.nvim") && installed("twilight.nvim")), .timeLimit(.minutes(1)))
    func theirPluginOpensOurs() async throws {
        try await with(
            """
            vim.opt.runtimepath:prepend('\(path("zen-mode.nvim"))') vim.opt.runtimepath:prepend('\(path("twilight.nvim"))')
            Calls = {}
            vim.wo.number = true
            require('twilight').setup({ treesitter = false })
            require('zen-mode').setup({ window = { width = 0.5, options = { number = false } },
              on_open = function() table.insert(Calls, 'open') end, on_close = function() table.insert(Calls, 'close') end })
            """
        ) { editor in
            _ = try await editor.run("vim.cmd('runtime plugin/zen-mode.vim')")
            try await editor.watchZen(enabled: true)
            try await editor.input(":ZenMode<CR>")
            let on = try await next(in: editor.notices, "zen", zen(true))
            #expect(on.width == 0.5 && on.height == 1)
            let state = try await editor.run(
                "return { vim.wo.number, require('twilight.view').enabled, require('zen-mode.view').is_open() ~= false, #Calls }"
            )
            #expect(try state.elements() == [.bool(false), .bool(true), .bool(true), .int(1)])
            #expect(try await editor.visibleFloats() == .int(0))
            try await editor.input(":ZenMode<CR>")
            _ = try await next(in: editor.notices, "zen ended", zen(false))
            let after = try await editor.run(
                "return { vim.wo.number, require('twilight.view').enabled, #vim.api.nvim_list_tabpages(), #Calls }")
            #expect(try after.elements() == [.bool(true), .bool(false), .int(1), .int(2)])

            // Switched off, the plugin opens its own floats.
            try await editor.watchZen(enabled: false)
            try await editor.input(":ZenMode<CR>")
            _ = try await editor.run("vim.wait(2000, function() return #vim.api.nvim_list_wins() == 3 end, 10)")
            #expect(try await editor.visibleFloats() == .int(2))
        }
    }
}

struct PluginCommandTests {
    private func opened(_ panel: NativePanel) -> @Sendable (EditorNotice) -> Bool? {
        { $0 == .open(panel) ? true : nil }
    }

    @Test(.enabled(if: installed("undotree") && installed("vim-fugitive")), .timeLimit(.minutes(1)))
    func theirCommandsOpenOurPanels() async throws {
        try await with(
            """
            vim.opt.runtimepath:prepend('\(path("undotree"))') vim.opt.runtimepath:prepend('\(path("vim-fugitive"))')
            """
        ) { editor in
            _ = try await editor.run("vim.cmd('runtime plugin/undotree.vim') vim.cmd('runtime plugin/fugitive.vim')")
            func definitions() async throws -> Value {
                try await editor.run(
                    """
                    local c, out = vim.api.nvim_get_commands({}), {}
                    for _, name in ipairs({ 'UndotreeToggle', 'Git', 'G' }) do
                      local d = c[name]
                      out[#out + 1] = table.concat({ d.definition, d.nargs, tostring(d.bang), tostring(d.range),
                        tostring(d.complete), tostring(d.complete_arg), tostring(d.bar) }, '|')
                    end
                    return out
                    """)
            }
            let before = try await definitions()
            try await editor.watchPluginCommands([.undoHistory, .sourceControl])
            try await editor.input(":UndotreeToggle<CR>")
            _ = try await next(in: editor.notices, "Undo History", opened(.undoHistory))
            _ = try await editor.run("vim.cmd.Git()")
            _ = try await next(in: editor.notices, "Source Control", opened(.sourceControl))
            // With arguments it is still fugitive's.
            let version = try await editor.run("return vim.api.nvim_exec2('Git --version', { output = true }).output")
            #expect(try version.text.contains("git version"))
            try await editor.watchPluginCommands([])
            #expect(try await definitions() == before)
            try await editor.input(":UndotreeToggle<CR>")
            _ = try await nextMatch(in: editor.frames, "undotree") { $0.contains("Press ? for help") }
        }
    }
}
