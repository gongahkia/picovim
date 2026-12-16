import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct ScrollbarTests {
    @Test func theThumbAndDragTargetFollowTheViewport() {
        let window = ScrollWindow(
            window: 1000, row: 0, column: 0, width: 80, height: 20, top: 101, bottom: 120, cursor: 110, lines: 1000)
        #expect(window.visible == 0.1...0.12)
        // Centred on the fraction, clamped at both ends so the window stays full.
        #expect(window.topLine(at: 0.5) == 490)
        #expect(window.topLine(at: 0) == 1)
        #expect(window.topLine(at: 1) == 981)
        let short = ScrollWindow(
            window: 1, row: 0, column: 0, width: 80, height: 20, top: 1, bottom: 5, cursor: 1, lines: 5)
        #expect(short.visible == 0...1 && short.topLine(at: 0.9) == 1)
    }

    @Test func markersArriveBinnedAndScrollingGoesThroughNeovim() async throws {
        try await withEditor { editor in
            var notices = editor.notices.makeAsyncIterator()
            // A snapshot from an earlier step can still be in flight, so wait
            // for one that shows the step's effect, nudging Neovim for another.
            func next(_ label: String, until done: (ScrollSnapshot) -> Bool = { _ in true }) async -> ScrollSnapshot? {
                for _ in 0..<10 {
                    var snapshot: ScrollSnapshot?
                    while snapshot == nil, let notice = await notices.next() {
                        if case .scroll(let found) = notice { snapshot = found }
                    }
                    guard let snapshot else { break }
                    if done(snapshot) { return snapshot }
                    _ = try? await editor.lua("vim.cmd('doautocmd CursorMoved')")
                }
                Issue.record("no matching scroll snapshot: \(label)")
                return nil
            }
            _ = try await editor.lua(
                """
                local lines = {}
                for i = 1, 1000 do lines[i] = 'line ' .. i end
                lines[500] = 'a needle here'
                vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
                """)
            try await editor.watchScrollbars(enabled: true)
            guard let first = await next("first"), let window = first.windows.first else { return }
            #expect(first.windows.count == 1 && first.asideFor == "")
            #expect(window.lines == 1000 && window.top == 1 && window.row == 0 && window.column == 0)
            let bins = window.diagnostics.count
            #expect(bins == min(400, window.height * 2) && window.search.count == bins && window.git.count == bins)
            #expect(window.diagnostics.allSatisfy { $0 == 0 })
            func bin(_ line: Int) -> Int { min(bins - 1, (line - 1) * bins / 1000) }

            // Diagnostics keep the most severe per bin.
            _ = try await editor.lua(
                """
                local ns = vim.api.nvim_create_namespace('scroll-test')
                vim.diagnostic.set(ns, 0, {
                  { lnum = 9, col = 0, severity = vim.diagnostic.severity.WARN, message = 'w' },
                  { lnum = 9, col = 1, severity = vim.diagnostic.severity.ERROR, message = 'e' },
                  { lnum = 899, col = 0, severity = vim.diagnostic.severity.HINT, message = 'h' },
                })
                """)
            guard
                let diagnosed = await next("diagnostics", until: { $0.windows.first?.diagnostics.contains(1) == true })?
                    .windows.first
            else { return }
            #expect(diagnosed.diagnostics[bin(10)] == 1 && diagnosed.diagnostics[bin(900)] == 4)
            #expect(diagnosed.diagnostics.filter { $0 != 0 }.count == 2)

            // A highlighted search marks its lines; :nohlsearch clears them.
            _ = try await editor.lua("vim.fn.setreg('/', 'needle') vim.v.hlsearch = 1 vim.cmd('doautocmd CursorMoved')")
            guard
                let searched = await next("search", until: { $0.windows.first?.search.contains(1) == true })?.windows
                    .first
            else { return }
            #expect(searched.search[bin(500)] == 1 && searched.search.filter { $0 != 0 }.count == 1)
            _ = try await editor.lua("vim.v.hlsearch = 0 vim.cmd('doautocmd CursorMoved')")
            guard
                let cleared = await next("nohlsearch", until: { $0.windows.first?.search.contains(1) == false })?
                    .windows.first
            else { return }
            #expect(cleared.search.allSatisfy { $0 == 0 })

            // Gitsigns hunks, read through its API when it is loaded.
            _ = try await editor.lua(
                """
                package.loaded.gitsigns = { get_hunks = function()
                  return { { type = 'add', added = { start = 100, count = 3 } },
                           { type = 'change', added = { start = 700, count = 1 } } }
                end }
                vim.api.nvim_exec_autocmds('User', { pattern = 'GitSignsUpdate', data = { buffer = vim.api.nvim_get_current_buf() } })
                """)
            guard
                let hunks = await next("gitsigns", until: { $0.windows.first?.git.contains(1) == true })?.windows.first
            else { return }
            #expect(hunks.git[bin(100)] == 1 && hunks.git[bin(700)] == 2)

            // Dragging the thumb scrolls through Neovim, and the next snapshot says so.
            try await editor.scroll(window: window.window, toTop: 400)
            _ = try await editor.lua("vim.cmd('doautocmd WinScrolled')")
            guard let scrolled = await next("scroll", until: { $0.windows.first?.top == 400 })?.windows.first else {
                return
            }
            #expect(scrolled.top == 400 && scrolled.bottom >= 400)
            #expect(try await editor.lua("return vim.fn.line('w0')") == .int(400))
            // The cursor came into the new view, past 'scrolloff'.
            let cursor = try await editor.lua("return vim.fn.line('.') - vim.fn.line('w0') - vim.wo.scrolloff").number
            #expect(cursor >= 0)

            // A scrollbar plugin takes over: nothing is drawn.
            _ = try await editor.lua("package.loaded.satellite = {} vim.cmd('doautocmd CursorMoved')")
            guard let aside = await next("aside", until: { !$0.asideFor.isEmpty }) else { return }
            #expect(aside.windows.isEmpty && aside.asideFor == "satellite.nvim")

            try await editor.watchScrollbars(enabled: false)
            guard let stopped = await next("stop", until: { $0.windows.isEmpty && $0.asideFor.isEmpty }) else { return }
            #expect(stopped.windows.isEmpty && stopped.asideFor == "")
            let channel = editor.capabilities.channel
            #expect(
                try await editor.lua(
                    "return #vim.api.nvim_get_autocmds({ group = vim.api.nvim_create_augroup("
                        + "'PicoVimScroll\(channel)', { clear = false }) })") == .int(0))
        }
    }
}
