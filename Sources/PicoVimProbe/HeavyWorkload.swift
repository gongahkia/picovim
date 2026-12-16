import Foundation
import IsolatedNeovim
import PicoVimCore

/// A plugin-heavy profile built from pinned plugin checkouts: a statusline,
/// buffer tabs, git signs, completion with snippets, indent guides, noice
/// with nvim-notify, which-key, a colour scheme and a few editing plugins,
/// set up as a typical configuration does at startup. The same workload
/// runs with no configuration first, so the difference is the plugins.
private let heavySetup = #"""
    local function load(name)
      local directory = root .. '/' .. name
      if vim.fn.isdirectory(directory) == 0 then error('missing pinned plugin: ' .. name) end
      vim.opt.rtp:prepend(directory)
      if vim.fn.isdirectory(directory .. '/after') == 1 then vim.opt.rtp:append(directory .. '/after') end
    end
    for _, name in ipairs({
      'plenary.nvim', 'nui.nvim', 'nvim-web-devicons', 'catppuccin', 'lualine.nvim', 'bufferline.nvim',
      'gitsigns.nvim', 'nvim-cmp', 'cmp-buffer', 'LuaSnip', 'cmp_luasnip', 'indent-blankline.nvim',
      'nvim-notify', 'noice.nvim', 'which-key.nvim', 'Comment.nvim', 'nvim-autopairs', 'todo-comments.nvim',
      'flash.nvim', 'telescope.nvim', 'fidget.nvim',
    }) do load(name) end
    vim.g.mapleader = ' '
    vim.o.termguicolors = true
    vim.o.swapfile = false
    vim.o.number = true
    vim.o.relativenumber = true
    vim.o.cursorline = true
    vim.o.signcolumn = 'yes'
    vim.o.timeoutlen = 300
    vim.cmd.colorscheme('catppuccin')
    require('lualine').setup({})
    require('bufferline').setup({})
    require('gitsigns').setup({})
    require('ibl').setup({})
    require('notify').setup({ stages = 'static' })
    require('noice').setup({})
    require('which-key').setup({})
    require('Comment').setup({})
    require('nvim-autopairs').setup({})
    require('todo-comments').setup({})
    require('flash').setup({})
    require('telescope').setup({})
    local cmp = require('cmp')
    cmp.setup({
      snippet = { expand = function(args) require('luasnip').lsp_expand(args.body) end },
      sources = { { name = 'buffer' }, { name = 'luasnip' } },
      mapping = cmp.mapping.preset.insert({}),
    })
    vim.keymap.set('n', '<leader>ff', function() require('telescope.builtin').find_files() end)
    """#

private struct HeavySample: Encodable {
    let profile: String
    let firstFlushMS: Double
    let cursorMedianMS: Double
    let cursorP95MS: Double
    let typingMedianMS: Double
    let typingP95MS: Double
    let neovimKiB: Int
}

private func percentile(_ values: [Double], _ fraction: Double) -> Double {
    let sorted = values.sorted()
    return sorted[min(sorted.count - 1, Int(Double(sorted.count) * fraction))]
}

func measureHeavy(pluginRoot: String, runs: Int) async throws {
    func lua(_ text: String) -> String { "'" + text.utf8.map { String(format: "\\%03d", $0) }.joined() + "'" }
    let file = (1...400).map { "local value_\($0) = \"line \($0) of a typical Lua module\" -- TODO: \($0)" }
        .joined(separator: "\n")
    for (name, config) in [("bare", ""), ("heavy", "local root = \(lua(pluginRoot))\n" + heavySetup)] {
        for _ in 0..<runs {
            try await withProfile(config: config) { profile in
                try (file + "\n").write(
                    to: profile.root.appendingPathComponent("module.lua"), atomically: true, encoding: .utf8)
                let start = ContinuousClock.now
                let editor = try await profile.launch()
                do {
                    _ = try await nextMatch(in: editor.frames, "first flush")
                    let first = milliseconds(start, .now)
                    try await editor.input(":edit module.lua<CR>")
                    _ = try await nextMatch(in: editor.frames, "module open") { frame in
                        frame.rows.contains { $0.map(\.text).joined().contains("local value_1 ") }
                    }
                    try await Task.sleep(for: .milliseconds(500))
                    let errors = try await editor.evaluate(lua: "vim.v.errmsg")
                    if !errors.isEmpty { throw NeovimError.transport("\(name) profile: \(errors)") }
                    if name == "heavy" {
                        let loaded = try await editor.evaluate(
                            lua: "#vim.tbl_filter(function(m) return package.loaded[m] ~= nil end, "
                                + "{ 'lualine', 'bufferline', 'gitsigns', 'cmp', 'ibl', 'noice', 'notify', "
                                + "'which-key', 'telescope', 'flash' })")
                        if loaded != "10" { throw NeovimError.transport("only \(loaded) of 10 plugins loaded") }
                    }
                    var frames = editor.frames.makeAsyncIterator()
                    func cursorLine(_ frame: Frame) -> String {
                        guard let row = frame.cursor?.row, frame.rows.indices.contains(row) else { return "" }
                        return frame.rows[row].map(\.text).joined()
                    }
                    // Waits for the frame showing `text` on the cursor's row, so a
                    // stale frame left in the stream never counts as the answer.
                    func waitFor(_ text: String) async throws {
                        while true {
                            guard let frame = try await frames.next() else { throw NeovimError.closed }
                            if cursorLine(frame).contains(text) { return }
                        }
                    }
                    // Cursor moves down 100 lines and back, through scrolling.
                    var cursor: [Double] = []
                    var line = 1
                    for step in 0..<200 {
                        let down = step < 100
                        line += down ? 1 : -1
                        let sent = ContinuousClock.now
                        try await editor.input(down ? "j" : "k")
                        try await waitFor("local value_\(line) =")
                        cursor.append(milliseconds(sent, .now))
                    }
                    // Typing in Insert mode with completion and autopairs active.
                    try await editor.input("Go")
                    try await Task.sleep(for: .milliseconds(300))
                    var typing: [Double] = []
                    var typed = ""
                    for character in "local typed_value = value_12 + value_13" {
                        typed.append(character)
                        let sent = ContinuousClock.now
                        try await editor.input(character == " " ? "<Space>" : String(character))
                        try await waitFor(typed)
                        typing.append(milliseconds(sent, .now))
                    }
                    try await editor.input("<Esc>")
                    let pid = try await editor.evaluate(lua: "vim.fn.getpid()")
                    var kib = 0
                    if let id = Int(pid) {
                        let ps = Process()
                        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
                        ps.arguments = ["-o", "rss=", "-p", "\(id)"]
                        let pipe = Pipe()
                        ps.standardOutput = pipe
                        try ps.run()
                        ps.waitUntilExit()
                        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                        kib = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                    }
                    let sample = HeavySample(
                        profile: name, firstFlushMS: first, cursorMedianMS: percentile(cursor, 0.5),
                        cursorP95MS: percentile(cursor, 0.95), typingMedianMS: percentile(typing, 0.5),
                        typingP95MS: percentile(typing, 0.95), neovimKiB: kib)
                    FileHandle.standardOutput.write(try JSONEncoder().encode(sample) + Data([10]))
                    try await editor.input(":set nomodified<CR>")
                } catch {
                    try? await editor.discardFixture()
                    throw error
                }
                try await editor.discardFixture()
            }
        }
    }
}
