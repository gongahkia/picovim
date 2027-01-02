# Product

PicoVim is a lightweight native macOS GUI for experienced Neovim users. The test for V1 is whether someone would choose it over terminal Neovim in Ghostty every day on an 8 GB MacBook. A first launch should feel like their own editor, with existing mappings, themes, plugins and habits intact. Require no dotfile edits. Prioritize editing correctness, responsiveness and low memory use, then native interaction and visual polish.

PicoVim started from scratch. Nvmm, Veil, VimR, Neovide and Ghostty are [design references](decisions.md#design-research). There is no upstream editor fork. Keeping Neovim in charge lets the same configuration work in a terminal and the GUI. Linux supports portable development and testing. Reconsider native Linux or Windows clients and the scope of a shared core only if concrete needs justify the extra maintenance.

## Editing model

- **Workspaces** correspond one-to-one to Neovim tabpages. Keep their order, selected window and split layouts. A click selects a tabpage by handle. Drag a workspace to reorder it: its neighbours slide aside as it passes, and dropping it runs `:tabmove` and selects it. Native commands such as `gt`, `:tabmove` and `:tabclose` stay authoritative. The bar appears with the second workspace; with one it stays hidden, as Neovim's own tabline does by default. `:tabnew`, **New Workspace** in the command palette or a file tab's menu opens another.
- **File tabs** in every eligible split show the same ordered list of listed buffers. Each strip selects the buffer its own window displays. Choosing a file targets that window only. Drag a file tab to reorder it in every strip (or use Move Left and Move Right in its menu). Pull it off the strip and drop it on another split to show the file there, or on the workspace bar to open it in a new workspace (**Open in New Workspace** in its menu does the same when the bar is hidden); the target lights up while you carry it. Hold a dragged tab at either end of a strip that has more tabs than fit, and it scrolls. Neovim has no buffer order, so PicoVim keeps this one inside Neovim for its strips; `:bnext` and buffer numbers are unchanged, and new files join at the end. Unlisted plugin windows need no synthetic tab. Multiple views share edits and may have different cursors and scroll positions.
- **Compatibility** takes priority over custom chrome. Keep a mode with Neovim's own tabline, message area, command line, popup menu and composited grid. Never rewrite a user's options or configuration files to make a native component work.

These follow Neovim's [window and buffer model](https://neovim.io/doc/user/windows/) and [tabpage model](https://neovim.io/doc/user/tabpage/). Normal launch leaves presentation to Neovim. Opt into the workspace bar with `--workspaces` or both bars with `--tabs`. A custom `tabline` takes precedence. Use `--no-tabs` to disable observation entirely. See [layout fallbacks](architecture.md#native-strips).

**Close Workspace** requests a non-forced `:tabclose`. PicoVim refuses the last tabpage and a workspace containing the last visible view of a modified buffer. If another workspace still shows that buffer, Neovim decides whether the close succeeds. A workspace's modified dot reflects buffers displayed there. Hidden edits still count at application quit.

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
| ⇧⌘N | Open another window with its own Neovim, in the front window's folder and environment. |
| ⌘+ / ⌘− / ⌘0, pinch | Zoom the front window's font by a point, or reset it. The text scales smoothly from its old size and Neovim's grid resizes to fit. A trackpad pinch zooms a point per step. |
| ⌘B | Show the [sidebar](#sidebar) and focus it; press again to hide it. **View ▸ Files** and **View ▸ Outline** pick a tab. |
| ⇧⌘P | Open the [command palette](#command-palette). Also in **View ▸ Command Palette…**. |
| ⌃⌘G | [Source Control](#source-control-and-debugging). |
| ⌘P | [Go to File](#go-to-file-and-find-in-files): fuzzy-open a file under the working directory. ⌘Return opens it in a split. |
| ⇧⌘O / ⌘T | [Go to Symbol](#language-server) in the file or across the project. |
| ⌘. / ⌥⌘R | [Code Actions and Rename](#language-server) at the cursor. |
| ⇧⌘R / ⌃⌘H | [Find References and Call Hierarchy](#language-server) for the symbol at the cursor. |
| ⇧⌘F | [Find in Files](#go-to-file-and-find-in-files) across the working directory. |
| ⌘F, ⌥⌘F | [Find, or find and replace](#find-bar), in the current window. ⌘G and ⇧⌘G go to the next and previous match. |
| ⇧⌘M | Open [Problems](#problems). Also in **View ▸ Problems…**. |
| ⌥⌘N | Open the [notification history](#notifications-and-progress). Also in **View ▸ Notifications…**. |
| ⇧⌘X | Open [Packages](#packages). Also in **View ▸ Packages…** and the palette. |
| ⌃⌘F / ⌘, | Enter full screen, or open Settings. |

Quit closes windows one at a time through the same protected path. The first refusal stops it and leaves that window and any remaining windows open. Windows already closed stay closed.

Return to an editing mode before using file, selection or history commands from a terminal or prompt. Read-only buffers reject native changes. Neovim commands and the user's own mappings remain available.

## Opening files

Each window owns one `nvim --embed`. The title bar follows Neovim's current buffer, and keeps the file's name while a floating picker or prompt such as Telescope, Lazy or Mason has focus: its name, its folder, a proxy icon for real files and the edited dot while it is modified. Terminals and unnamed buffers show Neovim's working directory. With `:set title`, Neovim's own `titlestring` replaces the name. Files a window enters, and folders opened from Finder or `picovim`, appear in **File ▸ Open Recent**, which opens them in a new window. A new window reopens where the last one closed, unless that display is gone.

- **Terminal.** `picovim [options] [file ...]` opens a window in the running app, or starts it. Relative paths and Neovim's working directory follow the shell. The shell's environment reaches Neovim, including virtualenv, direnv or version manager changes. `+N`, `+/pattern`, `+cmd`, `-c cmd`, `-o`, `-O`, `-p`, `-d`, `-R` and `--` work as in Neovim. A single folder becomes the working directory. `--wait` (or `-f`) returns when the window closes, with Neovim's exit status, so `:cq` aborts a commit. `picovim --help` lists the rest.
- **Finder and the Dock.** PicoVim registers as an alternate editor for text, source and folders. It never claims the default. The folder of the first file becomes the working directory. Settings choose a new window or the front window. A Finder or Dock launch inherits launchd's minimal environment, so PicoVim reads `PATH` and other variables once from an interactive login shell (`$SHELL -l -i`), allowing up to 10 seconds. Turn this off in Settings if the shell profile misbehaves without a terminal, or leave out interactive files such as `.zshrc` when `PATH` is set in `.zprofile`; on a heavy `.zshrc` that saves seconds per launch. The capture begins before AppKit starts, and Neovim starts as soon as it is done.
- **Dropping.** Drop files on a window and they open in the split under the pointer (its file strip counts), the last one shown and the rest as file tabs; hold Option to open them in a new split beside it, or Shift to insert their paths at the cursor instead, quoted as a shell needs, as a terminal does. The split lights up as you drag. Folders dropped open in a new window of their own, which reopens that folder's last session. Paths reach Neovim through `fnameescape`, so names with spaces, `%`, `#` or `$` open as written. Switch it off in **Settings ▸ Native UI**.
- **Links.** ⌘-click a URL or a path in the grid, with an optional `:line:col` as grep and compilers print it, in a file, quickfix, a terminal or messages. URLs open through `vim.ui.open`, so a configuration that overrides it decides. Files open in the clicked window, or in the last normal window when the click was in a terminal or float. A `<D-LeftMouse>` mapping of yours runs instead, and a word that names no file is an ordinary click. Other apps can link in with `picovim://open?url=file:///path&line=12&column=5`, TextMate's `txmt://` form: only existing files open, and PicoVim asks first when macOS marks the file as downloaded.
- **Services.** **New PicoVim Buffer With Selection** takes selected text from any app into a new unnamed buffer; **New PicoVim Window Here** opens a folder selected in Finder in a new window.
- **Profiles.** `--profile NAME` or **File ▸ New Window With Profile** starts the window's Neovim with `NVIM_APPNAME=NAME`, so it loads `~/.config/NAME` instead of `~/.config/nvim`: a minimal setup in one window and your full one in another. The menu lists folders in the config directory that hold an `init.lua` or `init.vim`. **New Window** keeps the front window's profile, and the subtitle names it. A profile window doesn't reopen folder sessions.
- **Attaching.** `--server ADDRESS` or **File ▸ Connect to Neovim** attaches a window to a Neovim that is already running with `nvim --listen ADDRESS`: a socket path, or `host:port`. The menu lists Neovims running on this Mac (every Neovim listens on a default socket), by folder and process, leaving out PicoVim's own. For another computer, run `nvim --headless --listen localhost:6666` there and forward the port with `ssh -L 6666:localhost:6666`, rather than listening on a public address: Neovim's server has no password. Closing the window detaches and leaves Neovim running; `:qa` in it quits Neovim and closes the window. Another UI already attached keeps working, and Neovim sizes its grid to the smallest. Files and Neovim options can't be given with `--server`.
- **Neovim discovery.** `PICOVIM_NVIM`, then the Settings path, then `PATH`, Homebrew, MacPorts, `~/.local/bin`, `~/.local/share/bob/nvim-bin`, `~/bin` and Nix profiles. If none works, the error sheet offers **Choose Neovim…**, which saves the choice and reopens the window.

PicoVim refuses Neovim options that would replace the embedded UI, such as `--headless`, `--listen`, `-es` or `--remote`.

## Drawing and appearance

- **Box drawing.** Lines, corners, double, dashed and rounded lines, blocks, shades and Powerline separators are drawn as shapes in whole device pixels rather than taken from the font, so borders, tree guides and statusline arrows join across cells and rows at any `'linespace'`.
- **Light and dark.** Each window tells Neovim whether macOS is in dark mode, as a terminal's colours tell terminal Neovim: `g:picovim_appearance` is `dark` or `light`, `User PicoVimAppearance` fires on every change, and `'background'` follows by Neovim's own rule, only while nothing but this automatic detection has set it. A configuration or colorscheme that sets `'background'` keeps its choice.
- **Pointer.** Typing hides the pointer until the mouse moves, while Neovim's `'mousehide'` is on (its default).
- **Ligatures.** **Settings ▸ Appearance ▸ Ligatures** joins sequences such as `->`, `!=` and `>=` in fonts that have ligatures (Fira Code, JetBrains Mono, Iosevka). Every glyph stays in the column of the character it starts at, so a ligature never moves later text off Neovim's grid. Off by default.
- **Smooth scrolling.** **Settings ▸ Cursor ▸ Smooth scrolling** eases a window's text into place over 150 ms whenever Neovim scrolls it, with the rows that left filling the gap. A scroll that arrives mid-animation carries on from it, so a held key glides; while an effect needs the whole grid drawn at once, it starts afresh. Off by default, and off under Reduce Motion.
- **Particles.** **Settings ▸ Cursor ▸ Particles** draws railgun sparks, a torpedo burst, pixie dust or a ripple in the cursor's colour when it jumps further than a cell or so; typing spawns nothing. None by default, and none under Reduce Motion.
- **Shine on copy.** A band of light sweeps once across text as it is yanked or copied with ⌘C, over a glow that fades in about half a second. It follows exactly what was copied: words, lines, blocks, wrapped lines and closed folds. Deletes and the black hole register show nothing. **Settings ▸ Cursor ▸ Copying** turns it off; Reduce Motion does too, and it steps aside for tiny-glimmer.nvim.
- **Separate windows (experimental).** **Settings ▸ Cursor ▸ Windows ▸ Draw each Neovim window separately** (or `PICOVIM_MULTIGRID=1`) has new windows receive each Neovim window, float, completion menu and the message area as its own grid and compose them itself, which effects need to know where windows are. What you see is the same as before, cell for cell. With it on, **Shadows under floating windows** casts a soft shadow from plugin pop-ups, hover and completion menus onto the text around them; **Blur behind see-through floats** shows what lies beneath a float with `winblend` or `pumblend` frosted, under the float's tinted background and crisp text; and **Animate splits** slides and stretches each window to its new place over 180 ms when a split opens, closes or is resized. Each split's file strip, breadcrumbs, scrollbar and fold triangles ride along with it. Scrollbars also follow scrolling straight from Neovim's own reports instead of a short delay later. Strips folding away while a pop-up is open move windows at once rather than sliding them. Animations stop under Reduce Motion.
- **Window tabs.** **Settings ▸ General ▸ Open new windows as tabs of the front window** lets PicoVim windows share one macOS tab bar (Window ▸ Merge All Windows, the tab bar's + button). PicoVim's own tab bar and file strips are unchanged inside each window.
- **Frame times.** **View ▸ Show Frame Times** shows how long each draw of the grid takes on the CPU (latest, median, 95th percentile), draws per second, and the last 240 draws as bars against the display's refresh interval.

## Command palette

The palette and the other panels, such as Go to File, Problems and Packages, open in the centre of the window. The palette keeps its search field in place as its list shortens.

⇧⌘P opens a search field over the front window. Type to filter, ↑↓ to choose, Return to run, Escape or a click elsewhere to close. Matching is fuzzy and favours word starts, so `lsy` finds **Lazy: Sync Plugins**.

- **PicoVim.** Every enabled menu command (Settings, New Window, zoom, full screen, Open Recent files and so on), plus New, Next, Previous and Close Workspace.
- **Neovim.** Edit Neovim Config (`$MYVIMRC`), Browse Config Folder, Find File in Config (with Telescope), Reveal Config in Finder, Check Health, Show Messages, LSP Status and Version.
- **Plugins.** Shown only when installed: lazy.nvim (open, sync, update, check, clean, profile, health), Mason, packer.nvim, paq, Neovim 0.12's `vim.pack` and Treesitter parser updates.
- **Your commands and mappings.** Every user command and normal-mode mapping. Mappings with a `desc` read by their description.
- **Any Ex command.** Start with `:` to run a command line. Neovim's own completion fills the list and Tab accepts the chosen line.

Commands run as if typed. Errors appear as one line in Neovim's message area.

## Source Control and debugging

⌃⌘G opens Source Control for the repository holding Neovim's working directory: the branch and its tracking state, then merge conflicts, staged changes, changes and untracked files. Each file shows how many lines it adds and removes. The first file's diff is open; Return or a click on the triangle opens or folds any other in place (staged files against HEAD, others against the index), in Neovim's own syntax colours. Only what really changed is red or green: code that moved, or was only indented again, is grey where it was and pale green where it is now. ⌘Return compares the file in Vim's diff mode instead, through gitsigns when you set it up; a double click opens it. Space or the context menu stages and unstages.

↓ goes on into an open diff, one change at a time: Space then stages (or unstages) just that change and moves to the next, and ⌘⌫ discards it. ⇧↑ and ⇧↓, or a click, drag or ⇧-click on the lines, pick single lines instead; a click left of the text takes the whole change. What is highlighted is what is acted on. If the file changed after its diff was listed, nothing is done. Files are listed most important first: code, settings, documents, then tests, fixtures and generated files (named in grey), each by how much changed. **Important Files First** in the context menu turns that off.

 Write the message in the box, a summary line then details (Return starts a new line, and a counter turns orange past 50 characters and red past 72), and press ⌘Return or **Commit** to commit what is staged. Tick **Amend** to replace the last commit instead: its message fills the box to edit. Git's hooks run as usual. **Discard Changes…** (⌘⌫) asks, then takes a file back to its staged or committed version; a copy with your changes goes to the Trash, as does an untracked file. **History** lists the latest 300 commits with author, age and branch names, after your upstream's commits you have **Not Pulled** and those **Not Pushed** (without an upstream, those no remote has). Both are as of the last fetch, whose age is shown: PicoVim never fetches, so run `git fetch` for the latest. Return opens a commit's diff in place, ⌘Return shows it in Neovim, as fugitive's commit view when fugitive is loaded and otherwise `git show` in a read-only buffer, and ⌘C copies its hash. Git reads files on disk, so write unsaved buffers first. When gitsigns.nvim is loaded, buttons step between hunks and stage, reset, preview or blame them through gitsigns itself.

Renaming a symbol (⌥⌘R, or your own mapping that calls `vim.lsp.buf.rename`) edits the name in place: a field in the editor's font opens over the word. Return renames, Escape or clicking elsewhere cancels.

**View ▸ Language Servers…** (⌃⌘L) lists the language servers Neovim is running, the current file's first, with their state, project folder, files and what each can do. ⌘R restarts the selected server for the same files, ⌘⌫ stops it, and ⌘L opens Neovim's LSP log.

**Edit ▸ Show Quick Info** (⌃⌘I) shows what is known about the cursor's position in one popover: the diagnostics there with their source and code, the signature of the call you are in with the current parameter in bold, and the language server's documentation, formatted. **Quick Fixes…** offers the server's code actions. It opens only when you ask, so `K` and plugins such as noice or lsp_signature work as before.

With file strips on, the right end of each split's strip shows that file's encoding, line endings, indentation and language. Click one to change it: save or reopen in another encoding, switch between LF and CRLF, indent with spaces or tabs at another width, or pick the language (**Other…** lists every language Neovim knows). The encoding gives way first when a split is narrow.

Three switches in **Settings ▸ Native UI** give Neovim's own command line and messages a native look; the first two start on. **Native command line** shows `:` commands, searches and `input()` prompts in a field in the centre of the window; typing, history, completion and live search previews work as in Neovim. **Native messages** shows messages and errors as a toast at the top right, which changes in place as new ones arrive (click it for all of Neovim's messages), opens long output and **View ▸ Messages** in a panel (Escape closes it), and never asks you to press Enter; only what one action wrote counts as long, so repeated undos stay a toast. With the native status bar on, the mode, pending keys and `recording @q` show in the current split's bar, unless lualine already shows the mode; if a command you started finishes while PicoVim is in the background, a notification says so. **Prompts as dialogs** starts off and turns questions such as "Save changes?" and the swap-file warning into a sheet with a button for each answer. With noice installed, noice keeps doing all of this.

**View ▸ Debugger…** (⇧⌘Y) shows nvim-dap's session in five lists. **Variables** are the current frame's (→ or Return expands a table or object, ← folds it, `e` changes a value where the debugger allows it, ⌘C copies one). **Watches** are expressions you type, evaluated at every stop and kept while the window is open; ⌫ removes one. **Breakpoints** are listed even without a session: Return goes to one, ⌫ removes it, ⌥⌫ removes all, and the field below sets the condition it stops on; one the debugger refused is hollow and says why. **Call Stack**: Return on a frame jumps there and shows its variables, as nvim-dap's own frames list does. **Console** mirrors nvim-dap's and runs what you type, `.help` included. It refreshes after each step. If nvim-dap-ui's panels are open, it says they show the same.

While an nvim-dap session runs, a small bar at the top offers continue or pause, step over, into and out, restart and stop, with the configuration's name and why it paused. It calls nvim-dap directly and claims no keys, so your F-key mappings and nvim-dap-ui keep working.

## Sidebar

⌘B opens a sidebar at the window's left edge and puts the keyboard there. Neovim gives up the columns it covers, so nothing is drawn underneath and mouse positions stay exact; drag the sidebar's right edge to change its width, which every window shares and PicoVim remembers. ⌘B again while the sidebar has focus hides it; while the editor has focus, it moves focus back to the sidebar. Escape returns to the editor and leaves the sidebar open. Tab switches between the two tabs.

**Files** lists Neovim's working directory as Go to File does, so `.gitignore` applies, folders first in Finder order. Changed files and the folders holding them take Git's colours and letters (M modified, U untracked, A added, S staged, ! conflict), refreshed when you save and when the window comes forward. The current file is bold and revealed as you move between buffers, and the list follows `:cd`. Arrow keys move and → and ← open and close folders. Return opens a file with `:edit` and moves to the editor; ⌥Return or ⌘Return opens it with `:vsplit`; Space or a click opens it and keeps the sidebar focused. Right-click for **New File…** (type `a/b.txt` to make folders; the file is written on `:w`), **Rename or Move…**, **Move to Trash…** (asks first; ⌘⌫ too), **Reveal in Finder**, **Copy Path** and **Refresh**. A rename, move or trash is refused while a buffer under that path has unsaved changes, so an edit is never lost; after a move, open buffers follow the file and keep their windows.

**Outline** shows the current file's symbols from its language server, nested, and highlights the innermost one around the cursor as you move. It refreshes when you change buffer, pause typing or a server attaches. Return jumps to a symbol and moves to the editor; Space or a click jumps and keeps the sidebar focused.

With per-window file strips (Tabs set to one strip per window), the current window's strip ends in **breadcrumbs**: the symbol path at the cursor, such as `Point › x`, kept current as you move. Click a part for a menu of the symbols beside it; choosing one jumps there. When space is short the outer parts shrink first. A window with its own `winbar`, as nvim-navic, barbecue and dropbar set, has no file strip and so no breadcrumbs. Breadcrumbs read symbols when you change buffer or pause editing outside Insert mode, never while you type.

In a Markdown file without a language server, the Outline, Go to Symbol and breadcrumbs show its headings (**Markdown headings in Outline** in Settings ▸ Native UI).

nvim-tree, Neo-tree and aerial keep working in the grid. Switch the sidebar off in **Settings ▸ Native UI** and ⌘B goes to your own mapping.

## Oil

A folder opened with oil.nvim shows as a native list: a file icon, the name, a link's target, and your own Oil columns at the right. The keyboard still goes to Oil, so `j`, `/`, Return, `-` and your mappings work as before, and the selected row is Neovim's cursor. A click selects and a double-click opens. In Insert or Visual mode, or with unsaved changes, Oil's own text returns so you can edit names; the list comes back after `:w` or undo. While Oil reads a slow folder, or waits for macOS's permission prompt, a spinner replaces its text bar. Oil's floating and preview windows, and a window with 'wrap' on, stay in the grid. Switch off **Oil file list** in **Settings ▸ Native UI** to have Oil draw everything.

## Scrollbar

Click a Git mark (the thin coloured line at the bar's left edge) to see that change in a popover: the lines removed in red and added in green, with **Stage** and **Reset** run through gitsigns, and **Go to Change** (Return) to put the cursor there. Reset changes the buffer, so `u` brings the lines back.

Each window has a thin scrollbar over its right edge. The thumb shows the part of the buffer in view and a line marks the cursor. Beside it, three lanes mark Git hunks (green added, orange changed, red deleted, when gitsigns is loaded), search matches while `hlsearch` shows them (yellow, up to 2000), and diagnostics (red errors, orange warnings, blue information, grey hints). Drag the thumb to scroll, or click the track to centre the view there; the cursor moves into view as it does with the mouse wheel. Narrow or very short windows and floats get none. With satellite.nvim, nvim-scrollbar or nvim-scrollview loaded, PicoVim draws nothing and theirs shows; switch it off in **Settings ▸ Native UI** too.

## Folding gutter

Wherever a window has folds (Tree-sitter, LSP, indent, syntax, markers or ones you made with `zf`), a triangle sits beside each fold's first line: pointing down while it is open, right while it is closed. Click it to close or open that fold, as `zc` and `zo` do; Option-click closes or opens the folds inside it too. Neovim still decides where folds are, so everything that changes them (`zR`, `zM`, `foldlevel`, a plugin) moves the triangles with it. PicoVim sets `'foldcolumn'` to 1 in windows that have a fold and puts it back when you switch the gutter off. Windows where you set `'foldcolumn'` or `'statuscolumn'` yourself (statuscol.nvim, for example) keep their own column. Switch it off in **Settings ▸ Native UI**.

## Code-action lightbulb

When a language server offers code actions on the cursor's line, a small lightbulb appears at the line's left edge after you pause. Click it, or press ⌘., for the actions. It asks once per pause on a new line or after a change, never twice for the same state, and goes away when you move to another line or start typing. With nvim-lightbulb loaded, PicoVim draws nothing and that plugin's bulb shows. Switch it off in **Settings ▸ Native UI**.

## Sticky scope header

Off by default. Turn on **Sticky scope header** in **Settings ▸ Native UI** and each split whose file has a Tree-sitter parser shows, over its first rows, the functions, classes and other definitions its top line sits inside: outermost first, at most three, in the editor's font. Click a line to jump there; `Ctrl-O` takes you back. The header never reaches the cursor's row. With nvim-treesitter-context loaded, PicoVim draws nothing.

## Indent guides

Off by default. **Indent guides** in **Settings ▸ Native UI** draws a thin line at each indent level, one per `'shiftwidth'`, without taking any columns. Blank lines inside a block keep its guides. Guides are drawn only on blank cells, so they never cross text, and never over a float or the completion menu. Closed folds get none. With indent-blankline loaded, PicoVim draws nothing.

## Colour previews

Off by default. With **Colour previews** on, a bar in the colour runs under every hex colour on screen (`#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`), and under CSS colour names in CSS, SCSS, Less, HTML, Vue, Svelte and Astro files. ⌘-click a colour to open the Mac colour panel on it. Each change is written back in the text's own style: `#rgb` grows to `#rrggbb`, alpha and letter case are kept, and a name becomes hex. A whole pick is one `u`. If the text changes under the panel, it stops editing. With nvim-colorizer or mini.hipatterns loaded, PicoVim draws nothing.

## Native status bar

Off by default, and only with lualine. With **Native status bar** on, each status line is drawn natively over its own row. lualine's coloured sections become rounded segments in its colours, and the rest is plain text in the system font. Click the encoding, line endings or language for the same menus as the file strip. Other clicks go through to Neovim, so you can still drag a status line. PicoVim reads back the line lualine already drew and changes no option, so the row stays a status line rather than becoming text.


## Diagnostic callouts

Off by default. With **Diagnostic callouts** on, each line with diagnostics gets a rounded note after its text, as Xcode shows them: the symbol and first line of its most severe message, how many more there are, in your colour scheme's colour for that severity. Click a note for every message on the line with its source and code. Notes keep clear of text, other plugins' end-of-line text, floats and the completion menu, and hide while you type in Insert mode. They move with their lines as you edit, before the language server or linter reports again, and hide when you switch diagnostics off. If you turn on Neovim's own virtual text or virtual lines, or load lsp_lines or tiny-inline-diagnostic, PicoVim draws nothing.

## Minimap

Off by default. With **Minimap** on, each file window wide and tall enough shows the shape of its whole file beside the scrollbar, with the part in view and the cursor's line marked. Click or drag on it to scroll there. It appears only where the lines in view leave room, so it never covers text. With neominimap or mini.map loaded, PicoVim draws nothing.

## Tests

With neotest set up, **View ▸ Tests…** (⌃⌘T) lists your tests by folder, file and group, each with its result. Return runs the selection, ⌘R runs them all, ⌘. stops, ⌘O shows a test's output, and a double-click goes to the test. The header counts passed, failed, skipped and running tests. neotest finds and runs everything, so its adapters and settings apply; a test shows its result once its file is open.

## Terminal drawer

**View ▸ Terminal** (⌃\`) opens a terminal along the bottom of the window and hides it again, with the shell still running; **New Terminal** (⌃⇧\`) starts another. The terminals are Neovim's own, so your shell, keys and colours work as usual. They are unlisted, so `:bnext` and the file strips pass over them. A bar over the drawer's status line has a tab for each terminal and buttons to start, close or hide one. With toggleterm installed, ⌃\` is toggleterm's own toggle.
## Reopening a folder

Open a folder with no files (`picovim ~/Code/app`, `picovim --cwd ~/Code/app`, a folder from Finder, or `picovim` in a terminal inside it) and PicoVim reopens the files, splits and tabs you had there last time, then says how many files it reopened. It saves them as Neovim quits, one session per folder, in `~/Library/Application Support/PicoVim/Sessions`; quitting with no files open removes it. Opening files, or passing `-c` or `+cmd`, never reopens anything, and neither does a window where you already opened or changed something. Sessions keep files, windows, tabs, folds and the folder, never options or variables, so your configuration always wins. A start-up dashboard (alpha, dashboard-nvim, Snacks) gives way to the session.

With persistence.nvim, auto-session, possession or mini.sessions installed, or a `SessionLoadPost` autocommand of your own (outside any augroup), PicoVim leaves sessions to them. Switch it off in **Settings ▸ Native UI**.

## Format Document

⌥⇧⌘F (**Edit ▸ Format Document**) formats the current file with what you set up: conform.nvim when it is loaded, using your formatters and its own fallback to the language server, otherwise an attached language server that can format. The view stays where it was, and `u` undoes the whole format. With neither, PicoVim says so instead of guessing. Turn it off in **Settings ▸ Native UI** to give ⌥⇧⌘F to your mappings.

## Undo history

⌥⌘Z (**Edit ▸ Undo History…**) lists every state of the current file's undo history, newest first, back to **Original**: changes you undid and then replaced are kept too, dimmed as an undone branch, and each row says how long ago it was and whether you saved it there. Move through the list with the arrow keys and the file follows, through Neovim's own `:undo`, so you see each state; Return or a double-click keeps the one you are on, and Escape goes back to where you were. `u` and Ctrl-R carry on from wherever you stop. undotree and vim-mundo keep working beside it. Turn it off in **Settings ▸ Native UI** to give ⌥⌘Z to your mappings.

## Right-click menu

A right-click shows Neovim's own right-click menu as a Mac menu: Neovim's defaults (Paste, Select All, Go to definition, diagnostics and so on), plus any items you or your plugins added with `:amenu PopUp.…`, enabled and hidden as Neovim decides for that spot. On a misspelled word with `spell` on, Neovim's suggestions come first, then **Learn Spelling** (`zg`) and **Ignore Spelling** (`zG`). With a language server attached, **Find References**, **Rename Symbol…** and **Code Actions…** follow. The cursor moves to the click first, as `mousemodel=popup_setpos` does, unless you clicked inside the selection, which then stays for the item you choose.

The click goes to Neovim instead when `mousemodel` is `extend`, when you mapped `<RightMouse>`, or when you hold a modifier key. Turn the menu off in **Settings ▸ Native UI** to give every right-click back to Neovim.

## Line blame

Inside a Git repository the title bar shows who last changed the line under the cursor, for example "You · 3 days ago · Fix the parser", or "Not committed yet". Hover for the commit, author and date; click for the commit's message and changed files. PicoVim blames each saved file once and reads it again only when the file changes on disk, so moving the cursor costs nothing. A buffer with unsaved changes shows no blame until it is written, because its line numbers no longer match the file. Files over 2 MB are skipped. With gitsigns' `current_line_blame` or git-blame.nvim on, PicoVim shows nothing. Switch it off in **Settings ▸ Native UI**.

## Markdown preview

**View ▸ Markdown Preview** (⇧⌘V) opens a rendered preview of the current Markdown file at the right of the window; Neovim gives up the columns, as with the sidebar. It follows the editor: typing updates it a moment after you pause, and scrolling the editor brings the matching heading or paragraph to the top. Switching to a file of another type keeps the last Markdown file in view. Headings, emphasis, code, quotes, lists and task lists, tables, rules and local images are drawn natively; remote images show their description and are never downloaded. Web and mail links open in their apps, links to local files open them in Neovim, and `#heading` links scroll the preview. Drag its left edge to resize it; the width is remembered. Files over 20 000 lines show their beginning. Switch it off in **Settings ▸ Native UI**, which returns ⇧⌘V to your mappings.

The same panel previews **HTML** buffers as a web page, reloading as you type and keeping its scroll position. The page's own scripts never run and it keeps no website data; its styles and images load. Links leave the panel as Markdown's do, and only the page and its own `#anchors` load inside it.

## Go to File and Find in Files

⌘P lists the files under Neovim's working directory, as `rg --files` or `git ls-files` sees them, so `.gitignore` applies; without either, PicoVim walks the folder and skips hidden, dependency and build folders. Open buffers and `v:oldfiles` come first. Type any characters of the path in order: file names, word starts and runs rank highest, and a slash matches across folders. Return opens the file with `:edit`, ⌘Return with `:vsplit`. The list is reused for a minute, so ⌘P opens at once.

⇧⌘F searches every file with ripgrep (or `git grep` or `grep`), in PicoVim's own process so Neovim never waits. Results arrive grouped by file with the match highlighted, at most 5000; type to refine (searches restart 180 ms after the last key and cancel the previous one). Case follows your `ignorecase` and `smartcase` unless **Aa** is on; **ab** is whole words, **.\*** a ripgrep regular expression, and **Files to include** takes globs such as `*.lua, src`. Return opens a match at its line and column. **Open in Quickfix** gives the results to Neovim for `:cnext`, `:cdo` and friends.

**Replace All** (literal text only) asks first, then changes the matching lines through `:cdo` in Neovim. Every change stays in a modified, unsaved buffer with its own undo, so you review and `:wa` when ready; nothing is written behind your back. A visual selection on one line seeds both searches.

## Language server

These use Neovim's built-in LSP client, so they work with whatever servers your configuration starts (lspconfig, mason or `vim.lsp.enable`).

⇧⌘O opens the current file's outline: every symbol the server reports, nested under its parent, with its kind and detail. Type to filter. ⌘T searches symbols across the project, asking the server as you type. Return jumps through Neovim's own LSP handling, so `<C-o>` comes back. If no attached server offers symbols, the panel says so.

⇧⌘R lists every use of the symbol under the cursor, grouped by file with the line's text and the use highlighted; the current file comes first. Type to narrow by file or text. Return jumps there, and **Open in Quickfix** hands the list to Neovim. ⌃⌘H shows the call hierarchy of the function at the cursor: its callers, or with Tab or the **Callees** button, the functions it calls. → or a click on the arrow asks the server for the next level. Return on a caller opens the line where it makes the call; on a callee, its definition. Right-click for the other one. If your server does not support one direction (some clangd versions list only callers), the tree says so.

⌘. runs `vim.lsp.buf.code_action()` and ⌥⌘R runs `vim.lsp.buf.rename()`, exactly as a mapping of yours would. When they ask a question, PicoVim answers natively: a menu at the cursor for a short list (1 to 9 pick), a filterable list for a long one, and a field under the cursor for the new name. Escape or clicking away cancels. The same native menu and field serve any plugin that calls `vim.ui.select` or `vim.ui.input`, unless you installed dressing.nvim, Snacks or telescope-ui-select, which keep their own.

Each piece can be turned off in **Settings ▸ Native UI**: the sidebar, breadcrumbs, the scrollbar, reopening sessions, Go to Symbol, Find References and Call Hierarchy, Code Actions and Rename, and Native menus for `vim.ui`. Off, the keys go to your own mappings and Neovim's prompts draw in the grid.

## Find bar

⌘F opens a find bar at the top right; ⌥⌘F opens it with Replace. It starts with a one-line Visual selection, or the last search. As you type, Neovim searches from where the bar opened, highlights matches and shows "3 of 17". Return or ⌘G goes to the next match, Shift-Return or ⇧⌘G to the previous; Escape closes the bar and leaves the cursor on the match.

The text is literal by default; **.\*** makes it a Vim regular expression, **ab** matches whole words and **Aa** matches case exactly. Without **Aa** your `ignorecase` and `smartcase` decide. The search goes into `@/` and the search history, so `n`, `N`, `:s//…/` and `hlsearch` carry on after the bar closes, exactly as after `/`. With `hlsearch` off, PicoVim highlights matches only while the bar is open.

**Replace** changes the match under the cursor and moves on. **All** runs one `:%s` (respecting `gdefault`), so a single `u` undoes it. In literal mode the replacement is inserted as typed; in regex mode `\1` and `&` work as in `:s`. Switch the bar off in **Settings ▸ Native UI** and ⌘F, ⌥⌘F and ⌘G go to your own mappings.

## which-key

With which-key installed, the keys that can follow your leader (or any which-key trigger) appear in a panel at the bottom of the window instead of which-key's own popup: the keys typed so far, then each key and what it does, groups in purple. Keep typing as usual, or click an entry to type its keys; clicking a group opens it. which-key still reads every key, so Escape, Backspace, its delay, presets, filters and your own `wk.add` groups work as before. Long lists are cut to fit the window, where which-key's popup would scroll. Switch the panel off in **Settings ▸ Native UI** and which-key's popup comes back.

## Pickers

When Telescope or Snacks opens a picker, such as `find_files`, `live_grep` or `Snacks.picker.files()`, PicoVim shows it as a Mac panel: a search field, the results and the plugin's preview beside them. Type to filter, use the arrow keys or click to move, and press Return to open; the plugin still does the searching, sorting and opening, so your settings and mappings, such as Control-V for a split, work as before. Escape goes to the plugin too, so it closes the way your mappings say. Switch **Native pickers** off in Settings ▸ Native UI to see pickers in the grid again. fzf-lua always draws in the grid: its results live in the `fzf` program, which Neovim cannot read.

## Recent files and jumps

Hold Control and press Tab to see where you have been: your open files with the most recent first, files from earlier sessions (`v:oldfiles`), then the jump list. Keep holding Control and press Tab to move down, or ⇧Tab to move up; let go to open. The file you were in before is selected first, so a quick ⌃Tab flips between two files. A jump goes back or forward through Neovim's own jump list, as `Ctrl-O` and `Ctrl-I` would. If you mapped `<C-Tab>` yourself, or you are not in Normal mode, the key goes to Neovim instead. **View ▸ Recent Files and Jumps** opens it with the mouse. Switch it off in Settings ▸ Native UI to give ⌃Tab back to Neovim.

## Marks and registers

**Edit ▸ Marks and Registers…** (⌥⌘') shows what `:marks` and `:registers` would, as a list. **Marks** lists the current file's marks with the text on each line, then your global marks (A–Z and the numbered ones) with their files. Return jumps there, as `` `a `` would, so the jump list works as usual; Delete removes a mark. **Registers** lists every register that holds something, with how many lines; Return puts it after the cursor, as `"ap` would, and ⌘C copies it to the Mac clipboard. Switch **Marks and Registers** off in Settings ▸ Native UI to give ⌥⌘' back to Neovim.

## Harpoon

**View ▸ Harpoon…** (⌥⌘P) shows the files you pinned with Harpoon 2, numbered as your own Harpoon mappings number them, with the current file in bold. Press a number, Return or double-click to open one, exactly as `require('harpoon'):list():select(n)` would. Drag a file, or press ⌥↑ and ⌥↓, to reorder; Delete unpins; ⌘D, or **Pin This File**, pins the current file. Harpoon keeps the list, so a new order is the order your `<C-h>`-style mappings use. Switch **Harpoon panel** off in Settings ▸ Native UI to give ⌥⌘P back to Neovim.

## Spelling

**Edit ▸ Spelling…** (⌘;) lists every word Neovim's spell checker flags in the current file, using that window's `'spelllang'`, even if `'spell'` is off (the panel says so). Each word shows its line. Selecting one moves the cursor to it and lists Neovim's suggestions, as `z=` would. **Change** (Return, or a double-click on a suggestion) replaces the word as one change that `u` undoes; if the text has moved since the list was made, it refuses rather than change the wrong word. **Learn Spelling** adds the word to your spell file, as `zg` does, and **Ignore** accepts it until Neovim quits, as `zG` does. Switch **Spelling panel** off in Settings ▸ Native UI to give ⌘; back to Neovim; `]s` and `z=` work as always.

## Problems

⇧⌘M, or a click on the error and warning counts at the right of the title bar, opens Problems: every diagnostic in loaded buffers from `vim.diagnostic` (language servers, linters through nvim-lint or none-ls, Neovim's own Treesitter checks), grouped by file in line order. Toggle errors, warnings, info and hints, narrow to **This File**, or type to filter by message, file, source or code. **Quickfix** shows the current quickfix list in its own order, for `:make`, `:grep` and anything a plugin sent there. **Location List** shows the location list of the window you were editing, such as `:lgrep` results or `vim.diagnostic.setloclist()`, with **Open :lopen** in place of **Open :copen**.

With trouble.nvim loaded, a **Trouble** section appears too. Pick any of Trouble's modes from its menu (diagnostics, symbols, LSP references, quickfix, your own modes) and Problems lists what Trouble would show, in Trouble's order and with your Trouble filters, without opening Trouble's window. Return opens the file there. Modes that ask a language server use the window you were editing.

**TODOs** lists comments such as `TODO:`, `FIXME(sam):` or `NOTE:` in every file under the working directory, found with the same search as Find in Files and respecting `.gitignore`, grouped by file and coloured by how serious the keyword is: FIXME and BUG red, WARN and HACK orange, TODO blue, NOTE and PERF teal. If todo-comments.nvim is loaded, its keywords and colours are used, your own included. Return opens the file at the comment, whether or not it was open.

Arrow keys move, Return or a double-click jumps there through Neovim (`:buffer` and the cursor, `:cc` for quickfix or `:ll` for the location list), so the jump list, `'switchbuf'`-free buffer reuse and folds behave as usual. If a buffer has gone, a warning says so. ⌘C copies `path:line:col: message`. **Send to Quickfix** runs `vim.diagnostic.setqflist()` and **Open :copen** shows Neovim's own window. The counts update at most every 150 ms however often servers publish. Switch Problems off in **Settings ▸ Native UI** to remove the counts and give ⇧⌘M back to Neovim.

## Notifications and progress

Neovim's own `vim.notify` appears as a native toast at the top right instead of in the message line. A multi-line message never waits for Enter, a later message no longer hides an earlier one, and a repeat counts up (×3) instead of stacking. Errors stay 10 seconds, warnings 7 and other notices 4, longer for long text; a pointer resting on a toast holds it. Debug and trace go to the history only. VoiceOver announces warnings and errors.

Progress appears in the title bar beside the window title: a bar when the task reports a percentage, otherwise a spinner, then a tick when it finishes. It comes from Neovim 0.12's progress messages (`vim.pack`, `:checkhealth`, and any plugin using them) and from language servers (`LspProgress`, 0.10 and later). Neovim still prints its own progress line in the message area.

⌥⌘N, a click on a toast or a click on the progress opens the history: every notification this window received, with its time, running tasks above, ⌘C to copy a message, **Clear**, and **Show :messages** for Neovim's own history.

PicoVim stands aside for what you installed: nvim-notify and noice keep `vim.notify`, and fidget and noice keep progress. Turn native notifications off in **Settings ▸ Native UI** to give `vim.notify` back to Neovim; messages then appear in the grid and in `:messages` as usual.

## Packages

⇧⌘X opens a native panel listing what your plugin managers manage. It reads lazy.nvim, Neovim 0.12's `vim.pack` and mason.nvim through their own Lua functions and changes nothing by looking.

- **Plugins.** lazy.nvim and `vim.pack` plugins with their commit and source, and whether each is loaded, loaded on demand, working, failed (with the error on the row) or has an update after a check. Check, Update All, Sync and Clean run lazy.nvim's own commands with its window closed. A row with an update has its own Update button. Update vim.pack appears when `vim.pack` manages something.
- **Tools.** mason.nvim's installed tools with their version, an Update button when mason knows a newer one, and Uninstall. Search finds every tool mason can install; until something is installed, all are listed.
- **Keyboard.** ↑↓ choose, Return updates or installs the chosen row (never uninstalls), ⌘1 and ⌘2 switch section, Escape clears the search and then closes.
- **The managers' own windows stay.** Open :Lazy and Open :Mason close the panel and open the plugin's window. `:Lazy` and `:Mason` work as before.

The list refreshes every 3 seconds, and faster while something is working. Without lazy.nvim or mason the panel says so.

## Settings

**⌘,** opens a settings window with General, Appearance, Cursor and Native UI pages. The search field (⌘F) finds settings on every page by name, note, menu choice or a related word, such as "transparency", and the results work in place. Nothing in it writes Neovim configuration. Only the Terminal and Git switches change files outside PicoVim's own settings.

On the first launch with no saved appearance, PicoVim reads Ghostty's configuration (font, size, style, padding, opacity, blur, theme background and `macos-option-as-alt`) and saves those as its settings. It happens once and only reads files. Without Ghostty the defaults apply: the system monospaced font at 14 pt, 4 pt padding and an opaque window.

| Setting | Effect |
| --- | --- |
| Font and size | Used when `guifont` is empty or unavailable. `guifont` always wins. Applies to open windows. |
| Tabs | Default tab policy for normal windows. Command-line flags win. |
| Command keys | Mac shortcuts or Neovim `<D-…>` mappings. `PICOVIM_COMMAND_KEYS` wins. |
| Neovim | An explicit executable. `PICOVIM_NVIM` wins. |
| Terminal | Links the `picovim` command in `~/.local/bin` to the app in use, or removes that link. A `picovim` that isn't PicoVim's is left alone. Your shell's `PATH` has to include the folder. |
| Git | Sets Git's global `core.editor` to this app with `--wait`; it works without the link. The editor it replaces is kept in Git's configuration as `picovim.previousEditor` and returns when you switch this off. `GIT_EDITOR` wins. Both switches show what is on disk, and work only in the bundled app. |
| Environment | Read the login shell's environment for Finder and Dock launches, with or without interactive files such as `.zshrc`. Later launches start Neovim at once with the well-known variables remembered from last time (`PATH`, `EDITOR`, `JAVA_HOME` and similar) and pass on what changed when the shell answers; values your configuration set stay. If the shell exports a variable PicoVim doesn't know, which could be a secret, nothing is remembered and Neovim waits for the shell. |
| Open files in | A new window or the front window, for Finder opens. |
| Native UI | One switch per native surface (notifications and progress, Packages, and each later one). Off, the surface's menu item and shortcut go away and the key reaches Neovim, so your own mapping or plugin takes over. ⌘ keys reach PicoVim only when one of its menu items owns them, and never when you mapped that key in Neovim. |
| Quit when the last window closes | Otherwise the app stays open with its menus. Clicking the Dock icon opens a window. |
| Held keys | Holding a key repeats it at the system's key-repeat rate, so holding `j` keeps moving down. macOS would otherwise open its accent menu on a held letter and stop repeating. PicoVim changes this for its own process only, without writing to your defaults. Clear **Settings ▸ General ▸ Hold a key to repeat it** to get the accent menu back. |
| Option key | By default Option types special characters and dead keys. Left, right or both Option keys can instead send `<M-x>` to Neovim, as Ghostty's `macos-option-as-alt` does. |
| Weight and padding | The fallback font's weight, and the space around the grid in points. |
| Opacity and blur | Below 100%, cells using Neovim's default background let the desktop show through, optionally blurred. Highlighted cells stay opaque. |
| Background | Drawn where Neovim's `Normal` highlight has no background, for example with transparent.nvim. Reverse video and highlights without their own background use it too. Without it those cells are black. |
| Import from Ghostty | Reads font, size, style, padding, opacity, blur and the theme background from Ghostty's configuration. It only reads files. |
| App icon | Eight colour sets (Ocean, Lagoon, Moss, Honey, Coral, Rose, Iris, Graphite), each light, dark or matching macOS. It changes the Dock icon while PicoVim runs. Finder, Spotlight and the Dock after quitting show the bundle's icon, Ocean in light. |
| Cursor | Animate movement with a trail, its duration and trail length. Shapes and blinking follow `guicursor`. macOS Reduce Motion turns movement off. |

## Closing a visual file tab

**Close File** removes a clean listed file buffer from the shared collection across all strips, keeping the split layout. Handles identify buffers even when labels coincide. The command does not delete files on disk.

1. Re-read Neovim state, including windows on other tabpages. Disable Close File for modified buffers, special buffers, or a buffer visible in any window other than the initiating split. Explain why. Users can switch that split to another buffer, save changes or use their own Neovim commands.
2. If the initiating window displays the target, first switch only that window to another listed file, or to a new empty listed buffer if necessary. Do not close the window.
3. Recheck validity, modification and visibility after autocommands. Only request non-forced deletion of a still-clean, undisplayed target. Stop on any refusal, refresh from Neovim and surface the error. Never implement a per-split hidden-buffer list.

Closing a window or quitting with unsaved changes asks first: **Save** (or **Save All**) writes the files, with a save dialog for one that has no name yet, **Quit Without Saving** (⌘D) discards the changes, and **Cancel** or a save that fails leaves everything open. Quitting asks for each window in turn. Typing `:q` still follows Neovim's own rules. The isolated test harness may explicitly discard its temporary buffers.

## Completion menu

nvim-cmp's menu shows as a native list beside the text: an icon for each kind, the letters you typed in bold and the selected item's documentation, formatted, alongside. Your sources, snippets and mappings still decide everything; a click accepts an item. Neovim's own completion menu, including Tab on the command line, looks the same. cmp's command-line menu and blink.cmp draw their own. **Completion menu** in Settings ▸ Native UI switches it off.

## Zen mode

⌃⌘Z (**View ▸ Zen Mode**) shows the current file alone and centred, without strips, sidebar, status bar or indicators. With zen-mode.nvim, `:ZenMode` opens the same view with the plugin's width and options, and twilight dims the rest if you use it. Close it the same way, with `:q`, or by going to another tab page; your splits come back as they were. **Zen mode** in Settings ▸ Native UI switches it off, and `:ZenMode` then opens the plugin's own windows.

## Plugin commands

Off by default. A key you mapped to a plugin's command opens the plugin, even where PicoVim has a panel for the same thing. With **Plugin commands open PicoVim's panels** on, `:UndotreeToggle` opens Undo History and `:Git` or `:G` without arguments opens Source Control, so your keys for them do too. `:Git` with arguments still goes to fugitive.

## V1 surface

AppKit windows and menus, native keyboard and pointer input, IME, clipboard, correct Unicode typography, highlights and cursors, resize and focus, both tab levels, floating windows, colorscheme-aware chrome, multiple windows, Finder opening, a CLI launcher, minimal preferences, and recoverable lifecycle errors. Accept a feature only after testing it on a Mac with real configurations.

Neovim supplies editing, parsing, terminal buffers, plugins and language servers. V1 excludes a replacement engine, separate LSP management, native plugin rewrites, AI features, a marketplace, remote infrastructure, sync, Chromium and other browser runtimes, and non-Mac GUIs. [Plugin tests](testing.md#plugin-compatibility) cover specific workflows. The [roadmap](roadmap.md) leaves Metal, optional integrations, licensing and release decisions open.
