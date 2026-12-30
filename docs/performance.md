# Performance

The target is an 8 GB MacBook. Set budgets from repeated measurements against the same Neovim version, profile, workload, window size and display. Linux measures the embedded client and portable presentation. Hosted Mac measurements cover offscreen drawing and app callbacks. Physical display latency remains open.

## Reproduce the Linux probe

```sh
swift build -c release -j 2
./Scripts/measure-linux
./Scripts/measure-linux --presentation
./Scripts/measure-linux --interaction
```

The optional sampler uses Python 3's standard library and Linux `/proc`. It launches the release binary directly. The 80×24 probe uses an isolated configuration with a single normal-mode mapping, no external plugins and no language servers.

- Run one initial and 20 subsequent fresh processes. The median and nearest-rank p95 use the 20 subsequent runs. Caches are uncontrolled. The initial run does not represent a verified cold boot.
- Start a monotonic clock just before launching Neovim. Record the first complete frame observed by Swift. Immediately send `<F6>` and record its RPC acknowledgement from launch, then measure from sending the key to receiving the matching text in a complete frame. These exclude Swift process startup, profile creation, rendering and display refresh.
- Start a separate idle session. After one second, sample CPU tick deltas for roughly ten seconds. Read resident set size (RSS) and proportional set size (PSS) for the client and its descendants. Summing RSS double-counts shared pages. Zero observed ticks means activity fell below this sample's resolution.
- In another session create a 10,000,000-byte ASCII file with 100,000 lines and wrapping disabled. File generation is outside the timer and leaves the file cache warm. Measure `:edit` to the first matching frame. Send one `<C-e>` at a time and verify the expected top row at every step. Report the first 2,000 and following 18,000 scrolls separately. Allow six seconds at each checkpoint before sampling memory. This measures a bounded serial workload, with no claim about smooth animation or multi-hour stability.
- `--interaction` runs two tabpages with 10, 100 and 1,000 listed buffers, including many duplicate basenames. Alternate 2,000 single inserts and backspaces in an already modified buffer through `WindowSession`. Wait for the matching cell and cursor in each portable `Screen`. Sample the transport's request and invalidation sequence numbers without issuing RPCs. With native tab observation enabled, also measure 100 `gt` switches through delivery of the matching projection and 100 fresh projection builds from one snapshot. Memory checkpoints use fresh profiles and include the reader and current projection. No AppKit drawing or display time is included.

## M1 Linux baseline · 12 December 2026

Omarchy 4.6.1, Core i7-1355U, 12 logical CPUs, 16 GB class machine, Swift 6.4.3 release build, msgpack-c 7.0.2, Neovim 0.12.6. The one-minute load average at the start was 6.97. This was a shared desktop with uncontrolled caches and background work.

| Timing in ms | Initial launch | Subsequent median | Subsequent p95 |
| --- | ---: | ---: | ---: |
| Launch to first observed flush | 9.929 | 10.526 | 12.466 |
| Launch to mapped key acknowledgement | 9.988 | 10.612 | 12.553 |
| Key to matching flush | 0.402 | 0.600 | 0.875 |

Both processes recorded zero CPU ticks during a 10.003 s idle interval at 100 ticks/s. The tree contained the probe and Neovim. Proportional swap usage (`SwapPss`) was zero at all three checkpoints.

| Memory in KiB | Idle RSS | Idle PSS | PSS at 2,000 scrolls | PSS at 20,000 scrolls |
| --- | ---: | ---: | ---: | ---: |
| Swift probe | 23,472 | 19,694 | 19,658 | 20,534 |
| Whole tree | 34,648 | 28,077 | 43,010 | 44,024 |

The warm 10 MB file took 14.125 ms to reach the first matching frame. Median / p95 for a verified one-line scroll were 0.098 / 0.208 ms over the first 2,000 and 0.149 / 0.309 ms over the next 18,000. The probe's anonymous PSS rose from 2,644 to 3,520 KiB across the two checkpoints. One stream reader and one deadline cover each interval. Earlier experiments created new tasks on each frame, adding considerable memory use in the measurement code.

Earlier development runs reached a 40.307 ms median first flush under heavier load. Both processes had pages swapped out during one scroll run. Report swap alongside resident memory and repeat under controlled conditions before setting budgets. These measurements cannot establish GUI overhead, display latency or long-term stability.

## M2 Linux sample · 12 December 2026

Same host, release toolchain and Neovim as M1. Load averages at the start of the two workloads were 15.51 (original probe) and 16.34 (presentation). This desktop was busy. All reported swap PSS values were zero.

**Original probe.** The initial launch took 23.607 ms to first flush and 23.702 ms to input acknowledgement. The first key reached its matching flush in 1.659 ms. For the 20 subsequent runs the corresponding median / p95 values were 21.753 / 29.002, 22.097 / 29.666 and 1.617 / 4.289 ms. Over 10.003 idle seconds the probe and tree each accumulated zero measured CPU ticks. Probe RSS / PSS was 23,724 / 19,618 KiB and tree RSS / PSS was 34,936 / 27,981 KiB.

