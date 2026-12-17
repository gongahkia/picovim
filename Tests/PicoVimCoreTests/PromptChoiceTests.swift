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
}
