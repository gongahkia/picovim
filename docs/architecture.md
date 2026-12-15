# Architecture

The user's `nvim --embed` owns editing. `PicoVimCore` speaks MessagePack-RPC to that process and reduces the UI event stream. `PicoVimPresentation` turns flushed frames into screen geometry and routes actions back to Neovim. [SwiftPM](../Package.swift) adds `PicoVimMac` (AppKit input and drawing) and `PicoVimApp` (menus, window and lifecycle) only on macOS. The portable `picovim-probe` uses the same connection without a window. `IsolatedNeovim` supplies disposable profiles for probes, tests, demo and smoke modes.

## Source map

| Change | Follow the path |
| --- | --- |
| Input and clipboard | [Menus](../Sources/PicoVimApp/Application.swift) and [EditorView](../Sources/PicoVimMac/EditorView.swift) → [KeyboardAdapter](../Sources/PicoVimMac/KeyboardAdapter.swift), [Keyboard](../Sources/PicoVimPresentation/Keyboard.swift), [Composition](../Sources/PicoVimPresentation/Composition.swift), [Pointer](../Sources/PicoVimPresentation/Pointer.swift) → [ordered actions](../Sources/PicoVimPresentation/EditorAction.swift) → [input bytes](../Sources/PicoVimCore/InputBytes.swift) or [editing commands](../Sources/PicoVimCore/Editing.swift). |
| Rendering | [RPCConnection](../Sources/PicoVimCore/RPCConnection.swift) → [LineGrid](../Sources/PicoVimCore/LineGrid.swift) → [Screen](../Sources/PicoVimPresentation/Screen.swift) and [geometry](../Sources/PicoVimPresentation/GridGeometry.swift) → [GridRenderer](../Sources/PicoVimMac/GridRenderer.swift) and [GridFont](../Sources/PicoVimMac/GridFont.swift). |
| Tabs | [Workspace events and actions](../Sources/PicoVimCore/Workspace.swift) and [snapshot](../Sources/PicoVimCore/EditorState.swift) → [projection](../Sources/PicoVimPresentation/WorkspaceProjection.swift) → [split geometry](../Sources/PicoVimPresentation/FileStripLayout.swift), [host](../Sources/PicoVimMac/EditorHost.swift) and [controls](../Sources/PicoVimMac/TabStrip.swift). |
| Close and Quit | [EditorWindowController](../Sources/PicoVimApp/EditorWindowController.swift) → [WindowSession](../Sources/PicoVimPresentation/WindowSession.swift) → [NeovimSession](../Sources/PicoVimCore/NeovimSession.swift) and [process](../Sources/PicoVimCore/EmbeddedProcess.swift). Refusal returns control to the same window. The [app delegate](../Sources/PicoVimApp/Application.swift) closes windows one at a time on Quit. |
| Opening and launch | [Launcher](../Sources/PicoVimApp/Launcher.swift) and [requests](../Sources/PicoVimApp/RemoteRequest.swift) → [app delegate](../Sources/PicoVimApp/Application.swift) → [LaunchOptions and Preferences](../Sources/PicoVimPresentation/LaunchOptions.swift) → [ShellEnvironment](../Sources/PicoVimCore/ShellEnvironment.swift) and `NeovimSession.launch(arguments:)`. Packaging is [bundle-macos](../Scripts/bundle-macos) and [Info.plist](../Packaging/Info.plist). |
| Reproduction | [Profiles](../Sources/IsolatedNeovim/IsolatedNeovim.swift), [probe](../Sources/PicoVimProbe/main.swift), [portable tests](../Tests/PicoVimCoreTests), [Mac tests](../Tests/PicoVimMacTests), [live app driver](../Sources/PicoVimApp/ApplicationSmoke.swift) and [plugin fixtures](../Tests/Fixtures). |

## Startup and transport

