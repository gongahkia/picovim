import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore

struct KeyboardTests {
    @Test func routeEditingKeysAndModifiedChords() {
        let pairs: [(KeyStroke.Key, String)] = [
            (.escape, "Esc"), (.enter, "CR"), (.keypadEnter, "kEnter"), (.tab, "Tab"),
            (.backspace, "BS"), (.delete, "Del"), (.left, "Left"), (.right, "Right"), (.up, "Up"),
            (.down, "Down"), (.pageDown, "PageDown"), (.pageUp, "PageUp"), (.home, "Home"),
            (.end, "End"), (.function(12), "F12"), (.function(35), "F35"),
        ]
        for (key, name) in pairs {
            #expect(KeyStroke(key, isRepeat: true).route() == .notation("<\(name)>"))
        }
        #expect(KeyStroke(.tab, modifiers: .shift).route() == .notation("<S-Tab>"))
        #expect(KeyStroke(.character, text: "\u{1b}", base: "[", modifiers: .control).route() == .notation("<C-[>"))
        #expect(
            KeyStroke(.character, text: "S", base: "s", modifiers: [.command, .shift]).route() == .notation("<S-D-s>"))
        #expect(KeyStroke(.character, text: "s", modifiers: .command).route() == .shortcut(.save))
        #expect(
            KeyStroke(.character, text: "s", modifiers: .command).route(nativeShortcuts: false) == .notation("<D-s>"))
        #expect(KeyStroke(.character, text: "π", base: "p", modifiers: .option).route() == .text("π"))
        #expect(KeyStroke(.character, text: "Ö", modifiers: .shift).route() == .text("Ö"))
        #expect(KeyRoute.literal("<Esc><LT>界🙂") == "<LT>Esc><LT>LT>界🙂")
    }

    @Test func partialAcknowledgementsAdvanceOnlyConsumedBytes() throws {
        let text = String(repeating: "x", count: 2046) + "<Esc>界e\u{301}🙂"
        var input = InputBytes(text)
        #expect(input.next?.count == 2046)
        try input.accept(0, offered: 2046)
        #expect(throws: NeovimError.self) { try input.accept(0, offered: 2046) }
        #expect(throws: NeovimError.self) { try input.accept(2047, offered: 2046) }
        var consumed = Data()
        while let bytes = input.next {
            let count = min(137, bytes.count)
            consumed.append(bytes.prefix(count))
            try input.accept(count, offered: bytes.count)
        }
        #expect(consumed == Data(text.utf8))
        #expect(input.isEmpty)
    }

    @Test func insertLeaderControlAndCommandMappingsRemainAuthoritative() async throws {
        let config = """
            vim.g.mapleader = ' '
            vim.keymap.set('n', '<leader>k', 'iLeader ')
            vim.keymap.set('i', 'jk', '<Esc>')
            vim.keymap.set('n', '<C-g>', 'AControl<Esc>')
            vim.keymap.set('n', '<D-s>', 'A command<Esc>')
            """
        try await withEditor(config: config) { editor in
            try await editor.input(" k" + KeyRoute.literal("界<Esc>🙂 ") + "jk<C-g><D-s>")
            _ = try await nextMatch(in: editor.frames, "configured mappings") { frame in
                frame.mode == "normal" && frame.rows[0].map(\.text).joined().hasPrefix("Leader 界<Esc>🙂 Control command")
            }
        }
    }

    @Test func punctuationNotationMatchesNeovimsKeyParser() async throws {
        let config = """
            vim.keymap.set('n', '<D->>', 'Agreater<Esc>')
            vim.keymap.set('n', '<D-lt>', 'Aless<Esc>')
            vim.keymap.set('n', '<D-Bar>', 'Abar<Esc>')
            vim.keymap.set('n', '<D-Bslash>', 'Aslash<Esc>')
            """
        try await withEditor(config: config) { editor in
            for character in [">", "<", "|", "\\"] {
                let stroke = KeyStroke(.character, text: character, modifiers: .command)
                guard case .notation(let keys) = stroke.route() else {
                    Issue.record("Expected Command chord for \(character)")
                    return
                }
                try await editor.input(keys)
            }
            #expect(try await editor.lua("return vim.fn.getline(1)") == .string("greaterlessbarslash"))
        }
    }

    @Test @MainActor func rapidCommitsBeforeEscapeAndCloseStayOrdered() async throws {
        let profile = try Profile()
        let window = WindowSession(size: GridSize(columns: 80, rows: 24))
        let (events, sink) = AsyncThrowingStream<WindowSession.Event, Error>.makeStream()
        window.onEvent = { sink.yield($0) }
        window.start { _ in try await profile.launch() }
        _ = try await nextMatch(in: events, "first frame")
        try #require(window.input("i"))
        for _ in 0..<150 {
            try #require(window.commit("é界<Esc>"))
        }
        try #require(window.input("<Esc>:write burst.txt<CR>"))
        window.close()
        let done = try await nextMatch(in: events, "close after rapid input") {
            if case .display = $0 { return false }
            return true
        }
        guard case .finished(nil) = done else {
            Issue.record("ordered save failed: \(done)")
            return
        }
        let file = profile.root.appendingPathComponent("burst.txt")
        #expect(try String(contentsOf: file, encoding: .utf8) == String(repeating: "é界<Esc>", count: 150) + "\n")
    }
}
