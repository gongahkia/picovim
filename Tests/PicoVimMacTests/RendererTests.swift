import CoreGraphics
import Foundation
import IsolatedNeovim
import PicoVimMac
import PicoVimPresentation
import Testing

@testable import PicoVimCore

/// Unaccelerated, top-left origin, sRGB RGBA8. Assertions cover regions and
/// colors rather than depending on the precise outline of a system glyph.
@MainActor
private struct Bitmap {
    let context: CGContext
    let bounds: CGRect
    let scale: CGFloat

    init(size: CGSize, scale: CGFloat) throws {
        self.scale = scale
        bounds = CGRect(origin: .zero, size: size)
        let width = Int(ceil(size.width * scale))
        let height = Int(ceil(size.height * scale))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let bitmap = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: format)
        context = try #require(bitmap)
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
    }

    func count(_ rgb: Int, in rect: CGRect) throws -> Int {
        context.flush()
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let area = rect.intersection(bounds)
        try #require(!area.isEmpty)
        var count = 0
        for y in Int(area.minY * scale)..<Int(area.maxY * scale) {
            for x in Int(area.minX * scale)..<Int(area.maxX * scale) {
                let i = y * context.bytesPerRow + x * 4
                let color = Int(pixels[i]) << 16 | Int(pixels[i + 1]) << 8 | Int(pixels[i + 2])
                if color == rgb { count += 1 }
            }
        }
        return count
    }
}

