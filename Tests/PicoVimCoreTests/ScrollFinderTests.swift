import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct ScrollFinderTests {
    @Test func findsWhatNeovimReportsAndNothingInAnEdit() async throws {
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 80, height: 24)
        do {
            let script = """
                local lines = {} for i = 1, 200 do lines[i] = 'item' .. i .. ' text' end
                vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
                vim.o.scrolloff = 0 vim.o.number = true vim.o.relativenumber = true vim.o.cursorline = true
                vim.cmd('normal! 60Gzt5j')
                """
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(script), .array([])])
            func top(_ line: Int) -> @Sendable (Frame) -> Bool {
                { $0.rows[0].map(\.text).joined().contains("item\(line) ") }
            }
            let area = ScrollFinder.Area(top: 0, bottom: 24, left: 0, right: 80)
            var frame = try await nextMatch(in: editor.frames, "text", matching: top(60))
            for (keys, line) in [("<C-e>", 61), ("4<C-e>", 65), ("3<C-y>", 62)] {
                let old = frame
                try await editor.input(keys)
                frame = try await nextMatch(in: editor.frames, keys, matching: top(line))
                let reported = try #require(frame.scrolls.last { $0.sequence > old.sequence })
                let found = try #require(ScrollFinder.scroll(from: old, to: frame, in: area))
                #expect(found.rows == reported.rows && found.top == reported.top && found.bottom == reported.bottom)
            }
            // Moving changes every relative number but scrolls nothing.
            let still = frame
            try await editor.input("2j")
            frame = try await nextMatch(in: editor.frames, "moved") { $0.cursor?.row != still.cursor?.row }
            #expect(ScrollFinder.scroll(from: still, to: frame, in: area) == nil)
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }
}
