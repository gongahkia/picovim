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
- Lifecycle checks include bad Lua, startup prompts, refused quit, late responses, signal and status exits and bounded diagnostics. A `vim.wait` barrier in startup verifies that Close cannot overtake queued input. A [test-only shell peer](../Tests/Fixtures/rpc-peer.sh) exercises stalled handshakes, idle and busy disconnects, and exit with unread input. Keep it executable in the source tree. Tests check the peer PID disappears.
- Presentation tests cover geometry, palette replacement, Unicode runs, cursor styles, transparency, stale frames and coalesced resizes. Window tests cover focus during modal input, repeated close during startup and resize, `'confirm'` cancellation, input rejection, saving after refusal, concurrent keyboard quit and profile cleanup.
- Frame assertions wait for an observable condition with a deadline. They never assume that an input acknowledgement means a redraw has happened. Temporary edits may be discarded only within the isolated harness.

The same [Lua demo](../Sources/IsolatedNeovim/Demo.lua) drives the window and the probe. Space advances from source to cursor movement, a saved edit, a highlight change, scrolling, a buffer switch, split resize, float, dismissal and daylight colors. One more Space restores the initial scene. The probe advances automatically using the status line and cursor as synchronization points.

## Plugin compatibility

The ordinary suite stays offline. Run `./Scripts/verify-plugins` with Git, Python 3, Swift and network access to fetch [locked commits](../Tests/Fixtures/plugins.lock) into a disposable directory. On Mac, `PICOVIM_VERIFY_PLUGINS=1 ./Scripts/verify-macos` adds both UI modes in debug and release. CI uses this path. Without the dependencies, the pinned suite reports a skip.

For local repeats, create a fresh directory with `./Scripts/verify-plugins --prepare-only "$PWD/.toolchain/plugins"`. Export `PICOVIM_PLUGIN_ROOT="$PWD/.toolchain/plugins"` and run `swift test --filter PinnedPluginTests`. Repeat with `PICOVIM_PLUGIN_UI=composed`. Use only a trusted cache. Each [scenario](../Tests/Fixtures/plugins.lua) has its own home, working files and runtime path. Native mode exercises the session's tabline negotiation and workspace events. A custom tabline stays in Neovim.

| Plugin | Interaction required by the test |
| --- | --- |
| lazy.nvim, Oil | Trigger lazy loading through `:Oil`, open the selected file. Also exercise eagerly loaded Oil through Ctrl-N. |
| Telescope, Snacks | Filter a real Git file list or pick a listed buffer, accept and check the opened file. |
| nvim-tree, Neo-tree | Open the tree and choose a file with Return. |
| which-key | Wait for the leader hint and complete the mapping. |
| bufferline, lualine | Draw both filenames, cycle buffers, check the custom tabline fallback. Check Insert and Normal status transitions separately. |
| nvim-cmp, blink.cmp | Request buffer completion and accept the candidate into the file. Blink uses Lua with binary downloads disabled. |
| Gitsigns | Draw a change sign in a disposable local repository, inspect the hunk and reset it. |
| nvim-treesitter | Use the installed Lua parser and pinned indentation queries to reindent a real line. No parser installation. |

These checks cover the selected interaction and redraw, not full plugin compatibility or the visual appearance of every overlay. Neovim 0.10 uses Gitsigns v1.0.2. Versions before 0.12 use nvim-treesitter v0.10.0. The newer revisions failed on those older APIs. The nvim-tree fixture disables both netrw and its redundant hijack, which otherwise left an `E216` in the isolated session.

## Linux verification

The offline suite exercises the built-in Lua Tree-sitter parser, completion, command-line mappings and Neovim's LSP client. The [test peer](../Tests/Fixtures/lsp-peer.py) requires Python 3, speaks stdio only and returns hover text for the disposable file it received through `didOpen`. The test checks attachment, the rendered hover and its dismissal. Run this subset with `swift test --filter PluginSurfaceTests`.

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

For the full M2B matrix, follow `verify-linux` with the release probes and reuse the freshly built release and sanitizer suites against each additional installation. Run from the Linux checkout with the same Swift toolchain.

```sh
(
  set -eu
  export ASAN_OPTIONS=detect_leaks=1
  for editor in /usr/bin/nvim "$PWD"/.toolchain/nvim-{0.10.4,0.11.7,0.13.0}/bin/nvim; do
    export PICOVIM_NVIM="$editor"
    .build/release/picovim-probe
    .build/release/picovim-probe --demo
    if [ "$editor" = /usr/bin/nvim ]; then continue; fi
    swift test -c release --disable-xctest --skip-build
    swift test --disable-xctest --scratch-path .build/asan --sanitize address --skip-build
    swift test --disable-xctest --scratch-path .build/tsan --sanitize thread --skip-build
  done
)
```

