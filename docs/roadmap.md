# Roadmap

| Milestone | Deliverable and acceptance | Verification |
| --- | --- | --- |
| M0 · validated | Independent design, documented reference review, real embedded startup and protocol trace. | Linux |
| M1 · implemented | Swift process, RPC, negotiated line grid, flush snapshots, key input, shared-buffer and tabpage state, shutdown and an executable probe. See [handoff](handoff.md). | Linux, repeat on Mac |
| M2 · next | AppKit application and window, menus, one Core Text grid view, basic styles, cursor, scaling and resize. Render the first frame and blocking startup prompts. | Real Mac and Xcode for UI, Linux for reducer fixtures |
| M3 | Key routing, modifiers, dead keys, IME composition, mouse, trackpad, paste, clipboard, focus and safe termination dialogs. | Real Mac, international input sources and hardware |
| M4 | Native workspace tabs, per-split shared file strips, safe close, focus, split resize and Neovim tabline fallback. Prototype multigrid only if needed. | Linux for state and protocol, Mac for chrome and interaction |
| M5 | Plugin compatibility, float positioning, overlays, messages, command line and completion. Test real configurations with fallback modes. | Linux for protocol fixtures, Mac for interaction and visual parity |
| M6 | Measure responsiveness and memory on 8 GB hardware, tune typography and colors, evaluate Metal and set budgets from evidence. | Mac, Instruments and equivalent baseline sessions |
| M7 | Finder and CLI opening, preferences, executable discovery, packaging, signing, notarization, recovery and daily-driver trials. | Mac, Xcode, clean installation and upgrade tests |
| M8 | Evaluate opt-in native plugin integrations after V1. Preserve original behavior and a way back to the standard UI. | Per-integration Linux and Mac checks |

Keep platform-independent regressions in SwiftPM tests. A passing Linux run does not establish macOS compatibility. See [product](product.md) for scope and [performance](performance.md) for measurement rules.
