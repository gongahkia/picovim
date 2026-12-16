/// A part of PicoVim's native interface that stands in for something Neovim
/// or a plugin already does. Every one is optional: switched off, PicoVim
/// releases its shortcut to Neovim and the user's own setup takes over.
package enum NativeSurface: String, CaseIterable, Sendable {
    case notifications
    case problems
    case find
    case findInFiles
    case goToFile
    case packages
    case sourceControl
    case debugToolbar

    package var title: String {
        switch self {
        case .notifications: "Notifications and progress"
        case .problems: "Problems"
        case .find: "Find bar"
        case .findInFiles: "Find in Files"
        case .goToFile: "Go to File"
        case .packages: "Packages"
        case .sourceControl: "Source Control"
        case .debugToolbar: "Debug toolbar"
        }
    }

    /// What switching it off gives back, in one line.
    package var detail: String {
        switch self {
        case .notifications: "Toasts and title-bar progress. Off: vim.notify draws in the grid as usual."
        case .findInFiles: "Search the project with ripgrep (⇧⌘F); replace into unsaved buffers. Off: use :grep."
        case .goToFile: "Fuzzy-open a file, recent first (⌘P). Off: ⌘P goes to your mappings, such as Telescope."
        case .find: "⌘F, ⌥⌘F and ⌘G through Neovim's own search. Off: those keys go to your mappings."
        case .problems: "Diagnostics and quickfix in one panel (⇧⌘M), with title-bar counts. Off: use :copen."
        case .sourceControl:
            "Changes, staging and commits (⌃⌘G), with gitsigns hunks. Off: use fugitive, neogit or :!git."
        case .debugToolbar: "Continue and step buttons while nvim-dap runs. Off: use your dap mappings or nvim-dap-ui."
        case .packages: "lazy.nvim, vim.pack and mason in one panel (⇧⌘X). Off: use :Lazy and :Mason."
        }
    }
}
