import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct RecentPlacesTests {
    @Test func filesAreByLastUseAndJumpsGoThroughTheJumpList() async throws {
        try await withEditor { editor in
            let folder = NSTemporaryDirectory() + "picovim-recent-\(UUID().uuidString)"
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(atPath: folder) }
            try (1...10).map(String.init).joined(separator: "\n").write(
                toFile: folder + "/a.txt", atomically: true, encoding: .utf8)
            try "x\ny\n".write(toFile: folder + "/b.txt", atomically: true, encoding: .utf8)
            _ = try await editor.lua(
                """
                vim.cmd.cd('\(folder)')
                vim.cmd('edit a.txt | normal! 5G')
                vim.cmd('normal! 9G')
                vim.cmd('edit b.txt | normal! 2G')
                """)
            let places = try await editor.recentPlaces()
            #expect(!places.keyMapped)
            #expect(places.files.prefix(2).map(\.path) == ["b.txt", "a.txt"])
            let nine = try #require(places.jumps.first { $0.path == "a.txt" && $0.line == 9 })
            #expect(nine.offset < 0 && nine.text == "9")
            #expect(try await editor.jump(by: nine.offset) == "")
            #expect(
                try await editor.lua("return vim.fn.expand('%:t') .. ':' .. vim.fn.line('.')") == .string("a.txt:9"))
            let b = try #require(places.files.first { $0.path == "b.txt" })
            #expect(try await editor.open(recent: b) == "")
            #expect(try await editor.lua("return vim.fn.expand('%:t')") == .string("b.txt"))

            // The user's own mapping, or Insert mode, keeps the key in Neovim.
            _ = try await editor.lua("vim.keymap.set('n', '<C-Tab>', '<Nop>')")
            #expect(try await editor.recentPlaces().keyMapped)
            _ = try await editor.lua("vim.keymap.del('n', '<C-Tab>')")
            try await editor.input("i")
            #expect(try await editor.recentPlaces().keyMapped)
        }
    }
}
