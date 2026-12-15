import AppKit
import PicoVimPresentation

@MainActor
package enum KeyboardAdapter {
    package static func modifiers(_ flags: NSEvent.ModifierFlags) -> KeyModifiers {
        var result: KeyModifiers = []
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.command) { result.insert(.command) }
        return result
    }

    package static func stroke(_ event: NSEvent) -> KeyStroke {
        let text = event.characters ?? ""
        let key: KeyStroke.Key
        // Physical codes are used only for layout-independent editing keys.
        switch event.keyCode {
        case 53: key = .escape
        case 36: key = .enter
        case 76: key = .keypadEnter
        case 48: key = .tab
        case 51: key = .backspace
        case 117: key = .delete
        case 123: key = .left
        case 124: key = .right
        case 125: key = .down
        case 126: key = .up
        case 115: key = .home
        case 119: key = .end
        case 116: key = .pageUp
        case 121: key = .pageDown
        default:
            if let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first,
                (0xf704...0xf726).contains(scalar.value)
            {
                key = .function(Int(scalar.value) - 0xf703)
            } else {
                key = .character
            }
        }
        let flags = modifiers(event.modifierFlags)
        let base: String
        if flags.contains(.option) && flags.isDisjoint(with: [.command, .control]) {
            // For Option as Meta: the character without Option's composition.
            base = event.characters(byApplyingModifiers: flags.contains(.shift) ? .shift : []) ?? text
        } else if flags.isDisjoint(with: [.command, .control]) {
            base = text
        } else {
            base = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers ?? text
        }
        return KeyStroke(key, text: text, base: base, modifiers: flags, isRepeat: event.isARepeat)
    }
}
