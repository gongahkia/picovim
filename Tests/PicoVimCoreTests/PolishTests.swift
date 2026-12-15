import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore

@Suite("Cursor motion and blink")
struct CursorMotionTests {
    let a = CGRect(x: 0, y: 0, width: 8, height: 16)
    let b = CGRect(x: 80, y: 0, width: 8, height: 16)

    @Test("Moves smoothly, leads with the front corners and lands exactly")
    func moves() {
        var animator = CursorAnimator()
        animator.move(to: a, at: 0, motion: CursorMotion())
        #expect(animator.settled(at: 0), "the first position never animates")
        animator.move(to: b, at: 1, motion: CursorMotion(duration: 0.1, trail: 0.7))
        #expect(!animator.settled(at: 1.01))
        let mid = animator.quad(at: 1.02).corners
        // Moving right: the right corners (1, 2) are ahead of the left ones (0, 3).
        #expect(mid[1].x - b.maxX > -80 && mid[1].x > mid[0].x + a.width)
        #expect(mid[0].x > a.minX && mid[0].x < b.minX)
        #expect(animator.settled(at: 1.2))
        #expect(animator.quad(at: 1.2).bounds == b)
    }

    @Test("Continues from the drawn position when retargeted mid-flight")
    func retarget() {
        var animator = CursorAnimator()
        animator.move(to: a, at: 0, motion: CursorMotion())
        animator.move(to: b, at: 1, motion: CursorMotion(duration: 0.2, trail: 0))
        let drawn = animator.quad(at: 1.05).bounds
        animator.move(to: a, at: 1.05, motion: CursorMotion(duration: 0.2, trail: 0))
        #expect(animator.quad(at: 1.05).bounds == drawn)
        #expect(animator.quad(at: 2).bounds == a)
    }

    @Test("Off and jumps snap")
    func snaps() {
        var animator = CursorAnimator()
        animator.move(to: a, at: 0, motion: .off)
        animator.move(to: b, at: 1, motion: .off)
        #expect(animator.settled(at: 1) && animator.quad(at: 1).bounds == b)
        animator.move(to: a, at: 2, motion: CursorMotion(), jump: true)
        #expect(animator.settled(at: 2) && animator.quad(at: 2).bounds == a)
        #expect(!CursorMotion.off.animates)
    }

    @Test("Blink follows blinkwait, blinkoff and blinkon")
    func blink() {
        let blink = CursorBlink(wait: 700, on: 400, off: 250)
        #expect(blink.phase(after: 0.1) == (true, 0.6))
        let off = blink.phase(after: 0.8)
        #expect(!off.visible && abs(off.next - 0.15) < 1e-9)
        #expect(blink.phase(after: 1.0).visible)
        #expect(!CursorBlink(wait: 0, on: 400, off: 250).enabled)
        #expect(CursorBlink(wait: 0, on: 0, off: 0).phase(after: 5) == (true, .infinity))
    }
}

@Suite("Option as Meta")
struct OptionMetaTests {
    @Test("Option chords become Meta only when enabled")
    func routes() {
        let a = KeyStroke(.character, text: "å", base: "a", modifiers: .option)
        #expect(a.route() == .text("å"))
        #expect(a.route(optionAsMeta: true) == .notation("<M-a>"))
        let shifted = KeyStroke(.character, text: "Å", base: "A", modifiers: [.option, .shift])
        #expect(shifted.route(optionAsMeta: true) == .notation("<M-A>"))
        #expect(
            KeyStroke(.character, text: " ", base: " ", modifiers: .option).route(optionAsMeta: true)
                == .notation("<M-Space>"))
        #expect(
            KeyStroke(.character, text: "<", base: "<", modifiers: .option).route(optionAsMeta: true)
                == .notation("<M-LT>"))
        // Named keys and Control chords are unchanged.
        #expect(KeyStroke(.left, modifiers: .option).route(optionAsMeta: true) == .notation("<M-Left>"))
        #expect(
            KeyStroke(.character, text: "x", base: "x", modifiers: [.option, .control]).route(optionAsMeta: true)
                == .notation("<C-M-x>"))
    }

    @Test("Control-Backslash reaches terminal mappings and terminal-mode escapes")
    func controlBackslash() {
        // macOS reports Control-Backslash as FS (0x1c); the base character names the key.
        let stroke = KeyStroke(.character, text: "\u{1c}", base: "\\", modifiers: .control)
        #expect(stroke.route() == .notation("<C-Bslash>"))
        #expect(stroke.route(optionAsMeta: true) == .notation("<C-Bslash>"))
        #expect(KeyStroke(.character, text: "\u{e}", base: "n", modifiers: .control).route() == .notation("<C-n>"))
    }

    @Test("Each side can send Meta, and an unreported side counts as both")
    func sides() {
        typealias Key = Preferences.OptionKey
        #expect(!Key.off.sendsMeta(left: true, right: true))
        #expect(Key.both.sendsMeta(left: false, right: true))
        #expect(Key.left.sendsMeta(left: true, right: false) && !Key.left.sendsMeta(left: false, right: true))
        #expect(Key.right.sendsMeta(left: false, right: true) && !Key.right.sendsMeta(left: true, right: false))
        #expect(Key.left.sendsMeta(left: false, right: false) && Key.right.sendsMeta(left: false, right: false))
    }

    @Test("Command-Shift-P stays with the menu")
    func palette() {
        #expect(KeyStroke(.character, text: "p", base: "p", modifiers: [.command, .shift]).route() == .system)
        #expect(
            KeyStroke(.character, text: "p", base: "p", modifiers: [.command, .shift]).route(nativeShortcuts: false)
                == .notation("<S-D-p>"))
    }
}