The warm 10 MB file reached its matching flush in 23.714 ms. Scroll median / p95 was 0.325 / 0.513 ms for the first 2,000 and 0.241 / 0.443 ms for the next 18,000. Between those checkpoints probe PSS grew from 19,888 to 20,776 KiB, anonymous PSS from 2,740 to 3,628 KiB and tree PSS from 43,215 to 44,026 KiB.

A repeat at load 6.61 measured median / p95 first flush of 12.316 / 13.707 ms, input acknowledgement of 12.421 / 13.797 ms and key-to-flush of 0.660 / 0.862 ms. Idle PSS was 19,711 KiB for the client and 28,051 KiB for the tree. The file opened in 19.583 ms. The last 18,000 scrolls took 0.224 / 0.377 ms each. Load and cache state were uncontrolled in both samples.

**Startup comparison.** To reduce the effect of different desktop loads, rebuild the M1 probe and alternate the launch order within 60 pairs after three warmups per binary.

```sh
(
  set -euo pipefail
  baseline=$(mktemp -d)
  trap 'rm -rf "$baseline"' EXIT
  git archive 129eb94 Package.swift Sources Tests | tar -x -C "$baseline"
  swift build --package-path "$baseline" -c release -j 2
  ./Scripts/measure-linux --compare "$baseline/.build/release/picovim-probe"
)
```

| Median in ms | M1, run 1 | M2, run 1 | M1, run 2 | M2, run 2 |
| --- | ---: | ---: | ---: | ---: |
| Launch to first flush | 14.8490 | 15.0481 | 14.6930 | 14.6068 |
| Launch to key acknowledgement | 15.0587 | 15.1579 | 14.8847 | 14.7348 |
| Key to matching flush | 0.8087 | 0.8271 | 0.7834 | 0.8333 |

The direction of the startup difference changed between runs. The median of the within-pair key-to-flush differences was +0.0313 and +0.0705 ms respectively. Track this in controlled runs before attributing a change to the core. The default probe never calls the renderer.

### Portable presentation

Each grid uses a fresh embedded demo in one release probe. Rebuild the 208-entry palette 100 times, then alternate between the requested width and one extra column for 20 resizes. Verify each returned size. Scroll one line at a time for 200 steps and verify the expected top row. Use one stream iterator. The timed preparation constructs a `Screen`, reuses an unchanged palette, visits background, text and decoration runs and consumes cursor data in a checksum. No font shaping or pixel drawing takes place.

| Grid | Palette rebuild | Preparation | Scroll to flush | Resize to flush |
| --- | ---: | ---: | ---: | ---: |
| 80×24 | 0.0473 / 0.0540 | 0.0458 / 0.0561 | 0.4059 / 0.5525 | 1.9793 / 2.2913 |
| 160×50 | 0.0897 / 0.1089 | 0.1316 / 0.1719 | 0.7019 / 1.1462 | 3.6466 / 5.2829 |
| 240×80 | 0.0859 / 0.1004 | 0.2235 / 0.2838 | 0.8354 / 1.2115 | 4.3348 / 5.4222 |
| 320×100 | 0.0915 / 0.0999 | 0.3951 / 0.7537 | 1.3876 / 2.9539 | 5.7268 / 6.8391 |

Times are median / nearest-rank p95 in ms. Scroll and resize include the editor, RPC, ordered reduction and waiting for the matching complete frame. Preparation starts after that match. The palette measurement is a separate full rebuild. These numbers do not measure input-to-display latency.

| Grid | Probe PSS, KiB | Probe anonymous PSS, KiB | Whole tree PSS, KiB |
| --- | ---: | ---: | ---: |
| 80×24 | 19,720 → 19,732 | 2,520 → 2,532 | 29,633 → 29,657 |
| 160×50 | 20,416 → 20,422 | 3,220 → 3,228 | 30,533 → 30,555 |
| 240×80 | 21,402 → 21,406 | 4,208 → 4,212 | 31,777 → 31,793 |
| 320×100 | 22,528 → 22,528 | 5,336 → 5,336 | 33,375 → 33,387 |

Each arrow compares 10 and 200 scrolls after the same 250 ms pause. These short intervals include the sampler's own bookkeeping. They cannot predict multi-hour retention.

In a second run at load 6.93, preparation medians in the same size order were 0.0332, 0.0830, 0.1736 and 0.2842 ms. The corresponding anonymous probe PSS changes were +4, 0, 0 and +128 KiB. Each grid produced the same checksum as in the first run.

### Stabilization check · 13 December 2026

Two runs of the stabilized Linux release used the same i7-1355U, Swift 6.4.3, msgpack-c 7.0.2 and Neovim 0.12.6. Each had one initial launch and 20 subsequent launches. Timings below are median / p95 in ms, except for the single file open in each run.

| One-minute load | First flush | Input acknowledgement | Key to flush | 10 MB file | Last 18,000 scrolls |
| --- | ---: | ---: | ---: | ---: | ---: |
| 11.69 | 22.349 / 44.064 | 22.534 / 44.466 | 1.649 / 8.749 | 52.773 | 0.461 / 1.522 |
| 12.00 | 12.751 / 15.352 | 12.841 / 15.449 | 0.695 / 0.947 | 35.822 | 0.347 / 0.751 |

