import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore

/// `ext_cmdline` and `ext_messages` against a real Neovim: what PicoVim's
/// native command line, messages and prompt dialogs are drawn from.
struct ExternalUITests {
    @Test func theCommandLineArrivesAsEvents() async throws {
        try await withEditor { editor in
            try #require(editor.supportsExternalMessages)
            try await editor.setExternal(commandLine: true, messages: false)
            try await editor.input(":echo 'héllo'")
            var frame = try await nextMatch(in: editor.frames, "command line") {
                $0.external.commandLine?.text == "echo 'héllo'"
            }
            var line = try #require(frame.external.commandLine)
            #expect(line.firstCharacter == ":" && line.prompt.isEmpty && line.level == 1)
            // The cursor is a byte offset; é is two bytes, so the end is byte 13 and character 12.
            #expect(line.position == 13 && line.cursorCharacters == 12)
            #expect(frame.externalCommandLine && !frame.externalMessages)
            try await editor.input("<Home>")
            frame = try await nextMatch(in: editor.frames, "cursor moved") { $0.external.commandLine?.position == 0 }
            try await editor.input("<Esc>")
            _ = try await nextMatch(in: editor.frames, "command line closed") { $0.external.commandLine == nil }

            // A search, and an input() prompt, carry what precedes the text.
            try await editor.input("/needle")
            frame = try await nextMatch(in: editor.frames, "search") { $0.external.commandLine?.text == "needle" }
            #expect(frame.external.commandLine?.firstCharacter == "/")
            try await editor.input("<Esc>:call input('Name: ', 'pico')<CR>")
            frame = try await nextMatch(in: editor.frames, "input prompt") {
                $0.external.commandLine?.prompt == "Name: "
            }
            line = try #require(frame.external.commandLine)
            #expect(line.text == "pico" && line.firstCharacter.isEmpty)
            try await editor.input("<Esc>")
            _ = try await nextMatch(in: editor.frames, "prompt closed") { $0.external.commandLine == nil }
            // Giving it back restores Neovim's own command line.
            try await editor.setExternal(commandLine: false, messages: false)
            _ = try await nextMatch(in: editor.frames, "own command line") { !$0.externalCommandLine }
        }
    }

    @Test func repeatedUndoStaysShortWhileOneCommandsOutputStaysWhole() async throws {
        try await withEditor { editor in
            try await editor.setExternal(commandLine: true, messages: true)
            _ = try await nextMatch(in: editor.frames, "messages external") { $0.externalMessages }
            // The real thing: each undo writes a line and Neovim keeps them all.
            for _ in 0..<7 { try await editor.input("oline<Esc>") }
            for _ in 0..<7 { try await editor.input("u") }
            let frame = try await nextMatch(in: editor.frames, "seven undos") {
                $0.external.messages.filter { $0.text.contains("before #") }.count == 7
            }
            let start = Date(timeIntervalSince1970: 1_000_000)
            var batch = MessageBatch()
            // Even all at once, as when the key is held on a busy Mac.
            #expect(batch.update(frame.external, at: start)?.count == 1)
            #expect(batch.update(frame.external, at: start) == nil)
            try await editor.input("<C-r>")
            let redone = try await nextMatch(in: editor.frames, "redo") {
                $0.external.messageRevision > frame.external.messageRevision
            }
            let shown = batch.update(redone.external, at: start.addingTimeInterval(1))
            #expect(shown?.count == 1 && shown?.first == redone.external.messages.last)

            // Twelve lines from one command are still long output.
            try await editor.input(":for i in range(12) | echomsg 'row ' .. i | endfor<CR>")
            let rows = try await nextMatch(in: editor.frames, "rows") {
                $0.external.messages.last?.text == "row 11"
            }
            #expect(batch.update(rows.external, at: start.addingTimeInterval(2))?.count == 12)
        }
    }

