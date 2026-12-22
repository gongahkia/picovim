import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore
@testable import PicoVimPresentation

/// ext_multigrid composed by PicoVim must show exactly what Neovim's own
/// composition (ext_linegrid alone) shows, cell for cell.
/// Keeps the newest frame of a session and when it came.
actor FrameWatcher {
    private var frame: Frame?
    private var time = Date()
    private var reader: Task<Void, Never>?

    init(_ editor: NeovimSession) {
        let frames = editor.frames
        reader = nil
        Task { await self.start(frames) }
    }

    private func start(_ frames: AsyncThrowingStream<Frame, Error>) {
        reader = Task {
            do {
                for try await frame in frames { self.received(frame) }
            } catch {}
        }
    }

    private func received(_ next: Frame) {
        frame = next
        time = Date()
    }

    func latest() -> (frame: Frame, age: TimeInterval)? {
        frame.map { ($0, Date().timeIntervalSince(time)) }
    }
}

struct MultigridTests {
    /// One cell as drawn: its text and its resolved colours and attributes,
    /// since the two Neovims may number highlights differently.
    private struct Look: Equatable, CustomStringConvertible {
        let text: String
        let foreground: Int?
        let background: Int?
        let traits: Set<String>
        var description: String { text }
    }

    private func looks(_ frame: Frame) -> [[Look]] {
        frame.rows.map { row in
            row.map { cell in
                let highlight = frame.highlights[cell.highlight]
                return Look(
                    text: cell.text, foreground: highlight?.foreground, background: highlight?.background,
                    traits: highlight?.traits ?? [])
            }
        }
    }

    /// The newest frame once Neovim has gone quiet for a moment.
    private func settled(_ watcher: FrameWatcher) async throws -> Frame {
        try await Task.sleep(for: .milliseconds(150))
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let (frame, age) = await watcher.latest(), age > 0.25 { return frame }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try #require(await watcher.latest()?.frame)
    }

    @Test func seeThroughFloatsMixInTheChosenBackground() async throws {
        // transparent.nvim: Normal has no background, so Neovim reports black.
        let config = "vim.o.background = 'dark'; vim.api.nvim_set_hl(0, 'Normal', { fg = '#d8dee9' })"
        try await withProfile(config: config) { profile in
            let editor = try await profile.launch(width: 40, height: 10, multigrid: true)
            defer { Task { try? await editor.discardFixture() } }
            _ = try await editor.lua(
                """
                vim.api.nvim_set_hl(0, 'NormalFloat', { bg = '#404040' })
                vim.api.nvim_buf_set_lines(0, 0, -1, false, { '', '', '', '', '', 'coloured text' })
                vim.api.nvim_set_hl(0, 'Coloured', { fg = '#ff8800' })
                vim.fn.matchadd('Coloured', 'coloured text')
                vim.cmd.redraw()
                local window = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false,
                  { relative = 'editor', row = 2, col = 4, width = 10, height = 2, style = 'minimal' })
                vim.wo[window].winblend = 50
                """)
            let frame = try await nextMatch(in: editor.frames, "blended float") { !$0.underlays.isEmpty }
            let id = frame.rows[2][5].highlight
            #expect(Palette(frame)[id].background == 0x202020, "half of black, as Neovim reports")
            #expect(Palette(frame, background: 0x808080)[id].background == 0x606060)
            // Over text whose colour Neovim defined long ago, only PicoVim's
            // own blend is new. Cached palettes must still learn of it.
            _ = try await editor.lua(
                """
                for _, window in ipairs(vim.api.nvim_list_wins()) do
                  if vim.api.nvim_win_get_config(window).relative ~= '' then
                    vim.api.nvim_win_set_config(window, { relative = 'editor', row = 5, col = 0 })
                  end
                end
                """)
            let moved = try await nextMatch(in: editor.frames, "moved float") { $0.underlays.first?.row == 5 }
            #expect(moved.rows[5][0].highlight != id)
            #expect(moved.highlightRevision > frame.highlightRevision)
        }
    }

