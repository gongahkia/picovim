[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](Package.swift)
[![Neovim embedded UI](https://img.shields.io/badge/Neovim-embedded_UI-57A143?logo=neovim&logoColor=white)](docs/architecture.md)

# `PicoVim`

<div align="center">
  <p><strong>A lightweight native macOS GUI in development for the Neovim you already use.</strong></p>
</div>

## Rationale

If you've spent years getting [`Neovim`](https://neovim.io/) just right, opening it from the Dock should feel as familiar as typing `nvim` in your terminal.

Run `:vsplit` and change a line. Both views of the file should update. Switch workspaces with `gt` and come back. Both splits should be right where you left them.

`PicoVim` is built around that idea, with an 8 GB MacBook in mind.

- Your own [Neovim executable](https://neovim.io/doc/user/starting/#--embed) loads your configuration, plugins, keymaps and colourscheme.
- A [Swift](https://www.swift.org/) core sends input over [MessagePack-RPC](https://neovim.io/doc/user/api/) and assembles the screen Neovim sends back.
- The planned Mac app will use AppKit for windows and menus, and Core Text to draw the editor.

**PicoVim is at M1.** You can run the core and its command-line probe on Linux today. The Mac window comes [next](docs/roadmap.md).

## What it does

| Feature | What you get |
| --- | --- |
| ⌨️ **Your keymaps** | Keys go to a real `nvim --embed` process. The probe runs a mapping loaded from a temporary `init.lua`. |
| 🪟 **Splits and shared buffers** | Switch the buffer in one split independently, or show the same buffer in both and watch both views update. |
| 🗂️ **Workspaces** | Switch Neovim tabpages by API or with `gt`. Each keeps its own split layout and selected window. |
| 🎨 **Screen updates** | The core tracks text, wide cells, highlights, scrolling and the cursor. It publishes a complete frame each time Neovim sends `flush`. |
| 🔌 **Plugin windows** | Neovim draws floating windows into the same grid. An integration test opens and dismisses one from a Lua plugin. |
| 💾 **Unsaved changes** | If Neovim refuses a normal quit, the session stays open with your edits intact. |

## `PicoVim` in action

The [probe](Sources/PicoVimProbe/main.swift) sends `<F6>`, waits for the mapped text to appear in Neovim's grid, then closes its disposable session. Here's one run on Omarchy.

```console
$ .build/debug/picovim-probe
Neovim 0.12.6 · API 14 · channel 1 · ext_linegrid
80×24 · frame 2 · cursor (0, 19)
1 listed buffer(s) · 1 window(s) · 1 tabpage(s)
PicoVim via init.lua
Launch to first flush 18.682442 ms · key to matching flush 1.470715 ms
Neovim exited cleanly.
```

Timings vary. They measure when Swift receives a complete frame. The probe and tests use temporary profiles and leave your dotfiles alone.

## Using PicoVim

### macOS

The native app is still to come. The Swift package hasn't been tested on a Mac yet. See the [Mac build notes](docs/testing.md#prerequisites) for the first Xcode build.

### Linux (Omarchy, x86_64)

Start with [Neovim, msgpack-c and the build prerequisites](docs/testing.md#prerequisites). If Swift 6 is already on your `PATH`, skip the first two commands.

```sh
./Scripts/bootstrap-swift
source .toolchain/env.sh
swift build -j 2
.build/debug/picovim-probe
swift test -j 2
```

### Working with the core

```sh
PICOVIM_NVIM=/absolute/path/to/nvim .build/debug/picovim-probe  # try another Neovim build
swift test -j 2 --filter NeovimIntegrationTests                  # exercise real editor sessions
swift build -c release -j 2                                     # build the release probe
./Scripts/measure-linux                                         # measure startup, memory and scrolling
```

| Action | Swift API |
| --- | --- |
| Start Neovim with your usual environment | `let editor = try await NeovimSession.launch()` |
| Send a key sequence | `try await editor.input("gt")` |
| Inspect buffers, windows and tabpages | `let state = try await editor.state()` |
| Change the buffer in a particular split | `try await editor.show(buffer, in: window)` |
| Switch workspaces | `try await editor.select(tabpage)` |
| Quit and respect unsaved changes | `try await editor.shutdown()` |

## For the curious

- **How it works** — [Architecture](docs/architecture.md) and [engineering decisions](docs/decisions.md).
- **How tabs work** — [Workspaces, shared buffers and the proposed close behaviour](docs/product.md).
- **How it's checked** — [Tests](docs/testing.md), [performance measurements](docs/performance.md) and the [latest results](docs/handoff.md).
- **What's next** — [Roadmap](docs/roadmap.md) and [contributor guide](AGENTS.md).

## Reference

`PicoVim` is an independent implementation of [Neovim's UI protocol](https://neovim.io/doc/user/api-ui-events/).

- [Nvmm](https://github.com/sfsam/Nvmm), [Veil](https://github.com/0x1b2c/Veil) and [VimR](https://github.com/qvacua/vimr) informed the approach to native Mac windows, tabs and buffers.
- [Neovide](https://github.com/neovide/neovide) and [nvim-gpui](https://github.com/imkerberos/nvim-gpui) informed the [design notes](docs/decisions.md#design-research) on rendering and compatibility.

The core uses [Swift](https://www.swift.org/), [msgpack-c](https://github.com/msgpack/msgpack-c) and your installed copy of [Neovim](https://github.com/neovim/neovim). PicoVim's own license is undecided. See the [upstream licenses](docs/decisions.md#dependencies-and-licensing).
