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
- One AppKit view draws Neovim's grid with Core Text and Core Graphics.

**PicoVim is in development.** Desktop acceptance ran on a physical Intel MacBook in December 2026. The daily-driver milestone (M7: app bundle, `picovim` command, windows, settings, command palette, animated cursor and appearance) is implemented and awaits a week of real use. Apple silicon, macOS 13 and a Linux rerun of the shared code are still to check. See the [roadmap](docs/roadmap.md#m7--daily-driver-v1) for status and [continue from the engineering handoff](docs/handoff.md). The checks that need a person are in [manual checks](docs/manual-checks.md).

## What it does

| Feature | What you get |
| --- | --- |
| ⌨️ **Your keymaps** | AppKit sends committed text, keys and mouse input to a real `nvim --embed` process. [Mac shortcuts](docs/product.md#mac-commands) can yield to your Command mappings. |
| 🪟 **Splits and shared buffers** | Switch the buffer in one split independently, or show the same buffer in both and watch both views update. |
| 🗂️ **Workspaces** | Switch Neovim tabpages with `gt` or opt into native workspaces and file tabs in each split. Each workspace keeps its own layout and selected window. |
| 🎨 **Screen updates** | Each `flush` publishes a complete frame. Text runs, wide cells, decorations and mode-specific cursors follow Neovim's grid as it resizes. |
| 🔌 **Your plugins** | Plugins load as in a terminal, and about 45 popular ones are tested inside PicoVim. [Plugin support](docs/plugin-support.md) lists what works, what PicoVim adds on top and what it steps aside for. |
| 💾 **Unsaved changes** | If Neovim refuses a normal quit, the session stays open with your edits intact. |
| 🔎 **Command palette** | **⇧⌘P** searches PicoVim's menu commands, your config, plugin managers such as lazy.nvim and Mason, your own commands and described keymaps. Start with `:` to run any Ex command with Neovim's completion. |
| 📦 **Packages** | **⇧⌘X** lists lazy.nvim, `vim.pack` and mason.nvim packages natively: what is loaded, failing or out of date, with Check, Update, Sync, Clean, Install and Uninstall through the managers' own functions. `:Lazy` and `:Mason` still work. |
| 🧭 **Native panels, all optional** | Notifications and progress (⌥⌘N), Problems for diagnostics, quickfix and location lists (⇧⌘M), a sidebar with project files and the current file's outline (⌘B), breadcrumbs in the file strip, a scrollbar marking diagnostics, search matches and Git changes, reopening a folder's last session, dropping files and folders on the window, a live Markdown preview (⇧⌘V), line blame in the title bar, Neovim's right-click menu as a Mac menu, a browsable undo history (⌥⌘Z), Format Document through conform.nvim or your language server, tabs you can drag between places, splits and workspaces, Go to Symbol (⇧⌘O, ⌘T), Find References and Call Hierarchy (⇧⌘R, ⌃⌘H), Code Actions and Rename (⌘., ⌥⌘R) with native menus for `vim.ui.select` and `vim.ui.input`, a find bar on Neovim's own search (⌘F), Go to File (⌘P), Find in Files with ripgrep (⇧⌘F), Source Control on git and gitsigns (⌃⌘G) and an nvim-dap debug toolbar. Switch any of them off in Settings ▸ Native UI and its keys go back to Neovim; a ⌘ key you mapped yourself always does. See [native UI](docs/native-ui.md). |
| ⏩ **Held keys repeat** | Holding `j` moves down continuously, as in a terminal, instead of opening the accent menu. A setting brings the accent menu back. |
| ✨ **Motion** | The cursor glides with a short trail and blinks as `guicursor` says. Zoom scales smoothly, a trackpad pinch zooms too, and tabs grow, collapse and slide. Reduce Motion turns it off. |
| 🎛️ **Looks like your terminal** | On first launch PicoVim adopts your Ghostty font, weight, size, padding, opacity and theme background. Translucent windows blur the desktop, and transparent.nvim shows your theme colour instead of black. |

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

Timings vary. They measure when Swift receives a complete frame. Try `.build/debug/picovim-probe --demo` for a [ten-step session](Sources/IsolatedNeovim/Demo.lua) with two splits, Unicode text, a floating window and a change of colourscheme. The probe, demo and tests use temporary profiles and leave your dotfiles alone.

## Using PicoVim

### macOS

With Swift 6 installed, run `brew install neovim msgpack pkgconf python`. The Command Line Tools are enough to build and test. [`./Scripts/verify-macos`](Scripts/verify-macos) also expects full Xcode. Then run `swift run picovim --demo` and press **Space** to advance the scene.

`swift run picovim --smoke` opens a disposable workspace for typing, mouse, clipboard and input method checks. Try **F6** for a floating window, **Space t** to change colours and `gt` to switch workspaces.

`swift run picovim` loads your usual Neovim configuration. Set `PICOVIM_NVIM` to an absolute executable path to override discovery. Set `PICOVIM_COMMAND_KEYS=neovim` to give your mappings priority over the [Mac shortcuts](docs/product.md#mac-commands).

Try `swift run picovim --tabs` for native workspaces and [shared file tabs](docs/product.md#closing-a-visual-file-tab) in each eligible split. The smoke workspace enables both. Pass `--workspaces` for the top bar alone or `--no-tabs` for Neovim's original interface. A custom `tabline` takes priority.

#### The app and the `picovim` command

[`./Scripts/bundle-macos --install --link-cli ~/.local/bin`](Scripts/bundle-macos) builds `PicoVim.app` with its own copy of msgpack-c, installs it in `~/Applications` and links the `picovim` command. Open it from the Dock, Finder's **Open With** or a terminal.

[`./Scripts/release-macos --version 0.1.0`](Scripts/release-macos) packages a release as a zip and a disk image. Add `--sign "Developer ID Application: …"` and `--notarize PROFILE` to sign and notarize it so it opens on other Macs.

```sh
picovim notes.md                 # a new window in this folder, with this shell's environment
picovim +42 src/main.swift       # jump to line 42; -c, -o, -O, -p, -d and -R work as in Neovim
picovim .                        # open a project folder as Neovim's working directory
git config --global core.editor 'picovim --wait'   # returns Neovim's exit status, so :cq aborts
```

Each window runs its own Neovim. **⇧⌘N** opens another in the same folder, **⌘+** / **⌘−** / **⌘0** or a pinch zoom, **⇧⌘P** opens the [command palette](docs/product.md#command-palette) and **⌘,** opens [Settings](docs/product.md#settings), where you can also link the `picovim` command and make PicoVim Git's editor, or undo either. A Finder or Dock launch reads `PATH` from your login shell, so language servers, version managers and `:terminal` find the same tools as in your terminal.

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
./Scripts/measure-linux --presentation                          # measure four grid sizes before drawing
./Scripts/measure-linux --interaction                           # measure input and tab synchronisation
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
- **Which plugins work** — [Plugin support](docs/plugin-support.md).
- **How tabs work** — [Workspaces, shared buffers and safe close behaviour](docs/product.md).
- **How it's checked** — [Tests](docs/testing.md) and [performance measurements](docs/performance.md).
- **What's next** — [Roadmap](docs/roadmap.md) and [contributor guide](AGENTS.md).

## Reference

`PicoVim` is an independent implementation of [Neovim's UI protocol](https://neovim.io/doc/user/api-ui-events/).

- [Nvmm](https://github.com/sfsam/Nvmm), [Veil](https://github.com/0x1b2c/Veil) and [VimR](https://github.com/qvacua/vimr) informed the approach to native Mac windows, tabs and buffers.
- [Neovide](https://github.com/neovide/neovide) and [nvim-gpui](https://github.com/imkerberos/nvim-gpui) informed the [design notes](docs/decisions.md#design-research) on rendering and compatibility.

The core uses [Swift](https://www.swift.org/), [msgpack-c](https://github.com/msgpack/msgpack-c) and your installed copy of [Neovim](https://github.com/neovim/neovim). PicoVim's own license is undecided. See the [upstream licenses](docs/decisions.md#dependencies-and-licensing).
