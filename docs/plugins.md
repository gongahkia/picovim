# Plugin-by-plugin work

This tracker orders the work on everyday Neovim plugins. [Testing](testing.md#plugin-compatibility) explains how pinned plugins are fetched and run, and lists the interactions already covered.

## How the order is set

Each plugin is ranked by three things, in this order of weight:

1. **Usage.** Rank on [dotfyle's top plugins](https://dotfyle.com/neovim/plugins/top), counted across more than 1,000 tracked configurations (read 15 December 2026).
2. **The owner's own configuration.** A plugin the owner runs every day moves up.
3. **GUI risk.** Some things PicoVim does differently from a terminal, and plugins that lean on those differences are likelier to show defects:

| Code | Surface | What can go wrong in PicoVim |
| --- | --- | --- |
| F | Floats, borders, `winblend` | Overlap, blending against the translucent canvas, title bar under a float |
| X | Extmarks, virtual text, inline text, conceal | Cell widths, run splitting, redraw cost while scrolling |
| D | Diagnostics decorations | Undercurl and special colours, sign column, virtual lines |
| K | Key routing | Meta, Ctrl and Shift chords, Select mode, Tab and Return mappings, `getchar` |
| C | Messages and command line through `vim.ui_attach` | Interaction with PicoVim's own messages and the palette |
| T | Jobs, terminals, `PATH` | Finder launches, `:terminal` in floats, external binaries |
| H | Highlights and default colours | `default_colors_set`, `Normal` without a background, theme switching |
| W | Windows and tabpages | Native workspace strip, file tabs, window title |

## Already covered

lazy.nvim, Telescope (with plenary), Snacks, nvim-tree, Neo-tree (with nui), Oil, which-key, bufferline, lualine, nvim-cmp, blink.cmp, Gitsigns and nvim-treesitter have pinned interactions in both tab policies. Built-in LSP hover, Tree-sitter and completion run offline.

## Queue

| # | Plugin | Usage rank | Owner | Surfaces | Status |
| --- | --- | --- | --- | --- | --- |
| 1 | nvim-lspconfig, mason.nvim, mason-lspconfig | 2, 12 | yes | D F T | Done 15 Dec 2026, no defects |
| 2 | LuaSnip, friendly-snippets, cmp_luasnip | 10, 14 | yes | K X | Done 16 Dec 2026, no defects |
| 3 | nvim-autopairs | 16 | yes | K | Done 16 Dec 2026, no defects |
| 4 | Comment.nvim | 29 | yes | K | Done 16 Dec 2026, no defects |
| 5 | indent-blankline | 24 | yes | X | Done 16 Dec 2026, no defects |
| 6 | Colour schemes (catppuccin, tokyonight, kanagawa, gruvbox, rose-pine, nord) and transparent.nvim | 22, 27, 59, 60, 66 | yes | H | Done 16 Dec 2026, fixed a fallback defect |
| 7 | conform.nvim | 15 | | T | Done 16 Dec 2026 |
| 8 | trouble.nvim | 18 | | W F X | Done 16 Dec 2026 |
| 9 | todo-comments | 19 | | X | Done 16 Dec 2026 |
| 10 | noice.nvim, nvim-notify | 26, 31 | | C F | Done 16 Dec 2026 |
| 11 | fidget.nvim | 30 | | F | Done 16 Dec 2026 |
| 12 | vim-fugitive, diffview.nvim | owner, 34 | yes | W H | Done 16 Dec 2026 |
| 13 | nvim-dap, nvim-dap-ui | 17, 25 | | W F | Done 16 Dec 2026 |
| 14 | flash.nvim | 43 | | K X | Done 16 Dec 2026 |
| 15 | toggleterm, fzf-lua, lazygit.nvim | 44, 45, 68 | | T F | Done 16 Dec 2026; lazygit runs only where installed |
| 16 | The owner's long tail: zen-mode, twilight, undotree, markdown-preview, vim-markdown, md-headers | various | yes | W F T | Done 16 Dec 2026 for zen-mode, twilight, undotree, vim-markdown |
| 17 | Plugins PicoVim's native surfaces stand aside for: satellite, nvim-scrollbar, nvim-scrollview, persistence, auto-session, possession, mini.sessions, dropbar, barbecue with nvim-navic, git-blame, gitsigns line blame, markdown-preview, peek, render-markdown | various | | X W | Done 17 Dec 2026: 12 pinned scenarios with the real plugins, two loaded late as lazy.nvim does; every surface stood aside, no PicoVim defect |

Out of scope for now: markdown-preview.nvim (builds a Node app and opens the browser, so PicoVim has nothing to draw), md-headers (too little use for a pin), image.nvim (needs a terminal graphics protocol PicoVim does not offer) and copilot.lua (needs an account; its ghost text is covered by the virtual text checks).

## Done means

A plugin's row is finished when all of these hold:

- Its commit, and any dependency, is in [plugins.lock](../Tests/Fixtures/plugins.lock), with a legacy pin where the newest revision drops a supported Neovim (0.10 to 0.13).
- A scenario in [plugins.lua](../Tests/Fixtures/plugins.lua) loads only that plugin and the interaction its users rely on most passes in [PinnedPluginTests](../Tests/PicoVimCoreTests/PinnedPluginTests.swift) in both tab policies.
- The surfaces listed for it are checked. Use a frame assertion (traits, colours, cells) where the grid can show it, and a hardware screenshot where only the window can.
- Every defect found has a focused regression test and a fix, or a recorded reason it belongs to the plugin or Neovim.
- The row gives the date, the revisions and the evidence, and [testing](testing.md#plugin-compatibility) lists the interaction.

## Log

**nvim-lspconfig, mason.nvim, mason-lspconfig (15 December 2026).** Pinned lspconfig `e9e80b9`, mason `2a6940a` and mason-lspconfig `761d376`, with v2.5.0 and v1.32.0 for Neovim 0.10.

- D: an offline test makes the LSP peer publish an error. The grid carries undercurl with the diagnostic's own colour on exactly the word, the sign and the virtual text, and PicoVim's palette maps it to a curl in that colour. `vim.diagnostic.open_float()` draws a rounded border and moving the cursor dismisses it.
- The pinned `lspconfig` scenario replaces only lua_ls's command, so attachment proves lspconfig's filetypes and root markers work. The diagnostic, sign and a bordered hover follow.
- F, T: the pinned `mason` scenario opens and closes the Mason window offline and finds mason's `bin` directory on Neovim's `PATH`, which `:terminal` and jobs inherit. A Finder launch already passes the login `PATH` into Neovim (checked on hardware the same day), so tools mason installs and those from the shell both resolve.
- Results on Neovim 0.12.4 (Intel MacBook, macOS 15.8.3): 15/15 pinned interactions in both native and composed UI modes, and 4/4 plugin surface tests. No PicoVim defect found. The 0.10 legacy path and 0.11, 0.13 still need the Linux matrix.

**LuaSnip, friendly-snippets, cmp_luasnip (16 December 2026).** Pinned LuaSnip `8f449f0`, friendly-snippets `7a1c9f7` and cmp_luasnip `98d9cb5`. LuaSnip supports Neovim 0.9 and later, so no legacy pin is needed.

- K: a native test builds real AppKit key events and checks Tab, Shift-Tab (which macOS reports as a back-tab character), Ctrl-Tab and Option-Tab reach Neovim as `<Tab>`, `<S-Tab>`, `<C-Tab>` and `<M-Tab>`, and that Tab never moves key focus out of the editor.
- The pinned `luasnip` scenario loads friendly-snippets' Lua snippets, completes `forp` through nvim-cmp and expands it. The first placeholder is in Select mode (Neovim reports the visual cursor to the UI). Typing replaces each placeholder, Tab and Shift-Tab jump forwards and back, and the body is indented with the buffer's settings.
- LuaSnip runs `silent! foldopen!` on each jump, which leaves `E490: No fold found` in `v:errmsg` in a buffer without folds, in a terminal too. Nothing is shown. The test clears only that message.
- Results on Neovim 0.12.4: 16/16 pinned interactions in native and composed modes, full suite 168/168. No PicoVim defect found.

**nvim-autopairs (16 December 2026).** Pinned `3172f40`. It supports Neovim 0.7 and later, so one pin covers the matrix.

- The pinned `autopairs` scenario checks that an opening brace pairs, that Return splits the pair onto an indented line, and that Backspace in an empty pair removes both halves.
- Fast wrap (`<M-e>`, which Option-E sends when Option is set to Meta): this revision draws its labels on a virtual line under the text. The test finds the `q` and `$` labels there in the Search colour, presses `$` and checks the bracket moves to the end and Insert mode returns.
- nvim-cmp: a test source offers a function. Return through nvim-cmp's own mapping confirms it without a stray newline, and autopairs' `confirm_done` handler adds `()`.
- Timing, not defects: fast wrap reads its key from a 10 ms timer after drawing, and `nvim_get_mode()` does not report that wait as blocking. cmp's confirmation and autopairs' brackets also run as scheduled steps. Keys sent with no gap at all can reach Neovim before those steps run, in a terminal too, so the test waits as a person would. Results on Neovim 0.12.4: 17/17 pinned interactions in native mode three times and once in composed mode. No PicoVim defect found.

**Comment.nvim (16 December 2026).** Pinned `e30b7f2`, its newest commit (June 2024). It declares no Neovim version, so one pin covers the matrix.

- The pinned `comment` scenario checks that `gcc` is Comment.nvim's mapping, not Neovim's built-in one from 0.10. It then toggles a line with `gcc` and repeats it with `.`, comments a Visual line selection, a count (`2gcc`) and a motion (`gcip`), adds a Lua block comment with `gbc`, and opens a comment line below with `gco`. It compares the whole buffer after each and undoes back to the original.
- Each step waits until every changed line is drawn before reading the buffer, because a request can reach Neovim before keys it has queued.
- Results on Neovim 0.12.4: 18/18 pinned interactions in native mode three times and once in composed mode. No PicoVim defect found. The plugin is unmaintained since 2024; watch the newer matrix versions on Linux.

**indent-blankline (16 December 2026).** Pinned v3.11.1 (`241f445`). It asks for the latest stable Neovim but keeps code paths for 0.10, so one pin is tried across the matrix; the Linux run will confirm 0.10 and 0.11.

- X: the pinned `ibl` scenario reads guides cell by cell. With two-space indentation the guides sit at columns 0 and 2, the cursor's scope guide has its own colour and the text stays at column 4. With tabs (`tabstop=4`) the guides sit on tab stops and the text starts at column 8. After `2zl` with `nowrap` the guides move with the text and the hidden one is gone.
- Redraw cost: paging 40 times through a 3,000-line nested file, waiting for each page and its guides, took 2.68 to 2.78 s across four runs (about 68 ms a page) on the Intel MacBook in both modes. The bare page arrives in about 4 ms; the rest is indent-blankline scheduling its redraw. These are frame arrival times in Swift, not display latency. The test allows a second a page.
- Results on Neovim 0.12.4: 19/19 pinned interactions in native mode three times and once in composed mode. No PicoVim defect found.

**Items 6 to 16 (16 December 2026).** Pinned 26 more repositories and added 20 interactions. All support Neovim 0.10 or older by their own statements; gruvbox and fzf-lua mention 0.12 only for `vim.pack` installs.

- Colour schemes (catppuccin, tokyonight, kanagawa, gruvbox, rose-pine, nord): Neovim's default colours and PicoVim's palette follow each theme's `Normal`, and `background=light` switches tokyonight to its day style.
- transparent.nvim **found a PicoVim defect.** The title observer reported the cleared `Normal`, but `Palette` let the black that Neovim still reports win over the fallback colour. Empty cells looked right because they are drawn clear over the window colour; reverse video and highlights without their own background stayed black. The fallback now takes priority whenever the view passes it, with a unit test using the black Neovim really sends.
- conform runs a formatter it finds by name on `PATH` as a job, and undo restores the text. trouble opens its list as a split, Return jumps to the diagnostic and closing restores the layout. todo-comments draws its keyword background and sign.
- nvim-notify's fade ends with the message in a float that dismisses. noice draws the command line in its own pop-up through `vim.ui_attach`, routes `:echo` through nvim-notify without a hit-enter prompt and dismisses. fidget's `winblend` 100 window arrives pre-blended: Neovim blends floats itself without multigrid, so every cell keeps the editor's background and PicoVim must not blend again (it does not read `blend` for fill). fidget's progress handle shows and finishes.
- fugitive shows a saved change in its status window and draws a vertical diff with `DiffText`. diffview opens its own tabpage, which the workspace state follows, and closing returns to one. dap shows a breakpoint sign, and dap-ui opens five panels and closes them.
- flash, toggleterm and fzf-lua read keys with `getchar` or run in terminal floats, so their tests type at human speed. flash's label is read from the grid by colour and jumps the cursor. toggleterm runs `/bin/sh` in a float. fzf-lua runs the real `fzf` with a `raw_cmd` (its `cmd` gains extra flags) and opens the chosen file. lazygit.nvim checks its command and runs only where `lazygit` is installed; it was not on this Mac.
- The owner's long tail: zen-mode shows the file in a 60-column float and restores the layout, twilight dims the other function by colour and undims, undotree opens its tree and diff panels, and vim-markdown conceals emphasis markers and folds a section body (its default level leaves the heading line open, in a terminal too).
- Results on Neovim 0.12.4 (Intel MacBook): 39/39 pinned interactions in native mode three times and once in composed mode, full suite 168/168.
