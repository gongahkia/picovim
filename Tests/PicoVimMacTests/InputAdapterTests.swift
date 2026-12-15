import AppKit
import PicoVimPresentation
import Testing

@testable import PicoVimMac

@MainActor
struct InputAdapterTests {
    @Test func forwardedCommandCommitsMarkedTextBeforeTheChord() throws {
        _ = NSApplication.shared
        let view = EditorView(demo: false, scale: 2)
        let window = NSWindow(contentRect: view.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        try #require(window.makeFirstResponder(view))
        view.nativeShortcuts = false
        var sent: [String] = []
        view.sendInput = {
            sent.append($0)
            return true
        }
        let none = Composition.unspecified
        view.setMarkedText("字", selectedRange: none, replacementRange: none)
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "\u{f702}", charactersIgnoringModifiers: "\u{f702}", isARepeat: false, keyCode: 123))
        #expect(view.performKeyEquivalent(with: event))
        #expect(!view.hasMarkedText())
        #expect(sent == ["字", "<D-Left>"])
    }

    /// Snippet plugins (LuaSnip, nvim-cmp) jump with Tab and Shift-Tab. macOS
    /// reports Shift-Tab as a back-tab character; the key code names it.
    @Test func tabAndShiftTabReachNeovimAsNotation() throws {
        _ = NSApplication.shared
        let view = EditorView(demo: false, scale: 2)
        let window = NSWindow(contentRect: view.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        try #require(window.makeFirstResponder(view))
        var sent: [String] = []
        view.sendInput = {
            sent.append($0)
            return true
        }
        func press(_ characters: String, _ flags: NSEvent.ModifierFlags) throws {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 48))
            view.keyDown(with: event)
        }
        try press("\t", [])
        try press("\u{19}", .shift)
        try press("\t", .control)
        view.optionKey = .both
        try press("\t", .option)
        #expect(sent == ["<Tab>", "<S-Tab>", "<C-Tab>", "<M-Tab>"])
        #expect(window.firstResponder === view, "Tab stays in the editor instead of moving key focus")
    }

    @Test func textInputClientCommitsExactlyOnceAndCancelsLocally() {
        _ = NSApplication.shared
        let view = EditorView(demo: false, scale: 2)
        var sent: [String] = []
        view.sendInput = {
            sent.append($0)
            return true
        }
        let none = Composition.unspecified
        view.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
        #expect(view.hasMarkedText())
        #expect(view.markedRange() == NSRange(location: 0, length: 2))
        let updated = NSAttributedString(string: "仮名")
        view.setMarkedText(updated, selectedRange: NSRange(location: 0, length: 2), replacementRange: none)
        var actual = none
        let contents = view.attributedSubstring(forProposedRange: view.selectedRange(), actualRange: &actual)
        #expect(contents?.string == "仮名")
        #expect(actual == view.markedRange())
        let box = view.firstRect(forCharacterRange: actual, actualRange: nil)
        #expect(box.width > 0 && box.height > 0)
        #expect(sent.isEmpty)
        view.insertText("仮名<Esc>", replacementRange: none)
        view.unmarkText()
        #expect(sent == ["仮名<LT>Esc>"])
        view.setMarkedText("discard", selectedRange: none, replacementRange: none)
        view.cancelOperation(nil)
        #expect(!view.hasMarkedText())
        #expect(sent.count == 1)
        view.setMarkedText("한글", selectedRange: none, replacementRange: none)
        view.unmarkText()
        #expect(sent == ["仮名<LT>Esc>", "한글"])
    }

    @Test func privatePasteboardRoundTripsLiteralText() {
        let storage = NSPasteboard.withUniqueName()
        defer { storage.releaseGlobally() }
        let clipboard = Pasteboard(storage)
        let text = "ł界🙂\n<Esc>"
        #expect(clipboard.write(text))
        #expect(clipboard.read() == text)
    }

    @Test func mapsAppKitKeysWithoutReinterpretingPrintableText() throws {
        func stroke(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = []) throws -> KeyStroke {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: 0, windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                    isARepeat: true, keyCode: code))
            return KeyboardAdapter.stroke(event)
        }
        #expect(try stroke(48, "\t", .shift).route() == .notation("<S-Tab>"))
        #expect(try stroke(53, "\u{1b}").route() == .notation("<Esc>"))
        #expect(try stroke(123, "\u{f702}", .option).route() == .notation("<M-Left>"))
        #expect(try stroke(122, "\u{f704}").route() == .notation("<F1>"))
        let text = try stroke(14, "é", .option)
        #expect(text.isRepeat)
        #expect(text.route() == .text("é"))
    }
}
