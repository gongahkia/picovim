import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore
@testable import PicoVimPresentation

/// Item 25: each file strip's encoding, line endings, indent and language.
@Suite(.serialized)
struct FileStatusTests {
    private func status(_ projection: WorkspaceProjection, _ window: WindowID) -> FileStatus? {
        let windows = projection.state.tabpages.flatMap(\.windows)
        guard let buffer = windows.first(where: { $0.id == window })?.buffer else { return nil }
        return projection.state.buffers.first { $0.id == buffer }?.status
    }

    @Test func theStatusIsReadAndEachMenuChangesIt() async throws {
        try await withEditor { editor in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent("status.lua")
            try Data("local x = 1\r\nreturn x\r\n".utf8).write(to: file)
            _ = try await editor.lua("vim.cmd('filetype on'); vim.cmd.edit(vim.fn.fnameescape([[\(file.path)]]))")
            let window = try WindowID(rawValue: await editor.lua("return vim.api.nvim_get_current_win()").number)
            try await editor.watchWorkspace()
            var (_, projection) = try await nextWorkspace(editor, "status") { self.status($0, window) != nil }
            #expect(
                status(projection, window)
                    == FileStatus(encoding: "utf-8", format: "dos", spaces: false, width: 8, language: "lua"))

            try await editor.changeFileStatus(.indent(spaces: true, width: 2), window: window)
            try await editor.changeFileStatus(.format("unix"), window: window)
            (_, projection) = try await nextWorkspace(editor, "indent and line endings", reusing: projection) {
                self.status($0, window)?.format == "unix" && self.status($0, window)?.width == 2
            }
            #expect(status(projection, window)?.spaces == true)
            #expect(try await editor.lua("return vim.bo.shiftwidth .. ' ' .. vim.bo.tabstop") == .string("2 8"))

            // Tabs: one indent is one tab, shown four wide.
            try await editor.changeFileStatus(.indent(spaces: false, width: 4), window: window)
            (_, projection) = try await nextWorkspace(editor, "tabs", reusing: projection) {
                self.status($0, window)?.spaces == false && self.status($0, window)?.width == 4
            }
            #expect(try await editor.lua("return vim.bo.shiftwidth .. ' ' .. vim.bo.tabstop") == .string("0 4"))

            try await editor.changeFileStatus(.language("markdown"), window: window)
            (_, projection) = try await nextWorkspace(editor, "language", reusing: projection) {
                self.status($0, window)?.language == "markdown"
            }
            try await editor.changeFileStatus(.detectLanguage, window: window)
            (_, projection) = try await nextWorkspace(editor, "detected", reusing: projection) {
                self.status($0, window)?.language == "lua"
            }

            try await editor.changeFileStatus(.saveEncoding("latin1"), window: window)
            (_, projection) = try await nextWorkspace(editor, "encoding", reusing: projection) {
                self.status($0, window)?.encoding == "latin1"
            }
            // The buffer is modified now, so reopening as another encoding is refused.
            await #expect(throws: NeovimError.self) {
                try await editor.changeFileStatus(.reopenEncoding("utf-16"), window: window)
            }
            try await editor.command("write")
            try await editor.changeFileStatus(.reopenEncoding("latin1"), window: window)
            #expect(try await editor.lua("return vim.bo.fileencoding") == .string("latin1"))
            await #expect(throws: NeovimError.self) {
                try await editor.changeFileStatus(.format("amiga"), window: window)
            }
        }
    }

    @Test func otherBuffersHaveNoStatus() async throws {
        try await withEditor { editor in
            _ = try await editor.lua("vim.cmd('terminal')")
            let window = try WindowID(rawValue: await editor.lua("return vim.api.nvim_get_current_win()").number)
            try await editor.watchWorkspace()
            let (_, projection) = try await nextWorkspace(editor, "terminal") {
                $0.state.buffers.contains { $0.kind == "terminal" }
            }
            #expect(status(projection, window) == nil)
            await #expect(throws: NeovimError.self) {
                try await editor.changeFileStatus(.format("unix"), window: window)
            }
        }
    }
}
