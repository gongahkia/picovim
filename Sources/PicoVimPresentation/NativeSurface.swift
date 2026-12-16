/// A part of PicoVim's native interface that stands in for something Neovim
/// or a plugin already does. Every one is optional: switched off, PicoVim
/// releases its shortcut to Neovim and the user's own setup takes over.
package enum NativeSurface: String, CaseIterable, Sendable {
    case notifications
    case packages

    package var title: String {
        switch self {
        case .notifications: "Notifications and progress"
        case .packages: "Packages"
        }
    }

    /// What switching it off gives back, in one line.
    package var detail: String {
        switch self {
        case .notifications: "Toasts and title-bar progress. Off: vim.notify draws in the grid as usual."
        case .packages: "lazy.nvim, vim.pack and mason in one panel (⇧⌘X). Off: use :Lazy and :Mason."
        }
    }
}
