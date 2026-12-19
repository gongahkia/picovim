import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct StatusBarTests {
    actor Bars {
        private(set) var latest: [StatusBar]?
        init(_ editor: NeovimSession) {
            let notices = editor.notices
            Task { await self.read(notices) }
        }
        private func read(_ notices: AsyncStream<EditorNotice>) async {
            for await notice in notices {
                if case .statusBars(let bars) = notice { latest = bars }
            }
        }
        func wait(_ description: String, _ matches: ([StatusBar]) -> Bool) async throws -> [StatusBar] {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                if let latest, matches(latest) { return latest }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw NeovimError.timeout("\(description); last \(String(describing: latest))")
        }
    }

    /// A status line written by hand, as lualine leaves its output in
    /// 'statusline': a coloured block at each end and a plain middle.
    private static let setup = """
        package.loaded['lualine'] = {}
        vim.api.nvim_set_hl(0, 'PicoA', { fg = 0x111111, bg = 0xAABBCC, bold = true })
        vim.api.nvim_set_hl(0, 'PicoC', { fg = 0xDDDDDD, bg = 0x222222 })
        vim.api.nvim_set_hl(0, 'lualine_transitional_lualine_a_normal_to_lualine_c_normal', { fg = 0xAABBCC })
        vim.o.statusline = '%#PicoA# NORMAL %#lualine_transitional_lualine_a_normal_to_lualine_c_normal#'
          .. '\\u{E0B0}%#PicoC# main.lua %=%#PicoC# utf-8 %#PicoA# 1:1 '
        vim.o.laststatus = 2
        """

    @Test func readsTheLineAsColouredRunsInPlace() async throws {
        try await withEditor { editor in
            let bars = Bars(editor)
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(Self.setup), .array([])])
            try await editor.watchStatusBars(enabled: true)
            let shown = try await bars.wait("one bar") { $0.count == 1 }
            let bar = shown[0]
            #expect(bar.row == 22 && bar.column == 0 && bar.width == 80 && bar.current)
            #expect(bar.runs.map(\.label) == ["NORMAL", "main.lua", "utf-8", "1:1"])
            let mode = bar.runs[0]
            #expect(mode.foreground == 0x111111 && mode.background == 0xAABBCC && mode.bold)
            #expect(mode.column == 0 && mode.width == 8)
            // The transition's arrow is left out; the file name follows it.
            #expect(bar.runs[1].column == 9)
            #expect(bar.runs.last?.column == 75)
            #expect(bar.background == 0x222222)
            #expect(bar.sides.left.map(\.label) == ["NORMAL", "main.lua"])
            #expect(bar.sides.right.map(\.label) == ["utf-8", "1:1"])
        }
    }

    @Test func oneBarForAGlobalLineAndOnePerSplitOtherwise() async throws {
        try await withEditor { editor in
            let bars = Bars(editor)
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(Self.setup + "\nvim.cmd('vsplit')"), .array([])])
            try await editor.watchStatusBars(enabled: true)
            var shown = try await bars.wait("two bars") { $0.count == 2 }
            let places: [[Int]] = shown.map { [$0.row, $0.column, $0.width] }.sorted { $0[1] < $1[1] }
            #expect(places == [[22, 0, 40], [22, 41, 39]])
            #expect(shown.filter(\.current).count == 1)
            _ = try await editor.rpc.call("nvim_exec_lua", [.string("vim.o.laststatus = 3"), .array([])])
            shown = try await bars.wait("one global bar") { $0.count == 1 && $0[0].width == 80 }
            #expect(shown[0].row == 22 && shown[0].column == 0)
        }
    }

    @Test func withoutLualineNeovimKeepsItsOwnLine() async throws {
        try await withEditor { editor in
            let bars = Bars(editor)
            try await editor.watchStatusBars(enabled: true)
            #expect(try await bars.wait("empty") { _ in true }.isEmpty)
        }
    }
}
