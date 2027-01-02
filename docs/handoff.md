# PicoVim engineering handoff

## Start here

**State on 23 December 2026.** Local `main` tracks `origin/main`; the owner had the work up to `098e058` pushed on 23 December. GitHub's `main` carries these commits on top of the repository's older history, so commit IDs in records before that date may exist only on the local branch `backup/main-before-github`. Sessions ran on an Apple silicon MacBook (macOS 26.5, Xcode 26.6, Swift 6.3.3, Neovim 0.13.0). Since 17 December they built the whole running to-do, features from other Neovim apps in three batches with multigrid, and on 19 December four more panels at the owner's request: diagnostic callouts, a minimap, a Tests panel for neotest and a terminal drawer. Most of it was looked at in the app with a test profile on 22 December, not yet with the owner's configuration. The [session record](#session-record) lists evidence, untested items and the next action, and [Left to do](#left-to-do-23-december-2026) lists what remains. What the owner still has to try by hand is gathered in [manual checks](manual-checks.md); read its Findings first and fix what is listed there. Further publication and releases need the owner's fresh authorization.

Pick the section for the device you are on.

- **The owner's Intel MacBook (macOS 15, Command Line Tools only).** Check out the branch, `export PKG_CONFIG_PATH="$(brew --prefix msgpack)/lib/pkgconfig"`, then `swift test -j 4 -Xswiftc -warnings-as-errors` and `Scripts/bundle-macos && Scripts/verify-bundle`. `Scripts/verify-macos` needs full Xcode; without it, run a copy with only the `xcodebuild -version` check removed and say so. Drive the app in the background with disposable `XDG_CONFIG_HOME`, `XDG_DATA_HOME` and `XDG_STATE_HOME`. The PicoVim settings domain is `io.github.gongahkia.picovim`; the owner's real settings live there now, so never delete it wholesale. Next: the owner's review of the [polish checklist item](macos-acceptance.md#desktop-checklist), then plugin checks by usage.
- **Another Mac (Apple silicon, macOS 13, or without Homebrew msgpack).** Follow [checkout and setup](macos-acceptance.md#verify-main), run `PICOVIM_VERIFY_PLUGINS=1 ./Scripts/verify-macos`, then the [desktop checklist](macos-acceptance.md#desktop-checklist). Untested there: the bundle's own msgpack copy, the layer-backed editor view and blur, macOS 13's lack of `NSApp.activate()` and display links (the cursor uses a timer for this reason).
- **Omarchy Linux (x86_64).** Only `PicoVimCore` and `PicoVimPresentation` build there. Run `./Scripts/bootstrap-swift`, `source .toolchain/env.sh`, then `./Scripts/verify-linux` (the [Linux matrix](testing.md#linux-verification)). New portable code since the last Linux run: the palette catalog and runner, palette search, Ghostty import and first-run adoption, cursor motion and blink, Option key sides, the `Normal` background report in the title observer and the fallback palette. `GhosttyImport` reads `~/.config/ghostty` there too. Record versions and counts below.

If a check fails, keep the first failure, reproduce it in isolation and [narrow it down](macos-acceptance.md#if-a-check-fails). Fix demonstrated defects with focused tests and repeat the affected checks.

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
| Plugin coverage | [13 pinned interactions](testing.md#plugin-compatibility) (40 since December 2026; see the [plugin queue](plugins.md)) passed with native tabline negotiation and composed UI in both builds. Swift Testing counts these cases as one parameterized test. Built-in LSP hover, Lua Tree-sitter and completion also run offline. Individual scenarios establish only the actions exercised. |
| Physical Mac | Pending on 13 December. Run on an Intel MacBook on 15 December: see the [session record](#session-record). IMEs, Apple silicon, macOS 13, physical footprint, display latency and Mac sanitizers remain open. |

[Linux release measurements](performance.md#integrated-linux-sample) include a 12.194 ms median first flush, 0.729 ms key to matching flush and 28,044 KiB idle process-tree PSS. [Hosted bitmap samples](performance.md#hosted-mac-sample) measure offscreen drawing. Neither series establishes visible latency or memory on a physical Mac.

## Findings worth retaining

- Hosted windows had an editor first responder but were inactive and non-key. Synthetic menu equivalents stalled or missed Copy. [The smoke driver](../Sources/PicoVimApp/ApplicationSmoke.swift) checks bindings and dispatches actions directly. Never infer physical shortcut delivery from this run.
- Xcode required Darwin geometry imports, explicit access on overrides and a targeted `@preconcurrency NSTextInputClient` conformance. Keep AppKit on the main actor. Replacement is confined to live marked text.
- Select All from Insert needs Neovim's unmapped input loop. Copy/Cut are bounded at 15 MiB, paste at 32 MiB. The ordered queue refuses excess input audibly at 4 KiB of pending notation or 256 actions. [Input and shutdown](architecture.md#commands-and-state) must preserve accepted bytes.
- A [launch race and stalled disposable quit](decisions.md#m5-and-integration) required separate launch and process-collection handling. A forced 850 ms reader delay reproduced an intermittent disconnect test failure. Waiting for peer readiness before the original 500 ms deadline passed three delayed reruns. Keep forced cleanup confined to disposable harnesses.
- [Native strips](architecture.md#native-strips) can leave spare space above a tall neighbor's status line. Suppressed plugin events can leave metadata stale until the next invalidation. Test the composed fallback before changing the renderer.

The historical M2B checkpoint predates M3–M5 and passed 58 portable tests. Its recovery archive had SHA-256 `04676a62cefb422a1c8d90d7ad134af7a01370424cbaaae6818b3c69aa55987b`. Use Git history for current work.

## Session record

### 25 December 2026 · popular plugins drawn natively, then a look-and-feel audit

At the owner's request: the remaining built-in gaps, native views for the most popular plugins that have something to draw, and an audit of every panel. Items 42 to 44 of the [running to-do](native-ui.md#running-to-do-17-december-2026) list what was built, fixed and left.
- `OverlayPanel` now sizes panels to their lists (`fit`), draws one selection (`PanelRowView`) and places key hints (`layoutNote`). Use them in new panels.
- Telescope pickers are created best first (`pickers.new` is wrapped) so its own "next" moves down the panel.
- Real faults found on the way: staged diffs through gitsigns compared with the commit before HEAD, diffs of a file with unsaved changes failed with E37, and Packages ran Clean without saying what it deletes.
- **Checked:** 435 tests pass in both modes, and all 72 pinned-plugin scenarios pass with native, composed and separate-window UI. Off-screen pictures of the panels, trees, blame and Telescope with the owner's configuration look right.
- **Not checked:** a focused window, real clicks, Clean's confirmation sheet, a failed mason install, which-key scrolling on screen, and CodeCompanion or CopilotChat.
- **Next action:** the owner tries the newer list in [manual checks](manual-checks.md). Not installed or pushed.

### 25 December 2026 · completion menu, Markdown outline, Zen mode

At the owner's request, items 38 to 41 of the [running to-do](native-ui.md#running-to-do-17-december-2026), each with its switch.
- `Completion.swift`, `ZenMode.swift` and `PluginCommands.swift` wrap the plugins' own functions once they load (`PluginHooks.swift`) and put them back when switched off.
- Code blocks and quotes alone in a narrow panel wrapped one letter per line. `MarkdownRenderer` now gives their boxes a full width.
- **Checked:** 421 tests pass in both modes, and nine pinned-plugin scenarios pass with native and composed UI. Off-screen pictures with the owner's configuration look right for each surface.
- **Not checked:** a focused window, clicks on the menu and typing by hand. Drawing the whole menu into an off-screen picture took 17 ms, 1.7 ms of it the list itself; on-screen cost is not measured. nvim-cmp calls a deprecated Neovim function when it opens documentation, so Neovim shows its notice once; that is cmp's own.
- **Next action:** the owner tries the new items in [manual checks](manual-checks.md). Not installed or pushed.

### 23 December 2026 · native by default, see-through Settings, fonts at once

The owner is using the app daily and asked for these.
- The status bar, command line and messages start on; short messages are one toast that changes in place (`NoticeCenter.show`).
- The status bar follows the window's opacity: `GridRenderer.covers` paints its background and leaves out Neovim's cells beneath.
- The Settings window follows the editor's opacity and blur.
- A new weight that kept the cell size was not drawn until the next redraw; `EditorView.typography` now asks for one.
- From the owner's screenshots: the mode moved into the native status bar (`ModeStatus`), and repeated undo no longer opens the Output panel (`MessageBatch`); the panel had counted every message since the last command.
- Closing or quitting over unsaved changes asks to save, discard or cancel (`UnsavedPrompt`, `askAboutUnsaved`). Saving, failed saves and discarding are tested against Neovim; the sheet itself has not been clicked through.
- The palette and panels open in the centre of the window (`PanelPlacement`). So does the command line field, at the owner's request; watch whether it covers the match while searching.
- Evidence: the new tests, with the weight test failing without its fix, and the full suite in both modes. Two timing tests can time out in a full run on a busy Mac and pass alone. Not yet seen in the running app.

### 23 December 2026 · startup time of every page

The owner asked to measure how long every page takes to open and to improve it.
- `PICOVIM_MEASURE_PAGES` (`PageTiming`) times launch-to-panel work without showing a window. Results and method are in [performance](performance.md#every-page--23-december-2026).
- Settings builds a page's controls when it is first shown and keeps them; Neovim starts before the menus load; the palette opens with the last known commands; Problems shows diagnostics before the TODO search ends; Packages asks mason only for its Tools section; Git no longer waits on `waitUntilExit()`.
- Tried and dropped: replacing the panels' stack views and measuring buttons by hand. The work did not change.
- The sidebar, at the owner's request: no sliding rows when it reveals the current file, no rebuild of an unchanged list, Git asked alongside the file list. Later openings went from 294 to 15 ms. `SidebarView` has no automated test; it was measured, not looked at.
- A review of these changes found and fixed two slips: with the menus installed late, the first window was missing from the Window menu until renamed (also after changing the shortcut setting), and the debugger's toolbar could cover an open panel.
- Typing and cursor movement, at the owner's request: every key repainted the whole window. `GridDamage` now marks only the changed rows, so a cursor move costs the app 0.13–0.20 ms instead of 8–12 ms with the native status bar, and about 2.5 ms with Neovim's own status line ([figures](performance.md#one-key--23-december-2026)). An earlier note here that partial redraws were not worth building was wrong.
- `GridDamageTests` compares pictures: nothing outside the marked areas may differ, with and without file strips and in both modes. Watch in daily use for stale text or cursor marks; `EditorView.display` decides when to repaint everything.
- It does not help when every row changes: scrolling, and moving up or down with `relativenumber`, still cost about 10 ms. Row layers, below, now cover both.
- What a key costs with the owner's configuration has not been measured.
- Evidence: 404 tests pass in both modes. Not yet seen in the running app.

### 24 December 2026 · Oil as a native list, a clearer pending accent

At the owner's request, from a screenshot of Oil's text loading bar behind a macOS permission prompt.

- **Oil file list** (to-do item 37, on by default): `Folders.swift` reads the visible entries through Oil's functions and `FolderListView` draws them over the same rows. A loading folder shows a spinner after 200 ms, when Oil would draw its bar.
- **Pending accent:** the owner saw nothing after ⌥E in the installed app. It could not be reproduced: with the owner's settings, in a window placed off screen and captured as macOS composes it, the accent was drawn, but as a few pixels in a black cell. It now has its own view (`CompositionView`), tinted in the accent colour, and the grid no longer changes how it draws while text is composed.
- **Evidence:** 410/410 tests with separate windows off and on. `FolderListTests` drives pinned Oil in both modes: entries, columns, links, clicks, Insert mode, unsaved changes, a float, loading and opening. Pictures of the whole app with the owner's configuration showed the list, a split, a float over it, loading and Insert mode as intended.
- **Not checked:** either change in a focused window on screen; Oil over SSH; loading behind a real permission prompt (Oil's loading state was set by hand).
- **Next action:** the owner runs [Do these first](manual-checks.md#do-these-first--none-done-yet), not started as of 25 December. If the accent still doesn't show, log `setMarkedText` in the focused app.

### 24 December 2026 · launch and scrolling in the running app

A copy of the app with its own bundle identifier, the owner's settings and configuration, and scratch files. It found two defects, both fixed:
- **The remembered environment was wiped by launches through macOS** (Finder, the Dock). Apps start with `XPC_FLAGS=1` and their children get `0x0`; `RememberedEnvironment` took that for an unknown shell variable, forgot everything, and the next launch waited for the login shell. macOS's own process variables are now ignored. The earlier "Finder-like" timing started the binary directly, without that variable, so it missed this. `PICOVIM_MEASURE_PAGES` never saves the environment either; `--service` does and opens no window. Started that way through `open`, the old build lost all 12 remembered values and the fixed one kept them, twice each ([figures](performance.md#every-page--23-december-2026)).
- **A tall see-through split beside stacked ones was drawn twice** (`FileStripLayout.Slice.clear` was filled without being cleared first), since file strips and see-through windows were first combined. `aTallSplitBesideStackedOnesIsPaintedOnceWhenSeeThrough` fails without the fix.
- The test runs found a third: the cursor timer could stop in the tick in which the last particles died, leaving their area to be redrawn with every later cursor move. `scheduleCursor` now runs until that area is cleared.
- A second pass the same day, on the installed `a3413c4`: both fixes hold in a window (12 values kept after a launch; no second text in the tall split). Smooth scrolling was caught mid-slide in one window (row layers) and in a tall split beside stacked ones (which still uses the whole-grid drawing): text aligned, no seams, rows clipped cleanly at the edges. In an unfocused window the cursor's outline goes straight to its cell while the text still glides.
- Option-E, E typed `é` in the unfocused window. The pending `´` was not visible there. `GridLayersTests` now checks in the picture that it is drawn and leaves nothing behind, so the background key delivery is the likely reason; **not confirmed in a focused window**.
- Evidence: 409 tests pass in both modes, run one at a time. In parallel on a busy Mac (load 45–100) five timing tests timed out, and each passed alone.

### 24 December 2026 · typing with plugins, many open files

Measured at the owner's request ([figures](performance.md#typing-with-real-plugins-and-many-files--24-december-2026)); PicoVim needed no change. Its share of a key is small beside the plugins', and 1,000 open files do not slow typing.

### 24 December 2026 · launch

- Neovim starts at the top of `main` and attaches while macOS still makes the first window (`EarlyNeovim`, `NeovimSession.prepare`). First screen drawn: 321 → 249 ms from a terminal, 325 → 264 from an environment like Finder's, which held in practice only once the remembered environment stopped being wiped, above ([figures](performance.md)).
- The prepared Neovim is taken only for the same executable, arguments, environment and folder; otherwise, as when Finder opens a file, it is discarded before it reads any configuration (`aPreparedNeovimLoadsNothingUntilItIsAttached`). `--service`, `--server` and isolated modes never prepare one.
- The grid size is remembered in the `FirstWindowGrid` preference with what decides it (window size, scale, font, tabs, status bar). A wrong size only costs a resize.
- Checked in the running app on 24 December, above. What is left of launch is mostly AppKit and the owner's configuration.
- Evidence: the full suite in both modes.

### 23 December 2026 · scrolling with row layers

The owner asked for faster scrolling, and for smooth scrolling if PicoVim lacked it. It exists (Settings ▸ Smooth scrolling, off by default), but each step repainted the whole grid.
- `GridLayers` draws each row in its own layer; a prototype was measured first. Scrolling by three lines costs 0.44 ms instead of 5.3, moving with `relativenumber` 0.8 instead of 5.4, a step of a smooth scroll 0.05 instead of 10.2 ([figures](performance.md#scrolling--23-december-2026)).
- A held key now glides: a scroll that starts before the last one settled carries on from it. `ScrollFinder` recognises scrolls Neovim draws without reporting.
- `GridLayersTests` compares pictures of the layers with a whole redraw after 15 kinds of change, with and without file strips and see-through windows, and at frozen moments of a slide. It found and fixed a cut-off cursor outline and misplaced outgoing rows.
- Seen in the running app on 24 December, with and without smooth scrolling: no seams or uneven colours. Still look for flashes when a pop-up with a shadow opens or text is composed. `EditorView.rowLayers = false` brings back the old drawing.
- Evidence: 407 tests pass in both modes; `liveWorkspaceBarDefersToCustomTablineAndResumes` can time out in a full run on a busy Mac and passes alone.

### 22 December 2026 · in-app pass and memory comparison

A copy of the release bundle with its own bundle identifier and settings ran on a disposable profile (neotest with the fixture adapter, lualine, the fixture language server), so the owner's settings were never touched.

- **Seen working:** the Tests panel through a run, the terminal drawer with two shells, callouts, minimap, lightbulb, indent guides, colour previews, scope header, native status bar, fold triangles; under multigrid, file strips, per-window scrollbars, float blur and shadow; box drawing with `linespace=4`. Quick Info opened when the app was in front, but its popover could not be captured.
- **Found and fixed**, each with a test except the overlay and the panel's redraw: the Tests panel's blank first view, particles left on screen, callouts left behind by edits (and shown with diagnostics switched off), the drawer's shells in the file strips, the scope header over the frame-time overlay.
- **Frame times** while scrolling with multigrid: median 0.8 ms, p95 1.2 ms against a 16.7 ms budget (60 Hz), on a loaded machine. No case for a Metal renderer on this evidence.
- **Memory:** about 88% of Neovim's growth also happens in a terminal, without PicoVim; one pair of runs cannot settle the rest ([measurements](performance.md#app-against-terminal-22-december-2026)).
- **Tests:** 371 passed in both modes, and the pinned `neotest`, `tinyinline` and `toggleterm` scenarios. Other full runs, at load averages of 22 to 85, timed out in up to four timing tests (most often `liveWorkspaceBarDefersToCustomTablineAndResumes`), with and without the new tests; those pass alone.
- **Workspace bar:** at the owner's request it now stays hidden with one workspace (`TabStripTests`), and a file tab's menu gained Open in New Workspace. Not yet seen in the app.
- **Not looked at:** window animations in motion, smooth scrolling, ligatures, window tabs, the Markdown and HTML previews, light and dark switching, Services, Shift-drop, and attaching. The owner came back to the Mac, so the pass stopped.

### 19 December 2026 · four more panels and the plugin page

The owner asked for the panels the native-UI survey had left out, plus items 3 and 4, with in-app checks and the memory soak left for the next day. Nothing here has been seen in the app. Each surface has a switch in Settings ▸ Native UI and was checked in a rendered image, except the Tests panel, which lives in the app target and has no view test.

- **4, stand-asides proved** (`d1f6c47`): nvim-treesitter-context, nvim-colorizer.lua, mini.hipatterns and nvim-lightbulb pinned and loaded late; indent-blankline checked against the indent guides.
- **33, diagnostic callouts** (`2cca04f`; `DiagnosticCalloutTests`, `DiagnosticCalloutViewTests`, pinned `tinyinline`). Off by default. The first full run found that a blame line or `vim.diagnostic.config` change shows only as a redraw, so the watcher now gathers on every redraw (cheap; unchanged results are not sent).
- **34, minimap** (`a4da0dd`; `MinimapTests`, `MinimapViewTests`, pinned `neominimap` and `minimap`). Off by default. The pinned test found that neominimap has no `neominimap` module, so the check would never have seen it; its `:Neominimap` command is used instead.
- **35, Tests panel** (`5faa580`; `TestRunnerTests`, pinned `neotest` with a fake adapter). neotest's first run sometimes skips its running marks (the run starts before its state tracker knows the adapter), and its signs keep the last result during a rerun, so the running count comes from `status_counts`. The scenario passed four runs in a row after that (three alone, then within the whole pinned suite).
- **36, terminal drawer** (`d5ed286`; `TerminalDrawerTests`, `TerminalBarTests`, the pinned `toggleterm` scenario extended). A test found that the drawer script dropped its own refusals; fixed. Tabs showed Neovim's `term://…` names until the program's name replaced them.
- **3, plugin page** refreshed: [plugin support](plugin-support.md) now lists every surface built since 17 December and every proven stand-aside.

The full suite (368) passed in both modes after each commit, and the whole pinned-plugin suite passed after the last. Lint passed. Empty folders left by an earlier failed fetch in `.toolchain/plugins` were removed (each held only a commit-less `.git`).

### 19 December 2026 · the rest of the native-UI to-do

The owner asked to keep building and leave the in-app checks for later, so nothing here has been seen in the app. Every surface has a switch in Settings ▸ Native UI, stands aside for the plugin that does the same job, and was checked in rendered images.

- **24, code-action lightbulb** (`95dbc8a`; `LightbulbTests`, `LightbulbViewTests`). On by default. It asks at most once per CursorHold on a new line or after an edit or a diagnostics change. `0b2339a` fixed empty notices: Lua sends `{}` as an empty array, so the bulb never hid.
- **30, sticky scope header** (`1faad2e`; `ScopeTests`, `ScopeHeaderTests`). Off by default.
- **31, indent guides** (`d8be4a8`; `IndentGuideTests`, `IndentGuideViewTests`). Off by default. The same commit holds the animation clock still in the window-animation tests, after one failed under load when the slide moved between two reads.
- **32, colour previews** (`f207e80`; `ColorPreviewTests`, `ColorPreviewViewTests`). ⌘-click opens the colour panel, and a whole pick is one undo step.
- **28, native status bar** (`87f2936`; `StatusBarTests`, `NativeStatusBarTests`, pinned lualine scenario). It covers lualine's row rather than changing `laststatus` (see decisions). The file strip's menus are now shared as `FileStatusMenus`. The same commit puts colour previews in the off-by-default list, which `f207e80` had missed.

The full suite (354) passed in both modes, three times for the riskier changes. The pinned-plugin suite and strict lint passed.

### 19 December 2026 · batch 3 as the owner decided

- Native window tabs as an option (`9408b57`).
- Shine on copy (`YankTests`, `CopyShineTests`), after Rex's "Play animation on copy", and floats shown whole over the fold column (`FoldFloatTests`). Neither has been seen in the running app.
- Opt-in cursor particles: railgun, torpedo, pixie dust, ripple (`4fa0fd5`; `CursorParticleTests`).
- **Multigrid, stage one** (`dd59b67`): `GridSet` composes ext_multigrid grids into the frame the renderer already draws, behind Settings ▸ Cursor ▸ Windows (off by default) or `PICOVIM_MULTIGRID=1`. Capturing 0.13's events first showed floats and the completion menus arrive with their screen position, and that the message area is a full-height grid placed by `msg_set_pos` whose separator line the UI draws. `MultigridTests` run one session both ways and require every cell, colour and the cursor to match through text, splits, bordered and `winblend` floats, scrolled messages, both completion menus and help; the first run differed only in the message separator, and a blended float differed in colour until Neovim's blend rule was ported. Mouse input goes to the grid under the pointer. With `PICOVIM_TEST_MULTIGRID=1` the whole suite (323) and every pinned plugin scenario pass; two tests that asserted multigrid off now accept it in that mode.
- **Float shadows** on top of it (`d26ca80`; `FloatShadowTests` compare pixels with shadows on and off).
- **Window animations** (`26f41af`): `WindowMotion` eases each split that stays from its old box to its new one (180 ms, ease out), starting mid-flight from where it is; floats, the message area, tab switches and view resizes don't animate. The view clears moving windows' final places, draws their final content at the current box and puts floats back on top. `e8652f6` made it work in points on screen through the file strip offsets, with each strip riding on its window; only a change of splits in the grid starts a slide, so strips folding for a pop-up don't. `WindowMotionTests` cover the model; `WindowMotionViewTests` split a real multigrid Neovim and check the old window starts near its old box, settles, and ends identical to an unanimated draw, and that a strip sits on its window mid-slide and a strip appearing starts none. Full suite 328 in both modes (multigrid twice). Fold triangles and breadcrumbs ride too since `cf62b90`: the fold column takes its place from the grid before the observer reports, and breadcrumbs sit inside the strip.
- **Scrollbars from the grids** (`a3db6e0`): under multigrid, each split's bar takes its place and lines from `win_viewport` and `win_viewport_margins` (`botline` is the line past the window, as the first test run showed), appears for a new split before the observer reports, keeps the observer's marks, and rides window animations. `MultigridTests.layersCarryEachWindowsViewport` checks against `line('w0')`, `line('w$')` and a winbar; a view test follows a bar through a split's slide. Full suite 330 in both modes; pinned plugins pass with multigrid.

The full suite passed in both modes; strict lint passed. **Not yet seen in the app:** all of batch 3. Multigrid is the one to look at most carefully, with the owner's own plugins: pickers, which-key, file strips, folds and the scrollbars all read grid-1 geometry, and the tests say they still agree, but nobody has looked.

- **Blur behind see-through floats** (`bfdda7a`): the grid set keeps the cells beneath each float with `winblend`/`pumblend` and the float's own cells; the view draws the beneath blurred (Core Image, offscreen at the display scale), the float's backgrounds as a tint at its blend and its text crisp, then floats stacked above. `FloatBlurTests` measure the loss of sharpness in a blank float row, crisp own text and an unchanged outside; a rendered image was checked by eye too. Full suite 331 in both modes and the pinned plugins with multigrid. Two timing tests (a 5 s budget and a first-frame wait) failed once each with the Mac at a load average of 24 and passed on rerun.

The multigrid plan from batch 3 is complete. What it most needs now is someone using it with a real config.

### 19 December 2026 · features from other Neovim apps, batch 2

The owner asked to start batch 2 straight after batch 1. One commit each, with tests:

- Per-window profiles, `--profile` and File ▸ New Window With Profile (`90e27b3`; `ProfileTests`, including a real Neovim loading a profile's `init.lua`).
- Opt-in ligatures pinned to grid columns (`a5b94d5`; `LigatureTests`, which shape with an installed ligature font when there is one: Iosevka NF on the owner's Mac).
- HTML preview in the Markdown panel, page scripts off (`ebe9eeb`; `HTMLPreviewTests` load a page in WebKit and check the navigation rules).
- Attaching to a running Neovim, `--server` and File ▸ Connect to Neovim (`fba8542`). The RPC layer now takes a socket in place of a child process. `ConnectTests` start a headless `nvim --listen` over a socket and TCP, detach, reattach and quit it; `RunningServerTests` cover the menu's discovery. Writing the tests found that the `picovim` launcher's forwarded `--cwd` was refused with `--server`; fixed before the commit.
- Smooth scrolling from `grid_scroll` (`78a18b7`; `ScrollAnimationTests`, and `SmoothScrollTests` with a real Neovim's `<C-e>`).

The full suite passed (317 tests, without pinned plugins); strict lint passed. **Not yet seen in the app:** any of the five. Choosing the Neovim binary already existed, so batch 2 is complete. Smooth scrolling and ligatures are off by default; read the frame-time overlay with both on before considering defaults.

### 19 December 2026 · features from other Neovim apps, batch 1

The owner asked for PicoVim to cover what other Mac Neovim apps offer, on top of its native plugin panels. Their own pages were compared with this source ([design research](decisions.md#design-research)); three batches resulted, and the owner chose to start with the first. One commit each, each with tests:

- Box-drawing, block and Powerline characters drawn as shapes filling their cells (`fb24998`; `BoxGlyphsTests`, and a `RendererTests` case at `'linespace'` 8 that fails without the change).
- The pointer hidden while typing, per `'mousehide'` (`b91be8a`; parsing and a live option test).
- macOS light and dark passed to Neovim: `g:picovim_appearance`, `User PicoVimAppearance`, and `'background'` by Neovim's own terminal rule (`afbacfa`; `AppearanceTests`).
- Shift-drop inserts quoted paths (`ae314e6`; `DroppedPathsTests`).
- ⌘-click on URLs and `file:line:col` (`4e4cc2d`; `LinkTests`, including a terminal kept and a `<D-LeftMouse>` mapping winning).
- `picovim://` links and two Services (`84d7c39`; `OpenURLTests`).
- View ▸ Show Frame Times (`6ead5ae`; `FrameTimesTests`).

The full suite passed (301 tests, without pinned plugins); strict lint passed. **Not yet seen in the app:** any of the seven. Look at them with the owner away from the Mac: box drawing in a real config (borders, tree guides, a Powerline statusline), switching macOS appearance, ⌘-click in a terminal and in grep output, `open 'picovim://open?url=file:///…&line=3'`, both Services (macOS may need the app launched once from a fixed location before listing them), and the overlay while scrolling a long file.

### 19 December 2026 · Apple silicon MacBook · looking at what was unseen

- **Seen in the app** with a disposable profile and test servers (`Tests/Fixtures/lsp-peer.py`, `dap-peer.py`):
  - Quick Info with the app in front: the hover text and the signature, closed by Escape.
  - Items 21–23: a swap-file sheet with six buttons (Open Read-Only gave `[RO]`), a `:function` block typed line by line, and noice standing in when loaded.
  - The native Snacks and Telescope pickers, Trouble's section in Problems (Return jumped), Amend in Source Control, and making a call-stack frame current.
  - Language-server folds, Option-click on a fold, which-key with 90 mappings in a light theme and in Visual mode, and a Latin-1 file's encoding in a wide strip.
- **Fixed from looking**, one commit each:
  - Long messages were cut in their bubble; refused notification banners now bounce the Dock (`4ffeae9`).
  - Telescope's and Snacks' own windows showed around the native picker; the pinned `nativePicker` scenario now checks they are hidden (`42f7777`).
  - Panels opened over the debug toolbar's buttons (`d154902`).
  - Source Control's counter cut off its hint (`a9399fc`).
  - which-key lists taller than the window were cut silently; the header now counts what is left out (`f7a7b88`).
  - Option-click on a fold acted only on folds containing the line, as `zC`/`zO` do; it now reaches every fold inside, tested in `FoldTests` (`8a690ac`).
- **Still unseen:** choosing Reopen with Encoding from the strip's menu (the check lost the screen; `FileStatusTests` covers reopening), the background banner from a signed build, and everything that needs the owner's real configuration in [manual checks](manual-checks.md).

### 17 December 2026 · Apple silicon MacBook

- **Setup.** `brew install msgpack pkgconf python`; Neovim 0.13.0, ripgrep, fd and fzf were present. `swift build`, the probe (71.7 ms launch to first flush, 1.53 ms key to flush), the ten-scene demo, `Scripts/bundle-macos && Scripts/verify-bundle` and its native smoke run all passed.
- **Fixed before building.** Swift 6.3 rejected a non-Sendable capture in the palette (`ea14a25`). The stalled-handshake test's 0.5 s limit failed under the parallel suite and now allows 2 s (`d09577f`). `picovim_picker` notices were never routed, so the Telescope panel could not open (`81205b4`). `exercise(_:)` is split into per-scenario helpers: recompiling `PinnedPluginTests.swift` fell from 4.3 GB and 32 s to 1.2 GB and 5 s (`6e95427`).
- **Built, one commit each:** spelling panel, moved to ⌘; because ⌘: arrives as `<S-D-;>` (`1cff35a`); Snacks pickers in the picker panel, fzf-lua judged infeasible (`a1201ab`); Harpoon panel ⌥⌘P (`9962bb3`); Trouble modes in Problems (`b74a5bf`); commit composer, amend and history in Source Control (`1d36f76`); debug Variables and Call Stack ⇧⌘Y with a Python DAP test peer (`9336fd2`); Quick Info ⌃⌘I (`37dbf77`); Language Servers ⌃⌘L (`a9405cb`); renames edited in a field over the word (`18371f2`, part of item 24); fixes from looking at the panels (`2cf3035`). Item 27 was researched and proved feasible, not built (see that commit). Harpoon is pinned in `plugins.lock` (71 entries).
- **Checks.** The last full suite passed with pinned plugins (54 scenarios), and the pinned scenarios passed composed. Strict lint passed. Each new test was made to fail once by breaking its fixture or expectation.
- **Soak.** [Apple silicon soak](performance.md#apple-silicon-soak-17-december-2026): over 60 minutes with the heavy profile the app held at about 160 MiB (+1.4 MiB/hour). Neovim grew by 73 MiB/hour, against 24 with the bare profile. Undo history explains part of that; the rest is not yet attributed.
- **Looked at in the app** with a disposable profile, driven in the background: Language Servers, Source Control (Changes, History, showing a commit), debug Variables and Call Stack, Harpoon, Spelling and the rename field. Four faults were found and fixed (`2cf3035`): the rename field sat on the command line, a deprecation warning from `vim.lsp.get_log_path()`, a truncated Source Control hint, and misaligned debug values.
- **Items 21–23, after the owner relaxed the protocol rule** ("stand aside for noice"): a native command line, messages and prompt dialogs behind three switches that start off (stored in `NativeSurfacesOn`, since stored lists otherwise name surfaces switched off). PicoVim switches `ext_cmdline`/`ext_messages` off while noice or ui2 is loaded, watching with a 500 ms timer for one that loads late. Live tests in `ExternalUITests` and `PromptChoiceTests`. Seen in the app with the three switches set on for that run only (the key was deleted afterwards): the field, the bubble, the output panel, a sheet answering No (2) and Cancel (3), and a search with live highlighting. Seeing it found two faults, both fixed before the commit: old messages piled into later output, and the confirm question also opened the output panel. A loaded full run also found the `dapinspect` scenario reading nvim-dap before its scopes arrived (`6fe1663`).
- **Item 25, placed by the owner in each split's file strip:** encoding, line endings, indent and language at the strip's right end, each a menu (`FileStatusTests`, `FileStatusLabelTests`). Seen in the app with two splits: line endings, tabs, and Other… through the native `vim.ui.select` list.
- **Item 26, folding gutter:** triangles beside each fold start in every window, clicked to open or close (`FoldTests`, a `RendererTests` case). Seen in the app with Tree-sitter folds: a first look found the triangles sized from the narrow cell and Neovim's level digits showing beside them; both fixed before the commit.
- **Item 27, which-key panel:** which-key's list in a native panel at the bottom of the window, its float opened hidden, clicks typing an entry's keys (the pinned `whichkey` scenario, both UI modes). Seen in the app: a group opened by click, Backspace, Escape and a mapping run by click. The first look found a blank panel over the status line; both fixed before the commit.
- **Not seen on screen.** Quick Info: its transient popover closes at once while the app is in the background, so it needs a foreground look. Also unseen: the Snacks picker, the Trouble section, Amend, and choosing a debug frame. When Harpoon's data directory is missing, Harpoon itself fails and the panel shows only a generic message; showing Harpoon's own error would help.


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

**Fourth pass (configuration polish, 15 December 2026).** The owner asked for six items matched to their own setup: a see-through background with their theme colour, their Ghostty font and weight, 4 pt padding, file titles under pop-ups, the login `PATH` in their `<C-\>` terminal from Finder, and Option as Meta.

- Delivered beyond the third pass: Ghostty's appearance adopted once on a first launch with no saved appearance; the fallback background applied through the whole palette (reverse video, strips, title bar); a cleared `Normal` detected through `nvim_get_hl`, because Neovim reports black to the UI when `Normal` has no background; left, right or both Option keys as Meta, imported from `macos-option-as-alt`; tab strips painted in the editor's translucent colour.
- Checks: debug `swift test -Xswiftc -warnings-as-errors` 166/166 (plugin suite skipped), `swift format lint --strict` clean, `Scripts/verify-bundle` passed, `git diff --check` clean.
- On hardware, a Finder-style launch (`open -n` from an empty environment, disposable XDG directories): the first launch wrote Ghostty's font family, Medium weight, 14 pt, 90% opacity, 4 pt padding and the theme's `#2e3440` into PicoVim's settings. `NSFontManager` resolves that family at weight 6 to the Medium face. With `Normal` cleared like transparent.nvim, the editor and title bar captured as the theme colour at 90% over the blur (63,70,81), where before the fix they captured as near-black (5,5,5). The owner's `<C-\>` mapping, copied into a disposable configuration and triggered by Neovim, opened `:terminal`; the shell inside and Neovim's own `PATH` both carried the login shell's entries, `exepath('node')` found the version manager's node, `SHELL` was the login shell and no terminal `TERM` leaked. The disposable instances quit by themselves.
- Seen during the check: the owner was using a PicoVim window at the same time, and the saved font changed to another Nerd Font while the Settings font menu was open. Treat that as the owner's choice. Physical Control-Backslash is covered by a unit test, not by a hardware key press. The motion items from the third pass still need a person watching.

**Fifth pass (plugin queue, 15 December 2026).** Ranked everyday plugins by dotfyle usage, the owner's configuration and the GUI surfaces they stress, and wrote the order and the definition of done into the [plugin queue](plugins.md). Finished item 1: nvim-lspconfig, mason.nvim and mason-lspconfig are pinned with Neovim 0.10 legacy revisions, have two new pinned interactions and an offline diagnostics rendering test. Results on 0.12.4: 15/15 pinned interactions in native and composed modes, 4/4 plugin surface tests, no PicoVim defect. Details are in the queue's log.

**Sixth pass (plugin queue item 2, 16 December 2026).** LuaSnip, friendly-snippets and cmp_luasnip are pinned with a snippet interaction, and a native test covers Tab, Shift-Tab, Ctrl-Tab and Option-Tab routing. Results on 0.12.4: 16/16 pinned interactions in native and composed modes, full suite 168/168, lint clean. No PicoVim defect. Details are in the [plugin queue](plugins.md) log.

**Seventh pass (plugin queue item 3, 16 December 2026).** nvim-autopairs is pinned with an interaction covering pairs, Return, Backspace, fast wrap and nvim-cmp's confirm. Results on 0.12.4: 17/17 pinned interactions in native mode (three runs) and composed mode, no PicoVim defect. Fast wrap and cmp's confirmation run on timers and scheduled steps, so pinned tests must wait for the visible result before the next key. Details are in the [plugin queue](plugins.md) log.

**Eighth pass (plugin queue item 4, 16 December 2026).** Comment.nvim is pinned with an interaction covering its line, Visual, count, motion, block and `gco` comments, dot-repeat and undo, and that it owns `gcc` over Neovim's built-in mapping. Results on 0.12.4: 18/18 pinned interactions in native mode (three runs) and composed mode, no PicoVim defect. Details are in the [plugin queue](plugins.md) log.

**Ninth pass (plugin queue item 5, 16 December 2026).** indent-blankline is pinned with an interaction that checks guides cell by cell with spaces, tabs and horizontal scrolling, and times paging through 3,000 nested lines (about 68 ms a page until guides appear, almost all the plugin's own scheduling). Results on 0.12.4: 19/19 pinned interactions in native mode (three runs) and composed mode, no PicoVim defect. Details are in the [plugin queue](plugins.md) log.

**Tenth pass (plugin queue items 6 to 16, 16 December 2026).** The owner asked to finish compatibility testing for the common plugins, then build native UI. 20 more pinned interactions cover colour schemes and transparent.nvim, conform, trouble, todo-comments, nvim-notify, noice, fidget, fugitive, diffview, dap and dap-ui, flash, toggleterm, fzf-lua, lazygit (where installed), zen-mode, twilight, undotree and vim-markdown. transparent.nvim exposed a PicoVim defect: the fallback background lost to the black Neovim reports, so reverse video stayed black; fixed with a unit test. Results on 0.12.4: 39/39 pinned interactions in native mode three times and composed once, full suite 168/168, lint clean. Details are in the [plugin queue](plugins.md) log.

**Eleventh pass (native Packages panel, 16 December 2026).** The owner made native plugin UI product work rather than an experiment; [native UI](native-ui.md) records the rules and order, and AGENTS.md, the roadmap and decisions follow. The first surface, [Packages](product.md#packages) (⇧⌘X, View menu and palette), lists lazy.nvim and `vim.pack` plugins and mason tools and runs the managers' own actions. Tests: stubbed snapshot and actions, the list model, and a pinned scenario with real lazy.nvim and an offline mason registry that installs, runs and removes a tool. Checked on the MacBook with a scratch profile: listing, search, install from the keyboard with a spinner, Check in the background, Open :Lazy, a failed lazy.nvim task shown as Error with its message, and Escape. Hardware found two defects, both fixed: refreshes replaced controls under the pointer, and a failed task still read Working. Results on 0.12.4: full suite 174/174, 40/40 pinned in native and composed modes, lint clean.

**Twelfth pass (native UI, key repeat and performance, 16 December 2026).** The owner asked for the notifications panel and native UI in two buckets (core Neovim operations and popular plugins), every surface optional, press-and-hold repeat, and benchmarks on this 8 GB Intel MacBook. Delivered as local commits `14b880a` to `04babfe`:

- [Notifications and progress](product.md#notifications-and-progress), [Problems](product.md#problems), the [find bar](product.md#find-bar), [Go to File and Find in Files](product.md#go-to-file-and-find-in-files), [Source Control and the debug toolbar](product.md#source-control-and-debugging). Settings ▸ Native UI switches each off, which releases its keys to Neovim, and a ⌘ key mapped in Neovim always goes there. [Native UI](native-ui.md) has both buckets and the rules.
- Held keys repeat, through `ApplePressAndHoldEnabled` in the app's argument domain, so nothing is written to the owner's defaults. The Keys setting brings the accent menu back.
- Launch: Neovim starts as the window appears, the login shell is read from the top of `main`, and Settings can leave out `.zshrc`. `PICOVIM_TRACE_LAUNCH=1` prints stage times. `Scripts/measure-macos` and `picovim-probe --search` are new, and the results are in [performance](performance.md#physical-mac-sample--16-december-2026).
- Checks: full suite 210/210 with warnings as errors (one debug timing test was loosened after it failed under parallel load; the release probe is the benchmark), 40/40 pinned plugin interactions in native and composed modes, strict lint and `git diff --check` clean. Builds ran at `-j 2` under a memory watchdog; the peak test-tree footprint was about 130 MB.
- Seen on the Mac with a scratch profile: toasts, progress and history; Problems with Return to jump; the find bar's "1 of 2", Replace All and a single `u` undoing it; Go to File over this repository (`.gitignore` respected, `fbar` opening FindBar.swift); Find in Files with an include glob; Source Control staging with Space and a staged file's HEAD diff; the debug toolbar appearing, stepping and hiding with a stand-in nvim-dap session.
- Not verified: holding a physical key (synthetic events bypass press-and-hold, so hold `j` once by hand); a physical ⌘F with the owner's own `<D-f>` mapping (the unit tests pass, but input to an off-Space window was not delivered); Find in Files' Replace All, Commit and the gitsigns hunk buttons by hand (core tests cover them); a real nvim-dap adapter; visible input-to-pixel latency.

**Thirteenth pass (language server surfaces and a plugin-heavy benchmark, 16 December 2026).** The owner asked to build the remaining candidates, keep the two buckets and update documentation while building. All of it is bucket 1, built on Neovim's own LSP client and lists.

- [Go to Symbol](product.md#language-server) (⇧⌘O in the file, ⌘T across the project), [Code Actions and Rename](product.md#language-server) (⌘., ⌥⌘R) and native menus and fields for `vim.ui.select` and `vim.ui.input`, each with its own switch in Settings ▸ Native UI. Code actions and rename call Neovim's own `vim.lsp.buf` functions; only Neovim's own `vim.ui` functions are replaced.
- Problems has a third section, **Location List**, for the window being edited, with `:ll` jumps and **Open :lopen**.
- `picovim-probe --heavy` and `Scripts/measure-macos --plugins` time a profile of 21 pinned plugins against a bare one. The plugins add about 0.3 ms to a cursor move and 1.6 ms to a typed key. Startup goes from 111 to 503 ms, which headless Neovim with the same `init.lua` also takes. See [performance](performance.md#physical-mac-sample--16-december-2026).
- Checks: full suite 216/216 with warnings as errors, 40/40 pinned plugin interactions in native and composed modes, strict lint and `git diff --check`. `LanguageServerTests` uses a stand-in language server written in Lua inside Neovim, so it needs nothing installed.
- Seen on the Mac with a scratch profile and the Command Line Tools' clangd on a small C file: the outline with nesting and kinds, filtering and Return jumping to `square`; clangd's "Cannot rename symbol" and Neovim's "No code actions available" as notices; Rename's field below the cursor, with all three uses renamed; a 40-item `vim.ui.select` filtered and chosen, with Neovim's callback getting `item 37/37`.
- Not verified: choosing from the short code-action menu by hand. The background automation closes native menus as soon as they open, which confirmed that a dismissed menu answers nil and leaves nothing pending. After that forced close a Visual selection appeared, shaped like a mouse drag; PicoVim sends no keys or mouse events of its own, but watch for it once by hand.

**Fourteenth pass (references, sidebar, breadcrumbs, scrollbar and sessions, 16 December 2026).** The owner asked for items 1 to 5 of [Next, in order](native-ui.md#next-in-order), built thoroughly with atomic commits. The work paused once so the owner could use the Mac's memory and resumed from notes. Every surface has a switch in Settings ▸ Native UI, its menu key goes to the user's mapping when off, and it stands aside for the plugins that do the same job. Commits `b30b5e4` to `596bb2e`, all local.

- [Find References and Call Hierarchy](product.md#language-server) (⇧⌘R, ⌃⌘H): each client is asked in its own position encoding, lines are read from buffers or disk, and call items stay in Neovim so servers get their own back. A server without one direction says so.
- [Sidebar](product.md#sidebar) (⌘B): the grid gives up columns; Files with Git marks, the current file and safe file operations (refused under unsaved buffers; buffers follow a move); Outline following the cursor.
- [Breadcrumbs](product.md#sidebar) at the right of the current window's file strip, from the same symbol read; a window with its own `winbar` has no strip.
- [Scrollbar](product.md#scrollbar) per window with Git, search and diagnostic lanes binned in Neovim; dragging scrolls through `winrestview`. Draws nothing beside satellite.nvim, nvim-scrollbar or nvim-scrollview.
- [Reopening a folder](product.md#reopening-a-folder): sessions saved on `VimLeavePre` with fixed options into Application Support, reopened only on a folder launch into an untouched start, after `VimEnter`. Session plugins take over.
- Checks: full suite 232 tests with warnings as errors (231 passed in the full run; `ShellEnvironmentTests.aNonInteractiveCaptureSkipsDashI` timed out once at load average 19 and passed twice alone; it is unchanged by this pass), pinned plugins in native and composed modes (peaks 56 and 64 MB), strict lint and `git diff --check`. New suites: `SidebarTests`, `ScrollbarTests`, `SessionTests`; new cases in `LanguageServerTests`, `TabStripTests` and `MenuKeysTests`.
- Seen on the Mac with a scratch profile and clangd: references with each use highlighted and Return landing on the right column; the call hierarchy's callers two levels deep, Return to a call site, and clangd's missing callees reported plainly (this found and fixed a direction switch that showed an empty tree); the sidebar opening with Neovim going from 168 to 140 columns, Git colours on a modified folder and an untracked file, and the Outline nesting a struct's fields and following the cursor.
- Not verified on screen: the sidebar's Git letters after the column-width fix, breadcrumbs, the scrollbar and session reopening. Mid-check the owner was using the machine and PicoVim's screen-control permission was withdrawn, so these are in [manual checks](manual-checks.md) with what to look for. The release probe was not rebuilt; nothing in it changed.
- Afterwards, at the owner's request: tabs and file tabs reorder by dragging, with neighbours sliding aside, the dragged tab lifted, and the new order held until Neovim agrees. `WorkspaceTests` and `TabStripTests` cover it; not yet seen on screen (see [manual checks](manual-checks.md)).
- Memory: the 8 GB machine swapped to 5 GB with the bundled app and clangd running. Check `memory_pressure` before builds, build with `-j 2`, run pinned plugins with `-j 1` under the watchdog, start the app only for a check and stop it right after.

**Fifteenth pass (drops, Markdown preview, blame, tab dragging, 16 December 2026, evening).** The owner asked for four more surfaces, items 6 to 9 of [Next, in order](native-ui.md#next-in-order), after asking what was still lacking. Each has a switch in Settings ▸ Native UI. Commits `a953a68` to `84a51e0`, local.

- [Dropping](product.md#opening-files): files open in the split under the pointer (Option: a new split), folders in a new window that reopens their session.
- [Markdown preview](product.md#markdown-preview) (⇧⌘V): a right-hand panel rendered with TextKit from a small block parser, following the editor's first visible line; no web view, no remote images.
- [Line blame](product.md#line-blame) in the title bar from a cached whole-file `git blame`, the commit in a popover; nothing for unsaved buffers or beside gitsigns' line blame.
- Tab dragging finished: a file tab carried to another split shows there, to the workspace bar opens a new workspace; a drag resting at the edge of an overflowing strip scrolls it.
- Checks: full suite 247/247 with warnings as errors (peak 137 MB), pinned plugins in native and composed modes (peaks 65 MB), strict lint and `git diff --check`. New suites `MarkdownTests`, `MarkdownPreviewTests`, `BlameTests`; new cases in `WorkspaceTests`, `TabStripTests` and `MenuKeysTests`. Tests found and fixed: strings compared as one msgpack case, relative links resolving one folder up, an unsized preview text view, and parsed hard breaks.
- Not seen on screen (no screen control this session): all four. Each has a [manual check](manual-checks.md). SwiftPM's planning step hung once after a test run was stopped mid-way; a plain rebuild cleared it.

## Faster start and Settings search · 22 December 2026

The owner reported slow launches and a slow Settings window, and asked for search. Neovim no longer waits for the login shell after the first launch, Settings no longer opens every font, and a search field covers all pages. Evidence is in [performance](performance.md) and [testing](testing.md). Not yet timed or seen in the running app.

The owner chose the "p" with a block cursor as the app icon and asked for colour sets with light and dark versions to choose in Settings. Eight are built (`AppIcon`, `IconPicker`); the Dock change has not been seen in the running app.

## Plugin screens timed, black text fixed · 27 December 2026

- Every native plugin screen now has a timing ([performance](performance.md#every-plugins-screen--27-december-2026)); moving in folder lists and pickers is several times cheaper. Launch did not change.
- Native text that ignored the colour scheme is fixed, and Telescope's preview shows in small windows. Any new `NSTextView` or attributed string needs an explicit label colour: AppKit's default is fixed black.
- Newly tested: a failed Mason install, lazy.nvim's Clean, which-key's scroll keys, CodeCompanion and CopilotChat.
- Checks: 436 tests with and without separate windows, 74 pinned-plugin scenarios with native UI, strict lint. Nothing was tried in a focused window. The memory soak was not repeated.
- Next: the owner's [manual checks](manual-checks.md). Snacks' picker followed on 30 December, below.

## Diffs in place, discarding, debugger lists · 27 December 2026

- Source Control shows each diff under its file or commit, discards through the Trash and lists commits not pushed ([product](product.md#source-control-and-debugging)). The debugger panel gained Watches, Breakpoints and Console. Reasons are in [decisions](decisions.md).
- Checks: 444 tests with and without separate windows, 74 pinned-plugin scenarios with native UI, strict lint; pictures of every list in a dark and a light scheme.
- The debugger panel was driven off-screen with the owner's configuration, which now has nvim-dap, against a real Python program (debugpy): variables, changing one (the program's result followed), a refused value, watches, a conditional breakpoint, the call stack and the console. C, C++, Rust and Swift use Xcode's `lldb-dap`, not tried: macOS developer mode is off, and turning it on needs the owner's password.
- Not seen: the question before discarding, and anything in a focused window.
- Same day, at the owner's request: staging, unstaging and discarding single changes or lines, files by importance, and changing a variable's value. 449 tests both ways and the 74 plugin scenarios pass. Not tried with a mouse.
- Left then: commits still to pull, [added on 30 December](#commits-still-to-pull--30-december-2026).

## Snacks' picker · 30 December 2026

- Opening it cost Neovim about 1,160 million instructions, now about 290 ([figures](performance.md#every-plugins-screen--27-december-2026)). PicoVim's rows looked up an icon each, then dropped it; `snacks_snapshot` in `Pickers.swift` now formats them without.
- Checks: 74 pinned-plugin scenarios with native and composed UI (the new check fails without the fix), strict lint, both probes. The full suite of 449 tests did not pass in one run: at load 20–30, six tests failed without separate windows and five with, mostly timeouts. Their six suites pass in both modes one test at a time.
- Not checked: a focused window, or Snacks with an icon plugin installed. Not installed or pushed as of this record.
- Next: the owner's [manual checks](manual-checks.md).

## macOS CI · 30 December 2026

The first runs of the [workflow](../.github/workflows/macos.yml) on `main` since the December work (macOS 15, Xcode 16.4, Swift 6.1.2, no ripgrep, Reduce Motion on). `9496063` did not compile there; `39ba85c` did, and tests failed.

- **Product bug, fixed:** without ripgrep, TODO comments got the wrong keyword and severity (`grep`), or none were found (`git grep`, whose `-E` knows no `\b` on macOS). `parseGrep` now finds the match with the pattern itself, and `git grep` uses `-P`.
- **Tests, fixed:** `verify-macos` runs one test at a time, since together they timed out; the smooth-scroll test is skipped with Reduce Motion on.
- **Row layers, a test fault, fixed:** `rowsMatchAWholeRedraw` compared pictures at 2x, but GitHub's Macs have a 1x display, so the rows were drawn at 1x. Forcing 1x here gave the same failure. The test's windows are now always 2x. A failing run uploads both pictures (`PICOVIM_TEST_PICTURES`) with its log.
- **nvim-cmp on the command line, a test race:** cmp closes its menu before it types the choice; the test now waits for the text.
- **Product bug, fixed:** a Neovim that quit just as its window closed could leave the window open with "Socket is not connected". macOS's `send` returns `ENOTCONN` when the other end closes during the call (about one in five of 140,000 forced races); `writeChunk` now takes it as the end, like `EPIPE`. Seen once in `keyboardQuitRacingCloseFinishesWithoutARefusal`, in a full local run.
- **Three more test races, fixed:** diffview was closed while it still loaded the staged file, which it reports as an error; the callout test took a report from before the sign column was drawn; the Trouble test counted windows before its list had closed (seen locally).
- **Watch: neotest.** Once in a full local run, Neovim took over 5 seconds to quit after the scenario had passed. It passed 25 of 25 alone; the cause is not known.
- Checks here: 449 tests in both modes and 74 plugin scenarios in both UIs, one test at a time.
- **Result:** the fifth run ([`ede91f0`](https://github.com/gongahkia/picovim/actions/runs/52718345964), 14 minutes of a 20-minute limit) passed every stage: debug and release tests, plugin scenarios in both UIs, release workloads and the bundle.
- Next: the owner's [manual checks](manual-checks.md).

## Terminal and Git switches · 30 December 2026

- At the owner's request, Settings ▸ General links or unlinks the `picovim` command in `~/.local/bin` and makes PicoVim Git's editor or restores the previous one ([product](product.md#settings)). `CommandLineSetup` in Core reads the disk each time, so changes made in a terminal show when Settings comes forward.
- Turning the link off while `core.editor` is a bare `picovim --wait` rewrites that to the app's full path, so Git keeps working.
- Checks: 454 tests in both modes, 74 plugin scenarios in both UIs, strict lint, a picture of the General page. Tests use a disposable folder and `GIT_CONFIG_GLOBAL`, never the real ones.
- Pushed and installed as `8dafe5b`; [CI](https://github.com/gongahkia/picovim/actions/runs/52730301502) passed every stage. Not tried by hand.

## Commits still to pull · 30 December 2026

- Source Control ▸ History lists the upstream's commits HEAD lacks under **Not Pulled**, above **Not Pushed** ([product](product.md#source-control-and-debugging)). `Git.incoming` reads them as of the last fetch and the status line gives that fetch's age. PicoVim itself still never uses the network.
- Checks: 455 tests in both modes, 74 plugin scenarios in both UIs, strict lint, pictures of the list with an open diff in a dark and a light scheme.
- Not seen in a focused window. Not committed, installed or pushed as of this record.
- Possible next: a Fetch button, which needs the owner's decision since it would be the first use of the network.

## Left to do · 23 December 2026

Built: to-do items 3 to 41 of the [running to-do](native-ui.md#running-to-do-17-december-2026). Item 12 covers Telescope and Snacks; fzf-lua keeps its results inside the fzf process, so it stays terminal-drawn.

**Next, in order.**

1. **Real use: open, the owner's to do (decided 27 December 2026).** The owner will use PicoVim daily and run the [manual checks](manual-checks.md) when they next take over the repository, possibly in another session. Until then nothing recent counts as tried in a focused window.
2. **Separate windows (multigrid): open, the owner's to try.** It is built and tested; what is missing is their verdict after real use (*Separate windows* in the manual checks). Then decide whether it becomes the default.
3. **With the owner away from the Mac:** the surfaces listed as not looked at in the 22 December record, the 23 December changes and the 30-minute memory soaks.

Releasing (signing, notarizing, a download page, automatic updates) is not a priority; do not start it unasked.

**Each item ends with the same steps:**
- its switch in Settings ▸ Native UI;
- a menu item only while it is on;
- the user's own mappings win;
- a live Neovim test;
- docs in native-ui, product, testing, decisions and manual checks;
- one atomic commit.

**Owner-only.**
- The manual checks.
- A Developer ID and a notarytool keychain profile, so that `Scripts/release-macos --sign … --notarize …` can run.
- The distribution channel.
- A week of real editing before calling V1 ready.

**Next action.** Ask the owner how steps 1 and 2 went and fix what they found. Further publication requires fresh authorization.
