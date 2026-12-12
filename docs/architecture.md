# Architecture

`PicoVimCore` is a SwiftPM library. `picovim-probe` and the tests use an isolated profile helper. The future Mac target depends only on the core and owns presentation. There is no editable document model in Swift.

## Startup and transport

1. `NeovimSession.launch` resolves a supplied executable URL or searches `PATH` for `nvim`. The default inherits the environment and working directory. The only argument is `--embed`. Configuration and buffer loading follow [Neovim startup](https://neovim.io/doc/user/starting/#--embed).
2. `EmbeddedProcess` uses Foundation `Process`. A private Unix socket pair backs child stdin and stdout. There is no listening endpoint in PicoVim. Nonblocking parent I/O handles short writes and suppresses SIGPIPE locally. A separate pipe drains stderr and keeps the last 4 KiB for an abnormal exit.
3. `RPCConnection` confines mutable state and msgpack-c to one serial dispatch queue. A short-lived thread runs the synchronous launch. Read sources handle arbitrary transport chunks. The decoder copies each object before releasing its C storage. Responses resolve by ID, redraws are consumed in order and unsupported inbound requests receive an error.
4. Before attaching, `nvim_get_api_info` supplies the channel, version, API level, required methods, UI options, event names and buffer extension ID. Advertise a UI client via `nvim_set_client_info`. Request `ext_linegrid` and RGB where advertised. Fail clearly if the required protocol is missing or disabled.
5. `nvim_ui_attach` releases the [embedded startup barrier](https://neovim.io/doc/user/api-ui-events/#ui-startup). Its response permits input. It does not imply `VimEnter` or a rendered screen. Consume frames immediately so users can respond to startup prompts.

## Redraw and rendering boundary

`LineGrid` reduces each parameter tuple in every `redraw` notification. One screen, grid 1, contains Neovim's composed result. Resize, clear, partial lines, compressed cell runs, scroll rectangles, the visible cursor, mode, default RGB colors and basic highlight attributes are retained. Highlight inheritance resets per line call. Empty continuation cells and combining text are kept exactly at the supplied cell indices. Cursor coordinates are zero-based screen cells, distinct from a buffer cursor's line number and byte offset.

Only `flush` publishes a `Frame`. A redraw may span notifications and a single notification may contain several flushes. Value snapshots share unchanged rows through Swift copy-on-write. A single-consumer stream retains the newest complete snapshot for a slow renderer. Sequence numbers may skip. Unknown event names and extra trailing fields are ignored. Invalid coordinates, malformed runs and unsupported grids fail the stream. The current bounds are 8,192 per axis, 1,048,576 cells and 16 MiB per incoming RPC message.

M2 should consume snapshots on the main actor and draw with Core Text in one AppKit view. Preserve the grid as the authority for cell advances. Resolve font fallback, scaling, cursor styling and extended highlight attributes there. Use SwiftUI selectively outside the grid. Evaluate Metal against measured rendering costs.

## Commands and state

`nvim_input` accepts key notation and reports bytes queued. Large bursts are split on UTF-8 boundaries, retaining unconsumed bytes. A deferred query between chunks gives Neovim time to consume input. Observe the matching redraw or buffer change instead of treating the RPC reply as a visible edit.

`state()` runs one fixed, read-only Lua query over Neovim's public APIs. It enumerates all buffers, filters `buflisted` for the shared collection, and records each tabpage's windows, positions, sizes, buffer IDs and focus. Neovim retains ownership of these relationships. Use `nvim_win_set_buf` and `nvim_set_current_tabpage` to change selection. Autocommands can change the result. Refresh after an action.

`observe` attaches to a selected buffer without downloading initial text. The single-consumer event stream keeps up to 32 invalidation hints, including changed ticks and detachments. A null tick represents preview text. Fetch the needed range with `lines`. The client does not mirror files or poll on every frame. Unloaded buffers and reloads may require reattachment.

## Responsibilities of optional UI extensions

| Capability | What PicoVim must handle |
| --- | --- |
| `ext_linegrid`, active | Apply ordered screen updates. Neovim composes splits, messages, tabline and floats into grid 1. |
| `ext_tabline`, deferred | Present a replacement tabline from `tabline_update`. Current tab and buffer data do not identify the selected buffer in every split. Preserve a fallback for custom tablines. |
| `ext_multigrid`, deferred | Position window grids with `win_pos`, handle hide, close and destroy separately, compose `win_float_pos` with anchors and version-dependent ordering, place messages and route input. Explicit per-grid resizing transfers ongoing size management to the UI until reset. |
| External cmdline, messages or popup menu, deferred | Each externalized component needs its own faithful presentation and interaction. Leave these inside Neovim for M1. |

The [UI protocol](https://neovim.io/doc/user/api-ui-events/) and [RPC contract](https://neovim.io/doc/user/api/) are authoritative.

## Failure and shutdown

An API error carries its method, code and message. Requests have a configurable deadline, five seconds by default. A timeout releases the waiter without undoing work in Neovim. Late replies cannot resolve another request. A protocol failure closes the session. Unexpected nonzero exits or signals fail outstanding calls and finish both streams with diagnostics.

Normal shutdown uses `:silent qall`. The absence of a bang matters. A refusal leaves the UI attached. A successful quit normally ends the channel without an RPC reply, so completion follows process exit. Explicit discard is reserved for confirmed discard or isolated fixtures. Always await shutdown before removing session resources.
