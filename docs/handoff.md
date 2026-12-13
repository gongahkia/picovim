# Integration handoff · 13 December 2026

**Interactive Mac acceptance is pending.** Use `development/macos-integration` for ongoing work. The [first successful hosted run](https://github.com/gongahkia/picovim/actions/runs/49050795239) passed 61 tests each in debug and release after importing Core Graphics geometry overlays on Darwin. M3A passed 20 keyboard and lifecycle tests per Linux matrix version. Interactive verification continues alongside development.

## Original M2B recovery point only

Use the working-source snapshot based on `9a9afd93eb9f68ab0d0f32442dd81343b8ecb14e` plus the local stabilization changes. The base commit alone and an older remote checkout both omit work. The archive includes 52 files, including the Mac targets, bitmap tests, Lua demo, [transport fixture](../Tests/Fixtures/rpc-peer.sh) and [workflow](../.github/workflows/macos.yml). It has no Git history, dependencies, profiles or build caches.

Copy the `PicoVim-M2B-20261213` folder from Linux Downloads to Mac Downloads. Keep the archive and its `.sha256` file together. Check the digest against the handoff message. Extract into a new directory with full Xcode and Homebrew installed.

```sh
cd "$HOME/Downloads/PicoVim-M2B-20261213"
shasum -a 256 -c picovim-m2b-20261213.tar.gz.sha256 &&
  mkdir source && tar -xzf picovim-m2b-20261213.tar.gz -C source &&
  cd source/picovim-m2b-20261213
```

Stop on any error. In the extracted source directory run the [Mac verification procedure](testing.md#mac-verification), including `./Scripts/verify-macos` and `swift run picovim --demo`. Press Space through all ten stages and once more to reset.

## Stabilization

- [Transport](../Sources/PicoVimCore/RPCConnection.swift) handles idle and busy disconnects and reconciles broken pipes and resets with child exit. An extended ThreadSanitizer run exposed delayed process collection, first as a lingering PID and then as a lost exit code. The transport now allows one bounded interval after requesting termination for the real status. Six further 0.11.7 sanitizer runs passed, with all 24 fixture PIDs reaped.
- [Window lifecycle](../Sources/PicoVimPresentation/WindowSession.swift) lets prompt input proceed independently of deferred focus and resize. Rejected input aborts close. Hit-enter, more and confirmation dialogs return control to the editor.
- In a slow startup callback, all four Neovim versions could quit before processing accepted keystrokes. The [normal quit command](../Sources/PicoVimCore/NeovimSession.swift) now peeks at queued input and refuses to quit until it clears. All four versions preserved the queued edit through repeated Close, recovery, save and exit in the portable window harness.
- The [Mac controller](../Sources/PicoVimApp/EditorWindowController.swift) cancels pending application termination for a prompt and restores first responder. The [bitmap smoke test](../Tests/PicoVimMacTests/RendererTests.swift) now reuses a surface through the full live demo at both scales. The [Mac script](../Scripts/verify-macos) requires all three native tests in debug and release. These changes still require Xcode.
- Parallel execution exposed `ETXTBSY` for generated executables. The fixed peer now runs from the test source tree. Loading a second SwiftPM resource bundle reproduced a 104-byte Foundation leak under ASan. Using the fixture directly removed that allocation path. Leak detection stays enabled.
- A later 0.13.0 ASan run passed its assertions but reported 32 bytes in `Process.waitUntilExit()`. A standalone Linux Foundation experiment reproduced this in 4/135 runs. Waiting for the [cleanup worker](decisions.md#compatibility-findings) to finish yielded 0/135 reports with the same workloads. All 12 additional ASan suites on 0.13.0 passed. Darwin retains its original callback.

## Linux verification

Omarchy 4.6.1, Linux 7.3.6-17-omarchy x86_64, Swift and SwiftPM 6.4.3, msgpack-c 7.0.2. The original baseline passed 50/50. Use the [Linux setup](testing.md#linux-verification) for dependencies. The extra Neovim installations are external to the archive.

```sh
source .toolchain/env.sh
PICOVIM_NVIM=/usr/bin/nvim ./Scripts/verify-linux "$PWD"/.toolchain/nvim-{0.10.4,0.11.7,0.13.0}/bin/nvim
```

| Check | Result |
| --- | --- |
| Neovim 0.10.4, 0.11.7, 0.12.6, 0.13.0 (API 12–15) | Debug, release, AddressSanitizer with leak detection and ThreadSanitizer each passed 58/58 in 8 suites on every version. 928/928 across the [full matrix](testing.md#linux-verification). No portable tests skipped. |
| Debug and release probes | All four versions passed the mapped-key probe and 10/10 embedded demo stages in both builds. |
| 0.12.6 repeats | 15 independent runs, 870/870 |
| Invalid executable overrides | Probe and demo rejected absent files, relative paths, directories and empty overrides. All eight returned status 1 with no residual profiles. |
| Concurrent keyboard quit and Close | 40 ordinary and 40 chunked requests on each version. No false alerts in 320 sessions after the fix. |
| Format, warnings-as-errors, shell syntax and ShellCheck, workflow actionlint | Passed on Linux. The Mac script rejected Linux. With stand-in commands it detected a missing renderer test, a failing suite, a failed demo and an invalid executable. |
| Apple branches | Parsed arm64 and x86_64 macOS 13 syntax. Checked the conditional nine-target manifest in a temporary copy. Apple type checking stopped at the missing standard library. |
| Release workloads | Two [Linux runs](performance.md#stabilization-check--13-december-2026), each with 21 launches, four grids, a 10 MB file and 20,000 scrolls. All prior grid checksums matched. One run experienced swap. |
| Source transfer | Verified SHA-256 and all 52 file contents and modes. Rebuilt from a clean extraction with an external toolchain, an empty home and no repository caches. |

## Remaining gates

Check Apple SDK type checking and linking, Homebrew architecture and library paths, Darwin socket flags, termination callbacks and AppKit's deferred quit response. Exercise real startup failures, edited buffers, resizing and child cleanup. Inspect Retina and external-display typography, cursor contrast, decorations and the float disappearing. Record the [native release baseline](performance.md#mac-acceptance-plan). Linux flushes establish neither drawing time nor visible latency.

Keep the composed `ext_linegrid` interface. After acceptance, limit M3 to native input routing, IME, pointer, clipboard and focus behavior. Keep editing, mappings and mode state in Neovim. Native tab strips, Metal and packaging remain later work. The owner deferred license selection.
