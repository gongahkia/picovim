import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

/// `vim.ui.input` as a native field: the request carries the word under the
/// cursor when the default is that word, so a rename field can sit over it.
struct PromptTests {
    private func nextInput(_ iterator: inout AsyncStream<EditorNotice>.Iterator) async -> InputRequest? {
        while let notice = await iterator.next() {
            if case .input(let request) = notice { return request }
        }
        return nil
    }

    @Test func anInputForTheWordUnderTheCursorCarriesItsPlace() async throws {
        try await withEditor { editor in
            try await editor.watchPrompts(enabled: true)
            var notices = editor.notices.makeAsyncIterator()
            _ = try await editor.lua(
                """
                vim.api.nvim_buf_set_lines(0, 0, -1, false, {'\tlocal value = other_value + value'})
                vim.bo.modified = false
                vim.api.nvim_win_set_cursor(0, {1, 32})
                vim.ui.input({prompt='New Name: ', default=vim.fn.expand('<cword>')}, function(text) vim.g.answer = text end)
                """)
            // The last `value` (not the one inside other_value), cursor on its fourth letter.
            var request = try #require(await nextInput(&notices))
            #expect(request.prompt == "New Name: " && request.text == "value")
            // A tab (8 cells) and 28 more characters precede it, on the first screen row.
            #expect(request.word?.row == 0 && request.word?.column == 36 && request.word?.width == 5)
            try await editor.answerInput(request.id, text: "renamed")
            #expect(
                try await editor.lua("return vim.wait(2000, function() return vim.g.answer == 'renamed' end, 10)")
                    == .bool(true))

            // A default that is not under the cursor has no place.
            _ = try await editor.lua(
                "vim.ui.input({prompt='Path: ', default='elsewhere'}, function(text) vim.g.answer = text or 'none' end)"
            )
            request = try #require(await nextInput(&notices))
            #expect(request.text == "elsewhere" && request.word == nil)
            try await editor.answerInput(request.id, text: nil)
            #expect(
                try await editor.lua("return vim.wait(2000, function() return vim.g.answer == 'none' end, 10)")
                    == .bool(true))
        }
    }
}