@Suite("Palette search")
struct PaletteSearchTests {
    @Test("Word starts and runs rank first; misses drop out")
    func ranks() {
        let items = ["Telescope symbols", "Lazy: Sync Plugins", "Lazy: Update Plugins", "Close Window", "Settings"]
        let ranked = PaletteSearch.rank(items, query: "lsy") { $0 }
        #expect(ranked.first == "Lazy: Sync Plugins")
        #expect(PaletteSearch.rank(items, query: "set") { $0 }.first == "Settings")
        #expect(PaletteSearch.rank(items, query: "cw") { $0 } == ["Close Window"])
        #expect(PaletteSearch.rank(items, query: "zzz") { $0 }.isEmpty)
        #expect(PaletteSearch.rank(items, query: "  ") { $0 } == items)
        #expect(PaletteSearch.score("ab", in: "ba") == nil)
    }
}

@Suite("Settings polish")
struct PolishPreferencesTests {
    @Test("New appearance settings round-trip and clamp")
    func roundTrip() throws {
        let suite = "picovim-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var custom = Preferences()
        custom.fontWeight = .medium
        custom.padding = 10
        custom.opacity = 0.9
        custom.blur = false
        custom.background = "#2e3440"
        custom.cursorAnimation = false
        custom.cursorDuration = 0.2
        custom.cursorTrail = 0.3
        custom.optionKey = .left
        custom.save(to: defaults)
        let loaded = Preferences(defaults)
        #expect(loaded == custom)
        #expect(loaded.backgroundRGB == 0x2e3440)
        #expect(!loaded.cursorMotion.animates)
        defaults.set(0.01, forKey: "Opacity")
        defaults.set("navy", forKey: "Background")
        let repaired = Preferences(defaults)
        #expect(repaired.opacity == Preferences().opacity && repaired.background.isEmpty)
        #expect(Preferences.rgb("2E3440") == 0x2e3440 && Preferences.rgb("#12345") == nil)
    }
}

@Suite("Ghostty import")
struct GhosttyImportTests {
    @Test("Reads font, weight, padding, opacity and the theme background")
    func parses() {
        let config = """
            # comment
            font-size = 14
            font-family = "JetBrainsMono Nerd Font Mono"
            font-style = Medium
            background-opacity = 0.90
            window-padding-x = 4,8
            theme = light:Day,dark:Nord
            macos-option-as-alt = left
            unknown = ignored
            not a setting
            """
        let imported = GhosttyImport(configuration: config) { name in
            name == "Nord" ? "background = #2E3440\nforeground = #d8dee9" : nil
        }
        #expect(imported.fontName == "JetBrainsMono Nerd Font Mono")
        #expect(imported.fontSize == 14 && imported.fontWeight == .medium)
        #expect(imported.padding == 4 && imported.opacity == 0.9)
        #expect(imported.theme == "Nord" && imported.background == "#2e3440")
        #expect(imported.optionKey == .left)
        var preferences = Preferences()
        imported.apply(to: &preferences)
        #expect(preferences.fontName == "JetBrainsMono Nerd Font Mono" && preferences.backgroundRGB == 0x2e3440)
        #expect(preferences.cursorAnimation, "settings Ghostty lacks stay")

        let explicit = GhosttyImport(configuration: "theme = Nord\nbackground = 101010") { _ in "background = #2e3440" }
        #expect(explicit.background == "#101010")
        #expect(GhosttyImport(configuration: "").isEmpty)
    }

