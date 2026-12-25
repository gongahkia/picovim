/// A part of PicoVim's native interface that stands in for something Neovim
/// or a plugin already does. Every one is optional: switched off, PicoVim
/// releases its shortcut to Neovim and the user's own setup takes over.
package enum NativeSurface: String, CaseIterable, Sendable {
    case notifications
    case problems
    case find
    case findInFiles
    case goToFile
    case symbols
    case references
    case sidebar
    case breadcrumbs
    case scrollbar
    case sessions
    case drops
    case markdownPreview
    case blame
    case contextMenu
    case undoHistory
    case formatDocument
    case languageCommands
    case prompts
    case packages
    case sourceControl
    case debugToolbar
    case pickers
    case marks
    case switcher
    case spelling
    case harpoon
    case tests
    case terminalDrawer
    case debugPanels
    case quickInfo
    case languageServers
    case fileStatus
    case folding
    case folderList
    case chats
    case completion
    case markdownOutline
    case zenMode
    case pluginCommands
    case lightbulb
    case stickyScope
    case indentGuides
    case colorPreviews
    case statusBar
    case diagnosticCallouts
    case minimap
    case keyHints
    case commandLine
    case messages
    case dialogs
    case numberedPrompts
    case help

    /// Surfaces that decorate the text or change how prompts are answered, so
    /// they start off.
    package static let optIn: Set<NativeSurface> = [
        .dialogs, .stickyScope, .indentGuides, .colorPreviews, .diagnosticCallouts, .minimap, .pluginCommands,
    ]

    package var title: String {
        switch self {
        case .notifications: "Notifications and progress"
        case .problems: "Problems"
        case .find: "Find bar"
        case .findInFiles: "Find in Files"
        case .goToFile: "Go to File"
        case .symbols: "Go to Symbol"
        case .references: "Find References and Call Hierarchy"
        case .sidebar: "Sidebar with Files and Outline"
        case .breadcrumbs: "Breadcrumbs"
        case .scrollbar: "Scrollbar with markers"
        case .sessions: "Reopen the last session per folder"
        case .drops: "Drop files and folders"
        case .markdownPreview: "Markdown preview"
        case .blame: "Line blame"
        case .contextMenu: "Right-click menu"
        case .undoHistory: "Undo history"
        case .formatDocument: "Format Document"
        case .languageCommands: "Code Actions and Rename"
        case .prompts: "Native menus for vim.ui"
        case .packages: "Packages"
        case .sourceControl: "Source Control"
        case .debugToolbar: "Debug toolbar"
        case .pickers: "Native pickers"
        case .marks: "Marks and Registers"
        case .switcher: "Recent files and jumps switcher"
        case .spelling: "Spelling panel"
        case .harpoon: "Harpoon panel"
        case .tests: "Tests panel"
        case .terminalDrawer: "Terminal drawer"
        case .debugPanels: "Debug variables and call stack"
        case .quickInfo: "Quick Info"
        case .languageServers: "Language Servers panel"
        case .fileStatus: "File status in file strips"
        case .folding: "Folding gutter"
        case .folderList: "File lists and trees"
        case .chats: "AI chats"
        case .completion: "Completion menu"
        case .markdownOutline: "Markdown headings in Outline"
        case .zenMode: "Zen mode"
        case .pluginCommands: "Plugin commands open PicoVim's panels"
        case .lightbulb: "Code-action lightbulb"
        case .stickyScope: "Sticky scope header"
        case .indentGuides: "Indent guides"
        case .colorPreviews: "Colour previews"
        case .statusBar: "Native status bar"
        case .diagnosticCallouts: "Diagnostic callouts"
        case .minimap: "Minimap"
        case .keyHints: "which-key panel"
        case .commandLine: "Native command line"
        case .messages: "Native messages"
        case .dialogs: "Prompts as dialogs"
        case .numberedPrompts: "Numbered lists and file recovery"
        case .help: "Search Neovim Help"
        }
    }

    /// What switching it off gives back, in one line.
    package var detail: String {
        switch self {
        case .notifications: "Toasts and title-bar progress. Off: vim.notify draws in the grid as usual."
        case .findInFiles: "Search the project with ripgrep (⇧⌘F); replace into unsaved buffers. Off: use :grep."
        case .references:
            "Every use of a symbol (⇧⌘R) and its callers and callees (⌃⌘H). Off: those keys go to your mappings."
        case .sidebar:
            "Project files with Git marks and the current file's symbols (⌘B). Off: ⌘B goes to your mappings, such as nvim-tree."
        case .breadcrumbs:
            "The symbol path at the cursor in the file strip, each part a menu. Off, or with a winbar of your own: nothing is added."
        case .scrollbar:
            "A thin bar per window marking diagnostics, search matches and Git changes from gitsigns, vim-gitgutter or mini.diff; drag to scroll. Off, or with satellite.nvim or nvim-scrollbar: nothing is drawn."
        case .formatDocument:
            "Formats the current file (⌥⇧⌘F) with conform.nvim when loaded, otherwise the language server. Off: ⌥⇧⌘F goes to your mappings."
        case .undoHistory:
            "Every state of the current file's undo history, branches included (⌥⌘Z); step through to see each one. Off: ⌥⌘Z goes to your mappings."
        case .contextMenu:
            "Neovim's own right-click menu, with your and plugins' items, spelling suggestions and language actions, as a Mac menu. Off, with 'mousemodel' extend or a <RightMouse> mapping: the click goes to Neovim."
        case .blame:
            "Who last changed the current line, in the title bar; click for the commit. Off, or with gitsigns' or git-blame.nvim's line blame: nothing is shown."
        case .markdownPreview:
            "A rendered preview of the current Markdown file beside the editor (⇧⌘V), following its scroll. Off: ⇧⌘V goes to your mappings."
        case .drops:
            "Files dropped on a split open there (Option: in a new split); folders open in a new window. Off: drops are refused."
        case .sessions:
            "Opening a folder with no files reopens its files and splits from last time. Off, or with persistence.nvim, auto-session or possession: untouched."
        case .symbols:
            "Outline and project symbols from the language server (⇧⌘O, ⌘T). Off: those keys go to your mappings."
        case .languageCommands: "⌘. runs vim.lsp.buf.code_action() and ⌥⌘R rename(). Off: use your own mappings."
        case .prompts:
            "vim.ui.select as a menu and vim.ui.input as a field at the cursor, while Neovim's own are in place. Off: they draw in the grid."
        case .goToFile: "Fuzzy-open a file, recent first (⌘P). Off: ⌘P goes to your mappings, such as Telescope."
        case .find: "⌘F, ⌥⌘F and ⌘G through Neovim's own search. Off: those keys go to your mappings."
        case .problems:
            "Diagnostics, quickfix and location lists (⇧⌘M), with title-bar counts. Off: use :copen and :lopen."
        case .sourceControl:
            "Changes, staging and commits (⌃⌘G), with hunk buttons through gitsigns, vim-gitgutter or mini.diff. Off: use fugitive, neogit or :!git."
        case .debugToolbar: "Continue and step buttons while nvim-dap runs. Off: use your dap mappings or nvim-dap-ui."
        case .packages:
            "lazy.nvim, vim-plug, vim.pack and mason in one panel (⇧⌘X). Off: use :Lazy, :PlugStatus and :Mason."
        case .keyHints:
            "which-key's list of the keys that can follow, drawn natively at the bottom of the window; click an entry to type it. which-key still reads every key, so Escape, Backspace and your own which-key settings work as before. Off: which-key's own popup."
        case .chats:
            "Conversations in avante.nvim, codecompanion.nvim and CopilotChat.nvim as formatted text while the cursor is elsewhere, such as in avante's prompt. Click one, or move into it, for its own text and keys. Off: they draw in the grid."
        case .folderList:
            "Oil's folders, NERDTree, nvim-tree, neo-tree and fugitive's :Git blame as native rows, with file icons, triangles, Git letters and your Oil columns, and a spinner while Oil loads. Your keys still go to the plugin; its text returns in Visual mode and while you edit names in Oil, until you save. Off: the plugins draw in the grid."
        case .completion:
            "The menus and documentation of nvim-cmp, blink.cmp and coc.nvim, and Neovim's own completion menu, drawn natively beside the text and on PicoVim's command line; click an item to accept it. Your sources, snippets and mappings stay in charge. Off: they draw in the grid."
        case .markdownOutline:
            "Without a language server, a Markdown file's headings fill the sidebar's Outline, Go to Symbol and breadcrumbs. Off: those stay empty for Markdown."
        case .zenMode:
            "⌃⌘Z, or :ZenMode with zen-mode.nvim, shows the current file alone and centred, with strips, sidebar and indicators hidden. The plugin's width, options and twilight still apply. Off: ⌃⌘Z goes to your mappings and :ZenMode opens its own windows."
        case .pluginCommands:
            ":UndotreeToggle opens Undo History, and :Git without arguments Source Control, so your own keys for them do too. Off, or with that panel off: the plugins open their own."
        case .folding:
            "Triangles beside every fold, from Tree-sitter, LSP, indent, markers or manual folds; click to fold or unfold, Option-click for the folds inside too. PicoVim sets 'foldcolumn' to 1 in windows with folds and draws its triangles there. Off, or where you set 'foldcolumn' or 'statuscolumn' yourself (statuscol.nvim): Neovim's own column."
        case .minimap:
            "The shape of the whole file beside the scrollbar, with the part in view and the cursor's line; click or drag to scroll. It appears only where the lines in view leave room, so it never covers text. Off, or with neominimap or mini.map loaded: nothing is drawn."
        case .diagnosticCallouts:
            "A rounded note at the end of each line with diagnostics, in the severity's colour, as Xcode shows them; click it for every message on the line. Hidden while you type. Off, with Neovim's own virtual text or virtual lines turned on, or with lsp_lines or tiny-inline-diagnostic loaded: nothing is drawn."
        case .statusBar:
            "With lualine, vim-airline, lightline or mini.statusline, each status line is drawn as a native bar over its own row: the plugin's sections as rounded segments in its colours, in the system font. Click the encoding, line endings or language for the same menus as the file strip. Your status line options are left as they are. Off, or without one of them: Neovim draws the status line."
        case .colorPreviews:
            "A bar in the colour under each hex colour, and under CSS colour names in CSS-like files; ⌘-click one to edit it with the Mac colour picker. Off, or with nvim-colorizer or mini.hipatterns loaded: nothing is drawn."
        case .indentGuides:
            "Thin lines at each indent level, drawn natively so they stay crisp and take no columns; blank lines inside a block keep its guides. Never drawn over text or a float. Off, or with indent-blankline loaded: nothing is drawn."
        case .stickyScope:
            "At the top of each split, the functions and classes its top line sits inside, from Tree-sitter, over the first rows as nvim-treesitter-context does; click one to go there. Never covers the cursor's row. Off, or with treesitter-context loaded: nothing is drawn."
        case .lightbulb:
            "A lightbulb at the left of the line when its language server offers code actions there; click it for the actions. Asks once each time the cursor rests on a new line or after an edit. Off, or with nvim-lightbulb loaded: nothing is drawn."
        case .fileStatus:
            "Encoding, line endings, indent and language at the right of each split's file strip, each a menu that sets that option for the split's file. Off, or without file strips: nothing is added."
        case .commandLine:
            "`:`, `/`, `?` and input() in a field at the top of the window; keys still go to Neovim, so history, completion, mappings and live previews work. Off, or with noice or ui2: Neovim draws it."
        case .messages:
            "Messages, errors and warnings appear as toasts, long output and :messages open in a panel, and a banner tells you when a long command finishes in the background. No more Press ENTER. Off, or with noice or ui2: Neovim draws them."
        case .dialogs:
            "With native messages on, confirm(), Save changes?, swap-file and file-changed prompts open as a sheet with a button per choice. Off: answer them at the native command line."
        case .languageServers:
            "⌃⌘L lists Neovim's language servers with their files and capabilities, and restarts or stops them. Off: use :checkhealth vim.lsp or :LspInfo."
        case .quickInfo:
            "⌃⌘I shows the diagnostics, signature help and LSP hover at the cursor in a popover. It never opens by itself, so K, noice and signature plugins keep working."
        case .debugPanels:
            "A paused nvim-dap session's variables and frames (⇧⌘Y), read from nvim-dap. Off, or while nvim-dap-ui's panels are open: use dap-ui or dap.ui.widgets."
        case .terminalDrawer:
            "⌃` opens a terminal along the bottom of the tab and hides it again, with its process still running; a native bar on its status line switches between terminals, starts a new one and closes one. The terminals are Neovim's own. With toggleterm installed, ⌃` is toggleterm's toggle and no bar is drawn. Off: ⌃` goes to your mappings."
        case .tests:
            "neotest's tests in a list (⌃⌘T), with each one's result: Return runs the selection, ⌘R runs them all, ⌘. stops, ⌘O shows a test's output, double-click goes to it. neotest finds and runs them. Off: ⌃⌘T goes to your mappings."
        case .harpoon:
            "Harpoon's pinned files in a list (⌥⌘P): 1–9 opens, drag reorders, Delete unpins, ⌘D pins this file. Harpoon keeps the list. Off: ⌥⌘P goes to your mappings."
        case .numberedPrompts:
            "Where Neovim asks for a number (z=, :tselect, g], inputlist() and :browse oldfiles) a list you can filter, click or still answer by number; and a dialog when a file has a swap file from another session. Needs the native command line and messages. Off: Neovim lists them as text."
        case .help:
            "Every :help topic, Neovim's and your plugins', found as you type (⌥⌘/). Return opens it, ⌘Return beside the file. Off: ⌥⌘/ goes to your mappings; use :help."
        case .spelling:
            "Every misspelling in the file with Neovim's suggestions (⌘;); change, learn or ignore each. Off: ⌘; goes to your mappings; use ]s and z=."
        case .switcher:
            "Hold Control and press Tab to step through recent files and the jump list; let go to open. Off, or with <C-Tab> mapped: the key goes to Neovim."
        case .marks:
            "What each mark and register holds (⌥⌘'); and where the file was changed; jump to a mark or change, or put a register. Off: ⌥⌘' goes to your mappings; use :marks, :registers and :changes."
        case .pickers:
            "Telescope's, Snacks' and mini.pick's results in a native list with their preview; the plugin's sources, actions and your mappings stay in charge. fzf-lua stays in the grid. Off: pickers draw in the grid."
        }
    }
}
