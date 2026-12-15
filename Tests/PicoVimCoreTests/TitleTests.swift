import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

@Suite("Editor title")
struct EditorTitleTests {
    @Test("Decodes the observer notification and rejects malformed hints")
    func decoding() {
        let info: [String: Value] = [
            "path": .string("/tmp/a b.txt"), "kind": .string(""),
            "modified": .bool(true), "cwd": .string("/tmp"),
        ]
        var withBackground = info
        withBackground["normal_bg"] = .bool(false)
        #expect(EditorTitle([.map(withBackground)])?.normalBackground == false)
        let title = EditorTitle([.map(info)])
        #expect(title == EditorTitle(path: "/tmp/a b.txt", modified: true, directory: "/tmp"))
        #expect(title?.isFile == true)

        var missing = info
        missing["modified"] = nil
        #expect(EditorTitle([.map(missing)]) == nil)
        #expect(EditorTitle([.string("x")]) == nil)
        #expect(EditorTitle([]) == nil)
    }

    @Test("Only absolute, normal buffers count as files")
    func files() {
        #expect(!EditorTitle(path: "", directory: "/").isFile)
        #expect(!EditorTitle(path: "term://~//1:zsh", kind: "terminal", directory: "/").isFile)
        #expect(!EditorTitle(path: "/usr/share/nvim/runtime/doc/help.txt", kind: "help", directory: "/").isFile)
        #expect(!EditorTitle(path: "relative.txt", directory: "/").isFile)
    }
}

@Suite("Editor title with Neovim", .serialized)
struct EditorTitleNeovimTests {
    @Test("Follows buffer switches, modification and unnamed buffers")
    func follows() async throws {
        let profile = try Profile()
        defer { withExtendedLifetime(profile) {} }
        let folder = profile.root.appendingPathComponent("my project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let first = folder.appendingPathComponent("first.txt")
        let second = folder.appendingPathComponent("second.md")
        try "one\n".write(to: first, atomically: true, encoding: .utf8)
        try "two\n".write(to: second, atomically: true, encoding: .utf8)
        let editor = try await NeovimSession.launch(
            executable: profile.executable, arguments: ["--", first.path, second.path],
            environment: profile.environment, directory: folder)
        do {
            try await editor.watchTitle()
            let recorder = TitleRecorder()
            let reader = Task { for await title in editor.titles { await recorder.append(title) } }
            defer { reader.cancel() }
            func next(_ label: String, _ matching: @escaping @Sendable (EditorTitle) -> Bool) async throws
                -> EditorTitle
            {
                try await withTimeout(.seconds(5), label) {
                    while true {
                        if let title = await recorder.take(matching) { return title }
                        try await Task.sleep(for: .milliseconds(20))
                    }
                }
            }
            let name: @Sendable (String) -> String = { path in URL(fileURLWithPath: path).lastPathComponent }

            let opened = try await next("first file") { $0.isFile }
            #expect(name(opened.path) == "first.txt" && !opened.modified)
            #expect(
                URL(fileURLWithPath: opened.directory).resolvingSymlinksInPath() == folder.resolvingSymlinksInPath())

            _ = try await editor.lua("vim.cmd('bnext')")
            let switched = try await next("second file") { name($0.path) == "second.md" }
            #expect(switched.isFile && !switched.modified)

            _ = try await editor.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, {'x'})")
            _ = try await next("modified") { $0.modified && name($0.path) == "second.md" }

            // A floating window keeps the title of the file underneath.
            _ = try await editor.lua(
                "local b = vim.api.nvim_create_buf(false, true); vim.api.nvim_open_win(b, true, {relative='editor', row=1, col=1, width=10, height=2})"
            )
            _ = try await editor.lua("vim.cmd('close')")
            _ = try await editor.lua("vim.cmd('enew')")
            let unnamed = try await next("unnamed buffer") { $0.path.isEmpty }
            #expect(!unnamed.isFile)
            #expect(await recorder.count(where: { $0.path.isEmpty }) == 1, "the float sent no title")

            // transparent.nvim's effect: Normal loses its background.
            _ = try await editor.lua(
                "vim.api.nvim_set_hl(0, 'Normal', {fg = '#d8dee9'}); vim.cmd('doautocmd ColorScheme')")
            let cleared = try await next("cleared Normal") { $0.normalBackground == false }
            #expect(cleared.path.isEmpty)
            _ = try await editor.lua(
                "vim.api.nvim_set_hl(0, 'Normal', {bg = '#2e3440'}); vim.cmd('doautocmd ColorScheme')")
            _ = try await next("restored Normal") { $0.normalBackground == true }
        } catch {
            try? await editor.discardFixture()
            throw error
        }
        try await editor.discardFixture()
    }
}

private actor TitleRecorder {
    private var titles: [EditorTitle] = []
    private var all: [EditorTitle] = []
    func append(_ title: EditorTitle) {
        titles.append(title)
        all.append(title)
    }
    func count(where matching: (EditorTitle) -> Bool) -> Int { all.filter(matching).count }
    /// Removes and returns the first match, dropping everything before it.
    func take(_ matching: (EditorTitle) -> Bool) -> EditorTitle? {
        guard let index = titles.firstIndex(where: matching) else { return nil }
        defer { titles.removeFirst(index + 1) }
        return titles[index]
    }
}