The first run ended with 12,952 KiB of tree `SwapPss`, making its resident figures unreliable for retention analysis. The repeat had no observed swap. Idle probe and tree PSS were 19,551 and 27,729 KiB, with zero measured CPU ticks in 10.003 seconds. Tree PSS rose from 43,180 to 43,937 KiB between the 2,000 and 20,000 checkpoints.

Both presentation runs (loads 11.77 and 11.09) matched all four previous checksums. At 80×24 through 320×100 the second run's preparation medians were 0.0470, 0.1183, 0.2394 and 0.3875 ms. Resize to flush was the longest repeated grid operation at every size. At 320×100 it took 5.6608 ms, compared with 1.2343 ms for scroll to flush and 0.0887 ms to rebuild the palette. Flush intervals include Neovim, RPC and reduction. They cannot isolate a drawing bottleneck. Shared host load and cache variability preclude a speedup or regression claim.

## Interaction measurements · 13 December 2026

On the same Linux host, Swift 6.4.3 release and Neovim 0.12.6, fresh label construction for 1,000 buffers took 3.53 ms median in one run. It originally ran on the main actor. The observer now prepares the projection off that actor and reuses the previous labels and indexes when every buffer is unchanged. A new snapshot still comes from Neovim on each structural invalidation.

Four pairs of `picovim-probe --interaction` runs alternated the order of the original (`745ccee`) and revised binaries. The table gives the median of the four run medians for keyboard `gt` to updated projection, in ms. Caches and desktop load were uncontrolled.

| Listed buffers | Original | Revised |
| ---: | ---: | ---: |
| 10 | 0.694 | 0.681 |
| 100 | 2.274 | 1.680 |
| 1,000 | 16.241 | 10.446 |

At 1,000 buffers the individual medians ranged from 12.41–18.15 ms before and 8.56–12.83 ms after. The full editor query, serialization and decoding still scale with the collection. These timings end before AppKit layout and drawing.

### Layout-only updates

