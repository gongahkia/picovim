import AppKit
import PicoVimCore
import PicoVimPresentation
import Testing

@testable import PicoVimMac

@MainActor
struct SettingsWindowTests {
    private func open(
        commandLine: CommandLineSetup? = nil, _ changed: @escaping (Preferences) -> Void = { _ in }
    ) throws -> (
        SettingsWindowController, SettingsView
    ) {
        _ = NSApplication.shared
        let defaults = try #require(UserDefaults(suiteName: "picovim-settings-\(UUID().uuidString)"))
        let controller = SettingsWindowController(Preferences(defaults), commandLine: commandLine, changed: changed)
        return (controller, try #require(controller.window?.contentView as? SettingsView))
    }

    @Test func searchFindsSettingsOnEveryPageAndKeepsTheirControlsWorking() throws {
        var saved: Preferences?
        let (controller, view) = try open { saved = $0 }
        defer { withExtendedLifetime(controller) {} }
        #expect(view.list.rows.count == view.pages[0].rows.count)

        // Every word has to match, in any order and case.
        view.search.stringValue = "SCROLLING smooth"
        view.show()
        #expect(view.list.rows.map(\.label) == ["Scrolling"])
        #expect(view.picker.selectedSegment == -1)
        let box = try #require(view.list.rows.first?.items.first?.view as? NSButton)
        #expect(box.superview === view.list && !box.frame.isEmpty)
        let before = box.state
        box.performClick(nil)
        #expect(saved?.smoothScroll == (before == .off))

        // Notes, menu choices and other words for a setting count too.
        #expect(view.matches("transparency").map(\.title) == ["Appearance", "Cursor"])
        #expect(view.matches("sends meta").flatMap(\.rows).map(\.label) == ["Option key"])
        #expect(view.matches("neotest").map(\.title) == ["Native UI"])
        view.search.stringValue = "no such setting"
        view.show()
        #expect(view.list.rows.isEmpty)

        // Clearing the search returns to the page that was open.
        view.search.stringValue = ""
        view.show()
        #expect(view.picker.selectedSegment == 0 && view.list.rows.count == view.pages[0].rows.count)
    }

    @Test func pagesAreBuiltWhenShownAndKeepTheirControls() throws {
        var saved: Preferences?
        let (controller, view) = try open { saved = $0 }
        defer { withExtendedLifetime(controller) {} }
        func pick(_ index: Int) {
            view.picker.selectedSegment = index
            view.picker.sendAction(view.picker.action, to: view.picker.target)
        }
        // A change before Native UI is ever opened leaves its switches alone.
        let before = Preferences(try #require(UserDefaults(suiteName: "picovim-\(UUID().uuidString)"))).nativeSurfaces
        let quit = try #require(
            view.pages[0].rows.flatMap(\.items).compactMap { $0.view as? NSButton }
                .first { $0.title.hasPrefix("Quit when") })
        quit.performClick(nil)
        #expect(saved?.nativeSurfaces == before && !before.isEmpty)

        pick(3)
        let box = try #require(view.list.rows.first?.items.first?.view as? NSButton)
        #expect(!box.isHidden && box.superview === view.list)
        pick(0)
        #expect(box.isHidden && !quit.isHidden)
        // A search borrows the control; its page has it back afterwards.
        view.search.stringValue = box.title
        view.show()
        #expect(!box.isHidden && quit.isHidden)
        pick(3)
        let shown = view.list.subviews.filter { !$0.isHidden }
        #expect(!box.isHidden && shown.count == view.list.rows.count * 2 + 2)
        box.performClick(nil)
        #expect(saved?.nativeSurfaces.symmetricDifference(before).count == 1)
    }

    @Test func theCommandAndGitsEditorAreSwitchedFromHere() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("picovim-\(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let config = root.appendingPathComponent("gitconfig")
        try "".write(to: config, atomically: true, encoding: .utf8)
        let setup = CommandLineSetup(
            launcher: root.appendingPathComponent("PicoVim.app/Contents/Resources/bin/picovim"),
            folder: root.appendingPathComponent("bin"), environment: ["GIT_CONFIG_GLOBAL": config.path])
        let (controller, view) = try open(commandLine: setup)
        func box(_ label: String) throws -> NSButton {
            try #require(view.pages[0].rows.first { $0.label == label }?.items.first?.view as? NSButton)
        }
        let (link, git) = (try box("Terminal"), try box("Git"))
        func settled() async throws {
            for _ in 0..<500 where !link.isEnabled || !git.isEnabled { try await Task.sleep(for: .milliseconds(10)) }
            try #require(link.isEnabled && git.isEnabled)
        }
        #expect(!link.isEnabled && !git.isEnabled, "until the disk is read")
        try await settled()
        #expect(link.state == .off && git.state == .off)
        for on in [true, false] {
            link.performClick(nil)
            try await settled()
            git.performClick(nil)
            try await settled()
            #expect(await setup.state() == .init(linked: on, editsGit: on))
            #expect(link.state == (on ? .on : .off) && git.state == link.state)
        }

        // A change made in a terminal shows when the window comes forward.
        try await setup.setEditsGit(true)
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        for _ in 0..<500 where git.state == .off { try await Task.sleep(for: .milliseconds(10)) }
        #expect(git.state == .on)

        // Someone else's command stays, the switch goes back and the reason is given.
        try "mine".write(to: setup.link, atomically: true, encoding: .utf8)
        var reported: [String] = []
        controller.report = { reported.append($0) }
        link.performClick(nil)
        try await settled()
        #expect(link.state == .off && reported.count == 1 && reported[0].contains("left it alone"))
        #expect(try String(contentsOf: setup.link, encoding: .utf8) == "mine")

        // Outside an app bundle there is nothing to link.
        let (bare, plain) = try open()
        defer { withExtendedLifetime(bare) {} }
        let off = plain.pages[0].rows.filter { ["Terminal", "Git"].contains($0.label) }
        #expect(off.count == 2 && off.allSatisfy { ($0.items.first?.view as? NSButton)?.isEnabled == false })
    }

    @Test func theAppIconIsChosenByColoursAndTheme() throws {
        var saved: Preferences?
        let (controller, view) = try open { saved = $0 }
        defer { withExtendedLifetime(controller) {} }
        #expect(view.matches("dock icon honey").flatMap(\.rows).count == 1)
        let rows = view.pages[1].rows.filter { $0.label == "App icon" }
        let picker = try #require(rows.first?.items.first?.view as? IconPicker)
        let theme = try #require(rows.last?.items.first?.view as? NSPopUpButton)
        try #require(picker.buttons.count == AppIcon.Colors.allCases.count)
        picker.buttons[try #require(AppIcon.Colors.allCases.firstIndex(of: .rose))].performClick(nil)
        #expect(saved?.iconColors == .rose && saved?.iconTheme == .automatic)
        theme.selectItem(withTitle: AppIcon.Theme.dark.title)
        theme.sendAction(theme.action, to: theme.target)
        #expect(saved?.iconColors == .rose && saved?.iconTheme == .dark && picker.theme == .dark)
        let stored = try #require(UserDefaults(suiteName: "picovim-icon-\(UUID().uuidString)"))
        saved?.save(to: stored)
        #expect(Preferences(stored) == saved)
        for key in stored.dictionaryRepresentation().keys { stored.removeObject(forKey: key) }
        #expect(AppIcon.Theme.automatic.isDark(system: true) && !AppIcon.Theme.light.isDark(system: true))
    }

    @Test func everyIconIsDistinctAndLightAndDarkDiffer() throws {
        var seen = Set<Data>()
        for colors in AppIcon.Colors.allCases {
            for dark in [false, true] {
                let icon = AppIcon(colors: colors, dark: dark)
                let bitmap = try #require(icon.image(side: 64).tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
                let scale = CGFloat(bitmap.pixelsWide) / 64
                // The tile, above the mark: near white, or nearly black.
                let tile = try #require(bitmap.colorAt(x: Int(32 * scale), y: Int(11 * scale))?.usingColorSpace(.sRGB))
                #expect(dark ? tile.brightnessComponent < 0.4 : tile.brightnessComponent > 0.9, "\(colors) \(dark)")
                #expect(bitmap.colorAt(x: 0, y: 0)?.alphaComponent == 0)
                seen.insert(try #require(bitmap.representation(using: .png, properties: [:])))
            }
        }
        #expect(seen.count == AppIcon.Colors.allCases.count * 2)
        if let folder = ProcessInfo.processInfo.environment["PICOVIM_SETTINGS_IMAGES"] {
            try sheet(to: "\(folder)/picovim-icon-colours.png")
        }
    }

    private func sheet(to path: String) throws {
        let columns = 4
        let size = NSSize(width: 1240, height: 860)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(white: 0.89, alpha: 1).setFill()
            rect.fill()
            for (index, colors) in AppIcon.Colors.allCases.enumerated() {
                let x = 20 + CGFloat(index % columns) * 305
                let y = size.height - 410 - CGFloat(index / columns) * 420
                for (dark, dx) in [(false, 0.0), (true, 140.0)] {
                    let icon = AppIcon(colors: colors, dark: dark)
                    icon.image(side: 150).draw(in: NSRect(x: x + dx, y: y + 200, width: 150, height: 150))
                    icon.image(side: 48).draw(in: NSRect(x: x + dx + 20, y: y + 100, width: 48, height: 48))
                    icon.image(side: 24).draw(in: NSRect(x: x + dx + 80, y: y + 112, width: 24, height: 24))
                }
                (colors.title as NSString).draw(
                    at: NSPoint(x: x + 16, y: y + 160),
                    withAttributes: [
                        .font: NSFont.systemFont(ofSize: 22, weight: .medium), .foregroundColor: NSColor.black,
                    ]
                )
            }
            return true
        }
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    @Test func everyPageFitsAndNothingOverlaps() throws {
        let setup = CommandLineSetup(
            launcher: URL(fileURLWithPath: "/nowhere/picovim"), folder: URL(fileURLWithPath: "/nowhere"),
            environment: ["GIT_CONFIG_GLOBAL": "/dev/null"])
        let (controller, view) = try open(commandLine: setup)
        defer { withExtendedLifetime(controller) {} }
        for index in view.pages.indices {
            view.picker.selectedSegment = index
            view.picker.sendAction(view.picker.action, to: view.picker.target)
            let shown = view.list.subviews.filter { !$0.isHidden }
            #expect(shown.count >= view.pages[index].rows.count)
            for (position, one) in shown.enumerated() {
                #expect(view.list.bounds.contains(one.frame), "\(view.pages[index].title) \(one)")
                for other in shown[(position + 1)...] {
                    #expect(!one.frame.insetBy(dx: 1, dy: 1).intersects(other.frame), "\(one) \(other)")
                }
            }
            if let folder = ProcessInfo.processInfo.environment["PICOVIM_SETTINGS_IMAGES"] {
                try image(view, to: "\(folder)/settings-\(index).png")
            }
        }
        if let folder = ProcessInfo.processInfo.environment["PICOVIM_SETTINGS_IMAGES"] {
            view.search.stringValue = "blur"
            view.show()
            try image(view, to: "\(folder)/settings-search.png")
        }
    }

    private func image(_ view: NSView, to path: String) throws {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// The colour at a point of the rendered window content, from the top left.
    private func pixel(_ view: NSView, _ x: Int, _ y: Int) throws -> NSColor {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        return try #require(bitmap.colorAt(x: Int(CGFloat(x) * scale), y: Int(CGFloat(y) * scale)))
    }

    @Test func settingsAreAsSeeThroughAsTheEditorButStayReadable() throws {
        let (controller, view) = try open()
        defer { withExtendedLifetime(controller) {} }
        #expect(controller.window?.isOpaque == false && view.backdrop.isHidden)
        #expect(try pixel(view, 4, 300).alphaComponent > 0.99)
        var look = Preferences(try #require(UserDefaults(suiteName: "picovim-look-\(UUID().uuidString)")))
        look.opacity = 0.9
        look.blur = false
        controller.reload(look)
        // The title bar's strip, the page and its edge alike.
        for y in [2, 300, 580] { #expect(abs(try pixel(view, 4, y).alphaComponent - 0.9) < 0.02) }
        look.opacity = 0.3
        controller.reload(look)
        #expect(abs(try pixel(view, 4, 300).alphaComponent - 0.75) < 0.02)
        look.blur = true
        controller.reload(look)
        #expect(!view.backdrop.isHidden && view.tint.opacity == 0.5)
        // Dragging the slider moves this window along with the editor.
        let row = try #require(view.pages[1].rows.first { $0.label == "Opacity" })
        let slider = try #require(row.items.first?.view as? NSSlider)
        slider.doubleValue = 1
        slider.sendAction(slider.action, to: slider.target)
        #expect(view.backdrop.isHidden && view.tint.opacity == 1)
        // The controls start below the title bar.
        #expect(view.search.frame.minY >= view.safeAreaInsets.top + 10)
    }

    @Test func fontsFillInAfterTheWindowOpens() async throws {
        let families = FixedWidthFonts.families()
        #expect(families.contains("Menlo") && !families.contains("Helvetica"))
        let (controller, view) = try open()
        defer { withExtendedLifetime(controller) {} }
        let row = try #require(view.pages[1].rows.first { $0.label == "Font" })
        let menu = try #require(row.items.first?.view as? NSPopUpButton)
        #expect(menu.titleOfSelectedItem != nil)
        for _ in 0..<500 where menu.item(withTitle: "Menlo") == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(menu.item(withTitle: "Menlo") != nil && menu.titleOfSelectedItem == menu.itemTitles.first)
    }
}
