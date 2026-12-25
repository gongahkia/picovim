import AppKit
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

@Suite(.serialized)
@MainActor
struct ChatViewTests {
    /// An avante chat is formatted text while another window is current, keeps
    /// to its end as it grows, and gives way once its window is entered.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aChatShowsAsFormattedText(multigrid: Bool) async throws {
        _ = NSApplication.shared
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 90, height: 18, multigrid: multigrid)
        do {
            func lua(_ code: String) async throws {
                _ = try await editor.rpc.call("nvim_exec_lua", [.string(code), .array([])])
            }
            try await editor.watchFolders(enabled: true, chats: true)
            try await lua(
                """
                local code = vim.api.nvim_get_current_win()
                vim.cmd('botright 45vnew')
                chat = vim.api.nvim_get_current_buf()
                vim.bo.buftype = 'nofile'
                vim.api.nvim_buf_set_lines(chat, 0, -1, false, vim.split(\(Self.markdown), '\\n'))
                vim.bo.filetype = 'markdown.Avante'
                vim.api.nvim_set_current_win(code)
                """)
            let shown = try await nextFolders(in: editor.notices, "the chat") { $0.windows.first?.chat != nil }
            let frame = try await nextMatch(in: editor.frames, "the split") { frame in
                frame.rows.contains { $0.map(\.text).joined().contains("**loop**") }
            }
            let view = EditorView(demo: false, scale: 2)
            view.appearance = NSAppearance(named: .darkAqua)
            view.frame = CGRect(x: 0, y: 0, width: 860, height: 380)
            view.display(try #require(Screen(frame)))
            view.showFolders(shown)
            view.layoutSubtreeIfNeeded()
            let chat = try #require(view.chatViews.values.first)
            #expect(chat.shownText.contains("a loop") && !chat.shownText.contains("**"))
            #expect(view.folderRows == Array(0..<16), "the plugin's text is undrawn")
            if let folder = ProcessInfo.processInfo.environment["SHOTS"] {
                let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: image)
                try image.representation(using: .png, properties: [:])?.write(
                    to: URL(fileURLWithPath: folder).appendingPathComponent("chat.png"))
            }

            var entered: [Int] = []
            view.folderEntryChosen = { window, _, _ in entered.append(window) }
            chat.choose(1, false)
            #expect(entered == [shown.windows[0].window])
            try await editor.chooseFolderEntry(window: shown.windows[0].window, line: 1, open: false)
            _ = try await nextFolders(in: editor.notices, "its own text once entered") { $0.windows.isEmpty }
            try await lua("vim.cmd.wincmd('p')")
            _ = try await nextFolders(in: editor.notices, "the chat again") { !$0.windows.isEmpty }
            try await lua("vim.api.nvim_buf_set_lines(chat, -1, -1, false, {'', 'More arrived.'})")
            let grown = try await nextFolders(in: editor.notices, "a longer chat") {
                $0.windows.first?.chat?.contains("More arrived.") == true
            }
            view.showFolders(grown)
            #expect(chat.shownText.hasSuffix("More arrived.\n") || chat.shownText.hasSuffix("More arrived."))
            // Off, or with only lists on, nothing covers it.
            try await editor.watchFolders(enabled: true)
            view.showFolders(FolderSnapshot())
            #expect(view.chatViews.isEmpty && view.folderRows.isEmpty)
        } catch {
            try? await editor.discardFixture()
            throw error
        }
        try await editor.shutdown()
    }

    private static let markdown = #"""
        [[- Datetime: 2026-12-25 20:00:00
        - Model: claude

        > Why is this slow?

        ## Cause

        The outer **loop** reads the file each time, so a loop over `n` lines is `O(n²)`:

        ```lua
        for _, line in ipairs(lines) do
          read(path)
        end
        ```

        1. Read it once.
        2. Reuse the result.]]
        """#
}