Hosted release runs [49057504816](https://github.com/gongahkia/picovim/actions/runs/49057504816), [49057986008](https://github.com/gongahkia/picovim/actions/runs/49057986008) and [49059117151](https://github.com/gongahkia/picovim/actions/runs/49059117151) each took 41.0–41.5 ms median to switch between two workspaces with 1,000 buffers. An isolated lookup counter confirmed that changing focus enumerated the metadata of hidden buffers. The [observer](architecture.md#workspaces) now distinguishes file changes from navigation and checks for skipped metadata updates before reusing the list.

Four further alternating Linux pairs compared `5a2266d` and `38baef4` with the same release workload. Each run sent 2,000 alternating edits per configuration and 100 `gt` switches per observed collection. The table gives the median of the four switch medians in milliseconds, ending when the updated projection reached the window session.

| Listed buffers | Previous | Layout-only |
| ---: | ---: | ---: |
| 10 | 2.449 | 2.268 |
| 100 | 5.771 | 2.855 |
| 1,000 | 33.111 | 5.708 |

The host was heavily loaded (one-minute load 30.56–38.69 on 12 logical CPUs). At 1,000 buffers the four previous medians ranged from 28.10–45.00 ms, the revised ones from 3.61–11.07 ms. Both paths used 200 requests per 100 switches. A metadata change still needs a full read. Do not compare absolute durations across differently loaded runs.

### Integrated Linux sample

Swift 6.4.3 release, Neovim 0.12.6, the same Linux host, initial loads 4.55–4.76. Over 20 subsequent launches, first flush took 12.194 / 14.185 ms median / p95, input acknowledgement from launch 12.312 / 14.373 ms and mapped key to matching flush 0.729 / 0.979 ms. In a separate 60-pair `--compare` against the rebuilt M2B archive, median paired deltas were +0.0009, +0.0832 and +0.0219 ms respectively. This does not establish a meaningful startup change.

Over 10.003 idle seconds both processes accumulated zero observed CPU ticks at 100 Hz. Probe PSS was 19,790 KiB, tree PSS 28,044 KiB. The 10 MB file reached its matching flush in 15.777 ms. Scroll median / p95 was 0.167 / 0.264 ms for the first 2,000 lines and 0.138 / 0.276 ms for the next 18,000. Probe PSS rose from 20,008 to 20,886 KiB and tree PSS from 43,534 to 44,535 KiB. All samples reported zero swap PSS.

| Grid | Palette median, ms | Prepare median, ms | Scroll to flush median, ms | Resize to flush median, ms | Probe PSS change, frames 10–200 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 80×24 | 0.0360 | 0.0372 | 0.2754 | 1.4165 | +12 KiB |
| 160×50 | 0.0652 | 0.0932 | 0.3657 | 2.3080 | 0 KiB |
| 240×80 | 0.0366 | 0.2005 | 0.6004 | 2.8462 | +8 KiB |
| 320×100 | 0.0652 | 0.2850 | 0.7557 | 4.5670 | +8 KiB |

All four preparation checksums matched the M2B probe. The interaction sample sent 12,000 alternating inserts and backspaces in already modified buffers across six configurations. Each used exactly one request per edit and zero workspace invalidations. Each observed collection then switched tabpages 100 times using 200 requests. Times below are median / p95 in ms and end at the portable screen or projection. Fresh projection construction deliberately skips reuse.

| Listed | Key to screen, composed | Key to screen, observed | Switch to projection | Fresh projection | Observed tree PSS |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 10 | 0.264 / 0.363 | 0.289 / 0.408 | 0.621 / 0.844 | 0.054 / 0.057 | 30,127 KiB |
| 100 | 0.280 / 0.393 | 0.302 / 0.448 | 0.921 / 1.294 | 0.538 / 0.588 | 32,410 KiB |
| 1,000 | 0.305 / 0.426 | 0.338 / 0.529 | 2.365 / 2.973 | 3.454 / 3.636 | 51,513 KiB |

## Hosted Mac sample

[Release run 49060745596](https://github.com/gongahkia/picovim/actions/runs/49060745596) used macOS 15.8.3 arm64, 7 GiB guest memory, Xcode 16.4, Swift 6.1.2 and Neovim 0.12.7. One isolated probe measured 33.859 ms to first flush and 1.873 ms from key to matching flush. The [live bitmap test](../Tests/PicoVimMacTests/RendererTests.swift) drew the same 112×32 demo frame into a warm Core Graphics context 100 times per scale. Draw median / p95 were 0.359 / 0.608 ms at 1× and 0.688 / 1.086 ms at 2×.

In the same release run, 100 `gt` switches with 1,000 buffers took 2.441 / 4.719 ms median / p95 to reach the projection. The corresponding 2,000 edits reached the portable screen in 0.598 / 1.021 ms with 2,000 requests and no workspace invalidations. Fresh projection construction took 4.361 / 8.076 ms. The earlier hosted samples and this one ran on separate VMs. Use the interleaved Linux pairs above for the controlled comparison.

The [native smoke driver](../Sources/PicoVimApp/ApplicationSmoke.swift) starts timing before showing the window. These are individual launches in ms. The first screen is a Swift frame callback. Draw is the first completed renderer call. Settled means the expected splits, viewport and strips appeared together in the draw callback.

| Mode | First screen | First draw | Settled |
| --- | ---: | ---: | ---: |
| Both tab levels | 90.5 | 109.2 | 185.9 |
| Workspaces | 96.8 | 119.1 | 183.0 |
| Composed | 122.2 | 141.7 | 141.7 |

These exclude earlier application startup and do not measure compositor submission or visible pixels. The hosted app reported an inactive window. One run per mode cannot establish their relative speed or performance on a physical MacBook.

For the [integrated revision's run 49061141214](https://github.com/gongahkia/picovim/actions/runs/49061141214), the release probe measured 57.409 ms to first flush and 1.017 ms from key to matching flush. The 112×32 bitmap test recorded median / p95 of 0.359 / 0.974 ms at 1× and 0.702 / 1.313 ms at 2× over 100 draws each. These are separate VM samples. Keep them distinct from physical desktop evidence.

## Physical Mac sample · 16 December 2026

A 2019 13-inch MacBook Pro (MacBookPro15,2): a quad-core Intel Core i5-8279U with 8 GB of memory, running macOS 15.8.3. Built with Swift 6.1.2 release, msgpack-c from Homebrew, Neovim 0.12.4 and ripgrep 15.2.0. This is the target class of machine. A virtual machine and desktop apps shared the CPU, and the one-minute load average ranged from 4 to 46 during the session, so treat these as one loaded sample. All times are milliseconds unless marked.

```sh
swift build -c release -j 2 && Scripts/bundle-macos
Scripts/measure-macos            # probe runs, idle samples, search, app launches
Scripts/measure-macos --plugins .toolchain/plugins   # adds the plugin-heavy profile
PICOVIM_TRACE_LAUNCH=1 build/PicoVim.app/Contents/MacOS/picovim   # stage times on stderr
```

**Embedded core (`picovim-probe`, empty profile, 20 runs at load 10).** Launch to first flush took 71.8 median and 86.6 p95. A mapped key reached its matching flush in 2.10 / 2.57. A warm 10 MB file opened in 35.7. One-line scrolls took 0.59 / 1.19 over the first 2,000 and 0.55 / 0.89 over the next 18,000. Resize to flush at 320×100 took 6.07 / 6.57, the slowest repeated grid operation, as on Linux. Idle for 10 s, the probe and Neovim used no measurable CPU. Their physical footprints were 1.9 and 2.9 MiB.

**The app (release bundle, empty profile).** Over 10 idle seconds PicoVim.app and Neovim used 10 ms of CPU together, about 0.1 % of one core. The physical footprint was 48.0 MiB for the app and 3.9 MiB for Neovim.

**Launch stages.** These are warm terminal launches at load 5–11, from `PICOVIM_TRACE_LAUNCH=1`. Times count from the kernel's process start.

| Stage | Before | After |
| --- | ---: | ---: |
| `main` (dyld) | 39–54 | 36–78 |
| `NSApplication.shared` done | 347–417 | not separately marked |
| Window shown | 376–561 | 480–624 |
| Neovim spawned | 610–680 | 485–629 |
| First screen drawn | 647–799 | 573–722 |

A bare AppKit program on the same machine took 194–249 ms just for `NSApplication.shared`. That cost belongs to the platform, not PicoVim. Before the change, Neovim started only after the window's first display, 47–108 ms after it was shown. It now launches on a detached task, so it spawns as the window appears. Neovim itself takes 45–80 ms from spawn to UI attach.

A Finder or Dock launch first reads the login shell's environment. On this machine `zsh -l -i` takes 2.6–3.1 s because of interactive startup files, against 20 ms for `zsh -l`. Finder-style launches reached Neovim in 3.0–4.4 s. The capture now starts at the top of `main`, so AppKit's own 200 ms overlaps it. Settings ▸ General ▸ Environment can leave out interactive files (`.zshrc`) when `PATH` is set in `.zprofile`, or skip the capture altogether. Interactive stays the default, because many tool managers such as nvm and pyenv set `PATH` in `.zshrc`.

**Launch wait and Settings · 22 December 2026.** Taken while the Mac was busy (load 35–60), so read them as ratios.

- The owner's `zsh -l -i` took 1.1–1.3 s, and Neovim with their configuration about 0.28 s (0.05 s with `--clean`). Neovim used to wait for the shell on every Finder or Dock launch. It now starts with the variables remembered from last time. The whole launch has not been timed in the app yet.
- Listing fixed-width fonts through `NSFontManager` took 11 s in a fresh process, on the main thread, for 995 fonts in 154 families. Core Text finds the same families in 0.2 s, now off the main thread. `NSGridView` took about 2 s to lay out 80 rows. Rows are now placed by hand, for the page on show only. In a debug test the real window opens in 0.4–0.8 s and pages switch in 0.04–0.13 s.

**Go to File and Find in Files (`picovim-probe --search`, load 10).** Indexing 100,000 synthetic paths took 51 ms. Queries took 6.6 median and 13.8 p95. Before a score cutoff replaced the full sort, a one-letter query that matched every path took 34 p95. Listing this repository with `rg --files` took 20. Searching it took 23–32 for a rare word and 69 for `func` (1,200 matches). Both run off the main thread, and ripgrep runs outside Neovim.

**Plugin-heavy profile (`picovim-probe --heavy .toolchain/plugins 5`, load 15–23).** The probe sets up 21 pinned plugins the way an eager configuration does: catppuccin, lualine, bufferline, gitsigns, nvim-cmp with buffer and LuaSnip sources, indent-blankline, noice with nvim-notify, which-key, Comment, autopairs, todo-comments, flash, telescope and fidget, with numbers, relative numbers, cursorline and a sign column. It checks that ten of them loaded and that `v:errmsg` is empty. It then opens a 400-line Lua file, moves the cursor 100 lines down and back (scrolling), and types a line in Insert mode with completion running. Each sample waits for the frame whose cursor row shows the expected text, so a stale frame never counts. The bare profile runs the same workload with no configuration. Medians of five runs each:

| | Bare | Plugin-heavy |
| --- | ---: | ---: |
| Launch to first flush (ms) | 111 | 503 |
| Cursor move to flush, median / p95 (ms) | 0.82 / 1.36 | 1.12 / 2.58 |
| Typed key to flush, median / p95 (ms) | 2.16 / 3.35 | 3.73 / 7.91 |
| Neovim resident memory (MiB) | 15.5 | 33.7 |

Headless Neovim with the same `init.lua` took 425–711 ms (median 516) to reach `NVIM STARTED` by `--startuptime`. The slowest piece is nvim-cmp's `require` at 47 ms. The 503 ms first flush is therefore Neovim's own plugin setup; the UI adds nothing that stands out at this load. lazy.nvim's lazy loading is what shortens it. Once started, the plugins add about 0.3 ms to a cursor move and 1.6 ms to a typed key, both well under one 60 Hz frame. `Scripts/measure-macos --plugins .toolchain/plugins` repeats this. A run at load 31 gave the same picture: 472 against 109 ms at startup, and 1.43 / 4.22 ms for a cursor move and a typed key.

Not measured here: visible input-to-pixel latency, frame pacing during trackpad scroll, the app (rather than the probe) with a plugin-heavy profile, and multi-hour sessions. These still need Instruments on the reference Mac, as the plan below describes.

## App against terminal · 22 December 2026

Two `Scripts/soak-macos` runs side by side for 30 minutes on the same Mac with the same plugins, one in PicoVim.app and one with Neovim's own terminal interface (`--terminal`). Other work kept the load average between about 10 and 100.

| | Start → end | Second-half growth per 100 cycles | Cycles |
| --- | --- | --- | --- |
| Neovim in PicoVim | 28 → 87 MiB | 15.75 MiB | 242 |
| Neovim in a terminal | 24 → 83 MiB | 13.90 MiB | 243 |
| PicoVim itself | 54 → 180 MiB | 0.94 MiB | 242 |

About 88% of Neovim's growth happens without PicoVim. One pair of runs cannot tell whether the remaining 1.85 MiB per 100 cycles is noise or PicoVim's observers. The app levelled off at about 180 MiB.

## Every page · 23 December 2026

`PICOVIM_MEASURE_PAGES=1` opens every panel and Settings page in a window that is never shown, prints how long each takes and quits. Names choose some of them. It uses the real preferences and Neovim configuration but saves nothing. Run the binary inside an app bundle, or it reads another settings domain.

```sh
PICOVIM_MEASURE_PAGES=1 build/PicoVim.app/Contents/MacOS/PicoVim
PICOVIM_MEASURE_PAGES="Settings,Problems" build/PicoVim.app/Contents/MacOS/PicoVim
```

*Drawn* ends when the page first draws, *filled* when its contents stop changing. The window server, the display and the panels' fade are left out. Work is in millions of processor instructions, which other programs hardly affect. Each cell is before → after on an Apple silicon MacBook: the best of eight later openings, in two alternating runs of each version.

| Page | Drawn, ms | Filled, ms | Work |
| --- | ---: | ---: | ---: |
| Settings window | 114 → 60 | same | 1016 → 487 |
| Settings, General | 11 → 4 | same | 107 → 36 |
| Settings, Appearance | 32 → 33 | same | 286 → 271 |
| Settings, Cursor | 23 → 20 | same | 205 → 164 |
| Settings, Native UI | 17 → 3 | same | 176 → 35 |
| Command Palette | 14 → 17 | 32 → 17 | 105 → 164 |
| Find in Files | 20 → 17 | 20 → 17 | 150 → 120 |
| Problems | 36 → 34 | 55 → 50 | 258 → 259 |
| Source Control | 20 → 16 | 62 → 50 | 136 → 91 |
| Packages | 12 → 10 | 73 → 54 | 75 → 74 |

The palette does more before its first drawing because that drawing now has Neovim's commands too. The other panels draw in 1–10 ms and did not change.

**Sidebar.** It drew in about 15 ms but took 294 ms to settle, because AppKit slid the rows for a quarter of a second as folders opened to reveal the current file. Folders opened for the user no longer animate; those the user opens still do. An unchanged file list is no longer rebuilt, and Git is asked while the files are listed. In three alternating runs, later openings went from 294 to 15 ms at best, and first openings from 328–334 to 90–130 ms.

**Launch.** Neovim now starts before the menus load instead of after. Six alternating Finder-like launches at load 40–55, from `applicationDidFinishLaunching` to the first screen: median 974 → 788 ms, best 330 → 272 ms.

**Launch, overlapped · 24 December 2026.** Counting instructions per stage showed that AppKit creating its first `NSWindow` takes about 200 of the 260 million spent on a window; PicoVim's own views take a few milliseconds. So that work is overlapped instead: `main` starts Neovim, which `--embed` keeps from reading any configuration until a UI attaches, and it attaches before the window is made, with the grid size remembered from the last launch. Nine alternating pairs of release bundles with the owner's configuration, no window shown, load 3–7, in ms from `main`, median (best):

| Until the first screen is drawn | Before | After |
| --- | ---: | ---: |
| From a terminal | 321 (291) | 249 (221) |
| Finder-like environment | 325 (303) | 264 (226) |

The second row started the program directly with Finder's variables. Real launches through macOS also wiped the remembered environment, which that could not show, so they waited for the login shell until this was fixed later the same day. In four alternating pairs through `open`, no window shown, the first screen took 1,060 ms at best (median 1,742) with the environment forgotten and 347 (1,110) with it kept. The load was above 100, so only the direction is reliable.

Neovim attached at 85 instead of 190. The measuring mode attaches at a fixed 80×24. A real launch without a matching remembered size still starts Neovim early but attaches once the window exists, about 20 ms sooner than before. `PICOVIM_TRACE_LAUNCH=1` now prints instructions too.

**Waiting for Git.** `Process.waitUntilExit()` returned about 70 ms late for 45 of 80 short Git commands run in pairs. A termination handler was never more than 0.1 ms late in 80, so `Git.run` uses one on macOS.

Lessons: `cacheDisplay` renders in software and hid what opening a page costs; without `beginActivity` macOS slows a process that shows no window; and elapsed times from separate runs on a busy Mac cannot be compared, only alternating ones.

## One key · 23 December 2026

What the app's main thread does for one new screen after a key, with the drawing committed to a window that is never shown: 157×46 cells at 2× on an Apple silicon MacBook, syntax-coloured Lua text, a release build, screens prepared beforehand and shown in turn. Three runs of 300 at load 7–12; ranges are across runs.

| A cursor move | Median, ms | p95, ms | Work, M instructions |
| --- | ---: | ---: | ---: |
| Whole view repainted, as before | 8.4–11.5 | 14–27 | 42–43 |
| Changed rows only, native status bar | 0.13–0.20 | 0.28–0.57 | 1.0 |
| Changed rows only, Neovim's own status line | 2.2–2.6 | 3.3–4.9 | 24 |

Changes that touch every row gain nothing. In a second run, three rounds of 120 at load 5–8 without a status line:

| Change | Rows changed | Median, ms | Work, M instructions |
| --- | ---: | ---: | ---: |
| Cursor move with `cursorline` | 2 | 0.7–2.2 | 5 |
| Cursor move with `relativenumber` | 45 | 9.5–15.9 | 43 |
| Scroll by three lines | 45 | 9.0–11.5 | 41–42 |

An 8-bit layer did the same work, and its times overlapped. Most of the time in a whole repaint goes to Core Graphics painting glyphs.

With Neovim's own status line, the cursor and the bottom row both change, and AppKit repaints everything between them. The earlier figure of about 0.5 ms for a whole repaint was too low: it covered a repaint of an unchanged screen. Not measured: the owner's configuration, input delivery and the time until pixels light up. Neovim's own part is about 0.5 ms with a bare profile.

## Scrolling · 23 December 2026

The same setup as [one key](#one-key--23-december-2026), with the editor view drawing the grid whole and as one layer per row in turn: three rounds of 120 screens (60 for a slide) at load 6–13. The rounds agreed within 5%.

| Change | Whole grid, ms | Rows, ms | Work, M instructions |
| --- | ---: | ---: | ---: |
| Scroll by three lines | 5.3 | 0.44 | 41 → 7 |
| Move with `relativenumber` | 5.4 | 0.8 | 43 → 14 |
| Move with `cursorline` | 0.4 | 0.24 | 5 → 3 |
| One step of a smooth scroll | 10.2 | 0.05 | 68 → 0.6 |

The rows also took less memory than one picture of the grid, but the readings varied too much to give a figure. Not measured: the compositor's own work, the owner's configuration, or a window on screen.

## Typing with real plugins, and many files · 24 December 2026

A temporary benchmark drove `WindowSession` and `EditorHost` in a window that was never shown, with the owner's configuration and native surfaces, on generated scratch files. The Mac was busy (load 8–26), so per-key work is given in millions of instructions, which repeated within about 15%.

| Per key, typing | Neovim | PicoVim |
| --- | ---: | ---: |
| No plugins, 400-line file | 2.5 | 2.9 |
| Owner's plugins | 39–44 | 5.4 |
| Owner's plugins and native surfaces | 45 | 6.5 |
| Owner's plugins, 20,000-line file | 162–168 | 4.4 |

- A key repaints one or two rows and about five columns, with plugins too. Scrolling repaints the line numbers. Moving with `relativenumber` costs PicoVim about 21.
- Plugins account for the rest. In the 20,000-line file, completing words from the buffer was nearly half of Neovim's share (147 → 81–83 without it or with a size limit).
- Typing with 1,000 files open costs what it does with 10 (3.2 and 3.1 ms median). Switching files took 43–48 ms instead of 16–19, of which 6–8 on the main thread instead of 3–4.
- Not measured: language servers, since none is installed for the owner's configuration, and separate windows (multigrid).

## Every plugin's screen · 27 December 2026

`Scripts/measure-screens` times the screens keys open: each plugin's native view, with the pinned plugins in a throwaway profile and a folder of 300 files, in a window that is never shown. It switches those surfaces on itself and saves nothing. A mapped key opens each screen, so typing its command is not counted.

One run at load 11–13, five openings each. *Later* columns are the best of the last four; work is in millions of instructions, *PicoVim* until drawn and *Neovim*, plugins included, until filled. Times on this busy Mac are high; the work repeats better, within roughly 30%.

| Screen | First drawn, ms | Later drawn, ms | Later filled, ms | PicoVim | Neovim |
| --- | ---: | ---: | ---: | ---: | ---: |
| Command line | 12 | 5 | 5 | 8 | 1 |
| Built-in completion | 59 | 17 | 17 | 30 | 21 |
| telescope.nvim files | 287 | 70 | 208 | 149 | 538 |
| – moving | 73 | 65 | 65 | 109 | 280 |
| – typing | 146 | 117 | 117 | 282 | 203 |
| telescope.nvim grep | 104 | 84 | 456 | 163 | 923 |
| telescope.nvim help | 268 | 175 | 219 | 260 | 533 |
| snacks.nvim files | 567 | 262 | 262 | 403 | 1164 |
| mini.pick files | 155 | 68 | 133 | 102 | 182 |
| oil.nvim | 157 | 77 | 77 | 266 | 16 |
| – moving | 45 | 7 | 7 | 13 | 2 |
| nvim-tree.lua | 251 | 85 | 92 | 193 | 140 |
| neo-tree.nvim | 374 | 94 | 130 | 167 | 525 |
| NERDTree | 804 | 720 | 720 | 573 | 4127 |
| – moving | 40 | 6 | 6 | 11 | 2 |
| fugitive blame | 206 | 139 | 139 | 214 | 344 |
| fugitive status | 128 | 53 | 96 | 94 | 1 |
| undotree | 14 | 7 | 14 | 15 | 1 |
| which-key.nvim | 30 | 16 | 16 | 26 | 20 |
| nvim-cmp | 216 | 78 | 78 | 46 | 28 |
| blink.cmp | 61 | 23 | 23 | 22 | 54 |
| codecompanion.nvim | 235 | 84 | 84 | 181 | 151 |

**Lists.** A move in Oil's folder or a tree redrew every row and scaled every icon again. It now redraws the old and new rows, with icons kept at the size drawn. Two alternating runs of release builds, later openings:

| Moving in | Drawn, ms | PicoVim's work |
| --- | ---: | ---: |
| Oil, three columns | 15–22 → 4–7 | 75 → 12–13 |
| NERDTree | 11–14 → 5–7 | 40 → 11–13 |

**Pickers.** Every key rebuilt all rows and the preview, and a new selection waited 40 ms. Rows and preview now change only when they differ, and the wait is 10 ms. Alternating debug builds: rebuilding less took a move from 299–547 to 165–200 million instructions; the shorter wait then took a move from about 81 to 48 ms and a typed letter from 107–125 to 74–75 ms.

**Launch.** Six alternating launches each of the 24 December version and this one, with the owner's configuration and no window shown: 689 and 670 ms median to the first drawn screen with this README, 531 and 523 without a file, and the same work (about 935 and 907 million instructions). The surfaces added since cost launch nothing measurable. The 249 ms of 24 December came from a quieter Mac or another file; it was not reproduced. Neovim alone needs about 300 ms with that configuration and the README.

**Left as they are.** Opening Problems (265) and Settings (500) is mostly macOS laying out its own controls. NERDTree needs about 300 ms by itself in a folder of 300 files. nvim-cmp's 60 ms are its own debounce. Not looked into: why Packages fills late without working.

**Snacks' picker, 30 December 2026.** Most of its work was PicoVim's: formatting up to 300 rows for the panel looked up an icon for each, and with no icon plugin installed every lookup is a failed `require` that searches the whole runtime path. The panel drops those icons, so rows are now formatted with Snacks' own `icons.files.enabled` off. Two alternating pairs of release builds at load 17–22, later openings: Neovim's work went from 1,163–1,637 to 290–298 million instructions, and drawn from 264–457 to 173–228 ms. The first opening went from about 1,840 to 490. What remains is mostly Snacks' own windows, list and preview. Not measured: with an icon plugin installed, where lookups succeed and the gain should be smaller.

## Apple silicon soak · 17 December 2026

An Apple silicon MacBook with 16 GB, macOS 26.5.2, Swift 6.3.3 release bundle, Neovim 0.13.0. `Scripts/soak-macos` drives the bundled app through its editing cycle (open, scroll, insert and undo, write, split, a 5,000-line file in a new tab, search, close) about 12 times a minute. Test suites ran alongside at times, so treat CPU as an upper bound.

| | Heavy profile, 60 min | Bare profile, 15 min |
| --- | ---: | ---: |
| App start to Neovim's server | 1,014 ms | 412 ms |
| Idle CPU, app / Neovim | 0.00% / 1.25% | 0.05% / 0.00% |
| Idle footprint, app / Neovim | 51 / 23 MiB | 46 / 8.9 MiB |
| Under load, app / Neovim CPU | 3–5% / 6–9% | 2% / 0.8% |
| App footprint, end (peak) | 160 (180) MiB | 152 MiB |
| App, second-half growth | +1.4 MiB/hour | +16 MiB/hour (15 min only) |
| Neovim footprint, end | 134 MiB | 25 MiB |
| Neovim, second-half growth | +73 MiB/hour | +24 MiB/hour |
| Workload cycles | 721 | 185 |

The app settles at about 155–160 MiB after its first minute and stays there. The buffers end where they started (no workload drift). Neovim grows steadily in both profiles. Part of that is expected: every cycle adds undo states, and undo trees are kept while buffers stay loaded. The heavy profile triples the rate, so most of the rest arrives with the plugins. The [comparison with terminal Neovim](#app-against-terminal-22-december-2026) shows most of it happens without PicoVim.

## Mac acceptance plan

After [Mac verification](macos-acceptance.md), use the [release executable](macos-acceptance.md#launch-modes) outside SwiftPM. Record `git rev-parse HEAD`, `sw_vers`, `sysctl hw.model hw.memsize hw.ncpu`, architecture, tool versions and display settings. Omit serial numbers and private paths. Use `--demo` for repeatable scene changes and `--smoke` for isolated input. For a representative session, run the same Neovim executable, configuration, plugins, project copy and language servers in PicoVim and Ghostty. Match rows, columns, font, scale, power and cache state. Record any differences.

Use Instruments for the app and its descendants. Measure physical footprint on macOS and keep Linux PSS separate. Record the settling and sampling intervals. Repeat the same workload in alternating order. Distinguish a Neovim flush, screen preparation, return from `GridRenderer.draw`, compositor submission and visible pixels. Report only stages the trace actually identifies.

| Metric | Method on a real Mac |
| --- | --- |
| Cold and warm startup, input readiness | Separate first launches after reboot from repeated launches. Timestamp process start, UI attachment, first flush, first presented frame and a confirmed mapped edit where observable. Add packaged Finder and launcher paths in M7. |
| Idle and incremental memory, idle CPU | Use Instruments and process samples after the same settling interval. Record the GUI alone and the whole tree, including Neovim and each language server. Compare the equivalent terminal session and report the difference with shared-memory accounting. |
| Input-to-display and scroll responsiveness | Correlate OS input, RPC, flush, drawing and actual presentation. Report p50, p95 and p99, missed refresh intervals and frame pacing during sustained trackpad scroll. |
| Large files and stability | Test long lines, Unicode, syntax highlighting, repeated edits, split and float churn, idle recovery and a multi-hour session. Track peaks and retained memory across repeated cycles. |

Compare clean, plugin-heavy and real daily profiles separately. Include other native clients only if available and comparable. Append dated results here with sample counts, units, refresh rate, profile and job details, variability, unmeasured stages and links to relevant commits. Summarize blockers in the [handoff](handoff.md#session-record) before proposing budgets.

Consider Metal only if traces repeatedly attribute missed display deadlines to drawing after checking run batching, glyph cache behavior and damage tracking. Compare the same frames for typography, tail latency, GPU and CPU cost, energy and total memory on the reference Mac before switching renderers.
