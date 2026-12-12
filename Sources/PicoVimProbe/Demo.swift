import Foundation
import IsolatedNeovim
import PicoVimCore
import PicoVimPresentation

func runDemo() async throws {
    let profile = try Profile.demo()
    defer { withExtendedLifetime(profile) {} }
    let editor = try await profile.launch(width: 112, height: 32)
    do {
        var screen: Screen?
        for step in 1...10 {
            if step > 1 { try await editor.input("<Space>") }
            let frame = try await demoFrame(step, in: editor)
            guard let next = Screen(frame, replacing: screen), let cursor = next.cursor else {
                throw NeovimError.malformed("missing cursor or stale demo frame")
            }
            screen = next
            let status = frame.rows[frame.height - 2].map(\.text).joined()
            let summary = status.split(separator: " ").prefix(2).joined(separator: " ")
            let windows = try await editor.state().tabpages[0].windows.count
            let color = String(format: "#%06x", next.palette.normal.background)
            print(
                "\(summary) · frame \(frame.sequence) · \(windows) windows · cursor (\(cursor.row), \(cursor.column)) · \(color)"
            )
        }
        try await editor.shutdown()
    } catch {
        try? await editor.shutdown(discardChanges: true)
        throw error
    }
}
