import AppKit
import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

@MainActor
struct ColorPreviewViewTests {
    @Test func barsTakeTheColourUnderItsTextAndStayOutOfFloats() async throws {
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 60, height: 20)
        do {
            let notices = editor.notices
            let script = """
                vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'a = "#ff0000"', '', '', '', 'b = "#00ff00"' })
                vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false,
                  { relative = 'editor', row = 3, col = 0, width = 30, height = 3 })
                """
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(script), .array([])])
            try await editor.watchColors(enabled: true)
            var found: ColorSnapshot?
            for await notice in notices {
                if case .colors(let value) = notice, value.swatches.count == 2, !value.covers.isEmpty {
                    found = value
                    break
                }
            }
            let snapshot = try #require(found)
            let frame = try await nextMatch(in: editor.frames, "text") {
                $0.rows[0].map(\.text).joined().contains("#ff0000")
            }
            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 700, height: 460)
            view.display(try #require(Screen(frame) as Screen?))
            view.showColors(snapshot)
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if let path = ProcessInfo.processInfo.environment["PICOVIM_COLOR_PNG"] {
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
            func color(_ point: CGPoint) -> NSColor? {
                bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB)
            }
            // The red bar sits along the bottom of "#ff0000".
            let red = view.cellsRect(row: 0, column: 5, width: 7)
            let barColor = try #require(color(CGPoint(x: red.midX, y: red.maxY - 2.5)))
            #expect(barColor.redComponent > 0.8 && barColor.greenComponent < 0.3, "\(barColor)")
            // Row 4's green lies under the float: no bar there.
            let green = view.cellsRect(row: 4, column: 5, width: 7)
            let hidden = try #require(color(CGPoint(x: green.midX, y: green.maxY - 2.5)))
            #expect(hidden.greenComponent < 0.5, "\(hidden)")
            // A ⌘-click finds the colour under any of its cells.
            #expect(view.colorSwatch(row: 0, column: 11)?.text == "#ff0000")
            #expect(view.colorSwatch(row: 0, column: 12) == nil)
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    /// Waits until `condition` holds, for at most five seconds.
    private func until(_ description: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < deadline else { throw NeovimError.timeout(description) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func picksWriteOneAtATimeAndOnlyTheLatestWaits() async throws {
        let picker = ColorPicker()
        var writes: [(String, String, Bool)] = []
        var waiting: [CheckedContinuation<Void, Never>] = []
        picker.write = { _, expected, replacement, join in
            writes.append((expected, replacement, join))
            await withCheckedContinuation { waiting.append($0) }
            return true
        }
        let swatch = ColorSwatch(
            window: 1000, buffer: 1, line: 1, byteColumn: 4, text: "#ABC", row: 0, column: 4, width: 4)
        picker.begin(swatch)
        func rgb(_ value: Int) -> NSColor {
            NSColor(
                srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
        }
        picker.pick(rgb(0x112233))
        picker.pick(rgb(0x445566))
        picker.pick(rgb(0x778899))
        try await until("first write") { waiting.count == 1 }
        #expect(writes.count == 1)
        waiting.removeFirst().resume()
        try await until("second write") { waiting.count == 1 }
        // The middle pick was overtaken; the latest joins the first write's undo step.
        #expect(writes.map(\.1) == ["#112233", "#778899"])
        #expect(writes.map(\.0) == ["#ABC", "#112233"] && writes.map(\.2) == [false, true])
        waiting.removeFirst().resume()
        try await until("settled") { !picker.busy }
        #expect(picker.current == "#778899" && writes.count == 2)
    }

    @Test func pickingStopsWhenTheTextChangedUnderIt() async throws {
        let picker = ColorPicker()
        var calls = 0
        picker.write = { _, _, _, _ in
            calls += 1
            return false
        }
        picker.begin(
            ColorSwatch(window: 1000, buffer: 1, line: 1, byteColumn: 0, text: "red", row: 0, column: 0, width: 3))
        picker.pick(NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        try await until("stopped") { picker.swatch == nil }
        picker.pick(NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        try await Task.sleep(for: .milliseconds(50))
        #expect(calls == 1 && picker.swatch == nil)
    }
}
