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
}
