# Roadmap

| Milestone | Deliverable and acceptance | Verification |
| --- | --- | --- |
| M0 · validated | Independent design, documented reference review, real embedded startup and protocol trace. | Linux |
| M1 · implemented | Swift process, RPC, negotiated line grid, flush snapshots, key input, shared-buffer and tabpage state, shutdown and an executable probe. See [handoff](handoff.md). | Linux, repeat on Mac |
| M2A · verified | Portable geometry, highlight resolution, text runs, cursor modes, frame ordering, bounded resize and window lifecycle. Shared embedded demo and performance sampler. | Linux, four Neovim versions |
| M2B · desktop acceptance open | Both builds, renderer and ten-stage protocol tests pass on [hosted macOS](https://github.com/gongahkia/picovim/actions/runs/49050795239). Verify live scenes, modal close, cleanup and performance on a physical Mac alongside M3–M5. | Xcode 16.4, Swift 6.1.2, Neovim 0.12.7 |
| M3A · implemented | Layout-aware keyboard routing, notation escaping, ordered bursts, mapping and close tests. | Linux on four Neovim versions. Real keyboard layouts require Mac acceptance. |
| M3B · implemented | Ordered clipboard and menu actions, non-forced Save and Close, Command passthrough. | Linux on four versions, private Mac pasteboard test, manual menu checks pending |
| M3C · implemented | Mouse buttons, drag, modifiers, repeated clicks, horizontal and vertical wheels, precision scrolling and momentum. | Linux on four versions. Physical trackpad sensitivity and event routing require a Mac. |
| M3D · implemented | Provisional overlay, composition-local UTF-16 ranges, candidate positioning and single-commit text input. | Portable ranges and real Neovim commits on Linux. Verify dead keys, selection and candidate windows with physical Mac input sources. |
| M3E · implemented | Interactive disposable workspace, startup prompts, representative mappings, theme and UI changes, terminal and unattended window check. | Linux fixtures on all four versions. Desktop checks remain open. |
| M4A · implemented | Handle-based snapshots, event-driven synchronization, tabpage operations and protected file close. | Linux on four versions, including stale actions and autocommands during close |
| M4B · implemented | Opt-in native workspace controls, overflow and contextual operations. Custom tabline fallback. | Linux verified tabline transitions and state. Mac controls need desktop review. |
| M4C · implemented, opt-in | Native horizontal file strips, per-split selection, safe close, mixed layout geometry and fallback. | Linux geometry and real split tests. Verify native chrome, overlays and hit targets on desktop. |
| M5A · implemented | Composed plugin surfaces, LSP hover, Tree-sitter highlighting, completion visibility and command-line mapping fixtures. | Linux on four versions. Mac visual parity pending. |
| M5B · scoped coverage | [13 pinned interactions](testing.md#plugin-compatibility) with and without native tabline support. | Linux on four versions. Broader configurations and Mac visual review remain open. |
| M6 | Measure responsiveness and memory on 8 GB hardware, tune typography and colors, evaluate Metal and set budgets from evidence. | Mac, Instruments and equivalent baseline sessions |
| M7 | Finder and CLI opening, preferences, packaged-app executable discovery, signing, notarization, recovery and daily-driver trials. | Mac, Xcode, clean installation and upgrade tests |
| M8 | Evaluate opt-in native plugin integrations after V1. Preserve original behavior and a way back to the standard UI. | Per-integration Linux and Mac checks |

Keep platform-independent regressions in SwiftPM tests. A passing Linux run does not establish macOS compatibility. See [product](product.md) for scope and [performance](performance.md) for measurement rules.
