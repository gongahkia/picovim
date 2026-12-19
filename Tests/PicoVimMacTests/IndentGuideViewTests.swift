import AppKit
import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

@MainActor
struct IndentGuideViewTests {
    private func brightness(_ bitmap: NSBitmapImageRep, _ point: CGPoint, scale: CGFloat) -> CGFloat {
        let color = bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB)
        return (color?.redComponent ?? 0) + (color?.greenComponent ?? 0) + (color?.blueComponent ?? 0)
    }

    @Test func guidesDrawOnBlankCellsOnlyAndNeverUnderFloats() async throws {
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 60, height: 20)
        do {
            let notices = editor.notices
            let script = """
                vim.bo.shiftwidth = 4
                vim.bo.expandtab = true
                local lines = { 'outer {' }
                for i = 1, 12 do lines[#lines + 1] = '        deep ' .. i end
                lines[#lines + 1] = '}'
                vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
                vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false,
                  { relative = 'editor', row = 8, col = 2, width = 20, height = 3 })
                """
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(script), .array([])])
            try await editor.watchIndentGuides(enabled: true)
            var guides: IndentGuides?
            for await notice in notices {
                if case .indent(let value) = notice, value.rows.count >= 12, !value.covers.isEmpty {
                    guides = value
                    break
                }
            }
            let shown = try #require(guides)
            let frame = try await nextMatch(in: editor.frames, "text and float") {
                $0.rows[1].map(\.text).joined().contains("deep 1")
            }
            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 700, height: 460)
            view.display(try #require(Screen(frame) as Screen?))
            func render() throws -> NSBitmapImageRep {
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                return bitmap
            }
            let plain = try render()
            view.showIndentGuides(shown)
            let drawn = try render()
            if let path = ProcessInfo.processInfo.environment["PICOVIM_INDENT_PNG"] {
                try drawn.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            let scale = CGFloat(plain.pixelsWide) / view.bounds.width
            func guidePoint(row: Int, column: Int) -> CGPoint {
                let cell = view.cellsRect(row: row, column: column, width: 1)
                return CGPoint(x: cell.minX + 0.25, y: cell.midY)
            }
            // Row 2, column 4: a blank indent cell with a guide.
            #expect(
                brightness(drawn, guidePoint(row: 2, column: 4), scale: scale)
                    > brightness(plain, guidePoint(row: 2, column: 4), scale: scale) + 0.05)
            // Row 9, column 4 lies under the float: nothing drawn there.
            #expect(
                brightness(drawn, guidePoint(row: 9, column: 4), scale: scale)
                    == brightness(plain, guidePoint(row: 9, column: 4), scale: scale))
            view.showIndentGuides(IndentGuides())
            #expect(try render().tiffRepresentation == plain.tiffRepresentation)
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }
}
