# M2 handoff · 12 December 2026

**M2A is verified on Linux. M2B is implemented and awaiting a Mac.** No access to macOS, Xcode or an Apple SDK in this session. No Mac tests or hosted CI jobs ran. The next step is [Mac verification](testing.md#mac-verification) before M3.

## What changed

- M0–M1 established the independent [architecture](architecture.md), Swift MessagePack-RPC client, ordered `ext_linegrid` reducer, shared-buffer and tabpage queries, shutdown and the original probe. The starting revision was `129eb94` and its 26 Linux tests passed before M2.
- [Core](../Sources/PicoVimCore) now reads mode styles, cursor visibility, highlight revisions, font options and focus capability. Launch supports absolute `PICOVIM_NVIM` and Mac Homebrew discovery. Process creation stays on the launch thread. Exit draining tracks live sources without querying a closed descriptor.
- [Presentation](../Sources/PicoVimPresentation) owns geometry, the resolved palette, run traversal and a main-actor window session. It shares flushed frames, rejects stale ones and coalesces viewport changes. Normal quit drains accepted input and honors refusal, including during startup.
- The [app](../Sources/PicoVimApp) and [renderer](../Sources/PicoVimMac) add one AppKit window, menus, a flipped Core Text and Core Graphics view, focus, basic prompt keys and native error sheets. [Package.swift](../Package.swift) gates these targets and [three bitmap tests](../Tests/PicoVimMacTests/RendererTests.swift) to macOS.
- [IsolatedNeovim](../Sources/IsolatedNeovim) moves the former test profile helper into a shared target. The [probe](../Sources/PicoVimProbe) runs the same ten-step demo as the app and adds presentation workloads. [Portable tests](../Tests/PicoVimCoreTests) exercise both fixtures and live embedded editors.

### File inventory

| Location | Changes |
| --- | --- |
| Root and `docs/` | Updated `Package.swift`, `README.md`, `AGENTS.md` and all seven living documents. |
| `Sources/PicoVimCore/` | Updated `Capabilities.swift`, `LineGrid.swift`, `NeovimSession.swift` and `RPCConnection.swift`. |
| `Sources/PicoVimPresentation/` | Added `GridGeometry.swift`, `Screen.swift` and `WindowSession.swift`. |
| `Sources/PicoVimApp/` and `Sources/PicoVimMac/` | Added `Application.swift`, `EditorView.swift`, `EditorWindowController.swift`, `GridFont.swift` and `GridRenderer.swift`. |
| `Sources/IsolatedNeovim/` and `Sources/PicoVimProbe/` | Moved `IsolatedNeovim.swift` from `Tests/Support/`, added `Demo.lua`, `Demo.swift` and `PresentationWorkload.swift`, updated `main.swift`. |
| `Tests/PicoVimCoreTests/` and `Tests/PicoVimMacTests/` | Added `PresentationTests.swift`, `LivePresentationTests.swift`, `WindowSessionTests.swift` and `RendererTests.swift`. |
| `Scripts/` and `.github/workflows/` | Updated `measure-linux`. Added `verify-linux`, `verify-macos` and `macos.yml`. |

## Reproduce on Linux

Use the [prerequisites](testing.md#prerequisites). Omit the first two commands with Swift 6 already installed. This checkout has the additional Neovim releases below. Without them, run `./Scripts/verify-linux` alone.

```sh
./Scripts/bootstrap-swift
source .toolchain/env.sh
PICOVIM_NVIM=/usr/bin/nvim ./Scripts/verify-linux "$PWD"/.toolchain/nvim-{0.10.4,0.11.7,0.13.0}/bin/nvim
.build/debug/picovim-probe --demo
./Scripts/measure-linux --presentation
./Scripts/measure-linux
```

## Verification

Omarchy 4.6.1, x86_64 Linux 7.3.6-17-omarchy, Swift 6.4.3, msgpack-c 7.0.2. The default editor was Neovim 0.12.6. [Testing](testing.md) lists the individual checks.

| Check | Result |
| --- | --- |
| Debug on Neovim 0.10.4, 0.11.7, 0.12.6 and 0.13.0 (API 12–15) | 50/50 in 8 suites per version. Original probe and ten demo steps passed on all four. |
| 15 independent debug repeats, 0.12.6 | 750/750 |
| Release, AddressSanitizer with leak detection, ThreadSanitizer, 0.12.6 | 50/50 each. No project tests skipped. |
| Clean source copy | Both builds and demos passed, 50/50 full suite, 8/8 filtered Neovim integration suite. All four release workloads completed. |
| Strict Swift formatting, warnings-as-errors builds, README Swift examples | Passed |
| Apple target syntax and manifest | Parsed arm64 and x86_64 macOS 13 source branches. Inspected the Mac graph by enabling its manifest branch in a temporary copy. No Apple framework type-check or link. |
| [Mac verification script](../Scripts/verify-macos) and [local workflow](../.github/workflows/macos.yml) | Shell syntax, Linux refusal and actionlint passed. Mac execution pending. |

[Linux measurements](performance.md) separate RPC-to-flush from portable preparation. First-flush timing varied with load. Two paired trials disagreed on the direction of the startup difference. The mapped key-to-flush median was slightly higher for M2 in both. No Mac drawing cost, visible latency, multi-hour stability or performance budget has been established.

## Continue on a Mac

1. Install full Xcode with Swift 6 and run `brew install neovim msgpack pkgconf`, then `./Scripts/verify-macos`. Check Darwin socket setup, child signals and termination, the system library search path and all three offscreen tests. The macOS 13 floor is provisional.
2. Run `swift run picovim --demo`. Advance with Space. Follow the [manual checklist](testing.md#manual-acceptance) at both scales, then run `swift run picovim` with a representative configuration. Test normal close, refused quit and unexpected exit.
3. After that gate, begin [M3](roadmap.md). Input currently covers basic ASCII, prompt responses and saving. Full keyboard translation, IME, pointer and clipboard handling are deferred. Cursor blinking, richer font options, native tabs, Metal and packaging remain open. Keep Neovim's composed UI available.

The [file-tab policy](product.md#closing-a-visual-file-tab) remains a proposal for M4. The owner deferred the project license. Keep it unset.
