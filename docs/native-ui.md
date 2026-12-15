# Native UI for plugins

The owner decided on 16 December 2026 that PicoVim builds native interfaces for widely used plugins where a GUI does clearly better than text drawn in the grid. This is product work, not an experiment. It follows the [plugin queue](plugins.md), which first confirmed that every common plugin works unchanged.

## Rules

- **The plugin stays the source of truth.** Native UI reads state through each plugin's public Lua API and acts by calling the plugin's own functions. It never edits plugin files, lockfiles or the user's configuration.
- **The plugin's own UI stays available.** `:Lazy`, `:Mason`, nvim-notify, noice and `:Trouble` keep working. Native UI is an extra way in, not a replacement that hides them.
- **Missing plugins mean a missing section, not an error.** Every query is guarded with `pcall`. Without lazy.nvim, mason or `vim.pack`, that part of the panel says so.
- **Read-only observers.** Queries return snapshots and change nothing. The one exception is notifications: PicoVim wraps `vim.notify` only while it is still Neovim's own function, and the wrapper calls the original. A configured nvim-notify or noice is left alone.
- **Keyboard first.** Each surface opens from the command palette and a menu shortcut, moves with the arrow keys and closes with Escape. Reduce Motion is respected.
- **Portable state, native views.** Snapshot parsing and list models live in `PicoVimCore` and `PicoVimPresentation` with tests on Linux and Mac. AppKit stays in `PicoVimApp` and `PicoVimMac`.

## Surfaces, in build order

| Surface | Replaces the need for | Opens with | Data | Actions |
| --- | --- | --- | --- | --- |
| Packages (built 16 December 2026) | `:Lazy`, `:Mason`, `vim.pack` buffers | ⇧⌘X, palette "Packages" | lazy plugins (loaded, lazy, updates, working, errors), `vim.pack` plugins, mason tools (installed, versions, installing) | Check, Update all, Sync, Clean, per-plugin Update; mason Install, Update, Uninstall |
| Notifications and progress | nvim-notify, fidget | Automatic | `vim.notify` while it is the stock function; `LspProgress` (0.10+) | Dismiss, click to open messages |
| Problems | trouble.nvim's diagnostics list | ⇧⌘M, palette "Problems" | `vim.diagnostic.get()` on `DiagnosticChanged` | Jump to the diagnostic, filter by severity and file |
| Go to File | Telescope and fzf-lua's file pickers | ⌘P, palette "Go to File" | `git ls-files`, else `rg --files`, else `vim.fs.dir`, in Neovim's working directory; listed buffers; `v:oldfiles` | Open in the current window, a split or a new workspace |

Not planned: which-key. A native hint panel needs the keys Neovim is waiting on, which the UI protocol does not expose, and which-key's own popup already works in PicoVim.

## Done means

A surface is done when its snapshot or observer has live tests against a real Neovim (with stub modules where the plugin needs a network), its model has unit tests, the view has been checked on the MacBook with screenshots or pixel reads, the palette and menu reach it, and [product](product.md), [architecture](architecture.md) and the [handoff](handoff.md) describe it.
