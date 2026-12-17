import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct HarpoonTests {
    /// Without Harpoon 2 the panel says so, and actions report it.
    @Test func withoutHarpoonTheListIsNotLoaded() async throws {
        try await withEditor { editor async throws in
            #expect(try await editor.harpoonList() == HarpoonList(loaded: false))
            #expect(try await editor.harpoon(.addCurrent) == "Harpoon 2 is not installed")
        }
    }
}
