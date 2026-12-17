# MacBook acceptance

Start with [the handoff](handoff.md). Use the physical keyboard, trackpad and display where available. The [hosted Mac run](https://github.com/gongahkia/picovim/actions/runs/49061141214) exercised an inactive, non-key window. Its driver invoked installed menu actions directly. The first desktop priority is real Command-key delivery after focus changes.

## Verify main

For a fresh checkout, run this in a directory without a `picovim` child. Use the default branch.

```sh
git clone https://github.com/gongahkia/picovim.git picovim && cd picovim
```

For an existing checkout, start at its root. Inspect `git status`, `git worktree list` and `git remote -v`. Continue only with a clean `main` tracking this repository and no operation in progress. If there are local edits, a different branch, local-only commits, missing history or a different origin, leave them intact and use a fresh clone elsewhere.

Run this check for either path. Stop on any error. It fetches the published branch, checks the known implementation, permits only a fast-forward and prints the revision to record.

```sh
(
  set -eu
  case "$(git remote get-url origin)" in
    https://github.com/gongahkia/picovim|https://github.com/gongahkia/picovim.git|git@github.com:gongahkia/picovim.git) ;;
    *) echo "Check origin before continuing" >&2; exit 1 ;;
  esac
  test "$(git branch --show-current)" = main
  test -z "$(git status --porcelain --untracked-files=all)"
  git fetch --no-tags origin refs/heads/main:refs/remotes/origin/main
  git merge-base --is-ancestor 64d8c0d19b20b189f9c8359ea884c6d7ba5eda15 origin/main
  git merge-base --is-ancestor HEAD origin/main
  git merge --ff-only origin/main
  test "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)"
  git ls-files --error-unmatch AGENTS.md CLAUDE.md docs/handoff.md docs/macos-acceptance.md Scripts/verify-macos
  test -x Scripts/verify-macos
  git log -1 --format='%H %s'
  git status -sb
)
```

Read the updated [engineering rules](../AGENTS.md) and [handoff](handoff.md) before acting. Keep changes local unless the owner authorizes publication for this session.

## Set up macOS

Finish first launch of full Xcode with Swift 6, SwiftPM and the macOS SDK. Install [Homebrew](https://brew.sh/) for the machine's architecture. Use its shell environment. Adjust `DEVELOPER_DIR` for a differently named Xcode. The package targets macOS 13. The verified hosted combination was macOS 15.8.3 arm64, Xcode 16.4 and Swift 6.1.2.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
sw_vers
uname -m
sysctl hw.memsize
xcode-select -p
xcodebuild -version
xcrun --sdk macosx --show-sdk-version
xcrun --find swift
swift --version
brew install neovim msgpack pkgconf python
export PKG_CONFIG_PATH="$(brew --prefix msgpack)/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
pkg-config --modversion msgpack-c
pkg-config --cflags --libs msgpack-c
git --version
python3 --version
nvim --version
```

Git and Homebrew need network access for setup. Python 3 runs the LSP fixture, plugin fetcher and smoke watchdog using its standard library. The Homebrew formula is `msgpack`. SwiftPM looks for `msgpack-c` and `msgpack.h`. The verification script also sets the pkg-config path for its own subprocesses.

## Run automated checks

Run from the package root in a logged-in Mac session. Check that `PICOVIM_COMMAND_KEYS` and `PICOVIM_NVIM` are unset unless testing overrides. Start with the full check. It fetches 70 [locked revisions](../Tests/Fixtures/plugins.lock) from GitHub, runs them in temporary profiles and removes the checkouts. The following commands are alternatives.

```sh
PICOVIM_VERIFY_PLUGINS=1 ./Scripts/verify-macos
```

Offline after installation, explicitly clear any plugin cache settings. Report the one skipped parameterized test and its 13 cases.

```sh
env -u PICOVIM_PLUGIN_ROOT -u PICOVIM_PLUGIN_UI PICOVIM_VERIFY_PLUGINS=0 ./Scripts/verify-macos
```

Expect [the script](../Scripts/verify-macos) to exit zero after warnings-as-errors debug and release builds, probes, portable and native tests, three launches per build, plus release interaction and bitmap samples. With plugins, expect 128 tests per build at the baseline and a separate composed plugin pass. Look for six `Verified smoke profile and child cleanup` lines. The unattended driver uses a private pasteboard. See [test coverage](testing.md#mac-verification) for what it asserts.

## Launch modes

Quit each session before the next. The demo and both smoke modes load a temporary home, configuration and files. They need no downloads. Their files disappear on normal exit, even after saving. **Interactive Copy and Cut replace the system clipboard.** Only paste known disposable text. Normal launch loads the user's actual configuration and plugins, which can write state or access the network.

| macOS command | Expected result |
| --- | --- |
| `swift run picovim --demo` | Space advances [ten rendering scenes](../Sources/IsolatedNeovim/Demo.lua). Always uses Neovim's composed grid. |
| `swift run picovim --smoke` | Interactive [disposable workspace](../Sources/IsolatedNeovim/Smoke.lua) with normal typing, both native strips and system clipboard. |
| `swift run picovim --smoke-test --tabs` | Automated window and private pasteboard. Check for `PicoVim native smoke passed`. Use the full script for timeout and cleanup assertions. |
| `swift run picovim --smoke --workspaces` | Only the native workspace bar. Use `swift run picovim --smoke --no-tabs` for fully composed UI. |
| `PICOVIM_COMMAND_KEYS=neovim swift run picovim --smoke` | Pass Command chords to Neovim. Try `:nnoremap <D-s> <Cmd>SmokeTheme<CR>` in this session. ⌘S should change theme. Use the menus to save or quit. |
| `PICOVIM_NVIM="$(brew --prefix neovim)/bin/nvim" swift run picovim --demo` | Select an absolute executable explicitly. Invalid overrides fail without falling back. |
| `swift run picovim` or `swift run picovim --no-tabs` | Real configuration, composed UI and system clipboard. Try only after isolated checks. |
| `swift run picovim --tabs` or `swift run picovim --workspaces` | Real configuration with both levels or just workspaces. A custom `tabline` takes priority. |

For hardware measurements build first, then run the executable directly. Keep the SwiftPM resource bundle beside it.

```sh
swift build -c release -j 2 -Xswiftc -warnings-as-errors
bin="$(swift build -c release --show-bin-path)"
printf '%s\n' "$bin/picovim"
"$bin/picovim" --smoke
```

## Desktop checklist

For the native panels and the work since this checklist was written, use [manual checks](manual-checks.md), which follows a normal day of use.

Run the demo, then interactive smoke. Record each item as passed, failed or untested in the [session record](handoff.md#session-record). If desktop automation is unavailable, ask the user only for the remaining physical observations.

- [ ] **Demo.** Check 01 Source, then press Space for Cursor, Edit, Highlight, Scroll, Buffer, Resize, Float, Dismiss and Day. One more Space resets. Switch apps to check the inactive cursor outline. Inspect Retina baselines, long columns, CJK, combining accents, emoji, available Nerd Font glyphs, bold, italic, reverse, undercurl and strike. Check no stale pixels after the float, theme change, rapid resize, minimize/restore or full screen. Cross displays if possible.
- [ ] **Focus and real shortcuts.** In smoke, note `:echo getpid() getcwd()` for cleanup. Click the `notes.txt` workspace, return with `gt`, switch apps with ⌘Tab and return. Without clicking the grid, type `gg0vl` in the left split to select the first two hyphens. Press ⌘C, Escape, `A`, ⌘V, Escape. Expect `-- PicoVim input--`. ⌘Z removes the suffix, ⇧⌘Z restores it and ⌘S clears the modified marker. Switch files via the strip and return. Repeat without clicking the grid, expecting two more hyphens. If a chord fails, compare the menu item.
- [ ] **Protect edits.** Back in `left/input.lua`, switch apps and return. Type `ggA keep-W`, then press physical Escape and immediately ⌘W. Expect refusal. Choose **Return to Editor**, confirm the suffix and continue typing. Type `ggA keep-Q`, Escape then ⌘Q immediately. Require the same recovery. Save with ⌘S and verify `:echo getline(1) ==# readfile(expand('%:p'))[0]` prints `1`. Use `:wa` if other fixture files changed. Quit successfully. In Terminal substitute the recorded values in `ps -p PID` and `test ! -d DIRECTORY`. Expect no child and no directory. Repeat a clean Close. Run [isolated startup and failure checks](testing.md#disposable-startup-and-exit-checks) separately.
- [ ] **Input and composition.** Reopen smoke. Type `i` then the literal five characters `<Esc>`. Stay in Insert until physical Escape. Try `i` then `jk`, `R` and Escape for bar, horizontal and block cursors. Check repeat, actual keyboard layouts, Option, dead keys, accents and emoji. Commit and cancel with each installed Chinese, Japanese and Korean input method. Expect underlined provisional text, candidates at the cursor after resize and exactly one committed string. Earlier-buffer reconversion is unsupported.
- [ ] **Clipboard and files.** In a fresh smoke session, use `:pwd` to locate its files. On `notes.txt`, try ⌘A, ⌘X and ⌘V. Check multiline text, Undo, Redo and Save. Try `:setlocal readonly` and expect Paste to refuse. Restore with `:setlocal noreadonly`. Test ⌘N and ⌘O using only [fixture files](../Sources/IsolatedNeovim/Smoke.lua) under that workspace path.
- [ ] **Pointer and terminal.** Click both splits, drag a selection across an edge, double/triple click and try right/middle buttons if present. Drag the separator. Narrow the split until a line overflows. Scroll horizontally and vertically with momentum. Verify `:set mouse=` disables grid interaction and `:set mouse=a` restores it. Use `:SmokeTerminal` to paste known text into `cat`. Leave terminal mode with `Ctrl-\` then `Ctrl-N`. Use `:bd!` only on that disposable terminal.
- [ ] **Two tab levels.** In a fresh smoke workspace compare `gt`, `Ctrl-W h`, `Ctrl-W l`, Ctrl-N and native selection. Check duplicate `input.lua` labels. Select the left file in the right split, edit it and see both views update. Close File must be unavailable while modified and while shared after saving. Switch only one view back. Create a workspace with +, use Move Left/Right, test overflow and close the clean extra workspace. Verify the original layout and [close policy](product.md#closing-a-visual-file-tab).
- [ ] **Mixed splits and fallback.** `:SmokeHorizontal` adds a split. Ctrl-P or F6 toggles a float, Space then `t` changes theme. Toggle `:SmokeTabline` and `:SmokeBar` separately, repeating each to restore. Expect the custom tabline to replace native controls and the winbar to suppress file strips. Check aligned clicks, readable status lines, float dismissal and returning interior strips. Compare `--workspaces` and `--no-tabs`.
- [ ] **Release package.** Run `Scripts/release-macos --version 0.1.0 --allow-dirty`: `build/release` holds a zip, a disk image and checksums. Open the disk image: PicoVim and an Applications link. Copy the app, open it, and check **PicoVim ▸ About PicoVim** shows the msgpack-c notice. With a Developer ID, add `--sign` and `--notarize`; `spctl --assess` must accept both.
- [ ] **App, launcher and windows (M7).** Run `Scripts/bundle-macos --install --link-cli ~/.local/bin`. Open PicoVim from the Dock and check `:echo $PATH` against a terminal. From a project shell run `picovim +2 README.md`, then `picovim .`. Check the title, the working directory and that both share one Dock icon. Try **Open With** from Finder on a text file and a folder. ⇧⌘N must reuse the front window's folder. Check ⌘+, ⌘− and ⌘0, full screen with native strips, and Settings font changes. With an unsaved edit in one of two windows, ⌘Q must close the clean window and stop at the refusal. Run `git commit` with `core.editor 'picovim --wait'`, then abort one with `:cq`. Temporarily set Settings ▸ Neovim to a missing path and check **Choose Neovim…**. Switch buffers and check the title, the proxy icon and the edited dot. Reopen a file from **Open Recent**, quit, and check the next window opens where the last one closed. Check the icon in the Dock, Finder and ⌘Tab.
- [ ] **Polish (M7E).** Watch the cursor glide between words, lines and splits with its trail, and blink per `guicursor`. Turn on Reduce Motion and expect jumps. Press ⌘+ and ⌘− and pinch: text should scale smoothly from the top-left. Create, close and switch workspaces and file tabs: tabs grow, collapse and the accent bar slides. With opacity 85% and blur, check the title bar stays clean while switching files, highlighted cells stay solid and Import from Ghostty matches the terminal. Set Option key to Left and check an `<M-j>` mapping with left Option while right Option still types `∆`. With transparent.nvim and a fallback background, check Visual selection and status lines use it. From the Dock, open a terminal with your own mapping and compare `echo $PATH` with Ghostty. Open ⇧⌘P: run Settings, Lazy sync, a described mapping, `:e ` with Tab completion and a mistyped command.
- [ ] **Daily setup and release sample.** After isolated checks, use normal launch with disposable files. Compare the usual keymaps, plugin pickers, completion, status line and floats with terminal Neovim. Leave dotfiles and personal files untouched. Record [release measurements](performance.md#mac-acceptance-plan) on the actual machine, including any unmatched conditions.

## If a check fails

- Check `xcrun --find swift` against `command -v swift`. Resolve a Command Line Tools-only selection with full Xcode and `DEVELOPER_DIR`. Compare `uname -m`, `brew --prefix`, `pkg-config --variable=libdir msgpack-c` and the script's `otool -L` output for mixed architectures. Confirm `python3` and the selected Neovim are on `PATH`. Use `PICOVIM_NVIM` with the matching runtime if needed.
- Separate a fetch failure from a failing interaction using the offline command. For a renderer or input failure run `swift test -j 2 --filter 'InputAdapterTests|RendererTests|TabStripTests'`. Compare `swift run picovim-probe --demo` with the live demo. For launch failures repeat `--smoke-test` with each tab policy. Keep the first failed stage and diagnostic. Standalone exit status alone is insufficient.
- Record the smallest reproducible sequence, expected and actual behavior, OS, architecture, versions, tab mode, keyboard layout and scale. Reproduce before changing code, add a focused regression test, then rerun that check, the Mac script and the failing desktop action. Mark unavailable hardware or input methods untested. Never weaken checks or force a user's editor to quit.
