import Accelerate
import AppKit
import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

@MainActor
struct GridLayersTests {
    private struct Picture {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        init(_ size: CGSize, _ draw: (CGContext) -> Void) throws {
            let scale: CGFloat = 2
            width = Int(size.width * scale)
            height = Int(size.height * scale)
            let context = try #require(
                CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.scaleBy(x: scale, y: scale)
            draw(context)
            let data = try #require(context.data)
            bytes = Array(UnsafeRawBufferPointer(start: data, count: width * height * 4))
        }

        /// Saves both pictures in the folder `PICOVIM_TEST_PICTURES` names, to look at a failure on another Mac.
        func save(beside other: Picture, _ name: String) {
            guard let folder = ProcessInfo.processInfo.environment["PICOVIM_TEST_PICTURES"] else { return }
            for (picture, kind) in [(self, "rows"), (other, "whole")] {
                guard let provider = CGDataProvider(data: Data(picture.bytes) as CFData),
                    let image = CGImage(
                        width: picture.width, height: picture.height, bitsPerComponent: 8, bitsPerPixel: 32,
                        bytesPerRow: picture.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
                else { continue }
                let file = URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(kind).png")
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file)
            }
        }

        /// Colour values that clearly differ, and the rows and columns they span.
        /// Curved underlines are smoothed a little differently in a layer.
        func differences(_ other: Picture) -> (count: Int, rows: ClosedRange<Int>?, columns: ClosedRange<Int>?) {
            var count = 0
            var ys: ClosedRange<Int>?
            var xs: ClosedRange<Int>?
            var left = [Float](repeating: 0, count: width * 4)
            var right = left
            var gap = left
            bytes.withUnsafeBufferPointer { mine in
                other.bytes.withUnsafeBufferPointer { theirs in
                    for y in 0..<height {
                        let row = y * width * 4
                        // Rows that clearly differ nowhere are the rule.
                        let length = vDSP_Length(width * 4)
                        vDSP_vfltu8(mine.baseAddress! + row, 1, &left, 1, length)
                        vDSP_vfltu8(theirs.baseAddress! + row, 1, &right, 1, length)
                        var furthest: Float = 0
                        vDSP_vsub(left, 1, right, 1, &gap, 1, length)
                        vDSP_maxmgv(gap, 1, &furthest, length)
                        if furthest <= 48 { continue }
                        for at in row..<(row + width * 4) where abs(Int(mine[at]) - Int(theirs[at])) > 48 {
                            let x = (at - row) / 4
                            count += 1
                            ys = min(ys?.lowerBound ?? y, y)...max(ys?.upperBound ?? y, y)
                            xs = min(xs?.lowerBound ?? x, x)...max(xs?.upperBound ?? x, x)
                        }
                    }
                }
            }
            return (count, ys, xs)
        }
    }

    /// Pictures are taken at two pixels a point, also on a Mac without a Retina display.
    private final class RetinaWindow: NSWindow {
        override var backingScaleFactor: CGFloat { 2 }
    }

    /// What the window server would be given.
    private func layered(_ view: EditorView) throws -> Picture {
        view.displayIfNeeded()
        CATransaction.flush()
        let layer = try #require(view.layer)
        return try Picture(view.bounds.size) { context in
            // Bitmaps start at the bottom; a flipped view's layer does not.
            if layer.contentsAreFlipped() {
                context.translateBy(x: 0, y: view.bounds.height)
                context.scaleBy(x: 1, y: -1)
            }
            layer.render(in: context)
        }
    }

    /// The same view with everything drawn afresh, in one piece.
    private func whole(_ view: EditorView) throws -> Picture {
        view.rowLayers = false
        view.displayIfNeeded()
        CATransaction.flush()
        #expect(!view.rowsShown)
        let picture = try layered(view)
        view.rowLayers = true
        view.displayIfNeeded()
        CATransaction.flush()
        #expect(view.rowsShown)
        return picture
    }

    private struct Step {
        let name: String
        let code: String
        /// At most this many columns may be repainted; nil for any number.
        var limit: Int?
        let done: @Sendable (Frame) -> Bool

        init(_ name: String, _ code: String, limit: Int? = nil, _ done: @escaping @Sendable (Frame) -> Bool) {
            self.name = name
            self.code = code
            self.limit = limit
            self.done = done
        }
    }

    private nonisolated static func text(_ frame: Frame, _ row: Int) -> String {
        frame.rows[row].map(\.text).joined()
    }

    private nonisolated static func shows(_ value: String) -> @Sendable (Frame) -> Bool {
        { frame in frame.rows.indices.contains { text(frame, $0).contains(value) } }
    }

