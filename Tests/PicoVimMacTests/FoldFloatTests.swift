import AppKit
import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

/// The next fold snapshot that matches; others are skipped.
private func nextFolds(
    in notices: AsyncStream<EditorNotice>, _ matches: @Sendable (FoldSnapshot) -> Bool
) async throws -> FoldSnapshot {
    let deadline = Date().addingTimeInterval(5)
    for await notice in notices {
        if case .folds(let snapshot) = notice, matches(snapshot) { return snapshot }
        if Date() > deadline { break }
    }
    throw NeovimError.timeout("folds")
}

@MainActor
struct FoldFloatTests {
    /// A float over the fold column shows whole, and no triangle is drawn on
    /// it, whether Neovim or PicoVim composes the windows.
    @Test(arguments: [false, true])
    func floatsOverTheFoldColumnShowWhole(multigrid: Bool) async throws {
        let profile = try Profile(config: "vim.o.shortmess = vim.o.shortmess .. 'I'")
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 40, height: 14, multigrid: multigrid)
        do {
            func lua(_ code: String) async throws {
                _ = try await editor.rpc.call("nvim_exec_lua", [.string(code), .array([])])
            }
            try await lua(
                """
                local lines = {}
                for i = 1, 12 do lines[i] = (i % 2 == 0 and '  ' or '') .. 'line ' .. i end
                vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
                vim.bo.shiftwidth = 2
                vim.wo.foldmethod, vim.wo.foldlevel = 'indent', 9
                """)
            try await editor.watchFolds(enabled: true)
            let plain = try await nextFolds(in: editor.notices) { $0.windows.first?.folds.count == 6 }
            #expect(plain.covers.isEmpty)
            try await lua(
                """
                Float = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false,
                  { relative = 'editor', row = 2, col = 0, width = 10, height = 2, border = 'rounded' })
                """)
            let covered = try await nextFolds(in: editor.notices) { !$0.covers.isEmpty }
            #expect(covered.covers == [.init(row: 2, column: 0, width: 12, height: 4)])
            let frame = try await nextMatch(in: editor.frames, "float") { $0.rows[2][0].text == "╭" }

            let view = EditorView(demo: false, scale: 2)
            view.frame = CGRect(x: 0, y: 0, width: 500, height: 400)
            view.display(try #require(Screen(frame)))
            view.showFolds(covered.windows, covers: covered.covers)
            #expect(Set(view.hiddenFoldRows) == Set(0..<12).subtracting(2..<6), "the border is drawn")
            let gutter = try #require(view.subviews.compactMap { $0 as? FoldGutter }.first)
            #expect(gutter.state?.folds.map(\.row) == [1, 7, 9, 11], "no triangles on the float")

            try await lua("vim.api.nvim_win_close(Float, true)")
            _ = try await nextFolds(in: editor.notices) { $0.covers.isEmpty && $0.windows.first?.folds.count == 6 }
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }
}
