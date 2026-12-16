import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore

struct SessionTests {
    @Test func eachFolderHasItsOwnStableSessionFile() {
        let root = URL(fileURLWithPath: "/state/Sessions")
        let plain = SessionFiles.file(for: "/Users/me/Code/app", in: root)
        #expect(plain.deletingLastPathComponent().path == root.path)
        #expect(plain.lastPathComponent.hasPrefix("app-") && plain.pathExtension == "vim")
        // The same folder written differently is the same session.
        #expect(SessionFiles.file(for: "/Users/me/Code/app/", in: root) == plain)
        #expect(SessionFiles.file(for: "/Users/me/Code/./app", in: root) == plain)
        // Another folder with the same name is not.
        #expect(SessionFiles.file(for: "/Users/me/Other/app", in: root) != plain)
        // Odd characters are replaced; the hash keeps names apart.
        let odd = SessionFiles.file(for: "/tmp/my proj: [v2]", in: root).lastPathComponent
        #expect(odd.hasPrefix("my_proj___v2_-") && !odd.contains(" "))
        #expect(SessionFiles.hash("") == "cbf29ce484222325")
    }

    @Test func onlyAFolderLaunchWithNoFilesOrOptionsHasASession() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("picovim-session-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.path
        try "x\n".write(toFile: path + "/a.txt", atomically: true, encoding: .utf8)
        func session(_ arguments: [String], in directory: String = "/") throws -> String? {
            try LaunchOptions.parse(arguments, workingDirectory: directory).sessionFolder
        }
        let standard = (path as NSString).standardizingPath
        // `picovim folder`, `picovim --cwd folder` and `picovim` in a terminal there.
        #expect(try session([path]) == standard)
        #expect(try session(["--cwd", path]) == standard)
        #expect(try session([], in: path) == standard)
        // A file, a startup command, or no folder at all: never.
        #expect(try session([path + "/a.txt"]) == nil)
        #expect(try session(["--cwd", path, path + "/a.txt"]) == nil)
        #expect(try session(["-c", "source Session.vim"], in: path) == nil)
        #expect(try session(["+42"], in: path) == nil)
        #expect(try session([]) == nil)
        #expect(try session(["--smoke"]) == nil)
    }

    @Test func aSessionIsSavedOnQuitAndRestoredIntoAFreshStart() async throws {
        try await withEditor { editor in
            let root = try await editor.lua("return vim.fn.getcwd()").text
            let file = root + "/state/Sessions/project.vim"
            try "one\n".write(toFile: root + "/a.txt", atomically: true, encoding: .utf8)
            try "two\n".write(toFile: root + "/b.txt", atomically: true, encoding: .utf8)
            _ = try await editor.lua("vim.cmd('edit a.txt') vim.cmd('vsplit b.txt') vim.cmd('tabnew a.txt')")
            try await editor.saveSessionOnQuit(to: file, enabled: true)
            _ = try await editor.lua("vim.o.sessionoptions = 'blank,options,globals'")
            _ = try await editor.lua("vim.api.nvim_exec_autocmds('VimLeavePre', {})")
            let saved = try String(contentsOfFile: file, encoding: .utf8)
            #expect(saved.contains("a.txt") && saved.contains("b.txt"))
            // Never the user's options or globals, whatever 'sessionoptions' says.
            #expect(!saved.contains("set sessionoptions") && !saved.contains("let g:"))
            #expect(try await editor.lua("return vim.o.sessionoptions") == .string("blank,options,globals"))

            // With a file open, restoring would replace it: skip.
            #expect(try await editor.restoreSession(from: file).skipped == "files are already open")

            // A fresh start on the folder: a directory buffer and nothing else.
            _ = try await editor.lua(
                "vim.cmd('silent! tabonly') vim.cmd('silent! only') vim.cmd('enew') vim.cmd('silent! %bwipeout!')"
                    + " vim.cmd('edit ' .. vim.fn.fnameescape(vim.fn.getcwd()))")
            let restored = try await editor.restoreSession(from: file)
            #expect(restored == SessionRestore(files: 2))
            #expect(try await editor.lua("return vim.fn.tabpagenr('$')") == .int(2))
            #expect(try await editor.lua("vim.cmd('tabfirst') return #vim.api.nvim_tabpage_list_wins(0)") == .int(2))
            #expect(
                try await editor.lua(
                    "for _, b in ipairs(vim.api.nvim_list_bufs()) do if vim.fn.isdirectory(vim.api.nvim_buf_get_name(b)) == 1 then return true end end return false"
                ) == .bool(false))

            // Quitting with no files open removes the session instead.
            _ = try await editor.lua(
                "vim.cmd('silent! tabonly') vim.cmd('silent! only') vim.cmd('enew') vim.cmd('silent! %bwipeout!')")
            _ = try await editor.lua("vim.api.nvim_exec_autocmds('VimLeavePre', {})")
            #expect(!FileManager.default.fileExists(atPath: file))
            #expect(try await editor.restoreSession(from: file) == SessionRestore(files: 0))

            // Off: nothing is saved.
            try await editor.saveSessionOnQuit(to: file, enabled: false)
            _ = try await editor.lua("vim.cmd('edit a.txt') vim.api.nvim_exec_autocmds('VimLeavePre', {})")
            #expect(!FileManager.default.fileExists(atPath: file))
        }
    }

    @Test func sessionPluginsAndTheUsersOwnAutocommandsTakeOver() async throws {
        try await withEditor { editor in
            let root = try await editor.lua("return vim.fn.getcwd()").text
            let file = root + "/project.vim"
            try "\" empty\n".write(toFile: file, atomically: true, encoding: .utf8)
            // A plugin's grouped SessionLoadPost (lualine, bufferline) is fine.
            _ = try await editor.lua(
                "vim.api.nvim_create_autocmd('SessionLoadPost', { group = vim.api.nvim_create_augroup('plugin', {}), command = '' })"
            )
            #expect(try await editor.restoreSession(from: file).asideFor == "")
            _ = try await editor.lua("vim.api.nvim_create_autocmd('SessionLoadPost', { command = '' })")
            #expect(try await editor.restoreSession(from: file).asideFor == "your SessionLoadPost autocommand")
            _ = try await editor.lua("vim.api.nvim_clear_autocmds({ event = 'SessionLoadPost', group = nil })")
            _ = try await editor.lua("package.loaded.persistence = {}")
            #expect(try await editor.restoreSession(from: file).asideFor == "persistence.nvim")
            // Saving stands aside too.
            _ = try await editor.lua("vim.cmd('edit x.txt')")
            try await editor.saveSessionOnQuit(to: root + "/other.vim", enabled: true)
            _ = try await editor.lua("vim.api.nvim_exec_autocmds('VimLeavePre', {})")
            #expect(!FileManager.default.fileExists(atPath: root + "/other.vim"))
            _ = try await editor.lua(
                "package.loaded.persistence = nil package.loaded.lazy = {}"
                    + " package.loaded['lazy.core.config'] = { plugins = { ['auto-session'] = {} } }")
            #expect(try await editor.restoreSession(from: file).asideFor == "auto-session")
        }
    }
}
