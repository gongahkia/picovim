import AppKit
import PicoVimPresentation
import Testing

@testable import PicoVimMac

@MainActor
struct SettingsWindowTests {
    private func open(_ changed: @escaping (Preferences) -> Void = { _ in }) throws -> (
        SettingsWindowController, SettingsView
    ) {
        _ = NSApplication.shared
        let defaults = try #require(UserDefaults(suiteName: "picovim-settings-\(UUID().uuidString)"))
        let controller = SettingsWindowController(Preferences(defaults), changed: changed)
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

    @Test func everyPageFitsAndNothingOverlaps() throws {
        let (controller, view) = try open()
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
