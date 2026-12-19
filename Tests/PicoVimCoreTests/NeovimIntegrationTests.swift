import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

extension NeovimSession {
    func command(_ command: String) async throws {
        try await rpc.call("nvim_command", [.string(command)])
    }

    func lua(_ code: String) async throws -> Value {
        try await rpc.call("nvim_exec_lua", [.string(code), .array([])])
    }
}

extension Frame {
    fileprivate func text(at window: EditorState.Window) -> String {
        guard rows.indices.contains(window.row), (0..<width).contains(window.column) else { return "" }
        return rows[window.row].dropFirst(window.column).prefix(window.width).map(\.text).joined()
    }
}

@Suite(.serialized)
struct NeovimIntegrationTests {
    @Test func concurrentSessionLaunchesKeepMappingsAndExitIndependent() async throws {
        let pids = try await withThrowingTaskGroup(of: Int32.self) { group in
            for index in 1...4 {
                group.addTask {
                    let label = "Profile \(index)"
                    let config = "vim.keymap.set('n','<F4>','i\(label)<Esc>')"
                    return try await withEditor(config: config) { editor in
                        _ = try await nextMatch(in: editor.frames, "attached \(label)")
                        try await editor.input("<F4>")
                        _ = try await nextMatch(in: editor.frames, "mapping \(label)") { $0.contains(label) }
                        #expect(try await editor.lua("return vim.fn.getline(1)") == .string(label))
                        let pid = try await editor.lua("return vim.fn.getpid()").number
                        return try #require(Int32(exactly: pid))
                    }
                }
            }
            var pids = Set<Int32>()
            for try await pid in group { pids.insert(pid) }
            return pids
        }
        #expect(pids.count == 4)
        for pid in pids { #expect(kill(pid, 0) == -1 && errno == ESRCH) }
    }

    @Test func normalConfigSeesAttachedUIAndMappedInputChangesBufferAndCursor() async throws {
        let config = """
            local ui = vim.api.nvim_list_uis()[1]
            if ui and ui.ext_linegrid and (\(testMultigrid) or not ui.ext_multigrid) and not ui.ext_tabline then
              vim.keymap.set('n', '<F6>', 'iMapped by Lua<Esc>')
            end
            """
        try await withEditor(config: config) { editor in
            let initial = try await nextMatch(in: editor.frames, "initial frame")
            #expect(initial.width == 80 && initial.height == 24)
            #expect(initial.highlights[0] != nil)
            #expect(editor.capabilities.uiOptions.contains("ext_linegrid"))
            let argv = try await editor.lua("return vim.v.argv").elements()
            #expect(Array(argv.dropFirst()) == [.string("--embed")])
            let state = try await editor.state()
            let buffer = try #require(state.listedBuffers.first?.id)
            try await editor.observe(buffer)
            let attached = try await nextMatch(in: editor.bufferEvents, "initial changedtick")
            guard case .changed(buffer, let before) = attached else {
                Issue.record("missing initial changedtick for the attached buffer")
                return
            }

            try await editor.input("<F6>")
            let edited = try await nextMatch(in: editor.frames, "Lua mapping") {
                $0.rows[0].map(\.text).joined().hasPrefix("Mapped by Lua")
            }
            #expect(edited.sequence > initial.sequence)
            #expect(edited.cursor == .init(row: 0, column: 12))
            let changed = try await nextMatch(in: editor.bufferEvents, "buffer change")
            guard case .changed(buffer, let after) = changed else {
                Issue.record("missing lines event for the edited buffer")
                return
            }
            #expect(after > before)
            #expect(try await editor.lines(in: buffer, from: 0, to: 1) == ["Mapped by Lua"])
            #expect(try await editor.state().listedBuffers.first?.modified == true)

            try await editor.input("0")
            let moved = try await nextMatch(in: editor.frames, "cursor movement") {
                $0.sequence > edited.sequence && $0.cursor == .init(row: 0, column: 0)
            }
            #expect(moved.rows[0] == edited.rows[0])
            try await editor.stopObserving(buffer)
            #expect(try await nextMatch(in: editor.bufferEvents, "detach") == .detached(buffer))
        }
    }

    @Test func splitSelectionIsLocalAndSharedEditsRedrawBothViews() async throws {
        try await withEditor { editor in
            try await editor.command("edit left.txt")
            try await editor.command("rightbelow vsplit right.txt")
            try await editor.command("lua vim.api.nvim_create_buf(false, true)")
            let before = try await editor.state()
            let tab = try #require(before.tabpages.first)
            try #require(tab.windows.count == 2)
            let left = tab.windows[0]
            let right = tab.windows[1]
            #expect(left.buffer != right.buffer)
            #expect(left.column < right.column)
            #expect(tab.currentWindow == right.id)
            #expect(before.buffers.count > before.listedBuffers.count)
            #expect(Set(before.listedBuffers.map(\.id)) == [left.buffer, right.buffer])

            try await editor.show(right.buffer, in: left.id)
            let shared = try await editor.state()
            #expect(shared.tabpages[0].windows.map(\.buffer) == [right.buffer, right.buffer])
            #expect(shared.tabpages[0].currentWindow == right.id)
            try await editor.input("iShared text<Esc>")
            let edited = try await nextMatch(in: editor.frames, "two views of one edit") {
                $0.text(at: left).hasPrefix("Shared text") && $0.text(at: right).hasPrefix("Shared text")
            }
            #expect(edited.cursor == .init(row: right.row, column: right.column + 10))
            #expect(try await editor.lines(in: right.buffer, from: 0, to: 1) == ["Shared text"])

            try await editor.show(left.buffer, in: left.id)
            let restored = try await editor.state()
            #expect(restored.tabpages == before.tabpages)
            #expect(restored.buffers.first { $0.id == right.buffer }?.modified == true)
            _ = try await nextMatch(in: editor.frames, "independent split contents") {
                !$0.text(at: left).hasPrefix("Shared text") && $0.text(at: right).hasPrefix("Shared text")
            }
            try await editor.input(":bprevious<CR>")
            _ = try await nextMatch(in: editor.frames, "native buffer command") {
                !$0.text(at: right).hasPrefix("Shared text")
            }
            #expect(try await editor.state().tabpages[0].windows.map(\.buffer) == [left.buffer, left.buffer])
        }
    }

    @Test func nativeAndAPITabSwitchesPreserveBothSplitLayouts() async throws {
        try await withEditor(config: "vim.o.showtabline = 2") { editor in
            try await editor.command("edit a.txt")
            try await editor.command("rightbelow vsplit b.txt")
            try await editor.command("vertical resize 26")
            try await editor.command("tabnew c.txt")
            try await editor.command("rightbelow split d.txt")
            try await editor.command("resize 6")
            try await editor.input("iSecond workspace<Esc>")
            _ = try await nextMatch(in: editor.frames, "second workspace") {
                $0.rows.contains { $0.map(\.text).joined().hasPrefix("Second workspace") }
            }
            let initial = try await editor.state()
            try #require(initial.tabpages.count == 2)
            let first = initial.tabpages[0]
            let second = initial.tabpages[1]
            try #require(first.windows.count == 2 && second.windows.count == 2)
            #expect(first.windows[0].column < first.windows[1].column)
            #expect(second.windows[0].row < second.windows[1].row)
            #expect(initial.currentTabpage == second.id)
            let layouts = try await editor.lua("return {vim.fn.winlayout(1), vim.fn.winlayout(2)}")

            try await editor.select(first.id)
            let selected = try await editor.state()
            #expect(selected.currentTabpage == first.id)
            #expect(selected.tabpages == initial.tabpages)
            _ = try await nextMatch(in: editor.frames, "first workspace") {
                !$0.text(at: second.windows[1]).hasPrefix("Second workspace")
            }
            try await editor.input("gt")
            _ = try await nextMatch(in: editor.frames, "native gt") {
                $0.text(at: second.windows[1]).hasPrefix("Second workspace")
            }
            #expect(try await editor.state() == initial)
            #expect(try await editor.lua("return {vim.fn.winlayout(1), vim.fn.winlayout(2)}") == layouts)
        }
    }

    @Test func wideCellsAndResizingUseScreenCoordinates() async throws {
        try await withEditor { editor in
            try await editor.resize(width: 95, height: 28)
            try await editor.input("iA界e\u{301}<Esc>")
            let frame = try await nextMatch(in: editor.frames, "wide text after resize") {
                $0.width == 95 && $0.height == 28 && $0.rows[0][1].text == "界"
            }
            #expect(frame.rows[0].prefix(4).map(\.text) == ["A", "界", "", "e\u{301}"])
            #expect(frame.cursor == .init(row: 0, column: 3))
            #expect(try await editor.lua("return vim.api.nvim_win_get_cursor(0)") == .array([.int(1), .int(4)]))
        }
    }

    @Test func keyBurstSurvivesNeovimInputQueueBackpressure() async throws {
        try await withEditor(config: "vim.o.wrap = false") { editor in
            let buffer = try #require(try await editor.state().listedBuffers.first?.id)
            // Straddle successive chunk boundaries with a wide scalar and a key name.
            let prefix = String(repeating: "0", count: 2046) + "界" + String(repeating: "1", count: 2043)
            let suffix = String(repeating: "23456789", count: 2048)
            try await editor.input("i\(prefix)<LT>\(suffix)<Esc>0")
            _ = try await nextMatch(in: editor.frames, "last key of burst") {
                $0.rows[0][0].text == "0" && $0.cursor == .init(row: 0, column: 0) && $0.mode == "normal"
            }
            let lines = try await editor.lines(in: buffer, from: 0, to: 1)
            #expect(lines == [prefix + "<" + suffix])
        }
    }

    @Test func pluginLoadedFromRuntimeCanShowAndDismissACompositedFloat() async throws {
        try await withProfile { profile in
            let directory = profile.root.appendingPathComponent("config/nvim/plugin")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let code = """
                vim.keymap.set('n', '<F7>', function()
                  local b = vim.api.nvim_create_buf(false, true)
                  vim.api.nvim_buf_set_lines(b, 0, -1, true, {'Float fixture'})
                  local w = vim.api.nvim_open_win(b, false, {
                    relative = 'editor', row = 2, col = 4, width = 16, height = 1, style = 'minimal'
                  })
                  vim.keymap.set('n', '<F8>', function() vim.api.nvim_win_close(w, true) end)
                end)
                """
            try code.write(to: directory.appendingPathComponent("fixture.lua"), atomically: true, encoding: .utf8)
            let editor = try await profile.launch()
            try await editor.input("<F7>")
            let overlay = try await nextMatch(in: editor.frames, "plugin float") {
                $0.rows[2].dropFirst(4).map(\.text).joined().hasPrefix("Float fixture")
            }
            #expect(try await editor.state().listedBuffers.count == 1)
            try await editor.input("<F8>")
            _ = try await nextMatch(in: editor.frames, "float removed") {
                $0.sequence > overlay.sequence && !$0.rows[2].map(\.text).joined().contains("Float fixture")
            }
            try await editor.shutdown()
        }
    }

    @Test func scrollingAndSeekingInAFileUpdateTheVisibleRows() async throws {
        try await withProfile(config: "vim.o.scrolloff = 0") { profile in
            let file = profile.root.appendingPathComponent("rows.txt")
            let contents = (1...10_000).map { "row \($0)\n" }.joined()
            try contents.write(to: file, atomically: true, encoding: .utf8)
            let editor = try await profile.launch()
            try await editor.input(":edit rows.txt<CR>")
            let first = try await nextMatch(in: editor.frames, "file open") {
                $0.rows[0].map(\.text).joined().hasPrefix("row 1 ")
            }
            try await editor.input("<C-e>")
            let scrolled = try await nextMatch(in: editor.frames, "one-line scroll") {
                $0.rows[0].map(\.text).joined().hasPrefix("row 2 ")
            }
            #expect(scrolled.rows[0] == first.rows[1])
            try await editor.input("G")
            _ = try await nextMatch(in: editor.frames, "end of file") {
                $0.rows.contains { $0.map(\.text).joined().hasPrefix("row 10000 ") }
            }
            let buffer = try #require(try await editor.state().listedBuffers.first { $0.name.hasSuffix("/rows.txt") })
            #expect(try await editor.lines(in: buffer.id, from: 9999, to: 10_000) == ["row 10000"])
            try await editor.shutdown()
        }
    }

    @Test func largeBidirectionalRPCPreservesEveryByte() async throws {
        try await withEditor { editor in
            let text = String(repeating: "UTF-8: 界", count: 65_536)
            let result = try await editor.rpc.call("nvim_exec_lua", [.string("return ..."), .array([.string(text)])])
            #expect(try result.text.utf8.elementsEqual(text.utf8))
        }
    }
}
