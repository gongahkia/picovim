# Integration handoff · 13 December 2026

**Use `development/macos-integration`.** Start with the [MacBook acceptance guide](macos-acceptance.md) for source verification, setup, launch modes, a short checklist and the next agent's prompt. The [hosted verification](https://github.com/gongahkia/picovim/actions/runs/49060745596) covers actual AppKit launches, synthetic events and offscreen rendering. Desktop acceptance is still open. Keep the normal composed UI as the default.

## What changed

- M3A–E add a bounded input worker, key notation, literal text, native menus, clipboard, pointer routing, composition and the [interactive fixture](../Sources/IsolatedNeovim/Smoke.lua). The read-only inspection of the Linux setup informed the mapping and window patterns. Personal dotfiles and plugins are absent from the fixtures.
- M4A–C add event-driven updates and native controls over Neovim handles. File strips reserve space without changing `winbar` or taking over float composition. A [live close check](product.md#closing-a-visual-file-tab) protects modified or shared buffers. Switches can reuse unchanged metadata while querying the current windows. See [architecture](architecture.md#workspaces).
- M5A–B cover built-in LSP hover, Tree-sitter, completion and [13 pinned plugin interactions](testing.md#plugin-compatibility) in both tab policies. A pass covers the exercised action in the isolated environment. The full daily configuration and the visual presentation of each plugin remain unverified.

## Verification

Linux used Omarchy 4.6.1, x86_64, Swift 6.4.3 and msgpack-c 7.0.2. The original checkpoint passed 58 portable tests. Reproduce the integrated matrix using [these instructions](testing.md#linux-verification) with `PICOVIM_FULL_MATRIX=1`, `PICOVIM_VERIFY_PLUGINS=1` and `ASAN_OPTIONS=detect_leaks=1`.

| Environment | Result |
| --- | --- |
| Linux, Neovim 0.10.4, 0.11.7, 0.12.6 and 0.13.0 | Each passed 118/118 in debug, release, AddressSanitizer with leaks enabled and ThreadSanitizer. 1,888/1,888 across 16 runs. No skipped tests. |
| Linux, 0.12.6 repeats | 15/15 debug repeats, 1,770/1,770 tests |
| Linux, all versions | Mapped-key probe and 10/10 demo stages in both builds. Both tab policies passed 13/13 plugin scenarios in each build and version. |
| Hosted macOS 15.8.3 arm64, Xcode 16.4, Swift 6.1.2, msgpack-c 7.0.2, Neovim 0.12.7 | 128/128 tests in debug and release, including 10 native tests. Both plugin policies, both probes, offscreen 1× and 2× frames, six live launches with private pasteboard, protected close, saved edit and PID/profile cleanup. |
| Source and tooling | Swift strict format, warnings-as-errors, ShellCheck, Python syntax, actionlint, Git whitespace and internal documentation links. The source archive excludes build products, toolchains and plugin checkouts. Verify its ID against the handoff message. |

Swift Testing counts the 13 pinned scenarios as one parameterized test. The offline check intentionally skips only that test. The full matrix ran it. [Performance](performance.md) distinguishes portable flushes, snapshot preparation and native drawing.

## Findings and limits

- Hosted compilation exposed missing Darwin geometry overlays, access on AppKit overrides and Objective-C text client isolation. Only `NSTextInputClient` uses the targeted dynamic check. Keep the view on the main actor.
- Insert-mode Select All needed unmapped input through the editor loop. Copy and Cut reject selections over 15 MiB before they exceed the inbound RPC limit. Paste accepts up to 32 MiB. New input beyond 4 KiB of pending notation or 256 queued actions is refused audibly.
- A ThreadSanitizer launch race and delayed Linux process collection led to the [lifecycle changes](decisions.md#m5-and-integration). A stalled disposable quit can escalate only in test and probe cleanup. The disconnect fixture now waits for its reader before starting the original 500 ms deadline. A forced 850 ms reader delay reproduced the old failure locally. Both cases passed in three repeated delayed runs after the change.
- The hosted window had a first responder but no keyboard focus. Initial attempts to inject menu key equivalents stalled or failed to resolve Copy. The driver now checks the installed menu bindings and dispatches their actions to that responder, the window or the app. Close and deferred Quit both ran. Real shortcut delivery still needs desktop verification.
- Mixed split layouts can leave spare space above a status line. Plugins suppressing events can leave metadata stale until a later invalidation. Compare `--workspaces` and `--no-tabs`. Provisional replacement is confined to marked text. Verify real IMEs, trackpads, keyboard layouts, Retina typography, system menus and memory on hardware. Intel and macOS 13 remain untested. Mac sanitizers and sustained physical-display measurements have not run.
- Next, complete desktop acceptance and correct measured defects before M6. Keep publishing, packaging, Metal, replacements for plugin interfaces and license selection outside this checkpoint.

## Recovery

The original `PicoVim-M2B-20261213/picovim-m2b-20261213.tar.gz` in Linux Downloads is unchanged. Its SHA-256 is `04676a62cefb422a1c8d90d7ad134af7a01370424cbaaae6818b3c69aa55987b`. It predates input, native tabs and plugin scenarios. Use the new archive or branch for Mac acceptance.
