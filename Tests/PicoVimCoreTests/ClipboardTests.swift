import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore
@testable import PicoVimPresentation

@MainActor
private final class MemoryBoard: Clipboard {
    var content: String?
    var writable = true
    func read() -> String? { content }
    func write(_ text: String) -> Bool {
        guard writable else { return false }
        content = text
        return true
    }
}

@Suite(.serialized)
struct ClipboardTests {
    private let content = """
        vim.api.nvim_buf_set_lines(0,0,-1,false,{'h界llo', 'second'})
        vim.fn.setreg('"','original')
        """

    @Test func commandChordsAndCompatibilityMode() {
        for shortcut in Shortcut.allCases {
            let key = KeyStroke(
                .character, text: shortcut.rawValue, modifiers: shortcut == .redo ? [.shift, .command] : .command)
            #expect(key.route() == .shortcut(shortcut))
            guard case .notation = key.route(nativeShortcuts: false) else {
                Issue.record("Command passthrough missing for \(shortcut)")
                continue
            }
        }
        var queue = ActionQueue()
        for _ in 0..<256 {
            let accepted = queue.append(.copy)
            #expect(accepted)
        }
        let full = queue.append(.paste)
        #expect(!full)
        for _ in 0..<256 { _ = queue.next() }
        #expect(queue.isEmpty)
    }

    @Test func copyAndCutUseLiveSelectionsWithoutClobberingRegisters() async throws {
        try await withEditor(config: content) { editor in
            let board = await MainActor.run { MemoryBoard() }
            try await editor.input("0vl")
            try await EditorAction.copy.perform(on: editor, clipboard: board)
            #expect(await board.content == "h界")
            try await EditorAction.cut.perform(on: editor, clipboard: board)
            #expect(try await editor.lua("return vim.api.nvim_get_current_line()") == .string("llo"))
            #expect(try await editor.lua("return vim.fn.getreg('\"')") == .string("original"))
            try await editor.edit(.undo)
            #expect(try await editor.lua("return vim.api.nvim_get_current_line()") == .string("h界llo"))
            try await editor.edit(.redo)
            #expect(try await editor.lua("return vim.api.nvim_get_current_line()") == .string("llo"))
            try await editor.edit(.selectAll)
            try await EditorAction.copy.perform(on: editor, clipboard: board)
            #expect(await board.content == "llo\nsecond\n")
        }
    }

    @Test func oversizedSelectionIsRefusedWithoutClosingTheSession() async throws {
        try await withEditor { editor in
            _ = try await editor.lua(
                """
                local lines, row = {}, string.rep("x", 1024)
                for i = 1, 16385 do lines[i] = row end
                vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
                """)
            let board = await MainActor.run { MemoryBoard() }
            await MainActor.run { board.content = "keep" }
            try await editor.input("ggVG")
            do {
                try await EditorAction.cut.perform(on: editor, clipboard: board)
                Issue.record("Oversized selection unexpectedly removed")
            } catch NeovimError.rpc(_, _, let message) {
                #expect(message.contains("Selection exceeds"))
            }
            #expect(await board.content == "keep")
            #expect(try await editor.lua("return vim.bo.modified and vim.fn.line('$')") == .int(16385))
            try await editor.input("<Esc>gg0")
            _ = try await nextMatch(in: editor.frames, "recovered selection") {
                $0.mode == "normal" && $0.cursor?.row == 0 && $0.rows[0][0].text == "x"
            }
        }
    }