    @Test("First launch adopts Ghostty once, and never over saved choices")
    func adopts() throws {
        func fresh() throws -> (UserDefaults, String) {
            let suite = "picovim-tests-\(UUID().uuidString)"
            return (try #require(UserDefaults(suiteName: suite)), suite)
        }
        let ghostty = GhosttyImport(configuration: "font-size = 15\nbackground-opacity = 0.9\nbackground = 2e3440")

        let (blank, first) = try fresh()
        defer { blank.removePersistentDomain(forName: first) }
        var preferences = Preferences(blank)
        let adopted1 = preferences.adoptGhosttyOnce(defaults: blank, import: ghostty)

        #expect(adopted1)
        let adopted = Preferences(blank)
        #expect(adopted.fontSize == 15 && adopted.opacity == 0.9 && adopted.backgroundRGB == 0x2e3440)
        // Later changes stick: the import never runs again.
        var changed = adopted
        changed.opacity = 1
        changed.save(to: blank)
        let adopted2 = changed.adoptGhosttyOnce(defaults: blank, import: ghostty)

        #expect(!adopted2)
        #expect(Preferences(blank).opacity == 1)

        let (chosen, second) = try fresh()
        defer { chosen.removePersistentDomain(forName: second) }
        chosen.set("Menlo", forKey: "FontName")
        var existing = Preferences(chosen)
        let adopted3 = existing.adoptGhosttyOnce(defaults: chosen, import: ghostty)

        #expect(!adopted3)
        #expect(Preferences(chosen).opacity == 1)

        let (none, third) = try fresh()
        defer { none.removePersistentDomain(forName: third) }
        var plain = Preferences(none)
        let adopted4 = plain.adoptGhosttyOnce(defaults: none, import: nil)

        #expect(!adopted4)
        let adopted5 = plain.adoptGhosttyOnce(defaults: none, import: ghostty)

        #expect(!adopted5, "decided once, with no Ghostty")
    }

    @Test("Loads from a home folder and refuses theme names that leave the folder")
    func loads() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("ghostty-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent(".config/ghostty")
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("themes"), withIntermediateDirectories: true)
        try "background = #000000".write(to: home.appendingPathComponent("secret"), atomically: true, encoding: .utf8)
        try "background = #123456".write(
            to: folder.appendingPathComponent("themes/Mine"), atomically: true, encoding: .utf8)
        try "theme = Mine\nfont-size = 13".write(
            to: folder.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        let mine = try #require(GhosttyImport.load(home: home))
        #expect(mine.background == "#123456" && mine.fontSize == 13)
        try "theme = ../../../secret".write(
            to: folder.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        #expect(GhosttyImport.load(home: home)?.background == nil)
        #expect(GhosttyImport.load(home: home.appendingPathComponent("missing")) == nil)
    }
}

@Suite("Command palette with Neovim", .serialized)
struct PaletteNeovimTests {
    @Test("Lists user commands and mappings, completes and runs them")
    func catalog() async throws {
        let profile = try Profile()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await NeovimSession.launch(
            executable: profile.executable, arguments: [], environment: profile.environment,
            directory: profile.root)
        do {
            _ = try await editor.lua(
                """
                vim.api.nvim_create_user_command('PicoHello', function() vim.g.hello = 'command' end, {})
                vim.keymap.set('n', '<Space>ph', function() vim.g.hello = 'mapping' end, {desc = 'Say hello'})
                vim.keymap.set('n', '<Plug>(pico-hidden)', '<Nop>')
                """)
            let catalog = try await editor.paletteCatalog()
            #expect(catalog.entries.contains { $0.kind == .command && $0.name == "PicoHello" })
            #expect(
                catalog.entries.contains {
                    $0.kind == .mapping && $0.name == "<Space>ph" && $0.detail == "Say hello"
                        && $0.definition == "Lua function"
                })
            #expect(!catalog.entries.contains { $0.name.hasPrefix("<Plug>") })
            #expect(!catalog.configDirectory.isEmpty)

            let lines = try await editor.completeCommandLine("PicoH")
            #expect(lines == ["PicoHello"])
            #expect(try await editor.completeCommandLine("set number").isEmpty == false)

            func hello() async throws -> String {
                try await withTimeout(.seconds(5), "palette run") {
                    while true {
                        if case .string(let value) = try await editor.lua("return vim.g.hello or ''"), !value.isEmpty {
                            return value
                        }
                        try await Task.sleep(for: .milliseconds(20))
                    }
                }
            }
            try await editor.runPalette(command: "PicoHello")
            #expect(try await hello() == "command")
            _ = try await editor.lua("vim.g.hello = nil; vim.cmd('startinsert')")
            try await editor.runPalette(mapping: "<Space>ph")
            #expect(try await hello() == "mapping")
            // A failing command reports in Neovim and leaves the session usable.
            try await editor.runPalette(command: "NoSuchPicoCommand")
            #expect(try await editor.lua("return 1 + 1") == .int(2))
        } catch {
            try? await editor.discardFixture()
            throw error
        }
        try await editor.discardFixture()
    }
}
