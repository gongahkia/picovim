import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore
@testable import PicoVimPresentation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

struct MouseTests {
    @Test func hitTestingUsesDisplayedCellsInsetsAndClampedDrag() throws {
        for scale: CGFloat in [1, 1.5, 2] {
            let g = GridGeometry(advance: 7.2, ascent: 10, descent: 3.3, leading: 0, scale: scale, inset: 3.6)
            let rect = g.rect(row: 6, column: 9)
            let modifiers: KeyModifiers = [.shift, .control, .option]
            let click = try #require(
                g.mouse(
                    .press(.middle), at: CGPoint(x: rect.midX, y: rect.midY), columns: 10, rows: 7, modifiers: modifiers
                ))
            #expect(click == MouseInput(action: .press(.middle), modifiers: "C-S-M-", row: 6, column: 9))
            #expect(g.mouse(.press(.left), at: .zero, columns: 10, rows: 7) == nil)
            #expect(g.mouse(.wheel(.left), at: CGPoint(x: rect.maxX + 0.1, y: rect.midY), columns: 10, rows: 7) == nil)
            #expect(
                g.mouse(.drag(.left), at: CGPoint(x: -2000, y: 20000), columns: 10, rows: 7)
                    == MouseInput(action: .drag(.left), modifiers: "", row: 6, column: 0))
            #expect(g.mouse(.release(.right), at: CGPoint(x: CGFloat.nan, y: 1), columns: 10, rows: 7) == nil)
        }
    }

    @Test func scrollingKeepsFractionalDeltasAndBoundsBursts() {
        var scroll = ScrollAccumulator()
        let cell = CGSize(width: 8, height: 16)
        func steps(_ x: CGFloat, _ y: CGFloat, began: Bool = false) -> [MouseInput.Direction] {
            scroll.steps(x: x, y: y, precise: true, cell: cell, began: began)
        }
        #expect(steps(24, 12).isEmpty)
        #expect(steps(24, 12) == [.left])
        #expect(steps(-48, 24) == [.up, .right])
        #expect(steps(0, -76) == [.down])
        #expect(steps(0, -20, began: true).isEmpty)
        #expect(steps(0, 20).isEmpty)
        #expect(steps(0, .greatestFiniteMagnitude).count == 12)
        let discrete = scroll.steps(x: -1, y: -2, precise: false, cell: cell)
        #expect(discrete == [.down, .down, .right])
    }

    @Test func onlyConsecutiveDragPositionsCanCoalesce() {
        var queue = ActionQueue()
        func action(_ kind: MouseInput.Action, _ x: Int) -> EditorAction {
            .mouse(MouseInput(action: kind, modifiers: "", row: 1, column: x))
        }
        _ = queue.append(action(.press(.left), 0))
        for i in 1...300 { _ = queue.append(action(.drag(.left), i)) }
        _ = queue.append(.keys("a"))
        _ = queue.append(action(.drag(.left), 2))
        _ = queue.append(action(.release(.left), 2))
        var received: [Int] = []
        while let event = queue.next() {
            if case .mouse(let mouse) = event { received.append(mouse.column) } else { received.append(-1) }
        }
        #expect(received == [0, 300, -1, 2, 2])
    }

    private let config = """
        vim.o.mouse = 'a'
        vim.o.mousetime = 0
        local lines = {}
        for i=1,200 do lines[i] = string.format('%03d abcdefg',i) end
        vim.api.nvim_buf_set_lines(0,0,-1,false,lines)
        """

    private func send(_ editor: NeovimSession, _ action: MouseInput.Action, _ row: Int, _ column: Int) async throws {
        try await editor.mouse(MouseInput(action: action, modifiers: "", row: row, column: column))
        // Synchronize individual scripted events. Real hardware supplies separate events.
        _ = try await editor.rpc.call("nvim_win_get_buf", [.int(0)])
    }

    @Test func nativeMultiClickAndModifierMappingsReachNeovim() async throws {
        let mappings = """
            vim.o.mousetime = 5000
            vim.g.hits = ''
            for key, name in pairs({['<LeftMouse>']='1', ['<2-LeftMouse>']='2',
                ['<3-LeftMouse>']='3', ['<C-RightMouse>']='r', ['<MiddleMouse>']='m',
                ['<ScrollWheelLeft>']='h'}) do
              vim.keymap.set('n', key, function() vim.g.hits = vim.g.hits .. name end)
            end
            """
        try await withEditor(config: config + "\n" + mappings) { editor in
            for _ in 1...3 {
                try await send(editor, .press(.left), 1, 1)
                try await send(editor, .release(.left), 1, 1)
            }
            try await editor.mouse(MouseInput(action: .press(.right), modifiers: "C-", row: 2, column: 1))
            _ = try await editor.rpc.call("nvim_win_get_buf", [.int(0)])
            try await send(editor, .release(.right), 2, 1)
            try await send(editor, .press(.middle), 2, 1)
            try await send(editor, .release(.middle), 2, 1)
            try await send(editor, .wheel(.left), 2, 1)
            #expect(try await editor.lua("return vim.g.hits") == .string("123rmh"))
        }
    }

    @Test func mousePolicySelectionAndWheelFollowNeovim() async throws {
        try await withEditor(config: config) { editor in
            _ = try await nextMatch(in: editor.frames, "mouse enabled") { $0.mouseEnabled }
            try await send(editor, .press(.left), 1, 4)
            try await send(editor, .drag(.left), 1, 7)
            try await send(editor, .release(.left), 1, 7)
            #expect(try await editor.selection(cutting: false).text == "abcd")
            try await editor.input("<Esc>")
            try await send(editor, .wheel(.down), 5, 4)
            #expect(try await editor.lua("return vim.fn.line('w0')").number > 1)
            try await editor.command("set mouse=")
            _ = try await nextMatch(in: editor.frames, "mouse disabled") { !$0.mouseEnabled }
            try await editor.command("set mouse=n")
            _ = try await nextMatch(in: editor.frames, "normal-only mouse") { $0.mouseEnabled }
            try await editor.input("i")
            _ = try await nextMatch(in: editor.frames, "insert mode disables mouse") {
                $0.mode == "insert" && !$0.mouseEnabled
            }
        }
    }

    @Test func splitFocusSeparatorAndFloatingWindowUseComposedCoordinates() async throws {
        try await withEditor(config: config) { editor in
            try await editor.command("vsplit")
            let before = try await editor.state().tabpages[0].windows.sorted { $0.column < $1.column }
            try #require(before.count == 2)
            try await send(editor, .press(.left), 2, before[1].column + 2)
            try await send(editor, .release(.left), 2, before[1].column + 2)
            #expect(try await editor.state().tabpages[0].currentWindow == before[1].id)
            let boundary = before[0].width
            try await send(editor, .press(.left), 3, boundary)
            try await send(editor, .drag(.left), 3, boundary - 4)
            try await send(editor, .release(.left), 3, boundary - 4)
            #expect(try await editor.state().tabpages[0].windows.first { $0.id == before[0].id }?.width == boundary - 4)
            let float = try await editor.lua(
                """
                local b=vim.api.nvim_create_buf(false,true)
                vim.api.nvim_buf_set_lines(b,0,-1,false,{'floating'})
                return vim.api.nvim_open_win(b,false,{relative='editor',row=3,col=4,width=14,height=3})
                """
            ).number
            _ = try await nextMatch(in: editor.frames, "float") { $0.rows[3].map(\.text).joined().contains("floating") }
            try await send(editor, .press(.left), 3, 5)
            try await send(editor, .release(.left), 3, 5)
            #expect(try await editor.state().tabpages[0].currentWindow.rawValue == float)
        }
    }
}
