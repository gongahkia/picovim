import Foundation
import Testing

@testable import PicoVimPresentation

struct PromptChoiceTests {
    @Test func confirmChoicesBecomeButtons() {
        let choices = PromptChoice.parse("\n[Y]es, (N)o, (C)ancel: ")
        #expect(choices.map(\.title) == ["Yes", "No", "Cancel"])
        #expect(choices.map(\.key) == ["Y", "N", "C"])
        #expect(choices.map(\.isDefault) == [true, false, false])
    }

    @Test func theSwapFileAndFileChangedPromptsParse() {
        let swap = PromptChoice.parse(
            "[O]pen Read-Only, (E)dit anyway, (R)ecover, (D)elete it, (Q)uit, (A)bort: ")
        #expect(swap.map(\.title) == ["Open Read-Only", "Edit anyway", "Recover", "Delete it", "Quit", "Abort"])
        #expect(PromptChoice.parse("[O]K, (L)oad File: ").map(\.title) == ["OK", "Load File"])
        // A hotkey inside a word, as confirm()'s "Save &As" gives.
        #expect(PromptChoice.parse("(S)ave, Save (A)s: ").map(\.title) == ["Save", "Save As"])
    }

    @Test func otherPromptsAreLeftAlone() {
        #expect(PromptChoice.parse("Type number and <Enter> (q or empty cancels): ").isEmpty)
        #expect(PromptChoice.parse("Name: ").isEmpty)
        #expect(PromptChoice.parse("[Y]es").isEmpty)
        #expect(PromptChoice.parse("(Y)es, (Y)ank: ").isEmpty)
    }

    @Test func numberedListsBecomeChoices() throws {
        let prompt = "Type number and <Enter> (q or empty cancels): "
        let spelling = try #require(
            NumberedChoices(message: "Change \"helo\" to:\n 1: \"Hello\"\n 2: \"Halo\"", prompt: prompt))
        #expect(spelling.title == "Change \"helo\" to:" && spelling.items == ["\"Hello\"", "\"Halo\""])
        let tags = try #require(
            NumberedChoices(
                message: "Select a tag:\n> 1: F  f    foo   a.c\n       int foo()\n  2: F  f    foo   b.c",
                prompt: prompt))
        #expect(tags.items == ["F f foo a.c  int foo()", "F f foo b.c"] && tags.numbers == [1, 2])
        let plain = try #require(NumberedChoices(message: "Colour?\nred\nblue", prompt: prompt))
        #expect(plain.title == "Colour?" && plain.items == ["red", "blue"] && plain.numbers == [1, 2])
        #expect(NumberedChoices(message: "Colour?\nred", prompt: "Name: ") == nil)
        #expect(NumberedChoices(message: "", prompt: prompt) == nil)
    }

    @Test func aSwapFileIsExplained() throws {
        let message = """
            Found a swap file by the name "~/swap/s.txt.swp"
                      owned by: me   dated: Fri Dec 25 22:28:18 2026
                     file name: /tmp/s.txt
                      modified: YES
                    process ID: 80081
            While opening file "s.txt"
            """
        let swap = try #require(SwapQuestion(message: message))
        #expect(swap.title.contains("s.txt") && !swap.running && swap.explanation.contains("never saved"))
        let live = try #require(
            SwapQuestion(message: message.replacingOccurrences(of: "80081", with: "80081 (STILL RUNNING)")))
        #expect(live.running && live.title.contains("another Neovim"))
        #expect(SwapQuestion(message: "Save changes?") == nil)
    }
}
