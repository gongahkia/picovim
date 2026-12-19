import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore
@testable import PicoVimPresentation

struct MarkdownTests {
    @Test func blocksKeepTheirKindTextAndSourceLine() {
        let source = """
            ---
            title: front matter
            ---
            # Title ##
            Some *text*
            continues here.  
            Hard break.

            Setext
            ------

            - one
              continued
            - [x] done
              1. nested
            * [ ] open

            > quoted
            lazily

            > second paragraph
            >
            > after a break

            ```swift extra
            let a = 1

            ```
                indented code
            ***
            | Name | Size |
            | :--- | ---: |
            | a \\| b | 1 |
            | c |
            #hashtag is text
            """
        let blocks = MarkdownDocument(source).blocks
        func at(_ index: Int) -> MarkdownDocument.Block { blocks[index] }
        #expect(at(0) == .init(kind: .heading(level: 1), text: "Title", line: 4))
        #expect(at(1) == .init(kind: .paragraph, text: "Some *text* continues here.\nHard break.", line: 5))
        #expect(at(2) == .init(kind: .heading(level: 2), text: "Setext", line: 9))
        #expect(at(3) == .init(kind: .item(depth: 0, number: nil, checked: nil), text: "one continued", line: 12))
        #expect(at(4) == .init(kind: .item(depth: 0, number: nil, checked: true), text: "done", line: 14))
        #expect(at(5) == .init(kind: .item(depth: 1, number: 1, checked: nil), text: "nested", line: 15))
        #expect(at(6) == .init(kind: .item(depth: 0, number: nil, checked: false), text: "open", line: 16))
        #expect(at(7) == .init(kind: .quote, text: "quoted lazily", line: 18))
        #expect(at(8) == .init(kind: .quote, text: "second paragraph\n\nafter a break", line: 21))
        #expect(at(9) == .init(kind: .code(language: "swift"), text: "let a = 1\n", line: 25))
        #expect(at(10) == .init(kind: .code(language: ""), text: "indented code", line: 29))
        #expect(at(11).kind == .rule)
        #expect(
            at(12).kind
                == .table(header: ["Name", "Size"], alignments: [.left, .right], rows: [["a | b", "1"], ["c", ""]]))
        #expect(at(13) == .init(kind: .paragraph, text: "#hashtag is text", line: 35))
        #expect(blocks.count == 14)
    }

    @Test func anUnclosedFenceRunsToTheEndAndTheViewFindsItsBlock() {
        let document = MarkdownDocument("intro\n\n```\ncode\nmore")
        #expect(document.blocks.map(\.line) == [1, 3])
        #expect(document.blocks[1].text == "code\nmore")
        #expect(document.block(at: 1) == 0 && document.block(at: 2) == 0 && document.block(at: 4) == 1)
        #expect(MarkdownDocument("").blocks.isEmpty && MarkdownDocument("").block(at: 3) == nil)
        #expect(MarkdownDocument("---\n").blocks.map(\.kind) == [.rule])
    }

    @Test func theObserverSendsMarkdownTextOnlyWhenItChanges() async throws {
        try await withEditor { editor in
            var notices = editor.notices.makeAsyncIterator()
            let channel = editor.capabilities.channel
            // Waits for a matching snapshot; an end marker sent after 5 s
            // stops the wait instead of hanging the run.
            func next(_ label: String, until done: (MarkdownSnapshot) -> Bool) async -> MarkdownSnapshot? {
                let marker = Task {
                    try await Task.sleep(for: .seconds(5))
                    _ = try await editor.lua("vim.rpcnotify(\(channel), 'picovim_markdown', { buffer = -1 })")
                }
                defer { marker.cancel() }
                while let notice = await notices.next() {
                    guard case .markdown(let snapshot) = notice else { continue }
                    if snapshot.buffer == -1 { break }
                    if done(snapshot) { return snapshot }
                }
                Issue.record("no matching markdown snapshot: \(label)")
                return nil
            }
            _ = try await editor.lua(
                """
                vim.bo.filetype = 'markdown'
                vim.api.nvim_buf_set_lines(0, 0, -1, false, { '# Hello', '', 'world' })
                """)
            try await editor.watchMarkdown(enabled: true)
            guard let first = await next("first", until: { $0.text != nil }) else { return }
            #expect(first.text == "# Hello\n\nworld" && !first.truncated && first.top == 1)

            // A cursor move sends no text; an edit sends it again.
            _ = try await editor.lua("vim.api.nvim_win_set_cursor(0, {3, 0}) vim.cmd('doautocmd CursorMoved')")
            guard let moved = await next("cursor", until: { $0.cursor == 3 }) else { return }
            #expect(moved.text == nil && moved.buffer == first.buffer)
            _ = try await editor.lua(
                "vim.api.nvim_buf_set_lines(0, 2, 3, false, { 'there' }) vim.cmd('doautocmd TextChanged')")
            guard let edited = await next("edit", until: { $0.text != nil }) else { return }
            #expect(edited.text == "# Hello\n\nthere" && edited.tick > first.tick)

            // Another file type sends nothing, and the preview keeps this text,
            // so coming back sends only the view.
            _ = try await editor.lua(
                """
                vim.cmd('enew') vim.bo.filetype = 'lua'
                vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'print(1)' })
                vim.cmd('doautocmd TextChanged')
                vim.cmd('buffer \(first.buffer)')
                """)
            guard let back = await next("back", until: { $0.buffer == first.buffer }) else { return }
            #expect(back.text == nil)
            // A different Markdown file sends its own text, and the first again after it.
            _ = try await editor.lua(
                """
                vim.cmd('enew') vim.bo.filetype = 'markdown'
                vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'other' })
                """)
            guard let other = await next("other", until: { $0.text == "other" }) else { return }
            #expect(other.buffer != first.buffer)
            _ = try await editor.lua("vim.cmd('buffer \(first.buffer)')")
            guard let again = await next("again", until: { $0.buffer == first.buffer }) else { return }
            #expect(again.text == "# Hello\n\nthere")

            #expect(!again.html)
            // HTML buffers are previewed too, marked as HTML.
            _ = try await editor.lua(
                """
                vim.cmd('enew') vim.bo.filetype = 'html'
                vim.api.nvim_buf_set_lines(0, 0, -1, false, { '<h1>Hi</h1>' })
                """)
            guard let page = await next("html", until: { $0.text == "<h1>Hi</h1>" }) else { return }
            #expect(page.html)

            try await editor.watchMarkdown(enabled: false)
            #expect(
                try await editor.lua(
                    "return #vim.api.nvim_get_autocmds({ group = vim.api.nvim_create_augroup("
                        + "'PicoVimMarkdown\(channel)', { clear = false }) })") == .int(0))
        }
    }
}
