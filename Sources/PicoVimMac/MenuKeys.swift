import AppKit
import PicoVimPresentation

/// Which ⌘ shortcuts PicoVim's own menus claim. Any ⌘ key that no enabled
/// menu item claims goes to Neovim as `<D-…>`, so switching a native surface
/// off (and so removing its menu item) hands its shortcut back to the
/// user's mappings.
@MainActor
package enum MenuKeys {
    package static func claims(_ event: NSEvent, in menu: NSMenu?) -> Bool {
        let stroke = KeyboardAdapter.stroke(event)
        guard stroke.modifiers.contains(.command), let menu else { return false }
        return claims(key: stroke.base.lowercased(), modifiers: event.modifierFlags, in: menu)
    }

    /// The Neovim notation, such as `<D-p>`, of every ⌘ key equivalent in
    /// `menu`, so PicoVim can ask which ones the user mapped.
    package static func notations(in menu: NSMenu?) -> [String] {
        guard let menu else { return [] }
        var result: [String] = []
        for item in menu.items where !item.isHidden {
            result += notations(in: item.submenu)
            let equivalent = item.keyEquivalent
            guard !equivalent.isEmpty, item.keyEquivalentModifierMask.contains(.command) else { continue }
            var flags = item.keyEquivalentModifierMask
            if equivalent != equivalent.lowercased() { flags.insert(.shift) }
            let stroke = KeyStroke(
                .character, base: equivalent.lowercased(), modifiers: KeyboardAdapter.modifiers(flags))
            if case .notation(let keys) = stroke.route(nativeShortcuts: false) { result.append(keys) }
        }
        return result
    }

    package static func claims(key: String, modifiers: NSEvent.ModifierFlags, in menu: NSMenu) -> Bool {
        let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        let wanted = modifiers.intersection(relevant)
        for item in menu.items where !item.isHidden {
            if let submenu = item.submenu, claims(key: key, modifiers: modifiers, in: submenu) { return true }
            let equivalent = item.keyEquivalent
            guard !equivalent.isEmpty else { continue }
            var mask = item.keyEquivalentModifierMask.intersection(relevant)
            // An uppercase key equivalent implies Shift.
            if equivalent != equivalent.lowercased() { mask.insert(.shift) }
            if equivalent.lowercased() == key && mask == wanted { return true }
        }
        return false
    }
}
