import AppKit
import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

@MainActor
struct FloatBlurTests {
    /// Sum of brightness steps between neighbouring pixels along a row band:
    /// high for crisp text, low once blurred.
    private func sharpness(_ bitmap: NSBitmapImageRep, _ rect: CGRect, scale: CGFloat) -> Double {
        var total = 0.0
        let y0 = Int(rect.minY * scale)
        let y1 = Int(rect.maxY * scale)
        for y in stride(from: y0, to: y1, by: 2) {
            var previous: Double?
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let value = Double(color.redComponent + color.greenComponent + color.blueComponent)
                if let previous { total += abs(value - previous) }
                previous = value
            }
        }
        return total
    }

    @Test func seeThroughFloatsBlurWhatIsBeneathOnly() async throws {
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 60, height: 20, multigrid: true)
        do {
            let script = """
                vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.fn['repeat']({string.rep('WM#@ ', 11)}, 18))
                local buffer = vim.api.nvim_create_buf(false, true)
                vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {'FLOAT', '', '', '', ''})
                local window = vim.api.nvim_open_win(buffer, false, {relative='editor', row=3, col=10, width=30, height=6})
                vim.wo[window].winblend = 50
                """
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(script), .array([])])
            let frame = try await nextMatch(in: editor.frames, "blended float") { !$0.underlays.isEmpty }
            let underlay = try #require(frame.underlays.first)
            #expect(underlay.blend == 50 && underlay.width == 30 && underlay.height == 6)
            #expect(underlay.own[0].prefix(5).map(\.text).joined() == "FLOAT")
            #expect(underlay.beneath[1].map(\.text).joined().contains("WM#@"))

            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 700, height: 500)
            view.display(try #require(Screen(frame) as Screen?))
            func render(_ blur: Bool) throws -> NSBitmapImageRep {
                view.floatBlur = blur
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                return bitmap
            }
            let crisp = try render(false)
            let blurred = try render(true)
            let scale = CGFloat(crisp.pixelsWide) / view.bounds.width
            // A blank row of the float, where Neovim shows text beneath.
            let blank = view.cellsRect(row: 5, column: 12, width: 26)
            #expect(sharpness(blurred, blank, scale: scale) < sharpness(crisp, blank, scale: scale) * 0.5)
            // The float's own text stays crisp.
            let own = view.cellsRect(row: 3, column: 10, width: 5)
            #expect(sharpness(blurred, own, scale: scale) > sharpness(crisp, own, scale: scale) * 0.6)
            // Outside the float nothing changes.
            let outside = view.cellsRect(row: 15, column: 2, width: 20)
            #expect(sharpness(blurred, outside, scale: scale) == sharpness(crisp, outside, scale: scale))
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }
}
