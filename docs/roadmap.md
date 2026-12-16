# Roadmap

Use the [handoff](handoff.md) for current results and the next task. Implementation, automated verification, desktop acceptance and a daily-driver decision are separate. V1 targets macOS. Linux exercises portable code. The [product](product.md) and [decision history](decisions.md) explain the constraints.

## M0–M5

| Milestone | Delivered | Acceptance and next decision |
| --- | --- | --- |
| M0 | Independent design, embedded startup and protocol trace. Complete. | The real embedded UI reached a flush on Linux. Recheck capability negotiation before adopting new UI extensions. |
| M1 | Swift process, MessagePack-RPC, grid snapshots, state, input, shutdown and probe. Complete. | Linux and hosted Mac suites passed. Preserve ordering, refusal and child cleanup with [integration and lifecycle tests](testing.md#isolation-and-assertions) on transport changes. |
| M2A | Geometry, highlights, Unicode runs, mode cursors, frame ordering, resize and demo. Complete. | Portable tests and the live ten-stage probe passed on both platforms. Regressions need a frame-level reproduction before renderer changes. |
| M2B | Native AppKit window, Core Text and Core Graphics. Hosted debug/release, live app and 1×/2× bitmaps passed. | On hardware inspect every demo transition, fallback fonts, scale, resize, focus, startup and clean exit. Resolve clipping, stale cells or lifecycle failures before polish. |
| M3A | Layout-aware key routing, literal text and an ordered bounded input queue. | Portable and synthetic Mac tests passed. Verify physical layouts, repeat, mappings and immediate Escape before Close. Investigate duplicate or lost input first. |
| M3B | Mode-aware clipboard and commands, protected quit and Command passthrough. | Private pasteboard and menu actions passed. Verify physical shortcuts and system pasteboard after tab and focus changes. Use `PICOVIM_COMMAND_KEYS=neovim` for mapping conflicts. |
| M3C | Buttons, drag, modifiers, repeated clicks, precision deltas and momentum. | Embedded mouse tests and synthetic AppKit click passed. Check trackpad, split separators, selection and hit testing at each scale with Neovim's mouse policy. |
| M3D | Marked text, UTF-16 ranges, candidate anchoring and commit/cancel. | Callback tests passed. Each installed input method must commit once and cancel without edits. Earlier-buffer reconversion is deferred. |
| M3E | Disposable mappings, commands, prompts, terminal, themes and UI overrides. | Check ordinary startup and the user's actual workflows after the isolated checks. Reproduce any conflict in a disposable fixture before changing routing. |
| M4A | Revisioned workspace state, stable handles, shared files and safe close. | Integration tests cover reordering, rapid changes, stale state and autocommands. Retain live checks on close even when a plugin suppresses updates. |
| M4B | Optional native workspaces, overflow, move, close and custom tabline fallback. | Hosted button and window tests passed. Verify clicks, keyboard sync and retained focus/layout after switches. Keep composed UI as default. |
| M4C | Optional split-local file strips reserving space in grid 1. | Geometry and Mac drawing tests passed. Inspect shared edits, mixed splits, spare space, overlays and clicks. Prefer `--workspaces` or `--no-tabs` on conflict. Revisit multigrid only for demonstrated gaps. |
| M5A | Composed plugin UI, built-in LSP hover, Tree-sitter, completion and command-line fixtures. | Offline integrations passed. Compare real overlays, input and dismissal with terminal Neovim. Keep plugin UI in Neovim. |
| M5B | [13 pinned interactions](testing.md#plugin-compatibility) in both tab policies on Linux and hosted Mac. 40 since December 2026, with the [plugin queue](plugins.md) setting the order of further work. | Exercise the daily plugin set on real projects. Record revisions, actions, visual results and any fallback. Add focused reproductions for conflicts. Coverage remains specific to tested workflows. |

## Desktop acceptance

Complete the [MacBook procedure](macos-acceptance.md) on a physical Mac. Require a clean automated run, both interactive modes, physical shortcuts after focus changes, readable rendering, correct shared edits and recoverable save/quit with no orphan. Record the machine, release baseline and real configuration results. Mark unavailable hardware and input sources untested. Keep essential gaps open until checked. A hosted pass alone cannot establish desktop acceptance.

## M6 · Performance and polish

After desktop acceptance, reproduce [release workloads](performance.md#mac-acceptance-plan) on the reference hardware. Compare equivalent Ghostty sessions. Set budgets from repeated samples, identify the dominant costs and change one measured bottleneck at a time. Refine typography, appearance and interaction with side-by-side inspection. Accept improvements when repeat traces and visual checks meet the agreed budgets without editing, memory or energy regressions. Consider Metal only if drawing still dominates missed frames.

## M7 · Daily-driver V1

Implemented ahead of desktop acceptance at the owner's request on 15 December 2026. See [opening files](product.md#opening-files), [settings](product.md#settings) and the [handoff](handoff.md#session-record).

| Part | Delivered | Acceptance and next decision |
| --- | --- | --- |
| M7A | `PicoVim.app` from [`bundle-macos`](../Scripts/bundle-macos) with bundled msgpack-c, ad hoc signature, document types and Launch Services registration. | [`verify-bundle`](../Scripts/verify-bundle) passed on an Intel MacBook Pro. Check a clean install on another Mac without Homebrew msgpack, Apple silicon and macOS 13. |
| M7B | `picovim` launcher, file and folder arguments, Neovim startup options, `--wait` with exit status, Finder and Dock opening, terminal environment forwarding and login-shell capture. | Launcher, wait status, folder, environment and Finder launch checked on hardware. Use it as `core.editor` for a week. Check shells with prompts, tmux auto-start and fish. |
| M7C | Multiple windows, ⇧⌘N, sequential protected quit, Dock reopen, zoom, full screen, Settings, Neovim discovery and Choose Neovim. | Zoom, live font settings, New Window and a refused multi-window quit checked on hardware. Inspect cascading across displays and full screen with native strips. |

| M7D | An original app icon drawn by [`render-icon.swift`](../Packaging/render-icon.swift), Open Recent, a title bar that follows the current buffer (name, folder, proxy icon, edited dot, `set_title`) and a remembered window frame. | Title, edited dot, Open Recent and frame restore checked on hardware. Check the icon in the Dock and Finder at every size. |

| M7E | Animated cursor with trail and `guicursor` blink, smooth zoom and pinch, translucent windows with blur, a fallback background that follows a cleared `Normal`, font weight and padding, Ghostty adoption on first launch and on request, left or right Option as Meta, file titles under floats, animated tab strips and a native command palette. | Palette commands, mappings, `:` completion, title bar, zoom, first-run Ghostty adoption, the Nord fallback under a cleared `Normal` and the login `PATH` in `:terminal` after a Finder launch checked on hardware. The motion itself needs a person watching: cursor trail, tab growth and closing, zoom easing. |

Still open: signing, notarization, dependency notices and distribution with the owner. Propose one week of real editing on the MacBook. Record workflows, blockers, fallbacks, unexpected exits, lost or duplicated input, memory growth and reasons for returning to Ghostty. Require a successful trial, resolved data-safety and daily-workflow blockers, repeatable packaging checks and owner review before calling V1 ready. License, credentials, signing and release decisions belong to the owner. Readiness implies no publication commitment.

## M8 · Optional experiments after V1

Native plugin interfaces are now planned work (owner decision, 16 December 2026). [Native UI](native-ui.md) sets the rules and the order. Built on 16 December: Packages, notifications and progress, Problems, the find bar, Go to File, Find in Files, Source Control and the debug toolbar, each optional in Settings ▸ Native UI. Later the same day: Go to Symbol (⇧⌘O, ⌘T), Code Actions and Rename (⌘., ⌥⌘R) with native `vim.ui.select` and `vim.ui.input`, and the location list in Problems. Then Find References and Call Hierarchy (⇧⌘R, ⌃⌘H) and the sidebar with Files and Outline (⌘B), then breadcrumbs in the file strip, a scrollbar with markers and reopening the last session per folder. The same evening: dropping files and folders, then a Markdown preview, line blame and finished tab dragging. The [next surfaces](native-ui.md#next-in-order), in order: a scrollbar with markers, and session restore per folder. Hand checks for everything built so far are in [manual checks](manual-checks.md).
