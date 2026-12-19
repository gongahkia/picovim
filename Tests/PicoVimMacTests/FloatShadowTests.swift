import AppKit
import Foundation
import IsolatedNeovim
import PicoVimMac
import PicoVimPresentation
import Testing

@testable import PicoVimCore

@MainActor
struct FloatShadowTests {
    private func brightness(_ bitmap: NSBitmapImageRep, _ point: CGPoint, scale: CGFloat) -> CGFloat {
        let color = bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB)
        return (color?.redComponent ?? 0) + (color?.greenComponent ?? 0) + (color?.blueComponent ?? 0)
    }

    @Test func floatsCastAShadowOnlyOutsideThemselves() async throws {
        let profile = try Profile(
            config: "vim.o.shortmess = vim.o.shortmess .. 'I' vim.cmd('highlight Normal guibg=#d0d0d0')")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 60, height: 20, multigrid: true)
        do {
            let open =
                "vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, {relative='editor', row=4, col=10, width=20, height=5})"
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(open), .array([])])
            let frame = try await nextMatch(in: editor.frames, "float") { $0.layers.contains(where: \.floating) }
            let first = frame.layers.first { $0.floating }
            let float = try #require(first)
            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 700, height: 500)
            let screen = try #require(Screen(frame))
            view.display(screen)
            func render(_ shadows: Bool) throws -> NSBitmapImageRep {
                view.floatShadows = shadows
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                return bitmap
            }
            let plain = try render(false)
            let shadowed = try render(true)
            let box = view.cellsRect(row: float.row, column: float.column, width: float.width)
            let below = CGPoint(x: box.midX, y: box.minY + CGFloat(float.height) * box.height + 2)
            let inside = CGPoint(x: box.midX, y: box.midY)
            let scale = CGFloat(plain.pixelsWide) / view.bounds.width
            #expect(brightness(shadowed, below, scale: scale) < brightness(plain, below, scale: scale) - 0.05)
            #expect(brightness(shadowed, inside, scale: scale) == brightness(plain, inside, scale: scale))
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }
}
