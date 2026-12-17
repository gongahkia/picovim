import AppKit
import PicoVimCore
import Testing

@testable import PicoVimMac

@MainActor
struct NativeContextMenuTests {
    @Test func spellingComesFirstThenNeovimsItemsThenLanguageActions() {
        let menu = ContextMenu(
            mode: "n",
            items: [
                .init(name: "Go to definition", enabled: true), .init(name: "-1-", enabled: true),
                .init(name: "&Paste", enabled: true), .init(name: "Delete", enabled: false),
            ],
            misspelled: "helo", suggestions: ["hello", "help"], language: true)
        let chooser = NativeContextMenu()
        let built = chooser.build(menu, references: true, commands: true)
        let titles = built.items.map { $0.isSeparatorItem ? "—" : $0.title }
        #expect(
            titles == [
                "hello", "help", "—", "Learn Spelling", "Ignore Spelling", "—", "Go to definition", "—", "Paste",
                "Delete", "—", "Find References", "Rename Symbol…", "Code Actions…",
            ])
        #expect(built.items.first { $0.title == "Delete" }?.isEnabled == false)
        #expect(built.items.first { $0.title == "Paste" }?.isEnabled == true)
    }

    @Test func languageActionsFollowTheirSurfacesAndAvoidDuplicates() {
        let menu = ContextMenu(mode: "n", items: [.init(name: "Find References", enabled: true)], language: true)
        let chooser = NativeContextMenu()
        #expect(
            chooser.build(menu, references: true, commands: false).items.map(\.title) == ["Find References"])
        let none = ContextMenu(mode: "n", items: [], misspelled: "qzx", suggestions: [], language: false)
        #expect(
            chooser.build(none, references: true, commands: true).items.map { $0.isSeparatorItem ? "—" : $0.title }
                == ["No Guesses Found", "—", "Learn Spelling", "Ignore Spelling"])
    }
}