    @Test func composedGridsMatchNeovimsOwnComposition() async throws {
        let config = """
            vim.o.shortmess = vim.o.shortmess .. 'I'
            vim.o.wildoptions = 'pum'
            """
        try await withProfile(config: config) { linegridProfile in
            try await withProfile(config: config) { multigridProfile in
                let single = try await linegridProfile.launch(width: 70, height: 22)
                let multi = try await multigridProfile.launch(width: 70, height: 22, multigrid: true)
                let singleFrames = FrameWatcher(single)
                let multiFrames = FrameWatcher(multi)
                defer {
                    Task {
                        try? await single.discardFixture()
                        try? await multi.discardFixture()
                    }
                }
                let steps: [(String, String)] = [
                    ("text", "ione\\ntwo\\nthree two\\nfour<Esc>gg"),
                    ("splits", ":vsplit<CR>:split<CR><C-w>l"),
                    (
                        "float",
                        ":lua vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, {relative='editor', row=4, col=8, width=20, height=3, border='rounded'})<CR>"
                    ),
                    (
                        "blended",
                        ":lua vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, {relative='editor', row=1, col=2, width=12, height=4}) vim.wo[vim.fn.win_getid(vim.fn.winnr('$'))].winblend = 40<CR>"
                    ),
                    ("message", ":echo \"a\\nb\\nc\"<CR>"),
                    ("dismiss", "<CR>"),
                    ("completion", "Got<C-n>"),
                    ("leave", "<Esc>"),
                    ("wildmenu", ":set <Tab>"),
                    ("command", "<Esc>:only<CR>"),
                    ("help", ":help multigrid<CR>"),
                ]
                for (label, keys) in steps {
                    try await single.input(keys)
                    try await multi.input(keys)
                    let expected = try await settled(singleFrames)
                    let actual = try await settled(multiFrames)
                    #expect(!actual.layers.isEmpty, "\(label): no grids")
                    let want = looks(expected)
                    let got = looks(actual)
                    let differing = want.indices.filter { want[$0] != (got.indices.contains($0) ? got[$0] : []) }
                    #expect(
                        differing.isEmpty,
                        "\(label): rows \(differing) differ\nwant: \(differing.first.map { want[$0].map(\.text).joined() } ?? "")\ngot:  \(differing.first.flatMap { got.indices.contains($0) ? got[$0].map(\.text).joined() : nil } ?? "")"
                    )
                    #expect(expected.cursor == actual.cursor, "\(label): cursor")
                }
            }
        }
    }

    @Test func layersCarryEachWindowsViewport() async throws {
        try await withProfile { profile in
            let editor = try await profile.launch(width: 60, height: 20, multigrid: true)
            let watcher = FrameWatcher(editor)
            defer { Task { try? await editor.discardFixture() } }
            _ = try await editor.lua(
                """
                vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.tbl_map(tostring, vim.fn.range(1, 200)))
                vim.cmd('vsplit')
                vim.wo.winbar = 'bar'
                vim.cmd('normal! 120Gzt')
                """)
            let frame = try await settled(watcher)
            let current = try await editor.lua("return vim.api.nvim_get_current_win()").number
            let layer = try #require(frame.layers.first { $0.window == current })
            let viewport = try #require(layer.viewport)
            #expect(try await editor.lua("return vim.fn.line('w0')") == .int(viewport.top))
            let bottom = try await editor.lua("return vim.fn.line('w$')")
            #expect(bottom == .int(viewport.bottom), "\(bottom) \(viewport)")
            #expect(viewport.cursor == 120 && viewport.lines == 200)
            #expect(layer.marginTop == 1 && layer.split)
            let other = try #require(frame.layers.first { $0.split && $0.window != current })
            #expect(other.viewport?.top == 1 && other.marginTop == 0)
        }
    }

    @Test func mouseInputGoesToTheGridUnderIt() async throws {
        try await withProfile { profile in
            let editor = try await profile.launch(width: 60, height: 20, multigrid: true)
            let watcher = FrameWatcher(editor)
            defer { Task { try? await editor.discardFixture() } }
            _ = try await editor.lua(
                """
                vim.o.mouse = 'a'
                vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.tbl_map(tostring, vim.fn.range(1, 40)))
                vim.cmd('vsplit')
                """)
            let frame = try await settled(watcher)
            // The right window starts after the left one and its separator.
            let right = try #require(frame.layers.first { $0.column > 0 && $0.row == 0 })
            var pressed: Int?
            for action in [MouseInput.Action.press(.left), .release(.left)] {
                let input = MouseInput(action: action, modifiers: "", row: 5, column: right.column + 1)
                try await editor.mouse(input.routed(in: frame, pressed: &pressed))
            }
            _ = try await settled(watcher)
            #expect(try await editor.lua("return vim.fn.win_screenpos(0)[2] - 1") == .int(right.column))
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)[1]") == .int(6))
        }
    }
}
