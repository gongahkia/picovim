# MacBook acceptance

**Start from `development/macos-integration`.** The [hosted runs](https://github.com/gongahkia/picovim/actions/workflows/macos.yml?query=branch%3Adevelopment%2Fmacos-integration) build the app, launch isolated windows and exercise real Neovim on Apple Silicon. Physical input, visual quality and 8 GB performance still need inspection. Use the old M2B archive only for recovery.

## Get the right source

For development use a fresh checkout. Compare the printed SHA with the handoff message. If the branch has moved, inspect the intervening commits before testing.

```sh
git clone --branch development/macos-integration --single-branch https://github.com/gongahkia/picovim.git picovim-integration
cd picovim-integration
git rev-parse HEAD
git status -sb
```

For an offline source copy, transfer the entire `PicoVim-Integration-20261213` directory from Linux Downloads to Mac Downloads. Compare the digest with the handoff message. Extract into a new directory only after both checks succeed. The archive has a Git commit ID in its tar header and no Git history.

```sh
cd "$HOME/Downloads/PicoVim-Integration-20261213"
shasum -a 256 -c picovim-integration-20261213.tar.gz.sha256 &&
  dest=$(mktemp -d "$HOME/Downloads/picovim.XXXXXX") &&
  gzip -dc picovim-integration-20261213.tar.gz > "$dest/source.tar" &&
  git get-tar-commit-id < "$dest/source.tar"
# Compare the printed commit with the expected commit, then extract.
tar -xf "$dest/source.tar" -C "$dest" && cd "$dest/picovim-integration-20261213"
```

## Reproduce the hosted check

Finish first launch of full Xcode with Swift 6. Use Homebrew for the current architecture. Git and Python 3 are needed for the integration tests. If needed, set `PICOVIM_NVIM` to an absolute executable path. The optional plugin check fetches [locked revisions](../Tests/Fixtures/plugins.lock) into a temporary directory.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -version
swift --version
brew install neovim msgpack pkgconf python
export PKG_CONFIG_PATH="$(brew --prefix msgpack)/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
pkg-config --modversion msgpack-c
nvim --version
swift build -j 2 -Xswiftc -warnings-as-errors
swift build -c release -j 2 -Xswiftc -warnings-as-errors
PICOVIM_VERIFY_PLUGINS=1 ./Scripts/verify-macos
```

[The script](../Scripts/verify-macos) reports system details, checks both builds, tests, probes, live window launches and clean child exit. Run it without the plugin flag for offline checks. Failure triage starts with `swift test -j 2 --filter 'InputAdapterTests|RendererTests|TabStripTests'`, `swift run picovim-probe --demo` or `swift run picovim --smoke-test --tabs`. Repeat with `--workspaces` and `--no-tabs`. Record the first failing stage, file and line, OS, architecture, Xcode, Swift, Neovim, scale, input source and exact keys.

## Source map and switches

- [Application](../Sources/PicoVimApp/Application.swift) owns the menus. [EditorWindowController](../Sources/PicoVimApp/EditorWindowController.swift) owns a single [WindowSession](../Sources/PicoVimPresentation/WindowSession.swift) and handles asynchronous refusal of Close or Quit. [ApplicationSmoke](../Sources/PicoVimApp/ApplicationSmoke.swift) exercises that same window unattended.
- [EditorView](../Sources/PicoVimMac/EditorView.swift) handles AppKit events and marked text. [KeyboardAdapter](../Sources/PicoVimMac/KeyboardAdapter.swift), [Composition](../Sources/PicoVimPresentation/Composition.swift) and [Pointer](../Sources/PicoVimPresentation/Pointer.swift) separate conversion from delivery. Keys, [clipboard commands](../Sources/PicoVimCore/Editing.swift), pointer and tab actions share one bounded queue. `PICOVIM_COMMAND_KEYS=neovim swift run picovim --smoke` gives Command chords to Neovim. Menu actions remain available.
- [RPCConnection](../Sources/PicoVimCore/RPCConnection.swift) serializes the protocol. [GridRenderer](../Sources/PicoVimMac/GridRenderer.swift) draws complete frames. [Workspace](../Sources/PicoVimCore/Workspace.swift) observes changes on demand. [TabStrip](../Sources/PicoVimMac/TabStrip.swift) uses real handles. [FileStripLayout](../Sources/PicoVimPresentation/FileStripLayout.swift) reserves space in grid 1 and maps pointer and candidate positions back to the same bands.
- `--tabs` requests both levels. `--workspaces` requests the top bar only. `--no-tabs` restores the composed UI and disables the observer. Normal launch defaults to composed. Smoke defaults to both. The demo always uses the composed grid. Custom tablines take priority. Interior strips can disappear briefly during floats, completion and command entry. Mixed splits can leave space above the taller split's status line.
- The hosted toolchain needed Darwin Core Graphics geometry imports, explicit access on package-level overrides and a targeted `@preconcurrency NSTextInputClient` conformance for Objective-C callbacks. Keep AppKit on the main actor. Recheck SDK isolation diagnostics, Homebrew library architecture and deployment availability on other Xcodes, Intel and macOS 13. The hosted run covers one OS and SDK.

The [hosted smoke test](https://github.com/gongahkia/picovim/actions/runs/49060745596) logged an inactive app and non-key window. The driver resolves installed menu actions against its own first responder or window in that case. It checks both refused Close and refused Quit before Save and the successful Quit. Verify physical Command chords and menu focus separately on this Mac.

## Desktop checklist

Both commands below use temporary files. Quit each window before the next command. Interactive Copy and Cut change the **system clipboard**. The unattended check uses a private pasteboard.

```sh
swift run picovim --demo
swift run picovim --smoke
```

- [ ] Inspect initial draw, focus and inactive cursor, menus, minimize, restore, full screen and repeated launches. Press Space through all ten demo scenes and reset. Check long columns, baselines, CJK, combining marks, emoji, installed Nerd Font, decorations, light/dark themes, splits, scrolling and float dismissal. Resize quickly and cross displays if available.
- [ ] In [smoke](../Sources/IsolatedNeovim/Smoke.lua) type `i`, literal `<Esc>`, emoji, Option characters, repeated keys, then physical Escape. Check `jk` exits Insert, `R` changes cursor, Space then `t` switches theme, Ctrl-P or F6 toggles a float and Ctrl-N cycles files. Try an alternate keyboard layout and Command passthrough.
- [ ] Commit and cancel dead keys, Chinese, Japanese and Korean text. Check provisional styling, candidate location after resize, one commit and no duplicate text. Only the live marked span supports replacement. Earlier-buffer reconversion is outside this implementation.
- [ ] Check click, drag across an edge, double/triple click, contextual and middle click, separator drag, horizontal and vertical precision scrolling and momentum. Verify `:set mouse=` then `:set mouse=a`. Use `:SmokeTerminal` to paste into `cat`. Leave terminal mode with `Ctrl-\` then `Ctrl-N`, and use `:bd!` on that disposable terminal only.
- [ ] Check [Mac commands](product.md#mac-commands) with a Visual selection, Unicode and multiline text. Try Save, New and Open using only fixture files. Inspect refusal on read-only text. Check `gt`, Ctrl-W then `h` or `l`, native create, select, move, overflow, hover, close and modified indicators. Show one `input.lua` in both splits, edit it and check both views. Closing a shared or modified file should be unavailable.
- [ ] Try `:SmokeHorizontal`, `:SmokeTabline` and `:SmokeBar`. Use the same commands again to toggle the bars back. Close the extra split or reopen smoke. Verify clicks land on the drawn cells, status lines remain readable and plugin UI takes precedence. Compare the three tab policies.
- [ ] Type an edit, Escape then ⌘W or ⌘Q immediately. Verify refusal preserves it. Save with `:wa` and retry. Follow the [isolated failure checks](testing.md#mac-verification) for startup errors, prompt cancellation, repeated close during launch or resize, unexpected child exit and PID cleanup. Never inject faults into the user's session.
- [ ] Record [release measurements](performance.md#mac-acceptance-plan) separately from visual observations. Only after isolated checks, try normal launch against the user's usual configuration without changing dotfiles or personal files.

## Prompt for Claude

> In PicoVim on `development/macos-integration`, read AGENTS.md, docs/handoff.md and docs/macos-acceptance.md. Verify the source identity and run the full Mac script, then exercise both desktop modes and the checklist on this MacBook. Reproduce and correct demonstrated failures with focused tests. Preserve normal Neovim configuration, unsaved edits and the composed fallback. Record exact environment, results, native measurements and anything still unverified. Keep changes local. No license, packaging or scope expansion.
