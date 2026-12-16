# Native UI

The owner decided on 16 December 2026 that PicoVim builds native interfaces where a GUI does clearly better than text drawn in the grid. This is product work, not an experiment. It follows the [plugin queue](plugins.md), which first confirmed that the common plugins work unchanged, so nothing here exists to work around a broken plugin.

Native UI comes in two buckets:

1. **Core Neovim operations.** Things every Neovim does without plugins: messages, progress, diagnostics, search, replace, finding files. The native view drives Neovim's own commands, so the user's options and mappings (`ignorecase`, `grepprg`, `inccommand` and so on) still apply and the buffer stays the editor.
2. **Popular plugins.** A plugin earns a native surface when many people use it and it manages state outside the buffer (packages, Git, a debugger) that a panel shows better than a split. The plugin stays in charge.

## Rules

- **Every surface is optional.** Each one has a switch in **Settings ▸ Native UI**. Switched off, its menu item goes away, its shortcut goes to Neovim as `<D-…>` for the user's own mappings, and Neovim or the plugin does the job exactly as in a terminal. A ⌘ key reaches PicoVim only when an enabled menu item owns it (`MenuKeys`), so there is no hidden list of captured keys.
- **Your mapping wins.** When Neovim starts and whenever a window becomes key, PicoVim asks which of its menu shortcuts you mapped (`maparg` in Normal, Visual and Insert mode). Those keys go to Neovim, so `<D-p>` mapped to Telescope keeps opening Telescope even with Go to File on, and the menu item still works with the mouse.
- **Neovim and the plugin stay the source of truth.** Native UI reads state through public Lua APIs and events, and acts by calling Neovim's or the plugin's own functions. It never edits plugin files, lockfiles or the user's configuration.
- **The existing UI stays available.** `:Lazy`, `:Mason`, `:messages`, nvim-notify, noice, fidget and `:Trouble` keep working. Native UI is an extra way in, not a replacement that hides them.
- **Defer to what the user configured.** Where a native surface overlaps a plugin the user installed for the same job, the plugin wins: PicoVim's notifications stand aside for nvim-notify and noice, and its progress for fidget and noice.
- **Missing plugins mean a missing section, not an error.** Every query is guarded with `pcall`. Without lazy.nvim, mason or `vim.pack`, that part of the panel says so.
- **Read-only observers.** Queries return snapshots and change nothing. The one exception is notifications: PicoVim replaces `vim.notify` only while it is still Neovim's own function, and only while the setting is on.
- **No protocol takeover.** PicoVim keeps `ext_linegrid` and `ext_tabline` only. `ext_messages`, `ext_cmdline` and `ext_popupmenu` would compete with noice, nvim-cmp and blink.cmp, which already replace those for many users, and would move hit-enter and command-line behaviour out of Neovim. Native UI listens to events instead.
- **Keyboard first.** Each panel opens from the command palette and a menu shortcut, moves with the arrow keys and closes with Escape. Reduce Motion is respected.
- **Portable state, native views.** Snapshot parsing, observers and list models live in `PicoVimCore` and `PicoVimPresentation` with tests on Linux and Mac. AppKit stays in `PicoVimApp` and `PicoVimMac`.

## When something earns a native surface

All four must hold:

