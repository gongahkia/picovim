# Product

PicoVim is a native macOS client for people who already use Neovim. The target machine is an 8 GB MacBook. A first launch should feel like the user's own editor in a carefully designed Mac window. No dotfile edits, plugin migration or alternate keymap should be necessary.

## Editing model

- **Workspaces** correspond one-to-one to Neovim tabpages. Keep their order, selected window and split layouts. A click selects a tabpage by handle. Native commands such as `gt`, `:tabmove` and `:tabclose` stay authoritative.
- **File tabs** in every eligible split show the same ordered list of listed buffers. Each strip selects the buffer its own window displays. Choosing a file targets that window only. Unlisted plugin windows need no synthetic tab. Multiple views share edits and may have different cursors and scroll positions.
- **Compatibility** takes priority over custom chrome. Keep a mode with Neovim's own tabline, message area, command line, popup menu and composited grid. Never rewrite a user's options or configuration files to make a native component work.

These follow Neovim's [window and buffer model](https://neovim.io/doc/user/windows/) and [tabpage model](https://neovim.io/doc/user/tabpage/). M1 exercises the relationships. M2 presents Neovim's composed grid in a single window. The native strips belong to M4.

## Mac commands

Set `PICOVIM_COMMAND_KEYS=neovim` before launching to send Command chords to mappings such as `<D-s>`. Menu items remain available. System-reserved shortcuts depend on macOS.

| Command | Editor behavior |
| --- | --- |
| ⌘C / ⌘X | Copy or cut a Visual or Select selection up to 15 MiB. Copy keeps the selection. Cutting read-only text is refused. |
| ⌘V | Paste up to 32 MiB of plain text through Neovim in Normal, Visual, Select, Insert, Replace, command-line or terminal mode. Empty clipboard does nothing. Neovim decides how to handle multiline command input. |
| ⌘A | Select the entire buffer linewise. |
| ⌘Z / ⇧⌘Z | Use Neovim undo and redo. |
| ⌘S / ⌘N / ⌘O | Write the current file, open an empty buffer or edit the picked file in the current split. Use `:write filename` to name a new buffer. |
| ⌘W / ⌘Q | Close the window or request app termination through the same protected quit path, including during startup. |

Return to an editing mode before using file, selection or history commands from a terminal or prompt. Read-only buffers reject native changes. Neovim commands and the user's own mappings remain available.

## Closing a visual file tab

**Close File** is a global removal of a clean listed file buffer. It preserves the split layout.

1. Re-read Neovim state, including windows on other tabpages. Disable Close File for modified buffers, special buffers, or a buffer visible in any window other than the initiating split. Explain why. Users can switch that split to another buffer, save changes or use their own Neovim commands.
2. If the initiating window displays the target, first switch only that window to another listed file, or to a new empty listed buffer if necessary. Do not close the window.
3. Recheck validity, modification and visibility after autocommands. Only request non-forced deletion of a still-clean, undisplayed target. Stop on any refusal, refresh from Neovim and surface the error. Never implement a per-split hidden-buffer list.

Normal application quit also honors unsaved changes. The isolated test harness may explicitly discard its temporary buffers.

## V1 surface

AppKit windows and menus, native keyboard and pointer input, IME, clipboard, correct Unicode typography, highlights and cursors, resize and focus, both tab levels, floating windows, colorscheme-aware chrome, Finder opening, a CLI launcher, minimal preferences, and recoverable lifecycle errors. Accept a feature only after testing it on a Mac with real configurations.

Neovim supplies editing, parsing, terminal buffers, plugins and language servers. V1 excludes a second implementation of those systems, native plugin replacements, AI features, a marketplace, remote infrastructure, sync, browser runtimes and non-Mac GUIs. Optional plugin integrations are a later evaluation.
