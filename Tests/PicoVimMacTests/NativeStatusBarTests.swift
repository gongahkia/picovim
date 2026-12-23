import AppKit
import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

@MainActor
struct NativeStatusBarTests {
    private func run(_ text: String, _ column: Int, fg: Int, bg: Int) -> StatusBar.Run {
        StatusBar.Run(text: text, column: column, width: text.count, foreground: fg, background: bg)
    }

    @Test func piecesMatchTheFilesSettings() {
        let status = FileStatus(encoding: "utf-8", format: "unix", spaces: true, width: 4, language: "lua")
        #expect(NativeStatusBar.control(for: "utf-8", status: status) == .encoding)
        #expect(NativeStatusBar.control(for: "unix", status: status) == .lineEndings)
        #expect(NativeStatusBar.control(for: "\u{E712}", status: status) == .lineEndings)
        #expect(NativeStatusBar.control(for: "lua", status: status) == .language)
        #expect(NativeStatusBar.control(for: "\u{E620} lua", status: status) == .language)
        #expect(NativeStatusBar.control(for: "NORMAL", status: status) == nil)
        #expect(NativeStatusBar.control(for: "utf-8", status: nil) == nil)
    }

    @Test func barCoversItsRowWithSegmentsAtBothEnds() async throws {
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 80, height: 20)
        do {
            let frame = try await nextMatch(in: editor.frames, "screen") { $0.height == 20 }
            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 900, height: 460)
            view.display(try #require(Screen(frame) as Screen?))
            let bar = StatusBar(
                window: 1000, row: 18, column: 0, width: 80, current: true,
                runs: [
                    run(" NORMAL ", 0, fg: 0x1E1E2E, bg: 0x89B4FA),
                    run(" main.lua                                       ", 9, fg: 0xCDD6F4, bg: 0x313244),
                    run(" utf-8 ", 58, fg: 0xCDD6F4, bg: 0x313244), run(" lua ", 65, fg: 0xCDD6F4, bg: 0x313244),
                    run(" 1:1 ", 75, fg: 0x1E1E2E, bg: 0x89B4FA),
                ])
            view.showStatusBars([bar])
            let shown = try #require(view.statusBarViews[1000] as? NativeStatusBar)
            shown.layoutSubtreeIfNeeded()
            let row = view.cellsRect(row: 18, column: 0, width: 80)
            #expect(abs(shown.frame.minY - row.minY) < 1 && abs(shown.frame.height - row.height) < 1)
            #expect(abs(shown.frame.width - row.width) < 1)
            let labels = shown.items.sorted { $0.frame.minX < $1.frame.minX }.map(\.run.label)
            #expect(labels == ["NORMAL", "main.lua", "utf-8", "lua", "1:1"])
            let mode = try #require(shown.items.first { $0.run.label == "NORMAL" })
            let end = try #require(shown.items.first { $0.run.label == "1:1" })
            #expect(mode.pill && end.pill && !(shown.items.first { $0.run.label == "main.lua" }?.pill ?? true))
            #expect(mode.frame.minX < 10 && end.frame.maxX > shown.bounds.width - 10)
            // No file status reaches the bar while file status changes cannot
            // be sent, so nothing takes clicks and all go through to Neovim.
            #expect(shown.items.allSatisfy { $0.control == nil })
            let centre = CGPoint(x: mode.frame.midX, y: shown.frame.midY)
            #expect(shown.hitTest(centre) == nil)
            if let path = ProcessInfo.processInfo.environment["PICOVIM_STATUS_PNG"],
                let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            view.showStatusBars([])
            #expect(view.statusBarViews.isEmpty)
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func menuPiecesTakeClicksAndTheRestPassThrough() throws {
        let view = NativeStatusBar(frame: CGRect(x: 0, y: 0, width: 600, height: 18))
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 18))
        host.addSubview(view)
        let status = FileStatus(encoding: "utf-8", format: "unix", spaces: true, width: 4, language: "lua")
        view.show(
            StatusBar(
                window: 1000, row: 0, column: 0, width: 80, current: true,
                runs: [
                    run(" NORMAL ", 0, fg: 0, bg: 0x89B4FA), run(" utf-8 ", 65, fg: 0xFFFFFF, bg: 0x313244),
                    run(" lua ", 72, fg: 0xFFFFFF, bg: 0x313244),
                ]), status: status)
        view.layoutSubtreeIfNeeded()
        var opened: [NativeStatusBar.Control] = []
        view.opened = { control, _ in opened.append(control) }
        let encoding = try #require(view.items.first(where: { $0.control == .encoding }))
        let mode = try #require(view.items.first(where: { $0.run.label == "NORMAL" }))
        #expect(view.hitTest(CGPoint(x: encoding.frame.midX, y: 9)) === view)
        #expect(view.hitTest(CGPoint(x: mode.frame.midX, y: 9)) == nil)
        #expect(view.items.first { $0.run.label == "lua" }?.control == .language)
    }

    @Test func aSeeThroughWindowShowsOnlyTheBarOnItsRow() async throws {
        let profile = try Profile(
            config: """
                vim.o.shortmess = vim.o.shortmess .. 'I'
                vim.o.laststatus = 2
                vim.o.statusline = string.rep('W', 60)
                vim.api.nvim_set_hl(0, 'StatusLine', { fg = '#ff0000', bg = '#00ff00' })
                """)
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 80, height: 20)
        do {
            let frame = try await nextMatch(in: editor.frames, "status line") {
                $0.height == 20 && $0.rows[18][0].text == "W"
            }
            let view = EditorView(demo: false, scale: 1)
            view.frame = CGRect(x: 0, y: 0, width: 900, height: 460)
            view.opacity = 0.5
            view.display(try #require(Screen(frame) as Screen?))
            func pixels() throws -> [NSColor] {
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
                let row = view.cellsRect(row: 18, column: 10, width: 40)
                return try stride(from: row.minX, to: row.maxX, by: 1).map { x in
                    try #require(
                        bitmap.colorAt(x: Int(x * scale), y: Int(row.midY * scale))?.usingColorSpace(.sRGB))
                }
            }
            #expect(try pixels().contains { $0.redComponent > 0.7 && $0.alphaComponent > 0.9 })
            view.showStatusBars([
                StatusBar(
                    window: 1000, row: 18, column: 0, width: 80, current: true,
                    runs: [run(String(repeating: " ", count: 80), 0, fg: 0xFFFFFF, bg: 0x0000FF)])
            ])
            for pixel in try pixels() {
                #expect(pixel.redComponent < 0.1 && pixel.greenComponent < 0.25 && pixel.blueComponent > 0.9)
                #expect(abs(pixel.alphaComponent - 0.5) < 0.02)
            }
            // The opacity slider moves the bar that is already there.
            view.opacity = 0.8
            for pixel in try pixels() { #expect(abs(pixel.alphaComponent - 0.8) < 0.02) }
            // Neovim's own line returns with the bar gone.
            view.showStatusBars([])
            #expect(try pixels().contains { $0.redComponent > 0.7 })
            try await editor.shutdown()
        } catch {
            try await editor.shutdown()
            throw error
        }
    }

    @Test func modeNamesComeFromNeovimsOwnText() {
        func status(_ mode: String, _ shown: String, _ keys: String = "") -> [String] {
            let status = ModeStatus(mode: mode, shown: shown, keys: keys)
            return [status.name, status.detail]
        }
        #expect(status("normal", "", "2d") == ["NORMAL", "2d"])
        #expect(status("insert", "-- INSERT --") == ["INSERT", ""])
        #expect(status("visual", "-- VISUAL LINE --", "3") == ["VISUAL LINE", "3"])
        #expect(status("insert", "-- INSERT --recording @q") == ["INSERT", "recording @q"])
        #expect(status("normal", "recording @q") == ["NORMAL", "recording @q"])
        #expect(
            status("insert", "-- Keyword completion (^N^P) match 1 of 3")
                == ["INSERT", "Keyword completion (^N^P) match 1 of 3"])
        #expect(status("cmdline_normal", "") == ["COMMAND", ""])
        // With 'noshowmode' the cursor's mode still tells.
        #expect(status("replace", "") == ["REPLACE", ""])
    }

    @Test func theCurrentBarShowsTheModeUnlessLualineDoes() async throws {
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 80, height: 20)
        do {
            try await editor.setExternal(commandLine: true, messages: true)
            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 700, height: 420)
            func bar(_ first: String, window: Int = 1000, row: Int = 18, current: Bool = true) -> StatusBar {
                StatusBar(
                    window: window, row: row, column: 0, width: 80, current: current,
                    runs: [
                        run(" \(first) ", 0, fg: 0x2E3440, bg: 0xD8DEE9),
                        run(" [No Name] [+]                              ", 15, fg: 0xE5E9F0, bg: 0x4C566A),
                        run(" unix ", 60, fg: 0xE5E9F0, bg: 0x4C566A), run(" 1:4 ", 75, fg: 0x2E3440, bg: 0xD8DEE9),
                    ])
            }
            func shown(_ window: Int = 1000) throws -> [String] {
                let bar = try #require(view.statusBarViews[window] as? NativeStatusBar)
                bar.layoutSubtreeIfNeeded()
                return bar.items.sorted { $0.frame.minX < $1.frame.minX }.map(\.run.label)
            }
            var frame = try await nextMatch(in: editor.frames, "messages") { $0.externalMessages && $0.height == 20 }
            view.display(try #require(Screen(frame) as Screen?))
            #expect(!view.statusBarShowsMode)
            view.showStatusBars([bar("[No Name] [+]"), bar("other", window: 1001, row: 9, current: false)])
            #expect(view.statusBarShowsMode)
            #expect(try shown() == ["NORMAL", "[No Name] [+]", "[No Name] [+]", "unix", "1:4"])
            #expect(try shown(1001).first == "other", "only the current window has a mode")

            // The mode changes with the next screen, without a new bar.
            _ = try await editor.input("qqi")
            frame = try await nextMatch(in: editor.frames, "recording insert") {
                $0.mode == "insert" && $0.external.showMode.text.contains("recording")
            }
            view.display(try #require(Screen(frame) as Screen?))
            #expect(try shown() == ["INSERT", "[No Name] [+]", "[No Name] [+]", "recording @q", "unix", "1:4"])
            let items = try #require(view.statusBarViews[1000] as? NativeStatusBar).items
            let mode = try #require(items.first { $0.run.label == "INSERT" })
            #expect(mode.pill && mode.run.background == 0xD8DEE9 && mode.control == nil)
            for (index, one) in items.enumerated() {
                for other in items[(index + 1)...] { #expect(!one.frame.intersects(other.frame)) }
            }
            if let folder = ProcessInfo.processInfo.environment["PICOVIM_STATUS_IMAGES"] {
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: "\(folder)/status-mode.png"))
            }

            // Lualine's own mode is not repeated.
            view.showStatusBars([bar("INSERT")])
            #expect(try shown().filter { $0 == "INSERT" }.count == 1)
            try await editor.shutdown(discardChanges: true)
        } catch {
            try await editor.shutdown(discardChanges: true)
            throw error
        }
    }

    @Test func aNewWeightIsDrawnAtOnceThoughTheCellsKeepTheirSize() async throws {
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 80, height: 20)
        do {
            _ = try await editor.input("iMMMMMMMM<Esc>")
            let frame = try await nextMatch(in: editor.frames, "text") { $0.rows[0][7].text == "M" }
            let view = EditorView(
                demo: false, scale: 2, typography: Typography(name: "Menlo", size: 14, weight: 5))
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 900, height: 460), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.contentView = view
            view.display(try #require(Screen(frame) as Screen?))
            func image() throws -> Data {
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                return try #require(bitmap.representation(using: .png, properties: [:]))
            }
            let regular = try image()
            let cell = view.cellSize
            var draws = 0
            view.didDraw = { _ in draws += 1 }
            view.displayIfNeeded()
            let settled = draws
            view.displayIfNeeded()
            #expect(draws == settled, "nothing is waiting to be drawn")
            view.typography = Typography(name: "Menlo", size: 14, weight: 9)
            view.displayIfNeeded()
            #expect(view.cellSize == cell && draws == settled + 1)
            #expect(try image() != regular)
            view.displayIfNeeded()
            let drawn = draws
            view.typography = view.typography
            view.displayIfNeeded()
            #expect(draws == drawn)
            try await editor.shutdown(discardChanges: true)
        } catch {
            try await editor.shutdown(discardChanges: true)
            throw error
        }
    }
}
