# Roadmap

| Milestone | Deliverable and acceptance | Verification |
| --- | --- | --- |
| M0 · validated | Independent design, documented reference review, real embedded startup and protocol trace. | Linux |
| M1 · implemented | Swift process, RPC, negotiated line grid, flush snapshots, key input, shared-buffer and tabpage state, shutdown and an executable probe. See [handoff](handoff.md). | Linux, repeat on Mac |
| M2A · verified | Portable geometry, highlight resolution, text runs, cursor modes, frame ordering, bounded resize and window lifecycle. Shared embedded demo and performance sampler. | Linux, four Neovim versions |
| M2B · implemented, awaiting Mac | Verify the transferred source, both builds, renderer tests, ten live scenes, modal close and cleanup using the [Mac checklist](testing.md#mac-verification). Establish a native release baseline before M3. | Requires Xcode and a real desktop. Linux protocol tests and workflow lint are complete. |
| M3 | Key routing, modifiers, dead keys, IME composition, mouse, trackpad, paste, clipboard, focus and safe termination dialogs. | Real Mac, international input sources and hardware |
| M4 | Native workspace tabs, per-split shared file strips, safe close, focus, split resize and Neovim tabline fallback. Prototype multigrid only if needed. | Linux for state and protocol, Mac for chrome and interaction |
| M5 | Plugin compatibility, float positioning, overlays, messages, command line and completion. Test real configurations with fallback modes. | Linux for protocol fixtures, Mac for interaction and visual parity |
| M6 | Measure responsiveness and memory on 8 GB hardware, tune typography and colors, evaluate Metal and set budgets from evidence. | Mac, Instruments and equivalent baseline sessions |
| M7 | Finder and CLI opening, preferences, packaged-app executable discovery, signing, notarization, recovery and daily-driver trials. | Mac, Xcode, clean installation and upgrade tests |
| M8 | Evaluate opt-in native plugin integrations after V1. Preserve original behavior and a way back to the standard UI. | Per-integration Linux and Mac checks |

Keep platform-independent regressions in SwiftPM tests. A passing Linux run does not establish macOS compatibility. See [product](product.md) for scope and [performance](performance.md) for measurement rules.