1. `NeovimSession.launch` checks an explicit URL, then an absolute `PICOVIM_NVIM` override, then `PATH`. An invalid explicit choice fails. Mac discovery also checks `/opt/homebrew/bin` and `/usr/local/bin`. Normal launch inherits the environment and working directory. The only argument is `--embed`. Configuration and buffer loading follow [Neovim startup](https://neovim.io/doc/user/starting/#--embed).
2. `EmbeddedProcess` uses Foundation `Process`. A private Unix socket pair backs child stdin and stdout. There is no listening endpoint in PicoVim. Nonblocking parent I/O handles short writes and suppresses SIGPIPE locally. A separate pipe drains stderr and keeps the last 4 KiB for an abnormal exit.
3. `RPCConnection` confines mutable state and msgpack-c to one serial dispatch queue. A short-lived thread runs the synchronous launch. Read sources handle arbitrary transport chunks. The decoder copies each object before releasing its C storage. Responses resolve by ID, redraws are consumed in order and unsupported inbound requests receive an error.
4. Before attaching, `nvim_get_api_info` supplies the channel, version, API level, required methods, UI options, event names and buffer extension ID. Advertise a UI client via `nvim_set_client_info`. Request `ext_linegrid` and RGB where advertised. Fail clearly if the required protocol is missing or disabled.
5. `nvim_ui_attach` releases the [embedded startup barrier](https://neovim.io/doc/user/api-ui-events/#ui-startup). Its response permits input. It does not imply `VimEnter` or a rendered screen. Consume frames immediately so users can respond to startup prompts.

### Windows, the launcher and the environment

The app delegate owns any number of window controllers, each with one `WindowSession` and one Neovim. Arguments after `--embed` come only from [`LaunchOptions`](../Sources/PicoVimPresentation/LaunchOptions.swift): startup commands, a small set of pass-through options, then `--` and absolute paths. `NeovimSession.validateArguments` refuses options that would replace the embedded UI. The window's working directory is `--cwd`, a single folder argument, the launching directory, the first file's folder, then home.

The `picovim` script runs the bundle executable with `--launcher`. That client parses and absolutizes its arguments, starts the app with `--service` if no instance is running and posts a distributed notification carrying a request ID, the arguments and its environment. It repeats every half second until the app answers `opened` or `failed`, and the app ignores IDs it has handled. With `--wait` it stays until `closed`, which carries Neovim's exit status, or until the app terminates. Notifications stay within the user's session. A request can do no more than running `nvim` in that user's terminal.

A launch without `TERM` (Finder, the Dock, `open`) starts one capture of `$SHELL -l -i -c` printing `env -0` between random markers. Output is parsed as soon as the closing marker arrives, since a grandchild may keep the pipe open. The shell gets no input and 10 seconds before termination. Shell and terminal variables are dropped and the result is merged over the inherited environment. Windows await it just before launching Neovim. Windows from the launcher use the request's environment, and New Window copies the front window's.

For normal windows a second session-local autocommand group ([Title](../Sources/PicoVimCore/Title.swift)) sends `picovim_title` with the current buffer's absolute name, `buftype`, `modified` and working directory, deduplicated and scheduled after the event. It only reads state. The controller sets the title, subtitle, proxy icon and edited dot, and passes real files to `NSDocumentController` for Open Recent. PicoVim has no `NSDocument` types, so a small `NSDocumentController` subclass routes recent items to the Finder open path, and the submenu is rebuilt from `recentDocumentURLs` each time it opens. AppKit fills it automatically only for nib menus. `set_title` from Neovim, sent when the user enables `title`, replaces the name.

## Redraw and rendering boundary

`LineGrid` reduces each parameter tuple in every `redraw` notification. One screen, grid 1, contains Neovim's composed result. Resize, clear, partial lines, compressed cell runs, scroll rectangles, the visible cursor, mode, default RGB colors and basic highlight attributes are retained. Highlight inheritance resets per line call. Empty continuation cells and combining text are kept exactly at the supplied cell indices. Cursor coordinates are zero-based screen cells, distinct from a buffer cursor's line number and byte offset.

Only `flush` publishes a `Frame`. A redraw may span notifications and a single notification may contain several flushes. Value snapshots share unchanged rows through Swift copy-on-write. A single-consumer stream retains the newest complete snapshot for a slow renderer. Sequence numbers may skip. Unknown event names and extra trailing fields are ignored. Invalid coordinates, malformed runs and unsupported grids fail the stream. The current bounds are 8,192 per axis, 1,048,576 cells and 16 MiB per incoming RPC message.

## From frame to pixels

1. One main-actor `WindowSession` reads the stream. A `Screen` references the latest frame and refuses a sequence at or below its predecessor's. The reducer receives every delta. Only the finished snapshots may be coalesced by `bufferingNewest(1)`. There is no extra drawing queue.
2. The palette resolves missing RGB values against `default_colors_set`, swaps foreground and background for reverse video, and uses the special color for underlines. ID 0 represents defaults. A revision travels with the frame, so a changed default or reused highlight ID invalidates the palette even across skipped frames. Row iterators walk contiguous highlights and text directly in shared storage.
3. `mode_change` selects an index in the current `mode_info_set` table. Missing or disabled styles use a block. Attribute 0 inverts the underlying cell. Respect `busy_start` / `busy_stop`, cursor blend, explicit colors and bar percentages. Blocks and horizontal bars cover both cells of a wide glyph. A vertical bar starts at its leading edge. An inactive window shows an outline.
4. On a new frame the flipped AppKit view requests a full invalidation. `GridRenderer` clears the exposed bounds, then paints disjoint row strips with cell backgrounds, glyphs and decorations, followed by the cursor. The clip includes any area vacated during resize. No stale region depends on an intermediate frame. There is no idle repaint timer.

### Typography and geometry

`GridFont` tries the names and `:h` sizes in `guifont`, falling back to the 14 pt monospaced system font. It builds regular, bold, italic and combined faces. Advance, ascent, descent, leading, a point of spacing and `linespace` determine the cell and baseline. `GridGeometry` rounds to backing pixels, uses a top-left origin and a four-point inset, and fits whole cells. It clamps requests to at least 12×3 and within the reducer limits. Backing scale and font changes recompute the viewport.

[Core Text](https://developer.apple.com/documentation/coretext/ctfontdrawglyphs(_:_:_:_:_:)) draws printable ASCII in batches at fixed cell offsets. Each other Neovim cluster gets an independent clipped box, including its empty continuation cell if present. Core Text handles combining marks and fallback. Oversize glyphs scale down inside their allocation. Installed Symbols Nerd Font Mono can supply missing private-use glyphs. The cache holds up to 512 short shaped lines per font selection and 256 RGB colors. A local transform restores upright text at each baseline.

### Viewport and focus

Only viewport or metric changes submit sizes. A queue holds one in-flight `nvim_ui_try_resize` and the newest desired size, deduplicating against the last successful request. Failure invalidates that acknowledgement. Redraws record Neovim's actual size without echoing it as a request. The old frame remains clipped to the view until a new flush. Key-window changes invalidate the cursor and send `nvim_ui_set_focus` when advertised.

## Commands and state

`KeyboardAdapter` uses physical codes only for editing keys. `KeyStroke` keeps layout-produced Shift/Option text, named keys, Control and Command chords, and application shortcuts distinct. Only committed text escapes literal `<` as `<LT>`. Key repeat enters the same ordered path. A single worker coalesces wakeups, never payloads.

Printable input uses AppKit's [text input client](https://developer.apple.com/documentation/appkit/nstextinputclient). Its virtual document covers the marked text only. Selection and query ranges use UTF-16, expand to grapheme boundaries and reject unsafe replacements. The underlined overlay and candidate rect follow the grid cursor. `insertText` or `unmarkText` commits once. Escape cancels composition locally. Arbitrary reconversion of earlier buffer text is unsupported because the composed screen has no general mapping to editable buffer offsets.

`nvim_input` reports bytes queued. Large bursts are split at UTF-8 and key notation boundaries. Advance only by the acknowledged byte count. Never replay an accepted prefix or blindly retry a timed-out action. Give Neovim a turn between chunks and report a persistent stall or impossible count. Observe the matching redraw or buffer change to confirm the edit.

The main-actor queue holds at most 256 actions and 4 KiB of pending key notation. A full queue rejects new input with audible feedback. Read the pasteboard at delivery so Copy followed by Paste stays ordered. Copy reads `getregion` without yanking. Copy and Cut check the 15 MiB selection limit inside Neovim before returning text. Cut writes first, then checks the window, buffer, changedtick, range, mode and text again before deleting into the black-hole register. Paste calls `nvim_paste` with CRLF handling and phase −1, preserving Neovim's own mode-specific handler and cancellation. The single-transaction paste limit is 32 MiB. Open passes a literal path to `nvim_cmd`. No persistent mappings, provider changes or option changes are required.

`mouse_on` and `mouse_off` gate AppKit events by the displayed mode. Translate flipped points using the last displayed grid and current cell metrics. Ignore margins on press and clamp drags and releases. Route buttons and wheel steps through `nvim_input_mouse` on grid zero. Neovim decides multi-click, selection, separator and float behavior. Only adjacent drags with matching button and modifiers coalesce. Accumulate precise deltas through momentum at one tick per three rows or six columns. The editor's `mousescroll` setting determines the actual movement.

## Workspaces

`state()` reads buffers, tabpages, windows, focus, geometry, option flags and floating status in a single editor turn. `WorkspaceProjection` derives one shared list of listed files, names and view counts. Handles identify objects even after a rename or reorder. Closed, unlisted or special targets and shared or modified files are protected by live checks. [Close File](product.md#closing-a-visual-file-tab) rechecks after switching and only uses non-forced deletion.

Only windows requesting native tabs install a session-local autocommand group. Buffer, tab, split and relevant option changes coalesce into one scheduled RPC invalidation. The serial transport tracks the latest revision and the last revision that invalidated file metadata. A single reader prepares snapshots off the main actor and drops results superseded on the wire, including across UI option changes.

For a focus, viewport or tab selection change with the same metadata revision, the query reads live window relationships and checks the buffer count and last handle. If they still match, reuse the last immutable buffer array, labels and index. A buffer event marks the entire collection dirty even if a newer layout event supersedes it. Public `state()` always reads everything. Native actions share the input queue and refresh even on refusal. Ordinary cursor movements, typing within a dirty buffer and grid redraws do not request state.

Use `TabMoved` when available, with a `CmdlineLeave` fallback for `:tabmove`. With an external tabline the reducer also compares the ordered handles in `tabline_update`. This catches moves made by plugins with `:noautocmd`, without querying state on changes to labels alone. Metadata changes that suppress every event can remain stale until the next metadata invalidation. Close always validates in Neovim. Neovim 0.13 replaced `BufModifiedSet` with `OptionSet modified`. The observer checks for both capabilities.

## Native strips

Normal launch uses Neovim's composed UI. `--tabs` opts into both levels. `--workspaces` requests only the top bar. `--no-tabs` disables observation and leaves composition entirely to Neovim. The smoke workspace requests both levels by default. The AppKit strip reuses buttons for just the visible slice of the shared collection. Overflow arrows and wheel movement change the slice. Active selection follows handles, including after keyboard navigation.

`FileStripLayout` reserves 25 points per distinct split start row, aligned to backing pixels. It reduces the requested grid height, then maps row bands of the complete flushed grid into the remaining space. In mixed layouts the renderer repaints a tall neighboring split continuously, leaving its unused space above the status line. Pointer translation and the IME anchor use the same map. A mismatched screen and layout keep the underlying grid intact until the new geometry arrives.

Floating windows, command-line input and completion temporarily suspend interior bands without resizing. The top strips can remain because they never bisect the grid. Custom winbars, narrow splits, special buffers and insufficient height trigger fallback. Plugins that suppress structural events or draw unannounced overlays may still need `--workspaces` or `--no-tabs`.

`observe` attaches to a selected buffer without downloading initial text. The single-consumer event stream keeps up to 32 invalidation hints, including changed ticks and detachments. A null tick represents preview text. Fetch the needed range with `lines`. The client does not mirror files or poll on every frame. Unloaded buffers and reloads may require reattachment.

## Responsibilities of optional UI extensions

| Capability | What PicoVim must handle |
| --- | --- |
| `ext_linegrid`, active | Apply ordered screen updates. Neovim composes splits, messages, tabline and floats into grid 1. |
| `ext_tabline`, opt-in | Enable after attachment for `--tabs`, `--workspaces` or the smoke workspace. The native strip reserves 30 points above the grid. A custom `tabline` hands presentation back to Neovim. Each transition changes the viewport because an option toggle alone can leave the old tab row in place. `tabline_update` lacks per-window selections, so both tab levels use the same state query. |
| `ext_multigrid`, deferred | Position window grids with `win_pos`, handle hide, close and destroy separately, compose `win_float_pos` with anchors and version-dependent ordering, place messages and route input. Explicit per-grid resizing transfers ongoing size management to the UI until reset. |
| External cmdline, messages or popup menu, deferred | Each externalized component needs its own faithful presentation and interaction. These remain inside Neovim, including during plugin interaction. |

The [UI protocol](https://neovim.io/doc/user/api-ui-events/) and [RPC contract](https://neovim.io/doc/user/api/) are authoritative.

## Failure and shutdown

An API error carries its method, code and message. Requests have a configurable deadline, five seconds by default. A timeout releases the waiter without undoing work in Neovim. Late replies cannot resolve another request. A protocol failure closes the session.

EOF, a socket reset or a broken pipe can precede Foundation's process callback. Stop writing, discard unsendable bytes and drain remaining input and diagnostics. Use the current RPC deadline, or one timeout from an idle disconnect. If Foundation still reports the disconnected child as running, request termination and allow one more timeout for its exit status. A termination by that signal or a missing callback fails both streams and pending requests with a transport error. Other exit statuses retain their original meaning. After failed startup, allow up to two seconds for process collection off the RPC queue.

One window controller owns one session. AppKit stays on the main actor while launch and RPC work run off it. One task drains up to 4 KiB of queued key notation. Focus and resize each have one independent request in flight and retain only the latest pending value. Neovim can defer these requests at a hit-enter prompt. Fast input must remain available to dismiss it. The demo accepts Space only and keeps its private profile through shutdown.

Close and Quit share one asynchronous path. Wait for attachment and drain accepted keys. A failed input aborts the close. Before quitting and on redraws during close, the fast `nvim_get_mode` query identifies [hit-enter, more and confirmation prompts](https://neovim.io/doc/user/vimfn/#mode()). Return focus to Neovim and cancel [pending AppKit termination](https://developer.apple.com/documentation/appkit/nsapplication/terminate(_:)) so the user can answer.

Neovim can service RPC while startup code or a plugin still holds queued input. The quit command checks [`getchar(1)`](https://neovim.io/doc/user/vimfn/#getchar()) without consuming a key. It refuses to quit while input remains. Otherwise `:silent qall` applies Neovim's usual protections. Refusal resumes the same editor and any pending viewport change. Clean exit can reach the frame reader or a final RPC first. Finish once, cancel outstanding window tasks and surface unexpected exits.

Only disposable tests and probes call `discardFixture()`. If their explicit `:qall!` fails, close the channel, request termination and allow 250 ms for cleanup before sending SIGKILL to a still-running fixture. Allow two seconds for collection and propagate the original failure. Neither the ordinary application nor interactive smoke calls this method.
