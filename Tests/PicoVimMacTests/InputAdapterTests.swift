import AppKit
import PicoVimMac
import PicoVimPresentation
import Testing

@MainActor
struct InputAdapterTests {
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
