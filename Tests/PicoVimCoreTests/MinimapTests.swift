import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct MinimapTests {
    actor Maps {
        private(set) var all: [MinimapSnapshot] = []
        init(_ editor: NeovimSession) {
            let notices = editor.notices
            Task { await self.read(notices) }
        }
        private func read(_ notices: AsyncStream<EditorNotice>) async {
            for await notice in notices {
                if case .minimap(let snapshot) = notice { all.append(snapshot) }
            }
        }
        func wait(_ description: String, after count: Int = 0, _ matches: (MinimapSnapshot) -> Bool) async throws
            -> MinimapSnapshot
        {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                if let found = all.dropFirst(count).first(where: matches) { return found }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw NeovimError.timeout("\(description); last \(String(describing: all.last))")
        }
    }

    private static let setup = """
        vim.bo.tabstop = 4
        local lines = {}
        for i = 1, 100 do lines[i] = (i % 3 == 0) and '' or (string.rep(' ', i % 4) .. 'line ' .. i) end
        lines[2] = '\\tx'
        vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
        """

    @Test func sendsWhereItGoesAndTheShapeOnlyWhenItChanges() async throws {
        try await withEditor { editor in
            let maps = Maps(editor)
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(Self.setup), .array([])])
            try await editor.watchMinimap(enabled: true)
            let first = try await maps.wait("shown") { !$0.windows.isEmpty && !$0.shapes.isEmpty }
            let window = first.windows[0]
            let place: [Int] = [window.row, window.column, window.width, window.height, window.top, window.lines]
            #expect(place == [0, 80 - 12 - 2, 12, 22, 1, 100])
            let shape = try #require(first.shapes[window.buffer])
            #expect(shape.indents.count == 100 && shape.every == 1)
            // Line 1 is " line 1"; line 2 a tab then x; line 3 blank.
            let start: [Int] = [shape.indents[0], shape.lengths[0], shape.indents[1], shape.lengths[1]]
            #expect(start == [1, 7, 4, 5] && shape.lengths[2] == 0)

            // Scrolling moves the view but sends no shape again.
            let before = await maps.all.count
            _ = try await editor.input("50Gzt")
            let scrolled = try await maps.wait("scrolled", after: before) { $0.windows.first?.top == 50 }
            #expect(scrolled.shapes.isEmpty && scrolled.windows.first?.cursor == 50)

            // An edit sends the shape again.
            _ = try await editor.input("ddu")
            _ = try await maps.wait("edited", after: before) { !$0.shapes.isEmpty }
        }
    }

    @Test func aLongLineInViewHidesIt() async throws {
        try await withEditor { editor in
            let maps = Maps(editor)
            _ = try await editor.rpc.call(
                "nvim_exec_lua",
                [
                    .string(Self.setup + "\nvim.api.nvim_buf_set_lines(0, 4, 5, false, { string.rep('y', 70) })"),
                    .array([]),
                ])
            try await editor.watchMinimap(enabled: true)
            _ = try await maps.wait("hidden") { $0.windows.isEmpty }
            // Scrolled past it, the minimap comes back.
            _ = try await editor.input("40Gzt")
            _ = try await maps.wait("back") { !$0.windows.isEmpty }
        }
    }

    @Test func miniMapKeepsTheJob() async throws {
        try await withEditor(config: "package.loaded['mini.map'] = {}") { editor in
            let maps = Maps(editor)
            _ = try await editor.rpc.call("nvim_exec_lua", [.string(Self.setup), .array([])])
            try await editor.watchMinimap(enabled: true)
            try await Task.sleep(for: .milliseconds(200))
            #expect(try await maps.wait("empty") { _ in true }.windows.isEmpty)
        }
    }
}
