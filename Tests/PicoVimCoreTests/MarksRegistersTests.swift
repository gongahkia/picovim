import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct MarksRegistersTests {
    @Test func marksAndRegistersAreListedAndActedOnThroughNeovim() async throws {
        try await withEditor { editor in
            _ = try await editor.lua(
                """
                vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'one', 'two words', 'three' })
                vim.cmd('normal! 2Gma3GmbggmA')
                vim.fn.setreg('x', 'hello')
                vim.fn.setreg('y', { 'whole line' }, 'V')
                """)
            let found = try await editor.marksAndRegisters()
            let a = try #require(found.marks.first { $0.name == "a" })
            #expect(a.local && a.line == 2 && a.text == "two words")
            let global = try #require(found.marks.first { $0.name == "A" })
            #expect(!global.local && global.line == 1)
            #expect(found.registers.contains(.init(name: "x", type: "v", lines: ["hello"])))
            #expect(found.registers.contains(.init(name: "y", type: "V", lines: ["whole line"])))
            #expect(!found.registers.contains { $0.name == "z" })

            #expect(try await editor.jump(toMark: "a") == "")
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)[1]") == .int(2))
            #expect(try await editor.put(register: "y") == "")
            #expect(try await editor.lua("return vim.fn.getline(3)") == .string("whole line"))
            #expect(try await editor.delete(mark: "b") == "")
            #expect(try await editor.marksAndRegisters().marks.contains { $0.name == "b" } == false)
            #expect(try await editor.jump(toMark: "q").contains("E20"))
        }
    }

    @Test func changesAreListedAndGCommandsCarryOn() async throws {
        try await withEditor { editor in
            _ = try await editor.lua(
                """
                vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.split(('x'):rep(300, '\\n'), '\\n'))
                """)
            // One call each, as edits in one undo step are one change.
            for line in [10, 100, 200] { _ = try await editor.lua("vim.cmd('normal! \(line)GA\(line)')") }
            let changes = try await editor.marksAndRegisters().changes
            #expect(changes.prefix(3).map(\.line) == [200, 100, 10])
            #expect(changes.first?.text == "x200")
            for change in changes.prefix(3) + changes.prefix(1) {
                #expect(try await editor.jump(toChange: change.index) == "")
                #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)[1]") == .int(change.line))
            }
            _ = try await editor.lua("vim.cmd('normal! g;')")
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)[1]") == .int(100))
            #expect(try await !editor.jump(toChange: 99).isEmpty)
        }
    }

    @Test func helpTopicsOpen() async throws {
        try await withEditor { editor in
            let topics = try await editor.helpTopics()
            #expect(topics.count > 5000 && topics.contains(HelpTopic(tag: "quickfix", file: "quickfix.txt")))
            #expect(try await editor.help("quickfix", beside: true) == "")
            #expect(
                try await editor.lua("return vim.fn.expand('%:t') .. vim.fn.winnr('$')") == .string("quickfix.txt2"))
            #expect(try await editor.help("no-such-topic-here", beside: false).contains("E149"))
        }
    }
}
