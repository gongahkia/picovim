# PicoVim engineering guide

Start with the [living handoff](docs/handoff.md) and [MacBook acceptance guide](docs/macos-acceptance.md). The handoff sets the next task. The [roadmap](docs/roadmap.md) defines when a milestone is done. The [plugin queue](docs/plugins.md) orders plugin-by-plugin work and defines when each plugin is done. [Native UI](docs/native-ui.md) sets the rules and order for native plugin interfaces.

## Resuming work

1. Read the repository instructions and latest handoff. Check `git status -sb`, the current commit, [Package.swift](Package.swift), the relevant scripts, code and tests. Preserve concurrent edits. Use the handoff's evidence to locate the highest-priority unfinished task within the owner's request.
2. Verify the assumptions, reproduce the issue and make the smallest coherent change. Add a focused regression test, then run the relevant wider checks. Continue through reversible steps. Ask about consequential owner decisions or genuine blockers.
3. Before stopping, refresh the handoff with changes, relevant commits, exact checks and results, open defects, untested conditions and one concrete next action. Keep stable procedures in the linked guides. Omit personal paths, configuration, credentials and conversations. A previous publication request grants no standing permission to push, merge or release.

## Invariants

- Write PicoVim independently. Reference applications are for design research. Record dependencies and their licenses in [decisions](docs/decisions.md).
- Neovim owns text, editing, modes, buffers, windows and tabpages. Use public APIs. Never modify a user's Neovim configuration or silently discard edits.
- Launch `nvim --embed` with the normal environment in production. The demo, probes and integration tests use `Sources/IsolatedNeovim` and disposable profiles. Never substitute headless startup for an embedded UI test.
- Keep `PicoVimCore` and `PicoVimPresentation` independent of AppKit, SwiftUI, Core Text and Metal. Keep AppKit on the main actor. No cell views, browser engine, GUI for Linux or alternative editor state. [Native UI for plugins](docs/native-ui.md) reads through public plugin APIs, acts through the plugin's own functions and leaves the plugin's own UI available.
- Consume RPC traffic in order. Keep mutable connection state on its serial queue. Publish only at `flush`. A slow consumer may miss complete snapshots. Apply every underlying delta. Keep input ordered and bounded, advance only by acknowledged bytes and never replay accepted input.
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

Use the repository formatter. Report verified outcomes first, including versions, counts and any failures or skips. Separate Linux, hosted macOS and physical desktop evidence. Label inferences and leave licensing and release decisions to the owner.
