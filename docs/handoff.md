# M0–M1 handoff · 12 December 2026

PicoVim's Swift core and `picovim-probe` run on Omarchy Linux. The first Mac window is M2. There is no distributable application yet.

## What landed

- **M0** — Reviewed [five independent clients and the Neovim contracts](decisions.md#design-research). Validated embedded startup with a real process. Keep editing, configuration loading, shared buffers, tabpages and initial screen composition in Neovim.
- **M1** — SwiftPM library, nonblocking stdio, streaming msgpack-c, capability negotiation, `ext_linegrid`, ordered redraw reduction, snapshots at `flush`, keyboard input, buffer notifications, editor queries, targeted window and tabpage changes, resize and safe shutdown. The [architecture](architecture.md) describes ownership and protocol limits.
- The isolated CLI loads a real `init.lua`, executes `<F6>`, reports the resulting frame and exits. Its optional [Linux samples](performance.md) separate the Swift process from the process tree. No user configuration is needed for development.

## Reproduce

On x86_64 Omarchy with [prerequisites](testing.md#prerequisites), run these commands from the checkout. Skip the first two lines if Swift 6 is already available.

```sh
./Scripts/bootstrap-swift
source .toolchain/env.sh
swift build -j 2 -Xswiftc -warnings-as-errors
.build/debug/picovim-probe
swift test -j 2 -Xswiftc -warnings-as-errors
swift format lint --strict -r Package.swift Sources Tests
```

## Verification

Omarchy 4.6.1, x86_64 Linux 7.3.6-17-omarchy, Swift 6.4.3 and msgpack-c 7.0.2. The system Neovim was 0.12.6. See [testing](testing.md) for exact release, repetition and sanitizer commands. Set `PICOVIM_NVIM` to an absolute path to exercise a different release.

| Check | Result |
| --- | --- |
| Debug, Neovim 0.10.4, 0.11.7, 0.12.6 and 0.13.0 (API 12–15) | 26/26 on each version, 5 suites, probe exited cleanly on all four |
| Clean source copy, README commands | Build and probe passed, 26/26 full suite, 8/8 filtered integration suite |
| Release, Neovim 0.12.6 | 26/26 |
| Debug, 15 repetitions | 390/390 executions |
| AddressSanitizer with leak detection, ThreadSanitizer | 26/26 each |
| Swift formatting, builds with warnings as errors, whitespace check | Passed |
| Documentation | Six README Swift examples type-checked, all 34 local links and anchors resolved |

The suite includes 14 real embedded Neovim tests, 10 codec, protocol and grid tests, a pre-launch validation test and a stalled-child fixture. It verifies the mapped edit and cursor, both views of a shared buffer, independent split selection, preserved layouts after `gt` and API selection, a Lua plugin float, large transfers, prompt handling, refused quit, late replies and abnormal exits. No project test was skipped.

Earlier runs exposed a retained Linux Foundation process object, older Neovim hit-enter prompts on refused quit and input backpressure. See [the findings](decisions.md#compatibility-findings). The extra, empty XCTest runner reported allocations under LeakSanitizer. Sanitizer runs use Swift Testing alone. A timeout test originally assumed a prompt blocks every RPC. Neovim can answer nested queries, so the test now waits on two genuine input requests.

## Continue with M2

1. On a real Mac, build the core with Xcode and check msgpack-c discovery, process launch, stdio, termination and the same integration suite. The macOS 13 deployment floor is provisional.
2. Add a minimal AppKit host. Consume `editor.frames` on the main actor, draw one Core Text grid, and test initial prompts, cursor placement, fallback fonts, scale and resize. Keep native tabs and external grids for their [planned milestones](roadmap.md).
3. Verify representative personal configurations and measure on an 8 GB MacBook before setting performance budgets. No access to macOS or Xcode in this session. Display latency, Mac compatibility and long-run memory stability remain unverified.

The [file-tab close policy](product.md#closing-a-visual-file-tab) is a proposal for M4. PicoVim's license choice is deferred by the owner. Keep it unset.
