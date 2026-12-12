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

For a future Mac build, start with Xcode's Swift toolchain and Homebrew `neovim`, `msgpack` and `pkgconf`. Verify header and library discovery with `pkg-config --cflags --libs msgpack-c`. This procedure has not yet been tested on a Mac.

## Routine checks

```sh
swift build -j 2 -Xswiftc -warnings-as-errors
.build/debug/picovim-probe
swift test -j 2 --filter LineGridTests
swift test -j 2 --filter NeovimIntegrationTests
swift test -j 2 -Xswiftc -warnings-as-errors
swift format lint --strict -r Package.swift Sources Tests
git diff --check
```

Use `swift format -i -r Package.swift Sources Tests` to apply `.swift-format`. For a version matrix, set `PICOVIM_NVIM=/absolute/path/to/nvim` before the probe or `swift test` command. An unavailable executable fails the run. The tests do not skip integration.

## Isolation and assertions

`Tests/Support` creates a private temporary home, working directory and XDG roots, and writes a disposable `config/nvim/init.lua`. The child receives an allowlisted environment. Neovim discovers the file normally. The config test inspects `vim.v.argv` and installs a mapping only if the expected UI is already attached. No headless flag, clean flag or alternate initialization file is used.

- Codec, RPC, capability and grid tests cover fragmented and adjacent messages, typed handles, corrupt input, bounds, partial redraws, grouped events, highlight inheritance, Unicode, scrolling and flush boundaries.
- Real integrations check keymaps, cursor and buffer notifications, split-local changes, shared edits visible in both screen regions, tabpage layouts, plugin floats, resize, large RPC transfers and a 10,000-line file.
- Lifecycle checks include startup prompts, refused quit, RPC errors, concurrent and late responses, unexpected status and signal exits, bounded diagnostics and a deliberately unresponsive temporary executable. That fixture tests handshake timeout only.
- Frame assertions wait for an observable condition with a deadline. They never assume that an input acknowledgement means a redraw has happened. Temporary edits may be discarded only within the isolated harness.

## Deeper verification on Swift 6.4.3

```sh
swift build -c release -j 2 -Xswiftc -warnings-as-errors
swift test -c release -j 2 -Xswiftc -warnings-as-errors
swift test --disable-xctest --skip-build --maximum-repetitions 15 --repeat-until fail
swift test -j 2 --disable-xctest --scratch-path .build/asan --sanitize address
swift test -j 2 --disable-xctest --scratch-path .build/tsan --sanitize thread
```

All project tests use Swift Testing. The sanitizer runs omit the empty XCTest runner, which reported allocations in XCTest itself on this Linux toolchain. Keep leak detection enabled. See [performance](performance.md) for the release sampler and [handoff](handoff.md) for recorded outcomes.
