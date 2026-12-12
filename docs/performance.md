# Performance

The target is an 8 GB MacBook. Set budgets from repeated measurements against the same Neovim version, profile, workload, window size and display. M1 measures the embedded client on Linux. There is no Mac GUI measurement yet.

## Reproduce the Linux probe

```sh
swift build -c release -j 2
./Scripts/measure-linux
```

The optional sampler uses Python 3's standard library and Linux `/proc`. It launches the release binary directly. The 80×24 probe uses an isolated configuration with a single normal-mode mapping, no external plugins and no language servers.

- Run one initial and 20 subsequent fresh processes. The median and nearest-rank p95 use the 20 subsequent runs. Caches are uncontrolled. The initial run does not represent a verified cold boot.
- Start a monotonic clock just before launching Neovim. Record the first complete frame observed by Swift. Immediately send `<F6>` and record its RPC acknowledgement from launch, then measure from sending the key to receiving the matching text in a complete frame. These exclude Swift process startup, profile creation, rendering and display refresh.
- Start a separate idle session. After one second, sample CPU tick deltas for roughly ten seconds. Read resident set size (RSS) and proportional set size (PSS) for the client and its descendants. Summing RSS double-counts shared pages. Zero observed ticks means activity fell below this sample's resolution.
- In another session create a 10,000,000-byte ASCII file with 100,000 lines and wrapping disabled. File generation is outside the timer and leaves the file cache warm. Measure `:edit` to the first matching frame. Send one `<C-e>` at a time and verify the expected top row at every step. Report the first 2,000 and following 18,000 scrolls separately. Allow six seconds at each checkpoint before sampling memory. This measures a bounded serial workload, with no claim about smooth animation or multi-hour stability.

## Linux sample · 12 December 2026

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

## Mac acceptance plan

| Metric | Method once the native window exists |
| --- | --- |
| Cold and warm startup, input readiness | Separate first launches after reboot from repeated launches. Timestamp process start, UI attachment, first flush, first presented frame and a confirmed mapped edit. Include Finder and CLI launches. |
| Idle and incremental memory, idle CPU | Use Instruments and process samples after the same settling interval. Record the GUI alone and the whole tree, including Neovim and each language server. Compare the equivalent terminal session and report the difference with shared-memory accounting. |
| Input-to-display and scroll responsiveness | Correlate OS input, RPC, flush, drawing and actual presentation. Report p50, p95 and p99, missed refresh intervals and frame pacing during sustained trackpad scroll. |
| Large files and stability | Test long lines, Unicode, syntax highlighting, repeated edits, split and float churn, idle recovery and a multi-hour session. Track peaks and retained memory across repeated cycles. |

Use terminal Neovim in Ghostty and available native clients such as VimR, Veil, Nvmm and Neovide. Record exact binaries, bundled runtimes, font, scale, refresh rate, power mode, macOS build, profile revision and running jobs. Compare clean, representative plugin-heavy and real daily profiles separately. Report unmatched conditions and variability before proposing any budget or renderer change.
