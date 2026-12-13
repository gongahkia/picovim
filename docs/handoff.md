# PicoVim engineering handoff

## Start here

**Use the default branch, `main`. The next task is physical MacBook acceptance of M2B–M5.** The native app exists and runs on hosted macOS. No physical desktop session has been verified. The highest-risk gap is real Command-key delivery after changing tabs or returning from another app.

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

**Physical acceptance remains untested.** On resumption follow [the shared workflow](../AGENTS.md#resuming-work). Replace this paragraph with the date, tested SHA, machine and tool versions, exact checks and outcomes, failed or untested checklist items, repro steps, fixes and relevant commits. Put measurements in [performance](performance.md) and link them here. Finish with the highest-priority next action. Keep private logs and user data out of Git. Publication requires fresh authorization.
