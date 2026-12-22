import AppKit
import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

@MainActor
struct CopyShineTests {
    @Test func theBandCrossesTheTextOnce() throws {
        let text = CGRect(x: 100, y: 50, width: 200, height: 40)
        let shine = try #require(CopyShine([text], at: 10))
        #expect(shine.band(at: 10).end.x <= text.minX + 1, "starts before it")
        let last = shine.band(at: 10 + CopyShine.lifetime)
        let past = (text.maxX - last.start.x) * cos(CopyShine.lean) + (text.maxY - last.start.y) * sin(CopyShine.lean)
        #expect(past <= 1, "ends past its far corner")
        #expect(shine.alive(at: 10.1) && !shine.alive(at: 10 + CopyShine.lifetime))
        #expect(CopyShine([], at: 0) == nil)
    }

    private func brightness(_ view: EditorView, _ rect: CGRect) throws -> Double {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        var total = 0.0
        for y in stride(from: Int(rect.minY * scale), to: Int(rect.maxY * scale), by: 2) {
            for x in stride(from: Int(rect.minX * scale), to: Int(rect.maxX * scale), by: 2) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                total += Double(color.redComponent + color.greenComponent + color.blueComponent)
            }
        }
        if let path = ProcessInfo.processInfo.environment["PICOVIM_SHINE_IMAGES"] {
            let name = "\(path)/shine-\(Int(ProcessInfo.processInfo.systemUptime * 1000)).png"
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: name))
        }
        return total
    }

    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
    func onlyTheCopiedTextShinesAndItIsErased() async throws {
        let profile = try Profile(config: "vim.o.background = 'dark'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch()
        do {
            let lines = (1...12).map { Value.string("local value\($0) = compute(\($0)) -- a line of text") }
            _ = try await editor.rpc.call(
                "nvim_buf_set_lines", [.int(0), .int(0), .int(-1), .bool(false), .array(lines)])
            let frame = try await nextMatch(in: editor.frames, "lines") { $0.rows.first?.first?.text == "l" }
            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 640, height: 400)
            view.cursorMotion = .off
            view.copyShine = true
            view.display(try #require(Screen(frame)))
            let copied = view.cellsRect(row: 3, column: 0, width: 40)
            let other = view.cellsRect(row: 8, column: 0, width: 40)
            let before = (try brightness(view, copied), try brightness(view, other))

            view.showYank((2...5).map { YankSnapshot.Span(row: $0, column: 0, width: 40) })
            let during = (try brightness(view, copied), try brightness(view, other))
            #expect(during.0 > before.0 * 1.02, "\(before) \(during)")
            #expect(during.1 == before.1)
            let middle = CGPoint(x: copied.midX, y: copied.midY)
            #expect(view.animatedAreas(at: ProcessInfo.processInfo.systemUptime).contains { $0.contains(middle) })

            if ProcessInfo.processInfo.environment["PICOVIM_SHINE_IMAGES"] != nil {
                for _ in 0..<4 {
                    try await Task.sleep(for: .milliseconds(70))
                    _ = try brightness(view, copied)
                }
            }
            // The view's own timer ends it, late when the machine is busy.
            let deadline = Date().addingTimeInterval(20)
            while view.animatedAreas(at: ProcessInfo.processInfo.systemUptime).contains(where: { $0.contains(middle) }),
                Date() < deadline
            {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(try brightness(view, copied) == before.0, "nothing stays behind")

            view.copyShine = false
            view.showYank([YankSnapshot.Span(row: 3, column: 0, width: 40)])
            #expect(try brightness(view, copied) == before.0, "off in Settings")
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }
}
