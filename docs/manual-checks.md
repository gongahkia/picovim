# Manual checks

What the owner still needs to try by hand, through ordinary use of PicoVim on the MacBook. Automated tests and the background automation cover everything else listed in the [handoff](handoff.md). These items need a physical keyboard, a person watching, the owner's real configuration, or an app in the foreground. They are grouped by when they come up in a normal day, not by milestone.

Tick an item when it behaves as expected. When something is off, write one line under [Findings](#findings): what you did, what you expected and what happened. The next session reads this file first and fixes what is listed there. The older, scripted [desktop checklist](macos-acceptance.md#desktop-checklist) still applies; this list covers the work since then and the points it could not reach.

## Launching and everyday editing

- [ ] **Hold a key.** Hold `j` in Normal mode. The cursor keeps moving, with no accent pop-up. In Insert mode, holding a letter repeats it. Turning off "Hold a key to repeat it" in Settings brings the accent menu back.
- [ ] **Option as Meta.** With left Option set as Meta in Settings, press a physical `⌥`-key mapping of yours. The other Option key still types accents.
- [ ] **Typing feel.** Type and scroll for a while in your real setup, next to Ghostty. Nothing should feel slower. Note any visible lag together with the file and plugin involved.
- [ ] **Launch from the Dock or Finder.** Open PicoVim from the Dock, then run `:echo $PATH` and `:terminal` and compare with a terminal. If launching is slow, try Settings ▸ "Include interactive startup files such as .zshrc" off, and check whether your tools are still found.
- [ ] **Launch from a shell.** `picovim file +12` opens at line 12. `git commit` with `picovim --wait` as the editor waits for the window to close.
- [ ] **Insert-mode jump.** An earlier automated session saw the cursor jump to another line once while in Insert mode. Watch for that and note what you had just done.
- [ ] **Menus and clipboard.** Edit ▸ Cut and Paste on a multi-line Visual selection, then Undo.

## Native panels with your real configuration

Each panel can be switched off in Settings ▸ Native UI. Try each one on, then off: with it off, its shortcut should do whatever your own configuration does.

- [ ] **Your mappings win.** With Telescope, fzf-lua or Snacks on `<D-p>`, ⌘P opens your picker even with Go to File on. A `<D-f>` mapping of yours runs on ⌘F.
- [ ] **Go to File (⌘P).** In a real project, recent files come first and `.gitignore`d files are absent. ⌘Return opens a split.
- [ ] **Find in Files (⇧⌘F).** Search a real project, then try **Replace All** on something safe. The changed buffers stay modified and unsaved, and `:wa` or `u` in each buffer behave as usual.
- [ ] **Find bar (⌘F).** "3 of 17" counts, ⌘G and ⇧⌘G step, Replace All is one `u`.
- [ ] **Recent files and jumps.** Open three files and jump around in one (`gg`, `G`, a search). Hold Control, press Tab: the previous file is selected; let go and it opens. Hold Control and press Tab several times to reach the Jump List; let go: the cursor lands there and `Ctrl-O` steps back from it. Map `<C-Tab>` to something in your config: ⌃Tab runs your mapping instead. In Insert mode ⌃Tab reaches Neovim.
- [ ] **Marks and registers.** Set `ma` on one line and `mB` in another file, yank a line with `"ayy`. Press ⌥⌘': Marks shows `'a` with its line text and `'B` with its file. Return on `'B` opens that file there. Registers shows `"a` as 1 line; Return puts it below the cursor; ⌘C copies it. Delete on `'a` removes it.
- [ ] **Spelling (⌘;).** In a Markdown or text file with a few typos, press ⌘;: each word is listed with its line, and selecting one moves the cursor there. Pick a suggestion and press Return: the word changes and one `u` restores it. **Learn Spelling** on a name: it leaves the list and `]s` skips it in later sessions too. With `'spelllang'` set to another language, that language's words are checked. Switch it off: ⌘; reaches a `<D-;>` mapping of yours.
- [ ] **Native Telescope picker.** With Telescope, run `:Telescope find_files`: a panel shows the prompt, the files and a preview. Typing filters; ↑↓ and clicks move the selection and the preview follows; Return opens the file; Control-V opens it in a split if your Telescope does that. Escape (twice if your Telescope enters Normal mode first) closes it. Opening ⌘P while it is up closes the picker too. With Native pickers off, Telescope draws in the grid.
- [ ] **Native Snacks picker.** With Snacks, run `:lua Snacks.picker.files()`: the same panel shows Snacks' results and preview, filtering, moving and Return work, and your Snacks keys (such as `<C-v>`) still act. `:lua Snacks.picker.grep()` updates as you type.
- [ ] **TODOs in Problems.** In a project with `-- TODO: …` and `-- FIXME: …` comments, open Problems (⇧⌘M) and choose **TODOs**: each comment is listed under its file, FIXME red and TODO blue; Return opens a file that was not open, at the comment. With todo-comments set up with a custom keyword, that keyword is listed too.
- [ ] **Problems (⇧⌘M).** The title-bar counts follow your language servers. After `:lua vim.diagnostic.setloclist()`, the **Location List** tab shows the same entries and Return jumps.
- [ ] **Go to Symbol (⇧⌘O, ⌘T).** With your own language servers (lua_ls, a TypeScript or Python server and so on), the outline is nested and filters as you type. ⌘T finds a symbol in another file, and `<C-o>` comes back.
- [ ] **Sidebar (⌘B).** It opens on the left with Neovim narrower (`:set columns?` drops) and nothing hidden under it; dragging its edge resizes it and the width is kept next launch. In a real repository, folders open with → and Return, changed files show their Git letter in colour at the right edge (an automated check could not see the letters, so look closely), the current file is bold and follows `:bnext`, and `:cd` lists the new folder. Return opens and moves to the editor, ⌥Return opens a vertical split, Space previews. Right-click **New File…** with `a/b.txt`, then `:w`: it appears. **Rename or Move…** a file that is open in a split: both windows follow and `:w` writes to the new place; try it with unsaved changes and it refuses. **Move to Trash…** asks, and the file can be put back from the Trash. Escape returns to the editor; ⌘B from the sidebar hides it. Switch it off in Settings and ⌘B reaches your nvim-tree or Neo-tree mapping. The sidebar's colours suit your theme in light and dark.
- [ ] **Outline tab.** With a language server, symbols nest (fields under their struct), the highlight follows the cursor without stealing focus, editing refreshes it after a pause, and Return jumps.
- [ ] **Breadcrumbs.** With Tabs set to one strip per window and a language server, the current window's strip ends in the symbol path at the cursor and follows it; a click on a part lists its siblings and choosing one jumps. In a narrow split the outer parts shrink first and the tabs stay usable. With nvim-navic, barbecue or dropbar installed, PicoVim adds nothing (their `winbar` shows instead). Typing in Insert mode stays smooth in a large file with a slow server.
- [ ] **Scrollbar.** In a long file the thumb tracks scrolling and resizing; dragging it scrolls smoothly and clicking the track jumps; it never hides text you need (it overlaps the last column slightly). Errors, warnings, a highlighted search (`/word`, then `:noh` clears) and gitsigns hunks appear at the right heights in a real repository. Splits each get their own; floats and narrow windows none. With satellite.nvim or nvim-scrollbar installed, only theirs shows. Holding `j` in a 50 000-line file stays smooth.
- [ ] **Scrollbar change popover.** With gitsigns, edit a line in a Git file, then click the orange mark at the scrollbar's left edge: a popover shows the old line in red and the new one in green. Stage: the mark goes and `git diff --cached` shows the line. Make another edit, click its mark, Reset: the line goes back, and `u` restores the edit. Go to Change moves the cursor there. Clicking the bar's right half still scrolls.
- [ ] **Format Document.** In a file with a language server that formats (or with conform.nvim set up), mess up the spacing and press ⌥⇧⌘F: the file is formatted and the view does not jump; `u` undoes it in one step. In a plain text file: a notification says there is no formatter.
- [ ] **Undo history.** Make three edits, undo one, make another, then press ⌥⌘Z: five rows, newest first, the undone one dimmed. Arrow down: the file changes with each row. Escape: the file is back as before. Open it again, pick the dimmed row and press Return: the file shows that branch, and `u` steps back from there.
- [ ] **Right-click menu.** Right-click in a file: a Mac menu with Neovim's items appears and the cursor moves to the click. Paste and Select All work. Select two lines, right-click inside them: Cut and Copy act on the selection; press Escape on the menu and the selection is still there. With `:setlocal spell` on, right-click a misspelled word: suggestions come first and choosing one replaces it. In a file with a language server, Rename Symbol… and Code Actions… open their native panels. `:set mousemodel=extend` and right-click: no menu, the selection extends as in a terminal.
- [ ] **Carrying tabs.** In a window with two splits and `--tabs`, pull a file tab down off its strip: a picture of it follows the pointer. Over the other split it lights up and dropping shows the file there; over its own split nothing lights and nothing happens; over the workspace bar the bar lights and dropping opens a new workspace with that file (no extra empty buffer). Bring it back onto the strip before letting go: it reorders as usual. With more tabs than fit, hold a dragged tab at the strip's right end: the strip scrolls and the tab can be dropped past the first screenful.
- [ ] **Dropping files and folders.** Drag a file from Finder over a two-split window: the split under the pointer lights up, including over its file strip, and the file opens there. Drop three files: the last shows, all three appear as file tabs. Option-drop opens a new split. Drop a file named with spaces and `%`. Drop a folder: a new window opens on it (and reopens its session). Drop while PicoVim is in the background: it comes forward.
- [ ] **Line blame.** In this repository, open a file and move between lines: the title bar's right side shows author, age and summary (your own lines as "You"), without delay after the first. Click it: a popover shows the commit. Edit a line: the blame disappears until you write. A file outside Git shows nothing. With your gitsigns setup and `current_line_blame` on, PicoVim shows nothing. Narrow the window: the blame hides before it would cover the title.
- [ ] **Markdown preview.** Open this repository's README and press ⇧⌘V: the preview opens on the right and Neovim narrows. Type: it updates after a pause, without jumping. Scroll with `<C-d>`: the preview follows. Check a table, a code block, a quote, a task list and a local image; a remote image shows its description. Click a web link (browser), a link to another `.md` (opens in Neovim) and a `#heading` link (preview scrolls). Drag the left edge to resize, close and reopen (same width). Try light and dark colour schemes. Switch to a `.lua` file: the preview keeps the README.
- [ ] **Dragging tabs.** With `--tabs` and three or more workspaces, drag one across the others: they slide aside smoothly, the dragged tab lifts with a shadow, the blue bar stays under the selected tab, and on release it settles into its place and stays there (no jump back). `:tabs` agrees. Do the same with file tabs in one split: every split's strip shows the new order. A short press without moving still selects; a tiny move and back sends nothing. With Reduce Motion on, tabs move without sliding.
- [ ] **Reopening a folder.** Open a project folder, open three files in two splits and a second tab, quit, and open the folder again: the files, splits and tab come back and a notification says how many. Open a file directly instead: nothing is reopened. Close every file before quitting: next time it starts empty. With your real setup (dashboard, lazy-loaded plugins), check the dashboard gives way and nothing errors. Install persistence.nvim or auto-session in a scratch profile: PicoVim leaves sessions to it. Two folders with the same name keep separate sessions.
- [ ] **Find References (⇧⌘R) and Call Hierarchy (⌃⌘H).** In a real project, references span several files with the right lines highlighted, the filter narrows them, and **Open in Quickfix** fills `:copen`. In the hierarchy, → expands callers a few levels deep, Tab switches to callees, Return on a caller lands on the call, and right-click offers the definition.
- [ ] **Code Actions (⌘.).** On a diagnostic with a fix, a menu appears at the cursor. Choose with the mouse and with a number key. The fix is applied, and **no Visual selection appears afterwards** (one appeared during automation; it is probably not PicoVim's doing, but confirm).
- [ ] **Rename (⌥⌘R).** Rename a symbol used in several files. Every use changes, and Escape in the field cancels.
- [ ] **Other `vim.ui` prompts.** Something that asks through `vim.ui.select`, such as `:lua vim.ui.select({'a','b'}, {}, print)`, shows the native menu. If you use dressing.nvim, Snacks input or telescope-ui-select, they keep their own UI instead.
- [ ] **Source Control (⌃⌘G).** Stage with Space, open a diff with Return, write a message and commit with ⌘Return. With gitsigns set up, the hunk buttons stage, reset and preview hunks.
- [ ] **Debug toolbar.** Start a real nvim-dap session. The bar appears, Continue and the step buttons work, and it disappears when the session ends. Your function-key mappings still work.
- [ ] **Packages (⇧⌘X).** With your real lazy.nvim, update a plugin that has a real update. With mason, install a real tool.
- [ ] **Notifications (⌥⌘N).** Without noice or nvim-notify, a multi-line message no longer waits for Enter, and LSP progress shows. With either plugin installed, PicoVim stays out of the way.

## Windows and appearance

- [ ] **Motion.** The cursor glides with its trail and blinks per `guicursor`. Turn on Reduce Motion and it jumps instead. Zoom with ⌘+, ⌘− and a pinch.
- [ ] **Full screen** with tab strips showing, and back.
- [ ] **Two displays.** New windows (⇧⌘N) cascade sensibly, and a window moved to the other display redraws at its scale.
- [ ] **Quitting with unsaved work** in two windows: each refuses in turn and nothing is lost.

## A long day

- [ ] **Memory and idle CPU.** After several hours, Activity Monitor shows PicoVim and its `nvim` processes without steady growth, and idle CPU near zero.
- [ ] **Anything that felt slow, awkward or un-Mac-like.** Note it below, even if it is vague.

## Linux

- [ ] On Omarchy, run `./Scripts/verify-linux` as described in the [handoff](handoff.md#start-here). File search, Git, Debug, Symbols, Prompts and the matcher are portable but have never run there.

## Findings

Add one line per problem, newest first.

-
