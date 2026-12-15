import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore

private let pluginRoot = ProcessInfo.processInfo.environment["PICOVIM_PLUGIN_ROOT"]

@Suite(.serialized, .enabled(if: pluginRoot != nil, "Run Scripts/verify-plugins to fetch the pinned test sources"))
struct PinnedPluginTests {
    enum Scenario: String, CaseIterable, Sendable {
        case lazy, telescope, snacks, nvimtree, neotree, oil, whichkey, bufferline, lualine, cmp, blink, gitsigns,
            treesitter, lspconfig, mason, luasnip, autopairs, comment, ibl
    }

    @Test(arguments: Scenario.allCases)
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
                #expect(try await editor.lua("return vim.v.errmsg") == .string(""))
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

    private func exercise(_ scenario: Scenario, in editor: NeovimSession) async throws {
        switch scenario {
        case .telescope, .snacks:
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
        case .nvimtree, .neotree, .oil, .lazy:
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
            try await editor.input(" ")
            _ = try await nextMatch(in: editor.frames, "which-key mapping") { $0.contains("Open fixture") }
            try await editor.input("k")
        case .bufferline:
            #expect(try await editor.state().customTabline)
            #expect(try await editor.lua("return vim.api.nvim_list_uis()[1].ext_tabline") == .bool(false))
            try await editor.input(":BufferLineCycleNext<CR>")
        case .lualine:
            try await editor.input("i")
            _ = try await nextMatch(in: editor.frames, "lualine insert") {
                $0.contains("INSERT") && $0.contains("alpha.lua")
            }
            try await editor.input("<Esc>")
            _ = try await nextMatch(in: editor.frames, "lualine normal") {
                $0.contains("NORMAL") && $0.mode == "normal"
            }
            return
        case .cmp, .blink:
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
            return
        case .gitsigns:
            try await editor.input("gg0iChanged <Esc>")
            _ = try await nextMatch(in: editor.frames, "gitsigns change") {
                $0.rows[0].first?.text == "~" && $0.contains("Changed local")
            }
            #expect(try await editor.lua("return #require('gitsigns').get_hunks()") == .int(1))
            try await editor.input(":Gitsigns reset_hunk<CR>")
            _ = try await nextMatch(in: editor.frames, "gitsigns reset") {
                !$0.contains("Changed local") && $0.contains("local PicoCandidate")
            }
            #expect(try await editor.lua("return vim.fn.getline(1)") == .string("local PicoCandidate = 42"))
            return
        case .lspconfig:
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
            return
        case .luasnip:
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
            return
        case .autopairs:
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
            return
        case .comment:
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
            return
        case .ibl:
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
}