    @Test func messagesGroupByTheActionThatWroteThem() {
        func screen(_ entries: [(String, String)]) -> ExternalScreen {
            var screen = ExternalScreen()
            for (index, entry) in entries.enumerated() {
                screen.messages.append(
                    ExternalMessage(kind: entry.0, content: [StyledChunk(entry.1)], revision: index + 1))
            }
            screen.messageRevision = entries.count
            return screen
        }
        let start = Date(timeIntervalSince1970: 1_000_000)
        var batch = MessageBatch()
        var entries = [("emsg", "E37"), ("emsg", "E162")]
        // Two errors of one command, a moment apart, show together.
        #expect(batch.update(screen([entries[0]]), at: start)?.count == 1)
        #expect(batch.update(screen(entries), at: start.addingTimeInterval(0.05))?.count == 2)
        // A later message stands alone, unless the output it adds to is on show.
        entries.append(("echo", "next"))
        #expect(batch.update(screen(entries), at: start.addingTimeInterval(2))?.map(\.text) == ["next"])
        entries.append(("echo", "more"))
        #expect(batch.update(screen(entries), at: start.addingTimeInterval(4), continuing: true)?.count == 2)
        // A slow shell command keeps its earlier lines.
        entries.append(("shell_cmd", ":!make"))
        #expect(batch.update(screen(entries), at: start.addingTimeInterval(8))?.count == 1)
        entries.append(("shell_out", "compiling"))
        #expect(
            batch.update(screen(entries), at: start.addingTimeInterval(12))?.map(\.text) == [":!make", "compiling"])
    }

    @Test func messagesHistoryAndAConfirmPromptArriveAsEvents() async throws {
        try await withEditor { editor in
            try await editor.setExternal(commandLine: true, messages: true)
            _ = try await nextMatch(in: editor.frames, "messages external") { $0.externalMessages }
            #expect(try await editor.lua("return vim.o.cmdheight") == .int(0))
            try await editor.input(":echo 'first'<CR>")
            var frame = try await nextMatch(in: editor.frames, "echo") {
                $0.external.messages.last?.text == "first"
            }
            #expect(frame.external.messages.last?.kind == "echo")
            try await editor.input(":echoerr 'broken'<CR>")
            frame = try await nextMatch(in: editor.frames, "error") {
                $0.external.messages.contains { $0.isError && $0.text.contains("broken") }
            }
            // Starting a new command cleared the earlier message.
            #expect(!frame.external.messages.contains { $0.text == "first" })
            try await editor.input(":echomsg 'kept'<CR>:messages<CR>")
            frame = try await nextMatch(in: editor.frames, "history") {
                $0.external.history.contains { $0.text.contains("kept") }
            }
            let revision = frame.external.historyRevision
            #expect(revision > 0)
            // The View menu's Messages asks the same way.
            try await editor.showMessageHistory()
            _ = try await nextMatch(in: editor.frames, "history again") { $0.external.historyRevision > revision }
            // No hit-enter prompt: Neovim is ready for the next command.
            #expect(try await editor.awaitingPromptInput() == false)

            // confirm() is a "confirm" message, then its choices; pressing a key answers.
            try await editor.input(":let g:choice = confirm('Save changes?', \"&Yes\\n&No\\n&Cancel\", 1)<CR>")
            // The question and its choices may arrive in one flush or two.
            frame = try await nextMatch(in: editor.frames, "confirm") {
                $0.external.messages.contains { $0.kind == "confirm" } && $0.external.commandLine != nil
            }
            let prompt = try #require(frame.external.messages.last { $0.kind == "confirm" })
            #expect(prompt.text.contains("Save changes?"))
            let choices = try #require(frame.external.commandLine)
            // The choices follow as an input-style prompt; the default is in brackets.
            #expect(choices.prompt.contains("[Y]es") && choices.prompt.contains("(N)o") && choices.text.isEmpty)
            try await editor.input("n")
            #expect(
                try await editor.lua("return vim.wait(2000, function() return vim.g.choice == 2 end, 10)")
                    == .bool(true))

            // Showmode arrives on its own.
            try await editor.input("i")
            frame = try await nextMatch(in: editor.frames, "showmode") { $0.external.showMode.text.contains("INSERT") }
            try await editor.input("<Esc>")
            _ = try await nextMatch(in: editor.frames, "showmode cleared") { $0.external.showMode.isEmpty }
        }
    }

    @Test func aQuitPromptStillReadsAsAPrompt() async throws {
        try await withEditor { editor in
            try await editor.setExternal(commandLine: true, messages: true)
            try await editor.input("ichanged<Esc>:confirm qa<CR>")
            let frame = try await nextMatch(in: editor.frames, "save prompt") {
                $0.external.messages.contains { $0.kind == "confirm" } && $0.external.commandLine != nil
            }
            #expect(frame.external.messages.last { $0.kind == "confirm" }?.text.contains("Save changes") == true)
            // The window's close path looks for this to hand the prompt to the user.
            #expect(try await editor.awaitingPromptInput())
            try await editor.input("c")
            _ = try await nextMatch(in: editor.frames, "cancelled") { $0.external.commandLine == nil }
            _ = try await editor.lua("vim.bo.modified = false")
        }
    }

    @Test func noiceOrUI2TakesPrecedence() async throws {
        try await withEditor { editor in
            #expect(try await editor.watchMessageTakeover(enabled: true) == false)
            var notices = editor.notices.makeAsyncIterator()
            // A plugin that loads later is noticed by the timer.
            _ = try await editor.lua("package.loaded['noice'] = {}")
            var taken = false
            while let notice = await notices.next() {
                if case .messagesTaken = notice {
                    taken = true
                    break
                }
            }
            #expect(taken)
            #expect(try await editor.watchMessageTakeover(enabled: true) == true)
            _ = try await editor.watchMessageTakeover(enabled: false)
        }
    }
}
