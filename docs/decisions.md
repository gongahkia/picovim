# Engineering decisions

## M0–M1

| Choice | Consequence and alternative considered |
| --- | --- |
| Spawn the selected Neovim over stdio | The user's executable, runtime, config and plugins stay together. A bundled Neovim or linked editing engine would add update and compatibility responsibilities. Finder's environment may differ from a login shell. Provide explicit discovery and an override on Mac. |
| Swift 6, SwiftPM, one core library | Linux tests cover the real protocol. The AppKit host shares the same Swift types. The package declares macOS 13 as a provisional build floor. Verify it with Xcode before promising support. |
| System msgpack-c | A mature streaming parser handles partial and adjacent objects. Keep C storage inside the codec. A future app bundle needs a deliberate library distribution strategy. |
| Single serial connection and bounded snapshots | Retain only the newest complete frame for the renderer, with copy-on-write rows. Skip polling and per-notification Swift tasks that could reorder updates. The transport has one audited `@unchecked Sendable` boundary. |
| Negotiate features before startup | Discover methods, event names, type IDs and UI options instead of inferring them from version strings. Early attachment lets users answer blocking startup prompts. |
| Start with `ext_linegrid` | Neovim composes existing UI, including plugin floats. We considered `ext_multigrid` for split controls. It transfers positioning, stacking and input routing to PicoVim. [M4](#m4) keeps a single grid. |
| Snapshot Neovim relationships on demand | One fixed `nvim_exec_lua` query gives related windows and buffers from one editor turn. It relies on the built-in Lua API. Do not run a query per cell or keep an authoritative tab model. |
| Explicit safe quit | `:silent qall` returns unsaved-change errors on the tested versions. Plain `:qall` blocked for hit-enter on 0.10.4 and 0.11.7. Force is an explicit discard operation. |

### Compatibility findings

- Neovim 0.12.6 can send a zero-repeat trailing space. Treat this as an empty run and reject negative repeats.
- In the 0.11.7 and 0.12.6 tests, filling the input queue completely caused later calls to accept zero bytes even after a delay. Bound bursts, let Neovim consume each chunk and advance by its reported byte count. Clipboard paste uses its own API.
- On Swift 6.4.3 for Linux, [Foundation](https://github.com/swiftlang/swift-corelibs-foundation/blob/swift-6.4.3-RELEASE/Sources/Foundation/Process.swift#L1073-L1106) releases its run loop source in `waitUntilExit()`. Running it directly in the detached exit callback intermittently left a 32-byte weak reference allocation at program exit, also reproduced with `/usr/bin/true` alone. Join a short-lived Linux worker for this cleanup before notifying the RPC queue. This costs one extra thread at exit only. Use the direct call if thread creation fails. Recheck this workaround on toolchain changes.

## M2

| Decision | Reason and tradeoff |
| --- | --- |
| A package-internal presentation target | Geometry, style resolution and the window session can be exercised with live frames on Linux. The core stays usable by non-graphical clients. SwiftPM adds the Mac targets only on a Mac host. |
| One invalidated view and full-frame repaint | The stream may omit intermediate flushes. Dirty regions from the newest delta alone would miss earlier edits. Bound the work to AppKit's exposed clip and consider row damage only with measured need and tests across frame gaps. |
| Core Text and Core Graphics first | Fixed glyph positions keep ASCII aligned. Shape other clusters within their assigned cells. This trades cross-cell ligatures for reliable origins. Keep Metal deferred until the [performance criteria](performance.md#mac-acceptance-plan) are met. |
| Mode indices and revisioned highlights | Re-read cursor attributes at each flush and rebuild the palette after a definition or default change. All four sampled Neovim versions accepted `ver150`. Keep the percentage in the frame and limit the bar to one cell. Respect transparent cursor highlights. |
| Coalesce viewport changes, never protocol deltas | Wait for one resize response at a time. A redraw may reflect a clamped grid. Feeding that result back into the size queue could create a loop. |
| One asynchronous owner for close and quit | Wait through startup and drain accepted input before quitting. Refusal resumes the same editor. Neovim and its autocommands decide whether a normal quit succeeds. |
| Keep modal prompts interactive | On 0.10.4–0.12.6, hit-enter can defer both focus and resize. A shared focus and input queue stalled the answer. Separate their workers. Use `nvim_get_mode` for pending close and leave [`'confirm'`](https://neovim.io/doc/user/options/#'confirm') under user control. Cursor styles alone do not identify a dialog. |
| Check queued input before normal quit | All four versions accepted keys during a slow callback and then quit before applying them. Acknowledgement from [`nvim_input`](https://neovim.io/doc/user/api/#nvim_input()) only covers enqueueing. A non-consuming `getchar(1)` check in the same command as `:qall` can require a retry. It leaves mappings and input processing to Neovim. |
| Resolve disconnects against child exit | A final query can race `:qall`. Stop writing on EOF, `ECONNRESET` or `EPIPE`. Waiting indefinitely stranded an idle window. Failing at the first deadline masked real exit codes when Foundation was slow to reap the child. Give the disconnected process one bounded interval after requesting termination to report its status. |

The Mac renderer handles common `guifont` names and point sizes. Full option escaping, `guifontwide`, alternative fonts, hyperlink interaction and text blinking remain open. Cursor blinking is deferred. When added, use the current mode's blink timings and a cancellable main-actor timer that invalidates only the cursor, stops on loss of focus or busy state and resets on movement or mode changes.

## M3

- Share the bounded input worker across keys, clipboard and pointer actions. Use Neovim's own paste, selection and mouse APIs. Leave the user's clipboard provider and registers under Neovim's control. Explicit Command passthrough is available for conflicts.
- Select All feeds an unmapped Escape and `ggVG` through Neovim's input loop. In Insert mode a nested `:normal!` restored Insert when the RPC returned, leaving Copy without a selection. Command punctuation uses Neovim key names, including `Char-62` for `>`. Neovim parsed `<D-gt>` as text.
- Copy and Cut reject selections above 15 MiB in Neovim, leaving room for metadata inside the decoder's 16 MiB incoming message limit. An oversized response otherwise terminated the connection. Paste sends outbound data and keeps its separate 32 MiB limit.
- The Xcode 16 SDK exposes `NSTextInputClient` as a nonisolated Objective-C protocol. The editor view stays on the main actor with dynamic checks at just that conformance. Moving it into the Mac library lets native tests exercise the production callbacks directly.
- Keep the interactive fixture separate from the Space-driven demo. It covers the configuration patterns found during read-only inspection, including Space mappings, split-right, hidden buffers, Ctrl-P, Ctrl-N and terminal entry. These standalone mappings exercise routing. Actual plugin interaction requires separate tests.

## M4

- Keep native tabs opt-in. Dynamic `ext_tabline` plus a real viewport resize removes the duplicate tab row. A flag change or same-size resize alone left the previous row visible in a real embedded session. Respect a custom `tabline` instead of replacing it.
- Use physical space between sections of grid 1. This leaves all original cells visible without writing the user's `winbar`. The tradeoff is some blank space in mixed splits and temporary fallback around overlays. Full multigrid would transfer independent grid lifetimes, float anchors, message placement, z-order and input hit testing to PicoVim. Defer that cost unless desktop testing demonstrates a need.
- Prefer narrow AppKit controls over a view per buffer. Labels use real handles and parent names for collisions. Close is independently validated in the editor even if the menu was built before a save, rename or switch.

## M5 and integration

- Run pinned plugins only in disposable profiles on explicit request. Exercise the action and resulting editor state in both tab policies. Two older Neovim ranges need alternate Gitsigns or Treesitter revisions. Keep the pins, upstream names and tests together and leave downloads outside the package.
- ThreadSanitizer reported a race on the RPC queue reference when a detached launcher constructed the entire connection. Allocate the connection before starting the worker, keeping only synchronous launch and reader setup on it. Signal process collection independently of the RPC queue. A stuck `VimLeavePre` exposed a separate leak after a disposable quit timed out. Only test and probe cleanup may escalate that failure.
- Keep the original deadlines. Run cases inside the busiest process suites serially while suites still overlap. Unrestricted simultaneous launches on a loaded host left already exited peers awaiting Foundation collection for seconds. One explicit four-session test checks independent mappings and PIDs under concurrent launch.

## M7

- Pass files and startup commands as `nvim --embed` arguments rather than `:edit` after attachment. Neovim then applies `+N`, `-O` and swap file handling exactly as in a terminal. Only a parsed subset is forwarded, after `--` for paths, and options that would replace the embedded UI are refused in the core.
- Use one app process with a window per Neovim. The command line talks to the running app through distributed notifications with a request ID, instead of a URL scheme. A web page can trigger a URL scheme, and file paths plus startup commands should not be reachable that way. The launcher forwards its environment so project-local `PATH` changes reach Neovim.
- Launch the app with `createsNewApplicationInstance` only when no instance runs. The launcher is the same bundle executable, and Launch Services could otherwise mistake it for the running app.
- Capture the login shell once per app launch with `-l -i`, because many users set `PATH` in interactive startup files. A measured interactive zsh with nvm took 3.5 s on the Intel MacBook Pro, so the limit is 10 s and starts at app launch. Skip capture when `TERM` is present.
- Quit closes windows sequentially through each window's existing protected path. It stops at the first refusal. Checking every buffer first would duplicate Neovim's own quit logic and miss autocommands.
- In Mac shortcut mode ⌘=, ⌘−, ⌘0, ⇧⌘N and ⌃⌘F reach the menus. Users who map those chords can choose Neovim command keys.
- Keep the SwiftPM resource bundle in `Contents/Resources`. The generated `Bundle.module` accessor looks only at the bundle root, which code signing rejects, and traps when it finds nothing. `IsolatedNeovim` checks the packaged location first.
- Bundle msgpack-c with `@rpath` and sign ad hoc. Hardened runtime and notarization wait for an owner signing decision. The bundle identifier `io.github.gongahkia.picovim` is a placeholder the owner can change with `PICOVIM_BUNDLE_ID`.
- Swift 6 inferred main-actor isolation for an `NSWorkspace.openApplication` completion written inside a main-actor method. Launch Services calls it on its own queue and the runtime check trapped. Completions that cross queues are explicitly `@Sendable` and hand over through a lock.

- Follow the current buffer through a read-only autocommand observer rather than requiring `:set title`. Most configurations leave `title` off, and the native title bar also needs the path, `buftype` and modified state for the proxy icon and edited dot. A user `titlestring` still wins for the text.
- Build Open Recent from `NSDocumentController.recentDocumentURLs` instead of the private menu name AppKit's nibs use.
- Draw the icon in code at packaging time so the repository holds no binary artwork and the design stays original.

- Animate the cursor as four independently eased corners, as Neovide does, but drive it with a one-shot `Timer` only while it moves or blinks. macOS 13 has no `NSView` display link and an always-running link would cost battery on an idle editor.
- Zoom changes the real font immediately and animates a layer transform from the old scale. Interpolating the font size would resize Neovim's grid on every frame.
- Translucency applies to default-background cells only, like Ghostty's `background-opacity-cells`. Painting every cell translucent made highlighted text hard to read.
- The palette lists menu items found at open time instead of a second command registry, and Neovim items from one read-only request. It never edits configuration: Edit Neovim Config opens the file in Neovim like any other.
- Detect a cleared `Normal` background through `nvim_get_hl` in the read-only title observer. `default_colors_set` reports black for a dark `background` when `Normal` has none, which is indistinguishable from a black theme.
- Build native interfaces for widely used plugins (owner decision, 16 December 2026) instead of only keeping plugin UI in the grid. Packages, notifications and progress, problems and Go to File come first. Each reads through public plugin APIs, acts through the plugin's own functions and leaves the plugin's own UI available. This supersedes the earlier "no plugin replacements" rule and the opt-in experiment in the roadmap.
- Make every native surface optional (owner request, 16 December 2026). A surface that is off has no menu item, so its ⌘ key reaches Neovim, and a ⌘ key the user mapped in Neovim (`maparg` in Normal, Visual and Insert) reaches Neovim even with the surface on. Native UI talks to Neovim only through Lua and `rpcnotify`, never `ext_messages` or `ext_cmdline`, so switching a surface off changes nothing in the grid.
- Search files in PicoVim's own process with ripgrep (then `git grep`, then `grep`) instead of `:grep`, so Neovim never blocks and results stream with a cap. Results go back to Neovim through the quickfix list. Replace in Files is literal only, because ripgrep's and Vim's regular expressions differ, and leaves every change in an unsaved buffer.
- Source Control runs git, never discards, and uses gitsigns only when the user has loaded it; requiring it here would start it without their configuration. The debug toolbar follows nvim-dap through its listeners and claims no function keys.
- Run code actions and rename through Neovim's own `vim.lsp.buf` functions and show their questions natively by standing in for `vim.ui.select` and `vim.ui.input`, instead of requesting `textDocument/codeAction` and applying edits in PicoVim. Neovim keeps resolving, commands, workspace edits and position encodings, and every plugin that asks through `vim.ui` gets the same native menu. The stand-in is installed only while Neovim's own functions are in place, so dressing.nvim, Snacks and telescope-ui-select keep theirs, and every request is answered, with nil when dismissed, so no callback is left waiting.
- Go to Symbol asks language servers through `vim.lsp.buf_request_sync` and jumps with `vim.lsp.util.show_document`, so the client's position encoding and Neovim's jump list apply. These and the location list are bucket 1: built-in Neovim features, with no plugin assumed.
- Plan a sidebar that takes columns from the grid instead of floating over it (planning, 16 December 2026). Neovim is resized, so nothing it draws is hidden, mouse positions stay exact, and the file tree plugins keep working in the grid beside it. The sidebar is hidden until toggled.
- Blame whole saved files in PicoVim's process and show nothing for unsaved buffers (16 December 2026). One `git blame` per file version makes cursor moves free, and runs outside Neovim so it never blocks editing. Blaming a modified buffer would mean sending its text with every change; until it is written, its line numbers do not match Git's, so the honest answer is none.
- Render the Markdown preview with TextKit from a small block parser rather than in a web view (16 December 2026). A web view would start a separate process of several tens of megabytes on an 8 GB machine, bring JavaScript and remote content into the editor, and need a Markdown library. TextKit's text blocks and tables cover what notes and READMEs use; remote images are never fetched.
- Keep the file strips' dragged order in Neovim, in a Lua global the workspace query returns, rather than renumbering buffers or keeping it per window (16 December 2026). Buffer numbers cannot change, every strip must agree, and a global survives window rebuilds without touching options the user can see. `:bnext` keeps Neovim's order, as with bufferline's own ordering.
- Reopen a folder's session automatically and say so, instead of asking (16 December 2026). A question at every launch is friction, and the session only ever contains the user's own files; it restores only into an untouched start and never when files or commands are given. Sessions use fixed `sessionoptions` without options or globals, so a saved session can never override the user's configuration, and they live in PicoVim's own folder rather than the project. Session plugins and an ungrouped `SessionLoadPost` autocommand take over.
- Breadcrumbs and the scrollbar arrive by `rpcnotify` observers rather than `ext_multigrid` (16 December 2026). `win_viewport` would need multigrid, which changes how every window is drawn; a debounced observer sending binned marks keeps one grid and a payload that does not grow with the file.
- Start Neovim on a detached task as the window appears, and read the login shell from the top of `main`. Keep the interactive shell (`-i`) by default because tool managers often set `PATH` in `.zshrc`; offer a login-only read for profiles where that file is slow.
- Let the fallback background take priority over the default background Neovim reports, and pass it only when the title observer says `Normal` has none. Neovim reports black for a cleared `Normal`, so letting the report win kept reverse video black under transparent.nvim.
- Adopt Ghostty's appearance once, on a first launch with no saved appearance, instead of shipping one person's look as the default. The import only reads Ghostty's configuration and theme files and refuses theme names containing a path.
- Option stays a text key by default because accented input matters more than `<M-…>` for most layouts. Ghostty and iTerm make the same choice. Left, right or both can send Meta, read from the device-dependent modifier bits; an event that reports neither side counts as both.

- **17 December 2026: working is not enough.** The owner decided that a grid feature which already works can still earn a native surface, because PicoVim's value is feeling like a native Mac app on the user's own Neovim binary. The first case is native hover, diagnostics and signature help ([running to-do](native-ui.md#running-to-do-17-december-2026) item 20), reversing the 16 December choice to leave them to Neovim's floats. Plugins that the user installed for the same job still win, and every surface keeps its switch.

- **17 December 2026: the right-click menu is Neovim's.** The native menu shows Neovim's `PopUp` menu rather than a list of PicoVim's own, so Neovim's defaults, the user's `:amenu` items and plugins' items all appear and each runs through `:emenu`. PicoVim adds only spelling (from `spellsuggest`) and its language panels. `:emenu` refuses a range from a script, so Visual items run after `gv`. The click position comes from `screenpos()` and `virtcol2col()` instead of a synthetic mouse event, which would open Neovim's grid menu.

## Design research

- [Nvmm](https://github.com/sfsam/Nvmm) illustrates native presentation, a helper CLI and buffer-oriented workflows. Preserve distinct workspace and file controls in PicoVim.
- [Veil](https://github.com/0x1b2c/Veil) documents system Neovim discovery, a line-grid client and optional native tabs. Keep existing plugin tablines available.
- [VimR](https://github.com/qvacua/vimr) separates a Swift API layer from a Cocoa view and workspace components. Keep presentation dependencies outside the protocol target.
- [Neovide](https://neovide.dev/command-line-reference.html) documents a multigrid opt-out and its effect on rendering features. Treat the simpler composition path as a compatibility tool.
- [nvim-gpui](https://github.com/imkerberos/nvim-gpui) calls out version-dependent UI payloads, IME and font handling. Exercise multiple Neovim versions and test actual Mac typography separately.
- [Ghostty's font settings](https://ghostty.org/docs/config/reference) illustrate fallback faces and cell metrics. PicoVim gets cell occupancy from Neovim and needs no terminal width table.

The implementation follows the [Neovim API](https://neovim.io/doc/user/api/), [UI event](https://neovim.io/doc/user/api-ui-events/), [startup](https://neovim.io/doc/user/starting/), [windows](https://neovim.io/doc/user/windows/) and [tabpage](https://neovim.io/doc/user/tabpage/) contracts. No editor codebase was forked or vendored.

## Dependencies and licensing

The project owner deferred PicoVim's own license selection. No project license is granted here.

- [msgpack-c](https://github.com/msgpack/msgpack-c/tree/c-7.0.2) is dynamically linked from the system. See its [copyright](https://github.com/msgpack/msgpack-c/blob/c-7.0.2/COPYING), [Boost Software License 1.0](https://github.com/msgpack/msgpack-c/blob/c-7.0.2/LICENSE_1_0.txt) and [notice](https://github.com/msgpack/msgpack-c/blob/c-7.0.2/NOTICE).
- The native picker mirrors Telescope rather than replacing it: Telescope keeps its finders, sorters, previewers and actions, and PicoVim only replaces its prompt, moves its selection and types keys into its prompt. Return and Escape are typed, not called as actions, so the user's mappings decide what they do. The hook is per picker (a completion callback and a wrapped `set_selection` on that picker object), so nothing global in Telescope changes. Telescope's floats still exist under the panel; hiding them would mean fighting its layout code (17 December 2026).
- The app carries its notices in `Credits.html`, which AppKit's standard About panel shows without code. A bundled library is matched to its notice by a `data-library` stem, and `bundle-macos` fails without one, so a new dependency cannot ship unattributed (17 December 2026).
- [`release-macos`](../Scripts/release-macos) signs inside out (libraries, then the app) with the hardened runtime and no entitlements: PicoVim only spawns the user's Neovim, which the runtime allows. Notarization uses a `notarytool` keychain profile, so no Apple credentials pass through the script or the repository. The app is stapled before the final zip so it opens offline, and the disk image is signed, notarized and stapled separately. Unsigned runs say they are not for distribution (17 December 2026).
- [Neovim](https://github.com/neovim/neovim/blob/master/LICENSE.txt) runs as a separately installed executable. No runtime or plugin code is bundled.
- [Optional test sources](../Tests/Fixtures/plugins.lock) are checked out separately. lazy.nvim, Snacks, which-key and nvim-treesitter use Apache-2.0. Bufferline uses GPL-3.0 and nvim-tree uses GPL-3.0-or-later. Telescope, Plenary, Neo-tree, Nui, Oil, lualine, nvim-cmp, cmp-buffer, blink.cmp, Gitsigns and nvim-web-devicons use MIT. Each upstream checkout retains its license.
- [Swift](https://www.swift.org/install/linux/), Ubuntu's ncurses runtime and Arch's libxml2 compatibility package are optional local bootstrap downloads. Keep the toolchain and build products out of Git. Review redistributable dependencies, notices and signing as part of packaging.
