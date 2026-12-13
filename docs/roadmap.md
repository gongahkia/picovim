# Roadmap

The [handoff](handoff.md) separates implemented functionality from desktop acceptance. Linux exercises the portable code on Neovim 0.10.4, 0.11.7, 0.12.6 and 0.13.0. Hosted macOS exercises the portable and native paths with Homebrew Neovim. [Physical Mac checks](macos-acceptance.md) remain open.

| Milestone | Implemented | Verification and remaining work |
| --- | --- | --- |
| M0 | Independent design, reference review, embedded startup and protocol trace. | Validated on Linux |
| M1 | Swift process, RPC, line grid, flush snapshots, input, state, shutdown and probe. | Linux and hosted Mac |
| M2A | Geometry, highlights, text runs, cursor modes, frame ordering, resize, lifecycle and demo. | Linux and hosted Mac |
| M2B | AppKit window, Core Text and Core Graphics. | Hosted debug and release, live app and ten-stage bitmap checks at two scales. Desktop appearance, lifecycle and hardware baseline pending. |
| M3A | Layout-aware key routing, literal text and ordered, bounded input. | Both platforms. Check physical layouts, reserved chords, dead keys and repeat. |
| M3B | Mode-aware clipboard and menu actions, protected close and Command passthrough. | Both platforms, including private Mac pasteboard. Check system pasteboard and menus. |
| M3C | Buttons, drags, repeated clicks, modifiers, horizontal and vertical scrolling, precision deltas and momentum. | Real Neovim and synthetic AppKit click. Check physical pointer, trackpad and separator drag. |
| M3D | Provisional text, local UTF-16 ranges, candidate anchoring and single commit. | Portable and AppKit callback tests. Real input methods pending. Earlier-text reconversion deferred. |
| M3E | Disposable interactive profile with mappings, prompts, terminal, theme and UI overrides. | Linux, hosted Mac and six live launches. Check the normal user environment separately. |
| M4A | Revisioned state, stable handles, targeted selection and safe close. | Real Neovim, including rapid changes, skipped updates and autocommands during close. |
| M4B | Opt-in native workspace controls, overflow, contextual actions and custom tabline fallback. | Mac buttons and live window tested. Inspect interaction and appearance. |
| M4C | Opt-in file strips with shared buffers, split-specific selection and reserved space in grid 1. | Portable and Mac geometry, bitmap and button tests. Inspect mixed splits and transient overlays. |
| M5A | Composed plugin UI, LSP hover, Tree-sitter highlighting, completion and command-line fixtures. | Linux and hosted Mac. Confirm real plugin presentation. |
| M5B | [13 pinned interactions](testing.md#plugin-compatibility) with and without native tabline support. | Scoped coverage on both platforms. Additional real configurations and visual parity remain open. |

## Later milestones

- **M6** — Measure [responsiveness and memory](performance.md) on 8 GB hardware, tune typography and colors, and evaluate Metal only if drawing traces justify it.
- **M7** — Finder and CLI opening, preferences, packaged-app executable discovery, signing, notarization, recovery and daily-driver trials.
- **M8** — Evaluate optional native plugin integrations after V1. Preserve original behavior and the composed interface.

See [product](product.md) for scope. Passing CI alone does not establish interactive macOS compatibility.