## Mac verification

The package declares macOS 13. The [Actions workflow](../.github/workflows/macos.yml) targets macOS 15 on pushes to `development/macos-integration`. The deployment floor needs its own test. Install full Xcode with Swift 6 and finish its first launch. Use the native Homebrew installation for the machine.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
brew install neovim msgpack pkgconf
export PKG_CONFIG_PATH="$(brew --prefix msgpack)/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
./Scripts/verify-macos
swift run picovim --demo
swift run picovim --smoke
```

[`verify-macos`](../Scripts/verify-macos) reports the OS, architecture, RAM, toolchain, editor, SDK, [MessagePack](https://formulae.brew.sh/formula/msgpack) flags and linked libraries. Debug and release each require both probes, all portable tests, the [bitmap tests](../Tests/PicoVimMacTests/RendererTests.swift) and [native input tests](../Tests/PicoVimMacTests/InputAdapterTests.swift). The live renderer test draws ten scenes and a reset at 1× and 2×.

Python 3 bounds each `--smoke-test` launch. Each build runs the native application with both strips, workspace only and Neovim-only presentation. It checks layout after resize, workspace navigation, a synthetic pointer click across splits, Visual copy to a private pasteboard, literal and pasted text, a mapped float, protected close and a subsequent save. The driver checks that the child PID and profile are gone. Interactive `--smoke` uses the same [disposable profile](../Sources/IsolatedNeovim/Smoke.lua) with normal input and the **system** clipboard. Copy or Cut changes that clipboard even in the disposable workspace.

For a local Neovim matrix, run the script once per installation with `PICOVIM_NVIM=/absolute/path/to/nvim`. To test a missing executable, run `PICOVIM_NVIM=/missing/picovim/nvim swift run picovim --demo`. To exercise startup errors and refusal without loading personal settings, run this after verification. The temporary path is printed for checking saved files.

```sh
(
  set -eu
  app="$(swift build -c release --show-bin-path)/picovim"
  work=$(mktemp -d /tmp/picovim-check.XXXXXX)
  echo "$work"
  cd "$work"
  mkdir -p config/nvim
  printf '%s\n' 'vim.o.confirm = true' "vim.cmd('sleep 1')" "error('disposable startup error')" > config/nvim/init.lua
  env -i PATH="$PATH" HOME="$work" TMPDIR="$work" LANG=en_US.UTF-8 \
    XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/data" XDG_STATE_HOME="$work/state" \
    XDG_CONFIG_DIRS="$work/etc" XDG_DATA_DIRS="$work/share" XDG_CACHE_HOME="$work/cache" \
    XDG_RUNTIME_DIR="$work" "$app"
)
```

After verifying the disposable save, remove only that temporary directory. A separate `swift run picovim` checks normal configuration loading. Keep fault injection and destructive tests out of that session.

### Manual acceptance

- [ ] Check launch, first frame, title bar, menus, activation, focus, minimize/restore, full screen and repeated launches. Check the missing executable error and normal configuration loading separately.
- [ ] Inspect both displays or scales. Verify ASCII columns, punctuation, combining accents, CJK continuations, emoji, installed Nerd Font symbols, trailing spaces, long lines and adjacent highlights without drift.
- [ ] Check normal, insert and replace cursor shapes, the inactive outline, syntax colors, bold, italic, reverse, underline, curl and strike. Try a live `:set guifont=Menlo:h16`.
- [ ] Advance all ten scenes with Space and loop. Check scrolling, split edges, status lines, the changed buffer, appearance and dismissal of the float, dark and light backgrounds and matching window chrome. Try `:split` in the disposable session too.
- [ ] Resize rapidly, shrink and grow again, then move between backing scales. Verify the final grid fits, with no stale strips or repeated resize requests while stationary.
- [ ] In the disposable session, close during startup and again at hit-enter. Check that Return works during focus and resize. Type `iKeep me`, Escape, then Close and Quit. Cancel Neovim's prompt with Escape. Try `:set noconfirm`, close while resizing, verify refusal preserves the edit, `:write kept.txt`, retry and inspect the file.
- [ ] In a clean disposable buffer run `:sleep 5`. Type `iQueued` and Escape, then immediately Close. If input is still queued, expect a refusal. Return to the editor, confirm the edit arrived, save it and retry.
- [ ] Check `:qall`, Close and Quit, including repeated requests. In a fresh demo identify only its child with `pgrep -P <picovim-pid> -x nvim`. Terminate **that disposable child only** and verify the error sheet. Check recorded child PIDs are gone after each exit and the demo profile is removed.
