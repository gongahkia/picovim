import PicoVimPresentation
import Testing

/// Shift-drop inserts paths as text.
struct DroppedPathsTests {
    @Test func plainPathsStayAsTheyAreAndOthersAreQuoted() {
        #expect(insertedPaths(["/Users/me/src/main.lua"]) == "/Users/me/src/main.lua")
        #expect(insertedPaths(["/tmp/a b.txt", "/tmp/c.txt"]) == "'/tmp/a b.txt' /tmp/c.txt")
        #expect(insertedPaths(["/tmp/it's.md"]) == #"'/tmp/it'\''s.md'"#)
        #expect(insertedPaths(["/tmp/$HOME;rm"]) == "'/tmp/$HOME;rm'")
        #expect(insertedPaths(["/tmp/café.txt"]) == "'/tmp/café.txt'")
    }
}
