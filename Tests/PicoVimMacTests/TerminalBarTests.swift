import AppKit
import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

@MainActor
struct TerminalBarTests {
    @Test func barSitsOnTheDrawersStatusLineAndChoosesTerminals() async throws {
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'\nvim.o.shell = '/bin/sh'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 80, height: 24)
        do {
            let notices = editor.notices
            try await editor.watchTerminals(enabled: true)
            #expect(try await editor.terminal(.toggle) == nil)
            #expect(try await editor.terminal(.new) == nil)
            var found: TerminalDrawer?
            for await notice in notices {
                if case .terminals(let value) = notice, value.terminals.count == 2, value.row != nil {
                    found = value
                    break
                }
            }
            let drawer = try #require(found)
            let frame = try await nextMatch(in: editor.frames, "drawer") { $0.mode == "terminal" }
            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 900, height: 560)
            view.display(try #require(Screen(frame) as Screen?))
            view.showTerminals(drawer)
            let bar = try #require(view.terminalBarFrame)
            let row = view.cellsRect(row: 22, column: 0, width: 80)
            #expect(bar == row, "over the drawer's status line")

            // Tabs from the left, in order; then new, close and, rightmost, hide.
            let y = bar.midY
            let first = drawer.terminals[0].buffer
            #expect(view.terminalTarget(at: CGPoint(x: bar.minX + 40, y: y)) == .select(first))
            #expect(view.terminalTarget(at: CGPoint(x: bar.maxX - 6, y: y)) == .toggle)
            #expect(view.terminalTarget(at: CGPoint(x: bar.maxX - 6 - bar.height, y: y)) == .close(drawer.current!))
            #expect(view.terminalTarget(at: CGPoint(x: bar.maxX - 6 - 2 * bar.height, y: y)) == .new)
            if let path = ProcessInfo.processInfo.environment["PICOVIM_TERMINAL_PNG"],
                let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            view.showTerminals(TerminalDrawer())
            #expect(view.terminalBarFrame == nil)
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }
}
