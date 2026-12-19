import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct IndentGuideTests {
    private actor Guides {
        private(set) var latest: IndentGuides?
        init(_ editor: NeovimSession) {
            let notices = editor.notices
            Task { await self.read(notices) }
        }
        private func read(_ notices: AsyncStream<EditorNotice>) async {
            for await notice in notices {
                if case .indent(let guides) = notice { latest = guides }
            }
        }
        func wait(_ description: String, _ matches: (IndentGuides) -> Bool) async throws -> IndentGuides {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                if let latest, matches(latest) { return latest }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw NeovimError.timeout("\(description); last \(String(describing: latest))")
        }
    }

    private static let setup = """
        vim.bo.shiftwidth = 2
        vim.bo.expandtab = true
        vim.api.nvim_buf_set_lines(0, 0, -1, false, {
          'if a then',
          '  if b then',
          '    call()',
          '',
          '    call()',
          '  end',
          'end',
        })
        """

    @Test func guidesFollowIndentBlankLinesFoldsAndFloats() async throws {
        try await withEditor { editor in
            let guides = Guides(editor)
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(Self.setup), .array([])])
            try await editor.watchIndentGuides(enabled: true)
            var shown = try await guides.wait("guides") { $0.rows.count == 5 }
            #expect(shown.rows[1] == [0])
            #expect(shown.rows[2] == [0, 2])
            // A blank line takes the smaller indent around it.
            #expect(shown.rows[3] == [0, 2])
            #expect(shown.rows[4] == [0, 2])
            #expect(shown.rows[5] == [0])
            #expect(shown.rows[0] == nil && shown.rows[6] == nil)
            #expect(shown.covers.isEmpty)

            // A closed fold shows one line, and no guides for the lines it hides.
            _ = try await editor.rpc.call("nvim_exec_lua", [.string("vim.cmd('3,5fold')"), .array([])])
            shown = try await guides.wait("folded") { $0.rows.count == 2 }
            #expect(shown.rows[1] == [0] && shown.rows[3] == [0])

            // A float's rectangle, border included, comes as a cover.
            let open = """
                vim.cmd('normal! zE')
                vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false,
                  { relative = 'editor', row = 1, col = 1, width = 5, height = 2, border = 'single' })
                """
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(open), .array([])])
            shown = try await guides.wait("float") { !$0.covers.isEmpty }
            #expect(shown.covers == [IndentGuides.Cover(row: 1, column: 1, width: 7, height: 4)])
            #expect(shown.covers[0].contains(row: 2, column: 2) && !shown.covers[0].contains(row: 2, column: 8))

            try await editor.watchIndentGuides(enabled: false)
            _ = try await guides.wait("cleared") { $0.rows.isEmpty && $0.covers.isEmpty }
        }
    }

    @Test func horizontalScrollShiftsGuidesAndDropsThoseOffScreen() async throws {
        try await withEditor { editor in
            let guides = Guides(editor)
            let script = """
                vim.wo.wrap = false
                vim.bo.shiftwidth = 4
                vim.api.nvim_buf_set_lines(0, 0, -1, false, { '        ' .. string.rep('x', 200) })
                vim.fn.winrestview({ col = 40, leftcol = 4 })
                """
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(script), .array([])])
            try await editor.watchIndentGuides(enabled: true)
            let shown = try await guides.wait("scrolled") { $0.rows[0] != nil }
            #expect(shown.rows[0] == [0])
        }
    }

    @Test func indentBlanklineKeepsTheJob() async throws {
        try await withEditor(config: "package.loaded['ibl'] = {}") { editor in
            let guides = Guides(editor)
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(Self.setup), .array([])])
            try await editor.watchIndentGuides(enabled: true)
            try await Task.sleep(for: .milliseconds(200))
            #expect(try await guides.wait("empty") { _ in true }.rows.isEmpty)
        }
    }
}
