import AppKit
import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

/// Pinned sources: where `Scripts/verify-plugins` puts them, or its usual place.
private let plugins =
    (ProcessInfo.processInfo.environment["PICOVIM_PLUGIN_ROOT"].map { URL(fileURLWithPath: $0) }
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".toolchain/plugins"))
private func plugin(_ name: String) -> String { plugins.appendingPathComponent(name).path }
private let oil = plugin("oil.nvim")

enum TreePlugin: String, CaseIterable, Sendable {
    case nerdtree
    case nvimtree = "nvim-tree.lua"
    case neotree = "neo-tree.nvim"

    static var installed: [Self] { allCases.filter { FileManager.default.fileExists(atPath: plugin($0.rawValue)) } }

    var setup: String {
        switch self {
        case .nerdtree: "vim.g.NERDTreeWinSize = 40"
        case .nvimtree: "require('nvim-tree').setup({ view = { width = 40 }, filters = { git_ignored = false } })"
        case .neotree:
            """
            for _, name in ipairs({ 'plenary.nvim', 'nui.nvim' }) do
              vim.opt.runtimepath:prepend('\(plugins.path)/' .. name)
            end
            require('neo-tree').setup({ filesystem = { filtered_items = { hide_dotfiles = false } } })
            """
        }
    }
    var open: String {
        switch self {
        case .nerdtree: "NERDTree"
        case .nvimtree: "NvimTreeOpen"
        case .neotree: "Neotree show"
        }
    }
}

func nextFolders(
    in notices: AsyncStream<EditorNotice>, _ name: String, _ matches: @Sendable (FolderSnapshot) -> Bool
) async throws -> FolderSnapshot {
    let deadline = Date().addingTimeInterval(15)
    for await notice in notices {
        if case .folders(let snapshot) = notice, matches(snapshot) { return snapshot }
        if Date() > deadline { break }
    }
    throw NeovimError.timeout(name)
}

