import Foundation
import PicoVimCore
import PicoVimPresentation
import Testing

struct UndoTextTests {
    @Test func rowsSayWhereYouAreWhatWasSavedAndWhatWasUndone() {
        let now = Date(timeIntervalSince1970: 10_000)
        let recent = UndoHistory.State(sequence: 4, time: now.addingTimeInterval(-5), save: nil, onPath: true)
        let saved = UndoHistory.State(sequence: 2, time: now.addingTimeInterval(-5), save: 2, onPath: true)
        let branch = UndoHistory.State(sequence: 3, time: nil, save: nil, onPath: false)
        let original = UndoHistory.State(sequence: 0, time: nil)
        #expect(UndoText.title(recent) == "Change 4" && UndoText.title(original) == "Original")
        #expect(UndoText.detail(recent, current: 4, now: now) == "Now · just now")
        #expect(UndoText.detail(saved, current: 4, now: now) == "just now · Saved (2)")
        #expect(UndoText.detail(branch, current: 4, now: now) == "Undone branch")
        #expect(UndoText.detail(original, current: 0, now: now) == "Now")
    }
}