@MainActor
struct RendererTests {
    @Test func fileHeadersLeaveNativeGridTextAndCursorUncovered() async throws {
        let profile = try Profile.smoke()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 112, height: 32)
        do {
            _ = try await nextMatch(in: editor.frames, "smoke profile") {
                $0.rows.contains { $0.map(\.text).joined().contains("Other split") }
            }
            try await editor.setNativeTabline(true)
            try await editor.resize(width: 112, height: 30)
            try await editor.input(":SmokeHorizontal<CR>")
            let frame = try await nextMatch(in: editor.frames, "nested layout") {
                $0.height == 30 && $0.rows.filter { $0.map(\.text).joined().contains("PicoVim input") }.count == 2
            }
            let model = try #require(WorkspaceProjection(try await editor.state()))
            let screen = try #require(Screen(frame))
            let cursor = try #require(screen.cursor)
            for scale: CGFloat in [1, 2] {
                let renderer = GridRenderer(scale: scale)
                renderer.configure(frame: frame, scale: scale)
                let g = renderer.geometry
                var size = g.viewport(for: GridSize(columns: 112, rows: 30))
                size.height += 50
                let layout = FileStripLayout(model, geometry: g, viewport: size, columns: 112, rows: 30)
                try #require(layout.headers.count == 3)
                let bitmap = try Bitmap(size: size, scale: scale)
                renderer.draw(screen, in: bitmap.context, bounds: bitmap.bounds, focused: true, layout: layout)
                for header in layout.headers {
                    let rect = header.rect
                    let background = screen.palette.normal.background
                    #expect(try bitmap.count(background, in: rect) == Int(rect.width * rect.height * scale * scale))
                    let content = CGRect(x: rect.minX, y: rect.maxY, width: rect.width, height: g.cell.height)
                    #expect(
                        try bitmap.count(background, in: content) < Int(content.width * content.height * scale * scale))
                }
                var box = g.cursorRect(cursor)
                box.origin = layout.displayPoint(box.origin)
                #expect(try bitmap.count(cursor.background, in: box) > 0)
            }
            try await editor.shutdown()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func hiddenTextLeavesTheCellsBackgroundOnly() async throws {
        let profile = try Profile.demo()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 112, height: 32)
        do {
            let renderer = GridRenderer(scale: 1)
            let first = try await demoFrame(1, in: editor)
            let screen = try #require(Screen(first))
            renderer.configure(frame: first, scale: 1)
            let geometry = renderer.geometry
            let size = geometry.viewport(for: GridSize(columns: first.width, rows: first.height))
            let text = geometry.rect(row: 0, column: 0, width: 12)
            let rest = geometry.rect(row: 0, column: 12, width: 40)
            let plain = try Bitmap(size: size, scale: 1)
            renderer.draw(screen, in: plain.context, bounds: plain.bounds, focused: false)
            let full = Int(text.width * text.height)
            #expect(try plain.count(0x17202a, in: text) < full)
            // The fold gutter hides a column's text; here, a row's first twelve cells.
            renderer.hiddenText = [0: Array(0..<12)]
            let masked = try Bitmap(size: size, scale: 1)
            renderer.draw(screen, in: masked.context, bounds: masked.bounds, focused: false)
            #expect(try masked.count(0x17202a, in: text) == full)
            #expect(try masked.count(0x17202a, in: rest) == plain.count(0x17202a, in: rest))
            try await editor.shutdown()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func boxDrawingJoinsAcrossCellsAndRows() async throws {
        let profile = try Profile(config: "")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch()
        do {
            _ = try await editor.rpc.call(
                "nvim_buf_set_lines",
                [.int(0), .int(0), .int(-1), .bool(false), .array(["┌────┐", "│    │", "└────┘"].map { .string($0) })])
            // Extra line spacing, where a font's own glyphs leave gaps between rows.
            _ = try await editor.rpc.call("nvim_command", [.string("set linespace=8")])
            let frame = try await nextMatch(in: editor.frames, "box") {
                $0.rows.first?.first?.text == "┌" && $0.lineSpace == 8
            }
            let screen = try #require(Screen(frame))
            let renderer = GridRenderer(scale: 2)
            renderer.configure(frame: frame, scale: 2)
            let geometry = renderer.geometry
            let bitmap = try Bitmap(
                size: geometry.viewport(for: GridSize(columns: frame.width, rows: frame.height)), scale: 2)
            renderer.draw(screen, in: bitmap.context, bounds: bitmap.bounds, focused: false)
            let background = screen.palette.normal.background
            let pixel = 1 / bitmap.scale
            // Some scanline across ─ in cells 1 to 4 has no background pixel at all: one unbroken line.
            let top = geometry.rect(row: 0, column: 1, width: 4)
            let lines = stride(from: top.minY, to: top.maxY, by: pixel).filter { y in
                (try? bitmap.count(background, in: CGRect(x: top.minX, y: y, width: top.width, height: pixel))) == 0
            }
            #expect(!lines.isEmpty)
            // Some pixel column of │ is unbroken from the top of row 0's ┌ to the bottom of row 2's └.
            let left = geometry.rect(row: 0, column: 0, width: 1).union(geometry.rect(row: 2, column: 0, width: 1))
            let columns = stride(from: left.midX, to: left.maxX, by: pixel).filter { x in
                (try? bitmap.count(
                    background,
                    in: CGRect(
                        x: x, y: left.midY - geometry.cell.height, width: pixel,
                        height: geometry.cell.height * 2))) == 0
            }
            #expect(!columns.isEmpty)
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func liveNeovimBitmapSmoke() async throws {
        let profile = try Profile.demo()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 112, height: 32)
        do {
            let renderer = GridRenderer(scale: 1)
            let first = try await demoFrame(1, in: editor)
            let screen = try #require(Screen(first))
            let cursor = try #require(screen.cursor)
            for scale: CGFloat in [1, 2] {
                renderer.configure(frame: first, scale: scale)
                let geometry = renderer.geometry
                let size = geometry.viewport(for: GridSize(columns: first.width, rows: first.height))
                let bitmap = try Bitmap(size: size, scale: scale)
                renderer.draw(screen, in: bitmap.context, bounds: bitmap.bounds, focused: true)
                let corner = CGRect(x: 0, y: 0, width: 2, height: 2)
                #expect(try bitmap.count(0x17202a, in: corner) == Int(4 * scale * scale))
                let text = geometry.rect(row: 0, column: 0, width: 12)
                let blank = geometry.rect(row: 5, column: 0, width: 12)
                let blankPixels = try bitmap.count(0x17202a, in: blank)
                #expect(blankPixels == Int(blank.width * blank.height * scale * scale))
                #expect(try bitmap.count(0x17202a, in: text) < blankPixels)
                let cursorBox = geometry.cursorRect(cursor)
                let solid = try bitmap.count(cursor.background, in: cursorBox)
                renderer.draw(screen, in: bitmap.context, bounds: bitmap.bounds, focused: false)
                #expect(try bitmap.count(cursor.background, in: cursorBox) < solid)
                let second = try #require(first.rows[0].firstIndex { $0.text == "T" })
                let wide = geometry.rect(row: 5, column: second, width: 2)
                let background = screen.palette[first.rows[5][second].highlight].background
                #expect(try bitmap.count(background, in: wide) < Int(wide.width * wide.height * scale * scale))
                let underline = geometry.rect(row: 3, column: second, width: 9)
                let special = screen.palette[first.rows[3][second].highlight].special
                #expect(try bitmap.count(special, in: underline) >= Int(underline.width * scale))
                if ProcessInfo.processInfo.environment["PICOVIM_MEASURE_RENDERER"] == "1" {
                    measureDrawing(screen, renderer: renderer, bitmap: bitmap)
                }
                try await redrawDemo(editor, renderer: renderer, bitmap: bitmap, first: screen, panel: second)
            }
            try await editor.shutdown()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    // Report a warm bitmap workload separately from the concurrently running
    // suite. This context never submits to a compositor or a display.
    private func measureDrawing(_ screen: Screen, renderer: GridRenderer, bitmap: Bitmap) {
        var samples: [Double] = []
        for _ in 0..<100 {
            let start = ContinuousClock.now
            renderer.draw(screen, in: bitmap.context, bounds: bitmap.bounds, focused: true)
            bitmap.context.flush()
            let elapsed = start.duration(to: .now).components
            samples.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
        }
        samples.sort()
        let median = (samples[49] + samples[50]) / 2
        print(
            "Bitmap draw 112x32 @\(Int(bitmap.scale))x, 100 samples, median \(median) ms, p95 \(samples[94]) ms")
    }

    // Reuse the same backing store through all ten stages and the return to
    // stage one. Test cell backgrounds independently of the glyph outlines.
    private func redrawDemo(
        _ editor: NeovimSession, renderer: GridRenderer, bitmap: Bitmap, first: Screen, panel: Int
    ) async throws {
        var previous = first
        let heading = renderer.geometry.rect(row: 2, column: panel, width: 4)
        let overlay = renderer.geometry.rect(row: 4, column: 31)
        let corner = CGRect(x: 0, y: 0, width: 2, height: 2)
        for step in Array(2...10) + [1] {
            try await editor.input("<Space>")
            let frame = try await demoFrame(step, in: editor)
            let screen = try #require(Screen(frame, replacing: previous))
            renderer.draw(screen, in: bitmap.context, bounds: bitmap.bounds, focused: true)
            let background = step == 10 ? 0xf7f5ee : 0x17202a
            #expect(try bitmap.count(background, in: corner) == Int(4 * bitmap.scale * bitmap.scale))
            if step == 4 || step == 6 {
                let changed = try bitmap.count(0x55321a, in: heading)
                #expect((changed > 0) == (step == 4))
            }
            if (7...9).contains(step) {
                let cell = frame.rows[4][31]
                let color = screen.palette[cell.highlight].background
                #expect(cell.text == " ")
                #expect((color != background) == (step == 8))
                let pixels = Int(overlay.width * overlay.height * bitmap.scale * bitmap.scale)
                #expect(try bitmap.count(color, in: overlay) == pixels)
            }
            previous = screen
        }
    }

    @Test func barsUseBackingPixelsAndOldCursorRegionsAreCleared() throws {
        func event(_ name: String, _ args: Value...) -> Value { .array([.string(name), .array(args)]) }
        var grid = LineGrid()
        var frames: [Frame] = []
        try grid.apply([
            event("grid_resize", .int(1), .int(20), .int(4)),
            event("default_colors_set", .int(0xeeeeee), .int(0x222222), .int(0)),
            event(
                "mode_info_set", .bool(true),
                .array([
                    .map(["cursor_shape": .string("vertical"), "cell_percentage": .int(25)]),
                    .map(["cursor_shape": .string("horizontal"), "cell_percentage": .int(15)]),
                ])),
            event("grid_cursor_goto", .int(1), .int(1), .int(2)), event("flush"),
            event("mode_change", .string("other"), .int(1)),
            event("grid_cursor_goto", .int(1), .int(2), .int(3)), event("flush"),
            event("option_set", .string("linespace"), .int(3)), event("flush"),
        ]) { frames.append($0) }
        let renderer = GridRenderer(scale: 2)
        let geometry = renderer.geometry
        let size = geometry.viewport(for: GridSize(columns: 20, rows: 4))
        let bitmap = try Bitmap(size: size, scale: 2)
        for frame in frames.prefix(2) {
            let screen = try #require(Screen(frame))
            let cursor = try #require(screen.cursor)
            let bar = geometry.cursorRect(cursor)
            renderer.draw(screen, in: bitmap.context, bounds: bitmap.bounds, focused: true)
            let expected = Int(bar.width * bar.height * 4)
            #expect(try bitmap.count(0xeeeeee, in: bar) == expected)
            #expect(try bitmap.count(0xeeeeee, in: bitmap.bounds) == expected)
        }
        renderer.configure(frame: frames[2], scale: 2)
        #expect(renderer.geometry.cell.height == geometry.cell.height + 3)
    }

    @Test func plainCellsShowTheChosenBackgroundWhenNormalHasNone() throws {
        func event(_ name: String, _ args: Value...) -> Value { .array([.string(name), .array(args)]) }
        var grid = LineGrid()
        var frames: [Frame] = []
        // A cleared Normal: Neovim reports black, and plain cells use highlight 0.
        try grid.apply([
            event("grid_resize", .int(1), .int(12), .int(2)),
            event("default_colors_set", .int(0xd8dee9), .int(0), .int(0)),
            event("hl_attr_define", .int(2), .map(["foreground": .int(0x8fbcbb)])),
            event(
                "grid_line", .int(1), .int(0), .int(0),
                .array([.array([.string(" "), .int(0), .int(6)]), .array([.string(" "), .int(2), .int(6)])])),
            event("flush"),
        ]) { frames.append($0) }
        let frame = try #require(frames.last)
        let renderer = GridRenderer(scale: 1)
        renderer.clearBackground = CGColor(srgbRed: 0x26 / 255, green: 0x24 / 255, blue: 0x27 / 255, alpha: 1)
        let bitmap = try Bitmap(size: renderer.geometry.viewport(for: GridSize(columns: 12, rows: 2)), scale: 1)
        renderer.draw(
            Screen(frame, palette: Palette(frame, background: 0x262427)), in: bitmap.context, bounds: bitmap.bounds,
            focused: true, cursor: false)
        #expect(try bitmap.count(0x000000, in: bitmap.bounds) == 0)
        #expect(try bitmap.count(0x262427, in: bitmap.bounds) == Int(bitmap.bounds.width * bitmap.bounds.height))
    }

    @Test func drawingHonorsTheClipAndClearsAnOldLargerGrid() throws {
        var grid = LineGrid()
        var frames: [Frame] = []
        for (width, color) in [(20, 0x123456), (12, 0xfedcba)] {
            try grid.apply([
                .array([.string("grid_resize"), .array([.int(1), .int(width), .int(4)])]),
                .array([.string("default_colors_set"), .array([.int(0), .int(color), .int(0)])]),
                .array([.string("flush"), .array([])]),
            ]) { frames.append($0) }
        }
        let renderer = GridRenderer(scale: 1)
        let first = try #require(Screen(frames[0]))
        let next = try #require(Screen(frames[1], replacing: first))
        let size = renderer.geometry.viewport(for: GridSize(columns: 20, rows: 4))
        let bitmap = try Bitmap(size: size, scale: 1)
        renderer.draw(first, in: bitmap.context, bounds: bitmap.bounds, focused: true)
        let clipped = CGRect(x: 1, y: 1, width: 10, height: 10)
        let outside = renderer.geometry.rect(row: 0, column: 18)
        bitmap.context.saveGState()
        bitmap.context.clip(to: clipped)
        renderer.draw(next, in: bitmap.context, bounds: bitmap.bounds, focused: true)
        bitmap.context.restoreGState()
        #expect(try bitmap.count(0xfedcba, in: clipped) == 100)
        #expect(try bitmap.count(0xfedcba, in: outside) == 0)
        renderer.draw(next, in: bitmap.context, bounds: bitmap.bounds, focused: true)
        #expect(try bitmap.count(0x123456, in: outside) == 0)
    }
}