@MainActor
@Suite(.enabled(if: FileManager.default.fileExists(atPath: oil)))
struct FolderListTests {
    /// Oil's folder as native rows, its text while edited, its loading as a
    /// spinner, and a float over it, whichever way windows are composed.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func anOilFolderShowsAsANativeList(multigrid: Bool) async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oil-" + UUID().uuidString)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["main.swift", "notes with spaces.md", ".hidden", "table.csv"] {
            try Data("one\n".utf8).write(to: folder.appendingPathComponent(name))
        }
        try FileManager.default.createSymbolicLink(
            atPath: folder.appendingPathComponent("shortcut").path, withDestinationPath: "main.swift")
        let profile = try Profile(
            config: """
                vim.o.shortmess = vim.o.shortmess .. 'I' vim.o.number = true
                vim.opt.runtimepath:prepend('\(oil)')
                require('oil').setup({ columns = { 'icon', 'size', { 'mtime', format = '%Y-%m-%d' } },
                  view_options = { show_hidden = true } })
                """)
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 80, height: 16, multigrid: multigrid)
        do {
            func lua(_ code: String, _ arguments: [Value] = []) async throws -> Value {
                try await editor.rpc.call("nvim_exec_lua", [.string(code), .array(arguments)])
            }
            try await editor.watchFolders(enabled: true)
            _ = try await lua("vim.cmd.edit('oil://' .. ...)", [.string(folder.path + "/")])
            let shown = try await nextFolders(in: editor.notices, "entries") {
                $0.windows.first?.entries.contains { $0.name == "shortcut" } == true
            }
            let state = try #require(shown.windows.first)
            #expect(!state.loading && state.top == 1 && state.current)
            #expect(state.path.hasSuffix(folder.lastPathComponent + "/"))
            #expect(state.column == 4 && state.width == 76, "the number column stays Neovim's")
            func entry(_ name: String) -> FolderWindow.Entry? { state.entries.first { $0.name == name } }
            #expect(entry("Sources")?.type == "directory")
            #expect(entry("shortcut")?.type == "link" && entry("shortcut")?.target == "main.swift")
            let file = try #require(entry("notes with spaces.md"))
            #expect(file.type == "file" && file.columns.count == 2 && file.columns[0] == "4")
            #expect(file.columns[1].hasPrefix("20"))

            let frame = try await nextMatch(in: editor.frames, "Oil") { frame in
                frame.rows.contains { $0.map(\.text).joined().contains("notes with spaces.md") }
            }
            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 760, height: 360)
            view.display(try #require(Screen(frame)))
            view.showFolders(shown)
            let list = try #require(view.folderLists.values.first)
            #expect(list.message == nil && !list.isSpinning)
            #expect(list.frame.minX == view.cellsRect(row: 0, column: 4, width: 1).minX)
            #expect(view.folderRows == Array(state.row..<(state.row + state.height)), "Oil's text is undrawn")

            // A click goes to the entry under it; empty rows are Neovim's.
            var chosen: [(line: Int, open: Bool)] = []
            view.folderEntryChosen = { chosen.append(($1, $2)) }
            let row = view.cellsRect(row: state.row + 2, column: 10, width: 1)
            #expect(view.hitTest(view.convert(CGPoint(x: row.midX, y: row.midY), to: view.superview)) === list)
            let empty = view.cellsRect(row: state.row + state.height - 1, column: 10, width: 1)
            #expect(view.hitTest(view.convert(CGPoint(x: empty.midX, y: empty.midY), to: view.superview)) === view)

            // Editing a name brings Oil's text back; undoing brings the list back.
            _ = try await editor.input("i")
            _ = try await nextFolders(in: editor.notices, "aside in Insert mode") { $0.windows.isEmpty }
            _ = try await editor.input("<Esc>")
            _ = try await nextFolders(in: editor.notices, "back from Insert mode") { !$0.windows.isEmpty }
            _ = try await editor.input("x")
            _ = try await nextFolders(in: editor.notices, "aside with changes") { $0.windows.isEmpty }
            _ = try await editor.input("u")
            _ = try await nextFolders(in: editor.notices, "back without changes") { !$0.windows.isEmpty }

            // A float over it shows whole.
            _ = try await lua(
                """
                Float = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false,
                  { relative = 'editor', row = 1, col = 10, width = 10, height = 2 })
                """)
            let covered = try await nextFolders(in: editor.notices, "float") { !$0.covers.isEmpty }
            #expect(covered.covers == [.init(row: 1, column: 10, width: 10, height: 2)])
            _ = try await lua("vim.api.nvim_win_close(Float, true)")
            _ = try await nextFolders(in: editor.notices, "no float") { $0.covers.isEmpty && !$0.windows.isEmpty }

            // Oil's own loading state, as when macOS asks for permission.
            _ = try await lua("require('oil.loading').set_loading(vim.api.nvim_get_current_buf(), true)")
            let loading = try await nextFolders(in: editor.notices, "loading") { $0.windows.first?.loading == true }
            #expect(loading.windows.first?.entries.isEmpty == true && loading.windows.first?.width == 80)
            view.showFolders(loading)
            #expect(list.isSpinning && list.message == "Loading “\(folder.lastPathComponent)”…")
            _ = try await lua(
                "require('oil.loading').set_loading(vim.api.nvim_get_current_buf(), false) require('oil.view').render_buffer_async(0)"
            )
            let again = try await nextFolders(in: editor.notices, "loaded") {
                $0.windows.first?.entries.isEmpty == false
            }

            // Choosing an entry opens it with Oil's own select.
            let window = try #require(again.windows.first)
            let index = try #require(window.entries.firstIndex { $0.name == "notes with spaces.md" })
            try await editor.chooseFolderEntry(window: window.window, line: window.top + index, open: true)
            let gone = try await nextFolders(in: editor.notices, "opened") { $0.windows.isEmpty }
            view.showFolders(gone)
            #expect(view.folderLists.isEmpty && view.folderRows.isEmpty)
            #expect(try await lua("return vim.fn.expand('%:t')").text == "notes with spaces.md")
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    /// A file tree's lines as rows, its folders opened by its own keys.
    @Test(.timeLimit(.minutes(1)), arguments: TreePlugin.installed)
    func aFileTreeShowsAsNativeRows(tree: TreePlugin) async throws {
        _ = NSApplication.shared
        let folder = try repository()
        defer { try? FileManager.default.removeItem(at: folder) }
        let profile = try Profile(
            config: """
                vim.o.shortmess = vim.o.shortmess .. 'I'
                vim.o.termguicolors = true
                vim.opt.runtimepath:prepend('\(plugin(tree.rawValue))')
                \(tree.setup)
                """)
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 100, height: 16)
        do {
            func lua(_ code: String, _ arguments: [Value] = []) async throws -> Value {
                try await editor.rpc.call("nvim_exec_lua", [.string(code), .array(arguments)])
            }
            _ = try await lua("vim.cmd.cd(...) vim.cmd.edit('main.swift')", [.string(folder.path)])
            try await editor.watchFolders(enabled: true)
            _ = try await lua("vim.cmd(...) vim.cmd('wincmd h')", [.string(tree.open)])
            @Sendable nonisolated func row(_ snapshot: FolderSnapshot, _ name: String) -> FolderWindow.Entry? {
                snapshot.windows.first?.entries.first { $0.name == name }
            }
            let shown = try await nextFolders(in: editor.notices, "tree") {
                $0.windows.first?.entries.contains { $0.name == "main.swift" } == true
                    && $0.windows.first?.current == true
            }
            let window = try #require(shown.windows.first)
            let root = try #require(window.entries.first { $0.type == "root" }?.name)
            #expect(root == folder.lastPathComponent)
            #expect(row(shown, "Sources")?.type == "directory" && row(shown, "Sources")?.expanded == false)
            #expect(row(shown, "main.swift")?.type == "file" && row(shown, "main.swift")?.expanded == nil)
            #expect(row(shown, "main.swift")?.depth == 0)
            let line = window.top + (try #require(window.entries.firstIndex { $0.name == "Sources" }))
            try await editor.chooseFolderEntry(window: window.window, line: line, open: true)
            let opened = try await nextFolders(in: editor.notices, "folder opened") {
                $0.windows.first?.entries.contains { $0.name == "inner.swift" } == true
            }
            #expect(row(opened, "Sources")?.expanded == true && row(opened, "inner.swift")?.depth == 1)
            if tree != .nerdtree {
                @Sendable func marks(_ snapshot: FolderSnapshot) -> Bool {
                    row(snapshot, "main.swift")?.badge == "M" && row(snapshot, "table.csv")?.badge == "U"
                        && row(snapshot, "staged.txt")?.badge == "✓A"
                }
                let marked =
                    marks(opened)
                    ? opened : try await nextFolders(in: editor.notices, "Git status", { marks($0) })
                // A file cut with the tree's own key says so until it is pasted.
                let at =
                    marked.windows[0].top
                    + (marked.windows[0].entries.firstIndex { $0.name == "table.csv" } ?? 0)
                try await editor.chooseFolderEntry(window: window.window, line: at, open: false)
                try await editor.input("x")
                let cut = try await nextFolders(in: editor.notices, "cut") {
                    row($0, "table.csv")?.columns.first == "cut"
                }
                try await shoot(cut, editor, name: tree.rawValue)
                try await editor.input("x")
            } else {
                try await shoot(opened, editor, name: tree.rawValue)
            }
            let inner = opened.windows[0].top + (opened.windows[0].entries.firstIndex { $0.name == "inner.swift" } ?? 0)
            try await editor.chooseFolderEntry(window: window.window, line: inner, open: true)
            _ = try await nextMatch(in: editor.frames, "file opened") { frame in
                frame.rows.contains { $0.map(\.text).joined().contains("inside") }
            }
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    /// Fugitive's blame as who and when, naming each run of a commit once.
    @Test(.timeLimit(.minutes(1)), .enabled(if: FileManager.default.fileExists(atPath: plugin("vim-fugitive"))))
    func blameShowsAsNativeRows() async throws {
        _ = NSApplication.shared
        let folder = try repository()
        defer { try? FileManager.default.removeItem(at: folder) }
        let profile = try Profile(
            config: "vim.o.shortmess = vim.o.shortmess .. 'I'\nvim.opt.runtimepath:prepend('\(plugin("vim-fugitive"))')"
        )
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 100, height: 16)
        do {
            try await editor.watchFolders(enabled: true)
            _ = try await editor.rpc.call(
                "nvim_exec_lua",
                [
                    .string("vim.cmd.edit(...) vim.cmd('Git blame')"),
                    .array([.string(folder.appendingPathComponent("main.swift").path)]),
                ])
            let shown = try await nextFolders(in: editor.notices, "blame") {
                $0.windows.first?.entries.first?.type == "commit"
            }
            let entries = try #require(shown.windows.first?.entries)
            #expect(entries.map(\.name) == ["Fixture", "Fixture", "Not Committed Yet"])
            #expect(entries.map(\.repeated) == [false, true, false])
            #expect(entries[0].columns.first?.hasPrefix("20") == true && entries[0].target.count >= 7)
            #expect(entries[2].target.allSatisfy { $0 == "0" })
            try await shoot(shown, editor, name: "blame")
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    /// One commit, then a changed line and an untracked file.
    private func repository() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tree-" + UUID().uuidString)
        let sources = folder.appendingPathComponent("Sources")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try Data("inside\n".utf8).write(to: sources.appendingPathComponent("inner.swift"))
        let main = folder.appendingPathComponent("main.swift")
        try Data("one\ntwo\n".utf8).write(to: main)
        let staged = folder.appendingPathComponent("staged.txt")
        for arguments in [
            ["init", "-q"], ["add", "."],
            ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "First"],
            ["add", "staged.txt"],
        ] {
            if arguments == ["add", "staged.txt"] { try Data("new\n".utf8).write(to: staged) }
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            git.arguments = ["-C", folder.path] + arguments
            try git.run()
            git.waitUntilExit()
            #expect(git.terminationStatus == 0)
        }
        try Data("one\ntwo\nthree\n".utf8).write(to: main)
        try Data("1,2\n".utf8).write(to: folder.appendingPathComponent("table.csv"))
        return folder
    }

    private func shoot(_ snapshot: FolderSnapshot, _ editor: NeovimSession, name: String) async throws {
        guard let shots = ProcessInfo.processInfo.environment["SHOTS"] else { return }
        let view = EditorView(demo: false, scale: 2)
        view.frame = CGRect(x: 0, y: 0, width: 900, height: 330)
        view.appearance = NSAppearance(named: .darkAqua)
        view.display(try #require(Screen(try await nextMatch(in: editor.frames, "any") { _ in true })))
        view.showFolders(snapshot)
        view.layoutSubtreeIfNeeded()
        let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(shots)/\(name).png"))
    }
}
