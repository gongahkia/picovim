# PicoVim engineering handoff

## Start here

**Current work is on the local branch `feat/m7-daily-driver`.** Desktop acceptance of M2B–M5 ran on a physical Intel MacBook on 15 December 2026 and M7 is implemented; see the [session record](#session-record) for results, untested items and the next action. The steps below remain the procedure for a fresh Mac.

1. Follow [checkout and setup](macos-acceptance.md#verify-main). Record the tested `main` SHA and environment. Run `PICOVIM_VERIFY_PLUGINS=1 ./Scripts/verify-macos`. Expect both builds and test suites, both probes, both plugin policies and six clean application launches.
2. Run `swift run picovim --demo`, then `swift run picovim --smoke`. Follow the [desktop checklist](macos-acceptance.md#desktop-checklist). Check physical Copy, Paste, Undo, Redo, Save, then immediate Escape and ⌘W or ⌘Q. Both refusals must preserve the edit, allow recovery and end in a clean saved quit. Interactive Copy and Cut replace the system clipboard.
3. If a check fails, keep the first failure, reproduce in isolation and [narrow it down](macos-acceptance.md#if-a-check-fails). Compare `--workspaces` and `--no-tabs` for layout issues. Fix demonstrated defects with focused tests and repeat the affected checks. If offline, use the [offline command](macos-acceptance.md#run-automated-checks) and mark the plugin gap. A fallback alone does not pass the failing case.
4. After the isolated checks, try the real configuration on disposable files and [measure the release build](performance.md#mac-acceptance-plan). Record evidence below. Use the [desktop exit criteria](roadmap.md#desktop-acceptance) before proceeding to M6.

## What to preserve

PicoVim should earn daily use over terminal Neovim in Ghostty on an 8 GB MacBook. Read the [product and close policy](product.md), [source map](architecture.md#source-map) and [decision history](decisions.md). Neovim owns editing and layouts. Normal launch preserves its composed interface. Native workspace and shared file tabs are optional. Keep user configuration, mappings, plugin UI and unsaved changes intact.

## Verified baseline · 13 December 2026

`main` fast-forwarded from `7b6a522` to the [tested implementation](https://github.com/gongahkia/picovim/commit/64d8c0d19b20b189f9c8359ea884c6d7ba5eda15). The [historical macOS run](https://github.com/gongahkia/picovim/actions/runs/49061141214) passed on `64d8c0d19b20b189f9c8359ea884c6d7ba5eda15`. Check [Actions](https://github.com/gongahkia/picovim/actions/workflows/macos.yml) against the actual checkout for newer results. A push to `main` alone does not trigger this workflow.

| Evidence | Scope and result |
| --- | --- |
| Implemented | M0–M2 process, RPC, frame pipeline, native window and renderer. M3 input, clipboard, pointer and composition. M4 workspace observation and optional native strips. M5 isolated plugin interactions. [Milestone details](roadmap.md). |
| Linux | Omarchy 4.6.1 x86_64, Swift 6.4.3, msgpack-c 7.0.2. [Full matrix](testing.md#linux-verification) on Neovim 0.10.4, 0.11.7, 0.12.6 and 0.13.0. Each passed 118/118 in debug, release, ASan with leak detection and TSan. 1,888/1,888 across 16 runs. Another 15 debug runs on 0.12.6 passed 1,770/1,770. |
| Linux integration | All four versions passed the mapped-key probe, ten demo stages and both plugin policies in debug and release. A clean extraction passed 944/944 across eight debug/release runs. Before integration, strict format, warnings-as-errors debug build, 118 tests, both plugin policies, both probes and Git whitespace passed on 0.12.6. |
| Hosted macOS | macOS 15.8.3 arm64, Xcode 16.4, Swift 6.1.2, msgpack-c 7.0.2, Neovim 0.12.7. Debug and release each passed 128/128 including 10 native tests, 1×/2× bitmap checks and both probes. Six live launches across three tab policies passed private pasteboard, refused Close and Quit, save, exit and PID/profile cleanup. |
| Plugin coverage | [13 pinned interactions](testing.md#plugin-compatibility) passed with native tabline negotiation and composed UI in both builds. Swift Testing counts these cases as one parameterized test. Built-in LSP hover, Lua Tree-sitter and completion also run offline. Individual scenarios establish only the actions exercised. |
| Physical Mac | **Pending.** Real menu dispatch, layouts, IMEs, trackpad, Retina visuals, mixed splits, everyday plugins, physical footprint and display latency remain open. Intel, macOS 13 and Mac sanitizers are untested. |

[Linux release measurements](performance.md#integrated-linux-sample) include a 12.194 ms median first flush, 0.729 ms key to matching flush and 28,044 KiB idle process-tree PSS. [Hosted bitmap samples](performance.md#hosted-mac-sample) measure offscreen drawing. Neither series establishes visible latency or memory on a physical Mac.

## Findings worth retaining

- Hosted windows had an editor first responder but were inactive and non-key. Synthetic menu equivalents stalled or missed Copy. [The smoke driver](../Sources/PicoVimApp/ApplicationSmoke.swift) checks bindings and dispatches actions directly. Never infer physical shortcut delivery from this run.
- Xcode required Darwin geometry imports, explicit access on overrides and a targeted `@preconcurrency NSTextInputClient` conformance. Keep AppKit on the main actor. Replacement is confined to live marked text.
- Select All from Insert needs Neovim's unmapped input loop. Copy/Cut are bounded at 15 MiB, paste at 32 MiB. The ordered queue refuses excess input audibly at 4 KiB of pending notation or 256 actions. [Input and shutdown](architecture.md#commands-and-state) must preserve accepted bytes.
- A [launch race and stalled disposable quit](decisions.md#m5-and-integration) required separate launch and process-collection handling. A forced 850 ms reader delay reproduced an intermittent disconnect test failure. Waiting for peer readiness before the original 500 ms deadline passed three delayed reruns. Keep forced cleanup confined to disposable harnesses.
- [Native strips](architecture.md#native-strips) can leave spare space above a tall neighbor's status line. Suppressed plugin events can leave metadata stale until the next invalidation. Test the composed fallback before changing the renderer.

The historical M2B checkpoint predates M3–M5 and passed 58 portable tests. Its recovery archive had SHA-256 `04676a62cefb422a1c8d90d7ad134af7a01370424cbaaae6818b3c69aa55987b`. Use Git history for current work.

## Session record

### 15 December 2026 · M7 implementation on a physical Intel Mac

The owner asked for M7 implementation before desktop acceptance. Desktop acceptance of M2B–M5 is still pending as described above.

**Machine.** MacBook Pro 15,2 (2018), Intel Core i5, 8 GB, macOS 15.8.3, Command Line Tools only (no full Xcode), Swift 6.1.2, msgpack-c 7.0.2 from Homebrew, Neovim 0.12.4. Base `e9f9f01`. Committed on the local branch `feat/m7-daily-driver`, not pushed.

**Delivered.** See [M7 in the roadmap](roadmap.md#m7--daily-driver-v1), [opening files](product.md#opening-files), [settings](product.md#settings), [architecture](architecture.md#windows-the-launcher-and-the-environment) and [decisions](decisions.md#m7).

**Checks.**
- Baseline before changes: debug `swift test` 128/128 on this Mac, with the pinned plugin suite skipped (no network fetch).
- After changes: debug `swift test -Xswiftc -warnings-as-errors` 148/148, plugin suite skipped. `swift format lint --strict` and `git diff --check` clean.
- `Scripts/verify-bundle` passed. It covers the signature, no external libraries, the bundled `--smoke-test --tabs` and the launcher (`--wait`, `+3`, a path with a space, forwarded environment, `:cquit 3` returning 3). The bundled `--smoke-test` passed for all three tab policies, with the child gone and the profile removed.
- Manual, with disposable XDG config: two simultaneous launcher requests produced two windows in one app. A folder argument set the working directory. `open -a` from a minimal environment launched Neovim with the file, the file's folder and the login shell's `PATH`.
- Computer use: View ▸ Bigger, a live Settings font change, ⇧⌘N inheriting the folder and environment, and ⌘Q refusing with E37 on an unsaved buffer while closing the clean window. The app quit after the last window closed.
- One real-configuration launch happened during testing, on a nonexistent scratch path. It made no edits and quit cleanly.

**Second pass (M7D).** An original app icon, Open Recent, a title bar that follows the current buffer and a remembered window frame. Debug `swift test -Xswiftc -warnings-as-errors` 151/151 (plugin suite skipped), lint clean, `Scripts/verify-bundle` passed. With computer use and disposable XDG config: `:bnext` moved the title, subtitle and proxy icon to the second file; an unsaved change showed the edited dot; Open Recent listed both files newest first and opened one in a new window; after Quit the next window opened at the saved frame. AppKit did not fill a programmatic Open Recent menu, so PicoVim now builds it.

**Desktop acceptance on the same Mac (15 December 2026).** Branch `feat/m7-daily-driver` at `e92fdf7`, built bundle, Command Line Tools only.

- Automated: `Scripts/verify-macos` with `PICOVIM_VERIFY_PLUGINS=1`, run from a copy with only the `xcodebuild -version` line removed (no full Xcode). Exit 0: 151/151 debug and release, the composed and native pinned plugin passes, seven native smoke passes, six `Verified smoke profile and child cleanup` lines, bundle and launcher checks. Release sample: launch to first flush 66 ms, key to matching flush 3.8 ms.
- Passed with real keystrokes under full-screen control: **Focus and real shortcuts** (workspace click, `gt`, ⌘Tab away, return by the title bar, `gg0vl` ⌘C Escape `A` ⌘V Escape twice, ⌘Z, ⇧⌘Z, ⌘S, strip switch) and **Protect edits** (⌘W and ⌘Q immediately after Escape both refused with E37, typing continued, saved line matched disk, child and workspace removed after Quit).
- Passed: Insert stays on literal `<Esc>`, `jk`, bar, underline and block cursors. Option dead keys compose. Clicking during a pending dead key commits the accent, as TextEdit does. One unexplained jump to another line while still in Insert followed while the automation reported no focused element. Reproduce by hand before treating it as a PicoVim bug.
- Passed in the background: custom tabline and winbar toggles with strips returning, horizontal split, new and closed workspace, separator drag, strip overflow arrows, scrolling, drag selection, all ten demo scenes including Float, Dismiss and Day. The grey `~` rows in Day are Neovim's global `Normal`, which `winhighlight` does not remap.
- M7 item: `git commit` with `core.editor 'picovim --wait'` committed, and `:w | cq` aborted with git keeping the previous commit. The shell running agents sets `GIT_EDITOR=true`, which overrides `core.editor`. The **Choose Neovim…** sheet appeared for a missing Settings path. The app quit after its last window.
- Daily setup with the owner's configuration on a scratch file: Nord, lualine, indent-blankline, cursorline, colorcolumn, Telescope, Oil with mini.icons glyphs and Zen Mode render. transparent.nvim clears `Normal`, so the window falls back to black where Ghostty shows Nord at 90% opacity. The title becomes `[No Name]` while Telescope's prompt has focus.
- Untested: Chinese, Japanese and Korean input methods (none installed), Cut and Paste from the menus and multiline Cut by hand (the automation refuses clipboard menu items), `:SmokeTerminal`, `:set mouse=`, full screen, Finder **Open With**, the Choose Neovim panel itself, two displays, `--workspaces` and `--no-tabs` side by side, a clean install with `--install --link-cli`.

**Found and fixed.** A launcher crash (SIGILL, Swift main-actor check on Launch Services' queue). Login-shell capture timing out at 3 s against a 3.5 s zsh profile (now 10 s). The Settings layout gap. New Window losing a launcher window's environment.

**Untested.** `Scripts/verify-macos` (needs full Xcode), release-build tests, Apple silicon, macOS 13, a machine without Homebrew msgpack, fish and other shells, Finder Open With on a folder, full screen with native strips, Choose Neovim… and cascading across two displays. Linux was not rerun. The portable changes are in `PicoVimCore` and `PicoVimPresentation` and use only Foundation, so run `./Scripts/verify-linux` before relying on them there.

**Third pass (M7E, 15 December 2026).** Asked for by the owner after acceptance: Neovide-style cursor animation, configuration-driven polish, tab animations, smooth zoom and a native command palette. See [M7E](roadmap.md#m7--daily-driver-v1), [the palette](product.md#command-palette), [settings](product.md#settings), [architecture](architecture.md#window-chrome-translucency-and-the-palette) and [decisions](decisions.md#m7).

- Checks: debug `swift test -Xswiftc -warnings-as-errors` 162/162 (plugin suite skipped), `swift format lint --strict` clean, `Scripts/verify-bundle` passed. New tests cover cursor motion and blink, Option as Meta, ⇧⌘P routing, palette ranking, the new settings, Ghostty parsing and theme-name containment, floats keeping the title, and a real Neovim listing, completing and running a command and a mapping, including a failing command.
- Background computer use on the bundle with disposable XDG config: the palette opened from the menu, filled with app, configuration and plugin entries, completed `:PicoH` to `:PicoHello` and ran it, found a described mapping by its description and ran it, and `:bnext` moved the title cleanly. View ▸ Bigger twice enlarged the grid. The title bar no longer smears with 88% opacity.
- Found and fixed while checking: the palette laid out upside down inside a non-flipped blur view; it sat at the bottom of a non-flipped content view; command entries held the palette weakly, so nothing ran after it closed; a long error from a scheduled command left headless Neovim waiting for Enter; a clear title bar ghosted old titles.
- Not yet seen by a person: the motion itself (cursor trail, blink, tab growth and collapse, zoom easing, palette fade), blur over a real desktop, pinch, Option as Meta with a physical key and Import from Ghostty with the owner's file. `TabViewportTests` timed out once under a full parallel run and passed alone and on the next full run.

**Next action.** Owner review of M7E on the MacBook with the [polish checklist item](macos-acceptance.md#desktop-checklist). Then plugin-by-plugin checks ordered by usage (mason, lspconfig, LuaSnip, nvim-autopairs, Comment, indent-blankline, fugitive, noice, trouble, mini, conform, toggleterm, flash, fzf-lua, popular colourschemes). On the Omarchy Linux machine, run `./Scripts/verify-linux` for the portable changes in `PicoVimCore` and `PicoVimPresentation`, which now include the palette catalog, Ghostty import and cursor motion. Keep private logs and user data out of Git. Publication requires fresh authorization.
