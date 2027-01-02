# Building and testing

## Prerequisites

Use Swift 6 with SwiftPM and Swift Testing, a real `nvim` executable with its matching runtime, pkg-config and the C implementation of MessagePack. The library imports `msgpack.h` and links `msgpack-c`. Python 3 runs the stdio LSP fixture, measurement scripts and Mac smoke watchdog. Git is needed for source verification and optional plugin tests. Check discovery from the repository root.

```sh
nvim --version
pkg-config --modversion msgpack-c
swift --version
python3 --version
git --version
```

On x86_64 Omarchy without Swift, use the repository-local bootstrap. Host prerequisites include `gcc`, `curl`, `libarchive` (bsdtar), `pkgconf`, `neovim` and `msgpack-c`. No sudo or shell profile edits are needed by the script.

```sh
./Scripts/bootstrap-swift
source .toolchain/env.sh
```

The script downloads the [Swift 6.4.3 Ubuntu 24.04 toolchain](https://www.swift.org/install/linux/ubuntu/24_04/) into ignored `.toolchain/`. The release archive's pinned SHA-256 was recorded after [signature verification](https://www.swift.org/install/linux/tarball/) with Swift's 6.x key. When absent on the host, `libncurses.so.6` and `libxml2.so.2` are extracted locally. The ncurses package is checksum-pinned. The XML package uses the current Arch package database's SHA-256. Allow about 5 GB including the download. Source the generated file in each new shell. Rerun the script after moving a checkout.

On a Mac, follow [checkout and Xcode setup](macos-acceptance.md#verify-main), then [Mac verification](#mac-verification).

## Routine checks

On Linux or macOS, the default probe prints `PicoVim via init.lua` and exits cleanly. Its demo prints 01 Source through 10 Day. The probes and ordinary tests use isolated profiles, need no network after setup and leave the system clipboard alone. The [release samplers](performance.md#reproduce-the-linux-probe) require Linux.

```sh
swift build -j 2 -Xswiftc -warnings-as-errors
.build/debug/picovim-probe
.build/debug/picovim-probe --demo
swift test -j 2 --filter LineGridTests
swift test -j 2 --filter NeovimIntegrationTests
swift test -j 2 --filter 'PresentationTests|WindowSessionTests'
swift test -j 2 -Xswiftc -warnings-as-errors
swift format lint --strict -r Package.swift Sources Tests
git diff --check
```

Use `swift format -i -r Package.swift Sources Tests` to apply `.swift-format`. For a version matrix, set `PICOVIM_NVIM=/absolute/path/to/nvim` before the probe or `swift test` command. An unavailable executable fails the run. The regular suite requires the embedded editor. Only the external pinned plugin suite is opt-in.

## Isolation and assertions

[`IsolatedNeovim`](../Sources/IsolatedNeovim/IsolatedNeovim.swift) creates a private temporary home, working directory and XDG roots, and writes a disposable `config/nvim/init.lua`. The child receives an allowlisted environment. Neovim discovers the file normally. The config test inspects `vim.v.argv` and installs a mapping only if the expected UI is already attached. No headless flag, clean flag or alternate initialization file is used.

- Codec, RPC, capability and grid tests cover fragmented and adjacent messages, typed handles, corrupt input, bounds, partial redraws, grouped events, highlight inheritance, Unicode, scrolling and flush boundaries.
- Real integrations check keymaps, cursor and buffer notifications, split-local changes, shared edits visible in both screen regions, tabpage layouts, plugin floats, resize, large RPC transfers and a 10,000-line file.
- Lifecycle checks include bad Lua, startup prompts, refused quit, late responses, signal and status exits and bounded diagnostics. A `vim.wait` barrier in startup verifies that Close cannot overtake queued input. A [test-only shell peer](../Tests/Fixtures/rpc-peer.sh) exercises stalled handshakes, idle and busy disconnects, and exit with unread input. Keep it executable in the source tree. Tests check that the peer PID disappears, that a blocked disposable quit is collected and that four simultaneous editor sessions retain independent mappings. Cases within the busiest suites run sequentially. Other suites still overlap.
- Presentation tests cover geometry, palette replacement, Unicode runs, cursor styles, transparency, stale frames and coalesced resizes. Window tests cover focus during modal input, repeated close during startup and resize, `'confirm'` cancellation, input rejection, saving after refusal, concurrent keyboard quit and profile cleanup.
- Launch tests cover command-line parsing, path normalization, working directories, forwarding, preference storage and overrides, menu key routing, shell environment parsing and merging, a stand-in login shell, a hung shell, refused Neovim options, discovery order and a real Neovim opening two files at `+3` in vertical splits in a folder with a space.
- `ShellEnvironmentTests` also cover which variables are remembered, that an unknown one is not, and a real Neovim taking late changes without losing what its configuration set. `SettingsWindowTests` drive the real settings window without showing it: search across pages, a control used from the results, rows that fit without overlapping, and fonts that arrive after it opens. `PICOVIM_SETTINGS_IMAGES=DIR` writes a picture of each page.
- `SettingsWindowTests` choose an app icon through the real controls, store it and read it back, and check that all 16 versions differ and suit light or dark. With `PICOVIM_SETTINGS_IMAGES` they also draw a sheet of every version.
- Title tests decode the observer notification, reject malformed hints and follow a real Neovim through opening, `:bnext`, a modification and `:enew`.
- Frame assertions wait for an observable condition with a deadline. They never assume that an input acknowledgement means a redraw has happened. Temporary edits may be discarded only within the isolated harness.

The same [Lua demo](../Sources/IsolatedNeovim/Demo.lua) drives the window and the probe. Space advances from source to cursor movement, a saved edit, a highlight change, scrolling, a buffer switch, split resize, float, dismissal and daylight colors. One more Space restores the initial scene. The probe advances automatically using the status line and cursor as synchronization points.

## Recent files and jumps

`RecentPlacesTests` edits two files in a live Neovim, checks the files come current first then by last use, finds a jump list entry with its offset and text, jumps to it and opens a recent file, then checks that a user `<C-Tab>` mapping or Insert mode leaves the key to Neovim.

## Marks and registers

`MarksRegistersTests` sets local and global marks and two registers in a live Neovim, checks what the panel would list (lines, text, register types, empty registers left out), then jumps to a mark, puts a linewise register, deletes a mark and checks the error for an unset one.

## Which-key feasibility

The pinned `whichkey` scenario turns on `watchKeyHints` before which-key has loaded its view, so the wrap waits in `package.preload`. Space sends a `picovim_whichkey` notice with prefix `<Space>`, mode `n` and the item `k` (`Open fixture`, not a group), while which-key is still waiting for a key with its float open but hidden (`hide = true`). Sending the item's keys runs the mapping and an empty list follows. Watching again wraps the loaded module in place, and Escape sends the empty list. Switched off, which-key draws its own popup again. It runs in both UI modes.

## Prompts

`PromptTests` turns on the native `vim.ui.input` and checks that an input whose default is the word under the cursor carries the screen cell where that word starts (from `screenpos()`, so it is right even when the input was asked for from the command line) and its width, choosing the occurrence under the cursor rather than an earlier one or one inside a longer name; that any other default carries none; and that answering and cancelling reach the caller.

## Language servers

`LanguageServerTests` starts the LSP test peer for a file and checks the panel's list: name, running, attached to the current file, its one file, its capabilities in order and its command. Restarting gives a new client attached to the same file; stopping empties the list and a second stop reports the server is gone; the log opens read-only in a second window, and nothing warns about the deprecated `vim.lsp.get_log_path()`. `MenuKeysTests` checks ⌃⌘L.

## File status

`FileStatusTests` opens a CRLF Lua file and reads its status from the workspace projection (UTF-8, dos, tabs, width 8, lua). It then changes, through `changeFileStatus`, to two-space indent and unix line endings (`'shiftwidth'` 2, `'tabstop'` left at 8), to four-wide tabs (`'shiftwidth'` 0, `'tabstop'` 4), to markdown and back by detection, and to latin1, waiting for each change to arrive as a workspace notice. Reopening in another encoding is refused while modified and works after `:write`; an unknown line ending is refused. A terminal has no status and refuses changes. `FileStatusLabelTests` checks the labels.

## Folding gutter

`FoldTests` drive `watchFolds` against a real Neovim. With Tree-sitter folding on a Lua file whose two functions touch and whose first holds a nested block, the snapshot lists fold starts on lines 1, 4 and 5 at levels 1, 1 and 2, at rows 0, 3 and 4, with `'foldcolumn'` set to 1; `toggleFold` closes and opens a fold, recursively too, and switching off restores `'foldcolumn'` 0 and sends an empty snapshot. With `vim.lsp.foldexpr()` and the LSP test peer (whose `foldingRange` folds from a line containing `begin` to the next `finish`), a wrapped line pushes later folds down by its extra rows. A window with your own `'foldcolumn'` 2 and one with a `'statuscolumn'` are left alone. `RendererTests` checks that cells listed in `hiddenText` are drawn as background only while the rest of the row keeps its text: that is how Neovim's own `-`, `│` and level digits stay out from under the triangles.

## Command line, messages and prompt dialogs

`ExternalUITests` turns on `ext_cmdline` and `ext_messages` with `nvim_ui_set_option` against a real Neovim. It checks a `:` command's text, kind, level and byte cursor (with a two-byte character), the cursor moving to the start, a `/` search, an `input()` prompt with its default, and that switching off gives the command line back. With messages on: `'cmdheight'` is 0, `:echo` and `:echoerr` arrive with their kinds, a new command clears the old message, `:messages` and `showMessageHistory()` arrive as history, there is no hit-enter prompt, `confirm()` sends its question as a `confirm` message and its choices as a prompt and answers 2 to `n`, and `showmode` comes and goes. `:confirm qa` with a modified buffer still reports a prompt to the close path. Setting `package.loaded.noice` after start makes the timer send `picovim_extui`. `PromptChoiceTests` parses confirm, swap-file and file-changed prompts and leaves `inputlist()` and plain prompts alone.

## Quick Info

`QuickInfoTests` runs Neovim's LSP client against [`lsp-peer.py`](../Tests/Fixtures/lsp-peer.py), which now also answers `textDocument/signatureHelp` for a `pico_sig(` call. It checks hover and signature with no diagnostic on `greeting`; the diagnostic, active parameter `second` and signature documentation on `diagnose`; that the line's diagnostic still shows past its range; and, with no server, that only the diagnostic covering the cursor is reported with its source and code. `MenuKeysTests` checks ⌃⌘I.

## Debug variables and call stack

Off-screen pictures made with `cacheDisplay` or `CALayer.render(in:)` paint an AppKit label twice (macOS 26: once for the field, once for the label inside it), so grey text looks nearly white: 55% opacity came out as 80%. The screen is right. To judge text colours, composite the window's layer with `CARenderer`.

[`dap-peer.py`](../Tests/Fixtures/dap-peer.py) is a minimal Debug Adapter Protocol peer: it stops once at a breakpoint in the launched file and answers threads, a two-frame stack, scopes and nested variables. The pinned `dapinspect` scenario starts a real nvim-dap session against it and checks the thread name, both frames with the current one marked, the Locals scope's variables and types, a nested variable's children, that choosing the outer frame makes it current and moves the cursor, that an unknown frame is refused, and that the session ends on continue. `MenuKeysTests` checks ⇧⌘Y. It also refuses one breakpoint and answers `evaluate`, so the scenario covers listing, conditions and removal of breakpoints in a live session, watches, changing values (by container and by expression, and a refused one) and the console.

## Harpoon

The pinned `harpoon` scenario loads Harpoon 2, checks the empty list, pins two files through `list:add()` and checks their slots, display text, absolute paths and the current file. It reorders them and checks that Harpoon's own list now starts with the moved file, opens the second through `list:select`, unpins it and opens the first. `HarpoonTests` checks that without Harpoon the list reports it is not loaded and actions say Harpoon 2 is not installed. `MenuKeysTests` checks ⌥⌘P is claimed only while the item exists.

## Spelling

`SpellingTests` fills a buffer with three misspellings in a live Neovim with `'spell'` off and checks the report (words, line, byte column, kind, context, language) and that `'spell'` stays off. It checks a suggestion, changes a word and undoes it in one step, refuses a change after the line has shifted, learns a word into a temporary spell file, ignores another and expects an empty report, then moves the cursor to a word. `MenuKeysTests` checks ⌘; is claimed only while the menu item exists and reaches Neovim as `<D-;>`.

## Search without ripgrep

The search and TODO tests also run with `git grep` and plain `grep`, which PicoVim uses where ripgrep is missing, as on GitHub's Macs. They check each keyword, severity, message and ignored file.

## Native pickers

The pinned `telescopepicker` and `snackspicker` scenarios open Telescope's `find_files` or Snacks' `git_files` with its previewer and wait for a native snapshot that names the right source. Each replaces the prompt with `zeta` and checks the single entry, its path, the selection and a non-empty preview. Every window the plugin opened for the picker is hidden (`hide = true`) while its prompt window stays current, so only the native panel shows; each of these checks failed with the hiding removed. It then selects the entry and sends Return through the prompt: the picker reports closed and `zeta.lua` opens. Both share one helper outside `exercise`; the other scenarios moved into helpers too, so compiling the file peaks near 1.2 GB instead of 4.3 GB.

Both also check that "next" moves down the panel's list, Tab marks an entry and, for Telescope, that Escape reports Normal mode. Snacks also shows two matches in one file with their own lines, its explorer stays out of the panel, and sending its rows looks up no icons and leaves its icon setting as it was. `minipick` does the same for mini.pick.

## Trees, blame and chats

`FolderListTests` opens nvim-tree, Neo-tree and NERDTree in a disposable repository and reads their rows: names, depth, open folders, changed, untracked and staged files, and a file cut with the tree's own key. Another test reads fugitive's blame. `ChatViewTests` draws a chat's Markdown. With `SHOTS=<folder>` they also save pictures. The pinned `coc`, `avante`, `airline`, `lightline`, `ministatusline`, `gitgutter`, `minidiff`, `harpoon1` and `vimplug` scenarios cover the other plugins added on 25 December; `coc` needs Node.

## Trouble in Problems

The pinned `trouble` scenario sets a diagnostic, then, before opening Trouble's window, reads Trouble's modes and its `diagnostics` mode through PicoVim: the item's path, line, column and severity match, no window opened, an unknown mode gives no items, and jumping to the item moves the cursor. `ProblemTests` checks that without Trouble there is no Trouble section, and `ProblemListTests` that Trouble's items keep their order and filter.

## TODOs in Problems

`TodoTests` searches a temporary folder for keyword comments (with author tags, ignoring `TODOS:` and lower case) and checks each one's file, line, severity and message, then checks that without todo-comments the defaults apply and a TODO opens its file at the comment. The pinned todo-comments scenario reads the plugin's own keywords. `ProblemListTests` checks that TODOs are grouped by file in line order and filter by severity.

## Scrollbar change popover

The pinned gitsigns scenario finds the changed hunk through the popover's query (its type, lines, removed and added text), finds nothing two lines below, and stages it through gitsigns until `git diff --cached` lists the file. `ScrollMarkersTests` checks that a click on a Git mark names the lines its bin covers, as the observer bins them, that clicks beside a mark or in the right half do not, and that a three-line file's last bin names line 3.

## Format Document

`FormattingTests` attaches the stdio test server, which now formats by collapsing runs of spaces, and checks that Format Document goes through it; an unnamed buffer with no server gives the reason. The pinned conform scenario checks that Format Document goes through conform.nvim when it is loaded.

## Diagnostic callouts

`DiagnosticCalloutTests` sets diagnostics by hand and checks each line's place after its text and the sign column, the order (most severe first), source and code, the colour scheme's colour, room taken by another plugin's end-of-line virtual text, none in Insert mode or on closed folds or on lines too long to leave room, and stepping aside for Neovim's own virtual text and for lsp_lines. It also inserts, deletes and undoes lines above and on a diagnostic and checks that the notes move with them, that another source's report leaves them in place and that switching diagnostics off hides them. `DiagnosticCalloutViewTests` places the notes over real text and hides one under a float. The pinned `tinyinline` scenario loads tiny-inline-diagnostic after the callouts show and checks that they clear.

## Minimap

`MinimapTests` checks where the minimap goes, each line's indent and length (tabs counted by `'tabstop'`), that a scroll sends the view but not the shape again while an edit sends both, that a long line in view hides it until scrolled past, and that mini.map takes over. `MinimapViewTests` checks its frame beside the scrollbar, the line under a point, that a later snapshot keeps the shape, and that a float hides it. The pinned `neominimap` and `minimap` scenarios load each plugin late and check the minimap clears.

## Tests panel

`TestRunnerTests` checks the answers without neotest and with neotest installed but not set up, how files and folders take the most telling status below them, and the hint line for each state. The pinned `neotest` scenario drives the real neotest with a fake adapter (files named `*_spec.txt`, each `test NAME` line a test, run with `sleep`): nothing listed before neotest is asked, then a file's run lists the tree with a pass and a failure rolled up to the file, a rerun shows in the running count and clears, and run last, stop, output and going to a test all go through.

## Terminal drawer

`TerminalDrawerTests` runs `/bin/sh` in the drawer: ⌃\` opens a terminal a third of the screen tall in Terminal mode with its bar's row just below, hides it with the shell running and brings the same one back, unlisted; a second terminal is named `sh 2`; selecting and closing switch the drawer; `exit` closes the terminal and the drawer; `laststatus=3` leaves no row for the bar; a plain `:terminal` is not the drawer's. `TerminalBarTests` places the bar over the status line and checks what each tab and button chooses. The pinned `toggleterm` scenario checks that ⌃\` brings back toggleterm's own float and no drawer bar appears.

## Undo history

`UndoHistoryTests` builds a branch live (a change, a write, a change undone and replaced) and checks the flattened states, which are on the path to the current one, the write number, and that jumping to the undone branch and to the original goes through `:undo`. A jump refuses once another buffer is current. `UndoTextTests` checks the row wording.

## Right-click menu

`ContextMenuTests` runs Neovim's own `PopUp` menu live: a click on the third line moves the cursor there and lists Neovim's items with a user's `:amenu` item, which then runs; a click inside a linewise Visual selection keeps it and runs a `:vmenu` item on it, while a click outside drops the selection and moves the cursor; `spell` on a misspelled word returns Neovim's suggestions and the first one replaces it; `mousemodel=extend` and a `<RightMouse>` mapping hand the click to Neovim. `NativeContextMenuTests` checks the native menu's order (suggestions, Learn and Ignore, Neovim's items with separators and disabled states, language actions) and that language actions follow their surfaces without repeating Neovim's.

## Memory soak

[`soak-macos`](../Scripts/soak-macos) runs the release bundle for an hour (`--minutes`) with the same 21-plugin profile as `picovim-probe --heavy`, in a disposable home and Git project. It drives Neovim through a server socket the profile opens, so each step travels the app's whole path, and repeats a cycle of edits, scrolling, typing, saves, splits, workspaces and file switches that leaves the buffers as they were. It first reports the time from launch to Neovim's server, then idle CPU and footprint, then a sample a minute (`--every`) of both processes' footprint, resident size and CPU, and finally the least-squares growth over the second half. `--bare` runs without plugins for comparison and `--csv` keeps the samples. Run it last in a batch, with nothing else building.

## Plugin compatibility

The ordinary suite stays offline. Run `./Scripts/verify-plugins` with Git, Python 3, Swift and network access to fetch 90 [locked commits](../Tests/Fixtures/plugins.lock) into a disposable directory and exercise the debug scenarios. On Mac, `PICOVIM_VERIFY_PLUGINS=1 ./Scripts/verify-macos` adds both UI modes in debug and release. CI uses this path. Without `PICOVIM_PLUGIN_ROOT`, [PinnedPluginTests](../Tests/PicoVimCoreTests/PinnedPluginTests.swift) reports a skip even if the summary counts the parameterized test. An invalid configured cache is an error.

For local repeats, create a fresh directory with `./Scripts/verify-plugins --prepare-only "$PWD/.toolchain/plugins"`. Export `PICOVIM_PLUGIN_ROOT="$PWD/.toolchain/plugins"` and run `swift test --filter PinnedPluginTests`. Repeat with `PICOVIM_PLUGIN_UI=composed`. Use only a trusted cache. Each [scenario](../Tests/Fixtures/plugins.lua) has its own home, working files and runtime path. Native mode exercises the session's tabline negotiation and workspace events. A custom tabline stays in Neovim.

| Plugin | Interaction required by the test |
| --- | --- |
| lazy.nvim, Oil | Trigger lazy loading through `:Oil`, open the selected file. Also exercise eagerly loaded Oil through Ctrl-N. |
| Telescope, Snacks | Filter a real Git file list or pick a listed buffer, accept and check the opened file. |
| nvim-tree, Neo-tree | Open the tree and choose a file with Return. |
| which-key | Wait for the leader hint and complete the mapping. |
| bufferline, lualine | Draw both filenames, cycle buffers, check the custom tabline fallback. Check Insert and Normal status transitions separately. |
| nvim-cmp, blink.cmp | Request buffer completion and accept the candidate into the file. Blink uses Lua with binary downloads disabled. |
| Gitsigns | Draw a change sign in a disposable local repository, inspect the hunk and reset it. |
| nvim-treesitter | Use the installed Lua parser and pinned indentation queries to reindent a real line. No parser installation. |
| nvim-lspconfig | Configure `lua_ls` with only its command replaced by the test peer. lspconfig's filetypes and root markers must attach it. Draw the peer's diagnostic with its sign and virtual text, then open and dismiss a bordered hover. |
| LuaSnip, friendly-snippets, cmp_luasnip | Complete and expand friendly-snippets' `forp` through nvim-cmp, fill each Select-mode placeholder, jump with Tab and back with Shift-Tab and check the indented result. |
| satellite.nvim, nvim-scrollbar | With the plugin loaded at startup, PicoVim's scrollbar observer names it and sends no markers. |
| nvim-scrollview | Loaded late, as lazy.nvim does on an event, after PicoVim's scrollbar is drawing: the next snapshot names it and draws nothing. |
| persistence.nvim, auto-session, possession.nvim | Restoring names the plugin and opens nothing; saving on quit writes no session file. |
| mini.sessions | Loaded after startup: saving on quit still writes nothing, and a later restore names it. |
| dropbar.nvim, barbecue.nvim | The plugin's winbar is on the current window, which turns PicoVim's breadcrumbs off there. |
| git-blame.nvim, gitsigns with `current_line_blame` | Line blame names the plugin for the current line. |
| markdown-preview.nvim, peek.nvim, render-markdown.nvim | All three load beside the native preview, which still sends the Markdown buffer's text; `:MarkdownPreview` exists for it. |
| nvim-autopairs | Pair a brace, split it with Return, delete an empty pair with Backspace, fast wrap with `<M-e>` (labels on the virtual line, then `$`) and confirm an nvim-cmp function candidate with Return so autopairs adds `()`. |
| Comment.nvim | Check `gcc` belongs to Comment.nvim, then toggle a line with `gcc` and `.`, a Visual selection, `2gcc`, `gcip`, a `gbc` block comment and `gco`, comparing the buffer and undoing each. |
| indent-blankline | Check guide columns, scope colour and text position with spaces, tabs and horizontal scrolling, then page through 3,000 nested lines waiting for each page's guides. |
| Colour schemes, transparent.nvim | Six themes' `Normal` reach Neovim's default colours and PicoVim's palette, `background=light` switches tokyonight, and a cleared `Normal` reaches the title observer and the fallback. |
| conform, trouble, todo-comments | Format through a `PATH` formatter job and undo; open the trouble list, jump and close; draw the todo keyword and sign. |
| nvim-notify, noice, fidget | Fade in and dismiss a notification; noice's command-line pop-up and routed message without hit-enter; fidget's pre-blended window and progress. |
| fugitive, diffview, nvim-dap, nvim-dap-ui | Status and a vertical diff; diffview's own tabpage opening and closing; a breakpoint sign and five dap-ui panels. |
| flash, toggleterm, fzf-lua, lazygit.nvim | Jump by a label read from the grid; a shell in a float; filter with the real `fzf` and open the file; lazygit only where installed. |
| zen-mode, twilight, undotree, vim-markdown | A centred float, dimming by colour, the undo tree panels, concealed emphasis and a folded section. |
| Packages (lazy.nvim and mason.nvim) | The native Packages snapshot reads real lazy.nvim plugins (on demand and loaded) and an offline mason registry. Install a fixture tool through mason, run it from `PATH`, run lazy.nvim's check with its window closed until it settles, then uninstall. Stub modules in `PackageTests` cover updates, task errors, every action and an unknown tool. |
| Completion, Markdown outline, Zen mode, plugin commands | `NativePluginTests` runs the pinned nvim-cmp, zen-mode, undotree and fugitive against a live Neovim: the menu, selection, documentation and accepting; Neovim's own menu in a file (on the command line it was only looked at in a picture); headings; entering and leaving Zen with splits restored; and commands redirected, then given back. `MarkdownPreviewTests.aLoneBoxFillsTheWidth` covers code blocks in narrow panels. |
| nvim-notify, noice, fidget with PicoVim's notices | PicoVim's observer leaves `vim.notify` to nvim-notify and noice, and progress to fidget and noice, and sends nothing for them. `NoticeTests` covers the stock function, a configured one, multi-line messages without a prompt, throttled LSP progress and 0.12 progress messages; `NoticeCenterTests` covers expiry, repeats and tasks; a window test switches the setting live. Set `PICOVIM_PLUGIN_ONLY=notify,fidget` to run chosen scenarios. |
| Source Control and debug toolbar | `GitAndDebugTests.historyAmendAndShowingACommit` reads an empty and a two-commit history (subjects, author, hash, refs), the last message with its body, amends, rejects a malformed record and shows a commit in a live Neovim as a read-only `git` buffer, with a bad hash reporting git's error; the pinned `fugitive` scenario shows HEAD through fugitive instead. `GitAndDebugTests` parses porcelain status (branch, tracking, renames, conflicts), stages, unstages before and after the first commit and commits in a temporary repository, opens index and HEAD diffs in a real Neovim, reports gitsigns' absence, and drives a stand-in nvim-dap that loads after the watcher starts: start, pause on a breakpoint, step over, end and detach. On a Mac (16 December 2026): the panel listed a scratch repository, Space staged a file, Return opened the HEAD diff, and the toolbar appeared, stepped and hid with a stand-in session. |
| Inline diffs, discarding, unpushed commits | `FileDiffTests` checks that a removed branch around re-indented code is all that reads as removed, that separate edits stay separate, moves across a file, git's headers (renames, quoted names, binaries, a missing last newline), and in a real repository staged, unstaged, untracked and commit diffs, discarding (nothing goes if the copy fails; `a*.txt` is a name, not a pattern) and unpushed commits with and without an upstream; commits still to pull come from two clones of a local remote, before and after a fetch and a merge; colours come from a live Neovim. `DiffLineViewTests` checks the tints and wrapping in pixels |
| Staging and discarding part of a file, file order | `DiffPartTests` stages, unstages and discards single lines in real repositories: permissions and the other side stay as they were, an out-of-date diff or a failed copy changes nothing, and new files, deletions, a missing last newline and CRLF files work. 200 random diffs check that any part and the rest make the whole. `importantFilesComeFirst` covers the order |
| Go to Symbol, references, call hierarchy, Code Actions and Rename | `LanguageServerTests` starts a stand-in language server written in Lua inside Neovim (`vim.lsp.start` with a function `cmd`), then checks references (duplicates dropped, the current file first, line text from an unloaded file on disk, a UTF-16 position after `é` converted to the right byte column, a 705-byte line windowed around the match, truncation and a jump), the call hierarchy (an item's `data` field surviving the round trip, call counts, call sites in the caller for incoming calls and in the expanded function for outgoing ones, an empty answer, a server without outgoing calls, an out-of-date id), the outline's names, depth, container and kind, a workspace query, jumps (including across files, and `<C-o>` coming back), truncation, a code action chosen from the native menu notice and applied by Neovim, a dismissed menu changing nothing and answering once, a rename through the native field, Neovim's `vim.ui` functions restored when switched off, and a user's own `vim.ui.select` left alone. `MenuKeysTests` checks ⌘., ⌥⌘R, ⇧⌘O, ⌘T, ⇧⌘R and ⌃⌘H are claimed only while their items exist. |
| Sidebar | `SidebarTests` builds a file tree (folders first, Finder number order, ancestors), maps Git status to marks relative to the shown folder with folders taking the strongest, nests an outline and finds the symbol at the cursor, and against a real Neovim checks the outline observer (one report per burst, saves reported apart, stopping removes its autocommands), the modified-buffer guard (exact folder boundaries) and buffers following a moved folder whose name has a space and brackets, with both windows kept and `:w` writing to the new place. `MenuKeysTests` checks ⌘B is claimed only while its item exists. |
| Breadcrumbs | `SidebarTests` builds trails (top level to innermost, siblings per level, none between symbols); `TabStripTests` puts a trail in a real two-window layout and checks it sits only in its window's strip at the right edge within 45% of it, the file tabs stay left of it, it moves with the window and clears. |
| Scrollbar | `ScrollbarTests` checks the thumb range and drag target clamping, then against a real Neovim with 1000 lines: the first snapshot, diagnostics binned by worst severity, search marks appearing with `hlsearch` and clearing without it, gitsigns hunks read through a stand-in `get_hunks`, a scroll through Neovim that moves the cursor into view, standing aside for satellite.nvim, and stopping. `TabStripTests` places bars in a real two-window layout at each window's right edge below its strip, routes a drag to the right window and removes bars with their windows. |
| Tab reordering | `WorkspaceTests.draggedWorkspacesAndFilesTakeTheirNewPlaces` moves workspaces to every kind of target (left, right, first, last, out of range) and files in the shared order against a real Neovim, including new and deleted files. `TabStripTests.draggingATabSlidesItsNeighboursAndSendsTheNewPlace` drags a tab across two places, checks where every tab sits mid-drag and after the drop, that the strip holds the new order until Neovim's matches, and that a drag back to the start sends nothing. | `TabStripTests.aFileTabCarriedOutShowsInAnotherSplitOrANewWorkspace` carries a file tab to the other split (a show there), its own split (nothing), the workspace bar (lit while over it, then a new workspace that a real Neovim opens without adding a buffer) and back into the strip. `aDragRestingAtTheEdgeScrollsAnOverflowingStrip` drags the first of nine workspaces to the edge of a narrow strip and lets it rest until it reaches the end.
| Dropping files | `WorkspaceTests.droppedFilesOpenInTheSplitTheyLandOn` drops three awkwardly named files on the other split of a real Neovim (the last shown, all listed, the text read back), Option-drops into a new split and refuses a relative path. `TabStripTests.dropsTargetTheSplitUnderThePointerStripIncluded` hit-tests each split's strip and text and a point outside. |
| Markdown preview | `MarkdownTests` parses headings (ATX and setext), hard and soft breaks, nested and task lists, quotes with paragraphs, fenced and indented code, rules, tables with alignment and escaped bars, and front matter, each with its source line; then against a real Neovim sends text only when it changes, the view on cursor moves, nothing for other file types, and text again for another Markdown file. `MarkdownPreviewTests` checks fonts, resolved links, text blocks, table alignment, a local image scaled to fit and a remote one never loaded, then the panel following the editor's first line, ignoring another buffer's view, and scrolling to `#heading` links. |
| Line blame | `BlameTests` builds a real repository with two authors and a saved, uncommitted change, then checks each line's commit, author, summary and uncommitted state, the user's own lines as "You", the commit text from `git show`, an untracked file, readable ages, and, against a real Neovim, the reported file, line and modified state, standing aside for gitsigns' line blame and an empty path for special buffers. |
| Sessions | `SessionTests` checks session file names (stable for one folder written three ways, distinct for same-named folders, safe characters), which launches count as a folder launch, then against a real Neovim: saving on `VimLeavePre` with fixed options whatever `sessionoptions` says, skipping when files are open, restoring two tabs and a split into a fresh start and dropping the directory buffer, removing the session when quitting with no files, and standing aside for persistence.nvim, auto-session listed in lazy.nvim and an ungrouped `SessionLoadPost` (but not a plugin's grouped one). |
| Go to File and Find in Files | `FileMatcherTests` covers ranking (file names, runs, slashes, recent files) and times 100,000 paths. `WorkspaceSearchTests` parses ripgrep JSON and grep output, checks ripgrep arguments, lists and searches a temporary project with a `.gitignore`, caps results, then in a real Neovim opens a file at a position, replaces across files with `nohidden` restored and the files on disk untouched, and fills the quickfix list. |
| Find bar | `FindTests` checks literal, whole-word, case and regex patterns, then in a real Neovim: incremental search from the opening position, `ignorecase` and `smartcase`, wrapping next and previous, `@/`, an invalid regex, replacing one match with special characters and a multibyte word, Replace All undone by one `u`, regex groups, PicoVim's own highlight with `hlsearch` off and a Visual selection as the seed. |
| Problems | `ProblemTests` sets diagnostics and a quickfix list in a real Neovim, checks the snapshot, jumps (including a closed buffer and a line past the end) and that fifty changes in a burst produce at most two count reports, none once switched off; it also reads the location list of the edited window from inside a float and jumps with `:ll`. `ProblemListTests` covers grouping, filters, quickfix and location list order and the row limit. |
| mason.nvim, mason-lspconfig | Open `:Mason` with an empty local registry, so nothing downloads, and close it with `q`. Check mason's `bin` directory is on Neovim's `PATH` and `:LspInstall` exists. |

These checks cover the selected interaction and redraw, not full plugin compatibility or the visual appearance of every overlay. Neovim 0.10 uses Gitsigns v1.0.2, nvim-lspconfig v2.5.0 and mason-lspconfig v1.32.0; the newest lspconfig needs 0.11.3. Versions before 0.12 use nvim-treesitter v0.10.0. The newer revisions failed on those older APIs. The nvim-tree fixture disables both netrw and its redundant hijack, which otherwise left an `E216` in the isolated session.

## Linux verification

The offline suite exercises the built-in Lua Tree-sitter parser, completion, command-line mappings and Neovim's LSP client. The [test peer](../Tests/Fixtures/lsp-peer.py) requires Python 3, speaks stdio only and returns hover text for the disposable file it received through `didOpen`. The test checks attachment, the rendered hover and its dismissal. For a file containing the word `diagnose` the peer also publishes an error. A second test checks the grid carries undercurl with the diagnostic's own colour on exactly that word, the sign, the virtual text and a bordered float, and that PicoVim's palette draws it as a curl. Run this subset with `swift test --filter PluginSurfaceTests`.

[`verify-linux`](../Scripts/verify-linux) runs strict formatting, a warnings-as-errors debug build, the suite and both probes, 15 independent test repeats, a release build and tests, then both sanitizers. Extra absolute paths add debug matrix entries. The bootstrap installs Swift only. The examples assume Neovim 0.12.6 at `/usr/bin/nvim` and three additional [Neovim releases](https://github.com/neovim/neovim/releases) with matching runtimes unpacked under ignored `.toolchain/nvim-VERSION/`. These installations are absent from a fresh clone. Adjust paths to the actual installations.

```sh
./Scripts/verify-linux                                  # current nvim
# Or run the same checks plus all three additional releases in Bash
PICOVIM_NVIM=/usr/bin/nvim ./Scripts/verify-linux "$PWD"/.toolchain/nvim-{0.10.4,0.11.7,0.13.0}/bin/nvim
```

To run just the deeper checks with Swift 6.4.3 after a debug test build, use the following.

```sh
swift build -c release -j 2 -Xswiftc -warnings-as-errors
swift test -c release -j 2 -Xswiftc -warnings-as-errors
for run in {1..15}; do swift test --disable-xctest --skip-build || break; done
swift test -j 2 --disable-xctest --scratch-path .build/asan --sanitize address
swift test -j 2 --disable-xctest --scratch-path .build/tsan --sanitize thread
```

All project tests use Swift Testing. The sanitizer runs omit the empty XCTest runner, which reported allocations in XCTest itself on this Linux toolchain. Keep leak detection enabled. See [performance](performance.md) for the release sampler and [handoff](handoff.md) for recorded outcomes.

For a complete matrix, use the command below in Bash. Provide the actual absolute paths of the three extra installations. This adds release probes, both sanitizers and release tests for every version, plus both plugin UI policies in debug and release. It fetches the pinned public sources once and removes them on exit. To reuse a trusted cache, export `PICOVIM_PLUGIN_ROOT` and omit `PICOVIM_VERIFY_PLUGINS=1`.

```sh
ASAN_OPTIONS=detect_leaks=1 PICOVIM_VERIFY_PLUGINS=1 PICOVIM_FULL_MATRIX=1 \
  PICOVIM_NVIM=/usr/bin/nvim ./Scripts/verify-linux "$PWD"/.toolchain/nvim-{0.10.4,0.11.7,0.13.0}/bin/nvim
```

## Mac verification

Use the [MacBook guide](macos-acceptance.md#run-automated-checks) for the full and offline commands, launch modes and desktop checks. The [Actions workflow](../.github/workflows/macos.yml) runs on `macos-15` for pull requests, manual dispatch and pushes to `development/macos-integration` only. A direct push to `main` needs a separate authorized dispatch. Match the run's head SHA to the tested commit. Check the job log or its seven-day `macos-verification` artifact on failure. The macOS 13 deployment floor needs its own test.

[`verify-macos`](../Scripts/verify-macos) reports the OS, architecture, RAM, toolchain, editor, SDK, [MessagePack](https://formulae.brew.sh/formula/msgpack) flags and linked libraries. Debug and release each require both probes, all portable tests, the [bitmap tests](../Tests/PicoVimMacTests/RendererTests.swift) and [native input tests](../Tests/PicoVimMacTests/InputAdapterTests.swift). The live renderer test draws ten scenes and a reset at 1× and 2×. Release also records bounded interaction and bitmap workloads.

Python 3 bounds each `--smoke-test` launch. Each build runs the native application with both strips, workspace only and Neovim-only presentation. It checks layout after resize, workspace navigation, a synthetic pointer click across splits, Visual copy to a private pasteboard, literal and pasted text, a mapped float, refusal of both Close and Quit, Save and a final Quit. It uses installed menu actions and requires the final saved edit on disk. The driver checks that the child PID and profile are gone. Interactive `--smoke` uses the same [disposable profile](../Sources/IsolatedNeovim/Smoke.lua) with normal input and the **system** clipboard. Copy or Cut changes that clipboard even in the disposable workspace.

[`verify-bundle`](../Scripts/verify-bundle) runs last. It builds `PicoVim.app`, checks the signature and that no library outside the bundle is linked, runs the bundled smoke workspace, then drives the real `picovim` launcher with `--wait`, `+3`, a path with a space, a forwarded environment variable and `:cquit 3`. Neovim uses disposable XDG folders. Expect `Verified bundled smoke workspace` and `Verified launcher wait, line, working directory, environment and exit status`. Run it alone after packaging changes. If another PicoVim from the same bundle identifier is running, the launcher talks to that instance.

For a local Neovim matrix, run the script once per installation with `PICOVIM_NVIM=/absolute/path/to/nvim`. To test a missing executable, run `PICOVIM_NVIM=/missing/picovim/nvim swift run picovim --demo`. To exercise startup errors and refusal without loading personal settings, run this after verification. The temporary path is printed for checking saved files.

```sh
(
  set -eu
  app="$(swift build -c release --show-bin-path)/picovim"
  work=$(mktemp -d /tmp/picovim-check.XXXXXX)
  echo "$work"
  cd "$work"
  mkdir -p config/nvim
  printf '%s\n' 'vim.o.confirm = true' "vim.cmd('sleep 1')" "error('disposable startup error')" > config/nvim/init.lua
  env -i PATH="$PATH" HOME="$work" TMPDIR="$work" LANG=en_US.UTF-8 \
    XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/data" XDG_STATE_HOME="$work/state" \
    XDG_CONFIG_DIRS="$work/etc" XDG_DATA_DIRS="$work/share" XDG_CACHE_HOME="$work/cache" \
    XDG_RUNTIME_DIR="$work" "$app"
)
```

After verifying the disposable save, remove only that temporary directory. A separate `swift run picovim` checks normal configuration loading. Keep fault injection and destructive tests out of that session.

### Disposable startup and exit checks

Use the [MacBook checklist](macos-acceptance.md#desktop-checklist) for visual, input and plugin checks. Use the temporary environment above for the following failure cases.

- [ ] In the disposable session, close during startup and again at hit-enter. Check that Return works during focus and resize. Type `iKeep me`, Escape, then Close and Quit. Cancel Neovim's prompt with Escape. Try `:set noconfirm`, close while resizing, verify refusal preserves the edit, `:write kept.txt`, retry and inspect the file.
- [ ] In a clean disposable buffer run `:sleep 5`. Type `iQueued` and Escape, then immediately Close. If input is still queued, expect a refusal. Return to the editor, confirm the edit arrived, save it and retry.
- [ ] Check `:qall`, Close and Quit, including repeated requests. In a fresh demo identify only its child with `pgrep -P <picovim-pid> -x nvim`. Terminate **that disposable child only** and verify the error sheet. Check recorded child PIDs are gone after each exit and the demo profile is removed.

### Held keys

`PressAndHoldTests` checks that the hold-to-repeat setting outranks a stored `ApplePressAndHoldEnabled` without writing it. Synthetic `NSEvent`s and `CGEvent`s posted to another process do not go through the press-and-hold path, so on a real Mac hold `j` in a long file: the cursor must keep moving until release, and with the setting cleared a held `e` must open the accent menu.

## Lightbulb, scope header, indent guides, colour previews and status bar

- `LightbulbTests` count `textDocument/codeAction` probes by wrapping `vim.lsp.buf_request_all`: one on resting on a line with an action, none on resting again, one on the next line, none with the bulb off or nvim-lightbulb loaded. The test server offers an action on lines containing "fixable". A bulb that shows must later hide, which caught the empty-notice bug.
- `ScopeTests` scroll a Lua buffer into nested functions and check the header's lines, place and width, the jump, and that treesitter-context keeps the job. `ScopeHeaderTests` place a header over one split and check clicks.
- `IndentGuideTests` cover nested indents, a blank line inside a block, a closed fold (folds change no line count or top line, so the redraw key includes the visible lines' screen height), a bordered float's cover and horizontal scrolling. `IndentGuideViewTests` compare pixels with guides on and off, under a float and cleared.
- `ColorPreviewTests` check each hex form, a name only in CSS, rejected near-misses, screen places, and that a pick is written back as one undo step and refused once the text changed. `ColorPreviewViewTests` check a bar's colour in pixels, no bar under a float, and the picker's queue with writes held open.
- `StatusBarTests` use a hand-written lualine-style line to check runs, colours, cell places, one bar per split and one for `laststatus=3`, and nothing without lualine. `NativeStatusBarTests` check segments, pills, menu matching and click pass-through. The pinned lualine scenario checks the bar follows NORMAL to INSERT.
- Window-animation tests hold the animation clock (`holdWindowMotion`) while they read a slide. Under load, a slide could otherwise move between two reads.

