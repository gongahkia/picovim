import AppKit
import PicoVimMac
import Testing

@MainActor
struct MenuKeysTests {
    // ANSI key codes, so the layout lookup sees the real key.
    private let codes: [String: UInt16] = [
        "x": 7, "n": 45, "k": 40, "f": 3, ".": 47, "r": 15, "o": 31, "t": 17, "h": 4, "b": 11, "v": 9, "p": 35, "y": 16,
        "i": 34, "l": 37,
        ":": 41, ";": 41,
    ]

    private func key(_ characters: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                keyCode: codes[characters.lowercased()] ?? 0))
    }

    @Test func onlyKeysAMenuItemOwnsLeaveNeovim() throws {
        let bar = NSMenu()
        let view = NSMenu(title: "View")
        let top = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        top.submenu = view
        bar.addItem(top)
        view.addItem(withTitle: "Packages…", action: nil, keyEquivalent: "x").keyEquivalentModifierMask = [
            .command, .shift,
        ]
        view.addItem(withTitle: "Notifications…", action: nil, keyEquivalent: "n").keyEquivalentModifierMask = [
            .command, .option,
        ]
        view.addItem(withTitle: "Upper", action: nil, keyEquivalent: "K")
        #expect(MenuKeys.claims(try key("X", [.command, .shift]), in: bar))
        #expect(MenuKeys.claims(try key("n", [.command, .option]), in: bar))
        #expect(MenuKeys.claims(try key("K", [.command, .shift]), in: bar))
        // Same letter, different modifiers: Neovim's <D-x> and <D-n>.
        #expect(!MenuKeys.claims(try key("x", .command), in: bar))
        #expect(!MenuKeys.claims(try key("n", [.command, .shift]), in: bar))
        #expect(!MenuKeys.claims(try key("f", .command), in: bar))
        // The notations PicoVim asks Neovim about, so a user mapping wins.
        #expect(MenuKeys.notations(in: bar) == ["<S-D-x>", "<M-D-n>", "<S-D-k>"])
        // A surface switched off has no item, so its key goes to Neovim.
        view.items[0].isHidden = true
        #expect(!MenuKeys.claims(try key("X", [.command, .shift]), in: bar))
        #expect(!MenuKeys.claims(try key("x", [.command, .shift]), in: nil))
    }

    /// ⌘. and ⌥⌘R (Code Actions, Rename), ⇧⌘O and ⌘T (Go to Symbol), ⇧⌘R and
    /// ⌃⌘H (Find References, Call Hierarchy).
    @Test func languageServerKeysAreClaimedOnlyWhileTheirItemsExist() throws {
        let bar = NSMenu()
        let edit = NSMenu(title: "Edit")
        let top = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        top.submenu = edit
        bar.addItem(top)
        edit.addItem(withTitle: "Code Actions…", action: nil, keyEquivalent: ".")
        edit.addItem(withTitle: "Rename Symbol…", action: nil, keyEquivalent: "r").keyEquivalentModifierMask = [
            .command, .option,
        ]
        edit.addItem(withTitle: "Go to Symbol in File…", action: nil, keyEquivalent: "o").keyEquivalentModifierMask = [
            .command, .shift,
        ]
        edit.addItem(withTitle: "Go to Symbol in Workspace…", action: nil, keyEquivalent: "t")
        edit.addItem(withTitle: "Find References…", action: nil, keyEquivalent: "r").keyEquivalentModifierMask = [
            .command, .shift,
        ]
        edit.addItem(withTitle: "Call Hierarchy…", action: nil, keyEquivalent: "h").keyEquivalentModifierMask = [
            .command, .control,
        ]
        #expect(MenuKeys.claims(try key(".", .command), in: bar))
        #expect(MenuKeys.claims(try key("r", [.command, .option]), in: bar))
        #expect(MenuKeys.claims(try key("O", [.command, .shift]), in: bar))
        #expect(MenuKeys.claims(try key("t", .command), in: bar))
        #expect(!MenuKeys.claims(try key("r", .command), in: bar))
        #expect(!MenuKeys.claims(try key("o", .command), in: bar))
        #expect(MenuKeys.claims(try key("R", [.command, .shift]), in: bar))
        #expect(MenuKeys.claims(try key("h", [.command, .control]), in: bar))
        #expect(!MenuKeys.claims(try key("h", .command), in: bar))
        #expect(MenuKeys.notations(in: bar) == ["<D-.>", "<M-D-r>", "<S-D-o>", "<D-t>", "<S-D-r>", "<C-D-h>"])
        for item in edit.items { item.isHidden = true }
        #expect(!MenuKeys.claims(try key(".", .command), in: bar))
        #expect(!MenuKeys.claims(try key("t", .command), in: bar))
    }

    /// ⌘B toggles the sidebar only while the item exists; the Files and
    /// Outline items have no key and claim nothing.
    @Test func theSidebarKeyIsClaimedOnlyWhileItsItemExists() throws {
        let bar = NSMenu()
        let view = NSMenu(title: "View")
        let top = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        top.submenu = view
        bar.addItem(top)
        let sidebar = view.addItem(withTitle: "Sidebar", action: nil, keyEquivalent: "b")
        view.addItem(withTitle: "Files", action: nil, keyEquivalent: "")
        view.addItem(withTitle: "Outline", action: nil, keyEquivalent: "")
        #expect(MenuKeys.claims(try key("b", .command), in: bar))
        #expect(!MenuKeys.claims(try key("b", [.command, .shift]), in: bar))
        #expect(MenuKeys.notations(in: bar) == ["<D-b>"])
        sidebar.isHidden = true
        #expect(!MenuKeys.claims(try key("b", .command), in: bar))
        #expect(MenuKeys.notations(in: bar).isEmpty)
    }

    /// ⇧⌘V for the Markdown preview; ⌘V stays Paste.
    @Test func thePreviewKeyIsClaimedOnlyWhileItsItemExists() throws {
        let bar = NSMenu()
        let view = NSMenu(title: "View")
        let top = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        top.submenu = view
        bar.addItem(top)
        let preview = view.addItem(withTitle: "Markdown Preview", action: nil, keyEquivalent: "v")
        preview.keyEquivalentModifierMask = [.command, .shift]
        #expect(MenuKeys.claims(try key("V", [.command, .shift]), in: bar))
        #expect(!MenuKeys.claims(try key("v", .command), in: bar))
        #expect(MenuKeys.notations(in: bar) == ["<S-D-v>"])
        preview.isHidden = true
        #expect(!MenuKeys.claims(try key("V", [.command, .shift]), in: bar))
    }

    /// ⌘; for Spelling. ⌘: would arrive as <S-D-;> while the menu names it
    /// <D-:>, so a user's mapping could not be found; ⌘; is <D-;> both ways.
    @Test func theSpellingKeyIsClaimedOnlyWhileItsItemExists() throws {
        let bar = NSMenu()
        let edit = NSMenu(title: "Edit")
        let top = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        top.submenu = edit
        bar.addItem(top)
        let spelling = edit.addItem(withTitle: "Spelling…", action: nil, keyEquivalent: ";")
        #expect(MenuKeys.claims(try key(";", .command), in: bar))
        #expect(!MenuKeys.claims(try key(":", [.command, .shift]), in: bar))
        #expect(MenuKeys.notations(in: bar) == ["<D-;>"])
        #expect(KeyboardAdapter.stroke(try key(";", .command)).route(nativeShortcuts: true) == .notation("<D-;>"))
        spelling.isHidden = true
        #expect(!MenuKeys.claims(try key(";", .command), in: bar))
    }

    /// ⌥⌘P for Harpoon; ⌘P stays Go to File and ⇧⌘P the palette.
    @Test func theHarpoonKeyIsClaimedOnlyWhileItsItemExists() throws {
        let bar = NSMenu()
        let view = NSMenu(title: "View")
        let top = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        top.submenu = view
        bar.addItem(top)
        let harpoon = view.addItem(withTitle: "Harpoon…", action: nil, keyEquivalent: "p")
        harpoon.keyEquivalentModifierMask = [.command, .option]
        #expect(MenuKeys.claims(try key("p", [.command, .option]), in: bar))
        #expect(!MenuKeys.claims(try key("p", .command), in: bar))
        #expect(MenuKeys.notations(in: bar) == ["<M-D-p>"])
        harpoon.isHidden = true
        #expect(!MenuKeys.claims(try key("p", [.command, .option]), in: bar))
    }

    /// ⇧⌘Y for Variables and Call Stack, as in Xcode's debug area.
    @Test func theDebugPanelKeyIsClaimedOnlyWhileItsItemExists() throws {
        let bar = NSMenu()
        let view = NSMenu(title: "View")
        let top = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        top.submenu = view
        bar.addItem(top)
        let debug = view.addItem(withTitle: "Variables and Call Stack…", action: nil, keyEquivalent: "y")
        debug.keyEquivalentModifierMask = [.command, .shift]
        #expect(MenuKeys.claims(try key("Y", [.command, .shift]), in: bar))
        #expect(!MenuKeys.claims(try key("y", .command), in: bar))
        #expect(MenuKeys.notations(in: bar) == ["<S-D-y>"])
        debug.isHidden = true
        #expect(!MenuKeys.claims(try key("Y", [.command, .shift]), in: bar))
    }

    /// ⌃⌘I for Quick Info; plain ⌘I stays Neovim's.
    @Test func theQuickInfoKeyIsClaimedOnlyWhileItsItemExists() throws {
        let bar = NSMenu()
        let edit = NSMenu(title: "Edit")
        let top = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        top.submenu = edit
        bar.addItem(top)
        let info = edit.addItem(withTitle: "Show Quick Info", action: nil, keyEquivalent: "i")
        info.keyEquivalentModifierMask = [.command, .control]
        #expect(MenuKeys.claims(try key("i", [.command, .control]), in: bar))
        #expect(!MenuKeys.claims(try key("i", .command), in: bar))
        info.isHidden = true
        #expect(!MenuKeys.claims(try key("i", [.command, .control]), in: bar))
    }

    /// ⌃⌘L for Language Servers; plain ⌘L stays Neovim's.
    @Test func theLanguageServersKeyIsClaimedOnlyWhileItsItemExists() throws {
        let bar = NSMenu()
        let view = NSMenu(title: "View")
        let top = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        top.submenu = view
        bar.addItem(top)
        let servers = view.addItem(withTitle: "Language Servers…", action: nil, keyEquivalent: "l")
        servers.keyEquivalentModifierMask = [.command, .control]
        #expect(MenuKeys.claims(try key("l", [.command, .control]), in: bar))
        #expect(!MenuKeys.claims(try key("l", .command), in: bar))
        servers.isHidden = true
        #expect(!MenuKeys.claims(try key("l", [.command, .control]), in: bar))
    }
}
