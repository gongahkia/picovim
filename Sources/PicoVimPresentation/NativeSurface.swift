/// A part of PicoVim's native interface that stands in for something Neovim
/// or a plugin already does. Every one is optional: switched off, PicoVim
/// releases its shortcut to Neovim and the user's own setup takes over.
package enum NativeSurface: String, CaseIterable, Sendable {
    case notifications
    case problems
    case find
    case packages

    package var title: String {
        switch self {
        case .notifications: "Notifications and progress"
        case .problems: "Problems"
        case .find: "Find bar"
        case .packages: "Packages"
        }
    }

    /// What switching it off gives back, in one line.
    package var detail: String {
        switch self {
        case .notifications: "Toasts and title-bar progress. Off: vim.notify draws in the grid as usual."
        case .find: "⌘F, ⌥⌘F and ⌘G through Neovim's own search. Off: those keys go to your mappings."
        case .problems: "Diagnostics and quickfix in one panel (⇧⌘M), with title-bar counts. Off: use :copen."
        case .packages: "lazy.nvim, vim.pack and mason in one panel (⇧⌘X). Off: use :Lazy and :Mason."
        }
    }
}
