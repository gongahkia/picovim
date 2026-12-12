# Building and testing

## Prerequisites

Use a Swift 6 toolchain with SwiftPM and Swift Testing, a real `nvim` executable, pkg-config and the C implementation of MessagePack. The library imports `msgpack.h` and links `msgpack-c`. Check discovery first.

```sh
nvim --version
pkg-config --modversion msgpack-c
swift --version
```

On x86_64 Omarchy without Swift, use the repository-local bootstrap. Host prerequisites include `gcc`, `curl`, `libarchive` (bsdtar), `pkgconf`, `neovim` and `msgpack-c`. No sudo or shell profile edits are needed by the script.

```sh
./Scripts/bootstrap-swift
source .toolchain/env.sh
```

The script puts the [Swift 6.4.3 Ubuntu 24.04 toolchain](https://www.swift.org/install/linux/ubuntu/24_04/) under ignored `.toolchain/`. The release archive's pinned SHA-256 was recorded after [signature verification](https://www.swift.org/install/linux/tarball/) with Swift's 6.x key. When absent on the host, `libncurses.so.6` and `libxml2.so.2` are extracted locally. The ncurses package is checksum-pinned. The XML package uses the current Arch package database's SHA-256. Allow about 5 GB including the download. Source the generated file in each new shell. Rerun the script after moving a checkout.

On a Mac, install full Xcode with Swift 6, select its command-line tools and install [Homebrew](https://brew.sh/). See [Mac verification](#mac-verification) below.

## Routine checks

```sh
swift build -j 2 -Xswiftc -warnings-as-errors
.build/debug/picovim-probe
.build/debug/picovim-probe --demo
swift test -j 2 --filter LineGridTests
swift test -j 2 --filter NeovimIntegrationTests
swift test -j 2 --filter 'PresentationTests|WindowSessionTests'
swift test -j 2 -Xswiftc -warnings-as-errors
swift format lint --strict -r Package.swift Sources Tests
git diff --check
```

Use `swift format -i -r Package.swift Sources Tests` to apply `.swift-format`. For a version matrix, set `PICOVIM_NVIM=/absolute/path/to/nvim` before the probe or `swift test` command. An unavailable executable fails the run. The tests do not skip integration.

## Isolation and assertions

[`IsolatedNeovim`](../Sources/IsolatedNeovim/IsolatedNeovim.swift) creates a private temporary home, working directory and XDG roots, and writes a disposable `config/nvim/init.lua`. The child receives an allowlisted environment. Neovim discovers the file normally. The config test inspects `vim.v.argv` and installs a mapping only if the expected UI is already attached. No headless flag, clean flag or alternate initialization file is used.

- Codec, RPC, capability and grid tests cover fragmented and adjacent messages, typed handles, corrupt input, bounds, partial redraws, grouped events, highlight inheritance, Unicode, scrolling and flush boundaries.
- Real integrations check keymaps, cursor and buffer notifications, split-local changes, shared edits visible in both screen regions, tabpage layouts, plugin floats, resize, large RPC transfers and a 10,000-line file.
- Lifecycle checks include startup prompts, refused quit, RPC errors, concurrent and late responses, unexpected status and signal exits, bounded diagnostics and a deliberately unresponsive temporary executable. That fixture tests handshake timeout only.
- Presentation tests cover scale and geometry bounds, palette replacement, Unicode runs, cursor styles, transparency, stale frames and coalesced resizes. The window tests close during startup, recover modified buffers, drain queued input, observe focus events and check temporary directory cleanup.
- Frame assertions wait for an observable condition with a deadline. They never assume that an input acknowledgement means a redraw has happened. Temporary edits may be discarded only within the isolated harness.

The same [Lua demo](../Sources/IsolatedNeovim/Demo.lua) drives the window and the probe. Space advances from source to cursor movement, a saved edit, a highlight change, scrolling, a buffer switch, split resize, float, dismissal and daylight colors. One more Space restores the initial scene. The probe advances automatically using the status line and cursor as synchronization points.

## Linux verification

[`verify-linux`](../Scripts/verify-linux) runs strict formatting, debug builds, the suite and both probes, 15 independent full repeats, release builds and tests, then both sanitizers. Extra absolute paths add debug matrix entries. Each installation needs its matching runtime. On this checkout, the extra [Neovim releases](https://github.com/neovim/neovim/releases) are unpacked under the ignored `.toolchain` directory. The bootstrap installs Swift only.

```sh
./Scripts/verify-linux                                  # current nvim
# Or run the same checks plus all three additional releases in Bash
PICOVIM_NVIM=/usr/bin/nvim ./Scripts/verify-linux "$PWD"/.toolchain/nvim-{0.10.4,0.11.7,0.13.0}/bin/nvim
```

To run just the deeper checks with Swift 6.4.3 after a debug test build, use the following.

```sh
swift build -c release -j 2 -Xswiftc -warnings-as-errors
swift test -c release -j 2 -Xswiftc -warnings-as-errors
for run in {1..15}; do swift test --disable-xctest --skip-build || break; done
swift test -j 2 --disable-xctest --scratch-path .build/asan --sanitize address
swift test -j 2 --disable-xctest --scratch-path .build/tsan --sanitize thread
```

All project tests use Swift Testing. The sanitizer runs omit the empty XCTest runner, which reported allocations in XCTest itself on this Linux toolchain. Keep leak detection enabled. See [performance](performance.md) for the release sampler and [handoff](handoff.md) for recorded outcomes.

## Mac verification

**Awaiting a real Mac.** The package declares macOS 13. The [local Actions workflow](../.github/workflows/macos.yml) targets a macOS 15 runner. A passing newer runner alone would leave the deployment floor untested.

```sh
brew install neovim msgpack pkgconf
export PKG_CONFIG_PATH="$(brew --prefix msgpack)/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
./Scripts/verify-macos
swift run picovim --demo
swift run picovim
```

[`verify-macos`](../Scripts/verify-macos) checks Xcode, Swift, Neovim and `msgpack-c`, builds debug and release, runs both probes and the full suite, then explicitly checks the live bitmap smoke test. [Renderer tests](../Tests/PicoVimMacTests/RendererTests.swift) draw into sRGB bitmaps at 1× and 2×. They check clear and clip regions, glyph coverage, underline color, active and inactive cursors, bar geometry, old cursor erasure and a line-spacing change. No screenshots or fixed font outlines are required.

### Manual acceptance

- [ ] Launch the demo, then a normal session. Check first responder, title bar, menus, a startup prompt and the actual loaded user configuration. Try an invalid `PICOVIM_NVIM` and check for an actionable error.
- [ ] Inspect both displays or scales. Verify ASCII columns, punctuation, combining accents, CJK continuations, emoji, installed Nerd Font symbols, trailing spaces, long lines and adjacent highlights without drift.
- [ ] Check normal, insert and replace cursor shapes, the inactive outline, syntax colors, bold, italic, reverse, underline, curl and strike. Try a live `:set guifont=Menlo:h16`.
- [ ] Advance all ten scenes and loop. Check split edges and status lines, the changed buffer, appearance and dismissal of the float, dark and light backgrounds and matching window chrome.
- [ ] Resize rapidly, shrink and grow again, then move between backing scales. Verify the final grid fits, with no stale strips or repeated resize requests while stationary.
- [ ] In a disposable normal session type `iKeep me`, Escape, then Close and Quit. Confirm refusal keeps the edit. Save to a fresh temporary path with `:write`, retry and verify the file and clean exit.
- [ ] Close during launch and after normal use. In a fresh demo identify only its child with `pgrep -P <picovim-pid> -x nvim`. Kill **that disposable child only** and verify the error sheet. Check recorded child PIDs are gone after each exit and the demo profile is removed.
