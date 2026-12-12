# PicoVim engineering guide

Read [the handoff](docs/handoff.md) and [roadmap](docs/roadmap.md) before changing scope. Check `Package.swift`, relevant scripts and `git status -sb`. Preserve concurrent edits. Keep the diff focused and use the repository formatter.

## Invariants

- Write PicoVim independently. Reference applications are for design research. Record dependencies and their licenses in [decisions](docs/decisions.md).
- Neovim owns text, editing, modes, buffers, windows and tabpages. Use public APIs. Never modify a user's Neovim configuration or silently discard edits.
- Launch `nvim --embed` with the normal environment in production. The demo, probes and integration tests use `Sources/IsolatedNeovim` and disposable profiles. Never substitute headless startup for an embedded UI test.
- Keep `PicoVimCore` and `PicoVimPresentation` independent of AppKit, SwiftUI, Core Text and Metal. Keep AppKit on the main actor. No cell views, browser engine, GUI for Linux, plugin replacements or alternative editor state.
- Consume RPC traffic in order. Keep mutable connection state on its serial queue. Publish only at `flush`. A slow consumer may miss snapshots, never individual deltas needed to construct them.
- Workspace tabs are tabpages. Each split projects the same listed buffers. Follow [the close policy](docs/product.md#closing-a-visual-file-tab). Keep the Neovim-composited fallback.
- Mac-specific claims require a real Mac and Xcode. Distinguish protocol timings from visible latency and record measurement conditions.

## Workflow

Use [testing](docs/testing.md) to install prerequisites. If the local bootstrap was used, run `source .toolchain/env.sh` in each shell.

```sh
swift format lint --strict -r Package.swift Sources Tests
swift build -j 2 -Xswiftc -warnings-as-errors
swift test -j 2 -Xswiftc -warnings-as-errors
.build/debug/picovim-probe
.build/debug/picovim-probe --demo
git diff --check
```

Reproduce failures before patching. Start with a filtered suite, then run broader checks. Keep real-process tests bounded and wait for observable state. Never weaken validation to make a test pass. Include release or sanitizer checks for changes to transport, memory ownership or performance.

Keep the project documents short and current. At each milestone update the handoff with implemented behavior, exact versions, commands, test counts, failed or unavailable checks, limitations and the next milestone. Report verified outcomes first. Label inferences and leave product or licensing decisions to the owner when consequential.
