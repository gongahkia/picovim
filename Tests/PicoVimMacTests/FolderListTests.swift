import AppKit
import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

/// Pinned sources: where `Scripts/verify-plugins` puts them, or its usual place.
private let oil =
    (ProcessInfo.processInfo.environment["PICOVIM_PLUGIN_ROOT"].map { URL(fileURLWithPath: $0) }
    ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent(".toolchain/plugins"))
    .appendingPathComponent("oil.nvim").path

private func nextFolders(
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
}
