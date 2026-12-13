import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore
@testable import PicoVimPresentation

struct CompositionTests {
    @Test func utf16SelectionsSnapButReplacementNeverSplitsGraphemes() throws {
        var ime = Composition()
        let text = "e\u{301}🙂中👩🏽‍💻"
        let mark = ime.mark(text, selected: NSRange(location: 1, length: 2), replacing: Composition.unspecified)
        #expect(mark)
        #expect(ime.marked == NSRange(location: 0, length: text.utf16.count))
        #expect(ime.selection == NSRange(location: 0, length: 4))
        #expect(ime.range(for: NSRange(location: 3, length: 0)) == NSRange(location: 2, length: 0))
        #expect(ime.replacing(NSRange(location: 2, length: 1), with: "x") == nil)
        #expect(ime.replacing(NSRange(location: 1, length: 1), with: "x") == nil)
        #expect(ime.replacing(NSRange(location: 2, length: 2), with: "界") == "e\u{301}界中👩🏽‍💻")
        #expect(ime.range(for: NSRange(location: 6, length: Int.max))?.location == 5)
        #expect(ime.range(for: Composition.unspecified) == nil)
    }

    @Test func updatingPartOfMarkedTextAndCancellingIsLocal() {
        var ime = Composition()
        ime.mark("かな", selected: NSRange(location: 2, length: 0), replacing: Composition.unspecified)
        ime.mark("名", selected: NSRange(location: 0, length: 1), replacing: NSRange(location: 1, length: 1))
        #expect(ime.text == "か名")
        #expect(ime.selection == NSRange(location: 1, length: 1))
        #expect(ime.replacing(Composition.unspecified, with: "仮名") == "仮名")
        #expect(ime.replacing(NSRange(location: 9, length: 0), with: "oops") == nil)
        ime.cancel()
        #expect(ime.marked == Composition.unspecified)
        #expect(ime.selection == NSRange(location: 0, length: 0))
        #expect(ime.replacing(NSRange(location: 0, length: 1), with: "oops") == nil)
    }

    @Test func provisionalChangesNeverEnterAnEmbeddedBuffer() async throws {
        try await withEditor { editor in
            try await editor.input("i")
            _ = try await nextMatch(in: editor.frames, "insert") { $0.mode == "insert" }
            var ime = Composition()
            for text in ["k", "ka", "か", "漢字", "中文", "한글", "é", "👩‍💻"] {
                ime.mark(text, selected: Composition.unspecified, replacing: Composition.unspecified)
                #expect(ime.selection.location == text.utf16.count)
            }
            #expect(try await editor.lua("return vim.bo.modified") == .bool(false))
            let commit = try #require(ime.replacing(Composition.unspecified, with: "é漢字中文한글👩‍💻<Esc>"))
            try await editor.input(KeyRoute.literal(commit) + "<Esc>")
            #expect(try await editor.lua("return vim.api.nvim_get_current_line()") == .string(commit))
        }
    }
}