1. **Many people meet it.** A core operation, or a plugin near the top of [dotfyle's usage ranking](plugins.md#how-the-order-is-set).
2. **The grid version has a known pain.** It interrupts (a multi-line message that waits for Enter), hides (LSP progress has no default display), or makes you hunt (a quickfix list you read line by line).
3. **A GUI clearly does better.** Glanceable state, lists you scan and act on, or a Mac convention people reach for without thinking (⌘F, ⌘G).
4. **It works through a public API** without replacing behaviour the user chose.

## Bucket 1: core Neovim operations

| Surface | Neovim feature | The pain in the grid | How PicoVim does it | Decision |
| --- | --- | --- | --- | --- |
| Notifications and progress | `vim.notify`, the `Progress` event (0.12), `LspProgress` (0.10) | A multi-line notification waits for Enter; a later message overwrites an earlier one; LSP progress shows nothing by default | Replace the stock `vim.notify` (setting, on by default); listen to `Progress` and `LspProgress` | **Built 16 December 2026** |
| Problems | `vim.diagnostic`, quickfix and location lists | One diagnostic at a time; lists read line by line | `vim.diagnostic.get()` on `DiagnosticChanged`, `getqflist()` on `QuickFixCmdPost`; jump with Neovim's own commands | **Built 16 December 2026**. The location list of the window being edited is a third section, jumped with `:ll` |
| Find bar | `/` and `?`, `searchcount()`, `:s` with `inccommand` | No match count by default; ⌘F does nothing | Feed the search through Neovim so `ignorecase`, `smartcase` and `hlsearch` apply; show "3 of 17"; replace runs `:s` | **Built 16 December 2026** |
| Find in Files and replace | `:grep`, quickfix, `:cdo` | Results are a flat list; replacing across files means composing `:cdo s///` by hand, and `:grep` blocks the editor while it runs | Search with ripgrep (or `git grep`, `grep`) in PicoVim's process so Neovim never blocks; open matches through Neovim; **Open in Quickfix** hands results to Neovim; replace through `:cdo` with an expression replacement, leaving buffers modified and unsaved | **Built 16 December 2026**. Replace is literal-only because ripgrep and Vim regexes differ |
| Go to File | Buffers, `v:oldfiles`, files under the working directory | Without a picker plugin, `:e` with completion is all there is | List files with `rg --files` or `git ls-files` (so `.gitignore` applies), rank with a byte-level fuzzy matcher, recent first; open with `:edit` or `:vsplit` | **Built 16 December 2026**. A `<D-p>` mapping to Telescope, fzf-lua or Snacks keeps working |
| Go to Symbol | `textDocument/documentSymbol` and `workspace/symbol` through the built-in LSP client | Neovim has `vim.lsp.buf.document_symbol()`, which fills the location list, but no outline to filter and no project search without a picker plugin | Ask attached clients with `vim.lsp.buf_request_sync`, flatten nested symbols with their depth and container, filter the outline with the fuzzy matcher and ask the server again (150 ms debounce) for the project; jump with `vim.lsp.util.show_document` in the client's position encoding after `m'`, so `<C-o>` returns | **Built 16 December 2026** (⇧⌘O, ⌘T). Without a server that offers symbols, the panel says so |
| Code Actions and Rename | `vim.lsp.buf.code_action()` and `rename()`, which ask through `vim.ui.select` and `vim.ui.input` | The menu is a numbered list at the bottom of the grid; rename's field is the command line | ⌘. and ⌥⌘R call Neovim's own functions, so resolving, commands, edits and encodings stay Neovim's. PicoVim shows `vim.ui.select` and `vim.ui.input` natively for any caller, not only LSP | **Built 16 December 2026**. A menu at the cursor (1–9 pick) for up to 30 short items, a filterable list for longer ones, a field below the cursor for input. Only Neovim's own `vim.ui` functions are replaced: dressing.nvim, Snacks or telescope-ui-select keep theirs. Every request is answered, nil when dismissed, so no callback waits |

| Find References and Call Hierarchy | `vim.lsp.buf.references()`, `incoming_calls()` and `outgoing_calls()` | References land in the quickfix list without context; the call hierarchy is a flat numbered list, one level at a time | Ask each attached client in its own position encoding (`request_sync` per client), drop duplicates, read each line from the buffer or, for files that are not loaded, from disk once per file, and show matches grouped by file with the match highlighted. Call hierarchy items stay in Neovim under an id, so the server gets its own items back (with any `data` field) when a level is expanded | **Built 16 December 2026** (⇧⌘R, ⌃⌘H). Return on a caller opens the call site, on a callee or the root the definition; the context menu offers both. A server without one direction says so instead of failing |

| Sidebar with Files and Outline | `:Explore`, `:ls`, the location list from `vim.lsp.buf.document_symbol()` | A file list and an outline take a split and keyboard focus | A sidebar at the window's left edge that takes columns from the grid; Files from Go to File's index with Git marks, Outline from document symbols following the cursor | **Built 16 December 2026** (⌘B). File changes refuse anything under a buffer with unsaved changes |
| Breadcrumbs | Nothing built in; `winbar` with nvim-navic, barbecue or dropbar | Where you are in a long file is invisible | The symbol path at the cursor at the right of the current window's file strip, the outer parts shrinking first, each part a menu of its siblings that jumps through Neovim | **Built 16 December 2026**. Needs the file strip (Tabs: one strip per window); a window with its own `winbar` has no strip, so plugins that set one take over |

| Scrollbar with markers | None; satellite.nvim, nvim-scrollbar and nvim-scrollview draw one in the grid | The grid shows no position, and errors, matches and changes off screen are invisible | A 10-point bar over each window's right edge: the visible part as a thumb, the cursor line, and three lanes (gitsigns hunks, highlighted search matches up to 2000, diagnostics by severity) binned to twice the window's height. An observer (`WinScrolled`, `CursorMoved`, `DiagnosticChanged`, `GitSignsUpdate` and others, debounced) sends them by `rpcnotify`, recomputing marks only when they change. Dragging and clicking scroll through `winrestview`, moving the cursor into view as the mouse wheel does | **Built 16 December 2026**. Stands aside, drawing nothing, while satellite.nvim, nvim-scrollbar or nvim-scrollview is loaded |

| Reopen the last session per folder | `:mksession` and `-S`, by hand | Opening a project starts empty every time | On `VimLeavePre`, `:mksession!` with fixed `sessionoptions` (buffers, folder, folds, tabs, window sizes; never options or globals) into PicoVim's Application Support folder, one file per folder. A normal launch on a folder with no files and no `-c` or `+cmd` reopens it after `VimEnter`, only while nothing is open or edited, and says so in a notification | **Built 16 December 2026**. Stands aside while persistence.nvim, auto-session, possession or mini.sessions is loaded or listed in lazy.nvim, or an ungrouped `SessionLoadPost` autocommand exists |

Not native: the command line, the completion menu and the message area as a whole, for the protocol reasons above. The palette's `:` mode already gives a native command line.

## Bucket 2: popular plugins

| Plugins | Native surface | Why | Decision |
| --- | --- | --- | --- |
| lazy.nvim, Neovim's `vim.pack`, mason.nvim | [Packages](product.md#packages) | Installed, loading, failing and outdated state lives outside the buffer | **Built 16 December 2026** |
| Gitsigns, vim-fugitive, diffview, lazygit | Source Control: changed files, stage and unstage, commit | Repository state lives outside the buffer, and GUI users expect a changes list | **Built 16 December 2026** (⌃⌘G). File status, stage, unstage and commit run `git` in the repository holding Neovim's working directory. Diffs open in Vim's diff mode: through gitsigns' `diffthis` when the user set gitsigns up, otherwise against the index (or HEAD for a staged file) in a read-only buffer. Hunk buttons appear only when gitsigns is loaded and call its own functions. Nothing is discarded from the panel |
| nvim-dap with nvim-dap-ui | Debug toolbar: continue, step over, in and out, stop | Stepping is a run of single keys you must remember; dap-ui's panels stay in the grid | **Built 16 December 2026**. A bar appears while a session runs and calls nvim-dap's own functions; it follows sessions through nvim-dap's listeners (keyed per window, removed when switched off) and finds a lazily loaded nvim-dap with a one-second timer that stops once it is found. No function keys are claimed, so the user's dap mappings and nvim-dap-ui keep working |
| nvim-tree, Neo-tree, Oil | A file sidebar outside the grid | Familiar from other editors | **Built 16 December 2026** as the sidebar (⌘B): the grid gives up columns, and the sidebar is hidden until toggled. The plugins keep working in the grid, and with the surface off ⌘B goes to your mapping |
| Telescope, fzf-lua, Snacks picker | None | A native picker would replace pickers users configured, with their sources and actions | Not planned. Go to File covers the basic need |
| nvim-notify, noice, fidget | None | They are the user's choice of message UI | Not planned. PicoVim's own notifications stand aside for them |
| trouble.nvim | None beyond Problems | Problems reads the same diagnostics from Neovim | Not planned |
| packer.nvim | None | Its repository says it is unmaintained; lazy.nvim and `vim.pack` replaced it | Not planned |
| which-key | None | A hint panel needs the keys Neovim is waiting for, which the UI protocol does not expose, and which-key's popup works | Not planned |

Tabs are the earlier example of this kind of work: native workspace and file strips replace Neovim's own tabline through `ext_tabline`, with a custom `tabline` (bufferline) still taking priority.

## Next, in order

Planned on 16 December 2026, after the first thirteen surfaces were built. All five were built the same day; the measurements and distribution below remain. Each item keeps the rules above: a switch in Settings ▸ Native UI, the user's own mapping winning, Neovim or the plugin doing the work, and the grid version untouched when the surface is off. Shortcuts are proposals, checked against the menus when each item is built.

| # | Surface | Bucket | Why it earns a surface | How PicoVim would do it | Stands aside for |
| --- | --- | --- | --- | --- | --- |
| 1 | Find References and Call Hierarchy (⇧⌘R, ⌃⌘H): **built 16 December 2026** | 1 | `vim.lsp.buf.references()` drops every use into the quickfix list with no context; call hierarchy is a numbered list in the grid | Ask attached clients with `buf_request_sync` (`textDocument/references`, `callHierarchy/incomingCalls` and `outgoingCalls`), show results grouped by file with the line text like Find in Files, jump through `show_document`, and offer **Open in Quickfix** | A user mapping on those keys; Telescope's or Snacks' LSP pickers stay reachable from the user's own keys |
| 2 | Sidebar with Files and Outline (⌘B): **built 16 December 2026** | 1 | A file tree and a live outline are what GUI users look for first; in the grid they take a split and keyboard focus | One sidebar at the left of the window. The grid gives up columns and Neovim is resized, so nothing is drawn under it. Files lists the working directory as Go to File does (so `.gitignore` applies), marks Git status and the current file, and opens with `:edit` or `:vsplit`. Outline is Go to Symbol's document symbols, kept current on `LspNotify` and `CursorHold`, highlighting the symbol under the cursor. Arrow keys move, Return opens, Escape returns focus to the editor. New files are made as Neovim buffers (written on `:w`); rename and move happen on disk only when no buffer under the path has unsaved changes, then loaded buffers follow with `:file` and a reload; deleting moves to the Trash, asks first and refuses unsaved buffers | nvim-tree, Neo-tree and Oil keep working in the grid; the sidebar is hidden until toggled |
| 3 | Breadcrumbs in the file strip: **built 16 December 2026** | 1 | Where you are in a long file is invisible without a plugin | The symbol path at the cursor from document symbols, drawn in the existing native file strip, each part a menu of its siblings | A `winbar` set by the user or by nvim-navic, barbecue or dropbar |
| 4 | Scrollbar with markers: **built 16 December 2026** | 1, and gitsigns | The grid has no scroll position; errors, search matches and changes outside the view are invisible | An overlay scroller per window, fed by a `WinScrolled`, `CursorMoved` and `DiagnosticChanged` observer (`win_viewport` needs `ext_multigrid`, which the rules exclude). Marks show diagnostics, search matches (capped) and gitsigns hunks when gitsigns is loaded; dragging scrolls through Neovim | satellite.nvim, nvim-scrollbar |
| 5 | Reopen the last session per folder: **built 16 December 2026** | 1 | Neovim starts empty; Mac apps restore their windows | On quit, `:mksession` into PicoVim's own state folder, keyed by working directory; on a launch with a folder and no files, offer or restore it. Never when files are given | persistence.nvim, auto-session, possession and mini.sessions, or a `SessionLoadPost` the user already handles |

Not planned after this survey: native hover and signature help (Neovim's floats work and lsp_signature, noice and blink already style them), a native completion menu (the protocol rule above), a terminal panel (`:terminal` and toggleterm work; it would reuse the sidebar's layout work if asked for later), and a test runner panel (neotest is not near the top of the ranking).

Alongside the surfaces, and outside the two buckets:

- **Measure the app, not only the probe,** with the plugin-heavy profile, and run a one-hour soak that samples memory to catch growth.
- **Distribution.** Bundle the dependency notices in the app, add a release script that builds, signs and zips or makes a disk image, and prepare notarization so it runs once the owner provides a Developer ID. The account, the channel (a download, Homebrew) and the timing are the owner's decisions.

## Done means

A surface is done when its snapshot or observer has live tests against a real Neovim (with stub modules where the plugin needs a network), its model has unit tests, the view has been checked on the MacBook with screenshots or pixel reads, the palette and menu reach it, and [product](product.md), [architecture](architecture.md) and the [handoff](handoff.md) describe it.
