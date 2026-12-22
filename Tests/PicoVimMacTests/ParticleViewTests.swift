import AppKit
import Foundation
import IsolatedNeovim
import PicoVimMac
import PicoVimPresentation
import Testing

@testable import PicoVimCore

@MainActor
struct ParticleViewTests {
    /// Particles lie along the cursor's path, away from the cursor itself, so
    /// each tick must redraw them until the last has gone.
    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
    func particlesAreRedrawnAwayFromTheCursorUntilTheyAreGone() async throws {
        let profile = try Profile(config: "")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch()
        do {
            let lines = (1...30).map { Value.string("line \($0)") }
            _ = try await editor.rpc.call(
                "nvim_buf_set_lines", [.int(0), .int(0), .int(-1), .bool(false), .array(lines)])
            let first = try await nextMatch(in: editor.frames, "lines") {
                $0.rows.first?.first?.text == "l" && $0.cursor?.row == 0
            }
            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 640, height: 500)
            view.particleMode = .railgun
            // No glide, whose trail would cover the path as well.
            view.cursorMotion = .off
            view.display(try #require(Screen(first)))
            try await editor.input("15G")
            let moved = try await nextMatch(in: editor.frames, "moved") { $0.cursor?.row == 14 }
            view.display(try #require(Screen(moved, replacing: Screen(first))))
            let jumped = ProcessInfo.processInfo.systemUptime
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)

            let middle = view.cellsRect(row: 7, column: 0, width: 1)
            func redraws(_ time: TimeInterval) -> Bool {
                view.animatedAreas(at: time).contains { $0.contains(CGPoint(x: middle.midX, y: middle.midY)) }
            }
            // The cursor has landed by then, and the particles have just died.
            #expect(redraws(jumped + CursorParticles.lifetime + 0.01), "the last ones are erased")
            // The view's own timer notices, late when the machine is busy.
            let deadline = Date().addingTimeInterval(20)
            while redraws(ProcessInfo.processInfo.systemUptime), Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(!redraws(ProcessInfo.processInfo.systemUptime), "nothing is redrawn once they are gone")
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }
}
