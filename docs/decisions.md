# Engineering decisions

## M0–M1

| Choice | Consequence and alternative considered |
| --- | --- |
| Spawn the selected Neovim over stdio | The user's executable, runtime, config and plugins stay together. A bundled Neovim or linked editing engine would add update and compatibility responsibilities. Finder's environment may differ from a login shell. Provide explicit discovery and an override on Mac. |
| Swift 6, SwiftPM, one native library | Linux tests cover the real protocol now. The future AppKit host can depend directly on the same Swift types. The package declares macOS 13 as a provisional build floor. Verify it with Xcode before promising support. |
| System msgpack-c | A mature streaming parser handles partial and adjacent objects. Keep C storage inside the codec. A future app bundle needs a deliberate library distribution strategy. |
| Single serial connection and bounded snapshots | Retain only the newest complete frame for the renderer, with copy-on-write rows. Skip polling and per-notification Swift tasks that could reorder updates. The transport has one audited `@unchecked Sendable` boundary. |
| Negotiate features before startup | Discover methods, event names, type IDs and UI options instead of inferring them from version strings. Early attachment lets users answer blocking startup prompts. |
| Start with `ext_linegrid` | Neovim composes existing UI, including plugin floats. Native per-split chrome may need `ext_multigrid`. Externalizing it also transfers positioning, stacking and input routing. Keep the simple path available. |
| Snapshot Neovim relationships on demand | One fixed `nvim_exec_lua` query gives related windows and buffers from one editor turn. It relies on the built-in Lua API. Do not run a query per cell or keep an authoritative tab model. |
| Explicit safe quit | `:silent qall` returns unsaved-change errors on the tested versions. Plain `:qall` blocked for hit-enter on 0.10.4 and 0.11.7. Force is an explicit discard operation. |

### Compatibility findings

- Neovim 0.12.6 can send a zero-repeat trailing space. Treat this as an empty run and reject negative repeats.
- In the 0.11.7 and 0.12.6 tests, filling the input queue completely caused later calls to accept zero bytes even after a delay. Bound bursts, let Neovim consume each chunk and advance by its reported byte count. Use the dedicated paste API when M3 adds clipboard paste.
- On Swift 6.4.3 for Linux, the termination handler alone left Foundation process objects retained. A short-lived launch thread and an exit-time `waitUntilExit()` released the retained state in the sanitizer tests. Recheck on toolchain changes.

## Design research

- [Nvmm](https://github.com/sfsam/Nvmm) illustrates native presentation, a helper CLI and buffer-oriented workflows. Preserve distinct workspace and file controls in PicoVim.
- [Veil](https://github.com/0x1b2c/Veil) documents system Neovim discovery, a line-grid client and optional native tabs. Keep existing plugin tablines available.
- [VimR](https://github.com/qvacua/vimr) separates a Swift API layer from a Cocoa view and workspace components. Keep presentation dependencies outside the protocol target.
- [Neovide](https://neovide.dev/command-line-reference.html) documents a multigrid opt-out and its effect on rendering features. Treat the simpler composition path as a compatibility tool.
- [nvim-gpui](https://github.com/imkerberos/nvim-gpui) calls out version-dependent UI payloads, IME and font handling. Exercise multiple Neovim versions and test actual Mac typography separately.

The implementation follows the [Neovim API](https://neovim.io/doc/user/api/), [UI event](https://neovim.io/doc/user/api-ui-events/), [startup](https://neovim.io/doc/user/starting/), [windows](https://neovim.io/doc/user/windows/) and [tabpage](https://neovim.io/doc/user/tabpage/) contracts. No editor codebase was forked or vendored.

## Dependencies and licensing

The project owner deferred PicoVim's own license selection. No project license is granted here.

- [msgpack-c](https://github.com/msgpack/msgpack-c/tree/c-7.0.2) is dynamically linked from the system. See its [copyright](https://github.com/msgpack/msgpack-c/blob/c-7.0.2/COPYING), [Boost Software License 1.0](https://github.com/msgpack/msgpack-c/blob/c-7.0.2/LICENSE_1_0.txt) and [notice](https://github.com/msgpack/msgpack-c/blob/c-7.0.2/NOTICE).
- [Neovim](https://github.com/neovim/neovim/blob/master/LICENSE.txt) runs as a separately installed executable. No runtime or plugin code is bundled.
- [Swift](https://www.swift.org/install/linux/), Ubuntu's ncurses runtime and Arch's libxml2 compatibility package are optional local bootstrap downloads. Keep the toolchain and build products out of Git. Review redistributable dependencies, notices and signing as part of packaging.
