import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct ColorPreviewTests {
    private actor Colors {
        private(set) var latest: ColorSnapshot?
        init(_ editor: NeovimSession) {
            let notices = editor.notices
            Task { await self.read(notices) }
        }
        private func read(_ notices: AsyncStream<EditorNotice>) async {
            for await notice in notices {
                if case .colors(let snapshot) = notice { latest = snapshot }
            }
        }
        func wait(_ description: String, _ matches: (ColorSnapshot) -> Bool) async throws -> ColorSnapshot {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                if let latest, matches(latest) { return latest }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw NeovimError.timeout("\(description); last \(String(describing: latest))")
        }
    }

    @Test func parsesEveryHexFormAndNamesAndWritesInTheSameStyle() {
        #expect(ColorSwatch.parse("#abc")?.rgb == 0xAABBCC)
        #expect(ColorSwatch.parse("#ff8800")?.rgb == 0xFF8800)
        #expect(ColorSwatch.parse("#11223380")?.alpha == Double(0x80) / 255)
        #expect(ColorSwatch.parse("#abcd")?.alpha == Double(0xDD) / 255)
        #expect(ColorSwatch.parse("RebeccaPurple")?.rgb == 0x663399)
        #expect(ColorSwatch.parse("#ggg") == nil && ColorSwatch.parse("#12345") == nil)
        func swatch(_ text: String) -> ColorSwatch {
            ColorSwatch(window: 1000, buffer: 1, line: 1, byteColumn: 0, text: text, row: 0, column: 0, width: 1)
        }
        #expect(swatch("#abc").replacement(rgb: 0x123456, alpha: 1) == "#123456")
        #expect(swatch("#ABCDEF").replacement(rgb: 0x123456, alpha: 1) == "#123456".uppercased())
        #expect(swatch("#11223344").replacement(rgb: 0x123456, alpha: 0.5) == "#12345680")
        #expect(swatch("red").replacement(rgb: 0x00FF00, alpha: 1) == "#00ff00")
    }

    @Test func findsColoursWithTheirScreenPlaces() async throws {
        try await withEditor { editor in
            let colors = Colors(editor)
            let script = """
                vim.api.nvim_buf_set_lines(0, 0, -1, false, {
                  'local a = "#ff8800" -- red is not a colour here',
                  '  b = "#abc", c = "#11223344", d = "#ggg", e = "#12345", f = "x#abcdefg"',
                })
                """
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(script), .array([])])
            try await editor.watchColors(enabled: true)
            let shown = try await colors.wait("hex") { $0.swatches.count == 3 }
            #expect(shown.swatches.map(\.text) == ["#ff8800", "#abc", "#11223344"])
            let first = shown.swatches[0]
            let place: [Int] = [first.line, first.byteColumn, first.row, first.column, first.width]
            #expect(place == [1, 11, 0, 11, 7])
            #expect([shown.swatches[1].row, shown.swatches[1].column, shown.swatches[1].width] == [1, 7, 4] as [Int])

            // CSS files also get colour names, but not inside other words.
            _ = try await editor.rpc.call(
                "nvim_exec_lua",
                [
                    .string(
                        "vim.bo.filetype = 'css' vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'a { color: Red; border: reddish; --red-x: 1 }' })"
                    ), .array([]),
                ])
            let css = try await colors.wait("css") { $0.swatches.map(\.text) == ["Red"] }
            #expect(css.swatches[0].rgb == 0xFF0000 && css.swatches[0].column == 11)

            try await editor.watchColors(enabled: false)
            _ = try await colors.wait("cleared") { $0.swatches.isEmpty }
        }
    }

    @Test func pickingWritesBackAsOneUndoStep() async throws {
        try await withEditor { editor in
            _ = try await editor.rpc.call(
                "nvim_exec_lua",
                [.string("vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'x = \"#abc\"' })"), .array([])])
            let buffer = try await editor.lua("return vim.api.nvim_get_current_buf()")
            guard case .int(let handle) = buffer else { throw NeovimError.timeout("no buffer") }
            #expect(
                try await editor.replaceColor(
                    buffer: handle, line: 1, byteColumn: 5, expected: "#abc", replacement: "#112233", join: false))
            #expect(
                try await editor.replaceColor(
                    buffer: handle, line: 1, byteColumn: 5, expected: "#112233", replacement: "#445566", join: true))
            // Text that has changed under the picker is left alone.
            #expect(
                try await !editor.replaceColor(
                    buffer: handle, line: 1, byteColumn: 5, expected: "#112233", replacement: "#000000", join: true))
            var line: Value = try await editor.lua("return vim.api.nvim_get_current_line()")
            #expect(line == Value.string("x = \"#445566\""))
            _ = try await editor.lua("vim.cmd('undo')")
            line = try await editor.lua("return vim.api.nvim_get_current_line()")
            #expect(line == Value.string("x = \"#abc\""))
        }
    }

    @Test func colorizerKeepsTheJob() async throws {
        try await withEditor(config: "package.loaded['colorizer'] = {}") { editor in
            let colors = Colors(editor)
            _ = try await editor.rpc.call(
                "nvim_exec_lua", [.string("vim.api.nvim_buf_set_lines(0, 0, -1, false, { '#ff0000' })"), .array([])])
            try await editor.watchColors(enabled: true)
            try await Task.sleep(for: .milliseconds(200))
            #expect(try await colors.wait("empty") { _ in true }.swatches.isEmpty)
        }
    }
}