    @Test func failedOrStaleCutDoesNotDeleteAnything() async throws {
        try await withEditor(config: content) { editor in
            let board = await MainActor.run { MemoryBoard() }
            await MainActor.run { board.writable = false }
            try await editor.input("V")
            await #expect(throws: NeovimError.self) { try await EditorAction.cut.perform(on: editor, clipboard: board) }
            let saved = try await editor.selection(cutting: true)
            try await editor.input("j")
            await #expect(throws: NeovimError.self) { try await editor.cut(saved) }
            #expect(
                try await editor.lua("return vim.fn.getline(1, '$')") == .array([.string("h界llo"), .string("second")]))
        }
    }

    @Test func selectModeCutAndExclusiveVisualSelectionUseNeovimRegions() async throws {
        try await withEditor(config: content) { editor in
            try await editor.input("gg0vl<C-g>")
            #expect(try await editor.lua("return vim.fn.mode()") == .string("s"))
            let selection = try await editor.selection(cutting: true)
            #expect(selection.text == "h界")
            try await editor.cut(selection)
            #expect(try await editor.lua("return vim.fn.getline(1)") == .string("llo"))
            #expect(try await editor.lua("return vim.fn.getreg('\"')") == .string("original"))
            try await editor.input(":set selection=exclusive<CR>j0vll")
            let exclusive = try await editor.selection(cutting: true)
            #expect(exclusive.text == "se")
            try await editor.cut(exclusive)
            #expect(try await editor.lua("return vim.fn.getline(2)") == .string("cond"))
        }
    }

    @Test func blockSelectionPreservesColumnsAndIsDeletedOnlyAfterCopy() async throws {
        try await withEditor(config: content) { editor in
            try await editor.input("gg0<C-v>j")
            let block = try await editor.selection(cutting: true)
            #expect(block.text == "h\ns")
            try await editor.cut(block)
            #expect(
                try await editor.lua("return vim.fn.getline(1, '$')") == .array([.string("界llo"), .string("econd")]))
        }
    }

    @Test func selectAllFromInsertReachesBothLines() async throws {
        let remaps = """
            vim.keymap.set('i', '<Esc>', 'not-an-escape')
            vim.keymap.set('n', 'gg', 'G')
            vim.keymap.set('n', 'V', 'v')
            """
        try await withEditor(config: content + "\n" + remaps) { editor in
            try await editor.input("gg0iX")
            try await editor.edit(.selectAll)
            #expect(try await editor.selection(cutting: false).text == "h界llo\nXsecond\n")
        }
    }

    @Test func historyCommandsFromInsertUseTheSameUndoTree() async throws {
        try await withEditor { editor in
            try await editor.input("iFirst<Esc>A Second")
            try await editor.edit(.undo)
            #expect(try await editor.lua("return vim.fn.getline(1)") == .string("First"))
            try await editor.edit(.redo)
            #expect(try await editor.lua("return vim.fn.getline(1)") == .string("First Second"))
        }
    }

    @Test func emptyNormalInsertAndVisualPastePassLiteralText() async throws {
        try await withEditor { editor in
            let board = await MainActor.run { MemoryBoard() }
            try await EditorAction.paste.perform(on: editor, clipboard: board)
            #expect(try await editor.lua("return vim.bo.modified") == .bool(false))
            await MainActor.run { board.content = "界<Esc>\r\n🙂" }
            try await EditorAction.paste.perform(on: editor, clipboard: board)
            #expect(try await editor.lua("return vim.fn.getline(1, '$')") == .array([.string("界<Esc>"), .string("🙂")]))
            try await editor.input("gg0v")
            try await editor.edit(.paste("A"))
            #expect(try await editor.lua("return vim.fn.getline(1)") == .string("A<Esc>"))
            try await editor.input("A")
            try await editor.edit(.paste("e\u{301}α"))
            #expect(
                try await editor.lua("return {vim.fn.mode(),vim.fn.getline(1)}")
                    == .array([.string("i"), .string("A<Esc>e\u{301}α")]))
            try await editor.input("<Esc>")
        }
    }

    @Test func pasteUsesNeovimsCommandLineAndTerminalHandlers() async throws {
        try await withEditor { editor in
            try await editor.input(":")
            try await editor.edit(.paste("let g:answer = 42\nquit!"))
            try await editor.input("<CR>")
            #expect(try await editor.lua("return vim.g.answer") == .int(42))
            _ = try await editor.lua("vim.fn.termopen({'cat'})")
            try await editor.input("i")
            #expect(try await editor.lua("return vim.fn.mode()") == .string("t"))
            try await editor.edit(.paste("terminal input"))
            _ = try await nextMatch(in: editor.frames, "terminal echo") {
                $0.rows[0].map(\.text).joined().contains("terminal input")
            }
            try await editor.input("<C-\\><C-n>")
        }
    }

    @Test func largePasteAndCancellation() async throws {
        try await withEditor { editor in
            let text = String(repeating: "0123456789界🙂\n", count: 18000) + "last"
            try await editor.edit(.paste(text))
            #expect(
                try await editor.lua("return {vim.fn.line('$'),vim.fn.getline('$')}")
                    == .array([.int(18001), .string("last")]))
            _ = try await editor.lua("vim.paste=function() return false end")
            await #expect(throws: NeovimError.self) { try await editor.edit(.paste("aborted")) }
            _ = try await editor.lua("vim.paste=function() error('fixture failure') end")
            await #expect(throws: NeovimError.self) { try await editor.edit(.paste("failed")) }
            #expect(try await editor.lua("return vim.fn.getline('$')") == .string("last"))
        }
    }

    @Test @MainActor func copyPasteAndCloseShareOneOrderedQueue() async throws {
        let profile = try Profile()
        let board = MemoryBoard()
        board.content = "old"
        let window = WindowSession(size: GridSize(columns: 80, rows: 24), clipboard: board)
        let (events, sink) = AsyncThrowingStream<WindowSession.Event, Error>.makeStream()
        window.onEvent = { sink.yield($0) }
        window.start { _ in try await profile.launch() }
        _ = try await nextMatch(in: events, "first frame")
        try #require(window.input("iabc<Esc>0vll"))
        try #require(window.submit(.copy))
        try #require(window.input("<Esc>A "))
        try #require(window.submit(.paste))
        try #require(window.input("<Esc>:write ordered.txt<CR>"))
        window.close()
        let done = try await nextMatch(in: events, "close after paste") {
            if case .display = $0 { return false }
            return true
        }
        guard case .finished(nil) = done else {
            Issue.record("ordered edit failed: \(done)")
            return
        }
        #expect(board.content == "abc")
        #expect(
            try String(contentsOf: profile.root.appendingPathComponent("ordered.txt"), encoding: .utf8) == "abc abc\n")
    }

    @Test func readOnlyBuffersAllowCopyAndRefuseDestructiveCommands() async throws {
        try await withEditor(config: content + "\nvim.bo.readonly = true") { editor in
            try await editor.input("V")
            #expect(try await editor.selection(cutting: false).text == "h界llo\n")
            await #expect(throws: NeovimError.self) { _ = try await editor.selection(cutting: true) }
            await #expect(throws: NeovimError.self) { try await editor.edit(.paste("no")) }
            await #expect(throws: NeovimError.self) { try await editor.edit(.save) }
            #expect(try await editor.lua("return vim.fn.getline(1)") == .string("h界llo"))
        }
    }

    @Test func fileMenuOpensLiteralPathsAndSavesWithoutForcing() async throws {
        try await withProfile { profile in
            let path = profile.root.appendingPathComponent("hi # % | let g:bad=1")
            try "old\n".write(to: path, atomically: true, encoding: .utf8)
            let editor = try await profile.launch()
            do {
                try await editor.edit(.open(path.path))
                #expect(try await editor.lua("return vim.g.bad") == .null)
                try await editor.input("A changed<Esc>")
                try await editor.edit(.save)
                try await editor.edit(.new)
                #expect(try String(contentsOf: path, encoding: .utf8) == "old changed\n")
                #expect(try await editor.lua("return vim.api.nvim_buf_get_name(0)") == .string(""))
                try await editor.shutdown()
            } catch {
                try? await editor.discardFixture()
                throw error
            }
        }
    }
}
