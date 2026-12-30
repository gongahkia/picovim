import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct TodoTests {
    /// With ripgrep where it is installed, `git grep` and `grep`.
    @Test(arguments: ["rg", "git grep", "grep"])
    func keywordCommentsAreFoundWithTheirSeverityAndMessage(tool: String) async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
            "picovim-todo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try """
        local a = 1 -- TODO: tidy this
        -- FIXME(sam): breaks on empty input
        -- NOTE: kept for the old format
        -- TODOS: not a keyword, nor is todo: in lower case
        """.write(to: root.appendingPathComponent("a.lua"), atomically: true, encoding: .utf8)
        try "XXX: odd\n".write(to: root.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        if tool == "git grep" { try gitInit(root) }
        let found = await TodoSearch.run(
            TodoKeyword.defaults, in: root, ripgrep: tool == "rg" ? Executable.find("rg") : nil)
        let summary = found.todos.map { "\($0.path):\($0.line) \($0.source) \($0.severity) \($0.message)" }.sorted()
        #expect(
            summary == [
                "a.lua:1 TODO info tidy this", "a.lua:2 FIXME error breaks on empty input",
                "a.lua:3 NOTE hint kept for the old format", "b.txt:1 XXX warning odd",
            ])
        #expect(found.todos.allSatisfy { $0.kind == .todo } && !found.truncated)
    }

    @Test func withoutTodoCommentsTheDefaultsApplyAndATodoOpensItsFile() async throws {
        try await withEditor { editor in
            #expect(try await editor.todoKeywords() == TodoKeyword.defaults)
            let file = NSTemporaryDirectory() + "picovim-todo-jump-\(UUID().uuidString).lua"
            defer { try? FileManager.default.removeItem(atPath: file) }
            try "one\ntwo -- TODO: here\n".write(toFile: file, atomically: true, encoding: .utf8)
            let todo = Problem(kind: .todo, buffer: 0, path: file, line: 2, column: 8, message: "here")
            #expect(try await editor.jump(to: todo) == "")
            #expect(try await editor.lua("return vim.api.nvim_buf_get_name(0)").text.hasSuffix(".lua"))
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)") == .array([.int(2), .int(7)]))
        }
    }
}
