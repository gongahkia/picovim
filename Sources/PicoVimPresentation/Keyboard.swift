import Foundation

package struct KeyModifiers: OptionSet, Sendable {
    package let rawValue: UInt8
    package init(rawValue: UInt8) { self.rawValue = rawValue }
    package static let shift = Self(rawValue: 1)
    package static let control = Self(rawValue: 2)
    package static let option = Self(rawValue: 4)
    package static let command = Self(rawValue: 8)

    package var notation: String {
        var result = ""
        if contains(.control) { result += "C-" }
        if contains(.shift) { result += "S-" }
        if contains(.option) { result += "M-" }
        if contains(.command) { result += "D-" }
        return result
    }
}

package enum Shortcut: String, Sendable, CaseIterable {
    case copy = "c"
    case cut = "x"
    case paste = "v"
    case selectAll = "a"
    case undo = "z"
    case redo = "Z"
    case save = "s"
    case close = "w"
    case quit = "q"
    case open = "o"
    case new = "n"
}

package enum KeyRoute: Equatable, Sendable {
    case text(String)
    case notation(String)
    case shortcut(Shortcut)
    case system

    /// Only committed text uses this conversion. Named keys already contain
    /// Neovim notation, and clipboard contents bypass the key parser entirely.
    package static func literal(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0: result += "<Nul>"
            case 9: result += "<Tab>"
            case 10, 13: result += "<CR>"
            case 60: result += "<LT>"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}

package struct KeyStroke: Sendable {
    package enum Key: Sendable, Equatable {
        case character, escape, enter, keypadEnter, tab, backspace, delete
        case left, right, up, down, home, end, pageUp, pageDown
        case function(Int)

        var name: String? {
            switch self {
            case .character: nil
            case .escape: "Esc"
            case .enter: "CR"
            case .keypadEnter: "kEnter"
            case .tab: "Tab"
            case .backspace: "BS"
            case .delete: "Del"
            case .left: "Left"
            case .right: "Right"
            case .up: "Up"
            case .down: "Down"
            case .home: "Home"
            case .end: "End"
            case .pageUp: "PageUp"
            case .pageDown: "PageDown"
            case .function(let number): (1...35).contains(number) ? "F\(number)" : nil
            }
        }
    }

    package let key: Key
    package let text: String
    package let base: String
    package let modifiers: KeyModifiers
    package let isRepeat: Bool

    package init(
        _ key: Key, text: String = "", base: String? = nil, modifiers: KeyModifiers = [], isRepeat: Bool = false
    ) {
        self.key = key
        self.text = text
        self.base = base ?? text
        self.modifiers = modifiers
        self.isRepeat = isRepeat
    }

    package func route(nativeShortcuts: Bool = true, optionAsMeta: Bool = false) -> KeyRoute {
        if let name = key.name { return .notation("<\(modifiers.notation)\(name)>") }
        guard key == .character else { return .system }
        if optionAsMeta, modifiers.contains(.option), modifiers.isDisjoint(with: [.control, .command]),
            base.unicodeScalars.count == 1, let scalar = base.unicodeScalars.first, scalar.value >= 32
        {
            // The layout's unmodified character, case kept, so <M-A> is Option-Shift-A.
            let name =
                switch base {
                case " ": "Space"
                case "<": "LT"
                case "\\": "Bslash"
                case "|": "Bar"
                default: base
                }
            return .notation("<M-\(name)>")
        }
        if modifiers.isDisjoint(with: [.control, .command]) {
            // The layout and input method resolve printable Shift and Option.
            return .text(text)
        }
        guard base.unicodeScalars.count == 1 else { return .system }
        let lower = base.lowercased()
        if nativeShortcuts && modifiers.contains(.command) {
            if modifiers == [.command, .shift], lower == "z" { return .shortcut(.redo) }
            if modifiers == .command, let shortcut = Shortcut(rawValue: lower) { return .shortcut(shortcut) }
            if ["h", "m", "q", "w", ",", " "].contains(lower) { return .system }
            // View zoom, New Window and Full Screen belong to the menus.
            if modifiers.isSubset(of: [.command, .shift]), ["=", "+", "-", "0"].contains(lower) { return .system }
            // New Window and Command Palette.
            if modifiers == [.command, .shift], ["n", "p"].contains(lower) { return .system }
            if modifiers == [.command, .control], lower == "f" { return .system }
        }
        let name: String
        switch base {
        case " ": name = "Space"
        case "<": name = "LT"
        case ">": name = "Char-62"
        case "\\": name = "Bslash"
        case "|": name = "Bar"
        default:
            guard let scalar = lower.unicodeScalars.first, lower.unicodeScalars.count == 1, scalar.value >= 32 else {
                return .system
            }
            name = lower
        }
        return .notation("<\(modifiers.notation)\(name)>")
    }
}
