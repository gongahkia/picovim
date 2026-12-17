# Plugins in PicoVim

PicoVim runs your own Neovim with your own configuration, so your plugins load exactly as they do in a terminal. On top of that, PicoVim draws some things natively, as a Mac app would. Every native surface has a switch in **Settings ▸ Native UI**, your own key mappings win over PicoVim's shortcuts, and where you installed a plugin for the same job, PicoVim steps aside for it.

This page answers three questions for each popular plugin: does it work, what does PicoVim add on top, and what does PicoVim switch off for it. "Tested" means an automated test drives the plugin at a pinned revision inside PicoVim, in both tab modes; see [plugin compatibility](testing.md#plugin-compatibility) for exactly what each test does.

## Plugins PicoVim builds on

These keep working as usual; PicoVim adds a native view of the same state.

| Plugin | Works | PicoVim adds | Notes |
| --- | --- | --- | --- |
| lazy.nvim, `vim.pack` | Tested | **Packages** (⇧⌘X): loaded, on-demand, failed and outdated plugins, with Check, Update All, Sync and Clean | `:Lazy` still opens as usual |
| mason.nvim | Tested | Mason's tools in **Packages** | `:Mason` still opens as usual |
| gitsigns.nvim | Tested | **Source Control** diffs through gitsigns, change marks on the **scrollbar** | Line blame steps aside when gitsigns' `current_line_blame` is on |
| vim-fugitive, diffview.nvim, lazygit.nvim | Tested | **Source Control** (⌃⌘G) next to them: changed files, stage, unstage, commit | They keep their own commands |
| nvim-dap, nvim-dap-ui | Tested | A **debug toolbar** while a session runs, calling nvim-dap's own step functions | dap-ui's panels still open in the grid |
| nvim-tree, Neo-tree, Oil | Tested | A native **sidebar** (⌘B) beside them | With the sidebar off, ⌘B goes to your mapping |
| nvim-lspconfig, built-in LSP | Tested | **Problems**, **Go to Symbol**, **Find References**, **Call Hierarchy**, **Rename** and **Code Actions** as native panels, breadcrumbs | Neovim's LSP client does the work |
| bufferline.nvim, a custom `tabline` | Tested | Nothing: they replace PicoVim's native tab strips | PicoVim's strips come back when the custom tabline goes |

## Plugins PicoVim steps aside for

When one of these is loaded, the matching native surface turns itself off, so the two never draw over each other.

| Plugin | Works | Native surface that steps aside |
| --- | --- | --- |
| nvim-notify, noice.nvim | Tested | Native notification toasts (noice also keeps the command line and messages) |
| fidget.nvim, noice.nvim | Tested | Progress in the title bar |
| satellite.nvim, nvim-scrollbar, nvim-scrollview | Tested, including loaded late | The native scrollbar's markers |
| persistence.nvim, auto-session, possession.nvim, mini.sessions | Tested, including loaded late | Reopening the last session per folder (also for your own `SessionLoadPost` autocommand) |
| nvim-navic, barbecue, dropbar (any window with its own `winbar`) | barbecue and dropbar tested | Breadcrumbs in the file strip |
| git-blame.nvim, gitsigns' `current_line_blame` | Tested | Line blame in the title bar |

"Loaded late" means the test loads the plugin after PicoVim's surface is already running, as lazy.nvim does on an event, and the surface still steps aside. If you ever see PicoVim draw something a plugin already draws, turn the surface off in Settings and please report it.

The native Markdown preview opens only when you ask (⇧⌘V), in its own panel, so it sits happily beside markdown-preview.nvim, peek.nvim and render-markdown.nvim, which are tested loading with it.

## Plugins that simply work

These run unchanged, with no native surface involved. Each is tested.

- **Finding:** Telescope, fzf-lua, Snacks picker, flash.nvim
- **Completion and snippets:** nvim-cmp, blink.cmp, LuaSnip with friendly-snippets
- **Editing:** nvim-autopairs, Comment.nvim, conform.nvim, nvim-treesitter
- **Looks:** lualine, indent-blankline, todo-comments, catppuccin, tokyonight, kanagawa, gruvbox, rose-pine, nord, transparent.nvim
- **Lists and keys:** trouble.nvim, which-key
- **Everything else tested:** toggleterm, zen-mode, twilight, undotree, vim-markdown

## Coming

Native views planned on top of plugins include pickers for Telescope, fzf-lua and Snacks, Harpoon's pinned files as tabs, Trouble's views inside Problems, a commit composer for Neogit and fugitive, debug variables and call stack for nvim-dap, and lualine as a native status bar. The full list, with core Neovim surfaces too, is in the [running to-do](native-ui.md#running-to-do-17-december-2026).
