# Plugins in PicoVim

PicoVim runs your own Neovim with your own configuration, so your plugins load exactly as they do in a terminal. On top of that, PicoVim draws some things natively, as a Mac app would. Every native surface has a switch in **Settings ▸ Native UI**, your own key mappings win over PicoVim's shortcuts, and where you installed a plugin for the same job, PicoVim steps aside for it.

This page answers three questions for each popular plugin: does it work, what does PicoVim add on top, and what does PicoVim switch off for it. "Tested" means an automated test drives the plugin at a pinned revision inside PicoVim, in both tab modes; see [plugin compatibility](testing.md#plugin-compatibility) for exactly what each test does. Surfaces marked *off by default* change how the editor looks, so you turn them on in Settings.

## Plugins PicoVim builds on

These keep working as usual; PicoVim adds a native view of the same state, and every action goes through the plugin's own functions.

| Plugin | Works | PicoVim adds | Notes |
| --- | --- | --- | --- |
| lazy.nvim, vim-plug, `vim.pack` | Tested | **Packages** (⇧⌘X): loaded, on-demand, failed and outdated plugins, with Check, Update All, Sync and Clean | `:Lazy` and vim-plug's commands still open as usual. Clean names what it deletes and asks first |
| mason.nvim | Tested | Mason's tools in **Packages**; **Language Servers** (⌃⌘L) shows the servers it installed running | `:Mason` still opens as usual |
| Telescope, Snacks picker, mini.pick | Tested | **Native pickers**: the prompt as a search field, the results and the preview in a Mac panel | The plugin still finds, sorts and acts, so your mappings in the prompt run, Normal mode's too. Best results come first, and Snacks' explorer keeps its own look |
| which-key | Tested | A native **key hints** panel for the keys which-key shows | which-key still reads the keys |
| Harpoon 1 and 2 | Tested | **Harpoon** (⌥⌘P): the pinned files in a list to open, reorder and unpin | Harpoon keeps the list |
| trouble.nvim | Tested | A **Trouble** section in **Problems** with your own Trouble modes | `:Trouble` still opens as usual |
| todo-comments.nvim | Tested | Its keywords and colours in **Problems ▸ TODOs** | Without it, TODOs uses the common keywords |
| gitsigns.nvim, vim-gitgutter, mini.diff | Tested | **Source Control** diffs through gitsigns; change marks on the **scrollbar** with Stage and Reset | Line blame steps aside when gitsigns' `current_line_blame` is on |
| vim-fugitive, diffview.nvim, lazygit.nvim | Tested | **Source Control** (⌃⌘G) next to them: changed files, stage, unstage, a commit composer with Amend, history | They keep their own commands, and fugitive's `:Git blame` shows as native rows; bare `:Git` can open Source Control instead |
| nvim-dap, nvim-dap-ui | Tested | A **debug toolbar** while a session runs, and **Variables and Call Stack** (⇧⌘Y) | dap-ui's panels still open in the grid |
| neotest | Tested | **Tests** (⌃⌘T): every test with its result; run, stop, output and go to a test | neotest finds and runs the tests; a test shows its result once its file is open |
| conform.nvim | Tested | **Format Document** (⌥⇧⌘F) calls conform's `format()` | Without conform, the language server formats |
| lualine.nvim, vim-airline, lightline, mini.statusline | Tested | Its status line drawn as a **native status bar**, with menus for encoding, line endings and language | The plugin still decides what each section says |
| Oil | Tested | Its folders as a **native list** with file icons and your columns, and a loading spinner | Oil keeps the keyboard; its text returns while you edit names |
| nvim-tree, Neo-tree, NERDTree | Tested | Their trees as **native rows** with file icons, Git marks and what is cut, copied or unsaved, and a native **sidebar** (⌘B) beside them | With the sidebar off, ⌘B goes to your mapping |
| nvim-cmp, blink.cmp, coc.nvim, Neovim's own popup menu | Tested | A native **completion menu**, with documentation beside it | The plugin still filters, chooses and runs your mappings |
| zen-mode.nvim | Tested | **Zen mode** (⌃⌘Z): the file alone, centred | Your width, options and callbacks apply |
| avante.nvim, CodeCompanion, CopilotChat | avante tested | Replies as formatted text while another window has the keyboard | Enter the window for the plugin's own text and keys |
| nvim-lspconfig, built-in LSP | Tested | **Problems**, **Go to Symbol**, **Find References**, **Call Hierarchy**, **Rename**, **Code Actions** with a lightbulb, **Quick Info** and **Language Servers** as native panels, breadcrumbs | Neovim's LSP client does the work |
| bufferline.nvim, a custom `tabline` | Tested | Nothing: they replace PicoVim's native tab strips | PicoVim's strips come back when the custom tabline goes |

## Plugins PicoVim steps aside for

When one of these is loaded, the matching native surface turns itself off, so the two never draw over each other.

| Plugin | Works | Native surface that steps aside |
| --- | --- | --- |
| nvim-notify, noice.nvim | Tested | Native notification toasts (noice also keeps the command line and messages) |
| fidget.nvim, noice.nvim | Tested | Progress in the title bar |
| satellite.nvim, nvim-scrollbar, nvim-scrollview | Tested, including loaded late | The native scrollbar's markers |
| neominimap.nvim, mini.map | Tested, loaded late | The **minimap** (*off by default*) |
| tiny-inline-diagnostic.nvim, lsp_lines, Neovim's own `virtual_text` or `virtual_lines` | tiny-inline-diagnostic tested, loaded late | **Diagnostic callouts** (*off by default*) |
| nvim-lightbulb | Tested, loaded late | The code-action **lightbulb** |
| nvim-treesitter-context | Tested, loaded late | The **sticky scope header** (*off by default*) |
| indent-blankline.nvim | Tested | **Indent guides** (*off by default*) |
| nvim-colorizer.lua, mini.hipatterns | Tested, loaded late | **Colour previews** (*off by default*) |
| toggleterm.nvim | Tested | The **terminal drawer**: ⌃` calls toggleterm's own toggle and no native bar is drawn |
| persistence.nvim, auto-session, possession.nvim, mini.sessions | Tested, including loaded late | Reopening the last session per folder (also for your own `SessionLoadPost` autocommand) |
| nvim-navic, barbecue, dropbar (any window with its own `winbar`) | barbecue and dropbar tested | Breadcrumbs in the file strip |
| git-blame.nvim, gitsigns' `current_line_blame` | Tested | Line blame in the title bar |

"Loaded late" means the test loads the plugin after PicoVim's surface is already running, as lazy.nvim does on an event, and the surface still steps aside. If you ever see PicoVim draw something a plugin already draws, turn the surface off in Settings and please report it.

The native Markdown preview opens only when you ask (⇧⌘V), in its own panel, so it sits happily beside markdown-preview.nvim, peek.nvim and render-markdown.nvim, which are tested loading with it.

## Plugins that simply work

These run unchanged, with no native surface involved. Each is tested.

- **Finding:** fzf-lua (it runs the `fzf` program in a terminal, so its results never reach PicoVim for a native panel), flash.nvim
- **Snippets:** LuaSnip with friendly-snippets
- **Editing:** nvim-autopairs, Comment.nvim, nvim-treesitter
- **Looks:** catppuccin, tokyonight, kanagawa, gruvbox, rose-pine, nord, transparent.nvim
- **Everything else tested:** zen-mode (drawn by PicoVim's **Zen mode** while that is on), twilight, undotree (`:UndotreeToggle` can open **Undo History**), vim-markdown

## Native surfaces without a plugin

Some native surfaces need no plugin at all, and work from Neovim itself: the right-click menu, undo history, marks and registers, the recent files and jumps switcher, spelling, the folding gutter, file status in each split's strip, the terminal drawer, and, *off by default*, the native command line, messages and dialogs. The full list, with what each reads from Neovim, is in the [native UI notes](native-ui.md#running-to-do-17-december-2026).
