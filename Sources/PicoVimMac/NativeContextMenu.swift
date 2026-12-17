import AppKit
import PicoVimCore

/// Neovim's right-click menu as a native menu: spelling suggestions first,
/// then Neovim's own items in its order, then PicoVim's language actions
/// when a language server is attached.
@MainActor
package final class NativeContextMenu: NSObject {
    package override init() { super.init() }

    package enum Result: Equatable {
        case neovim(ContextChoice)
        case references, rename, codeActions
    }

    private var actions: [Result] = []
    private var chosen: Result?

    package func choose(
        _ menu: ContextMenu, references: Bool, commands: Bool, at point: CGPoint, in view: NSView
    ) -> Result? {
        let native = build(menu, references: references, commands: commands)
        chosen = nil
        native.popUp(positioning: nil, at: point, in: view)
        return chosen
    }

    /// The menu, built separately so tests can read it.
    package func build(_ menu: ContextMenu, references: Bool, commands: Bool) -> NSMenu {
        let native = NSMenu()
        native.autoenablesItems = false
        actions = []
        func add(_ title: String, _ result: Result?, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: result == nil ? nil : #selector(picked(_:)), keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled && result != nil
            if let result {
                item.tag = actions.count
                actions.append(result)
            }
            native.addItem(item)
        }
        if !menu.misspelled.isEmpty {
            if menu.suggestions.isEmpty { add("No Guesses Found", nil) }
            for (index, word) in menu.suggestions.enumerated() { add(word, .neovim(.suggestion(index))) }
            native.addItem(.separator())
            add("Learn Spelling", .neovim(.learn))
            add("Ignore Spelling", .neovim(.ignore))
            if !menu.items.isEmpty { native.addItem(.separator()) }
        }
        for item in menu.items {
            if item.isSeparator {
                native.addItem(.separator())
            } else {
                add(item.title, .neovim(.item(item.name)), enabled: item.enabled)
            }
        }
        if menu.language && (references || commands) {
            let present = Set(menu.items.map { $0.title.lowercased() })
            var language: [(String, Result)] = []
            if references { language.append(("Find References", .references)) }
            if commands { language += [("Rename Symbol…", .rename), ("Code Actions…", .codeActions)] }
            language.removeAll { present.contains($0.0.lowercased()) }
            if !language.isEmpty {
                if native.numberOfItems > 0 { native.addItem(.separator()) }
                for (title, result) in language { add(title, result) }
            }
        }
        return native
    }

    @objc private func picked(_ sender: NSMenuItem) {
        guard actions.indices.contains(sender.tag) else { return }
        chosen = actions[sender.tag]
    }
}