    @Test(arguments: [false, true], [1.0, 0.8]) func rowsMatchAWholeRedraw(strips: Bool, opacity: Double) async throws {
        _ = NSApplication.shared
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I' vim.o.termguicolors = true")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 70, height: 24)
        do {
            func lua(_ code: String) async throws {
                _ = try await editor.rpc.call("nvim_exec_lua", [.string(code), .array([])])
            }
            if strips { try await editor.setNativeTabline(true) }
            try await lua(
                """
                vim.cmd('edit one.txt') vim.o.ruler = false vim.o.showcmd = false vim.o.showmode = false
                vim.o.laststatus = 0 vim.o.cursorline = true vim.o.scrolloff = 0 vim.o.wrap = false
                vim.api.nvim_set_hl(0, 'Normal', {fg='#d0d0d0', bg='#202428'})
                vim.api.nvim_set_hl(0, 'CursorLine', {bg='#405060'})
                vim.api.nvim_set_hl(0, 'Marked', {fg='#ff8080', undercurl=true, italic=true})
                local lines = {}
                for i = 1, 200 do lines[i] = ('item%d fjgpqy 漢字 é %s'):format(i, ('x'):rep(i % 17)) end
                vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
                vim.fn.matchadd('Marked', 'fjg')
                vim.api.nvim_win_set_cursor(0, {3, 2})
                """)
            var last = try await nextMatch(in: editor.frames, "text") {
                Self.shows("item20 ")($0) && $0.externalTabline == strips && $0.cursor?.column == 2
            }
            let view = EditorView(demo: false, scale: 2)
            view.opacity = opacity
            let host = EditorHost(editor: view, fileTabs: strips)
            let window = RetinaWindow(
                contentRect: CGRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            view.display(try #require(Screen(last) as Screen?))
            if strips { host.update(WorkspaceProjection(try await editor.state())) }
            host.layoutSubtreeIfNeeded()
            try #require(view.fileStripCount > 0 || !strips)
            // Guides and colours are drawn within rows.
            view.showIndentGuides(IndentGuides(rows: [4: [60], 5: [60, 62]], covers: []))
            let (first, afresh) = (try layered(view), try whole(view))
            var found = first.differences(afresh)
            if found.count > 0 { first.save(beside: afresh, "at-first-\(strips)-\(opacity)") }
            #expect(found.count == 0, "at first: \(found)")

            let steps = [
                Step("cursor", "vim.api.nvim_win_set_cursor(0, {9, 3})", limit: 140) {
                    Self.text($0, $0.cursor?.row ?? 0).hasPrefix("item9 ")
                },
                Step("typing", "vim.api.nvim_buf_set_text(0, 8, 0, 8, 4, {'edited'})") { Self.shows("edited9")($0) },
                Step("scroll down", "vim.cmd('normal! 5\\5')", limit: 70 * 8, Self.shows("item26 ")),
                Step("scroll up", "vim.cmd('normal! 2\\25')", limit: 70 * 8, Self.shows("item4 ")),
                Step("half a page", "vim.cmd('normal! \\4')", Self.shows("item36 ")),
                Step("relative numbers", "vim.wo.number = true vim.wo.relativenumber = true") {
                    Self.text($0, ($0.cursor?.row ?? 1) - 1).hasPrefix("  1 ")
                },
                Step("up with relative numbers", "vim.cmd('normal! 2k')", limit: 24 * 12 + 140) {
                    Self.text($0, ($0.cursor?.row ?? 2) + 2).hasPrefix("  2 ")
                },
                Step("split", "vim.cmd('vsplit') vim.cmd('normal! 150Gzt')", Self.shows("item150 ")),
                Step("scroll one split", "vim.cmd('normal! 3\\5')", Self.shows("item171 ")),
                Step("scroll it again", "vim.cmd('normal! 3\\5')", limit: 23 * 20 + 40 * 5, Self.shows("item174 ")),
                Step("scroll the other", "vim.cmd('wincmd l') vim.cmd('normal! 20Gzt')", Self.shows("item20 ")),
                Step("close", "vim.cmd('only')") { !Self.shows("│")($0) },
                Step("colours", "vim.api.nvim_set_hl(0, 'Marked', {fg='#80ff80', underdotted=true})") {
                    $0.highlights.values.contains { $0.foreground == 0x80ff80 }
                },
                Step(
                    "a pop-up",
                    "vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, {relative='editor', row=4, col=9, width=20, height=5, border='rounded'})",
                    Self.shows("╭")),
                Step("background", "vim.api.nvim_set_hl(0, 'Normal', {fg='#202020', bg='#f0f0f0'})") {
                    $0.highlights[0]?.background == 0xf0f0f0
                },
            ]
            for step in steps {
                try await lua(step.code)
                last = try await nextMatch(in: editor.frames, step.name, matching: step.done)
                view.display(try #require(Screen(last) as Screen?))
                let rows = try layered(view)
                let repainted = view.repaintedRows
                #expect(view.rowsShown)
                if let limit = step.limit { #expect(repainted.columns <= limit, "\(step.name): \(repainted)") }
                found = rows.differences(try whole(view))
                #expect(found.count == 0, "\(step.name): \(found)")
            }
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    /// Waits for a slide to end by its own timer, late when the Mac is busy.
    private func settled(_ view: EditorView) async throws {
        let start = ContinuousClock.now
        while view.scrollAnimationRows != nil || view.rowsSliding, start.duration(to: .now) < .seconds(5) {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func aSlideShowsWhatAWholeRedrawWould() async throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        _ = NSApplication.shared
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I' vim.o.termguicolors = true")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 60, height: 20)
        do {
            let script = """
                vim.o.laststatus = 0 vim.o.scrolloff = 0 vim.o.cursorline = true
                vim.o.number = true vim.o.relativenumber = true
                local lines = {} for i = 1, 200 do lines[i] = ('line%d '):format(i) .. ('ab '):rep(i % 9) end
                vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
                vim.cmd('normal! 50Gzt9j')
                """
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(script), .array([])])
            func top(_ line: Int) -> @Sendable (Frame) -> Bool { { Self.text($0, 0).contains("line\(line) ") } }
            var last = try await nextMatch(in: editor.frames, "text", matching: top(50))
            let view = EditorView(demo: false, scale: 2)
            view.smoothScroll = true
            let window = RetinaWindow(
                contentRect: CGRect(x: 0, y: 0, width: 560, height: 400), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            view.display(try #require(Screen(last) as Screen?))
            _ = try layered(view)
            #expect(view.scrollAnimationRows == nil && !view.rowsSliding)

            for (keys, line, rows) in [("4<C-e>", 54, 4.0), ("3<C-y>", 51, -3.0)] {
                view.holdScroll(0)
                try await editor.input(keys)
                last = try await nextMatch(in: editor.frames, keys, matching: top(line))
                view.display(try #require(Screen(last) as Screen?))
                #expect(view.scrollAnimationRows == rows)
                // From the start to nearly there.
                for step in [0, 0.03, 0.05, 0.05] {
                    view.holdScroll(step)
                    let sliding = try layered(view)
                    #expect(view.rowsSliding)
                    let found = sliding.differences(try whole(view))
                    #expect(found.count == 0, "\(keys) at \(view.scrollAnimationRows ?? 0): \(found)")
                    // The whole redraw put the rows back; slide them again.
                    view.display(try #require(Screen(last) as Screen?))
                }
                view.holdScroll(nil)
                try await settled(view)
                #expect(view.scrollAnimationRows == nil && !view.rowsSliding)
                let found = try layered(view).differences(try whole(view))
                #expect(found.count == 0, "after \(keys): \(found)")
            }

            // A second scroll before the first has settled carries on from it.
            view.holdScroll(0)
            for line in [52, 53] {
                try await editor.input("<C-e>")
                last = try await nextMatch(in: editor.frames, "line \(line)", matching: top(line))
                view.display(try #require(Screen(last) as Screen?))
                _ = try layered(view)
            }
            #expect(view.scrollAnimationRows == 2)
            view.holdScroll(nil)
            try await settled(view)
            #expect(!view.rowsSliding)
            let found = try layered(view).differences(try whole(view))
            #expect(found.count == 0, "after two: \(found)")

            // Text being composed has its own view; the rows stay as they are.
            view.sendInput = { _ in true }
            let nowhere = NSRange(location: NSNotFound, length: 0)
            let before = try layered(view)
            view.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: nowhere)
            let composing = try layered(view)
            #expect(view.rowsShown)
            // The accent's cell stands out, not only the accent's few pixels.
            let shown = try #require(view.compositionFrame)
            let cell = Int(shown.width * 2) * Int(shown.height * 2)
            #expect(composing.differences(before).count > cell, "the pending accent shows")
            view.insertText("é", replacementRange: nowhere)
            let after = try layered(view)
            #expect(view.rowsShown && view.compositionFrame == nil)
            #expect(after.differences(before).count == 0, "nothing of it stays")
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }
}
