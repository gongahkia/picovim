import AppKit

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
